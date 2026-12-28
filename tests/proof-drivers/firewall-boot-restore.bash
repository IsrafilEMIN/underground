#!/bin/bash
# Case C02.02 firewall_restored_before_remote_exposure
# Post-boot read-only proof driver for the production firewall.
#
# Usage:
#   firewall-boot-restore.bash
#
# External trigger and preconditions:
#   On a disposable Mac install the production account and firewall
#   (ug-setup install), reboot, and stop at the login window without signing
#   in to the desktop. Wait for launchd to start
#   underground.firewall-production (RunAtLoad, then every 30 s), then run
#   this driver as root or with passwordless sudo:
#     sudo /path/to/tests/proof-drivers/firewall-boot-restore.bash
#   The driver verifies the installed production config, loader and LaunchDaemon
#   plist (modes, owner and content), the loaded launchd job, that pf anchor
#   com.apple/opt-underground-prod equals the 11 approved rules after pfctl
#   normalization, and that the installed loader exits 0 for
#   --root /opt/underground. Exit 0 prints PASS, exit 77 prints skip (not
#   Darwin, no root/sudo, production files or daemon absent), exit 1 prints
#   FAIL with the first mismatch.
#
# The driver reads files, launchctl and pfctl only; the loader is run last in
# verify mode. It never installs, enables, bootstraps or reboots anything.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C02.02
proof_name=firewall_restored_before_remote_exposure

skip() {
  printf 'skip %s %s: %s; external proof trigger: sudo tests/proof-drivers/firewall-boot-restore.bash\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: firewall-boot-restore.bash\n' >&2
  exit 64
}

work=''
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    case $work in
      */ug-firewall-boot-restore.*) rm -rf -- "$work" 2>/dev/null || true ;;
    esac
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# == 0)) || usage
[[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] || skip 'run on macOS'
[[ -x /sbin/pfctl && -x /bin/launchctl ]] || skip 'pfctl or launchctl is unavailable'

if [[ $EUID -ne 0 ]]; then
  /usr/bin/sudo -n /usr/bin/true >/dev/null 2>&1 || skip 'run as root or with passwordless sudo'
  root_cmd() { /usr/bin/sudo -n "$@"; }
else
  root_cmd() { "$@"; }
fi

conf=/opt/underground/pf-production.conf
loader=/opt/underground/pf-load-production
plist=/Library/LaunchDaemons/underground.firewall-production.plist
for p in "$conf" "$loader" "$plist"; do
  [[ -f $p && ! -L $p ]] || skip "production firewall file $p is absent"
done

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
assert_file() {
  local path=$1 want_mode=$2 what=$3 mode owner
  mode=$(root_cmd /usr/bin/stat -f '%Lp' -- "$path" 2>/dev/null) || die "cannot read the mode of $what $path"
  [[ $mode == "$want_mode" ]] || die "$what $path has mode $mode, expected $want_mode"
  owner=$(root_cmd /usr/bin/stat -f '%Su:%Sg' -- "$path" 2>/dev/null) || die "cannot read the owner of $what $path"
  [[ $owner == root:* ]] || die "$what $path is owned by $owner, expected root"
}

assert_file "$conf" 444 'production firewall config'
assert_file "$loader" 555 'production firewall loader'
assert_file "$plist" 644 'production firewall LaunchDaemon plist'

expected=$(expected_rules)
conf_text=$(root_cmd /bin/cat "$conf" 2>/dev/null) || die "cannot read $conf"
[[ $conf_text == "$expected" ]] || die "$conf does not match the approved production rules"
loader_text=$(root_cmd /bin/cat "$loader" 2>/dev/null) || die "cannot read $loader"
contains 'mode=production' "$loader_text" || die "$loader is not rendered in production mode"
contains 'anchor=com.apple/opt-underground-prod' "$loader_text" || die "$loader does not name the production anchor"
contains 'conf=$root/pf-production.conf' "$loader_text" || die "$loader does not name the production config"
plist_text=$(root_cmd /bin/cat "$plist" 2>/dev/null) || die "cannot read $plist"
contains '<string>underground.firewall-production</string>' "$plist_text" || die "$plist has no production label"
contains '<string>/opt/underground/pf-load-production</string>' "$plist_text" || die "$plist does not run the production loader"
contains '<string>--root</string>' "$plist_text" || die "$plist does not pass --root"
contains '<string>/opt/underground</string>' "$plist_text" || die "$plist does not root at /opt/underground"
contains '<key>RunAtLoad</key>' "$plist_text" || die "$plist does not set RunAtLoad"
contains '<true/>' "$plist_text" || die "$plist does not set RunAtLoad true"
contains '<integer>30</integer>' "$plist_text" || die "$plist does not check every 30 seconds"
contains '<string>/var/log/underground.firewall-production.log</string>' "$plist_text" || die "$plist does not name its log"

job=$(root_cmd /bin/launchctl print system/underground.firewall-production 2>&1) ||
  skip 'production LaunchDaemon job is not loaded'
contains 'path = /Library/LaunchDaemons/underground.firewall-production.plist' "$job" ||
  die 'loaded production job path differs from the protected plist'
contains 'program = /opt/underground/pf-load-production' "$job" ||
  die 'loaded production job program differs from the production loader'
contains '/opt/underground/pf-load-production' "$job" ||
  die 'loaded production job arguments lack the production loader'
contains '--root' "$job" || die 'loaded production job arguments lack --root'
contains '/opt/underground' "$job" || die 'loaded production job arguments lack the account root'

raw=$(root_cmd /sbin/pfctl -a com.apple/opt-underground-prod -sr 2>&1) ||
  die "cannot read production anchor rules: $raw"
actual=$(printf '%s\n' "$raw" | normalize_rules)
[[ $actual == "$expected" ]] || die "production anchor rules differ after reboot: [$actual]"

loader_out=$(root_cmd "$loader" --root /opt/underground 2>&1)
loader_rc=$?
(( loader_rc == 0 )) || die "production loader --root exited $loader_rc: $loader_out"
[[ -z $loader_out ]] || die "production loader --root was not quiet: $loader_out"

printf 'PASS %s %s\n' "$case_name" "$proof_name"
