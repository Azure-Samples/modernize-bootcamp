[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$module = Import-Module (Join-Path $root 'infra\hooks\SourceVm.psm1') -Force -PassThru

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}
function Assert-Throws {
    param([scriptblock]$Action, [string]$Pattern)
    try { & $Action }
    catch {
        if ($_.Exception.Message -notmatch $Pattern) { throw }
        return
    }
    throw "Expected failure matching '$Pattern'."
}
function Assert-Password {
    param([securestring]$Password, [string]$Expected)
    Assert-True ($Password -and ([pscredential]::new('fixture', $Password)).GetNetworkCredential().Password -ceq $Expected) 'SecureString password was not preserved.'
}

$values = @{
    AZURE_SUBSCRIPTION_ID = '11111111-1111-1111-1111-111111111111'
    AZURE_ENV_NAME = "credential-test-$([guid]::NewGuid().ToString('N'))"
    LAB04_DEPLOY_SOURCE_VM = 'true'
    LAB04_TRACK_SOURCE_VM = 'true'
    LAB04_SOURCE_VM_DEPLOY_WEBSITE = 'false'
}
$otherValues = $values.Clone()
$otherValues.AZURE_ENV_NAME += 'x'
$context = & $module { param($values) Get-Lab04SourceCredentialContext $values } $values
$otherContext = & $module { param($values) Get-Lab04SourceCredentialContext $values } $otherValues
$fixture = @{
    Windows = "fixture-Windows-$([char]0x03bb)-password"
    SQL = "fixture-SQL-$([char]0x4e2d)-password"
    Prompts = [Collections.Generic.List[string]]::new()
    FailSQLPrompt = $false
    Deployments = 0
    FailDeployment = $false
    Directory = $context.Directory
}
& $module {
    param($fixture)
    $script:credentialFixture = $fixture
    function script:Read-Host {
        param($Prompt, [switch]$AsSecureString)
        if (-not $AsSecureString) { throw 'Source passwords must be read securely.' }
        $credentialFixture.Prompts.Add($Prompt)
        if ($Prompt -like 'SQL login*') {
            if ($credentialFixture.FailSQLPrompt) { throw 'Fixture interrupted SQL prompt.' }
            return ConvertTo-SecureString $credentialFixture.SQL -AsPlainText -Force
        }
        return ConvertTo-SecureString $credentialFixture.Windows -AsPlainText -Force
    }
    function script:Test-Lab04SourceVmOwnership { param($Configuration) return $null }
    $script:sourceDeploymentScript = {
        param($ResourceGroupName, $EnvironmentName, $Location, $BacpacPath, $VmSize,
            $SqlAdminLogin, $EnableManagementRdp, $UseTemporaryPolicyExemption,
            $DeployWebsite, $Confirm, [securestring]$AdminPassword, [securestring]$SqlAdminPassword)
        if (Test-Path -LiteralPath $credentialFixture.Directory) { throw 'Source launch must not retain credential files.' }
        if (([pscredential]::new('fixture', $AdminPassword)).GetNetworkCredential().Password -cne $credentialFixture.Windows -or
            ([pscredential]::new('fixture', $SqlAdminPassword)).GetNetworkCredential().Password -cne $credentialFixture.SQL) {
            throw 'Both recovered SecureStrings must reach the source deployment unchanged.'
        }
        $credentialFixture.Deployments++
        $credentialFixture.DeployedAdmin = $AdminPassword
        $credentialFixture.DeployedSQL = $SqlAdminPassword
        if ($credentialFixture.FailDeployment) { throw 'Fixture source deployment failed.' }
    }
} $fixture

