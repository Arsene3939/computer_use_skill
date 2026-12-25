# 等貨幣戰爭戰鬥結算：反覆短暫取租約看一眼，出現結算頁就（可選）按「繼續挑戰」。
[CmdletBinding()]
param([int]$MaxSec=100,[int]$GapSec=4,[switch]$Continue,[int]$AfterMs=4500)
$h=Join-Path $PSScriptRoot 'hsr_do.ps1'
$shots=Join-Path (Split-Path (Split-Path $PSScriptRoot)) 'screenshots'
$t0=Get-Date
while(((Get-Date)-$t0).TotalSeconds -lt $MaxSec){
  $o=(& $h -LeaseWaitSec 60 -SettleMs 300 | Out-String); $code=$LASTEXITCODE
  if($o -match 'ABORTED_BY_USER' -or $code -eq 9){ $o; exit 9 }
  if($o -match 'DAEMON_OUTDATED' -or $code -eq 3){ $o; exit 3 }
  # 結算動畫中（還沒出現按鈕）：快轉後再看一次
  if($o -match '挑戰成功|挑戰結束' -and $o -notmatch '繼續挑戰'){ $o=(& $h -LeaseWaitSec 60 -SettleMs 1500 "click -X 960 -Y 1000" | Out-String) }
  if($o -match '繼續挑戰|返回貨幣戰爭'){
    Copy-Item (Join-Path $shots 'hsr_now.jpg') (Join-Path $shots 'hsr_result.jpg') -Force
    "RESULT after $([int]((Get-Date)-$t0).TotalSeconds)s"
    ($o -split "`r?`n") | Where-Object { $_ -match '^"' }
    if($Continue -and $o -match '挑戰成功' -and $o -match '繼續挑戰'){ '--- next'; (& $h -LeaseWaitSec 60 -SettleMs 200 "click -X 960 -Y 895" "wait -Ms $AfterMs" | Out-String) -split "`r?`n" | Where-Object { $_ -match '^"' } }
    exit 0
  }
  Start-Sleep -Seconds $GapSec
}
'TIMEOUT still fighting'; exit 5