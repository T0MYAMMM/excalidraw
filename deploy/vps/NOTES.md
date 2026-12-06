# VPS deployment notes (`deploy/vps/`)

Prepared 2026-12-02 on branch `deploy/vps-tailscale` (off `file-manager`).
Nothing has been run on the VPS. The steps are in [RUNBOOK.md](RUNBOOK.md).

## Decisions

| Topic | Choice | Why |
| --- | --- | --- |
| Images | stock `nginx:1.28-alpine` and `node:22-alpine`, no build on the VPS | `vps-main` has 1.9 GiB RAM; the Vite build needs 3–4 GB. The app is built in WSL by `package.sh`. `file-server/server.mjs` has no dependencies, so the stock node image runs it as is. |
| Config and code | bind-mounted read-only from the release folder (`html/`, `nginx.conf`, `file-server/server.mjs`) | Nothing to build, so no buildx and no image registry. The WSL "mount not ready after boot" problem that made the local setup bake files into images doesn't exist on a normal Linux disk. |
| Releases | `/opt/excalidraw/releases/<git rev>/`, `docker compose up -d` from the folder you want | Rollback is `up -d` in the previous folder. Compose project name is pinned (`name: excalidraw`), so the folder name doesn't matter. |
| rembg | none: `/api/rembg/` returns `503` JSON from nginx | Decision 2026-12-02. No `rembg` upstream in nginx, so nginx can't fail on it. |
| file-server upstream | resolved per request (`resolver 127.0.0.11`, `proxy_pass $file_server`) | nginx refuses to start when a `proxy_pass` host doesn't resolve. With a variable it starts even while `excalidraw-files` is restarting (e.g. `.drawings-root` missing) and answers 502 until it's back. |
| Ports | `127.0.0.1:3579:80` only | Docker's iptables rules bypass ufw, so publishing on `0.0.0.0` would be public even with a firewall. Loopback-only can't leak. |
| Exposure | `tailscale serve --https=443 → http://127.0.0.1:3579` | HTTPS on `vps-main.<tailnet>.ts.net` with a real certificate (secure context for the PWA service worker and clipboard APIs), tailnet only. Binding to the Tailscale IP instead would race `tailscaled` at boot. |
| Data | `/srv/excalidraw/drawings`, uid 1000, with `.drawings-root` | Same layout as `~/drawings`; the file server's marker check still guards against a missing folder. |
| Backup | `tar.gz` of the whole folder (incl. `.trash/`) to `<bucket>/excalidraw/drawings/drawings-<UTC>.tar.gz` nightly, rclone configured from env vars | 32 MB compresses to roughly 10 MB/night. `RETENTION_DAYS=90` (decided 2026-12-02) keeps ~1 GB; the script itself deletes nothing unless the variable is set (≥ 7). Credentials only in `/etc/excalidraw/backup.env` (root, 600); the script refuses other owners/modes. |
| Memory | `mem_limit` 128 MB (nginx), 384 MB (file-server); Docker daemon ~100 MB | Fits next to the ~420 MB already used; 1.9 GiB swap as headroom. |

Alternative not chosen: no Docker at all (Ubuntu's `nginx` package + a systemd
unit for `node server.mjs`). Lighter by ~100 MB, but diverges from the local
setup and needs Node installed system-wide. Easy to switch to later.

## Remove background on the VPS

`excalidraw-app/background-removal.ts` treats any non-OK response as an error:
502/504 → "the background removal service isn't running", anything else →
`background removal failed (<status>)`. So a 503 shows the toast
"Couldn't remove the background: background removal failed (503)". The fetch
returns at once (no hang; the 5-minute timeout is never reached), and
`actionRemoveImageBackground` catches the error and leaves the image as it
was. No code change made.

Cosmetic only: the first toast still says the model may take a minute to
download, and the error text doesn't say "not available on this server". If
wanted later: map 503 to the JSON `error` text, or don't pass
`onRemoveImageBackground` when a build flag says rembg is off (then the menu
item disappears).

## VPS state (read-only `vps_status` / `vps_services`, 2026-12-02 22:58)

