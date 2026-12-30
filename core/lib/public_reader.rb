require 'json'
require 'open3'
require 'rbconfig'
require_relative 'events'
require_relative 'result'

module UG
  module PublicReader
    FORMAT = Events::FORMAT
    API_PROGRAM = 'ug-api'
    MCP_PROGRAM = 'ug-mcp'
    SCOPE = Events::SCOPE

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

    def self.error_doc(error, program:, view:)
      {
        'format' => FORMAT,
        'program' => program,
        'view' => view,
        'scope' => SCOPE,
        'state' => 'attention',
        'error' => Result.clean(error.message, 300),
        'action' => Result.clean(error.action || 'run ug-status', 200),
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
          view = Events.api_status_view(published, program: MCP_PROGRAM)
          mcp_tool_result(view, code: view['state'] == 'ok' ? 0 : 1, is_error: view['complete'] == false)
        rescue UG::Error => error
          mcp_tool_result(error_doc(error, program: MCP_PROGRAM, view: 'status'), code: error.code, is_error: true)
        rescue StandardError
          error = UG::Error.new(70, 'crashed', 'the public status could not be read', 'read the log and fix the program')
          mcp_tool_result(error_doc(error, program: MCP_PROGRAM, view: 'status'), code: error.code, is_error: true)
        end
      when 'log'
        return mcp_arg_error(name, 'missing published path') if published.nil? || published.to_s.empty?
        result = Events.log_result(published, run: run, last: last, program: MCP_PROGRAM)
        if result['code'] == 0
          mcp_tool_result(result['view'], code: 0, is_error: false)
        else
          mcp_public_error(result, program: MCP_PROGRAM, view: 'log')
        end
      when 'events'
        return mcp_arg_error(name, 'missing published path') if published.nil? || published.to_s.empty?
        result = Events.events_result(published, cursor: cursor, all: all, stream: stream, run: run, last: last, program: MCP_PROGRAM)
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
