# shellcheck shell=bash
ug_exit_file=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/exit-codes
while IFS='|' read -r _n _c _w _t; do
  printf -v "ug_exit_$_n" %s "$_c"
  printf -v "ug_name_$_c" %s "$_n"
  printf -v "ug_what_$_n" %s "$_w"
  printf -v "ug_todo_$_n" %s "$_t"
done <"$ug_exit_file"
unset _n _c _w _t
ug_error() {
  local name=settings key what todo
  if [[ $2 =~ ^[0-9]+$ ]]; then
    key=ug_name_$2
    name=${!key:-settings}
  fi
  what=ug_what_$name; todo=ug_todo_$name
  printf '%s: %s: %s; %s\n' "$1" "${!what}" "$3" "${4:-${!todo}}" >&2
}
ug_stop() {
  local code=ug_exit_$2
  ug_error "$1" "${!code}" "$3"
  exit "${!code}"
}
ug_codes() { cat "$ug_exit_file"; }
ug_os=$(uname -s 2>/dev/null || printf unknown)
ug_root_prefix=${ug_root_prefix:-}; ug_trusted_owner=${ug_trusted_owner:-root}; ug_compare_retry=${ug_compare_retry:-5}
ug_path() { printf '%s%s\n' "$ug_root_prefix" "$1"; }
ug_say() { printf '%s\n' "$*"; }
ug_plan_line() { printf '  %s\n' "$*"; }
ug_proof() {
  if [[ ${ug_prove:-0} == 1 ]]; then ug_rows+=("$1|$2|$3|$4"); else printf '  %-20s expected: %s; real: %s [%s]\n' "$1" "$2" "$3" "$4"; fi
}
ug_hash_file() {
  local s
  if command -v shasum >/dev/null 2>&1; then s=$(shasum -a 256 -- "$1") || return 1; else s=$(sha256sum -- "$1") || return 1; fi
  printf '%s\n' "${s%% *}"
}
ug_stat() {
  if [[ $ug_os == Darwin ]]; then stat -f "$1" -- "$3" 2>/dev/null; else stat -c "$2" -- "$3" 2>/dev/null; fi
}
ug_mode_of() {
  local m
  m=$(ug_stat '%p' '%a' "$1") || return 1
  printf '%o\n' "$((8#$m & 07777))"
}
ug_owner_of() { ug_stat '%Su:%Sg' '%U:%G' "$1"; }
ug_size_of() { ug_stat '%z' '%s' "$1"; }
ug_canon() {
  local p=$1 rest='' link dir
  [[ -n $p ]] || return 1
  while :; do
    if [[ -L $p ]]; then link=$(readlink -- "$p") || return 1; case $link in /*) p=$link ;; *) p=${p%/*}/$link ;; esac; continue; fi
    if [[ -d $p ]]; then dir=$(cd -P -- "$p" 2>/dev/null && pwd -P) || return 1; printf '%s%s\n' "${dir%/}" "$rest"; return 0; fi
    [[ $p == / ]] && { printf '/%s\n' "${rest#/}"; return 0; }
    rest=/${p##*/}$rest; p=${p%/*}; [[ -n $p ]] || p=/
  done
}
ug_paths_conflict() {
  local a b; a=$(ug_canon "$1") || a=$1; b=$(ug_canon "$2") || b=$2; a=${a%/}; b=${b%/}; [[ -n $a ]] || a=/; [[ -n $b ]] || b=/
  ug_names_conflict "$a" "$b"
}
ug_names_conflict() { [[ $1 == "$2" || $1 == "$2"/* || $2 == "$1"/* ]]; }
ug_is_root_owned_path() {
  local path=$1 meta mode owner stop='' acl
  if [[ -n $ug_root_prefix ]]; then
    stop=$(ug_canon "$ug_root_prefix") || return 1
    path=$(ug_canon "$path") || return 1
  fi
  while :; do
    meta=$(ug_owner_of "$path") || return 1; owner=${meta%%:*}; mode=$(ug_mode_of "$path") || return 1
    [[ $owner == "$ug_trusted_owner" ]] || return 1
    (( (8#$mode & 022) == 0 )) || return 1
    if [[ $ug_os == Darwin ]]; then
      acl=$(/bin/ls -lde "$path" 2>/dev/null) || return 1
      [[ -n $acl && $acl != *' allow '* ]] || return 1
    fi
    [[ $path == / || ( -n $stop && $path == "${stop%/}" ) ]] && return 0
    path=${path%/*}; [[ -n $path ]] || path=/
  done
}
ug_rm_exact() {
  local p=$1; [[ -n $p && $p == /* ]] || return 1; case $p in *'*'*|*'?'*|*'['*) return 1 ;; esac; [[ -L $p ]] && return 1
  if [[ -f $p ]]; then rm -f -- "$p"; elif [[ -d $p ]]; then rmdir -- "$p"; fi
}
ug_put_file() {
  local dir=${1%/*} tmp
  [[ -d $dir && ! -L $dir && ! -L $1 && ! -d $1 ]] || return 1
  tmp=$(mktemp "$dir/.${6:-ug}.XXXXXX") || return 1
  if {
    if [[ ${5:-} == file ]]; then cp -- "$4" "$tmp"; else printf '%s' "$4" >"$tmp"; fi
  } && chmod "$2" "$tmp" && chown "$3" "$tmp" && mv -f -- "$tmp" "$1"; then return 0; fi
  rm -f -- "$tmp"
  return 1
}
ug_copy_file() {
  [[ -f $1 && ! -L $1 ]] || return 1
  ug_put_file "$2" "$3" "$4" "$1" file "${5:-ug}"
}
ug_sock_ok() { local s=$1 p meta po pm; [[ $s == /* && -S $s && ! -L $s && $s != *[[:space:]]* && $s != *=* && $s != *[[:cntrl:]]* ]] || return 1; [[ $(ug_owner_of "$s") == "$cfg_owner":* ]] || return 1; p=${s%/*}; [[ -n $p ]] || p=/; meta=$(ug_owner_of "$p") || return 1; po=${meta%%:*}; pm=$(ug_mode_of "$p") || return 1; [[ $po == "$cfg_owner" || $po == root ]] || return 1; (( (8#$pm & 022) == 0 || (8#$pm & 01000) != 0 )); }
ug_has_tty() { [[ -t 0 || -t 1 || -t 2 ]]; }
ug_stage_ps() {
  /bin/ps "$@"
}
ug_stage_domain() {
  /bin/launchctl print "user/$1"
}

ug_stage_service_pids() {
  local uid=$1 rows=$2 domain entries pid label job
  domain=$(ug_stage_domain "$uid" 2>&1) || {
    case $domain in
      "Could not find domain for user "*|"Could not print domain: 113: Could not find specified service") return 0 ;;
      *) printf 'cannot inspect launchd domain for uid %s\n' "$uid" >&2; return 1 ;;
    esac
  }
  entries=$(/usr/bin/awk '
    $1 == "services" && $2 == "=" && $3 == "{" { table = 1; next }
    table && $1 == "}" { complete = 1; exit }
    table && $1 ~ /^[1-9][0-9]*$/ && $NF ~ /^com[.]apple[.][a-zA-Z0-9_.-]+$/ { print $1, $NF }
    END { if (!complete) exit 1 }
  ' <<<"$domain") || return 1
  while read -r pid label; do
    [[ -n $pid && $'\n'$rows == *$'\n1 '"$pid "* ]] || continue
    job=$(ug_stage_domain "$uid/$label") || return 1
    # A user can choose an Apple-looking label but not install a system plist.
    /usr/bin/awk -v pid="$pid" '
      /^\tpath = \/System\/Library\/LaunchAgents\/[a-zA-Z0-9_.-]+[.]plist$/ { system_plist = 1 }
      /^\tpid = / && $3 == pid { same_pid = 1 }
      END { if (system_plist && same_pid) print pid }
    ' <<<"$job" || return 1
  done <<<"$entries"
}

# A detached tool can also have parent 1. Only launchd can identify its own jobs.
ug_stage_leftovers() {
  local uid=$1 rows services=''
  [[ $uid =~ ^[1-9][0-9]*$ ]] || return 1
  rows=$(set -o pipefail; ug_stage_ps -axo ruid=,pid=,ppid=,comm= -ww |
    /usr/bin/awk -v uid="$uid" '
      $1 == uid {
        if ($2 !~ /^[1-9][0-9]*$/ || $2 == 1 || $3 !~ /^[0-9]+$/ || NF < 4) exit 1
        pid = $2
        candidate = ($3 == 1 && $4 ~ /^\/(usr\/(libexec|sbin)|System\/Library)\//)
        sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "")
        gsub(/[^A-Za-z0-9._\/-]/, "_")
        print candidate, pid, $0
      }
      END { if (!NR) exit 1 }
    ') || return 1
  [[ -n $rows ]] || return 0
  if [[ $rows == "1 "* || $rows == *$'\n1 '* ]]; then
    services=$(ug_stage_service_pids "$uid" "$rows") || return 1
  fi
  /usr/bin/awk '
    NF == 0 { next }
    NF == 1 { managed[$1] = 1; next }
    !($1 && ($2 in managed)) { print $2, $3 }
  ' <<<"$services"$'\n'"$rows"
}
