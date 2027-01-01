# shellcheck shell=bash

r67_home() {
  if [[ $1 == owner ]]; then printf '%s\n' "$SV_OWNER_HOME"; else printf '%s\n' "$SV_AGENT_HOME"; fi
}

r67_state_dir() {
  local home
  home=$(r67_home "$1")
  mkdir -p "$home/.local/state/underground/services" || fail 'cannot make the service state folder'
  chmod 700 "$home/.local" "$home/.local/state" "$home/.local/state/underground" \
    "$home/.local/state/underground/services" || fail 'cannot protect the service state folder'
  printf '%s\n' "$home/.local/state/underground/services"
}

r67_state_path() {
  local dir
  dir=$(r67_state_dir "$1")
  printf '%s\n' "$dir/$2.json"
}

r67_write_state() {
  local path
  path=$(r67_state_path "$1" "$2")
  printf '%s\n' "$3" >"$path" || fail 'cannot write the service state'
  chmod 600 "$path" || fail 'cannot protect the service state'
}

r67_make_bin() {
  mkdir -p "$SV_STORE/$SV_COMMIT/bin" || fail 'cannot make the service program folder'
  chmod 755 "$SV_STORE/$SV_COMMIT" "$SV_STORE/$SV_COMMIT/bin" || fail 'cannot open the service program folder'
}

r67_receipt_file() {
  local role=$1 name=$2
  if [[ $role == owner ]]; then
    printf '%s\n' "$SV_DATA/receipts/$name.receipt.json"
  else
    printf '%s\n' "$SV_STORE/receipts/$name.receipt.json"
  fi
}

r67_make_receipt_dir() {
  local role=$1
  if [[ $role == owner ]]; then
    mkdir -p "$SV_DATA/receipts" || fail 'cannot make the owner receipt folder'
    chmod 700 "$SV_DATA" "$SV_DATA/receipts" || fail 'cannot protect the owner receipt folder'
  else
    mkdir -p "$SV_STORE/receipts" || fail 'cannot make the agent receipt folder'
    chmod 755 "$SV_STORE" "$SV_STORE/receipts" || fail 'cannot open the agent receipt folder'
  fi
}

r67_write_receipt() {
  local role=$1 name=$2 outcome=$3 state path
  state=$(r67_state_path "$role" "$name")
  path=$(r67_receipt_file "$role" "$name")
  r67_make_receipt_dir "$role"
  /usr/bin/ruby -rjson -e '
    state = JSON.parse(File.read(ARGV[0]))
    pending = state.fetch("pending")
    receipt = { "format" => 1, "service" => ARGV[1], "action" => pending["id"],
                "generation" => pending["generation"], "outcome" => ARGV[2] }
    File.write(ARGV[3], JSON.generate(receipt) + "\n")
  ' "$state" "$name" "$outcome" "$path" || fail 'cannot write the receipt'
  if [[ $role == owner ]]; then chmod 600 "$path"; else chmod 644 "$path"; fi
}

r67_state_field() {
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    v = ARGV[1].split(".").inject(d) { |x, k| x.is_a?(Hash) ? x[k] : nil }
    puts(v.nil? ? "" : v.to_s)
  ' "$1" "$2"
}

r67_state_update() {
  local path=$1 code=$2
  shift 2
  /usr/bin/ruby -rjson -e "$code" "$path" "$@" || fail 'cannot update the service state'
  chmod 600 "$path" || fail 'cannot protect the service state'
}

r67_clear_backoff() {
  r67_state_update "$1" 'p=ARGV[0]; d=JSON.parse(File.read(p)); d.delete("restart_after"); File.write(p, JSON.generate(d)+"\n")'
}

r67_iso_shift() {
  /usr/bin/ruby -rtime -e 'puts (Time.now.utc + ARGV[0].to_i).strftime("%Y-%m-%dT%H:%M:%SZ")' -- "$1"
}

r67_iso_gt_now() {
  /usr/bin/ruby -rtime -e 'exit(Time.iso8601(ARGV[0]) > Time.now.utc ? 0 : 1)' -- "$1"
}

r67_service_json() {
  local name=$1 when=$2 as=$3 missed=${4:-} program=${5:-bin/run} json
  json=$(sv_service_json "$name" "$when" "$as" "$program")
  if [[ -n $missed ]]; then
    printf '%s' "$json" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["missed"]=ARGV[0]; puts JSON.generate(d)' "$missed"
  else
    printf '%s' "$json"
  fi
}

r67_manifest_one() {
  local name=$1 when=$2 as=$3 missed=${4:-} program=${5:-bin/run}
  sv_manifest "$SV_COMMIT" "$(r67_service_json "$name" "$when" "$as" "$missed" "$program")"
}

r67_run() {
  local role=$1
  shift
  SV_RUN_RC=0
  SV_AS="$role" /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" "$@" \
    >"$SV_T/run.out" 2>"$SV_T/run.err" || SV_RUN_RC=$?
}

r67_status() {
  local name=$1
  cat >"$SV_T/status.rb" <<'RUBY'
require 'json'
require 'services'
root = ENV['SV_ROOT']
cfg = { 'account' => { 'name' => 'underground', 'owner' => 'owner', 'folder' => root } }
engine = UG::Services::Engine.new(cfg, File.join(root, 'owner'), File.join(root, 'config'))
puts JSON.generate(engine.job_status(ARGV[0]))
RUBY
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/status.rb" "$name" \
    2>"$SV_T/status.err" || fail "service status failed: $(<"$SV_T/status.err")"
}

r67_start_skill_program() {
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf '%s %s\n' "\$UG_RUN_ACTION" "\$UG_RUN_GENERATION" >> "$SV_OWNER_HOME/effects.log"
printf '%s\n' "\$\$" > "$SV_T/child.pid"
: > "$SV_T/started"
exec sleep 30
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the side-effecting program'
}

r67_crash_runner() {
  local out=$1 err=$2 started=${3:-$SV_T/started} pid_file=${4:-$SV_T/child.pid} role=${5:-owner}
  local runner_pid i child_pid
  SV_AS=$role /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --json ask \
    >"$out" 2>"$err" &
  runner_pid=$!
  for ((i = 0; i < 200; i++)); do
    [[ -e $started ]] && break
    kill -0 "$runner_pid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -e $started ]] || fail 'the side-effecting service did not start before the crash'
  child_pid=$(<"$pid_file")
  kill -KILL "$runner_pid" 2>/dev/null || true
  wait "$runner_pid" 2>/dev/null || true
  kill -KILL "$child_pid" 2>/dev/null || true
}

