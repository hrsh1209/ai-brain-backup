#!/usr/bin/env bash
# ./restore.sh                  test: restore to a private temp dir, verify, then delete it
# ./restore.sh --dry-run        preview what a live restore would add or overwrite in $HOME
# KEEP=1 ./restore.sh           test, but keep the temp dir (contains plaintext SSH keys!)
# RESTORE_LIVE=1 ./restore.sh   live: restore into $HOME, overwriting matching files
# SNAPSHOT=<id>                 pick a snapshot (default: latest)
# Works across usernames and between macOS and Linux. Needs restic >= 0.16.
set -euo pipefail

DRY_RUN=0
if [[ "${1:-}" == "--dry-run" ]]; then DRY_RUN=1; fi

ENV_FILE="${AI_BRAIN_BACKUP_ENV:-$HOME/.config/ai-brain-backup/restic.env}"
SNAPSHOT="${SNAPSHOT:-latest}"
MAC_CURSOR="Library/Application Support/Cursor"
LINUX_CURSOR=".config/Cursor"
WIN_CURSOR="AppData/Roaming/Cursor"
die() { echo "ERROR: $*" >&2; exit 1; }

[[ -f "$ENV_FILE" ]] || die "missing $ENV_FILE"
command -v restic >/dev/null || die "restic not installed"
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

# Every snapshot contains <old home>/.config/ai-brain-backup, which reveals the old home.
LISTING="$(restic ls "$SNAPSHOT")"
OLD_HOME="$(sed -n 's|^\(/.*\)/\.config/ai-brain-backup$|\1|p' <<<"$LISTING" | sed -n 1p)"
[[ -n "$OLD_HOME" ]] || die "cannot find the original home directory in snapshot $SNAPSHOT"
echo "Snapshot: $SNAPSHOT (home was $OLD_HOME)"

if [[ "$DRY_RUN" == "1" ]]; then
  case "$(uname -s)" in
    Darwin) CURSOR_REL="$MAC_CURSOR" ;;
    *)      CURSOR_REL="$LINUX_CURSOR" ;;
  esac
  overwrite=0
  added=0
  while IFS= read -r path; do
    [[ "$path" == "$OLD_HOME/"* ]] || continue
    rel="${path#"$OLD_HOME/"}"
    [[ "$rel" == ".config/ai-brain-backup"* ]] && continue
    if [[ "$rel" == "$MAC_CURSOR/"* ]]; then
      dest="$HOME/$CURSOR_REL/${rel#"$MAC_CURSOR/"}"
    elif [[ "$rel" == "$LINUX_CURSOR/"* ]]; then
      dest="$HOME/$CURSOR_REL/${rel#"$LINUX_CURSOR/"}"
    elif [[ "$rel" == "$WIN_CURSOR/"* ]]; then
      dest="$HOME/$CURSOR_REL/${rel#"$WIN_CURSOR/"}"
    else
      dest="$HOME/$rel"
    fi
    if [[ -f "$dest" ]]; then
      echo "[OVERWRITE] $dest"
      overwrite=$((overwrite + 1))
    elif [[ ! -d "$dest" ]]; then
      echo "[NEW]       $dest"
      added=$((added + 1))
    fi
  done < <(restic ls -l "$SNAPSHOT" | sed -n 's|^-[^/]* /|/|p')  # files only: drop mode, owner, size, time
  echo "DRY RUN: $overwrite file(s) would be overwritten, $added new file(s) would be created. Nothing changed."
  exit 0
fi

if [[ "${RESTORE_LIVE:-0}" != "1" ]]; then
  TARGET="$(mktemp -d "${TMPDIR:-/tmp}/ai-brain-restore.XXXXXX")"
  [[ "${KEEP:-0}" == "1" ]] || trap 'rm -rf "$TARGET"' EXIT
  restic restore "$SNAPSHOT:$OLD_HOME" --target "$TARGET"
  FILES="$(find "$TARGET" -type f | wc -l | tr -d ' ')"
  echo "files:       $FILES"
  echo "transcripts: $(find "$TARGET" -name '*.jsonl' | wc -l | tr -d ' ')"
  echo "skills:      $(find "$TARGET" -name 'SKILL.md' | wc -l | tr -d ' ')"
  [[ "$FILES" -gt 0 ]] || die "restore produced no files"
  if [[ "${KEEP:-0}" == "1" ]]; then echo "Kept: $TARGET"; else echo "Temp copy deleted."; fi
  echo "TEST RESTORE OK"
  exit 0
fi

echo "LIVE restore overwrites matching files in $HOME (close Cursor and Claude first)."
read -r -p "Type RESTORE to confirm: " ans
[[ "$ans" == "RESTORE" ]] || { echo "Aborted."; exit 0; }

# Cursor's data dir differs per OS, so it is restored separately.
# This machine's own backup config is kept.
restic restore "$SNAPSHOT:$OLD_HOME" --target "$HOME" \
  --exclude "/$MAC_CURSOR" --exclude "/$LINUX_CURSOR" --exclude "/$WIN_CURSOR" --exclude "/.config/ai-brain-backup"

case "$(uname -s)" in
  Darwin) CURSOR_DEST="$HOME/$MAC_CURSOR" ;;
  *)      CURSOR_DEST="$HOME/$LINUX_CURSOR" ;;
esac
for src in "$MAC_CURSOR" "$LINUX_CURSOR" "$WIN_CURSOR"; do
  if grep -qxF "$OLD_HOME/$src" <<<"$LISTING"; then
    mkdir -p "$CURSOR_DEST"
    restic restore "$SNAPSHOT:$OLD_HOME/$src" --target "$CURSOR_DEST"
  fi
done
echo "LIVE RESTORE OK -> $HOME"
