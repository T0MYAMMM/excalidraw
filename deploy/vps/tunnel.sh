#!/usr/bin/env bash
# Forwards local port 3000 (WSL) to the app on the VPS over the tailnet, so
# everything that uses http://localhost:3000 keeps working after the move:
# the agent-section scripts, agy_sections.py, the excalidraw-files MCP (its
# default EXCALIDRAW_URL) and a Windows browser on http://localhost:3000.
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
local_port=${LOCAL_PORT:-3000}

if ss -tln | grep -q "127.0.0.1:$local_port "; then
  echo "port $local_port is already in use (tunnel already running, or a local stack?)" >&2
  exit 1
fi

exec ssh -N \
  -o ExitOnForwardFailure=yes \
  -o ServerAliveInterval=30 \
  -o ServerAliveCountMax=3 \
  -L "127.0.0.1:$local_port:127.0.0.1:3000" \
  "$vps"
