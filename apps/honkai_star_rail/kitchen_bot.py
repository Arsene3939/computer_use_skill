"""HSR 4.7 event "劇場版絨絨號：歡鬧廚房" kitchen minigame bot (1920x1080, zh-TW UI).

Talks to the computer_use daemon pipe directly (fast), analyses full-res screenshots with PIL.
Run from Session 0 or 1:  .venv\\Scripts\\python.exe apps\\honkai_star_rail\\kitchen_bot.py [--berry 2] [--max-sec 200]
Exit codes: 0 = shift ended (result screen), 3 = DAEMON_OUTDATED, 9 = ABORTED_BY_USER, 11 = DISPLAY_LEASE_DENIED, 1 = error/timeout.
Keys: 1 ice-cream machine (hold = stir, tap = move scoops to tray 2), 2 scoop, Tab plate, 3/4 strawberry/blueberry,
Space QR sign (finishes parfait), R toggles restock mode (then 3/4/E restock), drag tofu tray -> customer.
"""
import argparse, contextlib, os, random, re, subprocess, sys, tempfile, threading, time
from PIL import Image

PIPE = r'\\.\pipe\cu_daemon'
SHOT = os.path.join(tempfile.gettempdir(), 'hsr_kitchen_bot.png')
SLOTS = [385, 795, 1200, 1605]          # bubble left x for the 4 customer positions
BUBBLE_BG = (235, 231, 229)


HUMANIZE = True
AGENT_ID = ''
DISPLAY = 'primary'


def _ps_quote(val):
    """Quote a PowerShell argument matching run_in_session1.ps1 ConvertTo-Arg."""
    if re.match(r'^-?[A-Za-z_]\w*$', val) or re.match(r'^-?\d+(\.\d+)?$', val):
        return val
    return "'" + val.replace("'", "''") + "'"


def humanize(line):
    """Human-like variation: jitter waits (x0.90-1.06 + 0-15ms), click/drag/path coords (+-3px), drag -Steps (+0-2, min 6), key_hold -Ms (x1.0-1.15)."""
    if not HUMANIZE:
        return line
    line = re.sub(r'(wait -Ms )(\d+)', lambda m: m.group(1) + str(int(int(m.group(2)) * random.uniform(0.9, 1.06)) + random.randint(0, 15)), line)
    if line.startswith(('click ', 'drag ', 'path ')):
        line = re.sub(r'(-[XY]2? )(\d+)', lambda m: m.group(1) + str(int(m.group(2)) + random.randint(-3, 3)), line)
        line = re.sub(r"'(\d+),(\d+)", lambda m: f"'{int(m.group(1)) + random.randint(-3, 3)},{int(m.group(2)) + random.randint(-3, 3)}", line)
        line = re.sub(r'(-Steps )(\d+)', lambda m: m.group(1) + str(max(6, int(m.group(2)) + random.randint(0, 2))), line)
    if line.startswith('key_hold '):
        line = re.sub(r'(-Ms )(\d+)', lambda m: m.group(1) + str(int(int(m.group(2)) * random.uniform(1.0, 1.15))), line)
    return line


def check_daemon():
    """Verify the resident daemon matches disk files before talking to the pipe."""
    repo_root = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
    runner = os.path.join(repo_root, 'run_in_session1.ps1')
    if not os.path.exists(runner):
        return
    try:
        res = subprocess.run(
            ['powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', runner, '-Daemon', 'check'],
            capture_output=True, text=True, timeout=15
        )
    except (OSError, subprocess.SubprocessError) as exc:
        print(f'WARNING: check_daemon failed: {exc}', flush=True)
        return
    combined = ((res.stdout or '') + '\n' + (res.stderr or '')).strip()
    if res.returncode == 3 or 'DAEMON_OUTDATED' in combined:
        print(combined or 'ERROR: DAEMON_OUTDATED', flush=True)
        sys.exit(3)


