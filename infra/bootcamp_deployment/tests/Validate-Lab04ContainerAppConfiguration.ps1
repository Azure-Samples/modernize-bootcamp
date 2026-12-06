[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$container = Get-Content (Join-Path $root 'infra\lab04\complete\modules\container-app-region.bicep') -Raw
$secondary = Get-Content (Join-Path $root 'infra\lab04\complete\secondary.bicep') -Raw
$sql = Get-Content (Join-Path $root 'infra\lab04\complete\modules\sql-database.bicep') -Raw
$network = Get-Content (Join-Path $root 'infra\lab04\complete\modules\regional-network.bicep') -Raw
foreach ($required in 'ASPNETCORE_ENVIRONMENT', 'AZURE_CLIENT_ID', 'ConnectionStrings__StoreDbContext') {
    if ($container -notmatch "name: '$required'") { throw "Missing application setting $required." }
}
if ($container -notmatch 'Authentication=Active Directory Managed Identity' -or
    $container -notmatch 'TrustServerCertificate=False' -or
    $container -notmatch 'identity: runtimeIdentityResourceId' -or
    $container -notmatch 'secretRef: secret.name') { throw 'Application identity/TLS/Key Vault contracts changed.' }
if ($secondary -notmatch 'retailDatabaseFqdn: primaryDatabaseFqdn' -or
    $secondary -notmatch "var retailDatabaseName = 'eshop'" -or
    $network -match 'managedInstance|sqlmi') { throw 'Application must use Azure SQL without instance networking.' }
if ($sql -match "Microsoft.Sql/servers/databases|name: 'eshop'|name: 'eshop_ai'") {
    throw 'Bicep must not create application databases; the AI database is import-owned and retail is migration-owned.'
}
Write-Host 'Hyperscale Container App and database template contracts passed.'
