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
  local zsecret=$CM_T/secret-z asecret=$CM_T/secret-a
  printf 'Z\n' >"$zsecret"
  printf 'A\n' >"$asecret"
  chmod 644 "$zsecret" "$asecret"
  printf 'secrets:\n  zzz-old: %s\n' "$zsecret" >>"$CM_CONFIG"
  cm_record ok abc1234 ''
  /usr/bin/ruby -ryaml -e '
p, z, a, alert, alerts, failp = ARGV
d = YAML.load_file(p)
d["secrets"] = { "zzz-old" => z, "aaa-new" => a }
d["alert"] = [alert, alerts, failp]
File.write(p, YAML.dump(d))
' "$CM_CONFIG" "$zsecret" "$asecret" "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL"
  cm_record ok abc1234 ''
  assert_eq 2 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'enabling alerts delivers previously active and new problems'
  /usr/bin/ruby -rjson -e '
ls = File.read(ARGV[0]).lines.map { |l| JSON.parse(l) }
exit 1 unless ls.map { |x| [x["id"], x["cursor"]] } == [["secret:zzz-old", 1], ["secret:aaa-new", 2]]
' "$CM_ALERTS" || fail 'previously active problems are queued in cursor order before newer ones'
}
