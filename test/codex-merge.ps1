# Checks the Codex installer and uninstaller against temporary folders (no administrator
# rights needed; C:\ProgramData is not touched): merge, backup, second run, refused
# merges and a byte-for-byte restore. The live check is skipped here (-NoCanary);
# test\blocked-action.ps1 covers the forwarder.
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\test\codex-merge.ps1
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$T = Join-Path ([IO.Path]::GetTempPath()) ("sgr-codex-" + [Guid]::NewGuid().ToString('N'))
$CodexDir = Join-Path $T 'codex'
$InstallDir = Join-Path $T 'sgr'
$Req = Join-Path $CodexDir 'requirements.toml'
$Out = Join-Path $T 'out.txt'
[void](New-Item -ItemType Directory -Force -Path $CodexDir)
$ps = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }

function Pass([string]$m) { Write-Host "PASS  $m" }
function Die([string]$m) { Write-Host "FAIL  $m"; if (Test-Path $Out) { Get-Content $Out | Write-Host }; Remove-Item -Recurse -Force $T; exit 1 }
function Sha([string]$p) { (Get-FileHash -Algorithm SHA256 -LiteralPath $p).Hash }
function Run([string]$name, [string[]]$argv) {
  $ErrorActionPreference = 'Continue'
  & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $Root $name) @argv *> $Out
  return $LASTEXITCODE
}
function Install { Run 'install-secguardrail-codex.ps1' @('-CodexDir', $CodexDir, '-InstallDir', $InstallDir, '-Device', 'test-device', '-NoLock', '-NoCanary') }
function Uninstall { Run 'uninstall-secguardrail-codex.ps1' @('-CodexDir', $CodexDir, '-InstallDir', $InstallDir) }
function Has([string]$text) { return ((Get-Content -Raw $Out) -replace '\s+', ' ').Contains($text) }
function Write-Raw([string]$p, [string]$s) { [IO.File]::WriteAllBytes($p, [Text.Encoding]::UTF8.GetBytes($s)) }

try {
  # 1. A company requirements.toml with a BOM, CRLF and its own [features] table
  $seed = "# Company Codex policy`r`nallowed_approval_policies = [`"untrusted`", `"on-request`"]`r`n`r`n[features]`r`nweb_search = false`r`n"
  [IO.File]::WriteAllBytes($Req, [byte[]](@(0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes($seed)))
  $orig = Sha $Req

  if ((Install) -ne 0) { Die 'install on an existing requirements.toml' }
  $text = [IO.File]::ReadAllText($Req)
  if (-not $text.Contains('# >>> SecGuardRail') -or -not $text.Contains('# <<< SecGuardRail <<<')) { Die 'SecGuardRail block missing' }
  if (-not $text.Contains("[features]`r`nhooks = true # added by SecGuardRail`r`nweb_search = false")) { Die 'hooks = true was not added under the company [features] table' }
  if (([regex]::Matches($text, '(?m)^\[features\]')).Count -ne 1) { Die 'a second [features] table was written' }
  if (-not $text.Contains('allowed_approval_policies = ["untrusted", "on-request"]')) { Die 'company settings were not kept' }
  if (-not $text.Contains("[[hooks.PreToolUse]]`r`nmatcher = `"^(Bash|apply_patch|Edit|Write|mcp__.*)$`"")) { Die 'PreToolUse matcher missing (or line endings not kept)' }
  $bak = Join-Path $InstallDir 'backup\requirements.toml.orig'
  if (-not (Test-Path $bak) -or (Sha $bak) -ne $orig) { Die 'backup missing or different from the original' }
  if (-not (Test-Path (Join-Path $InstallDir 'forwarder.ps1')) -or -not (Test-Path (Join-Path $InstallDir 'failmode.json'))) { Die 'forwarder files missing' }
  if (-not ([IO.File]::ReadAllText((Join-Path $InstallDir 'forwarder.ps1'))).Contains("`$Device = 'test-device'")) { Die 'device name not written into the forwarder' }
  Pass 'install merges into requirements.toml, keeps the company file and writes a byte-identical backup'

  $after = Sha $Req
  if ((Install) -ne 0) { Die 'second install' }
  if ((Sha $Req) -ne $after -or (Sha $bak) -ne $orig) { Die 'second install changed something' }
  Pass 'running install again changes nothing'

  if ((Uninstall) -ne 0) { Die 'uninstall' }
  if ((Sha $Req) -ne $orig) { Die 'uninstall did not restore the original bytes' }
  if (Test-Path $InstallDir) { Die 'install folder left behind' }
  Pass 'uninstall restores requirements.toml byte for byte (BOM and CRLF included)'

  Write-Raw $Req "[hooks]`nmanaged_dir = '/opt/hooks'`n"
  $bad = Sha $Req
  if ((Install) -eq 0) { Die 'existing [hooks] was accepted' }
  if (-not (Has 'already declares hooks')) { Die 'no clear message for existing hooks' }
  if ((Sha $Req) -ne $bad -or (Test-Path $InstallDir)) { Die 'existing-hooks case changed something' }
  Pass 'refuses a requirements.toml that already declares hooks, changes nothing'

  Write-Raw $Req "[features]`nhooks = false`n"
  $bad = Sha $Req
  if ((Install) -eq 0) { Die 'hooks = false was accepted' }
  # The installer reports this as "already declares hooks" (its check for any hooks key runs before the hooks = false check)
  if (-not ((Has 'turns hooks off') -or (Has 'already declares hooks'))) { Die 'no clear message for hooks = false' }
  if ((Sha $Req) -ne $bad -or (Test-Path $InstallDir)) { Die 'hooks = false case changed something' }
  Pass 'refuses [features] hooks = false, changes nothing'

  Remove-Item $Req
  if ((Install) -ne 0) { Die 'install with no requirements.toml' }
  if (-not ([IO.File]::ReadAllText($Req)).Contains("[features]`nhooks = true")) { Die 'new file without [features] hooks = true' }
  if ((Uninstall) -ne 0) { Die 'uninstall of a new file' }
  if (Test-Path $Req) { Die 'requirements.toml the installer created was not removed' }
  Pass 'a requirements.toml the installer created is removed again'
  Write-Host 'All Codex installer checks passed.'
} finally {
  if (Test-Path $T) { Remove-Item -Recurse -Force $T }
}
exit 0
