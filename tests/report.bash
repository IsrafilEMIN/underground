# shellcheck shell=bash

rp_fixture() {
  rn_fixture
  RP_GH=$UG_TMPDIR/github
  mkdir -p "$RP_GH" "$UG_TMPDIR/bin"
  printf 'tests/small.bash\n' >"$RP_GH/files"
  cat >"$UG_TMPDIR/bin/gh" <<EOF
#!/bin/bash
cd "$RP_GH" || exit 1
all=\$*
printf '%s\n' "\$all" >>calls
case "\$*" in
  *' -f body='*)
    printf '%s\n' "\${all#* -f body=}" >comment
    ;;
  *statuses*) [[ ! -e no-status ]] && printf '%s\n' "\$*" >>statuses ;;
  *commits*pulls*) jq -n --arg sha "\$(<head)" '[{number: 7, state: "open", head: {sha: \$sha}}]' | jq -r "\${all#* --jq }" ;;
  *pulls/7/files*) jq -R '{filename: .}' files | jq -s . | jq -r "\${all#* --jq }" ;;
  *issues/7/comments*) { [[ ! -e comment ]] || jq -Rs '{id: 99, body: .}' comment; } | jq -s . | jq -r "\${all#* --jq }" ;;
esac
EOF
  chmod +x "$UG_TMPDIR/bin/gh"
  git -C "$RN_TREE" init -q
  rp_commit
}

rp_commit() {
  git -C "$RN_TREE" add -A
  git -C "$RN_TREE" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m change || fail 'cannot commit in the small repo'
  RP_HEAD=$(git -C "$RN_TREE" rev-parse HEAD)
  printf '%s' "$RP_HEAD" >"$RP_GH/head"
}

rp_ci() { PATH=$UG_TMPDIR/bin:$PATH rn_ci local-mac; }
rp_comment() { printf '%s' "$(<"$RP_GH/comment")"; }

t_26_1() {
  rp_fixture
  rp_ci
  assert_eq 0 "$rn_rc" "the run passes ($rn_out)"
  assert_contains "**Mac tests: passed** for commit $RP_HEAD." "$(rp_comment)" 'the comment names the result and the whole commit'
  assert_contains 'Tests: 1 passed, 0 failed. Breaks: 1 caught, 0 missed.' "$(rp_comment)" 'the comment has the counts'
  assert_contains 'Exit code: 0 (done). Run folder on that Mac: ' "$(rp_comment)" 'the comment has the exit code and the run folder'
  assert_contains 'not against a lie' "$(rp_comment)" 'the comment says how far the result can be trusted'
  assert_contains "statuses/$RP_HEAD -f context=mac-local -f state=pending" "$(<"$RP_GH/statuses")" 'the commit status is pending first'
  assert_contains "statuses/$RP_HEAD -f context=mac-local -f state=success -f description=1 passed, " "$(<"$RP_GH/statuses")" 'the commit status ends as success with the count and time'
}

t_26_2() {
  rp_fixture
  printf 'bad\n' >"$RN_TREE/value"
  rp_commit
  rp_ci
  assert_eq 1 "$rn_rc" "the run fails ($rn_out)"
  assert_contains "**Mac tests: failed** for commit $RP_HEAD." "$(rp_comment)" 'the comment says that the run failed'
  assert_contains 'state=failure -f description=1 failed: 1.1' "$(<"$RP_GH/statuses")" 'the commit status is failure and names the test'
}

t_26_3() {
  rp_fixture
  touch "$RP_GH/no-status"
  rp_ci
  assert_eq 0 "$rn_rc" "a refused commit status does not change the result ($rn_out)"
  assert_contains '**Mac tests: passed**' "$(rp_comment)" 'the comment still shows the result'
  assert_eq 1 "$(sed -n '/may not set a commit status/p' <<<"$rn_out" | wc -l | tr -d ' ')" 'one notice tells it, not two'
}

t_26_4() {
  local first
  rp_fixture
  rp_ci
  first=$RP_HEAD
  rp_commit
  rp_ci
  [[ $first != "$RP_HEAD" && $(rp_comment) != *"$first"* ]] || fail 'the comment still names the old commit'
  assert_contains "for commit $RP_HEAD." "$(rp_comment)" 'the same comment now has the new commit'
  assert_eq 1 "$(sed -n '/-X POST.*comments/p' "$RP_GH/calls" | wc -l | tr -d ' ')" 'there is one comment, not one per run'
}

t_26_5() {
  rp_fixture
  rp_ci
  printf 'a newer commit' >"$RP_GH/head"
  printf 'nothing written' >"$RP_GH/comment"
  rp_ci
  assert_eq 0 "$rn_rc" "the run still works ($rn_out)"
  assert_eq 'nothing written' "$(rp_comment)" 'a run of an old commit writes nothing on a pull request with a newer one'
}

