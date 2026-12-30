# shellcheck shell=bash

tf_isolated_fixture() {
  local now
  now=$(date +%s)
  g65_make_root "$G65/restored"
  /usr/bin/sqlite3 "$G65/restored/data/sessions.db" <<'SQL' >/dev/null || fail 'cannot make the isolated store'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  g65_put_mode "$G65/restored/data/journal.jsonl" $'{"op":"begin"}\n{"op":"commit"}\n' 0600
  g65_scan_now "$G65/restored" "$G65/manifest.json" "$now" "$((now - 10 * 86400))"
  g65_evidence "$G65/manifest.json" "$G65/evidence.json" "$now"
  cat >"$G65/reopen-program" <<'SH'
#!/bin/sh
set -eu
[ -f "$HOME/data/journal.jsonl" ]
/usr/bin/sqlite3 "$HOME/data/sessions.db" 'select text from turns;' >/dev/null
SH
  chmod +x "$G65/reopen-program" || fail 'cannot open the reopen program'
  mkdir -p "$G65/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$G65/driver-home" || fail 'cannot close the driver home'
}

tf_workflow_wal_fixture() {
  local now i
  now=$(date +%s)
  g65_make_root "$G65/restored"
  local db=$G65/restored/data/sessions.db
  mkfifo "$G65/hold.in" || fail 'cannot make the WAL holder pipe'
  /usr/bin/sqlite3 "$db" <"$G65/hold.in" >"$G65/hold.out" 2>&1 &
  TF_HOLDER=$!
  exec 3>"$G65/hold.in"
  printf '%s\n' 'pragma journal_mode=wal;' 'pragma wal_autocheckpoint=0;' \
    'create table turns(n integer primary key, text text not null);' \
    "insert into turns values(1, 'one');" \
    ".system touch '$G65/wal-ready'" >&3
  for ((i = 0; i < 100; i++)); do
    [[ -e $G65/wal-ready ]] && break
    sleep 0.05
  done
  [[ -e $G65/wal-ready ]] || fail "the WAL writer did not start: $(<"$G65/hold.out")"
  g65_scan_now "$G65/restored" "$G65/manifest.json" "$now" "$((now - 10 * 86400))"
  g65_evidence "$G65/manifest.json" "$G65/evidence.json" "$now"
  cat >"$G65/workflow" <<'SH'
#!/bin/sh
exit 1
SH
  chmod +x "$G65/workflow" || fail 'cannot open the workflow stub'
  mkdir -p "$G65/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$G65/driver-home" || fail 'cannot close the driver home'
}

tf_login_fixture() {
  local now
  now=$(date +%s)
  mkdir -p "$G65/restored-home" || fail 'cannot make the restored home'
  chmod 700 "$G65/restored-home" || fail 'cannot close the restored home'
  g65_retire_payload "$G65/evidence.json" "$now"
  g65_mutate "$G65/evidence.json" \
    $'doc["restore"]["reauthorization"] = {"credential_references" => ["ssh:github", "keychain:tern"], "credential_values_copied" => false, "session_copied" => false, "old_account_preserved" => true}'
  cat >"$G65/login-probe" <<'SH'
#!/bin/sh
exit 1
SH
  chmod +x "$G65/login-probe" || fail 'cannot open the login probe'
  mkdir -p "$G65/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$G65/driver-home" || fail 'cannot close the driver home'
}

t_65_44() {
  g65_new
  tf_isolated_fixture
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-isolated-restore.sh" \
    --restored "$G65/restored" --manifest "$G65/manifest.json" --evidence "$G65/evidence.json" \
    --program "$G65/reopen-program" --old-home "$G65/old-home-absent" \
    --old-account 'ug-absent-old-account' --backup-source "$G65/old-backup-absent" \
    >"$out" 2>&1 || rc=$?
  assert_eq 0 "$rc" "the isolated restore proof passes: $(<"$out")"
  assert_contains 'PASS C14.55 isolated_restore_without_original' "$(<"$out")" \
    'the isolated restore proof reports its case'
}

t_65_45() {
  g65_new
  tf_isolated_fixture
  local out=$G65/out rc=0 me
  me=$(id -un)
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-isolated-restore.sh" \
    --restored "$G65/restored" --manifest "$G65/manifest.json" --evidence "$G65/evidence.json" \
    --program "$G65/reopen-program" --old-home "$G65/old-home-absent" \
    --old-account "$me" >"$out" 2>&1 || rc=$?
  assert_eq 77 "$rc" "the isolated restore proof skips while the old account exists: $(<"$out")"
  assert_contains 'still exists' "$(<"$out")" 'the old-account precondition names the active account'
}

