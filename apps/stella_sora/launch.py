"""Stella Sora (ステラソラ / 星塔旅人) launcher for two LDPlayer 9 instances.

Starts the emulators, waits for Android to boot, arranges both windows inside the
primary monitor's work area, turns on LDPlayer's synchronizer (Alt+A, master = first
instance; done while still on the Android home screen), launches the game in each
instance and clicks through the startup (resource-download confirmation, title screen,
popups) until both reach the lobby. See CLAUDE.md next to this file.

Detection works on Android screencaps (`ld.exe -s <i> screencap`, read back through
the instance's shared Pictures folder) scaled to 1600x900, and taps go through
`ld.exe -s <i> input tap`, so window size / position / DPI never matter.

Must run in the interactive desktop session (ldconsole cannot see emulators from
Session 0). Usage:
    python launch.py [--instances 0,2] [--no-sync] [--timeout 1200] [--no-pause]
"""
import argparse
import ctypes
import ctypes.wintypes as wt
import json
import os
import subprocess
import sys
import time
import traceback
from pathlib import Path

import cv2
import numpy as np
from PIL import ImageGrab

HERE = Path(__file__).resolve().parent
TPL_DIR = HERE / "templates"
LOG_FILE = HERE / "launch.log"
BASE_W, BASE_H = 1600, 900          # every screencap is scaled to this before matching
SW_MINIMIZE, SW_RESTORE = 6, 9

user32 = ctypes.windll.user32
try:
    ctypes.windll.shcore.SetProcessDpiAwareness(2)   # physical pixels everywhere
except Exception:
    user32.SetProcessDPIAware()


# ---------------------------------------------------------------- logging
def log(msg):
    line = f"[{time.strftime('%H:%M:%S')}] {msg}"
    try:
        print(line, flush=True)
    except UnicodeEncodeError:
        print(line.encode(sys.stdout.encoding or "utf-8", "replace").decode(sys.stdout.encoding or "utf-8"), flush=True)
    with open(LOG_FILE, "a", encoding="utf-8") as f:
        f.write(line + "\n")


# ---------------------------------------------------------------- LDPlayer CLI
class LD:
    def __init__(self, ld_dir):
        self.dir = Path(ld_dir)
        self.console = str(self.dir / "ldconsole.exe")
        self.shell_exe = str(self.dir / "ld.exe")
        if not Path(self.console).exists():
            raise FileNotFoundError(f"ldconsole.exe not found in {self.dir}")

    def _run(self, args, timeout=30):
        r = subprocess.run(args, capture_output=True, timeout=timeout,
                           creationflags=subprocess.CREATE_NO_WINDOW)
        return r.stdout.decode("utf-8", "replace").replace("\r", "")

    def console_cmd(self, *args, timeout=30):
        return self._run([self.console, *args], timeout=timeout)

    def shell(self, index, cmd, timeout=240):
        # ld.exe can block for a minute or more while the game is loading, then recovers. Never kill it early:
        # killing a blocked ld.exe sends SIGINT to every Android process (system_server, surfaceflinger... die).
        t0 = time.time()
        out = self._run([self.shell_exe, "-s", str(index), cmd], timeout=timeout)
        if time.time() - t0 > 10:
            log(f"#{index}: ld.exe was blocked for {time.time() - t0:.0f}s: {cmd[:40]}")
        return out

    def list2(self):
        """{index: dict(top_hwnd, android_started, pid, w, h)}"""
        out = {}
        for line in self.console_cmd("list2").splitlines():
            p = line.split(",")
            if len(p) >= 10 and p[0].strip().isdigit():
                out[int(p[0])] = dict(top_hwnd=int(p[2]), android_started=p[4].strip() == "1",
                                      pid=int(p[5]), w=int(p[7]), h=int(p[8]))
        return out

    def config(self, index):
        try:
            return json.loads((self.dir / "vms" / "config" / f"leidian{index}.config").read_text("utf-8"))
        except Exception:
            return {}


