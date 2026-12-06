Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-SingleVmSql {
    param([Parameter(Mandatory)][string]$Query, [hashtable]$Parameters = @{})
    $connection = [Data.SqlClient.SqlConnection]::new(
        'Server=localhost;Database=master;Integrated Security=True;Encrypt=True;TrustServerCertificate=True;Connect Timeout=10')
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        try {
            $command.CommandText = $Query
            $command.CommandTimeout = 120
            foreach ($key in $Parameters.Keys) { $null = $command.Parameters.AddWithValue($key, $Parameters[$key]) }
            $command.ExecuteNonQuery()
        } finally { $command.Dispose() }
    } finally { $connection.Dispose() }
}

function Install-SingleVmDotNet {
    $runtime = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v4\Full'
    if ($runtime.Release -ge 528040) { return $false }
    $installer = Join-Path $env:TEMP "singlevm-dotnet-$([guid]::NewGuid().ToString('N')).exe"
    try {
        Invoke-WebRequest -Uri 'https://go.microsoft.com/fwlink/?linkid=2088631' -OutFile $installer -UseBasicParsing -TimeoutSec 600
        $signature = Get-AuthenticodeSignature -LiteralPath $installer
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
            throw 'The .NET Framework installer must have a valid Microsoft signature.'
        }
        $process = Start-Process -FilePath $installer -ArgumentList '/q', '/norestart' -Wait -PassThru
        if ($process.ExitCode -notin 0, 3010) { throw ".NET Framework installation failed: exit $($process.ExitCode)." }
        return $true
    } finally {
        if (Test-Path $installer) { Remove-Item -LiteralPath $installer -Force }
    }
}

