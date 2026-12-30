# shellcheck shell=bash

rb_managed_write() {
  local root=$1 commit=$2 version=$3
  /usr/bin/ruby -I"$UG_REPO_ROOT/core/lib" -rtools -rjson -rdigest -rfileutils - "$root" "$commit" "$version" <<'RUBY' || fail 'cannot write the managed recovery fixture'
root, commit, version = ARGV
entry = {
  'name' => 'demo', 'version' => version, 'kind' => 'bin',
  'url' => 'https://example.invalid/demo', 'sha256' => '0' * 64,
  'program' => 'demo', 'strip' => 0, 'test' => ['--version'],
  'test_seconds' => 15, 'state' => 'active'
}
wish = UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => commit, 'tools' => [entry]))
tool = wish['tools'].first
request = Digest::SHA256.hexdigest(JSON.generate(tool))
owner = File.join(root, 'owner')
places = File.join(owner, 'places')
FileUtils.mkdir_p(places, mode: 0o700)
File.chmod(0o700, owner, places)
manifest = {
  'format' => 1, 'commit' => commit,
  'tools' => [{ 'name' => 'demo', 'version' => version, 'state' => 'active', 'request' => request }]
}
mpath = File.join(places, "#{commit}.json")
File.write(mpath, JSON.generate(manifest))
File.chmod(0o600, mpath)
wish_dir = File.join(root, 'wish')
FileUtils.mkdir_p(wish_dir, mode: 0o755)
File.chmod(0o755, wish_dir)
wpath = File.join(wish_dir, 'tools.json')
File.write(wpath, JSON.generate(wish) + "\n")
File.chmod(0o644, wpath)
result = {
  'format' => 1, 'commit' => commit, 'at' => '2026-01-01T00:00:00Z', 'state' => 'done',
  'tools' => [{
    'name' => 'demo', 'version' => version, 'exit' => 2,
    'text' => "staged demo@#{version}; protect data and run the trial with ug-recover",
    'stage' => 'recovery', 'error' => 'trial-required',
    'action' => 'prepare, protect, try and accept with ug-recover', 'retry' => 'next-look',
    'request' => request, 'requested_at' => '2026-01-01T00:00:00Z',
    'failed_at' => '2026-01-01T00:00:00Z'
  }]
}
rpath = File.join(root, 'tools', 'result.json')
File.write(rpath, JSON.generate(result) + "\n")
File.chmod(0o644, rpath)
RUBY
}

rb_private_modes() {
  local dir=$1
  /usr/bin/ruby - "$dir" <<'RUBY' || fail "the recovery snapshot is not private: $dir"
dir = ARGV[0]
bad = []
walk = lambda do |path|
  st = File.lstat(path)
  bad << path if (st.mode & 0o077) != 0
  Dir.children(path).each { |name| walk.call(File.join(path, name)) } if st.directory? && !st.symlink?
end
walk.call(dir)
abort bad.join(', ') unless bad.empty?
puts 'ok'
RUBY
}

t_47_64() {
  c08_fixture
  local trial=$C08_ROOT/config/$C08_COMMIT/trial.sh
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  rm -f "$trial" || fail 'cannot replace the trial check'
  cat >"$trial" <<'SH'
#!/bin/sh
parent=$(dirname "$HOME")
if /bin/ls -A "$parent" | /usr/bin/grep -q '^\.out\.'; then exit 21; fi
printf 'schema one\nturn 2\n' >"$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history" || exit 22
printf 'trial output line\n'
printf 'trial error line\n' >&2
SH
  chmod 555 "$trial" || fail 'cannot make the trial check executable'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs for the private output case ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs for the private output case ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the trial check sees no output file in the account folder ($C08_OUT)"
  assert_contains '"stage":"trial"' "$C08_OUT" 'the private output trial reaches the trial stage'
  [[ -z $(/usr/bin/find "$C08_ROOT" -name '.out.*' -print -quit) ]] || fail 'the trial output file was left behind'
  [[ $C08_OUT != *'trial output line'* ]] || fail 'raw trial output leaked into the recovery result'
  assert_eq 'schema one' "$(<"$history")" 'the trial leaves the live history unchanged'
}