# ---------------------------------------------------------------- one emulator instance
class Instance:
    def __init__(self, ld, index):
        self.ld, self.i = ld, index
        self.pkg = None
        self.w, self.h = 1600, 900
        self.hwnd = 0
        pics = ld.config(index).get("statusSettings.sharedPictures") or str(
            Path.home() / "Documents" / "XuanZhi9" / "Pictures")
        self.pics = Path(pics)
        self.cap_name = f"_stella_launch_{index}.png"
        self.state = "booting"
        self.last_state_change = time.time()
        self.lobby_hits = 0
        self.done = False
        self.last_frame = None
        self.frozen_since = time.time()
        self.entered = False    # passed the title screen (or game was already running)
        self.launched_at = 0.0

    def __repr__(self):
        return f"#{self.i}"

    def boot_completed(self):
        return self.ld.shell(self.i, "getprop sys.boot_completed").strip() == "1"

    def find_package(self):
        for line in self.ld.shell(self.i, "pm list packages").splitlines():
            name = line.replace("package:", "").strip()
            if "stellasora" in name.lower():
                return name
        return None

    def foreground_pkg(self):
        out = self.ld.shell(self.i, "dumpsys window | grep mCurrentFocus")
        return out.strip()

    def screencap(self):
        """BGR image scaled to BASE_W x BASE_H, or None."""
        dst = self.pics / self.cap_name
        try:
            dst.unlink()
        except FileNotFoundError:
            pass
        self.ld.shell(self.i, f"screencap -p /sdcard/Pictures/{self.cap_name}")
        for _ in range(20):
            if dst.exists() and dst.stat().st_size > 0:
                break
            time.sleep(0.1)
        try:
            data = np.frombuffer(dst.read_bytes(), np.uint8)
            img = cv2.imdecode(data, cv2.IMREAD_COLOR)
        except Exception:
            return None
        finally:
            try:
                dst.unlink()
            except Exception:
                pass
        if img is None:
            return None
        self.h, self.w = img.shape[:2]
        return cv2.resize(img, (BASE_W, BASE_H), interpolation=cv2.INTER_AREA)

    def tap(self, x, y):
        """Tap at BASE_W x BASE_H coordinates."""
        ax, ay = round(x * self.w / BASE_W), round(y * self.h / BASE_H)
        self.ld.shell(self.i, f"input tap {ax} {ay}")


# ---------------------------------------------------------------- template matching
_tpl_cache = {}


def tpl(name):
    if name not in _tpl_cache:
        p = TPL_DIR / name
        img = cv2.imdecode(np.frombuffer(p.read_bytes(), np.uint8), cv2.IMREAD_COLOR) if p.exists() else None
        _tpl_cache[name] = img
    return _tpl_cache[name]


def match(img, name, region=None, thresh=0.85):
    """Return (score, center_x, center_y) in img coords if score >= thresh, else None."""
    t = tpl(name)
    if t is None or img is None:
        return None
    x0, y0 = 0, 0
    if region:
        x0, y0, rw, rh = region
        img = img[y0:y0 + rh, x0:x0 + rw]
    if img.shape[0] < t.shape[0] or img.shape[1] < t.shape[1]:
        return None
    res = cv2.matchTemplate(img, t, cv2.TM_CCOEFF_NORMED)
    _, score, _, loc = cv2.minMaxLoc(res)
    if score < thresh:
        return None
    return score, x0 + loc[0] + t.shape[1] // 2, y0 + loc[1] + t.shape[0] // 2


def find_teal_button(img, below_y):
    """Largest teal (confirm-style) button below `below_y`; returns center or None."""
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    mask = cv2.inRange(hsv, (80, 120, 150), (95, 255, 255))   # cyan/teal
    mask[:below_y + 1, :] = 0
    n, _, stats, cents = cv2.connectedComponentsWithStats(mask)
    best = None
    for k in range(1, n):
        x, y, w, h, area = stats[k]
        if 120 <= w <= 500 and 40 <= h <= 140 and area > 0.6 * w * h:
            if best is None or area > best[0]:
                best = (area, int(cents[k][0]), int(cents[k][1]))
    return best[1:] if best else None


# ---------------------------------------------------------------- game state machine
BLANK_TAP = (800, 885)   # bottom-centre: blank on every post-title popup and harmless in the lobby


def classify(img, entered):
    """Return (state, tap_point_or_None). Order matters: a popup can sit on the title screen.

    Startup sequence seen (TW/JP identical layout):
      [download confirm] -> loading -> title -> announcement (teal X) -> title -> monthly-pass box
      -> item reward -> daily login calendar (navy X) -> item reward -> pack/event ads -> lobby
    """
    if match(img, "lobby.png", region=(0, 600, 400, 180), thresh=0.80):
        return "lobby", None
    x = match(img, "popup_x.png", thresh=0.85)       # game popup: teal header bar with a white X
    if x:
        btn = find_teal_button(img, x[2] + 40)      # confirm-style dialog (e.g. resource download)
        return ("dialog", btn) if btn else ("popup", (x[1], x[2]))   # else announcement -> close
    if match(img, "title.png", region=(1400, 680, 200, 220), thresh=0.80):
        return "title", (800, 700)
    x = match(img, "panel_x.png", thresh=0.85)       # white panel with a navy X (login calendar)
    if x:
        return "panel", (x[1], x[2])
    # in-game "tap anywhere / tap blank to continue" screens (rewards, monthly pass, ads)
    return ("in-game", BLANK_TAP) if entered else ("loading", None)


