require 'json'
require 'socket'
require 'timeout'
require_relative 'services'

module UG
  class Switch
    class Receipt
      MAX_BYTES = 65_536

      attr_reader :path, :name, :move_id, :existing_matches

      def initialize(path, name, move_id)
        @path = path
        @name = name
        @move_id = move_id
        @existing_matches = 0
        unsafe!('the receipt path is not a plain absolute path') unless plain_path?(path)
        st = nil
        begin
          lst = File.lstat(@path)
          safe_file!(lst)
          File.open(@path, File::RDONLY | File::NOFOLLOW) do |file|
            st = file.stat
            safe_file!(st)
            unsafe!('the receipt file changed while it was opened') unless same_file?(st, lst)
            seen = 0
            file.each_line("\n") do |raw|
              next unless raw.end_with?("\n")
              line = raw.byteslice(0, raw.bytesize - 1).force_encoding(Encoding::UTF_8)
              next unless line.valid_encoding?
              record = begin
                JSON.parse(line)
              rescue JSON::ParserError
                nil
              end
              next unless record.is_a?(Hash) && record['service'] == name && record['move_id'] == move_id
              seen += 1
            end
            @existing_matches = seen
          end
        rescue UG::Error
          raise
        rescue SystemCallError, IOError
          unsafe!("the receipt file #{@path} could not be read")
        end
        @identity = [st.dev, st.ino]
        @offset = st.size
        @matches = 0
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

      def plain_path?(value)
        value.is_a?(String) && !value.empty? && value.start_with?('/') && value != '/' &&
          !value.include?("\0") && value == File.expand_path(value)
      rescue ArgumentError
        false
      end

      def safe_file!(st)
        ok = st && st.file? && !st.symlink? && (st.mode & 0o444) != 0
        unsafe!("the receipt file #{@path} is not a plain readable file") unless ok
      end

      def same_file?(one, two)
        left = one.respond_to?(:dev) ? [one.dev, one.ino] : one
        right = two.respond_to?(:dev) ? [two.dev, two.ino] : two
        left == right
      end

      def appended_bytes
        lst = begin
          File.lstat(@path)
        rescue Errno::ENOENT, Errno::ENOTDIR
          rotated!
        rescue SystemCallError
          unsafe!("the receipt file #{@path} could not be read")
        end
        safe_file!(lst)
        rotated! unless same_file?(lst, @identity)
        raw = nil
        remaining = 0
        begin
          File.open(@path, File::RDONLY | File::NOFOLLOW) do |file|
            st = file.stat
            safe_file!(st)
            rotated! unless same_file?(st, @identity)
            truncated! if st.size < @offset
            remaining = st.size - @offset
            too_large! if remaining > MAX_BYTES
            file.seek(@offset)
            raw = file.read(MAX_BYTES + 1)
          end
        rescue UG::Error
          raise
        rescue SystemCallError, IOError
          unsafe!("the receipt file #{@path} could not be read")
        end
        raw = ''.b if raw.nil?
        too_large! if raw.bytesize > MAX_BYTES
        truncated! if raw.bytesize < remaining
        raw
      end

      def consume(complete)
        lines = complete.split("\n", -1)
        lines.pop
        lines.each do |line|
          text = line.dup.force_encoding(Encoding::UTF_8)
          malformed! unless text.valid_encoding?
          record = begin
            JSON.parse(text)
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

    TARGET_RE = /\A(?:(system)\/([A-Za-z0-9._-]{1,120})|(gui|user)\/([1-9][0-9]{0,9})\/([A-Za-z0-9._-]{1,120}))\z/.freeze
    PLUTIL = '/usr/bin/plutil'.freeze
    SYSTEM_LAUNCHCTL = '/bin/launchctl'.freeze
    SUDO = '/usr/bin/sudo'.freeze

    def initialize(config)
      @config = config
      account = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account'] : {}
      @root = account['folder'].to_s
      @data = File.join(@root, 'owner')
      @store = File.join(@root, 'config')
      @engine = Services::Engine.new(config, @data, @store)
      @wait = 60
      @old_target = nil
      @old_plist = nil
      @old_keepalive = false
      @old_disabled = false
      @old_was_disabled = nil
      @old_changed = false
      @old_was_loaded = false
      @old_restore_safe = true
      @old_active = false
      @resource = nil
      @receipt = nil
      @move_id = nil
      @receipt_guard = nil
      @resource_identity = nil
      @move_service = nil
    end

    attr_accessor :old_target, :old_plist, :wait, :resource, :receipt, :move_id

    def handover?
      !@old_target.nil?
    end

    def receipt_check?
      handover? || !@receipt.nil?
    end

    def lock_path
      File.join(@data, 'services.lock')
    end

    def with_lock
      file = Files.lock(lock_path)
      raise UG::Error.new(75, 'switch-busy', 'another service update is running', 'try again later') unless file
      yield
    rescue Files::Unsafe
      raise UG::Error.new(77, 'service-unsafe', 'the service lock file is not safe', 'check the service state folder')
    ensure
      Files.unlock(file)
    end

    def validate_owner_files!
      enabled = @engine.enabled_names
      @engine.read_applied
      enabled
    end

    def validate_switch_options!(action, name, entry)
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
          record['old'].to_s == @old_target.to_s
      end
      @receipt_guard.reject_existing_duplicates!(replayed)
    end

    def arm_receipt!(name)
      return if @receipt.nil? && !handover?
      if @receipt.nil? || @move_id.nil?
        raise UG::Error.new(78, 'switch-settings', 'a move needs --receipt and --move-id', 'give the receipt file and move identifier')
      end
      @receipt_guard = Receipt.new(@receipt, name, @move_id)
    end

    def resource_probe!(must_be_free)
      path = @resource
      bad = !path.is_a?(String) || path.empty? || !path.start_with?('/') || path == '/' ||
            path.include?("\0")
      bad ||= File.expand_path(path) != path
      resource_unreadable! if bad
      lst = begin
        File.lstat(path)
      rescue SystemCallError, ArgumentError
        resource_unreadable!
      end
      resource_unreadable! unless lst.file? && !lst.symlink? && (lst.mode & 0o444) != 0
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

    def resource_unreadable!
      raise UG::Error.new(77, 'switch-resource', 'resource state could not be read', 'check the resource')
    end

    def resource_held!
      raise UG::Error.new(75, 'switch-resource', 'resource still held', 'release the resource')
    end

    def validate_old_args!
      @old_keepalive = false
      @old_disabled = false
      @old_was_disabled = nil
      @old_changed = false
      @old_was_loaded = false
      @old_restore_safe = true
      @old_active = false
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
      out = ''.b
      status = nil
      pid = nil
      reader = nil
      writer = nil
      begin
        reader, writer = IO.pipe
        pid = Process.spawn(*argv, in: File::NULL, out: writer, err: [:child, :out])
        writer.close
        writer = nil
        loop do
          if IO.select([reader], nil, nil, 0.05)
            begin
              out << reader.read_nonblock(65_536)
            rescue IO::WaitReadable
              nil
            rescue EOFError
              break
            end
          end
          done = Process.waitpid2(pid, Process::WNOHANG)
          next unless done
          status = done[1]
          pid = nil
          break
        end
        if pid
          _, status = Process.waitpid2(pid)
          pid = nil
        end
        loop do
          begin
            out << reader.read_nonblock(65_536)
          rescue IO::WaitReadable, EOFError
            break
          end
        end
      rescue SystemCallError
        return [false, '', nil]
      ensure
        writer.close if writer && !writer.closed?
        reader.close if reader && !reader.closed?
        if pid
          begin
            Process.waitpid(pid)
          rescue SystemCallError
            nil
          end
        end
      end
      [status ? status.success? : false, out.force_encoding(Encoding::UTF_8), status]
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
      doc = read_switch_doc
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
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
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
        prior = history_old_disabled?(@move_service)
        @old_was_disabled = prior.nil? ? old_disable_override? : prior
      end
      ok, = run_cmd(old_cmd('disable', @old_target))
      unless ok
        raise UG::Error.new(77, 'switch-old', 'the old service could not be disabled', 'nothing was changed; check the old service target as its owner')
      end
      @old_disabled = !@old_was_disabled
      @old_changed = true
      run_cmd(old_cmd('bootout', @old_target)) if @old_was_loaded
      after = Services::Engine::Launchd.wait_until_absent(@old_was_loaded ? @wait : 0) do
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

    def proof_ok?(name, entry, started_at = nil, baseline_runs = nil)
      kind = entry['when_kind']
      if kind == 'on_call'
        item = runtime_item(name)
        return item.is_a?(Hash) && item['enabled'] == true && item['held'] != true &&
               item['argv'].is_a?(Array) && !item['error']
      end
      info = @engine.job_status(name)
      return false unless info.is_a?(Hash)
      return false unless info['loaded'] == true
      if kind == 'always'
        return false if info['start_failed'] == true
        pid = info['pid']
        return false unless pid.is_a?(Integer) && pid > 0
        info['start_pid'] == pid
      elsif kind == 'at'
        return true unless @old_target
        fresh_run_ok?(info, started_at, baseline_runs)
      elsif kind == 'every'
        fresh_run_ok?(info, started_at, baseline_runs)
      else
        false
      end
    end

    def wait_proof(name, entry, started_at = nil, baseline_runs = nil)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
      loop do
        receipt_ok = if handover?
                       !@receipt_guard.nil? && @receipt_guard.received?
                     else
                       @receipt_guard.nil? || @receipt_guard.received?
                     end
        return true if receipt_ok && proof_ok?(name, entry, started_at, baseline_runs)
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep 0.25
      end
    end

    def wait_old_proof!
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + @wait
      loop do
        state = old_state
        receipt_ok = if handover?
                       !@receipt_guard.nil? && @receipt_guard.received?
                     else
                       @receipt_guard.nil? || @receipt_guard.received?
                     end
        return true if receipt_ok && (state == 'running' || state == 'idle')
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

    def verify_rollback_resource_free!(label)
      return if @resource.nil? && !handover?
      resource_unreadable! if @resource.nil?
      verify_resource_free!
    rescue UG::Error => e
      raise rollback_error("the resource is still held after stopping #{label}: #{e.message}")
    end

    def rollback_on!(commit, enabled_before, name, entry)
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

    def rollback_off!(commit, enabled_before, name, entry)
      raise rollback_error('the old service could not be disabled after a failed start') if @old_restore_safe == false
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
      if @old_target && @old_active
        begin
          stop_old!
        rescue UG::Error => e
          raise rollback_error("the old service could not be stopped before restoring #{name}: #{e.message}")
        end
        raise rollback_error('the old service is still active after stopping it') if @old_active
      end
      verify_rollback_resource_free!('the old service')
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
          wait_proof(name, entry, started_at, baseline_runs)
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

    def on(name)
      @move_service = name
      validate_old_args!
      with_lock do
        enabled = validate_owner_files!
        commit = @engine.current_commit
        raise UG::Error.new(78, 'switch-settings', 'no delivered config for services', 'run ug-sync first') if commit.nil?
        entry = entry_for(commit, name)
        raise UG::Error.new(2, 'switch-refused', "service #{name} is already on", 'nothing was changed') if enabled.include?(name)
        validate_old_migration!(name, entry)
        validate_switch_options!('on', name, entry)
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
          stop_old! if handover?
          verify_resource_free! if handover?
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
          unless wait_proof(name, entry, started_at, baseline_runs)
            raise UG::Error.new(124, 'switch-timeout', "service #{name} did not prove a good run in time", 'the switch takes too long')
          end
        rescue StandardError, SignalException => original
          original = switch_failure(original)
          raise original if original.id == 'switch-resource' && @old_changed
          if new_phase
            rollback_on!(commit, enabled, name, entry)
            action = if @old_target && @old_plist
                       @old_was_loaded ? 'rolled back: the new service is off and the old service was restored' : 'rolled back: the new service is off and the old service was not started'
                     else
                       'rolled back: the new service is off'
                     end
            action = "check the receiver; #{action}" if %w[switch-timeout switch-receipt].include?(original.id)
            if original.id == 'switch-failed' && original.action.to_s.start_with?('fix the route', 'install the required tool version')
              action = "#{original.action}; #{action}"
            end
            raise UG::Error.new(original.code, original.id, original.message, action)
          end
          restored = recover_old_before_new!(name)
          if restored
            action = @old_changed ? 'the new service was not started; the old service was re-enabled; check its launchd state' : 'nothing was changed'
            raise UG::Error.new(original.code, original.id, original.message, action)
          end
          raise rollback_error('the old service could not be restored')
        end
        record_switch(name, 'on')
        { 'format' => Services::FORMAT, 'service' => name, 'state' => 'on', 'old' => @old_target.to_s }
      end
    end

    def off(name)
      @move_service = name
      validate_old_args!
      with_lock do
        enabled = validate_owner_files!
        commit = @engine.current_commit
        raise UG::Error.new(78, 'switch-settings', 'no delivered config for services', 'run ug-sync first') if commit.nil?
        entry = entry_for(commit, name)
        raise UG::Error.new(2, 'switch-refused', "service #{name} is already off", 'nothing was changed') unless enabled.include?(name)
        validate_old_migration!(name, entry)
        validate_switch_options!('off', name, entry)
        block_unverified!(name)
        if handover?
          prior = history_old_disabled?(name)
          @old_was_disabled = prior.nil? ? old_disable_override? : prior
        end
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
        rescue StandardError, SignalException => e
          e = switch_failure(e)
          raise e if e.id == 'switch-resource'
          rollback_off!(commit, enabled, name, entry)
          action = 'rolled back: the new service is on again'
          action = "check the receiver; #{action}" if %w[switch-timeout switch-receipt].include?(e.id)
          raise UG::Error.new(e.code, e.id, e.message, action)
        end
        record_switch(name, 'off')
        { 'format' => Services::FORMAT, 'service' => name, 'state' => 'off', 'old' => @old_target.to_s }
      end
    end

    def read_switch_doc
      prev = Files.read_json(File.join(@data, 'services.switch.json'), 262_144)
      prev.is_a?(Hash) ? prev : {}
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

    def record_switch(name, state)
      path = File.join(@data, 'services.switch.json')
      prev = Files.read_json(path, 262_144)
      doc = prev.is_a?(Hash) ? prev : {}
      history = doc['history'].is_a?(Array) ? doc['history'].last(19) : []
      record = { 'service' => name, 'state' => state, 'at' => Services.now_iso,
                 'old' => @old_target.to_s, 'move_id' => @move_id.to_s }
      record['old_disabled'] = @old_was_disabled if @old_was_disabled == true || @old_was_disabled == false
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
