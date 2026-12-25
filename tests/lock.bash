# shellcheck shell=bash

lk_setup() {
  ug_mktemp_dir
  LK=$UG_REPO_ROOT/host/agent/ug-lock
  LK_FILE=$UG_TMPDIR/lock
}

lk_hold() {
  /bin/bash "$LK" 0 "$LK_FILE" /bin/bash -c ': >"$1"; while [[ ! -e $2 ]]; do sleep 0.1; done' _ "$UG_TMPDIR/held" "$UG_TMPDIR/release" &
  LK_HOLDER=$!
  local i
  for ((i = 0; i < 50; i++)); do
    [[ ! -e $UG_TMPDIR/held ]] || return 0
    sleep 0.1
  done
  fail 'the first command never got the lock'
}

lk_release() {
  : >"$UG_TMPDIR/release"
  wait "$LK_HOLDER" || fail 'the first command failed'
}

t_28_1() {
  lk_setup
  local rc=0
  lk_hold
  /bin/bash "$LK" 0 "$LK_FILE" /usr/bin/touch "$UG_TMPDIR/ran" 2>/dev/null || rc=$?
  lk_release
  assert_eq 75 "$rc" 'a held lock is busy'
  [[ ! -e $UG_TMPDIR/ran ]] || fail 'the command ran without the lock'
}

t_28_2() {
  lk_setup
  local rc=0 waiter
  lk_hold
  /bin/bash "$LK" 20 "$LK_FILE" /usr/bin/touch "$UG_TMPDIR/ran" &
  waiter=$!
  sleep 0.5
  [[ ! -e $UG_TMPDIR/ran ]] || fail 'the second command did not wait'
  lk_release
  wait "$waiter" || rc=$?
  assert_eq 0 "$rc" 'a waiting command gets the lock after the release'
  [[ -e $UG_TMPDIR/ran ]] || fail 'the waiting command never ran'
}

t_28_3() {
  lk_setup
  local rc=0 before after
  /bin/bash "$LK" 0 "$LK_FILE" /bin/bash -c 'exit 7' || rc=$?
  assert_eq 7 "$rc" 'the exit code of the command is kept'
  [[ -e $LK_FILE ]] || fail 'the lock file was removed, so two waiting programs could both get the lock'
  before=$(ls -i "$LK_FILE")
  /bin/bash "$LK" 0 "$LK_FILE" /usr/bin/true
  after=$(ls -i "$LK_FILE")
  assert_eq "$before" "$after" 'the same lock file is used again'
}

t_28_4() {
  lk_setup
  local rc=0 child
  /bin/bash "$LK" 0 "$LK_FILE" /bin/bash -c 'sleep 30 >/dev/null 2>&1 & printf "%s\n" "$!" >"$1"' _ "$UG_TMPDIR/child"
  child=$(cat "$UG_TMPDIR/child")
  /bin/bash "$LK" 0 "$LK_FILE" /usr/bin/true || rc=$?
  kill "$child" 2>/dev/null || true
  assert_eq 0 "$rc" 'a background child does not keep the lock'
}
