# shellcheck shell=bash

ug_color_fds=""
if [[ -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb ]]; then
  [[ ! -t 1 ]] || ug_color_fds+="1"
  [[ ! -t 2 ]] || ug_color_fds+="2"
fi

ug_paint() {
  [[ $ug_color_fds == *"$1"* ]] || return 0
  case $2 in
    bold) printf '\e[1m' ;;
    dim) printf '\e[2m' ;;
    green) printf '\e[32m' ;;
    red) printf '\e[31m' ;;
    yellow) printf '\e[33m' ;;
    cyan) printf '\e[36m' ;;
    off) printf '\e[0m' ;;
    *) printf 'ug_paint: unknown color %s\n' "$2" >&2; return 1 ;;
  esac
}

ug_home=$HOME

ug_short() {
  local text=$1
  [[ -z $ug_home || $ug_home == / ]] || text=${text//"$ug_home"/\~}
  printf '%s' "$text"
}

ug_step() {
  printf '\n%s%s▸ %s%s\n' "$(ug_paint 1 bold)" "$(ug_paint 1 cyan)" "$1" "$(ug_paint 1 off)"
}

ug_say() {
  local kind=$1 subject text mark color
  subject=$(ug_short "$2")
  text=$(ug_short "$3")
  case $kind in
    same) mark='·' color=dim ;;
    changed) mark='✓' color=green ;;
    ok) mark='•' color='' ;;
    warn) mark='!' color=yellow ;;
    *) printf 'ug_say: unknown kind %s\n' "$kind" >&2; return 1 ;;
  esac
  if [[ $kind == same ]]; then
    printf '  %s%s %-24s %s%s\n' "$(ug_paint 1 dim)" "$mark" "$subject" "$text" "$(ug_paint 1 off)"
  else
    printf '  %s%s%s %s%-24s%s %s%s%s\n' "${color:+$(ug_paint 1 "$color")}" "$mark" "$(ug_paint 1 off)" \
      "$(ug_paint 1 bold)" "$subject" "$(ug_paint 1 off)" "${color:+$(ug_paint 1 "$color")}" "$text" "$(ug_paint 1 off)"
  fi
}

ug_pin() { sed -n "s/^$2=//p" "$1"; }

