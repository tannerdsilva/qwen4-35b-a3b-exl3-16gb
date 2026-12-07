# Qwen4-35B-A3B-EXL3-16GB — Docker serving recipe

Serve **Mia's AI Lab's** [`Qwen4-35B-A3B-EXL3-16GB`](https://huggingface.co/Mia-AiLab/Qwen4-35B-A3B-EXL3-16GB)
— a 2.67 bpw EXL3 quant of Qwen's 35B-A3B (MoE + vision + 1M-token window) — on a **single 16 GB
NVIDIA card** or a **DGX Spark**, through an **OpenAI-compatible API**, with tool calling and
thinking on or off.

The pack is EXL3-encoded everywhere, including the hyper-connection projections, so it needs an
ExLlamaV3 revision that can load those; that revision (dev `a36906ac`) has no aarch64 or Windows
wheels, so this recipe **builds the engine from source inside the image**. Nothing but Docker is
required on the host — no Python, no Visual Studio, no CUDA toolkit, no git.

```text
Windows 11 + RTX 5060 16 GB          DGX Spark (GB10)
  .\quickstart.ps1                     ./scripts/prepare.sh && ./start.sh
        │                                        │
        └────────────► Docker image qwen4-exl3:cu13 (sm_120 + sm_121) ◄────────┘
                                   │
                    ExLlamaV3 ── TabbyAPI, port 5000
                                   │
                 http://127.0.0.1:5000/v1 · model id Qwen4-35B-A3B-EXL3-16GB
```

## What you get

| | |
|---|---|
| API | OpenAI-compatible `/v1/chat/completions`, `/v1/models`, streaming, `/v1/responses`, Anthropic `/v1/messages`, web UI at `/ui/` |
| Model id | `Qwen4-35B-A3B-EXL3-16GB` |
| Thinking | on by default at `reasoning_effort: high`; `off` disables it; `low`/`xhigh` also accepted. The trace comes back in `reasoning_content`, the answer in `content` |
| Tool calls | native, parsed with `qwen3_coder` (Qwen4's documented format); `finish_reason: "tool_calls"` |
| Sampling | the model card's thinking-mode defaults: T=1.0, top_p=0.95, top_k=20, min_p=0, presence=0, repetition=1.0. Non-thinking preset (T=0.7, top_p=0.80, presence=1.5) also shipped |
| Context | 96K on the 16 GB profile (KV cache at Q8) — 3× the old default; 1M on the DGX Spark profile (the model's native window). 1M on 16 GB is not possible: the attention cache must live in VRAM — see [docs/tuning-16gb.md](docs/tuning-16gb.md) |
| Vision | on, with the tower's weights pinned in host RAM and streamed per image (`vision_offload`), so it costs no VRAM at load |

## Requirements

| | Minimum | Notes |
|---|---|---|
| GPU | **16 GB NVIDIA, sm_120** (RTX 5060 Ti 16 GB, RTX 5070, RTX 5080/5090, RTX PRO Blackwell) | measured footprint: 15,277 MiB at 96K context with vision offloaded, 15,405 MiB after an image — see [docs/tuning-16gb.md](docs/tuning-16gb.md) |
| Docker | Docker Desktop with the **WSL 2 backend** (Windows) or any Docker Engine (Linux) | GPU containers need the NVIDIA driver; Docker Desktop 4.30+ recommended |
| Disk | ~120 GB free while building | 56 GB model + ~26 GB image + build cache |
| RAM | 32 GB | the model streams its 41 GB n-gram table from disk; 64 GB lets the page cache hold more of it |

A DGX Spark works unchanged: `PROFILE=dgx-spark` (1M window, vision on, n-gram table held in RAM).

## Quickstart — Windows

Prerequisites: Windows 10 22H2 / 11, an NVIDIA driver for the card (the normal desktop driver is
fine), Docker Desktop installed with **"Use the WSL 2 based engine"** enabled, and hardware
virtualization on in BIOS.

```powershell
cd qwen4-35b-a3b-exl3-16gb
.\quickstart.ps1
```

It runs the environment check, fetches the pinned engine + server, builds the image
(10-30 min, compiles the CUDA extension), downloads the model (56 GB), starts the server, and
runs the five-check verification. Stop it with `.\stop.ps1`. See
[docs/windows-quickstart.md](docs/windows-quickstart.md) for the step-by-step version and the
Docker Desktop settings that matter.

If PowerShell blocks the scripts:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

## Quickstart — Linux / DGX Spark

```bash
./scripts/prepare.sh          # build image + download model
./start.sh                    # serve (16 GB profile)
PROFILE=dgx-spark ./start.sh  # serve on a DGX Spark: 1M window, vision on
./stop.sh
```

## Measured numbers

Footprints below are **one container, one GPU process**, read from `nvidia-smi` after a real
completion (DGX Spark GPU, same CUDA path and same code the 16 GB card runs):

| Profile | Context | KV | Vision | n-gram table | VRAM | Container RSS |
|---|---:|---|---|---|---:|---:|
| **rtx5060-16gb (default)** | **98,304** | **Q8** | **on, offloaded** | streamed from disk | **15,277 MiB** · 15,405 after an image | 7.8 GiB |
| rtx5060-16gb | 131,072 | Q8 | on, offloaded | streamed from disk | 15,737 MiB · 16,165 after an image | 7.8 GiB |
| rtx5060-16gb-safe | 32,768 | FP16 | off | streamed from disk | 14,501 MiB | 2.8 GiB |
| dgx-spark | 1,048,576 | FP16 | on | held in RAM | 38,301 MiB | 41.4 GiB |

The 1M row is the DGX Spark, whose 122 GiB pool holds a 28.6 GiB attention cache. On a 16 GB card
the window is clamped to `cache_size`; `memory.sysmem_kv_cache` is a prompt-reuse tier, not context
(measured: asking for 1M with a 20 GiB host tier still reports `n_ctx 16384`).

Serving, measured on a DGX Spark GB10 (122 GiB unified, 273 GB/s) with the 1M profile:

| | |
|---|---|
| Model load | **41.6 s** |
| Decode, 5 × 512 tokens | **62.15 tok/s** mean (62.04 – 62.22) |
| Prefill | **2,255.9 tok/s** on an 18,160-token prompt |
| First answer token | 4.0 – 6.7 s (mean 5.42 s) — includes the thinking trace |
| Long-context needle | recovered exactly from an 18,160-token prompt |
| Tool call | `finish_reason: "tool_calls"`, arguments exact |
| `reasoning_effort: "off"` | zero reasoning characters, answer in `content` |

The **shipped 16 GB profile** (96K, Q8, vision offloaded), same GPU, driven through the recipe's
own `start.sh` and `scripts/`:

| | |
|---|---|
| `start.sh` smoke test | `reply: qwen4 ready`, exit 0 |
| `verify.py` (5 checks) | all pass; `n_ctx 98,304`; **60.95 tok/s** streamed decode |
| `needle_test.py` at 64K | 72,596-token prompt, **2,901.5 tok/s** prefill, 25.0 s, needle recovered exactly |
| `vision_test.py` | image answered **"Red, Blue"** with the tower in host RAM; VRAM 15,277 → 15,405 MiB |

**No 16 GB card was measured here.** The VRAM column is real, so the fit is real, but decode
speed on an RTX 5060 is unmeasured: the engine is bandwidth-bound, and the card's memory
bandwidth exceeds the GB10's 273 GB/s, so expect at least the figure above — treat that as an
expectation, not a measurement.

## Configuration

Everything is an environment variable or a line in `.env` (copy `.env.example`). Precedence:
environment > `.env` > defaults.

| Variable | Default | Meaning |
|---|---|---|
| `PROFILE` | `rtx5060-16gb` | `rtx5060-16gb` (96K, Q8, vision offloaded), `rtx5060-16gb-safe` (32K, FP16, vision off), `dgx-spark` (1M), or a path to your own TabbyAPI yml |
| `CONTEXT` | `98304` | Overrides `max_seq_len` and `cache_size`, e.g. `131072`, `65536`. Multiple of 256, max 1048576 |
| `VISION` | `1` | `1` keeps vision on (tower in host RAM); `0` turns it off entirely |
| `PORT` | `5000` | Host port for the API |
| `MODELS_DIR` | `./models` | Where the 56 GB model lives |
| `API_HOST` | `0.0.0.0` | In-container bind. Keep it: the launcher publishes with `-p`, and Docker forwards to the container over IPv4 |
| `IMAGE` / `CONTAINER` | `qwen4-exl3:cu13` / `qwen4-exl3-16gb` | Docker names |
| `TORCH_CUDA_ARCH_LIST` | `12.0;12.1` | Build targets. `12.0` = RTX 50-series, `12.1` = DGX Spark. Narrow it to halve the build |
| `WAIT_TIMEOUT` | `1800` | Seconds to wait for the load |

Profiles live in `profiles/`: `rtx5060-16gb.yml` (96K, KV at Q8, vision on and offloaded, n-gram
streamed — the default), `rtx5060-16gb-safe.yml` (32K, FP16 KV, vision off — when something else
holds VRAM), and `dgx-spark.yml` (1M, vision on, n-gram in RAM). All are documented TabbyAPI
configs — edit them, or override with `CONTEXT` / `VISION`.

## Using it

```python
from openai import OpenAI

client = OpenAI(base_url="http://127.0.0.1:5000/v1", api_key="none")
r = client.chat.completions.create(
    model="Qwen4-35B-A3B-EXL3-16GB",
    messages=[{"role": "user", "content": "Explain EXL3 quantization in two sentences."}],
)
print(r.choices[0].message.content)
```

Thinking off (non-thinking sampling from the model card):

```python
r = client.chat.completions.create(
    model="Qwen4-35B-A3B-EXL3-16GB",
    messages=[{"role": "user", "content": "Reply with exactly: ok"}],
    temperature=0.7, top_p=0.80, top_k=20, presence_penalty=1.5,
    extra_body={"reasoning_effort": "off"},
)
```

Tools: send `tools` and `tool_choice: "auto"` as with any OpenAI endpoint; the model emits
`<tool_call><function=…><parameter=…>` and TabbyAPI parses it into `tool_calls`.

## Repository layout

```text
qwen4-35b-a3b-exl3-16gb/
├── quickstart.ps1            Windows: check → build → download → start → verify
├── start.ps1 / stop.ps1      Windows launchers (start.ps1 -DryRun, -Restart)
├── start.sh / stop.sh        Linux launchers (DRY_RUN=1 ./start.sh)
├── scripts/
│   ├── common.ps1            Windows settings + helpers (dot-sourced)
│   ├── config.sh             Linux settings + helpers (sourced)
│   ├── prepare.ps1/.sh       fetch pinned sources, build image, download model
│   ├── doctor.ps1            Windows environment check (PASS/WARN/FAIL)
│   ├── verify.py             five serving checks, stdlib only
│   ├── needle_test.py        long-context retrieval check
│   ├── vision_test.py        image check (generates its own PNG)
│   └── bench.py              repeated warm decode measurement
├── docker/Dockerfile         the image: exllamav3 dev + TabbyAPI on NGC PyTorch 26.07
├── profiles/
│   ├── rtx5060-16gb.yml      96K, KV at Q8, vision offloaded — the default
│   ├── rtx5060-16gb-safe.yml 32K, FP16 KV, vision off — when something else holds VRAM
│   ├── dgx-spark.yml         1M, vision on, n-gram in RAM
│   └── sampler_overrides/    model-card sampling presets (thinking / non-thinking)
├── docs/
│   ├── windows-quickstart.md step-by-step Windows setup
│   ├── tuning-16gb.md        the measured knobs: context, vision, cache, n-gram
│   └── troubleshooting.md    every failure seen while building this
├── LICENSE                   MIT (the recipe only)
├── NOTICE                    component licenses — TabbyAPI is AGPL-3.0
└── CREDITS.md                who wrote what
```

## Verify and benchmark

```powershell
# Windows — runs inside the container, no host Python needed
docker cp scripts/verify.py qwen4-exl3-16gb:/tmp/verify.py
docker exec qwen4-exl3-16gb python3 /tmp/verify.py http://127.0.0.1:5000/v1 Qwen4-35B-A3B-EXL3-16GB /tmp/verify.json
```

```bash
# Linux
python3 scripts/verify.py http://127.0.0.1:5000/v1
python3 scripts/bench.py  http://127.0.0.1:5000/v1 Qwen4-35B-A3B-EXL3-16GB 5
```

## What has been verified, and where

| Claim | How it was checked |
|---|---|
| The pack loads on ExLlamaV3 at the pinned dev commit | Model loaded in 41.2 s and served real completions on a DGX Spark |
| The Dockerfile builds for **sm_120 + sm_121** | `docker build --build-arg TORCH_CUDA_ARCH_LIST="12.0;12.1"` completed; both CUDA targets compiled |
| 16 GB VRAM fit | Seven configurations loaded and answered, VRAM read from `nvidia-smi` (ladder in [docs/tuning-16gb.md](docs/tuning-16gb.md)), including the image-request peak |
| `start.sh` / `stop.sh` / `prepare.sh` | Ran end-to-end on Linux: image check, GPU check, port publish, readiness wait, smoke test, `CONTEXT=` override, `stop.sh` |
| The shipped default profile | `n_ctx 98,304`, 15,277 MiB loaded, 15,405 MiB after an image, 60.95 tok/s decode |
| `verify.py` | Ran against the running server: all five checks passed |
| `needle_test.py` | 72,596-token prompt answered exactly at 2,901.5 tok/s prefill |
| `vision_test.py` | Image answered "Red, Blue" with the tower offloaded to host RAM |
| PowerShell scripts | All six parse under PowerShell 7.5; the config machinery (`Get-EffectiveConfig`, `Assert-Config`) was executed and produced the expected YAML; `doctor.ps1` ran to a full report |
| API reachable over IPv6 | `http://[<ula>]:5010/v1/models` answered through the published port |

Not verified: an x86_64 build on a Windows machine with the card — no such machine was available.
The arch-specific parts of the build are the CUDA target list (compiled above); pip resolution
inside `nvcr.io/nvidia/pytorch` is the same on both architectures.

## Honest limits

- **The window stops at 96K on 16 GB.** 1M does not fit: the attention cache must be in VRAM
  (~28.6 GiB at FP16) and the host-RAM tier is a prompt-reuse cache, not context. 128K fits only
  if you never send an image; 256K/Q4 measured 16,217 MiB and does not fit beside a desktop. The
  full measured ladder is in [docs/tuning-16gb.md](docs/tuning-16gb.md).
- **No quality evaluation.** The KL / top-1 figures belong to Mia's AI Lab; nothing here
  reproduces them. This recipe proves the checkpoint loads and serves on this engine, not that it
  matches BF16.
- **The x86_64 build is unverified** (see the table above). If it fails on your machine, the build
  log plus `docs/troubleshooting.md` is the fastest path to a fix.
- **All figures are single-stream** (concurrency 1). No batching or multi-user numbers exist.
- **TabbyAPI is AGPL-3.0.** Running the image is fine; redistributing the built image carries the
  AGPL's source obligations. This repo ships recipes, never an image.

## License

Recipe: MIT (`LICENSE`). Components keep their own licenses — see `NOTICE` and `CREDITS.md`.
