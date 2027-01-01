# shellcheck shell=bash

rf_proof() {
  case $1 in
    C09.112) printf '%s' sync_tools_start_before_login_single_instance ;;
    C09.113) printf '%s' interrupted_sync_tool_work_resumes_once ;;
    C09.114) printf '%s' delayed_network_fails_closed_then_recovers_once ;;
    C09.115) printf '%s' missed_schedule_matches_declared_policy ;;
    C09.116) printf '%s' pending_event_same_id_one_receiver_effect ;;
    C09.117) printf '%s' runner_oncall_single_instance_one_effect ;;
    C09.118) printf '%s' uncertain_effect_stays_pending_no_duplicate ;;
    C09.119) printf '%s' disabled_off_and_crash_loop_stopped_reported ;;
    *) return 1 ;;
  esac
}

rf_new() {
  TMPDIR=/private/tmp ug_mktemp_dir
  RF_T=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the final restart test folder'
  RF_HOME=$RF_T/home
  RF_TMP=$RF_T/tmp
  mkdir -p "$RF_HOME" "$RF_TMP" || fail 'cannot make driver temp folders'
  chmod 700 "$RF_HOME" "$RF_TMP" || fail 'cannot protect driver temp folders'
  RF_DRIVER=$UG_REPO_ROOT/tests/proof-drivers/c09-restart-driver.bash
  [[ -f $RF_DRIVER && ! -L $RF_DRIVER ]] || fail 'c09 restart proof driver is missing'
  [[ -x $RF_DRIVER ]] || fail 'c09 restart proof driver is not executable'
  /bin/bash -n "$RF_DRIVER" || fail 'c09 restart proof driver has invalid syntax'
}

rf_bundle() {
  local name=$1
  RF_B=$RF_T/bundle-$name
  mkdir -p "$RF_B/host/config" "$RF_B/host/tools" "$RF_B/host/owner" \
    "$RF_B/host/state" "$RF_B/source" "$RF_B/observer" \
    "$RF_B/host/snapshots/offline/config" "$RF_B/host/snapshots/offline/tools" ||
    fail "cannot make observation bundle $name"
  chmod 700 "$RF_B" || fail "cannot protect observation bundle $name"
  : >"$RF_B/observer/events.jsonl" || fail 'cannot create observer events'
}

rf_build() {
  local case_id=$1 bundle=$2 variant=${3:-valid}
  /usr/bin/ruby -rjson -rfileutils - "$case_id" "$bundle" "$variant" <<'RUBY' || fail "cannot build $case_id bundle ($variant)"
case_id, bundle, variant = ARGV

def write(path, text)
  FileUtils.mkdir_p(File.dirname(path))
  File.binwrite(path, text)
end

def jwrite(path, doc)
  write(path, JSON.generate(doc) + "\n")
end

def link(path, target)
  FileUtils.rm_f(path)
  FileUtils.mkdir_p(File.dirname(path))
  File.symlink(target, path)
end

def delivery(bundle, prefix, commit, content)
  write(File.join(bundle, prefix, 'config', commit, 'item.txt'), content)
  write(File.join(bundle, 'source', commit, 'item.txt'), content)
  link(File.join(bundle, prefix, 'config', 'current'), commit)
end

def tools(bundle, prefix, commit, version)
  base = File.join(bundle, prefix, 'tools')
  exe = File.join(base, 'demo', version, 'demo')
  write(exe, "#!/bin/sh\necho demo #{version}\n")
  File.chmod(0o555, exe)
  link(File.join(base, 'demo', 'current'), version)
  jwrite(File.join(base, 'result.json'),
         'format' => 1, 'commit' => commit, 'at' => '2026-12-29T00:00:00Z', 'state' => 'done',
         'tools' => [{ 'name' => 'demo', 'version' => version, 'exit' => 0, 'text' => '' }])
end

def status(bundle, rel, facts, messages = [], state = 'ok')
  jwrite(File.join(bundle, rel),
         'format' => 1, 'program' => 'underground', 'state' => state,
         'facts' => facts.map { |key, value| { 'name' => key, 'text' => value } },
         'messages' => messages)
end

def events(bundle, rows)
  write(File.join(bundle, 'observer', 'events.jsonl'), rows.map { |row| JSON.generate(row) }.join("\n") + "\n")
end

case case_id
when 'C09.112'
  commit = 'd' * 40
  version = '1.0.0'
  delivery(bundle, 'host', commit, "delivered-one\n")
  tools(bundle, 'host', commit, version)
  status(bundle, 'status.json', { 'delivered commit' => commit })
  service = variant == 'unrelated-effect' ? 'other' : 'sync'
  events(bundle, [
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 100, 'service' => 'sync',
      'label' => 'underground.sources', 'pid' => 2101, 'ppid' => 1, 'user' => 'owner',
      'command' => 'ruby ug-sync --config host.yml' },
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 101, 'service' => 'tools',
      'label' => 'underground.tools', 'pid' => 2102, 'ppid' => 1, 'user' => 'root',
      'command' => 'ruby ug-tools --root root' },
    { 'kind' => 'sync', 'phase' => 'before-login', 'time' => 110, 'result' => 'delivered', 'commit' => commit },
    { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 111, 'result' => 'done', 'commit' => commit,
      'version' => version, 'output' => "demo #{version}" },
    { 'kind' => 'receiver', 'phase' => 'before-login', 'time' => 112, 'effect_id' => 'eff-boot', 'service' => service }
  ])
