#!/usr/bin/env bash
# AI Brain Backup CLI (macOS + Linux).
#   brain-backup [run]   run encrypted backup (default, used by scheduler)
#   brain-backup status  show last backup time, age, repo, snapshot count
#   brain-backup list    list snapshots
#   brain-backup verify  check repo integrity + temp restore + JSONL validation
#   brain-backup doctor  diagnose restic, config permissions, repo, scheduler
#   brain-backup help    show usage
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

log() {
  mkdir -p "$STATE_DIR" "$(dirname "$LOG_FILE")"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"
}
die() { echo "ERROR: $*" >&2; exit 1; }

load_env() {
  [[ -f "$ENV_FILE" ]] || die "missing $ENV_FILE (run install.sh)"
  command -v restic >/dev/null || die "restic not installed (run install.sh)"
  set -a
  # shellcheck disable=SC1090
  source "$ENV_FILE"
  set +a
  [[ -n "${RESTIC_REPOSITORY:-}" ]] || die "RESTIC_REPOSITORY unset in $ENV_FILE"
  [[ -n "${RESTIC_PASSWORD_FILE:-}${RESTIC_PASSWORD:-}${RESTIC_PASSWORD_COMMAND:-}" ]] \
    || die "no RESTIC_PASSWORD* set in $ENV_FILE"
}

