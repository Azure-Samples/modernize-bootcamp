[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'assets\scripts\Lab04SqlPublicAccess.ps1')
. (Join-Path $root 'assets\scripts\Lab04SqlPolicyTag.ps1')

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

$scratch = Join-Path ([IO.Path]::GetTempPath()) "lab04-sql-tag-$([guid]::NewGuid().ToString('N'))"
$subscription = '11111111-1111-1111-1111-111111111111'
$serverId = "/subscriptions/$subscription/resourceGroups/group/providers/Microsoft.Sql/servers/server"
$fixture = @{
    Exists = $true; Tags = @{ Owner = 'preserved' }; Public = 'Enabled'
    FailRestore = $false; Revert = $false; Ip = '203.0.113.10'
    Calls = [Collections.Generic.List[string]]::new()
}
function az {
    $global:LASTEXITCODE = 0
    $command = $args -join ' '
    $fixture.Calls.Add($command)
    if ($command -like 'resource list*') {
        if (-not $fixture.Exists) { return '[]' }
        return ConvertTo-Json -InputObject @(@{
            id = $serverId; name = 'server'; resourceGroup = 'group'; type = 'Microsoft.Sql/servers'
        })
    }
    if ($command -like 'sql server show*') {
        return @{
            id = $serverId; tags = $fixture.Tags; publicNetworkAccess = $fixture.Public
        } | ConvertTo-Json -Depth 4
    }
    if ($command -like 'tag update*') {
        if ($command -notlike "*--resource-id $serverId *") { throw 'Only SQL-server tags may be changed.' }
        if ($fixture.FailRestore) { throw 'fixture tag restoration failed' }
        $operation = $args[([array]::IndexOf($args, '--operation') + 1)]
        $tag = $args[([array]::IndexOf($args, '--tags') + 1)] -split '=', 2
        if ($operation -eq 'Delete') { $fixture.Tags.Remove($tag[0]) }
        else { $fixture.Tags[$tag[0]] = $tag[1] }
        if ($fixture.Revert) { $fixture.Public = 'Disabled' }
        return
    }
    if ($command -like 'sql server firewall-rule list*') {
        return ConvertTo-Json -InputObject @(@{
            name = 'AllowDeploymentMachine'; startIpAddress = $fixture.Ip; endIpAddress = $fixture.Ip
        })
    }
    if ($command -like 'sql server vnet-rule list*') { return '[]' }
    throw "Unexpected mock Azure command: $command"
}

