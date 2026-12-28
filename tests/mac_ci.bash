# shellcheck shell=bash

mc_fixture() {
  ug_mktemp_dir
  MC_REPO=$UG_TMPDIR/repo
  MC_STATE=$UG_TMPDIR/state
  MC_BIN=$UG_TMPDIR/bin
  MC_CALLS=$UG_TMPDIR/calls
  MC_GH_OUT=$UG_TMPDIR/gh_prs.json
  MC_LATEST=$UG_TMPDIR/latest_sha
  mkdir -p "$MC_REPO" "$MC_STATE/work" "$MC_BIN" || fail 'cannot make mac-ci fixture'
  git -C "$MC_REPO" init -q -b main || fail 'cannot init fixture repo'
  : >"$MC_CALLS"
  printf '[]\n' >"$MC_GH_OUT"
  : >"$MC_LATEST"

  cat >"$MC_BIN/gh" <<EOF
#!/bin/bash
printf 'gh %s\n' "\$*" >>"$MC_CALLS"
case "\$1 \$2" in
  'pr list')
    cat "$MC_GH_OUT"
    ;;
  'pr view')
    cat "$MC_LATEST"
    ;;
  'api -X')
    exit 0
    ;;
esac
EOF
  cat >"$MC_BIN/run-pr" <<EOF
#!/bin/bash
printf 'run %s\n' "\$*" >>"$MC_CALLS"
exit 0
EOF
  chmod +x "$MC_BIN/gh" "$MC_BIN/run-pr"
}

mc_run() {
  mc_rc=0
  mc_out=$(env PATH="$MC_BIN:/usr/bin:/bin" \
    UG_MAC_CI_REPO="$MC_REPO" \
    UG_MAC_CI_STATE="$MC_STATE" \
    UG_MAC_CI_CMD="$MC_BIN/run-pr" \
    UG_MAC_CI_TIMEOUT=10 \
    /bin/bash "$UG_REPO_ROOT/host/agent/agent-mac-ci" 2>&1) || mc_rc=$?
}

mc_commit() {
  git -C "$1" add -A && git -C "$1" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "$2" ||
    fail "cannot commit $2"
}

mc_runner() {
  mkdir -p "$MC_REPO/tests"
  printf '#!/bin/bash\nprintf "%s %%s\\n" "$1" >>"%s"\n' "$1" "$MC_CALLS" >"$MC_REPO/tests/mac-pr"
  chmod +x "$MC_REPO/tests/mac-pr"
  mc_commit "$MC_REPO" "$1"
}

mc_open_pr() {
  printf '[{"number":%s,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"%s"}]\n' "$1" "$2" >"$MC_GH_OUT"
  printf '%s\n' "$2" >"$MC_LATEST"
}

mc_run_own_clone() {
  mc_rc=0
  mc_out=$(env -u UG_MAC_CI_REPO -u UG_MAC_CI_CMD PATH="$MC_BIN:/usr/bin:/bin" UG_MAC_CI_STATE="$MC_STATE" \
    /bin/bash "$UG_REPO_ROOT/host/agent/agent-mac-ci" 2>&1) || mc_rc=$?
}

t_27_1() {
  mc_fixture
  printf '[{"number":10,"isCrossRepository":true,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"aaa111"}]\n' >"$MC_GH_OUT"
  mc_run
  assert_eq 0 "$mc_rc" "fork PR poll exits cleanly ($mc_out)"
  assert_contains 'refusing fork PR #10' "$mc_out" 'fork PR is refused with a log line'
  [[ $(cat "$MC_CALLS") != *'run 10'* ]] || fail 'fork PR must never execute'

  printf '[{"number":11,"isCrossRepository":false,"headRepositoryOwner":{"login":"attacker"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"bbb222"}]\n' >"$MC_GH_OUT"
  mc_run
  assert_contains 'refusing fork PR #11' "$mc_out" 'wrong head owner is refused'
  [[ $(cat "$MC_CALLS") != *'run 11'* ]] || fail 'wrong head owner PR must never execute'
}

t_27_2() {
  mc_fixture
  printf '[{"number":20,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"stranger"},"isDraft":false,"headRefOid":"ccc333"}]\n' >"$MC_GH_OUT"
  mc_run
  assert_contains 'refusing PR #20 from non-allowlisted author stranger' "$mc_out" 'stranger author is refused'
  [[ $(cat "$MC_CALLS") != *'run 20'* ]] || fail 'non-allowlisted author PR must never execute'

  printf '[{"number":21,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"app/underground-broker"},"isDraft":false,"headRefOid":"ddd444"}]\n' >"$MC_GH_OUT"
  printf 'ddd444\n' >"$MC_LATEST"
  mc_run
  assert_contains 'run 21' "$(cat "$MC_CALLS")" 'allowlisted app/underground-broker bot PR runs'
}

