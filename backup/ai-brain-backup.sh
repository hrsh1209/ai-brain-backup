#!/usr/bin/env bash
# AI Brain Backup CLI (macOS + Linux).
#   ai-brain-backup [run]   run encrypted backup (default, used by scheduler)
#   ai-brain-backup status  show last backup time, age, repo, snapshot count
#   ai-brain-backup list    list snapshots
#   ai-brain-backup verify  check repo integrity + temp restore + JSONL validation
#   ai-brain-backup doctor  diagnose restic, config permissions, repo, scheduler
#   ai-brain-backup reconnect  relink restored Cursor chats after cloning more projects
#   ai-brain-backup help    show usage
set -euo pipefail

CONF_DIR="$HOME/.config/ai-brain-backup"
STATE_DIR="$HOME/.local/state/ai-brain-backup"
ENV_FILE="${AI_BRAIN_BACKUP_ENV:-$CONF_DIR/restic.env}"
PATHS_FILE="$CONF_DIR/paths.txt"
EXCLUDES_FILE="$CONF_DIR/excludes.txt"
SECRETS_FILE="$CONF_DIR/excludes-secrets.txt"  # present only when secrets are left out
case "$(uname -s)" in
  Darwin) DEFAULT_LOG="$HOME/Library/Logs/ai-brain-backup.log"; CURSOR_DIR="$HOME/Library/Application Support/Cursor" ;;
  *)      DEFAULT_LOG="$STATE_DIR/ai-brain-backup.log"; CURSOR_DIR="$HOME/.config/Cursor" ;;
esac
CURSOR_DB="$CURSOR_DIR/User/globalStorage/state.vscdb"
CURSOR_COPY="$CONF_DIR/cursor-state.vscdb"  # exists only while a backup runs
CURSOR_TOOL="$HOME/.local/bin/ai-brain-backup-cursor.py"
LOG_FILE="${AI_BRAIN_BACKUP_LOG:-$DEFAULT_LOG}"

log() {
  mkdir -p "$STATE_DIR" "$(dirname "$LOG_FILE")"
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"
}
die() { echo "ERROR: $*" >&2; exit 1; }
has_python() { python3 -c 'import sqlite3, sys; sys.exit(sys.version_info < (3, 9))' >/dev/null 2>&1; }

notify_failure() {
  local msg="$1"
  [[ "${AI_BRAIN_NO_NOTIFY:-0}" == "1" ]] && return 0
  case "$(uname -s)" in
    Darwin)
      command -v osascript >/dev/null && \
        osascript -e "display notification \"$msg\" with title \"AI Brain Backup Failed\"" >/dev/null 2>&1 || true
      ;;
    *)
      if command -v notify-send >/dev/null && [[ -n "${DISPLAY:-}${DBUS_SESSION_BUS_ADDRESS:-}" ]]; then
        notify-send "AI Brain Backup Failed" "$msg" >/dev/null 2>&1 || true
      fi
      ;;
  esac
  if [[ -n "${AI_BRAIN_NOTIFY_WEBHOOK:-}" ]] && command -v curl >/dev/null; then
    local host payload
    host="$(hostname -s 2>/dev/null || hostname)"
    payload="{\"text\":\"[ai-brain-backup] FAILED on ${host}: ${msg}\",\"content\":\"[ai-brain-backup] FAILED on ${host}: ${msg}\"}"
    curl -fsS -m 10 -X POST -H 'Content-Type: application/json' -d "$payload" "$AI_BRAIN_NOTIFY_WEBHOOK" >/dev/null 2>&1 || true
  fi
}

