[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$module = Import-Module (Join-Path $root 'infra\hooks\SourceVm.psm1') -Force -PassThru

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
    throw "Expected an error containing '$Expected'."
}

$values = @{
    AZURE_SUBSCRIPTION_ID = '11111111-1111-1111-1111-111111111111'
    AZURE_ENV_NAME = 'source-test'
    LAB04_PRIMARY_LOCATION = 'centralus'
}
$default = Get-Lab04SourceVmConfiguration $values
Assert-True ($default.Enabled -and -not $default.Tracked) 'Source deployment must default to enabled without claiming existing ownership.'
Assert-True ($default.Arguments.Location -eq 'westus2') 'Source must use the reviewed deployment region by default.'
Assert-True $default.Arguments.UseTemporaryPolicyExemption 'Integrated source deployment must use the shared true policy-exclusion default.'
$repositoryRoot = Split-Path -Parent (Split-Path -Parent $root)
Assert-True ($default.Arguments.BacpacPath -eq [IO.Path]::GetFullPath(
    (Join-Path $repositoryRoot 'data\eshop.bacpac'))) 'Integrated BACPAC must resolve from the repository root after deployment relocation.'
Assert-True (Test-Path -LiteralPath $default.Arguments.BacpacPath -PathType Leaf) 'The default integrated BACPAC must exist in this repository.'
$relativeBacpac = @{} + $values + @{ LAB04_SOURCE_VM_BACPAC_PATH = '..\..\data\eshop.bacpac' }
Push-Location ([IO.Path]::GetTempPath())
try {
    Assert-True ((Get-Lab04SourceVmConfiguration $relativeBacpac).Arguments.BacpacPath -eq
        $default.Arguments.BacpacPath) 'A saved relative BACPAC path must resolve from the deployment project, not the current directory, on every host.'
} finally { Pop-Location }

$disabled = Get-Lab04SourceVmConfiguration @{ LAB04_DEPLOY_SOURCE_VM = 'false' }
Assert-True (-not $disabled.Enabled -and -not $disabled.Tracked) 'Fresh opt-out must not require source prerequisites.'
foreach ($invalid in '', 'yes') {
    Assert-Throws { Get-Lab04SourceVmConfiguration (@{} + $values + @{ LAB04_DEPLOY_SOURCE_VM = $invalid }) } 'LAB04_DEPLOY_SOURCE_VM'
}
Assert-Throws {
    Get-Lab04SourceVmConfiguration (@{} + $values + @{ LAB04_SOURCE_VM_ENABLE_RDP = 'yes' })
} 'LAB04_SOURCE_VM_ENABLE_RDP'
Assert-Throws {
    Get-Lab04SourceVmConfiguration (@{} + $values + @{ LAB04_SOURCE_VM_DEPLOYER_ADDRESS_PREFIX = '0.0.0.0/0' })
} 'explicit IPv4 /32'
Assert-Throws {
    Get-Lab04SourceVmConfiguration (@{} + $values + @{ LAB04_SOURCE_VM_RESOURCE_GROUP = 'unrelated-group' })
} 'will not be adopted'

$overrides = @{} + $values + @{
    LAB04_SOURCE_VM_LOCATION = 'westus2'
    LAB04_SOURCE_VM_SIZE = 'Standard_D8s_v5'
    LAB04_SOURCE_VM_BACPAC_PATH = 'data\custom.bacpac'
    LAB04_SOURCE_VM_SQL_ADMIN_LOGIN = 'sourceadmin'
    LAB04_SOURCE_VM_ENABLE_RDP = 'true'
    LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION = 'true'
    LAB04_SOURCE_VM_DEPLOYER_ADDRESS_PREFIX = '203.0.113.10/32'
    LAB04_SOURCE_VM_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES = '203.0.113.11/32,203.0.113.12/32'
}
$configured = Get-Lab04SourceVmConfiguration $overrides
Assert-True ($configured.Arguments.Location -eq 'westus2' -and
    $configured.Arguments.VmSize -eq 'Standard_D8s_v5' -and
    $configured.Arguments.SqlAdminLogin -eq 'sourceadmin' -and
    $configured.Arguments.EnableManagementRdp -and
    $configured.Arguments.UseTemporaryPolicyExemption -and
    $configured.Arguments.AdditionalDeployerAddressPrefix.Count -eq 2) 'Source settings must map to existing deployment arguments.'
