[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [string]$EnvironmentName = '',
    [string]$SqlAdminLogin = 'labdbadmin',
    [bool]$DeployWebsite,
    [switch]$EnableManagementRdp
)
$ErrorActionPreference = 'Stop'
if (-not $PSCmdlet.ShouldProcess($ResourceGroupName, 'Restart SingleVm services and reapply ingress, preserving eshop and uploads')) { return }
$arguments = @{
    ResourceGroupName=$ResourceGroupName; EnvironmentName=$EnvironmentName; SqlAdminLogin=$SqlAdminLogin
    EnableManagementRdp=$EnableManagementRdp; Action='Reset'
}
if ($PSBoundParameters.ContainsKey('DeployWebsite')) { $arguments.DeployWebsite = $DeployWebsite }
& "$PSScriptRoot\Test-Lab.ps1" @arguments
