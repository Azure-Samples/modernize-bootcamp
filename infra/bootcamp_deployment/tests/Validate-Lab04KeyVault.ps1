[CmdletBinding()]
param([switch]$IncludeAzdInitialization)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'infra\single-vm\scripts\Lab.KeyVault.ps1')
$scratch = Join-Path ([IO.Path]::GetTempPath()) "vault-test-$([guid]::NewGuid().ToString('N'))"

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Action, [string]$Expected)
    try { & $Action }
    catch {
        if (-not $_.Exception.Message.Contains($Expected)) { throw }
        return
    }
    throw "Expected an error containing '$Expected'."
}

$fixture = @{
    Unavailable = ''; AlwaysUnavailable = $false; Fail = $false; Protected = $false
    Checks = [Collections.Generic.List[string]]::new()
    Vaults = @()
}
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'keyvault' -or $args[1] -notin 'list', 'show', 'check-name') {
        throw "Unexpected or mutating Azure command: $($args -join ' ')"
    }
    if ($fixture.Fail) {
        $global:LASTEXITCODE = 1
        return 'fixture metadata access denied'
    }
    if ($args[1] -eq 'list') { return ConvertTo-Json -Depth 5 -InputObject @($fixture.Vaults) }
    if ($args[1] -eq 'show') { return @{ purgeProtection = $fixture.Protected } | ConvertTo-Json }
    $name = $args[([array]::IndexOf($args, '--name') + 1)]
    $fixture.Checks.Add($name)
    return @{ nameAvailable = -not ($fixture.AlwaysUnavailable -or $name -eq $fixture.Unavailable) } | ConvertTo-Json
}

