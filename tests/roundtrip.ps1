# End-to-end test for the Windows scripts in throwaway user folders. Needs restic on PATH.
# Never touches the real user folder or schedule.
$ErrorActionPreference = 'Stop'
$Src = Split-Path $PSScriptRoot -Parent
$Shell = (Get-Process -Id $PID).Path
$Work = Join-Path ([IO.Path]::GetTempPath()) ('ai-brain-test.' + [Guid]::NewGuid().ToString('N'))
$realProfile = $env:USERPROFILE
foreach ($name in 'DIR', 'PASSWORD', 'SKIP_SECRETS', 'SETUP_KNOWLEDGE') {
  [Environment]::SetEnvironmentVariable("AI_BRAIN_$name", $null)
}
$env:AI_BRAIN_NO_SCHEDULE = '1'
$env:AI_BRAIN_NO_NOTIFY = '1'
$env:AI_BRAIN_NO_PROCESS_CHECK = '1'
$Python = if ($env:OS -eq 'Windows_NT') { 'python' } else { 'python3' }
$env:RESTIC_CACHE_DIR = Join-Path $Work 'cache'
$env:CI = 'true'

function Assert($Condition, [string]$Message) { if (-not $Condition) { throw "FAIL: $Message" } }

# Runs a script as a separate process with another user folder; returns its output, sets $script:Code.
function Invoke-As([string]$UserFolder, [string]$Script, [string[]]$Arguments = @(), [hashtable]$Set = @{}, [string]$InputText = '') {
  $ErrorActionPreference = 'Continue'
  $env:USERPROFILE = $UserFolder
  foreach ($key in $Set.Keys) { [Environment]::SetEnvironmentVariable($key, $Set[$key]) }
  $out = $InputText | & $Shell -NoProfile -ExecutionPolicy Bypass -File $Script @Arguments 2>&1 | ForEach-Object { "$_" }
  $script:Code = $LASTEXITCODE
  foreach ($key in $Set.Keys) { [Environment]::SetEnvironmentVariable($key, $null) }
  $env:USERPROFILE = $realProfile
  $out -join "`n"
}

function Add-File([string]$Path, [string]$Text) {
  New-Item -ItemType Directory -Force -Path (Split-Path $Path -Parent) | Out-Null
  [IO.File]::WriteAllText($Path, $Text)
}

