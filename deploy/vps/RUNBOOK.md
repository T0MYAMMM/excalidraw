# Deploy Excalidraw to `vps-main` over Tailscale (no rembg)

Every step that runs on the VPS, writes to the S3 bucket or changes the local
MCP setup is marked **[yes]**: run it only after Thomas says yes to that step.
Steps marked **[local]** only touch WSL.

Background, design choices and open points: [NOTES.md](NOTES.md).

## What ends up on the VPS

| Path | What |
| --- | --- |
| `/opt/excalidraw/releases/<rev>/` | one folder per release: `docker-compose.yml`, `nginx.conf`, `html/` (static build), `file-server/server.mjs`, scripts |
| `/srv/excalidraw/drawings/` | the drawings (`.drawings-root`, `*.excalidraw`, `.trash/`), owned by uid 1000 |
| containers `excalidraw` (nginx:1.28-alpine) and `excalidraw-files` (node:22-alpine) | compose project `excalidraw`, port `127.0.0.1:3000` only |
| `tailscale serve` | `https://vps-main.<tailnet>.ts.net` → `http://127.0.0.1:3000`, tailnet only |
| `/etc/excalidraw/backup.env` (root, 600), `/usr/local/sbin/excalidraw-backup`, `/etc/cron.d/excalidraw-backup` | nightly backup to the S3 bucket |

No rembg: no image, no model, no container. `/api/rembg/` answers
`503 {"error":"background removal is not available on this server"}` and the
app shows "Couldn't remove the background: background removal failed (503)".

## Variables used below

Set these in the WSL shell first (values are not stored in the repo):

```bash
cd ~/references/diagramming/excalidraw-deploy   # the deploy/vps-tailscale worktree
VPS_PUBLIC=<user>@<public IP or host>   # from vps-main_*.env; only until Tailscale is up
VPS=<user>@vps-main                     # over the tailnet (MagicDNS), from step 4 on
TAILNET=<tailnet>                       # `tailscale status --json | jq -r .MagicDNSSuffix` → <tailnet>.ts.net
REV=$(cat deploy/vps/release/REVISION)  # after step 0
```

## 0. Build and package in WSL **[local]**

```bash
deploy/vps/package.sh
```

Runs `yarn install --frozen-lockfile` and `yarn build:app:docker` (needs ~4 GB
RAM, never on the VPS), then fills `deploy/vps/release/` and writes
`deploy/vps/excalidraw-<rev>.tar.gz`. With an existing build:
`SKIP_BUILD=1 deploy/vps/package.sh`.

## 1. Read-only look at the VPS **[yes]**

```bash
ssh -t "$VPS_PUBLIC" 'lsb_release -ds; timedatectl | grep "Time zone"; id; free -h; df -h /; sudo ss -tlnp'
```

Done 2026-12-02 (read-only): Ubuntu 24.04.5, kernel 6.8.0-138; time zone
Asia/Shanghai (UTC+8), so the 02:30 backup runs at 01:30 WIB; `ubuntu` is uid
1000, gid 1001; only sshd (22) listens publicly; ufw active (22/tcp,
`tailscale0`, 41641/udp); no `~/.ssh/authorized_keys`.

## 2. Install rclone **[yes]**

Docker is already there: the VPS controller thread installed Docker CE 29.10
(official `download.docker.com` repo, compose plugin 5.8.1) on 2026-12-02 at
Thomas's request, with `/etc/docker/daemon.json` `"ip": "127.0.0.1"` and
capped json-file logs. **Don't install Ubuntu's `docker.io`/`docker-compose-v2`
on top: they conflict with `docker-ce`.** Only rclone is missing:

```bash
ssh -t "$VPS_PUBLIC" 'sudo apt-get update && sudo apt-get install -y rclone && rclone version | head -1 && docker compose version'
```

## 3. Join the tailnet **[yes]**

Tailscale 1.104 is already installed (`tailscaled` active, state
`NeedsLogin`), and ufw already allows `tailscale0` and 41641/udp, so the
script below skips the install and only logs in.

