# Azure MLOps with a policy-as-code promotion gate

![ci](https://github.com/ek-neize/azure-mlops-policy-gate/actions/workflows/ci.yml/badge.svg)

A credit-risk model trained on **Azure Databricks**, tracked and registered in **MLflow** (Unity Catalog), and promoted through a **GitHub Actions** pipeline that is gated by **Open Policy Agent** rules and a human approval. Every promoted model version carries an audit record: who approved it, which commit and data produced it, and the policy decision that let it through.

```mermaid
flowchart LR
    A[Push to main] --> B[Train job on<br/>Azure Databricks]
    B -->|MLflow: metrics, signature,<br/>lineage tags| C[(Unity Catalog<br/>model registry)]
    C --> D[Build model card]
    D --> E{OPA policy gate}
    E -->|deny| X[Pipeline fails<br/>with reasons]
    E -->|allow| F{Human approval<br/>GitHub environment}
    F -->|approved| G[Set 'champion' alias<br/>+ audit record in MLflow]
```

## What the gate enforces

Rules live in [`policy/model_promotion.rego`](policy/model_promotion.rego) and are unit tested in [`policy/model_promotion_test.rego`](policy/model_promotion_test.rego). Changing a threshold is a reviewed pull request.

| Rule | Why |
| --- | --- |
| Test AUC ≥ 0.75 | Minimum model quality |
| Train/test AUC gap ≤ 0.10 | Catches overfitting |
| Tags `owner`, `data_source`, `data_hash`, `git_sha` present | Accountability and data lineage |
| Model's `git_sha` equals the commit being deployed | The model in the registry is the one this code produced |
| Model has an input/output signature | Safe serving and schema checks |
| F1 < 0.5 → warning only | Advisory signal without blocking |

## Traceability

- **Data:** each run logs the dataset with a content hash (`data_hash`), so the exact training data is identifiable.
- **Code:** the commit SHA is tagged on the run and the model version.
- **Decision:** the model card and OPA decision are kept as workflow artifacts for 90 days.
- **Approval:** the approver (read from the GitHub approvals API), time and workflow run URL are tagged on the model version, and the full audit record is written to the MLflow run as `audit/promotion-v<N>.json`.
- **Access:** no stored Databricks tokens. GitHub OIDC is exchanged for an Azure AD token, and the service principal only has Contributor on the workspace plus Unity Catalog grants on one schema.

## Repository layout

```
src/train.py                    Train, log to MLflow, register the model
scripts/build_model_card.py     Collect metrics, lineage and signature for one version
scripts/policy_gate.sh          Evaluate the card with OPA; fail on any deny
scripts/promote.py              Set the champion alias and write the audit record
policy/                         Rego policy and its unit tests
databricks.yml                  Databricks Asset Bundle for the training job
.github/workflows/ci.yml        PR checks: policy tests + local pipeline test
.github/workflows/train-and-promote.yml   Train → gate → approve → promote
infra/setup_azure.sh            One-time Azure + identity setup
tests/test_pipeline.py          End-to-end test with a local MLflow store
```

## Run it locally (no cloud needed)

```bash
python -m venv .venv && source .venv/bin/activate
pip install -r requirements-dev.txt
# install OPA: https://www.openpolicyagent.org/docs/latest/#1-download-opa
opa test policy -v
pytest -q
```

The tests train on synthetic data against a SQLite MLflow store, build the model card, run the OPA gate (pass and block cases) and promote the model.

## Run it on Azure

1. **Create the repo on GitHub** and push this code. Make it public so environment approvals work on a free plan.
2. **Azure setup.** With the Azure CLI logged in:
   ```bash
   GITHUB_REPO=<your-user>/azure-mlops-policy-gate ./infra/setup_azure.sh
   ```
   It creates the resource group, a Premium Databricks workspace, a service principal and its GitHub OIDC federation, then prints the exact follow-up commands.
3. **Follow the printed steps:** set the GitHub secrets and variables, create the Unity Catalog schema and grants, and create a `production` environment with yourself as required reviewer.
4. **Run it:** Actions → *train-and-promote* → *Run workflow*. Approve the `production` step when the gate passes.
5. **Check the result** in Databricks: Catalog → your model → version with alias `champion`, its tags, and the run's `audit/` artifact.

Try a failing case too: raise `min_auc` to 0.95 in the policy, push, and watch the gate block promotion with the reason.

### Cost

Training runs on one small single-node VM (Standard_DS3_v2) for a few minutes per run, and the cluster shuts down after the job. A new Azure account's free credit and the 14-day Databricks Premium trial cover this, but set a budget alert anyway and delete the resource group when you're done (command printed by the setup script). Free subscriptions have a low vCPU quota; this cluster uses 4 vCPUs.

## Possible extensions

- Terraform for the workspace, identity and Unity Catalog grants.
- Serve the champion model with Databricks Model Serving and add a drift monitor.
- A fairness check in the policy (e.g. approval-rate parity across a protected attribute).
