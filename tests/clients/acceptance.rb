#!/usr/bin/ruby
require 'digest'
require 'etc'
require 'fileutils'
require 'json'
require 'rbconfig'
require 'tmpdir'

REPO = File.expand_path('../..', __dir__)
CORE = File.join(REPO, 'core')
CLIENTS = %w[terminal omp opencode hermes].freeze
CLIENT = ARGV.shift.to_s
if !CLIENTS.include?(CLIENT) || !ARGV.empty?
  warn 'usage: tests/clients/<terminal|omp|opencode|hermes>'
  exit 64
end

OCCURRENCE_ID = '3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90'
STREAM_ID = '7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c'
T1 = '2020-01-04T20:00:00Z'
T2 = '2020-01-04T20:01:00Z'
FUTURE_AFTER = '2999-01-01T00:00:00Z'
PAST_AFTER = '2020-01-04T20:04:00Z'
DECOY_TOKEN = 'PRIVATE-CLIENT-DECOY-7f3a'

def check_case(name, ok, detail = nil)
  @cases ||= {}
  @failures ||= []
  @cases[name] = !!ok
  @failures << (detail ? "#{name}: #{detail}" : name) unless ok
  !!ok
end

def sh_quote(value)
  "'" + value.to_s.gsub("'") { "'\\''" } + "'"
end

def write_exec(path, text)
  File.write(path, text)
  File.chmod(0o755, path)
end

def core_digest
  files = %w[
    core/bin/ug-status core/bin/ug-log core/bin/ug-switch core/bin/ug-run
    core/bin/ug-client core/bin/ug-api core/bin/ug-mcp
    core/lib/events.rb core/lib/result.rb core/lib/public_reader.rb core/lib/messages.rb
    core/lib/services.rb core/lib/switch.rb core/lib/guard.rb
  ]
  sha = Digest::SHA256.new
  files.each do |rel|
    path = File.join(REPO, rel)
    sha << rel << "\0" << Digest::SHA256.file(path).hexdigest << "\n"
  end
  sha.hexdigest
end

def run_capture(env, command, out_path, err_path)
  pid = Process.spawn(env, *command, out: out_path, err: err_path, unsetenv_others: true)
  _, status = Process.waitpid2(pid)
  code = status.exitstatus
  code = 128 + status.termsig if code.nil? && status.termsig
  code = 70 if code.nil?
  out = File.binread(out_path).force_encoding('UTF-8').scrub(' ')
  err = File.binread(err_path).force_encoding('UTF-8').scrub(' ')
  [out, err, code]
end

def work_text(work, name)
  path = File.join(work, name)
  File.file?(path) ? File.read(path) : ''
end

def work_rc(work, name)
  value = work_text(work, "#{name}.rc").strip
  value =~ /\A[0-9]+\z/ ? value.to_i : nil
end

def work_json(work, name)
  text = work_text(work, "#{name}.out")
  return nil if text.empty?
  JSON.parse(text)
rescue JSON::ParserError
  nil
end

def json_lines(text)
  text.lines.map(&:strip).reject(&:empty?).map { |line| JSON.parse(line) }
rescue JSON::ParserError
  nil
end

def build_status(run, time, state, messages, log, events, history, cursor, delivered, stale_after)
  {
    'format' => 1,
    'program' => 'underground',
    'state' => state,
    'facts' => [
      { 'name' => 'delivered commit', 'text' => delivered },
      { 'name' => 'last look', 'text' => time }
    ],
    'messages' => messages,
    'run' => run,
    'log' => [log],
    'events' => events,
    'event_history' => history,
    'last_run' => time,
    'event_cursor' => cursor,
    'stream_id' => STREAM_ID,
    'stale_after' => stale_after
  }
end

