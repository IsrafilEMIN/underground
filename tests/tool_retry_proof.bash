# shellcheck shell=bash

trp_check() {
  local second=$1 expected=$2 needle=$3 rc=0 out
  out=$(
    source "$UG_REPO_ROOT/tests/prove-tools" || exit 90
    verify_retry_attempts "$first" "$second" "$revision" 2.103.7 1.0.0 2.0.0 2>&1
  ) || rc=$?
  assert_eq "$expected" "$rc" "retry proof: $needle ($out)"
  assert_contains "$needle" "$out" 'retry proof reports the reason'
}

t_49_30() {
  local revision=0123456789abcdef0123456789abcdef01234567 first second request
  request=$(printf '%064d' 1)
  first='{"format":1,"commit":"'"$revision"'","state":"done","at":"2026-12-29T12:00:00Z","tools":[
    {"name":"omp","version":"1.0.0","exit":0},
    {"name":"gh","version":"2.103.7","exit":69,"active_version":"2.0.0",
     "stage":"download","error":"download-unreachable","retry":"after-300s",
     "failed_at":"2026-12-29T12:00:00Z","requested_at":"2026-12-29T12:00:00Z",
     "request":"'"$request"'","text":"the download failed; the version in use stays"}]}'
  second=${first/12:00:00/12:05:00}
  trp_check "$second" 0 'after 300 seconds'
  trp_check "${second/12:05:00/12:04:59}" 1 'retried before 300 seconds'
  trp_check "${second/12:05:00/12:15:00}" 1 'after the 15 minute alert'
  trp_check "${second/:69/:77}" 1 'exit is not 69'
  trp_check "${second/download/verify}" 1 'stage is not download'
  trp_check "${second/download-unreachable/download-not-found}" 1 'error is not download-unreachable'
  trp_check "${second/after-300s/none}" 1 'retry is not after-300s'
  trp_check "${second/$request/$(printf '%064d' 2)}" 1 'changed request'
  trp_check "${second/12:00:00/12:05:00}" 1 'changed failed_at'
  trp_check "${second/requested_at/other}" 1 'changed requested_at'
  trp_check "${second/2.0.0/3.0.0}" 1 'active_version is not 2.0.0'
  trp_check '{' 1 'attempt 2 is not valid JSON'
}

t_49_45() {
  local old=1111111111111111111111111111111111111111 new=2222222222222222222222222222222222222222 rc=0 out
  ug_mktemp_dir
  mkdir -p "$UG_TMPDIR/root/tools" || fail 'cannot make the tools folder'
  printf '{"state":"done","commit":"%s"}\n' "$old" >"$UG_TMPDIR/old.json"
  printf '{"state":"working","commit":"%s"}\n' "$new" >"$UG_TMPDIR/new.json"
  : >"$UG_TMPDIR/reads"
  out=$(
    source "$UG_REPO_ROOT/tests/prove-tools" || exit 90
    folder=$UG_TMPDIR/root
    published=$UG_TMPDIR/none.json
    TOOLS_WAIT=2
    : >"$folder/tools/result.json"
    # Each read sees the next publication: the old done result, then the new working one.
    result_get() {
      local n
      n=$(/usr/bin/wc -l <"$UG_TMPDIR/reads")
      printf 'x\n' >>"$UG_TMPDIR/reads"
      if (( n % 2 == 0 )); then json_field "$UG_TMPDIR/old.json" "$1"; else json_field "$UG_TMPDIR/new.json" "$1"; fi
    }
    daemon_log_tail() { :; }
    wait_result_commit "$new" done 2>&1
  ) || rc=$?
  [[ $rc != 0 ]] || fail "a done state from the old result was paired with the new commit ($out)"
  assert_contains 'timed out' "$out" 'the wait keeps waiting for a done result of the new commit'
}
