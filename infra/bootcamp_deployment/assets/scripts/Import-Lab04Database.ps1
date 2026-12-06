[CmdletBinding(DefaultParameterSetName = 'Azd')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Azd')]
    [ValidateNotNullOrEmpty()][string]$AzdEnvironment,
    [Parameter(Mandatory, ParameterSetName = 'Arm')]
    [ValidatePattern('^[a-zA-Z0-9._()\-]{1,64}$')][string]$DeploymentName,
    [string]$BacpacPath,
    [ValidateLength(1, 128)]
    [ValidatePattern('^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$')][string]$DatabaseName = 'eshop_ai',
    [switch]$ReplaceExistingDatabase,
    [switch]$UsePrivateNetwork,
    [switch]$UseTemporaryPolicyExemption,
    [string]$SqlPublicIpAddress
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
. (Join-Path $PSScriptRoot 'Lab04DatabaseImport.ps1')
. (Join-Path $PSScriptRoot 'Lab04Hyperscale.ps1')
. (Join-Path $PSScriptRoot 'Lab04SqlPublicAccess.ps1')

if ($PSCmdlet.ParameterSetName -eq 'Arm') {
    $deployment = az deployment sub show --name $DeploymentName --output json | ConvertFrom-Json
    if ($deployment.properties.provisioningState -ne 'Succeeded') { throw 'The selected ARM deployment must have succeeded.' }
    $values = @{}
    foreach ($output in $deployment.properties.outputs.PSObject.Properties) { $values[$output.Name] = $output.Value.value }
    $values.AZURE_ENV_NAME = $deployment.properties.parameters.environmentName.value
    $values.AZURE_SUBSCRIPTION_ID = ($deployment.id -split '/')[2]
}
else {
    $values = azd env get-values --environment $AzdEnvironment --output json | ConvertFrom-Json -AsHashtable
}
if (-not $PSBoundParameters.ContainsKey('SqlPublicIpAddress') -and $values.ContainsKey('LAB04_SQL_PUBLIC_IP_ADDRESS')) {
    $SqlPublicIpAddress = [string]$values['LAB04_SQL_PUBLIC_IP_ADDRESS']
}
$explicitSqlIp = -not [string]::IsNullOrWhiteSpace($SqlPublicIpAddress)
if ($explicitSqlIp) {
    $SqlPublicIpAddress = $SqlPublicIpAddress.Trim()
    Assert-Lab04ParticipantIPv4 $SqlPublicIpAddress
}
foreach ($key in 'AZURE_ENV_NAME', 'LAB04_DATABASE_MODE', 'LAB04_DATABASE_RESOURCE_GROUP',
    'LAB04_DATABASE_SERVER_NAME', 'LAB04_DATABASE_FQDN', 'LAB04_SECONDARY_RESOURCE_GROUP',
    'LAB05_RETAIL_DATABASE_NAME', 'LAB06_CONTAINER_APP_NAME', 'LAB06_RUNTIME_IDENTITY_CLIENT_ID') {
    if ([string]::IsNullOrWhiteSpace([string]$values[$key])) { throw "Missing deployment output '$key'." }
}
if ($values.LAB04_DATABASE_MODE -ne 'azureSql') { throw 'Only fresh Azure SQL Hyperscale deployments are supported.' }
$privateImport = $UsePrivateNetwork.IsPresent
if (-not $PSBoundParameters.ContainsKey('UsePrivateNetwork') -and
    $values.ContainsKey('LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK')) {
    if (-not [bool]::TryParse([string]$values.LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK, [ref]$privateImport)) {
        throw 'LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK must be true or false.'
    }
}
$temporaryPolicyExemption = $UseTemporaryPolicyExemption.IsPresent
if (-not $PSBoundParameters.ContainsKey('UseTemporaryPolicyExemption') -and
    $values.ContainsKey('LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION')) {
    if (-not [bool]::TryParse([string]$values.LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION, [ref]$temporaryPolicyExemption)) {
        throw 'LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION must be true or false.'
    }
}
if ($temporaryPolicyExemption) {
    if ($privateImport) { throw 'Private import and temporary policy exemption cannot be enabled together.' }
    if ($values.ContainsKey('LAB04_ENABLE_SQL_PARTICIPANT_ACCESS')) {
        $participantAccess = $false
        if (-not [bool]::TryParse([string]$values.LAB04_ENABLE_SQL_PARTICIPANT_ACCESS, [ref]$participantAccess)) {
            throw 'LAB04_ENABLE_SQL_PARTICIPANT_ACCESS must be true or false.'
        }
        if ($participantAccess) { throw 'Temporary policy exemption is import-only. Set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS=false.' }
    }
}
$persistentPublicAccess = Test-Lab04PersistentSqlAccess -Values $values
if ($persistentPublicAccess -and ($privateImport -or $temporaryPolicyExemption)) {
    throw 'Deployment-IP-only public access cannot be combined with private import or temporary policy exemption.'
}
$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
if (-not $BacpacPath) { $BacpacPath = Join-Path $projectRoot '..\..\data\eshop.bacpac' }
$BacpacPath = (Resolve-Path -LiteralPath $BacpacPath).Path
$hash = (Get-FileHash -LiteralPath $BacpacPath -Algorithm SHA256).Hash
$group = [string]$values.LAB04_DATABASE_RESOURCE_GROUP
$server = [string]$values.LAB04_DATABASE_SERVER_NAME
$persistentAccessArguments = $null
if ($persistentPublicAccess) {
    foreach ($key in 'AZURE_SUBSCRIPTION_ID', 'LAB04_SQL_DEPLOYMENT_IP_ADDRESS') {
        if ([string]::IsNullOrWhiteSpace([string]$values[$key])) { throw "Missing '$key'. Rerun provisioning before public SQL import." }
    }
    $persistentAccessArguments = @{
        SubscriptionId = [string]$values.AZURE_SUBSCRIPTION_ID
        ResourceGroupName = $group
        ServerName = $server
        ServerFqdn = [string]$values.LAB04_DATABASE_FQDN
        IpAddress = [string]$values.LAB04_SQL_DEPLOYMENT_IP_ADDRESS
        UseExplicitIpAddress = $explicitSqlIp
    }
    if ($explicitSqlIp -and $SqlPublicIpAddress -ne $persistentAccessArguments.IpAddress) {
        throw 'LAB04_SQL_PUBLIC_IP_ADDRESS differs from the provisioned /32. Rerun provisioning to update the managed firewall rule.'
    }
    Assert-Lab04PersistentSqlConnection @persistentAccessArguments
}
$databases = @(az sql db list --resource-group $group --server $server --output json | ConvertFrom-Json)
$existing = @($databases | Where-Object name -EQ $DatabaseName)
if ($existing.Count -and $ReplaceExistingDatabase) {
    Write-Warning "Explicit recovery: deleting '$DatabaseName' and ALL its data before reimport."
    az sql db delete --resource-group $group --server $server --name $DatabaseName --yes --output none
    $remaining = @($existing)
    for ($attempt = 0; $attempt -lt 40; $attempt++) {
        $remaining = @(az sql db list --resource-group $group --server $server --output json |
            ConvertFrom-Json | Where-Object name -EQ $DatabaseName)
        if (-not $remaining.Count) { break }
        Start-Sleep -Seconds 15
    }
    if ($remaining.Count) { throw "Database '$DatabaseName' deletion did not complete. Import was not started." }
    $existing = @()
}
if ($existing.Count) {
    Assert-Lab04HyperscaleDatabase $existing[0]
    $tags = $existing[0].PSObject.Properties['tags']
    $tag = if ($tags -and $tags.Value) { $tags.Value.PSObject.Properties['Lab04BacpacSha256'] } else { $null }
    if (-not $tag -or $tag.Value -ne $hash) {
        throw "Existing '$DatabaseName' has no matching successful import marker. It may be empty, partial, or from another BACPAC. Preserve it for diagnosis; use a fresh environment or explicitly request -ReplaceExistingDatabase only after reviewing its data."
    }
}
else {
    $sqlPackage = Resolve-Lab04SqlPackage -ProjectRoot $projectRoot
    $createdRule = $false
    $restoreNetwork = $false
    $policyExemptionActivated = $false
    if (-not $privateImport -and -not $persistentPublicAccess) {
        $ip = Get-Lab04DeploymentPublicIPv4 -IpAddress $SqlPublicIpAddress
        $account = az account show --output json | ConvertFrom-Json
        $rule = New-Lab04DatabaseImportRuleName -SubscriptionId $account.id -EnvironmentName $values.AZURE_ENV_NAME -DatabaseMode azureSql
        $serverState = az sql server show --resource-group $group --name $server --output json | ConvertFrom-Json
        $restoreNetwork = $serverState.publicNetworkAccess -eq 'Disabled'
        if ($temporaryPolicyExemption) {
            if (-not $restoreNetwork) { throw 'Temporary policy exemption requires an initially Disabled SQL public endpoint.' }
            $rules = @(az sql server firewall-rule list --resource-group $group --server $server --output json | ConvertFrom-Json)
            if (@($rules | Where-Object { $_.startIpAddress -ne $ip -or $_.endIpAddress -ne $ip }).Count) {
                throw 'Existing SQL firewall rules allow addresses other than the deployment machine /32. Refusing to enable public access; review those rules with an administrator.'
            }
            $previousPolicyTag = Get-Lab04SecurityControlTag -SubscriptionId $account.id -ResourceGroupName $group
            $policyGroupId = "/subscriptions/$($account.id)/resourceGroups/$group"
        }
    }
    elseif ($privateImport) {
        Write-Host 'Using existing private SQL connectivity. Public network access and firewall rules will not be changed.'
    }
    $failure = $null
    $cleanup = [Collections.Generic.List[string]]::new()
    $exportDirectory = Join-Path ([IO.Path]::GetTempPath()) "lab04-verify-$([guid]::NewGuid().ToString('N'))"
    $null = New-Item -ItemType Directory -Path $exportDirectory
    try {
        if ($IsWindows) {
            $acl = [Security.AccessControl.DirectorySecurity]::new()
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new(
                [Security.Principal.WindowsIdentity]::GetCurrent().User, 'FullControl',
                'ContainerInherit,ObjectInherit', 'None', 'Allow'))
            $acl.SetAccessRuleProtection($true, $false)
            Set-Acl -LiteralPath $exportDirectory -AclObject $acl
        }
        else {
            [IO.File]::SetUnixFileMode($exportDirectory, [IO.UnixFileMode]::UserRead -bor
                [IO.UnixFileMode]::UserWrite -bor [IO.UnixFileMode]::UserExecute)
        }
    }
    catch {
        Remove-Item -LiteralPath $exportDirectory -Force
        throw
    }
    $exportPath = Join-Path $exportDirectory 'verification.bacpac'
    try {
        if ($temporaryPolicyExemption) {
            Write-Warning 'Applying approved temporary SecurityControl=Ignore to the SQL resource group. This may exempt other resources in that group. Public SQL access will allow only the deployment machine /32 and will be disabled during cleanup.'
            $policyExemptionActivated = $true
            az tag update --resource-id $policyGroupId --operation Merge --tags "$($previousPolicyTag.Name)=Ignore" --output none
            $actualTag = Get-Lab04SecurityControlTag -SubscriptionId $account.id -ResourceGroupName $group
            if (-not $actualTag.Exists -or $actualTag.Value -cne 'Ignore') {
                throw 'Temporary SecurityControl=Ignore tag was not confirmed. Public access was not enabled.'
            }
        }
        if (-not $privateImport -and -not $persistentPublicAccess) {
            if ($restoreNetwork) {
                az sql server update --resource-group $group --name $server --enable-public-network true --output none
            }
            $state = az sql server show --resource-group $group --name $server --query publicNetworkAccess --output tsv
            if ($state -ne 'Enabled') {
                throw "SQL server '$server' public network access is '$state', not Enabled. Azure Policy may enforce private-only access even when update succeeds. No import firewall rule was created. Use -UsePrivateNetwork (or LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK=true) from a machine with private-endpoint connectivity and DNS, or ask your administrator about an approved policy exception."
            }
            if ($temporaryPolicyExemption) {
                $rules = @(az sql server firewall-rule list --resource-group $group --server $server --output json | ConvertFrom-Json)
                if (@($rules | Where-Object { $_.startIpAddress -ne $ip -or $_.endIpAddress -ne $ip }).Count) {
                    throw 'SQL firewall rules changed during setup and no longer restrict access to the deployment machine /32.'
                }
            }
            az sql server firewall-rule create --resource-group $group --server $server --name $rule `
                --start-ip-address $ip --end-ip-address $ip --output none
            $createdRule = $true
        }
        $token = az account get-access-token --resource 'https://database.windows.net/' --query accessToken --output tsv
        if (-not $token) { throw 'No Azure SQL access token was returned.' }
        $sqlPackageArguments = @(
            '/Action:Import', "/SourceFile:$BacpacPath"
            "/TargetServerName:$($values.LAB04_DATABASE_FQDN)"
            "/TargetDatabaseName:$DatabaseName", "/AccessToken:$token"
            '/TargetEncryptConnection:True', '/TargetTrustServerCertificate:False'
            '/p:DatabaseEdition=Hyperscale', '/p:DatabaseServiceObjective=HS_Gen5_2'
        )
        & $sqlPackage @sqlPackageArguments
        if ($LASTEXITCODE -ne 0) { throw "SqlPackage import failed with exit code $LASTEXITCODE. The database is preserved for diagnosis." }
        az sql db update --resource-group $group --server $server --name $DatabaseName --ha-replicas 0 --output none
        $imported = az sql db show --resource-group $group --server $server --name $DatabaseName --output json | ConvertFrom-Json
        Assert-Lab04HyperscaleDatabase $imported
        $token = az account get-access-token --resource 'https://database.windows.net/' --query accessToken --output tsv
        if (-not $token) { throw 'No Azure SQL access token was returned for import verification.' }
        & $sqlPackage /Action:Export "/SourceServerName:$($values.LAB04_DATABASE_FQDN)" `
            "/SourceDatabaseName:$DatabaseName" "/AccessToken:$token" "/TargetFile:$exportPath" `
            /SourceEncryptConnection:True /SourceTrustServerCertificate:False
        if ($LASTEXITCODE -ne 0) { throw 'Post-import data verification export failed; success marker was not written.' }
        Assert-Lab04BacpacData -SourcePath $BacpacPath -ExportPath $exportPath
    }
    catch { $failure = $_ }
    finally {
        $token = $null
        if ($createdRule) {
            try { az sql server firewall-rule delete --resource-group $group --server $server --name $rule --output none }
            catch { $cleanup.Add("Removing temporary import rule failed: $($_.Exception.Message)") }
        }
        if ($restoreNetwork) {
            try {
                az sql server update --resource-group $group --name $server --enable-public-network false --output none
                $state = az sql server show --resource-group $group --name $server --query publicNetworkAccess --output tsv
                if ($state -ne 'Disabled') { throw 'Disabled public network state was not restored.' }
            }
            catch { $cleanup.Add("Restoring public network access failed: $($_.Exception.Message)") }
        }
        if ($policyExemptionActivated) {
            try {
                $actualTag = Get-Lab04SecurityControlTag -SubscriptionId $account.id -ResourceGroupName $group
                $alreadyRestored = $actualTag.Exists -eq $previousPolicyTag.Exists -and
                    $actualTag.Value -ceq $previousPolicyTag.Value
                if (-not $alreadyRestored) {
                    if (-not $actualTag.Exists -or $actualTag.Value -cne 'Ignore') {
                        throw 'SecurityControl changed during import. Refusing to overwrite a concurrent tag change; ask an administrator to review the original tag.'
                    }
                    $operation = if ($previousPolicyTag.Exists) { 'Merge' } else { 'Delete' }
                    $tag = if ($previousPolicyTag.Exists) {
                        "$($previousPolicyTag.Name)=$($previousPolicyTag.Value)"
                    } else { 'SecurityControl=Ignore' }
                    az tag update --resource-id $policyGroupId --operation $operation --tags $tag --output none
                }
                $actualTag = Get-Lab04SecurityControlTag -SubscriptionId $account.id -ResourceGroupName $group
                if ($actualTag.Exists -ne $previousPolicyTag.Exists -or $actualTag.Value -cne $previousPolicyTag.Value) {
                    throw 'The original SecurityControl tag was not restored.'
                }
            }
            catch { $cleanup.Add("Restoring the SecurityControl tag failed: $($_.Exception.Message)") }
        }
        try {
            if (Test-Path -LiteralPath $exportPath) { Remove-Item -LiteralPath $exportPath -Force }
            Remove-Item -LiteralPath $exportDirectory -Force
        }
        catch { $cleanup.Add("Removing temporary verification export failed: $($_.Exception.Message)") }
    }
    if ($failure -or $cleanup.Count) {
        $messages = @($cleanup)
        if ($failure) { $messages = @($failure.Exception.Message) + $messages }
        throw ($messages -join [Environment]::NewLine)
    }
    if ($persistentPublicAccess) { Assert-Lab04PersistentSqlConnection @persistentAccessArguments }
    az tag update --resource-id $imported.id --operation Merge --tags "Lab04BacpacSha256=$hash" --output none
}
Set-Lab04ContainerAppDatabaseConfiguration -Values $values
Write-Host "Hyperscale $DatabaseName import verified. Retail eshop is created by the migration labs and requires database-user grants before app use."
