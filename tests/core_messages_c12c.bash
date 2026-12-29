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
    out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>/dev/null) || rc=$?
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

c12c_expect_resync() {
  local out=$1 file=$2 rc=$3 reason=$4
  shift 4
  assert_eq 78 "$rc" "resync exits 78 for $reason"
  assert_eq '' "$out" "resync prints nothing on stdout for $reason"
  /usr/bin/ruby -rjson - "$file" "$reason" "$@" <<'RUBY' || fail "stderr is not the fixed resync JSON for $reason"
path, reason, *forbidden = ARGV
raw = File.read(path)
abort 'stderr is not one line' unless raw.end_with?("\n") && raw.lines.size == 1
doc = JSON.parse(raw)
abort 'stderr is not a JSON object' unless doc.is_a?(Hash)
keys = %w[do exit format id program reason resync text]
abort "keys #{doc.keys.inspect}" unless doc.keys.sort == keys
messages = {
  'stream_mismatch' => 'the event stream changed',
  'cursor_future' => 'the event cursor is ahead of the published snapshot',
  'cursor_expired' => 'the requested event cursor is outside the retained event history',
  'out_of_retention' => 'the retained event history no longer covers the requested cursor'
}
abort "unknown reason #{reason}" unless messages.key?(reason)
abort 'values' unless doc['format'] == 1 && doc['program'] == 'underground' &&
                      doc['id'] == 'resync' && doc['resync'] == true &&
                      doc['reason'] == reason && doc['exit'] == 78
abort 'text' unless doc['text'].is_a?(String) && doc['text'] == messages[reason] && !doc['text'].empty?
abort 'do' unless doc['do'] == 'reload the status snapshot and resume from its event_cursor'
forbidden.each do |value|
  next if value.empty?
  abort "leaked #{value}" if raw.include?(value)
end
RUBY
}

t_44_25() {
  cm_fixture
  local out rc=0 sid
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'a fresh record succeeds'
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
published = JSON.parse(File.read(ARGV[2]))
uuid = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
exit 1 unless status["stream_id"].is_a?(String) && uuid.match?(status["stream_id"])
exit 1 unless state["stream_id"] == status["stream_id"] && published["stream_id"] == status["stream_id"]
' "$CM_OUT" "$CM_DATA/messages.json" "$CM_PUB" || fail 'a fresh record publishes one UUID stream identity in status and state'
  sid=$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["stream_id"]' "$CM_PUB")
  cm_record err fetch-failed 'the server did not answer' 'check network' 1
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
published = JSON.parse(File.read(ARGV[2]))
exit 1 unless status["stream_id"] == ARGV[3] && state["stream_id"] == ARGV[3] && published["stream_id"] == ARGV[3]
exit 1 unless status["event_cursor"] == 1 && status["event_history"].map { |x| x["cursor"] } == [1]
' "$CM_OUT" "$CM_DATA/messages.json" "$CM_PUB" "$sid" || fail 'repeated records keep the stream identity and append history'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
exit 1 unless status["stream_id"] == ARGV[2] && state["stream_id"] == ARGV[2]
exit 1 unless status["event_cursor"] == 2 && status["event_history"].map { |x| x["cursor"] } == [1, 2]
' "$CM_OUT" "$CM_DATA/messages.json" "$sid" || fail 'another record keeps the same stream identity'
  rm -f -- "$CM_DATA/messages.json"
  cm_record err second 'second failure' 'fix second' 1
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
published = JSON.parse(File.read(ARGV[2]))
exit 1 unless status["stream_id"] == ARGV[3] && state["stream_id"] == ARGV[3] && published["stream_id"] == ARGV[3]
exit 1 unless status["event_cursor"] == 3
history = status["event_history"]
exit 1 unless history.map { |x| x["cursor"] } == [1, 2, 3]
exit 1 unless history.each_cons(2).all? { |a, b| b["cursor"] == a["cursor"] + 1 }
exit 1 unless history.map { |x| [x["event"], x["id"]] } == [["begin", "fetch-failed"], ["end", "fetch-failed"], ["begin", "second"]]
exit 1 unless state["event_cursor"] == 3 && state["event_history"] == history
' "$CM_OUT" "$CM_DATA/messages.json" "$CM_PUB" "$sid" || fail 'a missing state keeps the stream identity and event history cursors'
  /usr/bin/ruby -rjson -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
data.delete("stream_id")
File.write(path, JSON.generate(data))
' "$CM_DATA/messages.json" || fail 'cannot remove the state stream id'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
exit 1 unless status["stream_id"] == ARGV[2] && state["stream_id"] == ARGV[2]
exit 1 unless status["run"] == "2" && status["event_cursor"] == 4
exit 1 unless status["event_history"].map { |x| x["cursor"] } == [1, 2, 3, 4]
exit 1 unless status["event_history"].last.values_at("event", "id", "cursor") == ["end", "second", 4]
' "$CM_OUT" "$CM_DATA/messages.json" "$sid" || fail 'a valid state without a stream id keeps its fields and adopts the published stream'
  /usr/bin/ruby -rjson -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
data["stream_id"] = "not-a-uuid"
File.write(path, JSON.generate(data))
' "$CM_DATA/messages.json" || fail 'cannot give the state an invalid stream id'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
exit 1 unless status["stream_id"] == ARGV[2] && state["stream_id"] == ARGV[2]
exit 1 unless status["run"] == "3" && status["event_cursor"] == 4
exit 1 unless status["event_history"].map { |x| x["cursor"] } == [1, 2, 3, 4]
' "$CM_OUT" "$CM_DATA/messages.json" "$sid" || fail 'a valid state with an invalid stream id keeps its fields and adopts the published stream'
  printf '{bad\n' >"$CM_DATA/messages.json"
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
published = JSON.parse(File.read(ARGV[2]))
exit 1 unless status["stream_id"] == ARGV[3] && state["stream_id"] == ARGV[3] && published["stream_id"] == ARGV[3]
exit 1 unless status["event_cursor"] == 4
exit 1 unless status["event_history"].map { |x| x["cursor"] } == [1, 2, 3, 4]
' "$CM_OUT" "$CM_DATA/messages.json" "$CM_PUB" "$sid" || fail 'a corrupt state keeps the stream identity while resetting state'
  /usr/bin/ruby -rjson -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
data.delete("stream_id")
File.write(path, JSON.generate(data))
' "$CM_PUB" || fail 'cannot remove the published stream id'
  rm -f -- "$CM_DATA/messages.json"
  out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events --cursor 1 2>/dev/null) || fail 'an older snapshot without a stream id still replays history'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [2, 3, 4]
