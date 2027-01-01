#!/bin/bash
# On a disposable Darwin host with an existing _ugstage account, run from the repo:
# sudo -n /bin/bash tests/proof-drivers/validator-staging-identity.bash --case C04.38
# Repeat with --case C04.04. No installed files or accounts are changed.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
unset RUBYOPT RUBYLIB
umask 022
usage() { echo 'usage: validator-staging-identity.bash [--case C04.04|C04.38]' >&2; exit 1; }
case $# in
  0) row=C04.38 ;;
  2) [[ $1 == --case ]] || usage; row=$2 ;;
  *) usage ;;
esac
validator_lib=$(cd -P "$(dirname "${BASH_SOURCE[0]}")/../proof-lib" && pwd -P) || exit 70
# shellcheck source=tests/proof-lib/result.bash
source "$validator_lib/result.bash" || exit 70
proof_case_row "$validator_lib/cases/validator-staging.tsv" "$row" || usage
name=$PROOF_CASE_EFFECT
skip() { echo "skip $row $name: $1; external proof trigger: sudo -n /bin/bash tests/proof-drivers/validator-staging-identity.bash --case $row"; exit 77; }
fail() { echo "FAIL $row $name: $1" >&2; exit 1; }
[[ $(uname -s) == Darwin ]] || skip 'requires Darwin'
[[ $EUID == 0 ]] || skip 'requires root to select the staging account'
uid=$(id -u _ugstage 2>/dev/null) || skip 'missing _ugstage account'
[[ $uid != 0 ]] || fail '_ugstage is privileged'
[[ -x /usr/bin/ruby ]] || skip 'missing system Ruby'
[[ -x /usr/bin/sandbox-exec ]] || skip 'missing sandbox-exec'
[[ -x /usr/bin/sudo ]] || skip 'missing sudo'
repo=$(cd "$(dirname "$0")/../.." && pwd -P) || fail 'cannot resolve repo'
base=$(mktemp -d /private/tmp/ug-staging.XXXXXXXX) || fail 'cannot make fixture'
cleanup() {
  local rc=$? rm_rc=0 rm_err=''
  trap - EXIT
  rm_err=$(/bin/rm -rf -- "$base" 2>&1) || rm_rc=$?
  if (( rm_rc != 0 )); then
    printf 'FAIL %s %s: cannot remove fixture %s (exit %s): %s\n' \
      "$row" "$name" "$base" "$rm_rc" "$(printf '%s\n' "$rm_err" | /usr/bin/tail -n 20)" >&2
    if (( rc == 0 )); then rc=1; fi
  fi
  if (( rc != 0 )); then
    printf 'FAIL %s %s: staging proof failed with exit %s\n' "$row" "$name" "$rc" >&2
    exit "$rc"
  fi
  echo "PASS $row $name"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
mkdir -p "$base/source/owner" "$base/owner" "$base/config/.places-probe" "$base/tools/gh/2.0/bin"
cp -R "$repo/core/lib" "$base/lib"
printf 'owner only\n' >"$base/owner/private"
chmod 400 "$base/owner/private"
# These canaries are readable by the staging uid before sandboxing.
printf 'source only\n' >"$base/source/owner/private"
printf 'owner copy\n' >"$base/owner/copy"
printf 'approved\n' >"$base/config/.places-probe/settings.yml"
printf 'format: 1\ntools:\n  - name: gh\n    version: "2.0"\n    url: https://example.invalid/gh.zip\n    sha256: "%064d"\n' 1 >"$base/source/tools.yml"
printf 'places: [{from: settings.yml, validator: check}]\nowner_only: [owner]\n' >"$base/source/places.yml"
ln -s 2.0 "$base/tools/gh/current"
cat >"$base/tools/gh/2.0/bin/check" <<'RUBY'
#!/usr/bin/ruby
base, uid, staged = ARGV
exit 2 unless Process.uid == uid.to_i && Process.euid == uid.to_i && Process.euid != 0
exit 3 unless File.binread(staged) == "approved\n"
%w[source/owner/private owner/copy owner/private].each do |rel|
  begin
    File.binread(File.join(base, rel))
    exit 4
  rescue Errno::EACCES, Errno::EPERM
  end
end
RUBY
chmod 555 "$base/tools/gh/2.0/bin/check"
cat >"$base/probe.rb" <<'RUBY'
require 'places'
base, uid = ARGV
abort unless Process.euid == uid.to_i && Process.uid == uid.to_i
source = File.join(base, 'source')
abort unless File.readable?(File.join(source, 'owner/private')) && File.readable?(File.join(base, 'owner/copy'))
abort if File.readable?(File.join(base, 'owner/private'))
config = { 'account' => { 'name' => 'agent', 'owner' => 'owner', 'folder' => base },
           'validators' => { 'check' => { 'tool' => 'gh', 'program' => 'bin/check', 'args' => [base, uid], 'seconds' => 5 } } }
places = UG::Places.new(config, File.join(base, 'owner'), File.join(base, 'config'))
tools = places.send(:parse_tools, source)
entry = places.send(:parse_places, source, tools).fetch(:entries).first
staged = File.join(base, 'config/.places-probe/settings.yml')
places.send(:run_native_validator!, entry, staged, source)
# A validator that never ran would also accept the wrong input.
begin
  places.send(:run_native_validator!, entry, File.join(base, 'source/owner/private'), source)
  abort 'validator accepted an inaccessible argument'
rescue UG::Error => e
  raise unless e.code == 78 && e.message.include?('validation failed')
end
RUBY
chmod 755 "$base"
cd "$base"
probe_rc=0
probe_out=''
probe_out=$(/usr/bin/sudo -n -u _ugstage /usr/bin/env -i PATH=/usr/bin:/bin HOME=/var/empty TMPDIR=/var/empty /usr/bin/ruby -I "$base/lib" "$base/probe.rb" "$base" "$uid" 2>&1) || probe_rc=$?
if (( probe_rc != 0 )); then
  printf 'FAIL %s %s: staging probe exited %s: %s\n' \
    "$row" "$name" "$probe_rc" "$(printf '%s\n' "$probe_out" | /usr/bin/tail -n 20)" >&2
  exit "$probe_rc"
fi
