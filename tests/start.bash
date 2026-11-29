# shellcheck shell=bash

start_fixture() {
  ug_mktemp_dir
  st_home=$UG_TMPDIR/home
  st_root=$UG_TMPDIR/root
  st_log='read ~/.local/share/underground/backup/backup.log in the owner account'
  mkdir -p "$st_home" "$st_root/code/bin" "$st_root/status" || fail 'cannot make the fixture dirs'
  printf 'gateway-secret\n' >"$st_root/gateway-token"
  : >"$st_root/code/ug-notices.ts"
  render "$UG_REPO_ROOT/host/agent/agent-start" "$st_root/code/agent-start" \
    AGENT_HOME="$st_home" ROOT="$st_root" USAGE_BROKER_PORT=9 OWNER_DATA=.local/share/underground
  render "$UG_REPO_ROOT/host/agent/agent-env" "$st_root/code/agent-env" \
    AGENT_HOME="$st_home" ROOT="$st_root" USAGE_BROKER_PORT=9
  printf '#!/bin/bash\nprintf %%s "${UG_NOTICES-<unset>}" >%q\n' "$UG_TMPDIR/notices" >"$st_root/code/omp-stub"
  chmod +x "$st_root/code/omp-stub"
  ln -s "$st_root/code/omp-stub" "$st_root/code/bin/omp"
}

st_backup_age() {
  printf '%s\n' $(($(date +%s) - $1)) >"$st_root/status/backup-last" || fail 'cannot write status/backup-last'
}

run_start_notices() {
  rm -f "$UG_TMPDIR/notices"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" /bin/bash "$st_root/code/agent-start") >"$UG_TMPDIR/start.out" 2>&1 ||
    fail "agent-start exited non-zero: $(cat "$UG_TMPDIR/start.out")"
  st_notices=$(cat "$UG_TMPDIR/notices" 2>/dev/null) || fail 'agent-start did not call omp'
}

t_5_1() {
  start_fixture
  run_start_notices
  assert_eq "no good backup yet; $st_log" "$st_notices" 'no status/backup-last warns that there is no good backup'
  printf 'garbage\n' >"$st_root/status/backup-last"
  run_start_notices
  assert_eq "no good backup yet; $st_log" "$st_notices" 'a status/backup-last that is not a time warns that there is no good backup'
}

t_5_2() {
  start_fixture
  st_backup_age $((3 * 86400 + 60))
  run_start_notices
  assert_eq "the last good backup is 3 days old; $st_log" "$st_notices" 'a 3-day-old status/backup-last warns with its age'
}

t_5_3() {
  start_fixture
  st_backup_age 3600
  run_start_notices
  assert_eq '' "$st_notices" 'an hour-old status/backup-last gives no notice'
  st_backup_age $((2 * 86400 - 60))
  run_start_notices
  assert_eq '' "$st_notices" 'a status/backup-last just under 2 days old gives no notice'
}

pi_start_fixture() {
  start_fixture
  chmod +x "$st_root/code/agent-start"
  mkdir -p "$st_root/code/session-bin"
  ln -s "$st_root/code/agent-start" "$st_root/code/session-bin/pi"
  cat >"$st_root/code/pi-stub" <<EOF
#!/bin/bash
if [[ \$1 == update ]]; then
  printf '%s\n' "\$*" >>'$UG_TMPDIR/pi-update.calls'
  pwd >'$UG_TMPDIR/pi-update.cwd'
  rc=\$(cat '$UG_TMPDIR/pi-update.rc' 2>/dev/null || echo 0)
  if ((rc != 0)); then printf 'network down\n'; fi
  exit "\$rc"
fi
printf '%s\n' "\$*" >'$UG_TMPDIR/pi.args'
printf '%s' "\${UG_NOTICES-<unset>}" >'$UG_TMPDIR/pi.notices'
EOF
  chmod +x "$st_root/code/pi-stub"
  ln -s "$st_root/code/pi-stub" "$st_root/code/bin/pi"
  st_backup_age 3600
}

run_pi_start() {
  rm -f "$UG_TMPDIR/pi.args" "$UG_TMPDIR/pi.notices"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/pi" "$@") >"$UG_TMPDIR/pi.out" 2>&1 ||
    fail "session-bin/pi exited non-zero: $(cat "$UG_TMPDIR/pi.out")"
}

t_5_4() {
  pi_start_fixture
  run_pi_start --model anthropic/claude-opus-5-5
  assert_eq "--extension $st_root/code/ug-notices.ts --model anthropic/claude-opus-5-5" "$(cat "$UG_TMPDIR/pi.args")" \
    'session-bin/pi passes --extension ug-notices.ts and user args to pinned pi'
  assert_eq '' "$(cat "$UG_TMPDIR/pi.notices")" 'session-bin/pi sets UG_NOTICES'
  [[ -d $st_home/.pi/agent ]] || fail 'session-bin/pi creates ~/.pi/agent'

  run_pi_start list
  assert_eq 'list' "$(cat "$UG_TMPDIR/pi.args")" 'session-bin/pi passes subcommands through without --extension'
  run_pi_start --version
  assert_eq '--version' "$(cat "$UG_TMPDIR/pi.args")" 'session-bin/pi passes --version through without --extension'
}

t_5_5() {
  local i
  pi_start_fixture
  mkdir -p "$st_home/.pi/agent"
  printf '{"packages":["git:github.com/acme/arkan"]}\n' >"$st_home/.pi/agent/settings.json"

  # -p must not trigger background package update.
  run_pi_start -p 'Reply with: ok'
  sleep 0.2
  [[ ! -e $UG_TMPDIR/pi-update.calls ]] || fail 'pi -p must not trigger background package update'

  # Interactive start triggers one async update from /.
  run_pi_start
  for ((i = 0; i < 60; i++)); do
    [[ -f $st_home/.pi/agent/.ug-pkg-update.status ]] && break
    sleep 0.05
  done
  assert_eq 'update --extensions --no-approve' "$(cat "$UG_TMPDIR/pi-update.calls" 2>/dev/null)" \
    'session-bin/pi triggers pi update --extensions --no-approve asynchronously'
  assert_eq '/' "$(cat "$UG_TMPDIR/pi-update.cwd" 2>/dev/null)" 'background package update runs from /'

  # Second start within cooldown skips update.
  rm -f "$UG_TMPDIR/pi-update.calls"
  run_pi_start
  sleep 0.2
  [[ ! -e $UG_TMPDIR/pi-update.calls ]] || fail 'second pi start inside cooldown should not re-run update'

  # Failed update surfaces as a startup notice on the next session.
  printf '0\n' >"$st_home/.pi/agent/.ug-pkg-update.last"
  rm -f "$st_home/.pi/agent/.ug-pkg-update.status"
  printf '1\n' >"$UG_TMPDIR/pi-update.rc"
  run_pi_start
  for ((i = 0; i < 60; i++)); do
    [[ -f $st_home/.pi/agent/.ug-pkg-update.status ]] && break
    sleep 0.05
  done
  run_pi_start
  assert_contains 'the last background pi package update failed: network down' "$(cat "$UG_TMPDIR/pi.notices")" \
    'a failed background package update becomes a startup notice on the next session'
}
