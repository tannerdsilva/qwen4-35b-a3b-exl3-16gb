# Windows quickstart — RTX 5060 16 GB

Step by step, with the settings that actually matter. Total time on a fresh machine:
about 15 minutes of attention, 40–90 minutes of downloading and compiling.

## 1. Prerequisites

| Check | How |
|---|---|
| Windows 10 22H2 or 11 | `winver` |
| NVIDIA driver installed | `nvidia-smi` shows the card and driver version |
| Virtualization on | Task Manager → Performance → CPU → "Virtualization: Enabled" |
| WSL 2 installed | `wsl --status` |

Install **Docker Desktop** ([download](https://www.docker.com/products/docker-desktop/)). In
Settings:

- **General** → "Use the WSL 2 based engine" ✅
- **Resources → WSL integration** → your default distro ✅
- **Resources → Advanced** → give Docker at least **8 GB** of memory (16 GB if the machine has 64 GB
  or more; the model's page cache benefits from it)

Docker Desktop passes the GPU into containers automatically once the NVIDIA driver is present —
you do **not** need to install CUDA or the NVIDIA Container Toolkit on Windows.

Verify GPU access before building anything:

```powershell
docker run --rm --gpus all nvidia/cuda:13.0-base nvidia-smi -L
```

Expected: one line naming your GPU. If this fails, fix it first — nothing else will work.

## 2. Get this recipe

Download the folder (or `git clone`) so you have `qwen4-35b-a3b-exl3-16gb\` somewhere with
**~120 GB free** on that drive (56 GB model + ~26 GB image + build cache).

Place the model next to the recipe (the default), or point `MODELS_DIR` elsewhere:

```powershell
# optional: put 56 GB of weights on a bigger drive
$env:MODELS_DIR = 'D:\models'
```

## 3. Run it

```powershell
cd qwen4-35b-a3b-exl3-16gb
.\quickstart.ps1
```

What happens, in order:

1. **Environment check** (`scripts/doctor.ps1`) — OS, RAM, Docker, GPU visibility, compute
   capability, disk space, port. Fixes anything marked `FAIL` before the long steps.
2. **Image build** — fetches `exllamav3` (pinned) and `tabbyAPI` (pinned) as commit tarballs, then
   compiles the CUDA extension inside the image. **10–30 minutes.** Expect `Building wheel for
   exllamav3` to sit for many minutes; that is the compiler, not a hang.
3. **Model download** — 25 files, ~56 GB, from Hugging Face into `models\Qwen4-35B-A3B-EXL3-16GB`.
4. **Start** — the container loads the model. First load reads ~14 GiB of weights from disk:
   40–120 s depending on the drive.
5. **Verify** — five checks: models, thinking, streaming, tool call, thinking off.

Success ends with:

```text
all checks passed
done. API: http://127.0.0.1:5000/v1  model id: Qwen4-35B-A3B-EXL3-16GB
```

PowerShell execution policy blocking the scripts?

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

## 4. Talk to it

```powershell
curl.exe http://127.0.0.1:5000/v1/models
```

```python
from openai import OpenAI
client = OpenAI(base_url="http://127.0.0.1:5000/v1", api_key="none")
print(client.chat.completions.create(
    model="Qwen4-35B-A3B-EXL3-16GB",
    messages=[{"role": "user", "content": "Write a haiku about memory bandwidth."}],
).choices[0].message.content)
```

Web UI: <http://127.0.0.1:5000/ui/>. Anthropic-style clients can use
`http://127.0.0.1:5000/v1/messages`.

## 5. Day-to-day

```powershell
.\start.ps1              # start (skips the load wait message spam; waits until ready)
.\start.ps1 -Restart     # recreate the container after changing settings
.\start.ps1 -DryRun      # show the docker command and resolved paths
.\stop.ps1               # stop and remove the container (model + image stay)
docker logs -f qwen4-exl3-16gb
```

Change a setting for one run:

```powershell
$env:CONTEXT = '16384'   # smaller KV cache if another app needs VRAM
$env:VISION  = '1'       # load the vision tower (+~1.05 GiB)
.\start.ps1 -Restart
```

Put it in `.env` instead to make it permanent (copy `.env.example` to `.env`).

## 6. What "working" looks like on a 16 GB card

Measured on the same CUDA path. The default profile is 96K context with the KV cache at Q8 and
the vision tower offloaded to host RAM:

| Context | KV | Vision | VRAM loaded | VRAM after an image | Verdict on 16 GB |
|---|---:|---|---:|---:|---|
| 65,536 | FP16 | offloaded | 15,437 MiB | — | fits, ~950 MiB spare |
| **98,304 (default)** | **Q8** | **offloaded** | **15,277 MiB** | **15,405 MiB** | **fits, ~1 GiB spare** |
| 131,072 | Q8 | offloaded | 15,737 MiB | 16,165 MiB | text only — an image leaves 219 MiB |
| 32,768 (`rtx5060-16gb-safe`) | FP16 | off | 14,501 MiB | — | most headroom, least context |

If you see an out-of-memory error at startup, restart with `CONTEXT=65536`. If images are not
useful to you, `CONTEXT=131072` buys 33% more context. Full knob table:
[tuning-16gb.md](tuning-16gb.md).

## 7. Notes specific to Windows

- **Keep the model on a local SSD.** The n-gram table is read from disk while generating; a network
  drive or a slow USB disk makes the first tokens crawl. A folder inside WSL's filesystem
  (`\\wsl$\<distro>\home\...`) is faster than a `C:\` bind mount, but less convenient — try `C:\`
  first.
- **Docker Desktop idles out.** If the API stops answering hours later, check Docker Desktop is
  still running; `.\start.ps1` is safe to re-run.
- **Do not run two of these containers.** Two instances both claim ~14.5 GiB.
- **Windows may reserve VRAM for the desktop** (typically a few hundred MiB). That is why the
  default context is 32K and not 64K.
