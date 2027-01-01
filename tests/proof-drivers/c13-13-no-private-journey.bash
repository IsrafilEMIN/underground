#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.13
PROOF_NAME=journey_no_private_reads
TRIGGER='installed agent account with owner config, store and secrets unreadable and public fault and recovery recorded'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
c13_require_root
[[ -n ${UG_PROOF_TOOL:-} && -x $UG_PROOF_TOOL ]] ||
  c13_skip 'UG_PROOF_TOOL is not an executable installed pinned tool'
[[ -n ${UG_PROOF_PLACED_FILE:-} ]] ||
  c13_skip 'UG_PROOF_PLACED_FILE is not a readable placed file'
c13_require_placed_file "$UG_PROOF_PLACED_FILE" 'placed file'
[[ -n ${UG_PROOF_SERVICE:-} ]] ||
  c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'
c13_require_present "$C13_ROOT/owner/host.yml" 'owner config'

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-13.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-13.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 1
"$UG_PROOF_TOOL" --version >/dev/null 2>&1 || c13_die 'the installed pinned tool version check failed'
c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
c13_require_placed_file "$UG_PROOF_PLACED_FILE" 'placed file'
real=$C13_PLACED_REAL
c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die 'the owner config is readable by the terminal account'
if [[ -n ${UG_PROOF_SECRET:-} ]]; then
  c13_require_present "$UG_PROOF_SECRET" 'configured secret'
  c13_deny_read "$UG_PROOF_SECRET" || c13_die 'the configured secret is readable by the terminal account'
fi
c13_deny_write "$real" || c13_die 'the placed store file is writable by the terminal account'
for file in "$work"'/'*.json "$work"'/'*.jsonl "$work"'/'*.err; do
  [[ -f $file ]] || continue
  if grep -qF "$C13_ROOT/owner" "$file" 2>/dev/null; then
    c13_die 'a reader output contains the private owner path'
  fi
  if [[ -n ${UG_PROOF_PRIVATE_TOKEN:-} ]] && grep -qF "$UG_PROOF_PRIVATE_TOKEN" "$file" 2>/dev/null; then
    c13_die 'a reader output leaked the private token'
  fi
done
c13_pass
