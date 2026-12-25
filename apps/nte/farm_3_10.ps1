param(
  [int]$MaxRounds = 30
)

$ErrorActionPreference = 'Stop'
$runner = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'run_in_session1.ps1'
$rng = [System.Random]::new()
. (Join-Path (Split-Path $PSScriptRoot -Parent) '_common.ps1')
$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent

function Invoke-CU([string[]]$Batch) {
  # 直接在本程序呼叫 client（另開 powershell.exe 每次多 ~1.2 s）
  try {
    $s = Invoke-CUBatch $runner $Batch $repoRoot
  } catch {
    $msg = $_.Exception.Message
    Write-Host "ERROR: $msg"
    if ($msg -like '*ABORTED_BY_USER*') { Write-Host 'RESULT: ABORTED_BY_USER'; exit 9 }
    if ($msg -like '*DAEMON_OUTDATED*') { Write-Host 'RESULT: DAEMON_OUTDATED'; exit 10 }
    throw
  }
  return $s
}

function Is-Gold([string]$hex) {
  if ($hex -notmatch '^[0-9A-Fa-f]{6}$') { return $false }
  $r = [Convert]::ToInt32($hex.Substring(0,2), 16)
  $g = [Convert]::ToInt32($hex.Substring(2,2), 16)
  $b = [Convert]::ToInt32($hex.Substring(4,2), 16)
  return ($r -gt 170 -and $g -gt 130 -and $b -lt 100 -and ($r - $b) -gt 80)
}

function Get-Stamina {
  $res = Invoke-CU @("ocr -Rect '1560,20,240,65'")
  if ($res -match '(\d+)\s*/\s*(\d+)') {
    return [int]$Matches[1]
  }
  return -1
}

# 防呆：遊戲不在、活力連續讀不到、或打完活力沒減少（結算／領獎沒走完）就停，不盲點
$unread = 0; $same = 0; $prevStam = -1

for ($round = 1; $round -le $MaxRounds; $round++) {
  $stam = Get-Stamina
  Write-Host "=== Round $round | Stamina: $stam ==="
  if ($stam -ge 0 -and $stam -lt 8) {
    Write-Host "Stamina depleted ($stam < 8). Stopping!"
    break
  }
  if (-not (Get-Process -Name HTGame -ErrorAction SilentlyContinue)) { Write-Host 'RESULT: GAME_NOT_RUNNING'; exit 3 }
  if ($stam -lt 0) { $unread++ } else { $unread = 0 }
  if ($stam -ge 0 -and $stam -eq $prevStam) { $same++ } else { $same = 0 }
  if ($unread -ge 2 -or $same -ge 2) {
    Write-Host (Invoke-CU @('screenshot -NoGrid -Scale 0.5'))
    Write-Host "RESULT: STUCK (unreadable=$unread unchanged=$same)"
    exit 4
  }
  if ($stam -ge 0) { $prevStam = $stam }

  # Start business
  $null = Invoke-CU @("activate -Text NTE", "click -X 1720 -Y 995", "wait -Ms 3200")

  $threeStars = $false
  for ($chunk = 1; $chunk -le 6; $chunk++) {
    $cmds = @()
    $ms = 0
    while ($ms -lt 9500) {
      $x = $rng.Next(80, 113)
      $y = $rng.Next(416, 446)
      $cmds += "click -X $x -Y $y"
      $w = if ($rng.Next(12) -eq 0) { $rng.Next(420, 750) } else { $rng.Next(90, 340) }
      $cmds += "wait -Ms $w"
      $ms += $w + 110
    }
    $cmds += "pixel -X 1826 -Y 171"
    $cmds += "pixel -X 1826 -Y 230"
    $cmds += "pixel -X 1826 -Y 288"
    $cmds += "ocr -Rect '1490,20,410,300'"

    $out = Invoke-CU $cmds
    $px = @([regex]::Matches($out, '1826,(?:171|230|288)\s+([0-9A-Fa-f]{6})') | ForEach-Object { $_.Groups[1].Value })
    $stars = @($px | Where-Object { Is-Gold $_ }).Count
    $scoreLine = ($out -split "`n" | Where-Object { $_ -match '/.*900' } | Select-Object -First 1)
    $scoreVal = 0
    if ($scoreLine -match '"([\d\s,]+)\s*/') {
      $scoreVal = [int]($Matches[1] -replace '[\s,]', '')
    }
    Write-Host "  Chunk ${chunk} (~$($chunk*10)s): stars=$stars/3 score=$scoreVal ($scoreLine)"

    if ($stars -ge 3 -or $scoreVal -ge 1900) {
      $threeStars = $true
      break
    }
  }

  # Exit round -> settlement screen
  Write-Host "  Exiting round (threeStars=$threeStars)..."
  $null = Invoke-CU @("click -X 54 -Y 48", "wait -Ms 3500")

  # Claim reward (1165, 830) and dismiss any reward popup (960, 800)
  $null = Invoke-CU @("click -X 1165 -Y 830", "wait -Ms 1800", "click -X 960 -Y 800", "wait -Ms 1200")
}
Write-Host "Done!"
Write-Host "RESULT: DONE (stamina: $(Get-Stamina))"
