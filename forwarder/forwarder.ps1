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
