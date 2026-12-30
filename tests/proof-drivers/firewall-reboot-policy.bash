#!/bin/bash
# Case C02.07 restart_policy_verified_before_exposure
# Post-reboot proof driver for the production firewall policy gate.
#
# Usage:
#   firewall-reboot-policy.bash <restored|loader-absent|policy-dropped>
#
# External trigger and preconditions (disposable Mac only):
#   Install the production account and firewall on a disposable Mac, set
#   UG_FIREWALL_DISPOSABLE=1 in the driver environment, reboot, and stop at
#   the login window without signing in to the desktop. Stage one mode, then
#   run this driver as root or with passwordless sudo:
#     restored       - loader and plist present after reboot: start check must
#                      exit 0 and the production anchor must equal the 11
#                      approved normalized rules while the launchd job is
#                      loaded.
#     loader-absent  - before reboot remove /opt/underground/pf-load-production
#                      (keep the config and plist), reboot, then run the
#                      driver: start check must exit 77 naming "policy lost
#                      after restart" and "restore loader then retest".
#     policy-dropped - after reboot clear the production anchor with
#                      `pfctl -a com.apple/opt-underground-prod -F rules` and
#                      immediately run the driver while config, loader, plist
#                      and loaded daemon remain: start check must exit 77 naming
#                      "restore firewall before exposure" (or "policy lost
#                      after restart") and must leave the anchor unchanged.
#                      Re-stage if the 30 s loader restores the anchor first.
#   Exit 0 prints PASS, exit 77 prints skip (not Darwin, no root/sudo,
#   UG_FIREWALL_DISPOSABLE != 1, install absent or state not matching the
#   mode), exit 1 prints FAIL with the observed start check result.
#
# The driver reads files, pfctl and launchctl and runs ug_firewall_start_check
# in a subshell through the source tree. It never loads firewall rules or
# changes any file.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C02.07
proof_name=restart_policy_verified_before_exposure

skip() {
  printf 'skip %s %s: %s; external proof trigger: UG_FIREWALL_DISPOSABLE=1 tests/proof-drivers/firewall-reboot-policy.bash <restored|loader-absent|policy-dropped>\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: firewall-reboot-policy.bash <restored|loader-absent|policy-dropped>\n' >&2
  exit 64
}

trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# == 1)) || usage
mode=$1
case $mode in restored|loader-absent|policy-dropped) ;; *) usage ;; esac

