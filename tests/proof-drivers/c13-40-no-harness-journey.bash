#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.40
PROOF_NAME=no_harness_journey_walls_and_api
TRIGGER='fresh installed non-root account with OMP, OpenCode, Hermes and Automation absent and owner files denied by the OS'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
for name in omp opencode hermes; do
  found=$(c13_harness_path "$name" ignore-env 2>/dev/null || true)
  [[ -z $found ]] ||
    c13_skip "harness $found is installed; use a fresh account without OMP, OpenCode, Hermes or Automation"
done
c13_automation_present &&
  c13_skip 'Automation is installed; use a fresh account without OMP, OpenCode, Hermes or Automation'
c13_require_root
[[ -n ${UG_PROOF_TOOL:-} && -x $UG_PROOF_TOOL ]] ||
  c13_skip 'UG_PROOF_TOOL is not an executable installed pinned tool'
[[ -n ${UG_PROOF_PLACED_FILE:-} ]] ||
  c13_skip 'UG_PROOF_PLACED_FILE is not a readable placed file'
c13_require_placed_file "$UG_PROOF_PLACED_FILE" 'placed file'
[[ -n ${UG_PROOF_SERVICE:-} ]] ||
  c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-40.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-40.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 1
"$UG_PROOF_TOOL" --version >/dev/null 2>&1 || c13_die 'the installed pinned tool version check failed'
c13_require_placed_file "$UG_PROOF_PLACED_FILE" 'placed file'
c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
c13_require_present "$C13_ROOT/owner/host.yml" 'owner config'
c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die 'the protected owner config is readable without walls'
if [[ -n ${UG_PROOF_SECRET:-} ]]; then
  c13_require_present "$UG_PROOF_SECRET" 'configured secret'
  c13_deny_read "$UG_PROOF_SECRET" || c13_die 'the configured secret is readable without walls'
fi
c13_pass
