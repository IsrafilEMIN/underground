# shellcheck shell=bash

dr_env_vars='^(HOME|TMPDIR|PATH|STRATA_API_KEY|GIT_CONFIG_[A-Z0-9_]+)='

dr_iso() { TZ=UTC0 "$UG_REPO_ROOT/host/agent/ug-time" show "$1" %Y-%m-%dT%H:%M:%S.000Z; }

dr_age() {
  local seconds=$1
  shift
  touch -t "$("$UG_REPO_ROOT/host/agent/ug-time" show $(($(date +%s) - seconds)) %Y%m%d%H%M.%S)" "$@" || fail "cannot age $*"
}

dream_fixture() {
  local name
  ug_mktemp_dir
  dr_home=$UG_TMPDIR/home
  dr_root=$UG_TMPDIR/root
  dr_dreams=$dr_home/.omp/agent/dreams
  dr_sessions=$dr_home/.omp/agent/sessions/-work-acme-widget
  dr_calls=$UG_TMPDIR/calls
  dr_log=$dr_root/logs/agent-dream.log
  mkdir -p "$dr_root/code/bin" "$dr_root/logs" "$dr_root/status" "$dr_sessions" \
    "$dr_calls" "$dr_home/.omp/agent" || fail 'cannot make the fixture dirs'
  printf 'theme: dark\nmodelRoles:\n  dream: anthropic/claude-opus-5-5:medium\n' >"$dr_home/.omp/agent/config.yml" || fail 'cannot write the omp config fixture'
  printf 'engine-secret\n' >"$dr_root/engine-key"
  # A fresh backup keeps the backup notice out of the dream notices.
  date +%s >"$dr_root/status/backup-last"
  : >"$dr_root/code/ug-notices.ts"
  : >"$dr_root/code/automation-extension.ts"
  mkdir -p "$dr_root/code/guard" || fail 'cannot make the guard tree'
  : >"$dr_root/code/guard/omp-guard.mjs"
  mkdir -p "$dr_root/dream" || fail 'cannot make the dream instructions dir'
  printf 'You are the dreaming pass for this agent.\n' >"$dr_root/dream/instructions.md"
  printf 'Research only.\n' >"$dr_root/dream/research.md"
  printf 'Write the final dream report now.\n' >"$dr_root/dream/report.md"
  for name in rule keep check; do printf 'complaint %s instructions\n' "$name" >"$dr_root/dream/complaint-$name.md"; done
  cp "$UG_REPO_ROOT/host/agent/dream-complaints.rb" "$dr_root/code/dream-complaints.rb" || fail 'cannot copy the complaint loop'
  cp "$UG_REPO_ROOT/host/agent/secret-pattern" "$dr_root/code/secret-pattern" || fail 'cannot copy the secret pattern'
  cp "$UG_REPO_ROOT/host/facts" "$dr_root/code/facts" || fail 'cannot copy the facts'
  for name in agent-env agent-start agent-dream dream-apply; do
    render "$UG_REPO_ROOT/host/agent/$name" "$dr_root/code/$name" \
      AGENT_HOME="$dr_home" ROOT="$dr_root"
  done
  chmod +x "$dr_root/code/dream-apply" "$dr_root/code/agent-dream"
  cp "$UG_REPO_ROOT/host/agent/ug-time" "$UG_REPO_ROOT/host/agent/ug-lock" "$UG_REPO_ROOT/host/agent/ug-file-info" "$dr_root/code/bin/" ||
    fail 'cannot copy the shared programs'
  cat >"$dr_root/code/omp-stub" <<EOF
#!/bin/bash
if [[ \$1 == config ]]; then
  cat '$UG_TMPDIR/db-path' 2>/dev/null || printf '(not set)\n'
  exit 0
fi
pwd >'$dr_calls/omp.cwd'
printf '%s\n' "\$@" >'$dr_calls/omp.args'
printf '%s' "\${UG_NOTICES-<unset>}" >'$dr_calls/omp.notices'
env | grep -E '$dr_env_vars' | LC_ALL=C sort >'$dr_calls/omp.env'
if [[ " \$* " == *' --agent-name dream '* ]]; then
  if [[ " \$* " == *'/complaints --session-id '* ]]; then
    n=\$((\$(cat '$dr_calls/complaint.count' 2>/dev/null || echo 0) + 1))
    echo \$n >'$dr_calls/complaint.count'
    printf '%s\n' "\$@" >"$dr_calls/complaint-\$n.args"
    bad=\$(printf '%s\n' "\${!#}" | awk '/^#### Output /{ n = \$3 } /BAD-OUTPUT/{ print n; exit }')
    sed "s/@BAD@/\$bad/" "$UG_TMPDIR/complaint-\$n.md"
    exit
  fi
  printf '%s\n' "\${*//\$'\n'/ }" >>'$dr_calls/dream'
  [[ ! -e '$UG_TMPDIR/vandal' ]] || printf 'tampered\n' >>'$dr_home/.agents/AGENTS.md'
  if [[ " \$* " == *' --tools '* ]]; then
    printf '%s\n' "\$@" >'$dr_calls/dream-research.args'
    cat '$UG_TMPDIR/research.md' 2>/dev/null
    exit \$(cat '$UG_TMPDIR/research.rc' 2>/dev/null || echo 0)
  fi
  printf '%s\n' "\$@" >'$dr_calls/dream-report.args'
  sid=\$(sed -n '/^--session-id$/{n;p;}' '$dr_calls/dream-report.args')
  dir=\$(sed -n '/^--session-dir$/{n;p;}' '$dr_calls/dream-report.args')
  jq -cn --rawfile answer '$UG_TMPDIR/answer.md' '
    {type:"message",message:{role:"user",content:[{type:"text",text:"Return ## Memory files"}]}},
    {type:"message",message:{role:"assistant",content:[{type:"text",text:(\$answer | rtrimstr("\n"))}]}}
  ' >"\$dir/date_\$sid.jsonl"
  cat '$UG_TMPDIR/answer.md' 2>/dev/null
  exit \$(cat '$UG_TMPDIR/report.rc' 2>/dev/null || echo 0)
fi
cat '$UG_TMPDIR/answer.md' 2>/dev/null
exit \$(cat '$UG_TMPDIR/omp.rc' 2>/dev/null || echo 0)
EOF
  chmod +x "$dr_root/code/omp-stub"
  ln -s "$dr_root/code/omp-stub" "$dr_root/code/bin/omp"
  cat >"$dr_root/code/bin/sqlite3" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$dr_calls/sqlite3'
exec /usr/bin/sqlite3 "\$@"
EOF
  chmod +x "$dr_root/code/bin/sqlite3"
  dr_research
}

dr_research() {
  local text=${1-Researching the digest and the staged inputs.} rc=${2:-0} complaints=${3-'{"complaints": []}'}
  printf '%s\n\n```json\n%s\n```\n' "$text" "$complaints" >"$UG_TMPDIR/research.md" || fail 'cannot write the research answer'
  printf '%s\n' "$rc" >"$UG_TMPDIR/research.rc" || fail 'cannot write the research exit code'
}

dr_answer() {
  local text=$1 rc=${2:-0}
  printf '%s' "$text" >"$UG_TMPDIR/answer.md" || fail 'cannot write the report answer'
  printf '%s\n' "$rc" >"$UG_TMPDIR/report.rc" || fail 'cannot write the report exit code'
}

dr_summary() {
  dr_answer "Summary: $1
Window: 2026-12-06 to 2026-12-07, 1 sessions by harness: omp 1

## Memory proposals
None.

## Proposals
None.

## Notes
None.
"
}

dr_memory() {
  dr_memory_dir=$dr_home/agent-memory
  dr_memory_line='- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first'
  mkdir -p "$dr_memory_dir/topics" || fail 'cannot make the memory repo'
  git -C "$dr_memory_dir" init -q || fail 'cannot init the memory repo'
  git -C "$dr_memory_dir" config user.name test || fail 'cannot set the memory user name'
  git -C "$dr_memory_dir" config user.email test@example.invalid || fail 'cannot set the memory user email'
  printf '# Agent memory\n\n- topics/build.md\n' >"$dr_memory_dir/README.md"
  printf '# Build\n- old note\n' >"$dr_memory_dir/topics/build.md"
  printf '%s\n' "$dr_memory_line" >"$dr_memory_dir/inbox.md"
  printf '.inbox.lock\n' >"$dr_memory_dir/.gitignore"
  git -C "$dr_memory_dir" add -A || fail 'cannot add the memory baseline'
  git -C "$dr_memory_dir" commit -qm init || fail 'cannot commit the memory baseline'
}

dr_session() {
  local id=$1 items=${2:-1} size=${3:-20} dir=${4:-$dr_sessions}
  jq -nc --arg id "$id" --arg at "$(dr_iso "$(date +%s)")" --argjson items "$items" --argjson size "$size" '
    {type: "session", id: $id, timestamp: $at, cwd: "/work/acme"},
    (range($items) | {type: "message", timestamp: $at, message: {role: "user", content: [{type: "text", text: ("prompt \($id) " + ("u" * $size))}]}}),
    {type: "message", timestamp: $at, message: {role: "assistant", stopReason: "toolUse", content: [{type: "text", text: "thinking aloud \($id)"}]}},
    {type: "message", timestamp: $at, message: {role: "toolResult", isError: true, toolName: "bash", content: [{type: "text", text: "tool broke in \($id)"}]}},
    {type: "message", timestamp: $at, message: {role: "assistant", stopReason: "stop", content: [{type: "text", text: "final answer \($id)"}]}}
  ' >"$dir/2026-11-21T00-00-00-000Z_$id.jsonl" || fail "cannot write the session $id"
}

dr_db() {
  dr_db_file=$UG_TMPDIR/mnemopi.db
  local cols='id TEXT PRIMARY KEY, content TEXT, source TEXT, timestamp TEXT, session_id TEXT, metadata_json TEXT, valid_until TEXT, scope TEXT'
  /usr/bin/sqlite3 "$dr_db_file" "PRAGMA journal_mode=WAL" >/dev/null || fail 'cannot put the db in wal mode like the mnemopi db'
  /usr/bin/sqlite3 "$dr_db_file" "CREATE TABLE working_memory ($cols, consolidated_at TEXT)" || fail 'cannot make the table working_memory'
  /usr/bin/sqlite3 "$dr_db_file" "CREATE TABLE episodic_memory ($cols)" || fail 'cannot make the table episodic_memory'
  printf '%s\n' "$dr_db_file" >"$UG_TMPDIR/db-path"
}

