# shellcheck shell=bash

UG_REPO_ROOT=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd)
export UG_REPO_ROOT
# shellcheck source=host/lib/exit.bash
source "$UG_REPO_ROOT/host/lib/exit.bash" || return 1

UG_TEST_ID=${UG_TEST_ID:-}

UG_TMPDIRS=()
UG_TMPDIR=

fail() {
  printf 'ASSERT-FAILED %s: %s\n' "${UG_TEST_ID:-?}" "$1"
  exit "$ug_exit_failed"
}

ug_redact() {
  local line pattern
  pattern=$(<"$UG_REPO_ROOT/host/agent/secret-pattern") && [[ -n $pattern ]] || return "$ug_exit_crashed"
  while IFS= read -r line || [[ -n $line ]]; do
    while [[ $line =~ $pattern ]]; do
      line=${line/"${BASH_REMATCH[0]}"/[removed]}
    done
    printf '%s\n' "$line"
  done
}

ug_note() {
  local kind=$1 subject=$2 detail=${3:-} file
  [[ -n ${UG_RUN_DIR:-} ]] || return 0
  case $kind in
    failed | missed) file=failures ;;
    warning) file=warnings ;;
    *) file=errors ;;
  esac
  {
    printf '%s %s\n' "$kind" "$subject"
    [[ -z $detail ]] || sed 's/^/  /' <<<"$detail"
  } | ug_redact >>"$UG_RUN_DIR/$file"
}

ug_shared_programs() {
  local name
  for name in ug-file-info ug-lock ug-time; do
    cp "$UG_REPO_ROOT/host/agent/$name" "$1/" || fail "cannot copy $name"
  done
}

ug_mode() {
  local mode
  read -r mode _ < <(/bin/bash "$UG_REPO_ROOT/host/agent/ug-file-info" "$1") || return 1
  printf '%s\n' "${mode#0}"
}

ug_sed() {
  local text
  text=$(sed "$1" "$2") && printf '%s\n' "$text" >"$2"
}

ug_remove() {
  local target=$1
  [[ -n $target && $target != / && $target != . && $target != .. ]] || return 1
  rm -rf -- "$target" 2>/dev/null && return 0
  [[ -e $target || -L $target ]] || return 0
  /usr/bin/find -P "$target" -flags +uchg -exec chflags -h nouchg {} + 2>/dev/null || true
  if [[ -d $target && ! -L $target ]]; then
    # Restore traversal before find descends into each protected fixture.
    /usr/bin/find -P "$target" -type d ! -perm -700 -exec chmod u+rwx {} \; 2>/dev/null || true
  fi
  rm -rf -- "$target" 2>/dev/null
}

ug_mktemp_dir() {
  local base=${TMPDIR:-/tmp}
  base=${base%/}
  UG_TMPDIR=$(mktemp -d "$base/underground-test.XXXXXX") || fail 'cannot create a temp dir'
  UG_TMPDIRS+=("$UG_TMPDIR")
}

assert_eq() {
  local expected=$1 actual=$2 what=$3
  [[ $expected == "$actual" ]] ||
    fail "$what: expected [$expected] got [$actual]"
}

assert_contains() {
  local needle=$1 haystack=$2 what=$3
  [[ $haystack == *"$needle"* ]] ||
    fail "$what: [$haystack] does not contain [$needle]"
}

assert_exit() {
  local want=$1 what=$2 got=0
  shift 2
  [[ ${1:-} == -- ]] || fail "assert_exit: missing -- before the command for: $what"
  shift
  "$@" >/dev/null 2>&1 || got=$?
  [[ $got == "$want" ]] || fail "$what: exit $got, expected $want"
}

_ug_sha256() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 | cut -d' ' -f1
  else
    sha256sum | cut -d' ' -f1
  fi
}

tree_digest() {
  local dir=$1
  [[ -d $dir ]] || fail "tree_digest: not a directory: $dir"
  (
    cd "$dir" || exit 1
    find . -print | LC_ALL=C sort | while IFS= read -r p; do
      if [[ -L $p ]]; then
        printf 'l %s %s\n' "$(readlink "$p")" "${p#./}"
      elif [[ -d $p ]]; then
        printf 'd %s\n' "${p#./}"
      else
        printf 'f %s %s\n' "$( _ug_sha256 < "$p")" "${p#./}"
      fi
    done
  )
}

render() {
  local template=$1 out=$2
  shift 2
  local text kv name value
  [[ -f $template ]] || fail "render: no template: $template"
  text=$({ cat -- "$template" && printf x; }) || fail "render: cannot read $template"
  text=${text%x}
  while (($#)); do
    kv=$1
    shift
    name=${kv%%=*}
    value=${kv#*=}
    text=${text//@$name@/$value}
  done
  printf '%s' "$text" > "$out" || fail "render: cannot write $out"
}

# Define the tests of every tests/<seam>.bash in the calling shell. Must not be
# called inside a command substitution, or the functions die with the subshell.
ug_load_tests() {
  local file
  for file in "${BASH_SOURCE[0]%/*}"/*.bash; do
    [[ -f $file && ${file##*/} != lib.bash ]] || continue
    # shellcheck disable=SC1090
    source "$file" || return 1
  done
}

ug_test_ids() {
  local fn
  for fn in $(declare -F | cut -d' ' -f3 | LC_ALL=C sort); do
    [[ $fn == t_* ]] || continue
    printf '%s\n' "${fn#t_}" | tr '_' '.'
  done
}

ug_file_test_ids() {
  local file dir=${BASH_SOURCE[0]%/*}
  for file in "$dir"/*.bash; do
    [[ -f $file && ${file##*/} != lib.bash ]] || continue
    awk '
      match($0, /^[[:space:]]*(function[[:space:]]+)?t_[0-9_]+[[:space:]]*\(\)/) {
        line = $0
        sub(/^[[:space:]]*(function[[:space:]]+)?/, "", line)
        sub(/[[:space:]]*\(\).*/, "", line)
        print substr(line, 3)
      }' "$file"
  done | tr '_' '.'
}

ug_shard_ids() {
  local spec=${UG_SHARD:-} index=0 total=0 position=0 id
  [[ -n $spec ]] || { cat; return; }
  if [[ $spec =~ ^([0-9]+)/([0-9]+)$ ]]; then
    index=$((10#${BASH_REMATCH[1]}))
    total=$((10#${BASH_REMATCH[2]}))
  fi
  if ((index < 1 || total < index)); then
    printf 'UG_SHARD must be i/N with 1 <= i <= N: [%s]\n' "$spec" >&2
    return "$ug_exit_usage"
  fi
  while IFS= read -r id; do
    [[ -n $id ]] || continue
    if (((position % total) == index - 1)); then
      printf '%s\n' "$id"
    fi
    position=$((position + 1))
  done
}
