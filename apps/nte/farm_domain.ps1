param(
  [int]$MaxRounds = 6,
  [int]$MaxCombatChunks = 25,
  [switch]$StartWithRetry,
  # 跳過第 1 輪戰鬥，直接從「找寶箱 → 領獎」開始（剛通關時用 / 測試用）
  [switch]$RewardOnly,
  # 只走到寶箱並打開領獎窗，不點領取（沒體力時測試用）
  [switch]$OpenOnly,
  # 導航最多嘗試幾步（每步 = 1 次截圖＋OCR + 轉視角或前進）
  [int]$MaxNavSteps = 20,
  # 鏡頭俯仰歸位：往下推到底後再往上回的量（NTE 垂直靈敏度低，約 4000 才接近正常第三人稱視角）
  [int]$PitchUp = 4000,
  # 防卡死：單次找寶箱的時間上限（秒，需小於「挑戰成功」後約 2–3 分的時限）、整支腳本的時間上限（分）
  [int]$NavTimeoutSec = 140,
  [int]$MaxTotalMinutes = 30,
  # 目標螢幕：primary（預設）或 1 / secondary 等（與 computer_use.ps1 -Display 相同）
  [string]$Display = 'primary',
  # 同螢幕多遊戲排隊用 AgentId（自動申請並續約 Display Lease，避免與其他遊戲腳本互搶前景）
  [string]$AgentId = ''
)

# 異象界域多輪自動刷：戰鬥 → 依畫面寶箱標記（粉紅角菱形＋Nm）自動找寶箱 → 領紀念品 → 再次挑戰。
# 結束時最後一行印出「RESULT: <狀態>」，exit code：0 完成 / 2 找不到寶箱 / 3 遊戲未執行 /
# 4 再次挑戰失敗 / 5 超過整體時間上限 / 6 已被傳出副本（通關時限已過）/ 7 領獎後讀不到剩餘體力 /
# 8 戰鬥打滿上限仍沒看到結束證據 / 9 使用者緊急中止 (ABORTED_BY_USER) /
# 10 daemon 過期 (DAEMON_OUTDATED) / 11 Display Lease 遺失或等候逾時 (DISPLAY_LEASE_LOST / DISPLAY_LEASE_WAIT_TIMEOUT)。失敗時會截圖（0/3/9/10/11 除外）。
$ErrorActionPreference = 'Stop'
$runner = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'run_in_session1.ps1'
$rng = [System.Random]::new()
$script:StartTime = Get-Date
$script:GameProc = 'HTGame'
$script:LastStamina = -1   # 上一輪領獎後讀到的剩餘本性像素（-1 = 未知）

. (Join-Path (Split-Path $PSScriptRoot -Parent) '_common.ps1')
$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$script:HeartbeatFile = Join-Path $script:RepoRoot 'state\heartbeat_nte.json'
$script:CurrentStep = 'init'
function Write-Heartbeat([string]$step, [string]$status = 'running', [string]$detail = '') {
  $script:CurrentStep = $step
  Write-CUHeartbeat $script:HeartbeatFile 'nte/farm_domain.ps1' $script:StartTime $step $status $detail
}
Write-Heartbeat 'startup' 'running'

if (-not $AgentId) { $AgentId = 'nte_farm_' + $PID }
$script:LeaseCfg = Get-CULeaseConfig $script:RepoRoot
$script:LeaseHeld = $false
$script:InputLockHeld = $false
$script:InputLockTtlSec = 90

function Enter-RewardInputLock {
  if ($script:InputLockHeld) { return }
  try {
    $ok = Enter-CUInputLock $runner $AgentId $script:RepoRoot $script:InputLockTtlSec
    if ($ok) {
      $script:InputLockHeld = $true
      Write-Host "  [lock] acquired global input lock for reward claim (ttl=$($script:InputLockTtlSec)s)"
    } else {
      Write-Host "  [lock] warning: could not acquire global input lock; continuing reward claim without exclusive input lock"
    }
  } catch {
    if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
    if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Exit-Script 10 'DAEMON_OUTDATED' }
    Write-Host "  [lock] warning: input lock error ($($_.Exception.Message)); continuing reward claim"
  }
}