def cu(*lines, timeout=60):
    """Send a batch to the daemon and return output text with a real read/write timeout."""
    out_lines = []
    q_agent = _ps_quote(AGENT_ID) if AGENT_ID else ''
    q_display = _ps_quote(DISPLAY) if DISPLAY else ''
    for raw in lines:
        ln = raw if raw.lstrip().startswith('__') else humanize(raw)
        if AGENT_ID and not ln.lstrip().startswith('__'):
            if not re.search(r'(?i)(?:^|\s)-AgentId\b', ln):
                ln = f'{ln} -AgentId {q_agent}'
            if DISPLAY and not re.search(r'(?i)(?:^|\s)-Display\b', ln):
                ln = f'{ln} -Display {q_display}'
        out_lines.append(ln)
    payload = ('\n'.join(out_lines) + '\n<<END>>\n').encode('utf-8')
    result = {'out': None, 'err': None, 'handle': None, 'deadline': time.monotonic() + timeout}

    def _worker():
        try:
            f = None
            while time.monotonic() < result['deadline']:
                try:
                    f = open(PIPE, 'r+b', buffering=0)
                    break
                except OSError:
                    time.sleep(0.1)
            if f is None:
                result['err'] = RuntimeError('daemon pipe unavailable')
                return
            result['handle'] = f
            with f:
                f.write(payload)
                buf = b''
                out = []
                while time.monotonic() < result['deadline']:
                    ch = f.read(65536)
                    if not ch:
                        break
                    buf += ch
                    done = False
                    while b'\n' in buf:
                        ln, buf = buf.split(b'\n', 1)
                        s = ln.decode('utf-8', 'replace').rstrip('\r')
                        if s == '<<END>>':
                            done = True
                            break
                        if s.startswith('<<HEARTBEAT'):
                            result['deadline'] = time.monotonic() + timeout
                            continue
                        out.append(s)
                    if done:
                        break
                else:
                    result['err'] = TimeoutError(f'daemon pipe timed out after {timeout}s')
                    return
                result['out'] = out
        except Exception as exc:
            result['err'] = exc
        finally:
            result['handle'] = None

    worker = threading.Thread(target=_worker, daemon=True)
    worker.start()
    while worker.is_alive():
        rem = result['deadline'] - time.monotonic()
        if rem <= 0:
            break
        worker.join(timeout=min(rem, 1.0))
    if worker.is_alive():
        h = result.get('handle')
        if h is not None:
            try:
                h.close()
            except OSError:
                pass
        raise TimeoutError(f'daemon pipe timed out after {timeout}s')
    if result['err'] is not None:
        raise result['err']
    txt = '\n'.join(result['out'] or [])
    if 'ABORTED_BY_USER' in txt:
        print('ABORTED_BY_USER', flush=True)
        sys.exit(9)
    if 'DAEMON_OUTDATED' in txt:
        print(txt.strip(), flush=True)
        sys.exit(3)
    if re.search(r'(?m)^ERROR:.*DISPLAY_LEASE_DENIED', txt):
        print(txt.strip(), flush=True)
        sys.exit(11)
    return txt


def grab():
    cu(f'screenshot -NoGrid -Out {SHOT}')
    return Image.open(SHOT).convert('RGB')


def near(p, q, tol=12):
    return all(abs(a - b) <= tol for a, b in zip(p, q))


def is_tofu(p):
    r, g, b = p
    return r > 200 and 120 < g < 200 and b < 90


def is_plate_blue(p):
    r, g, b = p
    return b > 140 and r < 140 and g < 170 and b - r > 60


def is_pink(p):
    r, g, b = p
    return r > 230 and 140 < g < 220 and b > 140


def is_check(p):
    r, g, b = p
    return g > 180 and 100 < r < 160 and b > 150 and g - r > 60


def is_red(p):
    r, g, b = p
    return r > 170 and g < 80 and b < 90


def count_cols(im, x0, x1, y0, y1, pred, step=2, merge_gap=10):
    """Return list of x-clusters (start,end) of columns containing pred pixels."""
    cols = []
    for x in range(x0, x1, step):
        n = 0
        for y in range(y0, y1, step):
            if pred(im.getpixel((x, y))):
                n += 1
        cols.append(n >= 2)
    raw, start = [], None
    for i, c in enumerate(cols + [False]):
        if c and start is None:
            start = i
        if not c and start is not None:
            raw.append([x0 + start * step, x0 + i * step])
            start = None
    merged = []
    for a, b in raw:                      # merge fragments split by eyes/highlights
        if merged and a - merged[-1][1] <= merge_gap:
            merged[-1][1] = b
        else:
            merged.append([a, b])
    return [(a, b) for a, b in merged if b - a >= 8]


def area(im, x0, y0, x1, y1, pred, step=3):
    n = t = 0
    for y in range(y0, y1, step):
        for x in range(x0, x1, step):
            t += 1
            if pred(im.getpixel((x, y))):
                n += 1
    return n / max(t, 1)


def is_warm(p):
    r, g, b = p
    return r > 180 and b < 130 and r - b > 80


