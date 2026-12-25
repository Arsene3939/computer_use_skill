// Comprehensive 71-scenario test suite for CU.UserPreempt, CU.DaemonScheduler, and game-daily workflows.
// C# 5 compatible. Run on Windows via .\tests\run_unit_tests.ps1 or on Linux via mcs + mono.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;
using CU;

public class NativeSchedulerTestSuite {
  static int _passed = 0;
  static int _failed = 0;

  static void WaitUntil(Func<bool> cond, int timeoutMs, string msg) {
    long end = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() + timeoutMs;
    while (!cond()) {
      if (DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() >= end) {
        throw new Exception("WaitUntil timeout: " + msg);
      }
      Thread.Sleep(5);
    }
  }

  static void Assert(bool cond, string msg) {
    if (!cond) throw new Exception("ASSERT FAILED: " + msg);
  }

  static void RunScenario(int id, string name, Action body) {
    UserPreempt.ResetForTest();
    DaemonScheduler.ResetForTest();
    try {
      body();
      _passed++;
      Console.WriteLine(string.Format("[PASS] #{0:D2} {1}", id, name));
    } catch (Exception ex) {
      _failed++;
      Console.WriteLine(string.Format("[FAIL] #{0:D2} {1}: {2}", id, name, ex.Message));
    }
  }

