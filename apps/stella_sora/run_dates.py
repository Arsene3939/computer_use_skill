"""Stella Sora (ステラソラ / 星塔旅人) automated Heartlink Date runner (5/5).

Automates the daily 5 Heartlink invitations (心鏈 → 邀約) across both synced LDPlayer 9
instances (JP master top-right, TW slave bottom-left):
  1. Opens Heartlink (ココチャ / 心鏈) -> Date (デート / 邀約) tab (or resumes if already there).
  2. Invites the top 3 pinned characters (identical slots on JP & TW).
  3. Invites the remaining 2 user-specified characters (passed via --extra or read from
     local/preference.md). Because non-pinned list order differs between JP and TW and Windows
     OCR is zh-Hant-TW only:
       - Scrolls TW phone grid until zh-Hant OCR locates the Chinese name.
       - Crops the character's inner avatar portrait from TW (grid-free screenshot).
       - Scrolls JP phone grid and matches that avatar with OpenCV (works for ANY character
         without pre-saved templates or Japanese OCR).
       - Selects the character on JP (master), then on TW (slave) so both align.
  4. Handles the first-time confirmation modal's checkbox offset between JP & TW by pausing sync,
     checking both checkboxes, and resuming sync.
  5. Selects location 1, fast-forwards dialogue until BOTH servers reach the gift prompt,
     auto-detects the first GOLD gift slot on BOTH servers (HSV check, never picks purple),
     reads both servers' affinity levels, and dismisses return-gift + level-up splashes cleanly.
  6. Prints a reminder if any invited character has reached Affinity Lv >= 30.

Usage:
    <venv>\\python.exe apps\\stella_sora\\run_dates.py [--extra 埃莉諾,艾蕾] [--extra-jp エレノア,エリー] [--extra-tw 埃莉諾,艾蕾] [--no-gift] [--stay]
    <venv>\\python.exe apps\\stella_sora\\run_dates.py --offline-test   # verify CV logic on saved screenshots
"""
import argparse
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import cv2
import numpy as np

HERE = Path(__file__).resolve().parent
REPO = HERE.parent.parent
RUNNER = REPO / "run_in_session1.ps1"
PREF_FILE = REPO / "local" / "preference.md"

# Relative coordinates inside a 1126x642 LDPlayer window (same size for JP & TW)
LOBBY_HEARTLINK = (0.7869, 0.1947)
TAB_DATE        = (0.2140, 0.9112)
EXIT_HEARTLINK  = (0.9156, 0.1215)
PINNED_SLOTS    = [(0.1208, 0.3738), (0.2185, 0.3738), (0.3073, 0.3738)]
BTN_DATE        = (0.6714, 0.9003)
BTN_SYNC_PAUSE  = (0.6252, 0.0249)
MODAL_CHK_JP    = (0.4254, 0.6012)
MODAL_CHK_TW    = (0.4352, 0.6012)
MODAL_CONFIRM   = (0.5826, 0.7165)
LOC_1_SELECT    = (0.8490, 0.3972)
BTN_FAST_FWD    = (0.8934, 0.1558)
OPT_GIVE_GIFT   = (0.7336, 0.7399)
OPT_LEAVE_DATE  = (0.7336, 0.8350)
OPT_FIRST_CHOICE = (0.7336, 0.7399)
BTN_CONFIRM_GIFT = (0.8224, 0.8847)
BLANK_TAP       = (0.4494, 0.9034)
JP_TITLE        = (0.4000, 0.0250)
TW_TITLE        = (0.2000, 0.0250)

# Gift grid: 5 columns x 3 visible rows
GIFT_X0, GIFT_DX = 0.6092, 0.0675
GIFT_Y0, GIFT_DY = 0.4330, 0.1153


# ---------------------------------------------------------------- desktop bridge
class FatalDaemonAbort(Exception):
    """Daemon outdated or emergency user abort: stop immediately without taking a screenshot."""

    def __init__(self, code, status, message):
        super().__init__(message)
        self.code = code
        self.status = status


def run_cu(*batch_cmds, timeout=45):
    cmd = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(RUNNER), "-Batch", *batch_cmds]
    r = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace", timeout=timeout)
    out = r.stdout + "\n" + r.stderr
    if re.search(r"(?m)^ERROR:.*ABORTED_BY_USER", out):
        raise FatalDaemonAbort(9, "ABORTED_BY_USER", "ABORTED_BY_USER")
    m = re.search(r"(?m)^ERROR:.*DAEMON_OUTDATED.*$", out)
    if m or r.returncode == 3:
        msg = m.group(0).strip() if m else "ERROR: DAEMON_OUTDATED"
        raise FatalDaemonAbort(3, "DAEMON_OUTDATED", msg)
    return out


