[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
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

$path = Join-Path $root 'assets\scripts\Invoke-Lab04PostDeployment.ps1'
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
foreach ($name in 'Get-RequiredAzdValue', 'Get-Lab04ParticipantAccessArguments') {
    $definition = $ast.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $name
    }, $true)
    Invoke-Expression $definition.Extent.Text
}
Assert-True ($null -eq (Get-Lab04ParticipantAccessArguments ([pscustomobject]@{}))) 'Access must be opt-in.'
$settings = @{
    LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'true'
    LAB04_DATABASE_MODE = 'azureSql'
    AZURE_SUBSCRIPTION_ID = '11111111-1111-1111-1111-111111111111'
    LAB04_DATABASE_RESOURCE_GROUP = 'database-group'
    LAB04_DATABASE_SERVER_NAME = 'logical-server'
    LAB04_DATABASE_FQDN = 'logical-server.database.windows.net'
}
$arguments = Get-Lab04ParticipantAccessArguments ([pscustomobject]$settings)
Assert-True ($arguments.ServerName -eq $settings.LAB04_DATABASE_SERVER_NAME -and
    $arguments.ServerFqdn -eq $settings.LAB04_DATABASE_FQDN -and
    -not $arguments.ContainsKey('IpAddress')) 'Exact server outputs and consent-based discovery must be used.'
$settings.LAB04_SQL_PARTICIPANT_IP_ADDRESS = '203.0.113.10'
Assert-True ((Get-Lab04ParticipantAccessArguments ([pscustomobject]$settings)).IpAddress -eq '203.0.113.10') 'Explicit IP must be passed.'
$settings.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'yes'
Assert-Throws { Get-Lab04ParticipantAccessArguments ([pscustomobject]$settings) } 'must be true or false'
foreach ($invalid in '0.0.0.0', '10.0.0.1', '192.168.1.1', '100.64.1.1', '::1', '203.0.113.10/32', 'not-an-ip') {
    Assert-Throws { Assert-Lab04ParticipantIPv4 $invalid } 'IPv4'
}
Assert-Lab04ParticipantIPv4 '203.0.113.10'

$database = [pscustomobject]@{
    name = 'eshop'; sku = @{ tier = 'Hyperscale' }
    currentServiceObjectiveName = 'HS_Gen5_2'; status = 'Online'; highAvailabilityReplicaCount = 0
}
Assert-Lab04HyperscaleDatabase $database
$database.currentServiceObjectiveName = 'S0'
Assert-Throws { Assert-Lab04HyperscaleDatabase $database } 'must be Online on Hyperscale'
$database.currentServiceObjectiveName = 'HS_Gen5_2'
$database.highAvailabilityReplicaCount = 1
Assert-Throws { Assert-Lab04HyperscaleDatabase $database } 'zero HA replicas'

& {
    $fixture = @{ ManagedInstance = $true; Objective = 'S0'; Database = 'eshop' }
    function az {
        $global:LASTEXITCODE = 0
        $command = $args -join ' '
        if ($command -like 'resource list*') {
            $type = if ($fixture.ManagedInstance) { 'Microsoft.Sql/managedInstances' } else { 'Microsoft.Sql/servers' }
            return ConvertTo-Json -InputObject @(@{ type = $type; name = 'server'; resourceGroup = 'group' })
        }
        if ($command -like 'sql db list*') {
            return ConvertTo-Json -Depth 4 -InputObject @(@{
                name = $fixture.Database; sku = @{ tier = 'Hyperscale' }
                currentServiceObjectiveName = $fixture.Objective
                status = 'Online'; highAvailabilityReplicaCount = 0
            })
        }
        throw "Fresh-environment validation must not mutate resources: $command"
    }
    Assert-Throws { Test-Lab04FreshHyperscaleEnvironment -EnvironmentName test } 'contains SQL MI'
    $fixture.ManagedInstance = $false
    Test-Lab04FreshHyperscaleEnvironment -EnvironmentName test
    $fixture.Database = 'eshop_ai'
    Assert-Throws { Test-Lab04FreshHyperscaleEnvironment -EnvironmentName test } 'must be Online on Hyperscale'
    $fixture.Objective = 'HS_Gen5_2'
    Test-Lab04FreshHyperscaleEnvironment -EnvironmentName test
}