exit 1 unless ls.all? { |x| x["event"] == "begin" || x["event"] == "end" }
' <<<"$out" || fail 'an older snapshot replays retained history by cursor without a stream'
  cm_record ok abc1234 ''
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
state = JSON.parse(File.read(ARGV[1]))
published = JSON.parse(File.read(ARGV[2]))
uuid = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
stream = status["stream_id"]
exit 1 unless stream.is_a?(String) && uuid.match?(stream)
exit 1 unless state["stream_id"] == stream && published["stream_id"] == stream
exit 1 unless status["event_cursor"] == 4
exit 1 unless status["event_history"].map { |x| x["cursor"] } == [1, 2, 3, 4]
' "$CM_OUT" "$CM_DATA/messages.json" "$CM_PUB" || fail 'a later record from an older snapshot publishes a fresh stream id and keeps history continuity'
}

t_44_26() {
  cm_fixture
  local out err=$CM_T/resync.jsonl rc=0 sid other opt
  local log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events)
  cm_record ok abc1234 '{"services":{"problems":[{"id":"service:one","text":"PRIVATE44 one failed","do":"PRIVATE44 fix one"},{"id":"service:two","text":"PRIVATE44 two failed","do":"PRIVATE44 fix two"}]}}'
  assert_eq 0 "$CM_rc" 'a record with two problems succeeds'
  /usr/bin/ruby -rjson -e '
status = JSON.parse(ARGV[0])
history = status["event_history"]
exit 1 unless status["event_cursor"] == 2
exit 1 unless history.map { |x| [x["event"], x["id"], x["cursor"]] } == [["begin", "service:one", 1], ["begin", "service:two", 2]]
exit 1 unless status["messages"].any? { |m| m["text"].include?("PRIVATE44") }
' "$CM_OUT" || fail 'the fixture carries two events and a private message marker'
  sid=$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["stream_id"]' "$CM_PUB")
  other=$(/usr/bin/ruby -rsecurerandom -e 'puts SecureRandom.uuid')
  while [[ $other == "$sid" ]]; do
    other=$(/usr/bin/ruby -rsecurerandom -e 'puts SecureRandom.uuid')
  done
  out=$("${log[@]}" --cursor 1 --stream "$sid" 2>/dev/null) || fail 'a matching stream replays history by cursor'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| [x["event"], x["id"], x["cursor"]] } == [["begin", "service:two", 2]]
' <<<"$out" || fail 'a matching stream replays only events after the cursor'
  out=$("${log[@]}" --stream "$sid" 2>/dev/null) || fail 'latest events accept the matching stream'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [1, 2]