t_47_65() {
  c08_fixture
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the exposed trial root ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the exposed trial root ($C08_OUT)"
  mkdir -p "$C08_ROOT/trial" || fail 'cannot make the trial root'
  chmod 775 "$C08_ROOT/trial" || fail 'cannot open the trial root to the group'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a group-writable trial root refuses the trial ($C08_OUT)"
  assert_contains 'must not be writable by group or others' "$C08_OUT" 'the trial root refusal names the mode'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the trial root refusal keeps the protected stage'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the trial root refusal keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the trial root refusal leaves live data alone'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the trial root refusal created a trial folder'
}

t_47_66() {
  c08_fixture
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the exposed tool trial folder ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the exposed tool trial folder ($C08_OUT)"
  mkdir -p "$C08_ROOT/trial/demo" || fail 'cannot make the tool trial folder'
  chmod 755 "$C08_ROOT/trial" || fail 'cannot protect the trial root'
  chmod 775 "$C08_ROOT/trial/demo" || fail 'cannot open the tool trial folder'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a group-writable tool trial folder refuses the trial ($C08_OUT)"
  assert_contains 'must not be writable by group or others' "$C08_OUT" 'the tool trial folder refusal names the mode'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the tool trial folder refusal keeps the protected stage'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the tool trial folder refusal keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the tool trial folder refusal leaves live data alone'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the tool trial folder refusal created a trial version'
}

t_47_67() {
  c08_fixture
  local lock=$C08_HOME/.local/state/ug-data/demo/.ug-writer.lock
  local target=$C08_BASE/writer-target
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the linked writer lock ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the linked writer lock ($C08_OUT)"
  printf 'keep\n' >"$target" || fail 'cannot write the writer lock target'
  chmod 600 "$target" || fail 'cannot protect the writer lock target'
  rm -f "$lock" || fail 'cannot remove the real writer lock'
  ln -s "$target" "$lock" || fail 'cannot link the writer lock'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "a linked writer lock refuses revert ($C08_OUT)"
  assert_contains 'must not be a link' "$C08_OUT" 'the writer lock refusal names the link'
  assert_eq 'keep' "$(<"$target")" 'the writer lock refusal leaves the target alone'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the writer lock refusal keeps the protected stage'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the writer lock refusal keeps A current'
}

t_47_68() {
  c08_fixture
  local lock=$C08_ROOT/tools/.tools.lock
  : >"$lock" || fail 'cannot make the tools lock'
  chmod 600 "$lock" || fail 'cannot protect the tools lock'
  exec 8>>"$lock"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' ||
    fail 'cannot hold the tools lock'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 75 "$C08_RC" "a held tools lock refuses prepare ($C08_OUT)"
  assert_contains 'tools busy' "$C08_OUT" 'the tools lock refusal names the busy tools store'
  assert_contains 'tools daemon' "$C08_OUT" 'the tools lock refusal names the daemon'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the busy tools lock wrote recovery state'
  exec 8>&-
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs after the tools lock is free ($C08_OUT)"
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'the free tools lock prepares the candidate'
}

t_47_69() {
  c08_fixture
  local lock=$C08_ROOT/tools/.tools.lock target=$C08_BASE/tools-lock-target
  printf 'keep\n' >"$target" || fail 'cannot write the tools lock target'
  chmod 600 "$target" || fail 'cannot protect the tools lock target'
  ln -s "$target" "$lock" || fail 'cannot link the tools lock'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a linked tools lock refuses prepare ($C08_OUT)"
  assert_contains 'must be a plain file' "$C08_OUT" 'the tools lock link refusal names the plain file'
  assert_eq 'keep' "$(<"$target")" 'the tools lock link refusal leaves the target alone'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the tools lock link refusal wrote recovery state'
  rm -f "$lock" || fail 'cannot remove the tools lock link'
  : >"$lock" || fail 'cannot make the tools lock file'
  chmod 644 "$lock" || fail 'cannot loosen the tools lock mode'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare corrects the tools lock mode ($C08_OUT)"
  assert_eq 600 "$(ug_mode "$lock")" 'the tools lock stays private mode 600'
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'the corrected tools lock prepares the candidate'
}

