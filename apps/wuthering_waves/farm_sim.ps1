param(
  [int]$MaxRounds = 4,
  [int]$MaxCombatChunks = 25,
  [switch]$StartWithRetry,
  [switch]$SkipStart,
  # 跳過第 1 輪的開戰與戰鬥，直接從「找回音之鑰 → 領獎」開始（戰鬥剛打完時用 / 測試用）
  [switch]$RewardOnly,
  # 導航最多嘗試幾步（每步 = 1 次 OCR + 轉視角或前進）
  [int]$MaxNavSteps = 20,
  # 只走到回音之鑰並打開領獎窗，不點領取（沒體力時測試用）
  [switch]$OpenOnly,
  # 一律單倍領取（每輪 40 結晶波片；預設雙倍 80）
  [switch]$SingleClaim,
  # 鏡頭俯仰歸位：往下推到底後再往上回的量（越大越接近平視）
  [int]$PitchUp = 1300,
  # 防卡死：單次找領獎點的時間上限（秒）、整支腳本的時間上限（分）
  [int]$NavTimeoutSec = 240,
  [int]$MaxTotalMinutes = 30,
  # 單倍領獎所需最低結晶波片（模擬領域 40、無音清剿 60）
  [int]$MinWaveplates = 40,
  # 無啟動裝置副本（如無音清剿：進本／再次挑戰後直接開戰倒數，不需按 F 開怪）
  [switch]$NoStartDevice,
  # 目標螢幕：primary（預設）或 1 / secondary 等（與 computer_use.ps1 -Display 相同）
  [string]$Display = 'primary',
  # 同螢幕多遊戲排隊用 AgentId（自動申請並續約 Display Lease，避免與其他遊戲腳本互搶前景）
  [string]$AgentId = '',
  # 遊戲文字語言：auto（開頭 OCR 偵測假名）／zh（繁中）／ja（日文）；影響所有 OCR 判斷字串
  [ValidateSet('auto', 'zh', 'ja')][string]$UiLang = 'auto',
  # 遊戲鏡頭靈敏度相對腳本基準（一圈約 4600 move_rel 單位）的倍率；帳號設定較靈敏時 > 1（所有 move_rel 會除以此值）
  [double]$CamSens = 1.0
)

# 模擬領域多輪自動刷：開戰 → 戰鬥 → 依畫面寶箱標記（N米）自動找回音之鑰 → 領獎 → 再次挑戰。
# 結束時最後一行印出「RESULT: <狀態>」，exit code：0 完成 / 2 找不到領獎點 / 3 遊戲未執行 /
# 4 開戰或再次挑戰失敗 / 5 超過整體時間上限 / 7 領獎後讀不到剩餘體力（無法確認）/
# 8 戰鬥打滿上限仍未確認結束（任務欄沒出現「領取獎勵」）/ 9 使用者緊急中止 (ABORTED_BY_USER) /
# 10 daemon 過期 (DAEMON_OUTDATED) / 11 Display Lease 遺失或等候逾時 (DISPLAY_LEASE_LOST / DISPLAY_LEASE_WAIT_TIMEOUT)。失敗時會截圖（0/3/9/10/11 除外）。
$ErrorActionPreference = 'Stop'
$runner = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'run_in_session1.ps1'
$rng = [System.Random]::new()
$script:StartTime = Get-Date
$script:GameProc = 'Client-Win64-Shipping'

. (Join-Path (Split-Path $PSScriptRoot -Parent) '_common.ps1')
$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$script:HeartbeatFile = Join-Path $script:RepoRoot 'state\heartbeat_ww.json'
$script:CurrentStep = 'init'
function Write-Heartbeat([string]$step, [string]$status = 'running', [string]$detail = '') {
  $script:CurrentStep = $step
  Write-CUHeartbeat $script:HeartbeatFile 'wuthering_waves/farm_sim.ps1' $script:StartTime $step $status $detail
}
Write-Heartbeat 'startup' 'running'

if (-not $AgentId) { $AgentId = 'ww_farm_' + $PID }
$script:LeaseCfg = Get-CULeaseConfig $script:RepoRoot
$script:LeaseHeld = $false
$script:InputLockHeld = $false
$script:InputLockTtlSec = 90

function Enter-CombatInputLock {
  if ($script:InputLockHeld) { return }
  try {
    $ok = Enter-CUInputLock $runner $AgentId $script:RepoRoot $script:InputLockTtlSec
    if ($ok) {
      $script:InputLockHeld = $true
      Write-Host "  [lock] acquired global input lock for combat (ttl=$($script:InputLockTtlSec)s)"
    } else {
      Write-Host "  [lock] warning: could not acquire global input lock; continuing combat without exclusive input lock"
    }
  } catch {
    if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
    if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Exit-Script 10 'DAEMON_OUTDATED' }
    Write-Host "  [lock] warning: input lock error ($($_.Exception.Message)); continuing combat"
  }
}

function Exit-CombatInputLock {
  if (-not $script:InputLockHeld) { return }
  $script:InputLockHeld = $false
  Exit-CUInputLock $runner $AgentId
}

