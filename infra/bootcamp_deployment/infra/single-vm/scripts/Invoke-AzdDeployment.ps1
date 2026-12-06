[CmdletBinding(SupportsShouldProcess)]
param()
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\SingleVm.Common.psm1" -Force
$arguments = Get-SingleVmEnvironment
foreach ($mapping in @(
    @('VmSize', 'LAB_VM_SIZE'), @('BacpacPath', 'LAB_BACPAC_PATH'),
    @('DeployerAddressPrefix', 'LAB_DEPLOYER_ADDRESS_PREFIX'), @('SqlAdminLogin', 'LAB_SQL_ADMIN_LOGIN'),
    @('WebsitePackagePath', 'LAB_WEBSITE_PACKAGE_PATH')
)) {
    $value = [Environment]::GetEnvironmentVariable($mapping[1])
    if ($null -ne $value) {
        if ([string]::IsNullOrWhiteSpace($value)) { throw "$($mapping[1]) must not be empty." }
        $arguments[$mapping[0]] = $value.Trim()
    }
}
foreach ($mapping in @(
    @('EnableManagementRdp', 'LAB_ENABLE_MANAGEMENT_RDP'),
    @('UseTemporaryPolicyExemption', 'LAB_USE_TEMPORARY_POLICY_EXEMPTION'),
    @('DeployWebsite', 'LAB_DEPLOY_WEBSITE')
)) {
    $value = [Environment]::GetEnvironmentVariable($mapping[1])
    if ($null -ne $value) {
        $enabled = $false
        if (-not [bool]::TryParse($value, [ref]$enabled)) { throw "$($mapping[1]) must be true or false." }
        $arguments[$mapping[0]] = $enabled
    }
}
if ($null -ne $env:LAB_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES) {
    $arguments.AdditionalDeployerAddressPrefix = @($env:LAB_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES.Split(',') | ForEach-Object Trim)
}
if (-not $PSCmdlet.ShouldProcess($arguments.ResourceGroupName, 'Deploy SingleVm using the selected azd environment')) { return }
& "$PSScriptRoot\Deploy-Lab.ps1" @arguments -Confirm:$false
& azd env set AZURE_RESOURCE_GROUP $arguments.ResourceGroupName
if ($LASTEXITCODE -ne 0) { throw 'Deployment completed, but saving the resource-group name to azd failed.' }
