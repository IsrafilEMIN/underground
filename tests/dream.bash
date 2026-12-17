# shellcheck shell=bash

dr_env_vars='^(HOME|TMPDIR|PATH|STRATA_API_KEY|GIT_CONFIG_[A-Z0-9_]+)='

dr_iso() { date -u -r "$1" +%Y-%m-%dT%H:%M:%S.000Z; }

dr_age() {
  local seconds=$1
  shift
  touch -t "$(date -r $(($(date +%s) - seconds)) +%Y%m%d%H%M.%S)" "$@" || fail "cannot age $*"
}

dream_fixture() {
  local name
  ug_mktemp_dir
  dr_home=$UG_TMPDIR/home
  dr_root=$UG_TMPDIR/root
  dr_dreams=$dr_home/.omp/agent/dreams
  dr_sessions=$dr_home/.omp/agent/sessions/-work-acme-widget
  dr_pi_sessions=$dr_home/.pi/agent/sessions/-work-acme-widget
  dr_claude_sessions=$dr_home/.claude/projects/-work-acme
  dr_calls=$UG_TMPDIR/calls
  dr_log=$dr_root/logs/agent-dream.log
  mkdir -p "$dr_root/code/bin" "$dr_root/logs" "$dr_root/status" "$dr_sessions" "$dr_pi_sessions" \
    "$dr_claude_sessions" "$dr_calls" "$dr_home/.omp/agent" "$UG_TMPDIR/oc" || fail 'cannot make the fixture dirs'
  cat >"$dr_home/.omp/agent/config.yml" <<'YAML'
modelRoles:
  dream: "@slow"
  slow: claude-agent/opus#medium
YAML
  printf 'engine-secret\n' >"$dr_root/engine-key"
  # A fresh backup keeps the backup notice out of the dream notices.
  date +%s >"$dr_root/status/backup-last"
  : >"$dr_root/code/ug-notices.ts"
  mkdir -p "$dr_root/code/agy-plugins/underground" || fail 'cannot make the guard tree'
  : >"$dr_root/code/agy-plugins/underground/omp-guard.mjs"
  cp "$UG_REPO_ROOT/host/agent/dream-prompt.md" "$dr_root/code/dream-prompt.md" || fail 'cannot copy the dream prompt'
  cp "$UG_REPO_ROOT/host/agent/secret-pattern" "$dr_root/code/secret-pattern" || fail 'cannot copy the secret pattern'
  cp "$UG_REPO_ROOT/host/facts" "$dr_root/code/facts" || fail 'cannot copy the facts'
  for name in agent-env agent-start agent-dream; do
    render "$UG_REPO_ROOT/host/agent/$name" "$dr_root/code/$name" \
      AGENT_HOME="$dr_home" ROOT="$dr_root"
  done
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
cat '$UG_TMPDIR/answer.md' 2>/dev/null
exit \$(cat '$UG_TMPDIR/omp.rc' 2>/dev/null || echo 0)
EOF
  chmod +x "$dr_root/code/omp-stub"
  ln -s "$dr_root/code/omp-stub" "$dr_root/code/bin/omp"
  printf '{"data":[]}\n' >"$UG_TMPDIR/oc-list.json"
  cat >"$dr_root/code/opencode-stub" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$dr_calls/opencode'
standalone=
for a in "\$@"; do
  [[ \$a == --standalone ]] && standalone=1
done
if [[ -e '$UG_TMPDIR/oc-service-down' && -z \$standalone && \${1:-} == api ]]; then
  exit 1
fi
if [[ \${1:-} == --standalone ]]; then
  shift
fi
if [[ \${1:-} == serve ]]; then
  [[ ! -e '$UG_TMPDIR/oc-serve-fail' ]] || exit 1
  printf 'server listening on http://127.0.0.1:1\nserver password stub\n'
  sleep 2
  exit 0
fi
if [[ \${1:-} == --server ]]; then
  shift 2
fi
if [[ \${1:-} == run ]]; then
  pwd >'$dr_calls/opencode.cwd'
  [[ ! -e '$UG_TMPDIR/vandal' ]] || printf 'tampered\n' >>'$dr_home/.agents/AGENTS.md'
  env | grep -E '$dr_env_vars' | LC_ALL=C sort >'$dr_calls/opencode.env'
  case "\$*" in
    *'--session ses_review_stub'*)
      cat '$UG_TMPDIR/answer.jsonl' 2>/dev/null || :
      exit \$(cat '$UG_TMPDIR/opencode.rc' 2>/dev/null || echo 0)
      ;;
    *'--session '*)
      exit 1
      ;;
    *)
      cat '$UG_TMPDIR/research.jsonl' 2>/dev/null || :
      exit \$(cat '$UG_TMPDIR/research.rc' 2>/dev/null || echo 0)
      ;;
  esac
fi
if [[ \${1:-} == api ]]; then
  method=\${2:-}
  path=\${3:-}
  case "\$method \$path" in
    'get /api/session?limit=1') printf '{"data":[],"cursor":{"next":null}}\n' ;;
    'get /api/info') printf '{"version":"stub"}\n' ;;
    'get /api/session?limit=100'*)
      if [[ -f '$UG_TMPDIR/oc-pages.json' ]]; then
        page=\$(cat '$UG_TMPDIR/oc-page.next' 2>/dev/null || printf 0)
        page=\$((page + 1))
        printf '%s\n' "\$page" >'$UG_TMPDIR/oc-page.next'
        /usr/bin/jq -c --argjson n "\$page" '.pages[\$n - 1] // {data:[],cursor:{next:null}}' '$UG_TMPDIR/oc-pages.json'
      else
        cat '$UG_TMPDIR/oc-list.json' 2>/dev/null || printf '{"data":[],"cursor":{"next":null}}\n'
      fi
      ;;
    'get /api/agent') printf '{"data":[{"id":"main","name":"main","mode":"primary"},{"id":"build","name":"build","mode":"primary"}]}\n' ;;
    'get /api/session?search='*) cat '$UG_TMPDIR/oc-search.json' 2>/dev/null || printf '{"data":[]}\n' ;;
    'get /api/experimental/session/'*'/export')
      id=\${path#/api/experimental/session/}
      id=\${id%/export}
      cat '$UG_TMPDIR/oc/'\$id.json 2>/dev/null || exit 1
      ;;
    'post /api/experimental/session/import')
      [[ ! -f '$UG_TMPDIR/import.rc' ]] || exit \$(cat '$UG_TMPDIR/import.rc')
      data=
      prev=
      for a in "\$@"; do
        [[ \$prev == --data ]] && data=\$a
        prev=\$a
      done
      printf '%s' "\$data" >'$dr_calls/import.json'
      printf '{"data":{"id":"ses_dream_stub"}}\n'
      ;;
    'post /api/session/'*'/synthetic') printf '{"data":{}}\n' ;;
    'patch /api/session/'*) printf '{"data":{}}\n' ;;
    *) exit 1 ;;
  esac
  exit 0
fi
exit 1
EOF
  chmod +x "$dr_root/code/opencode-stub"
  ln -s "$dr_root/code/opencode-stub" "$dr_root/code/bin/opencode"
  cat >"$dr_root/code/bin/sqlite3" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$dr_calls/sqlite3'
exec /usr/bin/sqlite3 "\$@"
EOF
  chmod +x "$dr_root/code/bin/sqlite3"
  dr_research
}

dr_research() {
  local sid=${1-ses_review_stub} text=${2-Researching the digest and the staged inputs.} finish=${3:-stop}
  jq -nc --arg sid "$sid" --arg text "$text" --arg finish "$finish" '
    def s: if $sid == "" then {} else {sessionID: $sid} end;
    ({type: "step_start"} + s),
    ({type: "text", part: ({type: "text", text: "Reading the digest."} + s)} + s),
    ({type: "step_start"} + s),
    ({type: "text", part: ({type: "text", text: $text} + s)} + s),
    ({type: "step_finish", part: ({type: "step-finish", reason: $finish} + s)} + s)
  ' >"$UG_TMPDIR/research.jsonl" || fail 'cannot write the opencode research'
}

dr_answer() {
  local text=$1 rc=${2:-0}
  printf '%s' "$text" >"$UG_TMPDIR/answer.md"
  printf '%s\n' "$rc" >"$UG_TMPDIR/opencode.rc"
  jq -nc --arg t "$text" '{type: "step_start", sessionID: "ses_review_stub", part: {type: "step-start", sessionID: "ses_review_stub"}},
    {type: "text", sessionID: "ses_review_stub", part: {type: "text", sessionID: "ses_review_stub", text: $t}},
    {type: "step_finish", sessionID: "ses_review_stub", part: {type: "step-finish", sessionID: "ses_review_stub", reason: "stop"}}' >"$UG_TMPDIR/answer.jsonl" || fail 'cannot write the opencode answer'
}

