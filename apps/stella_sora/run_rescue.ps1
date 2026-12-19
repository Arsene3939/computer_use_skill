param(
  [int]$MaxRounds = 12,
  [int]$BattleTimeoutSec = 100,
  [int]$MaxTotalMinutes = 15
)

# ステラソラ / 星塔旅人：連合大捕物帖「救援参加 / 協助討伐」自動耗完所有票券（直到 0/12）。
# 前提：雙開模擬器（主控「雷電模擬器」右上、從屬「台」左下）已開啟同步器，且兩服都在救援参加／協助討伐畫面（或已在出戰／戰鬥中）。
# 結束時最後一行印出「RESULT: <狀態>」，exit code：0 完成 / 2 找不到模擬器視窗 / 3 超過時間上限 / 4 無法進入討伐 / 9 使用者緊急中止 (ABORTED_BY_USER) / 10 daemon 過期 (DAEMON_OUTDATED)。
$ErrorActionPreference = 'Stop'
$runner = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'run_in_session1.ps1'
$script:StartTime = Get-Date

function Invoke-CU([string[]]$Batch) {
  $exitCode = 0
  try {
    $global:LASTEXITCODE = 0
    $out = & $runner -Batch @Batch 2>&1
    if ($null -ne $LASTEXITCODE) { $exitCode = [int]$LASTEXITCODE }
  } catch { $out = "ERROR: $_" }
  $s = ($out -join "`n")
  if ($s -match '(?m)^ERROR:.*ABORTED_BY_USER') {
    Write-Host 'ERROR: ABORTED_BY_USER'
    Exit-Script 9 'ABORTED_BY_USER'
  }
  if ($s -match '(?m)^ERROR:.*DAEMON_OUTDATED' -or $exitCode -eq 3) {
    $msg = ($s -split "`n" | Where-Object { $_ -match '(?m)^ERROR:.*DAEMON_OUTDATED' } | Select-Object -First 1)
    if (-not $msg) { $msg = 'ERROR: DAEMON_OUTDATED' }
    Write-Host $msg
    Exit-Script 10 'DAEMON_OUTDATED'
  }
  return $s
}

function Exit-Script([int]$code, [string]$status) {
  if ($code -notin @(0, 9, 10)) { try { $null = Invoke-CU @("screenshot -Scale 0.5 -Jpeg") } catch {} }
  Write-Host "RESULT: $status"
  exit $code
}

function Get-EmuRects {
  $out = Invoke-CU @("windows")
  $jp = $null; $tw = $null
  foreach ($line in ($out -split "`n")) {
    if ($line -match 'dnplayer\s+\S+\s+\((\d+),(\d+)\)-\((\d+),(\d+)\)') {
      $r = [pscustomobject]@{ L = [int]$Matches[1]; T = [int]$Matches[2]; R = [int]$Matches[3]; B = [int]$Matches[4]; W = ([int]$Matches[3] - [int]$Matches[1]); H = ([int]$Matches[4] - [int]$Matches[2]) }
      if ($line -match '雷電模擬器') { $jp = $r }
      elseif ($line -match '^\s*\*?\s*台\s+') { $tw = $r }
    }
  }
  if (-not $jp -or -not $tw) { Exit-Script 2 "EMU_WINDOWS_NOT_FOUND" }
  return @{ JP = $jp; TW = $tw }
}

function Pt($r, [double]$fx, [double]$fy) {
  return @([int][math]::Round($r.L + $r.W * $fx), [int][math]::Round($r.T + $r.H * $fy))
}
function RectStr($r, [double]$fx, [double]$fy, [double]$fw, [double]$fh) {
  $x = [int][math]::Round($r.L + $r.W * $fx)
  $y = [int][math]::Round($r.T + $r.H * $fy)
  $w = [int][math]::Round($r.W * $fw)
  $h = [int][math]::Round($r.H * $fh)
  return "$x,$y,$w,$h"
}

function Strip-Spaces([string]$s) { return ($s -replace '\s+', '') }

function Read-Tickets($r) {
  $rect = RectStr $r 0.82 0.05 0.16 0.11
  for ($a = 0; $a -lt 2; $a++) {
    $out = Invoke-CU @("ocr -Rect '$rect'")
    $flat = Strip-Spaces $out
    if ($flat -match '(\d+)/12') { return [int]$Matches[1] }
    Start-Sleep -Milliseconds 400
  }
  return -1
}

function Read-Header($r) {
  $rect = RectStr $r 0.04 0.05 0.24 0.10
  return Strip-Spaces (Invoke-CU @("ocr -Rect '$rect'"))
}

$emus = Get-EmuRects
$jp = $emus.JP; $tw = $emus.TW
Write-Host ("JP=({0},{1})-{2}x{3}  TW=({4},{5})-{6}x{7}" -f $jp.L,$jp.T,$jp.W,$jp.H,$tw.L,$tw.T,$tw.W,$tw.H)

