# shellcheck shell=bash

g63_driver_check() {
  local driver=$1 case_id=$2 expected=$3 out rc=0 home=$UG_TMPDIR/g63-driver-home
  [[ $driver == */* ]] || driver=$UG_REPO_ROOT/tests/proof-drivers/$driver
  [[ -f $driver && -x $driver ]] || fail "proof driver is missing or not executable: $driver"
  bash -n "$driver" || fail "proof driver syntax is wrong: $driver"
  bash -n "$UG_REPO_ROOT/tests/proof-drivers/launchd.bash" || fail 'launchd proof helper syntax is wrong'
  bash -n "$UG_REPO_ROOT/tests/proof-drivers/serve.bash" || fail 'serve proof helper syntax is wrong'
  mkdir -p "$home" || fail 'cannot make the proof driver check home'
  out=$(env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$UG_TMPDIR" \
    "$driver" --check --case "$case_id" 2>&1) || rc=$?
  case $rc in
    77)
      assert_contains "skip $case_id $expected:" "$out" 'deferred proof driver reports a precondition skip'
      assert_contains 'external proof trigger:' "$out" 'deferred proof driver names the external proof trigger'
      assert_contains "${driver##*/}" "$out" 'deferred proof trigger names the driver'
      assert_contains "--case $case_id --config /path/to/proof-host.yml" "$out" \
        'deferred proof trigger names the exact case and config'
      printf 'skip t_%s: %s %s needs external proof; run: %s --case %s --config /path/to/proof-host.yml\n' \
        "${UG_TEST_ID:-?}" "$case_id" "$expected" "${driver##*/}" "$case_id" >&2
      ;;
    0)
      assert_contains "ready $case_id $expected:" "$out" 'deferred proof driver reports ready preconditions'
      assert_contains 'external proof trigger:' "$out" 'deferred proof driver names the external proof trigger'
      assert_contains "--case $case_id --config /path/to/proof-host.yml" "$out" \
        'deferred proof trigger names the exact case and config'
      printf 'skip t_%s: %s %s live proof not run by offline tests; run: %s --case %s --config /path/to/proof-host.yml\n' \
        "${UG_TEST_ID:-?}" "$case_id" "$expected" "${driver##*/}" "$case_id" >&2
      ;;
    *)
      fail "proof driver precondition check failed ($rc): $out"
      ;;
  esac
}

g63c09_agent_refused() {
  local rc=0
  SV_AS=agent /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" "$@" \
    >"$SV_T/switch.out" 2>"$SV_T/switch.err" || rc=$?
  assert_eq 2 "$rc" "refuse agent $* ($(<"$SV_T/switch.out"))"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(STDIN.read)
    abort unless d.values_at("code", "id") == [2, "switch-refused"] && !d.key?("enabled")
  ' <"$SV_T/switch.out" || fail "agent $* did not get a refusal without the enabled list"
  cmp -s "$SV_T/before" "$SV_DATA/services.state.json" || fail "agent $* changed the enabled list"
  [[ ! -e $SV_DATA/services.switch.json && ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.ask.plist &&
     ! -e $SV_AGENT_HOME/Library/LaunchAgents/underground.svc.ask.plist ]] || fail "agent $* changed a service"
  sv_c10_no_calls
}

t_63_1() {
  sv_c10_fixture
  chmod 644 "$SV_T/host.yml" || fail 'make the owner settings readable'
  sv_manifest "$SV_COMMIT" "$(sv_service_json ask 'every 5s' owner)"
  sv_c10_prep_off
  cp "$SV_DATA/services.state.json" "$SV_T/before" || fail 'save the original selection'
  g63c09_agent_refused --config "$SV_T/host.yml" --json on ask
  g63c09_agent_refused --config "$SV_T/host.yml" --json off ask
  g63c09_agent_refused --config "$SV_T/host.yml" --json status
  rm -f "$SV_STORE/services-agent.json"
  cat >"$SV_STORE/services-agent.json" <<JSON
{"format":1,"commit":"$SV_COMMIT","account":{"name":"underground","owner":"owner","folder":"$SV_ROOT"},"services":[{"name":"ask","as":"agent","enabled":true}]}
JSON
  SV_AS=agent /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --root "$SV_ROOT" --json status \
    >"$SV_T/status.out" || fail 'the agent cannot read its own service list'
  assert_eq agent "$(sv_jget scope <"$SV_T/status.out")" 'status uses the agent view'
  assert_eq ask "$(sv_jget enabled <"$SV_T/status.out")" 'status reads the agent list, not the owner list'
  g63c09_agent_refused --root "$SV_ROOT" --json on ask
}

t_63_2() {
  TMPDIR=/private/tmp sv_runner_fixture
  export SV_AS=agent SV_AGENT_UID=$((UID + 1)) SV_NO_LIVE=1
  cp "$UG_REPO_ROOT/core/lib/guard.rb" "$SV_CORE/lib/guard.rb" || fail 'restore the real guard'
  local svc state=$SV_AGENT_HOME/.local/state/underground/services/ask.json
  svc=$(sv_agent_service 30)
  printf '#!/bin/sh\nprintf "ran\\n"\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh" || fail 'protect the service program'
  chmod 777 "$SV_ROOT" || fail 'open the protected folder'
  sv_runner_run "$svc" --json ask --status
  assert_eq 77 "$SV_RUN_RC" 'the open wall blocks an on-call start'
  assert_eq 77 "$(sv_jget runner_exit <"$SV_T/run.out")" 'the runner reports the guard refusal'
  assert_contains "protected folder $SV_ROOT is open to group or others" "$(sv_jget stderr <"$SV_T/run.out")" 'identify the open wall'
  assert_eq '' "$(sv_jget stdout <"$SV_T/run.out")" 'a refused on-call run did not start the service'
  [[ ! -e $state ]] || fail 'a refused on-call run recorded a run'
  sv_runner_run "${svc/on_call/every}" --job ask
  assert_eq 77 "$SV_RUN_RC" 'the open wall blocks a scheduled start'
  assert_eq true "$(sv_jget start_failed <"$state")" 'record the failed job start'
  [[ ! -s $SV_T/run.out ]] || fail 'the refused job reached the receiver'
  chmod 755 "$SV_ROOT" || fail 'close the protected folder'
  sv_runner_run "$svc" --json ask --status
  assert_eq 0 "$SV_RUN_RC" "the repaired wall allows a start ($(<"$SV_T/run.out"))"
  assert_eq 0 "$(sv_jget child_exit <"$SV_T/run.out")" 'the receiver succeeded'
  assert_eq ran "$(sv_jget stdout <"$SV_T/run.out")" 'the repaired service must run exactly once'
}

g63c09_run_observed() {
  local runner=$1 child=$2 timed=$3 message=$4 state=$SV_AGENT_HOME/.local/state/underground
  assert_eq "$runner" "$SV_RUN_RC" "ug-run JSON exit ($(<"$SV_T/run.out"))"
  sv_run_result "$SV_T/run.out" attention "$runner" "$child" "$timed" "$message" 'ug-run result'
  /usr/bin/ruby -rjson -e '
    run, state = ARGV.take(2).map { |path| JSON.parse(File.read(path)) }
    runner, child, timed = ARGV.drop(2).map { |v| JSON.parse(v) }
    abort unless run.values_at("runner_exit", "child_exit", "stdout", "stderr") == [runner, child, "", ""]
    abort unless state.values_at("last_exit", "timeout", "runs", "failures") == [child, timed, 1, 1]
  ' "$SV_T/run.out" "$state/services/ask.json" "$runner" "$child" "$timed" || fail 'runner output or saved outcome differs from the service result'
}

