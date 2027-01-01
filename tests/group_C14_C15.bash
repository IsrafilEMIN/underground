# shellcheck shell=bash

g65_new() {
  ug_mktemp_dir
  G65=$UG_TMPDIR/g
  mkdir -p "$G65" || fail 'cannot make the group work folder'
  G65_ERR_FILE=$G65/tool.err
}

g65_put() {
  local path=$1 content=$2
  mkdir -p "$(dirname "$path")" || fail "cannot make folder for $path"
  printf '%s' "$content" >"$path" || fail "cannot write $path"
}

g65_put_mode() {
  local path=$1 content=$2 mode=$3
  g65_put "$path" "$content"
  chmod "$mode" "$path" || fail "cannot set mode on $path"
}

g65_make_root() {
  local root=$1
  mkdir -p "$root/data" "$root/jobs" "$root/customizations" ||
    fail "cannot make inventory root $root"
  g65_put_mode "$root/data/notes.txt" $'alpha\n' 0600
  g65_put "$root/jobs/backup.plist" $'job-body\n'
  g65_put "$root/customizations/settings.yml" $'theme: dark\n'
}

g65_inv() {
  G65_RC=0
  G65_OUT=$(/usr/bin/ruby "$UG_REPO_ROOT/migrate/ug-migrate" account "$@" 2>"$G65_ERR_FILE") || G65_RC=$?
  G65_ERR=$(<"$G65_ERR_FILE")
}

g65_ev() {
  G65_RC=0
  G65_OUT=$(/usr/bin/ruby "$UG_REPO_ROOT/tests/evidence/ug-evidence" "$@" 2>"$G65_ERR_FILE") || G65_RC=$?
  G65_ERR=$(<"$G65_ERR_FILE")
}

g65_retire_check() {
  G65_RC=0
  G65_OUT=$(/usr/bin/ruby "$UG_REPO_ROOT/migrate/ug-retire-check" "$1" <"$2" 2>"$G65_ERR_FILE") || G65_RC=$?
  G65_ERR=$(<"$G65_ERR_FILE")
}

g65_jget() {
  printf '%s' "$1" | /usr/bin/ruby -rjson -e '
    value = ARGV[0].split(".").inject(JSON.parse(STDIN.read)) do |node, key|
      node.is_a?(Hash) ? node[key] : nil
    end
    print value.nil? ? "" : value.to_s
  ' "$2"
}

g65_scan_now() {
  local root=$1 out=$2 now=$3 inactive=${4:-}
  local args=(scan --root "$root" --now "$now" --json)
  [[ -z $inactive ]] || args+=(--inactive-since "$inactive")
  g65_inv "${args[@]}"
  assert_eq 0 "$G65_RC" "scan succeeds ($G65_OUT $G65_ERR)"
  printf '%s' "$G65_OUT" >"$out" || fail "cannot save manifest $out"
}

g65_evidence() {
  local manifest=$1 out=$2 now=$3
  /usr/bin/ruby -rjson - "$manifest" "$out" "$now" <<'RUBY' || fail 'cannot write restore evidence'
manifest = JSON.parse(File.read(ARGV[0]))
now = ARGV[2].to_i
total = manifest['items'].select { |item| item['kind'] == 'file' }.sum { |item| item['bytes'] }
evidence = {
  'manifest_sha256' => manifest['manifest_sha256'],
  'inactive_since' => manifest['inactive_since'],
  'backup' => {
    'sha256' => 'b' * 64,
    'verified_at' => now - (95 * 86_400),
    'independent' => true,
    'encrypted' => true,
    'protected' => true
  },
  'restore' => {
    'sha256' => 'b' * 64,
    'accepted_at' => now - (90 * 86_400),
    'fresh_root' => true,
    'original_absent' => true,
    'launches_disabled' => true,
    'reauthorization_required' => true,
    'stores_reopened' => true,
    'metadata_matches' => true,
    'workflow_passed' => true,
    'free_bytes' => (total * 2) + 1,
    'required_bytes' => total
  }
}
File.write(ARGV[1], JSON.generate(evidence))
RUBY
}

g65_retire_payload() {
  local out=$1 now=$2
  /usr/bin/ruby -rjson - "$out" "$now" <<'RUBY' || fail 'cannot write retire-check payload'
out, now = ARGV
now = now.to_i
day = 86_400
items = [
  ['identity-main', 'identity', 'copy', 1024, '1' * 64, '0600'],
  ['install-state', 'installation', 'recreate', 0, '2' * 64, '0755'],
  ['files-notes', 'files', 'copy', 2048, '3' * 64, '0644'],
  ['client-cache', 'clients', 'exclude', 4096, '4' * 64, '0755'],
  ['workflow-state', 'workflows', 'copy', 512, '5' * 64, '0600']
].map do |name, group, method_name, bytes, sha256, mode|
  item = {
    'name' => name, 'group' => group, 'owner' => "owner-#{group}",
    'source' => "/srv/#{name}", 'destination' => "/backup/#{name}",
    'bytes' => bytes, 'sha256' => sha256, 'mode' => mode,
    'consumers' => ["consumer-#{group}"], 'method' => method_name,
    'verification' => "verified #{name}", 'rollback' => "rollback #{name}"
  }
  if method_name == 'exclude'
    item['reason'] = 'cache is rebuildable'
    item['replacement'] = 'client rebuilds the cache'
    item['replacement_verified'] = true
  end
  item
end
digest = 'e' * 64
payload = {
  'observed' => items.map { |item| item['name'] },
  'items' => items,
  'census_complete' => true,
  'consistent_copy' => true,
  'originals_intact' => true,
  'separate_logins' => true,
  'single_writer' => true,
  'backup' => {
    'sha256' => digest, 'verified_at' => now - (95 * day),
    'independent' => true, 'encrypted' => true, 'protected' => true
  },
  'restore' => {
    'sha256' => digest, 'accepted_at' => now - (90 * day),
    'fresh_root' => true, 'original_absent' => true,
    'launches_disabled' => true, 'reauthorization_required' => true,
    'stores_reopened' => true, 'metadata_matches' => true,
    'workflow_passed' => true, 'free_bytes' => 2048, 'required_bytes' => 1024
  },
  'old_account' => 'alice-old',
  'handovers' => [now - (150 * day), now - (100 * day)],
  'inactive_since' => now - (120 * day),
  'switch_complete' => true,
  'independent_operation' => true,
  'unresolved_failures' => [],
  'approval' => {
    'action' => 'remove', 'account' => 'alice-old',
    'sha256' => digest, 'approved_at' => now - (69 * day)
  }
}
File.write(out, JSON.generate(payload))
RUBY
}

g65_review_json() {
  local out=$1 klass=${2:-installed}
  /usr/bin/ruby -rjson - "$out" "$klass" <<'RUBY' || fail 'cannot write review JSON'
out, klass = ARGV
proof = {
  'class' => klass, 'revision' => 'rev-1', 'digest' => 'c' * 64,
  'environment' => 'darwin-arm64 bash 3.2', 'attempt' => 2, 'exit' => 0,
  'cause' => 'none', 'action' => 'none', 'effect' => 'receiver saw one marker',
  'observer' => 'independent observer', 'receiver_effect' => 1,
  'diff_digest' => 'b' * 64, 'cleanup' => 'completed', 'observed' => true,
  'leak_free' => true, 'diff_comparison' => true
}
doc = {
  'format' => 1,
  'build' => {
    'revision' => 'rev-1', 'digest' => 'c' * 64,
    'environment' => 'darwin-arm64 bash 3.2', 'inputs_digest' => 'd' * 64
  },
  'proof' => proof,
  'attempts' => [{'attempt' => 1, 'exit' => 1}, {'attempt' => 2, 'exit' => 0}],
  'reviewer' => 'independent reviewer'
}
File.write(out, JSON.generate(doc))
RUBY
}

g65_mutate() {
  local file=$1
  shift
  /usr/bin/ruby -rjson - "$file" "$@" <<'RUBY' || fail 'cannot mutate JSON fixture'
path = ARGV.shift
doc = JSON.parse(File.read(path))
eval(ARGV.join("\n"))
File.write(path, JSON.generate(doc))
RUBY
}

g65_driver() {
  local driver=$1 case_id=$2 proof_name=$3 test_id=$4 trigger=$5
  local out rc=0 home=$G65/driver-home
  [[ -x $driver ]] || fail "the deferred proof driver $driver is not executable"
  bash -n "$driver" || fail "the deferred proof driver $driver is not valid bash"
  mkdir -p "$home" || fail 'cannot make the driver home'
  chmod 700 "$home" || fail 'cannot close the driver home'
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$home" TMPDIR="$G65" "$driver" 2>&1) || rc=$?
  case $rc in
    0)
      assert_contains "PASS $case_id $proof_name" "$out" "the deferred proof driver passes"
      ;;
    77)
      assert_contains "skip $case_id" "$out" 'the deferred proof driver reports its precondition skip'
      printf 'skip t_%s: deferred proof %s: %s\n' "${test_id//./_}" "$case_id" "$trigger" >&2
      ;;
    *)
      fail "the deferred proof driver failed with exit $rc: $out"
      ;;
  esac
}

t_65_1() {
  g65_new
  local now db="$G65/old/data/agent-home/.omp/agent/sessions.db" holder
  now=$(date +%s)
  g65_make_root "$G65/old"
  g65_put "$G65/old/data/agent-home/.omp/agent/config.yml" $'model: one\n'
  g65_put "$G65/old/data/agent-home/scratch/notes.txt" $'note\n'
  mkdir -p "$(dirname "$db")" || fail 'cannot make the agent home database folder'
  /usr/bin/sqlite3 "$db" 'pragma journal_mode=wal;' 'create table t(v text);' \
    "insert into t values('old');" >/dev/null || fail 'cannot create the WAL database'
  mkfifo "$G65/hold.in" || fail 'cannot make the WAL holder pipe'
  /usr/bin/sqlite3 "$db" <"$G65/hold.in" >"$G65/hold.out" 2>&1 &
  holder=$!
  exec 3>"$G65/hold.in"
  printf '%s\n' 'pragma wal_autocheckpoint=0;' "insert into t values('newest');" \
    ".system touch '$G65/held'" >&3
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -e $G65/held ]] && break
    sleep 0.05
  done
  [[ -e $G65/held ]] || fail "the WAL writer did not start: $(<"$G65/hold.out")"

  mkdir -p "$G65/tarroot/code" || fail 'cannot make the tar root'
  cp "$UG_REPO_ROOT/host/backup-paths" "$G65/tarroot/code/backup-paths" ||
    fail 'cannot copy the backup manifest'
  render "$UG_REPO_ROOT/host/agent/agent-home-tar" "$G65/tarroot/code/agent-home-tar" \
    AGENT_HOME="$G65/old/data/agent-home" ROOT="$G65/tarroot"
  chmod +x "$G65/tarroot/code/agent-home-tar" || fail 'cannot open the rendered tar tool'
  G65_RC=0
  "$G65/tarroot/code/agent-home-tar" >"$G65/agent.tar" 2>"$G65/tar.err" || G65_RC=$?
  exec 3>&-
  wait "$holder" 2>/dev/null || true
  assert_eq 0 "$G65_RC" "the live WAL snapshot succeeds: $(<"$G65/tar.err")"

  mkdir -p "$G65/extract" || fail 'cannot make the extraction folder'
  /usr/bin/tar -xf "$G65/agent.tar" -C "$G65/extract" || fail 'cannot extract the agent archive'
  local archived=$G65/extract/.omp/agent/sessions.db
  [[ -f $archived ]] || fail 'the archive has no sessions database'
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "$archived" 'select v from t order by v;' | paste -sd ' ' -)" \
    'the WAL snapshot holds the committed row'
  assert_eq ok "$(/usr/bin/sqlite3 "$archived" 'pragma integrity_check;')" \
    'the WAL snapshot passes integrity_check'
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "$db" 'select v from t order by v;' | paste -sd ' ' -)" \
    'the original database holds the committed row after the writer closes'

  local manifest=$G65/manifest.json
  g65_scan_now "$G65/old" "$manifest" "$now" "$((now - 10 * 86400))"
  local db_sha
  db_sha=$(/usr/bin/ruby -rdigest -e 'print Digest::SHA256.file(ARGV[0]).hexdigest' "$db")
  /usr/bin/ruby -rjson - "$manifest" "$db_sha" <<'RUBY' || fail 'the manifest database item is wrong'