- Ubuntu host `VM-8-91-ubuntu`, 2 cores, 1.9 GiB RAM (1.5 GiB available), 1.9 GiB swap, 31 GB free.
- Running services include `ssh`, `fail2ban`, `cron`, `unattended-upgrades`, `tat_agent` (provider agent).
- **No Docker and no Tailscale** at 22:58 VPS time. Since then (23:12–23:17,
  VPS controller thread, at Thomas's request): Docker CE 29.10.1 + compose
  plugin 5.8.1 from the official repo, `daemon.json` `"ip": "127.0.0.1"`,
  `ubuntu` in the `docker` group; Tailscale 1.104.7 installed, `NeedsLogin`.
  ufw active: 22/tcp, `tailscale0`, 41641/udp. RUNBOOK steps 2–3 adjusted
  (rclone only; Tailscale login only).
- Runbook step 1 (read-only, 2026-12-03 00:15 VPS time): Ubuntu 24.04.5, time
  zone Asia/Shanghai (UTC+8), `ubuntu` uid 1000 / gid 1001, only sshd listens
  publicly, password + root SSH login on, no `authorized_keys`, rclone 1.60.1
  available from Ubuntu.
- Two failed units, `fwupd` and `fwupd-refresh` (firmware updater, harmless on a VM).

## Agent scripts after the move

These read drawing files straight from `$HOME/drawings` (not through the API):

| Script | Direct read of `~/drawings/...` | Normal (non-dry) path |
| --- | --- | --- |
| `agent-sections/validate.py` | `load_elements()` reads `~/drawings/<name>.excalidraw` (always) | read-only |
| `agent-sections/merge.mjs` | reads `~/drawings/svc-<slug>.excalidraw` (always) | writes via `http://localhost:3000` |
| `agent-sections/group_sections.mjs` | `--dry-run` only | writes via `http://localhost:3000` |
| `agent-sections/materials/render_blocks.mjs` | `--dry-run` only | writes via `http://localhost:3000` |
| `agent-sections/materials/render_material.mjs` | `--dry-run` only | same |
| `agent-sections/materials/render_set.mjs` | `--dry-run` only | same |
| `agent-sections/materials/equalize_tables.mjs` | `--dry-run` only | same |
| `agent-sections/aws-dea/link_services.mjs`, `restructure.mjs` | `--dry-run` only | same |
| `agent-sections/aws-dea/materials/{fill,revise}-modern-data-architecture.mjs`, `material3-labels-and-tables.mjs` | `--dry-run` only | same |

None of them writes into `~/drawings` directly (dry runs write to a path you
pass). But every write path, and `agent-sections/agy_sections.py`
(`API = "http://localhost:3000/api/files"`), has **`http://localhost:3000`
hard-coded**, so after the move they need the app on local port 3000 too.
The agy agents they start use the `excalidraw-files` MCP, which follows
`EXCALIDRAW_URL`.

Decided 2026-12-02 (RUNBOOK steps 12–13):

1. **SSH tunnel** `localhost:3579 → vps-main:127.0.0.1:3579` over the tailnet,
   always on as the systemd user unit `excalidraw-tunnel.service` (or
   `tunnel.sh` on demand). Every hard-coded `http://localhost:3579`, the MCP
   default and a Windows browser on `localhost:3579` keep working. Port 3579
   on the VPS stays loopback-only.
2. **Read-only mirror** for the direct reads: `pull-drawings.sh` makes
   `~/drawings` an rsync copy of the VPS folder (marker `.vps-mirror`; refuses
   to touch an unmarked folder). Run it before `validate.py`, `merge.mjs` or a
   dry run. All writes still go through the API to the VPS.
3. **Later, small code change** (separate task, not started): read
   `EXCALIDRAW_URL` (default `http://localhost:3000`) in the scripts'
   `createClient(...)` calls and `agy_sections.py`, and load scenes for dry
   runs and validation with `GET /api/files/<name>`. Then neither tunnel nor
   mirror is needed.

Risk to know: if a script reads the mirror and then writes through the API,
it may base the write on a copy older than the VPS file. `modify()` in the
write paths re-reads through the API and handles 412, so only `merge.mjs`
(which reads `svc-*` drawings from the mirror as input) depends on a fresh
pull.

## MCP switch

Registered today as `node .../excalidraw/mcp-server/index.mjs` with no env, in
`~/.claude-profiles/personal/.claude.json`, `~/.claude-profiles/kaltimku/.claude.json`
and `~/.claude.json`.

Both ways are prepared; the tunnel is used for now because it needs no config
change and also covers the scripts. `switch-mcp.sh url <tailnet URL>` (dry run
by default, `--apply` to run) re-adds it with `EXCALIDRAW_URL` in all three
configs, for when the MCP should work without the tunnel (RUNBOOK step 14).
Node's fetch trusts the Tailscale (Let's Encrypt) certificate, so no extra TLS
setup.

## Security notes

