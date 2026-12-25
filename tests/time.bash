# shellcheck shell=bash

tm() { /bin/bash "$UG_REPO_ROOT/host/agent/ug-time" "$@"; }

t_30_1() {
  assert_eq 1577934245 "$(TZ=EST5 tm read 2020-01-02T03:04:05Z)" 'a time is read as UTC in each time zone'
  assert_eq 1577934245 "$(tm read 2020-01-02T03:04:05.678Z)" 'milliseconds are left out'
  assert_eq 2020-01-02T03:04:05.000Z "$(TZ=UTC0 tm show "$(tm read 2020-01-02T03:04:05Z)" %Y-%m-%dT%H:%M:%S.000Z)" \
    'a time that is read and shown again is the same'
}

t_30_2() {
  assert_eq '2020-01-01 22:04' "$(TZ=EST5 tm show 1577934245 '%Y-%m-%d %H:%M')" 'a time is shown in the local time zone'
}

t_30_3() {
  local rc
  for args in 'show 12x3 %Y' 'show 1577934245' 'read 2020-01-02' 'read tomorrow' 'other 1 2'; do
    rc=0
    # shellcheck disable=SC2086
    tm $args >/dev/null 2>&1 || rc=$?
    assert_eq 64 "$rc" "ug-time $args is wrong use"
  done
}