dr_summary() {
  dr_answer "Summary: $1
Window: 2026-12-06 to 2026-12-07, 1 sessions by harness: opencode 1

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
  dr_memory_line='- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first'
  mkdir -p "$dr_memory_dir/topics" || fail 'cannot make the memory repo'
  git -C "$dr_memory_dir" init -q || fail 'cannot init the memory repo'
  git -C "$dr_memory_dir" config user.name test || fail 'cannot set the memory user name'
  git -C "$dr_memory_dir" config user.email test@example.invalid || fail 'cannot set the memory user email'
  printf '# Agent memory\n\n- topics/build.md\n' >"$dr_memory_dir/README.md"
  printf '# Build\n- old note\n' >"$dr_memory_dir/topics/build.md"
  printf '%s\n' "$dr_memory_line" >"$dr_memory_dir/inbox.md"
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

dr_hermes_db() {
  dr_hermes_db_file=$dr_home/.hermes/state.db
  mkdir -p "$dr_home/.hermes" || fail 'cannot make the hermes home'
  /usr/bin/sqlite3 "$dr_hermes_db_file" '
    CREATE TABLE sessions (id TEXT PRIMARY KEY, cwd TEXT, parent_session_id TEXT);
    CREATE TABLE messages (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      session_id TEXT,
      timestamp INTEGER,
      role TEXT,
      content TEXT,
      tool_calls TEXT,
      finish_reason TEXT,
      display_kind TEXT,
      active INTEGER,
      _compressed_summary INTEGER,
      tool_name TEXT
    );' || fail 'cannot make the hermes state database'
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
  assert_eq "$want" "$(cat "$dr_calls/opencode.env" 2>/dev/null)" 'agent-dream gives opencode the same agent environment'
}

t_9_2() {
  local holder i
  dream_fixture
  dr_session s1
  dr_summary ok
  mkdir -p "$dr_dreams"
  /usr/bin/lockf -k "$dr_dreams/.lock" /bin/bash -c \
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
  [[ ! -e $dr_calls/opencode ]] || fail 'opencode ran while another dream held the lock'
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
  [[ ! -e $dr_calls/import.json ]] || fail 'the dream made a visible session for an empty window'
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
  assert_contains '[truncated: this session kept 20000 of ' "$digest" 'a session over 20000 characters is cut and says so'
  assert_contains '[truncated: the digest reached its total cap of 3200000 characters inside this session]' "$digest" 'the session that hits the total cap says so'
  assert_contains 'more sessions left out by the total cap of 3200000 characters: ' "$digest" 'sessions past the total cap are listed as left out'
  [[ $digest != *'the whole digest kept'* ]] || fail 'the whole digest cap was hit before the session caps'
  size=$(printf '%s' "$digest" | jq -Rs length)
  ((size < 3520000)) || fail "the digest holds $size characters, over the whole cap"
}

t_9_5() {
  local digest end args body run_dir research report_turn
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
  : >"$dr_calls/opencode"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when opencode fails'
  assert_eq '<none>' "$(dr_state)" 'a failed opencode run leaves no state'
  assert_eq '' "$(dr_reports)" 'a failed opencode run writes no report'
  assert_contains ' failed: opencode exited 1' "$(tail -n 1 <<<"$dr_out")" 'the log ends with the failure'

  printf '1\n' >"$UG_TMPDIR/research.rc"
  dr_answer $'Summary: x\n\nWindow: y\n'
  : >"$dr_calls/opencode"
  run_dream
  printf '0\n' >"$UG_TMPDIR/research.rc"
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the research turn fails'
  assert_eq '<none>' "$(dr_state)" 'a failed research turn leaves the state'
  assert_eq '' "$(dr_reports)" 'a failed research turn writes no report'
  assert_eq 0 "$(grep -c '^run --standalone .*--session' "$dr_calls/opencode" || :)" 'a failed research turn starts no report turn'

  dr_research ''
  : >"$dr_calls/opencode"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the research turn reports no session'
  assert_eq '<none>' "$(dr_state)" 'a research turn without a session leaves the state'
  assert_eq '' "$(dr_reports)" 'a research turn without a session writes no report'
  assert_eq 0 "$(grep -c '^run --standalone .*--session' "$dr_calls/opencode" || :)" 'a research turn without a session starts no report turn'

  dr_research ses_review_stub 'Researching the digest.' tool_use
  : >"$dr_calls/opencode"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the research turn does not stop'
  assert_eq '<none>' "$(dr_state)" 'a research turn that does not stop leaves the state'
  assert_eq '' "$(dr_reports)" 'a research turn that does not stop writes no report'
  assert_eq 0 "$(grep -c '^run --standalone .*--session' "$dr_calls/opencode" || :)" 'a research turn that does not stop starts no report turn'
  assert_contains 'patch /api/session/ses_review_stub --data {"archived":true}' "$(cat "$dr_calls/opencode")" 'a research turn that does not stop archives the review session'
  dr_research

  dr_answer $'# Dream x\n\nno summary here\n'
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream exits 1 when the answer has no Summary line'
  assert_eq '<none>' "$(dr_state)" 'an answer without a Summary line leaves no state'

  dr_answer $'Silent turn reminder: the research pass has finished.\n\nSummary: 0 memories added, 0 inbox entries, 0 proposals.\nWindow: 2026-12-01 to 2026-12-02, 1 sessions by harness: opencode 0\n'
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream rejects a report turn that opens with narration'
  assert_eq '<none>' "$(dr_state)" 'a narrated report turn leaves the state'
  assert_eq '' "$(dr_reports)" 'a narrated report turn writes no report'
  run_dir=$(ls -td "$dr_dreams"/run/*/ | head -n 1)
  run_dir=${run_dir%/}
  assert_contains 'the first line is not a Summary: line' "$(cat "$run_dir/check.failed")" 'the narrated report turn fails the summary check'

  dr_answer $'Summary: 0 memories added, 0 inbox entries, 0 proposals.\nWindow: 2026-12-01 to 2026-12-02, 1 sessions by harness: opencode 0\n'
  printf '%s\n' '{"type": "tool_use", "sessionID": "ses_review_stub", "part": {"type": "tool"}}' >>"$UG_TMPDIR/answer.jsonl"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream rejects a report turn that used a tool'
  assert_eq '<none>' "$(dr_state)" 'a report turn that used a tool leaves the state'
  assert_eq '' "$(dr_reports)" 'a report turn that used a tool writes no report'

  rm -rf "$dr_dreams"/run
  dr_research ses_review_stub $'Silent turn reminder: the research pass is done; the report follows in this turn.'
  dr_answer $'Summary: 1 memory proposal, 0 invalidations, 1 proposal.\nWindow: 2026-12-01 to 2026-12-02, 1 sessions by harness: opencode 1\n\n## Memory proposals\nNone.\n\n## Proposals\n### 1. Tighten the dream rule\nTarget: AGENTS.md\nEvidence: a pattern, seen in 2 sessions (s1, s2)\nChange:\n```diff\n--- a/AGENTS.md\n+++ b/AGENTS.md\n@@ -1 +1 @@\n-old line\n+new line\n```\nStatus: pending\n\n## Notes\nNone.\n'
  : >"$dr_calls/opencode"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream exits 0 on success ($dr_out)"
  end=$(dr_state)
  [[ $end =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.000Z$ ]] || fail "the state after success is [$end], not an ISO UTC time"
  assert_contains "ok: " "$dr_out" 'the log says the dream succeeded'
  assert_contains 'session ses_dream_stub' "$dr_out" 'the log names the visible session'
  assert_eq 1 "$(dr_reports | wc -l | tr -d ' ')" 'only the successful run wrote a report'
  report=${dr_out##*ok: }
  report=${report%, session*}
  assert_eq "$(cat "$UG_TMPDIR/answer.md")" "$(cat "$report")" 'the report is the report turn answer'
  [[ $(cat "$report") != *'Silent turn reminder'* ]] || fail 'the research narration reached the report'

  research=$(grep '^run --standalone' "$dr_calls/opencode" | grep -v -- '--session')
  report_turn=$(grep '^run --standalone' "$dr_calls/opencode" | grep -- '--session')
  assert_eq 2 "$(grep -c '^run --standalone' "$dr_calls/opencode" || :)" 'the review runs two turns'
  assert_contains 'run --standalone --archived --agent dream --format json' "$research" 'the research turn runs the dream agent headless and archived'
  assert_contains '--model claude-agent/opus#medium' "$research" 'the research turn uses the configured dream model'
  assert_contains 'You are the dreaming pass for this agent' "$research" 'the research turn carries the original dream prompt'
  assert_contains 'Research only' "$(cat "$dr_calls/opencode")" 'the research turn carries research guidance'
  assert_contains 'run --standalone --session ses_review_stub --agent dream-report --format json' "$report_turn" 'the report turn resumes the research session with the report agent'
  assert_contains '--model claude-agent/opus#medium' "$report_turn" 'the report turn uses the configured dream model'
  assert_contains '--title Dream review' "$research" 'the review session is titled'
  assert_contains 'patch /api/session/ses_review_stub --data {"archived":true}' "$(cat "$dr_calls/opencode")" 'the review session is archived by id'
  run_dir=$(dirname "$(find "$dr_dreams/run" -name opencode.jsonc | head -n 1)")
  assert_eq "$run_dir" "$(cat "$dr_calls/opencode.cwd")" 'the opencode turns run in the agent run dir'
  [[ -f $run_dir/digest.md && -d $run_dir/inputs && -f $run_dir/opencode.jsonc ]] || fail 'the agent dir lacks digest, inputs or opencode.jsonc'
  assert_eq $'config.yml\ndigest.md\ninputs\nopencode.jsonc' "$(ls -A "$run_dir")" 'the agent dir holds only the staged inputs'
  assert_contains "old line" "$(cat "$run_dir/inputs/config/.agents/AGENTS.md")" 'the agent dir stages the placed agent config'
  assert_contains 'inputs/memory' "$(cat "$dr_calls/opencode")" 'the prompt points at the staged memory copies'
  assert_contains "- Digest: $dr_dreams/run/" "$(cat "$dr_calls/opencode")" 'the prompt names the digest path'
  dream_cfg=$(find "$dr_dreams/run" -name opencode.jsonc | head -n 1)
  assert_contains '"effect": "deny"' "$(cat "$dream_cfg")" 'the dream agent denies every tool first'
  assert_contains '"action": "read"' "$(cat "$dream_cfg")" 'the dream agent may read'
  assert_contains '"action": "grep"' "$(cat "$dream_cfg")" 'the dream agent may grep'
  assert_contains '"action": "glob"' "$(cat "$dream_cfg")" 'the dream agent may glob'
  [[ $(jq -r '[.agents.dream.permissions[] | select(.effect == "allow") | .action] | unique | sort | join(",")' "$dream_cfg") == 'glob,grep,read' ]] ||
    fail 'the dream agent allows a tool other than read, grep and glob'
  [[ $(jq -r '[.agents.dream.permissions[] | select(.action == "external_directory")] | length' "$dream_cfg") == 0 ]] ||
    fail 'the dream agent may read outside the run dir'
  assert_eq primary "$(jq -r '.agents["dream-report"].mode' "$dream_cfg")" 'the report agent is a primary'
  assert_eq '[{"action":"*","resource":"*","effect":"deny"}]' "$(jq -c '.agents["dream-report"].permissions' "$dream_cfg")" 'the report agent denies every tool'

  body=$(cat "$dr_calls/import.json")
  assert_eq "Dream $(date +%F)" "$(jq -r '.info.title' <<<"$body")" 'the visible session is titled with the dream date'
  assert_eq main "$(jq -r '.info.agent' <<<"$body")" 'the visible session runs the owner default agent'
  assert_eq user "$(jq -r '.messages[0].type' <<<"$body")" 'the visible session starts with a user prompt'
  assert_eq assistant "$(jq -r '.messages[1].type' <<<"$body")" 'the visible session carries the report as an assistant message'
  assert_contains 'Nightly dream report for '"$(date +%F)"'.' "$(jq -r '.messages[0].text' <<<"$body")" 'the user prompt stays short'
  assert_eq main "$(jq -r '.messages[1].agent' <<<"$body")" 'the report message names the session agent'
  assert_eq "claude-agent" "$(jq -r '.messages[1].model.providerID' <<<"$body")" 'the report message names the dream model'
  assert_eq "opus" "$(jq -r '.messages[1].model.id' <<<"$body")" 'the report message names the dream model id'
  [[ $(jq -r '.messages[1].time.completed' <<<"$body") != null ]] || fail 'the report message carries no completion time'
  assert_eq "$(basename "$report" .md)" "$(jq -r '.info.metadata.underground.report' <<<"$body")" 'the visible session records its report name'
  assert_contains 'Summary: 1 memory proposal' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session shows the summary'
  assert_contains 'Durable report: ' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session links the durable report'
  assert_contains '## Apply proposals' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session shows apply blocks'
  assert_contains "cd '$(sed -n 's/^agent_config=//p' "$UG_REPO_ROOT/host/facts")'" \
    "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the apply block targets the agent-config repo'
  assert_contains 'git apply --check' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the apply block applies the diff'
  assert_contains 'git --no-pager diff --stat' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the apply block uses git --no-pager'
  assert_contains "sudo -u ugagent cat '$dr_home/.omp/agent/dreams/$(date +%F)/proposal-1.patch' | git apply --check" "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the apply block reads the real patch path as ugagent'
  [[ $(jq -r '.messages[1].content[0].text' <<<"$body") != *'p='* ]] || fail 'the apply block still binds a p variable'
  [[ $(jq -r '.messages[1].content[0].text' <<<"$body") != *'base64'* ]] || fail 'the apply block still embeds the patch as base64'
  [[ -f $dr_home/.omp/agent/dreams/$(date +%F)/proposal-1.patch ]] || fail 'the proposal patch file is missing'
  assert_contains 'git push' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the apply block pushes'
  [[ $(jq -r '.messages[1].content[0].text' <<<"$body") != *'ug-sync'* ]] || fail 'the session still claims ug-sync delivers the proposal'
  assert_contains '## Host health' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session shows host health'
  session_file=$(find "$dr_dreams/run" -name session-id | head -n 1)
  [[ $session_file == "$dr_dreams"/run/*/session-id ]] || fail "the run dir does not record the session id: [$session_file]"
  assert_eq ses_dream_stub "$(cat "$session_file")" 'the visible session id is recorded'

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
  local hint=' read the report or open the dated OpenCode dream session.'
  dream_fixture
  run_start
  assert_eq '' "$dr_notices" 'no dream report means no notice'

  dr_report 2026-01-01.md 172800 $'# Dream\n\nSummary: 1 added.\n\n## Proposals\nNone.\n'
  run_start
  assert_eq '' "$dr_notices" 'a report older than a day with no pending proposal gives no notice'

  dr_report 2026-01-02.md 3600 $'# Dream\n\nSummary: 2 added.\n\n## Proposals\nNone.\n'
  run_start
  assert_eq "dream: 2 added.$hint" "$dr_notices" 'a report younger than a day gives its summary'

  dr_report 2026-01-02.md 172800 $'# Dream\n\nSummary: 1 pending.\n\n## Proposals\n### 1. x\nStatus: pending\n'
  dr_report 2026-01-03.md 100000 $'# Dream\n\nSummary: 3 added.\n\n## Proposals\n### 1. x\nStatus: rejected\n'
  run_start
  assert_eq '' "$dr_notices" 'only the newest report counts, and its proposal is not pending'

  dr_report 2026-01-04.md 90000 $'# Dream\n\nSummary: 1 pending.\n\n## Proposals\n### 1. x\nStatus: pending\n'
  run_start
  assert_eq "dream: 1 pending.$hint" "$dr_notices" 'an old report with a pending proposal gives its summary'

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
    assert_eq '/Library/Underground/code/agent-dream /Library/Underground/code/agent-env /Library/Underground/code/dream-prompt.md' \
      "$(ug_service_expand "$watch")" 'a change to the dream code reloads the job'
    for name in agent-env agent-dream agent-start; do
      out=$(ug_render "$UG_TMPDIR/$name" "$UG_REPO_ROOT/host/agent/$name" "host/agent/$name") || fail "$out"
    done
  ) || exit $?
}

