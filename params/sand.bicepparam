// FinOps hubs v15 (Aya fork) — ENT-SAND-HUB-SUB-01, finopshub-wus3-rg-1
// Deploy from the repo root with:
//   az deployment group what-if -g finopshub-wus3-rg-1 -f src/templates/finops-hub/main.bicep -p params/sand.bicepparam
//   az deployment group create  -g finopshub-wus3-rg-1 -f src/templates/finops-hub/main.bicep -p params/sand.bicepparam
using '../src/templates/finops-hub/main.bicep'

param hubName = 'finopshub-wus3-1'
param location = 'westus3'

// Networking: "vnet" mode (private endpoints, firewall egress via Sand vHub, no NAT Gateway)
param enablePublicAccess = false
param enableNatGateway = false
param virtualNetworkAddressPrefix = '10.14.0.0/26'

// Aya naming standard (CR-7670 / landingzone-live PR #961). VNet and NSGs already exist in finopshub-wus3-rg-1.
param virtualNetworkName = 'finopshub-wus3-vnet-1'
param privateEndpointSubnetName = 'pe-wus3-snet-1'
param scriptSubnetName = 'script-wus3-snet-1'
param dataExplorerSubnetName = 'dataexplorer-wus3-snet-1'
param networkSecurityGroupId = '/subscriptions/13416b30-595b-4863-a7d3-1a2fb2bd6514/resourceGroups/finopshub-wus3-rg-1/providers/Microsoft.Network/networkSecurityGroups/pe-script-wus3-nsg-1'
param dataExplorerNetworkSecurityGroupId = '/subscriptions/13416b30-595b-4863-a7d3-1a2fb2bd6514/resourceGroups/finopshub-wus3-rg-1/providers/Microsoft.Network/networkSecurityGroups/dataexplorer-wus3-nsg-1'

// Central privatelink DNS zones (Azure Policy requires PE zone groups to use these). Lives in the "Microsoft Azure Enterprise" subscription.
// Prereqs: finopshub-wus3-vnet-1 linked to the blob/dfs/file/vaultcore zones there; deployer has Private DNS Zone Contributor on them.
param privateDnsZoneResourceGroupId = '/subscriptions/38e352cb-70b6-4b60-87d2-557f4f7829f7/resourceGroups/wusayainfrahub'

// The VNet, subnets and NSGs are built and owned by networking (landingzone-live). Do not let the template touch them.
param useExistingVirtualNetwork = true

// Fabric Eventhouse finopshub-wus3-1 in workspace "FinOps Hubs (Sand)" on capacity finopshubsfabric. Databases Hub and Ingestion are created manually.
param fabricQueryUri = 'https://trd-6x6q9826z29mhxh8jq.z2.kusto.fabric.microsoft.com'
param fabricCapacityUnits = 2

// Exports are created manually in Cost Management (SRE-7435); managed exports need Cost Management Contributor on every scope.
param enableManagedExports = false

param tags = {
  env: 'sand'
  owner: 'finops'
}
