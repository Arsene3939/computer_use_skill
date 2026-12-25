<#
.SYNOPSIS
  貨幣戰爭：商店已展開時，連續刷新並自動購買指定角色（OCR 名稱比對）。
  拿一次 Display Lease 做完一小段（預設最多 55 秒）就釋放，不必每次刷新都重新排隊。
#>
param([string]$Want='那刻夏|[藿霍]{2}|寒[鴉鸦]|白露', [int]$Rolls=10, [int]$MinGold=6, [int]$HoldSec=55, [string]$Agent='hsr_cw')
$ErrorActionPreference='Stop'
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Run = Join-Path $Root 'run_in_session1.ps1'
. (Join-Path $Root 'apps\_common.ps1')
$cards = 490,760,1028,1297,1565
$shot = "screenshot -NoGrid -Jpeg -Scale 0.6 -Out '$Root\screenshots\hsr_now.jpg'"
function Invoke-Step([string[]]$S){
  $o = (& $Run -AgentId $Agent -Display primary -Batch @S | Out-String)
  if($o -match 'ABORTED_BY_USER'){ throw 'ABORTED_BY_USER' }
  if($o -match 'OUTDATED|LEASE_CONFLICT'){ throw $o }
  $o
}
$bought=@()
[void](Enter-CUScriptSession -RunnerPath $Run -AgentId $Agent -Display primary -WindowQuery 'StarRail' -RepoRoot $Root -MaxWaitSec 150)
$sw=[Diagnostics.Stopwatch]::StartNew()
try {
  $txt = Invoke-Step @('wait -Ms 300','ocr')
  for($i=0;$i -le $Rolls;$i++){
    if($txt -notmatch '收起'){ '商店沒有展開，停止'; break }
    $names=@(); $buy=@(); $gold=$null
    foreach($m in [regex]::Matches($txt,'"([^"]+)" @ \((\d+),(\d+)\)')){
      $t=$m.Groups[1].Value; $x=[int]$m.Groups[2].Value; $y=[int]$m.Groups[3].Value
      if($y -ge 290 -and $y -le 318 -and $t -notmatch '^\W*\d+$' -and $x -lt 1700){
        $names+=$t
        if($t -match $Want){ $buy += ($cards | Sort-Object { [math]::Abs($_-($x+70)) } | Select-Object -First 1); $bought+=$t }
      }
      if($y -ge 905 -and $y -le 930 -and $x -gt 1590 -and $t -match '^\d+$'){ $gold=[int]$t }
    }
    "[{0}] gold={1} {2}{3}" -f $i,$gold,($names -join ' / '),$(if($buy){'  => BUY '+($buy -join ',')})
    $s=@(); foreach($c in $buy){ $s+="click -X $c -Y 180"; $s+='wait -Ms 900' }
    if($null -eq $gold -or $gold -lt $MinGold -or $i -eq $Rolls -or $sw.Elapsed.TotalSeconds -gt $HoldSec){ if($s){ [void](Invoke-Step $s) }; break }
    $txt = Invoke-Step ($s + @('click -X 1617 -Y 505','wait -Ms 900','ocr'))
  }
  [void](Invoke-Step @('wait -Ms 500',$shot))
}
finally { Exit-CUScriptSession $Run $Agent primary }
"held {0:n0}s, bought: {1}" -f $sw.Elapsed.TotalSeconds,($bought -join ', ')
