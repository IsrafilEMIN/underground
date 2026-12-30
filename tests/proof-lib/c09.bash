# shellcheck shell=bash

c09_skip() {
  local case_id=$1 effect=$2 reason=$3 trigger=$4 suffix=${5:-}
  printf 'skip %s %s: %s; external proof trigger: %s%s\n' \
    "$case_id" "$effect" "$reason" "$trigger" "$suffix" >&2
  exit 77
}

c09_ready() {
  printf 'ready %s %s: %s\n' "$1" "$2" "$3"
  exit 0
}

c09_fail() {
  printf 'FAIL %s %s: %s\n' "$1" "$2" "$3"
  exit 1
}
