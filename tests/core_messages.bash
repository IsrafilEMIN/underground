#!/bin/bash

cm_fixture() {
  ug_mktemp_dir
  CM_T=$UG_TMPDIR
  CM_FOLDER=$CM_T/opt/underground
  CM_DATA=$CM_FOLDER/owner
  CM_SECRETS=$CM_FOLDER/secrets
  CM_PUB=$CM_T/status/underground.json
  CM_CONFIG=$CM_T/host.yml
  CM_KEY=$CM_T/id_test.pub
  CM_USER=$(id -un)
  CM_CORE=$UG_REPO_ROOT/core
  CM_ALERT=$CM_T/bin/alert
  CM_ALERTS=$CM_T/alerts.jsonl
  CM_FAIL=$CM_T/alert.fail
  mkdir -p "$CM_FOLDER" "$CM_DATA" "$CM_SECRETS" "$CM_T/status" "$CM_T/bin" || fail 'cannot make the fixture folders'
  chmod 700 "$CM_SECRETS" "$CM_DATA"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' >"$CM_KEY" || fail 'cannot write the test key'
  printf '#!/bin/sh\n[ ! -e "$2" ] || exit 1\ncat >> "$1"\n' >"$CM_ALERT" || fail 'cannot write the alert command'
  chmod +x "$CM_ALERT"
  export CM_CORE CM_DATA CM_PUB CM_CONFIG
  cm_write_config
}

cm_write_config() {
  local owner=${1:-$CM_USER} name
  name=$(ca_test_name "$owner")
  cat >"$CM_CONFIG" <<EOF
account:
  name: $name
  owner: $owner
  folder: $CM_FOLDER
  login_keys:
    - $CM_KEY
source: https://github.com/example/example.git
branch: next
EOF
}

cm_record() {
  CM_OUT= CM_rc=0
  CM_OUT=$(/usr/bin/ruby - "$@" <<'RUBY'
require 'json'
require File.join(ENV.fetch('CM_CORE'), 'lib', 'messages')
cfg = UG.config(ENV.fetch('CM_CONFIG'))
runner = UG::Messages.new(cfg, ENV.fetch('CM_DATA'), ENV.fetch('CM_PUB'))
if ARGV[0] == 'ok'
  result = ARGV[2] && !ARGV[2].empty? ? JSON.parse(ARGV[2]) : nil
  commit = ARGV[1] && !ARGV[1].empty? ? ARGV[1] : nil
  status = runner.record(commit: commit, result: result)
else
  action = ARGV[3] && !ARGV[3].empty? ? ARGV[3] : nil
  error = UG::Error.new(ARGV[4].to_i, ARGV[1], ARGV[2], action)
  status = runner.record(error: error)
end
puts JSON.generate(status)
RUBY
  ) || CM_rc=$?
}

