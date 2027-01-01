# shellcheck shell=bash

c08_h3_sqlite_fixture() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  printf 'session one\n' >"$sessions/history" || fail 'cannot write the SQLite session history'
  printf 'index one\n' >"$sessions/index" || fail 'cannot write the SQLite session index'
  chmod 644 "$sessions/history" "$sessions/index" || fail 'cannot protect the SQLite session files'
  /usr/bin/sqlite3 "$sessions/state.db" <<'SQL' >/dev/null || fail 'cannot make the SQLite session database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1,'one');
SQL
  c08_write_trial_sqlite "$C08_ROOT/config/$C08_COMMIT/trial.sh" ok
}

t_47_58() {
  c08_h3_sqlite_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local live=$sessions/state.db pair db pair_json
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite prepare runs for the corrupt snapshot case ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite protect runs for the corrupt snapshot case ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite try runs for the corrupt snapshot case ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the SQLite trial switches the consumer'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the SQLite trial reaches the trial stage'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" 'the trial leaves the live row intact'

  pair=$(c08_pair_path 1.0.0) || fail 'the SQLite rollback pair is missing'
  db=$pair/data/.local/state/ug-data/demo/sessions/state.db
  chmod 600 "$db" || fail 'cannot make the snapshot database writable'
  printf 'truncated' >"$db" || fail 'cannot damage the snapshot database'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "a damaged snapshot database refuses revert ($C08_OUT)"
  assert_contains 'snapshot verification' "$C08_OUT" 'the damaged snapshot refusal is named'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the damaged snapshot refusal keeps B current'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" \
    'the damaged snapshot refusal leaves the live row intact'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the damaged snapshot records the restoring block'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the damaged snapshot refusal keeps the trial pending'
  c08_run recover --tool demo --json
  assert_eq 77 "$C08_RC" "a damaged snapshot database refuses recover ($C08_OUT)"
  assert_contains 'snapshot verification' "$C08_OUT" 'the damaged snapshot recover refusal is named'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the damaged snapshot recover refusal keeps B current'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" \
    'the damaged snapshot recover refusal leaves the live row intact'

  c08_h3_sqlite_fixture
  sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  live=$sessions/state.db
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite prepare runs for the corrupt manifest case ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite protect runs for the corrupt manifest case ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite try runs for the corrupt manifest case ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the corrupt manifest trial switches the consumer'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the corrupt manifest trial reaches the trial stage'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" 'the trial leaves the live row intact before damage'

  pair=$(c08_pair_path 1.0.0) || fail 'the SQLite rollback pair is missing'
  pair_json=$pair/pair.json
  chmod 600 "$pair_json" || fail 'cannot make the snapshot manifest writable'
  /usr/bin/ruby -rjson -e '
    path = ARGV[0]
    data = JSON.parse(File.read(path))
    data["pair_digest"] = "0" * 64
    File.write(path, JSON.generate(data))
  ' "$pair_json" || fail 'cannot corrupt the snapshot manifest digest'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "a corrupt snapshot manifest refuses revert ($C08_OUT)"
  assert_contains 'snapshot verification' "$C08_OUT" 'the corrupt manifest refusal is named'
  assert_contains 'digest does not match' "$C08_OUT" 'the corrupt manifest refusal names the digest'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the corrupt manifest refusal keeps B current'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" \
    'the corrupt manifest refusal leaves the live row intact'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the corrupt manifest records the restoring block'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the corrupt manifest refusal keeps the trial pending'
}

