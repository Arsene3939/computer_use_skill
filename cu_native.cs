// Native layer for computer_use.ps1 (compiled once to bin\cu_native.dll by the script).
// C# 5 only (Windows PowerShell 5.1 / .NET Framework CodeDom compiler).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.IO;
using System.Text;
using System.Threading;
using System.Windows.Automation;

namespace CU {

// Global physical user-input preemption monitor (WH_MOUSE_LL + WH_KEYBOARD_LL) + Emergency Abort Hotkey.
// - Physical human mouse movement/clicks or keyboard presses immediately pause all automation
//   (running scripts, input primitives, and daemon batch schedules) and hold a 1.5-second (1500ms) preempt lock.
// - Pressing the Emergency Abort Hotkey (default: Ctrl+Alt+Backspace) immediately ABORTS all active and
//   queued automation operations, releases held keys/buttons, and notifies callers/managing agents.
// - CU self-originated SendInput events (tagged CU_EXTRA_INFO) and 0-2px mouse jitter are always ignored;
//   external INJECTED events (remote desktop, touch/pen, other scripts) trigger preempt by default unless IgnoreExternalInjected=true.
public static class UserPreempt {
  public const int DefaultLockDurationMs = 1500;
  public const int DefaultMouseMoveThresholdPx = 3;
  public const string DefaultAbortHotkey = "Ctrl+Alt+Backspace";
  public static readonly IntPtr CU_EXTRA_INFO = new IntPtr(0x4355494E); // "CUIN"

  public const uint WM_MOUSEMOVE = 0x0200;
  public const uint WM_KEYDOWN = 0x0100;
  public const uint WM_KEYUP = 0x0101;
  public const uint WM_SYSKEYDOWN = 0x0104;
  public const uint WM_SYSKEYUP = 0x0105;

  const int WH_KEYBOARD_LL = 13;
  const int WH_MOUSE_LL = 14;
  const uint WM_QUIT = 0x0012;
  const uint LLMHF_INJECTED = 0x00000001;
  const uint LLMHF_LOWER_IL_INJECTED = 0x00000002;
  const uint LLKHF_INJECTED = 0x00000010;
  const uint LLKHF_LOWER_IL_INJECTED = 0x00000002;
  const uint LLKHF_ALTDOWN = 0x00000020;

  const uint VK_SHIFT = 0x10, VK_CONTROL = 0x11, VK_MENU = 0x12, VK_PAUSE = 0x13, VK_SCROLL = 0x91;
  const uint VK_LSHIFT = 0xA0, VK_RSHIFT = 0xA1, VK_LCONTROL = 0xA2, VK_RCONTROL = 0xA3, VK_LMENU = 0xA4, VK_RMENU = 0xA5;
  const uint VK_BACK = 0x08, VK_F12 = 0x7B, VK_END = 0x23;

  delegate IntPtr LowLevelProc(int nCode, IntPtr wParam, IntPtr lParam);

  [StructLayout(LayoutKind.Sequential)]
  struct MSLLHOOKSTRUCT {
    public Native.POINT pt;
    public uint mouseData;
    public uint flags;
    public uint time;
    public IntPtr dwExtraInfo;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct KBDLLHOOKSTRUCT {
    public uint vkCode;
    public uint scanCode;
    public uint flags;
    public uint time;
    public IntPtr dwExtraInfo;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct MSG {
    public IntPtr hwnd;
    public uint message;
    public IntPtr wParam;
    public IntPtr lParam;
    public uint time;
    public Native.POINT pt;
  }

  [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int idHook, LowLevelProc lpfn, IntPtr hMod, uint dwThreadId);
  [DllImport("user32.dll", SetLastError = true)] static extern bool UnhookWindowsHookEx(IntPtr hhk);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr GetModuleHandle(string lpModuleName);
  [DllImport("user32.dll")] static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);
  [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG lpMsg);
  [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG lpMsg);
  [DllImport("user32.dll")] static extern bool PostThreadMessage(uint idThread, uint Msg, IntPtr wParam, IntPtr lParam);

  static readonly Stopwatch _clock = Stopwatch.StartNew();
  static readonly object _startLock = new object();

  static int _lockDurationMs = DefaultLockDurationMs;
  static int _maxWaitMs = 0;
  [ThreadStatic] static Action _threadOnHeartbeat;
  [ThreadStatic] static int _threadHeartbeatIntervalMs;
  [ThreadStatic] static Func<bool> _threadIsCancelled;
  static int _mouseMoveThresholdPx = DefaultMouseMoveThresholdPx;
  static volatile bool _ignoreExternalInjected = false;
  static long _preemptUntilMs = 0;
  static long _preemptCount = 0;
  static int _waitingCount = 0;
  static long _lastTriggerMs = 0;
  static volatile string _lastSource = "";
  static volatile bool _enabled = true;
  static volatile bool _started = false;
  static volatile bool _hookInstalled = false;
  static uint _hookThreadId = 0;

  // Baseline cursor position (updated on both synthetic and physical events for jitter filtering)
  static int _hasLastMouse = 0;
  static int _lastMouseX = 0;
  static int _lastMouseY = 0;

  // Last physical user cursor position (updated ONLY on physical mouse events for cross-monitor cursor restore)
  static int _hasPhysicalMouse = 0;
  static int _physMouseX = 0;
  static int _physMouseY = 0;
  static long _physMouseSeq = 0;

  // Emergency Abort Hotkey state (default: Ctrl+Alt+Backspace)
  static volatile bool _aborted = false;
  static long _abortGeneration = 0;
  static volatile string _abortReason = "";
  static volatile string _abortTimestampUtc = "";
  static volatile string _abortHotkeyName = DefaultAbortHotkey;
  static bool _abortNeedCtrl = true;
  static bool _abortNeedShift = false;
  static bool _abortNeedAlt = true;
  static uint _abortKeyVk = VK_BACK;
  static volatile bool _physCtrlDown = false;
  static volatile bool _physShiftDown = false;
  static volatile bool _physAltDown = false;

  // Optional callback invoked when emergency abort fires (used by daemon to persist state\abort_event.json)
  public static Action<string> OnAbortCallback = null;

  // Keep delegate references rooted so GC never collects active Win32 hook callbacks.
  static LowLevelProc _mouseProc;
  static LowLevelProc _kbdProc;

  public static long NowMs() { return _clock.ElapsedMilliseconds; }

  public static int LockDurationMs {
    get { return Volatile.Read(ref _lockDurationMs); }
    set { Volatile.Write(ref _lockDurationMs, Math.Max(0, value)); }
  }
  public static int MouseMoveThresholdPx {
    get { return Volatile.Read(ref _mouseMoveThresholdPx); }
    set { Volatile.Write(ref _mouseMoveThresholdPx, Math.Max(1, value)); }
  }
  public static int MaxWaitMs {
    get { return Volatile.Read(ref _maxWaitMs); }
    set { Volatile.Write(ref _maxWaitMs, Math.Max(0, value)); }
  }
  public static bool IgnoreExternalInjected {
    get { return _ignoreExternalInjected; }
    set { _ignoreExternalInjected = value; }
  }
  public static void SetThreadWaitHooks(Action onHeartbeat, int heartbeatIntervalMs, Func<bool> isCancelled) {
    _threadOnHeartbeat = onHeartbeat;
    _threadHeartbeatIntervalMs = heartbeatIntervalMs;
    _threadIsCancelled = isCancelled;
  }
  public static void ClearThreadWaitHooks() {
    _threadOnHeartbeat = null;
    _threadHeartbeatIntervalMs = 0;
    _threadIsCancelled = null;
  }
  public static void ThrowIfClientDisconnected() {
    Func<bool> cancelCheck = _threadIsCancelled;
    if (cancelCheck != null) {
      bool cancelled = false;
      try { cancelled = cancelCheck(); } catch { }
      if (cancelled) {
        throw new OperationCanceledException("CLIENT_DISCONNECTED: client pipe closed while waiting");
      }
    }
  }
  public static bool Enabled {
    get { return _enabled; }
    set { _enabled = value; }
  }
  public static bool HookInstalled { get { return _hookInstalled; } }
  public static long PreemptCount { get { return Interlocked.Read(ref _preemptCount); } }
  public static int WaitingCount { get { return Volatile.Read(ref _waitingCount); } }
  public static string LastSource { get { return _lastSource; } }
  public static long LastTriggerMs { get { return Interlocked.Read(ref _lastTriggerMs); } }

  public static bool HasPhysicalMouse { get { return Volatile.Read(ref _hasPhysicalMouse) != 0; } }
  public static int LastPhysicalMouseX { get { return Volatile.Read(ref _physMouseX); } }
  public static int LastPhysicalMouseY { get { return Volatile.Read(ref _physMouseY); } }
  public static long PhysicalMouseSeq { get { return Interlocked.Read(ref _physMouseSeq); } }

  public static bool IsAborted { get { return _aborted; } }
  public static long AbortGeneration { get { return Interlocked.Read(ref _abortGeneration); } }
  public static string AbortReason { get { return _abortReason; } }
  public static string AbortTimestampUtc { get { return _abortTimestampUtc; } }
  public static string AbortHotkeyName { get { return _abortHotkeyName; } }

  public static string SetAbortHotkey(string spec) {
    if (string.IsNullOrWhiteSpace(spec)) throw new ArgumentException("hotkey spec required");
    bool needCtrl = false, needShift = false, needAlt = false;
    uint vk = 0;
    string[] parts = spec.Split(new[] { '+' }, StringSplitOptions.RemoveEmptyEntries);
    for (int i = 0; i < parts.Length; i++) {
      string p = parts[i].Trim().ToLowerInvariant();
      if (p == "ctrl" || p == "control") needCtrl = true;
      else if (p == "shift") needShift = true;
      else if (p == "alt") needAlt = true;
      else if (p == "pause") vk = VK_PAUSE;
      else if (p == "scrolllock" || p == "scroll") vk = VK_SCROLL;
      else if (p == "backspace" || p == "back") vk = VK_BACK;
      else if (p == "end") vk = VK_END;
      else if (p.Length >= 2 && p[0] == 'f') {
        int fn;
        if (int.TryParse(p.Substring(1), out fn) && fn >= 1 && fn <= 12) vk = (uint)(0x6F + fn);
      } else if (p.Length == 1 && ((p[0] >= 'a' && p[0] <= 'z') || (p[0] >= '0' && p[0] <= '9'))) {
        vk = (uint)char.ToUpperInvariant(p[0]);
      }
    }
    if (vk == 0) throw new ArgumentException("Unsupported abort hotkey: " + spec + " (examples: Ctrl+Alt+Backspace, Ctrl+Shift+F12, Pause, ScrollLock, Ctrl+Alt+End)");
    _abortNeedCtrl = needCtrl;
    _abortNeedShift = needShift;
    _abortNeedAlt = needAlt;
    _abortKeyVk = vk;
    _abortHotkeyName = spec.Trim();
    return _abortHotkeyName;
  }

  public static void TriggerAbort(string reason) {
    _abortReason = string.IsNullOrWhiteSpace(reason) ? ("Emergency abort hotkey (" + _abortHotkeyName + ")") : reason;
    _abortTimestampUtc = DateTime.UtcNow.ToString("o");
    _aborted = true;
    Interlocked.Increment(ref _abortGeneration);
    DaemonScheduler.NotifyAllWaiters();
    Action<string> cb = OnAbortCallback;
    if (cb != null) {
      try { cb(_abortReason); } catch { }
    }
  }