class Rect:
    def __init__(self, l, t, r, b):
        self.l, self.t, self.r, self.b = l, t, r, b
        self.w, self.h = r - l, b - t

    def pt(self, fx, fy):
        return round(self.l + self.w * fx), round(self.t + self.h * fy)

    def rect_str(self, fx, fy, fw, fh):
        x, y = self.pt(fx, fy)
        return f"{x},{y},{round(self.w * fw)},{round(self.h * fh)}"

    def box(self, fx, fy, fw, fh):
        x, y = self.pt(fx, fy)
        return x, y, round(self.w * fw), round(self.h * fh)


def get_emu_rects():
    out = run_cu("windows")
    jp = tw = None
    for line in out.splitlines():
        m = re.search(r"dnplayer\s+\S+\s+\((\d+),(\d+)\)-\((\d+),(\d+)\)", line)
        if not m:
            continue
        rc = Rect(*map(int, m.groups()))
        if "雷電模擬器" in line or re.match(r"^\s*\*?\s*日\s+", line):
            jp = rc
        elif re.match(r"^\s*\*?\s*台\s+", line):
            tw = rc
    if not jp or not tw:
        raise RuntimeError(f"Could not find both LDPlayer windows (JP={jp}, TW={tw})")
    return jp, tw


def click_rel(rc, fx, fy, wait_ms=500):
    x, y = rc.pt(fx, fy)
    run_cu(f"click -X {x} -Y {y}", f"wait -Ms {wait_ms}")


def drag_rel(rc, fx1, fy1, fx2, fy2, wait_ms=700):
    x1, y1 = rc.pt(fx1, fy1)
    x2, y2 = rc.pt(fx2, fy2)
    run_cu(f"drag -X {x1} -Y {y1} -X2 {x2} -Y2 {y2}", f"wait -Ms {wait_ms}")


def ocr_rel(rc, fx, fy, fw, fh, scale=1, lang="", engine=""):
    rstr = rc.rect_str(fx, fy, fw, fh)
    lang_arg = f" -Lang {lang}" if lang else ""
    eng_arg = f" -OcrEngine {engine}" if engine and engine != "auto" else ""
    out = run_cu(f"ocr -Rect '{rstr}' -Scale {scale}{lang_arg}{eng_arg}")
    lines = []
    for m in re.finditer(r'"([^"]+)"\s*@\s*\((\d+),(\d+)\)', out):
        txt = re.sub(r"\s+", "", m.group(1))
        lines.append((txt, int(m.group(2)), int(m.group(3))))
    return lines


def has_ja_ocr():
    out = run_cu("ocr -Lang ja -Rect '0,0,20,20'")
    return "not installed" not in out.lower() and "ERROR:" not in out


def grab_screen(tmp_path):
    run_cu(f"screenshot -NoGrid -Out '{tmp_path}'")
    img = cv2.imread(str(tmp_path))
    if img is None:
        raise RuntimeError(f"Failed to read screenshot {tmp_path}")
    return img


# ---------------------------------------------------------------- CV helpers (pure functions, unit-testable)
def is_button_teal(img, rc, fx, fy):
    """True if button at (fx, fy) is active teal (not greyed-out 'already dated')."""
    x, y = rc.pt(fx, fy)
    patch = img[max(0, y - 8):y + 8, max(0, x - 20):x + 20]
    hsv = cv2.cvtColor(patch, cv2.COLOR_BGR2HSV)
    # Active button is bright cyan/teal: H in [75, 100], S > 100
    teal_frac = float(np.mean((hsv[:, :, 0] >= 75) & (hsv[:, :, 0] <= 100) & (hsv[:, :, 1] > 100)))
    return teal_frac > 0.35


def find_common_gold_gift(img, jp, tw):
    """Find the first (row, col) in the 5x3 gift grid that is GOLD on BOTH JP and TW.

    Returns (fx, fy) relative to an emulator window, or fallback (Row 1, Col 0).
    """
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    half = max(14, round(jp.w * 0.019))
    for r in range(3):
        for c in range(5):
            fx = GIFT_X0 + c * GIFT_DX
            fy = GIFT_Y0 + r * GIFT_DY
            ok = True
            for rc in (jp, tw):
                px, py = rc.pt(fx, fy)
                patch = hsv[py - half:py + half, px - half:px + half]
                if patch.size == 0:
                    ok = False
                    break
                gold = float(np.mean((patch[:, :, 0] >= 15) & (patch[:, :, 0] <= 35) &
                                     (patch[:, :, 1] > 120) & (patch[:, :, 2] > 150)))
                purp = float(np.mean((patch[:, :, 0] >= 115) & (patch[:, :, 0] <= 155) &
                                     (patch[:, :, 1] > 60)))
                if not (gold > 0.15 and purp < 0.10):
                    ok = False
                    break
            if ok:
                return fx, fy, (r, c)
    return GIFT_X0, GIFT_Y0 + GIFT_DY, (1, 0)


