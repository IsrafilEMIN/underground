#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.48
PROOF_NAME=harness_swaps_preserve_ids_and_os_walls
TRIGGER='UG_PROOF_TRANSITIONS set to recorded no-harness, OMP, OpenCode, Hermes and removed public snapshots from one account'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

C13_48_WORK=''
trap 'proof_cleanup_tmp "${C13_48_WORK:-}" "${TMPDIR:-/tmp}/ug-c13-48.*"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

c13_harness_list() {
  local out='' found name
  for name in omp opencode hermes; do
    found=$(c13_harness_path "$name" ignore-env 2>/dev/null || true)
    if [[ -n $found && -f $found && -x $found ]]; then
      out="${out:+$out,}$name"
    fi
  done
  printf '%s\n' "$out"
}

c13_record_transition() {
  local phase=$1 out=$2
  case $phase in none|omp|opencode|hermes|removed) ;; *) c13_die "unknown transition phase $phase" ;; esac
  [[ $out == /* ]] || c13_die 'the transition output path must be absolute'
  c13_require_nonroot
  c13_require_root
  local work rc=0 status harnesses
  work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-48.XXXXXX") || c13_die 'cannot make the record work folder'
  C13_48_WORK=$work
  c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 0
  c13_require_present "$C13_ROOT/owner/host.yml" 'owner config'
  c13_deny_read "$C13_ROOT/owner/host.yml" ||
    c13_die 'the OS wall allowed reading the owner config during the harness swap'
  harnesses=$(c13_harness_list)
  /usr/bin/ruby -rjson -e "$(c13_snapshot_ruby_helpers)" -e '
work, phase, harnesses, out = ARGV[0, 4]
harnesses = harnesses.split(",").reject(&:empty?).sort
views = c13_snapshot_views(work)
status = views["status"]
abort "missing public stream id" unless status["stream_id"].is_a?(String) && !status["stream_id"].empty?
doc = {
  "phase" => phase,
  "harnesses" => harnesses,
  "stream_id" => status["stream_id"],
  "state" => status["state"],
  "run" => status["run"],
  "event_cursor" => status["event_cursor"],
  "occurrences" => Array(status["messages"]).map { |m| [m["id"], m["occurrence_id"]] }.sort,
  "wall_ok" => true
}.merge(views)
File.write(out, JSON.generate(doc) + "\n")
' "$work" "$phase" "$harnesses" "$out" || c13_die 'cannot write the transition snapshot'
  rm -rf -- "$work" 2>/dev/null || true
  C13_48_WORK=''
}

if [[ ${1:-} == record ]]; then
  [[ $# == 3 ]] || c13_die 'usage: c13-48-harness-swap.bash record <none|omp|opencode|hermes|removed> <out.json>'
  c13_record_transition "$2" "$3"
  printf 'RECORDED C13.48 %s %s\n' "$2" "$3"
  exit 0
fi
[[ $# == 0 ]] || c13_die 'usage: c13-48-harness-swap.bash [record PHASE OUT]'

trans=${UG_PROOF_TRANSITIONS:-}
[[ -n $trans && -d $trans ]] ||
  c13_skip 'UG_PROOF_TRANSITIONS is not a directory of recorded transitions'
for phase in none omp opencode hermes removed; do
  [[ -f $trans/$phase.json ]] ||
    c13_skip "the recorded $phase transition is missing at $trans/$phase.json"
done
/usr/bin/ruby -rjson -e '
dir = ARGV.fetch(0)
phases = %w[none omp opencode hermes removed]
required = %w[stream_id state run event_cursor occurrences wall_ok harnesses status client api client_log client_events api_log api_events mcp services switch log events]
docs = {}
phases.each do |phase|
  path = File.join(dir, "#{phase}.json")
  abort "missing phase file #{phase}" unless File.file?(path) && !File.symlink?(path)
  doc = JSON.parse(File.read(path))
  abort "phase mismatch for #{phase}" unless doc.is_a?(Hash) && doc["phase"] == phase
  missing = required.reject { |key| doc.key?(key) }
  abort "phase snapshots missing fields for #{phase}: #{missing.join(",")}" unless missing.empty?
  abort "OS wall failed in #{phase}" unless doc["wall_ok"] == true
  hs = doc["harnesses"]
  abort "bad harness list in #{phase}" unless hs.is_a?(Array)
  expected = phase == "none" || phase == "removed" ? [] : [phase]
  abort "harness list #{hs.inspect} does not match #{phase}" unless hs == expected
  abort "missing ids for #{phase}" unless doc["stream_id"].is_a?(String) && !doc["stream_id"].empty? &&
    doc["state"].is_a?(String) && doc["run"].is_a?(String) &&
    doc["event_cursor"].is_a?(Integer) && doc["occurrences"].is_a?(Array)
  docs[phase] = doc
end
stable = docs.values.map { |d| [d["stream_id"], d["state"], d["run"], d["event_cursor"], d["occurrences"]] }
abort "public ids or status changed across harness transitions: #{stable.inspect}" unless stable.uniq.length == 1
views = docs.values.map { |d|
  d.reject { |key, _| %w[phase harnesses wall_ok stream_id state run event_cursor occurrences].include?(key) }
}
abort "public reader views changed across harness transitions" unless views.uniq.length == 1
' "$trans" || c13_die 'the harness transitions do not preserve public ids, status and OS walls'
c13_pass