function Set-SingleVmIngress {
    param([Parameter(Mandatory)][string[]]$AllowedSources, [switch]$EnableManagementRdp, [bool]$DeployWebsite = $true)
    foreach ($source in $AllowedSources) {
        if ($source -notmatch '^(?:\d{1,3}\.){3}\d{1,3}/32$') { throw 'SingleVm ingress requires IPv4 /32 sources.' }
        $address = [Net.IPAddress]::Parse($source.Split('/')[0])
        if ($address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) { throw 'An IPv4 source is required.' }
    }
    Set-NetFirewallProfile -Profile Domain, Public, Private -Enabled True -DefaultInboundAction Block
    # Marketplace images and IIS/RDP feature installs can add broad allow rules.
    Get-NetFirewallRule -PolicyStore PersistentStore -Direction Inbound -Enabled True -Action Allow |
        Disable-NetFirewallRule
    Get-NetFirewallRule -Name 'SingleVm-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    $ports = @(1433)
    if ($DeployWebsite) { $ports += 80 }
    if ($EnableManagementRdp) { $ports += 3389 }
    foreach ($port in $ports) {
        New-NetFirewallRule -Name "SingleVm-$port" -DisplayName "SingleVm TCP $port" `
            -Direction Inbound -Action Allow -Protocol TCP -LocalPort $port -RemoteAddress $AllowedSources | Out-Null
    }
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value ([int](-not $EnableManagementRdp))
    Set-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -Name UserAuthentication -Value 1
    if ($EnableManagementRdp) { Start-Service TermService }
}

function Set-SingleVmWebsiteState {
    param([Parameter(Mandatory)][bool]$Enabled)
    if (-not (Get-Module -ListAvailable WebAdministration)) {
        if ($Enabled) { throw 'IIS is not installed; cannot enable the legacy website.' }
        return
    }
    Import-Module WebAdministration
    if ($Enabled) { Start-Service W3SVC }
    if (Test-Path 'IIS:\AppPools\LegacyWeb') {
        Set-ItemProperty 'IIS:\AppPools\LegacyWeb' -Name autoStart -Value $Enabled
        $poolState = (Get-WebAppPoolState -Name LegacyWeb).Value
        if ($Enabled -and $poolState -ne 'Started') { Start-WebAppPool LegacyWeb }
        if (-not $Enabled -and $poolState -ne 'Stopped') { Stop-WebAppPool LegacyWeb }
    }
    if (Test-Path 'IIS:\Sites\LegacyWeb') {
        Set-ItemProperty 'IIS:\Sites\LegacyWeb' -Name serverAutoStart -Value $Enabled
        $siteState = (Get-Website -Name LegacyWeb).State
        if ($Enabled -and $siteState -ne 'Started') { Start-Website LegacyWeb }
        if (-not $Enabled -and $siteState -ne 'Stopped') { Stop-Website LegacyWeb }
    }
}

function Install-SingleVmWebsite {
    param([Parameter(Mandatory)][string]$ContentRoot)
    Import-Module "$PSScriptRoot\LabConfiguration.psm1" -Force
    Install-LabIisApplication -PackagePath (Join-Path $ContentRoot 'artifacts\LegacyWeb.zip') `
        -UseVirtualAccount -PreserveUploads
    $configPath = 'C:\inetpub\LegacyWeb\web.config'
    [xml]$config = Get-Content $configPath -Raw
    $connection = $config.configuration.connectionStrings.add | Where-Object name -eq 'StoreDbContext'
    if (-not $connection) { throw 'The app package has no StoreDbContext connection string.' }
    $connection.connectionString = 'Server=localhost;Database=eshop;Integrated Security=True;Encrypt=True;TrustServerCertificate=True;MultipleActiveResultSets=True'
    $config.Save($configPath)
    $null = Invoke-SingleVmSql @'
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'IIS APPPOOL\LegacyWeb')
    CREATE LOGIN [IIS APPPOOL\LegacyWeb] FROM WINDOWS;
USE eshop;
IF USER_ID(N'IIS APPPOOL\LegacyWeb') IS NULL
    CREATE USER [IIS APPPOOL\LegacyWeb] FOR LOGIN [IIS APPPOOL\LegacyWeb];
ALTER ROLE db_datareader ADD MEMBER [IIS APPPOOL\LegacyWeb];
ALTER ROLE db_datawriter ADD MEMBER [IIS APPPOOL\LegacyWeb];
'@
    Set-SingleVmWebsiteState -Enabled $true
    Restart-WebAppPool LegacyWeb
}