doc = JSON.parse(File.read(ARGV[0]))
item = doc['items'].find { |i| i['category'] == 'data' && i['name'] == 'agent-home/.omp/agent/sessions.db' }
abort 'manifest database item missing' unless item
abort 'manifest database digest differs' unless item['sha256'] == ARGV[1]
RUBY

  mkdir -p "$G65/prev" || fail 'cannot make the previous snapshot root'
  g65_inv snapshot --source "$G65/old/data" --previous "$G65/prev" --target "$G65/snap-data" \
    --free-bytes 1048576 --now "$now" --json
  assert_eq 0 "$G65_RC" "the inventory snapshot succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" snapshot_created)" 'the inventory snapshot was created'
  assert_eq true "$(g65_jget "$G65_OUT" target_verified)" 'the inventory snapshot was verified'
  /usr/bin/ruby -rjson -rdigest - "$manifest" "$G65/snap-data" <<'RUBY' || fail 'the inventory snapshot differs from the manifest'
doc = JSON.parse(File.read(ARGV[0]))
root = ARGV[1]
doc['items'].select { |i| i['category'] == 'data' && i['kind'] == 'file' }.each do |item|
  path = File.join(root, item['name'])
  abort "missing #{item['name']}" unless File.file?(path)
  abort "hash differs #{item['name']}" unless Digest::SHA256.file(path).hexdigest == item['sha256']
  abort "mode differs #{item['name']}" unless format('%04o', File.stat(path).mode & 0o7777) == item['mode']
end
RUBY

  local evidence=$G65/evidence.json
  g65_evidence "$manifest" "$evidence" "$now"
  local old_digest
  old_digest=$(tree_digest "$G65/old")
  g65_inv restore --manifest "$manifest" --source "$G65/old" --target "$G65/new-account" \
    --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the account restore succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" restored)" 'the account restore reports restored'
  assert_eq "$old_digest" "$(tree_digest "$G65/old")" 'the account restore keeps the old root intact'
  local restored=$G65/new-account/data/notes.txt
  assert_eq $'alpha' "$(<"$restored")" 'the restored account keeps the scanned content'
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "$G65/new-account/data/agent-home/.omp/agent/sessions.db" 'select v from t order by v;' | paste -sd ' ' -)" \
    'the restored account database holds the committed rows'
  g65_inv verify --manifest "$manifest" --root "$G65/new-account" --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the restored account verifies ($G65_OUT $G65_ERR)"
}

t_65_2() {
  g65_new
  local now archive manifest evidence work=$G65
  now=$(date +%s)
  mkdir -p "$G65/old/data" "$G65/old/jobs" "$G65/old/customizations" || fail 'cannot make old root'
  /usr/bin/sqlite3 "$G65/old/data/sessions.db" <<'SQL' >/dev/null || fail 'cannot make the old database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
INSERT INTO turns VALUES (2, 'two');
SQL
  g65_put_mode "$G65/old/data/journal.jsonl" $'{"op":"begin"}\n{"op":"commit","row":2}\n' 0600
  g65_put "$G65/old/jobs/old.plist" $'<plist><dict/></plist>\n'
  g65_put "$G65/old/customizations/settings.yml" $'theme: dark\n'
  manifest=$G65/manifest.json
  archive=$G65/compact.tar.gz
  evidence=$G65/evidence.json
  g65_scan_now "$G65/old" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  g65_inv compact --manifest "$manifest" --evidence "$evidence" --source "$G65/old" \
    --target "$archive" --now "$now" --json
  assert_eq 0 "$G65_RC" "the compact archive is written ($G65_OUT $G65_ERR)"
  mv "$G65/old" "$G65/old-hidden" || fail 'cannot hide the old account root'
  g65_inv restore --manifest "$manifest" --evidence "$evidence" --archive "$archive" \
    --target "$G65/restored-old" --now "$now" --json
  assert_eq 0 "$G65_RC" "the archive restore succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" archive_restore)" 'the archive restore reports an archive'
  assert_eq true "$(g65_jget "$G65_OUT" target_verified)" 'the archive restore verifies the target'
  assert_eq 'one two' "$(/usr/bin/sqlite3 "$G65/restored-old/data/sessions.db" 'select text from turns order by n;' | paste -sd ' ' -)" \
    'the archive restore keeps the committed database rows'
  cmp -s "$G65/restored-old/data/journal.jsonl" "$G65/old-hidden/data/journal.jsonl" ||
    fail 'the archive restore keeps the JSONL journal'

  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  /usr/bin/sqlite3 "$sessions/state.db" <<'SQL' >/dev/null || fail 'cannot make the recovery database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  g65_put "$sessions/history" $'session one\n'
  g65_put "$sessions/index" $'index one\n'
  chmod 644 "$sessions/history" "$sessions/index" || fail 'cannot set the recovery data modes'
  c08_write_trial_sqlite "$C08_ROOT/config/$C08_COMMIT/trial.sh" ok
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the recovery prepare succeeds ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the recovery protect succeeds ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the recovery trial succeeds ($C08_OUT)"
  assert_eq 1 "$(c08_sqlite_observe "$sessions/state.db" 'select count(*) from turns;')" \
    'the trial leaves the live database rows unchanged'
  assert_eq 'one two' "$(c08_sqlite_observe "$C08_ROOT/trial/demo/2.0.0/data/.local/state/ug-data/demo/sessions/state.db" 'select text from turns order by n;' | paste -sd ' ' -)" \
    'the trial data keeps its migrated rows'
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the recovery revert succeeds ($C08_OUT)"
  assert_eq 1 "$(c08_sqlite_observe "$sessions/state.db" 'select count(*) from turns;')" \
    'the revert restores the committed live row'
  local failed
  failed=$(c08_failed_path 2.0.0) || fail 'the rejected trial copy is missing'
  assert_eq 'one two' "$(c08_sqlite_observe "$failed/data/.local/state/ug-data/demo/sessions/state.db" 'select text from turns order by n;' | paste -sd ' ' -)" \
    'the rejected trial copy keeps its rows separately'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "the recovery verify succeeds ($C08_OUT)"

  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'cannot prepare the switch fixture'
  sv_proof_fixture one
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "the forward move succeeds ($SV_SW_OUT)"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" off one
  assert_eq true "$(sv_sw_field ok)" "the reverse move succeeds ($SV_SW_OUT)"
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the reverse move did not fall back to the old job'
  [[ -f $SV_ST/disabled/gui_501_com_old_one ]] && fail 'the reverse move left the old job disabled'
  :
}

t_65_3() {
  g65_new
  local now manifest evidence archive
  now=$(date +%s)
  g65_make_root "$G65/old"
  /usr/bin/sqlite3 "$G65/old/data/sessions.db" <<'SQL' >/dev/null || fail 'cannot make the restored database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  g65_put_mode "$G65/old/data/sessions.jsonl" $'{"turn":1}\n' 0600
  g65_put "$G65/old/jobs/old-service.plist" $'<plist><dict/></plist>\n'
  manifest=$G65/manifest.json
  evidence=$G65/evidence.json
  archive=$G65/compact.tar.gz
  g65_scan_now "$G65/old" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  g65_mutate "$evidence" \
    $'doc["restore"]["reauthorization"] = {"credential_references" => ["ssh:github", "keychain:tern"], "credential_values_copied" => false, "session_copied" => false, "old_account_preserved" => true}'
  g65_inv compact --manifest "$manifest" --evidence "$evidence" --source "$G65/old" \
    --target "$archive" --now "$now" --json
  assert_eq 0 "$G65_RC" "the archive is created ($G65_OUT $G65_ERR)"
  mv "$G65/old" "$G65/old-home-held" || fail 'cannot hide the old home'
  g65_inv restore --manifest "$manifest" --evidence "$evidence" --archive "$archive" \
    --target "$G65/new-install" --now "$now" --json
  assert_eq 0 "$G65_RC" "the new installation restore succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" account_restore)" 'the restore reports an account restore'
  assert_eq true "$(g65_jget "$G65_OUT" archive_restore)" 'the restore reports an archive restore'
  assert_eq true "$(g65_jget "$G65_OUT" reauthorization_required)" 'the restore requires reauthorization'
  assert_eq 2 "$(g65_jget "$G65_OUT" credential_references)" 'the restore counts the credential references'
  assert_eq false "$(g65_jget "$G65_OUT" credential_values_copied)" 'the restore copies no credential values'
  assert_eq false "$(g65_jget "$G65_OUT" session_copied)" 'the restore copies no session'
  assert_eq true "$(g65_jget "$G65_OUT" old_account_preserved)" 'the restore preserves the old account'
  assert_eq 1 "$(/usr/bin/sqlite3 "$G65/new-install/data/sessions.db" 'select count(*) from turns;')" \
    'the new installation database has its row'
  assert_eq '{"turn":1}' "$(<"$G65/new-install/data/sessions.jsonl")" \
    'the new installation keeps its JSONL state'
  g65_inv verify --manifest "$manifest" --root "$G65/new-install" --evidence "$evidence" \
    --now "$now" --json
  assert_eq 0 "$G65_RC" "the new installation verifies without the old home ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" reauthorization_required)" 'verify reports reauthorization'

  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'cannot prepare the fresh installation'
  sv_sw_run on one
  assert_eq true "$(sv_sw_field ok)" "the fresh installation starts the service ($SV_SW_OUT)"
  assert_eq on "$(sv_sw_field result.state)" 'the fresh service reports on'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] ||
    fail 'the fresh installation did not write its plist'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the fresh installation started an old job'
  if grep -q -E 'com\.old\.one|/old/old\.plist' "$SV_ST/launchctl.log"; then
    fail 'the fresh installation touched an old job'
  fi
}

t_65_4() {
  g65_new
  local home=$G65/home db=$G65/home/.omp/agent/sessions.db holder
  mkdir -p "$(dirname "$db")" || fail 'cannot make the agent database folder'
  /usr/bin/sqlite3 "$db" 'pragma journal_mode=delete;' 'create table t(v text);' \
    "insert into t values('old');" >/dev/null || fail 'cannot make the DELETE-mode database'
  mkfifo "$G65/hold.in" || fail 'cannot make the writer pipe'
  /usr/bin/sqlite3 "$db" <"$G65/hold.in" >"$G65/hold.out" 2>&1 &
  holder=$!
  exec 3>"$G65/hold.in"
  printf '%s\n' 'BEGIN EXCLUSIVE;' "insert into t values('newest');" \
    ".system touch '$G65/held'" >&3
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -e $G65/held ]] && break
    sleep 0.05
  done
  [[ -e $G65/held ]] || fail "the exclusive writer did not start: $(<"$G65/hold.out")"

  mkdir -p "$G65/tarroot/code" || fail 'cannot make the tar root'
  cp "$UG_REPO_ROOT/host/backup-paths" "$G65/tarroot/code/backup-paths" ||
    fail 'cannot copy the backup manifest'
  render "$UG_REPO_ROOT/host/agent/agent-home-tar" "$G65/tarroot/code/agent-home-tar" \
    AGENT_HOME="$home" ROOT="$G65/tarroot"
  chmod +x "$G65/tarroot/code/agent-home-tar" || fail 'cannot open the rendered tar tool'
  G65_RC=0
  "$G65/tarroot/code/agent-home-tar" >"$G65/out.tar" 2>"$G65/tar.err" || G65_RC=$?
  exec 3>&-
  wait "$holder" 2>/dev/null || true
  assert_eq 1 "$G65_RC" "an exclusive writer refuses the snapshot ($(<"$G65/tar.err"))"
  assert_contains 'could not copy the database' "$(<"$G65/tar.err")" 'the refusal names the database copy'
  [[ ! -s $G65/out.tar ]] || fail 'the refused snapshot wrote an archive'
}

t_65_5() {
  g65_new
  local now good=$G65/good bad=$G65/bad db=$G65/original.db
  now=$(date +%s)
  mkdir -p "$G65/good/data" "$G65/good/jobs" "$G65/good/customizations" \
    "$G65/bad/data" "$G65/bad/jobs" "$G65/bad/customizations" ||
    fail 'cannot make the WAL gate roots'
  /usr/bin/sqlite3 "$db" 'pragma journal_mode=wal;' 'create table t(v text);' \
    "insert into t values('old');" >/dev/null || fail 'cannot make the WAL database'
  mkfifo "$G65/hold.in" || fail 'cannot make the WAL holder pipe'
  /usr/bin/sqlite3 "$db" <"$G65/hold.in" >"$G65/hold.out" 2>&1 &
  local holder=$!
  exec 3>"$G65/hold.in"
  printf '%s\n' 'pragma wal_autocheckpoint=0;' "insert into t values('newest');" \
    ".system touch '$G65/held'" >&3
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -e $G65/held ]] && break
    sleep 0.05
  done
  [[ -e $G65/held ]] || fail "the WAL writer did not start: $(<"$G65/hold.out")"
  cp "$db" "$G65/main-only.db" || fail 'cannot copy the main database file'
  exec 3>&-
  wait "$holder" 2>/dev/null || true

  assert_eq 'old' "$(/usr/bin/sqlite3 "$G65/main-only.db" 'select group_concat(v, ",") from t;')" \
    'the main-only copy lacks the newest WAL row'
  assert_eq ok "$(/usr/bin/sqlite3 "$G65/main-only.db" 'pragma integrity_check;')" \
    'the incomplete main-only copy is integrity valid'
  cp "$db" "$G65/good/data/sessions.db" || fail 'cannot copy the complete database'
  cp "$G65/main-only.db" "$G65/bad/data/sessions.db" || fail 'cannot copy the incomplete database'
  chmod 600 "$G65/good/data/sessions.db" "$G65/bad/data/sessions.db" ||
    fail 'cannot set the database modes'
  # Keep SQLite from creating WAL sidecars in just one of the two inventory trees.
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "file:$G65/good/data/sessions.db?immutable=1" 'select v from t order by v;' | paste -sd ' ' -)" \
    'the complete database has both rows'
  local manifest=$G65/manifest.json evidence=$G65/evidence.json
  g65_scan_now "$good" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  g65_inv verify --manifest "$manifest" --root "$good" --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the complete database verifies ($G65_OUT $G65_ERR)"
  g65_inv verify --manifest "$manifest" --root "$bad" --evidence "$evidence" --now "$now" --json
  assert_eq 77 "$G65_RC" "the incomplete database is refused ($G65_OUT $G65_ERR)"
  assert_eq metadata_mismatch "$(g65_jget "$G65_OUT" id)" 'the incomplete database is a metadata mismatch'
  g65_inv restore --manifest "$manifest" --source "$bad" --target "$G65/restored" \
    --evidence "$evidence" --now "$now" --json
  assert_eq 77 "$G65_RC" "the incomplete restore source is refused ($G65_OUT $G65_ERR)"
  [[ ! -e $G65/restored && ! -L $G65/restored ]] || fail 'the refused incomplete restore created a target'
}

