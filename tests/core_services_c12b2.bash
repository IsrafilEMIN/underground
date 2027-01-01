# shellcheck shell=bash

sv_json_top_keys() {
  local file=$1 keys=$2 why=$3
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    abort "top-level keys are #{(d.is_a?(Hash) ? d.keys : d.class).inspect}" unless d.is_a?(Hash) && d.keys.sort == ARGV[1].split(",").sort
  ' "$file" "$keys" || fail "$why: top-level fields changed"
}

sv_result_envelope() {
  local file=$1 program=$2 state=$3 why=$4
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    r = d["result"]
    abort "result is missing" unless r.is_a?(Hash)
    abort "result keys are #{r.keys.inspect}" unless r.keys.sort == %w[facts format messages program state].sort
    abort "result format is #{r["format"].inspect}" unless r["format"] == 1
    abort "result program is #{r["program"].inspect}" unless r["program"] == ARGV[1]
    abort "result state is #{r["state"].inspect}" unless r["state"] == ARGV[2]
    facts = r["facts"]
    abort "facts is not a list" unless facts.is_a?(Array)
    facts.each do |f|
      abort "fact shape is #{f.inspect}" unless f.is_a?(Hash) && f.keys.sort == %w[name text] &&
        f["name"].is_a?(String) && !f["name"].empty? && f["text"].is_a?(String)
    end
    names = facts.map { |f| f["name"] }
    abort "fact names repeat" unless names.uniq.length == names.length
    msgs = r["messages"]
    abort "messages is not a list" unless msgs.is_a?(Array)
    msgs.each do |m|
      abort "message shape is #{m.inspect}" unless m.is_a?(Hash) && m.keys.sort == %w[do id text] &&
        m["id"].is_a?(String) && !m["id"].empty? && m["text"].is_a?(String) && !m["text"].empty? &&
        m["do"].is_a?(String) && !m["do"].empty?
    end
  ' "$file" "$program" "$state" || fail "$why: result envelope is wrong"
}

sv_run_result() {
  local file=$1 state=$2 runner=$3 child=$4 timed=$5 msg=$6 why=$7
  sv_result_envelope "$file" ug-run "$state" "$why"
  /usr/bin/ruby -rjson -e '
    r = JSON.parse(File.read(ARGV[0]))["result"]
    facts = r["facts"].inject({}) { |h, f| h[f["name"]] = f["text"]; h }
    want = { "runner_exit" => ARGV[2], "child_exit" => ARGV[3], "timed_out" => ARGV[4] }
    abort "facts are #{facts.inspect}" unless facts == want
    known = {
      "runner-failed" => { "id" => "runner-failed", "text" => "the runner could not complete the request", "do" => "check the command and service settings" },
      "child-failed" => { "id" => "child-failed", "text" => "the service returned a nonzero exit", "do" => "check the service log" },
      "timeout" => { "id" => "timeout", "text" => "the service exceeded its time limit", "do" => "check the service log and time limit" }
    }
    unless ARGV[5].empty?
      abort "unknown expected message #{ARGV[5]}" unless known.key?(ARGV[5])
    end
    want_messages = ARGV[5].empty? ? [] : [known[ARGV[5]]]
    abort "messages are #{r["messages"].inspect}" unless r["messages"] == want_messages
  ' "$file" "$state" "$runner" "$child" "$timed" "$msg" || fail "$why: result facts or messages are wrong"
}

sv_switch_result() {
  local file=$1 state=$2 code=$3 kind=$4 value=$5 msg=$6 why=$7
  sv_result_envelope "$file" ug-switch "$state" "$why"
  /usr/bin/ruby -rjson -e '
    r = JSON.parse(File.read(ARGV[0]))["result"]
    facts = r["facts"].inject({}) { |h, f| h[f["name"]] = f["text"]; h }
    want = { "exit" => ARGV[2] }
    case ARGV[3]
    when "enabled_count", "service_state" then want[ARGV[3]] = ARGV[4]
    when "none" then nil
    else abort "bad expected fact kind #{ARGV[3]}"
    end
    abort "facts are #{facts.inspect}" unless facts == want
    failed = { "id" => "switch-failed", "text" => "the switch request failed", "do" => "check the settings and service state before retrying" }
    unless ARGV[5].empty? || ARGV[5] == "switch-failed"
      abort "bad expected message #{ARGV[5]}"
    end
    want_messages = ARGV[5].empty? ? [] : [failed]
    abort "messages are #{r["messages"].inspect}" unless r["messages"] == want_messages
  ' "$file" "$state" "$code" "$kind" "$value" "$msg" || fail "$why: result facts or messages are wrong"
}

