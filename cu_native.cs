// Native layer for computer_use.ps1 (compiled once to bin\cu_native.dll by the script).
// C# 5 only (Windows PowerShell 5.1 / .NET Framework CodeDom compiler).
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.IO;
using System.Text;
using System.Threading;
using System.Windows.Automation;

namespace CU {

public static class Native {
  [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
  [StructLayout(LayoutKind.Explicit)] public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public InputUnion u; }
  [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

  [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] inputs, int size);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder sb, int max);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
  [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h, uint flags);
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint a, uint b, bool attach);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr h, int attr, out int val, int size);
  [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
  [DllImport("user32.dll")] static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] static extern IntPtr MonitorFromWindow(IntPtr h, uint flags);
  [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(POINT p, uint flags);
  public delegate bool MonitorEnumProc(IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr data);
  [DllImport("user32.dll")] static extern bool EnumDisplayMonitors(IntPtr hdc, IntPtr clip, MonitorEnumProc cb, IntPtr data);
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct MONITORINFOEX { public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string szDevice; }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool GetMonitorInfo(IntPtr hMon, ref MONITORINFOEX mi);

  // Per-monitor DPI awareness so screenshots, UIA rects and SendInput all use physical pixels on every display.
  public static void InitDpi() {
    try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch { }
    SetProcessDPIAware();
  }

  public class Display { public int Index; public string Device; public bool Primary; public RECT Bounds; public RECT Work; }
  public static List<Display> Displays() {
    var list = new List<Display>();
    EnumDisplayMonitors(IntPtr.Zero, IntPtr.Zero, delegate (IntPtr hMon, IntPtr hdc, ref RECT r, IntPtr d) {
      var mi = new MONITORINFOEX(); mi.cbSize = Marshal.SizeOf(typeof(MONITORINFOEX));
      GetMonitorInfo(hMon, ref mi);
      list.Add(new Display { Device = mi.szDevice, Primary = (mi.dwFlags & 1) != 0, Bounds = mi.rcMonitor, Work = mi.rcWork });
      return true;
    }, IntPtr.Zero);
    list.Sort(delegate (Display a, Display b) { return a.Primary == b.Primary ? a.Bounds.Left.CompareTo(b.Bounds.Left) : (a.Primary ? -1 : 1); });
    for (int i = 0; i < list.Count; i++) list[i].Index = i;   // 0 = primary, 1.. = others left->right
    return list;
  }

  // Move a top-level window onto a display's work area (optionally maximized there).
  public static void MoveToDisplay(IntPtr h, Display d, bool maximize) {
    ShowWindow(h, 9); // restore first, otherwise a maximized window stays on its monitor
    Thread.Sleep(100);
    RECT w = d.Work; int mw = w.Right - w.Left, mh = w.Bottom - w.Top;
    SetWindowPos(h, IntPtr.Zero, w.Left + mw / 10, w.Top + mh / 10, mw * 8 / 10, mh * 8 / 10, 0x0004 /*NOZORDER*/);
    Thread.Sleep(100);
    if (maximize) ShowWindow(h, 3);
  }

  public static int VX { get { return GetSystemMetrics(76); } }
  public static int VY { get { return GetSystemMetrics(77); } }
  public static int VW { get { return GetSystemMetrics(78); } }
  public static int VH { get { return GetSystemMetrics(79); } }

  const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
  const uint LEFTDOWN = 0x2, LEFTUP = 0x4, RIGHTDOWN = 0x8, RIGHTUP = 0x10, WHEEL = 0x800;
  const uint KEYUP = 0x2, UNICODE = 0x4;

  static void Send(INPUT i) { SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT))); }
  static void Mouse(uint flags, uint data) { var i = new INPUT { type = INPUT_MOUSE }; i.u.mi.dwFlags = flags; i.u.mi.mouseData = data; Send(i); }

  // Real mouse-move event. Apps like the new Paint (WinUI) ignore presses that follow a bare
  // SetCursorPos "teleport" - this is exactly why Windows-MCP's Click/Drag were unreliable there.
  public static void MoveAbs(int x, int y) {
    // coordinates are global (virtual desktop) pixels; normalize over the whole virtual desktop
    var i = new INPUT { type = INPUT_MOUSE };
    i.u.mi.dx = (int)Math.Round((x - VX) * 65535.0 / (VW - 1)); i.u.mi.dy = (int)Math.Round((y - VY) * 65535.0 / (VH - 1));
    i.u.mi.dwFlags = 0x0001 | 0x8000 | 0x4000; // MOVE | ABSOLUTE | VIRTUALDESK
    Send(i);
  }
  public static void MoveRel(int dx, int dy, int steps) {
    steps = Math.Max(1, steps);
    int sentX = 0, sentY = 0;
    for (int s = 1; s <= steps; s++) {
      int tx = dx * s / steps, ty = dy * s / steps;
      var i = new INPUT { type = INPUT_MOUSE };
      i.u.mi.dx = tx - sentX; i.u.mi.dy = ty - sentY;
      i.u.mi.dwFlags = 0x0001; // MOVE (relative, for 3D camera rotation)
      Send(i);
      sentX = tx; sentY = ty;
      if (steps > 1) Thread.Sleep(5);
    }
  }
  // Glide from the current position to (x,y) so hover/enter events fire before any press.
  public static void Move(int x, int y) {
    POINT p; GetCursorPos(out p);
    int steps = Math.Max(1, Math.Min(15, (Math.Abs(x - p.X) + Math.Abs(y - p.Y)) / 40));
    for (int s = 1; s <= steps; s++) { MoveAbs(p.X + (x - p.X) * s / steps, p.Y + (y - p.Y) * s / steps); Thread.Sleep(5); }
    Thread.Sleep(30);
  }
  public static void LeftDown() { Mouse(LEFTDOWN, 0); }
  public static void LeftUp() { Mouse(LEFTUP, 0); }
  public static void Click(int x, int y) { Move(x, y); LeftDown(); Thread.Sleep(40); LeftUp(); }
  public static void RightClick(int x, int y) { Move(x, y); Mouse(RIGHTDOWN, 0); Thread.Sleep(40); Mouse(RIGHTUP, 0); }
  public static void Wheel(int clicks) { Mouse(WHEEL, (uint)(clicks * 120)); }
  public static void GlideTo(int x0, int y0, int x1, int y1, int steps) {
    for (int s = 1; s <= steps; s++) { MoveAbs(x0 + (x1 - x0) * s / steps, y0 + (y1 - y0) * s / steps); Thread.Sleep(10); }
  }

  public static void Key(ushort vk, bool up) { var i = new INPUT { type = INPUT_KEYBOARD }; i.u.ki.wVk = vk; i.u.ki.dwFlags = up ? KEYUP : 0; Send(i); }
  public static void TypeChar(char c) {
    var d = new INPUT { type = INPUT_KEYBOARD }; d.u.ki.wScan = c; d.u.ki.dwFlags = UNICODE;
    var u = new INPUT { type = INPUT_KEYBOARD }; u.u.ki.wScan = c; u.u.ki.dwFlags = UNICODE | KEYUP;
    Send(d); Send(u);
  }

  // Reliable foreground switch (Windows-MCP technique): attach to the foreground thread's input queue.
  public static bool ForceForeground(IntPtr h, bool maximize) {
    if (IsIconic(h)) ShowWindow(h, 9);
    if (maximize) ShowWindow(h, 3);
    IntPtr fg = GetForegroundWindow();
    uint dummy;
    uint fgThread = GetWindowThreadProcessId(fg, out dummy);
    uint myThread = GetCurrentThreadId();
    uint targetThread = GetWindowThreadProcessId(h, out dummy);
    bool a1 = fgThread != myThread && AttachThreadInput(myThread, fgThread, true);
    bool a2 = targetThread != myThread && AttachThreadInput(myThread, targetThread, true);
    BringWindowToTop(h);
    bool ok = SetForegroundWindow(h);
    if (a2) AttachThreadInput(myThread, targetThread, false);
    if (a1) AttachThreadInput(myThread, fgThread, false);
    return ok || GetForegroundWindow() == h;
  }
}