  public static void ClearAbort() {
    _aborted = false;
    _abortReason = "";
    _abortTimestampUtc = "";
    _physCtrlDown = false;
    _physShiftDown = false;
    _physAltDown = false;
    DaemonScheduler.NotifyAllWaiters();
  }

  public static void ThrowIfAborted() {
    if (_aborted) {
      throw new OperationCanceledException("ABORTED_BY_USER: " + _abortReason + " (call __abort_clear to resume)");
    }
  }

  public static bool IsSyntheticMouse(uint flags, IntPtr extraInfo) {
    if (extraInfo == CU_EXTRA_INFO) return true;
    return _ignoreExternalInjected && (flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED)) != 0;
  }

  public static bool IsSyntheticKeyboard(uint flags, IntPtr extraInfo) {
    if (extraInfo == CU_EXTRA_INFO) return true;
    return _ignoreExternalInjected && (flags & (LLKHF_INJECTED | LLKHF_LOWER_IL_INJECTED)) != 0;
  }

  // Syncs the mouse baseline when moving the cursor via SetCursorPos (which bypasses WH_MOUSE_LL)
  // so a subsequent 0px refresh or sub-threshold jitter does not falsely compute a huge delta.
  public static void NotifySyntheticCursorPosition(int x, int y) {
    Interlocked.Exchange(ref _hasLastMouse, 1);
    Interlocked.Exchange(ref _lastMouseX, x);
    Interlocked.Exchange(ref _lastMouseY, y);
  }

  public static bool HandleMouseEvent(uint msg, int x, int y, uint flags, IntPtr extraInfo, long nowMs) {
    int prevHas = Interlocked.Exchange(ref _hasLastMouse, 1);
    int prevX = Interlocked.Exchange(ref _lastMouseX, x);
    int prevY = Interlocked.Exchange(ref _lastMouseY, y);

    if (IsSyntheticMouse(flags, extraInfo)) return false;

    if (msg == WM_MOUSEMOVE) {
      if (prevHas != 0) {
        int dist = Math.Abs(x - prevX) + Math.Abs(y - prevY);
        if (dist < Volatile.Read(ref _mouseMoveThresholdPx)) return false;
      }
    }
    Interlocked.Exchange(ref _hasPhysicalMouse, 1);
    Interlocked.Exchange(ref _physMouseX, x);
    Interlocked.Exchange(ref _physMouseY, y);
    Interlocked.Increment(ref _physMouseSeq);
    TriggerPreemptAt("mouse", nowMs);
    return true;
  }

  public static bool HandleKeyboardEvent(uint msg, uint vkCode, uint flags, IntPtr extraInfo, long nowMs) {
    if (IsSyntheticKeyboard(flags, extraInfo)) return false;

    bool isDown = (msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN);
    bool isUp = (msg == WM_KEYUP || msg == WM_SYSKEYUP);
    if (vkCode == VK_CONTROL || vkCode == VK_LCONTROL || vkCode == VK_RCONTROL) {
      if (isDown) _physCtrlDown = true; else if (isUp) _physCtrlDown = false;
    } else if (vkCode == VK_SHIFT || vkCode == VK_LSHIFT || vkCode == VK_RSHIFT) {
      if (isDown) _physShiftDown = true; else if (isUp) _physShiftDown = false;
    } else if (vkCode == VK_MENU || vkCode == VK_LMENU || vkCode == VK_RMENU) {
      if (isDown) _physAltDown = true; else if (isUp) _physAltDown = false;
    }

    if (isDown && vkCode == _abortKeyVk &&
        (!_abortNeedCtrl || _physCtrlDown) &&
        (!_abortNeedShift || _physShiftDown) &&
        (!_abortNeedAlt || _physAltDown || (flags & LLKHF_ALTDOWN) != 0)) {
      TriggerAbort("Emergency abort hotkey pressed (" + _abortHotkeyName + ")");
      return true;
    }

    TriggerPreemptAt("keyboard", nowMs);
    return true;
  }

  public static void TriggerPreempt(string source) {
    TriggerPreemptAt(source, NowMs());
  }

  public static void TriggerPreemptAt(string source, long nowMs) {
    if (!_enabled) return;
    int dur = Volatile.Read(ref _lockDurationMs);
    long until = nowMs + dur;
    while (true) {
      long cur = Interlocked.Read(ref _preemptUntilMs);
      if (cur >= until) break;
      if (Interlocked.CompareExchange(ref _preemptUntilMs, until, cur) == cur) break;
    }
    Interlocked.Exchange(ref _lastTriggerMs, nowMs);
    _lastSource = source ?? "";
    Interlocked.Increment(ref _preemptCount);
    if (DaemonScheduler.HasActivePreBatchContext) {
      DaemonScheduler.SchedulePreemptContextRestore();
    }
  }

  public static void ResetForTest() {
    Interlocked.Exchange(ref _preemptUntilMs, 0);
    Interlocked.Exchange(ref _preemptCount, 0);
    Volatile.Write(ref _waitingCount, 0);
    Interlocked.Exchange(ref _lastTriggerMs, 0);
    Interlocked.Exchange(ref _hasLastMouse, 0);
    Interlocked.Exchange(ref _lastMouseX, 0);
    Interlocked.Exchange(ref _lastMouseY, 0);
    Interlocked.Exchange(ref _hasPhysicalMouse, 0);
    Interlocked.Exchange(ref _physMouseX, 0);
    Interlocked.Exchange(ref _physMouseY, 0);
    Interlocked.Exchange(ref _physMouseSeq, 0);
    _lastSource = "";
    Volatile.Write(ref _lockDurationMs, DefaultLockDurationMs);
    Volatile.Write(ref _mouseMoveThresholdPx, DefaultMouseMoveThresholdPx);
    Volatile.Write(ref _maxWaitMs, 0);
    _ignoreExternalInjected = false;
    ClearThreadWaitHooks();
    _enabled = true;
    _aborted = false;
    _abortReason = "";
    _abortTimestampUtc = "";
    _abortHotkeyName = DefaultAbortHotkey;
    _abortNeedCtrl = true;
    _abortNeedShift = false;
    _abortNeedAlt = true;
    _abortKeyVk = VK_BACK;
    _physCtrlDown = false;
    _physShiftDown = false;
    _physAltDown = false;
    OnAbortCallback = null;
  }

  public static long RemainingLockMsAt(long nowMs) {
    if (!_enabled) return 0;
    long rem = Interlocked.Read(ref _preemptUntilMs) - nowMs;
    return rem > 0 ? rem : 0;
  }

  public static long RemainingLockMs() {
    return RemainingLockMsAt(NowMs());
  }

  public static bool IsPreempted() {
    return RemainingLockMs() > 0;
  }

  // Blocks until the user preempt lock is released. Throws on Emergency Abort, client disconnect, or MaxWaitMs expiry.
  public static bool WaitIfPreempted() {
    return WaitIfPreempted(-1, null, 0);
  }

  public static bool WaitIfPreempted(int maxWaitMs) {
    return WaitIfPreempted(maxWaitMs, null, 0);
  }

  public static bool WaitIfPreempted(int maxWaitMs, Action onHeartbeat, int heartbeatIntervalMs) {
    ThrowIfAborted();
    if (!_enabled) return false;
    Action effectiveBeat = onHeartbeat != null ? onHeartbeat : _threadOnHeartbeat;
    int effectiveBeatMs = onHeartbeat != null ? heartbeatIntervalMs : _threadHeartbeatIntervalMs;
    Func<bool> cancelCheck = _threadIsCancelled;
    int cfgMaxWait = (maxWaitMs < 0) ? Volatile.Read(ref _maxWaitMs) : 0;
    long start = NowMs();
    long lastBeat = start;
    bool waited = false;
    bool counted = false;
    try {
      while (true) {
        ThrowIfAborted();
        if (cancelCheck != null) {
          bool cancelled = false;
          try { cancelled = cancelCheck(); } catch { }
          if (cancelled) {
            throw new OperationCanceledException("CLIENT_DISCONNECTED: client pipe closed while waiting on user preemption");
          }
        }
        long now = NowMs();
        long rem = RemainingLockMsAt(now);
        if (rem <= 0) {
          if ((waited || DaemonScheduler.HasPendingPreemptResume()) && DaemonScheduler.IsPreBatchOwnerThread()) {
            DaemonScheduler.RefreshPreBatchUserContextOnResume();
          }
          return waited;
        }
        if (!counted) {
          Interlocked.Increment(ref _waitingCount);
          counted = true;
        }
        waited = true;
        if (effectiveBeat != null && effectiveBeatMs > 0 && (now - lastBeat) >= effectiveBeatMs) {
          lastBeat = now;
          try { effectiveBeat(); } catch { }
        }
        int sleepMs = (int)Math.Min(50L, rem);
        if (maxWaitMs >= 0) {
          long left = maxWaitMs - (now - start);
          if (left <= 0) return waited;
          if (sleepMs > left) sleepMs = (int)left;
        } else if (cfgMaxWait > 0) {
          long left = cfgMaxWait - (now - start);
          if (left <= 0) {
            throw new TimeoutException("USER_PREEMPT_WAIT_TIMEOUT: user remained active for >" + cfgMaxWait + "ms");
          }
          if (sleepMs > left) sleepMs = (int)left;
        }
        Thread.Sleep(Math.Max(1, sleepMs));
      }
    } finally {
      if (counted) Interlocked.Decrement(ref _waitingCount);
    }
  }

  public static string StatusSummary() {
    long rem = RemainingLockMs();
    return string.Format("enabled={0} hook={1} locked={2} remaining_ms={3} lock_ms={4} threshold_px={5} max_wait_ms={6} ignore_ext_injected={7} count={8} last_source={9} aborted={10} abort_hotkey={11}",
      _enabled, _hookInstalled, rem > 0, rem, LockDurationMs, MouseMoveThresholdPx, MaxWaitMs, _ignoreExternalInjected, PreemptCount,
      string.IsNullOrEmpty(_lastSource) ? "none" : _lastSource, _aborted, _abortHotkeyName);
  }

  static IntPtr MouseHookCallback(int nCode, IntPtr wParam, IntPtr lParam) {
    if (nCode >= 0 && lParam != IntPtr.Zero) {
      var info = (MSLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(MSLLHOOKSTRUCT));
      HandleMouseEvent((uint)wParam.ToInt64(), info.pt.X, info.pt.Y, info.flags, info.dwExtraInfo, NowMs());
    }
    return CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam);
  }

  static IntPtr KeyboardHookCallback(int nCode, IntPtr wParam, IntPtr lParam) {
    if (nCode >= 0 && lParam != IntPtr.Zero) {
      var info = (KBDLLHOOKSTRUCT)Marshal.PtrToStructure(lParam, typeof(KBDLLHOOKSTRUCT));
      HandleKeyboardEvent((uint)wParam.ToInt64(), info.vkCode, info.flags, info.dwExtraInfo, NowMs());
    }
    return CallNextHookEx(IntPtr.Zero, nCode, wParam, lParam);
  }