try {
    Initialize-Lab04SourceVmCredentials $values
    Assert-True ($fixture.Prompts.Count -eq 2 -and $fixture.Prompts[0] -like 'Local labadmin*' -and
        $fixture.Prompts[1] -like 'SQL login labdbadmin*') 'Both prompts must run once, in order, before provisioning.'
    & $module { param($path) Assert-Lab04SourceCredentialDirectory $path } $context.Directory
    foreach ($name in 'key.bin', 'credentials.json') {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $context.Directory $name))
        foreach ($encoding in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode) {
            $text = $encoding.GetString($bytes)
            Assert-True (-not $text.Contains($fixture.Windows) -and -not $text.Contains($fixture.SQL)) 'Saved handoff must never contain plaintext fixture passwords.'
        }
    }
    $credentials = & $module { param($values) Read-Lab04SourceVmCredentials $values } $values
    try {
        Assert-Password $credentials.AdminPassword $fixture.Windows
        Assert-Password $credentials.SqlAdminPassword $fixture.SQL
    } finally { foreach ($password in $credentials.Values) { $password.Dispose() } }
    Assert-True (-not (Test-Path -LiteralPath $context.Directory)) 'Reading must consume the credential handoff.'
    Assert-Throws { & $module { param($values) Read-Lab04SourceVmCredentials $values } $values } 'Run azd provision or azd up'

    Initialize-Lab04SourceVmCredentials $values
    Initialize-Lab04SourceVmCredentials $values
    Assert-True ($fixture.Prompts.Count -eq 6) 'New deployments must discard stale state and prompt again.'
    Invoke-Lab04SourceVm $values
    Assert-True ($fixture.Deployments -eq 1 -and $fixture.Prompts.Count -eq 6) 'Source deployment must consume credentials without late prompts.'
    Assert-Throws { $null = $fixture.DeployedAdmin.Copy() } 'disposed'
    Assert-Throws { $null = $fixture.DeployedSQL.Copy() } 'disposed'

    Initialize-Lab04SourceVmCredentials $values
    $fixture.FailDeployment = $true
    Assert-Throws { Invoke-Lab04SourceVm $values } 'Fixture source deployment failed'
    Assert-True (-not (Test-Path -LiteralPath $context.Directory)) 'Failed source deployment must not retain handoff files.'
    Assert-Throws { $null = $fixture.DeployedAdmin.Copy() } 'disposed'
    $fixture.FailDeployment = $false

    Initialize-Lab04SourceVmCredentials $values
    & $module { param($path) $null = New-SingleVmPrivateDirectory $path } $otherContext.Directory
    foreach ($name in 'key.bin', 'credentials.json') {
        [IO.File]::Copy((Join-Path $context.Directory $name), (Join-Path $otherContext.Directory $name))
    }
    Assert-Throws { & $module { param($values) Read-Lab04SourceVmCredentials $values } $otherValues } 'another context'
    Assert-True (-not (Test-Path -LiteralPath $otherContext.Directory) -and
        (Test-Path -LiteralPath $context.Directory)) 'Wrong-environment rejection must clean only the mismatched handoff.'
    $payloadPath = Join-Path $context.Directory 'credentials.json'
    $payload = Get-Content -LiteralPath $payloadPath -Raw | ConvertFrom-Json -AsHashtable
    $cipher = [Convert]::FromBase64String($payload.SqlAdminPassword.Ciphertext)
    $cipher[0] = $cipher[0] -bxor 1
    $payload.SqlAdminPassword.Ciphertext = [Convert]::ToBase64String($cipher)
    [IO.File]::WriteAllText($payloadPath, ($payload | ConvertTo-Json -Depth 5))
    Assert-Throws { & $module { param($values) Read-Lab04SourceVmCredentials $values } $values } 'authentication|tag|decrypt'
    Assert-True (-not (Test-Path -LiteralPath $context.Directory)) 'Authentication failure must remove corrupt credentials.'

    Initialize-Lab04SourceVmCredentials $values
    $marker = Join-Path $context.Directory 'unexpected.txt'
    [IO.File]::WriteAllText($marker, 'fixture')
    Assert-Throws { Clear-Lab04SourceVmCredentials $values } 'unexpected entries'
    Assert-True (Test-Path -LiteralPath $marker) 'Unsafe cleanup must not delete unexpected files.'
    Remove-Item -LiteralPath $marker -Force
    Clear-Lab04SourceVmCredentials $values

    Initialize-Lab04SourceVmCredentials $values
    $keyPath = Join-Path $context.Directory 'key.bin'
    if ($IsWindows) {
        $originalAcl = Get-Acl -LiteralPath $keyPath
        $acl = Get-Acl -LiteralPath $keyPath
        $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
            [Security.Principal.SecurityIdentifier]::new('S-1-1-0'), 'Read', 'Allow'))
        Set-Acl -LiteralPath $keyPath -AclObject $acl
    } else { [IO.File]::SetUnixFileMode($keyPath, [IO.UnixFileMode]420) }
    try { Assert-Throws { Clear-Lab04SourceVmCredentials $values } 'permissions are not owner-only' }
    finally {
        if ($IsWindows) { Set-Acl -LiteralPath $keyPath -AclObject $originalAcl }
        else { [IO.File]::SetUnixFileMode($keyPath, [IO.UnixFileMode]384) }
    }
    Clear-Lab04SourceVmCredentials $values

    & $module { param($path) $null = New-SingleVmPrivateDirectory $path } $otherContext.Directory
    $linkType = if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }
    $null = New-Item -ItemType $linkType -Path $context.Directory -Target $otherContext.Directory
    try {
        Assert-Throws { Clear-Lab04SourceVmCredentials $values } 'symbolic links or reparse points'
        Assert-True (Test-Path -LiteralPath $otherContext.Directory) 'Reparse-point cleanup must not touch its target.'
    } finally { Remove-Item -LiteralPath $context.Directory -Force }
    Clear-Lab04SourceVmCredentials $otherValues

    if (-not $IsWindows) {
        $null = New-Item -ItemType SymbolicLink -Path $context.Directory -Target $otherContext.Directory
        try { Assert-Throws { Clear-Lab04SourceVmCredentials $values } 'symbolic links or reparse points|must be a directory' }
        finally { Remove-Item -LiteralPath $context.Directory -Force }
    }

    [IO.File]::WriteAllText($context.Directory, 'fixture')
    try { Assert-Throws { Clear-Lab04SourceVmCredentials $values } 'must be a directory' }
    finally { Remove-Item -LiteralPath $context.Directory -Force }

    $windows = $fixture.Windows
    $sql = $fixture.SQL
    foreach ($case in @(
        @{ Windows = 'x' * 13; SQL = $sql; Count = 1 },
        @{ Windows = 'x' * 124; SQL = $sql; Count = 1 },
        @{ Windows = $windows; SQL = 'x' * 13; Count = 2 },
        @{ Windows = $windows; SQL = 'x' * 129; Count = 2 }
    )) {
        $fixture.Windows = $case.Windows
        $fixture.SQL = $case.SQL
        $before = $fixture.Prompts.Count
        Assert-Throws { Initialize-Lab04SourceVmCredentials $values } 'password must contain'
        Assert-True ($fixture.Prompts.Count - $before -eq $case.Count -and
            -not (Test-Path -LiteralPath $context.Directory)) 'Invalid length must stop early without saving credentials.'
    }
    $fixture.Windows = $windows
    $fixture.SQL = $sql
    foreach ($case in @(@{ Windows = 14; SQL = 14 }, @{ Windows = 123; SQL = 128 })) {
        $fixture.Windows = 'x' * $case.Windows
        $fixture.SQL = 'y' * $case.SQL
        Initialize-Lab04SourceVmCredentials $values
        $credentials = & $module { param($values) Read-Lab04SourceVmCredentials $values } $values
        try {
            Assert-Password $credentials.AdminPassword $fixture.Windows
            Assert-Password $credentials.SqlAdminPassword $fixture.SQL
        } finally { foreach ($password in $credentials.Values) { $password.Dispose() } }
    }
    $fixture.Windows = $windows
    $fixture.SQL = $sql
    $fixture.FailSQLPrompt = $true
    Assert-Throws { Initialize-Lab04SourceVmCredentials $values } 'interrupted SQL prompt'
    Assert-True (-not (Test-Path -LiteralPath $context.Directory)) 'Interrupted credential collection must leave no handoff.'
    $fixture.FailSQLPrompt = $false
    Initialize-Lab04SourceVmCredentials $values
    $before = $fixture.Prompts.Count
    $values.LAB04_DEPLOY_SOURCE_VM = 'false'
    Initialize-Lab04SourceVmCredentials $values
    Assert-True ($fixture.Prompts.Count -eq $before -and
        -not (Test-Path -LiteralPath $context.Directory)) 'Source opt-out must clear stale credentials without prompting.'
    Write-Host 'Source credential encryption, context binding, permissions, early validation, consumption and cleanup checks passed.'
} finally {
    Clear-Lab04SourceVmCredentials $values
    Clear-Lab04SourceVmCredentials $otherValues
    Remove-Module $module.Name -Force
}
