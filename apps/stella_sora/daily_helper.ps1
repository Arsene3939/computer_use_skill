param(
  [ValidateSet('commissions','procurement','friends','shop','support','tower','tasks','one_date','pre_stamina','post_rescue','close_emus')]
  [string]$Step = 'pre_stamina',
  [switch]$WithGift = $true
)

# ステラソラ / 星塔旅人：雙開同步器日常步驟加速腳本（動態視窗比例座標 + TW/JP OCR 狀態確認）。
# 前提：雙開模擬器（主控「雷電模擬器」右上、從屬「台」左下）已開啟同步器（Ctrl+9）。
# 用法：
#   .\daily_helper.ps1 -Step pre_stamina   # 從大廳依序執行：委託 → 採購 → 好友
#   .\daily_helper.ps1 -Step one_date      # 心鏈「邀約」頁選好角色後，執行單次約會＋送金禮並回到邀約清單
#   .\daily_helper.ps1 -Step post_rescue   # 從大廳依序執行：商城 → 事業支援 → 魔王之塔 → 任務（日課＋週間）
#   .\daily_helper.ps1 -Step close_emus    # 關閉兩台雷電模擬器
#   也支援單獨呼叫 commissions / procurement / friends / shop / support / tower / tasks。
$ErrorActionPreference = 'Stop'
$runner = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'run_in_session1.ps1'

function Invoke-CU([string[]]$Batch) {
  try { $out = & $runner -Batch @Batch 2>&1 } catch { $out = "ERROR: $_" }
  return ($out -join "`n")
}

function Strip-Spaces([string]$s) { return ($s -replace '\s+', '') }

