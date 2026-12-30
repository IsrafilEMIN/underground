# shellcheck shell=bash
ug_launchd_xml_escape() {
  local s=$1
  s=${s//&/&amp;}
  s=${s//</&lt;}
  s=${s//>/&gt;}
  printf '%s' "$s"
}

ug_launchd_render() {
  local tpl=$1 line kv key value
  shift
  [[ -f $tpl && ! -L $tpl ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    for kv in "$@"; do
      key=${kv%%=*}
      value=${kv#*=}
      line=${line//@$key@/$value}
    done
    printf '%s\n' "$line"
  done <"$tpl"
}

ug_launchd_render_checked() {
  local outvar=$1 prefix=$2 invalid=$3 render=$4 tmp
  shift 4
  tmp=$(mktemp "${ug_root_work:-${TMPDIR:-/tmp}}/$prefix.XXXXXX") || return 1
  if ! "$render" "$@" >"$tmp"; then rm -f -- "$tmp"; return 1; fi
  if [[ -x /usr/bin/plutil ]] && ! /usr/bin/plutil -lint "$tmp" >/dev/null 2>&1; then
    printf '%s\n' "$invalid" >&2
    rm -f -- "$tmp"
    return 1
  fi
  printf -v "$outvar" %s "$tmp"
}

ug_launchd_write_plist() { ug_copy_file "$1" "$2" 644 "$3" "$4"; }

ug_launchd_parent_ok() {
  local parent
  parent=$(ug_path /Library/LaunchDaemons) || return 1
  [[ -d $parent && ! -L $parent ]] && ug_is_root_owned_path "$parent"
}

ug_launchd_system_boot_state() {
  local label=$1 out
  out=$(launchctl print-disabled system 2>/dev/null) || return 2
  awk -v want="\"$label\"" '
    { sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "") }
    /^disabled services = \{/ { seen = 1 }
    index($0, want) == 1 {
      rest = substr($0, length(want) + 1)
      if (found++ || rest !~ /^[[:space:]]*=>[[:space:]]*[^[:space:];]+/) bad = 1
      sub(/^[[:space:]]*=>[[:space:]]*/, "", rest); sub(/[[:space:];].*$/, "", rest)
    }
    END {
      if (!seen || bad) exit 2
      exit (found && rest != "enabled" && rest != "false") ? 1 : 0
    }
  ' <<<"$out"
}

ug_launchd_scan() {
  awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    function opens(s) { return length(s) > 4 && substr(s, length(s) - 3) == " = {" }
    function fail() { if (!bad) { print "X"; bad = 1 } }
    BEGIN { depth = 0; header = 0; in_args = 0; closed = 0; bad = 0 }
    {
      if (bad) next
      line = trim($0)
      if (NR == 1) {
        if (opens(line) && line != "arguments = {") {
          header = 1; depth = 1; print "H\t" line; next
        }
        if (line == "") { depth = 1; next }
        if (line == "}") { fail(); next }
        depth = 1
      }
      if (depth == 0) { if (line != "") fail(); next }
      if (in_args) {
        if (line == "}") { in_args = 0; depth = 1; next }
        print "A\t" line; next
      }
      if (depth > 1) {
        if (line == "}") { depth--; next }
        if (line == "") next
        if (opens(line)) { depth++; next }
        if (line ~ /[{}]/) fail()
        next
      }
      if (line == "") next
      if (line == "}") {
        if (header && !closed) { closed = 1; depth = 0; print "C"; next }
        fail(); next
      }
      if (line == "arguments = {") { print "B"; in_args = 1; depth = 2; next }
      if (opens(line)) { depth = 2; next }
      if (line ~ /[{}]/) { fail(); next }
      p = index(line, " = ")
      if (p > 1) print "K\t" substr(line, 1, p - 1) "\t" substr(line, p + 3)
    }
    END {
      if (!bad && (header ? depth != 0 : depth > 1)) print "X"
    }
  '
}

ug_launchd_identity_check() {
  local out=$1 user_mode=none label='' want_type='' want_domain='' daemon='' program='' user='' root_mode=0 want_args=''
  local -a args=()
  shift
  while (($#)); do
    case $1 in
      --path) daemon=$2; shift 2 ;;
      --program) program=$2; shift 2 ;;
      --user) user=$2; user_mode=exact; shift 2 ;;
      --root) root_mode=1; shift ;;
      --label) label=$2; shift 2 ;;
      --type) want_type=$2; shift 2 ;;
      --domain) want_domain=$2; shift 2 ;;
      --) shift; args=("$@"); break ;;
      *) return 2 ;;
    esac
  done
  if [[ -z $label && -n $daemon ]]; then label=${daemon##*/}; label=${label%.plist}; fi
  [[ -n $want_type ]] || case $daemon in */Library/LaunchDaemons/*) want_type=LaunchDaemon ;; */Library/LaunchAgents/*) want_type=LaunchAgent ;; esac
  [[ -n $want_domain || $want_type != LaunchDaemon ]] || want_domain=system
  [[ -n $label && -n $want_type && -n $want_domain && -n $daemon && -n $program ]] || return 1
  local IFS=$'\n'
  want_args="${args[*]}"
  printf '%s\n' "$out" | ug_launchd_scan | env \
    UG_LAUNCHD_DAEMON="$daemon" UG_LAUNCHD_PROGRAM="$program" UG_LAUNCHD_USER="$user" \
    UG_LAUNCHD_USER_MODE="$user_mode" UG_LAUNCHD_ROOT="$root_mode" UG_LAUNCHD_LABEL="$label" \
    UG_LAUNCHD_TYPE="$want_type" UG_LAUNCHD_DOMAIN="$want_domain" UG_LAUNCHD_WANT="$want_args" awk '
    function ok_domain(v, w) {
      if (v == w) return 1
      if (index(v, w " [") != 1) return 0
      v = substr(v, length(w) + 3)
      return v ~ /^[0-9]+\]$/
    }
    BEGIN {
      daemon = ENVIRON["UG_LAUNCHD_DAEMON"]; program = ENVIRON["UG_LAUNCHD_PROGRAM"]
      user = ENVIRON["UG_LAUNCHD_USER"]; user_mode = ENVIRON["UG_LAUNCHD_USER_MODE"]
      root_mode = ENVIRON["UG_LAUNCHD_ROOT"] == "1"; label = ENVIRON["UG_LAUNCHD_LABEL"]
      want_type = ENVIRON["UG_LAUNCHD_TYPE"]; want_domain = ENVIRON["UG_LAUNCHD_DOMAIN"]
      want = ENVIRON["UG_LAUNCHD_WANT"]; nw = split(want, w, "\n")
    }
    $1 == "H" {
      headers++
      if (substr($0, 3) != want_domain "/" label " = {") bad = 1
      next
    }
    $1 == "X" { bad = 1; next }
    $1 == "C" { closed++; next }
    $1 == "B" { blocks++; next }
    $1 == "A" { n++; args[n] = substr($0, 3); next }
    $1 == "K" {
      rest = substr($0, 3)
      p = index(rest, "\t")
      if (!p) { bad = 1; next }
      key = substr(rest, 1, p - 1); val = substr(rest, p + 1)
      if (key == "path") { paths++; if (val != daemon) bad = 1 }
      else if (key == "program") { programs++; if (val != program) bad = 1 }
      else if (key == "type") { types++; if (val != want_type) bad = 1 }
      else if (key == "domain") { domains++; if (!ok_domain(val, want_domain)) bad = 1 }
      else if (key == "username") {
        users++
        if (user_mode == "exact") { if (val != user) bad = 1 }
        else if (root_mode) { if (val != "root") bad = 1 }
        else bad = 1
      }
      else if (key == "uid") {
        uids++
        if (root_mode) { if (val != "0") bad = 1 }
        else if (val !~ /^[0-9]+$/) bad = 1
      }
      next
    }
    END {
      ok = !bad && headers == 1 && closed == 1
      ok = ok && paths == 1 && programs == 1 && types == 1 && domains == 1
      ok = ok && blocks == 1 && n == nw
      if (user_mode == "exact") ok = ok && users == 1 && uids <= 1
      else if (root_mode) ok = ok && users <= 1 && uids <= 1
      else ok = ok && users == 0 && uids == 0
      for (i = 1; i <= nw && i <= n; i++) if (args[i] != w[i]) ok = 0
      exit !ok
    }
  '
}

ug_launchd_job_state() {
  printf '%s\n' "$1" | ug_launchd_scan | awk '
    BEGIN { FS = "\t"; state = ""; runs = ""; code = ""; pid = "" }
    $1 == "K" {
      rest = substr($0, 3)
      p = index(rest, FS)
      if (!p) next
      key = substr(rest, 1, p - 1); val = substr(rest, p + 1)
      if (state == "" && key == "state" && val != "") state = val
      if (runs == "" && key == "runs" && val ~ /^[0-9]+$/) runs = val
      if (code == "" && key == "last exit code" && val ~ /^-?[0-9]+$/) code = val
      if (code == "" && key == "last exit status" && val ~ /^-?[0-9]+$/) code = val
      if (pid == "" && key == "pid" && val ~ /^[1-9][0-9]*$/) pid = val
    }
    END { printf "%s|%s|%s|%s\n", state, runs, code, pid }
  '
}

ug_launchd_job_running() {
  local state runs code pid
  IFS='|' read -r state runs code pid <<<"$(ug_launchd_job_state "$1")"
  [[ $state == running || $pid =~ ^[1-9][0-9]*$ ]]
}

# ug_launchd_wait_idle PRINT_FN TRIES CHECK_FN MISSING_OK KIND NAME [ARGS...]
ug_launchd_wait_idle() {
  local print_fn=$1 tries=$2 check_fn=$3 missing_ok=$4 kind=$5 name=$6
  local out i=0
  shift 6
  [[ $tries =~ ^[0-9]+$ ]] || tries=180
  while :; do
    if ! out=$("$print_fn" "$@"); then
      if (( missing_ok )); then return 0; fi
      printf 'cannot read %s %s before unload\n' "$kind" "$name" >&2
      return 1
    fi
    if [[ -n $check_fn ]] && ! "$check_fn" "$out"; then
      printf '%s %s changed before unload\n' "$kind" "$name" >&2
      return 1
    fi
    if ! ug_launchd_job_running "$out"; then return 0; fi
    if (( i >= tries )); then
      printf 'the %s %s is still running; not booted out\n' "$name" "$kind" >&2
      return 1
    fi
    i=$((i + 1)); sleep 1
  done
}

# ug_launchd_bootstrap DOMAIN PLIST LABEL TRIES PRECHECK_FN BOOTCHECK_FN
ug_launchd_bootstrap() {
  local domain=$1 plist=$2 label=$3 tries=$4 precheck=${5:-} bootcheck=${6:-} out
  local i=0
  [[ $tries =~ ^[0-9]+$ ]] || tries=5
  while (( i < tries )); do
    if [[ -n $precheck ]]; then
      "$precheck" || { ug_sync_launch_rc=77; return 1; }
    fi
    if [[ -n $bootcheck ]]; then
      if ! out=$("$bootcheck"); then printf '%s\n' "$out" >&2; return 1; fi
    fi
    if launchctl bootstrap "$domain" "$plist" >/dev/null 2>&1; then return 0; fi
    i=$((i + 1)); (( i < tries )) && sleep 1
  done
  printf 'launchctl bootstrap of %s failed\n' "$label" >&2
  return 1
}

ug_launchd_unload() {
  local domain=$1 label=$2 print_fn=$3 check_fn=${4:-} wait_fn=${5:-} mismatch=$6 unload=$7 still=$8 absent_rc=${9:-} out rc=0
  shift 9
  if ! "$print_fn" >/dev/null 2>&1; then return 0; fi
  out=$("$print_fn" 2>/dev/null) || out=''
  if [[ -n $check_fn ]] && ! "$check_fn" "$out" "$@"; then printf '%s\n' "$mismatch" >&2; return 1; fi
  if [[ -n $wait_fn ]]; then "$wait_fn" "$domain" || return 1; fi
  if ! launchctl bootout "$domain/$label" >/dev/null 2>&1; then printf '%s\n' "$unload" >&2; return 1; fi
  "$print_fn" >/dev/null 2>&1 || rc=$?
  if [[ -n $absent_rc ]]; then
    [[ $rc == "$absent_rc" ]] || { printf '%s\n' "$still" >&2; return 1; }
  else
    [[ $rc != 0 ]] || { printf '%s\n' "$still" >&2; return 1; }
  fi
  return 0
}
