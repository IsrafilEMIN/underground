# shellcheck shell=bash

sv_marker_program() {
  printf '#!/bin/sh\nprintf "ran\\n" >> "%s"\n' "$SV_T/receipt" >"$1" || fail 'write the receiver'
}

sv_agent_request() {
  local runner=$1
  shift
  SV_RUN_RC=0
  SV_AS=agent /usr/bin/ruby -r "$SV_T/etc.rb" "$runner" "$@" >"$SV_T/run.out" 2>"$SV_T/run.err" || SV_RUN_RC=$?
}

t_50_77() {
  sv_runner_fixture
  sv_marker_program "$SV_ROOT/prog.sh"
  local svc
  svc=$(sv_agent_service 30)
  SV_ROOT=$SV_ROOT/other SV_SERVICES="$svc" /usr/bin/ruby "$SV_T/manifest.rb" || fail 'write the mismatched manifest'
  sv_agent_request "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --json ask
  assert_eq 2 "$SV_RUN_RC" 'refuse a manifest for another folder'
  assert_contains 'this account cannot run' "$(sv_jget stderr <"$SV_T/run.out")" 'name the account refusal'
  [[ ! -e $SV_T/receipt && ! -e $SV_AGENT_HOME/.local/state/underground/services/ask.json ]] || fail 'a mismatched manifest started a run'
  sv_runner_run "$svc" --json ask
  assert_eq 0 "$SV_RUN_RC" 'accept the same service with the matching folder'
  assert_eq ran "$(<"$SV_T/receipt")" 'the matching service reached the receiver'
}

t_50_78() {
  sv_runner_fixture
  sv_marker_program "$SV_ROOT/prog.sh"
  chmod 644 "$SV_ROOT/prog.sh" || fail 'remove execute permission'
  sv_runner_run "$(sv_agent_service 30)" --json ask
  assert_eq 2 "$SV_RUN_RC" 'refuse a non-executable program'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(STDIN.read)
    abort unless d.fetch("child_exit").nil? && d.fetch("stderr").include?("program could not be started")
  ' <"$SV_T/run.out" || fail 'report a start refusal without a child exit'
  [[ ! -e $SV_T/receipt ]] || fail 'the non-executable program ran'
}

t_50_79() {
  TMPDIR=/private/tmp sv_fixture
  export SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1
  unset SV_PROXY
  local prog=$SV_STORE/$SV_COMMIT/bin/run runner=$UG_REPO_ROOT/core/bin/ug-run
  mkdir -p "$SV_STORE/$SV_COMMIT/bin"
  chmod 755 "$SV_STORE/$SV_COMMIT" "$SV_STORE/$SV_COMMIT/bin"
  sv_marker_program "$prog"
  chmod 555 "$prog"
  cat >"$SV_STORE/services-agent.json" <<JSON
{"format":1,"commit":"$SV_COMMIT","account":{"name":"underground","owner":"owner","folder":"$SV_ROOT"},"services":[{"name":"ask","as":"agent","when_kind":"on_call","argv":["$prog"],"paths":["$prog"],"limit":30,"allowed_args":[],"enabled":true,"held":false}]}
JSON
  chmod 444 "$SV_STORE/services-agent.json"
  chmod 777 "$SV_ROOT" || fail 'open the protected folder'
  sv_agent_request "$runner" --root "$SV_ROOT" ask
  chmod 755 "$SV_ROOT" || fail 'close the protected folder'
  assert_eq 77 "$SV_RUN_RC" 'an open protected folder blocks a start'
  assert_contains "protected folder $SV_ROOT is open to group or others" "$(<"$SV_T/run.err")" 'name the open wall'
  [[ ! -e $SV_T/receipt ]] || fail 'the open wall allowed a start'
  sv_agent_request "$runner" --root "$SV_ROOT" ask
  assert_eq 0 "$SV_RUN_RC" "the repaired wall permits the start ($(<"$SV_T/run.err"))"
  assert_eq ran "$(<"$SV_T/receipt")" 'the service ran after repair'
}

t_50_80() {
  sv_runner_fixture
  sv_marker_program "$SV_ROOT/prog.sh"
  local i args=()
  for ((i=0; i<51; i++)); do args+=(--status); done
  sv_runner_run "$(sv_agent_service 30)" --json ask "${args[@]}"
  assert_eq 2 "$SV_RUN_RC" 'refuse 51 individually allowed arguments'
  assert_contains 'too many arguments' "$(sv_jget stderr <"$SV_T/run.out")" 'name the count limit'
  [[ ! -e $SV_T/receipt ]] || fail 'too many arguments reached the receiver'
}

sv_invalid_delivery() {
  csy_install
  local repo=$CS_DIR/input current=$CS_ROOT/config/current
  export GIT_AUTHOR_NAME=example GIT_AUTHOR_EMAIL=example@example.org GIT_COMMITTER_NAME=example GIT_COMMITTER_EMAIL=example@example.org
  git init -q --bare "$CS_DIR/server.git" && git init -q -b next "$repo" || fail 'create local repositories'
  printf 'places: [{from: run}]\n' >"$repo/places.yml"
  printf '#!/bin/sh\nexit 0\n' >"$repo/run"
  chmod 755 "$repo/run"
  cat >"$repo/services.yml" <<YAML
services:
  - name: ask
    run: ["store:run"]
    when: on call
    $1
YAML
  git -C "$repo" add . && git -C "$repo" commit -qm service && git -C "$repo" push -q "$CS_DIR/server.git" next || fail 'publish local service'
  csy_run --json
  assert_eq 78 "$CS_RC" "refuse $1 ($CS_OUT)"
  assert_eq services-invalid "$(sv_jget id <<<"$CS_OUT")" 'identify the invalid service'
  assert_contains "$2" "$(sv_jget text <<<"$CS_OUT")" 'name the invalid setting'
  [[ ! -L $current && ! -e $current && ! -e $CS_ROOT/config/services-agent.json ]] || fail 'the invalid service was delivered'
}