  public static int RunAll() {
    _passed = 0;
    _failed = 0;

    // ===== Group 1: User Input Preemption (2s Lock & Physical vs Synthetic Filtering) =====
    RunScenario(1, "Physical mouse move (> threshold) triggers 1500ms lock immediately", delegate () {
      Assert(UserPreempt.LockDurationMs == 1500, "default lock must be 1500ms");
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 100, 100, 0x1, UserPreempt.CU_EXTRA_INFO, 1000), "seed baseline synthetically");
      bool hit = UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 110, 100, 0x0, IntPtr.Zero, 1050);
      Assert(hit, "10px physical move must trigger preempt");
      Assert(UserPreempt.RemainingLockMsAt(1050) == 1500, "lock should be 1500ms");
      Assert(UserPreempt.RemainingLockMsAt(2549) == 1, "lock should still hold at 1499ms");
      Assert(UserPreempt.RemainingLockMsAt(2550) == 0, "lock should release at 1500ms");
      Assert(UserPreempt.LastSource == "mouse", "source should be mouse");
    });

    RunScenario(2, "Physical mouse click (0px move) triggers 1500ms lock immediately", delegate () {
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 200, 200, 0x1, UserPreempt.CU_EXTRA_INFO, 1000);
      const uint WM_LBUTTONDOWN = 0x0201;
      bool hit = UserPreempt.HandleMouseEvent(WM_LBUTTONDOWN, 200, 200, 0x0, IntPtr.Zero, 1100);
      Assert(hit, "physical click at same coords must trigger preempt");
      Assert(UserPreempt.RemainingLockMsAt(1100) == 1500, "lock should be 1500ms");
    });

    RunScenario(3, "Physical keyboard press triggers 1500ms lock immediately", delegate () {
      const uint WM_KEYDOWN = 0x0100;
      bool hit = UserPreempt.HandleKeyboardEvent(WM_KEYDOWN, 0x41, 0x0, IntPtr.Zero, 2000);
      Assert(hit, "physical keydown must trigger preempt");
      Assert(UserPreempt.RemainingLockMsAt(2000) == 1500, "lock should be 1500ms");
      Assert(UserPreempt.LastSource == "keyboard", "source should be keyboard");
    });

    RunScenario(4, "External LLMHF_INJECTED mouse triggers preempt by default, ignored when IgnoreExternalInjected=true", delegate () {
      Assert(!UserPreempt.IgnoreExternalInjected, "IgnoreExternalInjected must default to false");
      bool hit = UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 500, 500, 0x00000001, IntPtr.Zero, 1000);
      Assert(hit, "external injected mouse (remote desktop / touch / PyAutoGUI) must trigger preempt by default");
      Assert(UserPreempt.PreemptCount == 1, "count must be 1");

      UserPreempt.ResetForTest();
      UserPreempt.IgnoreExternalInjected = true;
      bool hitStrict = UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 500, 500, 0x00000001, IntPtr.Zero, 1000);
      Assert(!hitStrict, "external injected mouse must be ignored when IgnoreExternalInjected=true");
      Assert(UserPreempt.PreemptCount == 0, "count must stay 0 in strict mode");
    });

    RunScenario(5, "External LLKHF_INJECTED keyboard triggers preempt by default, ignored when IgnoreExternalInjected=true", delegate () {
      bool hit = UserPreempt.HandleKeyboardEvent(0x0100, 0x57, 0x00000010, IntPtr.Zero, 1000);
      Assert(hit, "external injected keyboard must trigger preempt by default");
      Assert(UserPreempt.PreemptCount == 1, "count must be 1");

      UserPreempt.ResetForTest();
      UserPreempt.IgnoreExternalInjected = true;
      bool hitStrict = UserPreempt.HandleKeyboardEvent(0x0100, 0x57, 0x00000010, IntPtr.Zero, 1000);
      Assert(!hitStrict, "external injected keyboard must be ignored when IgnoreExternalInjected=true");
      Assert(UserPreempt.PreemptCount == 0, "count must stay 0 in strict mode");
    });

    RunScenario(6, "Synthetic CU_EXTRA_INFO tagged mouse & keyboard events are ignored", delegate () {
      Assert(!UserPreempt.HandleMouseEvent(0x0201, 10, 10, 0x0, UserPreempt.CU_EXTRA_INFO, 1000), "CU_EXTRA_INFO mouse ignored");
      Assert(!UserPreempt.HandleKeyboardEvent(0x0100, 0x41, 0x0, UserPreempt.CU_EXTRA_INFO, 1000), "CU_EXTRA_INFO key ignored");
      Assert(UserPreempt.PreemptCount == 0, "count must stay 0");
    });

    RunScenario(7, "0px WM_MOUSEMOVE and sub-threshold (1-2px) optical jitter do NOT spuriously trigger", delegate () {
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 300, 300, 0x1, UserPreempt.CU_EXTRA_INFO, 1000);
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 300, 300, 0x0, IntPtr.Zero, 1010), "0px refresh ignored");
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 301, 301, 0x0, IntPtr.Zero, 1020), "2px Manhattan jitter ignored");
      Assert(UserPreempt.PreemptCount == 0, "no spurious preempt");
      Assert(UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 304, 301, 0x0, IntPtr.Zero, 1030), "3px move triggers");
    });

    RunScenario(8, "Synthetic move updates cursor baseline so subsequent 0px OS refresh is ignored", delegate () {
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 100, 100, 0x1, UserPreempt.CU_EXTRA_INFO, 1000);
      // Automation glides to (900, 600)
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 900, 600, 0x1, UserPreempt.CU_EXTRA_INFO, 1050);
      // OS emits 0px WM_MOUSEMOVE at (900, 600) without INJECTED flag
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 900, 600, 0x0, IntPtr.Zero, 1060), "0px refresh at new pos must not falsely compute 800px delta");
      Assert(UserPreempt.PreemptCount == 0, "count must stay 0");
    });

    RunScenario(9, "Sliding 1.5s window extends lock on continuous human input", delegate () {
      UserPreempt.TriggerPreemptAt("mouse", 1000);
      Assert(UserPreempt.RemainingLockMsAt(2000) == 500, "500ms left at t=2000");
      UserPreempt.TriggerPreemptAt("keyboard", 2000);
      Assert(UserPreempt.RemainingLockMsAt(2000) == 1500, "lock extended to 1500ms at t=2000");
      Assert(UserPreempt.RemainingLockMsAt(3499) == 1, "lock still active at t=3499");
      Assert(UserPreempt.RemainingLockMsAt(3500) == 0, "lock released at t=3500");
    });

    RunScenario(10, "Mid-batch preemption pauses immediately and resumes remaining steps after lock release", delegate () {
      UserPreempt.LockDurationMs = 200;
      var stepTimes = new List<long>();
      var sw = Stopwatch.StartNew();
      // Step 1 executes
      UserPreempt.WaitIfPreempted();
      stepTimes.Add(sw.ElapsedMilliseconds);
      // User moves mouse between step 1 and step 2
      UserPreempt.TriggerPreempt("mouse");
      // Step 2 must pause for ~200ms then resume
      bool waited = UserPreempt.WaitIfPreempted();
      stepTimes.Add(sw.ElapsedMilliseconds);
      Assert(waited, "step 2 must wait on user preempt");
      Assert(stepTimes[1] - stepTimes[0] >= 170, "pause duration too short: " + (stepTimes[1] - stepTimes[0]));
      Assert(!UserPreempt.IsPreempted(), "lock released before step 3");
      Assert(!UserPreempt.WaitIfPreempted(), "step 3 runs immediately without waiting");
    });

    // ===== Group 2: Concurrency, RW Separation & FIFO Input Queue =====
    RunScenario(11, "Read-Only commands classify cleanly and do not require Input Lock", delegate () {
      string[] ro = { "screenshot -Scale 0.5", "ocr -Lang ja", "snapshot -Display 1", "find -Name OK",
        "pixel -X 1 -Y 2", "wait_for -Text Hi", "wait_change", "wait_stable", "wait_pixel -X 1 -Y 2 -Color FFFFFF",
        "windows", "screen_size", "cursor_position", "wait -Ms 50", "__ping", "__status" };
      for (int i = 0; i < ro.Length; i++) {
        Assert(DaemonScheduler.IsReadOnlyCommand(ro[i]), "must be RO: " + ro[i]);
      }
      Assert(!DaemonScheduler.BatchNeedsInputLock(ro), "all-RO batch must not need Input Lock");
    });

    RunScenario(12, "Headless UIA commands do NOT require mouse/keyboard Input Queue lock", delegate () {
      string[] headless = { "uia_invoke -Name Save", "uia_set_value -Name Search -Text hi", "uia_toggle -Name Wrap" };
      for (int i = 0; i < headless.Length; i++) {
        Assert(DaemonScheduler.IsHeadlessUiaCommand(headless[i]), "must be headless UIA: " + headless[i]);
      }
      Assert(!DaemonScheduler.BatchNeedsInputLock(headless), "headless UIA batch must not block Input Queue");
    });

    RunScenario(13, "Mixed batch (Read + Write) requires atomic Input Lock", delegate () {
      Assert(DaemonScheduler.BatchNeedsInputLock(new[] { "screenshot", "activate -Text Notepad", "type -Text hi" }), "mixed batch needs Input Lock");
      Assert(DaemonScheduler.BatchNeedsInputLock(new[] { "click_text -Text OK" }), "click_text needs Input Lock");
    });

    RunScenario(14, "Two concurrent write batches serialize strictly without interleaving", delegate () {
      var events = new List<string>();
      var evLock = new object();
      var ready = new ManualResetEventSlim(false);
      var t1 = new Thread(delegate () {
        string tok = DaemonScheduler.EnterInputSection("agent1", 3000);
        lock (evLock) events.Add("A_start");
        ready.Set();
        Thread.Sleep(120);
        lock (evLock) events.Add("A_end");
        DaemonScheduler.ExitInputSection(tok);
      });
      var t2 = new Thread(delegate () {
        ready.Wait(1000);
        string tok = DaemonScheduler.EnterInputSection("agent2", 3000);
        lock (evLock) events.Add("B_start");
        Thread.Sleep(50);
        lock (evLock) events.Add("B_end");
        DaemonScheduler.ExitInputSection(tok);
      });
      t1.Start(); t2.Start();
      t1.Join(2000); t2.Join(2000);
      Assert(events.Count == 4, "expected 4 events");
      Assert(events[0] == "A_start" && events[1] == "A_end" && events[2] == "B_start" && events[3] == "B_end",
        "interleaved execution: " + string.Join(",", events.ToArray()));
    });

    RunScenario(15, "FIFO fairness: 3 queued agents acquire Input Queue in arrival order", delegate () {
      string holder = DaemonScheduler.EnterInputSection("holder", 1000);
      var order = new List<string>();
      var oLock = new object();
      var threads = new List<Thread>();
      string[] names = { "agentA", "agentB", "agentC" };
      foreach (string nm in names) {
        string localName = nm;
        var t = new Thread(delegate () {
          string tok = DaemonScheduler.EnterInputSection(localName, 3000);
          lock (oLock) order.Add(localName);
          Thread.Sleep(30);
          DaemonScheduler.ExitInputSection(tok);
        });
        t.Start();
        threads.Add(t);
        Thread.Sleep(40); // deterministic arrival spacing
      }
      DaemonScheduler.ExitInputSection(holder);
      foreach (var t in threads) t.Join(2000);
      Assert(order.Count == 3 && order[0] == "agentA" && order[1] == "agentB" && order[2] == "agentC",
        "FIFO order violated: " + string.Join(",", order.ToArray()));
    });

    RunScenario(16, "User preemption blocks EnterInputSection until 2s lock expires", delegate () {
      UserPreempt.LockDurationMs = 200;
      UserPreempt.TriggerPreempt("keyboard");
      var sw = Stopwatch.StartNew();
      string tok = DaemonScheduler.EnterInputSection("agent1", 2000);
      sw.Stop();
      DaemonScheduler.ExitInputSection(tok);
      Assert(sw.ElapsedMilliseconds >= 160, "EnterInputSection did not wait for UserPreempt: " + sw.ElapsedMilliseconds);
    });

    RunScenario(17, "Heartbeat callback fires periodically while paused on UserPreempt or Input Queue", delegate () {
      UserPreempt.LockDurationMs = 260;
      UserPreempt.TriggerPreempt("mouse");
      int preemptBeats = 0;
      UserPreempt.WaitIfPreempted(-1, delegate () { preemptBeats++; }, 80);
      Assert(preemptBeats >= 2, "expected >=2 preempt heartbeats, got " + preemptBeats);

      string holder = DaemonScheduler.EnterInputSection("holder", 1000);
      int queueBeats = 0;
      var t = new Thread(delegate () { Thread.Sleep(240); DaemonScheduler.ExitInputSection(holder); });
      t.Start();
      string tok = DaemonScheduler.EnterInputSection("waiter", 2000, delegate (string k) { if (k == "QUEUED") queueBeats++; }, 80);
      DaemonScheduler.ExitInputSection(tok);
      t.Join(1000);
      Assert(queueBeats >= 2, "expected >=2 queue heartbeats, got " + queueBeats);
    });

    // ===== Group 3: Screen Lease, Display Fence & Multi-Agent Isolation =====
    RunScenario(18, "Display Fence validates bounds including negative multi-monitor coordinates", delegate () {
      // Secondary monitor to the left: (-1920, 0)-(0, 1080)
      Assert(DaemonScheduler.CheckFence(-1920, 0, -1920, 0, 0, 1080, "display1") == null, "top-left inclusive");
      Assert(DaemonScheduler.CheckFence(-1, 1079, -1920, 0, 0, 1080, "display1") == null, "bottom-right inside");
      Assert(DaemonScheduler.CheckFence(0, 500, -1920, 0, 0, 1080, "display1") != null, "x=0 is on primary, must reject");
      Assert(DaemonScheduler.CheckFence(-1921, 500, -1920, 0, 0, 1080, "display1") != null, "x=-1921 out of bounds");
      Assert(DaemonScheduler.CheckFence(-500, 1080, -1920, 0, 0, 1080, "display1") != null, "bottom edge exclusive");
    });

    RunScenario(19, "Display Lease allows owner and denies other agents", delegate () {
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 60);
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentA") == null, "owner allowed");
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentB") != null, "other agent denied");
      Assert(DaemonScheduler.CheckDisplayLease("display1", "") != null, "anonymous caller denied");
      Assert(DaemonScheduler.CheckDisplayLease("display0", "agentB") == null, "unleased display0 allowed");
    });

    RunScenario(20, "Display Lease conflict prevents stealing active lease, allows owner renewal", delegate () {
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 60);
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 120); // renew succeeds
      bool threw = false;
      try { DaemonScheduler.AcquireDisplayLease("display1", "agentB", 60); } catch (InvalidOperationException) { threw = true; }
      Assert(threw, "agentB must not steal agentA's active display lease");
    });

    RunScenario(21, "Display Lease bypass prevention: -Display all denied when another agent leases a display", delegate () {
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 60);
      Assert(DaemonScheduler.CheckDisplayLease("all", "agentB") != null, "agentB cannot bypass via -Display all");
      Assert(DaemonScheduler.CheckDisplayLease("all", "agentA") == null, "agentA owns the only leased display");
      DaemonScheduler.ReleaseDisplayLease("agentA", "display1");

      DaemonScheduler.AcquireDisplayLease("all", "agentA", 60);
      Assert(DaemonScheduler.CheckDisplayLease("display0", "agentB") != null, "agentB denied display0 when agentA leases all");
      bool threw = false;
      try { DaemonScheduler.AcquireDisplayLease("display0", "agentB", 60); } catch (InvalidOperationException) { threw = true; }
      Assert(threw, "agentB cannot lease display0 while agentA leases all");
    });

    RunScenario(22, "Display Lease TTL auto-expiration frees display for next agent", delegate () {
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 1);
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentB") != null, "denied while active");
      Thread.Sleep(1100);
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentB") == null, "allowed after 1s TTL expiry");
      DaemonScheduler.AcquireDisplayLease("display1", "agentB", 60);
    });

    RunScenario(23, "Display Lease release frees single display or all displays for agent", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 60);
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 60);
      DaemonScheduler.ReleaseDisplayLease("agentA", "display0");
      Assert(DaemonScheduler.CheckDisplayLease("display0", "agentB") == null, "display0 freed");
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentB") != null, "display1 still leased");
      DaemonScheduler.ReleaseDisplayLease("agentA", "");
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentB") == null, "display1 freed on release-all");
    });

    RunScenario(24, "Per-Agent & Per-Display Focus Tracking isolates windows cleanly", delegate () {
      DaemonScheduler.RecordFocus("display0", 1001, "agentA");
      DaemonScheduler.RecordFocus("display0", 1002, "agentB");
      DaemonScheduler.RecordFocus("display1", 2001, "agentC");
      Assert(DaemonScheduler.GetLastFocus("display0", "agentA") == 1001, "agentA@display0 isolated");
      Assert(DaemonScheduler.GetLastFocus("display0", "agentB") == 1002, "agentB@display0 isolated");
      Assert(DaemonScheduler.GetLastFocus("display1", "agentC") == 2001, "agentC@display1 isolated");
      Assert(DaemonScheduler.GetLastFocus("display0") == 1002, "display0 fallback returns latest");
    });

    // ===== Group 4: Explicit Transaction Input Lease (TTL), Worker Tracking & Deadlock Prevention =====
    RunScenario(25, "Explicit __lock grants exclusive input access to agentA while blocking agentB", delegate () {
      DaemonScheduler.AcquireInputLease("agentA", 5, 1000);
      string tokA = DaemonScheduler.EnterInputSection("agentA", 500);
      DaemonScheduler.ExitInputSection(tokA);
      bool timedOut = false;
      try { DaemonScheduler.EnterInputSection("agentB", 180); } catch (TimeoutException) { timedOut = true; }
      Assert(timedOut, "agentB must be blocked while agentA holds Input Lease");
      DaemonScheduler.ReleaseInputLease("agentA");
      string tokB = DaemonScheduler.EnterInputSection("agentB", 500);
      DaemonScheduler.ExitInputSection(tokB);
    });

    RunScenario(26, "Same-batch upgrade: holding EnterInputSection token can call AcquireInputLease without self-deadlock", delegate () {
      string tok = DaemonScheduler.EnterInputSection("", 1000);
      string res = DaemonScheduler.AcquireInputLease("agentA", 10, 500, tok);
      Assert(res.Contains("agent=agentA"), "upgrade should succeed: " + res);
      DaemonScheduler.ExitInputSection(tok);
      DaemonScheduler.ReleaseInputLease("agentA");
    });

    RunScenario(27, "Unauthorized __unlock by another agent is rejected", delegate () {
      DaemonScheduler.AcquireInputLease("agentA", 10, 1000);
      bool threw = false;
      try { DaemonScheduler.ReleaseInputLease("agentB"); } catch (InvalidOperationException) { threw = true; }
      Assert(threw, "agentB must not unlock agentA's input lease");
      DaemonScheduler.ReleaseInputLease("agentA");
    });

    RunScenario(28, "Input Lease TTL auto-expiration prevents deadlock + atomic ActiveWorkers tracking", delegate () {
      DaemonScheduler.AcquireInputLease("crashedAgent", 1, 1000);
      var sw = Stopwatch.StartNew();
      string tok = DaemonScheduler.EnterInputSection("agentB", 2500);
      sw.Stop();
      DaemonScheduler.ExitInputSection(tok);
      Assert(sw.ElapsedMilliseconds >= 850, "agentB should unblock right after 1s TTL expiry: " + sw.ElapsedMilliseconds);

      Assert(DaemonScheduler.IncrementActiveWorkers() == 1, "worker count 1");
      Assert(DaemonScheduler.IncrementActiveWorkers() == 2, "worker count 2");
      Assert(DaemonScheduler.DecrementActiveWorkers() == 1, "worker count 1");
      Assert(DaemonScheduler.DecrementActiveWorkers() == 0, "worker count 0");
      Assert(DaemonScheduler.DecrementActiveWorkers() == 0, "worker count floors at 0");
    });


    // ===== Group 5: Real-World Game Daily Simulations (NTE / WuWa / HSR / Stella Sora / HoYoPlay) =====
    RunScenario(29, "NTE/HSR long wait_for -Timeout 540 auto-scales client read timeout", delegate () {
      int t1 = DaemonScheduler.ComputeEffectiveTimeoutSec(new[] { "wait_for -Condition ocr -Text '開始遊戲' -Timeout 540" }, 60);
      Assert(t1 == 570, "expected 570s for 540s wait_for, got " + t1);
      int t2 = DaemonScheduler.ComputeEffectiveTimeoutSec(new[] { "click -X 10 -Y 20", "wait -Ms 3500", "wait_for -Timeout 165" }, 60);
      Assert(t2 == 199, "expected 199s (4+165+30), got " + t2);
      int t3 = DaemonScheduler.ComputeEffectiveTimeoutSec(new[] { "click -X 10 -Y 20" }, 60);
      Assert(t3 == 60, "short command keeps base 60s, got " + t3);
    });

    RunScenario(30, "Stella Sora dual-instance on secondary monitor: legacy global coords allowed unless leased", delegate () {
      string[] keys = { "display0", "display1" };
      int[] l = { 0, 1920 }, t = { 0, 0 }, r = { 1920, 3840 }, b = { 1080, 1080 };
      // Unleased display1: legacy script without -Display/-AgentId clicks LDPlayer at (2400, 500) -> allowed
      Assert(DaemonScheduler.CheckPointLease(2400, 500, "", keys, l, t, r, b) == null, "unleased display1 should allow legacy click");
      // Once agentA leases display1, un-tagged legacy click at (2400, 500) is blocked!
      DaemonScheduler.AcquireDisplayLease("display1", "agentA", 120);
      Assert(DaemonScheduler.CheckPointLease(2400, 500, "", keys, l, t, r, b) != null, "leased display1 must block legacy click");
      Assert(DaemonScheduler.CheckPointLease(2400, 500, "agentA", keys, l, t, r, b) == null, "lease owner allowed");
      // Primary monitor remains unaffected
      Assert(DaemonScheduler.CheckPointLease(500, 500, "", keys, l, t, r, b) == null, "display0 still free");
    });

    RunScenario(31, "Multi-game parallel dailies: HSR on display0 + WuWa on display1 with isolated leases & focus", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentHSR", 300);
      DaemonScheduler.AcquireDisplayLease("display1", "agentWuWa", 300);
      DaemonScheduler.RecordFocus("display0", 4001, "agentHSR");
      DaemonScheduler.RecordFocus("display1", 4002, "agentWuWa");
      // Cross-monitor writes denied
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentHSR") != null, "HSR cannot write display1");
      Assert(DaemonScheduler.CheckDisplayLease("display0", "agentWuWa") != null, "WuWa cannot write display0");
      // Own-monitor writes allowed, RO ocr/screenshot need no input lock
      Assert(DaemonScheduler.CheckDisplayLease("display0", "agentHSR") == null, "HSR owns display0");
      Assert(DaemonScheduler.CheckDisplayLease("display1", "agentWuWa") == null, "WuWa owns display1");
      Assert(!DaemonScheduler.BatchNeedsInputLock(new[] { "screenshot -NoGrid -Display 0", "ocr -Display 0" }), "HSR RO batch concurrent");
      Assert(!DaemonScheduler.BatchNeedsInputLock(new[] { "screenshot -NoGrid -Display 1", "ocr -Display 1" }), "WuWa RO batch concurrent");
      Assert(DaemonScheduler.GetLastFocus("display0", "agentHSR") == 4001, "HSR focus intact");
      Assert(DaemonScheduler.GetLastFocus("display1", "agentWuWa") == 4002, "WuWa focus intact");
    });

    RunScenario(32, "WuWa/NTE 3D combat batch pauses cleanly on user mouse preemption and resumes", delegate () {
      UserPreempt.LockDurationMs = 180;
      string tok = DaemonScheduler.EnterInputSection("agentWuWa", 1000);
      var steps = new List<string>();
      steps.Add("key_hold_w");
      // User grabs mouse mid-combat to reply on Discord
      UserPreempt.TriggerPreempt("mouse");
      var sw = Stopwatch.StartNew();
      bool paused = UserPreempt.WaitIfPreempted();
      sw.Stop();
      steps.Add("move_rel_resume");
      DaemonScheduler.ExitInputSection(tok);
      Assert(paused && sw.ElapsedMilliseconds >= 150, "combat batch must pause for preempt lock");
      Assert(steps.Count == 2 && steps[1] == "move_rel_resume", "batch resumed cleanly");
    });

    RunScenario(33, "HoYoPlay/HSR window title & HWND transition updates focus cleanly without affecting other displays", delegate () {
      DaemonScheduler.RecordFocus("display0", 3001, "agentHSR"); // "Star Rail"
      DaemonScheduler.RecordFocus("display1", 5001, "agentNTE"); // "NTE  "
      DaemonScheduler.RecordFocus("display0", 3002, "agentHSR"); // transitioned to "崩壞:星穹鐵道"
      Assert(DaemonScheduler.GetLastFocus("display0", "agentHSR") == 3002, "updated to new HSR hwnd");
      Assert(DaemonScheduler.GetLastFocus("display1", "agentNTE") == 5001, "NTE focus untouched");
    });

    RunScenario(34, "HSR slider drag / key release safety: rapid user preempt during drag never blocks release", delegate () {
      UserPreempt.LockDurationMs = 200;
      UserPreempt.TriggerPreempt("keyboard");
      // Verify IsPreempted is immediately visible for drag/key release checks
      Assert(UserPreempt.IsPreempted(), "must be preempted immediately");
      Assert(UserPreempt.RemainingLockMs() > 0, "remaining lock > 0");
      var sw = Stopwatch.StartNew();
      UserPreempt.WaitIfPreempted();
      sw.Stop();
      Assert(sw.ElapsedMilliseconds >= 160, "waited for lock release before resuming drag");
    });

    RunScenario(35, "Continuous user browsing keeps sliding preempt lock & emits keepalive heartbeats", delegate () {
      UserPreempt.LockDurationMs = 150;
      UserPreempt.TriggerPreempt("mouse");
      int beats = 0;
      var userThread = new Thread(delegate () {
        for (int i = 0; i < 3; i++) {
          Thread.Sleep(80);
          UserPreempt.TriggerPreempt(i % 2 == 0 ? "mouse" : "keyboard");
        }
      });
      var sw = Stopwatch.StartNew();
      userThread.Start();
      UserPreempt.WaitIfPreempted(-1, delegate () { beats++; }, 70);
      sw.Stop();
      userThread.Join(1000);
      Assert(sw.ElapsedMilliseconds >= 350, "sliding lock should extend across all 3 user actions: " + sw.ElapsedMilliseconds);
      Assert(beats >= 3, "keepalive heartbeats must fire during extended user activity, got " + beats);
    });

    RunScenario(36, "Burst load: 10 concurrent RO checks + 3 queued Write batches complete in FIFO order with 0 leaked workers", delegate () {
      string holder = DaemonScheduler.EnterInputSection("init", 1000);
      var writeOrder = new List<string>();
      var wLock = new object();
      var threads = new List<Thread>();
      for (int i = 0; i < 10; i++) {
        var rt = new Thread(delegate () {
          DaemonScheduler.IncrementActiveWorkers();
          Assert(!DaemonScheduler.BatchNeedsInputLock(new[] { "ocr", "screenshot" }), "RO batch");
          Thread.Sleep(20);
          DaemonScheduler.DecrementActiveWorkers();
        });
        rt.Start();
        threads.Add(rt);
      }
      string[] writers = { "w1", "w2", "w3" };
      foreach (string w in writers) {
        string lw = w;
        var wt = new Thread(delegate () {
          DaemonScheduler.IncrementActiveWorkers();
          string tok = DaemonScheduler.EnterInputSection(lw, 3000);
          lock (wLock) writeOrder.Add(lw);
          Thread.Sleep(25);
          DaemonScheduler.ExitInputSection(tok);
          DaemonScheduler.DecrementActiveWorkers();
        });
        wt.Start();
        threads.Add(wt);
        Thread.Sleep(35);
      }
      DaemonScheduler.ExitInputSection(holder);
      foreach (var t in threads) t.Join(3000);
      Assert(DaemonScheduler.ActiveWorkers == 0, "all workers must be decremented back to 0");
      Assert(writeOrder.Count == 3 && writeOrder[0] == "w1" && writeOrder[1] == "w2" && writeOrder[2] == "w3",
        "burst FIFO order violated: " + string.Join(",", writeOrder.ToArray()));
    });

    RunScenario(37, "Disabled UserPreempt or 0ms LockDuration cleanly bypasses wait and restores cleanly", delegate () {
      UserPreempt.TriggerPreempt("mouse");
      Assert(UserPreempt.IsPreempted(), "locked when enabled");
      UserPreempt.Enabled = false;
      Assert(!UserPreempt.IsPreempted(), "not locked when disabled");
      Assert(!UserPreempt.WaitIfPreempted(), "WaitIfPreempted returns false immediately when disabled");
      UserPreempt.Enabled = true;
      UserPreempt.ResetForTest();
      UserPreempt.LockDurationMs = 0;
      UserPreempt.TriggerPreempt("mouse");
      Assert(!UserPreempt.IsPreempted(), "0ms lock never blocks");
    });

    RunScenario(38, "Mouse wheel, right-click, and middle-click trigger 1500ms lock at 0px cursor delta", delegate () {
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 500, 500, 0x1, UserPreempt.CU_EXTRA_INFO, 1000);
      uint[] msgs = { 0x020A /*WM_MOUSEWHEEL*/, 0x0204 /*WM_RBUTTONDOWN*/, 0x0207 /*WM_MBUTTONDOWN*/ };
      for (int i = 0; i < msgs.Length; i++) {
        UserPreempt.ResetForTest();
        UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 500, 500, 0x1, UserPreempt.CU_EXTRA_INFO, 1000);
        Assert(UserPreempt.HandleMouseEvent(msgs[i], 500, 500, 0x0, IntPtr.Zero, 1100), "msg 0x" + msgs[i].ToString("X") + " must trigger");
        Assert(UserPreempt.RemainingLockMsAt(1100) == 1500, "1500ms lock required");
      }
    });

    RunScenario(39, "Corrupted or uninitialized sentinel coords (-999999,-999999) rejected by virtual-desktop fence", delegate () {
      Assert(DaemonScheduler.CheckFence(-999999, -999999, -1920, 0, 3840, 1080, "virtual desktop") != null, "sentinel coords must be rejected");
      Assert(DaemonScheduler.CheckFence(50000, 500, -1920, 0, 3840, 1080, "virtual desktop") != null, "huge coords must be rejected");
    });

    RunScenario(40, "Multi-round farming lease renewal maintains uninterrupted ownership", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentWuWa", 2);
      for (int round = 1; round <= 3; round++) {
        DaemonScheduler.AcquireDisplayLease("display0", "agentWuWa", 60);
        Assert(DaemonScheduler.CheckDisplayLease("display0", "agentWuWa") == null, "owner kept lease on round " + round);
        Assert(DaemonScheduler.CheckDisplayLease("display0", "intruder") != null, "intruder blocked on round " + round);
      }
    });

    // =========================================================================
    // GROUP 5: EMERGENCY ABORT HOTKEY, STATUS HUD & CROSS-MONITOR CURSOR RESTORE
    // =========================================================================

    RunScenario(41, "Default Emergency Abort Hotkey (Ctrl+Alt+Backspace) triggers IsAborted & OnAbortCallback", delegate () {
      string cbReason = null;
      UserPreempt.OnAbortCallback = delegate (string r) { cbReason = r; };
      long genBefore = UserPreempt.AbortGeneration;
      // Physical Ctrl down, Alt down (WM_SYSKEYDOWN), Backspace down (WM_SYSKEYDOWN with LLKHF_ALTDOWN)
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA2 /*VK_LCONTROL*/, 0, IntPtr.Zero, 1000);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0xA4 /*VK_LMENU*/, 0x20, IntPtr.Zero, 1010);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0x08 /*VK_BACK*/, 0x20, IntPtr.Zero, 1020);
      Assert(UserPreempt.IsAborted, "IsAborted must be true after Ctrl+Alt+Backspace");
      Assert(UserPreempt.AbortGeneration == genBefore + 1, "AbortGeneration must increment");
      Assert(cbReason != null && cbReason.IndexOf("Ctrl+Alt+Backspace") >= 0, "OnAbortCallback must receive hotkey reason");
      Assert(!string.IsNullOrEmpty(UserPreempt.AbortTimestampUtc), "AbortTimestampUtc must be populated");
    });

    RunScenario(42, "Pressing Backspace alone or Ctrl+Backspace without Alt only triggers 1.5s preempt, NOT abort", delegate () {
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0x08 /*VK_BACK*/, 0, IntPtr.Zero, 1000);
      Assert(!UserPreempt.IsAborted, "bare Backspace must not abort");
      Assert(UserPreempt.RemainingLockMsAt(1000) == 1500, "bare Backspace triggers 1.5s preempt");

      UserPreempt.ResetForTest();
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA2 /*VK_LCONTROL*/, 0, IntPtr.Zero, 1000);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0x08 /*VK_BACK*/, 0, IntPtr.Zero, 1010);
      Assert(!UserPreempt.IsAborted, "Ctrl+Backspace without Alt must not abort");
      // Release Ctrl and press Alt+Backspace -> still must not abort
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYUP, 0xA2 /*VK_LCONTROL*/, 0, IntPtr.Zero, 1020);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0xA4 /*VK_LMENU*/, 0x20, IntPtr.Zero, 1030);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0x08 /*VK_BACK*/, 0x20, IntPtr.Zero, 1040);
      Assert(!UserPreempt.IsAborted, "Alt+Backspace without Ctrl must not abort");
    });

    RunScenario(43, "Synthetic CU-originated Ctrl+Alt+Backspace (CU_EXTRA_INFO) is ignored and never aborts", delegate () {
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA2, 0x10 /*LLKHF_INJECTED*/, UserPreempt.CU_EXTRA_INFO, 1000);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0xA4, 0x30, UserPreempt.CU_EXTRA_INFO, 1010);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0x08, 0x30, UserPreempt.CU_EXTRA_INFO, 1020);
      Assert(!UserPreempt.IsAborted, "synthetic Ctrl+Alt+Backspace must not abort");
      Assert(UserPreempt.PreemptCount == 0, "synthetic keys must not preempt");
    });

    RunScenario(44, "Emergency Abort immediately wakes & cancels thread blocked in WaitIfPreempted", delegate () {
      UserPreempt.LockDurationMs = 5000;
      UserPreempt.TriggerPreempt("mouse");
      bool gotCanceled = false;
      string msg = "";
      var sw = Stopwatch.StartNew();
      var t = new Thread(delegate () {
        try { UserPreempt.WaitIfPreempted(); }
        catch (OperationCanceledException ex) { gotCanceled = true; msg = ex.Message; }
      });
      t.Start();
      Thread.Sleep(80);
      UserPreempt.TriggerAbort("hotkey:Ctrl+Alt+Backspace");
      Assert(t.Join(1500), "WaitIfPreempted must exit promptly on abort");
      sw.Stop();
      Assert(gotCanceled, "WaitIfPreempted must throw OperationCanceledException");
      Assert(msg.IndexOf("ABORTED_BY_USER") >= 0, "exception message must contain ABORTED_BY_USER");
      Assert(sw.ElapsedMilliseconds < 1000, "must wake well before 5000ms lock expiry");
    });

    RunScenario(45, "Emergency Abort immediately wakes & cancels thread queued in EnterInputSection", delegate () {
      string tok1 = DaemonScheduler.EnterInputSection("agentA", 5000);
      bool gotCanceled = false;
      var t = new Thread(delegate () {
        try { DaemonScheduler.EnterInputSection("agentB", 10000); }
        catch (OperationCanceledException) { gotCanceled = true; }
      });
      t.Start();
      Thread.Sleep(80);
      UserPreempt.TriggerAbort("hotkey:Ctrl+Alt+Backspace");
      Assert(t.Join(1500), "queued EnterInputSection must exit promptly on abort");
      Assert(gotCanceled, "queued EnterInputSection must throw OperationCanceledException");
      DaemonScheduler.ExitInputSection(tok1);
    });

    RunScenario(46, "AcquireInputLease throws OperationCanceledException when aborted while waiting", delegate () {
      DaemonScheduler.AcquireInputLease("agentA", 30, 5000);
      bool gotCanceled = false;
      var t = new Thread(delegate () {
        try { DaemonScheduler.AcquireInputLease("agentB", 30, 10000); }
        catch (OperationCanceledException) { gotCanceled = true; }
      });
      t.Start();
      Thread.Sleep(80);
      UserPreempt.TriggerAbort("hotkey:Ctrl+Alt+Backspace");
      Assert(t.Join(1500), "AcquireInputLease must wake promptly on abort");
      Assert(gotCanceled, "AcquireInputLease must throw OperationCanceledException");
      DaemonScheduler.ReleaseInputLease("agentA");
    });

    RunScenario(47, "ClearAbort restores normal WaitIfPreempted and EnterInputSection execution", delegate () {
      UserPreempt.TriggerAbort("test_abort");
      Assert(UserPreempt.IsAborted, "should be aborted");
      UserPreempt.ClearAbort();
      Assert(!UserPreempt.IsAborted, "should be cleared");
      UserPreempt.ThrowIfAborted(); // must not throw
      string tok = DaemonScheduler.EnterInputSection("agentA", 2000);
      Assert(!string.IsNullOrEmpty(tok), "EnterInputSection must succeed after ClearAbort");
      DaemonScheduler.ExitInputSection(tok);
    });

    RunScenario(48, "Custom abort hotkey (Pause, Ctrl+Alt+Pause, Ctrl+Shift+ScrollLock) & invalid spec rejection", delegate () {
      Assert(UserPreempt.SetAbortHotkey("Pause") == "Pause", "single-key Pause accepted");
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0x13 /*VK_PAUSE*/, 0, IntPtr.Zero, 1000);
      Assert(UserPreempt.IsAborted, "Pause must trigger abort");

      UserPreempt.ResetForTest();
      Assert(UserPreempt.SetAbortHotkey("Ctrl+Alt+Pause") == "Ctrl+Alt+Pause", "Ctrl+Alt+Pause accepted");
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA2 /*LCtrl*/, 0, IntPtr.Zero, 1000);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA4 /*LAlt*/, 0, IntPtr.Zero, 1010);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0x13 /*VK_PAUSE*/, 0, IntPtr.Zero, 1020);
      Assert(UserPreempt.IsAborted, "Ctrl+Alt+Pause must trigger abort");

      bool badRejected = false;
      try { UserPreempt.SetAbortHotkey("Ctrl+Shift"); } catch (ArgumentException) { badRejected = true; }
      Assert(badRejected, "modifier-only hotkey must be rejected");
    });

    RunScenario(49, "StatusHud.CurrentLabel accurately reflects Ready, Active, User Lock countdown, and Aborted states", delegate () {
      uint col;
      string lbl = StatusHud.CurrentLabel(out col);
      Assert(lbl.IndexOf("READY") >= 0 && lbl.IndexOf("Ctrl+Alt+Backspace") >= 0, "READY label expected, got: " + lbl);

      DaemonScheduler.IncrementActiveTaskWorkers();
      lbl = StatusHud.CurrentLabel(out col);
      Assert(lbl.IndexOf("ACTIVE") >= 0, "ACTIVE label expected, got: " + lbl);

      UserPreempt.TriggerPreempt("mouse");
      lbl = StatusHud.CurrentLabel(out col);
      Assert(lbl.IndexOf("USER LOCK") >= 0, "USER LOCK label expected, got: " + lbl);

      UserPreempt.TriggerAbort("hotkey:Ctrl+Alt+Backspace");
      lbl = StatusHud.CurrentLabel(out col);
      Assert(lbl.IndexOf("ABORTED") >= 0, "ABORTED label expected, got: " + lbl);
      DaemonScheduler.DecrementActiveTaskWorkers();
    });

    RunScenario(50, "Physical mouse tracking records real user cursor coords and ignores synthetic moves", delegate () {
      Assert(!UserPreempt.HasPhysicalMouse, "no physical mouse initially");
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 300, 400, 0x1 /*LLMHF_INJECTED*/, UserPreempt.CU_EXTRA_INFO, 1000);
      Assert(!UserPreempt.HasPhysicalMouse, "synthetic move must not set HasPhysicalMouse");
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, -800, 520, 0x0, IntPtr.Zero, 1100);
      Assert(UserPreempt.HasPhysicalMouse, "physical move sets HasPhysicalMouse");
      Assert(UserPreempt.LastPhysicalMouseX == -800 && UserPreempt.LastPhysicalMouseY == 520, "exact physical coords tracked");
      // Subsequent synthetic move must not overwrite physical coords
      UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 960, 540, 0x1, UserPreempt.CU_EXTRA_INFO, 1200);
      Assert(UserPreempt.LastPhysicalMouseX == -800 && UserPreempt.LastPhysicalMouseY == 520, "synthetic move must not overwrite physical coords");
    });

    RunScenario(51, "Cross-monitor IsDifferentDisplay detects different vs same monitor (incl. negative-X monitor)", delegate () {
      int[] dL = { 0, -1920 };
      int[] dT = { 0, 0 };
      int[] dR = { 1920, 0 };
      int[] dB = { 1080, 1080 };
      // Click on primary (960,540), user mouse on left secondary (-500,300) -> different display
      Assert(DaemonScheduler.IsDifferentDisplay(960, 540, -500, 300, dL, dT, dR, dB), "primary vs left secondary must be different");
      // Click on primary (960,540), user mouse also on primary (100,100) -> same display
      Assert(!DaemonScheduler.IsDifferentDisplay(960, 540, 100, 100, dL, dT, dR, dB), "both on primary must be same display");
      // Both on left secondary -> same display
      Assert(!DaemonScheduler.IsDifferentDisplay(-100, 500, -1500, 200, dL, dT, dR, dB), "both on secondary must be same display");
    });

    RunScenario(52, "ThrowIfAborted includes ABORTED_BY_USER and hotkey name when aborted, no-op otherwise", delegate () {
      UserPreempt.ThrowIfAborted(); // no-op
      UserPreempt.TriggerAbort("hotkey:Ctrl+Alt+Backspace");
      bool threw = false;
      string msg = "";
      try { UserPreempt.ThrowIfAborted(); }
      catch (OperationCanceledException ex) { threw = true; msg = ex.Message; }
      Assert(threw, "ThrowIfAborted must throw when aborted");
      Assert(msg.IndexOf("ABORTED_BY_USER") >= 0 && msg.IndexOf("Ctrl+Alt+Backspace") >= 0, "message must include ABORTED_BY_USER and hotkey");
    });

    RunScenario(53, "StatusHud.ShouldBeVisible is false when idle/control-only, true during active task or abort", delegate () {
      Assert(!StatusHud.ShouldBeVisible(), "HUD must be hidden when daemon is idle");
      // Control connection (e.g. __ping / __status) increments ActiveWorkers only -> HUD stays hidden
      DaemonScheduler.IncrementActiveWorkers();
      Assert(!StatusHud.ShouldBeVisible(), "HUD must stay hidden for control-only __ping/__status workers");
      // Real agent task increments ActiveTaskWorkers -> HUD becomes visible
      DaemonScheduler.IncrementActiveTaskWorkers();
      Assert(StatusHud.ShouldBeVisible(), "HUD must be visible while agent task is active");
      // Task completes -> HUD hides again
      DaemonScheduler.DecrementActiveTaskWorkers();
      Assert(!StatusHud.ShouldBeVisible(), "HUD must hide again once agent task finishes");
      // Emergency abort -> HUD stays visible in red until cleared
      UserPreempt.TriggerAbort("hotkey:Ctrl+Alt+Backspace");
      Assert(StatusHud.ShouldBeVisible(), "HUD must stay visible when aborted");
      UserPreempt.ClearAbort();
      Assert(!StatusHud.ShouldBeVisible(), "HUD must hide again after ClearAbort when idle");
      DaemonScheduler.DecrementActiveWorkers();
    });

    RunScenario(54, "Cross-monitor RestoreCursorEnabled and RestoreFocusEnabled default to true and toggle cleanly", delegate () {
      Assert(DaemonScheduler.RestoreCursorEnabled, "RestoreCursorEnabled should default to true");
      Assert(DaemonScheduler.RestoreFocusEnabled, "RestoreFocusEnabled should default to true");
      DaemonScheduler.RestoreCursorEnabled = false;
      DaemonScheduler.RestoreFocusEnabled = false;
      Assert(!DaemonScheduler.RestoreCursorEnabled && !DaemonScheduler.RestoreFocusEnabled, "both flags should toggle off");
    });

    RunScenario(55, "Default 1500ms UserPreempt sliding lock extends on continuous input and releases promptly", delegate () {
      Assert(UserPreempt.DefaultLockDurationMs == 1500, "default lock must be 1500ms");
      Assert(UserPreempt.LockDurationMs == 1500, "active lock must default to 1500ms");
      UserPreempt.TriggerPreemptAt("mouse", 1000);
      Assert(UserPreempt.RemainingLockMsAt(1750) == 750, "750ms left at t=1750");
      UserPreempt.TriggerPreemptAt("keyboard", 2000);
      Assert(UserPreempt.RemainingLockMsAt(2000) == 1500, "extended to 1500ms at t=2000");
      Assert(UserPreempt.RemainingLockMsAt(3500) == 0, "released cleanly at t=3500");
    });

    RunScenario(56, "StatusHud shows distinct 'USER LOCK ... | N QUEUED' label & color when user holds lock with pending batches", delegate () {
      UserPreempt.LockDurationMs = 2000;
      UserPreempt.TriggerPreempt("mouse");
      uint colNoPending;
      string lblNoPending = StatusHud.CurrentLabel(out colNoPending);
      Assert(lblNoPending.IndexOf("USER LOCK") >= 0 && lblNoPending.IndexOf("QUEUED") < 0, "no QUEUED when idle: " + lblNoPending);
      Assert(!StatusHud.ShouldBeVisible(), "HUD stays hidden when no tasks are pending");

      // Start a thread waiting on WaitIfPreempted (simulating a paused batch)
      var t1 = new Thread(delegate () {
        try { UserPreempt.WaitIfPreempted(2500); } catch (OperationCanceledException) { }
      });
      t1.Start();
      Thread.Sleep(80);
      uint colQueued;
      string lblQueued = StatusHud.CurrentLabel(out colQueued);
      Assert(StatusHud.ShouldBeVisible(), "HUD must be visible while batch is waiting on user lock");
      Assert(lblQueued.IndexOf("USER LOCK") >= 0 && lblQueued.IndexOf("1 QUEUED") >= 0, "expected '1 QUEUED', got: " + lblQueued);
      Assert(colQueued != colNoPending, "queued lock color should differ from bare lock color");

      // Add a second active task worker -> should show 2 QUEUED
      DaemonScheduler.IncrementActiveTaskWorkers();
      DaemonScheduler.IncrementActiveTaskWorkers();
      uint col2;
      string lbl2 = StatusHud.CurrentLabel(out col2);
      Assert(lbl2.IndexOf("2 QUEUED") >= 0, "expected '2 QUEUED', got: " + lbl2);

      // Clean up
      UserPreempt.TriggerAbort("cleanup");
      t1.Join(1000);
      UserPreempt.ClearAbort();
      DaemonScheduler.DecrementActiveTaskWorkers();
      DaemonScheduler.DecrementActiveTaskWorkers();
      Assert(UserPreempt.WaitingCount == 0, "WaitingCount must return to 0 after exit");
    });

    RunScenario(57, "Same-monitor multi-game handoff: WuWa holds display0 lease, NTE waits on conflict then acquires cleanly on release", delegate () {
      string r1 = DaemonScheduler.AcquireDisplayLease("display0", "ww_farm_1001", 90);
      Assert(r1.IndexOf("leased") >= 0, "WuWa acquires display0: " + r1);
      DaemonScheduler.RecordFocus("display0", 1111, "ww_farm_1001");

      // NTE tries to acquire display0 while WuWa is mid-farm -> blocked cleanly
      bool conflict = false;
      try { DaemonScheduler.AcquireDisplayLease("display0", "nte_farm_2002", 90); }
      catch (InvalidOperationException ex) { conflict = ex.Message.IndexOf("DISPLAY_LEASE_CONFLICT") >= 0; }
      Assert(conflict, "NTE must receive DISPLAY_LEASE_CONFLICT while WuWa holds display0");

      // WuWa renews mid-run and still owns display0
      DaemonScheduler.AcquireDisplayLease("display0", "ww_farm_1001", 90);
      Assert(DaemonScheduler.CheckDisplayLease("display0", "ww_farm_1001") == null, "WuWa keeps ownership");
      Assert(DaemonScheduler.CheckDisplayLease("display0", "nte_farm_2002") != null, "NTE still blocked before release");

      // WuWa finishes and releases display0 -> NTE acquires immediately and records its own focus
      DaemonScheduler.ReleaseDisplayLease("ww_farm_1001", "display0");
      string r2 = DaemonScheduler.AcquireDisplayLease("display0", "nte_farm_2002", 90);
      Assert(r2.IndexOf("leased") >= 0, "NTE acquires display0 after handoff: " + r2);
      DaemonScheduler.RecordFocus("display0", 2222, "nte_farm_2002");
      Assert(DaemonScheduler.GetLastFocus("display0", "nte_farm_2002") == 2222, "NTE focus recorded cleanly");
    });

    RunScenario(58, "Same-monitor intruder protection & crash recovery: un-leased commands blocked, TTL auto-expires on crash", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "ww_farm_1001", 1);
      // Un-leased ad-hoc command (empty agentId) on primary display must be blocked
      string err = DaemonScheduler.CheckDisplayLease("display0", "");
      Assert(err != null && err.IndexOf("DISPLAY_LEASE_DENIED") >= 0, "un-leased intruder must be blocked");
      // Meanwhile, display1 (second monitor) remains completely free for parallel execution
      Assert(DaemonScheduler.CheckDisplayLease("display1", "hsr_agent") == null, "display1 must stay unblocked");
      // Simulate WuWa crashing without calling Release -> TTL expires after 1s and NTE can acquire
      Thread.Sleep(1150);
      string r2 = DaemonScheduler.AcquireDisplayLease("display0", "nte_farm_2002", 90);
      Assert(r2.IndexOf("leased") >= 0, "NTE recovers display0 after crashed script TTL expiry");
    });

    RunScenario(59, "Acquiring User Lock mid-batch immediately triggers cursor+focus restore ONCE per preempt episode", delegate () {
      int restoreCalls = 0;
      var evt = new ManualResetEventSlim(false);
      DaemonScheduler.OnPreemptRestoreCallback = delegate () {
        Interlocked.Increment(ref restoreCalls);
        evt.Set();
      };
      DaemonScheduler.SetPreBatchUserContext(new IntPtr(1234), -500, 300, true);

      // First physical preempt fires immediate restore
      UserPreempt.TriggerPreempt("keyboard");
      Assert(evt.Wait(1000), "preempt restore must fire promptly when user acquires User Lock");
      Assert(Volatile.Read(ref restoreCalls) == 1, "must fire once on first preempt");

      // Additional mouse/key events during the same User Lock episode must NOT snap back repeatedly
      UserPreempt.TriggerPreempt("mouse");
      UserPreempt.TriggerPreempt("mouse");
      Thread.Sleep(60);
      Assert(Volatile.Read(ref restoreCalls) == 1, "must not repeatedly snap back during same lock episode");

      // After lock expires and agent resumes, agent checkpoint (window+cursor) is restored before next batch step!
      int agentResumeCalls = 0;
      DaemonScheduler.OnAgentResumeRestoreCallback = delegate () { Interlocked.Increment(ref agentResumeCalls); };
      UserPreempt.ResetForTest(); // simulate lock expired
      evt.Reset();
      DaemonScheduler.RefreshPreBatchUserContextOnResume();
      Assert(Volatile.Read(ref agentResumeCalls) == 1, "agent checkpoint must be restored when batch resumes");
      UserPreempt.TriggerPreempt("mouse");
      Assert(evt.Wait(1000), "new preempt episode after resume must trigger restore again");
      Assert(Volatile.Read(ref restoreCalls) == 2, "must fire once for second episode");

      DaemonScheduler.ClearPreBatchUserContext();
    });

    RunScenario(60, "User Lock when no agent batch is active does NOT trigger spurious restore", delegate () {
      int restoreCalls = 0;
      DaemonScheduler.OnPreemptRestoreCallback = delegate () { Interlocked.Increment(ref restoreCalls); };
      Assert(!DaemonScheduler.HasActivePreBatchContext, "no active pre-batch context");
      UserPreempt.TriggerPreempt("mouse");
      Thread.Sleep(60);
      Assert(Volatile.Read(ref restoreCalls) == 0, "must not restore when no agent batch is active");
    });

    // Scenario 61: WaitIfPreempted auto-resume runs RefreshPreBatchUserContextOnResume ONLY on owner thread
    RunScenario(61, "WaitIfPreempted auto-resume invokes resume checkpoint ONLY on batch owner thread", delegate {
      UserPreempt.ResetForTest();
      DaemonScheduler.ResetForTest();
      UserPreempt.LockDurationMs = 120;
      int restoreCalls = 0;
      int resumeCalls = 0;
      ManualResetEventSlim restoredEvt = new ManualResetEventSlim(false);
      DaemonScheduler.OnPreemptRestoreCallback = delegate { Interlocked.Increment(ref restoreCalls); restoredEvt.Set(); };
      DaemonScheduler.OnAgentResumeRestoreCallback = delegate { Interlocked.Increment(ref resumeCalls); };
      try {
        DaemonScheduler.SetPreBatchUserContext(new IntPtr(0x1234), 100, 100, true);
        Assert(DaemonScheduler.IsPreBatchOwnerThread(), "current thread should be pre-batch owner");

        UserPreempt.TriggerPreempt("keyboard");
        Assert(restoredEvt.Wait(1000), "preempt restore callback should fire promptly");
        Assert(Volatile.Read(ref restoreCalls) == 1, "preempt should trigger restore callback once");

        // A second non-owner thread waits through User Lock expiry and must NOT consume the owner's resume checkpoint.
        bool nonOwnerSawOwner = true;
        bool nonOwnerWaited = false;
        Thread other = new Thread(delegate () {
          nonOwnerSawOwner = DaemonScheduler.IsPreBatchOwnerThread();
          nonOwnerWaited = UserPreempt.WaitIfPreempted(1000);
        });
        other.Start();
        other.Join(2000);
        Assert(!nonOwnerSawOwner, "other thread must not be reported as pre-batch owner");
        Assert(nonOwnerWaited, "other thread should have waited during User Lock");
        Assert(Volatile.Read(ref resumeCalls) == 0, "non-owner thread waking from WaitIfPreempted must NOT consume owner resume checkpoint");

        // Trigger a brief second lock and let the owner thread wake from WaitIfPreempted -> must invoke resume callback.
        UserPreempt.LockDurationMs = 80;
        UserPreempt.TriggerPreempt("keyboard");
        bool ownerWaited = UserPreempt.WaitIfPreempted(1000);
        Assert(ownerWaited, "owner thread should wait during User Lock");
        Assert(Volatile.Read(ref resumeCalls) == 1, "owner thread waking from WaitIfPreempted should invoke resume checkpoint once");
      } finally {
        DaemonScheduler.OnPreemptRestoreCallback = null;
        DaemonScheduler.OnAgentResumeRestoreCallback = null;
        DaemonScheduler.ClearPreBatchUserContext();
      }
    });

    // Scenario 62: PhysicalMouseSeq increments on physical mouse events and resets cleanly
    RunScenario(62, "UserPreempt.PhysicalMouseSeq increments on physical mouse input and resets cleanly", delegate {
      UserPreempt.ResetForTest();
      DaemonScheduler.ResetForTest();
      Assert(UserPreempt.PhysicalMouseSeq == 0, "PhysicalMouseSeq should start at 0");
      long now = UserPreempt.NowMs();
      UserPreempt.HandleMouseEvent(0x0200, 200, 300, 0, IntPtr.Zero, now);
      Assert(UserPreempt.PhysicalMouseSeq == 1, "PhysicalMouseSeq should increment to 1 on physical mouse event");
      UserPreempt.HandleMouseEvent(0x0200, 250, 350, 0, IntPtr.Zero, now + 50);
      Assert(UserPreempt.PhysicalMouseSeq == 2, "PhysicalMouseSeq should increment to 2 on second physical mouse event");
      // Synthetic injected event (LLMHF_INJECTED = 0x1) must NOT increment PhysicalMouseSeq
      UserPreempt.HandleMouseEvent(0x0200, 900, 900, 0x1, UserPreempt.CU_EXTRA_INFO, now + 80);
      Assert(UserPreempt.PhysicalMouseSeq == 2, "injected mouse event must not increment PhysicalMouseSeq");
      UserPreempt.ResetForTest();
      Assert(UserPreempt.PhysicalMouseSeq == 0, "ResetForTest should reset PhysicalMouseSeq to 0");
    });

    // Scenario 63: User Lock expires during non-input step before owner calls WaitIfPreempted
    RunScenario(63, "User Lock expiring before owner enters WaitIfPreempted still resumes checkpoint and resets episode flag", delegate () {
      UserPreempt.ResetForTest();
      DaemonScheduler.ResetForTest();
      UserPreempt.LockDurationMs = 80;
      int restoreCalls = 0;
      int resumeCalls = 0;
      ManualResetEventSlim restoredEvt = new ManualResetEventSlim(false);
      DaemonScheduler.OnPreemptRestoreCallback = delegate () { Interlocked.Increment(ref restoreCalls); restoredEvt.Set(); };
      DaemonScheduler.OnAgentResumeRestoreCallback = delegate () { Interlocked.Increment(ref resumeCalls); };
      try {
        DaemonScheduler.SetPreBatchUserContext(new IntPtr(0x1234), 100, 100, true);
        UserPreempt.TriggerPreempt("keyboard");
        Assert(restoredEvt.Wait(1000), "first preempt restore should fire promptly");
        Thread.Sleep(140); // lock expires BEFORE owner calls WaitIfPreempted (simulates read-only wait/ocr step)
        Assert(!UserPreempt.IsPreempted(), "User Lock should have expired");
        Assert(Volatile.Read(ref restoreCalls) == 1, "restore should have fired once during lock");
        Assert(DaemonScheduler.HasPendingPreemptResume(), "pending preempt resume flag should be set");

        bool waited = UserPreempt.WaitIfPreempted(500);
        Assert(!waited, "owner should not need to wait since lock already expired");
        Assert(Volatile.Read(ref resumeCalls) == 1, "owner entering WaitIfPreempted must still run resume checkpoint");
        Assert(!DaemonScheduler.HasPendingPreemptResume(), "pending preempt resume flag must be cleared after resume");

        // Verify a second preempt episode in the same batch triggers restore again (not stuck at 1)
        restoredEvt.Reset();
        UserPreempt.TriggerPreempt("mouse");
        Assert(restoredEvt.Wait(1000), "second preempt episode restore should fire promptly");
        Assert(Volatile.Read(ref restoreCalls) == 2, "second preempt episode in same batch must trigger restore again");
      } finally {
        DaemonScheduler.OnPreemptRestoreCallback = null;
        DaemonScheduler.OnAgentResumeRestoreCallback = null;
        DaemonScheduler.ClearPreBatchUserContext();
      }
    });

    // Scenario 64: Delayed TryRestoreUserContextNow bails out if User Lock already expired
    RunScenario(64, "Delayed TryRestoreUserContextNow bails out when User Lock already expired or aborted", delegate () {
      UserPreempt.ResetForTest();
      DaemonScheduler.ResetForTest();
      int restoreCalls = 0;
      DaemonScheduler.OnPreemptRestoreCallback = delegate () { Interlocked.Increment(ref restoreCalls); };
      try {
        DaemonScheduler.SetPreBatchUserContext(new IntPtr(0x1234), 100, 100, true);
        Assert(!UserPreempt.IsPreempted(), "User Lock is not active");
        bool ok = DaemonScheduler.TryRestoreUserContextNow();
        Assert(!ok, "TryRestoreUserContextNow must return false when User Lock is not active");
        Assert(Volatile.Read(ref restoreCalls) == 0, "restore callback must not fire after User Lock expired");
      } finally {
        DaemonScheduler.OnPreemptRestoreCallback = null;
        DaemonScheduler.ClearPreBatchUserContext();
      }
    });

    // Scenario 65: MaxWaitMs throws TimeoutException(USER_PREEMPT_WAIT_TIMEOUT) on continuous user activity
    RunScenario(65, "UserPreempt.MaxWaitMs throws USER_PREEMPT_WAIT_TIMEOUT when user stays continuously active", delegate () {
      UserPreempt.ResetForTest();
      UserPreempt.LockDurationMs = 500;
      UserPreempt.MaxWaitMs = 120;
      UserPreempt.TriggerPreempt("keyboard");
      bool threwTimeout = false;
      try {
        UserPreempt.WaitIfPreempted();
      } catch (TimeoutException ex) {
        threwTimeout = ex.Message.IndexOf("USER_PREEMPT_WAIT_TIMEOUT") >= 0;
      }
      Assert(threwTimeout, "WaitIfPreempted must throw USER_PREEMPT_WAIT_TIMEOUT when MaxWaitMs exceeded");
    });

    // Scenario 66: Thread-local heartbeat fires even for 0-arg WaitIfPreempted() inside Native primitives
    RunScenario(66, "SetThreadWaitHooks fires heartbeats during 0-arg WaitIfPreempted() calls", delegate () {
      UserPreempt.ResetForTest();
      UserPreempt.LockDurationMs = 300;
      int beats = 0;
      UserPreempt.SetThreadWaitHooks(delegate () { Interlocked.Increment(ref beats); }, 60, null);
      try {
        UserPreempt.TriggerPreempt("mouse");
        bool waited = UserPreempt.WaitIfPreempted();
        Assert(waited, "must wait while preempted");
        Assert(Volatile.Read(ref beats) >= 2, "expected >=2 thread-local heartbeats, got " + Volatile.Read(ref beats));
      } finally {
        UserPreempt.ClearThreadWaitHooks();
      }
    });

    // Scenario 67: Client disconnect hook cancels waiting batch immediately with CLIENT_DISCONNECTED
    RunScenario(67, "SetThreadWaitHooks isCancelled aborts waiting batch immediately with CLIENT_DISCONNECTED", delegate () {
      UserPreempt.ResetForTest();
      UserPreempt.LockDurationMs = 2000;
      int disconnected = 0;
      UserPreempt.SetThreadWaitHooks(null, 0, delegate () { return Volatile.Read(ref disconnected) != 0; });
      try {
        UserPreempt.TriggerPreempt("mouse");
        Thread killer = new Thread(delegate () {
          Thread.Sleep(80);
          Interlocked.Exchange(ref disconnected, 1);
        });
        killer.Start();
        bool threwDisconnect = false;
        Stopwatch sw = Stopwatch.StartNew();
        try {
          UserPreempt.WaitIfPreempted();
        } catch (OperationCanceledException ex) {
          threwDisconnect = ex.Message.IndexOf("CLIENT_DISCONNECTED") >= 0;
        }
        sw.Stop();
        killer.Join(1000);
        Assert(threwDisconnect, "must throw OperationCanceledException with CLIENT_DISCONNECTED");
        Assert(sw.ElapsedMilliseconds < 800, "must cancel promptly on disconnect, took " + sw.ElapsedMilliseconds + "ms");
      } finally {
        UserPreempt.ClearThreadWaitHooks();
      }
    });

    // Scenario 68: EnterInputSection enforces UserPreempt.MaxWaitMs and CLIENT_DISCONNECTED
    RunScenario(68, "EnterInputSection enforces UserPreempt.MaxWaitMs and CLIENT_DISCONNECTED", delegate () {
      UserPreempt.ResetForTest();
      DaemonScheduler.ResetForTest();
      UserPreempt.LockDurationMs = 1000;
      UserPreempt.MaxWaitMs = 120;
      UserPreempt.TriggerPreempt("keyboard");
      bool threwTimeout = false;
      try {
        DaemonScheduler.EnterInputSection("agent1", 5000);
      } catch (TimeoutException ex) {
        threwTimeout = ex.Message.IndexOf("USER_PREEMPT_WAIT_TIMEOUT") >= 0;
      }
      Assert(threwTimeout, "EnterInputSection must enforce UserPreempt.MaxWaitMs");

      // Now test CLIENT_DISCONNECTED while queued behind another busy worker
      UserPreempt.ResetForTest();
      DaemonScheduler.ResetForTest();
      string holder = DaemonScheduler.EnterInputSection("holder", 1000);
      int disconnected = 0;
      bool threwDisconnect = false;
      Thread waiter = new Thread(delegate () {
        UserPreempt.SetThreadWaitHooks(null, 0, delegate () { return Volatile.Read(ref disconnected) != 0; });
        try {
          DaemonScheduler.EnterInputSection("queued_agent", 5000);
        } catch (OperationCanceledException ex) {
          threwDisconnect = ex.Message.IndexOf("CLIENT_DISCONNECTED") >= 0;
        } finally {
          UserPreempt.ClearThreadWaitHooks();
        }
      });
      waiter.Start();
      Thread.Sleep(80);
      Interlocked.Exchange(ref disconnected, 1);
      Assert(waiter.Join(1000), "queued waiter must exit promptly on CLIENT_DISCONNECTED");
      DaemonScheduler.ExitInputSection(holder);
      Assert(threwDisconnect, "EnterInputSection must throw CLIENT_DISCONNECTED when client disconnects in queue");
    });

    // Scenario 69: External injected Emergency Abort Hotkey works by default; CU_EXTRA_INFO never triggers abort
    RunScenario(69, "External injected Ctrl+Alt+Backspace triggers Emergency Abort by default; strict mode ignores it", delegate () {
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA2, 0x10 /*LLKHF_INJECTED*/, IntPtr.Zero, 1000);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0xA4, 0x30, IntPtr.Zero, 1010);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0x08, 0x30, IntPtr.Zero, 1020);
      Assert(UserPreempt.IsAborted, "external injected Ctrl+Alt+Backspace (e.g. remote desktop) must abort by default");

      UserPreempt.ResetForTest();
      UserPreempt.IgnoreExternalInjected = true;
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_KEYDOWN, 0xA2, 0x10, IntPtr.Zero, 1000);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0xA4, 0x30, IntPtr.Zero, 1010);
      UserPreempt.HandleKeyboardEvent(UserPreempt.WM_SYSKEYDOWN, 0x08, 0x30, IntPtr.Zero, 1020);
      Assert(!UserPreempt.IsAborted, "external injected abort must be ignored when IgnoreExternalInjected=true");
      Assert(UserPreempt.PreemptCount == 0, "count must stay 0 in strict mode");
    });

    // Scenario 70: Headless exec (emulator CLI) and headless UIA bypass Input Lock and UserPreempt wait
    RunScenario(70, "Headless exec and UIA commands bypass Input Lock and UserPreempt wait while GUI writes still require both", delegate () {
      string[] headlessBatch = {
        "exec -Text 'C:\\LDPlayer\\LDPlayer9\\ld.exe -s 0 input tap 500 500' -Timeout 15",
        "screenshot -NoGrid -Display primary",
        "uia_invoke -Name 'Submit'",
        "uia_set_value -Name 'Search' -Text 'hi'",
        "uia_toggle -Name 'Mute'"
      };
      for (int i = 0; i < headlessBatch.Length; i++) {
        Assert(!DaemonScheduler.CommandNeedsUserPreemptWait(headlessBatch[i]),
          "headless/RO command must not wait on UserPreempt: " + headlessBatch[i]);
      }
      Assert(DaemonScheduler.IsHeadlessCommand(headlessBatch[0]), "exec must be classified as headless");
      Assert(!DaemonScheduler.IsHeadlessUiaCommand(headlessBatch[0]), "exec is non-UIA headless");
      Assert(DaemonScheduler.IsHeadlessCommand(headlessBatch[2]), "uia_invoke must be classified as headless");
      Assert(!DaemonScheduler.BatchNeedsInputLock(headlessBatch), "pure headless/RO batch must not require Input Lock");

      // Mixed batch with GUI write still requires Input Lock and UserPreempt wait on the GUI step
      string[] mixed = { headlessBatch[0], "click -X 100 -Y 200" };
      Assert(DaemonScheduler.BatchNeedsInputLock(mixed), "mixed exec+click batch must require Input Lock");
      Assert(DaemonScheduler.CommandNeedsUserPreemptWait(mixed[1]), "click must still wait on UserPreempt");
      Assert(!DaemonScheduler.CommandNeedsUserPreemptWait(mixed[0]), "exec step itself does not wait on UserPreempt");
      Assert(!DaemonScheduler.CommandNeedsUserPreemptWait(""), "empty command must not wait on UserPreempt");
      Assert(!DaemonScheduler.CommandNeedsUserPreemptWait(null), "null command must not wait on UserPreempt");

      // Headless UIA still honors Emergency Abort immediately
      UserPreempt.TriggerAbort("test headless uia abort");
      bool uiaAborted = false;
      try { Uia.InvokePatternAction(null, "Submit", null, 0, 0, 1920, 1080); }
      catch (OperationCanceledException ex) { uiaAborted = ex.Message.IndexOf("ABORTED_BY_USER") >= 0; }
      Assert(uiaAborted, "Uia.InvokePatternAction must still throw ABORTED_BY_USER when aborted");
    });

    // Scenario 71: NotifySyntheticCursorPosition (SetCursorPos baseline sync) prevents false preempt on 0px/jitter refresh
    RunScenario(71, "NotifySyntheticCursorPosition prevents false preempt after SetCursorPos jump while preserving real moves", delegate () {
      // Seed baseline on Display 0 at (100, 100)
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 100, 100, 0x1, UserPreempt.CU_EXTRA_INFO, 1000), "seed baseline");
      // Simulate SetCursorPos teleporting cursor to Display 1 at (2500, 500) without firing WH_MOUSE_LL
      long seqBefore = UserPreempt.PhysicalMouseSeq;
      UserPreempt.NotifySyntheticCursorPosition(2500, 500);
      // Must NOT pollute physical mouse tracking state
      Assert(!UserPreempt.HasPhysicalMouse, "NotifySyntheticCursorPosition must not set HasPhysicalMouse");
      Assert(UserPreempt.PhysicalMouseSeq == seqBefore, "NotifySyntheticCursorPosition must not increment PhysicalMouseSeq");
      // 0px refresh and 2px jitter at new position must NOT trigger false preempt
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 2500, 500, 0x0, IntPtr.Zero, 1010), "0px refresh after SetCursorPos must not preempt");
      Assert(!UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 2501, 501, 0x0, IntPtr.Zero, 1020), "2px jitter after SetCursorPos must not preempt");
      Assert(UserPreempt.PreemptCount == 0, "preempt count must stay 0");
      // Real >=3px physical move from new baseline MUST trigger preempt and record physical coords
      Assert(UserPreempt.HandleMouseEvent(UserPreempt.WM_MOUSEMOVE, 2505, 501, 0x0, IntPtr.Zero, 1030), "real move from synced baseline must preempt");
      Assert(UserPreempt.PreemptCount == 1, "preempt count must be 1");
      Assert(UserPreempt.HasPhysicalMouse && UserPreempt.LastPhysicalMouseX == 2505 && UserPreempt.LastPhysicalMouseY == 501, "physical mouse must record real move");
      // Subsequent NotifySyntheticCursorPosition must NOT overwrite existing physical mouse coords
      long seqAfterReal = UserPreempt.PhysicalMouseSeq;
      UserPreempt.NotifySyntheticCursorPosition(100, 100);
      Assert(UserPreempt.LastPhysicalMouseX == 2505 && UserPreempt.LastPhysicalMouseY == 501, "NotifySyntheticCursorPosition must not overwrite LastPhysicalMouse");
      Assert(UserPreempt.PhysicalMouseSeq == seqAfterReal, "NotifySyntheticCursorPosition must not alter PhysicalMouseSeq");
    });

    // Scenario 72: Display Lease FIFO wait hands off strictly in arrival order on release
    RunScenario(72, "Display Lease FIFO wait hands off strictly in arrival order on release", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 60);
      var order = new List<string>();
      var orderLock = new object();
      var bDone = new ManualResetEventSlim(false);
      var cDone = new ManualResetEventSlim(false);
      var bReady = new ManualResetEventSlim(false);
      var cReady = new ManualResetEventSlim(false);
      string bRes = null, cRes = null;

      var tB = new Thread(delegate () {
        bReady.Set();
        bRes = DaemonScheduler.AcquireDisplayLease("display0", "agentB", 60, 5000, null, 5000);
        lock (orderLock) { order.Add("B"); }
        bDone.Set();
      });
      var tC = new Thread(delegate () {
        cReady.Set();
        cRes = DaemonScheduler.AcquireDisplayLease("display0", "agentC", 60, 5000, null, 5000);
        lock (orderLock) { order.Add("C"); }
        cDone.Set();
      });
      tB.Start();
      bReady.Wait(1000);
      WaitUntil(delegate () { return DaemonScheduler.QueuedDisplayLeaseCount == 1; }, 1000, "B queued");
      tC.Start();
      cReady.Wait(1000);
      WaitUntil(delegate () { return DaemonScheduler.QueuedDisplayLeaseCount == 2; }, 1000, "C queued");

      // Release A -> B must acquire first, C stays queued
      DaemonScheduler.ReleaseDisplayLease("agentA", "display0");
      Assert(bDone.Wait(2000), "B should acquire after A releases");
      Assert(bRes != null && bRes.StartsWith("leased display=display0 agent=agentB"), "B leased response: " + bRes);
      Assert(!cDone.Wait(150), "C must not acquire while B holds lease");

      // Release B -> C must acquire next
      DaemonScheduler.ReleaseDisplayLease("agentB", "display0");
      Assert(cDone.Wait(2000), "C should acquire after B releases");
      Assert(cRes != null && cRes.StartsWith("leased display=display0 agent=agentC"), "C leased response: " + cRes);
      Assert(DaemonScheduler.QueuedDisplayLeaseCount == 0, "queue must be empty");
      Assert(order.Count == 2 && order[0] == "B" && order[1] == "C", "FIFO order violated: " + string.Join(",", order));
    });

    // Scenario 73: Disjoint display waiters do not block each other
    RunScenario(73, "Display Lease FIFO wait does not block disjoint display requests", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 60);
      var bDone = new ManualResetEventSlim(false);
      var tB = new Thread(delegate () {
        DaemonScheduler.AcquireDisplayLease("display0", "agentB", 60, 5000, null, 5000);
        bDone.Set();
      });
      tB.Start();
      WaitUntil(delegate () { return DaemonScheduler.QueuedDisplayLeaseCount == 1; }, 1000, "B queued on display0");

      // Disjoint display1 must succeed immediately even while B waits on display0
      string rC = DaemonScheduler.AcquireDisplayLease("display1", "agentC", 60, 1000, null, 5000);
      Assert(rC.StartsWith("leased display=display1 agent=agentC"), "C should acquire display1 immediately");
      Assert(!bDone.IsSet, "B should still be waiting on display0");

      DaemonScheduler.ReleaseDisplayLease("agentA", "display0");
      Assert(bDone.Wait(2000), "B should acquire after A releases");
    });

    // Scenario 74: Display Lease wait timeout & TTL expiry wake waiter cleanly
    RunScenario(74, "Display Lease wait timeout cleans up queue and TTL expiry wakes waiter", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 60);
      bool timedOut = false;
      try {
        DaemonScheduler.AcquireDisplayLease("display0", "agentB", 60, 150, null, 5000);
      } catch (TimeoutException ex) {
        timedOut = ex.Message.Contains("DISPLAY_LEASE_TIMEOUT");
      }
      Assert(timedOut, "wait should throw DISPLAY_LEASE_TIMEOUT");
      Assert(DaemonScheduler.QueuedDisplayLeaseCount == 0, "timed-out waiter must be removed");

      // Short TTL expiry wakes waiter automatically
      DaemonScheduler.ReleaseDisplayLease("agentA", "display0");
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 1);
      string rC = DaemonScheduler.AcquireDisplayLease("display0", "agentC", 60, 3000, null, 5000);
      Assert(rC.StartsWith("leased display=display0 agent=agentC"), "C should acquire after A TTL expires");
    });

    // Scenario 75: Emergency Abort wakes waiting Display Lease immediately and cleans queue
    RunScenario(75, "Emergency Abort wakes waiting Display Lease with ABORTED_BY_USER", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 60);
      bool aborted = false;
      var done = new ManualResetEventSlim(false);
      var tB = new Thread(delegate () {
        try {
          DaemonScheduler.AcquireDisplayLease("display0", "agentB", 60, 5000, null, 5000);
        } catch (OperationCanceledException ex) {
          aborted = ex.Message.Contains("ABORTED_BY_USER");
        } finally {
          done.Set();
        }
      });
      tB.Start();
      WaitUntil(delegate () { return DaemonScheduler.QueuedDisplayLeaseCount == 1; }, 1000, "B queued");
      UserPreempt.TriggerAbort("test abort");
      DaemonScheduler.NotifyAllWaiters();
      Assert(done.Wait(2000), "B should wake promptly on abort");
      Assert(aborted, "B should receive ABORTED_BY_USER");
      Assert(DaemonScheduler.QueuedDisplayLeaseCount == 0, "aborted waiter must be removed");
      UserPreempt.ClearAbort();
    });

    // Scenario 76: Self-renewal bypasses queued waiters, fast-path cannot barge, and display=all prevents starvation
    RunScenario(76, "Self-renewal avoids deadlock, non-blocking cannot barge, and display=all FIFO is fair", delegate () {
      DaemonScheduler.AcquireDisplayLease("display0", "agentA", 60);
      var bDone = new ManualResetEventSlim(false);
      var cDone = new ManualResetEventSlim(false);
      // B queues for 'all' behind A's display0 lease
      var tB = new Thread(delegate () {
        DaemonScheduler.AcquireDisplayLease("all", "agentB", 60, 5000, null, 5000);
        bDone.Set();
      });
      tB.Start();
      WaitUntil(delegate () { return DaemonScheduler.QueuedDisplayLeaseCount == 1; }, 1000, "B queued for all");

      // A renewing display0 with WaitSec > 0 must NOT deadlock behind B
      string rRenew = DaemonScheduler.AcquireDisplayLease("display0", "agentA", 120, 5000, null, 5000);
      Assert(rRenew.StartsWith("leased display=display0 agent=agentA ttl_sec=120"), "A self-renewal with WaitSec must succeed immediately");
      // A renewing with WaitSec == 0 must also succeed
      string rRenew0 = DaemonScheduler.AcquireDisplayLease("display0", "agentA", 180);
      Assert(rRenew0.StartsWith("leased display=display0 agent=agentA ttl_sec=180"), "A non-blocking self-renewal must succeed");

      // Non-blocking caller D on display1 cannot barge ahead of queued 'all' waiter B
      bool dBlocked = false;
      try { DaemonScheduler.AcquireDisplayLease("display1", "agentD", 60); }
      catch (InvalidOperationException ex) { dBlocked = ex.Message.Contains("earlier queued waiter"); }
      Assert(dBlocked, "non-blocking D on display1 must not barge ahead of queued 'all' waiter B");

      // C queuing for display1 must wait behind B('all') so B is not starved
      var tC = new Thread(delegate () {
        DaemonScheduler.AcquireDisplayLease("display1", "agentC", 60, 5000, null, 5000);
        cDone.Set();
      });
      tC.Start();
      WaitUntil(delegate () { return DaemonScheduler.QueuedDisplayLeaseCount == 2; }, 1000, "C queued behind B");
      Assert(!cDone.Wait(150), "C on display1 must wait behind earlier 'all' waiter B");

      // Release A -> B('all') acquires first, C stays queued
      DaemonScheduler.ReleaseDisplayLease("agentA", "display0");
      Assert(bDone.Wait(2000), "B('all') should acquire after A releases");
      Assert(!cDone.Wait(150), "C must wait while B holds 'all'");

      // Release B -> C acquires display1
      DaemonScheduler.ReleaseDisplayLease("agentB", "all");
      Assert(cDone.Wait(2000), "C should acquire display1 after B releases 'all'");
      Assert(DaemonScheduler.QueuedDisplayLeaseCount == 0, "queue must be empty");
    });

    Console.WriteLine(string.Format("\nSUMMARY: {0} passed, {1} failed (total {2})", _passed, _failed, _passed + _failed));
    return _failed == 0 ? 0 : 1;
  }

  public static int Main() {
    return RunAll();
  }
}
