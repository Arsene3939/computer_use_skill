param(
  [int]$MaxRounds = 1,
  [int]$MaxCombatChunks = 14,
  # 目前畫面停在「獲得」結算頁：先按「挑戦を続ける」再開始
  [switch]$StartWithRetry,
  # 已通關、人在場內：跳過開戰與戰鬥，直接找古樹
  [switch]$RewardOnly,
  # 走到古樹、打開領獎窗即停，不領取
  [switch]$OpenOnly,
  # 最後一輪領完停在結算頁，不離開秘境
  [switch]$StayInDomain,
  # 進場朝向（度，0=北、90=東）：啟動裝置與古樹都在這個方向
  [double]$TreeHeading = 90,
  # 補血角色位置
  [string]$HealSlot = '4',
  [int]$MaxTotalMinutes = 25,
  [string]$Display = '1',
  [string]$AgentId = 'genshin'
)
# 原神秘境多輪：開啟裝置 → 輸出循環（定時切補血）→ 找古樹 → 濃縮樹脂領獎 → 繼續挑戰。
# 前提：1920x1080、日文介面、已在秘境內。只會用濃縮樹脂領獎，絕不點原石。
# 最後一行 RESULT，exit：0 完成／2 找不到古樹／3 遊戲未執行／4 開戰失敗／5 逾時／7 領獎無法確認／
#   8 戰鬥未確認結束／9 使用者中止／10 daemon 過期／11 Display Lease／12 戰敗／13 沒有濃縮樹脂
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$ErrorActionPreference = 'Stop'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$runner = Join-Path $root 'run_in_session1.ps1'
. (Join-Path $root 'apps\_common.ps1')
. (Join-Path $PSScriptRoot 'gi_vision.ps1')
$rng = [Random]::new()
$t0 = Get-Date
$leased = $false

# ---------- 擬真抖動 ----------
function JMs([int]$a, [int]$b) {
  $v = $a + ($b - $a) * (($rng.NextDouble() + $rng.NextDouble() + $rng.NextDouble()) / 3)
  if ($rng.Next(14) -eq 0) { $v += $rng.Next(60, 220) }
  [int]$v
}
function J([int]$a, [int]$b) { "wait -Ms $(JMs $a $b)" }
function K([string]$k, [int]$ms = 0) { if ($ms -le 0) { $ms = $rng.Next(45, 110) }; "key_hold -Keys $k -Ms $ms" }
function Atk([int]$n) { for ($i = 0; $i -lt $n; $i++) { "click -X $($L + 960 + $rng.Next(-22, 23)) -Y $($T + 540 + $rng.Next(-18, 19))"; J 110 230 } }
function ClickNear([int]$x, [int]$y) { "click -X $($x + $rng.Next(-14, 15)) -Y $($y + $rng.Next(-6, 7))" }

