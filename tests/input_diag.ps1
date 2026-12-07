param([string]$OutFile)
Add-Type @'
using System; using System.Runtime.InteropServices; using System.Text;
public static class D {
  [DllImport("user32.dll", SetLastError=true)] public static extern IntPtr OpenInputDesktop(uint f, bool i, uint a);
  [DllImport("user32.dll", SetLastError=true)] public static extern IntPtr GetThreadDesktop(uint tid);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll", SetLastError=true)] public static extern bool GetUserObjectInformation(IntPtr h, int i, StringBuilder sb, int n, out int need);
  [DllImport("user32.dll", SetLastError=true)] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  public static string Name(IntPtr h) { var sb = new StringBuilder(256); int n; GetUserObjectInformation(h, 2, sb, 256, out n); return sb.ToString(); }
}
'@
$o = @()
$inp = [D]::OpenInputDesktop(0, $false, 0x0100)
$o += "inputDesktop handle=$inp err=$([Runtime.InteropServices.Marshal]::GetLastWin32Error()) name=$(if($inp -ne [IntPtr]::Zero){[D]::Name($inp)})"
$o += "threadDesktop=$([D]::Name([D]::GetThreadDesktop([D]::GetCurrentThreadId())))"
$p = New-Object D+POINT; [void][D]::GetCursorPos([ref]$p); $o += "cursor before=$($p.X),$($p.Y)"
$ok = [D]::SetCursorPos(300, 300); $o += "SetCursorPos ok=$ok err=$([Runtime.InteropServices.Marshal]::GetLastWin32Error())"
Start-Sleep -Milliseconds 300
[void][D]::GetCursorPos([ref]$p); $o += "cursor after=$($p.X),$($p.Y)"
$o += "foreground hwnd=$([D]::GetForegroundWindow())"
[IO.File]::WriteAllLines($OutFile, [string[]]$o)
