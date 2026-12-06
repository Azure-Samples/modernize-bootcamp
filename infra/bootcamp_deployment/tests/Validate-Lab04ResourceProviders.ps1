[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'assets\scripts\Lab04ResourceProviders.ps1')

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Action, [string]$Expected)
    try { & $Action }
    catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        return
    }
    throw "Expected error containing '$Expected'."
}

$subscription = '11111111-1111-1111-1111-111111111111'
$fixture = @{
    States = @{}
    Registered = [Collections.Generic.List[string]]::new()
    Checked = [Collections.Generic.List[string]]::new()
    Denied = $false
    Pending = $false
    QueryFails = $false
}
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'provider' -or
        $args[([array]::IndexOf($args, '--subscription') + 1)] -ne $subscription) {
        throw "Unexpected command or subscription: $args"
    }
    $namespace = $args[([array]::IndexOf($args, '--namespace') + 1)]
    if ($args[1] -eq 'show') {
        $fixture.Checked.Add($namespace)
        if ($fixture.QueryFails) { $global:LASTEXITCODE = 1; return 'SubscriptionNotFound' }
        if ($fixture.States.ContainsKey($namespace)) { return $fixture.States[$namespace] }
        return 'Registered'
    }
    if ($args[1] -eq 'register') {
        Assert-True ($args -contains '--wait') 'Registration must wait for completion.'
        $fixture.Registered.Add($namespace)
        if ($fixture.Denied) { $global:LASTEXITCODE = 1; return 'AuthorizationFailed' }
        $fixture.States[$namespace] = if ($fixture.Pending) { 'Registering' } else { 'Registered' }
        return
    }
    throw "Unexpected provider command: $args"
}

Initialize-Lab04ResourceProviders -SubscriptionId $subscription -RegisterMissing
Assert-True ($fixture.Registered.Count -eq 0) 'Registered providers must not be re-registered.'
Assert-True (-not ($fixture.Checked -contains 'Microsoft.Compute') -and
    -not ($fixture.Checked -contains 'Microsoft.Storage')) 'Target-only deployment without VMs must not require source providers.'

$fixture.Checked.Clear()
$fixture.States['Microsoft.Sql'] = 'NotRegistered'
Initialize-Lab04ResourceProviders -SubscriptionId $subscription -IncludeSourceVm -RegisterMissing
Assert-True (($fixture.Registered -join ',') -eq 'Microsoft.Sql') 'Only missing providers must be registered.'
Assert-True (@($fixture.Checked | Where-Object { $_ -eq 'Microsoft.Sql' }).Count -eq 2) 'Registration must be read back.'
Assert-True ($fixture.Checked -contains 'Microsoft.Compute' -and
    $fixture.Checked -contains 'Microsoft.Storage' -and
    $fixture.Checked -contains 'Microsoft.DevTestLab') 'Combined deployment must check source preflight dependencies.'

$fixture.Checked.Clear()
Initialize-Lab04ResourceProviders -SubscriptionId $subscription -IncludeTargetCompute
Assert-True ($fixture.Checked -contains 'Microsoft.Compute' -and
    -not ($fixture.Checked -contains 'Microsoft.Storage')) 'Optional target VMs require Compute without requiring source storage.'

$fixture.Registered.Clear()
$fixture.States['Microsoft.Sql'] = 'NotRegistered'
Assert-Throws { Initialize-Lab04ResourceProviders -SubscriptionId $subscription } 'does not register providers'
Assert-True ($fixture.Registered.Count -eq 0) 'Check-only validation must not mutate provider registrations.'

$fixture.Denied = $true
Assert-Throws {
    Initialize-Lab04ResourceProviders -SubscriptionId $subscription -RegisterMissing
} 'AuthorizationFailed'
$fixture.Denied = $false
$fixture.Pending = $true
Assert-Throws {
    Initialize-Lab04ResourceProviders -SubscriptionId $subscription -RegisterMissing
} 'did not reach Registered'
$fixture.QueryFails = $true
Assert-Throws {
    Initialize-Lab04ResourceProviders -SubscriptionId $subscription -RegisterMissing
} 'Unable to check'