dr_agy_session() {
  local id=$1 dir=$dr_home/.gemini/antigravity-cli/brain/$1/.system_generated/logs at
  at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  mkdir -p "$dir" || fail "cannot make agy session dir $id"
  jq -nc --arg id "$id" --arg at "$at" '
    {type: "USER_INPUT", source: "USER_EXPLICIT", created_at: $at, status: "DONE", content: "<USER_REQUEST>\nfix build in \($id)\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nlocal time\n</ADDITIONAL_METADATA>"},
    {type: "PLANNER_RESPONSE", source: "MODEL", created_at: $at, status: "DONE", content: "intermediate note \($id)", tool_calls: [{name: "run_command"}]},
    {type: "GENERIC", source: "MODEL", created_at: $at, status: "ERROR", content: "permission error in \($id)"},
    {type: "GENERIC", source: "MODEL", created_at: $at, status: "DONE", content: "Command exited with code 2.\nfailed cmd in \($id)"},
    {type: "PLANNER_RESPONSE", source: "MODEL", created_at: $at, status: "DONE", content: "agy final answer \($id)"}
  ' >"$dir/transcript.jsonl" || fail "cannot write agy transcript $id"
}

t_9_10() {
  local digest at at_iso
  dream_fixture
  dr_session omp1
  dr_agy_session agy-conv-1
  dr_hermes_db
  at=$(date +%s)
  at_iso=$(date -u -r "$at" +%Y-%m-%dT%H:%M:%SZ)
  /usr/bin/sqlite3 "$dr_hermes_db_file" <<SQL
    INSERT INTO sessions (id, cwd, parent_session_id) VALUES
      ('hermes-1', '/work/hermes', ''),
      ('hermes-child', '/work/hermes', 'hermes-1');
    INSERT INTO messages (session_id, timestamp, role, content, tool_calls, finish_reason, display_kind, active, _compressed_summary, tool_name) VALUES
      ('hermes-1', $at, 'user', 'hermes prompt hermes-1', NULL, '', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes intermediate hermes-1', '["terminal"]', 'tool_calls', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes failed turn hermes-1', NULL, 'error', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes agent error hermes-1', NULL, 'agent_error', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes filtered error hermes-1', NULL, 'content_filter', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'This turn did not complete. Some actions may already have run; verify their effects before resending it.  ', NULL, 'stop', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'This turn did not complete. Some actions may already have run; verify their effects before resending.  ', NULL, 'stop', '', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes hidden hermes-1', NULL, 'stop', 'hidden', 1, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes inactive hermes-1', NULL, 'stop', '', 0, 0, ''),
      ('hermes-1', $at, 'assistant', 'hermes compressed hermes-1', NULL, 'stop', '', 1, 1, ''),
      ('hermes-1', $at, 'tool', 'error: hermes tool broke hermes-1', NULL, '', '', 1, 0, 'terminal'),
      ('hermes-1', $at, 'tool', 'hermes tool ok hermes-1', NULL, '', '', 1, 0, 'terminal'),
      ('hermes-1', $at, 'assistant', 'hermes final answer hermes-1', NULL, 'stop', '', 1, 0, ''),
      ('hermes-1', 1, 'user', 'hermes stale prompt hermes-1', NULL, '', '', 1, 0, ''),
      ('hermes-child', $at, 'user', 'hermes prompt hermes-child', NULL, '', '', 1, 0, ''),
      ('hermes-child', $at, 'assistant', 'hermes final answer hermes-child', NULL, 'stop', '', 1, 0, '');
SQL
  dr_summary '1 memory proposal, 0 invalidations, 0 proposals.'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream with mixed omp, agy and hermes sessions exits 0 ($dr_out)"
  digest=$(dr_digest)
  assert_contains 'harness: omp' "$digest" 'the digest tags omp sessions'
  assert_contains 'harness: agy' "$digest" 'the digest tags agy sessions'
  assert_contains '## Session agy-conv-1' "$digest" 'the digest names the agy conversation id'
  assert_contains 'fix build in agy-conv-1' "$digest" 'the digest keeps the agy user prompt'
  [[ $digest != *'<USER_REQUEST>'* && $digest != *'<ADDITIONAL_METADATA>'* ]] || fail 'the digest must strip agy request wrapper tags'
  [[ $digest != *'intermediate note agy-conv-1'* ]] || fail 'the digest must skip intermediate tool-call planner responses'
  assert_contains 'permission error in agy-conv-1' "$digest" 'the digest keeps agy ERROR steps'
  assert_contains 'failed cmd in agy-conv-1' "$digest" 'the digest keeps agy non-zero command failures'
  assert_contains 'agy final answer agy-conv-1' "$digest" 'the digest keeps agy final assistant answers'
  assert_contains 'hermes-0.db' "$(cat "$dr_calls/sqlite3")" 'the dream snapshots the hermes database'
  assert_contains 'harness: hermes' "$digest" 'the digest tags hermes sessions'
  assert_contains '## Session hermes-1' "$digest" 'the digest names the hermes session'
  assert_contains 'cwd: /work/hermes' "$digest" 'the digest records the hermes session cwd'
  assert_contains 'hermes prompt hermes-1' "$digest" 'the digest keeps the hermes user prompt'
  assert_contains 'hermes final answer hermes-1' "$digest" 'the digest keeps the hermes final answer'
  assert_contains 'hermes failed turn hermes-1' "$digest" 'the digest keeps a failed hermes turn'
  for error in 'hermes agent error hermes-1' 'hermes filtered error hermes-1' 'This turn did not complete. Some actions may already have run; verify their effects before resending it.' 'This turn did not complete. Some actions may already have run; verify their effects before resending.'; do
    assert_contains "### assistant error $at_iso"$'\n'"$error" "$digest" "the digest classifies the hermes error: $error"
  done
  assert_contains 'hermes tool broke hermes-1' "$digest" 'the digest keeps hermes tool errors'
  [[ $digest != *'hermes intermediate hermes-1'* ]] || fail 'the digest holds a hermes tool-call assistant message'
  [[ $digest != *'hermes hidden hermes-1'* ]] || fail 'the digest holds a hidden hermes message'
  [[ $digest != *'hermes inactive hermes-1'* ]] || fail 'the digest holds an inactive hermes message'
  [[ $digest != *'hermes compressed hermes-1'* ]] || fail 'the digest holds a compressed hermes summary'
  [[ $digest != *'hermes tool ok hermes-1'* ]] || fail 'the digest holds a successful hermes tool result'
  [[ $digest != *'hermes stale prompt hermes-1'* ]] || fail 'the digest holds a hermes message before the window'
  assert_contains '## Session hermes-child' "$digest" 'the digest keeps a hermes child session'
  assert_contains 'parent: hermes-1' "$digest" 'the digest attributes a hermes child to its parent'
  assert_contains 'hermes prompt hermes-child' "$digest" 'the digest keeps the hermes child prompt'
  assert_contains 'hermes final answer hermes-child' "$digest" 'the digest keeps the hermes child final answer'
  [[ -z $(find "$dr_dreams/run" \( -name 'hermes-*.db' -o -name 'hermes-*.db-wal' -o -name 'hermes-*.db-shm' -o -name 'hermes-*.db-journal' -o -name 'hermes-*.sessions.json' \) -print -quit) ]] ||
    fail 'the hermes run leaves temporary snapshot files in the run dir'
}