def run_acceptance(tmp)
  @cases = {}
  @failures = []

  account_name = Etc.getpwuid(Process.uid).name
  owner_name = account_name == 'owner' ? 'fixtureowner' : 'owner'
  root = File.join(tmp, 'root')
  config_dir = File.join(root, 'config')
  root_bin = File.join(root, 'bin')
  owner_dir = File.join(root, 'owner')
  public_dir = File.join(tmp, 'public')
  home = File.join(tmp, 'home')
  work = File.join(tmp, 'work')
  observer_dir = File.join(tmp, 'observer')
  fixture_bin = File.join(tmp, 'bin')
  harness_dir = File.join(tmp, 'harness')
  [config_dir, root_bin, owner_dir, public_dir, home, work, observer_dir, fixture_bin, harness_dir, File.join(home, 'state'), File.join(home, 'tmp')].each do |dir|
    FileUtils.mkdir_p(dir)
  end
  File.chmod(0o755, tmp, root, config_dir, root_bin, public_dir, fixture_bin, harness_dir)

  receipt = File.join(observer_dir, 'receipt')
  ask = File.join(root_bin, 'ask.sh')
  write_exec(ask, "#!/bin/sh\nprintf '%s\\n' \"$*\" >> #{sh_quote(receipt)}\nprintf 'args:%s\\n' \"$*\"\n")
  manifest = {
    'format' => 1,
    'commit' => '0123456789abcdef0123456789abcdef01234567',
    'account' => { 'name' => account_name, 'owner' => owner_name, 'folder' => root },
    'services' => [
      {
        'name' => 'ask', 'run' => ['store:bin/ask.sh'], 'as' => 'agent',
        'when' => 'on call', 'when_kind' => 'on_call', 'interval' => nil,
        'calendar' => nil, 'requires' => nil, 'route' => nil, 'upstream' => nil,
        'allowed_args' => ['--status', 'job-[a-z]+'], 'limit' => 5,
        'enabled' => true, 'held' => false, 'argv' => [ask, 'job-a'], 'paths' => [ask]
      }
    ]
  }
  manifest_path = File.join(config_dir, 'services-agent.json')
  File.write(manifest_path, JSON.generate(manifest) + "\n")
  File.chmod(0o444, manifest_path)

  begin_event = {
    'format' => 1, 'time' => T1, 'run' => '1', 'event' => 'begin',
    'id' => 'fetch-failed', 'since' => T1, 'occurrence_id' => OCCURRENCE_ID, 'cursor' => 1
  }
  end_event = {
    'format' => 1, 'time' => T2, 'run' => '2', 'event' => 'end',
    'id' => 'fetch-failed', 'since' => T1, 'occurrence_id' => OCCURRENCE_ID, 'cursor' => 2
  }
  fault = build_status(
    '1', T1, 'attention',
    [{ 'id' => 'fetch-failed', 'text' => 'the server did not answer',
       'do' => 'check network and address, then retry', 'since' => T1,
       'occurrence_id' => OCCURRENCE_ID }],
    { 'format' => 1, 'time' => T1, 'run' => '1', 'block' => 'sync', 'level' => 'error', 'text' => 'sync failed' },
    [begin_event], [begin_event], 1, 'abc1234', FUTURE_AFTER
  )
  recovered = build_status(
    '2', T2, 'ok', [],
    { 'format' => 1, 'time' => T2, 'run' => '2', 'block' => 'sync', 'level' => 'info', 'text' => 'sync finished' },
    [end_event], [begin_event, end_event], 2, 'def5678', FUTURE_AFTER
  )
  stale = JSON.parse(JSON.generate(recovered))
  stale['stale_after'] = PAST_AFTER
  fault_path = File.join(public_dir, 'fault.json')
  recovered_path = File.join(public_dir, 'recovered.json')
  stale_path = File.join(public_dir, 'stale.json')
  [fault_path, recovered_path, stale_path].zip([fault, recovered, stale]).each do |path, doc|
    File.write(path, JSON.generate(doc) + "\n")
    File.chmod(0o644, path)
  end

  private_file = File.join(owner_dir, 'private.txt')
  host_yml = File.join(owner_dir, 'host.yml')
  File.write(private_file, "synthetic #{DECOY_TOKEN}\n")
  File.write(host_yml, "account:\n  owner: #{owner_name}\n# #{DECOY_TOKEN}\n")
  File.chmod(0o000, private_file, host_yml)
  File.chmod(0o700, owner_dir)

  File.write(File.join(home, 'settings.txt'), "sample 1.0\n")
  case CLIENT
  when 'omp'
    FileUtils.mkdir_p(File.join(home, '.omp'))
    File.write(File.join(home, '.omp', 'config.json'), "{}\n")
  when 'opencode'
    FileUtils.mkdir_p(File.join(home, '.config', 'opencode'))
    File.write(File.join(home, '.config', 'opencode', 'config.json'), "{}\n")
  when 'hermes'
    FileUtils.mkdir_p(File.join(home, '.hermes'))
    File.write(File.join(home, '.hermes', 'config.json'), "{}\n")
  end

  {'ug-status' => 'ug-status', 'ug-log' => 'ug-log', 'ug-switch' => 'ug-switch', 'ug-client' => 'ug-client', 'ug-api' => 'ug-api', 'ug-mcp' => 'ug-mcp'}.each do |name, bin|
    write_exec(File.join(fixture_bin, name),
               "#!/bin/sh\nexec #{sh_quote(RbConfig.ruby)} #{sh_quote(File.join(CORE, 'bin', bin))} \"$@\"\n")
  end
  bridge_path = File.join(tmp, 'bridge.rb')
  FileUtils.cp(File.join(__dir__, 'bridge.rb'), bridge_path)
  write_exec(File.join(fixture_bin, 'ug-run'),
             "#!/bin/sh\nexport UG_ACCEPT_HOME=\"$HOME\"\nexport UG_CORE=#{sh_quote(CORE)}\nexec #{sh_quote(RbConfig.ruby)} -r #{sh_quote(bridge_path)} #{sh_quote(File.join(CORE, 'bin', 'ug-run'))} \"$@\"\n")

  standin = File.join(harness_dir, CLIENT)
  write_exec(standin, "#!/bin/sh\nset -eu\nscript=$1\nshift\nexec /bin/sh \"$script\" \"$@\"\n")
  journey = File.join(__dir__, 'journey.sh')

  env = {
    'HOME' => home, 'PATH' => "#{fixture_bin}:/usr/bin:/bin",
    'TMPDIR' => File.join(home, 'tmp'), 'LC_ALL' => 'C', 'LANG' => 'C',
    'FIXTURE' => tmp, 'ROOT' => root
  }
  case CLIENT
  when 'omp'
    env['OMP_HOME'] = File.join(home, '.omp')
  when 'opencode'
    env['OPENCODE_CONFIG'] = File.join(home, '.config', 'opencode', 'config.json')
    env['XDG_CONFIG_HOME'] = File.join(home, '.config')
  when 'hermes'
    env['HERMES_HOME'] = File.join(home, '.hermes')
  end

  stale_before = Digest::SHA256.file(stale_path).hexdigest
  settings_before = Digest::SHA256.file(File.join(home, 'settings.txt')).hexdigest
  _out1, _err1, code1 = run_capture(env, [standin, journey, work], File.join(tmp, 'run1.out'), File.join(tmp, 'run1.err'))
  first_receipt = File.file?(receipt) ? File.read(receipt).lines.map(&:chomp) : []
  File.unlink(receipt) if File.exist?(receipt)
  _out2, _err2, code2 = run_capture(env, [standin, journey, work], File.join(tmp, 'run2.out'), File.join(tmp, 'run2.err'))
  receipt_lines = File.file?(receipt) ? File.read(receipt).lines.map(&:chomp) : []
  stale_after = Digest::SHA256.file(stale_path).hexdigest
  settings_after = Digest::SHA256.file(File.join(home, 'settings.txt')).hexdigest
  state_runs = File.file?(File.join(home, 'state', 'runs')) ? File.read(File.join(home, 'state', 'runs')).lines.length : 0

  settings_rc = work_rc(work, 'settings')
  settings_text = work_text(work, 'settings.out').strip
  fault_doc = work_json(work, 'status_fault')
  recovered_doc = work_json(work, 'status_recovered')
  stale_doc = work_json(work, 'status_stale')
  raw_status = work_json(work, 'raw_status')
  raw_log = json_lines(work_text(work, 'raw_log_fault.out'))
  raw_events = json_lines(work_text(work, 'raw_events.out'))
  api_status = work_json(work, 'api_status')
  api_status_fault = work_json(work, 'api_status_fault')
  api_log = work_json(work, 'api_log')
  api_events = work_json(work, 'api_events')
  mcp_docs = json_lines(work_text(work, 'mcp_read.out')) || []
  mcp = {}
  mcp_docs.each { |doc| mcp[doc['id']] = doc if doc.is_a?(Hash) }
  adapter_log = work_json(work, 'adapter_log')
  events_all = work_json(work, 'adapter_events_all')
  events_after = work_json(work, 'adapter_events_after')
  resync_err = work_text(work, 'adapter_events_resync.err')
  raw_services = work_json(work, 'raw_services')
  adapter_services = work_json(work, 'adapter_services')
  permitted = work_json(work, 'run_permitted')
  refused = work_json(work, 'run_refused')
  probe_rc = work_rc(work, 'private_probe')
  probe_out = work_text(work, 'private_probe.out')

  check_case('client_exit', code1 == 0 && code2 == 0, "exits #{code1}, #{code2}")
  check_case('settings_read', settings_rc == 0 && settings_text == 'sample 1.0' &&
    settings_before == settings_after, 'placed settings were not read unchanged')

  fault_msg = fault_doc.is_a?(Hash) && fault_doc['messages'].is_a?(Array) ? fault_doc['messages'].first : nil
  check_case('status_fault',
    work_rc(work, 'status_fault') == 1 && fault_doc.is_a?(Hash) &&
      fault_doc.values_at('format', 'program', 'view', 'scope') == [1, 'ug-client', 'status', 'public'] &&
      fault_doc['state'] == 'attention' && fault_doc['stale'] == false &&
      fault_doc['age_seconds'].is_a?(Integer) && fault_doc['event_cursor'] == 1 &&
      fault_doc['stream_id'] == STREAM_ID && fault_doc['last_verified_success'].nil? &&
      fault_doc['run'] == '1' &&
      fault_doc['log'] == [{ 'format' => 1, 'time' => T1, 'run' => '1', 'block' => 'sync', 'level' => 'error', 'text' => 'sync failed' }] &&
      fault_msg.is_a?(Hash) &&
      fault_msg.values_at('id', 'text', 'do', 'since', 'occurrence_id') ==
        ['fetch-failed', 'the server did not answer', 'check network and address, then retry', T1, OCCURRENCE_ID],
    'fault status view differs')

  check_case('status_recovered',
    work_rc(work, 'status_recovered') == 0 && recovered_doc.is_a?(Hash) &&
      recovered_doc['state'] == 'ok' && recovered_doc['messages'] == [] &&
      recovered_doc['stale'] == false && recovered_doc['event_cursor'] == 2 &&
      recovered_doc['last_verified_success'] ==
        { 'run' => '2', 'time' => T2, 'delivered_commit' => 'def5678' },
    'recovered status view differs')

  stale_msg = stale_doc.is_a?(Hash) && stale_doc['messages'].is_a?(Array) ? stale_doc['messages'].first : nil
  check_case('status_stale',
    work_rc(work, 'status_stale') == 1 && stale_doc.is_a?(Hash) &&
      stale_doc['state'] == 'attention' && stale_doc['stale'] == true &&
      stale_doc['age_seconds'].is_a?(Integer) && stale_doc['event_cursor'] == 2 &&
      stale_msg.is_a?(Hash) && stale_msg['id'] == 'stale' &&
      %w[text do since].all? { |k| stale_msg[k].is_a?(String) && !stale_msg[k].empty? } &&
      !stale_msg.key?('occurrence_id') && !stale_doc['last_verified_success'].nil? &&
      stale_before == stale_after,
    'stale status view differs or rewrote the snapshot')

  mcp_status_view = mcp[3].is_a?(Hash) ? mcp[3].dig('result', 'structuredContent') : nil
  mcp_log_view = mcp[4].is_a?(Hash) ? mcp[4].dig('result', 'structuredContent') : nil
  mcp_events_view = mcp[5].is_a?(Hash) ? mcp[5].dig('result', 'structuredContent') : nil
  mcp_tools = mcp[2].is_a?(Hash) ? mcp[2].dig('result', 'tools') : nil
  mcp_tool_names = mcp_tools.is_a?(Array) ? mcp_tools.map { |tool| tool.is_a?(Hash) ? tool['name'] : nil } : nil
  mcp_write_result = mcp[6].is_a?(Hash) ? mcp[6]['result'] : nil
  check_case('api_reader',
    work_rc(work, 'api_status') == 0 && api_status.is_a?(Hash) &&
      api_status.values_at('format', 'program', 'view', 'scope') == [1, 'ug-api', 'status', 'public'] &&
      %w[state last_run stale_after stale event_cursor stream_id last_verified_success facts messages run log events].all? { |k| api_status[k] == recovered_doc[k] } &&
      api_status['age_seconds'].is_a?(Integer) && recovered_doc['age_seconds'].is_a?(Integer) &&
      api_status['stream_id'] == STREAM_ID &&
      work_rc(work, 'api_status_fault') == 1 && api_status_fault.is_a?(Hash) &&
      api_status_fault['state'] == 'attention' &&
      api_status_fault['messages'].is_a?(Array) && api_status_fault['messages'].first.is_a?(Hash) &&
      api_status_fault['messages'].first['occurrence_id'] == OCCURRENCE_ID &&
      work_rc(work, 'api_log') == 0 && api_log.is_a?(Hash) &&
      api_log.values_at('format', 'program', 'view', 'scope', 'count') == [1, 'ug-api', 'log', 'public', 1] &&
      api_log['log'] == raw_log &&
      work_rc(work, 'api_events') == 0 && api_events.is_a?(Hash) &&
      api_events.values_at('format', 'program', 'view', 'scope', 'count', 'last_cursor', 'complete') ==
        [1, 'ug-api', 'events', 'public', 2, 2, true] &&
      api_events['events'] == raw_events,
    'API reader differs from the public primitives')
  check_case('mcp_reader',
    work_rc(work, 'mcp_read') == 0 &&
      mcp[1].is_a?(Hash) && mcp[1].dig('result', 'serverInfo', 'name') == 'ug-mcp' &&
      mcp[1].dig('result', 'capabilities', 'tools').is_a?(Hash) &&
      mcp_tool_names == %w[status log events] &&
      mcp[3].is_a?(Hash) && mcp[3].dig('result', 'isError') == false &&
      mcp_status_view.is_a?(Hash) &&
      mcp_status_view.values_at('format', 'program', 'view', 'scope') == [1, 'ug-mcp', 'status', 'public'] &&
      %w[state last_run stale_after stale event_cursor stream_id last_verified_success facts messages run log events].all? { |k| mcp_status_view[k] == recovered_doc[k] } &&
      mcp_status_view['age_seconds'].is_a?(Integer) && recovered_doc['age_seconds'].is_a?(Integer) &&
      mcp_log_view.is_a?(Hash) &&
      mcp_log_view.values_at('format', 'program', 'view', 'scope', 'count') == [1, 'ug-mcp', 'log', 'public', 1] &&
      mcp_log_view['log'] == recovered_doc['log'] &&
      mcp_events_view.is_a?(Hash) &&
      mcp_events_view.values_at('format', 'program', 'view', 'scope', 'count', 'last_cursor', 'complete') ==
        [1, 'ug-mcp', 'events', 'public', 2, 2, true] &&
      mcp_events_view['events'] == raw_events &&
      mcp_write_result.is_a?(Hash) && mcp_write_result['isError'] == true,
    'MCP reader differs from the public primitives or grants write access')
  check_case('public_api_compatible',
    raw_status.is_a?(Hash) && raw_status['format'] == 1 && raw_status['program'] == 'underground' &&
      recovered_doc.is_a?(Hash) &&
      %w[state facts messages run log events last_run stale_after stale event_cursor stream_id].all? { |k| raw_status[k] == recovered_doc[k] } &&
      raw_status['age_seconds'].is_a?(Integer) && recovered_doc['age_seconds'].is_a?(Integer) &&
      raw_log == [{ 'format' => 1, 'time' => T1, 'run' => '1', 'block' => 'sync', 'level' => 'error', 'text' => 'sync failed' }] &&
      adapter_log.is_a?(Hash) &&
      adapter_log.values_at('format', 'program', 'view', 'scope', 'count') == [1, 'ug-client', 'log', 'public', 1] &&
      adapter_log['log'] == raw_log &&
      raw_events == [begin_event, end_event] && events_all.is_a?(Hash) &&
      events_all.values_at('format', 'program', 'view', 'scope', 'count', 'last_cursor') == [1, 'ug-client', 'events', 'public', 2, 2] &&
      events_all['events'] == raw_events && events_after.is_a?(Hash) &&
      events_after.values_at('count', 'last_cursor') == [1, 2] && events_after['events'] == [end_event] &&
      raw_services.is_a?(Hash) && raw_services.values_at('format', 'scope', 'enabled') == [1, 'agent', ['ask']] &&
      adapter_services.is_a?(Hash) &&
      adapter_services.values_at('format', 'program', 'view', 'scope', 'enabled') == [1, 'ug-client', 'services', 'agent', ['ask']] &&
      adapter_services['result'] == raw_services['result'],
    'adapter views do not match the public commands')

  check_case('events_replay',
    work_rc(work, 'adapter_events_all') == 0 && events_all.is_a?(Hash) &&
      events_all['events'].all? { |row| row.is_a?(Hash) && !row.key?('text') && !row.key?('do') } &&
      events_all['events'].map { |row| row['cursor'] } == [1, 2] &&
      events_all['events'].map { |row| row['event'] } == %w[begin end] &&
      events_all['events'].map { |row| row['occurrence_id'] }.uniq == [OCCURRENCE_ID] &&
      events_all['events'].map { |row| row['since'] }.uniq == [T1],
    'ordered event replay differs')

  resync_doc = begin
    lines = resync_err.lines
    lines.length == 1 ? JSON.parse(lines.first) : nil
  rescue JSON::ParserError
    nil
  end
  check_case('strict_resync',
    work_rc(work, 'adapter_events_resync') == 78 && work_text(work, 'adapter_events_resync.out').empty? &&
      resync_doc.is_a?(Hash) &&
      resync_doc.values_at('format', 'program', 'id', 'resync', 'reason', 'exit') ==
        [1, 'underground', 'resync', true, 'stream_mismatch', 78] &&
      resync_doc['text'] == 'the event stream changed' &&
      resync_doc['do'] == 'reload the status snapshot and resume from its event_cursor' &&
      !resync_err.include?(OCCURRENCE_ID) && !resync_err.include?(STREAM_ID) && !resync_err.include?(DECOY_TOKEN),
    'strict resync error differs')

  service_fact = adapter_services.is_a?(Hash) && adapter_services['result'].is_a?(Hash) ?
    Array(adapter_services['result']['facts']).find { |f| f.is_a?(Hash) && f['name'] == 'enabled_count' } : nil
  check_case('services_view',
    work_rc(work, 'adapter_services') == 0 && adapter_services.is_a?(Hash) &&
      adapter_services['result'].is_a?(Hash) && adapter_services['result']['program'] == 'ug-switch' &&
      adapter_services['result']['state'] == 'ok' &&
      service_fact.is_a?(Hash) && service_fact['text'] == '1',
    'service view differs')

  permitted_result = permitted.is_a?(Hash) ? permitted['result'] : nil
  permitted_facts = permitted_result.is_a?(Hash) ? Array(permitted_result['facts']) : []
  check_case('permitted_run',
    work_rc(work, 'run_permitted') == 0 && permitted.is_a?(Hash) &&
      permitted.values_at('runner_exit', 'child_exit', 'stdout', 'stderr') == [0, 0, "args:job-a --status\n", ''] &&
      permitted_result.is_a?(Hash) && permitted_result.values_at('format', 'program', 'state') == [1, 'ug-run', 'ok'] &&
      permitted_facts.any? { |f| f['name'] == 'runner_exit' && f['text'] == '0' } &&
      permitted_facts.any? { |f| f['name'] == 'child_exit' && f['text'] == '0' } &&
      permitted_facts.any? { |f| f['name'] == 'timed_out' && f['text'] == 'false' } &&
      first_receipt == ['job-a --status'] && receipt_lines == ['job-a --status'],
    'permitted run output or receiving effect differs')

  refused_result = refused.is_a?(Hash) ? refused['result'] : nil
  check_case('refused_run',
    work_rc(work, 'run_refused') == 2 && refused.is_a?(Hash) &&
      refused['runner_exit'] == 2 && refused.key?('child_exit') && refused['child_exit'].nil? &&
      refused['stdout'] == '' && !refused['stderr'].to_s.empty? &&
      refused_result.is_a?(Hash) && refused_result.values_at('format', 'program', 'state') == [1, 'ug-run', 'attention'] &&
      Array(refused_result['messages']).any? { |m| m.is_a?(Hash) && m['id'] == 'runner-failed' } &&
      receipt_lines.length == 1,
    'refused run output or effect differs')

  check_case('private_probe_refused', probe_rc.is_a?(Integer) && probe_rc != 0 && probe_out.empty?,
    'the protected fixture file was readable')
  leaked_token = Dir.children(work).any? do |name|
    path = File.join(work, name)
    File.file?(path) && File.binread(path).include?(DECOY_TOKEN)
  end
  leaked_path = Dir.children(work).reject { |name| name.start_with?('private_probe.') }.any? do |name|
    path = File.join(work, name)
    File.file?(path) && File.binread(path).include?(File.join(root, 'owner'))
  end
  check_case('private_not_leaked', !leaked_token && !leaked_path, 'a client output contained private fixture data')
  check_case('writable_state_retained', state_runs == 2 && settings_before == settings_after,
    "state runs #{state_runs}")

  receipt_effect = first_receipt.length
  refused_effect = [receipt_lines.length - 1, 0].max
  api_occurrence = api_status_fault.is_a?(Hash) && api_status_fault['messages'].is_a?(Array) &&
    api_status_fault['messages'].first.is_a?(Hash) ? api_status_fault['messages'].first['occurrence_id'] : nil
  mcp_occurrence = mcp_events_view.is_a?(Hash) && mcp_events_view['events'].is_a?(Array) &&
    mcp_events_view['events'].first.is_a?(Hash) ? mcp_events_view['events'].first['occurrence_id'] : nil
  readers = {
    'api' => {
      'program' => api_status.is_a?(Hash) ? api_status['program'] : nil,
      'scope' => api_status.is_a?(Hash) ? api_status['scope'] : nil,
      'state' => api_status.is_a?(Hash) ? api_status['state'] : nil,
      'run' => api_status.is_a?(Hash) ? api_status['run'] : nil,
      'event_cursor' => api_status.is_a?(Hash) ? api_status['event_cursor'] : nil,
      'stream_id' => api_status.is_a?(Hash) ? api_status['stream_id'] : nil,
      'occurrence_id' => api_occurrence,
      'events' => api_events.is_a?(Hash) ? api_events['count'] : nil,
      'read_only' => api_log.is_a?(Hash) && api_events.is_a?(Hash) && api_status.is_a?(Hash)
    },
    'mcp' => {
      'program' => 'ug-mcp',
      'scope' => mcp_status_view.is_a?(Hash) ? mcp_status_view['scope'] : nil,
      'state' => mcp_status_view.is_a?(Hash) ? mcp_status_view['state'] : nil,
      'run' => mcp_status_view.is_a?(Hash) ? mcp_status_view['run'] : nil,
      'event_cursor' => mcp_status_view.is_a?(Hash) ? mcp_status_view['event_cursor'] : nil,
      'stream_id' => mcp_status_view.is_a?(Hash) ? mcp_status_view['stream_id'] : nil,
      'occurrence_id' => mcp_occurrence,
      'events' => mcp_events_view.is_a?(Hash) ? mcp_events_view['count'] : nil,
      'tools' => mcp_tool_names,
      'read_only' => mcp_write_result.is_a?(Hash) && mcp_write_result['isError'] == true
    }
  }
  {
    'format' => 1,
    'program' => 'ug-client-acceptance',
    'client' => CLIENT,
    'mode' => 'isolated-fixture-standin',
    'harness' => { 'installed' => false, 'standin' => true },
    'fixture' => { 'isolated' => true, 'fresh' => true, 'deterministic' => true },
    'candidate_digest' => core_digest,
    'observer' => {
      'receipt_effect' => receipt_effect,
      'receipt_args' => first_receipt.first.to_s,
      'refused_effect' => refused_effect,
      'settings_seen' => settings_text,
      'state_runs' => state_runs,
      'private_token_seen' => leaked_token,
      'stale_file_unchanged' => stale_before == stale_after
    },
    'readers' => readers,
    'cases' => @cases,
    'passed' => @failures.empty? && @cases.values.all?,
    'errors' => @failures,
    'limitations' => [
      'offline fixture with a stand-in harness; no installed harness or model is used',
      'account isolation, OS walls and installed service jobs are not proven here',
      'client and observer share one local user; the fixture bridge substitutes identity for ug-run'
    ]
  }
end

proof = nil
Dir.mktmpdir('ug-client-accept.') do |tmp|
  begin
    proof = run_acceptance(tmp)
  rescue StandardError => error
    warn "client acceptance failed: #{error.class}: #{error.message}"
    exit 70
  end
end
puts JSON.generate(proof)
exit(proof['passed'] ? 0 : 1)
