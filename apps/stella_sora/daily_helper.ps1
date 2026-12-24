param(
  [ValidateSet('commissions', 'procurement', 'friends', 'shop', 'support', 'tower', 'tasks', 'pre_stamina', 'post_rescue', 'close_emus', 'lobby', 'one_date')]
  [string]$Step = 'pre_stamina',
  [int[]]$Instances = @(0, 2)
)

# ステラソラ / 星塔旅人：daily fixed steps, per instance, every action gated on OCR of an Android screencap.
#   - Input: `ld -s <i> input tap` (no mouse; works with the synchronizer on, off or broken; windows may overlap).
#   - Each step starts by returning to the lobby, waits for its page title before acting, dismisses
#     popups until the page anchor is back, and verifies the lobby again at the end.
#   - Instances run one after another (0 = JP, 1 = TW); any failure is reported and the script exits 1.
# Usage:
#   .\daily_helper.ps1 -Step pre_stamina      # commissions -> procurement -> friends
#   .\daily_helper.ps1 -Step post_rescue      # shop -> support -> tower -> tasks
#   .\daily_helper.ps1 -Step close_emus       # ldconsole quit both instances, verify processes are gone
#   .\daily_helper.ps1 -Step tower -Instances 2   # one step on one server (2 = TW)
#   one_date (legacy, mouse + synchronizer) -> daily_helper_legacy.ps1
if ($Step -eq 'one_date') { & (Join-Path $PSScriptRoot 'daily_helper_legacy.ps1') -Step one_date; exit $LASTEXITCODE }

. (Join-Path $PSScriptRoot 'ss_lib.ps1')

$LobbyPat  = '魔王.塔'
$LobbyRect = '1000,780,600,120'
$TitleRect = '0,0,650,110'
# reward / "tap to close" overlays (keep narrow: pages themselves contain words like 獲得)
$PopupPat  = '獲得アイテム|獲得道具|アイテム獲得|獲得物品|タップして|タップで|點擊空白|点击空白|空白處|空白处|TAPTO'
$ClaimPat  = '一括受取|快速領取|一鍵領取|全部領取'
$script:Failures = New-Object Collections.Generic.List[string]

function Tag([int]$i) { return $SS_Names[$i] }
function Fail([int]$i, [string]$what) { SS-Log "  [$(Tag $i)] FAIL: $what"; $script:Failures.Add("$(Tag $i) $what") }

function Test-Lobby([int]$i, [double]$timeout = 0) { return [bool](SS-Wait $i $LobbyPat $timeout $LobbyRect) }

# Back to the lobby: tap the page's home button, else Android BACK; verify by OCR.
$TowerPat  = '昇降機|升梯|魔王モ|魔王模式'
$TowerRect = '500,760,1100,140'
function Go-Lobby([int]$i, [double[]]$homePt = @(475, 50), [double]$timeout = 10) {
  if (Test-Lobby $i) { return $true }
  for ($k = 0; $k -lt 3; $k++) {
    # the tower (家園) has its home button further left and reloads the lobby slowly
    if (SS-Has $i $TowerPat $TowerRect @(1, 2)) { SS-Tap $i 179 48; if (Test-Lobby $i 25) { return $true } }
    else { SS-Tap $i $homePt[0] $homePt[1]; if (Test-Lobby $i $timeout) { return $true } }
    SS-Log "  [$(Tag $i)] not in lobby yet -> Android BACK (try $($k + 1))"
    SS-Key $i 'KEYCODE_BACK'
    if (Test-Lobby $i 5) { return $true }
  }
  return $false
}

# Dismiss popups (tap $blank) until $anchor is visible and no popup text is left.
function Settle([int]$i, [string]$anchor, [double[]]$blank, [double]$timeout = 15) {
  $deadline = (Get-Date).AddSeconds($timeout)
  do {
    $o = SS-Ocr $i
    $pop = SS-Find $o $PopupPat
    if ((SS-Find $o $anchor) -and -not $pop) { return $true }
    SS-Tap $i $blank[0] $blank[1]
    Start-Sleep -Milliseconds 700
  } while ((Get-Date) -lt $deadline)
  return $false
}

