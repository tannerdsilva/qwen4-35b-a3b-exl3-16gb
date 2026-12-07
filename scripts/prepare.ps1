# One-time preparation on Windows: fetch the pinned engine + server sources, build the image,
# download the model. Every step is skipped when its result already exists; -Force rebuilds.
#
#   .\scripts\prepare.ps1                 everything
#   .\scripts\prepare.ps1 -Step image     only fetch sources + build the image (10-30 min)
#   .\scripts\prepare.ps1 -Step model     only download the model (~56 GB)
#
# Needs only Docker Desktop plus the tar/Invoke-WebRequest that ship with Windows 10/11.
# git is not required: the pinned revisions are fetched as commit tarballs.
param(
    [ValidateSet('all', 'image', 'model')]
    [string]$Step = 'all',
    [switch]$Force
)

. "$PSScriptRoot/common.ps1"
Assert-Docker

function Get-PinnedSource {
    param([string]$Repo, [string]$Sha, [string]$Dir)
    $marker = Join-Path $Dir '.pinned-sha'
    if (-not $Force -and (Test-Path -LiteralPath $marker)) {
        if ((Get-Content -LiteralPath $marker -Raw).Trim() -eq $Sha) {
            Write-Host "  $Dir already at $($Sha.Substring(0,8))"
            return
        }
    }
    $url = "https://github.com/$Repo/archive/$Sha.tar.gz"
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("q4-" + [guid]::NewGuid().ToString('N') + ".tar.gz")
    Write-Host "  fetching $Repo @ $($Sha.Substring(0,8))"
    Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing
    if (Test-Path -LiteralPath $Dir) { Remove-Item -LiteralPath $Dir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    & tar -xzf $tmp -C $Dir --strip-components=1
    if ($LASTEXITCODE -ne 0) { throw "tar failed to extract $url" }
    Remove-Item -LiteralPath $tmp -Force
    Set-Content -LiteralPath (Join-Path $Dir '.pinned-sha') -Value $Sha
}

function Build-Image {
    & docker image inspect $script:Image *> $null
    if (-not $Force -and $LASTEXITCODE -eq 0) {
        Write-Host "image $($script:Image) already exists (-Force to rebuild)"
        return
    }
    Get-PinnedSource -Repo 'turboderp-org/exllamav3' -Sha $script:EngineSha -Dir (Join-Path $script:Root 'exllamav3')
    Get-PinnedSource -Repo 'theroyallab/tabbyAPI'   -Sha $script:ServerSha -Dir (Join-Path $script:Root 'tabbyAPI')

    Write-Host "building $($script:Image) for arch $($script:TorchArch)"
    Write-Host "the first build compiles the CUDA extension: expect 10-30 minutes" -ForegroundColor Cyan
    Invoke-Docker @(
        'build',
        '-f', (Join-Path $script:Root 'docker/Dockerfile'),
        '-t', $script:Image,
        '--build-arg', "TORCH_CUDA_ARCH_LIST=$($script:TorchArch)",
        '--build-arg', "MAX_JOBS=$($script:MaxJobs)",
        $script:Root
    )
}

function Get-Model {
    if (Test-ModelReady) {
        Write-Host "model already present at $(Join-Path $script:ModelsDir $script:ModelDirName)"
        return
    }
    New-Item -ItemType Directory -Force -Path $script:ModelsDir | Out-Null
    $hfCache = Join-Path $HOME '.cache/huggingface'
    New-Item -ItemType Directory -Force -Path $hfCache | Out-Null
    Write-Host "downloading $($script:ModelId) @ $($script:ModelRev) (~56 GB, 25 files)" -ForegroundColor Cyan
    Invoke-Docker @(
        'run', '--rm',
        '-v', "${script:ModelsDir}:/models",
        '-v', "${hfCache}:/hf",
        '-e', 'HF_HOME=/hf',
        'python:3.12-slim',
        'bash', '-lc',
        "pip install -q --no-cache-dir huggingface_hub && hf download $($script:ModelId) --revision $($script:ModelRev) --local-dir /models/$($script:ModelDirName)"
    )
    if (-not (Test-ModelReady)) { throw "download finished but $($script:ModelPath) is missing" }
}

function Test-ModelFiles {
    $dir = Join-Path $script:ModelsDir $script:ModelDirName
    $shards = @(Get-ChildItem -LiteralPath $dir -Filter 'model-*-of-00013.safetensors' -ErrorAction SilentlyContinue)
    if ($shards.Count -ne 13) { throw "expected 13 weight shards in $dir, found $($shards.Count)" }
    $bytes = ($shards | Measure-Object -Property Length -Sum).Sum
    Write-Host ("weight shards 13, {0:N2} GB" -f ($bytes / 1e9))
}

switch ($Step) {
    'image' { Build-Image }
    'model' { Get-Model; Test-ModelFiles }
    'all'   { Build-Image; Get-Model; Test-ModelFiles }
}

Write-Host ""
Write-Host "next: .\start.ps1     (serves http://127.0.0.1:$($script:Port)/v1, model id $($script:ModelDirName))"
