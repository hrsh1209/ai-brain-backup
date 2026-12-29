# Windows installer (PowerShell 5.1 or newer). Safe to re-run.
#   powershell -ExecutionPolicy Bypass -File .\install.ps1
# Uses the same AI_BRAIN_* environment variables as install.sh for unattended installs.
$ErrorActionPreference = 'Stop'
$Src = $PSScriptRoot
$UserHome = $env:USERPROFILE
$OnWindows = $env:OS -eq 'Windows_NT'
$ConfDir = Join-Path $UserHome '.config/ai-brain-backup'
$BinDir = Join-Path $UserHome '.local/bin'
$PassFile = Join-Path $ConfDir 'restic-passfile'
$EnvFile = Join-Path $ConfDir 'restic.env'
$Ask = -not [Console]::IsInputRedirected -and -not $env:CI
$Utf8 = New-Object System.Text.UTF8Encoding $false

function Get-Setting([string]$Name, [string]$Prompt, [string]$Default) {
  $value = [Environment]::GetEnvironmentVariable($Name)
  if (-not $value -and $Ask) { $value = Read-Host $Prompt }
  if ($value) { $value.Trim() } else { $Default }
}

function Get-Choice([string]$Name, [string]$Prompt, [string]$Default) {
  $value = Get-Setting $Name "$Prompt [$(if ($Default -eq '1') { 'Y/n' } else { 'y/N' })]" $Default
  if ($value -match '^(1|y|yes)$') { return $true }
  if ($value -match '^(0|n|no)$') { return $false }
  throw "$Name must be 0 or 1, not '$value'"
}

function Test-Repository([string]$Repo, [string]$PasswordFile) {
  $ErrorActionPreference = 'Continue'
  & restic -r $Repo --password-file $PasswordFile cat config 2>&1 | Out-Null
  $LASTEXITCODE -eq 0
}

function Find-Python {
  $ErrorActionPreference = 'Continue'
  foreach ($name in 'python', 'python3', 'py') {
    if (-not (Get-Command $name -ErrorAction SilentlyContinue)) { continue }
    # The Microsoft Store placeholder is also called python, so check that it really runs.
    & $name -c 'import sqlite3, sys; sys.exit(sys.version_info < (3, 9))' 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { return $name }
  }
}

Write-Host '==> Tools (windows)'
if (-not (Get-Command restic -ErrorAction SilentlyContinue)) {
  if (Get-Command winget -ErrorAction SilentlyContinue) {
    winget install --id restic.restic -e --accept-source-agreements --accept-package-agreements
  } elseif (Get-Command scoop -ErrorAction SilentlyContinue) { scoop install restic }
  elseif (Get-Command choco -ErrorAction SilentlyContinue) { choco install restic -y }
  $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'),
    [Environment]::GetEnvironmentVariable('Path', 'User')) -join [IO.Path]::PathSeparator
  if (-not (Get-Command restic -ErrorAction SilentlyContinue)) {
    throw 'restic was not found. Install it from https://github.com/restic/restic/releases, add it to PATH, then run this again.'
  }
}
restic version
if (-not (Find-Python)) {
  if (Get-Command winget -ErrorAction SilentlyContinue) {
    winget install --id Python.Python.3.13 -e --accept-source-agreements --accept-package-agreements
  } elseif (Get-Command scoop -ErrorAction SilentlyContinue) { scoop install python }
  elseif (Get-Command choco -ErrorAction SilentlyContinue) { choco install python -y }
  # New entries first, so the real Python wins over the Microsoft Store placeholder.
  $env:Path = @([Environment]::GetEnvironmentVariable('Path', 'User'), [Environment]::GetEnvironmentVariable('Path', 'Machine'),
    $env:Path) -join [IO.Path]::PathSeparator
  if (-not (Find-Python)) {
    Write-Host 'WARNING: Python 3.9 or newer not found. Cursor chats will not be backed up until you install it.'
  }
}

