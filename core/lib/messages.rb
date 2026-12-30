#!/usr/bin/ruby
require 'json'
require 'etc'
require 'time'
require 'fileutils'
require 'securerandom'
require_relative 'sync'
require_relative 'result'
require_relative 'events'

module UG
  class Messages
    PROGRAM = Events::PROGRAM
    ALERT_TIMEOUT = 10
    MAX_STATUS = Events::MAX_STATUS
    MAX_HISTORY_BYTES = 131_072
    UUID = Events::UUID
    SECRET_FILE_PROBLEMS = {
      missing: ['is missing', 'restore the secret file as its owner'],
      unreadable: ['cannot be checked', 'ask the owner to check the secret file'],
      not_file: ['is not a plain file', 'replace it with a plain file as its owner'],
      owner: ['belongs to another user', 'make the secret file owned by its owner'],
      mode: ['is readable by group or others', 'make a new value in a file only the owner can read'],
      empty: ['is empty', 'put the value into the secret file as its owner'],
      acl: ['has an access list', 'make a new value in a file with no access list']
    }.freeze
    SECRET_DIR_PROBLEMS = {
      missing: ['is in a folder that cannot be checked', 'ask the owner to check the folder of the secret file'],
      unreadable: ['is in a folder that cannot be checked', 'ask the owner to check the folder of the secret file'],
      not_dir: ['is in a folder that is not a plain folder', 'use a plain folder that only the owner can enter'],
      owner: ['is in a folder owned by another user', 'make the folder owned by its owner'],
      mode: ['is in a folder readable by group or others', 'close the folder to the owner only'],
      acl: ['is in a folder with an access list', 'remove the access list from the folder']
    }.freeze

    def self.secret_message(name, problem, hint)
      { 'id' => "secret:#{name}", 'text' => "the secret #{name} #{problem}",
        'do' => "#{hint}, then run: ug-secret check" }
    end

    def self.secret_check(path, name, owner_uid)
      file = Secrets.file_status(path, uid: owner_uid, mask: 0o077, acl: true)
      return secret_message(name, *SECRET_FILE_PROBLEMS[file]) if SECRET_FILE_PROBLEMS.key?(file)
      dir = Secrets.dir_status(File.dirname(path), uid: owner_uid, mask: 0o077, acl: true)
      return secret_message(name, *SECRET_DIR_PROBLEMS[dir]) if SECRET_DIR_PROBLEMS.key?(dir)
      nil
    end

    def self.check_secrets(config)
      secrets = config.is_a?(Hash) && config['secrets'].is_a?(Hash) ? config['secrets'] : {}
      map = secrets.select { |name, path| name.is_a?(String) && path.is_a?(String) }
      begin
        UG.secret_grant_paths(config).each { |name, path| map[name] ||= path }
      rescue UG::Error
        nil
      end
      uid = Etc.getpwnam(config['account']['owner']).uid
      map.sort.map { |name, path| secret_check(path, name, uid) }.compact
    end

    def initialize(config, data, published)
      @config, @data, @published = config, data, published
      account = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account'] : {}
      paths = Secrets.secret_paths(config)
      folder = account['folder']
      if folder.is_a?(String) && !folder.empty?
        paths += [folder, File.join(folder, 'owner'), File.join(folder, 'secrets')]
      end
      source = config.is_a?(Hash) ? config['source'] : nil
      paths << source if source.is_a?(String) && !source.empty?
      @redact_paths = paths.select { |path| path.is_a?(String) && !path.empty? }.uniq.sort_by { |path| -path.length }
      @redact_values = begin
        Secrets.scan_values(config)
      rescue StandardError
        []
      end
    end

    def record(commit: nil, result: nil, error: nil)
      now = Time.now.utc
      stamp = iso(now)
      state, corrupt = load_state
      run = state['run'].to_i + 1
      old_active = state['active']
      pending = state['pending'].dup
      history = state['event_history'].dup
      cursor = state['event_cursor']
      log = []
      emit = ->(block, level, text) { log << log_line(run, stamp, block, level, text) }
      emit.call('messages', 'warning', 'the message state could not be read and was reset') if corrupt
      held = result && result['held'].is_a?(Array) ? result['held'] : []
      moved = result && result['moved'].is_a?(Array) ? result['moved'] : []
      placed = result && result['placed'].is_a?(Array) ? result['placed'] : []
      unpushed = result ? result['unpushed'] == true : false
      current = {}
      if error
        id = error_id(error)
        add_problem(current, id, nonempty(scrub(error.message, 400), 'the sync failed'),
                    nonempty(scrub(error.action, 200), 'run: ug-sync and read the log'))
      end
      unless held.empty?
        add_problem(current, 'held', "the sync held back #{held.length} item(s)",
                    'install the required tool or fix places.yml, then run: ug-sync')
      end
      unless moved.empty?
        add_problem(current, 'moved', "the sync moved #{moved.length} existing item(s) aside",
                    'check the moved files in the agent home, then run: ug-sync')
      end
      if unpushed
        add_problem(current, 'unpushed', 'local commits have not been pushed',
                    'push the commits from the owner checkout, then run: ug-sync')
      end
      secret_messages = self.class.check_secrets(@config)
      secrets_ok = secret_messages.empty?
      secret_messages.each { |msg| add_problem(current, msg['id'], msg['text'], msg['do']) }
      tool_facts = tool_review(current, now, result)
      svc = result && result['services'].is_a?(Hash) ? result['services'] : nil
      svc_held = svc && svc['held'].is_a?(Array) ? svc['held'].select { |n| n.is_a?(String) } : []
      unless svc_held.empty?
        add_problem(current, 'service-held', "#{svc_held.length} service(s) wait for a required tool",
                    'install the required tool version or change services.yml, then run: ug-sync')
      end
      if svc && svc['problems'].is_a?(Array)
        svc['problems'].each do |problem|
          next unless problem.is_a?(Hash) && problem['id'].is_a?(String) && problem['text'].is_a?(String)
          id = error_id_for(problem['id'])
          add_problem(current, id, nonempty(scrub(problem['text'], 400), 'a service failed'),
                      nonempty(scrub(problem['do'], 200), 'read the log and run: ug-sync'))
        end
      end

      alert_argv = @config['alert']
      events = []
      new_pending = []
      active = {}
      messages = []
      current.keys.sort.each do |id|
        msg = current[id]
        prev = old_active[id]
        since = prev ? prev['since'] : stamp
        alerted = prev ? prev['alerted'] == true : false
        occurrence_id = prev ? prev['occurrence_id'] : SecureRandom.uuid
        entry = { 'id' => id, 'text' => msg['text'], 'do' => msg['do'],
                  'since' => since, 'occurrence_id' => occurrence_id }
        begin_cursor = prev && prev['begin_cursor']
        if !prev
          cursor += 1
          begin_cursor = cursor
          event = public_event(run, stamp, 'begin', entry, begin_cursor)
          events << event
          history << event
        elsif alert_argv && !alerted && !begin_cursor
          cursor += 1
          begin_cursor = cursor
        end
        if alert_argv && (!prev || !alerted)
          new_pending << event('begin', entry, begin_cursor)
          alerted = true
        end
        active[id] = entry.merge('alerted' => alerted, 'begin_cursor' => begin_cursor)
        messages << entry
      end
      old_active.keys.sort.each do |id|
        next if current.key?(id)
        prev = old_active[id]
        cursor += 1
        event = public_event(run, stamp, 'end', prev, cursor)
        events << event
        history << event
        new_pending << event('end', prev, cursor) if alert_argv && prev['alerted'] == true
      end
      unless new_pending.empty?
        pending.concat(new_pending.each_with_index.sort_by do |ev, idx|
          [ev['cursor'].is_a?(Integer) ? ev['cursor'] : 0, idx]
        end.map(&:first))
      end

      history = prune_history(history, now)
      state_out = {
        'format' => 1, 'run' => run, 'active' => active, 'pending' => pending,
        'event_cursor' => cursor,
        'event_history' => history, 'stream_id' => state['stream_id']
      }
      outage = state['source_outage']
      if error && error.id == 'source-unreachable'
        outage ||= { 'since' => stamp, 'attempts' => 0 }
        outage['attempts'] += 1
      end
      recovered = outage && !error && !commit.to_s.empty?
      state_out['source_outage'] = outage if outage && !recovered
      save_state(state_out)
      alert_failed = false
      alert_held = false
      if alert_argv && secrets_ok
        until pending.empty?
          break unless run_alert(pending.first, alert_argv)
          pending.shift
          save_state(state_out)
        end
        alert_failed = !pending.empty?
      elsif alert_argv && !pending.empty?
        alert_held = true
      end
      emit.call('alert', 'warning', 'the alert command failed; the event stays queued') if alert_failed
      emit.call('alert', 'warning', 'alerts wait until the secret check passes') if alert_held

      old_secret = old_active.keys.select { |id| id.to_s.start_with?('secret:') }
      current_secret = current.keys.select { |id| id.start_with?('secret:') }
      (current_secret - old_secret).sort.each { |id| emit.call('sync', 'warning', current[id]['text']) }
      (old_secret - current_secret).sort.each do |id|
        emit.call('sync', 'info', "the secret problem ended for #{id.sub(/\Asecret:/, '')}")
      end

      given_commit = commit.nil? ? '' : scrub(commit.to_s, 70)
      if error
        log << log_line(run, stamp, 'sync', 'error', nonempty(scrub(error.message, 400), 'the sync failed'))
      else
        parts = []
        parts << "placed #{placed.length}" unless placed.empty?
        parts << "moved #{moved.length}" unless moved.empty?
        parts << "held #{held.length}" unless held.empty?
        parts << 'local commits not pushed' if unpushed
        base = given_commit.empty? ? 'sync finished' : "sync finished at #{given_commit}"
        base = "#{base}: #{parts.join(', ')}" unless parts.empty?
        log << log_line(run, stamp, 'sync', 'info', base)
      end

      prev_text = Events.fact_text(previous_status, Events::DELIVERED_COMMIT_FACT)
      prev_commit = prev_text && prev_text != 'none' ? prev_text : nil
      delivered = given_commit.empty? ? (prev_commit || 'none') : given_commit
      facts = [fact(Events::DELIVERED_COMMIT_FACT, delivered), fact('last look', stamp)]
      facts << fact('held back', "#{held.length} item(s)") unless held.empty?
      if outage
        facts << fact('failed source attempts', outage['attempts'].to_s)
        if recovered
          elapsed = now.to_i - Events.parse_time(outage['since']).to_i
          facts << fact('source recovery time', elapsed.negative? ? 'clock changed' : "#{elapsed} seconds")
        elsif error
          facts << fact('source next action', current.fetch(error_id(error))['do'])
        end
      end
      facts.concat(tool_facts)
      facts.concat(recovery_facts(@config['account']['folder']))
      facts << fact('services held', "#{svc_held.length} service(s)") unless svc_held.empty?
      if svc && svc['facts'].is_a?(Array)
        svc['facts'].each do |item|
          next unless item.is_a?(Hash) && item['name'].is_a?(String) && item['text'].is_a?(String)
          facts << fact(scrub(item['name'], 80), scrub(item['text'], 300))
        end
      end

      stale = iso(now + [@config['every'] * 3, 30].max)
      status = {
        'format' => 1, 'program' => PROGRAM,
        'state' => messages.empty? ? 'ok' : 'attention',
        'facts' => facts, 'messages' => messages, 'run' => run.to_s,
        'log' => [log_line(run, stamp, 'sync', error ? 'error' : 'info', error ? 'sync failed' : 'sync finished')],
        'events' => events, 'event_history' => history, 'last_run' => stamp,
        'event_cursor' => cursor, 'stream_id' => state['stream_id'], 'stale_after' => stale
      }
      publish(status)
      write_log(log, now)
      status
    end

    private

    def iso(time)
      time.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def nonempty(value, fallback)
      value.is_a?(String) && !value.empty? ? value : fallback
    end

    def add_problem(problems, id, text, action)
      problems[id] = { 'id' => id, 'text' => text, 'do' => action }
    end

    def fact(name, text)
      { 'name' => name, 'text' => text }
    end

    def valid_message?(msg)
      msg.is_a?(Hash) && msg['id'].is_a?(String) && msg['text'].is_a?(String) &&
        msg['do'].is_a?(String) && msg['since'].is_a?(String)
    end

    def tool_review(current, now, sync_result)
      facts = []
      root = @config['account']['folder']
      problems = sync_result.is_a?(Hash) && sync_result['tool_problems'].is_a?(Array) ?
                   sync_result['tool_problems'] : []
      problems.each do |item|
        next unless item.is_a?(Hash) && item['id'] == 'wish-missing'
        next unless item['text'].is_a?(String) && item['do'].is_a?(String)
        add_problem(current, 'wish-missing', nonempty(scrub(item['text'], 400), 'the wish folder is missing'),
                    nonempty(scrub(item['do'], 200), 'run ug-setup to repair the wish folder'))
      end
      wish_pair = UG::Tools.read_wish(root)
      outcome, result_mtime = UG::Tools.read_result(root, with_time: true)
      wish_time = UG::Tools.wish_time(root)
      matched = nil
      refused = nil
      if outcome && outcome['state'] == 'refused'
        if wish_pair && outcome['commit'] == wish_pair[0]['commit']
          refused = matched = outcome
        elsif outcome['commit'] == '-'
          result_time = Events.parse_time(outcome['at'])
          if wish_time && result_time &&
             (result_time.to_i > wish_time.to_i ||
              (result_time.to_i == wish_time.to_i && result_mtime && result_mtime >= wish_time))
            refused = outcome
          end
        end
      elsif wish_pair && outcome && outcome['commit'] == wish_pair[0]['commit']
        matched = outcome
      end
      if refused
        detail = scrub(refused['text'].to_s, 300)
        add_problem(current, 'tools-refused', scrub("the tool service refused the wish: #{detail}", 400),
                    'fix tools.yml or the wish folder, push it again, then run: ug-sync')
      end
      return facts unless wish_pair
      wish, mtime = wish_pair
      elapsed = now.utc - mtime.utc
      names = wish['tools'].each_with_object({}) { |entry, out| out[entry['name']] = entry }
      if matched && matched['state'] != 'refused'
        matched['tools'].each do |tool|
          next unless names.key?(tool['name'])
          if tool['exit'] == 0
            entry = names[tool['name']]
            state = entry['state'] || 'active'
            text = { 'archived' => "#{tool['version']} archived", 'absent' => 'absent' }.fetch(state, tool['version'])
            facts << { 'name' => "tool #{tool['name']}", 'text' => text }
            next
          end
          code = tool['exit']
          failed_elapsed = elapsed
          if (failed_at = Events.parse_time(tool['failed_at'])) && (delta = now.utc - failed_at.utc) >= 0
            failed_elapsed = delta
          end
          next if code == 69 && failed_elapsed < UG::Tools::RETRY_SECONDS
          text = "tool #{tool['name']} #{tool['version']} failed with exit #{code}"
          if tool.key?('active_version')
            active = tool['active_version']
            text = "#{text}; #{active.nil? ? 'no active version' : "active version #{active}"}"
          end
          stage = tool['stage']
          if stage.is_a?(String) && UG::Tools::FAILURE_STAGES.include?(stage)
            text = "#{text}; stage #{stage}"
          end
          error = tool['error']
          text = "#{text}; error #{error}" if UG::Tools.valid_error_id?(error)
          retry_value = tool['retry']
          if retry_value.is_a?(String) && UG::Tools::RETRY_DECISIONS.include?(retry_value)
            text = "#{text}; retry #{retry_value}"
          end
          detail = scrub(tool['text'].to_s, 300)
          text = "#{text}: #{detail}" unless detail.empty?
          action = tool['action']
          if action.is_a?(String) && !action.empty?
            action = scrub(action, 200)
          else
            action = 'check the tool source and version, or remove it from tools.yml, then push again'
          end
          add_problem(current, "tool-failed:#{tool['name']}", scrub(text, 400), action)
        end
      end
      answered = matched && (matched['state'] == 'done' || matched['state'] == 'refused')
      late = !answered && !refused
      if late && elapsed >= UG::Tools::RETRY_SECONDS
        add_problem(current, 'tools-late', 'the tool service did not finish this wish in 15 minutes',
                    'check the tool service and its log, then wait for the next run')
      end
      facts
    end

    def recovery_facts(root)
      path = File.join(root.to_s, 'recovery.json')
      return [] unless Files.lstat(path)
      require_relative 'recovery'
      tools = Recovery.read_metadata(root).fetch('tools')
      tools.keys.sort.map do |name|
        item = tools[name]
        parts = []
        parts << "#{item['stage']} #{item['pending']}" if item['pending'] && item['stage']
        parts << "accepted #{item['accepted']}" if item['accepted']
        parts << "held #{item['held']}" if item['held']
        parts << 'cleanup pending' if item['cleanup_pending'] == true
        parts << 'blocked' if item['blocked'] == true
        next nil if parts.empty?
        { 'name' => scrub("recovery #{name}", 80), 'text' => scrub(parts.join(', '), 140) }
      end.compact
    rescue StandardError
      []
    end

    def error_id(error)
      error_id_for(error.id.to_s)
    end

    def error_id_for(value)
      value = value.to_s
      value = 'sync-failed' if value.empty?
      if %w[held moved unpushed stale].include?(value) || value.start_with?('secret:')
        value = "sync:#{value}"
      end
      value
    end

    def public_event(run, stamp, kind, msg, cursor)
      event = { 'format' => 1, 'time' => stamp, 'run' => run.to_s, 'event' => kind,
                'id' => msg['id'], 'since' => msg['since'] }
      event['occurrence_id'] = msg['occurrence_id'] if msg['occurrence_id'].is_a?(String)
      event['cursor'] = cursor
      event
    end

    def active_state(msg, alerted: false, begin_cursor: nil, clean: false)
      value = msg['occurrence_id']
      { 'id' => msg['id'], 'text' => clean ? scrub(msg['text'], 400) : msg['text'],
        'do' => clean ? scrub(msg['do'], 200) : msg['do'], 'since' => msg['since'],
        'occurrence_id' => UUID === value ? value : SecureRandom.uuid,
        'alerted' => alerted, 'begin_cursor' => begin_cursor }
    end

    def event(name, msg, cursor)
      result = msg.slice('id', 'text', 'do', 'since', 'occurrence_id').merge(
        'event' => name, 'event_id' => SecureRandom.uuid
      )
      result['cursor'] = cursor if cursor.is_a?(Integer)
      result
    end

    def scrub(text, limit = 400)
      Result.scrub(text, paths: @redact_paths, values: @redact_values, limit: limit)
    end

    def prune_history(history, now)
      cutoff = now - (@config['log_days'] * 86_400)
      kept = history.select do |row|
        time = Events.parse_time(row['time'])
        time && time >= cutoff
      end
      encoded = kept.map { |row| JSON.generate(row) }
      total = 2 + encoded.sum(&:bytesize) + [kept.size - 1, 0].max
      start = 0
      while start < kept.size && total > MAX_HISTORY_BYTES
        total -= encoded[start].bytesize + (kept.size - start > 1 ? 1 : 0)
        start += 1
      end
      kept[start, kept.size - start] || []
    end

    def log_line(run, stamp, block, level, text)
      { 'format' => 1, 'time' => stamp, 'level' => level, 'run' => run.to_s,
        'block' => block, 'text' => Result.clean(text, 1000) }
    end

    def ensure_data_dir
      return if File.directory?(@data) && !File.symlink?(@data)
      FileUtils.mkdir_p(@data, mode: 0o700)
    end

    def previous_status
      return nil if @published.empty?
      data = Files.read_json(@published, MAX_STATUS)
      data.is_a?(Hash) ? data : nil
    rescue StandardError
      nil
    end

    def previous_stream_id(prev = previous_status)
      prev && Events.valid_stream_id?(prev['stream_id']) ? prev['stream_id'] : SecureRandom.uuid
    end

    def seed_state
      active = {}
      prev = previous_status
      stream_id = previous_stream_id(prev)
      if prev && prev['messages'].is_a?(Array)
        prev['messages'].each do |msg|
          next unless valid_message?(msg)
          active[msg['id']] = active_state(msg, clean: true)
        end
      end
      cursor = prev && prev['event_cursor']
      cursor = 0 unless cursor.is_a?(Integer) && cursor >= 0
      history = prev && prev['event_history']
      history = [] unless Events.valid_event_history?(history, cursor)
      { 'run' => 0, 'active' => active, 'pending' => [], 'event_cursor' => cursor,
        'event_history' => history, 'stream_id' => stream_id }
    end

    def load_state
      path = File.join(@data, 'messages.json')
      return [seed_state, true] if File.symlink?(path)
      return [seed_state, false] unless File.file?(path)
      parsed = begin
        JSON.parse(File.read(path))
      rescue JSON::ParserError, SystemCallError
        nil
      end
      return [seed_state, true] unless parsed.is_a?(Hash)
      cursor = parsed.fetch('event_cursor', 0)
      return [seed_state, true] unless cursor.is_a?(Integer) && cursor >= 0
      active = {}
      if parsed['active'].is_a?(Hash)
        parsed['active'].each do |id, msg|
          next unless id.is_a?(String) && valid_message?(msg)
          active[id] = active_state(msg, alerted: msg['alerted'] == true, begin_cursor: msg['begin_cursor'])
        end
      end
      pending = []
      if parsed['pending'].is_a?(Array)
        parsed['pending'].each do |item|
          next unless item.is_a?(Hash) && (item['event'] == 'begin' || item['event'] == 'end') && valid_message?(item)
          ids = item.key?('occurrence_id') || item.key?('event_id')
          next if ids && !(UUID === item['occurrence_id'] && UUID === item['event_id'])
          next if item.key?('cursor') && !(item['cursor'].is_a?(Integer) && item['cursor'] >= 0)
          fields = %w[event id text do since]
          fields += %w[occurrence_id event_id] if ids
          fields << 'cursor' if item.key?('cursor')
          pending << item.select { |key, _| fields.include?(key) }
        end
      end
      history = parsed.fetch('event_history', [])
      return [seed_state, true] unless Events.valid_event_history?(history, cursor)
      stream_id = Events.valid_stream_id?(parsed['stream_id']) ? parsed['stream_id'] : previous_stream_id
      run = parsed['run'].is_a?(Integer) ? parsed['run'] : parsed['run'].to_i
      outage = parsed['source_outage']
      outage = nil unless outage.is_a?(Hash) && Events.parse_time(outage['since']) &&
                         outage['attempts'].is_a?(Integer) && outage['attempts'].positive?
      [{ 'run' => run, 'active' => active, 'pending' => pending, 'event_cursor' => cursor,
         'event_history' => history, 'stream_id' => stream_id, 'source_outage' => outage }, false]
    end

    def save_state(state)
      ensure_data_dir
      Files.write(File.join(@data, 'messages.json'), JSON.generate(state) + "\n", 0o600)
    end

    def log_object(raw)
      obj = JSON.parse(raw)
      obj.is_a?(Hash) ? obj : nil
    rescue JSON::ParserError, TypeError
      nil
    end

    def write_log(entries, now)
      return if entries.empty?
      ensure_data_dir
      path = File.join(@data, 'log.jsonl')
      cutoff = now - (@config['log_days'] * 86_400)
      fresh = entries.map { |entry| JSON.generate(entry) + "\n" }.join
      if File.symlink?(path) || (File.exist?(path) && !File.file?(path))
        raise UG::Error.new(70, 'log', 'the log file is not a plain file', 'fix the log folder')
      end
      need_prune = false
      if File.file?(path)
        first = begin
          File.open(path, 'r', &:gets)
        rescue SystemCallError
          nil
        end
        obj = log_object(first)
        first_time = obj && Events.parse_time(obj['time'])
        need_prune = first_time.nil? || first_time < cutoff
      end
      if need_prune
        kept = []
        if File.file?(path)
          File.foreach(path) do |raw|
            obj = log_object(raw)
            time = obj && Events.parse_time(obj['time'])
            kept << JSON.generate(obj) + "\n" if time && time >= cutoff
          end
        end
        Files.write(path, kept.join + fresh, 0o600)
      else
        File.open(path, File::WRONLY | File::CREAT | File::APPEND, 0o600) { |file| file.write(fresh) }
      end
    end

    def publish(status)
      dir = File.dirname(@published)
      begin
        Dir.mkdir(dir, 0o0755) unless File.directory?(dir)
      rescue Errno::EEXIST
        nil
      end
      payload = JSON.generate(status) + "\n"
      if payload.bytesize > MAX_STATUS
        raise UG::Error.new(70, 'status', 'the status is too large to publish', 'reduce the number of published items')
      end
      Files.write(@published, payload, 0o644)
    rescue UG::Error
      raise
    rescue StandardError
      raise UG::Error.new(70, 'status', 'cannot publish the status file', 'check the status folder owner and mode')
    end

    def run_alert(ev, argv)
      payload = JSON.generate({ 'format' => 1, 'program' => PROGRAM }.merge(ev).compact) + "\n"
      status, = ChildProcess.run(argv, env: ENV.to_h, timeout: ALERT_TIMEOUT, max_output: 0, stdin: payload)
      status.success?
    rescue SystemCallError, Timeout::Error, ArgumentError
      false
    end
  end
end
