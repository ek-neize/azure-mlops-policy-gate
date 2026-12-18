# Promotion policy for credit-risk models.
#
# Input: the model card written by scripts/build_model_card.py.
# Every message in `deny` blocks promotion; `warn` messages are reported only.
# Thresholds live in one place so a change to them is a reviewed pull request.
package model_promotion

import rego.v1

thresholds := {
	"min_auc": 0.75,
	"max_overfit_gap": 0.10,
}

required_tags := {"owner", "data_source", "data_hash", "git_sha"}

# --- Performance -----------------------------------------------------------

deny contains "metric 'auc' is missing from the training run" if {
	not input.metrics.auc
}

deny contains msg if {
	input.metrics.auc < thresholds.min_auc
	msg := sprintf("test AUC %.3f is below the minimum of %.2f", [input.metrics.auc, thresholds.min_auc])
}

deny contains msg if {
	gap := input.metrics.train_auc - input.metrics.auc
	gap > thresholds.max_overfit_gap
	msg := sprintf("train/test AUC gap %.3f exceeds %.2f (possible overfitting)", [gap, thresholds.max_overfit_gap])
}

# --- Traceability ----------------------------------------------------------

deny contains msg if {
	some tag in required_tags
	not input.tags[tag]
	msg := sprintf("required lineage tag '%s' is missing", [tag])
}

deny contains msg if {
	input.tags.git_sha
	input.tags.git_sha != input.deploy.git_sha
	msg := sprintf("model was trained from commit %s but this deployment is for %s", [input.tags.git_sha, input.deploy.git_sha])
}

deny contains "model has no input/output signature" if {
	not input.model.has_signature
}

approved_sources := {"openml", "synthetic"}

deny contains msg if {
	input.tags.data_source
	not input.tags.data_source in approved_sources
	msg := sprintf("data source '%s' is not on the approved list", [input.tags.data_source])
}

# --- Advisory --------------------------------------------------------------

warn contains msg if {
	input.metrics.f1 < 0.5
	msg := sprintf("F1 %.3f is low; check the decision threshold", [input.metrics.f1])
}

# --- Decision --------------------------------------------------------------

allow if count(deny) == 0

decision := {
	"allow": allow,
	"deny": deny,
	"warn": warn,
	"thresholds": thresholds,
}

default allow := false