g63c09_child_exit() {
  sv_runner_fixture
  local code=$1 svc log=$SV_AGENT_HOME/.local/state/underground/log.jsonl
  svc=$(sv_agent_service 30)
  printf '#!/bin/sh\nexit %s\n' "$code" >"$SV_ROOT/prog.sh"
  sv_runner_run "$svc" --json ask --status
  g63c09_run_observed 0 "$code" false child-failed
  assert_contains "service ask exited $code" "$(<"$log")" 'log the child exit'
  [[ $(<"$log") != *'timed out'* ]] || fail 'the runner logged a timeout for a normal exit'
  sv_runner_run "$svc" ask --status
  assert_eq "$code" "$SV_RUN_RC" 'plain ug-run returns the child exit'
  [[ ! -s $SV_T/run.out && ! -s $SV_T/run.err ]] || fail 'plain ug-run added output to a silent child exit'
}

t_63_3() {
  g63c09_child_exit 2
}

t_63_4() {
  g63c09_child_exit 124
}

t_63_5() {
  sv_runner_fixture
  local svc pid i tool state_root=$SV_AGENT_HOME/.local/state/ug-data/demo/sessions
  sv_c09_tool_program
  tool=$SV_C09_TOOL
  svc=$(sv_c09_agent_service "$tool" 1)
  cat >"$tool" <<'SH'
#!/bin/sh
printf 'ran\n' >> "$HOME/receiver"
/usr/bin/ruby -e 'trap("TERM", "IGNORE"); File.write(ARGV[0], Process.pid.to_s); sleep 30' "$HOME/child.pid" &
exec sleep 30
SH
  chmod 555 "$tool" || fail 'cannot protect the timeout program'
  sv_runner_run "$svc" --json ask --status
  pid=$(<"$state_root/child.pid") || fail 'the descendant did not start'
  [[ $pid =~ ^[1-9][0-9]*$ ]] || fail 'the descendant did not record a PID'
  for ((i=0; i<20; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null || true
    fail 'a descendant that ignored TERM survived the timeout'
  fi
  sv_run_result "$SV_T/run.out" attention 124 124 true timeout 'ug-run timeout result'
  /usr/bin/ruby -rjson -e '
    run, state = ARGV.take(2).map { |path| JSON.parse(File.read(path)) }
    abort unless run.values_at("runner_exit", "child_exit", "stdout", "stderr") == [124, 124, "", ""]
    abort unless state.values_at("timeout", "runs", "failures") == [true, 1, 1]
    p = state["pending"]
    abort unless p.is_a?(Hash) && p["reason"] == "timeout" && p["exit"] == 124 && state["last_exit"].nil?
  ' "$SV_T/run.out" "$SV_AGENT_HOME/.local/state/underground/services/ask.json" ||
    fail 'the timeout leaves the side effect pending'
  assert_eq ran "$(<"$state_root/receiver")" 'the timeout preserves the pre-timeout effect'
  assert_contains 'service ask timed out' "$(<"$SV_AGENT_HOME/.local/state/underground/log.jsonl")" 'log the timeout'
  sv_runner_run "$svc" ask --status
  assert_eq 76 "$SV_RUN_RC" 'a timed-out side effect blocks a blind repeat'
  assert_contains 'effect uncertain' "$(<"$SV_T/run.err")" 'the repeat refusal names the uncertainty'
  chmod 755 "$tool" || fail 'cannot reopen the timeout program'
  printf '#!/bin/sh\nexec sleep 30\n' >"$tool"
  chmod 555 "$tool"
  local svc2
  svc2=$(printf '%s' "$svc" | sed 's/"name":"ask"/"name":"ask2"/')
  sv_runner_run "$svc2" ask2 --status
  assert_eq 124 "$SV_RUN_RC" 'plain ug-run timeout with independent state'
  assert_contains 'ug-run: the service exceeded its time limit; check the service log and time limit' "$(<"$SV_T/run.err")" 'plain timeout advice'
}

g63c09_fresh() {
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$SW6_PLIST" --resource "$SW6_RES" --receipt "$SW6_REC" --move-id move1 on one
  assert_eq 0 "$SW6_RC" "accept the fresh result ($SW6_OUT)"
  assert_eq on "$(sw6_field state)" 'report the service on'
  assert_eq one "$(sw6_enabled)" 'enable the new service'
  [[ -f $SW6_NEW_PLIST && -f $SV_ST/loaded/user_${UID}_underground_svc_one ]] || fail 'the new job is not installed and loaded'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one && -f $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the old job is not stopped and disabled'
  assert_eq 1 "$(sw6_receipt_lines)" 'the receiver recorded exactly one result'
  sw6_receipt_last | /usr/bin/ruby -rjson -e 'abort unless JSON.parse(STDIN.read).values_at("service", "move_id") == ["one", "move1"]' || fail 'the receipt identifies the wrong service or move'
}

t_63_6() {
  sw6_prep
  g63c09_fresh
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.18 scheduled_fresh_result_accepted
}

t_63_7() {
  sw6_prep
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_c10_prep_off
  g63c09_fresh
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.19 always_fresh_result_accepted
}

g63c09_off() {
  sv_c10_assert_off
  [[ ! -e $SV_ST/loaded/user_${UID}_underground_svc_one ]] || fail 'rollback left the new job loaded'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist && ! -e $SV_DATA/services.switch.json ]] || fail 'rollback left a plist or a successful switch record'
}

g63c09_no_result() {
  sv_c10_fixture
  sv_manifest "$SV_COMMIT" "$(sv_service_json one "$1" owner)"
  sv_c10_prep_off
  : >"$SV_ST/noruns"
  rm -f "$SV_OWNER_HOME/.local/state/underground/services/one.json"
  sv_c10_refuse 124 switch-timeout 'did not prove' on one
  assert_contains 'rolled back' "$(sv_sw_field do)" 'report the rollback after missing proof'
  sv_sw_line "bootstrap user/$UID $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist" >/dev/null || fail 'the job never started'
  [[ ! -e $SV_OWNER_HOME/.local/state/underground/services/one.json ]] || fail 'the job wrote a result'
  g63c09_off
}

t_63_8() {
  g63c09_no_result 'every 5s'
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.20 exit_zero_without_result_rejected
}

t_63_9() {
  g63c09_no_result always
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.21 alive_without_result_rejected
}

t_63_10() {
  sv_c10_fixture
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 5s' owner)"
  sv_c10_prep_off
  sv_proof_fixture one
  sw6_mode proof_receipt_new none
  local stale='{"service":"one","move_id":"move1"}'
  printf '%s\n' "$stale" >"$SV_PROOF_REC"
  sv_c10_refuse 124 switch-timeout 'did not prove' --receipt "$SV_PROOF_REC" --move-id move1 on one
  assert_contains 'check the receiver' "$(sv_sw_field do)" 'identify missing receiver proof'
  assert_contains 'rolled back' "$(sv_sw_field do)" 'report rollback after stale proof'
  printf '%s\n' "$stale" | cmp -s - "$SV_PROOF_REC" || fail 'the stale receipt changed'
  g63c09_off
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.22 stale_marker_rejected
}

