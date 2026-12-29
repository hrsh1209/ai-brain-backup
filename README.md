# AI Brain Backup

[![CI](https://github.com/hrsh1209/ai-brain-backup/actions/workflows/test.yml/badge.svg)](https://github.com/hrsh1209/ai-brain-backup/actions/workflows/test.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

Losing your laptop should not mean losing your AI's memory.

Encrypted daily backup and restore for local AI tool data (Cursor, Claude Code, Codex, Gemini CLI, skills and knowledge notes) on macOS, Linux and Windows, using [restic](https://restic.net). Set it up once, then check it monthly.

> **Know before you start:** by default, backups include SSH keys and login tokens. They are encrypted before they leave your machine, but anyone with the backup *and* its password can read them. You can [leave them out](#leave-out-ssh-keys-and-logins). If you lose the password, nobody can recover the backup.

**Contents:** [Set up](#set-up) · [Set up with your AI agent](#set-up-with-your-ai-agent) · [Where to store backups](#where-to-store-backups) · [What is backed up](#what-is-backed-up) · [Restore](#restore-on-a-new-machine) · [Search your past chats](#search-your-past-chats-mcp) · [Keep it healthy](#keep-it-healthy) · [Troubleshooting](#troubleshooting) · [Upgrade or uninstall](#upgrade-or-uninstall) · [Support](#support)

## Set up

<details open>
<summary><b>macOS and Linux</b></summary>

```sh
git clone https://github.com/hrsh1209/ai-brain-backup.git && cd ai-brain-backup
./install.sh                          # asks for a backup folder, daily time and optional login run
~/.local/bin/ai-brain-backup          # first backup
./restore.sh                          # prove it restores (uses a temporary copy)
~/.local/bin/ai-brain-backup status   # last backup and latest snapshot
```

The installer gets restic from Homebrew, apt, dnf, pacman, zypper or apk.

</details>

<details>
<summary><b>Windows (PowerShell)</b></summary>

Run this in a normal PowerShell window. It should not need admin rights, but so far it has only been tested with an administrator account. The installer gets restic from winget, Scoop or Chocolatey.

```powershell
git clone https://github.com/hrsh1209/ai-brain-backup.git; cd ai-brain-backup
powershell -ExecutionPolicy Bypass -File .\install.ps1        # asks the same questions
& "$env:USERPROFILE\.local\bin\ai-brain-backup.cmd"           # first backup
powershell -ExecutionPolicy Bypass -File .\restore.ps1        # prove it restores
& "$env:USERPROFILE\.local\bin\ai-brain-backup.cmd" status
```

In the rest of this page, `~` is your user folder (`%USERPROFILE%`). Use these instead of the macOS and Linux commands:

| macOS and Linux | Windows |
|---|---|
| `NAME=value ./install.sh` | `$env:NAME = 'value'; powershell -ExecutionPolicy Bypass -File .\install.ps1` |
| `./restore.sh --dry-run` | `.\restore.ps1 -DryRun` |
| `RESTORE_LIVE=1 ./restore.sh` | `.\restore.ps1 -Live` |
| `SNAPSHOT=<id> ./restore.sh` | `.\restore.ps1 -Snapshot <id>` |

Run `restore.ps1` through `powershell -ExecutionPolicy Bypass -File` if Windows blocks scripts.

**Using WSL?** Tools inside WSL keep their data there, so run the Linux steps in WSL for those.

</details>

**Then do these three things:**

1. Save the password from `~/.config/ai-brain-backup/restic-passfile` in a password manager. The copy inside the backup cannot help you.
2. Check that `./restore.sh` ended with `TEST RESTORE OK`.
3. If you use a synced folder, check that your sync app has finished uploading it.

### Change the schedule

```sh
AI_BRAIN_SCHEDULE_TIME=09:00 AI_BRAIN_SCHEDULE_LOGIN=1 ./install.sh
```

Re-running `install.sh` keeps your backup folder, password and path lists, but it sets the schedule again, so always give the time you want. Running at logoff is not supported: the system can kill the backup halfway and leave a lock behind.

## Set up with your AI agent

Paste this into Cursor, Claude Code, Codex or another coding agent:

```text
Set up AI Brain Backup (https://github.com/hrsh1209/ai-brain-backup) on this machine so my AI tool data is backed up daily and can be restored on a new computer.

1. Clone the repo into my home folder. Read its README.md and AGENTS.md first. On Windows, use the PowerShell scripts and commands from the README instead of the ones below.
2. Ask me these questions and wait for my answers:
   - Which existing folder should hold the encrypted backup? Suggest one inside my Google Drive or OneDrive folder if I have it.
   - What time should the daily backup run (24h HH:MM)? Default 02:17.
   - Should it also run at login? Default no.
   - Should SSH keys and login files be left out of the backup? Default no. Tell me that leaving them out means signing in again after a restore.
   - Should it create ~/.ai-knowledge/ and add rules for Cursor and Claude Code? Default no. Tell me it adds a section to ~/.claude/CLAUDE.md.
3. If that folder already contains an ai-brain-backup folder, stop and ask me to run ./install.sh myself in a terminal, so I can type its password there. Otherwise run ./install.sh with my answers in AI_BRAIN_DIR, AI_BRAIN_SCHEDULE_TIME, AI_BRAIN_SCHEDULE_LOGIN, AI_BRAIN_SKIP_SECRETS and AI_BRAIN_SETUP_KNOWLEDGE (use 1 for yes, 0 for no).
4. Run ~/.local/bin/ai-brain-backup, then ./restore.sh. Show me the line that says TEST RESTORE OK.
5. Run ~/.local/bin/ai-brain-backup doctor. If something fails, explain it and ask before changing anything.
6. Tell me to save the password from ~/.config/ai-brain-backup/restic-passfile in my password manager. Never print it or ask me to paste it in chat.
7. Report the backup folder, the schedule, and the id of the first snapshot.

Do not delete or move existing files, and do not run RESTORE_LIVE=1, without asking me.
```

## Where to store backups

### A synced folder or external disk (easiest)

Give the installer an existing folder, and it creates an encrypted `ai-brain-backup/` folder inside. Common places:

| Service | Example folder |
|---|---|
| Google Drive (macOS) | `~/Google Drive/My Drive/My AI Brain` |
| OneDrive (macOS) | `~/Library/CloudStorage/OneDrive-<name>/My AI Brain` |
| OneDrive (Windows) | `C:\Users\<you>\OneDrive\My AI Brain` |
| Google Drive (Windows) | `G:\My Drive\My AI Brain` |

- **Uploads happen after the backup.** `ai-brain-backup` cannot see whether your sync app has finished, so check that yourself now and then.
- **Keep the folder available offline** (mirrored, not streamed) if you can. Otherwise a restore has to download everything first.
- **Google Drive has no official Linux app.** Use another target there, or restic's `rclone:` backend.

### Cloud storage or a server

Leave the folder prompt empty, then edit `~/.config/ai-brain-backup/restic.env`:

| Target | `RESTIC_REPOSITORY` |
|---|---|
| Backblaze B2 | `b2:bucket:restic/brain` |
| Azure Blob | `azure:container:/brain` |
| S3 compatible | `s3:s3.region.amazonaws.com/bucket/brain` |
| SFTP (any server or NAS) | `sftp:user@host:/path` |

For a new repository, create it once:

```sh
( . ~/.config/ai-brain-backup/restic.env; restic init )
```

Check your employer's policy before you store work chats anywhere.

## What is backed up

- **Cursor:** chats, plans, rules, skills, agent stores, settings and snippets
- **Claude Code:** `~/.claude` and `~/.claude.json`, plus shared skills in `~/.agents`
- **Other tools, where present:** Codex, Gemini CLI, Copilot CLI, Continue, Aider, OpenCode and Windsurf memories
- **Knowledge notes:** `~/.ai-knowledge`
- **Machine setup:** `~/.ssh`, `~/.gitconfig`, shell config and `gh` config

Chats that exist only in a web account, such as claude.ai or ChatGPT, are **not** included. Use their export feature.

To change the list, edit `~/.config/ai-brain-backup/paths.txt`.

### Which chats come back after a restore

| Tool | Chats backed up | Restore |
|---|---|---|
| Cursor | yes | Reconnected to your projects automatically. Tested. |
| Claude Code | yes | Works when the project has the same folder path as before. |
| Codex, Gemini CLI, Copilot CLI, Continue, OpenCode | their data folders | Files come back. Not tested in the tools themselves. |
| Windsurf | memories only | Chats are not included. |
| Aider | config only | Chat history is normally in each project folder. |
| VS Code Copilot Chat, Cline, JetBrains, Zed | no | Not supported yet. |

**Cursor's chat database can be several GB**, so check that your storage has room. The backup makes a temporary copy, so the same amount of free disk space is needed (three times as much if you leave out logins). To leave the database out, add `AI_BRAIN_SKIP_CURSOR_CHATS=1` to `~/.config/ai-brain-backup/restic.env`.

Cursor chats need Python 3.9 or newer. The installer tries to install it if it is missing.

### Leave out SSH keys and logins

Answer yes when the installer asks, or run this with your own backup time:

```sh
AI_BRAIN_SCHEDULE_TIME=02:17 AI_BRAIN_SKIP_SECRETS=1 ./install.sh
```

New backups then remove known login entries from the copy of Cursor's database, and skip `~/.ssh`, `~/.claude.json`, the backup's own password and the known login files of the supported tools ([full list](backup/excludes-secrets.txt)). Your choice is kept when you re-run the installer; `AI_BRAIN_SKIP_SECRETS=0` includes them again.

- **After a restore** you create new SSH keys, sign in to your tools again, and redo settings kept in the skipped files, such as Claude Code's MCP servers.
- **This is not a secret scanner.** Keys typed into chats, shell config, `~/.gitconfig` or other tool settings are still backed up. Add more patterns to `~/.config/ai-brain-backup/excludes.txt`.
- **Older snapshots still contain them.** To remove them there too on macOS or Linux, run the commands below. This rewrites every snapshot in the backup and cannot be undone. Your sync service may keep deleted files in its trash for a while.

```sh
( . ~/.config/ai-brain-backup/restic.env
  restic rewrite --forget --exclude-file ~/.config/ai-brain-backup/excludes-secrets.txt && restic prune )
```

### Knowledge notes

Your tools save their own history. Lessons worth keeping need a home, so the installer can create `~/.ai-knowledge` with `notes/`, `decisions/` and `prompts/`, and add rules that ask Cursor and Claude Code to write short notes there:

```sh
AI_BRAIN_SCHEDULE_TIME=02:17 AI_BRAIN_SETUP_KNOWLEDGE=1 ./install.sh   # use your own time
```

It keeps existing files and adds one section to `~/.claude/CLAUDE.md`. You can also just tell your agent: *"save this to `~/.ai-knowledge/notes/`"*.

## Restore on a new machine

1. Get the backup password from your password manager.
2. Wait for the backup folder to finish syncing, or connect the disk.
3. Clone this repo, run `./install.sh`, and give the **same** folder and password. For cloud storage, fill in `restic.env` with the same values and skip `restic init`.
4. Run `./restore.sh` to test, then `./restore.sh --dry-run` to list the files it would add or overwrite.
5. Close Cursor and Claude, then run `RESTORE_LIVE=1 ./restore.sh`. It overwrites matching files in your home folder.
6. Open your projects in Cursor. If the restore listed projects that are not on this computer yet, clone them, open each one once, quit Cursor and run `~/.local/bin/ai-brain-backup reconnect`.

**Cursor chats on the new computer:** the restore replaces Cursor's chat list, settings and logins with the ones from the backup. It keeps the current ones next to the database as `state.vscdb.before-restore-<date>`. Delete that file once you are happy with the result, because it can be large.

**Different username or OS?** That works. Files go to the new home folder, and Cursor data goes to the right place for that OS. Cursor chats are reconnected if the project is in the same place inside your home folder. Claude Code names chat folders after the full project path, so if that changed, its old chats may not show up. The `.jsonl` files are still there to read.

**Another laptop's backup?** That works too. Use that backup's folder and **its** password. If several machines share one backup, the newest snapshot is used by default. Pick another with `SNAPSHOT=<id> ./restore.sh`.

Backups work across macOS, Linux and Windows in every direction.

## Search your past chats (MCP)

Optional. A small [MCP](https://modelcontextprotocol.io) server lets your agent search your `~/.ai-knowledge` notes and past Cursor and Claude Code chats, so you can ask *"how did we fix that timeout last month?"*. It needs Python 3.9 or newer and nothing else.

**Cursor:** add this to `~/.cursor/mcp.json` with the full path to your clone:

```json
{
  "mcpServers": {
    "ai-brain": {
      "command": "python3",
      "args": ["/full/path/to/ai-brain-backup/mcp/ai_brain_mcp.py"]
    }
  }
}
```

**Claude Code:**

```sh
claude mcp add --scope user ai-brain -- python3 /full/path/to/ai-brain-backup/mcp/ai_brain_mcp.py
```

On Windows, use `python` instead of `python3`.

- It has two tools, `search_brain` and `read_brain`. Both only read note and chat files on this machine, not your backups.
- **What it finds is sent to the AI model you are using**, including text from other projects. Don't enable it if your work chats must stay separate.
- Common key formats are replaced with `[redacted]`, but that does not catch every secret.

## Keep it healthy

Once a month, run:

```sh
~/.local/bin/ai-brain-backup verify
```

It checks the backup, restores the latest snapshot to a temporary folder, and checks that the chat files are readable. It should end with `VERIFY OK`.

| Command | What it does |
|---|---|
| `ai-brain-backup` | back up now |
| `ai-brain-backup status` | last backup and latest snapshot |
| `ai-brain-backup list` | all snapshots |
| `ai-brain-backup verify` | full check, as above |
| `ai-brain-backup doctor` | check restic, permissions, password and schedule |
| `ai-brain-backup reconnect` | show restored Cursor chats for projects you cloned later |

These short names need `~/.local/bin` on your `PATH`. Otherwise use `~/.local/bin/ai-brain-backup`.

**Optional settings** in `~/.config/ai-brain-backup/restic.env`:

| Setting | Default | Purpose |
|---|---|---|
| `AI_BRAIN_NOTIFY_WEBHOOK` | none | also send failures to a Slack or Discord webhook |
| `AI_BRAIN_NO_NOTIFY` | `0` | `1` turns off all failure alerts |
| `AI_BRAIN_KEEP_DAILY` / `_WEEKLY` / `_MONTHLY` | `14` / `8` / `12` | how many snapshots to keep; cleanup runs with Sunday backups |

A failed backup shows a desktop notification where the system allows it. A backup that never starts, for example because the machine is off, cannot alert you, so check `status` too.

Each backup also contains `~/.config/ai-brain-backup/manifest.json`, which records the time, computer name, OS, restic version and which AI tools were found.

## Troubleshooting

| Problem | Fix |
|---|---|
| `ai-brain-backup: command not found` | use `~/.local/bin/ai-brain-backup`, or add `~/.local/bin` to your `PATH` |
| `repository is already locked` | check that no backup is running, then run `( . ~/.config/ai-brain-backup/restic.env; restic unlock )` |
| `wrong password or no key found` | use the password saved for **this** backup; each backup has its own |
| restore fails with an old restic | restic 0.16 or newer is needed; get a [current release](https://github.com/restic/restic/releases) (Ubuntu 22.04 ships an older one) |
| Cursor chats missing after a restore | clone the project to the same place, open it once, quit Cursor, then run `~/.local/bin/ai-brain-backup reconnect` |
| anything else | run `~/.local/bin/ai-brain-backup doctor`, then read the log (see [Support](#support)) |

## Upgrade or uninstall

**Upgrade** from the cloned folder, giving your own backup time:

```sh
git pull && AI_BRAIN_SCHEDULE_TIME=02:17 ./install.sh
```

**Uninstall** by removing the daily job and the command. Your backups are not touched.

```sh
# macOS
launchctl bootout "gui/$(id -u)/com.user.ai-brain-backup"
rm ~/Library/LaunchAgents/com.user.ai-brain-backup.plist ~/.local/bin/ai-brain-backup

# Linux with systemd
systemctl --user disable --now ai-brain-backup.timer
rm ~/.config/systemd/user/ai-brain-backup.{service,timer} ~/.local/bin/ai-brain-backup
```

On Linux with cron, run `crontab -e` and delete the lines ending in `# ai-brain-backup`.

```powershell
# Windows
Unregister-ScheduledTask -TaskName 'AI Brain Backup'
Remove-Item "$env:USERPROFILE\.local\bin\ai-brain-backup.cmd", "$env:USERPROFILE\.local\bin\ai-brain-backup.ps1"
```

Settings and the password stay in `~/.config/ai-brain-backup`. Save the password before you delete that folder.

## Support

| | macOS | Linux and WSL | Windows |
|---|---|---|---|
| Daily job | launchd | systemd user timer, else cron | Task Scheduler, while you are signed in |
| Cursor data | `~/Library/Application Support/Cursor` | `~/.config/Cursor` | `~\AppData\Roaming\Cursor` |
| Log | `~/Library/Logs/ai-brain-backup.log` | `~/.local/state/ai-brain-backup/ai-brain-backup.log` | same as Linux |

Every change is tested on Ubuntu and Windows in CI. Windows support is new, so please report problems. macOS is tested by hand. Other Linux distributions should work but are not tested.

## Contributing

Issues and pull requests are welcome. Read [AGENTS.md](AGENTS.md) for the layout, rules and tests. Never commit secrets or chat transcripts.
