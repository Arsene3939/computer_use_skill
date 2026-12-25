# 「激鬥重燃」：走到對手旁 → 出現「決鬥邀請」才按 F → 跳劇情 → 賽前頁確認戰術 → 開打到換牌畫面。
# 用法：prestige_start.ps1 [-Turn 40] [-Walk 900] [-Tactic 千咲]
# -Menu：對手是商人型 NPC（拉海洛 08、10），提示只顯示名字，要按 F 進對話再點「發出決鬥邀請」。須已站在對手旁。
# 結果列：RESULT: OK hand / RESULT: FAIL <原因>（FAIL 時停在當下畫面）
param([int]$Turn = 0, [int]$Walk = 700, [string]$Tactic = '千咲', [int]$Tries = 3, [switch]$Menu)
$ErrorActionPreference = 'Stop'
$h = Join-Path $PSScriptRoot 'prestige_helper.ps1'
if ($Menu) {
  $o = (& $h -Do 'key:f;wait:2600;click:960:1022;wait:1500;click:960:1022;wait:2000;look') -join "`n"
  $Tries = 1
} else {
  $o = (& $h -Do "turn:$Turn;wait:350;hold:w:$Walk;wait:900;look") -join "`n"
}
for ($i = 1; $i -lt $Tries -and $o -notmatch '決[鬥門]邀請|ABORTED|OUTDATED'; $i++) {
  $o = (& $h -Do 'hold:w:350;wait:900;look') -join "`n"
}
if ($o -notmatch '決[鬥門]邀請') { Write-Output $o; Write-Output 'RESULT: FAIL no prompt'; exit 1 }
$go = 'key:f'
if ($Menu) {
  $m = [regex]::Match($o, '決[鬥門]邀請[^@]*@ \((\d+),(\d+)\)')
  if (-not $m.Success) { Write-Output $o; Write-Output 'RESULT: FAIL no prompt'; exit 1 }
  $go = "click:$($m.Groups[1].Value):$($m.Groups[2].Value)"
}
$s = (& $h -Do "$go;wait:2600" -Flow 24) -join "`n"
if ($s -notmatch 'STATE: SETUP') { Write-Output $s; Write-Output 'RESULT: FAIL setup'; exit 1 }
if ($s -notmatch $Tactic) { Write-Output $s; Write-Output 'RESULT: FAIL tactic'; exit 1 }
Write-Output (($s -split "`n") | Where-Object { $_ -match '@ \(1[23]\d\d,' })
$r = & $h -Do 'click:1722:1002;wait:14500;look'
# 偶爾第一下沒點到，還停在選擇挑戰頁就再按一次
if (($r -join '') -match '推薦卡組') { $r = & $h -Do 'click:1722:1002;wait:14500;look' }
if (($r -join '') -match 'ABORTED|OUTDATED') { Write-Output $r; Write-Output 'RESULT: FAIL stopped'; exit 2 }
Write-Output 'RESULT: OK hand'