t_65_6() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local hot=$C08_BASE/hot-copy verify=$C08_BASE/hot-verify
  /usr/bin/sqlite3 "$sessions/state.db" <<'SQL' >/dev/null || fail 'cannot make the hot journal database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  chmod 644 "$sessions/state.db" || fail 'cannot set the database mode'
  rm -f "$C08_ROOT/config/$C08_COMMIT/trial.sh" || fail 'cannot replace the trial check'
  cat >"$C08_ROOT/config/$C08_COMMIT/trial.sh" <<EOF
#!/bin/sh
set -e
s="\$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions"
db="\$s/state.db"
fifo="\$TMPDIR/hold.in"
ready="\$TMPDIR/ready"
mkfifo "\$fifo"
/usr/bin/sqlite3 "\$db" <"\$fifo" >/dev/null 2>&1 &
pid=\$!
exec 9>"\$fifo"
printf '%s\n' 'PRAGMA cache_size=1;' 'BEGIN IMMEDIATE;' "UPDATE turns SET text = zeroblob(100000) WHERE n=1;" "INSERT INTO turns VALUES (2,'two');" ".system touch '\$ready'" >&9
i=0
while [ ! -e "\$ready" ] && [ "\$i" -lt 100 ]; do sleep 0.05; i=\$((i+1)); done
[ -e "\$ready" ] || exit 8
kill -9 "\$pid" 2>/dev/null || true
wait "\$pid" 2>/dev/null || true
exec 9>&-
[ -s "\$db-journal" ] || exit 9
mkdir -p "$hot"
cp "\$db" "$hot/state.db"
cp "\$db-journal" "$hot/state.db-journal"
EOF
  chmod 555 "$C08_ROOT/config/$C08_COMMIT/trial.sh" || fail 'cannot protect the hot journal trial check'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the hot journal trial succeeds ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the hot journal trial succeeds ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a hot journal trial is refused ($C08_OUT)"
  assert_contains 'consistent' "$C08_OUT" 'the hot journal refusal is consistent'
  assert_contains 'open journal' "$C08_OUT" 'the hot journal refusal names the open journal'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the hot journal trial keeps the old version active'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the hot journal trial returns to protected'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the refused hot journal trial copy was removed'
  assert_eq 1 "$(c08_sqlite_observe "$sessions/state.db" 'select count(*) from turns;')" \
    'the live database keeps only its committed row'
  [[ ! -e $sessions/state.db-journal ]] || fail 'the live database gained a journal'
  [[ -s $hot/state.db-journal ]] || fail 'the trial did not leave a real hot journal copy'
  local before after
  before=$(/usr/bin/ruby -rdigest -e 'ARGV.each { |p| print Digest::SHA256.file(p).hexdigest, " " }' "$hot/state.db" "$hot/state.db-journal")
  mkdir -p "$verify" || fail 'cannot make the hot journal verify folder'
  cp "$hot/state.db" "$hot/state.db-journal" "$verify/" || fail 'cannot copy the hot journal pair'
  assert_eq 'one' "$(/usr/bin/sqlite3 "$verify/state.db" 'select text from turns;')" \
    'opening a copy of the hot journal rolls back the uncommitted row'
  after=$(/usr/bin/ruby -rdigest -e 'ARGV.each { |p| print Digest::SHA256.file(p).hexdigest, " " }' "$hot/state.db" "$hot/state.db-journal")
  assert_eq "$before" "$after" 'the saved hot journal copy stayed unchanged'
}

t_65_7() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST
  sw6_mode new_receipt fresh
  sw6_mode old_receipt fresh
  printf '%s\n' '{"service":"one","move_id":"move1"}' '{"service":"one","move_id":"move1"}' >"$rec" ||
    fail 'cannot write the duplicate receipt records'
  chmod 600 "$rec" || fail 'cannot protect the receipt file'
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one
  assert_eq 1 "$SW6_RC" "a duplicate receipt move is refused ($SW6_OUT)"
  assert_eq switch-receipt "$(sw6_field id)" 'the duplicate receipt move names the receipt check'
  assert_contains 'duplicate record' "$(sw6_field text)" 'the duplicate receipt refusal names the duplicate record'
  assert_contains 'check the receiver' "$(sw6_field do)" 'the duplicate receipt refusal names the receiver action'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" \
    'the duplicate receipt move left the service off'
  [[ ! -e $SW6_NEW_PLIST ]] || fail 'the duplicate receipt move wrote the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] ||
    fail 'the duplicate receipt move changed the old job'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the duplicate receipt move changed launchd'
  assert_eq 2 "$(sw6_receipt_lines)" 'the duplicate receipt move added no receipt line'
}

t_65_8() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json dup=$G65/dup.json payload=$G65/payload.json
  now=$(date +%s)
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  g65_mutate "$evidence" \
    $'doc["restore"]["reauthorization"] = {"credential_references" => ["ssh:github", "ssh:github"], "credential_values_copied" => false, "session_copied" => false, "old_account_preserved" => true}'
  cp "$evidence" "$dup" || fail 'cannot copy the duplicate credential evidence'
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out" \
    --evidence "$dup" --now "$now" --json
  assert_eq 77 "$G65_RC" "a repeated renewable credential is refused ($G65_OUT $G65_ERR)"
  assert_eq metadata_mismatch "$(g65_jget "$G65_OUT" id)" 'the repeated credential is a metadata mismatch'
  [[ ! -e $G65/out && ! -L $G65/out ]] || fail 'the refused repeated credential restore created a target'
  g65_retire_payload "$payload" "$now"
  g65_mutate "$payload" \
    $'doc["restore"]["reauthorization"] = {"credential_references" => ["ssh:github", "ssh:github"], "credential_values_copied" => false, "session_copied" => false, "old_account_preserved" => true}'
  g65_retire_check restore "$payload"
  assert_eq 77 "$G65_RC" "the observer refuses a repeated credential ($G65_ERR)"
  assert_contains 'metadata mismatch' "$G65_ERR" 'the observer repeated credential refusal is a metadata mismatch'
  g65_mutate "$payload" \
    $'doc["restore"]["reauthorization"]["credential_references"] = ["ssh:github", "keychain:tern"]'
  g65_retire_check restore "$payload"
  assert_eq 0 "$G65_RC" "the observer accepts separate credential references ($G65_ERR)"
  g65_mutate "$payload" \
    $'doc["restore"]["reauthorization"]["credential_values_copied"] = true'
  g65_retire_check restore "$payload"
  assert_eq 76 "$G65_RC" "the observer still refuses copied credential values ($G65_ERR)"
  assert_contains 'unsafe restore' "$G65_ERR" 'the copied credential refusal keeps the unsafe restore check'
}

t_65_9() {
  g65_new
  local now payload=$G65/payload.json variant=$G65/variant.json
  now=$(date +%s)
  g65_retire_payload "$payload" "$now"
  g65_retire_check inventory "$payload"
  assert_eq 0 "$G65_RC" "the complete inventory passes ($G65_ERR)"
  local name
  for name in identity-main install-state files-notes workflow-state; do
    cp "$payload" "$variant" || fail 'cannot copy the inventory fixture'
    /usr/bin/ruby -rjson - "$variant" "$name" <<'RUBY' || fail 'cannot build the missing owner fixture'
path, name = ARGV
doc = JSON.parse(File.read(path))
doc['items'].find { |i| i['name'] == name }.delete('owner')
File.write(path, JSON.generate(doc))
RUBY
    g65_retire_check inventory "$variant"
    assert_eq 76 "$G65_RC" "the missing owner for $name is refused ($G65_ERR)"
    assert_contains 'incomplete item' "$G65_ERR" "the missing owner for $name names the incomplete item"
    cp "$payload" "$variant" || fail 'cannot copy the inventory fixture'
    /usr/bin/ruby -rjson - "$variant" "$name" <<'RUBY' || fail 'cannot build the missing writer fixture'
path, name = ARGV
doc = JSON.parse(File.read(path))
doc['items'].find { |i| i['name'] == name }['consumers'] = []
File.write(path, JSON.generate(doc))
RUBY
    g65_retire_check inventory "$variant"
    assert_eq 76 "$G65_RC" "the unassigned writer for $name is refused ($G65_ERR)"
    assert_contains 'incomplete item' "$G65_ERR" "the unassigned writer for $name names the incomplete item"
  done
  g65_mutate "$payload" $'doc["single_writer"] = false'
  g65_retire_check inventory "$payload"
  assert_eq 76 "$G65_RC" "the global single-writer refusal still holds ($G65_ERR)"
  assert_contains 'unsafe transfer' "$G65_ERR" 'the global single-writer refusal names the unsafe transfer'
  g65_mutate "$payload" $'doc["single_writer"] = true'
  g65_retire_check inventory "$payload"
  assert_eq 0 "$G65_RC" "the repaired inventory passes ($G65_ERR)"
}

t_65_10() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST
  sw6_mode new_receipt none
  sw6_mode old_receipt none
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one
  assert_eq 1 "$SW6_RC" "the unproven rollback fails ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the unproven rollback is a rollback failure'

  : >"$rec"
  chmod 600 "$rec"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one
  assert_eq 76 "$SW6_RC" "the next move for the unverified outcome is refused ($SW6_OUT)"
  assert_eq switch-unverified "$(sw6_field id)" 'the unverified move gate names the unverified outcome'
  assert_contains 'not verified' "$(sw6_field text)" 'the unverified move gate says the previous outcome is unverified'
  assert_contains 'new move id' "$(sw6_field do)" 'the unverified move gate names the new move action'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the unverified move gate changed launchd'

  : >"$rec"
  chmod 600 "$rec"
  printf 'move2\n' >"$SV_ST/move_id"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move2 on one
  assert_eq 0 "$SW6_RC" "a new move id succeeds after the unverified move ($SW6_OUT)"
  assert_eq one "$(sw6_enabled)" 'the new move id records the service on'
}

t_65_11() {
  g65_new
  local now bad=$G65/bad clean=$G65/clean manifest=$G65/manifest.json evidence=$G65/evidence.json payload=$G65/payload.json
  now=$(date +%s)
  g65_make_root "$bad"
  g65_put "$bad/data/notes.txt" $'owned by alice-old at /Users/alice-old/.omp\n'
  g65_put "$bad/jobs/old.plist" $'<plist><dict><key>Label</key><string>com.old.worker</string></dict></plist>\n'
  g65_make_root "$clean"
  g65_put "$clean/jobs/clean.plist" $'<plist><dict><key>Label</key><string>underground.svc.clean</string></dict></plist>\n'
  local inactive=$((now - 40 * 86400))
  g65_scan_now "$bad" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the old dependency evidence'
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
  before=$(tree_digest "$bad")
  g65_inv retire --manifest "$manifest" --root "$bad" --evidence "$evidence" --now "$now" --json
  assert_eq 76 "$G65_RC" "the old dependency blocks retirement ($G65_OUT $G65_ERR)"
  assert_eq old_dependency "$(g65_jget "$G65_OUT" id)" 'the old dependency refusal names its check'
  assert_eq "$before" "$(tree_digest "$bad")" 'the refused retirement kept the root intact'

  g65_scan_now "$clean" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the clean retirement evidence'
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
  g65_inv retire --manifest "$manifest" --root "$clean" --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the clean root retires as review only ($G65_OUT $G65_ERR)"
  assert_eq review "$(g65_jget "$G65_OUT" state)" 'the clean retirement reports review'

  g65_retire_payload "$payload" "$now"
  g65_mutate "$payload" \
    $'doc["items"].find { |i| i["name"] == "files-notes" }["source"] = "/Users/alice-old/.config"'
  g65_retire_check retire "$payload"
  assert_eq 76 "$G65_RC" "the observer refuses an old path in the report ($G65_ERR)"
  assert_contains 'old dependency' "$G65_ERR" 'the observer names the old dependency'
}

