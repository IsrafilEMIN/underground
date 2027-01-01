#!/bin/bash
set -euo pipefail
pd_script=${BASH_SOURCE[0]}
[[ $pd_script == */* ]] || pd_script=./$pd_script
source "${pd_script%/*}/launchd-driver.sh"

pd_serve_result() {
  proof_case_row "$pd_lib/cases/serve.tsv" "$1" || exit 64
  expected=$PROOF_CASE_EFFECT
}

pd_driver serve "$@"
