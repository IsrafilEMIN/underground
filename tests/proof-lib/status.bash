# shellcheck shell=bash

status_err=''
log_err=''
read_status() {
  local rc=0 err_file=''
  status_err=''
  err_file=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/ug-status.XXXXXX" 2>/dev/null) || err_file=''
  if [[ -n $err_file ]]; then
    status_raw=$("$folder/bin/ug-status" --json 2>"$err_file") || rc=$?
    status_err=$(/usr/bin/tail -n 20 "$err_file" 2>/dev/null)
    /bin/rm -f -- "$err_file" 2>/dev/null || true
  else
    status_raw=$("$folder/bin/ug-status" --json 2>/dev/null) || rc=$?
  fi
  status_rc=$rc
  if (( rc != 0 && rc != 1 )); then return 1; fi
  [[ -n ${status_raw:-} ]] || return 1
  return 0
}

status_state() {
  printf '%s\n' "$status_raw" | "$RUBY" -rjson -e 'd = JSON.parse(STDIN.read); puts d["state"].to_s'
}

status_commit() {
  printf '%s\n' "$status_raw" | "$RUBY" -rjson -e '
d = JSON.parse(STDIN.read)
fact = Array(d["facts"]).find { |f| f["name"] == "delivered commit" }
puts(fact ? fact["text"].to_s : "")
'
}

status_message_ids() {
  printf '%s\n' "$status_raw" | "$RUBY" -rjson -e '
d = JSON.parse(STDIN.read)
puts Array(d["messages"]).map { |m| m["id"].to_s }.sort.join(",")
'
}

status_message_text() {
  local id=$1
  printf '%s\n' "$status_raw" | "$RUBY" -rjson -e '
d = JSON.parse(STDIN.read)
m = Array(d["messages"]).find { |x| x["id"].to_s == ARGV[0] }
puts(m ? m["text"].to_s : "")
' "$id"
}

status_last_run() {
  printf '%s\n' "$status_raw" | "$RUBY" -rjson -e 'd = JSON.parse(STDIN.read); puts d["last_run"].to_s'
}

status_tool_fact() {
  local name=$1
  printf '%s\n' "$status_raw" | "$RUBY" -rjson -e '
d = JSON.parse(STDIN.read)
f = Array(d["facts"]).find { |x| x["name"] == "tool #{ARGV[0]}" }
puts(f ? f["text"].to_s : "")
' "$name"
}

assert_status() {
  local commit=$1 want=$2 ids=$3 st cm mid expect_rc=0
  local label=${PROOF_STATUS_LABEL:-status} for_state=''
  read_status || die "published status is missing or invalid (exit ${status_rc:-unknown})${status_err:+: $status_err}"
  if [[ $want == attention ]]; then expect_rc=1; fi
  st=$(status_state) || die "cannot parse $label"
  cm=$(status_commit) || die "cannot parse $label"
  mid=$(status_message_ids) || die "cannot parse $label"
  [[ $label == 'published status' ]] && for_state='state '
  [[ $status_rc == "$expect_rc" ]] || die "ug-status exited $status_rc, expected $expect_rc for ${for_state}$want"
  [[ $st == "$want" ]] || die "$label state is $st, expected $want"
  [[ $cm == "$commit" ]] || die "$label delivered commit is $cm, expected $commit"
  [[ $mid == "$ids" ]] || die "$label messages are [$mid], expected [$ids]"
}

wait_status_ok() {
  local commit=$1 deadline=$((SECONDS + WAIT_LIMIT)) st cm
  local ompv='' ghv='' tools=0
  if (( $# >= 3 )); then ompv=$2 ghv=$3 tools=1; fi
  while :; do
    if [[ -f $published && ! -L $published ]] && read_status; then
      st=$(status_state) || st=''
      cm=$(status_commit) || cm=''
      if [[ $st == ok && $cm == "$commit" && $status_rc == 0 ]]; then
        if (( ! tools )) || [[ $(status_tool_fact omp) == "$ompv" && $(status_tool_fact gh) == "$ghv" ]]; then
          return 0
        fi
      fi
    fi
    if (( SECONDS >= deadline )); then
      if (( tools )); then
        die "timed out after ${WAIT_LIMIT}s waiting for status ok at $(short "$commit") with tools $ompv/$ghv (last state ${st:-none}, commit ${cm:-none})${status_err:+; status: $status_err}" 124
      fi
      die "timed out after ${WAIT_LIMIT}s waiting for launchd sync to reach ok at $(short "$commit") (last state ${st:-none}, commit ${cm:-none})${status_err:+; status: $status_err}" 124
    fi
    sleep 1
  done
}

wait_status_problem() {
  local commit=$1 want_id=${2:-} deadline=$((SECONDS + WAIT_LIMIT)) st cm ids
  while :; do
    if read_status; then
      st=$(status_state) || st=''
      cm=$(status_commit) || cm=''
      ids=$(status_message_ids) || ids=''
      if [[ $st == attention && $cm == "$commit" ]]; then
        if [[ -z $want_id && -n $ids ]]; then return 0; fi
        if [[ -n $want_id && $ids == "$want_id" ]]; then return 0; fi
      fi
    fi
    if (( SECONDS >= deadline )); then
      if [[ -z $want_id ]]; then
        die "timed out after ${WAIT_LIMIT}s waiting for sync error any at $(short "$commit") (last state ${st:-none}, commit ${cm:-none}, messages ${ids:-none})${status_err:+; status: $status_err}" 124
      fi
      die "timed out after ${WAIT_LIMIT}s waiting for status $want_id at $(short "$commit") (last state ${st:-none}, commit ${cm:-none}, messages ${ids:-none})${status_err:+; status: $status_err}" 124
    fi
    sleep 1
  done
}

log_last_run() {
  local rc=0 out err_file=''
  log_err=''
  err_file=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/ug-log.XXXXXX" 2>/dev/null) || err_file=''
  if [[ -n $err_file ]]; then
    out=$("$folder/bin/ug-log" --config "$installed_host" --last 500 --json 2>"$err_file") || rc=$?
    log_err=$(/usr/bin/tail -n 20 "$err_file" 2>/dev/null)
    /bin/rm -f -- "$err_file" 2>/dev/null || true
  else
    out=$("$folder/bin/ug-log" --config "$installed_host" --last 500 --json 2>/dev/null) || rc=$?
  fi
  if (( rc != 0 )); then return 1; fi
  printf '%s\n' "$out" | "$RUBY" -rjson -e '
n = 0
STDIN.each_line do |line|
  begin
    o = JSON.parse(line)
    v = o["run"].to_s.to_i
    n = v if v > n
  rescue JSON::ParserError
  end
end
puts n
'
}

wait_for_runs() {
  local base=$1 need=$2 deadline=$((SECONDS + WAIT_LIMIT)) cur=0
  while :; do
    cur=$(log_last_run) || cur=0
    if (( cur >= base + need )); then return 0; fi
    if (( SECONDS >= deadline )); then
      die "timed out after ${WAIT_LIMIT}s waiting for launchd sync runs (last run $cur, need $((base + need)))${log_err:+; ug-log error: $log_err}" 124
    fi
    sleep 1
  done
}