$values = @{
    LAB04_DATABASE_FQDN = 'server.database.windows.net'
    LAB06_RUNTIME_IDENTITY_CLIENT_ID = 'runtime'
    LAB04_SECONDARY_RESOURCE_GROUP = 'app-group'
    LAB06_CONTAINER_APP_NAME = 'retail-app'
}
$fixture = @{ Updated = @(); BadReadback = $false }
function az {
    $global:LASTEXITCODE = 0
    if ($args[0] -ne 'containerapp') { throw "Unexpected command: $args" }
    if ($args[1] -eq 'update') { $fixture.Updated = @($args); return }
    if ($fixture.BadReadback) { return '[]' }
    return ConvertTo-Json -InputObject @(
        @{ name = 'AZURE_CLIENT_ID'; value = 'runtime' }
        @{ name = 'ConnectionStrings__StoreDbContext'; value = 'Server=tcp:server.database.windows.net,1433;Initial Catalog=eshop;User Id=runtime;Authentication=Active Directory Managed Identity;Encrypt=True;TrustServerCertificate=False;Connection Timeout=30;' }
    )
}
Set-Lab04ContainerAppDatabaseConfiguration $values
Assert-True (($fixture.Updated -join ' ') -match 'Initial Catalog=eshop;') 'Application must use retail eshop, not eshop_ai.'
$fixture.BadReadback = $true
Assert-Throws { Set-Lab04ContainerAppDatabaseConfiguration $values } 'verification failed'

