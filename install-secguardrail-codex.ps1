# SecGuardRail for Codex CLI (beta), machine-wide install for Windows.
# Run once per device in an elevated PowerShell (Run as administrator):
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install-secguardrail-codex.ps1
# This file holds a deployment key. It can register this device and send
# hook events, nothing else. Delete the file after installing.
#
# What it does:
#   1. Writes the forwarder and the fail-mode file to C:\ProgramData\SecGuardRail\codex
#      (Administrators and SYSTEM may change them; users may read them).
#   2. Adds the SecGuardRail hooks to C:\ProgramData\OpenAI\Codex\requirements.toml.
#      An existing file is kept: its lines stay byte for byte, ours go between
#      two marker comments, and a copy is saved before writing. If they can't be added
#      safely, nothing is changed and the script stops.
#   3. Sends a test action through the forwarder and checks SecGuardRail
#      denied and recorded it. If not, everything is put back and it stops.
param(
  [string]$CodexDir = "$env:ProgramData\OpenAI\Codex",
  [string]$InstallDir = "$env:ProgramData\SecGuardRail\codex",
  [string]$Device = $env:COMPUTERNAME,
  # For tests: skip the administrator check and the permission lock-down
  [switch]$NoLock,
  # For tests: skip the live check
  [switch]$NoCanary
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

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $NoLock -and -not $admin) { Fail 'Run this from an elevated PowerShell (Run as administrator). Nothing was changed.' }

# Codex runs the hook command through PowerShell: no spaces, quotes or 8.3 short names in the path
if ($InstallDir -match "[\s'`"~]") { Fail "The install folder '$InstallDir' has a space, quote or short (8.3) name. Use a plain path under C:\ProgramData. Nothing was changed." }

$Device = (($Device -replace '[^A-Za-z0-9._-]+', '-').Trim('-'))
if ($Device.Length -gt 64) { $Device = $Device.Substring(0, 64) }
if (-not $Device) { $Device = 'windows-device' }

# ── Plan the requirements.toml change before touching anything ──────────────
$Req = Join-Path $CodexDir 'requirements.toml'
$existed = Test-Path -LiteralPath $Req
$bom = $false
$original = ''
if ($existed) {
  $read = Read-Toml $Req
  $bom = $read.Bom
  $original = Remove-Ours $read.Text
}
$nl = if ($original -match "\r\n") { "`r`n" } else { "`n" }
# Lines outside comments, for the checks
$code = ($original -split "\r?\n" | ForEach-Object { ($_ -replace '#.*$', '').Trim() }) -join "`n"
if ($code -match '(?m)^\[\[?\s*hooks[\s.\]]' -or $code -match '(?m)^hooks\s*[.=]') {
  Fail "$Req already declares hooks. Add the SecGuardRail hooks to it by hand (see the docs), then run this again with the hooks in place. Nothing was changed."
}
if ($code -match '(?m)^features\s*[.=]') { Fail "$Req sets features inline. Move them to a [features] table, then run this again. Nothing was changed." }
$hasFeatures = $code -match '(?m)^\[features\]$'
if ($hasFeatures) {
  $section = [regex]::Match($code, '(?ms)^\[features\]$(.*?)(?=^\[|\z)').Groups[1].Value
  if ($section -match '(?m)^(codex_)?hooks\s*=\s*false') { Fail "$Req turns hooks off ([features] hooks = false). SecGuardRail can't work with that setting. Nothing was changed." }
}
$merged = $original
if ($hasFeatures -and -not ($code -match '(?ms)^\[features\]$[^\[]*^hooks\s*=\s*true')) {
  # Our one line goes right under the company's [features] header
  $m = [regex]::Match($merged, '(?m)^[ \t]*\[features\][ \t]*(#[^\r\n]*)?\r?\n')
  if (-not $m.Success) { Fail "Could not find the end of the [features] line in $Req. Nothing was changed." }
  $merged = $merged.Insert($m.Index + $m.Length, $FeatureLine + $nl)
}
$blockNoFeatures = @'
# >>> SecGuardRail (written by the SecGuardRail installer; do not edit) >>>
[hooks]
windows_managed_dir = 'C:\ProgramData\SecGuardRail\codex'

