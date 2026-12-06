Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-SingleVmAzure {
    param([Parameter(Mandatory)][string[]]$Arguments, [switch]$NoJson)
    $PSNativeCommandUseErrorActionPreference = $false
    $format = if ($NoJson) { 'none' } else { 'json' }
    $output = & az @Arguments --output $format --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Azure $($Arguments[0]) $($Arguments[1]) failed (exit $LASTEXITCODE): $($output -join [Environment]::NewLine)" }
    if (-not $NoJson) {
        if (-not $output) { throw 'Azure CLI returned no JSON.' }
        ($output -join [Environment]::NewLine) | ConvertFrom-Json
    }
}

function Assert-SingleVmSources {
    param([Parameter(Mandatory)][string[]]$Sources)
    foreach ($source in $Sources) {
        $address = [Net.IPAddress]::None
        if ($source -notmatch '^(?:\d{1,3}\.){3}\d{1,3}/32$' -or
            -not [Net.IPAddress]::TryParse($source.Split('/')[0], [ref]$address) -or
            $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
            $address.ToString() -ne $source.Split('/')[0] -or $address.Equals([Net.IPAddress]::Any)) {
            throw "SingleVm requires explicit IPv4 /32 sources, not '$source'."
        }
    }
}

function Assert-SingleVmBacpac {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "The mandatory eshop BACPAC was not found: $Path. Supply -BacpacPath; no seed fallback is available."
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
    try {
        $origin = $archive.GetEntry('Origin.xml')
        if (-not $origin -or -not $archive.GetEntry('model.xml')) { throw 'BACPAC must contain model.xml and Origin.xml.' }
        $reader = [IO.StreamReader]::new($origin.Open())
        try { [xml]$xml = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($xml.DacOrigin.PackageProperties.ContainsExportedData -ne 'true') {
            throw 'BACPAC must contain exported data.'
        }
    } finally { $archive.Dispose() }
}

function Assert-SingleVmGroup {
    param([Parameter(Mandatory)][string]$ResourceGroupName, [string]$EnvironmentName = '', [switch]$AllowAbsent)
    if ($ResourceGroupName -notmatch '^[A-Za-z0-9_().-]{1,90}$' -or $ResourceGroupName.EndsWith('.')) {
        throw 'Invalid SingleVm resource-group name.'
    }
    $exists = Invoke-SingleVmAzure @('group', 'exists', '--name', $ResourceGroupName)
    if (-not $exists) {
        if ($AllowAbsent) { return $null }
        throw "SingleVm resource group $ResourceGroupName does not exist."
    }
    $group = Invoke-SingleVmAzure @('group', 'show', '--name', $ResourceGroupName)
    $tags = @{}
    $tagProperty = $group.PSObject.Properties['tags']
    if ($tagProperty -and $tagProperty.Value) {
        foreach ($property in $tagProperty.Value.PSObject.Properties) { $tags[$property.Name] = $property.Value }
    }
    if ($tags['scenario'] -ne 'single-vm' -or $tags['workload'] -ne 'on-prem-modernization-lab' -or
        $tags['azd-project-name'] -ne 'on-prem-simulator-single-vm' -or
        $tags['azd-env-name'] -ne $EnvironmentName) {
        throw 'Resource group is not owned by this SingleVm environment; refusing adoption or deletion.'
    }
    $resources = @(Invoke-SingleVmAzure @('resource', 'list', '--resource-group', $ResourceGroupName))
    foreach ($resource in $resources) {
        $tagProperty = $resource.PSObject.Properties['tags']
        $scenario = if ($tagProperty -and $tagProperty.Value) { $tagProperty.Value.PSObject.Properties['scenario'] } else { $null }
        if ($scenario -and $scenario.Value -ne 'single-vm') { throw 'Resource group contains a different scenario.' }
    }
    $group
}

function Get-SingleVmDeploymentName {
    param([string]$ResourceGroupName, [string]$EnvironmentName)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $hash = [BitConverter]::ToString($sha.ComputeHash(
            [Text.Encoding]::UTF8.GetBytes("$ResourceGroupName/$EnvironmentName"))).Replace('-', '').Substring(0, 24).ToLowerInvariant()
        "singlevm-$hash"
    } finally { $sha.Dispose() }
}

