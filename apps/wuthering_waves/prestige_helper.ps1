<#
.SYNOPSIS
  鳴潮卡牌小遊戲「榮耀之丘」操作輔助（1920x1080，繁中介面）。只負責動作與讀畫面，出牌決策由呼叫者看截圖決定。
.DESCRIPTION
  -WaitTurn <秒>  動作後輪詢，直到又輪到部署（出現「開始戰鬥」）或結算才截圖（配合 battle）
  -Flow <秒>      動作後自動推進：結算→確認→新卡→跳劇情，直到 STATE: WORLD／SETUP（賽前選牌頁）／MAP（決鬥家地圖）／TUTORIAL（詢問跳過教學）／DUEL／UNKNOWN（未知畫面不亂點）／STUCK:<動作>（同畫面點 6 次沒反應）
  -Do 依序執行步驟（逗號或分號分隔），最後截圖＋OCR：
    play:<x>:<格>   手牌（螢幕 x 或 第幾張/共幾張，如 2/4）拖到召喚格 1-6（1-3 前排、4-6 後排）；疊在已有聲骸上＝調諧
    morph:<x>       手牌拖到中央變幻區／核心格
    recycle:<x>     手牌拖到右側重構區（+1 能量）
    recycleb:<格>   場上聲骸拖到重構區
    field:<n>       激鬥重燃：點領域並特召清單第 n 張（一列 4 張）；pick:<n> 只在選牌畫面選第 n 張並確定
    treasure:<格>   激鬥重燃：啟動該格的奇藏；target:<格> 在選目標畫面選我方該格並確認
    battle          按 G 開始戰鬥
    next            點空白處推進提示
    skip            跳過劇情（左上角）
    click:<x>:<y> / key:<k> / wait:<ms> / hover:<x>:<y> / turn:<水平視角 dx> / hold:<鍵>:<ms>（走路）
.EXAMPLE
  prestige_helper.ps1 -Do "play:960:1;wait:800;battle"
