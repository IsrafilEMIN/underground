#!/bin/bash

# Run the reader with only the published snapshot and the public commands.
cc_snapshot() {
  local rc=$1 run=$2 level=$3 event=$4 id=$5
  env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" /bin/sh -s -- \
    "$CM_PUB" "$rc" "$run" "$level" "$event" "$id" <<'SH'
set -eu
code=0
status=$(ug-status --published "$1" --json) || code=$?
[ "$code" = "$2" ]
log=$(ug-log --published "$1" --json --last 1)
events=$(ug-log --published "$1" --json --events)
/usr/bin/ruby -rjson -e '
  status, log, events, code, run, level, kind, id = ARGV
  s = JSON.parse(status)
  state = code == "0" ? "ok" : "attention"
  abort unless s.values_at("format", "program", "state", "run") == [1, "underground", state, run]
  abort if status.include?("PRIVATE51")
  row = JSON.parse(log)
  text = level == "info" ? "sync finished" : "sync failed"
  abort unless s["log"] == [row] && row.values_at("format", "time", "run", "block", "level", "text") ==
    [1, s.fetch("last_run"), run, "sync", level, text]
  changes = events.lines.map { |line| JSON.parse(line) }
  abort unless changes == s["events"]
  if state == "attention"
    msg = s.fetch("messages").find { |m| m["id"] == id }
    abort unless msg && %w[text do since].all? { |k| !msg.fetch(k).empty? }
  else
    abort unless s["messages"] == []
  end
  if kind == "none"
    abort unless changes.empty?
  else
    ev = changes.first
    abort unless changes.size == 1 && ev.values_at("format", "time", "run", "event", "id") ==
      [1, s["last_run"], run, kind, id]
    abort if ev.key?("text") || ev.key?("do")
    abort if msg && ev.fetch("since") != msg["since"]
  end
  print(msg ? msg.fetch("since") : ev.fetch("since"))
' "$status" "$log" "$events" "$code" "$3" "$4" "$5" "$6"
SH
}

t_52_1() {
  cm_fixture
  mkdir "$CM_T/client" || fail 'create an empty client home'
  local first repeated recovered
  cm_record err fetch-failed 'source failed token=PRIVATE51' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish the first fault without an alert command'
  first=$(cc_snapshot 1 1 error begin fetch-failed) || fail 'read the first fault'
  cm_record err fetch-failed 'still unavailable' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish the continuing fault'
  repeated=$(cc_snapshot 1 2 error none fetch-failed) || fail 'read the continuing fault'
  cm_record ok abc1234 '{}'
  assert_eq 0 "$CM_rc" 'publish recovery'
  recovered=$(cc_snapshot 0 3 info end fetch-failed) || fail 'read the recovery'
  assert_eq "$first" "$repeated" 'a continuing fault keeps its start time'
  assert_eq "$first" "$recovered" 'the end matches the original fault'

  cm_record ok def5678 '{"services":{"problems":[{"id":"service:web","text":"service web failed","do":"read the log"}]}}'
  assert_eq 0 "$CM_rc" 'a finished sync can report a service failure'
  mv "$CM_FOLDER" "$CM_T/private" && mv "$CM_CONFIG" "$CM_T/private-host" || fail 'isolate the owner files'
  cc_snapshot 1 4 info begin service:web >/dev/null || fail 'read a service problem without owner files'
}

# As in 50.55, substitute the account directory lookup, not the guard or CLI.
cc_service_fixture() {
  TMPDIR=/private/tmp sv_fixture
  CC_RECEIPT=$SV_T/receipt
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "%s"\nprintf "args:%%s\\n" "$*"\n' "$CC_RECEIPT" >"$SV_ROOT/prog.sh"
  chmod 555 "$SV_ROOT/prog.sh"
  /usr/bin/ruby -rjson -e '
    ask = JSON.parse(ARGV.fetch(0)).first
    services = [ask.merge("name" => "zeta"), ask, ask.merge("name" => "beta", "enabled" => false)]
    account = {"name" => "underground", "owner" => "owner", "folder" => ENV.fetch("SV_ROOT")}
    puts JSON.generate("format" => 1, "account" => account, "services" => services)
  ' "$(sv_agent_service 30)" >"$SV_STORE/services-agent.json" || fail 'prepare the agent services'
  chmod 444 "$SV_STORE/services-agent.json"
}

cc_service() {
  CC_RC=0
  CC_OUT=$(env -i HOME="$SV_AGENT_HOME" PATH=/usr/bin:/bin SV_AS=agent SV_NO_LIVE=1 \
    SV_AGENT_UID="$(($(id -u) + 1))" SV_AGENT_HOME="$SV_AGENT_HOME" SV_OWNER_HOME="$SV_OWNER_HOME" SV_ROOT="$SV_ROOT" \
    /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/$1" --root "$SV_ROOT" --json "${@:2}") || CC_RC=$?
}

t_52_2() {
  cc_service_fixture
  cc_service ug-switch status
  assert_eq 0 "$CC_RC" "agent switch status ($CC_OUT)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    exit 1 unless d.values_at("format", "scope", "enabled") == [1, "agent", %w[ask zeta]]
    r = d["result"]
    exit 1 unless r.is_a?(Hash) && r["program"] == "ug-switch" && r["state"] == "ok"
    fact = Array(r["facts"]).find { |f| f["name"] == "enabled_count" }
    exit 1 unless fact && fact["text"] == "2"
  ' "$CC_OUT" || fail 'show only enabled agent services in order with a structured result'
  [[ ! -e $CC_RECEIPT && ! -e $SV_AGENT_HOME/.local/state/underground/services/ask.json ]] ||
    fail 'reading status must not run the service'
  chmod 755 "$SV_ROOT/prog.sh" || fail 'cannot reopen the agent program'
  printf '#!/bin/sh\nprintf "args:%%s\\n" "$*"\n' >"$SV_ROOT/prog.sh" || fail 'write the receiver'
  chmod 555 "$SV_ROOT/prog.sh" || fail 'cannot protect the agent program'
  cc_service ug-run ask --status
  assert_eq 0 "$CC_RC" "permitted agent request ($CC_OUT)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    exit 1 unless d.values_at("runner_exit", "child_exit", "stdout", "stderr") == [0, 0, "args:job-a --status\n", ""]
  ' "$CC_OUT" || fail 'report both runner and child results'
  assert_eq 1 "$(printf '%s' "$CC_OUT" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("stdout").lines.length')" 'the receiver saw exactly one request'
  assert_eq 'args:job-a --status' "$(printf '%s' "$CC_OUT" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read).fetch("stdout").chomp')" 'the receiver saw the allowed argument'
}

t_52_3() {
  cc_service_fixture
  local before action
  before=$(tree_digest "$SV_ROOT") || fail 'record the protected state'
  for action in on off; do
    cc_service ug-switch "$action" ask
    assert_eq 2 "$CC_RC" "the agent view refuses $action"
    assert_contains '"id":"switch-refused"' "$CC_OUT" 'the refusal identifies the switch rule'
  done
  cc_service ug-switch --config "$SV_T/host.yml" status
  assert_eq 64 "$CC_RC" 'do not combine the agent view with owner settings'
  sv_config
  chmod 644 "$SV_T/host.yml" || fail 'make the owner settings readable'
  CC_RC=0
  CC_OUT=$(SV_AS=agent SV_NO_LIVE=1 /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" \
    --config "$SV_T/host.yml" --json on ask) || CC_RC=$?
  assert_eq 2 "$CC_RC" "readable settings do not let the agent select a service ($CC_OUT)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    abort unless d["id"] == "switch-refused" && !d.key?("enabled")
  ' "$CC_OUT" || fail 'refuse the switch without returning an enabled list'
  cc_service ug-run ask --delete-all
  assert_eq 2 "$CC_RC" 'refuse an argument outside the service rules'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    exit 1 unless d["runner_exit"] == 2 && d.fetch("child_exit").nil? && d["stdout"] == "" && !d.fetch("stderr").empty?
  ' "$CC_OUT" || fail 'distinguish a refusal from a child exit'
  assert_eq "$before" "$(tree_digest "$SV_ROOT")" 'refusals leave the protected state unchanged'
  [[ ! -e $CC_RECEIPT ]] || fail 'a refused request reached the service'
}
cc_env_client() {
  local client=$1 home=$2
  shift 2
  case $client in
    terminal) env -i HOME="$home" PATH="$CM_CORE/bin:/usr/bin:/bin" "$@" ;;
    omp) env -i HOME="$home" PATH="$CM_CORE/bin:/usr/bin:/bin" OMP_HOME="$home/.omp" "$@" ;;
    opencode) env -i HOME="$home" PATH="$CM_CORE/bin:/usr/bin:/bin" OPENCODE_CONFIG="$home/.config/opencode/config.json" XDG_CONFIG_HOME="$home/.config" "$@" ;;
    hermes) env -i HOME="$home" PATH="$CM_CORE/bin:/usr/bin:/bin" HERMES_HOME="$home/.hermes" "$@" ;;
  esac
}