# ---------- 基礎 ----------
function Quit([int]$code, [string]$msg) {
  if ($leased -and $code -notin 0, 3, 9, 10, 11) { try { $o = Run @('screenshot -Scale 0.5 -Jpeg -NoGrid'); [regex]::Match($o, '\S+\.jpg').Value } catch {} }
  if ($leased) { Exit-CUScriptSession $runner $AgentId $Display }
  "total $([math]::Round(((Get-Date) - $t0).TotalSeconds))s"
  "RESULT: $msg"
  exit $code
}
function Run([string[]]$b) {
  if (-not (Get-Process GenshinImpact -ErrorAction SilentlyContinue)) { Quit 3 'GAME_NOT_RUNNING' | Out-Host; exit 3 }
  if (((Get-Date) - $t0).TotalMinutes -gt $MaxTotalMinutes) { Write-Host 'RESULT: TOTAL_TIMEOUT'; Exit-CUScriptSession $runner $AgentId $Display; exit 5 }
  try {
    if ($script:leased) { Renew-CUScriptSession $runner $AgentId $Display 90 20 }
    $o = Invoke-CUBatch $runner (Add-CUAutoActivate $b 'GenshinImpact') $root 2 $Display $AgentId
  } catch {
    $m = "$_"; $c = if ($m -like '*ABORTED*') { 9 } elseif ($m -like '*OUTDATED*') { 10 } else { 11 }
    Exit-CUScriptSession $runner $AgentId $Display; Write-Host "RESULT: $m"; exit $c
  }
  if ($o -match '(?m)^ERROR.*') { Write-Host "  $($Matches[0])" }
  $o
}
function Lines([string]$o) {
  foreach ($m in [regex]::Matches($o, '(?m)"(.*)" @ \((-?\d+),(-?\d+)\)')) {
    [pscustomobject]@{ T = ($m.Groups[1].Value -replace '\s', ''); X = [int]$m.Groups[2].Value; Y = [int]$m.Groups[3].Value }
  }
}
function Ocr { @(Lines (Run @('ocr -Lang ja'))) }
function Has($ls, [string]$re) { [bool](@($ls | Where-Object { $_.T -match $re }).Count) }
function PromptText { $ls = @(Lines (Run @("ocr -Lang ja -Rect '$($L+960),$($T+387),700,400'"))); ($ls.T -join '|') }
function Shot([string]$extra) {
  $o = Run @("screenshot $extra -NoGrid"); [regex]::Match($o, '[A-Za-z]:\\\S+\.(png|jpg)').Value
}

# ---------- 朝向 ----------
function Get-Heading {
  $p = Shot "-Rect '$($L+60),$T,230,240'"; $h = [GIVision]::Heading($p, 60, 0); Remove-Item $p -ErrorAction SilentlyContinue; $h
}
function Face([double]$target) {
  for ($i = 0; $i -lt 6; $i++) {
    $null = Run @((K 'w' $rng.Next(170, 230)), (J 380 520))   # 輕按 W：角色轉向鏡頭方向，箭頭即為鏡頭角度
    $h = Get-Heading
    if ($h -lt 0) { continue }
    $d = (($target - $h + 540) % 360) - 180
    Write-Host "  [face] heading=$h diff=$([math]::Round($d))"
    if ([math]::Abs($d) -le 4) { return $true }
    $u = [int]($d * 29.5)
    $null = Run @("move_rel -X $u -Y $($rng.Next(-6, 7)) -Steps $([math]::Max(6, [int]([math]::Abs($u) / 80) + $rng.Next(0, 5)))", (J 350 500))
  }
  return $false
}

# ---------- 開戰 ----------
function Start-Fight {
  $ls = Ocr
  if (Has $ls '任意位置を') { $null = Run @((ClickNear ($L + 960) ($T + 800)), (J 1500 2000)) }
  # 提示範圍只有 2~3 小步寬；走過頭就用 S 退回來找
  $walk = @('W') + @('w') * 8 + @('s') * 14 + @('')
  foreach ($s in $walk) {
    if ((PromptText) -match '起動') { $null = Run @((K 'f'), (J 1100 1500)); return $true }
    if (-not $s) { break }
    $ms = if ($s -ceq 'W') { $rng.Next(1400, 1520) } else { $rng.Next(210, 270) }
    $null = Run @((K $s.ToLower() $ms), (J 280 380))
  }
  return $false
}

