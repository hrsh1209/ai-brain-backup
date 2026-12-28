#!/usr/bin/env bash
# End-to-end test in throwaway homes: install -> backup -> test restore -> live restore.
# Never touches the real $HOME or the real schedule. Needs restic on PATH.
set -euo pipefail
SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/ai-brain-test.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
trap 'rm -rf "$WORK"' EXIT
unset AI_BRAIN_DIR AI_BRAIN_PASSWORD AI_BRAIN_BACKUP_ENV AI_BRAIN_BACKUP_LOG AI_BRAIN_SETUP_KNOWLEDGE AI_BRAIN_SKIP_SECRETS SNAPSHOT KEEP RESTORE_LIVE XDG_CONFIG_HOME
export AI_BRAIN_NO_SCHEDULE=1 AI_BRAIN_NO_NOTIFY=1 RESTIC_CACHE_DIR="$WORK/cache"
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
  echo '{"role":"user","text":"hello"}' > "$old/.cursor/projects/p/a.jsonl"
  echo memory   > "$old/.claude/CLAUDE.md"
  echo settings > "$old/$cursor/User/settings.json"

  HOME="$old" AI_BRAIN_DIR="$store" "$SRC/install.sh" >/dev/null </dev/null
  echo "\$HOME/$cursor/User/settings.json" >> "$old/.config/ai-brain-backup/paths.txt"
  HOME="$old" "$SRC/install.sh" >/dev/null </dev/null
  grep -qF "\$HOME/$cursor/User/settings.json" "$old/.config/ai-brain-backup/paths.txt" || fail "$1: re-install lost custom path"

  HOME="$old" "$old/.local/bin/ai-brain-backup" >/dev/null
  [[ -f "$old/.config/ai-brain-backup/manifest.json" ]] || fail "$1: manifest missing"
  grep -q '"schema": 1' "$old/.config/ai-brain-backup/manifest.json" || fail "$1: manifest invalid"
  grep -qF '"tools": ["cursor", "claude-code"]' "$old/.config/ai-brain-backup/manifest.json" || fail "$1: manifest tools"
  HOME="$old" "$old/.local/bin/ai-brain-backup" status | grep "Last backup:" >/dev/null || fail "$1: status"
  HOME="$old" "$old/.local/bin/ai-brain-backup" list | grep "brain" >/dev/null || fail "$1: list"
  HOME="$old" "$old/.local/bin/ai-brain-backup" verify | grep "VERIFY OK" >/dev/null || fail "$1: verify"
  HOME="$old" "$old/.local/bin/ai-brain-backup" doctor | grep "DOCTOR OK" >/dev/null || fail "$1: doctor"
  HOME="$old" "$SRC/restore.sh" | grep "TEST RESTORE OK" >/dev/null || fail "$1: test restore"

  if HOME="$new" AI_BRAIN_DIR="$store" AI_BRAIN_PASSWORD=wrong "$SRC/install.sh" >/dev/null 2>&1 </dev/null; then fail "$1: wrong password accepted"; fi
  password="$(cat "$old/.config/ai-brain-backup/restic-passfile")"
  HOME="$new" AI_BRAIN_DIR="$store" AI_BRAIN_PASSWORD="$password" "$SRC/install.sh" >/dev/null </dev/null
  echo "# new machine" >> "$new/.config/ai-brain-backup/paths.txt"
  HOME="$new" "$SRC/restore.sh" --dry-run | grep "DRY RUN: 0 file(s) would be overwritten, 3 new" >/dev/null || fail "$1: dry-run before restore"
  [[ ! -e "$new/.cursor/projects" ]] || fail "$1: dry-run wrote files"
  echo RESTORE | HOME="$new" RESTORE_LIVE=1 "$SRC/restore.sh" >/dev/null
  HOME="$new" "$SRC/restore.sh" --dry-run | grep "DRY RUN: 3 file(s) would be overwritten, 0 new" >/dev/null || fail "$1: dry-run after restore"
  cmp "$old/.cursor/projects/p/a.jsonl" "$new/.cursor/projects/p/a.jsonl" || fail "$1: transcript"
  cmp "$old/.claude/CLAUDE.md" "$new/.claude/CLAUDE.md" || fail "$1: claude"
  cmp "$old/$cursor/User/settings.json" "$new/$NATIVE/User/settings.json" || fail "$1: cursor settings"
  grep -q "# new machine" "$new/.config/ai-brain-backup/paths.txt" || fail "$1: overwrote new machine config"
  echo "PASS: $1"
}

run_case same-os "$NATIVE"
run_case cross-os "$FOREIGN"
run_case from-windows "AppData/Roaming/Cursor"

