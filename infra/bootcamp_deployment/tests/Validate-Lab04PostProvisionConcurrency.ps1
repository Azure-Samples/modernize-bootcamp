[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$hook = Join-Path $root 'infra\hooks\postprovision.ps1'
$scratch = Join-Path ([IO.Path]::GetTempPath()) "lab04-parallel-test-$([guid]::NewGuid().ToString('N'))"
$null = New-Item -ItemType Directory -Path $scratch

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

$stub = @'
param([string]$AzdEnvironment, [string]$Stage = 'All')
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$settings = Get-Content (Join-Path $PSScriptRoot 'settings.json') -Raw | ConvertFrom-Json
if ($AzdEnvironment -ne 'parallel-test') { throw 'Worker received the wrong environment.' }
if ((Get-Location).Path -ne $settings.ProjectRoot) { throw 'Worker received the wrong working directory.' }
switch ($Stage) {
    'Target' {
        if ($PID -eq $settings.ParentPid) { throw 'Target must run in a separate worker process.' }
        Set-Content (Join-Path $PSScriptRoot 'target.started') $PID
        Write-Output 'fixture target stdout'
        Write-Host 'fixture target host output'
        $limit = [DateTime]::UtcNow.AddSeconds(30)
        while (-not (Test-Path (Join-Path $PSScriptRoot 'source.finished'))) {
            if ([DateTime]::UtcNow -gt $limit) { throw 'Target never overlapped the foreground source.' }
            Start-Sleep -Milliseconds 50
        }
        Set-Content (Join-Path $PSScriptRoot 'target.finished') $PID
        if ($settings.NativeStderr -or $settings.FailNative) {
            $executable = Join-Path $PSHOME $(if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' })
            $exitCode = if ($settings.FailNative) { 7 } else { 0 }
            & $executable -NoLogo -NoProfile -NonInteractive -Command "[Console]::Error.WriteLine(''); [Console]::Error.WriteLine('/ Running ..'); [Console]::Error.WriteLine('fixture native stderr'); exit $exitCode"
        }
        if ($settings.WriteTargetError) { Write-Error 'fixture nonterminating target error' -ErrorAction Continue }
        if ($settings.FailTarget) { throw 'fixture target failed' }
    }
    'ParticipantAccess' {
        if ($PID -ne $settings.ParentPid) { throw 'Participant access must stay foreground.' }
        if (-not (Test-Path (Join-Path $PSScriptRoot 'target.finished'))) { throw 'Access raced target setup.' }
        Set-Content (Join-Path $PSScriptRoot 'access.finished') $PID
        if ($settings.FailAccess) { throw 'fixture access failed' }
    }
    'All' {
        if ($settings.SourceEnabled -or $PID -ne $settings.ParentPid) { throw 'Unexpected serial target flow.' }
        Set-Content (Join-Path $PSScriptRoot 'all.finished') $PID
    }
    default { throw "Unexpected stage $Stage." }
}
'@

function Invoke-ConcurrencyCase {
    param(
        [string]$Name,
        [bool]$SourceEnabled = $true,
        [bool]$WebsiteEnabled = $true,
        [switch]$FailSource,
        [switch]$FailTarget,
        [switch]$FailAccess,
        [switch]$FailStart,
        [switch]$FailReceive,
        [switch]$UsePolicyTag,
        [switch]$FailCleanup,
        [switch]$FailCredentialCleanup,
        [switch]$NativeStderr,
        [switch]$FailNative,
        [switch]$WriteTargetError
    )

    $directory = Join-Path $scratch $Name
    $null = New-Item -ItemType Directory -Path $directory
    $runner = Join-Path $directory 'runner.ps1'
    Set-Content -LiteralPath $runner -Value $stub
    @{
        ParentPid = $PID; ProjectRoot = $root; SourceEnabled = $SourceEnabled
        FailTarget = [bool]$FailTarget; FailAccess = [bool]$FailAccess; FailCleanup = [bool]$FailCleanup
        NativeStderr = [bool]$NativeStderr; FailNative = [bool]$FailNative; WriteTargetError = [bool]$WriteTargetError
    } | ConvertTo-Json | Set-Content (Join-Path $directory 'settings.json')
    $cleanupScript = Join-Path $directory 'cleanup.ps1'
    @'
param([string]$AzdEnvironment, [switch]$VerifyPublicAccess, [switch]$VerifyOnlyIfStateMissing)
$settings = Get-Content (Join-Path $PSScriptRoot 'settings.json') -Raw | ConvertFrom-Json
if ($AzdEnvironment -ne 'parallel-test' -or -not $VerifyPublicAccess -or -not $VerifyOnlyIfStateMissing) { throw 'Incorrect cleanup contract.' }
if ($settings.SourceEnabled -and -not (Test-Path (Join-Path $PSScriptRoot 'source.finished'))) {
    throw 'Policy cleanup ran before foreground source finished.'
}
Set-Content (Join-Path $PSScriptRoot 'cleanup.finished') $PID
if ($settings.FailCleanup) { throw 'fixture policy cleanup failed' }
'@ | Set-Content -LiteralPath $cleanupScript
    $fixture = @{
        Directory = $directory; Runner = $runner; SourceEnabled = $SourceEnabled
        FailSource = [bool]$FailSource; FailStart = [bool]$FailStart; FailReceive = [bool]$FailReceive
        UsePolicyTag = [bool]$UsePolicyTag; Cleanup = $cleanupScript
        FailCredentialCleanup = [bool]$FailCredentialCleanup
        WebsiteEnabled = $WebsiteEnabled
        Jobs = [Collections.Generic.List[object]]::new()
    }

    function azd {
        $global:LASTEXITCODE = 0
        if (($args -join ' ') -ne 'env get-values --output json') { throw "Unexpected AZD command: $args" }
        return @{
            AZURE_ENV_NAME = 'parallel-test'
            LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION = $fixture.UsePolicyTag
            LAB04_SOURCE_VM_DEPLOY_WEBSITE = $fixture.WebsiteEnabled
        } | ConvertTo-Json
    }
    function Join-Path {
        param($Path, $ChildPath)
        if ($ChildPath -eq 'assets\scripts\Invoke-Lab04PostDeployment.ps1') { return $fixture.Runner }
        if ($ChildPath -eq 'assets\scripts\Restore-Lab04SqlPolicyTag.ps1') { return $fixture.Cleanup }
        return Microsoft.PowerShell.Management\Join-Path $Path $ChildPath
    }
    function Import-Module { param($Name, [switch]$Force) }
    function Clear-Lab04SourceVmCredentials {
        param($Values)
        Set-Content (Join-Path $fixture.Directory 'credentials.cleaned') $PID
        if ($fixture.FailCredentialCleanup) { throw 'fixture credential cleanup failed' }
    }
    function Get-Lab04SourceVmConfiguration {
        param($Values)
        Assert-True ($Values.LAB04_SOURCE_VM_DEPLOY_WEBSITE -eq $fixture.WebsiteEnabled) 'Website mode must be retained without changing target scheduling.'
        return @{ Enabled = $fixture.SourceEnabled }
    }
    function Invoke-Lab04SourceVm {
        param($Values)
        if (-not $fixture.SourceEnabled) { return }
        Set-Content (Join-Path $fixture.Directory 'source.started') $PID
        try {
            if (-not $fixture.FailStart) {
                $limit = [DateTime]::UtcNow.AddSeconds(30)
                while (-not (Test-Path (Join-Path $fixture.Directory 'target.started'))) {
                    if ([DateTime]::UtcNow -gt $limit) { throw 'Source never overlapped the target worker.' }
                    Start-Sleep -Milliseconds 50
                }
                Assert-True (-not (Test-Path (Join-Path $fixture.Directory 'target.finished'))) 'Target must still be active while source runs.'
            }
            if ($fixture.FailSource) { throw 'fixture source failed' }
        }
        finally { Set-Content (Join-Path $fixture.Directory 'source.finished') $PID }
    }
    function Start-Job {
        param($ScriptBlock, [object[]]$ArgumentList)
        Assert-True ($ArgumentList.Count -eq 3 -and $ArgumentList[0] -eq $root -and
            $ArgumentList[1] -eq $fixture.Runner -and $ArgumentList[2] -eq 'parallel-test') 'Target worker must receive only project path, target script path and environment name, never source credentials.'
        if ($fixture.FailStart) { throw 'fixture worker start failed' }
        $job = Microsoft.PowerShell.Core\Start-Job -ScriptBlock $ScriptBlock -ArgumentList $ArgumentList
        $fixture.Jobs.Add($job)
        return $job
    }
    function Receive-Job {
        [CmdletBinding()]
        param($Job, [switch]$Wait)
        if ($fixture.FailReceive) { throw 'fixture worker receive failed' }
        Microsoft.PowerShell.Core\Receive-Job -Job $Job -Wait:$Wait
    }

    $messages = [Collections.Generic.List[string]]::new()
    $failure = $null
    try {
        Push-Location $root
        try {
            & $hook *>&1 | ForEach-Object { $messages.Add("$_") }
        }
        catch { $failure = $_.Exception.Message }
        finally { Pop-Location }

        $expectedFailure = $FailSource -or $FailTarget -or $FailAccess -or $FailStart -or $FailReceive -or $FailCleanup -or $FailCredentialCleanup -or $FailNative -or $WriteTargetError
        Assert-True (($null -ne $failure) -eq $expectedFailure) "Unexpected result for ${Name}: $failure"
        if ($FailSource) { Assert-True ($failure -like '*Source VM deployment failed: fixture source failed*') 'Source failure must be retained.' }
        if ($FailTarget) { Assert-True ($failure -like '*Target setup failed:*fixture target failed*') "Worker failure must be retained: $failure" }
        if ($FailNative) {
            Assert-True ($failure -like '*Target setup failed:*fixture native stderr*' -and
                $failure -like '*exit code*7*') "A native nonzero exit must retain stderr and fail the target: $failure"
        }
        if ($WriteTargetError) { Assert-True ($failure -like '*Target setup failed:*fixture nonterminating target error*') 'Genuine PowerShell errors must still fail target setup.' }
        if ($NativeStderr -and -not $FailNative) {
            Assert-True ($messages.Contains('/ Running ..') -and $messages.Contains('fixture native stderr')) 'Successful native stderr must be replayed as readable output.'
        }
        if ($FailAccess) { Assert-True ($failure -like '*Participant access failed: fixture access failed*') 'Access failure must fail the hook.' }
        if ($FailStart) { Assert-True ($failure -like '*Target setup could not start:*fixture worker start failed*') 'Job startup failure must fail the hook.' }
        if ($FailReceive) { Assert-True ($failure -like '*Receiving target setup result failed:*fixture worker receive failed*') 'Job receive failure must fail the hook.' }
        if ($UsePolicyTag) {
            Assert-True (Test-Path (Join-Path $directory 'cleanup.finished')) 'Opted-in policy cleanup must run after success or failure, including source opt-out.'
        }
        if ($FailCleanup) { Assert-True ($failure -like '*fixture policy cleanup failed*') 'Cleanup failure must be retained alongside stage failures.' }
        Assert-True (Test-Path (Join-Path $directory 'credentials.cleaned')) 'Unused credential handoff cleanup must run after success, failure, and source opt-out.'
        if ($FailCredentialCleanup) { Assert-True ($failure -like '*Source credential cleanup failed: fixture credential cleanup failed*') 'Credential cleanup errors must not be reported as success or skip policy cleanup.' }

        if ($SourceEnabled) {
            Assert-True (Test-Path (Join-Path $directory 'source.finished')) 'Source must finish even when target setup fails.'
            if (-not $FailStart -and -not $FailReceive) {
                Assert-True (Test-Path (Join-Path $directory 'target.finished')) 'Target must finish even when the source fails.'
                Assert-True ($messages -contains 'fixture target stdout' -and
                    $messages -contains 'fixture target host output') 'Worker success/host output must be forwarded, including on failure.'
            }
            $expectAccess = -not ($FailTarget -or $FailStart -or $FailReceive -or $FailNative -or $WriteTargetError)
            Assert-True ((Test-Path (Join-Path $directory 'access.finished')) -eq $expectAccess) 'Access must run foreground only after successful target setup.'
            Assert-True ($messages.Contains('Post-provisioning and final cleanup/verification completed. GitHub/OIDC setup remains manual.') -eq
                (-not $expectedFailure)) 'Overall success must not be reported when any stage failed.'
        }
        else {
            Assert-True ($fixture.Jobs.Count -eq 0 -and
                (Test-Path (Join-Path $directory 'all.finished'))) 'Source opt-out must use the existing foreground target flow without a job.'
        }
        foreach ($job in $fixture.Jobs) {
            Assert-True (@(Get-Job | Where-Object InstanceId -EQ $job.InstanceId).Count -eq 0) 'The hook must remove every job it owns.'
        }
    }
    finally {
        foreach ($job in $fixture.Jobs) {
            if (@(Get-Job | Where-Object InstanceId -EQ $job.InstanceId).Count) {
                Stop-Job -Job $job
                Remove-Job -Job $job
            }
        }
    }
}

try {
    Invoke-ConcurrencyCase -Name success
    Invoke-ConcurrencyCase -Name native-stderr-success -NativeStderr
    Invoke-ConcurrencyCase -Name native-stderr-failure -FailNative
    Invoke-ConcurrencyCase -Name powershell-error -WriteTargetError
    Invoke-ConcurrencyCase -Name source-failure -FailSource
    Invoke-ConcurrencyCase -Name target-failure -FailTarget
    Invoke-ConcurrencyCase -Name both-failures -FailSource -FailTarget
    Invoke-ConcurrencyCase -Name access-failure -FailAccess
    Invoke-ConcurrencyCase -Name worker-start-failure -FailStart
    Invoke-ConcurrencyCase -Name worker-receive-failure -FailReceive
    Invoke-ConcurrencyCase -Name source-disabled -SourceEnabled $false
    Invoke-ConcurrencyCase -Name website-disabled -WebsiteEnabled $false
    Invoke-ConcurrencyCase -Name all-source-disabled -SourceEnabled $false -WebsiteEnabled $false
    Invoke-ConcurrencyCase -Name policy-cleanup-success -UsePolicyTag
    Invoke-ConcurrencyCase -Name policy-cleanup-target-failure -UsePolicyTag -FailTarget
    Invoke-ConcurrencyCase -Name policy-cleanup-combined-failure -UsePolicyTag -FailTarget -FailCleanup -FailCredentialCleanup
    Invoke-ConcurrencyCase -Name policy-cleanup-source-disabled -UsePolicyTag -SourceEnabled $false
    Invoke-ConcurrencyCase -Name credential-cleanup-failure -UsePolicyTag -FailCredentialCleanup
}
finally { Remove-Item -LiteralPath $scratch -Recurse -Force }

Write-Host 'Post-provision concurrency, independent failures, foreground access and job cleanup checks passed.'