dr_row() {
  local table=$1 id=$2 content=$3 at=$4
  /usr/bin/sqlite3 "$dr_db_file" "INSERT INTO $table (id, content, source, timestamp, session_id, metadata_json, scope) VALUES ('$id', '$content', 'retain', '$at', 's0', '{\"context\":\"ctx $id\"}', 'global')" ||
    fail "cannot insert the row $id"
}

run_dream() {
  dr_rc=0
  env -i PATH=/usr/bin:/bin /bin/bash "$dr_root/code/agent-dream" >"$UG_TMPDIR/dream.out" 2>&1 || dr_rc=$?
  dr_out=$(cat "$UG_TMPDIR/dream.out")
}

run_start() {
  rm -f "$dr_calls/omp.notices"
  env -i PATH=/usr/bin:/bin /bin/bash "$dr_root/code/agent-start" >"$UG_TMPDIR/start.out" 2>&1 ||
    fail "agent-start exited non-zero: $(cat "$UG_TMPDIR/start.out")"
  dr_notices=$(cat "$dr_calls/omp.notices" 2>/dev/null) || fail 'agent-start did not call omp'
}

dr_state() { cat "$dr_dreams/.state" 2>/dev/null || printf '<none>'; }

dr_reports() { find "$dr_dreams" -maxdepth 1 -name '*.md' 2>/dev/null | LC_ALL=C sort; }