# ---------- 戰鬥 ----------
function FightState {
  $ls = Ocr
  if (Has $ls '挑戦クリア|自動的に終了') { return 'clear' }
  if (Has $ls '挑戦失敗|復活') { return 'lost' }
  $m = @($ls | Where-Object { $_.T -match '倒した魔物.*?(\d+)/(\d+)' })
  if ($m) { return ($m[0].T -replace '.*?(\d+/\d+).*', '$1') }
  'unknown'
}
function Fight {
  $prev = ''; $same = 0
  for ($c = 1; $c -le $MaxCombatChunks; $c++) {
    $parts = @(
      , (@((K $HealSlot), (J 380 560), (K 'e'), (J 650 900), (K '2'), (J 380 560), (K 'e'), (J 600 850)) + $(if ($c % 2) { @((K 'q'), (J 1500 1900)) }))
      , @((K '3'), (J 380 560), (K 'e'), (J 500 750), (K 'q'), (J 1300 1700))
      , (@((K '1'), (J 380 560), (K 'e'), (J 450 700), (K 'q'), (J 1300 1800)) + @(Atk $rng.Next(8, 12)) + @((K 'e'), (J 300 500)) + @(Atk $rng.Next(4, 7)))
    )
    foreach ($p in $parts) {
      $null = Run $p; $st = FightState
      if ($st -eq 'clear') { Write-Host "  [fight] chunk $c clear"; return 'clear' }
      if ($st -eq 'lost') { return 'lost' }
    }
    Write-Host "  [fight] chunk $c $st"
    if ($st -ne 'unknown') { if ($st -eq $prev) { $same++ } else { $same = 0; $prev = $st } }
    if ($same -ge 2) {   # 進度停滯：敵人可能在攻擊範圍外 → 轉個方向前進
      $null = Run @("move_rel -X $($rng.Next(2300, 3000)) -Y 0 -Steps 30", (J 300 450), (K 'w' $rng.Next(900, 1300))); $same = 0
    }
  }
  'timeout'
}

# ---------- 找古樹 ----------
function Go-Tree {
  $null = Run @((J 2600 3300))   # 等「挑戦クリア」橫幅與演出退場
  if (-not (Face $TreeHeading)) { Write-Host '  [nav] heading not converged' }
  for ($i = 1; $i -le 8; $i++) {   # 面向樹橫移到正中
    $p = Shot '-Scale 0.5 -Jpeg'; $r = [GIVision]::TreeX($p); Remove-Item $p -ErrorAction SilentlyContinue
    Write-Host ("  [nav] tree x={0:0} strength={1:0.00}" -f $r[0], $r[1])
    if ($r[1] -lt 0.12) { break }
    $dx = $r[0] - 960
    if ([math]::Abs($dx) -lt 70) { break }
    $ms = [int][math]::Min(1500, [math]::Max(140, [math]::Abs($dx) * 2.2))
    $null = Run @((K $(if ($dx -gt 0) { 'd' } else { 'a' }) $ms), (J 350 500))
  }
  $null = Face $TreeHeading
  $side = 'd'
  for ($i = 1; $i -le 34; $i++) {
    if ((PromptText) -match '報酬') {
      $null = Run @((K 'f'), (J 1300 1700))
      if (Has (Ocr) '石化古樹') { Write-Host "  [nav] opened after $i steps"; return $true }
    }
    if ($i -gt 20 -and $i % 4 -eq 0) { $null = Run @((K $side $rng.Next(200, 420)), (J 200 300)); $side = if ($side -eq 'd') { 'a' } else { 'd' } }
    $null = Run @((K 'w' $(if ($i -le 5) { $rng.Next(850, 1050) } else { $rng.Next(330, 430) })), (J 180 300))
  }
  $false
}