t_65_46() {
  g65_new
  tf_isolated_fixture
  cat >"$G65/reopen-program" <<'SH'
#!/bin/sh
set -eu
printf 'changed\n' >"$HOME/data/changed.txt"
SH
  chmod +x "$G65/reopen-program" || fail 'cannot open the writing program'
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-isolated-restore.sh" \
    --restored "$G65/restored" --manifest "$G65/manifest.json" --evidence "$G65/evidence.json" \
    --program "$G65/reopen-program" --old-home "$G65/old-home-absent" \
    --old-account 'ug-absent-old-account' >"$out" 2>&1 || rc=$?
  assert_eq 1 "$rc" "the isolated restore proof refuses a changed restored root: $(<"$out")"
  assert_contains 'changed the restored root' "$(<"$out")" \
    'the changed-root refusal names the restored root'
}

t_65_47() {
  g65_new
  tf_workflow_wal_fixture
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-workflow-restore.sh" \
    --restored "$G65/restored" --manifest "$G65/manifest.json" --evidence "$G65/evidence.json" \
    --workflow "$G65/workflow" --missing-link "$G65/missing-link" >"$out" 2>&1 || rc=$?
  exec 3>&-
  wait "$TF_HOLDER" 2>/dev/null || true
  assert_eq 0 "$rc" "the workflow restore proof reopens committed WAL rows: $(<"$out")"
  assert_contains 'PASS C14.58 workflow_failure_blocks_restore' "$(<"$out")" \
    'the workflow restore proof reports its case'
}

t_65_48() {
  g65_new
  tf_login_fixture
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-restored-login.sh" \
    --restored-home "$G65/restored-home" --evidence "$G65/evidence.json" \
    --login-probe "$G65/login-probe" >"$out" 2>&1 || rc=$?
  assert_eq 0 "$rc" "the restored login proof passes: $(<"$out")"
  assert_contains 'PASS C14.67 restored_login_requires_reauthorization' "$(<"$out")" \
    'the restored login proof reports its case'
}

t_65_49() {
  g65_new
  tf_login_fixture
  g65_mutate "$G65/evidence.json" $'doc["restore"].delete("reauthorization")'
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-restored-login.sh" \
    --restored-home "$G65/restored-home" --evidence "$G65/evidence.json" \
    --login-probe "$G65/login-probe" >"$out" 2>&1 || rc=$?
  assert_eq 1 "$rc" "the restored login proof refuses missing reauthorization: $(<"$out")"
  assert_contains 'no credential references' "$(<"$out")" \
    'the missing reauthorization refusal names credential references'
}

t_65_50() {
  g65_new
  local now old=$G65/old new=$G65/new manifest=$G65/manifest.json evidence=$G65/evidence.json
  now=$(date +%s)
  local inactive=$((now - 31 * 86400))
  g65_make_root "$old"
  cp -R "$old" "$new" || fail 'cannot copy the new account root'
  g65_put "$new/data/newer.txt" $'new work\n'
  g65_scan_now "$old" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the expired hold evidence'
path, now, inactive = ARGV
now = now.to_i
inactive = inactive.to_i
doc = JSON.parse(File.read(path))
doc['old_account'] = 'alice-old'
doc['handovers'] = [inactive]
doc['inactive_since'] = inactive
doc['switch_complete'] = true
doc['independent_operation'] = true
doc['unresolved_failures'] = []
doc['backup']['verified_at'] = now - (30 * 86_400)
doc['restore']['accepted_at'] = now - (25 * 86_400)
File.write(path, JSON.generate(doc))
RUBY
  mkdir -p "$G65/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$G65/driver-home" || fail 'cannot close the driver home'
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-expired-hold-fallback.sh" \
    --manifest "$manifest" --evidence "$evidence" --old-root "$old" --new-root "$new" \
    >"$out" 2>&1 || rc=$?
  assert_eq 0 "$rc" "the expired hold fallback proof passes: $(<"$out")"
  assert_contains 'PASS C14.62 expired_hold_fallback_available' "$(<"$out")" \
    'the expired hold fallback proof reports its case'
}

t_65_51() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json
  now=$(date +%s)
  g65_make_root "$root"
  ln -s /Users/alice-old/.omp/agent "$root/data/old-link" || fail 'cannot make the old symlink'
  local inactive=$((now - 40 * 86400))
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the symlink retirement evidence'
path, now, inactive = ARGV
now = now.to_i
inactive = inactive.to_i
doc = JSON.parse(File.read(path))
doc['old_account'] = 'alice-old'
doc['handovers'] = [inactive]
doc['inactive_since'] = inactive
doc['switch_complete'] = true
doc['independent_operation'] = true
doc['unresolved_failures'] = []
doc['backup']['verified_at'] = now - (35 * 86_400)
doc['restore']['accepted_at'] = now - (30 * 86_400)
doc['approval'] = {
  'action' => 'remove', 'account' => 'alice-old',
  'sha256' => doc['backup']['sha256'], 'approved_at' => now - 86_400
}
File.write(path, JSON.generate(doc))
RUBY
  local before
  before=$(tree_digest "$root")
  g65_inv retire --manifest "$manifest" --root "$root" --evidence "$evidence" --now "$now" --json
  assert_eq 76 "$G65_RC" "the old symlink target blocks retirement ($G65_OUT $G65_ERR)"
  assert_eq old_dependency "$(g65_jget "$G65_OUT" id)" 'the old symlink refusal names the dependency'
  assert_eq "$before" "$(tree_digest "$root")" 'the old symlink refusal keeps the root intact'
}