sv_result_clean() {
  local file=$1 why=$2
  shift 2
  /usr/bin/ruby -rjson -e '
    result = JSON.generate(JSON.parse(File.read(ARGV[0]))["result"])
    ARGV.drop(2).each do |token|
      abort "result leaked #{token.inspect}" if !token.empty? && result.include?(token)
    end
  ' "$file" "$why" "$@" || fail "$why: result contains external text"
}

sv_switch_cli() {
  local rc=0
  SV_CLI_OUT=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" "$@" 2>"$SV_T/sw_cli.err") || rc=$?
  SV_CLI_RC=$rc
  printf '%s' "$SV_CLI_OUT" >"$SV_T/sw_cli.out"
}

t_50_60() {
  sv_runner_fixture
  local svc raw
  svc=$(sv_agent_service 1 | sed 's/"name":"ask"/"name":"svc7f3a"/')
  export SV_AS=agent

  sv_runner_run "$svc" --json svc7f3a job-secretarg
  assert_eq 0 "$SV_RUN_RC" "json on-call run succeeds ($(<"$SV_T/run.err"))"
  sv_json_top_keys "$SV_T/run.out" 'runner_exit,child_exit,stdout,stderr,result' 'ug-run success top-level fields'
  assert_eq 0 "$(sv_jget runner_exit <"$SV_T/run.out")" 'ug-run success legacy runner_exit'
  assert_eq 0 "$(sv_jget child_exit <"$SV_T/run.out")" 'ug-run success legacy child_exit'
  assert_eq '' "$(sv_jget stderr <"$SV_T/run.out")" 'ug-run success legacy stderr'
  assert_contains 'args:job-a job-secretarg' "$(sv_jget stdout <"$SV_T/run.out")" 'ug-run success legacy stdout'
  sv_run_result "$SV_T/run.out" ok 0 0 false '' 'ug-run success result'
  sv_result_clean "$SV_T/run.out" 'ug-run success result' 'svc7f3a' 'job-secretarg'

  cat >"$SV_ROOT/prog.sh" <<'SH'
#!/bin/sh
printf 'child-out-7f3a\n'
printf 'child-err-7f3a\n' >&2
exit 3
SH
  chmod 755 "$SV_ROOT/prog.sh"
  sv_runner_run "$svc" --json svc7f3a job-secretarg
  assert_eq 0 "$SV_RUN_RC" 'json child failure exits with the runner code'
  sv_json_top_keys "$SV_T/run.out" 'runner_exit,child_exit,stdout,stderr,result' 'ug-run child failure top-level fields'
  assert_eq 0 "$(sv_jget runner_exit <"$SV_T/run.out")" 'ug-run child failure legacy runner_exit'
  assert_eq 3 "$(sv_jget child_exit <"$SV_T/run.out")" 'ug-run child failure legacy child_exit'
  assert_contains 'child-out-7f3a' "$(sv_jget stdout <"$SV_T/run.out")" 'ug-run child failure legacy stdout'
  assert_contains 'child-err-7f3a' "$(sv_jget stderr <"$SV_T/run.out")" 'ug-run child failure legacy stderr'
  sv_run_result "$SV_T/run.out" attention 0 3 false child-failed 'ug-run child failure result'
  sv_result_clean "$SV_T/run.out" 'ug-run child failure result' 'svc7f3a' 'job-secretarg' 'child-out-7f3a' 'child-err-7f3a'

  sv_runner_run "$svc" svc7f3a job-secretarg
  assert_eq 3 "$SV_RUN_RC" 'plain child failure exits with the child code'
  assert_eq 'child-out-7f3a' "$(<"$SV_T/run.out")" 'plain stdout is child output'
  assert_eq 'child-err-7f3a' "$(<"$SV_T/run.err")" 'plain stderr is child error'
  [[ $(<"$SV_T/run.out") != *'"result"'* ]] || fail 'plain run added a result object'

  local code state=$SV_AGENT_HOME/.local/state/underground/services/svc7f3a.json
  for code in 2 124; do
    printf '#!/bin/sh\nexit %s\n' "$code" >"$SV_ROOT/prog.sh"
    sv_runner_run "$svc" --json svc7f3a
    assert_eq 0 "$SV_RUN_RC" "silent exit $code is not a runner failure"
    /usr/bin/ruby -rjson -e '
      run, state = ARGV.take(2).map { |path| JSON.parse(File.read(path)) }
      code = Integer(ARGV.last)
      abort unless run.values_at("runner_exit", "child_exit", "stdout", "stderr") == [0, code, "", ""]
      abort unless state.values_at("timeout", "last_exit") == [false, code]
    ' "$SV_T/run.out" "$state" "$code" || fail "report and store silent child exit $code without a timeout"
    sv_run_result "$SV_T/run.out" attention 0 "$code" false child-failed "silent child exit $code"
  done

  sv_runner_run "$svc" --json svc7f3a bad7f3a
  assert_eq 2 "$SV_RUN_RC" 'a disallowed argument is refused'
  sv_json_top_keys "$SV_T/run.out" 'runner_exit,child_exit,stdout,stderr,result' 'ug-run refusal top-level fields'
  assert_eq 2 "$(sv_jget runner_exit <"$SV_T/run.out")" 'ug-run refusal legacy runner_exit'
  assert_eq nil "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["child_exit"].inspect' "$SV_T/run.out")" 'ug-run refusal legacy child_exit stays nil'
  assert_eq '' "$(sv_jget stdout <"$SV_T/run.out")" 'ug-run refusal legacy stdout'
  raw=$(sv_jget stderr <"$SV_T/run.out")
  assert_contains 'argument is not allowed' "$raw" 'ug-run refusal legacy stderr'
  sv_run_result "$SV_T/run.out" attention 2 unknown false runner-failed 'ug-run refusal result'
  sv_result_clean "$SV_T/run.out" 'ug-run refusal result' 'svc7f3a' 'bad7f3a' "$raw"

  sv_runner_run "$svc" --json --unknown7f3a
  assert_eq 64 "$SV_RUN_RC" 'an unknown option is refused'
  sv_json_top_keys "$SV_T/run.out" 'runner_exit,child_exit,stdout,stderr,result' 'ug-run option refusal top-level fields'
  assert_eq 64 "$(sv_jget runner_exit <"$SV_T/run.out")" 'ug-run option refusal legacy runner_exit'
  assert_eq nil "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["child_exit"].inspect' "$SV_T/run.out")" 'ug-run option refusal legacy child_exit stays nil'
  raw=$(sv_jget stderr <"$SV_T/run.out")
  assert_contains '--unknown7f3a' "$raw" 'ug-run option refusal legacy stderr names the option'
  sv_run_result "$SV_T/run.out" attention 64 unknown false runner-failed 'ug-run option refusal result'
  sv_result_clean "$SV_T/run.out" 'ug-run option refusal result' '--unknown7f3a' "$raw"

  printf '#!/bin/sh\nsleep 5\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  sv_runner_run "$svc" --json svc7f3a job-secretarg
  assert_eq 124 "$SV_RUN_RC" 'json timeout exits 124'
  sv_json_top_keys "$SV_T/run.out" 'runner_exit,child_exit,stdout,stderr,result' 'ug-run timeout top-level fields'
  assert_eq 124 "$(sv_jget runner_exit <"$SV_T/run.out")" 'ug-run timeout legacy runner_exit'
  assert_eq 124 "$(sv_jget child_exit <"$SV_T/run.out")" 'ug-run timeout legacy child_exit'
  assert_eq '' "$(sv_jget stdout <"$SV_T/run.out")" 'ug-run timeout legacy stdout'
  assert_eq '' "$(sv_jget stderr <"$SV_T/run.out")" 'ug-run timeout legacy stderr'
  sv_run_result "$SV_T/run.out" attention 124 124 true timeout 'ug-run timeout result'
  sv_result_clean "$SV_T/run.out" 'ug-run timeout result' 'svc7f3a' 'job-secretarg'
}

