[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'assets\scripts\Lab04DatabaseImport.ps1')
$scratch = Join-Path ([IO.Path]::GetTempPath()) "native-test-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$null = New-Item -ItemType Directory -Path $scratch

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Action, [string[]]$Expected)
    try { & $Action }
    catch {
        foreach ($text in $Expected) {
            if (-not $_.Exception.Message.Contains($text)) { throw }
        }
        return
    }
    throw "Expected an error containing '$($Expected -join "', '")'."
}

try {
    $cache = Get-Lab04SqlPackageCachePath -ProjectRoot $root
    if ($IsWindows) {
        $localData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
        $architecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant()
        Assert-True ($cache.StartsWith($localData) -and -not $cache.StartsWith($root)) 'Windows cache must be per-user and independent of repository depth.'
        Assert-True ($cache.EndsWith("170.5.96\$architecture")) 'Cache must isolate the pinned version and process architecture.'

        $versionStub = Join-Path $scratch 'version.cmd'
        Set-Content -LiteralPath $versionStub -Value "@echo fixture-version-error 1>&2`r`n@exit /b 9"
        Assert-Throws { Assert-Lab04SqlPackageVersion $versionStub } @('exit code 9', 'fixture-version-error')
        Set-Content -LiteralPath $versionStub -Value "@echo 170.5.96.0`r`n@exit /b 0"
        Assert-Throws { Assert-Lab04SqlPackageVersion $versionStub } @('missing', 'SNI')

        $nativeDirectory = Join-Path $scratch "runtimes\win-$architecture\native"
        $null = New-Item -ItemType Directory -Path $nativeDirectory -Force
        $nativeFile = Join-Path $nativeDirectory 'Microsoft.Data.SqlClient.SNI.dll'
        Set-Content -LiteralPath $nativeFile -Value 'not a native library'
        Assert-Throws { Assert-Lab04SqlPackageVersion $versionStub } @('native readiness check failed', 'Win32 error')

        $deepRoot = Join-Path $scratch ('d' * 170)
        $deepNative = Join-Path $deepRoot "runtimes\win-$architecture\native"
        $null = New-Item -ItemType Directory -Path $deepNative -Force
        Set-Content -LiteralPath (Join-Path $deepNative 'Microsoft.Data.SqlClient.SNI.dll') -Value 'fixture'
        Assert-Throws {
            Assert-Lab04SqlPackageNativeDependencies (Join-Path $deepRoot 'sqlpackage.exe')
        } @('native library path is too long', 'under 240')
    }
    else {
        Assert-True ($cache -eq (Join-Path $root '.azure/tools/sqlpackage/170.5.96')) 'Non-Windows cache behavior must be unchanged.'
    }

    & {
        $fixtureCache = Join-Path $scratch 'cache'
        function Get-Lab04SqlPackageCachePath { param($ProjectRoot) return $fixtureCache }
        $null = New-Item -ItemType Directory -Path $fixtureCache
        Assert-Throws { Resolve-Lab04SqlPackage $root } 'incomplete'
        $executable = Join-Path $fixtureCache (Get-Lab04SqlPackageExecutableName)
        Set-Content -LiteralPath $executable -Value 'fixture'
        $script:readinessCalls = 0
        function Assert-Lab04SqlPackageVersion {
            param($ExecutablePath)
            Assert-True ($ExecutablePath -eq $executable) 'Resolver checked the wrong executable.'
            $script:readinessCalls++
        }
        Assert-True ((Resolve-Lab04SqlPackage $root) -eq $executable -and $script:readinessCalls -eq 1) 'Cached resolution must check readiness once without reinstalling.'
        function Assert-Lab04SqlPackageVersion { param($ExecutablePath) throw 'fixture native readiness failure' }
        Assert-Throws { Resolve-Lab04SqlPackage $root } 'fixture native readiness failure'
    }

    $nativeScript = Join-Path $scratch 'native.ps1'
    @'
param([Parameter(ValueFromRemainingArguments)][string[]]$Arguments)
$operation = if ($Arguments[0] -eq 'deployment') {
    "$($Arguments[0]) $($Arguments[1]) $($Arguments[2])"
} else { "$($Arguments[0]) $($Arguments[1])" }
$mode = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'mode.txt') -Raw
if ($operation -eq $mode.Trim()) {
    [Console]::Error.WriteLine('fixture POLICY_DENIED details')
    exit 7
}
if ($operation -eq 'bicep build') { '{"resources":[]}' }
elseif ($operation -eq 'deployment sub show') { '{"properties":{"provisioningState":"Succeeded"}}' }
elseif ($Arguments -contains 'none') { }
else { '{"id":"fixture-success"}' }
'@ | Set-Content -LiteralPath $nativeScript
    $common = Import-Module (Join-Path $root 'infra\single-vm\scripts\SingleVm.Common.psm1') -Force -PassThru
    $deployments = Import-Module (Join-Path $root 'infra\single-vm\scripts\Lab.Deployments.psm1') -Force -PassThru
    foreach ($module in @($common, $deployments)) {
        & $module {
            param($NativeScript)
            $script:nativeScript = $NativeScript
            function script:az {
                $executable = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
                & $executable -NoLogo -NoProfile -NonInteractive -File $script:nativeScript @args
            }
        } $nativeScript
    }
    Set-Content -LiteralPath (Join-Path $scratch 'mode.txt') -Value 'account show'
    Assert-Throws { Invoke-SingleVmAzure @('account', 'show') } @('Azure account show failed (exit 7)', 'POLICY_DENIED details')
    Assert-True $PSNativeCommandUseErrorActionPreference 'Native error promotion must remain enabled in the caller.'
    Set-Content -LiteralPath (Join-Path $scratch 'mode.txt') -Value 'success'
    Assert-True ((Invoke-SingleVmAzure @('account', 'show')).id -eq 'fixture-success') 'Success must return parsed JSON.'
    Assert-True ($null -eq (Invoke-SingleVmAzure @('group', 'create') -NoJson)) 'NoJson success must not leak process output.'

    & $common {
        $script:diskCalls = [Collections.Generic.List[string]]::new()
        $script:failDiskLookup = $false
        $script:emptyDiskSku = $false
        function script:Invoke-SingleVmAzure {
            param([string[]]$Arguments)
            if ($Arguments[0] -ne 'disk' -or $Arguments[1] -ne 'show' -or $Arguments[2] -ne '--ids') {
                throw 'Disk SKU discovery must only read disk metadata.'
            }
            $script:diskCalls.Add($Arguments[3])
            if ($script:failDiskLookup) { throw 'fixture disk read denied' }
            $sku = if ($script:emptyDiskSku) { '' } elseif ($Arguments[3] -eq '/os-disk') { 'Standard_LRS' } else { 'Premium_LRS' }
            return @{ sku = @{ name = $sku } }
        }
    }
    $fresh = Get-SingleVmDiskStorageTypes
    Assert-True ($fresh.OsDiskStorageAccountType -eq 'StandardSSD_LRS' -and
        $fresh.DataDiskStorageAccountType -eq 'StandardSSD_LRS' -and
        (& $common { $script:diskCalls.Count }) -eq 0) 'Fresh VM creation must retain the existing SSD defaults without disk lookups.'
    $vm = @{
        storageProfile = @{
            osDisk = @{ managedDisk = @{ id = '/os-disk' } }
            dataDisks = @(@{ lun = 0; managedDisk = @{ id = '/data-disk' } })
        }
    }
    $preserved = Get-SingleVmDiskStorageTypes $vm
    Assert-True ($preserved.OsDiskStorageAccountType -eq 'Standard_LRS' -and
        $preserved.DataDiskStorageAccountType -eq 'Premium_LRS') 'Reruns must preserve each disk resource SKU even when VM metadata omits it.'
    & $common { $script:failDiskLookup = $true }
    Assert-Throws { Get-SingleVmDiskStorageTypes $vm } 'fixture disk read denied'
    & $common { $script:failDiskLookup = $false; $script:emptyDiskSku = $true }
    Assert-Throws { Get-SingleVmDiskStorageTypes $vm } 'returned no storage account type'

    $parametersPath = Join-Path $scratch 'parameters.json'
    Set-Content -LiteralPath $parametersPath -Value '{"parameters":{}}'
    $deploymentArguments = @{
        SubscriptionId = '11111111-1111-1111-1111-111111111111'
        Name = 'fixture'; Location = 'centralus'
        TemplateFile = 'fixture.bicep'; ParametersFile = $parametersPath
        Tags = @{ fixture = 'true' }
    }
    foreach ($case in @(
        @{ Operation = 'bicep build'; Context = 'Compiling' }
        @{ Operation = 'rest put'; Context = 'Submitting' }
        @{ Operation = 'deployment sub wait'; Context = 'Waiting' }
        @{ Operation = 'deployment sub show'; Context = 'Reading' }
    )) {
        # az rest's operation is selected by --method rather than its second argument.
        $mode = if ($case.Operation -eq 'rest put') { 'rest --method' } else { $case.Operation }
        Set-Content -LiteralPath (Join-Path $scratch 'mode.txt') -Value $mode
        Assert-Throws { New-LabSubscriptionDeployment @deploymentArguments } @($case.Context, 'exit 7', 'POLICY_DENIED details')
        Assert-True (-not @(Get-ChildItem -LiteralPath $scratch -Filter 'arm-request-*.json').Count) 'Failed deployment must remove its request file.'
        Assert-True $PSNativeCommandUseErrorActionPreference 'Deployment wrapper must not change caller preferences.'
    }
    Set-Content -LiteralPath (Join-Path $scratch 'mode.txt') -Value 'success'
    $result = New-LabSubscriptionDeployment @deploymentArguments
    Assert-True ($result.properties.provisioningState -eq 'Succeeded') 'Successful deployment must retain its JSON result.'
    Assert-True (-not @(Get-ChildItem -LiteralPath $scratch -Filter 'arm-request-*.json').Count) 'Successful deployment must remove its request file.'
}
finally {
    Remove-Item -LiteralPath $scratch -Recurse -Force
}

Write-Host 'SqlPackage cache/native readiness and source CLI native failure checks passed.'
