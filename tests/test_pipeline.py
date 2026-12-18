"""End-to-end test of train -> model card -> promote against a local MLflow store.

Uses synthetic data and a SQLite tracking/registry database, so it runs in CI
without Azure or Databricks.
"""

import json
import shutil
import subprocess
import sys
from pathlib import Path

import pytest
from mlflow.tracking import MlflowClient

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
sys.path.insert(0, str(ROOT / "scripts"))

import build_model_card  # noqa: E402
import promote  # noqa: E402
import train  # noqa: E402

MODEL = "credit_risk_model_test"


@pytest.fixture()
def local_mlflow(tmp_path, monkeypatch):
    uri = f"sqlite:///{tmp_path / 'mlflow.db'}"
    monkeypatch.setenv("MLFLOW_TRACKING_URI", uri)
    monkeypatch.setenv("MLFLOW_REGISTRY_URI", uri)
    monkeypatch.chdir(tmp_path)
    return uri


def test_train_records_metrics_and_lineage(local_mlflow):
    result = train.train(MODEL, git_sha="abc1234", owner="ekow",
                         data_source="synthetic", experiment="test")
    assert result["metrics"]["auc"] > 0.75
    tags = MlflowClient().get_model_version(MODEL, result["version"]).tags
    assert tags["git_sha"] == "abc1234"
    assert tags["owner"] == "ekow"
    assert len(tags["data_hash"]) == 16


def test_model_card_picks_the_version_from_this_commit(local_mlflow):
    train.train(MODEL, "commit_a", "ekow", "synthetic", "test")
    train.train(MODEL, "commit_b", "ekow", "synthetic", "test")
    card = build_model_card.build_card(MODEL, "commit_a")
    assert card["model"]["version"] == "1"
    assert card["model"]["has_signature"] is True
    assert card["tags"]["git_sha"] == "commit_a"
    assert card["deploy"]["git_sha"] == "commit_a"


def test_unknown_commit_fails(local_mlflow):
    train.train(MODEL, "commit_a", "ekow", "synthetic", "test")
    with pytest.raises(SystemExit):
        build_model_card.build_card(MODEL, "never_trained")


@pytest.mark.skipif(not (shutil.which("opa") and shutil.which("jq")), reason="needs opa and jq")
def test_policy_gate_and_promotion(local_mlflow, tmp_path):
    train.train(MODEL, "commit_a", "ekow", "synthetic", "test")
    card = build_model_card.build_card(MODEL, "commit_a")
    (tmp_path / "policy").symlink_to(ROOT / "policy")
    (tmp_path / "model_card.json").write_text(json.dumps(card))

    gate = subprocess.run(["bash", str(ROOT / "scripts" / "policy_gate.sh")],
                          capture_output=True, text=True)
    assert gate.returncode == 0, gate.stdout + gate.stderr
    decision = json.loads((tmp_path / "policy_decision.json").read_text())
    assert decision["allow"] is True

    promote.promote(card, decision, approver="reviewer", workflow_url="https://example.test/run/1")
    client = MlflowClient()
    champion = client.get_model_version_by_alias(MODEL, "champion")
    assert str(champion.version) == card["model"]["version"]
    assert champion.tags["approved_by"] == "reviewer"
    audit_files = [a.path for a in client.list_artifacts(card["model"]["run_id"], "audit")]
    assert audit_files == [f"audit/promotion-v{champion.version}.json"]


@pytest.mark.skipif(not (shutil.which("opa") and shutil.which("jq")), reason="needs opa and jq")
def test_policy_gate_blocks_a_bad_card(local_mlflow, tmp_path):
    (tmp_path / "policy").symlink_to(ROOT / "policy")
    bad = {"model": {"name": MODEL, "version": "9", "has_signature": True},
           "metrics": {"auc": 0.6, "train_auc": 0.62, "f1": 0.55},
           "tags": {"owner": "ekow", "data_source": "x", "data_hash": "y", "git_sha": "a"},
           "deploy": {"git_sha": "a"}}
    (tmp_path / "model_card.json").write_text(json.dumps(bad))
    gate = subprocess.run(["bash", str(ROOT / "scripts" / "policy_gate.sh")],
                          capture_output=True, text=True)
    assert gate.returncode == 1
    assert "below the minimum" in gate.stdout
