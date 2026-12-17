# shellcheck shell=bash

t_17_4() {
  local u base rc calls tmpdir
  u=$UG_REPO_ROOT/.agents/skills/verify-underground/scripts/ugv
  ug_mktemp_dir
  base=$(cd "$UG_TMPDIR" && pwd -P)/ugv-smoke
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" up smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || true
    fail "ugv up exited $rc"
  fi
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" doctor smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || true
    fail "ugv doctor exited $rc"
  fi
  for f in omp pi agy hermes opencode claude browse herdr-core hc gh gh-app-token; do
    [[ -e $base/root/code/bin/$f ]] || fail "ugv did not install code/bin/$f"
  done
  [[ -x $base/root/code/agent-opencode ]] || fail 'ugv did not install code/agent-opencode'
  for f in omp pi agy hermes claude; do
    assert_eq "$base/root/code/agent-start" "$(readlink "$base/root/code/session-bin/$f")" \
      "code/session-bin/$f does not point at code/agent-start"
  done
  [[ -f $base/root/code/hermes/config.yaml ]] || fail 'ugv did not install code/hermes/config.yaml'
  [[ -x $base/root/code/hermes/guard.py ]] || fail 'ugv did not install executable code/hermes/guard.py'
  assert_contains "$base/root/code/hermes/guard.py" "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the hermes guard path'
  assert_contains 'host: 127.0.0.1' "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the managed hermes webapp host'
  assert_contains $'security:\n  allow_lazy_installs: false' "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the managed hermes lazy install policy'
  [[ $(cat "$base/root/code/hermes/config.yaml") != *UG_HERMES_HOST* ]] ||
    fail 'ugv rendered a runtime webapp host placeholder'
  [[ -x $base/root/code/agent-hermes ]] || fail 'ugv did not install executable code/agent-hermes'
  for f in ifconfig launchctl lsof ps; do
    assert_eq "$base/agent-stubs/$f" "$(readlink "$base/root/code/bin/$f")" \
      "code/bin/$f does not point at the agent stub"
  done
  [[ -f $base/agent-home/.hermes/config.yaml ]] || fail 'ugv did not scaffold agent-home/.hermes/config.yaml'

  ugv_smoke_agent() {
    local label=$1
    shift
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" agent smoke --label "$label" -- "$@" >/dev/null 2>&1 ||
      fail "ugv agent $label exited non-zero"
    T17_STEP=$(find "$UG_TMPDIR/evidence/smoke/steps" -maxdepth 1 -type d -name "*-$label" | head -n 1)
    [[ -n $T17_STEP ]] || fail "ugv did not capture the $label step"
  }

  ugv_smoke_agent hermes-address code/agent-hermes --address
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --address exits 0 in the stand-in'
  assert_eq 100.101.102.103 "$(cat "$T17_STEP/stdout.txt")" \
    'code/agent-hermes --address prints the stand-in tailnet address'

  ugv_smoke_agent hermes-password code/agent-hermes --password-set
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --password-set exits 0 with the fixture sign-in'

  ugv_smoke_agent hermes-gateway code/agent-hermes --once
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --once exits 0 in the stand-in'
  assert_contains 'starting http://100.101.102.103:9120' "$(cat "$T17_STEP/stdout.txt")" \
    'code/agent-hermes --once starts the gateway on the stand-in tailnet address'
  calls=$(UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" calls smoke hermes)
  assert_contains 'argv=gateway run --listen 100.101.102.103:9120 --external-supervisor' "$calls" \
    'code/agent-hermes --once runs the hermes gateway stub on the tailnet address'
  assert_contains "HOME=$base/agent-home" "$calls" 'the hermes gateway stub receives the agent home'
  assert_contains "HERMES_HOME=$base/agent-home/.hermes" "$calls" \
    'the hermes gateway stub receives HERMES_HOME'
  assert_contains "HERMES_MANAGED_DIR=$base/root/code/hermes" "$calls" \
    'the hermes gateway stub receives HERMES_MANAGED_DIR'
  assert_contains 'HERMES_SAFE_MODE=0' "$calls" 'the hermes gateway stub receives safe mode off'
  assert_contains 'HERMES_IGNORE_USER_CONFIG=0' "$calls" \
    'the hermes gateway stub receives the user config enabled'
  assert_contains 'HERMES_GATEWAY_EXTERNAL_SUPERVISOR=1' "$calls" \
    'the hermes gateway stub receives the external supervisor flag'

  ugv_smoke_agent hermes-extras code/bin/hermes --ug-check-extras
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-extras exits 0 when the modules are present'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-extras is silent when the modules are present'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-extras prints no stderr when the modules are present'

  tmpdir=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR) || fail 'cannot read the user temp dir'
  printf '4242 %s %s/root/hermes/1/venv/bin/hermes gateway run --listen 100.101.102.103:9120 --external-supervisor\n' \
    "$(id -un)" "$base" >"$base/fixtures/ps-axo"
  printf '%s/root/hermes/1/venv/bin/hermes gateway run --listen 100.101.102.103:9120 --external-supervisor HOME=%s TMPDIR=%s PATH=%s/agent-stubs:%s/root/code/session-bin:%s/root/code/bin:/usr/bin:/bin HERMES_HOME=%s/agent-home/.hermes HERMES_MANAGED_DIR=%s/root/code/hermes HERMES_SAFE_MODE=0 HERMES_IGNORE_USER_CONFIG=0\n' \
    "$base" "$base/agent-home" "$tmpdir" "$base" "$base" "$base" "$base" "$base" >"$base/fixtures/ps-eww"
  ugv_smoke_agent hermes-check code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 in the stand-in'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes prints nothing when the stand-in gateway is healthy'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check --harness hermes prints no stderr in the stand-in'

  printf 'anthropic\n' >"$base/fixtures/hermes-missing-modules" || fail 'cannot seed the missing hermes module'
  ugv_smoke_agent hermes-extras-missing code/bin/hermes --ug-check-extras
  assert_eq 1 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-extras exits nonzero when a module is missing'
  assert_eq anthropic "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-extras prints the missing module names to stdout'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-extras prints no stderr when a module is missing'
  ugv_smoke_agent hermes-check-modules code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with a missing hermes module'
  assert_eq 'the installed hermes is missing modules: anthropic; run host/bin/ug-agent-setup as the owner' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when the installed hermes misses anthropic'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check --harness hermes prints no stderr with a missing hermes module'
  mv "$base/fixtures/hermes-missing-modules" "$base/fixtures/hermes-missing-modules.away" ||
    fail 'cannot restore the hermes module fixture'

  cp "$base/agent-home/.hermes/config.yaml" "$UG_TMPDIR/hermes-config.keep" ||
    fail 'cannot keep the hermes config fixture'
  printf 'model:\n  default: opencode-go/deepseek-v4.1-flash\n' >"$base/agent-home/.hermes/config.yaml" ||
    fail 'cannot remove the hermes dashboard fixture'
  ugv_smoke_agent hermes-check-password code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with an unset gateway password'
  assert_eq 'the Hermes gateway password is missing; run hermes webapp password in a herdr-core terminal' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when the stand-in gateway password is missing'
  mv "$UG_TMPDIR/hermes-config.keep" "$base/agent-home/.hermes/config.yaml" ||
    fail 'cannot restore the hermes config fixture'

  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || fail 'ugv down failed'
}

t_17_6() {
  local u base rc out cfg
  u=$UG_REPO_ROOT/.agents/skills/verify-underground/scripts/ugv
  ug_mktemp_dir
  base=$(cd "$UG_TMPDIR" && pwd -P)/ugv-doctor-smoke
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" up doctor-smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail "ugv up exited $rc"
  fi
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" doctor doctor-smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail "ugv doctor exited $rc"
  fi
  cfg=$base/root/code/hermes/config.yaml
  grep -vx 'security:' "$cfg" | grep -vx '  allow_lazy_installs: false' >"$cfg.new" &&
    mv "$cfg.new" "$cfg" || {
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail 'cannot remove the managed hermes lazy install policy from the stand-in config'
  }
  rc=0
  out=$(UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" doctor doctor-smoke 2>&1) || rc=$?
  if ((rc == 0)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail 'ugv doctor did not fail without the managed hermes lazy install policy'
  fi
  assert_contains 'code/hermes/config.yaml does not set security.allow_lazy_installs to false' "$out" \
    'ugv doctor names the missing managed hermes lazy install policy'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || fail 'ugv down failed'
}