' <<<"$out" || fail 'latest events list the current stream transitions'
  out=$("${log[@]}" --cursor 1 --stream="$sid" 2>/dev/null) || fail '--stream=VALUE replays history by cursor'
  assert_contains '"cursor":2' "$out" '--stream=VALUE selects the matching stream'
  out=$("${log[@]}" --stream-id "$sid" 2>/dev/null) || fail '--stream-id alias accepts the matching stream'
  assert_contains '"cursor":2' "$out" '--stream-id alias lists the matching stream'
  out=$("${log[@]}" --stream-id="$sid" 2>/dev/null) || fail '--stream-id=VALUE alias accepts the matching stream'
  assert_contains '"cursor":2' "$out" '--stream-id=VALUE alias lists the matching stream'
  rc=0
  out=$("${log[@]}" --cursor 1 --stream "$other" 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" stream_mismatch PRIVATE44 "$CM_PUB" "$sid" "$other"
  rc=0
  out=$("${log[@]}" --stream "$other" 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" stream_mismatch PRIVATE44 "$CM_PUB" "$sid" "$other"
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --stream "$sid" 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" '--stream without --events is a usage error'
  assert_eq '' "$out" '--stream without --events prints nothing'
  for opt in '--stream' '--stream-id'; do
    rc=0
    out=$("${log[@]}" "$opt" 2>/dev/null) || rc=$?
    assert_eq 64 "$rc" "$opt without a value is a usage error"
    assert_eq '' "$out" "$opt without a value prints nothing"
    rc=0
    out=$("${log[@]}" "$opt=" 2>/dev/null) || rc=$?
    assert_eq 64 "$rc" "$opt= without a value is a usage error"
    assert_eq '' "$out" "$opt= without a value prints nothing"
  done
  rc=0
  out=$("${log[@]}" --stream '' 2>/dev/null) || rc=$?
  assert_eq 64 "$rc" '--stream with an empty value is a usage error'
  assert_eq '' "$out" '--stream with an empty value prints nothing'
  /usr/bin/ruby -rjson -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
data["stream_id"] = "not-a-uuid"
File.write(path, JSON.generate(data))
' "$CM_PUB" || fail 'cannot make the published stream id invalid'
  rc=0
  out=$("${log[@]}" --cursor 1 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" stream_mismatch PRIVATE44 "$CM_PUB" "$sid" "$other" not-a-uuid
  /usr/bin/ruby -rjson -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
data.delete("stream_id")
File.write(path, JSON.generate(data))
' "$CM_PUB" || fail 'cannot remove the published stream id'
  rc=0
  out=$("${log[@]}" --cursor 1 --stream "$sid" 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" stream_mismatch PRIVATE44 "$CM_PUB" "$sid" "$other"
}

t_44_27() {
  cm_fixture
  local out err=$CM_T/resync.jsonl rc=0 sid
  local log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events)
  cm_record err first 'first failure' 'fix first' 1
  cm_record ok abc1234 ''
  cm_record err second 'PRIVATE44 second failure' 'PRIVATE44 fix second' 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
exit 1 unless d["event_cursor"] == 3 && d["event_history"].map { |x| x["cursor"] } == [1, 2, 3]
' "$CM_OUT" || fail 'history starts at cursor one with three events'
  sid=$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["stream_id"]' "$CM_PUB")
  rc=0
  out=$("${log[@]}" --cursor 4 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" cursor_future PRIVATE44 "$CM_PUB" "$sid"
  rc=0
  out=$("${log[@]}" --cursor 3 2>/dev/null) || rc=$?
  assert_eq 0 "$rc" 'a cursor at the published event cursor succeeds'
  assert_eq '' "$out" 'a cursor at the published event cursor replays nothing'
  printf 'log_days: 1\n' >>"$CM_CONFIG"
  /usr/bin/ruby -rjson -rtime -e '
path = ARGV[0]
data = JSON.parse(File.read(path))
history = data["event_history"]
exit 1 unless history.map { |x| x["cursor"] } == [1, 2, 3]
cutoff = (Time.now.utc - 2 * 86_400).strftime("%Y-%m-%dT%H:%M:%SZ")
history[0]["time"] = cutoff
history[1]["time"] = cutoff
File.write(path, JSON.generate(data))
' "$CM_DATA/messages.json" || fail 'cannot age the first two history events'
  cm_record err third 'PRIVATE44 third failure' 'PRIVATE44 fix third' 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
exit 1 unless d["event_cursor"] == 5
exit 1 unless d["event_history"].map { |x| x["cursor"] } == [3, 4, 5]
' "$CM_OUT" || fail 'history drops aged events and starts at cursor three'
  rc=0
  out=$("${log[@]}" --all 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" out_of_retention PRIVATE44 "$CM_PUB" "$sid"
  rc=0
  out=$("${log[@]}" --cursor 0 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" out_of_retention PRIVATE44 "$CM_PUB" "$sid"
  rc=0
  out=$("${log[@]}" --cursor 1 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" cursor_expired PRIVATE44 "$CM_PUB" "$sid"
  rc=0
  out=$("${log[@]}" --cursor 2 2>/dev/null) || rc=$?
  assert_eq 0 "$rc" 'a cursor just before retained history replays the retained tail'
  /usr/bin/ruby -rjson -e '
ls = STDIN.read.lines.map { |line| JSON.parse(line) }
exit 1 unless ls.map { |x| x["cursor"] } == [3, 4, 5]
' <<<"$out" || fail 'a cursor before retention replays the full retained tail'

  cm_fixture
  log=("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events)
  err=$CM_T/resync.jsonl
  /usr/bin/ruby - "$CM_CONFIG" "$CM_DATA" "$CM_PUB" <<'RUBY' || fail 'history is bounded by size'
require 'json'
require File.join(ENV.fetch('CM_CORE'), 'lib', 'messages')
cfg = UG.config(ARGV[0])
runner = UG::Messages.new(cfg, ARGV[1], ARGV[2])
problems = (1..800).map do |i|
  { 'id' => "service:item-#{i}", 'text' => 'PRIVATE44 service failed', 'do' => 'PRIVATE44 fix it' }
end
status = runner.record(commit: 'abc1234', result: { 'services' => { 'problems' => problems } })
history = status['event_history']
abort 'missing history' unless history.is_a?(Array) && !history.empty?
abort 'not bounded' unless JSON.generate(history).bytesize <= UG::Messages::MAX_HISTORY_BYTES
abort 'not ordered' unless history.each_cons(2).all? { |a, b| b['cursor'] == a['cursor'] + 1 }
abort 'cursor mismatch' unless history.last['cursor'] == status['event_cursor']
abort 'history starts at cursor one' unless history.first['cursor'] > 1
abort 'marker missing' unless status['messages'].any? { |m| m['text'].include?('PRIVATE44') }
RUBY
  sid=$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["stream_id"]' "$CM_PUB")
  rc=0
  out=$("${log[@]}" --cursor 0 2>"$err") || rc=$?
  c12c_expect_resync "$out" "$err" "$rc" out_of_retention PRIVATE44 "$CM_PUB" "$sid"
}

t_44_28() {
  cm_fixture
  local out err=$CM_T/occ.err rc=0 bad=$CM_T/no-occ.json
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 0 "$CM_rc" 'record a fault before occurrence cross-check'
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'a matching occurrence history reads'
  out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events --cursor 0) || fail 'a matching occurrence history replays'
  cp "$CM_PUB" "$bad" || fail 'copy the status for an occurrence mismatch'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
other = "00000000-0000-4000-8000-000000000000"
data["event_history"].first["occurrence_id"] = other
data["events"].first["occurrence_id"] = other
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot change the event occurrence'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$bad" 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-status refuses a missing occurrence record'
  assert_eq '' "$out" 'a missing occurrence prints no status'
  assert_contains 'missing occurrence' "$(cat "$err")" 'the missing occurrence error names the fault'
  assert_contains 'run ug-sync' "$(cat "$err")" 'the missing occurrence error names the repair'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-log refuses a missing occurrence record'
  assert_eq '' "$out" 'a missing occurrence prints no events'
  assert_contains 'missing occurrence' "$(cat "$err")" 'ug-log names the missing occurrence'
  rc=0
  out=$("$CM_CORE/bin/ug-client" status --published "$bad" 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-client status refuses a missing occurrence record'
  assert_eq '' "$out" 'the adapter prints no status for a missing occurrence'
  assert_contains 'missing occurrence' "$(cat "$err")" 'the adapter names the missing occurrence'

  cp "$CM_PUB" "$bad" || fail 'copy the status for a replayed occurrence'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
begin_event = data["event_history"].first
ended = begin_event.merge("event" => "end", "cursor" => 2)
replayed = begin_event.merge("cursor" => 3)
data["event_history"] = [begin_event, ended, replayed]
data["events"] = [replayed]
data["event_cursor"] = 3
data["messages"] = []
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot prepare a replayed begin event'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-log refuses a replayed old begin event'
  assert_eq '' "$out" 'a replayed old begin prints no events'
  assert_contains 'invalid event history' "$(cat "$err")" 'the replay refusal names the event history'

  cp "$CM_PUB" "$bad" || fail 'copy the status for a malformed event'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["event_history"].first["format"] = 2
data["events"].first["format"] = 2
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot prepare a malformed event'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$bad" 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-status refuses a malformed event record'
  assert_eq '' "$out" 'a malformed event prints no status'
  assert_contains 'invalid event history' "$(cat "$err")" 'the malformed event refusal names the event history'
}

t_44_29() {
  cm_fixture
  local obs=$CM_T/observer
  mkdir "$obs" || fail 'create the observer folder'
  cat >"$CM_T/receiver.rb" <<'RUBY'
#!/usr/bin/ruby
require 'json'
dir = ARGV.fetch(0)
raw = STDIN.read
doc = JSON.parse(raw)
File.open(File.join(dir, 'deliveries.jsonl'), 'a') { |file| file.puts raw }
key = doc['event_id'].to_s
seen_path = File.join(dir, 'seen')
seen = File.exist?(seen_path) ? File.readlines(seen_path).map(&:chomp) : []
if seen.include?(key)
  File.open(File.join(dir, 'suppressed.jsonl'), 'a') { |file| file.puts raw }
  exit 0
end
File.open(seen_path, 'a') { |file| file.puts key }
File.open(File.join(dir, 'effects.jsonl'), 'a') { |file| file.puts raw }
if File.exist?(File.join(dir, 'fail_once')) && !File.exist?(File.join(dir, 'failed_once'))
  File.write(File.join(dir, 'failed_once'), "1\n")
  exit 1
end
exit 0
RUBY
  chmod 755 "$CM_T/receiver.rb"
  printf 'alert:\n  - %s\n  - %s\n' "$CM_T/receiver.rb" "$obs" >>"$CM_CONFIG"
  : >"$obs/fail_once"
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 0 "$CM_rc" 'record returns after an uncertain alert acknowledgement'
  assert_eq 1 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'the receiver records one begin effect before its failed acknowledgement'
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 1 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'a duplicate event id is suppressed by the consumer'
  assert_eq 2 "$(wc -l <"$obs/deliveries.jsonl" | tr -d ' ')" 'the same begin event is delivered twice on retry'
  assert_eq 1 "$(wc -l <"$obs/suppressed.jsonl" | tr -d ' ')" 'the consumer records the suppressed duplicate'
  /usr/bin/ruby -rjson -e '
ls = File.read(ARGV[0]).lines.map { |l| JSON.parse(l) }
exit 1 unless ls.length == 2 && ls[0] == ls[1] && ls[0]["event_id"].is_a?(String)
' "$obs/deliveries.jsonl" || fail 'a retry repeats the identical event id and payload'
  cm_record ok abc1234 ''
  assert_eq 2 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'begin and end each cause one consumer effect'
  /usr/bin/ruby -rjson -e '
u = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
effects = File.read(ARGV[0]).lines.map { |l| JSON.parse(l) }
deliveries = File.read(ARGV[1]).lines.map { |l| JSON.parse(l) }
exit 1 unless effects.map { |x| x["event"] } == ["begin", "end"]
exit 1 unless effects[0]["occurrence_id"] == effects[1]["occurrence_id"] && u === effects[0]["occurrence_id"]
exit 1 unless u === effects[0]["event_id"] && u === effects[1]["event_id"] && effects[0]["event_id"] != effects[1]["event_id"]
exit 1 unless deliveries.length == 3 && deliveries[0] == deliveries[1]
' "$obs/effects.jsonl" "$obs/deliveries.jsonl" || fail 'consumer dedupe keeps one begin and one end effect for one occurrence'
  /usr/bin/ruby -rjson -e '
old = File.read(ARGV[0]).lines.first
File.write(ARGV[1], old)
' "$obs/effects.jsonl" "$obs/replay.jsonl" || fail 'cannot prepare an old event replay'
  "$CM_T/receiver.rb" "$obs" <"$obs/replay.jsonl" || fail 'the old event replay was not acknowledged'
  assert_eq 2 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'a replayed old begin adds no second effect'
  cm_record err fetch-failed 'the server is down again' 'check the network' 1
  assert_eq 3 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'a new occurrence produces a new begin effect'
  "$CM_T/receiver.rb" "$obs" <"$obs/replay.jsonl" || fail 'the old replay after a new occurrence was not acknowledged'
  assert_eq 3 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'an old replay after a new occurrence adds no effect'
  /usr/bin/ruby -rjson -e '
effects = File.read(ARGV[0]).lines.map { |l| JSON.parse(l) }
exit 1 unless effects.map { |x| x["event"] } == ["begin", "end", "begin"]
exit 1 unless effects[1]["occurrence_id"] == effects[0]["occurrence_id"]
exit 1 unless effects[2]["occurrence_id"] != effects[0]["occurrence_id"]
exit 1 unless effects[2]["event_id"] != effects[0]["event_id"]
' "$obs/effects.jsonl" || fail 'old replay is suppressed while a new occurrence starts'
}

t_44_30() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].length')" 'a healthy owner service starts with no problem'
  : >"$SV_ST/print_malformed"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("could not be read")}.to_s')" 'malformed native launchd output is not treated as healthy'
  rm -f "$SV_ST/print_malformed"
  local boots
  boots=$(sv_launch_count 'bootstrap user/')
  export SV_OWNER_UID=600
  sv_engine_run "$SV_COMMIT" 'one'
  unset SV_OWNER_UID
  assert_eq 77 "$(printf '%s' "$sv_engine_out" | sv_jget error code)" 'an owner service refuses a mismatched owner process'
  assert_contains 'owner account' "$(printf '%s' "$sv_engine_out" | sv_jget error message)" 'the owner refusal names the account rule'
  assert_eq "$boots" "$(sv_launch_count 'bootstrap user/')" 'the owner refusal changes no launchd job'
  local sdir=$SV_OWNER_HOME/.local/state/underground/services
  mkdir -p "$sdir" || fail 'create the owner service state folder'
  printf '{"format":1,"name":"one","start_failed":true,"runs":1,"last_exit":0}\n' >"$sdir/one.json"
  chmod 666 "$sdir/one.json"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); p=d["problems"].find{|x| x["id"]=="service:one"}; puts (p && p["text"].include?("could not be read") && !p["text"].include?("could not start")).to_s')" 'writable owner saved state is validated before trust'
  chmod 600 "$sdir/one.json"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("the program could not start")}.to_s')" 'a closed owner saved state reports its start failure'
  printf '{"format":1,"name":"one","start_failed":false,"runs":1,"last_exit":0}\n' >"$sdir/one.json"
  chmod 600 "$sdir/one.json"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].length')" 'a closed healthy owner state has no problem'
}

t_44_31() {
  cm_fixture
  local secret=$CM_SECRETS/token out rc=0
  mkdir "$CM_T/client" || fail 'create a client home'
  printf 'synthetic-value-47\n' >"$secret" || fail 'write a secret file'
  chmod 600 "$secret"
  printf 'secrets:\n  token: %s\nalert:\n  - %s\n  - %s\n' "$secret" "$CM_ALERT" "$CM_ALERTS" >>"$CM_CONFIG" ||
    fail 'add secret and alert settings'
  cm_record err fetch-failed "request failed token=PRIVATE47-TOKEN at $secret and $CM_DATA/host.yml" 'check network' 1
  assert_eq 0 "$CM_rc" 'record a fault with a secret and private path'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) || rc=$?
  assert_eq 1 "$rc" 'redacted fault status exits 1'
  assert_contains '[removed]' "$out" 'status text is marked removed'
  assert_contains '"do":"check network"' "$out" 'status keeps the safe action'
  [[ $out != *PRIVATE47-TOKEN* && $out != *"$secret"* && $out != *"$CM_DATA"* && $out != *'owner/host.yml'* ]] ||
    fail 'status leaked the token or private paths'
  out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --events --cursor 0) || fail 'read public events'
  [[ $out != *PRIVATE47-TOKEN* && $out != *"$secret"* && $out != *"$CM_DATA"* && $out != *'owner/host.yml'* && $out != *'"text"'* ]] ||
    fail 'public events leaked private text or a path'
  rc=0
  out=$("$CM_CORE/bin/ug-api" status --published "$CM_PUB") || rc=$?
  assert_eq 1 "$rc" 'API fault status exits 1'
  assert_contains '[removed]' "$out" 'API status text is marked removed'
  assert_contains '"do":"check network"' "$out" 'API status keeps the safe action'
  [[ $out != *PRIVATE47-TOKEN* && $out != *"$secret"* && $out != *"$CM_DATA"* ]] ||
    fail 'API status leaked a token or path'
  out=$("$CM_CORE/bin/ug-api" events --published "$CM_PUB" --cursor 0) || fail 'API events read failed'
  [[ $out != *PRIVATE47-TOKEN* && $out != *"$secret"* && $out != *"$CM_DATA"* ]] ||
    fail 'API events leaked a token or path'
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"status","arguments":{}}}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"events","arguments":{"cursor":0}}}' |
    env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-mcp" --published "$CM_PUB" >"$CM_T/mcp.jsonl" ||
    fail 'MCP redaction read failed'
  /usr/bin/ruby -rjson -e '