$arguments = @{ ProjectRoot = $scratch; SubscriptionId = $subscription; EnvironmentName = 'policy-test' }
$path = Get-Lab04SqlPolicyStatePath -ProjectRoot $scratch -EnvironmentName policy-test
$receiptPath = [IO.Path]::ChangeExtension($path, 'restored.json')
try {
    Assert-Throws {
        Test-Lab04PersistentSqlAccess -Values @{ LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION = 'true' }
    } 'requires LAB04_SQL_PUBLIC_ACCESS_ENABLED=true'
    Assert-Throws {
        Test-Lab04SqlProvisioningException -Values @{ LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION = 'invalid' }
    } 'must be true or false'

    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments } 'SQL policy cleanup state is missing'
    $readOnlyArguments = @{
        VerifyOnlyIfStateMissing = $true; VerifyPublicAccess = $true; DeploymentIpAddress = $fixture.Ip
    }
    $fixture.Calls.Clear()
    Restore-Lab04SqlPolicyTag @arguments @readOnlyArguments
    Assert-True (-not (Test-Path -LiteralPath $path) -and -not (Test-Path -LiteralPath $receiptPath) -and
        -not @($fixture.Calls | Where-Object { $_ -like 'tag update*' -or $_ -like 'sql server update*' }).Count) 'Missing-state verification must not invent a snapshot/receipt or mutate tags/networking.'
    $fixture.Tags.SecurityControl = 'Ignore'
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments @readOnlyArguments } 'SecurityControl=Ignore is active'
    Assert-True ($fixture.Tags.SecurityControl -ceq 'Ignore') 'Missing original state must never authorize removing an active exception.'
    $fixture.Tags.Remove('SecurityControl')
    $fixture.Public = 'Disabled'
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments @readOnlyArguments } 'Read-only SQL policy verification failed'
    $fixture.Public = 'Enabled'
    $readOnlyArguments.DeploymentIpAddress = '203.0.113.99'
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments @readOnlyArguments } 'firewall'
    $readOnlyArguments.DeploymentIpAddress = $fixture.Ip

    foreach ($original in $null, '', 'Enforce', 'Ignore') {
        $fixture.Tags = @{ Owner = 'preserved' }
        if ($null -ne $original) { $fixture.Tags.SecurityControl = $original }
        Initialize-Lab04SqlPolicyTag @arguments -IpAddress $fixture.Ip
        $fixture.Tags.SecurityControl = 'Ignore'
        Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess
        Assert-True ($fixture.Tags.ContainsKey('SecurityControl') -eq ($null -ne $original) -and
            $fixture.Tags.Owner -eq 'preserved' -and -not (Test-Path -LiteralPath $path)) 'Cleanup must restore original tag presence and preserve unrelated tags.'
        if ($null -ne $original) {
            Assert-True ($fixture.Tags.SecurityControl -ceq $original) 'Cleanup must restore the exact original tag value.'
        }
        Assert-True (Test-Path -LiteralPath $receiptPath) 'Successful restoration must retain a completed receipt separately from pending cleanup state.'
        $fixture.Calls.Clear()
        Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess
        Assert-True (-not @($fixture.Calls | Where-Object { $_ -like 'tag update*' }).Count) 'Completed cleanup retries must verify the receipt without rewriting any tag, including an original Ignore value.'
    }

    $fixture.Tags.SecurityControl = 'ChangedAfterCleanup'
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess } 'differs from the last confirmed cleanup'
    Assert-True ($fixture.Tags.SecurityControl -ceq 'ChangedAfterCleanup' -and
        (Test-Path -LiteralPath $receiptPath)) 'Completed receipt verification must not overwrite subsequent administrator changes.'

    $fixture.Tags = @{ Owner = 'preserved' }
    Initialize-Lab04SqlPolicyTag @arguments -IpAddress $fixture.Ip
    $fixture.Tags.SecurityControl = 'Ignore'
    $fixture.Ip = '203.0.113.11'
    Initialize-Lab04SqlPolicyTag @arguments -IpAddress $fixture.Ip
    $pending = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    Assert-True (-not $pending.OriginalTag.Exists -and
        $pending.DeploymentIpAddress -eq $fixture.Ip) 'An interrupted retry must not mistake the temporary Ignore tag for the original value.'

    $fixture.Tags.SecurityControl = 'ChangedByAdmin'
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments } 'concurrent administrator change'
    Assert-True ($fixture.Tags.SecurityControl -eq 'ChangedByAdmin' -and
        (Test-Path -LiteralPath $path)) 'Concurrent changes must not be overwritten and recovery state must remain.'
    $fixture.Tags.SecurityControl = 'Ignore'
    $fixture.FailRestore = $true
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments } 'fixture tag restoration failed'
    Assert-True (Test-Path -LiteralPath $path) 'A cleanup API failure must retain recovery state.'
    $fixture.FailRestore = $false
    Assert-Throws {
        Restore-Lab04SqlPolicyTag -ProjectRoot $scratch -SubscriptionId '22222222-2222-2222-2222-222222222222' -EnvironmentName policy-test
    } 'another subscription/environment'
    $corrupt = Get-Content -LiteralPath $path -Raw
    $invalidState = $corrupt | ConvertFrom-Json
    $invalidState.OriginalTag.Name = 'Owner'
    $invalidState | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments } 'invalid SecurityControl snapshot'
    Set-Content -LiteralPath $path -Value $corrupt
    Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess

    Initialize-Lab04SqlPolicyTag @arguments -IpAddress $fixture.Ip
    $fixture.Tags.SecurityControl = 'Ignore'
    $fixture.Revert = $true
    $fixture.Calls.Clear()
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess } 'Temporary SQL tag was restored, but public access'
    Assert-True (-not $fixture.Tags.ContainsKey('SecurityControl') -and
        -not (Test-Path -LiteralPath $path) -and
        @($fixture.Calls | Where-Object { $_ -like 'tag update*' }).Count -eq 1) 'Policy reversion after tag removal must fail explicitly without reapplying the exception.'
    Assert-Throws { Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess } 'Temporary SQL tag was restored, but public access'
    Assert-True (Test-Path -LiteralPath $receiptPath) 'A verification failure must retain the completed receipt for a safe retry.'
    $fixture.Revert = $false
    $fixture.Public = 'Enabled'

    $fixture.Exists = $false
    Initialize-Lab04SqlPolicyTag @arguments -IpAddress $fixture.Ip
    Restore-Lab04SqlPolicyTag @arguments
    Assert-True (-not (Test-Path -LiteralPath $path)) 'An ARM failure before server creation must not leave a phantom cleanup requirement.'
    Initialize-Lab04SqlPolicyTag @arguments -IpAddress $fixture.Ip
    $fixture.Exists = $true
    $fixture.Tags.SecurityControl = 'Ignore'
    Restore-Lab04SqlPolicyTag @arguments -VerifyPublicAccess
    Assert-True (-not $fixture.Tags.ContainsKey('SecurityControl')) 'A newly provisioned server must have its deployment-only tag removed.'

    & {
        $direct = @{
            Steps = [Collections.Generic.List[string]]::new()
            FailArm = $false; FailCleanup = $false; PublicIp = ''
        }
        $source = Get-Content (Join-Path $root 'infra\Deploy-Lab04.ps1') -Raw
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
        $approval = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Approve-FrontDoorPrivateLink'
        }, $true)
        $source = $source.Replace($approval.Extent.Text, '')
        $source = [regex]::Replace($source, '(?m)^\. \(Join-Path .+\)\r?\n', '')
        $source = $source.Replace('$PSScriptRoot', "'$($root.Replace("'", "''"))\infra'")
        $runner = [scriptblock]::Create($source)
        function Test-Lab04FreshHyperscaleEnvironment { param($EnvironmentName) }
        function Resolve-Lab04BootstrapKeyVaultName {
            param($SubscriptionId, $ProjectRoot, $EnvironmentName, $Prefix)
            return 'kv-fixture-bootstrap'
        }
        function Initialize-Lab04ResourceProviders { param($SubscriptionId, [switch]$IncludeTargetCompute, [switch]$RegisterMissing) }
        function Initialize-Lab04PersistentSqlAccess {
            param($Values, $SubscriptionId, $EnvironmentName)
            $direct.PublicIp = $Values['LAB04_SQL_PUBLIC_IP_ADDRESS']
            return '203.0.113.10'
        }
        function Get-Lab04SqlPolicyStatePath { param($ProjectRoot, $EnvironmentName) return (Microsoft.PowerShell.Management\Join-Path $scratch 'not-pending.json') }
        function Initialize-Lab04SqlPolicyTag { param($ProjectRoot, $SubscriptionId, $EnvironmentName, $IpAddress) $direct.Steps.Add('snapshot') }
        function Restore-Lab04SqlPolicyTag {
            param($ProjectRoot, $SubscriptionId, $EnvironmentName, [switch]$VerifyPublicAccess)
            $direct.Steps.Add('restore')
            if ($direct.FailCleanup) { throw 'fixture direct cleanup failed' }
        }
        function Approve-FrontDoorPrivateLink { param($DeploymentName) }
        function Join-Path {
            param($Path, $ChildPath)
            if ($ChildPath -eq 'assets\scripts\Import-Lab04Database.ps1') {
                return {
                    param($DeploymentName, [switch]$UsePrivateNetwork, [switch]$UseTemporaryPolicyExemption, $SqlPublicIpAddress)
                    if ($SqlPublicIpAddress -ne $direct.PublicIp) { throw 'Explicit SQL IP was not forwarded to import.' }
                }
            }
            return Microsoft.PowerShell.Management\Join-Path $Path $ChildPath
        }
        function az {
            $global:LASTEXITCODE = 0
            $command = $args -join ' '
            if ($command -like 'account set*') { return }
            if ($command -like 'account show*') { return 'tenant' }
            if ($command -like 'ad signed-in-user show*') {
                return '{"id":"11111111-1111-1111-1111-111111111111","login":"admin@example.com"}'
            }
            if ($command -like 'deployment sub *') {
                $direct.Steps.Add('arm')
                if ($direct.FailArm) { throw 'fixture direct ARM failed' }
                return
            }
            throw "Unexpected direct Azure command: $command"
        }
        & $runner -SubscriptionId $subscription -SqlPublicAccessEnabled -SqlUseTemporaryPolicyExemption -Action WhatIf
        Assert-True (($direct.Steps -join ',') -eq 'arm') 'WhatIf must not create cleanup state or mutate tags.'
        $direct.Steps.Clear()
        & $runner -SubscriptionId $subscription -SqlPublicAccessEnabled -SqlUseTemporaryPolicyExemption -SqlPublicIpAddress '203.0.113.20' -Action Deploy
        Assert-True ($direct.PublicIp -eq '203.0.113.20') 'Direct deployment must pass the explicit SQL egress address to preflight and import.'
        Assert-True (($direct.Steps -join ',') -eq 'snapshot,arm,restore') 'Direct deployment must restore the tag after successful ARM and post-deployment setup.'
        $direct.Steps.Clear()
        $direct.FailArm = $true
        Assert-Throws {
            & $runner -SubscriptionId $subscription -SqlPublicAccessEnabled -SqlUseTemporaryPolicyExemption -Action Deploy
        } 'fixture direct ARM failed'
        Assert-True (($direct.Steps -join ',') -eq 'snapshot,arm,restore') 'Direct ARM failure must still restore the tag.'
        $direct.FailCleanup = $true
        Assert-Throws {
            & $runner -SubscriptionId $subscription -SqlPublicAccessEnabled -SqlUseTemporaryPolicyExemption -Action Deploy
        } 'fixture direct ARM failed SQL policy-tag cleanup/verification failed: fixture direct cleanup failed'
    }

    $sql = Get-Content (Join-Path $root 'infra\lab04\complete\modules\sql-database.bicep') -Raw
    $main = Get-Content (Join-Path $root 'infra\main.bicep') -Raw
    Assert-True ($sql -match "tags: union\(tags, publicAccessEnabled && useTemporaryPolicyExemption \? \{\s+SecurityControl: 'Ignore'" -and
        $main -notmatch 'SecurityControl') 'The temporary exception must be conditional and SQL-server scoped, never resource-group scoped.'
}
finally {
    if (Test-Path -LiteralPath $scratch) { Remove-Item -LiteralPath $scratch -Recurse -Force }
}
Write-Host 'Temporary SQL provisioning-tag restoration, interrupted recovery and policy-reversion checks passed.'