Before: in the Tailscale admin console create a one-off auth key (not
reusable; optionally pre-approved). Keep it in your clipboard only.

```bash
scp deploy/vps/tailscale-setup.sh "$VPS_PUBLIC":/tmp/tailscale-setup.sh
ssh -t "$VPS_PUBLIC" 'sudo bash /tmp/tailscale-setup.sh && rm /tmp/tailscale-setup.sh'
```

The script installs Tailscale with the official installer
(`curl -fsSL https://tailscale.com/install.sh | sh`), asks for the auth key
without echoing it, runs `tailscale up --hostname=vps-main`, and prints the
tailnet IP. The key goes through a temporary 0600 file that is deleted.

After: in the admin console, **disable key expiry** for `vps-main` so it
doesn't drop off the tailnet in 180 days.

## 3b. SSH key login for the tunnel **[yes]**

The VPS has no `~/.ssh/authorized_keys` yet (login is by password). The
always-on tunnel (step 12) runs with `BatchMode`, so it needs a key:

```bash
ssh-copy-id -i ~/.ssh/id_ed25519.pub "$VPS_PUBLIC"
ssh -o BatchMode=yes "$VPS_PUBLIC" true && echo key login ok
```

Adds only your public key; password login stays as it is (turning it off is
the separate hardening decision 1b in the sumopod project).

## 4. Check the tailnet path from WSL **[local]**

```bash
tailscale ping vps-main
ssh "$VPS" true && echo ok      # SSH still uses the normal sshd, now over the tailnet
```

From here on use `$VPS`.

## 5. Create the folders **[yes]**

```bash
ssh -t "$VPS" 'sudo mkdir -p /srv/excalidraw/drawings /opt/excalidraw/releases \
  && sudo chown "$(id -u):$(id -g)" /srv/excalidraw/drawings \
  && sudo chown "$(id -u):$(id -g)" /opt/excalidraw/releases \
  && sudo chmod 755 /srv/excalidraw && sudo chmod 750 /srv/excalidraw/drawings'
```

(`ubuntu` is uid 1000, gid 1001 on `vps-main`.)

## 6. Migrate the drawings (32 MB) **[yes]**

The local stack is down, so nothing writes to `~/drawings` meanwhile. Don't run
agent-section scripts between this step and step 13.

```bash
rsync -a --info=stats1 ~/drawings/ "$VPS":/srv/excalidraw/drawings/
# verify: both sides must print the same hash
(cd ~/drawings && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum)
ssh "$VPS" 'cd /srv/excalidraw/drawings && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum'
```

`.drawings-root` is copied along; the file server refuses to start without it.
`rsync` without `--delete` never removes anything on the VPS.

## 7. Copy the release **[yes]**

```bash
rsync -a deploy/vps/release/ "$VPS":/opt/excalidraw/releases/"$REV"/
```

## 8. Start the containers **[yes]**

```bash
ssh -t "$VPS" 'cd /opt/excalidraw/releases/'"$REV"' && sudo FILES_UID=$(id -u) FILES_GID=$(id -g) docker compose up -d && sudo docker compose ps'
```

`FILES_UID`/`FILES_GID` make the file server run as `ubuntu` (1000:1001), the
owner of `/srv/excalidraw/drawings`.

Pulls `nginx:1.28-alpine` (~20 MB) and `node:22-alpine` (~55 MB).

## 9. Check on the VPS **[yes]** (read-only)

```bash
ssh "$VPS" 'curl -sf http://127.0.0.1:3000/ -o /dev/null && echo app ok;
  curl -sf http://127.0.0.1:3000/api/files | head -c 300; echo;
  curl -s -o /dev/null -w "rembg %{http_code}\n" -X POST http://127.0.0.1:3000/api/rembg/api/remove;
  ss -tln | grep -E ":(3000|80|443)\b"'
```

