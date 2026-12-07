#!/usr/bin/env python3
"""Vision check: send a two-colour PNG and ask what is on each side.

Generates the image with the standard library only (no PIL), so it runs anywhere — inside the
container, on the node, or on a laptop.

Usage: vision_test.py [BASE_URL] [MODEL_ID]
"""
import base64
import json
import struct
import sys
import zlib

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:5000/v1"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "Qwen4-35B-A3B-EXL3-16GB"


def png_two_colour(w=96, h=96, left=(220, 30, 30), right=(30, 60, 220)):
    """A PNG whose left half is `left` and right half is `right`."""
    raw = b""
    for _ in range(h):
        row = b"\x00"  # filter type 0
        for x in range(w):
            row += bytes(left if x < w // 2 else right)
        raw += row

    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF))

    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)  # 8-bit RGB
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr)
            + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def main():
    data_url = "data:image/png;base64," + base64.b64encode(png_two_colour()).decode()
    body = {
        "model": MODEL,
        "messages": [{
            "role": "user",
            "content": [
                {"type": "image_url", "image_url": {"url": data_url}},
                {"type": "text", "text": "This image is split into a left half and a right half. "
                                         "Name the colour of each half, left then right, in three words."},
            ],
        }],
        "max_tokens": 256,
        "temperature": 0.7,
        "top_p": 0.80,
        "top_k": 20,
        "reasoning_effort": "off",
    }
    import urllib.request
    req = urllib.request.Request(
        BASE + "/chat/completions", data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=1800) as r:
        out = json.load(r)
    msg = out["choices"][0]["message"]
    answer = (msg.get("content") or "").strip()
    ok = ("red" in answer.lower()) and ("blue" in answer.lower())
    print(json.dumps({
        "ok": ok,
        "answer": answer[:200],
        "usage": out.get("usage", {}).get("prompt_tokens"),
        "finish_reason": out["choices"][0].get("finish_reason"),
    }, indent=1))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
