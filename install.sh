#!/usr/bin/env bash
# Universal installer: macOS and Linux (including WSL). Safe to re-run.
#   ./install.sh    installs restic, asks where to store backups, adds a daily job
# Unattended options:
#   AI_BRAIN_DIR=/path          existing folder that will hold the encrypted backup
#   AI_BRAIN_PASSWORD=...       password of a backup that already exists in AI_BRAIN_DIR
#   AI_BRAIN_SCHEDULE_TIME=HH:MM  daily backup time in 24h format (default: 02:17)
#   AI_BRAIN_SCHEDULE_LOGIN=1   also run at login/boot (default: 0)
#   AI_BRAIN_SETUP_KNOWLEDGE=1  create ~/.ai-knowledge/ + Cursor/Claude agent rules (default: 0)
#   AI_BRAIN_SKIP_SECRETS=1     leave SSH keys and known login files out of backups
#                               (0 = include them; default: keep the current choice, first install: 0)
#   AI_BRAIN_NO_SCHEDULE=1      skip the daily job
set -euo pipefail
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_DIR="$HOME/.config/ai-brain-backup"
BIN="$HOME/.local/bin/ai-brain-backup"
LABEL="com.user.ai-brain-backup"
export PATH="$HOME/.local/bin:$PATH"

case "$(uname -s)" in
  Darwin) OS=darwin ;;
  Linux)  OS=linux ;;
  *) echo "ERROR: unsupported OS $(uname -s). On Windows, run inside WSL."; exit 1 ;;
esac

as_root() { if [[ "$(id -u)" == "0" ]]; then "$@"; else sudo "$@"; fi; }
pkg_install() {
  if   command -v brew    >/dev/null; then brew install "$1"
  elif command -v apt-get >/dev/null; then as_root apt-get update && as_root apt-get install -y "$1"
  elif command -v dnf     >/dev/null; then as_root dnf install -y "$1"
  elif command -v pacman  >/dev/null; then as_root pacman -S --needed --noconfirm "$1"
  elif command -v zypper  >/dev/null; then as_root zypper --non-interactive install "$1"
  elif command -v apk     >/dev/null; then as_root apk add "$1"
  else echo "ERROR: no supported package manager. Install $1 manually."; return 1
  fi
}

echo "==> Tools ($OS)"
mkdir -p "$HOME/.local/bin"
command -v restic >/dev/null || pkg_install restic
restic version
has_python() { python3 -c 'import sqlite3, sys; sys.exit(sys.version_info < (3, 9))' >/dev/null 2>&1; }
if ! has_python; then
  if command -v pacman >/dev/null; then pkg_install python || true; else pkg_install python3 || true; fi
  has_python || echo "WARNING: Python 3.9 or newer not found. Cursor chats will not be backed up until you install it."
fi

echo "==> Config ($CONF_DIR)"
mkdir -p "$CONF_DIR" "$HOME/.local/state/ai-brain-backup"
chmod 700 "$CONF_DIR"
if [[ ! -f "$CONF_DIR/paths.txt" ]]; then
  cat "$SRC_DIR/backup/paths.common.txt" "$SRC_DIR/backup/paths.$OS.txt" > "$CONF_DIR/paths.txt"
else
  echo "kept existing paths.txt"
fi
[[ -f "$CONF_DIR/excludes.txt" ]] || cp "$SRC_DIR/backup/excludes.txt" "$CONF_DIR/excludes.txt"

# The choice is stored as the presence of excludes-secrets.txt, which the backup script reads.
setup_secrets() {
  local file="$CONF_DIR/excludes-secrets.txt" current=0 hint="y/N" skip="${AI_BRAIN_SKIP_SECRETS:-}" ans
  if [[ -f "$file" ]]; then current=1; hint="Y/n"; fi
  if [[ -z "$skip" && -t 0 ]]; then
    read -r -p "Leave SSH keys and login files out of backups? [$hint]: " ans
    case "$ans" in
      [Yy]*) skip=1 ;;
      [Nn]*) skip=0 ;;
    esac
  fi
  skip="${skip:-$current}"
  case "$skip" in
    1) cp "$SRC_DIR/backup/excludes-secrets.txt" "$file"
       echo "SSH keys and login files: left out of new backups" ;;
    0) rm -f "$file"
       echo "SSH keys and login files: included (encrypted)" ;;
    *) echo "ERROR: AI_BRAIN_SKIP_SECRETS must be 0 or 1, not '$skip'"; exit 1 ;;
  esac
}
setup_secrets