Assert-True ($configured.Arguments.ResourceGroupName -eq $default.Arguments.ResourceGroupName) 'Non-identity settings must not change source names.'
Assert-True ($configured.Arguments.BacpacPath -eq
    [IO.Path]::GetFullPath((Join-Path $root 'data\custom.bacpac'))) 'Explicit BACPAC overrides must still resolve from the parent project.'
$otherSubscription = @{} + $values
$otherSubscription.AZURE_SUBSCRIPTION_ID = '22222222-2222-2222-2222-222222222222'
Assert-True ((Get-Lab04SourceVmConfiguration $otherSubscription).Arguments.ResourceGroupName -ne
    $default.Arguments.ResourceGroupName) 'Separate subscriptions must have separate names.'

# Mock external boundaries inside the module; no Azure resources or local build artifacts are created.
& $module {
    $script:accountId = '11111111-1111-1111-1111-111111111111'
    $script:group = $null
    $script:settings = @{}
    $script:deploymentRecords = @()
    $script:trackedResources = @()
    $script:deploymentCalls = 0
    $script:failSource = $false
    function script:Read-Lab04SourceVmCredentials {
        param($Values)
        return @{
            AdminPassword = ConvertTo-SecureString 'fixture-Windows-password' -AsPlainText -Force
            SqlAdminPassword = ConvertTo-SecureString 'fixture-SQL-password' -AsPlainText -Force
        }
    }
    function script:Invoke-SingleVmAzure {
        param([string[]]$Arguments)
        switch ("$($Arguments[0]) $($Arguments[1])") {
            'account show' { return [pscustomobject]@{ id = $script:accountId } }
            'provider show' { return [pscustomobject]@{ registrationState = 'Registered' } }
            'vm list' { return }
            'deployment sub' {
                if ($Arguments[2] -eq 'list') {
                    if ($Arguments -contains '--query') { throw 'Deployment tag filtering must not depend on native CLI query quoting.' }
                    return $script:deploymentRecords
                }
                $script:shownDeployment = $Arguments[4]
                return [pscustomobject]@{ properties = [pscustomobject]@{ outputResources = $script:trackedResources } }
            }
            default { throw "Unexpected Azure command: $Arguments" }
        }
    }
    function script:Assert-SingleVmGroup {
        param($ResourceGroupName, $EnvironmentName, [switch]$AllowAbsent)
        return $script:group
    }
    $script:bacpacChecks = 0
    $script:buildChecks = 0
    $script:defaultArchive = $null
    function script:Resolve-LabWebsitePackagePath {
        param($ProjectRoot, $WebsitePackagePath)
        if ($WebsitePackagePath) { return $WebsitePackagePath }
        return $script:defaultArchive
    }
    function script:Assert-SingleVmBacpac { param($Path) $script:bacpacChecks++ }
    function script:Assert-LabWebsiteBuildTools { $script:buildChecks++; return 'build-tools-fixture' }
    function script:Assert-LabWebsitePackage { param($Path) $script:packageChecked = $Path }
    function script:Test-LabRegion { param($SubscriptionId, $Location, $VirtualMachines, $ExistingVirtualMachines) return @{ Ready = $true } }
    function script:azd {
        param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
        if ($Arguments[0] -ne 'env' -or $Arguments[1] -ne 'set') { throw 'Unexpected AZD command.' }
        $script:settings[$Arguments[2]] = $Arguments[3]
        $global:LASTEXITCODE = 0
    }
    $script:sourceDeploymentScript = {
        param($ResourceGroupName, $EnvironmentName, $Location, $BacpacPath, $VmSize,
            $SqlAdminLogin, $EnableManagementRdp, $UseTemporaryPolicyExemption,
            $DeployerAddressPrefix, $AdditionalDeployerAddressPrefix, $Confirm, $DeployWebsite, $WebsitePackagePath,
            [securestring]$AdminPassword, [securestring]$SqlAdminPassword)
        if (-not $AdminPassword -or -not $SqlAdminPassword) { throw 'Source deployment must receive both secured passwords without prompting.' }
        $script:deploymentCalls++
        $script:deploymentArguments = $PSBoundParameters
        if ($script:failSource) { throw 'Simulated guest bootstrap failure.' }
    }
}