t_67_1() {
  sv_runner_fixture
  sv_parse_services $'format: 1\nservices:\n  - name: tick\n    run: ["store:bin/run"]\n    when: every 60s\n    missed: skip\n  - name: daily\n    run: ["store:bin/run"]\n    when: at 03:15\n    missed: coalesce\n  - name: plain\n    run: ["store:bin/run"]\n    when: every 10s\n'
  sv_parse_ok 'explicit and default missed policies parse'
  assert_eq skip "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][0]["missed"].to_s' <<<"$sv_parse_out")" 'explicit skip is kept'
  assert_eq coalesce "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][1]["missed"].to_s' <<<"$sv_parse_out")" 'at coalesce is kept'
  assert_eq skip "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][2]["missed"].to_s' <<<"$sv_parse_out")" 'omitted skipped policy defaults to skip'
  sv_parse_services $'services:\n  - name: bad\n    run: ["store:bin/run"]\n    when: always\n    missed: skip\n'
  sv_parse_bad 78 'missed on an always service'
  sv_parse_services $'services:\n  - name: bad\n    run: ["store:bin/run"]\n    when: on call\n    missed: coalesce\n'
  sv_parse_bad 78 'missed on an on-call service'
  sv_parse_services $'services:\n  - name: bad\n    run: ["store:bin/run"]\n    when: every 60s\n    missed: later\n'
  sv_parse_bad 78 'an unknown missed policy'

  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/effect"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the skipped program'
  r67_manifest_one tick 'every 120s' owner skip
  sv_engine_run "$SV_COMMIT" 'tick'
  local state past next_run status_out
  state=$(r67_state_path owner tick)
  past=$(r67_iso_shift -300)
  r67_write_state owner tick "{\"format\":1,\"name\":\"tick\",\"commit\":\"$SV_COMMIT\",\"last_start\":\"2026-01-01T00:00:00Z\",\"last_end\":\"2026-01-01T00:00:01Z\",\"last_exit\":0,\"timeout\":false,\"limit\":30,\"runs\":2,\"failures\":0,\"start_failed\":false,\"missed\":0,\"missed_total\":1,\"missed_policy\":\"skip\",\"schedule\":\"every:120\",\"next_run\":\"$past\"}"
  r67_run owner --job tick
  assert_eq 0 "$SV_RUN_RC" "the skip policy invocation exits cleanly ($(<"$SV_T/run.err"))"
  [[ ! -e $SV_T/effect ]] || fail 'the skip policy started the child for missed slots'
  assert_eq 2 "$(r67_state_field "$state" runs)" 'the skip policy did not change the run count'
  assert_eq 3 "$(r67_state_field "$state" missed)" 'the skip policy reports the three missed slots'
  assert_eq 4 "$(r67_state_field "$state" missed_total)" 'the skip policy accumulates missed slots'
  assert_eq skip "$(r67_state_field "$state" missed_policy)" 'the skip policy is recorded'
  next_run=$(r67_state_field "$state" next_run)
  r67_iso_gt_now "$next_run" || fail "the skip policy next_run is not in the future: $next_run"
  assert_contains 'service tick skipped 3 missed scheduled runs' "$(<"$SV_ROOT/owner/log.jsonl")" 'the skip is logged'
  status_out=$(r67_status tick)
  assert_eq 3 "$(printf '%s' "$status_out" | sv_jget missed)" 'status reports the missed slots'
  assert_eq skip "$(printf '%s' "$status_out" | sv_jget missed_policy)" 'status reports the policy'
  assert_eq "$next_run" "$(printf '%s' "$status_out" | sv_jget next_run)" 'status reports the next run'
  r67_run owner --job tick
  assert_eq 0 "$SV_RUN_RC" 'a duplicate invocation after skipping exits cleanly'
  assert_eq 3 "$(r67_state_field "$state" missed)" 'a duplicate invocation keeps the recorded missed slots'
  assert_eq 2 "$(r67_state_field "$state" runs)" 'a duplicate invocation keeps the skipped run count'
  local boot_before
  boot_before=$(sv_launch_count 'bootstrap user/')
  sv_engine_run "$SV_COMMIT" 'tick'
  assert_eq "$boot_before" "$(sv_launch_count 'bootstrap user/')" 'a later login does not load a duplicate job'
  [[ ! -e $SV_T/effect ]] || fail 'a later login repeated the skipped run'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service tick missed slots" && f["text"]=="3"}.to_s')" 'sync status facts report the skipped missed slots'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service tick next run" && f["text"]==ARGV[0]}.to_s' "$next_run")" 'sync status facts report the next run'
}

t_67_2() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/effect"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the coalesced program'
  r67_manifest_one tick 'every 120s' owner coalesce
  sv_engine_run "$SV_COMMIT" 'tick'
  local state past next_run status_out boot_before
  state=$(r67_state_path owner tick)
  past=$(r67_iso_shift -300)
  r67_write_state owner tick "{\"format\":1,\"name\":\"tick\",\"commit\":\"$SV_COMMIT\",\"last_start\":\"2026-01-01T00:00:00Z\",\"last_end\":\"2026-01-01T00:00:01Z\",\"last_exit\":0,\"timeout\":false,\"limit\":30,\"runs\":2,\"failures\":0,\"start_failed\":false,\"missed\":0,\"missed_total\":1,\"missed_policy\":\"coalesce\",\"schedule\":\"every:120\",\"next_run\":\"$past\"}"
  r67_run owner --job tick
  assert_eq 0 "$SV_RUN_RC" "the coalesce policy invocation runs once ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'the coalesce policy starts the child exactly once'
  assert_eq 3 "$(r67_state_field "$state" runs)" 'the coalesced run adds one run'
  assert_eq 3 "$(r67_state_field "$state" missed)" 'the coalesce policy reports the three missed slots'
  assert_eq 4 "$(r67_state_field "$state" missed_total)" 'the coalesce policy accumulates missed slots'
  assert_eq coalesce "$(r67_state_field "$state" missed_policy)" 'the coalesce policy is recorded'
  next_run=$(r67_state_field "$state" next_run)
  r67_iso_gt_now "$next_run" || fail "the coalesce policy next_run is not in the future: $next_run"
  assert_contains 'service tick coalesced 3 missed scheduled runs' "$(<"$SV_ROOT/owner/log.jsonl")" 'the coalesced run is logged'
  status_out=$(r67_status tick)
  assert_eq 3 "$(printf '%s' "$status_out" | sv_jget missed)" 'status reports the coalesced missed slots'
  assert_eq coalesce "$(printf '%s' "$status_out" | sv_jget missed_policy)" 'status reports the coalesce policy'
  assert_eq 3 "$(printf '%s' "$status_out" | sv_jget runs)" 'status reports the coalesced run count'
  assert_eq "$next_run" "$(printf '%s' "$status_out" | sv_jget next_run)" 'status reports the coalesced next run'
  r67_run owner --job tick
  assert_eq 0 "$SV_RUN_RC" 'a duplicate invocation after coalescing exits cleanly'
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'a duplicate invocation does not repeat the coalesced run'
  assert_eq 3 "$(r67_state_field "$state" runs)" 'a duplicate invocation keeps the coalesced run count'
  boot_before=$(sv_launch_count 'bootstrap user/')
  sv_engine_run "$SV_COMMIT" 'tick'
  assert_eq "$boot_before" "$(sv_launch_count 'bootstrap user/')" 'a later login does not load a duplicate job'
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'a later login does not duplicate the coalesced effect'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service tick missed slots" && f["text"]=="3"}.to_s')" 'sync status facts report the coalesced missed slots'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service tick next run" && f["text"]==ARGV[0]}.to_s' "$next_run")" 'sync status facts report the coalesced next run'
}

t_67_3() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf 'effect\n' >> "$SV_T/effect"
sleep 2
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the on-call program'
  r67_manifest_one ask 'on call' owner
  sv_engine_run "$SV_COMMIT" 'ask'
  local first_pid i wait_rc=0 state
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --json ask \
    >"$SV_T/first.out" 2>"$SV_T/first.err" &
  first_pid=$!
  for ((i = 0; i < 200; i++)); do
    [[ -s $SV_T/effect ]] && break
    kill -0 "$first_pid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -s $SV_T/effect ]] || fail 'the first on-call request did not start'
  r67_run owner --json ask
  assert_eq 75 "$SV_RUN_RC" 'a concurrent on-call start is refused busy'
  assert_eq 75 "$(sv_jget runner_exit <"$SV_T/run.out")" 'the busy refusal reports runner exit 75'
  assert_contains 'already running' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["stderr"].to_s' "$SV_T/run.out")" 'the busy refusal names the running service'
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'the refused concurrent start made no effect'
  state=$(r67_state_path owner ask)
  assert_eq 1 "$(r67_state_field "$state" attempts)" 'the refused concurrent start added no attempt'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the active request has a pending state'
  [[ -f $state ]] || fail 'the on-call service state is missing'
  local lock=${state%.json}.lock
  [[ -f $lock ]] || fail 'the on-call service lock is missing'
  assert_eq 600 "$(stat -f '%Lp' "$lock")" 'the on-call service lock is private'
  wait "$first_pid" || wait_rc=$?
  assert_eq 0 "$wait_rc" 'the first on-call request succeeded'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d.values_at("runner_exit", "child_exit") == [0, 0] ? 0 : 1)' "$SV_T/first.out" ||
    fail 'the first on-call request reported success'
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'the concurrent pair made one receiver effect'
  assert_eq 1 "$(r67_state_field "$state" runs)" 'the active request recorded one completed run'
  assert_eq '' "$(r67_state_field "$state" pending.state)" 'the completed request cleared its pending state'
}

t_67_4() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf 'effect\n' >> "$SV_T/effect"
sleep 2
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the always program'
  r67_manifest_one keep always owner
  sv_engine_run "$SV_COMMIT" 'keep'
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.keep.plist boot_before first_pid i wait_rc=0 state
  [[ -f $plist ]] || fail 'the always service plist is missing'
  grep -q '<string>underground.svc.keep</string>' "$plist" || fail 'the always service plist label is missing'
  boot_before=$(sv_launch_count 'bootstrap user/')
  sv_engine_run "$SV_COMMIT" 'keep'
  assert_eq "$boot_before" "$(sv_launch_count 'bootstrap user/')" 'a second apply for login does not bootstrap another runner'
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --job keep \
    >"$SV_T/first.out" 2>"$SV_T/first.err" &
  first_pid=$!
  for ((i = 0; i < 200; i++)); do
    [[ -s $SV_T/effect ]] && break
    kill -0 "$first_pid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -s $SV_T/effect ]] || fail 'the first always runner did not start'
  r67_run owner --job keep
  assert_eq 75 "$SV_RUN_RC" 'a second always runner is refused busy'
  assert_contains 'already running' "$(<"$SV_T/run.err")" 'the second always runner names the running service'
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'the second always runner made no effect'
  wait "$first_pid" || wait_rc=$?
  assert_eq 0 "$wait_rc" 'the first always runner exited normally'
  state=$(r67_state_path owner keep)
  assert_eq 1 "$(r67_state_field "$state" runs)" 'the always service recorded one run'
  assert_eq 1 "$(r67_state_field "$state" attempts)" 'the refused always runner added no attempt'
}

