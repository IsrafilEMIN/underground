# shellcheck shell=bash
paired_stage() {
  in47_installer_fixture
  local sha
  in47_bin_payload 1.0.0
  in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")"
  assert_eq 0 "$IN47_RC" "install original ($IN47_ERR)"
  in47_bin_payload 2.0.0
  sha=$(in47_sha "$IN47_PAY/file")
  if [[ $1 == retained ]]; then
    in47_do_install 2.0.0 "$sha"
    assert_eq 0 "$IN47_RC" "retain candidate ($IN47_ERR)"
    in47_bin_payload 1.0.0
    in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")"
    assert_eq 0 "$IN47_RC" "activate original ($IN47_ERR)"
  fi
  in47_install --stage-only --name demo --version 2.0.0 --kind bin --url https://example.invalid/demo --sha256 "$sha" --program demo --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 0 "$IN47_RC" "stage candidate ($IN47_ERR)"
  assert_eq 'demo 1.0.0' "$("$IN47_STORE/demo/current/demo" --version)" 'old binary remains active'
  assert_eq "$sha" "$(in47_sha "$IN47_STORE/demo/2.0.0/demo")" 'candidate available for trial'
  in47_cleanup_fixture
}

t_49_35() { paired_stage fresh; }
t_49_36() { paired_stage retained; }

t_49_37() {
  in47_daemon_fixture
  local c=1111111111111111111111111111111111111111
  mkdir -p "$IN47_ROOT/config" "$IN47_OWNER/places" "$IN47_TOOLS/demo/1.0.0" || fail 'create selection'
  ln -s "$c" "$IN47_ROOT/config/current" && ln -s 1.0.0 "$IN47_TOOLS/demo/current" || fail 'select original'
  in47_write_wish "$c" "[$(in47_tool demo 2.0.0)]"
  /usr/bin/ruby -rjson -rdigest -I"$UG_REPO_ROOT/core/lib" -rtools - "$IN47_WISH/tools.json" "$IN47_OWNER/places/$c.json" <<'RUBY' || fail 'write selection'
input, output = ARGV
tool = UG::Tools.parse_wish_bytes(File.binread(input))['tools'].first
selection = tool.slice('name', 'version', 'state').merge('request' => Digest::SHA256.hexdigest(JSON.generate(tool)))
File.write(output, JSON.generate('format' => 1, 'tools' => [selection]))
RUBY
  chmod 600 "$IN47_OWNER/places/$c.json"
  in47_tools_run
  assert_eq '2 trial-required 1.0.0' "$(in47_result '.tools[0] | [.exit,.error,.active_version] | join(" ")')" "stage before recovery ($in47_err)"
  assert_contains --stage-only "$(<"$IN47_CALLS")" 'daemon requests staging only'
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'waiting for acceptance does not repeat staging'
  in47_write_wish "$c" "[$(in47_tool demo 2.0.0 | sed 's/example.invalid/other.invalid/')]"
  in47_tools_run
  assert_eq not-selected-by-owner "$(in47_result '.tools[0].error')" 'same name and version cannot substitute another request'
  assert_eq 1 "$(in47_calls)" 'no substituted installer invocation'
}

t_49_38() {
  ug_mktemp_dir
  /usr/bin/ruby -I"$UG_REPO_ROOT/core/lib" -rsync -rservices - "$UG_TMPDIR" <<'RUBY' || fail 'recovery must stop service writes'
root = ARGV.first
dir = File.join(root, 'tools', 'demo')
FileUtils.mkdir_p(dir)
program = File.join(dir, 'demo')
File.write(program, "#!/bin/sh\ntouch effect\n")
File.chmod(0555, program)
runner = UG::Services::Runner.new(root, {}, 'agent')
entry = {'name'=>'writer', 'argv'=>[program], 'when_kind'=>'on call', 'as'=>'agent'}
refusal = lambda do |message|
  begin
    runner.send(:execute_locked, entry, [], root, true)
    abort 'writer started'
  rescue UG::Error => e
    abort e.message unless e.code == 75 && e.id == 'service-busy' && e.message.include?(message)
  end
end
File.open(dir) do |lock|
  abort 'cannot obtain recovery lock' unless lock.flock(File::LOCK_EX | File::LOCK_NB)
  refusal.call('changing demo')
end
File.write(File.join(root, 'recovery.json'), JSON.generate('format'=>1, 'tools'=>{'demo'=>{'pending'=>'2.0.0','stage'=>'trial'}}))
refusal.call('blocks demo')
File.write(File.join(root, 'recovery.json'), JSON.generate('format'=>1, 'tools'=>{'demo'=>{'cleanup_pending'=>true}}))
refusal.call('blocks demo')
abort 'writer touched state' if File.exist?(File.join(root, 'effect'))
RUBY
}