FROZEN_SECS = 150   # identical 'loading' frames this long -> restart the app


def step(inst):
    img = inst.screencap()
    if img is None:
        return
    state, pt = classify(img, inst.entered)
    if state == "title":
        inst.entered = True
    if state != inst.state:
        log(f"{inst}: {inst.state} -> {state}")
        inst.state, inst.last_state_change = state, time.time()
    if state == "lobby":
        inst.lobby_hits += 1
        if inst.lobby_hits >= 2:
            inst.done = True
        return
    inst.lobby_hits = 0

    # frozen-screen watchdog (seen: resource download hanging with a static frame)
    small = cv2.resize(cv2.cvtColor(img, cv2.COLOR_BGR2GRAY), (160, 90))
    if state == "loading" and inst.last_frame is not None and \
            float(np.mean(cv2.absdiff(small, inst.last_frame))) < 0.5:
        if time.time() - inst.frozen_since > FROZEN_SECS:
            log(f"{inst}: screen frozen for {FROZEN_SECS}s -> restarting {inst.pkg}")
            inst.ld.console_cmd("killapp", "--index", str(inst.i), "--packagename", inst.pkg)
            time.sleep(3)
            inst.ld.console_cmd("runapp", "--index", str(inst.i), "--packagename", inst.pkg)
            inst.frozen_since = time.time()
            inst.last_frame = None
            return
    else:
        inst.frozen_since = time.time()
    inst.last_frame = small

    if pt:
        log(f"{inst}: {state}: tap {pt}")
        inst.tap(*pt)
        time.sleep(1.5)


# ---------------------------------------------------------------- windows
class MONITORINFO(ctypes.Structure):
    _fields_ = [("cbSize", wt.DWORD), ("rcMonitor", wt.RECT), ("rcWork", wt.RECT), ("dwFlags", wt.DWORD)]


def primary_work_area():
    hmon = user32.MonitorFromPoint(wt.POINT(0, 0), 1)
    mi = MONITORINFO()
    mi.cbSize = ctypes.sizeof(MONITORINFO)
    user32.GetMonitorInfoW(hmon, ctypes.byref(mi))
    r = mi.rcWork
    return r.left, r.top, r.right, r.bottom


def window_rect(hwnd):
    r = wt.RECT()
    user32.GetWindowRect(hwnd, ctypes.byref(r))
    return r.left, r.top, r.right, r.bottom


def place_exact(hwnd, x, y, height, behind=False):
    """Top-left at (x, y) with `height`. Move first, resize second: resizing while the window crosses onto a
    monitor with another DPI makes LDPlayer rescale it again (x0.8 at 125%) shortly afterwards."""
    user32.ShowWindow(hwnd, SW_RESTORE)
    l, t, r, b = window_rect(hwnd)
    ratio = (r - l) / max(1, b - t)
    after, flags = (1, 0x0010) if behind else (0, 0x0004 | 0x0010)   # HWND_BOTTOM | SWP_NOZORDER, SWP_NOACTIVATE
    for _ in range(4):
        user32.SetWindowPos(hwnd, after, x, y, 0, 0, flags | 0x0001)   # SWP_NOSIZE
        time.sleep(0.6)
        user32.SetWindowPos(hwnd, after, x, y, round(height * ratio), height, flags)
        time.sleep(1.2)
        l, t, r, b = window_rect(hwnd)
        if abs(b - t - height) <= 3 and abs(l - x) <= 3 and abs(t - y) <= 3:
            return


def place(hwnd, height, corner, work_area=None, behind=False):
    """Resize to `height` (LDPlayer derives width from its aspect ratio), then put the
    window flush against `corner` ('tr' or 'bl') of `work_area` (default: primary work area)."""
    L, T, R, B = work_area if work_area else primary_work_area()
    user32.ShowWindow(hwnd, SW_RESTORE)
    l, t, r, b = window_rect(hwnd)
    w0 = round((r - l) * height / max(1, b - t))
    user32.MoveWindow(hwnd, l, t, w0, height, True)
    time.sleep(0.5)
    l, t, r, b = window_rect(hwnd)
    w, h = r - l, b - t
    if w > R - L:   # never spill onto another monitor
        h = round(h * (R - L) / w)
        user32.MoveWindow(hwnd, l, t, R - L, h, True)
        time.sleep(0.5)
        l, t, r, b = window_rect(hwnd)
        w, h = r - l, b - t
    x, y = (R - w, T) if corner == "tr" else (L, B - h)
    if behind:
        # HWND_BOTTOM = 1, SWP_NOACTIVATE = 0x0010
        user32.SetWindowPos(hwnd, 1, x, y, w, h, 0x0010)
    else:
        user32.MoveWindow(hwnd, x, y, w, h, True)


