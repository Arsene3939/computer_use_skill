param([int[]]$Instances = @(0, 2), [string]$ExtraJP = '', [string]$ExtraTW = '', [double]$MaxMinutes = 15, [switch]$NoGift)
# ステラソラ / 星塔旅人：心鏈邀約／ココチャ デート 5/5, per instance via ss_lib (ld input tap + screencap OCR).
# No synchronizer, no mouse, any instance index (server from the installed package) -> run JP and TW at the
# same time with ss_parallel.ps1 (one process per instance).
# Order: the 3 pinned characters (top grid row) -> the designated ones (local\preference.md 「日服：…」「台服：…」,
# or -ExtraJP / -ExtraTW "a,b"). Dated characters show 「デート済み／今日已邀約」 and are skipped.
# Every screen is identified by OCR (confirm modal, place list, story, gift prompt, gift grid, date page).
# Output: REMINDER_LV30 lines for designated characters at Lv >= 30; last line RESULT: DONE|INCOMPLETE|FAILED.
. (Join-Path $PSScriptRoot 'ss_lib.ps1')
SS-Init $Instances

$CountRect = '1000,780,600,100'
$GridRect  = '110,210,480,580'
$Slots     = @(@(185, 300), @(342, 300), @(500, 300))   # top row = pinned characters
$t0 = Get-Date