def classify_cell(im, x0, y0, y1):
    """Return (parfaits, tofus, fish, unknown_flag) in one order cell."""
    cx0, cx1 = x0 + 55, x0 + 205
    plate_cl = count_cols(im, cx0, cx1, y0, y1, is_plate_blue)
    nonbg = area(im, cx0 + 5, y0 + 5, cx1 - 5, y1 - 5, lambda p: not near(p, BUBBLE_BG, 20), 4)
    parf = tofu = fish = tplate = iplate = tft = fpl = 0
    for a, b in plate_cl:
        w = b - a
        if w <= 40:
            continue
        n = max(1, round(w / 110))
        red = area(im, a, y0, b, y1, is_red, 2)
        yel = area(im, a, y0, b, y1, lambda p: is_warm(p) and p[1] > 158, 2)
        pink = area(im, a, y0, b, y1, is_pink, 2)
        fishp = area(im, a, y0, b, y1, lambda p: p[0] > 150 and 40 < p[1] < 130 and p[2] < 80 and p[0] - p[1] > 80, 2)
        if yel > 0.05 and fishp > 0.04:
            tft += n                     # 豆魚豆 stack (taiyaki reds would otherwise look like a parfait)
        elif fishp > 0.04 and pink < 0.015:
            fpl += n                     # 魚魚魚 plate
        elif yel > 0.05:
            tplate += n
        elif red > 0.01 and pink > 0.015:
            parf += n
        elif pink > yel:
            iplate += n
        else:
            parf += n
    parf_any = parf + tplate + iplate + tft + fpl
    if parf_any == 0:
        for a, b in count_cols(im, cx0, cx1, y0, y1, is_warm, merge_gap=8):
            gs = [im.getpixel((x, y))[1] for x in range(a, b, 2) for y in range(y0, y1, 2) if is_warm(im.getpixel((x, y)))]
            if len(gs) < 8:
                continue
            n = max(1, round((b - a) / 48))
            if sum(gs) / len(gs) > 158:
                tofu += n
            else:
                fish += n
    checked = area(im, cx0, y0, cx1, y1, is_check, 3) > 0.01
    unknown = nonbg > 0.04 and parf_any == 0 and tofu == 0 and fish == 0 and not checked
    return parf, tofu, fish, unknown, tplate, iplate, tft, fpl


def special_dish(im, x0):
    """Greedy-customer plated dish: count toppings on the plate -> {'t': tofu, 'i': scoops, 'f': taiyaki}."""
    box = (x0 + 55, 220, x0 + 205, 480)
    yel = area(im, *box, lambda p: is_warm(p) and p[1] > 158, 2)
    pink = area(im, *box, is_pink, 2)
    fishc = area(im, *box, lambda p: p[0] > 150 and 40 < p[1] < 130 and p[2] < 80 and p[0] - p[1] > 80, 2)
    n = {'t': yel / 0.0273, 'i': pink / 0.0307, 'f': fishc / 0.0227}
    # stacks must be built in the exact recipe order (in-game: tofu,tofu,fish is rejected; tofu,fish,tofu works)
    if n['t'] >= 1.2 and n['f'] >= 0.9:
        return {'t': 2, 'i': 0, 'f': 1, 'seq': 'tft'}
    if n['t'] >= 0.8 and n['i'] >= 0.8:
        return {'t': 1, 'i': 1, 'f': 0, 'seq': 'ti'}      # unverified order
    best = max(n, key=n.get)
    if n[best] < 0.8:
        return {'t': 0, 'i': 0, 'f': 0, 'seq': ''}
    return {**{k: (3 if k == best else 0) for k in n}, 'seq': best * 3}


def plate_kind(im, box):
    """Classify a finished plate in box: 'p' parfait, or frozenset of special toppings {'t','i','f'}."""
    straw = area(im, *box, lambda p: p[0] > 200 and p[1] < 65 and p[2] < 80, 2)
    fish = area(im, *box, lambda p: p[0] > 150 and 70 < p[1] < 130 and p[2] < 80 and p[0] - p[1] > 80, 2)
    tofu = area(im, *box, lambda p: is_warm(p) and p[1] > 158, 2)
    pink = area(im, *box, is_pink, 2)
    if straw > 0.008 and fish < 0.06:
        return 'p'
    sig = set()
    if fish > 0.05: sig.add('f')
    if tofu > 0.03: sig.add('t')
    if pink > 0.03: sig.add('i')
    return frozenset(sig)


def sp_sig(sp):
    return frozenset(k for k in 'tif' if sp.get(k))


GRID_X = [125, 240, 360, 480]
TRASH = (1720, 900)          # trash zone appears bottom-left/right while dragging


def griddle(im):
    """Per taiyaki slot: 'empty' | 'raw' | 'cooked'."""
    out = []
    for x in GRID_X:
        px = [im.getpixel((x + dx, 660 + dy)) for dx in (-6, 0, 6) for dy in (-6, 0, 6)]
        r = sum(p[0] for p in px) / 9; g = sum(p[1] for p in px) / 9; b = sum(p[2] for p in px) / 9
        if r + g + b < 250:
            out.append('empty')
        elif g < 160 and b < 95 and r > 200:
            out.append('cooked')
        else:
            out.append('raw')
    return out


def patience(im, x0):
    x = x0 + 30
    filled = tot = 0
    for y in range(222, 486, 6):
        p = im.getpixel((x, y))
        tot += 1
        if not near(p, (101, 93, 108), 25) and sum(p) > 330:
            filled += 1
    return filled / tot


