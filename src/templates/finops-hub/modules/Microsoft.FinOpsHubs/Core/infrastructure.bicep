// Copyright (c) Microsoft Corporation.
// Licensed under the MIT License.

import { getHubTags, HubProperties } from '../../fx/hub-types.bicep'


//==============================================================================
// Parameters
//==============================================================================

@description('Required. FinOps hub instance properties.')
param hub HubProperties


//==============================================================================
// Variables
//==============================================================================

var nsgName = '${hub.routing.networkName}-nsg'
var natGatewayName = '${hub.routing.networkName}-natgw'
var natGatewayPipName = '${hub.routing.networkName}-natgw-pip'

// Workaround https://github.com/Azure/bicep/issues/1853
// Aya fork: names come from hub.routing.subnetNames (upstream defaults when not set)
var finopsHubSubnetName = hub.routing.subnetNames.privateEndpoint
var scriptSubnetName = hub.routing.subnetNames.scripts
var dataExplorerSubnetName = hub.routing.subnetNames.dataExplorer

// Aya fork: bring-your-own NSG. When an NSG ID is supplied the template does not deploy its own.
// Aya fork: adopt an existing VNet without modifying it (no VNet/NSG/NAT Gateway resources are deployed).
var deployNetwork = hub.options.privateRouting && !hub.routing.existingNetwork
var deployNsg = deployNetwork && empty(hub.routing.networkSecurityGroups.shared)
var defaultNsgId = deployNsg ? resourceId('Microsoft.Network/networkSecurityGroups', nsgName) : hub.routing.networkSecurityGroups.shared
var dataExplorerNsgId = empty(hub.routing.networkSecurityGroups.dataExplorer) ? defaultNsgId : hub.routing.networkSecurityGroups.dataExplorer

// Aya fork: central DNS zones. When a zone resource group is supplied the template neither creates nor links zones.
var createDnsZones = hub.options.privateRouting && !hub.routing.externalDnsZones

// Azure Policy requires private mode subnets to set defaultOutboundAccess to false explicitly.
var subnets = !hub.options.privateRouting ? [] : [
  {
    name: finopsHubSubnetName
    properties: {
      addressPrefix: cidrSubnet(hub.options.networkAddressPrefix, 28, 0)
      defaultOutboundAccess: !hub.options.natGateway
      networkSecurityGroup: {
        id: defaultNsgId
      }
      serviceEndpoints: [
        {
          service: 'Microsoft.Storage'
        }
      ]
    }
  }
  {
    name: scriptSubnetName
    properties: {
      addressPrefix: cidrSubnet(hub.options.networkAddressPrefix, 28, 1)
      defaultOutboundAccess: !hub.options.natGateway
      ...(hub.options.natGateway ? {
        natGateway: {
          id: resourceId('Microsoft.Network/natGateways', natGatewayName)
        }
      } : {})
      networkSecurityGroup: {
        id: defaultNsgId
      }
      delegations: [
        {
          name: 'Microsoft.ContainerInstance/containerGroups'
          properties: {
            serviceName: 'Microsoft.ContainerInstance/containerGroups'
          }
        }
      ]
    }
  }
  {
    name: dataExplorerSubnetName
    properties: {
      addressPrefix: cidrSubnet(hub.options.networkAddressPrefix, 27, 1)
      defaultOutboundAccess: !hub.options.natGateway
      ...(hub.options.natGateway ? {
        natGateway: {
          id: resourceId('Microsoft.Network/natGateways', natGatewayName)
        }
      } : {})
      networkSecurityGroup: {
        id: dataExplorerNsgId
      }
    }
  }
]


//==============================================================================
// Resources
//==============================================================================

//------------------------------------------------------------------------------
// Network
//------------------------------------------------------------------------------

resource nsg 'Microsoft.Network/networkSecurityGroups@2023-11-01' = if (deployNsg) {
  name: nsgName
  location: hub.location
  tags: getHubTags(hub, 'Microsoft.Storage/networkSecurityGroups')
  properties: {
    securityRules: [
      {
        name: 'AllowVnetInBound'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: 'VirtualNetwork'
          destinationAddressPrefix: 'VirtualNetwork'
        }
      }
      {
        name: 'AllowAzureLoadBalancerInBound'
        properties: {
          priority: 200
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: 'AzureLoadBalancer'
          destinationAddressPrefix: '*'
        }
      }
      {
        name: 'DenyAllInBound'
        properties: {
          priority: 4096
          direction: 'Inbound'
          access: 'Deny'
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '*'
          destinationAddressPrefix: '*'
        }
      }
      {
        name: 'AllowVnetOutBound'
        properties: {
          priority: 100
          direction: 'Outbound'
          access: 'Allow'
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: 'VirtualNetwork'
          destinationAddressPrefix: 'VirtualNetwork'
        }
      }
      {
        name: 'AllowInternetOutBound'
        properties: {
          priority: 200
          direction: 'Outbound'
          access: 'Allow'
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '*'
          destinationAddressPrefix: 'Internet'
        }
      }
      {
        name: 'DenyAllOutBound'
        properties: {
          priority: 4096
          direction: 'Outbound'
          access: 'Deny'
          protocol: '*'
          sourcePortRange: '*'
          destinationPortRange: '*'
          sourceAddressPrefix: '*'
          destinationAddressPrefix: '*'
        }
      }
    ]
  }
}