function Get-SingleVmDiskStorageTypes {
    param($VirtualMachine)

    $types = @{
        OsDiskStorageAccountType = 'StandardSSD_LRS'
        DataDiskStorageAccountType = 'StandardSSD_LRS'
    }
    if ($null -eq $VirtualMachine) { return $types }
    $disks = @{ OsDiskStorageAccountType = $VirtualMachine.storageProfile.osDisk }
    $dataDisks = @($VirtualMachine.storageProfile.dataDisks | Where-Object lun -EQ 0)
    if ($dataDisks.Count -gt 1) { throw 'SingleVm found multiple data disks at LUN 0.' }
    if ($dataDisks.Count) { $disks.DataDiskStorageAccountType = $dataDisks[0] }
    foreach ($entry in $disks.GetEnumerator()) {
        $id = [string]$entry.Value.managedDisk.id
        if ([string]::IsNullOrWhiteSpace($id)) { throw "Existing SingleVm disk '$($entry.Key)' has no managed disk ID." }
        # VM metadata can omit the SKU; the disk resource is authoritative.
        $disk = Invoke-SingleVmAzure @('disk', 'show', '--ids', $id)
        if ([string]::IsNullOrWhiteSpace([string]$disk.sku.name)) {
            throw "Existing SingleVm disk '$id' returned no storage account type."
        }
        $types[$entry.Key] = [string]$disk.sku.name
    }
    return $types
}

function Get-SingleVmEnvironment {
    foreach ($name in 'AZURE_ENV_NAME', 'AZURE_SUBSCRIPTION_ID', 'AZURE_LOCATION') {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) { throw "$name is required." }
    }
    $subscription = [guid]::Parse($env:AZURE_SUBSCRIPTION_ID)
    $account = Invoke-SingleVmAzure @('account', 'show')
    if ($account.id -ne $subscription.ToString()) { throw 'Azure CLI subscription differs from azd. Select it explicitly with az account set.' }
    if ($null -ne $env:AZURE_RESOURCE_GROUP -and [string]::IsNullOrWhiteSpace($env:AZURE_RESOURCE_GROUP)) {
        throw 'AZURE_RESOURCE_GROUP must not be empty. Unset it to use the environment-derived default.'
    }
    $group = if ($env:AZURE_RESOURCE_GROUP) { $env:AZURE_RESOURCE_GROUP.Trim() } else { "rg-opmlab-single-$env:AZURE_ENV_NAME" }
    @{ ResourceGroupName=$group; Location=$env:AZURE_LOCATION; EnvironmentName=$env:AZURE_ENV_NAME }
}

function New-SingleVmPrivateDirectory {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) { throw "Private deployment directory already exists: $Path" }
    if ($IsWindows) {
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.WindowsIdentity]::GetCurrent().User, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow'))
        [IO.FileSystemAclExtensions]::Create([IO.DirectoryInfo]::new($Path), $acl)
    } else {
        $mode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute
        $null = [IO.Directory]::CreateDirectory($Path, $mode)
        if ([IO.File]::GetUnixFileMode($Path) -ne $mode) {
            throw "Could not establish owner-only permissions on $Path."
        }
    }
}

function Get-SingleVmResources {
    param([Parameter(Mandatory)][string]$ResourceGroupName)
    $storage = @(Invoke-SingleVmAzure @('storage', 'account', 'list', '--resource-group', $ResourceGroupName))
    $vault = @(Invoke-SingleVmAzure @('keyvault', 'list', '--resource-group', $ResourceGroupName))
    $vms = @(Invoke-SingleVmAzure @('vm', 'list', '--resource-group', $ResourceGroupName))
    $ips = @(Invoke-SingleVmAzure @('network', 'public-ip', 'list', '--resource-group', $ResourceGroupName))
    if ($storage.Count -ne 1 -or $vault.Count -ne 1 -or $vms.Count -ne 1 -or $vms[0].name -ne 'app01' -or $ips.Count -ne 1) {
        throw 'SingleVm inventory must contain exactly app01, one Storage account, one vault and one public IP.'
    }
    $website = $true
    $tags = $vms[0].PSObject.Properties['tags']
    if ($tags -and $tags.Value -and $tags.Value.PSObject.Properties['singlevm-website-enabled']) {
        if (-not [bool]::TryParse([string]$tags.Value.'singlevm-website-enabled', [ref]$website)) {
            throw 'Invalid deployed singlevm-website-enabled mode; rerun source provisioning.'
        }
    } else {
        Write-Warning 'Legacy source deployment has no website mode; treating it as website-enabled. Reprovision to record an explicit mode.'
    }
    [pscustomobject]@{ storageAccountName=$storage[0].name; keyVaultName=$vault[0].name; publicIp=$ips[0].ipAddress; vmName='app01'; deployWebsite=$website }
}

