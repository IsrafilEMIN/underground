# shellcheck shell=bash

pri_call() {
  (
    source "$UG_REPO_ROOT/tests/prove-recovery" || exit 90
    "$@"
  )
}

pri_manifest() {
  local sha=$1
  printf 'archive %s\nkind bin\nstrip 0\nprogram omp\nfolder .\nruns ./omp\n%s  ./omp\n' "$sha" "$sha"
}

pri_fixture() {
  local base
  base=$(cd -P "$1" 2>/dev/null && pwd -P) || fail 'cannot resolve fixture base'
  PRI_T=$base
  PRI_TOOLS=$base/tools
  PRI_OMP=$PRI_TOOLS/omp
  PRI_WISH=$base/wish/tools.json
  PRI_OLD=19.8.9
  PRI_NEW=19.8.12
  mkdir -p "$PRI_OMP/$PRI_OLD" "$PRI_OMP/$PRI_NEW" "$base/wish"
  printf 'old-omp-release\n' >"$PRI_OMP/$PRI_OLD/omp"
  printf 'new-omp-release\n' >"$PRI_OMP/$PRI_NEW/omp"
  chmod 755 "$PRI_TOOLS" "$PRI_OMP" "$PRI_OMP/$PRI_OLD" "$PRI_OMP/$PRI_NEW" \
    "$PRI_OMP/$PRI_OLD/omp" "$PRI_OMP/$PRI_NEW/omp"
  PRI_OLD_SHA=$(printf 'old-omp-release\n' | _ug_sha256)
  PRI_NEW_SHA=$(printf 'new-omp-release\n' | _ug_sha256)
  pri_manifest "$PRI_OLD_SHA" >"$PRI_OMP/.manifest-$PRI_OLD"
  pri_manifest "$PRI_NEW_SHA" >"$PRI_OMP/.manifest-$PRI_NEW"
  printf 'seconds 30\narg --version\n' >"$PRI_OMP/.test-$PRI_OLD"
  printf 'seconds 30\narg --version\n' >"$PRI_OMP/.test-$PRI_NEW"
  chmod 444 "$PRI_OMP/.manifest-$PRI_OLD" "$PRI_OMP/.manifest-$PRI_NEW" \
    "$PRI_OMP/.test-$PRI_OLD" "$PRI_OMP/.test-$PRI_NEW"
  ln -s "$PRI_OLD" "$PRI_OMP/current"
  /usr/bin/ruby -rjson - "$PRI_WISH" "$PRI_OLD" "$PRI_OLD_SHA" <<'RUBY'
require 'json'
path, oldv, sha = ARGV
omp = {
  'name' => 'omp', 'version' => oldv, 'kind' => 'bin',
  'url' => 'https://example.invalid/no-download-needed', 'sha256' => sha,
  'program' => 'omp', 'strip' => 0, 'test' => ['--version'],
  'test_seconds' => 30, 'state' => 'active'
}
gh = {
  'name' => 'gh', 'version' => '2.103.3', 'kind' => 'zip',
  'url' => 'https://example.invalid/gh.zip', 'sha256' => sha,
  'program' => 'bin/gh', 'strip' => 1, 'test' => ['--version'],
  'test_seconds' => 30, 'state' => 'active'
}
File.write(path, JSON.generate('format' => 1, 'commit' => '1' * 40, 'tools' => [omp, gh]) + "\n")
RUBY
  chmod 644 "$PRI_WISH"
}

t_47_81() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  local rc=0 out
  out=$(pri_call pr_validate_retained_omp "$PRI_TOOLS" "$PRI_WISH" \
    "$PRI_OLD" "$PRI_OLD_SHA" "$PRI_NEW" "$PRI_NEW_SHA" "$(/usr/bin/id -u)" 2>&1) || rc=$?
  assert_eq 0 "$rc" "a valid retained OMP pair is accepted ($out)"
}