def focus_by_titlebar_click(hwnd):
    """Give hwnd keyboard focus with a real click on an empty spot of its title bar.
    (Pressing Alt to unlock SetForegroundWindow is NOT safe here: the game's key mapping
    turns Alt into a tap on 委託 in whatever emulator currently has focus.)"""
    l, t, r, b = window_rect(hwnd)
    old = wt.POINT()
    user32.GetCursorPos(ctypes.byref(old))
    user32.SetCursorPos(l + int((r - l) * 0.45), t + 16)   # between the tab and the right-hand buttons
    user32.mouse_event(0x2, 0, 0, 0, 0)
    user32.mouse_event(0x4, 0, 0, 0, 0)
    time.sleep(0.4)
    user32.SetCursorPos(old.x, old.y)
    return user32.GetForegroundWindow() == hwnd


def press_alt_key(hwnd, vk):
    """Focus hwnd and press Alt+<vk>. Only call while Android is on its home screen."""
    KEYUP, VK_MENU = 0x2, 0x12
    if not focus_by_titlebar_click(hwnd):
        log(f"warning: could not focus hwnd {hwnd}")
        return False
    user32.keybd_event(VK_MENU, 0, 0, 0)
    time.sleep(0.05)
    user32.keybd_event(vk, 0, 0, 0)
    time.sleep(0.05)
    user32.keybd_event(vk, 0, KEYUP, 0)
    user32.keybd_event(VK_MENU, 0, KEYUP, 0)
    return True


def sync_is_on(hwnd):
    l, t, r, b = window_rect(hwnd)
    shot = ImageGrab.grab(bbox=(l, t, r, t + 40), all_screens=True)
    img = cv2.cvtColor(np.array(shot), cv2.COLOR_RGB2BGR)
    return match(img, "sync_on_titlebar.png", thresh=0.80) is not None


# ---------------------------------------------------------------- main flow
def wait_until(pred, timeout, what, interval=1.0):
    t0 = time.time()
    while time.time() - t0 < timeout:
        if pred():
            return True
        time.sleep(interval)
    raise TimeoutError(f"timed out after {timeout}s waiting for {what}")


def default_ld_dir():
    env = os.environ.get("LDPLAYER_DIR")
    if env:
        return env
    for cand in (r"C:\LDPlayer\LDPlayer9", r"F:\LDPlayer\LDPlayer9", r"D:\LDPlayer\LDPlayer9"):
        if Path(cand, "ldconsole.exe").exists():
            return cand
    return r"C:\LDPlayer\LDPlayer9"


