"""Non-destructive OCR & character-search test harness for Stella Sora Date UI.

SAFETY GUARANTEE:
  - NEVER clicks BTN_DATE (邀約 / デート).
  - Verifies daily date count (N/5) is unchanged before & after running.
  - Only scrolls the phone grid and clicks character portraits (which selects the
    character to preview on the right detail card without consuming a date).

Usage:
    .venv\\Scripts\\python.exe apps\\stella_sora\\test_date_search.py --dump-roster
    .venv\\Scripts\\python.exe apps\\stella_sora\\test_date_search.py --verify
    .venv\\Scripts\\python.exe apps\\stella_sora\\test_date_search.py --verify --engines oneocr,rapidocr --scales 1
"""
import argparse
import json
import re
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

import run_dates as rd  # noqa: E402

# Right-hand detail panel character name area (unobstructed on both JP and TW!)
# Verified live: JP "カナーチェ" @ (1465,121), TW "翡冷翠" @ (650,510) -> fy ~= 0.188
# On JP (794,0,1126,642): fx=0.540..0.760 -> x=1402..1650, fy=0.155..0.220 -> y=100..141
# On TW (0,390,1126,642): fx=0.540..0.702 -> x=608..790 (< JP.left=794!), fy=0.155..0.220 -> y=490..531
DETAIL_NAME_RECT_JP = (0.540, 0.155, 0.220, 0.065)
DETAIL_NAME_RECT_TW = (0.540, 0.155, 0.162, 0.065)


def ocr_rel_engine(rc, fx, fy, fw, fh, scale=1, lang="", engine="auto"):
    rstr = rc.rect_str(fx, fy, fw, fh)
    lang_arg = f" -Lang {lang}" if lang else ""
    eng_arg = f" -OcrEngine {engine}" if engine and engine != "auto" else ""
    t0 = time.perf_counter()
    out = rd.run_cu(f"ocr -Rect '{rstr}' -Scale {scale}{lang_arg}{eng_arg}")
    ms = (time.perf_counter() - t0) * 1000.0
    lines = []
    for m in re.finditer(r'"([^"]+)"\s*@\s*\((\d+),(\d+)\)', out):
        txt = re.sub(r"\s+", "", m.group(1))
        lines.append((txt, int(m.group(2)), int(m.group(3))))
    return lines, ms


def scroll_phone_step_gentle(rc, fy1=0.72, fy2=0.46, steps=35, hold_ms=300, wait_ms=400):
    """Slow drag with endpoint hold to completely eliminate kinetic/inertia fling."""
    x1, y1 = rc.pt(0.2185, fy1)
    x2, y2 = rc.pt(0.2185, fy2)
    rd.run_cu(
        f"path -Points '{x1},{y1};{x2},{y2}' -Steps {steps} -HoldAt 1 -HoldAction 'wait:{hold_ms}'",
        f"wait -Ms {wait_ms}",
    )


def scroll_phone_to_top_clean(rc, n=5):
    """Scroll back to the very top and let bounce-back settle completely."""
    x1, y1 = rc.pt(0.2185, 0.28)
    x2, y2 = rc.pt(0.2185, 0.80)
    for _ in range(n):
        rd.run_cu(f"drag -X {x1} -Y {y1} -X2 {x2} -Y2 {y2}", "wait -Ms 250")
    rd.run_cu("wait -Ms 600")


def filter_grid_names(lines, rc):
    """Extract plausible character name lines from phone grid OCR output."""
    y_min = rc.t + round(rc.h * 0.30)
    y_max = rc.t + round(rc.h * 0.86)
    out = []
    for txt, cx, cy in lines:
        if not (y_min <= cy <= y_max):
            continue
        # Skip the tiny stylized English/gibberish subtitle rows under names (mostly ASCII/P...)
        if re.match(r"^[A-Za-z0-9()]+$", txt):
            continue
        if txt.startswith(("PI", "Pl", "PG", "P心", "Pレ", "Pわ", "Pマ")):
            continue
        out.append((txt, cx, cy))
    return out


