# shellcheck shell=bash
# shellcheck source=tests/proof-lib/common.bash
source "$(cd -P "${BASH_SOURCE[0]%/*}" && pwd -P)/common.bash" || exit 70

driver_pass() {
  printf 'PASS %s %s\n' "$1" "$2"
}

driver_die() {
  printf 'FAIL %s %s: %s\n' "$1" "$2" "$3" >&2
  exit 1
}

driver_skip() {
  local case_id=$1 proof=$2 reason=$3 trigger=${4:-}
  if [[ -n $trigger ]]; then
    printf 'skip %s %s: %s; external proof trigger: %s\n' "$case_id" "$proof" "$reason" "$trigger" >&2
  else
    printf 'skip %s %s: %s\n' "$case_id" "$proof" "$reason" >&2
  fi
  exit 77
}

skip() {
  driver_skip "${case_name:-}" "${proof_name:-}" "$1" "${trigger:-}"
}

die() {
  driver_die "${case_name:-}" "${proof_name:-}" "$1"
}

driver_work() {
  local prefix=$1
  work=$(mktemp -d "${TMPDIR:-/tmp}/$prefix.XXXXXX") || return 1
  PROOF_WORK_PATTERN="${TMPDIR:-/tmp}/$prefix.*"
  return 0
}
