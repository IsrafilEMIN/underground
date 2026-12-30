require 'json'
require 'socket'
require 'timeout'
require_relative 'services'
require_relative 'paths'
require_relative 'cli'
require 'etc'

module UG
  module SwitchCommand
    module_function

    def emit(program, result)
      facts = { 'exit' => result.fetch('code', 0).to_s }
      if result.key?('code')
        message = { 'id' => 'switch-failed', 'text' => 'the switch request failed',
                    'do' => 'check the settings and service state before retrying' }
      elsif result.key?('enabled')
        facts['enabled_count'] = result['enabled'].length.to_s
      else
        facts['service_state'] = result.fetch('state')
      end
      result['result'] = Services.public_result(program, facts, message)
      puts JSON.generate(result)
    end

    def usage!(detail)
      raise Error.new(64, 'usage', detail, 'call it as the message shows')
    end

    def user
      Etc.getpwuid(Process.uid)
    rescue StandardError
      nil
    end

    def execute(argv, program: 'ug-switch', spec: CLI::SPECS.fetch(program), before_owner: nil)
      %w[INT TERM HUP].each { |signal| Signal.trap(signal) { raise Interrupt } }
      if argv == ['help', 'exits']
        puts File.read(File.join(__dir__, 'exit-codes'))
        return 0
      end
      args = CLI.parse(program, argv, spec)
      values = args[:values]
      json = values[:json]
      if args[:error]
        Result.stop(program, 'usage', args[:error]) unless json
        code, _, action = Result.codes.fetch('usage')
        raise Error.new(code, 'usage', args[:error], action)
      end
      op, *names = args[:positional]
      if values[:root]
        usage!('use either --config or --root') if values[:config]
        result = yield(nil, values, op, names)
      else
        raise Error.new(78, 'switch-settings', 'missing --config <path>', 'give the host.yml path') unless values[:config]
        config = UG.config(values[:config])
        before_owner.call(config['account']['folder']) if before_owner
        pw = user
        if Process.uid == 0 || pw.nil? || pw.name != config['account']['owner']
          raise Error.new(2, 'switch-refused', 'this command runs as the owner only', 'run it as the owner account')
        end
        control = yield(config, values, op, names)
        control.wait = values.fetch(:wait, 60)
        control.receipt = values[:receipt]
        control.move_id = values[:move_id]
        if op == 'status' && spec[:status]
          usage!('status does not take receipt or move-id') if values[:receipt] || values[:move_id]
          usage!('status takes no service name') unless names.empty?
          result = control.status
        else
          usage!(spec[:usage]) unless op == 'on' || op == 'off'
          usage!("#{op} needs one service name") unless names.size == 1
          result = op == 'on' ? control.on(names.first) : control.off(names.first)
        end
      end
      if json
        emit(program, result)
      elsif op == 'status'
        puts "services on: #{result['enabled'].join(', ')}"
      else
        puts "service #{names.first}: #{result['state']}"
      end
      0
    rescue Error => e
      failure(program, json, e.code, e.id, e.message, e.action)
    rescue Interrupt, SignalException
      failure(program, json, 1, 'switch-interrupted', 'the switch was interrupted', 'check the service state before trying again')
    rescue StandardError
      failure(program, json, 70, 'switch-crashed', 'the switch failed unexpectedly', 'read the log and fix the program')
    end

    def failure(program, json, code, id, text, action)
      if json
        emit(program, 'format' => 1, 'code' => code, 'id' => id, 'text' => text, 'do' => action)
      else
        warn "#{program}: #{text}; #{action || 'read the reason'}"
      end
      exit code
    end
  end

  class Switch
    class Receipt
      MAX_BYTES = 65_536

      attr_reader :path, :name, :move_id, :existing_matches

      def initialize(path, name, move_id)
        @path = path
        @name = name
        @move_id = move_id
        @existing_matches = 0
        unsafe!('the receipt path is not a plain absolute path') unless Paths.plain_absolute?(path)
        begin
          lst = Files.lstat(@path)
          unsafe!("the receipt file #{@path} could not be read") unless lst
          if Services.receipt_problem(lst, nil, [0, Process.uid], false, true)
            unsafe!("the receipt file #{@path} is not a plain readable file")
          end
          raw = Files.read(@path, lst.size)
          unsafe!("the receipt file #{@path} could not be read") unless raw
          st = Files.lstat(@path)
          unsafe!('the receipt file changed while it was opened') unless st && Files.same?(st, lst)
          if Services.receipt_problem(st, nil, [0, Process.uid], false, true)
            unsafe!("the receipt file #{@path} is not a plain readable file")
          end
          seen = 0
          raw.each_line("\n") do |line|
            next unless line.end_with?("\n")
            text = line.byteslice(0, line.bytesize - 1).force_encoding(Encoding::UTF_8)
            next unless text.valid_encoding?
            record = begin
              Files.strict_json(text)
            rescue JSON::ParserError
              nil
            end
            next unless record.is_a?(Hash) && record['service'] == name && record['move_id'] == move_id
            seen += 1
          end
          @existing_matches = seen
          @identity = [st.dev, st.ino]
          @offset = st.size
          @matches = 0
        rescue UG::Error
          raise
        rescue SystemCallError, IOError
          unsafe!("the receipt file #{@path} could not be read")
        end
      end

      def received?
        data = appended_bytes
        last = data.rindex("\n")
        partial = false
        if last
          complete = data.byteslice(0, last + 1)
          partial = last + 1 < data.bytesize
          consume(complete)
          @offset += complete.bytesize
        else
          partial = !data.empty?
        end
        return false if partial
        @matches == 1
      end

      def reject_existing_duplicates!(allowed)
        duplicate! if @existing_matches > 1 + allowed
      end

      private

      def appended_bytes
        lst = Files.lstat(@path)
        rotated! unless lst
        if Services.receipt_problem(lst, nil, [0, Process.uid], false, true)
          unsafe!("the receipt file #{@path} is not a plain readable file")
        end
        rotated! unless [lst.dev, lst.ino] == @identity
        truncated! if lst.size < @offset
        too_large! if lst.size - @offset > MAX_BYTES
        raw = Files.read(@path, @offset + MAX_BYTES + 1)
        unless raw
          now = Files.lstat(@path)
          unsafe!("the receipt file #{@path} could not be read") unless now
          rotated! unless [now.dev, now.ino] == @identity
          truncated! if now.size < @offset
          too_large! if now.size - @offset > MAX_BYTES
          unsafe!("the receipt file #{@path} could not be read")
        end
        after = Files.lstat(@path)
        unsafe!("the receipt file #{@path} could not be read") unless after
        rotated! unless [after.dev, after.ino] == @identity
        truncated! if raw.bytesize < @offset
        chunk = raw.byteslice(@offset, raw.bytesize - @offset) || ''.b
        too_large! if chunk.bytesize > MAX_BYTES
        chunk
      rescue UG::Error
        raise
      rescue SystemCallError, IOError
        unsafe!("the receipt file #{@path} could not be read")
      end

      def consume(complete)
        lines = complete.split("\n", -1)
        lines.pop
        lines.each do |line|
          text = line.dup.force_encoding(Encoding::UTF_8)
          malformed! unless text.valid_encoding?
          record = begin
            Files.strict_json(text)
          rescue JSON::ParserError, EncodingError
            malformed!
          end
          unless record.is_a?(Hash) && record['service'].is_a?(String) && record['move_id'].is_a?(String)
            malformed!
          end
          mismatched! if record['service'] != @name || record['move_id'] != @move_id
          @matches += 1
          duplicate! if @matches > 1
        end
      end

      def rotated!
        receipt_error!('the receipt file was rotated or replaced')
      end

      def truncated!
        receipt_error!('the receipt file was truncated')
      end

      def malformed!
        receipt_error!('the receipt file has a malformed record')
      end

      def mismatched!
        receipt_error!('the receipt file has a mismatched record')
      end

      def duplicate!
        receipt_error!('the receipt file has a duplicate record for this move')
      end

      def too_large!
        receipt_error!('the receipt file has too much new data')
      end

      def receipt_error!(text)
        raise UG::Error.new(1, 'switch-receipt', text, 'check the receiver')
      end

      def unsafe!(text)
        raise UG::Error.new(77, 'switch-receipt', text, 'fix the receipt file, then check the receiver')
      end
    end

    def initialize(config)
      @config = config
      account = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account'] : {}
      @root = account['folder'].to_s
      @data = File.join(@root, 'owner')
      @store = File.join(@root, 'config')
      @engine = Services::Engine.new(config, @data, @store)
      @wait = 60
      @receipt = nil
      @move_id = nil
      @receipt_guard = nil
      @move_service = nil
    end

    attr_accessor :wait, :receipt, :move_id
    attr_reader :receipt_guard

    def receipt_check?
      !@receipt.nil?
    end

    def lock_path
      File.join(@data, 'services.lock')
    end

    def with_lock
      Services.with_lock(lock_path, 'switch-busy', 'another service update is running') { yield }
    end

    def validate_owner_files!
      enabled = @engine.enabled_names
      @engine.read_applied
      enabled
    end

    def validate_switch_options!(_action, name, entry, hooks = nil)
      return unless @receipt || @move_id
      if @receipt.nil? || @move_id.nil?
        raise UG::Error.new(78, 'switch-settings', '--receipt needs --move-id', 'give the move identifier')
      end
      unless @move_id =~ /\A[A-Za-z0-9._-]{1,80}\z/
        raise UG::Error.new(78, 'switch-settings', '--move-id must be one safe identifier', 'fix the move identifier')
      end
      unless %w[always every at].include?(entry['when_kind'])
        raise UG::Error.new(78, 'switch-settings', '--receipt needs a launchd service', 'use it with an always, every or at service')
      end
      @receipt_guard = Receipt.new(@receipt, name, @move_id)
      doc = read_switch_doc
      history = doc['history'].is_a?(Array) ? doc['history'] : []
      replayed = history.count do |record|
        record.is_a?(Hash) && record['service'] == name && record['move_id'] == @move_id &&
          record['old'].to_s == (hooks ? hooks.old_target.to_s : '')
      end
      @receipt_guard.reject_existing_duplicates!(replayed)
    end

    def arm_receipt!(name)
      return if @receipt.nil?
      if @move_id.nil?
        raise UG::Error.new(78, 'switch-settings', 'a move needs --receipt and --move-id', 'give the receipt file and move identifier')
      end
      @receipt_guard = Receipt.new(@receipt, name, @move_id)
    end

    def safe_lstat(path)
      Files.lstat(path.to_s)
    rescue SystemCallError, ArgumentError
      nil
    end

    def switch_failure(error)
      return error if error.is_a?(UG::Error)
      if error.is_a?(Interrupt) || error.is_a?(SignalException)
        UG::Error.new(1, 'switch-interrupted', 'the switch was interrupted', 'the change was rolled back')
      else
        UG::Error.new(1, 'switch-failed', 'the switch failed unexpectedly', 'try again')
      end
    end

    def entry_for(commit, name)
      manifest = @engine.manifest_for(commit)
      entry = manifest['services'].find { |e| e.is_a?(Hash) && e['name'] == name }
      raise UG::Error.new(78, 'switch-settings', "service #{name} is not listed in services.yml", 'add it to services.yml and run ug-sync first') unless entry
      entry
    end

    def problem_for(applied, id)
      return nil unless applied.is_a?(Hash) && applied['problems'].is_a?(Array)
      applied['problems'].find { |p| p.is_a?(Hash) && p['id'] == id }
    end

    def routes_for(applied, name)
      return [] unless applied.is_a?(Hash) && applied['routes'].is_a?(Array)
      applied['routes'].select { |r| r.is_a?(Hash) && r['name'] == name }
    end

    def route_ok_for_on?(applied, entry, name)
      has = routes_for(applied, name)
      if entry['route'].is_a?(String)
        has.any? { |r| r['path'] == entry['route'] && r['upstream'] == entry['upstream'] }
      else
        has.empty?
      end
    end

    def runtime_item(name)
      doc = Files.read_json(File.join(@store, 'services.json'), 2_097_152)
      return nil unless doc.is_a?(Hash) && doc['services'].is_a?(Array)
      doc['services'].find { |s| s.is_a?(Hash) && s['name'] == name }
    end

    def fresh_run_ok?(info, started_at, baseline_runs)
      runs = info['runs']
      return false unless runs.is_a?(Integer) && runs >= 1 && info['last_exit'] == 0
      return false if info['start_failed'] == true
      last_end = info['last_end']
      return false unless last_end.is_a?(String) && !last_end.empty?
      return false if started_at.is_a?(String) && last_end < started_at
      return false if baseline_runs.is_a?(Integer) && runs <= baseline_runs
      true
    end

    def proof_ok?(name, entry, started_at = nil, baseline_runs = nil, hooks = nil)
      kind = entry['when_kind']
      if kind == 'on_call'
        item = runtime_item(name)
        return item.is_a?(Hash) && item['enabled'] == true && item['held'] != true &&
               item['argv'].is_a?(Array) && !item['error']
      end
      info = @engine.job_status(name, entry)
      return false unless info.is_a?(Hash)
      return false unless info['loaded'] == true
      if kind == 'always'
        return false if info['start_failed'] == true
        pid = info['pid']
        return false unless pid.is_a?(Integer) && pid > 0
        info['start_pid'] == pid
      elsif kind == 'at'
        return true unless hooks&.fresh_at?
        fresh_run_ok?(info, started_at, baseline_runs)
      elsif kind == 'every'
        fresh_run_ok?(info, started_at, baseline_runs)
      else
        false
      end
    end

    def wait_proof(name, entry, started_at = nil, baseline_runs = nil, hooks = nil)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
      loop do
        receipt_ok = if hooks&.receipt_required?
                       !@receipt_guard.nil? && @receipt_guard.received?
                     else
                       @receipt_guard.nil? || @receipt_guard.received?
                     end
        return true if receipt_ok && proof_ok?(name, entry, started_at, baseline_runs, hooks)
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.25
      end
    end

    def wait_new_idle(name, entry)
      return true if entry['when_kind'] == 'always' || entry['when_kind'] == 'on_call'
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
      loop do
        info = @engine.live_job_info(name, entry['as'])
        unless info.is_a?(Hash) && (info['loaded'] == true || info['loaded'] == false)
          raise UG::Error.new(77, 'switch-state', 'the service state could not be read', 'nothing was changed; check launchd and try again')
        end
        running = info['loaded'] == true && (info['pid'].to_i > 0 || info['state'] == 'running')
        return true unless running
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.25
      end
    end

    def new_stopped?(name, entry)
      if entry['when_kind'] != 'on_call'
        live = @engine.live_job_loaded?(name, entry['as'])
        return false unless live == false
      end
      applied = @engine.read_applied
      routes_for(applied, name).empty?
    end

    def on_confirmed?(applied, name, entry)
      state = applied.is_a?(Hash) && applied['states'].is_a?(Hash) ? applied['states'][name] : nil
      return false unless state.is_a?(Hash) && state['state'] == 'on'
      return false if problem_for(applied, "service-route:#{name}")
      return false unless route_ok_for_on?(applied, entry, name)
      if entry['when_kind'] == 'on_call'
        item = runtime_item(name)
        return item.is_a?(Hash) && item['enabled'] == true && item['held'] != true &&
               item['argv'].is_a?(Array) && !item['error']
      end
      @engine.live_job_loaded?(name, entry['as']) == true
    end

    def rollback_error(text)
      record_unverified!(@move_service)
      UG::Error.new(1, 'switch-rollback', "rollback failed: #{text}",
                    'the old and new service must not both run; check both services and the route, then fix by hand')
    end

    def rollback_on!(commit, enabled_before, name, entry, hooks = nil)
      begin
        @engine.set_enabled(enabled_before)
      rescue StandardError
        raise rollback_error('the off state could not be recorded')
      end
      begin
        @engine.apply(commit: commit, lock: false)
      rescue StandardError
        raise rollback_error("service #{name} could not be stopped")
      end
      unless new_stopped?(name, entry)
        raise rollback_error("service #{name} or its route is still active")
      end
      hooks&.after_failure(:on_restore, name, entry, nil)
      true
    end

    def rollback_off!(commit, enabled_before, name, entry, hooks = nil)
      hooks&.after_failure(:off_guard, name, entry, nil)
      if !new_stopped?(name, entry)
        begin
          @engine.set_enabled(enabled_before)
          applied = @engine.apply(commit: commit, lock: false)
        rescue StandardError
          raise rollback_error("service #{name} could not be switched back on")
        end
        raise rollback_error("service #{name} is not confirmed on after rollback") unless on_confirmed?(applied, name, entry)
        return true
      end
      hooks&.after_failure(:off_stopped, name, entry, nil)
      applied = nil
      started_at = nil
      baseline_runs = nil
      if receipt_check?
        begin
          arm_receipt!(name)
        rescue UG::Error => e
          raise rollback_error("the receiver could not be checked before restoring #{name}: #{e.message}")
        end
        started_at = Services.now_iso
        baseline = @engine.saved_job_state(name, entry['as'])
        baseline_runs = baseline['runs'].is_a?(Integer) ? baseline['runs'] : nil
      end
      begin
        @engine.set_enabled(enabled_before)
        applied = @engine.apply(commit: commit, lock: false)
      rescue StandardError
        raise rollback_error("service #{name} could not be switched back on")
      end
      unless on_confirmed?(applied, name, entry)
        raise rollback_error("service #{name} is not confirmed on after rollback")
      end
      if receipt_check?
        rollback_new_proven = begin
          wait_proof(name, entry, started_at, baseline_runs, hooks)
        rescue UG::Error => e
          raise rollback_error("service #{name} did not prove a fresh result after rollback: #{e.message}")
        end
        raise rollback_error("service #{name} did not prove a fresh result after rollback") unless rollback_new_proven
      end
      true
    end

    def upstream_error(name)
      UG::Error.new(77, 'switch-upstream', "service #{name} upstream is missing, unsafe or not listening",
                    'check the upstream in services.yml and its listener before retrying')
    end

    def upstream_ready?(upstream)
      if upstream.start_with?('unix:')
        path = upstream[5..-1]
        return false unless safe_lstat(path)&.socket?
        Timeout.timeout(1) do
          socket = UNIXSocket.new(path)
          begin
            true
          ensure
            socket.close
          end
        end
      else
        port = upstream.split(':').last.to_i
        Timeout.timeout(1) do
          socket = TCPSocket.new('127.0.0.1', port)
          begin
            true
          ensure
            socket.close
          end
        end
      end
    rescue SystemCallError, SocketError, ArgumentError, IOError, Timeout::Error
      false
    end

    def on(name, hooks = nil)
      @move_service = name
      with_lock do
        enabled = validate_owner_files!
        commit = @engine.current_commit
        raise UG::Error.new(78, 'switch-settings', 'no delivered config for services', 'run ug-sync first') if commit.nil?
        entry = entry_for(commit, name)
        raise UG::Error.new(2, 'switch-refused', "service #{name} is already on", 'nothing was changed') if enabled.include?(name)
        hooks&.validate_options('on', name, entry)
        validate_switch_options!('on', name, entry, hooks)
        block_unverified!(name)
        upstream = entry['upstream']
        unless entry['route'].nil? && upstream.nil?
          unless Services.valid_route?(entry['route']) && Services.valid_upstream?(upstream) &&
                 upstream != "http://127.0.0.1:#{@config['proxy_port']}"
            raise upstream_error(name)
          end
        end
        new_phase = false
        begin
          hooks&.before_start(name, entry)
          arm_receipt!(name) if receipt_check?
          new_phase = true
          started_at = Services.now_iso
          baseline = @engine.saved_job_state(name, entry['as'])
          baseline_runs = baseline['runs'].is_a?(Integer) ? baseline['runs'] : nil
          @engine.set_enabled(enabled + [name])
          ready = true
          applied = @engine.apply(commit: commit, lock: false) do |desired, states|
            next true unless upstream && @config['proxy_port'] && states.dig(name, 'state') == 'on'
            ready = upstream_ready?(upstream)
            ready &&= desired.dig(name, 'upstream') == upstream
          end
          raise upstream_error(name) unless ready
          state = applied['states'].is_a?(Hash) ? applied['states'][name] : nil
          if state.is_a?(Hash) && state['state'] == 'held'
            req = entry['requires'].is_a?(Hash) ? " #{entry['requires']['name']}@#{entry['requires']['version']}" : ''
            raise UG::Error.new(1, 'switch-failed', "service #{name} is held: needs#{req}", 'install the required tool version, then run the switch again')
          end
          if state.is_a?(Hash) && state['state'] == 'error'
            reason = state['text'].is_a?(String) ? state['text'] : 'the service did not start'
            raise UG::Error.new(1, 'switch-failed', "service #{name} did not start: #{reason}", 'fix the service and run the switch again')
          end
          route_problem = problem_for(applied, "service-route:#{name}")
          if route_problem
            text = route_problem['text'].is_a?(String) ? route_problem['text'] : 'the route failed'
            raise UG::Error.new(1, 'switch-failed', "service #{name} route failed: #{text}", 'fix the route and run the switch again')
          end
          unless route_ok_for_on?(applied, entry, name)
            raise UG::Error.new(1, 'switch-failed', "service #{name} route was not applied", 'fix the route and run the switch again')
          end
          unless wait_proof(name, entry, started_at, baseline_runs, hooks)
            raise UG::Error.new(124, 'switch-timeout', "service #{name} did not prove a good run in time", 'the switch takes too long')
          end
        rescue StandardError, SignalException => original
          original = switch_failure(original)
          raise original if original.id == 'switch-resource' && hooks&.changed?
          if new_phase
            rollback_on!(commit, enabled, name, entry, hooks)
            action = hooks ? hooks.rolled_back_action(:on) : 'rolled back: the new service is off'
            action = "check the receiver; #{action}" if %w[switch-timeout switch-receipt].include?(original.id)
            if original.id == 'switch-failed' && original.action.to_s.start_with?('fix the route', 'install the required tool version')
              action = "#{original.action}; #{action}"
            end
            raise UG::Error.new(original.code, original.id, original.message, action)
          end
          restored = hooks ? hooks.after_failure(:before_new, name, entry, original) : true
          if restored
            action = hooks ? hooks.rolled_back_action(:before_new) : 'nothing was changed'
            raise UG::Error.new(original.code, original.id, original.message, action)
          end
          raise rollback_error('the old service could not be restored')
        end
        record_switch(name, 'on', hooks)
        { 'format' => Services::FORMAT, 'service' => name, 'state' => 'on', 'old' => hooks ? hooks.old_target.to_s : '' }
      end
    end

    def off(name, hooks = nil)
      @move_service = name
      with_lock do
        enabled = validate_owner_files!
        commit = @engine.current_commit
        raise UG::Error.new(78, 'switch-settings', 'no delivered config for services', 'run ug-sync first') if commit.nil?
        entry = entry_for(commit, name)
        raise UG::Error.new(2, 'switch-refused', "service #{name} is already off", 'nothing was changed') unless enabled.include?(name)
        hooks&.validate_options('off', name, entry)
        validate_switch_options!('off', name, entry, hooks)
        block_unverified!(name)
        hooks&.before_wait(name, entry)
        idle = begin
          wait_new_idle(name, entry)
        rescue SignalException
          raise UG::Error.new(1, 'switch-interrupted', 'the switch was interrupted', 'nothing was changed')
        end
        unless idle
          raise UG::Error.new(75, 'switch-busy', "service #{name} is still running", 'wait until it is idle, then run the switch again; nothing was changed')
        end
        begin
          @engine.set_enabled(enabled - [name])
          applied = @engine.apply(commit: commit, lock: false)
          blocked = applied['problems'].is_a?(Array) && applied['problems'].any? do |p|
            p.is_a?(Hash) && ["service:#{name}", "service-route:#{name}", 'services-agent'].include?(p['id'])
          end
          route_left = !routes_for(applied, name).empty?
          unless !blocked && !route_left && new_stopped?(name, entry)
            reason = if applied['problems'].is_a?(Array)
                       found = applied['problems'].find { |p| p.is_a?(Hash) && ["service:#{name}", "service-route:#{name}", 'services-agent'].include?(p['id']) }
                       found && found['text'].is_a?(String) ? found['text'] : 'the job or route is still active'
                     else
                       'the job or route is still active'
                     end
            raise UG::Error.new(1, 'switch-failed', "service #{name} did not stop cleanly: #{reason}", 'the service did not stop')
          end
          hooks&.verify(name, entry)
        rescue StandardError, SignalException => e
          e = switch_failure(e)
          raise e if e.id == 'switch-resource'
          rollback_off!(commit, enabled, name, entry, hooks)
          action = 'rolled back: the new service is on again'
          action = "check the receiver; #{action}" if %w[switch-timeout switch-receipt].include?(e.id)
          raise UG::Error.new(e.code, e.id, e.message, action)
        end
        record_switch(name, 'off', hooks)
        { 'format' => Services::FORMAT, 'service' => name, 'state' => 'off', 'old' => hooks ? hooks.old_target.to_s : '' }
      end
    end

    def read_switch_doc
      status, doc = Services.read_state(File.join(@data, 'services.switch.json'), 262_144)
      status == :ok && doc.is_a?(Hash) ? doc : {}
    rescue StandardError
      {}
    end

    def block_unverified!(name)
      return if @move_id.nil?
      doc = read_switch_doc
      list = doc['unverified'].is_a?(Array) ? doc['unverified'] : []
      entry = list.find { |e| e.is_a?(Hash) && e['move_id'] == @move_id && e['service'] == name }
      return unless entry
      raise UG::Error.new(76, 'switch-unverified', "previous move #{@move_id} outcome is not verified",
                          'check both services and use a new move id after repair')
    end

    def record_unverified!(name)
      return if name.nil? || @move_id.nil?
      path = File.join(@data, 'services.switch.json')
      doc = read_switch_doc
      list = doc['unverified'].is_a?(Array) ? doc['unverified'] : []
      list.reject! { |e| e.is_a?(Hash) && e['move_id'] == @move_id && e['service'] == name }
      list << { 'service' => name, 'move_id' => @move_id, 'at' => Services.now_iso }
      doc['format'] = Services::FORMAT
      doc['unverified'] = list
      Files.write(path, JSON.generate(doc) + "\n", 0o600)
    rescue StandardError
      nil
    end

    def record_switch(name, state, hooks = nil)
      path = File.join(@data, 'services.switch.json')
      doc = read_switch_doc
      history = doc['history'].is_a?(Array) ? doc['history'].last(19) : []
      record = { 'service' => name, 'state' => state, 'at' => Services.now_iso,
                 'old' => hooks ? hooks.old_target.to_s : '', 'move_id' => @move_id.to_s }
      old_disabled = hooks&.old_disabled
      record['old_disabled'] = old_disabled if old_disabled == true || old_disabled == false
      history << record
      out = { 'format' => Services::FORMAT, 'history' => history }
      if doc['unverified'].is_a?(Array)
        remaining = doc['unverified'].reject do |e|
          e.is_a?(Hash) && @move_id && e['service'] == name && e['move_id'] == @move_id
        end
        out['unverified'] = remaining unless remaining.empty?
      end
      Files.write(path, JSON.generate(out) + "\n", 0o600)
    rescue StandardError
      nil
    end

    def status
      {
        'format' => Services::FORMAT, 'enabled' => @engine.enabled_names,
        'commit' => @engine.current_commit.to_s, 'routes' => @engine.read_applied['routes']
      }
    end
  end
end