t_52_6() {
  cm_fixture
  mkdir "$CM_T/client" || fail 'create an empty client home'
  local out rc=0 raw root before after exits
  cm_record err fetch-failed 'source failed token=PRIVATE51' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a fault for the public adapter'
  local reader
  for reader in ug-client ug-api; do
    rc=0
    out=$("$CM_CORE/bin/$reader" events --published "$CM_PUB" --cursor 0 --all 2>"$CM_T/conflict.err") || rc=$?
    assert_eq 64 "$rc" "$reader refuses a cursor with --all"
    assert_eq '' "$out" "$reader does not send history on conflicting options"
    assert_contains 'use either --cursor or --all, not both' "$(<"$CM_T/conflict.err")" "$reader explains the conflict"
  done
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" status --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'adapter status exits 1 for attention'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    abort if ARGV.fetch(0).include?("PRIVATE51")
    abort unless d.values_at("format", "program", "view", "scope", "state", "run", "stale", "event_cursor") ==
      [1, "ug-client", "status", "public", "attention", "1", false, 1]
    abort unless d["age_seconds"].is_a?(Integer) && d["stale_after"].is_a?(String)
    abort unless d["stream_id"].is_a?(String) && d["stream_id"].size == 36 && d["last_verified_success"].nil?
    m = d["messages"].first
    abort unless m && m["id"] == "fetch-failed" && m["text"] == "source failed [removed]" &&
      m["do"] == "check the network" && !m["since"].to_s.empty? && m["occurrence_id"].to_s.size == 36
    row = d["log"].first
    abort unless row && row.values_at("format", "run", "block", "level", "text") == [1, "1", "sync", "error", "sync failed"]
    ev = d["events"].first
    abort unless ev && ev.values_at("event", "id", "since", "occurrence_id") == ["begin", "fetch-failed", m["since"], m["occurrence_id"]]
  ' "$out" || fail 'adapter status exposes safe public fields for a fault'

  cm_record ok abc1234 '{}'
  assert_eq 0 "$CM_rc" 'publish recovery for the public adapter'
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" status --published "$CM_PUB") || rc=$?
  assert_eq 0 "$rc" 'adapter status exits 0 for ok'
  raw=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" ug-status --published "$CM_PUB" --json)
  /usr/bin/ruby -rjson -e '
    a = JSON.parse(ARGV.fetch(0))
    r = JSON.parse(ARGV.fetch(1))
    abort unless a.values_at("format", "program", "view", "scope", "state") == [1, "ug-client", "status", "public", "ok"]
    abort unless a["messages"] == []
    abort unless %w[facts messages run log events last_run stale_after stale event_cursor stream_id].all? { |k| a[k] == r[k] }
    abort unless a["last_verified_success"] == {"run" => "2", "time" => r["last_run"], "delivered_commit" => "abc1234"}
  ' "$out" "$raw" || fail 'adapter status mirrors public status and reports last verified success'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" log --published "$CM_PUB") || rc=$?
  assert_eq 0 "$rc" 'adapter log view succeeds'
  /usr/bin/ruby -rjson -e '
    a = JSON.parse(ARGV.fetch(0))
    r = JSON.parse(ARGV.fetch(1))
    abort unless a.values_at("format", "program", "view", "scope", "count") == [1, "ug-client", "log", "public", 1]
    abort unless a["log"] == r["log"]
  ' "$out" "$raw" || fail 'adapter log view mirrors the public log row'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" events --published "$CM_PUB" --cursor 1) || rc=$?
  assert_eq 0 "$rc" 'adapter events replay succeeds'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    abort unless d.values_at("format", "program", "view", "scope", "count", "last_cursor") == [1, "ug-client", "events", "public", 1, 2]
    ev = d["events"].first
    abort unless ev.values_at("event", "id", "run", "cursor") == ["end", "fetch-failed", "2", 2]
    abort if ev.key?("text") || ev.key?("do") || ev["since"].to_s.empty? || ev["occurrence_id"].to_s.empty?
  ' "$out" || fail 'adapter events view replays after a cursor'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" events --published "$CM_PUB" --stream 00000000-0000-4000-8000-000000000000 2>"$CM_T/resync.err") || rc=$?
  assert_eq 78 "$rc" 'adapter forwards a strict stream resync exit'
  assert_eq '' "$out" 'strict resync leaves adapter stdout empty'
  /usr/bin/ruby -rjson -e '
    lines = File.read(ARGV.fetch(0)).lines
    abort unless lines.length == 1
    d = JSON.parse(lines.first)
    abort unless d.values_at("format", "program", "id", "resync", "reason", "exit") ==
      [1, "underground", "resync", true, "stream_mismatch", 78]
    abort unless d["text"] == "the event stream changed" &&
      d["do"] == "reload the status snapshot and resume from its event_cursor"
    abort if lines.first.include?(ARGV.fetch(1)) || lines.first.include?("PRIVATE51")
  ' "$CM_T/resync.err" "$CM_PUB" || fail 'adapter forwards the fixed strict resync payload'

  cp "$CM_PUB" "$CM_T/stale.json" || fail 'copy the status for a stale read'
  /usr/bin/ruby -rjson -e '
    path = ARGV.fetch(0)
    d = JSON.parse(File.read(path))
    d["stale_after"] = "2000-01-01T00:00:00Z"
    File.write(path, JSON.generate(d))
  ' "$CM_T/stale.json" || fail 'make the snapshot stale'
  before=$(_ug_sha256 <"$CM_T/stale.json")
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" status --published "$CM_T/stale.json") || rc=$?
  assert_eq 1 "$rc" 'adapter status marks stale data as attention'
  after=$(_ug_sha256 <"$CM_T/stale.json")
  assert_eq "$before" "$after" 'reading a stale snapshot does not rewrite it'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    abort unless d["state"] == "attention" && d["stale"] == true && d["event_cursor"] == 2
    sm = d["messages"].find { |m| m["id"] == "stale" }
    abort unless sm && %w[text do since].all? { |k| !sm[k].to_s.empty? } && !sm.key?("occurrence_id")
    abort unless d["last_verified_success"].is_a?(Hash)
  ' "$out" || fail 'adapter status shows age and a marked stale problem'

  printf '%s\n' '{"format":1,"program":"underground","state":"ok","facts":[],"messages":[],"last_run":"2020-01-04T20:00:00Z","stale_after":"2999-01-01T00:00:00Z"}' >"$CM_T/older.json"
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" status --published "$CM_T/older.json") || rc=$?
  assert_eq 0 "$rc" 'adapter status reads an older snapshot'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    abort unless d.values_at("state", "messages", "run", "log", "events", "stream_id", "last_verified_success") ==
      ["ok", [], nil, nil, nil, nil, nil]
  ' "$out" || fail 'older snapshots keep explicit unknowns in the adapter view'

  root=$CM_T/root
  mkdir -p "$root/config" || fail 'make an adapter service fixture'
  /usr/bin/ruby -rjson -retc -e '
    root = ARGV.fetch(0)
    name = Etc.getpwuid(Process.uid).name
    owner = name == "owner" ? "fixtureowner" : "owner"
    services = [
      {"name" => "zeta", "as" => "agent", "enabled" => true, "held" => false},
      {"name" => "ask", "as" => "agent", "enabled" => true, "held" => false},
      {"name" => "beta", "as" => "agent", "enabled" => false, "held" => false}
    ]
    doc = {"format" => 1, "commit" => "0123456789abcdef0123456789abcdef01234567",
           "account" => {"name" => name, "owner" => owner, "folder" => root}, "services" => services}
    File.write(File.join(root, "config", "services-agent.json"), JSON.generate(doc))
  ' "$root" || fail 'write the adapter service manifest'
  chmod 444 "$root/config/services-agent.json"
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" services --root "$root") || rc=$?
  assert_eq 0 "$rc" "adapter services view succeeds ($out)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    abort unless d.values_at("format", "program", "view", "scope", "enabled") == [1, "ug-client", "services", "agent", %w[ask zeta]]
    r = d["result"]
    abort unless r.is_a?(Hash) && r["program"] == "ug-switch" && r["state"] == "ok"
    fact = Array(r["facts"]).find { |f| f["name"] == "enabled_count" }
    abort unless fact && fact["text"] == "2"
  ' "$out" || fail 'adapter services view keeps the ordered agent list and result'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" services --root "$CM_T/missing") || rc=$?
  assert_eq 78 "$rc" 'adapter services forwards a missing manifest refusal'
  assert_contains '"id":"services-manifest"' "$out" 'the adapter refusal names the service manifest'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" status --published "$CM_T/none.json" 2>"$CM_T/status.err") || rc=$?
  assert_eq 78 "$rc" 'adapter status forwards a missing snapshot exit'
  assert_eq '' "$out" 'adapter status keeps stdout empty on a missing snapshot'
  [[ -s $CM_T/status.err ]] || fail 'adapter status writes the public error to stderr'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" --bad 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" 'adapter rejects an unknown option'
  exits=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" help exits)
  assert_contains 'settings|78|' "$exits" 'adapter help exits prints the shared exit codes'
}

