Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$sourceRoot = Join-Path $projectRoot 'infra\single-vm'
$sourceDeploymentScript = Join-Path $sourceRoot 'scripts\Deploy-Lab.ps1'
Import-Module (Join-Path $sourceRoot 'scripts\SingleVm.Common.psm1')
Import-Module (Join-Path $sourceRoot 'scripts\Lab.Artifacts.psm1')
Import-Module (Join-Path $sourceRoot 'scripts\Lab.Preflight.psm1')
$sourceDefaults = Get-Content -LiteralPath (Join-Path $projectRoot 'infra\deployment.defaults.json') -Raw |
    ConvertFrom-Json -AsHashtable

function Get-SourceVmValue {
    param([System.Collections.IDictionary]$Values, [string]$Name, [string]$Default)

    if (-not $Values.Contains($Name)) { return $Default }
    $value = "$($Values[$Name])".Trim()
    if (-not $value) { throw "$Name must not be empty." }
    return $value
}

function Get-SourceVmBoolean {
    param([System.Collections.IDictionary]$Values, [string]$Name, [bool]$Default)

    $value = Get-SourceVmValue $Values $Name "$Default"
    $result = $false
    if (-not [bool]::TryParse($value, [ref]$result)) { throw "$Name must be true or false." }
    return $result
}

