#!/bin/bash
set -euo pipefail

pd_script=${BASH_SOURCE[0]}
[[ $pd_script == */* ]] || pd_script=./$pd_script
pd_lib=$(cd -P "${pd_script%/*}/../proof-lib" && pwd -P) || exit 70
# shellcheck source=tests/proof-lib/result.bash
source "$pd_lib/result.bash" || exit 70

pd_launchd_result() {
  proof_case_row "$pd_lib/cases/launchd.tsv" "$1" || exit 64
  expected=$PROOF_CASE_EFFECT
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
    else
      local cfg_out='' cfg_rc=0
      cfg_out=$(/usr/bin/ruby "$dir/../../core/lib/config.rb" "$config" 2>&1) || cfg_rc=$?
      if (( cfg_rc != 0 )); then
        cfg_out=$(printf '%s\n' "$cfg_out" | /usr/bin/tail -n 20 | /usr/bin/tr '\n' ' ')
        reason="config.rb validation failed (exit $cfg_rc): $cfg_out"
      else
        printf 'ready %s %s: %s\n' "$id" "$expected" "$trigger"
        exit 0
      fi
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