cmd_run() {
  mkdir -p "$STATE_DIR" "$(dirname "$LOG_FILE")"
  [[ -f "$ENV_FILE" ]] || { log "ERROR: missing $ENV_FILE (run install.sh)"; exit 1; }
  [[ -f "$PATHS_FILE" && -f "$EXCLUDES_FILE" ]] || { log "ERROR: missing paths/excludes in $CONF_DIR (run install.sh)"; exit 1; }
  command -v restic >/dev/null || { log "ERROR: restic not installed (run install.sh)"; exit 1; }
  load_env

  local paths=() p
  while IFS= read -r p || [[ -n "$p" ]]; do
    [[ -z "$p" || "$p" =~ ^[[:space:]]*# ]] && continue
    p="${p/\$HOME/$HOME}"
    if [[ -e "$p" ]]; then paths+=("$p"); else log "skip (not present): $p"; fi
  done < "$PATHS_FILE"
  [[ ${#paths[@]} -gt 0 ]] || { log "ERROR: no existing paths to back up"; exit 1; }

  log "Backing up ${#paths[@]} paths -> $RESTIC_REPOSITORY"
  restic backup "${paths[@]}" --exclude-file "$EXCLUDES_FILE" --tag brain 2>&1 | tee -a "$LOG_FILE"

  # Weekly prune (Sunday): keep daily 14 / weekly 8 / monthly 12
  if [[ "$(date +%u)" == "7" ]]; then
    log "Weekly prune..."
    restic forget --tag brain --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune 2>&1 | tee -a "$LOG_FILE"
  fi

  touch "$STATE_DIR/last-success"
  log "OK backup complete."
}

cmd_status() {
  load_env
  echo "Repository: $RESTIC_REPOSITORY"
  if [[ -f "$STATE_DIR/last-success" ]]; then
    local now mtime age_h
    now="$(date +%s)"
    if [[ "$(uname -s)" == "Darwin" ]]; then
      mtime="$(stat -f %m "$STATE_DIR/last-success")"
    else
      mtime="$(stat -c %Y "$STATE_DIR/last-success")"
    fi
    age_h="$(( (now - mtime) / 3600 ))"
    echo "Last backup: ${age_h}h ago ($(date -r "$mtime" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || date -d "@$mtime" '+%Y-%m-%d %H:%M:%S'))"
    if [[ "$age_h" -ge 48 ]]; then
      echo "WARNING: last backup is older than 48 hours"
    fi
  else
    echo "Last backup: never (no $STATE_DIR/last-success)"
  fi
  echo "Latest snapshot:"
  restic snapshots --tag brain --latest 1
}

cmd_list() {
  load_env
  restic snapshots --tag brain
}

cmd_verify() {
  load_env
  echo "==> 1/3 Checking repository integrity"
  restic check

  echo "==> 2/3 Test-restoring latest snapshot to private temp dir"
  local listing old_home target files jsonl_count bad_jsonl=0 f
  listing="$(restic ls latest)"
  old_home="$(sed -n 's|^\(/.*\)/\.config/brain-backup$|\1|p' <<<"$listing" | sed -n 1p)"
  [[ -n "$old_home" ]] || die "cannot locate home directory in latest snapshot"

  target="$(mktemp -d "${TMPDIR:-/tmp}/brain-verify.XXXXXX")"
  trap 'rm -rf "${target:-}"' EXIT
  restic restore "latest:$old_home" --target "$target" >/dev/null

  files="$(find "$target" -type f | wc -l | tr -d ' ')"
  jsonl_count="$(find "$target" -name '*.jsonl' | wc -l | tr -d ' ')"
  echo "Restored files: $files (transcripts: $jsonl_count)"
  [[ "$files" -gt 0 ]] || die "verify restored 0 files"

  echo "==> 3/3 Validating JSONL transcripts"
  if [[ "$jsonl_count" -gt 0 ]] && command -v python3 >/dev/null; then
    while IFS= read -r f; do
      if ! python3 -c '
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    for line in fh:
        line = line.strip()
        if line:
            json.loads(line)
' "$f" 2>/dev/null; then
        echo "WARN: invalid JSONL: $f"
        bad_jsonl=$((bad_jsonl + 1))
      fi
    done < <(find "$target" -name '*.jsonl')
    [[ "$bad_jsonl" -eq 0 ]] || die "$bad_jsonl transcript file(s) failed JSONL validation"
    echo "JSONL valid: $jsonl_count file(s)"
  else
    echo "JSONL check skipped (count=$jsonl_count)"
  fi

  rm -rf "$target"
  trap - EXIT
  echo "VERIFY OK"
}

cmd_doctor() {
  local issues=0
  echo "==> AI Brain Backup Doctor"

  if command -v restic >/dev/null; then
    local ver major minor
    ver="$(restic version | awk '{print $2}')"
    major="$(echo "$ver" | cut -d. -f1)"
    minor="$(echo "$ver" | cut -d. -f2)"
    if [[ "$major" -gt 0 || ( "$major" -eq 0 && "$minor" -ge 16 ) ]]; then
      echo "[OK]   restic $ver (>= 0.16)"
    else
      echo "[FAIL] restic $ver is too old (need >= 0.16)"
      issues=$((issues + 1))
    fi
  else
    echo "[FAIL] restic not installed"
    issues=$((issues + 1))
  fi

  if [[ -f "$ENV_FILE" ]]; then
    local perm
    if [[ "$(uname -s)" == "Darwin" ]]; then
      perm="$(stat -f %Lp "$ENV_FILE")"
    else
      perm="$(stat -c %a "$ENV_FILE")"
    fi
    if [[ "$perm" == "600" ]]; then
      echo "[OK]   $ENV_FILE (mode 600)"
    else
      echo "[WARN] $ENV_FILE mode is $perm (recommend: chmod 600)"
    fi
  else
    echo "[FAIL] missing $ENV_FILE"
    issues=$((issues + 1))
  fi

  if [[ -f "$ENV_FILE" ]] && command -v restic >/dev/null; then
    if (
      set -a
      # shellcheck disable=SC1090
      source "$ENV_FILE"
      set +a
      restic cat config >/dev/null 2>&1
    ); then
      echo "[OK]   repository reachable and password valid"
    else
      echo "[FAIL] cannot open repository (check restic.env / password / network)"
      issues=$((issues + 1))
    fi
  fi

  if [[ -f "$STATE_DIR/last-success" ]]; then
    local now mtime age_h
    now="$(date +%s)"
    if [[ "$(uname -s)" == "Darwin" ]]; then
      mtime="$(stat -f %m "$STATE_DIR/last-success")"
    else
      mtime="$(stat -c %Y "$STATE_DIR/last-success")"
    fi
    age_h="$(( (now - mtime) / 3600 ))"
    if [[ "$age_h" -lt 48 ]]; then
      echo "[OK]   last backup ${age_h}h ago"
    else
      echo "[WARN] last backup ${age_h}h ago (>48h)"
    fi
  else
    echo "[WARN] no backup completed yet"
  fi

  case "$(uname -s)" in
    Darwin)
      if launchctl list 2>/dev/null | grep -q 'brain-backup'; then
        echo "[OK]   launchd job loaded"
      else
        echo "[WARN] launchd job not loaded (run ./install.sh)"
      fi
      ;;
    *)
      if systemctl --user is-enabled brain-backup.timer >/dev/null 2>&1; then
        echo "[OK]   systemd user timer enabled"
      elif crontab -l 2>/dev/null | grep -q 'brain-backup'; then
        echo "[OK]   cron job installed"
      else
        echo "[WARN] no daily schedule found (run ./install.sh)"
      fi
      ;;
  esac

  if [[ "$issues" -eq 0 ]]; then
    echo "DOCTOR OK"
  else
    echo "DOCTOR FOUND $issues ISSUE(S)"
    exit 1
  fi
}

cmd_help() {
  cat <<'EOF'
Usage: ai-brain-backup [command]

Commands:
  run     Run encrypted backup now (default when no command is given)
  status  Show repository, last backup age, and latest snapshot
  list    List all snapshots
  verify  Run restic check, test-restore latest snapshot, and validate JSONL transcripts
  doctor  Diagnose restic version, config permissions, repository, and scheduler
  help    Show this help
EOF
}

case "${1:-run}" in
  run)           cmd_run ;;
  status)        cmd_status ;;
  list)          cmd_list ;;
  verify)        cmd_verify ;;
  doctor)        cmd_doctor ;;
  help|-h|--help) cmd_help ;;
  *) echo "Unknown command: $1" >&2; cmd_help >&2; exit 1 ;;
esac