when 'C09.113'
  commit = 'a' * 40
  version = '1.0.0'
  delivery(bundle, 'host', commit, "resumed-one\n")
  tools(bundle, 'host', commit, version)
  status(bundle, 'status.json', { 'delivered commit' => commit })
  sync_int = { 'kind' => 'sync', 'phase' => 'before-login', 'time' => 90,
               'result' => 'interrupted', 'commit' => commit }
  sync_int.delete('commit') if variant == 'missing-sync-commit'
  tools_int = { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 91,
                'result' => 'interrupted', 'commit' => commit, 'version' => version }
  tools_int.delete('version') if variant == 'missing-tools-version'
  events(bundle, [
    sync_int,
    { 'kind' => 'sync', 'phase' => 'before-login', 'time' => 140, 'result' => 'delivered', 'commit' => commit },
    tools_int,
    { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 141, 'result' => 'done', 'commit' => commit,
      'version' => version, 'output' => "demo #{version}" },
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 100, 'service' => 'sync',
      'label' => 'underground.sources', 'pid' => 2201, 'ppid' => 1, 'user' => 'owner', 'command' => 'ruby ug-sync' },
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 101, 'service' => 'tools',
      'label' => 'underground.tools', 'pid' => 2202, 'ppid' => 1, 'user' => 'root',
      'command' => 'ruby ug-tools --root root' },
    { 'kind' => 'receiver', 'phase' => 'before-login', 'time' => 142, 'effect_id' => 'eff-resume', 'service' => 'sync' }
  ])
when 'C09.114'
  commit = 'b' * 40
  previous = 'c' * 40
  version = '2.0.0'
  old_version = '1.0.0'
  source_action = 'check the network and the source login, then try again'
  tools_action = 'check the network and address, then retry'
  delivery(bundle, 'host', commit, "new-good\n")
  delivery(bundle, 'host/snapshots/offline', previous, "old-good\n")
  tools(bundle, 'host', commit, version)
  tools(bundle, 'host/snapshots/offline', previous, old_version)
  status(bundle, 'host/snapshots/offline/status.json',
         { 'delivered commit' => previous, 'failed source attempts' => '3',
           'source next action' => source_action },
         [{ 'id' => 'source-unreachable', 'text' => 'cannot fetch the source',
            'do' => source_action, 'since' => '2026-12-29T00:00:00Z' }], 'attention')
  status(bundle, 'status.json',
         { 'delivered commit' => commit, 'failed source attempts' => '3',
           'source recovery time' => '3 seconds' })
  sync2 = variant == 'retry-order' ? 105 : 140
  events(bundle, [
    { 'kind' => 'network', 'phase' => 'before-login', 'time' => 100, 'state' => 'down' },
    { 'kind' => 'network', 'phase' => 'before-login', 'time' => 200, 'state' => 'up' },
    { 'kind' => 'sync', 'phase' => 'before-login', 'time' => 110, 'result' => 'failed',
      'attempt' => 1, 'next_action' => source_action },
    { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 111, 'result' => 'failed',
      'attempt' => 1, 'next_action' => tools_action },
    { 'kind' => 'sync', 'phase' => 'before-login', 'time' => sync2, 'result' => 'failed',
      'attempt' => 2, 'next_action' => source_action },
    { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 141, 'result' => 'failed',
      'attempt' => 2, 'next_action' => tools_action },
    { 'kind' => 'sync', 'phase' => 'before-login', 'time' => 180, 'result' => 'failed',
      'attempt' => 3, 'next_action' => source_action },
    { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 181, 'result' => 'failed',
      'attempt' => 3, 'next_action' => tools_action },
    { 'kind' => 'sync', 'phase' => 'before-login', 'time' => 220, 'result' => 'delivered', 'commit' => commit },
    { 'kind' => 'tools', 'phase' => 'before-login', 'time' => 221, 'result' => 'done', 'commit' => commit,
      'version' => version, 'output' => "demo #{version}" },
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 222, 'service' => 'sync',
      'label' => 'underground.sources', 'pid' => 3101, 'ppid' => 1, 'user' => 'owner', 'command' => 'ruby ug-sync' },
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 223, 'service' => 'tools',
      'label' => 'underground.tools', 'pid' => 3102, 'ppid' => 1, 'user' => 'root',
      'command' => 'ruby ug-tools --root root' },
    { 'kind' => 'receiver', 'phase' => 'before-login', 'time' => 224, 'effect_id' => 'eff-after', 'service' => 'sync' }
  ])