g63c09_bad_receipt() {
  sw6_mode new_receipt "$1"
  sw6_mode old_receipt none
  sw6_switch --wait 1 --receipt "$SW6_REC" --move-id move1 on one
  assert_eq 1 "$SW6_RC" "reject $1 ($SW6_OUT)"
  assert_eq switch-receipt "$(sw6_field id)" 'report invalid receiver proof'
  assert_contains "$2" "$(sw6_field text)" "identify $1"
  assert_contains 'check the receiver' "$(sw6_field do)" 'name the receiver'
  assert_contains 'rolled back' "$(sw6_field do)" 'report the rollback'
  assert_eq "$3" "$(sw6_receipt_lines)" 'retain the receiver records'
  g63c09_off
}

t_63_11() {
  sw6_prep
  g63c09_bad_receipt duplicate duplicate 2
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.23 duplicate_receipt_rejected
}

t_63_12() {
  sw6_prep
  g63c09_bad_receipt wrong_move mismatched 1
  : >"$SW6_REC"
  sv_c10_prep_off
  g63c09_bad_receipt wrong_service mismatched 1
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C09.24 mismatched_receipt_rejected
}

g63c10_error() {
  assert_eq "$1" "$SW6_RC" "ug-switch exit ($SW6_OUT $(<"$SV_T/sw6.err"))"
  assert_eq "$1" "$(sw6_field code)" 'switch error code'
  assert_eq "$2" "$(sw6_field id)" 'switch error id'
  assert_contains "$3" "$(sw6_field text)" 'switch failure reason'
  assert_contains "$4" "$(sw6_field do)" 'switch recovery instructions'
  if [[ -e $SV_DATA/services.switch.json ]]; then
    /usr/bin/ruby -rjson -e '
      d = JSON.parse(File.read(ARGV[0]))
      abort if d["history"].is_a?(Array) && !d["history"].empty?
    ' "$SV_DATA/services.switch.json" || fail 'a failed move recorded a successful switch'
  fi
}

g63c10_web_jobs() {
  local agents=$SV_OWNER_HOME/Library/LaunchAgents loaded
  loaded=$SV_ST/loaded/user_$(id -u)_underground_svc
  [[ -f $agents/underground.svc.web.plist && -f ${loaded}_web ]] || fail 'web must stay loaded'
  [[ ! -e $agents/underground.svc.note.plist && ! -e ${loaded}_note ]] || fail 'note must stay off'
}

t_63_13() {
  sv_c10_fixture
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123 note /note http://127.0.0.1:8124
  export SV_PROXY=8443
  sv_engine_run "$SV_COMMIT" web
  local paths action name log file
  paths=$(sv_ts_paths 8443)
  assert_eq '/web=http://127.0.0.1:8123' "$paths" 'the fixture serves only web'
  g63c10_web_jobs
  local files=("$SV_ST/tailscale_serve.json" "$SV_DATA/services.state.json" "$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist")
  for file in "${files[@]}"; do
    cp "$file" "$SV_T/${file##*/}.before" || fail "cannot save $file"
  done
  # Keep the setup calls separate so sv_ts_mutations counts only the two switches.
  for log in launchctl tailscale; do
    mv "$SV_ST/$log.log" "$SV_T/$log.before" || fail "cannot save the $log log"
    : >"$SV_ST/$log.log"
  done
  printf '{not json' >"$SV_DATA/services.applied.json"
  chmod 600 "$SV_DATA/services.applied.json"
  for action in off on; do
    if [[ $action == off ]]; then name=web; else name=note; fi
    sw6_switch "$action" "$name"
    g63c10_error 77 services-unsafe 'services.applied.json is not valid JSON' 'restore services.applied.json from a known good copy'
    for file in "${files[@]}"; do
      cmp -s "$file" "$SV_T/${file##*/}.before" || fail "$action $name changed $file"
    done
    assert_eq "$paths" "$(sv_ts_paths 8443)" "$action $name changed the Serve routes"
    assert_eq 0 "$(sv_ts_mutations)" "$action $name wrote a Serve route"
    sv_c10_no_calls
    g63c10_web_jobs
  done
}

g63c10_move() {
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$SW6_PLIST" \
    --resource "$SW6_RES" --receipt "$SW6_REC" --move-id move1 on one
}

g63c10_new_off() {
  sv_c10_assert_off
  [[ ! -e $SW6_NEW_PLIST && ! -e $SV_ST/loaded/user_$(id -u)_underground_svc_one ]] ||
    fail 'the replacement plist or loaded job remains'
}

g63c10_old_disabled() {
  g63c10_new_off
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one && -f $SV_ST/disabled/gui_501_com_old_one ]] ||
    fail 'the old job must stay stopped and disabled while the resource is held'
  if sv_sw_line "bootstrap gui/501 $SW6_PLIST" >/dev/null; then
    fail 'the switch tried to restart the old job with the resource held'
  fi
  assert_eq 0 "$(sw6_receipt_lines)" 'neither job wrote a receipt'
}

t_63_14() {
  sw6_prep
  local pid i alive=no
  : >"$SV_ST/launchctl.log"
  /usr/bin/ruby -e '
    File.open(ARGV[0], "r+") do |file|
      exit 1 unless file.flock(File::LOCK_EX)
      File.write(ARGV[1], "ready")
      sleep 30
    end
  ' "$SW6_RES" "$SV_ST/holder_ready" &
  pid=$!
  for ((i = 0; i < 100; i++)); do
    [[ -s $SV_ST/holder_ready ]] && break
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  if [[ -s $SV_ST/holder_ready ]]; then
    g63c10_move
    if kill -0 "$pid" 2>/dev/null; then alive=yes; fi
  fi
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  assert_eq yes "$alive" 'the Ruby holder acquired the resource and outlived the switch'
  g63c10_error 75 switch-resource 'resource still held' 'release the resource'
  g63c10_old_disabled
  if sv_sw_line "bootstrap user/$(id -u) $SW6_NEW_PLIST" >/dev/null; then
    fail 'the switch tried to start the replacement while the resource was held'
  fi
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C10.12 held_resource_blocked_replacement
}

