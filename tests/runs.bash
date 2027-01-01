# shellcheck shell=bash

rn_fixture() {
  ug_mktemp_dir
  RN_TREE=$UG_TMPDIR/tree
  RN_BASE=$UG_TMPDIR/runs
  mkdir -p "$RN_TREE/tests/breaks" "$RN_TREE/host/lib" "$RN_TREE/host/agent" "$UG_TMPDIR/home" || fail 'cannot make the small repo'
  cp "$UG_REPO_ROOT/tests/ci" "$UG_REPO_ROOT/tests/run" "$UG_REPO_ROOT/tests/report" "$UG_REPO_ROOT/tests/lib.bash" "$RN_TREE/tests/" &&
    cp "$UG_REPO_ROOT/tests/breaks/run" "$UG_REPO_ROOT/tests/breaks/edit" "$RN_TREE/tests/breaks/" &&
    cp "$UG_REPO_ROOT/host/lib/exit-codes" "$UG_REPO_ROOT/host/lib/exit.bash" "$RN_TREE/host/lib/" &&
    cp "$UG_REPO_ROOT/host/agent/secret-pattern" "$RN_TREE/host/agent/secret-pattern" || fail 'cannot copy the runner'
  printf 'good\n' >"$RN_TREE/value"
  printf 'mac|small|1.1\n' >"$RN_TREE/tests/places"
  printf '%s\n' '@ 1.1 value' '-good' '+bad' >"$RN_TREE/tests/breaks/edits"
  rn_test 'assert_eq good "$(<"$UG_REPO_ROOT/value")" "the value is good"'
}

rn_locked='mkdir "$TMPDIR/home" && ln -s target "$TMPDIR/home/link" && chflags -h uchg "$TMPDIR/home/link" || fail "cannot lock a link"'

rn_test() { printf 't_1_1() {\n%s\n}\n' "$1" >"$RN_TREE/tests/small.bash"; }