def dump_roster(jp, tw, pause_fx):
    """Scroll JP & TW slowly top-to-bottom and compare OneOCR vs RapidOCR on every page."""
    # Pause sync so JP & TW scroll independently
    rd.click_rel(jp, pause_fx, 0.025, wait_ms=300)
    try:
        for srv, rc, lang in [("JP", jp, "ja"), ("TW", tw, "")]:
            print(f"\n================ DUMP ROSTER: {srv} ================")
            scroll_phone_to_top_clean(rc)
            prev_sig = None
            seen_one = []
            seen_rap = []
            for step in range(16):
                l_one, ms_one = ocr_rel_engine(rc, 0.055, 0.22, 0.31, 0.66, scale=1, lang=lang, engine="oneocr")
                l_rap, ms_rap = ocr_rel_engine(rc, 0.055, 0.22, 0.31, 0.66, scale=1, lang=lang, engine="rapidocr")
                n_one = filter_grid_names(l_one, rc)
                n_rap = filter_grid_names(l_rap, rc)
                one_txts = [t for t, _, _ in n_one]
                rap_txts = [t for t, _, _ in n_rap]
                print(f"  [step {step:2d}] OneOCR({ms_one:4.0f}ms): {one_txts}")
                print(f"            Rapid ({ms_rap:4.0f}ms): {rap_txts}")
                if one_txts != rap_txts:
                    diff_o = [x for x in one_txts if x not in rap_txts]
                    diff_r = [x for x in rap_txts if x not in one_txts]
                    if diff_o or diff_r:
                        print(f"            >>> DIFF: only_one={diff_o} | only_rap={diff_r}")
                for t in one_txts:
                    if t not in seen_one:
                        seen_one.append(t)
                for t in rap_txts:
                    if t not in seen_rap:
                        seen_rap.append(t)
                sig = tuple(one_txts)
                if prev_sig is not None and sig == prev_sig:
                    print(f"  [step {step:2d}] Reached bottom of {srv} list!")
                    break
                prev_sig = sig
                scroll_phone_step_gentle(rc)
            print(f"\n[{srv}] Unique names OneOCR ({len(seen_one)}): {seen_one}")
            print(f"[{srv}] Unique names Rapid  ({len(seen_rap)}): {seen_rap}")
    finally:
        rd.click_rel(jp, pause_fx, 0.025, wait_ms=300)
        rd.click_rel(jp, *rd.JP_TITLE, wait_ms=250)


def read_detail_name(rc, is_jp, engine="oneocr"):
    rect = DETAIL_NAME_RECT_JP if is_jp else DETAIL_NAME_RECT_TW
    lang = "ja" if is_jp else ""
    lines, _ = ocr_rel_engine(rc, *rect, scale=1, lang=lang, engine=engine)
    return "".join(t for t, _, _ in lines)


