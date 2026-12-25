<#
.SYNOPSIS
  崩鐵單段操作：取得 Display Lease -> activate 遊戲 -> 執行步驟 -> OCR／截圖 -> 釋放 lease。
  與其他遊戲共用主螢幕時使用；步驟語法同 computer_use.ps1 的 -Batch 字串。
.EXAMPLE
  hsr_do.ps1 "key -Keys f4" "wait -Ms 1500"
  hsr_do.ps1 -NoOcr -Rect '0,0,960,540' -Scale 1
#>
[CmdletBinding(PositionalBinding=$false)]
param(
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Steps = @(),
  [string]$Window = 'StarRail',
  [string]$Out = '',
  [string]$Rect = '',
  [double]$Scale = 0.6,
  [int]$SettleMs = 800,
  [switch]$NoOcr,
  [switch]$NoShot,
  [string]$Agent = 'hsr_cw',
  [int]$LeaseWaitSec = 150
)
$ErrorActionPreference = 'Stop'
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Run = Join-Path $Root 'run_in_session1.ps1'
if (-not $Out) { $Out = Join-Path $Root 'screenshots\hsr_now.jpg' }
. (Join-Path $Root 'apps\_common.ps1')

$b = New-Object System.Collections.Generic.List[string]
foreach ($s in $Steps) { if ($s) { $b.Add($s) } }
$b.Add("wait -Ms $SettleMs")
$r = if ($Rect) { " -Rect '$Rect'" } else { '' }
if (-not $NoOcr) { $b.Add("ocr$r") }
if (-not $NoShot) { $b.Add("screenshot -NoGrid -Jpeg -Scale $Scale -Out '$Out'$r") }

try { [void](Enter-CUScriptSession -RunnerPath $Run -AgentId $Agent -Display primary -WindowQuery $Window -RepoRoot $Root -MaxWaitSec $LeaseWaitSec) }
catch {
  $m = "$($_.Exception.Message)"; Write-Output "RESULT: $m"
  if ($m -match 'ABORTED') { exit 9 } elseif ($m -match 'OUTDATED') { exit 3 } else { exit 11 }
}
try {
  $arr = $b.ToArray(); $o = (& $Run -AgentId $Agent -Display primary -Batch @arr | Out-String)
  Write-Output $o
  if ($o -match 'ABORTED_BY_USER') { exit 9 }
  if ($o -match 'DAEMON_OUTDATED') { exit 3 }
}
finally { Exit-CUScriptSession $Run $Agent primary }