t_65_12() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json payload=$G65/payload.json
  now=$(date +%s)
  local inactive=$((now - 12 * 86400))
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the day 12 evidence'
path, now, inactive = ARGV
now = now.to_i
inactive = inactive.to_i
doc = JSON.parse(File.read(path))
doc['old_account'] = 'alice-old'
doc['handovers'] = [now - (50 * 86_400), inactive]
doc['inactive_since'] = inactive
doc['switch_complete'] = true
doc['independent_operation'] = true
doc['unresolved_failures'] = []
doc['backup']['verified_at'] = now - (11 * 86_400)
doc['restore']['accepted_at'] = now - (10 * 86_400)
doc['approval'] = {
  'action' => 'remove', 'account' => 'alice-old',
  'sha256' => doc['backup']['sha256'], 'approved_at' => now - 86_400
}
File.write(path, JSON.generate(doc))
RUBY
  local before
  before=$(tree_digest "$root")
  g65_inv retire --manifest "$manifest" --root "$root" --evidence "$evidence" --now "$now" --json
  assert_eq 76 "$G65_RC" "the day 12 removal is still held ($G65_OUT $G65_ERR)"
  assert_eq hold "$(g65_jget "$G65_OUT" id)" 'the day 12 refusal names the hold'
  assert_eq '30-day hold' "$(g65_jget "$G65_OUT" text)" 'the day 12 refusal names the 30-day hold'
  assert_eq "$before" "$(tree_digest "$root")" 'the day 12 refusal keeps the root intact'

  g65_retire_payload "$payload" "$now"
  /usr/bin/ruby -rjson - "$payload" "$now" "$inactive" <<'RUBY' || fail 'cannot write the day 12 report'
path, now, inactive = ARGV
now = now.to_i
inactive = inactive.to_i
doc = JSON.parse(File.read(path))
doc['handovers'] = [now - (50 * 86_400), inactive]
doc['inactive_since'] = inactive
doc['backup']['verified_at'] = now - (11 * 86_400)
doc['restore']['accepted_at'] = now - (10 * 86_400)
doc['approval']['approved_at'] = now - 86_400
File.write(path, JSON.generate(doc))
RUBY
  g65_retire_check retire "$payload"
  assert_eq 76 "$G65_RC" "the observer holds the day 12 report ($G65_ERR)"
  assert_contains '30-day hold' "$G65_ERR" 'the observer day 12 refusal names the hold'
}

t_65_13() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json payload=$G65/payload.json
  now=$(date +%s)
  local inactive=$((now - 40 * 86400))
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the unverified restore evidence'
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
doc['restore']['accepted_at'] = now - (40 * 86_400)
doc['approval'] = {
  'action' => 'remove', 'account' => 'alice-old',
  'sha256' => doc['backup']['sha256'], 'approved_at' => now - 86_400
}
File.write(path, JSON.generate(doc))
RUBY
  local before
  before=$(tree_digest "$root")
  g65_inv retire --manifest "$manifest" --root "$root" --evidence "$evidence" --now "$now" --json
  assert_eq 76 "$G65_RC" "the unverified final restore blocks removal ($G65_OUT $G65_ERR)"
  assert_eq restore_not_accepted "$(g65_jget "$G65_OUT" id)" 'the unverified restore names restore acceptance'
  assert_eq "$before" "$(tree_digest "$root")" 'the unverified restore refusal keeps the root intact'

  g65_retire_payload "$payload" "$now"
  /usr/bin/ruby -rjson - "$payload" "$now" "$inactive" <<'RUBY' || fail 'cannot write the unverified report'
path, now, inactive = ARGV
now = now.to_i
inactive = inactive.to_i
doc = JSON.parse(File.read(path))
doc['handovers'] = [inactive]
doc['inactive_since'] = inactive
doc['backup']['verified_at'] = now - (35 * 86_400)
doc['restore']['accepted_at'] = now - (40 * 86_400)
doc['approval']['approved_at'] = now - 86_400
File.write(path, JSON.generate(doc))
RUBY
  g65_retire_check retire "$payload"
  assert_eq 76 "$G65_RC" "the observer refuses the unverified restore ($G65_ERR)"
  assert_contains 'restore not accepted' "$G65_ERR" 'the observer names restore acceptance'
}

t_65_14() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json payload=$G65/payload.json
  now=$(date +%s)
  local inactive=$((now - 40 * 86400))
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the approval evidence'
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
File.write(path, JSON.generate(doc))
RUBY
  g65_inv retire --manifest "$manifest" --root "$root" --evidence "$evidence" --now "$now" --json
  assert_eq 2 "$G65_RC" "a missing approval returns 2 ($G65_OUT $G65_ERR)"
  assert_eq owner_approval "$(g65_jget "$G65_OUT" id)" 'the missing approval names owner approval'
  assert_eq 'explicit owner approval' "$(g65_jget "$G65_OUT" text)" 'the missing approval says explicit owner approval'

  g65_retire_payload "$payload" "$now"
  g65_mutate "$payload" $'doc.delete("approval")'
  g65_retire_check retire "$payload"
  assert_eq 2 "$G65_RC" "the observer returns 2 for missing approval ($G65_ERR)"
  [[ -z $G65_OUT ]] || fail 'the missing approval refusal wrote stdout'
  assert_contains 'explicit owner approval' "$G65_ERR" 'the observer missing approval says explicit owner approval'
  /usr/bin/ruby -rjson - "$payload" "$now" <<'RUBY' || fail 'cannot write the wrong account approval'
path, now = ARGV
now = now.to_i
doc = JSON.parse(File.read(path))
doc['approval'] = {
  'action' => 'remove', 'account' => 'other',
  'sha256' => doc['backup']['sha256'], 'approved_at' => now - 86_400
}
File.write(path, JSON.generate(doc))
RUBY
  g65_retire_check retire "$payload"
  assert_eq 76 "$G65_RC" "a wrong account approval stays 76 ($G65_ERR)"
  assert_contains 'owner approval' "$G65_ERR" 'the wrong account approval names owner approval'
  g65_mutate "$payload" \
    $'doc["approval"]["account"] = "alice-old"'
  g65_retire_check retire "$payload"
  assert_eq 0 "$G65_RC" "the valid approval passes ($G65_ERR)"
}

t_65_15() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json payload=$G65/payload.json
  now=$(date +%s)
  local inactive=$((now - 40 * 86400))
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the rehearsal evidence'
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
doc['rehearsal'] = true
File.write(path, JSON.generate(doc))
RUBY
  g65_inv retire --manifest "$manifest" --root "$root" --evidence "$evidence" --now "$now" --json
  assert_eq 76 "$G65_RC" "an isolated rehearsal does not satisfy retirement ($G65_OUT $G65_ERR)"
  assert_eq incomplete_switch "$(g65_jget "$G65_OUT" id)" 'the rehearsal refusal names the incomplete switch'
  assert_contains 'isolated rehearsal' "$(g65_jget "$G65_OUT" text)" 'the rehearsal refusal names the rehearsal'

  g65_retire_payload "$payload" "$now"
  g65_mutate "$payload" $'doc["rehearsal"] = true'
  g65_retire_check retire "$payload"
  assert_eq 76 "$G65_RC" "the observer refuses a rehearsal ($G65_ERR)"
  assert_contains 'isolated rehearsal' "$G65_ERR" 'the observer rehearsal refusal names the rehearsal'
  g65_mutate "$payload" $'doc.delete("rehearsal")'
  g65_retire_check retire "$payload"
  assert_eq 0 "$G65_RC" "the real switch evidence passes ($G65_ERR)"
}

t_65_16() {
  g65_new
  local now root=$G65/host payload=$G65/payload.json variant=$G65/variant.json
  now=$(date +%s)
  mkdir -p "$root/identity" "$root/installation" "$root/files" "$root/clients" "$root/workflows" ||
    fail 'cannot make the census fixture'
  g65_put "$root/identity/key" $'key\n'
  g65_put "$root/installation/state" $'state\n'
  g65_put "$root/files/note" $'note\n'
  g65_put "$root/files/other-volume.dat" $'volume-data\n'
  g65_put "$root/clients/.hidden-store" $'hidden-store\n'
  g65_put "$root/workflows/job" $'job\n'
  ln -s other-volume.dat "$root/files/current-link" || fail 'cannot make the census symlink'
  /usr/bin/ruby -rjson -rdigest - "$root" "$payload" <<'RUBY' || fail 'cannot build the census payload'
root, out = ARGV
names = Dir.glob(File.join(root, '**', '*'), File::FNM_DOTMATCH).reject do |path|
  base = File.basename(path)
  base == '.' || base == '..'
end.map { |path| path.sub(root + '/', '') }.sort
items = names.map do |name|
  full = File.join(root, name)
  st = File.lstat(full)
  group = name.split('/').first
  bytes = st.symlink? ? File.readlink(full).bytesize : (st.file? ? st.size : 0)
  sha = if st.symlink?
          Digest::SHA256.hexdigest(File.readlink(full))
        elsif st.file?
          Digest::SHA256.file(full).hexdigest
        else
          Digest::SHA256.hexdigest('')
        end
  {
    'name' => name, 'group' => group, 'owner' => "owner-#{group}",
    'source' => full, 'destination' => "/backup/#{name}",
    'bytes' => bytes, 'sha256' => sha, 'mode' => '0600',
    'consumers' => ["writer-#{group}"], 'method' => 'copy',
    'verification' => "verified #{name}", 'rollback' => "rollback #{name}"
  }
end
payload = {
  'observed' => names, 'items' => items, 'census_complete' => true,
  'consistent_copy' => true, 'originals_intact' => true,
  'separate_logins' => true, 'single_writer' => true
}
File.write(out, JSON.generate(payload))
RUBY
  g65_retire_check inventory "$payload"
  assert_eq 0 "$G65_RC" "the complete host census passes ($G65_ERR)"
  local name
  for name in clients/.hidden-store files/other-volume.dat files/current-link; do
    cp "$payload" "$variant" || fail 'cannot copy the census payload'
    /usr/bin/ruby -rjson - "$variant" "$name" <<'RUBY' || fail 'cannot remove the unlisted item'
path, name = ARGV
doc = JSON.parse(File.read(path))
abort 'unlisted item not observed' unless doc['observed'].include?(name)
doc['items'].reject! { |item| item['name'] == name }
File.write(path, JSON.generate(doc))
RUBY
    g65_retire_check inventory "$variant"
    assert_eq 76 "$G65_RC" "the unlisted $name is refused ($G65_ERR)"
    assert_contains 'unlisted item' "$G65_ERR" "the unlisted $name names the unlisted item"
  done
}