public class Win {
  public long Hwnd; public string Title; public string Class; public int Pid; public string Process;
  public string State; public bool Foreground; public int Left, Top, Right, Bottom;
}

public class Elem {
  public int Label; public string Window; public long Hwnd; public string Type; public string Name;
  public string State; public int Left, Top, Right, Bottom, X, Y; public bool Interactive;
}

public static class Uia {
  public static string LastDebug = "";
  static readonly ControlType[] InteractiveTypes = new ControlType[] {
    ControlType.Button, ControlType.SplitButton, ControlType.MenuItem, ControlType.ListItem, ControlType.Edit,
    ControlType.CheckBox, ControlType.RadioButton, ControlType.ComboBox, ControlType.Hyperlink, ControlType.TabItem,
    ControlType.TreeItem, ControlType.DataItem, ControlType.HeaderItem, ControlType.Spinner, ControlType.Slider,
    ControlType.Document
  };

  static bool IsCloaked(IntPtr h) { int v; return DwmOk(Native.DwmGetWindowAttribute(h, 14, out v, 4)) && v != 0; }
  static bool DwmOk(int hr) { return hr == 0; }

  // Visible, uncloaked top-level windows in Z-order (topmost first).
  public static List<Win> Windows() {
    var list = new List<Win>();
    IntPtr fg = Native.GetForegroundWindow();
    Native.EnumWindows(delegate (IntPtr h, IntPtr l) {
      if (!Native.IsWindowVisible(h) || IsCloaked(h)) return true;
      var sb = new StringBuilder(512); Native.GetWindowText(h, sb, 512);
      var cb = new StringBuilder(256); Native.GetClassName(h, cb, 256);
      string title = sb.ToString(), cls = cb.ToString();
      bool tray = cls == "Shell_TrayWnd" || cls == "Shell_SecondaryTrayWnd";
      if (title.Length == 0 && !tray) return true;
      Native.RECT r; Native.GetWindowRect(h, out r);
      if (r.Right - r.Left <= 1 || r.Bottom - r.Top <= 1) return true;
      uint pid; Native.GetWindowThreadProcessId(h, out pid);
      string pname = "";
      try { pname = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName; } catch { }
      list.Add(new Win {
        Hwnd = h.ToInt64(), Title = tray ? (cls == "Shell_TrayWnd" ? "Taskbar" : "Taskbar (secondary)") : title, Class = cls, Pid = (int)pid,
        Process = pname, Foreground = h == fg,
        State = Native.IsIconic(h) ? "minimized" : (Native.IsZoomed(h) ? "maximized" : "normal"),
        Left = r.Left, Top = r.Top, Right = r.Right, Bottom = r.Bottom
      });
      return true;
    }, IntPtr.Zero);
    return list;
  }

