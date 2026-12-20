# shellcheck shell=bash

ap_setup() {
  ug_mktemp_dir
  AP=$UG_TMPDIR
  AP_TOOL=$UG_REPO_ROOT/tools/check-adapter-pins
  AP_UP=$AP/upstream
  AP_BASE=$AP/base.VERSIONS
  AP_NEW=$AP/new.VERSIONS
  AP_BIN=$AP/bin
  AP_HOME=$AP/home
  AP_TMP=$AP/tmp
  AP_OUT=$AP/out
  AP_ERR=$AP/err
  AP_CALLS=$AP/calls
  mkdir -p "$AP_UP" "$AP_BIN" "$AP_HOME" "$AP_TMP" || fail 'cannot make adapter pin fixtures'
  printf '%s\n' \
    'omp=19.4.10' \
    'node=22.23.5' >"$AP_BASE" || fail 'cannot write base VERSIONS'
  printf '%s\n' \
    'omp=19.5.0' \
    'node=22.23.5' >"$AP_NEW" || fail 'cannot write new VERSIONS'
  printf '#!/bin/bash\nprintf "%%s\\n" "$0" >>"%s"\n' "$AP_CALLS" >"$AP_BIN/omp" ||
    fail 'cannot write omp stub'
  chmod +x "$AP_BIN/omp" || fail 'cannot make omp stub executable'
}

ap_run() {
  ap_rc=0
  env -i PATH="$AP_BIN:/usr/bin:/bin" HOME="$AP_HOME" TMPDIR="$AP_TMP" LC_ALL=C \
    "$AP_TOOL" "$@" >"$AP_OUT" 2>"$AP_ERR" || ap_rc=$?
  ap_out=$(cat "$AP_OUT")
  ap_err=$(cat "$AP_ERR")
}

ap_omp_settings() {
  local dir=$1 backend_type=$2 unused_default=$3
  mkdir -p "$dir/packages/coding-agent/src/mnemopi" || fail 'cannot make omp fixture'
  cat >"$dir/packages/coding-agent/src/mnemopi/settings.ts" <<EOF
export const a = register({ id: "memory.backend", type: "$backend_type", values: ["off", "mnemopi"], default: "mnemopi" });
export const b = register({ id: "mnemopi.scoping", type: "enum", values: ["global"], default: "global" });
export const c = register({ id: "unused.omp", type: "boolean", default: $unused_default });
EOF
}

ap_build_changed() {
  ap_omp_settings "$AP_UP/omp/19.4.10" enum true
  ap_omp_settings "$AP_UP/omp/19.5.0" string false
}

t_23_3() {
  ap_setup
  ap_build_changed
  ap_run --versions "$AP_NEW" --base "$AP_BASE" --upstream-dir "$AP_UP"
  assert_eq 1 "$ap_rc" "a changed used key exits 1 ($ap_err)"
  assert_eq '' "$ap_err" 'the failure report stays on stdout'
  assert_contains 'FAIL omp 19.4.10 -> 19.5.0: used key memory.backend changed' "$ap_out" \
    'the compiled omp sample marks a changed setting used'
  assert_contains 'warn omp 19.4.10 -> 19.5.0: unused key unused.omp changed' "$ap_out" \
    'an unused omp setting is only a warning'
  [[ ! -e $AP_CALLS ]] || fail 'the script executed a harness binary'

  printf '%s\n' \
    'omp=19.4.11' \
    'node=22.23.5' >"$AP_NEW" || fail 'cannot rewrite new VERSIONS'
  ap_omp_settings "$AP_UP/omp/19.4.11" enum false
  ap_run --versions "$AP_NEW" --base "$AP_BASE" --upstream-dir "$AP_UP"
  assert_eq 0 "$ap_rc" "a warning-only bump exits 0 ($ap_err)"
  assert_contains 'warn omp 19.4.10 -> 19.4.11: unused key unused.omp changed' "$ap_out" \
    'the warning-only bump reports the unused key'
  [[ $ap_out != *FAIL* ]] || fail 'a warning-only bump printed FAIL'
  [[ ! -e $AP_CALLS ]] || fail 'the script executed a harness binary'

  mkdir -p "$AP/sample/harnesses/omp" || fail 'cannot make sample override'
  printf 'unused:\n  omp: true\n' >"$AP/sample/harnesses/omp/config.yml" || fail 'cannot write sample override'
  ap_run --versions "$AP_NEW" --base "$AP_BASE" --upstream-dir "$AP_UP" --sample-dir "$AP/sample"
  assert_eq 1 "$ap_rc" "a changed key in a compiled sample override exits 1 ($ap_err)"
  assert_contains 'FAIL omp 19.4.10 -> 19.4.11: used key unused.omp changed' "$ap_out" \
    'sample overrides are compiled into the adapter key set'
  [[ ! -e $AP_CALLS ]] || fail 'the script executed a harness binary'
}
