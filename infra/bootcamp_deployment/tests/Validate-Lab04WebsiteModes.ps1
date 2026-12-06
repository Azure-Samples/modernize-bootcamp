[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$source = Join-Path $root 'infra\single-vm'
$artifacts = Import-Module (Join-Path $source 'scripts\Lab.Artifacts.psm1') -Force -PassThru
$common = Import-Module (Join-Path $source 'scripts\SingleVm.Common.psm1') -Force -PassThru
$guest = Import-Module (Join-Path $source 'configuration\powershell\SingleVm.Configuration.psm1') -Force -PassThru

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
function New-TestZip {
    param([string]$Path, [hashtable]$Files)
    $zip = [IO.Compression.ZipFile]::Open($Path, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in $Files.GetEnumerator()) {
            $writer = [IO.StreamWriter]::new($zip.CreateEntry($file.Key).Open())
            try { $writer.Write($file.Value) } finally { $writer.Dispose() }
        }
    } finally { $zip.Dispose() }
}
function Get-TestZipEntries {
    param([string]$Path)
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try { @($zip.Entries | ForEach-Object { $_.FullName.Replace('\', '/') }) }
    finally { $zip.Dispose() }
}

$temp = Join-Path ([IO.Path]::GetTempPath()) "lab04-website-test-$([guid]::NewGuid().ToString('N'))"
New-Item $temp -ItemType Directory | Out-Null
try {
    $project = Join-Path $temp 'project'
    New-Item (Join-Path $project 'configuration') -ItemType Directory -Force | Out-Null
    'fixture configuration' | Set-Content (Join-Path $project 'configuration\bootstrap.ps1')
    $bacpac = Join-Path $temp 'source.bacpac'
    'SQL packaging fixture' | Set-Content $bacpac
    $files = @{
        'web.config'='<configuration />'
        'bin/LegacyWeb.dll'='assembly fixture'
        'bin/Microsoft.Web.Infrastructure.dll'='dependency fixture'
    }
    $package = Join-Path $temp 'LegacyWeb.zip'
    New-TestZip $package $files
    Assert-LabWebsitePackage $package
    $hash = (Get-FileHash $package).Hash
    & $artifacts {
        function script:Build-LabWebsitePackage { throw 'Unexpected local website build.' }
    }
    foreach ($attempt in 1, 2) {
        $scratch = Join-Path $temp "package-$attempt"
        $result = Build-LabArtifacts -ProjectRoot $project -ScratchRoot $scratch -BacpacPath $bacpac -WebsitePackagePath $package
        $entries = @(Get-TestZipEntries $result.LabArchive)
        Assert-True ($entries -contains 'artifacts/LegacyWeb.zip' -and
            $entries -contains 'artifacts/additional-database.bacpac' -and
            $entries -contains 'configuration/bootstrap.ps1') 'Prebuilt website packaging must retain both SQL and guest configuration.'
        Assert-True ((Get-FileHash $package).Hash -eq $hash) 'Repeated deployments must preserve the reusable input ZIP.'
    }
    $defaultPackage = Join-Path $project 'artifacts\LegacyWeb.zip'
    Copy-Item -LiteralPath $package -Destination $defaultPackage
    Push-Location $temp
    try {
        $result = Build-LabArtifacts -ProjectRoot $project -ScratchRoot (Join-Path $temp 'default-package') -BacpacPath $bacpac
        Assert-True ($result.WebArchive -eq $defaultPackage -and (Get-FileHash $defaultPackage).Hash -eq $hash) 'The project-relative default ZIP must be reused without rebuilding, regardless of the current directory.'
    } finally { Pop-Location }
    Assert-Throws {
        Build-LabArtifacts -ProjectRoot $project -ScratchRoot (Join-Path $temp 'missing-override') `
            -BacpacPath $bacpac -WebsitePackagePath (Join-Path $temp 'explicit-missing.zip')
    } 'Website package not found'
    $sqlOnly = Build-LabArtifacts -ProjectRoot $project -ScratchRoot (Join-Path $temp 'sql-only') `
        -BacpacPath $bacpac -DeployWebsite $false -WebsitePackagePath 'missing-and-ignored.zip'
    $entries = @(Get-TestZipEntries $sqlOnly.LabArchive)
    Assert-True ($entries -notcontains 'artifacts/LegacyWeb.zip' -and
        $entries -contains 'artifacts/additional-database.bacpac' -and
        $entries -contains 'artifacts/bacpac-import.json') 'SQL-only packaging must omit stale website artifacts without skipping the database.'
    Remove-Item -LiteralPath $defaultPackage
    Assert-Throws {
        Build-LabArtifacts -ProjectRoot $project -ScratchRoot (Join-Path $temp 'local-build') -BacpacPath $bacpac
    } 'Unexpected local website build'
    Assert-Throws { Assert-LabWebsitePackage (Join-Path $temp 'missing.zip') } 'not found'
    foreach ($invalid in @{
        'traversal.zip' = $files + @{ '../outside.txt'='bad' }
        'absolute.zip' = $files + @{ 'C:\outside.txt'='bad' }
        'alias.zip' = $files + @{ 'web.config.'='ambiguous' }
        'duplicate.zip' = $files + @{ 'bin\LegacyWeb.dll'='ambiguous' }
        'nested.zip' = @{ 'nested/web.config'='wrong root' }
    }.GetEnumerator()) {
        $invalidPath = Join-Path $temp $invalid.Key
        New-TestZip $invalidPath $invalid.Value
        Assert-Throws { Assert-LabWebsitePackage $invalidPath } 'Website ZIP'
    }
    if (-not $IsWindows) {
        Assert-Throws { Resolve-LabMsBuild } 'Supply WebsitePackagePath'
    }
    $private = Join-Path $temp 'private'
    New-SingleVmPrivateDirectory $private
    if ($IsWindows) {
        $acl = Get-Acl $private
        Assert-True ($acl.AreAccessRulesProtected -and $acl.Access.Count -eq 1) 'Windows scratch access must be protected and user-only.'
    } else {
        Assert-True ([IO.File]::GetUnixFileMode($private) -eq
            ([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute)) 'Unix scratch permissions must be exactly 0700.'
    }
    Assert-Throws { New-SingleVmPrivateDirectory $private } 'already exists'

    & $common {
        $script:mode = 'false'
        function script:Invoke-SingleVmAzure {
            param([string[]]$Arguments)
            switch ("$($Arguments[0]) $($Arguments[1])") {
                'storage account' { return [pscustomobject]@{ name='storage' } }
                'keyvault list' { return [pscustomobject]@{ name='vault' } }
                'vm list' {
                    $tags = if ($script:mode -eq 'legacy') { [pscustomobject]@{} } else { [pscustomobject]@{ 'singlevm-website-enabled'=$script:mode } }
                    return [pscustomobject]@{ name='app01'; tags=$tags }
                }
                'network public-ip' { return [pscustomobject]@{ ipAddress='203.0.113.10' } }
                default { throw "Unexpected fixture command: $Arguments" }
            }
        }
    }
    Assert-True (-not (Get-SingleVmResources fixture).deployWebsite) 'Persisted false website mode must not be coerced to true.'
    & $common { $script:mode = 'legacy' }
    Assert-True (Get-SingleVmResources fixture).deployWebsite 'Legacy deployments must retain the documented website-enabled compatibility mode.'
    & $common { $script:mode = 'not-a-boolean' }
    Assert-Throws { Get-SingleVmResources fixture } 'Invalid deployed'
    & $common { $script:mode = 'true' }
    Assert-True (Get-SingleVmResources fixture).deployWebsite 'Persisted enabled mode must be retained.'
    & $common {
        $script:guestCalls = 0
        $script:restarts = 0
        function script:Invoke-SingleVmAzure {
            param([string[]]$Arguments, [switch]$NoJson)
            switch ("$($Arguments[0]) $($Arguments[1])") {
                'vm get-instance-view' { return @{ power='PowerState/running'; ready=[DateTimeOffset]::UtcNow.AddSeconds(1).ToString('o') } }
                'vm restart' { $script:restarts++; return }
                'vm run-command' {
                    if ($Arguments -notcontains 'DeployWebsite=false') { throw 'Website mode was lost during guest bootstrap/restart.' }
                    $script:guestCalls++
                    $message = if ($script:guestCalls -eq 1) { 'SingleVm restart required.' } else { 'SingleVm Configure completed.' }
                    return @{ value=@([pscustomobject]@{ code='ComponentStatus/StdOut/succeeded'; message=$message }) }
                }
                default { throw "Unexpected guest fixture command: $Arguments" }
            }
        }
    }
    Invoke-SingleVmGuest -ResourceGroupName fixture -Resources @{ storageAccountName='storage'; keyVaultName='vault' } `
        -AllowedSources '203.0.113.10/32' -DeployWebsite $false -SqlAdminLogin labdbadmin
    Assert-True ((& $common { $script:guestCalls -eq 2 -and $script:restarts -eq 1 })) 'False must survive the bounded runtime-install restart.'

    & {
        $fixture = @{ Arguments=@{ ResourceGroupName='fixture' } }
        function Import-Module { param($Name, [switch]$Force) }
        function Get-SingleVmEnvironment { return $fixture.Arguments }
        function azd { throw 'WhatIf must not change AZD values.' }
        $savedMode = [Environment]::GetEnvironmentVariable('LAB_DEPLOY_WEBSITE')
        $savedPackage = [Environment]::GetEnvironmentVariable('LAB_WEBSITE_PACKAGE_PATH')
        try {
            $env:LAB_DEPLOY_WEBSITE='false'
            $env:LAB_WEBSITE_PACKAGE_PATH=$package
            & (Join-Path $source 'scripts\Invoke-AzdDeployment.ps1') -WhatIf
            Assert-True ($fixture.Arguments.DeployWebsite -eq $false -and
                $fixture.Arguments.WebsitePackagePath -eq $package) 'Standalone AZD must preserve typed false and the reusable package path.'
            $env:LAB_DEPLOY_WEBSITE='yes'
            Assert-Throws { & (Join-Path $source 'scripts\Invoke-AzdDeployment.ps1') -WhatIf } 'LAB_DEPLOY_WEBSITE must be true or false'
        } finally {
            [Environment]::SetEnvironmentVariable('LAB_DEPLOY_WEBSITE', $savedMode)
            [Environment]::SetEnvironmentVariable('LAB_WEBSITE_PACKAGE_PATH', $savedPackage)
        }
    }

    & {
        $fixture = @{ GuestMode=$null; GuestAction=$null }
        function Import-Module { param($Name, [switch]$Force) }
        function Assert-SingleVmGroup { param($ResourceGroupName, $EnvironmentName) return @{} }
        function Assert-SingleVmSources { param($Sources) }
        function Get-SingleVmResources { param($ResourceGroupName) return @{ deployWebsite=$false; storageAccountName='storage'; keyVaultName='vault' } }
        function Invoke-SingleVmGuest {
            param($ResourceGroupName, $Resources, $AllowedSources, $EnableManagementRdp, $SqlAdminLogin, $Action, $DeployWebsite)
            $fixture.GuestMode=$DeployWebsite
            $fixture.GuestAction=$Action
        }
        function Invoke-SingleVmAzure {
            param([string[]]$Arguments)
            switch ("$($Arguments[0]) $($Arguments[1])") {
                'network nsg' {
                    return @{
                        id='nsg'; securityRules=@(
                            @{ name='AllowedParticipants'; access='Allow'; direction='Inbound'; protocol='Tcp'; priority=100
                                sourcePortRange='*'; destinationAddressPrefix='*'; destinationPortRanges=@('1433'); sourceAddressPrefixes=@('203.0.113.10/32') }
                            @{ name='DenyOtherInbound'; access='Deny'; direction='Inbound'; protocol='*'; priority=200
                                sourceAddressPrefix='*'; destinationAddressPrefix='*'; destinationPortRange='*'; sourcePortRange='*' }
                        )
                    }
                }
                'storage account' { return @{ networkRuleSet=@{ defaultAction='Deny'; ipRules=@() }; allowBlobPublicAccess=$false; allowSharedKeyAccess=$false } }
                'keyvault show' { return @{ properties=@{ networkAcls=@{ defaultAction='Deny'; ipRules=@() } } } }
                'network vnet' { return @{ networkSecurityGroup=@{ id='nsg' } } }
                default { throw "Unexpected Test/Reset fixture command: $Arguments" }
            }
        }
        & (Join-Path $source 'scripts\Test-Lab.ps1') -ResourceGroupName fixture
        Assert-True ($fixture.GuestMode -eq $false -and $fixture.GuestAction -eq 'Test') 'Test must read persisted SQL-only mode and accept SQL-only NSG ports.'
        Assert-Throws { & (Join-Path $source 'scripts\Test-Lab.ps1') -ResourceGroupName fixture -DeployWebsite $true } 'Requested website mode differs'
        & (Join-Path $source 'scripts\Reset-Lab.ps1') -ResourceGroupName fixture -Confirm:$false
        Assert-True ($fixture.GuestMode -eq $false -and $fixture.GuestAction -eq 'Reset') 'Reset must infer persisted mode rather than re-enable the website.'
    }

    & $guest {
        $script:sqlInstalls = 0
        $script:webInstalls = 0
        function script:Install-SingleVmSqlWorkload {
            param($ContentRoot, $SqlAdminLogin, $SqlAdminPassword)
            if ($SqlAdminLogin -ne 'labdbadmin' -or -not $SqlAdminPassword) { throw 'SQL credentials were lost.' }
            $script:sqlInstalls++
        }
        function script:Install-SingleVmWebsite { param($ContentRoot) $script:webInstalls++ }
    }
    $password = ConvertTo-SecureString 'fixture-not-a-real-password' -AsPlainText -Force
    Install-SingleVmWorkload -ContentRoot fixture -SqlAdminLogin labdbadmin -SqlAdminPassword $password -DeployWebsite $false
    Assert-True ((& $guest { $script:sqlInstalls -eq 1 -and $script:webInstalls -eq 0 })) 'SQL-only guest setup must retain SQL credentials/import and skip IIS.'
    Install-SingleVmWorkload -ContentRoot fixture -SqlAdminLogin labdbadmin -SqlAdminPassword $password
    Assert-True ((& $guest { $script:sqlInstalls -eq 2 -and $script:webInstalls -eq 1 })) 'The default guest mode must still deploy both workloads.'
    & $guest {
        $script:state = @{ Site='Started'; Pool='Started'; SiteAuto=$true; PoolAuto=$true }
        function script:Get-Module { param([switch]$ListAvailable, $Name) return 'IIS fixture' }
        function script:Import-Module { param($Name) }
        function script:Test-Path { param($Path) return $true }
        function script:Set-ItemProperty {
            param($Path, $Name, $Value)
            if ($Name -eq 'serverAutoStart') { $script:state.SiteAuto=$Value }
            elseif ($Name -eq 'autoStart') { $script:state.PoolAuto=$Value }
            else { throw "Unexpected IIS change: $Name" }
        }
        function script:Get-Website { param($Name) return @{ State=$script:state.Site } }
        function script:Get-WebAppPoolState { param($Name) return @{ Value=$script:state.Pool } }
        function script:Stop-Website { param($Name) $script:state.Site='Stopped' }
        function script:Start-Website { param($Name) $script:state.Site='Started' }
        function script:Stop-WebAppPool { param($Name) $script:state.Pool='Stopped' }
        function script:Start-WebAppPool { param($Name) $script:state.Pool='Started' }
        function script:Start-Service { param($Name) }
        function script:Remove-Item { throw 'Disabling a website must not delete files.' }
    }
    Set-SingleVmWebsiteState -Enabled $false
    Assert-True ((& $guest { $script:state.Site -eq 'Stopped' -and $script:state.Pool -eq 'Stopped' -and
        -not $script:state.SiteAuto -and -not $script:state.PoolAuto })) 'Disabling must stop both managed IIS objects and prevent reboot autostart without deleting files.'
    Set-SingleVmWebsiteState -Enabled $true
    Assert-True ((& $guest { $script:state.Site -eq 'Started' -and $script:state.Pool -eq 'Started' -and
        $script:state.SiteAuto -and $script:state.PoolAuto })) 'Re-enabling must restart the preserved website and app pool.'
    & $guest {
        $script:ports = @()
        $script:removedHttp = $false
        function script:Set-NetFirewallProfile { param($Profile, $Enabled, $DefaultInboundAction) }
        function script:Get-NetFirewallRule {
            param($PolicyStore, $Direction, $Enabled, $Action, $Name, $ErrorAction)
            return [pscustomobject]@{ Name='SingleVm-80' }
        }
        function script:Disable-NetFirewallRule {
            param([Parameter(ValueFromPipeline)]$InputObject)
            process {}
        }
        function script:Remove-NetFirewallRule {
            param([Parameter(ValueFromPipeline)]$InputObject)
            process { if ($InputObject.Name -eq 'SingleVm-80') { $script:removedHttp=$true } }
        }
        function script:New-NetFirewallRule {
            param($Name, $DisplayName, $Direction, $Action, $Protocol, $LocalPort, $RemoteAddress)
            if (($RemoteAddress -join ',') -ne '203.0.113.10/32') { throw 'Firewall sources were broadened.' }
            $script:ports += $LocalPort
        }
        function script:Set-ItemProperty { param($Path, $Name, $Value) }
    }
    Set-SingleVmIngress -AllowedSources '203.0.113.10/32' -DeployWebsite $false
    Assert-True ((& $guest { $script:removedHttp -and ($script:ports -join ',') -eq '1433' })) 'SQL-only ingress must remove existing HTTP and recreate only exact-source SQL access.'
    & $guest { $script:ports=@() }
    Set-SingleVmIngress -AllowedSources '203.0.113.10/32' -DeployWebsite $true
    Assert-True ((& $guest { ($script:ports | Sort-Object) -join ',' -eq '80,1433' })) 'Re-enabling must restore exactly SQL and HTTP, without RDP.'

    & {
        $fixture = @{ Services=@(); Workload=$null; Ingress=$null; Tested=$null; WebsiteState=$null }
        function Import-Module { param($Name, [switch]$Force) }
        function Install-SingleVmDotNet { return $false }
        function Install-SingleVmWorkload {
            param($ContentRoot, $SqlAdminLogin, $SqlAdminPassword, $DeployWebsite)
            $fixture.Workload=$DeployWebsite
        }
        function Set-SingleVmWebsiteState { param($Enabled) $fixture.WebsiteState=$Enabled }
        function Set-SingleVmIngress { param($AllowedSources, $EnableManagementRdp, $DeployWebsite) $fixture.Ingress=$DeployWebsite }
        function Test-SingleVmWorkload { param($AllowedSources, $EnableManagementRdp, $SqlAdminLogin, $SqlAdminPassword, $DeployWebsite) $fixture.Tested=$DeployWebsite }
        function Restart-Service { param($Name, [switch]$Force) $fixture.Services += $Name }
        $scriptPath = Join-Path $source 'configuration\powershell\Invoke-SingleVmConfiguration.ps1'
        & $scriptPath -ContentRoot fixture -AllowedSources '203.0.113.10/32' -DeployWebsite $false -SqlAdminPassword $password
        Assert-True ($fixture.Workload -eq $false -and $fixture.Ingress -eq $false -and
            $fixture.Tested -eq $false -and $fixture.WebsiteState -eq $false) 'Configure must propagate SQL-only mode through guest workload, ingress and checks.'
        & $scriptPath -ContentRoot fixture -AllowedSources '203.0.113.10/32' -DeployWebsite $false -Action Reset -SqlAdminPassword $password
        Assert-True (($fixture.Services -join ',') -eq 'MSSQLSERVER') 'SQL-only Reset must never restart IIS.'
        $fixture.Services=@()
        & $scriptPath -ContentRoot fixture -AllowedSources '203.0.113.10/32' -DeployWebsite $true -Action Reset -SqlAdminPassword $password
        Assert-True (($fixture.Services -join ',') -eq 'MSSQLSERVER,W3SVC' -and
            $fixture.WebsiteState -eq $true) 'Website-enabled Reset must retain existing SQL/IIS restart behavior.'
    }
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
Write-Host 'Website ZIP reuse/validation, SQL-only packaging, private scratch, deployed mode, guest toggles and reset checks passed.'
