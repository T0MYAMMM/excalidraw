#!/usr/bin/env bash
# Installs Tailscale on the VPS and joins the tailnet. Run as root on the VPS:
#
#   sudo ./tailscale-setup.sh                      # asks for the auth key
#   sudo TS_AUTHKEY=... ./tailscale-setup.sh       # or takes it from the env
#
# The auth key is never stored: it goes to `tailscale up` through a temporary
# 0600 file (not the command line, so it doesn't show in `ps`) that is removed
# on exit. Safe to re-run: it skips the install and the login when done.
#
# It does not expose the app; that is the separate `tailscale serve` step in
# RUNBOOK.md.
set -euo pipefail

[[ $EUID -eq 0 ]] || {
  echo "run with sudo" >&2
  exit 1
}
hostname=${TS_HOSTNAME:-vps-main}

if ! command -v tailscale >/dev/null 2>&1; then
  # official installer: adds Tailscale's apt repository and installs the package
  curl -fsSL https://tailscale.com/install.sh | sh
fi
systemctl enable --now tailscaled

if tailscale status --json 2>/dev/null | grep -q '"BackendState": *"Running"'; then
  echo "already logged in to the tailnet"
else
  key=${TS_AUTHKEY:-}
  unset TS_AUTHKEY
  if [[ -z $key ]]; then
    read -rsp "Tailscale auth key: " key
    echo
  fi
  [[ -n $key ]] || {
    echo "no auth key given" >&2
    exit 1
  }
  keyfile=$(mktemp)
  trap 'rm -f "$keyfile"' EXIT
  chmod 600 "$keyfile"
  printf '%s' "$key" >"$keyfile"
  unset key
  tailscale up --auth-key="file:$keyfile" --hostname="$hostname"
fi

echo "tailnet IPv4: $(tailscale ip -4)"
tailscale status --self --peers=false
