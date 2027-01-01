#!/bin/bash
# Non-destructive read-only observer for C09.112-C09.119 restart and crash
# recovery. It never changes accounts, settings, services, launchd jobs,
# network or files outside the observation bundle. Real reboot, pre-login
# startup and GUI-login timing are device-only; --check reports the external
# trigger, and --observe verifies a bundle of raw observations captured there.
set -euo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

usage() {
  cat <<'EOF'
usage: c09-restart-driver.bash --help
       c09-restart-driver.bash --check --case C09.112..C09.119
       c09-restart-driver.bash --observe DIR --case C09.112..C09.119

Read-only, non-destructive proof observer for C09.112-C09.119 restart and
crash recovery. It never writes to the host, changes settings, accounts,
services, launchd jobs or network, and never starts, stops or kills a process.
Device-only scope: a real reboot, pre-login daemon start, GUI login, process
identities, locks and receiver effects are captured on an isolated offline
disposable Mac. --check reports ready or skips with that external proof
trigger. Capture the raw observations into a private folder, then verify them
anywhere with --observe DIR.

Observation bundle DIR (absolute, private temporary folder owned by you):
  status.json                 published format-1 underground status
  declaration.json            service declaration snapshot when a case needs one
  host/config/current         symlink to the delivered commit (C09.112-114)
  host/config/<commit>/...    delivered files
  source/<commit>/...         expected source files for that commit
  host/tools/result.json      tools result marker (format 1, state done)
  host/tools/<name>/current   symlink to the installed version
  host/tools/<name>/<ver>/    installed release (plain executable <name>)
  host/owner/messages.json    durable alert state (C09.116)
  host/state/<name>.json      format-1 runner state for that service
  host/job-status.json        service status from the installed runner
  observer/events.jsonl       raw independent observations, one JSON object per
                              line: time (number), phase (before-login or
                              after-login), kind, and case-specific raw fields
  host/snapshots/offline/...  last-good and status snapshot while network is
                              down (C09.114)

It checks actual artifacts, counts, identities, receiver effects and payloads;
it does not trust supplied pass booleans. Exit: 0 PASS/ready, 1 observation
mismatch, 64 usage refusal, 77 unsafe refusal or precondition skip.

Collection steps (operator, on the disposable Mac after each approved reboot,
unlock, login or crash checkpoint; run as the non-root proof owner):
  export UG_C09_DEVICE_PROOF=1 UG_C09_DISPOSABLE_MAC=offline
  export UG_C09_PROOF_ROOT=/opt/underground
  export UG_C09_PROOF_STATUS=/Users/Shared/underground-status/underground.json
  bundle=$(umask 077; mktemp -d /private/tmp/c09-bundle.XXXXXX)
  tests/proof-drivers/c09-restart-driver.bash --check --case C09.112
  tests/proof-drivers/c09-restart-snapshot.bash --bundle "$bundle" \
    --case C09.112 --phase before-login
  # perform the approved GUI login only after the pre-login checkpoint
  tests/proof-drivers/c09-restart-snapshot.bash --bundle "$bundle" \
    --case C09.112 --phase after-login
  tests/proof-drivers/c09-restart-driver.bash --observe "$bundle" --case C09.112
  # optional trusted source tree and actual raw receiver logs:
  #   --source-tree DIR  --receiver-ledger FILE  --delivery-log FILE  --ack-log FILE
  # C09.115/117/118/119: pass --service NAME when auto-detection is ambiguous.
  # The snapshot CLI is read-only outside "$bundle" and copies actual installed
  # artifacts plus boot, launchd job, process, listener and lock observations.

Registration preflight before reboot (non-root service accounts only):
  /usr/bin/ruby tests/proof-drivers/boot-registration.rb LABEL USER PROGRAM [ARG ...]
EOF
}

refuse_usage() {
  printf 'refused: %s\n' "$1" >&2
  printf 'usage: %s --help | --check --case CASE | --observe DIR --case CASE\n' "${0##*/}" >&2
  exit 64
}

