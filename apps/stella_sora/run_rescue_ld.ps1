param([int[]]$Instances = @(0, 2), [int]$MaxMinutes = 25)
# ステラソラ / 星塔旅人：連合大捕物帖「救援参加／協助討伐」per-server Android loop (ld input tap + screencap OCR via ss_lib;
# no mouse, works with the synchronizer on/off/broken). Start with both servers on the rescue list.
# Each tick per server: friend prompt -> キャンセル; result/popup -> tap blank; 戦闘開始/出戰 -> tap; rescue list -> row + 救援参加
# (next row if the join did not enter). Done when the top-right ticket counter reads 0/12. Last line: RESULT: DONE|INCOMPLETE.
. (Join-Path $PSScriptRoot 'ss_lib.ps1')
SS-Init $Instances
$rows = @(216, 380, 545)
$st = @{}
foreach ($i in $Instances) { $st[$i] = @{ Done = $false; Tix = -1; Row = 0; Battles = 0; LastJoin = [datetime]::MinValue; Idle = 0 } }
$t0 = Get-Date
while (($Instances | Where-Object { -not $st[$_].Done }).Count -and ((Get-Date) - $t0).TotalMinutes -lt $MaxMinutes) {
  foreach ($i in $Instances) {
    $s = $st[$i]; if ($s.Done) { continue }
    $o = SS-Ocr $i
    $tag = $SS_Names[$i]
    $title = $o | Where-Object { $_.Y -lt 90 -and $_.X -lt 600 -and $_.Norm -match '救援参加|協助討伐' } | Select-Object -First 1
    $tix = $o | Where-Object { $_.Y -lt 90 -and $_.X -gt 1400 -and $_.Norm -match '(\d+)/12' } | Select-Object -First 1
    $friend = SS-Find $o 'フレンドに追加|フレンド申請しますか|新增這位|加為好友|是否新增'
    $end = SS-Find $o '戦闘終了|戰鬥完成|タップして|點選空白|獲得アイテム|獲得道具'
    $start = $o | Where-Object { $_.Y -gt 780 -and $_.X -gt 1300 -and $_.Norm -match '戦闘開始|出戰' } | Select-Object -First 1
    $sweepAsk = SS-Find $o '捕物ライセンス.*掃討|許可證可直接完成'
    if ($sweepAsk) { $s.Battles++; SS-Log "[$tag] sweep confirm #$($s.Battles)"; SS-Tap $i 770 538; Start-Sleep -Milliseconds 400; SS-Tap $i 977 634; $s.LastJoin = [datetime]::MinValue; $s.Idle = 0 }
    elseif ($friend) { SS-Log "[$tag] friend prompt -> cancel"; SS-Tap $i 624 664; $s.Idle = 0 }
    elseif ($end) { SS-Log "[$tag] result: $($end.Norm) -> tap"; SS-Tap $i 800 800; $s.Idle = 0 }
    elseif ($start) { $s.Battles++; SS-Log "[$tag] start battle #$($s.Battles)"; SS-Tap $i $start.X $start.Y; $s.Idle = 0 }
    elseif ($title) {
      $n = -1; if ($tix -and $tix.Norm -match '(\d+)/12') { $n = [int]$Matches[1] }
      $s.Tix = $n
      if ($n -eq 0) { SS-Log "[$tag] tickets 0/12 -> done"; $s.Done = $true; continue }
      if (((Get-Date) - $s.LastJoin).TotalSeconds -lt 6) { continue }  # give the join a moment
      if ($s.LastJoin -ne [datetime]::MinValue -and ((Get-Date) - $s.LastJoin).TotalSeconds -lt 20) { $s.Row = ($s.Row + 1) % $rows.Count; SS-Log "[$tag] join did not enter -> next row $($s.Row)" }
      SS-Log "[$tag] list (tickets=$n) -> row $($s.Row) + join"
      SS-Tap $i 450 $rows[$s.Row]; Start-Sleep -Milliseconds 500; $sweep = $o | Where-Object { $_.Y -gt 740 -and $_.Y -lt 800 -and $_.X -gt 1000 -and $_.X -lt 1260 -and $_.Norm -match '掃討|快速戰鬥' } | Select-Object -First 1
      if ($sweep -and $s.Row -eq 0) { SS-Tap $i $sweep.X $sweep.Y } else { SS-Tap $i 1376 773 }   # 2.3.0 UI: sweep button left, join button right
      $s.LastJoin = Get-Date
    }
    else {
      $s.Idle++
      if ($s.Idle % 10 -eq 0) { SS-Log "[$tag] unknown screen x$($s.Idle): $((($o | Select-Object -First 6) | ForEach-Object { $_.Norm }) -join ' | ')" }
    }
    if ($start -or $end -or $friend) { $s.LastJoin = [datetime]::MinValue; $s.Row = 0 }
  }
  Start-Sleep -Milliseconds 1200
}
$res = ($Instances | ForEach-Object { "$($SS_Names[$_])=$($st[$_].Tix)/12 battles=$($st[$_].Battles)" }) -join ', '
if (($Instances | Where-Object { -not $st[$_].Done }).Count) { "RESULT: INCOMPLETE ($res)"; exit 1 }
"RESULT: DONE ($res)"