function Install-SingleVmSqlWorkload {
    param(
        [Parameter(Mandatory)][string]$ContentRoot,
        [Parameter(Mandatory)][string]$SqlAdminLogin,
        [Parameter(Mandatory)][securestring]$SqlAdminPassword
    )
    if ($SqlAdminLogin -notmatch '^[A-Za-z][A-Za-z0-9_]{2,63}$' -or $SqlAdminLogin -in 'sa', 'labadmin') {
        throw 'Use a separate SQL administrator login, not sa or labadmin.'
    }
    $bacpac = Join-Path $ContentRoot 'artifacts\additional-database.bacpac'
    if (-not (Test-Path $bacpac -PathType Leaf)) { throw 'The mandatory eshop BACPAC is missing; no sample database will be seeded.' }
    $instancePath = 'HKLM:\SOFTWARE\Microsoft\Microsoft SQL Server\MSSQL13.MSSQLSERVER\MSSQLServer'
    if (-not (Test-Path $instancePath)) { throw 'The SQL Server 2016 default instance was not found.' }
    $disk = @(Get-Disk | Where-Object { -not $_.IsBoot -and -not $_.IsSystem -and $_.Location -match '(?i)\bLUN\s+0$' })
    if ($disk.Count -ne 1) { throw 'Expected exactly one non-system managed SQL disk at LUN 0.' }
    $volume = @(if ($disk[0].PartitionStyle -ne 'RAW') {
        Get-Partition -DiskNumber $disk[0].Number -ErrorAction Stop |
            Where-Object DriveLetter | Get-Volume -ErrorAction Stop | Where-Object FileSystemLabel -eq 'SQLData'
    })
    if (-not $volume.Count) {
        if ($disk[0].PartitionStyle -ne 'RAW') { throw 'SQL disk contains unrecognized data; refusing to format it.' }
        $initialized = $disk[0] | Initialize-Disk -PartitionStyle GPT -PassThru
        $volume = @($initialized | New-Partition -AssignDriveLetter -UseMaximumSize |
            Format-Volume -FileSystem NTFS -NewFileSystemLabel SQLData -Confirm:$false)
    }
    if ($volume.Count -ne 1 -or $volume[0].FileSystem -ne 'NTFS' -or -not $volume[0].DriveLetter) {
        throw 'The managed SQLData volume must be a unique mounted NTFS volume.'
    }
    $dataPath = "$($volume[0].DriveLetter):\SQLData"
    $logPath = "$($volume[0].DriveLetter):\SQLLog"
    New-Item $dataPath, $logPath -ItemType Directory -Force | Out-Null
    foreach ($path in $dataPath, $logPath) {
        & icacls.exe $path /grant 'NT SERVICE\MSSQLSERVER:(OI)(CI)F' | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Granting SQL storage access failed for $path." }
    }
    Set-ItemProperty $instancePath -Name DefaultData -Value $dataPath
    Set-ItemProperty $instancePath -Name DefaultLog -Value $logPath
    Set-ItemProperty $instancePath -Name LoginMode -Value 2
    $networkPath = Join-Path $instancePath 'SuperSocketNetLib'
    Set-ItemProperty "$networkPath\Tcp" -Name Enabled -Value 1
    Set-ItemProperty "$networkPath\Tcp\IPAll" -Name TcpDynamicPorts -Value ''
    Set-ItemProperty "$networkPath\Tcp\IPAll" -Name TcpPort -Value '1433'
    Set-ItemProperty $networkPath -Name ForceEncryption -Value 1
    Restart-Service MSSQLSERVER -Force
    Import-Module "$PSScriptRoot\LabConfiguration.psm1" -Force
    Wait-LabCondition -Condition {
        try { $null = Invoke-SingleVmSql 'SELECT 1'; $true }
        catch { Write-Verbose "SQL is not ready: $($_.Exception.Message)"; $false }
    } -FailureMessage 'SQL Server did not accept administrator connections after restart.'
    $null = Invoke-SingleVmSql @'
EXEC sys.sp_configure 'show advanced options', 1;
RECONFIGURE;
EXEC sys.sp_configure 'max server memory (MB)', 8192;
RECONFIGURE;
'@
    & "$PSScriptRoot\Import-LabBacpac.ps1" -Path $bacpac -DatabaseName eshop | Out-Host
    $password = ([pscredential]::new('unused', $SqlAdminPassword)).GetNetworkCredential().Password
    try {
        $null = Invoke-SingleVmSql -Parameters @{ '@login'=$SqlAdminLogin; '@password'=$password } -Query @'
IF DB_ID(N'eshop') IS NULL THROW 51000, 'eshop import is missing.', 1;
USE eshop;
DECLARE @sql nvarchar(max);
IF SUSER_ID(@login) IS NULL
    SET @sql = N'CREATE LOGIN ' + QUOTENAME(@login) + N' WITH PASSWORD = ' + QUOTENAME(@password, '''') + N', CHECK_POLICY=ON, DEFAULT_DATABASE=[eshop];';
ELSE
    SET @sql = N'ALTER LOGIN ' + QUOTENAME(@login) + N' WITH PASSWORD = ' + QUOTENAME(@password, '''') + N';';
EXEC (@sql);
IF USER_ID(@login) IS NULL
BEGIN
    SET @sql = N'CREATE USER ' + QUOTENAME(@login) + N' FOR LOGIN ' + QUOTENAME(@login) + N';';
    EXEC (@sql);
END;
SET @sql = N'ALTER ROLE db_owner ADD MEMBER ' + QUOTENAME(@login) + N';';
EXEC (@sql);
'@
    } finally { $password = $null }
    Write-Output 'SQL maximum server memory: 8192 MB.'
}

function Install-SingleVmWorkload {
    param(
        [Parameter(Mandatory)][string]$ContentRoot,
        [Parameter(Mandatory)][string]$SqlAdminLogin,
        [Parameter(Mandatory)][securestring]$SqlAdminPassword,
        [bool]$DeployWebsite = $true
    )
    Install-SingleVmSqlWorkload -ContentRoot $ContentRoot -SqlAdminLogin $SqlAdminLogin -SqlAdminPassword $SqlAdminPassword
    if ($DeployWebsite) { Install-SingleVmWebsite -ContentRoot $ContentRoot }
}

function Test-SingleVmWorkload {
    param([string[]]$AllowedSources, [switch]$EnableManagementRdp, [string]$SqlAdminLogin,
        [securestring]$SqlAdminPassword, [bool]$DeployWebsite = $true)
    $null = Invoke-SingleVmSql -Parameters @{ '@login'=$SqlAdminLogin; '@website'=$DeployWebsite } -Query @'
IF CONVERT(int, SERVERPROPERTY('ProductMajorVersion')) <> 13 THROW 51000, 'SQL Server 2016 is required.', 1;
IF CONVERT(int, SERVERPROPERTY('IsIntegratedSecurityOnly')) <> 0 THROW 51000, 'Mixed mode is required.', 1;
IF IS_SRVROLEMEMBER('sysadmin', @login) <> 0 THROW 51000, 'Remote SQL login must not be sysadmin.', 1;
IF SUSER_ID(@login) IS NULL THROW 51000, 'Remote SQL login is missing.', 1;
IF @website=1 AND IS_SRVROLEMEMBER('sysadmin', N'IIS APPPOOL\LegacyWeb') <> 0 THROW 51000, 'Application must not be sysadmin.', 1;
USE eshop;
IF IS_ROLEMEMBER('db_owner', @login) <> 1 THROW 51000, 'Remote SQL login needs eshop administrative access.', 1;
IF NOT EXISTS (SELECT 1 FROM dbo.Product) THROW 51000, 'Imported products are missing.', 1;
IF NOT EXISTS (SELECT 1 FROM sys.extended_properties WHERE class=0 AND name=N'OnPremLab.BacpacSha256')
    THROW 51000, 'BACPAC completion marker is missing.', 1;
'@
    if (-not $SqlAdminPassword) { throw 'SQL login password is required for authentication validation.' }
    $connectionString = [Data.SqlClient.SqlConnectionStringBuilder]::new()
    $connectionString['Data Source'] = 'tcp:127.0.0.1,1433'
    $connectionString['Initial Catalog'] = 'eshop'
    $connectionString['User ID'] = $SqlAdminLogin
    $connectionString['Password'] = ([pscredential]::new('unused', $SqlAdminPassword)).GetNetworkCredential().Password
    $connectionString['Encrypt'] = $true
    $connectionString['TrustServerCertificate'] = $true
    $connectionString['Connect Timeout'] = 15
    $sqlConnection = [Data.SqlClient.SqlConnection]::new($connectionString.ConnectionString)
    try {
        $sqlConnection.Open()
        $command = $sqlConnection.CreateCommand()
        try {
            $command.CommandText = "SELECT CASE WHEN DB_NAME()='eshop' AND IS_SRVROLEMEMBER('sysadmin')=0 AND IS_MEMBER('db_owner')=1 THEN 1 ELSE 0 END"
            if ([int]$command.ExecuteScalar() -ne 1) { throw 'Remote SQL credentials have unexpected database/server privileges.' }
        } finally { $command.Dispose() }
    } finally { $sqlConnection.Dispose(); $connectionString.Clear() }
    if ($DeployWebsite) {
        Import-Module "$PSScriptRoot\LabConfiguration.psm1" -Force
        Wait-LabCondition -Condition {
            try {
                $response = Invoke-WebRequest -Uri 'http://localhost/Home/Products' -UseBasicParsing -TimeoutSec 30
                $response.StatusCode -eq 200 -and $response.Content -match 'Add to cart'
            } catch { Write-Verbose "Waiting for IIS product rendering: $($_.Exception.Message)"; $false }
        } -FailureMessage 'Caldova database-backed product rendering failed.'
    } elseif (Get-Module -ListAvailable WebAdministration) {
        Import-Module WebAdministration
        if ((Test-Path 'IIS:\Sites\LegacyWeb') -and
            ((Get-Website -Name LegacyWeb).State -ne 'Stopped' -or
            (Get-ItemProperty 'IIS:\Sites\LegacyWeb' -Name serverAutoStart).serverAutoStart)) {
            throw 'Legacy website must be stopped with automatic startup disabled.'
        }
        if ((Test-Path 'IIS:\AppPools\LegacyWeb') -and
            ((Get-WebAppPoolState LegacyWeb).Value -ne 'Stopped' -or
            (Get-ItemProperty 'IIS:\AppPools\LegacyWeb' -Name autoStart).autoStart)) {
            throw 'Legacy application pool must be stopped with automatic startup disabled.'
        }
    }
    $rdp = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
    $nla = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
    if ($rdp.fDenyTSConnections -ne [int](-not $EnableManagementRdp) -or $nla.UserAuthentication -ne 1) {
        throw 'RDP/NLA configuration does not match the requested management mode.'
    }
    if ($EnableManagementRdp -and
        ((Get-Service TermService).Status -ne 'Running' -or
        -not @(Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction Stop).Count)) {
        throw 'RDP is enabled but not listening.'
    }
    $ports = @('1433')
    if ($DeployWebsite) { $ports += '80' }
    if ($EnableManagementRdp) { $ports += '3389' }
    $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Direction Inbound -Enabled True -Action Allow)
    if ($rules.Count -ne $ports.Count) { throw 'Unexpected effective inbound Windows Firewall allow rules exist.' }
    foreach ($port in $ports) {
        $rule = @($rules | Where-Object Name -eq "SingleVm-$port")
        if ($rule.Count -ne 1) { throw "Missing effective SingleVm TCP $port allow rule." }
        $addresses = @($rule[0] | Get-NetFirewallAddressFilter | ForEach-Object RemoteAddress |
            ForEach-Object { $_ -replace '/255\.255\.255\.255$', '/32' } |
            ForEach-Object { if ($_ -notmatch '/') { "$_/32" } else { $_ } })
        if (Compare-Object @($AllowedSources | Sort-Object -Unique) @($addresses | Sort-Object -Unique)) {
            throw "Unexpected source addresses for SingleVm TCP $port."
        }
        $filter = $rule[0] | Get-NetFirewallPortFilter
        if ($filter.Protocol -notin 'TCP', '6' -or @($filter.LocalPort).Count -ne 1 -or $filter.LocalPort -ne $port) {
            throw "Unexpected port/protocol for SingleVm TCP $port."
        }
    }
    if (@(Get-NetFirewallProfile | Where-Object { -not $_.Enabled -or $_.DefaultInboundAction -ne 'Block' }).Count) {
        throw 'All Windows Firewall profiles must be enabled and default-deny inbound.'
    }
    Write-Output "SingleVm SQL, BACPAC and Windows Firewall validation passed (website enabled: $DeployWebsite)."
}

Export-ModuleMember -Function Install-SingleVmDotNet, Install-SingleVmWorkload, Set-SingleVmIngress,
    Set-SingleVmWebsiteState, Test-SingleVmWorkload
