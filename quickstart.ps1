# One command from a fresh Windows machine to a verified server:
#   checks the environment, builds the image, downloads the model, starts the server, verifies it.
#
#   .\quickstart.ps1              full run (~56 GB download + 10-30 min image build)
#   .\quickstart.ps1 -SkipDoctor  skip the environment check
#
# Stop it afterwards with .\stop.ps1.
param([switch]$SkipDoctor)

. "$PSScriptRoot/scripts/common.ps1"

Write-Host "=== Qwen4-35B-A3B-EXL3-16GB — quickstart ===" -ForegroundColor Cyan
Write-Host ""

if (-not $SkipDoctor) {
    & (Join-Path $PSScriptRoot 'scripts/doctor.ps1')
    if ($LASTEXITCODE -ne 0) {
        throw "environment check failed — fix the FAIL lines above, then re-run .\quickstart.ps1"
    }
}

Write-Host ""
Write-Host "=== 1/3 prepare (image + model) ===" -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'scripts/prepare.ps1') -Step all

Write-Host ""
Write-Host "=== 2/3 start ===" -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'start.ps1')

Write-Host ""
Write-Host "=== 3/3 verify (runs inside the container) ===" -ForegroundColor Cyan
& docker cp (Join-Path $PSScriptRoot 'scripts/verify.py') "${script:Container}:/tmp/verify.py"
Invoke-Docker @('exec', $script:Container, 'python3', '/tmp/verify.py',
    "http://127.0.0.1:$($script:ApiPort)/v1", $script:ModelDirName, '/tmp/verify.json')

Write-Host ""
Write-Host "done. API: http://127.0.0.1:$($script:Port)/v1  model id: $($script:ModelDirName)" -ForegroundColor Green