  public static void EnsureStarted() {
    if (_started) return;
    lock (_startLock) {
      if (_started) return;
      _started = true;
      var ready = new ManualResetEventSlim(false);
      var t = new Thread(delegate () {
        IntPtr hMouse = IntPtr.Zero;
        IntPtr hKbd = IntPtr.Zero;
        try {
          _hookThreadId = Native.GetCurrentThreadId();
          _mouseProc = new LowLevelProc(MouseHookCallback);
          _kbdProc = new LowLevelProc(KeyboardHookCallback);
          IntPtr hMod = IntPtr.Zero;
          try { hMod = GetModuleHandle(Process.GetCurrentProcess().MainModule.ModuleName); } catch { hMod = IntPtr.Zero; }
          hMouse = SetWindowsHookEx(WH_MOUSE_LL, _mouseProc, hMod, 0);
          hKbd = SetWindowsHookEx(WH_KEYBOARD_LL, _kbdProc, hMod, 0);
          _hookInstalled = (hMouse != IntPtr.Zero || hKbd != IntPtr.Zero);
          ready.Set();
          if (!_hookInstalled) return;
          MSG msg;
          while (GetMessage(out msg, IntPtr.Zero, 0, 0) > 0) {
            TranslateMessage(ref msg);
            DispatchMessage(ref msg);
          }
        } catch {
          _hookInstalled = false;
          ready.Set();
        } finally {
          if (hMouse != IntPtr.Zero) UnhookWindowsHookEx(hMouse);
          if (hKbd != IntPtr.Zero) UnhookWindowsHookEx(hKbd);
          _hookInstalled = false;
          _hookThreadId = 0;
        }
      });
      t.IsBackground = true;
      t.Name = "CU_UserPreemptHook";
      t.Start();
      ready.Wait(1500);
      ready.Dispose();
    }
  }

  public static void Stop() {
    lock (_startLock) {
      uint tid = _hookThreadId;
      if (tid != 0) PostThreadMessage(tid, WM_QUIT, IntPtr.Zero, IntPtr.Zero);
      _started = false;
    }
  }

  public static void RestartHooks() {
    Stop();
    Thread.Sleep(50);
    EnsureStarted();
  }
}

// Lightweight, click-through, non-focus-stealing Win32 corner status pill (no extra .NET assemblies).
public static class StatusHud {
  const uint WS_POPUP = 0x80000000;
  const int SW_HIDE = 0;
  const int SW_SHOWNOACTIVATE = 4;
  const int HUD_W = 270;
  const int HUD_H = 26;
  const uint WS_EX_TOPMOST = 0x00000008;
  const uint WS_EX_TRANSPARENT = 0x00000020;
  const uint WS_EX_TOOLWINDOW = 0x00000080;
  const uint WS_EX_LAYERED = 0x00080000;
  const uint WS_EX_NOACTIVATE = 0x08000000;
  const uint LWA_ALPHA = 0x02;
  const uint WM_PAINT = 0x000F;
  const uint WM_TIMER = 0x0113;
  const uint WM_DESTROY = 0x0002;
  const uint WM_CLOSE = 0x0010;
  const int TRANSPARENT_BK = 1;
  const uint DT_CENTER = 0x01, DT_VCENTER = 0x04, DT_SINGLELINE = 0x20;

  delegate IntPtr WndProcDelegate(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);

  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct WNDCLASSEX {
    public uint cbSize, style;
    public WndProcDelegate lpfnWndProc;
    public int cbClsExtra, cbWndExtra;
    public IntPtr hInstance, hIcon, hCursor, hbrBackground;
    public string lpszMenuName, lpszClassName;
    public IntPtr hIconSm;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct PAINTSTRUCT {
    public IntPtr hdc;
    public bool fErase;
    public Native.RECT rcPaint;
    public bool fRestore, fIncUpdate;
    [MarshalAs(UnmanagedType.ByValArray, SizeConst = 32)] public byte[] rgbReserved;
  }

  [StructLayout(LayoutKind.Sequential)]
  struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public Native.POINT pt; }

  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern ushort RegisterClassEx(ref WNDCLASSEX wc);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr CreateWindowEx(uint exStyle, string cls, string title, uint style, int x, int y, int w, int h, IntPtr parent, IntPtr menu, IntPtr inst, IntPtr param);
  [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr hwnd, uint crKey, byte bAlpha, uint dwFlags);
  [DllImport("user32.dll")] static extern IntPtr DefWindowProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] static extern IntPtr BeginPaint(IntPtr hWnd, out PAINTSTRUCT ps);
  [DllImport("user32.dll")] static extern bool EndPaint(IntPtr hWnd, ref PAINTSTRUCT ps);
  [DllImport("user32.dll")] static extern bool InvalidateRect(IntPtr hWnd, IntPtr rect, bool erase);
  [DllImport("user32.dll")] static extern IntPtr SetTimer(IntPtr hWnd, IntPtr id, uint elapse, IntPtr proc);
  [DllImport("user32.dll")] static extern bool KillTimer(IntPtr hWnd, IntPtr id);
  [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] static extern void PostQuitMessage(int code);
  [DllImport("user32.dll")] static extern int GetMessage(out MSG msg, IntPtr hWnd, uint min, uint max);
  [DllImport("user32.dll")] static extern bool TranslateMessage(ref MSG msg);
  [DllImport("user32.dll")] static extern IntPtr DispatchMessage(ref MSG msg);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int DrawText(IntPtr hdc, string text, int count, ref Native.RECT rect, uint fmt);
  [DllImport("user32.dll")] static extern int FillRect(IntPtr hdc, ref Native.RECT rect, IntPtr hBrush);
  [DllImport("gdi32.dll")] static extern IntPtr CreateSolidBrush(uint colorRef);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr hObj);
  [DllImport("gdi32.dll")] static extern int SetBkMode(IntPtr hdc, int mode);
  [DllImport("gdi32.dll")] static extern uint SetTextColor(IntPtr hdc, uint colorRef);
  [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string name);

  static readonly object _hudLock = new object();
  static volatile bool _running = false;
  static volatile bool _visible = false;
  static IntPtr _hwnd = IntPtr.Zero;
  static WndProcDelegate _wndProc;

  public static bool IsRunning { get { return _running; } }
  public static bool IsVisible { get { return _visible; } }

  // Show HUD only when an agent task is active/queued or after an emergency abort (hidden when daemon is idle).
  public static bool ShouldBeVisible() {
    return UserPreempt.IsAborted || DaemonScheduler.PendingTaskCount() > 0;
  }

  public static string CurrentLabel(out uint bgColorRef) {
    if (UserPreempt.IsAborted) {
      bgColorRef = 0x002626DC; // Red (BGR)
      return "CU ABORTED [" + UserPreempt.AbortHotkeyName + "]";
    }
    long rem = UserPreempt.RemainingLockMs();
    if (rem > 0) {
      int pending = DaemonScheduler.PendingTaskCount();
      if (pending > 0) {
        bgColorRef = 0x000055E6; // Vivid amber-orange (BGR) when batches are waiting for user lock
        return string.Format("USER LOCK {0:0.0}s | {1} QUEUED", rem / 1000.0, pending);
      }
      bgColorRef = 0x001673F9; // Orange (BGR)
      return string.Format("USER LOCK {0:0.0}s", rem / 1000.0);
    }
    int w = DaemonScheduler.ActiveTaskWorkers;
    if (w > 0) {
      bgColorRef = 0x00EB6325; // Blue (BGR)
      return string.Format("CU ACTIVE ({0}) | {1}", w, UserPreempt.AbortHotkeyName);
    }
    bgColorRef = 0x004A8016; // Green (BGR)
    return "CU READY | " + UserPreempt.AbortHotkeyName;
  }

  static IntPtr HudWndProc(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam) {
    if (msg == WM_TIMER) {
      bool want = ShouldBeVisible();
      if (want && !_visible) {
        Native.ShowWindow(hWnd, SW_SHOWNOACTIVATE);
        _visible = true;
      } else if (!want && _visible) {
        Native.ShowWindow(hWnd, SW_HIDE);
        _visible = false;
      }
      if (want) InvalidateRect(hWnd, IntPtr.Zero, false);
      return IntPtr.Zero;
    }
    if (msg == WM_PAINT) {
      PAINTSTRUCT ps;
      IntPtr hdc = BeginPaint(hWnd, out ps);
      uint bg;
      string label = CurrentLabel(out bg);
      IntPtr brush = CreateSolidBrush(bg);
      var rc = new Native.RECT { Left = 0, Top = 0, Right = HUD_W, Bottom = HUD_H };
      FillRect(hdc, ref rc, brush);
      DeleteObject(brush);
      SetBkMode(hdc, TRANSPARENT_BK);
      SetTextColor(hdc, 0x00FFFFFF);
      DrawText(hdc, label, label.Length, ref rc, DT_CENTER | DT_VCENTER | DT_SINGLELINE);
      EndPaint(hWnd, ref ps);
      return IntPtr.Zero;
    }
    if (msg == WM_DESTROY) {
      KillTimer(hWnd, new IntPtr(1));
      PostQuitMessage(0);
      return IntPtr.Zero;
    }
    return DefWindowProc(hWnd, msg, wParam, lParam);
  }

  public static void Start() {
    lock (_hudLock) {
      if (_running) return;
      _running = true;
      var t = new Thread(delegate () {
        try {
          IntPtr hInst = GetModuleHandle(null);
          _wndProc = new WndProcDelegate(HudWndProc);
          string cls = "CU_StatusHud_Class_" + Process.GetCurrentProcess().Id;
          var wc = new WNDCLASSEX {
            cbSize = (uint)Marshal.SizeOf(typeof(WNDCLASSEX)),
            lpfnWndProc = _wndProc,
            hInstance = hInst,
            lpszClassName = cls
          };
          RegisterClassEx(ref wc);
          int sw = Native.GetSystemMetrics(0);
          int x = Math.Max(0, sw - (HUD_W + 12));
          IntPtr h = CreateWindowEx(
            WS_EX_TOPMOST | WS_EX_TRANSPARENT | WS_EX_TOOLWINDOW | WS_EX_LAYERED | WS_EX_NOACTIVATE,
            cls, "CU Status", WS_POPUP, x, 10, HUD_W, HUD_H, IntPtr.Zero, IntPtr.Zero, hInst, IntPtr.Zero);
          if (h == IntPtr.Zero) { _running = false; return; }
          _hwnd = h;
          _visible = false;
          SetLayeredWindowAttributes(h, 0, 215, LWA_ALPHA);
          SetTimer(h, new IntPtr(1), 150, IntPtr.Zero);
          MSG m;
          while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) {
            TranslateMessage(ref m);
            DispatchMessage(ref m);
          }
        } catch { }
        finally {
          _hwnd = IntPtr.Zero;
          _visible = false;
          _running = false;
        }
      });
      t.IsBackground = true;
      t.Name = "CU_StatusHud";
      t.Start();
    }
  }

  public static void Stop() {
    lock (_hudLock) {
      IntPtr h = _hwnd;
      if (h != IntPtr.Zero) PostMessage(h, WM_CLOSE, IntPtr.Zero, IntPtr.Zero);
      _running = false;
    }
  }
}

// Thread-safe daemon scheduler: RW concurrency classification, Display Leases, Display Fence,
// FIFO Input Queue + Transaction/TTL Input Lease, atomic worker tracking, cursor-restore policy, and per-display/agent focus tracking.
public static class DaemonScheduler {
  static readonly object _sync = new object();

  class LeaseInfo {
    public string AgentId;
    public long ExpiresAtMs;
  }

  class DisplayLeaseWaiter {
    public string DisplayKey;
    public string AgentId;
  }