def crop_inner_avatar(img, rc, name_cx, name_cy):
    """Crop inner circular avatar right above a character's name text on TW.

    Excludes card border/selection highlight and top-right pin icon so template matching
    works reliably across TW -> JP regardless of selection state.
    """
    hw = round(rc.w * 0.020)       # ~22 px on 1126w
    y_top = name_cy - round(rc.h * 0.097)   # ~62 px above name center
    y_bot = name_cy - round(rc.h * 0.034)   # ~22 px above name center
    if y_top < rc.t or name_cx - hw < rc.l or name_cx + hw > rc.r:
        return None
    tpl = img[y_top:y_bot, name_cx - hw:name_cx + hw]
    return tpl if tpl.size > 0 else None


def match_avatar_in_grid(img, jp, tpl):
    """Search JP's phone character grid for `tpl`; returns (score, global_x, global_y)."""
    gx, gy, gw, gh = jp.box(0.055, 0.20, 0.305, 0.68)
    roi = img[gy:gy + gh, gx:gx + gw]
    if roi.shape[0] < tpl.shape[0] or roi.shape[1] < tpl.shape[1]:
        return 0.0, 0, 0
    res = cv2.matchTemplate(roi, tpl, cv2.TM_CCOEFF_NORMED)
    _, score, _, loc = cv2.minMaxLoc(res)
    mx = gx + loc[0] + tpl.shape[1] // 2
    my = gy + loc[1] + tpl.shape[0] // 2
    return float(score), mx, my


# ---------------------------------------------------------------- preference parser
def parse_extra_from_preference():
    """Read the 2 non-pinned character names from local/preference.md.

    Supports both:
      - Shared line with JP in parens: 其餘 2 名指定：**埃莉諾（エレノア）**、**艾蕾（エリー）**
      - Separate server lines:         日服指定：... / 台服指定：...
    Returns (tw_names, jp_names), each up to 2 items.
    """
    if not PREF_FILE.exists():
        return [], []
    txt = PREF_FILE.read_text("utf-8", errors="replace")

    def split_names(raw):
        raw = raw.replace("*", "")
        tw_list, jp_list = [], []
        for part in re.split(r"[、,，/]", raw):
            part = part.strip(" 。.;；")
            if not part:
                continue
            pm = re.search(r"[（(]([^）)]+)[）)]", part)
            tw_n = re.sub(r"[（(][^）)]*[）)].*", "", part).strip(" 。.;；")
            jp_n = pm.group(1).strip() if pm else ""
            if tw_n:
                tw_list.append(tw_n)
            if jp_n:
                jp_list.append(jp_n)
        return tw_list[:2], jp_list[:2]

    m_jp = re.search(r"日服(?:指定)?[：:]\s*([^\r\n]+)", txt)
    m_tw = re.search(r"台服(?:指定)?[：:]\s*([^\r\n]+)", txt)
    if m_jp or m_tw:
        jp_names = split_names(m_jp.group(1))[0] if m_jp else []
        tw_names = split_names(m_tw.group(1))[0] if m_tw else []
        return tw_names, jp_names

    # Indented server lines right below the heading:
    #   其餘 2 名指定：
    #     台服：希婭、艾蕾
    #     日服：ウィロー、エリー
    m_block = re.search(r"其餘\s*2\s*名指定[：:][ \t]*\r?\n((?:[ \t]*(?:台服|日服)[：:][^\r\n]*\r?\n?){1,2})", txt)
    if m_block:
        block = m_block.group(1)
        m_tw = re.search(r"台服[：:]\s*([^\r\n]+)", block)
        m_jp = re.search(r"日服[：:]\s*([^\r\n]+)", block)
        tw_names = split_names(m_tw.group(1))[0] if m_tw else []
        jp_names = split_names(m_jp.group(1))[0] if m_jp else []
        return tw_names, jp_names

    m = re.search(r"其餘\s*2\s*名指定[：:][ \t]*([^\r\n]+)", txt)
    if not m:
        return [], []
    return split_names(m.group(1))


# ---------------------------------------------------------------- game flow helpers
class DateAbort(Exception):
    """Screen is not where the script expects it: stop instead of clicking blind."""


def read_date_count_retry(rc, tries=3):
    for _ in range(tries):
        n = read_date_count(rc)
        if n >= 0:
            return n
        time.sleep(0.6)
    return -1


def read_date_count(rc):
    for txt, _, _ in ocr_rel(rc, 0.72, 0.87, 0.22, 0.10, scale=1):
        m = re.search(r"(\d)/5", txt)
        if m:
            return int(m.group(1))
    return -1