paired_launch() {
  ug_mktemp_dir
  /usr/bin/ruby -I"$UG_REPO_ROOT/core/lib" -rservices - "$UG_TMPDIR" "$1" <<'RUBY' || fail 'service must use the selected release'
root, scenario = ARGV
dir = File.join(root, 'tools', 'demo')
%w[1 2].each do |version|
  FileUtils.mkdir_p(File.join(dir, version))
  program = File.join(dir, version, 'run')
  File.write(program, "#!/bin/sh\necho #{version}\n")
  File.chmod(0555, program)
end
current = File.join(dir, 'current')
File.symlink('1', current)
runner = UG::Services::Runner.new(root, {}, 'agent')
engine = UG::Services::Engine.new({'account'=>{'folder'=>root}}, root, File.join(root, 'config'))
spec = {'name'=>'writer', 'run'=>['tool:demo/run'], 'as'=>'agent', 'when_kind'=>'every',
        'when'=>'every 5s', 'interval'=>5, 'allowed_args'=>[], 'env'=>{'MODE'=>'write'}}
entry = engine.send(:build_spec, spec, 'a' * 40, root, root)
abort 'applied version cannot be reloaded' unless engine.send(:valid_applied_job?, 'writer', entry)
abort 'invalid version accepted' if engine.send(:valid_applied_job?, 'writer', entry.merge('tool_versions'=>{'demo'=>'../2'}))
argv = entry.fetch('argv')
locks = []
swap = lambda { File.unlink(current); File.symlink('2', current) }
if scenario == 'before'
  swap.call
  begin
    runner.send(:lock_tool_writers, entry, argv, locks)
    abort 'stale settings accepted'
  rescue UG::Error => e
    abort e.message unless e.code == 75 && e.id == 'service-busy' && e.message.include?('selection changed')
  end
else
  command = runner.send(:lock_tool_writers, entry, argv, locks)
  swap.call
  abort 'launch followed the changed selector' unless IO.popen(command, &:read) == "1\n"
end
RUBY
}

t_49_39() { paired_launch before; }
t_49_40() { paired_launch after; }

proof_exit() {
  ug_mktemp_dir
  local rc=0
  /bin/bash -c 'source "$1/tests/prove-final"; work=$2; proof_step run PASS /bin/bash -c "$3"' \
    bash "$UG_REPO_ROOT" "$UG_TMPDIR" "$1" >"$UG_TMPDIR/output" 2>&1 || rc=$?
  assert_eq "$2" "$rc" 'failed or incomplete proof must stop the run'
  assert_contains "FAIL run (exit $2)" "$(<"$UG_TMPDIR/output")" 'report the failing proof'
  assert_eq "$2" "$(cut -f2 "$UG_TMPDIR/results.tsv")" 'preserve failure in the ledger'
}

t_49_41() { proof_exit 'echo PASS partial' 1; }
t_49_42() { proof_exit 'echo PASS; exit 77' 77; }

t_49_46() {
  ug_mktemp_dir
  local work=$UG_TMPDIR/work rc=0 out
  mkdir "$work" || fail 'cannot create proof work folder'
  out=$(
    set -o pipefail
    source "$UG_REPO_ROOT/tests/proof-lib/result.bash" || exit 90
    work=$work
    proof_step run PASS /bin/bash -c 'printf "starting\nFAIL: actual cause\nlast line\n"; exit 3' 2>&1
  ) || rc=$?
  assert_eq 3 "$rc" 'proof_step keeps the command exit code'
  assert_contains 'FAIL run (exit 3): FAIL: actual cause; stopped. Private results:' "$out" \
    'proof_step reports the first failure message'
  [[ -f $work/run.log ]] || fail 'proof_step kept no full log'
  assert_contains 'last line' "$(<"$work/run.log")" 'proof_step keeps the full log'
  rc=0
  out=$(
    set -o pipefail
    source "$UG_REPO_ROOT/tests/proof-lib/result.bash" || exit 90
    work=$work
    proof_step run PASS /bin/bash -c 'echo PASS partial' 2>&1
  ) || rc=$?
  assert_eq 1 "$rc" 'a missing expected PASS line fails'
  assert_contains 'FAIL run (exit 1): expected [PASS], last line [PASS partial]; stopped.' "$out" \
    'proof_step reports expected and actual last line'
}
