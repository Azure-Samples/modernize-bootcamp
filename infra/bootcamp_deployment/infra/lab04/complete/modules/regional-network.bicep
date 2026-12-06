param prefix string
param suffix string
param regionLabel string
param location string
param databaseAddressPrefix string
param applicationAddressPrefix string
param applicationLocation string = location
param enablePrimaryServices bool = false
param enableVirtualMachines bool = false
param enableApplicationVnet bool = true
param tags object = {}

var databaseVnetName = '${prefix}-db-${regionLabel}-${suffix}-vnet'
var applicationVnetName = '${prefix}-app-${regionLabel}-${suffix}-vnet'
var databaseSecondOctet = split(databaseAddressPrefix, '.')[1]
var applicationSecondOctet = split(applicationAddressPrefix, '.')[1]

resource vmNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = if (enablePrimaryServices && enableVirtualMachines) {
  name: '${prefix}-vm-${suffix}-nsg'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowRdpFromBastion'
        properties: {
          priority: 100
          access: 'Allow'
          direction: 'Inbound'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '3389'
          sourceAddressPrefix: '10.${databaseSecondOctet}.1.0/26'
          destinationAddressPrefix: '*'
        }
      }
      {
        name: 'AllowSshFromBastion'
        properties: {
          priority: 110
          access: 'Allow'
          direction: 'Inbound'
          protocol: 'Tcp'
          sourcePortRange: '*'
          destinationPortRange: '22'
          sourceAddressPrefix: '10.${databaseSecondOctet}.1.0/26'
          destinationAddressPrefix: '*'
        }
      }
    ]
  }
}

resource databaseVnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: databaseVnetName
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        databaseAddressPrefix
      ]
    }
  }
}

resource bastionSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enablePrimaryServices && enableVirtualMachines) {
  parent: databaseVnet
  name: 'AzureBastionSubnet'
  properties: {
    addressPrefix: '10.${databaseSecondOctet}.1.0/26'
  }
}

resource vmSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enablePrimaryServices && enableVirtualMachines) {
  parent: databaseVnet
  name: 'snet-vms'
  dependsOn: [
    bastionSubnet
  ]
  properties: {
    addressPrefix: '10.${databaseSecondOctet}.2.0/24'
    networkSecurityGroup: {
      id: vmNsg.id
    }
  }
}

resource privateEndpointSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enablePrimaryServices) {
  parent: databaseVnet
  name: 'snet-private-endpoints'
  dependsOn: enableVirtualMachines ? [
    vmSubnet
  ] : []
  properties: {
    addressPrefix: '10.${databaseSecondOctet}.3.0/24'
    privateEndpointNetworkPolicies: 'Disabled'
  }
}

resource dmsSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enablePrimaryServices) {
  parent: databaseVnet
  name: 'snet-dms'
  dependsOn: [
    privateEndpointSubnet
  ]
  properties: {
    addressPrefix: '10.${databaseSecondOctet}.4.0/24'
  }
}

resource applicationVnet 'Microsoft.Network/virtualNetworks@2024-05-01' = if (enableApplicationVnet) {
  name: applicationVnetName
  location: applicationLocation
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        applicationAddressPrefix
      ]
    }
  }
}

resource containerAppsSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if (enableApplicationVnet) {
  parent: applicationVnet
  name: 'snet-container-apps'
  properties: {
    addressPrefix: '10.${applicationSecondOctet}.0.0/23'
    delegations: [
      {
        name: 'container-apps'
        properties: {
          serviceName: 'Microsoft.App/environments'
        }
      }
    ]
  }
}

resource appToDatabase 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = if (enableApplicationVnet) {
  parent: applicationVnet
  name: 'app-to-database'
  dependsOn: [
    bastionSubnet
    vmSubnet
    privateEndpointSubnet
    dmsSubnet
    containerAppsSubnet
  ]
  properties: {
    remoteVirtualNetwork: {
      id: databaseVnet.id
    }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
  }
}

resource databaseToApp 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-05-01' = if (enableApplicationVnet) {
  parent: databaseVnet
  name: 'database-to-app'
  dependsOn: [
    appToDatabase
  ]
  properties: {
    remoteVirtualNetwork: {
      id: applicationVnet.id
    }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: false
    allowGatewayTransit: false
    useRemoteGateways: false
  }
}

output databaseVnetId string = databaseVnet.id
output databaseVnetName string = databaseVnet.name
output applicationVnetId string = enableApplicationVnet ? applicationVnet.id : ''
output applicationVnetName string = enableApplicationVnet ? applicationVnet.name : ''
output containerAppsSubnetId string = enableApplicationVnet ? containerAppsSubnet.id : ''
output bastionSubnetId string = enablePrimaryServices && enableVirtualMachines ? bastionSubnet.id : ''
output vmSubnetId string = enablePrimaryServices && enableVirtualMachines ? vmSubnet.id : ''
output privateEndpointSubnetId string = enablePrimaryServices ? privateEndpointSubnet.id : ''
output dmsSubnetId string = enablePrimaryServices ? dmsSubnet.id : ''
