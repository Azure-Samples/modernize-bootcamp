function Get-Lab04SqlPolicyStatePath {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}$')][string]$EnvironmentName
    )
    return Join-Path $ProjectRoot ".azure\$EnvironmentName\sql-policy-tag.json"
}

function Get-Lab04SqlSecurityTag {
    param([AllowNull()][object]$Server)
    $tags = if ($null -ne $Server) { $Server.PSObject.Properties['tags'] } else { $null }
    $tag = if ($tags -and $tags.Value) { $tags.Value.PSObject.Properties['SecurityControl'] } else { $null }
    return [pscustomobject]@{
        Exists = $null -ne $tag
        Name = $(if ($tag) { $tag.Name } else { 'SecurityControl' })
        Value = $(if ($tag) { $tag.Value } else { $null })
    }
}

function Read-Lab04SqlPolicyState {
    param([string]$Path, [string]$SubscriptionId, [string]$EnvironmentName)
    $state = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($state.Version -ne 1 -or $state.SubscriptionId -ne $SubscriptionId -or
        $state.EnvironmentName -ne $EnvironmentName) {
        throw 'SQL policy cleanup state belongs to another subscription/environment or has an unsupported version. Do not overwrite it.'
    }
    if ($state.OriginalTag.Exists -isnot [bool] -or $state.OriginalTag.Name -ine 'SecurityControl' -or
        ($null -ne $state.OriginalTag.Value -and $state.OriginalTag.Value -isnot [string])) {
        throw 'SQL policy cleanup state has an invalid SecurityControl snapshot. No tag was changed.'
    }
    return $state
}

