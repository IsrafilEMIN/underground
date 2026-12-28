# shellcheck shell=bash

t_44_20() {
  cm_fixture
  local out rc=0
  cm_record ok abc1234 ''
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB")
  assert_contains '  stale: no' "$out" 'plain output shows a fresh status'
  /usr/bin/ruby -rjson -rtime - "$CM_PUB" "$CM_CORE" <<'RUBY' || fail 'age and stale use the reading clock and handle unknown times'
require File.join(ARGV[1], 'lib', 'messages')
path = ARGV[0]
data = JSON.parse(File.read(path))
data['last_run'] = '2026-01-01T00:00:00Z'
data['stale_after'] = '2026-01-01T00:00:30Z'
data['state'] = 'ok'
data['messages'] = []
File.write(path, JSON.generate(data))
before = UG::Messages.read_status(path, now: Time.iso8601('2026-01-01T00:00:29Z'))
edge = UG::Messages.read_status(path, now: Time.iso8601('2026-01-01T00:00:30Z'))
past = UG::Messages.read_status(path, now: Time.iso8601('2026-01-01T00:00:31Z'))
abort 'before deadline' unless before['age_seconds'] == 29 && before['stale'] == false
abort 'at deadline' unless edge['age_seconds'] == 30 && edge['stale'] == false
abort 'past deadline' unless past['age_seconds'] == 31 && past['stale'] == true && past['state'] == 'attention' && past['messages'].any? { |m| m['id'] == 'stale' }
data['last_run'] = '2026-01-01T00:00:05Z'
data['stale_after'] = '2026-01-01T00:01:00Z'
File.write(path, JSON.generate(data))
future = UG::Messages.read_status(path, now: Time.iso8601('2026-01-01T00:00:00Z'))
abort 'future observation' unless future['age_seconds'].nil? && future['stale'] == false
data['last_run'] = 'not a time'
data['stale_after'] = 'not a time'
File.write(path, JSON.generate(data))
unknown = UG::Messages.read_status(path, now: Time.iso8601('2026-01-01T00:00:00Z'))
abort 'invalid times' unless unknown['age_seconds'].nil? && unknown['stale'].nil?
data.delete('last_run')
data.delete('stale_after')
File.write(path, JSON.generate(data))
missing = UG::Messages.read_status(path, now: Time.iso8601('2026-01-01T00:00:00Z'))
abort 'missing times' unless missing['age_seconds'].nil? && missing['stale'].nil?
RUBY
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB") || rc=$?
  assert_eq 0 "$rc" 'unknown times do not mark the status stale'
  assert_contains '"age_seconds":null' "$out" 'unknown age is explicit null in JSON'
  assert_contains '"stale":null' "$out" 'unknown stale state is explicit null in JSON'
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB")
  assert_contains '  age: unknown' "$out" 'plain output shows unknown age'
  assert_contains '  stale: unknown' "$out" 'plain output shows unknown stale state'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["last_run"]="2020-01-01T00:00:00Z"; d["stale_after"]="2020-01-01T00:01:00Z"; d["state"]="ok"; d["messages"]=[]; File.write(p, JSON.generate(d))' "$CM_PUB"
  rc=0
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'stale plain status exits 1'
  assert_contains '  stale: yes' "$out" 'plain output marks stale data'
  assert_contains '  ! the last sync is too old' "$out" 'stale plain output keeps its message'
}

