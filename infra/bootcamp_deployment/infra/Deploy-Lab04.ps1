[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$SubscriptionId,

    [ValidateLength(1, 57)]
    [ValidatePattern('^[a-zA-Z0-9-]+$')]
    [string]$EnvironmentName = 'lab04-direct',

    [ValidateLength(1, 64)]
    [ValidatePattern('^[a-zA-Z0-9._()\-]+$')]
    [string]$DeploymentName,

    [ValidatePattern('^[a-z0-9]+$')]
    [string]$PrimaryLocation = 'centralus',

    [ValidatePattern('^[a-z0-9]+$')]
    [string]$DeploymentLocation = $PrimaryLocation,

    [ValidatePattern('^[a-z0-9]+$')]
    [string]$SecondaryLocation = 'centralus',

    [ValidatePattern('^[a-z0-9]+$')]
    [string]$ApplicationLocation = 'centralus',

    [ValidateLength(3, 18)]
    [ValidatePattern('(?-i)^(?!.*--)[a-z0-9][a-z0-9-]{1,16}[a-z0-9]$')]
    [string]$Prefix = 'caldova-lab04',

    [ValidateSet('azureSql')]
    [string]$DatabaseMode = 'azureSql',

    [switch]$DeployVirtualMachines,

    [ValidatePattern('^[a-zA-Z0-9_]+$')]
    [string]$VmSize = 'Standard_D2_v5',

    [switch]$UsePrivateNetworkForDatabaseImport,

    [switch]$UseTemporaryPolicyExemptionForDatabaseImport,

    [switch]$SqlPublicAccessEnabled,

    [switch]$SqlUseTemporaryPolicyExemption,

    [string]$SqlPublicIpAddress,

    [ValidateSet('Validate', 'WhatIf', 'Deploy')]
    [string]$Action = 'WhatIf',

    [string]$VmAdminUsername = 'labadmin',

    [securestring]$VmAdminPassword,

    [string]$SqlEntraAdminLogin
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$defaults = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'deployment.defaults.json') -Raw |
    ConvertFrom-Json -AsHashtable
foreach ($mapping in @{
    Prefix='LAB04_PREFIX'; PrimaryLocation='LAB04_PRIMARY_LOCATION'
    SecondaryLocation='LAB04_SECONDARY_LOCATION'; ApplicationLocation='LAB04_APPLICATION_LOCATION'
    DatabaseMode='LAB04_DATABASE_MODE'; VmSize='LAB04_VM_SIZE'
    VmAdminUsername='LAB04_VM_ADMIN_USERNAME'; DeployVirtualMachines='LAB04_DEPLOY_VIRTUAL_MACHINES'
    UsePrivateNetworkForDatabaseImport='LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK'
    UseTemporaryPolicyExemptionForDatabaseImport='LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION'
    SqlPublicAccessEnabled='LAB04_SQL_PUBLIC_ACCESS_ENABLED'
    SqlUseTemporaryPolicyExemption='LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION'
}.GetEnumerator()) {
    if (-not $PSBoundParameters.ContainsKey($mapping.Key)) {
        Set-Variable -Name $mapping.Key -Value $defaults[$mapping.Value]
    }
}
if (-not $PSBoundParameters.ContainsKey('DeploymentLocation')) { $DeploymentLocation = $PrimaryLocation }

function Get-RequiredDeploymentOutput {
    param(
        [Parameter(Mandatory)][object]$Outputs,
        [Parameter(Mandatory)][string]$Name
    )

    $property = $Outputs.PSObject.Properties[$Name]
    $value = if ($property) {
        $property.Value.value
    }
    else {
        $null
    }
    if ([string]::IsNullOrWhiteSpace("$value")) {
        throw "Deployment output '$Name' was not returned."
    }

    return [string]$value
}

function Get-HttpStatusSummary {
    param(
        [Parameter(Mandatory)][object]$Response
    )

    $description = $null
    foreach ($propertyName in @('StatusDescription', 'ReasonPhrase')) {
        $property = $Response.PSObject.Properties[$propertyName]
        if ($property -and -not [string]::IsNullOrWhiteSpace("$($property.Value)")) {
            $description = [string]$property.Value
            break
        }
    }

    $summary = "HTTP $([int]$Response.StatusCode)"
    if ($description) {
        $summary += " $description"
    }

    return $summary
}

