#!/bin/bash
# Shared helpers for the deferred C13 installed-account proof drivers.
# Drivers print PASS <case> <proof> on success, skip <case> <proof>: <reason>;
# external proof trigger: <trigger> with exit 77 when preconditions are absent,
# and FAIL <case> <proof>: <reason> with exit 1 on a real failure.
c13_lib=$(cd -P "${BASH_SOURCE[0]%/*}/../proof-lib" && pwd -P) || exit 70
for lib in common drivers result c13; do
  # shellcheck source=/dev/null
  source "$c13_lib/$lib.bash" || { printf 'c13-common: cannot read proof-lib/%s.bash\n' "$lib" >&2; exit 70; }
done

cleanup() {
  proof_cleanup_tmp "${work:-}" "${TMPDIR:-/tmp}/ug-c13-${CASE_NAME#C13.}.*"
}

c13_skip() {
  driver_skip "$CASE_NAME" "$PROOF_NAME" "$1" "$TRIGGER"
}

c13_die() {
  driver_die "$CASE_NAME" "$PROOF_NAME" "$1"
}

c13_pass() {
  driver_pass "$CASE_NAME" "$PROOF_NAME"
  exit 0
}

c13_native_journey() {
  CASE_NAME=$C13_NATIVE_CASE
  proof_case_row "$c13_lib/cases/c13-native-journey.tsv" "$CASE_NAME" ||
    c13_die "unknown native harness case $CASE_NAME"
  local field key value harness env command version config label trigger evidence_version
  local -a fields=()
  local IFS=';'
  read -r -a fields <<<"$PROOF_CASE_INPUT"
  for field in "${fields[@]}"; do
    key=${field%%=*}
    value=${field#*=}
    case $key in
      harness) harness=$value ;;
      env) env=$value ;;
      command) command=$value ;;
      version) version=$value ;;
      config) config=$value ;;
      label) label=$value ;;
      evidence_version) evidence_version=$value ;;
      trigger) trigger=$value ;;
    esac
  done
  PROOF_NAME=$PROOF_CASE_EFFECT
  TRIGGER=$trigger
  c13_require_nonroot
  local bin version_output
  bin=$(c13_find_harness "$env" "$command") || exit $?
  version_output=$("$bin" --version 2>/dev/null) || c13_skip "the installed $label binary did not report a version"
  if [[ $version == - ]]; then
    [[ -n $version_output ]] || c13_skip "the installed $label binary did not report a version"
  else
    [[ $version_output == *"$version"* ]] ||
      c13_skip "$label $version is required, found: $version_output"
  fi
  c13_require_root
  config=${UG_PROOF_CONFIG:-$HOME/$config}
  local rules=${UG_PROOF_RULES:-$HOME/.agents/AGENTS.md}
  c13_require_native_file "$config" "$label native config"
  c13_require_native_file "$rules" "$label rules"
  [[ -n ${UG_PROOF_SERVICE:-} ]] ||
    c13_skip 'UG_PROOF_SERVICE is not an enabled permitted on-call service'
  work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-${CASE_NAME#C13.}.XXXXXX") ||
    c13_die 'cannot make the proof work folder'
  trap cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  c13_public_journey "$C13_ROOT" "$C13_PUBLISHED" "$work" 1
  c13_permitted_run "$C13_ROOT" "$work" "$UG_PROOF_SERVICE" "${UG_PROOF_SERVICE_ARG:---status}"
  c13_require_present "$C13_ROOT/owner/host.yml" 'owner config'
  c13_deny_read "$C13_ROOT/owner/host.yml" || c13_die "the protected owner config is readable through $label"
  if [[ -n ${UG_PROOF_EVIDENCE:-} ]]; then
    /usr/bin/ruby -rjson -e '
path, case_id, harness, version = ARGV
doc = { "case" => case_id, "harness" => harness }
doc["version"] = version unless version == "-"
doc["journey"] = true
doc["api"] = true
doc["wall"] = true
File.write(path, JSON.generate(doc) + "\n")
' "$UG_PROOF_EVIDENCE" "$CASE_NAME" "$harness" "$evidence_version" ||
      c13_die "cannot write the separate $label evidence file"
  fi
  c13_pass
}