resource vNet 'Microsoft.Network/virtualNetworks@2023-11-01' = if (deployNetwork) {
  name: hub.routing.networkName
  location: hub.location
  tags: getHubTags(hub, 'Microsoft.Network/virtualNetworks')
  dependsOn: hub.options.natGateway && deployNsg ? [natGateway, nsg] : hub.options.natGateway ? [natGateway] : deployNsg ? [nsg] : []
  properties: {
    addressSpace: {
      addressPrefixes: [hub.options.networkAddressPrefix]
    }
    subnets: subnets
  }

  resource finopsHubSubnet 'subnets' existing = {
    name: finopsHubSubnetName
  }

  resource scriptSubnet 'subnets' existing = {
    name: scriptSubnetName
  }

  resource dataExplorerSubnet 'subnets' existing = {
    name: dataExplorerSubnetName
  }
}

// Aya fork: read-only reference to a pre-existing VNet
resource existingVNet 'Microsoft.Network/virtualNetworks@2023-11-01' existing = if (hub.options.privateRouting && hub.routing.existingNetwork) {
  name: hub.routing.networkName
}

//------------------------------------------------------------------------------
// NAT Gateway (provides explicit outbound for script-subnet + dataExplorer-subnet;
// required by the 'Subnets should be private' policy and the September 2025
// implicit-outbound retirement)
//------------------------------------------------------------------------------

resource natGatewayPublicIp 'Microsoft.Network/publicIPAddresses@2023-11-01' = if (hub.options.natGateway && deployNetwork) {
  name: natGatewayPipName
  location: hub.location
  tags: getHubTags(hub, 'Microsoft.Network/publicIPAddresses')
  sku: {
    name: 'Standard'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
}

resource natGateway 'Microsoft.Network/natGateways@2023-11-01' = if (hub.options.natGateway && deployNetwork) {
  name: natGatewayName
  location: hub.location
  tags: getHubTags(hub, 'Microsoft.Network/natGateways')
  sku: {
    name: 'Standard'
  }
  properties: {
    idleTimeoutInMinutes: 4
    publicIpAddresses: [
      {
        id: natGatewayPublicIp.id
      }
    ]
  }
}

//------------------------------------------------------------------------------
// Storage DNS zones
//------------------------------------------------------------------------------

// Required for the Azure portal and Storage Explorer
resource blobPrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createDnsZones) {
  name: string(hub.routing.dnsZones.blob.name)
  dependsOn: deployNetwork ? [vNet] : []
  location: 'global'
  tags: getHubTags(hub, 'Microsoft.Storage/privateDnsZones')
  properties: {}

  resource blobPrivateDnsZoneLink 'virtualNetworkLinks' = {
    name: '${replace(blobPrivateDnsZone.name, '.', '-')}-link'
    location: 'global'
    tags: getHubTags(hub, 'Microsoft.Network/privateDnsZones/virtualNetworkLinks')
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: hub.routing.networkId
      }
    }
  }
}

// Required for Power BI
resource dfsPrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createDnsZones) {
  name: string(hub.routing.dnsZones.dfs.name)
  dependsOn: deployNetwork ? [vNet] : []
  location: 'global'
  tags: getHubTags(hub, 'Microsoft.Storage/privateDnsZones')
  properties: {}

  resource dfsPrivateDnsZoneLink 'virtualNetworkLinks' = {
    name: '${replace(dfsPrivateDnsZone.name, '.', '-')}-link'
    location: 'global'
    tags: getHubTags(hub, 'Microsoft.Network/privateDnsZones/virtualNetworkLinks')
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: hub.routing.networkId
      }
    }
  }
}

// Required for deployment scripts
resource filePrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createDnsZones) {
  name: string(hub.routing.dnsZones.file.name)
  dependsOn: deployNetwork ? [vNet] : []
  location: 'global'
  tags: getHubTags(hub, 'Microsoft.Storage/privateDnsZones')
  properties: {}

  resource filePrivateDnsZoneLink 'virtualNetworkLinks' = {
    name: '${replace(filePrivateDnsZone.name, '.', '-')}-link'
    location: 'global'
    tags: getHubTags(hub, 'Microsoft.Network/privateDnsZones/virtualNetworkLinks')
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: hub.routing.networkId
      }
    }
  }
}