try {
    $arguments = @{
        SubscriptionId = '11111111-1111-1111-1111-111111111111'
        StateRoot = $scratch; Scope = 'source|owned-group'; NamePrefix = 'kv-sv-'
    }
    $first = Resolve-LabKeyVaultName @arguments
    Assert-True ($first -match '^kv-sv-[a-f0-9]{12}$') 'Fresh vault names must include a random 12-hex-character suffix.'
    $second = Resolve-LabKeyVaultName @arguments
    Assert-True ($first -eq $second) 'Retries must preserve an available saved name.'
    $fixture.Unavailable = $first
    $replacement = Resolve-LabKeyVaultName @arguments
    Assert-True ($replacement -ne $first -and $replacement -match '^kv-sv-[a-f0-9]{12}$') 'A soft-deleted/unavailable saved name must be replaced, never purged or recovered.'
    Assert-True ((Resolve-LabKeyVaultName @arguments) -eq $replacement) 'The replacement name must also be persisted.'

    $active = @([pscustomobject]@{ name = 'legacy-owned-vault' })
    $fixture.Checks.Clear()
    Assert-True ((Resolve-LabKeyVaultName @arguments -ExistingVaults $active) -eq 'legacy-owned-vault' -and
        $fixture.Checks.Count -eq 0) 'An existing active vault must be retained, including legacy names.'
    $fixture.Protected = $null
    Assert-True ((Resolve-LabKeyVaultName @arguments -ExistingVaults $active) -eq 'legacy-owned-vault') 'An unset purge-protection property must be accepted as disabled by default.'
    $fixture.Protected = $true
    Assert-Throws { Resolve-LabKeyVaultName @arguments -ExistingVaults $active } 'Azure cannot disable it'
    $fixture.Protected = $false
    Assert-Throws { Resolve-LabKeyVaultName @arguments -ExistingVaults @($active[0], $active[0]) } 'Multiple active'
    $fixture.Fail = $true
    Assert-Throws { Resolve-LabKeyVaultName @arguments } 'metadata access denied'
    $fixture.Fail = $false
    $fixture.AlwaysUnavailable = $true
    Assert-Throws { Resolve-LabKeyVaultName @arguments } 'after five attempts'
    $fixture.AlwaysUnavailable = $false

    $bootstrap = @{
        SubscriptionId = $arguments.SubscriptionId; ProjectRoot = $scratch
        EnvironmentName = 'vault-test'; Prefix = 'caldova-lab04'
    }
    $fixture.Vaults = @(
        [pscustomobject]@{ name = 'unrelated-vault'; resourceGroup = 'another-group' }
        [pscustomobject]@{
            name = 'existing-bootstrap'; resourceGroup = 'rg-caldova-lab04-bootstrap-existing'
            tags = [pscustomobject]@{ 'azd-env-name' = 'vault-test' }
        }
        [pscustomobject]@{
            name = 'source-vault'; resourceGroup = 'rg-caldova-lab04-source-existing'
            tags = [pscustomobject]@{ 'azd-env-name' = 'vault-test' }
        }
    )
    Assert-True ((Resolve-Lab04BootstrapKeyVaultName @bootstrap) -eq 'existing-bootstrap') 'Bootstrap discovery must exclude source and unrelated vaults.'
    $fixture.Vaults = @()
    $bootstrap.EnvironmentName = 'fresh-environment'
    $fresh = Resolve-Lab04BootstrapKeyVaultName @bootstrap
    Assert-True ($fresh -match '^kv-caldoval-[a-f0-9]{12}$' -and $fresh.Length -le 24) 'Bootstrap names must meet Azure length and character limits.'

    $parent = Get-Content (Join-Path $root 'infra\main.bicep') -Raw
    $mapping = Get-Content (Join-Path $root 'infra\main.parameters.json') -Raw | ConvertFrom-Json
    $source = Get-Content (Join-Path $root 'infra\single-vm\infra\bicep\main.bicep') -Raw
    Assert-True ($parent -match 'keyVaultName:\s*keyVaultName' -and
        $mapping.parameters.keyVaultName.value -eq '${LAB04_KEY_VAULT_NAME}' -and
        $source -match 'keyVaultName:\s*keyVaultName') 'Resolved names must propagate into both vault modules.'
    $nameParameter = [regex]::Match($parent,
        '(?s)@minLength\(3\)\s*@maxLength\(24\).*?param keyVaultName string').Value
    Assert-True ($nameParameter -match "type:\s*'generate'" -and
        $nameParameter -match 'length:\s*24\b' -and
        $nameParameter -match 'noUpper:\s*true' -and
        $nameParameter -match 'noNumeric:\s*true' -and
        $nameParameter -match 'noSpecial:\s*true') 'Fresh AZD initialization must generate a valid vault name instead of prompting before preprovision.'
    foreach ($path in 'infra\lab04\complete\bootstrap.bicep', 'infra\single-vm\infra\bicep\workload.bicep') {
        $content = Get-Content (Join-Path $root $path) -Raw
        Assert-True ($content -notmatch 'enablePurgeProtection\s*:' -and
            $content -match 'enableSoftDelete:\s*true' -and $content -match 'name:\s*keyVaultName') 'Both vaults must retain soft delete, use the resolved name and omit purge protection; Azure rejects an explicit false.'
    }

    if ($IncludeAzdInitialization) {
        $azdCommand = (Get-Command azd -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        $azCommand = (Get-Command az -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
        $PSNativeCommandUseErrorActionPreference = $false
        $compiledJson = & $azCommand bicep build --file (Join-Path $root 'infra\main.bicep') --stdout --only-show-errors
        if ($LASTEXITCODE -ne 0) { throw 'Bicep compilation failed.' }
        $compiled = ($compiledJson -join [Environment]::NewLine) | ConvertFrom-Json
        $generation = $compiled.parameters.keyVaultName.metadata.azd
        Assert-True ($generation.type -eq 'generate' -and $generation.config.length -eq 24 -and
            $generation.config.noUpper -and $generation.config.noNumeric -and
            $generation.config.noSpecial) 'Compiled ARM metadata must retain valid AZD generation constraints.'
        $subscriptionId = & $azCommand account show --query id --output tsv --only-show-errors
        if ($LASTEXITCODE -ne 0 -or -not $subscriptionId) { throw 'AZD initialization checks require a signed-in Azure subscription for principal resolution; no resources will be deployed.' }

        foreach ($command in 'up', 'provision') {
            $fixtureRoot = Join-Path $scratch "azd-$command"
            $infra = Join-Path $fixtureRoot 'infra'
            $environmentRoot = Join-Path $fixtureRoot '.azure\vault-init-test'
            $null = New-Item -ItemType Directory -Path $infra, $environmentRoot -Force
            Set-Content -LiteralPath (Join-Path $fixtureRoot 'azure.yaml') -Value @'
name: vault-initialization-test
infra:
  provider: bicep
  path: ./infra
hooks:
  preprovision:
    shell: pwsh
    run: ./stop-before-deployment.ps1
    interactive: false
'@
            Set-Content -LiteralPath (Join-Path $infra 'main.bicep') -Value "targetScope = 'subscription'`n$nameParameter"
            @{
                parameters = @{ keyVaultName = $mapping.parameters.keyVaultName }
            } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $infra 'main.parameters.json')
            Set-Content -LiteralPath (Join-Path $fixtureRoot '.azure\config.json') -Value '{"defaultEnvironment":"vault-init-test"}'
            $envPath = Join-Path $environmentRoot '.env'
            Set-Content -LiteralPath $envPath -Value @"
AZURE_ENV_NAME="vault-init-test"
AZURE_SUBSCRIPTION_ID="$("$subscriptionId".Trim())"
AZURE_LOCATION="centralus"
REQUIRE_GENERATED_NAME="$($command -eq 'up')"
"@
            Set-Content -LiteralPath (Join-Path $fixtureRoot 'stop-before-deployment.ps1') -Value @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$configPath = Join-Path $PSScriptRoot '.azure\vault-init-test\config.json'
if (Test-Path -LiteralPath $configPath) {
    $config = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json
    $name = $config.infra.parameters.keyVaultName
    if ($name -cnotmatch '^[a-z]{24}$') { throw 'Generated name violates Key Vault constraints.' }
} elseif ($env:REQUIRE_GENERATED_NAME -eq 'True') {
    throw 'Generated name configuration is missing.'
}
azd env set LAB04_KEY_VAULT_NAME kv-fixture-final-name
if ($LASTEXITCODE -ne 0) { throw 'Unable to save the final checked-name fixture.' }
throw 'VAULT_INITIALIZATION_VERIFIED_NO_DEPLOYMENT'
'@
            $output = & $azdCommand $command --cwd $fixtureRoot --environment vault-init-test --no-prompt 2>&1
            Assert-True ($LASTEXITCODE -ne 0 -and
                ($output -join "`n").Contains('VAULT_INITIALIZATION_VERIFIED_NO_DEPLOYMENT')) "azd $command must reach preprovision without prompting or deploying, generating the initial name when needed. Output: $($output -join "`n")"
            $configPath = Join-Path $environmentRoot 'config.json'

            # With an env mapping, even an invalid saved generated value must not trigger regeneration.
            Set-Content -LiteralPath $configPath -Value '{"infra":{"parameters":{"keyVaultName":42}}}'
            Set-Content -LiteralPath (Join-Path $fixtureRoot 'stop-before-deployment.ps1') -Value @'
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$config = Get-Content -LiteralPath (Join-Path $PSScriptRoot '.azure\vault-init-test\config.json') -Raw | ConvertFrom-Json
if ($config.infra.parameters.keyVaultName -ne 42) { throw 'Saved environment mapping did not take precedence over generated configuration.' }
$name = azd env get-value LAB04_KEY_VAULT_NAME
if ($LASTEXITCODE -ne 0 -or "$name".Trim() -ne 'kv-fixture-final-name') { throw 'Final checked name was not preserved.' }
throw 'VAULT_FINAL_NAME_VERIFIED_NO_DEPLOYMENT'
'@
            $output = & $azdCommand $command --cwd $fixtureRoot --environment vault-init-test --no-prompt 2>&1
            Assert-True ($LASTEXITCODE -ne 0 -and
                ($output -join "`n").Contains('VAULT_FINAL_NAME_VERIFIED_NO_DEPLOYMENT')) "azd $command must prioritize the hook-saved name over generated configuration. Output: $($output -join "`n")"
            Write-Host "azd $command preprovision entry and saved-name checks passed; no infrastructure deployment was allowed."
        }
    }
}
finally {
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}

Write-Host 'Key Vault random naming, stable reruns, deleted-name rotation and purge protection checks passed.'