Write-Host "==> Config ($ConfDir)"
New-Item -ItemType Directory -Force -Path $ConfDir, $BinDir, (Join-Path $UserHome '.local/state/ai-brain-backup') | Out-Null
if ($OnWindows) {
  # Keep other standard users from reading the password (administrators still can).
  $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
  icacls $ConfDir /inheritance:r /grant:r "*${sid}:(OI)(CI)F" '*S-1-5-18:(OI)(CI)F' /q | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "could not protect $ConfDir" }
}
$pathsFile = Join-Path $ConfDir 'paths.txt'
if (Test-Path -LiteralPath $pathsFile) { Write-Host 'kept existing paths.txt' }
else {
  $lists = foreach ($name in 'paths.common.txt', 'paths.windows.txt') { [IO.File]::ReadAllText((Join-Path $Src "backup/$name")) }
  [IO.File]::WriteAllText($pathsFile, ($lists -join "`n"), $Utf8)
}
$excludesFile = Join-Path $ConfDir 'excludes.txt'
if (-not (Test-Path -LiteralPath $excludesFile)) { Copy-Item (Join-Path $Src 'backup/excludes.txt') $excludesFile }

$secretsFile = Join-Path $ConfDir 'excludes-secrets.txt'
$current = if (Test-Path -LiteralPath $secretsFile) { '1' } else { '0' }
if (Get-Choice 'AI_BRAIN_SKIP_SECRETS' 'Leave SSH keys and login files out of backups?' $current) {
  Copy-Item (Join-Path $Src 'backup/excludes-secrets.txt') $secretsFile -Force
  Write-Host 'SSH keys and login files: left out of new backups'
} else {
  if ($current -eq '1') { Remove-Item -LiteralPath $secretsFile }
  Write-Host 'SSH keys and login files: included (encrypted)'
}

function Connect-Folder([string]$Dir) {
  if ($Dir.StartsWith('~')) { $Dir = $UserHome + $Dir.Substring(1) }
  if (-not [IO.Path]::IsPathRooted($Dir) -or -not (Test-Path -LiteralPath $Dir -PathType Container)) {
    throw "not an existing absolute folder: $Dir"
  }
  $repo = Join-Path $Dir 'ai-brain-backup'
  $temp = Join-Path $ConfDir ('pass.' + [Guid]::NewGuid().ToString('N'))
  try {
    if (Test-Path -LiteralPath (Join-Path $repo 'config')) {
      Write-Host "Found an existing backup in $repo"
      $password = $env:AI_BRAIN_PASSWORD
      if (-not $password -and $Ask) {
        $secure = Read-Host 'Its password' -AsSecureString
        $password = (New-Object System.Net.NetworkCredential('', $secure)).Password
      }
      [IO.File]::WriteAllText($temp, "$password`n", $Utf8)
      if (-not (Test-Repository $repo $temp)) { throw 'cannot open the backup (wrong password?)' }
    } else {
      if (Test-Path -LiteralPath $PassFile) { throw "$PassFile already exists; move it away first" }
      $bytes = New-Object byte[] 32
      $random = [Security.Cryptography.RandomNumberGenerator]::Create()
      $random.GetBytes($bytes)
      $random.Dispose()
      [IO.File]::WriteAllText($temp, [Convert]::ToBase64String($bytes) + "`n", $Utf8)
      restic -r $repo --password-file $temp init
      if ($LASTEXITCODE -ne 0) { throw 'restic init failed' }
      Write-Host "`nIMPORTANT: save the password from $PassFile"
      Write-Host 'in a password manager now. Without it, this backup cannot be opened.'
    }
    Move-Item -LiteralPath $temp -Destination $PassFile -Force
  } finally {
    if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp }
  }
  [IO.File]::WriteAllText($EnvFile, "RESTIC_REPOSITORY=$repo`nRESTIC_PASSWORD_FILE=$PassFile`n", $Utf8)
}

if (Test-Path -LiteralPath $EnvFile) { Write-Host 'kept existing restic.env' }
else {
  $dir = Get-Setting 'AI_BRAIN_DIR' 'Existing folder for encrypted backups (synced drive or external disk; empty for cloud storage)' ''
  if ($dir) { Connect-Folder $dir }
  else {
    Copy-Item (Join-Path $Src 'backup/restic.env.example') $EnvFile
    Write-Host "created ${EnvFile}: edit it before the first backup"
  }
}

