# shellcheck shell=bash

t_17_4() {
  local u base rc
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
  [[ -f $base/agent-home/.hermes/config.yaml ]] || fail 'ugv did not scaffold agent-home/.hermes/config.yaml'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || fail 'ugv down failed'
}
