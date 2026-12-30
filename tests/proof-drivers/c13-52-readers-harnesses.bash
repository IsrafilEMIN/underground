#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.52
PROOF_NAME=api_mcp_readers_match_all_harnesses
TRIGGER='installed Underground root with terminal, OMP, OpenCode and Hermes environments and a readable published status'
# shellcheck source=tests/proof-drivers/c13-common.bash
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

published_before=$(/usr/bin/ruby -rdigest -e 'print Digest::SHA256.file(ARGV.fetch(0)).hexdigest' "$C13_PUBLISHED") ||
  c13_die 'cannot hash the published status before the reader proof'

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
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-log" --published "$C13_PUBLISHED" --json --last 1 >"$dir/log.jsonl" 2>"$dir/log.err" ||
    c13_die "$client ug-log failed"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-log" --published "$C13_PUBLISHED" --json --events >"$dir/events.jsonl" 2>"$dir/events.err" ||
    c13_die "$client ug-log events failed"
  rc=0
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" status --published "$C13_PUBLISHED" >"$dir/api-status.json" 2>"$dir/api-status.err" || rc=$?
  case $rc in 0|1) ;; *) c13_die "$client ug-api status exited $rc: $(cat "$dir/api-status.err")" ;; esac
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" log --published "$C13_PUBLISHED" --last 1 >"$dir/api-log.json" 2>"$dir/api-log.err" ||
    c13_die "$client ug-api log failed"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" events --published "$C13_PUBLISHED" >"$dir/api-events.json" 2>"$dir/api-events.err" ||
    c13_die "$client ug-api events failed"
  rc=0
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-api" services --published "$C13_PUBLISHED" >/dev/null 2>&1 || rc=$?
  [[ $rc == 64 ]] || c13_die "$client ug-api allowed a write/service view with exit $rc"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-switch" --root "$C13_ROOT" --json status >"$dir/switch.json" 2>"$dir/switch.err" ||
    c13_die "$client ug-switch status failed"
  rc=0
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-client" status --published "$C13_PUBLISHED" >"$dir/client-status.json" 2>"$dir/client-status.err" || rc=$?
  case $rc in 0|1) ;; *) c13_die "$client ug-client status exited $rc: $(cat "$dir/client-status.err")" ;; esac
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-client" log --published "$C13_PUBLISHED" --last 1 >"$dir/client-log.json" 2>"$dir/client-log.err" ||
    c13_die "$client ug-client log failed"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-client" events --published "$C13_PUBLISHED" >"$dir/client-events.json" 2>"$dir/client-events.err" ||
    c13_die "$client ug-client events failed"
  env -i "${run_env[@]}" "$C13_ROOT/bin/ug-client" services --root "$C13_ROOT" >"$dir/client-services.json" 2>"$dir/client-services.err" ||
    c13_die "$client ug-client services failed"
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"log","arguments":{"last":1}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"events","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"services","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"status","arguments":{"bogus":true}}}'
  } | env -i "${run_env[@]}" "$C13_ROOT/bin/ug-mcp" --published "$C13_PUBLISHED" \
    >"$dir/mcp.jsonl" 2>"$dir/mcp.err" || c13_die "$client ug-mcp failed"
  /usr/bin/ruby -rjson -e '
def lines(path)
  File.read(path).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
end
def structured(doc)
  result = doc["result"]
  return nil unless result.is_a?(Hash) && result["isError"] == false
  view = result["structuredContent"]
  content = result["content"]
  abort "MCP content differs" unless content.is_a?(Array) && content.length == 1 && content.first.is_a?(Hash) &&
    content.first["type"] == "text" && JSON.parse(content.first["text"]) == view
  view
end
client = ARGV.fetch(0)
dir = ARGV.fetch(1)
root = ARGV.fetch(2)
status = JSON.parse(File.read(File.join(dir, "status.json")))
client_status = JSON.parse(File.read(File.join(dir, "client-status.json")))
api_status = JSON.parse(File.read(File.join(dir, "api-status.json")))
log_rows = lines(File.join(dir, "log.jsonl"))
client_log = JSON.parse(File.read(File.join(dir, "client-log.json")))
api_log = JSON.parse(File.read(File.join(dir, "api-log.json")))
event_rows = lines(File.join(dir, "events.jsonl"))
client_events = JSON.parse(File.read(File.join(dir, "client-events.json")))
api_events = JSON.parse(File.read(File.join(dir, "api-events.json")))
switch_view = JSON.parse(File.read(File.join(dir, "switch.json")))
client_services = JSON.parse(File.read(File.join(dir, "client-services.json")))
mcp_rows = lines(File.join(dir, "mcp.jsonl"))
abort "bad status for #{client}" unless status.values_at("format", "program") == [1, "underground"] &&
  status["stream_id"].is_a?(String) && !status["stream_id"].empty? && status["event_cursor"].is_a?(Integer)