g63c10_restored() {
  g63c10_new_off
  [[ -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] ||
    fail 'rollback did not restore and enable the old job'
  assert_eq 1 "$(sw6_receipt_lines)" 'only the restored old service wrote a receipt'
  assert_eq move1 "$(sw6_receipt_last | sv_jget move_id)" 'the old receipt identifies this move'
  assert_eq one "$(sw6_receipt_last | sv_jget service)" 'the old receipt identifies this service'
}

g63c10_no_result() {
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
}

g63c10_timeout() {
  local start stop restore uid
  uid=$(id -u)
  g63c10_no_result
  g63c10_move
  g63c10_error 124 switch-timeout 'did not prove' 'check the receiver'
  assert_contains 'old service was restored' "$(sw6_field do)" 'the timeout reports restoration'
  g63c10_restored
  start=$(sv_sw_line "bootstrap user/$uid $SW6_NEW_PLIST") || fail 'the replacement never started'
  stop=$(sv_sw_line "bootout user/$uid/underground.svc.one") || fail 'the replacement was not stopped'
  restore=$(sv_sw_line "bootstrap gui/501 $SW6_PLIST") || fail 'the old job was not restarted'
  ((start < stop && stop < restore)) || fail 'rollback must stop the replacement before restoring the old job'
}

t_63_15() {
  sw6_prep
  g63c10_timeout
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C10.14 failed_result_rolled_back_old_verified
}

t_63_16() {
  sw6_prep
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_c10_prep_off
  g63c10_timeout
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C10.15 alive_no_result_rolled_back_old_verified
}

t_63_17() {
  sw6_prep
  g63c10_no_result
  : >"$SV_ST/hold_on_new_bootout"
  g63c10_move
  sw6_kill_holder
  g63c10_error 1 switch-rollback 'resource is still held after stopping one' 'must not both run'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    list = d["unverified"]
    abort unless list.is_a?(Array) && list.length == 1 &&
                 list[0]["service"] == "one" && list[0]["move_id"] == "move1"
  ' "$SV_DATA/services.switch.json" || fail 'the unverified rollback records its move'
  sv_sw_line "bootout user/$(id -u)/underground.svc.one" >/dev/null || fail 'rollback never stopped the new job'
  g63c10_old_disabled
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C10.16 uncertain_shutdown_old_not_restarted
}

t_63_18() {
  sv_c10_fixture
  local manifest item requires='"requires":{"name":"demo","version":"2.0"}'
  manifest=$(sv_service_json one 'every 60s' owner)
  sv_manifest "$SV_COMMIT" "${manifest/\"requires\":null/$requires}"
  mkdir -p "$SV_ROOT/tools/demo/1.0"
  ln -s 1.0 "$SV_ROOT/tools/demo/current"
  sv_engine_run "$SV_COMMIT" one
  sv_c10_prep_off
  local plist=$SV_T/old/old.plist
  sv_sw_old_fixture "$plist" com.old.one
  sv_proof_fixture one
  local SW6_REC=$SV_PROOF_REC SW6_NEW_PLIST=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  sw6_switch --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" on one
  g63c10_error 1 switch-failed 'service one is held: needs demo@2.0' 'install the required tool version, then run the switch again'
  assert_contains 'rolled back: the new service is off and the old service was restored' "$(sw6_field do)" 'the tool hold reports restoration'
  g63c10_restored
  item=$(sv_runtime_item "$SV_STORE/services.json" one)
  assert_eq true "$(printf '%s' "$item" | sv_jget held)" 'the runtime keeps the missing tool hold'
  if sv_sw_line "bootstrap user/$(id -u) $SW6_NEW_PLIST" >/dev/null; then
    fail 'the switch tried to start the held service'
  fi
}

t_63_19() {
  sw6_prep
  g63c10_no_result
  local pid uid
  uid=$(id -u)
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover \
    --config "$SV_T/host.yml" --json --wait 30 --old "$SW6_TARGET" --old-plist "$SW6_PLIST" \
    --resource "$SW6_RES" --receipt "$SW6_REC" --move-id move1 on one >"$SV_T/sw6.out" 2>"$SV_T/sw6.err" &
  pid=$!
  if ! /usr/bin/ruby -rjson -e '
    pid, plist, loaded, applied = ARGV
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
    while Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      begin
        Process.kill(0, pid.to_i)
        if File.file?(plist) && File.file?(loaded) && JSON.parse(File.read(applied)).dig("jobs", "one").is_a?(Hash)
          exit 0
        end
      rescue Errno::ESRCH
        exit 1
      rescue Errno::ENOENT, JSON::ParserError
        # The engine has not published the applied job yet.
      end
      sleep 0.05
    end
    exit 1
  ' "$pid" "$SW6_NEW_PLIST" "$SV_ST/loaded/user_${uid}_underground_svc_one" "$SV_DATA/services.applied.json" || ! kill -INT "$pid"; then
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "could not interrupt the applied replacement ($(<"$SV_T/sw6.out") $(<"$SV_T/sw6.err"))"
  fi
  SW6_RC=0
  wait "$pid" || SW6_RC=$?
  SW6_OUT=$(<"$SV_T/sw6.out")
  g63c10_error 1 switch-interrupted 'interrupted' 'rolled back'
  g63c10_restored
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/launchd-driver.sh" C10.20 interrupted_move_rolled_back_verified
}

g63c11_git() {
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    GIT_AUTHOR_NAME=example GIT_AUTHOR_EMAIL=example@example.org \
    GIT_COMMITTER_NAME=example GIT_COMMITTER_EMAIL=example@example.org \
    /usr/bin/git "$@"
}

g63c11_csy_repo() {
  csy_install_without_links
  G63C11_CS_REPO=$CS_DIR/input
  g63c11_git init -q --bare "$CS_DIR/server.git" || fail 'cannot create the bare server repository'
  g63c11_git init -q -b next "$G63C11_CS_REPO" || fail 'cannot create the input repository'
  printf 'places: [{from: run}]\n' >"$G63C11_CS_REPO/places.yml" || fail 'cannot write places.yml'
  printf '#!/bin/sh\nexit 0\n' >"$G63C11_CS_REPO/run" || fail 'cannot write run'
  chmod 755 "$G63C11_CS_REPO/run" || fail 'cannot make run executable'
}

g63c11_publish_csy() {
  local message=$1
  g63c11_git -C "$G63C11_CS_REPO" add . || fail 'cannot stage the input repository'
  g63c11_git -C "$G63C11_CS_REPO" commit -qm "$message" || fail 'cannot commit the input repository'
  g63c11_git -C "$G63C11_CS_REPO" push -q "$CS_DIR/server.git" next || fail 'cannot publish the input repository'
}

g63c11_switch() {
  local wait=$1
  shift
  G63C11_SW_RC=0
  G63C11_SW_OUT=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" \
    --config "$SV_T/host.yml" --json --wait "$wait" "$@" 2>"$SV_T/sw_cli.err") || G63C11_SW_RC=$?
}

g63c11_switch_field() {
  printf '%s' "$G63C11_SW_OUT" | sv_jget "$1"
}

g63c11_enabled() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' \
    "$SV_DATA/services.state.json"
}

g63c11_applied_routes() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' \
    "$SV_DATA/services.applied.json"
}

g63c11_applied_route_names() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); puts d["routes"].map{|r| r["name"]}.join(",")' \
    "$SV_DATA/services.applied.json"
}

g63c11_applied_route_count() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); puts d["routes"].length' \
    "$SV_DATA/services.applied.json"
}

g63c11_route_prep_off() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  sv_switch_scripts
  sv_tcp_listener_start
  G63C11_UPSTREAM="http://127.0.0.1:$SV_TCP_LISTENER_PORT"
  sv_route_manifest "$SV_COMMIT" web /web "$G63C11_UPSTREAM"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'prep failed'
  : >"$SV_ST/tailscale.log"
  : >"$SV_ST/launchctl.log"
}