t_67_5() {
  sv_runner_fixture
  r67_start_skill_program
  r67_manifest_one ask 'on call' owner
  sv_engine_run "$SV_COMMIT" 'ask'
  local state status_out
  state=$(r67_state_path owner ask)
  r67_write_state owner ask "{\"format\":1,\"name\":\"ask\",\"commit\":\"$SV_COMMIT\",\"last_start\":\"2026-01-01T00:00:00Z\",\"last_end\":\"2026-01-01T00:00:01Z\",\"last_exit\":0,\"timeout\":false,\"limit\":30,\"runs\":1,\"failures\":0,\"start_failed\":false,\"attempts\":1}"
  r67_crash_runner "$SV_T/crash.out" "$SV_T/crash.err"
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the crash left a pending effect'
  assert_eq "$(r67_state_field "$state" pending.id) $(r67_state_field "$state" pending.generation)" "$(<"$SV_OWNER_HOME/effects.log")" 'the child received the pending action id and generation'
  assert_eq 2 "$(r67_state_field "$state" attempts)" 'the crashed attempt incremented attempts'
  assert_eq '2026-01-01T00:00:01Z' "$(r67_state_field "$state" last_end)" 'the last confirmed result survived the crash'
  status_out=$(r67_status ask)
  assert_eq uncertain "$(printf '%s' "$status_out" | sv_jget pending state)" 'status reports the uncertain effect'
  assert_contains ask "$(printf '%s' "$status_out" | sv_jget pending effect)" 'status names the service effect'
  assert_eq 'reconcile receiver evidence before retrying' "$(printf '%s' "$status_out" | sv_jget pending next)" 'status reports the next action'
  assert_eq 2 "$(printf '%s' "$status_out" | sv_jget attempts)" 'status reports attempts'
  assert_eq 0 "$(printf '%s' "$status_out" | sv_jget last_exit)" 'status reports the last confirmed exit'
  assert_eq '2026-01-01T00:00:01Z' "$(printf '%s' "$status_out" | sv_jget last_end)" 'status reports the last confirmed time'
  assert_eq false "$(printf '%s' "$status_out" | sv_jget completed)" 'status reports no completion for the pending effect'
  assert_eq 'exit 0 at 2026-01-01T00:00:01Z' "$(printf '%s' "$status_out" | sv_jget last_confirmed)" 'status reports the last confirmed result'
  assert_eq 'reconcile receiver evidence before retrying' "$(printf '%s' "$status_out" | sv_jget next_action)" 'status reports the pending next action'
  sv_engine_run "$SV_COMMIT" 'ask'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service ask last confirmed result" && f["text"].include?("exit 0") && f["text"].include?("2026-01-01T00:00:01Z")}.to_s')" 'sync facts report the last confirmed result'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service ask uncertain effect"}.to_s')" 'sync facts report the uncertain effect'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service ask attempts" && f["text"]=="2"}.to_s')" 'sync facts report attempts'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service ask next action" && f["text"].include?("reconcile receiver evidence before retrying")}.to_s')" 'sync facts report the next action'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service ask completion" && f["text"]=="pending"}.to_s')" 'sync facts report no completion'
  r67_run owner --json ask
  assert_eq 76 "$SV_RUN_RC" 'a pending effect refuses a blind retry'
  assert_eq 76 "$(sv_jget runner_exit <"$SV_T/run.out")" 'the uncertain refusal reports runner exit 76'
  assert_contains 'effect uncertain' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["stderr"].to_s' "$SV_T/run.out")" 'the JSON refusal names the uncertain effect'
  r67_run owner ask
  assert_eq 76 "$SV_RUN_RC" 'the plain retry is refused while the effect is uncertain'
  assert_contains 'reconcile receiver evidence before retrying' "$(<"$SV_T/run.err")" 'the uncertain refusal names the reconciliation action'
  assert_eq 1 "$(wc -l <"$SV_OWNER_HOME/effects.log" | tr -d ' ')" 'the refused retry made no receiver effect'
  assert_eq 2 "$(r67_state_field "$state" attempts)" 'the refused retry did not add an attempt'
  r67_run owner --reconcile ask
  assert_eq 76 "$SV_RUN_RC" 'a missing receipt keeps the pending effect'
  r67_run owner --reconcile ask --evidence "$SV_T/outside.log"
  assert_eq 64 "$SV_RUN_RC" 'an arbitrary evidence path is rejected'
  r67_run agent --reconcile ask
  assert_eq 2 "$SV_RUN_RC" 'the agent cannot reconcile an owner service'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the agent refusal kept the pending effect'
  r67_write_receipt owner ask confirmed
  local receipt keep=$SV_T/receipt.keep
  receipt=$(r67_receipt_file owner ask)
  cp "$receipt" "$keep" || fail 'cannot save the receipt'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["service"]="other"; File.write(p, JSON.generate(d)+"\n")' "$receipt"
  chmod 600 "$receipt"
  r67_run owner --reconcile ask
  assert_eq 76 "$SV_RUN_RC" 'a receipt for another service is not proof'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the wrong-service receipt kept pending'
  cp "$keep" "$receipt" || fail 'cannot restore the receipt'
  chmod 600 "$receipt"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["generation"]=d["generation"].to_i+1; File.write(p, JSON.generate(d)+"\n")' "$receipt"
  chmod 600 "$receipt"
  r67_run owner --reconcile ask
  assert_eq 76 "$SV_RUN_RC" 'a receipt for another generation is not proof'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the stale receipt kept pending'
  cp "$keep" "$receipt" || fail 'cannot restore the receipt'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["extra"]="value"; File.write(p, JSON.generate(d)+"\n")' "$receipt"
  chmod 600 "$receipt"
  r67_run owner --reconcile ask
  assert_eq 76 "$SV_RUN_RC" 'an untyped extra receipt field is not proof'
  cp "$keep" "$receipt" || fail 'cannot restore the receipt'
  chmod 644 "$receipt"
  r67_run owner --reconcile ask
  assert_eq 77 "$SV_RUN_RC" 'a group-readable owner receipt is refused'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the untrusted-mode receipt kept pending'
  chmod 600 "$receipt"
  ln "$receipt" "$receipt.link" || fail 'cannot make a hard link to the receipt'
  r67_run owner --reconcile ask
  assert_eq 77 "$SV_RUN_RC" 'a hard-linked receipt is refused'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the hard-linked receipt kept pending'
  rm -f "$receipt.link"
  mv "$receipt" "$receipt.real" || fail 'cannot move the receipt'
  ln -s "$receipt.real" "$receipt" || fail 'cannot make a receipt symlink'
  r67_run owner --reconcile ask
  assert_eq 77 "$SV_RUN_RC" 'a symlinked receipt is refused'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the symlinked receipt kept pending'
  rm -f "$receipt"
  mv "$receipt.real" "$receipt" || fail 'cannot restore the receipt'
  chmod 600 "$receipt"
  r67_run owner --reconcile ask
  assert_eq 0 "$SV_RUN_RC" "the trusted receipt reconciles the pending effect ($(<"$SV_T/run.err"))"
  assert_contains 'service ask: effect confirmed' "$(<"$SV_T/run.out")" 'reconciliation reports the confirmed effect'
  assert_eq 1 "$(wc -l <"$SV_OWNER_HOME/effects.log" | tr -d ' ')" 'reconciliation did not repeat the effect'
  assert_eq '' "$(r67_state_field "$state" pending.state)" 'the confirmed reconciliation cleared pending'
  assert_eq confirmed "$(r67_state_field "$state" last_reconcile)" 'the confirmation outcome is recorded'
  assert_eq 2 "$(r67_state_field "$state" runs)" 'confirmation records the completed run'
  assert_eq 0 "$(r67_state_field "$state" last_exit)" 'confirmation records success'
  assert_eq 2 "$(r67_state_field "$state" attempts)" 'confirmation keeps the attempt count'
  status_out=$(r67_status ask)
  assert_eq true "$(printf '%s' "$status_out" | sv_jget completed)" 'status reports completion after confirmation'
  assert_eq '' "$(printf '%s' "$status_out" | sv_jget pending state)" 'status clears the pending effect'
  assert_eq 2 "$(printf '%s' "$status_out" | sv_jget runs)" 'status shows the confirmed run'
}

t_67_6() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf 'start\n' >> "$SV_T/starts"
if [ -f "$SV_T/sleep" ]; then
   printf '%s\n' "\$\$" > "$SV_T/child.pid"
   : > "$SV_T/started"
   exec sleep 30
 fi
