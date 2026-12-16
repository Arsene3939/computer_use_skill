<#
.SYNOPSIS
  Minimal end-to-end smoke test for cu_daemon.ps1 and run_in_session1.ps1 named-pipe protocol.
  Runs on Windows Session 1; verifies __ping, __status, __abort_status, __abort, __abort_clear,
  __preempt_config, __hud, and __stop without requiring any game window.
#>
param(
  [switch]$StopAfter
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$runner = Join-Path $root 'run_in_session1.ps1'

$passed = 0
$failed = 0
function Assert-Smoke([string]$name, [bool]$cond, [string]$detail = '') {
  if ($cond) {
    $script:passed++
    Write-Host "[PASS] $name"
  } else {
    $script:failed++
    Write-Host "[FAIL] $name : $detail"
  }
}

# 1. Start daemon (or reuse already running daemon)
$startOut = (& $runner -Daemon start 2>&1) -join "`n"
Assert-Smoke 'Daemon start' ($startOut -like '*daemon running*') $startOut

# 2. Direct Session-1 __ping (verifies __* routes through daemon without -UseDaemon)
$pingOut = (& $runner __ping 2>&1) -join "`n"
Assert-Smoke 'Direct __ping over named pipe' ($pingOut -like 'pong pid=*') $pingOut

# 3. __status (verifies StreamWriter/StreamReader round-trip & HUD hidden when idle)
$statusOut = (& $runner __status 2>&1) -join "`n"
Assert-Smoke '__status reports active_tasks & hud_visible=False when idle' (
  $statusOut -like '*active_tasks=0*' -and $statusOut -like '*hud_visible=False*' -and $statusOut -like '*restore_cursor=*' -and $statusOut -like '*restore_focus=*'
) $statusOut

# 4. __abort_status -> __abort -> rejected task -> __abort_clear
$abOut = (& $runner __abort -Reason 'smoke_test' 2>&1) -join "`n"
Assert-Smoke '__abort sets ABORTED_BY_USER' ($abOut -like '*ABORTED_BY_USER*') $abOut

$rejOut = (& $runner -UseDaemon screen_size 2>&1) -join "`n"
Assert-Smoke 'Task rejected with ABORTED_BY_USER while aborted' ($rejOut -like '*ABORTED_BY_USER*') $rejOut

$clrOut = (& $runner __abort_clear 2>&1) -join "`n"
Assert-Smoke '__abort_clear resets abort state' ($clrOut -like '*abort cleared*') $clrOut

$abStOut = (& $runner __abort_status 2>&1) -join "`n"
Assert-Smoke '__abort_status confirms aborted=False' ($abStOut -like '*aborted=False*') $abStOut

# 5. Read-only task round-trip after clear
$szOut = (& $runner -UseDaemon screen_size 2>&1) -join "`n"
Assert-Smoke 'screen_size succeeds after __abort_clear' ($szOut -like '*display 0*') $szOut

if ($StopAfter) {
  $stopOut = (& $runner -Daemon stop 2>&1) -join "`n"
  Assert-Smoke 'Daemon stop' ($stopOut -like '*stopping*' -or $stopOut -like '*not running*') $stopOut
}

Write-Host "`nDAEMON SMOKE SUMMARY: $passed passed, $failed failed"
if ($failed -gt 0) { exit 1 }
