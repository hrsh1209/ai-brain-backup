#!/usr/bin/env bash
# ./restore.sh                  test: restore to a private temp dir, verify, then delete it
# KEEP=1 ./restore.sh           test, but keep the temp dir (contains plaintext SSH keys!)
# RESTORE_LIVE=1 ./restore.sh   live: restore into $HOME, overwriting matching files
# SNAPSHOT=<id>                 pick a snapshot (default: latest)
# Works across usernames and between macOS and Linux. Needs restic >= 0.16.
set -euo pipefail

ENV_FILE="${BRAIN_BACKUP_ENV:-$HOME/.config/brain-backup/restic.env}"
SNAPSHOT="${SNAPSHOT:-latest}"
MAC_CURSOR="Library/Application Support/Cursor"
LINUX_CURSOR=".config/Cursor"
die() { echo "ERROR: $*" >&2; exit 1; }

[[ -f "$ENV_FILE" ]] || die "missing $ENV_FILE"
command -v restic >/dev/null || die "restic not installed"
set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

# Every snapshot contains <old home>/.config/brain-backup, which reveals the old home.
LISTING="$(restic ls "$SNAPSHOT")"
OLD_HOME="$(sed -n 's|^\(/.*\)/\.config/brain-backup$|\1|p' <<<"$LISTING" | sed -n 1p)"
[[ -n "$OLD_HOME" ]] || die "cannot find the original home directory in snapshot $SNAPSHOT"
echo "Snapshot: $SNAPSHOT (home was $OLD_HOME)"

if [[ "${RESTORE_LIVE:-0}" != "1" ]]; then
  TARGET="$(mktemp -d "${TMPDIR:-/tmp}/brain-restore.XXXXXX")"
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
  --exclude "/$MAC_CURSOR" --exclude "/$LINUX_CURSOR" --exclude "/.config/brain-backup"

case "$(uname -s)" in
  Darwin) CURSOR_DEST="$HOME/$MAC_CURSOR" ;;
  *)      CURSOR_DEST="$HOME/$LINUX_CURSOR" ;;
esac
for src in "$MAC_CURSOR" "$LINUX_CURSOR"; do
  if grep -qxF "$OLD_HOME/$src" <<<"$LISTING"; then
    mkdir -p "$CURSOR_DEST"
    restic restore "$SNAPSHOT:$OLD_HOME/$src" --target "$CURSOR_DEST"
  fi
done
echo "LIVE RESTORE OK -> $HOME"