rn_ci() {
  rn_rc=0
  rn_out=$(env -u GITHUB_ACTIONS -u RUNNER_TEMP -u UG_RUN_DIR -u UG_SHARD HOME="$UG_TMPDIR/home" LINUX_RESULT="${RN_LINUX:-}" \
    /bin/bash "$RN_TREE/tests/ci" "$1" "$RN_BASE" 2>&1) || rn_rc=$?
  rn_run=${rn_out##*results: }
  rn_run=${rn_run%%$'\n'*}
  [[ -d $rn_run ]] || fail "the end of the run names its folder: [$rn_out]"
}

rn_file() { printf '%s' "$(<"$rn_run/$1")"; }

rn_counted() {
  printf '#!/bin/bash\ntouch "%s"\n' "$UG_TMPDIR/report-called" >"$RN_TREE/tests/report"
  rn_ci counted
  [[ ! -e $UG_TMPDIR/report-called ]] || fail 'counted runs must not call tests/report'
  assert_eq "$1" "$rn_rc" "counted exit code ($rn_out)"
  assert_eq "$2" "${rn_out##*$'\n'}" 'last line contains the test and break counts'
}

t_25_12() {
  rn_fixture
  rn_test "  ug_mktemp_dir
  ln -s target \"\$UG_TMPDIR/link\" && chflags -h uchg \"\$UG_TMPDIR/link\" || fail 'cannot lock a link'
  [[ \$(cat \"\$UG_REPO_ROOT/value\") == good ]] || { $rn_locked; fail 'the value is bad'; }"
  mkdir "$UG_TMPDIR/tmp"
  TMPDIR=$UG_TMPDIR/tmp rn_ci local-mac
  assert_eq 0 "$rn_rc" "a run with locked links ends with 0 ($rn_out)"
  assert_eq '' "$(ls "$UG_TMPDIR/tmp")" 'tests and breaks leave no locked link behind'
}

t_25_13() {
  rn_fixture
  local pid i
  printf 't_1_1() {\n%s\n: >"%s"\nsleep 60\n}\nt_1_2() { :; }\n' "$rn_locked" "$UG_TMPDIR/locked" >"$RN_TREE/tests/small.bash"
  mkdir "$UG_TMPDIR/tmp"
  TMPDIR=$UG_TMPDIR/tmp /bin/bash "$RN_TREE/tests/run" 1.1 1.2 >/dev/null 2>&1 &
  pid=$!
  for ((i = 0; i < 100; i++)); do
    [[ ! -e $UG_TMPDIR/locked ]] || break
    sleep 0.1
  done
  [[ -e $UG_TMPDIR/locked ]] || fail 'the test never made its locked link'
  kill -TERM "$pid"
  wait "$pid" 2>/dev/null || true
  assert_eq '' "$(ls "$UG_TMPDIR/tmp")" 'a stopped run leaves no locked link behind'
}

t_25_23() {
  rn_fixture
  rn_test "  ug_mktemp_dir
  mkdir \"\$UG_TMPDIR/stuck\" && printf x > \"\$UG_TMPDIR/stuck/file\" && chmod 555 \"\$UG_TMPDIR/stuck\" || fail \"cannot make a read-only folder\"
  mkdir -p \"\$UG_TMPDIR/pair/data/state\" && printf x > \"\$UG_TMPDIR/pair/data/state/file\" &&
    chmod 644 \"\$UG_TMPDIR/pair/data/state\" \"\$UG_TMPDIR/pair/data\" \"\$UG_TMPDIR/pair\" || fail \"cannot make non-traversable snapshot folders\"
  assert_eq good \"\$(<\"\$UG_REPO_ROOT/value\")\" \"the value is good\""
  mkdir "$UG_TMPDIR/tmp"
  TMPDIR=$UG_TMPDIR/tmp rn_ci local-mac
  assert_eq 0 "$rn_rc" "a run with a read-only test folder ends with 0 ($rn_out)"
  assert_eq '' "$(ls "$UG_TMPDIR/tmp")" 'tests and breaks remove read-only test folders'
}

t_25_1() {
  rn_fixture
  rn_ci local-mac
  assert_eq 0 "$rn_rc" "a good run ends with 0 ($rn_out)"
  assert_contains 'tests passed: 1' "$(rn_file summary)" 'the summary counts the test'
  assert_contains 'breaks caught: 1' "$(rn_file summary)" 'the summary counts the break'
  assert_eq '' "$(rn_file failures)$(rn_file errors)" 'a good run has no failures and no errors'
  assert_contains 'tests/install-mac' "$(rn_file warnings)" 'the run says which test it did not run'
}

t_25_2() {
  rn_fixture
  printf 'bad\n' >"$RN_TREE/value"
  rn_ci local-mac
  assert_eq 1 "$rn_rc" "a failed test has the code for failed ($rn_out)"
  assert_contains 'failed 1.1' "$(rn_file failures)" 'the failed test is in the failures file'
  assert_contains 'the value is good' "$(rn_file failures)" 'the failures file says what failed'
  assert_eq '' "$(rn_file errors)" 'a failed test is not a crash'
}

t_25_3() {
  rn_fixture
  rn_test 'echo "detail on the error output" >&2; exit 9'
  rn_ci local-mac
  assert_eq 70 "$rn_rc" "a crashed test has the code for crashed ($rn_out)"
  assert_contains 'crashed 1.1' "$(rn_file errors)" 'the crashed test is in the errors file'
  assert_contains 'detail on the error output' "$(rn_file errors)" 'the errors file has what the test printed as an error'
  assert_contains 'detail on the error output' "$(rn_file log)" 'the full log has the error output too'
  assert_eq '' "$(rn_file failures)" 'a crash is not a failed test'
}

t_25_4() {
  rn_fixture
  rn_test ':'
  rn_ci local-mac
  assert_eq 65 "$rn_rc" "a missed break has its own code ($rn_out)"
  assert_contains 'missed 1.1' "$(rn_file failures)" 'the missed break is in the failures file'
  assert_contains 'tests passed: 1' "$(rn_file summary)" 'the summary still counts the passed test'
}

t_25_5() {
  rn_fixture
  printf 'linux|small|1.1\n' >"$RN_TREE/tests/places"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\n' >"$RN_BASE/linux/one-run/tests"
  : >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 66 "$rn_rc" "a missing result has its own code ($rn_out)"
  assert_contains 'caught 1.1' "$(rn_file errors)" 'the errors file names the missing result'
  RN_LINUX=skipped rn_ci final
  assert_eq 66 "$rn_rc" 'a skipped Linux job is a missing result'
  RN_LINUX=failure rn_ci final
  assert_eq 1 "$rn_rc" 'a failed Linux job is a failure'
}

t_25_6() {
  rn_fixture
  rn_ci no-such-command
  assert_eq 64 "$rn_rc" "wrong use has its own code ($rn_out)"
  assert_contains 'usage tests/ci no-such-command' "$(rn_file errors)" 'wrong use is in the errors file'
  assert_contains 'ci: wrong use: tests/ci linux|local-mac' "$(rn_file log)" 'the message says what failed and how to call it'
}

t_25_7() {
  local secret=ghp_abcdefghijklmnopqrstuvwxyz
  rn_fixture
  rn_test "echo $secret; echo $secret >&2; fail 'with $secret'"
  rn_ci local-mac
  assert_eq 1 "$rn_rc" 'the test fails'
  assert_contains '[removed]' "$(rn_file failures)" 'the failures file shows that something was removed'
  [[ $rn_out != *"$secret"* ]] || fail 'the screen shows a secret'
  [[ -z $(grep -rl "$secret" "$rn_run") ]] || fail 'a saved file holds a secret'
}

t_25_8() {
  local i left
  rn_fixture
  for ((i = 10; i < 35; i++)); do
    mkdir -p "$RN_BASE/202001${i:0:1}0-0000${i}-abcdefg-local-mac.x" || fail 'cannot make the old runs'
  done
  mkdir "$RN_BASE/2020-my-own-folder" "$RN_BASE/keep" || fail 'cannot make the other folders'
  rn_ci no-such-command
  left=$(find "$RN_BASE" -mindepth 1 -maxdepth 1 -name '2020????-*' | wc -l | tr -d ' ')
  ((left < 21 && left > 15)) || fail "about 20 runs are kept, not $left"
  [[ -d $RN_BASE/2020-my-own-folder && -d $RN_BASE/keep ]] || fail 'a folder that is not a run was deleted'
  [[ ! -d $RN_BASE/20200110-000010-abcdefg-local-mac.x ]] || fail 'the oldest run was kept'
}

t_25_9() {
  local file=$UG_REPO_ROOT/host/lib/exit-codes
  assert_eq '' "$(cut -d '|' -f 1 "$file" | sort | uniq -d)" 'each name is there once'
  assert_eq '' "$(cut -d '|' -f 2 "$file" | sort | uniq -d)" 'each code has one meaning'
  assert_eq '' "$(awk -F '|' 'NF != 4 || $2 !~ /^[0-9]+$/ || $2 > 255 || $3 == "" || $4 == ""' "$file")" 'each code has a name, a meaning and what to do'
}

t_25_10() {
  rn_fixture
  printf '%s\n' '@ 1.1 value' '-old text' '+bad' >"$RN_TREE/tests/breaks/edits"
  rn_ci local-mac
  assert_eq 65 "$rn_rc" "a break whose old text is gone is a missed break ($rn_out)"
  assert_contains 'the old text is 0 times in value, not once' "$(rn_file failures)" 'the failures file says that the text is gone'
}

t_25_11() {
  rn_fixture
  printf 'good\nother\ngood\n' >"$RN_TREE/value"
  rn_test '[[ $(<"$UG_REPO_ROOT/value") == good* ]] || fail "the value is good"'
  rn_ci local-mac
  assert_eq 65 "$rn_rc" "a break that fits two places is a missed break ($rn_out)"
  assert_contains 'the old text is 2 times in value, not once' "$(rn_file failures)" 'the failures file says that the text is not unique'
}

t_25_14() {
  rn_fixture
  rn_counted 0 '{"planned":2,"passed":2,"failed":0}'
}

t_25_15() {
  rn_fixture
  printf 'bad\n' >"$RN_TREE/value"
  rn_counted 1 '{"planned":2,"passed":0,"failed":1}'
  [[ ! -s $rn_run/breaks ]] || fail 'a failed test stops the run before breaks'
}

t_25_16() {
  rn_fixture
  rn_test ':'
  rn_counted 65 '{"planned":2,"passed":1,"failed":1}'
}

t_25_17() {
  rn_fixture
  printf 'linux|small|1.1\n' >"$RN_TREE/tests/places"
  rn_ci counted
  [[ $rn_rc != 0 ]] || fail 'an empty Mac plan must fail'
  assert_contains 'tests/places plans no tests for mac' "$(rn_file errors)" 'the empty plan is reported'
  printf 'mac|small|1.1\n' >"$RN_TREE/tests/places"
  mkdir "$UG_TMPDIR/bin" || fail 'cannot make a fake id folder'
  printf '#!/bin/bash\necho 0\n' >"$UG_TMPDIR/bin/id"
  chmod +x "$UG_TMPDIR/bin/id"
  PATH="$UG_TMPDIR/bin:$PATH" rn_ci counted
  [[ $rn_rc != 0 ]] || fail 'counted mode must refuse root'
  assert_contains 'does not run as root' "$(rn_file errors)" 'root cannot run the test command'
}

t_25_18() {
  rn_fixture
  printf 't_1_1() {\n  :\n}\nt_1_2 () {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  rn_ci local-mac
  assert_eq 78 "$rn_rc" "a spaced test definition is planned ($rn_out)"
  assert_contains 'must name each test once' "$(rn_file errors)" 'the unplaced spaced test is reported'
  printf 't_1_1() {\n  :\n}\nt_1_1() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  rn_ci local-mac
  assert_eq 78 "$rn_rc" "a duplicate test definition is refused ($rn_out)"
  assert_contains 'duplicate test ids' "$(rn_file errors)" 'the duplicate definition is reported'
}

t_25_19() {
  rn_fixture
  printf 'linux|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\n' >"$RN_BASE/linux/one-run/tests"
  printf 'ok 1.2\ncaught 1.1\ncaught 1.2\n' >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 66 "$rn_rc" "a phase line in the wrong file is refused ($rn_out)"
  assert_contains 'did not run each planned test and break once' "$(rn_file errors)" 'the wrong-file result is reported'
}

t_25_20() {
  rn_fixture
  rn_test 'exit 9'
  rn_counted 70 '{"planned":2,"passed":0,"failed":1}'
}

t_25_21() {
  rn_fixture
  rn_ci local-mac
  assert_eq 0 "$rn_rc" "an evidence run passes ($rn_out)"
  assert_contains 'tests start ' "$(rn_file phases)" 'the phase ledger records the test phase start'
  assert_contains 'tests end 0 ' "$(rn_file phases)" 'the phase ledger records the test phase end'
  assert_contains 'breaks start ' "$(rn_file phases)" 'the phase ledger records the break phase start'
  assert_contains 'breaks end 0 ' "$(rn_file phases)" 'the phase ledger records the break phase end'
  assert_contains 'digest:' "$(rn_file inputs)" 'the inputs file records a digest'
  assert_contains 'system:' "$(rn_file environment)" 'the environment file records the system'
  local digest
  digest=$(sed -n 's/^digest: //p' "$rn_run/inputs")
  assert_contains "inputs: $digest" "$(rn_file summary)" 'the summary prints the exact inputs digest'
  assert_contains 'environment:' "$(rn_file summary)" 'the summary carries the environment'
  assert_contains 'cleanup: completed' "$(rn_file summary)" 'the summary records cleanup'
  assert_contains 'status: completed' "$(rn_file cleanup)" 'the cleanup record is accurate'
}

t_25_22() {
  rn_fixture
  printf 'linux|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\nok 1.2\n' >"$RN_BASE/linux/one-run/tests"
  printf 'caught 1.1\ncaught 1.2\n' >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 0 "$rn_rc" "a complete final artifact passes ($rn_out)"
  assert_contains 'tests passed: 2' "$(rn_file summary)" 'the final summary counts the tests from the artifact'
  assert_contains 'breaks caught: 2' "$(rn_file summary)" 'the final summary counts the breaks from the artifact'
}

rn_evidence() {
  RN_EVIDENCE_RC=0
  RN_EVIDENCE_OUT=$(/usr/bin/ruby "$UG_REPO_ROOT/tests/evidence/ug-evidence" "$@" 2>&1) || RN_EVIDENCE_RC=$?
}

t_25_24() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR
  printf '%s\n' '{"format":1,"plan":["1.1","1.2"],"breaks":{"1.1":"break one","1.2":"break two"},"records":[{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.2","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"break","exit":1,"observed":true,"caught":true},{"id":"1.2","phase":"break","exit":1,"observed":true,"caught":true}]}' >"$dir/base.json"
  rn_evidence baseline --file "$dir/base.json" --json
  assert_eq 0 "$RN_EVIDENCE_RC" "a valid baseline plan passes ($RN_EVIDENCE_OUT)"
  printf '%s\n' '{"format":1,"plan":["1.1","1.2"],"breaks":{"1.1":"same break","1.2":"same break"},"records":[{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.2","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"break","exit":1,"observed":true,"caught":true},{"id":"1.2","phase":"break","exit":1,"observed":true,"caught":true}]}' >"$dir/shared.json"
  rn_evidence baseline --file "$dir/shared.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a shared break is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"missing_isolated_break"' "$RN_EVIDENCE_OUT" 'the shared break names its check'
  printf '%s\n' '{"format":1,"plan":["1.1","1.2"],"breaks":{"1.1":"break one"},"records":[{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.2","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"break","exit":1,"observed":true,"caught":true},{"id":"1.2","phase":"break","exit":1,"observed":true,"caught":true}]}' >"$dir/missing.json"
  rn_evidence baseline --file "$dir/missing.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a missing break is refused ($RN_EVIDENCE_OUT)"
  assert_contains 'missing isolated break' "$RN_EVIDENCE_OUT" 'the missing break names its check'
  printf '%s\n' '{"format":1,"plan":["1.1","1.2"],"breaks":{"1.1":"break one","1.2":"break two"},"records":[{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.2","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"break","exit":1,"observed":true,"caught":true}]}' >"$dir/gap.json"
  rn_evidence baseline --file "$dir/gap.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a missing result is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"incomplete_results"' "$RN_EVIDENCE_OUT" 'the gap names its check'
  assert_contains 'evidence gap or replay' "$RN_EVIDENCE_OUT" 'the gap names the gap or replay'
  printf '%s\n' '{"format":1,"plan":["1.1","1.2"],"breaks":{"1.1":"break one","1.2":"break two"},"records":[{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.2","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"break","exit":1,"observed":true,"caught":true},{"id":"1.2","phase":"break","exit":1,"observed":true,"caught":true}]}' >"$dir/replay.json"
  rn_evidence baseline --file "$dir/replay.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a repeated case is refused ($RN_EVIDENCE_OUT)"
  assert_contains 'evidence gap or replay' "$RN_EVIDENCE_OUT" 'the replay names the gap or replay'
  printf '%s\n' '{bad' >"$dir/truncated.json"
  rn_evidence baseline --file "$dir/truncated.json" --json
  assert_eq 78 "$RN_EVIDENCE_RC" "truncated evidence is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"invalid_evidence"' "$RN_EVIDENCE_OUT" 'truncated evidence names its check'
  printf '%s\n' '{"format":2,"plan":["1.1","1.2"],"breaks":{"1.1":"break one","1.2":"break two"},"records":[]}' >"$dir/format.json"
  rn_evidence baseline --file "$dir/format.json" --json
  assert_eq 78 "$RN_EVIDENCE_RC" "an unknown format is refused ($RN_EVIDENCE_OUT)"
}

t_25_25() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR
  /usr/bin/ruby -rjson -e '
    dir = ARGV[0]
    proof = {
      "class" => "installed", "revision" => "rev-1", "digest" => "c" * 64,
      "environment" => "darwin-arm64 bash 3.2", "attempt" => 1, "exit" => 0,
      "cause" => "none", "action" => "none", "effect" => "receiver saw one marker",
      "observer" => "independent observer", "receiver_effect" => 1,
      "diff_digest" => "b" * 64, "cleanup" => "completed", "observed" => true,
      "leak_free" => true, "diff_comparison" => true
    }
    build1 = {"revision" => "rev-1", "digest" => "c" * 64,
              "environment" => "darwin-arm64 bash 3.2", "inputs_digest" => "d" * 64}
    build2 = {"revision" => "rev-2", "digest" => "f" * 64,
              "environment" => "linux-x86_64 bash 3.2", "inputs_digest" => "a" * 64}
    make = lambda do |build|
      proofs = {}
      %w[terminal omp opencode hermes].each do |harness|
        item = JSON.parse(JSON.generate(proof))
        item["revision"] = build["revision"]
        item["digest"] = build["digest"]
        item["environment"] = build["environment"]
        item["harness"] = harness
        item["caught"] = true
        proofs[harness] = {"proof" => item, "attempts" => [{"attempt" => 1, "exit" => 0}],
                           "reviewer" => "independent reviewer"}
      end
      {"build" => build, "proofs" => proofs}
    end
    matrix = {"format" => 1, "builds" => [make.call(build1), make.call(build2)]}
    File.write(File.join(dir, "matrix.json"), JSON.generate(matrix))
    bad = JSON.parse(JSON.generate(matrix))
    bad["builds"][0]["proofs"].delete("opencode")
    bad["builds"][0]["proofs"]["hermes"]["proof"]["exit"] = 70
    File.write(File.join(dir, "matrix-bad.json"), JSON.generate(bad))
    review = {"format" => 1, "build" => build1, "proof" => JSON.parse(JSON.generate(proof)),
              "attempts" => [{"attempt" => 1, "exit" => 0}], "reviewer" => "independent reviewer"}
    File.write(File.join(dir, "review.json"), JSON.generate(review))
    zero = JSON.parse(JSON.generate(review))
    zero["proof"]["receiver_effect"] = 0
    File.write(File.join(dir, "zero.json"), JSON.generate(zero))
    twice = JSON.parse(JSON.generate(review))
    twice["proof"]["receiver_effect"] = 2
    File.write(File.join(dir, "twice.json"), JSON.generate(twice))
    nodiff = JSON.parse(JSON.generate(review))
    nodiff["proof"].delete("diff_digest")
    File.write(File.join(dir, "nodiff.json"), JSON.generate(nodiff))
    badtype = JSON.parse(JSON.generate(review))
    badtype["proof"]["cause"] = 42
    File.write(File.join(dir, "badtype.json"), JSON.generate(badtype))
  ' "$dir"
  rn_evidence matrix --file "$dir/matrix.json" --json
  assert_eq 0 "$RN_EVIDENCE_RC" "a complete harness build matrix passes ($RN_EVIDENCE_OUT)"
  assert_contains '"command":"matrix"' "$RN_EVIDENCE_OUT" 'the matrix names its command'
  assert_contains '"proofs":8' "$RN_EVIDENCE_OUT" 'the matrix counts both builds and all harnesses'
  rn_evidence matrix --file "$dir/matrix-bad.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a missing and crashed harness is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"missing_harness_evidence"' "$RN_EVIDENCE_OUT" 'the matrix names the missing harness'
  rn_evidence merge --file "$dir/review.json" --json
  assert_eq 0 "$RN_EVIDENCE_RC" "a reviewed build passes merge ($RN_EVIDENCE_OUT)"
  assert_contains '"command":"merge"' "$RN_EVIDENCE_OUT" 'merge names its command'
  rn_evidence review --file "$dir/zero.json" --json
  assert_eq 76 "$RN_EVIDENCE_RC" "zero receiver effect is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"side_effect_mismatch"' "$RN_EVIDENCE_OUT" 'zero effect names its check'
  rn_evidence review --file "$dir/twice.json" --json
  assert_eq 76 "$RN_EVIDENCE_RC" "duplicate receiver effect is refused ($RN_EVIDENCE_OUT)"
  assert_contains 'side effect mismatch' "$RN_EVIDENCE_OUT" 'duplicate effect names its check'
  rn_evidence review --file "$dir/nodiff.json" --json
  assert_eq 76 "$RN_EVIDENCE_RC" "a missing diff comparison is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"diff_comparison"' "$RN_EVIDENCE_OUT" 'missing diff names its check'
  rn_evidence review --file "$dir/badtype.json" --json
  assert_eq 78 "$RN_EVIDENCE_RC" "a wrong outcome type is malformed ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"invalid_evidence"' "$RN_EVIDENCE_OUT" 'wrong type names malformed evidence'
}

t_25_26() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR raw=$UG_TMPDIR/raw.json saved=$UG_TMPDIR/saved.json before after rc=0 meta out rc2=0
  /usr/bin/ruby -rjson -e '
    raw = {
      "format" => 1,
      "build" => {"revision" => "rev-1", "digest" => "c" * 64,
                  "environment" => "darwin-arm64 bash 3.2", "inputs_digest" => "d" * 64},
      "proof" => {
        "class" => "installed", "revision" => "rev-1", "digest" => "c" * 64,
        "environment" => "darwin-arm64 bash 3.2", "attempt" => 1, "exit" => 0,
        "cause" => "failed case output ghp_abcdefghijklmnopqrstuvwxyz",
        "action" => "read /private/synthetic/case.log",
        "effect" => "receiver saw one marker /private/synthetic/marker",
        "observer" => "independent observer ghp_abcdefghijklmnopqrstuvwxyz",
        "receiver_effect" => 1, "diff_digest" => "b" * 64,
        "cleanup" => "completed", "observed" => true,
        "leak_free" => true, "diff_comparison" => true
      },
      "attempts" => [{"attempt" => 1, "exit" => 0}],
      "reviewer" => "independent reviewer"
    }
    File.write(ARGV[0], JSON.generate(raw))
  ' "$raw"
  before=$(_ug_sha256 <"$raw")
  /usr/bin/ruby "$UG_REPO_ROOT/tests/evidence/ug-evidence" redact --file "$raw" --json >"$saved" 2>"$dir/err" || rc=$?
  assert_eq 0 "$rc" 'redaction passes'
  out=$(<"$saved")
  [[ $out != *"ghp_"* && $out != *"/private/synthetic"* ]] ||
    fail 'the saved evidence still holds a secret or a private path'
  assert_contains '[removed]' "$out" 'redaction keeps a visible marker'
  assert_contains '"cleanup":"completed"' "$out" 'redaction keeps the outcome fields'
  rn_evidence review --file "$saved" --json
  assert_eq 0 "$RN_EVIDENCE_RC" "redacted evidence passes the gate ($RN_EVIDENCE_OUT)"
  assert_contains '"ok":true' "$RN_EVIDENCE_OUT" 'the gate accepts redacted evidence'
  rn_evidence review --file "$raw" --json
  assert_eq 76 "$RN_EVIDENCE_RC" "raw leaked evidence is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"evidence_leak"' "$RN_EVIDENCE_OUT" 'leaked evidence names its check'
  [[ $RN_EVIDENCE_OUT != *"ghp_"* && $RN_EVIDENCE_OUT != *"/private/synthetic"* ]] ||
    fail 'the refusal output leaked the input secret or path'
  out=$dir/written.json
  /usr/bin/ruby "$UG_REPO_ROOT/tests/evidence/ug-evidence" redact --file "$raw" --out "$out" --json >"$dir/meta" 2>"$dir/err" || rc2=$?
  assert_eq 0 "$rc2" 'redaction to a file passes'
  meta=$(<"$dir/meta")
  assert_contains '"redacted":true' "$meta" 'redaction reports that it wrote a safe copy'
  [[ $(<"$out") != *"ghp_"* && $(<"$out") != *"/private/synthetic"* ]] ||
    fail 'the written evidence still holds a secret or a private path'
  after=$(_ug_sha256 <"$raw")
  assert_eq "$before" "$after" 'redaction leaves its input unchanged'
}

t_25_27() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR records='"records":[{"id":"1.1","phase":"baseline","exit":0,"observed":true},{"id":"1.2","phase":"baseline","exit":0,"observed":true},{"id":"1.1","phase":"break","exit":1,"observed":true,"caught":true},{"id":"1.2","phase":"break","exit":1,"observed":true,"caught":true}]'
  printf '%s\n' "{\"format\":1,\"plan\":[\"1.1\",\"1.2\"],\"breaks\":{\"1.1\":{\"description\":\"break one\",\"effect\":\"case 1.1 fails\"},\"1.2\":{\"description\":\"break two\",\"effect\":\"case 1.2 fails\"}},$records}" >"$dir/isolated.json"
  rn_evidence baseline --file "$dir/isolated.json" --json
  assert_eq 0 "$RN_EVIDENCE_RC" "isolated break effects pass ($RN_EVIDENCE_OUT)"
  printf '%s\n' "{\"format\":1,\"plan\":[\"1.1\",\"1.2\"],\"breaks\":{\"1.1\":{\"description\":\"break one\",\"effect\":\"shared value fails\"},\"1.2\":{\"description\":\"break two\",\"effect\":\"shared value fails\"}},$records}" >"$dir/shared-effect.json"
  rn_evidence baseline --file "$dir/shared-effect.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a shared break effect is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"break_not_isolated"' "$RN_EVIDENCE_OUT" 'the shared effect names its check'
  assert_contains 'break not isolated' "$RN_EVIDENCE_OUT" 'the shared effect says the break is not isolated'
  assert_contains '"action":"confine the break to one case"' "$RN_EVIDENCE_OUT" 'the shared effect says how to isolate the break'
  printf '%s\n' "{\"format\":1,\"plan\":[\"1.1\",\"1.2\"],\"breaks\":{\"1.1\":{\"description\":\"break one\",\"effect\":\"changes 1.2 outcome\"},\"1.2\":{\"description\":\"break two\",\"effect\":\"case 1.2 fails\"}},$records}" >"$dir/cross-case.json"
  rn_evidence baseline --file "$dir/cross-case.json" --json
  assert_eq 66 "$RN_EVIDENCE_RC" "a break that changes another case is refused ($RN_EVIDENCE_OUT)"
  assert_contains '"id":"break_not_isolated"' "$RN_EVIDENCE_OUT" 'the cross-case effect names its check'
}

