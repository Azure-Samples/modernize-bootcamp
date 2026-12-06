[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

function Get-AzdValue {
    param([Parameter(Mandatory)][string]$Name)

    $nativeErrorPreference = $PSNativeCommandUseErrorActionPreference
    try {
        $PSNativeCommandUseErrorActionPreference = $false
        $value = azd env get-value $Name 2>$null
        if ($LASTEXITCODE -ne 0) {
            return $null
        }
    }
    finally {
        $PSNativeCommandUseErrorActionPreference = $nativeErrorPreference
    }

    $trimmed = "$value".Trim()
    return [string]::IsNullOrWhiteSpace($trimmed) ? $null : $trimmed
}

function Set-AzdDefault {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Value
    )

    if (-not $defaultValues.Contains($Name)) {
        azd env set $Name $Value
        if ($LASTEXITCODE -ne 0) { throw "Unable to save default $Name." }
    } elseif ([string]::IsNullOrWhiteSpace([string]$defaultValues[$Name])) {
        throw "$Name must not be empty."
    }
}

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'SourceVm.psm1') -Force
$script:credentialValues = $null

function Invoke-Lab04PreProvision {
foreach ($command in 'az', 'azd') {
    if (-not (Get-Command $command -ErrorAction SilentlyContinue)) {
        throw "Required command '$command' was not found on PATH."
    }
}

$subscriptionId = Get-AzdValue -Name AZURE_SUBSCRIPTION_ID
$accountSubscription = az account show --query id --output tsv
if ($LASTEXITCODE -ne 0 -or -not $subscriptionId -or "$accountSubscription".Trim() -ne $subscriptionId) {
    throw "Select the AZD subscription before provisioning: az account set --subscription '$subscriptionId'. Ensure AZURE_SUBSCRIPTION_ID is set in the AZD environment."
}

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$defaults = Get-Content -LiteralPath (Join-Path $projectRoot 'infra\deployment.defaults.json') -Raw |
    ConvertFrom-Json -AsHashtable
$defaultValues = azd env get-values --output json | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -ne 0) { throw 'Unable to read AZD settings before applying defaults.' }
foreach ($entry in $defaults.GetEnumerator()) {
    $value = if ($entry.Value -is [bool]) { $entry.Value.ToString().ToLowerInvariant() } else { [string]$entry.Value }
    Set-AzdDefault -Name $entry.Key -Value $value
}
Set-AzdDefault -Name AZURE_LOCATION -Value (Get-AzdValue -Name LAB04_PRIMARY_LOCATION)

$prefix = Get-AzdValue -Name LAB04_PREFIX
if ($prefix -notmatch '(?-i)^(?!.*--)[a-z0-9][a-z0-9-]{1,16}[a-z0-9]$') {
    throw 'LAB04_PREFIX must be 3-18 lowercase alphanumeric characters with optional single internal hyphens.'
}

$script:credentialValues = azd env get-values --output json | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -ne 0) { throw 'Unable to read source credential settings.' }
Initialize-Lab04SourceVmCredentials -Values $script:credentialValues

