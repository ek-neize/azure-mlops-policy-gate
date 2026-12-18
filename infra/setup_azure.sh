#!/usr/bin/env bash
# One-time Azure + GitHub setup: resource group, Databricks workspace, a keyless
# identity (service principal + GitHub OIDC federation), the repo's secrets, and
# the protected "production" environment.
#
# Prerequisites:
#   - Azure CLI logged in (`az login`) with rights to create app registrations
#   - GitHub CLI logged in (`gh auth login`)
#   - jq installed, and the GitHub repo already created
#
# Usage:
#   GITHUB_REPO=your-user/azure-mlops-policy-gate ./infra/setup_azure.sh
set -euo pipefail

GITHUB_REPO="${GITHUB_REPO:?Set GITHUB_REPO=owner/repo}"
LOCATION="${LOCATION:-canadacentral}"
RG="${RG:-rg-mlops-policy-gate}"
WORKSPACE="${WORKSPACE:-dbw-mlops-policy-gate}"
APP_NAME="${APP_NAME:-gh-mlops-policy-gate}"

command -v gh >/dev/null || { echo "Install and log in to the GitHub CLI first (gh auth login)."; exit 1; }
command -v jq >/dev/null || { echo "Install jq first."; exit 1; }

echo "==> Resource group and Databricks workspace (Trial tier: Premium features, 14 days of free DBUs)"
# Note: a workspace created as Premium cannot be changed to Trial later.
az extension add --name databricks --upgrade --only-show-errors
az provider register --namespace Microsoft.Databricks -o none
az group create --name "$RG" --location "$LOCATION" --tags project=azure-mlops-policy-gate -o none
az databricks workspace create --resource-group "$RG" --name "$WORKSPACE" \
  --location "$LOCATION" --sku trial -o none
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
# GitHub OIDC subjects can include immutable owner and repo IDs
# (repo:owner@OWNER_ID/repo@REPO_ID:...), which stops a deleted or renamed repo
# from being re-created by someone else and inheriting this trust. Trust both formats.
OWNER_ID=$(gh api "repos/${GITHUB_REPO}" --jq .owner.id)
REPO_ID=$(gh api "repos/${GITHUB_REPO}" --jq .id)
ID_PREFIX="repo:${GITHUB_REPO%%/*}@${OWNER_ID}/${GITHUB_REPO##*/}@${REPO_ID}"
create_fic github-main           "repo:${GITHUB_REPO}:ref:refs/heads/main"
create_fic github-production     "repo:${GITHUB_REPO}:environment:production"
create_fic github-main-ids       "${ID_PREFIX}:ref:refs/heads/main"
create_fic github-production-ids "${ID_PREFIX}:environment:production"

echo "==> Contributor on the workspace only"
az role assignment create --assignee "$APP_ID" --role Contributor --scope "$WORKSPACE_ID" -o none

echo "==> GitHub secrets and owner variable"
TENANT_ID=$(az account show --query tenantId -o tsv)
SUBSCRIPTION_ID=$(az account show --query id -o tsv)
gh secret set AZURE_CLIENT_ID       --repo "$GITHUB_REPO" --body "$APP_ID"
gh secret set AZURE_TENANT_ID       --repo "$GITHUB_REPO" --body "$TENANT_ID"
gh secret set AZURE_SUBSCRIPTION_ID --repo "$GITHUB_REPO" --body "$SUBSCRIPTION_ID"
gh variable set MODEL_OWNER         --repo "$GITHUB_REPO" --body "$(gh api user --jq .login)"

echo "==> 'production' environment: required reviewer, no admin bypass, main branch only"
REVIEWER_ID=$(gh api user --jq .id)
jq -n --argjson id "$REVIEWER_ID" '{
  reviewers: [{type: "User", id: $id}],
  prevent_self_review: false,
  can_admins_bypass: false,
  deployment_branch_policy: {protected_branches: false, custom_branch_policies: true}
}' | gh api -X PUT "repos/${GITHUB_REPO}/environments/production" --input - >/dev/null
gh api -X POST "repos/${GITHUB_REPO}/environments/production/deployment-branch-policies" \
  -f name=main -f type=branch >/dev/null 2>&1 || true   # already exists on re-runs

cat <<EOF

Done. Remaining steps, in the Databricks workspace ($WORKSPACE_URL):

1. Add the service principal: Settings > Identity and access > Service principals >
   Add new > Microsoft Entra ID managed, application ID $APP_ID,
   name $APP_NAME. Turn on "Unrestricted cluster creation"; leave admin access off.

2. Find your catalog under Catalog, then run in the SQL editor (replace <catalog>
   and <your-databricks-username>):

   CREATE SCHEMA IF NOT EXISTS <catalog>.mlops_demo;
   GRANT USE CATALOG ON CATALOG <catalog> TO \`$APP_ID\`;
   GRANT USE SCHEMA, CREATE MODEL ON SCHEMA <catalog>.mlops_demo TO \`$APP_ID\`;
   GRANT EXECUTE ON SCHEMA <catalog>.mlops_demo TO \`<your-databricks-username>\`;

   Then stop the SQL warehouse (Compute > SQL warehouses).

3. Point the pipeline at the model, then switch it on:

   gh variable set MODEL_NAME      --body "<catalog>.mlops_demo.credit_risk_model"
   gh variable set DATABRICKS_HOST --body "$WORKSPACE_URL"

Teardown when finished (the workspace's networking bills hourly while it exists):
   gh variable delete DATABRICKS_HOST
   az group delete --name $RG --yes
   az ad app delete --id $APP_ID
EOF
