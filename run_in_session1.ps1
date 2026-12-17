<#
.SYNOPSIS
  Client for cu_daemon.ps1 - run computer_use.ps1 commands on the INTERACTIVE desktop (Session 1),
  also from a non-interactive shell such as SSH (Session 0), with millisecond overhead per command.

.DESCRIPTION
  First call starts the daemon via an elevated, headless (conhost --headless) Task Scheduler task:
  elevated because UIPI drops input from a medium-integrity process when an elevated window is in
  front; headless because a visible console would cover the target app. Later calls talk to the
  multi-connection named pipe \\.\pipe\cu_daemon with queue-aware connect retries and async read
  timeout protection (default 60s, auto-restarting a hung daemon on timeout).

.EXAMPLE
  .\run_in_session1.ps1 click -X 100 -Y 200                 # one command, same args as computer_use.ps1
  .\run_in_session1.ps1 -Batch "click_text -Text '開始'" "wait_stable" "screenshot -Scale 0.5"
  .\run_in_session1.ps1 -AgentId worker1 -TimeoutSec 90 -Batch "snapshot -Display 1" "click -Label 3 -Display 1"
  .\run_in_session1.ps1 -Daemon status|start|stop|restart   # restart after editing cu_native.cs
#>
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$pipeName = 'cu_daemon'
$taskName = 'ClaudeComputerUse_Daemon'
$pidFile = Join-Path $dir 'state\daemon.pid'
$singletonMutex = 'Global\cu_daemon_singleton'

function Test-DaemonAlive {
  $m = $null
  try {
    if ([Threading.Mutex]::TryOpenExisting($singletonMutex, [ref]$m)) {
      if ($null -ne $m) { $m.Dispose() }
      return $true
    }
  } catch [UnauthorizedAccessException] {
    # Mutex exists in another integrity context -> daemon IS running
    return $true
  } catch {}
  return $false
}

function Stop-HungDaemon {
  $pids = New-Object Collections.Generic.List[int]
  if (Test-Path $pidFile) {
    $raw = (Get-Content -Path $pidFile -Raw -ErrorAction SilentlyContinue)
    if ($raw -and $raw.Trim() -match '^\d+$') { $pids.Add([int]$raw.Trim()) }
  }
  try {
    $procs = Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
      Where-Object { $_.CommandLine -like '*cu_daemon.ps1*' }
    foreach ($p in $procs) {
      if (-not $pids.Contains([int]$p.ProcessId)) { $pids.Add([int]$p.ProcessId) }
    }
  } catch {}
  foreach ($procId in $pids) {
    try { Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue } catch {}
  }
  Remove-Item -Path $pidFile -ErrorAction SilentlyContinue
  $waitEnd = (Get-Date).AddSeconds(3)
  while ((Get-Date) -lt $waitEnd -and (Test-DaemonAlive)) { Start-Sleep -Milliseconds 100 }
}

function Send-Request([string[]]$lines, [int]$connectMs = 5000, [int]$timeoutSec = 60) {
  $connectDeadline = (Get-Date).AddMilliseconds($connectMs)
  $c = $null
  while ($true) {
    $remConn = [int][Math]::Max(100, ($connectDeadline - (Get-Date)).TotalMilliseconds)
    $attemptMs = [Math]::Min(500, $remConn)
    $cand = New-Object IO.Pipes.NamedPipeClientStream('.', $pipeName, 'InOut', [IO.Pipes.PipeOptions]::Asynchronous)
    try {
      $cand.Connect($attemptMs)
      $c = $cand
      break
    } catch {
      $cand.Dispose()
      if (-not (Test-DaemonAlive)) { return $null }
      if ((Get-Date) -ge $connectDeadline) {
        throw "DAEMON_BUSY_TIMEOUT: daemon is running but pipe did not accept within ${connectMs}ms"
      }
      Start-Sleep -Milliseconds 100
    }
  }

  $utf8 = New-Object Text.UTF8Encoding($false)
  try {
    $w = New-Object IO.StreamWriter($c, $utf8, 65536, $true); $w.AutoFlush = $true
    $r = New-Object IO.StreamReader($c, $utf8, $false, 65536, $true)
    foreach ($l in $lines) { $w.WriteLine($l) }
    $w.WriteLine('<<END>>')

    $out = New-Object Collections.Generic.List[string]
    $readDeadline = (Get-Date).AddSeconds($timeoutSec)
    while ($true) {
      $remMs = [int]($readDeadline - (Get-Date)).TotalMilliseconds
      if ($remMs -le 0) { throw "DAEMON_READ_TIMEOUT: no response within ${timeoutSec}s" }
      $readTask = $r.ReadLineAsync()
      if (-not $readTask.Wait($remMs)) {
        throw "DAEMON_READ_TIMEOUT: no response within ${timeoutSec}s"
      }
      $l = $readTask.Result
      if ($null -eq $l -or $l -eq '<<END>>') { break }
      if ($l -like '<<HEARTBEAT:*>>') {
        # Daemon is alive (waiting on user preemption or input queue) -> extend read deadline
        $readDeadline = (Get-Date).AddSeconds($timeoutSec)
        continue
      }
      $out.Add($l)
    }
    return , $out
  } finally {
    $c.Dispose()
  }
}