function Approve-FrontDoorPrivateLink {
    param(
        [Parameter(Mandatory)][string]$DeploymentName
    )

    $outputs = az deployment sub show `
        --name $DeploymentName `
        --query properties.outputs `
        --output json | ConvertFrom-Json

    $environmentId = Get-RequiredDeploymentOutput `
        -Outputs $outputs `
        -Name 'LAB04_CONTAINER_APPS_ENVIRONMENT_ID'
    $originId = Get-RequiredDeploymentOutput `
        -Outputs $outputs `
        -Name 'FRONT_DOOR_ORIGIN_ID'
    $requestMessage = Get-RequiredDeploymentOutput `
        -Outputs $outputs `
        -Name 'FRONT_DOOR_PRIVATE_LINK_REQUEST_MESSAGE'
    $endpointHostName = Get-RequiredDeploymentOutput `
        -Outputs $outputs `
        -Name 'FRONT_DOOR_ENDPOINT'

    $connectionApproved = $false
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        $connections = @(
            az network private-endpoint-connection list `
                --id $environmentId `
                --output json | ConvertFrom-Json
        )

        $unknownPending = @(
            $connections | Where-Object {
                $_.properties.privateLinkServiceConnectionState.status -eq 'Pending' -and
                $_.properties.privateLinkServiceConnectionState.description -ne $requestMessage
            }
        )
        if ($unknownPending.Count -gt 0) {
            throw 'Unknown pending private endpoint connection detected. No connection was approved.'
        }

        $expectedConnections = @(
            $connections | Where-Object {
                $_.properties.privateLinkServiceConnectionState.description -eq $requestMessage -and
                $_.properties.privateLinkServiceConnectionState.status -in @('Pending', 'Approved')
            }
        )
        if ($expectedConnections.Count -gt 1) {
            throw 'Multiple private endpoint connections match the expected Front Door request.'
        }

        if ($expectedConnections.Count -eq 1) {
            $connection = $expectedConnections[0]
            if ($connection.properties.privateLinkServiceConnectionState.status -eq 'Pending') {
                az network private-endpoint-connection approve `
                    --id $connection.id `
                    --description $requestMessage `
                    --output none
            }

            $connectionStatus = az network private-endpoint-connection show `
                --id $connection.id `
                --query properties.privateLinkServiceConnectionState.status `
                --output tsv
            if ($connectionStatus -eq 'Approved') {
                $connectionApproved = $true
                break
            }
        }

        Start-Sleep -Seconds 15
    }

    if (-not $connectionApproved) {
        throw 'The expected Front Door Private Link request was not approved within five minutes.'
    }

    $originHostName = az resource show `
        --ids $originId `
        --api-version 2024-02-01 `
        --query properties.hostName `
        --output tsv
    if ([string]::IsNullOrWhiteSpace($originHostName)) {
        throw 'The expected Front Door origin could not be verified.'
    }

    $endpointReady = $false
    $endpointUri = "https://$endpointHostName/"
    $lastProbeFailure = 'No HTTP response was received.'
    for ($attempt = 1; $attempt -le 60; $attempt++) {
        try {
            $response = Invoke-WebRequest `
                -Uri $endpointUri `
                -Method Get `
                -TimeoutSec 15 `
                -UseBasicParsing
            if ([int]$response.StatusCode -ge 200 -and [int]$response.StatusCode -lt 400) {
                $endpointReady = $true
                break
            }
            $lastProbeFailure = Get-HttpStatusSummary -Response $response
        }
        catch {
            $webResponse = $_.Exception.Response
            if ($webResponse) {
                $lastProbeFailure = Get-HttpStatusSummary -Response $webResponse
            }
            else {
                $lastProbeFailure = $_.Exception.Message
            }
        }

        Start-Sleep -Seconds 30
    }

    if (-not $endpointReady) {
        throw "Front Door endpoint '$endpointUri' did not become healthy within 30 minutes. Last probe: $lastProbeFailure"
    }

    Write-Host "Front Door Private Link is approved and '$endpointUri' is ready."
}

if (-not (Get-Command az -ErrorAction SilentlyContinue)) {
    throw "Azure CLI 'az' was not found on PATH."
}

if ($SqlPublicAccessEnabled -and ($UsePrivateNetworkForDatabaseImport -or $UseTemporaryPolicyExemptionForDatabaseImport)) {
    throw 'Deployment-IP-only public access cannot be combined with private import or temporary policy exemption.'
}
if ($SqlUseTemporaryPolicyExemption -and -not $SqlPublicAccessEnabled) {
    throw '-SqlUseTemporaryPolicyExemption requires -SqlPublicAccessEnabled.'
}
az account set --subscription $SubscriptionId
if ($LASTEXITCODE -ne 0) {
    throw "Unable to select Azure subscription '$SubscriptionId'. Reauthenticate with 'az login' and verify that the subscription is accessible."
}

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\scripts\Lab04Hyperscale.ps1')
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\scripts\Lab04SqlPublicAccess.ps1')
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\scripts\Lab04SqlPolicyTag.ps1')
$projectRoot = Split-Path -Parent $PSScriptRoot
$policyStatePath = Get-Lab04SqlPolicyStatePath -ProjectRoot $projectRoot -EnvironmentName $EnvironmentName
if ((Test-Path -LiteralPath $policyStatePath) -and -not $SqlUseTemporaryPolicyExemption) {
    throw 'SQL policy-tag cleanup is pending. Restore the original server tag before provisioning without the temporary exception.'
}
$deploymentIp = Initialize-Lab04PersistentSqlAccess `
    -Values @{
        LAB04_SQL_PUBLIC_ACCESS_ENABLED = [bool]$SqlPublicAccessEnabled
        LAB04_SQL_PUBLIC_IP_ADDRESS = $SqlPublicIpAddress
    } `
    -SubscriptionId $SubscriptionId -EnvironmentName $EnvironmentName
Test-Lab04FreshHyperscaleEnvironment -EnvironmentName $EnvironmentName

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'assets\scripts\Lab04ResourceProviders.ps1')
Initialize-Lab04ResourceProviders -SubscriptionId $SubscriptionId `
    -IncludeTargetCompute:$DeployVirtualMachines -RegisterMissing:($Action -eq 'Deploy')