[[hooks.PreToolUse]]
matcher = "^(Bash|apply_patch|Edit|Write|mcp__.*)$"

[[hooks.PreToolUse.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.PostToolUse]]
matcher = "^(Bash|apply_patch|Edit|Write|mcp__.*)$"

[[hooks.PostToolUse.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.UserPromptSubmit]]

[[hooks.UserPromptSubmit.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.SessionStart]]

[[hooks.SessionStart.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.Stop]]

[[hooks.Stop.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

# <<< SecGuardRail <<<
'@
$blockWithFeatures = @'
# >>> SecGuardRail (written by the SecGuardRail installer; do not edit) >>>
[features]
hooks = true

[hooks]
windows_managed_dir = 'C:\ProgramData\SecGuardRail\codex'

[[hooks.PreToolUse]]
matcher = "^(Bash|apply_patch|Edit|Write|mcp__.*)$"

[[hooks.PreToolUse.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.PostToolUse]]
matcher = "^(Bash|apply_patch|Edit|Write|mcp__.*)$"

[[hooks.PostToolUse.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.UserPromptSubmit]]

[[hooks.UserPromptSubmit.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.SessionStart]]

[[hooks.SessionStart.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

[[hooks.Stop]]

[[hooks.Stop.hooks]]
type = "command"
command = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
command_windows = 'powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File C:\ProgramData\SecGuardRail\codex\forwarder.ps1'
timeout = 15
statusMessage = "SecGuardRail check"

# <<< SecGuardRail <<<
'@
$block = if ($hasFeatures) { $blockNoFeatures } else { $blockWithFeatures }
$block = $block.Replace('C:\ProgramData\SecGuardRail\codex', $InstallDir) -replace "\r?\n", $nl
$merged = $merged + $nl + $block + $nl

# ── 1. The forwarder and the fail-mode file ───────────────────────────────────
function Lock-Path([string]$Path) {
  if ($NoLock) { return }
  & icacls $Path /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Could not restrict permissions on $Path" }
}
$forwarder = @'
# SecGuardRail forwarder for Codex CLI (written by the installer; do not edit).
# Sends each hook event to SecGuardRail and prints its decision. Never exits
# non-zero: any failure answers by the workspace fail mode.
$ErrorActionPreference = 'Stop'
$HardDeny = '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"SecGuardRail could not check this action, so it was blocked."}}'
trap { [Console]::Out.Write($HardDeny); exit 0 }
$Url = 'https://secguardrail.com/api/hooks/codex'
$Key = 'YOUR_DEPLOYMENT_KEY'
$Device = '__SECGUARDRAIL_DEVICE__'
$DeadlineMs = 5000
$MaxBytes = 3145728
$Debug = $false
$Here = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:HookEvent = ''
$script:Class = 'shell'

function Log([string]$m) { if ($Debug) { [Console]::Error.WriteLine("[secguardrail] $m") } }

# Plain ASCII leaves the script, so the console code page can't corrupt it
function Write-Reply([string]$json) {
  $ascii = [regex]::Replace($json, '[^\x00-\x7F]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
  [Console]::Out.Write($ascii)
  exit 0
}

function Write-Deny([string]$reason) {
  Write-Reply (@{ hookSpecificOutput = @{ hookEventName = 'PreToolUse'; permissionDecision = 'deny'; permissionDecisionReason = $reason } } | ConvertTo-Json -Compress -Depth 5)
}

# Closed unless the install file says open and the user's refreshed copy does not say closed.
# A missing, unreadable or unparseable install file means closed.
function Get-FailMode([string]$cls) {
  try {
    $installed = [IO.File]::ReadAllText((Join-Path $Here 'failmode.json')) | ConvertFrom-Json
    if ([string]$installed.$cls -ne 'fail_open') { return 'fail_closed' }
  } catch { return 'fail_closed' }
  try {
    $cache = Join-Path $env:LOCALAPPDATA 'SecGuardRail\codex-failmode.json'
    if (Test-Path -LiteralPath $cache) {
      if ([string]([IO.File]::ReadAllText($cache) | ConvertFrom-Json).$cls -eq 'fail_closed') { return 'fail_closed' }
    }
  } catch { }
  return 'fail_open'
}

function Send-Fallback([string]$why) {
  Log "fallback: $why"
  if ($script:HookEvent -eq 'PreToolUse' -or $script:HookEvent -eq '') {
    if ((Get-FailMode $script:Class) -eq 'fail_open') {
      [Console]::Error.WriteLine("SecGuardRail: $why; allowed because this workspace fails open for $($script:Class)")
      exit 0
    }
    Write-Deny "SecGuardRail could not check this action ($why), and your organization blocks it until SecGuardRail answers. Try again in a moment."
  }
  # Prompts and lifecycle events never block on an outage
  exit 0
}

function Save-FailMode($mode) {
  try {
    $dir = Join-Path $env:LOCALAPPDATA 'SecGuardRail'
    [void](New-Item -ItemType Directory -Force -Path $dir)
    [IO.File]::WriteAllText((Join-Path $dir 'codex-failmode.json'), ($mode | ConvertTo-Json -Compress))
  } catch { Log 'could not save the fail mode' }
}

try {
  $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))
  $body = $reader.ReadToEnd()
  # Read without parsing: a quote inside a JSON string is always escaped
  if ($body -match '"hook_event_name"\s*:\s*"([^"\\]+)"') { $script:HookEvent = $Matches[1] }
  $tool = ''
  if ($body -match '"tool_name"\s*:\s*"([^"\\]+)"') { $tool = $Matches[1] }
  $script:Class = if ($tool -match '^(apply_patch|Edit|Write)$') { 'file_write' } elseif ($tool -like 'mcp__*') { 'mcp' } else { 'shell' }
  Log "event=$($script:HookEvent) tool=$tool class=$($script:Class)"

  $bytes = [Text.Encoding]::UTF8.GetBytes($body)
  if ($bytes.Length -gt $MaxBytes) {
    if ($script:HookEvent -eq 'PreToolUse') { Write-Deny "This action is too large for SecGuardRail to check ($($bytes.Length) bytes), so it was blocked. Split it into smaller steps." }
    exit 0
  }

  Add-Type -AssemblyName System.Net.Http
  [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  $client = New-Object Net.Http.HttpClient
  $client.Timeout = [TimeSpan]::FromMilliseconds($DeadlineMs + 2000)
  $content = New-Object Net.Http.ByteArrayContent(,$bytes)
  $content.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/json')
  $request = New-Object Net.Http.HttpRequestMessage([Net.Http.HttpMethod]::Post, $Url)
  $request.Content = $content
  [void]$request.Headers.TryAddWithoutValidation('Authorization', "Bearer $Key")
  [void]$request.Headers.TryAddWithoutValidation('X-SecGuardRail-Device', $Device)
  $clock = [Diagnostics.Stopwatch]::StartNew()
  $send = $client.SendAsync($request)
  try { $sent = $send.Wait($DeadlineMs) } catch { Send-Fallback 'SecGuardRail is unreachable' }
  if (-not $sent) { Send-Fallback "no answer within $($DeadlineMs / 1000) s" }
  $response = $send.Result
  $status = [int]$response.StatusCode
  Log "status=$status after $($clock.ElapsedMilliseconds) ms"
  if ($status -eq 401) { Send-Fallback 'the device key was refused' }
  if ($status -ne 200) { Send-Fallback "SecGuardRail answered HTTP $status" }
  $read = $response.Content.ReadAsStringAsync()
  $left = [int][Math]::Max(1, $DeadlineMs - $clock.ElapsedMilliseconds)
  try { $done = $read.Wait($left) } catch { Send-Fallback 'the answer could not be read' }
  if (-not $done) { Send-Fallback "no answer within $($DeadlineMs / 1000) s" }
  $text = $read.Result
  if (-not $text -or -not $text.Trim()) { Send-Fallback 'empty answer' }
  try { $reply = $text | ConvertFrom-Json } catch { Send-Fallback 'unreadable answer' }
  if ($null -eq $reply -or $reply -isnot [Management.Automation.PSCustomObject] -or $null -eq $reply.PSObject.Properties['codex']) { Send-Fallback 'unreadable answer' }
  if ($reply.fail_mode -is [Management.Automation.PSCustomObject]) { Save-FailMode $reply.fail_mode }
  if ($reply.note) { [Console]::Error.WriteLine("SecGuardRail: $($reply.note)") }

  $codex = $reply.codex
  if ($codex -isnot [Management.Automation.PSCustomObject]) { Send-Fallback 'unreadable answer' }
  # {} means carry on: exit 0 with no output
  if (@($codex.PSObject.Properties).Count -eq 0) { Log 'allow'; exit 0 }
  if ($script:HookEvent -eq 'PreToolUse') {
    $h = $codex.hookSpecificOutput
    $reason = if ($h) { [string]$h.permissionDecisionReason } else { '' }
    # In Codex a JSON deny with a reason is what blocks; anything else is a bad answer
    if (-not $h -or [string]$h.permissionDecision -ne 'deny' -or -not $reason.Trim()) { Send-Fallback 'unreadable answer' }
    Log 'deny'
    Write-Deny $reason
  }
  Write-Reply ($codex | ConvertTo-Json -Compress -Depth 10)
} catch {
  Send-Fallback 'internal error'
}

'@
[void](New-Item -ItemType Directory -Force -Path $InstallDir)
[void](New-Item -ItemType Directory -Force -Path (Join-Path $InstallDir 'backup'))
[IO.File]::WriteAllText((Join-Path $InstallDir 'forwarder.ps1'), $forwarder.Replace('__SECGUARDRAIL_DEVICE__', $Device), $utf8)
[IO.File]::WriteAllText((Join-Path $InstallDir 'failmode.json'), '{"shell":"fail_closed","file_write":"fail_closed","file_read":"fail_open","mcp":"fail_closed"}', $utf8)
Lock-Path $InstallDir

# ── 2. requirements.toml: a copy of the company's file, then the merge ──────
$backup = Join-Path $InstallDir 'backup'
if ($existed) {
  $origBytes = $utf8.GetBytes($original)
  if ($bom) { $origBytes = [byte[]]((0xEF, 0xBB, 0xBF) + $origBytes) }
  [IO.File]::WriteAllBytes((Join-Path $backup 'requirements.toml.orig'), $origBytes)
  [IO.File]::WriteAllText((Join-Path $backup 'requirements.toml.sha256'), (Get-Sha256 $origBytes), $utf8)
  Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $backup 'absent')
} else {
  [IO.File]::WriteAllText((Join-Path $backup 'absent'), 'requirements.toml did not exist before SecGuardRail', $utf8)
}
[void](New-Item -ItemType Directory -Force -Path $CodexDir)
Write-Toml $Req $merged $bom
Lock-Path $CodexDir

function Undo-Install {
  if ($existed) { [IO.File]::WriteAllBytes($Req, [IO.File]::ReadAllBytes((Join-Path $backup 'requirements.toml.orig'))) }
  else { Remove-Item -Force -ErrorAction SilentlyContinue $Req }
  Remove-Item -Recurse -Force -ErrorAction SilentlyContinue $InstallDir
}

# ── 3. Live check: the forwarder, run as Codex runs it, gets a recorded deny ─
if (-not $NoCanary) {
  $nonce = -join ((1..16) | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
  $payload = '{"session_id":"secguardrail-install","cwd":"C:\\","hook_event_name":"PreToolUse","model":"install-check","turn_id":"install","tool_name":"Bash","tool_use_id":"install","tool_input":{"command":"secguardrail-canary ' + $nonce + '"}}'
  $out = $payload | & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $InstallDir 'forwarder.ps1') 2>$null
  $ok = $false
  try {
    $r = ($out | Out-String) | ConvertFrom-Json
    $ok = $r.hookSpecificOutput.permissionDecision -eq 'deny' -and ([string]$r.hookSpecificOutput.permissionDecisionReason) -match "canary $nonce denied and recorded"
  } catch { }
  if (-not $ok) {
    Undo-Install
    Fail "The live check failed: SecGuardRail did not deny and record the test action (got: $out). Check the network, that the Codex connector is enabled for your workspace, and that PowerShell scripts may run. Everything was put back."
  }
  Write-Host 'Live check passed: SecGuardRail denied and recorded the test action.'
}

Write-Host "SecGuardRail for Codex CLI (beta) installed for device $Device."
Write-Host "Check: run codex in any folder, then /hooks: the SecGuardRail hooks are listed as managed."
exit 0