$script = Join-Path $BinDir 'ai-brain-backup.ps1'
Copy-Item (Join-Path $Src 'backup/ai-brain-backup.ps1') $script -Force
Copy-Item (Join-Path $Src 'backup/cursor_chats.py') (Join-Path $BinDir 'ai-brain-backup-cursor.py') -Force
[IO.File]::WriteAllText((Join-Path $BinDir 'ai-brain-backup.cmd'),
  "@powershell -NoProfile -ExecutionPolicy Bypass -File `"%~dp0ai-brain-backup.ps1`" %*`r`n", $Utf8)

Write-Host '==> Daily job'
if ($env:AI_BRAIN_NO_SCHEDULE -eq '1') { Write-Host 'skipped' }
else {
  $time = Get-Setting 'AI_BRAIN_SCHEDULE_TIME' 'Daily backup time (HH:MM, 24h) [02:17]' '02:17'
  if ($time -notmatch '^([01][0-9]|2[0-3]):[0-5][0-9]$') { throw "invalid time '$time' (use HH:MM, 00:00-23:59)" }
  $login = Get-Choice 'AI_BRAIN_SCHEDULE_LOGIN' 'Also run backup at login?' '0'
  $action = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$script`""
  $at = [datetime]::ParseExact($time, 'HH:mm', [Globalization.CultureInfo]::InvariantCulture)
  $triggers = @(New-ScheduledTaskTrigger -Daily -At $at)
  if ($login) {
    $triggers += New-ScheduledTaskTrigger -AtLogOn -User ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
  }
  $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Hours 2)
  Register-ScheduledTask -TaskName 'AI Brain Backup' -Action $action -Trigger $triggers -Settings $settings -Force | Out-Null
  Write-Host "Task Scheduler: daily $time while you are signed in, catches up after downtime (at login: $login)"
}

if (Get-Choice 'AI_BRAIN_SETUP_KNOWLEDGE' 'Set up ~/.ai-knowledge/ and agent rules (Cursor + Claude Code)?' '0') {
  Write-Host '==> AI Knowledge ruleset'
  $knowledge = Join-Path $UserHome '.ai-knowledge'
  $rules = Join-Path $UserHome '.cursor/rules'
  $claude = Join-Path $UserHome '.claude'
  New-Item -ItemType Directory -Force -Path (Join-Path $knowledge 'notes'), (Join-Path $knowledge 'decisions'),
    (Join-Path $knowledge 'prompts'), $rules, $claude | Out-Null
  $readme = Join-Path $knowledge 'README.md'
  if (-not (Test-Path -LiteralPath $readme)) { Copy-Item (Join-Path $Src 'knowledge/README.template.md') $readme }
  $rule = Join-Path $rules 'ai-knowledge.mdc'
  if (-not (Test-Path -LiteralPath $rule)) { Copy-Item (Join-Path $Src 'knowledge/ai-knowledge.mdc') $rule }
  $claudeFile = Join-Path $claude 'CLAUDE.md'
  $text = if (Test-Path -LiteralPath $claudeFile) { [IO.File]::ReadAllText($claudeFile) } else { '' }
  if (-not $text.Contains('.ai-knowledge')) {
    $section = "## AI Knowledge`n`n- After any non-trivial solve (bug fix, design decision, infra change, hard-won lesson), write a short note to ``~/.ai-knowledge/notes/YYYY-MM-DD-<slug>.md`` (problem, decision/fix, reusable lesson, gotchas). Use ``~/.ai-knowledge/decisions/`` for architecture choices. Never store secrets, tokens, or raw transcripts there.`n"
    if ($text) { $section = "`n" + $section }
    [IO.File]::AppendAllText($claudeFile, $section, $Utf8)
  }
}

Write-Host @'

NEXT STEPS
  Back up now:        & "$env:USERPROFILE\.local\bin\ai-brain-backup.cmd"
  Prove it restores:  powershell -ExecutionPolicy Bypass -File .\restore.ps1
  New computer:       powershell -ExecutionPolicy Bypass -File .\restore.ps1 -Live
'@