t_47_70() {
  c08_fixture
  exec 8<"$C08_ROOT/tools"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' ||
    fail 'cannot hold the tools folder'
  c08_run prepare --tool demo --version 2.0.0 --json
  exec 8<&-
  assert_eq 0 "$C08_RC" "the tools folder flock does not block the tool action ($C08_OUT)"
  c08_fixture
  exec 8<"$C08_ROOT/tools/demo"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' ||
    fail 'cannot hold the tool folder'
  c08_run prepare --tool demo --version 2.0.0 --json
  exec 8<&-
  assert_eq 75 "$C08_RC" "the tool folder flock refuses the tool action ($C08_OUT)"
  assert_contains 'tool busy' "$C08_OUT" 'the tool folder refusal names the busy tool'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the busy tool folder wrote recovery state'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs after the tool folder is free ($C08_OUT)"
}

t_47_71() {
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the private snapshot check ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the private snapshot check ($C08_OUT)"
  local pair
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair is missing'
  assert_eq ok "$(rb_private_modes "$pair")" 'every protected pair entry is private'
}

t_47_72() {
  c08_fixture
  local outside=$C08_BASE/outside
  local trial=$C08_ROOT/config/$C08_COMMIT/trial.sh
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  printf 'outside\n' >"$outside" || fail 'cannot write the hard link target'
  chmod 600 "$outside" || fail 'cannot protect the hard link target'
  rm -f "$trial" || fail 'cannot replace the trial check'
  cat >"$trial" <<SH
#!/bin/sh
ln "$outside" "\$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/hard" || exit 5
printf 'schema one\nturn 2\n' >"\$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history" || exit 6
SH
  chmod 555 "$trial" || fail 'cannot make the trial check executable'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the trial hard link ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the trial hard link ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a hard link in the trial data refuses the trial ($C08_OUT)"
  assert_contains 'hard link' "$C08_OUT" 'the trial hard link refusal names the hard link'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the trial hard link refusal keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the trial hard link refusal leaves live data alone'
  assert_eq 'outside' "$(<"$outside")" 'the trial hard link refusal leaves the target alone'
}

t_47_73() {
  c08_fixture
  local trial=$C08_ROOT/config/$C08_COMMIT/trial.sh
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local failed
  rm -f "$trial" || fail 'cannot replace the trial check'
  cat >"$trial" <<'SH'
#!/bin/sh
printf 'schema one\nturn 2\n' >"$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history" || exit 5
SH
  chmod 555 "$trial" || fail 'cannot make the trial check executable'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the failed preservation ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the failed preservation ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try runs before the failed preservation ($C08_OUT)"
  c08_run revert --tool demo --json
  assert_eq 0 "$C08_RC" "revert preserves the failed trial work ($C08_OUT)"
  failed=$(c08_failed_path 2.0.0) || fail 'the failed snapshot is missing'
  assert_eq "$(printf 'schema one\nturn 2')" \
    "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" 'the failed snapshot keeps the trial data'
  [[ -f $failed/tool/demo && ! -L $failed/tool/demo ]] || fail 'the failed snapshot keeps the candidate program'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'revert removed the trial folder after preserving it'
  assert_eq 'schema one' "$(<"$history")" 'revert restores the live data'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'revert restores the accepted program'
  assert_eq ok "$(rb_private_modes "$failed")" 'every failed snapshot entry is private'
}

