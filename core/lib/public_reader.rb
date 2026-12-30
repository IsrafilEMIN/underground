require 'json'
require 'open3'
require 'rbconfig'
require_relative 'events'
require_relative 'result'
require_relative 'files'
require_relative 'cli'

module UG
  module PublicReader
    FORMAT = Events::FORMAT
    API_PROGRAM = 'ug-api'
    MCP_PROGRAM = 'ug-mcp'
    SCOPE = Events::SCOPE
    MCP_CHECKS = {
      'published' => [->(value) { value.is_a?(String) && !value.empty? }, 'published must be a non-empty path'],
      'run' => [->(value) { value.is_a?(String) && !value.empty? }, 'run must be a non-empty string'],
      'last' => [->(value) { value.is_a?(Integer) && value >= 1 }, 'last must be a positive integer'],
      'cursor' => [->(value) { value.is_a?(Integer) && value >= 0 }, 'cursor must be a non-negative integer'],
      'all' => [->(value) { value == true || value == false }, 'all must be true or false'],
      'stream' => [->(value) { value.is_a?(String) && !value.empty? }, 'stream must be a non-empty string']
    }.freeze
    MCP_TOOLS = {
      'status' => {
        'description' => 'Read the published Underground status snapshot (read-only).',
        'properties' => { 'published' => { 'type' => 'string' } }
      },
      'log' => {
        'description' => 'Read the published public sync log summary (read-only).',
        'properties' => {
          'published' => { 'type' => 'string' },
          'run' => { 'type' => 'string' },
          'last' => { 'type' => 'integer', 'minimum' => 1 }
        }
      },
      'events' => {
        'description' => 'Read ordered public message events from a cursor (read-only).',
        'properties' => {
          'published' => { 'type' => 'string' },
          'cursor' => { 'type' => 'integer', 'minimum' => 0 },
          'all' => { 'type' => 'boolean' },
          'stream' => { 'type' => 'string' },
          'run' => { 'type' => 'string' },
          'last' => { 'type' => 'integer', 'minimum' => 1 }
        }
      }
    }.freeze

    def self.cli(program, argv)
      if argv == ['help', 'exits']
        print Result.codes_text
        exit 0
      end
      args = CLI.parse(program, argv)
      Result.stop(program, 'usage', args[:error]) if args[:error]
      args
    end

    def self.command(program, argv)
      args = cli(program, argv)
      usage = ->(text) { Result.stop(program, 'usage', text) }
      action = args[:positional].first
      usage.call(CLI::SPECS.fetch(program)[:usage]) unless action
      opts = args[:values]
      published = opts[:published]
      root = opts[:root]
      filters = opts.keys & %i[run last cursor all stream]
      api = program == API_PROGRAM
      case action
      when 'status'
        usage.call('status takes only --published PATH') if root || !filters.empty?
        view = read_or_stop(program, 'the public status could not be read') do
          Events.status_read(published, gap: api, program: program)
        end
        puts JSON.generate(view)
        return view['state'] == 'ok' ? 0 : 1
      when 'services'
        usage.call('services needs --root PATH') unless root
        usage.call('services takes only --root PATH') if published || !filters.empty?
        return service_status(program, root)
      end
      usage.call("#{action} needs --published PATH") unless published
      if action == 'log'
        usage.call('log takes only --published PATH, --run ID and --last N') if root || (filters & %i[cursor all stream]).any?
        result = Events.log_result(published, run: opts[:run], last: opts[:last], program: program)
      else
        usage.call('events takes only --published PATH and event filters') if root
        usage.call('use either --cursor or --all, not both') if opts[:cursor] && opts[:all]
        result = Events.events_result(published, cursor: opts[:cursor], all: opts.fetch(:all, false),
                                      stream: opts[:stream], run: opts[:run], last: opts[:last],
                                      program: program, gap: api, complete: api)
      end
      if result['view']
        puts JSON.generate(result['view'])
      else
        $stderr.write(result['stderr'].to_s)
      end
      result['code']
    end

    def self.read_or_stop(program, detail)
      yield
    rescue UG::Error => error
      Result.fail_with(program, error)
    rescue StandardError
      Result.stop(program, 'crashed', detail)
    end

    def self.status_command(program, argv)
      args = cli(program, argv)
      json_out = args[:values][:json]
      published = args[:values][:published]
      status = read_or_stop(program, 'the status could not be read') do
        Events.read_status(published || Events::DEFAULT_PUBLISHED)
      end
      if json_out
        puts JSON.generate(status)
      else
        puts "underground: #{status['state']}"
        age = status['age_seconds']
        puts "  age: #{age ? "#{age}s" : 'unknown'}"
        stale = case status['stale']
                when true then 'yes'
                when false then 'no'
                else 'unknown'
                end
        puts "  stale: #{stale}"
        puts "  event cursor: #{status['event_cursor'] || 'unknown'}"
        status['facts'].each { |fact| puts "  #{fact['name']}: #{fact['text']}" }
        status['messages'].each { |msg| puts "  ! #{msg['text']} (#{msg['do']})" }
      end
      status['state'] == 'ok' ? 0 : 1
    end

    def self.log_emit(obj, line, json_out)
      if json_out
        puts(line || JSON.generate(obj))
      else
        puts "#{obj['time']} #{obj['level']} #{obj['block']} [run #{obj['run']}] #{obj['text']}"
      end
    end

    def self.log_command(program, argv)
      args = cli(program, argv)
      opts = args[:values]
      config_path = opts[:config]
      published = opts[:published]
      events = opts[:events]
      name = args[:positional].first
      last = opts[:last]
      run_filter = opts[:run]
      cursor_filter = opts[:cursor]
      stream_filter = opts[:stream]
      all_events = opts[:all] || false
      follow = opts[:follow]
      json_out = opts[:json]
      if (opts.key?(:cursor) || all_events) && !events
        Result.stop(program, 'usage', '--cursor and --all require --events')
      end
      if !stream_filter.nil? && !events
        Result.stop(program, 'usage', '--stream requires --events')
      end
      if opts.key?(:cursor) && all_events
        Result.stop(program, 'usage', 'use either --cursor or --all, not both')
      end
      if events && (!published || !json_out || name)
        Result.stop(program, 'usage', '--events requires --published PATH --json and no block name')
      end
      if published
        if config_path || follow || published.empty?
          Result.stop(program, 'usage', 'use --published PATH without --config or --follow')
        end
        result = Events.read_published(published, events: events, run: run_filter, last: last,
                                       cursor: cursor_filter, all: all_events, stream: stream_filter, name: name)
        unless result['code'] == 0
          $stderr.write(result['stderr']) unless result['stderr'].to_s.empty?
          return result['code']
        end
        result['rows'].each { |row| log_emit(row, nil, json_out) }
        return 0
      end
      if config_path.nil? || config_path.empty?
        Result.stop(program, 'settings', 'missing --config <path>')
      end
      local_log(program, config_path, name, run_filter, last, follow, json_out)
    end

    def self.local_log(program, config_path, name, run_filter, last, follow, json_out)
      require_relative 'sync'
      config_error = nil
      begin
        config = UG.config(config_path)
      rescue UG::Error => e
        config = nil
        config_error = e
      end
      if config.nil?
        manifest = Files.read_json(config_path, 1_048_576)
        account = manifest.is_a?(Hash) && manifest['format'] == 1 ? manifest['account'] : nil
        unless account.is_a?(Hash) && account['name'].is_a?(String) &&
               account['owner'].is_a?(String) && account['folder'].is_a?(String)
          raise config_error
        end
        config = { 'account' => account }
      end
      account = config['account'].is_a?(Hash) ? config['account'] : {}
      log_path, agent_log = Events.log_access(account, program)
      limit = last || 50
      initial = []
      offset = 0
      seen_ino = nil
      if follow
        st = Files.lstat(log_path)
        if st && st.file? && !st.symlink?
          seen_ino = st.ino
          offset = st.size
          data = Files.read(log_path, offset, before: st)
          initial = data.to_s.each_line.map(&:chomp) if data
        end
      elsif File.file?(log_path) && !File.symlink?(log_path)
        begin
          File.foreach(log_path) { |line| initial << line.chomp }
        rescue SystemCallError
          Result.stop(program, 'settings', 'the log file cannot be read')
        end
      end
      selected = initial.map { |line| Events.log_parse(line, name, run_filter) }.compact
      selected = selected.last(limit) unless selected.empty?
      selected.each { |obj, line| log_emit(obj, line, json_out) }
      return 0 unless follow
      $stdout.sync = true
      loop do
        begin
          lst = Files.lstat(log_path)
          if agent_log && (!lst || lst.symlink? || !lst.file? || lst.uid != Process.uid || (lst.mode & 0o077) != 0)
            sleep 0.5
            next
          end
          st = File.stat(log_path)
          if seen_ino != st.ino || st.size < offset
            seen_ino = st.ino
            offset = 0
          end
          if st.size > offset
            File.open(log_path, 'r') do |file|
              file.seek(offset)
              data = file.read
              offset = file.pos
              data.to_s.each_line do |raw|
                parsed = Events.log_parse(raw.chomp, name, run_filter)
                log_emit(parsed[0], parsed[1], json_out) if parsed
              end
            end
          end
        rescue SystemCallError
          nil
        end
        sleep 0.5
      end
    rescue UG::Error => error
      Result.fail_with(program, error)
    rescue StandardError
      Result.stop(program, 'crashed', 'the log could not be read')
    end

    def self.mcp_command(argv)
      args = cli(MCP_PROGRAM, argv)
      default_published = args[:values][:published]
      $stdin.each_line do |line|
        text = line.strip
        next if text.empty?
        message = begin
          JSON.parse(text)
        rescue JSON::ParserError
          response = { 'jsonrpc' => '2.0', 'id' => nil, 'error' => { 'code' => -32700, 'message' => 'Parse error' } }
          $stdout.puts(JSON.generate(response))
          $stdout.flush
          next
        end
        response = mcp_handle(message, default_published)
        next if response.nil?
        $stdout.puts(JSON.generate(response))
        $stdout.flush
      end
      0
    end

    def self.service_status(program, root)
      out, err, code = run_public('ug-switch', ['--root', root, '--json', 'status'])
      if code == 70 && err.start_with?('the public command could not be run:')
        Result.stop(program, 'crashed', err.strip)
      end
      unless code.zero?
        $stdout.write(out)
        $stderr.write(err)
        return code
      end
      result = JSON.parse(out)
      Result.stop(program, 'crashed', 'the public service status is not an object') unless result.is_a?(Hash)
      puts JSON.generate(Events.services_view(result))
      0
    rescue JSON::ParserError
      Result.stop(program, 'crashed', 'the public service status returned invalid JSON')
    end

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

    def self.attention_view(program, view, detail, action, code)
      Events.base_view(program, view).merge(
        'state' => 'attention',
        'error' => detail,
        'action' => action,
        'exit' => code
      )
    end

    def self.error_doc(error, program:, view:)
      attention_view(program, view, Result.clean(error.message, 300), Result.clean(error.action || 'run ug-status', 200), error.code)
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
      UG::Error.new(code, 'public', Result.clean(detail, 300), Result.clean(action, 200))
    end

    def self.mcp_tool_result(view, code: 0, is_error: false)
      {
        'content' => [{ 'type' => 'text', 'text' => JSON.generate(view) }],
        'structuredContent' => view,
        'isError' => !!is_error
      }
    end

    def self.mcp_arg_error(view, detail)
      doc = attention_view(MCP_PROGRAM, view.to_s, detail, 'use only the documented read-only public arguments', 64)
      mcp_tool_result(doc, is_error: true)
    end

    def self.mcp_public_error(result, program:, view:)
      doc = result['stderr'] ? safe_stderr_doc(result['stderr']) : nil
      return mcp_tool_result(doc, is_error: true) if doc
      error = stderr_error(result['code'], result['stderr'].to_s)
      mcp_tool_result(error_doc(error, program: program, view: view), is_error: true)
    end

    def self.mcp_tools
      tools = []
      MCP_TOOLS.each do |name, spec|
        tools << {
          'name' => name,
          'description' => spec['description'],
          'inputSchema' => {
            'type' => 'object',
            'properties' => spec['properties'].dup,
            'additionalProperties' => false
          }
        }
      end
      tools
    end

    def self.mcp_call(name, arguments, default_published)
      args = arguments.is_a?(Hash) ? arguments : nil
      return mcp_arg_error(name, 'arguments must be an object') unless args
      spec = MCP_TOOLS[name]
      return mcp_arg_error('error', 'unknown tool; use status, log or events') unless spec
      return mcp_arg_error(name, 'unknown argument') unless (args.keys - spec['properties'].keys).empty?
      %w[published run last cursor all stream].each do |key|
        next unless args.key?(key)
        check, message = MCP_CHECKS[key]
        return mcp_arg_error(name, message) unless check.call(args[key])
      end
      return mcp_arg_error(name, 'cursor and all cannot be combined') if args.key?('cursor') && args.key?('all')
      published = args.key?('published') ? args['published'] : default_published
      run = args['run']
      last = args['last']
      cursor = args['cursor']
      all = args.key?('all') ? args['all'] : false
      stream = args['stream']
      case name
      when 'status'
        begin
          view = Events.status_read(published, program: MCP_PROGRAM)
          mcp_tool_result(view, is_error: view['complete'] == false)
        rescue UG::Error => error
          mcp_tool_result(error_doc(error, program: MCP_PROGRAM, view: 'status'), is_error: true)
        rescue StandardError
          error = UG::Error.new(70, 'crashed', 'the public status could not be read', 'read the log and fix the program')
          mcp_tool_result(error_doc(error, program: MCP_PROGRAM, view: 'status'), is_error: true)
        end
      else
        return mcp_arg_error(name, 'missing published path') if published.nil? || published.to_s.empty?
        result = if name == 'log'
                   Events.log_result(published, run: run, last: last, program: MCP_PROGRAM)
                 else
                   Events.events_result(published, cursor: cursor, all: all, stream: stream, run: run, last: last, program: MCP_PROGRAM)
                 end
        ok = name == 'log' ? result['code'] == 0 : result['view']
        return mcp_public_error(result, program: MCP_PROGRAM, view: name) unless ok
        mcp_tool_result(result['view'], is_error: name == 'events' && result['gap'] == true)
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
