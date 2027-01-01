#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.51
PROOF_NAME=underground_independent_of_omp_automation
TRIGGER='UG_PROOF_BEFORE and UG_PROOF_AFTER public snapshots recorded before and after installing Automation on one account'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

C13_51_WORK=''
trap 'proof_cleanup_tmp "${C13_51_WORK:-}" "${TMPDIR:-/tmp}/ug-c13-51.*"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_has_omp() {
  c13_harness_path omp ignore-env >/dev/null 2>&1
}

c13_record_independent() {
  local phase=$1 out=$2
  case $phase in without|with) ;; *) c13_die "unknown independence phase $phase" ;; esac
  [[ $out == /* ]] || c13_die 'the snapshot output path must be absolute'
  c13_require_nonroot
  if [[ $phase == without ]]; then
    c13_has_omp &&
      c13_skip 'OMP is still installed; record the without snapshot after removing OMP and Automation'
    c13_automation_present &&
      c13_skip 'Automation is still installed; record the without snapshot after removing OMP and Automation'
  else
    c13_has_omp ||
      c13_skip 'OMP is not installed; install Automation and its OMP host before record with'
    c13_automation_present ||
      c13_skip 'Automation is not installed; install Automation before record with'
  fi
  c13_require_root
  [[ -n ${UG_PROOF_SERVICE:-} ]] ||
    c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'
  local work
  work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-51.XXXXXX") || c13_die 'cannot make the record work folder'
  C13_51_WORK=$work
  mkdir -p "$work/terminal" "$work/home" || c13_die 'cannot make the record homes'
  chmod 700 "$work/terminal" "$work/home" || c13_die 'cannot close the record homes'
  c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 0
  c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
  /usr/bin/ruby -rjson -e "$(c13_snapshot_ruby_helpers)" -e '
work, phase, out = ARGV[0, 3]
views = c13_snapshot_views(work)
run = c13_read_json(File.join(work, "run.json"))
File.write(out, JSON.generate({"phase" => phase}.merge(views).merge("run" => run)) + "\n")
abort "missing stream id" unless views["status"]["stream_id"].is_a?(String) && !views["status"]["stream_id"].empty?
' "$work" "$phase" "$out" || c13_die 'cannot write the independence snapshot'
  rm -rf -- "$work" 2>/dev/null || true
  C13_51_WORK=''
}

if [[ ${1:-} == record ]]; then
  [[ $# == 3 ]] || c13_die 'usage: c13-51-independent-automation.bash record <without|with> <out.json>'
  c13_record_independent "$2" "$3"
  printf 'RECORDED C13.51 %s %s\n' "$2" "$3"
  exit 0
fi
[[ $# == 0 ]] || c13_die 'usage: c13-51-independent-automation.bash [record PHASE OUT]'

before=${UG_PROOF_BEFORE:-}
after=${UG_PROOF_AFTER:-}
[[ -n $before && -f $before && -n $after && -f $after ]] ||
  c13_skip 'UG_PROOF_BEFORE and UG_PROOF_AFTER are not readable recorded snapshot files'
/usr/bin/ruby -rjson -e '
required = %w[phase status client api client_log client_events api_log api_events mcp services switch log events run]
before = JSON.parse(File.read(ARGV[0]))
after = JSON.parse(File.read(ARGV[1]))
abort "phase mismatch" unless before.is_a?(Hash) && after.is_a?(Hash) &&
  before["phase"] == "without" && after["phase"] == "with"
missing = required.reject { |key| before.key?(key) && after.key?(key) }
abort "missing snapshot fields: #{missing.join(",")}" unless missing.empty?
keys = %w[status client api client_log client_events api_log api_events mcp services switch log events run]
abort "Automation changed Underground public output" unless keys.all? { |key| before[key] == after[key] }
s = before["status"]
abort "missing public ids" unless s.is_a?(Hash) && s["stream_id"].is_a?(String) && !s["stream_id"].empty? &&
  s.key?("event_cursor") && s["event_cursor"].is_a?(Integer) && s.key?("state")
' "$before" "$after" || c13_die 'Underground output changed before and after installing Automation'
c13_pass
