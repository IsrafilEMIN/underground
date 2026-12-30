require 'json'
require 'time'
require 'etc'
require_relative 'result'
require_relative 'schema'

module UG
  module Events
    FORMAT = 1
    PROGRAM = 'underground'
    CLIENT_PROGRAM = 'ug-client'
    DEFAULT_PUBLISHED = '/Users/Shared/underground-status/underground.json'
    MAX_STATUS = 1_048_576
    UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
    PUBLIC_EVENT_FIELDS = %w[format time run event id since occurrence_id cursor].freeze
    RESYNC_MESSAGES = {
      'stream_mismatch' => ['the event stream changed', 'reload the status snapshot and resume from its event_cursor'],
      'cursor_future' => ['the event cursor is ahead of the published snapshot', 'reload the status snapshot and resume from its event_cursor'],
      'cursor_expired' => ['the requested event cursor is outside the retained event history', 'reload the status snapshot and resume from its event_cursor'],
      'out_of_retention' => ['the retained event history no longer covers the requested cursor', 'reload the status snapshot and resume from its event_cursor']
    }.freeze
    SCOPE = 'public'
    GAP_ID = 'event-gap'
    GAP_TEXT = 'event gap'
    GAP_ACTION = 'read the missing events'
    PUBLIC_LOG_SUCCESS = 'sync finished'
    DELIVERED_COMMIT_FACT = 'delivered commit'
    STATUS_TABLE = {
      'format' => { type: 'integer', required: true, value: 1 },
      'program' => { type: 'string', required: true, value: PROGRAM },
      'state' => { type: 'string', required: true, value: %w[ok attention] },
      'facts' => { type: 'array', required: true, of: {
        type: 'map', extra: true, fields: {
          'name' => { type: 'string', required: true },
          'text' => { type: 'string', required: true }
        }
      } },
      'messages' => { type: 'array', required: true, of: {
        type: 'map', extra: true, fields: {
          'id' => { type: 'string', required: true },
          'text' => { type: 'string', required: true },
          'do' => { type: 'string', required: true },
          'since' => { type: 'string', required: true },
          'occurrence_id' => { type: 'string', pattern: UUID }
        }
      } }
    }.freeze
    EVENT_TABLE = {
      'format' => { type: 'integer', required: true, value: 1 },
      'time' => { type: 'string', required: true, pattern: ->(value) { !parse_time(value).nil? } },
      'run' => { type: 'string', required: true, pattern: /\A[0-9]+\z/ },
      'event' => { type: 'string', required: true, value: %w[begin end] },
      'id' => { type: 'string', required: true, min: 1 },
      'since' => { type: 'string', required: true, pattern: ->(value) { !parse_time(value).nil? } },
      'occurrence_id' => { type: 'string', pattern: UUID },
      'cursor' => { type: 'integer', pattern: ->(value) { value >= 1 } }
    }.freeze

    module_function

    def parse_time(value)
      return nil unless value.is_a?(String)
      begin
        Time.iso8601(value).utc
      rescue ArgumentError
        nil
      end
    end

    def valid_stream_id?(value)
      value.is_a?(String) && UUID.match?(value)
    end

    def resync_payload(reason)
      text, advice = RESYNC_MESSAGES.fetch(reason)
      code = Result.codes.fetch('settings')[0]
      {
        'format' => FORMAT,
        'program' => PROGRAM,
        'id' => 'resync',
        'resync' => true,
        'reason' => reason,
        'text' => text,
        'do' => advice,
        'exit' => code
      }
    end

    def resync(reason)
      $stderr.puts(JSON.generate(resync_payload(reason)))
      exit 78
    end

    def valid_public_event?(row, latest: false, run: nil, time: nil, require_cursor: false)
      return false unless Schema.valid?(row, EVENT_TABLE, allow_extra: false)
      return false if require_cursor && !row.key?('cursor')
      return false if latest && (row['run'] != run || row['time'] != time)
      true
    end

    def valid_public_events?(events, latest: false, run: nil, time: nil, require_cursor: false)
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

    def valid_event_occurrences?(events)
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

    def valid_status_occurrences?(messages, history)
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

    def valid_event_history?(history, latest_cursor = nil)
      return false unless valid_public_events?(history, require_cursor: true)
      return true if latest_cursor.nil?
      return false unless latest_cursor.is_a?(Integer) && latest_cursor >= 0
      return true if history.empty?
      history.last['cursor'] == latest_cursor
    end

    def status_error(error)
      path = Array(error.path)
      return 'not a map' if path.empty?
      case path[0]
      when 'format' then 'not format 1'
      when 'program' then 'wrong program'
      when 'state' then 'wrong state'
      when 'facts'
        return 'facts is not a list' if path.length == 1
        return 'a fact is not a map' if path.length == 2
        path[2] == 'name' ? 'a fact name is not text' : 'a fact text is not text'
      when 'messages'
        return 'messages is not a list' if path.length == 1
        return 'a message is not a map' if path.length == 2
        path[2] == 'occurrence_id' ? 'a message occurrence_id is not a UUID' : "a message #{path[2]} is not text"
      end
    end

    def validate_status!(data)
      Schema.check(data, STATUS_TABLE, allow_extra: true)
      data
    rescue Schema::Invalid => error
      why = status_error(error)
      raise UG::Error.new(78, 'status', "the published status is not valid: #{why}", 'run ug-sync to publish it again')
    end

    def apply_stale(status, now)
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

    def load_public_status(path = DEFAULT_PUBLISHED)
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

    def read_status(path = DEFAULT_PUBLISHED, now: Time.now.utc)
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

    def history_gap(snapshot)
      history = snapshot['event_history']
      return nil unless history.is_a?(Array) && !history.empty?
      cursor = snapshot['event_cursor']
      return nil unless cursor.is_a?(Integer) && cursor >= 0
      return nil unless history.all? { |row| valid_public_event?(row, require_cursor: true) }
      return nil unless history.last['cursor'] == cursor
      previous = nil
      history.each do |row|
        current = row['cursor']
        return [previous, current] if previous && current > previous + 1
        return nil if previous && current <= previous
        previous = current
      end
      nil
    end

    def gap_snapshot(published)
      snapshot = load_public_status(published)
      run = snapshot['run']
      last_run = snapshot['last_run']
      return nil unless run.is_a?(String) && run.match?(/\A[0-9]+\z/) && parse_time(last_run)
      gap = history_gap(snapshot)
      gap ? [snapshot, gap] : nil
    rescue StandardError
      nil
    end

    def select_gap_rows(snapshot, cursor: nil, all: false, run: nil, last: nil)
      history = snapshot['event_history'].is_a?(Array) ? snapshot['event_history'] : []
      rows = if all || cursor == 0
               history
             elsif cursor
               history.select { |row| row.is_a?(Hash) && row['cursor'].to_i > cursor }
             else
               snapshot['events'].is_a?(Array) ? snapshot['events'] : []
             end
      rows = rows.select { |row| row.is_a?(Hash) && row['run'] == run } if run
      rows = rows.last(last) if last.is_a?(Integer) && last < rows.size
      rows
    end

    def gap_view(snapshot, gap, rows, program: 'ug-api')
      stamp = snapshot['last_run'].is_a?(String) ? snapshot['last_run'] : ''
      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'events',
        'scope' => SCOPE,
        'state' => 'attention',
        'complete' => false,
        'error' => GAP_TEXT,
        'action' => GAP_ACTION,
        'exit' => 1,
        'facts' => [{ 'name' => 'complete', 'text' => 'false' }],
        'messages' => [{ 'id' => GAP_ID, 'text' => GAP_TEXT, 'do' => GAP_ACTION, 'since' => stamp }],
        'gap' => { 'after' => gap[0], 'before' => gap[1] },
        'count' => rows.length,
        'last_cursor' => rows.last && rows.last['cursor'],
        'events' => rows
      }
    end

    def status_view(status, program: CLIENT_PROGRAM)
      raise ArgumentError, 'status must be a Hash' unless status.is_a?(Hash)

      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'status',
        'scope' => 'public',
        'state' => status['state'],
        'last_run' => status['last_run'],
        'stale_after' => status['stale_after'],
        'age_seconds' => status['age_seconds'],
        'stale' => status['stale'],
        'event_cursor' => status['event_cursor'],
        'stream_id' => status['stream_id'],
        'last_verified_success' => last_verified_success(status),
        'facts' => facts_view(status['facts']),
        'messages' => messages_view(status['messages']),
        'run' => status.key?('run') ? status['run'] : nil,
        'log' => status.key?('log') ? status['log'] : nil,
        'events' => status.key?('events') ? status['events'] : nil
      }
    end

    def status_read(published, gap: true, program: 'ug-api')
      path = published || DEFAULT_PUBLISHED
      if gap
        found = gap_snapshot(path)
        if found
          snapshot, gap_pair = found
          apply_stale(snapshot, Time.now.utc)
          view = status_view(snapshot, program: program)
          view['state'] = 'attention'
          view['complete'] = false
          view['error'] = GAP_TEXT
          view['action'] = GAP_ACTION
          view['exit'] = 1
          view['facts'] = (view['facts'] || []) + [{ 'name' => 'complete', 'text' => 'false' }]
          view['messages'] = (view['messages'] || []) + [{
            'id' => GAP_ID, 'text' => GAP_TEXT, 'do' => GAP_ACTION, 'since' => snapshot['last_run'].to_s
          }]
          view['gap'] = { 'after' => gap_pair[0], 'before' => gap_pair[1] }
          return view
        end
      end
      status = read_status(path)
      status_view(status, program: program)
    end

    def log_view(rows, program: CLIENT_PROGRAM)
      raise ArgumentError, 'log rows must be an Array' unless rows.is_a?(Array)

      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'log',
        'scope' => 'public',
        'count' => rows.length,
        'log' => rows
      }
    end

    def events_view(rows, program: CLIENT_PROGRAM)
      raise ArgumentError, 'event rows must be an Array' unless rows.is_a?(Array)

      last = nil
      rows.reverse_each do |row|
        next unless row.is_a?(Hash) && row['cursor'].is_a?(Integer)
        last = row['cursor']
        break
      end
      {
        'format' => FORMAT,
        'program' => program,
        'view' => 'events',
        'scope' => 'public',
        'count' => rows.length,
        'last_cursor' => last,
        'events' => rows
      }
    end

    def services_view(result)
      raise ArgumentError, 'service view must be a Hash' unless result.is_a?(Hash)

      {
        'format' => FORMAT,
        'program' => CLIENT_PROGRAM,
        'view' => 'services',
        'scope' => 'agent',
        'enabled' => result['enabled'],
        'result' => result['result']
      }
    end

    def facts_view(facts)
      return [] unless facts.is_a?(Array)

      facts.map do |fact|
        next nil unless fact.is_a?(Hash)
        { 'name' => fact['name'], 'text' => fact['text'] }
      end.compact
    end

    def messages_view(messages)
      return [] unless messages.is_a?(Array)

      messages.map do |msg|
        next nil unless msg.is_a?(Hash)
        item = {
          'id' => msg['id'],
          'text' => msg['text'],
          'do' => msg['do'],
          'since' => msg['since']
        }
        item['occurrence_id'] = msg['occurrence_id'] if msg['occurrence_id'].is_a?(String)
        item
      end.compact
    end

    def last_verified_success(status)
      log = status['log']
      return nil unless log.is_a?(Array)
      row = log.find do |entry|
        entry.is_a?(Hash) && entry['level'] == 'info' && entry['text'] == PUBLIC_LOG_SUCCESS
      end
      return nil unless row
      delivered = nil
      if status['facts'].is_a?(Array)
        fact = status['facts'].find do |entry|
          entry.is_a?(Hash) && entry['name'] == DELIVERED_COMMIT_FACT
        end
        value = fact && fact['text']
        delivered = value if value.is_a?(String) && !value.empty? && value != 'none'
      end
      {
        'run' => row['run'],
        'time' => row['time'],
        'delivered_commit' => delivered
      }
    end

    def settings_failure(detail)
      error = UG::Error.new(78, 'settings', detail)
      { 'code' => 78, 'stderr' => Result.fail_line('ug-log', error) + "\n" }
    end

    def resync_result(reason)
      payload = resync_payload(reason)
      { 'code' => 78, 'stderr' => JSON.generate(payload) + "\n", 'resync' => payload }
    end

    def read_published(published, events: false, run: nil, last: nil, cursor: nil, all: false, stream: nil, name: nil)
      snapshot = begin
        read_status(published)
      rescue UG::Error => error
        return { 'code' => error.code, 'stderr' => Result.fail_line('ug-log', error) + "\n" }
      rescue StandardError
        return { 'code' => 70, 'stderr' => Result.stop_line('ug-log', 'crashed', 'the log could not be read') + "\n" }
      end
      run_id = snapshot['run']
      last_run = snapshot['last_run']
      replay = events && (!cursor.nil? || all)
      base_valid = run_id.is_a?(String) && run_id.match?(/\A[0-9]+\z/) && parse_time(last_run)
      if events
        records = snapshot['events']
        valid = base_valid && valid_public_events?(records, latest: true, run: run_id, time: last_run)
      else
        records = snapshot['log']
        valid = base_valid && records.is_a?(Array) && records.size == 1 && records.all? do |row|
          row.is_a?(Hash) && row['format'] == 1 && row['run'] == run_id &&
            row['time'] == last_run && row['block'] == 'sync' &&
            %w[info error].include?(row['level']) && row['text'].is_a?(String)
        end
      end
      return settings_failure('missing or invalid public records; run ug-sync') unless valid
      if events
        stream_id = snapshot['stream_id']
        if stream
          unless valid_stream_id?(stream_id) && stream_id == stream
            return resync_result('stream_mismatch')
          end
        elsif snapshot.key?('stream_id') && !valid_stream_id?(stream_id)
          return resync_result('stream_mismatch')
        end
      end
      if replay
        event_cursor = snapshot['event_cursor']
        return settings_failure('missing or invalid event cursor; run ug-sync') unless event_cursor.is_a?(Integer) && event_cursor >= 0
        history = snapshot['event_history']
        return settings_failure('missing or invalid event history; run ug-sync') unless valid_event_history?(history, event_cursor)
        overlap = [records.size, history.size].min
        if !records.empty? && (overlap == 0 || history.last(overlap) != records.last(overlap))
          return settings_failure('the event history does not match the status; run ug-sync')
        end
        if all
          unless event_cursor == 0 || (!history.empty? && history.first['cursor'] == 1)
            return resync_result('out_of_retention')
          end
          records = history
        elsif cursor > event_cursor
          return resync_result('cursor_future')
        elsif cursor == event_cursor
          records = []
        elsif history.empty? || history.first['cursor'] > cursor + 1
          return resync_result(cursor == 0 ? 'out_of_retention' : 'cursor_expired')
        else
          records = history.select { |row| row['cursor'] > cursor }
        end
        records = records.select { |row| row['run'] == run } if run
      else
        return { 'code' => 0, 'rows' => [] } if (run && run != run_id) || (name && name != 'sync')
      end
      records = records.last(last) if last && last < records.size
      { 'code' => 0, 'rows' => records }
    end

    def log_access(account, program = 'ug-log')
      owner = account['owner'].to_s
      agent = account['name'].to_s
      owner_uid = begin
        Etc.getpwnam(owner).uid
      rescue ArgumentError
        nil
      end
      Result.stop(program, 'settings', 'account.owner is not a known user') if owner_uid.nil?
      agent_uid = begin
        Etc.getpwnam(agent).uid
      rescue ArgumentError
        nil
      end
      folder = account['folder'].to_s
      folder = '/opt/underground' if folder.empty?
      log_path = File.join(folder, 'owner', 'log.jsonl')
      agent_log = false
      if Process.uid != owner_uid
        if !agent.empty? && agent_uid && Process.uid == agent_uid
          pw = Etc.getpwuid(Process.uid)
          home = pw && pw.dir.is_a?(String) ? pw.dir : ''
          if home.empty? || !home.start_with?('/') || home == '/'
            Result.stop(program, 'settings', 'the agent home is not valid')
          end
          log_path = File.join(home, '.local/state/underground/log.jsonl')
          agent_log = true
          st = Files.lstat(log_path)
          if st
            if st.symlink? || !st.file? || st.uid != Process.uid || (st.mode & 0o077) != 0
              Result.stop(program, 'settings', 'the agent log file is not a safe agent-owned file')
            end
            real_home = begin
              File.realpath(home)
            rescue SystemCallError
              nil
            end
            real_parent = begin
              File.realpath(File.dirname(log_path))
            rescue SystemCallError
              nil
            end
            expected = real_home ? File.join(real_home, '.local/state/underground') : nil
            if expected.nil? || real_parent != expected
              Result.stop(program, 'settings', 'the agent log folder is not safe')
            end
          end
        else
          Result.stop(program, 'refused', "this command runs as the owner #{owner} only")
        end
      end
      [log_path, agent_log]
    end

    def log_parse(line, name, run_filter)
      return nil if line.nil? || line.empty?
      obj = begin
        JSON.parse(line)
      rescue JSON::ParserError
        nil
      end
      return nil unless obj.is_a?(Hash) && obj['format'] == 1
      return nil unless obj['time'].is_a?(String) && obj['level'].is_a?(String)
      return nil unless obj['text'].is_a?(String) && obj['run'].is_a?(String) && obj['block'].is_a?(String)
      return nil if name && obj['block'] != name
      return nil if run_filter && obj['run'] != run_filter
      [obj, line]
    end

    def log_result(published, run: nil, last: nil, program: 'ug-api')
      result = read_published(published.to_s, run: run, last: last)
      unless result['code'] == 0
        return { 'code' => result['code'], 'stdout' => '', 'stderr' => result['stderr'] }
      end
      { 'code' => 0, 'view' => log_view(result['rows'], program: program) }
    end

    def events_result(published, cursor: nil, all: false, stream: nil, run: nil, last: nil, program: 'ug-api',
                      gap: true, complete: true)
      if gap && published && !published.to_s.empty?
        found = gap_snapshot(published)
        if found
          snapshot, gap = found
          stream_id = snapshot['stream_id']
          stream_ok = if stream
                        valid_stream_id?(stream_id) && stream_id == stream
                      else
                        !snapshot.key?('stream_id') || valid_stream_id?(stream_id)
                      end
          event_cursor = snapshot['event_cursor']
          history = snapshot['event_history']
          cursor_ok = cursor.nil? || cursor <= event_cursor
          retention_ok = if all
                           event_cursor == 0 || (!history.empty? && history.first['cursor'] == 1)
                         elsif cursor
                           !history.empty? && history.first['cursor'] <= cursor + 1
                         else
                           true
                         end
          if stream_ok && cursor_ok && retention_ok
            rows = select_gap_rows(snapshot, cursor: cursor, all: all, run: run, last: last)
            return { 'code' => 1, 'gap' => true, 'view' => gap_view(snapshot, gap, rows, program: program) }
          end
        end
      end
      result = read_published(published.to_s, events: true, cursor: cursor, all: all, stream: stream, run: run, last: last)
      unless result['code'] == 0
        return { 'code' => result['code'], 'stdout' => '', 'stderr' => result['stderr'] }
      end
      view = events_view(result['rows'], program: program)
      view = view.merge('complete' => true) if complete
      { 'code' => 0, 'view' => view }
    end
  end
end
