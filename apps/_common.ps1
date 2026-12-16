# Shared helper library for game automation scripts under apps/.
# Provides:
#   - Test-CUAborted: checks state\abort_event.json for emergency user abort
#   - Write-CUHeartbeat: atomic JSON heartbeat writer
#   - Invoke-CUBatch: batch runner with immediate ABORTED_BY_USER detection and transient daemon-restart backoff retry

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

function Invoke-CUBatch([string]$RunnerPath, [string[]]$Batch, [string]$RepoRoot = '', [int]$MaxRetries = 2, [string]$Display = '') {
  if ($RepoRoot -and (Test-CUAborted $RepoRoot)) {
    throw 'ABORTED_BY_USER: emergency abort active (see state\abort_event.json)'
  }

  $attempt = 0
  while ($true) {
    $attempt++
    try {
      if ($Display) {
        $out = & $RunnerPath -Display $Display -Batch @Batch 2>&1
      } else {
        $out = & $RunnerPath -Batch @Batch 2>&1
      }
      $text = ($out -join "`n")
    } catch {
      $text = "ERROR: $_"
    }

    if ($text -like '*ABORTED_BY_USER*' -or ($RepoRoot -and (Test-CUAborted $RepoRoot))) {
      throw 'ABORTED_BY_USER: emergency abort triggered by user'
    }

    $transient = ($text -like '*DAEMON_BUSY_TIMEOUT*') -or
                 ($text -like '*DAEMON_READ_TIMEOUT*') -or
                 ($text -like '*pipe*broken*') -or
                 ($text -like '*Pipe is broken*')

    if ($transient -and $attempt -le $MaxRetries) {
      Start-Sleep -Seconds $attempt
      continue
    }

    return $text
  }
}