when 'C09.115'
  missed = variant == 'missed-mismatch' ? 4 : 3
  next_run = '2026-12-29T00:01:00Z'
  jwrite(File.join(bundle, 'declaration.json'),
         'format' => 1,
         'services' => [{ 'name' => 'tick', 'enabled' => true, 'missed' => 'skip' }])
  jwrite(File.join(bundle, 'host/state/tick.json'),
         'format' => 1, 'name' => 'tick', 'missed_policy' => 'skip',
         'missed' => missed, 'missed_total' => missed, 'next_run' => next_run, 'runs' => 2)
  jwrite(File.join(bundle, 'host/job-status.json'),
         'missed_policy' => 'skip', 'missed' => missed, 'next_run' => next_run, 'runs' => 2)
  status(bundle, 'status.json',
         { 'service tick missed slots' => missed.to_s, 'service tick next run' => next_run,
           'service tick' => 'on (every 60s)' })
  events(bundle, [
    { 'kind' => 'missed', 'phase' => 'before-login', 'time' => 10, 'service' => 'tick', 'slot' => 'slot-1' },
    { 'kind' => 'missed', 'phase' => 'before-login', 'time' => 70, 'service' => 'tick', 'slot' => 'slot-2' },
    { 'kind' => 'missed', 'phase' => 'before-login', 'time' => 130, 'service' => 'tick', 'slot' => 'slot-3' },
    { 'kind' => 'run', 'phase' => 'before-login', 'time' => 200, 'service' => 'tick',
      'run_id' => 'normal-1', 'slot' => 'slot-4', 'exit' => 0, 'effect_id' => 'eff-normal' },
    { 'kind' => 'receiver', 'phase' => 'before-login', 'time' => 200, 'effect_id' => 'eff-normal', 'service' => 'tick' }
  ])
when 'C09.117'
  jwrite(File.join(bundle, 'declaration.json'),
         'format' => 1,
         'services' => [{ 'name' => 'run', 'enabled' => true, 'when_kind' => 'always' },
                        { 'name' => 'ask', 'enabled' => true, 'when_kind' => 'on_call' }])
  jwrite(File.join(bundle, 'host/state/ask.json'),
         'format' => 1, 'name' => 'ask', 'last_exit' => 0, 'runs' => 1, 'attempts' => 1)
  status(bundle, 'status.json',
         { 'service run' => 'on (always)', 'service ask' => 'on (on call)' })
  after_time = variant == 'phase-order' ? 50 : 300
  after_label = variant == 'label-change' ? 'underground.svc.other' : 'underground.svc.run'
  events(bundle, [
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 100, 'service' => 'run',
      'label' => 'underground.svc.run', 'pid' => 4101, 'ppid' => 1, 'user' => 'owner',
      'command' => 'ruby ug-run --job run' },
    { 'kind' => 'process', 'phase' => 'after-login', 'time' => after_time, 'service' => 'run',
      'label' => after_label, 'pid' => 4101, 'ppid' => 1, 'user' => 'owner',
      'command' => 'ruby ug-run --job run' },
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 101, 'service' => 'ask',
      'label' => 'ug-run.ask', 'pid' => 5001, 'ppid' => 4200, 'user' => 'agent', 'command' => 'ug-run ask' },
    { 'kind' => 'request', 'phase' => 'before-login', 'time' => 110, 'service' => 'ask',
      'request' => 'req-1', 'start' => 110, 'end' => 150, 'pid' => 5001, 'exit' => 0, 'effect_id' => 'eff-ask' },
    { 'kind' => 'request', 'phase' => 'before-login', 'time' => 120, 'service' => 'ask',
      'request' => 'req-2', 'start' => 120, 'end' => 121, 'exit' => 75 },
    { 'kind' => 'lock', 'phase' => 'before-login', 'time' => 115, 'service' => 'ask',
      'lock' => 'services-ask.lock', 'holder_pid' => 5001, 'state' => 'held' },
    { 'kind' => 'receiver', 'phase' => 'before-login', 'time' => 130, 'service' => 'ask',
      'effect_id' => 'eff-ask', 'pid' => 5001 }
  ])