def read_gift_screen_levels(jp, tw):
    """Read bold affinity level numbers on the Gift selection screen for both servers."""
    def parse_lv(lines):
        # Prefer explicit level prefix ('等級 26' / 'L27' / 'Lv.27') over stray digits like '增加2倍'
        for txt, _, _ in lines:
            m = re.search(r"(?:等級|Lv\.?|L)\s*(\d{1,2})", txt, re.IGNORECASE)
            if m:
                v = int(m.group(1))
                if 1 <= v <= 60:
                    return v
        for txt, _, _ in lines:
            m = re.search(r"(\d{1,2})", txt)
            if m:
                v = int(m.group(1))
                if 1 <= v <= 60:
                    return v
        return None

    # Tightened fy=0.258..0.308 excludes '增加2倍' line above; native scale=1 is cleanest for OneOCR/RapidOCR
    tw_lv = parse_lv(ocr_rel(tw, 0.635, 0.258, 0.080, 0.050, scale=1))
    jp_lv = parse_lv(ocr_rel(jp, 0.670, 0.258, 0.075, 0.050, scale=1, lang="ja"))
    return jp_lv, tw_lv


def ensure_on_date_tab(jp, tw):
    """Open Heartlink -> Date tab if currently on Lobby."""
    tw_hdr = "".join(t for t, _, _ in ocr_rel(tw, 0.03, 0.14, 0.20, 0.16, scale=1))
    if "邀約" in tw_hdr:
        return
    if "通訊" not in tw_hdr:
        print("[nav] Opening Heartlink (ココチャ / 心鏈) from Lobby...")
        click_rel(jp, *LOBBY_HEARTLINK, wait_ms=2200)
    print("[nav] Switching to Date (デート / 邀約) tab...")
    click_rel(jp, *TAB_DATE, wait_ms=1200)


def scroll_phone_to_top(rc):
    """Scroll back to the very top of the phone character grid and let inertia settle."""
    for _ in range(5):
        drag_rel(rc, 0.2185, 0.28, 0.2185, 0.80, wait_ms=250)
    run_cu("wait -Ms 550")


def scroll_phone_step(rc, fy1=0.72, fy2=0.46, steps=35, hold_ms=300, wait_ms=400):
    """Slow short drag with endpoint hold to eliminate kinetic fling / overshoot (~1.25 rows/step)."""
    x1, y1 = rc.pt(0.2185, fy1)
    x2, y2 = rc.pt(0.2185, fy2)
    run_cu(
        f"path -Points '{x1},{y1};{x2},{y2}' -Steps {steps} -HoldAt 1 -HoldAction 'wait:{hold_ms}'",
        f"wait -Ms {wait_ms}",
    )


# Small-kana -> full-size katakana + dash normalization (handles occasional ユ/ュ swaps in RapidOCR)
_JA_NORM_TABLE = str.maketrans({
    "ァ": "ア", "ィ": "イ", "ゥ": "ウ", "ェ": "エ", "ォ": "オ",
    "ャ": "ヤ", "ュ": "ユ", "ョ": "ヨ", "ッ": "ツ",
    "一": "ー", "（": "(", "）": ")",
})


def norm_name(s, lang=""):
    s = re.sub(r"\s+", "", s)
    if lang.startswith("ja"):
        s = s.translate(_JA_NORM_TABLE)
    return s


def _attach_jp_variant_tags(lines, rc):
    """Merge a JP variant sub-tag like '(原点)' / '(聖夜)' / '(水着)' directly below a name in the same column."""
    tag_max_dy = round(rc.h * 0.045)  # ~29px on 642h
    col_tol = round(rc.w * 0.03)      # ~34px on 1126w
    tags = [(t, x, y) for t, x, y in lines if re.match(r"^[（(][^）)]+[）)]$", t)]
    merged = []
    for txt, cx, cy in lines:
        if re.match(r"^[（(][^）)]+[）)]$", txt):
            continue
        tag = ""
        for tt, tx, ty in tags:
            if abs(tx - cx) <= col_tol and 4 <= (ty - cy) <= tag_max_dy:
                tag = tt
                break
        merged.append((txt + tag, txt, tag, cx, cy))
    return merged