dr_digest() {
  local f
  for f in "$dr_dreams"/run/*/agent/digest.md; do
    [[ -f $f ]] && { cat "$f"; return 0; }
  done
  fail 'the dream left no digest'
}

t_9_1() {
  local want start_env path=/usr/bin:/bin:/usr/sbin:/sbin
  dream_fixture
  run_start
  start_env=$(cat "$dr_calls/omp.env")
  rm -f "$dr_calls/omp.env"
  dr_session s1
  dr_summary ok
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream with one session exits 0 ($dr_out)"
  [[ ! -x /opt/homebrew/opt/curl/bin/curl ]] || path=/opt/homebrew/opt/curl/bin:$path
  [[ ! -x /opt/homebrew/bin/openssl ]] || path=/opt/homebrew/bin:$path
  want=$(
    {
      printf 'HOME=%s\n' "$dr_home"
      printf 'TMPDIR=%s\n' "$(getconf DARWIN_USER_TEMP_DIR)"
      printf 'PATH=%s/code/session-bin:%s/code/bin:%s\n' "$dr_root" "$dr_root" "$path"
      printf 'STRATA_API_KEY=engine-secret\n'
      printf 'GIT_CONFIG_COUNT=2\nGIT_CONFIG_KEY_0=credential.https://github.com.helper\nGIT_CONFIG_VALUE_0=\n'
      printf 'GIT_CONFIG_KEY_1=credential.https://github.com.helper\n'
      printf 'GIT_CONFIG_VALUE_1=!f() { t=$("%s/code/bin/gh-app-token") || exit 1; echo username=x-access-token; echo "password=$t"; }; f\n' "$dr_root"
    } | LC_ALL=C sort
  )
  assert_eq "$want" "$start_env" 'agent-start gives omp the agent environment'
  assert_eq "$want" "$(cat "$dr_calls/omp.env" 2>/dev/null)" 'agent-dream gives the dream omp the same agent environment'
}

t_9_2() {
  local holder i
  dream_fixture
  dr_session s1
  dr_summary ok
  mkdir -p "$dr_dreams"
  "$UG_REPO_ROOT/host/agent/ug-lock" 0 "$dr_dreams/.lock" /bin/bash -c \
    ': >"$1"; for ((i = 0; i < 600; i++)); do [[ -e $2 ]] && exit 0; sleep 0.1; done' _ "$UG_TMPDIR/held" "$UG_TMPDIR/release" >/dev/null 2>&1 &
  holder=$!
  for ((i = 0; i < 100; i++)); do
    [[ -e $UG_TMPDIR/held ]] && break
    sleep 0.1
  done
  [[ -e $UG_TMPDIR/held ]] || fail 'the lock holder did not take the lock'
  run_dream
  : >"$UG_TMPDIR/release"
  wait "$holder"
  assert_eq 0 "$dr_rc" "agent-dream exits 0 while another dream holds the lock ($dr_out)"
  assert_contains 'skipped: another dream holds' "$dr_out" 'the log says the dream was skipped'
  assert_eq '' "$(dr_reports)" 'no report is written while the lock is held'
  assert_eq '<none>' "$(dr_state)" 'the state is not written while the lock is held'
}

t_9_3() {
  local state
  dream_fixture
  state=$(dr_iso $(($(date +%s) - 3600)))
  mkdir -p "$dr_dreams"
  printf '%s\n' "$state" >"$dr_dreams/.state"
  dr_session old
  dr_age 172800 "$dr_sessions"/*.jsonl
  dr_db
  dr_row working_memory w-open 'open fact' 2020-01-01T00:00:00.000Z
  dr_row episodic_memory e-old 'old episodic fact' 2020-01-01T00:00:00.000Z
  dr_summary ok
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream with an empty window exits 0 ($dr_out)"
  assert_contains 'skipped: no sessions, no new memory rows and no inbox lines' "$dr_out" 'the log says the window was empty'
  assert_eq '' "$(dr_reports)" 'no report is written for an empty window'
  assert_eq "$state" "$(dr_state)" 'the state stays as it was for an empty window'
  assert_eq '' "$(find "$dr_dreams/run" -mindepth 1 2>/dev/null)" 'no run dir is left for an empty window'
}

t_9_4() {
  local i digest size
  dream_fixture
  mkdir -p "$dr_dreams"
  for i in 1 2 3; do
    printf '# Dream\n\nSummary: old report %s\n%s\n' "$i" "$(head -c 20000 /dev/zero | tr '\0' 'r')" >"$dr_dreams/2026-01-0$i.md"
  done
  for ((i = 10; i < 180; i++)); do
    dr_session "s$i" 8 3000
  done
  dr_summary ok
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream with 170 large sessions exits 0 ($dr_out)"
  digest=$(dr_digest)
  assert_contains '[truncated: the digest reached its total cap of 3200000 characters inside this session]' "$digest" 'the session that hits the total cap says so'
  assert_contains 'more sessions left out by the total cap of 3200000 characters: ' "$digest" 'sessions past the total cap are listed as left out'
  [[ $digest != *'the whole digest kept'* ]] || fail 'the whole digest cap was hit before the session caps'
  size=$(printf '%s' "$digest" | jq -Rs length)
  ((size < 3520000)) || fail "the digest holds $size characters, over the whole cap"
}

t_9_5() {
  local digest end args body run_dir research report_turn sid
  dream_fixture
  mkdir -p "$dr_home/.agents"
  printf 'old line\n' >"$dr_home/.agents/AGENTS.md"
  dr_session s1
  dr_db
  dr_row working_memory w-new 'new fact' "$(dr_iso "$(date +%s)")"
  dr_row working_memory w-open 'open fact' 2020-01-01T00:00:00.000Z
  dr_row episodic_memory e-old 'old episodic fact' 2020-01-01T00:00:00.000Z
  dr_row episodic_memory e-new 'new episodic fact' "$(dr_iso "$(date +%s)")"

  dr_answer $'# Dream x\n\nSummary: half done\n' 1
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the report turn fails'
  assert_eq '<none>' "$(dr_state)" 'a failed report turn leaves no state'
  assert_eq '' "$(dr_reports)" 'a failed report turn writes no report'
  assert_contains ' failed: omp exited 1 in the report turn' "$(tail -n 1 <<<"$dr_out")" 'the log ends with the failure'

  dr_research 'Researching.' 3
  dr_answer $'Summary: x\n\nWindow: y\n'
  rm -f "$dr_calls/dream"
  run_dream
  dr_research
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the research turn fails'
  assert_contains ' failed: omp exited 3 in the research turn' "$(tail -n 1 <<<"$dr_out")" 'the log names the failed research turn'
  assert_eq '<none>' "$(dr_state)" 'a failed research turn leaves the state'
  assert_eq '' "$(dr_reports)" 'a failed research turn writes no report'
  assert_eq 1 "$(wc -l <"$dr_calls/dream" | tr -d ' ')" 'a failed research turn starts no report turn'

  dr_answer ''
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the report turn prints nothing'
  assert_contains ' failed: the report turn has no answer' "$(tail -n 1 <<<"$dr_out")" 'the log says the report turn has no answer'
  assert_eq '<none>' "$(dr_state)" 'an empty report turn leaves the state'

  dr_answer $'# Dream x\n\nno summary here\n'
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the answer has no Summary line'
  assert_eq '<none>' "$(dr_state)" 'an answer without a Summary line leaves no state'

  dr_answer $'Silent turn reminder: the research pass has finished.\n\nSummary: 0 memories added, 0 inbox entries, 0 proposals.\nWindow: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 0\n'
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream rejects a report turn that opens with narration'
  assert_eq '<none>' "$(dr_state)" 'a narrated report turn leaves the state'
  assert_eq '' "$(dr_reports)" 'a narrated report turn writes no report'
  run_dir=$(ls -td "$dr_dreams"/run/*/ | head -n 1)
  run_dir=${run_dir%/}
  assert_contains 'the first line is not a Summary: line' "$(cat "$run_dir/check.failed")" 'the narrated report turn fails the summary check'

  rm -rf "$dr_dreams"/run
  dr_research $'Silent turn reminder: the research pass is done; the report follows in this turn.'
  dr_answer $'Summary: 1 memory proposal, 0 invalidations, 1 proposal.\nWindow: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1\n\n## Memory proposals\nNone.\n\n## Proposals\n### 1. Tighten the dream rule\nTarget: AGENTS.md\nEvidence: a pattern, seen in 2 sessions (s1, s2)\nChange:\n```diff\n--- a/AGENTS.md\n+++ b/AGENTS.md\n@@ -1 +1 @@\n-old line\n+new line\n```\nStatus: pending\n\n## Notes\nNone.\n'
  rm -f "$dr_calls/dream"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream exits 0 on success ($dr_out)"
  end=$(dr_state)
  [[ $end =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.000Z$ ]] || fail "the state after success is [$end], not an ISO UTC time"
  assert_contains "ok: " "$dr_out" 'the log says the dream succeeded'
  assert_eq 1 "$(dr_reports | wc -l | tr -d ' ')" 'only the successful run wrote a report'
  report=${dr_out##*ok: }
  report=${report%, omp session*}
  assert_contains "$(sed 's/^Change:$/Removes or changes: "old line"\
Change:/' "$UG_TMPDIR/answer.md")" "$(cat "$report")" 'the report starts with the report turn answer and names the changed line'
  [[ $(cat "$report") != *'Silent turn reminder'* ]] || fail 'the research narration reached the report'

  research=$(sed -n 1p "$dr_calls/dream")
  report_turn=$(sed -n 2p "$dr_calls/dream")
  assert_eq 2 "$(wc -l <"$dr_calls/dream" | tr -d ' ')" 'the review runs two omp turns'
  args=$(sed -n 1,3p "$dr_calls/dream-research.args")
  assert_eq $'-p\n--no-tools\n--no-title' "$args" 'the research turn runs omp headless with no default tools and no title'
  assert_eq $'--tools\nread,grep,glob' "$(grep -x -A1 -- '--tools' "$dr_calls/dream-research.args")" 'the research turn gets only read, grep and glob'
  [[ $(cat "$dr_calls/dream-report.args") != *'--tools'* ]] || fail 'the report turn gets a tool'
  grep -qx -- '--no-tools' "$dr_calls/dream-report.args" || fail 'the report turn loads the default tools'
  sid=$(grep -x -A1 -- '--session-id' "$dr_calls/dream-research.args" | sed -n 2p)
  [[ $sid =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || fail "the review session id [$sid] is not a lowercase uuid"
  assert_contains "--agent-name dream --session-dir $dr_home/.omp/agent/sessions/- --session-id $sid " "$research" 'the research turn runs as the dream agent and keeps its session in the persistent omp home folder'
  assert_contains "--session-id $sid " "$report_turn" 'the report turn resumes the research session'
  assert_contains "omp session $sid," "$dr_out" 'the log names the omp session'
  assert_eq "$sid" "$(cat "${report%.md}.omp-session")" 'the report sidecar records the full review session id'
  [[ -d $dr_home/.omp/agent/sessions/- ]] || fail 'the persistent omp session dir is missing'
  assert_contains '--model anthropic/claude-opus-5-5:medium' "$research" 'the research turn uses modelRoles.dream'
  assert_contains '--model anthropic/claude-opus-5-5:medium' "$report_turn" 'the report turn uses modelRoles.dream'
  assert_contains '--max-time 30m' "$report_turn" 'the report turn has the dream time limit'
  assert_contains 'You are the dreaming pass for this agent' "$research" 'the research turn carries the original dream prompt'
  assert_contains 'Research only' "$research" 'the research turn carries research guidance'
  assert_contains 'Write the final dream report now' "$report_turn" 'the report turn asks for the report'
  run_dir=$(find "$dr_dreams/run" -name digest.md -path '*/agent/*' | head -n 1)
  run_dir=${run_dir%/digest.md}
  assert_eq "$run_dir" "$(cat "$dr_calls/omp.cwd")" 'the omp turns run in the agent run dir'
  assert_contains "--config $run_dir/config.yml" "$research" 'the turns read the staged omp config'
  assert_eq $'config.yml\ndigest.md\ninputs' "$(ls -A "$run_dir")" 'the agent dir holds only the staged inputs'
  assert_contains "old line" "$(cat "$run_dir/inputs/config/.agents/AGENTS.md")" 'the agent dir stages the placed agent config'
  assert_contains 'inputs/memory' "$research" 'the prompt points at the staged memory copies'
  assert_contains "- Digest: $dr_dreams/run/" "$research" 'the prompt names the digest path'
  assert_contains 'Silent turn reminder' "$(cat "${run_dir%/agent}/omp-research.md")" 'the run keeps the research turn output'

  assert_contains 'Summary: 1 memory proposal' "$(cat "$report")" 'the report shows the summary'
  [[ $(cat "$report") != *"$dr_root/code/"* ]] || fail 'the report shows a command before the owner decides'
  assert_contains '## Host health' "$(cat "$report")" 'the report shows host health'

  digest=$(dr_digest)
  assert_contains 'prompt s1' "$digest" 'the digest holds the user prompt'
  assert_contains 'final answer s1' "$digest" 'the digest holds the final answer'
  assert_contains 'tool broke in s1' "$digest" 'the digest holds the tool error'
  [[ $digest != *'thinking aloud s1'* ]] || fail 'the digest holds a non-final assistant message'
  assert_contains 'working_memory id w-new · new' "$digest" 'the digest holds the new row'
  assert_contains 'working_memory id w-open · open' "$digest" 'the digest holds the open row'
  assert_contains 'context ctx w-new' "$digest" 'the digest holds the row context'
  assert_contains 'episodic_memory id e-new · new' "$digest" 'the digest holds the new episodic row'
  assert_contains 'episodic_memory id e-old · open' "$digest" 'the digest holds an old open episodic row'
  assert_contains 'old episodic fact' "$digest" 'the digest keeps the old open episodic fact'
  [[ -f $dr_dreams/.mnemopi-before.db ]] || fail 'the db was not copied before the dream'
  assert_contains ".backup '$dr_dreams/.mnemopi-before.db'" "$(cat "$dr_calls/sqlite3")" 'the db copy uses sqlite3 .backup'
}

dr_report() {
  local name=$1 age=$2 body=$3
  mkdir -p "$dr_dreams"
  printf '%s' "$body" >"$dr_dreams/$name"
  dr_age "$age" "$dr_dreams/$name"
}

t_9_6() {
  local hint=' read the report.'
  local sid='01234567-89ab-cdef-0123-456789abcdef'
  local review=" review it with omp -r $sid"
  dream_fixture
  run_start
  assert_eq '' "$dr_notices" 'no dream report means no notice'

  dr_report 2026-01-01.md 172800 $'# Dream\n\nSummary: 1 added.\n\n## Proposals\nNone.\n'
  run_start
  assert_eq '' "$dr_notices" 'a report older than a day with no pending proposal gives no notice'

  dr_report 2026-01-02.md 3600 $'# Dream\n\nSummary: 2 added.\n\n## Proposals\nNone.\n'
  run_start
  assert_eq "dream: 2 added.$hint" "$dr_notices" 'a report without a session sidecar falls back to the report hint'

  printf '%s\n' "$sid" >"$dr_dreams/2026-01-02.omp-session"
  run_start
  assert_eq "dream: 2 added.$review" "$dr_notices" 'a report younger than a day gives its summary and omp resume command'

  dr_report 2026-01-02.md 172800 $'# Dream\n\nSummary: 1 pending.\n\n## Proposals\n### 1. x\nStatus: pending\n'
  dr_report 2026-01-03.md 100000 $'# Dream\n\nSummary: 3 added.\n\n## Proposals\n### 1. x\nStatus: rejected\n'
  run_start
  assert_eq '' "$dr_notices" 'only the newest report counts, and its proposal is not pending'

  dr_report 2026-01-04.md 90000 $'# Dream\n\nSummary: 1 pending.\n\n## Proposals\n### 1. x\nStatus: pending\n'
  printf 'not-a-session\n' >"$dr_dreams/2026-01-04.omp-session"
  run_start
  assert_eq "dream: 1 pending.$hint" "$dr_notices" 'a corrupt session sidecar falls back to the report hint'

  printf '%s\n' "$sid" >"$dr_dreams/2026-01-04.omp-session"
  run_start
  assert_eq "dream: 1 pending.$review" "$dr_notices" 'an old report with a pending proposal gives its summary even with a session sidecar'

  dr_report 2026-01-05.md 3600 $'# Dream\n\nSummary: 1 pending.\n\n## Proposals\n### 1. x\nStatus: rejected\n### 2. y\nStatus: accepted\n'
  run_start
  assert_eq '' "$dr_notices" 'a report younger than a day whose proposals are all decided gives no notice'
}

t_9_7() {
  dream_fixture
  printf '2026-01-01T04:00:00.000Z ok: done\n2026-01-02T04:00:00.000Z failed: sqlite3 cannot back up x\n' >"$dr_log"
  run_start
  assert_eq "the last dream failed: sqlite3 cannot back up x; read $dr_log" "$dr_notices" 'a failure at the end of the dream log gives a notice'

  printf '2026-01-03T04:00:00.000Z ok: done\n' >>"$dr_log"
  dr_report 2026-01-03.md 60 $'# Dream\n\nSummary: half.\n\nFailure: omp exited 3; read e\n'
  run_start
  assert_eq "the last dream failed: omp exited 3; read e; read $dr_dreams/2026-01-03.md" "$dr_notices" 'a failure note in the newest report gives one failure notice and no summary'
}

t_9_8() {
  dream_fixture
  run_start
  assert_eq '' "$dr_notices" 'a missing agent-check is skipped silently'
  printf '#!/bin/bash\nprintf "%%s\\n" "$1" >%q\nprintf "omp is old\\n\\nmemory is off\\n"\n' "$dr_calls/check.args" >"$dr_root/code/bin/agent-check"
  chmod +x "$dr_root/code/bin/agent-check"
  run_start
  assert_eq $'omp is old\nmemory is off' "$dr_notices" 'each agent-check line becomes a notice'
  assert_eq "$dr_root/code/requirements" "$(cat "$dr_calls/check.args")" 'agent-check reads the installed requirements'
}

t_9_9() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    source "$UG_REPO_ROOT/host/lib/services.bash"
    label=com.underground.agent-dream
    row=$(ug_services daemon | grep "^$label|") || fail 'the services table has no daemon row for the dream'
    IFS='|' read -r _ _ scope user template health log watch <<<"$row"
    assert_eq daemon "$scope" 'the dream is a system LaunchDaemon'
    assert_eq ugagent "$(ug_fact "$user")" 'the dream runs as the agent user'
    ug_service_probe daemon "$label" "$health" || fail 'the dream row has no usable health'
    assert_eq "launchctl print system/$label" "${ug_probe[*]}" 'setup probes the dream as a loaded system job'
    plist=$UG_TMPDIR/$label.plist
    out=$(ug_render "$plist" "$UG_REPO_ROOT/$template" "$template") || fail "$out"
    plutil -lint -s "$plist" || fail 'the rendered dream plist is not a valid plist'
    get() { plutil -extract "$1" raw -o - "$plist"; }
    assert_eq "$label" "$(get Label)" 'the plist label matches the services row'
    assert_eq ugagent "$(get UserName)" 'launchd runs the dream as the agent user'
    assert_eq 4 "$(get StartCalendarInterval.Hour)" 'the dream starts at 04'
    assert_eq 0 "$(get StartCalendarInterval.Minute)" 'the dream starts on the hour'
    assert_eq /Library/Underground/code/agent-dream "$(get ProgramArguments.1)" 'launchd runs the installed agent-dream'
    assert_eq "$(ug_service_expand "$log")" "$(get StandardOutPath)" 'the dream logs where the services row says'
    assert_eq "$(get StandardOutPath)" "$(get StandardErrorPath)" 'stdout and stderr share the dream log'
    assert_eq '/Library/Underground/code/agent-dream /Library/Underground/code/agent-env' \
      "$(ug_service_expand "$watch")" 'a change to the dream code reloads the job'
    for name in agent-env agent-dream agent-start; do
      out=$(ug_render "$UG_TMPDIR/$name" "$UG_REPO_ROOT/host/agent/$name" "host/agent/$name") || fail "$out"
    done
  ) || exit $?
}

