targetScope = 'subscription'

// Inert defaults allow azd to initialize without collecting internal parameters.
param deploy bool = false
param resourceGroupName string = 'singlevm-unregistered'
param location string = 'eastus2'
param environmentName string = ''
param keyVaultName string = ''
param vmSize string = 'Standard_D4s_v5'
param osDiskStorageAccountType string = 'StandardSSD_LRS'
param dataDiskStorageAccountType string = 'StandardSSD_LRS'
param sqlImageUrn string = 'MicrosoftSQLServer:sql2016sp3-ws2019:sqldev:latest'
param allowedSources array = []
param enableManagementRdp bool = false
param deployWebsite bool = true
param sqlAdminLogin string = 'labdbadmin'
param useTemporaryPolicyExemption bool = false
param resourceGroupTags object = {}

@secure()
param adminPassword string = ''

@secure()
param sqlAdminPassword string = ''

var tags = {
  workload: 'on-prem-modernization-lab'
  scenario: 'single-vm'
  'azd-env-name': environmentName
  'azd-project-name': 'on-prem-simulator-single-vm'
}

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = if (deploy) {
  name: resourceGroupName
  location: location
  tags: union(resourceGroupTags, tags)
}

module workload 'workload.bicep' = if (deploy) {
  name: 'single-vm'
  scope: resourceGroup(resourceGroupName)
  params: {
    location: location
    tags: tags
    vmSize: vmSize
    osDiskStorageAccountType: osDiskStorageAccountType
    dataDiskStorageAccountType: dataDiskStorageAccountType
    sqlImageUrn: sqlImageUrn
    allowedSources: allowedSources
    enableManagementRdp: enableManagementRdp
    deployWebsite: deployWebsite
    adminPassword: adminPassword
    sqlAdminLogin: sqlAdminLogin
    keyVaultName: keyVaultName
    sqlAdminPassword: sqlAdminPassword
    usePrivateEndpoints: useTemporaryPolicyExemption
  }
  dependsOn: [group]
}

output resources object = deploy ? workload!.outputs.resources : {}
