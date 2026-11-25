# Removes SecGuardRail for Codex CLI from this Windows device and puts the
# company's requirements.toml back exactly as it was (checked by hash).
# Run in an elevated PowerShell. The device's agent stays in SecGuardRail; revoke it under Agents.
param(
  [string]$CodexDir = "$env:ProgramData\OpenAI\Codex",
  [string]$InstallDir = "$env:ProgramData\SecGuardRail\codex"
)
$ErrorActionPreference = 'Stop'
function Fail([string]$Message) { [Console]::Error.WriteLine("SecGuardRail: $Message"); exit 1 }

$utf8 = New-Object System.Text.UTF8Encoding $false
$BlockStart = '# >>> SecGuardRail (written by the SecGuardRail installer; do not edit) >>>'
$BlockEnd = '# <<< SecGuardRail <<<'
$FeatureLine = 'hooks = true # added by SecGuardRail'

function Read-Toml([string]$Path) {
  $bytes = [IO.File]::ReadAllBytes($Path)
  $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
  $text = if ($bom) { $utf8.GetString($bytes, 3, $bytes.Length - 3) } else { $utf8.GetString($bytes) }
  return @{ Text = $text; Bom = $bom }
}
function Write-Toml([string]$Path, [string]$Text, [bool]$Bom) {
  $body = $utf8.GetBytes($Text)
  $bytes = if ($Bom) { [byte[]]((0xEF, 0xBB, 0xBF) + $body) } else { $body }
  $tmp = "$Path.secguardrail-tmp"
  [IO.File]::WriteAllBytes($tmp, $bytes)
  Move-Item -Force -LiteralPath $tmp -Destination $Path
}
# The company's file without anything we added
function Remove-Ours([string]$Text) {
  $t = [regex]::Replace($Text, '\r?\n' + [regex]::Escape($BlockStart) + '[\s\S]*?' + [regex]::Escape($BlockEnd) + '\r?\n', '')
  $t = [regex]::Replace($t, '(?m)^' + [regex]::Escape($FeatureLine) + '\r?\n', '')
  return $t
}
function Get-Sha256([byte[]]$Bytes) {
  $sha = [Security.Cryptography.SHA256]::Create()
  return ([BitConverter]::ToString($sha.ComputeHash($Bytes)) -replace '-', '').ToLowerInvariant()
}

$Req = Join-Path $CodexDir 'requirements.toml'
$backup = Join-Path $InstallDir 'backup'
if (Test-Path -LiteralPath $Req) {
  $read = Read-Toml $Req
  $restored = Remove-Ours $read.Text
  if (Test-Path -LiteralPath (Join-Path $backup 'absent')) {
    if ($restored.Trim()) { Write-Toml $Req $restored $read.Bom; Write-Warning "$Req had other settings added after SecGuardRail was installed; they were kept." }
    else { Remove-Item -Force -LiteralPath $Req }
  } else {
    $bytes = $utf8.GetBytes($restored)
    if ($read.Bom) { $bytes = [byte[]]((0xEF, 0xBB, 0xBF) + $bytes) }
    $shaFile = Join-Path $backup 'requirements.toml.sha256'
    if ((Test-Path -LiteralPath $shaFile) -and (Get-Sha256 $bytes) -ne ([IO.File]::ReadAllText($shaFile)).Trim()) {
      Write-Warning "$Req was changed after SecGuardRail was installed; those changes were kept and just the SecGuardRail lines removed. The original is in $backup until this script finishes."
    }
    [IO.File]::WriteAllBytes("$Req.secguardrail-tmp", $bytes)
    Move-Item -Force -LiteralPath "$Req.secguardrail-tmp" -Destination $Req
  }
}
Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $InstallDir
Write-Host 'SecGuardRail removed from Codex CLI on this device. Restart Codex.'
exit 0
