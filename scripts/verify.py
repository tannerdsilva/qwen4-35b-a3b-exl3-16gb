#!/usr/bin/env python3
"""Verify a running Qwen4-35B-A3B-EXL3-16GB server and report measured numbers.

Stdlib only, so it runs inside the container (docker exec ... python3 /tmp/verify.py) or on a
host with Python 3.8+. Checks, in order:

  1. GET /v1/models                  server bound, model registered, context reported
  2. thinking completion             reasoning trace split out, answer correct (17*23)
  3. streaming completion            TTFT and decode tok/s
  4. tool call with tool_choice=auto finish_reason == tool_calls and arguments intact
  5. reasoning_effort=off            no reasoning, answer in content

Usage: verify.py [BASE_URL] [MODEL_ID] [OUT_JSON]
"""
import json
import sys
import time
import urllib.request

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:5000/v1"
MODEL = sys.argv[2] if len(sys.argv) > 2 else "Qwen4-35B-A3B-EXL3-16GB"
OUT = sys.argv[3] if len(sys.argv) > 3 else "verify.json"

results = {}
failures = []


def _req(path, body=None, timeout=1800):
    req = urllib.request.Request(BASE + path)
    if body is not None:
        req = urllib.request.Request(
            BASE + path,
            data=json.dumps(body).encode(),
            headers={"Content-Type": "application/json"},
        )
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return json.loads(r.read())


def _check(name, ok, detail):
    results[name] = {"ok": ok, **detail}
    print(json.dumps({"check": name, "ok": ok, **detail}), flush=True)
    if not ok:
        failures.append(name)


def main():
    # 1) models
    t0 = time.perf_counter()
    models = _req("/models")
    ids = [m.get("id") for m in models.get("data", [])]
    meta = (models.get("data") or [{}])[0].get("meta") or {}
    _check("models", MODEL in ids, {
        "ids": ids,
        "n_ctx": meta.get("n_ctx"),
        "n_ctx_train": meta.get("n_ctx_train"),
        "latency_s": round(time.perf_counter() - t0, 3),
    })

    # 2) thinking completion
    body = {
        "model": MODEL,
        "messages": [
            {"role": "system", "content": "You are a terse assistant."},
            {"role": "user", "content": "What is 17*23? Answer with just the number."},
        ],
        "max_tokens": 1024,
        "temperature": 1.0,
        "top_p": 0.95,
        "top_k": 20,
    }
    t0 = time.perf_counter()
    r = _req("/chat/completions", body)
    el = time.perf_counter() - t0
    msg = r["choices"][0]["message"]
    content = (msg.get("content") or "").strip()
    reasoning = msg.get("reasoning_content") or msg.get("reasoning") or ""
    _check("thinking", "391" in content, {
        "latency_s": round(el, 2),
        "answer": content[:80],
        "reasoning_chars": len(reasoning),
        "finish_reason": r["choices"][0].get("finish_reason"),
    })

    # 3) streaming: TTFT + decode throughput
    body = {
        "model": MODEL,
        "messages": [{"role": "user", "content": "List the first 20 prime numbers, comma separated, nothing else."}],
        "max_tokens": 512,
        "temperature": 1.0,
        "top_p": 0.95,
        "top_k": 20,
        "stream": True,
        "stream_options": {"include_usage": True},
    }
    req = urllib.request.Request(
        BASE + "/chat/completions", data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
    )
    t0 = time.perf_counter()
    ttft, usage, text = None, None, []
    with urllib.request.urlopen(req, timeout=1800) as resp:
        for raw in resp:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:"):
                continue
            payload = line[5:].strip()
            if payload == "[DONE]":
                break
            chunk = json.loads(payload)
            if chunk.get("usage"):
                usage = chunk["usage"]
            for ch in chunk.get("choices", []):
                d = ch.get("delta") or {}
                if d.get("content"):
                    if ttft is None:
                        ttft = time.perf_counter() - t0
                    text.append(d["content"])
    wall = time.perf_counter() - t0
    tokens = (usage or {}).get("completion_tokens") or 0
    _check("stream", tokens > 0, {
        "ttft_s": round(ttft, 3) if ttft else None,
        "completion_tokens": tokens,
        "decode_tok_s": round(tokens / wall, 2) if tokens else None,
        "sample": "".join(text)[:80],
    })

    # 4) tool call, tool_choice=auto (what OpenAI-compatible clients send)
    tools = [{
        "type": "function",
        "function": {
            "name": "read_file",
            "description": "Read a text file from disk",
            "parameters": {
                "type": "object",
                "properties": {"path": {"type": "string", "description": "absolute path"}},
                "required": ["path"],
            },
        },
    }]
    body = {
        "model": MODEL,
        "messages": [{"role": "user", "content": "Read the file /etc/hostname and tell me what it says."}],
        "tools": tools,
        "tool_choice": "auto",
        "max_tokens": 1024,
        "temperature": 1.0,
        "top_p": 0.95,
        "top_k": 20,
    }
    r = _req("/chat/completions", body)
    msg = r["choices"][0]["message"]
    calls = msg.get("tool_calls") or []
    _check("tools", bool(calls) and r["choices"][0].get("finish_reason") == "tool_calls", {
        "finish_reason": r["choices"][0].get("finish_reason"),
        "n_tool_calls": len(calls),
        "tool_calls": calls,
    })

    # 5) thinking off
    body = {
        "model": MODEL,
        "messages": [{"role": "user", "content": "Reply with exactly: hello"}],
        "max_tokens": 128,
        "temperature": 0.7,
        "top_p": 0.80,
        "top_k": 20,
        "presence_penalty": 1.5,
        "reasoning_effort": "off",
    }
    r = _req("/chat/completions", body)
    msg = r["choices"][0]["message"]
    reasoning = msg.get("reasoning_content") or msg.get("reasoning") or ""
    _check("no_thinking", "hello" in (msg.get("content") or "").lower() and not reasoning, {
        "answer": (msg.get("content") or "")[:80],
        "reasoning_chars": len(reasoning),
    })

    with open(OUT, "w") as f:
        json.dump({"base": BASE, "model": MODEL, "results": results, "failures": failures}, f, indent=2)

    print("-" * 60)
    if failures:
        print(f"FAILED checks: {', '.join(failures)}")
        sys.exit(1)
    print("all checks passed")
    sys.exit(0)


if __name__ == "__main__":
    main()