  static string Short(string s, int n) { s = (s ?? "").Replace("\r", " ").Replace("\n", " ").Trim(); return s.Length > n ? s.Substring(0, n) + "..." : s; }

  static object Cached(AutomationElement e, AutomationProperty p) {
    try { object v = e.GetCachedPropertyValue(p, true); return v == AutomationElement.NotSupported ? null : v; } catch { return null; }
  }

  // Collect visible elements of the matching windows. interactiveOnly=false also returns Text elements.
  // An element is dropped if another window covers its center (occlusion check via WindowFromPoint).
  public static List<Elem> Collect(string windowFilter, bool includeText) {
    return Collect(windowFilter, includeText, Native.VX, Native.VY, Native.VX + Native.VW, Native.VY + Native.VH);
  }
  // Only elements whose center lies inside [l,t,r,b) (e.g. one display) are returned.
  public static List<Elem> Collect(string windowFilter, bool includeText, int l, int t, int r2, int b) {
    var result = new List<Elem>();
    var conds = new List<Condition>();
    foreach (var ctype in InteractiveTypes) conds.Add(new PropertyCondition(AutomationElement.ControlTypeProperty, ctype));
    if (includeText) conds.Add(new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text));
    var orCond = new OrCondition(conds.ToArray());
    var cond = new AndCondition(
      new PropertyCondition(AutomationElement.IsControlElementProperty, true),
      new PropertyCondition(AutomationElement.IsOffscreenProperty, false),
      new PropertyCondition(AutomationElement.IsEnabledProperty, true),
      orCond);
    // Loose fallback for toolkits (Qt etc.) whose UIA providers report IsControlElement/IsEnabled as
    // NotSupported - strict server-side conditions then match nothing. Client-side filtering below
    // treats NotSupported (null) as pass. A wider ControlType set includes container types too.
    var wide = new List<Condition>(conds);
    ControlType[] extra = new ControlType[] { ControlType.Pane, ControlType.Custom, ControlType.Group, ControlType.Image, ControlType.Window };
    foreach (var ctype in extra) wide.Add(new PropertyCondition(AutomationElement.ControlTypeProperty, ctype));
    var looseCond = new OrCondition(wide.ToArray());

    var cache = new CacheRequest();
    cache.AutomationElementMode = AutomationElementMode.None;
    cache.TreeScope = TreeScope.Element;
    cache.Add(AutomationElement.NameProperty); cache.Add(AutomationElement.ControlTypeProperty);
    cache.Add(AutomationElement.BoundingRectangleProperty); cache.Add(AutomationElement.AutomationIdProperty);
    cache.Add(AutomationElement.HasKeyboardFocusProperty); cache.Add(AutomationElement.AcceleratorKeyProperty);
    cache.Add(AutomationElement.IsControlElementProperty); cache.Add(AutomationElement.IsOffscreenProperty);
    cache.Add(AutomationElement.IsEnabledProperty);
    cache.Add(TogglePattern.ToggleStateProperty); cache.Add(SelectionItemPattern.IsSelectedProperty);
    cache.Add(ValuePattern.ValueProperty); cache.Add(ExpandCollapsePattern.ExpandCollapseStateProperty);

