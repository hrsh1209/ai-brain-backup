# AI Brain Backup CLI for Windows (PowerShell 5.1 or newer).
#   ai-brain-backup [run|status|list|verify|doctor|help]
param([string]$Command = 'run')
$ErrorActionPreference = 'Stop'
$UserHome = $env:USERPROFILE
$env:HOME = $UserHome  # restic expands $HOME in the exclude files
$ConfDir = Join-Path $UserHome '.config/ai-brain-backup'
$StateDir = Join-Path $UserHome '.local/state/ai-brain-backup'
$EnvFile = Join-Path $ConfDir 'restic.env'
$ExcludesFile = Join-Path $ConfDir 'excludes.txt'
$SecretsFile = Join-Path $ConfDir 'excludes-secrets.txt'  # present only when secrets are left out
$LogFile = Join-Path $StateDir 'ai-brain-backup.log'
$LastSuccess = Join-Path $StateDir 'last-success'
$TaskName = 'AI Brain Backup'
$Utf8 = New-Object System.Text.UTF8Encoding $false
try { [Console]::OutputEncoding = $Utf8 } catch { Write-Verbose 'no console' }

function Write-Log([string]$Message) {
  $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
  Write-Host $line
  [IO.File]::AppendAllText($LogFile, $line + [Environment]::NewLine, $Utf8)
}

function Find-Restic {
  if (Get-Command restic -ErrorAction SilentlyContinue) { return }
  # A scheduled task can start with an old PATH, so read the current one.
  $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'),
    [Environment]::GetEnvironmentVariable('Path', 'User')) -join [IO.Path]::PathSeparator
  if (-not (Get-Command restic -ErrorAction SilentlyContinue)) { throw 'restic not installed (run install.ps1)' }
}

function Import-ResticEnv {
  if (-not (Test-Path -LiteralPath $EnvFile)) { throw "missing $EnvFile (run install.ps1)" }
  Find-Restic
  foreach ($line in [IO.File]::ReadAllLines($EnvFile)) {
    if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
      $name = $Matches[1]
      $value = $Matches[2].Trim() -replace '^(["''])(.*)\1$', '$2'
      [Environment]::SetEnvironmentVariable($name, $value.Replace('$HOME', $UserHome), 'Process')
    }
  }
  if (-not $env:RESTIC_REPOSITORY) { throw "RESTIC_REPOSITORY unset in $EnvFile" }
  if (-not ($env:RESTIC_PASSWORD_FILE -or $env:RESTIC_PASSWORD -or $env:RESTIC_PASSWORD_COMMAND)) {
    throw "no RESTIC_PASSWORD* set in $EnvFile"
  }
}

function Invoke-Restic([string[]]$Arguments) {
  $ErrorActionPreference = 'Continue'  # PowerShell 5.1 turns native stderr into errors
  & restic @Arguments 2>&1 | ForEach-Object { "$_" }
  if ($LASTEXITCODE -ne 0) { throw "restic $($Arguments[0]) failed (exit code $LASTEXITCODE)" }
}

function Send-FailureNotice([string]$Message) {
  if ($env:AI_BRAIN_NO_NOTIFY -eq '1') { return }
  try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $icon = New-Object System.Windows.Forms.NotifyIcon
    $icon.Icon = [System.Drawing.SystemIcons]::Error
    $icon.Visible = $true
    $icon.ShowBalloonTip(10000, 'AI Brain Backup Failed', $Message, 'Error')
    Start-Sleep -Seconds 6
    $icon.Dispose()
  } catch { Write-Verbose "no desktop notification: $_" }
  if ($env:AI_BRAIN_NOTIFY_WEBHOOK) {
    $text = "[ai-brain-backup] FAILED on $([Environment]::MachineName): $Message"
    $body = @{ text = $text; content = $text } | ConvertTo-Json -Compress
    try {
      Invoke-RestMethod -Uri $env:AI_BRAIN_NOTIFY_WEBHOOK -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 10 | Out-Null
    } catch { Write-Verbose 'webhook failed' }
  }
}