function Get-EmuRects {
  $out = Invoke-CU @("windows")
  $jp = $null; $tw = $null
  foreach ($line in ($out -split "`n")) {
    if ($line -match 'dnplayer\s+\S+\s+\((\d+),(\d+)\)-\((\d+),(\d+)\)') {
      $r = [pscustomobject]@{
        L = [int]$Matches[1]; T = [int]$Matches[2]; R = [int]$Matches[3]; B = [int]$Matches[4]
        W = ([int]$Matches[3] - [int]$Matches[1]); H = ([int]$Matches[4] - [int]$Matches[2])
      }
      if ($line -match '雷電模擬器') { $jp = $r }
      elseif ($line -match '^\s*\*?\s*台\s+') { $tw = $r }
    }
  }
  if (-not $jp -or -not $tw) { Write-Error "EMU_WINDOWS_NOT_FOUND"; exit 2 }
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
function Click-Rel($r, [double]$fx, [double]$fy, [int]$waitMs = 600) {
  $p = Pt $r $fx $fy
  $null = Invoke-CU @("click -X $($p[0]) -Y $($p[1])", "wait -Ms $waitMs")
}
function Ocr-Rel($r, [double]$fx, [double]$fy, [double]$fw, [double]$fh, [int]$scale = 2) {
  $rect = RectStr $r $fx $fy $fw $fh
  return Strip-Spaces (Invoke-CU @("ocr -Rect '$rect' -Scale $scale"))
}

$emus = Get-EmuRects
$jp = $emus.JP; $tw = $emus.TW
$jpTitle = Pt $jp 0.40 0.025
$null = Invoke-CU @("click -X $($jpTitle[0]) -Y $($jpTitle[1])", "wait -Ms 250")

function Go-Home([double]$hx = 0.2869, [double]$hy = 0.1028, [int]$waitMs = 2000) {
  Click-Rel $jp $hx $hy $waitMs
}

function Do-Commissions {
  Write-Host "[step] commissions (依頼/委託)"
  Click-Rel $jp 0.9156 0.1947 2200
  Click-Rel $jp 0.8712 0.8879 2000

  # 若任一服跳出角色額外獎勵對話，各自跳過並關閉獲得道具
  for ($k = 0; $k -lt 4; $k++) {
    $twDlg = Ocr-Rel $tw 0.01 0.04 0.12 0.08
    if ($twDlg -match '跳過') {
      Write-Host "  TW bonus dialogue -> skip"
      Click-Rel $tw 0.0533 0.0623 1000
      Click-Rel $tw 0.4494 0.9034 800
      $null = Invoke-CU @("click -X $($jpTitle[0]) -Y $($jpTitle[1])", "wait -Ms 250")
    }
    $jpDlg = Ocr-Rel $jp 0.01 0.04 0.12 0.08
    if ($jpDlg -match 'スキップ|SKIP') {
      Write-Host "  JP bonus dialogue -> pause sync & skip"
      Click-Rel $jp 0.5968 0.0249 250
      Click-Rel $jp 0.0533 0.0623 1000
      Click-Rel $jp 0.4494 0.9034 800
      Click-Rel $jp 0.5968 0.0249 250
    }
    $twDone = Ocr-Rel $tw 0.20 0.12 0.45 0.12
    if ($twDone -match '委託完成') { break }
    Start-Sleep -Milliseconds 600
  }

  # 再次派遣
  Click-Rel $jp 0.5915 0.8022 2000
  Click-Rel $jp 0.4494 0.9034 800
  Go-Home
}

function Do-Procurement {
  Write-Host "[step] procurement (調達/採購)"
  Click-Rel $jp 0.8535 0.1947 2000
  Click-Rel $jp 0.0586 0.8333 1500
  Click-Rel $jp 0.4494 0.9034 800
  Go-Home
}

function Do-Friends {
  Write-Host "[step] friends (フレンド/好友)"
  Click-Rel $jp 0.8224 0.1059 1500
  Click-Rel $jp 0.1030 0.3349 1200
  Click-Rel $jp 0.7291 0.9190 1200
  Click-Rel $jp 0.4494 0.9034 600
  Click-Rel $jp 0.8712 0.9190 1200
  Go-Home
}

function Do-Shop {
  Write-Host "[step] shop (ショップ/商城)"
  Click-Rel $jp 0.1385 0.2259 2000
  Click-Rel $jp 0.0586 0.8723 1500
  Click-Rel $jp 0.4494 0.9034 800
  Go-Home
}

function Do-Support {
  Write-Host "[step] support (事業支援/基金)"
  Click-Rel $jp 0.1741 0.2259 2200
  # 今日目標 -> 一括受取
  Click-Rel $jp 0.7158 0.8723 1000
  Click-Rel $jp 0.4494 0.9034 600
  # 本週目標 -> 一括受取
  Click-Rel $jp 0.6004 0.4283 600
  Click-Rel $jp 0.7158 0.8723 1000
  Click-Rel $jp 0.4494 0.9034 600
  # 補助物資 / 基金補貼 -> 一括受取
  Click-Rel $jp 0.5027 0.2259 1000
  Click-Rel $jp 0.7158 0.8723 1200
  Click-Rel $jp 0.4494 0.9034 600
  Go-Home
}

function Do-Tower {
  Write-Host "[step] tower (魔王ノ塔)"
  Click-Rel $jp 0.6758 0.9034 6000
  Click-Rel $jp 0.4805 0.7321 1500
  Click-Rel $jp 0.4494 0.9034 1000
  Click-Rel $jp 0.9094 0.6511 2500
  Click-Rel $jp 0.4494 0.9034 800
  Go-Home 0.1075 0.1028 3500
}

function Do-Tasks {
  Write-Host "[step] tasks (任務 日課+週間)"
  Click-Rel $jp 0.7202 0.1947 2000
  # 日課：先一括受取，再領右上 30~150 寶箱（空白點避開下方頁籤）
  Click-Rel $jp 0.8446 0.8333 1200
  Click-Rel $jp 0.2718 0.4673 600
  Click-Rel $jp 0.8623 0.1340 1200
  Click-Rel $jp 0.2718 0.4673 600
  # 週間課題：切換頁籤 -> 一括受取 -> 右上寶箱
  Click-Rel $jp 0.6048 0.9268 800
  Click-Rel $jp 0.8446 0.8333 1200
  Click-Rel $jp 0.2718 0.4673 600
  Click-Rel $jp 0.8623 0.1340 1200
  Click-Rel $jp 0.2718 0.4673 600
  Go-Home
}

function Do-OneDate {
  Write-Host "[step] one_date (邀約＋送金禮)"
  Click-Rel $jp 0.6714 0.9003 1200
  # 若跳出「開始邀約」確認框，各自勾「今日不再提醒」再按確認（兩服勾選框 X 略有差異）
  $twModal = Ocr-Rel $tw 0.12 0.20 0.25 0.10
  if ($twModal -match '開始邀約') {
    Write-Host "  confirm modal detected -> checking 'don't show today' on both"
    Click-Rel $jp 0.5968 0.0249 250   # pause sync
    Click-Rel $jp 0.4254 0.6012 250   # JP checkbox
    Click-Rel $jp 0.5968 0.0249 250   # resume sync
    Click-Rel $tw 0.4352 0.6012 250   # TW checkbox (slave, no sync)
    $null = Invoke-CU @("click -X $($jpTitle[0]) -Y $($jpTitle[1])", "wait -Ms 250")
    Click-Rel $jp 0.5826 0.7165 2200  # 確認
  } else {
    Start-Sleep -Milliseconds 1000
  }
  # 選第 1 個地點 -> 快轉劇情
  Click-Rel $jp 0.8490 0.3972 2200
  Click-Rel $jp 0.8934 0.1558 5000
  if ($WithGift) {
    Click-Rel $jp 0.7336 0.7399 1000  # 贈る / 贈送禮物
    Click-Rel $jp 0.6092 0.5530 400   # 第 2 列第 1 格（通用金禮）
    Click-Rel $jp 0.8224 0.8847 6500  # 贈る
  } else {
    Click-Rel $jp 0.7336 0.8200 2000  # 退出 / 離開
  }
  # 點掉回禮與好感提升畫面，直到 TW 回到「邀約」頁
  for ($k = 0; $k -lt 6; $k++) {
    Click-Rel $jp 0.4494 0.9034 1600
    $twBack = Ocr-Rel $tw 0.03 0.14 0.16 0.08
    if ($twBack -match '邀約') {
      # 多等一次避免 JP 剛升等還卡在好感畫面
      $jpLvl = Ocr-Rel $jp 0.65 0.18 0.25 0.12
      if ($jpLvl -notmatch '信頼度') { break }
    }
  }
}

function Do-CloseEmus {
  Write-Host "[step] close_emus"
  Click-Rel $jp 0.6270 0.0249 300   # stop sync
  Click-Rel $jp 0.9556 0.0249 900   # close JP
  Click-Rel $jp 0.5604 0.5530 1500  # confirm JP close
  Click-Rel $tw 0.9556 0.0249 900   # close TW
  Click-Rel $tw 0.5604 0.5530 1500  # confirm TW close
}

switch ($Step) {
  'commissions' { Do-Commissions }
  'procurement' { Do-Procurement }
  'friends'     { Do-Friends }
  'shop'        { Do-Shop }
  'support'     { Do-Support }
  'tower'       { Do-Tower }
  'tasks'       { Do-Tasks }
  'one_date'    { Do-OneDate }
  'pre_stamina' { Do-Commissions; Do-Procurement; Do-Friends }
  'post_rescue' { Do-Shop; Do-Support; Do-Tower; Do-Tasks }
  'close_emus'  { Do-CloseEmus }
}
Write-Host "RESULT: DONE ($Step)"
