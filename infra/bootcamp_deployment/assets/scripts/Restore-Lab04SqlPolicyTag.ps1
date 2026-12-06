[CmdletBinding(DefaultParameterSetName = 'Azd')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Azd')][string]$AzdEnvironment,
    [Parameter(Mandatory, ParameterSetName = 'Direct')][string]$EnvironmentName,
    [Parameter(Mandatory, ParameterSetName = 'Direct')][string]$SubscriptionId,
    [Parameter(ParameterSetName = 'Azd')][switch]$VerifyOnlyIfStateMissing,
    [switch]$VerifyPublicAccess
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. (Join-Path $PSScriptRoot 'Lab04SqlPublicAccess.ps1')
. (Join-Path $PSScriptRoot 'Lab04SqlPolicyTag.ps1')
if ($PSCmdlet.ParameterSetName -eq 'Azd') {
    $values = azd env get-values --environment $AzdEnvironment --output json | ConvertFrom-Json -AsHashtable
    if ([string]::IsNullOrWhiteSpace([string]$values['AZURE_SUBSCRIPTION_ID']) -or
        $values['AZURE_ENV_NAME'] -ne $AzdEnvironment) {
        throw 'The selected AZD environment did not return matching identity/subscription settings.'
    }
    $EnvironmentName = $AzdEnvironment
    $SubscriptionId = [string]$values['AZURE_SUBSCRIPTION_ID']
}
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$restoreArguments = @{}
if ($VerifyOnlyIfStateMissing) {
    $restoreArguments.VerifyOnlyIfStateMissing = $true
    $restoreArguments.DeploymentIpAddress = [string]$values['LAB04_SQL_DEPLOYMENT_IP_ADDRESS']
}
Restore-Lab04SqlPolicyTag -ProjectRoot $projectRoot -SubscriptionId $SubscriptionId `
    -EnvironmentName $EnvironmentName -VerifyPublicAccess:$VerifyPublicAccess @restoreArguments