& {
    $providerMock = (Get-Command az).ScriptBlock
    $fixture.QueryFails = $false
    $fixture.Pending = $false
    $fixture.States.Clear()
    $fixture.Values = @{
        AZURE_SUBSCRIPTION_ID = $subscription
        AZURE_ENV_NAME = 'provider-test'
    }
    $fixture.Account = $subscription
    $fixture.SourceInitialized = $false
    $fixture.PolicyPrepared = $false
    $fixture.CredentialsCollected = $false
    $fixture.CredentialsCleared = 0
    $fixture.FailPolicyPreparation = $false
    $fixture.FailCredentialCleanup = $false
    $fixture.PolicyStatePath = Join-Path ([IO.Path]::GetTempPath()) "absent-policy-$([guid]::NewGuid().ToString('N')).json"
    function azd {
        $global:LASTEXITCODE = 0
        if ($args[0] -ne 'env') { throw "Unexpected AZD command: $args" }
        switch ($args[1]) {
            'get-value' {
                if (-not $fixture.Values.ContainsKey($args[2])) { $global:LASTEXITCODE = 1; return }
                return $fixture.Values[$args[2]]
            }
            'set' { $fixture.Values[$args[2]] = $args[3]; return }
            'get-values' { return $fixture.Values | ConvertTo-Json }
            default { throw "Unexpected AZD environment command: $args" }
        }
    }
    function az {
        $global:LASTEXITCODE = 0
        if ($args[0] -eq 'provider') { return & $providerMock @args }
        $command = $args -join ' '
        if ($command -like 'account show*--query id*') { return $fixture.Account }
        if ($command -like 'account show*--query tenantId*') { return 'tenant' }
        if ($command -like 'resource list*') { return '[]' }
        if ($command -like 'ad signed-in-user show*') { return '{"id":"operator","login":"operator@example.com"}' }
        throw "Unexpected preprovision Azure command: $command"
    }
    function sqlcmd { $global:LASTEXITCODE = 0; 'ActiveDirectoryAzCli' }
    function Invoke-RestMethod { param($Uri, $TimeoutSec) '203.0.113.10' }
    function Import-Module { param($Name, [switch]$Force) }
    function Join-Path {
        param($Path, $ChildPath)
        if ($ChildPath -eq 'assets\scripts\Lab04SqlPolicyTag.ps1') {
            return {
                function Get-Lab04SqlPolicyStatePath {
                    param($ProjectRoot, $EnvironmentName)
                    return $fixture.PolicyStatePath
                }
                function Initialize-Lab04SqlPolicyTag {
                    param($ProjectRoot, $SubscriptionId, $EnvironmentName, $IpAddress)
                    Assert-True $fixture.CredentialsCollected 'Source password collection must precede SQL policy preparation.'
                    $fixture.PolicyPrepared = $true
                    if ($fixture.FailPolicyPreparation) { throw 'Fixture policy preparation failed.' }
                }
            }
        }
        if ($ChildPath -eq 'infra\single-vm\scripts\Lab.KeyVault.ps1') {
            return {
                function Resolve-Lab04BootstrapKeyVaultName {
                    param($SubscriptionId, $ProjectRoot, $EnvironmentName, $Prefix)
                    return 'kv-fixture-bootstrap'
                }
            }
        }
        return Microsoft.PowerShell.Management\Join-Path $Path $ChildPath
    }
    function Initialize-Lab04SourceVm {
        param($Values)
        Assert-True ($fixture.Checked -contains 'Microsoft.Sql') 'Providers must be checked before source initialization.'
        $fixture.SourceInitialized = $true
    }
    function Get-Lab04SourceVmConfiguration { param($Values) return @{ Enabled=$true } }
    function Assert-Lab04SourceVmPrerequisites { param($Configuration) $fixture.PrerequisitesChecked=$true }
    function Initialize-Lab04SourceVmCredentials {
        param($Values)
        $fixture.CredentialsCollected = $Values.LAB04_DEPLOY_SOURCE_VM -eq 'true'
        if ($fixture.CredentialsCollected) {
            Assert-True (-not $fixture.PolicyPrepared -and $fixture.Checked.Count -eq 0) 'Early source credentials must be collected before policy preparation or provider registration.'
        }
    }
    function Clear-Lab04SourceVmCredentials {
        param($Values)
        $fixture.CredentialsCleared++
        if ($fixture.FailCredentialCleanup) { throw 'Fixture credential cleanup failed.' }
    }

    $preprovision = Join-Path $root 'infra\hooks\preprovision.ps1'
    $fixture.Checked.Clear()
    $fixture.States['Microsoft.Sql'] = 'NotRegistered'
    & $preprovision
    Assert-True ($fixture.SourceInitialized -and
        $fixture.States['Microsoft.Sql'] -eq 'Registered' -and
        $fixture.Checked -contains 'Microsoft.Storage') 'The actual AZD hook must register providers and include the default source dependencies.'
    Assert-True ($fixture.Values.LAB04_VM_SIZE -eq 'Standard_D2_v5' -and
        $fixture.Values.LAB04_SOURCE_VM_LOCATION -eq 'westus2' -and
        $fixture.Values.LAB04_SOURCE_VM_BACPAC_PATH -eq '..\..\data\eshop.bacpac' -and
        $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED -eq 'true' -and
        $fixture.Values.LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION -eq 'true' -and
        $fixture.Values.LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION -eq 'true' -and
        $fixture.PolicyPrepared) 'The actual hook must default both provisioning exclusions to true and prepare SQL cleanup.'

    $fixture.Checked.Clear()
    $fixture.PolicyPrepared = $false
    $fixture.FailPolicyPreparation = $true
    Assert-Throws { & $preprovision } 'Fixture policy preparation failed'
    Assert-True ($fixture.CredentialsCleared -eq 1 -and $fixture.Checked.Count -eq 0) 'Handled preprovision failure must clear the credential handoff before any provider registration.'
    $fixture.PolicyPrepared = $false
    $fixture.FailCredentialCleanup = $true
    Assert-Throws { & $preprovision } 'Fixture policy preparation failed*Source credential cleanup failed: Fixture credential cleanup failed'
    $fixture.FailCredentialCleanup = $false
    $fixture.FailPolicyPreparation = $false

    $fixture.Values.LAB04_DEPLOY_SOURCE_VM = 'false'
    $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED = 'false'
    $fixture.Values.LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION = 'false'
    $fixture.Values.LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION = 'false'
    $fixture.PolicyPrepared = $false
    $fixture.Values.LAB04_SOURCE_VM_DEPLOY_WEBSITE = 'false'
    $fixture.Values.AZURE_LOCATION = 'eastus2'
    $fixture.Checked.Clear()
    & $preprovision
    Assert-True (-not $fixture.CredentialsCollected) 'Source opt-out must not collect source passwords.'
    Assert-True (-not ($fixture.Checked -contains 'Microsoft.Compute') -and
        -not ($fixture.Checked -contains 'Microsoft.Storage')) 'The actual target-only hook must omit optional VM providers.'
    Assert-True ($fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED -eq 'false' -and
        $fixture.Values.LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION -eq 'false' -and
        $fixture.Values.LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION -eq 'false' -and
        -not $fixture.PolicyPrepared -and
        $fixture.Values.LAB04_SOURCE_VM_DEPLOY_WEBSITE -eq 'false' -and
        $fixture.Values.AZURE_LOCATION -eq 'eastus2') 'Explicit false values and deployment metadata locations must not be overwritten.'
    $fixture.Values.LAB04_VM_SIZE = ''
    Assert-Throws { & $preprovision } 'LAB04_VM_SIZE must not be empty'

    $fixture.Values.LAB04_VM_SIZE = 'Standard D4s v5'
    Assert-Throws { & $preprovision } 'LAB04_VM_SIZE must be'
    $fixture.Values.LAB04_VM_SIZE = 'Standard_D4s_v5'
    & $preprovision

    $fixture.Account = '22222222-2222-2222-2222-222222222222'
    $fixture.Checked.Clear()
    Assert-Throws { & $preprovision } 'Select the AZD subscription'
    Assert-True ($fixture.Checked.Count -eq 0) 'A subscription mismatch must fail before provider changes.'
}