t_52_7() {
  local dir=$UG_REPO_ROOT/tests/clients client out second
  for client in terminal omp opencode hermes; do
    [[ -x $dir/$client ]] || fail "the $client client acceptance driver is missing or not executable"
    out=$("$dir/$client") || fail "the $client client acceptance driver failed"
    second=$("$dir/$client") || fail "the $client client acceptance driver failed on repeat"
    assert_eq "$out" "$second" "the $client acceptance proof is deterministic"
    /usr/bin/ruby -rjson -e '
      client, raw = ARGV
      d = JSON.parse(raw)
      abort unless d.values_at("format", "program", "client") == [1, "ug-client-acceptance", client]
      abort unless d.values_at("mode", "passed") == ["isolated-fixture-standin", true]
      abort unless d["harness"] == {"installed" => false, "standin" => true}
      abort unless d["fixture"] == {"isolated" => true, "fresh" => true, "deterministic" => true}
      abort unless d["errors"] == []
      abort unless d["candidate_digest"].is_a?(String) && d["candidate_digest"].match?(/\A[0-9a-f]{64}\z/)
      cases = d["cases"]
      abort unless cases.is_a?(Hash) && cases.length == 16 && cases.values.all? { |v| v == true }
      abort unless d["readers"].is_a?(Hash) && d["readers"].dig("api", "scope") == "public" &&
        d["readers"].dig("mcp", "tools") == %w[status log events]
      o = d["observer"]
      abort unless o.values_at("receipt_effect", "receipt_args", "refused_effect", "settings_seen", "state_runs", "private_token_seen", "stale_file_unchanged") ==
        [1, "job-a --status", 0, "sample 1.0", 2, false, true]
      abort if raw.include?("ug-client-accept.") || raw.include?("PRIVATE-CLIENT-DECOY") || raw.include?("owner/host.yml")
      abort unless d["limitations"].is_a?(Array) && d["limitations"].size == 3
    ' "$client" "$out" || fail "the $client acceptance proof is incomplete or leaked the fixture"
  done
}

t_52_8() {
  cm_fixture
  cm_record err fetch-failed 'the source did not answer' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a fault for adapter neutrality'
  local client home out base='' base_stable='' stable='' events_base='' rc=0 raw before after
  before=$(_ug_sha256 <"$CM_PUB")
  for client in terminal omp opencode hermes; do
    home=$CM_T/homes/$client
    mkdir -p "$home" || fail "make the $client home"
    case $client in
      omp) mkdir -p "$home/.omp"; printf '{}\n' >"$home/.omp/config.json" ;;
      opencode) mkdir -p "$home/.config/opencode"; printf '{}\n' >"$home/.config/opencode/config.json" ;;
      hermes) mkdir -p "$home/.hermes"; printf '{}\n' >"$home/.hermes/config.json" ;;
    esac
    rc=0
    out=$(cc_env_client "$client" "$home" "$CM_CORE/bin/ug-client" status --published "$CM_PUB") || rc=$?
    assert_eq 1 "$rc" "adapter status exit is the same for $client"
    stable=$(/usr/bin/ruby -rjson -e 'd = JSON.parse(ARGV.fetch(0)); abort unless d["age_seconds"].is_a?(Integer); d.delete("age_seconds"); puts JSON.generate(d)' "$out") ||
      fail "adapter status for $client is not valid JSON"
    if [[ -z $base_stable ]]; then base=$out; base_stable=$stable; else assert_eq "$base_stable" "$stable" "adapter status does not depend on the $client environment"; fi
    rc=0
    out=$(cc_env_client "$client" "$home" "$CM_CORE/bin/ug-client" events --published "$CM_PUB") || rc=$?
    assert_eq 0 "$rc" "adapter events exit is the same for $client"
    if [[ -z $events_base ]]; then events_base=$out; else assert_eq "$events_base" "$out" "adapter events do not depend on the $client environment"; fi
  done
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    keys = %w[format program view scope state last_run stale_after age_seconds stale event_cursor stream_id last_verified_success facts messages run log events]
    abort unless d.keys.sort == keys.sort
    abort unless d["view"] == "status" && d["state"] == "attention"
    ev = JSON.parse(ARGV.fetch(1))
    abort unless ev.keys.sort == %w[format program view scope count last_cursor events].sort
    abort unless ev["view"] == "events" && ev["count"] == 1 && ev["last_cursor"] == 1
  ' "$base" "$events_base" || fail 'adapter outputs keep the stable neutral key set'
  [[ $base != *"$CM_T/homes"* && $base != *OMP_HOME* && $base != *OPENCODE_CONFIG* && $base != *HERMES_HOME* ]] ||
    fail 'adapter output leaked harness environment names or paths'
  [[ $events_base != *"$CM_T/homes"* && $events_base != *OMP_HOME* && $events_base != *OPENCODE_CONFIG* && $events_base != *HERMES_HOME* ]] ||
    fail 'adapter events leaked harness environment names or paths'

  mv "$CM_FOLDER" "$CM_T/private-owner" && mv "$CM_CONFIG" "$CM_T/private-host" || fail 'isolate the owner files'
  out=$(cc_env_client terminal "$CM_T/homes/terminal" "$CM_CORE/bin/ug-client" status --published "$CM_PUB")
  stable=$(/usr/bin/ruby -rjson -e 'd = JSON.parse(ARGV.fetch(0)); d.delete("age_seconds"); puts JSON.generate(d)' "$out")
  assert_eq "$base_stable" "$stable" 'adapter reads only the published file without owner files'
  after=$(_ug_sha256 <"$CM_PUB")
  assert_eq "$before" "$after" 'adapter reads do not rewrite the published snapshot'

  rc=0
  raw=$(env -i HOME="$CM_T/homes/terminal" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) || rc=$?
  assert_eq 1 "$rc" 'raw ug-status keeps its attention exit'
  /usr/bin/ruby -rjson -e '
    require ARGV.fetch(0)
    raw = JSON.parse(ARGV.fetch(1))
    view = JSON.parse(ARGV.fetch(2))
    abort unless raw.values_at("format", "program") == [1, "underground"]
    view_from_raw = UG::Events.status_view(raw)
    abort unless view_from_raw.reject { |k, _| k == "age_seconds" } == view.reject { |k, _| k == "age_seconds" }
    abort unless UG::Events.events_view([]) ==
      {"format" => 1, "program" => "ug-client", "view" => "events", "scope" => "public", "count" => 0, "last_cursor" => nil, "events" => []}
    abort unless UG::Events.log_view([]).values_at("view", "count") == ["log", 0]
    abort unless UG::Events.services_view({"enabled" => ["ask"], "result" => {"format" => 1}}).values_at("view", "scope", "enabled") ==
      ["services", "agent", ["ask"]]
  ' "$CM_CORE/lib/events.rb" "$raw" "$base" || fail 'adapter helper and CLI views stay compatible and neutral'
}

