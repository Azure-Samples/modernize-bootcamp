[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$configurePath = Join-Path $root 'assets\scripts\Configure-Lab04GitHub.ps1'
$configure = Get-Content $configurePath -Raw
$directPath = Join-Path $root 'infra\Deploy-Lab04.ps1'
$main = Get-Content (Join-Path $root 'infra\main.bicep') -Raw
$command = Get-Command $configurePath
if ('Azd' -notin $command.ParameterSets.Name -or 'Arm' -notin $command.ParameterSets.Name) {
    throw 'Manual GitHub configuration must retain AZD and ARM parameter sets.'
}
foreach ($set in $command.ParameterSets) {
    if ('RequiredReviewer' -notin @($set.Parameters | Where-Object IsMandatory | ForEach-Object Name)) {
        throw 'Manual GitHub setup must retain required reviewer protection.'
    }
}
foreach ($name in 'SubscriptionId', 'EnvironmentName', 'DeploymentName', 'DatabaseMode', 'DeployVirtualMachines', 'Action') {
    if (-not (Get-Command $directPath).Parameters.ContainsKey($name)) { throw "Direct deployment is missing $name." }
}
if ((Get-Command $directPath).Parameters.ContainsKey('SqlMiPricingModel') -or
    $configure -match 'SQL_MI_PRICING_MODEL') { throw 'Manual setup must not require removed instance pricing settings.' }
$requiredOutputs = @(
    'LAB04_BOOTSTRAP_RESOURCE_GROUP', 'LAB04_PRIMARY_RESOURCE_GROUP', 'LAB04_SECONDARY_RESOURCE_GROUP',
    'LAB04_GLOBAL_RESOURCE_GROUP', 'LAB04_DATABASE_FQDN', 'LAB04_DATABASE_MODE',
    'LAB06_BUILD_AZURE_CLIENT_ID', 'LAB06_DEPLOY_AZURE_CLIENT_ID',
    'LAB06_RUNTIME_IDENTITY_RESOURCE_ID', 'LAB06_RUNTIME_IDENTITY_CLIENT_ID',
    'LAB06_CONTAINER_REGISTRY_NAME', 'LAB06_CONTAINER_APP_NAME', 'LAB05_RETAIL_DATABASE_NAME'
)
foreach ($name in $requiredOutputs) {
    if ($main -notmatch "(?m)^output $name " -or $configure -notmatch "'$name'") {
        throw "Retained manual GitHub consumer/output contract missing $name."
    }
}
foreach ($protection in 'prevent_self_review', 'required_reviewers', 'deployment_branch_policy', 'Role Based Access Control Administrator') {
    if (-not $configure.Contains($protection)) { throw "Manual setup lost protection $protection." }
}
Write-Host 'Hyperscale manual GitHub setup contracts passed.'
