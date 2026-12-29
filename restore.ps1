# Restore on Windows. Works with backups made on Windows, macOS or Linux.
#   .\restore.ps1               test: restore to a private temp dir, then delete it
#   .\restore.ps1 -DryRun       list the files a live restore would add or overwrite
#   .\restore.ps1 -Live         restore into your user folder, overwriting matching files
#   .\restore.ps1 -Snapshot ID  pick a snapshot (default: latest)
param([switch]$DryRun, [switch]$Live, [string]$Snapshot = 'latest')
$ErrorActionPreference = 'Stop'
$UserHome = $env:USERPROFILE
$EnvFile = Join-Path $UserHome '.config/ai-brain-backup/restic.env'
$CursorHere = 'AppData/Roaming/Cursor'
$CursorTool = Join-Path $PSScriptRoot 'backup/cursor_chats.py'
$CursorDb = Join-Path $UserHome "$CursorHere/User/globalStorage/state.vscdb"
$CursorDirs = @($CursorHere, 'Library/Application Support/Cursor', '.config/Cursor')
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { Write-Verbose 'no console' }

function Invoke-Restic([string[]]$Arguments) {
  $ErrorActionPreference = 'Continue'  # PowerShell 5.1 turns native stderr into errors
  & restic @Arguments 2>&1 | ForEach-Object { "$_" }
  if ($LASTEXITCODE -ne 0) { throw "restic $($Arguments[0]) failed (exit code $LASTEXITCODE)" }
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

function Invoke-CursorTool([string[]]$Arguments) {
  $ErrorActionPreference = 'Continue'
  & (Find-Python) $CursorTool @Arguments 2>&1 | ForEach-Object { "$_" }
  if ($LASTEXITCODE -ne 0) { throw "Cursor chats: $($Arguments[0]) failed" }
}

if (-not (Test-Path -LiteralPath $EnvFile)) { throw "missing $EnvFile (run install.ps1)" }
if (-not (Get-Command restic -ErrorAction SilentlyContinue)) { throw 'restic not installed or not on PATH' }
foreach ($line in [IO.File]::ReadAllLines($EnvFile)) {
  if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
    $name = $Matches[1]
    $value = $Matches[2].Trim() -replace '^(["''])(.*)\1$', '$2'
    [Environment]::SetEnvironmentVariable($name, $value.Replace('$HOME', $UserHome), 'Process')
  }
}

# Every snapshot contains <old home>/.config/ai-brain-backup, which reveals the old home.
$listing = @(Invoke-Restic @('ls', '-l', $Snapshot))
$oldHome = $listing | ForEach-Object {
  if ($_ -match '^d[^/]* (/.*)/\.config/ai-brain-backup$') { $Matches[1] }
} | Select-Object -First 1
if (-not $oldHome) { throw "cannot find the original home directory in snapshot $Snapshot" }
Write-Host "Snapshot: $Snapshot (home was $oldHome)"

# Cursor's chat database: the consistent copy if there is one, else the file itself.
$chats = @('.config/ai-brain-backup/cursor-state.vscdb') + @($CursorDirs | ForEach-Object { "$_/User/globalStorage/state.vscdb" }) |
  Where-Object { $name = " $oldHome/$_"; $listing | Where-Object { $_.StartsWith('-') -and $_.EndsWith($name) } } |
  Select-Object -First 1

if ($DryRun) {
  $overwrite = 0
  $added = 0
  foreach ($line in $listing) {
    if ($line -notmatch '^-[^/]* (/.*)$') { continue }
    $path = $Matches[1]
    if (-not $path.StartsWith("$oldHome/", [StringComparison]::Ordinal)) { continue }
    $relative = $path.Substring($oldHome.Length + 1)
    if ($relative -eq $chats) { $relative = "$CursorHere/User/globalStorage/state.vscdb" }
    elseif ($relative.StartsWith('.config/ai-brain-backup/') -or $relative.Contains('/Cursor/User/globalStorage/state.vscdb')) { continue }
    foreach ($dir in $CursorDirs) {
      if ($relative.StartsWith("$dir/")) { $relative = $CursorHere + $relative.Substring($dir.Length); break }
    }
    $target = Join-Path $UserHome $relative
    if (Test-Path -LiteralPath $target) { "[OVERWRITE] $target"; $overwrite++ } else { "[NEW]       $target"; $added++ }
  }
  "DRY RUN: $overwrite file(s) would be overwritten, $added new file(s) would be created. Nothing changed."
  exit 0
}

if (-not $Live) {
  $target = Join-Path ([IO.Path]::GetTempPath()) ('ai-brain-restore.' + [Guid]::NewGuid().ToString('N'))
  try {
    Invoke-Restic @('restore', "${Snapshot}:$oldHome", '--target', $target) | Out-Null
    $files = @(Get-ChildItem -LiteralPath $target -Recurse -File -Force)
    "files:       $($files.Count)"
    "transcripts: $(@($files | Where-Object { $_.Extension -eq '.jsonl' }).Count)"
    if ($files.Count -eq 0) { throw 'restore produced no files' }
    if (-not $chats) { 'Cursor chats: not in this backup' }
    elseif (Find-Python) { Invoke-CursorTool @('check', (Join-Path $target $chats)) }
    else { 'Cursor chats: in this backup, not checked (Python 3.9 or newer is needed to restore them)' }
  } finally {
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
  }
  'Temp copy deleted.'
  'TEST RESTORE OK'
  exit 0
}

if ($chats) {
  if (-not (Find-Python)) { throw 'Python 3.9 or newer is needed to restore the Cursor chats. Nothing was changed.' }
  Invoke-CursorTool @('closed', $CursorDb)
  Write-Host "Cursor's chat list, settings and logins on this computer are replaced by the ones in the backup."
  Write-Host 'The current ones are kept in a separate file.'
}
Write-Host "LIVE restore overwrites matching files in $UserHome (close Cursor and Claude first)."
$answer = if ([Console]::IsInputRedirected) { [Console]::In.ReadLine() } else { Read-Host 'Type RESTORE to confirm' }
if ($answer -cne 'RESTORE') { 'Aborted.'; exit 0 }

# Cursor's data dir differs per OS, so it is restored separately.
# This machine's own backup config is kept.
$excludes = foreach ($dir in $CursorDirs + '.config/ai-brain-backup') { '--exclude'; "/$dir" }
Invoke-Restic (@('restore', "${Snapshot}:$oldHome", '--target', $UserHome) + $excludes)
foreach ($dir in $CursorDirs) {
  if ($listing | Where-Object { $_ -match '^d' -and $_.EndsWith(" $oldHome/$dir") }) {
    Invoke-Restic @('restore', "${Snapshot}:$oldHome/$dir", '--target', (Join-Path $UserHome $CursorHere),
      '--exclude', '/User/globalStorage/state.vscdb*')
  }
}
if ($chats) {
  $stage = Join-Path $UserHome ('.config/ai-brain-backup/restore.' + [Guid]::NewGuid().ToString('N'))
  $folder, $file = ($chats -replace '/[^/]+$', ''), ($chats -replace '^.*/', '')
  try {
    Invoke-Restic @('restore', "${Snapshot}:$oldHome/$folder", '--target', $stage, '--include', "/$file")
    Invoke-CursorTool @('install', (Join-Path $stage $file), $CursorDb, '--home', $UserHome, '--old-home', $oldHome)
  } catch { throw "everything else was restored, but not the Cursor chats: $_" }
  finally { if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force } }
} else { 'NOTE: this backup has no Cursor chats, so none were restored.' }
"LIVE RESTORE OK -> $UserHome"
