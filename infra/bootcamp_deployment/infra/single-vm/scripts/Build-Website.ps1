[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path $PSScriptRoot '..\artifacts\LegacyWeb.zip')
)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'Lab.Artifacts.psm1') -Force
Build-LabWebsitePackage -ProjectRoot (Split-Path -Parent $PSScriptRoot) -OutputPath $OutputPath