t_50_81() {
  sv_invalid_delivery 'allowed_args: ["[unclosed"]' 'invalid regular expression'
}

t_50_82() {
  sv_invalid_delivery 'limit: 999h' 'limit is too large'
}

t_50_83() {
  sv_runner_fixture
  local svc state=$SV_AGENT_HOME/.local/state/underground pid i
  svc=$(sv_agent_service 1)
  cat >"$SV_ROOT/prog.sh" <<SH
#!/bin/sh
printf 'started\n' >"$SV_T/receipt"
sleep 30 &
echo \$! >"$SV_T/pid"
exec sleep 30
SH
  sv_runner_run "$svc" --json ask
  assert_eq 124 "$SV_RUN_RC" 'the time limit stops the service'
  assert_eq started "$(<"$SV_T/receipt")" 'the pre-timeout effect remains'
  pid=$(<"$SV_T/pid")
  [[ $pid =~ ^[1-9][0-9]*$ ]] || fail 'the service did not record its descendant'
  for ((i=0; i<20; i++)); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  if kill -0 "$pid" 2>/dev/null; then fail 'the descendant survived the timeout'; fi
  sv_run_result "$SV_T/run.out" attention 124 124 true timeout 'the runner timed out'
  /usr/bin/ruby -rjson -e '
    run, state = ARGV.map { |path| JSON.parse(File.read(path)) }
    abort unless run.values_at("runner_exit", "child_exit") == [124, 124]
    abort unless state.values_at("timeout", "runs", "failures") == [true, 1, 1]
    pending = state["pending"]
    abort unless pending.is_a?(Hash) && pending["reason"] == "timeout" && pending["exit"] == 124
    abort unless pending["generation"].is_a?(Integer) && state["last_exit"].nil?
  ' "$SV_T/run.out" "$state/services/ask.json" || fail 'record one timed-out uncertain side effect'
  assert_contains 'service ask timed out' "$(<"$state/log.jsonl")" 'log the timeout'
  sv_runner_run "$svc" ask
  assert_eq 76 "$SV_RUN_RC" 'a timed-out side effect blocks a blind repeat'
  assert_contains 'effect uncertain' "$(<"$SV_T/run.err")" 'the timeout repeat refusal names the uncertainty'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["runs"]' "$state/services/ask.json")" 'the refused repeat added no run'
  printf '#!/bin/sh\nexec sleep 30\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  local svc2
  svc2=$(printf '%s' "$svc" | sed 's/"name":"ask"/"name":"ask2"/')
  sv_runner_run "$svc2" ask2
  assert_eq 124 "$SV_RUN_RC" 'plain timeout exits 124 with independent state'
  assert_contains 'exceeded its time limit' "$(<"$SV_T/run.err")" 'plain stderr explains the timeout'
}

t_50_84() {
  sv_runner_fixture
  sv_marker_program "$SV_ROOT/prog.sh"
  sv_config
  printf 'alert: ["%s/missing-notifier"]\n' "$SV_T" >>"$SV_T/host.yml"
  chmod 644 "$SV_T/host.yml"
  SV_SERVICES="$(sv_agent_service 30)" /usr/bin/ruby "$SV_T/manifest.rb" || fail 'write the agent manifest'
  sv_agent_request "$SV_CORE/bin/ug-run" --config "$SV_T/host.yml" --json ask --status
  assert_eq 0 "$SV_RUN_RC" 'a missing notifier does not block a service'
  sv_run_result "$SV_T/run.out" ok 0 0 false '' 'service success without a notifier'
  assert_eq '' "$(<"$SV_T/run.err")" 'no notifier error on stderr'
  assert_eq '' "$(sv_jget stderr <"$SV_T/run.out")" 'no notifier error in JSON'
  printf 'ran\n' | cmp -s - "$SV_T/receipt" || fail 'the receiver must see exactly one request'
}

t_50_85() {
  sv_runner_fixture
  export SV_AS=owner
  local arg="status;printf second > $SV_T/second" svc
  svc='[{"name":"ask","as":"owner","when_kind":"on_call","allowed_args":[".+"],"limit":30,"argv":["'$SV_ROOT/prog.sh'"],"paths":[],"enabled":true,"held":false}]'
  printf '#!/bin/sh\nprintf "%%s\\n" "$1" >> "%s"\n' "$SV_T/receipt" >"$SV_ROOT/prog.sh"
  sv_runner_run "$svc" --json ask "$arg"
  assert_eq 0 "$SV_RUN_RC" 'allow the literal argument'
  assert_eq 0 "$(sv_jget child_exit <"$SV_T/run.out")" 'the receiver succeeded'
  printf '%s\n' "$arg" | cmp -s - "$SV_T/receipt" || fail 'the receiver must see exactly one literal argument line'
  [[ ! -e $SV_T/second ]] || fail 'the shell interpreted a service argument'
}

t_50_91() {
  sv_invalid_delivery 'route: /one/' 'route must be a plain subpath'
}
