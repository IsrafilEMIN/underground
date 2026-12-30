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
