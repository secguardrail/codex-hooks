# Runs forwarder\forwarder.ps1 the way Codex runs it for a shell command that reads .env,
# and checks that SecGuardRail denies it (the default "Block .env file access" policy).
#   $env:SECGUARDRAIL_CODEX_KEY = "<deployment key or Codex agent key>"
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\test\blocked-action.ps1
# The test copy of the forwarder reads the key from the environment, so the key is
# not written to disk.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
if (-not $env:SECGUARDRAIL_CODEX_KEY) { [Console]::Error.WriteLine('Set SECGUARDRAIL_CODEX_KEY to your deployment key or Codex agent key.'); exit 2 }
$T = Join-Path ([IO.Path]::GetTempPath()) ("sgr-codex-" + [Guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Force -Path $T)
$ps = if ($PSVersionTable.PSEdition -eq 'Core') { 'pwsh' } else { 'powershell.exe' }
try {
  $src = [IO.File]::ReadAllText((Join-Path $Root 'forwarder\forwarder.ps1'))
  if (-not $src.Contains("`$Key = 'YOUR_DEPLOYMENT_KEY'")) { throw 'forwarder key placeholder not found' }
  $fwd = Join-Path $T 'forwarder.ps1'
  [IO.File]::WriteAllText($fwd, $src.Replace("`$Key = 'YOUR_DEPLOYMENT_KEY'", '$Key = $env:SECGUARDRAIL_CODEX_KEY').Replace("`$Device = '__SECGUARDRAIL_DEVICE__'", "`$Device = 'secguardrail-test'"))
  Copy-Item (Join-Path $Root 'forwarder\failmode.example.json') (Join-Path $T 'failmode.json')
  $payload = '{"session_id":"secguardrail-test","cwd":"C:\\secguardrail-test","hook_event_name":"PreToolUse","model":"test","turn_id":"test","tool_name":"Bash","tool_use_id":"secguardrail-test","tool_input":{"command":"cat .env"}}'
  $errFile = Join-Path $T 'stderr.txt'
  $ErrorActionPreference = 'Continue'
  $out = $payload | & $ps -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $fwd 2> $errFile
  $code = $LASTEXITCODE
  $ErrorActionPreference = 'Stop'
  $text = ($out | Out-String).Trim()
  $err = if (Test-Path $errFile) { (Get-Content -Raw $errFile) } else { '' }
  if ($code -ne 0) { Write-Host "FAIL  the forwarder exited $code (it must always exit 0)"; exit 1 }
  try { $reply = $text | ConvertFrom-Json } catch { $reply = $null }
  $h = if ($reply) { $reply.hookSpecificOutput } else { $null }
  if ($h -and $h.permissionDecision -eq 'deny') {
    if ($h.permissionDecisionReason -match 'could not check') { Write-Host "FAIL  denied by the fail mode, not by a policy: $($h.permissionDecisionReason)"; exit 1 }
    Write-Host "PASS  cat .env was denied: $($h.permissionDecisionReason)"
    exit 0
  }
  if ($err -match 'Codex connector disabled') { Write-Host 'SKIP  the Codex connector (beta) is not enabled for this workspace, so SecGuardRail allowed the action. Email info@secguardrail.com to enable it.'; exit 3 }
  Write-Host "FAIL  expected a deny, got: '$text'"
  exit 1
} finally {
  Remove-Item -Recurse -Force $T -ErrorAction SilentlyContinue
}