$blankPt = Pt $jp 0.45 0.90
$joinPt  = Pt $jp 0.765 0.865
$startPt = Pt $jp 0.853 0.922
$jpTitle = Pt $jp 0.40 0.025
$twTitle = Pt $tw 0.20 0.025

# Ensure JP (master) is focused
$null = Invoke-CU @("click -X $($jpTitle[0]) -Y $($jpTitle[1])", "wait -Ms 250")

for ($round = 1; $round -le $MaxRounds; $round++) {
  if (((Get-Date) - $script:StartTime).TotalMinutes -gt $MaxTotalMinutes) {
    Exit-Script 3 "TOTAL_TIMEOUT"
  }

  # 1. Check current screen / tickets
  $tix = Read-Tickets $jp
  $hdr = Read-Header $tw
  Write-Host "[round $round] JP tickets=$tix, TW header=$hdr"
  if ($tix -eq 0) {
    Write-Host "JP reached 0/12!"
    break
  }

  # If not already on 紀錄 (pre-battle), click 救援参加
  if ($hdr -notmatch '紀錄') {
    $entered = $false
    $rowYs = @(0.24, 0.41, 0.57)
    for ($try = 0; $try -lt $rowYs.Count; $try++) {
      $rp = Pt $jp 0.27 $rowYs[$try]
      $cmds = @(
        "click -X $($rp[0]) -Y $($rp[1])",
        "wait -Ms 350",
        "click -X $($joinPt[0]) -Y $($joinPt[1])",
        "wait -Ms 3000"
      )
      $null = Invoke-CU $cmds
      $hdr2 = Read-Header $tw
      if ($hdr2 -match '紀錄') { $entered = $true; break }
      Write-Host "  join try $($try+1) did not enter pre-battle (TW header=$hdr2)"
    }
    if (-not $entered) {
      # Re-check tickets in case it already became 0
      if ((Read-Tickets $jp) -eq 0) { break }
      Exit-Script 4 "FAILED_TO_ENTER_RESCUE"
    }
  }

  # 2. Start battle
  Write-Host "  starting battle..."
  $null = Invoke-CU @("click -X $($startPt[0]) -Y $($startPt[1])", "wait -Ms 8000")

  # 3. Poll OCR until BOTH JP and TW finish battle
  $t0 = Get-Date
  $jpRect = RectStr $jp 0.35 0.22 0.35 0.62
  $twRect = RectStr $tw 0.26 0.22 0.38 0.68
  $bothDone = $false
  while (((Get-Date) - $t0).TotalSeconds -lt $BattleTimeoutSec) {
    $res = Invoke-CU @("ocr -Rect '$jpRect'", "ocr -Rect '$twRect'")
    $parts = $res -split '### \[2\]'
    $jpTxt = Strip-Spaces $parts[0]
    $twTxt = if ($parts.Count -ge 2) { Strip-Spaces $parts[1] } else { "" }
    $jpFin = ($jpTxt -match '戦闘|終了|50')
    $twFin = ($twTxt -match '戰鬥完成|點選空白|圍獵經驗')
    if ($jpFin -and $twFin) {
      Write-Host ("  both finished in {0:N1}s" -f ((Get-Date) - $t0).TotalSeconds)
      $bothDone = $true
      break
    }
    Start-Sleep -Seconds 3
  }
  if (-not $bothDone) { Exit-Script 3 "BATTLE_TIMEOUT" }

  # 4. Dismiss finish + reward (+ optional level-up) until back on 協助討伐
  $null = Invoke-CU @("click -X $($blankPt[0]) -Y $($blankPt[1])", "wait -Ms 2200", "click -X $($blankPt[0]) -Y $($blankPt[1])", "wait -Ms 3000")
  for ($k = 0; $k -lt 4; $k++) {
    if ((Read-Header $tw) -match '協助討伐') { break }
    $null = Invoke-CU @("click -X $($blankPt[0]) -Y $($blankPt[1])", "wait -Ms 1500")
  }
}

# Verify TW also 0/12 (focus TW briefly so its top-right is unobstructed, then restore JP)
$null = Invoke-CU @("click -X $($twTitle[0]) -Y $($twTitle[1])", "wait -Ms 300")
$twTix = Read-Tickets $tw
$null = Invoke-CU @("click -X $($jpTitle[0]) -Y $($jpTitle[1])", "wait -Ms 300")
$jpTix = Read-Tickets $jp
Write-Host "FINAL tickets: JP=$jpTix/12, TW=$twTix/12"
if ($jpTix -eq 0 -and $twTix -eq 0) {
  Exit-Script 0 "DONE (JP=0/12, TW=0/12)"
} else {
  Exit-Script 4 "INCOMPLETE (JP=$jpTix/12, TW=$twTix/12)"
}