    foreach (var w in Windows()) {
      if (w.State == "minimized") continue;
      // skip windows that don't intersect the requested region at all
      if (w.Right <= l || w.Left >= r2 || w.Bottom <= t || w.Top >= b) continue;
      if (!string.IsNullOrEmpty(windowFilter)) {
        if (w.Title.IndexOf(windowFilter, StringComparison.OrdinalIgnoreCase) < 0 &&
            w.Process.IndexOf(windowFilter, StringComparison.OrdinalIgnoreCase) < 0) continue;
      }
      IntPtr hwnd = new IntPtr(w.Hwnd);
      AutomationElementCollection found;
      try {
        var root = AutomationElement.FromHandle(hwnd);   // full (live) element - must be outside the None-mode cache
        using (cache.Activate()) { found = root.FindAll(TreeScope.Descendants, cond); }
        if (found.Count == 0) { using (cache.Activate()) { found = root.FindAll(TreeScope.Descendants, looseCond); } }
      } catch (Exception ex) { LastDebug += w.Title + ": FindAll " + ex.GetType().Name + " " + ex.Message + "\n"; continue; }
      int nOcc = 0, nErr = 0, nFlag = 0; string firstErr = "";

      foreach (AutomationElement e in found) {
        try {
          // client-side flag filter: explicit true/false respected, NotSupported (null) passes (loose pass apps)
          object fl;
          if ((fl = Cached(e, AutomationElement.IsOffscreenProperty)) != null && (bool)fl) { nFlag++; continue; }
          if ((fl = Cached(e, AutomationElement.IsEnabledProperty)) != null && !(bool)fl) { nFlag++; continue; }
          if ((fl = Cached(e, AutomationElement.IsControlElementProperty)) != null && !(bool)fl) { nFlag++; continue; }
          object rv = Cached(e, AutomationElement.BoundingRectangleProperty);
          if (rv == null) continue;
          var r = (System.Windows.Rect)rv;
          if (r.IsEmpty || r.Width < 2 || r.Height < 2) continue;
          int cx = (int)(r.Left + r.Width / 2), cy = (int)(r.Top + r.Height / 2);
          if (cx < l || cy < t || cx >= r2 || cy >= b) continue;
          // occlusion: the window under the element's center must be this window
          var pt = new Native.POINT { X = cx, Y = cy };
          IntPtr top = Native.GetAncestor(Native.WindowFromPoint(pt), 2 /*GA_ROOT*/);
          if (top != hwnd) { nOcc++; continue; }

          var ct = (ControlType)Cached(e, AutomationElement.ControlTypeProperty);
          string type = ct.ProgrammaticName.Replace("ControlType.", "");
          string name = Short((string)Cached(e, AutomationElement.NameProperty), 80);
          if (name.Length == 0) name = Short((string)Cached(e, AutomationElement.AutomationIdProperty), 60);
          if (type == "Text" && name.Length == 0) continue;

          var st = new List<string>();
          object v;
          if ((v = Cached(e, TogglePattern.ToggleStateProperty)) != null) st.Add("toggle:" + (((ToggleState)v) == ToggleState.On ? "on" : "off"));
          if ((v = Cached(e, SelectionItemPattern.IsSelectedProperty)) != null && (bool)v) st.Add("selected");
          if ((v = Cached(e, ExpandCollapsePattern.ExpandCollapseStateProperty)) != null) st.Add(((ExpandCollapseState)v).ToString().ToLower());
          if ((v = Cached(e, AutomationElement.HasKeyboardFocusProperty)) != null && (bool)v) st.Add("focused");
          if ((v = Cached(e, ValuePattern.ValueProperty)) != null && ((string)v).Length > 0) st.Add("value:\"" + Short((string)v, 40) + "\"");
          if ((v = Cached(e, AutomationElement.AcceleratorKeyProperty)) != null && ((string)v).Length > 0) st.Add("shortcut:" + v);

          result.Add(new Elem {
            Window = w.Title, Hwnd = w.Hwnd, Type = type, Name = name, State = string.Join(" ", st.ToArray()),
            Left = (int)r.Left, Top = (int)r.Top, Right = (int)r.Right, Bottom = (int)r.Bottom, X = cx, Y = cy,
            Interactive = type != "Text"
          });
        } catch (Exception ex) { nErr++; if (firstErr.Length == 0) firstErr = ex.GetType().Name + ": " + ex.Message; }
      }
      LastDebug += string.Format("{0}: found={1} occluded={2} flagged={3} errors={4} {5}\n", w.Title, found.Count, nOcc, nFlag, nErr, firstErr);
    }
    int label = 1;
    foreach (var el in result) if (el.Interactive) el.Label = label++;
    return result;
  }
}

// Cheap screen sampling for wait_change / wait_stable / pixel checks (no PNG, no PowerShell loops).
public static class Img {
  public const int TW = 128, TH = 72;

  // grayscale thumbnail (TW x TH) of a global screen rectangle
  public static byte[] Thumb(int x, int y, int w, int h) {
    using (var full = new System.Drawing.Bitmap(w, h, System.Drawing.Imaging.PixelFormat.Format24bppRgb))
    using (var small = new System.Drawing.Bitmap(TW, TH, System.Drawing.Imaging.PixelFormat.Format24bppRgb)) {
      using (var g = System.Drawing.Graphics.FromImage(full)) g.CopyFromScreen(x, y, 0, 0, new System.Drawing.Size(w, h));
      using (var g = System.Drawing.Graphics.FromImage(small)) {
        g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.Bilinear;
        g.DrawImage(full, 0, 0, TW, TH);
      }
      var d = small.LockBits(new System.Drawing.Rectangle(0, 0, TW, TH), System.Drawing.Imaging.ImageLockMode.ReadOnly,
        System.Drawing.Imaging.PixelFormat.Format24bppRgb);
      var raw = new byte[d.Stride * TH];
      Marshal.Copy(d.Scan0, raw, 0, raw.Length);
      small.UnlockBits(d);
      var gray = new byte[TW * TH];
      for (int r = 0; r < TH; r++)
        for (int c = 0; c < TW; c++) {
          int i = r * d.Stride + c * 3;
          gray[r * TW + c] = (byte)((raw[i] * 29 + raw[i + 1] * 150 + raw[i + 2] * 77) >> 8);
        }
      return gray;
    }
  }

