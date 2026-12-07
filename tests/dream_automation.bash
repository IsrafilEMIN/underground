# shellcheck shell=bash

da_tz() {
  local link
  link=$(readlink /etc/localtime 2>/dev/null) || link=
  case $link in
    */zoneinfo/*) printf '%s\n' "${link##*/zoneinfo/}" ;;
  esac
}

da_fixture() {
  ug_mktemp_dir
  da_home=$UG_TMPDIR/agent-home
  da_root=$UG_TMPDIR/root
  da_code=$da_root/code
  da_store=$UG_TMPDIR/automations.json
  da_session=$UG_TMPDIR/session.json
  da_calls=$UG_TMPDIR/opencode.calls
  da_launchd=$UG_TMPDIR/launchd.plist
  mkdir -p "$da_code/bin" "$da_home" "$da_root/logs" || fail 'cannot make the dream automation fixture'
  da_code=$(cd "$da_code" && pwd -P) || fail 'cannot resolve the fixture code dir'
  cp "$UG_REPO_ROOT/host/agent/agent-dream-automation" "$da_code/agent-dream-automation" ||
    fail 'cannot copy agent-dream-automation'
  chmod +x "$da_code/agent-dream-automation"
  da_cmd="/bin/bash $da_code/agent-dream >>$da_root/logs/agent-dream.log 2>&1"
  printf 'root=%s\nagent_home=%s\nagent_user=%s\ndream=opencode\n' "$da_root" "$da_home" "$(id -un)" >"$da_code/facts" ||
    fail 'cannot write the fixture facts'
  printf '{"data":[]}\n' >"$da_store" || fail 'cannot write the empty automation store'
  cat >"$da_code/bin/launchctl" <<'STUB'
#!/bin/bash
[[ ${1:-} == print && ${2:-} == system/com.underground.agent-dream ]]
STUB
  chmod +x "$da_code/bin/launchctl"
  cat >"$da_code/bin/opencode" <<'STUB'
#!/bin/bash
set -euo pipefail
store=${UG_TEST_STORE:?}
session=${UG_TEST_SESSION:?}
calls=${UG_TEST_CALLS:?}
printf '%s\n' "$*" >>"$calls"
[[ ${1:-} == api ]] || exit 2
shift
method=${1:-}
path=${2:-}
shift 2 || true
now=$(date +%s)
case "$method $path" in
  'get /api/experimental/automation')
    cat "$store"
    ;;
  'post /api/experimental/automation')
    [[ -z ${UG_TEST_FAIL_CREATE:-} ]] || exit 9
    data=
    while (($#)); do
      case $1 in
        --data) data=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    id="aut_$(wc -l <"$calls" | tr -d ' ')"
    dir=$(/usr/bin/jq -r '.data.location.directory // ""' "$session")
    /usr/bin/jq --argjson entry "$data" --arg id "$id" --arg dir "$dir" --argjson now "$now" \
      '.data += [$entry + {id: $id, projectID: "p", directory: $dir, tz: ($entry.trigger.tz // "UTC"), status: "active", runCount: 0, time: {created: $now, updated: $now}}]' \
      "$store" >"$store.new"
    mv "$store.new" "$store"
    printf '{"data":{"id":"%s"}}\n' "$id"
    ;;
  'get /api/session/'*)
    [[ -f $session ]] || exit 1
    cat "$session"
    ;;
  'post /api/session')
    data=
    while (($#)); do
      case $1 in
        --data) data=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    /usr/bin/jq -n --argjson data "$data" --argjson now "$now" \
      '{data: ($data + {time: {created: $now, updated: $now}})}' >"$session"
    ;;
  'post /api/session/'*'/move')
    [[ -z ${UG_TEST_FAIL_MOVE:-} ]] || exit 9
    data=
    while (($#)); do
      case $1 in
        --data) data=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    /usr/bin/jq --argjson data "$data" --argjson now "$now" \
      '.data.location.directory = $data.directory | .data.time.updated = $now' "$session" >"$session.new"
    mv "$session.new" "$session"
    ;;
  'patch /api/session/'*)
    data=
    while (($#)); do
      case $1 in
        --data) data=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    /usr/bin/jq --argjson data "$data" --argjson now "$now" \
      'if $data.archived then .data.time.archived = $now else del(.data.time.archived) end | .data.time.updated = $now' \
      "$session" >"$session.new"
    mv "$session.new" "$session"
    ;;
  'delete /api/experimental/automation/'*)
    id=${path##*/}
    /usr/bin/jq --arg id "$id" '.data |= map(select(.id != $id))' "$store" >"$store.new"
    mv "$store.new" "$store"
    ;;
  'post /api/experimental/automation/'*'/resume')
    id=${path#/api/experimental/automation/}
    id=${id%/resume}
    /usr/bin/jq --arg id "$id" '.data |= map(if .id == $id then .status = "active" else . end)' "$store" >"$store.new"
    mv "$store.new" "$store"
    ;;
  *)
    printf 'refused: %s %s\n' "$method" "$path" >&2
    exit 2
    ;;
