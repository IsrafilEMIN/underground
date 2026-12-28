#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.52
PROOF_NAME=api_mcp_readers_match_all_harnesses
TRIGGER='installed Underground root with terminal, OMP, OpenCode and Hermes environments and a readable published status'
# shellcheck source=tests/proof-drivers/c13-52-readers-harnesses.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
c13_require_root
for name in omp opencode hermes; do
  if [[ $name == omp ]]; then
    enc=OMP_BIN
  elif [[ $name == opencode ]]; then
    enc=OPENCODE_BIN
  else
    enc=HERMES_BIN
  fi
  bin=$(c13_find_harness "$enc" "$name")
  "$bin" --version >/dev/null 2>&1 || c13_die "the installed $name binary version check failed"
done

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-52.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-52.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

for client in terminal omp opencode hermes; do
  home=$work/$client/home
  mkdir -p "$home/.omp" "$home/.config/opencode" "$home/.hermes" || c13_die "cannot make the $client home"
  chmod 700 "$home" || c13_die "cannot close the $client home"
  case $client in
    terminal)
      run_env=(HOME="$home" PATH="$C13_ROOT/bin:/usr/bin:/bin")
      ;;
    omp)
      run_env=(HOME="$home" PATH="$C13_ROOT/bin:/usr/bin:/bin" OMP_HOME="$home/.omp")
      ;;
    opencode)
      run_env=(HOME="$home" PATH="$C13_ROOT/bin:/usr/bin:/bin" OPENCODE_CONFIG="$home/.config/opencode/config.json" XDG_CONFIG_HOME="$home/.config")
      ;;
    hermes)
      run_env=(HOME="$home" PATH="$C13_ROOT/bin:/usr/bin:/bin" HERMES_HOME="$home/.hermes")
      ;;
  esac
  dir=$work/$client
  rc=0
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-status" --json --published "$C13_PUBLISHED" >"$dir/status.json" 2>"$dir/status.err" || rc=$?
  case $rc in 0|1) ;; *) c13_die "$client ug-status exited $rc: $(cat "$dir/status.err")" ;; esac
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-log" --published "$C13_PUBLISHED" --json --last 1 >"$dir/log.jsonl" ||
    c13_die "$client ug-log failed"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-log" --published "$C13_PUBLISHED" --json --events >"$dir/events.jsonl" ||
    c13_die "$client ug-log events failed"
  rc=0
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" status --published "$C13_PUBLISHED" >"$dir/api-status.json" ||
    rc=$?
  case $rc in 0|1) ;; *) c13_die "$client ug-api status exited $rc" ;; esac
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" log --published "$C13_PUBLISHED" >"$dir/api-log.json" ||
    c13_die "$client ug-api log failed"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" events --published "$C13_PUBLISHED" >"$dir/api-events.json" ||
    c13_die "$client ug-api events failed"
  rc=0
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" services --published "$C13_PUBLISHED" >/dev/null 2>&1 || rc=$?
  [[ $rc == 64 ]] || c13_die "$client ug-api allowed a write/service view with exit $rc"
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"log","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"events","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"services","arguments":{}}}'
  } | env -i "${run_env[@]}" "$C13_ROOT/bin/ug-mcp" --published "$C13_PUBLISHED" \
    >"$dir/mcp.jsonl" 2>"$dir/mcp.err" || c13_die "$client ug-mcp failed"
  /usr/bin/ruby -rjson -e '
client = ARGV.fetch(0)
dir = ARGV.fetch(1)
status = JSON.parse(File.read(File.join(dir, "status.json")))
api = JSON.parse(File.read(File.join(dir, "api-status.json")))
rows = File.readlines(File.join(dir, "mcp.jsonl")).map { |l| JSON.parse(l) }
docs = {}
rows.each { |row| docs[row["id"]] = row }
tools = docs[2].dig("result", "tools")
abort "MCP tools differ for #{client}" unless tools.is_a?(Array) && tools.map { |t| t["name"] } == %w[status log events]
abort "MCP allows writes for #{client}" unless docs[6].dig("result", "isError") == true &&
  docs[7].dig("result", "isError") == true
mcp_status = docs[3].dig("result", "structuredContent")
abort "API/MCP status ids differ for #{client}" unless api["stream_id"] == status["stream_id"] &&
  api["event_cursor"] == status["event_cursor"] &&
  mcp_status["stream_id"] == status["stream_id"] &&
  mcp_status["event_cursor"] == status["event_cursor"]
abort "API/MCP fields differ for #{client}" unless %w[state facts messages run log events last_run stale_after].all? { |k| api[k] == status[k] && mcp_status[k] == status[k] }
' "$client" "$dir" || c13_die "the $client reader views do not match"
done

/usr/bin/ruby -rjson -e '
work = ARGV.fetch(0)
normalize = lambda do |path|
  doc = JSON.parse(File.read(path))
  doc.delete("age_seconds")
  doc
end
base = normalize.call(File.join(work, "terminal", "status.json"))
base_api = normalize.call(File.join(work, "terminal", "api-status.json"))
%w[omp opencode hermes].each do |client|
  abort "#{client} status view differs" unless normalize.call(File.join(work, client, "status.json")) == base
  abort "#{client} API status differs" unless normalize.call(File.join(work, client, "api-status.json")) == base_api
end
' "$work" || c13_die 'the harness environments changed the public reader output'
c13_pass
