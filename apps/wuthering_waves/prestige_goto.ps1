# 「榮耀之丘：激鬥重燃」：從大世界開活動地圖 → 選區 → 選第 n 位決鬥家 → 傳送過去。
# 點擊與延遲抖動、螢幕排隊都沿用 prestige_helper.ps1。
# 用法：prestige_goto.ps1 -Region ice|lahai -Index 2 [-NoTeleport]
# 結果列：RESULT: OK <名字> / RESULT: FAIL <原因>（停在當下畫面，不亂點）
param(
  [ValidateSet('ice','lahai')][string]$Region = 'ice',
  [ValidateRange(1,18)][int]$Index = 1,
  [switch]$NoTeleport
)
$ErrorActionPreference = 'Stop'
$h = Join-Path $PSScriptRoot 'prestige_helper.ps1'
# 整趟只排一次隊：各步驟保留 lease，結束（含失敗）時統一釋放
$cuRoot = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $cuRoot 'apps\_common.ps1')
function Release-Screen { Exit-CUScriptSession (Join-Path $cuRoot 'run_in_session1.ps1') 'ww_prestige' primary }
function Invoke-Steps([string]$s) {
  $r = (& $h -Do $s -KeepLease) -join "`n"
  if ($r -match 'ABORTED|OUTDATED|別處登入') { Write-Output $r; Write-Output 'RESULT: FAIL stopped'; exit 2 }
  return $r
}
try {
$o = Invoke-Steps 'wait:200;look'
# 贏了之後可能還在對話：沒看到血條（大世界）也不是活動地圖就跳過
# 跳過時可能再跳「是否確認跳過」視窗：勾不再提示 → 確認
foreach ($k in 1..5) {
  if ($o -match '確認跳過') { $o = Invoke-Steps 'click:852:597;wait:600;click:1260:678;wait:5500;look'; continue }
  if ($o -match '決鬥家搜尋|\d{4,5}/\d{4,5}') { break }
  $o = Invoke-Steps 'skip;wait:3500;look'
}
if ($o -notmatch '決鬥家搜尋') {
  $o = Invoke-Steps 'key:f5;wait:2800;click:78:524;wait:2200;look'
  $m = $null
  foreach ($k in 0..3) {
    $m = [regex]::Match($o, '榮耀之丘[:：]\s*激鬥[^@]*@ \((\d+),(\d+)\)')
    if ($m.Success -and [int]$m.Groups[1].Value -lt 420) { break }
    $m = $null
    $o = Invoke-Steps 'scroll:300:700:-10;wait:1200;look'
  }
  if (-not $m) { Write-Output $o; Write-Output 'RESULT: FAIL event not in list'; exit 1 }
  $o = Invoke-Steps "click:240:$($m.Groups[2].Value);wait:2000;click:1676:988;wait:3500;look"
  if ($o -notmatch '決鬥家搜尋') { Write-Output $o; Write-Output 'RESULT: FAIL map not open'; exit 1 }
}
$want = if ($Region -eq 'ice') { '冰原地表' } else { '拉海洛' }
$item = if ($Region -eq 'ice') { '1584:302' } else { '1573:230' }
if ($o -notmatch "$want\s*\d+/\d+") {
  $o = Invoke-Steps "click:1794:150;wait:1400;click:$item;wait:2600;look"
  if ($o -notmatch "$want\s*\d+/\d+") { Write-Output $o; Write-Output 'RESULT: FAIL region'; exit 1 }
}
$per = if ($Region -eq 'ice') { 4 } else { 6 }   # 冰原每輪 4 人、拉海洛每輪 6 人
$round = [math]::Floor(($Index - 1) / $per); $row = ($Index - 1) % $per
$tabY = 356 + 98 * $round; $rowY = 356 + 84 * $row
# 左下「賽程獎勵」只在清單收合時出現；已展開就別再點，否則會收起來
$open = if ($o -match '賽程獎勵') { 'click:230:260;wait:1600;' } else { '' }
$o = Invoke-Steps "${open}click:122:$tabY;wait:1300;click:330:$rowY;wait:2300;look"
if ($o -notmatch '首勝獎勵|決鬥家特性') { Write-Output $o; Write-Output 'RESULT: FAIL panel'; exit 1 }
$side = ($o -split "`n") | Where-Object { $_ -match '@ \(1[3-7]\d\d,(\d+)\)' -and [int]$Matches[1] -lt 760 }
Write-Output $side
if ($o -notmatch '"前往"') { Write-Output 'RESULT: FAIL locked'; exit 1 }
if ($NoTeleport) { Write-Output 'RESULT: OK panel'; exit 0 }
$o = Invoke-Steps 'click:1621:1001;wait:16500;look'
Write-Output (($o -split "`n") | Where-Object { $_ -match '[\u4e00-\u9fff]{2,}' })
Write-Output 'RESULT: OK teleported'
} finally { Release-Screen }