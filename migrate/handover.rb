require_relative '../core/lib/switch'

module UG
  class Handover
    TARGET_RE = /\A(?:(system)\/([A-Za-z0-9._-]{1,120})|(gui|user)\/([1-9][0-9]{0,9})\/([A-Za-z0-9._-]{1,120}))\z/.freeze

    attr_accessor :old_target, :old_plist, :resource
    attr_reader :switch

    def initialize(config)
      @switch = UG::Switch.new(config)
      reset_old_state!
    end

    def receipt
      @switch.receipt
    end

    def receipt=(value)
      @switch.receipt = value
    end

    def move_id
      @switch.move_id
    end

    def move_id=(value)
      @switch.move_id = value
    end

    def wait
      @switch.wait
    end

    def wait=(value)
      @switch.wait = value
    end

    def on(name)
      run_action(:on, name)
    end

    def off(name)
      run_action(:off, name)
    end

    def run_action(action, name)
      validate_old_args!
      @move_service_name = name
      @switch.public_send(action, name, self)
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

    def validate_options(_action, name, entry)
      validate_old_migration!(name, entry)
      resource_unreadable! if handover? && @resource.nil?
      if @resource
        raise UG::Error.new(78, 'switch-settings', '--resource needs --old', 'give the old launchd target') unless handover?
        @resource_identity = resource_probe!(false)
      end
      if handover? && @switch.receipt.nil? && @switch.move_id.nil?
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
        @switch.arm_receipt!(name) if @switch.receipt_check?
        unless start_old!
          raise UG::Error.new(1, 'switch-failed', 'the old service could not be started', 'the old service could not be started')
        end
        if @switch.receipt_check?
          reverse_proven = wait_old_proof!
          unless reverse_proven
            raise UG::Error.new(124, 'switch-timeout', "service #{name} did not prove a good run in time", 'the switch takes too long')
          end
        end
      end
      true
    end

    def after_failure(phase, name, _entry, _error)
      return recover_old_before_new!(name) if phase == :before_new
      return restore_after_failure!(name) if phase == :on_restore
      if phase == :off_guard
        raise @switch.rollback_error('the old service could not be disabled after a failed start') if @old_restore_safe == false
        return true
      end
      return true unless phase == :off_stopped
      if @old_target && @old_active
        begin
          stop_old!
        rescue UG::Error => e
          raise @switch.rollback_error("the old service could not be stopped before restoring #{name}: #{e.message}")
        end
        raise @switch.rollback_error('the old service is still active after stopping it') if @old_active
      end
      verify_rollback_resource_free!('the old service')
      true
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
            @switch.arm_receipt!(name) if @switch.receipt_check?
          rescue UG::Error => e
            raise @switch.rollback_error("the receiver could not be checked before restoring the old service: #{e.message}")
          end
          restored = start_old!
          raise @switch.rollback_error('the old service could not be started again') unless restored
          if @switch.receipt_check?
            restore_proven = begin
              wait_old_proof!
            rescue UG::Error => e
              raise @switch.rollback_error("the restored old service did not prove a fresh result: #{e.message}")
            end
            raise @switch.rollback_error('the restored old service did not prove a fresh result') unless restore_proven
          end
        else
          raise @switch.rollback_error('the old service could not be started again') unless restore_old_enable!
        end
      end
      true
    end

    def reset_old_state!
      @old_keepalive = @old_disabled = @old_changed = @old_was_loaded = @old_active = false
      @old_was_disabled = nil
      @old_restore_safe = true
    end

    def validate_old_args!
      reset_old_state!
      return if @old_target.nil? && @old_plist.nil?
      raise UG::Error.new(78, 'switch-settings', '--old needs --old-plist', 'give the plist of the old service so rollback can start it') if @old_target.nil? || @old_plist.nil?
      validate_old_plist!
    end

    def old_parts
      m = TARGET_RE.match(@old_target.to_s)
      label = m && (m[1] ? m[2] : m[5])
      bad = m.nil? || label == '.' || label == '..' || (!m[1] && m[4].to_i > 4_294_967_294)
      raise UG::Error.new(78, 'switch-settings', '--old must be a launchd target such as system/label, gui/<uid>/label or user/<uid>/label', 'fix the old service target') if bad
      m[1] ? ['system', m[2]] : ["#{m[3]}/#{m[4]}", m[5]]
    end

    def validate_old_plist!
      domain, label = old_parts
      st = Files.lstat(@old_plist.to_s, SystemCallError, ArgumentError)
      bad = st && Paths.file_problem(@old_plist, st, uid: nil, max: Launchd::MAX_PLIST)
      unless st && bad.nil?
        text = bad == :large ? '--old-plist is too large' : '--old-plist is not a plain plist file'
        raise UG::Error.new(78, 'switch-settings', text, 'fix the old service plist path')
      end
      if domain == 'system'
        check_system_plist!(st)
      elsif (st.mode & 0o022) != 0 || !(st.uid == Process.uid || st.uid == 0)
        raise UG::Error.new(77, 'switch-old', 'the old plist is writable or owned by another user', 'fix the old service plist ownership and mode')
      end
      raw = old_plist_value(@old_plist, 'Label', 'raw')
      unless raw == label
        raise UG::Error.new(78, 'switch-settings', '--old-plist does not hold the old label', 'fix the old service plist path')
      end
      keep = old_plist_value(@old_plist, 'KeepAlive', 'xml1')
      @old_keepalive = !keep.nil? && keep =~ /<plist\b[^>]*>\s*(?:<true\s*\/>|<dict\b)/
      true
    end

    def check_system_plist!(st)
      path = @old_plist.to_s
      unless path.start_with?('/Library/LaunchDaemons/') && File.expand_path(path) == path
        raise UG::Error.new(77, 'switch-old', 'a system old plist must be a plain file in /Library/LaunchDaemons', 'move the old plist there or use a user or gui target')
      end
      unless Paths.chain_problem(path, uids: [0], acl: false, sticky: false).nil?
        raise UG::Error.new(77, 'switch-old', 'the system old plist folder is not safe for root', 'fix the old service plist location')
      end
      unless st.uid == 0 && (st.mode & 0o022) == 0
        raise UG::Error.new(77, 'switch-old', 'the system old plist is not owned by root or is writable', 'fix the old service plist ownership and mode')
      end
    end

    def old_plist_value(path, key, format)
      ok, out, = Launchd.capture(['/usr/bin/plutil', '-extract', key, format, '-o', '-', path])
      return nil unless ok
      format == 'raw' ? out.chomp : out
    end

    def old_cmd(*args)
      domain, = old_parts
      if domain == 'system'
        ['/usr/bin/sudo', '/bin/launchctl', *args]
      else
        [Services.find_in_path('launchctl') || '/bin/launchctl', *args]
      end
    end

    def old_disable_override?
      domain, label = old_parts
      ok, out, = Launchd.capture(old_cmd('print-disabled', domain))
      if ok && out.strip.match?(/\Adisabled services = \{.*\}\z/m)
        line = out.each_line.find { |item| item.strip.start_with?(%Q{"#{label}"}) }
        return false unless line
        match = /\A\s*"#{Regexp.escape(label)}"\s*=>\s*(enabled|disabled|true|false);?\s*\z/.match(line)
        return %w[disabled true].include?(match[1]) if match
      end
      raise UG::Error.new(77, 'switch-old', 'the old service enablement could not be read',
                          'check the old service as its owner')
    end

    def history_old_disabled?(name)
      latest = @switch.history_records.reverse_each.find do |record|
        record.is_a?(Hash) && record['service'] == name && record['old'].to_s == @old_target.to_s
      end
      return nil unless latest && latest['state'] == 'on'
      latest['old_disabled'] if latest['old_disabled'] == true || latest['old_disabled'] == false
    end

    def old_state
      domain, = old_parts
      ok, out, status = Launchd.capture(old_cmd('print', @old_target))
      if ok
        scan = Launchd.scan_print(out)
        return 'unknown' if scan[:rooted] && !scan[:valid]
        running = scan[:lines].any? { |line| line =~ /\A\s*pid = [1-9][0-9]*/ || line =~ /\A\s*state = running\b/ }
        idle = scan[:lines].any? { |line| line =~ /\A\s*state = (?:not running|waiting|spawn scheduled)\b/ }
        return 'running' if running
        return 'idle' if idle
        return domain == 'system' ? 'unknown' : 'idle'
      end
      return 'absent' if status && !status.success? && out =~ /Could not find service\b/
      'unknown'
    end

    def old_state!
      state = old_state
      return state unless state == 'unknown'
      raise UG::Error.new(77, 'switch-old', 'the old service state could not be read', 'nothing was changed; check the old service target as its owner')
    end

    def old_loaded?(state)
      state == 'running' || state == 'idle'
    end

    def restore_old_enable!
      return true if @old_was_disabled || !@old_disabled
      ok, = Launchd.capture(old_cmd('enable', @old_target))
      @old_disabled = false if ok
      ok
    end

    def stop_old!
      state = old_state!
      if state == 'running' && !@old_keepalive
        deadline = @switch.wait_deadline
        while state == 'running'
          if @switch.wait_expired?(deadline)
            raise UG::Error.new(75, 'switch-busy', 'the old service is still running', 'wait until it is idle, then run the switch again; nothing was changed')
          end
          sleep 0.25
          state = old_state!
        end
      end
      @old_was_loaded = old_loaded?(state)
      if @old_was_disabled.nil?
        prior = history_old_disabled?(@move_service_name)
        @old_was_disabled = prior.nil? ? old_disable_override? : prior
      end
      ok, = Launchd.capture(old_cmd('disable', @old_target))
      unless ok
        raise UG::Error.new(77, 'switch-old', 'the old service could not be disabled', 'nothing was changed; check the old service target as its owner')
      end
      @old_disabled = !@old_was_disabled
      @old_changed = true
      Launchd.capture(old_cmd('bootout', @old_target)) if @old_was_loaded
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
      undone, = Launchd.capture(old_cmd('disable', @old_target))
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
      if old_loaded?(state)
        @old_restore_safe = false
        unless @old_was_disabled
          ok, = Launchd.capture(old_cmd('enable', @old_target))
          return false unless ok
        end
        @old_disabled = false
        @old_restore_safe = @old_active = true
        return true
      end
      @old_restore_safe = false
      ok, = Launchd.capture(old_cmd('enable', @old_target))
      unless ok
        @old_restore_safe = true
        return false
      end
      @old_disabled = false
      begin
        domain, = old_parts
        loaded = false
        tries = 0
        while tries < 5 && !loaded
          tries += 1
          Launchd.capture(old_cmd('bootstrap', domain, @old_plist))
          now = old_state
          loaded = old_loaded?(now)
          break if now == 'unknown'
          sleep 0.1 unless loaded
        end
        if loaded && old_loaded?(old_state)
          if @old_was_disabled
            disabled_ok, = Launchd.capture(old_cmd('disable', @old_target))
            unless disabled_ok
              abort_old_start!
              return false
            end
            @old_disabled = false
          end
          @old_restore_safe = @old_active = true
          return true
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
        if old_loaded?(old_state)
          restored = restore_old_enable!
          @old_restore_safe = restored
          @old_active = restored
          return restored
        end
        begin
          @switch.arm_receipt!(name) if @switch.receipt_check?
        rescue UG::Error
          return false
        end
        return false unless start_old!
        return true unless @switch.receipt_check?
        begin
          wait_old_proof!
        rescue UG::Error
          false
        end
      else
        restore_old_enable!
      end
    end

    def validate_old_migration!(name, entry)
      return unless @old_target
      kind = entry['when_kind']
      return if kind == 'always' || kind == 'every' || kind == 'at'
      raise UG::Error.new(2, 'switch-unsupported', "service #{name} cannot use --old: an on-call service is not a launchd job", 'run ug-switch without --old') if kind == 'on_call'
      raise UG::Error.new(2, 'switch-unsupported', "service #{name} cannot use --old with this schedule", 'run ug-switch without --old')
    end

    def resource_probe!(must_be_free)
      resource_unreadable! unless Paths.plain_absolute?(@resource)
      lst = begin
        Files.lstat(@resource, Errno::EACCES, Errno::ELOOP)
      rescue SystemCallError, ArgumentError
        resource_unreadable!
      end
      resource_unreadable! unless lst && lst.file? && !lst.symlink? && (lst.mode & 0o444) != 0
      handle = begin
        Files.lock(@resource, uid: lst.uid, probe: lst)
      rescue Files::Unsafe, SystemCallError, IOError
        resource_unreadable!
      end
      if handle
        Files.unlock(handle)
      elsif must_be_free
        resource_held!
      end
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
      raise @switch.rollback_error("the resource is still held after stopping #{label}: #{e.message}")
    end

    def resource_unreadable!
      raise UG::Error.new(77, 'switch-resource', 'resource state could not be read', 'check the resource')
    end

    def resource_held!
      raise UG::Error.new(75, 'switch-resource', 'resource still held', 'release the resource')
    end

    def wait_old_proof!
      @switch.wait_for do
        state = old_state
        @switch.receipt_ok? && old_loaded?(state)
      end
    end

    def self.version_fail!
      raise UG::Error.new(77, 'handover-version', 'the installed Underground is not the same build as this checkout', 'use the checkout of the installed revision; nothing was changed')
    end

    def self.check_version!(root)
      core = File.expand_path('../core', __dir__)
      raw = Files.read(File.join(core, 'lib/install-manifest'), 65_536)
      manifest = raw && Files.install_manifest(raw)
      version_fail! unless manifest && %w[lib bin].all? { |part| Files.lstat(File.join(root, part))&.directory? }
      manifest.each_key do |rel|
        installed = File.join(root, rel)
        version_fail! unless Files.lstat(installed)&.file?
        ours = rel == 'lib/known_hosts' ? Files.known_hosts : Files.read(File.join(core, rel), 8_388_608)
        version_fail! unless ours && Files.read(installed, ours.bytesize) == ours
      end
    rescue SystemCallError, IOError
      version_fail!
    end

    def self.main(argv)
      spec = {
        usage: 'usage: ug-migrate handover --config PATH [--json] [--old TARGET --old-plist PATH --resource PATH --receipt PATH --move-id ID] [--wait N] on|off NAME',
        dash: '--', options: CLI::SWITCH_OPTIONS + [
          [%w[--old], :old, :value, { inline: false, message: '--old needs a launchd target' }],
          [%w[--old-plist], :old_plist, :path, { inline: false }],
          [%w[--resource], :resource, :value, { inline: false, no_dash: true }]
        ]
      }
      SwitchCommand.execute(argv, program: 'ug-migrate', spec: spec, before_owner: method(:check_version!)) do |config, values, op, names|
        handover = new(config)
        handover.old_target = values[:old]
        handover.old_plist = values[:old_plist]
        handover.resource = values[:resource]
        handover
      end
    end
  end
end