& {
    $fixture = @{
        Values = @{
            AZURE_ENV_NAME = 'hyperscale-test'
            AZURE_SUBSCRIPTION_ID = '11111111-1111-1111-1111-111111111111'
            LAB04_DATABASE_MODE = 'azureSql'
            LAB04_DATABASE_RESOURCE_GROUP = 'db-group'
            LAB04_DATABASE_SERVER_NAME = 'sql-server'
            LAB04_DATABASE_FQDN = 'sql-server.database.windows.net'
            LAB04_CONTAINER_APPS_ENVIRONMENT_ID = '/managed-environment'
            FRONT_DOOR_ORIGIN_ID = '/origin'
            FRONT_DOOR_PRIVATE_LINK_REQUEST_MESSAGE = 'expected'
            FRONT_DOOR_ENDPOINT = 'frontdoor.example.com'
            LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'true'
            LAB04_SQL_PARTICIPANT_IP_ADDRESS = '203.0.113.10'
        }
        Steps = [Collections.Generic.List[string]]::new()
        ImportFails = $false
        PublicAccessHelper = "$root\assets\scripts\Lab04SqlPublicAccess.ps1"
    }
    $fixture.Import = {
        param($AzdEnvironment)
        if ($AzdEnvironment -ne 'hyperscale-test') { throw 'Wrong import environment.' }
        $fixture.Steps.Add('import')
        if ($fixture.ImportFails) { throw 'Simulated target import failure.' }
    }.GetNewClosure()
    $fixture.Access = {
        param($SubscriptionId, $ResourceGroupName, $ServerName, $ServerFqdn, $IpAddress)
        if ($ServerName -ne 'sql-server' -or $IpAddress -ne '203.0.113.10') { throw 'Wrong participant target.' }
        $fixture.Steps.Add('access')
    }.GetNewClosure()
    function Join-Path {
        param($Path, $ChildPath)
        if ($ChildPath -eq 'Import-Lab04Database.ps1') { return $fixture.Import }
        if ($ChildPath -eq 'Enable-Lab04SqlPublicAccess.ps1') { return $fixture.Access }
        if ($ChildPath -eq 'Lab04SqlPublicAccess.ps1') { return $fixture.PublicAccessHelper }
        throw "Unexpected script path $ChildPath."
    }
    function azd { $global:LASTEXITCODE = 0; return $fixture.Values | ConvertTo-Json }
    function az {
        $global:LASTEXITCODE = 0
        $command = $args -join ' '
        if ($command -like 'account show*') { return $fixture.Values.AZURE_SUBSCRIPTION_ID }
        if ($command -like 'network private-endpoint-connection list*') {
            return ConvertTo-Json -Depth 5 -InputObject @(@{
                id = '/connection'; properties = @{
                    privateLinkServiceConnectionState = @{ status = 'Approved'; description = 'expected' }
                }
            })
        }
        if ($command -like 'network private-endpoint-connection show*') { return 'Approved' }
        if ($command -like 'resource show*') { return 'origin.example.com' }
        throw "Unexpected runner Azure command: $command"
    }
    function Invoke-WebRequest {
        $fixture.Steps.Add('frontdoor')
        return [pscustomobject]@{ StatusCode = 200 }
    }
    foreach ($name in 'Join-Path', 'azd', 'az', 'Invoke-WebRequest') {
        Set-Item "Function:$name" -Value ((Get-Item "Function:$name").ScriptBlock.GetNewClosure())
    }
    & $path -AzdEnvironment hyperscale-test
    Assert-True (($fixture.Steps -join ',') -eq 'frontdoor,import,access') 'The actual runner must verify Front Door, import once, then apply participant access.'
    $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED = 'true'
    $fixture.Steps.Clear()
    Assert-Throws { & $path -AzdEnvironment hyperscale-test } 'cannot be combined'
    Assert-True ($fixture.Steps.Count -eq 0) 'Conflicting persistent and participant public access must fail before target mutations.'
    $fixture.Values.LAB04_SQL_PUBLIC_ACCESS_ENABLED = 'false'
    $fixture.Steps.Clear()
    & $path -AzdEnvironment hyperscale-test -Stage Target
    Assert-True (($fixture.Steps -join ',') -eq 'frontdoor,import') 'Target-only setup must not invoke interactive participant access.'

    $fixture.Steps.Clear()
    $fixture.ImportFails = $true
    Assert-Throws { & $path -AzdEnvironment hyperscale-test } 'Simulated target import failure'
    Assert-True (($fixture.Steps -join ',') -eq 'frontdoor,import') 'Failed target setup must not apply persistent access.'

    foreach ($key in 'LAB04_CONTAINER_APPS_ENVIRONMENT_ID', 'FRONT_DOOR_ORIGIN_ID',
        'FRONT_DOOR_PRIVATE_LINK_REQUEST_MESSAGE', 'FRONT_DOOR_ENDPOINT') {
        $fixture.Values.Remove($key)
    }
    $fixture.Steps.Clear()
    & $path -AzdEnvironment hyperscale-test -Stage ParticipantAccess
    Assert-True (($fixture.Steps -join ',') -eq 'access') 'Access-only setup must not require target outputs or repeat import.'
    $fixture.Values.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS = 'false'
    $fixture.Steps.Clear()
    & $path -AzdEnvironment hyperscale-test -Stage ParticipantAccess
    Assert-True ($fixture.Steps.Count -eq 0) 'Access-only opt-out must not change resources.'
}
& {
    $fixture = @{
        State = 'Disabled'; PolicyBlocks = $true
        Calls = [Collections.Generic.List[string]]::new()
    }
    function az {
        $global:LASTEXITCODE = 0
        $command = $args -join ' '
        $fixture.Calls.Add($command)
        if ($command -like 'account show*') {
            return @{ id = 'subscription'; tenantId = 'tenant'; user = @{ name = 'operator' } } | ConvertTo-Json
        }
        if ($command -like 'sql server show*publicNetworkAccess*') { return $fixture.State }
        if ($command -like 'sql server show*') {
            return @{ fullyQualifiedDomainName = 'server.database.windows.net'; publicNetworkAccess = $fixture.State } | ConvertTo-Json
        }
        if ($command -like 'sql server update*') {
            if ($command -like '*--enable-public-network true*' -and -not $fixture.PolicyBlocks) {
                $fixture.State = 'Enabled'
            }
            if ($command -like '*--enable-public-network false*') { $fixture.State = 'Disabled' }
            return
        }
        if ($command -like 'sql server firewall-rule create*') { throw 'Simulated firewall failure' }
        throw "Unexpected participant Azure command: $command"
    }
    $accessScript = Join-Path $root 'assets\scripts\Enable-Lab04SqlPublicAccess.ps1'
    $accessArguments = @{
        SubscriptionId = 'subscription'; ResourceGroupName = 'group'; ServerName = 'server'
        ServerFqdn = 'server.database.windows.net'; IpAddress = '203.0.113.10'
    }
    Assert-Throws { & $accessScript @accessArguments } 'Azure Policy may enforce private-only access'
    Assert-True (-not @($fixture.Calls | Where-Object { $_ -like '*firewall-rule*' }).Count -and
        $fixture.State -eq 'Disabled') 'Participant access must reject policy-reverted updates before firewall changes.'
    $fixture.PolicyBlocks = $false
    $fixture.Calls.Clear()
    Assert-Throws { & $accessScript @accessArguments } 'Simulated firewall failure'
    Assert-True ($fixture.Calls[2] -like 'sql server update*--enable-public-network true*' -and
        $fixture.State -eq 'Disabled') 'Participant setup must enable access before creating a firewall rule and restore private-only state on failure.'
}
Write-Host 'Hyperscale post-deployment checks passed.'
