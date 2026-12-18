"""Collect everything the policy gate needs about one model version.

Finds the registered model version produced by a given git commit and writes a
JSON "model card" with its metrics, lineage tags and signature status. That
card is the input that OPA evaluates in policy/model_promotion.rego.
"""

from __future__ import annotations

import argparse
import json
import os

import mlflow
from mlflow.tracking import MlflowClient


def find_version(client: MlflowClient, model_name: str, git_sha: str):
    """Newest version of the model whose git_sha tag matches the commit."""
    versions = client.search_model_versions(f"name='{model_name}'")
    matches = []
    for v in versions:
        full = client.get_model_version(model_name, v.version)  # includes tags
        if full.tags.get("git_sha") == git_sha:
            matches.append(full)
    if not matches:
        raise SystemExit(f"No version of {model_name} was trained from commit {git_sha}")
    return max(matches, key=lambda v: int(v.version))


def build_card(model_name: str, git_sha: str) -> dict:
    mlflow.set_registry_uri(os.environ.get("MLFLOW_REGISTRY_URI", "databricks-uc"))
    client = MlflowClient()
    mv = find_version(client, model_name, git_sha)
    run = client.get_run(mv.run_id)
    model_info = mlflow.models.get_model_info(f"models:/{model_name}/{mv.version}")

    return {
        "model": {
            "name": model_name,
            "version": str(mv.version),  # str in Unity Catalog, int in some local stores
            "run_id": mv.run_id,
            "has_signature": model_info.signature is not None,
        },
        "metrics": run.data.metrics,
        "params": run.data.params,
        # Version tags are what the registry shows; run tags are the fallback.
        "tags": {k: mv.tags.get(k, run.data.tags.get(k))
                 for k in ("git_sha", "owner", "data_source", "data_hash")
                 if mv.tags.get(k) or run.data.tags.get(k)},
        "deploy": {"git_sha": git_sha},
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-name", required=True)
    parser.add_argument("--git-sha", required=True)
    parser.add_argument("--out", default="model_card.json")
    args = parser.parse_args()

    card = build_card(args.model_name, args.git_sha)
    with open(args.out, "w") as f:
        json.dump(card, f, indent=2, sort_keys=True)
    print(json.dumps(card, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