when 'C09.118'
  effect_id = 'a1b2c3d4e5f60718293a4b5c6d7e8f90'
  pending = {
    'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying',
    'effect' => 'service ask started work', 'id' => effect_id, 'attempt' => 1, 'generation' => 1
  }
  pending.delete('state') if variant == 'pending-state'
  jwrite(File.join(bundle, 'host/state/ask.json'),
         'format' => 1, 'name' => 'ask', 'attempts' => 1, 'last_exit' => 0,
         'last_end' => '2026-01-01T00:00:01Z', 'generation' => 1, 'pending' => pending)
  jwrite(File.join(bundle, 'host/job-status.json'),
         'last_exit' => 0, 'last_end' => '2026-01-01T00:00:01Z', 'attempts' => 1,
         'pending' => { 'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying' },
         'completed' => false, 'last_confirmed' => 'exit 0 at 2026-01-01T00:00:01Z',
         'next_action' => 'reconcile receiver evidence before retrying')
  status(bundle, 'status.json',
         { 'service ask last confirmed result' => 'exit 0 at 2026-01-01T00:00:01Z',
           'service ask uncertain effect' => 'service ask started work',
           'service ask attempts' => '1',
           'service ask next action' => 'reconcile receiver evidence before retrying',
           'service ask completion' => 'pending' },
         [{ 'id' => 'service:ask', 'text' => 'effect uncertain; reconcile receiver evidence before retrying',
            'do' => 'reconcile receiver evidence before retrying', 'since' => '2026-01-01T00:00:00Z' }],
         'attention')
  events(bundle, [
    { 'kind' => 'action', 'phase' => 'before-login', 'time' => 100, 'state' => 'dispatched',
      'effect_id' => effect_id, 'attempt' => 1, 'service' => 'ask' }
  ])
when 'C09.119'
  cause = 'service exited immediately after each start (exit 7)'
  job_cause = variant == 'job-cause' ? 'crash' : cause
  jwrite(File.join(bundle, 'declaration.json'),
         'format' => 1,
         'services' => [{ 'name' => 'off', 'enabled' => false },
                        { 'name' => 'boom', 'enabled' => true }])
  jwrite(File.join(bundle, 'host/state/boom.json'),
         'format' => 1, 'name' => 'boom', 'crash_loop' => true, 'unready' => true,
         'cause' => cause, 'rapid_exits' => 3, 'attempts' => 3, 'last_exit' => 7, 'runs' => 3)
  jwrite(File.join(bundle, 'host/job-status.json'),
         'unready' => true, 'crash_loop' => true, 'cause' => job_cause, 'attempts' => 3)
  status(bundle, 'status.json',
         { 'service off' => 'off', 'service boom unready' => cause,
           'service boom attempts' => '3',
           'service boom next action' => 'stop restarting, inspect the crash cause and repair before retrying' },
         [{ 'id' => 'service:boom',
            'text' => 'crash loop: restarts stopped; inspect the crash cause and repair before retrying',
            'do' => 'stop restarting, inspect the crash cause and repair before retrying',
            'since' => '2026-12-29T00:00:00Z' }], 'attention')
  events(bundle, [
    { 'kind' => 'process', 'phase' => 'before-login', 'time' => 100, 'service' => 'boom',
      'label' => 'underground.svc.boom', 'pid' => 5100, 'ppid' => 1, 'user' => 'owner',
      'command' => 'ruby ug-run --job boom' },
    { 'kind' => 'run', 'phase' => 'before-login', 'time' => 110, 'service' => 'boom',
      'attempt' => 1, 'pid' => 5001, 'exit' => 7 },
    { 'kind' => 'run', 'phase' => 'before-login', 'time' => 130, 'service' => 'boom',
      'attempt' => 2, 'pid' => 5002, 'exit' => 7 },
    { 'kind' => 'run', 'phase' => 'before-login', 'time' => 170, 'service' => 'boom',
      'attempt' => 3, 'pid' => 5003, 'exit' => 7 }
  ])
else
  abort "unknown case #{case_id}"
end
RUBY
}

rf_run() {
  local case_id=$1 bundle=$2 rc=0 out
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$RF_HOME" TMPDIR="$RF_TMP" \
    "$RF_DRIVER" --observe "$bundle" --case "$case_id" 2>&1) || rc=$?
  RF_RC=$rc
  RF_OUT=$out
}

rf_pass() {
  local case_id=$1 bundle=$2 proof
  proof=$(rf_proof "$case_id") || fail "unknown case $case_id"
  rf_run "$case_id" "$bundle"
  assert_eq 0 "$RF_RC" "driver accepts $case_id ($RF_OUT)"
  assert_contains "PASS $case_id $proof" "$RF_OUT" "driver prints PASS for $case_id"
}

rf_reject() {
  local case_id=$1 bundle=$2 needle=$3 what=$4 proof
  proof=$(rf_proof "$case_id") || fail "unknown case $case_id"
  rf_run "$case_id" "$bundle"
  assert_eq 1 "$RF_RC" "driver rejects $what ($RF_OUT)"
  assert_contains "FAIL $case_id $proof:" "$RF_OUT" "driver prints FAIL for $what"
  assert_contains "$needle" "$RF_OUT" "driver explains $what"
}

rf_recovery_generate() {
  r68_setup
  r68_generate
}

