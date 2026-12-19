param([int[]]$Instances = @(0, 2), [double]$MaxMinutes = 8)
# ステラソラ / 星塔旅人：連合大捕物帖／獵影重圍 own target, per instance via ss_lib (ld input tap + screencap OCR):
# claim a HUNTED target (受取/領取獎勵) -> 追跡5回/追蹤5次 (+SKIP) until バトル/前往討伐 -> 戦闘開始/出戰 -> wait for
# the result -> claim again if offered -> stop on the office screen. Start from the lobby or the hunt page.
# Run JP and TW at the same time with ss_parallel.ps1. Last line: RESULT: DONE|INCOMPLETE.
. (Join-Path $PSScriptRoot 'ss_lib.ps1')
SS-Init $Instances
$PopupPat = 'タップ|點選|點擊|空白|獲得アイテム|獲得道具|レベルアップ|等級提升|ランクアップ|戦闘終了|戦闘完了|戰鬥完成|戰鬥結束'
$res = @{}
foreach ($i in $Instances) {
  $tag = $SS_Names[$i]
  $t0 = Get-Date; $battled = $false; $tracks = 0; $claims = 0; $quiet = 0; $done = $false; $unknown = 0
  # open the hunt page: lobby -> 出発 -> 連合大捕物帖
  if (-not (SS-Wait $i '救援参加|協助討伐' 2)) {
    if (-not (SS-Wait $i '魔王.塔' 2 '1000,780,600,120')) { SS-Tap $i 472 54; $null = SS-Wait $i '魔王.塔' 8 '1000,780,600,120' }
    SS-Tap $i 1459 830; Start-Sleep -Milliseconds 2500
    SS-Tap $i 1380 690
    if (-not (SS-Wait $i '救援参加|協助討伐' 15)) { SS-Log "[$tag] FAIL: hunt page not reached"; $res[$i] = 'FAILED (page)'; continue }
  }
  while (((Get-Date) - $t0).TotalMinutes -lt $MaxMinutes) {
    $o = SS-Ocr $i
    $bottom = @($o | Where-Object { $_.Y -gt 770 -and $_.X -gt 1050 })
    $claim  = $bottom | Where-Object { $_.Norm -match '^(受取|領取|領取獎勵)$' } | Select-Object -First 1
    $skip   = $bottom | Where-Object { $_.Norm -match 'SKIP|スキップ|跳過' } | Select-Object -First 1
    $track  = $bottom | Where-Object { $_.Norm -match '追跡|追蹤' } | Select-Object -First 1
    $battle = $bottom | Where-Object { $_.Norm -match '^(バトル|前往討伐)' } | Select-Object -First 1
    $start  = $bottom | Where-Object { $_.Norm -match '戦闘開始|出戰|開始戰鬥' } | Select-Object -First 1
    $office = SS-Find $o '救援参加|協助討伐'
    $pop    = SS-Find $o $PopupPat
    if ($claim) { $claims++; SS-Log "[$tag] claim ($($claim.Norm))"; SS-Tap $i $claim.X $claim.Y; Start-Sleep -Milliseconds 2000; $quiet = 0 }
    elseif ($pop -and -not $office) { SS-Log "[$tag] popup '$($pop.Norm)' -> tap"; SS-Tap $i 800 800; Start-Sleep -Milliseconds 1200; $quiet = 0 }
    elseif ($start) { SS-Log "[$tag] battle start"; SS-Tap $i $start.X $start.Y; $battled = $true; Start-Sleep -Milliseconds 15000 }
    elseif ($skip) { SS-Tap $i $skip.X $skip.Y; Start-Sleep -Milliseconds 1200 }
    elseif ($battle -and -not $battled) { SS-Log "[$tag] target found -> battle ($($battle.Norm))"; SS-Tap $i $battle.X $battle.Y; Start-Sleep -Milliseconds 2500 }
    elseif ($track -and -not $battled) { $tracks++; SS-Log "[$tag] track x5 #$tracks"; SS-Tap $i $track.X $track.Y; Start-Sleep -Milliseconds 2500 }
    elseif ($office -and $battled) { $quiet++; if ($quiet -ge 2) { $done = $true; break }; Start-Sleep -Milliseconds 1500 }
    elseif ($office -and $track -eq $null -and $battle -eq $null) {
      # office without any action button (e.g. no tickets left / already hunted today)
      $quiet++; if ($quiet -ge 3) { SS-Log "[$tag] office idle (no track/battle button)"; $done = $true; break }; Start-Sleep -Milliseconds 1500
    }
    elseif ($pop) { SS-Tap $i 800 800; Start-Sleep -Milliseconds 1200 }
    else {
      $unknown++
      if ($unknown % 8 -eq 0) { SS-Log "[$tag] waiting ($unknown): $((($o | Select-Object -First 5) | ForEach-Object { $_.Norm }) -join ' | ')" }
      Start-Sleep -Milliseconds 2000
    }
  }
  $tix = ($o | Where-Object { $_.Y -lt 90 -and $_.X -gt 1450 -and $_.Norm -match '\d+/60' } | Select-Object -First 1).Norm
  $res[$i] = if ($done) { "ok claims=$claims tracks=$tracks battled=$battled tickets=$tix" } else { "TIMEOUT claims=$claims tracks=$tracks battled=$battled" }
  SS-Log "[$tag] $($res[$i])"
}
$sum = ($Instances | ForEach-Object { "$($SS_Names[$_]): $($res[$_])" }) -join '; '
if (@($Instances | Where-Object { $res[$_] -notmatch '^ok' }).Count) { Write-Host "RESULT: INCOMPLETE ($sum)"; exit 1 }
Write-Host "RESULT: DONE ($sum)"
