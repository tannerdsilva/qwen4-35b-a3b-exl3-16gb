# Troubleshooting

Every entry below is a failure that actually happened while building and running this recipe,
in the order you are likely to hit it.

## Before anything: the 10-second triage

```powershell
docker ps -a --filter name=qwen4-exl3-16gb
docker logs --tail 60 qwen4-exl3-16gb
docker run --rm --gpus all --entrypoint nvidia-smi qwen4-exl3:cu13 -L
```

Three questions: is the container alive, what did it say, can a container see the GPU.

---

## Build

### `ModuleNotFoundError: No module named 'uvloop'`

TabbyAPI's `main.py` imports `uvloop` unconditionally on Linux, but its `pyproject.toml` declares
it only for x86_64. The shipped Dockerfile installs it explicitly. If you edited that line out,
put `pip install uvloop` back in the server step.

### The build sits at `Building wheel for exllamav3` for many minutes

That is `nvcc` compiling every CUDA kernel. 10–30 minutes is normal on 8 jobs. Narrow the target
list to halve it: `$env:TORCH_CUDA_ARCH_LIST='12.0'` (RTX 50-series only) or `'12.1'` (DGX Spark).

### `docker build` fails fetching the sources

`scripts/prepare.*` downloads commit tarballs from `github.com/<repo>/archive/<sha>.tar.gz`. A
proxy or corporate TLS inspection breaks that; retry, or clone manually into `exllamav3/` and
`tabbyAPI/` and write the SHA into `.pinned-sha` in each.

### `exec format error`

You are running an image built for another CPU architecture (an arm64 image from a DGX Spark on an
x86 PC, or the reverse). Build on the machine that will run it: `scripts/prepare.* -Force`.

---

## Startup

### `/v1/models` answers, but `data` is missing, and chat returns no `choices`

**The config file never loaded.** This is what a bad `-v` mount looks like: Docker silently
creates a *directory* at a host path that does not exist, the container mounts a directory where a
YAML file should be, TabbyAPI logs `Is a directory: '/opt/tabbyAPI/config.yml'`, then starts with
built-in defaults — no model, generated API keys — and still answers `/v1/models` with an error-ish
body.

Check the log for `couldn't load because` and confirm the host path exists and is a file:

```powershell
Test-Path .\profiles\rtx5060-16gb.yml -PathType Leaf
```

The launchers check this; a hand-written `docker run` does not.

### `the container cannot see a GPU`

- NVIDIA driver installed on Windows (`nvidia-smi` on the host works)?
- Docker Desktop → Settings → General → **Use the WSL 2 based engine** ✅
- `docker run --rm --gpus all nvidia/cuda:13.0-base nvidia-smi -L` works?
- After a driver update, restart Docker Desktop.

### `CUDA error: no kernel image is available for execution on the device`

The engine was built without your card's compute capability. RTX 50-series is `sm_120`. Rebuild
with `TORCH_CUDA_ARCH_LIST=12.0` (both targets are in the default). `docker run --rm --gpus all
--entrypoint python3 qwen4-exl3:cu13 -c "import torch;print(torch.cuda.get_device_capability(0))"`
prints what the card reports.

### Container exits during load, log ends in `torch.OutOfMemoryError`

Not enough VRAM. The model's floor is ~14 GiB, so a 16 GB card only just fits:

```powershell
$env:CONTEXT='16384'; .\start.ps1 -Restart
```

and make sure no other app holds VRAM (`nvidia-smi` on the host). 32K + vision (15,555 MiB) does
not fit beside a desktop.

### Port already in use

```powershell
$env:PORT='5001'; .\start.ps1 -Restart
```

---

## Serving

### First answer takes 30+ seconds

The 41 GB n-gram table is being read from disk (that is the point of `ngram_ram: false`). It warms
up: the OS page cache holds what fits in RAM. With 64 GB of RAM, set `ngram_ram: true` in the
profile for the fast path.

### `TypeError: Inline sampler override "temperature" ... must be a mapping with an "override" key`

TabbyAPI's `sampling:` block is an override map (`{override: X, force: bool}`), not a values block.
Put plain values in a preset file under `profiles/sampler_overrides/` and point
`sampling.override_preset` at it — that is what this recipe ships.

### Connection refused from the host or another machine

The server is bound to an address Docker cannot forward to. The launchers publish the port with
`-p` and bind `0.0.0.0` inside the container; that combination works for `localhost`, for the
host's LAN address and for an IPv6 address, because Docker publishes on both stacks.

If you overrode `API_HOST` to `::`, the server binds **IPv6-only**, Docker's forwarder connects
over IPv4, and every client gets `connection refused` while the log still says "Serving OAI API on
http://:::5000". Unset it (`API_HOST=0.0.0.0`) and restart.

### `finish_reason: "length"` with an empty `content`

The thinking trace used the whole `max_tokens`. Qwen4 thinks first; give it room (≥ 1024 for
thinking-on calls) or send `reasoning_effort: "off"`.

### Model loads from `master` but this checkpoint fails with `input_mix_weight_down.weight`

The pack EXL3-quantizes its hyper-connection projections and only exllamav3 **dev ≥ a36906ac** can
load them. `scripts/prepare.*` pins that commit; do not "upgrade" to a release wheel.

---

## Environment

### Docker Desktop says "WSL 2 is not installed" / no GPU in containers

```powershell
wsl --install
wsl --update
```

then reboot and restart Docker Desktop.

### Docker container gets killed while generating, host stays responsive

WSL 2's default memory cap is 50% of the host. Create `%UserProfile%\.wslconfig`:

```ini
[wsl2]
memory=24GB
swap=8GB
```

(`wsl --shutdown`, then restart Docker Desktop.) Keep it at least 8 GB.

### `cannot remove '/tmp/x.yml': Operation not permitted` (Linux)

A `docker run -v /nonexistent:/opt/...` created a root-owned directory there. Remove it through a
throwaway root container, or just use a different path:

```bash
docker run --rm -v /tmp:/t alpine rm -rf /t/x.yml
```

### PowerShell refuses to run `quickstart.ps1`

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

---

## Reporting a failure

Include: `docker logs --tail 200 qwen4-exl3-16gb`, `nvidia-smi`, the compute capability
(`docker run --rm --gpus all --entrypoint python3 qwen4-exl3:cu13 -c "import torch;print(torch.cuda.get_device_capability(0))"`),
the values from `scripts/doctor.ps1`, and whether `docker run --rm --gpus all nvidia/cuda:13.0-base
nvidia-smi -L` works.