- The file API has **no authentication**. Tailscale is the only gate: anyone
  on the tailnet (Thomas's devices, plus anyone a node is shared with) can
  read and change drawings. Keep `vps-main` unshared; tailnet ACLs could limit
  it further.
- `tailscale serve` HTTPS puts `vps-main.<tailnet>.ts.net` into public
  Certificate Transparency logs (the name only, not reachable from outside).
- SSH stays on the public interface as today (fail2ban running). Moving SSH to
  tailnet-only is possible later but risks a lock-out; not part of this plan.
- No secrets in the repo: the Tailscale key is typed at run time, S3 values
  live only in `/etc/excalidraw/backup.env`. `backup.env.example` has empty
  values.

## Tests run locally (2026-12-02)

- `node --test file-server/server.nodetest.mjs`: 12/12 pass.
- `nginx -t` on `deploy/vps/nginx.conf` with a throwaway nginx 1.24 binary
  (Ubuntu `.deb` extracted into a scratch folder, no root, no Docker), then
  served it on a test port:
  - starts although `file-server` doesn't resolve,
  - `POST /api/rembg/api/remove` → 503 `application/json` with the error
    body, also for a 2 MB upload (no 413),
  - `/api/files` → 502 while no file server runs,
  - with the upstream pointed at a local `server.mjs`: create (201), read
    with `ETag` (200) and list (200) pass through `/api/` unchanged,
  - `/some/route` → SPA `index.html`.
  The VPS uses nginx 1.28; the directives used exist in both.
- `shellcheck` 0.11 on all three scripts: clean. `bash -n`: ok.
- Compose file parsed as YAML; `docker compose config` not run (no Docker in
  WSL right now).
- Production build in WSL: `corepack yarn install --frozen-lockfile` + `yarn build:app:docker` succeeded (Vite built in ~31 s, `excalidraw-app/build` 47 MB); `SKIP_BUILD=1 deploy/vps/package.sh` produced `release/` (47 MB) and the tarball.
- `vitest run excalidraw-app/background-removal.test.ts packages/excalidraw/tests/removeImageBackground.test.tsx`: 8/8 pass.

Not tested: the compose stack itself, `tailscale-setup.sh`, the rclone upload
(needs the bucket), and the Docker DNS resolver path (`127.0.0.11`), which
only exists inside a container network.

## Decisions 2026-12-02 (Thomas)

1. Agent scripts: SSH tunnel + read-only local copy now.
2. MCP: both ways prepared; tunnel (no MCP change) used for now.
3. Backup retention: 90 days.

## Still open

- Answered by step 1: time zone UTC+8 (backup 01:30 WIB), uid 1000 / gid 1001
  (runbook now passes `FILES_UID`/`FILES_GID`).
- SSH key login is not set up (password only); RUNBOOK step 3b adds Thomas's
  `id_ed25519.pub` for the tunnel.

## Deployed 2026-12-02 (WIB) / 2026-12-03 00:2x–00:3x VPS time

Steps 1–13 run with Thomas's yes; step 14 (MCP URL switch) not run, the tunnel covers it.

- Release `7180c4f24` in `/opt/excalidraw/releases/7180c4f24`, started with
  `FILES_UID=1000 FILES_GID=1001`. Containers `excalidraw` (~3 MB RAM) and
  `excalidraw-files` (~13 MB). Port 3000 on 127.0.0.1 only.
- `tailscale serve` → `https://vps-main.<tailnet>.ts.net` (200; `/api/files`
  lists the drawing; rembg 503).
- Drawings migrated (5 files, identical hashes). Backup installed; first
  archive 5.3 MB in the bucket; cron 02:30 VPS time (01:30 WIB), 90-day retention.
- WSL: `excalidraw-tunnel.service` (systemd user unit) active, localhost:3579
  reaches the VPS. Original folder kept as `~/drawings.pre-vps-20261202`;
  `~/drawings` is now the `.vps-mirror` copy (`pull-drawings.sh` to refresh).
- Two runbook fixes found on the way: `/srv/excalidraw` must be 755 (750
  locked `ubuntu` out of the drawings folder), and the hash check sorts with
  `LC_ALL=C` (WSL and the VPS sort `.trash/` differently).

## Port 3579 everywhere (2026-12-06, Thomas via Merlin)

- VPS: the app is on `127.0.0.1:3579` (`APP_PORT`, release `865b6b81e`);
  `tailscale serve` proxies to it. Nothing on 3000 any more.
- WSL tunnel forwards only `localhost:3579` (the extra 3000 forward is gone).
- The 12 agent-section scripts in the main checkout (`createClient(...)`,
  `agy_sections.py` `API`, `link_services.mjs` `BASE_URL`) now say
  `http://localhost:3579`. This change is **uncommitted** in the main checkout,
  next to the agent-sections work in progress there; commit it with that work.
  The table above still shows the old URL as found on 2026-12-02.
- MCP `excalidraw-files` re-registered with `EXCALIDRAW_URL=http://localhost:3579`
  in `~/.claude-profiles/{personal,kaltimku}/.claude.json`, `~/.claude.json`
  and agy. Running Claude/agy sessions pick it up after a restart.
- Element links already in the drawing that point to `http://localhost:3000/...`
  (made by `link_services.mjs`) no longer open; new runs write 3579 links.
