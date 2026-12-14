# Aya fork of microsoft/finops-toolkit — network naming patch

Base: `microsoft/finops-toolkit` tag `v15` (commit `4190b4c`).
Branch: `aya/network-naming`. Three commits: `aya-network-naming.patch` (names + NSG), `aya-central-dns-zones.patch` (central DNS zones), `aya-existing-vnet.patch` (adopt VNet read-only).

## What it changes

Six new optional parameters on `main.bicep` (and `modules/hub.bicep`). All default to `''`, which resolves to the upstream value, so a deployment that doesn't set them is byte-for-byte the stock template.

| Parameter | Upstream default | Sand value |
|---|---|---|
| `virtualNetworkName` | `<hubName, dashes stripped>-vnet-<location>` | `finopshub-wus3-vnet-1` |
| `privateEndpointSubnetName` | `private-endpoint-subnet` | `pe-wus3-snet-1` |
| `scriptSubnetName` | `script-subnet` | `script-wus3-snet-1` |
| `dataExplorerSubnetName` | `dataExplorer-subnet` | `dataexplorer-wus3-snet-1` |
| `networkSecurityGroupId` | (template deploys `<vnet>-nsg`) | `.../pe-script-wus3-nsg-1` |
| `dataExplorerNetworkSecurityGroupId` | same as above | `.../dataexplorer-wus3-nsg-1` |
| `privateDnsZoneResourceGroupId` | (template creates zones in the hub RG) | `/subscriptions/38e352cb-.../resourceGroups/wusayainfrahub` |
| `useExistingVirtualNetwork` | `false` (template PUTs the VNet every deploy) | `true` |

### Adopt the VNet read-only (third patch)

The first what-if against Sand showed the stock VNet PUT would strip networking's Terraform tags, rename the script-subnet delegation, add a storage service endpoint and flip `privateEndpointNetworkPolicies`, all of which Terraform would then fight. With `useExistingVirtualNetwork = true` the template deploys no VNet, NSG, or NAT Gateway resources at all; it only references the subnets by ID. The pre-built VNet must therefore already have: the three subnets with the configured names and CIDRs, `Microsoft.ContainerInstance/containerGroups` delegation on the script subnet, NSGs allowing TCP 443/445 inbound on the PE and script subnets, and (when central DNS zones are used) links to those zones. Service endpoints are not required. Files: `fx/hub-types.bicep`, `Core/infrastructure.bicep`, `hub.bicep`, `main.bicep`.

### Central DNS zones (second patch)

Aya's Azure Policy only allows a private endpoint's DNS zone group to reference zones in approved resource groups, so the stock per-RG zones are rejected at what-if. With `privateDnsZoneResourceGroupId` set, the template: builds every zone ID under that resource group (`hub.routing.dnsZones.*`, now including `keyVault`), sets `hub.routing.externalDnsZones = true`, skips creating the six zones and their VNet links, and points the blob/dfs/file/vaultcore PE zone groups at the central zones. Prerequisites outside the template: the hub VNet linked to those zones (networking), and the deploying identity holding Private DNS Zone Contributor on them (so the PE can write its A record). Files: `fx/hub-types.bicep`, `Core/infrastructure.bicep`, `fx/hub-app.bicep`, `Analytics/app.bicep`, `hub.bicep`, `main.bicep`.

Note the upstream VNet default: `hub-types.bicep` line 277 builds it as `${safeStorageName(name)}-vnet-${location}`, not `<HubName>-vNet` as the Learn doc says. The doc is stale.

## Files touched

- `modules/fx/hub-types.bicep` — `HubRoutingProperties` gains `subnetNames` and `networkSecurityGroups`; `newHub()` takes the six new args and resolves empty → upstream default; `newHubInternal()` uses the names when building subnet resource IDs.
- `modules/Microsoft.FinOpsHubs/Core/infrastructure.bicep` — subnet names read from `hub.routing.subnetNames`; NSG resource is conditional on no `networkSecurityGroupId` being supplied; subnets reference the supplied NSG IDs or the template's own; VNet `dependsOn` lists the NSG explicitly (it was implicit via `nsg.id` before).
- `modules/hub.bicep`, `main.bicep` — parameters declared and passed through.

No other module hardcodes subnet names (checked with grep across `src/templates/finops-hub`). Private endpoints in `fx/hub-app.bicep` and `Analytics/app.bicep` take subnet IDs from `hub.routing.subnets.*`, which now carry the custom names.

## Behaviour to know about

- Without `useExistingVirtualNetwork`, the template PUTs the whole `Microsoft.Network/virtualNetworks` resource with all three subnets inline on every deploy. With the pre-created VNet it will set `serviceEndpoints: [Microsoft.Storage]` on the PE and script subnets and `defaultOutboundAccess: true` (vnet mode). Terraform will see that as drift; the vnetspoke module needs `ignore_changes` on subnets for this VNet, or treat Terraform as create-only for it.
- The template's own NSG (when deployed) allows all `VirtualNetwork` inbound; Sameer's allows TCP 443/445 from any. Private endpoints and the script container only need 443/445, so his NSG should be sufficient, but the POC run is where that gets proven.
- Without `privateDnsZoneResourceGroupId`, v15 creates **six** private DNS zones, not four: `privatelink.blob|dfs|file|queue|table.core.windows.net` and `privatelink.vaultcore.azure.net`. Queue/table are for ADX and are created regardless; vaultcore is for the Key Vault the hub deploys. There is **no** Data Factory private endpoint or `privatelink.datafactory.azure.net` zone in v15 (the POC's ADF PE came from an older version). Tell Sameer the zone list changed.
- `dataExplorer-subnet` carries no delegation in v15 (Copilot was right); it hosts the ADX private endpoint when ADX is used.

## Build

```
az bicep build -f src/templates/finops-hub/main.bicep --outfile finops-hub.json
```

Verify stock behaviour is unchanged by building both `v15` and this branch and diffing the compiled JSON: the only differences should be the six new parameters, the `routing` object's two new properties, the NSG `condition`, and the VNet `dependsOn`.

## Upgrade procedure (next upstream release)

```
git fetch upstream --tags
git checkout -b aya/network-naming-v16 v16
git cherry-pick <this commit>          # or: git am 0001-*.patch
# resolve conflicts in the 4 files above; re-run the grep for hardcoded subnet names
az bicep build -f src/templates/finops-hub/main.bicep --outfile finops-hub.json
az deployment group what-if -g finopshub-wus3-rg-1 -f finops-hub.json -p params/sand.bicepparam
```

Watch upstream issue #2156 and PR #2148 (bring-your-own-VNet); if a subnet-name parameter lands upstream, drop this patch and move the values into the param file.
