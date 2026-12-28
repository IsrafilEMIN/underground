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

c13_harness_list() {
  local out='' candidate found name
  for name in omp opencode hermes; do
    found=''
    case $name in
      omp) candidates=(/opt/homebrew/bin/omp /usr/local/bin/omp /Library/Underground/code/bin/omp "$HOME/.local/bin/omp") ;;
      opencode) candidates=(/opt/homebrew/bin/opencode /usr/local/bin/opencode "$HOME/.local/bin/opencode" "$HOME/.opencode/bin/opencode") ;;
      hermes) candidates=(/opt/homebrew/bin/hermes /usr/local/bin/hermes "$HOME/.local/bin/hermes" "$HOME/.hermes/bin/hermes") ;;
    esac
    for candidate in "${candidates[@]}"; do
      if [[ -f $candidate && -x $candidate ]]; then found=$candidate; break; fi
    done
    [[ -n $found ]] || found=$(command -v "$name" 2>/dev/null || true)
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
  local work rc=0 status harnesses wall=0
  work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-48.XXXXXX") || c13_die 'cannot make the record work folder'
  mkdir -p "$work/home" || c13_die 'cannot make the record home'
  chmod 700 "$work/home" || c13_die 'cannot close the record home'
  status=$(env -i HOME="$work/home" PATH="$C13_ROOT/bin:/usr/bin:/bin" \
    "$C13_ROOT/bin/ug-status" --json --published "$C13_PUBLISHED" 2>"$work/status.err") || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-status exited $rc: $(cat "$work/status.err")" ;; esac
  printf '%s\n' "$status" >"$work/status.json" || c13_die 'cannot save the transition status'
  if [[ -f $C13_ROOT/owner/host.yml ]] && ! c13_deny_read "$C13_ROOT/owner/host.yml" >/dev/null 2>&1; then
    c13_die 'the OS wall allowed reading the owner config during the harness swap'
  fi
  wall=1
  harnesses=$(c13_harness_list)
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[0]))
out = {
  "phase" => ARGV[1],
  "harnesses" => ARGV[2].split(",").reject(&:empty?).sort,
  "stream_id" => status["stream_id"],
  "state" => status["state"],
  "run" => status["run"],
  "event_cursor" => status["event_cursor"],
  "occurrences" => Array(status["messages"]).map { |m| [m["id"], m["occurrence_id"]] }.sort,
  "wall_ok" => ARGV[3] == "1"
}
File.write(ARGV[4], JSON.generate(out) + "\n")
status_stream = out["stream_id"]
abort "missing public stream id" unless status_stream.is_a?(String) && !status_stream.empty?
' "$work/status.json" "$phase" "$harnesses" "$wall" "$out" || c13_die 'cannot write the transition snapshot'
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
docs = {}
phases.each do |phase|
  doc = JSON.parse(File.read(File.join(dir, "#{phase}.json")))
  abort "phase mismatch for #{phase}" unless doc["phase"] == phase
  abort "phase snapshots missing ids for #{phase}" unless %w[stream_id state run event_cursor].all? { |k| doc.key?(k) }
  abort "OS wall failed in #{phase}" unless doc["wall_ok"] == true
  hs = doc["harnesses"]
  abort "bad harness list in #{phase}" unless hs.is_a?(Array)
  expected = phase == "none" || phase == "removed" ? [] : [phase]
  abort "harness list #{hs.inspect} does not match #{phase}" unless hs == expected
  docs[phase] = doc
end
ids = docs.values.map { |d| [d["stream_id"], d["state"], d["run"], d["event_cursor"], d["occurrences"]] }
abort "public ids or status changed across harness transitions: #{ids.inspect}" unless ids.uniq.length == 1
' "$trans" || c13_die 'the harness transitions do not preserve public ids, status and OS walls'
c13_pass