function Invoke-LeaseRenew {
  if ($script:LeaseHeld) {
    try {
      Renew-CUScriptSession $runner $AgentId $Display $script:LeaseCfg.TtlSec $script:LeaseCfg.RenewIntervalSec
    } catch {
      if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
      if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Exit-Script 10 'DAEMON_OUTDATED' }
      if ($_.Exception.Message -like '*DISPLAY_LEASE_CONFLICT*') { $script:LeaseHeld = $false; Exit-Script 11 'DISPLAY_LEASE_LOST' }
    }
  }
  if ($script:InputLockHeld) {
    try {
      $ok = Renew-CUInputLock $runner $AgentId $script:InputLockTtlSec $script:LeaseCfg.RenewIntervalSec
      if (-not $ok) {
        $script:InputLockHeld = $false
        Write-Host "  [lock] warning: global input lock renewal failed; continuing combat without exclusive input lock"
      }
    } catch {
      if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
      if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Exit-Script 10 'DAEMON_OUTDATED' }
    }
  }
}

function Invoke-CU([string[]]$Batch) {
  # 直接在本程序呼叫 client（每次 ~50 ms），並支援 daemon 重啟退避重試、Display Lease 續約與緊急中止偵測
  Invoke-LeaseRenew
  try {
    $Batch = Add-CUAutoActivate $Batch '鳴潮'
    # 遊戲內滑鼠靈敏度與腳本基準不同時，依 -CamSens 等比例縮放所有 move_rel（轉向／俯仰）
    if ($CamSens -ne 1.0) {
      $Batch = @(foreach ($c in $Batch) {
        if ($c -match '^move_rel -X 2 -Y 0$') { $c; continue }
        if ($c -match '^move_rel -X (-?\d+) -Y (-?\d+)(.*)$') {
          "move_rel -X $([int][math]::Round([int]$Matches[1] / $CamSens)) -Y $([int][math]::Round([int]$Matches[2] / $CamSens))$($Matches[3])"
        } else { $c }
      })
    }
    # 游標若停在螢幕邊緣（其他遊戲／agent 輪流搶前景後常見），遊戲尚未重新擷取滑鼠，第一個 move_rel 會被邊緣截斷
    # → 俯仰歸位／轉向失準。先送極小的 move_rel 喚醒擷取（遊戲會把游標拉回中央），再做真正的移動。
    # 注意：不可用絕對 move 回中心——此時絕對移動也會被當成鏡頭輸入。
    $firstRel = [array]::FindIndex([string[]]$Batch, [Predicate[string]]{ param($x) $x -like 'move_rel*' })
    if ($firstRel -ge 0) {
      $Batch = @($Batch[0..($firstRel)] | Select-Object -First $firstRel) + @("move_rel -X 2 -Y 0", "wait -Ms 150") + @($Batch[$firstRel..($Batch.Count - 1)])
    }
    $res = (Invoke-CUBatch $runner $Batch $script:RepoRoot 2 $Display $AgentId)
    if ($script:LeaseHeld -and $res -like '*DISPLAY_LEASE_DENIED*') {
      $script:LeaseHeld = $false
      Exit-Script 11 'DISPLAY_LEASE_LOST'
    }
    return $res
  } catch {
    if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
    if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Exit-Script 10 'DAEMON_OUTDATED' }
    return "ERROR: $($_.Exception.Message)"
  }
}

# ---------- 防卡死 ----------
function Exit-Script([int]$code, [string]$status) {
  $st = if ($code -eq 0) { 'done' } elseif ($code -eq 9) { 'aborted' } else { 'error' }
  Write-Heartbeat 'exit' $st "code=$code $status"
  if ($code -notin @(0, 3, 9, 10, 11) -and $script:LeaseHeld) { try { $null = Invoke-CU @("screenshot -Scale 0.5 -Jpeg") } catch {} }
  Exit-CombatInputLock
  if ($script:LeaseHeld) {
    $script:LeaseHeld = $false
    Exit-CUScriptSession $runner $AgentId $Display
  }
  Write-Host "RESULT: $status"
  exit $code
}
function Assert-Healthy {
  Write-Heartbeat $script:CurrentStep 'running'
  Invoke-LeaseRenew
  if (Test-CUAborted $script:RepoRoot) { Exit-Script 9 'ABORTED_BY_USER' }
  if (-not (Get-Process -Name $script:GameProc -ErrorAction SilentlyContinue)) { Exit-Script 3 'GAME_NOT_RUNNING' }
  if (((Get-Date) - $script:StartTime).TotalMinutes -gt $MaxTotalMinutes) { Exit-Script 5 "TOTAL_TIMEOUT (>$MaxTotalMinutes min)" }
}
# 等比例轉向的擺盪偵測：方向連續反覆 3 次 → 增益 ×0.6（下限 0.3）
$script:turnGain = 1.0; $script:lastTurnSign = 0; $script:turnFlips = 0
function Register-Turn([int]$u) {
  $sgn = [math]::Sign($u)
  if ($sgn -ne 0 -and $script:lastTurnSign -ne 0 -and $sgn -ne $script:lastTurnSign) {
    $script:turnFlips++
    if ($script:turnFlips -ge 3) {
      $script:turnGain = [math]::Max(0.3, $script:turnGain * 0.6); $script:turnFlips = 0
      Write-Host "  [nav] oscillation detected -> turn gain $([math]::Round($script:turnGain, 2))"
    }
  }
  if ($sgn -ne 0) { $script:lastTurnSign = $sgn }
}

# ---------- 自動找領獎點 ----------

