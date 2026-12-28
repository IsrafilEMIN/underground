# shellcheck shell=bash

ic_run() {
  local case_name=${1-} out rc=0
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/tests/inventory-check.rb" "$@" 2>&1) || rc=$?
  ((rc == 0)) || fail "inventory${case_name:+ $case_name} failed with exit $rc: $out"
}

t_54_1() {
  ic_run scan
}

t_54_2() {
  ic_run verify
}

t_54_3() {
  ic_run retire
}

t_54_4() {
  ic_run restore
}

t_54_5() {
  ic_run preserve
}

t_54_6() {
  ic_run evidence
}

t_54_7() {
  ic_run manifest
}

t_54_8() {
  ic_run restore_gate
}

t_54_9() {
  ic_run evidence_gate
}