  static readonly Dictionary<string, LeaseInfo> _displayLeases = new Dictionary<string, LeaseInfo>(StringComparer.OrdinalIgnoreCase);
  static readonly LinkedList<DisplayLeaseWaiter> _displayLeaseWaitQueue = new LinkedList<DisplayLeaseWaiter>();
  static readonly Dictionary<string, long> _lastFocusedHwnd = new Dictionary<string, long>(StringComparer.OrdinalIgnoreCase);
  static readonly LinkedList<string> _waitQueue = new LinkedList<string>();

  static int _activeWorkers = 0;
  static int _activeTaskWorkers = 0;
  static volatile bool _restoreCursorEnabled = true;
  static volatile bool _restoreFocusEnabled = true;

  // Active pre-batch user context for immediate cursor + focus restoration when user triggers User Lock mid-batch
  static readonly object _ctxLock = new object();
  static volatile bool _hasPreBatchContext = false;
  static IntPtr _preBatchFg = IntPtr.Zero;
  static int _preBatchPhysX = 0;
  static int _preBatchPhysY = 0;
  static bool _preBatchHasPhys = false;
  static int _restoredForPreemptEpisode = 0;
  static int _preBatchOwnerThreadId = -1;
  static long _physSeqAfterRestore = -1;
  static long _contextEpisodeGen = 0;
  static bool _hasAgentCheckpoint = false;
  static bool _agentCheckpointHasPos = false;
  static IntPtr _agentCheckpointFg = IntPtr.Zero;
  static int _agentCheckpointX = 0;
  static int _agentCheckpointY = 0;
  public static Action OnPreemptRestoreCallback = null;
  public static Action OnAgentResumeRestoreCallback = null;
  static string _inputLeaseAgent = null;
  static long _inputLeaseExpiresAtMs = 0;
  static bool _inputSectionBusy = false;
  static string _inputSectionToken = null;
  static string _inputSectionAgent = null;