function Get-TargetRect {
  $out = Invoke-CU @("screen_size")
  $lines = $out -split "`n"
  $targetIdx = -1
  foreach ($ln in $lines) {
    if ($ln -match 'target\s*\([^)]*\):\s*display\s+(\d+)') { $targetIdx = [int]$Matches[1]; break }
  }
  foreach ($ln in $lines) {
    if ($targetIdx -ge 0 -and $ln -match "^\s*display\s+$targetIdx\b.*:\s*\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)") {
      return @{ L = [int]$Matches[1]; T = [int]$Matches[2]; R = [int]$Matches[3]; B = [int]$Matches[4] }
    }
  }
  foreach ($ln in $lines) {
    if ($ln -match '\[primary\]:\s*\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)') {
      return @{ L = [int]$Matches[1]; T = [int]$Matches[2]; R = [int]$Matches[3]; B = [int]$Matches[4] }
    }
  }
  return @{ L = 0; T = 0; R = 1920; B = 1080 }
}
$script:Scr = Get-TargetRect
function RectStr([int]$x, [int]$y, [int]$w, [int]$h) { return "$($script:Scr.L + $x),$($script:Scr.T + $y),$w,$h" }


. (Join-Path $PSScriptRoot 'marker_finder.ps1')   # 標記圖示（白色圓環）像素偵測

# ---------- 介面語言字串（OCR 判斷用；regex 套在去空白後的 OCR 文字）----------
$script:UiText = @{
  zh = @{ Remain = '剩餘'; RemainRe = '剩\s*餘'; StartBtn = '開啟挑戰'; DialogBtnRe = '雙倍|單倍'; RewardRe = '領取獎勵'
          ClaimPre = @(); SkipLineRe = '次數'; EndedRe = '領取'; CombatRe = '敵人|放棄|限時|擊敗'; StartedRe = '擊\s*敗\s*敵\s*人|點\s*擊\s*放\s*棄' }
  ja = @{ Remain = '残り'; RemainRe = '(?<!回数)残\s*り'; ClaimPre = @("wait_for -Condition ocr_gone -Text '受け取る' -Timeout 8"); StartBtn = '挑戦開始'; DialogBtnRe = '倍受取|倍受け取|2倍|２倍|通常受取'; RewardRe = '報酬受取|報酬を受け取|報酬の受取'
          SkipLineRe = '回数'; EndedRe = '受取|受け取'; CombatRe = '敵|撃破|倒す|放棄|制限|諦め'; StartedRe = '敵を|撃破|倒す|放棄|諦め' }
}
function Resolve-UiLang {
  if ($UiLang -ne 'auto') { return $UiLang }
  $o = Invoke-CU @("ocr")
  if ($o -match '[ぁ-ゖァ-ヺ]') { return 'ja' }
  return 'zh'
}

function ConvertFrom-OcrOutput([string]$out) {
  $lines = @()
  foreach ($ln in ($out -split "`n")) {
    if ($ln -match '^\s*"(.*)" @ \((-?\d+),(-?\d+)\)') {
      $lines += [pscustomobject]@{ Text = ($Matches[1] -replace '\s', ''); X = [int]$Matches[2]; Y = [int]$Matches[3] }
    }
  }
  return , $lines
}

# 一次截圖＋OCR，判斷：領獎窗已開 / 「F 領取獎勵」互動提示 / 寶箱標記
#   標記圖示（白色圓環）一律用像素偵測找位置（marker_finder.ps1）：
#   - 目標在視野內：圖示下方有「N米」距離字 → Marker（優先 OneOCR 原圖辨識，fallback 二值化 OCR，見 marker_finder.ps1）
#   - 目標在視野外：圖示沿橢圓貼邊、帶 < > 箭頭、沒有距離字 → Icon
function Read-RewardState($scr) {
  $out = Invoke-CU @("screenshot -NoGrid", "ocr")
  $state = [pscustomobject]@{ Dialog = $false; Prompt = $false; Marker = $null; Icon = $null }
  $png = $null
  foreach ($ln in ($out -split "`n")) {
    if ($ln -match '^\s*([A-Za-z]:\\.*\.png)\s*$') { $png = $Matches[1]; break }
  }
  $lines = ConvertFrom-OcrOutput $out

  $ic = $null; $dist = $null
  if ($png -and (Test-Path $png)) {
    $ic = Find-MarkerIcon $png
    if ($ic) { $dist = Read-MarkerDistance $png $ic.X $ic.Y }   # 優先 OneOCR，不可用時 fallback 二值化 OCR
    Remove-Item $png -ErrorAction SilentlyContinue   # 全解析度截圖每張 ~2MB，用完即刪
  }

  foreach ($l in $lines) {
    $relX = $l.X - $scr.L; $relY = $l.Y - $scr.T
    # 領獎窗：雙倍／單倍領取按鈕，或窗標題「領取獎勵」位在畫面中上
    if ($l.Text -match $script:T.DialogBtnRe) { $state.Dialog = $true }
    if ($l.Text -match $script:T.RewardRe -and $relX -ge 400 -and $relX -le 1100 -and $relY -ge 280 -and $relY -le 480) { $state.Dialog = $true }
    # 互動提示「F 領取獎勵」：排除左上任務追蹤欄（x < 430）
    elseif ($l.Text -match $script:T.RewardRe -and $relX -gt 600) { $state.Prompt = $true }
  }
  if ($state.Dialog -or -not $ic) { return $state }

  $ix = $ic.X + $scr.L; $iy = $ic.Y + $scr.T
  if ($null -ne $dist) {
    $state.Marker = [pscustomobject]@{ Dist = $dist; X = $ix; Y = $iy; Text = "${dist}米" }
  } else {
    $state.Icon = [pscustomobject]@{ X = $ix; Y = $iy }
  }
  return $state
}

