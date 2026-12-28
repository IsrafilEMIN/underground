require 'json'
require 'open3'
require 'rbconfig'
require_relative 'messages'
require_relative 'client_adapter'

module UG
  module PublicReader
    FORMAT = 1
    API_PROGRAM = 'ug-api'
    MCP_PROGRAM = 'ug-mcp'
    SCOPE = 'public'
    GAP_ID = 'event-gap'
    GAP_TEXT = 'event gap'
    GAP_ACTION = 'read the missing events'

    def self.sibling(name)
      path = File.expand_path("../bin/#{name}", __dir__)
      raise "missing public command #{name}" unless File.file?(path)
      path
    end

    def self.run_public(name, arguments)
      out, err, status = Open3.capture3(RbConfig.ruby, sibling(name), *arguments)
      code = status.exitstatus
      code = 70 if code.nil?
      [out, err, code]
    rescue SystemCallError, IOError => error
      ['', "the public command could not be run: #{error.message}\n", 70]
    end

    def self.status_view(published, program: API_PROGRAM)
      path = published || UG::Messages::DEFAULT_PUBLISHED
      found = gap_snapshot(path)
      if found
        snapshot, gap = found
        UG::Messages.apply_stale(snapshot, Time.now.utc)
        view = UG::ClientAdapter.status_view(snapshot, program: program)
        view['state'] = 'attention'
        view['complete'] = false
        view['error'] = GAP_TEXT
        view['action'] = GAP_ACTION
        view['exit'] = 1
        view['facts'] = (view['facts'] || []) + [{ 'name' => 'complete', 'text' => 'false' }]
        view['messages'] = (view['messages'] || []) + [{
          'id' => GAP_ID, 'text' => GAP_TEXT, 'do' => GAP_ACTION, 'since' => snapshot['last_run'].to_s
        }]
        view['gap'] = { 'after' => gap[0], 'before' => gap[1] }
        return view
      end
      status = UG::Messages.read_status(path)
      UG::ClientAdapter.status_view(status, program: program)
    end

    def self.log_result(published, run: nil, last: nil, program: API_PROGRAM)
      filters = []
      filters.push('--run', run.to_s) unless run.nil?
      filters.push('--last', last.to_s) unless last.nil?
      out, err, code = run_public('ug-log', ['--published', published.to_s, '--json', *filters])
      return { 'code' => code, 'stdout' => out, 'stderr' => err } unless code == 0
      rows = begin
        out.lines.map(&:chomp).reject(&:empty?).map { |line| JSON.parse(line) }
      rescue JSON::ParserError
        return { 'code' => 70, 'stdout' => '', 'stderr' => "ug-log: crashed: the public log returned invalid JSON; read the log and fix the program\n" }
      end
      { 'code' => 0, 'view' => UG::ClientAdapter.log_view(rows, program: program) }
    end

    def self.history_gap(snapshot)
      history = snapshot['event_history']
      return nil unless history.is_a?(Array) && !history.empty?
      cursor = snapshot['event_cursor']
      return nil unless cursor.is_a?(Integer) && cursor >= 0
      return nil unless history.all? { |row| UG::Messages.valid_public_event?(row, require_cursor: true) }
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

    def self.gap_snapshot(published)
      snapshot = UG::Messages.load_public_status(published)
      run = snapshot['run']
      last_run = snapshot['last_run']
      return nil unless run.is_a?(String) && run.match?(/\A[0-9]+\z/) && UG::Messages.parse_time(last_run)
      gap = history_gap(snapshot)
      gap ? [snapshot, gap] : nil
    rescue StandardError
      nil
    end

    def self.select_gap_rows(snapshot, cursor: nil, all: false, run: nil, last: nil)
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

    def self.gap_view(snapshot, gap, rows, program: API_PROGRAM)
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

    def self.events_result(published, cursor: nil, all: false, stream: nil, run: nil, last: nil, program: API_PROGRAM)
      if published && !published.to_s.empty?
        found = gap_snapshot(published)
        if found
          snapshot, gap = found
          stream_id = snapshot['stream_id']
          stream_ok = if stream
                        UG::Messages.valid_stream_id?(stream_id) && stream_id == stream
                      else
                        !snapshot.key?('stream_id') || UG::Messages.valid_stream_id?(stream_id)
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
      filters = []
      filters.push('--cursor', cursor.to_s) unless cursor.nil?
      filters.push('--all') if all
      filters.push('--stream', stream.to_s) unless stream.nil?
      filters.push('--run', run.to_s) unless run.nil?
      filters.push('--last', last.to_s) unless last.nil?
      out, err, code = run_public('ug-log', ['--published', published.to_s, '--json', '--events', *filters])
      return { 'code' => code, 'stdout' => out, 'stderr' => err } unless code == 0
      rows = begin
        out.lines.map(&:chomp).reject(&:empty?).map { |line| JSON.parse(line) }
      rescue JSON::ParserError
        return { 'code' => 70, 'stdout' => '', 'stderr' => "ug-log: crashed: the public events returned invalid JSON; read the log and fix the program\n" }
      end
      view = UG::ClientAdapter.events_view(rows, program: program).merge('complete' => true)
      { 'code' => 0, 'view' => view }
    end

    def self.error_doc(error, program:, view:)
      {
        'format' => FORMAT,
        'program' => program,
        'view' => view,
        'scope' => SCOPE,
        'state' => 'attention',
        'error' => UG::Messages.clean(error.message, 300),
        'action' => UG::Messages.clean(error.action || 'run ug-status', 200),
        'exit' => error.code
      }
    end

    def self.safe_stderr_doc(err)
      line = err.to_s.lines.find { |item| item.strip.start_with?('{') }
      return nil unless line
      doc = JSON.parse(line)
      return doc if doc.is_a?(Hash) && doc['format'] == 1 && doc['id'] == 'resync' && doc['resync'] == true
      nil
    rescue JSON::ParserError
      nil
    end

    def self.stderr_error(code, err)
      line = err.to_s.lines.first.to_s.strip
      detail = line
      action = 'run ug-sync'
      if line =~ /\A[^:]+: [^:]+: (.*)\z/
        rest = Regexp.last_match(1)
        parts = rest.split('; ', 2)
        detail = parts[0]
        action = parts[1] if parts[1] && !parts[1].empty?
      end
      UG::Error.new(code, 'public', UG::Messages.clean(detail, 300), UG::Messages.clean(action, 200))
    end

    def self.mcp_tool_result(view, code: 0, is_error: false)
      {
        'content' => [{ 'type' => 'text', 'text' => JSON.generate(view) }],
        'structuredContent' => view,
        'isError' => !!is_error
      }
    end

    def self.mcp_arg_error(view, detail)
      doc = {
        'format' => FORMAT,
        'program' => MCP_PROGRAM,
        'view' => view.to_s,
        'scope' => SCOPE,
        'state' => 'attention',
        'error' => detail,
        'action' => 'use only the documented read-only public arguments',
        'exit' => 64
      }
      mcp_tool_result(doc, is_error: true)
    end

    def self.mcp_public_error(result, program:, view:)
      doc = result['stderr'] ? safe_stderr_doc(result['stderr']) : nil
      return mcp_tool_result(doc, code: result['code'], is_error: true) if doc
      error = stderr_error(result['code'], result['stderr'].to_s)
      mcp_tool_result(error_doc(error, program: program, view: view), code: result['code'], is_error: true)
    end

    def self.mcp_tools
      tools = []
      tools << {
        'name' => 'status',
        'description' => 'Read the published Underground status snapshot (read-only).',
        'inputSchema' => {
          'type' => 'object',
          'properties' => { 'published' => { 'type' => 'string' } },
          'additionalProperties' => false
        }
      }
      tools << {
        'name' => 'log',
        'description' => 'Read the published public sync log summary (read-only).',
        'inputSchema' => {
          'type' => 'object',
          'properties' => {
            'published' => { 'type' => 'string' },
            'run' => { 'type' => 'string' },
            'last' => { 'type' => 'integer', 'minimum' => 1 }
          },
          'additionalProperties' => false
        }
      }
      tools << {
        'name' => 'events',
        'description' => 'Read ordered public message events from a cursor (read-only).',
        'inputSchema' => {
          'type' => 'object',
          'properties' => {
            'published' => { 'type' => 'string' },
            'cursor' => { 'type' => 'integer', 'minimum' => 0 },
            'all' => { 'type' => 'boolean' },
            'stream' => { 'type' => 'string' },
            'run' => { 'type' => 'string' },
            'last' => { 'type' => 'integer', 'minimum' => 1 }
          },
          'additionalProperties' => false
        }
      }
      tools
    end

    def self.mcp_call(name, arguments, default_published)
      args = arguments.is_a?(Hash) ? arguments : nil
      return mcp_arg_error(name, 'arguments must be an object') unless args
      allowed = case name
                when 'status' then %w[published]
                when 'log' then %w[published run last]
                when 'events' then %w[published cursor all stream run last]
                else return mcp_arg_error('error', 'unknown tool; use status, log or events')
                end
      return mcp_arg_error(name, 'unknown argument') unless (args.keys - allowed).empty?
      published = args.key?('published') ? args['published'] : default_published
      if args.key?('published') && (!published.is_a?(String) || published.empty?)
        return mcp_arg_error(name, 'published must be a non-empty path')
      end
      run = args['run']
      return mcp_arg_error(name, 'run must be a non-empty string') if args.key?('run') && (!run.is_a?(String) || run.empty?)
      last = args['last']
      return mcp_arg_error(name, 'last must be a positive integer') if args.key?('last') && (!last.is_a?(Integer) || last < 1)
      cursor = args['cursor']
      return mcp_arg_error(name, 'cursor must be a non-negative integer') if args.key?('cursor') && (!cursor.is_a?(Integer) || cursor < 0)
      all = args.key?('all') ? args['all'] : false
      return mcp_arg_error(name, 'all must be true or false') unless all == true || all == false
      stream = args['stream']
      return mcp_arg_error(name, 'stream must be a non-empty string') if args.key?('stream') && (!stream.is_a?(String) || stream.empty?)
      return mcp_arg_error(name, 'cursor and all cannot be combined') if args.key?('cursor') && args.key?('all')
      case name
      when 'status'
        begin
          view = status_view(published, program: MCP_PROGRAM)
          mcp_tool_result(view, code: view['state'] == 'ok' ? 0 : 1, is_error: view['complete'] == false)
        rescue UG::Error => error
          mcp_tool_result(error_doc(error, program: MCP_PROGRAM, view: 'status'), code: error.code, is_error: true)
        rescue StandardError
          error = UG::Error.new(70, 'crashed', 'the public status could not be read', 'read the log and fix the program')
          mcp_tool_result(error_doc(error, program: MCP_PROGRAM, view: 'status'), code: error.code, is_error: true)
        end
      when 'log'
        return mcp_arg_error(name, 'missing published path') if published.nil? || published.to_s.empty?
        result = log_result(published, run: run, last: last, program: MCP_PROGRAM)
        if result['code'] == 0
          mcp_tool_result(result['view'], code: 0, is_error: false)
        else
          mcp_public_error(result, program: MCP_PROGRAM, view: 'log')
        end
      when 'events'
        return mcp_arg_error(name, 'missing published path') if published.nil? || published.to_s.empty?
        result = events_result(published, cursor: cursor, all: all, stream: stream, run: run, last: last, program: MCP_PROGRAM)
        if result['view']
          mcp_tool_result(result['view'], code: result['code'], is_error: result['gap'] == true)
        else
          mcp_public_error(result, program: MCP_PROGRAM, view: 'events')
        end
      end
    end

    def self.mcp_handle(message, default_published = nil)
      return nil unless message.is_a?(Hash)
      id = message.key?('id') ? message['id'] : nil
      method = message['method']
      unless method.is_a?(String)
        return { 'jsonrpc' => '2.0', 'id' => id, 'error' => { 'code' => -32600, 'message' => 'Invalid Request' } }
      end
      return nil if method.start_with?('notifications/') || !message.key?('id')
      params = message['params'].is_a?(Hash) ? message['params'] : {}
      result = case method
               when 'initialize'
                 version = params['protocolVersion'].is_a?(String) && !params['protocolVersion'].empty? ? params['protocolVersion'] : '2024-11-05'
                 {
                   'protocolVersion' => version,
                   'capabilities' => { 'tools' => {} },
                   'serverInfo' => { 'name' => MCP_PROGRAM, 'version' => '1' },
                   'instructions' => 'Read-only Underground public primitives: status, log and events.'
                 }
               when 'ping'
                 {}
               when 'tools/list'
                 { 'tools' => mcp_tools }
               when 'tools/call'
                 tool = params['name']
                 unless tool.is_a?(String)
                   return { 'jsonrpc' => '2.0', 'id' => id, 'result' => mcp_arg_error('error', 'missing tool name') }
                 end
                 mcp_call(tool, params['arguments'], default_published)
               else
                 return { 'jsonrpc' => '2.0', 'id' => id, 'error' => { 'code' => -32601, 'message' => 'Method not found' } }
               end
      { 'jsonrpc' => '2.0', 'id' => id, 'result' => result }
    end
  end
end