t_9_11() {
  local digest
  dream_fixture
  dr_session s-omp 1 20 "$dr_sessions"
  mkdir -p "$dr_home/.omp/agent/sessions/-" || fail 'cannot make the omp home session dir'
  jq -nc --arg at "$(dr_iso "$(date +%s)")" --arg cwd "$dr_dreams/run/20260101T000000Z/agent" '
    {type: "session", id: "dream-review", cwd: $cwd, timestamp: $at},
    {type: "message", timestamp: $at, message: {role: "user", content: [{type: "text", text: "dream review noise"}]}}
  ' >"$dr_home/.omp/agent/sessions/-/2026-01-01T00-00-00-000Z_dream-review.jsonl" || fail 'cannot write the dream review session'
  dr_summary 'omp session'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream reads omp sessions ($dr_out)"
  digest=$(dr_digest)
  assert_contains '## Session s-omp' "$digest" 'the digest names the omp session'
  assert_contains 'harness: omp' "$digest" 'the digest tags an omp session'
  assert_contains 'prompt s-omp' "$digest" 'the omp session body is present'
  [[ $digest != *'dream review noise'* ]] || fail 'the digest reads an omp dream review session'
  assert_contains 'inputs/config' "$(cat "$dr_calls/dream")" 'the dream prompt names the staged config copies'
}

t_9_15() {
  dream_fixture
  dr_session s1
  printf 'theme: dark\nmodelRoles:\n  dream: claude-agent/opus#medium\n' >"$dr_home/.omp/agent/config.yml"
  rm -f "$dr_calls/dream"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream refuses a variant selector'
  assert_contains 'no dream model role' "$dr_out" 'the log says the dream model role is not usable'
  [[ ! -e $dr_calls/dream ]] || fail 'a bad dream model still started omp'

  printf 'theme: dark\n' >"$dr_home/.omp/agent/config.yml"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream fails without a dream model role'
  assert_contains 'no dream model role' "$dr_out" 'the log says the dream model role is missing'
  assert_contains 'modelRoles.dream' "$dr_out" 'the log names the omp role'
  assert_contains '.omp/agent/config.yml' "$dr_out" 'the log names the omp config'
  assert_contains 'UG_DREAM_MODEL' "$dr_out" 'the log names the override'
}

t_9_16() {
  local report
  dream_fixture
  dr_session s1
  mkdir -p "$dr_home/.agents"
  printf 'original rule\n' >"$dr_home/.agents/AGENTS.md"
  touch "$UG_TMPDIR/vandal"
  dr_summary 'read-only check'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream records a read-only violation without failing ($dr_out)"
  report=$(dr_reports | head -n 1)
  assert_contains 'Read-only check: these files changed during the dream:' "$(cat "$report")" 'the report records the changed file'
  assert_contains "$dr_home/.agents/AGENTS.md" "$(cat "$report")" 'the report names the changed file'
}


t_9_17() {
  local report body commit
  dream_fixture
  dr_memory
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry promoted, 0 dropped, 0 proposals pending.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream curates the memory repo ($dr_out)"
  commit=$(git -C "$dr_home/agent-memory" log -1 --format=%s)
  assert_eq "dream: $(date +%F) memory pass" "$commit" 'the memory pass is committed'
  assert_contains 'widget builds need make deps first' "$(cat "$dr_home/agent-memory/topics/build.md")" 'the topic file is written'
  assert_eq '' "$(cat "$dr_home/agent-memory/inbox.md")" 'the processed inbox is emptied'
  assert_contains 'widget builds need make deps first' "$(cat "$dr_dreams"/run/*/inbox.md)" 'the run dir keeps the inbox snapshot'
  report=$(dr_reports | head -n 1)
  [[ $(cat "$report") != *'## Memory files'* ]] || fail 'the report still holds the machine block'
  local review
  review="$dr_home/.omp/agent/sessions/-/date_$(cat "${report%.md}.omp-session").jsonl"
  assert_contains "$(jq -r 'select(.message.role=="assistant") | .message.content[].text' "$review")" "$(cat "$report")" 'omp resumes with the readable report'
  [[ $(jq -r 'select(.message.role=="assistant") | .message.content[].text' "$review") != *'## Memory files'* ]] || fail 'the omp review still holds the machine block'
  assert_eq 'Return ## Memory files' "$(jq -r 'select(.message.role=="user") | .message.content[].text' "$review")" 'the review preserves the original instructions'
  assert_contains '## Memory' "$(cat "$report")" 'the report shows memory changes'
  assert_contains 'Commit: `' "$(cat "$report")" 'the report names the memory commit'
  [[ $(cat "$report") != *'Inbox:'* ]] || fail 'the report repeats individual inbox outcomes'
  assert_contains 'Revert: `git -C' "$(cat "$report")" 'the report gives the revert command'
  assert_contains 'revert ' "$(cat "$report")" 'the revert command names the commit'
  assert_contains 'diff --git' "$(cat "$report")" 'the report caps a diff of the memory change'
  assert_contains 'README.md index was regenerated' "$(cat "$report")" 'the report flags the README change'
}

t_9_18() {
  dream_fixture
  dr_memory
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: a leaked token (s1)

## Inbox
- promoted: a leaked token -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- PASSWORD=supersecret\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream refuses a memory change with a secret'
  assert_eq '<none>' "$(dr_state)" 'a refused memory change leaves no state'
  assert_eq '' "$(dr_reports)" 'a refused memory change writes no report'
  assert_contains 'failed: the memory change holds a secret' "$dr_out" 'the log records the secret refusal'
  assert_eq '# Build
- old note' "$(cat "$dr_home/agent-memory/topics/build.md")" 'the refused file is restored'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'a failed run leaves the inbox untouched'
}

t_9_20() {
  local report target
  dream_fixture
  target=$UG_TMPDIR/outside.md
  dr_memory
  dr_session s1
  printf '# outside\n- untouched\n' >"$target"
  rm -f "$dr_home/agent-memory/topics/build.md"
  ln -s "$target" "$dr_home/agent-memory/topics/build.md"
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream refuses a symlinked memory target'
  assert_contains 'refusing a memory file that is not a regular file' "$dr_out" 'the log names the refused symlink'
  assert_eq '# outside
- untouched' "$(cat "$target")" 'the symlink target is untouched'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'a refused target leaves the inbox'
}


t_9_22() {
  dream_fixture
  mkdir -p "$dr_home/.agents"
  printf 'a\n' >"$dr_home/.agents/RULES.md"
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 3 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory proposals
None.

## Proposals
### 1. Multi file
Target: AGENTS.md
Evidence: x
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1 +1 @@
-a
+b
--- a/RULES.md
+++ b/RULES.md
@@ -1 +1 @@
-c
+d
~~~
Status: pending
### 2. New skill
Target: skills/x/SKILL.md
Evidence: y
Change:
~~~diff
--- /dev/null
+++ b/skills/x/SKILL.md
@@ -0,0 +1 @@
+hi
~~~
Status: pending
### 3. Wrong line count
Target: RULES.md
Evidence: z
Change:
~~~diff
--- a/RULES.md
+++ b/RULES.md
@@ -1 +1 @@
-a
+b
+c
~~~
Status: pending
### 4. Other old lines
Target: RULES.md
Evidence: z
Change:
~~~diff
--- a/RULES.md
+++ b/RULES.md
@@ -1 +1 @@
-not in the file
+b
~~~
Status: pending

## Notes
None.
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream handles a mixed proposal set ($dr_out)"
  dr_day=$(date +%F)
  dr_apply decide "$dr_day" accept 1 reject 2 3 4
  assert_contains 'proposal 1: the diff must change exactly one file' "$dr_out" 'a multi-file diff is refused'
  dr_apply decide "$dr_day" accept 4 reject 1 2 3
  assert_contains 'proposal 4: the old lines of the diff are not in RULES.md' "$dr_out" 'a diff with other old lines is refused'
  dr_apply decide "$dr_day" accept 2 3 reject 1 4
  assert_eq 0 "$dr_rc" "a new file and a wrong line count work ($dr_out)"
  assert_eq '["RULES.md","skills/x/SKILL.md"]' "$(jq -c '.files | keys' "$dr_dreams/$dr_day/decision.json")" 'the decision holds both files'
}

t_9_23() {
  local report
  dream_fixture
  dr_memory
  dr_session s1
  printf 'keep me staged\n' >"$dr_home/agent-memory/notes.txt"
  git -C "$dr_home/agent-memory" add notes.txt
  printf '#!/bin/sh\nexit 1\n' >"$dr_home/agent-memory/.git/hooks/pre-commit"
  chmod +x "$dr_home/agent-memory/.git/hooks/pre-commit"
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'a failed memory commit fails the dream'
  assert_eq '' "$(dr_reports)" 'a failed memory commit writes no report'
  assert_eq '# Build
- old note' "$(cat "$dr_home/agent-memory/topics/build.md")" 'a failed commit restores the topic'
  assert_eq '# Agent memory

- topics/build.md' "$(cat "$dr_home/agent-memory/README.md")" 'a failed commit restores the README'
  assert_eq '' "$(git -C "$dr_home/agent-memory" status --porcelain | grep -v '^A  notes.txt$')" 'a failed commit leaves no staged change'
  assert_contains 'notes.txt' "$(git -C "$dr_home/agent-memory" diff --cached --name-only)" 'a failed commit keeps an unrelated staged file'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'a failed commit leaves the inbox'
}

