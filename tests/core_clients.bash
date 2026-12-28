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
  [[ ! -e $CC_RECEIPT ]] || fail 'reading status must not run the service'
  cc_service ug-run ask --status
  assert_eq 0 "$CC_RC" "permitted agent request ($CC_OUT)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    exit 1 unless d.values_at("runner_exit", "child_exit", "stdout", "stderr") == [0, 0, "args:job-a --status\n", ""]
  ' "$CC_OUT" || fail 'report both runner and child results'
  assert_eq 1 "$(wc -l <"$CC_RECEIPT" | tr -d ' ')" 'the receiver saw exactly one request'
  assert_eq 'job-a --status' "$(<"$CC_RECEIPT")" 'the receiver saw the allowed argument'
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
  cc_service ug-run ask --delete-all
  assert_eq 2 "$CC_RC" 'refuse an argument outside the service rules'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV.fetch(0))
    exit 1 unless d["runner_exit"] == 2 && d.fetch("child_exit").nil? && d["stdout"] == "" && !d.fetch("stderr").empty?
  ' "$CC_OUT" || fail 'distinguish a refusal from a child exit'
  assert_eq "$before" "$(tree_digest "$SV_ROOT")" 'refusals leave the protected state unchanged'
  [[ ! -e $CC_RECEIPT ]] || fail 'a refused request reached the service'
}