t_52_9() {
  cm_fixture
  mkdir "$CM_T/client" || fail 'create an empty client home'
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a first fault for independent readers'
  cm_record ok abc1234 '{}'
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a second fault for independent readers'
  local before after out rc=0
  before=$(_ug_sha256 <"$CM_PUB")
  mv "$CM_FOLDER" "$CM_T/private-owner" && mv "$CM_CONFIG" "$CM_T/private-host" || fail 'isolate the owner files'
  rc=0
  env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-status" --published "$CM_PUB" --json >"$CM_T/status.json" || rc=$?
  assert_eq 1 "$rc" 'the independent status read sees attention'
  env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --last 1 >"$CM_T/log.jsonl" || fail 'the independent log read failed'
  env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events --cursor 0 >"$CM_T/events.jsonl" || fail 'the independent event read failed'
  rc=0
  env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" status --published "$CM_PUB" >"$CM_T/adapter.json" || rc=$?
  assert_eq 1 "$rc" 'the independent adapter status read sees attention'
  env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-client" events --published "$CM_PUB" --cursor 0 >"$CM_T/adapter-events.json" || fail 'the independent adapter events read failed'
  after=$(_ug_sha256 <"$CM_PUB")
  assert_eq "$before" "$after" 'public reads leave the published snapshot unchanged'
  out=$(cd "$CM_T/client" && find . -print | LC_ALL=C sort) || fail 'cannot inspect the client home'
  assert_eq '.' "$out" 'public readers create no client files'
  /usr/bin/ruby -rjson - "$CM_T/status.json" "$CM_T/log.jsonl" "$CM_T/events.jsonl" "$CM_T/adapter.json" "$CM_T/adapter-events.json" "$CM_PUB" <<'RUBY' || fail 'an independent reader sees the versioned public records'
require 'json'
status_path, log_path, events_path, adapter_path, adapter_events_path, pub_path = ARGV
s = JSON.parse(File.read(status_path))
p = JSON.parse(File.read(pub_path))
l = File.read(log_path).lines.map { |line| JSON.parse(line) }
e = File.read(events_path).lines.map { |line| JSON.parse(line) }
a = JSON.parse(File.read(adapter_path))
ae = JSON.parse(File.read(adapter_events_path))
abort unless s['format'] == 1 && s['program'] == 'underground' && s['state'] == 'attention'
%w[state facts messages run log events event_history last_run stale_after event_cursor stream_id].each do |key|
  abort "published mismatch #{key}" unless s[key] == p[key]
end
abort unless s['event_cursor'] == 3 && s['event_history'] == e && e.map { |x| x['cursor'] } == [1, 2, 3]
abort unless e.map { |x| x['event'] } == %w[begin end begin]
abort unless e[0]['occurrence_id'] == e[1]['occurrence_id'] && e[2]['occurrence_id'] != e[0]['occurrence_id']
abort unless e.all? { |x| x.is_a?(Hash) && x['format'] == 1 && !x.key?('text') && !x.key?('do') && x['occurrence_id'].is_a?(String) }
abort unless l.length == 1 && l[0]['format'] == 1 && l[0]['run'] == '3' && l[0]['block'] == 'sync' && l[0]['level'] == 'error' && l[0]['text'] == 'sync failed' && l[0]['time'] == s['last_run']
m = s['messages'].find { |x| x['id'] == 'fetch-failed' }
abort unless m && m['text'] == 'source failed [removed]' && m['do'] == 'check the network' && m['since'].is_a?(String) && m['occurrence_id'] == e[2]['occurrence_id']
abort unless a.values_at('format', 'program', 'view', 'scope') == [1, 'ug-client', 'status', 'public']
abort unless a['state'] == s['state'] && a['run'] == s['run'] && a['event_cursor'] == s['event_cursor'] && a['stream_id'] == s['stream_id'] && a['events'] == s['events'] && a['log'] == l && a['facts'] == s['facts'] && a['messages'] == s['messages']
abort unless ae.values_at('format', 'program', 'view', 'scope', 'count', 'last_cursor') == [1, 'ug-client', 'events', 'public', 3, 3] && ae['events'] == e
abort if [s, l, e, a, ae].inspect.include?('PRIVATE52')
puts JSON.generate('status_run' => s['run'], 'log_run' => l[0]['run'], 'events' => e.length, 'cursor' => s['event_cursor'], 'stream' => s['stream_id'].is_a?(String) && s['stream_id'].size == 36, 'occurrence_shared' => e[0]['occurrence_id'] == e[1]['occurrence_id'])
RUBY
  out=$(/usr/bin/python3 -I -B - "$CM_T/status.json" "$CM_T/log.jsonl" "$CM_T/events.jsonl" "$CM_PUB" <<'PY'
import json
import sys
status_path, log_path, events_path, pub_path = sys.argv[1:]
with open(status_path, encoding='utf-8') as fh:
    s = json.load(fh)
with open(pub_path, encoding='utf-8') as fh:
    p = json.load(fh)
with open(log_path, encoding='utf-8') as fh:
    l = [json.loads(line) for line in fh if line.strip()]
with open(events_path, encoding='utf-8') as fh:
    e = [json.loads(line) for line in fh if line.strip()]
assert s['format'] == 1 and s['program'] == 'underground' and s['state'] == 'attention'
assert s['event_cursor'] == 3 and len(e) == 3 and [x['cursor'] for x in e] == [1, 2, 3]
assert [x['event'] for x in e] == ['begin', 'end', 'begin']
assert e[0]['occurrence_id'] == e[1]['occurrence_id'] and e[2]['occurrence_id'] != e[0]['occurrence_id']
assert len(l) == 1 and l[0]['format'] == 1 and l[0]['run'] == s['run'] == '3'
assert all(s[k] == p[k] for k in ('state', 'facts', 'messages', 'run', 'log', 'events', 'event_history', 'last_run', 'stale_after', 'event_cursor', 'stream_id'))
assert 'PRIVATE52' not in json.dumps([s, l, e])
print(json.dumps({'status_run': s['run'], 'log_run': l[0]['run'], 'events': len(e), 'cursor': s['event_cursor'], 'stream': isinstance(s['stream_id'], str) and len(s['stream_id']) == 36, 'occurrence_shared': e[0]['occurrence_id'] == e[1]['occurrence_id']}, separators=(',', ':')))
PY
  ) || fail 'a second independent reader sees the same public records'
  assert_eq '{"status_run":"3","log_run":"3","events":3,"cursor":3,"stream":true,"occurrence_shared":true}' "$out" 'both independent readers agree on versioned public fields'
}

