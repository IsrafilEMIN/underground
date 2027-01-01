#!/usr/bin/ruby
require 'json'
require 'etc'
require 'time'
require 'fileutils'
require 'securerandom'
require_relative 'sync'

module UG
  class Messages
    PROGRAM = 'underground'
    DEFAULT_PUBLISHED = '/Users/Shared/underground-status/underground.json'
    ALERT_TIMEOUT = 10
    MAX_STATUS = 1_048_576
    MAX_HISTORY_BYTES = 131_072
    UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
    PUBLIC_EVENT_FIELDS = %w[format time run event id since occurrence_id cursor].freeze
    RESYNC_MESSAGES = {
      'stream_mismatch' => ['the event stream changed', 'reload the status snapshot and resume from its event_cursor'],
      'cursor_future' => ['the event cursor is ahead of the published snapshot', 'reload the status snapshot and resume from its event_cursor'],
      'cursor_expired' => ['the requested event cursor is outside the retained event history', 'reload the status snapshot and resume from its event_cursor'],
      'out_of_retention' => ['the retained event history no longer covers the requested cursor', 'reload the status snapshot and resume from its event_cursor']
    }.freeze

    SECRET_PATTERN = Regexp.new(
      'gh[pousr]_[A-Za-z0-9]{20,}' \
      '|github_pat_[A-Za-z0-9_]{20,}' \
      '|(?<![A-Za-z0-9_-])sk-[A-Za-z0-9_-]{20,}' \
      '|xox[abprs]-[A-Za-z0-9-]{10,}' \
      '|AKIA[0-9A-Z]{16}|ASIA[0-9A-Z]{16}' \
      '|AIza[0-9A-Za-z_-]{35}' \
      '|npm_[A-Za-z0-9]{20,}' \
      '|glpat-[A-Za-z0-9_-]{20,}' \
      '|(?:password|passwd|secret|token)[[:space:]]*=[[:space:]]*[^[:space:]]+' \
      '|-----BEGIN [A-Z ]*PRIVATE KEY-----' \
      '|-----BEGIN PGP PRIVATE KEY BLOCK-----' \
      '|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}',
      Regexp::IGNORECASE
    )

    def self.codes
      @codes ||= begin
        table = {}
        File.foreach(File.join(__dir__, 'exit-codes')) do |line|
          name, code, what, todo = line.chomp.split('|', 4)
          table[name] = [code.to_i, what, todo]
        end
        table
      end
    end

    def self.codes_text
      File.read(File.join(__dir__, 'exit-codes'))
    end

    def self.stop(program, name, detail)
      code, what, todo = codes.fetch(name)
      warn "#{program}: #{what}: #{detail}; #{todo}"
      exit code
    end

    def self.valid_stream_id?(value)
      value.is_a?(String) && UUID.match?(value)
    end

    def self.resync(reason)
      text, advice = RESYNC_MESSAGES.fetch(reason)
      code = codes.fetch('settings')[0]
      payload = {
        'format' => 1,
        'program' => PROGRAM,
        'id' => 'resync',
        'resync' => true,
        'reason' => reason,
        'text' => text,
        'do' => advice,
        'exit' => code
      }
      $stderr.puts(JSON.generate(payload))
      exit code
    end

    def self.fail_with(program, error)
      code = error.code
      pair = codes.values.find { |value| value[0] == code }
      raise "unknown exit code #{code}" unless pair
      detail = clean(error.message, 300)
      action = error.action ? clean(error.action, 200) : ''
      hint = action.empty? ? pair[2] : action
      warn "#{program}: #{pair[1]}: #{detail}; #{hint}"
      exit code
    end

    def self.clean(text, limit = 400)
      value = text.to_s.dup.scrub(' ')
      value = value.gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/, ' ')
      value = value.gsub(/\s+/, ' ').strip
      value = value.gsub(SECRET_PATTERN, '[removed]')
      value = value.gsub(%r{(?<![A-Za-z0-9._~+/-])/(?:[A-Za-z0-9._~%@+-]+/)+[A-Za-z0-9._~%@+-]+}, '[removed]')
      value = value[0, limit] if value.length > limit
      value
    end

    def self.parse_time(value)
      return nil unless value.is_a?(String)
      begin
        Time.iso8601(value).utc
      rescue ArgumentError
        nil
      end
    end

    def self.valid_public_event?(row, latest: false, run: nil, time: nil, require_cursor: false)
      return false unless row.is_a?(Hash)
      return false unless (row.keys - PUBLIC_EVENT_FIELDS).empty?
      return false unless row['format'] == 1
      return false unless %w[begin end].include?(row['event'])
      return false unless row['run'].is_a?(String) && row['run'].match?(/\A[0-9]+\z/)
      return false unless row['id'].is_a?(String) && !row['id'].empty?
      return false unless parse_time(row['time']) && parse_time(row['since'])
      if row.key?('occurrence_id')
        return false unless row['occurrence_id'].is_a?(String) && UUID =~ row['occurrence_id']
      end
      if row.key?('cursor')
        return false unless row['cursor'].is_a?(Integer) && row['cursor'] >= 1
      elsif require_cursor
        return false
      end
      if latest
        return false unless row['run'] == run && row['time'] == time
      end
      true
    end

    def self.valid_public_events?(events, latest: false, run: nil, time: nil, require_cursor: false)
      return false unless events.is_a?(Array)
      present = events.map { |row| row.is_a?(Hash) && row.key?('cursor') }
      return false if present.any? && !present.all?
      previous = nil
      events.each do |row|
        return false unless valid_public_event?(row, latest: latest, run: run, time: time, require_cursor: require_cursor)
        cursor = row['cursor']
        next if cursor.nil?
        return false if previous && cursor != previous + 1
        previous = cursor
      end
      valid_event_occurrences?(events)
    end

    def self.valid_event_occurrences?(events)
      active = {}
      started = {}
      ended = {}
      events.each do |row|
        occurrence = row['occurrence_id']
        next unless occurrence
        id = row['id']
        owner = started[occurrence] || ended[occurrence]
        return false if owner && owner != id
        if row['event'] == 'begin'
          return false if started.key?(occurrence) || ended.key?(occurrence) || active.key?(id)
          started[occurrence] = id
          active[id] = occurrence
        else
          return false if ended.key?(occurrence)
          return false if active.key?(id) && active[id] != occurrence
          active.delete(id)
          ended[occurrence] = id
        end
      end
      true
    end

    def self.valid_status_occurrences?(messages, history)
      return false unless messages.is_a?(Array) && history.is_a?(Array)
      active = {}
      seen_ids = {}
      ended = {}
      history.each do |row|
        occurrence = row['occurrence_id']
        next unless occurrence
        id = row['id']
        seen_ids[id] = true
        if row['event'] == 'begin'
          active[id] = occurrence
        else
          active.delete(id) if active[id] == occurrence
          ended[occurrence] = true
        end
      end
      active_by_occurrence = {}
      active.each { |id, occurrence| active_by_occurrence[occurrence] = id }
      seen = {}
      messages.each do |msg|
        next unless msg.is_a?(Hash)
        occurrence = msg['occurrence_id']
        next unless occurrence
        return false unless occurrence.is_a?(String) && UUID =~ occurrence
        id = msg['id']
        return false if seen[occurrence] || ended[occurrence]
        if active.key?(id)
          return false unless active[id] == occurrence
        elsif seen_ids[id]
          return false
        elsif active_by_occurrence.key?(occurrence) && active_by_occurrence[occurrence] != id
          return false
        end
        seen[occurrence] = true
      end
      true
    end

    def self.valid_event_history?(history, latest_cursor = nil)
      return false unless valid_public_events?(history, require_cursor: true)
      return true if latest_cursor.nil?
      return false unless latest_cursor.is_a?(Integer) && latest_cursor >= 0
      return true if history.empty?
      history.last['cursor'] == latest_cursor
    end

    def self.secret_message(name, problem, hint)
      { 'id' => "secret:#{name}", 'text' => "the secret #{name} #{problem}", 'do' => hint }
    end

    def self.acl_allows?(path)
      out = nil
      ok = false
      begin
        IO.popen([{ 'LC_ALL' => 'C' }, '/bin/ls', '-lde', path], err: File::NULL) { |io| out = io.read }
        ok = $?.nil? || $?.success?
      rescue SystemCallError
        ok = false
      end
      return true unless ok && out
      lines = out.split("\n")
      return false if lines.length <= 1
      lines[1..-1].any? { |line| line =~ /\A\s*\d+:/ && line =~ /\ballow\b/ }
    end

    def self.secret_check(path, name, owner_uid)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return secret_message(name, 'is missing', 'restore the secret file as its owner, then run: ug-secret check')
      rescue SystemCallError
        return secret_message(name, 'cannot be checked', 'ask the owner to check the secret file, then run: ug-secret check')
      end
      if st.symlink? || !st.file?
        return secret_message(name, 'is not a plain file', 'replace it with a plain file as its owner, then run: ug-secret check')
      end
      if st.uid != owner_uid
        return secret_message(name, 'belongs to another user', 'make the secret file owned by its owner, then run: ug-secret check')
      end
      if (st.mode & 0o077) != 0
        return secret_message(name, 'is readable by group or others', 'make a new value in a file only the owner can read, then run: ug-secret check')
      end
      if st.size == 0
        return secret_message(name, 'is empty', 'put the value into the secret file as its owner, then run: ug-secret check')
      end
      if acl_allows?(path)
        return secret_message(name, 'has an access list', 'make a new value in a file with no access list, then run: ug-secret check')
      end
      dir = File.dirname(path)
      dst = begin
        File.lstat(dir)
      rescue SystemCallError
        return secret_message(name, 'is in a folder that cannot be checked', 'ask the owner to check the folder of the secret file, then run: ug-secret check')
      end
      if dst.symlink? || !dst.directory?
        return secret_message(name, 'is in a folder that is not a plain folder', 'use a plain folder that only the owner can enter, then run: ug-secret check')
      end
      if dst.uid != owner_uid
        return secret_message(name, 'is in a folder owned by another user', 'make the folder owned by its owner, then run: ug-secret check')
      end
      if (dst.mode & 0o077) != 0
        return secret_message(name, 'is in a folder readable by group or others', 'close the folder to the owner only, then run: ug-secret check')
      end
      if acl_allows?(dir)
        return secret_message(name, 'is in a folder with an access list', 'remove the access list from the folder, then run: ug-secret check')
      end
      nil
    end

    def self.secret_paths(config)
      map = {}
      secrets = config.is_a?(Hash) && config['secrets'].is_a?(Hash) ? config['secrets'] : {}
      secrets.each { |name, path| map[name] = path if name.is_a?(String) && path.is_a?(String) }
      begin
        UG.secret_grant_paths(config).each do |name, path|
          map[name] = path unless map.key?(name)
        end
      rescue UG::Error
        nil
      end
      map
    end

    def self.check_secrets(config)
      secrets = secret_paths(config)
      owner_uid = Etc.getpwnam(config['account']['owner']).uid
      result = []
      secrets.keys.sort.each do |name|
        problem = secret_check(secrets[name], name, owner_uid)
        result << problem if problem
      end
      result
    end

    def self.validate_status!(data)
      bad = lambda do |why|
        raise UG::Error.new(78, 'status', "the published status is not valid: #{why}", 'run ug-sync to publish it again')
      end
      bad.call('not a map') unless data.is_a?(Hash)
      bad.call('not format 1') unless data['format'] == 1
      bad.call('wrong program') unless data['program'] == PROGRAM
      bad.call('wrong state') unless data['state'] == 'ok' || data['state'] == 'attention'
      bad.call('facts is not a list') unless data['facts'].is_a?(Array)
      data['facts'].each do |fact|
        bad.call('a fact is not a map') unless fact.is_a?(Hash)
        bad.call('a fact name is not text') unless fact['name'].is_a?(String)
        bad.call('a fact text is not text') unless fact['text'].is_a?(String)
      end
      bad.call('messages is not a list') unless data['messages'].is_a?(Array)
      data['messages'].each do |msg|
        bad.call('a message is not a map') unless msg.is_a?(Hash)
        ['id', 'text', 'do', 'since'].each do |field|
          bad.call("a message #{field} is not text") unless msg[field].is_a?(String)
        end
        if msg.key?('occurrence_id')
          bad.call('a message occurrence_id is not a UUID') unless msg['occurrence_id'].is_a?(String) && UUID =~ msg['occurrence_id']
        end
      end
      data
    end

    def self.apply_stale(status, now)
      status['state'] = 'attention' unless status['messages'].empty?
      observed = parse_time(status['last_run'])
      age = (now - observed).floor if observed && observed <= now
      status['age_seconds'] = age
      cursor = status['event_cursor']
      status['event_cursor'] = nil unless cursor.is_a?(Integer) && cursor >= 0
      after = status['stale_after']
      limit = parse_time(after)
      status['stale'] = limit ? now.utc > limit : nil
      return status unless status['stale']
      unless status['messages'].any? { |msg| msg['id'] == 'stale' }
        status['messages'] << {
          'id' => 'stale',
          'text' => 'the last sync is too old',
          'do' => 'run: ug-sync and check the service',
          'since' => after
        }
      end
      status['state'] = 'attention'
      status
    end

    def self.load_public_status(path = DEFAULT_PUBLISHED)
      path = DEFAULT_PUBLISHED if path.nil? || path.to_s.empty?
      st = begin
        File.lstat(path)
      rescue SystemCallError
        raise UG::Error.new(78, 'status', 'the published status is missing or unreadable', 'run ug-sync and check the service')
      end
      if st.symlink? || !st.file?
        raise UG::Error.new(78, 'status', 'the published status is not a plain file', 'run ug-sync to publish it again')
      end
      if st.size > MAX_STATUS
        raise UG::Error.new(78, 'status', 'the published status is too large', 'run ug-sync to publish it again')
      end
      raw = begin
        File.binread(path).force_encoding('UTF-8')
      rescue SystemCallError
        raise UG::Error.new(78, 'status', 'the published status is unreadable', 'run ug-sync and check the service')
      end
      unless raw.valid_encoding?
        raise UG::Error.new(78, 'status', 'the published status is not valid JSON', 'run ug-sync to publish it again')
      end
      data = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise UG::Error.new(78, 'status', 'the published status is not valid JSON', 'run ug-sync to publish it again')
      end
      validate_status!(data)
      data
    end

    def self.read_status(path = DEFAULT_PUBLISHED, now: Time.now.utc)
      data = load_public_status(path)
      if data.key?('event_history')
        history = data['event_history']
        cursor = data['event_cursor']
        history_ok = history.is_a?(Array) && valid_public_events?(history, require_cursor: true)
        history_ok &&= valid_event_history?(history, cursor) if cursor.is_a?(Integer) && cursor >= 0
        unless history_ok
          raise UG::Error.new(78, 'status', 'the published status has an invalid event history', 'run ug-sync to publish it again')
        end
        if data.key?('events')
          events = data['events']
          unless valid_public_events?(events)
            raise UG::Error.new(78, 'status', 'the published status has invalid public events', 'run ug-sync to publish it again')
          end
          overlap = [events.size, history.size].min
          if !events.empty? && (overlap == 0 || history.last(overlap) != events.last(overlap))
            raise UG::Error.new(78, 'status', 'the event history does not match the status', 'run ug-sync to publish it again')
          end
        end
        unless valid_status_occurrences?(data['messages'], history)
          raise UG::Error.new(78, 'missing-occurrence', 'the published status has a missing occurrence in the event stream', 'run ug-sync')
        end
      end
      apply_stale(data, now)
      data
    end

    def initialize(config, data, published)
      @config = config
      @data = data
      @published = published
      paths = self.class.secret_paths(@config).values
      begin
        paths += UG.secret_grant_paths(@config).values
      rescue UG::Error
        nil
      end
      account = @config.is_a?(Hash) && @config['account'].is_a?(Hash) ? @config['account'] : {}
      folder = account['folder']
      if folder.is_a?(String) && !folder.empty?
        paths << folder
        paths << File.join(folder, 'owner')
        paths << File.join(folder, 'secrets')
      end
      source = @config.is_a?(Hash) ? @config['source'] : nil
      paths << source if source.is_a?(String) && !source.empty?
      @redact_paths = paths.select { |path| path.is_a?(String) && !path.empty? }.uniq.sort_by { |path| -path.length }
      @redact_values = begin
        UG::Secrets.scan_values(@config)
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
      if corrupt
        log << log_line(run, stamp, 'messages', 'warning', 'the message state could not be read and was reset')
      end

      held = result && result['held'].is_a?(Array) ? result['held'] : []
      moved = result && result['moved'].is_a?(Array) ? result['moved'] : []
      placed = result && result['placed'].is_a?(Array) ? result['placed'] : []
      unpushed = result ? result['unpushed'] == true : false
      current = {}
      if error
        id = error_id(error)
        current[id] = {
          'id' => id,
          'text' => nonempty(scrub(error.message, 400), 'the sync failed'),
          'do' => nonempty(scrub(error.action, 200), 'run: ug-sync and read the log')
        }
      end
      unless held.empty?
        current['held'] = {
          'id' => 'held',
          'text' => "the sync held back #{held.length} item(s)",
          'do' => 'install the required tool or fix places.yml, then run: ug-sync'
        }
      end
      unless moved.empty?
        current['moved'] = {
          'id' => 'moved',
          'text' => "the sync moved #{moved.length} existing item(s) aside",
          'do' => 'check the moved files in the agent home, then run: ug-sync'
        }
      end
      if unpushed
        current['unpushed'] = {
          'id' => 'unpushed',
          'text' => 'local commits have not been pushed',
          'do' => 'push the commits from the owner checkout, then run: ug-sync'
        }
      end
      secret_messages = self.class.check_secrets(@config)
      secrets_ok = secret_messages.empty?
      secret_messages.each do |msg|
        current[msg['id']] = { 'id' => msg['id'], 'text' => msg['text'], 'do' => msg['do'] }
      end
      tool_facts = tool_review(current, now, result)
      svc = result && result['services'].is_a?(Hash) ? result['services'] : nil
      svc_held = svc && svc['held'].is_a?(Array) ? svc['held'].select { |n| n.is_a?(String) } : []
      unless svc_held.empty?
        current['service-held'] = {
          'id' => 'service-held',
          'text' => "#{svc_held.length} service(s) wait for a required tool",
          'do' => 'install the required tool version or change services.yml, then run: ug-sync'
        }
      end
      if svc && svc['problems'].is_a?(Array)
        svc['problems'].each do |problem|
          next unless problem.is_a?(Hash) && problem['id'].is_a?(String) && problem['text'].is_a?(String)
          id = error_id_for(problem['id'])
          current[id] = {
            'id' => id,
            'text' => nonempty(scrub(problem['text'], 400), 'a service failed'),
            'do' => nonempty(scrub(problem['do'], 200), 'read the log and run: ug-sync')
          }
        end
      end

      alert_argv = alert_command
      # These are changes at this sync, not attempts to deliver queued alerts.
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
        entry = { 'id' => id, 'text' => msg['text'], 'do' => msg['do'], 'since' => since, 'occurrence_id' => occurrence_id }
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
        ordered = new_pending.each_with_index.sort_by do |ev, idx|
          [ev['cursor'].is_a?(Integer) ? ev['cursor'] : 0, idx]
        end.map(&:first)
        pending.concat(ordered)
      end

      history = prune_history(history, now)
      state_out = { 'format' => 1, 'run' => run, 'active' => active, 'pending' => pending, 'event_cursor' => cursor, 'event_history' => history, 'stream_id' => state['stream_id'] }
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
      if alert_failed
        log << log_line(run, stamp, 'alert', 'warning', 'the alert command failed; the event stays queued')
      end
      if alert_held
        log << log_line(run, stamp, 'alert', 'warning', 'alerts wait until the secret check passes')
      end

      old_secret = old_active.keys.select { |id| id.to_s.start_with?('secret:') }
      current_secret = current.keys.select { |id| id.start_with?('secret:') }
      (current_secret - old_secret).sort.each do |id|
        log << log_line(run, stamp, 'sync', 'warning', current[id]['text'])
      end
      (old_secret - current_secret).sort.each do |id|
        name = id.sub(/\Asecret:/, '')
        log << log_line(run, stamp, 'sync', 'info', "the secret problem ended for #{name}")
      end

      if error
        log << log_line(run, stamp, 'sync', 'error', nonempty(scrub(error.message, 400), 'the sync failed'))
      else
        parts = []
        parts << "placed #{placed.length}" unless placed.empty?
        parts << "moved #{moved.length}" unless moved.empty?
        parts << "held #{held.length}" unless held.empty?
        parts << 'local commits not pushed' if unpushed
        base = 'sync finished'
        given = commit.nil? ? '' : scrub(commit.to_s, 70)
        base = "sync finished at #{given}" unless given.empty?
        base = "#{base}: #{parts.join(', ')}" unless parts.empty?
        log << log_line(run, stamp, 'sync', 'info', base)
      end

      prev_commit = previous_commit
      given_commit = commit.nil? ? '' : scrub(commit.to_s, 70)
      delivered = given_commit.empty? ? (prev_commit || 'none') : given_commit
      facts = [
        { 'name' => 'delivered commit', 'text' => delivered },
        { 'name' => 'last look', 'text' => stamp }
      ]
      unless held.empty?
        facts << { 'name' => 'held back', 'text' => "#{held.length} item(s)" }
      end
      if outage
        facts << { 'name' => 'failed source attempts', 'text' => outage['attempts'].to_s }
        if recovered
          elapsed = now.to_i - self.class.parse_time(outage['since']).to_i
          facts << { 'name' => 'source recovery time', 'text' => elapsed.negative? ? 'clock changed' : "#{elapsed} seconds" }
        elsif error
          facts << { 'name' => 'source next action', 'text' => current.fetch(error_id(error))['do'] }
        end
      end
      facts.concat(tool_facts)
      facts.concat(recovery_facts(@config['account']['folder']))
      unless svc_held.empty?
        facts << { 'name' => 'services held', 'text' => "#{svc_held.length} service(s)" }
      end
      if svc && svc['facts'].is_a?(Array)
        svc['facts'].each do |fact|
          next unless fact.is_a?(Hash) && fact['name'].is_a?(String) && fact['text'].is_a?(String)
          facts << { 'name' => scrub(fact['name'], 80), 'text' => scrub(fact['text'], 300) }
        end
      end

      status = {
        'format' => 1,
        'program' => PROGRAM,
        'state' => messages.empty? ? 'ok' : 'attention',
        'facts' => facts,
        'messages' => messages,
        'run' => run.to_s,
        'log' => [log_line(run, stamp, 'sync', error ? 'error' : 'info', error ? 'sync failed' : 'sync finished')],
        'events' => events,
        'event_history' => history,
        'last_run' => stamp,
        'event_cursor' => cursor,
        'stream_id' => state['stream_id'],
        'stale_after' => iso(now + stale_after_seconds)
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

    def tool_review(current, now, sync_result)
      facts = []
      root = @config['account']['folder']
      problems = sync_result.is_a?(Hash) && sync_result['tool_problems'].is_a?(Array) ? sync_result['tool_problems'] : []
      problems.each do |item|
        next unless item.is_a?(Hash) && item['id'] == 'wish-missing'
        next unless item['text'].is_a?(String) && item['do'].is_a?(String)
        current['wish-missing'] = {
          'id' => 'wish-missing',
          'text' => nonempty(scrub(item['text'], 400), 'the wish folder is missing'),
          'do' => nonempty(scrub(item['do'], 200), 'run ug-setup to repair the wish folder')
        }
      end
      wish_pair = UG::Tools.read_wish(root)
      outcome, result_mtime = UG::Tools.read_result(root, with_time: true)
      wish_time = UG::Tools.wish_time(root)
      matched = nil
      refused = nil
      if outcome && outcome['state'] == 'refused'
        if wish_pair && outcome['commit'] == wish_pair[0]['commit']
          refused = outcome
          matched = outcome
        elsif outcome['commit'] == '-'
          result_time = self.class.parse_time(outcome['at'])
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
        current['tools-refused'] = {
          'id' => 'tools-refused',
          'text' => scrub("the tool service refused the wish: #{detail}", 400),
          'do' => 'fix tools.yml or the wish folder, push it again, then run: ug-sync'
        }
      end
      return facts unless wish_pair
      wish, mtime = wish_pair
      elapsed = now.utc - mtime.utc
      names = {}
      wish['tools'].each { |entry| names[entry['name']] = entry }
      if matched && matched['state'] != 'refused'
        matched['tools'].each do |tool|
          next unless names.key?(tool['name'])
          if tool['exit'] == 0
            entry = names[tool['name']]
            state = entry['state'] || 'active'
            text = if state == 'archived'
                     "#{tool['version']} archived"
                   elsif state == 'absent'
                     'absent'
                   else
                     tool['version']
                   end
            facts << { 'name' => "tool #{tool['name']}", 'text' => text }
            next
          end
          code = tool['exit']
          failed_elapsed = elapsed
          if tool['failed_at'].is_a?(String)
            failed_at = self.class.parse_time(tool['failed_at'])
            if failed_at && (delta = now.utc - failed_at.utc) >= 0
              failed_elapsed = delta
            end
          end
          next if code == 69 && failed_elapsed < UG::Tools::RETRY_SECONDS
          detail = scrub(tool['text'].to_s, 300)
          text = "tool #{tool['name']} #{tool['version']} failed with exit #{code}"
          if tool.key?('active_version')
            active = tool['active_version']
            clause = active.nil? ? 'no active version' : "active version #{active}"
            text = "#{text}; #{clause}"
          end
          stage = tool['stage']
          if stage.is_a?(String) && UG::Tools::FAILURE_STAGES.include?(stage)
            text = "#{text}; stage #{stage}"
          end
          error = tool['error']
          if error.is_a?(String) && error.match?(/\A[a-z0-9][a-z0-9._-]{0,63}\z/)
            text = "#{text}; error #{error}"
          end
          retry_value = tool['retry']
          if retry_value.is_a?(String) && UG::Tools::RETRY_DECISIONS.include?(retry_value)
            text = "#{text}; retry #{retry_value}"
          end
          text = "#{text}: #{detail}" unless detail.empty?
          action = tool['action']
          action = if action.is_a?(String) && !action.empty?
                     scrub(action, 200)
                   else
                     'check the tool source and version, or remove it from tools.yml, then push again'
                   end
          id = "tool-failed:#{tool['name']}"
          current[id] = {
            'id' => id,
            'text' => scrub(text, 400),
            'do' => action
          }
        end
      end
      answered = matched && (matched['state'] == 'done' || matched['state'] == 'refused')
      late = !answered && !refused
      if late && elapsed >= UG::Tools::RETRY_SECONDS
        current['tools-late'] = {
          'id' => 'tools-late',
          'text' => 'the tool service did not finish this wish in 15 minutes',
          'do' => 'check the tool service and its log, then wait for the next run'
        }
      end
      facts
    end

    def recovery_facts(root)
      facts = []
      path = File.join(root.to_s, 'recovery.json')
      st = begin
        File.lstat(path)
      rescue SystemCallError
        return facts
      end
      return facts unless st.file? && !st.symlink? && st.size <= 65_536 && (st.mode & 0o022) == 0
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(65_537) }
      rescue SystemCallError
        return facts
      end
      raw = raw.to_s.force_encoding(Encoding::UTF_8)
      return facts unless raw.valid_encoding? && raw.bytesize <= 65_536
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        return facts
      end
      return facts unless doc.is_a?(Hash) && doc['format'] == 1 && doc['tools'].is_a?(Hash)
      safe = lambda do |value|
        value.is_a?(String) && value.match?(/\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/)
      end
      doc['tools'].keys.sort.each do |name|
        next unless name.is_a?(String) && name.match?(/\A[a-z0-9][a-z0-9._-]{0,63}\z/)
        item = doc['tools'][name]
        next unless item.is_a?(Hash)
        parts = []
        stage = item['stage']
        if safe.call(item['pending']) && stage.is_a?(String) &&
           %w[prepared preparing protecting protected trying trial reverting accepted].include?(stage)
          parts << "#{stage} #{item['pending']}"
        end
        parts << "accepted #{item['accepted']}" if safe.call(item['accepted'])
        parts << "held #{item['held']}" if safe.call(item['held'])
        parts << 'cleanup pending' if item['cleanup_pending'] == true
        parts << 'blocked' if item['blocked'] == true
        next if parts.empty?
        facts << { 'name' => scrub("recovery #{name}", 80), 'text' => scrub(parts.join(', '), 140) }
      end
      facts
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

    def occurrence_for(msg)
      value = msg['occurrence_id']
      UUID === value ? value : SecureRandom.uuid
    end

    def event(name, msg, cursor)
      result = msg.slice('id', 'text', 'do', 'since', 'occurrence_id').merge(
        'event' => name, 'event_id' => SecureRandom.uuid
      )
      result['cursor'] = cursor if cursor.is_a?(Integer)
      result
    end

    def scrub(text, limit = 400)
      raw = text.to_s.dup
      @redact_values.each do |value|
        next if value.nil? || value.empty?
        begin
          raw = raw.gsub(value.dup.force_encoding(Encoding::UTF_8).scrub(''), '[removed]')
        rescue Encoding::CompatibilityError, ArgumentError
          next
        end
      end
      @redact_paths.each do |path|
        next if path.empty?
        raw = raw.gsub(/#{Regexp.escape(path)}(?:\/[^\s,;:()\[\]"']*)?/, '[removed]')
      end
      self.class.clean(raw, limit)
    end

    def stale_after_seconds
      value = @config['every'] * 3
      value < 30 ? 30 : value
    end

    def prune_history(history, now)
      cutoff = now - (@config['log_days'] * 86_400)
      kept = history.select do |row|
        time = self.class.parse_time(row['time'])
        time && time >= cutoff
      end
      encoded = kept.map { |row| JSON.generate(row) }
      total = 2 + encoded.inject(0) { |sum, row| sum + row.bytesize } + [kept.size - 1, 0].max
      start = 0
      while start < kept.size && total > MAX_HISTORY_BYTES
        total -= encoded[start].bytesize
        total -= 1 if kept.size - start > 1
        start += 1
      end
      kept[start, kept.size - start] || []
    end

    def alert_command
      @config['alert']
    end

    def log_line(run, stamp, block, level, text)
      {
        'format' => 1,
        'time' => stamp,
        'level' => level,
        'run' => run.to_s,
        'block' => block,
        'text' => self.class.clean(text, 1000)
      }
    end

    def log_path
      File.join(@data, 'log.jsonl')
    end

    def state_path
      File.join(@data, 'messages.json')
    end

    def ensure_data_dir
      return if File.directory?(@data) && !File.symlink?(@data)
      FileUtils.mkdir_p(@data, mode: 0o700)
    end

    def previous_status
      return nil if @published.empty?
      st = begin
        File.lstat(@published)
      rescue SystemCallError
        nil
      end
      return nil unless st && st.file? && !st.symlink? && st.size <= MAX_STATUS
      data = begin
        JSON.parse(File.binread(@published))
      rescue StandardError
        nil
      end
      data.is_a?(Hash) ? data : nil
    rescue StandardError
      nil
    end

    def previous_commit
      prev = previous_status
      return nil unless prev && prev['facts'].is_a?(Array)
      fact = prev['facts'].find { |item| item.is_a?(Hash) && item['name'] == 'delivered commit' }
      text = fact && fact['text']
      text.is_a?(String) && !text.empty? && text != 'none' ? text : nil
    end

    def previous_stream_id
      prev = previous_status
      prev && self.class.valid_stream_id?(prev['stream_id']) ? prev['stream_id'] : SecureRandom.uuid
    end

    def seed_state
      active = {}
      prev = previous_status
      stream_id = prev && self.class.valid_stream_id?(prev['stream_id']) ? prev['stream_id'] : SecureRandom.uuid
      if prev && prev['messages'].is_a?(Array)
        prev['messages'].each do |msg|
          next unless msg.is_a?(Hash)
          next unless msg['id'].is_a?(String) && msg['text'].is_a?(String) && msg['do'].is_a?(String) && msg['since'].is_a?(String)
          active[msg['id']] = {
            'id' => msg['id'],
            'text' => scrub(msg['text'], 400),
            'do' => scrub(msg['do'], 200),
            'since' => msg['since'],
            'occurrence_id' => occurrence_for(msg),
            'alerted' => false
          }
        end
      end
      cursor = prev && prev['event_cursor']
      cursor = 0 unless cursor.is_a?(Integer) && cursor >= 0
      history = prev && prev['event_history']
      history = [] unless self.class.valid_event_history?(history, cursor)
      { 'run' => 0, 'active' => active, 'pending' => [], 'event_cursor' => cursor, 'event_history' => history, 'stream_id' => stream_id }
    end

    def load_state
      path = state_path
      return [seed_state, true] if File.symlink?(path)
      if File.file?(path)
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
            next unless id.is_a?(String) && msg.is_a?(Hash)
            next unless msg['id'].is_a?(String) && msg['text'].is_a?(String) && msg['do'].is_a?(String) && msg['since'].is_a?(String)
            active[id] = {
              'id' => msg['id'],
              'text' => msg['text'],
              'do' => msg['do'],
              'since' => msg['since'],
              'occurrence_id' => occurrence_for(msg),
              'alerted' => msg['alerted'] == true,
              'begin_cursor' => msg['begin_cursor']
            }
          end
        end
        pending = []
        if parsed['pending'].is_a?(Array)
          parsed['pending'].each do |item|
            next unless item.is_a?(Hash)
            next unless item['event'] == 'begin' || item['event'] == 'end'
            next unless item['id'].is_a?(String) && item['text'].is_a?(String) && item['do'].is_a?(String) && item['since'].is_a?(String)
            # A pre-upgrade delivery may already have taken effect without IDs.
            if item.key?('occurrence_id') || item.key?('event_id')
              next unless UUID === item['occurrence_id'] && UUID === item['event_id']
            end
            if item.key?('cursor') && !(item['cursor'].is_a?(Integer) && item['cursor'] >= 0)
              next
            end
            fields = %w[event id text do since]
            fields += %w[occurrence_id event_id] if item.key?('occurrence_id') || item.key?('event_id')
            fields << 'cursor' if item.key?('cursor')
            pending << item.select { |key, _| fields.include?(key) }
          end
        end
        history = parsed.fetch('event_history', [])
        return [seed_state, true] unless self.class.valid_event_history?(history, cursor)
        stream_id = parsed['stream_id']
        stream_id = previous_stream_id unless self.class.valid_stream_id?(stream_id)
        run = parsed['run'].is_a?(Integer) ? parsed['run'] : parsed['run'].to_i
        outage = parsed['source_outage']
        unless outage.is_a?(Hash) && self.class.parse_time(outage['since']) &&
               outage['attempts'].is_a?(Integer) && outage['attempts'].positive?
          outage = nil
        end
        return [{ 'run' => run, 'active' => active, 'pending' => pending, 'event_cursor' => cursor,
                  'event_history' => history, 'stream_id' => stream_id, 'source_outage' => outage }, false]
      end
      [seed_state, false]
    end

    def save_state(state)
      ensure_data_dir
      UG.atomic(state_path, JSON.generate(state) + "\n", 0o600)
    end

    def log_time(line)
      return nil unless line.is_a?(String)
      obj = begin
        JSON.parse(line)
      rescue JSON::ParserError
        nil
      end
      obj.is_a?(Hash) ? self.class.parse_time(obj['time']) : nil
    end

    def write_log(entries, now)
      return if entries.empty?
      ensure_data_dir
      path = log_path
      days = @config['log_days']
      cutoff = now - (days * 86_400)
      fresh = entries.map { |entry| JSON.generate(entry) + "\n" }.join
      need_prune = false
      if File.symlink?(path) || (File.exist?(path) && !File.file?(path))
        raise UG::Error.new(70, 'log', 'the log file is not a plain file', 'fix the log folder')
      end
      if File.file?(path)
        first = begin
          File.open(path, 'r') { |file| file.gets }
        rescue SystemCallError
          nil
        end
        first_time = log_time(first)
        need_prune = first_time.nil? || first_time < cutoff
      end
      if need_prune
        kept = []
        if File.file?(path)
          File.foreach(path) do |raw|
            obj = begin
              JSON.parse(raw)
            rescue JSON::ParserError
              nil
            end
            time = obj.is_a?(Hash) ? self.class.parse_time(obj['time']) : nil
            next if time.nil? || time < cutoff
            kept << JSON.generate(obj) + "\n"
          end
        end
        UG.atomic(path, kept.join + fresh, 0o600)
      else
        File.open(path, File::WRONLY | File::CREAT | File::APPEND, 0o600) { |file| file.write(fresh) }
      end
    end

    def publish(status)
      dir = File.dirname(@published)
      begin
        unless File.directory?(dir)
          begin
            Dir.mkdir(dir, 0o755)
          rescue Errno::EEXIST
            nil
          end
        end
        payload = JSON.generate(status) + "\n"
        if payload.bytesize > MAX_STATUS
          raise UG::Error.new(70, 'status', 'the status is too large to publish', 'reduce the number of published items')
        end
        UG.atomic(@published, payload, 0o644)
      rescue UG::Error
        raise
      rescue StandardError
        raise UG::Error.new(70, 'status', 'cannot publish the status file', 'check the status folder owner and mode')
      end
    end

    def run_alert(ev, argv)
      payload = JSON.generate({ 'format' => 1, 'program' => PROGRAM }.merge(ev).compact) + "\n"
      IO.pipe do |reader, writer|
        writer.write(payload)
        writer.close
        pid = Process.spawn([argv.first, argv.first], *argv.drop(1), in: reader,
                            out: File::NULL, err: File::NULL, pgroup: true)
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + ALERT_TIMEOUT
        loop do
          done, status = Process.waitpid2(pid, Process::WNOHANG)
          return status.success? if done
          break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          sleep 0.05
        end
        begin
          Process.kill('KILL', -pid)
        rescue Errno::ESRCH
          nil
        end
        Process.waitpid(pid)
        false
      end
    rescue SystemCallError
      false
    end
  end
end