t_65_52() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json bad=$G65/bad.json
  now=$(date +%s)
  local inactive=$((now - 31 * 86400))
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the approved tick evidence'
path, now, inactive = ARGV
now = now.to_i
inactive = inactive.to_i
doc = JSON.parse(File.read(path))
doc['old_account'] = 'alice-old'
doc['handovers'] = [inactive]
doc['inactive_since'] = inactive
doc['switch_complete'] = true
doc['independent_operation'] = true
doc['unresolved_failures'] = []
doc['backup']['verified_at'] = now - (30 * 86_400)
doc['restore']['accepted_at'] = now - (25 * 86_400)
doc['approval'] = {
  'action' => 'remove', 'account' => 'alice-old',
  'sha256' => doc['backup']['sha256'], 'approved_at' => now - 3600
}
File.write(path, JSON.generate(doc))
RUBY
  g65_inv maintenance tick --manifest "$manifest" --evidence "$evidence" --root "$root" \
    --now "$now" --json
  assert_eq 0 "$G65_RC" "the valid maintenance tick succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" owner_approval)" 'the valid approval is recognized'
  assert_eq true "$(g65_jget "$G65_OUT" approved)" 'the valid approval reports approved'
  cp "$evidence" "$bad" || fail 'cannot copy the tick evidence'
  g65_mutate "$bad" $'doc["approval"]["extra"] = "not allowed"'
  g65_inv maintenance tick --manifest "$manifest" --evidence "$bad" --root "$root" \
    --now "$now" --json
  assert_eq 0 "$G65_RC" "the extra approval field tick still succeeds ($G65_OUT $G65_ERR)"
  assert_eq false "$(g65_jget "$G65_OUT" owner_approval)" 'the extra approval field is not an approval'
  assert_eq false "$(g65_jget "$G65_OUT" approved)" 'the extra approval field is not approved'
  assert_eq false "$(g65_jget "$G65_OUT" remove)" 'the extra approval field removes nothing'
}

t_65_53() {
  g65_new
  local now root=$G65/restored manifest=$G65/manifest.json evidence=$G65/evidence.json
  now=$(date +%s)
  g65_make_root "$root"
  /usr/bin/sqlite3 "$root/data/sessions.db" <<'SQL' >/dev/null || fail 'cannot make the workflow store'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  cat >"$G65/workflow" <<'SH'
#!/bin/sh
exit 0
SH
  chmod +x "$G65/workflow" || fail 'cannot open the passing workflow stub'
  mkdir -p "$G65/driver-home" || fail 'cannot make the driver home'
  chmod 700 "$G65/driver-home" || fail 'cannot close the driver home'
  local out=$G65/out rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G65/driver-home" TMPDIR="$G65" \
    "$UG_REPO_ROOT/tests/proof-drivers/c14-workflow-restore.sh" \
    --restored "$root" --manifest "$manifest" --evidence "$evidence" \
    --workflow "$G65/workflow" --missing-link "$G65/missing-link" >"$out" 2>&1 || rc=$?
  assert_eq 1 "$rc" "the workflow restore proof refuses a passing workflow: $(<"$out")"
  assert_contains 'the restored workflow succeeded with the missing config link absent' "$(<"$out")" \
    'the passing workflow refusal names the missing link'
}

t_65_54() {
  g65_new
  local now payload=$G65/payload.json variant=$G65/variant.json
  now=$(date +%s)
  g65_retire_payload "$payload" "$now"
  g65_mutate "$payload" \
    $'doc["items"].find { |i| i["method"] == "exclude" }["replacement"] = "restore /Users/alice-old/.config from old backup"'
  g65_retire_check retire "$payload"
  assert_eq 76 "$G65_RC" "the old dependency in an exclusion is refused ($G65_ERR)"
  assert_contains 'old dependency' "$G65_ERR" 'the exclusion old dependency names the check'
  cp "$payload" "$variant" || fail 'cannot copy the exclusion payload'
  /usr/bin/ruby -rjson - "$variant" <<'RUBY' || fail 'cannot repair the exclusion replacement'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['items'].find { |i| i['method'] == 'exclude' }['replacement'] = 'client rebuilds the cache'
File.write(path, JSON.generate(doc))
RUBY
  g65_retire_check retire "$variant"
  assert_eq 0 "$G65_RC" "the repaired exclusion replacement passes ($G65_ERR)"
}
