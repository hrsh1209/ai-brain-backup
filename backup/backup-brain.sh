#!/usr/bin/env bash
# Daily brain backup -> restic (encrypted). macOS + Linux. Run by the scheduler or manually.
set -euo pipefail

CONF_DIR="$HOME/.config/brain-backup"
STATE_DIR="$HOME/.local/state/brain-backup"
ENV_FILE="${BRAIN_BACKUP_ENV:-$CONF_DIR/restic.env}"
PATHS_FILE="$CONF_DIR/paths.txt"
EXCLUDES_FILE="$CONF_DIR/excludes.txt"
case "$(uname -s)" in
  Darwin) DEFAULT_LOG="$HOME/Library/Logs/brain-backup.log" ;;
  *)      DEFAULT_LOG="$STATE_DIR/brain-backup.log" ;;
esac
LOG_FILE="${BRAIN_BACKUP_LOG:-$DEFAULT_LOG}"

mkdir -p "$STATE_DIR" "$(dirname "$LOG_FILE")"
log() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"; }
die() { log "ERROR: $*"; exit 1; }

[[ -f "$ENV_FILE" ]] || die "missing $ENV_FILE (run install.sh)"
[[ -f "$PATHS_FILE" && -f "$EXCLUDES_FILE" ]] || die "missing paths/excludes in $CONF_DIR (run install.sh)"
command -v restic >/dev/null || die "restic not installed (run install.sh)"

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a
[[ -n "${RESTIC_REPOSITORY:-}" ]] || die "RESTIC_REPOSITORY unset in $ENV_FILE"
[[ -n "${RESTIC_PASSWORD_FILE:-}${RESTIC_PASSWORD:-}${RESTIC_PASSWORD_COMMAND:-}" ]] \
  || die "no RESTIC_PASSWORD* set in $ENV_FILE"

PATHS=()
while IFS= read -r p || [[ -n "$p" ]]; do
  [[ -z "$p" || "$p" =~ ^[[:space:]]*# ]] && continue
  p="${p/\$HOME/$HOME}"
  if [[ -e "$p" ]]; then PATHS+=("$p"); else log "skip (not present): $p"; fi
done < "$PATHS_FILE"
[[ ${#PATHS[@]} -gt 0 ]] || die "no existing paths to back up"

log "Backing up ${#PATHS[@]} paths -> $RESTIC_REPOSITORY"
restic backup "${PATHS[@]}" --exclude-file "$EXCLUDES_FILE" --tag brain 2>&1 | tee -a "$LOG_FILE"

# Weekly prune (Sunday): keep daily 14 / weekly 8 / monthly 12
if [[ "$(date +%u)" == "7" ]]; then
  log "Weekly prune..."
  restic forget --tag brain --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune 2>&1 | tee -a "$LOG_FILE"
fi

touch "$STATE_DIR/last-success"
log "OK backup complete."
