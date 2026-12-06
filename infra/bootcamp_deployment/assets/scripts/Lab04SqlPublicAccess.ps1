function Assert-Lab04ParticipantIPv4 {
    param([Parameter(Mandatory)][string]$IpAddress)
    $ip = [Net.IPAddress]::None
    if (-not [Net.IPAddress]::TryParse($IpAddress, [ref]$ip) -or
        $ip.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork -or
        $ip.ToString() -ne $IpAddress) { throw 'Supply a canonical public IPv4 address without a CIDR suffix.' }
    $bytes = $ip.GetAddressBytes()
    if ($bytes[0] -in 0, 10, 127 -or $bytes[0] -ge 224 -or
        ($bytes[0] -eq 100 -and $bytes[1] -ge 64 -and $bytes[1] -le 127) -or
        ($bytes[0] -eq 169 -and $bytes[1] -eq 254) -or
        ($bytes[0] -eq 172 -and $bytes[1] -ge 16 -and $bytes[1] -le 31) -or
        ($bytes[0] -eq 192 -and $bytes[1] -eq 168)) { throw 'A public IPv4 address is required.' }
}

function Test-Lab04PersistentSqlAccess {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)

    $enabled = $false
    if ($Values.Contains('LAB04_SQL_PUBLIC_ACCESS_ENABLED') -and
        -not [bool]::TryParse([string]$Values['LAB04_SQL_PUBLIC_ACCESS_ENABLED'], [ref]$enabled)) {
        throw 'LAB04_SQL_PUBLIC_ACCESS_ENABLED must be true or false.'
    }
    $temporaryException = Test-Lab04SqlProvisioningException -Values $Values
    if ($temporaryException -and -not $enabled) {
        throw 'LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION requires LAB04_SQL_PUBLIC_ACCESS_ENABLED=true.'
    }
    if ($enabled) {
        foreach ($name in 'LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK',
            'LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION', 'LAB04_ENABLE_SQL_PARTICIPANT_ACCESS') {
            if ($Values.Contains($name)) {
                $conflict = $false
                if (-not [bool]::TryParse([string]$Values[$name], [ref]$conflict)) {
                    throw "$name must be true or false."
                }
                if ($conflict) { throw "Deployment-IP-only public access cannot be combined with $name=true." }
            }
        }
    }
    return $enabled
}

function Test-Lab04SqlProvisioningException {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)
    $enabled = $false
    if ($Values.Contains('LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION') -and
        -not [bool]::TryParse([string]$Values['LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION'], [ref]$enabled)) {
        throw 'LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION must be true or false.'
    }
    return $enabled
}

function Get-Lab04EnvironmentSqlServer {
    param([Parameter(Mandatory)][string]$SubscriptionId, [Parameter(Mandatory)][string]$EnvironmentName)
    $servers = @(az resource list --subscription $SubscriptionId `
        --tag "azd-env-name=$EnvironmentName" --output json | ConvertFrom-Json |
        Where-Object type -EQ 'Microsoft.Sql/servers')
    if ($servers.Count -gt 1) { throw 'Multiple SQL servers belong to this environment. Resolve the ambiguity before provisioning.' }
    return $servers
}

function Get-Lab04DeploymentPublicIPv4 {
    param([string]$IpAddress)
    $address = if ([string]::IsNullOrWhiteSpace($IpAddress)) {
        (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 15).ToString().Trim()
    } else { $IpAddress.Trim() }
    Assert-Lab04ParticipantIPv4 $address
    return $address
}

function Assert-Lab04DeploymentSqlRules {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$ServerName,
        [Parameter(Mandatory)][string]$IpAddress,
        [switch]$BeforeDeployment
    )
    Assert-Lab04ParticipantIPv4 $IpAddress
    $rules = @(az sql server firewall-rule list --subscription $SubscriptionId `
        --resource-group $ResourceGroupName --server $ServerName --output json | ConvertFrom-Json)
    foreach ($rule in $rules) {
        if ($rule.name -ne 'AllowDeploymentMachine' -or $rule.startIpAddress -ne $rule.endIpAddress) {
            throw "Unexpected SQL firewall rule '$($rule.name)'. Review it with an administrator; no existing rules were deleted."
        }
        Assert-Lab04ParticipantIPv4 $rule.startIpAddress
        if (-not $BeforeDeployment -and $rule.startIpAddress -ne $IpAddress) {
            throw 'The managed SQL firewall rule does not match the deployment public IPv4. Rerun provisioning from the deployment machine.'
        }
    }
    $networks = @(az sql server vnet-rule list --subscription $SubscriptionId `
        --resource-group $ResourceGroupName --server $ServerName --output json | ConvertFrom-Json)
    if ($networks.Count) {
        throw 'Unexpected SQL virtual-network service-endpoint rules. Review them with an administrator; no existing rules were deleted.'
    }
    if (-not $BeforeDeployment -and $rules.Count -ne 1) {
        throw 'Exactly one AllowDeploymentMachine /32 rule must be provisioned before import.'
    }
}

function Assert-Lab04SqlCmd {
    if (-not (Get-Command sqlcmd -ErrorAction SilentlyContinue)) {
        throw 'Persistent public SQL access requires Go sqlcmd with ActiveDirectoryAzCli support for an authenticated connectivity check. Install it before provisioning.'
    }
    $help = (& sqlcmd '-?' | Out-String)
    if ($LASTEXITCODE -ne 0 -or $help -notmatch 'ActiveDirectoryAzCli') {
        throw 'Persistent public SQL access requires Go sqlcmd with ActiveDirectoryAzCli support.'
    }
}

function Initialize-Lab04PersistentSqlAccess {
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Values,
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$EnvironmentName
    )
    if (-not (Test-Lab04PersistentSqlAccess -Values $Values)) { return '' }
    Assert-Lab04SqlCmd
    $address = Get-Lab04DeploymentPublicIPv4 -IpAddress ([string]$Values['LAB04_SQL_PUBLIC_IP_ADDRESS'])
    $servers = @(Get-Lab04EnvironmentSqlServer -SubscriptionId $SubscriptionId -EnvironmentName $EnvironmentName)
    foreach ($server in $servers) {
        Assert-Lab04DeploymentSqlRules -SubscriptionId $SubscriptionId -ResourceGroupName $server.resourceGroup `
            -ServerName $server.name -IpAddress $address -BeforeDeployment
    }
    return $address
}