rf_recovery_mutate() {
  local case_id=$1 mutation=$2
  /usr/bin/ruby -rjson - "$UG_TMPDIR/base/$case_id.json" "$UG_TMPDIR/var/$mutation.json" "$mutation" <<'RUBY' || fail 'cannot write mutated recovery evidence'
source, output, mutation = ARGV
doc = JSON.parse(File.read(source))
case mutation
when 'probe-stage'
  doc['observer']['observations']['probes'] << { 'scope' => 'extra', 'stage' => 'bogus', 'exposed' => false }
when 'status-attempts'
  doc['observer']['observations']['status']['attempts'] = 9
when 'status-recovery'
  doc['observer']['observations']['status']['recovery_seconds'] = 99.0
when 'crash-cause'
  doc['observer']['observations']['status']['cause'] = 'another cause'
when 'supervisors'
  doc['observer']['observations']['jobs']['pre_login']['supervisors'] = 2
else
  abort "unknown mutation #{mutation}"
end
File.write(output, JSON.generate(doc))
RUBY
}

rf_snapshot_setup() {
  rf_new
  RF_ROOT=$RF_T/root
  RF_OWNER=$RF_T/owner-home
  RF_AGENT=$RF_T/agent-home
  RF_BIN=$RF_T/bin
  mkdir -p "$RF_ROOT/config" "$RF_ROOT/tools" "$RF_ROOT/owner" "$RF_BIN" \
    "$RF_OWNER/.local/state/underground/services" \
    "$RF_AGENT/.local/state/underground/services" ||
    fail 'cannot make snapshot fixture folders'
  chmod 700 "$RF_ROOT" "$RF_OWNER" "$RF_AGENT" "$RF_BIN" ||
    fail 'cannot protect snapshot fixture folders'
  printf '#!/bin/sh\nprintf "{ sec = 1767000000, usec = 0 }\\n"\n' >"$RF_BIN/sysctl" || fail 'cannot write sysctl stub'
  printf '#!/bin/sh\nprintf "owner console Dec 29 00:00\\n"\n' >"$RF_BIN/who" || fail 'cannot write who stub'
  printf '#!/bin/sh\nprintf "owner\\n"\n' >"$RF_BIN/stat" || fail 'cannot write stat stub'
  printf '#!/bin/sh\n:\n' >"$RF_BIN/ps" || fail 'cannot write ps stub'
  printf '#!/bin/sh\nexit 1\n' >"$RF_BIN/launchctl" || fail 'cannot write launchctl stub'
  printf '#!/bin/sh\nexit 1\n' >"$RF_BIN/lsof" || fail 'cannot write lsof stub'
  chmod 755 "$RF_BIN/sysctl" "$RF_BIN/who" "$RF_BIN/stat" "$RF_BIN/ps" \
    "$RF_BIN/launchctl" "$RF_BIN/lsof" || fail 'cannot protect snapshot stubs'
}

rf_snapshot_run() {
  RF_SNAP_RC=0
  RF_SNAP_OUT=$(env -i PATH="$RF_BIN:/usr/bin:/bin:/usr/sbin:/sbin" \
    HOME="$RF_HOME" TMPDIR="$RF_TMP" \
    "$UG_REPO_ROOT/tests/proof-drivers/c09-restart-snapshot.bash" "$@" 2>&1) || RF_SNAP_RC=$?
}

t_70_41() {
  /usr/bin/ruby - "$UG_REPO_ROOT/tests/proof-drivers/boot-registration.rb" <<'RUBY' || fail 'boot registration accepted a login-only session type'
require ARGV.fetch(0)
label = 'example.boot'
user = 'service'
program = '/opt/example/service'
plist = { 'Label' => label, 'UserName' => user, 'RunAtLoad' => true, 'ProgramArguments' => [program] }
job = "path = /Library/LaunchDaemons/#{label}.plist\nprogram = #{program}\nusername = #{user}\n"
code, problem, action = BootRegistration.inspect_job(label, user, [program], plist.merge('LimitLoadToSessionType' => 'Aqua'), job, '')
abort "expected 76 for a login-only session type, got #{code}" unless code == 76
abort 'missing login-only diagnostic' if problem.to_s.empty? || action.to_s.empty?
abort unless BootRegistration.inspect_job(label, user, [program], plist.merge('LimitLoadToSessionType' => 'System'), job, '').first == 0
RUBY
}

t_70_42() {
  local help
  rf_recovery_generate
  r68_ok_case C09.108
  help=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    "$UG_REPO_ROOT/tests/proof-drivers/c09-restart-recovery.bash" --help 2>&1) ||
    fail 'recovery driver help failed'
  assert_contains 'Collection steps (operator' "$help" 'recovery driver help prints collection steps'
  rf_recovery_mutate C09.108 probe-stage
  r68_run --case C09.108 --evidence "$UG_TMPDIR/var/probe-stage.json"
  assert_eq 1 "$R68_RC" 'unknown listener probe stage is rejected'
  assert_contains 'observer listener probe has an unknown stage' "$R68_OUT" 'driver names the unknown probe stage'
}

t_70_43() {
  rf_recovery_generate
  r68_ok_case C09.102
  rf_recovery_mutate C09.102 status-attempts
  r68_run --case C09.102 --evidence "$UG_TMPDIR/var/status-attempts.json"
  assert_eq 1 "$R68_RC" 'status attempt count mismatch is rejected'
  assert_contains 'status attempt count differs from observed retries' "$R68_OUT" 'driver names the attempt mismatch'
}