g63c11_dual_listener_start() {
  local port_file=$SV_T/dual_listener.port err=$SV_T/dual_listener.err i
  rm -f "$port_file" "$err"
  /usr/bin/ruby -rsocket -e '
    port_file = ARGV[0]
    parent = Process.ppid
    servers = [TCPServer.new("127.0.0.1", 0), TCPServer.new("127.0.0.1", 0)]
    tmp = port_file + ".tmp"
    File.write(tmp, "#{servers[0].addr[1]} #{servers[1].addr[1]}\n")
    File.rename(tmp, port_file)
    loop do
      ready, = IO.select(servers, nil, nil, 0.2)
      if ready
        ready.each do |srv|
          begin
            sock = srv.accept_nonblock
            sock.close
          rescue IO::WaitReadable, Errno::EAGAIN, Errno::ECONNABORTED, Errno::EPIPE
            nil
          end
        end
      end
      break if Process.ppid != parent
    end
  ' "$port_file" </dev/null >/dev/null 2>"$err" &
  G63C11_DUAL_PID=$!
  for ((i = 0; i < 100; i++)); do
    if [[ -s $port_file ]]; then
      read -r G63C11_PORT1 G63C11_PORT2 <"$port_file"
      [[ ${G63C11_PORT1:-} =~ ^[0-9]+$ && ${G63C11_PORT2:-} =~ ^[0-9]+$ ]] ||
        fail "the disposable listeners wrote bad ports: ${G63C11_PORT1:-}/${G63C11_PORT2:-}"
      [[ $G63C11_PORT1 != "$G63C11_PORT2" ]] || fail 'the disposable listeners share a port'
      return 0
    fi
    kill -0 "$G63C11_DUAL_PID" 2>/dev/null || break
    sleep 0.05
  done
  fail "the disposable listeners did not start: $(cat "$err" 2>/dev/null)"
}

