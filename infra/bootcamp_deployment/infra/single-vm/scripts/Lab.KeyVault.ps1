Set-StrictMode -Version Latest

function Invoke-LabKeyVaultAzure {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $PSNativeCommandUseErrorActionPreference = $false
    $output = & az @Arguments --output json --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Key Vault metadata request failed (exit $LASTEXITCODE): $($output -join [Environment]::NewLine)"
    }
    return ($output -join [Environment]::NewLine) | ConvertFrom-Json
}

function Resolve-LabKeyVaultName {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$StateRoot,
        [Parameter(Mandatory)][string]$Scope,
        [Parameter(Mandatory)][ValidatePattern('^[a-z][a-z0-9-]{0,10}-$')][string]$NamePrefix,
        [object[]]$ExistingVaults = @()
    )

    if ($ExistingVaults.Count -gt 1) {
        throw "Multiple active Key Vaults match '$Scope'. Review ownership before provisioning; no vault was selected."
    }
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes("$SubscriptionId|$Scope".ToLowerInvariant()))).Substring(0, 24)
    $statePath = Join-Path $StateRoot "$hash.txt"
    $name = $null
    if ($ExistingVaults.Count) {
        $name = [string]$ExistingVaults[0].name
        $state = Invoke-LabKeyVaultAzure @('keyvault', 'show', '--subscription', $SubscriptionId,
            '--name', $name, '--query', '{purgeProtection:properties.enablePurgeProtection}')
        if ($state.purgeProtection -eq $true) {
            throw "Key Vault '$name' already has purge protection enabled. Azure cannot disable it. No vault was replaced or purged."
        }
    }
    else {
        if (Test-Path -LiteralPath $statePath) { $name = (Get-Content -LiteralPath $statePath -Raw).Trim() }
        for ($attempt = 0; $attempt -lt 5; $attempt++) {
            if (-not $name) { $name = "$NamePrefix$([guid]::NewGuid().ToString('N').Substring(0, 12))" }
            if ($name -notmatch '^[a-z][a-z0-9-]{1,22}[a-z0-9]$' -or $name.Contains('--')) {
                throw "Invalid saved Key Vault name in '$statePath'. Review this naming state before retrying."
            }
            $availability = Invoke-LabKeyVaultAzure @('keyvault', 'check-name', '--subscription', $SubscriptionId, '--name', $name)
            if ($availability.nameAvailable -eq $true) { break }
            Write-Warning "Key Vault name '$name' is unavailable, possibly soft-deleted. Selecting a new random name without recovering or purging it."
            $name = $null
        }
        if (-not $name) { throw 'Unable to select an available Key Vault name after five attempts.' }
    }
    $null = New-Item -ItemType Directory -Path $StateRoot -Force
    Set-Content -LiteralPath $statePath -Value $name -Encoding utf8
    return $name
}

function Resolve-Lab04BootstrapKeyVaultName {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$EnvironmentName,
        [Parameter(Mandatory)][string]$Prefix
    )

    $vaults = @(Invoke-LabKeyVaultAzure @('keyvault', 'list', '--subscription', $SubscriptionId))
    $existing = @($vaults | Where-Object {
        $_.resourceGroup -like "rg-$Prefix-bootstrap-*" -and
        $_.PSObject.Properties['tags'] -and $_.tags -and $_.tags.PSObject.Properties['azd-env-name'] -and
        $_.tags.'azd-env-name' -eq $EnvironmentName
    })
    $safePrefix = $Prefix.Replace('-', '')
    $safePrefix = $safePrefix.Substring(0, [Math]::Min(8, $safePrefix.Length))
    return Resolve-LabKeyVaultName -SubscriptionId $SubscriptionId `
        -StateRoot (Join-Path $ProjectRoot '.azure\keyvault-names') `
        -Scope "bootstrap|$EnvironmentName|$Prefix" -NamePrefix "kv-$safePrefix-" -ExistingVaults $existing
}