# ---------- 領獎 ----------
function Claim {
  $ls = Ocr
  # 領獎窗頂列數字（實測 x≈1258）＝目前濃縮樹脂數
  $bn = @($ls | Where-Object { $_.T -match '^\d$' -and [math]::Abs($_.X - $L - 1258) -lt 40 -and $_.Y -lt $T + 80 })
  $before = if ($bn) { [int]$bn[0].T } else { -1 }
  $row = @($ls | Where-Object { $_.T -match '濃縮樹脂を1個消費' })
  if (-not $row) { return 'none' }
  $btn = @($ls | Where-Object { $_.T -eq '使う' -and [math]::Abs($_.Y - $row[0].Y) -le 25 })
  # 同列找不到按鈕就不點；原石那列的 y 差約 110，不會誤中
  if ($btn.Count -ne 1 -or @($ls | Where-Object { $_.T -match '原石' -and [math]::Abs($_.Y - $btn[0].Y) -le 45 })) { return 'nobutton' }
  $null = Run @((J 350 800), (ClickNear $btn[0].X $btn[0].Y), (J 2500 3200))
  for ($i = 0; $i -lt 6; $i++) {
    $ls = Ocr
    if (Has $ls '秘境を出る') {
      $script:Drops = (@($ls | Where-Object { $_.T -match '哲学|導き|教え' }).T -join ' ') + ' / ' + (@($ls | Where-Object { $_.T -match '^\d+$' -and $_.Y -gt $T + 540 -and $_.Y -lt $T + 620 }).T -join ',')
      $n = @($ls | Where-Object { $_.T -match '^\d$' -and [math]::Abs($_.X - $L - 1606) -lt 40 -and $_.Y -lt $T + 80 })
      # 用到 0 顆時數字讀不到 → 以領獎前的數量減 1 推算
      $script:Left = if ($n) { [int]$n[0].T } elseif ($before -ge 1) { $before - 1 } else { -1 }
      return 'ok'
    }
    $null = Run @((J 900 1200))
  }
  'unverified'
}
function Continue-Domain {
  $b = @(Ocr | Where-Object { $_.T -match '挑戦を続ける' })
  if (-not $b) { return $false }
  $null = Run @((J 500 1100), (ClickNear $b[0].X $b[0].Y), 'wait -Ms 2500')
  for ($i = 0; $i -lt 20; $i++) {
    $ls = Ocr
    if ((Has $ls '^UID') -and ((Has $ls '任意位置を') -or (Has $ls '^Enter$')) -and -not (Has $ls '挑戦を続ける')) { $null = Run @((J 900 1400)); return $true }
    $null = Run @('wait -Ms 700')
  }
  $false
}

# ---------- 主流程 ----------
$scr = Invoke-CUBatch $runner @('screen_size') $root 2 $Display $AgentId
if ($scr -notmatch "display $Display [^\n]*?\((-?\d+),(-?\d+)\)-\(-?\d+,-?\d+\)\s+1920x1080") { "RESULT: DISPLAY_NOT_1080P"; exit 11 }
$L = [int]$Matches[1]; $T = [int]$Matches[2]
try { $null = Enter-CUScriptSession $runner $AgentId $Display 'GenshinImpact' $root 90 600; $leased = $true } catch { "RESULT: $_"; exit 11 }
if ($StartWithRetry -and -not (Continue-Domain)) { Quit 4 'RETRY_FAILED' }
for ($r = 1; $r -le $MaxRounds; $r++) {
  "=== round $r ==="
  $sw = [Diagnostics.Stopwatch]::StartNew(); $a = 0; $b = 0
  if (-not ($RewardOnly -and $r -eq 1)) {
    if (-not (Start-Fight)) { Quit 4 'START_FAILED' }
    $a = [int]$sw.Elapsed.TotalSeconds
    $f = Fight
    if ($f -eq 'lost') { Quit 12 'DEFEATED' }
    if ($f -ne 'clear') { Quit 8 'COMBAT_UNCONFIRMED' }
    $b = [int]$sw.Elapsed.TotalSeconds
  }
  if (-not (Go-Tree)) { Quit 2 'REWARD_NOT_FOUND' }
  $n = [int]$sw.Elapsed.TotalSeconds
  if ($OpenOnly) { Quit 0 'OPENED' }
  $c = Claim
  if ($c -eq 'none') { Quit 13 'NO_CONDENSED_RESIN' }
  if ($c -ne 'ok') { Quit 7 "CLAIM_$c" }
  "[time] start=$a fight=$($b-$a) nav=$($n-$b) total=$([int]$sw.Elapsed.TotalSeconds)s | condensed left=$Left | $Drops"
  if ($r -eq $MaxRounds -or $Left -eq 0) { break }
  if (-not (Continue-Domain)) { Quit 4 'RETRY_FAILED' }
}
if (-not $StayInDomain) {
  $e = @(Ocr | Where-Object { $_.T -match '秘境を出る' })
  if ($e) { $null = Run @((J 500 1000), (ClickNear $e[0].X $e[0].Y), 'wait -Ms 3000') }
}
Quit 0 "DONE ($r rounds, condensed left=$Left)"