[[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] || skip 'run on macOS'
[[ -x /sbin/pfctl && -x /bin/launchctl ]] || skip 'pfctl or launchctl is unavailable'
[[ ${UG_FIREWALL_DISPOSABLE:-} == 1 ]] || skip 'set UG_FIREWALL_DISPOSABLE=1 on a disposable proof Mac'

if [[ $EUID -ne 0 ]]; then
  /usr/bin/sudo -n /usr/bin/true >/dev/null 2>&1 || skip 'run as root or with passwordless sudo'
  root_cmd() { /usr/bin/sudo -n "$@"; }
else
  root_cmd() { "$@"; }
fi

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(CDPATH='' cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
[[ -f $repo/core/lib/base.bash && -f $repo/core/lib/firewall.bash ]] ||
  die "cannot find the firewall library in $repo"

conf=/opt/underground/pf-production.conf
loader=/opt/underground/pf-load-production
plist=/Library/LaunchDaemons/underground.firewall-production.plist
[[ -f $conf && ! -L $conf ]] || skip 'the disposable production firewall config is absent'

expected_rules() {
  cat <<'EOF'
pass in quick on lo0 all
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 22
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8377
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8377
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443
block return in quick proto tcp from any to any port 22
block return in quick proto udp from any to any port 8377
block return in quick proto tcp from any to any port 443
block return in quick all
EOF
}
normalize_rules() {
  sed 's/port = /port /g; s/[[:space:]]*$//; s/ keep state$//' | sed '/^[[:space:]]*$/d'
}
contains() {
  case $2 in
    *"$1"*) return 0 ;;
    *) return 1 ;;
  esac
}
line_equals() {
  printf '%s\n' "$2" | awk -v want="$1" '
    { line = $0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line); if (line == want) found = 1 }
    END { exit !found }
  '
}
read_anchor() {
  local raw rc=0
  raw=$(root_cmd /sbin/pfctl -a com.apple/opt-underground-prod -sr 2>&1) || rc=$?
  ANCHOR_RC=$rc
  ANCHOR_RAW=$raw
  if (( rc == 0 )); then
    ANCHOR_NORM=$(printf '%s\n' "$raw" | normalize_rules)
  else
    ANCHOR_NORM=''
  fi
}
run_start_check() {
  local out rc=0
  out=$(root_cmd /bin/bash -c '
    repo=$1
    source "$repo/core/lib/base.bash" || exit 70
source "$repo/core/lib/launchd.bash" || exit 70
    source "$repo/core/lib/firewall.bash" || exit 70
    ug_root_prefix=""
    cfg_folder=/opt/underground
    ug_trusted_owner=root
    ug_record_all=("pfconf /opt/underground/pf-production.conf")
    ug_firewall_start_check
  ' bash "$repo" 2>&1) || rc=$?
  START_RC=$rc
  START_TEXT=$out
}
capture_anchor() {
  read_anchor
  BEFORE_ANCHOR_RC=$ANCHOR_RC
  BEFORE_ANCHOR_NORM=$ANCHOR_NORM
}
assert_anchor_unchanged() {
  local what=$1
  read_anchor
  if (( ANCHOR_RC != BEFORE_ANCHOR_RC )) || [[ $ANCHOR_NORM != "$BEFORE_ANCHOR_NORM" ]]; then
    die "$what changed the production anchor rules"
  fi
}

expected=$(expected_rules)
case $mode in
  restored)
    [[ -f $loader && ! -L $loader ]] || skip 'the production loader is absent; stage restored with the loader present'
    [[ -f $plist && ! -L $plist ]] || skip 'the production plist is absent; stage restored with the plist present'
    read_anchor
    (( ANCHOR_RC == 0 )) || die "cannot read production anchor rules: $ANCHOR_RAW"
    [[ $ANCHOR_NORM == "$expected" ]] || die "production anchor rules differ: [$ANCHOR_NORM]"
    capture_anchor
    run_start_check
    (( START_RC == 0 )) || die "restored start check exited $START_RC instead of 0: $START_TEXT"
    [[ -z $START_TEXT ]] || die "restored start check was not quiet: $START_TEXT"
    assert_anchor_unchanged 'the restored start check'
    job=$(root_cmd /bin/launchctl print system/underground.firewall-production 2>&1) ||
      die "production LaunchDaemon job is not loaded after reboot: $job"
    line_equals 'path = /Library/LaunchDaemons/underground.firewall-production.plist' "$job" ||
      die 'loaded production job path differs from the protected plist'
    line_equals 'program = /opt/underground/pf-load-production' "$job" ||
      die 'loaded production job program differs from the production loader'
    line_equals '/opt/underground/pf-load-production' "$job" ||
      die 'loaded production job arguments lack the production loader'
    line_equals '--root' "$job" || die 'loaded production job arguments lack --root'
    line_equals '/opt/underground' "$job" || die 'loaded production job arguments lack the account root'
    ;;
  loader-absent)
    [[ ! -e $loader && ! -L $loader ]] || skip 'the production loader is present; stage loader-absent before reboot'
    [[ -f $plist && ! -L $plist ]] || skip 'the production plist is absent; stage loader-absent with the plist present'
    capture_anchor
    run_start_check
    (( START_RC == 77 )) || die "loader-absent start check exited $START_RC instead of 77: $START_TEXT"
    contains 'policy lost after restart' "$START_TEXT" ||
      die "loader-absent refusal does not name lost policy: $START_TEXT"
    contains 'restore loader then retest' "$START_TEXT" ||
      die "loader-absent refusal does not say to restore the loader: $START_TEXT"
    assert_anchor_unchanged 'the loader-absent start check'
    ;;
  policy-dropped)
    [[ -f $loader && ! -L $loader && -f $plist && ! -L $plist ]] ||
      skip 'the loader or plist is absent; stage policy-dropped with both present'
    read_anchor
    if (( ANCHOR_RC == 0 )) && [[ $ANCHOR_NORM == "$expected" ]]; then
      skip 'the production anchor is still exact; stage policy-dropped before running'
    fi
    capture_anchor
    run_start_check
    (( START_RC == 77 )) || die "policy-dropped start check exited $START_RC instead of 77: $START_TEXT"
    if ! contains 'restore firewall before exposure' "$START_TEXT" &&
       ! contains 'policy lost after restart' "$START_TEXT"; then
      die "policy-dropped refusal does not name the firewall restore: $START_TEXT"
    fi
    assert_anchor_unchanged 'the policy-dropped start check'
    ;;
esac

printf 'PASS %s %s\n' "$case_name" "$proof_name"