t_44_21() {
  cm_fixture
  local out
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==0' "$CM_OUT" || fail 'a fresh status starts its event cursor at 0'
  cm_record err fetch-failed 'the server did not answer' '' 1
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==1' "$CM_OUT" || fail 'a problem begin advances the event cursor'
  cm_record err fetch-failed 'the server did not answer' '' 1
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==1' "$CM_OUT" || fail 'an active problem does not advance the event cursor again'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==2' "$CM_OUT" || fail 'a problem end advances the event cursor'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==2' "$CM_OUT" || fail 'an unchanged ok status keeps the event cursor'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["event_cursor"]==2' "$CM_PUB" || fail 'the published status carries the event cursor'
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  : >"$CM_FAIL"
  cm_record err fetch-failed 'the network failed' '' 1
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==3' "$CM_OUT" || fail 'a queued begin advances the event cursor'
  cm_record err fetch-failed 'the network failed' '' 1
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==3' "$CM_OUT" || fail 'a failed queued begin retry keeps the event cursor'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["pending"].length==1 && d["pending"][0]["event"]=="begin" && d["pending"][0]["cursor"]==3' "$CM_DATA/messages.json" || fail 'the queued begin keeps its event cursor'
  rm -f -- "$CM_FAIL"
  cm_record err fetch-failed 'the network failed' '' 1
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the retried begin is delivered once'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==3' "$CM_OUT" || fail 'the delivered begin leaves the status cursor unchanged'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["pending"]==[]' "$CM_DATA/messages.json" || fail 'the delivered begin clears the queue'
  : >"$CM_FAIL"
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==4' "$CM_OUT" || fail 'a queued end advances the event cursor'
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the failed end stays queued'
  rm -f -- "$CM_FAIL"
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit 1 unless d["event_cursor"]==4' "$CM_OUT" || fail 'the delivered end keeps the status cursor'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["pending"]==[]' "$CM_DATA/messages.json" || fail 'the delivered end clears the queue'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls.length==2 && ls[0]["event"]=="begin" && ls[0]["cursor"]==3 && ls[1]["event"]=="end" && ls[1]["cursor"]==4' "$CM_ALERTS" || fail 'delivered events carry ordered cursors'
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB")
  assert_contains '  event cursor: 4' "$out" 'plain status shows the event cursor'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d.delete("event_cursor"); File.write(p, JSON.generate(d))' "$CM_PUB"
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB")
  assert_contains '"event_cursor":null' "$out" 'an old status without an event cursor reads null'
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB")
  assert_contains '  event cursor: unknown' "$out" 'plain status shows an unknown event cursor'

  cm_fixture
  cm_record ok abc1234 '{"services":{"problems":[{"id":"service:zzz-old","text":"old failure","do":"fix old"}]}}'
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG"
  cm_record ok abc1234 '{"services":{"problems":[{"id":"service:zzz-old","text":"old failure","do":"fix old"},{"id":"service:aaa-new","text":"new failure","do":"fix new"}]}}'
  assert_eq 2 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'enabling alerts delivers previously active and new problems'
  /usr/bin/ruby -rjson -e '
ls = File.read(ARGV[0]).lines.map { |l| JSON.parse(l) }
exit 1 unless ls.map { |x| [x["id"], x["cursor"]] } == [["service:zzz-old", 1], ["service:aaa-new", 2]]
' "$CM_ALERTS" || fail 'previously active problems are queued in cursor order before newer ones'
}

t_44_22() {
  cm_fixture
  local occ
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'record ok succeeds'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
exit 1 unless d["event_cursor"] == 0 && d["events"] == [] && d["event_history"] == []
' "$CM_OUT" || fail 'a fresh status starts with an empty ordered event history'
  cm_record err fetch-failed 'the server did not answer' 'check network' 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
h = d["event_history"]
e = d["events"]
exit 1 unless d["event_cursor"] == 1 && e.length == 1 && h == e
exit 1 unless h[0].values_at("format", "run", "event", "id", "cursor") ==
  [1, d["run"], "begin", "fetch-failed", 1]
exit 1 unless h[0]["time"] == d["last_run"] && h[0]["since"].is_a?(String)
exit 1 unless h[0]["occurrence_id"].is_a?(String)
' "$CM_OUT" || fail 'a message begin is appended to the event history with its cursor'
  occ=$(/usr/bin/ruby -rjson -e 'print JSON.parse(ARGV[0])["messages"][0]["occurrence_id"]' "$CM_OUT")
  cm_record err fetch-failed 'still down' 'check network' 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
exit 1 unless d["event_cursor"] == 1 && d["events"] == [] && d["event_history"].length == 1
' "$CM_OUT" || fail 'an active problem adds no duplicate history event'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
h = d["event_history"]
e = d["events"]
exit 1 unless d["event_cursor"] == 2 && h.length == 2 && e.length == 1 && h[1] == e[0]
exit 1 unless e[0].values_at("run", "event", "id", "cursor") == [d["run"], "end", "fetch-failed", 2]
exit 1 unless h.map { |x| [x["event"], x["cursor"], x["occurrence_id"]] } ==
  [["begin", 1, ARGV[1]], ["end", 2, ARGV[1]]]
' "$CM_OUT" "$occ" || fail 'history keeps ordered begin and end events with the shared occurrence'
  /usr/bin/ruby -rjson -e '
state = JSON.parse(File.read(ARGV[0]))
published = JSON.parse(File.read(ARGV[1]))
exit 1 unless state["event_cursor"] == 2 && state["event_history"] == published["event_history"]
' "$CM_DATA/messages.json" "$CM_PUB" || fail 'state and published status share the ordered event history'
  rm -f -- "$CM_DATA/messages.json"
  cm_record err other 'other failure' 'fix it' 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
h = d["event_history"]
exit 1 unless d["event_cursor"] == 3 && d["events"].length == 1
exit 1 unless d["events"][0].values_at("event", "id", "cursor") == ["begin", "other", 3]
exit 1 unless h.map { |x| [x["event"], x["id"], x["cursor"]] } ==
  [["begin", "fetch-failed", 1], ["end", "fetch-failed", 2], ["begin", "other", 3]]
exit 1 unless h[0]["occurrence_id"] == ARGV[1] && h[1]["occurrence_id"] == ARGV[1] && h[2]["occurrence_id"] != ARGV[1]
' "$CM_OUT" "$occ" || fail 'history survives a missing state file and keeps ascending cursors'
}

