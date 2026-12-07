#!/usr/bin/env python3
"""Long-context needle test: hide a fact mid-document and ask for it back.

Proves the served window is real at the configured max_seq_len — a server that merely reports
a large n_ctx still has to answer correctly from a long prompt.

Usage: needle_test.py [BASE_URL] [MODEL_ID] [TARGET_TOKENS]
"""
import json
import sys
import time
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:5000/v1"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "Qwen4-35B-A3B-EXL3-16GB"
TARGET_TOKENS = int(sys.argv[3]) if len(sys.argv) > 3 else 65536

NEEDLE = "The vault combination is 4815-9027-3361."
FILLER = (
    "The maintenance crew rotated the coolant lines again this week, logging every valve "
    "and pressure reading in the shared workbook so the next shift could follow the same order. "
)

reps = max(1, TARGET_TOKENS // 28)
doc = FILLER * (reps // 2) + NEEDLE + " " + FILLER * (reps // 2)

body = {
    "model": MODEL,
    "messages": [{"role": "user",
                  "content": doc + "\n\nWhat is the vault combination? Answer with just the number."}],
    "max_tokens": 64,
    "temperature": 0.7,
    "top_p": 0.80,
    "top_k": 20,
    "presence_penalty": 1.5,
    "reasoning_effort": "off",
}
req = urllib.request.Request(
    BASE + "/chat/completions", data=json.dumps(body).encode(),
    headers={"Content-Type": "application/json"},
)
t0 = time.perf_counter()
with urllib.request.urlopen(req, timeout=7200) as r:
    out = json.load(r)
wall = time.perf_counter() - t0
u = out.get("usage", {})
msg = out["choices"][0]["message"]
answer = (msg.get("content") or "").strip()
ok = "4815-9027-3361" in answer
print(json.dumps({
    "target_tokens": TARGET_TOKENS,
    "prompt_tokens": u.get("prompt_tokens"),
    "prefill_s": u.get("prompt_time"),
    "prefill_tok_s": round(u["prompt_tokens"] / u["prompt_time"], 1) if u.get("prompt_time") else None,
    "wall_s": round(wall, 1),
    "answer": answer[:120],
    "needle_recovered": ok,
}, indent=1))
sys.exit(0 if ok else 1)