function Initialize-Lab04SqlPolicyTag {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$EnvironmentName,
        [Parameter(Mandatory)][string]$IpAddress
    )
    Assert-Lab04ParticipantIPv4 $IpAddress
    $path = Get-Lab04SqlPolicyStatePath -ProjectRoot $ProjectRoot -EnvironmentName $EnvironmentName
    $servers = @(Get-Lab04EnvironmentSqlServer -SubscriptionId $SubscriptionId -EnvironmentName $EnvironmentName)
    $server = if ($servers.Count) {
        az sql server show --subscription $SubscriptionId --resource-group $servers[0].resourceGroup `
            --name $servers[0].name --output json | ConvertFrom-Json
    } else { $null }
    $tag = Get-Lab04SqlSecurityTag -Server $server
    if (Test-Path -LiteralPath $path) {
        $state = Read-Lab04SqlPolicyState -Path $path -SubscriptionId $SubscriptionId -EnvironmentName $EnvironmentName
        if ($state.ServerId -and ($null -eq $server -or $state.ServerId -ne $server.id)) {
            throw 'The SQL server changed while policy-tag cleanup was pending. Review the saved cleanup state.'
        }
        $original = $state.OriginalTag
        if (-not ($tag.Exists -eq $original.Exists -and $tag.Value -ceq $original.Value) -and
            (-not $tag.Exists -or $tag.Value -cne 'Ignore')) {
            throw 'SecurityControl changed while cleanup was pending. Refusing to overwrite an administrator change.'
        }
    }
    else {
        $state = [pscustomobject]@{
            Version = 1
            SubscriptionId = $SubscriptionId
            EnvironmentName = $EnvironmentName
            ServerId = $(if ($null -ne $server) { $server.id } else { '' })
            OriginalTag = $tag
            DeploymentIpAddress = $IpAddress
        }
    }
    $state.DeploymentIpAddress = $IpAddress
    $null = New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force
    $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding utf8
    Write-Warning 'Approved opt-in: ARM will temporarily tag only the SQL server SecurityControl=Ignore. Original tag state is saved for cleanup. If ARM fails or the process is interrupted, run Restore-Lab04SqlPolicyTag.ps1.'
}

function Restore-Lab04SqlPolicyTag {
    param(
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$EnvironmentName,
        [switch]$VerifyPublicAccess,
        [switch]$VerifyOnlyIfStateMissing,
        [string]$DeploymentIpAddress
    )
    $path = Get-Lab04SqlPolicyStatePath -ProjectRoot $ProjectRoot -EnvironmentName $EnvironmentName
    $receiptPath = [IO.Path]::ChangeExtension($path, 'restored.json')
    $pending = Test-Path -LiteralPath $path
    $receipt = -not $pending -and (Test-Path -LiteralPath $receiptPath)
    if (-not $pending -and -not $receipt -and -not $VerifyOnlyIfStateMissing) {
        throw 'SQL policy cleanup state is missing. Review SecurityControl on the SQL server with an administrator; its original value cannot be inferred safely.'
    }
    $state = if ($pending -or $receipt) {
        Read-Lab04SqlPolicyState -Path $(if ($pending) { $path } else { $receiptPath }) `
            -SubscriptionId $SubscriptionId -EnvironmentName $EnvironmentName
    } else { $null }
    if (-not $state -and $VerifyPublicAccess) { Assert-Lab04ParticipantIPv4 $DeploymentIpAddress }
    $servers = @(Get-Lab04EnvironmentSqlServer -SubscriptionId $SubscriptionId -EnvironmentName $EnvironmentName)
    if (-not $servers.Count) {
        if ($state -and $state.ServerId) { throw 'The original SQL server could not be found. Cleanup state was retained for review.' }
        if ($pending) {
            Move-Item -LiteralPath $path -Destination $receiptPath -Force
        }
        Write-Host 'No SQL server was created; there is no temporary server tag to restore.'
        return
    }
    $resource = $servers[0]
    if ($state -and $state.ServerId -and $state.ServerId -ne $resource.id) {
        throw 'The SQL server differs from the original cleanup target. No tag was changed.'
    }
    $server = az sql server show --subscription $SubscriptionId --resource-group $resource.resourceGroup `
        --name $resource.name --output json | ConvertFrom-Json
    $actual = Get-Lab04SqlSecurityTag -Server $server
    if ($state) {
        $original = $state.OriginalTag
        if (-not ($actual.Exists -eq $original.Exists -and $actual.Value -ceq $original.Value)) {
            if ($receipt) {
                throw 'SecurityControl differs from the last confirmed cleanup. No tag was changed; review it with an administrator.'
            }
            if (-not $actual.Exists -or $actual.Value -cne 'Ignore') {
                throw 'SecurityControl changed during deployment. Refusing to overwrite a concurrent administrator change; cleanup state was retained.'
            }
            $operation = if ($original.Exists) { 'Merge' } else { 'Delete' }
            $tag = if ($original.Exists) { "$($original.Name)=$($original.Value)" } else { "$($actual.Name)=Ignore" }
            az tag update --subscription $SubscriptionId --resource-id $resource.id `
                --operation $operation --tags $tag --output none
        }
        $server = az sql server show --subscription $SubscriptionId --resource-group $resource.resourceGroup `
            --name $resource.name --output json | ConvertFrom-Json
        $actual = Get-Lab04SqlSecurityTag -Server $server
        if ($actual.Exists -ne $original.Exists -or $actual.Value -cne $original.Value) {
            throw 'Original SQL SecurityControl tag was not restored. Cleanup state was retained; do not assume the exception was removed.'
        }
        if ($pending) {
            $state.ServerId = $resource.id
            $state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding utf8
            Move-Item -LiteralPath $path -Destination $receiptPath -Force
        }
        $DeploymentIpAddress = $state.DeploymentIpAddress
        if ($receipt) {
            Write-Host 'SQL SecurityControl matches the saved restoration receipt. No tag was changed.'
        }
        else {
            Write-Host 'Original SQL SecurityControl tag restored. No resource-group tags or policy assignments were changed.'
        }
    }
    else {
        if ($actual.Exists -and $actual.Value -ieq 'Ignore') {
            throw 'SQL policy cleanup state is missing and SecurityControl=Ignore is active. Its original value cannot be inferred safely; no tag was changed. Review it with an administrator.'
        }
        Write-Warning 'No SQL policy cleanup snapshot or receipt exists. SecurityControl=Ignore is not active; proceeding with read-only verification. No original tag value was inferred and no tag was changed.'
    }
    if ($VerifyPublicAccess) {
        if ($server.publicNetworkAccess -ne 'Enabled') {
            if (-not $state) {
                throw "Read-only SQL policy verification failed: public access is '$($server.publicNetworkAccess)'. No tag or network setting was changed."
            }
            throw "Temporary SQL tag was restored, but public access is '$($server.publicNetworkAccess)'. Policy may require an ongoing approved exception or private connectivity. The exception was not reapplied."
        }
        Assert-Lab04DeploymentSqlRules -SubscriptionId $SubscriptionId -ResourceGroupName $resource.resourceGroup `
            -ServerName $resource.name -IpAddress $DeploymentIpAddress
        if ($state) {
            Write-Host 'After tag restoration, public SQL access remains Enabled and rules match the configured /32. This does not confirm SQL login; future policy evaluation can still disable access.'
        }
        else {
            Write-Host 'Read-only SQL policy verification passed: no Ignore tag, public access is Enabled and rules match the configured /32. This does not confirm SQL login or the original tag value.'
        }
    }
    else {
        Write-Host "SQL public access after cleanup check: $($server.publicNetworkAccess)."
    }
}