def find_by_ocr_on_emu(rc, name, lang="", max_scrolls=14, engine="", scales=(1,), use_norm=True):
    """Scroll `rc`'s phone grid until OCR finds `name`; returns (click_x, click_y, name_cx, name_cy) or None."""
    target = norm_name(name, lang) if use_norm else re.sub(r"\s+", "", name)
    want_tag = "(" in target or "（" in target
    y_min = rc.t + round(rc.h * 0.30)
    y_max = rc.t + round(rc.h * 0.855)
    y_pinned_end = rc.t + round(rc.h * 0.45)
    scroll_phone_to_top(rc)
    prev_sig = None
    for step in range(max_scrolls):
        page_sig = []
        for sc in scales:
            lines = ocr_rel(rc, 0.055, 0.22, 0.31, 0.66, scale=sc, lang=lang, engine=engine)
            if sc == scales[0]:
                page_sig = [t for t, _, y in lines if y_min <= y <= y_max]
            entries = (
                _attach_jp_variant_tags(lines, rc)
                if lang.startswith("ja")
                else [(t, t, "", x, y) for t, x, y in lines]
            )
            # Exact line match prevents '塵沙' matching '破曉塵沙' or '菈露' matching '聖夜菈露'.
            # For JP: if target includes '(...)', match base+tag; otherwise match base name
            # (skipping pinned row-1 tagged alts like 'セイナ(原点)' while still matching 'ウィロー(水着)').
            for full_txt, raw_txt, tag, cx, cy in entries:
                if not (y_min <= cy <= y_max):
                    continue
                if want_tag:
                    cand = norm_name(full_txt, lang) if use_norm else re.sub(r"\s+", "", full_txt)
                    matched = (cand == target)
                else:
                    if tag and step == 0 and cy < y_pinned_end:
                        continue
                    cand = norm_name(raw_txt, lang) if use_norm else re.sub(r"\s+", "", raw_txt)
                    matched = (cand == target)
                if matched:
                    print(f"  OCR({engine or 'auto'}/{lang or 'zh'}, s={sc}) found '{name}' (raw='{full_txt}') at ({cx},{cy}) on scroll {step}")
                    return (cx, cy - round(rc.h * 0.05), cx, cy)
        sig = tuple(page_sig)
        if prev_sig is not None and sig == prev_sig:
            break
        prev_sig = sig
        scroll_phone_step(rc)
    return None


def find_and_select_extra(tw_name, jp_name, jp, tw, tmp_img, use_ja_ocr=False, max_scrolls=14):
    """Select `jp_name` on JP and `tw_name` on TW (can be different characters when ja OCR is installed!)."""
    # Mode A: Japanese OCR available + JP name given -> independent OCR lookup on JP & TW
    if use_ja_ocr and jp_name:
        print(f"[find] Independent OCR mode: JP='{jp_name}' (ja), TW='{tw_name}' (zh)")
        # 1. Pause sync -> locate & click JP character
        click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)
        try:
            jp_hit = find_by_ocr_on_emu(jp, jp_name, lang="ja", max_scrolls=max_scrolls)
            if not jp_hit:
                print(f"  [WARN] Could not find '{jp_name}' on JP via ja OCR!")
                return False
            run_cu(f"click -X {jp_hit[0]} -Y {jp_hit[1]}", "wait -Ms 400")
        finally:
            click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)

        # 2. Locate & click TW character directly (slave window -> never syncs back to JP)
        tw_hit = find_by_ocr_on_emu(tw, tw_name, lang="", max_scrolls=max_scrolls)
        if not tw_hit:
            print(f"  [WARN] Could not find '{tw_name}' on TW via zh OCR!")
            return False
        run_cu(f"click -X {tw_hit[0]} -Y {tw_hit[1]}", "wait -Ms 400")
        click_rel(jp, *JP_TITLE, wait_ms=300)
        return True

    # Mode B (fallback when ja OCR not installed): find TW name via zh OCR, crop avatar, OpenCV-match on JP
    print(f"[find] Cross-server portrait mode: '{tw_name}'")
    scroll_phone_to_top(jp)  # synced scroll brings both TW and JP to top
    time.sleep(0.4)

    target_tw = norm_name(tw_name, "")
    y_min = tw.t + round(tw.h * 0.28)
    y_max = tw.t + round(tw.h * 0.855)
    tw_pt = None
    avatar_tpl = None
    prev_sig = None
    for step in range(max_scrolls):
        lines = ocr_rel(tw, 0.055, 0.22, 0.31, 0.66, scale=1)
        page_sig = [t for t, _, y in lines if y_min <= y <= y_max]
        for txt, cx, cy in lines:
            if not (y_min <= cy <= y_max):
                continue
            if norm_name(txt, "") == target_tw:
                img = grab_screen(tmp_img)
                if cy - round(tw.h * 0.10) >= tw.t + round(tw.h * 0.20):
                    avatar_tpl = crop_inner_avatar(img, tw, cx, cy)
                    tw_pt = (cx, cy - round(tw.h * 0.05))
                    print(f"  TW found '{tw_name}' (raw='{txt}') at ({cx},{cy}) on scroll {step}")
                    break
        if tw_pt and avatar_tpl is not None:
            break
        sig = tuple(page_sig)
        if prev_sig is not None and sig == prev_sig:
            break
        prev_sig = sig
        scroll_phone_step(jp)

    if not tw_pt or avatar_tpl is None:
        print(f"  [WARN] Could not find '{tw_name}' on TW!")
        return False

    def search_jp_now():
        img = grab_screen(tmp_img)
        return match_avatar_in_grid(img, jp, avatar_tpl)

    score, jx, jy = search_jp_now()
    print(f"  JP immediate match score={score:.3f} at ({jx},{jy})")

    if score < 0.78:
        click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)
        try:
            scroll_phone_to_top(jp)
            best = (0.0, 0, 0)
            for step in range(max_scrolls):
                score, jx, jy = search_jp_now()
                if score > best[0]:
                    best = (score, jx, jy)
                if score >= 0.80:
                    print(f"  JP matched '{tw_name}' score={score:.3f} at ({jx},{jy}) on scroll {step}")
                    break
                scroll_phone_step(jp)
            else:
                print(f"  [WARN] JP best match for '{tw_name}' was only {best[0]:.3f} -> aborting select")
                return False
            run_cu(f"click -X {jx} -Y {jy}", "wait -Ms 400")
        finally:
            click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)
    else:
        click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)
        run_cu(f"click -X {jx} -Y {jy}", "wait -Ms 400")
        click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)

    run_cu(f"click -X {tw_pt[0]} -Y {tw_pt[1]}", "wait -Ms 400")
    click_rel(jp, *JP_TITLE, wait_ms=300)
    return True


