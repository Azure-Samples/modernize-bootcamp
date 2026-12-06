[CmdletBinding(SupportsShouldProcess)]
param(
    [ValidateSet('Bicep', 'Terraform')][string]$Iac = 'Bicep',
    [string]$ResourceGroupName = 'rg-opmlab-single',
    [string]$Location = 'eastus2',
    [string]$NamePrefix = 'opmlab',
    [string]$VmSize = 'Standard_D4s_v5',
    [string]$SqlImageUrn = 'MicrosoftSQLServer:sql2016sp3-ws2019:sqldev:latest',
    [string]$BacpacPath = "$PSScriptRoot\..\database\bacpac\eshop.bacpac",
    [string]$BacpacDatabaseName = 'eshop',
    [string]$DeployerAddressPrefix,
    [string[]]$AdditionalDeployerAddressPrefix = @(),
    [switch]$EnableManagementRdp,
    [switch]$UseTemporaryPolicyExemption,
    [bool]$DeployWebsite = $true,
    [string]$WebsitePackagePath,
    [securestring]$AdminPassword,
    [securestring]$SqlAdminPassword,
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_]{2,63}$')][string]$SqlAdminLogin = 'labdbadmin',
    [string]$EnvironmentName = '',
    [switch]$SkipGuestConfiguration
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\SingleVm.Common.psm1" -Force
if ($Iac -ne 'Bicep') { throw 'SingleVm supports Bicep only; Terraform is deferred.' }
if ($BacpacDatabaseName -ne 'eshop') { throw 'SingleVm imports its mandatory BACPAC into eshop only.' }
if ($SqlAdminLogin -in 'sa', 'labadmin') { throw 'Use a separate SQL login, not sa or labadmin.' }
if ($NamePrefix -ne 'opmlab') { throw 'SingleVm uses fixed resource names inside its dedicated group; NamePrefix overrides are not supported.' }
if ($SqlImageUrn -notmatch '^MicrosoftSQLServer:sql2016sp3-ws2019:sqldev:[^:]+$') {
    throw 'SingleVm requires the SQL Server 2016 SP3 Windows Server 2019 Developer image.'
}
Assert-SingleVmBacpac -Path $BacpacPath
if (-not $DeployerAddressPrefix) {
    $ip = Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 10 -MaximumRedirection 0
    $DeployerAddressPrefix = "$("$ip".Trim())/32"
}
$sources = @(@($DeployerAddressPrefix) + $AdditionalDeployerAddressPrefix | Sort-Object -Unique)
Assert-SingleVmSources $sources
if ($PSVersionTable.PSVersion -lt [version]'7.2') { throw 'SingleVm deployment requires PowerShell 7.2 or newer.' }
Import-Module (Join-Path $PSScriptRoot 'Lab.Artifacts.psm1') -Force
if ($DeployWebsite) {
    $WebsitePackagePath = Resolve-LabWebsitePackagePath -ProjectRoot (Split-Path -Parent $PSScriptRoot) `
        -WebsitePackagePath $WebsitePackagePath
    if ($WebsitePackagePath) { Assert-LabWebsitePackage -Path $WebsitePackagePath }
    else { $null = Assert-LabWebsiteBuildTools }
}
if (-not $PSCmdlet.ShouldProcess("$ResourceGroupName in $Location", "Deploy SingleVm and import eshop (website enabled: $DeployWebsite)")) { return }
$account = Invoke-SingleVmAzure @('account', 'show')
$group = Assert-SingleVmGroup -ResourceGroupName $ResourceGroupName -EnvironmentName $EnvironmentName -AllowAbsent
if ($group -and $group.location -ne $Location) { throw 'Use a new group when changing location.' }
$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
Import-Module "$PSScriptRoot\Lab.Artifacts.psm1" -Force
Import-Module "$PSScriptRoot\Lab.Deployments.psm1" -Force
Import-Module "$PSScriptRoot\Lab.Preflight.psm1" -Force
$existing = @(if ($group) { Invoke-SingleVmAzure @('vm', 'list', '--resource-group', $ResourceGroupName) })
if (@($existing | Where-Object name -ne 'app01').Count) { throw 'SingleVm refuses groups containing additional VMs.' }
$report = Test-LabRegion -SubscriptionId $account.id -Location $Location `
    -VirtualMachines @([pscustomobject]@{Name='app01'; Size=$VmSize; Image=$SqlImageUrn; TrustedLaunch=$false; MinimumMemoryGB=16}) `
    -ExistingVirtualMachines $existing
if (-not $report.Ready) { throw ($report.Issues -join [Environment]::NewLine) }
foreach ($provider in 'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.Storage', 'Microsoft.KeyVault') {
    $registration = Invoke-SingleVmAzure @('provider', 'show', '--namespace', $provider)
    if ($registration.registrationState -ne 'Registered') { throw "Register $provider before deploying SingleVm." }
}
$existingVm = $existing | Where-Object name -EQ 'app01' | Select-Object -First 1
$diskStorageTypes = Get-SingleVmDiskStorageTypes -VirtualMachine $existingVm
. (Join-Path $PSScriptRoot 'Lab.KeyVault.ps1')
$existingVaults = @(if ($group) { Invoke-SingleVmAzure @('keyvault', 'list', '--resource-group', $ResourceGroupName) })
$keyVaultName = Resolve-LabKeyVaultName -SubscriptionId $account.id `
    -StateRoot (Join-Path $projectRoot '.azure\keyvault-names') -Scope "source|$ResourceGroupName" `
    -NamePrefix 'kv-sv-' -ExistingVaults $existingVaults
if (-not $AdminPassword) { $AdminPassword = Read-Host 'Local labadmin password (applied during guest configuration)' -AsSecureString }
if (-not $SqlAdminPassword) { $SqlAdminPassword = Read-Host "SQL login $SqlAdminLogin password" -AsSecureString }
if ($AdminPassword.Length -lt 14 -or $AdminPassword.Length -gt 123) {
    throw 'The Windows password must contain 14 to 123 characters and meet Windows complexity requirements.'
}
if ($SqlAdminPassword.Length -lt 14 -or $SqlAdminPassword.Length -gt 128) {
    throw 'The SQL login password must contain 14 to 128 characters and meet SQL complexity requirements.'
}
$scratch = Join-Path ([IO.Path]::GetTempPath()) "singlevm-$([guid]::NewGuid().ToString('N'))"
New-SingleVmPrivateDirectory -Path $scratch
$deploymentName = Get-SingleVmDeploymentName -ResourceGroupName $ResourceGroupName -EnvironmentName $EnvironmentName
$parametersPath = Join-Path $scratch 'parameters.json'
$timings = [ordered]@{}
$phase = [Diagnostics.Stopwatch]::StartNew()
$resources = $null
$uploaderAssignment = $null
$deploymentFailure = $null
$cleanupFailures = [Collections.Generic.List[string]]::new()
$temporaryPolicyExemptionActivated = $false
$resourceGroupTags = @{
    workload='on-prem-modernization-lab'; scenario='single-vm'
    'azd-env-name'=$EnvironmentName; 'azd-project-name'='on-prem-simulator-single-vm'
}
if ($group -and $group.PSObject.Properties['tags'] -and $group.tags) {
    foreach ($tag in $group.tags.PSObject.Properties) { $resourceGroupTags[$tag.Name] = $tag.Value }
}
$previousSecurityControlTag = $resourceGroupTags['SecurityControl']
try {
    $package = Build-LabArtifacts -ProjectRoot $projectRoot -ScratchRoot $scratch -BacpacPath $BacpacPath `
        -BacpacDatabaseName eshop -DeployWebsite $DeployWebsite -WebsitePackagePath $WebsitePackagePath
    $timings.BuildSeconds = [Math]::Round($phase.Elapsed.TotalSeconds, 1)
    $phase.Restart()
    if ($UseTemporaryPolicyExemption) {
        Write-Warning 'Applying approved temporary SecurityControl=Ignore to this SingleVm resource group. Public service access remains default-deny; cleanup will disable both endpoints and restore the tag.'
        $resourceGroupTags.SecurityControl = 'Ignore'
        $temporaryPolicyExemptionActivated = $true
        $tagArguments = @($resourceGroupTags.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })
        Invoke-SingleVmAzure -NoJson (@('group', 'create', '--name', $ResourceGroupName, '--location', $Location, '--tags') + $tagArguments)
    }
    $values = @{
        deploy=$true; resourceGroupName=$ResourceGroupName; location=$Location; environmentName=$EnvironmentName
        vmSize=$VmSize; sqlImageUrn=$SqlImageUrn; allowedSources=$sources; enableManagementRdp=[bool]$EnableManagementRdp
        deployWebsite=$DeployWebsite
        osDiskStorageAccountType=$diskStorageTypes.OsDiskStorageAccountType
        dataDiskStorageAccountType=$diskStorageTypes.DataDiskStorageAccountType
        sqlAdminLogin=$SqlAdminLogin
        keyVaultName=$keyVaultName
        useTemporaryPolicyExemption=[bool]$UseTemporaryPolicyExemption; resourceGroupTags=$resourceGroupTags
        adminPassword=([pscredential]::new('unused', $AdminPassword)).GetNetworkCredential().Password
        sqlAdminPassword=([pscredential]::new('unused', $SqlAdminPassword)).GetNetworkCredential().Password
    }
    $parameters = @{}
    foreach ($key in $values.Keys) { $parameters[$key] = @{value=$values[$key]} }
    @{ parameters=$parameters; contentVersion='1.0.0.0'; '$schema'='https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#' } |
        ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $parametersPath -Encoding utf8
    $values.Clear()
    $parameters.Clear()
    $template = Join-Path $PSScriptRoot '..\infra\bicep\main.bicep'
    # The approved resource-group exclusion must exist before ARM validates child resources.
    $null = Invoke-SingleVmAzure @('deployment', 'sub', 'validate', '--name', $deploymentName, '--location', $Location,
        '--template-file', $template, '--parameters', "@$parametersPath")
    $deployment = New-LabSubscriptionDeployment -SubscriptionId $account.id -Name $deploymentName -Location $Location `
        -TemplateFile $template -ParametersFile $parametersPath `
        -Tags @{ 'azd-env-name'=$EnvironmentName; 'azd-project-name'='on-prem-simulator-single-vm' }
    $resources = $deployment.properties.outputs.resources.value
    $timings.ProvisionSeconds = [Math]::Round($phase.Elapsed.TotalSeconds, 1)
    $phase.Restart()
    $storage = Invoke-SingleVmAzure @('storage', 'account', 'show', '--resource-group', $ResourceGroupName, '--name', $resources.storageAccountName)
    $vault = Invoke-SingleVmAzure @('keyvault', 'show', '--resource-group', $ResourceGroupName, '--name', $resources.keyVaultName)
    $blockedServices = @(
        if ($storage.publicNetworkAccess -ne 'Enabled') { "Storage $($resources.storageAccountName): $($storage.publicNetworkAccess)" }
        if ($vault.properties.publicNetworkAccess -ne 'Enabled') { "Key Vault $($resources.keyVaultName): $($vault.properties.publicNetworkAccess)" }
    )
    if ($blockedServices.Count) {
        throw "SingleVm bootstrap networking is blocked: $($blockedServices -join '; '). This service-endpoint topology requires restricted public service endpoints, but Azure Policy may enforce Disabled. RBAC retries cannot resolve this. Use an approved private-connectivity topology or an explicitly approved policy exception; no access was broadened."
    }
    # Derive the caller object ID from its ARM token, supporting users and service principals.
    $token = Invoke-SingleVmAzure @('account', 'get-access-token', '--resource', 'https://management.azure.com/')
    $payload = $token.accessToken.Split('.')[1].Replace('-', '+').Replace('_', '/')
    $payload = $payload.PadRight($payload.Length + (4 - $payload.Length % 4) % 4, '=')
    $objectId = ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json).oid
    $token = $null
    $assignments = @(Invoke-SingleVmAzure @('role', 'assignment', 'list', '--scope', $storage.id,
        '--query', "[?principalId=='$objectId' && roleDefinitionName=='Storage Blob Data Contributor']"))
    if (-not $assignments.Count) {
        $assignment = Invoke-SingleVmAzure @('role', 'assignment', 'create', '--assignee-object-id', $objectId,
            '--assignee-principal-type', $(if ($account.user.type -eq 'user') { 'User' } else { 'ServicePrincipal' }),
            '--role', 'Storage Blob Data Contributor', '--scope', $storage.id)
        $uploaderAssignment = $assignment.id
    }
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try {
            Invoke-SingleVmAzure -NoJson @('storage', 'blob', 'upload', '--account-name', $resources.storageAccountName,
                '--container-name', 'artifacts', '--name', 'lab.zip', '--file', $package.LabArchive, '--auth-mode', 'login', '--overwrite')
            break
        } catch {
            $uploadError = $_.Exception.Message
            $retryable = $uploadError -match '(?i)AuthorizationPermissionMismatch|AuthorizationFailure|ForbiddenByRbac|You do not have the required permissions|ServerBusy|InternalError|OperationTimedOut|TooManyRequests'
            if ($attempt -eq 20 -or -not $retryable -or
                $uploadError -match '(?i)blocked by network rules|ForbiddenByFirewall|IPAuthorizationFailure') { throw }
            Write-Warning "Artifact upload attempt $attempt failed: $uploadError Retrying transient authorization/service failure in 15 seconds."
            Start-Sleep -Seconds 15
        }
    }
    $timings.UploadSeconds = [Math]::Round($phase.Elapsed.TotalSeconds, 1)
    $phase.Restart()
    if (-not $SkipGuestConfiguration) {
        Invoke-SingleVmGuest -ResourceGroupName $ResourceGroupName -Resources $resources -AllowedSources $sources `
            -EnableManagementRdp ([bool]$EnableManagementRdp) -SqlAdminLogin $SqlAdminLogin -DeployWebsite $DeployWebsite
    }
    $timings.GuestSeconds = [Math]::Round($phase.Elapsed.TotalSeconds, 1)
} catch {
    $deploymentFailure = $_
} finally {
    # Discover partial ARM resources too; one cleanup failure must not skip the other service.
    foreach ($service in 'Storage', 'KeyVault') {
        if ($service -eq 'KeyVault' -and -not $temporaryPolicyExemptionActivated) { continue }
        try {
            $names = @()
            if ($resources) {
                $names = @(if ($service -eq 'Storage') { $resources.storageAccountName } else { $resources.keyVaultName })
            } elseif (Invoke-SingleVmAzure @('group', 'exists', '--name', $ResourceGroupName)) {
                $lookup = if ($service -eq 'Storage') { @('storage', 'account', 'list') } else { @('keyvault', 'list') }
                $items = @(Invoke-SingleVmAzure ($lookup + @('--resource-group', $ResourceGroupName)))
                $names = @($items | Where-Object { $_.tags.scenario -eq 'single-vm' } | ForEach-Object name)
            }
            foreach ($name in $names) {
                if ($service -eq 'Storage') {
                    $update = @('storage', 'account', 'update', '--name', $name, '--resource-group', $ResourceGroupName,
                        '--set', 'networkRuleSet.ipRules=[]')
                    if ($temporaryPolicyExemptionActivated) { $update += @('--public-network-access', 'Disabled', '--default-action', 'Deny') }
                    Invoke-SingleVmAzure -NoJson $update
                    if ($temporaryPolicyExemptionActivated) {
                        $state = Invoke-SingleVmAzure @('storage', 'account', 'show', '--name', $name, '--resource-group', $ResourceGroupName)
                        if ($state.publicNetworkAccess -ne 'Disabled' -or $state.networkRuleSet.defaultAction -ne 'Deny' -or
                            @($state.networkRuleSet.ipRules).Count) { throw 'Storage lockdown was not confirmed.' }
                    }
                } else {
                    Invoke-SingleVmAzure -NoJson @('keyvault', 'update', '--name', $name, '--resource-group', $ResourceGroupName,
                        '--public-network-access', 'Disabled', '--default-action', 'Deny')
                    $state = Invoke-SingleVmAzure @('keyvault', 'show', '--name', $name, '--resource-group', $ResourceGroupName)
                    if ($state.properties.publicNetworkAccess -ne 'Disabled' -or $state.properties.networkAcls.defaultAction -ne 'Deny') {
                        throw 'Key Vault lockdown was not confirmed.'
                    }
                }
            }
        } catch { $cleanupFailures.Add("Cleaning up $service bootstrap access failed: $($_.Exception.Message)") }
    }
    if ($uploaderAssignment) {
        try { Invoke-SingleVmAzure -NoJson @('role', 'assignment', 'delete', '--ids', $uploaderAssignment) }
        catch { $cleanupFailures.Add("Removing temporary uploader role failed: $($_.Exception.Message)") }
    }
    if ($temporaryPolicyExemptionActivated) {
        try {
            $operation = if ($null -ne $previousSecurityControlTag) { 'Merge' } else { 'Delete' }
            $tag = if ($null -ne $previousSecurityControlTag) { "SecurityControl=$previousSecurityControlTag" } else { 'SecurityControl=Ignore' }
            Invoke-SingleVmAzure -NoJson @('tag', 'update', '--resource-id',
                "/subscriptions/$($account.id)/resourceGroups/$ResourceGroupName", '--operation', $operation, '--tags', $tag)
            $restored = Invoke-SingleVmAzure @('group', 'show', '--name', $ResourceGroupName)
            $actual = if ($restored.tags.PSObject.Properties['SecurityControl']) { $restored.tags.SecurityControl } else { $null }
            if ($actual -cne $previousSecurityControlTag) { throw 'The previous SecurityControl tag value was not restored.' }
        } catch { $cleanupFailures.Add("Restoring the SecurityControl tag failed: $($_.Exception.Message)") }
    }
    try { Remove-Item -LiteralPath $scratch -Recurse -Force }
    catch { $cleanupFailures.Add("Removing secure deployment files failed: $($_.Exception.Message)") }
}
if ($deploymentFailure -or $cleanupFailures.Count) {
    $messages = @($cleanupFailures)
    if ($deploymentFailure) { $messages = @($deploymentFailure.Exception.Message) + $messages }
    throw ($messages -join [Environment]::NewLine)
}
$inventory = [ordered]@{
    Scenario='SingleVm'; ResourceGroupName=$ResourceGroupName; EnvironmentName=$EnvironmentName
    DeployWebsite=$DeployWebsite; WebsiteConfigured=($DeployWebsite -and -not $SkipGuestConfiguration)
    WebsiteUrl=$(if ($DeployWebsite -and -not $SkipGuestConfiguration) { "http://$($resources.publicIp)" } else { $null })
    SqlServer="$($resources.publicIp),1433"; Database='eshop'
    SqlLogin=$SqlAdminLogin; WindowsLogin='app01\labadmin'; RdpEnabled=[bool]$EnableManagementRdp
    AllowedSources=$sources; Timings=$timings; WorkloadConfigured=(-not $SkipGuestConfiguration)
}
$inventoryDirectory = Join-Path $projectRoot 'artifacts\single-vm'
New-Item $inventoryDirectory -ItemType Directory -Force | Out-Null
$inventoryPath = Join-Path $inventoryDirectory "$deploymentName.json"
$inventory | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $inventoryPath
$inventory | ConvertTo-Json -Depth 8 | Write-Host
Write-Host "Inventory: $inventoryPath"
if ($EnableManagementRdp) { Write-Host "RDP: mstsc /v:$($resources.publicIp):3389" }
if ($SkipGuestConfiguration) { Write-Warning 'Infrastructure only: rerun without SkipGuestConfiguration before using the workload.' }