raw = File.read(ARGV[0])
docs = raw.lines.map { |l| JSON.parse(l) }
status = docs.find { |d| d["id"] == 1 }["result"]["structuredContent"]
events = docs.find { |d| d["id"] == 2 }["result"]["structuredContent"]
msg = status["messages"].first
abort unless status["state"] == "attention" && msg["text"].include?("[removed]") && msg["do"] == "check network"
abort unless events["events"].all? { |ev| !ev.key?("text") && !ev.key?("do") }
abort if raw.include?("PRIVATE47-TOKEN") || raw.include?(ARGV[1]) || raw.include?(ARGV[2])
' "$CM_T/mcp.jsonl" "$secret" "$CM_DATA" || fail 'MCP payload leaked or lost redaction'
  [[ -f $CM_ALERTS ]] || fail 'extension alert payload was not delivered'
  out=$(cat "$CM_ALERTS")
  assert_contains '[removed]' "$out" 'extension payload text is marked removed'
  assert_contains '"do":"check network"' "$out" 'extension payload keeps the safe action'
  [[ $out != *PRIVATE47-TOKEN* && $out != *"$secret"* && $out != *"$CM_DATA"* && $out != *'owner/host.yml'* ]] ||
    fail 'extension payload leaked the token or a private path'
}

t_44_32() {
  cm_fixture
  local bad=$CM_T/gap.json out rc=0
  mkdir "$CM_T/client" || fail 'create a client home'
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'publish a fault and recovery before the gap'
  cp "$CM_PUB" "$bad" || fail 'copy the status for the gap fixture'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
ended = data["event_history"].last
ended["cursor"] = 3
data["events"] = [ended]
data["event_cursor"] = 3
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot create an event cursor gap'
  rc=0
  out=$("$CM_CORE/bin/ug-api" status --published "$bad" 2>"$CM_T/gap.err") || rc=$?
  assert_eq 1 "$rc" 'API status marks an event gap incomplete'
  assert_contains '"complete":false' "$out" 'API gap status is incomplete'
  assert_contains '"error":"event gap"' "$out" 'API gap status names the event gap'
  assert_contains '"do":"read the missing events"' "$out" 'API gap status tells the reader to read missing events'
  rc=0
  out=$("$CM_CORE/bin/ug-api" events --published "$bad" --cursor 0 2>"$CM_T/gap.err") || rc=$?
  assert_eq 1 "$rc" 'API reader marks an event gap incomplete'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV.fetch(0))