t_9_11() {
  local digest
  dream_fixture
  mkdir -p "$dr_home/.pi/agent"
  printf '# pi rules\n' >"$dr_home/.pi/agent/AGENTS.md"
  dr_session s-omp 1 20 "$dr_sessions"
  dr_session s-pi 1 20 "$dr_pi_sessions"
  dr_summary 'both harnesses'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream reads omp and pi sessions ($dr_out)"
  digest=$(dr_digest)
  assert_contains '## Session s-omp' "$digest" 'the digest names the omp session'
  assert_contains 'harness: omp' "$digest" 'the digest tags an omp session'
  assert_contains '## Session s-pi' "$digest" 'the digest names the pi session'
  assert_contains 'harness: pi' "$digest" 'the digest tags a pi session'
  assert_contains 'prompt s-omp' "$digest" 'the omp session body is present'
  assert_contains 'prompt s-pi' "$digest" 'the pi session body is present'
  assert_contains 'inputs/config' "$(cat "$dr_calls/opencode")" 'the dream prompt names the staged config copies'
  assert_contains '# pi rules' "$(cat "$dr_dreams"/run/*/agent/inputs/config/.pi/agent/AGENTS.md)" 'the run dir stages the pi config'
}

dr_claude_session() {
  local id=$1 at
  at=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
  jq -nc --arg id "$id" --arg at "$at" '
    {type: "user", isSidechain: false, timestamp: $at, cwd: "/work/acme", sessionId: $id,
     message: {role: "user", content: "claude prompt \($id)"}},
    {type: "assistant", isSidechain: false, timestamp: $at, cwd: "/work/acme",
     message: {role: "assistant", stop_reason: "tool_use", content: [{type: "text", text: "claude intermediate \($id)"}]}},
    {type: "user", isSidechain: false, timestamp: $at, cwd: "/work/acme",
     message: {role: "user", content: [{type: "tool_result", is_error: false, tool_use_id: "t1", content: "fine"}]}},
    {type: "user", isSidechain: false, timestamp: $at, cwd: "/work/acme",
     message: {role: "user", content: [{type: "tool_result", is_error: true, tool_use_id: "t2", content: "claude tool broke \($id)"}]}},
    {type: "user", isSidechain: true, timestamp: $at, cwd: "/work/acme",
     message: {role: "user", content: "claude sidechain noise \($id)"}},
    {type: "assistant", isSidechain: false, isMeta: true, timestamp: $at, cwd: "/work/acme",
     message: {role: "assistant", stop_reason: "end_turn", content: [{type: "text", text: "claude meta noise \($id)"}]}},
    {type: "assistant", isSidechain: false, timestamp: $at, cwd: "/work/acme",
     message: {role: "assistant", stop_reason: "end_turn", content: [{type: "text", text: "claude final answer \($id)"}]}}
  ' >"$dr_claude_sessions/$id.jsonl" || fail "cannot write the claude session $id"
  jq -nc --arg id "$id-stale" --arg at "$(date -u +%Y-%m-%dT%H:%M:%S.000Z)" '
    {type: "user", isSidechain: false, timestamp: $at, cwd: "/work/acme", sessionId: $id,
     message: {role: "user", content: "claude stale prompt \($id)"}},
    {type: "assistant", isSidechain: false, timestamp: "2020-01-01T00:00:00.000Z", cwd: "/work/acme",
     message: {role: "assistant", stop_reason: "end_turn", content: [{type: "text", text: "claude stale final \($id)"}]}}
  ' >"$dr_claude_sessions/$id-stale.jsonl" || fail "cannot write the stale claude session $id"
}