def analyze(im):
    st = {'cust': []}
    for i, x0 in enumerate(SLOTS):
        pts = [(x, y) for y in (222, 300, 400, 478) for x in range(x0 + 60, x0 + 205, 12)]
        if sum(near(im.getpixel(p), BUBBLE_BG, 6) for p in pts) < 12:   # icon can cover any single pixel
            continue
        white = lambda p: near(p, (250, 246, 246), 5)
        divider = area(im, x0 + 55, 354, x0 + 205, 357, white, 2)
        tri = area(im, x0 + 55, 302, x0 + 205, 305, white, 2) > 0.4 and area(im, x0 + 55, 399, x0 + 205, 402, white, 2) > 0.4
        if tri:               # greedy customer: three rows of ordinary items
            cells = [classify_cell(im, x0, 217, 299), classify_cell(im, x0, 309, 396), classify_cell(im, x0, 406, 486)]
            st['cust'].append({'slot': i, 'x': x0 - 75, 'parf': sum(c[0] for c in cells), 'tofu': sum(c[1] for c in cells),
                               'fish': sum(c[2] for c in cells), 'tplate': sum(c[4] for c in cells),
                               'iplate': sum(c[5] for c in cells), 'tft': sum(c[6] for c in cells), 'fpl': sum(c[7] for c in cells), 'special': None,
                               'unknown': any(c[3] for c in cells), 'pat': patience(im, x0)})
            continue
        if divider < 0.4:     # single tall cell = special plated dish (豆豆豆 / 球球球 / 魚魚魚 / mixes)
            sp = special_dish(im, x0)
            st['cust'].append({'slot': i, 'x': x0 - 75, 'parf': 0, 'tofu': 0, 'fish': 0, 'tplate': 0, 'iplate': 0, 'tft': 0, 'fpl': 0,
                               'special': sp if sp['seq'] else None,
                               'unknown': not sp['seq'], 'pat': patience(im, x0)})
            continue
        p1, t1, f1, u1, tp1, ip1, s1, q1 = classify_cell(im, x0, 215, 352)
        p2, t2, f2, u2, tp2, ip2, s2, q2 = classify_cell(im, x0, 362, 490)
        st['cust'].append({'slot': i, 'x': x0 - 75, 'parf': p1 + p2, 'tofu': t1 + t2, 'fish': f1 + f2,
                           'tplate': tp1 + tp2, 'iplate': ip1 + ip2, 'tft': s1 + s2, 'fpl': q1 + q2, 'special': None,
                           'unknown': u1 or u2, 'pat': patience(im, x0)})
    pinkish = lambda p: p[0] > 200 and 60 < p[1] < 170 and 100 < p[2] < 200 and p[0] - p[1] > 60
    # 狂熱時刻 (friend makes desserts): pink speed lines along the top edge. Not the lower corners: the red
    # trash zones shown while anything is dragged live there and used to trigger false positives.
    st['hot'] = area(im, 0, 0, 1920, 30, pinkish, 4) > 0.1 or \
        max(area(im, 0, 150, 40, 720, pinkish, 3), area(im, 1880, 150, 1920, 720, pinkish, 3)) > 0.02
    st['grid'] = griddle(im)
    st['counter'] = []
    for a_, b_ in count_cols(im, 585, 1275, 650, 765, is_plate_blue, 3, 14):
        if b_ - a_ > 60:
            cx = (a_ + b_) // 2
            st['counter'].append((cx, plate_kind(im, (cx - 130, 600, cx + 130, 770))))
    st['tray_ice'] = not near(im.getpixel((410, 900)), (177, 200, 248), 30)
    st['tofu_stock'] = area(im, 1300, 560, 1560, 750, is_tofu)
    st['straw'] = area(im, 1320, 780, 1590, 980, is_red)
    st['blue'] = area(im, 1600, 780, 1890, 980, lambda p: p[2] > 150 and p[0] < 110 and p[2] - p[0] > 80)
    st['plate_ready'] = area(im, 880, 900, 1110, 975, is_plate_blue) > 0.04 or \
        area(im, 870, 760, 1110, 970, lambda p: is_warm(p) or is_pink(p), 2) > 0.05
    # machine: idle shows dark "長按攪拌" banner at left; ready shows shake lines
    st['machine_idle'] = area(im, 30, 806, 240, 842,
                              lambda p: p[0] < 100 and sum(p) < 280 and abs(p[0] - p[2]) < 15, 2) > 0.35
    st['machine_idle'] = st['machine_idle'] or area(im, 62, 812, 224, 832,
        lambda p: near(p, (124, 112, 109), 10) or near(p, (138, 237, 224), 14), 2) > 0.3   # partial stir bar
    st['plate_ice'] = area(im, 920, 815, 1060, 905, is_pink) > 0.08
    st['station_kind'] = plate_kind(im, (870, 760, 1110, 970)) if st['plate_ready'] else None
    st['shot_ok'] = True
    return st