t_47_74() {
  c08_fixture
  local wish=$C08_ROOT/wish/tools.json backup=$C08_BASE/wish.json
  local result=$C08_ROOT/tools/result.json result_backup=$C08_BASE/result.json
  local manifest=$C08_ROOT/owner/places/$C08_COMMIT.json manifest_backup=$C08_BASE/manifest.json
  rb_managed_write "$C08_ROOT" "$C08_COMMIT" 2.0.0
  cp "$wish" "$backup" || fail 'cannot save the wish'
  cp "$result" "$result_backup" || fail 'cannot save the staged result'
  cp "$manifest" "$manifest_backup" || fail 'cannot save the owner manifest'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["tools"][0]["url"]="https://example.invalid/other"; File.write(p, JSON.generate(d)+"\n")' "$wish" ||
    fail 'cannot change the wish request'
  chmod 644 "$wish"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a wish request that differs from the owner manifest refuses prepare ($C08_OUT)"
  assert_contains 'wish request does not match' "$C08_OUT" 'the wish request refusal names the request mismatch'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the wish request refusal wrote recovery state'
  cp "$backup" "$wish" || fail 'cannot restore the wish'
  chmod 644 "$wish"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["tools"][0]["error"]="start-test-failed"; File.write(p, JSON.generate(d)+"\n")' "$result" ||
    fail 'cannot change the staged result error'
  chmod 644 "$result"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a result that is not trial-required refuses prepare ($C08_OUT)"
  assert_contains 'trial-required' "$C08_OUT" 'the staged result refusal names trial-required'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the staged result refusal wrote recovery state'
  cp "$result_backup" "$result" || fail 'cannot restore the staged result'
  chmod 644 "$result"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["tools"][0]["request"]="0"*64; File.write(p, JSON.generate(d)+"\n")' "$result" ||
    fail 'cannot change the staged result request'
  chmod 644 "$result"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a staged result for another request refuses prepare ($C08_OUT)"
  assert_contains 'staged result request does not match' "$C08_OUT" 'the staged result refusal names the request mismatch'
  cp "$result_backup" "$result" || fail 'cannot restore the staged result again'
  chmod 644 "$result"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["tools"][0]["version"]="9.9.9"; File.write(p, JSON.generate(d)+"\n")' "$manifest" ||
    fail 'cannot change the owner manifest version'
  chmod 600 "$manifest"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "an owner manifest for another version refuses prepare ($C08_OUT)"
  assert_contains 'owner did not select' "$C08_OUT" 'the owner version refusal names the selection'
  cp "$manifest_backup" "$manifest" || fail 'cannot restore the owner manifest'
  chmod 600 "$manifest"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the owner-approved staged request prepares ($C08_OUT)"
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'the approved request reaches the prepared stage'
}

t_47_75() {
  c08_fixture
  local manifest=$C08_ROOT/owner/places/$C08_COMMIT.json backup=$C08_BASE/manifest.json
  rb_managed_write "$C08_ROOT" "$C08_COMMIT" 2.0.0
  cp "$manifest" "$backup" || fail 'cannot save the owner manifest'
  mv "$manifest" "$C08_BASE/moved-manifest.json" || fail 'cannot move the owner manifest'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a missing owner manifest refuses prepare ($C08_OUT)"
  assert_contains 'owner places manifest' "$C08_OUT" 'the missing owner manifest refusal names the manifest'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the missing owner manifest wrote recovery state'
  ln -s "$C08_BASE/moved-manifest.json" "$manifest" || fail 'cannot link the owner manifest'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a linked owner manifest refuses prepare ($C08_OUT)"
  assert_contains 'owner-only selection file' "$C08_OUT" 'the linked owner manifest refusal names the owner file'
  assert_eq "$(<"$backup")" "$(<"$C08_BASE/moved-manifest.json")" 'the linked owner manifest leaves the target alone'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the linked owner manifest wrote recovery state'
  rm -f "$manifest" || fail 'cannot remove the owner manifest link'
  cp "$backup" "$manifest" || fail 'cannot restore the owner manifest'
  chmod 600 "$manifest"
  chmod 755 "$C08_ROOT/owner/places" || fail 'cannot open the owner selection folder'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "an exposed owner selection folder refuses prepare ($C08_OUT)"
  assert_contains 'owner-only selection folder' "$C08_OUT" 'the exposed owner folder refusal names the owner folder'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the exposed owner folder wrote recovery state'
}

t_47_76() {
  c08_fixture
  local tool_big=$C08_ROOT/tools/demo/1.0.0/big
  local data_big=$C08_HOME/.local/state/ug-data/demo/sessions/big
  chmod 755 "$C08_ROOT/tools/demo/1.0.0" || fail 'cannot open the tool version folder'
  /usr/bin/ruby -e 'File.open(ARGV[0], "wb") { |f| f.truncate(64 * 1024 * 1024 + 1) }' "$tool_big" ||
    fail 'cannot make the large tool file'
  chmod 444 "$tool_big" || fail 'cannot protect the large tool file'
  chmod 555 "$C08_ROOT/tools/demo/1.0.0" || fail 'cannot protect the tool version folder again'
  /usr/bin/ruby -e 'File.open(ARGV[0], "wb") { |f| f.truncate(64 * 1024 * 1024 + 1) }' "$data_big" ||
    fail 'cannot make the large data file'
  chmod 644 "$data_big" || fail 'cannot protect the large data file'
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$C08_ROOT" "$C08_HOME" <<'RUBY'
require File.join(ARGV[0], 'lib', 'recovery')
rec = UG::Recovery.new(root: ARGV[1], test_mode: true, home: ARGV[2])
rec.validate_root!
entries = rec.tool_entries_for('1.0.0', 'demo')
abort 'the large tool file is missing from the tool entries' unless entries.any? { |e| e['path'] == 'big' && e['size'] == 64 * 1024 * 1024 + 1 }
begin
  rec.walk_home_entries(['.local/state/ug-data/demo/sessions'])
  abort 'a large data file was accepted'
rescue UG::Error => e
  abort "wrong refusal #{e.code} #{e.message}" unless e.code == 77 && e.message.include?('is too large')
end
puts 'ok'
RUBY
  ) || fail "the tool ceiling check failed: $out"
  assert_eq ok "$out" 'a large tool binary is allowed while large data stays capped'
}