# Open a page from the lobby and wait for its title.
function Open-Page([int]$i, [double[]]$icon, [string]$titlePat, [double]$timeout = 12, [string]$rect = $TitleRect, [double]$scale = 1) {
  if (-not (Go-Lobby $i)) { Fail $i 'could not reach lobby'; return $false }
  for ($k = 0; $k -lt 2; $k++) {
    SS-Tap $i $icon[0] $icon[1]
    if (SS-Wait $i $titlePat $timeout $rect $scale) { return $true }
    if (-not (Test-Lobby $i)) { break }   # moved somewhere unexpected: do not tap again
  }
  Fail $i "page '$titlePat' did not open"
  return $false
}

# Tap a claim-all button while one is shown (max $max times), settling popups after each tap.
function Claim-All([int]$i, [string]$anchor, [double[]]$blank, [string]$rect = '', [int]$max = 2) {
  $n = 0
  for ($k = 0; $k -lt $max; $k++) {
    $b = if ($rect) { SS-Has $i $ClaimPat $rect } else { SS-Has $i $ClaimPat '0,0,1600,900' @(1, 2) }
    if (-not $b) { break }
    SS-Tap $i $b.X $b.Y; $n++
    Start-Sleep -Milliseconds 900
    if (-not (Settle $i $anchor $blank)) { Fail $i "popup after claim did not close ($anchor)"; break }
  }
  return $n
}

# ------------------------------------------------------------------ steps
function Do-Commissions([int]$i) {
  SS-Log "[$(Tag $i)] commissions (依頼/委託)"
  $anchor = '依頼|委託'
  if (-not (Open-Page $i @(1520, 145) $anchor)) { return }
  $claims = 0; $deadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $deadline) {
    $o = SS-Ocr $i
    $skip = $o | Where-Object { $_.Norm -match 'スキップ|跳過|SKIP' -and $_.Y -lt 200 } | Select-Object -First 1
    $again = SS-Find $o '再受注|再次派遣'
    $claim = SS-Find $o $ClaimPat
    if ($skip) { SS-Log '  bonus dialogue -> skip'; SS-Tap $i $skip.X $skip.Y }
    elseif ($again) { SS-Log '  re-dispatch'; SS-Tap $i $again.X $again.Y; Start-Sleep -Milliseconds 1500 }
    # 「受注上限 4/4」 is shown even while finished commissions wait to be claimed -> always press claim-all once first
    elseif ($claim -and (SS-Find $o $anchor) -and $claims -lt 1) { SS-Log '  claim all'; SS-Tap $i $claim.X $claim.Y; $claims++; Start-Sleep -Milliseconds 2500 }
    elseif ((SS-Find $o '上限') -and (SS-Find $o $anchor) -and -not (SS-Find $o $PopupPat)) { SS-Log '  all commissions dispatched'; break }
    elseif ($claim -and (SS-Find $o $anchor) -and $claims -lt 2) { SS-Log '  claim all'; SS-Tap $i $claim.X $claim.Y; $claims++; Start-Sleep -Milliseconds 1500 }
    elseif ($claim -and (SS-Find $o $anchor)) { Fail $i 'commissions: nothing to claim but slots not full'; break }
    else { SS-Tap $i 800 885; Start-Sleep -Milliseconds 800 }
  }
  if ((Get-Date) -ge $deadline) { Fail $i 'commissions: timeout' }
  if (-not (Go-Lobby $i)) { Fail $i 'commissions: could not return to lobby' }
}

function Do-DailyGift([int]$i, [string]$name, [double[]]$icon, [string]$anchor, [double[]]$giftPt) {
  # shop / procurement: free daily gift at the bottom-left, label turns into 受取済み / 已領取
  SS-Log "[$(Tag $i)] $name"
  if (-not (Open-Page $i $icon $anchor)) { return }
  $doneRect = '0,740,330,160'
  if (SS-Has $i '受取済|已領取' $doneRect) { SS-Log '  already claimed' }
  else {
    SS-Tap $i $giftPt[0] $giftPt[1]
    Start-Sleep -Milliseconds 1200
    if (-not (Settle $i $anchor @(800, 40))) { Fail $i "$name popup did not close" }
    if (SS-Has $i '受取済|已領取' $doneRect) { SS-Log '  claimed' } else { Fail $i "$name gift not confirmed (no 受取済/已領取)" }
  }
  if (-not (Go-Lobby $i)) { Fail $i "$name could not return to lobby" }
}

