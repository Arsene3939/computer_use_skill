# 「榮耀之丘：激鬥重燃」獅像稜鏡牌組：牌庫只剩稜鏡時的無限循環（每輪能量淨 0、扣對方 1 血）。
# 前提：手上最後一張是稜鏡、能量至少 1、-Slot 是空格、場上聲骸少於 4 隻。
# 每輪用 OCR 核對對方血量，連兩輪沒下降就停（多半是抽到非稜鏡，或格子被占住）。
# 用法：prestige_loop.ps1 -Hand 7 -Slot 1 [-StopHp 0] [-MaxRounds 60]
# 對手會擋零星扣血（伊溫德、阿爾多）時加 -StopCore <耐久>：改看第 4 格核心的耐久（每 2 輪 +1），疊到就停，再自己開戰。
# 結果列：RESULT: CORE <耐久> / RESULT: WIN / RESULT: HP <剩餘血量> / RESULT: STALL / RESULT: STOP
param(
  [Parameter(Mandatory)][ValidateRange(1,7)][int]$Hand,
  [ValidateRange(1,6)][int]$Slot = 1,
  [int]$StopHp = 0,
  [int]$StopCore = 0,
  [ValidateRange(1,200)][int]$MaxRounds = 60,
  [ValidateRange(1,4)][int]$Chunk = 3          # 每幾輪才讓出一次螢幕（少排隊；1 輪約 13 秒）
)
$ErrorActionPreference = 'Stop'
$h = Join-Path $PSScriptRoot 'prestige_helper.ps1'
$cuRoot = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $cuRoot 'apps\_common.ps1')
function Read-Hp([string]$o) {
  $m = [regex]::Match($o, '"(\d+)/\d+" @ \(1[5-9]\d,[34]\d\)')
  if ($m.Success) { [int]$m.Groups[1].Value } else { -1 }
}
function Read-Core([string]$o) {   # 核心放第 4 格時，耐久在 (1220,662) 附近
  $m = [regex]::Match($o, '"(\d+)" @ \(12[0-3]\d,6[5-7]\d\)')
  if ($m.Success) { [int]$m.Groups[1].Value } else { -1 }
}
$last = [int]::MaxValue; $miss = 0; $core = 0
try {
for ($i = 1; $i -le $MaxRounds; $i++) {
  # 剛輪到螢幕時畫面可能還沒恢復，開頭多等一下，免得拖到別張牌
  $lead = if (($i - 1) % $Chunk -eq 0) { 1500 } else { 400 }
  $keep = ($i % $Chunk) -ne 0
  $o = (& $h -Do "click:1000:100;wait:$lead;play:${Hand}/${Hand}:${Slot};wait:3900;treasure:${Slot};wait:3800;look" -KeepLease:$keep) -join "`n"
  if ($o -match 'ABORTED|OUTDATED|別處登入') { Write-Output $o; Write-Output 'RESULT: STOP'; exit 2 }
  if ($o -match '挑戰成功') { Write-Output "RESULT: WIN (round $i)"; exit 0 }
  if ($StopCore -gt 0) {
    $c = Read-Core $o
    Write-Output "$i core=$c"
    if ($c -gt $core) { $core = $c; $miss = 0 } else { $miss++ }
    if ($miss -ge 4) { Write-Output $o; Write-Output 'RESULT: STALL'; exit 1 }
    if ($core -ge $StopCore) { Write-Output "RESULT: CORE $core"; exit 0 }
    continue
  }
  $hp = Read-Hp $o
  if ($hp -lt 0) {   # 讀不到血量＝被卡牌說明面板蓋住：關掉面板重讀，仍沒扣血就停，不再盲目出牌
    $o = (& $h -Do 'click:1000:100;wait:900;look' -KeepLease:$keep) -join "`n"
    $hp = Read-Hp $o
    if ($hp -lt 0 -or $hp -ge $last) { Write-Output "$i hp=$hp"; Write-Output 'RESULT: STALL'; exit 1 }
  }
  Write-Output "$i hp=$hp"
  if ($hp -lt 0 -or $hp -ge $last) {
    $miss++
    if ($miss -ge 2) { Write-Output $o; Write-Output 'RESULT: STALL'; exit 1 }
  } else { $miss = 0; $last = $hp }
  if ($hp -ge 0 -and $hp -le $StopHp) { Write-Output "RESULT: HP $hp"; exit 0 }
}
Write-Output "RESULT: HP $last"
} finally { Exit-CUScriptSession (Join-Path $cuRoot 'run_in_session1.ps1') 'ww_prestige' primary }