t_47_82() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  printf 'tampered\n' >"$PRI_OMP/$PRI_OLD/omp"
  local rc=0 out
  out=$(pri_call pr_validate_retained_omp "$PRI_TOOLS" "$PRI_WISH" \
    "$PRI_OLD" "$PRI_OLD_SHA" "$PRI_NEW" "$PRI_NEW_SHA" "$(/usr/bin/id -u)" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a changed retained binary is refused'
  assert_contains 'does not match retained release' "$out" 'the refusal names the retained digest'
}

t_47_83() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  rm -f "$PRI_OMP/current"
  ln -s "$PRI_NEW" "$PRI_OMP/current"
  local rc=0 out
  out=$(pri_call pr_validate_retained_omp "$PRI_TOOLS" "$PRI_WISH" \
    "$PRI_OLD" "$PRI_OLD_SHA" "$PRI_NEW" "$PRI_NEW_SHA" "$(/usr/bin/id -u)" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a changed current selection is refused'
  assert_contains 'current link' "$out" 'the refusal names the current link'
}

t_47_84() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  local out rc=0
  out=$(pri_call pr_render_tools_yml "$PRI_WISH" "$PRI_T/tools.yml" "$PRI_OLD" 2>&1) || rc=$?
  assert_eq 0 "$rc" "tools.yml rendering succeeds ($out)"
  /usr/bin/ruby -ryaml - "$PRI_T/tools.yml" <<'RUBY' || fail 'tools.yml lost the retained entries'
require 'yaml'
doc = YAML.safe_load(File.read(ARGV[0]))
abort unless doc.is_a?(Hash) && doc['format'] == 1 && doc['tools'].is_a?(Array)
abort unless doc['tools'].length == 2
omp = doc['tools'].find { |t| t['name'] == 'omp' }
gh = doc['tools'].find { |t| t['name'] == 'gh' }
abort unless omp && omp['version'] == '19.8.9' && omp['state'] == 'active'
abort unless gh && gh['version'] == '2.103.3' && gh['program'] == 'bin/gh'
RUBY
}

t_47_85() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  printf '{"format":1,"commit":"%s","tools":[{"name":"omp","version":"19.8.12","kind":"bin","url":"https://example.invalid/x","sha256":"%s","program":"omp","strip":0,"test":["--version"],"test_seconds":30,"state":"active"}]}\n' \
    "$(printf '2%.0s' {1..40})" "$PRI_NEW_SHA" >"$PRI_WISH"
  local rc=0 out
  out=$(pri_call pr_render_tools_yml "$PRI_WISH" "$PRI_T/tools.yml" "$PRI_OLD" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'tools.yml refuses a wish that no longer selects the retained release'
  assert_contains "does not select omp@$PRI_OLD" "$out" 'the refusal names the missing selection'
}

t_47_86() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  local token=abcdef0123456789abcdef0123456789
  local tool=omp
  local root=/private/tmp/ug-prove-recovery.AbCd1234
  local stage=$UG_TMPDIR/config-stage
  local rc=0 out
  out=$(pri_call pr_write_proof_config "$stage" "$root" "$tool" underground \
    "$PRI_OLD" "$PRI_NEW" "$PRI_OLD_SHA" "$PRI_NEW_SHA" "$token" 2>&1) || rc=$?
  assert_eq 0 "$rc" "the isolated proof config is generated ($out)"
  local places=$stage/places.yml
  local trial=$stage/trial.sh
  local driver=$stage/trial-driver.rb
  local extension=$stage/append-turn.mjs
  assert_contains "state:" "$(<"$places")" 'places.yml declares the data boundary kind'
  assert_contains ".local/state/ug-data/$tool/sessions" "$(<"$places")" 'places.yml declares the unique data boundary'
  assert_contains "trial:" "$(<"$places")" 'places.yml declares the trial check'
  [[ $(<"$places") != *stateless* ]] || fail 'the stateful OMP proof must not be marked stateless'
  assert_contains "exec /usr/bin/ruby" "$(<"$trial")" 'trial.sh uses the system Ruby driver'
  assert_contains "omp/$PRI_NEW" "$(<"$trial")" 'trial.sh pins the candidate version output'
  assert_contains "synthetic-recovery-appended-turn-$token" "$(<"$extension")" 'the extension appends the unique test turn'
  [[ $(<"$driver") != *--test-mode* && $(<"$trial") != *--test-mode* ]] || fail 'the proof config uses optional test flags'
  /bin/sh -n "$trial" || fail 'the generated trial shell script has invalid syntax'
  /usr/bin/ruby -c "$driver" >/dev/null || fail 'the generated trial driver has invalid Ruby syntax'
  assert_eq 600 "$(ug_mode "$places")" 'places.yml is owner only'
  assert_eq 755 "$(ug_mode "$trial")" 'trial.sh is executable'
  assert_eq 444 "$(ug_mode "$driver")" 'trial-driver.rb is read only'
  assert_eq 444 "$(ug_mode "$extension")" 'append-turn.mjs is read only'
}