abort unless d.values_at("format", "program", "view", "scope", "state", "complete", "error", "action") ==
  [1, "ug-api", "events", "public", "attention", false, "event gap", "read the missing events"]
abort unless d["facts"] == [{"name" => "complete", "text" => "false"}]
m = d["messages"].first
abort unless m && m.values_at("id", "text", "do") == ["event-gap", "event gap", "read the missing events"]
abort unless d["events"].map { |ev| ev["cursor"] } == [1, 3] && d["last_cursor"] == 3
' "$out" || fail 'API gap result does not mark the event gap incomplete'
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"events","arguments":{"cursor":0}}}' |
    env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-mcp" --published "$bad" >"$CM_T/mcp-gap.jsonl" 2>"$CM_T/mcp-gap.err" ||
    fail 'MCP gap read failed'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV.fetch(0)).lines.first)
result = d["result"]
abort unless result["isError"] == true
doc = result["structuredContent"]
abort unless doc.values_at("state", "complete", "error", "action") == ["attention", false, "event gap", "read the missing events"]
abort unless doc["messages"].first.values_at("id", "text", "do") == ["event-gap", "event gap", "read the missing events"]
abort unless doc["events"].map { |ev| ev["cursor"] } == [1, 3]
' "$CM_T/mcp-gap.jsonl" || fail 'MCP gap result does not mark the event gap incomplete'
  rc=0
  out=$("$CM_CORE/bin/ug-log" --published "$bad" --json --events --cursor 0 2>/dev/null) || rc=$?
  assert_eq 78 "$rc" 'strict public replay still refuses a malformed event history'
}

