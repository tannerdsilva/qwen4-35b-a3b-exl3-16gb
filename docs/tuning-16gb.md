# Fitting this model on a 16 GB card

The quant's point is that ~13 GiB of quantized weights leave room for a cache. Everything below
is measured, not estimated: each row is one container, one GPU process, read from `nvidia-smi`
after a real completion on the same CUDA path the card runs.

## Why not 1M context

The model's native window is 1,048,576 tokens, and the recipe asks for it first. It does not
fit — not because of the weights, but because **the attention cache must live in VRAM**:

- Qwen4 is hybrid: 40 layers, 10 of them full attention, 2 KV heads, head dim 256. That is
  ~28.6 KiB of KV per token measured (K+V plus the sparse-attention indexer).
- 1M tokens × 28.6 KiB ≈ **28.6 GiB** at FP16 — nearly double the card.
- `memory.sysmem_kv_cache` does **not** extend the window. It is a **second-tier prompt-reuse
  cache** handed to the Generator (`cpu_cache_size`), so it makes repeated prompts fast; it is not
  addressable context. Measured: `max_seq_len: 1048576`, `cache_size: 16384`,
  `sysmem_kv_cache: 20000` → the server reports **`n_ctx = 16384`** and allocates 20 GiB of host
  RAM it cannot use as context. TabbyAPI clamps the window to `cache_size`.

So the window is set by `cache_size` (VRAM tokens) and the only lever that widens it is
`cache_mode`, which quantizes the KV cache.

## The measured ladder

All rows: vision tower offloaded to host RAM, n-gram table streamed from disk, `sysmem_kv_cache`
4 GiB unless noted.

| Context | KV mode | VRAM loaded | VRAM after an image request | Fits 16 GB? |
|---|---:|---:|---:|---|
| 16,384 | FP16 | 14,285 MiB | — | comfortable |
| 32,768 | FP16 | 14,501 MiB | — | comfortable |
| 65,536 | FP16 | 15,437 MiB | — | yes, ~950 MiB spare |
| 65,536 | FP16 | 15,395 MiB | — | (vision off, same tier) |
| **98,304 (default)** | **Q8** | **15,277 MiB** | **15,405 MiB** | **yes, ~1 GiB spare** |
| 131,072 | Q8 | 15,737 MiB | 16,165 MiB | only without an image request |
| 163,840 | Q6 | 15,777 MiB | — | tight, and Q6 costs quality |
| 262,144 | Q4 | 16,217 MiB | — | no: 167 MiB spare on a bare card |

Two things worth knowing:

1. **KV quantisation is the only real lever.** 96K at Q8 costs about what 48K at FP16 costs.
   Q8 is the near-lossless setting; Q6/Q4 buy context at measurable quality cost.
2. **An image request spikes VRAM** even with the tower offloaded: +274 MiB at 96K, +428 MiB at
   128K. The offload keeps the tower's *weights* in pinned host RAM, but its activations still
   run on the GPU. Size the window with that spike in mind if you use images.

## The default, and when to change it

Default profile (`profiles/rtx5060-16gb.yml`): **98,304 tokens, KV at Q8, vision on and
offloaded, n-gram streamed**. 15,277 MiB loaded, 15,405 MiB after an image — about 1 GiB left for
the Windows desktop. (Repeated loads of the same config measured 15,123 and 15,277 MiB; allocator
variance is ~150 MiB, so size against the high end.)

| You want | Do this | Measured |
|---|---|---|
| More context, text only | `CONTEXT=131072` | 15,737 MiB; do not send images |
| Most context, no vision | `CONTEXT=163840` + `cache_mode: Q6` | 15,777 MiB |
| Safest fit, heavy desktop | `PROFILE=rtx5060-16gb-safe` (32K FP16, vision off) | 14,501 MiB |
| Highest KV precision | `CONTEXT=65536` + `cache_mode: FP16` | 15,437 MiB |
| Maximum context, quality be damned | `CONTEXT=262144` + `cache_mode: Q4` | 16,217 MiB — will not fit with a desktop |

```powershell
$env:CONTEXT='131072'; .\start.ps1 -Restart          # Windows
CONTEXT=131072 ./start.sh restart                     # Linux
```

`CONTEXT` rewrites `max_seq_len` and `cache_size` together. To change `cache_mode`, edit the
profile — it is one line.

## The knobs, in the order to reach for them

### 1. KV cache precision — `cache_mode`

`FP16` (default quality) / `Q8` (what the default profile uses) / `Q6` / `Q4`, or an explicit pair
like `8,8`. This is the single biggest lever: it is the difference between a 48K and a 96K window
on the same card.

### 2. Context — `CONTEXT=...`

Multiple of 256, up to 1,048,576. Both `max_seq_len` and `cache_size` move together; the window
cannot exceed `cache_size` (see above).

### 3. Vision — `vision` + `vision_offload`

| Setting | VRAM cost | Notes |
|---|---:|---|
| `vision: false` | 0 | text only; the server logs that vision is disabled |
| `vision: true, vision_offload: false` | ~1,054 MiB | tower resident in VRAM |
| **`vision: true, vision_offload: true`** (default) | 0 at load, ~+274–428 MiB per image | weights pinned in host RAM and streamed |

`sysmem_multimodal_cache` (MB, host RAM) caches encoded images so repeat turns do not re-run the
tower.

### 4. n-gram table — `ngram_ram`

The model has a 10M-row n-gram (PLE) table, 41 GB on disk in this pack.

| `ngram_ram` | RAM | Speed |
|---|---|---|
| `false` (default) | ~2.9 GiB base RSS; table read per token, cached by the OS | first tokens slower; steady state follows page cache |
| `true` | ~41 GiB | fastest; needs ≥ 64 GB RAM **and** it competes with the OS page cache |

On a 16 GB card with 64 GB of RAM, `true` is a reasonable trade if nothing else runs on the
machine.

### 5. Prompt-reuse tier — `sysmem_kv_cache`

Host RAM reserved for **reusing** KV across requests (agentic loops, repeated system prompts).
Measured effect on RSS: 4 GiB setting → 7.8 GiB container RSS; 20 GiB setting → 23.3 GiB RSS.
It does not add context. 4 GiB holds about two 96K contexts.

### 6. Recurrent state — `sysmem_recurrent_cache`, `recurrent_state_fp32`

GatedDeltaNet checkpoints live in host RAM (`sysmem_recurrent_cache`, MB). `recurrent_state_fp32`
doubles their size for no generation-level gain — leave it off.

## Reading the numbers yourself

```powershell
docker stats --no-stream --format "{{.MemUsage}}" qwen4-exl3-16gb
docker run --rm --gpus all --entrypoint nvidia-smi qwen4-exl3:cu13 --query-compute-apps=used_memory --format=csv
```

`nvidia-smi` reports the process allocation; `docker stats` reports host-side RSS. Quote both —
they answer different questions.

On GB10 (unified memory) `nvidia-smi --query-gpu=memory.total` reports `[N/A]` and `docker stats`
under-reports; on a discrete 16 GB card `nvidia-smi` is exact.

## What this card cannot do

- 1M context, at any setting that preserves quality (see above).
- 256K context beside a desktop.
- Vision **and** 128K **and** a desktop at the same time.
- Batch serving: every number here is single-stream; concurrency is untested.