t_65_17() {
  g65_new
  local now payload=$G65/payload.json variant=$G65/variant.json
  now=$(date +%s)
  /usr/bin/ruby -rjson -rdigest - "$payload" "$now" <<'RUBY' || fail 'cannot write the exclusion payload'
out, now = ARGV
now = now.to_i
def entry(name, group, method_name, reason = nil, replacement = nil, verified = nil)
  item = {
    'name' => name, 'group' => group, 'owner' => "owner-#{group}",
    'source' => "/srv/#{name}", 'destination' => "/backup/#{name}",
    'bytes' => 16, 'sha256' => Digest::SHA256.hexdigest(name), 'mode' => '0600',
    'consumers' => ["writer-#{group}"], 'method' => method_name,
    'verification' => "verified #{name}", 'rollback' => "rollback #{name}"
  }
  if method_name == 'exclude'
    item['reason'] = reason
    item['replacement'] = replacement
    item['replacement_verified'] = verified
  end
  item
end
items = [
  entry('identity-main', 'identity', 'copy'),
  entry('install-state', 'installation', 'recreate'),
  entry('files-notes', 'files', 'copy'),
  entry('models.db', 'clients', 'exclude', 'models are rebuildable', 'omp refetches models', true),
  entry('tern-settings', 'clients', 'exclude', 'settings live in agent-config', 'config restores Tern settings', true),
  entry('carly-folder', 'workflows', 'exclude', 'Carly data belongs to the owner', 'Carly folder comes from owner backup', true)
]
doc = {
  'observed' => items.map { |item| item['name'] }, 'items' => items,
  'census_complete' => true, 'consistent_copy' => true,
  'originals_intact' => true, 'separate_logins' => true, 'single_writer' => true
}
File.write(out, JSON.generate(doc))
RUBY
  g65_retire_check inventory "$payload"
  assert_eq 0 "$G65_RC" "the three proven exclusions pass ($G65_ERR)"
  local name
  for name in models.db tern-settings carly-folder; do
    cp "$payload" "$variant" || fail 'cannot copy the exclusion payload'
    /usr/bin/ruby -rjson - "$variant" "$name" <<'RUBY' || fail 'cannot remove the exclusion proof'
path, name = ARGV
doc = JSON.parse(File.read(path))
item = doc['items'].find { |i| i['name'] == name }
item.delete('replacement')
File.write(path, JSON.generate(doc))
RUBY
    g65_retire_check inventory "$variant"
    assert_eq 76 "$G65_RC" "the missing replacement for $name is refused ($G65_ERR)"
    assert_contains 'exclusion not proven' "$G65_ERR" "the missing replacement for $name names the exclusion check"
    cp "$payload" "$variant" || fail 'cannot copy the exclusion payload'
    /usr/bin/ruby -rjson - "$variant" "$name" <<'RUBY' || fail 'cannot unverify the exclusion proof'
path, name = ARGV
doc = JSON.parse(File.read(path))
doc['items'].find { |i| i['name'] == name }['replacement_verified'] = false
File.write(path, JSON.generate(doc))
RUBY
    g65_retire_check inventory "$variant"
    assert_eq 76 "$G65_RC" "the unverified replacement for $name is refused ($G65_ERR)"
    cp "$payload" "$variant" || fail 'cannot copy the exclusion payload'
    /usr/bin/ruby -rjson - "$variant" "$name" <<'RUBY' || fail 'cannot remove the exclusion reason'
path, name = ARGV
doc = JSON.parse(File.read(path))
doc['items'].find { |i| i['name'] == name }.delete('reason')
File.write(path, JSON.generate(doc))
RUBY
    g65_retire_check inventory "$variant"
    assert_eq 76 "$G65_RC" "the missing reason for $name is refused ($G65_ERR)"
  done
}

t_65_18() {
  g65_new
  local home=$G65/home report=$G65/report.json now
  now=$(date +%s)
  mkdir -p "$home/.omp/agent" "$home/scratch" "$home/Library/Application Support/Tern/carly" \
    "$home/backups/tern" "$G65/tarroot/code" || fail 'cannot make the backup fixture'
  g65_put "$home/.omp/agent/models.db" $'models are rebuildable\n'
  g65_put "$home/.omp/agent/config.yml" $'model: one\n'
  g65_put "$home/scratch/notes.txt" $'note\n'
  g65_put "$home/Library/Application Support/Tern/carly/SOUL.md" $'carly\n'
  g65_put "$home/backups/tern/settings.json" $'{}\n'
  cp "$UG_REPO_ROOT/host/backup-paths" "$G65/tarroot/code/backup-paths" ||
    fail 'cannot copy the backup manifest'
  render "$UG_REPO_ROOT/host/agent/agent-home-tar" "$G65/tarroot/code/agent-home-tar" \
    AGENT_HOME="$home" ROOT="$G65/tarroot"
  chmod +x "$G65/tarroot/code/agent-home-tar" || fail 'cannot open the rendered tar tool'
  G65_RC=0
  "$G65/tarroot/code/agent-home-tar" >"$G65/agent.tar" 2>"$G65/tar.err" || G65_RC=$?
  assert_eq 0 "$G65_RC" "the archive succeeds ($(<"$G65/tar.err"))"
  local members
  members=$(/usr/bin/tar -tf "$G65/agent.tar" | LC_ALL=C sort | paste -sd ' ' -)
  assert_contains './.omp/agent/config.yml' "$members" 'the archive keeps the agent config'
  assert_contains './scratch/notes.txt' "$members" 'the archive keeps scratch notes'
  [[ $members != *'models.db'* ]] || fail 'the archive included models.db'
  [[ $members != *'Tern'* && $members != *'carly'* && $members != *'backups/tern'* ]] ||
    fail 'the archive included Tern or Carly stores'
  /usr/bin/ruby -rjson -rdigest - "$report" "$now" <<'RUBY' || fail 'cannot write the snapshot report'
out, now = ARGV
now = now.to_i
def item(name, group, method_name, owner, reason = nil, replacement = nil, verified = nil)
  record = {
    'name' => name, 'group' => group, 'owner' => owner,
    'source' => "/srv/#{name}", 'destination' => "/backup/#{name}",
    'bytes' => 16, 'sha256' => Digest::SHA256.hexdigest(name), 'mode' => '0600',
    'consumers' => ["writer-#{group}"], 'method' => method_name,
    'verification' => "verified #{name}", 'rollback' => "rollback #{name}"
  }
  if method_name == 'exclude'
    record['reason'] = reason
    record['replacement'] = replacement
    record['replacement_verified'] = verified
  end
  record
end
items = [
  item('identity-main', 'identity', 'copy', 'agent'),
  item('install-state', 'installation', 'recreate', 'agent'),
  item('files-notes', 'files', 'copy', 'agent'),
  item('models.db', 'clients', 'exclude', 'agent', 'models are rebuildable', 'omp refetches models', true),
  item('tern-settings', 'clients', 'exclude', 'owner', 'settings live in agent-config', 'config restores Tern settings', true),
  item('carly-folder', 'workflows', 'exclude', 'owner', 'Carly data belongs to the owner', 'Carly folder comes from owner backup', true)
]
report = {
  'observed' => items.map { |entry| entry['name'] }, 'items' => items,
  'census_complete' => true, 'consistent_copy' => true,
  'originals_intact' => true, 'separate_logins' => true, 'single_writer' => true
}
File.write(out, JSON.generate(report))
RUBY
  g65_retire_check inventory "$report"
  assert_eq 0 "$G65_RC" "the report with all three exclusions passes ($G65_ERR)"
  /usr/bin/ruby -rjson - "$report" <<'RUBY' || fail 'the report does not list the three excluded stores'
doc = JSON.parse(File.read(ARGV[0]))
%w[models.db tern-settings carly-folder].each do |name|
  item = doc['items'].find { |i| i['name'] == name && i['method'] == 'exclude' }
  abort "missing exclusion #{name}" unless item
  abort "missing owner for #{name}" unless item['owner'].is_a?(String) && !item['owner'].strip.empty?
  abort "missing reason for #{name}" unless item['reason'].is_a?(String) && !item['reason'].strip.empty?
end
RUBY
  g65_mutate "$report" \
    $'item = doc["items"].find { |i| i["name"] == "models.db" }; item.delete("reason")'
  g65_retire_check inventory "$report"
  assert_eq 76 "$G65_RC" "the report without a models.db reason is refused ($G65_ERR)"
  assert_contains 'exclusion not proven' "$G65_ERR" 'the report missing models.db reason names the exclusion'
}

t_65_19() {
  g65_new
  local now shared_bytes old_only_bytes new_bytes
  now=$(date +%s)
  shared_bytes=$(printf 'shared-block\n' | wc -c | tr -d ' ')
  old_only_bytes=$(printf 'old-only\n' | wc -c | tr -d ' ')
  new_bytes=$(printf 'new-only\n' | wc -c | tr -d ' ')
  mkdir -p "$G65/old" "$G65/snap" "$G65/old2" "$G65/snap2" || fail 'cannot make the space roots'
  g65_put "$G65/old/shared.bin" $'shared-block\n'
  g65_put "$G65/old/old.bin" $'old-only\n'
  g65_put "$G65/snap/shared.bin" $'shared-block\n'
  g65_put "$G65/snap/new.bin" $'new-only\n'
  g65_inv space --old "$G65/old" --snapshot "$G65/snap" --json
  assert_eq 0 "$G65_RC" "the separate-copy space comparison succeeds ($G65_OUT $G65_ERR)"
  assert_eq 0 "$(g65_jget "$G65_OUT" shared_bytes)" 'separate equal content is not shared storage'
  assert_eq 0 "$(g65_jget "$G65_OUT" shared_blocks)" 'separate equal files have no shared blocks'
  assert_eq "$(g65_jget "$G65_OUT" logical_bytes)" "$(g65_jget "$G65_OUT" combined_bytes)" \
    'separate equal content counts both copies in combined bytes'
  assert_eq "$((shared_bytes + new_bytes))" "$(g65_jget "$G65_OUT" additional_bytes)" \
    'separate equal content counts all snapshot bytes as additional'
  assert_eq "$((shared_bytes + old_only_bytes))" "$(g65_jget "$G65_OUT" recoverable_bytes)" \
    'separate equal content counts all old bytes as recoverable'

  g65_put "$G65/old2/shared.bin" $'shared-block\n'
  g65_put "$G65/old2/old.bin" $'old-only\n'
  g65_put "$G65/snap2/new.bin" $'new-only\n'
  ln "$G65/old2/shared.bin" "$G65/snap2/shared.bin" || fail 'cannot make the shared hardlink'
  g65_inv space --old "$G65/old2" --snapshot "$G65/snap2" --json
  assert_eq 0 "$G65_RC" "the shared-storage space comparison succeeds ($G65_OUT $G65_ERR)"
  assert_eq "$shared_bytes" "$(g65_jget "$G65_OUT" shared_bytes)" 'shared storage counts once'
  assert_eq 1 "$(g65_jget "$G65_OUT" shared_blocks)" 'shared storage reports one shared block'
  assert_eq "$new_bytes" "$(g65_jget "$G65_OUT" additional_bytes)" 'shared storage adds no bytes for the shared block'
  assert_eq "$old_only_bytes" "$(g65_jget "$G65_OUT" recoverable_bytes)" 'shared storage is not counted as recoverable'
  [[ $(g65_jget "$G65_OUT" combined_bytes) -lt $(g65_jget "$G65_OUT" logical_bytes) ]] ||
    fail 'shared storage was not counted once in combined bytes'
}

t_65_20() {
  g65_new
  local now root=$G65/old manifest=$G65/manifest.json evidence=$G65/evidence.json archive=$G65/archive.tar.gz
  now=$(date +%s)
  g65_make_root "$root"
  /usr/bin/sqlite3 "$root/data/sessions.db" <<'SQL' >/dev/null || fail 'cannot make the restored store'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  g65_put_mode "$root/data/journal.jsonl" $'{"op":"begin"}\n{"op":"commit"}\n' 0600
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  g65_inv compact --manifest "$manifest" --evidence "$evidence" --source "$root" \
    --target "$archive" --now "$now" --json
  assert_eq 0 "$G65_RC" "the archive is written ($G65_OUT $G65_ERR)"
  mv "$root" "$G65/old-hidden" || fail 'cannot hide the original root'
  g65_inv restore --manifest "$manifest" --evidence "$evidence" --archive "$archive" \
    --target "$G65/restored" --now "$now" --json
  assert_eq 0 "$G65_RC" "the isolated archive restore succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" archive_restore)" 'the isolated restore reports an archive'
  assert_eq true "$(g65_jget "$G65_OUT" restored)" 'the isolated restore reports restored'
  assert_eq 'one' "$(/usr/bin/sqlite3 "$G65/restored/data/sessions.db" 'select text from turns;')" \
    'the isolated restore keeps the committed store row'
  cmp -s "$G65/restored/data/journal.jsonl" "$G65/old-hidden/data/journal.jsonl" ||
    fail 'the isolated restore keeps the journal'
  [[ ! -e $root ]] || fail 'the old account home is still present'
  g65_driver "$UG_REPO_ROOT/tests/proof-drivers/c14-isolated-restore.sh" C14.55 \
    isolated_restore_without_original 65.20 \
    'run tests/proof-drivers/c14-isolated-restore.sh on macOS after the archive restore with --restored ROOT --manifest FILE --evidence FILE --program PATH --old-home ABSENT_PATH while the old account home is absent'
}

t_65_21() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json payload=$G65/payload.json
  now=$(date +%s)
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  local dev other
  dev=$(/usr/bin/ruby -e 'print File.stat(ARGV[0]).dev' "$G65")
  other=$(/usr/bin/ruby -e 'd = File.stat("/dev").dev; print(d == ARGV[0].to_i ? d + 1 : d)' "$dev")
  /usr/bin/ruby -rjson - "$evidence" "$dev" <<'RUBY' || fail 'cannot set the same source volume'
path, dev = ARGV
doc = JSON.parse(File.read(path))
doc['backup']['source_volume'] = dev
doc['restore']['target_volume'] = dev
File.write(path, JSON.generate(doc))
RUBY
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out" \
    --evidence "$evidence" --now "$now" --json
  assert_eq 76 "$G65_RC" "a same-volume clone restore is refused ($G65_OUT $G65_ERR)"
  assert_eq not_independent "$(g65_jget "$G65_OUT" id)" 'the same-volume clone names independence'
  [[ ! -e $G65/out && ! -L $G65/out ]] || fail 'the refused same-volume restore created a target'

  local same=$G65/same.json
  cp "$evidence" "$same" || fail 'cannot copy the same-volume evidence'
  /usr/bin/ruby -rjson - "$same" <<'RUBY' || fail 'cannot mark the same-volume flag'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['backup'].delete('source_volume')