# Backup in a folder: create a new repository, or connect to the one already there.
setup_folder() {
  local dir="${1/#\~/$HOME}" repo pass="$CONF_DIR/restic-passfile" password="${AI_BRAIN_PASSWORD:-}" tmp
  [[ "$dir" == /* && -d "$dir" ]] || { echo "ERROR: not an existing absolute folder: $dir"; return 1; }
  repo="${dir%/}/ai-brain-backup"
  tmp="$(mktemp "$CONF_DIR/pass.XXXXXX")"
  if [[ -f "$repo/config" ]]; then
    echo "Found an existing backup in $repo"
    if [[ -z "$password" && -t 0 ]]; then read -r -s -p "Its password: " password; echo; fi
    printf '%s\n' "$password" > "$tmp"
    restic -r "$repo" --password-file "$tmp" cat config >/dev/null || { rm -f "$tmp"; echo "ERROR: cannot open the backup"; return 1; }
  else
    [[ ! -e "$pass" ]] || { rm -f "$tmp"; echo "ERROR: $pass already exists; move it away first"; return 1; }
    head -c 32 /dev/urandom | base64 > "$tmp"
    restic -r "$repo" --password-file "$tmp" init || { rm -f "$tmp"; return 1; }
    echo
    echo "IMPORTANT: save the password from $pass"
    echo "in a password manager now. Without it, this backup cannot be opened."
  fi
  mv "$tmp" "$pass"
  printf 'export RESTIC_REPOSITORY=%q\nexport RESTIC_PASSWORD_FILE=%q\n' "$repo" "$pass" > "$CONF_DIR/restic.env"
}

if [[ -f "$CONF_DIR/restic.env" ]]; then
  echo "kept existing restic.env"
else
  DIR="${AI_BRAIN_DIR:-}"
  if [[ -z "$DIR" && -t 0 ]]; then
    echo "Where should encrypted backups go? Enter a folder on a synced drive or external disk."
    read -r -p "Folder (leave empty to configure cloud storage by hand): " DIR
  fi
  if [[ -n "$DIR" ]]; then setup_folder "$DIR"
  else
    cp "$SRC_DIR/backup/restic.env.example" "$CONF_DIR/restic.env"
    echo "created $CONF_DIR/restic.env: edit it before the first backup"
  fi
fi
chmod 600 "$CONF_DIR/restic.env"
install -m 755 "$SRC_DIR/backup/ai-brain-backup.sh" "$BIN"
install -m 755 "$SRC_DIR/backup/cursor_chats.py" "$BIN-cursor.py"

parse_schedule() {
  local raw="${AI_BRAIN_SCHEDULE_TIME:-}" login="${AI_BRAIN_SCHEDULE_LOGIN:-}" ans
  if [[ -z "$raw" && -t 0 ]]; then
    read -r -p "Daily backup time (HH:MM, 24h) [02:17]: " raw
  fi
  raw="${raw:-02:17}"
  [[ "$raw" =~ ^([01][0-9]|2[0-3]):([0-5][0-9])$ ]] \
    || { echo "ERROR: invalid time '$raw' (use HH:MM, 00:00-23:59)"; exit 1; }
  SCHED_TIME="$raw"
  SCHED_HOUR=$((10#${BASH_REMATCH[1]}))
  SCHED_MIN=$((10#${BASH_REMATCH[2]}))

  if [[ -z "$login" && -t 0 ]]; then
    read -r -p "Also run backup at login? [y/N]: " ans
    [[ "$ans" =~ ^[Yy]$ ]] && login=1 || login=0
  fi
  SCHED_LOGIN="${login:-0}"
}

schedule_launchd() {
  local agents="$HOME/Library/LaunchAgents" uid old name run_at_load="false"
  uid="$(id -u)"
  [[ "$SCHED_LOGIN" == "1" ]] && run_at_load="true"
  mkdir -p "$agents" "$HOME/Library/Logs"
  # Retire jobs from earlier versions that used another label, so backups do not run twice.
  for old in "$agents"/*.ai-brain-backup.plist; do
    [[ -e "$old" ]] || continue
    name="$(basename "$old" .plist)"
    launchctl bootout "gui/$uid/$name" 2>/dev/null || true
    [[ "$name" == "$LABEL" ]] || mv "$old" "$old.disabled"
  done
  sed \
    -e "s|__HOME__|$HOME|g" \
    -e "s|<integer>2</integer>|<integer>$SCHED_HOUR</integer>|" \
    -e "s|<integer>17</integer>|<integer>$SCHED_MIN</integer>|" \
    -e "s|<false/>|<$run_at_load/>|" \
    "$SRC_DIR/schedule/$LABEL.plist" > "$agents/$LABEL.plist"
  launchctl bootstrap "gui/$uid" "$agents/$LABEL.plist"
  echo "launchd: daily $SCHED_TIME (at login: $run_at_load)"
}
schedule_systemd() {
  local units="$HOME/.config/systemd/user"
  mkdir -p "$units"
  cp "$SRC_DIR/schedule/ai-brain-backup.service" "$units/"
  sed "s|02:17:00|${SCHED_TIME}:00|" "$SRC_DIR/schedule/ai-brain-backup.timer" > "$units/ai-brain-backup.timer"
  if [[ "$SCHED_LOGIN" == "1" ]]; then
    awk '/^Persistent=true$/ { print; print "OnStartupSec=2min"; next } { print }' \
      "$units/ai-brain-backup.timer" > "$units/ai-brain-backup.timer.tmp"
    mv "$units/ai-brain-backup.timer.tmp" "$units/ai-brain-backup.timer"
  fi
  systemctl --user daemon-reload
  systemctl --user enable --now ai-brain-backup.timer
  echo "systemd: daily $SCHED_TIME, catches up after downtime (at login: $SCHED_LOGIN)"
  echo "To run while logged out: sudo loginctl enable-linger $(id -un)"
}
schedule_cron() {
  local current lines
  current="$(crontab -l 2>/dev/null | grep -v '# ai-brain-backup$' || true)"
  lines="$SCHED_MIN $SCHED_HOUR * * * PATH=\"\$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin\" \"\$HOME/.local/bin/ai-brain-backup\" >/dev/null 2>&1 # ai-brain-backup"
  if [[ "$SCHED_LOGIN" == "1" ]]; then
    lines="$lines
@reboot sleep 60 && PATH=\"\$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin\" \"\$HOME/.local/bin/ai-brain-backup\" >/dev/null 2>&1 # ai-brain-backup"
  fi
  printf '%s\n%s\n' "$current" "$lines" | crontab -
  echo "cron: daily $SCHED_TIME (at boot: $SCHED_LOGIN; skipped if machine is off)"
}

echo "==> Daily job"
if [[ "${AI_BRAIN_NO_SCHEDULE:-0}" == "1" ]]; then
  echo "skipped"
else
  parse_schedule
  if [[ "$OS" == darwin ]]; then schedule_launchd
  elif systemctl --user show-environment >/dev/null 2>&1; then schedule_systemd
  elif command -v crontab >/dev/null; then schedule_cron
  else echo "WARNING: no systemd user session or cron. Schedule $BIN yourself."
  fi
fi

setup_knowledge() {
  mkdir -p "$HOME/.ai-knowledge/notes" "$HOME/.ai-knowledge/decisions" "$HOME/.ai-knowledge/prompts" \
    "$HOME/.cursor/rules" "$HOME/.claude"
  [[ -f "$HOME/.ai-knowledge/README.md" ]] \
    || cp "$SRC_DIR/knowledge/README.template.md" "$HOME/.ai-knowledge/README.md"
  if [[ ! -f "$HOME/.cursor/rules/ai-knowledge.mdc" ]]; then
    cp "$SRC_DIR/knowledge/ai-knowledge.mdc" "$HOME/.cursor/rules/ai-knowledge.mdc"
    echo "installed Cursor rule: ~/.cursor/rules/ai-knowledge.mdc"
  else
    echo "kept existing ~/.cursor/rules/ai-knowledge.mdc"
  fi
  if [[ ! -f "$HOME/.claude/CLAUDE.md" ]] || ! grep -qF ".ai-knowledge" "$HOME/.claude/CLAUDE.md"; then
    {
      [[ -s "$HOME/.claude/CLAUDE.md" ]] && printf '\n'
      printf '%s\n' "## AI Knowledge" "" \
        "- After any non-trivial solve (bug fix, design decision, infra change, hard-won lesson), write a short note to \`~/.ai-knowledge/notes/YYYY-MM-DD-<slug>.md\` (problem, decision/fix, reusable lesson, gotchas). Use \`~/.ai-knowledge/decisions/\` for architecture choices. Never store secrets, tokens, or raw transcripts there."
    } >> "$HOME/.claude/CLAUDE.md"
    echo "updated Claude rule: ~/.claude/CLAUDE.md"
  else
    echo "kept existing ~/.claude/CLAUDE.md (.ai-knowledge already configured)"
  fi
}

SETUP_KNOWLEDGE="${AI_BRAIN_SETUP_KNOWLEDGE:-}"
if [[ -z "$SETUP_KNOWLEDGE" && -t 0 ]]; then
  read -r -p "Set up ~/.ai-knowledge/ and agent rules (Cursor + Claude Code)? [y/N]: " ans
  [[ "$ans" =~ ^[Yy]$ ]] && SETUP_KNOWLEDGE=1 || SETUP_KNOWLEDGE=0
fi
if [[ "${SETUP_KNOWLEDGE:-0}" == "1" ]]; then
  echo "==> AI Knowledge ruleset"
  setup_knowledge
fi

cat <<'EOF'

NEXT STEPS
  Back up now:        ~/.local/bin/ai-brain-backup
  Prove it restores:  ./restore.sh
  New computer:       RESTORE_LIVE=1 ./restore.sh
Cloud storage only: first edit ~/.config/ai-brain-backup/restic.env, then for a new repository run
  ( . ~/.config/ai-brain-backup/restic.env; restic init )
EOF
