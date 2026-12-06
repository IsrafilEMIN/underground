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
  mkdir -p "$da_code/bin" "$da_home" "$da_root/logs" || fail 'cannot make the dream automation fixture'
  da_code=$(cd "$da_code" && pwd -P) || fail 'cannot resolve the fixture code dir'
  cp "$UG_REPO_ROOT/host/agent/agent-dream-automation" "$da_code/agent-dream-automation" ||
    fail 'cannot copy agent-dream-automation'
  chmod +x "$da_code/agent-dream-automation"
  da_tz_value=$(da_tz)
  da_cmd="/bin/bash $da_code/agent-dream >>$da_root/logs/agent-dream.log 2>&1"
  printf 'root=%s\nagent_home=%s\ndream=opencode\n' "$da_root" "$da_home" >"$da_code/facts" ||
    fail 'cannot write the fixture facts'
  printf '{"data":[]}\n' >"$da_store" || fail 'cannot write the empty automation store'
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
case "$method $path" in
  'get /api/experimental/automation')
    cat "$store"
    ;;
  'post /api/session')
    data=
    while (($#)); do
      case $1 in
        --data) data=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    printf '%s\n' "$data" >"$session"
    ;;
  'get /api/session/'*)
    [[ -f $session ]] || exit 1
    cat "$session"
    ;;
  'post /api/experimental/automation')
    data=
    while (($#)); do
      case $1 in
        --data) data=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    id="aut_$(wc -l <"$calls" | tr -d ' ')"
    dir=
    [[ ! -f $session ]] || dir=$(/usr/bin/jq -r '.location.directory // ""' "$session")
    /usr/bin/jq --argjson entry "$data" --arg id "$id" --arg dir "$dir" --argjson now "$(date +%s)" \
      '.data += [$entry + {id: $id, projectID: "p", directory: $dir, tz: ($entry.trigger.tz // "UTC"), status: "active", runCount: 0, time: {created: $now, updated: $now}}]' \
      "$store" >"$store.new"
    mv "$store.new" "$store"
    printf '{"data":{"id":"%s"}}\n' "$id"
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

da_seed() {
  local cron=$1 status=$2 name=$3
  /usr/bin/jq -n \
    --arg name "$name" --arg directory "$da_home" --arg command "$da_cmd" --arg session ses_underground_dream \
    --arg cron "$cron" --arg status "$status" --arg tz "$da_tz_value" '
    {
      data: [{
        id: "aut_seed",
        name: $name,
        projectID: "p",
        directory: $directory,
        sessionID: $session,
        trigger: ({type: "cron", cron: $cron} + (if $tz == "" then {} else {tz: $tz} end)),
        action: {type: "shell", command: $command},
        status: $status,
        runCount: 0,
        time: {created: 0, updated: 0}
      }]
    }' >"$da_store" || fail 'cannot seed the automation store'
}

da_run() {
  da_rc=0
  da_out=$(env -i PATH=/usr/bin:/bin UG_TEST_STORE="$da_store" UG_TEST_SESSION="$da_session" UG_TEST_CALLS="$da_calls" \
    "$da_code/agent-dream-automation" "$1" 2>"$UG_TMPDIR/err") || da_rc=$?
  da_err=$(cat "$UG_TMPDIR/err")
}

da_calls_n() { wc -l <"$da_calls" | tr -d ' '; }

t_16_1() {
  da_fixture
  da_run ensure
  assert_eq 0 "$da_rc" "the dream automation is created ($da_err)"
  assert_eq 'created the opencode automation for 04:00 daily' "$da_out" 'the first ensure reports the creation'
  assert_eq 4 "$(da_calls_n)" 'the first ensure lists, checks the session, creates the session and creates the automation'
  assert_eq 1 "$(/usr/bin/grep -c '^api post /api/experimental/automation' "$da_calls")" 'the first ensure posts the automation'
  assert_eq 'underground nightly dream' "$(/usr/bin/jq -r '.data[0].name' "$da_store")" 'the automation has the stable name'
  assert_eq "$da_home" "$(/usr/bin/jq -r '.data[0].directory' "$da_store")" 'the automation runs in the agent home'
  assert_eq '0 4 * * *' "$(/usr/bin/jq -r '.data[0].trigger.cron' "$da_store")" 'the automation runs at 04:00 daily'
  assert_eq "$da_tz_value" "$(/usr/bin/jq -r '.data[0].trigger.tz // ""' "$da_store")" 'the automation keeps the host timezone'
  assert_eq "$da_cmd" "$(/usr/bin/jq -r '.data[0].action.command' "$da_store")" 'the automation runs agent-dream and logs its output'
  assert_eq ses_underground_dream "$(/usr/bin/jq -r '.data[0].sessionID' "$da_store")" 'the automation runs in the dedicated session'

  local before
  before=$(da_calls_n)
  da_run ensure
  assert_eq 0 "$da_rc" "a second ensure is clean ($da_err)"
  assert_eq 'no change: the opencode automation runs the dream at 04:00 daily' "$da_out" 'the second ensure reports no change'
  assert_eq "$((before + 2))" "$(da_calls_n)" 'the second ensure only reads the automations and the session'

  mv "$da_session" "$da_session.away"
  before=$(da_calls_n)
  da_run ensure
  assert_eq 0 "$da_rc" "a missing session is recreated ($da_err)"
  assert_eq 'recreated the nightly dream session; no change to the opencode automation' "$da_out" \
    'a missing session is reported without touching the automation'
  assert_eq "$((before + 3))" "$(da_calls_n)" 'a missing session lists, reads and creates the session'
  assert_eq 1 "$(/usr/bin/jq '.data | length' "$da_store")" 'the automation is not duplicated'
}

t_16_2() {
  da_fixture
  da_seed '0 3 * * *' active 'underground nightly dream'
  da_run ensure
  assert_eq 0 "$da_rc" "the stale automation is replaced ($da_err)"
  assert_eq 'replaced the opencode automation so it runs 04:00 daily' "$da_out" 'a wrong cron is replaced'
  assert_eq 5 "$(da_calls_n)" 'a replacement lists, checks and creates the session, then deletes and creates'
  assert_eq 1 "$(/usr/bin/grep -c '^api delete /api/experimental/automation/aut_seed' "$da_calls")" 'the stale automation is deleted'
  assert_eq 1 "$(/usr/bin/jq '.data | length' "$da_store")" 'the replacement leaves one automation'
  assert_eq '0 4 * * *' "$(/usr/bin/jq -r '.data[0].trigger.cron' "$da_store")" 'the replacement has the 04:00 cron'

  da_seed '0 4 * * *' paused 'underground nightly dream'
  : >"$da_calls"
  da_run ensure
  assert_eq 0 "$da_rc" "a paused automation is resumed ($da_err)"
  assert_eq 'resumed the opencode automation for 04:00 daily' "$da_out" 'a paused automation is resumed in place'
  assert_eq 3 "$(da_calls_n)" 'a resume lists, checks the session and resumes'
  assert_eq 'active' "$(/usr/bin/jq -r '.data[0].status' "$da_store")" 'the automation is active again'
}

t_16_3() {
  da_fixture
  da_seed '0 4 * * *' active 'underground nightly dream'
  sed -i '' 's/^dream=opencode$/dream=launchd/' "$da_code/facts"
  da_run ensure
  assert_eq 0 "$da_rc" "launchd mode removes the automation ($da_err)"
  assert_eq 'removed the opencode automation; launchd runs the nightly dream' "$da_out" 'launchd mode reports the removal'
  assert_eq 0 "$(/usr/bin/jq '.data | length' "$da_store")" 'no automation remains in launchd mode'
  assert_eq 1 "$(/usr/bin/grep -c '^api delete /api/experimental/automation/aut_seed' "$da_calls")" 'launchd mode deletes the automation once'

  : >"$da_calls"
  da_run ensure
  assert_eq 0 "$da_rc" "launchd mode stays clean ($da_err)"
  assert_eq 'launchd runs the nightly dream; no opencode automation' "$da_out" 'launchd mode reports no automation'
  assert_eq 1 "$(da_calls_n)" 'launchd mode only lists'
  assert_eq 0 "$(/usr/bin/grep -c '^api delete' "$da_calls" || true)" 'launchd mode deletes nothing twice'

  sed -i '' 's/^dream=launchd$/dream=opencode/' "$da_code/facts"
  da_run ensure
  assert_eq 0 "$da_rc" "opencode mode creates the automation ($da_err)"
  assert_eq 'created the opencode automation for 04:00 daily' "$da_out" 'switching back creates the automation'
  assert_eq 1 "$(/usr/bin/jq '.data | length' "$da_store")" 'one automation exists after switching back'
}