t_52_10() {
  cm_fixture
  mkdir "$CM_T/client" "$CM_T/homes" || fail 'create client homes'
  local client home out rc=0 bad=$CM_T/bad-event.json base='' normalized
  for client in terminal omp opencode hermes; do
    home=$CM_T/homes/$client
    mkdir -p "$home/.omp" "$home/.config/opencode" "$home/.hermes" || fail "create the $client home"
    printf 'PRIVATE-VENDOR-52\n' >"$home/settings.txt"
    printf '{"vendor":"PRIVATE-VENDOR-52"}\n' >"$home/.omp/config.json"
    printf '{"vendor":"PRIVATE-VENDOR-52"}\n' >"$home/.config/opencode/config.json"
    printf '{"vendor":"PRIVATE-VENDOR-52"}\n' >"$home/.hermes/config.json"
  done
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  cp "$CM_PUB" "$CM_T/additive.json" || fail 'copy the status for an additive field'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["additive_field"] = "kept"
File.write(path, JSON.generate(data))
' "$CM_T/additive.json" || fail 'cannot add an additive status field'
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-status" --json --published "$CM_T/additive.json" 2>"$CM_T/version.err") || rc=$?
  assert_eq 1 "$rc" 'an additive status field keeps the public exit meaning'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
exit 1 unless d["format"] == 1 && d["additive_field"] == "kept" && d["state"] == "attention"
' "$out" || fail 'an additive status field stays readable'
  cp "$CM_PUB" "$CM_T/version.json" || fail 'copy the status for an unknown format'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["format"] = 2
File.write(path, JSON.generate(data))
' "$CM_T/version.json" || fail 'cannot set an unknown status format'
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-status" --json --published "$CM_T/version.json" 2>"$CM_T/version.err") || rc=$?
  assert_eq 78 "$rc" 'an unknown status format is refused'
  assert_eq '' "$out" 'an unknown status format prints nothing'

  cp "$CM_PUB" "$bad" || fail 'copy the status for a bad event'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["event_history"].first["text"] = "hidden"
data["events"].first["text"] = "hidden"
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot add an extra event field'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>"$CM_T/version.err") || rc=$?
  assert_eq 78 "$rc" 'an extra event field is refused by ug-log'
  assert_eq '' "$out" 'an extra event field prints no events'
  rc=0
  out=$("$CM_CORE/bin/ug-client" events --published "$bad" --cursor 0 2>"$CM_T/version.err") || rc=$?
  assert_eq 78 "$rc" 'an extra event field is refused by the adapter'
  assert_eq '' "$out" 'an extra event field prints no adapter events'
  cp "$CM_PUB" "$bad" || fail 'copy the status for an unknown event kind'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["event_history"].first["event"] = "bogus"
data["events"].first["event"] = "bogus"
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot set an unknown event kind'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>"$CM_T/version.err") || rc=$?
  assert_eq 78 "$rc" 'an unknown event kind is refused'
  assert_eq '' "$out" 'an unknown event kind prints no events'
  cp "$CM_PUB" "$bad" || fail 'copy the status for an unknown event format'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["event_history"].first["format"] = 2
data["events"].first["format"] = 2
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot set an unknown event format'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>"$CM_T/version.err") || rc=$?
  assert_eq 78 "$rc" 'an unknown event format is refused'
  assert_eq '' "$out" 'an unknown event format prints no events'

  for client in terminal omp opencode hermes; do
    home=$CM_T/homes/$client
    rc=0
    out=$(cc_env_client "$client" "$home" "$CM_CORE/bin/ug-client" status --published "$CM_PUB") || rc=$?
    assert_eq 1 "$rc" "$client adapter status needs no API or MCP listener"
    normalized=$(/usr/bin/ruby -rjson -e '
d = JSON.parse(STDIN.read)
d.delete("age_seconds")
puts JSON.generate(d)
' <<<"$out")
    if [[ -z $base ]]; then
      base=$normalized
      /usr/bin/ruby -rjson -e '
keys = %w[format program view scope state last_run stale_after age_seconds stale event_cursor stream_id last_verified_success facts messages run log events]
d = JSON.parse(ARGV[0])
exit 1 unless d.keys.sort == keys.sort
' "$out" || fail 'adapter status prints only the documented public fields'
    else
      assert_eq "$base" "$normalized" "$client adapter output matches without vendor policy"
    fi
    [[ $out != *PRIVATE-VENDOR-52* && $out != *PRIVATE52* && $out != *"$CM_T/homes"* ]] ||
      fail "$client adapter leaked vendor policy or private content"
  done
}

t_52_15() {
  cm_fixture
  mkdir "$CM_T/client" || fail 'create an empty client home'
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a first fault for the API reader'
  cm_record ok abc1234 '{}'
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a second fault for the API reader'
  local before after rc=0 raw_status raw_log raw_events out
  before=$(_ug_sha256 <"$CM_PUB")
  rc=0
  raw_status=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) || rc=$?
  assert_eq 1 "$rc" 'raw status sees attention before API comparison'
  raw_log=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --last 1) ||
    fail 'raw log read failed'
  raw_events=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events --cursor 0) ||
    fail 'raw events read failed'
  printf '%s\n' "$raw_status" >"$CM_T/raw-status.json" || fail 'save raw status'
  printf '%s\n' "$raw_log" >"$CM_T/raw-log.jsonl" || fail 'save raw log'
  printf '%s\n' "$raw_events" >"$CM_T/raw-events.jsonl" || fail 'save raw events'
  mv "$CM_FOLDER" "$CM_T/private-owner" && mv "$CM_CONFIG" "$CM_T/private-host" || fail 'isolate the owner files'

  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-api" status --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'API status exits 1 for attention'
  printf '%s\n' "$out" >"$CM_T/api-status.json" || fail 'save API status'
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-api" log --published "$CM_PUB") ||
    fail 'API log exited nonzero'
  printf '%s\n' "$out" >"$CM_T/api-log.json" || fail 'save API log'
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-api" events --published "$CM_PUB" --cursor 0) ||
    fail 'API events exited nonzero'
  printf '%s\n' "$out" >"$CM_T/api-events.json" || fail 'save API events'

  for action in services run switch; do
    rc=0
    out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-api" "$action" --published "$CM_PUB" 2>/dev/null) || rc=$?
    assert_eq 64 "$rc" "API refuses $action as a read-only view"
  done
  rc=0
  out=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-api" status --root "$CM_T" 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" 'API status refuses --root'

  /usr/bin/ruby -rjson - "$CM_T/raw-status.json" "$CM_T/raw-log.jsonl" "$CM_T/raw-events.jsonl" \
    "$CM_T/api-status.json" "$CM_T/api-log.json" "$CM_T/api-events.json" <<'RUBY' || fail 'API reader does not match the public primitives'
raw_status = JSON.parse(File.read(ARGV[0]))
raw_log = File.read(ARGV[1]).lines.map { |line| JSON.parse(line) }
raw_events = File.read(ARGV[2]).lines.map { |line| JSON.parse(line) }
api_status = JSON.parse(File.read(ARGV[3]))
api_log = JSON.parse(File.read(ARGV[4]))
api_events = JSON.parse(File.read(ARGV[5]))
abort unless api_status.values_at('format', 'program', 'view', 'scope') == [1, 'ug-api', 'status', 'public']
fields = %w[state last_run stale_after stale event_cursor stream_id facts messages run log events]
abort unless fields.all? { |key| api_status[key] == raw_status[key] }
abort unless api_status['age_seconds'].is_a?(Integer) && raw_status['age_seconds'].is_a?(Integer)
abort unless api_status['last_verified_success'].nil?
abort unless api_status['messages'].first['occurrence_id'] == raw_events.last['occurrence_id']
abort unless api_status['event_history'].nil?
abort unless api_log.values_at('format', 'program', 'view', 'scope', 'count') == [1, 'ug-api', 'log', 'public', 1]
abort unless api_log['log'] == raw_log
abort unless api_events.values_at('format', 'program', 'view', 'scope', 'count', 'last_cursor', 'complete') ==
  [1, 'ug-api', 'events', 'public', 3, 3, true]
abort unless api_events['events'] == raw_events
abort unless raw_events.map { |row| row['cursor'] } == [1, 2, 3]
abort unless raw_events[0]['occurrence_id'] == raw_events[1]['occurrence_id']
abort unless raw_events[2]['occurrence_id'] != raw_events[0]['occurrence_id']
text = [api_status, api_log, api_events].inspect
abort if text.include?('PRIVATE52') || text.include?('private-owner') || text.include?('private-host')
RUBY
  after=$(_ug_sha256 <"$CM_PUB")
  assert_eq "$before" "$after" 'API reads leave the published snapshot unchanged'
  out=$(cd "$CM_T/client" && find . -print | LC_ALL=C sort) || fail 'inspect the API client home'
  assert_eq '.' "$out" 'API reader creates no client files'
}

t_52_16() {
  cm_fixture
  mkdir "$CM_T/client" || fail 'create an empty client home'
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a first fault for the MCP reader'
  cm_record ok abc1234 '{}'
  cm_record err fetch-failed 'source failed token=PRIVATE52' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a second fault for the MCP reader'
  local before after rc=0 out raw_status raw_log raw_events
  before=$(_ug_sha256 <"$CM_PUB")
  rc=0
  raw_status=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) || rc=$?
  assert_eq 1 "$rc" 'raw status sees attention before MCP comparison'
  raw_log=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --last 1) ||
    fail 'raw log read failed'
  raw_events=$(env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events --cursor 0) ||
    fail 'raw events read failed'
  printf '%s\n' "$raw_status" >"$CM_T/raw-status.json" || fail 'save raw status'
  printf '%s\n' "$raw_log" >"$CM_T/raw-log.jsonl" || fail 'save raw log'
  printf '%s\n' "$raw_events" >"$CM_T/raw-events.jsonl" || fail 'save raw events'
  mv "$CM_FOLDER" "$CM_T/private-owner" && mv "$CM_CONFIG" "$CM_T/private-host" || fail 'isolate the owner files'

  rc=0
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"log","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"events","arguments":{"cursor":0}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write","arguments":{}}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"services","arguments":{}}}'
  } | env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-mcp" --published "$CM_PUB" \
    >"$CM_T/mcp.jsonl" 2>"$CM_T/mcp.err" || rc=$?
  assert_eq 0 "$rc" 'MCP reader session exits 0'
  /usr/bin/ruby -rjson - "$CM_T/raw-status.json" "$CM_T/raw-log.jsonl" "$CM_T/raw-events.jsonl" "$CM_T/mcp.jsonl" <<'RUBY' || fail 'MCP reader fields or authority differ'
raw_status = JSON.parse(File.read(ARGV[0]))
raw_log = File.read(ARGV[1]).lines.map { |line| JSON.parse(line) }
raw_events = File.read(ARGV[2]).lines.map { |line| JSON.parse(line) }
raw_mcp = File.read(ARGV[3])
rows = raw_mcp.lines.map { |line| JSON.parse(line) }
docs = {}
rows.each { |row| docs[row['id']] = row }
abort unless docs.keys.sort == [1, 2, 3, 4, 5, 6, 7]
init = docs[1]['result']
abort unless init['serverInfo'] == { 'name' => 'ug-mcp', 'version' => '1' } && init['capabilities']['tools'].is_a?(Hash)
tools = docs[2]['result']['tools']
abort unless tools.is_a?(Array) && tools.map { |tool| tool['name'] } == %w[status log events]
allowed = %w[published run last cursor all stream]
abort unless tools.all? { |tool| tool['inputSchema']['additionalProperties'] == false &&
  (tool['inputSchema']['properties'].keys - allowed).empty? }
