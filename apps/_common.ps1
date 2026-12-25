# Shared helper library for game automation scripts under apps/.
# Provides:
#   - Test-CUAborted: checks state\abort_event.json for emergency user abort
#   - Write-CUHeartbeat: atomic JSON heartbeat writer
#   - Enter-CUScriptSession / Renew-CUScriptSession / Exit-CUScriptSession:
#       script-level atomic Display Lease locking with queue wait, auto-renew, and foreground handoff
#       so multiple games can safely interleave/queue on the same monitor (or run in parallel across monitors)
#   - Enter-CUInputLock / Renew-CUInputLock / Exit-CUInputLock:
#       short-lived global Input Lease (__lock/__unlock) for time-critical windows (e.g. post-clear reward claim)
#       so cross-monitor agents cannot interleave and steal focus/input until the critical section finishes
#   - Add-CUAutoActivate: prepends 'activate -Text <win>' to write/input batches that lack a leading activate
#   - Invoke-CUBatch: batch runner with -Display/-AgentId propagation, immediate ABORTED_BY_USER detection,
#       and transient daemon-restart backoff retry

$script:CU_LastLeaseRenew = [datetime]::MinValue
$script:CU_LastInputLockRenew = [datetime]::MinValue

function Test-CUAborted([string]$RepoRoot) {
  if (-not $RepoRoot) { return $false }
  $abortFile = Join-Path $RepoRoot 'state\abort_event.json'
  return (Test-Path -LiteralPath $abortFile)
}

function Write-CUHeartbeat([string]$HeartbeatFile, [string]$ScriptName, [datetime]$StartTime, [string]$Step, [string]$Status = 'running', [string]$Detail = '') {
  try {
    $dir = Split-Path -Parent $HeartbeatFile
    if ($dir) { New-Item -ItemType Directory -Force $dir | Out-Null }
    $tmp = "$HeartbeatFile.tmp.$PID"
    [pscustomobject]@{
      timestamp = (Get-Date).ToString('o')
      pid = $PID
      script = $ScriptName
      step = $Step
      status = $Status
      detail = $Detail
      elapsedSec = [math]::Round(((Get-Date) - $StartTime).TotalSeconds, 1)
    } | ConvertTo-Json -Compress | Set-Content -Path $tmp -Encoding UTF8
    Move-Item -Path $tmp -Destination $HeartbeatFile -Force
  } catch {}
}

function Get-CULeaseConfig([string]$RepoRoot) {
  $ttl = 90
  $renew = 20
  if ($RepoRoot) {
    $loader = Join-Path $RepoRoot 'cu_config.ps1'
    if (Test-Path -LiteralPath $loader) {
      try {
        . $loader
        $c = Get-CUConfig $RepoRoot
        if ($c.display_lease.ttl_sec -and [int]$c.display_lease.ttl_sec -ge 15) { $ttl = [int]$c.display_lease.ttl_sec }
        if ($c.display_lease.renew_interval_sec -and [int]$c.display_lease.renew_interval_sec -ge 5) { $renew = [int]$c.display_lease.renew_interval_sec }
      } catch {}
    }
  }
  $renew = [Math]::Min($renew, [Math]::Max(5, [int][Math]::Floor($ttl / 2)))
  return @{ TtlSec = $ttl; RenewIntervalSec = $renew }
}

