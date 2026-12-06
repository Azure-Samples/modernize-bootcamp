[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'SourceVm.psm1') -Force
$json = & azd env get-values --output json
if ($LASTEXITCODE -ne 0) { throw 'Unable to read the parent AZD environment for source teardown validation.' }
Test-Lab04SourceVmTeardown -Values (($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable)