printf '%s\n' "\$UG_RUN_ACTION" >> "$SV_OWNER_HOME/effects.log"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the absent-effect program'
  r67_manifest_one ask 'on call' owner
  sv_engine_run "$SV_COMMIT" 'ask'
  local state status_out
  state=$(r67_state_path owner ask)
  : >"$SV_T/sleep"
  r67_crash_runner "$SV_T/crash.out" "$SV_T/crash.err"
  rm -f "$SV_T/sleep"
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the crash left a pending effect'
  assert_eq 1 "$(r67_state_field "$state" attempts)" 'the crashed attempt was counted once'
  status_out=$(r67_status ask)
  assert_eq uncertain "$(printf '%s' "$status_out" | sv_jget pending state)" 'status reports the uncertain effect'
  assert_eq false "$(printf '%s' "$status_out" | sv_jget completed)" 'status reports no completion before reconciliation'
  r67_run owner --json ask
  assert_eq 76 "$SV_RUN_RC" 'the pending effect refuses a blind retry before proof'
  assert_eq 1 "$(wc -l <"$SV_T/starts" | tr -d ' ')" 'the refused retry started no child'
  [[ ! -e $SV_OWNER_HOME/effects.log ]] || fail 'the crashed attempt wrote receiver evidence'
  r67_run owner --reconcile ask
  assert_eq 76 "$SV_RUN_RC" 'a missing receipt does not prove absence'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'missing receipt kept the pending effect'
  r67_write_receipt owner ask absent
  r67_run owner --reconcile ask
  assert_eq 0 "$SV_RUN_RC" "the absent receipt unlocks a retry ($(<"$SV_T/run.err"))"
  assert_contains 'service ask: effect absent' "$(<"$SV_T/run.out")" 'reconciliation reports the proved absence'
  assert_eq '' "$(r67_state_field "$state" pending.state)" 'proved absence cleared pending'
  assert_eq absent "$(r67_state_field "$state" last_reconcile)" 'the absence outcome is recorded'
  assert_eq 0 "$(r67_state_field "$state" runs)" 'proved absence did not invent a completed run'
  r67_run owner --json ask
  assert_eq 0 "$SV_RUN_RC" "the retry after proving absence succeeds ($(<"$SV_T/run.err"))"
  assert_eq 2 "$(wc -l <"$SV_T/starts" | tr -d ' ')" 'the retry after proven absence started one new child'
  assert_eq 1 "$(wc -l <"$SV_OWNER_HOME/effects.log" | tr -d ' ')" 'the retry recorded one receiver effect'
  assert_eq 1 "$(r67_state_field "$state" runs)" 'the retry recorded one completed run'
  assert_eq '' "$(r67_state_field "$state" pending.state)" 'the retry cleared pending'
  status_out=$(r67_status ask)
  assert_eq true "$(printf '%s' "$status_out" | sv_jget completed)" 'status reports completion after the retry'
}

t_67_7() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/off" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/off.starts"
exit 0
SH
  cat >"$SV_STORE/$SV_COMMIT/bin/boom" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/boom.starts"
exit 1
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/off" "$SV_STORE/$SV_COMMIT/bin/boom" || fail 'cannot protect the crash-loop programs'
  local off_json boom_json
  off_json=$(r67_service_json off always owner '' bin/off)
  boom_json=$(r67_service_json boom always owner '' bin/boom)
  sv_manifest "$SV_COMMIT" "$(/usr/bin/ruby -rjson -e 'a, b = ARGV.map { |x| JSON.parse(x) }; a["services"] += b["services"]; puts JSON.generate(a)' "$off_json" "$boom_json")"
  sv_engine_run "$SV_COMMIT" 'boom'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); s=d["services"].find{|x| x["name"]=="off"}; exit(s && s["enabled"]==false ? 0 : 1)' "$SV_STORE/services.json" ||
    fail 'the disabled service is not marked disabled in the runtime manifest'
  assert_eq off "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["states"]["off"]["state"]')" 'the disabled service is off in status'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.off.plist ]] || fail 'the disabled service has a plist'
  r67_run owner --job off
  assert_eq 2 "$SV_RUN_RC" 'the disabled service is refused'
  assert_contains 'is off' "$(<"$SV_T/run.err")" 'the disabled refusal names the off state'
  [[ ! -e $SV_T/off.starts ]] || fail 'the disabled service started a process'
  local state
  state=$(r67_state_path owner boom)
  r67_run owner --job boom
  assert_eq 1 "$SV_RUN_RC" 'the first crash exits with the child code'
  assert_eq 1 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the first failing attempt started once'
  assert_eq 1 "$(r67_state_field "$state" failures)" 'the first failure is counted'
  assert_eq 1 "$(r67_state_field "$state" rapid_exits)" 'the first rapid exit is counted'
  assert_eq '' "$(r67_state_field "$state" pending.state)" 'the supervised always service has no action pending'
  [[ -n $(r67_state_field "$state" restart_after) ]] || fail 'the first failure recorded no backoff'
  r67_run owner --job boom
  assert_eq 75 "$SV_RUN_RC" 'a start during backoff is refused busy'
  assert_contains 'waiting to retry' "$(<"$SV_T/run.err")" 'the backoff refusal names the wait'
  assert_eq 1 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the backoff refusal starts no child'
  r67_clear_backoff "$state"
  r67_run owner --job boom
  assert_eq 1 "$SV_RUN_RC" 'the second crash exits with the child code'
  assert_eq 2 "$(r67_state_field "$state" failures)" 'the second failure is counted'
  assert_eq 2 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the second failing attempt started once'
  r67_clear_backoff "$state"
  r67_run owner --job boom
  assert_eq 1 "$SV_RUN_RC" 'the third crash exits with the child code'
  assert_eq 3 "$(r67_state_field "$state" failures)" 'the third failure is counted'
  assert_eq true "$(r67_state_field "$state" crash_loop)" 'the third failure stopped the crash loop'
  assert_eq true "$(r67_state_field "$state" unready)" 'the stopped service is unready'
  assert_eq 'service exited immediately after each start (exit 1)' "$(r67_state_field "$state" cause)" 'the crash cause is recorded'
  assert_eq '' "$(r67_state_field "$state" restart_after)" 'the stopped crash loop has no backoff'
  assert_eq 3 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the crash loop made bounded attempts'
  r67_run owner --job boom
  assert_eq 77 "$SV_RUN_RC" 'the stopped crash loop refuses further starts'
  assert_contains 'crash loop: restarts stopped' "$(<"$SV_T/run.err")" 'the stopped refusal names the crash loop'
  assert_contains 'stop restarting, inspect the crash cause and repair before retrying' "$(<"$SV_T/run.err")" 'the stopped refusal gives the repair action'
  assert_eq 3 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the stopped crash loop started no further child'
  assert_eq 3 "$(r67_state_field "$state" attempts)" 'the refused start added no attempt'
  local status_out
  status_out=$(r67_status boom)
  assert_eq true "$(printf '%s' "$status_out" | sv_jget unready)" 'status reports unready'
  assert_eq true "$(printf '%s' "$status_out" | sv_jget crash_loop)" 'status reports the crash loop'
  assert_eq 'service exited immediately after each start (exit 1)' "$(printf '%s' "$status_out" | sv_jget cause)" 'status reports the crash cause'
  assert_eq 3 "$(printf '%s' "$status_out" | sv_jget rapid_exits)" 'status reports the rapid exit count'
  assert_eq 'stop restarting, inspect the crash cause and repair before retrying' "$(printf '%s' "$status_out" | sv_jget next_action)" 'status reports the crash-loop next action'
  sv_engine_run "$SV_COMMIT" 'boom'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|x| x["id"]=="service:boom" && x["text"].include?("crash loop: restarts stopped")}.to_s')" 'sync reports the stopped crash loop'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service boom unready" && f["text"].include?("exit 1")}.to_s')" 'sync status facts report unready and the cause'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); s=d["services"].find{|x| x["name"]=="off"}; exit(s && s["enabled"]==false ? 0 : 1)' "$SV_STORE/services.json" ||
    fail 'the disabled service stayed disabled after the crash loop'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["commit"]=ARGV[1]; File.write(p, JSON.generate(d)+"\n")' "$state" "$SV_COMMIT2"
  chmod 600 "$state"
  r67_run owner --job boom
  assert_eq 77 "$SV_RUN_RC" 'an unrelated commit does not reset the crash guard'
  assert_eq 3 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the unrelated commit started no child'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); s=d["services"].find{|x| x["name"]=="boom"}; s["definition_digest"]=ARGV[1]; File.write(p, JSON.generate(d)+"\n")' "$SV_STORE/services.json" "$(printf 'b%.0s' {1..64})"
  chmod 600 "$SV_STORE/services.json"
  r67_run owner --job boom
  assert_eq 1 "$SV_RUN_RC" 'a changed service definition clears the crash guard once'
  assert_eq 4 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'the changed definition allowed one new attempt'
  assert_eq '' "$(r67_state_field "$state" crash_loop)" 'the changed definition cleared the crash loop'
  assert_eq 4 "$(r67_state_field "$state" attempts)" 'the changed definition attempt is counted'
}