doc['restore'].delete('target_volume')
doc['backup']['same_volume'] = true
File.write(path, JSON.generate(doc))
RUBY
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out-same" \
    --evidence "$same" --now "$now" --json
  assert_eq 76 "$G65_RC" "the explicit same-volume flag is refused ($G65_OUT $G65_ERR)"
  assert_eq not_independent "$(g65_jget "$G65_OUT" id)" 'the same-volume flag names independence'

  local other_evidence=$G65/other.json
  cp "$evidence" "$other_evidence" || fail 'cannot copy the independent evidence'
  /usr/bin/ruby -rjson - "$other_evidence" "$other" <<'RUBY' || fail 'cannot set the other target volume'
path, other = ARGV
doc = JSON.parse(File.read(path))
doc['restore']['target_volume'] = other
File.write(path, JSON.generate(doc))
RUBY
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out-other" \
    --evidence "$other_evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "a proof from another volume passes ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" target_verified)" 'the other-volume restore verifies the target'

  g65_retire_payload "$payload" "$now"
  /usr/bin/ruby -rjson - "$payload" "$dev" <<'RUBY' || fail 'cannot set the observer same-volume evidence'
path, dev = ARGV
doc = JSON.parse(File.read(path))
doc['backup']['source_volume'] = dev
doc['restore']['target_volume'] = dev
File.write(path, JSON.generate(doc))
RUBY
  g65_retire_check restore "$payload"
  assert_eq 76 "$G65_RC" "the observer refuses the same-volume clone ($G65_ERR)"
  assert_contains 'not independent' "$G65_ERR" 'the observer same-volume refusal names independence'
}

t_65_22() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json owner_manifest=$G65/owner-manifest.json owner_evidence=$G65/owner-evidence.json
  now=$(date +%s)
  g65_make_root "$root"
  g65_put_mode "$root/data/secret.key" $'sekrit\n' 0600
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  cp -R "$root" "$G65/wrong-mode" || fail 'cannot copy the tampered root'
  chmod 0644 "$G65/wrong-mode/data/secret.key" || fail 'cannot make the restored secret world readable'
  local before
  before=$(tree_digest "$G65/wrong-mode")
  g65_inv restore --manifest "$manifest" --source "$G65/wrong-mode" --target "$G65/out-mode" \
    --evidence "$evidence" --now "$now" --json
  assert_eq 77 "$G65_RC" "a restored secret with mode 0644 is refused ($G65_OUT $G65_ERR)"
  assert_eq metadata_mismatch "$(g65_jget "$G65_OUT" id)" 'the restored secret mode names metadata mismatch'
  [[ ! -e $G65/out-mode && ! -L $G65/out-mode ]] || fail 'the refused metadata restore created a target'
  assert_eq "$before" "$(tree_digest "$G65/wrong-mode")" 'the refused metadata restore changed the source'

  /usr/bin/ruby -rjson -I "$UG_REPO_ROOT/migrate" -raccount - "$manifest" "$owner_manifest" <<'RUBY' || fail 'cannot build the old owner manifest'
src, out = ARGV
require 'json'
require 'account'
doc = JSON.parse(File.read(src))
item = doc['items'].find { |i| i['category'] == 'data' && i['name'] == 'secret.key' }
abort 'secret item missing' unless item
item['uid'] = Process.uid + 1
item['gid'] = Process.gid + 1
doc['manifest_sha256'] = UG::Transfer.manifest_digest(doc['items'], doc['inactive_since'])
File.write(out, JSON.generate(doc))
RUBY
  /usr/bin/ruby -rjson - "$owner_manifest" "$owner_evidence" "$now" <<'RUBY' || fail 'cannot write the old owner evidence'
manifest_path, out, now = ARGV
manifest = JSON.parse(File.read(manifest_path))
now = now.to_i
total = manifest['items'].select { |i| i['kind'] == 'file' }.sum { |i| i['bytes'] }
doc = {
  'manifest_sha256' => manifest['manifest_sha256'],
  'inactive_since' => manifest['inactive_since'],
  'backup' => {
    'sha256' => 'b' * 64, 'verified_at' => now - (95 * 86_400),
    'independent' => true, 'encrypted' => true, 'protected' => true
  },
  'restore' => {
    'sha256' => 'b' * 64, 'accepted_at' => now - (90 * 86_400),
    'fresh_root' => true, 'original_absent' => true, 'launches_disabled' => true,
    'reauthorization_required' => true, 'stores_reopened' => true,
    'metadata_matches' => true, 'workflow_passed' => true,
    'free_bytes' => (total * 2) + 1, 'required_bytes' => total
  }
}
File.write(out, JSON.generate(doc))
RUBY
  g65_inv verify --manifest "$owner_manifest" --root "$G65/wrong-mode" \
    --evidence "$owner_evidence" --now "$now" --json
  assert_eq 77 "$G65_RC" "the old numeric owner is refused ($G65_OUT $G65_ERR)"
  assert_eq metadata_mismatch "$(g65_jget "$G65_OUT" id)" 'the old numeric owner names metadata mismatch'
  g65_inv verify --manifest "$owner_manifest" --root "$root" \
    --evidence "$owner_evidence" --now "$now" --json
  assert_eq 77 "$G65_RC" "the unchanged old numeric owner is refused too ($G65_OUT $G65_ERR)"
}

t_65_23() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json failed=$G65/failed.json
  now=$(date +%s)
  g65_make_root "$root"
  /usr/bin/sqlite3 "$root/data/sessions.db" <<'SQL' >/dev/null || fail 'cannot make the workflow database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  g65_inv verify --manifest "$manifest" --root "$root" --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the passing workflow verifies ($G65_OUT $G65_ERR)"
  cp "$evidence" "$failed" || fail 'cannot copy the failed workflow evidence'
  g65_mutate "$failed" $'doc["restore"]["workflow_passed"] = false'
  g65_inv verify --manifest "$manifest" --root "$root" --evidence "$failed" --now "$now" --json
  assert_eq 1 "$G65_RC" "the failed workflow refuses verify with 1 ($G65_OUT $G65_ERR)"
  assert_eq workflow_failed "$(g65_jget "$G65_OUT" id)" 'the failed workflow names its check'
  assert_eq 'workflow failed' "$(g65_jget "$G65_OUT" text)" 'the failed workflow names the failure'
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out" \
    --evidence "$failed" --now "$now" --json
  assert_eq 1 "$G65_RC" "the failed workflow blocks restore with 1 ($G65_OUT $G65_ERR)"
  [[ ! -e $G65/out && ! -L $G65/out ]] || fail 'the failed workflow restore created a target'
  g65_driver "$UG_REPO_ROOT/tests/proof-drivers/c14-workflow-restore.sh" C14.58 \
    workflow_failure_blocks_restore 65.23 \
    'run tests/proof-drivers/c14-workflow-restore.sh on macOS with --restored ROOT --manifest FILE --evidence FILE --workflow COMMAND --missing-link PATH where COMMAND is the restored workflow program that needs the missing config link'
}

t_65_24() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST lockpid ready=$SV_T/lock.ready
  printf 'forward\n' >"$SV_ST/move_id"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id forward on one
  assert_eq 0 "$SW6_RC" "the forward move succeeds ($SW6_OUT)"
  [[ -f $SW6_NEW_PLIST && ! -e $SV_ST/loaded/gui_501_com_old_one ]] ||
    fail 'the forward move did not replace the old job'

  /usr/bin/ruby -e 'f = File.open(ARGV[0], File::RDWR); exit 3 unless f.flock(File::LOCK_EX | File::LOCK_NB); File.write(ARGV[1], "ready\n"); sleep 30' \
    "$res" "$ready" &
  lockpid=$!
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -e $ready ]] && break
    sleep 0.05
  done
  [[ -e $ready ]] || fail 'the resource lock holder did not start'
  : >"$rec"
  chmod 600 "$rec"
  printf 'reverse\n' >"$SV_ST/move_id"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id reverse off one
  kill "$lockpid" 2>/dev/null || true
  wait "$lockpid" 2>/dev/null || true
  assert_eq 75 "$SW6_RC" "a held resource blocks the reverse move ($SW6_OUT)"
  assert_eq switch-resource "$(sw6_field id)" 'the reverse resource refusal names the resource'
  assert_eq 'resource still held' "$(sw6_field text)" 'the reverse resource refusal names the held resource'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the reverse move started the old job while the resource was held'
  if grep -q -x -F -- "bootstrap gui/501 $plist" "$SV_ST/launchctl.log"; then
    fail 'the reverse move bootstrapped the old job while the resource was held'
  fi
  [[ ! -e $SW6_NEW_PLIST && ! -e $SV_ST/loaded/user_$(id -u)/underground.svc.one ]] ||
    fail 'the refused reverse move left the new job active'
}

t_65_25() {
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
  local old_digest new_digest before
  old_digest=$(tree_digest "$old")
  new_digest=$(tree_digest "$new")
  before=$(tree_digest "$old")
  g65_inv retire --manifest "$manifest" --root "$old" --evidence "$evidence" --now "$now" --json
  assert_eq 2 "$G65_RC" "the expired hold without approval still refuses retirement ($G65_OUT $G65_ERR)"
  assert_eq owner_approval "$(g65_jget "$G65_OUT" id)" 'the expired hold refusal names owner approval'
  assert_eq "$before" "$(tree_digest "$old")" 'the expired hold refusal keeps the old account intact'

  g65_inv return --manifest "$manifest" --source "$old" --newer "$new" \
    --held "$G65/held" --target "$G65/restored-old" --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the fallback returns the old account ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" return_gate)" 'the fallback reports the return gate'
  assert_eq true "$(g65_jget "$G65_OUT" restored_old_copy)" 'the fallback reports the restored old copy'
  assert_eq true "$(g65_jget "$G65_OUT" held_newer_copy)" 'the fallback reports the held newer copy'
  assert_eq "$old_digest" "$(tree_digest "$G65/restored-old")" 'the restored old copy matches the old account'
  assert_eq "$new_digest" "$(tree_digest "$G65/held")" 'the held newer copy matches the new account'
  assert_eq "$old_digest" "$(tree_digest "$old")" 'the fallback kept the old account intact'
  assert_eq "$new_digest" "$(tree_digest "$new")" 'the fallback kept the new account intact'

  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" ||
    fail 'cannot prepare the reverse switch fixture'
  sv_proof_fixture one
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "the forward switch succeeds ($SV_SW_OUT)"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" off one
  assert_eq true "$(sv_sw_field ok)" "the reverse switch succeeds ($SV_SW_OUT)"
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the reverse switch did not restore the old service'
  g65_driver "$UG_REPO_ROOT/tests/proof-drivers/c14-expired-hold-fallback.sh" C14.62 \
    expired_hold_fallback_available 65.25 \
    'run tests/proof-drivers/c14-expired-hold-fallback.sh on macOS after 30 full days without approval with --manifest FILE --evidence FILE --old-root DIR --new-root DIR'
}

t_65_26() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json
  now=$(date +%s)
  local inactive=$((now - 31 * 86400))
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$inactive"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" "$now" "$inactive" <<'RUBY' || fail 'cannot write the day 31 evidence'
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
  local old_account=$G65/old-account final_backup=$G65/final-backup snapshot=$G65/snapshot
  g65_put "$old_account/data/profile" $'old data\n'
  g65_put "$final_backup/last.tar" $'final backup\n'
  g65_put "$snapshot/state.json" $'snapshot\n'
  local before_old before_backup before_snapshot
  before_old=$(tree_digest "$old_account")
  before_backup=$(tree_digest "$final_backup")
  before_snapshot=$(tree_digest "$snapshot")
  g65_inv maintenance tick --manifest "$manifest" --evidence "$evidence" --root "$root" \
    --old-account "$old_account" --final-backup "$final_backup" --snapshot "$snapshot" \
    --now "$now" --json
  assert_eq 0 "$G65_RC" "the day 31 tick succeeds ($G65_OUT $G65_ERR)"
  assert_eq tick "$(g65_jget "$G65_OUT" action)" 'the tick names its action'
  assert_eq review "$(g65_jget "$G65_OUT" state)" 'the day 31 tick reports review'
  assert_eq true "$(g65_jget "$G65_OUT" hold_elapsed)" 'the day 31 tick reports the elapsed hold'
  assert_eq "$((inactive + 30 * 86400))" "$(g65_jget "$G65_OUT" hold_until)" 'the tick reports the hold date'
  assert_eq false "$(g65_jget "$G65_OUT" remove)" 'the day 31 tick removes nothing'
  assert_eq false "$(g65_jget "$G65_OUT" removed)" 'the day 31 tick reports removed false'
  assert_eq false "$(g65_jget "$G65_OUT" deleted)" 'the day 31 tick reports deleted false'
  assert_eq false "$(g65_jget "$G65_OUT" timer_installed)" 'the day 31 tick installs no timer'
  assert_eq false "$(g65_jget "$G65_OUT" removal_automatic)" 'the day 31 tick is not automatic'
  assert_eq true "$(g65_jget "$G65_OUT" old_account_preserved)" 'the day 31 tick preserves the old account'
  assert_eq true "$(g65_jget "$G65_OUT" final_backup_preserved)" 'the day 31 tick preserves the final backup'
  assert_eq true "$(g65_jget "$G65_OUT" snapshot_preserved)" 'the day 31 tick preserves the snapshot'
  assert_eq dir "$(g65_jget "$G65_OUT" old_account_state)" 'the tick observes the old account folder'
  assert_eq dir "$(g65_jget "$G65_OUT" final_backup_state)" 'the tick observes the final backup folder'
  assert_eq dir "$(g65_jget "$G65_OUT" snapshot_state)" 'the tick observes the snapshot folder'
  assert_eq "$before_old" "$(tree_digest "$old_account")" 'the day 31 tick kept the old account intact'
  assert_eq "$before_backup" "$(tree_digest "$final_backup")" 'the day 31 tick kept the final backup intact'
  assert_eq "$before_snapshot" "$(tree_digest "$snapshot")" 'the day 31 tick kept the snapshot intact'
}

