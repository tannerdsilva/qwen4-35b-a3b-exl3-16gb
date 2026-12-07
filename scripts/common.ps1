# Shared settings and helpers for the Qwen4-35B-A3B-EXL3-16GB recipe (Windows / PowerShell).
# Dot-source this from the other scripts:  . "$PSScriptRoot/common.ps1"
#
# Precedence: environment variable > ./.env > the default in this file.

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$script:Root = Split-Path -Parent $PSScriptRoot   # common.ps1 lives in scripts/

# ---- .env ---------------------------------------------------------------
$script:DotEnv = @{}
$envPath = Join-Path $script:Root '.env'
if (Test-Path -LiteralPath $envPath) {
    foreach ($line in Get-Content -LiteralPath $envPath) {
        if ($line -match '^\s*(#|$)') { continue }
        if ($line -notmatch '=') { continue }
        $k, $v = $line -split '=', 2
        $script:DotEnv[$k.Trim()] = $v.Trim().Trim('"').Trim("'")
    }
}

function Get-Setting {
    param([string]$Name, [string]$Default = '')
    $v = [Environment]::GetEnvironmentVariable($Name)
    if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    if ($script:DotEnv.ContainsKey($Name)) { return $script:DotEnv[$Name] }
    return $Default
}

# ---- settings -----------------------------------------------------------
$script:Image        = Get-Setting 'IMAGE' 'qwen4-exl3:cu13'
$script:Container    = Get-Setting 'CONTAINER' 'qwen4-exl3-16gb'
$script:Port         = Get-Setting 'PORT' '5000'
$script:Profile      = Get-Setting 'PROFILE' 'rtx5060-16gb'
$script:ModelsDir    = Get-Setting 'MODELS_DIR' (Join-Path $script:Root 'models')
$script:ModelId      = 'Mia-AiLab/Qwen4-35B-A3B-EXL3-16GB'
$script:ModelRev     = '550992c508ec102309bb4e80b0c2bc3053c1a780'
$script:ModelDirName = 'Qwen4-35B-A3B-EXL3-16GB'
$script:Context      = Get-Setting 'CONTEXT' ''
$script:Vision       = Get-Setting 'VISION' ''
# Bind inside the container. Keep 0.0.0.0: the port is published with -p and Docker forwards to
# the container over IPv4. ("::" binds IPv6-only and refuses Docker's forwarder.)
$script:ApiHost      = Get-Setting 'API_HOST' '0.0.0.0'
$script:ApiPort      = Get-Setting 'API_PORT' '5000'
$script:TorchArch    = Get-Setting 'TORCH_CUDA_ARCH_LIST' '12.0;12.1'
$script:MaxJobs      = Get-Setting 'MAX_JOBS' '8'
$script:WaitTimeout  = [int](Get-Setting 'WAIT_TIMEOUT' '1800')

$script:EngineRepo = 'https://github.com/turboderp-org/exllamav3'
$script:EngineSha  = 'a36906ac13aca17accf596bdb91c90f9a456d945'
$script:ServerRepo = 'https://github.com/theroyallab/tabbyAPI'
$script:ServerSha  = '5a9afb1620734c22aeb46af86cdd6642ea7fa970'

$script:ModelPath = Join-Path (Join-Path $script:ModelsDir $script:ModelDirName) 'model-00013-of-00013.safetensors'

function Resolve-Profile {
    if ($script:Profile -match '[\\/]' -or $script:Profile -like '*.yml') { return $script:Profile }
    return (Join-Path $script:Root "profiles/$($script:Profile).yml")
}

function Assert-Config {
    if ($script:Port -notmatch '^\d+$') { throw "PORT must be a number, not '$($script:Port)'" }
    if ($script:Context) {
        if ($script:Context -notmatch '^\d+$') { throw "CONTEXT must be a number, not '$($script:Context)'" }
        if ([int]$script:Context % 256 -ne 0) { throw "CONTEXT must be a multiple of 256, not $($script:Context)" }
        if ([int]$script:Context -gt 1048576) { throw "CONTEXT is at most 1048576 (the model's native window), not $($script:Context)" }
    }
    if ($script:Vision -and $script:Vision -notmatch '^(0|1|true|false)$') { throw "VISION must be 0 or 1, not '$($script:Vision)'" }
}

# Echo the config file to mount: the profile itself, or a copy with CONTEXT/VISION applied.
function Get-EffectiveConfig {
    $base = Resolve-Profile
    if (-not (Test-Path -LiteralPath $base)) { throw "profile not found: $base" }
    if (-not $script:Context -and -not $script:Vision) { return $base }

    $stateDir = Join-Path $script:Root '.state'
    New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
    $out = Join-Path $stateDir 'config.effective.yml'
    $visionBool = if ($script:Vision -match '^(1|true)$') { 'true' } else { 'false' }

    $new = foreach ($line in Get-Content -LiteralPath $base) {
        if ($script:Context -and $line -match '^(\s*)max_seq_len:') { "$($Matches[1])max_seq_len: $($script:Context)" }
        elseif ($script:Context -and $line -match '^(\s*)cache_size:') { "$($Matches[1])cache_size: $($script:Context)" }
        elseif ($script:Vision -and $line -match '^(\s*)vision:') { "$($Matches[1])vision: $visionBool" }
        else { $line }
    }
    Set-Content -LiteralPath $out -Value $new -Encoding utf8
    return $out
}

function Test-ModelReady { return (Test-Path -LiteralPath $script:ModelPath) }

function Invoke-Docker {
    param([Parameter(ValueFromRemainingArguments = $true)][string[]]$DockerArgs)
    & docker @DockerArgs
    if ($LASTEXITCODE -ne 0) { throw "docker $($DockerArgs -join ' ') failed with exit code $LASTEXITCODE" }
}

function Assert-Docker {
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        throw "docker is not installed or not on PATH. Install Docker Desktop: https://docs.docker.com/desktop/setup/install/windows-install/"
    }
    & docker info *> $null
    if ($LASTEXITCODE -ne 0) { throw "the docker daemon is not reachable. Start Docker Desktop and wait for 'Engine running'." }
}

function Wait-Api {
    param([int]$TimeoutSeconds = 1800)
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        & docker ps --format '{{.Names}}' | Out-Null
        $running = (& docker ps --format '{{.Names}}') -contains $script:Container
        if (-not $running) {
            Write-Host "container exited during load; last log lines:" -ForegroundColor Red
            & docker logs --tail 40 $script:Container
            throw "container $($script:Container) exited"
        }
        try {
            $models = Invoke-RestMethod -Uri "http://127.0.0.1:$($script:Port)/v1/models" -TimeoutSec 3
            if ($models.data) { return }
        } catch { }
        Start-Sleep -Seconds 3
    }
    & docker logs --tail 40 $script:Container
    throw "timed out after ${TimeoutSeconds}s waiting for the API"
}
