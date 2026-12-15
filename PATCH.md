# Aya fork of microsoft/finops-toolkit — network naming patch

Base: `microsoft/finops-toolkit` tag `v15` (commit `4190b4c`).
Branch: `aya/network-naming`. Four commits, kept under `patches/`: `aya-network-naming.patch` (names + NSG), `aya-central-dns-zones.patch` (central DNS zones), `aya-existing-vnet.patch` (adopt VNet read-only), `aya-fabric-push-ingestion.patch` (Fabric ingestion through Data Factory).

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

### Fabric push ingestion (fourth patch)

Upstream's `ingestion_ETL_dataExplorer` pipeline ingests with a Kusto command, `.ingest into table <T> ("abfss://ingestion@<storage>.dfs.core.windows.net/<file>;impersonate")`, which makes the **Fabric Eventhouse pull the parquet file from the storage account** over the public internet as the Data Factory identity. With private networking the storage firewall is default-Deny, Fabric is not a trusted Azure service, and trusted workspace access / Fabric managed private endpoints / resource instance rules do not cover KQL pull ingestion, so every ingest fails with `Download_Forbidden: Failed to download blob: Access to persistent storage path was denied` (and the pipeline's Fail activity reports the misleading `Failed to interpret Ingestion Failed Error fail message or error code`). Upstream tracks this as [microsoft/finops-toolkit#2061](https://github.com/microsoft/finops-toolkit/issues/2061); as of PR #2366 (Oct 2026) it only warns.

The patch (`Analytics/app.bicep` only) swaps the **Ingest Data** activity for a Copy activity when `fabricQueryUri` is set:

- Source: the existing `ingestion` parquet dataset (`blobPath = folderPath/fileName`), read by the managed VNet integration runtime through the storage private endpoint.
- Sink: the existing `hubDataExplorer` dataset (`database = Ingestion`, `table = pipeline().parameters.table`), queued to the eventhouse ingest endpoint with `flushImmediately = true`. The three `drop-by:` tags are passed via `additionalProperties.tags`, so Pre-/Post-Ingest Cleanup and the raw→final update policies are unchanged.
- No `ingestionMappingName`: the `*_mapping` objects are parquet mappings and the Copy sink re-serializes rows. Columns map by name; the raw tables are a superset of every export schema and the mappings contain no renames or transforms (checked in `IngestionSetup_RawTables.kql`).
- `Ingestion Failed Error` reads `activity('Ingest Data').error.message` / `.errorCode` on this path, so the next real failure is readable in Monitor.
- The Azure Data Explorer path (`clusterName`) is untouched and still uses `managed_identity=system`.

Behaviour differences to expect: queued ingestion instead of direct, so a file takes a little longer to appear; each file is a Copy run (DIU-hours, pennies per file, but the backfill is a few hundred runs). The Eventhouse ingest endpoint (`https://ingest-<query host>`) must be reachable from the managed VNet runtime; it is public, same as the query endpoint the command activities already use. The schema still has to be created by hand first (next section).

If this proves out in Sand it is a candidate upstream PR; once merged, drop the patch.

### Central DNS zones (second patch)

Aya's Azure Policy only allows a private endpoint's DNS zone group to reference zones in approved resource groups, so the stock per-RG zones are rejected at what-if. With `privateDnsZoneResourceGroupId` set, the template: builds every zone ID under that resource group (`hub.routing.dnsZones.*`, now including `keyVault`), sets `hub.routing.externalDnsZones = true`, skips creating the six zones and their VNet links, and points the blob/dfs/file/vaultcore PE zone groups at the central zones. Prerequisites outside the template: the hub VNet linked to those zones (networking), and the deploying identity holding Private DNS Zone Contributor on them (so the PE can write its A record). Files: `fx/hub-types.bicep`, `Core/infrastructure.bicep`, `fx/hub-app.bicep`, `Analytics/app.bicep`, `hub.bicep`, `main.bicep`.

Note the upstream VNet default: `hub-types.bicep` line 277 builds it as `${safeStorageName(name)}-vnet-${location}`, not `<HubName>-vNet` as the Learn doc says. The doc is stale.

## Files touched

- `modules/fx/hub-types.bicep` — `HubRoutingProperties` gains `subnetNames` and `networkSecurityGroups`; `newHub()` takes the six new args and resolves empty → upstream default; `newHubInternal()` uses the names when building subnet resource IDs.
- `modules/Microsoft.FinOpsHubs/Core/infrastructure.bicep` — subnet names read from `hub.routing.subnetNames`; NSG resource is conditional on no `networkSecurityGroupId` being supplied; subnets reference the supplied NSG IDs or the template's own; VNet `dependsOn` lists the NSG explicitly (it was implicit via `nsg.id` before).
- `modules/hub.bicep`, `main.bicep` — parameters declared and passed through.
- `modules/Microsoft.FinOpsHubs/Analytics/app.bicep` — (patch 4) `useFabricPushIngestion` var; `Ingest Data` is a Copy activity when Fabric is used; `Ingestion Failed Error` message expression.

No other module hardcodes subnet names (checked with grep across `src/templates/finops-hub`). Private endpoints in `fx/hub-app.bicep` and `Analytics/app.bicep` take subnet IDs from `hub.routing.subnets.*`, which now carry the custom names.

## Behaviour to know about

- Without `useExistingVirtualNetwork`, the template PUTs the whole `Microsoft.Network/virtualNetworks` resource with all three subnets inline on every deploy. With the pre-created VNet it will set `serviceEndpoints: [Microsoft.Storage]` on the PE and script subnets and `defaultOutboundAccess: true` (vnet mode). Terraform will see that as drift; the vnetspoke module needs `ignore_changes` on subnets for this VNet, or treat Terraform as create-only for it.
- The template's own NSG (when deployed) allows all `VirtualNetwork` inbound; Sameer's allows TCP 443/445 from any. Private endpoints and the script container only need 443/445, so his NSG should be sufficient, but the POC run is where that gets proven.
- Without `privateDnsZoneResourceGroupId`, v15 creates **six** private DNS zones, not four: `privatelink.blob|dfs|file|queue|table.core.windows.net` and `privatelink.vaultcore.azure.net`. Queue/table are for ADX and are created regardless; vaultcore is for the Key Vault the hub deploys. There is **no** Data Factory private endpoint or `privatelink.datafactory.azure.net` zone in v15 (the POC's ADF PE came from an older version). Tell Sameer the zone list changed.
- `dataExplorer-subnet` carries no delegation in v15 (Copilot was right); it hosts the ADX private endpoint when ADX is used.


## Fabric schema setup (manual, before first ingestion and after every upgrade)

The Bicep template never writes schema to a Fabric Eventhouse; the `hub-database` modules that run the KQL setup are `if (useAzure)` and are skipped for Fabric. `config_InitializeHub` writes config to storage only. If the schema is missing, `ingestion_ETL_dataExplorer` fails on **Ingest Data** with `BadRequest_MappingReferenceWasNotFound: Mapping reference 'Costs_raw_mapping' ... could not be found`.

Procedure (from https://learn.microsoft.com/cloud-computing/finops/toolkit/hubs/deploy, "Set up Microsoft Fabric"):

1. Download `finops-hub-fabric-setup-Ingestion.kql` and `finops-hub-fabric-setup-Hub.kql` from the **same release tag** as the deployed template (v15 today).
2. Eventhouse `finopshub-wus3-1` → `Ingestion_queryset`: paste the Ingestion script, replace all `$$rawRetentionInDays$$` with `0` (keep the trailing `d`), Run. Check every row in Result is Completed.
3. `Hub_queryset`: paste the Hub script, Run. No placeholders. Hub holds functions only; "No tables" is expected.
4. Grant the Data Factory identity: `.add database ['Ingestion'] admins ('aadapp=<adf-object-id>')` and the same for `['Hub']`.
5. Rerun any failed `ingestion_ExecuteETL` runs in Data Factory.

Sand: done 2026-12-15, Ingestion script 111 commands, Hub script 39 commands, all Completed.

## Build

```
az bicep build -f src/templates/finops-hub/main.bicep --outfile finops-hub.json
```

Verify stock behaviour is unchanged by building both `v15` and this branch and diffing the compiled JSON: the only differences should be the six new parameters, the `routing` object's two new properties, the NSG `condition`, and the VNet `dependsOn`.

## Upgrade procedure (next upstream release)

```
git fetch upstream --tags
git checkout -b aya/network-naming-v16 v16
git am patches/aya-network-naming.patch patches/aya-central-dns-zones.patch patches/aya-existing-vnet.patch patches/aya-fabric-push-ingestion.patch
# resolve conflicts in the files above; re-run the grep for hardcoded subnet names;
# for patch 4, re-check upstream's 'Ingest Data' activity in Analytics/app.bicep in case #2061 was fixed upstream (then drop the patch)
az bicep build -f src/templates/finops-hub/main.bicep --outfile finops-hub.json
az deployment group what-if -g finopshub-wus3-rg-1 -f finops-hub.json -p params/sand.bicepparam
```

Watch upstream issue #2156 and PR #2148 (bring-your-own-VNet); if a subnet-name parameter lands upstream, drop this patch and move the values into the param file.