t_47_60() {
  c08_fixture
  local lock=$C08_HOME/.local/state/ug-data/demo/.ug-writer.lock
  local script=$C08_BASE/c08_lock.rb ready=$C08_BASE/lock.ready
  local places=$C08_ROOT/config/$C08_COMMIT/places.yml backup=$C08_BASE/places.yml.bak
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_write_lock_script "$script"
  c08_lock_hold "$lock" "$ready" "$script"

  c08_run prepare --tool demo --version 2.0.0 --test-free-bytes 1 --json
  assert_eq 1 "$C08_RC" "low space refuses prepare before the writer lock ($C08_OUT)"
  assert_contains 'recovery space' "$C08_OUT" 'the low space refusal names recovery space'
  assert_contains 'free space and retry' "$C08_OUT" 'the low space refusal gives the action'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the low space refusal leaves no recovery state'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the low space refusal keeps A active'
  assert_eq 'schema one' "$(<"$history")" 'the low space refusal leaves the live data alone'
  kill -0 "$C08_LOCK_PID" 2>/dev/null || fail 'the low space refusal does not stop the writer lock holder'

  cp "$places" "$backup" || fail 'cannot save the recovery places file'
  chmod 644 "$places" || fail 'cannot make the recovery places writable'
  printf 'state:\n  - .local/state/ug-data/demo/sessions\nrecovery:\n  trial:\n    demo: trial.sh\n  dependencies:\n    demo:\n      - beta\n' \
    >"$places" || fail 'cannot add the recovery dependency'
  chmod 444 "$places" || fail 'cannot protect the recovery places file'

  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 1 "$C08_RC" "a missing dependency refuses prepare before the writer lock ($C08_OUT)"
  assert_contains 'dependency missing for demo: beta is not installed' "$C08_OUT" 'the missing dependency refusal names the dependency'
  assert_contains 'install the dependency and retry' "$C08_OUT" 'the missing dependency refusal gives the action'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the missing dependency refusal leaves no recovery state'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the missing dependency refusal keeps A active'
  kill -0 "$C08_LOCK_PID" 2>/dev/null || fail 'the missing dependency refusal does not stop the writer lock holder'
  assert_eq 'schema one' "$(<"$history")" 'the missing dependency refusal leaves the live data alone'

  chmod 644 "$places" || fail 'cannot make the recovery places writable for restore'
  cp "$backup" "$places" || fail 'cannot restore the recovery places file'
  chmod 444 "$places" || fail 'cannot protect the restored recovery places file'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 75 "$C08_RC" "the live writer blocks prepare ($C08_OUT)"
  assert_contains 'writer active for demo' "$C08_OUT" 'the writer refusal is named'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the writer refusal leaves no recovery state'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the writer refusal keeps A active'

  c08_lock_release
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs after the writer stops ($C08_OUT)"
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'the prepared stage is recorded'
}

t_47_61() {
  c08_fixture
  local trial=$C08_ROOT/config/$C08_COMMIT/trial.sh
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local trial_history=$C08_ROOT/trial/demo/2.0.0/data/.local/state/ug-data/demo/sessions/history
  local digest
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the startup-only trial ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the startup-only trial ($C08_OUT)"

  rm -f "$trial" || fail 'cannot replace the trial check'
  cat >"$trial" <<'SH'
#!/bin/sh
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 6
SH
  chmod 555 "$trial" || fail 'cannot make the startup-only trial check executable'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a startup-only trial is refused ($C08_OUT)"
  assert_contains 'did not change the isolated data' "$C08_OUT" 'the startup-only trial refusal is named'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the startup-only trial returns to protected'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the startup-only trial keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the startup-only trial leaves the live history alone'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the startup-only trial keeps the accepted version'

  c08_run accept --tool demo --version 2.0.0 --confirm 0000000000000000000000000000000000000000000000000000000000000000 --json
  assert_eq 2 "$C08_RC" "accept refuses a protected selection without a trial ($C08_OUT)"
  assert_contains 'complete the trial and reopen' "$C08_OUT" 'the accept refusal names the missing trial'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the accept refusal keeps the accepted version'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the accept refusal keeps A current'

  chmod 644 "$trial" || fail 'cannot make the trial check writable'
  cat >"$trial" <<'SH'
#!/bin/sh
f="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history"
[ "$(/bin/cat "$f")" = "schema one" ] || exit 5
printf 'schema one\nturn 2\n' >"$f" || exit 6
[ "$(/bin/cat "$f")" = "$(printf 'schema one\nturn 2')" ] || exit 7
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 8
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 9
[ "$(/bin/cat "$f")" = "$(printf 'schema one\nturn 2')" ] || exit 10
SH
  chmod 555 "$trial" || fail 'cannot make the full trial check executable'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the full trial runs after replacing the check ($C08_OUT)"
  assert_contains '"stage":"trial"' "$C08_OUT" 'the full trial reports the trial stage'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the full trial reaches the trial stage'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the full trial switches to B'
  assert_eq 'schema one' "$(<"$history")" 'the full trial leaves the live history on A'
  assert_eq "$(printf 'schema one\nturn 2')" "$(<"$trial_history")" 'the full trial changes only the isolated history'
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail "the trial digest is not a SHA-256 digest: $digest"
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "the full trial is accepted with its digest ($C08_OUT)"
  assert_eq "$(printf 'schema one\nturn 2')" "$(<"$history")" 'accept promotes the isolated history'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'accept records the accepted version'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'accept clears the pending selection'
}