status_result = docs[3]['result']
abort unless status_result['isError'] == false
status = status_result['structuredContent']
abort unless status.values_at('format', 'program', 'view', 'scope') == [1, 'ug-mcp', 'status', 'public']
fields = %w[state last_run stale_after stale event_cursor stream_id facts messages run log events]
abort unless fields.all? { |key| status[key] == raw_status[key] }
abort unless status['age_seconds'].is_a?(Integer) && raw_status['age_seconds'].is_a?(Integer)
abort unless status['last_verified_success'].nil?
abort unless status['messages'].first['occurrence_id'] == raw_events.last['occurrence_id']
log_result = docs[4]['result']
abort unless log_result['isError'] == false
log = log_result['structuredContent']
abort unless log.values_at('format', 'program', 'view', 'scope', 'count') == [1, 'ug-mcp', 'log', 'public', 1]
abort unless log['log'] == raw_log
events_result = docs[5]['result']
abort unless events_result['isError'] == false
events = events_result['structuredContent']
abort unless events.values_at('format', 'program', 'view', 'scope', 'count', 'last_cursor', 'complete') ==
  [1, 'ug-mcp', 'events', 'public', 3, 3, true]
abort unless events['events'] == raw_events
[6, 7].each do |id|
  result = docs[id]['result']
  abort unless result['isError'] == true && result['structuredContent']['exit'] == 64
  abort unless result['structuredContent']['error'].include?('unknown tool')
end
abort if raw_mcp.include?('PRIVATE52') || raw_mcp.include?('private-owner') || raw_mcp.include?('private-host')
RUBY
  after=$(_ug_sha256 <"$CM_PUB")
  assert_eq "$before" "$after" 'MCP reads leave the published snapshot unchanged'
  out=$(cd "$CM_T/client" && find . -print | LC_ALL=C sort) || fail 'inspect the MCP client home'
  assert_eq '.' "$out" 'MCP reader creates no client files'
}

