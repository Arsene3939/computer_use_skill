param(
  [int[]]$Instances = @(0, 2),
  [int]$Last = 12,                 # push normal stages up to 1-<Last>
  [int]$MaxStages = 99,            # stop after this many wins (1 = smoke test)
  [double]$MaxMinutes = 25,        # per instance
  [ValidateSet('water', 'any', 'keep')][string]$Team = 'water',  # first record of that element / first record / leave as is
  [switch]$NoCans                  # never use timed stamina cans
)
# ステラソラ / 星塔旅人：first-clear push of the event's normal battle stages (活動 → 戰鬥關卡/バトル → 普通 1-1..1-<Last>).
# Per instance via ss_lib (ld input tap + screencap OCR), one OCR per loop -> decide the screen -> one action.
# Start from the lobby, stage select, the event page or the stage map. Stamina: 30 per stage; when short, uses ONE
# time-limited can at a time (row 3 must show 剩餘時間/残り時間), never currency. Defeat / unknown screen -> screenshot + stop.
# Last line: RESULT: DONE|INCOMPLETE.
. (Join-Path $PSScriptRoot 'ss_lib.ps1')
Add-Type -AssemblyName System.Drawing
SS-Init $Instances
$Cost = 30
$ContPat = '點選空白|點選任意|點擊空白|タップして|続ける'
$LobbyPat = '魔王.塔'

function Get-Shot([int]$i) { return Join-Path $SS_Pics[$i] "cu_ss_$i.png" }
function Save-Shot([int]$i, [string]$why) {
  $dst = Join-Path $SS_Root ("screenshots\push_event_{0}_{1}_{2}.png" -f $i, $why, (Get-Date -Format 'HHmmss'))
  try { Copy-Item -LiteralPath (Get-Shot $i) $dst -Force; SS-Log "  screenshot: $dst" } catch {}
}
# lines inside a box (1600x900 base) matching a pattern
function Pick([object[]]$o, [string]$pat, [int]$x1, [int]$y1, [int]$x2, [int]$y2) {
  return $o | Where-Object { $_.X -ge $x1 -and $_.X -le $x2 -and $_.Y -ge $y1 -and $_.Y -le $y2 -and $_.Norm -match $pat } | Select-Object -First 1
}
# Element of the main character of the 8 visible record cards, from the badge colour. Returns index 0-7 of the first water card or -1.
function Find-WaterCard([int]$i) {
  $bmp = New-Object System.Drawing.Bitmap (Get-Shot $i)
  try {
    $kx = $bmp.Width / 1600.0; $ky = $bmp.Height / 900.0; $first = -1; $dbg = @()
    for ($c = 0; $c -lt 8; $c++) {
      $cx = 127 + 363 * ($c % 4); $cy = 328 + 386 * [math]::Floor($c / 4); $blue = 0; $n = 0
      for ($dx = -18; $dx -le 18; $dx += 2) { for ($dy = -18; $dy -le 18; $dy += 2) {
        if ([math]::Abs($dx) + [math]::Abs($dy) -gt 18) { continue }
        $p = $bmp.GetPixel([int](($cx + $dx) * $kx), [int](($cy + $dy) * $ky)); $n++
        if ($p.B -gt 170 -and $p.R -lt 120 -and $p.G -gt 110 -and ($p.B - $p.R) -gt 90) { $blue++ }
      } }
      $pct = [int](100 * $blue / $n); $dbg += $pct
      if ($pct -ge 25 -and $first -lt 0) { $first = $c }
    }
    SS-Log "  water badge % per card: $($dbg -join ' ') -> card $($first + 1)"
    return $first
  } finally { $bmp.Dispose() }
}
# Use one time-limited can. $true when stamina was added.
function Use-TimedCan([int]$i) {
  SS-Tap $i 1536 54; Start-Sleep -Milliseconds 2000
  $o = SS-Ocr $i
  $timed = Pick $o '剩餘時間|残り時間' 300 440 1200 600
  $use = Pick $o '^(使用|使う)$' 1000 480 1180 560
  if (-not $timed -or -not $use) { SS-Log '  no time-limited can in row 3 -> not using anything'; Save-Shot $i 'nocan'; SS-Tap $i 1168 127; Start-Sleep -Milliseconds 1200; return $false }
  SS-Log "  timed can: $($timed.Norm)"
  SS-Tap $i $use.X $use.Y; Start-Sleep -Milliseconds 1500
  $o = SS-Ocr $i
  $ok = Pick $o '^(使用|使う)$' 650 600 1000 700
  if (-not $ok -or (SS-Find $o '星之砂|星ノ欠片|兌換|交換')) { SS-Log '  unexpected can dialog -> stop'; Save-Shot $i 'candialog'; return $false }
  SS-Tap $i $ok.X $ok.Y; Start-Sleep -Milliseconds 2000
  SS-Tap $i 800 820; Start-Sleep -Milliseconds 1200
  SS-Tap $i 1168 127; Start-Sleep -Milliseconds 1500
  return $true
}