def run_selected_date(label, jp, tw, tmp_img, with_gift=True):
    """Execute one date for the currently selected character on both servers.

    Returns (did_run, jp_lv, tw_lv).
    """
    img = grab_screen(tmp_img)
    jp_avail = is_button_teal(img, jp, *BTN_DATE)
    tw_avail = is_button_teal(img, tw, *BTN_DATE)
    if not jp_avail and not tw_avail:
        print(f"[date] {label}: already dated on both servers -> skipping")
        return False, None, None
    if jp_avail != tw_avail:
        print(f"[date] [WARN] {label}: availability mismatch JP={jp_avail} TW={tw_avail} -> skipping to avoid desync")
        return False, None, None

    print(f"[date] Starting date for {label}...")
    click_rel(jp, *BTN_DATE, wait_ms=1300)

    # 1. Handle first-time confirmation modal if present (different checkbox X on JP vs TW)
    tw_modal = "".join(t for t, _, _ in ocr_rel(tw, 0.18, 0.20, 0.30, 0.12, scale=1))
    if "開始邀約" in tw_modal:
        print("  confirm modal -> checking 'don't show today' separately on JP & TW")
        click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)
        click_rel(jp, *MODAL_CHK_JP, wait_ms=250)
        click_rel(jp, *BTN_SYNC_PAUSE, wait_ms=250)
        click_rel(tw, *MODAL_CHK_TW, wait_ms=250)
        click_rel(jp, *JP_TITLE, wait_ms=250)
        click_rel(jp, *MODAL_CONFIRM, wait_ms=2200)
    else:
        time.sleep(1.0)

    # 2. Pick location 1 -> wait for dialogue -> click fast-forward
    click_rel(jp, *LOC_1_SELECT, wait_ms=2200)
    click_rel(jp, *BTN_FAST_FWD, wait_ms=3500)

    # 3. Poll until BOTH TW ('贈送禮物') and JP ('退出') reach the end-of-date gift prompt
    t0 = time.time()
    reached = False
    while time.time() - t0 < 25:
        tw_p = "".join(t for t, _, _ in ocr_rel(tw, 0.55, 0.64, 0.35, 0.30, scale=1))
        jp_p = "".join(t for t, _, _ in ocr_rel(jp, 0.55, 0.64, 0.35, 0.30, scale=1, lang="ja"))
        if ("贈送" in tw_p or "離開" in tw_p) and ("退出" in jp_p):
            reached = True
            break
        # If dialogue paused on a mid-date choice after 8s, click the 1st choice option
        if time.time() - t0 > 8.0:
            click_rel(jp, *OPT_FIRST_CHOICE, wait_ms=1500)
        else:
            time.sleep(1.5)
    if not reached:
        # one more fast-forward, then a short re-poll; never click the gift slots blind
        print(f"  [WARN] {label}: no gift prompt after 25s -> fast-forward once more")
        click_rel(jp, *BTN_FAST_FWD, wait_ms=2500)
        t1 = time.time()
        while time.time() - t1 < 10:
            tw_p = "".join(t for t, _, _ in ocr_rel(tw, 0.55, 0.64, 0.35, 0.30, scale=2))
            jp_p = "".join(t for t, _, _ in ocr_rel(jp, 0.55, 0.64, 0.35, 0.30, scale=2))
            if ("贈送" in tw_p or "離開" in tw_p) and ("退出" in jp_p):
                reached = True
                break
            time.sleep(1.5)
    if not reached:
        raise DateAbort(f"{label}: gift prompt not reached on both servers (JP='{jp_p}', TW='{tw_p}')")

    jp_lv = tw_lv = None
    if with_gift:
        click_rel(jp, *OPT_GIVE_GIFT, wait_ms=1100)
        # Read affinity levels on the Gift screen (large bold text!)
        jp_lv, tw_lv = read_gift_screen_levels(jp, tw)
        print(f"  affinity read: JP=Lv{jp_lv}, TW=Lv{tw_lv}")

        # Auto-detect first GOLD gift slot on BOTH JP and TW
        img = grab_screen(tmp_img)
        gfx, gfy, (gr, gc) = find_common_gold_gift(img, jp, tw)
        print(f"  picking common gold gift at row={gr}, col={gc}")
        click_rel(jp, gfx, gfy, wait_ms=400)
        click_rel(jp, *BTN_CONFIRM_GIFT, wait_ms=5500)
    else:
        click_rel(jp, *OPT_LEAVE_DATE, wait_ms=2000)

    # 4. Dismiss return gift + affinity-up / level-up splashes until BOTH are back on Date list
    back = False
    for _ in range(8):
        click_rel(jp, *BLANK_TAP, wait_ms=1800)
        tw_hdr = "".join(t for t, _, _ in ocr_rel(tw, 0.03, 0.14, 0.20, 0.16, scale=1))
        jp_cnt = read_date_count(jp)
        if "邀約" in tw_hdr and jp_cnt >= 0:
            print(f"  returned to Date list (JP count={jp_cnt}/5)")
            back = True
            break
    if not back:
        raise DateAbort(f"{label}: did not return to the Date list after 8 taps (TW header='{tw_hdr}')")

    return True, jp_lv, tw_lv