t_44_33() {
  cm_fixture
  local out rc=0
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 0 "$CM_rc" 'record a fault without any reader configured'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) || rc=$?
  assert_eq 1 "$rc" 'local status reports attention without readers'
  assert_contains '"id":"fetch-failed"' "$out" 'local status keeps the fault'
  out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --last 1) || fail 'local public log reads without readers'
  assert_contains '"text":"sync failed"' "$out" 'local log records the fault'
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'record recovery without any reader configured'
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) ||
    fail 'local status reports recovery without readers'
  assert_contains '"state":"ok"' "$out" 'local status clears the fault without readers'
  out=$("$CM_CORE/bin/ug-log" --published "$CM_PUB" --json --last 1) ||
    fail 'local log reads recovery without readers'
  assert_contains '"text":"sync finished"' "$out" 'local log records recovery'
  [[ ! -e $CM_ALERTS ]] || fail 'a missing alert reader must not be required or invoked'
}

t_44_34() {
  cm_fixture
  local obs=$CM_T/extension out
  mkdir "$obs" || fail 'create the extension observer folder'
  cat >"$CM_T/extension.rb" <<'RUBY'
#!/usr/bin/ruby
require 'json'
dir = ARGV.fetch(0)
raw = STDIN.read
doc = JSON.parse(raw)
abort unless doc.is_a?(Hash) && doc['format'] == 1 && doc['program'] == 'underground'
File.open(File.join(dir, 'deliveries.jsonl'), 'a') { |f| f.puts raw }
key = doc['event_id'].to_s
seen_path = File.join(dir, 'seen')
seen = File.exist?(seen_path) ? File.readlines(seen_path).map(&:chomp) : []
unless seen.include?(key)
  File.open(seen_path, 'a') { |f| f.puts key }
  File.open(File.join(dir, 'effects.jsonl'), 'a') { |f| f.puts raw }
end
if File.exist?(File.join(dir, 'fail-once')) && !File.exist?(File.join(dir, 'failed-once'))
  File.write(File.join(dir, 'failed-once'), "1\n")
  exit 1
end
exit 0
RUBY
  chmod 755 "$CM_T/extension.rb" || fail 'make the extension executable'
  printf 'alert:\n  - /usr/bin/ruby\n  - %s\n  - %s\n' "$CM_T/extension.rb" "$obs" >>"$CM_CONFIG" ||
    fail 'configure the extension subscriber'
  : >"$obs/fail-once" || fail 'arm the failed acknowledgement'
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 0 "$CM_rc" 'a failed acknowledgement does not fail the sync'
  assert_eq 1 "$(wc -l <"$obs/deliveries.jsonl" | tr -d ' ')" 'first begin delivery reached the extension'
  assert_eq 1 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'first begin took one receiver effect'
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 0 "$CM_rc" 'retry after a failed acknowledgement succeeds'
  assert_eq 2 "$(wc -l <"$obs/deliveries.jsonl" | tr -d ' ')" 'failed acknowledgement keeps the event pending for retry'
  assert_eq 1 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'receiver dedupes the retried begin event'
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'recovery delivers the end event'
  assert_eq 3 "$(wc -l <"$obs/deliveries.jsonl" | tr -d ' ')" 'begin and end each reach the extension'
  assert_eq 2 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'begin and end each take one receiver effect'
  /usr/bin/ruby -rjson -e '
u = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
obs = ARGV.fetch(0)
deliveries = File.read(File.join(obs, "deliveries.jsonl")).lines.map { |l| JSON.parse(l) }
effects = File.read(File.join(obs, "effects.jsonl")).lines.map { |l| JSON.parse(l) }
abort unless deliveries.length == 3 && deliveries[0] == deliveries[1]
abort unless deliveries.map { |x| x["event"] } == ["begin", "begin", "end"]
abort unless effects.map { |x| x["event"] } == ["begin", "end"]
begin_ev, end_ev = effects
abort unless begin_ev["occurrence_id"] == end_ev["occurrence_id"] && u === begin_ev["occurrence_id"]
abort unless u === begin_ev["event_id"] && u === end_ev["event_id"] && begin_ev["event_id"] != end_ev["event_id"]
abort unless begin_ev.values_at("format", "program", "id", "since", "text", "do", "cursor") ==
  [1, "underground", "fetch-failed", begin_ev["since"], "the server did not answer", "check the network", 1]
abort unless end_ev.values_at("event", "cursor") == ["end", 2]
abort unless deliveries[1]["event_id"] == begin_ev["event_id"]
' "$obs" || fail 'extension payload does not keep the public begin end contract'
  out=$("$CM_CORE/bin/ug-status" --published "$CM_PUB" --json) || fail 'public status after extension delivery'
  assert_contains '"event_cursor":2' "$out" 'status event cursor matches delivered events'
  [[ $out != *"$obs"* && $out != *'extension.rb'* ]] || fail 'public status leaked extension paths'
}

