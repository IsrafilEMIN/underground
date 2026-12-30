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

ug_launchd_write_plist() {
  local rendered=$1 dest=$2 owner=$3 name=$4 tmp parent=${2%/*}
  tmp=$(mktemp "$parent/.$name.XXXXXX") || return 1
  if ! cp -- "$rendered" "$tmp" || ! chmod 644 "$tmp" || ! chown "$owner" "$tmp" || ! mv -f -- "$tmp" "$dest"; then
    rm -f -- "$tmp"
    return 1
  fi
}

ug_launchd_identity_check() {
  local out=$1 user_mode=none label='' want_type='' want_domain='' daemon='' program='' user='' root_mode=0 want_args=''
  local -a args=()
  shift
  while (($#)); do
    case $1 in
      --exact|--contains|--strict) shift ;;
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
  local IFS=$'\n'
  want_args="${args[*]}"
  printf '%s\n' "$out" | env \
    UG_LAUNCHD_DAEMON="$daemon" UG_LAUNCHD_PROGRAM="$program" UG_LAUNCHD_USER="$user" \
    UG_LAUNCHD_USER_MODE="$user_mode" UG_LAUNCHD_ROOT="$root_mode" UG_LAUNCHD_LABEL="$label" \
    UG_LAUNCHD_TYPE="$want_type" UG_LAUNCHD_DOMAIN="$want_domain" UG_LAUNCHD_WANT="$want_args" awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    BEGIN {
      daemon = ENVIRON["UG_LAUNCHD_DAEMON"]; program = ENVIRON["UG_LAUNCHD_PROGRAM"]
      user = ENVIRON["UG_LAUNCHD_USER"]; user_mode = ENVIRON["UG_LAUNCHD_USER_MODE"]
      root_mode = ENVIRON["UG_LAUNCHD_ROOT"] == "1"; label = ENVIRON["UG_LAUNCHD_LABEL"]
      want_type = ENVIRON["UG_LAUNCHD_TYPE"]; want_domain = ENVIRON["UG_LAUNCHD_DOMAIN"]
      want = ENVIRON["UG_LAUNCHD_WANT"]; nw = split(want, w, "\n")
      need_gui_domain = (want_domain == "" && want_type == "LaunchAgent")
    }
    {
      line = trim($0)
      if (NR == 1) {
        if (label == "") bad = 1
        else if (need_gui_domain && line ~ ("^gui/[0-9]+/" label " = \\{$")) { first_domain = line; sub("/" label " = \\{$", "", first_domain) }
        else if (need_gui_domain || line != want_domain "/" label " = {") bad = 1
      }
      if (line == "path = " daemon) paths++
      if (line == "program = " program) programs++
      if (line ~ /^path = / && line != "path = " daemon) bad = 1
      if (line ~ /^program = / && line != "program = " program) bad = 1
      if (user_mode == "exact" && line == "username = " user) has_user = 1
      if (user_mode == "exact" && line ~ /^username[[:space:]]*=/ && line != "username = " user) bad = 1
      if (root_mode) {
        if (line ~ /^username[[:space:]]*=/ && line != "username = root") bad = 1
        if (line ~ /^uid[[:space:]]*=/ && line != "uid = 0") bad = 1
      }
      if (want_type != "" && line == "type = " want_type) types++
      if (line ~ /^type = / && want_type != "" && line != "type = " want_type) bad = 1
      if (line ~ /^domain = /) {
        domains++
        if (need_gui_domain) {
          domain_name = substr(line, 10)
          if (domain_name !~ /^gui\/[0-9]+$/) bad = 1
        } else if (want_domain != "" && line != "domain = " want_domain) bad = 1
      }
      if (line == "arguments = {") { blocks++; in_args = 1; next }
      if (in_args) {
        if (line == "}") { in_args = 0; next }
        n++; args[n] = line; next
      }
    }
    END {
      ok = !bad && paths == 1 && programs == 1 && blocks == 1 && !in_args
      if (want_type != "") ok = ok && types == 1
      if (need_gui_domain) ok = ok && first_domain != "" && domains == 1 && domain_name == first_domain
      else if (want_domain != "") ok = ok && domains == 1
      if (user_mode == "exact") ok = ok && has_user
      if (n != nw) ok = 0
      for (i = 1; i <= nw && i <= n; i++) if (args[i] != w[i]) ok = 0
      exit !ok
    }
  '
}

ug_launchd_job_state() {
  printf '%s\n' "$1" | awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (state == "" && substr(line, 1, 8) == "state = ") state = substr(line, 9)
      if (runs == "" && substr(line, 1, 7) == "runs = " && substr(line, 8) ~ /^[0-9]+$/) runs = substr(line, 8)
      if (code == "" && substr(line, 1, 17) == "last exit code = " && substr(line, 18) ~ /^-?[0-9]+$/) code = substr(line, 18)
      if (code == "" && substr(line, 1, 19) == "last exit status = " && substr(line, 20) ~ /^-?[0-9]+$/) code = substr(line, 20)
      if (pid == "" && substr(line, 1, 6) == "pid = " && substr(line, 7) ~ /^[1-9][0-9]*$/) pid = substr(line, 7)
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