t_67_8() {
  sv_runner_fixture
  local bin=$SV_STORE/$SV_COMMIT/bin hour minute when ats atc atn early now_sec now_hour now_minute now_when
  r67_make_bin
  for prog in early ats atc atn; do
    cat >"$bin/$prog" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/$prog"
exit 0
SH
  done
  chmod 555 "$bin/early" "$bin/ats" "$bin/atc" "$bin/atn" || fail 'cannot protect the schedule programs'
  now_sec=$(/usr/bin/ruby -rtime -e 'print Time.now.sec')
  # The atn run comes after many steps; under a loaded Mac run they can take 20 s or more.
  if (( now_sec >= 20 )); then sleep $((61 - now_sec)); fi
  read -r hour minute < <(/usr/bin/ruby -rtime -e 't = Time.now - 7200; printf("%d %d\n", t.hour, t.min)')
  read -r now_hour now_minute < <(/usr/bin/ruby -rtime -e 't = Time.now; printf("%d %d\n", t.hour, t.min)')
  when=$(printf 'at %02d:%02d' "$hour" "$minute")
  now_when=$(printf 'at %02d:%02d' "$now_hour" "$now_minute")
  early=$(r67_service_json early 'every 120s' owner skip bin/early)
  ats=$(r67_service_json ats "$when" owner skip bin/ats | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["calendar"]=[ARGV[0].to_i,ARGV[1].to_i]; puts JSON.generate(d)' "$hour" "$minute")
  atc=$(r67_service_json atc "$when" owner coalesce bin/atc | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["calendar"]=[ARGV[0].to_i,ARGV[1].to_i]; puts JSON.generate(d)' "$hour" "$minute")
  atn=$(r67_service_json atn "$now_when" owner coalesce bin/atn | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["calendar"]=[ARGV[0].to_i,ARGV[1].to_i]; puts JSON.generate(d)' "$now_hour" "$now_minute")
  sv_manifest "$SV_COMMIT" "$(/usr/bin/ruby -rjson -e 'docs=ARGV.map{|x| JSON.parse(x)}; doc=docs[0]; doc["services"]=docs.map{|d| d["services"][0]}; puts JSON.generate(doc)' "$early" "$ats" "$atc" "$atn")"
  sv_engine_run "$SV_COMMIT" 'early,ats,atc,atn'
  local early_state next_before ats_state atc_state atn_state past at_early
  early_state=$(r67_state_path owner early)
  ats_state=$(r67_state_path owner ats)
  atc_state=$(r67_state_path owner atc)
  atn_state=$(r67_state_path owner atn)
  r67_run owner --job early
  assert_eq 0 "$SV_RUN_RC" "the first scheduled tick runs ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/early" | tr -d ' ')" 'the first scheduled tick ran once'
  next_before=$(r67_state_field "$early_state" next_run)
  r67_run owner --job early
  assert_eq 0 "$SV_RUN_RC" 'an early launch before next_run exits cleanly'
  assert_eq 1 "$(wc -l <"$SV_T/early" | tr -d ' ')" 'an early launch before next_run starts no child'
  assert_eq 1 "$(r67_state_field "$early_state" runs)" 'an early launch keeps the run count'
  assert_eq "$next_before" "$(r67_state_field "$early_state" next_run)" 'an early launch keeps next_run'
  past=$(r67_iso_shift -1)
  r67_state_update "$early_state" 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["next_run"]=ARGV[1]; File.write(p, JSON.generate(d)+"\n")' "$past"
  r67_run owner --job early
  assert_eq 0 "$SV_RUN_RC" 'the due scheduled tick runs'
  assert_eq 2 "$(wc -l <"$SV_T/early" | tr -d ' ')" 'the due tick ran once more'
  assert_eq 2 "$(r67_state_field "$early_state" runs)" 'the due tick adds one run'
  r67_run owner --job ats
  assert_eq 0 "$SV_RUN_RC" "the first at skip invocation outside its minute exits cleanly ($(<"$SV_T/run.err"))"
  [[ ! -e $SV_T/ats ]] || fail 'the first at skip invocation ran outside its minute'
  assert_eq 0 "$(r67_state_field "$ats_state" missed)" 'the first at skip invocation invented no miss'
  assert_eq 0 "$(r67_state_field "$ats_state" missed_total)" 'the first at skip invocation invented no missed total'
  assert_eq skip "$(r67_state_field "$ats_state" missed_policy)" 'the at skip policy is recorded'
  assert_eq '' "$(r67_state_field "$ats_state" runs)" 'the at skip policy recorded no run'
  r67_iso_gt_now "$(r67_state_field "$ats_state" next_run)" || fail 'the at skip policy next_run is not future'
  at_early=$(r67_iso_shift 30)
  r67_state_update "$ats_state" 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["next_run"]=ARGV[1]; File.write(p, JSON.generate(d)+"\n")' "$at_early"
  r67_run owner --job ats
  assert_eq 0 "$SV_RUN_RC" 'a calendar invocation before next_run exits cleanly'
  [[ ! -e $SV_T/ats ]] || fail 'a calendar action advanced early'
  assert_eq "$at_early" "$(r67_state_field "$ats_state" next_run)" 'an early calendar invocation keeps next_run'
  r67_run owner --job atc
  assert_eq 0 "$SV_RUN_RC" "the first at coalesce invocation outside its minute exits cleanly ($(<"$SV_T/run.err"))"
  [[ ! -e $SV_T/atc ]] || fail 'the first at coalesce invocation ran outside its minute'
  assert_eq 0 "$(r67_state_field "$atc_state" missed)" 'the first at coalesce invocation invented no miss'
  assert_eq 0 "$(r67_state_field "$atc_state" missed_total)" 'the first at coalesce invocation invented no missed total'
  assert_eq coalesce "$(r67_state_field "$atc_state" missed_policy)" 'the at coalesce policy is recorded'
  assert_eq '' "$(r67_state_field "$atc_state" runs)" 'the at coalesce policy recorded no run'
  r67_iso_gt_now "$(r67_state_field "$atc_state" next_run)" || fail 'the at coalesce policy next_run is not future'
  r67_run owner --job atc
  assert_eq 0 "$SV_RUN_RC" 'a duplicate first at coalesce invocation exits cleanly'
  [[ ! -e $SV_T/atc ]] || fail 'a duplicate first at coalesce invocation ran'
  r67_run owner --job atn
  assert_eq 0 "$SV_RUN_RC" "the first at invocation inside its minute runs ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/atn" | tr -d ' ')" 'the first at invocation inside its minute ran once'
  assert_eq 1 "$(r67_state_field "$atn_state" runs)" 'the inside-minute at invocation recorded one run'
  assert_eq 0 "$(r67_state_field "$atn_state" missed)" 'the inside-minute at invocation invented no miss'
  r67_iso_gt_now "$(r67_state_field "$atn_state" next_run)" || fail 'the inside-minute at next_run is not future'
  r67_run owner --job atn
  assert_eq 0 "$SV_RUN_RC" 'a duplicate inside-minute at invocation exits cleanly'
  assert_eq 1 "$(wc -l <"$SV_T/atn" | tr -d ' ')" 'a duplicate inside-minute at invocation does not rerun'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); s=d["services"].find{|x| x["name"]=="early"}; s["interval"]=3600; s["when"]="every 3600s"; File.write(p, JSON.generate(d)+"\n")' "$SV_STORE/services.json"
  chmod 600 "$SV_STORE/services.json"
  past=$(r67_iso_shift -500)
  r67_state_update "$early_state" 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["next_run"]=ARGV[1]; File.write(p, JSON.generate(d)+"\n")' "$past"
  r67_run owner --job early
  assert_eq 0 "$SV_RUN_RC" "the changed schedule first tick runs ($(<"$SV_T/run.err"))"
  assert_eq 3 "$(wc -l <"$SV_T/early" | tr -d ' ')" 'the changed schedule did not use stale next_run'
  assert_eq 3 "$(r67_state_field "$early_state" runs)" 'the changed schedule counted its first run'
  r67_iso_gt_now "$(r67_state_field "$early_state" next_run)" || fail 'the changed schedule next_run is not future'
}