$defaultArchive = Join-Path $root 'infra\single-vm\artifacts\LegacyWeb.zip'
& $module { param($Path) $script:defaultArchive = $Path } $defaultArchive
Assert-True ((Get-Lab04SourceVmConfiguration $values).Arguments.WebsitePackagePath -eq
    $defaultArchive) 'Integrated source deployment must use the repo-relative default ZIP when available.'
$customPackage = @{} + $values + @{ LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH = 'custom.zip' }
Assert-True ((Get-Lab04SourceVmConfiguration $customPackage).Arguments.WebsitePackagePath -eq
    [IO.Path]::GetFullPath('custom.zip', $root)) 'An explicit relative package must override the default and resolve from the parent project.'
& $module { $script:defaultArchive = $null }

& $module { $script:accountId = '22222222-2222-2222-2222-222222222222' }
Assert-Throws { Initialize-Lab04SourceVm $values } 'subscription differs'
& $module { $script:accountId = '11111111-1111-1111-1111-111111111111' }

$groupId = "/subscriptions/$($values.AZURE_SUBSCRIPTION_ID)/resourceGroups/$($default.Arguments.ResourceGroupName)"
$ownedGroup = [pscustomobject]@{
    id = $groupId; name = $default.Arguments.ResourceGroupName
    location = 'westus2'; tags = [pscustomobject]@{
        Owner = 'preserved'
        Notes = 'a "quoted" path C:\labs\source'
        Label = "lab-$([char]0x00e9)"
    }
}
& $module { param($Owned) $script:group = $Owned } $ownedGroup
Assert-Throws { Initialize-Lab04SourceVm $values } 'Refusing adoption'

$registered = @{} + $values + @{
    LAB04_TRACK_SOURCE_VM = 'true'
    LAB04_SOURCE_VM_RESOURCE_GROUP = $default.Arguments.ResourceGroupName
    LAB04_DEPLOY_SOURCE_VM = 'false'
}
Initialize-Lab04SourceVm $registered
$saved = & $module { $script:settings }
Assert-True ($saved.LAB04_TRACK_SOURCE_VM -eq 'true') 'Opt-out must retain parent tracking.'
$parameterText = Get-Content (Join-Path $root 'infra\main.parameters.json') -Raw
$resolvedParameters = $parameterText.Replace('${LAB04_SOURCE_VM_RESOURCE_GROUP_TAGS_BASE64=}',
    $saved.LAB04_SOURCE_VM_RESOURCE_GROUP_TAGS_BASE64) | ConvertFrom-Json
$decodedTags = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String(
    $resolvedParameters.parameters.sourceVmResourceGroupTagsBase64.value)) | ConvertFrom-Json
Assert-True ($decodedTags.Owner -eq 'preserved' -and
    $decodedTags.Notes -ceq $ownedGroup.tags.Notes -and
    $decodedTags.Label -ceq $ownedGroup.tags.Label) 'Source tags must survive AZD JSON substitution and UTF-8 decoding, including quotes, backslashes and Unicode.'
Invoke-Lab04SourceVm $registered
Assert-True ((& $module { $script:deploymentCalls }) -eq 0) 'Opt-out must not run source provisioning.'

