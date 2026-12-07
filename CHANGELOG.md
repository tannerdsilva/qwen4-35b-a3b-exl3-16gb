# Changelog

## 1.1.0 — 2026-12-07

16 GB card first. The default profile is now the maximum that card can serve with vision on.

- **Default profile**: 98,304-token window with the KV cache quantized to Q8, vision **on** with
  `vision_offload` (tower weights pinned in host RAM, streamed per image), n-gram table streamed
  from disk. Measured: 15,277 MiB of VRAM loaded, 15,405 MiB after an image request (repeats vary by ~150 MiB), 7.8 GiB
  container RSS, 60.95 tok/s decode, 2,901.5 tok/s prefill on a 72,596-token prompt.
- **1M context on 16 GB is documented as impossible**, with the measurement that proves it: the
  window is clamped to `cache_size` (VRAM tokens), and `memory.sysmem_kv_cache` is a prompt-reuse
  tier, not addressable context. Asking for 1M with a 20 GiB host tier reports `n_ctx 16384`.
- New `rtx5060-16gb-safe.yml` (32K, FP16 KV, vision off) for cards sharing VRAM with other work.
- New `scripts/needle_test.py` (long-context retrieval) and `scripts/vision_test.py` (image check
  that generates its own PNG) — both exercised on the default profile.
- Measured ladder for 16 GB: 16K/14,285 · 32K/14,501 · 64K/15,437 · 96K-Q8/15,277 ·
  128K-Q8/15,737 (16,165 with an image) · 160K-Q6/15,777 · 256K-Q4/16,217 MiB.

## 1.0.0 — 2026-12-07

First release.

- Docker recipe for `Mia-AiLab/Qwen4-35B-A3B-EXL3-16GB` @ `550992c5`, served by
  ExLlamaV3 (dev `a36906ac`) + TabbyAPI (`5a9afb16`) on `nvcr.io/nvidia/pytorch:26.07-py3`,
  built for `sm_120` (RTX 50-series, 16 GB) and `sm_121` (DGX Spark GB10).
- Windows path: `quickstart.ps1`, `start.ps1`, `stop.ps1`, `scripts/prepare.ps1`,
  `scripts/doctor.ps1`. Fetches pinned sources as commit tarballs — no git, no Visual Studio,
  no CUDA toolkit on the host.
- Linux path: `start.sh`, `stop.sh`, `scripts/prepare.sh`.
- Two profiles: `rtx5060-16gb` (32K window, vision off, n-gram table streamed from disk) and
  `dgx-spark` (1M window, vision on, n-gram table in RAM).
- Measured footprints on a DGX Spark GPU (identical CUDA path), single container each:
  16K 14,285 MiB · 32K 14,501 MiB · 32K + vision 15,555 MiB · 64K 15,395 MiB of VRAM;
  ~2.9 GiB container RSS with the n-gram table streamed from disk.
- Measured serving, DGX Spark GB10 with the 1M profile: 41.6 s load, 62.15 tok/s decode
  (5 × 512 tokens), 2,255.9 tok/s prefill on an 18,160-token prompt, needle recovered.
- `scripts/verify.py` — five checks (models, thinking, streaming, tool call, thinking off).
  `scripts/bench.py` — repeated warm decode measurement.
