#!/usr/bin/env bash
# End-to-end test in throwaway homes: install -> backup -> test restore -> live restore.
# Never touches the real $HOME or the real schedule. Needs restic on PATH.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/brain-test.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
unset BRAIN_DIR BRAIN_PASSWORD BRAIN_BACKUP_ENV BRAIN_BACKUP_LOG SNAPSHOT KEEP RESTORE_LIVE XDG_CONFIG_HOME
export BRAIN_NO_SCHEDULE=1 RESTIC_CACHE_DIR="$WORK/cache"
fail() { echo "FAIL: $*"; exit 1; }

MAC="Library/Application Support/Cursor"
LIN=".config/Cursor"
case "$(uname -s)" in
  Darwin) NATIVE="$MAC"; FOREIGN="$LIN" ;;
  *)      NATIVE="$LIN"; FOREIGN="$MAC" ;;
esac

run_case() { # name, Cursor dir used by the OLD machine
  local old="$WORK/$1/old user" new="$WORK/$1/new" cursor="$2" store="$WORK/$1/My Drive" password
  mkdir -p "$store"
  mkdir -p "$old/.cursor/projects/p" "$old/.claude" "$old/$cursor/User" "$new"
  echo chat     > "$old/.cursor/projects/p/a.jsonl"
  echo memory   > "$old/.claude/CLAUDE.md"
  echo settings > "$old/$cursor/User/settings.json"

  HOME="$old" BRAIN_DIR="$store" "$SRC/install.sh" >/dev/null </dev/null
  echo "\$HOME/$cursor/User/settings.json" >> "$old/.config/brain-backup/paths.txt"
  HOME="$old" "$SRC/install.sh" >/dev/null </dev/null
  grep -qF "\$HOME/$cursor/User/settings.json" "$old/.config/brain-backup/paths.txt" || fail "$1: re-install lost custom path"

  HOME="$old" "$old/.local/bin/brain-backup" >/dev/null
  HOME="$old" "$SRC/restore.sh" | grep -q "TEST RESTORE OK" || fail "$1: test restore"

  if HOME="$new" BRAIN_DIR="$store" BRAIN_PASSWORD=wrong "$SRC/install.sh" >/dev/null 2>&1 </dev/null; then fail "$1: wrong password accepted"; fi
  password="$(cat "$old/.config/brain-backup/restic-passfile")"
  HOME="$new" BRAIN_DIR="$store" BRAIN_PASSWORD="$password" "$SRC/install.sh" >/dev/null </dev/null
  echo "# new machine" >> "$new/.config/brain-backup/paths.txt"
  echo RESTORE | HOME="$new" RESTORE_LIVE=1 "$SRC/restore.sh" >/dev/null
  cmp "$old/.cursor/projects/p/a.jsonl" "$new/.cursor/projects/p/a.jsonl" || fail "$1: transcript"
  cmp "$old/.claude/CLAUDE.md" "$new/.claude/CLAUDE.md" || fail "$1: claude"
  cmp "$old/$cursor/User/settings.json" "$new/$NATIVE/User/settings.json" || fail "$1: cursor settings"
  grep -q "# new machine" "$new/.config/brain-backup/paths.txt" || fail "$1: overwrote new machine config"
  echo "PASS: $1"
}

run_case same-os "$NATIVE"
run_case cross-os "$FOREIGN"

echo "ALL PASS ($(uname -s))"
