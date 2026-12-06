Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Resolve-LabMsBuild {
    if (-not $IsWindows) {
        throw 'Local legacy website builds require Windows. Supply WebsitePackagePath with a Windows-built LegacyWeb.zip, or disable DeployWebsite.'
    }
    $msbuild = Get-Command msbuild.exe -ErrorAction SilentlyContinue
    if ($msbuild) { return $msbuild.Source }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $installation = & $vswhere -latest -products * -requires Microsoft.Component.MSBuild -property installationPath
        if ($installation) {
            $candidate = Join-Path $installation 'MSBuild\Current\Bin\MSBuild.exe'
            if (Test-Path $candidate) { return $candidate }
        }
    }
    throw 'Visual Studio web build tools and the .NET Framework 4.8 targeting pack are required.'
}

function Assert-LabWebsiteBuildTools {
    $msbuild = Resolve-LabMsBuild
    $buildDirectory = [IO.DirectoryInfo]::new((Split-Path -Parent $msbuild))
    while ($buildDirectory -and $buildDirectory.Name -ne 'MSBuild') {
        $buildDirectory = $buildDirectory.Parent
    }
    if (-not $buildDirectory -or -not (Test-Path (Join-Path $buildDirectory.FullName 'Microsoft\VisualStudio\v*\WebApplications\Microsoft.WebApplication.targets'))) {
        throw 'Visual Studio web build tools are required for local website builds.'
    }
    $framework = Join-Path ${env:ProgramFiles(x86)} 'Reference Assemblies\Microsoft\Framework\.NETFramework\v4.8'
    if (-not (Test-Path -LiteralPath $framework)) {
        throw 'The .NET Framework 4.8 targeting pack is required for local website builds.'
    }
    return $msbuild
}

function Assert-LabWebsitePackage {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Website package not found: $Path" }
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
    try {
        $files = [Collections.Generic.Dictionary[string, long]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($entry in $archive.Entries) {
            $name = $entry.FullName.Replace('\', '/')
            if ($name.StartsWith('/') -or
                @($name.TrimEnd('/').Split('/') | Where-Object {
                    $_ -in '', '.', '..' -or $_ -match '[<>:"|?*\x00-\x1f]|[. ]$|^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)'
                }).Count -or
                (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000) {
                throw "Website ZIP contains an unsafe entry: $name"
            }
            if ($files.ContainsKey($name)) { throw "Website ZIP contains a duplicate entry: $name" }
            $files.Add($name, $entry.Length)
        }
        foreach ($required in 'web.config', 'bin/LegacyWeb.dll', 'bin/Microsoft.Web.Infrastructure.dll') {
            if (-not $files.ContainsKey($required) -or $files[$required] -eq 0) {
                throw "Website ZIP must contain nonempty $required at its application root."
            }
        }
    } finally { $archive.Dispose() }
}

function Resolve-LabWebsitePackagePath {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$WebsitePackagePath
    )
    if ($WebsitePackagePath) { return $WebsitePackagePath }
    $defaultPackage = Join-Path $ProjectRoot 'artifacts\LegacyWeb.zip'
    if (Test-Path -LiteralPath $defaultPackage) { return $defaultPackage }
    return $null
}

function Build-LabWebsitePackage {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$OutputPath = (Join-Path $ProjectRoot 'artifacts\LegacyWeb.zip')
    )
    $msbuildPath = Assert-LabWebsiteBuildTools
    $OutputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    New-Item -Path (Split-Path -Parent $OutputPath) -ItemType Directory -Force | Out-Null
    Push-Location $ProjectRoot
    try {
        & $msbuildPath 'src\LegacyLab.sln' /t:Restore /p:RestorePackagesConfig=true /nologo | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'NuGet restore failed.' }
        & $msbuildPath 'src\LegacyWeb\LegacyWeb.csproj' /t:Build /p:Configuration=Release `
            /p:DeployOnBuild=true /p:WebPublishMethod=Package `
            /p:AutoParameterizationWebConfigConnectionStrings=false /nologo | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'LegacyWeb build/publish failed.' }
    } finally { Pop-Location }
    $packageRoot = Join-Path $ProjectRoot 'src\LegacyWeb\obj\Release\Package\PackageTmp'
    foreach ($required in 'bin\LegacyWeb.dll', 'bin\Microsoft.Web.Infrastructure.dll', 'web.config') {
        if (-not (Test-Path (Join-Path $packageRoot $required))) { throw "The IIS package is missing $required." }
    }
    Compress-Archive -Path (Join-Path $packageRoot '*') -DestinationPath $OutputPath -Force
    Assert-LabWebsitePackage -Path $OutputPath
    return (Resolve-Path -LiteralPath $OutputPath).Path
}

function Build-LabArtifacts {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$ScratchRoot,
        [Parameter(Mandatory)][string]$BacpacPath,
        [ValidateSet('eshop')][string]$BacpacDatabaseName = 'eshop',
        [bool]$DeployWebsite = $true,
        [string]$WebsitePackagePath
    )
    $artifactRoot = Join-Path $ProjectRoot 'artifacts'
    New-Item -Path $artifactRoot -ItemType Directory -Force | Out-Null
    $webArchive = $null
    if ($DeployWebsite) {
        $WebsitePackagePath = Resolve-LabWebsitePackagePath -ProjectRoot $ProjectRoot -WebsitePackagePath $WebsitePackagePath
        if ($WebsitePackagePath) {
            Assert-LabWebsitePackage -Path $WebsitePackagePath
            $webArchive = (Resolve-Path -LiteralPath $WebsitePackagePath).Path
        } else {
            $webArchive = Build-LabWebsitePackage -ProjectRoot $ProjectRoot
        }
    }
    $labContentRoot = Join-Path $ScratchRoot 'lab-content'
    $stagedArtifactsRoot = Join-Path $labContentRoot 'artifacts'
    New-Item -Path $stagedArtifactsRoot -ItemType Directory -Force | Out-Null
    Copy-Item -Path (Join-Path $ProjectRoot 'configuration') -Destination $labContentRoot -Recurse -Force
    if ($DeployWebsite) {
        Copy-Item -LiteralPath $webArchive -Destination (Join-Path $stagedArtifactsRoot 'LegacyWeb.zip') -Force
    }
    Copy-Item -LiteralPath $BacpacPath -Destination (Join-Path $stagedArtifactsRoot 'additional-database.bacpac')
    @{ DatabaseName = $BacpacDatabaseName } | ConvertTo-Json |
        Set-Content -LiteralPath (Join-Path $stagedArtifactsRoot 'bacpac-import.json') -Encoding UTF8
    $labArchive = Join-Path $artifactRoot 'lab.zip'
    Compress-Archive -Path (Join-Path $labContentRoot '*') -DestinationPath $labArchive -Force
    [pscustomobject]@{ ArtifactRoot = $artifactRoot; WebArchive = $webArchive; LabArchive = $labArchive }
}

Export-ModuleMember -Function Resolve-LabMsBuild, Assert-LabWebsiteBuildTools, Assert-LabWebsitePackage,
    Resolve-LabWebsitePackagePath, Build-LabWebsitePackage, Build-LabArtifacts