t_70_44() {
  rf_recovery_generate
  r68_ok_case C09.104
  rf_recovery_mutate C09.104 status-recovery
  r68_run --case C09.104 --evidence "$UG_TMPDIR/var/status-recovery.json"
  assert_eq 1 "$R68_RC" 'status recovery time mismatch is rejected'
  assert_contains 'status recovery time differs from observed recovery' "$R68_OUT" 'driver names the recovery time mismatch'
}

t_70_45() {
  rf_recovery_generate
  r68_ok_case C09.108
  rf_recovery_mutate C09.108 crash-cause
  r68_run --case C09.108 --evidence "$UG_TMPDIR/var/crash-cause.json"
  assert_eq 1 "$R68_RC" 'crash-loop status cause mismatch is rejected'
  assert_contains 'status crash cause differs from observed cause' "$R68_OUT" 'driver names the crash cause mismatch'
}

t_70_46() {
  rf_recovery_generate
  r68_ok_case C09.106
  rf_recovery_mutate C09.106 supervisors
  r68_run --case C09.106 --evidence "$UG_TMPDIR/var/supervisors.json"
  assert_eq 1 "$R68_RC" 'duplicate pre-login supervisor jobs are rejected'
  assert_contains 'pre-login boot jobs were not one supervisor' "$R68_OUT" 'driver names the supervisor job mismatch'
}

t_70_47() {
  rf_new
  rf_bundle base
  rf_build C09.117 "$RF_B" valid
  rf_pass C09.117 "$RF_B"
  rf_bundle bad
  rf_build C09.117 "$RF_B" phase-order
  rf_reject C09.117 "$RF_B" 'observer phases are out of time order' 'a post-login event before the pre-login observations'
}

t_70_48() {
  rf_new
  rf_bundle base
  rf_build C09.113 "$RF_B" valid
  rf_pass C09.113 "$RF_B"
  rf_bundle bad
  rf_build C09.113 "$RF_B" missing-sync-commit
  rf_reject C09.113 "$RF_B" 'interrupted sync intent names a different commit' 'an interrupted sync intent without commit evidence'
}

t_70_49() {
  rf_new
  rf_bundle base
  rf_build C09.113 "$RF_B" valid
  rf_pass C09.113 "$RF_B"
  rf_bundle bad
  rf_build C09.113 "$RF_B" missing-tools-version
  rf_reject C09.113 "$RF_B" 'interrupted tools intent names a different version' 'an interrupted tools intent without version evidence'
}

t_70_50() {
  rf_new
  rf_bundle base
  rf_build C09.114 "$RF_B" valid
  rf_pass C09.114 "$RF_B"
  rf_bundle bad
  rf_build C09.114 "$RF_B" retry-order
  rf_reject C09.114 "$RF_B" 'sync retry times are not increasing' 'out-of-order sync retry attempts'
}

t_70_51() {
  rf_new
  rf_bundle base
  rf_build C09.115 "$RF_B" valid
  rf_pass C09.115 "$RF_B"
  rf_bundle bad
  rf_build C09.115 "$RF_B" missed-mismatch
  rf_reject C09.115 "$RF_B" 'service state does not record three missed slots' 'a missed slot count that differs from observed slots'
}

t_70_52() {
  rf_new
  rf_bundle base
  rf_build C09.118 "$RF_B" valid
  rf_pass C09.118 "$RF_B"
  rf_bundle bad
  rf_build C09.118 "$RF_B" pending-state
  rf_reject C09.118 "$RF_B" 'runner pending effect is not uncertain' 'a pending runner state without uncertain status'
}

t_70_53() {
  rf_new
  rf_bundle base
  rf_build C09.119 "$RF_B" valid
  rf_pass C09.119 "$RF_B"
  rf_bundle bad
  rf_build C09.119 "$RF_B" job-cause
  rf_reject C09.119 "$RF_B" 'job status crash cause differs from runner state' 'a job status crash cause that differs from runner state'
}

t_70_54() {
  rf_new
  rf_bundle base
  rf_build C09.112 "$RF_B" valid
  rf_pass C09.112 "$RF_B"
  rf_bundle bad
  rf_build C09.112 "$RF_B" unrelated-effect
  rf_reject C09.112 "$RF_B" 'receiver effect names an unrelated service' 'a boot receiver effect for an unrelated service'
}

t_70_55() {
  rf_new
  rf_bundle base
  rf_build C09.117 "$RF_B" valid
  rf_pass C09.117 "$RF_B"
  rf_bundle bad
  rf_build C09.117 "$RF_B" label-change
  rf_reject C09.117 "$RF_B" 'GUI login changed the always service job label' 'a post-login always service jobs label change'
}