t_44_23() {
  cm_fixture
  local out all rc=0
  local log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events)
  cm_record err first 'first failure' 'fix first' 1
  cm_record ok abc1234 ''
  cm_record err second 'second failure' 'fix second' 1
  out=$("${log[@]}") || fail 'default event listing still reads the latest sync'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
status = JSON.parse(File.read(ARGV[0]))
exit 1 unless ls == status["events"] && ls.length == 1
exit 1 unless ls[0].values_at("event", "id", "cursor") == ["begin", "second", 3]
' "$CM_PUB" <<<"$out" || fail 'default --events keeps the latest sync transitions'
  out=$("${log[@]}" --cursor 0) || fail 'replay full retained history from cursor zero'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| [x["event"], x["id"], x["cursor"]] } ==
  [["begin", "first", 1], ["end", "first", 2], ["begin", "second", 3]]
' <<<"$out" || fail 'cursor zero replays ordered history with cursors'
  all=$("${log[@]}" --all) || fail 'replay full history with --all'
  assert_eq "$out" "$all" '--all matches cursor zero full history'
  out=$("${log[@]}" --cursor 1) || fail 'replay history after cursor one'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [2, 3]
' <<<"$out" || fail '--cursor replays strictly after the cursor'
  out=$("${log[@]}" --cursor 3) || fail 'replay from the latest cursor'
  assert_eq '' "$out" 'a cursor at the latest event replays nothing'
  out=$("${log[@]}" --cursor 0 --run 2) || fail 'filter history by run'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [2]
' <<<"$out" || fail '--run filters replayed history by run id'
  out=$("${log[@]}" --cursor 0 --last 2) || fail 'last filter on history'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [2, 3]