def keyseq(keys, gap=210):
    steps = []
    for k in keys:
        steps += [f'key -Keys {k}', f'wait -Ms {gap}']
    return steps


def main():
    try:
        sys.stdout.reconfigure(encoding='utf-8')
    except Exception:
        pass
    ap = argparse.ArgumentParser()
    ap.add_argument('--berry', type=int, default=2, help='clicks of each berry per parfait (upgrade level)')
    ap.add_argument('--hold', type=int, default=6500, help='ms to hold 1 for stirring')
    ap.add_argument('--max-sec', type=int, default=200)
    ap.add_argument('--debug', action='store_true')
    ap.add_argument('--no-humanize', action='store_true', help='disable timing/coordinate jitter')
    rg = ap.add_mutually_exclusive_group()
    rg.add_argument('--restock', dest='restock', action='store_true', help='enable manual restock via R mode (default)')
    rg.add_argument('--no-restock', dest='restock', action='store_false', help='never press R (auto-restock upgrade owned)')
    ap.set_defaults(restock=True)
    ap.add_argument('--builds', type=int, default=2, help='max parfaits built from the tray per loop')
    ap.add_argument('--drag-steps', type=int, default=6)
    ap.add_argument('--trash-after', type=float, default=15, help='s before an unwanted parked special is trashed')
    ap.add_argument('--counter-cap', type=int, default=4, help='max plates parked on the prep counter')
    ap.add_argument('--stock', type=int, default=2, help='parfaits to keep pre-built on the prep counter')
    ap.add_argument('--log', default=os.path.join(tempfile.gettempdir(), 'hsr_kitchen_bot.log'))
    ap.add_argument('--agent-id', default='', help='agent identifier for Display Lease passthrough & renewal')
    ap.add_argument('--display', default='primary', help='target display for Display Lease passthrough & renewal')
    ap.add_argument('--lease-ttl', type=int, default=90, help='Display Lease TTL in seconds when renewing via __lease')
    a = ap.parse_args()
    global HUMANIZE, AGENT_ID, DISPLAY
    HUMANIZE = not a.no_humanize
    AGENT_ID = a.agent_id
    DISPLAY = a.display
    check_daemon()
    t0 = time.time()
    parfait_keys = ['tab', '2'] + ['3'] * a.berry + ['4'] * a.berry + ['space']
    with (open(a.log, 'w', encoding='utf-8') if a.log else contextlib.nullcontext()) as logf:
        return _run_loop(a, t0, parfait_keys, logf)


