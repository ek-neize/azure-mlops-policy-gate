"""Promote an approved model version and write its audit record.

Runs only after the OPA policy gate passed and a reviewer approved the
GitHub "production" environment. It points the "champion" alias at the
version, tags the version with who approved it and from which workflow run,
and stores the full audit record (model card + policy decision + approval)
on the MLflow run, so the trail lives next to the model itself.
"""

from __future__ import annotations

import argparse
import json
import os
from datetime import datetime, timezone

import mlflow
from mlflow.tracking import MlflowClient


def promote(card: dict, decision: dict, approver: str, workflow_url: str,
            alias: str = "champion") -> dict:
    mlflow.set_registry_uri(os.environ.get("MLFLOW_REGISTRY_URI", "databricks-uc"))
    client = MlflowClient()
    name, version = card["model"]["name"], card["model"]["version"]

    approved_at = datetime.now(timezone.utc).isoformat(timespec="seconds")
    audit = {
        "model": card["model"],
        "alias": alias,
        "approved_by": approver,
        "approved_at": approved_at,
        "workflow_run": workflow_url,
        "policy_decision": decision,
        "model_card": card,
    }

    client.set_registered_model_alias(name, alias, version)
    for key, value in {
        "approved_by": approver,
        "approved_at": approved_at,
        "workflow_run": workflow_url,
        "policy_gate": "passed",
    }.items():
        client.set_model_version_tag(name, version, key, value)
    client.log_dict(card["model"]["run_id"], audit, f"audit/promotion-v{version}.json")

    print(json.dumps(audit, indent=2))
    return audit


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--card", default="model_card.json")
    parser.add_argument("--decision", default="policy_decision.json")
    parser.add_argument("--approver", required=True)
    parser.add_argument("--workflow-url", required=True)
    parser.add_argument("--alias", default="champion")
    args = parser.parse_args()

    with open(args.card) as f:
        card = json.load(f)
    with open(args.decision) as f:
        decision = json.load(f)
    promote(card, decision, args.approver, args.workflow_url, args.alias)


if __name__ == "__main__":
    main()