t_65_27() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json copied=$G65/copied.json
  now=$(date +%s)
  g65_make_root "$root"
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  /usr/bin/ruby -rjson - "$evidence" <<'RUBY' || fail 'cannot add reauthorization references'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['restore']['reauthorization'] = {
  'credential_references' => ['ssh:github', 'keychain:tern'],
  'credential_values_copied' => false,
  'session_copied' => false,
  'old_account_preserved' => true
}
File.write(path, JSON.generate(doc))
RUBY
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out" \
    --evidence "$evidence" --now "$now" --json
  assert_eq 0 "$G65_RC" "the reauthorization restore succeeds ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" reauthorization_required)" 'the restore requires reauthorization'
  assert_eq 2 "$(g65_jget "$G65_OUT" credential_references)" 'the restore counts the credential references'
  assert_eq false "$(g65_jget "$G65_OUT" credential_values_copied)" 'the restore copies no credential values'
  assert_eq false "$(g65_jget "$G65_OUT" session_copied)" 'the restore copies no session'
  assert_eq true "$(g65_jget "$G65_OUT" old_account_preserved)" 'the restore preserves the old account'
  cp "$evidence" "$copied" || fail 'cannot copy the reauthorization evidence'
  g65_mutate "$copied" $'doc["restore"]["reauthorization"]["credential_values_copied"] = true'
  g65_inv restore --manifest "$manifest" --source "$root" --target "$G65/out2" \
    --evidence "$copied" --now "$now" --json
  assert_eq 76 "$G65_RC" "copied credential values are refused ($G65_OUT $G65_ERR)"
  assert_eq unsafe_restore "$(g65_jget "$G65_OUT" id)" 'the copied credential refusal names the unsafe restore'
  [[ ! -e $G65/out2 && ! -L $G65/out2 ]] || fail 'the refused copied credential restore created a target'
  g65_driver "$UG_REPO_ROOT/tests/proof-drivers/c14-restored-login.sh" C14.67 \
    restored_login_requires_reauthorization 65.27 \
    'run tests/proof-drivers/c14-restored-login.sh on macOS with --restored-home DIR --evidence FILE --login-probe COMMAND after restoring the account without copied credentials or sessions'
}

t_65_28() {
  g65_new
  local now root=$G65/root manifest=$G65/manifest.json evidence=$G65/evidence.json archive=$G65/archive.tar.gz
  now=$(date +%s)
  g65_make_root "$root"
  g65_put "$root/data/extra.txt" $'extra data\n'
  g65_scan_now "$root" "$manifest" "$now" "$((now - 10 * 86400))"
  g65_evidence "$manifest" "$evidence" "$now"
  local total
  total=$(/usr/bin/ruby -rjson -e 'm=JSON.parse(File.read(ARGV[0])); print m["items"].select { |i| i["kind"] == "file" }.sum { |i| i["bytes"] }' "$manifest")
  local required
  required=$(g65_jget "$(<"$evidence")" restore.required_bytes)
  g65_inv compact --manifest "$manifest" --evidence "$evidence" --source "$root" \
    --target "$archive" --now "$now" --json
  assert_eq 0 "$G65_RC" "the compact archive is written ($G65_OUT $G65_ERR)"
  local root_digest archive_sha manifest_sha evidence_sha children
  root_digest=$(tree_digest "$root")
  archive_sha=$(_ug_sha256 <"$archive")
  manifest_sha=$(_ug_sha256 <"$manifest")
  evidence_sha=$(_ug_sha256 <"$evidence")
  children=$(cd "$G65" && printf '%s\n' * | LC_ALL=C sort)
  g65_inv restore --manifest "$manifest" --evidence "$evidence" --archive "$archive" \
    --target "$G65/out" --now "$now" --free-bytes "$((required - 1))" --json
  assert_eq 76 "$G65_RC" "the archive preflight refuses low destination space ($G65_OUT $G65_ERR)"
  assert_eq free_space "$(g65_jget "$G65_OUT" id)" 'the archive preflight names free space'
  [[ ! -e $G65/out && ! -L $G65/out ]] || fail 'the refused archive restore created a target'
  assert_eq "$children" "$(cd "$G65" && printf '%s\n' * | LC_ALL=C sort)" 'the refused archive restore left no partial staging folder'
  assert_eq "$archive_sha" "$(_ug_sha256 <"$archive")" 'the refused archive restore kept the archive intact'
  assert_eq "$manifest_sha" "$(_ug_sha256 <"$manifest")" 'the refused archive restore kept the manifest intact'
  assert_eq "$evidence_sha" "$(_ug_sha256 <"$evidence")" 'the refused archive restore kept the evidence intact'
  assert_eq "$root_digest" "$(tree_digest "$root")" 'the refused archive restore kept the current root intact'

  g65_inv restore --manifest "$manifest" --evidence "$evidence" --archive "$archive" \
    --target "$G65/out" --now "$now" --free-bytes "$required" --json
  assert_eq 0 "$G65_RC" "the archive restore succeeds with enough space ($G65_OUT $G65_ERR)"
  assert_eq true "$(g65_jget "$G65_OUT" restored)" 'the archive restore reports restored'
  assert_eq true "$(g65_jget "$G65_OUT" target_verified)" 'the archive restore verifies the target'
  assert_eq 'extra data' "$(<"$G65/out/data/extra.txt")" 'the restored root keeps its file'
}

t_65_29() {
  rn_fixture
  printf 'mac|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  assert_eq good "$(<"$UG_REPO_ROOT/value")" "the value is good"\n}\nt_1_2() {\n  assert_eq two "$(<"$UG_REPO_ROOT/other")" "the other is two"\n}\n' \
    >"$RN_TREE/tests/small.bash"
  printf 'two\n' >"$RN_TREE/other"
  printf '%s\n' '@ 1.1 value' '-good' '+bad' '' '@ 1.2 other' '-two' '+wrong' >"$RN_TREE/tests/breaks/edits"
  rn_counted 0 '{"planned":4,"passed":4,"failed":0}'
  assert_contains 'tests passed: 2' "$(rn_file summary)" 'the counted summary counts both tests'
  assert_contains 'breaks caught: 2' "$(rn_file summary)" 'the counted summary counts both breaks'
}