function Start-Daemon {
  $taskArgs = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $dir 'cu_daemon.ps1')
  $existing = $null
  try { $existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue } catch {}
  $needsRegister = $true
  if ($existing -and $existing.Actions -and $existing.Actions.Count -gt 0) {
    $act0 = $existing.Actions[0]
    if ($act0.Execute -ieq 'conhost.exe' -and $act0.Arguments -eq $taskArgs -and $act0.WorkingDirectory -ieq $dir) {
      $needsRegister = $false
    }
  }
  if ($needsRegister) {
    $user = (Get-CimInstance Win32_ComputerSystem -Property UserName).UserName
    if (-not $user) { throw 'no interactive user logged on - no desktop session to drive' }
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -WorkingDirectory $dir -Argument $taskArgs
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
      -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    try {
      Register-ScheduledTask -TaskName $taskName -Action $action -Settings $settings -User $user -RunLevel Highest `
        -Force -Description 'computer_use daemon on the interactive desktop (Claude Code)' | Out-Null
    } catch {
      if (-not $existing) { throw }
      Write-Warning "Register-ScheduledTask skipped (non-elevated shell); starting existing task '$taskName'."
    }
  }
  Start-ScheduledTask -TaskName $taskName
  $deadline = (Get-Date).AddSeconds(30)
  while ((Get-Date) -lt $deadline) {
    try {
      if (Send-Request @('__ping') 400 5) { return }
    } catch {}
    Start-Sleep -Milliseconds 200
  }
  throw "daemon did not come up - see $(Join-Path $dir 'state\daemon.log')"
}

# quote one argument the way PowerShell will parse it back in the daemon
function ConvertTo-Arg([string]$s) {
  if ($s -match '^-?[A-Za-z_]\w*$' -or $s -match '^-?\d+(\.\d+)?$') { return $s }
  return "'" + ($s -replace "'", "''") + "'"
}

# Parse client-level options while preserving full backward compatibility with positional computer_use args.
$timeoutSec = 60
$cfgLoader = Join-Path $dir 'cu_config.ps1'
if (Test-Path -LiteralPath $cfgLoader) {
  try {
    . $cfgLoader
    $cuCfg = Get-CUConfig $dir
    if ($cuCfg.daemon.read_timeout_sec -and [int]$cuCfg.daemon.read_timeout_sec -ge 5) {
      $timeoutSec = [int]$cuCfg.daemon.read_timeout_sec
    }
  } catch {}
}
$clientAgentId = ''
$clientDisplay = ''
$clientRestoreCursor = $false
$clientRestoreFocus = $false
$clientStrictPreempt = $false
$forceDaemon = $false
$cleanArgs = New-Object Collections.Generic.List[string]
for ($i = 0; $i -lt $args.Count; $i++) {
  $a = "$($args[$i])"
  if ($a -ieq '-TimeoutSec' -and ($i + 1) -lt $args.Count) {
    $timeoutSec = [Math]::Max(5, [int]$args[++$i])
  } elseif ($a -ieq '-WaitSec' -and ($i + 1) -lt $args.Count) {
    # legacy option from the per-call task bridge: use as read timeout if larger than default
    $w = [int]$args[++$i]
    if ($w -gt $timeoutSec) { $timeoutSec = $w }
  } elseif ($a -ieq '-UseDaemon') {
    $forceDaemon = $true
  } elseif ($a -ieq '-RestoreCursor' -and $cleanArgs.Count -eq 0) {
    $clientRestoreCursor = $true
  } elseif ($a -ieq '-RestoreFocus' -and $cleanArgs.Count -eq 0) {
    $clientRestoreFocus = $true
  } elseif ($a -ieq '-StrictPreemptGuard' -and $cleanArgs.Count -eq 0) {
    $clientStrictPreempt = $true
  } elseif ($a -ieq '-AgentId' -and ($i + 1) -lt $args.Count -and $cleanArgs.Count -eq 0) {
    $clientAgentId = "$($args[++$i])"
    $forceDaemon = $true
  } elseif ($a -ieq '-Display' -and ($i + 1) -lt $args.Count -and $cleanArgs.Count -eq 0) {
    $clientDisplay = "$($args[++$i])"
  } else {
    $cleanArgs.Add($a)
  }
}
$args = $cleanArgs.ToArray()

# already on the interactive desktop -> direct call unless -Batch / -Daemon / -UseDaemon / -AgentId / __* control command
if (-not $forceDaemon -and [Diagnostics.Process]::GetCurrentProcess().SessionId -ne 0 -and $args.Count -and $args[0] -notin '-Batch', '-Daemon' -and $args[0] -notlike '__*') {
  # re-assigned $args loses parameter-name binding when splatted -> rebuild named + positional splats
  $named = @{}; $pos = [Collections.Generic.List[object]]::new()
  for ($i = 0; $i -lt $args.Count; $i++) {
    $a = "$($args[$i])"
    if ($a -match '^-([A-Za-z]\w*)(:(.*))?$') {
      # capture before the look-ahead -notmatch below overwrites $Matches
      $pn = $Matches[1]; $hasInline = [bool]$Matches[2]; $inlineVal = $Matches[3]
      if ($hasInline) { $named[$pn] = $inlineVal }
      elseif (($i + 1) -lt $args.Count -and "$($args[$i + 1])" -notmatch '^-[A-Za-z]') { $named[$pn] = $args[++$i] }
      else { $named[$pn] = $true }
    } else { $pos.Add($args[$i]) }
  }
  $posArr = $pos.ToArray()
  & (Join-Path $dir 'computer_use.ps1') @posArr @named
  return
}

if ($args.Count -ge 2 -and $args[0] -eq '-Daemon') {
  switch ($args[1]) {
    'status' {
      if (-not (Test-DaemonAlive)) { 'daemon not running'; break }
      try { $r = Send-Request @('__status') 2000 10; if ($r) { $r } else { 'daemon not running' } }
      catch { "daemon busy or unresponsive: $($_.Exception.Message)" }
    }
    'start' { if (-not (Test-DaemonAlive)) { Start-Daemon }; 'daemon running' }
    'stop' {
      if (-not (Test-DaemonAlive)) { 'daemon not running'; break }
      try { $r = Send-Request @('__stop') 2000 10; if ($r) { $r } else { 'daemon not running' } }
      catch { Stop-HungDaemon; 'daemon force-stopped' }
    }
    'restart' {
      if (Test-DaemonAlive) {
        try { $null = Send-Request @('__stop') 2000 10; Start-Sleep -Milliseconds 500 } catch { Stop-HungDaemon }
        if (Test-DaemonAlive) { Stop-HungDaemon }
      }
      Start-Daemon; 'daemon restarted'
    }
  }
  return
}

$lines = if ($args.Count -and $args[0] -eq '-Batch') { @($args | Select-Object -Skip 1) }
else { , ((@($args) | ForEach-Object { ConvertTo-Arg "$_" }) -join ' ') }

if ($clientAgentId) {
  $quotedAgent = ConvertTo-Arg $clientAgentId
  $lines = @($lines | ForEach-Object {
    if ($_ -match '^__' -or $_ -match '(?i)(?:^|\s)-AgentId\b') { $_ }
    else { "$_ -AgentId $quotedAgent" }
  })
}
if ($clientDisplay) {
  $quotedDisp = ConvertTo-Arg $clientDisplay
  $lines = @($lines | ForEach-Object {
    if ($_ -match '^__' -or $_ -match '(?i)(?:^|\s)-Display\b') { $_ }
    else { "$_ -Display $quotedDisp" }
  })
}
if ($clientRestoreCursor) {
  $lines = @($lines | ForEach-Object {
    if ($_ -match '^__' -or $_ -match '(?i)(?:^|\s)-RestoreCursor\b') { $_ }
    else { "$_ -RestoreCursor" }
  })
}
if ($clientRestoreFocus) {
  $lines = @($lines | ForEach-Object {
    if ($_ -match '^__' -or $_ -match '(?i)(?:^|\s)-RestoreFocus\b') { $_ }
    else { "$_ -RestoreFocus" }
  })
}
if ($clientStrictPreempt) {
  $lines = @($lines | ForEach-Object {
    if ($_ -match '^__' -or $_ -match '(?i)(?:^|\s)-StrictPreemptGuard\b') { $_ }
    else { "$_ -StrictPreemptGuard" }
  })
}

# Auto-extend read timeout for batches containing long -Timeout / -Ms waits (e.g. wait_for -Timeout 540).
$sumWaitSec = 0
foreach ($ln in $lines) {
  foreach ($m in [regex]::Matches($ln, '(?i)(?:^|\s)-Timeout\s+(\d+(?:\.\d+)?)')) {
    $sumWaitSec += [int][Math]::Ceiling([double]$m.Groups[1].Value)
  }
  foreach ($m in [regex]::Matches($ln, '(?i)(?:^|\s)-Ms\s+(\d+)')) {
    $sumWaitSec += [int][Math]::Ceiling(([int]$m.Groups[1].Value) / 1000.0)
  }
}
if ($sumWaitSec -gt 0 -and ($sumWaitSec + 30) -gt $timeoutSec) { $timeoutSec = $sumWaitSec + 30 }

$res = $null
try {
  $res = Send-Request $lines 5000 $timeoutSec
  if ($null -eq $res) {
    Start-Daemon
    $res = Send-Request $lines 5000 $timeoutSec
  }
} catch {
  $msg = $_.Exception.Message
  if ($msg -like 'DAEMON_READ_TIMEOUT*') {
    Write-Warning "$msg -> force-restarting cu_daemon..."
    Stop-HungDaemon
    try { Start-Daemon } catch { Write-Warning "daemon restart failed: $_" }
    Write-Output "ERROR: $msg (daemon force-restarted)"
    exit 1
  }
  Write-Output "ERROR: $msg"
  exit 1
}

$res
if ($res | Where-Object { $_ -like '*ABORTED_BY_USER*' }) { exit 2 }
if ($res | Where-Object { $_ -like 'ERROR: *' }) { exit 1 }