foreach ($legacySetting in 'LAB04_SQL_MI_PRICING_MODEL', 'LAB04_ENABLE_SQL_MI_PARTICIPANT_ACCESS', 'LAB04_SQL_MI_PARTICIPANT_IP_ADDRESS') {
    if (Get-AzdValue -Name $legacySetting) {
        throw "Obsolete SQL MI setting '$legacySetting'. Use a fresh Hyperscale environment; existing SQL MI environments are not migrated."
    }
}
$databaseMode = Get-AzdValue -Name LAB04_DATABASE_MODE
if ($databaseMode -and $databaseMode -ne 'azureSql') {
    throw 'Only Azure SQL Hyperscale is supported. Create a fresh environment; do not reuse SQL MI state.'
}
azd env set LAB04_DATABASE_MODE azureSql
$databaseMode = 'azureSql'
$environmentName = Get-AzdValue -Name AZURE_ENV_NAME
. (Join-Path $projectRoot 'assets\scripts\Lab04SqlPublicAccess.ps1')
. (Join-Path $projectRoot 'assets\scripts\Lab04SqlPolicyTag.ps1')
$publicSettings = @{}
foreach ($key in 'LAB04_SQL_PUBLIC_ACCESS_ENABLED', 'LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK',
    'LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION', 'LAB04_ENABLE_SQL_PARTICIPANT_ACCESS',
    'LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION', 'LAB04_SQL_PUBLIC_IP_ADDRESS') {
    $setting = Get-AzdValue -Name $key
    if ($null -ne $setting) { $publicSettings[$key] = $setting }
}
$temporarySqlException = Test-Lab04SqlProvisioningException -Values $publicSettings
$policyStatePath = Get-Lab04SqlPolicyStatePath -ProjectRoot $projectRoot -EnvironmentName $environmentName
if ((Test-Path -LiteralPath $policyStatePath) -and -not $temporarySqlException) {
    throw 'SQL policy-tag cleanup is pending. Run assets\scripts\Restore-Lab04SqlPolicyTag.ps1 for this environment before provisioning without the temporary exception.'
}
$deploymentIp = Initialize-Lab04PersistentSqlAccess -Values $publicSettings `
    -SubscriptionId $subscriptionId -EnvironmentName $environmentName
azd env set LAB04_SQL_PUBLIC_ACCESS_ENABLED ((Test-Lab04PersistentSqlAccess -Values $publicSettings).ToString().ToLowerInvariant())
azd env set LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION ($temporarySqlException.ToString().ToLowerInvariant())
if ($deploymentIp) { azd env set LAB04_SQL_DEPLOYMENT_IP_ADDRESS $deploymentIp }
if ($temporarySqlException) {
    Initialize-Lab04SqlPolicyTag -ProjectRoot $projectRoot -SubscriptionId $subscriptionId `
        -EnvironmentName $environmentName -IpAddress $deploymentIp
}
. (Join-Path $projectRoot 'assets\scripts\Lab04Hyperscale.ps1')
Test-Lab04FreshHyperscaleEnvironment -EnvironmentName $environmentName

$deployVirtualMachinesValue = (Get-AzdValue -Name LAB04_DEPLOY_VIRTUAL_MACHINES).ToLowerInvariant()
if ($deployVirtualMachinesValue -notin @('true', 'false')) {
    throw "LAB04_DEPLOY_VIRTUAL_MACHINES must be 'true' or 'false'. Received '$deployVirtualMachinesValue'."
}
$deployVirtualMachines = $deployVirtualMachinesValue -eq 'true'
$vmSize = Get-AzdValue -Name LAB04_VM_SIZE
if ($vmSize -notmatch '^[a-zA-Z0-9_]+$') {
    throw 'LAB04_VM_SIZE must be a nonempty VM SKU containing only letters, digits and underscores.'
}
$deploySourceVmValue = (Get-AzdValue -Name LAB04_DEPLOY_SOURCE_VM).ToLowerInvariant()
if ($deploySourceVmValue -notin @('true', 'false')) {
    throw "LAB04_DEPLOY_SOURCE_VM must be 'true' or 'false'. Received '$deploySourceVmValue'."
}