function Invoke-SingleVmGuest {
    param(
        [string]$ResourceGroupName, $Resources, [string[]]$AllowedSources,
        [bool]$EnableManagementRdp, [string]$SqlAdminLogin,
        [bool]$DeployWebsite = $true,
        [ValidateSet('Configure', 'Test', 'Reset')][string]$Action = 'Configure',
        [switch]$AfterRuntimeRestart
    )
    $bootstrap = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\configuration\powershell\Invoke-SingleVmBootstrap.ps1'))
    $started = [DateTimeOffset]::UtcNow
    $deadline = $started.AddMinutes(15)
    do {
        $state = Invoke-SingleVmAzure @('vm', 'get-instance-view', '--resource-group', $ResourceGroupName, '--name', 'app01',
            '--query', "{power:instanceView.statuses[?code=='PowerState/running'].code | [0], ready:instanceView.vmAgent.statuses[?code=='ProvisioningState/succeeded'].time | [0]}")
        if ($state.power -and $state.ready -and [DateTimeOffset]$state.ready -ge $started) { break }
        if ([DateTimeOffset]::UtcNow -ge $deadline) { throw 'SingleVm did not report a fresh Ready guest-agent heartbeat within 15 minutes.' }
        Start-Sleep -Seconds 15
    } while ($true)
    $result = Invoke-SingleVmAzure @('vm', 'run-command', 'invoke', '--resource-group', $ResourceGroupName,
        '--name', 'app01', '--command-id', 'RunPowerShellScript', '--scripts', "@$bootstrap", '--parameters',
        "StorageAccountName=$($Resources.storageAccountName)", "KeyVaultName=$($Resources.keyVaultName)",
        "AllowedSourcesCsv=$($AllowedSources -join ',')", "EnableManagementRdp=$($EnableManagementRdp.ToString().ToLowerInvariant())",
        "SqlAdminLogin=$SqlAdminLogin", "Action=$Action", "DeployWebsite=$($DeployWebsite.ToString().ToLowerInvariant())")
    $errors = @($result.value | Where-Object { $_.code -like 'ComponentStatus/StdErr/*' -and $_.message } | ForEach-Object message)
    if ($errors.Count) { throw "SingleVm $Action guest failure: $($errors -join [Environment]::NewLine)" }
    $stdout = ($result.value | Where-Object code -like 'ComponentStatus/StdOut/*' | ForEach-Object message) -join "`n"
    if ($Action -eq 'Configure' -and $stdout -like '*SingleVm restart required.*') {
        if ($AfterRuntimeRestart) { throw '.NET Framework still requires installation after its bounded restart.' }
        Invoke-SingleVmAzure -NoJson @('vm', 'restart', '--resource-group', $ResourceGroupName, '--name', 'app01')
        Invoke-SingleVmGuest -ResourceGroupName $ResourceGroupName -Resources $Resources -AllowedSources $AllowedSources `
            -EnableManagementRdp $EnableManagementRdp -SqlAdminLogin $SqlAdminLogin -DeployWebsite $DeployWebsite -Action Configure -AfterRuntimeRestart
        return
    }
    if ($stdout -notlike "*SingleVm $Action completed.*") { throw "SingleVm $Action did not confirm completion: $stdout" }
    Write-Host $stdout
}

Export-ModuleMember -Function Invoke-SingleVmAzure, Assert-SingleVmSources, Assert-SingleVmBacpac, Assert-SingleVmGroup,
    Get-SingleVmDeploymentName, Get-SingleVmDiskStorageTypes, Get-SingleVmEnvironment, New-SingleVmPrivateDirectory,
    Get-SingleVmResources, Invoke-SingleVmGuest