t_67_9() {
  sv_runner_fixture
  local bin=$SV_STORE/$SV_COMMIT/bin slow sig warden
  r67_make_bin
  cat >"$bin/slow" <<SH
#!/bin/sh
if [ -f "$SV_T/slow_sleep" ]; then
  printf 'slow-effect\n' >> "$SV_T/effects"
  exec sleep 30
fi
exit 0
SH
  cat >"$bin/sig" <<SH
#!/bin/sh
printf 'sig-effect\n' >> "$SV_T/effects"
kill -TERM \$\$
SH
  cat >"$bin/warden" <<SH
#!/bin/sh
if [ -f "$SV_T/warden_sleep" ]; then
  printf '%s\n' "\$\$" > "$SV_T/warden.pid"
  : > "$SV_T/warden.started"
  exec sleep 30
fi
exit 0
SH
  chmod 555 "$bin/slow" "$bin/sig" "$bin/warden" || fail 'cannot protect the timeout programs'
  local slow_json sig_json warden_json
  slow_json=$(r67_service_json slow 'on call' owner '' bin/slow | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["limit"]=1; puts JSON.generate(d)')
  sig_json=$(r67_service_json sig 'on call' owner '' bin/sig)
  warden_json=$(r67_service_json warden always owner '' bin/warden)
  sv_manifest "$SV_COMMIT" "$(/usr/bin/ruby -rjson -e 'docs=ARGV.map{|x| JSON.parse(x)}; doc=docs[0]; doc["services"]=docs.map{|d| d["services"][0]}; puts JSON.generate(doc)' "$slow_json" "$sig_json" "$warden_json")"
  sv_engine_run "$SV_COMMIT" 'slow,sig,warden'
  local slow_state sig_state warden_state
  slow_state=$(r67_state_path owner slow)
  sig_state=$(r67_state_path owner sig)
  warden_state=$(r67_state_path owner warden)
  : >"$SV_T/slow_sleep"
  r67_run owner --json slow
  assert_eq 124 "$SV_RUN_RC" 'the side-effecting timeout exits 124'
  assert_eq timeout "$(r67_state_field "$slow_state" pending.reason)" 'the timeout leaves a pending side effect'
  assert_eq 124 "$(r67_state_field "$slow_state" pending.exit)" 'the timeout pending records the exit'
  assert_eq 1 "$(r67_state_field "$slow_state" runs)" 'the timeout counts one attempt'
  assert_eq '' "$(r67_state_field "$slow_state" last_exit)" 'the timeout does not confirm a result'
  assert_eq 1 "$(wc -l <"$SV_T/effects" | tr -d ' ')" 'the timeout preserved the pre-timeout effect'
  r67_run owner --json slow
  assert_eq 76 "$SV_RUN_RC" 'a timed-out side effect blocks a blind repeat'
  assert_eq 1 "$(r67_state_field "$slow_state" runs)" 'the blocked timeout repeat added no run'
  assert_eq 1 "$(wc -l <"$SV_T/effects" | tr -d ' ')" 'the blocked timeout repeat made no effect'
  r67_write_receipt owner slow confirmed
  r67_run owner --reconcile slow
  assert_eq 0 "$SV_RUN_RC" 'the timeout confirmation receipt reconciles'
  assert_eq '' "$(r67_state_field "$slow_state" pending.state)" 'the timeout receipt cleared pending'
  assert_eq 0 "$(r67_state_field "$slow_state" last_exit)" 'the timeout receipt confirms success'
  assert_eq 1 "$(r67_state_field "$slow_state" runs)" 'the timeout receipt does not double count the run'
  r67_run owner --json sig
  assert_eq 0 "$SV_RUN_RC" 'a signaled side effect returns the json runner result'
  assert_eq 143 "$(sv_jget child_exit <"$SV_T/run.out")" 'the signaled child exit is 143'
  assert_eq signal "$(r67_state_field "$sig_state" pending.reason)" 'the signal leaves a pending side effect'
  assert_eq 143 "$(r67_state_field "$sig_state" pending.exit)" 'the signal pending records the exit'
  assert_eq '' "$(r67_state_field "$sig_state" last_exit)" 'the signal does not confirm a result'
  r67_run owner --json sig
  assert_eq 76 "$SV_RUN_RC" 'a signaled side effect blocks a blind repeat'
  r67_write_receipt owner sig absent
  r67_run owner --reconcile sig
  assert_eq 0 "$SV_RUN_RC" 'the signal absence receipt reconciles'
  assert_eq absent "$(r67_state_field "$sig_state" last_reconcile)" 'the signal absence is recorded'
  : >"$SV_T/warden_sleep"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --job warden \
    >"$SV_T/warden.out" 2>"$SV_T/warden.err" &
  local wpid=$! child_pid i
  for ((i = 0; i < 200; i++)); do
    [[ -e $SV_T/warden.started ]] && break
    kill -0 "$wpid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -e $SV_T/warden.started ]] || fail 'the supervised always service did not start'
  child_pid=$(<"$SV_T/warden.pid")
  kill -KILL "$wpid" 2>/dev/null || true
  wait "$wpid" 2>/dev/null || true
  kill -KILL "$child_pid" 2>/dev/null || true
  assert_eq '' "$(r67_state_field "$warden_state" pending.state)" 'the supervised always crash leaves no action pending'
  rm -f "$SV_T/warden_sleep"
  chmod 755 "$bin/warden" || fail 'cannot reopen the repaired supervisor program'
  cat >"$bin/warden" <<'SH'
#!/bin/sh
exit 0
SH
  chmod 555 "$bin/warden" || fail 'cannot protect the repaired supervisor program'
  r67_run owner --job warden
  assert_eq 0 "$SV_RUN_RC" "the supervised always service restarts without action reconciliation ($(<"$SV_T/run.err"))"
  assert_eq 2 "$(r67_state_field "$warden_state" attempts)" 'the supervised restart counted its second attempt'
  assert_eq '' "$(r67_state_field "$warden_state" pending.state)" 'the supervised restart has no action pending'
}

t_67_10() {
  sv_runner_fixture
  local bin_dir=$SV_ROOT/tools/demo/1.0/bin
  local state_root=$SV_AGENT_HOME/.local/state/ug-data/demo/sessions
  mkdir -p "$bin_dir" "$state_root" || fail 'cannot make the agent tool fixture'
  chmod 755 "$SV_ROOT/tools" "$SV_ROOT/tools/demo" "$SV_ROOT/tools/demo/1.0" "$bin_dir" \
    "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" "$SV_AGENT_HOME/.local/state/ug-data" \
    "$SV_AGENT_HOME/.local/state/ug-data/demo" || fail 'cannot open the agent tool folders'
  chmod 700 "$state_root" || fail 'cannot protect the agent state folder'
  ln -s 1.0 "$SV_ROOT/tools/demo/current" || fail 'cannot select the agent tool version'
  cat >"$bin_dir/run" <<'SH'
#!/bin/sh
printf '%s %s\n' "$UG_RUN_ACTION" "$UG_RUN_GENERATION" >> "$HOME/effects.log"
printf '%s\n' "$$" > "$HOME/child.pid"
: > "$HOME/started"
exec sleep 30
SH
  chmod 555 "$bin_dir/run" || fail 'cannot protect the agent side-effecting program'
  r67_manifest_one ask 'on call' agent
  /usr/bin/ruby -rjson -e '
    path = ARGV[0]
    d = JSON.parse(File.read(path))
    d["services"][0]["run"] = ["tool:demo/bin/run"]
    d["writable"] = { "state" => [".local/state/ug-data/demo/sessions"], "cache" => [], "writes" => [] }
    d["protected"] = []
    File.write(path, JSON.generate(d) + "\n")
  ' "$SV_DATA/services/$SV_COMMIT.json" || fail 'cannot add the agent writable layout'
  chmod 600 "$SV_DATA/services/$SV_COMMIT.json"
  sv_engine_run "$SV_COMMIT" 'ask'
  local state receipt real_dir effects=$state_root/effects.log
  state=$(r67_state_path agent ask)
  r67_crash_runner "$SV_T/crash.out" "$SV_T/crash.err" "$state_root/started" "$state_root/child.pid" agent
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the agent crash left a pending effect'
  /usr/bin/ruby -rjson -e '
    state = JSON.parse(File.read(ARGV[0]))
    p = state.fetch("pending")
    receipt = { "format" => 1, "service" => "ask", "action" => p["id"],
                "generation" => p["generation"], "outcome" => "confirmed" }
    File.write(ARGV[1], JSON.generate(receipt) + "\n")
  ' "$state" "$SV_AGENT_HOME/ask.receipt.json" || fail 'cannot write the agent-home receipt'
  chmod 600 "$SV_AGENT_HOME/ask.receipt.json"
  r67_run agent --reconcile ask
  assert_eq 76 "$SV_RUN_RC" 'a receipt in the agent home is not trusted'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the agent-home receipt kept pending'
  real_dir=$SV_T/receipts-real
  mkdir -p "$real_dir" || fail 'cannot make the real receipt folder'
  cp "$SV_AGENT_HOME/ask.receipt.json" "$real_dir/ask.receipt.json" || fail 'cannot place the fixed receipt'
  chmod 755 "$real_dir"
  chmod 644 "$real_dir/ask.receipt.json"
  ln -s "$real_dir" "$SV_STORE/receipts" || fail 'cannot make the receipt folder symlink'
  r67_run agent --reconcile ask
  assert_eq 77 "$SV_RUN_RC" 'a symlinked receipt folder is refused'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the symlinked receipt folder kept pending'
  rm -f "$SV_STORE/receipts"
  mkdir -p "$SV_STORE/receipts" || fail 'cannot make the agent receipt folder'
  chmod 777 "$SV_STORE/receipts" || fail 'cannot open the agent receipt folder'
  receipt=$SV_STORE/receipts/ask.receipt.json
  cp "$real_dir/ask.receipt.json" "$receipt" || fail 'cannot place the agent receipt'
  chmod 644 "$receipt"
  r67_run agent --reconcile ask
  assert_eq 77 "$SV_RUN_RC" 'a writable receipt folder is refused'
  assert_eq uncertain "$(r67_state_field "$state" pending.state)" 'the writable receipt folder kept pending'
  chmod 755 "$SV_STORE/receipts"
  r67_run agent --reconcile ask
  assert_eq 0 "$SV_RUN_RC" "the fixed agent receipt reconciles ($(<"$SV_T/run.err"))"
  assert_eq confirmed "$(r67_state_field "$state" last_reconcile)" 'the agent confirmation is recorded'
  assert_eq '' "$(r67_state_field "$state" pending.state)" 'the agent confirmation cleared pending'
  assert_eq 1 "$(wc -l <"$effects" | tr -d ' ')" 'the agent confirmation did not repeat the effect'
}

t_67_11() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/gate" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/gate.effect"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/gate" || fail 'cannot protect the pending-check program'
  r67_manifest_one gate always owner '' bin/gate
  sv_engine_run "$SV_COMMIT" 'gate'
  local state
  state=$(r67_state_path owner gate)
  r67_write_state owner gate "{\"format\":1,\"name\":\"gate\",\"commit\":\"$SV_COMMIT\",\"runs\":0,\"failures\":0,\"attempts\":0,\"pending\":{\"state\":\"uncertain\",\"id\":\"stale\",\"generation\":1}}"
  r67_run owner --job gate
  assert_eq 76 "$SV_RUN_RC" 'a stale pending record refuses an always declaration'
  assert_contains 'effect uncertain' "$(<"$SV_T/run.err")" 'the stale always refusal names the uncertain effect'
  [[ ! -e $SV_T/gate.effect ]] || fail 'the stale pending refusal started no child'
  r67_write_state owner gate "{\"format\":1,\"name\":\"gate\",\"commit\":\"$SV_COMMIT\",\"runs\":0,\"failures\":0,\"attempts\":0,\"pending\":\"broken\"}"
  r67_run owner --job gate
  assert_eq 76 "$SV_RUN_RC" 'a non-object pending value is refused closed'
  [[ ! -e $SV_T/gate.effect ]] || fail 'the non-object pending refusal started no child'
  assert_eq broken "$(r67_state_field "$state" pending)" 'the refused non-object pending record stays untouched'
}

