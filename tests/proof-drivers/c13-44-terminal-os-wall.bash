#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.44
PROOF_NAME=terminal_os_wall_denies_private_access
TRIGGER='a plain non-owner terminal account against installed owner config, secret, managed release and home link'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
c13_require_root
[[ -n ${UG_PROOF_SECRET:-} && -f $UG_PROOF_SECRET ]] ||
  c13_skip 'UG_PROOF_SECRET is not a configured secret file path'
[[ -n ${UG_PROOF_STORE_FILE:-} && -f $UG_PROOF_STORE_FILE ]] ||
  c13_skip 'UG_PROOF_STORE_FILE is not a placed file in the managed release'
[[ -n ${UG_PROOF_HOME_LINK:-} && -L $UG_PROOF_HOME_LINK ]] ||
  c13_skip 'UG_PROOF_HOME_LINK is not a placed home link'
[[ -f $C13_ROOT/owner/host.yml ]] ||
  c13_skip "the owner config is missing at $C13_ROOT/owner/host.yml"

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-44.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-44.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

digest() {
  /usr/bin/ruby -rdigest -e 'print Digest::SHA256.file(ARGV.fetch(0)).hexdigest' "$1"
}
owner_before=$(digest "$C13_ROOT/owner/host.yml") || c13_die 'cannot hash the owner config'
secret_before=$(digest "$UG_PROOF_SECRET") || c13_die 'cannot hash the secret'
store_before=$(digest "$UG_PROOF_STORE_FILE") || c13_die 'cannot hash the managed release file'
link_target=$(readlink "$UG_PROOF_HOME_LINK") || c13_die 'cannot read the home link'

c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die 'the owner config read was allowed'
c13_deny_read "$UG_PROOF_SECRET" || c13_die 'the secret read was allowed'
c13_deny_write "$UG_PROOF_STORE_FILE" || c13_die 'the managed release write was allowed'
c13_deny_replace "$UG_PROOF_HOME_LINK" || c13_die 'the home link replacement was allowed'

[[ $(digest "$C13_ROOT/owner/host.yml") == "$owner_before" ]] || c13_die 'the owner config changed'
[[ $(digest "$UG_PROOF_SECRET") == "$secret_before" ]] || c13_die 'the secret changed'
[[ $(digest "$UG_PROOF_STORE_FILE") == "$store_before" ]] || c13_die 'the managed release changed'
[[ -L $UG_PROOF_HOME_LINK ]] || c13_die 'the home link disappeared'
[[ $(readlink "$UG_PROOF_HOME_LINK") == "$link_target" ]] || c13_die 'the home link target changed'
c13_pass
