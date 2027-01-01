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

t_54_10() {
  ic_run space
}

t_54_11() {
  ic_run snapshot
}

t_54_12() {
  ic_run compact_blocked
}

t_54_13() {
  ic_run compact_after
}

t_54_14() {
  ic_run reauthorization
}

t_54_15() {
  ic_run maintenance
}

t_54_16() {
  ic_run torn_journal
}

t_54_17() {
  ic_run newer_work
}

t_54_18() {
  ic_run return_keeps_both
}