t_67_12() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/run" <<SH
#!/bin/sh
printf '%s %s\n' "\$UG_RUN_ACTION" "\$UG_RUN_GENERATION" > "$SV_T/env.out"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/run" || fail 'cannot protect the environment program'
  r67_manifest_one envcall 'on call' owner
  sv_engine_run "$SV_COMMIT" 'envcall'
  r67_run owner envcall
  assert_eq 0 "$SV_RUN_RC" "the environment child exits 0 ($(<"$SV_T/run.err"))"
  local line action generation
  line=$(<"$SV_T/env.out")
  action=${line%% *}
  generation=${line##* }
  [[ $action =~ ^[0-9a-f]{32}$ ]] || fail "the child action id is not a random 32-hex value: $line"
  assert_eq 1 "$generation" 'the child receives the pending generation'
  assert_eq 1 "$(r67_state_field "$(r67_state_path owner envcall)" generation)" 'the state records the same generation'
}

t_67_13() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/gate" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/gate.effect"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/gate" || fail 'cannot protect the guard-check program'
  r67_manifest_one gate always owner '' bin/gate
  sv_engine_run "$SV_COMMIT" 'gate'
  local state
  state=$(r67_state_path owner gate)
  export SV_GUARD_FAIL=1
  r67_run owner --job gate
  assert_eq 77 "$SV_RUN_RC" 'the guard refusal stops a scheduled start'
  assert_eq true "$(r67_state_field "$state" start_failed)" 'a guard refusal records start_failed'
  [[ ! -e $SV_T/gate.effect ]] || fail 'the guard refusal started a child'
  r67_state_update "$state" 'd=JSON.parse(File.read(ARGV[0])); d["pending"]={"state"=>"uncertain","id"=>"stale","generation"=>1}; File.write(ARGV[0], JSON.generate(d)+"\n")'
  r67_run owner --job gate
  assert_eq 76 "$SV_RUN_RC" 'stale pending wins over the guard refusal'
  assert_eq stale "$(r67_state_field "$state" pending.id)" 'the refusal preserves the pending id'
  assert_eq 1 "$(r67_state_field "$state" pending.generation)" 'the refusal preserves the pending generation'
  unset SV_GUARD_FAIL
}

t_67_14() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/tick" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/tick.effect"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/tick" || fail 'cannot protect the periodic program'
  r67_manifest_one tick 'every 120s' owner skip bin/tick
  sv_engine_run "$SV_COMMIT" 'tick'
  local state next
  state=$(r67_state_path owner tick)
  next=$(r67_iso_shift 60)
  r67_write_state owner tick "{\"format\":1,\"name\":\"tick\",\"commit\":\"$SV_COMMIT\",\"runs\":2,\"failures\":0,\"start_failed\":false,\"missed\":3,\"missed_total\":4,\"missed_policy\":\"skip\",\"schedule\":\"every:120\",\"next_run\":\"$next\"}"
  sv_engine_run "$SV_COMMIT" 'tick'
  assert_eq every:120 "$(r67_state_field "$state" schedule)" 'a reload keeps the schedule baseline'
  assert_eq "$next" "$(r67_state_field "$state" next_run)" 'a reload keeps next_run'
  r67_state_update "$state" 'd=JSON.parse(File.read(ARGV[0])); d["pending"]={"state"=>"uncertain","id"=>"keep","generation"=>2}; File.write(ARGV[0], JSON.generate(d)+"\n")'
  sv_engine_run "$SV_COMMIT" ''
  assert_eq '' "$(r67_state_field "$state" schedule)" 'switching off clears the schedule signature'
  assert_eq '' "$(r67_state_field "$state" next_run)" 'switching off clears next_run'
  assert_eq '' "$(r67_state_field "$state" missed)" 'switching off clears missed'
  assert_eq '' "$(r67_state_field "$state" missed_total)" 'switching off clears missed_total'
  assert_eq '' "$(r67_state_field "$state" missed_policy)" 'switching off clears missed_policy'
  assert_eq keep "$(r67_state_field "$state" pending.id)" 'switching off keeps the pending effect'
  r67_state_update "$state" 'd=JSON.parse(File.read(ARGV[0])); d.delete("pending"); File.write(ARGV[0], JSON.generate(d)+"\n")'
  sv_engine_run "$SV_COMMIT" 'tick'
  r67_run owner --job tick
  assert_eq 0 "$SV_RUN_RC" "the re-enabled periodic service runs freshly ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/tick.effect" | tr -d ' ')" 'the re-enabled periodic run started the child'
  assert_eq 3 "$(r67_state_field "$state" runs)" 'the re-enabled periodic run counted one fresh run'
  r67_iso_gt_now "$(r67_state_field "$state" next_run)" || fail 'the re-enabled periodic next_run is not future'
}