cm_check() {
  local owner=$1 name=$2 path=$3 rc=0
  CM_OUT=$(/usr/bin/ruby -rjson -e '
require File.join(ENV.fetch("CM_CORE"), "lib", "messages")
cfg = {"account" => {"owner" => ARGV[0]}, "secrets" => {ARGV[1] => ARGV[2]}}
puts JSON.generate(UG::Messages.check_secrets(cfg))
' "$owner" "$name" "$path") || rc=$?
  return "$rc"
}

t_44_1() {
  cm_fixture
  local out rc=0
  cm_record ok abc1234 '{"placed":["a"],"held":[],"moved":[]}'
  assert_eq 0 "$CM_rc" "record ok succeeds ($CM_OUT)"
  out=$CM_OUT
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["format"]==1 && d["program"]=="underground" && d["state"]=="ok" && d["messages"]==[] && d["facts"].any?{|f| f["name"]=="delivered commit" && f["text"]=="abc1234"} && d["last_run"].is_a?(String) && d["stale_after"].is_a?(String)' "$out" || fail 'record returns a format-1 ok status'
  [[ -f $CM_PUB ]] || fail 'record publishes the status file'
  assert_eq 644 "$(stat -f '%Lp' "$CM_PUB")" 'the published status is mode 0644'
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB") || rc=$?
  assert_eq 0 "$rc" 'ug-status exits 0 for ok'
  assert_contains '"state":"ok"' "$out" 'ug-status prints ok JSON'
  cm_record err fetch-failed 'the server did not answer' 'check network and address, then retry' 1
  assert_eq 0 "$CM_rc" "record error succeeds ($CM_OUT)"
  out=$CM_OUT
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["state"]=="attention" && d["messages"].length==1 && d["messages"][0]["id"]=="fetch-failed" && d["messages"][0]["text"]=="the server did not answer" && d["messages"][0]["do"]=="check network and address, then retry" && d["facts"].any?{|f| f["name"]=="delivered commit" && f["text"]=="abc1234"}' "$out" || fail 'error status keeps the delivered commit and carries the error'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'ug-status exits 1 for attention'
  assert_contains 'the server did not answer' "$out" 'human status shows the message'
  cm_record ok def5678 ''
  assert_contains '"state":"ok"' "$CM_OUT" 'a later good run clears the message'
  assert_contains '"text":"def5678"' "$CM_OUT" 'a later good run updates the delivered commit'
}

t_44_2() {
  cm_fixture
  cm_record ok abc1234 '{"placed":[],"held":["tool:missing"],"moved":[]}'
  assert_eq 0 "$CM_rc" 'record with held items succeeds'
  assert_contains '"state":"attention"' "$CM_OUT" 'held items need attention'
  assert_contains '"id":"held"' "$CM_OUT" 'held items make a held message'
  assert_contains 'held back 1 item(s)' "$CM_OUT" 'the held message gives a count'
  assert_contains '"name":"held back","text":"1 item(s)"' "$CM_OUT" 'the held fact gives a count'
  [[ $CM_OUT != *'tool:missing'* ]] || fail 'the status does not name held paths'
  cm_record ok abc1234 '{"placed":[],"held":[],"moved":["notes.txt"]}'
  assert_contains '"id":"moved"' "$CM_OUT" 'moved items make a moved message'
  assert_contains 'moved 1 existing item(s) aside' "$CM_OUT" 'the moved message gives a count'
  [[ $CM_OUT != *'notes.txt'* ]] || fail 'the status does not name moved paths'
  [[ $CM_OUT != *'"id":"held"'* ]] || fail 'the held message ends when nothing is held'
  cm_record ok abc1234 ''
  assert_contains '"state":"ok"' "$CM_OUT" 'an empty result clears held and moved'
}

t_44_3() {
  cm_fixture
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["stale_after"]="2020-01-01T00:00:00Z"; File.write(p, JSON.generate(d))' "$CM_PUB"
  local out rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'stale published status exits 1'
  assert_contains '"id":"stale"' "$out" 'stale adds a stale message'
  assert_contains '"state":"attention"' "$out" 'stale changes the reported state'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["messages"]==[]' "$CM_PUB" || fail 'ug-status does not rewrite the published file'
  printf '{bad\n' >"$CM_T/status/bad.json"
  rc=0
  out=$("$CM_CORE/bin/ug-status" --published "$CM_T/status/bad.json" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'bad status JSON exits 78'
  ln -s "$CM_PUB" "$CM_T/status/link.json"
  rc=0
  out=$("$CM_CORE/bin/ug-status" --published "$CM_T/status/link.json" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'a symlink for the status file exits 78'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["stale_after"]="2999-01-01T00:00:00Z"; d["state"]="ok"; d["messages"]=[]; File.write(p, JSON.generate(d))' "$CM_PUB"
  rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB") || rc=$?
  assert_eq 0 "$rc" 'a fresh status exits 0'
}

t_44_4() {
  cm_fixture
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  cm_record err fetch-failed 'the build broke' '' 1
  cm_record err fetch-failed 'the build broke' '' 1
  cm_record err fetch-failed 'the build broke again' '' 1
  assert_contains 'the build broke again' "$CM_OUT" 'the status shows the latest text'
  cm_record ok abc1234 ''
  cm_record ok abc1234 ''
  assert_eq 2 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'alerts fire once on begin and once on end'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; a=ls[0]; b=ls[1]; exit 1 unless ls.length==2 && a["format"]==1 && a["program"]=="underground" && a["event"]=="begin" && a["id"]=="fetch-failed" && a["do"].is_a?(String) && b["event"]=="end" && b["id"]=="fetch-failed" && b["text"]=="the build broke again" && a["since"]==b["since"]' "$CM_ALERTS" || fail 'the alert payloads carry the format-1 fields'
}

t_44_5() {
  cm_fixture
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  : >"$CM_FAIL"
  cm_record err fetch-failed 'the server did not answer' '' 1
  assert_eq 0 "$CM_rc" 'record returns when the alert command fails'
  assert_contains '"state":"attention"' "$CM_OUT" 'the status is still written when the alert fails'
  [[ ! -e $CM_ALERTS ]] || fail 'a failed alert command writes nothing'
  assert_contains 'alert command failed' "$(cat "$CM_DATA/log.jsonl")" 'a failed alert is logged as a warning'
  cm_record err fetch-failed 'the server did not answer' '' 1
  [[ ! -e $CM_ALERTS ]] || fail 'the alert stays queued after a second failure'
  rm -f -- "$CM_FAIL"
  cm_record err fetch-failed 'the server did not answer' '' 1
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the queued begin is delivered once when the alert works'
  : >"$CM_FAIL"
  cm_record ok abc1234 ''
  assert_contains '"state":"ok"' "$CM_OUT" 'the status clears when the run recovers even if the end alert fails'
  cm_record ok def5678 ''
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the failed end alert is not duplicated while the command fails'
  rm -f -- "$CM_FAIL"
  cm_record ok def5678 ''
  assert_eq 2 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the queued end is retried once'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls[0]["event"]=="begin" && ls[1]["event"]=="end" && ls[0]["id"]=="fetch-failed" && ls[1]["id"]=="fetch-failed"' "$CM_ALERTS" || fail 'the retried events keep their order and fields'
}

t_44_6() {
  cm_fixture
  local good=$CM_SECRETS/token
  printf 'INVENTED-SECRET-VALUE-44\n' >"$good"
  chmod 600 "$good"
  cm_check "$CM_USER" token "$good" || fail 'check_secrets fails on a good secret'
  assert_eq '[]' "$CM_OUT" 'a closed secret file owned by its owner passes'
  cm_check "$CM_USER" token "$CM_T/missing" || fail 'check_secrets fails on a missing secret'
  assert_contains '"id":"secret:token"' "$CM_OUT" 'a missing secret is named'
  assert_contains 'is missing' "$CM_OUT" 'the missing problem is stated'
  assert_contains 'ug-secret check' "$CM_OUT" 'the repair command is given'
  [[ $CM_OUT != *INVENTED-SECRET-VALUE-44* && $CM_OUT != *"$CM_SECRETS"* ]] || fail 'the check output carries neither value nor path'
  : >"$CM_T/empty"
  chmod 600 "$CM_T/empty"
  cm_check "$CM_USER" token "$CM_T/empty"
  assert_contains 'is empty' "$CM_OUT" 'an empty secret is reported'
  ln -s "$good" "$CM_T/link"
  cm_check "$CM_USER" token "$CM_T/link"
  assert_contains 'is not a plain file' "$CM_OUT" 'a link secret is reported without following it'
  cm_check root token "$good"
  assert_contains 'belongs to another user' "$CM_OUT" 'a file owned by another user is reported'
  chmod 640 "$good"
  cm_check "$CM_USER" token "$good"
  assert_contains 'readable by group or others' "$CM_OUT" 'a group readable secret is reported'
  chmod 600 "$good"
  chmod 755 "$CM_SECRETS"
  cm_check "$CM_USER" token "$good"
  assert_contains 'folder readable by group or others' "$CM_OUT" 'an open secret folder is reported'
  chmod 700 "$CM_SECRETS"
  chmod +a "nobody allow read" "$good"
  cm_check "$CM_USER" token "$good"
  assert_contains 'has an access list' "$CM_OUT" 'an access list on the secret is reported'
  chmod -N "$good"
  chmod 000 "$good"
  cm_check "$CM_USER" token "$good"
  assert_eq '[]' "$CM_OUT" 'a closed secret passes without opening the file'
  chmod 600 "$good"
}

t_44_7() {
  cm_fixture
  local secret=$CM_SECRETS/token
  printf 'secrets:\n  token: %s\n' "$secret" >>"$CM_CONFIG"
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  cm_record ok abc1234 ''
  assert_contains '"id":"secret:token"' "$CM_OUT" 'a secret problem is in the status'
  assert_contains 'is missing' "$CM_OUT" 'the secret problem names the missing secret'
  [[ $CM_OUT != *"$secret"* ]] || fail 'the published status does not name the private secret path'
  [[ ! -e $CM_ALERTS ]] || fail 'alerts are held while the secret check fails'
  [[ $(cat "$CM_DATA/log.jsonl") != *"$secret"* ]] || fail 'the log carries no private path'
  printf 'INVENTED-TOKEN-44-ABC\n' >"$secret"
  chmod 600 "$secret"
  cm_record ok abc1234 ''
  assert_contains '"state":"ok"' "$CM_OUT" 'fixing the secret clears the status'
  assert_eq 2 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the held secret events are delivered once the secret passes'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls[0]["event"]=="begin" && ls[1]["event"]=="end" && ls[0]["id"]=="secret:token" && ls[1]["id"]=="secret:token"' "$CM_ALERTS" || fail 'the held secret alert begins and ends once'
  local all
  all=$(cat "$CM_PUB" "$CM_DATA/log.jsonl" "$CM_ALERTS" "$CM_DATA/messages.json")
  [[ $all != *INVENTED-TOKEN-44-ABC* ]] || fail 'the secret value appears in no public status, log, alert or state'
  [[ $all != *"$secret"* ]] || fail 'the secret path appears in no public status, log, alert or state'
}

t_44_8() {
  cm_fixture
  cm_record ok abc1234 '{"placed":["a","b"],"held":[],"moved":["old"]}'
  cm_record err fetch-failed 'the server did not answer token=supersecretvalue123' '' 1
  local log=$CM_DATA/log.jsonl out rc=0
  [[ -f $log ]] || fail 'record writes the log file'
  assert_eq 600 "$(stat -f '%Lp' "$log")" 'the log file is owner only'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls.length==2 && ls[0]["format"]==1 && ls[0]["level"]=="info" && ls[0]["run"]=="1" && ls[0]["block"]=="sync" && ls[0]["text"].include?("sync finished") && ls[1]["level"]=="error" && ls[1]["run"]=="2" && ls[1]["text"].include?("the server did not answer")' "$log" || fail 'the log lines carry format-1 fields'
  [[ $(cat "$log") != *supersecretvalue123* ]] || fail 'a token value is redacted from the log'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --json) || rc=$?
  assert_eq 0 "$rc" 'ug-log exits 0'
  assert_eq 2 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 'ug-log prints every line'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --json --last 1)
  assert_contains 'the server did not answer' "$out" '--last keeps the newest line'
  [[ $out != *'sync finished'* ]] || fail '--last 1 drops the older line'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --json --run 1)
  assert_contains 'sync finished' "$out" '--run selects the matching run'
  assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" '--run prints only the selected run'
  [[ $out != *'the server did not answer'* ]] || fail '--run drops lines from another run'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --json --run 2)
  assert_contains 'the server did not answer' "$out" '--run selects the other run'
  assert_eq 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" '--run prints one line for the other run'
  [[ $out != *'sync finished'* ]] || fail '--run drops lines from the first run'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --json sync)
  assert_eq 2 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" 'the block name selects its lines'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --json other)
  assert_eq '' "$out" 'another block name selects nothing'
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --last 1)
  assert_contains 'error sync [run 2] the server did not answer' "$out" 'plain output shows time, level, block, run and text'
  rc=0
  "$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --last 0 >/dev/null 2>&1 || rc=$?
  assert_eq 64 "$rc" '--last 0 is a usage error'
}

