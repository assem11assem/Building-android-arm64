#!/usr/bin/env bash
set -Eeuo pipefail

# Run this once from Azure Cloud Shell or a trusted local machine after `az login`.
# It creates a dedicated resource group and an Entra app that trusts only this
# repository when a workflow runs in the `azure-build` GitHub environment.

REPOSITORY="${1:?usage: bootstrap-azure-oidc.sh OWNER/REPOSITORY [RESOURCE_GROUP] [REGION] [auto|legacy|immutable]}"
RG="${2:-rg-waydroid-build}"
RG_REGION="${3:-spaincentral}"
SUBJECT_STYLE="${4:-auto}" # auto | legacy | immutable

if [[ ! "$REPOSITORY" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "Repository must look like OWNER/REPOSITORY" >&2
  exit 2
fi
# A per-repository app name prevents this helper from accidentally reusing and
# retargeting one shared Entra app when it is run for a different repository.
APP_SUFFIX="$(printf '%s' "$REPOSITORY" | sha256sum | cut -c1-12)"
APP_NAME="github-waydroid-${APP_SUFFIX}"
case "$SUBJECT_STYLE" in
  auto|legacy|immutable) ;;
  *) echo "Subject style must be auto, legacy, or immutable" >&2; exit 2 ;;
esac
case "$RG_REGION" in
  uaenorth|polandcentral|spaincentral|francecentral|germanywestcentral) ;;
  *) echo "RG region must be one of: uaenorth, polandcentral, spaincentral, francecentral, germanywestcentral" >&2; exit 2 ;;
esac

az account show --output none
SUBSCRIPTION_ID="$(az account show --query id --output tsv)"
TENANT_ID="$(az account show --query tenantId --output tsv)"

# GitHub changed the default OIDC subject for repositories created after
# 2026-07-15. Auto-detect by creation date; pass "immutable" for older repos
# that were renamed/transferred after that date or manually opted in.
REPO_JSON="$(curl -fsSL "https://api.github.com/repos/$REPOSITORY")"
REPO_ID="$(jq -r '.id' <<<"$REPO_JSON")"
OWNER_ID="$(jq -r '.owner.id' <<<"$REPO_JSON")"
CREATED_AT="$(jq -r '.created_at' <<<"$REPO_JSON")"
if [[ "$REPO_ID" == "null" || "$OWNER_ID" == "null" || -z "$REPO_ID" || -z "$OWNER_ID" ]]; then
  echo "Could not read the public GitHub repository ID and owner ID. Check OWNER/REPOSITORY." >&2
  exit 2
fi
if [[ "$SUBJECT_STYLE" == "auto" ]]; then
  if [[ "$(date -u -d "$CREATED_AT" +%s)" -ge "$(date -u -d '2026-07-15T00:00:00Z' +%s)" ]]; then
    SUBJECT_STYLE=immutable
  else
    SUBJECT_STYLE=legacy
  fi
fi
if [[ "$SUBJECT_STYLE" == "immutable" ]]; then
  OIDC_SUBJECT="repo:${REPOSITORY%%/*}@${OWNER_ID}/${REPOSITORY##*/}@${REPO_ID}:environment:azure-build"
else
  OIDC_SUBJECT="repo:${REPOSITORY}:environment:azure-build"
fi

az group create --name "$RG" --location "$RG_REGION" --output none
RG_ID="$(az group show --name "$RG" --query id --output tsv)"

# Reuse the app if the setup script is re-run; this avoids accumulating duplicate
# Entra applications. App names are tenant-scoped, so use a dedicated app name.
APP_OBJECT_ID="$(az ad app list --display-name "$APP_NAME" --query '[0].id' --output tsv)"
if [[ -z "$APP_OBJECT_ID" || "$APP_OBJECT_ID" == "None" || "$APP_OBJECT_ID" == "null" ]]; then
  APP_OBJECT_ID="$(az ad app create --display-name "$APP_NAME" --query id --output tsv)"
fi
CLIENT_ID="$(az ad app show --id "$APP_OBJECT_ID" --query appId --output tsv)"
SP_OBJECT_ID="$(az ad sp list --filter "appId eq '$CLIENT_ID'" --query '[0].id' --output tsv)"
if [[ -z "$SP_OBJECT_ID" || "$SP_OBJECT_ID" == "None" || "$SP_OBJECT_ID" == "null" ]]; then
  SP_OBJECT_ID="$(az ad sp create --id "$CLIENT_ID" --query id --output tsv)"
fi

FIC_NAME="github-actions-waydroid-build"
FIC_JSON="$(jq -n \
  --arg name "$FIC_NAME" \
  --arg issuer "https://token.actions.githubusercontent.com" \
  --arg subject "$OIDC_SUBJECT" \
  '{name:$name,issuer:$issuer,subject:$subject,audiences:["api://AzureADTokenExchange"],description:"Trust only the azure-build GitHub environment for this repository"}')"
FIC_ID="$(az ad app federated-credential list --id "$APP_OBJECT_ID" --query "[?name=='$FIC_NAME'].id | [0]" --output tsv)"
if [[ -z "$FIC_ID" || "$FIC_ID" == "None" || "$FIC_ID" == "null" ]]; then
  az ad app federated-credential create --id "$APP_OBJECT_ID" --parameters "$FIC_JSON" --output none
else
  az ad app federated-credential update --id "$APP_OBJECT_ID" --federated-credential-id "$FIC_ID" --parameters "$FIC_JSON" --output none
fi

EXISTING_ASSIGNMENTS="$(az role assignment list --assignee-object-id "$SP_OBJECT_ID" --resource-group "$RG" --query "[?roleDefinitionName=='Contributor'] | length(@)" --output tsv)"
if [[ "$EXISTING_ASSIGNMENTS" == "0" ]]; then
  az role assignment create \
    --assignee-object-id "$SP_OBJECT_ID" \
    --assignee-principal-type ServicePrincipal \
    --role Contributor \
    --scope "$RG_ID" \
    --output none
fi

cat <<VALUES

Created Azure OIDC identity.
Add these as VARIABLES in GitHub Settings -> Environments -> azure-build:

AZURE_CLIENT_ID=$CLIENT_ID
AZURE_TENANT_ID=$TENANT_ID
AZURE_SUBSCRIPTION_ID=$SUBSCRIPTION_ID
AZURE_RESOURCE_GROUP=$RG

No client secret, certificate, or Azure private key was created.
OIDC subject style selected: $SUBJECT_STYLE
OIDC subject: $OIDC_SUBJECT

The identity has Contributor only on resource group $RG:
$RG_ID
VALUES