#>
param([string]$Do = '', [string]$Out = '', [double]$Scale = 0.5, [int]$SettleMs = 1200, [switch]$NoOcr, [switch]$NoJitter, [switch]$DryRun, [int]$WaitTurn = 0, [int]$Flow = 0, [string]$Agent = 'ww_prestige', [int]$LeaseWaitSec = 100, [switch]$KeepLease)
$ErrorActionPreference = 'Stop'
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Run = Join-Path $Root 'run_in_session1.ps1'
if (-not $Out) { $Out = Join-Path $Root 'screenshots\ww_now.jpg' }
$SlotX = @{ 1 = 398; 2 = 581; 3 = 764; 4 = 1157; 5 = 1340; 6 = 1523 }
$SlotY = 720; $HandY = 1040; $RecX = 1855; $RecY = 538
# --- 擬真抖動：近似常態分布（3 次均勻取平均），-NoJitter 可關閉 ---
function RandN([double]$min, [double]$max) {
  if ($NoJitter -or $max -le $min) { return [int](($min + $max) / 2) }
  $r = ((Get-Random -Minimum 0.0 -Maximum 1.0) + (Get-Random -Minimum 0.0 -Maximum 1.0) + (Get-Random -Minimum 0.0 -Maximum 1.0)) / 3
  [int]($min + $r * ($max - $min))
}
function Jit([int]$v, [int]$r) { $v + (RandN (-$r) $r) }
function Pause([int]$ms) {            # 基準值的 0.85-1.45 倍；約 8% 機率多停一下（像在思考）
  $w = RandN ($ms * 0.85) ($ms * 1.45)
  if (-not $NoJitter -and (Get-Random -Maximum 100) -lt 8) { $w += RandN 400 1300 }
  $b.Add("wait -Ms $w")
}
function Tap([int]$x, [int]$y, [int]$rx = 8, [int]$ry = 6) { $b.Add("click -X $(Jit $x $rx) -Y $(Jit $y $ry)") }
function Press([string]$k) { $b.Add("key_hold -Keys $k -Ms $(RandN 60 140)") }
function Drag([int]$x1, [int]$y1, [int]$x2, [int]$y2) {
  $x1 = Jit $x1 14; $y1 = Jit $y1 10; $x2 = Jit $x2 22; $y2 = Jit $y2 26
  $bow = RandN (-45) 45               # 弧線側偏
  $p = @("$x1,$y1", "$(Jit $x1 6),$($y1 - (RandN 28 52))")
  foreach ($k in 0.35, 0.7) {
    $w = [math]::Sin([math]::PI * $k)
    $p += "$([int]($x1 + ($x2 - $x1) * $k + $bow * $w)),$([int]($y1 + ($y2 - $y1) * $k - [math]::Abs($bow) * $w * 0.5))"
  }
  $p += "$x2,$y2"; $p += "$(Jit $x2 2),$(Jit $y2 2)"
  $b.Add("path -Points '$($p -join ';')' -Steps $(RandN 9 16) -HoldAt 0 -HoldAction 'wait:$(RandN 150 290)'")
}
# 手牌置中排列、間距 195 px（超過 6 張時總寬固定約 974 px、間距壓縮）：接受螢幕 x（960）或「第幾張/共幾張」（2/4，左起 1）
function HandX([string]$s) { if ($s -match '^(\d+)/(\d+)$') { $n = [int]$Matches[2]; $gap = if ($n -gt 6) { 974 / ($n - 1) } else { 195 }; [int](950 + $(if ($n -le 6) { 10 } else { 0 }) + ([int]$Matches[1] - 1 - ($n - 1) / 2) * $gap) } else { [int]$s } }
function PickCard([int]$n) { Tap (614 + 230 * (($n - 1) % 4)) (360 + 320 * [math]::Floor(($n - 1) / 4)); Pause 600; Tap 960 974; Pause 3500 }
$b = New-Object System.Collections.Generic.List[string]
$b.Add('activate -Text Client-Win64-Shipping')
foreach ($st in ($Do -split '[;,]' | Where-Object { $_.Trim() })) {
  $p = $st.Trim() -split ':'
  switch ($p[0]) {
    'play'     { Drag (HandX $p[1]) $HandY $SlotX[[int]$p[2]] $SlotY; Pause 900 }
    'morph'    { Drag (HandX $p[1]) $HandY 960 $SlotY; Pause 900 }
    'recycle'  { Drag (HandX $p[1]) $HandY $RecX $RecY; Pause 900 }
    'recycleb' { Drag $SlotX[[int]$p[1]] $SlotY $RecX $RecY; Pause 900 }
    'pick'     { PickCard ([int]$p[1]) }
    'field'    { Tap 152 892; Pause 1650; PickCard ([int]$p[1]) }
    'treasure' { $x = $SlotX[[int]$p[1]]; Tap $x 700; Pause 900; Tap $x 796; Pause 1650 }
    'target'   { Tap $SlotX[[int]$p[1]] 720; Pause 500; Tap 1138 1008; Pause 1900 }
    'battle'   { Press 'g'; Pause 500 }
    'next'     { Tap 1250 960 60 25; Pause 700 }
    'skip'     { Tap 104 66; Pause 900 }
    'click'    { Tap ([int]$p[1]) ([int]$p[2]); Pause 500 }
    'hover'    { $b.Add("move -X $(Jit ([int]$p[1]) 8) -Y $(Jit ([int]$p[2]) 6)"); Pause 500 }
    'key'      { Press $p[1]; Pause 400; if ($p[1] -eq 'e') { Pause 2600 } }   # 戰術動畫期間 G 不吃
    'look'     { $b.Add("move_rel -X $(Jit ([int]$p[1]) 6) -Y $(Jit ([int]$p[2]) 6)"); Pause 300 }
    'scroll'   { $b.Add("scroll -X $(Jit ([int]$p[1]) 8) -Y $(Jit ([int]$p[2]) 6) -Amount $($p[3])"); Pause 700 }
    'turn'     { $b.Add("move_rel -X $(Jit ([int]$p[1]) 6) -Y 0"); Pause 300 }
    'hold'     { $b.Add("key_hold -Keys $($p[1]) -Ms $(Jit ([int]$p[2]) 25)"); Pause 700 }
    'wait'     { Pause ([int]$p[1]) }
    default    { Write-Output "RESULT: BAD_STEP $st"; exit 1 }
  }
}
$b.Add("wait -Ms $SettleMs")
if (-not $NoOcr) { $b.Add('ocr') }
$b.Add("screenshot -Scale $Scale -Jpeg -Out '$Out'")
if ($DryRun) { $b; exit 0 }
# --- 與其他遊戲共用主螢幕：整段動作持有 Display Lease，結束即釋放；自動戰鬥等待期間也讓出 ---
. (Join-Path $Root 'apps\_common.ps1')
function CU { & $Run -AgentId $Agent -Display primary -Batch @args }
function Take {
  try { [void](Enter-CUScriptSession -RunnerPath $Run -AgentId $Agent -Display primary -WindowQuery 'Client-Win64-Shipping' -RepoRoot $Root -MaxWaitSec $LeaseWaitSec) }
  catch { $m = "$($_.Exception.Message)"; Write-Output "RESULT: $m"; if ($m -match 'ABORTED') { exit 9 } elseif ($m -match 'OUTDATED') { exit 10 } else { exit 11 } }
}
$swLease = [Diagnostics.Stopwatch]::StartNew()
Take
if ($swLease.Elapsed.TotalSeconds -gt 3) { Write-Output ("LEASE_WAIT {0:N0}s" -f $swLease.Elapsed.TotalSeconds) }
try {
if ($WaitTurn -gt 0) {
  $n = $b.Count - 1; if (-not $NoOcr) { $n-- }
  $head = $b.GetRange(0, $n).ToArray()
  $r = (CU @head | Out-String)
  if ($r -match '(?m)^ERROR: (?!ABORTED)(.*)') { Write-Output "RESULT: STEP_FAILED $($Matches[1])"; exit 1 }
  if ($r -match 'ABORTED_BY_USER') { Write-Output 'RESULT: ABORTED_BY_USER'; exit 9 }
  if ($Do -match 'battle') { Exit-CUScriptSession $Run $Agent primary; Start-Sleep -Seconds 17; Take } else { Start-Sleep -Milliseconds 2500 }
  $dl = (Get-Date).AddSeconds($WaitTurn); $seen = 0
  do {
    $r = (CU 'activate -Text Client-Win64-Shipping' 'ocr' | Out-String)
    if ($r -match 'ABORTED_BY_USER') { Write-Output 'RESULT: ABORTED_BY_USER'; exit 9 }
    if ($r -match '可操作空間') { [void](CU "click -X $(Jit 852 6) -Y $(Jit 597 3)" "wait -Ms $(RandN 350 700)" "click -X $(Jit 1260 20) -Y $(Jit 678 5)"); $seen = 0; Exit-CUScriptSession $Run $Agent primary; Start-Sleep -Seconds 17; Take; continue }
    # 對手回合時「開始戰鬥」仍在但沒有 G 鍵提示 → 以獨立的 G 判定輪到我方
    if ($r -match '我方回合') { $seen = 0; Start-Sleep -Milliseconds 400; continue }   # 橫幅期間還不能操作，拖牌會落空
    if ($r -match '開始戰鬥' -and $r -notmatch '對手回合') { $seen++ } else { $seen = 0 }
    if ($seen -ge 3) { break }
    if ($r -notmatch '對手回合' -and $r -match '(?m)^"G"|挑戰成功|挑戰失敗|挑戰結束|平局|點擊空白') { break }
    Start-Sleep -Milliseconds (RandN 500 1100)
  } while ((Get-Date) -lt $dl)
  $b = $b.GetRange($n, $b.Count - $n)
}
if ($Flow -gt 0) {
  $n = $b.Count - 1; if (-not $NoOcr) { $n-- }
  $head = $b.GetRange(0, $n).ToArray(); $tail = $b.GetRange($n, $b.Count - $n)
  $r = (CU @head | Out-String)
  if ($r -match 'ABORTED_BY_USER') { Write-Output 'RESULT: ABORTED_BY_USER'; exit 9 }
  $dl = (Get-Date).AddSeconds($Flow); $state = 'TIMEOUT'; $unk = 0; $duel = 0; $world = 0; $log = @()
  while ((Get-Date) -lt $dl) {
    $r = (CU 'activate -Text Client-Win64-Shipping' 'ocr' | Out-String)
    if ($r -match 'ABORTED_BY_USER') { Write-Output 'RESULT: ABORTED_BY_USER'; exit 9 }
    $b = New-Object System.Collections.Generic.List[string]; $act = ''
    # 劇情畫面：台詞區（y 780-1000、置中）有字，且沒有大世界血量
    $story = $false
    foreach ($m in [regex]::Matches($r, '(?m)^"([^"]+)" @ \((\d+),(\d+)\)')) { $mx = [int]$m.Groups[2].Value; $my = [int]$m.Groups[3].Value; if ($my -gt 790 -and $my -lt 1000 -and $mx -gt 820 -and $mx -lt 1100) { $story = $true } }
    if ($r -match '點擊空白處繼續|獲得戰術|獲得榮光') { $act = 'popup'; Tap 960 1012 60 8 }
    elseif ($r -match '決鬥家搜尋|決鬥家列表') { $state = 'MAP'; break }   # 激鬥重燃：結算後自動回到決鬥家地圖
    elseif ($r -match '是否跳過教學') { $state = 'TUTORIAL'; break }   # 跳過＝1262,678（直接算贏）
    elseif ($r -match '前往決鬥') { $state = 'SETUP'; break }   # 賽前頁：選決鬥家／卡組後按「前往決鬥」1722,1002
    elseif ($r -notmatch '挑戰成功|挑戰失敗|挑戰結束|EXP' -and $r -match '\d{4,5}/\d{4,5}|(?i)Lv\.?90') { $world++; $unk = 0; if ($world -ge 4) { $state = 'WORLD'; break } }   # 轉場瞬間也看得到血條 → 連續多次才算
    elseif ($r -match '開始戰鬥' -and $r -notmatch '對手回合') { $duel++; if ($r -match '(?m)^"G"' -or $duel -ge 2) { $state = 'DUEL'; break } }   # 教學框會蓋住 G → 連 2 次也算
    elseif ($r -match '挑戰結束|挑戰失敗') { $act = 'confirm'; Tap 960 922 }
    elseif ($r -match '挑戰成功') { $act = 'result'; Tap 960 950 40 20 }
    elseif ($r -match '點擊空白|獲得新卡牌') { $act = 'card'; Tap 943 1030 60 8 }
    elseif ($r -match '確認跳過') { $act = 'skip-ok'; Tap 1260 678 }
    elseif ($r -match '\d+%|回合') { $unk = 0 }
    elseif ($story) { $act = 'skip'; Tap 104 66 }
    elseif ($r -match '(?m)^"(?!CU ACTIVE)[^"]{2,}"' -and $r -notmatch '^\s*$') { $unk++; if ($unk -ge 5) { $state = 'UNKNOWN'; break } }
    if ($act) { $log += $act; $unk = 0; $world = 0
      if ($log.Count -ge 7 -and @($log[-7..-1] | Select-Object -Unique).Count -eq 1) { $state = "STUCK:$act"; break }   # 同畫面點 6 次無反應＝結算卡死
       Pause 700; $c = $b.ToArray(); [void](CU @c) } else { Start-Sleep -Milliseconds (RandN 600 1000) }
  }
  Write-Output "STATE: $state  ($($log -join ' > '))"
  $b = $tail
}
$o = CU @b
$txt = $o -join "`n"
if ($txt -match 'ABORTED_BY_USER') { Write-Output 'RESULT: ABORTED_BY_USER'; exit 9 }
if ($txt -match 'DAEMON_OUTDATED') { Write-Output 'RESULT: DAEMON_OUTDATED'; exit 10 }
$o | Where-Object { ($_ -match '^"|ERROR') -and ($_ -notmatch 'CU ACTIVE|特徵碼') }
} finally { if (-not $KeepLease) { Exit-CUScriptSession $Run $Agent primary } }   # -KeepLease：由外層腳本統一釋放，免得每小步都重新排隊