t_44_9() {
  cm_fixture
  local log=$CM_DATA/log.jsonl
  printf '%s\n' '{"format":1,"time":"2025-01-01T00:00:00Z","level":"error","run":"1","block":"sync","text":"too old"}' >"$log"
  chmod 600 "$log"
  cm_record ok abc1234 ''
  [[ $(cat "$log") != *'too old'* ]] || fail 'a line older than log_days is removed'
  assert_contains 'sync finished' "$(cat "$log")" 'a fresh line stays in the log'
  printf 'log_days: 1\n' >>"$CM_CONFIG"
  /usr/bin/ruby -rtime -rjson -e 'puts JSON.generate({"format"=>1,"time"=>(Time.now.utc-2*86400).strftime("%Y-%m-%dT%H:%M:%SZ"),"level"=>"error","run"=>"1","block"=>"sync","text"=>"two days old"})' >"$log"
  chmod 600 "$log"
  cm_record ok def5678 ''
  [[ $(cat "$log") != *'two days old'* ]] || fail 'log_days from the settings controls retention'
  assert_contains 'def5678' "$(cat "$log")" 'the new line is kept after pruning'
}

t_44_10() {
  cm_fixture
  local log=$CM_DATA/log.jsonl out=$CM_T/follow.out pid i
  printf '%s\n' '{"format":1,"time":"2020-01-01T00:00:00Z","level":"error","run":"0","block":"sync","text":"old follow line"}' >"$log"
  chmod 600 "$log"
  : >"$out"
  "$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --follow --json >"$out" 2>"$CM_T/follow.err" &
  pid=$!
  i=0
  while (( i < 50 )) && [[ ! -s $out ]]; do sleep 0.1; i=$((i + 1)); done
  cm_record ok abc1234 ''
  i=0
  while (( i < 50 )) && ! grep -q 'sync finished' "$out" 2>/dev/null; do sleep 0.1; i=$((i + 1)); done
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  assert_contains '"run":"1"' "$(cat "$out")" 'follow sees a new line after the log is replaced'
  assert_contains 'sync finished' "$(cat "$out")" 'follow prints the new line'
}

