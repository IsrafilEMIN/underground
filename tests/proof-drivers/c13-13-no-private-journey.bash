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
[[ -n ${UG_PROOF_PLACED_FILE:-} && -r $UG_PROOF_PLACED_FILE ]] ||
  c13_skip 'UG_PROOF_PLACED_FILE is not a readable placed file'
[[ -n ${UG_PROOF_SERVICE:-} ]] ||
  c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'
[[ -f $C13_ROOT/owner/host.yml ]] ||
  c13_skip "the owner config is missing at $C13_ROOT/owner/host.yml"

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
[[ -f $UG_PROOF_PLACED_FILE ]] || c13_die 'the placed file disappeared'
real=$(/usr/bin/ruby -e 'puts File.realpath(ARGV.fetch(0))' "$UG_PROOF_PLACED_FILE") ||
  c13_die 'cannot resolve the placed file path'
case $real in
  "$C13_ROOT"/config/current/*) ;;
  *) c13_die "the placed file does not resolve through the protected store: $real" ;;
esac
c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die 'the owner config is readable by the terminal account'
if [[ -n ${UG_PROOF_SECRET:-} ]]; then
  c13_deny_read "$UG_PROOF_SECRET" || c13_die 'the configured secret is readable by the terminal account'
fi
c13_deny_write "$real" || c13_die 'the placed store file is writable by the terminal account'
for file in "$work/status.json" "$work/client.json" "$work/api.json" "$work/mcp.jsonl"; do
  [[ $file != *"$C13_ROOT/owner"* ]] || c13_die 'a reader output contains the private owner path'
done
if [[ -n ${UG_PROOF_PRIVATE_TOKEN:-} ]]; then
  for file in "$work/status.json" "$work/client.json" "$work/api.json" "$work/mcp.jsonl"; do
    if grep -q "$UG_PROOF_PRIVATE_TOKEN" "$file" 2>/dev/null; then
      c13_die 'a reader output leaked the private token'
    fi
  done
fi
c13_pass
