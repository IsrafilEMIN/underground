require 'digest'
require 'etc'
require 'json'
require_relative '../core/lib/services'
require_relative '../core/lib/switch'
require_relative '../core/lib/messages'

module UG
  class Handover
    TARGET_RE = /\A(?:(system)\/([A-Za-z0-9._-]{1,120})|(gui|user)\/([1-9][0-9]{0,9})\/([A-Za-z0-9._-]{1,120}))\z/.freeze
    PLUTIL = '/usr/bin/plutil'.freeze
    SYSTEM_LAUNCHCTL = '/bin/launchctl'.freeze
    SUDO = '/usr/bin/sudo'.freeze

    attr_accessor :old_target, :old_plist, :resource
    attr_reader :switch

    def initialize(config)
      @config = config
      @switch = UG::Switch.new(config)
      @receipt = nil
      @move_id = nil
      @old_target = nil
      @old_plist = nil
      @resource = nil
      reset_old_state!
    end

    def receipt
      @receipt
    end

    def receipt=(value)
      @receipt = value
      @switch.receipt = value
    end

    def move_id
      @move_id
    end

    def move_id=(value)
      @move_id = value
      @switch.move_id = value
    end

    def wait
      @switch.wait
    end

    def wait=(value)
      @switch.wait = value
    end

    def on(name)
      validate_old_args!
      @move_service_name = name
      @switch.on(name, self)
    end

    def off(name)
      validate_old_args!
      @move_service_name = name
      @switch.off(name, self)
    end

    def old_disabled
      @old_was_disabled
    end

    def handover?
      !@old_target.nil?
    end

    def changed?
      @old_changed
    end

    def fresh_at?
      handover?
    end

    def receipt_required?
      handover?
    end

    def receipt_check?
      @switch.receipt_check?
    end

    def arm_receipt!(name)
      @switch.arm_receipt!(name)
    end

    def rollback_error(text)
      @switch.rollback_error(text)
    end

    def validate_options(_action, name, entry)
      validate_old_migration!(name, entry)
      resource_unreadable! if handover? && @resource.nil?
      if @resource
        unless handover?
          raise UG::Error.new(78, 'switch-settings', '--resource needs --old', 'give the old launchd target')
        end
        @resource_identity = resource_probe!(false)
      end
      if handover? && @receipt.nil? && @move_id.nil?
        raise UG::Error.new(78, 'switch-settings', 'a move needs --receipt and --move-id', 'give the receipt file and move identifier')
      end
    end

    def before_start(_name, _entry)
      stop_old! if handover?
      verify_resource_free! if handover?
    end

    def before_wait(name, _entry)
      return unless handover?
      prior = history_old_disabled?(name)
      @old_was_disabled = prior.nil? ? old_disable_override? : prior
    end

    def verify(name, _entry)
      verify_resource_free! if handover?
      if handover? && @old_plist
        arm_receipt!(name) if receipt_check?
        unless start_old!
          raise UG::Error.new(1, 'switch-failed', 'the old service could not be started', 'the old service could not be started')
        end
        if receipt_check?
          reverse_proven = wait_old_proof!
          unless reverse_proven
            raise UG::Error.new(124, 'switch-timeout', "service #{name} did not prove a good run in time", 'the switch takes too long')
          end
        end
      end
      true
    end

    def after_failure(phase, name, _entry, _error)
      case phase
      when :before_new
        recover_old_before_new!(name)
      when :on_restore
        restore_after_failure!(name)
      when :off_guard
        raise rollback_error('the old service could not be disabled after a failed start') if @old_restore_safe == false
        true
      when :off_stopped
        if @old_target && @old_active
          begin
            stop_old!
          rescue UG::Error => e
            raise rollback_error("the old service could not be stopped before restoring #{name}: #{e.message}")
          end
          raise rollback_error('the old service is still active after stopping it') if @old_active
        end
        verify_rollback_resource_free!('the old service')
        true
      else
        true
      end
    end

    def rolled_back_action(phase)
      case phase
      when :on
        if @old_target && @old_plist
          @old_was_loaded ? 'rolled back: the new service is off and the old service was restored' : 'rolled back: the new service is off and the old service was not started'
        else
          'rolled back: the new service is off'
        end
      when :before_new
        @old_changed ? 'the new service was not started; the old service was re-enabled; check its launchd state' : 'nothing was changed'
      end
    end

    def restore_after_failure!(name)
      if handover? && @old_changed
        verify_rollback_resource_free!(name)
        if @old_was_loaded
          begin
            arm_receipt!(name) if receipt_check?
          rescue UG::Error => e
            raise rollback_error("the receiver could not be checked before restoring the old service: #{e.message}")
          end
          restored = start_old!
          raise rollback_error('the old service could not be started again') unless restored
          if receipt_check?
            restore_proven = begin
              wait_old_proof!
            rescue UG::Error => e
              raise rollback_error("the restored old service did not prove a fresh result: #{e.message}")
            end
            raise rollback_error('the restored old service did not prove a fresh result') unless restore_proven
          end
        else
          restored = restore_old_enable!
          raise rollback_error('the old service could not be started again') unless restored
        end
      end
      true
    end

    def reset_old_state!
      @old_keepalive = false
      @old_disabled = false
      @old_was_disabled = nil
      @old_changed = false
      @old_was_loaded = false
      @old_restore_safe = true
      @old_active = false
    end

    def validate_old_args!
      reset_old_state!
      return if @old_target.nil? && @old_plist.nil?
      raise UG::Error.new(78, 'switch-settings', '--old needs --old-plist', 'give the plist of the old service so rollback can start it') if @old_target.nil? || @old_plist.nil?
      validate_old_plist!
    end

    def old_parts
      m = TARGET_RE.match(@old_target.to_s)
      bad = m.nil?
      if m
        label = m[1] ? m[2] : m[5]
        bad = label == '.' || label == '..'
        bad ||= !m[1] && m[4].to_i > 4_294_967_294
      end
      if bad
        raise UG::Error.new(78, 'switch-settings', '--old must be a launchd target such as system/label, gui/<uid>/label or user/<uid>/label', 'fix the old service target')
      end
      m[1] ? ['system', m[2]] : ["#{m[3]}/#{m[4]}", m[5]]
    end

    def safe_lstat(path)
      Files.lstat(path.to_s)
    rescue SystemCallError, ArgumentError
      nil
    end

    def validate_old_plist!
      domain, label = old_parts
      st = safe_lstat(@old_plist)
      unless st && st.file? && !st.symlink?
        raise UG::Error.new(78, 'switch-settings', '--old-plist is not a plain plist file', 'fix the old service plist path')
      end
      if st.size > 1_048_576
        raise UG::Error.new(78, 'switch-settings', '--old-plist is too large', 'fix the old service plist path')
      end
      if domain == 'system'
        check_system_plist!(st)
      elsif (st.mode & 0o022) != 0 || !(st.uid == Process.uid || st.uid == 0)
        raise UG::Error.new(77, 'switch-old', 'the old plist is writable or owned by another user', 'fix the old service plist ownership and mode')
      end
      raw = plutil_value(@old_plist, 'Label', 'raw')
      unless raw == label
        raise UG::Error.new(78, 'switch-settings', '--old-plist does not hold the old label', 'fix the old service plist path')
      end
      keep = plutil_value(@old_plist, 'KeepAlive', 'xml1')
      @old_keepalive = !keep.nil? && keep =~ /<plist\b[^>]*>\s*(?:<true\s*\/>|<dict\b)/
      true
    end

    def check_system_plist!(st)
      path = @old_plist.to_s
      unless path.start_with?('/Library/LaunchDaemons/') && File.expand_path(path) == path
        raise UG::Error.new(77, 'switch-old', 'a system old plist must be a plain file in /Library/LaunchDaemons', 'move the old plist there or use a user or gui target')
      end
      dir = File.dirname(path)
      cur = ''
      dir.split('/').reject(&:empty?).each do |part|
        cur = "#{cur}/#{part}"
        s = safe_lstat(cur)
        unless s && s.directory? && !s.symlink? && s.uid == 0 && (s.mode & 0o022) == 0
          raise UG::Error.new(77, 'switch-old', 'the system old plist folder is not safe for root', 'fix the old service plist location')
        end
      end
      unless st.uid == 0 && (st.mode & 0o022) == 0
        raise UG::Error.new(77, 'switch-old', 'the system old plist is not owned by root or is writable', 'fix the old service plist ownership and mode')
      end
    end

    def plutil_value(path, key, format)
      ok, out, = run_cmd([PLUTIL, '-extract', key, format, '-o', '-', path])
      return nil unless ok
      format == 'raw' ? out.chomp : out
    end

    def launchctl_bin
      Services.find_in_path('launchctl') || SYSTEM_LAUNCHCTL
    end

    def run_cmd(argv)
      Launchd.capture(argv)
    end

    def old_cmd(*args)
      domain, = old_parts
      if domain == 'system'
        [SUDO, SYSTEM_LAUNCHCTL, *args]
      else
        [launchctl_bin, *args]
      end
    end

    def old_disable_override?
      domain, label = old_parts
      ok, out, = run_cmd(old_cmd('print-disabled', domain))
      if ok && out.strip.match?(/\Adisabled services = \{.*\}\z/m)
        line = out.each_line.find { |item| item.strip.start_with?(%Q{"#{label}"}) }
        return false unless line
        match = /\A\s*"#{Regexp.escape(label)}"\s*=>\s*(enabled|disabled|true|false);?\s*\z/.match(line)
        return %w[disabled true].include?(match[1]) if match
      end
      raise UG::Error.new(77, 'switch-old', 'the old service enablement could not be read', 'check the old service as its owner')
    end

    def history_old_disabled?(name)
      doc = @switch.read_switch_doc
      list = doc['history'].is_a?(Array) ? doc['history'] : []
      latest = nil
      list.reverse_each do |record|
        next unless record.is_a?(Hash) && record['service'] == name && record['old'].to_s == @old_target.to_s
        latest = record
        break
      end
      return nil unless latest && latest['state'] == 'on'
      return latest['old_disabled'] if latest['old_disabled'] == true || latest['old_disabled'] == false
      nil
    end

    def old_state
      ok, out, status = run_cmd(old_cmd('print', @old_target))
      if ok
        running = false
        idle = false
        out.each_line do |line|
          running = true if line =~ /\A\s*pid = [1-9][0-9]*/
          running = true if line =~ /\A\s*state = running\b/
          idle = true if line =~ /\A\s*state = (?:not running|waiting|spawn scheduled)\b/
        end
        return 'running' if running
        return 'idle' if idle
        domain, = old_parts
        return domain == 'system' ? 'unknown' : 'idle'
      end
      return 'absent' if status && !status.success? && out =~ /Could not find service\b/
      'unknown'
    end

    def restore_old_enable!
      return true if @old_was_disabled
      return true unless @old_disabled
      ok, = run_cmd(old_cmd('enable', @old_target))
      return false unless ok
      @old_disabled = false
      true
    end

    def stop_old!
      state = old_state
      if state == 'unknown'
        raise UG::Error.new(77, 'switch-old', 'the old service state could not be read', 'nothing was changed; check the old service target as its owner')
      end
      if state == 'running' && !@old_keepalive
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @switch.wait
        while state == 'running'
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
            raise UG::Error.new(75, 'switch-busy', 'the old service is still running', 'wait until it is idle, then run the switch again; nothing was changed')
          end
          sleep 0.25
          state = old_state
          if state == 'unknown'
            raise UG::Error.new(77, 'switch-old', 'the old service state could not be read', 'nothing was changed; check the old service target as its owner')
          end
        end
      end
      @old_was_loaded = state == 'running' || state == 'idle'
      if @old_was_disabled.nil?
        prior = history_old_disabled?(@move_service_name)
        @old_was_disabled = prior.nil? ? old_disable_override? : prior
      end
      ok, = run_cmd(old_cmd('disable', @old_target))
      unless ok
        raise UG::Error.new(77, 'switch-old', 'the old service could not be disabled', 'nothing was changed; check the old service target as its owner')
      end
      @old_disabled = !@old_was_disabled
      @old_changed = true
      run_cmd(old_cmd('bootout', @old_target)) if @old_was_loaded
      after = Launchd.wait_until_absent(@old_was_loaded ? @switch.wait : 0) do
        case old_state
        when 'absent' then :absent
        when 'unknown' then :error
        else :loaded
        end
      end
      if after == :absent
        @old_active = false
        return true
      end
      if after == :error
        raise UG::Error.new(77, 'switch-old', 'the old service state could not be read after the stop', 'the new service was not started; check the old service as its owner')
      end
      raise UG::Error.new(77, 'switch-old', 'the old service could not be stopped', 'the new service was not started; the old service is still loaded')
    end

    def undo_old_enable!
      undone, = run_cmd(old_cmd('disable', @old_target))
      @old_disabled = undone && !@old_was_disabled
      undone
    end

    def abort_old_start!
      state = old_state
      undone = undo_old_enable!
      @old_restore_safe = undone && state == 'absent'
      @old_active = !@old_restore_safe
      undone
    end

    def start_old!
      @old_restore_safe = true
      @old_active = false
      begin
        validate_old_plist!
      rescue UG::Error
        @old_restore_safe = false
        return false
      end
      state = old_state
      if state == 'unknown'
        @old_restore_safe = false
        return false
      end
      @old_was_disabled = old_disable_override? if @old_was_disabled.nil?
      if state == 'running' || state == 'idle'
        @old_restore_safe = false
        unless @old_was_disabled
          ok, = run_cmd(old_cmd('enable', @old_target))
          return false unless ok
        end
        @old_disabled = false
        @old_restore_safe = true
        @old_active = true
        return true
      end
      @old_restore_safe = false
      ok, = run_cmd(old_cmd('enable', @old_target))
      unless ok
        @old_restore_safe = true
        return false
      end
      @old_disabled = false
      begin
        domain, = old_parts
        loaded = false
        5.times do
          run_cmd(old_cmd('bootstrap', domain, @old_plist))
          now = old_state
          if now == 'running' || now == 'idle'
            loaded = true
            break
          end
          break if now == 'unknown'
          sleep 0.1
        end
        if loaded
          final = old_state
          if final == 'running' || final == 'idle'
            if @old_was_disabled
              disabled_ok, = run_cmd(old_cmd('disable', @old_target))
              unless disabled_ok
                abort_old_start!
                return false
              end
              @old_disabled = false
            end
            @old_restore_safe = true
            @old_active = true
            return true
          end
        end
      rescue StandardError, SignalException
        abort_old_start!
        raise
      end
      abort_old_start!
      false
    end

    def recover_old_before_new!(name)
      return true unless handover? && @old_changed
      if @old_was_loaded
        state = old_state
        if state == 'running' || state == 'idle'
          restored = restore_old_enable!
          @old_restore_safe = restored
          @old_active = restored
          return restored
        end
        begin
          arm_receipt!(name) if receipt_check?
        rescue UG::Error
          return false
        end
        return false unless start_old!
        if receipt_check?
          begin
            return wait_old_proof!
          rescue UG::Error
            return false
          end
        end
        return true
      end
      restore_old_enable!
    end

    def validate_old_migration!(name, entry)
      return unless @old_target
      kind = entry['when_kind']
      return if kind == 'always' || kind == 'every' || kind == 'at'
      if kind == 'on_call'
        raise UG::Error.new(2, 'switch-unsupported', "service #{name} cannot use --old: an on-call service is not a launchd job", 'run ug-switch without --old')
      end
      raise UG::Error.new(2, 'switch-unsupported', "service #{name} cannot use --old with this schedule", 'run ug-switch without --old')
    end

    def resource_probe!(must_be_free)
      path = @resource
      bad = !path.is_a?(String) || path.empty? || !path.start_with?('/') || path == '/' ||
            path.include?("\0")
      bad ||= File.expand_path(path) != path
      resource_unreadable! if bad
      lst = begin
        Files.lstat(path, Errno::EACCES, Errno::ELOOP)
      rescue SystemCallError, ArgumentError
        resource_unreadable!
      end
      resource_unreadable! unless lst && lst.file? && !lst.symlink? && (lst.mode & 0o444) != 0
      held = false
      begin
        File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
          st = file.stat
          resource_unreadable! unless st.file? && !st.symlink? && st.dev == lst.dev && st.ino == lst.ino
          held = !file.flock(File::LOCK_EX | File::LOCK_NB)
        end
      rescue UG::Error
        raise
      rescue SystemCallError, IOError
        resource_unreadable!
      end
      resource_held! if held && must_be_free
      [lst.dev, lst.ino]
    end

    def verify_resource_free!
      return if @resource.nil? && !handover?
      resource_unreadable! if @resource.nil?
      identity = resource_probe!(true)
      resource_unreadable! unless @resource_identity == identity
    end

    def verify_rollback_resource_free!(label)
      return if @resource.nil? && !handover?
      resource_unreadable! if @resource.nil?
      verify_resource_free!
    rescue UG::Error => e
      raise rollback_error("the resource is still held after stopping #{label}: #{e.message}")
    end

    def resource_unreadable!
      raise UG::Error.new(77, 'switch-resource', 'resource state could not be read', 'check the resource')
    end

    def resource_held!
      raise UG::Error.new(75, 'switch-resource', 'resource still held', 'release the resource')
    end

    def wait_old_proof!
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @switch.wait
      loop do
        state = old_state
        guard = @switch.receipt_guard
        receipt_ok = !guard.nil? && guard.received?
        return true if receipt_ok && (state == 'running' || state == 'idle')
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.25
      end
    end

    def set_move_service(name)
      @move_service_name = name
    end

    def self.version_fail!
      raise UG::Error.new(77, 'handover-version', 'the installed Underground is not the same build as this checkout', 'use the checkout of the installed revision; nothing was changed')
    end

    def self.checkout_files
      base = File.expand_path('..', __dir__)
      files = []
      %w[lib bin].each do |part|
        root = File.join(base, 'core', part)
        next unless File.directory?(root)
        walk = lambda do |dir, rel|
          Dir.entries(dir).sort.each do |name|
            next if name == '.' || name == '..'
            path = File.join(dir, name)
            st = Files.lstat(path)
            next unless st
            child = rel.empty? ? name : "#{rel}/#{name}"
            if st.directory? && !st.symlink?
              walk.call(path, child)
            elsif st.file? || st.symlink?
              files << [part, child, path]
            end
          end
        end
        walk.call(root, '')
      end
      files
    end

    def self.check_version!(root)
      root = root.to_s
      %w[lib bin].each do |part|
        dir = File.join(root, part)
        st = Files.lstat(dir)
        version_fail! unless st && st.directory? && !st.symlink?
      end
      compared = 0
      checkout_files.each do |part, rel, path|
        installed = File.join(root, part, rel)
        st = Files.lstat(installed)
        next unless st
        ours = Files.read(path, 8_388_608)
        theirs = Files.read(installed, 8_388_608)
        unless ours && theirs && Digest::SHA256.hexdigest(ours) == Digest::SHA256.hexdigest(theirs)
          version_fail!
        end
        compared += 1
      end
      version_fail! if compared.zero?
    end

    def self.emit_json(program, result)
      facts = { 'exit' => result.fetch('code', 0).to_s }
      if result.key?('code')
        message = { 'id' => 'switch-failed', 'text' => 'the switch request failed',
                    'do' => 'check the settings and service state before retrying' }
      elsif result.key?('enabled')
        facts['enabled_count'] = result['enabled'].length.to_s
      else
        facts['service_state'] = result.fetch('state')
      end
      result['result'] = UG::Services.public_result(program, facts, message)
      puts JSON.generate(result)
    end

    def self.main(argv)
      program = 'ug-migrate'
      %w[INT TERM HUP].each { |signal| Signal.trap(signal) { raise Interrupt } }
      if argv == ['help', 'exits']
        puts File.read(File.expand_path('../core/lib/exit-codes', __dir__))
        return 0
      end
      json_out = false
      usage = lambda do |detail|
        UG::Messages.stop(program, 'usage', detail) unless json_out
        code, _, action = UG::Messages.codes.fetch('usage')
        emit_json(program, 'format' => 1, 'code' => code, 'id' => 'usage', 'text' => detail, 'do' => action)
        exit code
      end
      config_path = nil
      old_target = nil
      old_plist = nil
      resource = nil
      receipt = nil
      move_id = nil
      wait = 60
      args = argv.dup
      positional = []
      until args.empty?
        arg = args.shift
        case arg
        when '--json' then json_out = true
        when '--config'
          config_path = args.shift
          usage.call('--config needs a path') if config_path.nil? || config_path.empty?
        when /\A--config=(.*)\z/
          config_path = Regexp.last_match(1)
        when '--old'
          old_target = args.shift
          usage.call('--old needs a launchd target') if old_target.nil? || old_target.empty?
        when '--old-plist'
          old_plist = args.shift
          usage.call('--old-plist needs a path') if old_plist.nil? || old_plist.empty?
        when '--resource', '--receipt', '--move-id'
          value = args.shift
          usage.call("#{arg} needs a value") if value.nil? || value.empty? || value.start_with?('--')
          case arg
          when '--resource' then resource = value
          when '--receipt' then receipt = value
          when '--move-id' then move_id = value
          end
        when '--wait'
          wait = args.shift.to_s
          usage.call('--wait needs a positive number of seconds') unless wait =~ /\A[0-9]+\z/ && wait.to_i >= 1
          wait = wait.to_i
        when /\A--/
          usage.call("unknown option #{arg}")
        else
          positional << arg
        end
      end
      begin
        raise UG::Error.new(78, 'switch-settings', 'missing --config <path>', 'give the host.yml path') if config_path.nil?
        config = UG.config(config_path)
        check_version!(config['account']['folder'])
        owner = config['account']['owner']
        pw = begin
          Etc.getpwuid(Process.uid)
        rescue StandardError
          nil
        end
        if Process.uid == 0 || pw.nil? || pw.name != owner
          raise UG::Error.new(2, 'switch-refused', 'this command runs as the owner only', 'run it as the owner account')
        end
        handover = new(config)
        handover.old_target = old_target
        handover.old_plist = old_plist
        handover.resource = resource
        handover.wait = wait
        handover.receipt = receipt
        handover.move_id = move_id
        action = positional.shift
        case action
        when 'on', 'off'
          name = positional.shift
          raise UG::Error.new(64, 'usage', "#{action} needs one service name", 'call it as the message shows') if name.nil? || !positional.empty?
          handover.set_move_service(name)
          result = action == 'on' ? handover.on(name) : handover.off(name)
          if json_out
            emit_json(program, result)
          else
            puts "service #{name}: #{result['state']}"
          end
          return 0
        else
          raise UG::Error.new(64, 'usage', 'usage: ug-migrate handover --config PATH [--json] [--old TARGET --old-plist PATH --resource PATH --receipt PATH --move-id ID] [--wait N] on|off NAME', 'call it as the message shows')
        end
      rescue UG::Error => e
        if json_out
          emit_json(program, 'format' => 1, 'code' => e.code, 'id' => e.id, 'text' => e.message, 'do' => e.action)
        else
          warn "#{program}: #{e.message}; #{e.action || 'read the reason'}"
        end
        exit e.code
      rescue Interrupt, SignalException
        if json_out
          emit_json(program, 'format' => 1, 'code' => 1, 'id' => 'switch-interrupted', 'text' => 'the switch was interrupted', 'do' => 'check the service state before trying again')
        else
          warn "#{program}: the switch was interrupted; check the service state before trying again"
        end
        exit 1
      rescue StandardError
        if json_out
          emit_json(program, 'format' => 1, 'code' => 70, 'id' => 'switch-crashed', 'text' => 'the switch failed unexpectedly', 'do' => 'read the log and fix the program')
        else
          warn "#{program}: the switch failed unexpectedly; read the log and fix the program"
        end
        exit 70
      end
    end
  end
end