# ---------------------------------------------------------------- offline self-test
def run_offline_test():
    shot_dir = REPO / "screenshots"
    jp = Rect(794, 0, 1920, 642)
    tw = Rect(0, 390, 1126, 1032)

    print("=== Offline Test 1: Gold Gift Detection (stella_date1f.jpg) ===")
    img1 = cv2.imread(str(shot_dir / "stella_date1f.jpg"))
    fx, fy, rc = find_common_gold_gift(img1, jp, tw)
    print(f"  common gold gift -> row={rc[0]}, col={rc[1]} (fx={fx:.4f}, fy={fy:.4f})")
    assert rc == (0, 2), f"Expected (0, 2) since TW has 2 purple gifts at (0,0)-(0,1), got {rc}"

    print("=== Offline Test 2: Teal Date Button State ===")
    img_avail = cv2.imread(str(shot_dir / "stella_date5_sel.jpg"))
    img_done  = cv2.imread(str(shot_dir / "stella_date3c.jpg"))
    assert is_button_teal(img_avail, jp, *BTN_DATE) is True
    assert is_button_teal(img_avail, tw, *BTN_DATE) is True
    assert is_button_teal(img_done, jp, *BTN_DATE) is False
    assert is_button_teal(img_done, tw, *BTN_DATE) is False
    print("  teal/grey button detection PASSED")

    print("=== Offline Test 3: Cross-server Portrait Matching (TW -> JP) ===")
    img_ellie = cv2.imread(str(shot_dir / "stella_date4_ellie.jpg"))
    tpl_e = crop_inner_avatar(img_ellie, tw, 130, 885)
    sc_e, ex, ey = match_avatar_in_grid(img_ellie, jp, tpl_e)
    print(f"  Ellie TW->JP: score={sc_e:.4f} at ({ex},{ey})")
    assert sc_e > 0.85, f"Ellie score too low: {sc_e}"

    img_hotaru = cv2.imread(str(shot_dir / "stella_date5_find.jpg"))
    tpl_h = crop_inner_avatar(img_hotaru, tw, 130, 847)
    sc_h, hx, hy = match_avatar_in_grid(img_hotaru, jp, tpl_h)
    print(f"  Hotaru TW->JP: score={sc_h:.4f} at ({hx},{hy})")
    assert sc_h > 0.85, f"Hotaru score too low: {sc_h}"

    print("=== Offline Test 4: preference.md Extra Character Parser & JA Normalizer ===")
    tw_p, jp_p = parse_extra_from_preference()
    print(f"  parsed from preference.md: TW={tw_p}, JP={jp_p}")
    assert len(tw_p) == 2 and len(jp_p) == 2, f"Expected 2 TW & 2 JP characters, got TW={tw_p}, JP={jp_p}"
    assert norm_name("フユカ", "ja") == norm_name("フュカ", "ja")
    assert norm_name("エレノア", "ja") in norm_name("エレノアーー", "ja")
    assert norm_name("ウィロー", "ja") == norm_name("ウイロー", "ja")
    print("  JA lookalike normalization PASSED")

    print("\nALL OFFLINE TESTS PASSED!")


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--extra", default="", help="comma-separated TW names for slots 4-5 (when both servers share the same characters)")
    ap.add_argument("--extra-tw", default="", help="comma-separated TW names for slots 4-5 (overrides preference.md)")
    ap.add_argument("--extra-jp", default="", help="comma-separated JP names for slots 4-5 (used with Japanese OCR)")
    ap.add_argument("--no-gift", action="store_true", help="skip giving gold gift")
    ap.add_argument("--stay", action="store_true", help="stay in Heartlink after finishing instead of returning to Lobby")
    ap.add_argument("--offline-test", action="store_true", help="run offline CV verification on saved screenshots")
    ap.add_argument("--max-minutes", type=float, default=20, help="abort (exit 2) when the whole run takes longer than this")
    args = ap.parse_args()

    if args.offline_test:
        run_offline_test()
        return

    try:
        code = run_all(args)
    except FatalDaemonAbort as e:
        print(f"ERROR: {e}")
        print(f"RESULT: {e.status}")
        code = e.code
    except (DateAbort, RuntimeError, subprocess.TimeoutExpired) as e:
        shot = REPO / "screenshots" / f"run_dates_fail_{time.strftime('%Y%m%d_%H%M%S')}.jpg"
        try:
            run_cu(f"screenshot -Scale 0.5 -Jpeg -Out '{shot}'")
            print(f"[fail] screenshot: {shot}")
        except Exception:
            pass
        print(f"RESULT: FAILED ({e})")
        code = 2
    sys.exit(code)


