Set-StrictMode -Version Latest

$script:Lab04SqlPackageVersion = '170.5.96'
$script:Lab04SqlPackageFeed = 'https://api.nuget.org/v3/index.json'

function Get-Lab04SecurityControlTag {
    param([string]$SubscriptionId, [string]$ResourceGroupName)

    $group = az group show --subscription $SubscriptionId --name $ResourceGroupName --output json | ConvertFrom-Json
    $tags = $group.PSObject.Properties['tags']
    $tag = if ($tags -and $tags.Value) { $tags.Value.PSObject.Properties['SecurityControl'] } else { $null }
    return [pscustomobject]@{
        Exists = $null -ne $tag
        Name = $(if ($tag) { $tag.Name } else { 'SecurityControl' })
        Value = $(if ($tag) { $tag.Value } else { $null })
    }
}

function Test-Lab04PublicIPv4Address {
    param([Parameter(Mandatory)][string]$IpAddress)

    $parsedAddress = $null
    return (
        [Net.IPAddress]::TryParse($IpAddress, [ref]$parsedAddress) -and
        $parsedAddress.AddressFamily -eq [Net.Sockets.AddressFamily]::InterNetwork -and
        $parsedAddress.ToString() -eq $IpAddress
    )
}

function New-Lab04DatabaseImportRuleName {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$EnvironmentName,
        [Parameter(Mandatory)][ValidateSet('azureSql')][string]$DatabaseMode
    )

    $value = "$SubscriptionId|$EnvironmentName|$DatabaseMode".ToLowerInvariant()
    $bytes = [Text.Encoding]::UTF8.GetBytes($value)
    $sha256 = [Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha256.ComputeHash($bytes)
    }
    finally {
        $sha256.Dispose()
    }
    $hash = [BitConverter]::ToString($hashBytes).Replace('-', '').ToLowerInvariant()
    return "AllowBacpacImport-$($hash.Substring(0, 24))"
}

function Get-Lab04SqlPackageVersion {
    return $script:Lab04SqlPackageVersion
}

function Get-Lab04SqlPackageFeed {
    return $script:Lab04SqlPackageFeed
}

function Get-Lab04SqlPackageExecutableName {
    if ([IO.Path]::DirectorySeparatorChar -eq '\') {
        return 'sqlpackage.exe'
    }

    return 'sqlpackage'
}

function Get-Lab04SqlPackageCachePath {
    param([Parameter(Mandatory)][string]$ProjectRoot)

    if ($IsWindows) {
        $localData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
        if ([string]::IsNullOrWhiteSpace($localData)) {
            throw 'LocalApplicationData is unavailable. SqlPackage requires a short, user-writable Windows cache path.'
        }
        $architecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant()
        return Join-Path $localData "ModernizeBootcamp\SqlPackage\$script:Lab04SqlPackageVersion\$architecture"
    }

    $azureRoot = Join-Path $ProjectRoot '.azure'
    $toolsRoot = Join-Path $azureRoot 'tools'
    $sqlPackageRoot = Join-Path $toolsRoot 'sqlpackage'
    return Join-Path $sqlPackageRoot $script:Lab04SqlPackageVersion
}