function Enter-CUScriptSession(
  [string]$RunnerPath,
  [string]$AgentId,
  [string]$Display = 'primary',
  [string]$WindowQuery = '',
  [string]$RepoRoot = '',
  [int]$TtlSec = 90,
  [int]$MaxWaitSec = 1800,
  [scriptblock]$OnWaiting = $null
) {
  if (-not $AgentId) { throw 'Enter-CUScriptSession requires non-empty AgentId' }
  $deadline = (Get-Date).AddSeconds($MaxWaitSec)
  $lastLog = [datetime]::MinValue
  $qAgent = $AgentId -replace "'", "''"
  $qDisp = $Display -replace "'", "''"
  $leaseCmd = "__lease -Agent '$qAgent' -Display '$qDisp' -TtlSec $TtlSec"

  # First try returns at once (so the wait gets logged); after that join the daemon's FIFO queue with
  # -WaitSec, which hands the lease over on release/expiry. A daemon without -WaitSec answers
  # immediately with DISPLAY_LEASE_CONFLICT, and the 1.5s retry below still covers that case.
  $queueSec = 0
  while ($true) {
    if ($RepoRoot -and (Test-CUAborted $RepoRoot)) {
      throw 'ABORTED_BY_USER: emergency abort active while waiting for display lease'
    }
    $cmd = if ($queueSec -gt 0) { "$leaseCmd -WaitSec $queueSec" } else { $leaseCmd }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
      $out = & $RunnerPath -Batch $cmd 2>&1
      $text = ($out -join "`n")
    } catch {
      $text = "ERROR: $_"
    }

    if ($text -like '*ABORTED_BY_USER*' -or ($RepoRoot -and (Test-CUAborted $RepoRoot))) {
      throw 'ABORTED_BY_USER: emergency abort triggered while acquiring display lease'
    }
    if ($text -like '*DAEMON_OUTDATED*') {
      throw $text.Trim()
    }
    if ($text -match '(?m)^leased\s+display=' -and $text -notlike '*ERROR:*' -and $text -notlike '*DISPLAY_LEASE_CONFLICT*') {
      $script:CU_LastLeaseRenew = Get-Date
      if ($WindowQuery) {
        $qWin = $WindowQuery -replace "'", "''"
        try {
          $actOut = ((& $RunnerPath -AgentId $AgentId -Display $Display -Batch "activate -Text '$qWin'" 2>&1) -join "`n")
          if ($actOut -like '*ABORTED_BY_USER*' -or ($RepoRoot -and (Test-CUAborted $RepoRoot))) {
            Exit-CUScriptSession $RunnerPath $AgentId $Display
            throw 'ABORTED_BY_USER: emergency abort triggered during window handoff'
          }
          if ($actOut -like '*DAEMON_OUTDATED*') {
            Exit-CUScriptSession $RunnerPath $AgentId $Display
            throw $actOut.Trim()
          }
        } catch {
          if ($_.Exception.Message -like '*ABORTED_BY_USER*' -or $_.Exception.Message -like '*DAEMON_OUTDATED*') {
            Exit-CUScriptSession $RunnerPath $AgentId $Display
            throw
          }
        }
      }
      return $true
    }

    if ((Get-Date) -ge $deadline) {
      throw "DISPLAY_LEASE_WAIT_TIMEOUT: could not acquire display '$Display' lease within ${MaxWaitSec}s ($text)"
    }
    if ($OnWaiting) { try { & $OnWaiting $text } catch {} }
    if (((Get-Date) - $lastLog).TotalSeconds -ge 15) {
      $lastLog = Get-Date
      Write-Host "  [lock] waiting for display '$Display' lease (another game/agent is active)..."
    }
    if ($queueSec -gt 0 -and $sw.ElapsedMilliseconds -lt 1500) { Start-Sleep -Milliseconds 1500 }
    $queueSec = [Math]::Min(3600, [Math]::Max(1, [int][Math]::Ceiling(($deadline - (Get-Date)).TotalSeconds)))
  }
}

function Renew-CUScriptSession(
  [string]$RunnerPath,
  [string]$AgentId,
  [string]$Display = 'primary',
  [int]$TtlSec = 90,
  [int]$MinIntervalSec = 20
) {
  if (-not $AgentId) { return }
  if (((Get-Date) - $script:CU_LastLeaseRenew).TotalSeconds -lt $MinIntervalSec) { return }
  $qAgent = $AgentId -replace "'", "''"
  $qDisp = $Display -replace "'", "''"
  try {
    $out = & $RunnerPath -Batch "__lease -Agent '$qAgent' -Display '$qDisp' -TtlSec $TtlSec" 2>&1
    $text = ($out -join "`n")
  } catch {
    $text = "ERROR: $_"
  }
  if ($text -like '*ABORTED_BY_USER*') {
    throw 'ABORTED_BY_USER: emergency abort triggered during lease renewal'
  }
  if ($text -like '*DAEMON_OUTDATED*') {
    throw $text.Trim()
  }
  if ($text -like '*DISPLAY_LEASE_CONFLICT*') {
    throw "DISPLAY_LEASE_CONFLICT: lost display '$Display' lease during renewal ($text)"
  }
  if ($text -match '(?m)^leased\s+display=' -and $text -notlike '*ERROR:*') {
    $script:CU_LastLeaseRenew = Get-Date
  }
}

function Exit-CUScriptSession(
  [string]$RunnerPath,
  [string]$AgentId,
  [string]$Display = 'primary'
) {
  if (-not $AgentId) { return }
  $qAgent = $AgentId -replace "'", "''"
  $qDisp = $Display -replace "'", "''"
  try { $null = & $RunnerPath -Batch "__release -Agent '$qAgent' -Display '$qDisp'" 2>&1 } catch {}
}

