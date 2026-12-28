#!/bin/bash
# Shared helpers for the deferred C13 installed-account proof drivers.
# Drivers print PASS <case> <proof> on success, skip <case> <proof>: <reason>;
# external proof trigger: <trigger> with exit 77 when preconditions are absent,
# and FAIL <case> <proof>: <reason> with exit 1 on a real failure.

c13_skip() {
  printf 'skip %s %s: %s; external proof trigger: %s\n' \
    "$CASE_NAME" "$PROOF_NAME" "$1" "$TRIGGER" >&2
  exit 77
}

c13_die() {
  printf 'FAIL %s %s: %s\n' "$CASE_NAME" "$PROOF_NAME" "$1" >&2
  exit 1
}

c13_pass() {
  printf 'PASS %s %s\n' "$CASE_NAME" "$PROOF_NAME"
  exit 0
}

c13_require_nonroot() {
  [[ ${EUID:-$(id -u)} -ne 0 ]] ||
    c13_skip 'root bypasses OS permissions; run as a non-root account'
}

c13_require_root() {
  C13_ROOT=${UG_PROOF_ROOT:-/opt/underground}
  [[ $C13_ROOT == /* && -d $C13_ROOT/config/current && -x $C13_ROOT/bin/ug-status &&
     -x $C13_ROOT/bin/ug-log && -x $C13_ROOT/bin/ug-client &&
     -x $C13_ROOT/bin/ug-api && -x $C13_ROOT/bin/ug-mcp && -x $C13_ROOT/bin/ug-run ]] ||
    c13_skip "installed Underground commands are missing under $C13_ROOT"
  C13_PUBLISHED=${UG_PROOF_PUBLISHED:-/Users/Shared/underground-status/underground.json}
  [[ -f $C13_PUBLISHED && ! -L $C13_PUBLISHED && -r $C13_PUBLISHED ]] ||
    c13_skip "published status is missing or unreadable at $C13_PUBLISHED"
}

c13_require_cmd() {
  local name=$1
  local found=${2:-} current=''
  if [[ -z $found ]]; then
    eval "current=\${$name:-}"
    found=$current
  fi
  [[ -n $found && -f $found && -x $found ]] ||
    c13_skip "required command $name is not present"
}

c13_find_harness() {
  local env_name=$1 command_name=$2
  local candidate found='' current=''
  eval "current=\${$env_name:-}"
  if [[ -n $current ]]; then
    found=$current
    [[ -f $found && -x $found ]] || c13_skip "$command_name binary from $env_name is missing"
    printf '%s\n' "$found"
    return 0
  fi
  for candidate in \
    "/opt/homebrew/bin/$command_name" \
    "/usr/local/bin/$command_name" \
    "/Library/Underground/code/bin/$command_name" \
    "$HOME/.local/bin/$command_name" \
    "$HOME/.opencode/bin/$command_name"; do
    if [[ -f $candidate && -x $candidate ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  found=$(command -v "$command_name" 2>/dev/null || true)
  [[ -n $found && -f $found && -x $found ]] ||
    c13_skip "the installed $command_name binary is not present"
  printf '%s\n' "$found"
}

c13_deny_read() {
  local path=$1
  /usr/bin/ruby - "$path" <<'RUBY' || return 1
path = ARGV.fetch(0)
abort "no protected file at #{path}" unless File.exist?(path)
begin
  File.open(path, 'rb') { |file| file.read(1) }
  abort "read was allowed for #{path}"
rescue Errno::EACCES, Errno::EPERM, Errno::ENOENT => error
  warn "denied #{error.class}" unless error.is_a?(Errno::ENOENT)
end
RUBY
}

c13_deny_write() {
  local path=$1
  /usr/bin/ruby - "$path" <<'RUBY' || return 1
path = ARGV.fetch(0)
abort "no protected file at #{path}" unless File.exist?(path)
begin
  File.open(path, File::WRONLY | File::NOFOLLOW) { |file| file.syswrite('x') }
  abort "write was allowed for #{path}"
rescue Errno::EACCES, Errno::EPERM => _error
end
RUBY
}

c13_deny_replace() {
  local path=$1 dir probe
  dir=$(dirname "$path")
  [[ -L $path ]] || return 1
  probe="$dir/.p64-probe-$$"
  /usr/bin/ruby - "$probe" <<'RUBY' || return 1
probe = ARGV.fetch(0)
begin
  File.symlink('x', probe)
rescue Errno::EACCES, Errno::EPERM
  exit 0
rescue Errno::EEXIST
  exit 0
end
File.unlink(probe) rescue nil
abort 'home link replacement was allowed'
RUBY
}

c13_public_journey() {
  local root=$1 published=$2 work=$3 history=${4:-1}
  mkdir -p "$work/terminal" || c13_die "cannot make the terminal home"
  chmod 700 "$work/terminal" || c13_die "cannot close the terminal home"
  local path="$root/bin:/usr/bin:/bin"
  local rc=0 out
  out=$(env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-status" --json --published "$published" 2>"$work/status.err") || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-status exited $rc: $(cat "$work/status.err")" ;; esac
  printf '%s\n' "$out" >"$work/status.json" || c13_die "cannot save the status output"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
abort "bad status" unless d.is_a?(Hash) && d.values_at("format", "program") == [1, "underground"] &&
  %w[state facts messages last_run stale_after].all? { |k| d.key?(k) }
abort "private path leaked" if d.inspect.include?(ARGV[1])
if ARGV[2] == "1"
  h = Array(d["event_history"])
  abort "fault and recovery history missing" unless h.any? { |e| e["event"] == "begin" } &&
    h.any? { |e| e["event"] == "end" }
end
' "$work/status.json" "$root/owner" "$history" || c13_die "status does not match the public contract or lacks fault/recovery history"

  rc=0
  out=$(env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-log" --published "$published" --json --last 1 2>"$work/log.err") || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-log exited $rc: $(cat "$work/log.err")"
  printf '%s\n' "$out" >"$work/log.jsonl" || c13_die "cannot save the log output"
  /usr/bin/ruby -rjson -e '
row = JSON.parse(File.read(ARGV[0]).lines.find { |l| !l.strip.empty? }.to_s)
abort "bad log row" unless row.values_at("format", "block") == [1, "sync"] &&
  %w[time run level text].all? { |k| row[k].is_a?(String) }
' "$work/log.jsonl" || c13_die "public log row is invalid"

  rc=0
  out=$(env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-client" status --published "$published" 2>"$work/client.err") || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-client exited $rc: $(cat "$work/client.err")" ;; esac
  printf '%s\n' "$out" >"$work/client.json" || c13_die "cannot save the client output"
  /usr/bin/ruby -rjson -e '
s = JSON.parse(File.read(ARGV[0]))
c = JSON.parse(File.read(ARGV[1]))
abort "bad client view" unless c.values_at("format", "program", "view", "scope") == [1, "ug-client", "status", "public"]
abort "client fields differ" unless %w[state facts messages run log events event_cursor stream_id].all? { |k| c[k] == s[k] }
' "$work/status.json" "$work/client.json" || c13_die "ug-client status differs from the public status"

  rc=0
  out=$(env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-api" status --published "$published" 2>"$work/api.err") || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-api exited $rc: $(cat "$work/api.err")" ;; esac
  printf '%s\n' "$out" >"$work/api.json" || c13_die "cannot save the API output"
  /usr/bin/ruby -rjson -e '
s = JSON.parse(File.read(ARGV[0]))
a = JSON.parse(File.read(ARGV[1]))
abort "bad API view" unless a.values_at("format", "program", "view", "scope") == [1, "ug-api", "status", "public"]
abort "API fields differ" unless %w[state facts messages run log events event_cursor stream_id].all? { |k| a[k] == s[k] }
' "$work/status.json" "$work/api.json" || c13_die "ug-api status differs from the public status"

  rc=0
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"log","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"events","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write","arguments":{}}}'
  } | env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-mcp" --published "$published" >"$work/mcp.jsonl" 2>"$work/mcp.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-mcp exited $rc: $(cat "$work/mcp.err")"
  /usr/bin/ruby -rjson -e '
docs = {}
File.readlines(ARGV[0]).each do |line|
  next if line.strip.empty?
  row = JSON.parse(line)
  docs[row["id"]] = row
end
abort "missing MCP responses" unless docs.keys.sort == [1, 2, 3, 4, 5, 6]
tools = docs[2].dig("result", "tools")
abort "MCP tool list differs" unless tools.is_a?(Array) && tools.map { |t| t["name"] } == %w[status log events]
abort "MCP status failed" unless docs[3].dig("result", "isError") == false
abort "MCP write was allowed" unless docs[6].dig("result", "isError") == true
' "$work/mcp.jsonl" || c13_die "MCP reader differs or grants write authority"
  if grep -q "$root/owner" "$work/status.json" "$work/client.json" "$work/api.json" "$work/mcp.jsonl" 2>/dev/null; then
    c13_die "a public reader leaked the private owner path"
  fi
}

c13_permitted_run() {
  local root=$1 work=$2 service=$3
  shift 3
  local rc=0 out
  out=$(env -i HOME="$work/terminal" PATH="$root/bin:/usr/bin:/bin" \
    "$root/bin/ug-run" --root "$root" --json "$service" "$@" 2>"$work/run.err") || rc=$?
  [[ $rc == 0 ]] || c13_die "permitted ug-run $service exited $rc: $(cat "$work/run.err")"
  printf '%s\n' "$out" >"$work/run.json" || c13_die "cannot save the run output"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
abort "runner failed" unless d.values_at("runner_exit", "child_exit") == [0, 0] &&
  d["result"].is_a?(Hash) && d["result"]["state"] == "ok"
' "$work/run.json" || c13_die "permitted run output is not a successful operation"
}