case_proof() {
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

case_id=''
observe=''
check=0
while (($#)); do
  case $1 in
    -h|--help)
      usage
      exit 0 ;;
    --check)
      ((check == 0)) || refuse_usage 'duplicate --check'
      check=1
      shift ;;
    --case)
      [[ $# -ge 2 && -n ${2:-} && $2 != --* ]] || refuse_usage '--case needs C09.112..C09.119'
      [[ -z $case_id ]] || refuse_usage 'duplicate --case'
      case_id=$2
      shift 2 ;;
    --observe)
      [[ $# -ge 2 && -n ${2:-} && $2 != --* ]] || refuse_usage '--observe needs a bundle folder'
      [[ -z $observe ]] || refuse_usage 'duplicate --observe'
      observe=$2
      shift 2 ;;
    *)
      refuse_usage "unknown argument: $1" ;;
  esac
done

[[ -n $case_id ]] || refuse_usage '--case C09.112..C09.119 is required'
proof=$(case_proof "$case_id") || refuse_usage "unknown case: $case_id"
if ((check)); then
  [[ -z $observe ]] || refuse_usage '--check cannot be combined with --observe'
  trigger="tests/proof-drivers/c09-restart-driver.bash --check --case $case_id"
  if [[ $(/usr/bin/uname -s 2>/dev/null) != Darwin ]]; then
    printf 'skip %s %s: device-only proof requires macOS; external proof trigger: %s; capture a bundle on the disposable Mac and run --observe DIR\n' \
      "$case_id" "$proof" "$trigger" >&2
    exit 77
  fi
  if [[ ${UG_C09_DEVICE_PROOF:-} != 1 || ${UG_C09_DISPOSABLE_MAC:-} != offline ]]; then
    printf 'skip %s %s: device-only proof requires an isolated offline disposable Mac; set UG_C09_DEVICE_PROOF=1 and UG_C09_DISPOSABLE_MAC=offline only there; external proof trigger: %s; capture a bundle on the disposable Mac and run --observe DIR\n' \
      "$case_id" "$proof" "$trigger" >&2
    exit 77
  fi
  if [[ ${EUID:-$(id -u)} == 0 ]]; then
    printf 'skip %s %s: run as the non-root proof owner on the disposable Mac; external proof trigger: %s\n' \
      "$case_id" "$proof" "$trigger" >&2
    exit 77
  fi
  root=${UG_C09_PROOF_ROOT:-/opt/underground}
  published=${UG_C09_PROOF_STATUS:-/Users/Shared/underground-status/underground.json}
  if [[ ! -d $root || -L $root || ! -x $root/bin/ug-status || ! -r $published ]]; then
    printf 'skip %s %s: requires readable installed commands under %s and published status %s; external proof trigger: %s\n' \
      "$case_id" "$proof" "$root" "$published" "$trigger" >&2
    exit 77
  fi
  printf 'ready %s %s: device-only preconditions met; capture before-login and after-login observations into a private bundle, then run: %s --observe DIR\n' \
    "$case_id" "$proof" "${0##*/}"
  exit 0
fi
[[ -n $observe ]] || refuse_usage 'choose --check or --observe DIR'
ruby_bin=/usr/bin/ruby
[[ -x $ruby_bin ]] || { printf 'refused %s %s: system Ruby is unavailable\n' "$case_id" "$proof" >&2; exit 77; }

exec "$ruby_bin" - "$case_id" "$proof" "$observe" <<'RUBY'
require 'json'

class RestartProof
  PHASES = %w[before-login after-login].freeze
  COMMIT_RE = /\A[0-9a-f]{40}\z/.freeze
  UUID_RE = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/.freeze
  VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
  NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze

  def initialize(case_id, proof, raw)
    @case_id = case_id
    @proof = proof
    @raw = raw
  end

  def fail!(message)
    $stderr.puts "FAIL #{@case_id} #{@proof}: #{message}"
    exit 1
  end

  def refuse!(message)
    $stderr.puts "refused #{@case_id} #{@proof}: #{message}"
    exit 77
  end

  def validate_root!
    refuse!('unsafe observation bundle: path must be absolute') unless @raw.start_with?('/')
    forbidden = ['/Library', '/opt', '/Users', '/private/var/root', '/System',
                 '/Applications', '/etc', '/private/etc', '/var/db', '/private/var/db']
    if forbidden.any? { |prefix| @raw == prefix || @raw.start_with?(prefix + '/') }
      refuse!("unsafe observation bundle: live or system path #{@raw} is refused")
    end
    st = begin
      File.lstat(@raw)
    rescue SystemCallError
      refuse!('unsafe observation bundle: folder does not exist')
    end
    refuse!('unsafe observation bundle: symlink not allowed') if st.symlink?
    refuse!('unsafe observation bundle: not a directory') unless st.directory?
    refuse!('unsafe observation bundle: owned by another account') unless st.uid == Process.euid
    refuse!('unsafe observation bundle: group or other write allowed') unless (st.mode & 0o022) == 0
    @dir = File.realpath(@raw)
    if forbidden.any? { |prefix| @dir == prefix || @dir.start_with?(prefix + '/') }
      refuse!("unsafe observation bundle: live or system path #{@dir} is refused")
    end
    allowed = ['/private/tmp/', '/private/var/folders/', '/tmp/', '/var/folders/']
    tmp = ENV['TMPDIR'].to_s
    unless tmp.empty?
      begin
        real_tmp = File.realpath(tmp)
        allowed << (real_tmp.end_with?('/') ? real_tmp : real_tmp + '/')
      rescue SystemCallError
        nil
      end
    end
    unless allowed.any? { |prefix| @dir.start_with?(prefix) && @dir.length > prefix.length }
      refuse!("unsafe observation bundle: #{@dir} is not under a private temporary folder")
    end
  end

  def path_full(rel)
    fail!("invalid relative path #{rel}") if rel.start_with?('/') || rel.split('/').include?('..')
    full = File.join(@dir, rel)
    expanded = File.expand_path(full)
    fail!("path escapes bundle: #{rel}") unless expanded == @dir || expanded.start_with?(@dir + '/')
    expanded
  end

  def real_inside!(full, rel)
    real = File.realpath(full)
    fail!("path escapes bundle: #{rel}") unless real == @dir || real.start_with?(@dir + '/')
    real
  rescue SystemCallError
    fail!("missing #{rel}")
  end

  def lstat_or_fail!(full, rel)
    File.lstat(full)
  rescue SystemCallError
    fail!("missing #{rel}")
  end

  def plain_file!(rel, max = 1_048_576)
    full = path_full(rel)
    real = real_inside!(full, rel)
    st = lstat_or_fail!(full, rel)
    fail!("#{rel} must be a plain file") if st.symlink? || !st.file?
    fail!("#{rel} is too large") if st.size > max
    File.binread(real)
  end

  def json_file!(rel, max = 1_048_576)
    raw = plain_file!(rel, max)
    begin
      JSON.parse(raw)
    rescue JSON::ParserError
      fail!("#{rel} is not valid JSON")
    end
  end

  def directory!(rel)
    full = path_full(rel)
    real = real_inside!(full, rel)
    st = lstat_or_fail!(full, rel)
    fail!("#{rel} must be a directory, not a symlink") if st.symlink? || !st.directory?
    real
  end

  def symlink_target!(rel)
    full = path_full(rel)
    st = lstat_or_fail!(full, rel)
    fail!("#{rel} must be a symlink") unless st.symlink?
    target = File.readlink(full)
    fail!("#{rel} uses an absolute link outside the bundle") if target.start_with?('/')
    resolved = File.expand_path(target, File.dirname(full))
    fail!("#{rel} points outside the bundle") unless resolved == @dir || resolved.start_with?(@dir + '/')
    real_inside!(resolved, rel)
    [target, resolved]
  end

  def tree_entries(rel, label)
    base = directory!(rel)
    entries = {}
    stack = [['', base]]
    until stack.empty?
      rel_dir, cur = stack.pop
      Dir.children(cur).sort.each do |name|
        child_rel = rel_dir.empty? ? name : "#{rel_dir}/#{name}"
        full = File.join(cur, name)
        st = File.lstat(full)
        fail!("#{label} contains symlink #{child_rel}") if st.symlink?
        if st.directory?
          entries[child_rel] = :dir
          stack << [child_rel, full]
        elsif st.file?
          fail!("#{label} contains a file over 10 MB") if st.size > 10 * 1024 * 1024
          entries[child_rel] = File.binread(full)
        else
          fail!("#{label} contains special file #{child_rel}")
        end
      end
    end
    entries
  end

  def check_config_delivery!(commit:, prefix: 'host', label: 'sync delivery')
    unless commit.is_a?(String) && COMMIT_RE.match?(commit)
      fail!("#{label}: commit is not 40 lowercase hex digits")
    end
    target, _resolved = symlink_target!("#{prefix}/config/current")
    fail!("#{prefix}/config/current points to #{target}, expected #{commit}") unless target == commit
    delivered = "#{prefix}/config/#{commit}"
    expected = "source/#{commit}"
    fail!("#{label}: source tree for #{commit} is missing") unless File.directory?(path_full(expected))
    fail!("#{label}: delivered tree for #{commit} is missing") unless File.directory?(path_full(delivered))
    source_entries = tree_entries(expected, "source/#{commit}")
    delivered_entries = tree_entries(delivered, label)
    fail!("#{label}: #{commit} exposed a partial or mixed delivery") unless source_entries == delivered_entries
    fail!("#{label}: #{commit} has no delivered files") unless source_entries.any? { |_key, value| value != :dir }
    true
  end

  def check_tools!(prefix:, commit:, version: nil, state: 'done')
    rel = "#{prefix}/tools/result.json"
    res = json_file!(rel, 16_384)
    fail!("#{rel} is not format 1") unless res.is_a?(Hash) && res['format'] == 1
    fail!("#{rel} state is not #{state}") unless res['state'] == state
    fail!("#{rel} commit differs from the delivery") unless res['commit'] == commit
    fail!("#{rel} at is missing") unless res['at'].is_a?(String) && !res['at'].empty?
    tools = res['tools']
    fail!("#{rel} has no tools list") unless tools.is_a?(Array) && !tools.empty?
    active = []
    tools.each do |tool|
      fail!("#{rel} tool entry is invalid") unless tool.is_a?(Hash)
      name = tool['name']
      ver = tool['version']
      code = tool['exit']
      fail!("#{rel} tool name is invalid") unless name.is_a?(String) && NAME_RE.match?(name)
      fail!("#{rel} tool version is invalid") unless ver.is_a?(String) && VERSION_RE.match?(ver)
      fail!("#{rel} tool #{name} has invalid exit") unless code.is_a?(Integer) && code >= 0 && code <= 255
      fail!("#{rel} tool #{name} did not finish") unless code == 0
      fail!("#{rel} tool #{name} text is not a string") unless tool['text'].is_a?(String)
      target, _resolved = symlink_target!("#{prefix}/tools/#{name}/current")
      fail!("#{prefix}/tools/#{name}/current points to #{target}, expected #{ver}") unless target == ver
      release_rel = "#{prefix}/tools/#{name}/#{ver}"
      release = directory!(release_rel)
      exe = File.join(release, name)
      est = lstat_or_fail!(exe, "#{release_rel}/#{name}")
      unless est.file? && !est.symlink? && (est.mode & 0o111) != 0 && (est.mode & 0o022) == 0
        fail!("#{release_rel}/#{name} must be an executable plain file")
      end
      real_inside!(exe, "#{release_rel}/#{name}")
      active << [name, ver]
    end
    if version
      fail!("#{rel} does not include version #{version}") unless active.any? { |_name, ver| ver == version }
    end
    active
  end

  def status_doc!(rel = 'status.json')
    @statuses ||= {}
    return @statuses[rel] if @statuses.key?(rel)
    doc = json_file!(rel, 262_144)
    unless doc.is_a?(Hash) && doc['format'] == 1 && doc['program'] == 'underground'
      fail!("#{rel} is not a format-1 underground status")
    end
    fail!("#{rel} state is not ok or attention") unless %w[ok attention].include?(doc['state'])
    fail!("#{rel} facts is not a list") unless doc['facts'].is_a?(Array)
    doc['facts'].each do |fact|
      unless fact.is_a?(Hash) && fact['name'].is_a?(String) && !fact['name'].empty? && fact['text'].is_a?(String)
        fail!("#{rel} has an invalid fact")
      end
    end
    fail!("#{rel} messages is not a list") unless doc['messages'].is_a?(Array)
    doc['messages'].each do |msg|
      unless msg.is_a?(Hash) && %w[id text do since].all? { |key| msg[key].is_a?(String) && !msg[key].empty? }
        fail!("#{rel} has an invalid message")
      end
    end
    @statuses[rel] = doc
  end

  def status_text(doc)
    facts = doc['facts'].map { |fact| "#{fact['name']}: #{fact['text']}" }
    messages = doc['messages'].map { |msg| "#{msg['id']}: #{msg['text']} (#{msg['do']})" }
    (facts + messages).join("\n")
  end

  def require_status!(doc, pattern, what)
    fail!("status does not report #{what}") unless status_text(doc) =~ pattern
  end

  def observations!
    return @observations if @observations
    raw = plain_file!('observer/events.jsonl', 4 * 1024 * 1024)
    rows = []
    raw.split("\n", -1).each_with_index do |line, index|
      next if line.empty?
      doc = begin
        JSON.parse(line)
      rescue JSON::ParserError
        fail!("observer/events.jsonl line #{index + 1} is not valid JSON")
      end
      fail!("observer/events.jsonl line #{index + 1} is not an object") unless doc.is_a?(Hash)
      fail!("observer/events.jsonl line #{index + 1} has an unknown phase") unless PHASES.include?(doc['phase'])
      fail!("observer/events.jsonl line #{index + 1} has no kind") unless doc['kind'].is_a?(String) && !doc['kind'].empty?
      unless (doc['time'].is_a?(Integer) || doc['time'].is_a?(Float)) && doc['time'] >= 0
        fail!("observer/events.jsonl line #{index + 1} has no valid time")
      end
      rows << doc
    end
    before = rows.select { |row| row['phase'] == 'before-login' }.map { |row| row['time'] }
    after = rows.select { |row| row['phase'] == 'after-login' }.map { |row| row['time'] }
    if !before.empty? && !after.empty? && before.max > after.min
      fail!('observer phases are out of time order')
    end
    @observations = rows
  end

  def obs(kind, filters = {})
    observations!.select do |row|
      next false unless row['kind'] == kind
      filters.all? { |key, value| row[key.to_s] == value }
    end
  end

  def runner_state!(name)
    rel = "host/state/#{name}.json"
    doc = json_file!(rel, 65_536)
    unless doc.is_a?(Hash) && doc['format'] == 1 && doc['name'] == name
      fail!("#{rel} is not a format-1 service state for #{name}")
    end
    doc
  end

  def job_status!
    rel = 'host/job-status.json'
    doc = json_file!(rel, 131_072)
    fail!("#{rel} is not a JSON object") unless doc.is_a?(Hash)
    doc
  end

  def check_process!(row, what)
    fail!("#{what} has no label") unless row['label'].is_a?(String) && !row['label'].empty?
    fail!("#{what} has an invalid pid") unless row['pid'].is_a?(Integer) && row['pid'] > 0
    fail!("#{what} has an invalid ppid") unless row['ppid'].is_a?(Integer) && row['ppid'] >= 0
    fail!("#{what} has no user") unless row['user'].is_a?(String) && !row['user'].empty?
    fail!("#{what} has no command") unless row['command'].is_a?(String) && !row['command'].empty?
    fail!("#{what} has no service") unless row['service'].is_a?(String) && !row['service'].empty?
  end

  def receiver_effects!(list = nil)
    list ||= obs('receiver')
    ids = {}
    list.each do |row|
      id = row['effect_id']
      fail!('receiver effect has no effect_id') unless id.is_a?(String) && !id.empty?
      fail!("receiver effect #{id} is recorded twice") if ids.key?(id)
      ids[id] = true
    end
    list
  end

  def check_112
    sync_p = obs('process', 'phase' => 'before-login', 'service' => 'sync')
    tools_p = obs('process', 'phase' => 'before-login', 'service' => 'tools')
    fail!("expected one sync daemon before login, got #{sync_p.length}") unless sync_p.length == 1
    fail!("expected one tools daemon before login, got #{tools_p.length}") unless tools_p.length == 1
    fail!('sync daemon label is not underground.sources') unless sync_p[0]['label'] == 'underground.sources'
    fail!('tools daemon label is not underground.tools') unless tools_p[0]['label'] == 'underground.tools'
    check_process!(sync_p[0], 'sync daemon')
    check_process!(tools_p[0], 'tools daemon')
    fail!('sync and tools daemons share one process identity') if sync_p[0]['pid'] == tools_p[0]['pid']
    if !obs('process', 'phase' => 'after-login', 'service' => 'sync').empty? ||
       !obs('process', 'phase' => 'after-login', 'service' => 'tools').empty?
      fail!('GUI login started a second sync or tools job/process')
    end
    sync = obs('sync')
    fail!("expected one sync delivery observation, got #{sync.length}") unless sync.length == 1
    fail!('sync delivery appeared after login') unless sync[0]['phase'] == 'before-login'
    fail!('sync event is not a delivery') unless sync[0]['result'] == 'delivered'
    commit = sync[0]['commit']
    fail!('sync commit is not 40 lowercase hex digits') unless commit.is_a?(String) && COMMIT_RE.match?(commit)
    check_config_delivery!(commit: commit, prefix: 'host', label: 'sync delivery')
    tools = obs('tools')
    fail!("expected one tools result observation, got #{tools.length}") unless tools.length == 1
    fail!('tools result appeared after login') unless tools[0]['phase'] == 'before-login'
    fail!('tools event is not done') unless tools[0]['result'] == 'done'
    version = tools[0]['version']
    fail!('tools version is invalid') unless version.is_a?(String) && VERSION_RE.match?(version)
    fail!('tools event has no output') unless tools[0]['output'].is_a?(String) && !tools[0]['output'].empty?
    fail!("tools output does not show version #{version}") unless tools[0]['output'].include?(version)
    check_tools!(prefix: 'host', commit: commit, version: version)
    effects = receiver_effects!
    fail!('a receiver effect appeared after GUI login') unless obs('receiver', 'phase' => 'after-login').empty?
    fail!('more than one sync/tools receiver effect appeared') if effects.length > 1
    fail!('receiver effect does not belong to the boot delivery') unless effects.empty? || effects[0]['phase'] == 'before-login'
    effects.each do |effect|
      fail!('receiver effect names an unrelated service') unless %w[sync tools].include?(effect['service'])
    end
    require_status!(status_doc!, /#{Regexp.escape(commit)}/, 'the delivered commit')
  end

  def check_113
    sync = obs('sync')
    sync_int = sync.select { |row| row['result'] == 'interrupted' }
    sync_done = sync.select { |row| row['result'] == 'delivered' }
    fail!('expected one interrupted sync intent') unless sync_int.length == 1 && sync_int[0]['phase'] == 'before-login'
    fail!('expected one completed sync delivery') unless sync_done.length == 1 && sync_done[0]['phase'] == 'before-login'
    fail!('sync delivery completed before its interruption') unless sync_done[0]['time'] > sync_int[0]['time']
    commit = sync_done[0]['commit']
    fail!('sync commit is not 40 lowercase hex digits') unless commit.is_a?(String) && COMMIT_RE.match?(commit)
    fail!('interrupted sync intent names a different commit') unless sync_int[0]['commit'] == commit
    fail!('duplicate sync observations') unless sync.length == 2
    check_config_delivery!(commit: commit, prefix: 'host', label: 'resumed sync delivery')
    tools = obs('tools')
    tools_int = tools.select { |row| row['result'] == 'interrupted' }
    tools_done = tools.select { |row| row['result'] == 'done' }
    fail!('expected one interrupted tools intent') unless tools_int.length == 1 && tools_int[0]['phase'] == 'before-login'
    fail!('expected one completed tools result') unless tools_done.length == 1 && tools_done[0]['phase'] == 'before-login'
    fail!('tools completed before its interruption') unless tools_done[0]['time'] > tools_int[0]['time']
    version = tools_done[0]['version']
    fail!('tools version is invalid') unless version.is_a?(String) && VERSION_RE.match?(version)
    fail!('interrupted tools intent names a different commit') unless tools_int[0]['commit'] == commit
    fail!('interrupted tools intent names a different version') unless tools_int[0]['version'] == version
    fail!('tools output is missing') unless tools_done[0]['output'].is_a?(String) && tools_done[0]['output'].include?(version)
    fail!('duplicate tools observations') unless tools.length == 2
    check_tools!(prefix: 'host', commit: commit, version: version)
    if !obs('sync', 'phase' => 'after-login').empty? || !obs('tools', 'phase' => 'after-login').empty?
      fail!('GUI login duplicated sync or tool work')
    end
    sync_p = obs('process', 'phase' => 'before-login', 'service' => 'sync')
    tools_p = obs('process', 'phase' => 'before-login', 'service' => 'tools')
    fail!('expected one sync daemon before login') unless sync_p.length == 1
    fail!('expected one tools daemon before login') unless tools_p.length == 1
    fail!('sync daemon label is not underground.sources') unless sync_p[0]['label'] == 'underground.sources'
    fail!('tools daemon label is not underground.tools') unless tools_p[0]['label'] == 'underground.tools'
    check_process!(sync_p[0], 'sync daemon')
    check_process!(tools_p[0], 'tools daemon')
    if !obs('process', 'phase' => 'after-login', 'service' => 'sync').empty? ||
       !obs('process', 'phase' => 'after-login', 'service' => 'tools').empty?
      fail!('GUI login started a duplicate daemon process')
    end
    effects = receiver_effects!
    fail!('expected one completed receiver effect') unless effects.length == 1
    fail!('receiver effect is not before login') unless effects[0]['phase'] == 'before-login'
    fail!('a receiver effect appeared after login') unless obs('receiver', 'phase' => 'after-login').empty?
    require_status!(status_doc!, /#{Regexp.escape(commit)}/, 'the delivered commit')
  end

  def check_114
    net = obs('network')
    down = net.select { |row| row['state'] == 'down' }
    up = net.select { |row| row['state'] == 'up' }
    fail!('expected a network down observation') if down.empty?
    fail!("expected one network restore observation, got #{up.length}") unless up.length == 1
    fail!('network down observation is not before login') unless down.all? { |row| row['phase'] == 'before-login' }
    fail!('network restore observation is not before login') unless up[0]['phase'] == 'before-login'
    up_time = up[0]['time']
    fail!('network restore precedes the down observation') unless down.map { |row| row['time'] }.min < up_time
    fail!('network down observation follows restore') unless down.all? { |row| row['time'] < up_time }
    offline_status = status_doc!('host/snapshots/offline/status.json')
    previous = symlink_target!('host/snapshots/offline/config/current')[0]
    fail!('offline last-good commit is not 40 lowercase hex digits') unless previous.is_a?(String) && COMMIT_RE.match?(previous)
    check_config_delivery!(commit: previous, prefix: 'host/snapshots/offline', label: 'offline last-good sync delivery')
    offline_tools = json_file!('host/snapshots/offline/tools/result.json', 16_384)
    old_version = nil
    if offline_tools.is_a?(Hash) && offline_tools['tools'].is_a?(Array) && !offline_tools['tools'].empty?
      old_version = offline_tools['tools'][0]['version'] if offline_tools['tools'][0].is_a?(Hash)
    end
    fail!('offline last-good tools version is invalid') unless old_version.is_a?(String) && VERSION_RE.match?(old_version)
    check_tools!(prefix: 'host/snapshots/offline', commit: previous, version: old_version, state: 'done')
    down_events = observations!.select { |row| row['time'] < up_time }
    if down_events.any? { |row| row['kind'] == 'sync' && row['result'] == 'delivered' }
      fail!('sync claimed success while network was down')
    end
    if down_events.any? { |row| row['kind'] == 'tools' && row['result'] == 'done' }
      fail!('tools claimed success while network was down')
    end
    %w[sync tools].each do |kind|
      fails = down_events.select { |row| row['kind'] == kind && row['result'] == 'failed' }
      fail!("#{kind} did not retry with bounded attempts") unless fails.length.between?(2, 8)
      fail!("#{kind} failed attempt is not before login") unless fails.all? { |row| row['phase'] == 'before-login' }
      times = fails.map { |row| row['time'] }
      fail!("#{kind} retry times are not increasing") unless times.each_cons(2).all? { |a, b| b > a }
      gaps = times.each_cons(2).map { |a, b| b - a }
      fail!("#{kind} retry backoff shrinks") if gaps.length > 1 && gaps.each_cons(2).any? { |a, b| b < a }
      fail!("#{kind} retry backoff is not bounded") if gaps.any? { |gap| gap > 3600 }
      attempts = fails.map { |row| row['attempt'] }
      fail!("#{kind} attempts are not sequential") unless attempts == (1..fails.length).to_a
      unless fails.all? { |row| row['next_action'].is_a?(String) && !row['next_action'].empty? }
        fail!("#{kind} failed attempt does not name a next action")
      end
    end
    observed_sync_failures = down_events.select { |row| row['kind'] == 'sync' && row['result'] == 'failed' }.length
    offline_facts = offline_status['facts'].each_with_object({}) { |fact, map| map[fact['name']] = fact['text'] }
    fail!('offline status does not name the last good commit') unless offline_facts['delivered commit'] == previous
    unless offline_facts['failed source attempts'] == observed_sync_failures.to_s
      fail!('offline status failed source attempts count differs from observed')
    end
    fail!('offline status claims a recovery time') if offline_facts.key?('source recovery time')
    offline_message = offline_status['messages'].find { |msg| msg['id'] == 'source-unreachable' }
    unless offline_message && offline_message['do'].is_a?(String) && !offline_message['do'].empty?
      fail!('offline status does not report source-unreachable with a nonempty action')
    end
    unless offline_facts['source next action'] == offline_message['do']
      fail!('offline status next action differs from the source message action')
    end
    after = observations!.select { |row| row['time'] >= up_time }
    sync_done = after.select { |row| row['kind'] == 'sync' && row['result'] == 'delivered' }
    tools_done = after.select { |row| row['kind'] == 'tools' && row['result'] == 'done' }
    fail!("expected one sync delivery after network restore, got #{sync_done.length}") unless sync_done.length == 1
    fail!('sync delivery after restore is not before login') unless sync_done[0]['phase'] == 'before-login'
    fail!("expected one tools result after network restore, got #{tools_done.length}") unless tools_done.length == 1
    fail!('tools result after restore is not before login') unless tools_done[0]['phase'] == 'before-login'
    commit = sync_done[0]['commit']
    fail!('sync commit is not 40 lowercase hex digits') unless commit.is_a?(String) && COMMIT_RE.match?(commit)
    version = tools_done[0]['version']
    fail!('tools version is invalid') unless version.is_a?(String) && VERSION_RE.match?(version)
    fail!('tools output is missing') unless tools_done[0]['output'].is_a?(String) && tools_done[0]['output'].include?(version)
    check_config_delivery!(commit: commit, prefix: 'host', label: 'recovered sync delivery')
    check_tools!(prefix: 'host', commit: commit, version: version)
    if !obs('sync', 'phase' => 'after-login').empty? || !obs('tools', 'phase' => 'after-login').empty?
      fail!('GUI login duplicated sync or tool work')
    end
    sync_p = obs('process', 'phase' => 'before-login', 'service' => 'sync')
    tools_p = obs('process', 'phase' => 'before-login', 'service' => 'tools')
    fail!('expected one sync daemon before login') unless sync_p.length == 1
    fail!('expected one tools daemon before login') unless tools_p.length == 1
    fail!('sync daemon label is not underground.sources') unless sync_p[0]['label'] == 'underground.sources'
    fail!('tools daemon label is not underground.tools') unless tools_p[0]['label'] == 'underground.tools'
    check_process!(sync_p[0], 'sync daemon')
    check_process!(tools_p[0], 'tools daemon')
    if !obs('process', 'phase' => 'after-login', 'service' => 'sync').empty? ||
       !obs('process', 'phase' => 'after-login', 'service' => 'tools').empty?
      fail!('GUI login started a duplicate daemon process')
    end
    effects = receiver_effects!
    fail!('expected one receiver effect before login') unless effects.length == 1 && effects[0]['phase'] == 'before-login'
    fail!('a receiver effect appeared after login') unless obs('receiver', 'phase' => 'after-login').empty?
    final_status = status_doc!
    final_facts = final_status['facts'].each_with_object({}) { |fact, map| map[fact['name']] = fact['text'] }
    fail!('final status does not name the recovered commit') unless final_facts['delivered commit'] == commit
    unless final_facts['failed source attempts'] == observed_sync_failures.to_s
      fail!('final status failed source attempts count differs from observed')
    end
    unless final_facts['source recovery time'].to_s =~ /\A[0-9]+ seconds\z/
      fail!('final status source recovery time is not numeric seconds')
    end
    fail!('final status still reports a source next action') if final_facts.key?('source next action')
    fail!('final status still reports the source problem') if final_status['messages'].any? { |msg| msg['id'] == 'source-unreachable' }
  end

  def check_115
    decl = json_file!('declaration.json', 65_536)
    services = decl.is_a?(Hash) ? decl['services'] : nil
    fail!('declaration has no services list') unless services.is_a?(Array) && !services.empty?
    targets = services.select { |spec| spec.is_a?(Hash) && %w[skip coalesce].include?(spec['missed']) }
    fail!('declaration needs one service with missed skip or coalesce') unless targets.length == 1
    spec = targets[0]
    name = spec['name']
    policy = spec['missed']
    fail!('missed service name is invalid') unless name.is_a?(String) && NAME_RE.match?(name)
    fail!('missed service is not enabled') unless spec['enabled'] == true
    missed = obs('missed', 'service' => name)
    fail!("expected three missed due slots for #{name}, got #{missed.length}") unless missed.length == 3
    slots = missed.map { |row| row['slot'] }
    fail!('missed slots are not distinct names') unless slots.all? { |s| s.is_a?(String) && !s.empty? } && slots.uniq.length == 3
    fail!('missed slot is not before login') unless missed.all? { |row| row['phase'] == 'before-login' }
    state = runner_state!(name)
    fail!('service state records another missed policy') unless state['missed_policy'] == policy
    fail!('service state does not record three missed slots') unless state['missed'].is_a?(Integer) && state['missed'] == missed.length
    unless state['missed_total'].is_a?(Integer) && state['missed_total'] >= state['missed']
      fail!('service state missed total is smaller than missed')
    end
    next_run = state['next_run']
    unless next_run.is_a?(String) && next_run =~ /\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\z/
      fail!('service state has no ISO next_run')
    end
    fail!('service state has no run count') unless state['runs'].is_a?(Integer)
    job = job_status!
    fail!('job status does not report missed policy') unless job['missed_policy'] == policy
    fail!('job status missed count differs from service state') unless job['missed'] == state['missed']
    fail!('job status next run differs from service state') unless job['next_run'] == next_run
    fail!('job status runs differs from service state') unless job['runs'] == state['runs']
    runs = obs('run', 'service' => name)
    catchup = runs.select { |row| slots.include?(row['slot']) }
    normal = runs.select { |row| row['slot'].is_a?(String) && !slots.include?(row['slot']) }
    expected = policy == 'skip' ? 0 : 1
    fail!("#{name} made #{catchup.length} missed-slot run(s), expected #{expected} for #{policy}") unless catchup.length == expected
    fail!("expected one normal scheduled run for #{name}, got #{normal.length}") unless normal.length == 1
    fail!('normal run is not before login') unless normal[0]['phase'] == 'before-login'
    fail!('normal run has no effect id') unless normal[0]['effect_id'].is_a?(String) && !normal[0]['effect_id'].empty?
    catchup.each do |row|
      fail!('missed-slot run has no effect id') unless row['effect_id'].is_a?(String) && !row['effect_id'].empty?
      fail!('missed-slot run failed') unless row['exit'] == 0
    end
    fail!('normal run failed') unless normal[0]['exit'] == 0
    fail!('run ids are not unique') unless runs.map { |row| row['run_id'] }.all? { |id| id.is_a?(String) && !id.empty? } &&
                                              runs.map { |row| row['run_id'] }.uniq.length == runs.length
    expected_effects = catchup.map { |row| row['effect_id'] } + [normal[0]['effect_id']]
    effects = receiver_effects!
    fail!('receiver effects do not match scheduled runs') unless effects.map { |row| row['effect_id'] }.sort == expected_effects.sort
    fail!('receiver effect names another service') unless effects.all? { |row| row['service'] == name }
    fail!('GUI login added a duplicate run') unless obs('run', 'phase' => 'after-login').empty?
    fail!('GUI login added a duplicate receiver effect') unless obs('receiver', 'phase' => 'after-login').empty?
    st = status_doc!
    facts = st['facts'].each_with_object({}) { |fact, map| map[fact['name']] = fact['text'] }
    unless facts["service #{name} missed slots"] == state['missed'].to_s
      fail!('status does not report the missed slot count')
    end
    fail!('status does not report the next run') unless facts["service #{name} next run"] == next_run
    require_status!(st, /service #{Regexp.escape(name)}/, 'the scheduled service fact')
    unless st['facts'].any? { |fact| fact['name'] == "service #{name}" && fact['text'] =~ /\A(?:on \(|off\z|error:)/ }
      fail!('status does not report the service as on or off')
    end
  end

  def check_116
    msgs = json_file!('host/owner/messages.json', 262_144)
    fail!('messages state format is not 1') unless msgs.is_a?(Hash) && msgs['format'] == 1
    fail!('pending event queue is not cleared') unless msgs['pending'] == []
    history = msgs['event_history']
    fail!('event history is missing') unless history.is_a?(Array)
    active = msgs['active']
    fail!('active messages are missing') unless active.is_a?(Hash) && !active.empty?
    deliveries = obs('delivery')
    fail!("expected at least two alert deliveries, got #{deliveries.length}") unless deliveries.length >= 2
    fail!('alert delivery appeared after GUI login') unless obs('delivery', 'phase' => 'after-login').empty?
    ids = deliveries.map { |row| row['event_id'] }
    unless ids.all? { |id| id.is_a?(String) && UUID_RE.match?(id) }
      fail!('alert event id is not a UUID')
    end
    fail!('alert retry changed the event id') unless ids.uniq.length == 1
    event_id = ids[0]
    payloads = deliveries.map { |row| row['payload'] }
    fail!('alert delivery has no raw payload') unless payloads.all? { |p| p.is_a?(String) && !p.empty? }
    fail!('alert retry changed the payload') unless payloads.uniq.length == 1
    payload = begin
      JSON.parse(payloads[0])
    rescue JSON::ParserError
      fail!('alert payload is not valid JSON')
    end
    unless payload.is_a?(Hash) && payload['format'] == 1 && payload['program'] == 'underground'
      fail!('alert payload is not a format-1 underground event')
    end
    fail!('alert payload names another event id') unless payload['event_id'] == event_id
    fail!('alert payload is not a begin event') unless payload['event'] == 'begin'
    active_id = payload['id']
    fail!('alert payload has no problem id') unless active_id.is_a?(String) && !active_id.empty?
    fail!('active state does not carry the alerted message') unless active.key?(active_id)
    fail!('active state occurrence differs from the delivered event') unless
      active[active_id].is_a?(Hash) && active[active_id]['occurrence_id'] == payload['occurrence_id']
    begins = history.select { |row| row.is_a?(Hash) && row['event'] == 'begin' }
    fail!('event history does not carry one begin event') unless begins.length == 1
    unless begins[0]['id'] == active_id && begins[0]['occurrence_id'] == payload['occurrence_id']
      fail!('event history begin differs from the delivered event')
    end
    acks = obs('ack')
    fail!("expected acknowledgement attempts, got #{acks.length}") unless acks.length >= 2
    fail!('acknowledgement appeared after GUI login') unless obs('ack', 'phase' => 'after-login').empty?
    fail!('acknowledgement names another event id') unless acks.all? { |row| row['event_id'] == event_id }
    codes = acks.map { |row| row['exit'] }
    fail!('acknowledgement exit is not an integer') unless codes.all? { |code| code.is_a?(Integer) }
    fail!('first acknowledgement was not failed') unless codes.first != 0
    fail!('retry was never acknowledged') unless codes.last == 0
    seen_zero = false
    codes.each do |code|
      if code == 0
        seen_zero = true
      elsif seen_zero
        fail!('another acknowledgement failed after success')
      end
    end
    effects = receiver_effects!
    fail!('receiver applied more than one effect for the retried event') unless effects.length == 1
    effect = effects[0]
    fail!('receiver effect names another event id') unless effect['event_id'] == event_id
    fail!('receiver effect payload differs from the delivery') unless effect['payload'] == payloads[0]
    fail!('receiver effect appeared after GUI login') unless obs('receiver', 'phase' => 'after-login').empty?
    st = status_doc!
    status_history = st['event_history']
    fail!('status does not carry the acknowledged event history') unless status_history.is_a?(Array) &&
      status_history.any? do |row|
        row.is_a?(Hash) && row['event'] == 'begin' && row['id'] == active_id &&
          row['occurrence_id'] == payload['occurrence_id']
      end
    fail!('status does not carry the active alert message') unless st['messages'].any? { |msg| msg['id'] == active_id }
  end

  def check_117
    decl = json_file!('declaration.json', 65_536)
    services = decl.is_a?(Hash) ? decl['services'] : nil
    fail!('declaration has no services list') unless services.is_a?(Array) && !services.empty?
    always = services.select { |spec| spec.is_a?(Hash) && spec['enabled'] == true && spec['when_kind'] == 'always' }
    oncall = services.select { |spec| spec.is_a?(Hash) && spec['enabled'] == true && spec['when_kind'] == 'on_call' }
    fail!('declaration needs one enabled always-running service') unless always.length == 1
    fail!('declaration needs one enabled on-call service') unless oncall.length == 1
    a = always[0]['name']
    o = oncall[0]['name']
    fail!('always service name is invalid') unless a.is_a?(String) && NAME_RE.match?(a)
    fail!('on-call service name is invalid') unless o.is_a?(String) && NAME_RE.match?(o)
    fail!('always and on-call services must differ') if a == o
    state = runner_state!(o)
    fail!('on-call state records another last exit') unless state['last_exit'] == 0
    fail!('on-call state did not record one run') unless state['runs'] == 1
    fail!('on-call state recorded another attempt') unless state['attempts'] == 1
    fail!('on-call state still has a pending effect') if state.key?('pending')
    fail!('on-call state records a failed start') if state['start_failed'] == true
    pa = obs('process', 'phase' => 'before-login', 'service' => a)
    fail!("expected one always service process for #{a}, got #{pa.length}") unless pa.length == 1
    fail!("#{a} job label is not underground.svc.#{a}") unless pa[0]['label'] == "underground.svc.#{a}"
    check_process!(pa[0], 'always service')
    pa_after = obs('process', 'phase' => 'after-login', 'service' => a)
    fail!('GUI login started a second always service process') unless pa_after.length == 1 && pa_after[0]['pid'] == pa[0]['pid']
    check_process!(pa_after[0], 'post-login always service')
    fail!('GUI login changed the always service job label') unless pa_after[0]['label'] == pa[0]['label']
    po = obs('process', 'phase' => 'before-login', 'service' => o)
    fail!("expected one active on-call process for #{o}, got #{po.length}") unless po.length == 1
    check_process!(po[0], 'on-call service')
    fail!('GUI login started a second on-call process') unless obs('process', 'phase' => 'after-login', 'service' => o).empty?
    requests = obs('request', 'service' => o)
    fail!("expected two on-call requests, got #{requests.length}") unless requests.length == 2
    fail!('duplicate request ids') unless requests.map { |row| row['request'] }.all? { |id| id.is_a?(String) && !id.empty? } &&
                                      requests.map { |row| row['request'] }.uniq.length == requests.length
    ok = requests.select { |row| row['exit'] == 0 }
    busy = requests.select { |row| row['exit'] == 75 }
    fail!('expected one permitted on-call request') unless ok.length == 1
    fail!('expected one concurrent busy refusal') unless busy.length == 1
    ok_row = ok[0]
    busy_row = busy[0]
    fail!('permitted request is not before login') unless ok_row['phase'] == 'before-login'
    fail!('busy refusal is not before login') unless busy_row['phase'] == 'before-login'
    unless ok_row['start'].is_a?(Numeric) && ok_row['end'].is_a?(Numeric) && ok_row['start'] < ok_row['end']
      fail!('permitted request has no valid start and end')
    end
    unless busy_row['start'].is_a?(Numeric) && busy_row['end'].is_a?(Numeric) &&
           busy_row['start'] >= ok_row['start'] && busy_row['start'] < ok_row['end']
      fail!('busy refusal was not concurrent with the permitted request')
    end
    fail!('busy refusal recorded a receiver effect') if busy_row.key?('effect_id')
    effect_id = ok_row['effect_id']
    fail!('permitted request has no effect id') unless effect_id.is_a?(String) && !effect_id.empty?
    fail!('permitted request pid differs from the active on-call process') unless ok_row['pid'] == po[0]['pid']
    locks = obs('lock', 'service' => o)
    held = locks.select { |row| row['state'] == 'held' }
    fail!('no held on-call lock observed') unless held.any? { |row| row['holder_pid'] == po[0]['pid'] }
    fail!('on-call lock held by another process') if held.any? { |row| row['holder_pid'] != po[0]['pid'] }
    fail!('duplicate on-call lock holders') unless held.map { |row| row['lock'] }.all? { |name| name.is_a?(String) && !name.empty? } &&
                                                     held.map { |row| row['lock'] }.uniq.length == held.length
    effects = receiver_effects!
    fail!('expected one receiver effect for the on-call request') unless effects.length == 1
    effect = effects[0]
    fail!('receiver effect names another service or effect') unless effect['service'] == o && effect['effect_id'] == effect_id
    fail!('receiver effect pid differs from the active execution') if effect.key?('pid') && effect['pid'] != po[0]['pid']
    fail!('GUI login added a receiver effect') unless obs('receiver', 'phase' => 'after-login').empty?
    fail!('GUI login added a request') unless obs('request', 'phase' => 'after-login').empty?
    st = status_doc!
    require_status!(st, /#{Regexp.escape(a)}/, 'the always-running service')
    require_status!(st, /#{Regexp.escape(o)}/, 'the on-call service')
  end

  def check_118
    actions = obs('action')
    dispatches = actions.select { |row| row['state'] == 'dispatched' }
    fail!("expected one initial action dispatch, got #{dispatches.length}") unless dispatches.length == 1
    dispatch = dispatches[0]
    fail!('action dispatch is not before login') unless dispatch['phase'] == 'before-login'
    fail!('action dispatch is not attempt 1') unless dispatch['attempt'] == 1
    effect_id = dispatch['effect_id']
    fail!('action dispatch has no effect_id') unless effect_id.is_a?(String) && !effect_id.empty?
    service = dispatch['service']
    fail!('action dispatch has no valid service') unless service.is_a?(String) && NAME_RE.match?(service)
    actions.each do |row|
      state = row['state']
      unless %w[dispatched probed retried reconciled confirmed].include?(state)
        fail!("action record has unknown state #{state.inspect}")
      end
      fail!('uncertain effect was marked complete') if %w[completed done acknowledged finished].include?(state)
    end
    probes = actions.select { |row| row['state'] == 'probed' }
    retries = actions.select { |row| row['state'] == 'retried' }
    retries.each do |retry_row|
      evidence = probes.any? do |probe|
        probe['effect_id'] == effect_id && probe['observed'] == 'absent' && probe['time'] <= retry_row['time']
      end
      fail!('blind retry started without proving the effect absent') unless evidence
    end
    runner = runner_state!(service)
    fail!('runner state has no attempt count') unless runner['attempts'].is_a?(Integer) && runner['attempts'] >= 1
    fail!('runner state lost the last confirmed exit') unless runner['last_exit'].is_a?(Integer)
    fail!('runner state lost the last confirmed end') unless runner['last_end'].is_a?(String) && !runner['last_end'].empty?
    job = job_status!
    fail!('job status lost the last confirmed result') unless job['last_exit'] == runner['last_exit'] && job['last_end'] == runner['last_end']
    fail!('job status reports another attempt count') unless job['attempts'] == runner['attempts']
    pending = runner['pending']
    effects = receiver_effects!
    related = effects.select { |row| row['effect_id'] == effect_id || row['service'] == service }
    effect_matches = effects.select { |row| row['effect_id'] == effect_id }
    fail!('the uncertain effect was applied more than once') if related.length > 1
    confirmed = actions.select { |row| %w[confirmed reconciled].include?(row['state']) }
    st = status_doc!
    messages = st['messages'].select { |msg| msg['id'] == "service:#{service}" }
    facts = st['facts'].each_with_object({}) { |fact, map| map[fact['name']] = fact['text'] }
    if pending.is_a?(Hash)
      unless pending['state'] == 'uncertain'
        fail!('runner pending effect is not uncertain')
      end
      fail!('runner pending effect has no reconcile next action') unless pending['next'].to_s.include?('reconcile receiver evidence before retrying')
      fail!('runner pending effect has no effect description') unless pending['effect'].is_a?(String) && !pending['effect'].empty?
      fail!('runner pending effect has no id') unless pending['id'].is_a?(String) && !pending['id'].empty?
      unless pending['generation'].is_a?(Integer) && runner['generation'] == pending['generation']
        fail!('runner pending effect has no generation')
      end
      fail!('dispatch effect id differs from the pending effect id') unless pending['id'] == effect_id
      fail!('job status does not carry the uncertain pending effect') unless job['pending'].is_a?(Hash) &&
        job['pending']['state'] == 'uncertain' && job['pending']['next'].to_s.include?('reconcile receiver evidence before retrying')
      fail!('job status claims completion while the effect is uncertain') unless job['completed'] == false
      fail!('job status does not report the last confirmed result') unless job['last_confirmed'].is_a?(String) && !job['last_confirmed'].empty?
      fail!('job status does not report the next action') unless job['next_action'].to_s.include?('reconcile receiver evidence before retrying')
      %w[last\ confirmed\ result uncertain\ effect attempts next\ action].each do |suffix|
        key = "service #{service} #{suffix}"
        fail!("published status does not report #{suffix}") unless facts[key].is_a?(String) && !facts[key].empty?
      end
      fail!('status next action does not reconcile receiver evidence') unless facts["service #{service} next action"].to_s.include?('reconcile receiver evidence before retrying')
      fail!('status reports a completed effect while pending') unless facts["service #{service} completion"] == 'pending'
      if st['messages'].any? { |msg| msg['text'] =~ /\b(completed|succeeded|finished)\b/i }
        fail!('published status claims completion while the effect is uncertain')
      end
      fail!('confirmed action was recorded while the effect stayed pending') unless confirmed.empty?
    else
      fail!('job status still carries a pending effect') if job.key?('pending')
      fail!('job status reports no completion after reconciliation') unless job['completed'] == true
      if runner['last_reconcile'] == 'absent'
        fail!('receiver effect exists after proving the effect absent') unless related.empty?
        fail!('retry after absence has no probe evidence') unless probes.any? { |probe| probe['effect_id'] == effect_id && probe['observed'] == 'absent' }
        if messages.any? { |msg| msg['text'].include?('effect uncertain') }
          fail!('published status still reports the uncertain effect after absence proof')
        end
      elsif runner['last_reconcile'] == 'confirmed' && runner['last_exit'] == 0 &&
            runner['runs'].is_a?(Integer) && runner['runs'] >= 1
        fail!('confirmed effect has no single receiver effect for the dispatched action') unless
          related.length == 1 && effect_matches.length == 1 &&
          (effect_matches[0]['service'].nil? || effect_matches[0]['service'] == service)
        fail!('confirmed effect is not recorded as reconciled') if confirmed.empty?
        fail!('confirmed effect was retried after being applied') unless retries.empty?
        if messages.any? { |msg| msg['text'].include?('effect uncertain') }
          fail!('published status still reports the uncertain effect after confirmation')
        end
      else
        fail!('runner resolved the pending effect without confirmation or absence proof')
      end
    end
    fail!('GUI login added a receiver effect') unless obs('receiver', 'phase' => 'after-login').empty?
    fail!('GUI login dispatched the action again') unless obs('action', 'phase' => 'after-login', 'state' => 'dispatched').empty?
    fail!('GUI login retried the action') unless obs('action', 'phase' => 'after-login', 'state' => 'retried').empty?
  end

  def check_119
    decl = json_file!('declaration.json', 65_536)
    services = decl.is_a?(Hash) ? decl['services'] : nil
    fail!('declaration has no services list') unless services.is_a?(Array) && !services.empty?
    disabled = services.select { |spec| spec.is_a?(Hash) && spec['enabled'] == false }
    enabled = services.select { |spec| spec.is_a?(Hash) && spec['enabled'] == true }
    fail!('declaration needs one disabled service') unless disabled.length == 1
    fail!('declaration needs one enabled crash-loop service') unless enabled.length == 1
    dname = disabled[0]['name']
    cname = enabled[0]['name']
    fail!('disabled service name is invalid') unless dname.is_a?(String) && NAME_RE.match?(dname)
    fail!('crash-loop service name is invalid') unless cname.is_a?(String) && NAME_RE.match?(cname)
    fail!('disabled and crash-loop services must differ') if dname == cname
    %w[process run receiver].each do |kind|
      bad = obs(kind, 'service' => dname)
      fail!("disabled service #{dname} showed #{kind} activity") unless bad.empty?
    end
    attempts = obs('run', 'service' => cname).sort_by { |row| row['time'] }
    fail!("expected 2 to 5 crash attempts, got #{attempts.length}") unless attempts.length.between?(2, 5)
    attempts.each_with_index do |row, index|
      fail!('crash attempt number is wrong') unless row['attempt'] == index + 1
      fail!('crash attempt lacks a nonzero exit') unless row['exit'].is_a?(Integer) && row['exit'] != 0
      fail!('crash attempt lacks a process id') unless row['pid'].is_a?(Integer) && row['pid'] > 0
    end
    exits = attempts.map { |row| row['exit'] }.uniq
    fail!('crash cause changed between attempts') unless exits.length == 1
    times = attempts.map { |row| row['time'] }
    fail!('crash attempts are not ordered') unless times.each_cons(2).all? { |a, b| b > a }
    gaps = times.each_cons(2).map { |a, b| b - a }
    fail!('crash backoff shrinks') if gaps.length > 1 && gaps.each_cons(2).any? { |a, b| b < a }
    fail!('GUI login restarted the crash-loop service') unless obs('run', 'phase' => 'after-login', 'service' => cname).empty?
    fail!('crash-loop service recorded a receiver effect') unless obs('receiver', 'service' => cname).empty?
    processes = obs('process', 'service' => cname)
    before = processes.select { |row| row['phase'] == 'before-login' }
    fail!("expected one before-login process for #{cname}, got #{before.length}") unless before.length == 1
    fail!("#{cname} job label is not underground.svc.#{cname}") unless before[0]['label'] == "underground.svc.#{cname}"
    check_process!(before[0], 'crash-loop service')
    fail!('GUI login started a crash-loop process') unless processes.select { |row| row['phase'] == 'after-login' }.empty?
    labels = processes.map { |row| row['label'] }.uniq
    fail!('duplicate crash-loop supervisor labels') if labels.length > 1
    pids = processes.map { |row| row['pid'] }.uniq
    fail!('duplicate crash-loop process') if pids.length > 1
    state = runner_state!(cname)
    fail!('runner state did not stop the crash loop') unless state['crash_loop'] == true
    fail!('runner state is not marked unready') unless state['unready'] == true
    fail!('runner state has no immediate-exit cause') unless state['cause'].is_a?(String) && state['cause'] =~ /exited immediately after each start|crash/i
    fail!('runner state kept a restart backoff after stop') if state.key?('restart_after') && !state['restart_after'].to_s.empty?
    fail!('runner state has no rapid exit count') unless state['rapid_exits'].is_a?(Integer) && state['rapid_exits'] >= 3
    fail!('runner state attempt count differs from observed attempts') unless state['attempts'] == attempts.length
    fail!('runner state last exit differs from the crash cause') unless state['last_exit'] == exits[0]
    fail!('runner state still has a pending effect') if state.key?('pending')
    job = job_status!
    fail!('job status does not report unready') unless job['unready'] == true
    fail!('job status does not report the crash loop') unless job['crash_loop'] == true
    fail!('job status does not report the crash cause') unless job['cause'].is_a?(String) && job['cause'] =~ /exited immediately after each start|crash/i
    fail!('job status crash cause differs from runner state') unless job['cause'] == state['cause']
    fail!('job status attempt count differs from runner state') unless job['attempts'] == state['attempts']
    st = status_doc!
    facts = st['facts'].each_with_object({}) { |fact, map| map[fact['name']] = fact['text'] }
    disabled_fact = facts["service #{dname}"]
    unless disabled_fact.is_a?(String) && disabled_fact =~ /\A(?:off|disabled)(?:\s|\z)/i
      fail!('status does not mark the disabled service off or disabled')
    end
    fail!('status does not report the crash-loop service unready and cause') unless facts["service #{cname} unready"].to_s =~ /exited immediately after each start|crash/i
    fail!('status does not report the crash attempt count') unless facts["service #{cname} attempts"] == state['attempts'].to_s
    unless facts["service #{cname} next action"].to_s.include?('stop restarting, inspect the crash cause and repair before retrying')
      fail!('status does not report the repair next action')
    end
    crash_messages = st['messages'].select { |msg| msg['id'] == "service:#{cname}" }
    fail!('status does not report the stopped crash loop cause') unless crash_messages.any? do |msg|
      msg['text'].include?('crash loop: restarts stopped') && msg['text'].include?('inspect the crash cause and repair before retrying')
    end
  end

  def run
    validate_root!
    case @case_id
    when 'C09.112' then check_112
    when 'C09.113' then check_113
    when 'C09.114' then check_114
    when 'C09.115' then check_115
    when 'C09.116' then check_116
    when 'C09.117' then check_117
    when 'C09.118' then check_118
    when 'C09.119' then check_119
    else refuse!("unknown case #{@case_id}")
    end
    $stdout.puts "PASS #{@case_id} #{@proof}"
  end
end

begin
  RestartProof.new(ARGV.fetch(0), ARGV.fetch(1), ARGV.fetch(2)).run
rescue SystemExit
  raise
rescue StandardError => error
  $stderr.puts "FAIL #{ARGV[0]} #{ARGV[1]}: #{error.class}: #{error.message}"
  exit 1
end
RUBY