function Enter-CUInputLock(
  [string]$RunnerPath,
  [string]$AgentId,
  [string]$RepoRoot = '',
  [int]$TtlSec = 90
) {
  if (-not $AgentId) { throw 'Enter-CUInputLock requires non-empty AgentId' }
  if ($RepoRoot -and (Test-CUAborted $RepoRoot)) {
    throw 'ABORTED_BY_USER: emergency abort active while acquiring global input lock'
  }
  $qAgent = $AgentId -replace "'", "''"
  try {
    $out = & $RunnerPath -Batch "__lock -Agent '$qAgent' -TtlSec $TtlSec" 2>&1
    $text = ($out -join "`n")
  } catch {
    $text = "ERROR: $_"
  }
  if ($text -like '*ABORTED_BY_USER*' -or ($RepoRoot -and (Test-CUAborted $RepoRoot))) {
    throw 'ABORTED_BY_USER: emergency abort triggered while acquiring global input lock'
  }
  if ($text -like '*DAEMON_OUTDATED*') {
    throw $text.Trim()
  }
  if ($text -match '(?m)^locked\s+input\s+agent=' -and $text -notlike '*ERROR:*') {
    $script:CU_LastInputLockRenew = Get-Date
    return $true
  }
  return $false
}

function Renew-CUInputLock(
  [string]$RunnerPath,
  [string]$AgentId,
  [int]$TtlSec = 90,
  [int]$MinIntervalSec = 20
) {
  if (-not $AgentId) { return $false }
  if (((Get-Date) - $script:CU_LastInputLockRenew).TotalSeconds -lt $MinIntervalSec) { return $true }
  $qAgent = $AgentId -replace "'", "''"
  try {
    $out = & $RunnerPath -Batch "__lock -Agent '$qAgent' -TtlSec $TtlSec" 2>&1
    $text = ($out -join "`n")
  } catch {
    $text = "ERROR: $_"
  }
  if ($text -like '*ABORTED_BY_USER*') {
    throw 'ABORTED_BY_USER: emergency abort triggered during input lock renewal'
  }
  if ($text -like '*DAEMON_OUTDATED*') {
    throw $text.Trim()
  }
  if ($text -match '(?m)^locked\s+input\s+agent=' -and $text -notlike '*ERROR:*') {
    $script:CU_LastInputLockRenew = Get-Date
    return $true
  }
  return $false
}

function Exit-CUInputLock(
  [string]$RunnerPath,
  [string]$AgentId
) {
  if (-not $AgentId) { return }
  $qAgent = $AgentId -replace "'", "''"
  try { $null = & $RunnerPath -Batch "__unlock -Agent '$qAgent'" 2>&1 } catch {}
}

function Add-CUAutoActivate([string[]]$Batch, [string]$WindowQuery) {
  if (-not $Batch -or $Batch.Count -eq 0 -or -not $WindowQuery) { return ,$Batch }
  $hasWrite = $false
  foreach ($cmd in $Batch) {
    if ($cmd -match '^\s*activate(\s|$)') { return ,$Batch }
    if ($cmd -match '^\s*(click|double_click|right_click|click_text|move|move_rel|drag|path|circle|scroll|key|key_hold|type)(\s|$)') {
      $hasWrite = $true
      break
    }
  }
  if (-not $hasWrite) { return ,$Batch }
  $qWin = $WindowQuery -replace "'", "''"
  return ,(@("activate -Text '$qWin'") + $Batch)
}

function Invoke-CUBatch(
  [string]$RunnerPath,
  [string[]]$Batch,
  [string]$RepoRoot = '',
  [int]$MaxRetries = 2,
  [string]$Display = '',
  [string]$AgentId = ''
) {
  if ($RepoRoot -and (Test-CUAborted $RepoRoot)) {
    throw 'ABORTED_BY_USER: emergency abort active (see state\abort_event.json)'
  }

  $callArgs = New-Object Collections.Generic.List[string]
  if ($AgentId) { $callArgs.Add('-AgentId'); $callArgs.Add($AgentId) }
  if ($Display) { $callArgs.Add('-Display'); $callArgs.Add($Display) }
  $callArgs.Add('-Batch')
  foreach ($b in $Batch) { $callArgs.Add($b) }
  $argArr = $callArgs.ToArray()

  $attempt = 0
  while ($true) {
    $attempt++
    try {
      $out = & $RunnerPath @argArr 2>&1
      $text = ($out -join "`n")
    } catch {
      $text = "ERROR: $_"
    }

    if ($text -like '*ABORTED_BY_USER*' -or ($RepoRoot -and (Test-CUAborted $RepoRoot))) {
      throw 'ABORTED_BY_USER: emergency abort triggered by user'
    }
    if ($text -like '*DAEMON_OUTDATED*') {
      throw $text.Trim()
    }

    $transient = ($text -match '(?m)^ERROR:.*(DAEMON_BUSY_TIMEOUT|DAEMON_READ_TIMEOUT|pipe is broken|broken pipe|cannot connect|client request read timeout)')
    if ($transient -and $attempt -le $MaxRetries) {
      Start-Sleep -Seconds $attempt
      continue
    }

    return $text
  }
}