// Required for Azure Data Explorer
resource queuePrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createDnsZones) {
  name: string(hub.routing.dnsZones.queue.name)
  dependsOn: deployNetwork ? [vNet] : []
  location: 'global'
  tags: getHubTags(hub, 'Microsoft.Storage/privateDnsZones')
  properties: {}
  
  resource queuePrivateDnsZoneLink 'virtualNetworkLinks' = {
    name: '${replace(queuePrivateDnsZone.name, '.', '-')}-link'
    location: 'global'
    tags: getHubTags(hub, 'Microsoft.Network/privateDnsZones/virtualNetworkLinks')
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: hub.routing.networkId
      }
    }
  }
}

// Required for Azure Data Explorer
resource tablePrivateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = if (createDnsZones) {
  name: string(hub.routing.dnsZones.table.name)
  dependsOn: deployNetwork ? [vNet] : []
  location: 'global'
  tags: getHubTags(hub, 'Microsoft.Storage/privateDnsZones')
  properties: {}
  
  resource tablePrivateDnsZoneLink 'virtualNetworkLinks' = {
    name: '${replace(tablePrivateDnsZone.name, '.', '-')}-link'
    location: 'global'
    tags: getHubTags(hub, 'Microsoft.Network/privateDnsZones/virtualNetworkLinks')
    properties: {
      registrationEnabled: false
      virtualNetwork: {
        id: hub.routing.networkId
      }
    }
  }
}

//------------------------------------------------------------------------------
// Script storage
//------------------------------------------------------------------------------

resource scriptStorageAccount 'Microsoft.Storage/storageAccounts@2022-09-01' = if (hub.options.privateRouting) {
  name: hub.routing.scriptStorage
  dependsOn: deployNetwork ? [vNet::scriptSubnet] : []
  location: hub.location
  sku: {
    name: 'Standard_LRS'
  }
  kind: 'StorageV2'
  tags: getHubTags(hub, 'Microsoft.Storage/storageAccounts')
  properties: {
    supportsHttpsTrafficOnly: true
    allowSharedKeyAccess: true
    isHnsEnabled: false
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    publicNetworkAccess: 'Disabled'
    networkAcls: {
      bypass: 'AzureServices'
      defaultAction: 'Deny'
    }
  }
}

resource scriptEndpoint 'Microsoft.Network/privateEndpoints@2023-11-01' = if (hub.options.privateRouting) {
  name: '${scriptStorageAccount.name}-file-ep'
  dependsOn: deployNetwork && createDnsZones ? [vNet::scriptSubnet, filePrivateDnsZone] : deployNetwork ? [vNet::scriptSubnet] : createDnsZones ? [filePrivateDnsZone] : []
  location: hub.location
  tags: getHubTags(hub, 'Microsoft.Network/privateEndpoints')
  properties: {
    subnet: {
      id: hub.routing.subnets.storage
    }
    privateLinkServiceConnections: [
      {
        name: 'scriptLink'
        properties: {
          privateLinkServiceId: scriptStorageAccount.id
          groupIds: ['file']
        }
      }
    ]
  }
  
  resource scriptPrivateDnsZoneGroup 'privateDnsZoneGroups' = {
    name: 'file-endpoint-zone'
    properties: {
      privateDnsZoneConfigs: [
        {
          name: hub.routing.dnsZones.file.name
          properties: {
            privateDnsZoneId: hub.routing.dnsZones.file.id
          }
        }
      ]
    }
  }
}


//==============================================================================
// Output
//==============================================================================

@description('FinOps hub configuration settings.')
output config HubProperties = hub

@description('Resource ID of the virtual network.')
output vNetId string = hub.routing.networkId

@description('Virtual network address prefixes.')
#disable-next-line BCP318 // Null safety warning for conditional resource access
output vNetAddressSpace array = !hub.options.privateRouting ? [] : (hub.routing.existingNetwork ? existingVNet.properties.addressSpace.addressPrefixes : vNet.properties.addressSpace.addressPrefixes)

@description('Virtual network subnets.')
#disable-next-line BCP318 // Null safety warning for conditional resource access
output vNetSubnets array = !hub.options.privateRouting ? [] : (hub.routing.existingNetwork ? existingVNet.properties.subnets : vNet.properties.subnets)

@description('Resource ID of the FinOps hub network subnet.')
output finopsHubSubnetId string = hub.routing.subnets.storage

@description('Resource ID of the script storage account network subnet.')
output scriptSubnetId string = hub.routing.subnets.scripts

@description('Resource ID of the Data Explorer network subnet.')
output dataExplorerSubnetId string = hub.routing.subnets.dataExplorer
