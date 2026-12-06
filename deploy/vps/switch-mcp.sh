#!/usr/bin/env bash
# Re-registers the excalidraw-files MCP server (user scope) in every Claude
# config on this machine: ~/.claude-profiles/{personal,kaltimku} and ~/.claude.json.
#
#   deploy/vps/switch-mcp.sh local                       # default URL (localhost:3000; the tunnel serves 3579, so prefer: url http://localhost:3579)
#   deploy/vps/switch-mcp.sh url https://vps-main.<tailnet>.ts.net
#   ... --apply                                          # without it, only prints the commands
#
# Restart Claude sessions afterwards. agy is not touched (see RUNBOOK.md).
set -euo pipefail

mode=${1:-}
url=""
apply=0
case $mode in
  local) shift ;;
  url)
    url=${2:-}
    [[ $url =~ ^https?:// ]] || {
      echo "url mode needs an http(s) URL" >&2
      exit 1
    }
    shift 2
    ;;
  *)
    echo "usage: $0 local|url <URL> [--apply]" >&2
    exit 1
    ;;
esac
[[ ${1:-} == --apply ]] && apply=1

index=${MCP_INDEX:-$HOME/references/diagramming/excalidraw/mcp-server/index.mjs}
[[ -f $index ]] || {
  echo "$index not found (set MCP_INDEX)" >&2
  exit 1
}

env_args=()
[[ -n $url ]] && env_args=(-e "EXCALIDRAW_URL=$url")

run() {
  if ((apply)); then
    "$@"
  else
    printf '%q ' "$@"
    echo
  fi
}

for dir in "$HOME/.claude-profiles/personal" "$HOME/.claude-profiles/kaltimku" ""; do
  if [[ -n $dir ]]; then
    [[ -d $dir ]] || continue
    prefix=(env "CLAUDE_CONFIG_DIR=$dir")
  else
    prefix=(env -u CLAUDE_CONFIG_DIR)
  fi
  run "${prefix[@]}" claude mcp remove excalidraw-files --scope user || true
  run "${prefix[@]}" claude mcp add excalidraw-files --scope user "${env_args[@]}" -- node "$index"
done
((apply)) || echo "(dry run: add --apply to run these)"
