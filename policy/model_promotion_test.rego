package model_promotion_test

import rego.v1

import data.model_promotion

good_card := {
	"model": {"name": "main.mlops_demo.credit_risk_model", "version": "3", "has_signature": true},
	"metrics": {"auc": 0.81, "train_auc": 0.85, "f1": 0.62},
	"tags": {"owner": "ekow", "data_source": "openml", "data_hash": "abc123", "git_sha": "deadbeef"},
	"deploy": {"git_sha": "deadbeef"},
}

test_good_model_is_allowed if {
	model_promotion.allow with input as good_card
	count(model_promotion.deny) == 0 with input as good_card
}

test_low_auc_is_denied if {
	card := json.patch(good_card, [{"op": "replace", "path": "/metrics/auc", "value": 0.70}])
	not model_promotion.allow with input as card
	some msg in model_promotion.deny with input as card
	contains(msg, "below the minimum")
}

test_missing_auc_is_denied if {
	card := json.remove(good_card, ["metrics/auc"])
	"metric 'auc' is missing from the training run" in model_promotion.deny with input as card
}

test_overfitting_is_denied if {
	card := json.patch(good_card, [{"op": "replace", "path": "/metrics/train_auc", "value": 0.99}])
	some msg in model_promotion.deny with input as card
	contains(msg, "overfitting")
}

test_missing_owner_tag_is_denied if {
	card := json.remove(good_card, ["tags/owner"])
	"required lineage tag 'owner' is missing" in model_promotion.deny with input as card
}

test_commit_mismatch_is_denied if {
	card := json.patch(good_card, [{"op": "replace", "path": "/deploy/git_sha", "value": "cafef00d"}])
	some msg in model_promotion.deny with input as card
	contains(msg, "trained from commit deadbeef")
}

test_missing_signature_is_denied if {
	card := json.patch(good_card, [{"op": "replace", "path": "/model/has_signature", "value": false}])
	"model has no input/output signature" in model_promotion.deny with input as card
}

test_low_f1_only_warns if {
	card := json.patch(good_card, [{"op": "replace", "path": "/metrics/f1", "value": 0.4}])
	model_promotion.allow with input as card
	count(model_promotion.warn) == 1 with input as card
}

test_unapproved_source_is_denied if {
	card := json.patch(good_card, [{"op": "replace", "path": "/tags/data_source", "value": "scraped_csv"}])
	"data source 'scraped_csv' is not on the approved list" in model_promotion.deny with input as card
}
