# Screenshots

Evidence from the end-to-end run on Azure Databricks. The main README embeds these files:

| File | Shows |
| --- | --- |
| `01-run-summary-approved.png` | GitHub run summary: model promoted to `champion`, approver, policy decision |
| `02-approval-pending.png` | Run paused with "requested your review to deploy to production" |
| `03-gate-blocked.png` | OPA gate log: "test AUC 0.807 is below the minimum of 0.85" |
| `04-champion-tags.png` | Unity Catalog model version with the `champion` alias and lineage/approval tags |
| `05-audit-record.png` | `audit/promotion-vN.json` on the source run (optional) |
| `06-model-signature.png` | MLmodel file with the input signature (optional) |

Crop out workspace URLs, subscription IDs and email addresses before adding images.
