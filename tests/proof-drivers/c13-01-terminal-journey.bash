#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.01
PROOF_NAME=terminal_public_journey
TRIGGER='fresh installed Mac account with the pinned tool, placed file, enabled on-call service, fault and recovery in public history'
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

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-01.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-01.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 1
version_output=$("$UG_PROOF_TOOL" --version 2>/dev/null) || c13_die 'the installed pinned tool version check failed'
[[ -n $version_output ]] || c13_die 'the installed pinned tool printed no version'
if [[ -n ${UG_PROOF_TOOL_VERSION:-} ]]; then
  [[ $version_output == *"$UG_PROOF_TOOL_VERSION"* ]] ||
    c13_die "the installed tool version [$version_output] does not name $UG_PROOF_TOOL_VERSION"
fi
[[ -f $UG_PROOF_PLACED_FILE && -r $UG_PROOF_PLACED_FILE ]] ||
  c13_die 'the placed file is not readable through the agent home'
if [[ -n ${UG_PROOF_PLACED_TEXT:-} ]]; then
  [[ $(<"$UG_PROOF_PLACED_FILE") == "$UG_PROOF_PLACED_TEXT" ]] ||
    c13_die 'the placed file content differs from the expected bytes'
fi
c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
left=$(cd "$work/terminal" && find . -mindepth 1 -print | LC_ALL=C sort) ||
  c13_die 'cannot inspect the fresh terminal home'
[[ -z $left ]] || c13_die "the public terminal journey created client files: $left"
c13_pass
