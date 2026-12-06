[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-z0-9]{3,24}$')][string]$StorageAccountName,
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9-]{3,24}$')][string]$KeyVaultName,
    [Parameter(Mandatory)][string]$AllowedSourcesCsv,
    [ValidatePattern('^[A-Za-z][A-Za-z0-9_]{2,63}$')][string]$SqlAdminLogin = 'labdbadmin',
    [ValidateSet('true', 'false')][string]$EnableManagementRdp = 'false',
    [ValidateSet('true', 'false')][string]$DeployWebsite = 'true',
    [ValidateSet('Configure', 'Test', 'Reset')][string]$Action = 'Configure'
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = 'C:\ProgramData\OnPremLab'
$content = Join-Path $root 'singlevm-content'
New-Item $root -ItemType Directory -Force | Out-Null
function Get-SingleVmSecret {
    param([string]$Name)
    $token = (Invoke-RestMethod -Headers @{Metadata='true'} -Uri (
        'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2019-08-01&resource=https%3A%2F%2Fvault.azure.net')).access_token
    (Invoke-RestMethod -Headers @{Authorization="Bearer $token"} -Uri (
        "https://$KeyVaultName.vault.azure.net/secrets/${Name}?api-version=7.4")).value
}
if ($Action -eq 'Configure') {
    $archive = Join-Path $root 'singlevm.zip'
    $downloaded = $false
    for ($attempt = 1; $attempt -le 20; $attempt++) {
        try {
            $token = (Invoke-RestMethod -Headers @{Metadata='true'} -Uri (
                'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2019-08-01&resource=https%3A%2F%2Fstorage.azure.com%2F')).access_token
            Invoke-WebRequest -Headers @{Authorization="Bearer $token"; 'x-ms-version'='2023-11-03'} `
                -Uri "https://$StorageAccountName.blob.core.windows.net/artifacts/lab.zip" -OutFile $archive -UseBasicParsing -TimeoutSec 300
            $downloaded = $true
            break
        } catch {
            if ($attempt -eq 20) { throw }
            Write-Warning "Artifact download attempt $attempt failed; retrying managed-identity/network propagation in 15 seconds."
            Start-Sleep -Seconds 15
        }
    }
    if (-not $downloaded) { throw 'SingleVm artifact download did not complete.' }
    if (Test-Path $content) { Remove-Item -LiteralPath $content -Recurse -Force }
    Expand-Archive -LiteralPath $archive -DestinationPath $content -Force
}
$invoke = Join-Path $content 'configuration\powershell\Invoke-SingleVmConfiguration.ps1'
if (-not (Test-Path $invoke -PathType Leaf)) { throw 'SingleVm content is missing. Run the full deployment first.' }
$credential = [pscredential]::new("$env:COMPUTERNAME\labadmin",
    (ConvertTo-SecureString (Get-SingleVmSecret 'admin-password') -AsPlainText -Force))
$arguments = @{
    Action = $Action
    ContentRoot = $content
    AllowedSources = @($AllowedSourcesCsv.Split(','))
    EnableManagementRdp = $EnableManagementRdp -eq 'true'
    DeployWebsite = $DeployWebsite -eq 'true'
    SqlAdminLogin = $SqlAdminLogin
}
$arguments.SqlAdminPassword = ConvertTo-SecureString (Get-SingleVmSecret 'sql-admin-password') -AsPlainText -Force
if ($Action -eq 'Configure') {
    # Updating osProfile.adminPassword does not reset an existing VM's Windows password.
    Set-LocalUser -Name 'labadmin' -Password $credential.Password -ErrorAction Stop
}
# The SQL marketplace image grants SQL sysadmin to the provisioned Windows admin, not SYSTEM.
Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null
Get-NetFirewallRule -Name 'WINRM*' -ErrorAction Stop | Disable-NetFirewallRule
try {
    $result = Invoke-Command -ComputerName localhost -Authentication Negotiate -Credential $credential -ScriptBlock {
        param($Script, $Arguments)
        & $Script @Arguments
    } -ArgumentList $invoke, $arguments
} finally {
    Get-NetFirewallRule -Name 'WINRM*' -ErrorAction Stop | Disable-NetFirewallRule
}
Write-Output $result
if (@($result) -contains 'SingleVm restart required.') { return }
Write-Output "SingleVm $Action completed."