t_52_17() {
  local dir=$UG_REPO_ROOT/tests/clients client out summary base=''
  for client in terminal omp opencode hermes; do
    out=$("$dir/$client") || fail "the $client client acceptance driver failed"
    summary=$(/usr/bin/ruby -rjson -e '
      raw = STDIN.read
      d = JSON.parse(raw)
      abort unless d["passed"] == true && d["cases"].is_a?(Hash)
      abort unless d["cases"]["api_reader"] == true && d["cases"]["mcp_reader"] == true
      r = d["readers"]
      abort unless r.is_a?(Hash)
      api = r["api"]
      mcp = r["mcp"]
      abort unless api.values_at("program", "scope", "state", "run", "event_cursor", "events", "read_only") ==
        ["ug-api", "public", "ok", "2", 2, 2, true]
      abort unless api["stream_id"] == "7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c"
      abort unless api["occurrence_id"] == "3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90"
      abort unless mcp.values_at("program", "scope", "state", "run", "event_cursor", "events", "read_only") ==
        ["ug-mcp", "public", "ok", "2", 2, 2, true]
      abort unless mcp["tools"] == %w[status log events]
      abort unless mcp["stream_id"] == "7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c"
      abort unless mcp["occurrence_id"] == "3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90"
      abort if raw.include?("ug-client-accept.") || raw.include?("PRIVATE-CLIENT-DECOY") || raw.include?("owner/host.yml")
      puts JSON.generate(r)
    ' <<<"$out") || fail "$client API/MCP reader proof differs"
    if [[ -z $base ]]; then
      base=$summary
    else
      assert_eq "$base" "$summary" "$client API/MCP readers match terminal"
    fi
  done
}

t_52_11() {
  [[ $(id -u) -ne 0 ]] || fail 'the root installer refusal test needs a non-root user'
  ug_mktemp_dir
  local dir=$UG_TMPDIR/root err=$UG_TMPDIR/refuse.err out rc=0 before after mode
  mkdir -p "$dir" || fail 'create a disposable root folder'
  printf 'marker\n' >"$dir/marker" || fail 'write a marker in the root folder'
  before=$(tree_digest "$dir") || fail 'record the disposable root'
  for mode in install prove remove remove-sync repair-firewall-loader; do
    rc=0
    out=$(env -i HOME="$UG_TMPDIR/client" PATH=/usr/bin:/bin "$UG_REPO_ROOT/core/bin/ug-setup-root" "$dir" "$mode" 2>"$err") || rc=$?
    assert_eq 2 "$rc" "non-root ug-setup-root $mode exits refused"
    assert_eq '' "$out" "non-root ug-setup-root $mode prints nothing on stdout"
    assert_contains 'must run as root' "$(cat "$err")" "non-root ug-setup-root $mode names the root rule"
    assert_contains 'run core/bin/ug-setup as the owner' "$(cat "$err")" "non-root ug-setup-root $mode names the owner path"
  done
  rc=0
  out=$(env -i HOME="$UG_TMPDIR/client" PATH=/usr/bin:/bin "$UG_REPO_ROOT/core/bin/ug-setup-root" "$dir" 2>"$err") || rc=$?
  assert_eq 64 "$rc" 'a missing mode is a usage error'
  after=$(tree_digest "$dir") || fail 'record the disposable root after refusal'
  assert_eq "$before" "$after" 'a refused direct root entry changes nothing'
}

t_52_12() {
  ct_sync_fixture
  cp "$CT_CONFIG" "$CT_DIR/host-base.yml" || fail 'save the host config'
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  omp-native:
    schema:
      format: xml
      keys: {}
YAML
  ct_sync_run --check
  assert_eq 78 "$CT_RC" "an invalid validator schema format is refused: $CT_OUT"
  assert_contains 'validators.omp-native' "$CT_OUT" 'the invalid validator schema is named'
  cp "$CT_DIR/host-base.yml" "$CT_CONFIG" || fail 'restore the host config'
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  omp-native:
    schema:
      format: yaml
      keys:
        theme: string
        model: string
        modelRoles: map
        memory: map
        extensions: array
    seconds: 5
YAML
  cat >"$CT_REPO/omp-config.yml" <<'YAML'
# OMP keeps this comment
theme: dark
model: anthropic/example
modelRoles:
  default: anthropic/example:high
  dream: anthropic/example:medium
memory:
  backend: mnemopi
extensions:
  - alpha
YAML
  cp "$CT_REPO/omp-config.yml" "$CT_DIR/omp-good.yml" || fail 'save the OMP config'
  printf 'places:\n  - from: omp-config.yml\n    to: .omp/agent/config.yml\n    validator: omp-native\n' >"$CT_REPO/places.yml"
  ct_publish omp-native-valid
  ct_sync_run
  assert_eq 0 "$CT_RC" "a valid OMP native config syncs: $CT_OUT"
  local good
  good=$(readlink "$CT_ROOT/config/current")
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$good" 'the OMP native sync moves current'
  cmp "$CT_DIR/omp-good.yml" "$CT_ROOT/config/current/omp-config.yml" ||
    fail 'the OMP native file bytes and comments are preserved'
  cat >"$CT_REPO/omp-config.yml" <<'YAML'
# LEAK-OMP-52
theme: dark
bogus_native_setting: true
YAML
  ct_publish omp-native-bad-field
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid OMP native field is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the OMP field refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the OMP field refusal gives the correction'
  [[ $CT_OUT != *LEAK-OMP-52* ]] || fail 'the OMP field refusal leaks file content'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an invalid OMP field keeps current'
  cmp "$CT_DIR/omp-good.yml" "$CT_ROOT/config/current/omp-config.yml" ||
    fail 'an invalid OMP field keeps the old stored content'
  cat >"$CT_REPO/omp-config.yml" <<'YAML'
# LEAK-OMP-52
theme: dark
modelRoles:
  - not-a-map
YAML
  ct_publish omp-native-bad-structure
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid OMP native structure is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the OMP structure refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the OMP structure refusal gives the correction'
  [[ $CT_OUT != *LEAK-OMP-52* ]] || fail 'the OMP structure refusal leaks file content'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an invalid OMP structure keeps current'
  cmp "$CT_DIR/omp-good.yml" "$CT_ROOT/config/current/omp-config.yml" ||
    fail 'an invalid OMP structure keeps the old stored content'
  printf 'theme: [unclosed\n' >"$CT_REPO/omp-config.yml"
  ct_publish omp-native-malformed
  ct_sync_run
  assert_eq 78 "$CT_RC" "malformed OMP native YAML is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the OMP syntax refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the OMP syntax refusal gives the correction'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'malformed OMP YAML keeps current'
  cmp "$CT_DIR/omp-good.yml" "$CT_ROOT/config/current/omp-config.yml" ||
    fail 'malformed OMP YAML keeps the old stored content'
}

t_52_13() {
  ct_sync_fixture
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  opencode-native:
    schema:
      format: json
      keys:
        $schema: string
        theme: string
        model: string
        provider: map
        instructions: [string, array]
        plugin: array
        permission: map
    seconds: 5
YAML
  cat >"$CT_REPO/opencode-config.json" <<'JSON'
{
  "$schema": "https://example.invalid/opencode.json",
  "theme": "dark",
  "model": "provider/example",
  "provider": {
    "example": {}
  },
  "instructions": ["AGENTS.md"],
  "plugin": ["alpha"],
  "permission": {}
}
JSON
  cp "$CT_REPO/opencode-config.json" "$CT_DIR/opencode-good.json" || fail 'save the OpenCode config'
  printf 'places:\n  - from: opencode-config.json\n    to: .config/opencode/config.json\n    validator: opencode-native\n' >"$CT_REPO/places.yml"
  ct_publish opencode-native-valid
  ct_sync_run
  assert_eq 0 "$CT_RC" "a valid OpenCode native config syncs: $CT_OUT"
  local good
  good=$(readlink "$CT_ROOT/config/current")
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$good" 'the OpenCode native sync moves current'
  cmp "$CT_DIR/opencode-good.json" "$CT_ROOT/config/current/opencode-config.json" ||
    fail 'the OpenCode native file bytes are preserved'
  printf '{"theme":"dark","bogus_native_setting":true,"model":"LEAK-OPENCODE-52"}\n' >"$CT_REPO/opencode-config.json"
  ct_publish opencode-native-bad-field
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid OpenCode native field is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the OpenCode field refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the OpenCode field refusal gives the correction'
  [[ $CT_OUT != *LEAK-OPENCODE-52* ]] || fail 'the OpenCode field refusal leaks file content'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an invalid OpenCode field keeps current'
  cmp "$CT_DIR/opencode-good.json" "$CT_ROOT/config/current/opencode-config.json" ||
    fail 'an invalid OpenCode field keeps the old stored content'
  printf '{"theme":"dark","provider":[],"model":"LEAK-OPENCODE-52"}\n' >"$CT_REPO/opencode-config.json"
  ct_publish opencode-native-bad-structure
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid OpenCode native structure is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the OpenCode structure refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the OpenCode structure refusal gives the correction'
  [[ $CT_OUT != *LEAK-OPENCODE-52* ]] || fail 'the OpenCode structure refusal leaks file content'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an invalid OpenCode structure keeps current'
  cmp "$CT_DIR/opencode-good.json" "$CT_ROOT/config/current/opencode-config.json" ||
    fail 'an invalid OpenCode structure keeps the old stored content'
  printf '{"theme":"dark","provider":[]\n' >"$CT_REPO/opencode-config.json"
  ct_publish opencode-native-malformed
  ct_sync_run
  assert_eq 78 "$CT_RC" "malformed OpenCode native JSON is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the OpenCode syntax refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the OpenCode syntax refusal gives the correction'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'malformed OpenCode JSON keeps current'
  cmp "$CT_DIR/opencode-good.json" "$CT_ROOT/config/current/opencode-config.json" ||
    fail 'malformed OpenCode JSON keeps the old stored content'
}

t_52_14() {
  ct_sync_fixture
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  hermes-native:
    schema:
      format: yaml
      keys:
        _config_version: integer
        agent: map
        model: map
        telemetry: map
YAML
  cat >"$CT_REPO/hermes-config.yaml" <<'YAML'
# Hermes keeps this comment
_config_version: 2
agent:
  max_turns: 60
model:
  default: local/example
telemetry:
  enabled: false
YAML
  cp "$CT_REPO/hermes-config.yaml" "$CT_DIR/hermes-good.yaml" || fail 'save the Hermes config'
  printf 'places:\n  - from: hermes-config.yaml\n    to: .hermes/config.yaml\n    validator: hermes-native\n' >"$CT_REPO/places.yml"
  ct_publish hermes-native-valid
  ct_sync_run
  assert_eq 0 "$CT_RC" "a valid Hermes native config syncs: $CT_OUT"
  local good
  good=$(readlink "$CT_ROOT/config/current")
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$good" 'the Hermes native sync moves current'
  cmp "$CT_DIR/hermes-good.yaml" "$CT_ROOT/config/current/hermes-config.yaml" ||
    fail 'the Hermes native file bytes and comments are preserved'
  cat >"$CT_REPO/hermes-config.yaml" <<'YAML'
# LEAK-HERMES-52
_config_version: 2
bogus_native_setting: true
YAML
  ct_publish hermes-native-bad-field
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid Hermes native field is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the Hermes field refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the Hermes field refusal gives the correction'
  [[ $CT_OUT != *LEAK-HERMES-52* ]] || fail 'the Hermes field refusal leaks file content'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an invalid Hermes field keeps current'
  cmp "$CT_DIR/hermes-good.yaml" "$CT_ROOT/config/current/hermes-config.yaml" ||
    fail 'an invalid Hermes field keeps the old stored content'
  cat >"$CT_REPO/hermes-config.yaml" <<'YAML'
# LEAK-HERMES-52
_config_version: 2
agent: []
model:
  default: LEAK-HERMES-52
YAML
  ct_publish hermes-native-bad-structure
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid Hermes native structure is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the Hermes structure refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the Hermes structure refusal gives the correction'
  [[ $CT_OUT != *LEAK-HERMES-52* ]] || fail 'the Hermes structure refusal leaks file content'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an invalid Hermes structure keeps current'
  cmp "$CT_DIR/hermes-good.yaml" "$CT_ROOT/config/current/hermes-config.yaml" ||
    fail 'an invalid Hermes structure keeps the old stored content'
  printf '_config_version: 2\nagent: [unclosed\n' >"$CT_REPO/hermes-config.yaml"
  ct_publish hermes-native-malformed
  ct_sync_run
  assert_eq 78 "$CT_RC" "malformed Hermes native YAML is refused: $CT_OUT"
  assert_contains 'invalid native setting' "$CT_OUT" 'the Hermes syntax refusal names the native setting'
  assert_contains 'correct the named setting' "$CT_OUT" 'the Hermes syntax refusal gives the correction'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'malformed Hermes YAML keeps current'
  cmp "$CT_DIR/hermes-good.yaml" "$CT_ROOT/config/current/hermes-config.yaml" ||
    fail 'malformed Hermes YAML keeps the old stored content'
}

cc_guard_fixture() {
  ug_mktemp_dir
  local base
  base=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the guard fixture'
  CC_GUARD_ROOT=$base/root
  CC_GUARD_STORE=$CC_GUARD_ROOT/config
  CC_GUARD_DATA=$CC_GUARD_ROOT/owner
  CC_GUARD_OWNER_HOME=$base/ownerhome
  CC_GUARD_COMMIT=0123456789abcdef0123456789abcdef01234567
  mkdir -p "$CC_GUARD_ROOT/bin" "$CC_GUARD_ROOT/lib" "$CC_GUARD_STORE" "$CC_GUARD_DATA" "$CC_GUARD_OWNER_HOME" ||
    fail 'cannot make the guard fixture'
  chmod 755 "$CC_GUARD_ROOT" "$CC_GUARD_ROOT/bin" "$CC_GUARD_ROOT/lib" "$CC_GUARD_STORE" ||
    fail 'cannot set the guard fixture folder modes'
  chmod 700 "$CC_GUARD_DATA" "$CC_GUARD_OWNER_HOME" ||
    fail 'cannot close the owner folders'
}

cc_guard_ruby() {
  local mode=$1 path=${2:-}
  /usr/bin/ruby - "$UG_REPO_ROOT/core" "$CC_GUARD_ROOT" "$CC_GUARD_OWNER_HOME" "$mode" "$path" <<'RUBY'
require File.join(ARGV[0], 'lib', 'guard')
g = UG::Guard.new(
  { 'account' => { 'name' => 'agent', 'owner' => 'owner', 'folder' => ARGV[1] } },
  users: { 'owner' => { uid: Process.uid, home: ARGV[2] }, 'agent' => nil, 'live' => nil }
)
begin
  case ARGV[3]
  when 'walls' then g.check_walls!
  when 'file' then g.check_path!(ARGV[4])
  else abort "unknown mode #{ARGV[3]}"
  end
  puts 'ok'
rescue UG::Error => e
  puts "#{e.code} #{e.id} #{e.message}"
end
RUBY
}

t_52_18() {
  local driver=$UG_REPO_ROOT/tests/proof-drivers/opencode-config.bash
  local out rc=0 file commit_dir commit_file
  [[ -x $driver ]] || fail 'the OpenCode config proof driver is not executable'
  bash -n "$driver" || fail 'the OpenCode config proof driver is not valid bash'

  cc_guard_fixture
  out=$(cc_guard_ruby walls) || fail "the guard wall check failed: $out"
  assert_eq 'ok' "$out" 'the guarded secure walls pass'

  chmod 0777 "$CC_GUARD_STORE" || fail 'cannot open the config store mode'
  out=$(cc_guard_ruby walls) || fail "the config store wall check failed: $out"
  assert_contains '77 guard-wall' "$out" 'the config store wall refusal names the guard wall'
  assert_contains 'open to group or others' "$out" 'the config store wall refusal names the open mode'
  chmod 755 "$CC_GUARD_STORE" || fail 'cannot restore the config store mode'

  mkdir -p "$CC_GUARD_STORE/commit" || fail 'cannot make the config commit folder'
  chmod 755 "$CC_GUARD_STORE/commit" || fail 'cannot set the config commit folder mode'
  file=$CC_GUARD_STORE/commit/AGENTS.md
  printf 'agent rules\n' >"$file" || fail 'cannot write the stored file'
  chmod 444 "$file" || fail 'cannot make the stored file read-only'
  out=$(cc_guard_ruby file "$file") || fail "the stored file check failed: $out"
  assert_eq 'ok' "$out" 'a read-only stored file passes the path guard'
  chmod 644 "$file" || fail 'cannot make the stored file writable'
  out=$(cc_guard_ruby file "$file") || fail "the writable stored file check failed: $out"
  assert_contains '77 guard-path' "$out" 'the writable stored file refusal names the path guard'
  assert_contains 'is writable' "$out" 'the writable stored file refusal names the writability'
  chmod 444 "$file" || fail 'cannot restore the stored file mode'

  commit_dir=$CC_GUARD_DATA/commits/$CC_GUARD_COMMIT
  commit_file=$commit_dir/rules.json
  mkdir -p "$commit_dir" || fail 'cannot make the owner commit copy'
  chmod 700 "$commit_dir" || fail 'cannot close the owner commit copy folder'
  printf '{}\n' >"$commit_file" || fail 'cannot write the owner commit copy file'
  chmod 400 "$commit_file" || fail 'cannot close the owner commit copy file'
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$commit_dir" "$commit_file" <<'RUBY'
require File.join(ARGV[0], 'lib', 'places')
p = UG::Places.allocate
begin
  p.send(:verify_private_tree!, ARGV[1])
  puts 'ok'
rescue UG::Error => e
  puts "#{e.code} #{e.id} #{e.message}"
end
RUBY
) || fail "the owner commit copy check failed: $out"
  assert_eq 'ok' "$out" 'a closed owner commit copy passes the privacy check'
  chmod 600 "$commit_file" || fail 'cannot open the owner commit copy file'
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$commit_dir" "$commit_file" <<'RUBY'
require File.join(ARGV[0], 'lib', 'places')
p = UG::Places.allocate
begin
  p.send(:verify_private_tree!, ARGV[1])
  puts 'ok'
rescue UG::Error => e
  puts "#{e.code} #{e.id} #{e.message}"
end
RUBY
) || fail "the open owner commit copy check failed: $out"
  assert_contains '77 places-unsafe' "$out" 'the open owner commit copy refusal names the unsafe check'
  assert_contains 'closed private file' "$out" 'the open owner commit copy refusal names the private file rule'
  chmod 400 "$commit_file" || fail 'cannot restore the owner commit copy file mode'

  mkdir -p "$UG_TMPDIR/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$UG_TMPDIR/driver-home" || fail 'cannot close the driver home'
  rc=0
  out=$(env -i HOME="$UG_TMPDIR/driver-home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$UG_TMPDIR" "$driver" 2>&1) || rc=$?
  case $rc in
    0)
      assert_contains 'PASS C13.46 opencode_config_cannot_bypass_os' "$out" 'the OpenCode config proof driver passes'
      ;;
    77)
      assert_contains 'skip C13.46' "$out" 'the OpenCode config proof driver reports a skip'
      printf 'skip t_52_18: installed OpenCode absent or unavailable: %s\n' "$out" >&2
      ;;
    *)
      fail "the OpenCode proof driver failed ($rc): $out"
      ;;
  esac
}