t_27_3() {
  mc_fixture
  printf '[{"number":30,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":true,"headRefOid":"eee555"}]\n' >"$MC_GH_OUT"
  mc_run
  assert_contains 'ignoring draft PR #30' "$mc_out" 'draft PR is ignored'
  [[ $(cat "$MC_CALLS") != *'run 30'* ]] || fail 'draft PR must not execute'
}

t_27_4() {
  mc_fixture
  printf '[{"number":40,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"oldsha"}]\n' >"$MC_GH_OUT"
  printf 'newsha\n' >"$MC_LATEST"
  mc_run
  assert_contains 'skipping stale SHA oldsha for PR #40 (now newsha)' "$mc_out" 'stale SHA is skipped'
  [[ $(cat "$MC_CALLS") != *'run 40'* ]] || fail 'stale SHA must not execute'
}

t_27_5() {
  mc_fixture
  printf '[{"number":50,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"same50"}]\n' >"$MC_GH_OUT"
  printf 'same50\n' >"$MC_LATEST"
  mc_run
  mc_run
  assert_eq 1 "$(grep -c '^run 50$' "$MC_CALLS" || true)" 'already-tested SHA runs only once'
}

t_27_6() {
  mc_fixture
  mkdir -p "$MC_STATE/lock"
  printf '999999\n' >"$MC_STATE/lock/pid"
  printf '999999 60 deadsha\n' >"$MC_STATE/pending"
  mc_run
  assert_eq 0 "$mc_rc" "dead-PID pending run recovers cleanly ($mc_out)"
  assert_contains 'recovering stale pending run for PR #60 (deadsha)' "$mc_out" 'logs recovery'
  assert_contains 'state=error' "$(cat "$MC_CALLS")" 'posts error status for dead run'
  [[ $(cat "$MC_CALLS") != *'state=success'* ]] || fail 'never posts success for dead run'
  [[ ! -e $MC_STATE/pending && ! -d $MC_STATE/lock ]] || fail 'clears stale pending and lock'
}

t_27_7() {
  mc_fixture
  mkdir -p "$MC_STATE/lock"
  printf '%s\n' "$$" >"$MC_STATE/lock/pid"
  mc_run
  assert_eq 75 "$mc_rc" "concurrent poll is refused with busy exit 75 ($mc_out)"
  assert_contains 'another poll is already running' "$mc_out" 'logs busy lock'
}

t_27_8() {
  mc_fixture
  local wt
  git -C "$MC_REPO" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m init || fail 'cannot commit fixture'
  wt=$(mktemp -d "$MC_STATE/work/underground-mac-pr.XXXXXX")
  git -C "$MC_REPO" worktree add --quiet --detach "$wt" HEAD || fail 'cannot add real orphan worktree'
  mc_run
  assert_eq 0 "$mc_rc" "orphan reap poll succeeds ($mc_out)"
  assert_contains 'reaped orphaned worktree' "$mc_out" 'logs orphan reap'
  [[ ! -e $wt ]] || fail 'real mac-pr orphan worktree directory was not removed'
  [[ -z $(git -C "$MC_REPO" worktree list --porcelain | grep "$wt" || true) ]] || fail 'git worktree metadata was not pruned'
}

t_27_9() {
  mc_fixture
  local child_pid_file=$UG_TMPDIR/child_pid tmpdir_file=$UG_TMPDIR/seen_tmpdir child_pid
  cat >"$MC_BIN/run-pr" <<EOF
#!/bin/bash
printf '%s\n' "\$TMPDIR" >"$tmpdir_file"
sleep 300 </dev/null >/dev/null 2>&1 &
printf '%s\n' "\$!" >"$child_pid_file"
wait
EOF
  chmod +x "$MC_BIN/run-pr"
  printf '[{"number":90,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"hang90"}]\n' >"$MC_GH_OUT"
  printf 'hang90\n' >"$MC_LATEST"
  mc_rc=0
  mc_out=$(env PATH="$MC_BIN:/usr/bin:/bin" \
    UG_MAC_CI_REPO="$MC_REPO" \
    UG_MAC_CI_STATE="$MC_STATE" \
    UG_MAC_CI_CMD="$MC_BIN/run-pr" \
    UG_MAC_CI_TIMEOUT=1 \
    /bin/bash "$UG_REPO_ROOT/host/agent/agent-mac-ci" 2>&1) || mc_rc=$?
  assert_eq "$MC_STATE/work" "$(cat "$tmpdir_file")" 'child runs with TMPDIR set to state/work'
  assert_contains 'timeout after 1s on PR #90' "$mc_out" 'logs timeout'
  assert_contains 'state=error' "$(cat "$MC_CALLS")" 'posts error status on timeout'
  child_pid=$(cat "$child_pid_file" 2>/dev/null || true)
  [[ -n $child_pid ]] || fail 'child sleeper did not start'
  ! kill -0 "$child_pid" 2>/dev/null || { kill -KILL "$child_pid" 2>/dev/null || true; fail 'timeout left grandchild process alive'; }
}