function Test-Case([string]$Name, [string]$Cursor) {
  $old = Join-Path $Work "$Name/old user"
  $new = Join-Path $Work "$Name/new"
  $store = Join-Path $Work "$Name/My Drive"
  New-Item -ItemType Directory -Force -Path $old, $new, $store | Out-Null
  Add-File "$old/.cursor/projects/p/a.jsonl" '{"role":"user","text":"hello"}'
  Add-File "$old/.claude/CLAUDE.md" 'memory'
  Add-File "$old/.claude/backups/old.json" 'secret'
  Add-File "$old/.claude.json" 'secret'
  Add-File "$old/.ssh/id_test" 'secret'
  Add-File "$old/$Cursor/User/settings.json" 'settings'
  $project = Join-Path $new 'app'
  New-Item -ItemType Directory -Force -Path $project | Out-Null
  $db = "$Cursor/User/globalStorage/state.vscdb"
  & $Python "$Src/tests/cursor_db.py" make "$old/$db" (Join-Path $old 'app')
  Assert ($LASTEXITCODE -eq 0) "$Name make database"

  $out = Invoke-As $old "$Src/install.ps1" -Set @{ AI_BRAIN_DIR = $store }
  Assert ($Code -eq 0) "$Name install: $out"
  $conf = Join-Path $old '.config/ai-brain-backup'
  [IO.File]::AppendAllText("$conf/paths.txt", "`n`$HOME/$Cursor/User/settings.json`n`$HOME/$db`n")
  $out = Invoke-As $old "$Src/install.ps1"
  Assert ($Code -eq 0 -and [IO.File]::ReadAllText("$conf/paths.txt").Contains("`$HOME/$Cursor/User")) "$Name re-install: $out"

  $cli = Join-Path $old '.local/bin/ai-brain-backup.ps1'
  $out = Invoke-As $old $cli
  Assert ($Code -eq 0) "$Name backup: $out"
  $manifest = [IO.File]::ReadAllText("$conf/manifest.json") | ConvertFrom-Json
  Assert (($manifest.tools -join ',') -eq 'cursor,claude-code') "$Name manifest: $($manifest.tools)"
  foreach ($check in @(@('status', 'Last backup: 0h'), @('list', 'ai-brain'), @('verify', 'VERIFY OK'), @('doctor', 'DOCTOR OK'))) {
    $out = Invoke-As $old $cli @($check[0])
    Assert ($Code -eq 0 -and $out.Contains($check[1])) "$Name $($check[0]): $out"
  }
  $out = Invoke-As $old "$Src/restore.ps1"
  Assert ($Code -eq 0 -and $out.Contains('TEST RESTORE OK') -and $out.Contains('Cursor chats: 1')) "$Name test restore: $out"

  $out = Invoke-As $new "$Src/install.ps1" -Set @{ AI_BRAIN_DIR = $store; AI_BRAIN_PASSWORD = 'wrong' }
  Assert ($Code -ne 0) "$Name wrong password accepted"
  $password = [IO.File]::ReadAllText("$conf/restic-passfile").Trim()
  $out = Invoke-As $new "$Src/install.ps1" -Set @{ AI_BRAIN_DIR = $store; AI_BRAIN_PASSWORD = $password }
  Assert ($Code -eq 0) "$Name connect: $out"
  $out = Invoke-As $new "$Src/restore.ps1" @('-DryRun')
  Assert ($out.Contains('0 file(s) would be overwritten, 7 new')) "$Name dry run before: $out"
  $out = Invoke-As $new "$Src/restore.ps1" @('-Live') -InputText 'RESTORE'
  Assert ($Code -eq 0 -and $out.Contains('LIVE RESTORE OK')) "$Name live restore: $out"
  foreach ($file in '.cursor/projects/p/a.jsonl', '.claude/CLAUDE.md', '.ssh/id_test') {
    Assert ([IO.File]::ReadAllText("$old/$file") -eq [IO.File]::ReadAllText("$new/$file")) "$Name $file"
  }
  Assert ([IO.File]::ReadAllText("$new/AppData/Roaming/Cursor/User/settings.json") -eq 'settings') "$Name cursor settings"
  $out = & $Python "$Src/tests/cursor_db.py" linked "$new/AppData/Roaming/Cursor/User/globalStorage/state.vscdb" $project 2>&1 | Out-String
  Assert ($LASTEXITCODE -eq 0) "$Name chats not reconnected: $out"
  Assert (-not (Test-Path "$conf/cursor-state.vscdb*")) "$Name temporary copy left behind"
  if ($Cursor -ne 'AppData/Roaming/Cursor') { Assert (-not (Test-Path "$new/$Cursor")) "$Name stray $Cursor" }
  $out = Invoke-As $new "$Src/restore.ps1" @('-DryRun')
  Assert ($out.Contains('7 file(s) would be overwritten, 0 new')) "$Name dry run after: $out"

  # verify must notice a broken transcript
  Add-File "$old/.cursor/projects/p/bad.jsonl" '{"broken'
  $out = Invoke-As $old $cli
  $out = Invoke-As $old $cli @('verify')
  Assert ($Code -ne 0 -and $out.Contains('WARN: invalid JSONL')) "$Name verify missed a broken transcript: $out"

  # Secrets opt-out
  $out = Invoke-As $old "$Src/install.ps1" -Set @{ AI_BRAIN_SKIP_SECRETS = 'maybe' }
  Assert ($Code -ne 0) "$Name bad AI_BRAIN_SKIP_SECRETS accepted"
  $out = Invoke-As $old "$Src/install.ps1" -Set @{ AI_BRAIN_SKIP_SECRETS = '1' }
  $out = Invoke-As $old "$Src/install.ps1"
  $out = Invoke-As $old $cli
  Assert ($Code -eq 0) "$Name backup without secrets: $out"
  $env:RESTIC_PASSWORD_FILE = "$conf/restic-passfile"
  $files = @(& restic -r "$store/ai-brain-backup" ls latest)
  $env:RESTIC_PASSWORD_FILE = $null
  Assert ($files -match '/\.claude/CLAUDE\.md$') "$Name dropped a normal file"
  $leaked = $files -match 'id_test$|/\.claude\.json$|/\.claude/backups|restic-passfile$|restic\.env$'
  Assert (-not $leaked) "$Name secrets in snapshot: $leaked"
  Write-Host "PASS: $Name"
}

try {
  Test-Case 'same-os' 'AppData/Roaming/Cursor'
  Test-Case 'from-macos' 'Library/Application Support/Cursor'

  $folder = Join-Path $Work 'knowledge'
  Add-File "$folder/.claude/CLAUDE.md" "# Existing`n"
  foreach ($run in 1, 2) {
    $out = Invoke-As $folder "$Src/install.ps1" -Set @{ AI_BRAIN_SETUP_KNOWLEDGE = '1' }
    Assert ($Code -eq 0) "knowledge install ${run}: $out"
  }
  $text = [IO.File]::ReadAllText("$folder/.claude/CLAUDE.md")
  Assert ($text.StartsWith('# Existing') -and [regex]::Matches($text, '## AI Knowledge').Count -eq 1) 'knowledge CLAUDE.md'
  Assert (Test-Path "$folder/.cursor/rules/ai-knowledge.mdc") 'knowledge rule'
  Write-Host 'PASS: knowledge-ruleset'
  Write-Host "ALL PASS (PowerShell $($PSVersionTable.PSVersion))"
} finally {
  if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force }
}
