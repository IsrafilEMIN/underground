# shellcheck shell=bash

proof_run_setup() {
  local repo_dir=$1 log=$2
  shift 2
  local rc=0
  set +e
  ( umask 022; "$repo_dir/core/bin/ug-setup" "$@" ) 2>&1 | /usr/bin/tee "$log"
  rc=${PIPESTATUS[0]}
  set -e
  return "$rc"
}

run_setup() {
  proof_run_setup "$repo" "$@"
}

commit_and_push() {
  local message=$1 commit
  g -C "$checkout" add -A || return 1
  g -C "$checkout" commit -q -m "$message" || return 1
  g -C "$checkout" push -q origin next || return 1
  commit=$(g -C "$checkout" rev-parse HEAD) || return 1
  printf '%s\n' "$commit"
}

proof_handover_command() {
  PROOF_HANDOVER=("$1/migrate/ug-migrate" handover --config "$2" --json)
}