t_50_61() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  local name=svc7f3a out raw raw_do
  sv_manifest "$SV_COMMIT" "$(sv_service_json "$name" 'at 01:02' owner)"
  sv_switch_scripts
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'

  sv_switch_cli --json status
  assert_eq 0 "$SV_CLI_RC" "ug-switch json status succeeds ($(<"$SV_T/sw_cli.err"))"
  sv_json_top_keys "$SV_T/sw_cli.out" 'format,enabled,commit,routes,result' 'ug-switch status top-level fields'
  assert_eq 1 "$(sv_jget format <"$SV_T/sw_cli.out")" 'ug-switch status legacy format'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_T/sw_cli.out")" 'ug-switch status legacy enabled'
  assert_eq "$SV_COMMIT" "$(sv_jget commit <"$SV_T/sw_cli.out")" 'ug-switch status legacy commit'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_T/sw_cli.out")" 'ug-switch status legacy routes'
  sv_switch_result "$SV_T/sw_cli.out" ok 0 enabled_count 0 '' 'ug-switch status result'
  sv_result_clean "$SV_T/sw_cli.out" 'ug-switch status result' "$name" "$SV_COMMIT"

  sv_switch_cli --json on "$name"
  assert_eq 0 "$SV_CLI_RC" "ug-switch json on succeeds ($(<"$SV_T/sw_cli.err"))"
  sv_json_top_keys "$SV_T/sw_cli.out" 'format,service,state,old,result' 'ug-switch on top-level fields'
  assert_eq 1 "$(sv_jget format <"$SV_T/sw_cli.out")" 'ug-switch on legacy format'
  assert_eq "$name" "$(sv_jget service <"$SV_T/sw_cli.out")" 'ug-switch on legacy service'
  assert_eq on "$(sv_jget state <"$SV_T/sw_cli.out")" 'ug-switch on legacy state'
  assert_eq '' "$(sv_jget old <"$SV_T/sw_cli.out")" 'ug-switch on legacy old'
  sv_switch_result "$SV_T/sw_cli.out" ok 0 service_state on '' 'ug-switch on result'
  sv_result_clean "$SV_T/sw_cli.out" 'ug-switch on result' "$name"

  sv_switch_cli --json status
  assert_eq 0 "$SV_CLI_RC" "ug-switch json status after on succeeds ($(<"$SV_T/sw_cli.err"))"
  assert_eq "$name" "$(sv_jget enabled <"$SV_T/sw_cli.out")" 'ug-switch status legacy enabled after on'
  sv_switch_result "$SV_T/sw_cli.out" ok 0 enabled_count 1 '' 'ug-switch status after on result'
  sv_result_clean "$SV_T/sw_cli.out" 'ug-switch status after on result' "$name" "$SV_COMMIT"

  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" status 2>"$SV_T/sw_cli.err") ||
    fail "plain ug-switch status failed: $(<"$SV_T/sw_cli.err")"
  assert_eq "services on: $name" "$out" 'plain ug-switch status keeps its text'

  sv_switch_cli --json on "$name"
  assert_eq 2 "$SV_CLI_RC" 'switching an enabled service on is refused'
  sv_json_top_keys "$SV_T/sw_cli.out" 'format,code,id,text,do,result' 'ug-switch refusal top-level fields'
  assert_eq 1 "$(sv_jget format <"$SV_T/sw_cli.out")" 'ug-switch refusal legacy format'
  assert_eq 2 "$(sv_jget code <"$SV_T/sw_cli.out")" 'ug-switch refusal legacy code'
  assert_eq switch-refused "$(sv_jget id <"$SV_T/sw_cli.out")" 'ug-switch refusal legacy id'
  assert_eq "service $name is already on" "$(sv_jget text <"$SV_T/sw_cli.out")" 'ug-switch refusal legacy text'
  assert_eq 'nothing was changed' "$(sv_jget do <"$SV_T/sw_cli.out")" 'ug-switch refusal legacy do'
  raw=$(sv_jget text <"$SV_T/sw_cli.out")
  raw_do=$(sv_jget do <"$SV_T/sw_cli.out")
  sv_switch_result "$SV_T/sw_cli.out" attention 2 none '' switch-failed 'ug-switch refusal result'
  sv_result_clean "$SV_T/sw_cli.out" 'ug-switch refusal result' "$name" "$raw" "$raw_do"

  sv_switch_cli --json off "$name"
  assert_eq 0 "$SV_CLI_RC" "ug-switch json off succeeds ($(<"$SV_T/sw_cli.err"))"
  sv_json_top_keys "$SV_T/sw_cli.out" 'format,service,state,old,result' 'ug-switch off top-level fields'
  assert_eq 1 "$(sv_jget format <"$SV_T/sw_cli.out")" 'ug-switch off legacy format'
  assert_eq "$name" "$(sv_jget service <"$SV_T/sw_cli.out")" 'ug-switch off legacy service'
  assert_eq off "$(sv_jget state <"$SV_T/sw_cli.out")" 'ug-switch off legacy state'
  assert_eq '' "$(sv_jget old <"$SV_T/sw_cli.out")" 'ug-switch off legacy old'
  sv_switch_result "$SV_T/sw_cli.out" ok 0 service_state off '' 'ug-switch off result'
  sv_result_clean "$SV_T/sw_cli.out" 'ug-switch off result' "$name"

  sv_switch_cli --json on missing7f3a
  assert_eq 78 "$SV_CLI_RC" 'switching an undeclared service is refused'
  sv_json_top_keys "$SV_T/sw_cli.out" 'format,code,id,text,do,result' 'ug-switch missing service top-level fields'
  assert_eq 1 "$(sv_jget format <"$SV_T/sw_cli.out")" 'ug-switch missing service legacy format'
  assert_eq 78 "$(sv_jget code <"$SV_T/sw_cli.out")" 'ug-switch missing service legacy code'
  assert_eq switch-settings "$(sv_jget id <"$SV_T/sw_cli.out")" 'ug-switch missing service legacy id'
  raw=$(sv_jget text <"$SV_T/sw_cli.out")
  assert_contains 'missing7f3a' "$raw" 'ug-switch missing service legacy text names the service'
  raw_do=$(sv_jget do <"$SV_T/sw_cli.out")
  sv_switch_result "$SV_T/sw_cli.out" attention 78 none '' switch-failed 'ug-switch missing service result'
  sv_result_clean "$SV_T/sw_cli.out" 'ug-switch missing service result' 'missing7f3a' "$raw" "$raw_do"
}
