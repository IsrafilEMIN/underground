# shellcheck shell=bash

rtc_run() {
  local case_name=${1-} out rc=0
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/tests/retire-check.rb" "$@" 2>&1) || rc=$?
  ((rc == 0)) || fail "retire-check${case_name:+ $case_name} failed with exit $rc: $out"
}

t_53_1() {
  rtc_run
}

t_53_2() {
  rtc_run unlisted-item
}

t_53_3() {
  rtc_run wrong-restore-digest
}

t_53_4() {
  rtc_run recent-handover
}

t_53_5() {
  rtc_run wrong-account-approval
}