t_70_56() {
  rf_snapshot_setup
  local id='a1b2c3d4e5f60718293a4b5c6d7e8f90'
  /usr/bin/ruby -rjson - "$RF_ROOT/config/services.json" \
    "$RF_OWNER/.local/state/underground/services/ask.json" "$RF_T/status.json" "$id" <<'RUBY' ||
require 'json'
decl, state, status, id = ARGV
File.write(decl, JSON.generate('format' => 1, 'services' => [
  { 'name' => 'ask', 'enabled' => true, 'when_kind' => 'on_call', 'as' => 'owner' }
]) + "\n")
File.write(state, JSON.generate(
  'format' => 1, 'name' => 'ask', 'attempts' => 1, 'last_exit' => 0,
  'last_end' => '2026-01-01T00:00:01Z', 'generation' => 1,
  'pending' => { 'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying',
                 'effect' => 'service ask started work', 'id' => id, 'attempt' => 1, 'generation' => 1 }
) + "\n")
File.write(status, JSON.generate(
  'format' => 1, 'program' => 'underground', 'state' => 'attention',
  'facts' => [
    { 'name' => 'service ask last confirmed result', 'text' => 'exit 0 at 2026-01-01T00:00:01Z' },
    { 'name' => 'service ask uncertain effect', 'text' => 'service ask started work' },
    { 'name' => 'service ask attempts', 'text' => '1' },
    { 'name' => 'service ask next action', 'text' => 'reconcile receiver evidence before retrying' },
    { 'name' => 'service ask completion', 'text' => 'pending' }
  ],
  'messages' => [{ 'id' => 'service:ask', 'text' => 'effect uncertain; reconcile receiver evidence before retrying',
                   'do' => 'reconcile receiver evidence before retrying', 'since' => '2026-01-01T00:00:00Z' }]
) + "\n")
RUBY
    fail 'cannot write C09.118 snapshot fixture'
  rf_snapshot_run --bundle "$RF_T/bundle" --case C09.118 --phase before-login \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 0 "$RF_SNAP_RC" "snapshot writes C09.118 bundle ($RF_SNAP_OUT)"
  [[ -f $RF_T/bundle/host/state/ask.json && -f $RF_T/bundle/host/job-status.json ]] ||
    fail 'snapshot did not copy the installed state and job status'
  rf_pass C09.118 "$RF_T/bundle"
}

t_70_57() {
  rf_snapshot_setup
  local commit=dddddddddddddddddddddddddddddddddddddddd
  mkdir -p "$RF_ROOT/config/$commit" "$RF_ROOT/tools/demo/1.0.0" ||
    fail 'cannot make C09.112 snapshot fixture'
  printf 'delivered-one\n' >"$RF_ROOT/config/$commit/item.txt" || fail 'cannot write config item'
  ln -s "$commit" "$RF_ROOT/config/current" || fail 'cannot link config current'
  printf '{"format":1,"commit":"%s","at":"2026-12-29T00:00:00Z","state":"done","tools":[{"name":"demo","version":"1.0.0","exit":0,"text":""}]}\n' \
    "$commit" >"$RF_ROOT/tools/result.json" || fail 'cannot write tools result'
  printf '#!/bin/sh\nprintf "demo 1.0.0\\n"\n' >"$RF_ROOT/tools/demo/1.0.0/demo" ||
    fail 'cannot write tool executable'
  chmod 555 "$RF_ROOT/tools/demo/1.0.0/demo" || fail 'cannot protect tool executable'
  ln -s 1.0.0 "$RF_ROOT/tools/demo/current" || fail 'cannot link tool current'
  printf '{"format":1,"program":"underground","state":"ok","facts":[{"name":"delivered commit","text":"%s"}],"messages":[]}\n' \
    "$commit" >"$RF_T/status.json" || fail 'cannot write snapshot status'
  cat >"$RF_BIN/ps" <<'SH' || fail 'cannot write ps stub'
#!/bin/sh
printf '2101 1 owner ruby ug-sync --config /opt/underground/owner/host.yml\n'
printf '2102 1 root ruby ug-tools --root /opt/underground\n'
SH
  chmod 755 "$RF_BIN/ps" || fail 'cannot protect ps stub'
  mkdir "$RF_T/expected" || fail 'cannot create independent source'
  printf 'delivered-one\n' >"$RF_T/expected/item.txt"
  rf_snapshot_run --bundle "$RF_T/bundle" --case C09.112 --phase before-login --source-tree "$RF_T/expected" \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 0 "$RF_SNAP_RC" "snapshot writes before-login C09.112 evidence ($RF_SNAP_OUT)"
  rf_snapshot_run --bundle "$RF_T/bundle" --case C09.112 --phase after-login --source-tree "$RF_T/expected" \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 0 "$RF_SNAP_RC" "snapshot writes after-login C09.112 evidence ($RF_SNAP_OUT)"
  [[ -L $RF_T/bundle/host/config/current ]] || fail 'snapshot did not copy the config current link'
  rf_pass C09.112 "$RF_T/bundle"
}