g63c11_dual_listener_stop() {
  local pid=${G63C11_DUAL_PID:-}
  G63C11_DUAL_PID=''
  [[ -n $pid ]] || return 0
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

t_63_20() {
  sv_fixture
  sv_config
  sed 's/^proxy_port: 8443$/proxy_port: 19443/' "$SV_T/host.yml" >"$SV_T/host.yml.tmp" ||
    fail 'cannot prepare the route port'
  mv "$SV_T/host.yml.tmp" "$SV_T/host.yml" || fail 'cannot set the route port'
  sv_place_prog "$SV_COMMIT" bin/run
  sv_tcp_listener_start
  local upstream="http://127.0.0.1:$SV_TCP_LISTENER_PORT"
  sv_route_manifest "$SV_COMMIT" alpha /alpha "$upstream" beta /beta "$upstream"
  sv_switch_scripts
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'prep failed'

  local baseline
  baseline=$(TAILSCALE_BE_CLI=1 "$SV_B/tailscale" serve status --json) || fail 'cannot read the initial serve status'
  : >"$SV_ST/tailscale.log"

  g63c11_switch 2 on alpha
  assert_eq 0 "$G63C11_SW_RC" "switching alpha on succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq on "$(g63c11_switch_field state)" 'alpha switch reports on'
  g63c11_switch 2 on beta
  assert_eq 0 "$G63C11_SW_RC" "switching beta on succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq on "$(g63c11_switch_field state)" 'beta switch reports on'

  assert_eq "/alpha=$upstream,/beta=$upstream" "$(sv_ts_paths 19443)" \
    'both exact paths are set with their upstreams on 19443'
  assert_eq 2 "$(g63c11_applied_route_count)" 'both applied routes are recorded'
  assert_eq alpha,beta "$(g63c11_applied_route_names)" 'the applied routes are alpha and beta'

  g63c11_switch 1 off beta
  assert_eq 0 "$G63C11_SW_RC" "switching beta off succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq "/alpha=$upstream" "$(sv_ts_paths 19443)" 'switching beta off keeps the exact alpha path'
  assert_eq alpha "$(g63c11_applied_route_names)" 'switching beta off keeps the alpha route'

  g63c11_switch 1 off alpha
  assert_eq 0 "$G63C11_SW_RC" "switching alpha off succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq '' "$(sv_ts_paths 19443)" 'switching both off leaves no paths'
  assert_eq '[]' "$(g63c11_applied_routes)" 'switching both off clears applied routes'

  local final
  final=$(TAILSCALE_BE_CLI=1 "$SV_B/tailscale" serve status --json) || fail 'cannot read the final serve status'
  assert_eq "$baseline" "$final" 'Serve status returned to its exact baseline'

  local set_alpha set_beta off_beta off_alpha
  set_alpha=$(sv_ts_line "serve --bg --yes --https=19443 --set-path=/alpha $upstream") ||
    fail 'alpha was not set on the exact port and path'
  set_beta=$(sv_ts_line "serve --bg --yes --https=19443 --set-path=/beta $upstream") ||
    fail 'beta was not set on the exact port and path'
  off_beta=$(sv_ts_line 'serve --bg --yes --https=19443 --set-path=/beta off') ||
    fail 'beta was not turned off by its own path'
  off_alpha=$(sv_ts_line 'serve --bg --yes --https=19443 --set-path=/alpha off') ||
    fail 'alpha was not turned off by its own path'
  [[ $set_alpha -lt $set_beta && $set_beta -lt $off_beta && $off_beta -lt $off_alpha ]] ||
    fail 'Serve paths were not added in order and removed in reverse order'
  if awk '/--https=19443/ && / off$/ && !/--set-path=/ { bad = 1 } END { exit bad ? 0 : 1 }' \
    "$SV_ST/tailscale.log"; then
    fail 'route removal reset the whole Serve port instead of one path'
  fi

  sv_tcp_listener_stop
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/serve-driver.sh" C11.01 routes_added_exact_https_removed_serve_restored
}

t_63_21() {
  sv_fixture
  sv_config
  sed 's/^proxy_port: 8443$/proxy_port: 19443/' "$SV_T/host.yml" >"$SV_T/host.yml.tmp" ||
    fail 'cannot prepare the route port'
  mv "$SV_T/host.yml.tmp" "$SV_T/host.yml" || fail 'cannot set the route port'
  sv_place_prog "$SV_COMMIT" bin/run
  sv_switch_scripts
  g63c11_dual_listener_start
  local upstream1="http://127.0.0.1:$G63C11_PORT1"
  local upstream2="http://127.0.0.1:$G63C11_PORT2"
  sv_route_manifest "$SV_COMMIT" alpha /alpha "$upstream1" beta /beta "$upstream2"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'prep failed'
  : >"$SV_ST/tailscale.log"

  g63c11_switch 2 on alpha
  assert_eq 0 "$G63C11_SW_RC" "switching alpha on succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  g63c11_switch 2 on beta
  assert_eq 0 "$G63C11_SW_RC" "switching beta on succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"

  assert_eq "/alpha=$upstream1,/beta=$upstream2" "$(sv_ts_paths 19443)" \
    'both exact paths and distinct upstreams are set on 19443'
  local set_count
  set_count=$(grep -c -F -- '--set-path=' "$SV_ST/tailscale.log" || true)
  assert_eq 2 "$set_count" 'the tailscale log has exactly two set-path lines'
  grep -q -x -F -- "serve --bg --yes --https=19443 --set-path=/alpha $upstream1" "$SV_ST/tailscale.log" ||
    fail 'the exact alpha set-path line is missing'
  grep -q -x -F -- "serve --bg --yes --https=19443 --set-path=/beta $upstream2" "$SV_ST/tailscale.log" ||
    fail 'the exact beta set-path line is missing'

  /usr/bin/ruby -rjson -e '
    path, port, host, p1, p2 = ARGV
    doc = JSON.parse(File.read(path))
    web = doc["Web"].is_a?(Hash) ? doc["Web"][host + ":" + port] : nil
    handlers = web.is_a?(Hash) && web["Handlers"].is_a?(Hash) ? web["Handlers"] : nil
    abort "missing handlers: #{doc.inspect}" unless handlers
    keys = handlers.keys.sort
    abort "handler keys are #{keys.inspect}" unless keys == ["/alpha", "/beta"]
    abort "alpha proxy is wrong" unless handlers["/alpha"] == { "Proxy" => "http://127.0.0.1:#{p1}" }
    abort "beta proxy is wrong" unless handlers["/beta"] == { "Proxy" => "http://127.0.0.1:#{p2}" }
    abort "wildcard handler present" if handlers.key?("/")
    abort "extra handler present" if handlers.keys.any? { |k| k.include?("extra") }
  ' "$SV_ST/tailscale_serve.json" 19443 "$sv_ts_host" "$G63C11_PORT1" "$G63C11_PORT2" ||
    fail 'Serve handler keys are not exactly /alpha and /beta'

  g63c11_switch 1 off alpha
  assert_eq 0 "$G63C11_SW_RC" "switching alpha off succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  g63c11_switch 1 off beta
  assert_eq 0 "$G63C11_SW_RC" "switching beta off succeeds ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq '' "$(sv_ts_paths 19443)" 'switching both off removes both exact paths'
  assert_eq '[]' "$(g63c11_applied_routes)" 'switching both off clears applied routes'

  g63c11_dual_listener_stop
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/serve-driver.sh" C11.02 exact_paths_200_other_paths_404
}

t_63_22() {
  g63c11_csy_repo
  g63c11_publish_csy 'initial delivery'

  csy_run
  assert_eq 0 "$CS_RC" "initial ug-sync delivery succeeds ($CS_OUT)"
  local current=$CS_ROOT/config/current published=$CS_PUBLISHED/underground.json
  local first store_before digest
  [[ -L $current ]] || fail 'the initial delivery did not write the current link'
  [[ -f $published && ! -L $published ]] || fail 'the initial delivery did not publish its status'
  first=$(readlink "$current")
  store_before=$(tree_digest "$CS_ROOT/config")
  digest=$(_ug_sha256 <"$published")

  printf 'proxy_port: 0\n' >>"$CS_CONFIG" || fail 'cannot append the out-of-range proxy port'
  csy_run --json
  assert_eq 78 "$CS_RC" "ug-sync refuses proxy_port 0 ($CS_OUT)"
  assert_eq 78 "$(sv_jget code <<<"$CS_OUT")" 'the proxy_port refusal reports code 78'
  assert_eq settings "$(sv_jget id <<<"$CS_OUT")" 'the proxy_port refusal reports settings'
  assert_contains 'proxy_port' "$(sv_jget text <<<"$CS_OUT")" 'the proxy_port refusal names proxy_port'
  assert_contains 'correct the settings' "$(sv_jget do <<<"$CS_OUT")" 'the proxy_port refusal says to correct the settings'
  assert_eq "$first" "$(readlink "$current")" 'a refused proxy_port leaves the current link unchanged'
  assert_eq "$digest" "$(_ug_sha256 <"$published")" 'a refused proxy_port leaves the published status unchanged'
  assert_eq "$store_before" "$(tree_digest "$CS_ROOT/config")" 'a refused proxy_port leaves the config store unchanged'
}

t_63_23() {
  g63c11_csy_repo
  cat >"$G63C11_CS_REPO/services.yml" <<'YAML'
services:
  - name: one
    run: ["store:run"]
    when: always
    route: /same
    upstream: 8080
  - name: two
    run: ["store:run"]
    when: always
    route: /same
    upstream: 8080
YAML
  g63c11_publish_csy 'duplicate subpath'

  csy_run --json
  assert_eq 78 "$CS_RC" "ug-sync refuses a duplicate route ($CS_OUT)"
  assert_eq 78 "$(sv_jget code <<<"$CS_OUT")" 'the duplicate route refusal reports code 78'
  assert_eq services-invalid "$(sv_jget id <<<"$CS_OUT")" 'the duplicate route refusal reports services-invalid'
  assert_contains 'route /same repeats' "$(sv_jget text <<<"$CS_OUT")" \
    'the duplicate route refusal names the repeated route'
  local current=$CS_ROOT/config/current
  [[ ! -L $current && ! -e $current ]] || fail 'a duplicate route wrote the current link'
  [[ ! -e $CS_ROOT/config/services-agent.json && ! -e $CS_ROOT/config/services.json ]] ||
    fail 'a duplicate route delivered runtime manifests'
}

t_63_24() {
  g63c11_csy_repo
  cat >"$G63C11_CS_REPO/services.yml" <<'YAML'
services:
  - name: web
    run: ["store:run"]
    when: always
    route: /web
    upstream: 10.0.0.5:8080
YAML
  g63c11_publish_csy 'nonlocal upstream'

  csy_run --json
  assert_eq 78 "$CS_RC" "ug-sync refuses a nonlocal upstream ($CS_OUT)"
  assert_eq 78 "$(sv_jget code <<<"$CS_OUT")" 'the nonlocal upstream refusal reports code 78'
  assert_eq services-invalid "$(sv_jget id <<<"$CS_OUT")" 'the nonlocal upstream refusal reports services-invalid'
  assert_contains 'upstream must be a local port or a unix:/absolute/path' "$(sv_jget text <<<"$CS_OUT")" \
    'the nonlocal upstream refusal names the allowed upstream forms'
  local current=$CS_ROOT/config/current
  [[ ! -L $current && ! -e $current ]] || fail 'a nonlocal upstream wrote the current link'
  [[ ! -e $CS_ROOT/config/services-agent.json && ! -e $CS_ROOT/config/services.json ]] ||
    fail 'a nonlocal upstream delivered runtime manifests'
}

t_63_25() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  sv_switch_scripts
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  export SV_PROXY=8443
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "the fixture route applied ($sv_engine_out)"
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the fixture set the web route'
  sv_ts_add 8443 /foreign http://127.0.0.1:9124

  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  local loaded=$SV_ST/loaded/user_$(id -u)_underground_svc_web
  [[ -f $plist ]] || fail 'the fixture did not write the web plist'
  [[ -e $loaded ]] || fail 'the fixture did not load the web job'
  local serve_before paths_before plist_before
  serve_before=$(_ug_sha256 <"$SV_ST/tailscale_serve.json")
  paths_before=$(sv_ts_paths 8443)
  plist_before=$(_ug_sha256 <"$plist")
  assert_eq '/foreign=http://127.0.0.1:9124,/web=http://127.0.0.1:8123' "$paths_before" \
    'the fixture has both the foreign and owned handlers'
  : >"$SV_ST/tailscale.log"

  g63c11_switch 1 off web
  assert_eq 1 "$G63C11_SW_RC" "switching web off fails rollback ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq 1 "$(g63c11_switch_field code)" 'the rollback failure exits 1 in JSON'
  assert_eq switch-rollback "$(g63c11_switch_field id)" 'the failed off is switch-rollback'
  assert_contains 'rollback failed' "$(g63c11_switch_field text)" 'the rollback failure names rollback failed'
  assert_contains 'not confirmed on' "$(g63c11_switch_field text)" 'the rollback failure says web was not confirmed on'
  assert_contains 'must not both run' "$(g63c11_switch_field do)" 'the rollback failure warns about both services'

  assert_eq '["web"]' "$(g63c11_enabled)" 'the failed off restored web enabled'
  assert_eq web "$(g63c11_applied_route_names)" 'the web route record stays'
  assert_eq 1 "$(g63c11_applied_route_count)" 'one route stays recorded'
  assert_eq "$serve_before" "$(_ug_sha256 <"$SV_ST/tailscale_serve.json")" 'the Serve config bytes are unchanged'
  assert_eq "$paths_before" "$(sv_ts_paths 8443)" 'the foreign and owned Serve handlers are unchanged'
  assert_eq 0 "$(sv_ts_mutations)" 'the failed off wrote no Serve route'
  if grep -q -F -- '--bg' "$SV_ST/tailscale.log"; then
    fail 'the failed off invoked a Serve mutation'
  fi
  [[ ! -e $SV_DATA/services.switch.json ]] || fail 'the failed off recorded a completed switch'
  [[ -f $plist ]] || fail 'the failed off removed the web plist'
  assert_eq "$plist_before" "$(_ug_sha256 <"$plist")" 'the failed off left the plist unchanged'
  [[ -e $loaded ]] || fail 'the failed off stopped the loaded web job'
}

