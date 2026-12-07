# Start Qwen4-35B-A3B-EXL3-16GB (ExLlamaV3 + TabbyAPI) in Docker on Windows.
#
# Usage:
#   .\start.ps1                  start with the profile in $PROFILE (default rtx5060-16gb)
#   .\start.ps1 -Restart         recreate the container (after changing settings)
#   .\start.ps1 -DryRun          print every resolved path and the docker command, change nothing
#   $env:CONTEXT=16384; .\start.ps1 -Restart
#   $env:PROFILE='dgx-spark'; .\start.ps1
#
# First time on a machine: .\quickstart.ps1  (checks the environment, builds the image,
# downloads the model, starts the server and verifies it).
param(
    [switch]$Restart,
    [switch]$DryRun
)

. "$PSScriptRoot/scripts/common.ps1"
Assert-Config
Assert-Docker

$profilePath = Resolve-Profile
if (-not (Test-Path -LiteralPath $profilePath)) { throw "profile not found: $profilePath" }
if (-not (Test-Path -LiteralPath $script:ModelPath)) {
    throw "model not found at $($script:ModelPath). Run .\quickstart.ps1 or scripts/prepare.ps1 -Step model (about 56 GB)."
}

& docker image inspect $script:Image *> $null
if ($LASTEXITCODE -ne 0) { throw "image $($script:Image) not built yet. Run .\quickstart.ps1 or scripts/prepare.ps1 -Step image." }

& docker run --rm --gpus all --entrypoint nvidia-smi $script:Image -L *> $null
if ($LASTEXITCODE -ne 0) {
    throw "the container cannot see a GPU. Check: NVIDIA driver installed, Docker Desktop using the WSL 2 backend, and 'docker run --rm --gpus all nvidia/cuda:13.0-base nvidia-smi' works."
}

$cfg = Get-EffectiveConfig
Write-Host "image      $($script:Image)"
Write-Host "container  $($script:Container)"
Write-Host "profile    $profilePath"
Write-Host "config     $cfg"
Write-Host "model      $($script:ModelsDir)"
Write-Host "api        http://127.0.0.1:$($script:Port)/v1   (model id: $($script:ModelDirName))"

$dockerArgs = @(
    'run', '-d',
    '--name', $script:Container,
    '--gpus', 'all',
    '--shm-size', '8g',
    '-p', "$($script:Port):$($script:ApiPort)",
    '-v', "${script:ModelsDir}:/models:ro",
    '-v', "${cfg}:/opt/tabbyAPI/config.yml:ro",
    '-v', "$(Join-Path $script:Root 'profiles/sampler_overrides'):/opt/tabbyAPI/sampler_overrides:ro",
    '-e', 'HF_HUB_OFFLINE=1',
    '-e', 'TRANSFORMERS_OFFLINE=1',
    '-e', 'PYTHONHASHSEED=0',
    $script:Image,
    '--host', $script:ApiHost,
    '--port', $script:ApiPort
)

if ($DryRun) {
    Write-Host ""
    Write-Host "docker $($dockerArgs -join ' ')"
    Write-Host "DRY RUN: nothing started"
    return
}

& docker rm -f $script:Container *> $null
if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne 1) { throw "could not remove an old container named $($script:Container)" }

Invoke-Docker @dockerArgs | Out-Null
Write-Host "container started; waiting for the model to load (the first load reads ~56 GB from disk)..." -ForegroundColor Cyan

Wait-Api -TimeoutSeconds $script:WaitTimeout

Write-Host "API is up. Smoke test (thinking off, 24-token answer):" -ForegroundColor Green
$body = @{
    model             = $script:ModelDirName
    messages          = @(@{ role = 'user'; content = 'Reply with exactly: qwen4 ready' })
    max_tokens        = 24
    temperature       = 0
    reasoning_effort  = 'off'
} | ConvertTo-Json -Depth 5

try {
    $reply = Invoke-RestMethod -Uri "http://127.0.0.1:$($script:Port)/v1/chat/completions" `
        -Method Post -ContentType 'application/json' -Body $body -TimeoutSec 600
    Write-Host "  reply: $($reply.choices[0].message.content.Trim())" -ForegroundColor Green
} catch {
    Write-Host "  smoke test failed: $($_.Exception.Message)" -ForegroundColor Yellow
    Write-Host "  the API answered /v1/models, so the model is loaded; check 'docker logs $($script:Container)'" -ForegroundColor Yellow
}

Write-Host ""
Write-Host "ready: http://127.0.0.1:$($script:Port)/v1"
Write-Host "logs:  docker logs -f $($script:Container)"
Write-Host "stop:  .\stop.ps1"