esac
STUB
  chmod +x "$da_code/bin/opencode"
}

da_session_seed() {
  local dir=$1 archived=${2:-1}
  if ((archived)); then
    /usr/bin/jq -n --arg dir "$dir" --argjson now "$(date +%s)" \
      '{data: {id: "ses_underground_dream", title: "underground nightly dream", location: {directory: $dir}, time: {created: $now, updated: $now, archived: $now}}}' \
      >"$da_session"
  else
    /usr/bin/jq -n --arg dir "$dir" --argjson now "$(date +%s)" \
      '{data: {id: "ses_underground_dream", title: "underground nightly dream", location: {directory: $dir}, time: {created: $now, updated: $now}}}' \
      >"$da_session"
  fi
}

da_entry() {
  local id=$1 name=$2 session_id=$3 status=$4 cron=$5
  /usr/bin/jq -n --arg id "$id" --arg name "$name" --arg session "$session_id" --arg status "$status" \
    --arg cron "$cron" --arg dir "$da_home" --arg command "$da_cmd" --arg tz "$(da_tz)" '
    {id: $id, name: $name, projectID: "p", directory: $dir, sessionID: $session,
     trigger: ({type: "cron", cron: $cron} + (if $tz == "" then {} else {tz: $tz} end)),
     action: {type: "shell", command: $command},
     status: $status, runCount: 0, time: {created: 0, updated: 0}}'
}

da_seed() {
  local id=$1 name=$2 session_id=$3 status=$4 cron=$5
  da_entry "$id" "$name" "$session_id" "$status" "$cron" >"$da_store.tmp"
  /usr/bin/jq -n --slurpfile entry "$da_store.tmp" '{data: [$entry[0]]}' >"$da_store"
}

da_append() {
  local entry=$1
  /usr/bin/jq --argjson entry "$entry" '.data += [$entry]' "$da_store" >"$da_store.new"
  mv "$da_store.new" "$da_store"
}

da_run() {
  da_rc=0
  da_out=$(env -i HOME="$da_home" PATH="$da_code/bin:/usr/bin:/bin" \
    UG_TEST_STORE="$da_store" UG_TEST_SESSION="$da_session" UG_TEST_CALLS="$da_calls" \
    UG_TEST_FAIL_CREATE="${da_fail_create:-}" UG_TEST_FAIL_MOVE="${da_fail_move:-}" \
    UG_DREAM_LAUNCHD_PLIST="$da_launchd" \
    "$da_code/agent-dream-automation" "$1" 2>"$UG_TMPDIR/err") || da_rc=$?
  da_err=$(cat "$UG_TMPDIR/err")
}

da_count() { /usr/bin/jq '.data | length' "$da_store"; }
da_posts() { /usr/bin/grep -c '^api post /api/experimental/automation ' "$da_calls" 2>/dev/null || true; }
da_deletes() { /usr/bin/grep -c '^api delete /api/experimental/automation' "$da_calls" 2>/dev/null || true; }