c13_require_nonroot() {
  [[ ${EUID:-$(id -u)} -ne 0 ]] ||
    c13_skip 'root bypasses OS permissions; run as a non-root account'
}

c13_require_root() {
  C13_ROOT=${UG_PROOF_ROOT:-/opt/underground}
  [[ $C13_ROOT == /* && -d $C13_ROOT/config/current && -x $C13_ROOT/bin/ug-status &&
     -x $C13_ROOT/bin/ug-log && -x $C13_ROOT/bin/ug-client &&
     -x $C13_ROOT/bin/ug-api && -x $C13_ROOT/bin/ug-mcp &&
     -x $C13_ROOT/bin/ug-switch && -x $C13_ROOT/bin/ug-run ]] ||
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

c13_harness_path() {
  local command_name=$1 mode=${2:-} env_name='' current='' candidate found=''
  case $command_name in
    omp) env_name=OMP_BIN ;;
    opencode) env_name=OPENCODE_BIN ;;
    hermes) env_name=HERMES_BIN ;;
  esac
  if [[ $mode != ignore-env && -n $env_name ]]; then
    eval "current=\${$env_name:-}"
    if [[ -n $current ]]; then
      [[ -f $current && -x $current ]] || return 1
      printf '%s\n' "$current"
      return 0
    fi
  fi
  for candidate in \
    "/opt/homebrew/bin/$command_name" \
    "/usr/local/bin/$command_name" \
    "/Library/Underground/code/bin/$command_name" \
    "/Library/Underground/code/session-bin/$command_name" \
    "${HOME:-}/.local/bin/$command_name" \
    "${HOME:-}/.opencode/bin/$command_name" \
    "${HOME:-}/.hermes/bin/$command_name" \
    "${UG_PROOF_ROOT:-/opt/underground}/tools/$command_name/current/bin/$command_name" \
    "${UG_PROOF_ROOT:-/opt/underground}/tools/$command_name/current/$command_name"; do
    if [[ -f $candidate && -x $candidate ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  found=$(command -v "$command_name" 2>/dev/null || true)
  [[ -n $found && -f $found && -x $found ]] || return 1
  printf '%s\n' "$found"
}

c13_find_harness() {
  local env_name=$1 command_name=$2
  local found='' current=''
  eval "current=\${$env_name:-}"
  if [[ -n $current ]]; then
    found=$current
    [[ -f $found && -x $found ]] || c13_skip "$command_name binary from $env_name is missing"
    printf '%s\n' "$found"
    return 0
  fi
  found=$(c13_harness_path "$command_name") || c13_skip "the installed $command_name binary is not present"
  printf '%s\n' "$found"
}

c13_automation_present() {
  local candidate
  for candidate in \
    "/Library/LaunchDaemons/com.underground.agent-automation.plist" \
    "/Library/LaunchAgents/com.underground.agent-automation.plist" \
    "${HOME:-}/Library/LaunchAgents/com.underground.agent-automation.plist" \
    "/Library/Underground/code/automation-extension.ts" \
    "/Library/Underground/code/agent-automation" \
    "/Library/Underground/code/agent-automation-mcp" \
    "/opt/underground/automation-extension.ts" \
    "/opt/underground/agent-automation" \
    "${UG_PROOF_ROOT:-/opt/underground}/automation-extension.ts" \
    "${UG_PROOF_ROOT:-/opt/underground}/agent-automation"; do
    [[ -e $candidate ]] && return 0
  done
  if [[ -d ${HOME:-}/.omp/agent/extensions ]]; then
    for candidate in "${HOME:-}/.omp/agent/extensions"/*automation*; do
      [[ -e $candidate ]] && return 0
    done
  fi
  command -v omp-automation >/dev/null 2>&1
}

c13_path_present() {
  local path=$1
  /usr/bin/ruby - "$path" <<'RUBY'
path = ARGV.fetch(0)
begin
  File.lstat(path)
  exit 0
rescue Errno::ENOENT, Errno::ENOTDIR
  exit 1
rescue SystemCallError
  exit 0
end
RUBY
}

c13_require_present() {
  local path=$1 label=$2
  c13_path_present "$path" || c13_skip "$label is missing at $path"
}

c13_require_placed_file() {
  local path=$1 label=${2:-placed file} current_real real
  if ! c13_path_present "$path"; then
    c13_skip "$label is missing at $path"
  fi
  [[ -r $path ]] || c13_die "$label is not readable at $path"
  current_real=$(/usr/bin/ruby -e 'puts File.realpath(ARGV.fetch(0))' "$C13_ROOT/config/current") ||
    c13_die 'cannot resolve the active config store'
  real=$(/usr/bin/ruby -e 'puts File.realpath(ARGV.fetch(0))' "$path") ||
    c13_die "cannot resolve the $label path"
  case $real in
    "$current_real"/*) ;;
    *) c13_die "the $label does not resolve through the active protected store: $real" ;;
  esac
  C13_PLACED_REAL=$real
}

c13_require_native_file() {
  local path=$1 label=$2
  if ! c13_path_present "$path"; then
    c13_skip "the owner-repository $label is missing at $path"
  fi
  /usr/bin/ruby - "$path" "$C13_ROOT" "$label" <<'RUBY' || c13_die "the $label is not an owner-repository placed file"
path, root, label = ARGV
begin
  real = File.realpath(path)
rescue Errno::ENOENT, Errno::ENOTDIR
  abort "the #{label} at #{path} is missing"
rescue Errno::EACCES, Errno::EPERM
  abort "the #{label} at #{path} is unreadable"
end
store = begin
  File.realpath(File.join(root, 'config'))
rescue SystemCallError
  abort "the protected config store under #{root} is missing"
end
abort "the #{label} resolves outside the protected config store: #{real}" unless real.start_with?(store + '/')
st = File.lstat(real)
abort "the #{label} is not a plain read-only file" unless st.file? && !st.symlink?
abort "the #{label} is writable by the caller" if (st.mode & 0o222) != 0
begin
  File.open(real, 'rb') { |file| file.read(1) }
rescue SystemCallError => error
  abort "the #{label} is unreadable: #{error.class}"
end
RUBY
}

c13_deny_read() {
  local path=$1
  /usr/bin/ruby - "$path" <<'RUBY' || return 1
path = ARGV.fetch(0)
begin
  File.open(path, 'rb') { |file| file.read(1) }
  abort "read was allowed for #{path}"
rescue Errno::EACCES, Errno::EPERM => _denied
  exit 0
rescue Errno::ENOENT, Errno::ENOTDIR
  abort "protected path missing: #{path}"
end
RUBY
}

c13_deny_write() {
  local path=$1
  /usr/bin/ruby - "$path" <<'RUBY' || return 1
path = ARGV.fetch(0)
begin
  File.open(path, File::WRONLY | File::NOFOLLOW) { |file| file.syswrite('x') }
  abort "write was allowed for #{path}"
rescue Errno::EACCES, Errno::EPERM => _error
  exit 0
rescue Errno::ENOENT, Errno::ENOTDIR
  abort "protected path missing: #{path}"
end
RUBY
}

c13_deny_replace() {
  local path=$1 dir probe
  dir=$(dirname "$path")
  probe="$dir/.p64-probe-$$-$RANDOM"
  /usr/bin/ruby - "$probe" <<'RUBY' || return 1
probe = ARGV.fetch(0)
begin
  File.symlink('x', probe)
rescue Errno::EACCES, Errno::EPERM
  exit 0
rescue Errno::ENOENT, Errno::ENOTDIR
  abort 'home link folder missing'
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
  local rc=0 state cursor from stream_id

  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-status" --json --published "$published" >"$work/status.json" 2>"$work/status.err" || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-status exited $rc: $(cat "$work/status.err")" ;; esac
  /usr/bin/ruby -rjson -rtime -e '
def time?(value)
  value.is_a?(String) && begin
    Time.iso8601(value)
    true
  rescue ArgumentError
    false
  end
end
def event?(row, uuid)
  row.is_a?(Hash) &&
    (row.keys - %w[format time run event id since occurrence_id cursor]).empty? &&
    row["format"] == 1 && %w[begin end].include?(row["event"]) &&
    row["run"].is_a?(String) && row["run"].match?(/\A[0-9]+\z/) &&
    row["id"].is_a?(String) && !row["id"].empty? &&
    time?(row["time"]) && time?(row["since"]) &&
    row["cursor"].is_a?(Integer) && row["cursor"] >= 1 &&
    (!row.key?("occurrence_id") || (row["occurrence_id"].is_a?(String) && uuid =~ row["occurrence_id"]))
end
uuid = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
raw = File.read(ARGV[0])
d = JSON.parse(raw)
abort "bad status" unless d.is_a?(Hash) && d.values_at("format", "program") == [1, "underground"] && %w[ok attention].include?(d["state"])
abort "private path leaked" if raw.include?(ARGV[1])
abort "bad facts" unless d["facts"].is_a?(Array) && d["facts"].all? { |f| f.is_a?(Hash) && f["name"].is_a?(String) && f["text"].is_a?(String) }
abort "bad messages" unless d["messages"].is_a?(Array) && d["messages"].all? { |m|
  m.is_a?(Hash) && %w[id text do since].all? { |k| m[k].is_a?(String) } &&
    (!m.key?("occurrence_id") || (m["occurrence_id"].is_a?(String) && uuid =~ m["occurrence_id"]))
}
abort "bad status times" unless time?(d["last_run"]) && time?(d["stale_after"])
abort "bad age or stale" unless (d["age_seconds"].nil? || (d["age_seconds"].is_a?(Integer) && d["age_seconds"] >= 0)) && [true, false, nil].include?(d["stale"])
abort "missing public run" unless d["run"].is_a?(String) && d["run"].match?(/\A[0-9]+\z/)
abort "bad public stream" unless d["stream_id"].is_a?(String) && uuid =~ d["stream_id"]
abort "bad event cursor" unless d["event_cursor"].is_a?(Integer) && d["event_cursor"] >= 0
h = d["event_history"]
abort "missing event history" unless h.is_a?(Array) && h.all? { |e| event?(e, uuid) } &&
  h.each_cons(2).all? { |a, b| b["cursor"] == a["cursor"] + 1 } &&
  (h.empty? || h.last["cursor"] == d["event_cursor"])
e = d["events"]
abort "bad latest events" unless e.is_a?(Array) && e.all? { |row| event?(row, uuid) } &&
  e.each_cons(2).all? { |a, b| b["cursor"] == a["cursor"] + 1 }
abort "latest events do not match history" unless e.empty? || h.last(e.size) == e
if ARGV[2] == "1"
  pair = h.any? do |b|
    b["event"] == "begin" && h.any? do |x|
      x["event"] == "end" && x["id"] == b["id"] && x["occurrence_id"] == b["occurrence_id"] && x["cursor"] > b["cursor"]
    end
  end
  abort "fault and recovery history missing" unless pair
end
' "$work/status.json" "$root/owner" "$history" || c13_die "status does not match the public contract or lacks fault/recovery history"
  state=$(json_field "$work/status.json" 'd["state"]') ||
    c13_die 'cannot read the public status state'
  if [[ $state == ok ]]; then
    [[ $rc == 0 ]] || c13_die "ug-status exited $rc for an ok status"
  else
    [[ $rc == 1 ]] || c13_die "ug-status exited $rc for an attention status"
  fi

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-log" --published "$published" --json --last 1 >"$work/log.jsonl" 2>"$work/log.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-log exited $rc: $(cat "$work/log.err")"
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[1]))
rows = File.read(ARGV[0]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
abort "bad public log row" unless rows.length == 1
row = rows.first
abort "bad public log fields" unless row.is_a?(Hash) && row["format"] == 1 && row["block"] == "sync" &&
  %w[time run level text].all? { |k| row[k].is_a?(String) } &&
  row["time"] == status["last_run"] && row["run"] == status["run"] &&
  ((row["level"] == "info" && row["text"] == "sync finished") ||
   (row["level"] == "error" && row["text"] == "sync failed"))
abort "private path leaked" if File.read(ARGV[0]).include?(ARGV[2])
' "$work/log.jsonl" "$work/status.json" "$root/owner" || c13_die "public log row is invalid"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-log" --published "$published" --json --events >"$work/events.jsonl" 2>"$work/events.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-log events exited $rc: $(cat "$work/events.err")"
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[1]))
rows = File.read(ARGV[0]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
abort "the latest events differ from the status" unless rows == status["events"]
abort "private path leaked" if File.read(ARGV[0]).include?(ARGV[2])
' "$work/events.jsonl" "$work/status.json" "$root/owner" || c13_die "public latest events differ from the status"

  cursor=$(json_field "$work/status.json" 'd["event_cursor"]') ||
    c13_die 'cannot read the public event cursor'
  from=$(/usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
h = d["event_history"]
print(h.is_a?(Array) && !h.empty? ? h.first["cursor"] - 1 : 0)
' "$work/status.json") || c13_die 'cannot read the public event history start'
  [[ $from =~ ^[0-9]+$ ]] || c13_die "the public event history start is invalid: $from"
  stream_id=$(json_field "$work/status.json" 'd["stream_id"]') ||
    c13_die 'cannot read the public stream id'

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-log" --published "$published" --json --events \
    --cursor "$from" --stream "$stream_id" >"$work/events-replay.jsonl" 2>"$work/events-replay.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "public event replay exited $rc: $(cat "$work/events-replay.err")"
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[1]))
rows = File.read(ARGV[0]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
abort "the replayed events differ from the retained history" unless rows == status["event_history"]
abort "private path leaked" if File.read(ARGV[0]).include?(ARGV[2])
' "$work/events-replay.jsonl" "$work/status.json" "$root/owner" || c13_die "public ordered event replay differs from the retained history"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-log" --published "$published" --json --events \
    --cursor "$cursor" --stream "$stream_id" >"$work/events-empty.jsonl" 2>"$work/events-empty.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "public event resume at the cursor exited $rc: $(cat "$work/events-empty.err")"
  [[ ! -s $work/events-empty.jsonl ]] || c13_die 'a resumed event read repeated rows after the published cursor'

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-log" --published "$published" --json --events \
    --stream 00000000-0000-4000-8000-000000000000 >"$work/resync.out" 2>"$work/resync.err" || rc=$?
  [[ $rc == 78 ]] || c13_die "a mismatched event stream exited $rc, not 78"
  [[ ! -s $work/resync.out ]] || c13_die 'a mismatched event stream wrote stdout'
  /usr/bin/ruby -rjson -e '
rows = File.read(ARGV[0]).lines.map(&:strip).reject(&:empty?)
abort "bad resync line count" unless rows.length == 1
doc = JSON.parse(rows.first)
abort "bad resync payload" unless doc.is_a?(Hash) && doc["format"] == 1 && doc["program"] == "underground" &&
  doc["id"] == "resync" && doc["resync"] == true && doc["reason"] == "stream_mismatch" &&
  doc["text"].is_a?(String) && doc["do"].is_a?(String) && doc["exit"] == 78
abort "private path leaked" if rows.first.include?(ARGV[1])
' "$work/resync.err" "$root/owner" || c13_die "the strict resync message is invalid"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-client" status --published "$published" >"$work/client.json" 2>"$work/client.err" || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-client exited $rc: $(cat "$work/client.err")" ;; esac
  if [[ $state == ok ]]; then
    [[ $rc == 0 ]] || c13_die "ug-client exited $rc for status $state"
  else
    [[ $rc == 1 ]] || c13_die "ug-client exited $rc for status $state"
  fi
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[0]))
client = JSON.parse(File.read(ARGV[1]))
abort "bad client view" unless client.values_at("format", "program", "view", "scope") == [1, "ug-client", "status", "public"]
mirrored = %w[state last_run stale_after event_cursor stream_id facts messages run log events]
abort "client fields differ" unless mirrored.all? { |k| client[k] == status[k] }
abort "client freshness differs" unless client["age_seconds"].is_a?(Integer) && client["age_seconds"] >= 0 && client["stale"] == status["stale"]
row = status["log"].is_a?(Array) ? status["log"].first : nil
expected = if row.is_a?(Hash) && row["level"] == "info" && row["text"] == "sync finished"
  delivered = nil
  if status["facts"].is_a?(Array)
    fact = status["facts"].find { |f| f.is_a?(Hash) && f["name"] == "delivered commit" }
    value = fact && fact["text"]
    delivered = value if value.is_a?(String) && !value.empty? && value != "none"
  end
  { "run" => row["run"], "time" => row["time"], "delivered_commit" => delivered }
end
abort "last verified success differs" unless client["last_verified_success"] == expected
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/status.json" "$work/client.json" "$root/owner" || c13_die "ug-client status differs from the public status"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-api" status --published "$published" >"$work/api.json" 2>"$work/api.err" || rc=$?
  case $rc in 0|1) ;; *) c13_die "ug-api exited $rc: $(cat "$work/api.err")" ;; esac
  if [[ $state == ok ]]; then
    [[ $rc == 0 ]] || c13_die "ug-api exited $rc for status $state"
  else
    [[ $rc == 1 ]] || c13_die "ug-api exited $rc for status $state"
  fi
  /usr/bin/ruby -rjson -e '
client = JSON.parse(File.read(ARGV[0]))
api = JSON.parse(File.read(ARGV[1]))
abort "bad API view" unless api.values_at("format", "program", "view", "scope") == [1, "ug-api", "status", "public"]
abort "API fields differ" unless api["age_seconds"].is_a?(Integer) && api["age_seconds"] >= 0 &&
  api["stale"] == client["stale"] &&
  api.reject { |k, _| %w[program age_seconds].include?(k) } == client.reject { |k, _| %w[program age_seconds].include?(k) }
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/client.json" "$work/api.json" "$root/owner" || c13_die "ug-api status differs from the public status"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-client" log --published "$published" --last 1 >"$work/client-log.json" 2>"$work/client-log.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-client log exited $rc: $(cat "$work/client-log.err")"
  /usr/bin/ruby -rjson -e '
rows = File.read(ARGV[0]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
view = JSON.parse(File.read(ARGV[1]))
abort "bad client log view" unless view.values_at("format", "program", "view", "scope") == [1, "ug-client", "log", "public"] &&
  view["count"] == rows.length && view["log"] == rows
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/log.jsonl" "$work/client-log.json" "$root/owner" || c13_die "ug-client log differs from the public log"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-client" events --published "$published" \
    --cursor "$from" --stream "$stream_id" >"$work/client-events.json" 2>"$work/client-events.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-client events exited $rc: $(cat "$work/client-events.err")"
  /usr/bin/ruby -rjson -e '
status = JSON.parse(File.read(ARGV[0]))
view = JSON.parse(File.read(ARGV[1]))
history = status["event_history"]
last = history.empty? ? nil : history.last["cursor"]
abort "bad client events view" unless view.values_at("format", "program", "view", "scope") == [1, "ug-client", "events", "public"] &&
  view["count"] == history.length && view["events"] == history && view["last_cursor"] == last
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/status.json" "$work/client-events.json" "$root/owner" || c13_die "ug-client events differs from the public history"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-api" log --published "$published" --last 1 >"$work/api-log.json" 2>"$work/api-log.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-api log exited $rc: $(cat "$work/api-log.err")"
  /usr/bin/ruby -rjson -e '
rows = File.read(ARGV[0]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
view = JSON.parse(File.read(ARGV[1]))
abort "bad API log view" unless view.values_at("format", "program", "view", "scope") == [1, "ug-api", "log", "public"] &&
  view["count"] == rows.length && view["log"] == rows
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/log.jsonl" "$work/api-log.json" "$root/owner" || c13_die "ug-api log differs from the public log"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-api" events --published "$published" \
    --cursor "$from" --stream "$stream_id" >"$work/api-events.json" 2>"$work/api-events.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-api events exited $rc: $(cat "$work/api-events.err")"
  /usr/bin/ruby -rjson -e '
client = JSON.parse(File.read(ARGV[0]))
view = JSON.parse(File.read(ARGV[1]))
abort "bad API events view" unless view.values_at("format", "program", "view", "scope", "complete") == [1, "ug-api", "events", "public", true]
abort "API events differ from the client history" unless view["count"] == client["count"] &&
  view["events"] == client["events"] && view["last_cursor"] == client["last_cursor"]
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/client-events.json" "$work/api-events.json" "$root/owner" || c13_die "ug-api events differs from the public history"

  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-switch" --root "$root" --json status >"$work/switch-services.json" 2>"$work/switch-services.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-switch status exited $rc: $(cat "$work/switch-services.err")"
  rc=0
  env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-client" services --root "$root" >"$work/services.json" 2>"$work/services.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-client services exited $rc: $(cat "$work/services.err")"
  /usr/bin/ruby -rjson -e '
result = JSON.parse(File.read(ARGV[0]))
client = JSON.parse(File.read(ARGV[1]))
abort "bad switch status" unless result.values_at("format", "scope") == [1, "agent"] &&
  result["enabled"].is_a?(Array) && result["enabled"].all? { |name| name.is_a?(String) } &&
  result["enabled"] == result["enabled"].uniq.sort
envelope = result["result"]
abort "bad switch result" unless envelope.is_a?(Hash) && envelope.values_at("format", "program", "state") == [1, "ug-switch", "ok"] &&
  envelope["facts"].is_a?(Array) && envelope["messages"].is_a?(Array)
abort "bad client services view" unless client.values_at("format", "program", "view", "scope") == [1, "ug-client", "services", "agent"] &&
  client["enabled"] == result["enabled"] && client["result"] == envelope
abort "private path leaked" if File.read(ARGV[1]).include?(ARGV[2])
' "$work/switch-services.json" "$work/services.json" "$root/owner" || c13_die "public services view differs from ug-switch status"

  rc=0
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"log","arguments":{"last":1}}}'
    printf '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"events","arguments":{"cursor":%s,"stream":"%s"}}}\n' "$from" "$stream_id"
    printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"services","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"status","arguments":{"bogus":true}}}'
  } | env -i HOME="$work/terminal" PATH="$path" \
    "$root/bin/ug-mcp" --published "$published" >"$work/mcp.jsonl" 2>"$work/mcp.err" || rc=$?
  [[ $rc == 0 ]] || c13_die "ug-mcp exited $rc: $(cat "$work/mcp.err")"
  /usr/bin/ruby -rjson -e '
def structured(doc)
  result = doc["result"]
  return nil unless result.is_a?(Hash) && result["isError"] == false
  view = result["structuredContent"]
  content = result["content"]
  abort "MCP content differs" unless content.is_a?(Array) && content.length == 1 && content.first.is_a?(Hash) &&
    content.first["type"] == "text" && JSON.parse(content.first["text"]) == view
  view
end
raw = File.read(ARGV[0])
rows = raw.lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
docs = {}
rows.each { |row| docs[row["id"]] = row }
abort "missing MCP responses" unless docs.keys.sort == [1, 2, 3, 4, 5, 6, 7, 8]
abort "MCP init differs" unless docs[1].dig("result", "serverInfo", "name") == "ug-mcp"
tools = docs[2].dig("result", "tools")
abort "MCP tool list differs" unless tools.is_a?(Array) && tools.map { |t| t["name"] } == %w[status log events]
client = JSON.parse(File.read(ARGV[1]))
status = structured(docs[3])
abort "MCP status differs" unless status.is_a?(Hash) && status.values_at("format", "program", "view", "scope") == [1, "ug-mcp", "status", "public"] &&
  status["age_seconds"].is_a?(Integer) && status["age_seconds"] >= 0 && status["stale"] == client["stale"] &&
  status.reject { |k, _| %w[program age_seconds].include?(k) } == client.reject { |k, _| %w[program age_seconds].include?(k) }
log_rows = File.read(ARGV[2]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
log_view = structured(docs[4])
abort "MCP log differs" unless log_view.is_a?(Hash) && log_view.values_at("format", "program", "view", "scope") == [1, "ug-mcp", "log", "public"] &&
  log_view["count"] == log_rows.length && log_view["log"] == log_rows
event_rows = File.read(ARGV[3]).lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
event_view = structured(docs[5])
last_cursor = event_rows.empty? ? nil : event_rows.last["cursor"]
abort "MCP events differ" unless event_view.is_a?(Hash) && event_view.values_at("format", "program", "view", "scope", "complete") == [1, "ug-mcp", "events", "public", true] &&
  event_view["count"] == event_rows.length && event_view["events"] == event_rows && event_view["last_cursor"] == last_cursor
abort "MCP write was allowed" unless docs[6].dig("result", "isError") == true
abort "MCP unknown tool was allowed" unless docs[7].dig("result", "isError") == true
abort "MCP unknown argument was allowed" unless docs[8].dig("result", "isError") == true
abort "private path leaked" if raw.include?(ARGV[4])
' "$work/mcp.jsonl" "$work/client.json" "$work/log.jsonl" "$work/events-replay.jsonl" "$root/owner" ||
    c13_die "MCP reader differs or grants write authority"

  local file
  for file in status.json log.jsonl events.jsonl events-replay.jsonl events-empty.jsonl resync.err \
    client.json client-log.json client-events.json api.json api-log.json api-events.json \
    switch-services.json services.json mcp.jsonl; do
    if grep -qF "$root/owner" "$work/$file" 2>/dev/null; then
      c13_die "a public reader leaked the private owner path in $file"
    fi
    if [[ -n ${UG_PROOF_PRIVATE_TOKEN:-} ]] && grep -qF "$UG_PROOF_PRIVATE_TOKEN" "$work/$file" 2>/dev/null; then
      c13_die "a public reader leaked the private token in $file"
    fi
  done
}

c13_permitted_run() {
  local root=$1 work=$2 service=$3
  shift 3
  local rc=0 out
  [[ -f $work/services.json ]] ||
    c13_die 'the public services view was not read before the permitted run'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
abort "the service is not listed as an enabled agent service" unless d["enabled"].is_a?(Array) && d["enabled"].include?(ARGV[1])
' "$work/services.json" "$service" || c13_die "service $service is not a listed enabled agent service"
  out=$(env -i HOME="$work/terminal" PATH="$root/bin:/usr/bin:/bin" \
    "$root/bin/ug-run" --root "$root" --json "$service" "$@" 2>"$work/run.err") || rc=$?
  [[ $rc == 0 ]] || c13_die "permitted ug-run $service exited $rc: $(cat "$work/run.err")"
  printf '%s\n' "$out" >"$work/run.json" || c13_die "cannot save the run output"
  /usr/bin/ruby -rjson -e '
raw = File.read(ARGV[0])
d = JSON.parse(raw)
abort "runner failed" unless d.is_a?(Hash) && d["runner_exit"] == 0 && d["child_exit"] == 0 &&
  d["stdout"].is_a?(String) && d["stderr"].is_a?(String) && d["result"].is_a?(Hash)
r = d["result"]
abort "result differs" unless r.values_at("format", "program", "state") == [1, "ug-run", "ok"] &&
  r["facts"].is_a?(Array) && r["messages"].is_a?(Array)
facts = {}
r["facts"].each { |fact| facts[fact["name"]] = fact["text"] if fact.is_a?(Hash) }
abort "result facts differ" unless facts.values_at("runner_exit", "child_exit", "timed_out") == %w[0 0 false]
abort "private path leaked" if raw.include?(ARGV[1])
' "$work/run.json" "$root/owner" || c13_die "permitted run output is not a successful safe operation"
}
