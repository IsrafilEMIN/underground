# shellcheck shell=bash

tern_setup() {
  ug_mktemp_dir
  TG_ROOT=$UG_TMPDIR/root
  TG_CODE=$TG_ROOT/code
  TG_STUBS=$UG_TMPDIR/stubs
  TG_HOME=$UG_TMPDIR/home
  mkdir -p "$TG_CODE/bin" "$TG_STUBS" "$TG_HOME" || fail 'cannot make the Tern test tree'
  cp "$UG_REPO_ROOT/host/agent/agent-tern-guard" "$TG_CODE/bin/" || fail 'cannot copy the Tern guard'
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$TG_CODE/bin/" || fail 'cannot copy agent-check'
  sed "s|^agent_user=.*|agent_user=$(id -un)|" "$UG_REPO_ROOT/host/facts" >"$TG_CODE/facts" || fail 'cannot copy the facts'
  : >"$UG_TMPDIR/requirements" || fail 'cannot write the requirements'
}

tern_stub() {
  printf '#!/bin/bash\n%s\n' "$2" >"$TG_STUBS/$1" && chmod +x "$TG_STUBS/$1" || fail "cannot write the $1 stub"
}

tern_run() {
  local command=$1
  shift
  tg_rc=0
  env -i HOME="$TG_HOME" PATH="$TG_STUBS:/usr/bin:/bin" "$command" "$@" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || tg_rc=$?
  tg_out=$(cat "$UG_TMPDIR/out")
  tg_err=$(cat "$UG_TMPDIR/err")
}

tern_jobs_stub() {
  tern_stub launchctl "case \$* in
  'print system') printf '\\t   123      - \\tso.stencil.tern.remote\\n\\t   124      - \\tcom.apple.foo\\n' ;;
  'print gui/501') printf '\\t   125      - \\tso.stencil.tern.agent\\n' ;;
  'bootout '*) printf '%s\\n' \"\$*\" >>'$UG_TMPDIR/bootouts' ;;
  *) exit 113 ;;
esac"
}

tern_ps_stub() {
  tern_stub ps "printf ' %s kutluk %s\\n' '$1' '$2'"
}

t_15_1() {
  local conf
  ug_mktemp_dir
  conf=$UG_TMPDIR/pf.conf
  render "$UG_REPO_ROOT/host/agent/agent-pf.conf" "$conf" ROOT=/Library/Underground
  assert_contains 'block return in quick proto udp from any to any port { 8376, 18376 }' "$(cat "$conf")" \
    'the pf file always drops UDP to the retired Tern ports'
  assert_contains 'block return in quick proto tcp from any to any port { 8376, 18376 }' "$(cat "$conf")" \
    'the pf file always drops TCP to the retired Tern ports'
  assert_contains 'block return out quick proto udp from any to any port { 8376, 18376 }' "$(cat "$conf")" \
    'the pf file always stops Tern clients leaving on UDP'
  assert_contains 'block return out quick proto tcp from any to any port { 8376, 18376 }' "$(cat "$conf")" \
    'the pf file always stops Tern clients leaving on TCP'
  if grep -qx 'tern=.*' "$UG_REPO_ROOT/host/facts"; then fail 'host/facts must not carry a tern flag'; fi
  if [[ -e $UG_REPO_ROOT/host/lib/tern.bash || -e $UG_REPO_ROOT/host/agent/agent-pf-tern.conf ]]; then
    fail 'the Tern flag code must be gone'
  fi
  assert_contains 'agent-tern-guard' "$(cat "$UG_REPO_ROOT/host/agent/agent-pf-load")" \
    'the root pf job enforces the Tern guard too'
  assert_eq 0 "$(grep -c '^com\.underground\.agent-tern-guard|' "$UG_REPO_ROOT/host/services")" \
    'the Tern guard adds no extra launchd job'
}

t_15_2() {
  tern_setup
  tern_jobs_stub
  tern_stub dscl "printf 'kutluk 501\\nagentuser 502\\n'"
  tern_ps_stub 123 '/Applications/Tern.app/Contents/MacOS/tern remote serve --listen 0.0.0.0:9999'
  tern_stub lsof "printf 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME\\ntern 123 kutluk 3u IPv4 0x1 0t0 UDP *:8376\\nssh 999 kutluk 4u IPv4 0x2 0t0 TCP *:22 (LISTEN)\\n'"
  tern_run "$TG_CODE/bin/agent-tern-guard" --check --all-users
  assert_eq 0 "$tg_rc" "the Tern check exits 0 ($tg_err)"
  assert_contains 'launchd job system/so.stencil.tern.remote is loaded' "$tg_out" \
    'the Tern check names a system launchd job'
  assert_contains 'launchd job gui/501/so.stencil.tern.agent is loaded' "$tg_out" \
    'the Tern check names a user launchd job'
  assert_contains 'a Tern process is running as kutluk (pid 123)' "$tg_out" \
    'the Tern check names a running Tern process'
  assert_contains 'a listener on *:8376 (pid 123, tern) is open' "$tg_out" \
    'the Tern check names a listener on the default port'
  [[ $tg_out != *'ssh 999'* ]] || fail 'the Tern check reports a listener that is not Tern'
}

t_15_3() {
  local pid
  tern_setup
  tern_jobs_stub
  sleep 60 &
  pid=$!
  tern_ps_stub "$pid" '/Applications/Tern.app/Contents/MacOS/tern remote serve'
  tern_run "$TG_CODE/bin/agent-tern-guard"
  assert_eq 0 "$tg_rc" "the Tern guard exits 0 ($tg_err)"
  if kill -0 "$pid" 2>/dev/null && [[ $(/bin/ps -p "$pid" -o stat=) != Z* ]]; then fail 'the Tern guard left a Tern process running'; fi
  wait "$pid" 2>/dev/null || true
  assert_contains 'bootout system/so.stencil.tern.remote' "$(cat "$UG_TMPDIR/bootouts")" \
    'the Tern guard boots out a system Tern job'
}

t_15_4() {
  tern_setup
  tern_jobs_stub
  tern_ps_stub 123 '/Applications/Tern.app/Contents/MacOS/tern remote serve'
  tern_run "$TG_CODE/bin/agent-check" "$UG_TMPDIR/requirements"
  assert_eq 0 "$tg_rc" "agent-check exits 0 with Tern running ($tg_err)"
  assert_contains 'a Tern process is running as kutluk (pid 123)' "$tg_out" \
    'agent-check reports a running Tern process'
  if grep -q 'tern=' "$TG_CODE/facts"; then fail 'agent-check must not need a tern flag'; fi
}