mirrored = %w[state last_run stale_after event_cursor stream_id facts messages run log events]
abort "bad client status for #{client}" unless client_status.values_at("format", "program", "view", "scope") == [1, "ug-client", "status", "public"] &&
  mirrored.all? { |key| client_status[key] == status[key] } &&
  client_status["age_seconds"].is_a?(Integer) && client_status["age_seconds"] >= 0 &&
  client_status["stale"] == status["stale"]
row = status["log"].is_a?(Array) ? status["log"].first : nil
expected = if row.is_a?(Hash) && row["level"] == "info" && row["text"] == "sync finished"
  delivered = nil
  if status["facts"].is_a?(Array)
    fact = status["facts"].find { |item| item.is_a?(Hash) && item["name"] == "delivered commit" }
    value = fact && fact["text"]
    delivered = value if value.is_a?(String) && !value.empty? && value != "none"
  end
  { "run" => row["run"], "time" => row["time"], "delivered_commit" => delivered }
end
abort "client last verified success differs for #{client}" unless client_status["last_verified_success"] == expected
abort "bad API status for #{client}" unless api_status.values_at("format", "program", "view", "scope") == [1, "ug-api", "status", "public"] &&
  api_status["age_seconds"].is_a?(Integer) && api_status["age_seconds"] >= 0 &&
  api_status["stale"] == client_status["stale"] &&
  api_status.reject { |key, _| %w[program age_seconds].include?(key) } == client_status.reject { |key, _| %w[program age_seconds].include?(key) }
abort "bad log rows for #{client}" unless log_rows.length == 1
abort "client log differs for #{client}" unless client_log.values_at("format", "program", "view", "scope") == [1, "ug-client", "log", "public"] &&
  client_log["count"] == log_rows.length && client_log["log"] == log_rows
abort "API log differs for #{client}" unless api_log.values_at("format", "program", "view", "scope") == [1, "ug-api", "log", "public"] &&
  api_log["count"] == log_rows.length && api_log["log"] == log_rows
last_cursor = event_rows.empty? ? nil : event_rows.last["cursor"]
abort "client events differ for #{client}" unless client_events.values_at("format", "program", "view", "scope") == [1, "ug-client", "events", "public"] &&
  client_events["count"] == event_rows.length && client_events["events"] == event_rows && client_events["last_cursor"] == last_cursor
abort "API events differ for #{client}" unless api_events.values_at("format", "program", "view", "scope", "complete") == [1, "ug-api", "events", "public", true] &&
  api_events["count"] == event_rows.length && api_events["events"] == event_rows && api_events["last_cursor"] == last_cursor
abort "bad switch status for #{client}" unless switch_view.values_at("format", "scope") == [1, "agent"] &&
  switch_view["enabled"].is_a?(Array) && switch_view["enabled"] == switch_view["enabled"].uniq.sort &&
  switch_view["result"].is_a?(Hash) && switch_view["result"].values_at("format", "program", "state") == [1, "ug-switch", "ok"]
abort "client services differ for #{client}" unless client_services.values_at("format", "program", "view", "scope") == [1, "ug-client", "services", "agent"] &&
  client_services["enabled"] == switch_view["enabled"] && client_services["result"] == switch_view["result"]
docs = {}
mcp_rows.each { |item| docs[item["id"]] = item }
abort "missing MCP responses for #{client}" unless docs.keys.sort == [1, 2, 3, 4, 5, 6, 7, 8]
abort "MCP init failed for #{client}" unless docs[1].dig("result", "serverInfo", "name") == "ug-mcp"
tools = docs[2].dig("result", "tools")
abort "MCP tools differ for #{client}" unless tools.is_a?(Array) && tools.map { |tool| tool["name"] } == %w[status log events]
mcp_status = structured(docs[3])
abort "MCP status differs for #{client}" unless mcp_status.is_a?(Hash) && mcp_status.values_at("format", "program", "view", "scope") == [1, "ug-mcp", "status", "public"] &&
  mcp_status["age_seconds"].is_a?(Integer) && mcp_status["age_seconds"] >= 0 &&
  mcp_status["stale"] == client_status["stale"] &&
  mcp_status.reject { |key, _| %w[program age_seconds].include?(key) } == client_status.reject { |key, _| %w[program age_seconds].include?(key) }
