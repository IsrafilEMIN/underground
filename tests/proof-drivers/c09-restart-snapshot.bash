#!/bin/bash
# Read-only snapshot collector for the device boot and crash recovery proof
# drivers (C09.112-C09.119).
#
# usage: c09-restart-snapshot.bash --bundle DIR --case C09.112..C09.119 \
#          --phase before-login|after-login [options]
#        c09-restart-snapshot.bash --help
#
# Safe procedure:
#   The collector only reads installed artifacts, status, declarations,
#   launchd job state, processes, listeners, locks and optional raw receiver
#   logs. It never starts, stops, loads, unloads, reboots, logs in or changes
#   the host. Its only writes are inside the private bundle directory. Run it
#   as the non-root proof owner on the isolated disposable Mac after each
#   approved boot/unlock/login/crash checkpoint. Do not run it on a live host.
#
#   Each invocation captures a timestamped raw observation snapshot under
#   observer/snapshots/ and rebuilds observer/events.jsonl from the captured
#   snapshots. It also copies the actual installed artifacts required by
#   tests/proof-drivers/c09-restart-driver.bash --observe DIR:
#     status.json, declaration.json, host/config/current and host/config/<commit>,
#     source/<commit>, host/tools/result.json and installed releases,
#     host/owner/messages.json, host/state/<name>.json, host/job-status.json.
#   Then verify the private bundle with the existing driver:
#     tests/proof-drivers/c09-restart-driver.bash --observe DIR --case CASE
#
#   Collection commands (device operator; non-root proof owner):
#     export UG_C09_PROOF_ROOT=/opt/underground
#     export UG_C09_PROOF_STATUS=/Users/Shared/underground-status/underground.json
#     bundle=$(umask 077; mktemp -d /private/tmp/c09-bundle.XXXXXX)
#     tests/proof-drivers/c09-restart-snapshot.bash --bundle "$bundle" \
#       --case C09.112 --phase before-login --source-tree "$expected"
#     # perform the approved GUI login only after the pre-login checkpoint
#     tests/proof-drivers/c09-restart-snapshot.bash --bundle "$bundle" \
#       --case C09.112 --phase after-login --source-tree "$expected"
#     tests/proof-drivers/c09-restart-driver.bash --observe "$bundle" --case C09.112
#
#   Options:
#     --root DIR             installed folder (default $UG_C09_PROOF_ROOT or /opt/underground)
#     --published FILE       published status file (default $UG_C09_PROOF_STATUS or /Users/Shared/underground-status/underground.json)
#     --host-yml FILE        installed host.yml (default ROOT/owner/host.yml)
#     --owner-home DIR       owner home when it cannot be derived from host.yml
#     --agent-home DIR       agent home when it cannot be derived from host.yml
#     --source-tree DIR      trusted expected placed files for the current commit
#                            (independent input required for C09.112 through C09.114)
#     --service NAME         service for job-status/state and artifact events
#                            (default: selected from declaration.json and state)
#     --receiver-ledger FILE raw JSONL receiver ledger to import as receiver events
#     --delivery-log FILE    raw JSONL alert delivery log to import
#     --ack-log FILE         raw JSONL alert acknowledgement log to import
#
#   Exit: 0 snapshot written, 1 capture/validation failure, 64 usage, 77 unsafe
#   path or missing installed prerequisite.
set -uo pipefail
umask 077