function Read-PathList([string]$File) {
  foreach ($line in [IO.File]::ReadAllLines($File)) {
    $line = $line.Trim()
    if ($line -and -not $line.StartsWith('#') -and -not $line.StartsWith('*')) {
      [IO.Path]::GetFullPath($line.Replace('$HOME', $UserHome)).TrimEnd('\', '/')
    }
  }
}

function Write-Manifest([int]$Count) {
  $known = @('cursor:.cursor', 'claude-code:.claude', 'codex:.codex', 'gemini-cli:.gemini', 'copilot-cli:.copilot',
    'continue:.continue', 'opencode:.config/opencode', 'windsurf:.codeium/windsurf')
  $tools = @(foreach ($entry in $known) {
      $name, $dir = $entry -split ':', 2
      if (Test-Path -LiteralPath (Join-Path $UserHome $dir) -PathType Container) { $name }
    })
  $manifest = [ordered]@{
    schema         = 1
    timestamp      = (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
    hostname       = [Environment]::MachineName
    os             = 'Windows'
    arch           = "$env:PROCESSOR_ARCHITECTURE"
    restic_version = ("$(& restic version)" -split ' ')[1]
    tools          = $tools
    paths_count    = $Count
  }
  [IO.File]::WriteAllText((Join-Path $ConfDir 'manifest.json'), ($manifest | ConvertTo-Json), $Utf8)
}

function Invoke-Backup {
  New-Item -ItemType Directory -Force -Path $StateDir | Out-Null
  try {
    Import-ResticEnv
    # restic does not apply excludes to paths named directly, so drop those here.
    $secret = @()
    $excludes = @('--exclude-file', $ExcludesFile)
    if (Test-Path -LiteralPath $SecretsFile) {
      $secret = @(Read-PathList $SecretsFile)
      $excludes += @('--exclude-file', $SecretsFile)
      Write-Log 'Leaving out SSH keys and login files'
    }
    $paths = @()
    foreach ($path in Read-PathList (Join-Path $ConfDir 'paths.txt')) {
      if ($secret -contains $path) { continue }
      if (Test-Path -LiteralPath $path) { $paths += $path } else { Write-Log "skip (not present): $path" }
    }
    if ($paths.Count -eq 0) { throw 'no existing paths to back up' }
    Write-Manifest $paths.Count
    Write-Log "Backing up $($paths.Count) paths -> $env:RESTIC_REPOSITORY"
    Invoke-Restic (@('backup') + $paths + $excludes + @('--tag', 'ai-brain')) | ForEach-Object { Write-Log $_ }

    if ((Get-Date).DayOfWeek -eq 'Sunday') {
      $keep = @{ DAILY = 14; WEEKLY = 8; MONTHLY = 12 }
      foreach ($name in @($keep.Keys)) {
        $value = [Environment]::GetEnvironmentVariable("AI_BRAIN_KEEP_$name")
        if ($value) { $keep[$name] = $value }
      }
      Write-Log 'Weekly prune...'
      Invoke-Restic @('forget', '--tag', 'ai-brain', '--keep-daily', $keep.DAILY, '--keep-weekly', $keep.WEEKLY,
        '--keep-monthly', $keep.MONTHLY, '--prune') | ForEach-Object { Write-Log $_ }
    }
    [IO.File]::WriteAllText($LastSuccess, '')
    (Get-Item -LiteralPath $LastSuccess).LastWriteTime = Get-Date
    Write-Log 'OK backup complete.'
  } catch {
    Write-Log "ERROR: $_"
    Send-FailureNotice "Backup failed (check $LogFile)"
    exit 1
  }
}

function Get-BackupAge {
  if (-not (Test-Path -LiteralPath $LastSuccess)) { return $null }
  [int][Math]::Floor(((Get-Date) - (Get-Item -LiteralPath $LastSuccess).LastWriteTime).TotalHours)
}

function Show-Status {
  Import-ResticEnv
  "Repository: $env:RESTIC_REPOSITORY"
  if (Test-Path -LiteralPath $SecretsFile) { 'SSH keys and login files: left out of new backups' }
  else { 'SSH keys and login files: included (encrypted)' }
  $age = Get-BackupAge
  if ($null -eq $age) { 'Last backup: never' }
  else {
    "Last backup: ${age}h ago"
    if ($age -ge 48) { 'WARNING: last backup is older than 48 hours' }
  }
  'Latest snapshot:'
  Invoke-Restic @('snapshots', '--tag', 'ai-brain', '--latest', '1')
}

function Test-JsonLine([string]$Line) {
  # ConvertFrom-Json in PowerShell 5.1 rejects long lines, so use the .NET reader.
  $quota = [System.Xml.XmlDictionaryReaderQuotas]::Max
  $reader = [System.Runtime.Serialization.Json.JsonReaderWriterFactory]::CreateJsonReader($Utf8.GetBytes($Line), $quota)
  try { while ($reader.Read()) { continue }; return $true } catch { return $false } finally { $reader.Dispose() }
}

function Test-Backup {
  Import-ResticEnv
  '==> 1/3 Checking repository integrity'
  Invoke-Restic @('check')
  '==> 2/3 Test-restoring latest snapshot to private temp dir'
  $oldHome = Invoke-Restic @('ls', 'latest') | ForEach-Object {
    if ($_ -match '^(/.*)/\.config/ai-brain-backup$') { $Matches[1] }
  } | Select-Object -First 1
  if (-not $oldHome) { throw 'cannot locate home directory in latest snapshot' }
  $target = Join-Path ([IO.Path]::GetTempPath()) ('ai-brain-verify.' + [Guid]::NewGuid().ToString('N'))
  try {
    Invoke-Restic @('restore', "latest:$oldHome", '--target', $target) | Out-Null
    $files = @(Get-ChildItem -LiteralPath $target -Recurse -File -Force)
    $chats = @($files | Where-Object { $_.Extension -eq '.jsonl' })
    "Restored files: $($files.Count) (transcripts: $($chats.Count))"
    if ($files.Count -eq 0) { throw 'verify restored 0 files' }
    '==> 3/3 Validating JSONL transcripts'
    # PowerShell 5.1 does not load the JSON reader by default.
    if ($PSVersionTable.PSEdition -ne 'Core') { Add-Type -AssemblyName System.Runtime.Serialization }
    $bad = 0
    foreach ($chat in $chats) {
      # Close the file even after an error: Windows cannot delete open files.
      $stream = New-Object IO.StreamReader $chat.FullName, $Utf8
      try {
        while ($null -ne ($line = $stream.ReadLine())) {
          if ($line.Trim() -and -not (Test-JsonLine $line)) { "WARN: invalid JSONL: $($chat.FullName)"; $bad++; break }
        }
      } finally { $stream.Dispose() }
    }
    if ($bad) { throw "$bad transcript file(s) failed JSONL validation" }
    "JSONL valid: $($chats.Count) file(s)"
  } finally {
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
  }
  'VERIFY OK'
}

function Test-Setup {
  $issues = 0
  '==> AI Brain Backup Doctor'
  try {
    Find-Restic
    $version = ("$(& restic version)" -split ' ')[1]
    if ([version]($version -replace '-.*$', '') -ge [version]'0.16.0') { "[OK]   restic $version (>= 0.16)" }
    else { "[FAIL] restic $version is too old (need >= 0.16)"; $issues++ }
    Import-ResticEnv
    "[OK]   $EnvFile"
    Invoke-Restic @('cat', 'config') | Out-Null
    '[OK]   repository reachable and password valid'
  } catch { "[FAIL] $_"; $issues++ }
  $age = Get-BackupAge
  if ($null -eq $age) { '[WARN] no backup completed yet' }
  elseif ($age -lt 48) { "[OK]   last backup ${age}h ago" }
  else { "[WARN] last backup ${age}h ago (>48h)" }
  if ((Get-Command Get-ScheduledTask -ErrorAction SilentlyContinue) -and
    (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)) { '[OK]   scheduled task found' }
  else { '[WARN] no scheduled task found (run install.ps1)' }
  if ($issues) { "DOCTOR FOUND $issues ISSUE(S)"; exit 1 }
  'DOCTOR OK'
}

$usage = @'
Usage: ai-brain-backup [command]

  run     Run encrypted backup now (default)
  status  Show repository, last backup age, and latest snapshot
  list    List all snapshots
  verify  Check the repository, test-restore the latest snapshot, validate JSONL transcripts
  doctor  Diagnose restic, repository and schedule
  help    Show this help
'@

switch ($Command) {
  'run' { Invoke-Backup }
  'status' { Show-Status }
  'list' { Import-ResticEnv; Invoke-Restic @('snapshots', '--tag', 'ai-brain') }
  'verify' { Test-Backup }
  'doctor' { Test-Setup }
  'help' { $usage }
  default { "Unknown command: $Command"; $usage; exit 1 }
}