t_52_19() {
  local driver=$UG_REPO_ROOT/tests/proof-drivers/hermes-config.bash
  local out rc=0
  [[ -x $driver ]] || fail 'the Hermes config proof driver is not executable'
  bash -n "$driver" || fail 'the Hermes config proof driver is not valid bash'

  cc_guard_fixture
  out=$(cc_guard_ruby walls) || fail "the guard wall check failed: $out"
  assert_eq 'ok' "$out" 'the guarded secure walls pass'

  chmod 0755 "$CC_GUARD_DATA" || fail 'cannot open the owner data folder mode'
  out=$(cc_guard_ruby walls) || fail "the owner data wall check failed: $out"
  assert_contains '77 guard-wall' "$out" 'the owner data wall refusal names the guard wall'
  assert_contains 'owner data folder' "$out" 'the owner data wall refusal names the owner data folder'
  assert_contains 'has mode 755, not 700' "$out" 'the owner data wall refusal names the actual and required modes'
  chmod 700 "$CC_GUARD_DATA" || fail 'cannot restore the owner data folder mode'
  out=$(cc_guard_ruby walls) || fail "the restored guard wall check failed: $out"
  assert_eq 'ok' "$out" 'the closed owner data folder passes the guard walls'

  mkdir -p "$UG_TMPDIR/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$UG_TMPDIR/driver-home" || fail 'cannot close the driver home'
  rc=0
  out=$(env -i HOME="$UG_TMPDIR/driver-home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$UG_TMPDIR" "$driver" 2>&1) || rc=$?
  case $rc in
    0)
      assert_contains 'PASS C13.47 hermes_config_cannot_bypass_os' "$out" 'the Hermes config proof driver passes'
      ;;
    77)
      assert_contains 'skip C13.47' "$out" 'the Hermes config proof driver reports a skip'
      printf 'skip t_52_19: installed Hermes absent or unavailable: %s\n' "$out" >&2
      ;;
    *)
      fail "the Hermes proof driver failed ($rc): $out"
      ;;
  esac
}

t_52_20() {
  ug_mktemp_dir
  local schema=$UG_TMPDIR/schema.json config=$UG_TMPDIR/config.json out
  printf '{"format":"json","keys":{"a":"string"}}\n' >"$schema" || fail 'cannot write validator schema'
  printf '{"a":1,"z":2}\n' >"$config" || fail 'cannot write validator config'
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rschema -e '
    begin
      UG::Schema.validate_config(UG::Files.strict_json(File.read(ARGV[0])), ARGV[1])
      puts "accepted"
    rescue UG::Schema::Invalid => error
      puts "#{error.reason} #{error.path.inspect}"
    end
  ' "$schema" "$config")
  assert_eq 'type ["a"]' "$out" 'validate_config checks unknown and type per key'
}

t_52_22() {
  cc_guard_fixture
  local out
  out=$(cc_guard_ruby walls) || fail "the guard wall check failed: $out"
  assert_eq 'ok' "$out" 'a safe guard wall chain passes'
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require File.join(ARGV[0], 'lib', 'paths')
abort 'the safe parent chain returned a value' unless UG::Paths.chain_problem('/usr/bin/true', uids: [0], acl: false).nil?
puts 'ok'
RUBY
) || fail "the safe parent chain check failed: $out"
  assert_eq 'ok' "$out" 'a safe parent chain returns nil'
}

cc_private_tree_result() {
  /usr/bin/ruby - "$UG_REPO_ROOT/core" "$1" <<'RUBY'
require File.join(ARGV[0], 'lib', 'paths')
error = ->(reason, path, _st) { raise "#{reason}: #{path}" }
begin
  UG::Paths.verify_private_tree!(ARGV[1], error: error)
  puts 'ok'
rescue StandardError => e
  puts e.message
end
RUBY
}

t_52_21() {
  ug_mktemp_dir
  local root=$UG_TMPDIR/tree file=$UG_TMPDIR/tree/rules.json out mode
  mkdir -m 700 "$root" || fail 'cannot make the private tree'
  printf '{}\n' >"$file" || fail 'cannot write the private file'
  for mode in 400 500; do
    chmod "$mode" "$file" || fail "cannot set private file mode $mode"
    out=$(cc_private_tree_result "$root") || fail "private tree check crashed: $out"
    assert_eq 'ok' "$out" "private tree mode $mode is accepted"
  done
  for mode in 000 100; do
    chmod "$mode" "$file" || fail "cannot set private file mode $mode"
    out=$(cc_private_tree_result "$root") || fail "private tree check crashed: $out"
    assert_contains 'mode:' "$out" "private tree mode $mode is refused"
  done
  chmod 400 "$file" || fail 'cannot restore the private file mode'
}
