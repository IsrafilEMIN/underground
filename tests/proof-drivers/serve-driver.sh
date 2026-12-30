#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/launchd-driver.sh"

pd_serve_result() {
  proof_case_row "$pd_lib/cases/serve.tsv" "$1" || exit 64
  expected=$PROOF_CASE_EFFECT
}

pd_driver serve "$@"
