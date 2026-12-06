Set-StrictMode -Version Latest

function Initialize-Lab04ResourceProviders {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [switch]$IncludeSourceVm,
        [switch]$IncludeTargetCompute,
        [switch]$RegisterMissing
    )

    $PSNativeCommandUseErrorActionPreference = $false
    $providers = @(
        'Microsoft.App'
        'Microsoft.Cdn'
        'Microsoft.ContainerRegistry'
        'Microsoft.DataMigration'
        'Microsoft.KeyVault'
        'Microsoft.ManagedIdentity'
        'Microsoft.Network'
        'Microsoft.OperationalInsights'
        'Microsoft.Sql'
    )
    if ($IncludeSourceVm -or $IncludeTargetCompute) { $providers += 'Microsoft.Compute' }
    if ($IncludeSourceVm) { $providers += 'Microsoft.Storage', 'Microsoft.DevTestLab' }

    foreach ($provider in $providers) {
        $showArguments = @(
            'provider', 'show', '--subscription', $SubscriptionId, '--namespace', $provider
            '--query', 'registrationState', '--output', 'tsv', '--only-show-errors'
        )
        $result = & az @showArguments 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Unable to check $provider registration in subscription '$SubscriptionId': $($result -join [Environment]::NewLine)"
        }
        $state = "$result".Trim()
        if ($state -eq 'Registered') { continue }
        if ([string]::IsNullOrWhiteSpace($state)) {
            throw "No registration state was returned for $provider in subscription '$SubscriptionId'."
        }
        $manualCommand = "az provider register --subscription $SubscriptionId --namespace $provider --wait"
        if (-not $RegisterMissing) {
            throw "$provider is '$state' in subscription '$SubscriptionId'. This check does not register providers. An authorized operator can run: $manualCommand"
        }

        Write-Host "Registering $provider in subscription $SubscriptionId and waiting for completion."
        $result = & az provider register --subscription $SubscriptionId --namespace $provider `
            --wait --output none --only-show-errors 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Registration of $provider failed. Subscription-level provider registration permission is required (normally Contributor or Owner). Ask an authorized administrator to run '$manualCommand'. Azure error: $($result -join [Environment]::NewLine)"
        }
        $result = & az @showArguments 2>&1
        if ($LASTEXITCODE -ne 0) {
            throw "Unable to verify $provider registration: $($result -join [Environment]::NewLine)"
        }
        if ("$result".Trim() -ne 'Registered') {
            throw "$provider registration did not reach Registered in subscription '$SubscriptionId' (state: '$result'). Deployment cannot continue."
        }
    }

    Write-Host "Required resource providers are registered in subscription $SubscriptionId."
}