& {
    $fixture = @{ Captured=$null }
    function az {
        $fixture.Captured = @{
            Public=(Get-Variable SqlPublicAccessEnabled -Scope 1).Value.IsPresent
            SqlException=(Get-Variable SqlUseTemporaryPolicyExemption -Scope 1).Value.IsPresent
            VmSize=(Get-Variable VmSize -Scope 1).Value
            Primary=(Get-Variable PrimaryLocation -Scope 1).Value
            Metadata=(Get-Variable DeploymentLocation -Scope 1).Value
        }
        throw 'Captured direct defaults before Azure operations.'
    }
    $direct = Join-Path $root 'infra\Deploy-Lab04.ps1'
    Assert-Throws { & $direct -SubscriptionId $subscription } 'Captured direct defaults'
    Assert-True ($fixture.Captured.Public -and $fixture.Captured.SqlException -and
        $fixture.Captured.VmSize -eq 'Standard_D2_v5') 'Direct deployment must resolve the shared public-access and SQL-exclusion defaults with proper switch types.'
    Assert-Throws {
        & $direct -SubscriptionId $subscription -SqlPublicAccessEnabled:$false -SqlUseTemporaryPolicyExemption:$false -VmSize Standard_D8s_v5 `
            -PrimaryLocation westus2 -DeploymentLocation eastus2
    } 'Captured direct defaults'
    Assert-True (-not $fixture.Captured.Public -and -not $fixture.Captured.SqlException -and
        $fixture.Captured.VmSize -eq 'Standard_D8s_v5' -and
        $fixture.Captured.Primary -eq 'westus2' -and $fixture.Captured.Metadata -eq 'eastus2') 'Explicit direct false, SKU and both location overrides must survive default resolution.'
}

Write-Host 'Resource provider registration, permissions, optional scope and read-back checks passed.'