ug_facts_file=${BASH_SOURCE[0]%/*}/../facts

ug_fact() {
  local value
  value=$(ug_pin "$ug_facts_file" "$1") || return 1
  [[ -n $value ]] || { printf 'ug_fact: %s has no %s\n' "$ug_facts_file" "$1" >&2; return 1; }
  printf '%s\n' "$value"
}

ug_tailscale_ip() {
  /sbin/ifconfig | awk '$1 == "inet" && $2 ~ /^100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\./ && !n++ { print $2 }'
}

ug_once() {
  local file=$1 key=$2 text=$3
  grep -qxF "$key" "$file" 2>/dev/null && return 0
  printf '%s\n' "$text"
}

ug_record_shown() {
  local file=$1 key=$2 dir tmp
  dir=${file%/*}
  grep -qxF "$key" "$file" 2>/dev/null && return 0
  tmp=$(mktemp "$dir/.shown.XXXXXX") || return 1
  (umask 077 && { cat "$file" 2>/dev/null || true; printf '%s\n' "$key"; } >"$tmp") ||
    { rm -f "$tmp"; return 1; }
  chmod 600 "$tmp" || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$file" || { rm -f "$tmp"; return 1; }
}

ug_prune() {
  local dir=$1 old keep removed=()
  shift
  for old in "$dir"/*; do
    [[ -e $old || -L $old ]] || continue
    for keep in "$@"; do
      [[ $old != "$keep" ]] || continue 2
    done
    if ! rm -rf "$old"; then
      printf 'ug_prune: cannot remove %s\n' "$old" >&2
      return 1
    fi
    removed+=("${old##*/}")
  done
  ((${#removed[@]})) || return 0
  local IFS=,
  printf '%s\n' "${removed[*]}"
}

ug_pin_plan=()

ug_pinned() {
  local name=$1 pin=$2 dir=$3 keep
  shift 3
  [[ -d $dir ]] || { printf 'ug_pinned: %s has no pin directory %s\n' "$name" "$dir" >&2; return 1; }
  (($#)) || { printf 'ug_pinned: %s has no keep paths\n' "$name" >&2; return 1; }
  for keep in "$@"; do
    [[ -n $keep ]] || { printf 'ug_pinned: %s has an empty keep path\n' "$name" >&2; return 1; }
    [[ -e $keep || -L $keep ]] || { printf 'ug_pinned: %s keeps %s, which is missing\n' "$name" "$keep" >&2; return 1; }
  done
  ug_pin_plan+=("$name" "$pin" "$dir" "$#" "$@")
  ug_say ok "$name" "$pin installed"
}

ug_prune_pins() {
  local i=0 name pin dir count removed keep
  local -a keeps
  while ((i < ${#ug_pin_plan[@]})); do
    name=${ug_pin_plan[i]}
    pin=${ug_pin_plan[i+1]}
    dir=${ug_pin_plan[i+2]}
    count=${ug_pin_plan[i+3]}
    i=$((i + 4))
    keeps=()
    while ((count > 0)); do
      keeps+=("${ug_pin_plan[i]}")
      i=$((i + 1))
      count=$((count - 1))
    done
    [[ -d $dir ]] || { printf 'ug_prune_pins: %s has no pin directory %s\n' "$name" "$dir" >&2; return 1; }
    ((${#keeps[@]})) || { printf 'ug_prune_pins: %s has no keep paths\n' "$name" >&2; return 1; }
    for keep in "${keeps[@]}"; do
      [[ -n $keep ]] || { printf 'ug_prune_pins: %s has an empty keep path\n' "$name" >&2; return 1; }
      [[ -e $keep || -L $keep ]] || { printf 'ug_prune_pins: %s keeps %s, which is missing\n' "$name" "$keep" >&2; return 1; }
    done
    if ! removed=$(ug_prune "$dir" "${keeps[@]}"); then
      printf 'ug_prune_pins: %s: cannot remove old pins from %s\n' "$name" "$dir" >&2
      return 1
    fi
    [[ -z $removed ]] || ug_say changed "$name" "$pin: removed $removed"
  done
  ug_pin_plan=()
}

ug_err() {
  local tool=$1
  shift
  printf '%s%s: %s%s\n' "$(ug_paint 2 red)" "$tool" "$*" "$(ug_paint 2 off)" >&2
}

ug_die() {
  ug_err "$@"
  exit 1
}

ug_stopped() {
  local status=$1 line=$2 command=$3 tool=$4 file=$5 mid=${6:-} tail=${7:-}
  (( BASH_SUBSHELL == 0 )) || return 0
  printf '%s%s: stopped at line %s of %s: "%s" failed with exit %s. The steps above it are done, and nothing after it ran%s. Fix the cause, then run host/bin/ug-setup again%s.%s\n' \
    "$(ug_paint 2 red)" "$tool" "$line" "$file" "$command" "$status" "$mid" "$tail" "$(ug_paint 2 off)" >&2
}

ug_root_only() {
  local path=$1
  while :; do
    if [[ -L $path || -z $(/usr/bin/find "$path" -maxdepth 0 -user root ! -perm -020 ! -perm -002 2>/dev/null) ||
      -n $(/usr/bin/find "$path" -maxdepth 0 -acl 2>/dev/null) ]]; then
      printf '%s\n' "$path"
      return 1
    fi
    [[ $path != / ]] || return 0
    path=${path%/*}
    path=${path:-/}
  done
}

ug_repo_slug() {
  local top=$1 url re='^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)$'
  url=$(git -C "$top" config --get remote.origin.url 2>/dev/null) || true
  url=${url%/}
  url=${url%.git}
  [[ $url =~ $re ]] || return 1
  echo "${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
}
