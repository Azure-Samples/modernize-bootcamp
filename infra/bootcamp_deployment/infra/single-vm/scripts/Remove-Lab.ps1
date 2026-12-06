[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [ValidateSet('Bicep', 'Terraform')][string]$Iac = 'Bicep',
    [string]$EnvironmentName = ''
)
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\SingleVm.Common.psm1" -Force
if ($Iac -ne 'Bicep') { throw 'SingleVm supports Bicep only; Terraform is deferred.' }
$group = Assert-SingleVmGroup -ResourceGroupName $ResourceGroupName -EnvironmentName $EnvironmentName -AllowAbsent
if (-not $group) { Write-Host "Resource group $ResourceGroupName is already absent."; return }
if ($PSCmdlet.ShouldProcess($group.id, 'Permanently delete ALL SingleVm resources, databases, uploads and disks')) {
    Invoke-SingleVmAzure -NoJson @('group', 'delete', '--name', $ResourceGroupName, '--yes')
}