function Get-Extras([string]$srv) {
  $given = if ($srv -eq 'JP') { $ExtraJP } else { $ExtraTW }
  if ($given) { return @($given -split '[,、，]' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
  $pref = Join-Path $SS_Root 'local\preference.md'
  if (-not (Test-Path $pref)) { return @() }
  $key = if ($srv -eq 'JP') { '日服' } else { '台服' }
  # preference.md may be a single file or point to other local\*.md files; follow those about this app.
  $lines = @(Get-Content $pref -Encoding UTF8)
  foreach ($m in [regex]::Matches(($lines -join "`n"), 'local[\\/]([^\s`"<>|*?]+\.md)')) {
    $f = Join-Path $SS_Root "local\$($m.Groups[1].Value)"
    if ($f -eq $pref -or -not (Test-Path $f)) { continue }
    $sub = @(Get-Content $f -Encoding UTF8)
    if (($sub -join "`n") -match 'apps[\\/]stella_sora') { $lines += $sub }
  }
  foreach ($l in $lines) {
    if ($l -match "^\s*[-*]?\s*$key(?:指定)?[：:]\s*(.+)$") {
      return @($Matches[1] -replace '\*', '' -split '[,、，]' | ForEach-Object { ($_ -replace '[（(].*$', '').Trim() } | Where-Object { $_ })
    }
  }
  return @()
}

function Read-Count([int]$i) {
  $h = SS-Find (SS-Ocr $i $CountRect) '(\d)/5'
  if ($h -and $h.Norm -match '(\d)/5') { return [int]$Matches[1] }
  return -1
}

function Open-DatePage([int]$i) {
  $c = Read-Count $i
  if ($c -ge 0) { return $c }
  for ($k = 0; $k -lt 3; $k++) {
    if (-not (SS-Wait $i '魔王.塔' 1 '1000,780,600,120')) { SS-Tap $i 472 54; Start-Sleep -Milliseconds 1500 }
    if (-not (SS-Wait $i '魔王.塔' 4 '1000,780,600,120')) { SS-Key $i 'KEYCODE_BACK'; Start-Sleep -Milliseconds 1500; continue }
    SS-Tap $i 1304 145
    if (SS-Wait $i 'チャット|通訊|デート|邀約' 10 '100,780,500,80') {
      SS-Tap $i 340 817
      $deadline = (Get-Date).AddSeconds(8)
      do { $c = Read-Count $i; if ($c -ge 0) { return $c } } while ((Get-Date) -lt $deadline)
    }
  }
  return -1
}

function Scroll-Top([int]$i) { for ($k = 0; $k -lt 2; $k++) { SS-Swipe $i 340 300 340 760 300; Start-Sleep -Milliseconds 400 } ; Start-Sleep -Milliseconds 600 }

# Find a name in the grid (exact match after removing spaces; JP variants like 「(水着)」 sit on the line below
# -> prefer the plain one). Scrolls down slowly. Returns the line or $null.
function Find-Name([int]$i, [string]$name) {
  $target = $name -replace '\s', ''
  Scroll-Top $i
  $blind = 0
  for ($s = 0; $s -le 12; $s++) {
    $o = SS-Ocr $i $GridRect
    if ($o.Count -lt 3 -and $blind -lt 4) {
      # grid hidden (overlay after a date?) -> keep the frame for diagnosis, tap blank, retry without scrolling
      $blind++; $s--
      Copy-Item (Join-Path $SS_Pics[$i] "cu_ss_$i.png") (Join-Path $env:TEMP "ss_dates_blind_${i}_$blind.png") -ErrorAction SilentlyContinue
      SS-Log "    grid not visible -> tap blank ($blind)"
      SS-Tap $i 720 860; Start-Sleep -Milliseconds 1500
      if ($blind -eq 2) { Scroll-Top $i }
      continue
    }
    $hits = @($o | Where-Object { $_.Norm -eq $target -and $_.Y -gt 230 -and $_.Y -lt 790 })
    if ($env:SS_DEBUG) { SS-Log ("    scroll $s [$target]: " + (($o | Where-Object { $_.Norm -notmatch '^P[IlO0]' } | ForEach-Object { "$($_.Norm)@$($_.Y)" }) -join ' ')) }
    if ($hits.Count) {
      $plain = $hits | Where-Object { $h = $_; -not ($o | Where-Object { $_.Norm -match '^[（(].*[)）]$' -and [math]::Abs($_.X - $h.X) -lt 40 -and ($_.Y - $h.Y) -gt 0 -and ($_.Y - $h.Y) -lt 35 }) } | Select-Object -First 1
      if ($plain) { return $plain } else { return $hits[0] }
    }
    SS-Swipe $i 340 700 340 480 800; Start-Sleep -Milliseconds 700
  }
  return $null
}

function Read-Lv([object[]]$o) {
  $txt = (($o | Where-Object { $_.Y -gt 200 -and $_.Y -lt 250 -and $_.X -gt 1050 -and $_.X -lt 1200 } | Sort-Object X) | ForEach-Object { $_.Norm }) -join ''
  if ($txt -match '(\d{1,2})$') { return [int]$Matches[1] }
  return -1
}

# One date with the currently selected character. Returns @{Ok; Lv}.
function Do-Date([int]$i, [int]$before) {
  $tag = $SS_Names[$i]
  SS-Tap $i 1118 808
  $gifted = $false; $lv = -1; $lastSkip = [datetime]::MinValue; $unknown = 0
  $deadline = (Get-Date).AddSeconds(75)
  while ((Get-Date) -lt $deadline) {
    $o = SS-Ocr $i
    $count = $o | Where-Object { $_.Y -gt 790 -and $_.X -gt 1200 -and $_.Norm -match '(\d)/5' } | Select-Object -First 1
    if ($count -and $count.Norm -match '(\d)/5' -and -not (SS-Find $o '贈るギフト|本次贈禮|ギフトを贈りますか|要贈送禮物')) {
      $n = [int]$Matches[1]
      if ($n -gt $before) { return @{ Ok = $true; Lv = $lv; Count = $n } }
      if (-not $gifted -and $unknown -lt 2) { $unknown++; Start-Sleep -Milliseconds 800; continue }   # date not started (yet)
      return @{ Ok = $false; Lv = $lv; Count = $n }
    }
    $modal = SS-Find $o '今日は表示しない|今日不再提醒'
    $place = SS-Find $o 'デートの場所を選択|選擇約會地點'
    $grid  = SS-Find $o '贈るギフトを選択|本次贈禮上限'
    $ask   = SS-Find $o 'ギフトを贈りますか|要贈送禮物嗎'
    if ($modal) {
      SS-Log "[$tag]   confirm modal -> check 'not today' + 確認"
      SS-Tap $i $modal.X $modal.Y; Start-Sleep -Milliseconds 500; SS-Tap $i 976 633; Start-Sleep -Milliseconds 1500
    } elseif ($place) {
      SS-Log "[$tag]   place -> first"
      SS-Tap $i 1414 329; Start-Sleep -Milliseconds 2000
    } elseif ($grid -and -not $gifted) {
      $lv = Read-Lv $o
      if ($NoGift) { SS-Log "[$tag]   gift grid (Lv $lv) -> skip gift"; SS-Tap $i 1086 793; $gifted = $true }
      else {
        # row 2, col 1: always a common gold gift (row 1 starts with 1-2 purple character gifts)
        SS-Log "[$tag]   gift grid (Lv $lv) -> row2 col1 + 贈る"
        SS-Tap $i 1006 480; Start-Sleep -Milliseconds 600; SS-Tap $i 1374 793; $gifted = $true; Start-Sleep -Milliseconds 4500
      }
    } elseif ($ask -and -not $gifted) {
      $b = $o | Where-Object { $_.Y -gt 610 -and $_.Y -lt 690 -and $_.X -gt 950 -and $_.X -lt 1300 } | Select-Object -First 1
      SS-Log "[$tag]   gift prompt -> 贈る"
      if ($b) { SS-Tap $i ($b.X + 20) $b.Y } else { SS-Tap $i 1050 648 }
      Start-Sleep -Milliseconds 2000
    } elseif (-not $gifted -and (SS-Find $o '信頼度|默契值') -and ((Get-Date) - $lastSkip).TotalSeconds -gt 4) {
      SS-Log "[$tag]   story -> skip"
      SS-Tap $i 1486 96; $lastSkip = Get-Date; Start-Sleep -Milliseconds 2500
    } else {
      SS-Tap $i 720 860; Start-Sleep -Milliseconds 1200
    }
  }
  SS-Log "[$tag]   date flow timeout"
  return @{ Ok = $false; Lv = $lv; Count = -1 }
}

$results = @{}
$reminders = @()
foreach ($i in $Instances) {
  $tag = $SS_Names[$i]
  $srv = if ($SS_Lang[$i] -eq 'ja') { 'JP' } else { 'TW' }
  $extras = Get-Extras $srv
  SS-Log "[$tag] dates: pinned x3 + extras [$($extras -join ', ')]"
  $lastHead = $null
  $count = Open-DatePage $i
  if ($count -lt 0) { SS-Log "[$tag] FAIL: date page not reached"; $results[$i] = 'FAILED (date page)'; continue }
  SS-Log "[$tag] count $count/5"
  $targets = @(0, 1, 2 | ForEach-Object { @{ Kind = 'pinned'; Slot = $_ } }) + @($extras | ForEach-Object { @{ Kind = 'extra'; Name = $_ } })
  foreach ($t in $targets) {
    if ($count -ge 5) { break }
    if (((Get-Date) - $t0).TotalMinutes -gt $MaxMinutes) { SS-Log "[$tag] max minutes reached"; break }
    if ($t.Kind -eq 'pinned') {
      Scroll-Top $i
      SS-Tap $i $Slots[$t.Slot][0] $Slots[$t.Slot][1]; $label = "pinned #$($t.Slot + 1)"
    } else {
      $hit = Find-Name $i $t.Name
      if (-not $hit) { SS-Log "[$tag] '$($t.Name)' not found in grid"; continue }
      SS-Tap $i $hit.X ($hit.Y - 50); $label = $t.Name
    }
    Start-Sleep -Milliseconds 900
    $o = SS-Ocr $i
    $head = ($o | Where-Object { $_.Y -lt 160 -and $_.X -gt 850 -and $_.X -lt 1200 } | Select-Object -First 1).Norm
    # right after a date the first tap on the grid is often ignored -> the panel still shows the character just dated
    for ($retry = 0; $t.Kind -eq 'pinned' -and $head -and $head -eq $lastHead -and $retry -lt 3; $retry++) {
      Start-Sleep -Milliseconds 1200
      SS-Tap $i $Slots[$t.Slot][0] $Slots[$t.Slot][1]; Start-Sleep -Milliseconds 900
      $o = SS-Ocr $i
      $head = ($o | Where-Object { $_.Y -lt 160 -and $_.X -gt 850 -and $_.X -lt 1200 } | Select-Object -First 1).Norm
    }
    # header OCR may mix simplified/traditional glyphs (希婭 -> 希娅): only skip when no character matches at all
    $shared = if ($head -and $t.Kind -eq 'extra') { @($t.Name.ToCharArray() | Where-Object { $head.Contains([string]$_) }).Count } else { 1 }
    if ($t.Kind -eq 'extra' -and $shared -eq 0) { SS-Log "[$tag] selected '$head' is not '$($t.Name)' -> skip"; continue }
    $btn = $o | Where-Object { $_.Y -gt 770 -and $_.X -gt 950 -and $_.X -lt 1250 } | Select-Object -First 1
    if ($btn -and $btn.Norm -match '済|已邀約') { SS-Log "[$tag] $label ($head): already dated today"; continue }
    SS-Log "[$tag] date $($count + 1)/5: $label ($head)"
    $r = Do-Date $i $count
    $lastHead = $head
    if ($r.Count -ge 0) { $count = [math]::Max($count, $r.Count) }
    SS-Log "[$tag]   -> ok=$($r.Ok) Lv=$($r.Lv) count=$count/5"
    if ($t.Kind -eq 'extra' -and $r.Lv -ge 30) { $reminders += "REMINDER_LV30: [$tag] $($t.Name) Lv$($r.Lv) -> update local\preference.md" }
    if (-not $r.Ok -and $r.Count -lt 0) {
      # unknown state: back to the date page before the next target
      $c = Open-DatePage $i; if ($c -ge 0) { $count = $c }
    }
  }
  $final = Read-Count $i
  if ($final -lt 0) { $final = Open-DatePage $i }
  $results[$i] = "$final/5"
  SS-Log "[$tag] final $final/5"
  # back to the lobby
  # (the date page has no home button: (472,54) does nothing there -> power icon top-right, else Android BACK)
  SS-Tap $i 1522 62
  if (-not (SS-Wait $i '魔王.塔' 6 '1000,780,600,120')) { SS-Key $i 'KEYCODE_BACK'; $null = SS-Wait $i '魔王.塔' 6 '1000,780,600,120' }
}
$reminders | ForEach-Object { Write-Host $_ }
$sum = ($Instances | ForEach-Object { "$($SS_Names[$_])=$($results[$_])" }) -join ', '
if (@($Instances | Where-Object { $results[$_] -notmatch "^5/5" }).Count) { Write-Host "RESULT: INCOMPLETE ($sum)"; exit 1 }
Write-Host "RESULT: DONE ($sum)"
