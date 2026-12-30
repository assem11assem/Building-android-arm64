#!/usr/bin/env bash
set -Eeuo pipefail

# Deletes only resources with this unique per-run prefix. The shared resource
# group and the long-lived OIDC identity are deliberately preserved.
RG="${1:?usage: cleanup-run.sh RESOURCE_GROUP VM_NAME}"
VM_NAME="${2:?usage: cleanup-run.sh RESOURCE_GROUP VM_NAME}"

if [[ ! "$VM_NAME" =~ ^wd-[0-9]+-[0-9]+$ ]]; then
  echo "Refusing to clean unsafe VM name: $VM_NAME" >&2
  exit 2
fi

if ! az account show --output none >/dev/null 2>&1; then
  echo "Azure CLI is not authenticated. Refusing to report cleanup success." >&2
  exit 1
fi
if ! az group show --name "$RG" --output none >/dev/null 2>&1; then
  echo "Cannot access resource group '$RG'. Check Azure login, RBAC, and the resource-group name." >&2
  exit 1
fi

if az vm show --resource-group "$RG" --name "$VM_NAME" --output none >/dev/null 2>&1; then
  echo "Deallocating $VM_NAME ..."
  az vm deallocate --resource-group "$RG" --name "$VM_NAME" --only-show-errors || true
  echo "Deleting VM object $VM_NAME ..."
  az vm delete --resource-group "$RG" --name "$VM_NAME" --yes --only-show-errors || true
fi

# Delete in dependency order. Azure ARM operations are asynchronous, so re-list
# the run-specific resources on each pass rather than relying on one snapshot.
for pass in $(seq 1 10); do
  resource_ids="$(az resource list --resource-group "$RG" \
    --query "[?starts_with(name, '$VM_NAME')].id" --output tsv)"
  if [[ -z "$resource_ids" ]]; then
    echo "Cleanup complete for $VM_NAME. The shared resource group was preserved."
    exit 0
  fi
  mapfile -t IDS <<< "$resource_ids"

  delete_type() {
    local wanted_type="$1"
    local rid rtype
    for rid in "${IDS[@]}"; do
      [[ -z "$rid" ]] && continue
      rtype="$(az resource show --ids "$rid" --query type --output tsv 2>/dev/null || true)"
      if [[ "${rtype,,}" == "${wanted_type,,}" ]]; then
        echo "Deleting $rtype: $rid"
        az resource delete --ids "$rid" --only-show-errors >/dev/null 2>&1 || true
      fi
    done
  }

  # Retry the VM resource first, then remove dependencies.
  delete_type "Microsoft.Compute/virtualMachines"
  delete_type "Microsoft.Network/networkInterfaces"
  delete_type "Microsoft.Compute/disks"
  delete_type "Microsoft.Network/publicIPAddresses"
  delete_type "Microsoft.Network/networkSecurityGroups"
  delete_type "Microsoft.Network/virtualNetworks"
  sleep 6
done

remaining="$(az resource list --resource-group "$RG" \
  --query "[?starts_with(name, '$VM_NAME')].name" --output tsv)"
if [[ -n "$remaining" ]]; then
  echo "ERROR: resources remain after cleanup attempts for $VM_NAME:" >&2
  printf '%s\n' "$remaining" >&2
  echo "Re-run STOP WayDroid Azure build; inspect this resource group if deletion still fails." >&2
  exit 1
fi

echo "Cleanup complete for $VM_NAME. The shared resource group was preserved."
