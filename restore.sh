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
has_python() { python3 -c 'import sqlite3, sys; sys.exit(sys.version_info < (3, 9))' >/dev/null 2>&1; }
CURSOR_TOOL="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/backup/cursor_chats.py"
case "$(uname -s)" in
  Darwin) CURSOR_DEST="$HOME/$MAC_CURSOR" ;;
  *)      CURSOR_DEST="$HOME/$LINUX_CURSOR" ;;
esac
CURSOR_DB="$CURSOR_DEST/User/globalStorage/state.vscdb"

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

# Cursor's chat database: the consistent copy if there is one, else the file itself.
CHATS=""
for p in ".config/ai-brain-backup/cursor-state.vscdb" "$MAC_CURSOR/User/globalStorage/state.vscdb" \
  "$LINUX_CURSOR/User/globalStorage/state.vscdb" "$WIN_CURSOR/User/globalStorage/state.vscdb"; do
  if [[ -z "$CHATS" ]] && grep -qxF "$OLD_HOME/$p" <<<"$LISTING"; then CHATS="$p"; fi
done

if [[ "$DRY_RUN" == "1" ]]; then
  CURSOR_REL="${CURSOR_DEST#"$HOME/"}"
  overwrite=0
  added=0
  while IFS= read -r path; do
    [[ "$path" == "$OLD_HOME/"* ]] || continue
    rel="${path#"$OLD_HOME/"}"
    if [[ "$rel" == "$CHATS" ]]; then rel="$CURSOR_REL/User/globalStorage/state.vscdb"
    elif [[ "$rel" == ".config/ai-brain-backup"* || "$rel" == *"/Cursor/User/globalStorage/state.vscdb"* ]]; then continue; fi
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
  if [[ -z "$CHATS" ]]; then echo "Cursor chats: not in this backup"
  elif has_python; then python3 "$CURSOR_TOOL" check "$TARGET/$CHATS" || die "Cursor chats failed the check"
  else echo "Cursor chats: in this backup, not checked (Python 3.9 or newer is needed to restore them)"; fi
  if [[ "${KEEP:-0}" == "1" ]]; then echo "Kept: $TARGET"; else echo "Temp copy deleted."; fi
  echo "TEST RESTORE OK"
  exit 0
fi

if [[ -n "$CHATS" ]]; then
  has_python || die "Python 3.9 or newer is needed to restore the Cursor chats. Nothing was changed."
  python3 "$CURSOR_TOOL" closed "$CURSOR_DB" || die "Nothing was changed."
  echo "Cursor's chat list, settings and logins on this computer are replaced by the ones in the backup."
  echo "The current ones are kept in a separate file."
fi
echo "LIVE restore overwrites matching files in $HOME (close Cursor and Claude first)."
read -r -p "Type RESTORE to confirm: " ans
[[ "$ans" == "RESTORE" ]] || { echo "Aborted."; exit 0; }

# Cursor's data dir differs per OS, so it is restored separately.
# This machine's own backup config is kept.
restic restore "$SNAPSHOT:$OLD_HOME" --target "$HOME" \
  --exclude "/$MAC_CURSOR" --exclude "/$LINUX_CURSOR" --exclude "/$WIN_CURSOR" --exclude "/.config/ai-brain-backup"

for src in "$MAC_CURSOR" "$LINUX_CURSOR" "$WIN_CURSOR"; do
  if grep -qxF "$OLD_HOME/$src" <<<"$LISTING"; then
    mkdir -p "$CURSOR_DEST"
    restic restore "$SNAPSHOT:$OLD_HOME/$src" --target "$CURSOR_DEST" --exclude "/User/globalStorage/state.vscdb*"
  fi
done
if [[ -n "$CHATS" ]]; then
  STAGE="$(mktemp -d "$HOME/.config/ai-brain-backup/restore.XXXXXX")"
  trap 'rm -rf "$STAGE"' EXIT
  restic restore "$SNAPSHOT:$OLD_HOME/$(dirname "$CHATS")" --target "$STAGE" --include "/$(basename "$CHATS")"
  python3 "$CURSOR_TOOL" install "$STAGE/$(basename "$CHATS")" "$CURSOR_DB" --home "$HOME" --old-home "$OLD_HOME" \
    || die "everything else was restored, but not the Cursor chats"
else
  echo "NOTE: this backup has no Cursor chats, so none were restored."
fi
echo "LIVE RESTORE OK -> $HOME"