t_63_26() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  sv_switch_scripts
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  export SV_PROXY=8443
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "the fixture route applied ($sv_engine_out)"
  sv_ts_add 8443 /web http://127.0.0.1:9999

  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  local loaded=$SV_ST/loaded/user_$(id -u)_underground_svc_web
  [[ -f $plist ]] || fail 'the fixture did not write the web plist'
  [[ -e $loaded ]] || fail 'the fixture did not load the web job'
  local serve_before paths_before plist_before
  serve_before=$(_ug_sha256 <"$SV_ST/tailscale_serve.json")
  paths_before=$(sv_ts_paths 8443)
  plist_before=$(_ug_sha256 <"$plist")
  assert_eq '/web=http://127.0.0.1:9999' "$paths_before" 'the fixture overwrote the web handler upstream'
  : >"$SV_ST/tailscale.log"

  g63c11_switch 1 off web
  assert_eq 1 "$G63C11_SW_RC" "switching web off fails rollback ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq 1 "$(g63c11_switch_field code)" 'the changed-handler rollback exits 1 in JSON'
  assert_eq switch-rollback "$(g63c11_switch_field id)" 'the changed-handler failure is switch-rollback'
  assert_contains 'rollback failed' "$(g63c11_switch_field text)" 'the changed-handler failure names rollback failed'
  assert_contains 'not confirmed on' "$(g63c11_switch_field text)" 'the changed-handler failure says web was not confirmed on'
  assert_contains 'must not both run' "$(g63c11_switch_field do)" 'the changed-handler failure warns about both services'

  assert_eq '["web"]' "$(g63c11_enabled)" 'the failed off restored web enabled'
  assert_eq web "$(g63c11_applied_route_names)" 'the web route record stays after the changed handler'
  assert_eq 1 "$(g63c11_applied_route_count)" 'one changed-handler route stays recorded'
  assert_eq '/web=http://127.0.0.1:9999' "$(sv_ts_paths 8443)" 'the changed handler upstream is preserved'
  assert_eq "$serve_before" "$(_ug_sha256 <"$SV_ST/tailscale_serve.json")" 'the changed Serve config bytes are unchanged'
  assert_eq "$paths_before" '/web=http://127.0.0.1:9999' 'the captured changed-handler path is still the preserved upstream'
  assert_eq 0 "$(sv_ts_mutations)" 'the failed changed-handler off wrote no Serve route'
  [[ ! -e $SV_DATA/services.switch.json ]] || fail 'the failed changed-handler off recorded a switch'
  [[ -f $plist ]] || fail 'the failed changed-handler off removed the plist'
  assert_eq "$plist_before" "$(_ug_sha256 <"$plist")" 'the failed changed-handler off left the plist unchanged'
  [[ -e $loaded ]] || fail 'the failed changed-handler off stopped the loaded job'
}

t_63_27() {
  g63c11_route_prep_off
  : >"$SV_ST/tailscale_status_fail"
  local uid plist
  uid=$(id -u)
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist

  g63c11_switch 1 on web
  assert_eq 1 "$G63C11_SW_RC" "an unreadable status fails the switch ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq 1 "$(g63c11_switch_field code)" 'the unreadable-status switch exits 1 in JSON'
  assert_eq switch-failed "$(g63c11_switch_field id)" 'the unreadable-status switch is switch-failed'
  assert_contains 'tailscale serve status could not be read' "$(g63c11_switch_field text)" \
    'the unreadable-status failure names the unreadable status'
  assert_contains 'fix the route' "$(g63c11_switch_field do)" 'the unreadable-status failure says to fix the route'
  assert_contains 'rolled back' "$(g63c11_switch_field do)" 'the unreadable-status failure reports the rollback'
  assert_eq '[]' "$(g63c11_enabled)" 'the unreadable-status rollback leaves web off'
  [[ ! -e $plist ]] || fail 'the unreadable-status rollback left the plist'
  [[ ! -e $SV_ST/loaded/user_${uid}_underground_svc_web ]] || fail 'the unreadable-status rollback left web loaded'
  assert_eq '[]' "$(g63c11_applied_routes)" 'the unreadable-status switch records no route'
  assert_eq 0 "$(sv_ts_mutations)" 'the unreadable-status switch makes no Serve mutation'
  [[ ! -e $SV_ST/tailscale_serve.json || ! -s $SV_ST/tailscale_serve.json ]] ||
    fail 'the unreadable-status switch left a Serve config'
  sv_tcp_listener_stop
}

t_63_28() {
  g63c11_route_prep_off
  : >"$SV_ST/tailscale_status_malformed"
  local uid plist
  uid=$(id -u)
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist

  g63c11_switch 1 on web
  assert_eq 1 "$G63C11_SW_RC" "a malformed status fails the switch ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq 1 "$(g63c11_switch_field code)" 'the malformed-status switch exits 1 in JSON'
  assert_eq switch-failed "$(g63c11_switch_field id)" 'the malformed-status switch is switch-failed'
  assert_contains 'tailscale serve status is malformed' "$(g63c11_switch_field text)" \
    'the malformed-status failure names the malformed status'
  assert_contains 'fix the route' "$(g63c11_switch_field do)" 'the malformed-status failure says to fix the route'
  assert_contains 'rolled back' "$(g63c11_switch_field do)" 'the malformed-status failure reports the rollback'
  assert_eq '[]' "$(g63c11_enabled)" 'the malformed-status rollback leaves web off'
  [[ ! -e $plist ]] || fail 'the malformed-status rollback left the plist'
  [[ ! -e $SV_ST/loaded/user_${uid}_underground_svc_web ]] || fail 'the malformed-status rollback left web loaded'
  assert_eq '[]' "$(g63c11_applied_routes)" 'the malformed-status switch records no route'
  assert_eq 0 "$(sv_ts_mutations)" 'the malformed-status switch makes no Serve mutation'
  [[ ! -e $SV_ST/tailscale_serve.json || ! -s $SV_ST/tailscale_serve.json ]] ||
    fail 'the malformed-status switch left a Serve config'
  sv_tcp_listener_stop
}