t_67_15() {
  sv_runner_fixture
  r67_make_bin
  cat >"$SV_STORE/$SV_COMMIT/bin/fast" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/fast.effect"
exit 0
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/fast" || fail 'cannot protect the fast program'
  r67_manifest_one fast 'every 1s' owner skip bin/fast
  sv_engine_run "$SV_COMMIT" 'fast'
  local state now_sec
  state=$(r67_state_path owner fast)
  now_sec=$(r67_iso_shift 0)
  r67_write_state owner fast "{\"format\":1,\"name\":\"fast\",\"commit\":\"$SV_COMMIT\",\"runs\":0,\"failures\":0,\"start_failed\":false,\"missed\":0,\"missed_total\":0,\"missed_policy\":\"skip\",\"schedule\":\"every:1\",\"next_run\":\"$now_sec\"}"
  /usr/bin/ruby -rtime -e '
    loop do
      usec = Time.now.usec
      break if usec >= 280_000 && usec <= 300_000
      sleep 0.01
    end
  '
  r67_run owner --job fast
  assert_eq 0 "$SV_RUN_RC" "the fractional short tick exits cleanly ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/fast.effect" | tr -d ' ')" 'the fractional short tick started the child'
  assert_eq 1 "$(r67_state_field "$state" runs)" 'the fractional short tick counted one run'
}

t_67_16() {
  sv_runner_fixture
  r67_make_bin
  local hour minute past when atskip_json atcoal_json
  for prog in atskip atcoal; do
    cat >"$SV_STORE/$SV_COMMIT/bin/$prog" <<SH
#!/bin/sh
printf 'ran\n' >> "$SV_T/$prog.effect"
exit 0
SH
  done
  chmod 555 "$SV_STORE/$SV_COMMIT/bin/atskip" "$SV_STORE/$SV_COMMIT/bin/atcoal" || fail 'cannot protect the boot-at programs'
  read -r hour minute past <<<"$(/usr/bin/ruby -rtime -e 't=Time.now-7200; c=Time.local(t.year,t.month,t.day,t.hour,t.min,0); print "#{t.hour} #{t.min} #{c.utc.strftime("%Y-%m-%dT%H:%M:%SZ")}"')"
  when=$(printf 'at %02d:%02d' "$hour" "$minute")
  atskip_json=$(r67_service_json atskip "$when" owner skip bin/atskip | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["calendar"]=[ARGV[0].to_i,ARGV[1].to_i]; puts JSON.generate(d)' "$hour" "$minute")
  atcoal_json=$(r67_service_json atcoal "$when" owner coalesce bin/atcoal | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["calendar"]=[ARGV[0].to_i,ARGV[1].to_i]; puts JSON.generate(d)' "$hour" "$minute")
  sv_manifest "$SV_COMMIT" "$(/usr/bin/ruby -rjson -e 'docs=ARGV.map{|x| JSON.parse(x)}; doc=docs[0]; doc["services"]=docs.map{|d| d["services"][0]}; puts JSON.generate(doc)' "$atskip_json" "$atcoal_json")"
  sv_engine_run "$SV_COMMIT" 'atskip,atcoal'
  local plist
  for plist in "$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.atskip.plist" \
                "$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.atcoal.plist"; do
    awk '/<key>RunAtLoad<\/key>/ { getline; gsub(/[[:space:]]/, "", $0); ok = ($0 == "<true/>") } END { exit !ok }' "$plist" ||
      fail 'the at plist does not run at load'
  done
  local atskip_state atcoal_state
  atskip_state=$(r67_state_path owner atskip)
  atcoal_state=$(r67_state_path owner atcoal)
  r67_write_state owner atskip "{\"format\":1,\"name\":\"atskip\",\"commit\":\"$SV_COMMIT\",\"runs\":0,\"failures\":0,\"start_failed\":false,\"missed\":0,\"missed_total\":0,\"missed_policy\":\"skip\",\"schedule\":\"at:$hour:$minute\",\"next_run\":\"$past\"}"
  r67_write_state owner atcoal "{\"format\":1,\"name\":\"atcoal\",\"commit\":\"$SV_COMMIT\",\"runs\":0,\"failures\":0,\"start_failed\":false,\"missed\":0,\"missed_total\":0,\"missed_policy\":\"coalesce\",\"schedule\":\"at:$hour:$minute\",\"next_run\":\"$past\"}"
  r67_run owner --job atskip
  assert_eq 0 "$SV_RUN_RC" "the boot skip pass exits cleanly ($(<"$SV_T/run.err"))"
  [[ ! -e $SV_T/atskip.effect ]] || fail 'the boot skip pass started the missed at action'
  assert_eq 1 "$(r67_state_field "$atskip_state" missed)" 'the boot skip pass recorded the missed slot'
  assert_eq 0 "$(r67_state_field "$atskip_state" runs)" 'the boot skip pass recorded no run'
  r67_iso_gt_now "$(r67_state_field "$atskip_state" next_run)" || fail 'the boot skip next_run is not future'
  r67_run owner --job atcoal
  assert_eq 0 "$SV_RUN_RC" "the boot coalesce pass exits cleanly ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/atcoal.effect" | tr -d ' ')" 'the boot coalesce pass ran the missed at action once'
  assert_eq 1 "$(r67_state_field "$atcoal_state" missed)" 'the boot coalesce pass recorded the missed slot'
  assert_eq 1 "$(r67_state_field "$atcoal_state" runs)" 'the boot coalesce pass recorded one run'
  r67_iso_gt_now "$(r67_state_field "$atcoal_state" next_run)" || fail 'the boot coalesce next_run is not future'
}

t_67_17() {
  sv_runner_fixture
  mkdir -p "$SV_ROOT/tools/demo/1.0/bin" "$SV_ROOT/tools/demo/2.0/bin" || fail 'cannot make the tool versions'
  chmod 755 "$SV_ROOT/tools" "$SV_ROOT/tools/demo" "$SV_ROOT/tools/demo/1.0" "$SV_ROOT/tools/demo/1.0/bin" \
    "$SV_ROOT/tools/demo/2.0" "$SV_ROOT/tools/demo/2.0/bin" || fail 'cannot open the tool folders'
  cat >"$SV_ROOT/tools/demo/1.0/bin/run" <<'SH'
#!/bin/sh
exit 1
SH
  cat >"$SV_ROOT/tools/demo/2.0/bin/run" <<SH
#!/bin/sh
printf 'fixed\n' > "$SV_T/fixed"
exit 0
SH
  chmod 555 "$SV_ROOT/tools/demo/1.0/bin/run" "$SV_ROOT/tools/demo/2.0/bin/run" || fail 'cannot protect the tool programs'
  ln -s 1.0 "$SV_ROOT/tools/demo/current" || fail 'cannot select the broken tool version'
  local m=$SV_DATA/services/$SV_COMMIT.json
  /usr/bin/ruby -rjson -e '
    path, commit = ARGV
    svc = { "name" => "fixme", "run" => ["tool:demo/bin/run"], "as" => "owner", "when" => "always",
            "when_kind" => "always", "interval" => nil, "calendar" => nil, "requires" => nil,
            "route" => nil, "upstream" => nil, "allowed_args" => [], "limit" => nil }
    File.write(path, JSON.generate("format" => 1, "commit" => commit, "owner_only" => [], "tools" => {}, "services" => [svc]))
  ' "$m" "$SV_COMMIT"
  chmod 600 "$m"
  sv_engine_run "$SV_COMMIT" 'fixme'
  local state plist digest1 digest2
  state=$(r67_state_path owner fixme)
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.fixme.plist
  digest1=$(/usr/bin/ruby -e 'puts File.read(ARGV[0])[/<!-- underground job digest: ([0-9a-f]{64}) -->/, 1].to_s' "$plist")
  [[ $digest1 =~ ^[0-9a-f]{64}$ ]] || fail 'the tool job plist lacks a digest'
  r67_run owner --job fixme
  assert_eq 1 "$SV_RUN_RC" 'the broken tool attempt fails'
  [[ -n $(r67_state_field "$state" restart_after) ]] || fail 'the broken tool attempt recorded no backoff'
  r67_clear_backoff "$state"
  r67_run owner --job fixme
  r67_clear_backoff "$state"
  r67_run owner --job fixme
  assert_eq true "$(r67_state_field "$state" crash_loop)" 'the broken tool reached the crash loop'
  r67_run owner --job fixme
  assert_eq 77 "$SV_RUN_RC" 'the broken tool crash loop refuses starts'
  ln -sfn 2.0 "$SV_ROOT/tools/demo/current" || fail 'cannot select the repaired tool version'
  sv_engine_run "$SV_COMMIT" 'fixme'
  digest2=$(/usr/bin/ruby -e 'puts File.read(ARGV[0])[/<!-- underground job digest: ([0-9a-f]{64}) -->/, 1].to_s' "$plist")
  [[ $digest2 =~ ^[0-9a-f]{64}$ && $digest2 != "$digest1" ]] || fail 'the tool update did not rewrite the job digest'
  r67_run owner --job fixme
  assert_eq 0 "$SV_RUN_RC" "the repaired tool clears the crash loop ($(<"$SV_T/run.err"))"
  assert_eq '' "$(r67_state_field "$state" crash_loop)" 'the repaired tool cleared crash_loop'
  [[ -f $SV_T/fixed ]] || fail 'the repaired tool did not run'
}