$tenantId = az account show --query tenantId --output tsv
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($tenantId)) {
    throw "Unable to determine the tenant for Azure subscription '$SubscriptionId'. Reauthenticate with 'az login' and rerun the deployment."
}

$reauthenticationMessage = "Run 'az login --tenant $tenantId', select subscription '$SubscriptionId', and rerun the deployment. If browser authentication is unavailable, add '--use-device-code'."
if ($SqlEntraAdminLogin) {
    try {
        $sqlAdminJson = az ad user show `
            --id $SqlEntraAdminLogin `
            --query '{id:id,login:userPrincipalName}' `
            --output json
        if ($LASTEXITCODE -ne 0) {
            throw "Azure CLI exited with code $LASTEXITCODE."
        }
        $sqlAdmin = $sqlAdminJson | ConvertFrom-Json
    }
    catch {
        throw "Unable to resolve SQL administrator '$SqlEntraAdminLogin' as a Microsoft Entra user. Verify the user principal name. $reauthenticationMessage"
    }
}
else {
    try {
        $sqlAdminJson = az ad signed-in-user show `
            --query '{id:id,login:userPrincipalName}' `
            --output json
        if ($LASTEXITCODE -ne 0) {
            throw "Azure CLI exited with code $LASTEXITCODE."
        }
        $sqlAdmin = $sqlAdminJson | ConvertFrom-Json
    }
    catch {
        throw "Unable to resolve the signed-in Microsoft Entra user. $reauthenticationMessage Alternatively, supply -SqlEntraAdminLogin with a user principal name."
    }
}

if (
    $null -eq $sqlAdmin -or
    $null -eq $sqlAdmin.PSObject.Properties['id'] -or
    $null -eq $sqlAdmin.PSObject.Properties['login'] -or
    [string]::IsNullOrWhiteSpace("$($sqlAdmin.id)") -or
    [string]::IsNullOrWhiteSpace("$($sqlAdmin.login)")
) {
    throw 'The selected Microsoft Entra SQL administrator did not return both an object ID and user principal name.'
}

$SqlEntraAdminObjectId = [string]$sqlAdmin.id
$SqlEntraAdminLogin = [string]$sqlAdmin.login
$parsedObjectId = [guid]::Empty
if (-not [guid]::TryParse($SqlEntraAdminObjectId, [ref]$parsedObjectId)) {
    throw "The resolved SQL administrator object ID must be a GUID. Received '$SqlEntraAdminObjectId'."
}

$plainTextPassword = ''
if ($DeployVirtualMachines -and -not $VmAdminPassword) {
    $VmAdminPassword = Read-Host 'Enter a strong VM administrator password' -AsSecureString
}

if ($VmAdminPassword) {
    $plainTextPassword = [Net.NetworkCredential]::new('', $VmAdminPassword).Password
}

if ($DeployVirtualMachines) {
    if (
        $plainTextPassword.Length -lt 12 -or
        $plainTextPassword.Length -gt 72 -or
        $plainTextPassword -notmatch '[a-z]' -or
        $plainTextPassword -notmatch '[A-Z]' -or
        $plainTextPassword -notmatch '[0-9]' -or
        $plainTextPassword -notmatch '[!@$%*_\-+=]' -or
        $plainTextPassword -notmatch '^[a-zA-Z0-9!@$%*_\-+=]+$' -or
        $plainTextPassword.IndexOf(
            $VmAdminUsername,
            [StringComparison]::OrdinalIgnoreCase
        ) -ge 0
    ) {
        $plainTextPassword = $null
        throw 'The VM password must be 12-72 characters, exclude the username, and contain lowercase, uppercase, numeric, and ! @ $ % * _ - + = characters only.'
    }
}

$templateFile = Join-Path $PSScriptRoot 'main.bicep'
. (Join-Path $projectRoot 'infra\single-vm\scripts\Lab.KeyVault.ps1')
$keyVaultName = Resolve-Lab04BootstrapKeyVaultName -SubscriptionId $SubscriptionId `
    -ProjectRoot $projectRoot -EnvironmentName $EnvironmentName -Prefix $Prefix
$armDeploymentName = if ($DeploymentName) {
    $DeploymentName
}
else {
    "$EnvironmentName-deploy"
}
$deploymentParameters = @(
    "environmentName=$EnvironmentName"
    "keyVaultName=$keyVaultName"
    "primaryLocation=$PrimaryLocation"
    "secondaryLocation=$SecondaryLocation"
    "applicationLocation=$ApplicationLocation"
    "prefix=$Prefix"
    "databaseMode=$DatabaseMode"
    "sqlPublicAccessEnabled=$($SqlPublicAccessEnabled.IsPresent.ToString().ToLowerInvariant())"
    "sqlUseTemporaryPolicyExemption=$($SqlUseTemporaryPolicyExemption.IsPresent.ToString().ToLowerInvariant())"
    "sqlDeploymentIpAddress=$deploymentIp"
    "deployVirtualMachines=$($DeployVirtualMachines.IsPresent.ToString().ToLowerInvariant())"
    "vmSize=$VmSize"
    "sqlEntraAdminObjectId=$SqlEntraAdminObjectId"
    "sqlEntraAdminLogin=$SqlEntraAdminLogin"
    "vmAdminUsername=$VmAdminUsername"
    if ($VmAdminPassword) {
        "vmAdminPassword=$plainTextPassword"
    }
)

$policyTagPrepared = $false
if ($SqlUseTemporaryPolicyExemption -and $Action -eq 'Deploy') {
    Initialize-Lab04SqlPolicyTag -ProjectRoot $projectRoot -SubscriptionId $SubscriptionId `
        -EnvironmentName $EnvironmentName -IpAddress $deploymentIp
    $policyTagPrepared = $true
}
$deploymentFailure = $null
try {
    $deploymentCommand = switch ($Action) {
        'Validate' { 'validate' }
        'WhatIf' { 'what-if' }
        'Deploy' { 'create' }
    }
    $arguments = @(
        'deployment'
        'sub'
        $deploymentCommand
        '--name'
        $armDeploymentName
        '--location'
        $DeploymentLocation
        '--template-file'
        $templateFile
        '--parameters'
    ) + $deploymentParameters
    if ($Action -eq 'Deploy') {
        $arguments += '--confirm-with-what-if'
    }

    & az @arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Azure deployment action '$Action' failed with exit code $LASTEXITCODE."
    }

    if ($Action -eq 'Deploy') {
        Approve-FrontDoorPrivateLink -DeploymentName $armDeploymentName
        $importScriptPath = Join-Path `
            (Split-Path -Parent $PSScriptRoot) `
            'assets\scripts\Import-Lab04Database.ps1'
        & $importScriptPath -DeploymentName $armDeploymentName `
            -UsePrivateNetwork:$UsePrivateNetworkForDatabaseImport `
            -UseTemporaryPolicyExemption:$UseTemporaryPolicyExemptionForDatabaseImport `
            -SqlPublicIpAddress $SqlPublicIpAddress

        $configureScriptPath = Join-Path `
            (Split-Path -Parent $PSScriptRoot) `
            'assets\scripts\Configure-Lab04GitHub.ps1'
        Write-Host ''
        Write-Host "Subscription deployment name: $armDeploymentName"
        Write-Host 'Optional GitHub OIDC setup (run from this Git checkout):'
        Write-Host "& '$configureScriptPath' -SubscriptionId '$SubscriptionId' -DeploymentName '$armDeploymentName' -RequiredReviewer '<github-user-login>' -DeploymentBranch 'main'"
    }
}
catch { $deploymentFailure = $_ }
finally {
    $plainTextPassword = $null
    if ($policyTagPrepared) {
        try {
            Restore-Lab04SqlPolicyTag -ProjectRoot $projectRoot -SubscriptionId $SubscriptionId `
                -EnvironmentName $EnvironmentName -VerifyPublicAccess
        }
        catch {
            if ($deploymentFailure) { throw "$($deploymentFailure.Exception.Message) SQL policy-tag cleanup/verification failed: $($_.Exception.Message)" }
            throw
        }
    }
}
if ($deploymentFailure) { throw $deploymentFailure }
