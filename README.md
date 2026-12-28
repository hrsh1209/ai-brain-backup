# AI Brain Backup

Cursor, Claude Code, Codex and similar tools keep chats, memory, skills and settings on your local disk. Lose the laptop, lose all of it. This repo backs it up daily, encrypted, and restores it on a new machine, including from macOS to Linux or back.

## Support

| | macOS | Linux | Windows |
|---|---|---|---|
| Install | Homebrew | apt, dnf, pacman, zypper, apk or Homebrew | WSL only |
| Daily job | launchd | systemd user timer, else cron | as Linux |
| Cursor data | `~/Library/Application Support/Cursor` | `~/.config/Cursor` | see below |
| Log | `~/Library/Logs/ai-brain-backup.log` | `~/.local/state/ai-brain-backup/ai-brain-backup.log` | as Linux |

CI runs on Ubuntu. macOS is tested by the maintainer locally. Other distributions are supported by the installer but not tested.

**Windows:** WSL covers tools used inside WSL. Cursor for Windows stores its data on the Windows side, so add those `/mnt/c/Users/<you>/...` paths to `paths.txt` yourself. Restore handles only files under your WSL home. Native PowerShell is not supported.

**restic 0.16 or newer** is needed to restore. Ubuntu 22.04 ships an older one: install a current [restic release](https://github.com/restic/restic/releases) first.

## Quick start

```sh
git clone https://github.com/hrsh1209/ai-brain-backup.git ai-brain-backup && cd ai-brain-backup
./install.sh                 # asks for a backup folder, daily time (default 02:17), and optional login run
~/.local/bin/ai-brain-backup    # first backup
./restore.sh                 # prove it restores
```

To set or change the schedule non-interactively (re-running `./install.sh` keeps your backup config):
```sh
AI_BRAIN_SCHEDULE_TIME=09:00 AI_BRAIN_SCHEDULE_LOGIN=1 ./install.sh
```
Backup on **logoff/shutdown** is intentionally not supported: macOS and Linux kill background jobs and drop network during logout, which can leave stale restic locks. Use a daytime schedule (e.g. `09:00`) plus `AI_BRAIN_SCHEDULE_LOGIN=1` instead.

**Save the password from `~/.config/ai-brain-backup/restic-passfile` in a password manager.** Without it the backup is unreadable. The copy inside the backup cannot help you.

Your data never goes into this git repo. It goes only to the storage you choose, encrypted first. `install.sh` is safe to re-run and keeps your settings.

## Where to store the backup

For a folder, the installer does everything. For the others, leave the folder prompt empty, edit `~/.config/ai-brain-backup/restic.env`, then run `( . ~/.config/ai-brain-backup/restic.env; restic init )` once.

| Target | `RESTIC_REPOSITORY` |
|---|---|
| Synced folder or external disk | set by the installer |
| Backblaze B2 | `b2:bucket:restic/brain` |
| Azure Blob | `azure:container:/brain` |
| S3 compatible | `s3:s3.region.amazonaws.com/bucket/brain` |
| SFTP (any server or NAS) | `sftp:user@host:/path` |

A synced folder uploads later, so check that the sync finished. Google Drive has no official Linux client: use another target there, or restic's `rclone:` backend. Follow your employer's policy before storing work chats anywhere.

### Easiest: local backup inside a synced folder (Google Drive / OneDrive)

Point the installer at a folder inside your cloud sync client and backups upload automatically — no cloud buckets, keys, or extra accounts to manage:

1. Install and sign in to your sync client, and make a folder for backups, e.g.:
   - Google Drive for Desktop: `~/Google Drive/My Drive/My AI Brain`
   - OneDrive (macOS): `~/Library/CloudStorage/OneDrive-<you>/My AI Brain`
   - OneDrive (Windows/WSL): `/mnt/c/Users/<you>/OneDrive/My AI Brain`
   - OneDrive (Linux): `~/OneDrive/My AI Brain`
2. Run `./install.sh` and enter that folder when prompted. The encrypted repository is created inside it (`ai-brain-backup/`).
3. Confirm sync is on for the folder, then leave it: every daily backup is uploaded by your sync client.

Notes and caveats:

- Prefer **downloaded/mirrored** mode over streaming-only ("files on demand") for the backup folder. Streaming is fine for one-off reads, but a restore after files have been evicted forces re-downloads, and some sync clients throttle on-demand fetches.
- Upload is **async**: a backup can succeed locally minutes before it reaches the cloud. Before restoring on a new machine (or trusting a backup before travel), check the sync client shows the folder fully synced — not "uploading" or "paused".
- If sync is paused/offline at backup time, the local backup still succeeds; it uploads when sync resumes. The gap matters only if the laptop dies in between.
- The repository is restic-encrypted, so the sync provider only ever sees ciphertext blobs — safe to use a personal account for personal data. Still follow employer policy for work chats, and keep the restic password in a password manager, never in the synced folder.
- On Linux there is no official Google Drive client, so use OneDrive (`abraunegg/onedrive`), an external disk, or a cloud backend (B2/Azure/S3/SFTP) above.

## What is backed up

- Cursor transcripts, rules, skills, agent stores, settings and snippets
- Claude Code (`~/.claude`, `~/.claude.json`) and shared skills (`~/.agents`)
- Your knowledge notes in `~/.ai-knowledge` (`notes/`, `decisions/`, `prompts/`) — see below
- Codex, Gemini CLI, Copilot CLI, Continue, Aider, OpenCode and Windsurf memories, where present
- `~/.ssh`, `~/.gitconfig`, shell config, `gh` config

Chats held only in a web account, such as claude.ai or ChatGPT, are not included: use their export feature. Backups contain private keys and login tokens, so protect the password.

Edit `~/.config/ai-brain-backup/paths.txt` to change it. The defaults are in `backup/paths.*.txt`.

### Knowledge notes: ~/.ai-knowledge

Tool memory (Cursor agent stores, Claude memory, rules) is written by the tools themselves and is backed up automatically. Distilled knowledge is different: it is only backed up if your agent writes it to a backed-up path.

Give your agent a fixed home for it, `~/.ai-knowledge` (already in the default paths):

- `notes/YYYY-MM-DD-<slug>.md` — problem, decision, reusable lesson, gotchas
- `decisions/` — why a choice was made, alternatives rejected
- `prompts/` — reusable prompts

Add a standing rule (e.g. Cursor user rule or `CLAUDE.md`): "After any non-trivial solve, write a short note to `~/.ai-knowledge/notes/`." The installer can set this up for you (opt-in prompt, or run `AI_BRAIN_SETUP_KNOWLEDGE=1 ./install.sh`) — it creates `~/.ai-knowledge/`, installs `~/.cursor/rules/ai-knowledge.mdc`, and appends to `~/.claude/CLAUDE.md` without overwriting existing files. Keep notes in a private repo too if you want version history and search on GitHub — never in this public repo. Project docs committed to your project git repos are recovered by cloning those repos, not by this backup.

## Restore on a new machine

1. Get the restic password from your password manager.
2. Make sure the backup folder has finished syncing, or connect the disk.
3. Clone this repo, run `./install.sh`, and give the **same** folder and password. For cloud storage, fill `restic.env` with the same values and skip `restic init`.
4. Run `./restore.sh` to test. The temporary copy is deleted afterwards.
5. Close Cursor and Claude, then run `RESTORE_LIVE=1 ./restore.sh`. It overwrites matching files in your home.

The username and OS may differ: files go to the new home and Cursor data goes to that OS's location. The transcript files always come back, but Cursor and Claude name project folders after absolute paths. If a project's path changed, its old chats may not appear in the app, though you can still read the `.jsonl` files.

If several machines share a repository, `latest` is the newest from any of them. Choose one with `SNAPSHOT=<id> ./restore.sh`.

## Keep it healthy

```sh
~/.local/bin/ai-brain-backup status    # repo, last backup age, latest snapshot
~/.local/bin/ai-brain-backup list      # all snapshots
~/.local/bin/ai-brain-backup verify    # restic check + temp restore + JSONL transcript validation
~/.local/bin/ai-brain-backup doctor    # check restic version, permissions, repo, scheduler
./restore.sh --dry-run              # preview what live restore would add or overwrite
```

- Monthly: `~/.local/bin/ai-brain-backup verify` (or `./restore.sh`). An untested backup is not a backup.
- **Failure alerts:** on backup failure, a desktop notification fires (`osascript` on macOS, `notify-send` on Linux). Set `AI_BRAIN_NOTIFY_WEBHOOK` in `restic.env` for Slack or Discord alerts (set `AI_BRAIN_NO_NOTIFY=1` to silence).
- **Retention:** Sunday prune keeps 14 daily / 8 weekly / 12 monthly snapshots by default. Override with `AI_BRAIN_KEEP_DAILY`, `AI_BRAIN_KEEP_WEEKLY`, `AI_BRAIN_KEEP_MONTHLY` in `restic.env`.
- **Manifest:** every backup records `~/.config/ai-brain-backup/manifest.json` (timestamp, host, OS, arch, restic version) inside the snapshot.
- `~/.local/state/ai-brain-backup/last-success` shows the last good run.
- `knowledge/` has a template for notes on lasting lessons. Keep your own notes in a private repo.
- Never commit secrets or raw `.jsonl` transcripts.
