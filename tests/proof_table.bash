# shellcheck shell=bash

t_71_1() {
  ug_mktemp_dir
  local table=$UG_TMPDIR/cases.tsv rc=0 out
  printf 'id\tchange\texpected_exit\texpected_id\texpected_text\texpected_effect\n' >"$table" ||
    fail 'cannot write the table header'
  printf 'good\thappy\t7\tok-id\texpected text\tgood_effect\n' >>"$table" ||
    fail 'cannot write the matching row'
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() {
      PROOF_ACTUAL_EXIT=7
      PROOF_ACTUAL_ID=ok-id
      PROOF_ACTUAL_TEXT='the expected text ran'
      PROOF_ACTUAL_EFFECT=good_effect
    }
    restore_case() { PROOF_RESTORED=1; }
    proof_declaration_run "$table" good apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 0 "$rc" "the runner accepts a matching row ($out)"

  printf 'wrong\thappy\t9\tok-id\texpected text\tgood_effect\n' >>"$table" ||
    fail 'cannot write the wrong exit row'
  rc=0
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() {
      PROOF_ACTUAL_EXIT=7
      PROOF_ACTUAL_ID=ok-id
      PROOF_ACTUAL_TEXT='the expected text ran'
      PROOF_ACTUAL_EFFECT=good_effect
    }
    restore_case() { PROOF_RESTORED=1; }
    proof_declaration_run "$table" wrong apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 1 "$rc" 'a wrong expected exit must fail'
  assert_contains 'exit is 7, expected 9' "$out" 'the wrong exit failure names both values'

  printf 'wrongtext\thappy\t7\tok-id\tother text\tgood_effect\n' >>"$table" ||
    fail 'cannot write the wrong text row'
  rc=0
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() {
      PROOF_ACTUAL_EXIT=7
      PROOF_ACTUAL_ID=ok-id
      PROOF_ACTUAL_TEXT='the expected text ran'
      PROOF_ACTUAL_EFFECT=good_effect
    }
    restore_case() { PROOF_RESTORED=1; }
    proof_declaration_run "$table" wrongtext apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 1 "$rc" 'a wrong expected text must fail'
  assert_contains 'expected to contain [other text]' "$out" 'the wrong text failure names the text'

  rc=0
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() { :; }
    restore_case() { PROOF_RESTORED=1; }
    proof_declaration_run "$table" missing apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 1 "$rc" 'an unknown case id must fail'
  assert_contains 'has no case missing' "$out" 'the unknown id failure names the case'

  printf 'id\tchange\texpected_exit\texpected_id\texpected_text\texpected_effect\n' >"$table" ||
    fail 'cannot write an empty table'
  rc=0
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() { :; }
    restore_case() { PROOF_RESTORED=1; }
    proof_declaration_run "$table" good apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 1 "$rc" 'an empty table must fail'
  assert_contains 'has no case rows' "$out" 'the empty table failure names the table'

  printf 'id\tchange\texpected_exit\texpected_id\texpected_text\texpected_effect\n' >"$table" ||
    fail 'cannot rewrite the table header'
  printf 'good\thappy\t7\tok-id\texpected text\tgood_effect\n' >>"$table" ||
    fail 'cannot write the skipped-row case'
  rc=0
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() { PROOF_ACTUAL_EXIT=7; }
    restore_case() { PROOF_RESTORED=1; }
    proof_declaration_run "$table" good apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 1 "$rc" 'an apply step that skips result collection must fail'
  assert_contains 'did not set all results' "$out" 'the skipped collection failure names the missing step'

  rc=0
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/table.bash" || exit 90
    apply_case() {
      PROOF_ACTUAL_EXIT=7
      PROOF_ACTUAL_ID=ok-id
      PROOF_ACTUAL_TEXT='the expected text ran'
      PROOF_ACTUAL_EFFECT=good_effect
    }
    restore_case() { :; }
    proof_declaration_run "$table" good apply_case restore_case 2>&1
 ) || rc=$?
  assert_eq 1 "$rc" 'a restore step that does not complete must fail'
  assert_contains 'restore step was skipped' "$out" 'the skipped restore failure names the step'
}

t_71_2() {
  ug_mktemp_dir
  local fake=$UG_TMPDIR/ssh out
  printf '#!/bin/bash\n/bin/cat >/dev/null\n' >"$fake" || fail 'cannot write the stdin-reading ssh stand-in'
  chmod 755 "$fake" || fail 'cannot make the ssh stand-in executable'
  out=$(
    source "$UG_REPO_ROOT/tests/proof-lib/ssh.bash" || exit 90
    SSH=$fake
    ssh_base=()
    account_name=underground
    while IFS= read -r id; do
      agent_ssh /usr/bin/true
      printf '%s\n' "$id"
    done <<<$'bad-checksum\nbad-start\nmissing-release'
  )
  assert_eq $'bad-checksum\nbad-start\nmissing-release' "$out" 'an agent SSH call inside a case loop keeps the other cases'
}