function Do-Procurement([int]$i) { Do-DailyGift $i 'procurement (調達/採購)' @(1412, 145) '調達|採購' @(100, 770) }
function Do-Shop([int]$i) { Do-DailyGift $i 'shop (ショップ/商城)' @(179, 185) 'ショップ|商城' @(90, 790) }

function Do-Friends([int]$i) {
  SS-Log "[$(Tag $i)] friends (フレンド/好友)"
  $anchor = 'フレンド|好友'
  if (-not (Open-Page $i @(1362, 50) $anchor)) { return }
  $tab = SS-TapText $i 'フレンドリスト|好友清單' 5
  if (-not $tab) { Fail $i 'friends: list tab not found'; Go-Lobby $i | Out-Null; return }
  Start-Sleep -Milliseconds 1500
  foreach ($pat in @('一括受取|快速獲得', '一括贈る|快速贈送')) {
    $b = SS-Find (SS-Ocr $i) $pat
    if ($b) {
      SS-Tap $i $b.X $b.Y; SS-Log "  tapped $($b.Norm)"; Start-Sleep -Milliseconds 1200
      if (-not (Settle $i $anchor @(800, 40))) { Fail $i "friends popup after $($b.Norm) did not close" }
    } else { SS-Log "  no '$pat' button (empty list?)" }
  }
  if (-not (Go-Lobby $i)) { Fail $i 'friends: could not return to lobby' }
}

function Do-Support([int]$i) {
  SS-Log "[$(Tag $i)] support (事業支援/基金)"
  $anchor = '事業支援|創業|基金'
  if (-not (Open-Page $i @(280, 185) $anchor)) { return }
  if (SS-Wait $i '事業支援を解放' 0) { Fail $i 'support: season cover (事業支援を解放) - unlock it manually once'; Go-Lobby $i | Out-Null; return }
  $n = 0
  # claiming goals can level the support up -> an overlay / tab switch hides the sub-tabs (2026-12-15):
  # on a miss, tap blank, re-open the goals tab and retry
  function Tap-SupportTab([string]$pat, [bool]$goals) {
    for ($r = 0; $r -lt 3; $r++) {
      $t = SS-TapText $i $pat 4
      if ($t) { return $t }
      SS-Tap $i 800 40; Start-Sleep -Milliseconds 1000
      if ($goals) { SS-TapText $i '事業目標|營業目標' 3 | Out-Null; Start-Sleep -Milliseconds 800 }
    }
    return $null
  }
  SS-TapText $i '事業目標|營業目標' 4 | Out-Null; Start-Sleep -Milliseconds 800
  foreach ($sub in @('本日の目標|今日目標', '今週の目標|本週營業目標|本週')) {
    $t = Tap-SupportTab $sub $true
    if (-not $t) { Fail $i "support: tab '$sub' not found"; continue }
    Start-Sleep -Milliseconds 800
    $n += Claim-All $i $anchor @(800, 40)
  }
  $t = Tap-SupportTab '補助物資|基金補貼' $false
  if ($t) { Start-Sleep -Milliseconds 800; $n += Claim-All $i $anchor @(800, 40) } else { Fail $i 'support: 補助物資 tab not found' }
  SS-Log "  claim taps: $n"
  if (-not (Go-Lobby $i)) { Fail $i 'support: could not return to lobby' }
}

function Do-Tower([int]$i) {
  SS-Log "[$(Tag $i)] tower (魔王ノ塔)"
  $towerPat = '昇降機|升梯|魔王モ|魔王模式|訪問|出巡'
  $barRect = '500,760,1100,140'
  # the tower scene loads slowly (10-15 s), wait for its bottom bar
  if (-not (Open-Page $i @(1142, 810) $towerPat 40 $barRect 2)) { return }
  Start-Sleep -Milliseconds 1500
  $gift = (SS-Ocr $i) | Where-Object { $_.Norm -match '贈り物|饋贈|受取|領取' -and $_.Y -gt 550 -and $_.Y -lt 760 -and $_.X -gt 550 -and $_.X -lt 1050 } | Select-Object -First 1
  if ($gift) { SS-Log "  gift: $($gift.Norm)"; SS-Tap $i $gift.X $gift.Y }
  else { SS-Log '  no gift text -> tap usual gift spot'; SS-Tap $i 796 645 }
  Start-Sleep -Milliseconds 1500
  if (-not (Settle $i $towerPat @(300, 200))) { Fail $i 'tower: gift popup did not close' }
  SS-Log '  pat (hand icon)'
  SS-Tap $i 1504 568
  Start-Sleep -Milliseconds 2000
  if (-not (Settle $i $towerPat @(300, 200))) { Fail $i 'tower: pat popup did not close' }
  if (-not (Go-Lobby $i @(179, 48) 20)) { Fail $i 'tower: could not return to lobby' }
}