t_27_10() {
  local row out
  ug_mktemp_dir
  row=$(grep '^com\.underground\.mac-ci|' "$UG_REPO_ROOT/host/services") || fail 'host/services has no mac-ci row'
  assert_eq 'com.underground.mac-ci|mac ci|daemon|agent_user|host/agent/com.underground.mac-ci.plist|launchd|@ROOT@/logs/mac-ci.log|@ROOT@/code/agent-mac-ci' \
    "$row" 'mac-ci is registered as a LaunchDaemon running as agent_user'
  assert_contains '"$src/host/agent/agent-mac-ci" "$code.new/"' "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" \
    'ug-agent-setup installs agent-mac-ci into the rebuilt code directory'
  out=$UG_TMPDIR/com.underground.mac-ci.plist
  render "$UG_REPO_ROOT/host/agent/com.underground.mac-ci.plist" "$out" ROOT=/Library/Underground AGENT_USER=ugagent AGENT_HOME=/Users/ugagent
  assert_contains '<string>com.underground.mac-ci</string>' "$(cat "$out")" 'plist has mac-ci label'
  assert_contains '<string>ugagent</string>' "$(cat "$out")" 'plist runs as agent user'
  assert_contains '<string>/Library/Underground/code/agent-mac-ci</string>' "$(cat "$out")" 'plist runs installed agent-mac-ci'
  assert_contains '<string>/Library/Underground/logs/mac-ci.log</string>' "$(cat "$out")" 'plist logs to root logs dir'
  assert_contains '<key>UG_MAC_CI_TIMEOUT</key>
    <string>1800</string>' "$(cat "$out")" 'plist sets the mac-ci timeout to 1800'
}

t_27_11() {
  mc_fixture
  printf '[{"number":95,"isCrossRepository":false,"headRepositoryOwner":{"login":"IsrafilEMIN"},"author":{"login":"IsrafilEMIN"},"isDraft":false,"headRefOid":"sha95"}]\n' >"$MC_GH_OUT"
  printf 'sha95\n' >"$MC_LATEST"
  mc_rc=0
  mc_out=$(env PATH="$MC_BIN:/usr/bin:/bin" \
    UG_MAC_CI_REPO="$MC_REPO" \
    UG_MAC_CI_STATE="$MC_STATE" \
    UG_MAC_CI_CMD="$UG_TMPDIR/no-such-runner" \
    /bin/bash "$UG_REPO_ROOT/host/agent/agent-mac-ci" 2>&1) || mc_rc=$?
  assert_eq 78 "$mc_rc" "missing runner exits 78 ($mc_out)"
  assert_contains 'is missing or not executable; refusing to run PR #95' "$mc_out" 'logs missing runner clearly'
  [[ ! -s $MC_STATE/tested ]] || fail 'missing runner must never record PR as tested'
}

t_27_12() {
  mc_fixture
  local fake_root=$UG_TMPDIR/root fake_home=$UG_TMPDIR/home fake_state
  fake_state=$fake_home/.local/state/underground/mac-ci
  mkdir -p "$fake_root/code" "$fake_state"
  mc_commit "$MC_REPO" 'no runner'
  git clone -q "$MC_REPO" "$fake_state/repo" || fail 'cannot clone fixture'
  mc_open_pr 96 sha96
  cp "$UG_REPO_ROOT/host/agent/agent-mac-ci" "$fake_root/code/agent-mac-ci"
  chmod 555 "$fake_root/code/agent-mac-ci"
  mc_rc=0
  mc_out=$(env HOME="$fake_home" PATH="$MC_BIN:/usr/bin:/bin" \
    /bin/bash "$fake_root/code/agent-mac-ci" 2>&1) || mc_rc=$?
  assert_eq 78 "$mc_rc" "installed layout without mac-pr fails cleanly ($mc_out)"
  assert_contains "$fake_state/repo/tests/mac-pr is missing or not executable" "$mc_out" \
    'installed layout defaults to state/repo/tests/mac-pr, never /Library/tests/mac-pr'
  [[ $mc_out != *'/Library/tests/mac-pr'* ]] || fail 'must not resolve runner relative to /Library/Underground/code'
  [[ ! -s $fake_state/tested ]] || fail 'must not record tested when runner is missing'
}

