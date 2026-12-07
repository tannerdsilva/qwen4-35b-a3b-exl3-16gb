# Stop and remove the Qwen4 serving container. The image and the downloaded model stay.
. "$PSScriptRoot/scripts/common.ps1"
Assert-Docker

$exists = (& docker ps -a --format '{{.Names}}') -contains $script:Container
if (-not $exists) {
    Write-Host "$($script:Container) is not running"
    return
}
& docker stop $script:Container | Out-Null
& docker rm $script:Container | Out-Null
Write-Host "stopped and removed $($script:Container)"