function Get-Lab04SourceVmConfiguration {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $enabled = Get-SourceVmBoolean $Values LAB04_DEPLOY_SOURCE_VM $true
    $tracked = Get-SourceVmBoolean $Values LAB04_TRACK_SOURCE_VM $false
    if (-not $enabled -and -not $tracked) {
        return @{ Enabled = $false; Tracked = $false }
    }

    $subscription = [guid](Get-SourceVmValue $Values AZURE_SUBSCRIPTION_ID '')
    $environmentName = Get-SourceVmValue $Values AZURE_ENV_NAME ''
    $prefix = Get-SourceVmValue $Values LAB04_PREFIX 'caldova-lab04'
    if (-not $environmentName) { throw 'AZURE_ENV_NAME is required for source VM ownership.' }
    $seed = "$subscription/$environmentName/$prefix"
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($seed))).Substring(0, 8).ToLowerInvariant()
    $group = "rg-$prefix-source-$hash"
    $savedGroup = Get-SourceVmValue $Values LAB04_SOURCE_VM_RESOURCE_GROUP $group
    if ($savedGroup -ne $group) {
        throw 'Source VM subscription, prefix, or environment changed. Use a new AZD environment; existing resources will not be adopted.'
    }
    $location = Get-SourceVmValue $Values LAB04_SOURCE_VM_LOCATION $sourceDefaults.LAB04_SOURCE_VM_LOCATION
    $bacpac = Get-SourceVmValue $Values LAB04_SOURCE_VM_BACPAC_PATH $sourceDefaults.LAB04_SOURCE_VM_BACPAC_PATH
    $arguments = @{
        ResourceGroupName = $group
        EnvironmentName = $environmentName
        Location = $location
        BacpacPath = [IO.Path]::GetFullPath($bacpac.Replace('\', [IO.Path]::DirectorySeparatorChar), $projectRoot)
        VmSize = Get-SourceVmValue $Values LAB04_SOURCE_VM_SIZE $sourceDefaults.LAB04_SOURCE_VM_SIZE
        DeployWebsite = Get-SourceVmBoolean $Values LAB04_SOURCE_VM_DEPLOY_WEBSITE $sourceDefaults.LAB04_SOURCE_VM_DEPLOY_WEBSITE
        SqlAdminLogin = Get-SourceVmValue $Values LAB04_SOURCE_VM_SQL_ADMIN_LOGIN 'labdbadmin'
        EnableManagementRdp = Get-SourceVmBoolean $Values LAB04_SOURCE_VM_ENABLE_RDP $false
        UseTemporaryPolicyExemption = Get-SourceVmBoolean $Values LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION $sourceDefaults.LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION
    }
    if ($arguments.DeployWebsite) {
        $package = $null
        if ($Values.Contains('LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH')) {
            $package = [IO.Path]::GetFullPath(
                (Get-SourceVmValue $Values LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH ''), $projectRoot)
        }
        $package = Resolve-LabWebsitePackagePath -ProjectRoot $sourceRoot -WebsitePackagePath $package
        if ($package) { $arguments.WebsitePackagePath = $package }
    }
    if ($Values.Contains('LAB04_SOURCE_VM_DEPLOYER_ADDRESS_PREFIX')) {
        $arguments.DeployerAddressPrefix = Get-SourceVmValue $Values LAB04_SOURCE_VM_DEPLOYER_ADDRESS_PREFIX ''
        Assert-SingleVmSources @($arguments.DeployerAddressPrefix)
    }
    if ($Values.Contains('LAB04_SOURCE_VM_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES')) {
        $arguments.AdditionalDeployerAddressPrefix = @(
            (Get-SourceVmValue $Values LAB04_SOURCE_VM_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES '').Split(',') |
                ForEach-Object Trim
        )
        Assert-SingleVmSources $arguments.AdditionalDeployerAddressPrefix
    }
    return @{
        Enabled = $enabled
        Tracked = $tracked
        SubscriptionId = $subscription.ToString()
        Arguments = $arguments
    }
}

function Test-Lab04SourceVmOwnership {
    param([Parameter(Mandatory)][hashtable]$Configuration)

    $account = Invoke-SingleVmAzure @('account', 'show')
    if ($account.id -ne $Configuration.SubscriptionId) {
        throw 'Azure CLI subscription differs from the parent AZD environment. Select it with az account set.'
    }
    $arguments = $Configuration.Arguments
    $group = Assert-SingleVmGroup -ResourceGroupName $arguments.ResourceGroupName `
        -EnvironmentName $arguments.EnvironmentName -AllowAbsent
    if ($group -and $group.location -ne $arguments.Location) {
        throw 'Source VM region changed. Restore the original region or use a new AZD environment.'
    }
    return $group
}

function Assert-Lab04SourceVmPrerequisites {
    param([Parameter(Mandatory)][hashtable]$Configuration)
    if ($Configuration.Enabled) {
        if ($PSVersionTable.PSVersion -lt [version]'7.2') {
            throw 'Source VM deployment requires PowerShell 7.2 or newer.'
        }
        Assert-SingleVmBacpac $configuration.Arguments.BacpacPath
        if ($configuration.Arguments.DeployWebsite) {
            if ($configuration.Arguments.ContainsKey('WebsitePackagePath')) {
                Assert-LabWebsitePackage -Path $configuration.Arguments.WebsitePackagePath
            } else {
                $null = Assert-LabWebsiteBuildTools
            }
        }
    }
}

function Get-Lab04SourceCredentialContext {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $subscription = [guid](Get-SourceVmValue $Values AZURE_SUBSCRIPTION_ID '')
    $environmentName = Get-SourceVmValue $Values AZURE_ENV_NAME ''
    if ($environmentName -notmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$') {
        throw 'A valid AZURE_ENV_NAME is required for the source credential handoff.'
    }
    $path = [IO.Path]::GetFullPath($projectRoot)
    if ($IsWindows) { $path = $path.ToLowerInvariant() }
    $owner = if ($IsWindows) {
        [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    } else { [Environment]::UserName }
    $binding = [ordered]@{
        Version = 1; Project = $path; Subscription = $subscription.ToString()
        Environment = $environmentName; Owner = $owner
    } | ConvertTo-Json -Compress
    $hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($binding))).ToLowerInvariant()
    return @{
        Binding = $binding
        Directory = Join-Path ([IO.Path]::GetTempPath()) "lab04-source-credentials-$hash"
    }
}

function Assert-Lab04SourceCredentialDirectory {
    param([Parameter(Mandatory)][string]$Path)

    if (-not $IsWindows -and -not ('System.IO.UnixFileMode' -as [type])) {
        throw 'Source credential filesystem permissions require PowerShell 7.3 or newer on macOS/Linux.'
    }
    $directory = Get-Item -LiteralPath $Path -Force
    if (-not $directory.PSIsContainer) { throw 'Source credential handoff path must be a directory.' }
    if ($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw 'Source credential handoff must not contain symbolic links or reparse points.'
    }
    $items = @($directory) + @(Get-ChildItem -LiteralPath $Path -Force)
    foreach ($item in $items) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Source credential handoff must not contain symbolic links or reparse points.'
        }
        if ($item.FullName -ne $Path -and ($item.PSIsContainer -or $item.Name -notin 'key.bin', 'credentials.json')) {
            throw 'Source credential directory contains unexpected entries; refusing unsafe cleanup.'
        }
        if ($IsWindows) {
            $acl = Get-Acl -LiteralPath $item.FullName
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
            $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
            if (-not $rules.Count -or @($rules | Where-Object {
                $_.IdentityReference -ne $sid -or $_.AccessControlType -ne 'Allow'
            }).Count -or ($item.FullName -eq $Path -and -not $acl.AreAccessRulesProtected)) {
                throw 'Source credential handoff permissions are not owner-only.'
            }
        } else {
            $expected = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite
            if ($item.PSIsContainer) { $expected = $expected -bor [IO.UnixFileMode]::UserExecute }
            if ([IO.File]::GetUnixFileMode($item.FullName) -ne $expected) {
                throw 'Source credential handoff permissions are not owner-only.'
            }
        }
    }
}

function Clear-Lab04SourceVmCredentials {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $context = Get-Lab04SourceCredentialContext $Values
    if (-not (Test-Path -LiteralPath $context.Directory) -and
        -not ([IO.DirectoryInfo]::new($context.Directory)).LinkTarget) { return }
    Assert-Lab04SourceCredentialDirectory -Path $context.Directory
    foreach ($name in 'credentials.json', 'key.bin') {
        $path = Join-Path $context.Directory $name
        if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    }
    Remove-Item -LiteralPath $context.Directory -Force
}

function Protect-Lab04SourcePassword {
    param([securestring]$Password, [byte[]]$Key, [string]$Binding)

    $pointer = [IntPtr]::Zero
    $plain = [byte[]]::new($Password.Length * 2)
    $crypto = [Security.Cryptography.AesGcm]::new($Key)
    try {
        $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
        [Runtime.InteropServices.Marshal]::Copy($pointer, $plain, 0, $plain.Length)
        $nonce = [byte[]]::new(12)
        [Security.Cryptography.RandomNumberGenerator]::Fill($nonce)
        $cipher = [byte[]]::new($plain.Length)
        $tag = [byte[]]::new(16)
        $crypto.Encrypt($nonce, $plain, $cipher, $tag, [Text.Encoding]::UTF8.GetBytes($Binding))
        return @{
            Nonce = [Convert]::ToBase64String($nonce)
            Ciphertext = [Convert]::ToBase64String($cipher)
            Tag = [Convert]::ToBase64String($tag)
        }
    } finally {
        $crypto.Dispose()
        [Array]::Clear($plain, 0, $plain.Length)
        if ($pointer -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer) }
    }
}

function Unprotect-Lab04SourcePassword {
    param([System.Collections.IDictionary]$Payload, [byte[]]$Key, [string]$Binding)

    $cipher = [Convert]::FromBase64String($Payload.Ciphertext)
    $plain = [byte[]]::new($cipher.Length)
    $password = [securestring]::new()
    $crypto = [Security.Cryptography.AesGcm]::new($Key)
    try {
        $crypto.Decrypt([Convert]::FromBase64String($Payload.Nonce), $cipher,
            [Convert]::FromBase64String($Payload.Tag), $plain, [Text.Encoding]::UTF8.GetBytes($Binding))
        if ($plain.Length % 2) { throw 'Source credential payload has invalid encoding.' }
        for ($index = 0; $index -lt $plain.Length; $index += 2) {
            $password.AppendChar([char]([int]$plain[$index] -bor ([int]$plain[$index + 1] -shl 8)))
        }
        $password.MakeReadOnly()
        return $password
    } catch {
        $password.Dispose()
        throw
    } finally {
        $crypto.Dispose()
        [Array]::Clear($plain, 0, $plain.Length)
    }
}

function Initialize-Lab04SourceVmCredentials {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    Clear-Lab04SourceVmCredentials $Values
    $configuration = Get-Lab04SourceVmConfiguration $Values
    if (-not $configuration.Enabled) { return }
    if ($PSVersionTable.PSVersion -lt [version]'7.2') { throw 'Source credential collection requires PowerShell 7.2 or newer.' }
    if (-not $IsWindows -and -not ('System.IO.UnixFileMode' -as [type])) {
        throw 'Source credential filesystem permissions require PowerShell 7.3 or newer on macOS/Linux.'
    }
    $context = Get-Lab04SourceCredentialContext $Values
    $admin = $null
    $sql = $null
    $key = [byte[]]::new(32)
    try {
        $admin = Read-Host 'Local labadmin password (applied during guest configuration)' -AsSecureString
        if ($admin.Length -lt 14 -or $admin.Length -gt 123) {
            throw 'The Windows password must contain 14 to 123 characters and meet Windows complexity requirements.'
        }
        $sql = Read-Host "SQL login $($configuration.Arguments.SqlAdminLogin) password" -AsSecureString
        if ($sql.Length -lt 14 -or $sql.Length -gt 128) {
            throw 'The SQL login password must contain 14 to 128 characters and meet SQL complexity requirements.'
        }
        [Security.Cryptography.RandomNumberGenerator]::Fill($key)
        $payload = @{
            Binding = $context.Binding
            AdminPassword = Protect-Lab04SourcePassword $admin $key "$($context.Binding)|Windows"
            SqlAdminPassword = Protect-Lab04SourcePassword $sql $key "$($context.Binding)|SQL"
        }
        $null = New-SingleVmPrivateDirectory -Path $context.Directory
        $keyPath = Join-Path $context.Directory 'key.bin'
        $payloadPath = Join-Path $context.Directory 'credentials.json'
        [IO.File]::WriteAllBytes($keyPath, $key)
        [IO.File]::WriteAllText($payloadPath, ($payload | ConvertTo-Json -Depth 5))
        if (-not $IsWindows) {
            $mode = [IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite
            [IO.File]::SetUnixFileMode($keyPath, $mode)
            [IO.File]::SetUnixFileMode($payloadPath, $mode)
        }
        Assert-Lab04SourceCredentialDirectory -Path $context.Directory
    } catch {
        $failure = $_
        try { Clear-Lab04SourceVmCredentials $Values }
        catch { throw "$($failure.Exception.Message) Source credential cleanup failed: $($_.Exception.Message)" }
        throw $failure
    } finally {
        if ($admin) { $admin.Dispose() }
        if ($sql) { $sql.Dispose() }
        [Array]::Clear($key, 0, $key.Length)
    }
}

function Read-Lab04SourceVmCredentials {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $context = Get-Lab04SourceCredentialContext $Values
    if (-not (Test-Path -LiteralPath $context.Directory)) {
        throw 'Source credentials are missing. Run azd provision or azd up to collect passwords in preprovision; postprovision-only retries cannot prompt for them.'
    }
    $key = $null
    $credentials = @{}
    try {
        Assert-Lab04SourceCredentialDirectory -Path $context.Directory
        $key = [IO.File]::ReadAllBytes((Join-Path $context.Directory 'key.bin'))
        $payload = Get-Content -LiteralPath (Join-Path $context.Directory 'credentials.json') -Raw | ConvertFrom-Json -AsHashtable
        if ($key.Length -ne 32 -or $payload.Binding -cne $context.Binding) {
            throw 'Source credential handoff belongs to another context or has an invalid key.'
        }
        $credentials.AdminPassword = Unprotect-Lab04SourcePassword $payload.AdminPassword $key "$($context.Binding)|Windows"
        $credentials.SqlAdminPassword = Unprotect-Lab04SourcePassword $payload.SqlAdminPassword $key "$($context.Binding)|SQL"
        if ($credentials.AdminPassword.Length -lt 14 -or $credentials.AdminPassword.Length -gt 123 -or
            $credentials.SqlAdminPassword.Length -lt 14 -or $credentials.SqlAdminPassword.Length -gt 128) {
            throw 'Source credential handoff contains invalid password lengths.'
        }
        Clear-Lab04SourceVmCredentials $Values
        return $credentials
    } catch {
        $failure = $_
        foreach ($password in $credentials.Values) { $password.Dispose() }
        try { Clear-Lab04SourceVmCredentials $Values }
        catch { throw "$($failure.Exception.Message) Source credential cleanup failed: $($_.Exception.Message)" }
        throw $failure
    } finally {
        if ($key) { [Array]::Clear($key, 0, $key.Length) }
    }
}

function Initialize-Lab04SourceVm {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $configuration = Get-Lab04SourceVmConfiguration $Values
    if (-not $configuration.Enabled -and -not $configuration.Tracked) { return }
    $group = Test-Lab04SourceVmOwnership $configuration
    if ($group -and -not $configuration.Tracked) {
        throw 'The source group already exists but is not registered to this parent environment. Refusing adoption.'
    }
    Assert-Lab04SourceVmPrerequisites $configuration
    if ($configuration.Enabled) {
        foreach ($provider in 'Microsoft.Compute', 'Microsoft.Network', 'Microsoft.Storage', 'Microsoft.KeyVault') {
            $registration = Invoke-SingleVmAzure @('provider', 'show', '--namespace', $provider)
            if ($registration.registrationState -ne 'Registered') {
                throw "Register $provider before combined deployment: az provider register --namespace $provider --wait"
            }
        }
        $existing = @()
        if ($group) {
            $existing = @(Invoke-SingleVmAzure @('vm', 'list', '--resource-group', $group.name))
        }
        $report = Test-LabRegion -SubscriptionId $configuration.SubscriptionId `
            -Location $configuration.Arguments.Location `
            -VirtualMachines @([pscustomobject]@{
                Name = 'app01'; Size = $configuration.Arguments.VmSize
                Image = 'MicrosoftSQLServer:sql2016sp3-ws2019:sqldev:latest'
                TrustedLaunch = $false; MinimumMemoryGB = 16
            }) -ExistingVirtualMachines $existing
        if (-not $report.Ready) { throw ($report.Issues -join [Environment]::NewLine) }
    }
    $groupTags = if ($group) { $group.tags | ConvertTo-Json -Compress } else { '{}' }
    foreach ($entry in @{
        LAB04_TRACK_SOURCE_VM = 'true'
        LAB04_SOURCE_VM_RESOURCE_GROUP = $configuration.Arguments.ResourceGroupName
        LAB04_SOURCE_VM_LOCATION = $configuration.Arguments.Location
        LAB04_SOURCE_VM_RESOURCE_GROUP_TAGS_BASE64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($groupTags))
    }.GetEnumerator()) {
        & azd env set $entry.Key $entry.Value
        if ($LASTEXITCODE -ne 0) { throw "Unable to save source lifecycle setting $($entry.Key)." }
    }
}

function Invoke-Lab04SourceVm {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $configuration = Get-Lab04SourceVmConfiguration $Values
    if (-not $configuration.Enabled) {
        Write-Host 'Source VM deployment is disabled. Previously tracked source resources remain managed by azd down.'
        return
    }
    if (-not $configuration.Tracked) { throw 'Source VM lifecycle was not initialized. Run azd up again.' }
    $null = Test-Lab04SourceVmOwnership $configuration
    $arguments = $configuration.Arguments
    $credentials = Read-Lab04SourceVmCredentials $Values
    $arguments.AdminPassword = $credentials.AdminPassword
    $arguments.SqlAdminPassword = $credentials.SqlAdminPassword
    try { & $sourceDeploymentScript @arguments -Confirm:$false }
    finally {
        foreach ($password in $credentials.Values) { $password.Dispose() }
        $null = $arguments.Remove('AdminPassword')
        $null = $arguments.Remove('SqlAdminPassword')
    }
    Write-Host "Source VM is ready in $($arguments.ResourceGroupName). Connection details are in infra\single-vm\artifacts\single-vm."
}

function Test-Lab04SourceVmTeardown {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $configuration = Get-Lab04SourceVmConfiguration $Values
    if (-not $configuration.Tracked) { return }
    $group = Test-Lab04SourceVmOwnership $configuration
    if (-not $group) { return }
    # AZD deletes groups from its latest completed parent deployment, not from arbitrary environment tags.
    $deployments = @(Invoke-SingleVmAzure @('deployment', 'sub', 'list') | Where-Object {
        $tagsProperty = $_.PSObject.Properties['tags']
        if (-not $tagsProperty -or -not $tagsProperty.Value) { return $false }
        $tags = $tagsProperty.Value.PSObject.Properties
        $project = $tags['azd-project-name']
        $environment = $tags['azd-env-name']
        $layer = $tags['azd-layer-name']
        $project -and $project.Value -ceq 'bootcamp-deployment' -and
            $environment -and $environment.Value -ceq $configuration.Arguments.EnvironmentName -and
            (-not $layer -or -not $layer.Value) -and
            $_.properties.provisioningState -cin @('Succeeded', 'Failed')
    })
    $deployment = $deployments | Sort-Object { $_.properties.timestamp } -Descending | Select-Object -First 1
    if (-not $deployment) { throw 'No parent deployment tracks the source VM group. Refusing unsafe teardown.' }
    $record = Invoke-SingleVmAzure @('deployment', 'sub', 'show', '--name', $deployment.name)
    $outputResources = $record.properties.PSObject.Properties['outputResources']
    $ids = if ($outputResources) { @($outputResources.Value | ForEach-Object id) } else { @() }
    if ($group.id -notin $ids) {
        throw 'The parent deployment does not track the source group. Repair parent provisioning before azd down.'
    }
    Write-Host "azd down includes ALL resources in $($group.name), including the source database and disks, after its normal confirmation."
}

Export-ModuleMember -Function Get-Lab04SourceVmConfiguration, Assert-Lab04SourceVmPrerequisites,
    Initialize-Lab04SourceVm, Invoke-Lab04SourceVm, Test-Lab04SourceVmTeardown,
    Initialize-Lab04SourceVmCredentials, Clear-Lab04SourceVmCredentials
