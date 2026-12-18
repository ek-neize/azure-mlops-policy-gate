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

## Results

Run end to end on Azure Databricks in December 2026 (screenshots in [`docs/screenshots`](docs/screenshots)).

| | Outcome |
| --- | --- |
| Model | Logistic regression on the German Credit dataset (1,000 applicants) |
| Test AUC / train AUC | 0.807 / 0.832 (overfit gap 0.025) |
| Reproducibility | Identical metrics on a laptop (SQLite MLflow) and on Databricks: same code, data hash and seed |
| Approved run | Gate passed, pipeline paused for the required reviewer, model promoted to `champion` with an audit record |
| Blocked run | Minimum AUC raised to 0.85 by pull request; the gate blocked the 0.807 model and the `champion` alias did not move |

**Approved run:** all three jobs passed, and promotion waited for a named reviewer, whose approval and reasoning are recorded on the run.

![Approved run with the production approval and reviewer comment](docs/screenshots/01-approved-run.png)

**Blocked run:** after the minimum AUC was raised to 0.85 by pull request, training succeeded but the policy gate stopped the 0.807 model, so promotion never ran.

![Blocked run: training passed, policy gate failed, promotion skipped](docs/screenshots/02-blocked-run-graph.png)

The gate's decision is logged with the reason and the thresholds in force:

![OPA decision: test AUC 0.807 is below the minimum of 0.85](docs/screenshots/03-gate-blocked.png)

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

Prerequisites: Azure CLI and GitHub CLI logged in, `jq`, and a pay-as-you-go Azure subscription (free-trial subscriptions are limited to 4 vCPUs, which is tight for Databricks).

1. **Create the repo on GitHub** and push this code. Make it public so environment approvals work on a free plan.
2. **Run the setup script:**
   ```bash
   GITHUB_REPO=<your-user>/azure-mlops-policy-gate ./infra/setup_azure.sh
   ```
   It creates the resource group, a Trial-tier Databricks workspace, the service principal and its OIDC federation (both subject formats), the repo secrets, and the protected `production` environment (required reviewer, no admin bypass, `main` only).
3. **Finish in Databricks** with the steps the script prints: add the service principal to the workspace, create the `mlops_demo` schema and grants, then set `MODEL_NAME` and `DATABRICKS_HOST`.
4. **Run it:** `gh workflow run train-and-promote --ref main`. Read the gate's decision, then approve the `production` deployment.
5. **Check the result** in Databricks: Catalog → your model → the version with alias `champion`, its tags, and the source run's `audit/` artifact.
6. **Tear down the same day** with the commands the script prints.

To see a blocked run, raise `min_auc` in the policy (and the passing test card's AUC to match) through a pull request. The merge triggers training and the gate blocks the model.

### Cost

Databricks charges only while compute runs: each training run is one single-node Standard_DS3_v2 job cluster for a few minutes. The Trial tier gives 14 days of free DBUs, but a workspace created as Premium cannot be switched to Trial later. The workspace's default networking includes a NAT gateway that bills hourly for as long as the workspace exists, so set a budget alert and delete the resource group when you are done.

## Lessons learned

- **An approval control can fail open.** The first cloud run promoted without the approval prompt and still recorded an approver: the environment protection had not been saved, and the workflow fell back to the user who triggered the run. Promotion now fails closed when no approval is recorded, and the environment is configured through the API so the settings are verifiable.
- **GitHub OIDC subjects now carry immutable IDs.** Azure rejected the first login because the token subject was `repo:owner@<id>/repo@<id>:...`, not the name-only form. The IDs stop a deleted or renamed repo from being re-created by someone else and inheriting the trust. The setup script now creates credentials for both formats.
- **Unity Catalog vends storage credentials.** The gate could not read the registered model on a plain GitHub runner: Unity Catalog issues short-lived credentials so the client reads straight from Azure storage, which needs the Azure storage SDK (`mlflow[databricks]`). CI used a local MLflow store, so only the first cloud run exposed it. An integration test against a real workspace would catch this earlier.
- **Verify before re-running.** Two failed runs came from fixes that had not landed yet (secrets set after the run started; a pull request that had not merged). Comparing timestamps and checking `git show origin/main:<file>` saves a ten-minute training run.

## Possible extensions

- Terraform for the workspace, identity and Unity Catalog grants.
- A scheduled job that re-checks the current champion against the latest policy.
- Serve the champion model with Databricks Model Serving and add a drift monitor.
- A fairness check in the policy (e.g. approval-rate parity across a protected attribute).
- A waiver file (rule, justification, approver, expiry) for reviewed, time-boxed policy exceptions.
