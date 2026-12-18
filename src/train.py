"""Train a credit-risk classifier, track it in MLflow and register it.

Runs as a Databricks job (see databricks.yml) or locally against any MLflow
tracking server. Everything needed for the policy gate is recorded on the run
and on the registered model version: metrics, signature, owner, data lineage
and the git commit that produced it.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os

import mlflow
import pandas as pd
from mlflow.models import infer_signature
from mlflow.tracking import MlflowClient
from sklearn.compose import ColumnTransformer
from sklearn.datasets import fetch_openml, make_classification
from sklearn.linear_model import LogisticRegression
from sklearn.metrics import accuracy_score, f1_score, roc_auc_score
from sklearn.model_selection import train_test_split
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import OneHotEncoder, StandardScaler

RANDOM_STATE = 42


def load_data(source: str) -> tuple[pd.DataFrame, pd.Series]:
    """Return features and a binary target (1 = bad credit risk)."""
    if source == "openml":
        # German Credit dataset (OpenML id 31): 1,000 loan applicants, 20 features.
        frame = fetch_openml("credit-g", version=1, as_frame=True).frame
        y = (frame["class"] == "bad").astype(int).rename("bad_credit")
        X = frame.drop(columns="class")
        # Categorical columns arrive as pandas "category"; plain strings keep the
        # model signature simple for serving.
        for col in X.select_dtypes(include="category").columns:
            X[col] = X[col].astype(str)
        return X, y
    if source == "synthetic":
        X_arr, y_arr = make_classification(
            n_samples=1000, n_features=8, n_informative=5, random_state=RANDOM_STATE
        )
        X = pd.DataFrame(X_arr, columns=[f"f{i}" for i in range(X_arr.shape[1])])
        X["segment"] = pd.Series(["retail", "small_business"]).sample(
            n=len(X), replace=True, random_state=RANDOM_STATE
        ).to_numpy()
        return X, pd.Series(y_arr, name="bad_credit")
    raise ValueError(f"unknown data source: {source}")


def data_fingerprint(X: pd.DataFrame, y: pd.Series) -> str:
    """Short, stable hash of the exact training data, for lineage."""
    hashed = pd.util.hash_pandas_object(pd.concat([X, y], axis=1), index=True)
    return hashlib.sha256(hashed.to_numpy().tobytes()).hexdigest()[:16]


def build_pipeline(X: pd.DataFrame, C: float) -> Pipeline:
    numeric = X.select_dtypes(include="number").columns.tolist()
    categorical = [c for c in X.columns if c not in numeric]
    preprocess = ColumnTransformer(
        [
            ("num", StandardScaler(), numeric),
            ("cat", OneHotEncoder(handle_unknown="ignore"), categorical),
        ]
    )
    model = LogisticRegression(C=C, max_iter=2000, class_weight="balanced")
    return Pipeline([("preprocess", preprocess), ("model", model)])


def train(
    model_name: str,
    git_sha: str,
    owner: str,
    data_source: str = "openml",
    experiment: str = "/Shared/credit-risk-mlops",
    C: float = 1.0,
) -> dict:
    mlflow.set_registry_uri(os.environ.get("MLFLOW_REGISTRY_URI", "databricks-uc"))
    mlflow.set_experiment(experiment)

    X, y = load_data(data_source)
    data_hash = data_fingerprint(X, y)
    X_train, X_test, y_train, y_test = train_test_split(
        X, y, test_size=0.25, stratify=y, random_state=RANDOM_STATE
    )

    lineage_tags = {
        "git_sha": git_sha,
        "owner": owner,
        "data_source": data_source,
        "data_hash": data_hash,
    }

    with mlflow.start_run(run_name=f"train-{git_sha[:7]}") as run:
        mlflow.set_tags(lineage_tags)
        mlflow.log_params(
            {"model_type": "logistic_regression", "C": C, "test_size": 0.25,
             "random_state": RANDOM_STATE, "n_rows": len(X)}
        )
        mlflow.log_input(
            mlflow.data.from_pandas(pd.concat([X, y], axis=1), name=f"{data_source}-{data_hash}",
                                    targets="bad_credit"),
            context="training",
        )

        pipeline = build_pipeline(X_train, C).fit(X_train, y_train)

        test_proba = pipeline.predict_proba(X_test)[:, 1]
        test_pred = pipeline.predict(X_test)
        train_proba = pipeline.predict_proba(X_train)[:, 1]
        metrics = {
            "auc": roc_auc_score(y_test, test_proba),
            "train_auc": roc_auc_score(y_train, train_proba),
            "accuracy": accuracy_score(y_test, test_pred),
            "f1": f1_score(y_test, test_pred),
        }
        mlflow.log_metrics(metrics)

        signature = infer_signature(X_train, pipeline.predict(X_train))
        info = mlflow.sklearn.log_model(
            pipeline,
            "model",
            signature=signature,
            input_example=X_train.head(5),
            registered_model_name=model_name,
        )

        version = str(info.registered_model_version)
        client = MlflowClient()
        for key, value in lineage_tags.items():
            client.set_model_version_tag(model_name, version, key, value)

        result = {"run_id": run.info.run_id, "model_name": model_name,
                  "version": version, "metrics": metrics}
        print(json.dumps(result))
        return result


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model-name", required=True,
                        help="Registered model name, e.g. catalog.schema.credit_risk_model")
    parser.add_argument("--git-sha", required=True)
    parser.add_argument("--owner", required=True)
    parser.add_argument("--data-source", default="openml", choices=["openml", "synthetic"])
    parser.add_argument("--experiment", default="/Shared/credit-risk-mlops")
    parser.add_argument("--C", type=float, default=1.0)
    args = parser.parse_args()
    train(args.model_name, args.git_sha, args.owner, args.data_source, args.experiment, args.C)


if __name__ == "__main__":
    main()