$sqlAdminLoginOverride = Get-AzdValue -Name LAB04_SQL_ADMIN_LOGIN_OVERRIDE
$tenantId = az account show --query tenantId --output tsv
if ($sqlAdminLoginOverride) {
    try {
        $sqlAdmin = az ad user show `
            --id $sqlAdminLoginOverride `
            --query '{id:id, login:userPrincipalName}' `
            --output json | ConvertFrom-Json
    }
    catch {
        throw "Unable to resolve SQL administrator '$sqlAdminLoginOverride' as a Microsoft Entra user. Verify LAB04_SQL_ADMIN_LOGIN_OVERRIDE and reauthenticate with 'az login --tenant $tenantId'."
    }
}
else {
    try {
        $sqlAdmin = az ad signed-in-user show `
            --query '{id:id, login:userPrincipalName}' `
            --output json | ConvertFrom-Json
    }
    catch {
        throw "Unable to resolve the signed-in Microsoft Entra user for SQL administration. Reauthenticate with 'az login --tenant $tenantId', or set LAB04_SQL_ADMIN_LOGIN_OVERRIDE to a user principal name."
    }
}
if (-not $sqlAdmin.id -or -not $sqlAdmin.login) {
    throw 'The selected Microsoft Entra SQL administrator did not return both an object ID and user principal name.'
}

azd env set LAB04_SQL_ADMIN_OBJECT_ID ([string]$sqlAdmin.id)
azd env set LAB04_SQL_ADMIN_LOGIN ([string]$sqlAdmin.login)

$prerequisiteValues = azd env get-values --output json | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -ne 0) { throw 'Unable to read source prerequisite settings.' }
Assert-Lab04SourceVmPrerequisites -Configuration (Get-Lab04SourceVmConfiguration $prerequisiteValues)

. (Join-Path $projectRoot 'assets\scripts\Lab04ResourceProviders.ps1')
Initialize-Lab04ResourceProviders -SubscriptionId $subscriptionId `
    -IncludeSourceVm:($deploySourceVmValue -eq 'true') `
    -IncludeTargetCompute:$deployVirtualMachines -RegisterMissing

. (Join-Path $projectRoot 'infra\single-vm\scripts\Lab.KeyVault.ps1')
$keyVaultName = Resolve-Lab04BootstrapKeyVaultName -SubscriptionId $subscriptionId `
    -ProjectRoot $projectRoot -EnvironmentName $environmentName -Prefix $prefix
azd env set LAB04_KEY_VAULT_NAME $keyVaultName
if ($LASTEXITCODE -ne 0) { throw 'Unable to save the bootstrap Key Vault name.' }

$sourceValuesJson = azd env get-values --output json
if ($LASTEXITCODE -ne 0) { throw 'Unable to read source VM deployment settings.' }
Initialize-Lab04SourceVm -Values (($sourceValuesJson -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable)

if ($deployVirtualMachines -and -not (Get-AzdValue -Name LAB04_VM_ADMIN_PASSWORD)) {
    $vaultName = $null
    $password = $null
    if ($environmentName) {
        $vaults = @(az keyvault list --output json | ConvertFrom-Json)
        if ($LASTEXITCODE -ne 0) { throw 'Unable to check for an existing Lab 04 Key Vault.' }
        $vaultName = $vaults | Where-Object name -EQ $keyVaultName | Select-Object -First 1 -ExpandProperty name
    }

    if ($vaultName) {
        $passwordSecretName = az keyvault secret list `
            --vault-name $vaultName `
            --query "[?name=='vm-admin-password'].name | [0]" `
            --output tsv
        if ($LASTEXITCODE -ne 0) {
            throw "Unable to inspect VM credentials in Key Vault '$vaultName'."
        }
        if ($passwordSecretName) {
            $password = az keyvault secret show `
                --vault-name $vaultName `
                --name $passwordSecretName `
                --query value `
                --output tsv
            if ($LASTEXITCODE -ne 0 -or -not $password) {
                throw "Unable to recover the existing VM password from Key Vault '$vaultName'."
            }
        }
    }

    if (-not $password) {
        $alphabet = 'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789!@$%*-_=+'
        $randomBytes = [byte[]]::new(32)
        [Security.Cryptography.RandomNumberGenerator]::Fill($randomBytes)
        $password = -join ($randomBytes | ForEach-Object { $alphabet[$_ % $alphabet.Length] })
        $randomBytes = $null
    }

    azd env set LAB04_VM_ADMIN_PASSWORD $password
    $password = $null
}

$computeStatus = $deployVirtualMachines ? 'enabled' : 'disabled'
Write-Host "Lab 04 AZD configuration is ready. Database mode: $databaseMode. VMs and Bastion: $computeStatus."
}

try { Invoke-Lab04PreProvision }
catch {
    $failure = $_
    if ($script:credentialValues) {
        try { Clear-Lab04SourceVmCredentials -Values $script:credentialValues }
        catch { throw "$($failure.Exception.Message) Source credential cleanup failed: $($_.Exception.Message)" }
    }
    throw $failure
}