Expect `app ok`, a JSON list with `aws-data-engineer-associate`, `rembg 503`,
and port 3000 only on `127.0.0.1`.

## 10. Expose on the tailnet **[yes]**

```bash
ssh -t "$VPS" 'sudo tailscale serve --bg --https=443 http://127.0.0.1:3000 && sudo tailscale serve status'
```

Then from WSL **[local]**:

```bash
curl -sf "https://vps-main.$TAILNET.ts.net/api/files" | head -c 300; echo
```

and open `https://vps-main.<tailnet>.ts.net` in the browser (see "Reaching
it from Windows" below). The first HTTPS request fetches the certificate and
can take a few seconds. `tailscale serve` settings survive reboots.

Off switch: `sudo tailscale serve --https=443 off`.

## 11. Nightly backup to the S3 bucket **[yes]** per command

a) Credentials file (paste the five S3 values from `s3-main_*.env` into the
editor; nothing passes through a command line or the repo):

```bash
ssh -t "$VPS" 'sudo install -d -m 700 /etc/excalidraw \
  && sudo install -m 600 -o root -g root /dev/null /etc/excalidraw/backup.env \
  && sudo nano /etc/excalidraw/backup.env'
```

Keys: see `backup.env.example` (`ENDPOINT`, `REGION`, `BUCKET`,
`ACCESS_KEY_ID`, `SECRET_ACCESS_KEY`, and `RETENTION_DAYS=90` as decided
2026-12-02; optional `BACKUP_PREFIX`).

b) Install the script and the cron entry:

```bash
ssh -t "$VPS" "cd /opt/excalidraw/releases/$REV \
  && sudo install -m 700 -o root -g root backup-drawings.sh /usr/local/sbin/excalidraw-backup \
  && sudo install -m 644 -o root -g root excalidraw-backup.cron /etc/cron.d/excalidraw-backup"
```

c) First run by hand (uploads one ~10 MB archive to the bucket):

```bash
ssh -t "$VPS" 'sudo /usr/local/sbin/excalidraw-backup'
```

d) Confirm from WSL with the read-only `s3_status` tool **[local]**:

```bash
cd ~/tools/sumopod && SUMOPOD_SECRETS_DIR=~/hamish-mycroft/secrets/sumopod .venv/bin/python -m sumopod_mcp --call s3_status
```

Log on the VPS: `/var/log/excalidraw-backup.log`.

## 12. Tunnel: keep `http://localhost:3000` working in WSL **[yes]** (local)

Decision 2026-12-02: use the SSH tunnel for now. Through it the agent scripts,
`agy_sections.py` and the `excalidraw-files` MCP (default `EXCALIDRAW_URL`,
unchanged) all reach the VPS, and Windows can open `http://localhost:3000`.
Needs SSH **key** login to the VPS (`ssh "$VPS" true` without a password prompt).

Always-on, as a systemd user unit (restarts itself, starts with WSL):

```bash
mkdir -p ~/.config/systemd/user ~/.config/excalidraw
echo "VPS=$VPS" > ~/.config/excalidraw/tunnel.env
cp deploy/vps/excalidraw-tunnel.service ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now excalidraw-tunnel
curl -sf http://localhost:3000/api/files | head -c 300; echo
```

On demand instead: `deploy/vps/tunnel.sh "$VPS"` (foreground, Ctrl+C to stop).
Off: `systemctl --user disable --now excalidraw-tunnel`.

Don't start the old local Docker stack while the tunnel runs: both want port
3000 (`tunnel.sh` refuses to start if the port is taken; the unit retries every 10 s).

## 13. Retire the local folder and start the read-only copy **[yes]** (local)

Once steps 9–12 pass, rename the original folder so nothing edits a stale
copy, then create the mirror that the direct-read scripts use:

```bash
mv ~/drawings ~/drawings.pre-vps-20261202
deploy/vps/pull-drawings.sh "$VPS"
```

