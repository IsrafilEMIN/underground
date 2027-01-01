#!/bin/bash
# Sourced only by the proof drivers. Use a step-3 proof account after removal.
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077
[[ $EUID != 0 && $(uname -s) == Darwin ]] || { echo 'Run as the non-root Mac proof owner.' >&2; exit 77; }
PD_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
PS_REPO=$(cd "$PD_DIR/../.." && pwd -P)
PS_MARKER_NAME=proof-services
PS_HOST_EXTRA_YAML=''
PS_CLEANUP_SERVICE_NAMES=()
source "$PS_REPO/tests/prove-services"
source "$PS_REPO/tests/prove-service-checks.bash"

pd_init() {
  local serve='' config
  if [[ $PD_CASE == C11.* ]]; then
    serve=' --serve'
    source "$PD_DIR/serve.bash"
  else
    source "$PD_DIR/launchd.bash"
  fi
  [[ ${1:-} == --config && -n ${2:-} && ( ( -z $serve && $# == 2 ) ||
     ( -n $serve && $# == 3 && ${3:-} == --serve ) ) ]] ||
    ps_die "usage: $0 --config /path/to/proof-host.yml$serve" 64
  config=$2
  [[ -f $config && ! -L $config && ${config##*/} == proof-host.yml ]] || ps_die 'use a dedicated proof-host.yml' 77
  "$PS_RUBY" -e '
    path = File.realpath(ARGV.fetch(0))
    abort "unsafe proof config" if path.match?(%r{\A/(Library/Underground|Users/ugagent)(/|$)}i) ||
      File.basename(path) != "proof-host.yml" || File.stat(path).nlink != 1
  ' "$config"
  ps_load_config "$config"
  "$PS_RUBY" -e '
    ARGV.each do |p|
      abort "unsafe account path" if File.realpath(p) != p || p.match?(%r{\A/(Library/Underground|Users/ugagent)(/|$)}i)
    end
  ' "$PS_FOLDER" "$PS_OWNER_HOME" "$PS_AGENT_HOME"
  trap 'ps_on_exit' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  ps_init "$@"
  ps_runtime_is_ours || ps_die 'cannot identify proof installation' 77
  PD_WORK=$PS_WORK/installed-guard/driver
  # A driver run starts with a fresh work folder; only the full services proof makes installed-guard.
  /bin/mkdir -m 700 "$PS_WORK/installed-guard" "$PD_WORK" || ps_die 'cannot make the driver work folder' 1
  ps_expect_eq '' "$(ps_owner_enabled_list)" 'initial enabled list'
  ps_check_applied_empty
  ps_ensure_owner_state_dir
}

pd_deliver() {
  ps_validate_services
  ps_commit_push "$PD_CASE proof fixture"
  ps_wait_status_ok "$PS_LAST_COMMIT"
  ps_expect_eq "$PS_LAST_COMMIT" "$(readlink "$PS_FOLDER/config/current")" 'delivered proof fixture'
}

pd_off() {
  ps_switch_capture --wait 20 off "$1"
  ps_expect_eq 0 "$PS_SWITCH_RC" "off $1: $PS_SWITCH_OUT"
}

pd_stopped() {
  local p
  p=$(ps_owner_plist "$1")
  ps_wait_unloaded owner "underground.svc.$1" 10 || ps_die "$1 remains loaded"
  [[ ! -e $p && ! -L $p ]] || ps_die "$1 plist remains"
  ps_expect_eq '' "$(ps_owner_enabled_list)" 'enabled after stop'
  ps_check_applied_empty
}

pd_finish() {
  ps_teardown || ps_die 'proof teardown failed'
  ps_proof_live_unchanged
  ps_expect_eq "$PS_STEP_CONFIG_HASH" "$(ps_hash_file "$PS_STEP_CONFIG")" 'input config unchanged'
  ps_work_is_ours || ps_die 'work ownership changed' 77
  # These harness outputs are not on ps_remove_work's allowlist.
  rm -f -- "$PS_WORK/proof-services-old.marker.sh" "$PS_WORK/withdraw-check.err" "$PS_WORK/withdraw-approve.log"
  ps_remove_work || ps_die 'proof work cleanup failed'
  PS_MAIN_OK=1
  printf 'PASS %s %s\n' "$PD_CASE" "$1"
}