$res = @{}
foreach ($i in $Instances) {
  $tag = $SS_Names[$i]; $t0 = Get-Date; $wins = 0; $cleared = 0; $cur = 0; $unknown = 0; $swipes = 0; $picks = 0
  $teamDone = ($Team -eq 'keep'); $status = 'TIMEOUT'; $inBattle = $false; $noAuto = 0; $bannerY = @(706, 790, 620); $b = 0; $cans = 0; $won = $false; $fightT = $t0
  while (((Get-Date) - $t0).TotalMinutes -lt $MaxMinutes) {
    $o = SS-Ocr $i
    $known = $true
    $stam = Pick $o '^\d+/\d+$' 1400 25 1530 70
    $st = if ($stam) { [int](($stam.Norm -split '/')[0]) } else { -1 }
    $go = Pick $o '^出(發|発)$' 1087 730 1570 860
    $code = Pick $o '^\d-\d+$' 1087 130 1300 175
    # OCR may merge the label with the badge next to it ("1-10 NEW !!"); the merged centre is already near the card centre
    $cards = @(foreach ($l in $o) {
      if ($l.Y -ge 320 -and $l.Y -le 380 -and $l.Norm -match '^1-(\d{1,2})(\D.*)?$') {
        [pscustomobject]@{ N = [int]$Matches[1]; X = $(if ($Matches[2]) { $l.X } else { $l.X + 45 }) }
      }
    })
    if (SS-Find $o '作戰失敗|作戦失敗|戰鬥失敗|戦闘失敗|敗北') { $status = "DEFEAT at 1-$cur"; Save-Shot $i 'defeat'; break }
    elseif ($cont = SS-Find $o $ContPat) {
      if ($inBattle) {
        $inBattle = $false; $won = $true; $wins++; $cleared = $cur
        SS-Log ("[$tag] 1-$cur cleared ({0:N0}s)" -f ((Get-Date) - $fightT).TotalSeconds)
      }
      SS-Tap $i 800 800; Start-Sleep -Milliseconds 1200
    }
    elseif ($auto = SS-Find $o '自動戰.中|自動戦闘中|オート.*中') { $noAuto = 0; Start-Sleep -Milliseconds 1500 }
    elseif ($inBattle -and (Pick $o '自動戰|自動戦|オート' 1450 140 1600 190)) {
      $noAuto++; if ($noAuto -eq 4) { SS-Log "[$tag] auto battle looks off -> toggle"; SS-Tap $i 1538 140 }
      Start-Sleep -Milliseconds 1500
    }
    elseif (Pick $o '^\d+/100$' 1230 30 1380 75) {                     # record manager
      $c = if ($Team -eq 'water') { Find-WaterCard $i } else { 0 }
      if ($c -lt 0) { $status = 'NO WATER TEAM on first page'; Save-Shot $i 'noteam'; break }
      $picks++; if ($picks -gt 3) { $status = 'TEAM PICK loop'; Save-Shot $i 'pickloop'; break }
      SS-Tap $i (260 + 363 * ($c % 4)) (300 + 386 * [math]::Floor($c / 4)); $teamDone = $true; Start-Sleep -Milliseconds 2500
    }
    elseif ($sel = Pick $o '選擇紀錄|選択' 600 470 1000 530) { SS-Tap $i 800 420; Start-Sleep -Milliseconds 2500 }
    elseif ($start = Pick $o '^(出戰|出戦|出撃|戦闘開始|開始戰鬥)$' 1300 790 1590 870) {
      $chg = Pick $o '更改|変更' 1300 480 1540 540
      if (-not $teamDone -and $chg) { SS-Tap $i $chg.X $chg.Y; Start-Sleep -Milliseconds 2500 }
      else { SS-Log "[$tag] 1-$cur battle start"; SS-Tap $i $start.X $start.Y; $inBattle = $true; $noAuto = 0; $fightT = Get-Date; Start-Sleep -Milliseconds 12000 }
    }
    elseif ($go -and $code) {                                         # stage panel
      $n = [int](($code.Norm -split '-')[1]); $quick = Pick $o '^(快速戰鬥|掃討)$' 1087 730 1570 860
      if ($quick -and $n -ge $Last) { $cleared = $n; $status = 'ok'; break }
      if ($quick) { $cleared = [math]::Max($cleared, $n); SS-Tap $i 80 54; Start-Sleep -Milliseconds 2000 }
      elseif ($n -gt $Last) { $status = 'ok'; $cleared = $Last; break }
      elseif ($st -ge 0 -and $st -lt $Cost) {
        if ($NoCans) { $status = "OUT OF STAMINA before 1-$n ($st)"; break }
        SS-Log "[$tag] stamina $st < $Cost -> timed can"
        if (-not (Use-TimedCan $i)) { $status = "OUT OF STAMINA before 1-$n ($st, no timed can used)"; break }
        $cans++; if ($cans -gt 6) { $status = 'CAN loop'; break }
      }
      else { $cur = $n; $swipes = 0; SS-Log "[$tag] 1-$n (stamina $st)"; SS-Tap $i $go.X $go.Y; Start-Sleep -Milliseconds 2500 }
    }
    elseif ($cards.Count) {                                           # stage map
      if ($cleared -ge $Last) { $status = 'ok'; break }
      if ($wins -ge $MaxStages) { $status = 'ok (MaxStages)'; break }
      $top = $cards | Sort-Object N | Select-Object -Last 1
      $n = $top.N
      if ($n -le $cleared) {
        $swipes++; if ($swipes -gt 4) { $status = "next stage after 1-$n not found/locked"; Save-Shot $i 'nonext'; break }
        SS-Swipe $i 1200 640 500 640 900; Start-Sleep -Milliseconds 1500
      } else { SS-Tap $i $top.X 440; Start-Sleep -Milliseconds 1800 }
    }
    elseif ($bt = Pick $o '戰鬥關卡|バトル' 1300 790 1600 870) {       # event page
      if (SS-Find $o '已結束|終了しました') { $status = 'EVENT BATTLES ENDED'; Save-Shot $i 'ended'; break }
      SS-Tap $i 1440 770; Start-Sleep -Milliseconds 3500
    }
    elseif (Pick $o $LobbyPat 1000 780 1600 900) { SS-Log "[$tag] lobby -> stage select"; SS-Tap $i 1459 830; Start-Sleep -Milliseconds 3000 }
    elseif (Pick $o '懸賞試煉|素材調達' 1130 160 1400 280) {          # stage select: try each event banner
      if ($b -ge $bannerY.Count) { $status = 'NO EVENT BANNER with battle stages'; Save-Shot $i 'nobanner'; break }
      SS-Log "[$tag] try banner y=$($bannerY[$b])"; SS-Tap $i 150 $bannerY[$b]; $b++; Start-Sleep -Milliseconds 5000
      $o2 = SS-Ocr $i
      if (-not (Pick $o2 '戰鬥關卡|バトル' 1300 790 1600 870) -and -not (Pick $o2 '懸賞試煉|素材調達' 1130 160 1400 280)) { SS-Tap $i 80 54; Start-Sleep -Milliseconds 3000 }
    }
    elseif ($skip = Pick $o '^(SKIP|スキップ|跳過)$' 1200 20 1600 140) { SS-Log "[$tag] skip story"; SS-Tap $i $skip.X $skip.Y; Start-Sleep -Milliseconds 1500 }
    else { $known = $false }

    if ($known) { $unknown = 0 } else {
      # loading, battle cut-ins and the victory pose have no usable text; only give up when it lasts
      $unknown++; $limit = if ($inBattle) { 60 } else { 15 }
      if ($unknown % 10 -eq 0) { SS-Log "[$tag] waiting ($unknown): $((($o | Select-Object -First 6) | ForEach-Object { $_.Norm }) -join ' | ')" }
      if ($unknown -ge $limit) { $status = "UNKNOWN SCREEN (1-$cur)"; Save-Shot $i 'unknown'; break }
      Start-Sleep -Milliseconds 1500
    }
  }
  $res[$i] = "$status cleared=1-$cleared wins=$wins cans=$cans stamina=$st"
  SS-Log ("[$tag] {0} ({1:N1} min)" -f $res[$i], ((Get-Date) - $t0).TotalMinutes)
}
$sum = ($Instances | ForEach-Object { "$($SS_Names[$_]): $($res[$_])" }) -join '; '
if (@($Instances | Where-Object { $res[$_] -notmatch '^ok' }).Count) { Write-Host "RESULT: INCOMPLETE ($sum)"; exit 1 }
Write-Host "RESULT: DONE ($sum)"