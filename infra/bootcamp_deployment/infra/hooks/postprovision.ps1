[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

$json = azd env get-values --output json
if ($LASTEXITCODE -ne 0) { throw 'Unable to read the active AZD environment values.' }
$values = ($json -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
if ([string]::IsNullOrWhiteSpace([string]$values['AZURE_ENV_NAME'])) {
    throw 'The active AZD environment did not return AZURE_ENV_NAME.'
}
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module (Join-Path $PSScriptRoot 'SourceVm.psm1') -Force
$postDeploymentScript = Join-Path $projectRoot 'assets\scripts\Invoke-Lab04PostDeployment.ps1'
$temporarySqlException = $false
if ($values.ContainsKey('LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION') -and
    -not [bool]::TryParse([string]$values['LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION'], [ref]$temporarySqlException)) {
    throw 'LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION must be true or false.'
}
function Invoke-Lab04PostProvision {
$configuration = Get-Lab04SourceVmConfiguration -Values $values
if (-not $configuration.Enabled) {
    Invoke-Lab04SourceVm -Values $values
    & $postDeploymentScript -AzdEnvironment $values['AZURE_ENV_NAME']
    return
}

$failures = [Collections.Generic.List[string]]::new()
$targetJob = $null
$targetSucceeded = $false
try {
    try {
        $targetJob = Start-Job -ScriptBlock {
            param($ProjectRoot, $ScriptPath, $EnvironmentName)
            Set-StrictMode -Version Latest
            $ErrorActionPreference = 'Stop'
            $PSNativeCommandUseErrorActionPreference = $true
            $global:LASTEXITCODE = 0
            Set-Location -LiteralPath $ProjectRoot
            & $ScriptPath -AzdEnvironment $EnvironmentName -Stage Target
            if (-not $? -or $LASTEXITCODE -ne 0) { throw 'Target setup returned an unsuccessful exit status.' }
        } -ArgumentList $projectRoot, $postDeploymentScript, $values['AZURE_ENV_NAME']
        Write-Host 'Target setup is running alongside source VM deployment. Target output will be replayed after the foreground source flow finishes.'
    }
    catch {
        $failures.Add("Target setup could not start: $($_.Exception.Message)")
        Write-Warning 'Target setup could not start; source VM deployment will still run.'
    }

    try { Invoke-Lab04SourceVm -Values $values }
    catch {
        $failures.Add("Source VM deployment failed: $($_.Exception.Message)")
        Write-Warning 'Source VM deployment failed; waiting for the independent target setup to finish.'
    }

    if ($null -ne $targetJob) {
        try {
            Write-Host '--- Target setup output ---'
            $targetErrors = @()
            $nativeStderrIds = @('NativeCommandError', 'NativeCommandErrorMessage')
            Receive-Job -Job $targetJob -Wait -ErrorAction Continue -ErrorVariable targetErrors 2>&1 |
                ForEach-Object {
                    if ($_ -is [Management.Automation.ErrorRecord]) {
                        if ($_.FullyQualifiedErrorId -in $nativeStderrIds) {
                            Write-Host ([string]$_.Exception.Message)
                        }
                        else { Write-Error -ErrorRecord $_ -ErrorAction Continue }
                    }
                    else { Write-Output $_ }
                }
            # Native stderr is also serialized as error records when the command succeeds.
            $targetFailureErrors = @($targetErrors | Where-Object { $_.FullyQualifiedErrorId -notin $nativeStderrIds })
            if ($targetJob.State -ne 'Completed' -or $targetFailureErrors.Count) {
                $details = @($targetErrors | ForEach-Object { $_.Exception.Message } | Select-Object -Unique)
                if (-not $details.Count) { $details = @("Worker ended in state '$($targetJob.State)'.") }
                $failures.Add("Target setup failed: $($details -join '; ')")
            }
            else { $targetSucceeded = $true }
        }
        catch { $failures.Add("Receiving target setup result failed: $($_.Exception.Message)") }
    }

    if ($targetSucceeded) {
        try {
            & $postDeploymentScript -AzdEnvironment $values['AZURE_ENV_NAME'] -Stage ParticipantAccess
        }
        catch { $failures.Add("Participant access failed: $($_.Exception.Message)") }
    }
}
finally {
    if ($null -ne $targetJob) {
        try {
            if ($targetJob.State -notin 'Completed', 'Failed', 'Stopped') { Stop-Job -Job $targetJob }
            Remove-Job -Job $targetJob
        }
        catch { $failures.Add("Target worker cleanup failed: $($_.Exception.Message)") }
    }
}

if ($failures.Count) {
    throw "Combined post-provisioning failed:`n- $($failures -join "`n- ")"
}
}

$postFailure = $null
$policyCleanupFailure = $null
$credentialCleanupFailure = $null
try { Invoke-Lab04PostProvision }
catch { $postFailure = $_ }
finally {
    try { Clear-Lab04SourceVmCredentials -Values $values }
    catch { $credentialCleanupFailure = $_ }
    if ($temporarySqlException) {
        try {
            & (Join-Path $projectRoot 'assets\scripts\Restore-Lab04SqlPolicyTag.ps1') `
                -AzdEnvironment $values['AZURE_ENV_NAME'] -VerifyPublicAccess -VerifyOnlyIfStateMissing
        }
        catch { $policyCleanupFailure = $_ }
    }
}
if ($postFailure -or $policyCleanupFailure -or $credentialCleanupFailure) {
    $messages = @()
    if ($postFailure) { $messages += $postFailure.Exception.Message }
    if ($policyCleanupFailure) { $messages += "SQL policy-tag cleanup/verification failed: $($policyCleanupFailure.Exception.Message)" }
    if ($credentialCleanupFailure) { $messages += "Source credential cleanup failed: $($credentialCleanupFailure.Exception.Message)" }
    throw ($messages -join [Environment]::NewLine)
}
Write-Host 'Post-provisioning and final cleanup/verification completed. GitHub/OIDC setup remains manual.'
