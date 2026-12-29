# AGENTS.md

Guidance for AI coding agents and contributors working on this repository.

## Purpose

Generic, cross-platform (macOS, Linux, WSL) encrypted backup and restore for local AI tool data (Cursor, Claude Code, Codex, Gemini CLI, etc.) using [restic](https://restic.net).

Keep this repo **100% generic**: no personal dotfiles, no third-party skills, no company names, no emails, no secrets, and no raw `.jsonl` chat transcripts.

## Repository layout

- `install.sh` — OS-detecting installer: installs `restic`, writes `~/.config/ai-brain-backup/{paths.txt,excludes.txt,restic.env}` (never overwrites existing user files), installs `~/.local/bin/ai-brain-backup`, and registers a daily job (`launchd` on macOS, `systemd --user` timer or `cron` on Linux) with configurable `AI_BRAIN_SCHEDULE_TIME=HH:MM` (default `02:17`) and `AI_BRAIN_SCHEDULE_LOGIN=1` (optional login/boot run).
- `backup/ai-brain-backup.sh` — Daily backup script: expands `$HOME` in `paths.txt`, skips missing paths, runs `restic backup --tag ai-brain`, prunes weekly on Sundays (`14d / 8w / 12m`), touches `~/.local/state/ai-brain-backup/last-success`.
- `backup/paths.common.txt`, `backup/paths.darwin.txt`, `backup/paths.linux.txt` — Default backup path lists combined by `install.sh`.
- `backup/excludes.txt` — Global restic exclude patterns.
- `backup/excludes-secrets.txt` — Known key and login files. Installed only with `AI_BRAIN_SKIP_SECRETS=1`; its presence in `~/.config/ai-brain-backup` is the setting. When adding a tool, add its login files here too.
- `backup/restic.env.example` — Template for cloud/SFTP backends (B2, Azure, S3, SFTP).
- `restore.sh` — Safe-by-default test restore to a private temp dir (auto-deleted unless `KEEP=1`). `RESTORE_LIVE=1` restores into `$HOME` across usernames and across macOS ↔ Linux, remapping Cursor's OS-specific data dir and preserving the target machine's `~/.config/ai-brain-backup`.
- `schedule/` — `com.user.ai-brain-backup.plist` (macOS launchd), `ai-brain-backup.service` + `ai-brain-backup.timer` (Linux systemd user).
- `tests/roundtrip.sh` — Isolated end-to-end test in throwaway `$HOME` directories (`same-os` + `cross-os`, re-install idempotency, wrong-password rejection). Never touches real `$HOME` or real schedules.
- `install.ps1`, `restore.ps1`, `backup/ai-brain-backup.ps1`, `backup/paths.windows.txt` — Native Windows versions using Task Scheduler. They share the config layout, `AI_BRAIN_*` names and `ai-brain` tag with the bash scripts, so change both sides together. Keep them ASCII and compatible with Windows PowerShell 5.1.
- `backup/cursor_chats.py` — Copies, checks, installs and reconnects Cursor's chat database (`state.vscdb`), used by both the bash and PowerShell scripts. Python 3.9+ standard library only. Cursor's project ID is an MD5 of the folder path plus its creation time (macOS, Windows) or inode (Linux), so it differs on every computer. The layout is undocumented: never write to a database while Cursor is open, and always keep the previous one.
- `tests/cursor_test.py`, `tests/cursor_db.py` — Tests for it with made-up databases.
- `tests/roundtrip.ps1` — The same end-to-end test for the Windows scripts. Also runs in PowerShell 7 on macOS and Linux.
- `mcp/ai_brain_mcp.py` — Optional read-only MCP server over stdio. Python 3.9+ standard library only. It must never write files, use the network or read outside the note and chat folders.
- `tests/mcp_test.py` — MCP server test in a throwaway home.
- `.github/workflows/test.yml` — Windows CI (PowerShell 5.1 and 7, real scheduled task) and Ubuntu CI: `shellcheck -S warning`, `./install.sh`, Linux schedule check, `./tests/roundtrip.sh`.
- `knowledge/TEMPLATE-distilled-note.md` — Template for distilling lessons from chats into a user's own private notes repo.

## Invariants (do not break)

1. **Bash 3.2 compatibility:** macOS ships `/bin/bash` 3.2. Avoid bash 4+ features (`mapfile`, associative arrays, `${var,,}`, `|&`).
2. **Idempotent `install.sh`:** Re-running `./install.sh` must never overwrite existing `~/.config/ai-brain-backup/restic.env`, `paths.txt`, or `excludes.txt`, and must never create duplicate scheduled jobs.
3. **Safe-by-default `restore.sh`:** Default mode must only restore to a private `mktemp -d` directory and delete it on exit (restored data contains plaintext SSH keys and tokens). Live restore requires `RESTORE_LIVE=1` and typing `RESTORE`.
4. **Cross-OS & cross-username restore:** `restore.sh` detects the original `$HOME` from the snapshot and remaps Cursor data between `Library/Application Support/Cursor` (macOS) and `.config/Cursor` (Linux). Needs `restic >= 0.16`.
5. **No secrets or PII:** Never commit real credentials, passfiles, private keys, or personal/company identifiers.

## Verification before committing

Run all applicable checks:

```sh
# 1. Syntax check (with macOS /bin/bash if on Mac)
for f in install.sh restore.sh backup/ai-brain-backup.sh tests/roundtrip.sh; do
  bash -n "$f"
done

# 2. ShellCheck (runs in CI on Ubuntu)
shellcheck -S warning install.sh restore.sh backup/ai-brain-backup.sh tests/roundtrip.sh

# 3. macOS plist validation (if on Mac)
plutil -lint schedule/com.user.ai-brain-backup.plist

# 4. Isolated end-to-end round-trip test (safe, never touches real $HOME)
./tests/roundtrip.sh

# 5. MCP server
python3 tests/mcp_test.py
python3 tests/cursor_test.py

# 6. Windows scripts, if PowerShell is installed (CI runs them on real Windows)
pwsh -NoProfile -File tests/roundtrip.ps1
```

## Contributing guidelines

- When adding a new AI tool's paths, add them to `backup/paths.common.txt` (or the OS-specific file) and mention them in `README.md`.
- When changing installer, backup, or restore behavior, add or update coverage in `tests/roundtrip.sh`.
- Keep scripts small, dependency-light (`bash`, `restic`, standard POSIX tools), and readable.
