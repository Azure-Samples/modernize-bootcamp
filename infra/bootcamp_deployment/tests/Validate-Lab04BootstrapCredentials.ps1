[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$bootstrap = Join-Path $root 'infra\single-vm\configuration\powershell\Invoke-SingleVmBootstrap.ps1'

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
    throw "Expected an error containing '$Expected'."
}

& {
    $fixture = @{
        Password = 'fixture-Windows-password-not-a-secret'
        Events = [Collections.Generic.List[string]]::new()
        FailPassword = $false
        FailRemoting = $false
        FirewallDisables = 0
    }
    function New-Item { param($Path, $ItemType, [switch]$Force) }
    function Test-Path { param($Path, $PathType) return $true }
    function Remove-Item {
        param($LiteralPath, [switch]$Recurse, [switch]$Force)
        if ($LiteralPath -ne 'C:\ProgramData\OnPremLab\singlevm-content') { throw 'Unexpected content removal.' }
    }
    function Expand-Archive { param($LiteralPath, $DestinationPath, [switch]$Force) }
    function Invoke-WebRequest { param($Headers, $Uri, $OutFile, [switch]$UseBasicParsing, $TimeoutSec) }
    function Invoke-RestMethod {
        param($Headers, $Uri)
        if ($Uri -like 'http://169.254.169.254/*') { return @{ access_token = 'fixture-token' } }
        if ($Uri -like 'https://fixture-vault.vault.azure.net/secrets/admin-password?*') {
            return @{ value = $fixture.Password }
        }
        if ($Uri -like 'https://fixture-vault.vault.azure.net/secrets/sql-admin-password?*') {
            return @{ value = 'fixture-SQL-password-not-a-secret' }
        }
        throw "Unexpected secret request: $Uri"
    }
    function Set-LocalUser {
        param($Name, [securestring]$Password, $ErrorAction)
        Assert-True ($Name -eq 'labadmin' -and
            [pscredential]::new($Name, $Password).GetNetworkCredential().Password -ceq $fixture.Password) 'Configure must apply exactly the vault credential to the fixed Windows administrator.'
        $fixture.Events.Add('password')
        if ($fixture.FailPassword) { throw 'Fixture password synchronization failed.' }
    }
    function Enable-PSRemoting {
        param([switch]$Force, [switch]$SkipNetworkProfileCheck)
        $fixture.Events.Add('remoting')
    }
    function Get-NetFirewallRule { param($Name, $ErrorAction) return [pscustomobject]@{ Name = 'fixture-winrm' } }
    function Disable-NetFirewallRule {
        param([Parameter(ValueFromPipeline)]$InputObject)
        process { $fixture.FirewallDisables++ }
    }
    function Invoke-Command {
        param($ComputerName, $Authentication, [pscredential]$Credential, $ScriptBlock, $ArgumentList)
        Assert-True ($ComputerName -eq 'localhost' -and $Authentication -eq 'Negotiate' -and
            $Credential.UserName -eq "$env:COMPUTERNAME\labadmin" -and
            $Credential.GetNetworkCredential().Password -ceq $fixture.Password) 'Guest invocation must authenticate with the same local vault credential.'
        $fixture.Events.Add('invoke')
        if ($fixture.FailRemoting) { throw 'Fixture remoting failed.' }
        return 'Fixture guest completed.'
    }

    $arguments = @{
        StorageAccountName = 'fixturestorage'
        KeyVaultName = 'fixture-vault'
        AllowedSourcesCsv = '203.0.113.10/32'
    }
    $null = & $bootstrap @arguments -Action Configure
    Assert-True (($fixture.Events -join ',') -eq 'password,remoting,invoke') 'Configure must synchronize the password before enabling remoting or authenticating.'
    Assert-True ($fixture.FirewallDisables -eq 2) 'WinRM firewall rules must remain disabled before and after the guest invocation.'

    foreach ($action in 'Test', 'Reset') {
        $fixture.Events.Clear()
        $null = & $bootstrap @arguments -Action $action
        Assert-True (($fixture.Events -join ',') -eq 'remoting,invoke') "$action must not reset the Windows password."
    }

    $fixture.Events.Clear()
    $fixture.FailPassword = $true
    Assert-Throws { & $bootstrap @arguments -Action Configure } 'Fixture password synchronization failed'
    Assert-True (($fixture.Events -join ',') -eq 'password') 'Failed synchronization must stop before authentication, without logging or retrying passwords.'

    $fixture.FailPassword = $false
    $fixture.FailRemoting = $true
    $fixture.FirewallDisables = 0
    Assert-Throws { & $bootstrap @arguments -Action Configure } 'Fixture remoting failed'
    Assert-True ($fixture.FirewallDisables -eq 2) 'A guest authentication failure must still run WinRM firewall cleanup.'
}

Write-Host 'Bootstrap password synchronization, read-only action preservation, and failure cleanup checks passed.'