dr_opencode_session() {
  local id=$1 parent=${2:-} title=${3:-Session $1} agent=${4:-build} archived=${5:-} dreammeta=${6:-} ms
  ms=$(($(date +%s) * 1000))
  jq -nc --arg id "$id" --arg parent "$parent" --arg title "$title" --arg agent "$agent" \
    --arg archived "$archived" --arg dreammeta "$dreammeta" --argjson ms "$ms" '
    {id: $id, agent: $agent, title: $title,
     time: ({created: $ms, updated: $ms} + (if $archived == "" then {} else {archived: $ms} end)),
     location: {directory: "/work/acme"}}
    + (if $parent == "" then {} else {parentID: $parent} end)
    + (if $dreammeta == "1" then {metadata: {underground: {dream: true}}} else {} end)
  ' >"$UG_TMPDIR/oc-meta.json" || fail "cannot write the opencode meta $id"
  jq --slurpfile meta "$UG_TMPDIR/oc-meta.json" '.data += $meta' "$UG_TMPDIR/oc-list.json" >"$UG_TMPDIR/oc-list.new" ||
    fail "cannot add the opencode session $id"
  mv "$UG_TMPDIR/oc-list.new" "$UG_TMPDIR/oc-list.json"
  jq -n --arg id "$id" --arg parent "$parent" --arg title "$title" --argjson ms "$ms" '
    {data: {info: ({id: $id, title: $title, time: {created: $ms, updated: $ms}, location: {directory: "/work/acme"}}
                   + (if $parent == "" then {} else {parentID: $parent} end)),
            messages: [
              {id: ("msg_u_" + $id), type: "user", time: {created: $ms}, text: "opencode prompt \($id)"},
              {id: ("msg_m_" + $id), type: "assistant", time: {created: ($ms + 1)},
               content: [{type: "text", text: "opencode intermediate \($id)"}]},
              {id: ("msg_a_" + $id), type: "assistant", time: {created: ($ms + 2)},
               content: [
                 {type: "reasoning", text: "opencode thinking \($id)"},
                 {type: "tool", name: "bash", state: {status: "error", error: {message: "opencode tool broke \($id)"}}},
                 {type: "text", text: "opencode final answer \($id)"}
               ]}
            ]}}
  ' >"$UG_TMPDIR/oc/$id.json" || fail "cannot write the opencode export $id"
}

t_9_12() {
  local digest
  dream_fixture
  dr_claude_session c-claude-1
  dr_summary 'claude sessions'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream reads claude sessions ($dr_out)"
  digest=$(dr_digest)
  assert_contains 'harness: claude' "$digest" 'the digest tags claude sessions'
  assert_contains '## Session c-claude-1' "$digest" 'the digest names the claude session'
  assert_contains 'claude prompt c-claude-1' "$digest" 'the digest keeps the claude user prompt'
  assert_contains 'claude final answer c-claude-1' "$digest" 'the digest keeps the claude final answer'
  assert_contains 'claude tool broke c-claude-1' "$digest" 'the digest keeps claude tool errors'
  assert_contains 'claude stale prompt c-claude-1' "$digest" 'the digest keeps a stale session user prompt'
  [[ $digest != *'claude stale final c-claude-1'* ]] || fail 'the digest keeps a final answer before the window start'
  [[ $digest != *'claude intermediate c-claude-1'* ]] || fail 'the digest holds a tool-use assistant message'
  [[ $digest != *'claude sidechain noise'* ]] || fail 'the digest holds a sidechain message'
  [[ $digest != *'claude meta noise'* ]] || fail 'the digest holds a meta message'
}

t_9_13() {
  local digest
  dream_fixture
  dr_opencode_session ses_oc1 '' 'Fix the widget' build
  dr_opencode_session ses_oc2 ses_oc1 'Widget worker' worker
  dr_opencode_session ses_oc3 '' 'Dream review 2026-12-06' dream
  dr_opencode_session ses_oc4 '' 'Dream 2026-12-06' main
  dr_opencode_session ses_oc6 '' 'Innocent title' build '' 1
  dr_summary 'opencode sessions'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream reads opencode sessions ($dr_out)"
  digest=$(dr_digest)
  assert_contains 'harness: opencode' "$digest" 'the digest tags opencode sessions'
  assert_contains '## Session ses_oc1' "$digest" 'the digest names the opencode session'
  assert_contains 'opencode prompt ses_oc1' "$digest" 'the digest keeps the opencode user prompt'
  assert_contains 'opencode final answer ses_oc1' "$digest" 'the digest keeps the opencode final answer'
  assert_contains 'opencode tool broke ses_oc1' "$digest" 'the digest keeps opencode tool errors'
  assert_contains '## Session ses_oc2' "$digest" 'the digest keeps opencode child sessions'
  assert_contains 'parent: ses_oc1' "$digest" 'the digest attributes a child to its parent'
  [[ $digest != *'opencode intermediate'* ]] || fail 'the digest holds a non-final assistant message'
  [[ $digest != *'ses_oc3' && $digest != *'ses_oc4' ]] || fail 'the digest holds a dream session'
  [[ $digest != *'ses_oc6' ]] || fail 'the digest holds a session marked as a dream by metadata'
}

t_9_14() {
  local digest
  dream_fixture
  touch "$UG_TMPDIR/oc-service-down"
  dr_opencode_session ses_oc5 '' 'Service down' build
  dr_summary 'opencode fallback'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream falls back to a private opencode server ($dr_out)"
  digest=$(dr_digest)
  assert_contains '## Session ses_oc5' "$digest" 'the digest holds the session read through the fallback'
  assert_contains 'serve --port 0 --hostname 127.0.0.1' "$(cat "$dr_calls/opencode")" 'the source starts one private server'
  assert_contains '--server http://127.0.0.1:1 api get /api/session?limit=100' "$(cat "$dr_calls/opencode")" 'the source lists sessions through the private server'
}