t_44_35() {
  cm_fixture
  local out rc=0 missing replay
  mkdir "$CM_T/client" || fail 'create a client home'
  cm_record err fetch-failed 'the server did not answer' 'check the network' 1
  assert_eq 0 "$CM_rc" 'publish an active fault for occurrence checks'
  out=$("$CM_CORE/bin/ug-api" events --published "$CM_PUB" --cursor 0) || fail 'API readable events replay'
  assert_contains '"complete":true' "$out" 'complete event read is marked complete'
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"events","arguments":{"cursor":0}}}' |
    env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-mcp" --published "$CM_PUB" >"$CM_T/mcp.jsonl" ||
    fail 'MCP readable events replay failed'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV.fetch(0)).lines.first)
doc = d["result"]["structuredContent"]
abort unless d["result"]["isError"] == false && doc["complete"] == true && doc["events"].length == 1
' "$CM_T/mcp.jsonl" || fail 'MCP complete event read differs'
  missing=$CM_T/missing-occ.json
  cp "$CM_PUB" "$missing" || fail 'copy status for missing occurrence'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
other = "00000000-0000-4000-8000-000000000000"
data["event_history"].first["occurrence_id"] = other
data["events"].first["occurrence_id"] = other
File.write(path, JSON.generate(data))
' "$missing" || fail 'cannot remove the active occurrence'
  rc=0
  out=$("$CM_CORE/bin/ug-api" status --published "$missing" 2>"$CM_T/missing.err") || rc=$?
  assert_eq 78 "$rc" 'API status refuses a missing occurrence'
  assert_eq '' "$out" 'API missing occurrence prints no status'
  assert_contains 'missing occurrence' "$(cat "$CM_T/missing.err")" 'API missing occurrence names the fault'
  rc=0
  out=$("$CM_CORE/bin/ug-api" events --published "$missing" --cursor 0 2>"$CM_T/missing-occ.err") || rc=$?
  assert_eq 78 "$rc" 'API events refuse a missing occurrence'
  assert_eq '' "$out" 'API missing occurrence prints no events'
  assert_contains 'missing occurrence' "$(cat "$CM_T/missing-occ.err")" 'API events missing occurrence names the fault'
  printf '%s\n' \
    '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"status","arguments":{}}}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"events","arguments":{"cursor":0}}}' |
    env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-mcp" --published "$missing" >"$CM_T/mcp-missing.jsonl" ||
    fail 'MCP missing occurrence read failed'
  /usr/bin/ruby -rjson -e '
