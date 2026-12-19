param(
  [switch]$SkipStart
)

$ErrorActionPreference = 'Stop'
$runner = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'run_in_session1.ps1'
$rng = [System.Random]::new()

function Invoke-CU([string[]]$Batch) {
  $global:LASTEXITCODE = 0
  $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Batch $Batch 2>&1
  $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
  $s = ($out -join "`n")
  if ($s -match '(?m)^ERROR:.*ABORTED_BY_USER') {
    Write-Host 'ERROR: ABORTED_BY_USER'
    Write-Host 'RESULT: ABORTED_BY_USER'
    exit 9
  }
  if ($s -match '(?m)^ERROR:.*DAEMON_OUTDATED' -or $code -eq 3) {
    $msg = ($s -split "`n" | Where-Object { $_ -match '(?m)^ERROR:.*DAEMON_OUTDATED' } | Select-Object -First 1)
    if (-not $msg) { $msg = 'ERROR: DAEMON_OUTDATED' }
    Write-Host $msg
    Write-Host 'RESULT: DAEMON_OUTDATED'
    exit 3
  }
  return $s
}

function Start-Challenge {
  # Use Slot 2 for movement, switch back to Slot 1 once combat starts
  $out = Invoke-CU @(
    "activate -Text '鳴潮'",
    "key -Keys '2'",
    "wait -Ms 250",
    "key_hold -Keys 'w' -Ms 900",
    "wait -Ms 250",
    "key -Keys 'f'",
    "wait -Ms 1200",
    "ocr -Rect '0,220,380,160'"
  )
  if ($out -match '擊\s*敗\s*敵\s*人|點\s*擊\s*放\s*棄') { return $true }
  foreach ($n in @(@("w", 500), @("s", 900), @("d", 500), @("a", 1000), @("w", 500))) {
    $k = $n[0]; $ms = $n[1]
    $out = Invoke-CU @(
      "activate -Text '鳴潮'",
      "key_hold -Keys '$k' -Ms $ms",
      "wait -Ms 200",
      "key -Keys 'f'",
      "wait -Ms 1200",
      "ocr -Rect '0,220,380,160'"
    )
    if ($out -match '擊\s*敗\s*敵\s*人|點\s*擊\s*放\s*棄') { return $true }
  }
  return $false
}

if (-not $SkipStart) {
  $started = Start-Challenge
  if (-not $started) {
    Write-Host "ERROR: Could not start challenge!"
    $null = Invoke-CU @("screenshot -Scale 0.5 -Jpeg")
    exit 1
  }
}

# Switch back to Slot 1 for combat
$null = Invoke-CU @("activate -Text '鳴潮'", "key -Keys '1'", "wait -Ms 200")

$chunk = 0
while ($true) {
  $chunk++
  $cmds = @("activate -Text '鳴潮'")

  # Every 3rd chunk (~18s), swap to Slot 2 healer: E -> Jump -> AA -> back to Slot 1
  if ($chunk % 3 -eq 0) {
    $cmds += "key -Keys '2'"
    $cmds += "wait -Ms $($rng.Next(220, 320))"
    $cmds += "key -Keys 'e'"
    $cmds += "wait -Ms $($rng.Next(320, 420))"
    $cmds += "key -Keys 'space'"
    $cmds += "wait -Ms $($rng.Next(160, 230))"
    $cmds += "click -X $($rng.Next(945, 975)) -Y $($rng.Next(525, 555))"
    $cmds += "wait -Ms $($rng.Next(190, 260))"
    $cmds += "click -X $($rng.Next(945, 975)) -Y $($rng.Next(525, 555))"
    $cmds += "wait -Ms $($rng.Next(400, 520))"
    $cmds += "key -Keys '1'"
    $cmds += "wait -Ms $($rng.Next(220, 300))"
  }

  # Use Slot 2 for repositioning movement, then switch back to Slot 1
  if ($chunk % 3 -eq 1 -and $chunk -gt 1) {
    $cmds += "key -Keys '2'"
    $cmds += "wait -Ms 200"
    $cmds += "key_hold -Keys 'w' -Ms $($rng.Next(450, 700))"
    $cmds += "key -Keys '1'"
    $cmds += "wait -Ms 200"
  }

  $cmds += "key -Keys 'e'"
  if ($chunk % 2 -eq 0) { $cmds += "key -Keys 'q'" }
  if ($chunk % 2 -eq 1) { $cmds += "key -Keys 'r'" }

  $ms = 0
  while ($ms -lt 5500) {
    $x = $rng.Next(945, 975)
    $y = $rng.Next(525, 555)
    if ($rng.Next(7) -eq 0) {
      $hold = $rng.Next(550, 750)
      $cmds += "path -Points '$x,$y;$x,$y' -HoldAt 0 -HoldAction 'wait:$hold'"
      $ms += $hold + 100
    } else {
      $cmds += "click -X $x -Y $y"
    }
    $w = if ($rng.Next(10) -eq 0) { $rng.Next(300, 450) } else { $rng.Next(140, 240) }
    $cmds += "wait -Ms $w"
    $ms += $w + 110
  }
  $cmds += "key -Keys 'e'"

  $null = Invoke-CU $cmds
  Write-Host "Chunk $chunk complete"
}
