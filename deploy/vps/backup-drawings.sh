#!/usr/bin/env bash
# Nightly backup of the drawings folder to the SumoPod S3 bucket.
# Runs as root on the VPS (installed as /usr/local/sbin/excalidraw-backup,
# started by /etc/cron.d/excalidraw-backup).
#
# Credentials come from a root-only env file at run time, default
# /etc/excalidraw/backup.env (see backup.env.example). Nothing is stored in
# the repo or passed on a command line: rclone reads its S3 settings from
# environment variables.
#
# Each run uploads one archive: <bucket>/<BACKUP_PREFIX>/drawings-<UTC stamp>.tar.gz
# Old archives are only deleted when RETENTION_DAYS is set in the env file.
set -euo pipefail

env_file=${BACKUP_ENV:-/etc/excalidraw/backup.env}
drawings=${DRAWINGS_DIR:-/srv/excalidraw/drawings}

die() {
  echo "excalidraw-backup: $*" >&2
  exit 1
}

[[ -f $env_file ]] || die "$env_file not found"
[[ $(stat -c '%u %a' "$env_file") == "0 600" ]] || die "$env_file must be owned by root with mode 600"
[[ -f $drawings/.drawings-root ]] || die "$drawings/.drawings-root not found; wrong or unmounted folder"
command -v rclone >/dev/null 2>&1 || die "rclone is not installed"

set -a
# shellcheck source=/dev/null
. "$env_file"
set +a
: "${ENDPOINT:?ENDPOINT missing in $env_file}"
: "${BUCKET:?BUCKET missing in $env_file}"
: "${ACCESS_KEY_ID:?ACCESS_KEY_ID missing in $env_file}"
: "${SECRET_ACCESS_KEY:?SECRET_ACCESS_KEY missing in $env_file}"
prefix=${BACKUP_PREFIX:-excalidraw/drawings}

# rclone remote "backup:" defined entirely through the environment
export RCLONE_CONFIG_BACKUP_TYPE=s3
export RCLONE_CONFIG_BACKUP_PROVIDER=Other
export RCLONE_CONFIG_BACKUP_ENDPOINT=$ENDPOINT
export RCLONE_CONFIG_BACKUP_REGION=${REGION:-us-east-1}
export RCLONE_CONFIG_BACKUP_ACCESS_KEY_ID=$ACCESS_KEY_ID
export RCLONE_CONFIG_BACKUP_SECRET_ACCESS_KEY=$SECRET_ACCESS_KEY
export RCLONE_CONFIG_BACKUP_FORCE_PATH_STYLE=true
export RCLONE_CONFIG_BACKUP_NO_CHECK_BUCKET=true

stamp=$(date -u +%Y%m%dT%H%M%SZ)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
archive="$tmp/drawings-$stamp.tar.gz"

# the file server writes through <name>.<uuid>.tmp + rename, so every
# .excalidraw file is complete; half-written temp files are skipped
tar -C "$drawings" --exclude='*.tmp' -czf "$archive" .
rclone copyto "$archive" "backup:$BUCKET/$prefix/drawings-$stamp.tar.gz"
echo "$(date -Is) uploaded drawings-$stamp.tar.gz ($(du -h "$archive" | cut -f1)) to $BUCKET/$prefix/"

if [[ -n ${RETENTION_DAYS:-} ]]; then
  [[ $RETENTION_DAYS =~ ^[0-9]+$ && $RETENTION_DAYS -ge 7 ]] || die "RETENTION_DAYS must be a number >= 7"
  rclone delete --min-age "${RETENTION_DAYS}d" --include 'drawings-*.tar.gz' "backup:$BUCKET/$prefix/"
  echo "$(date -Is) deleted archives older than $RETENTION_DAYS days"
fi
