#!/usr/bin/env python3
"""Repeated warm throughput measurement for a running Qwen4-35B-A3B-EXL3-16GB server.

Runs N identical streaming completions with fixed sampling (the model card's thinking-mode
values) and reports TTFT, decode tok/s from the server's own usage block, and the spread.

Usage: bench.py [BASE_URL] [MODEL_ID] [RUNS]
"""
import json
import statistics
import sys
import time
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:5000/v1"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "Qwen4-35B-A3B-EXL3-16GB"
RUNS = int(sys.argv[3]) if len(sys.argv) > 3 else 5

PROMPT = ("Write a Python function that merges two sorted lists into one sorted list, "
          "then explain its complexity in two sentences.")
BODY = {
    "model": MODEL,
    "messages": [{"role": "user", "content": PROMPT}],
    "max_tokens": 512,
    "temperature": 1.0,
    "top_p": 0.95,
    "top_k": 20,
    "stream": True,
    "stream_options": {"include_usage": True},
}

rows = []
for i in range(RUNS):
    req = urllib.request.Request(
        BASE + "/chat/completions",
        data=json.dumps(BODY).encode(),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    ttft, usage = None, None
    with urllib.request.urlopen(req, timeout=3600) as r:
        for raw in r:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:"):
                continue
            p = line[5:].strip()
            if p == "[DONE]":
                break
            ch = json.loads(p)
            if ch.get("usage"):
                usage = ch["usage"]
            for c in ch.get("choices", []):
                d = c.get("delta") or {}
                if d.get("content") and ttft is None:
                    ttft = time.perf_counter() - t0
    wall = time.perf_counter() - t0
    u = usage or {}
    n = u.get("completion_tokens") or 0
    row = {
        "run": i,
        "ttft_s": round(ttft, 3) if ttft else None,
        "wall_s": round(wall, 2),
        "completion_tokens": n,
        "decode_tok_s": round(n / wall, 2) if n else None,
    }
    rows.append(row)
    print(json.dumps(row), flush=True)

dec = [r["decode_tok_s"] for r in rows if r["decode_tok_s"]]
print(json.dumps({
    "summary": {
        "runs": len(rows),
        "decode_tok_s_mean": round(statistics.mean(dec), 2) if dec else None,
        "decode_tok_s_min": min(dec) if dec else None,
        "decode_tok_s_max": max(dec) if dec else None,
        "ttft_s_mean": round(statistics.mean([r["ttft_s"] for r in rows if r["ttft_s"]]), 3) if dec else None,
    }
}))
