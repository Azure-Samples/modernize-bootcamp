targetScope = 'subscription'

// azd discovers the tagged deployment created by the up adapter; this template never deploys workloads.
param resourceGroupName string = 'singlevm-unregistered'
param location string = 'eastus2'
param register bool = false

resource group 'Microsoft.Resources/resourceGroups@2024-03-01' = if (register) {
  name: resourceGroupName
  location: location
}
