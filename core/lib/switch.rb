%w[json socket timeout etc].each { |lib| require lib }
%w[services paths process cli].each { |lib| require_relative lib }

module UG
  module SwitchCommand
    module_function

    FAIL = { 'id' => 'switch-failed', 'text' => 'the switch request failed',
             'do' => 'check the settings and service state before retrying' }.freeze

    def emit(program, result)
      facts = { 'exit' => result.fetch('code', 0).to_s }
      if result.key?('code')
        msg = FAIL
      elsif result.key?('enabled')
        facts['enabled_count'] = result['enabled'].length.to_s
      else
        facts['service_state'] = result.fetch('state')
      end
      result['result'] = Services.public_result(program, facts, msg)
      puts JSON.generate(result)
    end

    def usage!(detail)
      Services.error!(64, 'usage', detail, 'call it as the message shows')
    end

    def user
      Etc.getpwuid(Process.uid) rescue nil
    end

    def execute(argv, program: 'ug-switch', spec: CLI::SPECS.fetch(program), before_owner: nil)
      %w[INT TERM HUP].each { |s| Signal.trap(s) { raise Interrupt } }
      if argv == %w[help exits]
        puts Result.codes_text
        return 0
      end
      args = CLI.parse(program, argv, spec)
      values = args[:values]
      json = values[:json]
      if args[:error]
        return Result.stop(program, 'usage', args[:error]) unless json
        u = Result.codes.fetch('usage')
        raise Error.new(u[0], 'usage', args[:error], u[2])
      end
      op, *names = args[:positional]
      result = if values[:root]
        usage!('use either --config or --root') if values[:config]
        yield(nil, values, op, names)
      else
        Services.error!(78, 'switch-settings', 'missing --config <path>',
                        'give the host.yml path') unless values[:config]
        config = UG.config(values[:config])
        before_owner&.call(config['account']['folder'])
        pw = user
        if Process.uid == 0 || pw.nil? || pw.name != config['account']['owner']
          Services.error!(2, 'switch-refused', 'this command runs as the owner only', 'run it as the owner account')
        end
        control = yield(config, values, op, names)
        control.wait, control.receipt, control.move_id = values.fetch(:wait, 60), values[:receipt], values[:move_id]
        if op == 'status' && spec[:status]
          usage!('status does not take receipt or move-id') if values[:receipt] || values[:move_id]
          usage!('status takes no service name') unless names.empty?
          control.status
        else
          usage!(spec[:usage]) unless op == 'on' || op == 'off'
          usage!("#{op} needs one service name") unless names.size == 1
          op == 'on' ? control.on(names.first) : control.off(names.first)
        end
      end
      if json then emit(program, result)
      elsif op == 'status' then puts "services on: #{result['enabled'].join(', ')}"
      else puts "service #{names.first}: #{result['state']}"
      end
      0
    rescue Error => e
      failure(program, json, e)
    rescue Interrupt, SignalException
      failure(program, json, Error.new(1, 'switch-interrupted', 'the switch was interrupted',
                                        'check the service state before trying again'))
    rescue StandardError
      failure(program, json, Error.new(70, 'switch-crashed', 'the switch failed unexpectedly',
                                        'read the log and fix the program'))
    end

    def failure(program, json, error)
      if json then emit(program, { 'format' => 1 }.merge!(Result.error_fields(error, action_key: 'do')))
      else warn Result.error_line(program, error, error.action.nil? ? 'read the reason' : nil)
      end
      exit error.code
    end
  end

  class Switch
    class Receipt
      MAX = 65_536

      def initialize(path, name, move_id)
        @path, @name, @move_id, @existing_matches, @matches = path, name, move_id, 0, 0
        unsafe!(:abs) unless Paths.plain_absolute?(path)
        lst = Files.lstat(path) or unsafe!(:read, path)
        unsafe!(:plain, path) if Services.receipt_problem(lst, nil, [0, Process.uid], false, true)
        @offset = Files.read(path, lst.size, before: lst) do |f|
          while f.pos < lst.size && (l = f.gets("\n", lst.size - f.pos))
            next unless l.end_with?("\n") && l.force_encoding(Encoding::UTF_8).valid_encoding?
            r = (Files.strict_json(l) rescue nil)
            @existing_matches += 1 if r.is_a?(Hash) && r['service'] == name && r['move_id'] == move_id
          end
          f.pos
        end
        unsafe!(:read, path) unless @offset
        unsafe!(:moved) unless @offset == lst.size && Files.unchanged?(lst, Files.lstat(path))
        @identity = [lst.dev, lst.ino]
      rescue SystemCallError, IOError
        unsafe!(:read, path)
      end

      def received?
        lst = Files.lstat(@path) or rerr!(:rot)
        unsafe!(:plain, @path) if Services.receipt_problem(lst, nil, [0, Process.uid], false, true)
        rerr!(:rot) unless [lst.dev, lst.ino] == @identity
        rerr!(lst.size < @offset ? :tr : :big) unless lst.size.between?(@offset, @offset + MAX)
        data = Files.read(@path, MAX, offset: @offset, before: lst)
        after = Files.lstat(@path)
        rerr!(:rot) unless after && [after.dev, after.ino] == @identity
        rerr!(after.size < @offset ? :tr : :big) unless after.size.between?(@offset, @offset + MAX)
        unsafe!(:read, @path) unless data
        last = data.rindex("\n")
        return @matches == 1 if data.empty?
        return false unless last
        blob = data.byteslice(0, last + 1)
        blob.split("\n", -1)[0...-1].each do |line|
          text = line.dup.force_encoding(Encoding::UTF_8)
          record = (Files.strict_json(text) rescue nil)
          ok = text.valid_encoding? && record.is_a?(Hash)
          ok &&= record['service'].is_a?(String) && record['move_id'].is_a?(String)
          rerr!(:mal) unless ok
          rerr!(:mis) if record['service'] != @name || record['move_id'] != @move_id
          @matches += 1
          rerr!(:dup) if @matches > 1
        end
        @offset += blob.bytesize
        last + 1 == data.bytesize && @matches == 1
      rescue SystemCallError, IOError
        unsafe!(:read, @path)
      end

      def reject_existing!(allowed)
        rerr!(:dup) if @existing_matches > 1 + allowed
      end

      private

      def rerr!(key)
        m = { rot: 'the receipt file was rotated or replaced', tr: 'the receipt file was truncated',
              big: 'the receipt file has too much new data', mal: 'the receipt file has a malformed record',
              dup: 'the receipt file has a duplicate record for this move',
              mis: 'the receipt file has a mismatched record' }[key]
        raise UG::Error.new(1, 'switch-receipt', m, 'check the receiver')
      end

      def unsafe!(key, path = nil)
        m = { abs: 'the receipt path is not a plain absolute path', read: 'the receipt file %s could not be read',
              plain: 'the receipt file %s is not a plain readable file',
              moved: 'the receipt file changed while it was opened' }[key]
        m %= path if path
        raise UG::Error.new(77, 'switch-receipt', m, 'fix the receipt file, then check the receiver')
      end
    end

    ROLLBACK = 'the old and new service must not both run; check both services and the route, then fix by hand'.freeze

    def initialize(config)
      @config = config
      a = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account'] : {}
      @root = a['folder'].to_s
      @data, @store = File.join(@root, 'owner'), File.join(@root, 'config')
      @engine = Services::Engine.new(config, @data, @store)
      @wait, @receipt, @move_id, @receipt_guard, @move_service = 60, nil, nil, nil, nil
    end

    attr_accessor :wait, :receipt, :move_id

    def e(c, i, t, a)
      raise UG::Error.new(c, i, t, a)
    end

    def settings!(t, a)
      e(78, 'switch-settings', t, a)
    end

    def receipt_check?
      !@receipt.nil?
    end

    def with_lock
      Services.with_lock(File.join(@data, 'services.lock'), 'switch-busy',
                         'another service update is running') { yield }
    end

    def arm_receipt!(name)
      return if @receipt.nil?
      settings!('a move needs --receipt and --move-id', 'give the receipt file and move identifier') if @move_id.nil?
      @receipt_guard = Receipt.new(@receipt, name, @move_id)
    end

    def switch_failure(error)
      return error if error.is_a?(UG::Error)
      if error.is_a?(SignalException)
        return UG::Error.new(1, 'switch-interrupted', 'the switch was interrupted', 'the change was rolled back')
      end
      UG::Error.new(1, 'switch-failed', 'the switch failed unexpectedly', 'try again')
    end

    def problem_for(a, ids)
      ids = [ids] unless ids.is_a?(Array)
      ps = a.is_a?(Hash) && a['problems'].is_a?(Array) ? a['problems'] : []
      ps.find { |p| p.is_a?(Hash) && ids.include?(p['id']) }
    end

    def routes_for(a, name)
      rs = a.is_a?(Hash) && a['routes'].is_a?(Array) ? a['routes'] : []
      rs.select { |r| r.is_a?(Hash) && r['name'] == name }
    end

    def route_ok_for_on?(a, entry, name)
      rs = routes_for(a, name)
      return rs.empty? unless entry['route'].is_a?(String)
      rs.any? { |r| r['path'] == entry['route'] && r['upstream'] == entry['upstream'] }
    end

    def on_call_ready?(name)
      doc = Files.read_json(File.join(@store, 'services.json'), 2_097_152)
      items = doc.is_a?(Hash) && doc['services'].is_a?(Array) ? doc['services'] : []
      item = items.find { |s| s.is_a?(Hash) && s['name'] == name }
      item.is_a?(Hash) && item['enabled'] == true && item['held'] != true && item['argv'].is_a?(Array) && !item['error']
    end

    def fresh_run_ok?(info, started_at, baseline_runs)
      runs = info['runs']
      last_end = info['last_end']
      runs.is_a?(Integer) && runs >= 1 && info['last_exit'] == 0 && info['start_failed'] != true &&
        last_end.is_a?(String) && !last_end.empty? &&
        (!started_at.is_a?(String) || last_end >= started_at) &&
        (!baseline_runs.is_a?(Integer) || runs > baseline_runs)
    end

    def proof_ok?(name, entry, started_at = nil, baseline_runs = nil, hooks = nil)
      kind = entry['when_kind']
      return on_call_ready?(name) if kind == 'on_call'
      info = @engine.job_status(name, entry)
      return false unless info.is_a?(Hash) && info['loaded'] == true
      case kind
      when 'always'
        return false if info['start_failed'] == true
        pid = info['pid']
        return false unless pid.is_a?(Integer) && pid > 0
        info['start_pid'] == pid
      when 'at'
        hooks&.fresh_at? ? fresh_run_ok?(info, started_at, baseline_runs) : true
      when 'every'
        fresh_run_ok?(info, started_at, baseline_runs)
      else false
      end
    end

    def wait_deadline
      ChildProcess.monotonic + @wait
    end

    def wait_expired?(deadline)
      ChildProcess.monotonic >= deadline
    end

    def wait_for
      deadline = wait_deadline
      loop do
        value = yield
        return value if value
        return false if wait_expired?(deadline)
        sleep 0.25
      end
    end

    def receipt_ok?(required = true)
      @receipt_guard.nil? ? !required : @receipt_guard.received?
    end

    def wait_proof(name, entry, started_at = nil, baseline_runs = nil, hooks = nil)
      wait_for { receipt_ok?(hooks&.receipt_required?) && proof_ok?(name, entry, started_at, baseline_runs, hooks) }
    end

    def wait_new_idle(name, entry)
      return true if entry['when_kind'] == 'always' || entry['when_kind'] == 'on_call'
      wait_for do
        i = @engine.live_job_info(name, entry['as'])
        unless i.is_a?(Hash) && [true, false].include?(i['loaded'])
          e(77, 'switch-state', 'the service state could not be read',
            'nothing was changed; check launchd and try again')
        end
        !(i['loaded'] == true && (i['pid'].to_i > 0 || i['state'] == 'running'))
      end
    end

    def new_stopped?(name, entry)
      return false if entry['when_kind'] != 'on_call' && @engine.live_job_loaded?(name, entry['as']) != false
      routes_for(@engine.read_applied, name).empty?
    end

    def state_for(applied, name)
      applied.is_a?(Hash) && applied['states'].is_a?(Hash) ? applied['states'][name] : nil
    end

    def on_confirmed?(a, name, entry)
      s = state_for(a, name)
      return false unless s.is_a?(Hash) && s['state'] == 'on'
      return false if problem_for(a, "service-route:#{name}")
      return false unless route_ok_for_on?(a, entry, name)
      entry['when_kind'] == 'on_call' ? on_call_ready?(name) : @engine.live_job_loaded?(name, entry['as']) == true
    end

    def rollback_error(text)
      record_unverified!(@move_service)
      UG::Error.new(1, 'switch-rollback', "rollback failed: #{text}", ROLLBACK)
    end

    def switch_back_on!(commit, enabled_before, name)
      @engine.set_enabled(enabled_before)
      @engine.apply(commit: commit, lock: false)
    rescue StandardError
      raise rollback_error("service #{name} could not be switched back on")
    end

    def rollback_on!(commit, enabled_before, name, entry, hooks = nil)
      @engine.set_enabled(enabled_before) rescue raise(rollback_error('the off state could not be recorded'))
      begin
        @engine.apply(commit: commit, lock: false)
      rescue StandardError
        raise rollback_error("service #{name} could not be stopped")
      end
      raise rollback_error("service #{name} or its route is still active") unless new_stopped?(name, entry)
      hooks&.after_failure(:on_restore, name, entry, nil)
      true
    end

    def rollback_off!(commit, enabled_before, name, entry, hooks = nil)
      hooks&.after_failure(:off_guard, name, entry, nil)
      unless new_stopped?(name, entry)
        a = switch_back_on!(commit, enabled_before, name)
        raise rollback_error("service #{name} is not confirmed on after rollback") unless on_confirmed?(a, name, entry)
        return true
      end
      hooks&.after_failure(:off_stopped, name, entry, nil)
      started_at = baseline_runs = nil
      if receipt_check?
        begin
          arm_receipt!(name)
        rescue UG::Error => e
          raise rollback_error("the receiver could not be checked before restoring #{name}: #{e.message}")
        end
        started_at = Services.now_iso
        baseline_runs = @engine.saved_job_state(name, entry['as'])['runs']
      end
      a = switch_back_on!(commit, enabled_before, name)
      raise rollback_error("service #{name} is not confirmed on after rollback") unless on_confirmed?(a, name, entry)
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

    def upstream_ready?(upstream)
      path = upstream.start_with?('unix:') ? upstream[5..-1] : nil
      return false if path && !Files.lstat(path, SystemCallError, ArgumentError)&.socket?
      Timeout.timeout(1) do
        socket = path ? UNIXSocket.new(path) : TCPSocket.new(LOOPBACK, upstream.split(':').last.to_i)
        true
      ensure
        socket&.close
      end
    rescue SystemCallError, SocketError, ArgumentError, IOError, Timeout::Error
      false
    end

    def prepare(name, action, hooks)
      enabled = @engine.enabled_names
      @engine.read_applied
      commit = @engine.current_commit
      settings!('no delivered config for services', 'run ug-sync first') if commit.nil?
      manifest = @engine.manifest_for(commit)
      entry = manifest['services'].find { |x| x.is_a?(Hash) && x['name'] == name }
      unless entry
        settings!("service #{name} is not listed in services.yml", 'add it to services.yml and run ug-sync first')
      end
      on = action == 'on'
      if enabled.include?(name) == on
        e(2, 'switch-refused', "service #{name} is already #{on ? 'on' : 'off'}", 'nothing was changed')
      end
      hooks&.validate_options(action, name, entry)
      if @receipt || @move_id
        settings!('--receipt needs --move-id', 'give the move identifier') if @receipt.nil? || @move_id.nil?
        unless @move_id =~ /\A[A-Za-z0-9._-]{1,80}\z/
          settings!('--move-id must be one safe identifier', 'fix the move identifier')
        end
        unless %w[always every at].include?(entry['when_kind'])
          settings!('--receipt needs a launchd service', 'use it with an always, every or at service')
        end
        @receipt_guard = Receipt.new(@receipt, name, @move_id)
        old = hooks&.old_target.to_s
        replayed = history_records.count do |r|
          r.is_a?(Hash) && r['service'] == name && r['move_id'] == @move_id && r['old'].to_s == old
        end
        @receipt_guard.reject_existing!(replayed)
      end
      block_unverified!(name)
      [enabled, commit, entry]
    end

    def on(name, hooks = nil)
      @move_service = name
      with_lock do
        enabled, commit, entry = prepare(name, 'on', hooks)
        upstream = entry['upstream']
        unless entry['route'].nil? && upstream.nil?
          ok = Services.valid_route?(entry['route']) && Services.valid_upstream?(upstream)
          ok &&= upstream != "http://#{LOOPBACK}:#{@config['proxy_port']}"
          e(77, 'switch-upstream', "service #{name} upstream is missing, unsafe or not listening",
            'check the upstream in services.yml and its listener before retrying') unless ok
        end
        new_phase = false
        begin
          hooks&.before_start(name, entry)
          arm_receipt!(name) if receipt_check?
          new_phase = true
          started_at = Services.now_iso
          baseline_runs = @engine.saved_job_state(name, entry['as'])['runs']
          @engine.set_enabled(enabled + [name])
          ready = true
          applied = @engine.apply(commit: commit, lock: false) do |desired, states|
            next true unless upstream && @config['proxy_port'] && states.dig(name, 'state') == 'on'
            ready = upstream_ready?(upstream)
            ready &&= desired.dig(name, 'upstream') == upstream
          end
          e(77, 'switch-upstream', "service #{name} upstream is missing, unsafe or not listening",
            'check the upstream in services.yml and its listener before retrying') unless ready
          st = state_for(applied, name)
          case st.is_a?(Hash) ? st['state'] : nil
          when 'held'
            req = entry['requires'].is_a?(Hash) ? " #{entry['requires']['name']}@#{entry['requires']['version']}" : ''
            raise UG::Error.new(1, 'switch-failed', "service #{name} is held: needs#{req}",
                                'install the required tool version, then run the switch again')
          when 'error'
            reason = st['text'].is_a?(String) ? st['text'] : 'the service did not start'
            e(1, 'switch-failed', "service #{name} did not start: #{reason}",
              'fix the service and run the switch again')
          end
          rp = problem_for(applied, "service-route:#{name}")
          if rp
            reason = rp['text'].is_a?(String) ? rp['text'] : 'the route failed'
            e(1, 'switch-failed', "service #{name} route failed: #{reason}", 'fix the route and run the switch again')
          end
          unless route_ok_for_on?(applied, entry, name)
            e(1, 'switch-failed', "service #{name} route was not applied", 'fix the route and run the switch again')
          end
          unless wait_proof(name, entry, started_at, baseline_runs, hooks)
            e(124, 'switch-timeout', "service #{name} did not prove a good run in time", 'the switch takes too long')
          end
        rescue StandardError, SignalException => original
          original = switch_failure(original)
          raise original if original.id == 'switch-resource' && hooks&.changed?
          if new_phase
            rollback_on!(commit, enabled, name, entry, hooks)
            act = hooks ? hooks.rolled_back_action(:on) : 'rolled back: the new service is off'
            act = "check the receiver; #{act}" if %w[switch-timeout switch-receipt].include?(original.id)
            fix = original.action.to_s.start_with?('fix the route', 'install the required tool version')
            act = "#{original.action}; #{act}" if original.id == 'switch-failed' && fix
            raise UG::Error.new(original.code, original.id, original.message, act)
          end
          restored = hooks ? hooks.after_failure(:before_new, name, entry, original) : true
          if restored
            act = hooks ? hooks.rolled_back_action(:before_new) : 'nothing was changed'
            raise UG::Error.new(original.code, original.id, original.message, act)
          end
          raise rollback_error('the old service could not be restored')
        end
        record_switch(name, 'on', hooks)
        { 'format' => Services::FORMAT, 'service' => name, 'state' => 'on', 'old' => hooks&.old_target.to_s }
      end
    end

    def off(name, hooks = nil)
      @move_service = name
      with_lock do
        enabled, commit, entry = prepare(name, 'off', hooks)
        hooks&.before_wait(name, entry)
        idle = begin
          wait_new_idle(name, entry)
        rescue SignalException
          raise UG::Error.new(1, 'switch-interrupted', 'the switch was interrupted', 'nothing was changed')
        end
        unless idle
          raise UG::Error.new(75, 'switch-busy', "service #{name} is still running",
                              'wait until it is idle, then run the switch again; nothing was changed')
        end
        begin
          @engine.set_enabled(enabled - [name])
          applied = @engine.apply(commit: commit, lock: false)
          sp = problem_for(applied, ["service:#{name}", "service-route:#{name}", 'services-agent'])
          blocked = !sp.nil?
          route_left = !routes_for(applied, name).empty?
          unless !blocked && !route_left && new_stopped?(name, entry)
            reason = sp && sp['text'].is_a?(String) ? sp['text'] : 'the job or route is still active'
            raise UG::Error.new(1, 'switch-failed', "service #{name} did not stop cleanly: #{reason}",
                                'the service did not stop')
          end
          hooks&.verify(name, entry)
        rescue StandardError, SignalException => err
          err = switch_failure(err)
          raise err if err.id == 'switch-resource'
          rollback_off!(commit, enabled, name, entry, hooks)
          act = 'rolled back: the new service is on again'
          act = "check the receiver; #{act}" if %w[switch-timeout switch-receipt].include?(err.id)
          raise UG::Error.new(err.code, err.id, err.message, act)
        end
        record_switch(name, 'off', hooks)
        { 'format' => Services::FORMAT, 'service' => name, 'state' => 'off', 'old' => hooks&.old_target.to_s }
      end
    end

    def read_switch_doc
      st, doc = Services.read_state(File.join(@data, 'services.switch.json'), 262_144)
      st == :ok && doc.is_a?(Hash) ? doc : {}
    rescue StandardError
      {}
    end

    def switch_list(doc, key)
      doc[key].is_a?(Array) ? doc[key] : []
    end

    def history_records
      switch_list(read_switch_doc, 'history')
    end

    def block_unverified!(name)
      return if @move_id.nil?
      list = switch_list(read_switch_doc, 'unverified')
      return unless list.any? { |x| x.is_a?(Hash) && x['move_id'] == @move_id && x['service'] == name }
      e(76, 'switch-unverified', "previous move #{@move_id} outcome is not verified",
        'check both services and use a new move id after repair')
    end

    def record_unverified!(name)
      return if name.nil? || @move_id.nil?
      doc = read_switch_doc
      list = switch_list(doc, 'unverified').reject do |x|
        x.is_a?(Hash) && x['move_id'] == @move_id && x['service'] == name
      end
      list << { 'service' => name, 'move_id' => @move_id, 'at' => Services.now_iso }
      doc['format'] = Services::FORMAT
      doc['unverified'] = list
      Files.write(File.join(@data, 'services.switch.json'), JSON.generate(doc) + "\n", 0o600)
    rescue StandardError
      nil
    end

    def record_switch(name, state, hooks = nil)
      doc = read_switch_doc
      history = switch_list(doc, 'history').last(19)
      rec = { 'service' => name, 'state' => state, 'at' => Services.now_iso,
              'old' => hooks&.old_target.to_s, 'move_id' => @move_id.to_s }
      od = hooks&.old_disabled
      rec['old_disabled'] = od if od == true || od == false
      history << rec
      out = { 'format' => Services::FORMAT, 'history' => history }
      rem = switch_list(doc, 'unverified').reject { |x|
        x.is_a?(Hash) && @move_id && x['service'] == name && x['move_id'] == @move_id }
      out['unverified'] = rem unless rem.empty?
      Files.write(File.join(@data, 'services.switch.json'), JSON.generate(out) + "\n", 0o600)
    rescue StandardError
      nil
    end

    def status
      { 'format' => Services::FORMAT, 'enabled' => @engine.enabled_names,
        'commit' => @engine.current_commit.to_s, 'routes' => @engine.read_applied['routes'] }
    end
  end
end