t_9_15() {
  local args
  dream_fixture
  dr_session s1
  rm -f "$dr_root/code/bin/opencode"
  dr_summary 'omp fallback'
  run_dream
  assert_eq 1 "$dr_rc" "agent-dream fails without opencode so the window stays ($dr_out)"
  assert_contains 'opencode is missing, so no visible session exists' "$dr_out" 'the log says why the window stays'
  assert_eq '<none>' "$(dr_state)" 'the fallback leaves the state'
  args=$(sed -n 1,4p "$dr_calls/omp.args")
  assert_eq $'-p\n--no-session\n--model\nclaude-agent/opus#medium' "$args" 'the fallback runs omp with the dream role model'
  assert_contains 'read,grep,glob' "$(cat "$dr_calls/omp.args")" 'the fallback gives omp only the read tools'
  grep -qx 'read,grep,glob' "$dr_calls/omp.args" || fail 'the fallback tool list is not exactly read,grep,glob'
  assert_contains '30m' "$(cat "$dr_calls/omp.args")" 'the fallback gives omp the dream time limit'

  printf 'modelRoles:\n  slow: opencode-go/deepseek-v4.1-flash:max\n' >"$dr_home/.omp/agent/config.yml"
  run_dream
  assert_eq 1 "$dr_rc" 'agent-dream fails without a dream model role'
  assert_contains 'no dream model role' "$dr_out" 'the log says the dream model role is missing'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
  body=$(cat "$dr_calls/import.json")
  assert_contains '## Memory' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session shows memory changes'
  assert_contains 'Commit: `' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session names the memory commit'
  assert_contains 'Inbox:' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session shows inbox outcomes'
  assert_contains 'Revert: `git -C' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session gives the revert command'
  assert_contains 'revert ' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the revert command names the commit'
  assert_contains 'diff --git' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session caps a diff of the memory change'
  assert_contains 'README.md index was regenerated' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session flags the README change'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- PASSWORD=supersecret\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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

t_9_19() {
  local pending report
  dream_fixture
  pending=$dr_dreams/.pending-session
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  printf '1\n' >"$UG_TMPDIR/import.rc"
  run_dream
  assert_eq 1 "$dr_rc" 'a failed session import fails the run'
  assert_eq '<none>' "$(dr_state)" 'a failed session import leaves the state'
  [[ -f $pending/meta.json ]] || fail 'the failed session import left no pending marker'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'the failed import leaves the inbox'
  assert_contains 'commit' "$(cat "$pending/meta.json")" 'the pending marker records the memory commit'
  assert_eq "dream: $(date +%F) memory pass" "$(git -C "$dr_home/agent-memory" log -1 --format=%s)" 'the memory commit survives the session failure'
  local meta_before reports_before
  meta_before=$(jq -r '[.date, .end, .imported, .report] | join("|")' "$pending/meta.json")
  reports_before=$(dr_reports | wc -l | tr -d ' ')
  dr_session s2
  run_dream
  assert_eq 1 "$dr_rc" 'a failed retry stops the new dream'
  assert_eq "$meta_before" "$(jq -r '[.date, .end, .imported, .report] | join("|")' "$pending/meta.json")" 'a failed retry keeps the pending data'
  assert_eq 1 "$(jq -r '.attempts' "$pending/meta.json")" 'a failed retry counts the attempt'
  assert_eq "$reports_before" "$(dr_reports | wc -l | tr -d ' ')" 'a failed retry writes no new report'
  assert_eq "$dr_memory_line" "$(cat "$dr_home/agent-memory/inbox.md")" 'a failed retry keeps the inbox'

  local pending_end imports_after
  pending_end=$(jq -r '.end' "$pending/meta.json")
  rm -f "$UG_TMPDIR/import.rc"
  run_dream
  assert_eq 0 "$dr_rc" "the next run retries the pending session ($dr_out)"
  [[ ! -e $pending ]] || fail 'the pending marker was not removed after the retry'
  assert_eq '' "$(cat "$dr_home/agent-memory/inbox.md")" 'the retried session clears the inbox lines'
  assert_contains 'retried the pending visible session' "$dr_out" 'the log says the pending session was retried'
  assert_eq "$pending_end" "$(dr_state)" 'the retry advances the state to the failed window end'
  assert_eq "$reports_before" "$(dr_reports | wc -l | tr -d ' ')" 'the retry writes no second report'
  imports_after=$(grep -c 'session/import' "$dr_calls/opencode")
  assert_eq 3 "$imports_after" 'the retry imports once and starts no second dream'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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


t_9_21() {
  local digest report
  dream_fixture
  touch "$UG_TMPDIR/oc-service-down" "$UG_TMPDIR/oc-serve-fail"
  dr_summary 'source failure'
  run_dream
  assert_eq 1 "$dr_rc" "agent-dream fails without a visible session after the opencode source failed ($dr_out)"
  assert_eq '<none>' "$(dr_state)" 'a source failure leaves the state'
  digest=$(dr_digest)
  assert_contains '# Source failures' "$digest" 'the digest records the source failure'
  assert_contains 'private server did not start' "$digest" 'the digest says the private server did not start'
  report=$(dr_reports | head -n 1)
  assert_contains 'Source failures:' "$(cat "$report")" 'the report records the source failure'
  assert_contains 'Window: not advanced; the opencode source failed' "$(cat "$report")" 'the report says the window was held'
}

t_9_22() {
  local body text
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
### 3. Bad hunk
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

## Notes
None.
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream handles a mixed proposal set ($dr_out)"
  body=$(jq -r '.messages[1].content[0].text' "$dr_calls/import.json")
  assert_contains 'The proposal for `AGENTS.md` is malformed' "$body" 'a multi-file diff is refused'
  assert_contains "sudo -u ugagent cat '$dr_home/.omp/agent/dreams/$(date +%F)/proposal-2.patch' | git apply --check" "$body" 'the valid new-file proposal names its patch file'
  [[ $body != *'proposal-1.patch'* ]] || fail 'the malformed proposal got an apply block'
  [[ -f $dr_home/.omp/agent/dreams/$(date +%F)/proposal-2.patch ]] || fail 'the valid proposal patch file is missing'
  assert_contains 'The proposal for `RULES.md` is malformed or does not apply' "$body" 'a bad hunk is refused'
  [[ ! -f $dr_home/.omp/agent/dreams/$(date +%F)/proposal-3.patch ]] || fail 'a bad hunk got a patch file'
  text=$(printf '%s' "$body" | grep -c 'git apply --check')
  assert_eq 1 "$text" 'only the valid proposal gets an apply block'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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

t_9_24() {
  local pending report
  dream_fixture
  pending=$dr_dreams/.pending-session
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  printf '1\n' >"$UG_TMPDIR/import.rc"
  run_dream
  rm -f "$UG_TMPDIR/import.rc"
  /usr/bin/sed -i '' '1s/$/ changed/' "$dr_home/agent-memory/inbox.md"
  run_dream
  assert_eq 1 "$dr_rc" 'a pending import whose inbox changed keeps the pending marker'
  [[ -f $pending/meta.json ]] || fail 'the pending marker was removed after a failed inbox clear'
  assert_contains '"imported"' "$(cat "$pending/meta.json")" 'the pending marker records the imported session'
  assert_contains 'changed' "$(cat "$dr_home/agent-memory/inbox.md")" 'the changed inbox is kept'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream clears only the lines it processed ($dr_out)"
  assert_eq "$second" "$(cat "$dr_home/agent-memory/inbox.md")" 'a line without an outcome is kept'
}

t_9_26() {
  local repo bare text block n=0 short
  dream_fixture
  short=$(mktemp -d /tmp/ug-dream.XXXXXX) || fail 'cannot make the short home'
  rmdir "$short" || fail 'cannot clear the short home'
  ln -s "$dr_home" "$short" || fail 'cannot link the short home'
  UG_TMPDIRS+=("$short")
  render "$UG_REPO_ROOT/host/agent/agent-env" "$dr_root/code/agent-env" AGENT_HOME="$short" ROOT="$dr_root"
  repo=$UG_TMPDIR/agent-config
  bare=$UG_TMPDIR/agent-config.git
  mkdir -p "$dr_home/.agents"
  printf 'old\n' >"$dr_home/.agents/AGENTS.md"
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 2 proposals.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory proposals
None.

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
### 2. Add a skill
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
### 3. Bad hunk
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

## Notes
None.
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream writes the apply blocks ($dr_out)"
  mkdir -p "$repo" "$UG_TMPDIR/blocks"
  git -C "$repo" init -q
  git -C "$repo" config user.name test
  git -C "$repo" config user.email test@example.invalid
  printf 'old\n' >"$repo/AGENTS.md"
  git -C "$repo" add AGENTS.md
  git -C "$repo" commit -qm init
  git -C "$repo" branch -M main
  git init -q --bare "$bare"
  git -C "$repo" remote add origin "$bare"
  git -C "$repo" push -qu origin main
  text=$(jq -r '.messages[1].content[0].text' "$dr_calls/import.json")
  awk -v out="$UG_TMPDIR/blocks" '
    /^```sh$/ { n++; f = out "/block" n ".sh"; next }
    /^```$/ { f = "" }
    f != "" { print > f }
  ' <<<"$text"
  mkdir -p "$UG_TMPDIR/bin"
  printf '#!/bin/bash\n[[ ${1:-} == -u ]] && shift 2\nexec "$@"\n' >"$UG_TMPDIR/bin/sudo"
  chmod +x "$UG_TMPDIR/bin/sudo"
  for block in "$UG_TMPDIR"/blocks/*.sh; do
    [[ -f $block ]] || continue
    bn=${block##*/}
    bn=${bn#block}
    bn=${bn%.sh}
    while IFS= read -r line; do
      ((${#line} < 150)) || fail "block $bn has a ${#line}-character line: $line"
      [[ $line != *'<<'* ]] || fail "block $bn holds a heredoc: $line"
      [[ $line != *'set -e'* ]] || fail "block $bn enables set -e: $line"
      [[ $line != *'base64'* ]] || fail "block $bn embeds base64: $line"
      [[ $line != *'exit'* ]] || fail "block $bn can exit the shell: $line"
      [[ $line != p=* ]] || fail "block $bn binds a p variable: $line"
      if grep -Eq '<[^>]+>' <<<"$line"; then fail "block $bn holds a placeholder: $line"; fi
    done <"$block"
    assert_contains 'git --no-pager' "$(cat "$block")" "block $bn uses git --no-pager"
    assert_eq 'git push' "$(tail -n 1 "$block")" "block $bn ends with git push"
    assert_eq "$(($(wc -l <"$block") - 1))" "$(grep -c ' &&$' "$block")" "block $bn chains every command with &&"
    patch_path=$(sed -n "s/^sudo -u ugagent cat '\(.*\)' | git apply --check &&$/\1/p" "$block")
    assert_eq "$short/.omp/agent/dreams/$(date +%F)/proposal-$bn.patch" "$patch_path" "block $bn names its patch file"
    [[ -f $patch_path ]] || fail "block $bn names a missing patch: $patch_path"
    assert_eq 2 "$(grep -Fc "sudo -u ugagent cat '$patch_path' | git" "$block")" "block $bn reads the real patch path twice"
    if [[ $bn == 1 ]]; then
      assert_eq $'--- a/AGENTS.md\n+++ b/AGENTS.md\n@@ -1 +1 @@\n-old\n+new' "$(cat "$patch_path")" 'proposal 1 patch content'
    else
      assert_eq $'--- /dev/null\n+++ b/skills/x/SKILL.md\n@@ -0,0 +1 @@\n+hi' "$(cat "$patch_path")" 'proposal 2 patch content'
    fi
    /usr/bin/sed -i '' "s|cd '$(sed -n 's/^agent_config=//p' "$UG_REPO_ROOT/host/facts")'|cd '$repo'|" "$block"
    PATH="$UG_TMPDIR/bin:$PATH" /bin/bash "$block" || fail "the generated apply block failed: $block"
  done
  assert_eq new "$(cat "$repo/AGENTS.md")" 'the modified proposal was applied'
  assert_eq hi "$(cat "$repo/skills/x/SKILL.md")" 'the new skill was applied'
  assert_eq 3 "$(git -C "$repo" rev-list --count HEAD)" 'each proposal made one commit'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
  body=$(cat "$dr_calls/import.json")
  assert_eq main "$(jq -r '.info.agent' <<<"$body")" 'the imported session runs the main agent'
  assert_eq null "$(jq -r '.messages[0].agent' <<<"$body")" 'the imported message carries no dream agent override'
  assert_contains 'Run these in your ugagent@ shell' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session names the ugagent shell'
  assert_contains "$dr_root/code/agent-dream status $(basename "$report" .md) 1 rejected 2 accepted" "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session shows the status command with the report basename'
  assert_contains 'After the block succeeds, set that proposal to applied with the same status command.' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session tells main to set applied after an apply'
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
  [[ $dr_out != *'opencode.err'* ]] || fail 'the log still points at the empty opencode error file'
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
  assert_eq 600 "$(stat -f %Lp "$file")" 'status keeps the report mode'
  [[ ! -e $dr_dreams/.lock ]] || fail 'status took the dream lock'
  [[ ! -e $dr_dreams/run ]] || fail 'status created a run dir'
  [[ ! -f $dr_calls/opencode ]] || [[ $(cat "$dr_calls/opencode") != *'run --standalone'* ]] || fail 'status ran the review'
  [[ ! -f $dr_calls/opencode ]] || [[ $(cat "$dr_calls/opencode") != *'serve --port'* ]] || fail 'status started a server'
  assert_contains 'no visible session records 2026-12-08' "$dr_status_err" 'status warns when no visible session records the report'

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
  body=$(cat "$dr_calls/import.json")
  assert_contains "$dr_root/code/agent-dream status $name 1 rejected 2 accepted" "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session names the suffixed report'
  [[ -f $dr_dreams/$name/proposal-1.patch ]] || fail 'the suffixed report has no patch dir'
  [[ -f $dr_dreams/$(date +%F)/proposal-1.patch ]] || fail 'the first report lost its patch dir'
  assert_contains "dreams/$name/proposal-1.patch" "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the apply block names the suffixed patch path'

  dr_status "$name" 1 rejected
  assert_eq 0 "$dr_status_rc" "agent-dream status accepts the suffixed report ($dr_status_err)"
  assert_eq 'Status: rejected' "$(sed -n '/^### 1\./,/^### 2\./p' "$second" | grep '^Status:')" 'the suffixed report status changed'
  assert_eq 'Status: pending' "$(sed -n '/^### 1\./,/^### 2\./p' "$first" | grep '^Status:')" 'the dated report status is unchanged'
}

t_9_31() {
  local date
  date=$(date +%F)
  dream_fixture
  dr_session s1
  dr_summary 'archive same title'
  jq -nc --arg d "$date" '{data: [
    {id: "ses_old_dream", title: ("Dream " + $d), metadata: {underground: {dream: true}}},
    {id: "ses_old_review", title: ("Dream review " + $d), metadata: {underground: {dream: true}}},
    {id: "ses_other", title: ("Dream " + $d + " notes")}
  ]}' >"$UG_TMPDIR/oc-search.json"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream archives the earlier dream and review sessions ($dr_out)"
  assert_contains 'patch /api/session/ses_old_dream --data {"archived":true}' "$(cat "$dr_calls/opencode")" 'the earlier dream session is archived'
  assert_contains 'patch /api/session/ses_old_review --data {"archived":true}' "$(cat "$dr_calls/opencode")" 'the earlier review session is archived'
  [[ $(cat "$dr_calls/opencode") != *'patch /api/session/ses_other'* ]] || fail 'a session whose title only starts with the dream title is archived'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- an unrelated note\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
  body=$(cat "$dr_calls/import.json")
  assert_contains 'not found in the topic; kept for the next dream' "$(jq -r '.messages[1].content[0].text' <<<"$body")" 'the visible session flags the unverified promotion'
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

t_9_35() {
  local i pending
  dream_fixture
  pending=$dr_dreams/.pending-session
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  printf '1\n' >"$UG_TMPDIR/import.rc"
  run_dream
  [[ -f $pending/meta.json ]] || fail 'the failed import left no pending marker'
  for i in 1 2 3; do
    run_dream
    assert_eq 1 "$dr_rc" "retry $i still fails while the import fails"
    [[ -f $pending/meta.json ]] || fail "retry $i dropped the pending marker too early"
  done
  rm -f "$UG_TMPDIR/import.rc"
  run_dream
  assert_eq 0 "$dr_rc" "the pending marker is dropped after three failed retries ($dr_out)"
  [[ ! -e $pending ]] || fail 'the pending marker survived the retry cap'
  assert_contains 'dropped the pending visible session after 3 failed retries' "$dr_out" 'the log says the pending marker was dropped'
}

t_9_36() {
  local pending end
  dream_fixture
  pending=$dr_dreams/.pending-session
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
```
EOF
)"
  printf '1\n' >"$UG_TMPDIR/import.rc"
  run_dream
  end=$(jq -r '.end' "$pending/meta.json")
  jq -nc --arg d "$(date +%F)" '{data: [
    {id: "ses_pending_old", title: ("Dream " + $d), metadata: {underground: {dream: true}}}
  ]}' >"$UG_TMPDIR/oc-search.json"
  rm -f "$UG_TMPDIR/import.rc"
  run_dream
  assert_eq 0 "$dr_rc" "the retried pending session imports ($dr_out)"
  assert_contains 'patch /api/session/ses_pending_old --data {"archived":true}' "$(cat "$dr_calls/opencode")" 'the retry archives the earlier same-title session'
  assert_contains 'retried the pending visible session' "$dr_out" 'the log says the pending session was retried'
  assert_eq "$end" "$(dr_state)" 'the retried session advances the state to its window end'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- clean note\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- dashboard at http://100.110.237.15:49375\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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

t_9_39() {
  local file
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
~~~diff
--- a/AGENTS.md
+++ b/AGENTS.md
@@ -1 +1 @@
-a
+b
~~~
Status: pending
### 2. Second
Target: RULES.md
Status: pending

## Notes
None.
EOF
  jq -nc '{data: [
    {id: "ses_visible", title: "Dream 2026-12-08", metadata: {underground: {dream: true, report: "2026-12-08"}}},
    {id: "ses_other", title: "Dream 2026-12-08", metadata: {underground: {dream: true, report: "2026-12-08-0900"}}}
  ]}' >"$UG_TMPDIR/oc-search.json"
  dr_status 2026-12-08 1 rejected 2 accepted
  assert_eq 0 "$dr_status_rc" "agent-dream status posts the new statuses ($dr_status_err)"
  assert_eq '' "$dr_status_err" 'a posted status update logs no warning'
  assert_contains 'get /api/session?search=Dream%202026-12-08' "$(cat "$dr_calls/opencode")" 'status finds the visible session by date'
  assert_contains 'post /api/session/ses_visible/synthetic' "$(cat "$dr_calls/opencode")" 'status posts to the session that records the report'
  assert_contains 'proposal 1 rejected' "$(cat "$dr_calls/opencode")" 'the status message names the first change'
  assert_contains 'proposal 2 accepted' "$(cat "$dr_calls/opencode")" 'the status message names the second change'
  [[ $(cat "$dr_calls/opencode") != *'ses_other/synthetic'* ]] || fail 'status posted to another report session'
  [[ $(cat "$dr_calls/opencode") != *'run --standalone'* ]] || fail 'status ran the review'
}

t_9_40() {
  local pending
  dream_fixture
  pending=$dr_dreams/.pending-session
  dr_session s1
  chmod 000 "$dr_sessions"/*.jsonl
  dr_summary 'unreadable session'
  printf '1\n' >"$UG_TMPDIR/import.rc"
  run_dream
  assert_eq 1 "$dr_rc" 'the unreadable session run with a failed import exits 1'
  [[ -f $pending/meta.json ]] || fail 'the held run left no pending marker'
  assert_eq 'could not read 1 session(s): s1' "$(jq -r '.hold' "$pending/meta.json")" 'the pending marker records the held window'
  rm -f "$UG_TMPDIR/import.rc"
  run_dream
  assert_eq 0 "$dr_rc" "the held pending session retries ($dr_out)"
  assert_contains 'but could not read 1 session(s): s1; the window stays' "$dr_out" 'the retry leaves the window for the held reason'
  assert_eq '<none>' "$(dr_state)" 'the held retry does not advance the state'
  [[ ! -e $pending ]] || fail 'the held retry left the pending marker'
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
{"files": [], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promotd", "where": "topics/build.md"}]}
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- widget builds need make deps first\n- tailnet 100.110.237.15\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
{"files": [{"path": "topics/build.md", "content": "# Build\n- dashboard 192.168.1.2:8080\n"}], "inbox": [{"line": "- 2026-12-06T00:00:00Z [opencode ses_mem] widget builds need make deps first", "outcome": "promoted", "where": "topics/build.md"}]}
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
  local i report body digest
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
  body=$(jq -r '.messages[1].content[0].text' "$dr_calls/import.json")
  assert_contains 'The skipped window is not reviewed' "$body" 'the visible session names the skipped window'
  [[ ! -e $dr_dreams/.state.hold ]] || fail 'an advance resets the hold count'

  dream_fixture
  dr_summary 'hermes source failure'
  mkdir -p "$dr_home/.hermes" || fail 'cannot make the hermes home'
  printf 'not a database\n' >"$dr_home/.hermes/state.db" || fail 'cannot write the bad hermes database'
  run_dream
  assert_eq 0 "$dr_rc" "a failed hermes source still finishes the run ($dr_out)"
  assert_eq '<none>' "$(dr_state)" 'a failed hermes source leaves the state'
  assert_eq 1 "$(cat "$dr_dreams/.state.hold")" 'a failed hermes source writes the hold count'
  assert_contains 'warning: the hermes source failed; the window stays at ' "$dr_out" 'the log says the hermes source failed and the window stays'
  assert_contains 'ok: ' "$dr_out" 'the failed hermes source run still logs ok'
  digest=$(dr_digest)
  assert_contains '# Source failures' "$digest" 'the digest records the hermes source failure'
  assert_contains "hermes: cannot back up $dr_home/.hermes/state.db" "$digest" 'the digest names the failed hermes backup'
  report=$(dr_reports | head -n 1)
  assert_contains 'Source failures:' "$(cat "$report")" 'the report records the hermes source failure'
  assert_contains 'Window: not advanced; the hermes source failed.' "$(cat "$report")" 'the report says the window was held for the hermes source'
  [[ -z $(find "$dr_dreams/run" \( -name 'hermes-*.db' -o -name 'hermes-*.db-wal' -o -name 'hermes-*.db-shm' -o -name 'hermes-*.db-journal' -o -name 'hermes-*.sessions.json' \) -print -quit) ]] ||
    fail 'the failed hermes source run leaves hermes snapshot files'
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

t_9_48() {
  local digest report up
  dream_fixture
  dr_session s1
  up=$(($(date +%s) * 1000))
  jq -nc --argjson up "$up" '{data: [{id: "ses_loop", agent: "build", title: "Loop", time: {created: $up, updated: $up}}], cursor: {next: "same"}}' >"$UG_TMPDIR/oc-list.json"
  dr_summary 'cursor loop'
  run_dream
  assert_eq 0 "$dr_rc" "a repeated cursor still finishes the run ($dr_out)"
  assert_eq '<none>' "$(dr_state)" 'a repeated cursor holds the window'
  digest=$(dr_digest)
  assert_contains 'same cursor twice' "$digest" 'the digest names the repeated cursor'
  report=$(dr_reports | head -n 1)
  assert_contains 'Source failures' "$(cat "$report")" 'the report records the cursor failure'
}

t_9_49() {
  local digest report up
  dream_fixture
  dr_session s1
  up=$(($(date +%s) * 1000))
  jq -nc --argjson up "$up" '{pages: [range(50) as $i | {data: [{id: ("ses_p" + ($i | tostring)), agent: "build", title: ("P" + ($i | tostring)), time: {created: $up, updated: $up}}], cursor: {next: ("p" + ($i | tostring))}}]}' >"$UG_TMPDIR/oc-pages.json"
  dr_summary 'page cap'
  run_dream
  assert_eq 0 "$dr_rc" "the page cap still finishes the run ($dr_out)"
  assert_eq '<none>' "$(dr_state)" 'the page cap holds the window'
  digest=$(dr_digest)
  assert_contains 'page cap of 50' "$digest" 'the digest names the page cap'
  report=$(dr_reports | head -n 1)
  assert_contains 'page cap of 50' "$(cat "$report")" 'the report records the page cap'
}

t_9_50() {
  local list
  dream_fixture
  mkdir -p "$dr_dreams"
  printf 'Summary: x\n\nWindow: 2026-12-07 to 2026-12-08\n\n## Proposals\n### 1. One\nTarget: AGENTS.md\nStatus: pending\n' >"$dr_dreams/2026-12-08.md"
  jq -nc '{data: [{id: "ses_archived", title: "Dream 2026-12-08", time: {created: 1, updated: 2, archived: 3}, metadata: {underground: {report: "2026-12-08"}}}]}' >"$UG_TMPDIR/oc-search.json"
  dr_status 2026-12-08 1 rejected
  assert_eq 0 "$dr_status_rc" "status posts into an archived session ($dr_status_err)"
  assert_eq '' "$dr_status_err" 'the archived post logs no warning'
  list=$(cat "$dr_calls/opencode")
  [[ $list != *'archived=false'* ]] || fail 'status excludes archived sessions'
  assert_contains 'patch /api/session/ses_archived --data {"archived":false}' "$list" 'status unarchives before the post'
  assert_contains 'post /api/session/ses_archived/synthetic' "$list" 'status posts into the archived session'
  assert_contains 'patch /api/session/ses_archived --data {"archived":true}' "$list" 'status archives the session again'
}

t_9_51() {
  local list
  dream_fixture
  mkdir -p "$dr_dreams"
  printf 'Summary: x\n\nWindow: 2026-12-07 to 2026-12-08\n\n## Proposals\n### 1. One\nTarget: AGENTS.md\nStatus: pending\n' >"$dr_dreams/2026-12-08-0900.md"
  jq -nc '{data: [{id: "ses_first", title: "Dream 2026-12-08", time: {created: 1, updated: 1}}, {id: "ses_second", title: "Dream 2026-12-08", time: {created: 2, updated: 2}}]}' >"$UG_TMPDIR/oc-search.json"
  dr_status 2026-12-08-0900 1 rejected
  assert_eq 0 "$dr_status_rc" "status finds a session without metadata by title ($dr_status_err)"
  assert_eq '' "$dr_status_err" 'the title fallback logs no warning'
  list=$(cat "$dr_calls/opencode")
  assert_contains 'post /api/session/ses_second/synthetic' "$list" 'the suffix picks the second session of the day'
  [[ $list != *'post /api/session/ses_first/synthetic'* ]] || fail 'the suffix picked the first session'
}

t_9_52() {
  local body run_dir staged patch
  dream_fixture
  mkdir -p "$dr_home/.hermes" || fail 'cannot make the hermes home'
  printf 'model:\n  default: old-model\n' >"$dr_home/.hermes/config.yaml" || fail 'cannot write the hermes config'
  dr_session s1
  dr_answer "$(cat <<'EOF'
Summary: 1 proposal.
Window: 2026-12-01 to 2026-12-02, 1 sessions by harness: omp 1

## Memory proposals
None.

## Proposals
### 1. Change the hermes model
Target: harnesses/hermes/config.yaml
Evidence: x
Change:
~~~diff
--- a/harnesses/hermes/config.yaml
+++ b/harnesses/hermes/config.yaml
@@ -1,2 +1,2 @@
 model:
-  default: old-model
+  default: new-model
~~~
Status: pending

## Notes
None.
EOF
)"
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream maps a hermes proposal to the staged config ($dr_out)"
  run_dir=$(dirname "$(find "$dr_dreams/run" -name opencode.jsonc | head -n 1)")
  staged=$run_dir/inputs/config/.hermes/config.yaml
  assert_eq $'model:\n  default: old-model' "$(cat "$staged" 2>/dev/null)" \
    'the dream stages ~/.hermes/config.yaml under inputs/config/.hermes'
  assert_contains "$dr_home/.hermes/config.yaml " "$(cat "${run_dir%/agent}/config-before")" \
    'the read-only check hashes ~/.hermes/config.yaml'
  body=$(jq -r '.messages[1].content[0].text' "$dr_calls/import.json")
  assert_contains 'harnesses/hermes/config.yaml' "$body" 'the apply block targets harnesses/hermes/config.yaml'
  [[ $body != *'The proposal for `harnesses/hermes/config.yaml` is malformed'* ]] ||
    fail 'a valid hermes config proposal was refused'
  patch=$dr_dreams/$(date +%F)/proposal-1.patch
  [[ -f $patch ]] || fail "the hermes proposal patch is missing: $patch"
  assert_eq $'--- a/harnesses/hermes/config.yaml\n+++ b/harnesses/hermes/config.yaml\n@@ -1,2 +1,2 @@\n model:\n-  default: old-model\n+  default: new-model' \
    "$(cat "$patch")" 'the hermes proposal patch keeps its target path and diff'
}

t_9_53() {
  local run_dir staged staged_json
  dream_fixture
  mkdir -p "$dr_home/.hermes" || fail 'cannot make the hermes home'
  cat >"$dr_home/.hermes/config.yaml" <<'YAML'
model:
  default: old-model
  provider: custom:strata
  context_length: 999
  api_key: local-model-secret
webapp:
  enabled: true
  port: 9120
  host: 127.0.0.1
hooks_auto_accept: true
dashboard:
  basic_auth:
    username: local-owner
    password_hash: "scrypt:32768:8:1$salt$hash"
    password: ""
    secret: local-secret-value
YAML
  dr_session s1
  dr_summary 'hermes dashboard filtered'
  run_dream
  assert_eq 0 "$dr_rc" "agent-dream stages a hermes config that has a local dashboard sign-in ($dr_out)"
  run_dir=$(dirname "$(find "$dr_dreams/run" -name opencode.jsonc | head -n 1)")
  staged=$run_dir/inputs/config/.hermes/config.yaml
  [[ -f $staged ]] || fail 'the dream did not stage the filtered .hermes/config.yaml'
  staged_json=$(/usr/bin/ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' "$staged") ||
    fail 'the staged hermes config is not valid yaml'
  assert_eq old-model "$(jq -r '.model.default' <<<"$staged_json")" \
    'the staged hermes config keeps model.default'
  assert_eq custom:strata "$(jq -r '.model.provider' <<<"$staged_json")" \
    'the staged hermes config keeps model.provider'
  assert_eq '' "$(jq -r '.model.context_length // empty' <<<"$staged_json")" \
    'the staged hermes config omits model.context_length'
  assert_eq '' "$(jq -r '.dashboard.basic_auth // empty' <<<"$staged_json")" \
    'the staged hermes config omits the local dashboard sign-in'
  [[ $(cat "$staged") != *local-owner* && $(cat "$staged") != *scrypt* && $(cat "$staged") != *local-secret-value* && $(cat "$staged") != *local-model-secret* ]] ||
    fail 'the staged hermes config holds local dashboard sign-in fields'
  assert_contains 'username: local-owner' "$(cat "$dr_home/.hermes/config.yaml")" \
    'dreaming leaves the local hermes dashboard username in place'
  assert_contains 'secret: local-secret-value' "$(cat "$dr_home/.hermes/config.yaml")" \
    'dreaming leaves the local hermes dashboard secret in place'
  assert_contains "$dr_home/.hermes/config.yaml " "$(cat "${run_dir%/agent}/config-before")" \
    'the read-only check hashes the unstaged local hermes config'
}