t_16_1() {
  da_fixture
  da_run ensure
  assert_eq 0 "$da_rc" "the dream automation is created ($da_err)"
  assert_eq 'created the opencode automation for 04:00 daily; created the nightly dream session' "$da_out" \
    'the first ensure creates the session and the automation'
  assert_eq 1 "$(da_count)" 'one automation exists'
  assert_eq 'underground nightly dream' "$(/usr/bin/jq -r '.data[0].name' "$da_store")" 'the automation has the stable name'
  assert_eq ses_underground_dream "$(/usr/bin/jq -r '.data[0].sessionID' "$da_store")" 'the automation runs in the dedicated session'
  assert_eq "$da_home" "$(/usr/bin/jq -r '.data[0].directory' "$da_store")" 'the automation runs in the agent home'
  assert_eq '0 4 * * *' "$(/usr/bin/jq -r '.data[0].trigger.cron' "$da_store")" 'the automation runs at 04:00 daily'
  assert_eq "$da_cmd" "$(/usr/bin/jq -r '.data[0].action.command' "$da_store")" 'the automation runs agent-dream and logs its output'
  /usr/bin/jq -e '.data.time.archived' "$da_session" >/dev/null || fail 'the dedicated session is not archived'

  sed -i '' "s/^agent_user=.*/agent_user=not-the-agent/" "$da_code/facts"
  da_run ensure
  assert_eq 1 "$da_rc" 'ensure refuses to run as another user'
  assert_contains 'run as ' "$da_err" 'the refusal names the agent user command'
  sed -i '' "s/^agent_user=.*/agent_user=$(id -un)/" "$da_code/facts"

  local posts
  posts=$(da_posts)
  da_run ensure
  assert_eq 0 "$da_rc" "a second ensure is clean ($da_err)"
  assert_eq 'no change: the opencode automation runs the dream at 04:00 daily' "$da_out" 'the second ensure reports no change'
  assert_eq "$posts" "$(da_posts)" 'the second ensure creates no automation'

  mv "$da_session" "$da_session.away"
  da_run ensure
  assert_eq 0 "$da_rc" "a missing session is recreated ($da_err)"
  assert_eq 'created the nightly dream session; the opencode automation is unchanged' "$da_out" \
    'a missing session is recreated without duplicating the automation'
  assert_eq 1 "$(da_count)" 'the automation is not duplicated'
  /usr/bin/jq -e '.data.time.archived' "$da_session" >/dev/null || fail 'the recreated session is not archived'
}

t_16_2() {
  da_fixture
  da_session_seed "$da_home"
  da_seed aut_old 'underground nightly dream' ses_underground_dream active '0 3 * * *'
  da_run ensure
  assert_eq 0 "$da_rc" "the stale automation is replaced ($da_err)"
  assert_eq 'replaced the opencode automation so it runs 04:00 daily' "$da_out" 'a wrong cron is replaced'
  assert_eq 1 "$(da_count)" 'the replacement leaves one automation'
  assert_eq '0 4 * * *' "$(/usr/bin/jq -r '.data[0].trigger.cron' "$da_store")" 'the replacement has the 04:00 cron'
  assert_eq 1 "$(da_deletes)" 'the stale automation is deleted'

  da_session_seed "$da_home"
  da_seed aut_paused 'underground nightly dream' ses_underground_dream paused '0 4 * * *'
  : >"$da_calls"
  da_run ensure
  assert_eq 0 "$da_rc" "a paused automation is resumed ($da_err)"
  assert_eq 'resumed the opencode automation for 04:00 daily' "$da_out" 'a paused automation is resumed in place'
  assert_eq 'active' "$(/usr/bin/jq -r '.data[0].status' "$da_store")" 'the automation is active again'
  assert_eq 0 "$(da_posts)" 'a paused automation is not recreated'

  da_session_seed "$da_home"
  da_seed aut_done 'underground nightly dream' ses_underground_dream done '0 4 * * *'
  : >"$da_calls"
  da_run ensure
  assert_eq 0 "$da_rc" "a done automation is replaced ($da_err)"
  assert_eq 'replaced the opencode automation so it runs 04:00 daily' "$da_out" 'a done automation is deleted and recreated'
  assert_eq 1 "$(da_posts)" 'a done automation is created again'
  assert_eq 1 "$(da_deletes)" 'the done automation is deleted'
  assert_eq 'active' "$(/usr/bin/jq -r '.data[0].status' "$da_store")" 'the replacement is active'
}

