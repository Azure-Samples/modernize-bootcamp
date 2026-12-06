Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-LabAzureJson {
    param([Parameter(Mandatory)][string[]]$Arguments)

    $result = & az @Arguments --output json --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Azure lookup failed ($($Arguments -join ' ')): $($result -join [Environment]::NewLine)"
    }
    if (-not $result) {
        throw "Azure lookup returned no JSON ($($Arguments -join ' '))."
    }
    return ($result -join [Environment]::NewLine) | ConvertFrom-Json
}

function Get-LabSkuCapabilities {
    param([Parameter(Mandatory)]$Sku)

    $capabilities = @{}
    foreach ($capability in $Sku.capabilities) {
        $capabilities[$capability.name] = $capability.value
    }
    return $capabilities
}

function Test-LabRegion {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$Location,
        [Parameter(Mandatory)][object[]]$VirtualMachines,
        [object[]]$ExistingVirtualMachines = @()
    )

    $issues = [Collections.Generic.List[string]]::new()
    $skus = @(Invoke-LabAzureJson @('vm', 'list-skus', '--subscription', $SubscriptionId,
        '--location', $Location, '--resource-type', 'virtualMachines', '--all'))
    $images = @{}
    $familyDemand = @{}
    $totalDemand = 0
    foreach ($vm in $VirtualMachines) {
        $sku = $skus | Where-Object name -EQ $vm.Size | Select-Object -First 1
        if (-not $sku) {
            $issues.Add("$($vm.Name): size $($vm.Size) is not offered.")
            continue
        }
        if (@($sku.restrictions | Where-Object type -EQ 'Location').Count) {
            $issues.Add("$($vm.Name): $($vm.Size) is restricted for this subscription.")
        }
        $caps = Get-LabSkuCapabilities $sku
        if (-not $caps.ContainsKey('vCPUs') -or -not $caps.ContainsKey('MemoryGB')) {
            $issues.Add("$($vm.Name): Azure did not report CPU/memory capabilities.")
            continue
        }
        if ($vm.Name -eq 'migrate01' -and ([int]$caps.vCPUs -lt 8 -or [decimal]$caps.MemoryGB -lt 32)) {
            $issues.Add('migrate01 requires at least 8 vCPUs and 32 GB RAM.')
        }
        $minimumMemory = $vm.PSObject.Properties['MinimumMemoryGB']
        if ($minimumMemory -and [decimal]$caps.MemoryGB -lt [decimal]$minimumMemory.Value) {
            $issues.Add("$($vm.Name): $($vm.Size) requires at least $($minimumMemory.Value) GB RAM for its workloads.")
        }
        if (-not $images.ContainsKey($vm.Image)) {
            $images[$vm.Image] = Invoke-LabAzureJson @('vm', 'image', 'show', '--subscription',
                $SubscriptionId, '--location', $Location, '--urn', $vm.Image)
        }
        $image = $images[$vm.Image]
        if (-not $caps.ContainsKey('HyperVGenerations') -or
            $image.hyperVGeneration -notin ($caps.HyperVGenerations -split ',')) {
            $issues.Add("$($vm.Name): image generation $($image.hyperVGeneration) is incompatible with $($vm.Size).")
        }
        if (-not $caps.ContainsKey('CpuArchitectureType') -or $caps.CpuArchitectureType -ne $image.architecture) {
            $issues.Add("$($vm.Name): image and VM CPU architectures do not match or are unknown.")
        }
        if ($vm.TrustedLaunch -and ($image.hyperVGeneration -ne 'V2' -or
            $caps['TrustedLaunchDisabled'] -eq 'True')) {
            $issues.Add("$($vm.Name): the image/size does not support the required Trusted Launch configuration.")
        }
        if (-not $familyDemand.ContainsKey($sku.family)) { $familyDemand[$sku.family] = 0 }
        $familyDemand[$sku.family] += [int]$caps.vCPUs
        $totalDemand += [int]$caps.vCPUs
    }

    # Existing lab VMs already consume the quota reported by Azure.
    foreach ($vm in ($ExistingVirtualMachines | Where-Object { $_.name -in $VirtualMachines.Name })) {
        $sku = $skus | Where-Object name -EQ $vm.hardwareProfile.vmSize | Select-Object -First 1
        if (-not $sku) {
            $issues.Add("Cannot account for existing VM $($vm.name) size $($vm.hardwareProfile.vmSize).")
            continue
        }
        $caps = Get-LabSkuCapabilities $sku
        if (-not $caps.ContainsKey('vCPUs')) {
            $issues.Add("Cannot account for existing VM $($vm.name) CPU quota.")
            continue
        }
        if ($familyDemand.ContainsKey($sku.family)) {
            $familyDemand[$sku.family] -= [int]$caps.vCPUs
        }
        $totalDemand -= [int]$caps.vCPUs
    }
    $usage = @(Invoke-LabAzureJson @('vm', 'list-usage', '--subscription', $SubscriptionId, '--location', $Location))
    $demands = @{} + $familyDemand
    $demands['cores'] = $totalDemand
    foreach ($family in $demands.Keys) {
        $quota = $usage | Where-Object { $_.name.value -eq $family } | Select-Object -First 1
        $required = [Math]::Max(0, $demands[$family])
        if (-not $quota) {
            $issues.Add("Quota information is unavailable for $family.")
        } elseif (($quota.limit - $quota.currentValue) -lt $required) {
            $issues.Add("$family quota: need $required additional vCPUs; $($quota.limit - $quota.currentValue) available.")
        }
    }
    return [pscustomobject]@{ Location = $Location; Issues = @($issues); Ready = $issues.Count -eq 0 }
}

