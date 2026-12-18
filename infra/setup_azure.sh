#!/usr/bin/env bash
# One-time Azure setup: resource group, Databricks workspace, and a keyless
# identity (service principal + GitHub OIDC federation) for the pipeline.
#
# Prerequisites: Azure CLI logged in (`az login`), permission to create app
# registrations in your tenant, and the GitHub repo already created.
#
# Usage:
#   GITHUB_REPO=your-user/azure-mlops-policy-gate ./infra/setup_azure.sh
set -euo pipefail

GITHUB_REPO="${GITHUB_REPO:?Set GITHUB_REPO=owner/repo}"
LOCATION="${LOCATION:-canadacentral}"
RG="${RG:-rg-mlops-policy-gate}"
WORKSPACE="${WORKSPACE:-dbw-mlops-policy-gate}"
APP_NAME="${APP_NAME:-gh-mlops-policy-gate}"

echo "==> Resource group and Databricks workspace (Premium tier, needed for Unity Catalog)"
az extension add --name databricks --upgrade --only-show-errors
az group create --name "$RG" --location "$LOCATION" --tags project=azure-mlops-policy-gate -o none
az databricks workspace create --resource-group "$RG" --name "$WORKSPACE" \
  --location "$LOCATION" --sku premium -o none
WORKSPACE_ID=$(az databricks workspace show -g "$RG" -n "$WORKSPACE" --query id -o tsv)
WORKSPACE_URL="https://$(az databricks workspace show -g "$RG" -n "$WORKSPACE" --query workspaceUrl -o tsv)"

echo "==> Service principal for GitHub Actions"
APP_ID=$(az ad app create --display-name "$APP_NAME" --query appId -o tsv)
az ad sp create --id "$APP_ID" -o none 2>/dev/null || true

echo "==> Federated credentials: GitHub OIDC, no stored secrets"
create_fic () {
  az ad app federated-credential create --id "$APP_ID" --parameters "{
    \"name\": \"$1\",
    \"issuer\": \"https://token.actions.githubusercontent.com\",
    \"subject\": \"$2\",
    \"audiences\": [\"api://AzureADTokenExchange\"]
  }" -o none
}
create_fic github-main "repo:${GITHUB_REPO}:ref:refs/heads/main"
create_fic github-production "repo:${GITHUB_REPO}:environment:production"

echo "==> Contributor on the workspace only (the principal becomes a workspace admin on first sign-in)"
az role assignment create --assignee "$APP_ID" --role Contributor --scope "$WORKSPACE_ID" -o none

TENANT_ID=$(az account show --query tenantId -o tsv)
SUBSCRIPTION_ID=$(az account show --query id -o tsv)

cat <<EOF

Done. Next steps:

1. GitHub secrets and variables (with the GitHub CLI, from the repo folder):

   gh secret set AZURE_CLIENT_ID       --body "$APP_ID"
   gh secret set AZURE_TENANT_ID       --body "$TENANT_ID"
   gh secret set AZURE_SUBSCRIPTION_ID --body "$SUBSCRIPTION_ID"
   gh variable set DATABRICKS_HOST     --body "$WORKSPACE_URL"
   gh variable set MODEL_OWNER         --body "<your name>"
   gh variable set MODEL_NAME          --body "<catalog>.mlops_demo.credit_risk_model"

2. In the workspace ($WORKSPACE_URL), open Catalog to find your catalog name,
   then run this in the SQL editor (replace <catalog>):

   CREATE SCHEMA IF NOT EXISTS <catalog>.mlops_demo;
   GRANT USE CATALOG ON CATALOG <catalog> TO \`$APP_ID\`;
   GRANT USE SCHEMA, CREATE MODEL ON SCHEMA <catalog>.mlops_demo TO \`$APP_ID\`;

3. In GitHub: Settings > Environments > New environment "production",
   add yourself as a required reviewer.

Teardown when finished:
   az group delete --name $RG --yes
   az ad app delete --id $APP_ID
EOF
