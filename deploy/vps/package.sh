#!/usr/bin/env bash
# Builds the Excalidraw app in WSL and assembles a release for the VPS.
#
#   deploy/vps/package.sh              # yarn install + production build + package
#   SKIP_BUILD=1 deploy/vps/package.sh # package the existing excalidraw-app/build
#
# Output (both gitignored):
#   deploy/vps/release/                    the folder to copy to the VPS
#   deploy/vps/excalidraw-<rev>.tar.gz     the same folder as one archive
#
# Local only: it never contacts the VPS. RUNBOOK.md has the copy step.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd "$here/../.." && pwd)
out="$here/release"

if command -v yarn >/dev/null 2>&1; then
  yarn_cmd=(yarn)
else
  export COREPACK_ENABLE_DOWNLOAD_PROMPT=0
  yarn_cmd=(corepack yarn)
fi

if [[ ${SKIP_BUILD:-0} != 1 ]]; then
  (
    cd "$repo"
    "${yarn_cmd[@]}" install --frozen-lockfile --network-timeout 600000
    # NODE_ENV only for the build: during install it would skip devDependencies
    NODE_ENV=production "${yarn_cmd[@]}" build:app:docker
  )
fi

build="$repo/excalidraw-app/build"
[[ -f $build/index.html ]] || {
  echo "no build at $build; run without SKIP_BUILD=1" >&2
  exit 1
}

rev=$(git -C "$repo" rev-parse --short HEAD)
if [[ -n $(git -C "$repo" status --porcelain -- excalidraw-app packages file-server deploy/vps) ]]; then
  rev="$rev-dirty"
fi

# release/ is this script's own output folder (gitignored)
rm -rf "$out"
mkdir -p "$out/file-server"
cp -r "$build" "$out/html"
cp "$here/docker-compose.yml" "$here/nginx.conf" "$here/tailscale-setup.sh" \
  "$here/backup-drawings.sh" "$here/backup.env.example" "$here/excalidraw-backup.cron" \
  "$out/"
cp "$repo/file-server/server.mjs" "$out/file-server/"
echo "$rev" >"$out/REVISION"

tarball="$here/excalidraw-$rev.tar.gz"
tar -C "$out" -czf "$tarball" .
echo "release $rev: $out ($(du -sh "$out" | cut -f1)), archive $tarball"