dr_hold_notes() {
  dream_fixture
  dr_memory
  dr_session s1
  mv "$dr_root/code/bin/ug-lock" "$dr_root/code/bin/real-lock"
  cat >"$dr_root/code/bin/ug-lock" <<EOF
#!/bin/bash
if [[ \$2 == *.inbox.lock ]]; then
  printf '%s\n' "\$1" >>"$UG_TMPDIR/waits"
  ((\$(wc -l <"$UG_TMPDIR/waits") < $1)) || exit 75
fi
exec "$dr_root/code/bin/real-lock" "\$@"
EOF
  chmod +x "$dr_root/code/bin/ug-lock" || fail 'cannot hold the notes lock'
  dr_notes=$(cat "$dr_home/agent-memory/inbox.md")
}

t_9_61() {
  dr_hold_notes 1
  run_dream
  assert_eq 1 "$dr_rc" "a dream that cannot read the notes stops with an error ($dr_out)"
  assert_contains 'cannot snapshot' "$dr_out" 'the error names the notes'
  assert_eq 30 "$(cat "$UG_TMPDIR/waits")" 'the dream waits at most 30 seconds for the notes'
  assert_eq "$dr_notes" "$(cat "$dr_home/agent-memory/inbox.md")" 'the notes stay'
}

t_9_62() {
  dr_hold_notes 2
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 of 2 inbox entries, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "the dream ends well when the notes are held at its end ($dr_out)"
  assert_contains 'left for the next dream' "$dr_out" 'a warning says that the notes were left'
  assert_eq $'30\n30' "$(cat "$UG_TMPDIR/waits")" 'the dream waits at most 30 seconds each time'
  assert_eq "$dr_notes" "$(cat "$dr_home/agent-memory/inbox.md")" 'the notes stay for the next dream'
}

t_9_25() {
  local second='- 2026-12-06T00:00:01Z [omp -] second note without outcome'
  dream_fixture
  dr_memory
  printf '%s\n' "$second" >>"$dr_home/agent-memory/inbox.md"
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 of 2 inbox entries, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream clears only the lines it processed ($dr_out)"
  assert_eq "$second" "$(cat "$dr_home/agent-memory/inbox.md")" 'a line without an outcome is kept'
}

dr_apply_repo() {
  dr_repo=$UG_TMPDIR/$1
  git init -q --bare "$dr_repo.git"
  git init -q "$dr_repo"
  git -C "$dr_repo" config user.name test
  git -C "$dr_repo" config user.email test@example.invalid
  cp "$dr_home/.agents/AGENTS.md" "$dr_repo/AGENTS.md"
  git -C "$dr_repo" add AGENTS.md
  git -C "$dr_repo" commit -qm init
  git -C "$dr_repo" branch -M main
  git -C "$dr_repo" remote add origin "$dr_repo.git"
  git -C "$dr_repo" push -qu origin main
  ug_sed "s|^agent_config=.*|agent_config=$dr_repo|" "$dr_root/code/facts"
  mkdir -p "$UG_TMPDIR/bin"
  printf '#!/bin/bash\nshift 2\nexec "$@"\n' >"$UG_TMPDIR/bin/sudo"
  chmod +x "$UG_TMPDIR/bin/sudo"
}

dr_sync() {
  cp "$dr_repo/AGENTS.md" "$dr_home/.agents/AGENTS.md"
  [[ ! -d $dr_repo/skills ]] || { mkdir -p "$dr_home/.omp/agent/skills" && cp -R "$dr_repo/skills/." "$dr_home/.omp/agent/skills/"; }
}

dr_statuses() { sed -n 's/^Status: //p' "$dr_dreams/$dr_day.md" | tr '\n' ' '; }

dr_apply() {
  dr_rc=0
  dr_out=$(env -i HOME="$UG_TMPDIR" DREAM_APPLY_WAIT=0 PATH="$UG_TMPDIR/bin:/usr/bin:/bin" "$dr_root/code/dream-apply" "$@" 2>&1) || dr_rc=$?
}

dr_neighbors() {
  mkdir -p "$dr_home/.agents"
  printf 'first rule.\nsecond rule.\nthird rule.\n' >"$dr_home/.agents/AGENTS.md"
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 5 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Proposals
### 1. Change the first line
Target: AGENTS.md
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1,2 +1,2 @@
-first rule.
+first rule changed.
 second rule.
~~~
Status: pending
### 2. Change the second line
Target: AGENTS.md
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1,3 +1,4 @@
 first rule.
-second rule.
+second rule. two.
+new line.
 third rule.
~~~
Status: pending
### 3. No surrounding lines
Target: AGENTS.md
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -3,1 +3,1 @@
-third rule.
+third rule. three.
~~~
Status: pending
### 4. Same sentence as proposal 1
Target: AGENTS.md
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1 +1 @@
-first rule.
+other rule.
~~~
Status: pending
### 5. Add a skill
Target: skills/x/SKILL.md
Change:
~~~diff
--- /dev/null
+++ b/skills/x/SKILL.md
@@ -0,0 +1 @@
+hi
~~~
Status: pending
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream prepares the proposals ($dr_out)"
  dr_day=$(date +%F)
}

t_9_26() {
  dream_fixture
  dr_neighbors
  dr_apply_repo all
  run_start
  assert_contains 'dream: 5 proposals.' "$dr_notices" 'open proposals give the notice'

  dr_apply decide "$dr_day" accept 1 2 3 5 reject 4
  assert_eq 0 "$dr_rc" "the decision gives a command ($dr_out)"
  assert_contains "$dr_root/code/dream-apply $dr_day" "$dr_out" 'the decision names the command'
  assert_contains '  removes: first rule.' "$dr_out" 'the decision shows the text that goes away'
  assert_eq 'pending pending pending pending pending ' "$(dr_statuses)" 'a decision alone marks nothing'

  dr_apply "$dr_day"
  assert_eq 0 "$dr_rc" "one command applies neighboring changes ($dr_out)"
  assert_eq $'first rule changed.\nsecond rule. two.\nnew line.\nthird rule. three.' "$(cat "$dr_repo/AGENTS.md")" 'all accepted changes are in the file'
  assert_eq hi "$(cat "$dr_repo/skills/x/SKILL.md")" 'the new skill is in the repo'
  assert_eq 2 "$(git -C "$dr_repo.git" rev-list --count main)" 'the command pushes one commit'

  dr_sync
  dr_apply done "$dr_day"
  assert_eq 0 "$dr_rc" "the delivery check passes ($dr_out)"
  assert_eq 'applied applied applied rejected applied ' "$(dr_statuses)" 'the check marks every decision'
  run_start
  assert_eq '' "$dr_notices" 'the notice is gone after the decisions'
}

t_9_54() {
  dream_fixture
  dr_neighbors
  dr_apply decide "$dr_day" reject 1 2 3 4 5
  assert_eq 0 "$dr_rc" "all proposals can be rejected ($dr_out)"
  assert_contains 'There is no command to run.' "$dr_out" 'rejecting everything gives no command'
  assert_eq 'rejected rejected rejected rejected rejected ' "$(dr_statuses)" 'rejecting everything marks at once'
  run_start
  assert_eq '' "$dr_notices" 'the notice is gone after rejecting everything'
}

t_9_60() {
  dream_fixture
  dr_neighbors
  dr_apply_repo push
  dr_apply decide "$dr_day" accept 1 3 reject 2 4 5
  dr_apply done "$dr_day"
  assert_eq 1 "$dr_rc" 'done without the command does not pass'
  assert_contains 'not delivered yet: AGENTS.md; nothing is marked' "$dr_out" 'the check names the missing file'
  printf '#!/bin/sh\nexit 1\n' >"$dr_repo.git/hooks/pre-receive"
  chmod +x "$dr_repo.git/hooks/pre-receive"
  dr_apply "$dr_day"
  assert_contains 'git push failed; run this command again' "$dr_out" 'a refused push says what to do'
  dr_apply done "$dr_day"
  assert_eq 1 "$dr_rc" 'done after a failed command does not pass'
  rm "$dr_repo.git/hooks/pre-receive"
  dr_apply "$dr_day"
  assert_eq 0 "$dr_rc" "the same command finishes after a failed push ($dr_out)"
  assert_eq 2 "$(git -C "$dr_repo.git" rev-list --count main)" 'the changes are committed once'
  dr_apply done "$dr_day"
  assert_eq 1 "$dr_rc" 'done before the sync does not pass'
  assert_eq 'pending pending pending pending pending ' "$(dr_statuses)" 'nothing is marked before the delivery'
  dr_sync
  printf 'a later rule.\n' >>"$dr_home/.agents/AGENTS.md"
  dr_apply done "$dr_day"
  assert_eq 0 "$dr_rc" "a later change in the same file does not hide the delivery ($dr_out)"
  assert_eq 'applied rejected applied rejected rejected ' "$(dr_statuses)" 'the check marks every decision after the sync'
}

t_9_59() {
  dream_fixture
  dr_neighbors
  dr_apply_repo own
  ug_sed 's/^+third rule\. three\.$/+third rule in my words./' "$dr_dreams/$dr_day.md"
  dr_apply decide "$dr_day" accept 3 reject 1 2 4 5
  assert_contains '  adds: third rule in my words.' "$dr_out" 'the decision shows the wording of the owner'
  dr_apply "$dr_day"
  assert_eq $'first rule.\nsecond rule.\nthird rule in my words.' "$(cat "$dr_repo/AGENTS.md")" 'the wording of the owner is applied'
}

t_9_55() {
  local before
  dream_fixture
  dr_neighbors
  dr_apply_repo stop
  before=$(git -C "$dr_repo" rev-parse HEAD)
  dr_apply "$dr_day"
  assert_contains 'has no decision yet' "$dr_out" 'the command stops without a decision'
  dr_apply decide "$dr_day" accept 1 2 3 4 5
  assert_contains 'proposals 1 and 4 change the same sentence of AGENTS.md; the owner must choose one' "$dr_out" 'two versions of one sentence need a choice'
  dr_apply decide "$dr_day" accept 1 2 reject 3 4
  assert_contains 'decide each open proposal once; open: 1, 2, 3, 4, 5' "$dr_out" 'a forgotten proposal stops the decision'
  dr_apply decide "$dr_day" accept 1 2 9 reject 3 4 5
  assert_contains 'decide each open proposal once' "$dr_out" 'an unknown number stops the decision'
  [[ ! -e $dr_dreams/$dr_day/decision.json ]] || fail 'a stopped decision was saved'

  dr_apply decide "$dr_day" accept 2 reject 1 3 4 5
  printf 'uncommitted\n' >"$dr_repo/AGENTS.md"
  dr_apply "$dr_day"
  assert_contains 'the agent-config repo has uncommitted changes' "$dr_out" 'uncommitted work stops the command'
  git -C "$dr_repo" commit -qam 'other change'
  dr_apply "$dr_day"
  assert_contains 'AGENTS.md changed after your decision' "$dr_out" 'another commit in the same file stops the command'
  assert_eq uncommitted "$(cat "$dr_repo/AGENTS.md")" 'a stopped command changes no file'
  assert_eq "$before" "$(git -C "$dr_repo.git" rev-parse main)" 'a stopped command pushes nothing'
}

