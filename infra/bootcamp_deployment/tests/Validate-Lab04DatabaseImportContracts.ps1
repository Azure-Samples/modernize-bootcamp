[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'assets\scripts\Lab04DatabaseImport.ps1')
. (Join-Path $root 'assets\scripts\Lab04Hyperscale.ps1')
. (Join-Path $root 'assets\scripts\Lab04SqlPublicAccess.ps1')

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Action, [string]$Expected)
    try { & $Action }
    catch {
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
        return
    }
    throw "Expected error containing '$Expected'."
}
$importPath = Join-Path $root 'assets\scripts\Import-Lab04Database.ps1'
$source = Get-Content -LiteralPath $importPath -Raw
Assert-True ($source -match '/p:DatabaseEdition=Hyperscale' -and
    $source -match '/p:DatabaseServiceObjective=HS_Gen5_2' -and
    $source -notmatch 'DatabaseMaximumSize|DatabaseEdition=Standard' -and
    $source -match 'if \(\$existing.Count -and \$ReplaceExistingDatabase\)') 'Importer must request Hyperscale and gate destructive recovery explicitly.'
$parameters = Get-Content (Join-Path $root 'infra\main.parameters.json') -Raw | ConvertFrom-Json
$main = Get-Content (Join-Path $root 'infra\main.bicep') -Raw
$primary = Get-Content (Join-Path $root 'infra\lab04\complete\primary.bicep') -Raw
$sql = Get-Content (Join-Path $root 'infra\lab04\complete\modules\sql-database.bicep') -Raw
Assert-True ($parameters.parameters.sqlPublicAccessEnabled.value -eq '${LAB04_SQL_PUBLIC_ACCESS_ENABLED=true}' -and
    $main -match "param sqlPublicAccessEnabled string = 'false'" -and
    $main -match "sqlPublicAccessEnabled:\s*sqlPublicAccessEnabled == 'true'" -and
    $primary -match 'publicAccessEnabled:\s*sqlPublicAccessEnabled' -and
    $sql -match "publicNetworkAccess:\s*publicAccessEnabled \? 'Enabled' : 'Disabled'") 'AZD must use the reviewed public SQL default while raw Bicep retains a private-only fallback and propagates explicit selections.'
Assert-True ($main -match 'sqlDeploymentIpAddress:\s*sqlDeploymentIpAddress' -and
    $primary -match 'deploymentIpAddress:\s*sqlDeploymentIpAddress' -and
    $sql -match "firewallRules@[^']+' = if \(publicAccessEnabled\)" -and
    $sql -match "name: 'AllowDeploymentMachine'" -and
    $sql -match 'startIpAddress:\s*deploymentIpAddress\s+endIpAddress:\s*deploymentIpAddress') 'The persistent firewall must use one stable resource and the same resolved address for both ends of the /32.'