  // fraction of thumbnail pixels (0..1) whose gray level differs by more than 12
  public static double Diff(byte[] a, byte[] b) {
    int n = 0;
    for (int i = 0; i < a.Length; i++) if (Math.Abs(a[i] - b[i]) > 12) n++;
    return (double)n / a.Length;
  }

  [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc, int x, int y);

  // "RRGGBB" of one global screen pixel
  public static string Pixel(int x, int y) {
    IntPtr dc = GetDC(IntPtr.Zero);
    uint c = GetPixel(dc, x, y);
    ReleaseDC(IntPtr.Zero, dc);
    return string.Format("{0:X2}{1:X2}{2:X2}", c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF);
  }

  public static int ColorDistance(string a, string b) {
    int ra = Convert.ToInt32(a.Substring(0, 2), 16), ga = Convert.ToInt32(a.Substring(2, 2), 16), ba = Convert.ToInt32(a.Substring(4, 2), 16);
    int rb = Convert.ToInt32(b.Substring(0, 2), 16), gb = Convert.ToInt32(b.Substring(2, 2), 16), bb = Convert.ToInt32(b.Substring(4, 2), 16);
    return Math.Max(Math.Abs(ra - rb), Math.Max(Math.Abs(ga - gb), Math.Abs(ba - bb)));
  }
}

public class OcrWord {
  public string Text;
  public int L, T, R, B;
}

public class OcrLine {
  public string Text;
  public int L, T, R, B;
  public List<OcrWord> Words;
  public OcrLine() { Words = new List<OcrWord>(); }
}

// Local Windows 11 OneOCR (oneocr.dll + oneocr.onemodel, same neural engine as Snipping Tool Win+Shift+T).
// Auto-discovers <root>\ocr\oneocr, <root>\bin\oneocr, %USERPROFILE%\.config\oneocr, and ScreenSketch Appx.
public static class OneOcr {
  private const string ModelKey = "kj)TGtrK>f]b[Piow.gU+nC@s\"\"\"\"\"\"4";
  private static readonly object _lock = new object();
  private static bool _attempted;
  private static bool _ready;
  private static string _lastError = "";
  private static string _modelDir = "";

  private static IntPtr _dllHandle = IntPtr.Zero;
  private static long _initOpt;
  private static long _pipeline;
  private static long _procOpt;

  [StructLayout(LayoutKind.Sequential)]
  private struct OcrImage {
    public int Type;      // 3 = BGRA
    public int Width;
    public int Height;
    public int Reserved;
    public long StepSize;
    public IntPtr DataPtr;
  }