write_manifest() {
  local count="$1" cursor_chats="$2" ver host entry tools=""
  for entry in cursor:.cursor claude-code:.claude codex:.codex gemini-cli:.gemini copilot-cli:.copilot \
    continue:.continue opencode:.config/opencode windsurf:.codeium/windsurf; do
    if [[ -d "$HOME/${entry#*:}" ]]; then tools+="${tools:+, }\"${entry%%:*}\""; fi
  done
  ver="$(restic version | awk '{print $2}')"
  host="$(hostname -s 2>/dev/null || hostname)"
  cat > "$CONF_DIR/manifest.json" <<EOF
{
  "schema": 1,
  "timestamp": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')",
  "hostname": "$host",
  "os": "$(uname -s)",
  "arch": "$(uname -m)",
  "restic_version": "$ver",
  "tools": [$tools],
  "cursor_chats": "$cursor_chats",
  "paths_count": $count
}
EOF
}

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
  local backup_ok=0
  trap 'rm -f "$CURSOR_COPY" "$CURSOR_COPY"-*; [[ "${backup_ok:-0}" == "1" ]] || notify_failure "Backup failed (check $LOG_FILE)"' EXIT
  [[ -f "$ENV_FILE" ]] || { log "ERROR: missing $ENV_FILE (run install.sh)"; exit 1; }
  [[ -f "$PATHS_FILE" && -f "$EXCLUDES_FILE" ]] || { log "ERROR: missing paths/excludes in $CONF_DIR (run install.sh)"; exit 1; }
  command -v restic >/dev/null || { log "ERROR: restic not installed (run install.sh)"; exit 1; }
  load_env

  local paths=() p line secrets=""
  if [[ -f "$SECRETS_FILE" ]]; then
    while IFS= read -r line; do secrets+="${line/\$HOME/$HOME}"$'\n'; done < "$SECRETS_FILE"
  fi
  # Cursor may be writing to its chat database, so back up a consistent copy instead of the file.
  local cursor_chats="none" cursor_failed=0 cursor_args=("$CURSOR_DB" "$CURSOR_COPY")
  if [[ -n "$secrets" ]]; then cursor_args+=(--skip-secrets); fi
  if [[ ! -f "$CURSOR_DB" ]]; then :
  elif [[ "${AI_BRAIN_SKIP_CURSOR_CHATS:-0}" == "1" ]]; then cursor_chats="skipped"
  elif ! has_python; then
    cursor_chats="missing"
    log "WARNING: Cursor chats are NOT in this backup: Python 3.9 or newer is needed (run install.sh)"
  elif python3 "$CURSOR_TOOL" export "${cursor_args[@]}" 2>&1 | tee -a "$LOG_FILE"; then cursor_chats="included"
  else
    cursor_chats="missing"; cursor_failed=1
    rm -f "$CURSOR_COPY" "$CURSOR_COPY"-*
    log "ERROR: could not copy the Cursor chats; backing up everything else"
  fi

  while IFS= read -r p || [[ -n "$p" ]]; do
    [[ -z "$p" || "$p" =~ ^[[:space:]]*# ]] && continue
    p="${p/\$HOME/$HOME}"
    [[ "$p" == "$CURSOR_DB"* ]] && continue  # covered by the copy
    # restic does not apply excludes to paths named directly, so drop those here.
    if [[ -n "$secrets" ]] && grep -qxF -- "${p%/}" <<<"$secrets"; then continue; fi
    if [[ -e "$p" ]]; then paths+=("$p"); else log "skip (not present): $p"; fi
  done < "$PATHS_FILE"
  [[ ${#paths[@]} -gt 0 ]] || { log "ERROR: no existing paths to back up"; exit 1; }

  write_manifest "${#paths[@]}" "$cursor_chats"
  log "Backing up ${#paths[@]} paths -> $RESTIC_REPOSITORY"
  local excludes=(--exclude-file "$EXCLUDES_FILE" --exclude "$CURSOR_DB*")
  if [[ -f "$SECRETS_FILE" ]]; then
    excludes+=(--exclude-file "$SECRETS_FILE")
    log "Leaving out SSH keys and login files"
  fi
  restic backup "${paths[@]}" "${excludes[@]}" --tag ai-brain 2>&1 | tee -a "$LOG_FILE"

  rm -f "$CURSOR_COPY" "$CURSOR_COPY"-*

  # Weekly prune (Sunday): configurable via AI_BRAIN_KEEP_DAILY/WEEKLY/MONTHLY
  if [[ "$(date +%u)" == "7" ]]; then
    local kd="${AI_BRAIN_KEEP_DAILY:-14}" kw="${AI_BRAIN_KEEP_WEEKLY:-8}" km="${AI_BRAIN_KEEP_MONTHLY:-12}"
    log "Weekly prune (daily=$kd weekly=$kw monthly=$km)..."
    restic forget --tag ai-brain --keep-daily "$kd" --keep-weekly "$kw" --keep-monthly "$km" --prune 2>&1 | tee -a "$LOG_FILE"
  fi

  [[ "$cursor_failed" == "0" ]] || { log "ERROR: backup finished without the Cursor chats"; exit 1; }
  backup_ok=1
  trap - EXIT
  touch "$STATE_DIR/last-success"
  log "OK backup complete."
}

cmd_status() {
  load_env
  echo "Repository: $RESTIC_REPOSITORY"
  if [[ -f "$SECRETS_FILE" ]]; then echo "SSH keys and login files: left out of new backups"
  else echo "SSH keys and login files: included (encrypted)"; fi
  case "$(sed -n 's/.*"cursor_chats": "\([a-z]*\)".*/\1/p' "$CONF_DIR/manifest.json" 2>/dev/null)" in
    included) echo "Cursor chats: included" ;;
    skipped)  echo "Cursor chats: left out (AI_BRAIN_SKIP_CURSOR_CHATS=1)" ;;
    missing)  echo "WARNING: Cursor chats are NOT in the last backup (see $LOG_FILE)" ;;
  esac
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
  restic snapshots --tag ai-brain --latest 1
}

cmd_list() {
  load_env
  restic snapshots --tag ai-brain
}

cmd_verify() {
  load_env
  echo "==> 1/3 Checking repository integrity"
  restic check

  echo "==> 2/3 Test-restoring latest snapshot to private temp dir"
  local listing old_home target files jsonl_count bad_jsonl=0 f
  listing="$(restic ls latest)"
  old_home="$(sed -n 's|^\(/.*\)/\.config/ai-brain-backup$|\1|p' <<<"$listing" | sed -n 1p)"
  [[ -n "$old_home" ]] || die "cannot locate home directory in latest snapshot"

  target="$(mktemp -d "${TMPDIR:-/tmp}/ai-brain-verify.XXXXXX")"
  trap 'rm -rf "${target:-}"' EXIT
  restic restore "latest:$old_home" --target "$target" >/dev/null

  files="$(find "$target" -type f | wc -l | tr -d ' ')"
  jsonl_count="$(find "$target" -name '*.jsonl' | wc -l | tr -d ' ')"
  echo "Restored files: $files (transcripts: $jsonl_count)"
  [[ "$files" -gt 0 ]] || die "verify restored 0 files"

  local copy="$target/.config/ai-brain-backup/cursor-state.vscdb"
  if [[ -f "$copy" ]]; then
    has_python || die "Python 3.9 or newer is needed to check the Cursor chats"
    python3 "$CURSOR_TOOL" check "$copy" || die "Cursor chats failed the check"
  fi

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

  if has_python; then echo "[OK]   Python found (needed for Cursor chats)"
  elif [[ -f "$CURSOR_DB" ]]; then
    echo "[FAIL] Python 3.9 or newer not found: Cursor chats are not backed up"
    issues=$((issues + 1))
  else echo "[WARN] Python 3.9 or newer not found (needed only for Cursor chats)"; fi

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
      if launchctl list 2>/dev/null | grep -q 'ai-brain-backup'; then
        echo "[OK]   launchd job loaded"
      else
        echo "[WARN] launchd job not loaded (run ./install.sh)"
      fi
      ;;
    *)
      if systemctl --user is-enabled ai-brain-backup.timer >/dev/null 2>&1; then
        echo "[OK]   systemd user timer enabled"
      elif crontab -l 2>/dev/null | grep -q 'ai-brain-backup'; then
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

cmd_reconnect() {
  has_python || die "Python 3.9 or newer is needed"
  python3 "$CURSOR_TOOL" reconnect "$CURSOR_DB" --home "$HOME"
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
  reconnect  Relink restored Cursor chats after cloning more projects (quit Cursor first)
  help    Show this help
EOF
}

case "${1:-run}" in
  run)           cmd_run ;;
  status)        cmd_status ;;
  list)          cmd_list ;;
  verify)        cmd_verify ;;
  doctor)        cmd_doctor ;;
  reconnect)     cmd_reconnect ;;
  help|-h|--help) cmd_help ;;
  *) echo "Unknown command: $1" >&2; cmd_help >&2; exit 1 ;;
esac