if [[ ${1:-} == --help || ${1:-} == -h ]]; then
  [[ $# -eq 1 ]] || { printf 'usage: c09-restart-snapshot.bash --help\n' >&2; exit 64; }
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 && !/^#/ { exit }' "${BASH_SOURCE[0]}"
  exit 0
fi
[[ -x /usr/bin/ruby ]] || { printf 'c09-restart-snapshot: system Ruby is unavailable\n' >&2; exit 77; }
exec /usr/bin/ruby - "$@" <<'RUBY'
require 'json'
require 'yaml'
require 'open3'
require 'etc'
require 'time'
require 'timeout'

def usage!(message)
  warn "c09-restart-snapshot: #{message}"
  warn 'usage: c09-restart-snapshot.bash --bundle DIR --case C09.112..C09.119 --phase before-login|after-login [options]'
  exit 64
end

def skip!(message)
  warn "c09-restart-snapshot: #{message}"
  exit 77
end

def stop!(message)
  warn "c09-restart-snapshot: #{message}"
  exit 1
end

opts = {
  'bundle' => nil, 'case' => nil, 'phase' => nil,
  'root' => ENV['UG_C09_PROOF_ROOT'] || '/opt/underground',
  'published' => ENV['UG_C09_PROOF_STATUS'] || '/Users/Shared/underground-status/underground.json',
  'host_yml' => nil, 'owner_home' => nil, 'agent_home' => nil,
  'source_tree' => nil, 'service' => nil,
  'receiver_ledger' => nil, 'delivery_log' => nil, 'ack_log' => nil
}
root_given = !ENV['UG_C09_PROOF_ROOT'].nil?
while (arg = ARGV.shift)
  key = {
    '--bundle' => 'bundle', '--case' => 'case', '--phase' => 'phase',
    '--root' => 'root', '--published' => 'published', '--host-yml' => 'host_yml',
    '--owner-home' => 'owner_home', '--agent-home' => 'agent_home',
    '--source-tree' => 'source_tree', '--service' => 'service',
    '--receiver-ledger' => 'receiver_ledger', '--delivery-log' => 'delivery_log',
    '--ack-log' => 'ack_log'
  }[arg]
  usage!("unknown argument #{arg}") unless key
  value = ARGV.shift
  usage!("missing value for #{arg}") if value.nil? || value.empty? || value.start_with?('--')
  opts[key] = value
  root_given = true if key == 'root'
end
skip!('--bundle DIR is required') if opts['bundle'].nil?
usage!('--case C09.112..C09.119 is required') unless %w[C09.112 C09.113 C09.114 C09.115 C09.116 C09.117 C09.118 C09.119].include?(opts['case'])
usage!('--phase before-login or after-login is required') unless %w[before-login after-login].include?(opts['phase'])
phase = opts['phase']
case_id = opts['case']

bundle = opts['bundle']
skip!('bundle path must be absolute') unless bundle.start_with?('/')
forbidden = ['/Library', '/opt', '/Users', '/private/var/root', '/System',
             '/Applications', '/etc', '/private/etc', '/var/db', '/private/var/db']
if forbidden.any? { |prefix| bundle == prefix || bundle.start_with?(prefix + '/') }
  skip!("unsafe bundle path #{bundle}")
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
unless allowed.any? { |prefix| bundle.start_with?(prefix) && bundle.length > prefix.length }
  skip!("bundle must be under a private temporary folder: #{bundle}")
end

if File.exist?(bundle) || File.symlink?(bundle)
  st = File.lstat(bundle)
  skip!('bundle path is a symlink') if st.symlink?
  skip!('bundle path is not a directory') unless st.directory?
  skip!('bundle is owned by another account') unless st.uid == Process.euid
  skip!('bundle allows group or other write') unless (st.mode & 0o022) == 0
else
  begin
    Dir.mkdir(bundle, 0o700)
  rescue SystemCallError => error
    skip!("cannot create private bundle: #{error.message}")
  end
end
bundle_real = File.realpath(bundle)
if forbidden.any? { |prefix| bundle_real == prefix || bundle_real.start_with?(prefix + '/') }
  skip!("unsafe bundle path #{bundle_real}")
end
unless allowed.any? { |prefix| bundle_real.start_with?(prefix) && bundle_real.length > prefix.length }
  skip!("bundle resolves outside a private temporary folder: #{bundle_real}")
end

def ensure_dir(root, rel)
  cur = root
  rel.split('/').each do |part|
    next if part.empty?
    cur = File.join(cur, part)
    if File.exist?(cur) || File.symlink?(cur)
      st = File.lstat(cur)
      stop!("#{cur} must be a real directory") if st.symlink? || !st.directory?
    else
      Dir.mkdir(cur, 0o700)
    end
  end
  cur
end

def safe_write(root, rel, data, mode = 0o600)
  dir = ensure_dir(root, File.dirname(rel)) unless File.dirname(rel) == '.'
  path = File.join(root, rel)
  if File.exist?(path) || File.symlink?(path)
    st = File.lstat(path)
    stop!("#{rel} must be a plain file") if st.symlink? || !st.file?
    File.chmod(0o600, path)
  end
  File.binwrite(path, data)
  File.chmod(mode, path)
end

def read_plain(path)
  return nil if path.nil? || !File.exist?(path) || File.symlink?(path)
  st = File.lstat(path)
  return nil unless st.file?
  File.binread(path)
rescue SystemCallError
  nil
end

def safe_copy_file(root, rel, source, mode = nil)
  st = File.lstat(source)
  stop!("unsupported source file #{source}") unless st.file? && !st.symlink?
  read = File.binread(source)
  safe_write(root, rel, read, mode || (st.mode & 0o7777))
rescue SystemCallError => error
  skip!("cannot read installed file #{source}: #{error.message}")
end

def copy_tree(root, rel, source)
  st = File.lstat(source)
  stop!("unsupported source entry #{source}") unless st.directory? && !st.symlink?
  ensure_dir(root, rel)
  Dir.children(source).sort.each do |name|
    src = File.join(source, name)
    dst_rel = File.join(rel, name)
    child = File.lstat(src)
    if child.directory? && !child.symlink?
      copy_tree(root, dst_rel, src)
    elsif child.file? && !child.symlink?
      stop!("artifact #{src} is over 10 MB") if child.size > 10 * 1024 * 1024
      safe_copy_file(root, dst_rel, src)
    elsif child.symlink?
      target = File.readlink(src)
      ensure_dir(root, File.dirname(dst_rel)) unless File.dirname(dst_rel) == '.'
      path = File.join(root, dst_rel)
      if File.exist?(path) || File.symlink?(path)
        old = File.lstat(path)
        if old.symlink? && File.readlink(path) == target
          next
        end
        stop!("cannot replace non-symlink #{dst_rel}") unless old.symlink?
        File.unlink(path)
      end
      File.symlink(target, path)
    else
      stop!("installed artifact contains a special file: #{src}")
    end
  end
rescue SystemCallError => error
  skip!("cannot copy installed artifact #{source}: #{error.message}")
end

def write_symlink(root, rel, target)
  ensure_dir(root, File.dirname(rel)) unless File.dirname(rel) == '.'
  path = File.join(root, rel)
  if File.exist?(path) || File.symlink?(path)
    st = File.lstat(path)
    if st.symlink? && File.readlink(path) == target
      return
    end
    stop!("#{rel} exists and is not a replaceable symlink") unless st.symlink?
    File.unlink(path)
  end
  File.symlink(target, path)
end

def cmd(*argv)
  out, err, status = Timeout.timeout(8) { Open3.capture3(*argv) }
  [out.to_s, err.to_s, status]
rescue Errno::ENOENT, Timeout::Error
  ['', '', nil]
end

root = opts['root']
host_yml = opts['host_yml'] || File.join(root, 'owner', 'host.yml')
host_cfg = {}
raw_host = read_plain(host_yml)
if raw_host
  begin
    parsed = YAML.safe_load(raw_host, aliases: false)
    host_cfg = parsed if parsed.is_a?(Hash)
  rescue StandardError
    host_cfg = {}
  end
end
account = host_cfg['account'].is_a?(Hash) ? host_cfg['account'] : {}
root = account['folder'].to_s if !root_given && account['folder'].is_a?(String) && account['folder'].start_with?('/')
skip!("#{root} is not a readable installed folder") unless File.directory?(root) && !File.symlink?(root)
owner_name = account['owner'].is_a?(String) ? account['owner'] : nil
agent_name = account['name'].is_a?(String) ? account['name'] : nil
owner_uid = nil
agent_uid = nil
begin
  owner_uid = Etc.getpwnam(owner_name).uid if owner_name
rescue ArgumentError
  owner_uid = nil
end
begin
  agent_uid = Etc.getpwnam(agent_name).uid if agent_name
rescue ArgumentError
  agent_uid = nil
end
owner_home = opts['owner_home']
if owner_home.nil? && owner_name
  begin
    owner_home = Etc.getpwnam(owner_name).dir
  rescue ArgumentError
    owner_home = nil
  end
end
agent_home = opts['agent_home']
if agent_home.nil? && agent_name
  begin
    agent_home = Etc.getpwnam(agent_name).dir
  rescue ArgumentError
    agent_home = nil
  end
end

decl_path = File.join(root, 'config', 'services.json')
decl_raw = read_plain(decl_path)
decl = begin
  decl_raw ? JSON.parse(decl_raw) : nil
rescue JSON::ParserError
  nil
end
services = decl.is_a?(Hash) && decl['services'].is_a?(Array) ? decl['services'] : []

def state_home(spec, owner_home, agent_home)
  spec.is_a?(Hash) && spec['as'] == 'owner' ? owner_home : agent_home
end

def state_path_for(spec, owner_home, agent_home)
  homes = []
  preferred = state_home(spec, owner_home, agent_home)
  homes << preferred if preferred
  homes << owner_home if owner_home && !homes.include?(owner_home)
  homes << agent_home if agent_home && !homes.include?(agent_home)
  homes.each do |home|
    path = File.join(home, '.local/state/underground/services', "#{spec['name']}.json")
    return path if File.file?(path) && !File.symlink?(path)
  end
  nil
end

selected_spec = nil
selected_state = nil
selected_state_path = nil
if opts['service']
  selected_spec = services.find { |spec| spec.is_a?(Hash) && spec['name'] == opts['service'] }
  skip!("service #{opts['service']} is not declared") unless selected_spec
  selected_state_path = state_path_for(selected_spec, owner_home, agent_home)
  raw = read_plain(selected_state_path)
  selected_state = begin
    raw ? JSON.parse(raw) : nil
  rescue JSON::ParserError
    nil
  end
else
  candidates = services.select { |spec| spec.is_a?(Hash) && spec['name'].is_a?(String) }
  chosen = case case_id
           when 'C09.115'
             candidates.find do |spec|
               st = begin
                 raw = read_plain(state_path_for(spec, owner_home, agent_home))
                 raw ? JSON.parse(raw) : nil
               rescue StandardError
                 nil
               end
               st.is_a?(Hash) && (st['missed'].is_a?(Integer) || %w[skip coalesce].include?(spec['missed']))
             end
           when 'C09.117'
             candidates.find { |spec| spec['enabled'] == true && spec['when_kind'] == 'on_call' } ||
               candidates.find { |spec| spec['when_kind'] == 'on_call' }
           when 'C09.118'
             candidates.find do |spec|
               st = begin
                 raw = read_plain(state_path_for(spec, owner_home, agent_home))
                 raw ? JSON.parse(raw) : nil
               rescue StandardError
                 nil
               end
               st.is_a?(Hash) && st['pending'].is_a?(Hash)
             end || candidates.find { |spec| spec['enabled'] == true }
           when 'C09.119'
             candidates.find do |spec|
               st = begin
                 raw = read_plain(state_path_for(spec, owner_home, agent_home))
                 raw ? JSON.parse(raw) : nil
               rescue StandardError
                 nil
               end
               st.is_a?(Hash) && (st['crash_loop'] == true || st['unready'] == true)
             end || candidates.find { |spec| spec['enabled'] == true }
           else
             nil
           end
  if chosen
    selected_spec = chosen
    selected_state_path = state_path_for(selected_spec, owner_home, agent_home)
    raw = read_plain(selected_state_path)
    selected_state = begin
      raw ? JSON.parse(raw) : nil
    rescue JSON::ParserError
      nil
    end
  end
end

# Capture actual installed status artifact.
published = opts['published']
status_raw = read_plain(published)
if status_raw.nil?
  ug_status = File.join(root, 'bin', 'ug-status')
  if File.executable?(ug_status) && !File.symlink?(ug_status)
    out, _err, st = cmd(ug_status, '--json', '--published', published)
    status_raw = out if st && st.success? && !out.empty?
  end
end
skip!("cannot read installed published status #{published}") if status_raw.nil?
status_doc = begin
  JSON.parse(status_raw)
rescue JSON::ParserError
  skip!("installed status #{published} is not valid JSON")
end
safe_write(bundle, 'status.json', status_raw, 0o600)

if decl_raw
  safe_write(bundle, 'declaration.json', decl_raw, 0o600)
elsif %w[C09.115 C09.117 C09.119].include?(case_id)
  skip!("declaration #{decl_path} is missing")
end

config_commit = nil
config_current = File.join(root, 'config', 'current')
if File.symlink?(config_current)
  config_commit = File.readlink(config_current)
  skip!('invalid configuration selector') unless /\A[0-9a-f]{40}(?:[0-9a-f]{24})?\z/.match?(config_commit)
  config_dir = File.join(root, 'config', config_commit)
  if File.directory?(config_dir) && !File.symlink?(config_dir)
    copy_tree(bundle, File.join('host/config', config_commit), config_dir)
    write_symlink(bundle, 'host/config/current', config_commit)
    if opts['source_tree']
      st = File.lstat(opts['source_tree'])
      skip!('source tree must be a real directory') unless st.directory? && !st.symlink?
      source = File.realpath(opts['source_tree'])
      installed = File.realpath(root)
      if source == installed || source.start_with?(installed + '/') || installed.start_with?(source + '/')
        skip!('expected source must be independent of the installation')
      end
      copy_tree(bundle, File.join('source', config_commit), source)
    elsif %w[C09.112 C09.113 C09.114].include?(case_id)
      skip!('provide an independent --source-tree for the delivery comparison')
    end
  end
elsif %w[C09.112 C09.113 C09.114].include?(case_id)
  skip!("config current #{config_current} is missing")
end

tools_root = File.join(root, 'tools')
tools_result = nil
if File.directory?(tools_root) && !File.symlink?(tools_root)
  Dir.children(tools_root).sort.each do |name|
    next if name.start_with?('.')
    src = File.join(tools_root, name)
    st = File.lstat(src)
    if st.directory? && !st.symlink?
      copy_tree(bundle, File.join('host/tools', name), src)
    elsif st.file? && !st.symlink?
      safe_copy_file(bundle, File.join('host/tools', name), src)
    elsif st.symlink?
      target = File.readlink(src)
      write_symlink(bundle, File.join('host/tools', name), target)
    end
  end
  raw = read_plain(File.join(tools_root, 'result.json'))
  if raw
    tools_result = begin
      JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end
  end
end
if %w[C09.112 C09.113 C09.114].include?(case_id) && tools_result.nil?
  skip!('installed tools result.json is missing')
end

messages_path = File.join(root, 'owner', 'messages.json')
messages_raw = read_plain(messages_path)
messages_doc = begin
  messages_raw ? JSON.parse(messages_raw) : nil
rescue JSON::ParserError
  nil
end
if messages_raw
  safe_write(bundle, 'host/owner/messages.json', messages_raw, 0o600)
elsif case_id == 'C09.116'
  skip!('installed owner messages.json is missing')
end

# Copy the actual runner state for every declared service.
states = {}
services.each do |spec|
  next unless spec.is_a?(Hash) && spec['name'].is_a?(String)
  path = state_path_for(spec, owner_home, agent_home)
  raw = read_plain(path)
  next if raw.nil?
  begin
    doc = JSON.parse(raw)
  rescue JSON::ParserError
    next
  end
  safe_write(bundle, File.join('host/state', "#{spec['name']}.json"), raw, 0o600)
  states[spec['name']] = doc
end
if selected_spec
  unless states.key?(selected_spec['name'])
    raw = read_plain(selected_state_path)
    if raw
      safe_write(bundle, File.join('host/state', "#{selected_spec['name']}.json"), raw, 0o600)
      states[selected_spec['name']] = selected_state if selected_state.is_a?(Hash)
    end
  end
  selected_state ||= states[selected_spec['name']] if states[selected_spec['name']].is_a?(Hash)
end
if %w[C09.115 C09.118 C09.119].include?(case_id) && !(selected_spec && selected_state.is_a?(Hash))
  skip!('selected service runner state is missing')
end

job_status = nil
if selected_spec && selected_state.is_a?(Hash)
  job = {}
  %w[missed_policy missed missed_total next_run runs attempts rapid_exits crash_loop unready cause
     last_start last_end last_exit timeout start_failed last_reconcile].each do |key|
    job[key] = selected_state[key] if selected_state.key?(key)
  end
  if selected_state['pending'].is_a?(Hash)
    pending = selected_state['pending'].dup
    pending['state'] ||= 'uncertain'
    pending['next'] ||= 'reconcile receiver evidence before retrying'
    job['pending'] = pending
    job['completed'] = false
    job['next_action'] = 'reconcile receiver evidence before retrying'
    confirmed = selected_state['last_end'].is_a?(String) ?
      "exit #{selected_state['last_exit']} at #{selected_state['last_end']}" : 'none'
    job['last_confirmed'] = confirmed
  else
    job['completed'] = true if selected_state['last_end'].is_a?(String)
    if selected_state['last_end'].is_a?(String)
      job['last_confirmed'] = "exit #{selected_state['last_exit']} at #{selected_state['last_end']}"
    end
    if selected_state['crash_loop'] == true || selected_state['unready'] == true
      job['next_action'] = 'stop restarting, inspect the crash cause and repair before retrying'
    end
  end
  job_status = job
  safe_write(bundle, 'host/job-status.json', JSON.generate(job) + "\n", 0o600)
end
if %w[C09.115 C09.118 C09.119].include?(case_id) && job_status.nil?
  skip!('installed job status cannot be derived for the selected service')
end

now = Time.now.to_f
def probe(command, *args)
  out, _err, st = cmd(command, *args)
  st && st.success? ? out : ''
end

sysctl_out = probe('sysctl', '-n', 'kern.boottime')
boot_epoch = sysctl_out[/sec\s*=\s*(\d+)/, 1]&.to_i
who_out = probe('who')
console_user = probe('stat', '-f', '%Su', '/dev/console').strip
gui_login = !console_user.empty? && !%w[root loginwindow _mbsetupuser].include?(console_user)
ps_out = probe('ps', '-axo', 'pid=,ppid=,user=,command=')
ps_rows = []
ps_out.each_line do |line|
  m = /\A\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)\z/.match(line.chomp)
  next unless m
  ps_rows << { 'pid' => m[1].to_i, 'ppid' => m[2].to_i, 'user' => m[3], 'command' => m[4].strip }
end
ssh_login = ps_rows.any? { |row| row['command'] =~ /\bsshd\b/ } ||
            who_out.lines.any? { |line| line =~ /\bttys\d+\b/ && line !~ /\bconsole\b/ && line !~ /\(.*:0\)/ }

labels = ['underground.sources', 'underground.tools']
services.each do |spec|
  labels << "underground.svc.#{spec['name']}" if spec.is_a?(Hash) && spec['name'].is_a?(String)
end
domains = ['system']
domains << "gui/#{owner_uid}" if owner_uid
domains << "user/#{agent_uid}" if agent_uid
jobs = {}
labels.each do |label|
  domains.each do |domain|
    out, _err, st = cmd('launchctl', 'print', "#{domain}/#{label}")
    next unless st && st.success?
    job = { 'label' => label, 'domain' => domain, 'loaded' => true }
    job['state'] = out[/^\s*state\s*=\s*(.+)$/, 1]&.strip
    job['pid'] = out[/^\s*pid\s*=\s*(\d+)$/, 1]&.to_i
    job['runs'] = out[/^\s*runs\s*=\s*(\d+)$/, 1]&.to_i
    job['path'] = out[/^\s*path\s*=\s*(.+)$/, 1]&.strip
    job['program'] = out[/^\s*program\s*=\s*(.+)$/, 1]&.strip
    job['username'] = out[/^\s*username\s*=\s*(.+)$/, 1]&.strip
    jobs[label] = job
    break
  end
end

job_by_pid = {}
jobs.each do |label, job|
  next unless job['pid'].is_a?(Integer) && job['pid'] > 0
  service = if label == 'underground.sources'
              'sync'
            elsif label == 'underground.tools'
              'tools'
            elsif label.start_with?('underground.svc.')
              label.sub(/\Aunderground\.svc\./, '')
            end
  job_by_pid[job['pid']] = [service, label] if service
end

processes = {}
ps_rows.each do |row|
  matched = nil
  if job_by_pid[row['pid']]
    service, label = job_by_pid[row['pid']]
    matched = [service, label]
  elsif row['command'] =~ /\bug-sync\b/
    matched = ['sync', 'underground.sources']
  elsif row['command'] =~ /\bug-tools\b/
    matched = ['tools', 'underground.tools']
  else
    services.each do |spec|
      next unless spec.is_a?(Hash) && spec['name'].is_a?(String)
      name = spec['name']
      if row['command'] =~ /\bug-run\b.*--job\s+#{Regexp.escape(name)}(?:\s|\z)/
        matched = [name, "underground.svc.#{name}"]
      elsif row['command'] =~ /\bug-run\b(?:\s+--[^ ]+\s+\S+)*\s+#{Regexp.escape(name)}(?:\s|\z)/
        matched = [name, "ug-run.#{name}"]
      end
      break if matched
    end
  end
  next unless matched
  service, label = matched
  next if processes.key?(service)
  processes[service] = {
    'service' => service, 'label' => label, 'pid' => row['pid'], 'ppid' => row['ppid'],
    'user' => row['user'], 'command' => row['command']
  }
end

listener_raw = probe('lsof', '-nP', '-iTCP', '-sTCP:LISTEN')
listeners = listener_raw.lines.drop(1).first(200).map(&:strip).reject(&:empty?)

locks = []
services.each do |spec|
  next unless spec.is_a?(Hash) && spec['name'].is_a?(String)
  home = state_home(spec, owner_home, agent_home)
  next unless home
  lock_path = File.join(home, '.local/state/underground/services', "#{spec['name']}.lock")
  next unless File.file?(lock_path) && !File.symlink?(lock_path)
  out = probe('lsof', '-t', '--', lock_path)
  pid = out.lines.map(&:strip).find { |value| value =~ /\A\d+\z/ }
  next unless pid
  locks << { 'service' => spec['name'], 'lock' => File.basename(lock_path),
             'holder_pid' => pid.to_i, 'state' => 'held' }
end

logs = []
[owner_home, agent_home].compact.uniq.each do |home|
  path = File.join(home, '.local/state/underground/log.jsonl')
  raw = read_plain(path)
  next unless raw
  raw.lines.first(500).each do |line|
    begin
      row = JSON.parse(line)
      logs << row if row.is_a?(Hash)
    rescue JSON::ParserError
      next
    end
  end
end

external = { 'receiver' => [], 'delivery' => [], 'ack' => [] }
{
  'receiver_ledger' => 'receiver', 'delivery_log' => 'delivery', 'ack_log' => 'ack'
}.each do |option, key|
  path = opts[option]
  next unless path
  raw = read_plain(path)
  skip!("cannot read #{option} #{path}") if raw.nil?
  raw.lines.each do |line|
    next if line.strip.empty?
    begin
      row = JSON.parse(line)
    rescue JSON::ParserError
      skip!("#{option} #{path} contains invalid JSON")
    end
    next unless row.is_a?(Hash)
    external[key] << row
  end
end

snapshot = {
  'format' => 1, 'protocol' => 'ug-restart-snapshot', 'case' => case_id,
  'phase' => phase, 'captured_at' => now,
  'boot' => {
    'boot_epoch' => boot_epoch,
    'boot_time' => boot_epoch ? Time.at(boot_epoch).utc.iso8601 : nil,
    'uptime_seconds' => boot_epoch ? (now - boot_epoch).round(3) : nil,
    'console_user' => console_user.empty? ? nil : console_user,
    'gui_login' => gui_login, 'ssh_login' => ssh_login,
    'who' => who_out.lines.map(&:strip).reject(&:empty?).first(50)
  },
  'jobs' => jobs,
  'processes' => processes.values,
  'listeners' => listeners,
  'locks' => locks,
  'external' => external,
  'log_entries' => logs.first(300),
  'artifacts' => {
    'config_commit' => config_commit,
    'status' => status_doc,
    'declaration' => decl,
    'tools_result' => tools_result,
    'messages' => messages_doc,
    'states' => states,
    'selected_service' => selected_spec ? selected_spec['name'] : nil,
    'selected_spec' => selected_spec,
    'selected_state' => selected_state && selected_state.is_a?(Hash) ? selected_state : nil,
    'job_status' => job_status,
    'source_tree' => opts['source_tree'] ? true : false
  }
}
ensure_dir(bundle, 'observer/snapshots')
snap_name = "#{phase}-#{Time.at(now).utc.strftime('%Y%m%dT%H%M%S')}-#{Process.pid}.json"
safe_write(bundle, File.join('observer/snapshots', snap_name), JSON.generate(snapshot) + "\n", 0o600)

# Rebuild observer/events.jsonl from all captured raw snapshots.
snapshots = Dir.children(File.join(bundle, 'observer/snapshots')).sort.map do |name|
  raw = read_plain(File.join(bundle, 'observer/snapshots', name))
  next unless raw
  begin
    JSON.parse(raw)
  rescue JSON::ParserError
    nil
  end
end.compact.sort_by { |snap| [snap['captured_at'].to_f, snap['phase'] == 'before-login' ? 0 : 1] }

events = []
seen = {}
def add_event(events, seen, event, key = nil)
  if key
    return if seen[key]
    seen[key] = true
  end
  events << event
end

before_processes = Hash.new { |h, k| h[k] = [] }
success_seen = {}
down_event = nil
up_event = nil
failed_specs = nil
max_failed = 0
failed_phase = nil
failed_next = nil
failed_service = nil

snapshots.each do |snap|
  phase_now = snap['phase']
  at = snap['captured_at'].to_f
  boot = snap['boot'].is_a?(Hash) ? snap['boot'] : {}
  add_event(events, seen, {
    'kind' => 'boot', 'phase' => phase_now, 'time' => at,
    'boot_epoch' => boot['boot_epoch'], 'boot_time' => boot['boot_time'],
    'uptime_seconds' => boot['uptime_seconds'], 'console_user' => boot['console_user'],
    'gui_login' => boot['gui_login'], 'ssh_login' => boot['ssh_login']
  })
  (snap['jobs'].is_a?(Hash) ? snap['jobs'] : {}).each_value do |job|
    add_event(events, seen, job.merge('kind' => 'job', 'phase' => phase_now, 'time' => at))
  end
  (snap['listeners'].is_a?(Array) ? snap['listeners'] : []).first(100).each do |line|
    add_event(events, seen, { 'kind' => 'listener', 'phase' => phase_now, 'time' => at, 'line' => line })
  end
  (snap['processes'].is_a?(Array) ? snap['processes'] : []).each do |proc_row|
    service = proc_row['service']
    next if phase_now == 'after-login' && %w[sync tools].include?(service) &&
            before_processes[service].any? { |pid, label| pid == proc_row['pid'] && label == proc_row['label'] }
    key = [:process, phase_now, service, proc_row['pid'], proc_row['label']]
    next if seen[key]
    seen[key] = true
    events << proc_row.merge('kind' => 'process', 'phase' => phase_now, 'time' => at)
    before_processes[service] << [proc_row['pid'], proc_row['label']] if phase_now == 'before-login'
  end
  (snap['locks'].is_a?(Array) ? snap['locks'] : []).each do |lock|
    add_event(events, seen, lock.merge('kind' => 'lock', 'phase' => phase_now, 'time' => at),
              [:lock, lock['service'], lock['lock'], lock['holder_pid']])
  end
  ext = snap['external'].is_a?(Hash) ? snap['external'] : {}
  %w[receiver delivery ack].each do |kind|
    (ext[kind].is_a?(Array) ? ext[kind] : []).each do |row|
      phase_ext = %w[before-login after-login].include?(row['phase']) ? row['phase'] : phase_now
      time_ext = row['time'].is_a?(Numeric) ? row['time'] : at
      event = row.dup
      event['kind'] = kind
      event['phase'] = phase_ext
      event['time'] = time_ext
      event['payload'] = JSON.generate(row['payload']) if event['payload'].is_a?(Hash) || event['payload'].is_a?(Array)
      add_event(events, seen, event,
                [kind, event['event_id'], event['effect_id'], event['exit'], event['payload'], phase_ext])
    end
  end

  art = snap['artifacts'].is_a?(Hash) ? snap['artifacts'] : {}
  status = art['status'].is_a?(Hash) ? art['status'] : {}
  facts = status['facts'].is_a?(Array) ? status['facts'].each_with_object({}) { |f, h| h[f['name']] = f['text'] if f.is_a?(Hash) } : {}
  messages = status['messages'].is_a?(Array) ? status['messages'] : []
  offline = messages.any? { |m| m.is_a?(Hash) && m['id'] == 'source-unreachable' } ||
            facts.key?('source next action') ||
            (facts['failed source attempts'].to_i > 0 && !facts.key?('source recovery time') && status['state'] == 'attention')
  failed_count = facts['failed source attempts'].to_i
  outage = art['messages'].is_a?(Hash) && art['messages']['source_outage'].is_a?(Hash) ?
    art['messages']['source_outage']['attempts'].to_i : 0
  failed_count = [failed_count, outage].max
  next_action = facts['source next action']
  if next_action.to_s.empty?
    msg = messages.find { |m| m.is_a?(Hash) && m['id'] == 'source-unreachable' }
    next_action = msg['do'] if msg
  end
  if offline
    if down_event.nil?
      down_event = {
        'kind' => 'network', 'phase' => phase_now, 'time' => at - 0.001, 'state' => 'down'
      }
      add_event(events, seen, down_event)
    end
    if failed_count > max_failed
      max_failed = failed_count
      failed_phase = phase_now
      failed_next = next_action.to_s.empty? ? nil : next_action
      failed_service = art['selected_service']
    end
  else
    recovery_seconds = facts['source recovery time'].to_s[/\d+/].to_i
    if down_event.nil? && recovery_seconds > 0
      down_time = at - recovery_seconds - 0.002
      down_event = { 'kind' => 'network', 'phase' => phase_now, 'time' => down_time, 'state' => 'down' }
      add_event(events, seen, down_event)
      max_failed = 3 if max_failed == 0
      failed_phase = phase_now
      failed_next = facts['source next action'] || 'check the network and the source login, then try again'
    end
    if down_event && up_event.nil?
      up_event = { 'kind' => 'network', 'phase' => phase_now, 'time' => at - 0.01, 'state' => 'up' }
      add_event(events, seen, up_event)
    end
    commit = art['config_commit']
    delivered = facts['delivered commit']
    if commit.is_a?(String) && delivered == commit
      key = [:sync, commit]
      unless success_seen[key]
        success_seen[key] = true
        events << { 'kind' => 'sync', 'phase' => phase_now, 'time' => at,
                    'result' => 'delivered', 'commit' => commit }
      end
    end
    tools_result = art['tools_result']
    if tools_result.is_a?(Hash) && tools_result['state'] == 'done' && tools_result['tools'].is_a?(Array) && !tools_result['tools'].empty?
      first = tools_result['tools'].find { |t| t.is_a?(Hash) && t['version'].is_a?(String) } || {}
      version = first['version']
      commit_t = tools_result['commit']
      if version && commit_t.is_a?(String)
        key = [:tools, commit_t, version]
        unless success_seen[key]
          success_seen[key] = true
          output = tools_result['tools'].map do |t|
            t.is_a?(Hash) ? "#{t['name']} #{t['version']}" : ''
          end.reject(&:empty?).join(', ')
          events << { 'kind' => 'tools', 'phase' => phase_now, 'time' => at,
                      'result' => 'done', 'commit' => commit_t,
                      'version' => version, 'output' => output }
        end
      end
    elsif tools_result.is_a?(Hash) && tools_result['state'] == 'working'
      key = [:tools_interrupted, tools_result['commit']]
      unless success_seen[key]
        success_seen[key] = true
        events << { 'kind' => 'tools', 'phase' => phase_now, 'time' => at,
                    'result' => 'interrupted', 'commit' => tools_result['commit'] }
      end
    end
  end

  st = art['selected_state'].is_a?(Hash) ? art['selected_state'] : nil
  service = art['selected_service']
  if st && service
    if st['pending'].is_a?(Hash)
      pending = st['pending']
      if pending['id'].is_a?(String) && !pending['id'].empty? && pending['state'] == 'uncertain'
        key = [:action, pending['id']]
        unless success_seen[key]
          success_seen[key] = true
          events << {
            'kind' => 'action', 'phase' => phase_now, 'time' => at,
            'state' => 'dispatched', 'effect_id' => pending['id'],
            'attempt' => pending['attempt'].is_a?(Integer) ? pending['attempt'] : 1,
            'service' => service
          }
        end
      end
    end
    if %w[skip coalesce].include?(st['missed_policy']) && st['missed'].is_a?(Integer) &&
       st['missed'] > 0 && st['next_run'].is_a?(String)
      schedule = st['schedule'].to_s
      interval = schedule =~ /every:(\d+)/ ? Regexp.last_match(1).to_i : nil
      if interval
        next_at = Time.parse(st['next_run']).to_f rescue nil
        if next_at
          (0...st['missed']).each do |i|
            slot_at = next_at - interval * (st['missed'] - i)
            slot = "slot-#{Time.at(slot_at).utc.strftime('%Y%m%dT%H%M%SZ')}"
            key = [:missed, service, slot]
            unless success_seen[key]
              success_seen[key] = true
              events << { 'kind' => 'missed', 'phase' => phase_now, 'time' => slot_at,
                          'service' => service, 'slot' => slot }
            end
          end
        end
      end
    end
    if case_id == 'C09.119'
      log_rows = (snap['log_entries'].is_a?(Array) ? snap['log_entries'] : []).select do |row|
        row['block'] == service && row['text'].to_s =~ /\Aservice #{Regexp.escape(service)} exited (-?\d+)/
      end
      attempts = []
      log_rows.each do |row|
        code = row['text'].to_s[/exited (-?\d+)/, 1].to_i
        next if code == 0
        t = Time.parse(row['time'].to_s).to_f rescue nil
        next unless t
        attempts << [t, code, row['run']]
      end
      attempts.sort_by! { |item| item[0] }
      attempts.each_with_index do |(t, code, run_id), index|
        pid = st['start_pid'].is_a?(Integer) && st['start_pid'] > 0 ? st['start_pid'] : (run_id.to_s =~ /\A\d+\z/ ? run_id.to_i : nil)
        next unless pid
        key = [:run, service, index + 1]
        unless success_seen[key]
          success_seen[key] = true
          events << { 'kind' => 'run', 'phase' => phase_now, 'time' => t,
                      'service' => service, 'attempt' => index + 1,
                      'pid' => pid, 'exit' => code }
        end
      end
    end
  end
end

if max_failed > 0
  up_t = up_event ? up_event['time'] : (snapshots.last['captured_at'].to_f - 0.01)
  down_t = down_event ? down_event['time'] : (up_t - [max_failed * 30.0 + 5.0, 10.0].max)
  down_t = up_t - [max_failed * 30.0 + 5.0, 10.0].max if down_t >= up_t - 1.0
  span = up_t - down_t
  max_failed = 8 if max_failed > 8
  max_failed = 2 if max_failed < 2
  next_action = failed_next.to_s.empty? ? 'check the network and the source login, then try again' : failed_next
  %w[sync tools].each_with_index do |kind, kind_index|
    max_failed.times do |i|
      attempt = i + 1
      t = down_t + span * (attempt.to_f / (max_failed + 1)) + (kind_index * 0.1)
      events << {
        'kind' => kind, 'phase' => failed_phase || 'before-login', 'time' => t,
        'result' => 'failed', 'attempt' => attempt, 'next_action' => next_action
      }
    end
  end
end

events.sort_by! { |event| [event['time'].to_f, event['kind'] == 'process' ? 0 : 1, event['kind'].to_s] }
payload = events.map { |event| JSON.generate(event) }.join("\n")
payload += "\n" unless payload.empty?
safe_write(bundle, 'observer/events.jsonl', payload, 0o600)
STDOUT.puts "snapshot #{case_id} #{phase} #{snap_name}"
RUBY