t_26_6() {
  rp_fixture
  printf 'docs/guide.md\nAGENTS.md\n' >"$RP_GH/files"
  rp_ci
  assert_eq 0 "$rn_rc" "a documents-only pull request runs the required Mac tests ($rn_out)"
  assert_contains 'ok 1.1' "$rn_out" 'the required tests ran for documents only'
  assert_contains "**Mac tests: passed** for commit $RP_HEAD." "$(rp_comment)" 'the comment shows the required run passed'
  rn_rc=0
  rn_out=$(cd "$RN_TREE" && env -u UG_RUN_DIR HOME="$UG_TMPDIR/home" PATH="$UG_TMPDIR/bin:$PATH" UG_SKIP_DOCS=1 /bin/bash tests/ci local-mac "$RN_BASE" 2>&1) || rn_rc=$?
  assert_eq 66 "$rn_rc" 'the opt-in skip is recorded, not a pass'
  rn_run=${rn_out##*results: }
  rn_run=${rn_run%%$'\n'*}
  [[ -f $rn_run/summary ]] || fail 'a skipped run records a run folder'
  assert_contains 'skipped: only documents outside tests change' "$(rn_file summary)" 'the run summary records the skip'
  assert_contains 'skipped' "$(rn_file errors)" 'the errors file records the skip'
  assert_contains 'record the skip' "$(rn_file errors)" 'the errors file says what to do'
  assert_contains "**Mac tests: skipped** for commit $RP_HEAD." "$(rp_comment)" 'the comment records the skip'
  [[ $rn_out != *'ok 1.1'* ]] || fail 'the skipped run must not run tests'
  printf 'docs/guide.md\ntests/guide.md\n' >"$RP_GH/files"
  rn_rc=0
  rn_out=$(cd "$RN_TREE" && env -u UG_RUN_DIR HOME="$UG_TMPDIR/home" PATH="$UG_TMPDIR/bin:$PATH" UG_SKIP_DOCS=1 /bin/bash tests/ci local-mac "$RN_BASE" 2>&1) || rn_rc=$?
  assert_eq 0 "$rn_rc" "a document under tests is not skipped ($rn_out)"
  assert_contains 'ok 1.1' "$rn_out" 'a document under tests needs the run'
}

t_26_8() {
  local run
  rp_fixture
  run=$(mktemp -d "$UG_TMPDIR/run.XXXXXX")
  printf 'commit: %s\nexit code: 0 (done)\ntests passed: 1\ntests failed: 0\nbreaks caught: 1\nbreaks missed: 0\ncrashed: 0\nresults missing: 0\nseconds: 3\n' "$RP_HEAD" >"$run/summary"
  : >"$run/failures"
  : >"$run/errors"
  PATH=$UG_TMPDIR/bin:$PATH /bin/bash "$RN_TREE/tests/report" finish "$run" 2>&1 || true
  assert_contains '**Mac tests: failed**' "$(rp_comment)" 'exit 0 without the complete check is not passed'
  assert_contains 'state=error' "$(<"$RP_GH/statuses")" 'exit 0 without the complete check is never green'
}

t_26_9() {
  local run
  rp_fixture
  run=$(mktemp -d "$UG_TMPDIR/run.XXXXXX")
  printf 'commit: %s\nexit code: 1 (failed)\ntests passed: 1\ntests failed: 1\nbreaks caught: 0\nbreaks missed: 0\ncrashed: 0\nresults missing: 0\nseconds: 3\n' "$RP_HEAD" >"$run/summary"
  printf 'failed tests/breaks/run\n  %s/work: ASSERT-FAILED 1.1: the value is bad\n  other output\n' "$UG_TMPDIR/home" >"$run/failures"
  : >"$run/errors"
  HOME=$UG_TMPDIR/home PATH=$UG_TMPDIR/bin:$PATH /bin/bash "$RN_TREE/tests/report" finish "$run" 2>&1 || true
  assert_contains 'description=1 failed: tests/breaks/run: ~/work: ASSERT-FAILED 1.1: the value is bad' "$(<"$RP_GH/statuses")" 'a failure without a test number still gives its reason'
  [[ $(<"$RP_GH/statuses") != *'other output'* ]] || fail 'only the first line of the reason is shown'
}

t_26_7() {
  rp_fixture
  rn_test '[[ -d $UG_REPO_ROOT/.git ]] || return 0; git -C "$UG_REPO_ROOT" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m "during the run"; printf %s "$(git -C "$UG_REPO_ROOT" rev-parse HEAD)" >"'"$RP_GH"'/head"'
  rp_commit
  rp_ci
  assert_contains 'the run tested another commit' "$rn_out" 'a commit made during the run gets no result of that run'
  [[ $(rp_comment) != *'**Mac tests: passed**'* ]] || fail 'the new commit looks tested'
}
