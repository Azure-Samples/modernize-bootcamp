[CmdletBinding()]
param(
    [ValidateRange(1024, 65535)]
    [int]$Port = 4000
)

$ErrorActionPreference = 'Stop'
$env:BOOTCAMP_SITE_PORT = "$Port"
$compose = Join-Path $PSScriptRoot 'compose.yml'
New-Item -ItemType Directory -Force -Path (Join-Path $PSScriptRoot '.generated'), (Join-Path $PSScriptRoot '_site') | Out-Null
& docker info --format '{{.OSType}}'
if ($LASTEXITCODE -ne 0) {
    throw 'Start Docker Desktop with its Linux engine, then rerun this command.'
}

Write-Host "Starting the bootcamp preview at http://localhost:$Port"
& docker compose -f $compose up --build
if ($LASTEXITCODE -ne 0) {
    throw 'The preview failed. Review the Docker/Jekyll error above; use -Port to select another port if needed.'
}