# 鏡頭俯仰歸位：先往下推到底（遊戲會夾住），再往上回固定量 → 已知的略俯視角度
# （撞牆或轉很多圈後鏡頭可能變成仰視天花板，導致視野裡永遠看不到標記）
function Reset-Pitch {
  $null = Invoke-CU @("move_rel -X 0 -Y 3000", "wait -Ms 300", "move_rel -X 0 -Y -$PitchUp", "wait -Ms 400")
}

function Find-And-Open-Reward {
  $scr = Get-TargetRect
  $cx = [int](($scr.L + $scr.R) / 2)
  $cy = [int](($scr.T + $scr.B) / 2)
  $width = $scr.R - $scr.L
  # 實測（1920 寬）：80 單位 ≈ 89 px、127 ≈ 161 px、550 ≈ 840 px（越大越不線性）→ 取 0.75 單位/px 迭代逼近
  $unitsPerPx = 0.75 * (1920.0 / $width)
  $msPerMeter = 275   # 2 號位步速

  # 領獎窗有時會延遲自己彈出；先等一下再看
  $null = Invoke-CU @("activate -Text '鳴潮'", "wait -Ms 1200")
  $st = Read-RewardState $scr
  if ($st.Dialog) { Write-Host "  [nav] reward dialog already open"; return $true }

  # 位移一律用 2 號位（步距較短、好控制）；鏡頭俯仰歸位
  $null = Invoke-CU @("key -Keys '2'", "wait -Ms 500")
  Reset-Pitch

  $misses = 0
  $justWalked = $false
  $noTextAhead = 0
  $lastDist = $null
  $lastDir = 1
  $walkFrom = $null; $stuck = 0; $sideDir = 'a'; $pitchFixes = 0
  $script:turnGain = 1.0; $script:lastTurnSign = 0; $script:turnFlips = 0
  $navStart = Get-Date
  for ($step = 1; $step -le $MaxNavSteps; $step++) {
    Assert-Healthy
    if (((Get-Date) - $navStart).TotalSeconds -gt $NavTimeoutSec) { Write-Host "  [nav] nav timeout (>$NavTimeoutSec s)"; break }
    $st = Read-RewardState $scr
    $prevWalk = $justWalked

    if ($st.Dialog) { Write-Host "  [nav] step $step | reward dialog open"; return $true }

    if ($st.Prompt) {
      Write-Host "  [nav] step $step | 'F 領取獎勵' prompt seen -> F"
      $null = Invoke-CU @("key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      continue
    }

    $mk = $st.Marker
    if (-not $mk -and -not $st.Icon -and $justWalked) {
      # 剛走完、標記消失 = 多半已到回音之鑰旁（標記近距離會隱藏，「F 領取獎勵」提示 OCR 常慢一拍）→ 先直接按 F
      $justWalked = $false
      Write-Host "  [nav] step $step | marker gone after walking -> try F"
      $null = Invoke-CU @("key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      $null = Invoke-CU @("key_hold -Keys 'w' -Ms 300", "wait -Ms 300", "key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      continue
    }
    $justWalked = $false

    if (-not $mk) {
      $ic = $st.Icon
      if ($ic) {
        # 只有圖示、沒距離字：目標不在畫面中央區（可能在視野側邊或視野外）。
        # 實測：目標偏離中央時圖示就改成貼邊＋箭頭模式，所以固定大轉會左右來回擺盪 → 依偏移量等比例轉。
        # 實測（1920x1080，一圈約 4600 單位）：目標接近畫面中央時圖示下方才有「N米」；偏離中央或在視野外時，
        # 圖示改沿橢圓貼邊＋箭頭、沒有距離字（側邊貼左右端 x≈380 / 1540，身後在下緣中央附近）。
        # 圖示的 y 會隨鏡頭俯仰／距離變動，不能拿來判斷前後；只用 x 判斷往哪邊轉，再迭代逼近。
        $misses = 0
        $k = $width / 1920.0
        $idx = $ic.X - $cx
        if ([math]::Abs($idx) -lt 150 * $k) {
          if ($null -ne $lastDist) {
            # 上一步才讀到距離、這步轉正後偶爾讀不到（字疊在頭髮高光上）→ 視為前方，用上次距離走
            $ms = [int]([math]::Min([math]::Max($lastDist, 2), 15) * $msPerMeter * 0.85)
            Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) centered, distance unread -> use last ${lastDist}m, walk ${ms}ms"
            $lastDist = $null; $walkFrom = $null
            $null = Invoke-CU @("key_hold -Keys 'w' -Ms $ms", "wait -Ms 500")
            $justWalked = $true
            continue
          }
          # 圖示貼在上／下緣中央 = 鏡頭俯仰跑掉（實測：鏡頭仰望天空時，前方地面的目標會貼在下緣中央、
          # 轉半圈後再轉回來又回到下緣，無限繞圈）→ 先重新歸位俯仰，同一目標最多 2 次，仍無距離字才當作在身後
          $relY = $ic.Y - $scr.T; $H = $scr.B - $scr.T
          if (($relY -gt 0.7 * $H -or $relY -lt 0.25 * $H) -and $pitchFixes -lt 2) {
            $pitchFixes++
            Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) on top/bottom edge w/o distance -> reset pitch ($pitchFixes)"
            Reset-Pitch
            continue
          }
          # 在中央卻沒有距離字 → 多半在身後（距離字已由 OneOCR／二值化 OCR 辨識，中央前方目標一般讀得到）；連 2 次才轉半圈
          $noTextAhead++
          if ($noTextAhead -ge 2) {
            $noTextAhead = 0
            $u = 2300 * $lastDir
            Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) centered w/o distance x2 -> behind, turn $u"
            $null = Invoke-CU @("move_rel -X $u -Y 0", "wait -Ms 450")
            $pitchFixes = 0
          } else {
            Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) centered w/o distance -> re-check"
          }
          continue
        }
        $noTextAhead = 0
        $lastDist = $null
        $lastDir = [math]::Sign($idx)
        if ([math]::Abs($idx) -gt 450 * $k) { $u = 700 * $lastDir }           # 貼側邊：至少 60° 外
        else { $u = [int][math]::Round($idx * $unitsPerPx * $script:turnGain); Register-Turn $u }   # 偏一點：等比例
        Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) w/o distance -> turn $u"
        $null = Invoke-CU @("move_rel -X $u -Y 0", "wait -Ms 450")
        continue
      }
      $misses++
      if ($misses -gt 10) { Write-Host "  [nav] marker lost"; break }
      Write-Host "  [nav] step $step | no marker/icon -> reset pitch + turn"
      Reset-Pitch
      $null = Invoke-CU @("move_rel -X $(400 * $lastDir) -Y 0", "wait -Ms 450")
      continue
    }
    $misses = 0
    $noTextAhead = 0
    $pitchFixes = 0
    # 合理性檢查：上一步只轉向沒前進，距離不可能突然變短 → OCR 漏讀開頭的細「1」（實測「12米」讀成「2米」），沿用上次距離
    if (-not $prevWalk -and $null -ne $lastDist -and $mk.Dist -lt $lastDist - 3) {
      Write-Host "  [nav] step $step | distance $($mk.Dist) implausible after turn-only (last $lastDist) -> keep $lastDist"
      $mk.Dist = $lastDist
    }
    $lastDist = $mk.Dist

    # 卡住偵測：剛往前走過，距離卻沒縮短（撞到障礙物）→ 連續 2 次就側移＋跳再前進
    if ($prevWalk -and $null -ne $walkFrom) {
      if ($mk.Dist -ge $walkFrom - 0.5) { $stuck++ } else { $stuck = 0 }
      if ($stuck -ge 2) {
        Write-Host "  [nav] step $step | no progress after walking ($walkFrom -> $($mk.Dist)) -> sidestep '$sideDir' + jump"
        $null = Invoke-CU @("key_hold -Keys '$sideDir' -Ms 700", "key -Keys 'space'", "key_hold -Keys 'w' -Ms 700", "wait -Ms 400")
        $sideDir = if ($sideDir -eq 'a') { 'd' } else { 'a' }
        $stuck = 0; $walkFrom = $null
        continue
      }
    }

    $dx = $mk.X - $cx
    Write-Host ("  [nav] step {0} | marker '{1}' dist={2} at ({3},{4}) dx={5}" -f $step, $mk.Text, $mk.Dist, $mk.X, $mk.Y, $dx)
    if ([math]::Abs($dx) -gt 60) {
      $lastDir = if ($dx -lt 0) { -1 } else { 1 }
      $u = [int][math]::Round($dx * $unitsPerPx * $script:turnGain)
      $u = [math]::Max(-900, [math]::Min(900, $u))
      Register-Turn $u
      $null = Invoke-CU @("move_rel -X $u -Y 0", "wait -Ms 450")
      continue
    }

    # 已在 2 米內：先原地按 F（「F 領取獎勵」提示 OCR 常慢一拍；實測 1 米時再往前走會走過頭、目標跑到身後）
    if ($mk.Dist -le 2) {
      Write-Host "  [nav] step $step | within $($mk.Dist)m -> try F"
      $null = Invoke-CU @("key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
    }
    # 已對正：往前走（走 85%，留餘裕再校正一次；遠距離分段走）
    if ($mk.Dist -le 1.5) { $ms = 250 }
    else { $ms = [int]([math]::Min($mk.Dist, 15) * $msPerMeter * 0.85) }
    Write-Host "  [nav] step $step | walk ${ms}ms"
    $null = Invoke-CU @("key_hold -Keys 'w' -Ms $ms", "wait -Ms 500")
    $justWalked = $true
    $walkFrom = $mk.Dist
    $lastDist = [math]::Max(1, $mk.Dist - $ms / $msPerMeter)   # 估計剩餘距離
  }

  # 最後保險：原地按一次 F 再確認
  $null = Invoke-CU @("key -Keys 'f'", "wait -Ms 1500")
  return (Read-RewardState $scr).Dialog
}