t_25_31() {
  rn_fixture
  printf 'mac|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 'right\n' >"$RN_TREE/other"
  printf 't_1_1() { assert_eq good "$(<"$UG_REPO_ROOT/value")" "the value is good"; }\nt_1_2() { assert_eq right "$(<"$UG_REPO_ROOT/other")" "the other is right"; }\n' >"$RN_TREE/tests/small.bash"
  printf '%s\n' '@ 1.1 value' '-good' '+bad' '' '@ 1.2 other' '-right' '+wrong' >"$RN_TREE/tests/breaks/edits"
  rn_ci local-mac
  assert_eq 0 "$rn_rc" "a two-test run with two breaks passes ($rn_out)"
  assert_eq $'ok 1.1\nok 1.2' "$(sort "$rn_run/tests")" 'each test passes once'
  assert_eq $'caught 1.1\ncaught 1.2' "$(sort "$rn_run/breaks")" 'each break is caught once'
  assert_contains 'tests passed: 2' "$(rn_file summary)" 'the summary counts both tests'
  assert_contains 'breaks caught: 2' "$(rn_file summary)" 'the summary counts both breaks'
  assert_contains 'tests start ' "$(rn_file phases)" 'the phase ledger records the test phase start'
  assert_contains 'tests end 0 ' "$(rn_file phases)" 'the phase ledger records the test phase end'
  assert_contains 'breaks start ' "$(rn_file phases)" 'the phase ledger records the break phase start'
  assert_contains 'breaks end 0 ' "$(rn_file phases)" 'the phase ledger records the break phase end'
  assert_eq complete "$(rn_file complete)" 'the run records that it completed'
  assert_contains 'mac: 2 tests passed and 2 breaks were caught' "$rn_out" 'the run reports both tests and both breaks'
  assert_eq '' "$(rn_file failures)$(rn_file errors)" 'a good run has no failures and no errors'
}

