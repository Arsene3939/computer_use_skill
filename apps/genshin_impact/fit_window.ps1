# Align the Genshin client area to a monitor: -X/-Y = monitor top-left (see screen_size), -Width/-Height = client size.
param([Nullable[int]]$X, [Nullable[int]]$Y, [int]$Width = 1920, [int]$Height = 1080)
if ($null -eq $X -or $null -eq $Y) { 'ERROR: -X and -Y are required (monitor top-left, see screen_size)'; exit 1 }
Add-Type -Namespace W -Name U -MemberDefinition @'
[DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr c);
[DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, uint f);
[StructLayout(LayoutKind.Sequential)] public struct R { public int L,T,Rt,B; }
[StructLayout(LayoutKind.Sequential)] public struct P { public int X,Y; }
[DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out R r);
[DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr h, out R r);
[DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr h, ref P p);
'@
[void][W.U]::SetThreadDpiAwarenessContext([IntPtr](-4))
$h=(Get-Process GenshinImpact -ErrorAction SilentlyContinue | Select-Object -First 1).MainWindowHandle
if (-not $h -or $h -eq [IntPtr]::Zero) { 'ERROR: GenshinImpact window not found'; exit 3 }
for($i=0;$i -lt 3;$i++){
  $w=New-Object W.U+R; $c=New-Object W.U+R; $p=New-Object W.U+P
  [void][W.U]::GetWindowRect($h,[ref]$w); [void][W.U]::GetClientRect($h,[ref]$c); [void][W.U]::ClientToScreen($h,[ref]$p)
  "client $($p.X),$($p.Y) $($c.Rt)x$($c.B)"
  if($p.X -eq $X -and $p.Y -eq $Y -and $c.Rt -eq $Width -and $c.B -eq $Height){break}
  $bw=($w.Rt-$w.L)-$c.Rt; $bh=($w.B-$w.T)-$c.B
  [void][W.U]::SetWindowPos($h,[IntPtr]::Zero,$X-($p.X-$w.L),$Y-($p.Y-$w.T),$Width+$bw,$Height+$bh,0x0040)
  Start-Sleep -Milliseconds 500
}
