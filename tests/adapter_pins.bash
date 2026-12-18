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
    'claude=2.1.332' \
    'opencode=2.5.1' \
    'node=22.23.5' >"$AP_BASE" || fail 'cannot write base VERSIONS'
  printf '%s\n' \
    'omp=19.5.0' \
    'claude=2.1.333' \
    'opencode=2.6.0' \
    'node=22.23.5' >"$AP_NEW" || fail 'cannot write new VERSIONS'
  local name
  for name in omp claude opencode; do
    printf '#!/bin/bash\nprintf "%%s\\n" "$0" >>"%s"\n' "$AP_CALLS" >"$AP_BIN/$name" ||
      fail 'cannot write harness stub'
    chmod +x "$AP_BIN/$name" || fail 'cannot make harness stub executable'
  done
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

ap_opencode_schema() {
  local dir=$1 keep_providers=$2 unused_type=$3
  mkdir -p "$dir/packages/schema/script" || fail 'cannot make opencode fixture'
  local providers='"providers":{"type":"object","additionalProperties":{"type":"object","properties":{"name":{"type":"string"},"settings":{"type":"object"},"models":{"type":"object"}}}},'
  [[ $keep_providers == yes ]] || providers=
  printf '{"$ref":"#/$defs/Config","$defs":{"Config":{"type":"object","properties":{"model":{"type":"string"},%s"unusedSchema":{"type":"%s"}}}}}\n' \
    "$providers" "$unused_type" >"$dir/packages/schema/script/config-v1.json"
}

ap_claude_examples() {
  local dir=$1 keep_allow=$2 unused_type=$3
  mkdir -p "$dir/examples/settings" || fail 'cannot make claude fixture'
  local allow='"allow":["Bash(ls:*)"],'
  [[ $keep_allow == yes ]] || allow=
  printf '{"permissions":{%s"deny":["Read(./.env)"]},"unusedClaude":{"x":%s}}\n' \
    "$allow" "$unused_type" >"$dir/examples/settings/settings-strict.json"
}

ap_build_changed() {
  ap_omp_settings "$AP_UP/omp/19.4.10" enum true
  ap_omp_settings "$AP_UP/omp/19.5.0" string false
  ap_opencode_schema "$AP_UP/opencode/2.5.1" yes boolean
  ap_opencode_schema "$AP_UP/opencode/2.6.0" no string
  ap_claude_examples "$AP_UP/claude/2.1.332" yes true
  ap_claude_examples "$AP_UP/claude/2.1.333" no '"text"'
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
  assert_contains 'FAIL opencode 2.5.1 -> 2.6.0: used key providers removed' "$ap_out" \
    'the opencode schema diff marks providers used'
  assert_contains 'warn opencode 2.5.1 -> 2.6.0: unused key unusedSchema changed' "$ap_out" \
    'an unused opencode schema key is only a warning'
  assert_contains 'FAIL claude 2.1.332 -> 2.1.333: used key permissions.allow removed' "$ap_out" \
    'the compiled claude sample marks a removed example key used'
  assert_contains 'warn claude 2.1.332 -> 2.1.333: unused key unusedClaude.x changed' "$ap_out" \
    'an unused claude example key is only a warning'
  [[ ! -e $AP_CALLS ]] || fail 'the script executed a harness binary'

  printf '%s\n' \
    'omp=19.4.11' \
    'claude=2.1.332' \
    'opencode=2.5.1' \
    'node=22.23.5' >"$AP_NEW" || fail 'cannot rewrite new VERSIONS'
  ap_omp_settings "$AP_UP/omp/19.4.11" enum false
  ap_run --versions "$AP_NEW" --base "$AP_BASE" --upstream-dir "$AP_UP"
  assert_eq 0 "$ap_rc" "a warning-only bump exits 0 ($ap_err)"
  assert_contains 'warn omp 19.4.10 -> 19.4.11: unused key unused.omp changed' "$ap_out" \
    'the warning-only bump reports the unused key'
  assert_contains 'unchanged claude 2.1.332' "$ap_out" 'an unchanged claude pin is skipped'
  assert_contains 'unchanged opencode 2.5.1' "$ap_out" 'an unchanged opencode pin is skipped'
  [[ $ap_out != *FAIL* ]] || fail 'a warning-only bump printed FAIL'
  [[ ! -e $AP_CALLS ]] || fail 'the script executed a harness binary'

  mkdir -p "$AP/sample/harnesses/claude" || fail 'cannot make sample override'
  printf '%s\n' '{"unusedClaude":{"x":true}}' >"$AP/sample/harnesses/claude/settings.json" ||
    fail 'cannot write sample override'
  ap_claude_examples "$AP_UP/claude/2.1.334" no '"text"'
  printf '%s\n' \
    'omp=19.4.10' \
    'claude=2.1.334' \
    'opencode=2.5.1' >"$AP_NEW" || fail 'cannot rewrite new VERSIONS'
  ap_run --versions "$AP_NEW" --base "$AP_BASE" --upstream-dir "$AP_UP" --sample-dir "$AP/sample"
  assert_eq 1 "$ap_rc" "a changed key in a compiled sample override exits 1 ($ap_err)"
  assert_contains 'FAIL claude 2.1.332 -> 2.1.334: used key unusedClaude.x changed' "$ap_out" \
    'sample overrides are compiled into the adapter key set'
  [[ ! -e $AP_CALLS ]] || fail 'the script executed a harness binary'
}
