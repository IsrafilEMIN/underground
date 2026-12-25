# shellcheck shell=bash

ug_setup_tests() {
  local src=$1 root=$2 data=$3 mode=$4 base work temp tool path refused='' name ids installed='nothing is installed yet' rc=0
  if [[ -d $root/status ]]; then
    base=$root/status/setup-tests
  else
    base=$(ug_fact shared)/underground-setup-tests || ug_stop ug-setup settings 'host/facts has no shared folder; nothing was installed or restarted'
  fi
  [[ ! -L $base && ( ! -e $base || -O $base ) ]] || ug_stop ug-setup refused "$base belongs to another user or is a link; delete it, then run host/bin/ug-setup again; nothing was installed or restarted"
  [[ ! -r $data/services/VERSIONS ]] || installed="the installed version (omp $(ug_pin "$data/services/VERSIONS" omp)) is unchanged and keeps running"
  work=$(mktemp -d) || ug_stop ug-setup crashed 'cannot make a temp folder for the Mac tests; nothing was installed or restarted'
  cleanup+=("$work")
  mkdir "$work/home" "$work/tmp" "$work/bin"
  for tool in sudo launchctl pfctl dscl dseditgroup; do
    printf '#!/bin/sh\necho "a test called the real %s" >&2\nexit 70\n' "$tool" >"$work/bin/$tool"
    chmod 755 "$work/bin/$tool"
    path=$(command -v "$tool") || continue
    refused+=" (literal \"$path\")"
  done
  temp=$(cd "${work%/*}" && pwd -P)
  sandbox-exec -p "(version 1) (allow default) (deny process-exec$refused)
    (deny file-write*) (allow file-write* (subpath \"$temp\") (subpath \"/private/tmp\") (subpath \"/dev\") (subpath \"$base\"))" \
    env -i HOME="$work/home" TMPDIR="$work/tmp" PATH="$work/bin:/usr/bin:/bin:/usr/sbin:/sbin" PYTHONDONTWRITEBYTECODE=1 \
    /bin/bash "$src/tests/ci" "$mode" "$base" >"$work/out" 2>&1 || rc=$?
  tests_run=$(sed -n 's/^results: //p' "$work/out")
  if [[ ! -d $tests_run ]]; then
    sed -n '1,20p' "$work/out" >&2
    ug_stop ug-setup crashed "the Mac tests left no run folder; nothing was installed or restarted; $installed"
  fi
  chmod -R a+rX "$base" || ug_say warn "mac tests" "the agent cannot read $base"
  if ((rc)); then
    name=$(ug_exit_name "$rc") || name=crashed
    ids=$(sed -n 's/^[a-z][a-z]* \([0-9][0-9.]*\)$/\1/p' "$tests_run/failures" "$tests_run/errors" | tr '\n' ' ')
    ug_stop ug-setup "$name" "the Mac tests of the new version did not pass (tests: ${ids:-none named}); nothing was installed or restarted, and $installed. Tell the agent \"ug-setup failed\": it can read $tests_run. Only if a test itself is wrong, run host/bin/ug-setup --skip-tests"
  fi
}
