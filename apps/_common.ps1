# Shared helpers for apps/* automation scripts (PowerShell 5.1 compatible).
# Provides:
#   - Test-CUAborted: checks state\abort_event.json for emergency user abort
#   - Write-CUHeartbeat: atomic JSON heartbeat writer
#   - Enter-CUScriptSession / Renew-CUScriptSession / Exit-CUScriptSession:
#       script-level atomic Display Lease locking with queue wait, auto-renew, and foreground handoff
#       so multiple games can safely interleave/queue on the same monitor (or run in parallel across monitors)
#   - Invoke-CUBatch: batch runner with -Display/-AgentId propagation, immediate ABORTED_BY_USER detection,
#       and transient daemon-restart backoff retry

$script:CU_LastLeaseRenew = [datetime]::MinValue

function Test-CUAborted([string]$RepoRoot) {
  if (-not $RepoRoot) { return $false }
  $abortFile = Join-Path $RepoRoot 'state\abort_event.json'
  if (-not (Test-Path $abortFile)) { return $false }
  try {
    $raw = Get-Content -Path $abortFile -Raw -Encoding UTF8
    if (-not $raw) { return $false }
    $obj = $raw | ConvertFrom-Json
    return [bool]$obj.aborted
  } catch {
    return $false
  }
}

function Write-CUHeartbeat([string]$HeartbeatFile, [string]$ScriptName, [datetime]$StartTime, [string]$Step, [string]$Status = 'running', [string]$Detail = '') {
  if (-not $HeartbeatFile) { return }
  try {
    $hbDir = Split-Path $HeartbeatFile -Parent
    if ($hbDir -and -not (Test-Path $hbDir)) { New-Item -ItemType Directory -Path $hbDir -Force | Out-Null }
    $payload = [ordered]@{
      script      = $ScriptName
      pid         = $PID
      status      = $Status
      step        = $Step
      detail      = $Detail
      started_at  = $StartTime.ToString('o')
      updated_at  = (Get-Date).ToString('o')
      elapsed_sec = [math]::Round(((Get-Date) - $StartTime).TotalSeconds, 1)
    } | ConvertTo-Json -Compress
    $tmp = "$HeartbeatFile.tmp"
    [IO.File]::WriteAllText($tmp, $payload, [Text.UTF8Encoding]::new($false))
    Move-Item -Path $tmp -Destination $HeartbeatFile -Force
  } catch {}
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
  $deadline = (Get-Date).AddSeconds($MaxWaitSec)
  $lastLog = [datetime]::MinValue
  $qAgent = $AgentId -replace "'", "''"
  $qDisp = $Display -replace "'", "''"
  $leaseCmd = "__lease -Agent '$qAgent' -Display '$qDisp' -TtlSec $TtlSec"

  while ($true) {
    if ($RepoRoot -and (Test-CUAborted $RepoRoot)) {
      throw 'ABORTED_BY_USER: emergency abort active while waiting for display lease'
    }
    try {
      $out = & $RunnerPath -Batch $leaseCmd 2>&1
      $text = ($out -join "`n")
    } catch {
      $text = "ERROR: $_"
    }

    if ($text -like '*ABORTED_BY_USER*') {
      throw 'ABORTED_BY_USER: emergency abort triggered while acquiring display lease'
    }
    if ($text -notlike '*ERROR:*' -and $text -notlike '*DISPLAY_LEASE_CONFLICT*') {
      $script:CU_LastLeaseRenew = Get-Date
      if ($WindowQuery) {
        $qWin = $WindowQuery -replace "'", "''"
        try { $null = & $RunnerPath -AgentId $AgentId -Display $Display -Batch "activate -Text '$qWin'" 2>&1 } catch {}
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
    Start-Sleep -Milliseconds 1500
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
    $null = & $RunnerPath -Batch "__lease -Agent '$qAgent' -Display '$qDisp' -TtlSec $TtlSec" 2>&1
    $script:CU_LastLeaseRenew = Get-Date
  } catch {}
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

    if ($text -like '*ABORTED_BY_USER*') {
      throw 'ABORTED_BY_USER: emergency abort triggered by user'
    }

    $isTransient = ($text -match 'Pipe|daemon|cannot connect|timed out|broken pipe|Cannot find path')
    if (-not $isTransient -or $attempt -gt $MaxRetries) {
      return $text
    }

    Start-Sleep -Milliseconds (400 * $attempt)
    if ($RepoRoot -and (Test-CUAborted $RepoRoot)) {
      throw 'ABORTED_BY_USER: emergency abort active during retry'
    }
  }
}