$enabledRegistered = @{} + $registered
$enabledRegistered.LAB04_DEPLOY_SOURCE_VM = 'true'
Invoke-Lab04SourceVm $enabledRegistered
$sent = & $module { $script:deploymentArguments }
Assert-True ($sent.ResourceGroupName -eq $default.Arguments.ResourceGroupName -and
    $sent.EnvironmentName -eq 'source-test' -and -not $sent.Confirm) 'Parent must explicitly target its owned source group.'
$approvedSource = @{} + $enabledRegistered
$approvedSource.LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION = 'true'
Invoke-Lab04SourceVm $approvedSource
$sent = & $module { $script:deploymentArguments }
Assert-True $sent.UseTemporaryPolicyExemption 'The separately approved source exception setting must reach the SingleVm deployment.'
$sourceExceptionDisabled = @{} + $enabledRegistered
$sourceExceptionDisabled.LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION = 'false'
Invoke-Lab04SourceVm $sourceExceptionDisabled
Assert-True (-not (& $module { $script:deploymentArguments }).UseTemporaryPolicyExemption) 'An explicit false source exclusion must override the shared true default and reach the SingleVm deployment.'
$sqlOnly = @{} + $enabledRegistered + @{ LAB04_SOURCE_VM_DEPLOY_WEBSITE = 'false' }
& $module { $script:bacpacChecks = 0; $script:buildChecks = 0 }
Assert-Lab04SourceVmPrerequisites (Get-Lab04SourceVmConfiguration $sqlOnly)
Assert-True ((& $module { $script:bacpacChecks -eq 1 -and $script:buildChecks -eq 0 })) 'SQL-only preflight must check the BACPAC without requiring Windows build tools.'
Invoke-Lab04SourceVm $sqlOnly
Assert-True (-not (& $module { $script:deploymentArguments }).DeployWebsite) 'An explicit false website flag must reach source deployment.'
$prebuilt = @{} + $enabledRegistered + @{ LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH = 'LegacyWeb.zip' }
Initialize-Lab04SourceVm $prebuilt
Invoke-Lab04SourceVm $prebuilt
Assert-True ((& $module { $script:deploymentArguments }).WebsitePackagePath -eq
    [IO.Path]::GetFullPath('LegacyWeb.zip', $root)) 'Website packages must resolve from the integrated project and reach source deployment.'
& $module { $script:failSource = $true }
Assert-Throws { Invoke-Lab04SourceVm $enabledRegistered } 'Simulated guest bootstrap failure'

Assert-Throws { Test-Lab04SourceVmTeardown $registered } 'No parent deployment'
& $module {
    $script:deploymentRecords = @(
        [pscustomobject]@{ name = 'untagged'; properties = @{ timestamp = '2026-01-03T00:00:00Z'; provisioningState = 'Succeeded' } }
        [pscustomobject]@{ name = 'null-tags'; tags = $null; properties = @{ timestamp = '2026-01-03T00:00:00Z'; provisioningState = 'Succeeded' } }
        foreach ($fixture in @(
            @{ Name = 'other-project'; Project = 'other'; Environment = 'source-test'; Layer = ''; State = 'Succeeded'; Day = '03' }
            @{ Name = 'other-environment'; Project = 'bootcamp-deployment'; Environment = 'other'; Layer = ''; State = 'Succeeded'; Day = '03' }
            @{ Name = 'child-layer'; Project = 'bootcamp-deployment'; Environment = 'source-test'; Layer = 'provision'; State = 'Succeeded'; Day = '03' }
            @{ Name = 'running-parent'; Project = 'bootcamp-deployment'; Environment = 'source-test'; Layer = ''; State = 'Running'; Day = '03' }
            @{ Name = 'older-parent'; Project = 'bootcamp-deployment'; Environment = 'source-test'; Layer = ''; State = 'Succeeded'; Day = '01' }
            @{ Name = 'parent-deploy'; Project = 'bootcamp-deployment'; Environment = 'source-test'; Layer = $null; State = 'Failed'; Day = '02' }
        )) {
            $tags = @{
                'azd-project-name' = $fixture.Project
                'azd-env-name' = $fixture.Environment
            }
            if ($null -ne $fixture.Layer) { $tags['azd-layer-name'] = $fixture.Layer }
            [pscustomobject]@{
                name = $fixture.Name
                tags = [pscustomobject]$tags
                properties = [pscustomobject]@{
                    timestamp = "2026-01-$($fixture.Day)T00:00:00Z"
                    provisioningState = $fixture.State
                }
            }
        }
    )
}
Assert-Throws { Test-Lab04SourceVmTeardown $registered } 'does not track the source group'
Assert-True ((& $module { $script:shownDeployment }) -eq 'parent-deploy') 'Teardown must select the latest completed parent for this project and environment, excluding unrelated, running and layered deployments.'
& $module { param($Id) $script:trackedResources = @([pscustomobject]@{ id = $Id }) } $groupId
Test-Lab04SourceVmTeardown $registered
& $module { $script:group = $null }
Test-Lab04SourceVmTeardown $registered
if ($IsWindows) {
    Initialize-Lab04SourceVm $values
    $saved = & $module { $script:settings }
    Assert-True ($saved.LAB04_TRACK_SOURCE_VM -eq 'true') 'Fresh enabled deployment must register tracking before ARM provisioning.'
}

