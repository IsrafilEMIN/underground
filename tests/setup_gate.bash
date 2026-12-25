# shellcheck shell=bash

sg_fixture() {
  local repo stubs
  ug_mktemp_dir
  repo=$UG_TMPDIR/repo stubs=$UG_TMPDIR/stubs
  SG_ROOT=$UG_TMPDIR/root
  SG_HOME=$UG_TMPDIR/home
  mkdir -p "$repo/tests" "$stubs" "$SG_ROOT/status" "$SG_HOME/.local/share/underground/services" || fail 'cannot make the fixture'
  cp -R "$UG_REPO_ROOT/host" "$UG_REPO_ROOT/VERSIONS" "$repo/" &&
    cp "$UG_REPO_ROOT/tests/ci" "$UG_REPO_ROOT/tests/run" "$UG_REPO_ROOT/tests/lib.bash" "$repo/tests/" || fail 'cannot copy setup'
  mkdir "$UG_TMPDIR/shared"
  sed "s|^root=.*|root=$SG_ROOT|; s|^shared=.*|shared=$UG_TMPDIR/shared|" "$UG_REPO_ROOT/host/facts" >"$repo/host/facts"
  printf 'omp=1.2.3\n' >"$SG_HOME/.local/share/underground/services/VERSIONS"
  printf 'mac|small|1.1\n' >"$repo/tests/places"
  printf 't_1_1() {\n%s\n}\n' "$1" >"$repo/tests/small.bash"
  printf '#!/bin/sh\n[ "$1" = -m ] && echo arm64 || echo Darwin\n' >"$stubs/uname"
  printf '#!/bin/sh\ntouch "%s/downloaded"\nexit 7\n' "$UG_TMPDIR" >"$stubs/curl"
  printf '#!/bin/sh\nexit 0\n' >"$stubs/sleep"
  printf '#!/bin/sh\nshift 2\nexec "$@"\n' >"$stubs/sandbox-exec"
  chmod +x "$stubs"/*
  git -C "$repo" init -q -b main &&
    git -C "$repo" add -A &&
    git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -qm new &&
    git -C "$repo" update-ref refs/remotes/origin/main HEAD || fail 'cannot commit the new version'
}

sg_setup() {
  sg_rc=0
  sg_before=$(tree_digest "$SG_HOME")
  sg_out=$(env -i HOME="$SG_HOME" TMPDIR="$UG_TMPDIR" PATH="$UG_TMPDIR/stubs:/usr/bin:/bin:/usr/sbin:/sbin" UG_SETUP_PULLED=1 \
    "$UG_TMPDIR/repo/host/bin/ug-setup" "$@" 2>&1) || sg_rc=$?
  sg_runs=("$SG_ROOT/status/setup-tests"/*/)
}

t_26_1() {
  sg_fixture 'fail "broken on this mac"'
  sg_setup
  assert_eq 1 "$sg_rc" "a failed Mac test stops setup with the code for failed ($sg_out)"
  assert_eq "$sg_before" "$(tree_digest "$SG_HOME")" 'setup changed nothing in the home of the owner'
  [[ ! -e $UG_TMPDIR/downloaded ]] || fail 'setup went on to the downloads'
  assert_contains '(tests: 1.1 )' "$sg_out" 'the message names the failed test'
  assert_contains 'the installed version (omp 1.2.3) is unchanged' "$sg_out" 'the message says what is still installed'
  assert_contains "it can read ${sg_runs[0]%/}" "$sg_out" 'the message names the run folder'
  assert_contains 'broken on this mac' "$(<"${sg_runs[0]}failures")" 'the failures file says why'
}

t_26_2() {
  sg_fixture ':'
  sg_setup
  assert_contains '1 passed; read' "$sg_out" 'setup says how many tests passed'
  [[ -e $UG_TMPDIR/downloaded ]] || fail "setup goes on after good tests ($sg_out)"
}

t_26_3() {
  sg_fixture 'fail "a wrong test"'
  sg_setup --skip-tests
  [[ -e $UG_TMPDIR/downloaded ]] || fail "the override lets setup go on ($sg_out)"
  assert_contains 'SKIPPED because of --skip-tests' "$sg_out" 'setup warns about the skipped tests'
  assert_contains '--skip-tests' "$(<"${sg_runs[0]}warnings")" 'the run folder records the override'
  assert_contains 'tests passed: 0' "$(<"${sg_runs[0]}summary")" 'the record does not claim a passed test'
}

t_26_4() {
  sg_fixture 'sudo -n /usr/bin/true || exit 9'
  sg_setup
  assert_eq 70 "$sg_rc" "a test that asks for the real sudo stops setup ($sg_out)"
  assert_contains 'a test called the real sudo' "$(<"${sg_runs[0]}errors")" 'the errors file says what the test did'
}

t_26_6() {
  local runs
  sg_fixture 'fail "broken on this mac"'
  mv "$SG_ROOT" "$UG_TMPDIR/not-installed"
  mv "$SG_HOME/.local" "$UG_TMPDIR/no-data"
  sg_setup
  runs=("$UG_TMPDIR/shared/underground-setup-tests"/*/)
  assert_eq 1 "$sg_rc" "a failed test stops the first install too ($sg_out)"
  assert_contains "it can read ${runs[0]%/}" "$sg_out" 'before the first install the message names a folder outside the home of the owner'
  assert_contains 'nothing is installed yet' "$sg_out" 'the message does not claim an installed version'
  assert_eq '' "$(find "$UG_TMPDIR/shared/underground-setup-tests" ! -perm -004)" 'every user can read it'
  assert_eq "$sg_before" "$(tree_digest "$SG_HOME")" 'the home of the owner is unchanged'
  mv "$UG_TMPDIR/shared/underground-setup-tests" "$UG_TMPDIR/elsewhere"
  ln -s "$UG_TMPDIR/elsewhere" "$UG_TMPDIR/shared/underground-setup-tests"
  sg_setup
  assert_eq 2 "$sg_rc" "setup writes nothing through a link in the shared folder ($sg_out)"
}

t_26_5() {
  sg_fixture 'fail "broken on this mac"'
  sg_setup
  assert_eq '' "$(find "$SG_ROOT/status/setup-tests" ! -perm -004)" 'every user, so also the agent, can read the run folder'
  assert_eq '' "$(find "$SG_ROOT/status/setup-tests" -type d ! -perm -001)" 'every user can open the folders'
}