t_65_30() {
  rp_fixture
  printf 'docs/guide.md\ncore/lib/recovery.rb\n' >"$RP_GH/files"
  rp_commit
  rn_rc=0
  rn_out=$(cd "$RN_TREE" && env -u UG_RUN_DIR HOME="$UG_TMPDIR/home" PATH="$UG_TMPDIR/bin:$PATH" UG_SKIP_DOCS=1 \
    /bin/bash tests/ci local-mac "$RN_BASE" 2>&1) || rn_rc=$?
  assert_eq 0 "$rn_rc" "a non-document core change runs the required Mac tests ($rn_out)"
  assert_contains 'ok 1.1' "$rn_out" 'the required tests ran for the core change'
  rn_run=${rn_out##*results: }
  rn_run=${rn_run%%$'\n'*}
  assert_contains 'skipped: none' "$(rn_file summary)" 'the core change run records no skip'
  assert_contains "**Mac tests: passed** for commit $RP_HEAD." "$(rp_comment)" 'the comment shows the required run passed'
  [[ $(rp_comment) != *'**Mac tests: skipped**'* ]] || fail 'the non-document change was treated as skipped'
}

t_65_31() {
  rn_fixture
  local good_run fail_run first_fail
  rn_ci local-mac
  assert_eq 0 "$rn_rc" "the good evidence run passes ($rn_out)"
  good_run=$rn_run
  [[ -f $good_run/log ]] || fail 'the run folder has no observer log'
  assert_contains 'ok 1.1' "$(<"$good_run/log")" 'the observer log has the test result'
  assert_contains 'caught 1.1' "$(<"$good_run/log")" 'the observer log has the break result'
  printf 'bad\n' >"$RN_TREE/value"
  rn_ci local-mac
  assert_eq 1 "$rn_rc" "the failed evidence run fails ($rn_out)"
  fail_run=$rn_run
  [[ $fail_run != "$good_run" && -d $fail_run ]] || fail 'the failed attempt has no separate retained folder'
  [[ -f $fail_run/log && -f $fail_run/failures && -f $fail_run/errors ]] ||
    fail 'the retained failed attempt is missing its evidence files'
  assert_contains 'failed 1.1' "$(<"$fail_run/failures")" 'the retained failed attempt keeps its failure'
  assert_contains 'ASSERT-FAILED' "$(<"$fail_run/log")" 'the retained failed attempt keeps its log'
  assert_contains 'exit code: 1 (failed)' "$(<"$fail_run/summary")" 'the retained failed attempt keeps its summary'
  first_fail=$fail_run
  rn_ci local-mac
  assert_eq 1 "$rn_rc" "the second failed evidence run fails ($rn_out)"
  [[ -d $first_fail && -f $first_fail/log && -f $first_fail/failures ]] ||
    fail 'the previous failed attempt was not retained'
  [[ -d $good_run && -f $good_run/log ]] || fail 'the earlier good attempt was not retained'
}

t_65_32() {
  rn_fixture
  printf 'bad\n' >"$RN_TREE/value"
  rn_ci local-mac
  assert_eq 1 "$rn_rc" "the baseline failure ends with 1 ($rn_out)"
  assert_contains 'failed 1.1' "$(rn_file failures)" 'the baseline failure names the test'
  assert_eq '' "$(rn_file errors)" 'the baseline failure is not a crash'
  assert_contains 'tests end 1 ' "$(rn_file phases)" 'the phase ledger records the test failure exit'
  [[ $(rn_file phases) != *'breaks start'* ]] || fail 'the breaks phase started after a baseline failure'
  assert_eq '' "$(rn_file breaks)" 'a baseline failure ran no break'
  assert_contains 'breaks caught: 0' "$(rn_file summary)" 'the summary counts no caught break'
}

t_65_33() {
  rn_fixture
  printf 'linux|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\nok 1.2\n' >"$RN_BASE/linux/one-run/tests"
  printf 'caught 1.1\n' >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 66 "$rn_rc" "a missing final break result is refused ($rn_out)"
  assert_contains 'missing tests/ci final' "$(rn_file errors)" 'the missing final break names the final check'
  assert_contains 'did not run each planned test and break once' "$(rn_file errors)" 'the missing final break explains the mismatch'
  assert_contains 'caught 1.2' "$(rn_file errors)" 'the missing final break names the missing test id'
  assert_eq '' "$(rn_file failures)" 'a missing final break is not a failure'
  assert_eq '' "$(rn_file tests)" 'the refused artifact is not copied into the run'
  assert_eq '' "$(rn_file breaks)" 'the refused artifact breaks are not copied into the run'
  assert_contains 'results missing: 1' "$(rn_file summary)" 'the summary counts the missing result'
}

t_65_34() {
  rn_fixture
  printf 'mac|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  exit 9\n}\n' >"$RN_TREE/tests/small.bash"
  rn_ci local-mac
  assert_eq 70 "$rn_rc" "the crashed test ends with 70 ($rn_out)"
  assert_contains 'crashed 1.2' "$(rn_file errors)" 'the crashed test is named'
  assert_contains 'tests end 70 ' "$(rn_file phases)" 'the phase ledger records the crash exit'
  [[ $(rn_file phases) != *'breaks start'* ]] || fail 'the breaks phase started after a crashed test'
  assert_eq '' "$(rn_file breaks)" 'a crashed test ran no break'
  assert_contains 'crashed: 1' "$(rn_file summary)" 'the summary counts the crashed test'
  assert_contains 'tests passed: 1' "$(rn_file summary)" 'the summary counts the passing sibling'
}

t_65_35() {
  rn_fixture
  printf 'mac|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  assert_eq good "$(<"$UG_REPO_ROOT/value")" "the value is good"\n}\nt_1_2() {\n  exit 9\n}\n' \
    >"$RN_TREE/tests/small.bash"
  printf 'other\n' >"$RN_TREE/other"
  printf '%s\n' '@ 1.1 value' '-good' '+bad' '' '@ 1.2 other' '-other' '+changed' >"$RN_TREE/tests/breaks/edits"
  rn_counted 70 '{"planned":4,"passed":1,"failed":1}'
  assert_contains 'tests passed: 1' "$(rn_file summary)" 'the mixed counted summary counts the passing sibling'
  assert_contains 'crashed: 1' "$(rn_file summary)" 'the mixed counted summary counts the crash'
}

t_65_36() {
  rn_fixture
  printf 'mac|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 'right\n' >"$RN_TREE/other"
  printf 't_1_1() {\n  assert_eq good "$(<"$UG_REPO_ROOT/value")" "the value is good"\n}\nt_1_2() {\n  [[ -e "$UG_REPO_ROOT/other" ]] || fail "the other exists"\n}\n' \
    >"$RN_TREE/tests/small.bash"
  printf '%s\n' '@ 1.1 value' '-good' '+bad' '' '@ 1.2 other' '-right' '+wrong' >"$RN_TREE/tests/breaks/edits"
  rn_ci local-mac
  assert_eq 65 "$rn_rc" "the escaped content break is refused ($rn_out)"
  assert_contains 'missed 1.2' "$(rn_file failures)" 'the escaped break names the existence-only test'
  assert_contains 'still passes with the break' "$(rn_file failures)" 'the escaped break names the escape'
  assert_contains 'caught 1.1' "$(rn_file breaks)" 'the caught sibling break stays caught'
  assert_contains 'tests passed: 2' "$(rn_file summary)" 'the summary counts both passing tests'
  assert_contains 'breaks caught: 1' "$(rn_file summary)" 'the summary counts one caught break'
  assert_contains 'breaks missed: 1' "$(rn_file summary)" 'the summary counts the escaped break'
}

t_65_37() {
  rn_fixture
  printf 'linux|small|1.1\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\n' >"$RN_BASE/linux/one-run/tests"
  printf 'caught 1.1\n' >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 0 "$rn_rc" "the complete artifact passes with a successful Linux job ($rn_out)"
  RN_LINUX=skipped rn_ci final
  assert_eq 66 "$rn_rc" "the skipped Linux job is refused even with a complete artifact ($rn_out)"
  assert_contains "Linux job ended with 'skipped'" "$(rn_file errors)" 'the skipped Linux refusal names the skipped job'
  assert_eq '' "$(rn_file failures)" 'the skipped Linux job is not a test failure'
  assert_eq '' "$(rn_file tests)" 'the skipped Linux artifact is not copied'
  assert_contains 'results missing: 1' "$(rn_file summary)" 'the summary counts the missing skipped job'
  assert_contains 'exit code: 66 (missing)' "$(rn_file summary)" 'the summary names the missing exit code'
  assert_eq 'ok 1.1' "$(<"$RN_BASE/linux/one-run/tests")" 'the skipped job leaves its artifact folder intact'
  assert_eq 'caught 1.1' "$(<"$RN_BASE/linux/one-run/breaks")" 'the skipped job leaves its break artifact intact'
}

t_65_38() {
  rn_fixture
  printf 'linux|small|1.1 1.2\n' >"$RN_TREE/tests/places"
  printf 't_1_1() {\n  :\n}\nt_1_2() {\n  :\n}\n' >"$RN_TREE/tests/small.bash"
  mkdir -p "$RN_BASE/linux/one-run" || fail 'cannot make the Linux result'
  printf 'ok 1.1\nok 1.2\ncaught 1.1\ncaught 1.2\n' >"$RN_BASE/linux/one-run/tests"
  : >"$RN_BASE/linux/one-run/breaks"
  RN_LINUX=success rn_ci final
  assert_eq 66 "$rn_rc" "caught lines in the tests file are refused ($rn_out)"
  assert_contains 'missing tests/ci final' "$(rn_file errors)" 'the wrong-file lines name the final check'
  assert_contains 'did not run each planned test and break once' "$(rn_file errors)" 'the wrong-file lines explain the mismatch'
  assert_contains 'caught 1.1' "$(rn_file errors)" 'the wrong-file refusal names the misplaced line'
  assert_eq '' "$(rn_file failures)" 'the wrong-file artifact is not a test failure'
  assert_eq '' "$(rn_file tests)" 'the wrong-file tests are not copied'
  assert_eq '' "$(rn_file breaks)" 'the wrong-file breaks are not copied'
  assert_contains 'results missing: 1' "$(rn_file summary)" 'the summary counts the wrong-file artifact as missing'
}

t_65_39() {
  g65_new
  local file=$G65/review.json before
  g65_review_json "$file"
  before=$(_ug_sha256 <"$file")
  g65_ev merge --file "$file" --head rev-1 --build-digest cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc --json
  assert_eq 0 "$G65_RC" "the installed proof passes merge ($G65_OUT $G65_ERR)"
  assert_eq merge "$(g65_jget "$G65_OUT" command)" 'the passing merge names its command'
  /usr/bin/ruby -rjson - "$file" "$G65/unit.json" <<'RUBY' || fail 'cannot make the unit review'
src, out = ARGV
doc = JSON.parse(File.read(src))
doc['proof']['class'] = 'unit'
File.write(out, JSON.generate(doc))
RUBY
  g65_ev merge --file "$G65/unit.json" --head rev-1 --build-digest cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc --json
  assert_eq 76 "$G65_RC" "merge refuses a unit proof ($G65_OUT $G65_ERR)"
  assert_eq installed_proof "$(g65_jget "$G65_OUT" id)" 'the merge unit refusal names the installed proof'
  assert_eq 'installed proof' "$(g65_jget "$G65_OUT" text)" 'the merge unit refusal names installed proof'
  /usr/bin/ruby -rjson - "$file" "$G65/absent.json" <<'RUBY' || fail 'cannot make the absent proof review'
src, out = ARGV
doc = JSON.parse(File.read(src))
doc.delete('proof')
File.write(out, JSON.generate(doc))
RUBY
  g65_ev merge --file "$G65/absent.json" --json
  assert_eq 78 "$G65_RC" "merge refuses an absent proof as invalid evidence ($G65_OUT $G65_ERR)"
  assert_eq invalid_evidence "$(g65_jget "$G65_OUT" id)" 'the absent proof names invalid evidence'
  assert_eq "$before" "$(_ug_sha256 <"$file")" 'the merge checks leave the input unchanged'
}

t_65_40() {
  g65_new
  local file=$G65/review.json nodiff=$G65/nodiff.json before
  g65_review_json "$file"
  before=$(_ug_sha256 <"$file")
  g65_ev merge --file "$file" --json
  assert_eq 0 "$G65_RC" "the complete review passes merge ($G65_OUT $G65_ERR)"
  /usr/bin/ruby -rjson - "$file" "$nodiff" <<'RUBY' || fail 'cannot make the missing diff review'
src, out = ARGV
doc = JSON.parse(File.read(src))
doc['proof'].delete('diff_digest')
File.write(out, JSON.generate(doc))
RUBY
  g65_ev merge --file "$nodiff" --json
  assert_eq 76 "$G65_RC" "merge refuses a missing diff comparison ($G65_OUT $G65_ERR)"
  assert_eq diff_comparison "$(g65_jget "$G65_OUT" id)" 'the missing diff names its check'
  assert_eq 'diff comparison' "$(g65_jget "$G65_OUT" text)" 'the missing diff names the diff comparison'
  assert_eq 'compare the diff' "$(g65_jget "$G65_OUT" action)" 'the missing diff names the action'
  /usr/bin/ruby -rjson - "$file" "$G65/false-diff.json" <<'RUBY' || fail 'cannot make the false diff review'
src, out = ARGV
doc = JSON.parse(File.read(src))
doc['proof']['diff_comparison'] = false
File.write(out, JSON.generate(doc))
RUBY
  g65_ev merge --file "$G65/false-diff.json" --json
  assert_eq 76 "$G65_RC" "merge refuses diff_comparison false ($G65_OUT $G65_ERR)"
  assert_eq diff_comparison "$(g65_jget "$G65_OUT" id)" 'the false diff names its check'
  assert_eq "$before" "$(_ug_sha256 <"$file")" 'the merge checks leave the input unchanged'
}

t_65_41() {
  g65_new
  local file=$G65/review.json klass name
  g65_review_json "$file"
  g65_ev merge --file "$file" --json
  assert_eq 0 "$G65_RC" "the installed class passes merge ($G65_OUT $G65_ERR)"
  for klass in unit rehearsal; do
    name=$G65/$klass.json
    g65_review_json "$name" "$klass"
    g65_ev merge --file "$name" --json
    assert_eq 76 "$G65_RC" "merge refuses the $klass class ($G65_OUT $G65_ERR)"
    assert_eq installed_proof "$(g65_jget "$G65_OUT" id)" "the $klass class names the installed proof"
    assert_eq 'installed proof' "$(g65_jget "$G65_OUT" text)" "the $klass class names installed proof"
  done
}

t_65_42() {
  g65_new
  local file=$G65/review.json stale=$G65/stale.json before
  g65_review_json "$file"
  before=$(_ug_sha256 <"$file")
  g65_ev merge --file "$file" --head rev-1 --build-digest cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc --json
  assert_eq 0 "$G65_RC" "the current revision passes merge ($G65_OUT $G65_ERR)"
  g65_ev merge --file "$file" --head rev-2 --build-digest cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc --json
  assert_eq 76 "$G65_RC" "merge refuses an advanced head ($G65_OUT $G65_ERR)"
  assert_eq another_revision "$(g65_jget "$G65_OUT" id)" 'the advanced head names another revision'
  assert_eq 'another revision' "$(g65_jget "$G65_OUT" text)" 'the advanced head names the revision mismatch'
  assert_eq 'rerun on the current revision' "$(g65_jget "$G65_OUT" action)" 'the advanced head names the rerun action'
  /usr/bin/ruby -rjson - "$file" "$stale" <<'RUBY' || fail 'cannot make the stale proof review'
src, out = ARGV
doc = JSON.parse(File.read(src))
doc['proof']['revision'] = 'rev-0'
File.write(out, JSON.generate(doc))
RUBY
  g65_ev merge --file "$stale" --head rev-1 --build-digest cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc --json
  assert_eq 76 "$G65_RC" "merge refuses a stale proof revision ($G65_OUT $G65_ERR)"
  assert_eq another_revision "$(g65_jget "$G65_OUT" id)" 'the stale proof names another revision'
  assert_eq "$before" "$(_ug_sha256 <"$file")" 'the merge checks leave the input unchanged'
}

t_65_43() {
  rp_fixture
  printf 'bad\n' >"$RN_TREE/value"
  rp_commit
  printf 'docs/guide.md\nAGENTS.md\n' >"$RP_GH/files"
  rn_rc=0
  rn_out=$(cd "$RN_TREE" && env -u UG_RUN_DIR HOME="$UG_TMPDIR/home" PATH="$UG_TMPDIR/bin:$PATH" UG_SKIP_DOCS=1 \
    /bin/bash tests/ci local-mac "$RN_BASE" 2>&1) || rn_rc=$?
  assert_eq 66 "$rn_rc" "the explicit documents skip is recorded, not green ($rn_out)"
  rn_run=${rn_out##*results: }
  rn_run=${rn_run%%$'\n'*}
  assert_contains 'skipped: only documents outside tests change' "$(rn_file summary)" 'the skip summary records the reason'
  assert_contains 'exit code: 66 (missing)' "$(rn_file summary)" 'the skip summary records exit 66'
  assert_contains 'skipped' "$(rn_file errors)" 'the errors file records the skip'
  assert_contains 'record the skip' "$(rn_file errors)" 'the errors file records the skip action'
  assert_contains "**Mac tests: skipped** for commit $RP_HEAD." "$(rp_comment)" 'the comment records the skip'
  assert_contains 'This is not a pass' "$(rp_comment)" 'the comment says the skip is not a pass'
  assert_contains 'state=error' "$(<"$RP_GH/statuses")" 'the commit status is error for the skip'
  [[ $(<"$RP_GH/statuses") != *'state=success'* ]] || fail 'the skip set a green commit status'
  [[ $rn_out != *'ok 1.1'* ]] || fail 'the skipped run ran the failing test'
  rp_ci
  assert_eq 1 "$rn_rc" "the same bad input fails without the skip ($rn_out)"
  assert_contains 'failed 1.1' "$(rn_file failures)" 'the failing input is shown when tests run'
}
