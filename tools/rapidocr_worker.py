#!/usr/bin/env python3
"""
Persistent local open-source neural OCR worker (RapidOCR / PP-OCR ONNX) for computer_use_skill.
Returns both text and pixel bounding boxes so `ocr`, `click_text`, and `wait_for -Condition ocr`
can locate and click exact on-screen coordinates.

Protocol (UTF-8 JSON lines over stdin/stdout):
  Startup -> stdout: {"ready": true, "engine": "rapidocr", "lang": "zh-hant"}
                     or {"ready": false, "error": "..."}
  Request -> stdin : {"path": "<abs_image_path>"}   (or {"cmd": "quit"})
  Reply   -> stdout: {"lines": [{"text": "...", "l": 0, "t": 0, "r": 10, "b": 10}, ...]}
                     or {"error": "..."}
"""

import argparse
import base64
import io
import json
import sys


def _init_engine(lang_tag: str):
    lang = (lang_tag or "zh-hant").strip().lower()
    # 1) Prefer modern multi-language `rapidocr` package
    try:
        from rapidocr import RapidOCR, LangRec  # type: ignore

        lang_map = {
            "ja": LangRec.JAPAN,
            "jp": LangRec.JAPAN,
            "zh-hant": LangRec.CHINESE_CHT,
            "zh-tw": LangRec.CHINESE_CHT,
            "zh-hk": LangRec.CHINESE_CHT,
            "zh": LangRec.CH,
            "en": LangRec.EN,
            "ko": LangRec.KOREAN,
        }
        rec_lang = LangRec.CHINESE_CHT
        for prefix, val in lang_map.items():
            if lang == prefix or lang.startswith(prefix + "-"):
                rec_lang = val
                break

        engine = RapidOCR(params={
            "Rec.lang_type": rec_lang,
            "Global.use_cls": False,
            "Global.log_level": "error",
            "Det.limit_type": "max",
            "Det.limit_side_len": 1280,
            "EngineConfig.onnxruntime.intra_op_num_threads": 4,
        })
        return ("rapidocr", engine)
    except Exception as e_new:
        # 2) Fallback to legacy `rapidocr_onnxruntime`
        try:
            from rapidocr_onnxruntime import RapidOCR as LegacyRapidOCR  # type: ignore

            engine = LegacyRapidOCR(use_cls=False)
            return ("rapidocr_onnxruntime", engine)
        except Exception as e_old:
            raise RuntimeError(
                f"RapidOCR not installed (pip install rapidocr onnxruntime pillow): {e_new} / {e_old}"
            )


def _box_to_rect(box):
    xs = [float(pt[0]) for pt in box]
    ys = [float(pt[1]) for pt in box]
    return int(round(min(xs))), int(round(min(ys))), int(round(max(xs))), int(round(max(ys)))


def _run_ocr(kind: str, engine, path: str):
    items = []
    if kind == "rapidocr":
        res = engine(path)
        if not res or not getattr(res, "txts", None):
            return []
        txts = list(res.txts)
        boxes = getattr(res, "boxes", None)
        if boxes is not None and len(boxes) == len(txts):
            for box, txt in zip(boxes, txts):
                t = (txt or "").strip()
                if not t:
                    continue
                l, top, r, b = _box_to_rect(box)
                items.append({"text": t, "l": l, "t": top, "r": r, "b": b})
    else:
        res, _ = engine(path)
        if not res:
            return []
        for entry in res:
            box, txt = entry[0], entry[1]
            t = (txt or "").strip()
            if not t:
                continue
            l, top, r, b = _box_to_rect(box)
            items.append({"text": t, "l": l, "t": top, "r": r, "b": b})

    items.sort(key=lambda it: (round(((it["t"] + it["b"]) * 0.5) / 12.0), it["l"]))
    return items


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--lang", default="zh-hant", help="Language tag (zh-hant, ja, zh, en, ko)")
    args = parser.parse_args()

    try:
        sys.stdout.reconfigure(encoding="utf-8", line_buffering=True)
        sys.stdin.reconfigure(encoding="utf-8")
    except Exception:
        pass

    try:
        kind, engine = _init_engine(args.lang)
    except Exception as exc:
        print(json.dumps({"ready": False, "error": str(exc)}, ensure_ascii=False), flush=True)
        return 1

    print(
        json.dumps({"ready": True, "engine": kind, "lang": args.lang}, ensure_ascii=False),
        flush=True,
    )

    for raw in sys.stdin:
        raw = raw.lstrip("\ufeff").strip()
        if not raw:
            continue
        try:
            req = json.loads(raw)
        except Exception as exc:
            print(json.dumps({"error": f"bad json: {exc}"}, ensure_ascii=False), flush=True)
            continue

        if req.get("cmd") == "quit":
            break

        img_input = None
        png_b64 = req.get("png_b64", "")
        if png_b64:
            try:
                from PIL import Image
                import numpy as np
                raw_bytes = base64.b64decode(png_b64)
                img_input = np.array(Image.open(io.BytesIO(raw_bytes)).convert("RGB"))[:, :, ::-1].copy()
            except Exception as exc:
                print(json.dumps({"error": f"bad png_b64: {exc}"}, ensure_ascii=False), flush=True)
                continue
        else:
            path = req.get("path", "")
            if not path:
                print(json.dumps({"lines": []}, ensure_ascii=False), flush=True)
                continue
            img_input = path

        try:
            lines = _run_ocr(kind, engine, img_input)
            print(json.dumps({"lines": lines}, ensure_ascii=False), flush=True)
        except Exception as exc:
            print(json.dumps({"error": str(exc)}, ensure_ascii=False), flush=True)

    return 0


if __name__ == "__main__":
    sys.exit(main())