t_70_60() {
  rf_snapshot_setup
  local commit=dddddddddddddddddddddddddddddddddddddddd
  mkdir "$RF_ROOT/config/$commit" || fail 'cannot create installed delivery'
  ln -s "$commit" "$RF_ROOT/config/current" || fail 'cannot select installed delivery'
  printf '{"format":1,"program":"underground","state":"ok","facts":[],"messages":[]}\n' >"$RF_T/status.json"
  rf_snapshot_run --bundle "$RF_T/self" --case C09.112 --phase before-login \
    --root "$RF_ROOT" --published "$RF_T/status.json" --source-tree "$RF_ROOT/config/$commit" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 77 "$RF_SNAP_RC" 'cannot use the actual delivery as its own reference'
  assert_contains 'independent of the installation' "$RF_SNAP_OUT" 'the reason names the reference'
  rf_snapshot_run --bundle "$RF_T/missing" --case C09.112 --phase before-login \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 77 "$RF_SNAP_RC" 'a missing reference cannot count as evidence'
  assert_contains 'independent --source-tree' "$RF_SNAP_OUT" 'the action requests an independent source'
}

t_70_58() {
  rf_snapshot_setup
  rf_snapshot_run --bundle /System/ug-c09-snapshot-test --case C09.118 --phase before-login \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 77 "$RF_SNAP_RC" 'snapshot refuses a system path bundle'
  assert_contains 'unsafe bundle path' "$RF_SNAP_OUT" 'snapshot names the unsafe system path'
  mkdir "$RF_T/real" || fail 'cannot make symlink target'
  ln -s "$RF_T/real" "$RF_T/link" || fail 'cannot make bundle symlink'
  rf_snapshot_run --bundle "$RF_T/link" --case C09.118 --phase before-login \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 77 "$RF_SNAP_RC" 'snapshot refuses a symlink bundle'
  assert_contains 'bundle path is a symlink' "$RF_SNAP_OUT" 'snapshot names the symlink bundle'
}

t_70_59() {
  rf_snapshot_setup
  local cause='service exited immediately after each start (exit 7)'
  /usr/bin/ruby -rjson - "$RF_ROOT/config/services.json" \
    "$RF_OWNER/.local/state/underground/services/boom.json" \
    "$RF_OWNER/.local/state/underground/log.jsonl" "$RF_T/status.json" "$cause" <<'RUBY' ||
require 'json'
decl, state, log, status, cause = ARGV
File.write(decl, JSON.generate('format' => 1, 'services' => [
  { 'name' => 'off', 'enabled' => false, 'as' => 'owner' },
  { 'name' => 'boom', 'enabled' => true, 'when_kind' => 'always', 'as' => 'owner' }
]) + "\n")
File.write(state, JSON.generate(
  'format' => 1, 'name' => 'boom', 'crash_loop' => true, 'unready' => true,
  'cause' => cause, 'rapid_exits' => 3, 'attempts' => 3, 'last_exit' => 7,
  'runs' => 3, 'start_pid' => 5555
) + "\n")
rows = ['2026-12-29T00:00:00Z', '2026-12-29T00:00:05Z', '2026-12-29T00:00:15Z'].each_with_index.map do |time, index|
  JSON.generate('format' => 1, 'time' => time, 'level' => 'error',
                'run' => (index + 1).to_s, 'block' => 'boom',
                'text' => 'service boom exited 7')
end
File.write(log, rows.join("\n") + "\n")
File.write(status, JSON.generate(
  'format' => 1, 'program' => 'underground', 'state' => 'attention',
  'facts' => [
    { 'name' => 'service off', 'text' => 'off' },
    { 'name' => 'service boom unready', 'text' => cause },
    { 'name' => 'service boom attempts', 'text' => '3' },
    { 'name' => 'service boom next action', 'text' => 'stop restarting, inspect the crash cause and repair before retrying' }
  ],
  'messages' => [{ 'id' => 'service:boom',
                   'text' => 'crash loop: restarts stopped; inspect the crash cause and repair before retrying',
                   'do' => 'stop restarting, inspect the crash cause and repair before retrying',
                   'since' => '2026-12-29T00:00:00Z' }]
) + "\n")
RUBY
    fail 'cannot write C09.119 snapshot fixture'
  cat >"$RF_BIN/ps" <<'SH' || fail 'cannot write crash-loop ps stub'
#!/bin/sh
printf '6100 1 owner ruby ug-run --job boom\n'
SH
  chmod 755 "$RF_BIN/ps" || fail 'cannot protect crash-loop ps stub'
  rf_snapshot_run --bundle "$RF_T/bundle" --case C09.119 --phase before-login \
    --root "$RF_ROOT" --published "$RF_T/status.json" \
    --owner-home "$RF_OWNER" --agent-home "$RF_AGENT"
  assert_eq 0 "$RF_SNAP_RC" "snapshot writes C09.119 crash-loop evidence ($RF_SNAP_OUT)"
  rf_pass C09.119 "$RF_T/bundle"
}
