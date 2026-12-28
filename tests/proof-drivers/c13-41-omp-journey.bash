#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.41
PROOF_NAME=omp_separate_native_journey_and_wall
TRIGGER='installed OMP 19.8.12 with an owner-repository native config on a separate installed account'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
bin=$(c13_find_harness OMP_BIN omp)
version_output=$("$bin" --version 2>/dev/null) || c13_skip 'the installed OMP binary did not report a version'
[[ $version_output == *19.8.12* ]] ||
  c13_skip "OMP 19.8.12 is required, found: $version_output"
config=${UG_PROOF_CONFIG:-$HOME/.omp/agent/config.yml}
rules=${UG_PROOF_RULES:-$HOME/.agents/AGENTS.md}
[[ -f $config && ! -L $config && -r $config ]] ||
  c13_skip "the owner-repository OMP native config is missing at $config"
[[ -f $rules && ! -L $rules && -r $rules ]] ||
  c13_skip "the owner-repository OMP rules are missing at $rules"
c13_require_root
[[ -n ${UG_PROOF_SERVICE:-} ]] ||
  c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-41.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-41.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 1
c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die 'the protected owner config is readable through OMP'
if [[ -n ${UG_PROOF_EVIDENCE:-} ]]; then
  /usr/bin/ruby -rjson -e '
File.write(ARGV[0], JSON.generate("case" => "C13.41", "harness" => "omp", "version" => "19.8.12",
  "journey" => true, "api" => true, "wall" => true) + "\n")
' "$UG_PROOF_EVIDENCE" || c13_die 'cannot write the separate OMP evidence file'
fi
c13_pass