  static readonly HashSet<string> ReadOnlyActions = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
    "screenshot", "ocr", "ocr_status", "snapshot", "find", "pixel", "wait_for", "wait_change",
    "wait_stable", "wait_pixel", "windows", "screen_size", "cursor_position", "wait"
  };

  static readonly HashSet<string> HeadlessUiaActions = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
    "uia_invoke", "uia_set_value", "uia_toggle"
  };

  static readonly HashSet<string> HeadlessNonInputActions = new HashSet<string>(StringComparer.OrdinalIgnoreCase) {
    "exec"
  };

  public static bool RestoreCursorEnabled {
    get { return _restoreCursorEnabled; }
    set { _restoreCursorEnabled = value; }
  }
  public static bool RestoreFocusEnabled {
    get { return _restoreFocusEnabled; }
    set { _restoreFocusEnabled = value; }
  }

  public static int ActiveTaskWorkers { get { return Volatile.Read(ref _activeTaskWorkers); } }
  public static int QueuedInputCount { get { lock (_sync) { return _waitQueue.Count; } } }
  public static int QueuedDisplayLeaseCount { get { lock (_sync) { return _displayLeaseWaitQueue.Count; } } }
  public static int PendingTaskCount() {
    int tasks = Volatile.Read(ref _activeTaskWorkers);
    int waiting = UserPreempt.WaitingCount + QueuedInputCount;
    return tasks >= waiting ? tasks : waiting;
  }
  public static int IncrementActiveTaskWorkers() { return Interlocked.Increment(ref _activeTaskWorkers); }
  public static int DecrementActiveTaskWorkers() {
    while (true) {
      int cur = Volatile.Read(ref _activeTaskWorkers);
      int next = cur > 0 ? cur - 1 : 0;
      if (Interlocked.CompareExchange(ref _activeTaskWorkers, next, cur) == cur) return next;
    }
  }

  public static int ActiveWorkers { get { return Volatile.Read(ref _activeWorkers); } }
  public static int IncrementActiveWorkers() { return Interlocked.Increment(ref _activeWorkers); }
  public static int DecrementActiveWorkers() {
    while (true) {
      int cur = Volatile.Read(ref _activeWorkers);
      int next = cur > 0 ? cur - 1 : 0;
      if (Interlocked.CompareExchange(ref _activeWorkers, next, cur) == cur) return next;
    }
  }

  public static void NotifyAllWaiters() {
    lock (_sync) { Monitor.PulseAll(_sync); }
  }

  public static void ResetForTest() {
    lock (_sync) {
      _displayLeases.Clear();
      _displayLeaseWaitQueue.Clear();
      _lastFocusedHwnd.Clear();
      _waitQueue.Clear();
      Volatile.Write(ref _activeWorkers, 0);
      Volatile.Write(ref _activeTaskWorkers, 0);
      _restoreCursorEnabled = true;
      _restoreFocusEnabled = true;
      ClearPreBatchUserContext();
      OnPreemptRestoreCallback = null;
      OnAgentResumeRestoreCallback = null;
      _inputLeaseAgent = null;
      _inputLeaseExpiresAtMs = 0;
      _inputSectionBusy = false;
      _inputSectionToken = null;
      _inputSectionAgent = null;
      Monitor.PulseAll(_sync);
    }
  }

  static string FirstToken(string cmdLine) {
    if (string.IsNullOrWhiteSpace(cmdLine)) return "";
    string s = cmdLine.TrimStart();
    int i = 0;
    while (i < s.Length && !char.IsWhiteSpace(s[i])) i++;
    return s.Substring(0, i);
  }

  public static bool IsReadOnlyCommand(string cmdLine) {
    string action = FirstToken(cmdLine);
    return ReadOnlyActions.Contains(action) || action.StartsWith("__", StringComparison.Ordinal);
  }

  public static bool IsHeadlessUiaCommand(string cmdLine) {
    return HeadlessUiaActions.Contains(FirstToken(cmdLine));
  }

  public static bool IsHeadlessCommand(string cmdLine) {
    string action = FirstToken(cmdLine);
    return HeadlessUiaActions.Contains(action) || HeadlessNonInputActions.Contains(action);
  }

  public static bool CommandNeedsUserPreemptWait(string cmdLine) {
    if (string.IsNullOrWhiteSpace(cmdLine)) return false;
    return !IsReadOnlyCommand(cmdLine) && !IsHeadlessCommand(cmdLine);
  }

  public static bool BatchNeedsInputLock(string[] cmds) {
    if (cmds == null) return false;
    for (int i = 0; i < cmds.Length; i++) {
      string c = cmds[i];
      if (string.IsNullOrWhiteSpace(c)) continue;
      if (!IsReadOnlyCommand(c) && !IsHeadlessCommand(c)) return true;
    }
    return false;
  }

  // ---------- Display Fence & Point-to-Lease Check ----------
  public static string CheckFence(int x, int y, int l, int t, int r, int b, string displayName) {
    if (x < l || x >= r || y < t || y >= b) {
      return string.Format("FENCE_VIOLATION: point ({0},{1}) is outside {2} bounds ({3},{4})-({5},{6})",
        x, y, displayName, l, t, r, b);
    }
    return null;
  }

  // Checks whether a global point (x, y) lands inside any display leased by another agent.
  public static string CheckPointLease(int x, int y, string agentId, string[] displayKeys, int[] lefts, int[] tops, int[] rights, int[] bottoms) {
    if (displayKeys == null) return null;
    for (int i = 0; i < displayKeys.Length; i++) {
      if (x >= lefts[i] && x < rights[i] && y >= tops[i] && y < bottoms[i]) {
        return CheckDisplayLease(displayKeys[i], agentId);
      }
    }
    return null;
  }

  public static bool HasActivePreBatchContext { get { return _hasPreBatchContext; } }

  public static bool HasPendingPreemptResume() {
    return Volatile.Read(ref _restoredForPreemptEpisode) != 0;
  }

  public static bool IsPreBatchOwnerThread() {
    lock (_ctxLock) {
      return _hasPreBatchContext && _preBatchOwnerThreadId == Thread.CurrentThread.ManagedThreadId;
    }
  }

  public static void SetPreBatchUserContext(IntPtr prevFg, int prevPhysX, int prevPhysY, bool hasPrevPhys) {
    lock (_ctxLock) {
      _preBatchFg = prevFg;
      _preBatchPhysX = prevPhysX;
      _preBatchPhysY = prevPhysY;
      _preBatchHasPhys = hasPrevPhys;
      _preBatchOwnerThreadId = Thread.CurrentThread.ManagedThreadId;
      _physSeqAfterRestore = -1;
      Interlocked.Increment(ref _contextEpisodeGen);
      _hasAgentCheckpoint = false;
      _agentCheckpointHasPos = false;
      _agentCheckpointFg = IntPtr.Zero;
      _agentCheckpointX = 0;
      _agentCheckpointY = 0;
      Volatile.Write(ref _restoredForPreemptEpisode, 0);
      _hasPreBatchContext = true;
    }
  }

  public static void ClearPreBatchUserContext() {
    lock (_ctxLock) {
      _hasPreBatchContext = false;
      _preBatchOwnerThreadId = -1;
      _physSeqAfterRestore = -1;
      Interlocked.Increment(ref _contextEpisodeGen);
      _preBatchFg = IntPtr.Zero;
      _preBatchHasPhys = false;
      _hasAgentCheckpoint = false;
      _agentCheckpointHasPos = false;
      _agentCheckpointFg = IntPtr.Zero;
      _agentCheckpointX = 0;
      _agentCheckpointY = 0;
      Volatile.Write(ref _restoredForPreemptEpisode, 0);
    }
  }

  public static void RefreshPreBatchUserContextOnResume() {
    bool hadCheckpoint = false;
    bool agentHasPos = false;
    IntPtr agentFg = IntPtr.Zero;
    int agentX = 0, agentY = 0;
    lock (_ctxLock) {
      if (!_hasPreBatchContext || _preBatchOwnerThreadId != Thread.CurrentThread.ManagedThreadId) return;
      Interlocked.Increment(ref _contextEpisodeGen);
      if (_hasAgentCheckpoint) {
        try {
          IntPtr fg = Native.GetForegroundWindow();
          if (fg != IntPtr.Zero) _preBatchFg = fg;
        } catch { }
      }
      if (UserPreempt.HasPhysicalMouse && (_physSeqAfterRestore < 0 || UserPreempt.PhysicalMouseSeq != _physSeqAfterRestore)) {
        _preBatchPhysX = UserPreempt.LastPhysicalMouseX;
        _preBatchPhysY = UserPreempt.LastPhysicalMouseY;
        _preBatchHasPhys = true;
      }
      _physSeqAfterRestore = -1;
      hadCheckpoint = _hasAgentCheckpoint;
      agentHasPos = _agentCheckpointHasPos;
      agentFg = _agentCheckpointFg;
      agentX = _agentCheckpointX;
      agentY = _agentCheckpointY;
      _hasAgentCheckpoint = false;
      _agentCheckpointHasPos = false;
      Volatile.Write(ref _restoredForPreemptEpisode, 0);
    }
    // Restore the interrupted batch's window focus & cursor checkpoint so remaining batch steps stay atomic.
    if (hadCheckpoint && !UserPreempt.IsAborted && !UserPreempt.IsPreempted()) {
      Action cb = OnAgentResumeRestoreCallback;
      if (cb != null) {
        try { cb(); } catch { }
        return;
      }
      try {
        // Move cursor into position BEFORE focusing the AI window so 3D games never see a cross-monitor cursor jump while focused.
        if (agentHasPos) {
          Native.RestoreCursorRaw(agentX, agentY);
        }
        if (agentFg != IntPtr.Zero && Native.IsWindow(agentFg) && Native.IsWindowVisible(agentFg) && !Native.IsIconic(agentFg)) {
          Native.ForceForegroundRaw(agentFg, false);
        }
      } catch { }
    }
  }

  public static void SchedulePreemptContextRestore() {
    if (Interlocked.CompareExchange(ref _restoredForPreemptEpisode, 1, 0) != 0) return;
    long expectedGen = Interlocked.Read(ref _contextEpisodeGen);
    ThreadPool.QueueUserWorkItem(delegate (object _) {
      TryRestoreUserContextNow(expectedGen);
    });
  }

  public static bool TryRestoreUserContextNow() {
    return TryRestoreUserContextNow(Interlocked.Read(ref _contextEpisodeGen));
  }

  public static bool TryRestoreUserContextNow(long expectedGen) {
    if (!UserPreempt.IsPreempted() || UserPreempt.IsAborted) return false;
    IntPtr prevFg;
    int px, py;
    bool hasPhys;
    lock (_ctxLock) {
      if (!_hasPreBatchContext || Interlocked.Read(ref _contextEpisodeGen) != expectedGen) return false;
      prevFg = _preBatchFg;
      px = _preBatchPhysX;
      py = _preBatchPhysY;
      hasPhys = _preBatchHasPhys;
    }
    // Release held left mouse button immediately so restoring cursor never drags across the user's screen.
    if (Native.IsLeftButtonHeld) {
      try { Native.LeftUp(); } catch { }
    }
    Action cb = OnPreemptRestoreCallback;
    if (cb != null) {
      lock (_ctxLock) {
        if (!_hasPreBatchContext || Interlocked.Read(ref _contextEpisodeGen) != expectedGen) return false;
        _hasAgentCheckpoint = true;
      }
      if (!UserPreempt.IsPreempted() || UserPreempt.IsAborted) return false;
      try { cb(); } catch { }
      return true;
    }
    if (!_restoreCursorEnabled && !_restoreFocusEnabled) return false;
    try {
      List<Native.Display> disps = Native.Displays();
      if (disps == null || disps.Count < 2) return false;
      int n = disps.Count;
      int[] dL = new int[n], dT = new int[n], dR = new int[n], dB = new int[n];
      for (int i = 0; i < n; i++) {
        dL[i] = disps[i].Bounds.Left; dT[i] = disps[i].Bounds.Top;
        dR[i] = disps[i].Bounds.Right; dB[i] = disps[i].Bounds.Bottom;
      }
      if (!UserPreempt.IsPreempted() || UserPreempt.IsAborted || Interlocked.Read(ref _contextEpisodeGen) != expectedGen) return false;
      Native.POINT cur;
      bool gotCur = Native.GetCursorPos(out cur);
      IntPtr curFg = Native.GetForegroundWindow();
      bool restoredCursor = false;
      bool restoredFocus = false;
      // Restore focus to user window FIRST so an AI-controlled 3D game unfocuses and releases ClipCursor/camera lock
      // before moving the cursor across monitors.
      if (_restoreFocusEnabled && prevFg != IntPtr.Zero) {
        if (curFg != prevFg && Native.IsWindow(prevFg) && Native.IsWindowVisible(prevFg) && !Native.IsIconic(prevFg)) {
          Native.RECT fr;
          if (Native.GetWindowRect(prevFg, out fr)) {
            int fcx = (fr.Left + fr.Right) / 2;
            int fcy = (fr.Top + fr.Bottom) / 2;
            int ax = gotCur ? cur.X : 0;
            int ay = gotCur ? cur.Y : 0;
            Native.RECT ar;
            if (curFg != IntPtr.Zero && Native.GetWindowRect(curFg, out ar)) {
              ax = (ar.Left + ar.Right) / 2;
              ay = (ar.Top + ar.Bottom) / 2;
            }
            if (IsDifferentDisplay(ax, ay, fcx, fcy, dL, dT, dR, dB)) {
              if (!UserPreempt.IsPreempted() || UserPreempt.IsAborted || Interlocked.Read(ref _contextEpisodeGen) != expectedGen) return false;
              Native.ForceForegroundRaw(prevFg, false);
              restoredFocus = true;
            }
          }
        }
      }
      if (_restoreCursorEnabled && hasPhys && gotCur) {
        if (IsDifferentDisplay(cur.X, cur.Y, px, py, dL, dT, dR, dB)) {
          if (UserPreempt.IsPreempted() && !UserPreempt.IsAborted && Interlocked.Read(ref _contextEpisodeGen) == expectedGen) {
            Native.RestoreCursorRaw(px, py);
            lock (_ctxLock) {
              if (_hasPreBatchContext && Interlocked.Read(ref _contextEpisodeGen) == expectedGen) {
                _physSeqAfterRestore = UserPreempt.PhysicalMouseSeq;
              }
            }
            restoredCursor = true;
          }
        }
      }
      if (restoredCursor || restoredFocus) {
        lock (_ctxLock) {
          if (_hasPreBatchContext && Interlocked.Read(ref _contextEpisodeGen) == expectedGen) {
            _agentCheckpointFg = restoredFocus ? curFg : IntPtr.Zero;
            _agentCheckpointHasPos = restoredCursor && gotCur;
            if (restoredCursor && gotCur) { _agentCheckpointX = cur.X; _agentCheckpointY = cur.Y; }
            _hasAgentCheckpoint = true;
          }
        }
      }
      return restoredCursor || restoredFocus;
    } catch { return false; }
  }

  public static bool RestoreUserContextOnBatchEnd() {
    if (UserPreempt.IsPreempted() || UserPreempt.IsAborted) return false;
    IntPtr prevFg;
    int px, py;
    bool hasPhys;
    lock (_ctxLock) {
      if (!_hasPreBatchContext) return false;
      prevFg = _preBatchFg;
      px = _preBatchPhysX;
      py = _preBatchPhysY;
      hasPhys = _preBatchHasPhys;
    }
    bool wantCursor = _restoreCursorEnabled && hasPhys;
    bool wantFocus = _restoreFocusEnabled && prevFg != IntPtr.Zero;
    if (!wantCursor && !wantFocus) return false;
    try {
      List<Native.Display> disps = Native.Displays();
      if (disps == null || disps.Count < 2) return false;
      int n = disps.Count;
      int[] dL = new int[n], dT = new int[n], dR = new int[n], dB = new int[n];
      for (int i = 0; i < n; i++) {
        dL[i] = disps[i].Bounds.Left; dT[i] = disps[i].Bounds.Top;
        dR[i] = disps[i].Bounds.Right; dB[i] = disps[i].Bounds.Bottom;
      }
      Native.POINT cur;
      bool gotCur = Native.GetCursorPos(out cur);
      IntPtr curFg = Native.GetForegroundWindow();
      bool restored = false;
      // Restore focus to user window FIRST so an AI-controlled 3D game unfocuses and releases ClipCursor/camera lock
      // before silently restoring the user's cursor position.
      if (wantFocus && curFg != prevFg && Native.IsWindow(prevFg) && Native.IsWindowVisible(prevFg) && !Native.IsIconic(prevFg)) {
        Native.RECT fr;
        if (Native.GetWindowRect(prevFg, out fr)) {
          int fcx = (fr.Left + fr.Right) / 2;
          int fcy = (fr.Top + fr.Bottom) / 2;
          int ax = gotCur ? cur.X : 0;
          int ay = gotCur ? cur.Y : 0;
          Native.RECT ar;
          if (curFg != IntPtr.Zero && Native.GetWindowRect(curFg, out ar)) {
            ax = (ar.Left + ar.Right) / 2;
            ay = (ar.Top + ar.Bottom) / 2;
          }
          if (IsDifferentDisplay(ax, ay, fcx, fcy, dL, dT, dR, dB)) {
            Native.ForceForegroundRaw(prevFg, false);
            restored = true;
          }
        }
      }
      if (wantCursor && gotCur && IsDifferentDisplay(cur.X, cur.Y, px, py, dL, dT, dR, dB)) {
        Native.RestoreCursorSilent(px, py);
        restored = true;
      }
      return restored;
    } catch { return false; }
  }

  // Returns true if physical cursor (physX, physY) and target (clickX, clickY) reside on DIFFERENT displays.
  public static bool IsDifferentDisplay(int clickX, int clickY, int physX, int physY, int[] lefts, int[] tops, int[] rights, int[] bottoms) {
    if (lefts == null || lefts.Length < 2) return false;
    int dClick = -1, dPhys = -1;
    for (int i = 0; i < lefts.Length; i++) {
      if (clickX >= lefts[i] && clickX < rights[i] && clickY >= tops[i] && clickY < bottoms[i]) dClick = i;
      if (physX >= lefts[i] && physX < rights[i] && physY >= tops[i] && physY < bottoms[i]) dPhys = i;
    }
    return dClick >= 0 && dPhys >= 0 && dClick != dPhys;
  }

  // Estimates a safe client read timeout (seconds) for a batch containing long wait_for / wait / key_hold commands.
  public static int ComputeEffectiveTimeoutSec(string[] cmds, int baseTimeoutSec) {
    int total = 0;
    if (cmds != null) {
      for (int i = 0; i < cmds.Length; i++) {
        string c = cmds[i];
        if (string.IsNullOrWhiteSpace(c)) continue;
        string[] toks = c.Split(new[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
        for (int t = 0; t < toks.Length - 1; t++) {
          if (string.Equals(toks[t], "-Timeout", StringComparison.OrdinalIgnoreCase)) {
            double sec;
            if (double.TryParse(toks[t + 1], out sec) && sec > 0) total += (int)Math.Ceiling(sec);
          } else if (string.Equals(toks[t], "-Ms", StringComparison.OrdinalIgnoreCase)) {
            int ms;
            if (int.TryParse(toks[t + 1], out ms) && ms > 0) total += (int)Math.Ceiling(ms / 1000.0);
          }
        }
      }
    }
    int needed = total > 0 ? total + 30 : baseTimeoutSec;
    return Math.Max(baseTimeoutSec, needed);
  }

  // ---------- Display Leases ----------
  static bool DisplayKeysOverlap(string a, string b) {
    return string.Equals(a, "all", StringComparison.OrdinalIgnoreCase) ||
           string.Equals(b, "all", StringComparison.OrdinalIgnoreCase) ||
           string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
  }

  static void PurgeExpiredLocked(long nowMs) {
    bool pulsed = false;
    var expired = new List<string>();
    foreach (var kv in _displayLeases) {
      if (kv.Value.ExpiresAtMs <= nowMs) expired.Add(kv.Key);
    }
    if (expired.Count > 0) {
      foreach (var k in expired) _displayLeases.Remove(k);
      pulsed = true;
    }
    if (_inputLeaseAgent != null && _inputLeaseExpiresAtMs <= nowMs) {
      _inputLeaseAgent = null;
      _inputLeaseExpiresAtMs = 0;
      pulsed = true;
    }
    if (pulsed) Monitor.PulseAll(_sync);
  }

  static string FindDisplayLeaseConflictLocked(string displayKey, string agentId, long now) {
    if (string.Equals(displayKey, "all", StringComparison.OrdinalIgnoreCase)) {
      foreach (var kv in _displayLeases) {
        if (!string.Equals(kv.Value.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
          long rem = Math.Max(0, (kv.Value.ExpiresAtMs - now) / 1000);
          return string.Format(
            "DISPLAY_LEASE_CONFLICT: display '{0}' is leased by '{1}' ({2}s remaining)", kv.Key, kv.Value.AgentId, rem);
        }
      }
    } else {
      LeaseInfo allLease;
      if (_displayLeases.TryGetValue("all", out allLease) &&
          !string.Equals(allLease.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
        long rem = Math.Max(0, (allLease.ExpiresAtMs - now) / 1000);
        return string.Format(
          "DISPLAY_LEASE_CONFLICT: display 'all' is leased by '{0}' ({1}s remaining)", allLease.AgentId, rem);
      }
    }
    LeaseInfo cur;
    if (_displayLeases.TryGetValue(displayKey, out cur) &&
        !string.Equals(cur.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
      long rem = Math.Max(0, (cur.ExpiresAtMs - now) / 1000);
      return string.Format(
        "DISPLAY_LEASE_CONFLICT: display '{0}' is leased by '{1}' ({2}s remaining)", displayKey, cur.AgentId, rem);
    }
    return null;
  }

  static bool AgentHoldsDisplayLeaseLocked(string displayKey, string agentId) {
    LeaseInfo cur;
    if (_displayLeases.TryGetValue(displayKey, out cur) &&
        string.Equals(cur.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
      return true;
    }
    if (_displayLeases.TryGetValue("all", out cur) &&
        string.Equals(cur.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
      return true;
    }
    return false;
  }

  static bool HasEarlierConflictingWaiterLocked(LinkedListNode<DisplayLeaseWaiter> targetNode, string displayKey, string agentId) {
    for (var n = _displayLeaseWaitQueue.First; n != null && n != targetNode; n = n.Next) {
      if (DisplayKeysOverlap(n.Value.DisplayKey, displayKey) &&
          !string.Equals(n.Value.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
        return true;
      }
    }
    return false;
  }

  public static string AcquireDisplayLease(string displayKey, string agentId, int ttlSec) {
    return AcquireDisplayLease(displayKey, agentId, ttlSec, 0, null, 5000);
  }

  public static string AcquireDisplayLease(string displayKey, string agentId, int ttlSec, int waitTimeoutMs, Action<string> onHeartbeat, int heartbeatIntervalMs) {
    if (string.IsNullOrWhiteSpace(displayKey)) throw new ArgumentException("displayKey required");
    if (string.IsNullOrWhiteSpace(agentId)) throw new ArgumentException("agentId required");
    if (ttlSec <= 0) ttlSec = 300;
    if (ttlSec > 3600) ttlSec = 3600;
    if (waitTimeoutMs < 0) waitTimeoutMs = 0;

    // Fast path: non-blocking check (default / backwards compatible)
    if (waitTimeoutMs == 0) {
      long now = UserPreempt.NowMs();
      lock (_sync) {
        PurgeExpiredLocked(now);
        string conflict = FindDisplayLeaseConflictLocked(displayKey, agentId, now);
        if (conflict != null) throw new InvalidOperationException(conflict);
        bool isRenewal = AgentHoldsDisplayLeaseLocked(displayKey, agentId);
        if (!isRenewal && HasEarlierConflictingWaiterLocked(null, displayKey, agentId)) {
          throw new InvalidOperationException(string.Format(
            "DISPLAY_LEASE_CONFLICT: display '{0}' has an earlier queued waiter", displayKey));
        }
        _displayLeases[displayKey] = new LeaseInfo { AgentId = agentId, ExpiresAtMs = now + (long)ttlSec * 1000L };
        return string.Format("leased display={0} agent={1} ttl_sec={2}", displayKey, agentId, ttlSec);
      }
    }

    // FIFO blocking wait path with abort/disconnect/timeout handling
    UserPreempt.ThrowIfAborted();
    UserPreempt.ThrowIfClientDisconnected();
    long start = UserPreempt.NowMs();
    long deadline = start + waitTimeoutMs;
    long lastBeat = start;
    var waiter = new DisplayLeaseWaiter { DisplayKey = displayKey, AgentId = agentId };
    LinkedListNode<DisplayLeaseWaiter> node = null;
    lock (_sync) {
      PurgeExpiredLocked(start);
      // Allow current holder to renew in place without deadlocking behind queued waiters
      if (AgentHoldsDisplayLeaseLocked(displayKey, agentId) && FindDisplayLeaseConflictLocked(displayKey, agentId, start) == null) {
        _displayLeases[displayKey] = new LeaseInfo { AgentId = agentId, ExpiresAtMs = start + (long)ttlSec * 1000L };
        return string.Format("leased display={0} agent={1} ttl_sec={2}", displayKey, agentId, ttlSec);
      }
      node = _displayLeaseWaitQueue.AddLast(waiter);
    }
    try {
      while (true) {
        UserPreempt.ThrowIfAborted();
        UserPreempt.ThrowIfClientDisconnected();
        bool sendBeat = false;
        lock (_sync) {
          UserPreempt.ThrowIfAborted();
          long now = UserPreempt.NowMs();
          PurgeExpiredLocked(now);
          string conflict = FindDisplayLeaseConflictLocked(displayKey, agentId, now);
          bool blockedByEarlier = HasEarlierConflictingWaiterLocked(node, displayKey, agentId);
          if (conflict == null && !blockedByEarlier) {
            _displayLeaseWaitQueue.Remove(node);
            node = null;
            _displayLeases[displayKey] = new LeaseInfo { AgentId = agentId, ExpiresAtMs = now + (long)ttlSec * 1000L };
            Monitor.PulseAll(_sync);
            return string.Format("leased display={0} agent={1} ttl_sec={2}", displayKey, agentId, ttlSec);
          }
          long rem = deadline - now;
          if (rem <= 0) {
            string reason = conflict ?? string.Format("DISPLAY_LEASE_CONFLICT: display '{0}' has an earlier queued waiter", displayKey);
            throw new TimeoutException("DISPLAY_LEASE_TIMEOUT: " + reason);
          }
          if (onHeartbeat != null && heartbeatIntervalMs > 0 && (now - lastBeat) >= heartbeatIntervalMs) {
            lastBeat = now;
            sendBeat = true;
          } else {
            long waitMs = Math.Min(100L, rem);
            Monitor.Wait(_sync, (int)waitMs);
          }
        }
        if (sendBeat) {
          try { onHeartbeat("LEASE_WAIT"); } catch { }
        }
      }
    } finally {
      if (node != null) {
        lock (_sync) {
          if (node.List != null) _displayLeaseWaitQueue.Remove(node);
          Monitor.PulseAll(_sync);
        }
      }
    }
  }

  public static string ReleaseDisplayLease(string agentId, string displayKey) {
    long now = UserPreempt.NowMs();
    lock (_sync) {
      PurgeExpiredLocked(now);
      int removed = 0;
      if (!string.IsNullOrWhiteSpace(displayKey)) {
        LeaseInfo cur;
        if (_displayLeases.TryGetValue(displayKey, out cur) &&
            (string.IsNullOrWhiteSpace(agentId) || string.Equals(cur.AgentId, agentId, StringComparison.OrdinalIgnoreCase))) {
          _displayLeases.Remove(displayKey);
          removed = 1;
        }
      } else {
        var keys = new List<string>();
        foreach (var kv in _displayLeases) {
          if (string.IsNullOrWhiteSpace(agentId) || string.Equals(kv.Value.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
            keys.Add(kv.Key);
          }
        }
        foreach (var k in keys) { _displayLeases.Remove(k); removed++; }
      }
      if (removed > 0) Monitor.PulseAll(_sync);
      return string.Format("released {0} display lease(s)", removed);
    }
  }

  public static string CheckDisplayLease(string displayKey, string agentId) {
    if (string.IsNullOrWhiteSpace(displayKey)) return null;
    long now = UserPreempt.NowMs();
    lock (_sync) {
      PurgeExpiredLocked(now);
      if (string.Equals(displayKey, "all", StringComparison.OrdinalIgnoreCase)) {
        foreach (var kv in _displayLeases) {
          if (string.IsNullOrWhiteSpace(agentId) || !string.Equals(kv.Value.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
            long rem = Math.Max(0, (kv.Value.ExpiresAtMs - now) / 1000);
            return string.Format("DISPLAY_LEASE_DENIED: display '{0}' is leased by '{1}' ({2}s remaining); caller agent='{3}' cannot target 'all'",
              kv.Key, kv.Value.AgentId, rem, agentId ?? "");
          }
        }
        return null;
      }
      LeaseInfo allLease;
      if (_displayLeases.TryGetValue("all", out allLease)) {
        if (string.IsNullOrWhiteSpace(agentId) || !string.Equals(allLease.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
          long rem = Math.Max(0, (allLease.ExpiresAtMs - now) / 1000);
          return string.Format("DISPLAY_LEASE_DENIED: display 'all' is leased by '{0}' ({1}s remaining); caller agent='{2}'",
            allLease.AgentId, rem, agentId ?? "");
        }
      }
      LeaseInfo cur;
      if (_displayLeases.TryGetValue(displayKey, out cur)) {
        if (string.IsNullOrWhiteSpace(agentId) || !string.Equals(cur.AgentId, agentId, StringComparison.OrdinalIgnoreCase)) {
          long rem = Math.Max(0, (cur.ExpiresAtMs - now) / 1000);
          return string.Format("DISPLAY_LEASE_DENIED: display '{0}' is leased by '{1}' ({2}s remaining); caller agent='{3}'",
            displayKey, cur.AgentId, rem, agentId ?? "");
        }
      }
      return null;
    }
  }

  public static string ListLeases() {
    long now = UserPreempt.NowMs();
    lock (_sync) {
      PurgeExpiredLocked(now);
      var sb = new StringBuilder();
      if (_inputLeaseAgent != null) {
        sb.AppendFormat("input_lease: agent={0} remaining_ms={1}", _inputLeaseAgent, Math.Max(0, _inputLeaseExpiresAtMs - now));
      } else {
        sb.Append("input_lease: none");
      }
      if (_displayLeases.Count == 0) {
        sb.Append("\ndisplay_leases: none");
      } else {
        foreach (var kv in _displayLeases) {
          sb.AppendFormat("\ndisplay_lease: display={0} agent={1} remaining_ms={2}",
            kv.Key, kv.Value.AgentId, Math.Max(0, kv.Value.ExpiresAtMs - now));
        }
      }
      return sb.ToString();
    }
  }

  // ---------- FIFO Input Queue & Transaction/TTL Lease ----------
  public static string AcquireInputLease(string agentId, int ttlSec, int waitTimeoutMs) {
    return AcquireInputLease(agentId, ttlSec, waitTimeoutMs, null);
  }

  public static string AcquireInputLease(string agentId, int ttlSec, int waitTimeoutMs, string currentSectionToken) {
    UserPreempt.ThrowIfAborted();
    if (string.IsNullOrWhiteSpace(agentId)) throw new ArgumentException("agentId required");
    if (ttlSec <= 0) ttlSec = 30;
    if (ttlSec > 300) ttlSec = 300;
    long deadline = UserPreempt.NowMs() + Math.Max(100, waitTimeoutMs);
    lock (_sync) {
      while (true) {
        UserPreempt.ThrowIfAborted();
        long now = UserPreempt.NowMs();
        PurgeExpiredLocked(now);
        bool leaseFree = (_inputLeaseAgent == null || string.Equals(_inputLeaseAgent, agentId, StringComparison.OrdinalIgnoreCase));
        bool holdsSection = (!string.IsNullOrEmpty(currentSectionToken) && _inputSectionBusy && _inputSectionToken == currentSectionToken);
        bool sectionFree = (!_inputSectionBusy || holdsSection || string.Equals(_inputSectionAgent, agentId, StringComparison.OrdinalIgnoreCase));
        if (leaseFree && sectionFree) {
          _inputLeaseAgent = agentId;
          _inputLeaseExpiresAtMs = now + (long)ttlSec * 1000L;
          if (holdsSection) _inputSectionAgent = agentId;
          return string.Format("locked input agent={0} ttl_sec={1}", agentId, ttlSec);
        }
        long rem = deadline - now;
        if (rem <= 0) {
          throw new TimeoutException(string.Format("INPUT_LOCK_TIMEOUT: held by lease='{0}' section='{1}'",
            _inputLeaseAgent ?? "", _inputSectionAgent ?? ""));
        }
        Monitor.Wait(_sync, (int)Math.Min(100L, rem));
      }
    }
  }

  public static string ReleaseInputLease(string agentId) {
    lock (_sync) {
      if (_inputLeaseAgent == null) return "input lock was not held";
      if (!string.IsNullOrWhiteSpace(agentId) &&
          !string.Equals(_inputLeaseAgent, agentId, StringComparison.OrdinalIgnoreCase)) {
        throw new InvalidOperationException(string.Format("INPUT_UNLOCK_DENIED: lock held by '{0}', not '{1}'",
          _inputLeaseAgent, agentId));
      }
      string prev = _inputLeaseAgent;
      _inputLeaseAgent = null;
      _inputLeaseExpiresAtMs = 0;
      Monitor.PulseAll(_sync);
      return string.Format("unlocked input agent={0}", prev);
    }
  }

  public static string EnterInputSection(string agentId, int waitTimeoutMs) {
    return EnterInputSection(agentId, waitTimeoutMs, null, 0);
  }

  public static string EnterInputSection(string agentId, int waitTimeoutMs, Action<string> onHeartbeat, int heartbeatIntervalMs) {
    UserPreempt.ThrowIfAborted();
    long start = UserPreempt.NowMs();
    long deadline = start + Math.Max(100, waitTimeoutMs);
    long lastBeat = start;
    string token = Guid.NewGuid().ToString("N");
    LinkedListNode<string> node = null;

    long preemptWaitStart = -1;
    lock (_sync) { node = _waitQueue.AddLast(token); }
    try {
      while (true) {
        UserPreempt.ThrowIfAborted();
        UserPreempt.ThrowIfClientDisconnected();
        long now = UserPreempt.NowMs();
        long remTotal = deadline - now;
        if (remTotal <= 0) throw new TimeoutException("INPUT_QUEUE_TIMEOUT waiting for user preempt/lock");

        if (UserPreempt.IsPreempted()) {
          if (preemptWaitStart < 0) preemptWaitStart = now;
          int maxPreempt = UserPreempt.MaxWaitMs;
          long sliceMs = Math.Min(200L, remTotal);
          if (maxPreempt > 0) {
            long leftPreempt = maxPreempt - (now - preemptWaitStart);
            if (leftPreempt <= 0) {
              throw new TimeoutException("USER_PREEMPT_WAIT_TIMEOUT: user remained active for >" + maxPreempt + "ms");
            }
            if (sliceMs > leftPreempt) sliceMs = leftPreempt;
          }
          if (onHeartbeat != null && heartbeatIntervalMs > 0 && (now - lastBeat) >= heartbeatIntervalMs) {
            lastBeat = now;
            try { onHeartbeat("PREEMPT"); } catch { }
          }
          UserPreempt.WaitIfPreempted((int)sliceMs);
          continue;
        }
        preemptWaitStart = -1;

        lock (_sync) {
          UserPreempt.ThrowIfAborted();
          now = UserPreempt.NowMs();
          PurgeExpiredLocked(now);
          bool isLeaseOwner = (_inputLeaseAgent != null && !string.IsNullOrWhiteSpace(agentId) &&
            string.Equals(_inputLeaseAgent, agentId, StringComparison.OrdinalIgnoreCase));
          bool leaseOk = (_inputLeaseAgent == null || isLeaseOwner);
          bool isHead = (_waitQueue.First != null && _waitQueue.First.Value == token);

          if (leaseOk && !_inputSectionBusy && (isHead || isLeaseOwner)) {
            if (!UserPreempt.IsPreempted()) {
              _waitQueue.Remove(node);
              node = null;
              _inputSectionBusy = true;
              _inputSectionToken = token;
              _inputSectionAgent = agentId ?? "";
              return token;
            }
          }

          long rem = deadline - now;
          if (rem <= 0) {
            throw new TimeoutException(string.Format("INPUT_QUEUE_TIMEOUT: busy={0} lease='{1}'",
              _inputSectionBusy, _inputLeaseAgent ?? ""));
          }
          if (onHeartbeat != null && heartbeatIntervalMs > 0 && (now - lastBeat) >= heartbeatIntervalMs) {
            lastBeat = now;
            try { onHeartbeat("QUEUED"); } catch { }
          }
          Monitor.Wait(_sync, (int)Math.Min(100L, rem));
        }
      }
    } finally {
      if (node != null) {
        lock (_sync) {
          if (node.List != null) _waitQueue.Remove(node);
          Monitor.PulseAll(_sync);
        }
      }
    }
  }

  public static void ExitInputSection(string token) {
    if (string.IsNullOrEmpty(token)) return;
    lock (_sync) {
      if (_inputSectionBusy && _inputSectionToken == token) {
        _inputSectionBusy = false;
        _inputSectionToken = null;
        _inputSectionAgent = null;
        Monitor.PulseAll(_sync);
      }
    }
  }

  // ---------- Per-Display / Per-Agent Focus Tracking ----------
  static string FocusKey(string displayKey, string agentId) {
    return string.IsNullOrWhiteSpace(agentId) ? displayKey : (agentId.Trim() + "::" + displayKey);
  }

  public static void RecordFocus(string displayKey, long hwnd) {
    RecordFocus(displayKey, hwnd, null);
  }

  public static void RecordFocus(string displayKey, long hwnd, string agentId) {
    if (string.IsNullOrWhiteSpace(displayKey) || hwnd == 0) return;
    lock (_sync) {
      _lastFocusedHwnd[displayKey] = hwnd;
      if (!string.IsNullOrWhiteSpace(agentId)) _lastFocusedHwnd[FocusKey(displayKey, agentId)] = hwnd;
    }
  }

  public static long GetLastFocus(string displayKey) {
    return GetLastFocus(displayKey, null);
  }

  public static long GetLastFocus(string displayKey, string agentId) {
    if (string.IsNullOrWhiteSpace(displayKey)) return 0;
    lock (_sync) {
      long h;
      if (!string.IsNullOrWhiteSpace(agentId) && _lastFocusedHwnd.TryGetValue(FocusKey(displayKey, agentId), out h)) return h;
      return _lastFocusedHwnd.TryGetValue(displayKey, out h) ? h : 0;
    }
  }
}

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
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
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
    for (int i = 0; i < list.Count; i++) list[i].Index = i;
    return list;
  }

  public static void MoveToDisplay(IntPtr h, Display d, bool maximize) {
    ShowWindow(h, 9);
    Thread.Sleep(100);
    RECT w = d.Work; int mw = w.Right - w.Left, mh = w.Bottom - w.Top;
    SetWindowPos(h, IntPtr.Zero, w.Left + mw / 10, w.Top + mh / 10, mw * 8 / 10, mh * 8 / 10, 0x0004);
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

  static void Send(INPUT i) {
    if (i.type == INPUT_MOUSE) i.u.mi.dwExtraInfo = UserPreempt.CU_EXTRA_INFO;
    else if (i.type == INPUT_KEYBOARD) i.u.ki.dwExtraInfo = UserPreempt.CU_EXTRA_INFO;
    SendInput(1, new[] { i }, Marshal.SizeOf(typeof(INPUT)));
  }
  static void Mouse(uint flags, uint data, bool waitPreempt) {
    if (waitPreempt) UserPreempt.WaitIfPreempted();
    var i = new INPUT { type = INPUT_MOUSE }; i.u.mi.dwFlags = flags; i.u.mi.mouseData = data; Send(i);
  }

  public static void MoveAbs(int x, int y) {
    UserPreempt.WaitIfPreempted();
    var i = new INPUT { type = INPUT_MOUSE };
    i.u.mi.dx = (int)Math.Round((x - VX) * 65535.0 / (VW - 1)); i.u.mi.dy = (int)Math.Round((y - VY) * 65535.0 / (VH - 1));
    i.u.mi.dwFlags = 0x0001 | 0x8000 | 0x4000;
    Send(i);
  }

  // Moves cursor synthetically without waiting on UserPreempt (used for immediate preempt/resume restoration).
  public static void RestoreCursorRaw(int x, int y) {
    if (UserPreempt.IsAborted) return;
    // Use SetCursorPos so 3D games reading Raw Input (WM_INPUT) do not receive synthetic mouse-move packets.
    // Sync UserPreempt's baseline first because SetCursorPos bypasses WH_MOUSE_LL.
    UserPreempt.NotifySyntheticCursorPosition(x, y);
    if (!SetCursorPos(x, y)) {
      var i = new INPUT { type = INPUT_MOUSE };
      i.u.mi.dx = (int)Math.Round((x - VX) * 65535.0 / (VW - 1)); i.u.mi.dy = (int)Math.Round((y - VY) * 65535.0 / (VH - 1));
      i.u.mi.dwFlags = 0x0001 | 0x8000 | 0x4000;
      Send(i);
    }
  }

  // Silently returns cursor to user's previous monitor position after automation finishes (skips if user is active or aborted).
  public static void RestoreCursorSilent(int x, int y) {
    if (UserPreempt.IsAborted || UserPreempt.IsPreempted()) return;
    RestoreCursorRaw(x, y);
  }

  public static void MoveRel(int dx, int dy, int steps) {
    steps = Math.Max(1, steps);
    int sentX = 0, sentY = 0;
    for (int s = 1; s <= steps; s++) {
      UserPreempt.WaitIfPreempted();
      int tx = dx * s / steps, ty = dy * s / steps;
      var i = new INPUT { type = INPUT_MOUSE };
      i.u.mi.dx = tx - sentX; i.u.mi.dy = ty - sentY;
      i.u.mi.dwFlags = 0x0001;
      Send(i);
      sentX = tx; sentY = ty;
      if (steps > 1) Thread.Sleep(5);
    }
  }
  public static void Move(int x, int y) {
    while (true) {
      UserPreempt.WaitIfPreempted();
      POINT p; GetCursorPos(out p);
      int steps = Math.Max(1, Math.Min(15, (Math.Abs(x - p.X) + Math.Abs(y - p.Y)) / 40));
      bool interrupted = false;
      for (int s = 1; s <= steps; s++) {
        if (UserPreempt.WaitIfPreempted()) { interrupted = true; break; }
        MoveAbs(p.X + (x - p.X) * s / steps, p.Y + (y - p.Y) * s / steps);
        Thread.Sleep(5);
      }
      if (!interrupted) break;
    }
    Thread.Sleep(30);
  }
  static int _leftButtonHeld = 0;
  public static bool IsLeftButtonHeld { get { return Volatile.Read(ref _leftButtonHeld) != 0; } }
  public static void LeftDown() { Mouse(LEFTDOWN, 0, true); Volatile.Write(ref _leftButtonHeld, 1); }
  // Never block or throw on button-up releases so abort/preemption never leaves a mouse button stuck down.
  public static void LeftUp() { Volatile.Write(ref _leftButtonHeld, 0); Mouse(LEFTUP, 0, false); }
  public static void Click(int x, int y) {
    Move(x, y);
    LeftDown();
    try { Thread.Sleep(40); } finally { LeftUp(); }
  }
  public static void RightClick(int x, int y) {
    Move(x, y);
    Mouse(RIGHTDOWN, 0, true);
    try { Thread.Sleep(40); } finally { Mouse(RIGHTUP, 0, false); }
  }
  public static void Wheel(int clicks) { Mouse(WHEEL, (uint)(clicks * 120), true); }
  public static void GlideTo(int x0, int y0, int x1, int y1, int steps) {
    steps = Math.Max(1, steps);
    int curX = x0, curY = y0;
    for (int s = 1; s <= steps; s++) {
      if (UserPreempt.IsAborted) { LeftUp(); UserPreempt.ThrowIfAborted(); }
      if (UserPreempt.IsPreempted()) {
        LeftUp();
        UserPreempt.WaitIfPreempted();
        Move(curX, curY);
        LeftDown();
        Thread.Sleep(30);
      }
      int nx = x0 + (x1 - x0) * s / steps;
      int ny = y0 + (y1 - y0) * s / steps;
      MoveAbs(nx, ny);
      curX = nx; curY = ny;
      Thread.Sleep(10);
    }
  }

  public static void Key(ushort vk, bool up) {
    if (!up) UserPreempt.WaitIfPreempted();
    var i = new INPUT { type = INPUT_KEYBOARD }; i.u.ki.wVk = vk; i.u.ki.dwFlags = up ? KEYUP : 0; Send(i);
  }
  public static void TypeChar(char c) {
    UserPreempt.WaitIfPreempted();
    var d = new INPUT { type = INPUT_KEYBOARD }; d.u.ki.wScan = c; d.u.ki.dwFlags = UNICODE;
    var u = new INPUT { type = INPUT_KEYBOARD }; u.u.ki.wScan = c; u.u.ki.dwFlags = UNICODE | KEYUP;
    Send(d); Send(u);
  }

  public static bool ForceForeground(IntPtr h, bool maximize) {
    UserPreempt.WaitIfPreempted();
    return ForceForegroundRaw(h, maximize);
  }

  // Focuses a window without blocking on UserPreempt.WaitIfPreempted (used for immediate preempt restore & resume).
  public static bool ForceForegroundRaw(IntPtr h, bool maximize) {
    if (UserPreempt.IsAborted || h == IntPtr.Zero) return false;
    IntPtr fg = GetForegroundWindow();
    if (!maximize && !IsIconic(h) && fg == h) return true;
    if (IsIconic(h)) ShowWindow(h, 9);
    if (maximize) ShowWindow(h, 3);
    fg = GetForegroundWindow();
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

  [DllImport("kernel32.dll", SetLastError = true)]
  static extern bool PeekNamedPipe(IntPtr hNamedPipe, IntPtr lpBuffer, uint nBufferSize, IntPtr lpBytesRead, out uint lpTotalBytesAvail, IntPtr lpBytesLeftThisMessage);

  // Non-blocking kernel check for Windows named-pipe disconnect (ERROR_BROKEN_PIPE=109, ERROR_PIPE_NOT_CONNECTED=233, ERROR_INVALID_HANDLE=6).
  public static bool IsNamedPipeDisconnected(SafeHandle pipeHandle) {
    if (pipeHandle == null || pipeHandle.IsInvalid || pipeHandle.IsClosed) return true;
    bool added = false;
    try {
      pipeHandle.DangerousAddRef(ref added);
      uint avail;
      bool ok = PeekNamedPipe(pipeHandle.DangerousGetHandle(), IntPtr.Zero, 0, IntPtr.Zero, out avail, IntPtr.Zero);
      if (!ok) {
        int err = Marshal.GetLastWin32Error();
        if (err == 109 || err == 233 || err == 6) return true;
      }
      return false;
    } catch (ObjectDisposedException) {
      return true;
    } catch {
      return false;
    } finally {
      if (added) pipeHandle.DangerousRelease();
    }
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

  public static List<Elem> Collect(string windowFilter, bool includeText) {
    return Collect(windowFilter, includeText, Native.VX, Native.VY, Native.VX + Native.VW, Native.VY + Native.VH);
  }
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
      if (w.Right <= l || w.Left >= r2 || w.Bottom <= t || w.Top >= b) continue;
      if (!string.IsNullOrEmpty(windowFilter)) {
        if (w.Title.IndexOf(windowFilter, StringComparison.OrdinalIgnoreCase) < 0 &&
            w.Process.IndexOf(windowFilter, StringComparison.OrdinalIgnoreCase) < 0) continue;
      }
      IntPtr hwnd = new IntPtr(w.Hwnd);
      AutomationElementCollection found;
      try {
        var root = AutomationElement.FromHandle(hwnd);
        using (cache.Activate()) { found = root.FindAll(TreeScope.Descendants, cond); }
        if (found.Count == 0) { using (cache.Activate()) { found = root.FindAll(TreeScope.Descendants, looseCond); } }
      } catch (Exception ex) { LastDebug += w.Title + ": FindAll " + ex.GetType().Name + " " + ex.Message + "\n"; continue; }
      int nOcc = 0, nErr = 0, nFlag = 0; string firstErr = "";

      foreach (AutomationElement e in found) {
        try {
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
          var pt = new Native.POINT { X = cx, Y = cy };
          IntPtr top = Native.GetAncestor(Native.WindowFromPoint(pt), 2);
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

  static AutomationElement FindLiveElement(string windowFilter, string name, string controlType, int l, int t, int r2, int b, out string matchedDesc) {
    matchedDesc = "";
    if (string.IsNullOrWhiteSpace(name)) throw new ArgumentException("UIA headless action needs -Name (or -Label)");
    string q = name.Trim().ToLowerInvariant();
    string ctFilter = string.IsNullOrWhiteSpace(controlType) ? null : controlType.Trim().ToLowerInvariant();

    AutomationElement bestExact = null, bestPrefix = null, bestContains = null;
    string descExact = "", descPrefix = "", descContains = "";

    var cond = new PropertyCondition(AutomationElement.IsEnabledProperty, true);
    foreach (var w in Windows()) {
      if (w.State == "minimized") continue;
      if (w.Right <= l || w.Left >= r2 || w.Bottom <= t || w.Top >= b) continue;
      if (!string.IsNullOrEmpty(windowFilter)) {
        if (w.Title.IndexOf(windowFilter, StringComparison.OrdinalIgnoreCase) < 0 &&
            w.Process.IndexOf(windowFilter, StringComparison.OrdinalIgnoreCase) < 0) continue;
      }
      AutomationElementCollection found;
      try {
        var root = AutomationElement.FromHandle(new IntPtr(w.Hwnd));
        found = root.FindAll(TreeScope.Descendants, cond);
      } catch { continue; }

      foreach (AutomationElement e in found) {
        try {
          var ct = e.Current.ControlType;
          string typeName = ct != null ? ct.ProgrammaticName.Replace("ControlType.", "") : "";
          if (ctFilter != null && typeName.ToLowerInvariant().IndexOf(ctFilter, StringComparison.Ordinal) < 0) continue;
          string ename = Short(e.Current.Name, 120);
          if (ename.Length == 0) ename = Short(e.Current.AutomationId, 80);
          if (ename.Length == 0) continue;

          var rect = e.Current.BoundingRectangle;
          if (!rect.IsEmpty && rect.Width >= 2 && rect.Height >= 2) {
            int cx = (int)(rect.Left + rect.Width / 2), cy = (int)(rect.Top + rect.Height / 2);
            if (cx < l || cy < t || cx >= r2 || cy >= b) continue;
          }

          string low = ename.ToLowerInvariant();
          string desc = string.Format("{0} \"{1}\" in \"{2}\"", typeName, ename, w.Title);
          if (low == q && bestExact == null) { bestExact = e; descExact = desc; break; }
          if (low.StartsWith(q, StringComparison.Ordinal) && bestPrefix == null) { bestPrefix = e; descPrefix = desc; }
          if (low.IndexOf(q, StringComparison.Ordinal) >= 0 && bestContains == null) { bestContains = e; descContains = desc; }
        } catch { }
      }
      if (bestExact != null) break;
    }

    if (bestExact != null) { matchedDesc = descExact; return bestExact; }
    if (bestPrefix != null) { matchedDesc = descPrefix; return bestPrefix; }
    if (bestContains != null) { matchedDesc = descContains; return bestContains; }
    throw new InvalidOperationException(string.Format("No enabled UIA element matching '{0}'{1}",
      name, string.IsNullOrEmpty(windowFilter) ? "" : " in window '" + windowFilter + "'"));
  }

  public static string InvokePatternAction(string windowFilter, string name, string controlType, int l, int t, int r, int b) {
    UserPreempt.ThrowIfAborted();
    string desc;
    var el = FindLiveElement(windowFilter, name, controlType, l, t, r, b, out desc);
    object pat;
    if (!el.TryGetCurrentPattern(InvokePattern.Pattern, out pat))
      throw new InvalidOperationException("Element does not support InvokePattern: " + desc);
    ((InvokePattern)pat).Invoke();
    return "uia_invoked: " + desc;
  }

  public static string SetValuePatternAction(string windowFilter, string name, string controlType, string value, int l, int t, int r, int b) {
    UserPreempt.ThrowIfAborted();
    string desc;
    var el = FindLiveElement(windowFilter, name, controlType, l, t, r, b, out desc);
    object pat;
    if (!el.TryGetCurrentPattern(ValuePattern.Pattern, out pat))
      throw new InvalidOperationException("Element does not support ValuePattern: " + desc);
    var vp = (ValuePattern)pat;
    if (vp.Current.IsReadOnly) throw new InvalidOperationException("Element ValuePattern is read-only: " + desc);
    vp.SetValue(value ?? "");
    return "uia_set_value: " + desc;
  }

  public static string TogglePatternAction(string windowFilter, string name, string controlType, int l, int t, int r, int b) {
    UserPreempt.ThrowIfAborted();
    string desc;
    var el = FindLiveElement(windowFilter, name, controlType, l, t, r, b, out desc);
    object pat;
    if (!el.TryGetCurrentPattern(TogglePattern.Pattern, out pat))
      throw new InvalidOperationException("Element does not support TogglePattern: " + desc);
    var tp = (TogglePattern)pat;
    tp.Toggle();
    return string.Format("uia_toggled: {0} -> {1}", desc, tp.Current.ToggleState);
  }
}

public static class Img {
  public const int TW = 128, TH = 72;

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

  public static double Diff(byte[] a, byte[] b) {
    int n = 0;
    for (int i = 0; i < a.Length; i++) if (Math.Abs(a[i] - b[i]) > 12) n++;
    return (double)n / a.Length;
  }

  [DllImport("user32.dll")] static extern IntPtr GetDC(IntPtr h);
  [DllImport("user32.dll")] static extern int ReleaseDC(IntPtr h, IntPtr dc);
  [DllImport("gdi32.dll")] static extern uint GetPixel(IntPtr dc, int x, int y);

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