function Exit-RewardInputLock {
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
        Write-Host "  [lock] warning: global input lock renewal failed; continuing reward claim without exclusive input lock"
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
    $Batch = Add-CUAutoActivate $Batch 'NTE'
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
  Exit-RewardInputLock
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


. (Join-Path $PSScriptRoot 'marker_finder.ps1')   # 寶箱標記（粉紅角菱形）像素偵測＋距離字 OCR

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
#   寶箱標記（粉紅角菱形）一律用像素偵測找位置（apps\nte\marker_finder.ps1）：
#   - 目標在畫面中央區：圖示上方有「Nm」距離字 → Marker（優先 OneOCR 原圖辨識，fallback 二值化 OCR，見 marker_finder.ps1）
#   - 目標偏離中央或在視野外：圖示沿橢圓貼邊、帶箭頭、沒有距離字 → Icon
function Read-RewardState($scr) {
  $out = Invoke-CU @("screenshot -NoGrid", "ocr")
  $state = [pscustomobject]@{ Dialog = $false; Prompt = $false; Marker = $null; Icon = $null; Success = $false }
  $png = $null
  foreach ($ln in ($out -split "`n")) {
    if ($ln -match '^\s*([A-Za-z]:\\.*\.png)\s*$') { $png = $Matches[1]; break }
  }
  $lines = ConvertFrom-OcrOutput $out

  $ic = $null; $dist = $null
  if ($png -and (Test-Path $png)) {
    $ic = Find-NteMarker $png
    if ($ic) { $dist = Read-NteDistance $png $ic.X $ic.Y }   # 優先 OneOCR，不可用時 fallback 二值化 OCR
    if ($ic -and $null -eq $dist -and [math]::Abs($ic.X - 960) -lt 150) {
      # 除錯：圖示在中央卻讀不到距離 → 保留原圖供分析（screenshots\ 已在 .gitignore）
      Copy-Item $png ($png -replace 'shot_', 'navdbg_nte_') -ErrorAction SilentlyContinue
    }
    Remove-Item $png -ErrorAction SilentlyContinue   # 全解析度截圖每張 ~2MB，用完即刪
  }

  foreach ($l in $lines) {
    $relX = $l.X - $scr.L; $relY = $l.Y - $scr.T
    if ($l.Text -match '挑戰成功') { $state.Success = $true }   # 通關橫幅；消失 = 已被傳出副本
    # 領獎窗：雙倍／單倍領取按鈕，或窗標題「領取獎勵」位在畫面中上
    if ($l.Text -match '雙倍|單倍') { $state.Dialog = $true }
    if ($l.Text -match '領取獎勵' -and $relX -ge 700 -and $relX -le 1450 -and $relY -ge 340 -and $relY -le 760) { $state.Dialog = $true }
    # 互動提示「F 領取紀念品」：排除左上任務追蹤欄（x < 430）
    elseif ($l.Text -match '領取紀念品' -and $relX -gt 600) { $state.Prompt = $true }
  }
  if ($state.Dialog -or -not $ic) { return $state }

  $ix = $ic.X + $scr.L; $iy = $ic.Y + $scr.T
  if ($null -ne $dist) {
    $state.Marker = [pscustomobject]@{ Dist = $dist; X = $ix; Y = $iy; Text = "${dist}m" }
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
  # 實測：約 10 單位/度、水平約 1.6 px/單位、一圈約 3600 單位 → 取 0.625 單位/px 迭代逼近
  $unitsPerPx = 0.625 * (1920.0 / $width)
  $msPerMeter = 250   # 跑速約 4 m/s

  # 領獎窗有時會延遲自己彈出；先等一下再看
  $null = Invoke-CU @("activate -Text NTE", "wait -Ms 1200")
  $st = Read-RewardState $scr
  if ($st.Dialog) { Write-Host "  [nav] reward dialog already open"; return $true }

  # 鏡頭俯仰歸位（通關後鏡頭常是仰視）
  Reset-Pitch

  $misses = 0
  $justWalked = $false
  $noTextAhead = 0
  $lastDist = $null
  $lastDir = 1
  $walkFrom = $null; $stuck = 0; $sideDir = 'a'; $outCnt = 0
  $script:turnGain = 1.0; $script:lastTurnSign = 0; $script:turnFlips = 0
  $navStart = Get-Date
  for ($step = 1; $step -le $MaxNavSteps; $step++) {
    Assert-Healthy
    if (((Get-Date) - $navStart).TotalSeconds -gt $NavTimeoutSec) { Write-Host "  [nav] nav timeout (>$NavTimeoutSec s)"; break }
    $st = Read-RewardState $scr
    $prevWalk = $justWalked

    if ($st.Dialog) { Write-Host "  [nav] step $step | reward dialog open"; return $true }

    # 被傳出副本偵測：連續 2 次既無「挑戰成功」橫幅、也無寶箱標記／提示 → 通關時限已過，立即結束
    if (-not $st.Success -and -not $st.Prompt -and -not $st.Marker -and -not $st.Icon) {
      $outCnt++
      if ($outCnt -ge 2) { Exit-Script 6 'KICKED_OUT (post-clear time limit passed?)' }
    } else { $outCnt = 0 }

    if ($st.Prompt) {
      Write-Host "  [nav] step $step | 'F 領取紀念品' prompt seen -> F"
      $null = Invoke-CU @("key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      continue
    }

    $mk = $st.Marker
    if (-not $mk -and -not $st.Icon -and $justWalked) {
      # 剛走完、標記消失 = 多半已到寶箱旁（標記近距離會隱藏，「F 領取紀念品」提示 OCR 常慢一拍）→ 先直接按 F
      $justWalked = $false
      Write-Host "  [nav] step $step | marker gone after walking -> try F"
      $null = Invoke-CU @("key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      $null = Invoke-CU @("key_hold -Keys 'w' -Ms 300", "wait -Ms 300", "key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      # 可能走過頭：往回退一小步再按
      $null = Invoke-CU @("key_hold -Keys 's' -Ms 600", "wait -Ms 300", "key -Keys 'f'", "wait -Ms 1500")
      if ((Read-RewardState $scr).Dialog) { return $true }
      continue
    }
    $justWalked = $false

    if (-not $mk) {
      $ic = $st.Icon
      if ($ic) {
        # 只有圖示、沒距離字：目標不在畫面中央區（可能在視野側邊或視野外）。
        # 實測：目標偏離中央時圖示就改成貼邊＋箭頭模式，所以固定大轉會左右來回擺盪 → 依偏移量等比例轉。
        # 實測（1920x1080，一圈約 3600 單位）：目標接近畫面中央時圖示「上方」才有「Nm」；偏離中央或在視野外時，
        # 圖示改沿橢圓貼邊＋箭頭、沒有距離字（側邊 x≈216 / 1694，身後在上緣，例 (1233,160)）。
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
          # 在中央卻沒有距離字 → 多半在身後（距離字已由 OneOCR／二值化 OCR 辨識，中央前方目標一般讀得到）；連 2 次才轉半圈
          # 實測：鏡頭仰視時，前方寶箱落在畫面下緣外，圖示貼下緣中央並帶「▼」；鏡頭俯視時則貼上緣。
          # 俯仰歸位不一定可靠（同樣 -4000 有時正常、有時仰視）→ 先往圖示那側調俯仰 2 次，仍無距離字才判定在身後。
          $noTextAhead++
          if ($noTextAhead -le 2) {
            $dyp = if ($ic.Y -gt $cy) { 600 } else { -600 }   # +Y = 鏡頭往下看
            Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) centered w/o distance -> tilt camera $dyp"
            $null = Invoke-CU @("move_rel -X 0 -Y $dyp", "wait -Ms 450")
          } else {
            $noTextAhead = 0
            $u = 1800 * $lastDir
            Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) still no distance after tilting -> behind, turn $u"
            $null = Invoke-CU @("move_rel -X $u -Y 0", "wait -Ms 450")
          }
          continue
        }
        $noTextAhead = 0
        $lastDist = $null
        $lastDir = [math]::Sign($idx)
        if ([math]::Abs($idx) -gt 450 * $k) {
          # 貼側邊：約 60° 外；方向剛翻轉＝上次轉過頭（目標其實在視野內）→ 只轉一半，避免 ±600 來回擺盪
          $mag = if ($script:lastTurnSign -ne 0 -and $lastDir -ne $script:lastTurnSign) { 300 } else { 600 }
          $u = $mag * $lastDir; $script:lastTurnSign = $lastDir
        }
        else { $u = [int][math]::Round($idx * $unitsPerPx * $script:turnGain); Register-Turn $u }   # 偏一點：等比例
        Write-Host "  [nav] step $step | icon at ($($ic.X),$($ic.Y)) w/o distance -> turn $u"
        $null = Invoke-CU @("move_rel -X $u -Y 0", "wait -Ms 450")
        continue
      }
      $misses++
      if ($misses -gt 10) { Write-Host "  [nav] marker lost"; break }
      Write-Host "  [nav] step $step | no marker/icon -> reset pitch + turn"
      Reset-Pitch
      $null = Invoke-CU @("move_rel -X $(350 * $lastDir) -Y 0", "wait -Ms 450")
      continue
    }
    $misses = 0
    $noTextAhead = 0
    # 合理性檢查：上一步只轉向沒前進，距離不可能突然變短 → OCR 漏讀開頭的細「1」（鳴潮實測「12米」讀成「2米」），沿用上次距離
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

    # 已對正：往前走（走 85%，留餘裕再校正一次；遠距離分段走）
    # 近距離走短一點（實測剩 4 m 走 850 ms 會走過頭，寶箱跑到身後）
    if ($mk.Dist -le 1.5) { $ms = 200 }
    elseif ($mk.Dist -le 5) { $ms = [int]($mk.Dist * $msPerMeter * 0.6) }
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



# ---------- 戰鬥／領獎主流程 ----------

# 點「再次挑戰」並確認真的開始下一輪（出現「剩餘敵人數」）；失敗即結束，避免在錯誤畫面空轉
function Invoke-Retry {
  $rx = $script:Scr.L + 1189; $ry = $script:Scr.T + 932
  Write-Host "  Clicking Retry ($rx, $ry)..."
  $out = Invoke-CU @("activate -Text NTE", "click -X $rx -Y $ry", "wait_for -Condition ocr -Text '剩餘敵人數' -Timeout 30")
  if ($out -notmatch 'OK:') { Exit-Script 4 'RETRY_FAILED' }
}

Assert-Healthy
try {
  Write-Heartbeat 'acquire_lease' 'waiting' "display=$Display agent=$AgentId"
  $leaseWaitSec = [math]::Max(60, $MaxTotalMinutes * 60)
  $null = Enter-CUScriptSession $runner $AgentId $Display 'NTE' $script:RepoRoot $script:LeaseCfg.TtlSec $leaseWaitSec {
    Write-Heartbeat 'acquire_lease' 'waiting' "display=$Display waiting_for_other_game"
  }
  $script:LeaseHeld = $true
} catch {
  if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Exit-Script 9 'ABORTED_BY_USER' }
  if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Write-Host $_.Exception.Message; Exit-Script 10 'DAEMON_OUTDATED' }
  Write-Host $_.Exception.Message; Exit-Script 11 'DISPLAY_LEASE_WAIT_TIMEOUT'
}
try {
if ($StartWithRetry) { Invoke-Retry }

# 戰鬥段尾的 OCR：左上任務欄 + 上方「挑戰成功」橫幅
$script:CombatOcr = @("ocr -Rect '$(RectStr 0 250 400 150)'", "ocr -Rect '$(RectStr 560 170 800 140)'")
function Get-NteCombatState([string]$out) {
  $txt = (($out -split "`n" | Where-Object { $_ -match '^\s*"' }) -join ' ') -replace '\s', ''
  if ($txt -match '領取紀念品|領取獎勵|挑戰成功|紀念品') { return 'ended' }
  if ($txt -match '剩餘敵|敵人數|敵人') { return 'combat' }
  return 'unknown'
}

for ($round = 1; $round -le $MaxRounds; $round++) {
  Write-Host "=== Domain Round $round ==="
  Assert-Healthy
  $skipCombat = ($round -eq 1 -and $RewardOnly)
  if ($skipCombat) { Write-Host "  RewardOnly: skipping combat..." }
  else { $null = Invoke-CU @("activate -Text NTE", "key_hold -Keys 'w' -Ms 2400") }

  $combatEnded = $false
  for ($chunk = 1; $chunk -le $MaxCombatChunks -and -not $skipCombat; $chunk++) {
    $cmds = @("activate -Text NTE")
    if ($chunk % 3 -eq 1 -and $chunk -gt 1) {
      $cmds += "key_hold -Keys 'w' -Ms $($rng.Next(450, 750))"
    }
    $cmds += "key -Keys 'e'"
    if ($chunk % 2 -eq 0) { $cmds += "key -Keys 'q'" }
    if ($chunk % 3 -eq 0) { $cmds += "key -Keys 'r'" }

    $ms = 0
    while ($ms -lt 5500) {
      $x = $script:Scr.L + $rng.Next(945, 975)
      $y = $script:Scr.T + $rng.Next(525, 555)
      $cmds += "click -X $x -Y $y"
      $w = if ($rng.Next(10) -eq 0) { $rng.Next(320, 480) } else { $rng.Next(150, 260) }
      $cmds += "wait -Ms $w"
      $ms += $w + 110
    }
    $cmds += "key -Keys 'e'"
    $cmds += $script:CombatOcr

    # 戰鬥結束只認明確證據：任務欄／提示「領取紀念品／領取獎勵」、「挑戰成功」橫幅、或畫面出現寶箱標記。
    # 讀不到字（大招演出藏 HUD、特效）≠ 結束：鳴潮實測舊邏輯因此在還剩敵人時就去找寶箱。
    $st = Get-NteCombatState (Invoke-CU $cmds)
    for ($q = 0; $q -lt 2 -and $st -eq 'unknown'; $q++) {
      $st = Get-NteCombatState (Invoke-CU (@("wait -Ms 300") + $script:CombatOcr))
    }
    if ($st -eq 'unknown') {
      # 寶箱標記只在通關後出現 → 有標記就是結束（通關後有 2–3 分時限，不能一直等字）
      $shot = Invoke-CU @("screenshot -NoGrid")
      $png = $null; foreach ($ln in ($shot -split "`n")) { if ($ln -match '^\s*([A-Za-z]:\\.*\.png)\s*$') { $png = $Matches[1]; break } }
      if ($png -and (Test-Path $png)) {
        if (Find-NteMarker $png) { $st = 'ended-marker' }
        Remove-Item $png -ErrorAction SilentlyContinue
      }
    }
    Write-Host "  Chunk $chunk | state=$st"
    if ($st -like 'ended*') { Write-Host "  Combat ended! ($st)"; $combatEnded = $true; break }
  }
  # 打滿 MaxCombatChunks 仍沒看到結束證據 → 不去找寶箱（避免戰鬥中亂跑），交給人工判斷
  if (-not $skipCombat -and -not $combatEnded) { Exit-Script 8 "COMBAT_UNCONFIRMED (round $round, $MaxCombatChunks chunks)" }

  # 通關後有約 2–3 分領獎時限：在「找寶箱 → 領完獎並確認剩餘體力」期間持有全域 Input Lock（__lock），
  # 避免跨螢幕併行的其他 agent 插隊搶走滑鼠鍵盤與前景焦點；領完或異常退出時立即釋放。
  $rem = -1
  try {
    Enter-RewardInputLock
    $found = Find-And-Open-Reward
    if (-not $found) { Exit-Script 2 "REWARD_NOT_FOUND (round $round)" }
    if ($OpenOnly) { Exit-Script 0 'OPENED (OpenOnly, not claimed)' }

    # Prefer Double Claim (80 stamina) at (1264, 700), fallback to Single Claim (40) at (780, 700)
    # 體力 40–79 時按雙倍會跳「請選擇補充方式」(備用本性像素補充) → 已知體力不足 80 直接按單倍；
    # 未知時若跳出補充窗，按「取消」(650,922) 回領獎窗再按單倍（絕不按「使用」）。
    $remRect = RectStr 1050 800 400 120
    $suppRect = RectStr 300 100 1400 200
    $singleX = $script:Scr.L + 780; $doubleX = $script:Scr.L + 1264; $claimY = $script:Scr.T + 700
    $cancelX = $script:Scr.L + 650; $cancelY = $script:Scr.T + 922
    if ($script:LastStamina -ge 0 -and $script:LastStamina -lt 80) {
      $claimOut = Invoke-CU @("click -X $singleX -Y $claimY", "wait -Ms 1500", "ocr -Rect '$remRect'")
    } else {
      $claimOut = Invoke-CU @("click -X $doubleX -Y $claimY", "wait -Ms 1500", "ocr -Rect '$remRect'")
      if ($claimOut -notmatch '(\d+)\s*/\s*240') {
        $chk = Invoke-CU @("ocr -Rect '$suppRect'")
        if ($chk -match '補\s*充\s*方\s*式') {
          $claimOut = Invoke-CU @("click -X $cancelX -Y $cancelY", "wait -Ms 1200", "click -X $singleX -Y $claimY", "wait -Ms 1500", "ocr -Rect '$remRect'")
        }
      }
    }
    if ($claimOut -match '領\s*取\s*獎\s*勵') {
      $claimOut = Invoke-CU @("click -X $singleX -Y $claimY", "wait -Ms 1500", "ocr -Rect '$remRect'")
    }

    $rem = -1
    if ($claimOut -match '(\d+)\s*/\s*240') { $rem = [int]$Matches[1] }
    if ($rem -lt 0) {
      # 讀不到剩餘體力 = 無法確認是否領到／是否在結算頁 → 再讀一次，仍不行就停，不盲目按再次挑戰
      $again = Invoke-CU @("wait -Ms 1500", "ocr -Rect '$remRect'")
      if ($again -match '(\d+)\s*/\s*240') { $rem = [int]$Matches[1] } else { Exit-Script 7 "CLAIM_UNVERIFIED (round $round)" }
    }
    Write-Host "  Claimed! Remaining stamina: $rem / 240"
    $script:LastStamina = $rem
  } finally {
    Exit-RewardInputLock
  }

  if ($rem -lt 40 -or $round -eq $MaxRounds) {
    Write-Host "  Done ($rem stamina left). Exiting domain..."
    $null = Invoke-CU @("click -X $($script:Scr.L + 728) -Y $($script:Scr.T + 932)", "wait -Ms 4000", "screenshot -Scale 0.5 -Jpeg")
    Exit-Script 0 "DONE ($round rounds, $rem stamina left)"
  } else {
    Invoke-Retry
  }
}
Exit-Script 0 "DONE (MaxRounds $MaxRounds reached)"
} finally {
  Exit-RewardInputLock
  if ($script:LeaseHeld) {
    $script:LeaseHeld = $false
    Exit-CUScriptSession $runner $AgentId $Display
  }
}
