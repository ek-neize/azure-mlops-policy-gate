#!/usr/bin/env bash
# Evaluate a model card against the OPA promotion policy.
# Writes the full decision to policy_decision.json and exits 1 if denied.
#
# Usage: scripts/policy_gate.sh [model_card.json] [policy_decision.json]
set -euo pipefail

CARD="${1:-model_card.json}"
OUT="${2:-policy_decision.json}"

opa eval --format json --data policy/model_promotion.rego --input "$CARD" \
  'data.model_promotion.decision' \
  | jq '.result[0].expressions[0].value' > "$OUT"

echo "Policy decision for $(jq -r '.model.name + " v" + .model.version' "$CARD"):"
jq . "$OUT"

if [[ "$(jq -r '.allow' "$OUT")" != "true" ]]; then
  echo "::error::Promotion blocked by policy:"
  jq -r '.deny[] | "  - " + .' "$OUT"
  exit 1
fi

jq -r '.warn[]? | "::warning::" + .' "$OUT"
echo "Policy gate passed."
