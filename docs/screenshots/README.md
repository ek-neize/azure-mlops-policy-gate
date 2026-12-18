# Screenshots

Evidence from the end-to-end run on Azure Databricks (December 2026), embedded in the main README.

| File | Shows |
| --- | --- |
| `01-approved-run.png` | Successful run: train, gate and promote all passed; the `production` approval with the reviewer's comment |
| `02-blocked-run-graph.png` | Run after the minimum AUC was raised to 0.85: training passed, the policy gate failed, promotion was skipped |
| `03-gate-blocked.png` | The gate's OPA decision: "test AUC 0.807 is below the minimum of 0.85" |
