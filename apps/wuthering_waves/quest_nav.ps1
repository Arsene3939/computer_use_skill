<#
.SYNOPSIS
  鳴潮：走向目前追蹤的任務標記（橘色圓環 #FF8B63）。1920x1080。
.DESCRIPTION
  每步：全螢幕截圖找圓環 → 讀左側任務欄「N米」→ 依水平偏移轉鏡頭 → 走一段。
  標記貼邊（無法對中）時固定角度轉；距離沒縮短則側移＋跳。鏡頭、走路時間、停頓都有隨機抖動。
  多個標記同時存在時：-Line <n> 讀任務欄第 n 行的距離，-Side left|right 指定起始標記（之後持續追同一個）。
  結束：RESULT: ARRIVED (exit 0) / STUCK (2) / NO_MARKER (3) / TIMEOUT (4) / ABORTED_BY_USER (9) / DAEMON_OUTDATED (10) / 螢幕租約搶不到或中途遺失 (11)
  與其他遊戲共用主螢幕：整段走路持有 Display Lease（排隊最多 -LeaseWaitSec 秒），結束即釋放。
.EXAMPLE
  quest_nav.ps1 -StopAt 2 -MaxSec 100
  quest_nav.ps1 -StopAt 1 -Line 2 -Side right
#>
param([double]$StopAt = 2, [int]$MaxSec = 100, [double]$MsPerMeter = 215, [switch]$Once, [int]$Line = 1, [ValidateSet("","left","right")][string]$Side = "", [string]$Agent = "ww_prestige", [int]$LeaseWaitSec = 100)
$ErrorActionPreference = 'Stop'
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$Run = Join-Path $Root 'run_in_session1.ps1'
$Png = Join-Path $Root 'screenshots\nav.png'
Add-Type -AssemblyName System.Drawing
if (-not ('QuestMarkers' -as [type])) {
  Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @"
using System; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices;
public static class QuestMarkers {
  // 回傳所有圓環，攤平為 {cx, cy, hits, cx, cy, hits, ...}；以環上取樣點吻合數判定，排除左上小地圖與任務欄
  public static int[] Find(string path) {
    using (var src = new Bitmap(path)) {
      int w = src.Width, h = src.Height;
      var d = src.LockBits(new Rectangle(0,0,w,h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
      var p = new byte[d.Stride*h]; Marshal.Copy(d.Scan0, p, 0, p.Length); src.UnlockBits(d);
      Func<int,int,bool> on = (x,y) => { if (x<0||y<0||x>=w||y>=h) return false; int i=y*d.Stride+x*4;
        return Math.Abs(p[i+2]-255)<=10 && Math.Abs(p[i+1]-139)<=14 && Math.Abs(p[i]-99)<=16; };
      var c = new System.Collections.Generic.List<int[]>();
      for (int y=40; y<h-60; y++) for (int x=40; x<w-40; x++) {
        if (x<330 && y<400) continue;
        if (!on(x-14,y) || !on(x+14,y)) continue;
        int n=0; for (int k=0;k<24;k++) { double a=k*Math.PI/12; bool hit=false;
          for (int r=13;r<=15 && !hit;r++) hit = on(x+(int)Math.Round(r*Math.Cos(a)), y+(int)Math.Round(r*Math.Sin(a)));
          if (hit) n++; }
        if (n<15) continue;
        int j = c.FindIndex(q => Math.Abs(q[0]-x)<30 && Math.Abs(q[1]-y)<30);
        if (j<0) c.Add(new int[]{x,y,n}); else if (n>c[j][2]) c[j]=new int[]{x,y,n};
      }
      var o = new System.Collections.Generic.List<int>(); foreach (var q in c) o.AddRange(q); return o.ToArray();
    }
  }
}
"@
}
function RandN([double]$a, [double]$b) { $r = ((Get-Random -Minimum 0.0 -Maximum 1.0) + (Get-Random -Minimum 0.0 -Maximum 1.0)) / 2; [int]($a + $r * ($b - $a)) }
. (Join-Path $Root 'apps\_common.ps1')
function Stop-Lease([string]$m) {   # Write-Host：呼叫端會吞掉函式輸出
  Write-Host "RESULT: $m"
  if ($m -match 'ABORTED_BY_USER') { exit 9 } elseif ($m -match 'DAEMON_OUTDATED') { exit 10 } else { exit 11 }
}
function CU([string[]]$c) {
  try { Renew-CUScriptSession $Run $Agent primary } catch { Stop-Lease "$($_.Exception.Message)" }
  $o = (& $Run -AgentId $Agent -Display primary -Batch @c | Out-String)
  if ($o -match 'ABORTED_BY_USER|DAEMON_OUTDATED|DISPLAY_LEASE_(DENIED|CONFLICT)') { Stop-Lease $o.Trim() }
  $o
}
function Look {
  $o = CU @("wait -Ms $(RandN 250 480)", "screenshot -NoGrid -Out '$Png'", "ocr -Rect '0,260,420,240'", "ocr -Rect '1180,420,420,300'")
  $a = [QuestMarkers]::Find($Png); $all = @()
  for ($i = 0; $i -lt $a.Count; $i += 3) { $all += ,@($a[$i], $a[$i + 1], $a[$i + 2]) }
  $m = @(-1, -1, 0)
  if ($all.Count) {
    if ($Side -and $null -eq $script:aim) { $m = @($all | Sort-Object { $_[0] })[$(if ($Side -eq "left") { 0 } else { -1 })] }
    else { $ax = if ($null -eq $script:aim) { 960 } else { $script:aim }; $m = @($all | Sort-Object { [math]::Abs($_[0] - $ax) })[0] }
  }
  $dist = $null; $ds = @([regex]::Matches($o, '(\d+)\s*米')); if ($ds.Count) { $dist = [double]$ds[[math]::Min($Line, $ds.Count) - 1].Groups[1].Value }
  $f = $o -match '(?m)^"F"|^"F\s'
  [pscustomobject]@{ X = $m[0]; Y = $m[1]; Hits = $m[2]; Dist = $dist; F = $f }
}
try { [void](Enter-CUScriptSession -RunnerPath $Run -AgentId $Agent -Display primary -WindowQuery 'Client-Win64-Shipping' -RepoRoot $Root -MaxWaitSec $LeaseWaitSec) }
catch { Stop-Lease "$($_.Exception.Message)" }
try {
$script:aim = $null; $t0 = Get-Date; $last = $null; $stuck = 0; $miss = 0; $edge = 0
[void](CU @('activate -Text Client-Win64-Shipping'))
while (((Get-Date) - $t0).TotalSeconds -lt $MaxSec) {
  $s = Look
  Write-Output ("[{0:N0}s] marker=({1},{2}) hits={3} dist={4} F={5}" -f ((Get-Date) - $t0).TotalSeconds, $s.X, $s.Y, $s.Hits, $s.Dist, $s.F)
  if ($Once) { exit 0 }
  if ($null -ne $s.Dist -and $s.Dist -le $StopAt) { "RESULT: ARRIVED dist=$($s.Dist) F=$($s.F)"; exit 0 }
  if ($s.Hits -lt 15) {
    $miss++; if ($miss -ge 8) { 'RESULT: NO_MARKER'; exit 3 }
    [void](CU @("move_rel -X $(RandN 480 620) -Y 0 -Steps $(RandN 10 16)")); continue
  }
  $miss = 0; $dx = $s.X - 960; $script:aim = 960   # 轉完鏡頭後目標應接近中央
  $isEdge = ([math]::Abs($dx) -gt 420) -or ($s.Y -gt 760)
  if ($isEdge) {
    $edge++; $sg = if ($dx -ge 0) { 1 } else { -1 }
    [void](CU @("move_rel -X $($sg * ($tn = RandN 380 520)) -Y 0 -Steps $(RandN 10 16)")); $script:aim = $s.X - $sg * $tn; if ($edge -lt 14) { continue }
  }
  $edge = 0; $cmd = @()
  if ([math]::Abs($dx) -gt 45) { $cmd += "move_rel -X $([int]($dx * 0.9) + (RandN -12 12)) -Y 0 -Steps $(RandN 6 11)"; $cmd += "wait -Ms $(RandN 120 260)" }
  if ($null -ne $last -and $null -ne $s.Dist -and $s.Dist -gt $last - [math]::Min(1.5, [math]::Max(0.5, $last * 0.12))) {
    $stuck++; if ($stuck -ge 6) { "RESULT: STUCK dist=$($s.Dist)"; exit 2 }
    $strafe = if ($stuck % 4 -in 1, 2) { 'd' } else { 'a' }   # 同側連試 2 次再換邊，避免原地左右抵銷
    $cmd += "key_hold -Keys $strafe -Ms $(RandN 500 900)"; if ($stuck -eq 4) { $cmd += 'key -Keys space' }   # 少跳：貼牆跳會抓牆爬上去
  } else { $stuck = 0 }
  $d = if ($null -ne $s.Dist) { $s.Dist } else { 12 }
  $ms = [math]::Min(4200, [math]::Max(260, ($d - 1.5) * $MsPerMeter * 0.85))
  $cmd += "key_hold -Keys w -Ms $(RandN ($ms * 0.92) ($ms * 1.06))"
  [void](CU $cmd); $last = $s.Dist
}
'RESULT: TIMEOUT'; exit 4
} finally { Exit-CUScriptSession $Run $Agent primary }