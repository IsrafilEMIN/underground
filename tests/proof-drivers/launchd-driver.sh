#!/bin/bash
set -euo pipefail

pd_launchd_result() {
  case $1 in
    C09.18) expected=scheduled_fresh_result_accepted ;;
    C09.19) expected=always_fresh_result_accepted ;;
    C09.20) expected=exit_zero_without_result_rejected ;;
    C09.21) expected=alive_without_result_rejected ;;
    C09.22) expected=stale_marker_rejected ;;
    C09.23) expected=duplicate_receipt_rejected ;;
    C09.24) expected=mismatched_receipt_rejected ;;
    C10.12) expected=held_resource_blocked_replacement ;;
    C10.14) expected=failed_result_rolled_back_old_verified ;;
    C10.15) expected=alive_no_result_rolled_back_old_verified ;;
    C10.16) expected=uncertain_shutdown_old_not_restarted ;;
    C10.20) expected=interrupted_move_rolled_back_verified ;;
    *) exit 64 ;;
  esac
}

# Both entry points use the same read-only check. Do not load the proof harness here.
pd_driver() {
  local driver=$1 check=0 config='' id='' expected dir trigger reason=''
  shift
  while (($#)); do
    case $1 in
      --check) (( check == 0 )) || exit 64; check=1; shift ;;
      --case|--config)
        [[ -n ${2:-} && $2 != --* ]] || exit 64
        if [[ $1 == --case ]]; then
          [[ -z $id ]] || exit 64
          id=$2
        else
          [[ -z $config ]] || exit 64
          config=$2
        fi
        shift 2 ;;
      *) exit 64 ;;
    esac
  done
  "pd_${driver}_result" "$id"
  dir=$(cd "$(dirname "$0")" && pwd -P)
  if (( check )); then
    trigger="external proof trigger: tests/proof-drivers/$driver-driver.sh --case $id --config /path/to/proof-host.yml"
    if [[ $(/usr/bin/uname -s) != Darwin ]]; then
      reason='not Darwin'
    elif (( EUID == 0 )); then
      reason='EUID 0'
    elif [[ -z $config ]]; then
      reason='missing --config'
    elif [[ ! -f $config || -L $config || ${config##*/} != proof-host.yml ]]; then
      reason='config must be a plain proof-host.yml file'
    elif ! /usr/bin/ruby "$dir/../../core/lib/config.rb" "$config" >/dev/null 2>&1; then
      reason='config.rb validation failed'
    else
      printf 'ready %s %s: %s\n' "$id" "$expected" "$trigger"
      exit 0
    fi
    printf 'skip %s %s: %s; %s\n' "$id" "$expected" "$reason" "$trigger"
    exit 77
  fi
  [[ -n $config ]] || exit 64
  export PD_CASE=$id
  source "$dir/common.bash"
  set -- --config "$config"
  if [[ $driver == serve ]]; then set -- "$@" --serve; fi
  pd_init "$@"
  "pd_case_$expected"
  pd_finish "$expected"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  pd_driver launchd "$@"
fi