t_25_28() {
  rn_fixture
  printf 'mac|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  kill -KILL 0\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  rn_ci local-mac
  assert_eq 66 "$rn_rc" "a test with no result is refused ($rn_out)"
  assert_contains 'missing 1.1' "$(rn_file errors)" 'the missing result names the test'
  assert_contains 'the test did not report a result' "$(rn_file errors)" 'the missing result says why'
  assert_contains 'run: 1.1 did not report a result' "$(rn_file log)" 'the log names the missing result'
  assert_eq '' "$(rn_file failures)" 'a missing result is not a failure'
  assert_contains 'tests end 66 ' "$(rn_file phases)" 'the phase ledger records the missing exit code'
  [[ $(rn_file phases) != *'breaks start'* ]] || fail 'the breaks phase must not start after a missing result'
  assert_contains 'results missing: 1' "$(rn_file summary)" 'the summary counts the missing result'
  assert_contains 'exit code: 66 (missing)' "$(rn_file summary)" 'the summary names the missing exit code'
}

t_25_29() {
  rn_fixture
  printf 'linux|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\nok 1.2\nok 1.3\n' >"$RN_BASE/linux/one-run/tests"
  printf 'caught 1.1\ncaught 1.2\n' >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 66 "$rn_rc" "an extra recorded test is refused ($rn_out)"
  assert_contains 'missing tests/ci final' "$(rn_file errors)" 'the extra result is reported'
  assert_contains 'did not run each planned test and break once' "$(rn_file errors)" 'the extra result explains the mismatch'
  assert_contains 'ok 1.3' "$(rn_file errors)" 'the mismatch names the extra test id'
  assert_eq '' "$(rn_file failures)" 'an extra result is not a failure'
  assert_eq '' "$(rn_file tests)" 'the refused artifact is not copied into the run'
  assert_contains 'results missing: 1' "$(rn_file summary)" 'the summary counts the missing result'
}

t_25_30() {
  rn_fixture
  printf 'linux|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\nok 1.1\nok 1.2\n' >"$RN_BASE/linux/one-run/tests"
  printf 'caught 1.1\ncaught 1.2\n' >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 66 "$rn_rc" "a duplicated result is refused ($rn_out)"
  assert_contains 'missing tests/ci final' "$(rn_file errors)" 'the duplicate result is reported'
  assert_contains 'did not run each planned test and break once' "$(rn_file errors)" 'the duplicate result explains the mismatch'
  assert_contains 'ok 1.1' "$(rn_file errors)" 'the mismatch names the repeated test id'
  assert_eq '' "$(rn_file failures)" 'a duplicate result is not a failure'
  assert_eq '' "$(rn_file tests)" 'the refused artifact is not copied into the run'
  assert_contains 'results missing: 1' "$(rn_file summary)" 'the summary counts the missing result'
}
