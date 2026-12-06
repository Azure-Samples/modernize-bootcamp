[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z][A-Za-z0-9_]{0,127}$')][string]$DatabaseName
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($DatabaseName -in 'master', 'model', 'msdb', 'tempdb', 'LegacyLab') {
    throw "BACPAC import cannot target protected database '$DatabaseName'."
}
if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "BACPAC file was not found: $Path"
}
$packageHash = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
Add-Type -AssemblyName System.IO.Compression.FileSystem
$package = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).Path)
try {
    $originEntry = $package.GetEntry('Origin.xml')
    if (-not $originEntry -or -not $package.GetEntry('model.xml')) {
        throw 'The source must be a BACPAC containing model.xml and Origin.xml.'
    }
    $reader = [IO.StreamReader]::new($originEntry.Open())
    try { [xml]$origin = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if ($origin.DacOrigin.PackageProperties.ContainsExportedData -ne 'true') {
        throw 'The source package does not contain exported database data.'
    }
    $expectedTables = $origin.SelectSingleNode("//*[local-name()='ObjectCounts']/*[local-name()='Table']")
    $expectedRows = $origin.SelectSingleNode("//*[local-name()='TableRowCountTotalTag']")
} finally { $package.Dispose() }
$connection = [Data.SqlClient.SqlConnection]::new(
    'Server=localhost;Database=master;Integrated Security=True;Encrypt=True;TrustServerCertificate=True;Connect Timeout=30'
)

function Invoke-ImportScalar {
    param([string]$Query, [hashtable]$Parameters = @{})
    $command = $connection.CreateCommand()
    try {
        $command.CommandText = $Query
        $command.CommandTimeout = 120
        foreach ($name in $Parameters.Keys) {
            $null = $command.Parameters.AddWithValue($name, $Parameters[$name])
        }
        return $command.ExecuteScalar()
    } finally { $command.Dispose() }
}

try {
    $connection.Open()
    $existingId = Invoke-ImportScalar 'SELECT DB_ID(@name)' @{ '@name' = $DatabaseName }
    if ($existingId -isnot [DBNull]) {
        $connection.ChangeDatabase($DatabaseName)
        $previousHash = Invoke-ImportScalar "SELECT CONVERT(nvarchar(64), value) FROM sys.extended_properties WHERE class = 0 AND name = N'OnPremLab.BacpacSha256'"
        if ($previousHash -ne $packageHash) {
            throw "Database '$DatabaseName' already exists without a successful import of this BACPAC. It will not be overwritten. Inspect any partial import and resolve it manually."
        }
        Write-Output "BACPAC import already completed for $DatabaseName with SHA256 $packageHash; preserving existing data."
        return
    }

    $tools = Join-Path $env:ProgramData 'OnPremLab\tools\SqlPackage'
    $sqlPackage = Join-Path $tools 'SqlPackage.exe'
    if (-not (Test-Path -LiteralPath $sqlPackage -PathType Leaf)) {
        $archive = Join-Path ([IO.Path]::GetTempPath()) "opmlab-sqlpackage-$([guid]::NewGuid().ToString('N')).zip"
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Invoke-WebRequest -Uri 'https://aka.ms/sqlpackage-windows' -OutFile $archive -UseBasicParsing -TimeoutSec 600
            New-Item -Path $tools -ItemType Directory -Force | Out-Null
            Expand-Archive -LiteralPath $archive -DestinationPath $tools -Force
        } finally {
            if (Test-Path -LiteralPath $archive) { Remove-Item -LiteralPath $archive -Force }
        }
    }
    $signature = Get-AuthenticodeSignature -LiteralPath $sqlPackage
    if ($signature.Status -ne 'Valid' -or
        $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
        throw 'SqlPackage must have a valid Microsoft Authenticode signature.'
    }

    & $sqlPackage /Action:Import "/SourceFile:$Path" `
        "/TargetConnectionString:Server=localhost;Initial Catalog=$DatabaseName;Integrated Security=True;Encrypt=True;TrustServerCertificate=True" `
        /p:CommandTimeout=120
    if ($LASTEXITCODE -ne 0) {
        throw "SqlPackage import into '$DatabaseName' failed (exit $LASTEXITCODE). A partial database may remain; no database was dropped and compatibility checks were not bypassed."
    }

    $connection.ChangeDatabase($DatabaseName)
    $tableCount = Invoke-ImportScalar 'SELECT COUNT(*) FROM sys.tables WHERE is_ms_shipped = 0'
    $rowCount = Invoke-ImportScalar 'SELECT COALESCE(SUM(p.rows), 0) FROM sys.tables t JOIN sys.partitions p ON p.object_id = t.object_id AND p.index_id IN (0, 1) WHERE t.is_ms_shipped = 0'
    if (($null -ne $expectedTables -and $tableCount -ne [long]$expectedTables.InnerText) -or
        ($null -ne $expectedRows -and $rowCount -ne [long]$expectedRows.InnerText)) {
        throw "Imported table/row counts do not match the BACPAC export metadata. Actual tables=$tableCount, rows=$rowCount. No success marker was recorded; inspect '$DatabaseName' manually."
    }
    # Record completion only after SqlPackage succeeds and the imported database is queryable.
    $null = Invoke-ImportScalar "EXEC sys.sp_addextendedproperty @name=N'OnPremLab.BacpacSha256', @value=@hash" @{ '@hash' = $packageHash }
    Write-Output "BACPAC_IMPORT_SUCCEEDED Database=$DatabaseName Tables=$tableCount Rows=$rowCount SHA256=$packageHash"
} finally {
    $connection.Dispose()
}