' <<<"$out" || fail '--last keeps the newest replayed events'
  out=$("${log[@]}" --run 99) || fail 'default event filter with no match exits zero'
  assert_eq '' "$out" 'a nonmatching run prints nothing and exits zero'
  local opt
  for opt in '--cursor 1' '--all'; do
    rc=0
    # shellcheck disable=SC2086
    out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json $opt 2>/dev/null) || rc=$?
    assert_eq 64 "$rc" "$opt without --events is a usage error"
    assert_eq '' "$out" "$opt without --events prints nothing"
  done
  rc=0
  out=$("${log[@]}" --all --cursor 1 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" 'combining --cursor and --all is a usage error'
  rc=0
  out=$("${log[@]}" --cursor 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" '--cursor without a value is a usage error'
  rc=0
  out=$("${log[@]}" --cursor abc 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" '--cursor with non-numeric text is a usage error'
  rc=0
  out=$("${log[@]}" --cursor=-1 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" '--cursor with a negative number is a usage error'
  /usr/bin/ruby -rjson -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
data.delete("event_history")
File.write(path, JSON.generate(data))
' "$CM_PUB"
  out=$("${log[@]}") || fail 'an older snapshot still serves its latest events'
  assert_contains '"cursor":3' "$out" 'latest events keep their cursor when history is absent'
  rc=0
  out=$("${log[@]}" --cursor 0 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'replay refuses an older snapshot without event history'
  assert_eq '' "$out" 'replay invents no history for an older snapshot'
}

t_44_24() {
  cm_fixture
  local bad=$CM_T/bad.json out rc=0
  local log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events)
  cm_record err first 'first failure' 'fix first' 1
  cm_record ok abc1234 ''
  cm_record err second 'second failure' 'fix second' 1
  c12c_replay_bad() {
    local why=$1 code=$2
    cp "$CM_PUB" "$bad" || fail 'cannot copy the published status'
    /usr/bin/ruby -rjson -e "$code" "$bad" || fail "cannot prepare bad status: $why"
    rc=0
    out=$("${log[@]}" --cursor 0 2>/dev/null) || rc=$?
    assert_eq 78 "$rc" "strict replay refuses $why"
    assert_eq '' "$out" "strict replay prints nothing for $why"
  }
  c12c_replay_bad 'an unknown event format' 'd = JSON.parse(File.read(ARGV[0])); d["event_history"][0]["format"] = 2; File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'an extra event field' 'd = JSON.parse(File.read(ARGV[0])); d["event_history"][0]["text"] = "hidden"; File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'a missing event cursor' 'd = JSON.parse(File.read(ARGV[0])); d["event_history"][0].delete("cursor"); File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'a non-integer event cursor' 'd = JSON.parse(File.read(ARGV[0])); d["event_history"][0]["cursor"] = "1"; File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'an event cursor gap' 'd = JSON.parse(File.read(ARGV[0])); d["event_history"].delete_at(1); File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'a history tail that disagrees with the status cursor' 'd = JSON.parse(File.read(ARGV[0])); d["event_cursor"] = 4; File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'status events that disagree with history' 'd = JSON.parse(File.read(ARGV[0])); d["events"][0]["id"] = "other"; File.write(ARGV[0], JSON.generate(d))'
  c12c_replay_bad 'a malformed occurrence id' 'd = JSON.parse(File.read(ARGV[0])); d["event_history"][0]["occurrence_id"] = "bad"; File.write(ARGV[0], JSON.generate(d))'
  rc=0
  out=$("${log[@]}" --cursor 4 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'replay refuses a cursor ahead of the published state'
  assert_eq '' "$out" 'a future cursor prints nothing'

  cm_fixture
  log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events)
  cm_record err fetch-failed 'the server did not answer' 'check network' 1
  cm_record ok abc1234 ''
  printf 'log_days: 1\n' >>"$CM_CONFIG"
  /usr/bin/ruby -rjson -rtime -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
history = data["event_history"]
exit 1 unless history.length == 2
history[0]["time"] = (Time.now.utc - 2 * 86_400).strftime("%Y-%m-%dT%H:%M:%SZ")
File.write(path, JSON.generate(data))
' "$CM_DATA/messages.json" || fail 'cannot age the first history event'
  cm_record err other 'other failure' 'fix it' 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
exit 1 unless d["event_cursor"] == 3
exit 1 unless d["event_history"].map { |x| x["cursor"] } == [2, 3]
' "$CM_OUT" || fail 'history drops events older than log_days'
  rc=0
  out=$("${log[@]}" --all 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'full history refuses when older events expired'
  assert_eq '' "$out" 'an incomplete full history prints nothing'
  rc=0
  out=$("${log[@]}" --cursor 0 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'cursor zero refuses when the retained history starts later'
  out=$("${log[@]}" --cursor 1) || fail 'replay from the cursor just before retained history'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [2, 3]
' <<<"$out" || fail 'a cursor before the first retained event still replays the retained tail'

  cm_fixture
  /usr/bin/ruby - "$CM_CONFIG" "$CM_DATA" "$CM_PUB" <<'RUBY' || fail 'history is bounded by size'
require 'json'
require File.join(ENV.fetch('CM_CORE'), 'lib', 'messages')
cfg = UG.config(ARGV[0])
runner = UG::Messages.new(cfg, ARGV[1], ARGV[2])
problems = (1..800).map { |i| { 'id' => "service:item-#{i}", 'text' => 'service failed', 'do' => 'fix it' } }
status = runner.record(commit: 'abc1234', result: { 'services' => { 'problems' => problems } })
history = status['event_history']
abort 'missing history' unless history.is_a?(Array) && !history.empty?
abort 'not bounded' unless JSON.generate(history).bytesize <= UG::Messages::MAX_HISTORY_BYTES
abort 'not ordered' unless history.each_cons(2).all? { |a, b| b['cursor'] == a['cursor'] + 1 }
abort 'cursor mismatch' unless history.last['cursor'] == status['event_cursor']
abort 'nothing trimmed' unless history.length < 800
RUBY
}
