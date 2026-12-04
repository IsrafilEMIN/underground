# shellcheck shell=bash

ug_tern_flag() {
  local value
  value=$(ug_fact tern) || return 1
  case $value in
    on | off) printf '%s\n' "$value" ;;
    *)
      printf 'host/facts gives tern=%s; use tern=on or tern=off\n' "$value" >&2
      return 1
      ;;
  esac
}

ug_tern_pf() {
  local flag
  flag=$(ug_tern_flag) || return 1
  [[ $flag == off ]] || return 0
  cat "${BASH_SOURCE[0]%/*}/../agent/agent-pf-tern.conf"
}