t_47_87() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  local token=abcdef0123456789abcdef0123456789
  local stage=$UG_TMPDIR/bad-tool
  local rc=0 out
  out=$(pri_call pr_write_proof_config "$stage" /private/tmp/ug-prove-recovery.AbCd1234 \
    'Bad/Name' underground "$PRI_OLD" "$PRI_NEW" "$PRI_OLD_SHA" "$PRI_NEW_SHA" "$token" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'an unsafe tool name is refused'
  assert_contains 'tool name is not safe' "$out" 'the refusal names the tool'
  [[ ! -e $stage ]] || fail 'refused generation left a stage folder'
  rc=0
  out=$(pri_call pr_write_proof_config "$stage" /private/tmp/ug-prove-recovery.AbCd1234 \
    gh underground "$PRI_OLD" "$PRI_NEW" "$PRI_OLD_SHA" "$PRI_NEW_SHA" "$token" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'another real tool name is refused'
  assert_contains 'tool name is not safe' "$out" 'the other-tool refusal names the tool'
  [[ ! -e $stage ]] || fail 'refused generation left a stage folder after the other-tool refusal'
  rc=0
  out=$(pri_call pr_write_proof_config "$stage" /private/tmp/ug-prove-recovery.AbCd1234 \
    omp underground "$PRI_OLD" latest \
    "$PRI_OLD_SHA" "$PRI_NEW_SHA" "$token" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a non-exact version is refused'
  [[ ! -e $stage ]] || fail 'refused generation left a stage folder after the version refusal'
}

t_47_88() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  local base=$UG_TMPDIR/daemon
  local tool=omp
  local commit=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  mkdir -p "$base/owner" "$base/wish"
  chmod 700 "$base/owner"
  chmod 755 "$base/wish"
  local rc=0 out
  out=$(pri_call pr_write_daemon_selection "$base/owner" "$base/wish" "$commit" \
    "$tool" "$PRI_NEW" "$PRI_NEW_SHA" 2>&1) || rc=$?
  assert_eq 0 "$rc" "the daemon selection fixture is written ($out)"
  assert_eq 700 "$(ug_mode "$base/owner/places")" 'owner places folder is owner only'
  assert_eq 600 "$(ug_mode "$base/owner/places/$commit.json")" 'owner manifest is owner only'
  assert_eq 644 "$(ug_mode "$base/wish/tools.json")" 'wish is owner readable'
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rtools -rjson -rdigest - "$base" "$commit" "$tool" <<'RUBY' 2>&1
require 'tools'
require 'json'
require 'digest'
root, commit, tool = ARGV
wish = UG::Tools.read_wish(root)
abort 'wish did not parse' unless wish.is_a?(Array)
doc = wish[0]
abort 'wish commit' unless doc['commit'] == commit
entry = doc['tools'].find { |t| t['name'] == tool }
abort 'wish entry' unless entry && entry['version'] == '19.8.12' && entry['state'] == 'active'
request = Digest::SHA256.hexdigest(JSON.generate(entry))
manifest = JSON.parse(File.read(File.join(root, 'owner', 'places', "#{commit}.json")))
abort 'manifest shape' unless manifest['format'] == 1 && manifest['commit'] == commit
item = manifest['tools'].find { |t| t['name'] == tool }
abort 'manifest request' unless item && item['version'] == '19.8.12' &&
  item['state'] == 'active' && item['request'] == request
puts 'ok'
RUBY
  ) || rc=$?
  assert_eq 0 "$rc" "the selection digest matches the normalized wish ($out)"
  assert_contains 'ok' "$out" 'the normalized wish request matches the owner manifest'
}