function Assert-Lab04SqlPackageNativeDependencies {
    param([Parameter(Mandatory)][string]$ExecutablePath)

    if (-not $IsWindows) { return }
    $architecture = [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture.ToString().ToLowerInvariant()
    $libraries = @(Get-ChildItem -LiteralPath (Split-Path -Parent $ExecutablePath) -Recurse -Force -File `
        -Filter 'Microsoft.Data.SqlClient.SNI.dll' |
        Where-Object { $_.FullName -like "*\runtimes\win-$architecture\native\*" })
    if (-not $libraries.Count) {
        throw "SqlPackage cache at '$ExecutablePath' is missing the win-$architecture SqlClient SNI native library. Remove only this version/architecture cache and rerun."
    }
    foreach ($library in $libraries) {
        if ($library.FullName.Length -ge 240) {
            throw "SqlPackage native library path is too long ($($library.FullName.Length) characters): '$($library.FullName)'. Use a shorter Windows LocalApplicationData path; the full nested native path must be under 240 characters."
        }
    }

    # Keep native DLLs out of the deployment host so the tool cache remains replaceable.
    $probe = @'
$ErrorActionPreference = 'Stop'
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class SqlPackageNativeProbe {
    [DllImport("kernel32", CharSet = CharSet.Unicode, SetLastError = true)]
    public static extern IntPtr LoadLibraryEx(string path, IntPtr file, uint flags);
    [DllImport("kernel32")]
    public static extern bool FreeLibrary(IntPtr module);
}
"@
foreach ($path in @(__NATIVE_PATHS__)) {
    $handle = [SqlPackageNativeProbe]::LoadLibraryEx($path, [IntPtr]::Zero, 0x1100)
    if ($handle -eq [IntPtr]::Zero) {
        $code = [Runtime.InteropServices.Marshal]::GetLastWin32Error()
        throw "SqlClient SNI native loading failed for '$path': Win32 error $code ($([ComponentModel.Win32Exception]::new($code).Message))."
    }
    $null = [SqlPackageNativeProbe]::FreeLibrary($handle)
}
'@
    $paths = ($libraries | ForEach-Object { "'$($_.FullName.Replace("'", "''"))'" }) -join ','
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($probe.Replace('__NATIVE_PATHS__', $paths)))
    $PSNativeCommandUseErrorActionPreference = $false
    $output = & (Join-Path $PSHOME 'pwsh.exe') -NoLogo -NoProfile -NonInteractive -EncodedCommand $encoded 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "SqlPackage native readiness check failed (exit $LASTEXITCODE): $($output -join [Environment]::NewLine)"
    }
}

function Assert-Lab04SqlPackageVersion {
    param([Parameter(Mandatory)][string]$ExecutablePath)

    if (-not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {
        throw "SqlPackage executable was not found at '$ExecutablePath'."
    }

    $PSNativeCommandUseErrorActionPreference = $false
    $versionOutput = & $ExecutablePath /Version 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "SqlPackage at '$ExecutablePath' failed its version check with exit code ${LASTEXITCODE}: $($versionOutput -join [Environment]::NewLine)"
    }
    $reportedVersion = ($versionOutput -join [Environment]::NewLine).Trim()
    if ($reportedVersion -notmatch "^$([regex]::Escape($script:Lab04SqlPackageVersion))(?:\.0)?$") {
        throw "SqlPackage at '$ExecutablePath' reported version '$reportedVersion'; expected '$script:Lab04SqlPackageVersion'."
    }
    Assert-Lab04SqlPackageNativeDependencies -ExecutablePath $ExecutablePath
}

function Resolve-Lab04SqlPackage {
    param([Parameter(Mandatory)][string]$ProjectRoot)

    $cachePath = Get-Lab04SqlPackageCachePath -ProjectRoot $ProjectRoot
    $executableName = Get-Lab04SqlPackageExecutableName
    $executablePath = Join-Path $cachePath $executableName
    if (Test-Path -LiteralPath $executablePath -PathType Leaf) {
        Assert-Lab04SqlPackageVersion -ExecutablePath $executablePath
        return $executablePath
    }
    if (Test-Path -LiteralPath $cachePath) {
        throw "The SqlPackage cache at '$cachePath' is incomplete. Remove that version directory and rerun the deployment."
    }
    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
        throw "Required command 'dotnet' was not found on PATH. Install the .NET SDK and rerun the deployment."
    }

    $toolsRoot = Split-Path -Parent $cachePath
    $null = New-Item -ItemType Directory -Path $toolsRoot -Force
    $temporaryPath = Join-Path `
        $toolsRoot `
        ".i$([guid]::NewGuid().ToString('N').Substring(0, 8))"

    try {
        $PSNativeCommandUseErrorActionPreference = $false
        & dotnet tool install Microsoft.SqlPackage `
            --tool-path $temporaryPath `
            --version $script:Lab04SqlPackageVersion `
            --add-source $script:Lab04SqlPackageFeed `
            --ignore-failed-sources `
            --allow-roll-forward | Write-Host
        if ($LASTEXITCODE -ne 0) {
            throw "Installing Microsoft.SqlPackage $script:Lab04SqlPackageVersion failed with exit code $LASTEXITCODE."
        }

        $temporaryExecutablePath = Join-Path $temporaryPath $executableName
        Assert-Lab04SqlPackageVersion `
            -ExecutablePath $temporaryExecutablePath

        if (Test-Path -LiteralPath $cachePath) {
            if (-not (Test-Path -LiteralPath $executablePath -PathType Leaf)) {
                throw "Another SqlPackage installation created an incomplete cache at '$cachePath'."
            }
            Assert-Lab04SqlPackageVersion -ExecutablePath $executablePath
            return $executablePath
        }

        try {
            Move-Item -LiteralPath $temporaryPath -Destination $cachePath
        }
        catch {
            if (-not (Test-Path -LiteralPath $executablePath -PathType Leaf)) {
                throw
            }
            Assert-Lab04SqlPackageVersion -ExecutablePath $executablePath
            return $executablePath
        }
        Assert-Lab04SqlPackageVersion -ExecutablePath $executablePath
        return $executablePath
    }
    finally {
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath -Recurse -Force
        }
    }
}