def _run_loop(a, t0, parfait_keys, logf):
    served = 0
    idle_loops = 0
    last_unknown = 0
    loops = 0
    seen_fish = False
    mem, pending, attempts, seen_at = {}, [], {}, {}
    station_tries = 0
    last_hot = 0.0
    restock_fail = 0
    last_lease_renew = time.monotonic()
    while time.time() - t0 < a.max_sec:
        loops += 1
        if AGENT_ID and time.monotonic() - last_lease_renew >= 20:
            renew_out = cu(f"__lease -Agent {_ps_quote(AGENT_ID)} -Display {_ps_quote(DISPLAY)} -TtlSec {a.lease_ttl}")
            if 'DISPLAY_LEASE_CONFLICT' in renew_out:
                print(renew_out.strip(), flush=True)
                return 11
            if re.search(r'(?m)^leased\s+display=', renew_out) and 'ERROR:' not in renew_out:
                last_lease_renew = time.monotonic()
        im = grab()
        st = analyze(im)
        if a.debug and loops < 4:
            print({k: v for k, v in st.items() if k != 'cust'}, st['cust'], flush=True)
        steps = []
        # end-of-shift detection: nothing recognisable for a while -> OCR check
        if not st['cust'] or (not st['plate_ready'] and not st['tray_ice'] and all(g == 'raw' for g in st['grid'])):
            idle_loops += 1
            if idle_loops % 3 == 0:
                o = cu("ocr -Rect '500,60,920,240'")
                # '挑戦失敗' / '挑戦天敗' are common zh-TW OCR misreads of '挑戰失敗'
                if any(w in o for w in ('挑戰成功', '挑戰失敗', '挑戦失敗', '挑戦天敗', '結束營業', '目前持有')):
                    time.sleep(3)
                    print(f'SHIFT_END served={served} t={int(time.time()-t0)}s', flush=True)
                    return 0
        else:
            idle_loops = 0
        # restock if low
        if a.restock and (st['tofu_stock'] < 0.06 or st['straw'] < 0.25 or st['blue'] < 0.25):
            ks = ['r']
            if st['straw'] < 0.5: ks += ['3'] * 3
            if st['blue'] < 0.5: ks += ['4'] * 3
            if st['tofu_stock'] < 0.15: ks += ['e'] * 3
            ks += ['r']
            cu(*keyseq(ks, 230))
            st2 = analyze(grab())
            if st2['straw'] <= st['straw'] + 0.05 and st2['blue'] <= st['blue'] + 0.05 and st2['tofu_stock'] <= st['tofu_stock'] + 0.02:
                restock_fail += 1
                if restock_fail >= 2:      # no R mode (auto-restock upgrade): stop trying
                    a.restock = False
                    print('restock: no effect twice -> disabled (auto-restock)', flush=True)
            else:
                restock_fail = 0
            continue
        # ice cream logistics
        if not st['tray_ice'] and not st['machine_idle']:
            steps += ['key -Keys 1', 'wait -Ms 300']
        # taiyaki: keep griddle loaded according to demand
        grid = st['grid']
        need_fish = sum(c['fish'] + c['tft'] + 3 * c['fpl'] + (c['special']['f'] if c['special'] else 0) for c in st['cust'])
        if need_fish:
            seen_fish = True
        cooked_idx = [i for i, g in enumerate(grid) if g == 'cooked']
        n_cooking = grid.count('raw')
        n_place = min(grid.count('empty'), max(0, need_fish + (2 if seen_fish else 0) - len(cooked_idx) - n_cooking))
        if 'empty' in grid and n_place > 0:
            steps += keyseq(['q'] * n_place, 180)
        # serve most urgent customer
        todo = [c for c in st['cust'] if c['parf'] or c['tofu'] or c['fish'] or c['tplate'] or c['iplate'] or c['tft'] or c['fpl'] or c['special']]
        todo.sort(key=lambda c: c['pat'])
        for c in st['cust']:
            if c['unknown'] and time.time() - last_unknown > 20:
                last_unknown = time.time()
                im.save(os.path.join(tempfile.gettempdir(), f'hsr_kitchen_unknown_{int(time.time())}.png'))
                print(f'UNKNOWN item at slot {c["slot"]}', flush=True)
        if st['hot']:
            last_hot = time.time()
        recent_hot = time.time() - last_hot < 15          # friend's plates may still be around: never trash
        if time.time() - last_hot < 12:                    # latch: speed-line detection flickers
            # 狂熱時刻: the friend builds every plated dish and parks it on the prep counter (and the station is his).
            # We only hand out singles and brute-force each counter plate onto customers who still want plated food
            # (a wrong drop bounces back to the counter).
            for c in todo:
                for _ in range(c['tofu']):
                    steps += [f'drag -X 1430 -Y 660 -X2 {c["x"]} -Y2 420 -Steps {a.drag_steps}', 'wait -Ms 20']
                for _ in range(c['fish']):
                    if cooked_idx:
                        steps += [f'drag -X {GRID_X[cooked_idx.pop(0)]} -Y 660 -X2 {c["x"]} -Y2 420 -Steps {a.drag_steps}', 'wait -Ms 20']
            xs = []
            for x, k_ in sorted(st['counter'], key=lambda e: e[0]):
                if xs and x - xs[-1][-1][0] < 150:
                    xs[-1].append((x, k_))
                else:
                    xs.append([(x, k_)])
            plates = []
            for g in xs:
                kinds = set()
                for _x, k_ in g:
                    kinds |= {'p'} if k_ == 'p' else set(k_)
                plates.append((sum(x for x, _ in g) // len(g), kinds))
            if st['plate_ready'] and st['station_kind']:        # TW friend leaves finished dishes on the station
                sk = st['station_kind']
                plates.append((990, {'p'} if sk == 'p' else set(sk)))
            want = [c for c in st['cust'] if c['parf'] or c['special'] or c['tplate'] or c['iplate'] or c['tft'] or c['fpl']]

            def fits(kinds, c):
                if 'p' in kinds:
                    return c['parf'] > 0
                if 't' in kinds and 'f' in kinds:
                    return c['tft'] > 0 or (c['special'] and c['special']['seq'] == 'tft')
                if kinds == {'t'}:
                    return c['tplate'] > 0 or c['tft'] > 0 or (c['special'] and 't' in c['special']['seq'])
                if kinds == {'i'}:
                    return c['iplate'] > 0 or (c['special'] and c['special']['seq'] == 'iii')
                if kinds == {'f'}:
                    return c['fpl'] > 0 or bool(c['special'] and c['special']['seq'] == 'fff')
                return False
            for x, kinds in plates:
                tgt = [c for c in want if fits(kinds, c)] if kinds else []   # never hand a dish to a customer who didn't order that kind
                for c in tgt:
                    steps += [f'drag -X {x} -Y {880 if x == 990 else 700} -X2 {c["x"]} -Y2 420 -Steps {a.drag_steps}', 'wait -Ms 20']
            if logf:
                logf.write(f"{time.time()-t0:6.1f} HOT cust={[(c['slot'],c['parf'],c['tofu'],c['fish']) for c in st['cust']]} plates={plates} steps={len(steps)//2}\n")
            if steps:
                cu(*steps)
            served += 1
            continue
        # re-label parked specials from memory: bucket x -> signature we built
        known = {}
        for idx, (x, k) in enumerate(st['counter']):
            if k == 'p':
                continue
            b_ = min(mem, key=lambda m: abs(m - x)) if mem else None
            if b_ is not None and abs(b_ - x) < 70:
                known[b_] = mem[b_]; k2 = mem[b_]
            elif pending:
                k2 = pending.pop(0); known[x] = k2
            else:
                k2 = k
            st['counter'][idx] = (x, k2)
        mem.clear(); mem.update(known)
        now = time.time()
        for x_, k_ in st['counter']:
            if k_ != 'p':
                bx = min(seen_at, key=lambda m: abs(m - x_)) if seen_at else None
                if bx is None or abs(bx - x_) >= 70:
                    seen_at[x_] = now
        for bx in list(seen_at):
            if all(abs(bx - x_) >= 70 or k_ == 'p' for x_, k_ in st['counter']):
                del seen_at[bx]
        built = 0
        parf_ctr = [x for x, k in st['counter'] if k == 'p']
        spec_ctr = [(x, k) for x, k in st['counter'] if k != 'p']
        wanted = [sp_sig(c['special']) for c in st['cust'] if c['special']] + \
                 [frozenset('t') for c in st['cust'] if c['tplate']] + [frozenset('i') for c in st['cust'] if c['iplate']]
        for x_, k_ in list(spec_ctr):
            bx = min(seen_at, key=lambda m: abs(m - x_)) if seen_at else None
            age = now - seen_at[bx] if bx is not None and abs(bx - x_) < 70 else 0
            if not recent_hot and ((k_ not in wanted and age > a.trash_after) or len(st['counter']) >= a.counter_cap):
                steps += [f"path -Points '{x_},715;1400,850;{TRASH[0]},{TRASH[1]}' -HoldAt 2 -HoldAction 'wait:250' -Steps 18", 'wait -Ms 250']
                spec_ctr.remove((x_, k_)); print(f'trash counter plate x={x_} kind={set(k_)} age={age:.0f}s', flush=True)
                if len(st['counter']) >= a.counter_cap:
                    break
        ice = st['tray_ice']
        D = a.drag_steps
        station_free = not st['plate_ready']
        plate_full = st['plate_ready'] and st['plate_ice'] and st['station_kind'] == 'p'
        leftover = st['plate_ready'] and not plate_full and st['station_kind'] != frozenset()
        if st['plate_ready'] and st['station_kind'] == frozenset() and not st['plate_ice']:
            station_free = True      # empty plate (auto-placed after the plate upgrade)

        def drag(x0, y0, c):
            return [f'drag -X {x0} -Y {y0} -X2 {c["x"]} -Y2 420 -Steps {D}', 'wait -Ms 20']

        def drag_slow(x0, y0, c):
            n = attempts.get(c['slot'], 0); attempts[c['slot']] = n + 1
            tx, ty = (c['x'], 420) if n % 2 == 0 else (c['x'] + 205, 350)   # body / order bubble
            return [f'drag -X {x0} -Y {y0} -X2 {tx} -Y2 {ty} -Steps {D}', 'wait -Ms 60']

        def parf_avail():
            return len(parf_ctr) + int(plate_full) + (a.builds - built if ice and station_free else 0)

        def key(c):
            if c['special']:
                return (-1, 0)        # greedy special customers have short patience
            full = c['parf'] <= parf_avail() and c['fish'] <= len(cooked_idx)
            return (0 if full else 1, c['parf'] + c['fish'] + c['tofu'])
        if leftover:   # station holds a special / unfinished plate: redeliver it, keep it (near hot time) or trash it
            k_ = st['station_kind'] if st['station_kind'] != 'p' else None

            def wants(c):
                if not k_:
                    return False
                if c['special'] and sp_sig(c['special']) == k_:
                    return True
                return (k_ == {'f'} and c['fpl']) or (k_ == {'t'} and c['tplate']) or \
                    (k_ == {'i'} and c['iplate']) or (k_ == {'t', 'f'} and c['tft'])
            tgt = next((c for c in st['cust'] if wants(c)), None)
            if tgt is not None and station_tries < 3:
                station_tries += 1
                steps += drag_slow(990, 880, tgt)
                tgt['special'] = None; tgt['fpl'] = tgt['tplate'] = tgt['iplate'] = tgt['tft'] = 0
                print(f'redeliver station plate {set(k_)} -> slot{tgt["slot"]} (try {station_tries})', flush=True)
                station_free = True
            elif recent_hot:
                station_free = False
            else:
                steps += [f"path -Points '990,880;1400,880;{TRASH[0]},{TRASH[1]}' -HoldAt 2 -HoldAction 'wait:250' -Steps 18", 'wait -Ms 250']
                print(f'trash station plate kind={st["station_kind"]}', flush=True)
                station_tries = 0
                station_free = True
        else:
            station_tries = 0
        for c in sorted(todo, key=key):
            acts = []
            for _ in range(c['tofu']):
                acts += drag(1430, 660, c)
            for _ in range(c['fish']):
                if cooked_idx:
                    acts += drag(GRID_X[cooked_idx.pop(0)], 660, c)
            for _ in range(c['parf']):
                if parf_ctr:
                    acts += drag(parf_ctr.pop(0), 700, c)
                elif plate_full:
                    acts += drag(990, 900, c); plate_full = False; station_free = True
                elif ice and station_free and built < a.builds:
                    acts += (keyseq(['tab'], 170) + ['wait -Ms 280'] + keyseq(parfait_keys[1:], 170)) + ['wait -Ms 120'] + drag(990, 900, c); built += 1
            sps = ([c['special']] if c['special'] else []) + \
                [{'t': 3, 'i': 0, 'f': 0, 'seq': 'ttt'}] * c['tplate'] + [{'t': 0, 'i': 3, 'f': 0, 'seq': 'iii'}] * c['iplate'] + [{'t': 2, 'i': 0, 'f': 1, 'seq': 'tft'}] * c['tft'] + [{'t': 0, 'i': 0, 'f': 3, 'seq': 'fff'}] * c['fpl']
            sp = None
            for sp in sps:
                match = [e for e in spec_ctr if e[1] == sp_sig(sp)]
                if match:
                    spec_ctr.remove(match[0])
                    acts += drag_slow(match[0][0], 715, c)
                elif station_free and len(cooked_idx) >= sp['f'] and (sp['i'] == 0 or ice):
                    # build on the station and hand it over directly
                    acts += keyseq(['tab'], 120) + ['wait -Ms 150']
                    for ch in sp['seq']:
                        if ch == 'f':
                            acts += [f'click -X {GRID_X[cooked_idx.pop(0)]} -Y 660', 'wait -Ms 200']
                        else:
                            acts += keyseq(['e' if ch == 't' else '2'], 120) + ['wait -Ms 150']
                    acts += keyseq(['space'], 120) + ['wait -Ms 350'] + drag_slow(990, 880, c)
                    if a.debug: acts += ['wait -Ms 400', f'screenshot -NoGrid -Scale 0.5 -Out {os.path.join(tempfile.gettempdir(), "hsr_kitchen_sp_%d.png" % (int(time.time()) % 100000))}']
                    built += 1
                    if sp['i']:
                        ice = False      # tray scoops used up
            if acts:
                steps += acts
                served += 1
                print(f'[{int(time.time()-t0):3d}s] serve slot{c["slot"]} parf={c["parf"]} tofu={c["tofu"]} fish={c["fish"]} sp={sp}', flush=True)
        # pre-build a parfait onto the prep counter while there is slack
        if not built and ice and station_free and len(parf_ctr) < a.stock and len(st['counter']) < a.counter_cap:
            steps += (keyseq(['tab'], 170) + ['wait -Ms 280'] + keyseq(parfait_keys[1:], 170)) + ['wait -Ms 150', 'click -X 990 -Y 900', 'wait -Ms 200']
        if logf:
            logf.write(f"{time.time()-t0:6.1f} cust={[(c['slot'],c['parf'],c['tofu'],c['fish'],round(c['pat'],2)) for c in st['cust']]} "
                       f"ice={int(st['tray_ice'])} idle={int(st['machine_idle'])} grid={''.join(g[0] for g in grid)} "
                       f"plate={int(st['plate_ready'])}{int(st['plate_ice'])} counter={[k if k == 'p' else ''.join(sorted(k)) for _, k in st['counter']]} st={st['station_kind']} steps={len(steps)//2}\n")
            logf.flush()
        t_exec = time.time()
        if steps:
            out = cu(*steps)
            if logf:
                slow = sorted(((int(m.group(2)), m.group(1)[:40]) for m in re.finditer(r'### \[\d+\] (.*?)\s+\((\d+) ms\)', out)), reverse=True)[:3]
                logf.write(f"        exec {time.time() - t_exec:.1f}s slowest={slow}\n")
        if st['machine_idle']:
            # stir in chunks until the stir bar / label disappears (progress persists between holds)
            for _ in range(max(1, a.hold // 1500)):
                cu('key_hold -Keys 1 -Ms 1500')
                if not analyze(grab())['machine_idle']:
                    break
        else:
            time.sleep(0.05)
    print('TIMEOUT', flush=True)
    return 1


if __name__ == '__main__':
    sys.exit(main())