t_63_29() {
  g63c11_route_prep_off
  : >"$SV_ST/tailscale_nochange"
  local uid plist
  uid=$(id -u)
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist

  g63c11_switch 1 on web
  assert_eq 1 "$G63C11_SW_RC" "a no-op Serve set fails the switch ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq 1 "$(g63c11_switch_field code)" 'the post-write mismatch exits 1 in JSON'
  assert_eq switch-failed "$(g63c11_switch_field id)" 'the post-write mismatch is switch-failed'
  assert_contains 'route /web could not be set' "$(g63c11_switch_field text)" \
    'the post-write mismatch names the route that could not be set'
  assert_contains 'fix the route' "$(g63c11_switch_field do)" 'the post-write mismatch says to fix the route'
  assert_contains 'rolled back' "$(g63c11_switch_field do)" 'the post-write mismatch reports the rollback'
  assert_eq '[]' "$(g63c11_enabled)" 'the post-write mismatch leaves web off'
  [[ ! -e $plist ]] || fail 'the post-write mismatch left the plist'
  [[ ! -e $SV_ST/loaded/user_${uid}_underground_svc_web ]] || fail 'the post-write mismatch left web loaded'
  assert_eq '[]' "$(g63c11_applied_routes)" 'the post-write mismatch records no route'
  assert_eq '' "$(sv_ts_paths 8443)" 'the post-write mismatch leaves no Serve handler'
  grep -q -x -F -- "serve --bg --yes --https=8443 --set-path=/web $G63C11_UPSTREAM" "$SV_ST/tailscale.log" ||
    fail 'the post-write mismatch did not attempt the Serve set'
  sv_tcp_listener_stop
}

t_63_30() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  sv_switch_scripts
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'prep failed'

  mv "$SV_B/tailscale" "$SV_B/tailscale.real" || fail 'cannot move the tailscale stub'
  cat >"$SV_B/tailscale" <<'SH'
#!/bin/bash
if [[ ${1:-} == serve && ${2:-} == status && ${3:-} == --json ]]; then
  raw=$(TAILSCALE_BE_CLI=1 "$SV_B/tailscale.real" "$@") || exit $?
  printf '%s\n' "$raw" | /usr/bin/ruby -rjson -e '
    doc = JSON.parse(STDIN.read)
    doc = {} unless doc.is_a?(Hash)
    doc["Certificates"] = { "mac.example.ts.net" => { "cached" => true } }
    puts JSON.generate(doc)
  '
  exit $?
fi
exec "$SV_B/tailscale.real" "$@"
SH
  chmod 755 "$SV_B/tailscale" || fail 'cannot make the tailscale wrapper executable'

  export SV_PROXY=8443
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "the route applies with a cached certificate ($sv_engine_out)"
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the route is applied with a cached certificate'
  assert_eq 1 "$(g63c11_applied_route_count)" 'the route is recorded with a cached certificate'

  g63c11_switch 1 off web
  assert_eq 0 "$G63C11_SW_RC" "switching web off succeeds with a cached certificate ($G63C11_SW_OUT $(<"$SV_T/sw_cli.err"))"
  assert_eq off "$(g63c11_switch_field state)" 'the switch reports web off'

  local status
  status=$(TAILSCALE_BE_CLI=1 "$SV_B/tailscale" serve status --json) || fail 'cannot read the final serve status'
  printf '%s' "$status" | /usr/bin/ruby -rjson -e '
    doc = JSON.parse(STDIN.read)
    cert = doc.is_a?(Hash) && doc["Certificates"].is_a?(Hash) ? doc["Certificates"]["mac.example.ts.net"] : nil
    abort "cached certificate is missing: #{doc.inspect}" unless cert.is_a?(Hash) && cert["cached"] == true
    web = doc["Web"]
    tcp = doc["TCP"]
    abort "Web handlers remain: #{web.inspect}" unless web.nil? || (web.is_a?(Hash) && web.empty?)
    abort "TCP handlers remain: #{tcp.inspect}" unless tcp.nil? || (tcp.is_a?(Hash) && tcp.empty?)
  ' || fail 'the cached certificate was counted as a route or handlers remain'

  assert_eq '[]' "$(g63c11_applied_routes)" 'the cached-certificate off clears applied routes'
  assert_eq '[]' "$(g63c11_enabled)" 'the cached-certificate off clears enabled'
  local uid plist
  uid=$(id -u)
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  [[ ! -e $plist ]] || fail 'the cached-certificate off left the plist'
  [[ ! -e $SV_ST/loaded/user_${uid}_underground_svc_web ]] || fail 'the cached-certificate off left web loaded'
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/serve-driver.sh" C11.15 cached_certificate_not_counted_as_route
}

t_63_31() {
  sv_fixture
  sv_config
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_tcp_listener_start
  local upstream="http://127.0.0.1:$SV_TCP_LISTENER_PORT"
  sv_route_manifest "$SV_COMMIT" web /web "$upstream"
  sv_switch_scripts
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'prep failed'
  sw7_wrap_order
  local baseline plist
  baseline=$(TAILSCALE_BE_CLI=1 "$SV_B/tailscale" serve status --json) || fail 'cannot read the initial serve status'
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist

  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "the route fixture applied web ($sv_engine_out)"
  assert_eq "/web=$upstream" "$(sv_ts_paths 8443)" 'the route fixture set the web handler'
  [[ -f $plist ]] || fail 'the route fixture did not write the web plist'
  : >"$SV_ST/order.log"

  sv_engine_run "$SV_COMMIT" ''
  assert_eq false "$(sv_has_problem service-route:web)" 'the withdrawal has no service-route problem'
  assert_eq '' "$(sv_ts_paths 8443)" 'the withdrawal removed the Serve route'
  local final
  final=$(TAILSCALE_BE_CLI=1 "$SV_B/tailscale" serve status --json) || fail 'cannot read the final serve status'
  assert_eq "$baseline" "$final" 'the withdrawal restored Serve to its exact baseline'
  assert_eq '[]' "$(g63c11_applied_routes)" 'the withdrawal cleared applied routes'
  [[ ! -e $plist ]] || fail 'the withdrawal left the web plist'
  local uid off_line boot_line
  uid=$(id -u)
  [[ ! -e $SV_ST/loaded/user_${uid}_underground_svc_web ]] || fail 'the withdrawal left web loaded'
  off_line=$(sw7_order_line 'tailscale serve --bg --yes --https=8443 --set-path=/web off') ||
    fail 'the withdrawal did not remove the Serve route'
  boot_line=$(sw7_order_line "launchctl bootout user/$uid/underground.svc.web") ||
    fail 'the withdrawal did not stop the web job'
  [[ $off_line -lt $boot_line ]] || fail 'the job was stopped before its Serve route was removed'

  sv_tcp_listener_stop
  g63_driver_check "$UG_REPO_ROOT/tests/proof-drivers/serve-driver.sh" C11.16 withdrawal_stopped_job_restored_serve_before_teardown
}