$main = Get-Content (Join-Path $root 'infra\main.bicep') -Raw
$mapping = Get-Content (Join-Path $root 'infra\main.parameters.json') -Raw
$helper = Get-Content (Join-Path $root 'infra\hooks\SourceVm.psm1') -Raw
$yaml = Get-Content (Join-Path $root 'azure.yaml') -Raw
Assert-True ($main -match "resource sourceResourceGroup .+ = if \(trackSourceVm == 'true'\)" -and
    $mapping -match '\$\{LAB04_TRACK_SOURCE_VM=false\}') 'Parent ARM inventory must own source group tracking independently of deployment opt-out.'
Assert-True ($main -match 'base64ToJson\(sourceVmResourceGroupTagsBase64\)') 'Bicep must decode preserved source tags before merging lifecycle ownership tags.'
Assert-True ($yaml -match 'predown:[\s\S]*source-vm-predown.ps1') 'Parent AZD must validate source teardown.'
Assert-True ($helper -notmatch '(?m)^\s*&?\s*azd\s+(up\b|env\s+set\s+AZURE_RESOURCE_GROUP\b)') 'Source adapter must not overwrite parent group selection or recursively invoke AZD.'

$sourceDeploy = Get-Content (Join-Path $root 'infra\single-vm\scripts\Deploy-Lab.ps1') -Raw
$sourceMain = Get-Content (Join-Path $root 'infra\single-vm\infra\bicep\main.bicep') -Raw
$sourceWorkload = Get-Content (Join-Path $root 'infra\single-vm\infra\bicep\workload.bicep') -Raw
Assert-True ($sourceDeploy -match 'Get-SingleVmDiskStorageTypes -VirtualMachine \$existingVm' -and
    $sourceDeploy -match 'osDiskStorageAccountType=\$diskStorageTypes.OsDiskStorageAccountType' -and
    $sourceDeploy -match 'dataDiskStorageAccountType=\$diskStorageTypes.DataDiskStorageAccountType' -and
    $sourceMain -match 'osDiskStorageAccountType:\s*osDiskStorageAccountType' -and
    $sourceMain -match 'dataDiskStorageAccountType:\s*dataDiskStorageAccountType' -and
    $sourceWorkload -match 'storageAccountType:\s*osDiskStorageAccountType' -and
    $sourceWorkload -match 'storageAccountType:\s*dataDiskStorageAccountType') 'Discovered disk SKUs must propagate through deployment parameters to both VM disk declarations.'

Write-Host 'Lab 04 combined source VM contracts and mocked lifecycle checks passed.'