t_47_62() {
  ug_mktemp_dir
  local base=$UG_TMPDIR/root old=$UG_TMPDIR/oldhome home=$UG_TMPDIR/ownerhome
  local old_history=$old/.local/state/ug-data/demo/sessions/history
  local before root_before out
  mkdir -p "$base/config" "$base/owner" "$home" \
    "$old/.local/state/ug-data/demo/sessions" || fail 'cannot make the guard outside-root fixture'
  chmod 755 "$base" "$base/config" "$home" "$old" "$old/.local" \
    "$old/.local/state" "$old/.local/state/ug-data" \
    "$old/.local/state/ug-data/demo" "$old/.local/state/ug-data/demo/sessions" ||
    fail 'cannot set the guard fixture folder modes'
  chmod 700 "$base/owner" || fail 'cannot set the owner folder mode'
  printf 'old-session\n' >"$old_history" || fail 'cannot write the old session'
  chmod 644 "$old_history" || fail 'cannot protect the old session'
  before=$(tree_digest "$old") || fail 'cannot digest the old home'
  root_before=$(tree_digest "$base") || fail 'cannot digest the new root'
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$base" "$old" "$home" <<'RUBY'
require File.join(ARGV[0], 'lib', 'guard')
g = UG::Guard.new(
  { 'account' => { 'name' => 'agent', 'owner' => 'owner', 'folder' => ARGV[1] } },
  users: { 'owner' => { uid: Process.uid, home: ARGV[3] }, 'agent' => nil, 'live' => nil }
)
path = ARGV[2] + '/.local/state/ug-data/demo/sessions/history'
begin
  g.check_path!(path)
  abort 'no error'
rescue UG::Error => e
  abort "wrong #{e.code} #{e.id}: #{e.message}; #{e.action}" unless e.code == 78 &&
    e.id == 'guard-settings' &&
    e.message == "the path #{path} is outside the protected folder" &&
    e.action == 'correct the named setting and try again'
  puts 'ok guard-settings'
end
RUBY
) || fail "the guard outside-root check failed: $out"
  assert_eq 'ok guard-settings' "$out" 'the path outside the new root is refused as a setting'
  assert_eq "$before" "$(tree_digest "$old")" 'the old path tree is unchanged'
  assert_eq "$root_before" "$(tree_digest "$base")" 'the new root tree is unchanged'
  assert_eq 'old-session' "$(<"$old_history")" 'the old session file is unchanged'
}

t_47_96() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local history=$sessions/history
  local own other='' g before
  own=$(id -g) || fail 'cannot read the test user primary group'
  for g in $(id -G); do
    if [[ $g != "$own" ]]; then
      other=$g
      break
    fi
  done
  [[ -n $other ]] || fail 'the test user belongs to no other group'
  chgrp "$other" "$history" || fail 'cannot give the live history another group'
  [[ $(/usr/bin/ruby -e 'puts File.lstat(ARGV[0]).gid' "$history") == "$other" ]] ||
    fail 'the live history did not take the other group'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the mixed-group snapshot ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs with a data entry in the other group ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try runs before the mixed-group revert ($C08_OUT)"
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the mixed-group trial reaches the trial stage'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the mixed-group trial switches to B'
  assert_eq 'schema one' "$(<"$history")" 'the mixed-group trial leaves the live history on A'
  before=$(tree_digest "$sessions") || fail 'cannot digest the live data before revert'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "a snapshot entry in another group refuses revert ($C08_OUT)"
  assert_contains 'belongs to another user' "$C08_OUT" 'the group refusal names the other user'
  [[ -d $sessions ]] || fail 'the refused revert removed the live data folder'
  [[ -f $history ]] || fail 'the refused revert removed the live history'
  assert_eq 'schema one' "$(<"$history")" 'the refused revert leaves the live history unchanged'
  assert_eq "$before" "$(tree_digest "$sessions")" 'the refused revert leaves the live data tree unchanged'
}
