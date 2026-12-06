[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SubscriptionId,
    [Parameter(Mandatory)][string]$ResourceGroupName,
    [Parameter(Mandatory)][string]$ServerName,
    [Parameter(Mandatory)][string]$ServerFqdn,
    [string]$IpAddress
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. (Join-Path $PSScriptRoot 'Lab04SqlPublicAccess.ps1')

$account = az account show --output json | ConvertFrom-Json
if ($account.id -ne $SubscriptionId) { throw 'Azure CLI subscription differs from the selected deployment.' }
if (-not $IpAddress) {
    $consent = Read-Host 'Detect your public IPv4 using api.ipify.org? Type Y or YES to continue'
    if ($consent -notmatch '^(?i:y|yes)$') { throw 'IP discovery was not approved. Supply -IpAddress explicitly.' }
    $IpAddress = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 15).ToString().Trim()
}
Assert-Lab04ParticipantIPv4 $IpAddress
$hash = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
    [Text.Encoding]::UTF8.GetBytes("$SubscriptionId|$($account.tenantId)|$($account.user.name)".ToLowerInvariant()))).Substring(0, 32).ToLowerInvariant()
$rule = "AllowSql-$hash"
$server = az sql server show --resource-group $ResourceGroupName --name $ServerName --output json | ConvertFrom-Json
if ($server.fullyQualifiedDomainName -ne $ServerFqdn) { throw 'SQL hostname does not match the selected server.' }
try {
    az sql server update --resource-group $ResourceGroupName --name $ServerName --enable-public-network true --output none
    $public = az sql server show --resource-group $ResourceGroupName --name $ServerName --query publicNetworkAccess --output tsv
    if ($public -ne 'Enabled') {
        throw "SQL public network access is '$public', not Enabled. Azure Policy may enforce private-only access. No participant firewall rule was created. Use private connectivity or ask an administrator about an approved policy exception."
    }
    az sql server firewall-rule create --resource-group $ResourceGroupName --server $ServerName --name $rule `
        --start-ip-address $IpAddress --end-ip-address $IpAddress --output none
    $verified = az sql server firewall-rule show --resource-group $ResourceGroupName --server $ServerName --name $rule --output json | ConvertFrom-Json
    $public = az sql server show --resource-group $ResourceGroupName --name $ServerName --query publicNetworkAccess --output tsv
    if ($verified.startIpAddress -ne $IpAddress -or $verified.endIpAddress -ne $IpAddress -or $public -ne 'Enabled') {
        throw 'SQL participant firewall configuration verification failed.'
    }
}
catch {
    $failure = $_
    if ($server.publicNetworkAccess -eq 'Disabled') {
        try {
            az sql server update --resource-group $ResourceGroupName --name $ServerName --enable-public-network false --output none
            $public = az sql server show --resource-group $ResourceGroupName --name $ServerName --query publicNetworkAccess --output tsv
            if ($public -ne 'Disabled') { throw 'Disabled public network state was not restored.' }
        }
        catch {
            throw "$($failure.Exception.Message) Restoring public network access failed: $($_.Exception.Message)"
        }
    }
    throw $failure
}
$client = [Net.Sockets.TcpClient]::new()
try {
    $connection = $client.ConnectAsync($ServerFqdn, 1433)
    if (-not $connection.Wait(15000)) { throw "TCP connection to ${ServerFqdn}:1433 timed out. Firewall rule '$rule' remains configured." }
    $connection.GetAwaiter().GetResult()
}
finally { $client.Dispose() }
Write-Host "Allowed $IpAddress/32 on logical server $ServerName. Connect to ${ServerFqdn},1433 with Entra authentication."
Write-Host "Revoke access: az sql server firewall-rule delete --resource-group $ResourceGroupName --server $ServerName --name $rule"