t_16_3() {
  da_fixture
  da_seed aut_seed 'underground nightly dream' ses_underground_dream active '0 4 * * *'
  sed -i '' 's/^dream=opencode$/dream=launchd/' "$da_code/facts"
  da_run ensure
  assert_eq 0 "$da_rc" "launchd mode removes the automation ($da_err)"
  assert_eq 'removed the opencode automation; launchd runs the nightly dream' "$da_out" 'launchd mode reports the removal'
  assert_eq 0 "$(da_count)" 'no automation remains in launchd mode'

  da_seed aut_seed 'underground nightly dream' ses_underground_dream active '0 4 * * *'
  printf '#!/bin/bash\nexit 1\n' >"$da_code/bin/launchctl"
  chmod +x "$da_code/bin/launchctl"
  da_run ensure
  assert_eq 3 "$da_rc" 'launchd mode keeps the automation when launchd is missing'
  assert_contains 'launchd does not run the nightly dream' "$da_err" 'the refusal names the missing launchd trigger'
  assert_eq 1 "$(da_count)" 'the automation remains when launchd is missing'
  cat >"$da_code/bin/launchctl" <<'STUB'
#!/bin/bash
[[ ${1:-} == print && ${2:-} == system/com.underground.agent-dream ]]
STUB
  chmod +x "$da_code/bin/launchctl"

  printf '{"data":[]}\n' >"$da_store"
  sed -i '' 's/^dream=launchd$/dream=opencode/' "$da_code/facts"
  da_run ensure
  assert_eq 0 "$da_rc" "switching to opencode creates the automation ($da_err)"
  assert_eq 'created the opencode automation for 04:00 daily; created the nightly dream session' "$da_out" \
    'switching back creates the session and the automation'
  assert_eq 1 "$(da_count)" 'one automation exists after switching back'
}

t_16_4() {
  da_fixture
  da_session_seed "$da_home"
  da_seed aut_renamed 'renamed dream' ses_underground_dream active '0 4 * * *'
  da_append "$(da_entry aut_extra 'extra dream' ses_underground_dream active '0 4 * * *')"
  da_append "$(da_entry aut_other 'underground nightly dream' ses_other active '0 4 * * *')"
  da_run ensure
  assert_eq 0 "$da_rc" "a renamed automation and leftovers are replaced ($da_err)"
  assert_eq 'replaced the opencode automation so it runs 04:00 daily' "$da_out" 'the session leftovers count as a replacement'
  assert_eq 1 "$(da_count)" 'only one automation remains'
  assert_eq 'underground nightly dream' "$(/usr/bin/jq -r '.data[0].name' "$da_store")" 'the remaining automation has the stable name'
  assert_eq ses_underground_dream "$(/usr/bin/jq -r '.data[0].sessionID' "$da_store")" 'the remaining automation is in the dedicated session'
  assert_eq 3 "$(da_deletes)" 'the renamed automation, its extra and the name leftover are deleted'
}

t_16_5() {
  da_fixture
  da_session_seed "$da_home"
  da_seed aut_stale 'old dream' ses_underground_dream active '0 4 * * *'
  da_fail_create=1
  da_run ensure
  assert_eq 1 "$da_rc" 'a failed create fails ensure'
  assert_contains 'cannot create the automation' "$da_err" 'the failed create says the existing trigger was kept'
  assert_eq 1 "$(da_count)" 'a failed create keeps the stale automation'
  assert_eq aut_stale "$(/usr/bin/jq -r '.data[0].id' "$da_store")" 'the stale automation is untouched'
  unset da_fail_create
  da_run ensure
  assert_eq 0 "$da_rc" "the next ensure replaces the stale automation ($da_err)"
  assert_eq 1 "$(da_count)" 'the replacement leaves one automation'
  assert_eq '0 4 * * *' "$(/usr/bin/jq -r '.data[0].trigger.cron' "$da_store")" 'the replacement is correct'
}

t_16_6() {
  da_fixture
  da_session_seed /tmp/not-the-agent-home
  da_run ensure
  assert_eq 0 "$da_rc" "a session in the wrong directory is moved ($da_err)"
  assert_eq "$da_home" "$(/usr/bin/jq -r '.data.location.directory' "$da_session")" 'the session is moved to the agent home'
  assert_contains 'moved the nightly dream session' "$da_out" 'ensure reports the move'
  assert_eq 1 "$(da_count)" 'the automation is created after the move'

  da_session_seed /tmp/not-the-agent-home
  printf '{"data":[]}\n' >"$da_store"
  da_fail_move=1
  da_run ensure
  assert_eq 1 "$da_rc" 'a failed move fails ensure'
  assert_contains 'cannot move session' "$da_err" 'the failed move says the automation was not touched'
  assert_eq 0 "$(da_count)" 'a failed move creates no automation'
  assert_eq /tmp/not-the-agent-home "$(/usr/bin/jq -r '.data.location.directory' "$da_session")" 'a failed move leaves the session where it was'
}