# Secrets opt-out: known key and login files stay out, everything else is still backed up and restorable.
shome="$WORK/secrets home"
mkdir -p "$shome/store" "$shome/.ssh" "$shome/.claude/backups" "$shome/.codex" "$shome/.config/gh"
for f in .ssh/id_test .claude.json .claude/backups/old .claude/.credentials.json .codex/auth.json .config/gh/hosts.yml; do
  echo secret > "$shome/$f"
done
echo keep > "$shome/.claude/CLAUDE.md"
echo keep > "$shome/.config/gh/config.yml"
secrets='/\.ssh(/|$)|/\.claude\.json$|/\.claude/backups|credentials\.json$|auth\.json$|hosts\.yml$|restic-passfile$|restic\.env$'
snapshot_files() { # restic arguments
  ( export HOME="$shome"; set -a; # shellcheck disable=SC1091
    source "$shome/.config/ai-brain-backup/restic.env"; restic "$@" )
}
HOME="$shome" AI_BRAIN_DIR="$shome/store" "$SRC/install.sh" >/dev/null </dev/null
HOME="$shome" "$shome/.local/bin/ai-brain-backup" >/dev/null
[[ "$(snapshot_files ls latest | grep -cE "$secrets")" -ge 8 ]] || fail "secrets: default should include them"
if HOME="$shome" AI_BRAIN_SKIP_SECRETS=yes "$SRC/install.sh" >/dev/null 2>&1 </dev/null; then fail "secrets: bad value accepted"; fi
HOME="$shome" AI_BRAIN_SKIP_SECRETS=1 "$SRC/install.sh" >/dev/null </dev/null
HOME="$shome" "$SRC/install.sh" >/dev/null </dev/null  # re-install without the option keeps the choice
HOME="$shome" "$shome/.local/bin/ai-brain-backup" >/dev/null
listing="$(snapshot_files ls latest)"
if grep -E "$secrets" <<<"$listing"; then fail "secrets: found in snapshot"; fi
grep "/.claude/CLAUDE.md" <<<"$listing" >/dev/null || fail "secrets: dropped normal file"
grep "/.config/gh/config.yml" <<<"$listing" >/dev/null || fail "secrets: dropped gh config"
HOME="$shome" "$SRC/restore.sh" | grep "TEST RESTORE OK" >/dev/null || fail "secrets: restore"
HOME="$shome" "$shome/.local/bin/ai-brain-backup" status | grep "left out" >/dev/null || fail "secrets: status"
# README command that removes them from older snapshots
snapshot_files rewrite --forget --exclude-file "$shome/.config/ai-brain-backup/excludes-secrets.txt" >/dev/null
snapshot_files prune >/dev/null
for id in $(snapshot_files snapshots --json | grep -oE '"short_id":"[0-9a-f]+"' | cut -d'"' -f4); do
  if snapshot_files ls "$id" | grep -E "$secrets"; then fail "secrets: left in old snapshot $id"; fi
done
HOME="$shome" AI_BRAIN_SKIP_SECRETS=0 "$SRC/install.sh" >/dev/null </dev/null
HOME="$shome" "$shome/.local/bin/ai-brain-backup" >/dev/null
snapshot_files ls latest | grep "/.ssh/id_test" >/dev/null || fail "secrets: opting back in"
echo "PASS: skip-secrets"

# Knowledge ruleset option: creates dirs/rules, appends to existing CLAUDE.md once (idempotent).
khome="$WORK/knowledge-home"
mkdir -p "$khome/.claude"
echo "# Existing" > "$khome/.claude/CLAUDE.md"
HOME="$khome" AI_BRAIN_SETUP_KNOWLEDGE=1 "$SRC/install.sh" >/dev/null </dev/null
[[ -d "$khome/.ai-knowledge/notes" && -f "$khome/.ai-knowledge/README.md" ]] || fail "knowledge dir missing"
[[ -f "$khome/.cursor/rules/ai-knowledge.mdc" ]] || fail "cursor rule missing"
grep -qF "# Existing" "$khome/.claude/CLAUDE.md" || fail "existing CLAUDE.md clobbered"
grep -qF ".ai-knowledge" "$khome/.claude/CLAUDE.md" || fail "CLAUDE.md not updated"
HOME="$khome" AI_BRAIN_SETUP_KNOWLEDGE=1 "$SRC/install.sh" >/dev/null </dev/null
[[ "$(grep -c '## AI Knowledge' "$khome/.claude/CLAUDE.md")" == "1" ]] || fail "CLAUDE.md duplicated on re-run"
echo "PASS: knowledge-ruleset"
echo "ALL PASS ($(uname -s))"