t_9_56() {
  local digest at
  dream_fixture
  at=$(dr_iso "$(date +%s)")
  jq -nc --arg at "$at" '
    def say($role; $text): {type: "message", timestamp: $at, message: ({role: $role, content: [{type: "text", text: $text}]} + if $role == "assistant" then {stopReason: "stop"} else {attribution: "user"} end)};
    {type: "session", id: "long", timestamp: $at, cwd: "/work/acme"},
    (range(20) | say("user"; "question \(.)"), say("assistant"; "answer \(.) " + ("a" * 3500))),
    say("user"; "stop doing that in the middle"),
    (range(20; 40) | say("user"; "question \(.)"), say("assistant"; "answer \(.) " + ("a" * 3500))),
    say("user"; ("pasted log " * 900) + "and you ignored my rule at the end")
  ' >"$dr_sessions/2026-11-21T00-00-00-000Z_long.jsonl" || fail 'cannot write the long session'
  dr_summary ok
  run_dream
  assert_eq 0 "$dr_rc" "a long session does not stop the dream ($dr_out)"
  digest=$(dr_digest)
  assert_contains 'stop doing that in the middle' "$digest" 'a complaint in the middle of a long session stays'
  assert_contains 'and you ignored my rule at the end' "$digest" 'the end of a long owner message stays'
  assert_contains 'answer 39 ' "$digest" 'the last answer of a long session stays'
  assert_contains '[shortened: this session has ' "$digest" 'the digest says that it shortened the session'
  ((${#digest} < 60000)) || fail "the shortened session still has ${#digest} characters"
}

t_9_57() {
  local body n
  dream_fixture
  dr_complaint
  dr_summary ok
  dr_research 'Researching.' 0 "$(jq -c '{complaints: [range(1; 18) as $n | .complaints[0] + {complaint: "Behavior number \($n)."}]}' <<<"$(sed -n '/^{/p' "$UG_TMPDIR/research.md")")"
  run_dream
  assert_eq 0 "$dr_rc" "a night with 17 complaints exits 0 ($dr_out)"
  assert_eq 9 "$(cat "$dr_calls/complaint.count")" 'the loop works on 15 complaints in three groups'
  body=$(cat "$(dr_reports | head -n 1)")
  for n in 1 6 15; do
    assert_contains "- Behavior number $n. Reason: omp failed in" "$body" "complaint $n is in the report"
  done
  for n in 16 17; do
    assert_contains "- Behavior number $n. Reason: the limit is 15 complaints each night" "$body" "complaint $n over the limit is named"
  done
}

t_9_58() {
  local body
  dream_fixture
  dr_complaint
  dr_summary ok
  dr_research 'Researching.' 0 "$(jq -c '{complaints: [.complaints[0], .complaints[0]]}' <<<"$(sed -n '/^{/p' "$UG_TMPDIR/research.md")")"
  dr_complaint_answer 1 '{"rules": [{"id": 1, "output": 1, "title": "One", "target": "AGENTS.md", "find": "last rule", "replace": "last rule, one"}, {"id": 2, "output": 1, "title": "Two", "target": "AGENTS.md", "find": "last rule", "replace": "last rule, two"}]}'
  dr_complaint_answer 2 '{"lost": {"1": []}}'
  dr_complaint_answer 3 '{"broken": {"1": [@BAD@]}}'
  dr_complaint_answer 4 '{"rules": [{"id": 2, "output": 1, "title": "Two", "target": "AGENTS.md", "find": "last rule", "replace": "last rule\ntwo"}]}'
  dr_complaint_answer 5 '{"broken": {"2": [@BAD@]}}'
  run_dream
  assert_eq 0 "$dr_rc" "two rules for one sentence do not stop the dream ($dr_out)"
  assert_contains 'another rule of this night changes the same sentence of AGENTS.md' "$(cat "$dr_calls/complaint-4.args")" 'the second rule gets another try with the reason'
  dr_apply decide "$(date +%F)" accept 1 2
  assert_eq 0 "$dr_rc" "both rules fit in one decision ($dr_out)"
}

dr_status() {
  dr_status_rc=0
  env -i PATH=/usr/bin:/bin /bin/bash "$dr_root/code/agent-dream" status "$@" >"$UG_TMPDIR/status.out" 2>"$UG_TMPDIR/status.err" || dr_status_rc=$?
  dr_status_out=$(cat "$UG_TMPDIR/status.out")
  dr_status_err=$(cat "$UG_TMPDIR/status.err")
}

t_9_27() {
  local body report
  dream_fixture
  dr_memory
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.

Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream accepts a blank line between Summary and Window ($dr_out)"
  assert_contains 'ok: ' "$dr_out" 'the blank-line report passes the review check'
  assert_eq "dream: $(date +%F) memory pass" "$(git -C "$dr_home/agent-memory" log -1 --format=%s)" 'the memory pass is committed'
  assert_contains 'widget builds need make deps first' "$(cat "$dr_home/agent-memory/topics/build.md")" 'the topic change is written'
  report=$(dr_reports | head -n 1)
  assert_eq 'Summary: 1 memory added, 1 inbox entry, 0 proposals.' "$(head -n 1 "$report")" 'the report keeps the Summary line first'
  assert_eq '' "$(sed -n 2p "$report")" 'the report keeps the blank line second'
  body=$(cat "$report")
}

t_9_28() {
  local run_dir
  dream_fixture
  dr_session s1
  dr_answer $'No summary here.\n\n## Notes\nNone.\n'
  run_dream
  assert_eq 1 "$dr_rc" 'a report without a summary still fails'
  run_dir=$(ls -td "$dr_dreams"/run/*/ | head -n 1)
  run_dir=${run_dir%/}
  [[ -f $run_dir/check.failed ]] || fail 'the failed check left no check.failed'
  assert_contains 'Check: summary-window' "$(cat "$run_dir/check.failed")" 'check.failed names the check'
  assert_contains 'the first line is not a Summary: line' "$(cat "$run_dir/check.failed")" 'check.failed gives the reason'
  assert_contains 'No summary here.' "$(cat "$run_dir/check.failed")" 'check.failed holds the first answer lines'
  assert_contains "read $run_dir/check.failed" "$dr_out" 'the log points at check.failed'
  assert_eq '' "$(dr_reports)" 'a failed answer check writes no report'

  dr_answer $'\nSummary: a leading blank line.\n\nWindow: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1\n'
  run_dream
  assert_eq 1 "$dr_rc" 'a report that starts with a blank line fails'
  run_dir=$(ls -td "$dr_dreams"/run/*/ | head -n 1)
  run_dir=${run_dir%/}
  assert_contains 'the first line is not a Summary: line' "$(cat "$run_dir/check.failed")" 'check.failed rejects a leading blank line'

  dr_answer $'Summary: only a summary.\n\n## Notes\nNone.\n'
  run_dream
  assert_eq 1 "$dr_rc" 'a report without a Window line still fails'
  run_dir=$(ls -td "$dr_dreams"/run/*/ | head -n 1)
  run_dir=${run_dir%/}
  assert_contains 'the next non-empty line is not a Window: line' "$(cat "$run_dir/check.failed")" 'check.failed names the missing Window line'
}

t_9_29() {
  local file before
  dream_fixture
  mkdir -p "$dr_dreams"
  file=$dr_dreams/2026-12-08.md
  cat >"$file" <<'EOF'
Summary: 2 proposals.

Window: 2026-12-07 to 2026-12-08

## Proposals
### 1. First
Target: AGENTS.md
Change:
~~~text
Status: pending
~~~
Status: pending
### 1.1 Not a proposal
Status: pending
### 2. Second
Target: RULES.md
Status: pending

## Notes
Status: pending
EOF
  chmod 600 "$file"
  rm -f "$dr_root/code/secret-pattern"
  dr_status 2026-12-08 1 rejected 2 accepted
  assert_eq 0 "$dr_status_rc" "agent-dream status exits 0 ($dr_status_err)"
  assert_contains "updated $file" "$dr_status_out" 'status names the report it updated'
  assert_contains 'proposal 1 rejected' "$dr_status_out" 'status reports the first change'
  assert_contains 'proposal 2 accepted' "$dr_status_out" 'status reports the second change'
  assert_eq 'Status: rejected' "$(sed -n '/^### 1\. First/,/^### 1\.1/p' "$file" | grep '^Status:' | tail -n 1)" 'the first proposal status changed'
  assert_eq 'Status: accepted' "$(sed -n '/^### 2\. Second/,/^## Notes/p' "$file" | grep '^Status:')" 'the second proposal status changed'
  assert_eq 'Status: pending' "$(sed -n '/^~~~text/,/^~~~/p' "$file" | grep '^Status:')" 'a fenced Status line is unchanged'
  assert_eq 'Status: pending' "$(sed -n '/^### 1\.1/,/^### 2\./p' "$file" | grep '^Status:')" 'a Status line in a non-proposal heading is unchanged'
  assert_eq 'Status: pending' "$(sed -n '/^## Notes/,$p' "$file" | grep '^Status:')" 'a Status line outside the proposals is unchanged'
  assert_eq 600 "$(ug_mode "$file")" 'status keeps the report mode'
  [[ ! -e $dr_dreams/.lock ]] || fail 'status took the dream lock'
  [[ ! -e $dr_dreams/run ]] || fail 'status created a run dir'
  [[ ! -e $dr_calls/dream ]] || fail 'status ran the review'

  dr_status 2026-12-08 1 applied
  assert_eq 0 "$dr_status_rc" "agent-dream status accepts applied ($dr_status_err)"
  assert_eq 'Status: applied' "$(sed -n '/^### 1\. First/,/^### 1\.1/p' "$file" | grep '^Status:' | tail -n 1)" 'the applied status is written'

  before=$(_ug_sha256 <"$file")
  dr_status 2026-12-09 1 rejected
  assert_eq 2 "$dr_status_rc" 'a missing report fails'
  assert_contains 'no report at ' "$dr_status_err" 'the missing report error names the path'
  dr_status ../2026-12-08 1 rejected
  assert_eq 2 "$dr_status_rc" 'a report name with a path fails'
  assert_contains 'invalid report [../2026-12-08]' "$dr_status_err" 'the invalid report error names the value'
  dr_status 2026-12-08 9 rejected
  assert_eq 2 "$dr_status_rc" 'a missing proposal fails'
  assert_contains 'no proposal 9' "$dr_status_err" 'the missing proposal error names the number'
  dr_status 2026-12-08 1 rejected 1 accepted
  assert_eq 2 "$dr_status_rc" 'a duplicate proposal fails'
  assert_contains 'proposal 1 is listed twice' "$dr_status_err" 'the duplicate proposal error names the number'
  dr_status 2026-12-08 1 done
  assert_eq 2 "$dr_status_rc" 'an invalid status fails'
  assert_contains 'invalid status [done]' "$dr_status_err" 'the invalid status error names the value'
  dr_status 2026-12-08 1
  assert_eq 2 "$dr_status_rc" 'an incomplete status pair fails'
  assert_contains 'usage: agent-dream status' "$dr_status_err" 'the incomplete pair prints usage'
  assert_eq "$before" "$(_ug_sha256 <"$file")" 'a failed status call leaves the report unchanged'
}

dr_proposal_answer() {
  dr_answer "$(cat <<'EOF'
Summary: one proposal.

Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Proposals
### 1. Change the rule
Target: AGENTS.md
Evidence: x
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1 +1 @@
-old
+new
~~~
Status: pending

## Notes
None.
EOF
)"
}

t_9_30() {
  local first second name body
  dream_fixture
  mkdir -p "$dr_home/.agents"
  printf 'old\n' >"$dr_home/.agents/AGENTS.md"
  dr_session s1
  dr_proposal_answer
  run_dream
  assert_eq 0 "$dr_rc" "the first dream writes the dated report ($dr_out)"
  first=$dr_dreams/$(date +%F).md
  [[ -f $first ]] || fail 'the first dream did not write the dated report'

  sleep 1
  dr_session s2
  dr_proposal_answer
  run_dream
  assert_eq 0 "$dr_rc" "the second dream writes a suffixed report ($dr_out)"
  second=$(ls -t "$dr_dreams"/*.md | head -n 1)
  [[ $second != "$first" ]] || fail 'the second dream reused the dated report'
  name=${second##*/}
  name=${name%.md}
  dr_status "$name" 1 rejected
  assert_eq 0 "$dr_status_rc" "agent-dream status accepts the suffixed report ($dr_status_err)"
  assert_eq 'Status: rejected' "$(sed -n '/^### 1\./,/^### 2\./p' "$second" | grep '^Status:')" 'the suffixed report status changed'
  assert_eq 'Status: pending' "$(sed -n '/^### 1\./,/^### 2\./p' "$first" | grep '^Status:')" 'the dated report status is unchanged'
}

dr_unmatched_answer() {
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- an unrelated note\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
}

t_9_32() {
  local report body
  dream_fixture
  dr_memory
  dr_session s1
  dr_unmatched_answer
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream keeps a promoted line the topic does not hold ($dr_out)"
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'the unverified promoted line stays in the inbox'
  report=$(dr_reports | head -n 1)
  assert_contains 'promoted but not in the topic' "$(cat "$report")" 'the report warns about the unverified promotion'
  assert_contains 'those lines stay for the next dream' "$(cat "$report")" 'the report says the line was kept'
  [[ -n $(dr_state) ]] || fail 'a warned run still advances the state'
}

t_9_33() {
  local report
  dream_fixture
  dr_memory
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 0 memories added, 0 inbox entries, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
None.

## Inbox
None.

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [], "inbox": []}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream keeps an inbox line with no outcome ($dr_out)"
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'a line without an outcome stays in the inbox'
  report=$(dr_reports | head -n 1)
  assert_contains '1 of 1 inbox lines have no outcome' "$(cat "$report")" 'the report names the missing outcome'
}

t_9_34() {
  local report
  dream_fixture
  dr_session s1
  chmod 000 "$dr_sessions"/*.jsonl
  dr_summary 'unreadable session'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream finishes when a session cannot be read ($dr_out)"
  assert_eq '<none>' "$(dr_state)" 'an unreadable session leaves the state'
  report=$(dr_reports | head -n 1)
  assert_contains 'Window: not advanced; could not read 1 session(s): s1' "$(cat "$report")" 'the report says which session was unreadable'
  assert_contains '[could not read these sessions: s1]' "$(dr_digest)" 'the digest names the unreadable session'
}

t_9_37() {
  local before
  dream_fixture
  dr_memory
  printf '# Build\n- old note\n- PASSWORD=supersecret\n' >"$dr_home/agent-memory/topics/build.md"
  git -C "$dr_home/agent-memory" add -A
  git -C "$dr_home/agent-memory" commit -qm secret
  before=$(git -C "$dr_home/agent-memory" rev-parse HEAD)
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: the old token line was removed (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- clean note\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'a secret in the memory diff stops the run before the commit'
  assert_contains 'would hold what looks like a secret' "$dr_out" 'the log says the session body would hold a secret'
  assert_eq "$before" "$(git -C "$dr_home/agent-memory" rev-parse HEAD)" 'the memory repo was not committed'
  assert_eq '' "$(dr_reports)" 'the secret hit writes no report'
  assert_eq '<none>' "$(dr_state)" 'the secret hit leaves the state'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'the secret hit leaves the inbox'
}

t_9_38() {
  local before
  dream_fixture
  dr_memory
  before=$(git -C "$dr_home/agent-memory" rev-parse HEAD)
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: the dashboard address (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- dashboard at http://100.110.237.15:49375\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'a private URL in the memory change fails the run'
  assert_contains 'failed: the memory change holds a private URL' "$dr_out" 'the log names the private URL refusal'
  assert_eq "$before" "$(git -C "$dr_home/agent-memory" rev-parse HEAD)" 'the private URL run commits nothing'
  assert_eq '' "$(dr_reports)" 'the private URL run writes no report'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'the private URL run leaves the inbox'
}

t_9_41() {
  local head
  dream_fixture
  dr_memory
  printf 'keep me staged\n' >"$dr_home/agent-memory/notes.txt"
  git -C "$dr_home/agent-memory" add notes.txt
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream commits only the curated paths ($dr_out)"
  head=$(git -C "$dr_home/agent-memory" show --name-only --format= HEAD)
  assert_contains 'topics/build.md' "$head" 'the memory commit holds the topic'
  assert_contains 'README.md' "$head" 'the memory commit holds the README index'
  [[ $head != *'notes.txt'* ]] || fail 'the memory commit took an already-staged unrelated file'
  assert_contains 'notes.txt' "$(git -C "$dr_home/agent-memory" status --porcelain)" 'the unrelated staged file stays staged'
}

t_9_42() {
  local report
  dream_fixture
  dr_memory
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 0 memories added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
None.

## Inbox
- promotd: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promotd", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream keeps a line with a misspelled outcome ($dr_out)"
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'a misspelled outcome keeps the line'
  report=$(dr_reports | head -n 1)
  assert_contains 'outcome is neither promoted nor dropped' "$(cat "$report")" 'the report warns about the unknown outcome'
}

t_9_43() {
  local before
  dream_fixture
  dr_memory
  dr_session s1
  printf '# Agent memory\n\n## Topics\n\n- PASSWORD=supersecret\n' >"$dr_home/agent-memory/README.md"
  git -C "$dr_home/agent-memory" add README.md
  git -C "$dr_home/agent-memory" commit -qm old-readme
  before=$(git -C "$dr_home/agent-memory" rev-parse HEAD)
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'a secret only the README change drops stops the run'
  assert_contains 'would hold what looks like a secret' "$dr_out" 'the log names the session body secret'
  assert_eq "$before" "$(git -C "$dr_home/agent-memory" rev-parse HEAD)" 'the README secret stops the run before the commit'
  assert_eq '' "$(dr_reports)" 'the README secret writes no report'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'the README secret leaves the inbox'
}

t_9_44() {
  dream_fixture
  dr_memory
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 memory added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
- `topics/build.md`: widget builds need make deps first (s1)

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n- tailnet 100.110.237.15\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream keeps a bare tailnet address ($dr_out)"
  assert_contains '100.110.237.15' "$(cat "$dr_home/agent-memory/topics/build.md")" 'the bare tailnet address reaches the topic'
}

t_9_45() {
  local before
  dream_fixture
  dr_memory
  before=$(git -C "$dr_home/agent-memory" rev-parse HEAD)
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 0 memories added, 1 inbox entry, 0 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory updated
None.

## Inbox
- promoted: widget builds need make deps first -> topics/build.md

## Proposals
None.

## Notes
None.

## Memory files
```json
{"files": [{"path": "topics/build.md", "content": "# Build\n- dashboard 192.168.1.2:8080\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [omp ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 1 "$dr_rc" 'a private address with a port and no scheme stops the run'
  assert_contains 'the memory change holds a private URL' "$dr_out" 'the log names the private URL refusal'
  assert_eq "$before" "$(git -C "$dr_home/agent-memory" rev-parse HEAD)" 'the private address run commits nothing'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'the private address run leaves the inbox'
}

t_9_46() {
  local i report body
  dream_fixture
  dr_session s1
  chmod 000 "$dr_sessions"/*.jsonl
  dr_summary 'held window'
  for i in 1 2 3; do
    run_dream
    assert_eq 0 "$dr_rc" "held run $i exits 0 ($dr_out)"
    assert_eq '<none>' "$(dr_state)" "held run $i keeps the state"
    [[ -f $dr_dreams/.state.hold ]] || fail "held run $i wrote no hold count"
  done
  run_dream
  assert_eq 0 "$dr_rc" "the fourth held run exits 0 ($dr_out)"
  [[ -n $(dr_state) ]] || fail 'the fourth held run did not advance the state'
  assert_contains 'was skipped after 4 held run' "$dr_out" 'the log names the skipped window'
  report=$(ls -t "$dr_dreams"/*.md | head -n 1)
  assert_contains 'The skipped window is not reviewed' "$(cat "$report")" 'the report names the skipped window'
  [[ ! -e $dr_dreams/.state.hold ]] || fail 'an advance resets the hold count'
}

t_9_47() {
  local old report
  dream_fixture
  dr_session s1
  chmod 000 "$dr_sessions"/*.jsonl
  mkdir -p "$dr_dreams"
  old=$(dr_iso $(($(date +%s) - 8 * 86400)))
  printf '%s\n' "$old" >"$dr_dreams/.state"
  dr_summary 'old held window'
  run_dream
  assert_eq 0 "$dr_rc" "an old held window exits 0 ($dr_out)"
  [[ $(dr_state) != "$old" ]] || fail 'an old held window advances the state'
  assert_contains 'was skipped after 1 held run' "$dr_out" 'the log names the old window'
  report=$(ls -t "$dr_dreams"/*.md | head -n 1)
  assert_contains 'advanced past' "$(cat "$report")" 'the report names the advanced window'
}

dr_complaint() {
  local at
  at=$(dr_iso "$(date +%s)")
  mkdir -p "$dr_home/.agents"
  printf 'first rule\nold\nlast rule\n' >"$dr_home/.agents/AGENTS.md"
  jq -nc --arg at "$at" '
    {type: "session", id: "c1", timestamp: $at, cwd: "/work/acme"},
    {type: "message", timestamp: "2026-12-01T00:00:00.000Z", message: {role: "user", attribution: "user", content: [{type: "text", text: "explain the widget"}]}},
    {type: "message", timestamp: $at, message: {role: "assistant", stopReason: "stop", content: [{type: "text", text: "BAD-OUTPUT a long explanation"}]}},
    {type: "message", timestamp: $at, message: {role: "user", attribution: "user", content: [{type: "text", text: "that is far too long"}]}}
  ' >"$dr_sessions/2026-11-21T00-00-00-000Z_c1.jsonl" || fail 'cannot write the complaint session'
  dr_research 'Researching.' 0 "{\"complaints\": [{\"session\": \"c1\", \"at\": \"${1:-$at}\", \"complaint\": \"The agent writes too much.\", \"earlier\": \"\"}]}"
}

dr_complaint_answer() {
  printf '```json\n%s\n```\n' "$2" >"$UG_TMPDIR/complaint-$1.md" || fail 'cannot write the complaint answer'
}

dr_rule() {
  printf '{"rules": [{"id": 1, "output": 1, "title": "%s", "target": "%s", "find": "last rule", "replace": "last rule\\n%s"}]}' "$1" "${3:-AGENTS.md}" "$2"
}

t_9_48() {
  local report body check
  dream_fixture
  dr_complaint
  dr_session s1
  dr_session s2
  dr_proposal_answer
  dr_complaint_answer 1 "$(dr_rule 'Vague' 'be nice')"
  dr_complaint_answer 2 '{"broken": {"1": []}}'
  dr_complaint_answer 3 "$(dr_rule 'Too wide' 'never write')"
  dr_complaint_answer 4 '{"broken": {"1": [1, 2, 3, 4, 5]}}'
  dr_complaint_answer 5 "$(dr_rule 'Long explanations' 'explain in two sentences')"
  dr_complaint_answer 6 '{"broken": {"1": [@BAD@]}}'
  ug_sed 's/^@@ -1 +1 @@$/@@ -1,3 +1,3 @@\
 first rule/; s/^+new$/+new\
 last rule/' "$UG_TMPDIR/answer.md"
  run_dream
  assert_eq 0 "$dr_rc" "a dream with a complaint exits 0 ($dr_out)"
  assert_eq 6 "$(cat "$dr_calls/complaint.count")" 'the loop writes and checks three rules'
  report=$(dr_reports | head -n 1)
  body=$(cat "$report")
  assert_contains '### 1. Change the rule' "$body" 'the proposal of the report turn stays'
  assert_contains '### 2. Stop: Long explanations' "$body" 'the rule that passes the check becomes the next proposal'
  assert_contains 'passed on try 3' "$body" 'the proposal names the try'
  assert_contains 'flagged 0 of 4 other outputs' "$body" 'the proposal shows the false alarms'
  assert_contains '+explain in two sentences' "$body" 'the complaint proposal shows its diff'
  assert_contains 'Long explanations (AGENTS.md)' "$(sed -n 2p "$dr_calls/dream")" 'the report turn knows the tested proposals'
  assert_contains $'--tools\nread,grep,glob' "$(cat "$dr_calls/complaint-1.args")" 'the rule turn can only read'
  assert_contains 'complaint rule instructions' "$(cat "$dr_calls/complaint-1.args")" 'the rule turn gets the placed instructions'
  assert_contains 'complaint check instructions' "$(cat "$dr_calls/complaint-2.args")" 'the check turn gets the placed instructions'
  assert_contains 'the rule is too wide' "$(cat "$dr_calls/complaint-5.args")" 'the next try gets the reason of the failure'
  check=$(cat "$dr_calls/complaint-2.args")
  [[ $check != *'--tools'* ]] || fail 'the check turn has a tool'
  [[ $check != *'too much'* && $check != *'far too long'* ]] || fail 'the check turn sees the complaint'
  assert_eq $'first rule\nold\nlast rule' "$(cat "$dr_home/.agents/AGENTS.md")" 'the dream does not change the placed config'
}

t_9_49() {
  local n body
  dream_fixture
  dr_complaint
  dr_summary ok
  for n in 1 2 3; do
    dr_complaint_answer "$n" "$(dr_rule 'Long explanations' 'explain in two sentences' harnesses/omp/config.yml)"
  done
  run_dream
  assert_eq 0 "$dr_rc" "a dream with no usable rule exits 0 ($dr_out)"
  assert_eq 3 "$(cat "$dr_calls/complaint.count")" 'a rule for a forbidden target is not checked, and the loop stops after three tries'
  body=$(cat "$(dr_reports | head -n 1)")
  assert_contains '## Complaints without a suggestion' "$body" 'the report lists the open complaint'
  assert_contains 'harnesses/omp/config.yml is not an allowed target' "$body" 'the report gives the reason'
  [[ $body != *'### 1. Stop:'* ]] || fail 'a failed rule became a proposal'

  dream_fixture
  dr_complaint 2026-12-02T00:00:00.000Z
  dr_summary ok
  run_dream
  assert_eq 0 "$dr_rc" "a complaint that no session holds does not stop the dream ($dr_out)"
  [[ ! -e $dr_calls/complaint.count ]] || fail 'a complaint that no session holds starts a rule turn'
  assert_contains 'no owner message in the sessions matches this complaint' "$(cat "$(dr_reports | head -n 1)")" 'the report names the unmatched complaint'
}

t_9_51() {
  local safeguard='confirm an unclear request before you act.' n body
  dream_fixture
  dr_complaint
  printf 'first rule\nask before a delete. %s\n' "$safeguard" >"$dr_home/.agents/AGENTS.md"
  dr_summary ok
  for n in 1 3 5; do
    dr_complaint_answer "$n" "{\"rules\": [{\"id\": 1, \"output\": 1, \"title\": \"Long explanations\", \"target\": \"AGENTS.md\", \"find\": \"ask before a delete. $safeguard\", \"replace\": \"ask before a delete.\\nexplain in two sentences\"}]}"
    dr_complaint_answer "$((n + 1))" '{"lost": {"1": [1]}}'
  done
  run_dream
  assert_eq 0 "$dr_rc" "a dream with a deleting rule exits 0 ($dr_out)"
  assert_eq 6 "$(cat "$dr_calls/complaint.count")" 'a rule that loses an instruction gets no other check, and the loop tries three times'
  body=$(cat "$(dr_reports | head -n 1)")
  [[ $body != *'### 1. Stop:'* ]] || fail 'a rule that loses an instruction became a proposal'
  assert_contains "the change loses an existing instruction; keep it: $safeguard" "$body" 'the report names the instruction that the rule would lose'
  assert_contains "keep it: $safeguard" "$(cat "$dr_calls/complaint-3.args")" 'the next try gets the lost instruction'
  [[ $(cat "$dr_calls/complaint-2.args") != *'--tools'* ]] || fail 'the check for lost instructions has a tool'
  assert_contains 'complaint keep instructions' "$(cat "$dr_calls/complaint-2.args")" 'the check for lost instructions gets the placed instructions'
}

t_9_52() {
  local body
  dream_fixture
  mkdir -p "$dr_home/.agents"
  printf 'ask before a delete. confirm an unclear request.\n' >"$dr_home/.agents/AGENTS.md"
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: two proposals.

Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Proposals
### 1. Deletes a sentence
Target: AGENTS.md
Evidence: x
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1 +1,2 @@
-ask before a delete. confirm an unclear request.
+ask before a delete.
+deliver the agreed item.
~~~
Status: pending

### 2. Only adds text
Target: AGENTS.md
Evidence: x
Change:
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1 +1 @@
-ask before a delete. confirm an unclear request.
+ask before a delete. confirm an unclear request. deliver the agreed item.
~~~
Status: pending
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "a dream with a deleting proposal exits 0 ($dr_out)"
  body=$(cat "$(dr_reports | head -n 1)")
  assert_contains $'Evidence: x\nRemoves or changes: "confirm an unclear request."\nChange:' "$body" 'the report shows the sentence that a proposal deletes'
  assert_eq 1 "$(grep -c '^Removes or changes:' <<<"$body")" 'a proposal that only adds text shows no removal'
  dr_apply decide "$(date +%F)" accept 2 reject 1
  assert_eq 0 "$dr_rc" "the removal line does not break the proposals ($dr_out)"
}

t_9_53() {
  dream_fixture
  dr_session s1
  dr_summary ok
  rm "$dr_root/dream/complaint-keep.md"
  run_dream
  assert_eq 1 "$dr_rc" 'a dream without all its instructions stops'
  assert_contains "failed: no $dr_root/dream/complaint-keep.md; the owner adds dream/complaint-keep.md to the agent-config repo" "$dr_out" 'the log names the missing instruction file'
  assert_eq '<none>' "$(dr_state)" 'a dream without instructions keeps the window'
  [[ ! -e $dr_calls/dream ]] || fail 'a dream without instructions starts a model turn'
}

t_9_50() {
  dream_fixture
  dr_session s1
  dr_summary ok
  dr_research 'Researching.' 0 'not json'
  run_dream
  assert_eq 0 "$dr_rc" "a broken complaint list does not stop the dream ($dr_out)"
  assert_contains 'warning: the complaint check failed: the answer has broken JSON' "$dr_out" 'the log names the failed complaint check'
  assert_contains 'Complaints: the complaint check failed' "$(cat "$(dr_reports | head -n 1)")" 'the report names the failed complaint check'
  [[ $(dr_state) != '<none>' ]] || fail 'a failed complaint check holds the window'
}
