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
#   plist (modes, root:wheel owner, exact protected content and template), the
#   loaded launchd job identity, that pf anchor com.apple/opt-underground-prod
#   equals the 11 approved rules after pfctl normalization, and that the
#   installed loader exits 0 quietly for --root /opt/underground while the
#   anchor remains exact. A missing production file on an installed record or
#   an unloaded daemon job is a failure, not a skip. Exit 0 prints PASS, exit
#   77 prints skip (not Darwin, no root/sudo, or production firewall not
#   installed), exit 1 prints FAIL with the first mismatch.
#
# The driver reads files, launchctl and pfctl and runs the production loader
# last in its verify/restore path. It never installs, enables, bootstraps or
# reboots anything.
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
record=/opt/underground/record

installed=0
for p in "$conf" "$loader" "$plist"; do
  [[ -e $p || -L $p ]] && installed=1
done
if [[ -f $record && ! -L $record ]]; then
  rec=$(root_cmd /bin/cat "$record" 2>/dev/null) || die "cannot read $record"
  case $rec in
    *'pfconf /opt/underground/pf-production.conf'*|*'pfloader /opt/underground/pf-load-production'*|*'pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist'*|*'anchor com.apple/opt-underground-prod'*) installed=1 ;;
  esac
fi
(( installed == 1 )) || skip 'the production firewall is not installed'
for p in "$conf" "$loader" "$plist"; do
  [[ -f $p && ! -L $p ]] || die "production firewall file $p is absent or not a plain file"
done

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(CDPATH='' cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
[[ -f $repo/core/lib/base.bash && -f $repo/core/lib/firewall.bash && -f $repo/core/lib/firewall-load ]] ||
  die "cannot find the firewall library in $repo"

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
assert_file() {
  local path=$1 want_mode=$2 what=$3 mode owner
  mode=$(root_cmd /usr/bin/stat -f '%Lp' -- "$path" 2>/dev/null) || die "cannot read the mode of $what $path"
  [[ $mode == "$want_mode" ]] || die "$what $path has mode $mode, expected $want_mode"
  owner=$(root_cmd /usr/bin/stat -f '%Su:%Sg' -- "$path" 2>/dev/null) || die "cannot read the owner of $what $path"
  [[ $owner == 'root:wheel' ]] || die "$what $path is owned by $owner, expected root:wheel"
}

assert_file "$conf" 444 'production firewall config'
assert_file "$loader" 555 'production firewall loader'
assert_file "$plist" 644 'production firewall LaunchDaemon plist'

expected=$(expected_rules)
conf_text=$(root_cmd /bin/cat "$conf" 2>/dev/null && printf x) || die "cannot read $conf"
conf_text=${conf_text%x}
[[ $conf_text == "${expected}"$'\n' ]] || die "$conf does not match the approved production rules with a trailing newline"
loader_text=$(root_cmd /bin/cat "$loader" 2>/dev/null) || die "cannot read $loader"
contains 'mode=production' "$loader_text" || die "$loader is not rendered in production mode"
contains 'anchor=com.apple/opt-underground-prod' "$loader_text" || die "$loader does not name the production anchor"
contains 'conf=$root/pf-production.conf' "$loader_text" || die "$loader does not name the production config"
plist_text=$(root_cmd /bin/cat "$plist" 2>/dev/null) || die "cannot read $plist"
contains '<key>Label</key>' "$plist_text" || die "$plist has no Label key"
contains '<string>underground.firewall-production</string>' "$plist_text" || die "$plist has no production label"
contains '<key>UserName</key>' "$plist_text" || die "$plist has no UserName key"
contains '<string>root</string>' "$plist_text" || die "$plist does not run as root"
contains '<string>/opt/underground/pf-load-production</string>' "$plist_text" || die "$plist does not run the production loader"
contains '<string>--root</string>' "$plist_text" || die "$plist does not pass --root"
contains '<string>/opt/underground</string>' "$plist_text" || die "$plist does not root at /opt/underground"
line_equals '<key>RunAtLoad</key>' "$plist_text" || die "$plist has no RunAtLoad key"
if ! printf '%s\n' "$plist_text" | awk '/<key>RunAtLoad<\/key>/ { getline; sub(/^[[:space:]]+/, "", $0); sub(/[[:space:]]+$/, "", $0); found = ($0 == "<true/>") } END { exit !found }'; then
  die "$plist does not set RunAtLoad true"
fi
line_equals '<key>StartInterval</key>' "$plist_text" || die "$plist has no StartInterval key"
if ! printf '%s\n' "$plist_text" | awk '/<key>StartInterval<\/key>/ { getline; sub(/^[[:space:]]+/, "", $0); sub(/[[:space:]]+$/, "", $0); found = ($0 == "<integer>30</integer>") } END { exit !found }'; then
  die "$plist does not check every 30 seconds"
fi
contains '<string>/var/log/underground.firewall-production.log</string>' "$plist_text" || die "$plist does not name its log"
contains '<string>/usr/bin:/bin:/usr/sbin:/sbin</string>' "$plist_text" || die "$plist does not set the fixed PATH"
got_args=$(printf '%s\n' "$plist_text" | awk '
  /<key>ProgramArguments<\/key>/ { in_args = 1; next }
  in_args && /<\/array>/ { in_args = 0; next }
  in_args {
    line = $0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line)
    if (line ~ /^<string>.*<\/string>$/) print line
  }
')
want_args=$'<string>/opt/underground/pf-load-production</string>\n<string>--root</string>\n<string>/opt/underground</string>'
[[ $got_args == "$want_args" ]] || die "$plist ProgramArguments do not exactly run the production loader with --root /opt/underground"

ug_root_prefix=''
cfg_folder=/opt/underground
ug_trusted_owner=root
ug_core_src=$repo/core
# shellcheck source=/dev/null
source "$repo/core/lib/base.bash" || die "cannot read $repo/core/lib/base.bash"
source "$repo/core/lib/launchd.bash" || die "cannot read $repo/core/lib/launchd.bash"
# shellcheck source=/dev/null
source "$repo/core/lib/firewall.bash" || die "cannot read $repo/core/lib/firewall.bash"
ug_firewall_prod_conf_check || die "$conf does not match the protected production config"
ug_firewall_prod_loader_check || die "$loader does not match the protected production loader"
ug_firewall_prod_daemon_check || die "$plist does not match the protected production LaunchDaemon plist"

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

raw=$(root_cmd /sbin/pfctl -a com.apple/opt-underground-prod -sr 2>&1) ||
  die "cannot read production anchor rules: $raw"
actual=$(printf '%s\n' "$raw" | normalize_rules)
[[ $actual == "$expected" ]] || die "production anchor rules differ after reboot: [$actual]"

loader_out=$(root_cmd "$loader" --root /opt/underground 2>&1)
loader_rc=$?
(( loader_rc == 0 )) || die "production loader --root exited $loader_rc: $loader_out"
[[ -z $loader_out ]] || die "production loader --root was not quiet: $loader_out"

raw=$(root_cmd /sbin/pfctl -a com.apple/opt-underground-prod -sr 2>&1) ||
  die "cannot read production anchor rules after loader verification: $raw"
actual=$(printf '%s\n' "$raw" | normalize_rules)
[[ $actual == "$expected" ]] || die "production anchor rules changed after loader verification: [$actual]"

printf 'PASS %s %s\n' "$case_name" "$proof_name"