t_47_77() {
  ug_mktemp_dir
  local base=$UG_TMPDIR out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$base" <<'RUBY'
require 'fileutils'
require File.join(ARGV[0], 'lib', 'recovery')
base = ARGV[1]
root = File.join(base, 'root')
home = File.join(base, 'home')
target = File.join(base, 'target')
FileUtils.mkdir_p([File.join(root, 'trial', 'demo'), home, target], mode: 0o755)
File.chmod(0o755, File.join(root, 'trial', 'demo'))
File.write(File.join(target, 'precious'), 'keep')
rec = UG::Recovery.new(root: root, test_mode: true, home: home)
rec.instance_variable_set(:@root_mode, true)
rec.instance_variable_set(:@in_account, false)
rec.instance_variable_set(:@account_uid, Process.uid)
rec.instance_variable_set(:@account_gid, Process.gid)
entries = rec.read_account_message('["ok",[{"path":"sessions/log","type":"dir","size":0}]]').last
rec.checked_account_entries(entries, ['sessions'])
['sessions/../../target', 'sessions-other/log', '/tmp/other'].each do |path|
  entries.first['path'] = path
  begin
    rec.checked_account_entries(entries, ['sessions'])
    abort 'accepted an out-of-bound snapshot entry'
  rescue UG::Error => e
    abort 'wrong snapshot refusal' unless e.code == 77 && e.message.include?('invalid data boundary')
  end
end
parent = File.join(root, 'trial', 'demo')
link = File.join(parent, '2.0.0')
File.symlink(target, link)
begin
  rec.remove_trial_dir!(link)
  abort 'removed a linked trial folder'
rescue UG::Error => e
  abort "wrong refusal #{e.code} #{e.message}" unless e.code == 77 && e.message.include?('refusing to remove the trial folder')
end
abort 'the trial link was removed' unless File.symlink?(link)
abort 'the link target changed' unless File.read(File.join(target, 'precious')) == 'keep'
real = File.join(parent, '3.0.0')
FileUtils.mkdir_p(File.join(real, 'home'), mode: 0o755)
File.write(File.join(real, 'home', 'file'), 'trial')
File.symlink(target, File.join(real, 'home', 'escape'))
rec.remove_trial_dir!(real)
abort 'the real trial folder remains' if File.exist?(real) || File.symlink?(real)
abort 'the nested link target changed' unless File.read(File.join(target, 'precious')) == 'keep'
puts 'ok'
RUBY
  ) || fail "the safe trial removal check failed: $out"
  assert_eq ok "$out" 'trial cleanup refuses a linked top folder and removes a real folder without following links'
}

t_47_78() {
  c08_fixture
  local trial=$C08_ROOT/config/$C08_COMMIT/trial.sh
  rm -f "$trial" || fail 'cannot replace the trial check'
  cat >"$trial" <<'SH'
#!/bin/sh
tool_dir=$(dirname "$UG_TRIAL_TOOL_DIR")
/usr/bin/ruby -e 'f=File.open(ARGV[0], File::RDONLY); exit(f.flock(File::LOCK_EX | File::LOCK_NB) ? 5 : 0)' "$tool_dir" || exit 6
printf 'schema one\nturn 2\n' >"$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history" || exit 7
SH
  chmod 555 "$trial" || fail 'cannot make the trial check executable'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before the locked trial ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before the locked trial ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the trial runs while the tool folder lock is held ($C08_OUT)"
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the locked trial reaches the trial stage'
}