function Assert-LabDeploymentPreflight {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$Location,
        [Parameter(Mandatory)][object[]]$VirtualMachines,
        [string[]]$AlternativeLocations = @('westus2', 'westus3', 'centralus')
    )

    $providers = @(Invoke-LabAzureJson @('provider', 'list', '--subscription', $SubscriptionId))
    foreach ($provider in 'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.Storage', 'Microsoft.KeyVault', 'Microsoft.DevTestLab') {
        $registration = $providers | Where-Object namespace -EQ $provider | Select-Object -First 1
        if ($provider -eq 'Microsoft.DevTestLab' -and
            (-not $registration -or $registration.registrationState -ne 'Registered')) {
            Write-Host "Registering Microsoft.DevTestLab in subscription $SubscriptionId and waiting for completion."
            $result = & az provider register --subscription $SubscriptionId --namespace Microsoft.DevTestLab `
                --wait --output none --only-show-errors 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Microsoft.DevTestLab registration failed. Ensure the deployment identity has subscription-level provider registration permission. Azure error: $($result -join [Environment]::NewLine)"
            }
            $registration = Invoke-LabAzureJson @('provider', 'show', '--subscription', $SubscriptionId,
                '--namespace', 'Microsoft.DevTestLab')
            if (-not $registration -or $registration.registrationState -ne 'Registered') {
                throw 'Microsoft.DevTestLab registration did not reach Registered. Deployment cannot continue.'
            }
        }
        if (-not $registration -or $registration.registrationState -ne 'Registered') {
            throw "$provider must be registered before deployment. An authorized operator can run: az provider register --subscription $SubscriptionId --namespace $provider --wait"
        }
    }
    $existing = @()
    $exists = Invoke-LabAzureJson @('group', 'exists', '--subscription', $SubscriptionId, '--name', $ResourceGroupName)
    if ($exists) {
        $group = Invoke-LabAzureJson @('group', 'show', '--subscription', $SubscriptionId, '--name', $ResourceGroupName)
        $existing = @(Invoke-LabAzureJson @('vm', 'list', '--subscription', $SubscriptionId, '--resource-group', $ResourceGroupName))
        if ('web02' -in @($existing | ForEach-Object name)) {
            throw 'This resource group uses the older two-web-server topology. Use a new resource group for the jumpbox topology; automatic removal of existing servers is not supported.'
        }
        if (@($existing | Where-Object location -NE $Location).Count -or $group.location -ne $Location) {
            throw "Existing resource group $ResourceGroupName or its VMs have a different location from $Location. Use a new resource group when changing regions."
        }
        if ('migrate01' -in @($existing | ForEach-Object name) -and 'migrate01' -notin $VirtualMachines.Name) {
            throw 'This lab already contains migrate01. Pass -DeployMigrateAppliance to preserve it; omission is not an appliance-removal workflow.'
        }
    }
    $report = $null
    $lookupFailure = $null
    try {
        $report = Test-LabRegion -SubscriptionId $SubscriptionId -Location $Location `
            -VirtualMachines $VirtualMachines -ExistingVirtualMachines $existing
    } catch {
        $lookupFailure = $_.Exception.Message
    }
    if ($report -and $report.Ready) {
        Write-Host "Preflight passed in $Location. SKU eligibility, images and quota are verified; physical capacity is not guaranteed."
        return
    }
    $details = if ($lookupFailure) { $lookupFailure } else { $report.Issues -join [Environment]::NewLine }
    $alternatives = [Collections.Generic.List[string]]::new()
    foreach ($candidate in ($AlternativeLocations | Select-Object -Unique)) {
        if ($candidate -eq $Location) { continue }
        try {
            $alternative = Test-LabRegion -SubscriptionId $SubscriptionId -Location $candidate -VirtualMachines $VirtualMachines
            if ($alternative.Ready) {
                $alternatives.Add("$candidate passed SKU/image/quota checks for a new lab.")
            } else {
                $alternatives.Add("$candidate failed: $($alternative.Issues -join '; ')")
            }
        } catch {
            $alternatives.Add("$candidate could not be verified: $($_.Exception.Message)")
        }
    }
    throw "Deployment preflight failed in ${Location}:`n$details`n$($alternatives -join [Environment]::NewLine)`nNo region or size was changed. Select -Location explicitly; use a new resource group for another region. No deployment resources have been created by this invocation."
}

function Get-LabAllocationFailureGuidance {
    param([Parameter(Mandatory)][string]$Details)

    if ($Details -match '(?i)AllocationFailed|ZonalAllocationFailed|SkuNotAvailable|OverconstrainedAllocationRequest') {
        return 'Azure could not allocate the requested VM capacity despite preflight. Partial, billable resources may exist. Inspect the resource group and deployment errors, then explicitly retry or deploy to a new resource group in another region. No automatic relocation or deletion was performed.'
    }
    return 'Inspect Azure deployment errors before retrying. Partial, billable resources may exist; no automatic relocation or deletion was performed.'
}

Export-ModuleMember -Function Assert-LabDeploymentPreflight, Get-LabAllocationFailureGuidance, Test-LabRegion