t_47_89() {
  ug_mktemp_dir
  local tool=omp
  local old=19.8.9 new=19.8.12
  local commit=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  local request=$(printf 'f%.0s' {1..64})
  local good=$UG_TMPDIR/result.json
  /usr/bin/ruby -rjson - "$good" "$tool" "$old" "$new" "$commit" "$request" <<'RUBY'
require 'json'
path, tool, oldv, newv, commit, request = ARGV
doc = {
  'format' => 1, 'commit' => commit, 'at' => '2026-12-30T00:00:00Z', 'state' => 'done', 'text' => '',
  'tools' => [{
    'name' => tool, 'version' => newv, 'exit' => 2,
    'text' => "staged #{tool}@#{newv}; protect data and run the trial with ug-recover",
    'active_version' => oldv, 'stage' => 'recovery', 'error' => 'trial-required',
    'action' => 'prepare, protect, try and accept with ug-recover',
    'retry' => 'next-look', 'request' => request,
    'requested_at' => '2026-12-30T00:00:00Z', 'failed_at' => '2026-12-30T00:00:00Z'
  }]
}
File.write(path, JSON.generate(doc) + "\n")
RUBY
  chmod 644 "$good"
  local rc=0 out
  out=$(pri_call pr_assert_daemon_staged "$good" "$tool" "$old" "$new" "$commit" 2>&1) || rc=$?
  assert_eq 0 "$rc" "a staged daemon result is accepted ($out)"
  /usr/bin/ruby -rjson - "$good" "$UG_TMPDIR/bad-result.json" <<'RUBY'
require 'json'
doc = JSON.parse(File.read(ARGV[0]))
doc['tools'][0]['stage'] = 'protected'
File.write(ARGV[1], JSON.generate(doc) + "\n")
RUBY
  chmod 644 "$UG_TMPDIR/bad-result.json"
  rc=0
  out=$(pri_call pr_assert_daemon_staged "$UG_TMPDIR/bad-result.json" "$tool" "$old" "$new" "$commit" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a result that is not staged for trial is refused'
  assert_contains 'not staged for recovery trial' "$out" 'the refusal names the missing staged result'
}

t_47_90() {
  ug_mktemp_dir
  local tool=omp
  local old=19.8.9 new=19.8.12
  local digest=$(printf 'a%.0s' {1..64})
  local meta=$UG_TMPDIR/recovery.json
  printf '{"format":1,"tools":{"%s":{"running":"%s","accepted":"%s","pending":"%s","stage":"trial","trial_digest":"%s","pairs":["%s"]}}}\n' \
    "$tool" "$new" "$old" "$new" "$digest" "$old" >"$meta"
  local rc=0 out
  out=$(pri_call pr_assert_metadata "$meta" "$tool" "$old" "$new" trial "$digest" 2>&1) || rc=$?
  assert_eq 0 "$rc" "the trial metadata is accepted ($out)"
  printf '{"format":1,"tools":{"%s":{"running":"%s","accepted":"%s","held":"%s","failed":["%s"],"pairs":["%s"]}}}\n' \
    "$tool" "$old" "$old" "$new" "$new" "$old" >"$meta"
  rc=0
  out=$(pri_call pr_assert_metadata "$meta" "$tool" "$old" "$new" reverted "" 2>&1) || rc=$?
  assert_eq 0 "$rc" "the restored metadata is accepted ($out)"
  local failed=$UG_TMPDIR/failed
  mkdir -p "$failed"
  pri_failed_map "$failed"
  printf '{"message":{"role":"user","content":"synthetic-recovery-prior-tok-one"}}\n{"custom_message":{"content":"synthetic-recovery-appended-turn-tok"}}\n' >"$failed/one.jsonl"
  printf '{"message":{"role":"user","content":"synthetic-recovery-prior-tok-two"}}\n{"custom_message":{"content":"synthetic-recovery-appended-turn-tok"}}\n' >"$failed/two.jsonl"
  printf '{"tool":"omp-proof-test","version":"19.8.12","sessions":[{"session":"one","append_ms":1,"reopen_ms":2,"messages":2},{"session":"two","append_ms":3,"reopen_ms":4,"messages":2}],"total_ms":9}\n' >"$failed/trial-timings.json"
  rc=0
  out=$(pri_call pr_verify_failed_bundle "$failed" \
    synthetic-recovery-appended-turn-tok synthetic-recovery-prior-tok- 2>&1) || rc=$?
  assert_eq 0 "$rc" "the preserved trial work and timings are accepted ($out)"
  printf '{"message":{"role":"user","content":"synthetic-recovery-prior-tok-one"}}\n' >"$failed/one.jsonl"
  rc=0
  out=$(pri_call pr_verify_failed_bundle "$failed" \
    synthetic-recovery-appended-turn-tok synthetic-recovery-prior-tok- 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a failed session without the appended turn is refused'
  assert_contains 'lacks appended turn' "$out" 'the refusal names the missing appended turn'
}

t_47_91() {
  ug_mktemp_dir
  pri_fixture "$UG_TMPDIR"
  local state=$UG_TMPDIR/state.json
  local result=$UG_TMPDIR/result.json
  printf '{"format":1,"wish":"key","commit":"cccccccccccccccccccccccccccccccccccccccc","at":"2026-12-30T00:00:00Z","state":"done","text":"","tools":[{"name":"omp","version":"19.8.9","exit":0,"text":""}]}\n' >"$state"
  printf '{"format":1,"commit":"cccccccccccccccccccccccccccccccccccccccc","at":"2026-12-30T00:00:00Z","state":"done","tools":[{"name":"omp","version":"19.8.9","exit":0,"text":""}]}\n' >"$result"
  local before after rc=0 out
  before=$(pri_call pr_snapshot_retained "$PRI_TOOLS" "$PRI_WISH" "$state" "$result") || fail 'cannot snapshot retained fixture'
  after=$(pri_call pr_snapshot_retained "$PRI_TOOLS" "$PRI_WISH" "$state" "$result") || fail 'cannot repeat retained snapshot'
  pri_call pr_assert_equal_retained "$before" "$after" || fail 'identical retained snapshots compare equal'
  printf 'changed\n' >"$PRI_OMP/$PRI_NEW/omp"
  after=$(pri_call pr_snapshot_retained "$PRI_TOOLS" "$PRI_WISH" "$state" "$result") || fail 'cannot snapshot changed fixture'
  out=$(pri_call pr_assert_equal_retained "$before" "$after" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a changed retained release is reported'
  assert_contains 'tool selection or state changed' "$out" 'the refusal explains the retained change'
}

t_47_92() {
  ug_mktemp_dir
  local good=$UG_TMPDIR/ug-prove-recovery.AbCd1234
  local rc=0 out
  PR_PROOF_PREFIX=$UG_TMPDIR/ug-prove-recovery.
  export PR_PROOF_PREFIX
  out=$(pri_call pr_check_proof_root_path "$good" 2>&1) || rc=$?
  assert_eq 0 "$rc" "a safe proof root path is accepted ($out)"
  rc=0
  out=$(pri_call pr_check_proof_root_path "$UG_TMPDIR/ug-prove-recovery.bad/suffix" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a proof root suffix with a path separator is refused'
  assert_contains 'refusing proof root suffix' "$out" 'the refusal names the path suffix'
  local repo=$UG_TMPDIR/repo
  local installed=$UG_TMPDIR/installed
  mkdir -p "$repo/core/bin" "$repo/core/lib" "$installed/bin" "$installed/lib"
  for f in bin/ug-recover bin/ug-tools bin/ug-install-tool lib/tools-service.rb lib/install-tool.bash lib/base.bash \
    lib/recovery.rb lib/sync.rb lib/tools.rb lib/places.rb lib/exit-codes; do
    printf 'same %s\n' "$f" >"$repo/core/$f"
    cp "$repo/core/$f" "$installed/$f"
  done
  chmod 755 "$installed/bin/ug-recover"
  rc=0
  out=$(pri_call pr_check_installed_recovery "$installed" "$repo" 2>&1) || rc=$?
  assert_eq 0 "$rc" "matching installed recovery files are accepted ($out)"
  printf 'changed\n' >"$installed/lib/install-tool.bash"
  rc=0
  out=$(pri_call pr_check_installed_recovery "$installed" "$repo" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a different installed staging chain is refused'
  assert_contains 'install-tool.bash' "$out" 'the mismatch names the installer'
  cp "$repo/core/lib/install-tool.bash" "$installed/lib/install-tool.bash"
  printf 'changed\n' >"$installed/lib/recovery.rb"
  rc=0
  out=$(pri_call pr_check_installed_recovery "$installed" "$repo" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'an installed recovery library that differs is refused'
  assert_contains 'does not match the reviewed checkout' "$out" 'the refusal names the mismatch'
}

pri_failed_map() {
  local dir=$1
  /usr/bin/ruby -rjson - "$dir/prior-sessions.json" <<'RUBY'
require 'json'
rows = [
  { 'label' => 'one', 'id' => 'one', 'marker' => 'synthetic-recovery-prior-tok-one' },
  { 'label' => 'two', 'id' => 'two', 'marker' => 'synthetic-recovery-prior-tok-two' }
]
File.write(ARGV[0], JSON.generate('format' => 1, 'sessions' => rows) + "\n")
RUBY
}

pri_failed_marker() {
  local file=$1 marker=$2
  printf '%s\n%s\n' \
    "{\"message\":{\"role\":\"user\",\"content\":\"$marker\"}}" \
    '{"custom_message":{"content":"synthetic-recovery-appended-turn-tok"}}' >"$file"
}

pri_failed_timings() {
  local file=$1
  {
    printf '{"tool":"omp-proof-test","version":"19.8.12","sessions":['
    printf '{"session":"one","append_ms":1,"reopen_ms":2,"messages":2},'
    printf '{"session":"two","append_ms":3,"reopen_ms":4,"messages":2}],'
    printf '"total_ms":9}\n'
  } >"$file"
}

t_47_97() {
  ug_mktemp_dir
  local failed=$UG_TMPDIR/failed
  mkdir -p "$failed"
  pri_failed_map "$failed"
  pri_failed_marker "$failed/one.jsonl" synthetic-recovery-prior-tok-one
  pri_failed_marker "$failed/two.jsonl" synthetic-recovery-prior-tok-two
  pri_failed_timings "$failed/trial-timings.json"
  local rc=0 out
  out=$(pri_call pr_verify_failed_bundle "$failed" \
    synthetic-recovery-appended-turn-tok synthetic-recovery-prior-tok- 2>&1) || rc=$?
  assert_eq 0 "$rc" "the matched session markers are accepted ($out)"
  pri_failed_marker "$failed/one.jsonl" synthetic-recovery-prior-tok-two
  pri_failed_marker "$failed/two.jsonl" synthetic-recovery-prior-tok-one
  rc=0
  out=$(pri_call pr_verify_failed_bundle "$failed" \
    synthetic-recovery-appended-turn-tok synthetic-recovery-prior-tok- 2>&1) || rc=$?
  assert_eq 1 "$rc" 'a failed session carrying the other session prior marker is refused'
  assert_contains 'lacks its own prior marker' "$out" 'the refusal names the session prior marker'
}
