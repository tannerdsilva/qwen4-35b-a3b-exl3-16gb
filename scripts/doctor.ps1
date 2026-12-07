# Environment check for the Qwen4-35B-A3B-EXL3-16GB recipe (Windows).
# Reports PASS / WARN / FAIL for everything the recipe depends on and exits non-zero on FAIL.
#
#   .\scripts\doctor.ps1
. "$PSScriptRoot/common.ps1"

$fail = 0
$warn = 0
function Pass($m) { Write-Host "  PASS  $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  WARN  $m" -ForegroundColor Yellow; $script:warn++ }
function Fail($m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }

Write-Host "Qwen4-35B-A3B-EXL3-16GB — environment check"
Write-Host ""

Write-Host "host"
$os = $null
try { $os = Get-CimInstance Win32_OperatingSystem } catch { }
if ($os) {
    Pass ("$($os.Caption) build $($os.BuildNumber)")
    $ramGb = [math]::Round($os.TotalVisibleMemorySize / 1MB, 0)
} else {
    Warn "not Windows (Win32_OperatingSystem unavailable) — this recipe is documented and tested for Windows"
    $ramGb = 0
    try { $ramGb = [math]::Round([System.GC]::GetGCMemoryInfo().TotalAvailableMemoryBytes / 1GB, 0) } catch { $ramGb = 0 }
}
if ($ramGb -ge 64) { Pass "system RAM ${ramGb} GB" }
elseif ($ramGb -ge 32) { Warn "system RAM ${ramGb} GB — the model streams its 41 GB n-gram table from disk; 64 GB lets the page cache hold more of it" }
else { Warn "system RAM ${ramGb} GB — expect slower first tokens (n-gram table streamed from disk)" }

Write-Host "docker"
if (Get-Command docker -ErrorAction SilentlyContinue) {
    Pass "docker CLI present"
    & docker info *> $null
    if ($LASTEXITCODE -eq 0) { Pass "docker daemon reachable" } else { Fail "docker daemon not reachable — start Docker Desktop" }
} else {
    Fail "docker not on PATH — install Docker Desktop (WSL 2 backend)"
}

Write-Host "gpu"
$dockerOk = $true
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { $dockerOk = $false }
else { & docker info *> $null; if ($LASTEXITCODE -ne 0) { $dockerOk = $false } }

$imagePresent = $false
if (-not $dockerOk) {
    Warn "skipped: docker is unavailable, so GPU access cannot be checked"
} else {
& docker image inspect $script:Image *> $null
if ($LASTEXITCODE -eq 0) { $imagePresent = $true; Pass "image $($script:Image) present" }
else { Warn "image $($script:Image) not built yet (.\scripts\prepare.ps1 -Step image)" }

if ($imagePresent) {
    $smi = & docker run --rm --gpus all --entrypoint nvidia-smi $script:Image -L 2>&1
    if ($LASTEXITCODE -eq 0) {
        Pass "container sees GPU: $($smi -join '; ')"
        $cap = & docker run --rm --gpus all --entrypoint python3 $script:Image -c 'import torch;print("%d.%d" % torch.cuda.get_device_capability(0));import torch as t;print(round(t.cuda.get_device_properties(0).total_memory/2**30,1))' 2>&1
        if ($LASTEXITCODE -eq 0) {
            $lines = @($cap | Where-Object { $_ -match '^\d+\.\d+$|^\d+(\.\d+)?$' })
            $sm = $lines[0]; $vram = if ($lines.Count -gt 1) { $lines[1] } else { '?' }
            Pass "compute capability $sm (the image is built for 12.0 and 12.1), $vram GiB VRAM"
            if ($vram -ne '?' -and [double]$vram -lt 15.0) {
                Warn "less than 15 GiB usable VRAM: set CONTEXT=16384 or turn the profile's context down"
            }
            if ($sm -and $sm -notmatch '^12\.') {
                Warn "compute capability $sm is not Blackwell sm_12x; this image targets sm_120/sm_121"
            }
        }
    } else {
        Fail "container cannot see a GPU — NVIDIA driver + Docker Desktop WSL 2 GPU support required"
    }
}
}

Write-Host "disk"
$freeGb = $null
try {
    $drive = (Get-Item -LiteralPath $script:ModelsDir -ErrorAction SilentlyContinue)
    if (-not $drive) { $drive = Get-Item -LiteralPath $HOME }
    $freeGb = [math]::Round((Get-PSDrive $drive.PSDrive.Name).Free / 1GB, 0)
} catch { $freeGb = $null }
if ($null -eq $freeGb) { Warn "could not determine free space" }
elseif ($freeGb -ge 80) { Pass "free space on the model drive: ${freeGb} GB" }
elseif ($freeGb -ge 60) { Warn "free space on the model drive: ${freeGb} GB — the model needs ~56 GB plus Docker's image (~26 GB)" }
else { Fail "free space on the model drive: ${freeGb} GB — need ~85 GB for the model plus the image" }

Write-Host "model"
if (Test-ModelReady) {
    $dir = Join-Path $script:ModelsDir $script:ModelDirName
    $n = @(Get-ChildItem -LiteralPath $dir -Filter 'model-*-of-00013.safetensors').Count
    if ($n -eq 13) { Pass "model present: 13 shards in $dir" } else { Fail "model directory has $n of 13 shards — re-run .\scripts\prepare.ps1 -Step model" }
} else {
    Warn "model not downloaded yet (.\scripts\prepare.ps1 -Step model)"
}

Write-Host "port"
$inUse = $false
try {
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, [int]$script:Port)
    $listener.Start(); $listener.Stop()
} catch { $inUse = $true }
if ($inUse) { Warn "port $($script:Port) is already in use — set `$env:PORT=5001 before starting" } else { Pass "port $($script:Port) is free" }

Write-Host ""
if ($fail -gt 0) { Write-Host "$fail blocking failure(s), $warn warning(s)" -ForegroundColor Red; exit 1 }
Write-Host "no blocking failures, $warn warning(s)" -ForegroundColor Green