def run_all(args):
    """Returns 0 when both servers show 5/5, else 1. Raises DateAbort when the screen is unexpected."""
    deadline = time.time() + args.max_minutes * 60

    def check_time(where):
        if time.time() > deadline:
            raise DateAbort(f"total time limit {args.max_minutes} min exceeded before {where}")

    pref_tw, pref_jp = parse_extra_from_preference()
    tw_names = [s.strip() for s in (args.extra_tw or args.extra).split(",") if s.strip()] or pref_tw
    jp_names = [s.strip() for s in args.extra_jp.split(",") if s.strip()] or (pref_jp if not args.extra else [])
    ja_ok = has_ja_ocr()
    print(f"[config] Extra TW={tw_names}, Extra JP={jp_names}, ja_ocr={ja_ok}, with_gift={not args.no_gift}")

    jp, tw = get_emu_rects()
    print(f"[emu] JP=({jp.l},{jp.t}) {jp.w}x{jp.h} | TW=({tw.l},{tw.t}) {tw.w}x{tw.h}")

    tmp_img = Path(tempfile.gettempdir()) / "_stella_dates_tmp.png"
    click_rel(jp, *JP_TITLE, wait_ms=250)
    ensure_on_date_tab(jp, tw)

    reminders = []

    # 1. Top 3 pinned characters (always at top of list)
    scroll_phone_to_top(jp)
    for idx, (fx, fy) in enumerate(PINNED_SLOTS, 1):
        if read_date_count(jp) >= 5:
            break
        check_time(f"pinned #{idx}")
        click_rel(jp, fx, fy, wait_ms=500)
        ran, jp_lv, tw_lv = run_selected_date(f"Pinned #{idx}", jp, tw, tmp_img, with_gift=not args.no_gift)
        if ran and ((jp_lv and jp_lv >= 30) or (tw_lv and tw_lv >= 30)):
            reminders.append((f"Pinned #{idx}", jp_lv, tw_lv))

    # 2. Extra 2 user-specified characters (supports independent JP & TW targets when ja OCR is installed)
    for i in range(max(len(tw_names), len(jp_names))):
        if read_date_count(jp) >= 5:
            break
        tw_n = tw_names[i] if i < len(tw_names) else ""
        jp_n = jp_names[i] if i < len(jp_names) else ""
        label = f"JP:{jp_n}/TW:{tw_n}" if (jp_n and tw_n and jp_n != tw_n) else (tw_n or jp_n)
        check_time(label)
        if find_and_select_extra(tw_n, jp_n, jp, tw, tmp_img, use_ja_ocr=ja_ok):
            ran, jp_lv, tw_lv = run_selected_date(label, jp, tw, tmp_img, with_gift=not args.no_gift)
            if ran and ((jp_lv and jp_lv >= 30) or (tw_lv and tw_lv >= 30)):
                reminders.append((label, jp_lv, tw_lv))

    final_jp = read_date_count_retry(jp)
    final_tw = read_date_count_retry(tw)
    print(f"\n[summary] Dates completed: JP={final_jp}/5, TW={final_tw}/5")
    for label, jlv, tlv in reminders:
        print(f"REMINDER_LV30: {label} (JP=Lv{jlv}, TW=Lv{tlv}) -> please update local/preference.md")

    if not args.stay:
        click_rel(jp, *EXIT_HEARTLINK, wait_ms=2000)

    if final_jp == 5 and final_tw == 5:
        print(f"RESULT: DONE (JP={final_jp}/5, TW={final_tw}/5)")
        return 0
    # -1 = count unreadable -> not verified
    print(f"RESULT: INCOMPLETE (JP={final_jp}/5, TW={final_tw}/5) - check the screen and finish the rest by hand")
    return 1


if __name__ == "__main__":
    main()