$scratch = Join-Path ([IO.Path]::GetTempPath()) "hyperscale-test-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $scratch | Out-Null
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    foreach ($name in 'source', 'export', 'empty') {
        $zip = [IO.Compression.ZipFile]::Open((Join-Path $scratch "$name.bacpac"), 'Create')
        try {
            $entry = $zip.CreateEntry('model.xml')
            if ($name -ne 'empty') {
                $entry = $zip.CreateEntry('Data/dbo.Product/TableData-000-00000.BCP')
                $writer = [IO.StreamWriter]::new($entry.Open())
                try { $writer.Write('data') } finally { $writer.Dispose() }
            }
        }
        finally { $zip.Dispose() }
    }
    Assert-Lab04BacpacData -SourcePath (Join-Path $scratch 'source.bacpac') -ExportPath (Join-Path $scratch 'export.bacpac')
    Assert-Throws {
        Assert-Lab04BacpacData -SourcePath (Join-Path $scratch 'source.bacpac') -ExportPath (Join-Path $scratch 'empty.bacpac')
    } 'data verification failed'

    $fixture = @{
        Existing = $true; Marker = $true; ImportFails = $true; Replica = 0
        Calls = [Collections.Generic.List[string]]::new()
        Hash = (Get-FileHash (Join-Path $scratch 'source.bacpac')).Hash
        ExportSource = Join-Path $scratch 'export.bacpac'
        PublicState = 'Disabled'; EnableBlocked = $false
        PrivateExpected = $false; IpLookups = 0
        GroupTags = @{ Owner = 'preserved' }; FirewallRules = @()
        FailTagRestore = $false; ChangeTagDuringImport = $false
        FailTagApplyAfterWrite = $false
        BlockEvenWithTag = $false
        VnetRules = @(); SqlLoginFails = $false; SqlEmptyResult = $false
        SqlFirewallFailures = 0; Sleeps = 0
        SqlReportedIp = ''
    }
    $fixture.Values = @{
        AZURE_ENV_NAME = 'test'; LAB04_DATABASE_MODE = 'azureSql'
        LAB04_DATABASE_RESOURCE_GROUP = 'db-group'; LAB04_DATABASE_SERVER_NAME = 'server'
        LAB04_DATABASE_FQDN = 'server.database.windows.net'; LAB04_SECONDARY_RESOURCE_GROUP = 'app-group'
        LAB05_RETAIL_DATABASE_NAME = 'eshop'; LAB06_CONTAINER_APP_NAME = 'app'
        LAB06_RUNTIME_IDENTITY_CLIENT_ID = 'runtime'
        AZURE_SUBSCRIPTION_ID = '11111111-1111-1111-1111-111111111111'
    }
    function azd { $global:LASTEXITCODE = 0; return $fixture.Values | ConvertTo-Json }
    function az {
        $global:LASTEXITCODE = 0
        $command = $args -join ' '
        $fixture.Calls.Add($command)
        if ($fixture.PrivateExpected -and $command -like 'sql server *') {
            throw 'Private import must not inspect or change public SQL network access or firewall rules.'
        }
        if ($command -match '^sql db (show|update|delete).*--name eshop(?: |$)') {
            throw 'Deployment must not inspect or modify the migration-owned retail database.'
        }
        if ($command -like 'sql db delete*') { $fixture.Existing = $false; return }
        if ($command -like 'sql db update*' -or $command -like 'tag update*--resource-id /database*') { return }
        if ($command -like 'group show*') { return @{ tags = $fixture.GroupTags } | ConvertTo-Json }
        if ($command -like 'tag update*') {
            $operation = $args[([array]::IndexOf($args, '--operation') + 1)]
            $tag = $args[([array]::IndexOf($args, '--tags') + 1)] -split '=', 2
            $restoring = $operation -eq 'Delete' -or $tag[1] -ne 'Ignore'
            if ($restoring -and $fixture.PublicState -ne 'Disabled') { throw 'Tag restoration must follow public endpoint lockdown.' }
            if ($restoring -and $fixture.FailTagRestore) { throw 'Simulated tag restoration failure' }
            if ($operation -eq 'Delete') { $fixture.GroupTags.Remove($tag[0]) }
            else { $fixture.GroupTags[$tag[0]] = $tag[1] }
            if (-not $restoring -and $fixture.FailTagApplyAfterWrite) { throw 'Simulated tag apply response failure' }
            return
        }
        if ($command -like 'sql db list*' -and -not $fixture.Existing) { return '[]' }
        if ($command -like 'sql db list*' -or $command -like 'sql db show*') {
            $database = @{
                name = 'eshop_ai'; id = '/database'; sku = @{ tier = 'Hyperscale' }
                currentServiceObjectiveName = 'HS_Gen5_2'; status = 'Online'
                highAvailabilityReplicaCount = $fixture.Replica
                tags = @{ Lab04BacpacSha256 = $(if ($fixture.Marker) { $fixture.Hash } else { 'invalid' }) }
            }
            if ($command -like 'sql db list*') { return ConvertTo-Json -Depth 5 -InputObject @($database) }
            return $database | ConvertTo-Json -Depth 5
        }
        if ($command -like 'account show*') { return @{ id = '11111111-1111-1111-1111-111111111111' } | ConvertTo-Json }
        if ($command -like 'account get-access-token*') { return 'test-token' }
        if ($command -like 'sql server show*publicNetworkAccess*') { return $fixture.PublicState }
        if ($command -like 'sql server show*') {
            return @{ publicNetworkAccess = $fixture.PublicState; fullyQualifiedDomainName = 'server.database.windows.net' } | ConvertTo-Json
        }
        if ($command -like 'sql server vnet-rule list*') { return ConvertTo-Json -InputObject @($fixture.VnetRules) }
        if ($command -like 'resource list*') {
            if ($args -contains '--tag' -and $args -contains '--resource-type') {
                throw "Azure CLI does not allow --tag with --resource-type."
            }
            return ConvertTo-Json -InputObject @(
                @{ name = 'server'; resourceGroup = 'db-group'; type = 'Microsoft.Sql/servers' }
                @{ name = 'unrelated'; resourceGroup = 'other-group'; type = 'Microsoft.Network/virtualNetworks' }
            )
        }
        if ($command -like 'sql server update*') {
            $approvedTag = $fixture.GroupTags.ContainsKey('SecurityControl') -and $fixture.GroupTags.SecurityControl -ceq 'Ignore'
            if ($command -like '*--enable-public-network true*' -and (-not $fixture.EnableBlocked -or ($approvedTag -and -not $fixture.BlockEvenWithTag))) {
                $fixture.PublicState = 'Enabled'
            }
            if ($command -like '*--enable-public-network false*') { $fixture.PublicState = 'Disabled' }
            return
        }
        if ($command -like 'sql server firewall-rule list*') {
            return ConvertTo-Json -InputObject @($fixture.FirewallRules)
        }
        if ($command -like 'sql server firewall-rule create*' -and $fixture.PublicState -ne 'Enabled') {
            throw 'DenyPublicEndpointEnabled'
        }
        if ($command -like 'sql server firewall-rule*') { return }
        throw "Unexpected mock Azure command: $command"
    }
    function Resolve-Lab04SqlPackage { return 'Invoke-MockSqlPackage' }
    function sqlcmd {
        $global:LASTEXITCODE = 0
        if ($args[0] -eq '-?') { return 'ActiveDirectoryAzCli' }
        $fixture.Calls.Add('sql-login')
        if ($fixture.SqlReportedIp) {
            $global:LASTEXITCODE = 1
            return "Client with IP address '$($fixture.SqlReportedIp)' is not allowed to access the server"
        }
        if ($fixture.SqlFirewallFailures -gt 0) {
            $fixture.SqlFirewallFailures--
            $global:LASTEXITCODE = 1
            return '40615: Client with IP address is not allowed to access the server'
        }
        if ($fixture.SqlLoginFails) {
            $global:LASTEXITCODE = 1
            return 'Login failed for user'
        }
        if ($fixture.SqlEmptyResult) { return '' }
        return 'LAB04_SQL_ACCESS_OK'
    }
    function Invoke-MockSqlPackage {
        $fixture.Calls.Add($args[0])
        if ($args[0] -eq '/Action:Import' -and $fixture.ChangeTagDuringImport) {
            $fixture.GroupTags.SecurityControl = 'EnforceByAdmin'
        }
        if ($fixture.ImportFails) {
            $global:LASTEXITCODE = 1
            throw 'Simulated import failure'
        }
        $global:LASTEXITCODE = 0
        if ($args[0] -eq '/Action:Export') {
            $target = @($args | Where-Object { $_ -like '/TargetFile:*' })[0].Substring('/TargetFile:'.Length)
            Copy-Item -LiteralPath $fixture.ExportSource -Destination $target
        }
    }
    function Invoke-RestMethod {
        $fixture.IpLookups++
        if ($fixture.PrivateExpected) { throw 'Private import must not discover the public IP address.' }
        return '203.0.113.10'
    }
    function Start-Sleep { param($Seconds) $fixture.Sleeps++ }
    function Set-Lab04ContainerAppDatabaseConfiguration { param($Values) $fixture.Calls.Add('app-config') }
    # Keep external helpers mocked while executing the actual importer body.
    $body = $source.Replace(". (Join-Path `$PSScriptRoot 'Lab04DatabaseImport.ps1')", '').Replace(
        ". (Join-Path `$PSScriptRoot 'Lab04Hyperscale.ps1')", '').Replace(
        ". (Join-Path `$PSScriptRoot 'Lab04SqlPublicAccess.ps1')", '')
    $body = $body.Replace('$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)',
        "`$projectRoot = '$($root.Replace("'", "''"))'")
    $runner = [scriptblock]::Create($body)
    $repositoryRoot = Split-Path -Parent (Split-Path -Parent $root)
    $fixture.Hash = (Get-FileHash (Join-Path $repositoryRoot 'data\eshop.bacpac')).Hash
    Push-Location ([IO.Path]::GetTempPath())
    try { & $runner -AzdEnvironment test }
    finally { Pop-Location }
    Assert-True ($fixture.Calls.Contains('app-config') -and
        -not $fixture.Calls.Contains('/Action:Import')) 'The relocated target importer must resolve the repository BACPAC independently of the current directory and preserve its matching database.'
    $fixture.Hash = (Get-FileHash (Join-Path $scratch 'source.bacpac')).Hash
    $fixture.Calls.Clear()
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like '*firewall-rule*' }).Count) 'Successful existing import must not change networking.'
    $fixture.Marker = $false
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'no matching successful import marker'
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like 'sql db delete*' }).Count) 'Default reruns must never delete an existing database.'
    $fixture.Existing = $false
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Simulated import failure'
    Assert-True (@($fixture.Calls | Where-Object { $_ -like 'sql server firewall-rule delete*' }).Count -eq 1 -and
        @($fixture.Calls | Where-Object { $_ -like '*--enable-public-network false*' }).Count -eq 1) 'Import failure must clean up temporary /32 access and restore disabled public networking.'
    $fixture.EnableBlocked = $true
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Azure Policy may enforce private-only access'
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like '*firewall-rule*' -or $_ -eq '/Action:Import' }).Count -and
        $fixture.PublicState -eq 'Disabled') 'Policy-reverted network updates must fail before firewall/import and preserve private-only access.'
    $fixture.EnableBlocked = $false
    $fixture.Existing = $true
    $fixture.Calls.Clear()
    Assert-Throws {
        & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') -ReplaceExistingDatabase
    } 'Simulated import failure'
    Assert-True (@($fixture.Calls | Where-Object { $_ -like 'sql db delete*' }).Count -eq 1) 'Explicit recovery must delete only the selected database before importing.'

    $fixture.ImportFails = $false
    $fixture.Calls.Clear()
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
    $tagIndex = $fixture.Calls.FindIndex([Predicate[string]]{ param($call) $call -like 'tag update*' })
    $exportIndex = $fixture.Calls.IndexOf('/Action:Export')
    Assert-True ($exportIndex -ge 0 -and $tagIndex -gt $exportIndex) 'Import success marker must follow successful export verification.'
    $fixture.ExportSource = Join-Path $scratch 'empty.bacpac'
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'data verification failed'
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like 'tag update*' }).Count) 'Empty data verification must never write an import-success marker.'

    $fixture.ExportSource = Join-Path $scratch 'export.bacpac'
    $fixture.PrivateExpected = $true
    $fixture.Values.LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK = 'true'
    $fixture.Calls.Clear()
    $fixture.IpLookups = 0
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
    Assert-True ($fixture.IpLookups -eq 0 -and $fixture.PublicState -eq 'Disabled' -and
        $fixture.Calls.Contains('/Action:Import') -and $fixture.Calls.Contains('/Action:Export')) 'Private mode must still import/verify data without discovering an IP or opening public access.'
    $fixture.ImportFails = $true
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Simulated import failure'
    Assert-True ($fixture.PublicState -eq 'Disabled') 'A private import failure must not change network state.'
    $fixture.ImportFails = $false
    $fixture.Values.LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK = 'false'
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') -UsePrivateNetwork
    $fixture.Values.LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK = 'maybe'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'must be true or false'

    $fixture.Values.LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK = 'false'
    $fixture.PrivateExpected = $false
    $fixture.EnableBlocked = $true
    $fixture.Values.LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION = 'true'
    foreach ($original in $null, '', 'Enforce', 'Ignore') {
        $fixture.GroupTags = @{ Owner = 'preserved' }
        if ($null -ne $original) { $fixture.GroupTags.SecurityControl = $original }
        $fixture.Calls.Clear()
        & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
        Assert-True ($fixture.PublicState -eq 'Disabled' -and
            $fixture.GroupTags.ContainsKey('SecurityControl') -eq ($null -ne $original)) 'Successful temporary exception must restore the private endpoint state and tag presence.'
        if ($null -ne $original) {
            Assert-True ($fixture.GroupTags.SecurityControl -ceq $original) 'The exact original tag value must be restored.'
        }
        Assert-True ($fixture.GroupTags.Owner -eq 'preserved') 'Tag updates must not overwrite unrelated resource group tags.'
        $create = @($fixture.Calls | Where-Object { $_ -like 'sql server firewall-rule create*' })
        Assert-True ($create.Count -eq 1 -and $create[0] -like '*--start-ip-address 203.0.113.10 --end-ip-address 203.0.113.10*') 'Temporary exception must allow only the deployment machine /32.'
    }

    $fixture.GroupTags = @{ Owner = 'preserved' }
    $fixture.ImportFails = $true
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Simulated import failure'
    Assert-True ($fixture.PublicState -eq 'Disabled' -and -not $fixture.GroupTags.ContainsKey('SecurityControl')) 'Import failure must disable public access and remove only the temporary tag.'

    $fixture.ImportFails = $false
    $fixture.FailTagRestore = $true
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Restoring the SecurityControl tag failed'
    Assert-True ($fixture.PublicState -eq 'Disabled' -and
        -not @($fixture.Calls | Where-Object { $_ -like 'tag update*--resource-id /database*' }).Count) 'Tag cleanup failure must not leave the public endpoint enabled or write a success marker.'
    $fixture.FailTagRestore = $false
    $fixture.GroupTags = @{ Owner = 'preserved' }
    $fixture.ChangeTagDuringImport = $true
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Refusing to overwrite a concurrent tag change'
    Assert-True ($fixture.GroupTags.SecurityControl -eq 'EnforceByAdmin' -and
        $fixture.PublicState -eq 'Disabled') 'A concurrent administrator tag change must be preserved while public access is closed.'
    $fixture.ChangeTagDuringImport = $false

    $fixture.GroupTags = @{ Owner = 'preserved' }
    $fixture.FailTagApplyAfterWrite = $true
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Simulated tag apply response failure'
    Assert-True (-not $fixture.GroupTags.ContainsKey('SecurityControl') -and
        $fixture.PublicState -eq 'Disabled') 'A partially successful tag update must still restore the original tag and private endpoint state.'
    $fixture.FailTagApplyAfterWrite = $false
    $fixture.BlockEvenWithTag = $true
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'not Enabled'
    Assert-True (-not $fixture.GroupTags.ContainsKey('SecurityControl') -and
        $fixture.PublicState -eq 'Disabled' -and
        -not @($fixture.Calls | Where-Object { $_ -like 'sql server firewall-rule create*' -or $_ -eq '/Action:Import' }).Count) 'An ineffective policy tag must be restored without creating a firewall rule or importing.'
    $fixture.BlockEvenWithTag = $false
    $fixture.PublicState = 'Enabled'
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'requires an initially Disabled SQL public endpoint'
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like 'tag update*' }).Count) 'An already-public server must not enter the temporary exception workflow.'
    $fixture.PublicState = 'Disabled'

    $fixture.FirewallRules = @(@{ startIpAddress = '0.0.0.0'; endIpAddress = '0.0.0.0' })
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Existing SQL firewall rules allow addresses other than'
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like 'tag update*' -or $_ -like 'sql server update*' }).Count) 'Other allowed sources must block the exception before tag or endpoint changes.'
    $fixture.FirewallRules = @()
    $fixture.Values.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'true'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Temporary policy exemption is import-only'
    $fixture.Values.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'false'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') -UsePrivateNetwork } 'cannot be enabled together'
    $fixture.Values.LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION = 'maybe'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'must be true or false'

    $fixture.Values.LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION = 'false'
    $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED = 'true'
    $fixture.Values.LAB04_SQL_DEPLOYMENT_IP_ADDRESS = '203.0.113.10'
    $fixture.PublicState = 'Enabled'
    $fixture.FirewallRules = @(@{ name = 'AllowDeploymentMachine'; startIpAddress = '203.0.113.10'; endIpAddress = '203.0.113.10' })
    $fixture.Existing = $true
    $fixture.Marker = $true
    $fixture.Calls.Clear()
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
    Assert-True ($fixture.Calls.Contains('sql-login') -and -not $fixture.Calls.Contains('/Action:Import')) 'Verified existing imports must still check persistent access with an authenticated query.'
    $fixture.Values.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'true'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'cannot be combined'
    $fixture.Values.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'false'
    $fixture.VnetRules = @(@{ name = 'unexpected-network' })
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Unexpected SQL virtual-network'
    $fixture.VnetRules = @()
    $fixture.FirewallRules += @{ name = 'AllowAzure'; startIpAddress = '0.0.0.0'; endIpAddress = '0.0.0.0' }
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Unexpected SQL firewall'
    $fixture.FirewallRules = @($fixture.FirewallRules[0])
    $fixture.Values.LAB04_SQL_DEPLOYMENT_IP_ADDRESS = '203.0.113.11'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'current deployment public IPv4 differs'
    $fixture.Values.LAB04_SQL_DEPLOYMENT_IP_ADDRESS = '203.0.113.10'
    $fixture.PublicState = 'Disabled'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Check Azure Policy'
    $fixture.PublicState = 'Enabled'
    $fixture.SqlLoginFails = $true
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Authenticated SQL master connectivity check failed'
    $fixture.SqlLoginFails = $false
    $fixture.SqlFirewallFailures = 20
    $fixture.Calls.Clear()
    $fixture.Sleeps = 0
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Authenticated SQL master connectivity check failed'
    Assert-True (@($fixture.Calls | Where-Object { $_ -eq 'sql-login' }).Count -eq 11 -and
        $fixture.Sleeps -eq 10 -and -not $fixture.Calls.Contains('/Action:Import')) 'Firewall propagation retries must stop after eleven read-only attempts without replaying an import.'
    $fixture.SqlFirewallFailures = 0
    $fixture.SqlEmptyResult = $true
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Authenticated SQL master connectivity check failed'
    $fixture.SqlEmptyResult = $false
    $fixture.Existing = $false
    $fixture.ImportFails = $true
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Simulated import failure'
    $fixture.ImportFails = $false
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
    Assert-True ($fixture.PublicState -eq 'Enabled' -and
        -not @($fixture.Calls | Where-Object { $_ -like 'sql server update*' -or
            $_ -like 'sql server firewall-rule create*' -or $_ -like 'sql server firewall-rule delete*' -or
            ($_ -like 'tag update*' -and $_ -notlike '*--resource-id /database*') }).Count) 'Persistent success and failure must retain the managed /32, without temporary rules or policy-tag changes.'

    $fixture.Existing = $true
    $fixture.SqlReportedIp = '203.0.113.20'
    $fixture.Calls.Clear()
    $fixture.Sleeps = 0
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'SQL reports client IPv4'
    Assert-True (@($fixture.Calls | Where-Object { $_ -eq 'sql-login' }).Count -eq 1 -and
        $fixture.Sleeps -eq 0) 'A SQL/HTTPS egress mismatch must fail immediately rather than retrying firewall propagation.'
    $fixture.SqlReportedIp = '203.0.113.10'
    $fixture.Calls.Clear()
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'Authenticated SQL master connectivity check failed'
    Assert-True (@($fixture.Calls | Where-Object { $_ -eq 'sql-login' }).Count -eq 11 -and
        $fixture.Sleeps -eq 10) 'A refusal naming the allowed address must retain bounded firewall-propagation retries.'
    $fixture.SqlReportedIp = ''
    $fixture.Values.LAB04_SQL_PUBLIC_IP_ADDRESS = '203.0.113.20'
    Assert-Throws { & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') } 'differs from the provisioned /32'
    $fixture.Values.LAB04_SQL_DEPLOYMENT_IP_ADDRESS = '203.0.113.20'
    $fixture.FirewallRules[0].startIpAddress = '203.0.113.20'
    $fixture.FirewallRules[0].endIpAddress = '203.0.113.20'
    $fixture.IpLookups = 0
    $resolvedIp = Initialize-Lab04PersistentSqlAccess -Values $fixture.Values `
        -SubscriptionId $fixture.Values.AZURE_SUBSCRIPTION_ID -EnvironmentName test
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac')
    Assert-True ($resolvedIp -eq '203.0.113.20' -and $fixture.IpLookups -eq 0) 'An explicit SQL egress address must bypass HTTPS discovery in provisioning and authenticated import verification.'
    $invalidIpValues = @{} + $fixture.Values
    $invalidIpValues.LAB04_SQL_PUBLIC_IP_ADDRESS = '10.0.0.1'
    $fixture.Calls.Clear()
    Assert-Throws {
        Initialize-Lab04PersistentSqlAccess -Values $invalidIpValues `
            -SubscriptionId $fixture.Values.AZURE_SUBSCRIPTION_ID -EnvironmentName test
    } 'public IPv4'
    Assert-True ($fixture.Calls.Count -eq 0 -and $fixture.IpLookups -eq 0) 'Invalid explicit addresses must fail provisioning preflight before Azure changes or HTTPS discovery.'
    $fixture.Values.Remove('LAB04_SQL_PUBLIC_IP_ADDRESS')
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') -SqlPublicIpAddress '203.0.113.20'
    Assert-True ($fixture.IpLookups -eq 0) 'One-off imports must also accept the explicit SQL egress address.'
    $fixture.Values.LAB04_SQL_DEPLOYMENT_IP_ADDRESS = '203.0.113.10'

    $fixture.FirewallRules[0].startIpAddress = '203.0.113.9'
    $fixture.FirewallRules[0].endIpAddress = '203.0.113.9'
    $resolvedIp = Initialize-Lab04PersistentSqlAccess -Values $fixture.Values `
        -SubscriptionId $fixture.Values.AZURE_SUBSCRIPTION_ID -EnvironmentName test
    Assert-True ($resolvedIp -eq '203.0.113.10') 'Preflight must use compatible CLI filters, ignore tagged non-SQL resources, and allow the previous managed /32 to be rotated.'
    Assert-Throws {
        Assert-Lab04DeploymentSqlRules -SubscriptionId $fixture.Values.AZURE_SUBSCRIPTION_ID `
            -ResourceGroupName db-group -ServerName server -IpAddress $resolvedIp
    } 'does not match the deployment public IPv4'
    $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED = 'invalid'
    Assert-Throws { Test-Lab04PersistentSqlAccess -Values $fixture.Values } 'must be true or false'
    $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED = 'false'
    $fixture.Calls.Clear()
    $fixture.IpLookups = 0
    $unusedIp = Initialize-Lab04PersistentSqlAccess -Values $fixture.Values `
        -SubscriptionId $fixture.Values.AZURE_SUBSCRIPTION_ID -EnvironmentName test
    Assert-True ($unusedIp -eq '' -and $fixture.Calls.Count -eq 0 -and
        $fixture.IpLookups -eq 0) 'Default-off preflight must not require public IP discovery or additional SQL checks.'
    $fixture.Existing = $false
    $fixture.Calls.Clear()
    & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') -SqlPublicIpAddress '203.0.113.20'
    Assert-True ($fixture.IpLookups -eq 0 -and
        @($fixture.Calls | Where-Object { $_ -like 'sql server firewall-rule create*--start-ip-address 203.0.113.20 --end-ip-address 203.0.113.20*' }).Count -eq 1) 'Temporary import access must also use the explicit SQL /32, without discovering or allowing another address.'
    Assert-Throws {
        & $runner -AzdEnvironment test -BacpacPath (Join-Path $scratch 'source.bacpac') -SqlPublicIpAddress '10.0.0.1'
    } 'public IPv4'
}
finally { Remove-Item -LiteralPath $scratch -Recurse -Force }
Write-Host 'Hyperscale import contracts and failure cleanup checks passed.'
