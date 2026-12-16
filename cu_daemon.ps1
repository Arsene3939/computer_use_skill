<#
  Persistent computer-use server. Runs INSIDE the interactive desktop session (started once by
  run_in_session1.ps1 through an elevated, headless Task Scheduler task) and serves commands over
  the named pipe \\.\pipe\cu_daemon, so each action costs milliseconds instead of a new process.

  Architecture:
  - Multi-connection NamedPipeServerStream (up to 16 concurrent instances) + STA RunspacePool.
  - RW Concurrency: Read-only commands (screenshot, ocr, snapshot, find, pixel, wait_*, windows,
    screen_size, cursor_position) and headless UIA actions execute concurrently without blocking
    the input queue; write/input commands serialize through CU.DaemonScheduler's Input Queue.
  - Atomic Batch Input Lock: Any batch containing write/input commands holds the Input Lock across
    the batch so activate + clipboard + click + type execute atomically.
  - User Preemption (Highest Priority): Physical mouse movement/clicks or keyboard presses detected
    by CU.UserPreempt's low-level hooks immediately pause running input actions and batch schedules,
    holding a 0.5-second (500ms) preempt lock before resuming queued operations.
  - Emergency Abort Hotkey: Pressing the configured abort hotkey (default Ctrl+Alt+Backspace) immediately
    aborts all active and queued operations, releases held keys/buttons, writes state\abort_event.json,
    and returns ABORTED_BY_USER so managing agents halt and notify the user.
  - Non-focus-stealing click-through corner Status HUD (CU.StatusHud), cross-monitor cursor restore,
    multi-agent Screen Leases, Display Fence, TTL Input Leases, log rotation, and hook health checks.

  Protocol (UTF-8 lines): client sends one computer_use.ps1 command line per line (PowerShell
  argument syntax, e.g.  click -X 10 -Y 20  /  click_text -Text '開始遊戲'), then a line <<END>>.
  Server streams "### [i] <cmd> (<ms> ms)" + output per command, then <<END>>.
  Special commands:
    __ping | __stop | __status | __preempt_status | __preempt_config -Ms <n> [-ThresholdPx <n>] [-RestoreCursor true|false [-RestoreFocus true|false]]
    __preempt_rehook | __hud [-On|-Off]
    __abort [-Reason <text>] | __abort_status | __abort_clear | __abort_config -Hotkey <spec>
    __leases | __lease -Agent <id> -Display <disp> [-TtlSec <n>] | __release -Agent <id> [-Display <disp>]
    __lock -Agent <id> [-TtlSec <n>] | __unlock -Agent <id>
  The pipe only accepts the current user. Restart the daemon after editing cu_native.cs.
#>
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$script = Join-Path $dir 'computer_use.ps1'
$pipeName = 'cu_daemon'
$maxWorkers = 16
$stateDir = Join-Path $dir 'state'
$shotsDir = Join-Path $dir 'screenshots'
$logFile = Join-Path $stateDir 'daemon.log'
$pidFile = Join-Path $stateDir 'daemon.pid'
$abortFile = Join-Path $stateDir 'abort_event.json'
New-Item -ItemType Directory -Force $stateDir | Out-Null

$shared = [hashtable]::Synchronized(@{
  Running = $true
  LogLock = (New-Object object)
  LogFile = $logFile
  AbortFile = $abortFile
  DaemonPid = $PID
})