  [StructLayout(LayoutKind.Sequential)]
  private struct BoundingBox {
    public float x1, y1, x2, y2, x3, y3, x4, y4;
  }

  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnCreateInitOpts(out long opt);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnSetDelayLoad(long opt, byte flag);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnCreatePipeline(IntPtr modelPath, IntPtr key, long initOpt, out long pipeline);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnCreateProcOpts(out long opt);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnSetMaxLines(long opt, long maxLines);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnRunPipeline(long pipeline, ref OcrImage img, long procOpt, out long result);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetLineCount(long result, out long count);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetLine(long result, long index, out long line);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetLineContent(long line, out IntPtr contentPtr);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetLineBBox(long line, out IntPtr bboxPtr);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetWordCount(long line, out long count);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetWord(long line, long index, out long word);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetWordContent(long word, out IntPtr contentPtr);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate long FnGetWordBBox(long word, out IntPtr bboxPtr);
  [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate void FnRelease(long handle);

  private static FnRunPipeline _fnRun;
  private static FnGetLineCount _fnLineCount;
  private static FnGetLine _fnLine;
  private static FnGetLineContent _fnLineContent;
  private static FnGetLineBBox _fnLineBBox;
  private static FnGetWordCount _fnWordCount;
  private static FnGetWord _fnWord;
  private static FnGetWordContent _fnWordContent;
  private static FnGetWordBBox _fnWordBBox;
  private static FnRelease _fnReleaseResult;

  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  private static extern IntPtr LoadLibraryEx(string lpFileName, IntPtr hFile, uint dwFlags);
  [DllImport("kernel32.dll", CharSet = CharSet.Ansi, SetLastError = true)]
  private static extern IntPtr GetProcAddress(IntPtr hModule, string procName);
  [DllImport("kernel32.dll", SetLastError = true)]
  private static extern bool FreeLibrary(IntPtr hModule);

  public static bool IsReady { get { return _ready; } }
  public static string LastError { get { return _lastError; } }
  public static string ModelDir { get { return _modelDir; } }

  private static T GetFn<T>(IntPtr dll, string name) where T : class {
    IntPtr p = GetProcAddress(dll, name);
    if (p == IntPtr.Zero) return null;
    return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T;
  }

  private static string ReadUtf8(IntPtr ptr) {
    if (ptr == IntPtr.Zero) return "";
    int len = 0;
    while (Marshal.ReadByte(ptr, len) != 0) len++;
    if (len == 0) return "";
    byte[] buf = new byte[len];
    Marshal.Copy(ptr, buf, 0, len);
    return Encoding.UTF8.GetString(buf);
  }

  private static void BBoxToRect(IntPtr bboxPtr, int padX, int padY, int maxW, int maxH, out int l, out int t, out int r, out int b) {
    l = t = r = b = 0;
    if (bboxPtr == IntPtr.Zero) return;
    var bb = (BoundingBox)Marshal.PtrToStructure(bboxPtr, typeof(BoundingBox));
    float minX = Math.Min(Math.Min(bb.x1, bb.x2), Math.Min(bb.x3, bb.x4)) - padX;
    float maxX = Math.Max(Math.Max(bb.x1, bb.x2), Math.Max(bb.x3, bb.x4)) - padX;
    float minY = Math.Min(Math.Min(bb.y1, bb.y2), Math.Min(bb.y3, bb.y4)) - padY;
    float maxY = Math.Max(Math.Max(bb.y1, bb.y2), Math.Max(bb.y3, bb.y4)) - padY;
    l = Math.Max(0, Math.Min(maxW, (int)Math.Round(minX)));
    t = Math.Max(0, Math.Min(maxH, (int)Math.Round(minY)));
    r = Math.Max(l, Math.Min(maxW, (int)Math.Round(maxX)));
    b = Math.Max(t, Math.Min(maxH, (int)Math.Round(maxY)));
  }

  private static List<string> FindOneOcrDirs(string rootDir) {
    var raw = new List<string>();
    string envDir = Environment.GetEnvironmentVariable("ONEOCR_DIR");
    if (!string.IsNullOrEmpty(envDir)) raw.Add(envDir);
    if (!string.IsNullOrEmpty(rootDir)) {
      raw.Add(Path.Combine(rootDir, "ocr", "oneocr"));
      raw.Add(Path.Combine(rootDir, "bin", "oneocr"));
      raw.Add(rootDir);
    }
    string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    if (!string.IsNullOrEmpty(home)) raw.Add(Path.Combine(home, ".config", "oneocr"));

    var found = new List<string>();
    var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
    foreach (var dir in raw) {
      try {
        if (!string.IsNullOrEmpty(dir) && seen.Add(dir) &&
            File.Exists(Path.Combine(dir, "oneocr.dll")) && File.Exists(Path.Combine(dir, "oneocr.onemodel")))
          found.Add(dir);
      } catch { }
    }

    // Windows 11 Snipping Tool Appx via Registry (avoids needing full WindowsApps listing permissions)
    try {
      const string sub = @"Software\Classes\Local Settings\Software\Microsoft\Windows\CurrentVersion\AppModel\Repository\Packages";
      using (var k = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(sub)) {
        if (k != null) {
          foreach (var name in k.GetSubKeyNames()) {
            if (name.IndexOf("Microsoft.ScreenSketch", StringComparison.OrdinalIgnoreCase) < 0) continue;
            using (var pk = k.OpenSubKey(name)) {
              string root = pk != null ? (pk.GetValue("PackageRootFolder") as string) : null;
              if (string.IsNullOrEmpty(root)) continue;
              string[] subs = new string[] { Path.Combine(root, "SnippingTool"), root };
              foreach (var d in subs) {
                if (seen.Add(d) && File.Exists(Path.Combine(d, "oneocr.dll")) && File.Exists(Path.Combine(d, "oneocr.onemodel")))
                  found.Add(d);
              }
            }
          }
        }
      }
    } catch { }
    return found;
  }

  private static string StageIfWindowsApps(string dir) {
    if (string.IsNullOrEmpty(dir) || dir.IndexOf("WindowsApps", StringComparison.OrdinalIgnoreCase) < 0)
      return dir;
    try {
      string home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
      if (string.IsNullOrEmpty(home)) return dir;
      string cacheDir = Path.Combine(home, ".config", "oneocr");
      Directory.CreateDirectory(cacheDir);
      string[] files = new string[] { "oneocr.dll", "oneocr.onemodel", "onnxruntime.dll" };
      foreach (string f in files) {
        string src = Path.Combine(dir, f);
        string dst = Path.Combine(cacheDir, f);
        if (!File.Exists(src)) continue;
        bool needCopy = !File.Exists(dst) || (new FileInfo(src).Length != new FileInfo(dst).Length);
        if (needCopy) File.Copy(src, dst, true);
      }
      if (File.Exists(Path.Combine(cacheDir, "oneocr.dll")) && File.Exists(Path.Combine(cacheDir, "oneocr.onemodel")))
        return cacheDir;
    } catch { }
    return dir;
  }

  private static void CleanupFailedInit(IntPtr dll, long initOpt, long pipeline, long procOpt,
      FnRelease fnRelInit, FnRelease fnRelPipe, FnRelease fnRelProc) {
    try { if (procOpt != 0 && fnRelProc != null) fnRelProc(procOpt); } catch { }
    try { if (pipeline != 0 && fnRelPipe != null) fnRelPipe(pipeline); } catch { }
    try { if (initOpt != 0 && fnRelInit != null) fnRelInit(initOpt); } catch { }
    try { if (dll != IntPtr.Zero) FreeLibrary(dll); } catch { }
  }

  public static bool Init(string rootDir) {
    lock (_lock) {
      if (_attempted) return _ready;
      _attempted = true;
      var dirs = FindOneOcrDirs(rootDir);
      if (dirs.Count == 0) {
        _lastError = "oneocr.dll / oneocr.onemodel not found (checked ocr/oneocr, ~/.config/oneocr, ScreenSketch)";
        return false;
      }

      var tried = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
      var errors = new List<string>();
      foreach (string rawDir in dirs) {
        string dir = StageIfWindowsApps(rawDir);
        if (!tried.Add(dir)) continue;

        string dllPath = Path.Combine(dir, "oneocr.dll");
        string modelPath = Path.Combine(dir, "oneocr.onemodel");

        // LOAD_WITH_ALTERED_SEARCH_PATH (0x8) resolves onnxruntime.dll in the same directory
        IntPtr dll = LoadLibraryEx(dllPath, IntPtr.Zero, 0x00000008);
        if (dll == IntPtr.Zero) {
          errors.Add("LoadLibraryEx failed for " + dllPath + " (err=" + Marshal.GetLastWin32Error() + ")");
          continue;
        }

        var fnCreateInit = GetFn<FnCreateInitOpts>(dll, "CreateOcrInitOptions");
        var fnDelay = GetFn<FnSetDelayLoad>(dll, "OcrInitOptionsSetUseModelDelayLoad");
        var fnCreatePipe = GetFn<FnCreatePipeline>(dll, "CreateOcrPipeline");
        var fnCreateProc = GetFn<FnCreateProcOpts>(dll, "CreateOcrProcessOptions");
        var fnMaxLines = GetFn<FnSetMaxLines>(dll, "OcrProcessOptionsSetMaxRecognitionLineCount");
        var fnRun = GetFn<FnRunPipeline>(dll, "RunOcrPipeline");
        var fnLineCount = GetFn<FnGetLineCount>(dll, "GetOcrLineCount");
        var fnLine = GetFn<FnGetLine>(dll, "GetOcrLine");
        var fnLineContent = GetFn<FnGetLineContent>(dll, "GetOcrLineContent");
        var fnLineBBox = GetFn<FnGetLineBBox>(dll, "GetOcrLineBoundingBox");
        var fnWordCount = GetFn<FnGetWordCount>(dll, "GetOcrLineWordCount");
        var fnWord = GetFn<FnGetWord>(dll, "GetOcrWord");
        var fnWordContent = GetFn<FnGetWordContent>(dll, "GetOcrWordContent");
        var fnWordBBox = GetFn<FnGetWordBBox>(dll, "GetOcrWordBoundingBox");
        var fnRelResult = GetFn<FnRelease>(dll, "ReleaseOcrResult");
        var fnRelInit = GetFn<FnRelease>(dll, "ReleaseOcrInitOptions");
        var fnRelPipe = GetFn<FnRelease>(dll, "ReleaseOcrPipeline");
        var fnRelProc = GetFn<FnRelease>(dll, "ReleaseOcrProcessOptions");

        if (fnCreateInit == null || fnCreatePipe == null || fnCreateProc == null || fnRun == null ||
            fnLineCount == null || fnLine == null || fnLineContent == null) {
          errors.Add(dllPath + ": missing required exports");
          CleanupFailedInit(dll, 0, 0, 0, fnRelInit, fnRelPipe, fnRelProc);
          continue;
        }

        long initOpt = 0;
        long pipeline = 0;
        long procOpt = 0;

        if (fnCreateInit(out initOpt) != 0) {
          errors.Add(dllPath + ": CreateOcrInitOptions failed");
          CleanupFailedInit(dll, initOpt, pipeline, procOpt, fnRelInit, fnRelPipe, fnRelProc);
          continue;
        }
        if (fnDelay != null) fnDelay(initOpt, 0);

        byte[] mpBytes = Encoding.UTF8.GetBytes(modelPath + "\0");
        byte[] mkBytes = Encoding.UTF8.GetBytes(ModelKey + "\0");
        IntPtr mpPtr = Marshal.AllocHGlobal(mpBytes.Length);
        IntPtr mkPtr = Marshal.AllocHGlobal(mkBytes.Length);
        long rc;
        try {
          Marshal.Copy(mpBytes, 0, mpPtr, mpBytes.Length);
          Marshal.Copy(mkBytes, 0, mkPtr, mkBytes.Length);
          rc = fnCreatePipe(mpPtr, mkPtr, initOpt, out pipeline);
        } finally {
          Marshal.FreeHGlobal(mpPtr);
          Marshal.FreeHGlobal(mkPtr);
        }
        if (rc != 0 || pipeline == 0) {
          errors.Add(dllPath + ": CreateOcrPipeline failed (rc=" + rc + ")");
          CleanupFailedInit(dll, initOpt, pipeline, procOpt, fnRelInit, fnRelPipe, fnRelProc);
          continue;
        }

        if (fnCreateProc(out procOpt) != 0) {
          errors.Add(dllPath + ": CreateOcrProcessOptions failed");
          CleanupFailedInit(dll, initOpt, pipeline, procOpt, fnRelInit, fnRelPipe, fnRelProc);
          continue;
        }
        if (fnMaxLines != null) fnMaxLines(procOpt, 1000);

        _dllHandle = dll;
        _initOpt = initOpt;
        _pipeline = pipeline;
        _procOpt = procOpt;
        _fnRun = fnRun;
        _fnLineCount = fnLineCount;
        _fnLine = fnLine;
        _fnLineContent = fnLineContent;
        _fnLineBBox = fnLineBBox;
        _fnWordCount = fnWordCount;
        _fnWord = fnWord;
        _fnWordContent = fnWordContent;
        _fnWordBBox = fnWordBBox;
        _fnReleaseResult = fnRelResult;
        _modelDir = dir;
        _ready = true;
        _lastError = "";
        return true;
      }

      _lastError = string.Join("; ", errors.ToArray());
      return false;
    }
  }

  // Runs OneOCR on a Bitmap (auto-pads images smaller than 56x56 and subtracts padding from returned coords).
  public static List<OcrLine> Recognize(System.Drawing.Bitmap bmp) {
    var list = new List<OcrLine>();
    if (!_ready || bmp == null || bmp.Width < 2 || bmp.Height < 2) return list;

    int padX = bmp.Width < 56 ? (56 - bmp.Width + 1) / 2 + 4 : 0;
    int padY = bmp.Height < 56 ? (56 - bmp.Height + 1) / 2 + 4 : 0;
    int outW = bmp.Width + padX * 2;
    int outH = bmp.Height + padY * 2;

    using (var work = new System.Drawing.Bitmap(outW, outH, System.Drawing.Imaging.PixelFormat.Format32bppArgb)) {
      using (var g = System.Drawing.Graphics.FromImage(work)) {
        if (padX > 0 || padY > 0) g.Clear(bmp.GetPixel(0, 0));
        g.DrawImage(bmp, padX, padY, bmp.Width, bmp.Height);
      }
      var bd = work.LockBits(new System.Drawing.Rectangle(0, 0, outW, outH),
        System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
      long res = 0;
      try {
        var img = new OcrImage { Type = 3, Width = outW, Height = outH, Reserved = 0, StepSize = bd.Stride, DataPtr = bd.Scan0 };
        lock (_lock) {
          long rc = _fnRun(_pipeline, ref img, _procOpt, out res);
          if (rc != 0 || res == 0) return list;
          try {
            long lc;
            if (_fnLineCount(res, out lc) != 0 || lc <= 0) return list;
            for (long i = 0; i < lc; i++) {
              long lh;
              if (_fnLine(res, i, out lh) != 0 || lh == 0) continue;
              IntPtr lPtr;
              if (_fnLineContent(lh, out lPtr) != 0) continue;
              string lTxt = ReadUtf8(lPtr);
              if (string.IsNullOrWhiteSpace(lTxt)) continue;

              var line = new OcrLine { Text = lTxt.Trim() };
              IntPtr lbPtr;
              if (_fnLineBBox != null && _fnLineBBox(lh, out lbPtr) == 0 && lbPtr != IntPtr.Zero)
                BBoxToRect(lbPtr, padX, padY, bmp.Width, bmp.Height, out line.L, out line.T, out line.R, out line.B);

              long wc;
              if (_fnWordCount != null && _fnWord != null && _fnWordContent != null && _fnWordBBox != null &&
                  _fnWordCount(lh, out wc) == 0 && wc > 0) {
                for (long w = 0; w < wc; w++) {
                  long wh;
                  if (_fnWord(lh, w, out wh) != 0 || wh == 0) continue;
                  IntPtr wPtr, wbPtr;
                  if (_fnWordContent(wh, out wPtr) != 0) continue;
                  string wTxt = ReadUtf8(wPtr);
                  if (string.IsNullOrWhiteSpace(wTxt)) continue;
                  var wd = new OcrWord { Text = wTxt.Trim() };
                  if (_fnWordBBox(wh, out wbPtr) == 0 && wbPtr != IntPtr.Zero)
                    BBoxToRect(wbPtr, padX, padY, bmp.Width, bmp.Height, out wd.L, out wd.T, out wd.R, out wd.B);
                  else { wd.L = line.L; wd.T = line.T; wd.R = line.R; wd.B = line.B; }
                  line.Words.Add(wd);
                }
              }
              if (line.Words.Count == 0)
                line.Words.Add(new OcrWord { Text = line.Text, L = line.L, T = line.T, R = line.R, B = line.B });

              list.Add(line);
            }
          } finally {
            if (_fnReleaseResult != null) _fnReleaseResult(res);
          }
        }
      } finally {
        work.UnlockBits(bd);
      }
    }
    return list;
  }
}

}