function Assert-Lab04PersistentSqlConnection {
    param(
        [Parameter(Mandatory)][string]$SubscriptionId,
        [Parameter(Mandatory)][string]$ResourceGroupName,
        [Parameter(Mandatory)][string]$ServerName,
        [Parameter(Mandatory)][string]$ServerFqdn,
        [Parameter(Mandatory)][string]$IpAddress,
        [switch]$UseExplicitIpAddress
    )
    Assert-Lab04SqlCmd
    $account = az account show --output json | ConvertFrom-Json
    if ($account.id -ne $SubscriptionId) { throw 'Azure CLI subscription differs from the selected SQL deployment.' }
    if (-not $UseExplicitIpAddress -and (Get-Lab04DeploymentPublicIPv4) -ne $IpAddress) {
        throw 'The current deployment public IPv4 differs from the provisioned /32. Rerun provisioning from this machine.'
    }
    $server = az sql server show --subscription $SubscriptionId --resource-group $ResourceGroupName `
        --name $ServerName --output json | ConvertFrom-Json
    if ($server.fullyQualifiedDomainName -ne $ServerFqdn) { throw 'SQL hostname does not match the selected server.' }
    if ($server.publicNetworkAccess -ne 'Enabled') {
        throw "SQL public access is '$($server.publicNetworkAccess)', not Enabled. Check Azure Policy and the approved exception configuration."
    }
    Assert-Lab04DeploymentSqlRules -SubscriptionId $SubscriptionId -ResourceGroupName $ResourceGroupName `
        -ServerName $ServerName -IpAddress $IpAddress
    for ($attempt = 0; $attempt -lt 11; $attempt++) {
        $nativePreference = $PSNativeCommandUseErrorActionPreference
        try {
            $PSNativeCommandUseErrorActionPreference = $false
            $result = (& sqlcmd -S "tcp:$ServerFqdn,1433" -d master `
                --authentication-method ActiveDirectoryAzCli -N true -l 30 -t 30 -b -m-1 -h-1 -W `
                -Q "SET NOCOUNT ON; SELECT 'LAB04_SQL_ACCESS_OK' WHERE DB_NAME() = N'master';" 2>&1 | Out-String)
            $exitCode = $LASTEXITCODE
        }
        finally { $PSNativeCommandUseErrorActionPreference = $nativePreference }
        if ($exitCode -eq 0 -and $result.Trim() -eq 'LAB04_SQL_ACCESS_OK') { return }
        $clientIp = [regex]::Match($result, "Client with IP address '([^']+)'")
        if ($clientIp.Success -and $clientIp.Groups[1].Value -ne $IpAddress) {
            $observedIp = $clientIp.Groups[1].Value
            Assert-Lab04ParticipantIPv4 $observedIp
            throw "SQL reports client IPv4 '$observedIp', but the configured /32 is '$IpAddress'. HTTPS IP discovery can differ from SQL egress. Set LAB04_SQL_PUBLIC_IP_ADDRESS to the SQL-reported address (or use -SqlPublicIpAddress) and rerun provisioning. No firewall rules were broadened."
        }
        if ($attempt -lt 10 -and $result -match '40615|Client with IP address|not allowed to access the server') {
            Write-Host 'Waiting for SQL firewall propagation; retrying the read-only connectivity check.'
            Start-Sleep -Seconds 30
            continue
        }
        throw "Authenticated SQL master connectivity check failed (exit $exitCode): $result"
    }
}
