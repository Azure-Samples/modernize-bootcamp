[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\SingleVm.Common.psm1" -Force
$environment = Get-SingleVmEnvironment
$group = Assert-SingleVmGroup -ResourceGroupName $environment.ResourceGroupName -EnvironmentName $environment.EnvironmentName
$name = Get-SingleVmDeploymentName -ResourceGroupName $environment.ResourceGroupName -EnvironmentName $environment.EnvironmentName
$deployment = Invoke-SingleVmAzure @('deployment', 'sub', 'show', '--name', $name)
if ($deployment.properties.provisioningState -ne 'Succeeded' -or
    $deployment.tags.'azd-env-name' -ne $environment.EnvironmentName -or
    $deployment.tags.'azd-project-name' -ne 'on-prem-simulator-single-vm' -or
    $group.id -inotmatch ('/resourceGroups/' + [regex]::Escape($environment.ResourceGroupName) + '$')) {
    throw 'SingleVm subscription deployment is not valid for native azd teardown. Use the ownership-checked Remove-Lab command.'
}
$trackedIds = @($deployment.properties.outputResources | ForEach-Object id)
if ($group.id -notin $trackedIds) { throw 'Native azd tracking does not include the expected SingleVm resource group.' }
Write-Host "Native azd down will delete ALL resources in $($environment.ResourceGroupName), including eshop and disks, after its confirmation."