function Do-Tasks([int]$i) {
  SS-Log "[$(Tag $i)] tasks (任務 日課+週間)"
  $anchor = '任務'
  if (-not (Open-Page $i @(1194, 145) $anchor)) { return }
  # left, just below the reward band: bottom blank would switch the tab back, and (450,393) hits the
  # first reward icon when the row is wide (7 items) -> opens an item tooltip instead of closing
  $blank = @(300, 640)
  foreach ($tab in @(@{ Name = 'daily'; Pat = '日課|今日事務'; Pt = @(690, 830) }, @{ Name = 'weekly'; Pat = '週間課題|每週事務'; Pt = @(930, 830) })) {
    $t = SS-Find (SS-Ocr $i '300,790,1000,90' 2) $tab.Pat
    if ($t) { SS-Tap $i $t.X 830 } else { SS-Tap $i $tab.Pt[0] $tab.Pt[1] }
    Start-Sleep -Milliseconds 1200
    $n = Claim-All $i $anchor $blank '1200,680,400,120' 1
    # progress chests (top-right 受取 / 領取) are not included in claim-all
    SS-Tap $i 1432 81
    Start-Sleep -Milliseconds 1200
    if (-not (Settle $i $anchor $blank)) { Fail $i "tasks: popup after $($tab.Name) chest did not close" }
    $p = (SS-Has $i '^\d+$' '760,80,140,70').Norm
    SS-Log "  $($tab.Name): claim-all taps=$n, progress=$p"
  }
  if (-not (Go-Lobby $i)) { Fail $i 'tasks: could not return to lobby' }
}

function Do-CloseEmus([int[]]$which) {
  SS-Log '[all] close emulators (ldconsole quit)'
  foreach ($i in $which) { $null = SS-Ld "ldconsole.exe quit --index $i" }
  $deadline = (Get-Date).AddSeconds(45)
  do {
    Start-Sleep -Seconds 2
    $l = SS-List
    $alive = @($which | Where-Object { $l.ContainsKey($_) -and $l[$_].Pid -gt 0 })
  } while ($alive.Count -and (Get-Date) -lt $deadline)
  # quitall would also stop instances that are not ours (e.g. another agent's instance) -> only when none run
  $others = @($l.Keys | Where-Object { $which -notcontains $_ -and $l[$_].Pid -gt 0 })
  if ($alive.Count -and $others.Count) { SS-Log "  still running: $($alive -join ',') (no quitall: other instances $($others -join ',') are running)" }
  elseif ($alive.Count) {
    SS-Log "  still running: $($alive -join ',') -> quitall"
    $null = SS-Ld 'ldconsole.exe quitall'
    Start-Sleep -Seconds 5
    $l = SS-List
    $alive = @($which | Where-Object { $l.ContainsKey($_) -and $l[$_].Pid -gt 0 })
  }
  if ($alive.Count) { $script:Failures.Add("close_emus: still running $($alive -join ',')") }
  else { SS-Log '  all closed' }
}

# ------------------------------------------------------------------ main
if ($Step -eq 'close_emus') { SS-Init @(); Do-CloseEmus $Instances }
else {
  SS-Init $Instances
  $plan = switch ($Step) {
    'pre_stamina' { @('Do-Commissions', 'Do-Procurement', 'Do-Friends') }
    'post_rescue' { @('Do-Shop', 'Do-Support', 'Do-Tower', 'Do-Tasks') }
    'lobby'       { @('Go-Lobby') }
    default       { @('Do-' + (Get-Culture).TextInfo.ToTitleCase($Step)) }
  }
  foreach ($fn in $plan) {
    foreach ($i in $Instances) {
      if ($fn -eq 'Go-Lobby') { if (-not (Go-Lobby $i)) { Fail $i 'lobby not reached' } else { SS-Log "[$(Tag $i)] in lobby" } }
      else { & $fn $i }
    }
  }
}

if ($Failures.Count) {
  Write-Host "RESULT: FAILED ($Step) - $($Failures -join '; ')"
  exit 1
}
Write-Host "RESULT: DONE ($Step)"
