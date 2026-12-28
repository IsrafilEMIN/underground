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

c13_has_omp() {
  local candidate found
  for candidate in /opt/homebrew/bin/omp /usr/local/bin/omp /Library/Underground/code/bin/omp "$HOME/.local/bin/omp"; do
    if [[ -f $candidate && -x $candidate ]]; then return 0; fi
  done
  found=$(command -v omp 2>/dev/null || true)
  [[ -n $found && -f $found && -x $found ]]
}

c13_record_independent() {
  local phase=$1 out=$2
  case $phase in without|with) ;; *) c13_die "unknown independence phase $phase" ;; esac
  [[ $out == /* ]] || c13_die 'the snapshot output path must be absolute'
  c13_require_nonroot
  if [[ $phase == without ]] && c13_has_omp; then
    c13_skip 'OMP is still installed; record the without snapshot after removing OMP and Automation'
  fi
  if [[ $phase == with ]] && ! c13_has_omp; then
    c13_skip 'OMP is not installed; install Automation and its OMP host before record with'
  fi
  c13_require_root
  [[ -n ${UG_PROOF_SERVICE:-} ]] ||
    c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'
  local work rc=0
  work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-51.XXXXXX") || c13_die 'cannot make the record work folder'
  mkdir -p "$work/terminal" "$work/home" || c13_die 'cannot make the record homes'
  chmod 700 "$work/terminal" "$work/home" || c13_die 'cannot close the record homes'
  c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 0
  c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[0]))
client = JSON.parse(File.read(ARGV[1]))
api = JSON.parse(File.read(ARGV[2]))
run = JSON.parse(File.read(ARGV[3]))
log = File.read(ARGV[4]).lines.map { |l| JSON.parse(l) rescue nil }.compact
normalize = lambda do |doc|
  doc = doc.dup
  doc.delete("age_seconds")
  doc
end
out = {
  "phase" => ARGV[5],
  "status" => normalize.call(status),
  "client" => normalize.call(client),
  "api" => normalize.call(api),
  "log" => log,
  "run" => { "runner_exit" => run["runner_exit"], "child_exit" => run["child_exit"] }
}
File.write(ARGV[6], JSON.generate(out) + "\n")
abort "missing stream id" unless status["stream_id"].is_a?(String) && !status["stream_id"].empty?
' "$work/status.json" "$work/client.json" "$work/api.json" "$work/run.json" \
    "$work/log.jsonl" "$phase" "$out" || c13_die 'cannot write the independence snapshot'
  rm -rf -- "$work" 2>/dev/null || true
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
b = JSON.parse(File.read(ARGV[0]))
a = JSON.parse(File.read(ARGV[1]))
abort "phase mismatch" unless b["phase"] == "without" && a["phase"] == "with"
keys = %w[status client api log run]
abort "Automation changed Underground public output" unless keys.all? { |k| b[k] == a[k] }
s = b["status"]
abort "missing public ids" unless s["stream_id"].is_a?(String) && !s["stream_id"].empty? &&
  s.key?("event_cursor") && s.key?("state")
' "$before" "$after" || c13_die 'Underground output changed before and after installing Automation'
c13_pass
