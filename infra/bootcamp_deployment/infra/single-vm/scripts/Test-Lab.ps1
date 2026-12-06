[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [string]$EnvironmentName = '',
    [string]$DeployerAddressPrefix,
    [string[]]$AdditionalDeployerAddressPrefix = @(),
    [switch]$EnableManagementRdp,
    [bool]$DeployWebsite,
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_]{2,63}$')][string]$SqlAdminLogin = 'labdbadmin',
    [ValidateSet('Test', 'Reset')][string]$Action = 'Test'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot\SingleVm.Common.psm1" -Force
$null = Assert-SingleVmGroup -ResourceGroupName $ResourceGroupName -EnvironmentName $EnvironmentName
$resources = Get-SingleVmResources -ResourceGroupName $ResourceGroupName
if ($PSBoundParameters.ContainsKey('DeployWebsite') -and $DeployWebsite -ne $resources.deployWebsite) {
    throw 'Requested website mode differs from the deployed mode. Reprovision to change mode; Test/Reset do not change it.'
}
$DeployWebsite = $resources.deployWebsite
$nsg = Invoke-SingleVmAzure @('network', 'nsg', 'show', '--resource-group', $ResourceGroupName, '--name', 'nsg-singlevm')
$rules = @($nsg.securityRules)
if ($rules.Count -ne 2) { throw 'SingleVm NSG must contain exactly the allowlisted ingress rule and deny-all rule.' }
$allow = @($rules | Where-Object name -eq 'AllowedParticipants')
$deny = @($rules | Where-Object name -eq 'DenyOtherInbound')
if ($allow.Count -ne 1 -or $deny.Count -ne 1) { throw 'Expected SingleVm NSG rules were not found.' }
$sources = @($allow[0].sourceAddressPrefixes)
Assert-SingleVmSources $sources
if ($DeployerAddressPrefix) {
    $expected = @(@($DeployerAddressPrefix) + $AdditionalDeployerAddressPrefix | Sort-Object -Unique)
    Assert-SingleVmSources $expected
    if (Compare-Object $expected @($sources | Sort-Object -Unique)) { throw 'SingleVm NSG sources differ from the requested sources.' }
} elseif ($AdditionalDeployerAddressPrefix.Count) {
    throw 'Supply DeployerAddressPrefix when comparing additional source prefixes.'
}
$ports = @('1433')
if ($DeployWebsite) { $ports += '80' }
if ($EnableManagementRdp) { $ports += '3389' }
if ($allow[0].access -ne 'Allow' -or $allow[0].direction -ne 'Inbound' -or $allow[0].protocol -ne 'Tcp' -or
    $allow[0].priority -ne 100 -or $allow[0].sourcePortRange -ne '*' -or $allow[0].destinationAddressPrefix -ne '*' -or
    (Compare-Object @($ports | Sort-Object) @($allow[0].destinationPortRanges | Sort-Object))) {
    throw 'SingleVm allow rule has unexpected access, priority, protocol or ports.'
}
if ($deny[0].access -ne 'Deny' -or $deny[0].direction -ne 'Inbound' -or $deny[0].protocol -ne '*' -or
    $deny[0].priority -ne 200 -or $deny[0].sourceAddressPrefix -ne '*' -or
    $deny[0].destinationAddressPrefix -ne '*' -or $deny[0].destinationPortRange -ne '*' -or $deny[0].sourcePortRange -ne '*') {
    throw 'SingleVm requires deny-all other inbound traffic.'
}
$storage = Invoke-SingleVmAzure @('storage', 'account', 'show', '--resource-group', $ResourceGroupName, '--name', $resources.storageAccountName)
$vault = Invoke-SingleVmAzure @('keyvault', 'show', '--resource-group', $ResourceGroupName, '--name', $resources.keyVaultName)
if ($storage.networkRuleSet.defaultAction -ne 'Deny' -or @($storage.networkRuleSet.ipRules).Count -or
    $storage.allowBlobPublicAccess -or $storage.allowSharedKeyAccess -or $vault.properties.networkAcls.defaultAction -ne 'Deny' -or
    @($vault.properties.networkAcls.ipRules).Count) {
    throw 'Storage/vault must be default-deny without public source exceptions, anonymous blobs or shared-key access.'
}
$subnet = Invoke-SingleVmAzure @('network', 'vnet', 'subnet', 'show', '--resource-group', $ResourceGroupName,
    '--vnet-name', 'vnet-singlevm', '--name', 'workload')
if ($subnet.networkSecurityGroup.id -ine $nsg.id) { throw 'The workload subnet is not associated with the validated NSG.' }
Invoke-SingleVmGuest -ResourceGroupName $ResourceGroupName -Resources $resources -AllowedSources $sources `
    -EnableManagementRdp ([bool]$EnableManagementRdp) -SqlAdminLogin $SqlAdminLogin -Action $Action -DeployWebsite $DeployWebsite
Write-Host "SingleVm $Action checks passed (website enabled: $DeployWebsite). External allow-and-deny verification remains an operator checkpoint."