`pull-drawings.sh` makes `~/drawings` an exact copy of the VPS folder, marked
with `.vps-mirror`. Run it again before `validate.py`, `merge.mjs` or any
`--dry-run`. It refuses to touch a `~/drawings` without the marker, so it can't
overwrite the original. Never edit files in the mirror: writes go through the
API (the tunnel), and the next pull overwrites local changes.

Keep `~/drawings.pre-vps-20261202` until a few nightly backups exist.

## 14. Optional later: MCP straight to the tailnet URL **[yes]** (local config change)

Prepared, not chosen for now (the tunnel covers it). Use it if you want the MCP
to work without the tunnel:

```bash
deploy/vps/switch-mcp.sh url "https://vps-main.$TAILNET.ts.net"          # prints the commands
deploy/vps/switch-mcp.sh url "https://vps-main.$TAILNET.ts.net" --apply  # runs them
deploy/vps/switch-mcp.sh local --apply                                   # back to the default
```

It re-registers `excalidraw-files` in `~/.claude-profiles/personal`,
`~/.claude-profiles/kaltimku` and `~/.claude.json`. Restart the Claude
sessions afterwards and check with `list_drawings`. For agy:
`agy mcp remove excalidraw-files`, then add it again with
`EXCALIDRAW_URL` set the same way.

## Updating later

```bash
deploy/vps/package.sh                                                  # [local]
REV=$(cat deploy/vps/release/REVISION)
rsync -a deploy/vps/release/ "$VPS":/opt/excalidraw/releases/"$REV"/   # [yes]
ssh -t "$VPS" 'cd /opt/excalidraw/releases/'"$REV"' && sudo FILES_UID=$(id -u) FILES_GID=$(id -g) docker compose up -d'   # [yes]
```

Compose recreates both containers with the new mounts (the project name is
always `excalidraw`). Rollback: the same `docker compose up -d` from the
previous release folder. Old release folders are ~50 MB each; remove them by
hand when you no longer need them **[yes]**.

## Restore from a backup **[yes]**

```bash
ssh -t "$VPS" 'sudo bash -c ". /etc/excalidraw/backup.env; export RCLONE_CONFIG_B_TYPE=s3 RCLONE_CONFIG_B_PROVIDER=Other RCLONE_CONFIG_B_ENDPOINT=\$ENDPOINT RCLONE_CONFIG_B_REGION=\${REGION:-us-east-1} RCLONE_CONFIG_B_ACCESS_KEY_ID=\$ACCESS_KEY_ID RCLONE_CONFIG_B_SECRET_ACCESS_KEY=\$SECRET_ACCESS_KEY RCLONE_CONFIG_B_FORCE_PATH_STYLE=true; rclone lsl b:\$BUCKET/\${BACKUP_PREFIX:-excalidraw/drawings}/ | tail -5"'
```

Then copy one archive down with `rclone copyto` the same way, unpack it into a
new folder (`/srv/excalidraw/restore-<date>`), and copy single drawings back
into `/srv/excalidraw/drawings/` (they appear in the Files tab within 5 s).
Never unpack over the live folder.

## Reaching it from Windows / WSL

- **WSL**: Tailscale already runs inside WSL (node `<wsl-node>`), so
  `https://vps-main.<tailnet>.ts.net` works from WSL as soon as step 3 is done.
- **Windows browser**, either:
  1. install the Tailscale Windows app and sign in to the same tailnet (the
     Windows node `<windows-node>` is registered but offline for 159 days), then
     open `https://vps-main.<tailnet>.ts.net`; or
  2. without Tailscale on Windows: with the tunnel from step 12 running, open
     `http://localhost:3000` (WSL forwards localhost ports to Windows).
     **This is the setup in use (2026-12-02):** Thomas has no admin rights to
     install Tailscale on Windows. Verified: Windows `curl.exe` gets 200 from
     `http://localhost:3000`. The tunnel unit runs with user lingering on, so it
     stays up while WSL runs, without an open terminal.
- HTTPS certificates must be enabled for the tailnet (they are: the WSL node
  already has a cert domain). MagicDNS must be on.
