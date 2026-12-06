[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ContentRoot,
    [Parameter(Mandatory)][string[]]$AllowedSources,
    [bool]$EnableManagementRdp = $false,
    [bool]$DeployWebsite = $true,
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_]{2,63}$')][string]$SqlAdminLogin = 'labdbadmin',
    [securestring]$SqlAdminPassword,
    [ValidateSet('Configure', 'Test', 'Reset')][string]$Action = 'Configure'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\SingleVm.Configuration.psm1" -Force
if ($Action -eq 'Configure') {
    if (-not $SqlAdminPassword) { throw 'SQL administrator password is required for configuration.' }
    if (-not $DeployWebsite) { Set-SingleVmWebsiteState -Enabled $false }
    if (Install-SingleVmDotNet) {
        Write-Output 'SingleVm restart required.'
        return
    }
    Install-SingleVmWorkload -ContentRoot $ContentRoot -SqlAdminLogin $SqlAdminLogin `
        -SqlAdminPassword $SqlAdminPassword -DeployWebsite $DeployWebsite
}
if ($Action -ne 'Test') {
    Set-SingleVmIngress -AllowedSources $AllowedSources -EnableManagementRdp:$EnableManagementRdp -DeployWebsite $DeployWebsite
    if ($Action -eq 'Reset') {
        Restart-Service MSSQLSERVER -Force
        if ($DeployWebsite) { Restart-Service W3SVC }
        Set-SingleVmWebsiteState -Enabled $DeployWebsite
    }
}
Test-SingleVmWorkload -AllowedSources $AllowedSources -EnableManagementRdp:$EnableManagementRdp `
    -SqlAdminLogin $SqlAdminLogin -SqlAdminPassword $SqlAdminPassword -DeployWebsite $DeployWebsite