docs = File.read(ARGV.fetch(0)).lines.map { |l| JSON.parse(l) }
docs.each do |d|
  result = d["result"]
  abort unless result["isError"] == true
  doc = result["structuredContent"]
  abort unless doc["exit"] == 78 && doc["error"].include?("missing occurrence") && doc["action"].include?("run ug-sync")
end
' "$CM_T/mcp-missing.jsonl" || fail 'MCP does not refuse a missing occurrence'
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'recover before replaying an old begin'
  replay=$CM_T/replay-event.json
  cp "$CM_PUB" "$replay" || fail 'copy status for replayed begin'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
begin_event = data["event_history"].first
replayed = begin_event.merge("cursor" => 3)
data["event_history"] << replayed
data["events"] = [replayed]
data["event_cursor"] = 3
data["messages"] = []
File.write(path, JSON.generate(data))
' "$replay" || fail 'cannot add a replayed old begin'
  rc=0
  out=$("$CM_CORE/bin/ug-api" events --published "$replay" --cursor 0 2>"$CM_T/replay.err") || rc=$?
  assert_eq 78 "$rc" 'API refuses a replayed old begin'
  assert_eq '' "$out" 'API replayed old begin prints no events'
  assert_contains 'invalid event history' "$(cat "$CM_T/replay.err")" 'API replay refusal names the event history'
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"events","arguments":{"cursor":0}}}' |
    env -i HOME="$CM_T/client" PATH="$CM_CORE/bin:/usr/bin:/bin" "$CM_CORE/bin/ug-mcp" --published "$replay" >"$CM_T/mcp-replay.jsonl" ||
    fail 'MCP replay read failed'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV.fetch(0)).lines.first)
result = d["result"]
doc = result["structuredContent"]
abort unless result["isError"] == true && doc["exit"] == 78
abort unless doc["error"].include?("invalid event history") && doc["action"].include?("run ug-sync")
' "$CM_T/mcp-replay.jsonl" || fail 'MCP accepts or misreports a replayed old begin'
}

t_44_36() {
  cm_fixture
  local before out err=$CM_T/bad-status.err rc=0 bad=$CM_T/bad-status.json
  cm_record ok abc1234 ''
  assert_eq 0 "$CM_rc" 'record a valid status before checking bad fields'
  before=$(_ug_sha256 <"$CM_PUB")
  cp "$CM_PUB" "$bad" || fail 'copy the status for a wrong program'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["program"] = "other-program"
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot set a wrong status program'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$bad" 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-status refuses a wrong program'
  assert_eq '' "$out" 'a wrong program prints no status'
  assert_contains 'the published status is not valid: wrong program' "$(cat "$err")" 'the wrong program error names the field'
  assert_contains 'run ug-sync to publish it again' "$(cat "$err")" 'the wrong program error names the repair'
  cp "$CM_PUB" "$bad" || fail 'copy the status for a non-list messages field'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
data = JSON.parse(File.read(path))
data["messages"] = {"id" => "fetch-failed"}
File.write(path, JSON.generate(data))
' "$bad" || fail 'cannot set a non-list messages field'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$bad" 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'ug-status refuses a non-list messages field'
  assert_eq '' "$out" 'a non-list messages field prints no status'
  assert_contains 'the published status is not valid: messages is not a list' "$(cat "$err")" 'the non-list messages error names the field'
  assert_contains 'run ug-sync to publish it again' "$(cat "$err")" 'the non-list messages error names the repair'
  assert_eq "$before" "$(_ug_sha256 <"$CM_PUB")" 'refusals leave the published status untouched'
  rc=0
  out=$("$CM_CORE/bin/ug-status" --json --published "$CM_PUB") || rc=$?
  assert_eq 0 "$rc" 'the original published status still reads'
  assert_contains '"state":"ok"' "$out" 'the original published status still reports ok'
}