t_44_11() {
  cm_fixture
  local secret=$CM_SECRETS/token out rc=0 exits
  printf 'secrets:\n  token: %s\n' "$secret" >>"$CM_CONFIG"
  out=$("$CM_CORE/bin/ug-secret" check --config "$CM_CONFIG" --json 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-secret check exits 1 for a missing secret'
  assert_contains '"id":"secret:token"' "$out" 'ug-secret prints the secret message'
  assert_contains 'is missing' "$out" 'ug-secret prints the problem'
  [[ $out != *"$secret"* ]] || fail 'ug-secret prints no secret path'
  rc=0
  out=$("$CM_CORE/bin/ug-secret" check --config "$CM_CONFIG" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-secret check human form exits 1'
  assert_contains 'the secret token is missing' "$out" 'human output names the secret and the problem'
  assert_contains 'ug-secret check' "$out" 'human output names the repair command'
  printf 'INVENTED-VALUE-44\n' >"$secret"
  chmod 600 "$secret"
  rc=0
  out=$("$CM_CORE/bin/ug-secret" check --config "$CM_CONFIG" --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'ug-secret check exits 0 when all secrets are good'
  assert_contains '"state":"ok"' "$out" 'ug-secret reports ok'
  rc=0
  out=$("$CM_CORE/bin/ug-secret" check --config "$CM_T/nope.yml" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'ug-secret exits 78 for a bad config'
  rc=0
  out=$("$CM_CORE/bin/ug-secret" check 2>&1) || rc=$?
  assert_eq 78 "$rc" 'ug-secret exits 78 without --config'
  rc=0
  out=$("$CM_CORE/bin/ug-secret" nope 2>&1) || rc=$?
  assert_eq 64 "$rc" 'ug-secret exits 64 for an unknown subcommand'
  assert_contains 'wrong command syntax' "$out" 'the usage message uses the shared wording'
  exits=$("$CM_CORE/bin/ug-secret" help exits)
  assert_contains 'settings|78|' "$exits" 'help exits prints the shared exit codes'
}

t_44_12() {
  cm_fixture
  local rc=0 out exits
  cm_write_config root
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" 2>&1) || rc=$?
  assert_eq 2 "$rc" 'ug-log refuses a user other than the owner'
  assert_contains 'owner root only' "$out" 'the refusal names the owner'
  rc=0
  out=$("$CM_CORE/bin/ug-secret" check --config "$CM_CONFIG" 2>&1) || rc=$?
  assert_eq 2 "$rc" 'ug-secret refuses a user other than the owner'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --config "$CM_T/nope.yml" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'ug-log exits 78 for a bad config'
  cm_write_config
  rc=0
  out=$("$CM_CORE/bin/ug-log" --config "$CM_CONFIG" --bad 2>&1) || rc=$?
  assert_eq 64 "$rc" 'ug-log exits 64 for an unknown option'
  rc=0
  out=$("$CM_CORE/bin/ug-log" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'ug-log exits 78 without --config'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --bad 2>&1) || rc=$?
  assert_eq 64 "$rc" 'ug-status exits 64 for an unknown option'
  exits=$("$CM_CORE/bin/ug-log" help exits)
  assert_contains 'refused|2|' "$exits" 'ug-log help exits prints the shared exit codes'
  exits=$("$CM_CORE/bin/ug-status" help exits)
  assert_contains 'settings|78|' "$exits" 'ug-status help exits prints the shared exit codes'
}

t_44_13() {
  cm_fixture
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  printf '{not json\n' >"$CM_DATA/messages.json"
  cm_record err fetch-failed 'the server did not answer' '' 1
  assert_eq 0 "$CM_rc" 'record survives a corrupt state file'
  assert_contains '"state":"attention"' "$CM_OUT" 'the status is written from a corrupt state'
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the alert begins again from a corrupt state'
  assert_contains 'message state could not be read' "$(cat "$CM_DATA/log.jsonl")" 'a corrupt state is logged safely'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["run"]==1 && d["active"].is_a?(Hash) && d["pending"]==[]' "$CM_DATA/messages.json" || fail 'record writes a clean state after a corrupt one'
  printf '%s\n' '{"format":1,"run":5,"active":{},"pending":[{"event":"begin","id":"x"},{"event":"bogus","id":"y","text":"t","do":"d","since":"s"}]}' >"$CM_DATA/messages.json"
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'record survives stale pending entries'
  assert_contains '"state":"ok"' "$CM_OUT" 'the run is ok when only stale pending entries exist'
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'malformed pending entries are dropped'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["run"]==6 && d["pending"]==[]' "$CM_DATA/messages.json" || fail 'the run counter continues from a valid state'
}

t_44_14() {
  cm_fixture
  cm_record ok abc1234 '{"placed":[],"held":[],"moved":[],"unpushed":true}'
  assert_eq 0 "$CM_rc" 'record with unpushed commits succeeds'
  assert_contains '"state":"attention"' "$CM_OUT" 'unpushed commits need attention'
  assert_contains '"id":"unpushed"' "$CM_OUT" 'unpushed commits make an unpushed message'
  assert_contains 'local commits have not been pushed' "$CM_OUT" 'the unpushed message has the expected text'
  cm_record ok abc1234 '{"placed":[],"held":[],"moved":[],"unpushed":false}'
  assert_contains '"state":"ok"' "$CM_OUT" 'pushing the commits clears the message'
}

t_44_15() {
  cm_fixture
  local secret=$CM_SECRETS/token
  printf 'INVENTED-UNSAFE-44\n' >"$secret"
  chmod 644 "$secret"
  printf 'secrets:\n  token: %s\n' "$secret" >>"$CM_CONFIG"
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  cm_record err fetch-failed 'the server did not answer' '' 1
  assert_contains '"state":"attention"' "$CM_OUT" 'the bad secret and the error are both reported'
  assert_contains '"id":"secret:token"' "$CM_OUT" 'the unsafe secret is in the status'
  [[ ! -e $CM_ALERTS ]] || fail 'alerts do not run with an unsafe secret file'
  assert_contains 'alerts wait until the secret check passes' "$(cat "$CM_DATA/log.jsonl")" 'holding alerts is logged'
  cm_record err fetch-failed 'the server did not answer' '' 1
  [[ ! -e $CM_ALERTS ]] || fail 'alerts stay held while the secret is still unsafe'
  chmod 600 "$secret"
  cm_record err fetch-failed 'the server did not answer' '' 1
  assert_eq 3 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the held events are delivered in order when the secret passes'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls.map{|x| x["event"]+":"+x["id"]}==["begin:fetch-failed","begin:secret:token","end:secret:token"]' "$CM_ALERTS" || fail 'the held events keep their order'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls.length==4 && ls[3]["event"]=="end" && ls[3]["id"]=="fetch-failed"' "$CM_ALERTS" || fail 'the error alert ends after recovery'
  local all
  all=$(cat "$CM_PUB" "$CM_DATA/log.jsonl" "$CM_ALERTS" "$CM_DATA/messages.json")
  [[ $all != *INVENTED-UNSAFE-44* && $all != *"$secret"* ]] || fail 'the unsafe secret value and path stay out of the outputs'
}

t_51_4() {
  cm_fixture
  local out rc=0
  local log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json)
  cm_record err fetch-failed 'the source did not answer' 'check the network' 69
  assert_eq 0 "$CM_rc" 'publish a failed sync'
  out=$("${log[@]}" sync --run 1) || fail 'read the public sync summary'
  /usr/bin/ruby -rjson -e '
    row = JSON.parse(ARGV.fetch(0))
    exit 1 unless row.values_at("run", "level", "text") == ["1", "error", "sync failed"]
  ' "$out" || fail 'public log reports the failure without copying diagnostic text'
  out=$("${log[@]}" --events --run 2) || fail 'filter by a different run'
  assert_eq '' "$out" 'events from another run must not match'
  out=$("${log[@]}" --config "$CM_CONFIG" 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" 'do not mix public and private log sources'
  assert_eq '' "$out" 'no private output on a conflicting request'

  printf '%s\n' '{"format":1,"program":"underground","state":"ok","facts":[],"messages":[]}' >"$CM_PUB"
  rc=0
  out=$("${log[@]}" --events 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'missing event data is not an empty event list'
  assert_eq '' "$out" 'do not invent events for an older snapshot'
  /usr/bin/ruby -rjson -e '
    status = JSON.parse(ARGV.fetch(0))
    status["events"].first["format"] = 2
    puts JSON.generate(status)
  ' "$CM_OUT" >"$CM_PUB" || fail 'prepare an unknown event format'
  rc=0
  out=$("${log[@]}" --events 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'refuse an unknown event format'
  assert_eq '' "$out" 'do not print records from an unsupported format'
}