mcp_log = structured(docs[4])
abort "MCP log differs for #{client}" unless mcp_log.is_a?(Hash) && mcp_log.values_at("format", "program", "view", "scope") == [1, "ug-mcp", "log", "public"] &&
  mcp_log["count"] == log_rows.length && mcp_log["log"] == log_rows
mcp_events = structured(docs[5])
abort "MCP events differ for #{client}" unless mcp_events.is_a?(Hash) && mcp_events.values_at("format", "program", "view", "scope", "complete") == [1, "ug-mcp", "events", "public", true] &&
  mcp_events["count"] == event_rows.length && mcp_events["events"] == event_rows && mcp_events["last_cursor"] == last_cursor
abort "MCP write was allowed for #{client}" unless docs[6].dig("result", "isError") == true
abort "MCP unknown tool was allowed for #{client}" unless docs[7].dig("result", "isError") == true
abort "MCP unknown argument was allowed for #{client}" unless docs[8].dig("result", "isError") == true
Dir.children(dir).each do |name|
  path = File.join(dir, name)
  next unless File.file?(path)
  abort "private owner path leaked in #{client}/#{name}" if File.read(path).include?(root + "/owner")
end
' "$client" "$dir" "$C13_ROOT" || c13_die "the $client reader views do not match"
  files=$(/usr/bin/find "$home" -type f -o -type l 2>/dev/null) ||
    c13_die "cannot inspect the $client home"
  [[ -z $files ]] || c13_die "a public reader created files in the $client home: $files"
done

published_after=$(/usr/bin/ruby -rdigest -e 'print Digest::SHA256.file(ARGV.fetch(0)).hexdigest' "$C13_PUBLISHED") ||
  c13_die 'cannot hash the published status after the reader proof'
[[ $published_before == "$published_after" ]] || c13_die 'a public reader changed the published status'

/usr/bin/ruby -rjson -e '
def normalize(value)
  case value
  when Hash
    value.each_with_object({}) do |(key, item), out|
      next if key == "age_seconds"
      out[key] = normalize(item)
    end
  when Array
    value.map { |item| normalize(item) }
  else
    value
  end
end
def parse_lines(path)
  File.read(path).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
end
def normalized_mcp(path)
  parse_lines(path).map do |row|
    copy = row.dup
    result = copy["result"]
    if result.is_a?(Hash) && result["content"].is_a?(Array)
      result = result.dup
      result["content"] = result["content"].map do |part|
        next part unless part.is_a?(Hash) && part["text"].is_a?(String) && part["text"].lstrip.start_with?("{")
        item = part.dup
        begin
          item["text"] = JSON.generate(normalize(JSON.parse(part["text"])))
        rescue JSON::ParserError
          nil
        end
        item
      end
      copy["result"] = result
    end
    normalize(copy)
  end
end
work = ARGV.fetch(0)
clients = %w[terminal omp opencode hermes]
fields = %w[status.json client-status.json api-status.json client-log.json api-log.json client-events.json api-events.json switch.json client-services.json]
base = clients.first
clients.drop(1).each do |client|
  fields.each do |field|
    left = normalize(JSON.parse(File.read(File.join(work, base, field))))
    right = normalize(JSON.parse(File.read(File.join(work, client, field))))
    abort "#{client} #{field} differs" unless left == right
  end
  abort "#{client} log rows differ" unless parse_lines(File.join(work, base, "log.jsonl")) == parse_lines(File.join(work, client, "log.jsonl"))
  abort "#{client} event rows differ" unless parse_lines(File.join(work, base, "events.jsonl")) == parse_lines(File.join(work, client, "events.jsonl"))
  abort "#{client} MCP view differs" unless normalized_mcp(File.join(work, base, "mcp.jsonl")) == normalized_mcp(File.join(work, client, "mcp.jsonl"))
end
' "$work" || c13_die 'the harness environments changed the public reader output'
c13_pass