def run_verify(jp, tw, jp_targets, tw_targets, engines, scale, pause_fx, use_norm=False):
    """Run non-destructive search + click + detail-panel verification across engines & servers."""
    c_jp_before = rd.read_date_count(jp)
    c_tw_before = rd.read_date_count(tw)
    print(f"[safety] Date count BEFORE: JP={c_jp_before}/5, TW={c_tw_before}/5")

    results = []
    rd.click_rel(jp, pause_fx, 0.025, wait_ms=300)
    try:
        for eng in engines:
            for srv, rc, lang, targets, is_jp in [
                ("JP", jp, "ja", jp_targets, True),
                ("TW", tw, "", tw_targets, False),
            ]:
                print(f"\n=== VERIFY {srv} | engine={eng} | scale={scale} | norm={use_norm} ===")
                for name in targets:
                    t0 = time.perf_counter()
                    hit = rd.find_by_ocr_on_emu(
                        rc, name, lang=lang, max_scrolls=14,
                        engine=eng, scales=(scale,), use_norm=use_norm,
                    )
                    elapsed = time.perf_counter() - t0
                    if not hit:
                        print(f"  [FAIL] {srv} {eng} '{name}': NOT FOUND ({elapsed:.1f}s)")
                        results.append(dict(srv=srv, engine=eng, name=name, found=False, selected_ok=False, detail="", sec=round(elapsed, 2)))
                        continue
                    click_x, click_y, cx, cy = hit
                    # SAFE CLICK: clicks ONLY the character portrait inside the phone grid (NEVER BTN_DATE!)
                    rd.run_cu(f"click -X {click_x} -Y {click_y}", "wait -Ms 450")
                    detail = read_detail_name(rc, is_jp=is_jp, engine=eng)
                    # Check match (use same norm_name so e.g. RapidOCR フュカ == フユカ on detail panel too)
                    clean_target = rd.norm_name(re.sub(r"[\s()（）]", "", name), lang) if use_norm else re.sub(r"[\s()（）]", "", name)
                    clean_detail = rd.norm_name(re.sub(r"[\s()（）]", "", detail), lang) if use_norm else re.sub(r"[\s()（）]", "", detail)
                    sel_ok = (clean_target in clean_detail) if clean_target else False
                    status = "PASS" if sel_ok else "MISMATCH"
                    print(f"  [{status}] {srv} {eng} '{name}' -> clicked ({click_x},{click_y}), detail='{detail}' ({elapsed:.1f}s)")
                    results.append(dict(srv=srv, engine=eng, name=name, found=True, selected_ok=sel_ok, detail=detail, sec=round(elapsed, 2)))
    finally:
        rd.click_rel(jp, pause_fx, 0.025, wait_ms=300)
        rd.click_rel(jp, *rd.JP_TITLE, wait_ms=250)

    c_jp_after = rd.read_date_count(jp)
    c_tw_after = rd.read_date_count(tw)
    print(f"\n[safety] Date count AFTER : JP={c_jp_after}/5, TW={c_tw_after}/5")
    assert c_jp_before == c_jp_after and c_tw_before == c_tw_after, "SAFETY VIOLATION: date count changed!"

    passed = sum(1 for r in results if r["found"] and r["selected_ok"])
    total = len(results)
    print(f"\nSUMMARY: {passed}/{total} PASSED")
    for eng in engines:
        for srv in ("JP", "TW"):
            sub = [r for r in results if r["engine"] == eng and r["srv"] == srv]
            ok = sum(1 for r in sub if r["found"] and r["selected_ok"])
            avg_s = sum(r["sec"] for r in sub) / max(1, len(sub))
            print(f"  {eng:8s} {srv}: {ok}/{len(sub)} passed (avg {avg_s:.2f}s/char)")
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dump-roster", action="store_true", help="scroll both servers and dump full roster via OneOCR & RapidOCR")
    ap.add_argument("--verify", action="store_true", help="run non-destructive find+select+verify test")
    ap.add_argument("--engines", default="oneocr,rapidocr")
    ap.add_argument("--scale", type=int, default=1)
    ap.add_argument("--use-norm", action="store_true", help="enable legacy _JA_NORM_TABLE normalization")
    ap.add_argument("--jp", default="", help="comma-separated JP target character names")
    ap.add_argument("--tw", default="", help="comma-separated TW target character names")
    ap.add_argument("--pause-fx", type=float, default=0.6252, help="relative X of LDPlayer sync pause button on JP titlebar")
    args = ap.parse_args()

    jp, tw = rd.get_emu_rects()
    print(f"[emu] JP=({jp.l},{jp.t}) {jp.w}x{jp.h} | TW=({tw.l},{tw.t}) {tw.w}x{tw.h}")
    rd.click_rel(jp, *rd.JP_TITLE, wait_ms=250)

    if args.dump_roster:
        dump_roster(jp, tw, pause_fx=args.pause_fx)
        return

    if args.verify:
        jp_targets = [s.strip() for s in args.jp.split(",") if s.strip()]
        tw_targets = [s.strip() for s in args.tw.split(",") if s.strip()]
        engines = [s.strip() for s in args.engines.split(",") if s.strip()]
        res = run_verify(jp, tw, jp_targets, tw_targets, engines, args.scale, args.pause_fx, use_norm=args.use_norm)
        out_path = HERE.parent.parent / "state" / "stella_ocr_test_results.json"
        out_path.write_text(json.dumps(res, ensure_ascii=False, indent=2), encoding="utf-8")
        print(f"Saved detailed results to {out_path}")
        if not all(r["found"] and r["selected_ok"] for r in res):
            sys.exit(1)


if __name__ == "__main__":
    main()