# ---------- 開戰／戰鬥／領獎主流程 ----------

# 點「再次挑戰」並確認真的回到副本（出現「開啟挑戰」）；失敗即結束，避免後續在錯誤畫面空轉
function Invoke-Retry {
  $rx = $script:Scr.L + 1200; $ry = $script:Scr.T + 922
  Write-Host "  Clicking Retry ($rx, $ry)..."
  if ($NoStartDevice) {
    $out = Invoke-CU @("activate -Text '鳴潮'", "click -X $rx -Y $ry", "wait_for -Condition ocr_gone -Text '$($script:T.Remain)' -Timeout 25", "wait -Ms 3000")
    if ($out -notmatch 'OK:') { Exit-Script 4 'RETRY_FAILED' }
  } else {
    $out = Invoke-CU @("activate -Text '鳴潮'", "click -X $rx -Y $ry", "wait_for -Condition ocr -Text '$($script:T.StartBtn)' -Timeout 30", "wait -Ms 500")
    if ($out -notmatch 'OK:') { Exit-Script 4 'RETRY_FAILED' }
  }
}

Assert-Healthy
try {
  Write-Heartbeat 'acquire_lease' 'waiting' "display=$Display agent=$AgentId"
  $leaseWaitSec = [math]::Max(60, $MaxTotalMinutes * 60)
  $null = Enter-CUScriptSession $runner $AgentId $Display '鳴潮' $script:RepoRoot $script:LeaseCfg.TtlSec $leaseWaitSec {
    Write-Heartbeat 'acquire_lease' 'waiting' "display=$Display waiting_for_other_game"
  }
  $script:LeaseHeld = $true
} catch {
  if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
  if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Write-Host $_.Exception.Message; Exit-Script 10 'DAEMON_OUTDATED' }
  Write-Host $_.Exception.Message; Exit-Script 11 'DISPLAY_LEASE_WAIT_TIMEOUT'
}
try {
$script:Lang = Resolve-UiLang
$script:T = $script:UiText[$script:Lang]
Write-Host "  UI language: $($script:Lang)"
if ($StartWithRetry) { Invoke-Retry }

function Start-Challenge {
  $startRect = RectStr 0 260 360 120
  $out = Invoke-CU @(
    "activate -Text '鳴潮'",
    "key -Keys '2'",
    "wait -Ms 250",
    "key_hold -Keys 'w' -Ms 900",
    "wait -Ms 250",
    "key -Keys 'f'",
    "wait -Ms 1200",
    "ocr -Rect '$startRect'"
  )
  if ($out -match $script:T.StartedRe) { return $true }
  foreach ($n in @(@("w", 500), @("s", 900), @("d", 500), @("a", 1000), @("w", 500))) {
    $k = $n[0]; $ms = $n[1]
    $out = Invoke-CU @(
      "activate -Text '鳴潮'",
      "key_hold -Keys '$k' -Ms $ms",
      "wait -Ms 200",
      "key -Keys 'f'",
      "wait -Ms 1200",
      "ocr -Rect '$startRect'"
    )
    if ($out -match $script:T.StartedRe) { return $true }
  }
  return $false
}

function Invoke-Combat {
  Enter-CombatInputLock
  try {
  $null = Invoke-CU @("key -Keys '1'")
  $clearedHits = 0; $unknownChunks = 0

  for ($chunk = 1; $chunk -le $MaxCombatChunks; $chunk++) {
    $cmds = @("activate -Text '鳴潮'")
    # Every 3rd chunk (~18s), swap to Slot 2 healer: E -> Jump -> AA -> back to Slot 1
    if ($chunk % 3 -eq 0) {
      $cmds += "key -Keys '2'"
      $cmds += "wait -Ms $($rng.Next(220, 320))"
      $cmds += "key -Keys 'e'"
      $cmds += "wait -Ms $($rng.Next(320, 420))"
      $cmds += "key -Keys 'space'"
      $cmds += "wait -Ms $($rng.Next(160, 230))"
      $cmds += "click -X $($script:Scr.L + $rng.Next(945, 975)) -Y $($script:Scr.T + $rng.Next(525, 555))"
      $cmds += "wait -Ms $($rng.Next(190, 260))"
      $cmds += "click -X $($script:Scr.L + $rng.Next(945, 975)) -Y $($script:Scr.T + $rng.Next(525, 555))"
      $cmds += "wait -Ms $($rng.Next(400, 520))"
      $cmds += "key -Keys '1'"
      $cmds += "wait -Ms $($rng.Next(220, 300))"
    }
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
    $trackerRect = RectStr 0 240 420 160
    while ($ms -lt 5500) {
      $x = $script:Scr.L + $rng.Next(945, 975)
      $y = $script:Scr.T + $rng.Next(525, 555)
      # ~15% chance to perform a Heavy Attack (hold left click 550-750ms)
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
    $cmds += "ocr -Rect '$trackerRect'"

    $st = Get-CombatState (Invoke-CU $cmds)
    # 讀不到任務欄（大招／技能演出隱藏 HUD、閃光、轉場）≠ 戰鬥結束：只等明確的結束證據。
    # 實測曾因連 5 次讀不到字就判定結束，導致敵人 3/4 時就開始找領獎點。
    # 讀不到時只快速重讀 2 次（各 ~0.4 s，HUD 常在演出後很快回來）；仍讀不到或剛清完（N/N）
    # 都不久等（舊版每次等 ~1 s 重讀多次，會停手好幾秒），直接打下一段，段尾再讀一次。
    for ($q = 0; $q -lt 2 -and $st.State -eq 'unknown'; $q++) {
      $st = Get-CombatState (Invoke-CU @("wait -Ms 300", "ocr -Rect '$trackerRect'"))
    }
    if ($st.State -eq 'cleared') { $clearedHits++ } elseif ($st.State -ne 'unknown') { $clearedHits = 0 }
    Write-Host "  Chunk $chunk | tracker=$($st.State) '$($st.Text)'"
    if ($st.State -eq 'ended' -or $clearedHits -ge 2) {
      Write-Host "  Combat ended! (tracker: $($st.Text))"
      return $true
    }
    if ($st.State -eq 'combat') { $clearedHits = 0; $unknownChunks = 0 }
    if ($st.State -eq 'unknown') {
      $unknownChunks++
      if ($NoStartDevice -and ($clearedHits -ge 1 -or $unknownChunks -ge 2)) {
        $rw = Read-RewardState (Get-TargetRect)
        if ($rw.Dialog -or $rw.Prompt -or $rw.Marker -or $rw.Icon) {
          Write-Host "  Combat ended! (NoStartDevice: tracker gone & reward indicator visible)"
          return $true
        }
      }
      if ($script:unknownShots -lt 5) { $script:unknownShots++; $null = Invoke-CU @("screenshot -Scale 0.5 -Jpeg") }   # 留證據，事後看任務欄為何讀不到
      Write-Host "  Chunk $chunk | tracker unreadable ($unknownChunks chunks in a row) -> keep fighting"
    }
  }
  return $false
  } finally {
    Exit-CombatInputLock
  }
}

# 左上任務追蹤欄判讀：
#   ended   = 「領取獎勵」（戰鬥結束後才會出現）
#   cleared = 「擊敗敵人 N/M」且 N>=M（剛清完、尚未切成領取獎勵；需連 2 次才採信，避免數字誤讀）
#   combat  = 擊敗敵人／限時／點擊放棄／N<M
#   unknown = 什麼都讀不到（HUD 被技能演出隱藏等）→ 絕不當成結束
function Get-CombatState([string]$out) {
  $txt = (($out -split "`n" | Where-Object { $_ -match '^\s*"' }) -join ' ') -replace '\s', ''
  # 技能特效（色差、模糊）殘留時 OCR 常只讀到「領取」：任務欄戰鬥中不會出現這兩字，視為結束
  if ($txt -match $script:T.EndedRe) { return [pscustomobject]@{ State = 'ended'; Text = $txt } }
  if ($txt -match '(\d+)/(\d+)') {
    $n = [int]$Matches[1]; $m = [int]$Matches[2]
    if ($m -gt 0 -and $m -le 20 -and $n -eq $m) { return [pscustomobject]@{ State = 'cleared'; Text = $txt } }
    return [pscustomobject]@{ State = 'combat'; Text = $txt }
  }
  if ($txt -match $script:T.CombatRe) { return [pscustomobject]@{ State = 'combat'; Text = $txt } }
  return [pscustomobject]@{ State = 'unknown'; Text = $txt }
}

# 結算頁「剩餘 N」：體力不足時 N 是紅色小字，OCR 常把「1」讀成 I／l／|（實測「剩餘1」→「剩餘 II」）
function Get-Remaining([string]$out) {
  # 領獎窗／結算頁的「本日報酬2倍回数残り：N/3」橫幅也含「残り」→ 先去掉這類行
  $out = (($out -split "`n") | Where-Object { $_ -notmatch $script:T.SkipLineRe }) -join "`n"
  if ($out -match ($script:T.RemainRe + '\s*[:：]?\s*([0-9Il|丨\s]+)')) {
    $d = ($Matches[1] -replace '\s', '') -replace '[Il|丨]+', '1'
    if ($d -match '^\d+$') { return [int]$d }
  }
  return -1
}

# 結算頁「剩餘」右側數字是否為紅字（體力不足時顯示紅色）：截小塊數紅色像素
function Test-RedRemaining {
  $out = Invoke-CU @("screenshot -Rect '$(RectStr 1150 965 110 55)' -NoGrid")
  $png = $null
  foreach ($ln in ($out -split "`n")) { if ($ln -match '^\s*([A-Za-z]:\\.*\.png)\s*$') { $png = $Matches[1]; break } }
  if (-not $png -or -not (Test-Path $png)) { return $false }
  Add-Type -AssemblyName System.Drawing
  $b = [Drawing.Bitmap]::FromFile($png); $red = 0
  try {
    for ($y = 0; $y -lt $b.Height; $y++) { for ($x = 0; $x -lt $b.Width; $x++) {
      $c = $b.GetPixel($x, $y); if ($c.R -gt 170 -and $c.G -lt 110 -and $c.B -lt 110) { $red++ } } }
  } finally { $b.Dispose(); Remove-Item $png -ErrorAction SilentlyContinue }
  return ($red -ge 15)
}

# ---------- 各階段計時 ----------
$script:unknownShots = 0
$script:phaseTimes = [ordered]@{}; $script:phaseSw = [Diagnostics.Stopwatch]::new(); $script:roundSw = [Diagnostics.Stopwatch]::new()
$script:timeRows = New-Object Collections.Generic.List[string]
function Set-Phase([string]$name) {
  $script:phaseSw.Restart()
  $script:curPhase = $name
}
function Stop-Phase {
  if ($script:curPhase) { $script:phaseTimes[$script:curPhase] = [math]::Round($script:phaseSw.Elapsed.TotalSeconds, 1); $script:curPhase = $null }
}
function Write-RoundTime([int]$round) {
  Stop-Phase
  $parts = ($script:phaseTimes.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)s" }) -join ' '
  $row = "[time] round $round | $parts | total=$([math]::Round($script:roundSw.Elapsed.TotalSeconds, 1))s"
  Write-Host $row; $script:timeRows.Add($row)
  $script:phaseTimes = [ordered]@{}
}

$lastRem = -1
for ($round = 1; $round -le $MaxRounds; $round++) {
  Write-Host "=== WW Sim Round $round ==="
  Assert-Healthy
  $script:roundSw.Restart()
  if ($round -eq 1 -and $RewardOnly) {
    Write-Host "  RewardOnly: skipping start and combat..."
  } else {
    if (($round -eq 1 -and $SkipStart) -or $NoStartDevice) {
      Write-Host "  Skipping start (no start device / already in combat)..."
      if ($NoStartDevice) { $null = Invoke-CU @("wait -Ms 2500") }
    } else {
      Set-Phase 'start'
      $started = Start-Challenge
      Stop-Phase
      if (-not $started) { Exit-Script 4 'START_FAILED' }
    }
    Set-Phase 'combat'
    $ended = Invoke-Combat
    Stop-Phase
    # 打滿 MaxCombatChunks 仍沒看到結束證據 → 不去找領獎點（避免戰鬥中亂跑），交給人工判斷
    if (-not $ended) { Exit-Script 8 "COMBAT_UNCONFIRMED (round $round, $MaxCombatChunks chunks)" }
  }

  Set-Phase 'nav'
  $found = Find-And-Open-Reward
  Stop-Phase
  if (-not $found) { Exit-Script 2 "REWARD_NOT_FOUND (round $round)" }
  if ($OpenOnly) { Exit-Script 0 'OPENED (OpenOnly, not claimed)' }

  # 雙倍領取 (1260, 665)，不夠或 -SingleClaim 時單倍 (640, 665)；等「剩餘」出現即讀（取代固定等 4.5 秒）
  Set-Phase 'claim'
  $remRect = RectStr 1050 950 350 80
  $claimWait = @($script:T.ClaimPre) + @("wait_for -Condition ocr -Text '$($script:T.Remain)' -Timeout 8", "wait -Ms 300", "ocr -Rect '$remRect'")
  $claimOut = ''
  $useSingle = $SingleClaim -or ($lastRem -ge 0 -and $lastRem -lt ($MinWaveplates * 2))
  if (-not $useSingle) { $claimOut = Invoke-CU (@("click -X $($script:Scr.L + 1260) -Y $($script:Scr.T + 665)") + $claimWait) }
  # 「剩餘」字樣出現 = 已到結算頁（已領到）；數字另外讀，讀不到不代表沒領到，不能再點單倍
  if ($claimOut -notmatch $script:T.RemainRe) {
    $claimOut = Invoke-CU (@("click -X $($script:Scr.L + 640) -Y $($script:Scr.T + 665)") + $claimWait)
  }

  $rem = Get-Remaining $claimOut
  if ($rem -lt 0) {
    # 讀不到剩餘體力 = 無法確認是否領到／是否在結算頁 → 等一下再讀一次，仍不行就停，不盲目按再次挑戰
    $again = Invoke-CU @("wait -Ms 1000", "ocr -Rect '$remRect'")
    $rem = Get-Remaining $again
    if ($rem -lt 0 -and ($claimOut + $again) -match $script:T.RemainRe -and (Test-RedRemaining)) {
      # 結算頁已出現、數字是紅色（= 不足以再打一輪；實測紅色「0」OCR 完全讀不到）→ 視為 0
      Write-Host "  Remaining digit unreadable but red (insufficient) -> treat as 0"
      $rem = 0
    }
    if ($rem -lt 0) { Exit-Script 7 "CLAIM_UNVERIFIED (round $round)" }
  }
  $lastRem = $rem
  Write-Host "  Claimed! Remaining waveplates: $rem"
  Stop-Phase

  if ($rem -lt $MinWaveplates -or $round -eq $MaxRounds) {
    Write-Host "  Done ($rem waveplates left). Exiting domain..."
    Write-RoundTime $round
    $null = Invoke-CU @("click -X $($script:Scr.L + 709) -Y $($script:Scr.T + 922)", "wait -Ms 5000", "screenshot -Scale 0.5 -Jpeg")
    Write-Host "  Total $([math]::Round(((Get-Date) - $script:StartTime).TotalSeconds, 1))s"
    Exit-Script 0 "DONE ($round rounds, $rem waveplates left)"
  } else {
    # Ensure Continuous Challenge Mode toggle (1465, 928) is OFF before clicking Retry
    $ccX = $script:Scr.L + 1465; $ccY = $script:Scr.T + 928
    $pxOut = Invoke-CU @("pixel -X $ccX -Y $ccY")
    if ($pxOut -match ([regex]::Escape("$ccX,$ccY") + '\s+([0-9A-Fa-f]{6})')) {
      $hex = $Matches[1]
      $r = [Convert]::ToInt32($hex.Substring(0,2), 16)
      $g = [Convert]::ToInt32($hex.Substring(2,2), 16)
      if ($g -gt 140 -and $g -gt ($r + 30)) {
        Write-Host "  Turning OFF Continuous Challenge Mode..."
        $null = Invoke-CU @("click -X $ccX -Y $ccY", "wait -Ms 400")
      }
    }
    Set-Phase 'retry'
    Invoke-Retry
    Write-RoundTime $round
  }
}
Exit-Script 0 "DONE (MaxRounds $MaxRounds reached)"
} finally {
  Exit-CombatInputLock
  if ($script:LeaseHeld) {
    $script:LeaseHeld = $false
    Exit-CUScriptSession $runner $AgentId $Display
  }
}
