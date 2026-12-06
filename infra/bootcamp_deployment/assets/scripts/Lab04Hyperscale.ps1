Set-StrictMode -Version Latest

function Test-Lab04FreshHyperscaleEnvironment {
    param([Parameter(Mandatory)][string]$EnvironmentName)
    $resources = @(az resource list --tag "azd-env-name=$EnvironmentName" --output json | ConvertFrom-Json)
    if (@($resources | Where-Object type -EQ 'Microsoft.Sql/managedInstances').Count) {
        throw 'This environment contains SQL MI. Use a fresh Hyperscale environment; no data migration or deletion is performed.'
    }
    foreach ($server in @($resources | Where-Object type -EQ 'Microsoft.Sql/servers')) {
        $databases = @(az sql db list --resource-group $server.resourceGroup --server $server.name --output json | ConvertFrom-Json)
        foreach ($database in @($databases | Where-Object name -EQ 'eshop_ai')) {
            Assert-Lab04HyperscaleDatabase $database
        }
    }
}

function Assert-Lab04HyperscaleDatabase {
    param([Parameter(Mandatory)][object]$Database)
    if ($Database.sku.tier -ne 'Hyperscale' -or
        $Database.currentServiceObjectiveName -ne 'HS_Gen5_2' -or
        $Database.status -ne 'Online' -or
        $Database.highAvailabilityReplicaCount -ne 0) {
        throw "Database '$($Database.name)' must be Online on Hyperscale HS_Gen5_2 with zero HA replicas. Current service objective: $($Database.currentServiceObjectiveName)."
    }
}

function Assert-Lab04BacpacData {
    param([string]$SourcePath, [string]$ExportPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $source = [IO.Compression.ZipFile]::OpenRead($SourcePath)
    try {
        $export = [IO.Compression.ZipFile]::OpenRead($ExportPath)
        try {
            $sourceTables = @($source.Entries | Where-Object { $_.FullName -match '^Data/.+/[^/]+\.BCP$' -and $_.Length -gt 0 } |
                ForEach-Object { ($_.FullName -split '/')[1] } | Sort-Object -Unique)
            $exportTables = @($export.Entries | Where-Object { $_.FullName -match '^Data/.+/[^/]+\.BCP$' -and $_.Length -gt 0 } |
                ForEach-Object { ($_.FullName -split '/')[1] } | Sort-Object -Unique)
            if (-not $sourceTables.Count -or (Compare-Object $sourceTables $exportTables)) {
                throw 'BACPAC data verification failed: populated table data does not match the source table set.'
            }
        }
        finally { $export.Dispose() }
    }
    finally { $source.Dispose() }
}

function Set-Lab04ContainerAppDatabaseConfiguration {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Values)
    $client = [string]$Values.LAB06_RUNTIME_IDENTITY_CLIENT_ID
    $connection = "Server=tcp:$($Values.LAB04_DATABASE_FQDN),1433;Initial Catalog=eshop;User Id=$client;Authentication=Active Directory Managed Identity;Encrypt=True;TrustServerCertificate=False;Connection Timeout=30;"
    az containerapp update --resource-group $Values.LAB04_SECONDARY_RESOURCE_GROUP --name $Values.LAB06_CONTAINER_APP_NAME `
        --set-env-vars "AZURE_CLIENT_ID=$client" "ConnectionStrings__StoreDbContext=$connection" --output none
    $settings = az containerapp show --resource-group $Values.LAB04_SECONDARY_RESOURCE_GROUP --name $Values.LAB06_CONTAINER_APP_NAME `
        --query 'properties.template.containers[0].env' --output json | ConvertFrom-Json
    if (@($settings | Where-Object { $_.name -eq 'AZURE_CLIENT_ID' -and $_.value -eq $client }).Count -ne 1 -or
        @($settings | Where-Object { $_.name -eq 'ConnectionStrings__StoreDbContext' -and $_.value -eq $connection }).Count -ne 1) {
        throw 'Container App database configuration verification failed.'
    }
}