function Write-Log([string]$m) {
  $lock = $shared.LogLock
  [Threading.Monitor]::Enter($lock)
  try {
    Add-Content -Path $shared.LogFile -Value ("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $m) -Encoding UTF8
  } catch {}
  finally { [Threading.Monitor]::Exit($lock) }
}

function Save-AbortEventFile {
  try {
    if ([CU.UserPreempt]::IsAborted) {
      $obj = [pscustomobject]@{
        aborted = $true
        hotkey = [CU.UserPreempt]::AbortHotkeyName
        reason = [CU.UserPreempt]::AbortReason
        timestampUtc = [CU.UserPreempt]::AbortTimestampUtc
        generation = [CU.UserPreempt]::AbortGeneration
      }
      $tmp = "$abortFile.tmp.$PID"
      $obj | ConvertTo-Json -Compress | Set-Content -Path $tmp -Encoding UTF8
      Move-Item -Path $tmp -Destination $abortFile -Force
    } else {
      Remove-Item -Path $abortFile -ErrorAction SilentlyContinue
    }
  } catch {}
}

function Invoke-DaemonMaintenance {
  # 1. Rotate daemon.log if > 10 MB
  try {
    if (Test-Path $logFile) {
      $fi = Get-Item -Path $logFile -ErrorAction SilentlyContinue
      if ($fi -and $fi.Length -gt 10485760) {
        $lock = $shared.LogLock
        [Threading.Monitor]::Enter($lock)
        try {
          $backup = "$logFile.1"
          Move-Item -Path $logFile -Destination $backup -Force -ErrorAction SilentlyContinue
        } finally { [Threading.Monitor]::Exit($lock) }
        Write-Log 'rotated daemon.log (>10 MB)'
      }
    }
  } catch {}

  # 2. Clean screenshots older than 7 days
  try {
    if (Test-Path $shotsDir) {
      $cutoff = (Get-Date).AddDays(-7)
      Get-ChildItem -Path $shotsDir -File -ErrorAction SilentlyContinue |
        Where-Object { ($_.Extension -ieq '.png' -or $_.Extension -ieq '.jpg') -and $_.LastWriteTime -lt $cutoff } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    }
  } catch {}

  # 3. Verify low-level hook health and auto-rehook if Windows silently dropped it
  try {
    if (('CU.UserPreempt' -as [type]) -and [CU.UserPreempt]::Enabled -and -not [CU.UserPreempt]::HookInstalled) {
      Write-Log 'low-level input hook dropped -> restarting hooks'
      [CU.UserPreempt]::RestartHooks()
    }
  } catch {}
}

# single instance
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Global\cu_daemon_singleton', [ref]$created)
if (-not $created) { Write-Log 'another daemon is running - exit'; return }

Set-Content -Path $pidFile -Value "$PID" -Encoding ASCII
Remove-Item -Path $abortFile -ErrorAction SilentlyContinue

Add-Type -AssemblyName System.Core
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
$sec = New-Object IO.Pipes.PipeSecurity
$sec.AddAccessRule((New-Object IO.Pipes.PipeAccessRule($sid, 'FullControl', 'Allow')))

# warm-up: compile/load the native DLL, OCR runtime, and start physical UserPreempt hooks + Status HUD once
try { & $script screen_size *> $null } catch { Write-Log "warm-up failed: $_" }
if ('CU.UserPreempt' -as [type]) { [CU.UserPreempt]::EnsureStarted() }
if (('CU.StatusHud' -as [type]) -and $env:CU_NO_HUD -ne '1') {
  try { [CU.StatusHud]::Start() } catch { Write-Log "status hud start failed: $_" }
}
Invoke-DaemonMaintenance
Write-Log "daemon started pid=$PID session=$([Diagnostics.Process]::GetCurrentProcess().SessionId) maxWorkers=$maxWorkers preempt=$([CU.UserPreempt]::StatusSummary()) hud=$(if ('CU.StatusHud' -as [type]) { [CU.StatusHud]::IsRunning } else { $false })"

$pool = [RunspaceFactory]::CreateRunspacePool(1, $maxWorkers)
$pool.ApartmentState = [Threading.ApartmentState]::STA
$pool.Open()

$workerScript = {
  param($pipe, $scriptPath, $sharedState)
  $ErrorActionPreference = 'Stop'

  function Write-WorkerLog([string]$m) {
    $lk = $sharedState.LogLock
    [Threading.Monitor]::Enter($lk)
    try {
      Add-Content -Path $sharedState.LogFile -Value ("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $m) -Encoding UTF8
    } catch {}
    finally { [Threading.Monitor]::Exit($lk) }
  }

  function Sync-WorkerAbortFile {
    try {
      $af = $sharedState.AbortFile
      if ([CU.UserPreempt]::IsAborted) {
        $obj = [pscustomobject]@{
          aborted = $true
          hotkey = [CU.UserPreempt]::AbortHotkeyName
          reason = [CU.UserPreempt]::AbortReason
          timestampUtc = [CU.UserPreempt]::AbortTimestampUtc
          generation = [CU.UserPreempt]::AbortGeneration
        }
        $tmp = "$af.tmp.$PID.$([Guid]::NewGuid().ToString('N'))"
        $obj | ConvertTo-Json -Compress | Set-Content -Path $tmp -Encoding UTF8
        Move-Item -Path $tmp -Destination $af -Force
      } else {
        Remove-Item -Path $af -ErrorAction SilentlyContinue
      }
    } catch {}
  }

  function Format-AbortError {
    return ("ERROR: ABORTED_BY_USER (hotkey={0}, reason={1}, at={2}). Notify managing agent and wait for user confirmation before calling __abort_clear." -f `
      [CU.UserPreempt]::AbortHotkeyName, [CU.UserPreempt]::AbortReason, [CU.UserPreempt]::AbortTimestampUtc)
  }

  function Get-ArgVal([string]$line, [string]$paramName) {
    $pat = "(?i)(?:^|\s)-$paramName\s+(?:'([^']*)'|`"([^`"]*)`"|(\S+))"
    if ($line -match $pat) {
      if ($Matches[1]) { return $Matches[1] }
      if ($Matches[2]) { return $Matches[2] }
      return $Matches[3]
    }
    return $null
  }

  function Resolve-DisplayKey([string]$dispArg) {
    if (-not $dispArg -or $dispArg -ieq 'primary') { return 'display0' }
    if ($dispArg -ieq 'all') { return 'all' }
    if ($dispArg -ieq 'secondary') {
      try {
        $secDisp = @([CU.Native]::Displays()) | Where-Object { -not $_.Primary } | Select-Object -First 1
        if ($secDisp) { return "display$($secDisp.Index)" }
      } catch {}
      return 'display0'
    }
    if ($dispArg -match '^\d+$') { return "display$dispArg" }
    return $dispArg.ToLower()
  }

  function Is-ControlCommand([string]$trimmed) {
    return ($trimmed -match '^__(ping|stop|status|preempt_status|preempt_config|preempt_rehook|abort|abort_status|abort_clear|abort_config|hud|leases|release|unlock)(\s|$)')
  }

  function Restore-UserContextIfCrossMonitor([IntPtr]$prevFg, [long]$preemptBefore) {
    if ([CU.UserPreempt]::PreemptCount -ne $preemptBefore -or [CU.UserPreempt]::IsPreempted() -or [CU.UserPreempt]::IsAborted) { return }
    $wantCursor = [CU.DaemonScheduler]::RestoreCursorEnabled -and [CU.UserPreempt]::HasPhysicalMouse
    $wantFocus = [CU.DaemonScheduler]::RestoreFocusEnabled -and ($prevFg -ne [IntPtr]::Zero)
    if (-not $wantCursor -and -not $wantFocus) { return }
    try {
      $cur = New-Object CU.Native+POINT
      if (-not [CU.Native]::GetCursorPos([ref]$cur)) { return }
      $disps = @([CU.Native]::Displays())
      if ($disps.Count -lt 2) { return }
      $dL = [int[]]@($disps | ForEach-Object { $_.Bounds.Left })
      $dT = [int[]]@($disps | ForEach-Object { $_.Bounds.Top })
      $dR = [int[]]@($disps | ForEach-Object { $_.Bounds.Right })
      $dB = [int[]]@($disps | ForEach-Object { $_.Bounds.Bottom })
      if ($wantCursor) {
        $px = [CU.UserPreempt]::LastPhysicalMouseX
        $py = [CU.UserPreempt]::LastPhysicalMouseY
        if ([CU.DaemonScheduler]::IsDifferentDisplay($cur.X, $cur.Y, $px, $py, $dL, $dT, $dR, $dB)) {
          [CU.Native]::RestoreCursorSilent($px, $py)
        }
      }
      if ($wantFocus) {
        if ([CU.Native]::IsWindow($prevFg) -and [CU.Native]::IsWindowVisible($prevFg) -and -not [CU.Native]::IsIconic($prevFg) -and [CU.Native]::GetForegroundWindow() -ne $prevFg) {
          $fr = New-Object CU.Native+RECT
          if ([CU.Native]::GetWindowRect($prevFg, [ref]$fr)) {
            $fcx = [int](($fr.Left + $fr.Right) / 2)
            $fcy = [int](($fr.Top + $fr.Bottom) / 2)
            if ([CU.DaemonScheduler]::IsDifferentDisplay($cur.X, $cur.Y, $fcx, $fcy, $dL, $dT, $dR, $dB)) {
              [CU.Native]::ForceForeground($prevFg, $false) | Out-Null
            }
          }
        }
      }
    } catch {}
  }

  $utf8 = New-Object Text.UTF8Encoding($false)
  $inputToken = $null
  $isTaskConn = $false
  $didWrite = $false
  $aborted = $false
  $preBatchFg = [IntPtr]::Zero
  $preBatchPreemptCount = 0L
  try {
    $reader = New-Object IO.StreamReader($pipe, $utf8, $false, 65536, $true)
    $writer = New-Object IO.StreamWriter($pipe, $utf8, 65536, $true); $writer.AutoFlush = $true
    $cmds = New-Object Collections.Generic.List[string]
    while ($true) {
      $rt = $reader.ReadLineAsync()
      if (-not $rt.Wait(30000)) { throw 'client request read timeout' }
      $l = $rt.Result
      if ($null -eq $l -or $l -eq '<<END>>') { break }
      if ($l.Trim()) { $cmds.Add($l) }
    }

    $cmdArray = $cmds.ToArray()
    $allControl = $true
    foreach ($c in $cmdArray) {
      if (-not (Is-ControlCommand ($c.Trim()))) { $allControl = $false; break }
    }

    if ([CU.UserPreempt]::IsAborted -and -not $allControl) {
      Sync-WorkerAbortFile
      $writer.WriteLine((Format-AbortError))
      $writer.WriteLine('<<END>>')
      $pipe.WaitForPipeDrain()
      return
    }
    if (-not $allControl) {
      $isTaskConn = $true
      [CU.DaemonScheduler]::IncrementActiveTaskWorkers() | Out-Null
    }

    $needsInputLock = [CU.DaemonScheduler]::BatchNeedsInputLock($cmdArray)

    # Determine agentId for batch input lock (check both -AgentId and -Agent across commands)
    $batchAgent = ''
    foreach ($c in $cmdArray) {
      $ag = Get-ArgVal $c 'AgentId'
      if (-not $ag) { $ag = Get-ArgVal $c 'Agent' }
      if ($ag) { $batchAgent = $ag; break }
    }

    # Pre-validate display leases for all write commands before acquiring the input lock
    $leaseErr = $null
    if ($needsInputLock) {
      foreach ($c in $cmdArray) {
        if ([CU.DaemonScheduler]::IsReadOnlyCommand($c) -or [CU.DaemonScheduler]::IsHeadlessUiaCommand($c)) { continue }
        $cAgent = Get-ArgVal $c 'AgentId'
        if (-not $cAgent) { $cAgent = $batchAgent }
        $cDisp = Resolve-DisplayKey (Get-ArgVal $c 'Display')
        $err = [CU.DaemonScheduler]::CheckDisplayLease($cDisp, $cAgent)
        if ($err) { $leaseErr = $err; break }
      }
    }

    if ($leaseErr) {
      $writer.WriteLine("ERROR: $leaseErr")
      $writer.WriteLine('<<END>>')
      $pipe.WaitForPipeDrain()
      return
    }

    $onQueueBeat = [Action[string]]{ param($kind) try { $writer.WriteLine("<<HEARTBEAT:$kind>>") } catch {} }
    $onPreemptBeat = [Action]{ try { $writer.WriteLine('<<HEARTBEAT:PREEMPT>>') } catch {} }
    if ($needsInputLock) {
      try {
        $inputToken = [CU.DaemonScheduler]::EnterInputSection($batchAgent, 600000, $onQueueBeat, 5000)
        $preBatchFg = [CU.Native]::GetForegroundWindow()
        $preBatchPreemptCount = [CU.UserPreempt]::PreemptCount
        $hasPhys = [CU.UserPreempt]::HasPhysicalMouse
        $px = if ($hasPhys) { [CU.UserPreempt]::LastPhysicalMouseX } else { 0 }
        $py = if ($hasPhys) { [CU.UserPreempt]::LastPhysicalMouseY } else { 0 }
        [CU.DaemonScheduler]::SetPreBatchUserContext($preBatchFg, $px, $py, $hasPhys)
      } catch [OperationCanceledException] {
        Sync-WorkerAbortFile
        $writer.WriteLine((Format-AbortError))
        $writer.WriteLine('<<END>>')
        $pipe.WaitForPipeDrain()
        return
      }
    }

    $i = 0
    foreach ($cmd in $cmdArray) {
      $i++
      $trimmed = $cmd.Trim()
      if ($trimmed -eq '__ping') {
        $writer.WriteLine(("pong pid={0} preempt_locked={1} remaining_ms={2} aborted={3} abort_hotkey={4}" -f `
          $sharedState.DaemonPid, [CU.UserPreempt]::IsPreempted(), [CU.UserPreempt]::RemainingLockMs(), [CU.UserPreempt]::IsAborted, [CU.UserPreempt]::AbortHotkeyName))
        continue
      }
      if ($trimmed -eq '__stop') {
        $writer.WriteLine('daemon stopping')
        $sharedState.Running = $false
        break
      }
      if ($trimmed -eq '__status') {
        $writer.WriteLine(("pid={0} active_workers={1} active_tasks={2} hud_running={3} hud_visible={4} restore_cursor={5} restore_focus={6}" -f `
          $sharedState.DaemonPid, [CU.DaemonScheduler]::ActiveWorkers, [CU.DaemonScheduler]::ActiveTaskWorkers, [CU.StatusHud]::IsRunning, [CU.StatusHud]::IsVisible, [CU.DaemonScheduler]::RestoreCursorEnabled, [CU.DaemonScheduler]::RestoreFocusEnabled))
        $writer.WriteLine("preempt: " + [CU.UserPreempt]::StatusSummary())
        foreach ($ln in ([CU.DaemonScheduler]::ListLeases() -split "`n")) { $writer.WriteLine($ln) }
        continue
      }
      if ($trimmed -eq '__preempt_status') {
        $writer.WriteLine([CU.UserPreempt]::StatusSummary())
        continue
      }
      if ($trimmed -match '^__preempt_config(\s|$)') {
        $msVal = Get-ArgVal $trimmed 'Ms'
        if ($msVal -match '^\d+$') { [CU.UserPreempt]::LockDurationMs = [int]$msVal }
        $thVal = Get-ArgVal $trimmed 'ThresholdPx'
        if ($thVal -match '^\d+$') { [CU.UserPreempt]::MouseMoveThresholdPx = [int]$thVal }
        $rcVal = Get-ArgVal $trimmed 'RestoreCursor'
        if ($rcVal -match '^(?i)(true|1|on)$') { [CU.DaemonScheduler]::RestoreCursorEnabled = $true }
        elseif ($rcVal -match '^(?i)(false|0|off)$') { [CU.DaemonScheduler]::RestoreCursorEnabled = $false }
        $rfVal = Get-ArgVal $trimmed 'RestoreFocus'
        if ($rfVal -match '^(?i)(true|1|on)$') { [CU.DaemonScheduler]::RestoreFocusEnabled = $true }
        elseif ($rfVal -match '^(?i)(false|0|off)$') { [CU.DaemonScheduler]::RestoreFocusEnabled = $false }
        $writer.WriteLine(([CU.UserPreempt]::StatusSummary() + " restore_cursor=" + [CU.DaemonScheduler]::RestoreCursorEnabled + " restore_focus=" + [CU.DaemonScheduler]::RestoreFocusEnabled))
        continue
      }
      if ($trimmed -eq '__preempt_rehook') {
        [CU.UserPreempt]::RestartHooks()
        $writer.WriteLine("rehooked: " + [CU.UserPreempt]::StatusSummary())
        continue
      }
      if ($trimmed -match '^__hud(\s|$)') {
        if ($trimmed -match '(?i)(?:^|\s)-Off\b') {
          [CU.StatusHud]::Stop()
        } elseif ($trimmed -match '(?i)(?:^|\s)-On\b') {
          [CU.StatusHud]::Start()
        }
        $writer.WriteLine(("hud running={0}" -f [CU.StatusHud]::IsRunning))
        continue
      }
      if ($trimmed -match '^__abort(\s|$)') {
        $reason = Get-ArgVal $trimmed 'Reason'
        if (-not $reason) { $reason = 'daemon_command' }
        [CU.UserPreempt]::TriggerAbort($reason)
        Sync-WorkerAbortFile
        Write-WorkerLog "ABORTED_BY_USER ($reason)"
        $writer.WriteLine((Format-AbortError))
        continue
      }
      if ($trimmed -eq '__abort_status') {
        $writer.WriteLine(("aborted={0} hotkey={1} reason={2} timestamp={3} generation={4}" -f `
          [CU.UserPreempt]::IsAborted, [CU.UserPreempt]::AbortHotkeyName, [CU.UserPreempt]::AbortReason, [CU.UserPreempt]::AbortTimestampUtc, [CU.UserPreempt]::AbortGeneration))
        continue
      }
      if ($trimmed -eq '__abort_clear') {
        [CU.UserPreempt]::ClearAbort()
        Sync-WorkerAbortFile
        Write-WorkerLog 'abort state cleared'
        $writer.WriteLine("abort cleared (hotkey=$([CU.UserPreempt]::AbortHotkeyName))")
        continue
      }
      if ($trimmed -match '^__abort_config(\s|$)') {
        try {
          $hk = Get-ArgVal $trimmed 'Hotkey'
          if (-not $hk) { throw '__abort_config requires -Hotkey <spec> (e.g. Ctrl+Alt+Backspace, Ctrl+Shift+F12, Pause)' }
          $applied = [CU.UserPreempt]::SetAbortHotkey($hk)
          $writer.WriteLine("abort_hotkey=$applied")
        } catch { $writer.WriteLine("ERROR: $($_.Exception.Message)"); break }
        continue
      }
      if ($trimmed -eq '__leases') {
        foreach ($ln in ([CU.DaemonScheduler]::ListLeases() -split "`n")) { $writer.WriteLine($ln) }
        continue
      }
      if ($trimmed -match '^__lease(\s|$)') {
        try {
          $ag = Get-ArgVal $trimmed 'Agent'; if (-not $ag) { $ag = Get-ArgVal $trimmed 'AgentId' }
          $dpRaw = Get-ArgVal $trimmed 'Display'
          if (-not $ag -or -not $dpRaw) { throw '__lease requires -Agent <id> -Display <disp>' }
          $dp = Resolve-DisplayKey $dpRaw
          $ttl = Get-ArgVal $trimmed 'TtlSec'; $ttlInt = if ($ttl -match '^\d+$') { [int]$ttl } else { 300 }
          $writer.WriteLine([CU.DaemonScheduler]::AcquireDisplayLease($dp, $ag, $ttlInt))
        } catch { $writer.WriteLine("ERROR: $($_.Exception.Message)"); break }
        continue
      }
      if ($trimmed -match '^__release(\s|$)') {
        try {
          $ag = Get-ArgVal $trimmed 'Agent'; if (-not $ag) { $ag = Get-ArgVal $trimmed 'AgentId' }
          $dpRaw = Get-ArgVal $trimmed 'Display'
          $dp = if ($dpRaw) { Resolve-DisplayKey $dpRaw } else { '' }
          $writer.WriteLine([CU.DaemonScheduler]::ReleaseDisplayLease($ag, $dp))
        } catch { $writer.WriteLine("ERROR: $($_.Exception.Message)"); break }
        continue
      }
      if ($trimmed -match '^__lock(\s|$)') {
        try {
          $ag = Get-ArgVal $trimmed 'Agent'; if (-not $ag) { $ag = Get-ArgVal $trimmed 'AgentId' }
          if (-not $ag) { throw '__lock requires -Agent <id>' }
          $ttl = Get-ArgVal $trimmed 'TtlSec'; $ttlInt = if ($ttl -match '^\d+$') { [int]$ttl } else { 30 }
          $writer.WriteLine([CU.DaemonScheduler]::AcquireInputLease($ag, $ttlInt, 30000, $inputToken))
        } catch { $writer.WriteLine("ERROR: $($_.Exception.Message)"); break }
        continue
      }
      if ($trimmed -match '^__unlock(\s|$)') {
        try {
          $ag = Get-ArgVal $trimmed 'Agent'; if (-not $ag) { $ag = Get-ArgVal $trimmed 'AgentId' }
          $writer.WriteLine([CU.DaemonScheduler]::ReleaseInputLease($ag))
        } catch { $writer.WriteLine("ERROR: $($_.Exception.Message)"); break }
        continue
      }

      # Check emergency abort before every command (including read-only commands in a batch)
      if ([CU.UserPreempt]::IsAborted) {
        Sync-WorkerAbortFile
        $aborted = $true
        $writer.WriteLine((Format-AbortError))
        $writer.WriteLine("batch aborted at command $i")
        break
      }

      # Pause before every non-read-only command if physical user input triggered the 2s preempt lock.
      $isReadOnly = [CU.DaemonScheduler]::IsReadOnlyCommand($trimmed)
      if (-not $isReadOnly) {
        try {
          [CU.UserPreempt]::WaitIfPreempted(-1, $onPreemptBeat, 5000) | Out-Null
        } catch [OperationCanceledException] {
          Sync-WorkerAbortFile
          $aborted = $true
          $writer.WriteLine((Format-AbortError))
          $writer.WriteLine("batch aborted at command $i")
          break
        }
        $didWrite = $true
      }

      $sw = [Diagnostics.Stopwatch]::StartNew()
      $failed = $false
      try {
        # every stream (incl. Write-Host) into the reply; Invoke-Expression gives full PS quoting rules
        $out = Invoke-Expression "& '$scriptPath' $cmd *>&1" | ForEach-Object {
          if ($_ -is [Management.Automation.ErrorRecord]) { "ERROR: $($_.Exception.Message)" } else { "$_" }
        }
      }
      catch [OperationCanceledException] {
        Sync-WorkerAbortFile
        $aborted = $true
        $out = @((Format-AbortError)); $failed = $true
      }
      catch {
        if ([CU.UserPreempt]::IsAborted -or $_.Exception.Message -like '*ABORTED_BY_USER*') {
          Sync-WorkerAbortFile
          $aborted = $true
          $out = @((Format-AbortError)); $failed = $true
        } else {
          $at = ($_.ScriptStackTrace -split "`n" | Select-Object -First 1)
          $out = @("ERROR: $($_.Exception.Message)  [$at]"); $failed = $true
        }
      }
      $sw.Stop()
      $writer.WriteLine(("### [{0}] {1}  ({2} ms)" -f $i, $cmd, $sw.ElapsedMilliseconds))
      foreach ($o in $out) { $writer.WriteLine($o) }
      if ($failed) {
        $writer.WriteLine($(if ($aborted) { "batch aborted at command $i" } else { "batch stopped at command $i" }))
        break
      }
    }

    if ($didWrite -and -not $aborted) { Restore-UserContextIfCrossMonitor $preBatchFg $preBatchPreemptCount }
    $writer.WriteLine('<<END>>')
    $pipe.WaitForPipeDrain()
  }
  catch { Write-WorkerLog "connection error: $_" }
  finally {
    if ($inputToken) {
      [CU.DaemonScheduler]::ClearPreBatchUserContext()
      [CU.DaemonScheduler]::ExitInputSection($inputToken)
    }
    if ($isTaskConn) { [CU.DaemonScheduler]::DecrementActiveTaskWorkers() | Out-Null }
    try { $pipe.Dispose() } catch {}
    [CU.DaemonScheduler]::DecrementActiveWorkers() | Out-Null
  }
}

$activeJobs = New-Object Collections.Generic.List[object]

function Reap-CompletedJobs {
  for ($idx = $activeJobs.Count - 1; $idx -ge 0; $idx--) {
    $j = $activeJobs[$idx]
    if ($j.Handle.IsCompleted) {
      try { $j.PS.EndInvoke($j.Handle) } catch { Write-Log "worker exception: $_" }
      finally { $j.PS.Dispose(); $activeJobs.RemoveAt($idx) }
    }
  }
}

$lastAbortGen = if ('CU.UserPreempt' -as [type]) { [CU.UserPreempt]::AbortGeneration } else { 0 }
$lastMaintAt = Get-Date

try {
  while ($shared.Running) {
    Reap-CompletedJobs
    $pipe = New-Object IO.Pipes.NamedPipeServerStream($pipeName, 'InOut', $maxWorkers, 'Byte', 'Asynchronous', 65536, 65536, $sec)
    $ar = $pipe.BeginWaitForConnection($null, $null)
    while ($shared.Running -and -not $ar.AsyncWaitHandle.WaitOne(100)) {
      Reap-CompletedJobs
      if ('CU.UserPreempt' -as [type]) {
        $curGen = [CU.UserPreempt]::AbortGeneration
        if ($curGen -ne $lastAbortGen) {
          $lastAbortGen = $curGen
          Save-AbortEventFile
          if ([CU.UserPreempt]::IsAborted) {
            Write-Log ("ABORTED_BY_USER hotkey={0} reason={1}" -f [CU.UserPreempt]::AbortHotkeyName, [CU.UserPreempt]::AbortReason)
          }
        }
      }
      if (((Get-Date) - $lastMaintAt).TotalMinutes -ge 5) {
        $lastMaintAt = Get-Date
        Invoke-DaemonMaintenance
      }
    }
    if (-not $shared.Running) {
      try { $pipe.Dispose() } catch {}
      break
    }
    try {
      $pipe.EndWaitForConnection($ar)
    } catch {
      Write-Log "accept error: $_"
      try { $pipe.Dispose() } catch {}
      continue
    }

    [CU.DaemonScheduler]::IncrementActiveWorkers() | Out-Null
    $ps = [PowerShell]::Create()
    $ps.RunspacePool = $pool
    $null = $ps.AddScript($workerScript).AddArgument($pipe).AddArgument($script).AddArgument($shared)
    $handle = $ps.BeginInvoke()
    $activeJobs.Add([pscustomobject]@{ PS = $ps; Handle = $handle })
  }
}
finally {
  # Wait briefly for in-flight workers to finish flushing <<END>>
  $stopDeadline = (Get-Date).AddSeconds(3)
  while ($activeJobs.Count -gt 0 -and (Get-Date) -lt $stopDeadline) {
    Reap-CompletedJobs
    Start-Sleep -Milliseconds 50
  }
  foreach ($j in $activeJobs) { try { $j.PS.Stop(); $j.PS.Dispose() } catch {} }
  try { $pool.Close(); $pool.Dispose() } catch {}
  if ('CU.StatusHud' -as [type]) { [CU.StatusHud]::Stop() }
  if ('CU.UserPreempt' -as [type]) { [CU.UserPreempt]::Stop() }
  Remove-Item -Path $pidFile -ErrorAction SilentlyContinue
  Write-Log 'daemon stopped'
  try { $mutex.ReleaseMutex() } catch {}
  $mutex.Dispose()
}
