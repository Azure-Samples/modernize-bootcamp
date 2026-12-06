param location string
param tags object
param vmSize string
param osDiskStorageAccountType string = 'StandardSSD_LRS'
param dataDiskStorageAccountType string = 'StandardSSD_LRS'
param sqlImageUrn string
param allowedSources array
param enableManagementRdp bool
param deployWebsite bool = true
param sqlAdminLogin string
@minLength(3)
@maxLength(24)
param keyVaultName string
param usePrivateEndpoints bool = false

@secure()
param adminPassword string

@secure()
param sqlAdminPassword string

var suffix = uniqueString(resourceGroup().id)
var image = split(sqlImageUrn, ':')
var inboundPorts = concat(deployWebsite ? ['80'] : [], ['1433'], enableManagementRdp ? ['3389'] : [])

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-singlevm'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowedParticipants'
        properties: {
          priority: 100
          access: 'Allow'
          direction: 'Inbound'
          protocol: 'Tcp'
          sourceAddressPrefixes: allowedSources
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRanges: inboundPorts
        }
      }
      {
        name: 'DenyOtherInbound'
        properties: {
          priority: 200
          access: 'Deny'
          direction: 'Inbound'
          protocol: '*'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-singlevm'
  location: location
  tags: tags
  properties: {
    addressSpace: { addressPrefixes: ['10.60.0.0/16'] }
    subnets: [
      {
        name: 'workload'
        properties: {
          addressPrefix: '10.60.1.0/24'
          networkSecurityGroup: { id: nsg.id }
          privateEndpointNetworkPolicies: 'Disabled'
          serviceEndpoints: [
            { service: 'Microsoft.Storage', locations: [location] }
            { service: 'Microsoft.KeyVault', locations: ['*'] }
          ]
        }
      }
    ]
  }
}
var subnetId = '${vnet.id}/subnets/workload'

resource publicIp 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-singlevm'
  location: location
  tags: tags
  sku: { name: 'Standard' }
  properties: { publicIPAllocationMethod: 'Static' }
}

resource nic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: 'nic-app01'
  location: location
  tags: tags
  properties: {
    ipConfigurations: [
      {
        name: 'primary'
        properties: {
          subnet: { id: subnetId }
          privateIPAllocationMethod: 'Static'
          privateIPAddress: '10.60.1.4'
          publicIPAddress: { id: publicIp.id }
        }
      }
    ]
  }
}

resource vm 'Microsoft.Compute/virtualMachines@2024-07-01' = {
  name: 'app01'
  location: location
  tags: union(tags, {
    'singlevm-website-enabled': string(deployWebsite)
  })
  identity: { type: 'SystemAssigned' }
  properties: {
    hardwareProfile: { vmSize: vmSize }
    osProfile: {
      computerName: 'app01'
      // Bootstrap deliberately uses this fixed local administrator identity.
      #disable-next-line adminusername-should-not-be-literal
      adminUsername: 'labadmin'
      adminPassword: adminPassword
      windowsConfiguration: {
        provisionVMAgent: true
        enableAutomaticUpdates: true
      }
    }
    storageProfile: {
      imageReference: {
        publisher: image[0]
        offer: image[1]
        sku: image[2]
        version: image[3]
      }
      osDisk: {
        createOption: 'FromImage'
        managedDisk: { storageAccountType: osDiskStorageAccountType }
      }
      dataDisks: [
        {
          lun: 0
          diskSizeGB: 128
          createOption: 'Empty'
          managedDisk: { storageAccountType: dataDiskStorageAccountType }
        }
      ]
    }
    networkProfile: { networkInterfaces: [{ id: nic.id }] }
    diagnosticsProfile: { bootDiagnostics: { enabled: true } }
  }
}

resource storage 'Microsoft.Storage/storageAccounts@2023-05-01' = {
  name: 'stsv${suffix}'
  location: location
  tags: tags
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
      ipRules: [for source in allowedSources: { action: 'Allow', value: split(source, '/')[0] }]
      virtualNetworkRules: [{ id: subnetId, action: 'Allow' }]
    }
  }
}
resource blob 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = {
  parent: storage
  name: 'default'
}
resource artifacts 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = {
  parent: blob
  name: 'artifacts'
  properties: { publicAccess: 'None' }
}
resource reader 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storage.id, vm.id, 'blob-reader')
  scope: storage
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '2a2b9908-6ea1-4ae2-8e65-a410df84e7d1')
    principalId: vm.identity.principalId
    principalType: 'ServicePrincipal'
  }
}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    tenantId: tenant().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: false
    enableSoftDelete: true
    softDeleteRetentionInDays: 7
    publicNetworkAccess: 'Enabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'None'
      ipRules: []
      virtualNetworkRules: [{ id: subnetId }]
    }
    accessPolicies: [
      {
        tenantId: tenant().tenantId
        objectId: vm.identity.principalId
        permissions: { secrets: ['get'] }
      }
    ]
  }
}
resource windowsSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: vault
  name: 'admin-password'
  properties: { value: adminPassword }
}
resource sqlSecret 'Microsoft.KeyVault/vaults/secrets@2023-07-01' = {
  parent: vault
  name: 'sql-admin-password'
  properties: { value: sqlAdminPassword }
}

resource storageDns 'Microsoft.Network/privateDnsZones@2024-06-01' = if (usePrivateEndpoints) {
  name: 'privatelink.blob.${environment().suffixes.storage}'
  location: 'global'
  tags: tags
}
resource storageDnsLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = if (usePrivateEndpoints) {
  parent: storageDns
  name: 'singlevm-blob'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: { id: vnet.id }
  }
}
resource storageEndpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = if (usePrivateEndpoints) {
  name: 'pep-singlevm-blob'
  location: location
  tags: tags
  properties: {
    subnet: { id: subnetId }
    privateLinkServiceConnections: [
      {
        name: 'blob'
        properties: {
          privateLinkServiceId: storage.id
          groupIds: ['blob']
        }
      }
    ]
  }
}
resource storageDnsGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = if (usePrivateEndpoints) {
  parent: storageEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      { name: 'blob', properties: { privateDnsZoneId: storageDns!.id } }
    ]
  }
}
resource vaultDns 'Microsoft.Network/privateDnsZones@2024-06-01' = if (usePrivateEndpoints) {
  name: 'privatelink.vaultcore.azure.net'
  location: 'global'
  tags: tags
}
resource vaultDnsLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = if (usePrivateEndpoints) {
  parent: vaultDns
  name: 'singlevm-vault'
  location: 'global'
  properties: {
    registrationEnabled: false
    virtualNetwork: { id: vnet.id }
  }
}
resource vaultEndpoint 'Microsoft.Network/privateEndpoints@2024-07-01' = if (usePrivateEndpoints) {
  name: 'pep-singlevm-vault'
  location: location
  tags: tags
  properties: {
    subnet: { id: subnetId }
    privateLinkServiceConnections: [
      {
        name: 'vault'
        properties: {
          privateLinkServiceId: vault.id
          groupIds: ['vault']
        }
      }
    ]
  }
}
resource vaultDnsGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = if (usePrivateEndpoints) {
  parent: vaultEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      { name: 'vault', properties: { privateDnsZoneId: vaultDns!.id } }
    ]
  }
}

output resources object = {
  deployWebsite: deployWebsite
  vmName: vm.name
  publicIp: publicIp.properties.ipAddress
  storageAccountName: storage.name
  keyVaultName: vault.name
  sqlAdminLogin: sqlAdminLogin
}