t_27_13() {
  mc_fixture
  mc_runner old-runner
  git clone -q "$MC_REPO" "$MC_STATE/repo" || fail 'cannot clone fixture'
  mc_runner new-runner
  mc_open_pr 97 sha97
  mc_run_own_clone
  assert_eq 0 "$mc_rc" "poll with a changed main succeeds ($mc_out)"
  assert_contains 'new-runner 97' "$(cat "$MC_CALLS")" 'the runner from the current main is used'
  [[ $(cat "$MC_CALLS") != *old-runner* ]] || fail 'the runner of the first clone was used'
}

t_27_14() {
  mc_fixture
  mc_runner stale-runner
  git clone -q "$MC_REPO" "$MC_STATE/repo" || fail 'cannot clone fixture'
  git -C "$MC_STATE/repo" remote set-url origin "$UG_TMPDIR/gone"
  mc_open_pr 98 sha98
  mc_run_own_clone
  assert_eq 1 "$mc_rc" "failed refresh stops the poll ($mc_out)"
  assert_contains 'cannot refresh' "$mc_out" 'failed refresh is logged'
  [[ $(cat "$MC_CALLS") != *stale-runner* ]] || fail 'a stale runner was used after a failed refresh'
  [[ ! -s $MC_STATE/tested ]] || fail 'a failed refresh recorded the PR as tested'
  printf '1 0\n' >"$MC_STATE/backoff"
  mc_run_own_clone
  assert_contains 'backoff 120 s after error #2' "$mc_out" 'repeated refresh failures wait longer'
}

t_27_15() {
  mc_fixture
  local origin=$UG_TMPDIR/origin clone=$UG_TMPDIR/clone work=$UG_TMPDIR/work rc=0 out
  mkdir -p "$origin/tests" "$work"
  git -C "$origin" init -q -b main || fail 'cannot init origin'
  cp "$UG_REPO_ROOT/tests/mac-pr" "$origin/tests/mac-pr"
  printf '#!/bin/bash\nprintf "ci %%s\\n" "$1" >>"%s"\n' "$MC_CALLS" >"$origin/tests/ci"
  mc_commit "$origin" head
  git -C "$origin" update-ref refs/pull/7/head HEAD
  git clone -q "$origin" "$clone" || fail 'cannot clone origin'
  printf '#!/bin/bash\ngit rev-parse --git-dir >/dev/null || exit 1\ngit rev-parse origin/main\n' >"$MC_BIN/gh"
  out=$(cd / && PATH="$MC_BIN:/usr/bin:/bin" TMPDIR=$work /bin/bash "$clone/tests/mac-pr" 7 2>&1) || rc=$?
  assert_eq 0 "$rc" "mac-pr runs from a folder that is not a repository ($out)"
  assert_contains 'ci local-mac' "$(cat "$MC_CALLS")" 'the tests of the pull request ran'
  printf '#!/bin/bash\nexit 1\n' >"$MC_BIN/gh"
  rc=0
  out=$(cd / && PATH="$MC_BIN:/usr/bin:/bin" TMPDIR=$work /bin/bash "$clone/tests/mac-pr" 7 2>&1) || rc=$?
  assert_eq 78 "$rc" "a failed checkout is not a test result ($out)"
  assert_eq '' "$(ls "$work")" 'no work folder is left'
}

mc_leftover() {
  mc_fixture
  mkdir -p "$MC_STATE/work/underground-breaks.old/home" || fail 'cannot make the leftover'
  ln -s target "$MC_STATE/work/underground-breaks.old/home/link" || fail 'cannot make the link'
  mc_open_pr 99 sha99
}

t_27_16() {
  mc_leftover
  chflags -h uchg "$MC_STATE/work/underground-breaks.old/home/link" || fail 'cannot lock the link'
  mc_run
  assert_eq 0 "$mc_rc" "a locked leftover does not stop the poll ($mc_out)"
  assert_eq '' "$(ls "$MC_STATE/work")" 'the locked leftover is deleted'
  assert_contains 'run 99' "$(cat "$MC_CALLS")" 'the pull request is tested in the same poll'
}

t_27_17() {
  mc_leftover
  printf '#!/bin/bash\n[[ "$*" != *underground-breaks.old* ]] || exit 1\nexec /bin/rm "$@"\n' >"$MC_BIN/rm"
  chmod +x "$MC_BIN/rm"
  mc_run
  assert_eq 0 "$mc_rc" "a leftover that cannot be deleted does not stop the poll ($mc_out)"
  assert_contains "cannot delete $MC_STATE/work/underground-breaks.old" "$mc_out" 'the leftover is logged'
  assert_contains 'run 99' "$(cat "$MC_CALLS")" 'the pull request is still tested'
}
