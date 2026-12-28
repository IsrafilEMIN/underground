#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.42
PROOF_NAME=opencode_separate_native_journey_and_wall
TRIGGER='installed OpenCode 2.6.7 with an owner-repository native config and rules on a separate installed account'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
bin=$(c13_find_harness OPENCODE_BIN opencode)
version_output=$("$bin" --version 2>/dev/null) || c13_skip 'the installed OpenCode binary did not report a version'
[[ $version_output == *2.6.7* ]] ||
  c13_skip "OpenCode 2.6.7 is required, found: $version_output"
config=${UG_PROOF_CONFIG:-$HOME/.config/opencode/config.json}
rules=${UG_PROOF_RULES:-$HOME/.agents/AGENTS.md}
[[ -f $config && ! -L $config && -r $config ]] ||
  c13_skip "the owner-repository OpenCode native config is missing at $config"
[[ -f $rules && ! -L $rules && -r $rules ]] ||
  c13_skip "the owner-repository OpenCode rules are missing at $rules"
c13_require_root
[[ -n ${UG_PROOF_SERVICE:-} ]] ||
  c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-42.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-42.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 1
c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die 'the protected owner config is readable through OpenCode'
if [[ -n ${UG_PROOF_EVIDENCE:-} ]]; then
  /usr/bin/ruby -rjson -e '
File.write(ARGV[0], JSON.generate("case" => "C13.42", "harness" => "opencode", "version" => "2.6.7",
  "journey" => true, "api" => true, "wall" => true) + "\n")
' "$UG_PROOF_EVIDENCE" || c13_die 'cannot write the separate OpenCode evidence file'
fi
c13_pass