k32 = ctypes.WinDLL("kernel32", use_last_error=True)
k32.CreateMutexW.restype = wt.HANDLE
k32.CreateMutexW.argtypes = [wt.LPVOID, wt.BOOL, wt.LPCWSTR]
_MUTEXES = []   # held until the process exits


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ld-dir", default=default_ld_dir())
    ap.add_argument("--instances", default="0,2",
                    help="comma-separated LDPlayer indices; first = top-right window and sync master")
    ap.add_argument("--timeout", type=int, default=1200, help="seconds allowed for reaching the lobby")
    ap.add_argument("--no-sync", action="store_true", help="do not turn on the synchronizer")
    ap.add_argument("--no-arrange", action="store_true", help="leave emulator windows where they are")
    ap.add_argument("--work-area", default="", help="target work area L,T,R,B (overrides primary monitor)")
    ap.add_argument("--positions", default="", help="exact 'x,y,height;x,y,height' per instance (same order as "
                    "--instances); overrides the corner layout")
    ap.add_argument("--behind", action="store_true", help="place windows at HWND_BOTTOM without activating")
    ap.add_argument("--no-pause", action="store_true", help="on error exit immediately")
    args = ap.parse_args()

    con = ctypes.windll.kernel32.GetConsoleWindow()
    if con:
        user32.ShowWindow(con, SW_MINIMIZE)

    # one launcher per emulator instance: a second start (double click) would fight over the screencap file
    for idx in sorted({int(v) for v in args.instances.split(",") if v.strip()}):
        _MUTEXES.append(k32.CreateMutexW(None, False, f"stella_sora_launch_{idx}"))
        if ctypes.get_last_error() == 183:   # ERROR_ALREADY_EXISTS
            print(f"instance #{idx}: another launcher is already running -> exit", flush=True)
            return

    ld = LD(args.ld_dir)
    insts = [Instance(ld, int(s)) for s in args.instances.split(",") if s.strip()]
    log(f"=== start: instances {insts}")

    # 1. start emulators that are not running
    running = ld.list2()
    for inst in insts:
        info = running.get(inst.i)
        if info and info["top_hwnd"]:
            log(f"{inst}: emulator already running")
        else:
            log(f"{inst}: launching emulator")
            ld.console_cmd("launch", "--index", str(inst.i))
            time.sleep(1)

    # 2. wait for windows + Android boot
    def booted(inst):
        info = ld.list2().get(inst.i)
        if not info or not info["top_hwnd"] or not info["android_started"]:
            return False
        inst.hwnd = info["top_hwnd"]
        return inst.boot_completed()

    for inst in insts:
        wait_until(lambda: booted(inst), 240, f"{inst} Android boot", interval=2)
        log(f"{inst}: Android booted (hwnd={inst.hwnd})")

    # 3. arrange windows on target work area (default: primary monitor)
    if not args.no_arrange and args.positions:
        for inst, pos in zip(insts, args.positions.split(";")):
            x, y, h = map(int, pos.split(","))
            place_exact(inst.hwnd, x, y, h, behind=args.behind)
            log(f"{inst}: window -> {window_rect(inst.hwnd)}")
    elif not args.no_arrange:
        if args.work_area:
            L, T, R, B = map(int, args.work_area.split(","))
        else:
            L, T, R, B = primary_work_area()
        height = round((B - T) * 858 / 1380)
        for k, inst in enumerate(insts[:2]):
            place(inst.hwnd, height, "tr" if k == 0 else "bl", work_area=(L, T, R, B), behind=args.behind)
            log(f"{inst}: window -> {window_rect(inst.hwnd)}")

    for inst in insts:
        inst.pkg = wait_until_value(inst.find_package, 30, f"{inst} StellaSora package")
    game_running = {inst.i: inst.pkg in inst.foreground_pkg() for inst in insts}

    # 4. synchronizer on (master = first instance). Must happen BEFORE the game is in front:
    #    in-game key mapping binds Alt to a screen tap (委託), so Alt+A would click it.
    if not args.no_sync and len(insts) > 1:
        master = insts[0]
        if sync_is_on(master.hwnd):
            log("synchronizer already on")
        elif any(game_running.values()):
            log("synchronizer off but the game is already running -> not pressing Alt+A "
                "(it would trigger the in-game Alt key mapping); toggle it manually")
        else:
            press_alt_key(master.hwnd, ord("A"))
            time.sleep(1.5)
            log("synchronizer " + ("on" if sync_is_on(master.hwnd) else "NOT confirmed on (check title bar)"))

    # 5. launch the game
    for inst in insts:
        if not game_running[inst.i]:
            log(f"{inst}: runapp {inst.pkg}")
            ld.console_cmd("runapp", "--index", str(inst.i), "--packagename", inst.pkg)
            inst.launched_at = time.time()
        else:
            log(f"{inst}: {inst.pkg} already in foreground")
            inst.entered = True
        inst.state = "loading"

    # 6. click through startup until every instance sits in the lobby
    t0 = time.time()
    while not all(i.done for i in insts):
        if time.time() - t0 > args.timeout:
            raise TimeoutError("lobby not reached: " + ", ".join(f"{i}={i.state}" for i in insts))
        for inst in insts:
            if inst.done:
                continue
            if time.time() - inst.launched_at > 30 and inst.pkg not in inst.foreground_pkg():
                log(f"{inst}: game not in foreground (crashed?) -> runapp")
                ld.console_cmd("runapp", "--index", str(inst.i), "--packagename", inst.pkg)
                inst.launched_at = time.time()
                continue
            step(inst)
        time.sleep(1.5)
    log("all instances in lobby")
    log("=== done")


def wait_until_value(fn, timeout, what, interval=2.0):
    t0 = time.time()
    while time.time() - t0 < timeout:
        v = fn()
        if v:
            return v
        time.sleep(interval)
    raise TimeoutError(f"timed out after {timeout}s waiting for {what}")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        log("FAILED:\n" + traceback.format_exc())
        if "--no-pause" not in sys.argv:
            con = ctypes.windll.kernel32.GetConsoleWindow()
            if con:
                user32.ShowWindow(con, SW_RESTORE)
            print("\n(window closes in 120 s)", flush=True)
            time.sleep(120)
        sys.exit(1)
