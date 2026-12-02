#!/usr/bin/env bash
# Refreshes a read-only local copy of the VPS drawings in ~/drawings, for the
# agent-section scripts that read files directly (validate.py, merge.mjs and
# every --dry-run). Writes still go through the API (tunnel) to the VPS.
#
#   deploy/vps/pull-drawings.sh <user>@vps-main   # or set VPS=<user>@vps-main
#
# The copy is marked with a `.vps-mirror` file. The script refuses to touch a
# ~/drawings folder without that marker, so it can never overwrite the
# original pre-migration folder (RUNBOOK step 13 renames that one first).
set -euo pipefail

vps=${1:-${VPS:-}}
[[ -n $vps ]] || {
  echo "usage: $0 <user>@vps-main   (or set VPS)" >&2
  exit 1
}
mirror=${MIRROR_DIR:-$HOME/drawings}
remote=${REMOTE_DIR:-/srv/excalidraw/drawings}

if [[ -e $mirror && ! -f $mirror/.vps-mirror ]]; then
  echo "$mirror exists and is not a VPS mirror (no .vps-mirror file)." >&2
  echo "Rename it first (RUNBOOK step 13), or set MIRROR_DIR." >&2
  exit 1
fi
mkdir -p "$mirror"
touch "$mirror/.vps-mirror"

# --delete keeps the copy identical to the VPS; it only ever acts inside the
# marked mirror folder. .vps-mirror is local-only and excluded from deletion.
rsync -a --delete --exclude=.vps-mirror --exclude='*.tmp' \
  "$vps:$remote/" "$mirror/"
echo "mirror updated: $mirror ($(find "$mirror" -maxdepth 1 -name '*.excalidraw' | wc -l) drawings)"
