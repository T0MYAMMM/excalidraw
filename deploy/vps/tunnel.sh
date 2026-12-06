#!/usr/bin/env bash
# Forwards local port 3579 (WSL) to the app on the VPS (127.0.0.1:3579) over
# the tailnet. The agent-section scripts, agy_sections.py, the excalidraw-files
# MCP (EXCALIDRAW_URL=http://localhost:3579) and a Windows browser use it.
#
#   deploy/vps/tunnel.sh <user>@vps-main     # or set VPS=<user>@vps-main
#
# Runs in the foreground until Ctrl+C. For an always-on tunnel use the
# systemd user unit excalidraw-tunnel.service (see RUNBOOK.md).
# Needs SSH key login to the VPS (no password prompt in the background).
set -euo pipefail

vps=${1:-${VPS:-}}
[[ -n $vps ]] || {
  echo "usage: $0 <user>@vps-main   (or set VPS)" >&2
  exit 1
}
local_port=${LOCAL_PORT:-3579}

for p in "$local_port"; do
  if ss -tln | grep -q "127.0.0.1:$p "; then
    echo "port $p is already in use (tunnel already running, or a local stack?)" >&2
    exit 1
  fi
done

exec ssh -N \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=3 \
  -L "127.0.0.1:$local_port:127.0.0.1:3579" \
  "$vps"
