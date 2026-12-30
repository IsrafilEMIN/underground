require_relative 'files'

module UG
  module Launchd
    class Unsafe < StandardError; end

    BOOTOUT_WAIT = 3.0
    BOOTOUT_POLL = 0.05
    MAX_PLIST = 1_048_576
    SUDO = '/usr/bin/sudo'.freeze
    SYSTEM_LAUNCHCTL = '/bin/launchctl'.freeze
    PLUTIL = '/usr/bin/plutil'.freeze

    module_function

    def capture(argv)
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

    def run(*args)
      ok, out, = capture(['launchctl', *args])
      [ok, out]
    end

    def target(uid, name)
      "user/#{uid}/#{Services::LABEL_PREFIX}#{name}"
    end

    def launchctl_bin
      Services.find_in_path('launchctl') || SYSTEM_LAUNCHCTL
    end

    def plutil_value(path, key, format)
      ok, out, = capture([PLUTIL, '-extract', key, format, '-o', '-', path])
      return nil unless ok
      format == 'raw' ? out.chomp : out
    end

    def old_cmd(domain, *args)
      if domain == 'system'
        [SUDO, SYSTEM_LAUNCHCTL, *args]
      else
        [launchctl_bin, *args]
      end
    end

    def job_state(domain, target)
      ok, out, status = capture(old_cmd(domain, 'print', target))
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
        return domain == 'system' ? 'unknown' : 'idle'
      end
      return 'absent' if status && !status.success? && out =~ /Could not find service\b/
      'unknown'
    end

    def disable_override?(domain, label)
      ok, out, = capture(old_cmd(domain, 'print-disabled', domain))
      if ok && out.strip.match?(/\Adisabled services = \{.*\}\z/m)
        line = out.each_line.find { |item| item.strip.start_with?(%Q{"#{label}"}) }
        return false unless line
        match = /\A\s*"#{Regexp.escape(label)}"\s*=>\s*(enabled|disabled|true|false);?\s*\z/.match(line)
        return %w[disabled true].include?(match[1]) if match
      end
      raise UG::Error.new(77, 'switch-old', 'the old service enablement could not be read', 'check the old service as its owner')
    end

    def label(name)
      "#{Services::LABEL_PREFIX}#{name}"
    end

    def parse(text)
      out = { 'loaded' => true, 'pid' => nil, 'state' => nil, 'runs' => nil, 'last_exit' => nil }
      recognized = false
      text.to_s.each_line do |line|
        if (m = /\A\s*state = (\S+)/.match(line))
          out['state'] = m[1]
          recognized = true
        elsif (m = /\A\s*pid = ([0-9]+)/.match(line))
          out['pid'] = m[1].to_i
          recognized = true
        elsif (m = /\A\s*runs = ([0-9]+)/.match(line))
          out['runs'] = m[1].to_i
          recognized = true
        elsif (m = /\A\s*last exit (?:code|status) = ([0-9]+)/.match(line))
          out['last_exit'] = m[1].to_i
          recognized = true
        elsif (m = /\A\s*path = (.+?)\s*\z/.match(line))
          out['path'] = m[1]
          recognized = true
        elsif (m = /\A\s*program = (.+?)\s*\z/.match(line))
          out['program'] = m[1]
          recognized = true
        end
      end
      recognized ? out : missing(nil)
    end

    def missing(loaded)
      { 'loaded' => loaded, 'pid' => nil, 'state' => nil, 'runs' => nil, 'last_exit' => nil }
    end

    def info(uid, name)
      ok, out = run('print', target(uid, name))
      return parse(out) if ok
      return missing(false) if out =~ /Could not find service\b/i
      missing(nil)
    end

    def state(uid, name)
      loaded = info(uid, name)['loaded']
      return :loaded if loaded == true
      return :absent if loaded == false
      :error
    end

    def wait_until_absent(timeout = BOOTOUT_WAIT)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        current = yield
        return current unless current == :loaded
        return :loaded if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
        sleep BOOTOUT_POLL
      end
    end

    def bootout(uid, name, timeout = BOOTOUT_WAIT)
      ok, = run('bootout', target(uid, name))
      after = wait_until_absent(timeout) { state(uid, name) }
      return after unless after == :loaded
      ok ? :loaded : :failed
    end

    def bootout_budget(deadline)
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return [now + BOOTOUT_WAIT, BOOTOUT_WAIT] if deadline.nil?
      left = deadline - now
      [deadline, left > 0 ? left : 0.0]
    end

    def unload_text(status)
      case status
      when :failed then 'the service job could not be unloaded'
      when :loaded then 'the service job is still loaded'
      else 'the launchd state could not be read'
      end
    end

    def clean_status(item)
      out = missing(nil)
      return out unless item.is_a?(Hash)
      out['loaded'] = item['loaded'] == true ? true : (item['loaded'] == false ? false : nil)
      out['pid'] = item['pid'] if item['pid'].is_a?(Integer)
      state = item['state']
      out['state'] = state if state.is_a?(String) && state.length <= 64 && Services::PRINTABLE_RE =~ state
      out['runs'] = item['runs'] if item['runs'].is_a?(Integer)
      out['last_exit'] = item['last_exit'] if item['last_exit'].is_a?(Integer)
      out['failures'] = item['failures'] if item['failures'].is_a?(Integer)
      out['start_failed'] = item['start_failed'] == true if item.key?('start_failed')
      start_pid = item['start_pid']
      out['start_pid'] = start_pid if start_pid.is_a?(Integer) && start_pid > 0
      out['timeout'] = item['timeout'] == true if item.key?('timeout')
      %w[last_start last_end].each do |key|
        value = item[key]
        out[key] = value if value.is_a?(String) && value.length <= 64 && Services::PRINTABLE_RE =~ value
      end
      %w[missed missed_total].each do |key|
        out[key] = item[key] if item[key].is_a?(Integer)
      end
      %w[missed_policy next_run restart_after cause].each do |key|
        value = item[key]
        out[key] = value if value.is_a?(String) && value.length <= 128 && Services::PRINTABLE_RE =~ value
      end
      %w[last_confirmed next_action].each do |key|
        value = item[key]
        out[key] = value if value.is_a?(String) && value.length <= 200 && Services::PRINTABLE_RE =~ value
      end
      %w[attempts rapid_exits].each do |key|
        out[key] = item[key] if item[key].is_a?(Integer)
      end
      out['crash_loop'] = item['crash_loop'] == true if item.key?('crash_loop')
      out['unready'] = item['unready'] == true if item.key?('unready')
      pending = clean_pending(item['pending'])
      out['pending'] = pending if pending
      out['completed'] = item['completed'] == true if item.key?('completed')
      out['in_progress'] = true if item['in_progress'] == true && !pending
      out
    end

    def clean_pending(value)
      return nil unless value.is_a?(Hash)
      out = { 'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying' }
      effect = value['effect']
      out['effect'] = effect if effect.is_a?(String) && effect.length <= 200 && Services::PRINTABLE_RE =~ effect
      out['attempt'] = value['attempt'] if value['attempt'].is_a?(Integer)
      started = value['started']
      out['started'] = started if started.is_a?(String) && started.length <= 64 && Services::PRINTABLE_RE =~ started
      reason = value['reason']
      if %w[timeout signal].include?(reason)
        out['reason'] = reason
        out['exit'] = value['exit'] if value['exit'].is_a?(Integer)
      end
      out
    end

    def with_saved(info, saved, stamps = false)
      return info unless saved.is_a?(Hash)
      info['last_exit'] = saved['last_exit'] if saved['last_exit'].is_a?(Integer)
      if stamps
        %w[last_start last_end].each do |key|
          value = saved[key]
          info[key] = value if value.is_a?(String) && value.length <= 64 && Services::PRINTABLE_RE =~ value
        end
      end
      info['runs'] = saved['runs'] if saved['runs'].is_a?(Integer)
      info['failures'] = saved['failures'] if saved['failures'].is_a?(Integer)
      info['start_failed'] = saved['start_failed'] == true
      start_pid = saved['start_pid']
      info['start_pid'] = start_pid if start_pid.is_a?(Integer) && start_pid > 0
      info['timeout'] = saved['timeout'] == true
      %w[missed missed_total].each do |key|
        info[key] = saved[key] if saved[key].is_a?(Integer)
      end
      %w[missed_policy next_run restart_after cause].each do |key|
        value = saved[key]
        info[key] = value if value.is_a?(String) && value.length <= 128 && Services::PRINTABLE_RE =~ value
      end
      %w[attempts rapid_exits].each do |key|
        info[key] = saved[key] if saved[key].is_a?(Integer)
      end
      info['crash_loop'] = saved['crash_loop'] == true if saved.key?('crash_loop')
      info['unready'] = saved['unready'] == true if saved.key?('unready')
      pending = clean_pending(saved['pending'])
      if saved['last_end'].is_a?(String) && !saved['last_end'].empty?
        exit_text = saved['last_exit'].is_a?(Integer) ? "exit #{saved['last_exit']}" : 'result unknown'
        info['last_confirmed'] = "#{exit_text} at #{saved['last_end']}"
      elsif pending
        info['last_confirmed'] = 'none'
      end
      if saved['in_progress'] == true && !pending
        info['in_progress'] = true
        info['completed'] = false
      elsif pending
        info['pending'] = pending
        info['completed'] = false
        info['next_action'] = 'reconcile receiver evidence before retrying'
      else
        info.delete('pending')
        info['completed'] = true if saved['last_end'].is_a?(String)
        if saved['crash_loop'] == true || saved['unready'] == true
          info['next_action'] = 'stop restarting, inspect the crash cause and repair before retrying'
        end
      end
      info
    end

    def prepare_dirs(home, uid, path, mode)
      return :unsafe unless home.is_a?(String) && home.start_with?('/') && path.is_a?(String)
      return :unsafe unless path == home || path.start_with?(home + '/')
      parts = path == home ? [] : path[(home.length + 1)..-1].split('/', -1)
      return :unsafe if parts.any? { |p| p.empty? || p == '.' || p == '..' }
      st = Files.lstat(home)
      return :unsafe unless st && st.directory? && !st.symlink? && st.uid == uid && (st.mode & 0o022) == 0
      cur = home
      parts.each do |part|
        cur = File.join(cur, part)
        st = Files.lstat(cur)
        if st.nil?
          begin
            Dir.mkdir(cur, mode)
            File.chmod(mode, cur)
          rescue Errno::EEXIST
            nil
          rescue SystemCallError
            return :unsafe
          end
          st = Files.lstat(cur)
          return :unsafe if st.nil?
        end
        unless st.directory? && !st.symlink? && st.uid == uid && (st.mode & 0o022) == 0
          return :unsafe
        end
      end
      :ok
    end

    def prepare_launch_dir!(home, uid)
      dir = File.join(home, 'Library', 'LaunchAgents')
      raise Unsafe.new('the LaunchAgents folder is not safe') unless prepare_dirs(home, uid, dir, 0o755) == :ok
      dir
    end

    def ensure_log_parent!(home, uid, log)
      base = File.join(home, Services::STATE_DIR)
      raise Unsafe.new('the service log folder is not safe') unless log.is_a?(String) && log.start_with?(base + '/')
      rel = log[(base.length + 1)..-1]
      unless rel.is_a?(String) && Links.relative_path?(rel) && rel.end_with?('.log')
        raise Unsafe.new('the service log folder is not safe')
      end
      parent = File.dirname(log)
      raise Unsafe.new('the service log folder is not safe') unless prepare_dirs(home, uid, parent, 0o700) == :ok
      st = Files.lstat(log)
      if st && (!st.file? || st.symlink? || st.uid != uid || (st.mode & 0o022) != 0)
        raise Unsafe.new('the service log file is not safe')
      end
      log
    end

    def restore_plist(path, old_bytes, uid, rebootstrap)
      if old_bytes
        Files.write(path, old_bytes, 0o644)
        run('bootstrap', "user/#{uid}", path) if rebootstrap
      else
        File.unlink(path) if Files.lstat(path)
      end
    rescue StandardError
      nil
    end

    def ownership_shared!
      raise UG::Error.new(77, 'job_ownership', 'job ownership shared', 'separate managed and agent jobs')
    end

    def xml_escape(text)
      text.to_s.gsub('&', '&amp;').gsub('<', '&lt;').gsub('>', '&gt;').gsub('"', '&quot;').gsub("'", '&apos;')
    end

    def plist_args(name, root)
      ['/usr/bin/ruby', File.join(root, 'bin', 'ug-run'), '--job', name, '--root', root]
    end

    def render(spec, root, home)
      label = "#{Services::LABEL_PREFIX}#{spec['name']}"
      args = plist_args(spec['name'], root)
      log = spec['log'] || File.join(home, Services::STATE_DIR, "#{spec['name']}.log")
      line = []
      line << '<?xml version="1.0" encoding="UTF-8"?>'
      line << '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
      line << '<plist version="1.0">'
      line << '<dict>'
      line << '  <key>Label</key>'
      line << "  <string>#{xml_escape(label)}</string>"
      line << '  <key>LimitLoadToSessionType</key>'
      line << '  <string>Background</string>'
      line << '  <key>ProgramArguments</key>'
      line << '  <array>'
      args.each { |arg| line << "    <string>#{xml_escape(arg)}</string>" }
      line << '  </array>'
      line << '  <key>WorkingDirectory</key>'
      line << "  <string>#{xml_escape(home)}</string>"
      kind = spec['when_kind'] || spec['kind']
      if kind == 'always'
        digest = spec['job_digest']
        digest = Services.job_digest(spec, root) unless digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(digest)
        line << '  <key>RunAtLoad</key>'
        line << '  <true/>'
        line << '  <key>KeepAlive</key>'
        line << '  <true/>'
        line << '  <key>ThrottleInterval</key>'
        line << '  <integer>10</integer>'
        line << "  <!-- underground job digest: #{digest} -->"
      elsif kind == 'every'
        line << '  <key>RunAtLoad</key>'
        line << '  <true/>'
        line << '  <key>StartInterval</key>'
        line << "  <integer>#{spec['interval'].to_i}</integer>"
      elsif kind == 'at'
        cal = spec['calendar'] || [0, 0]
        line << '  <key>RunAtLoad</key>'
        line << '  <true/>'
        line << '  <key>StartCalendarInterval</key>'
        line << '  <dict>'
        line << '    <key>Hour</key>'
        line << "    <integer>#{cal[0].to_i}</integer>"
        line << '    <key>Minute</key>'
        line << "    <integer>#{cal[1].to_i}</integer>"
        line << '  </dict>'
      else
        line << '  <key>RunAtLoad</key>'
        line << '  <false/>'
      end
      line << '  <key>StandardOutPath</key>'
      line << "  <string>#{xml_escape(log)}</string>"
      line << '  <key>StandardErrorPath</key>'
      line << "  <string>#{xml_escape(log)}</string>"
      line << '  <key>EnvironmentVariables</key>'
      line << '  <dict>'
      line << '    <key>HOME</key>'
      line << "    <string>#{xml_escape(home)}</string>"
      line << '    <key>PATH</key>'
      line << '    <string>/usr/bin:/bin:/usr/sbin:/sbin</string>'
      line << '  </dict>'
      line << '</dict>'
      line << '</plist>'
      line.join("\n") + "\n"
    end

    def managed_plist_content?(content, name, root, home)
      return false unless content.is_a?(String)
      args = plist_args(name, root)
      [
        "<key>Label</key>\n  <string>#{xml_escape(label(name))}</string>",
        "<key>LimitLoadToSessionType</key>\n  <string>Background</string>",
        "<key>WorkingDirectory</key>\n  <string>#{xml_escape(home)}</string>"
      ].all? { |needle| content.include?(needle) } &&
        args.all? { |arg| content.include?("<string>#{xml_escape(arg)}</string>") }
    end

    def managed_plist_file?(path, name, root, home)
      raw = begin
        Files.read(path, MAX_PLIST)
      rescue StandardError
        nil
      end
      raw.is_a?(String) && managed_plist_content?(raw, name, root, home)
    end

    def install(jobs, home, uid, root, plist_error)
      dir = prepare_launch_dir!(home, uid)
      results = {}
      desired_names = jobs.keys
      desired_names.sort.each do |name|
        spec = jobs[name]
        log = spec['log'] || File.join(home, Services::STATE_DIR, "#{name}.log")
        ensure_log_parent!(home, uid, log)
      end
      existing = []
      begin
        Dir.entries(dir).sort.each do |entry|
          next unless entry.start_with?(Services::LABEL_PREFIX) && entry.end_with?('.plist')
          existing << entry[Services::LABEL_PREFIX.length...-6]
        end
      rescue SystemCallError
        raise Unsafe.new('the LaunchAgents folder is not safe')
      end
      existing.each do |name|
        next unless Services::NAME_RE =~ name
        path = File.join(dir, "#{Services::LABEL_PREFIX}#{name}.plist")
        ownership_shared! unless managed_plist_file?(path, name, root, home)
      end
      bootout_deadline = nil
      (existing - desired_names).sort.each do |name|
        next unless Services::NAME_RE =~ name
        job_target = target(uid, name)
        bootout_deadline, timeout = bootout_budget(bootout_deadline)
        status = bootout(uid, name, timeout)
        unless status == :absent
          results[name] = { 'state' => 'error', 'text' => unload_text(status) }
          next
        end
        disabled, = run('disable', job_target)
        unless disabled
          results[name] = { 'state' => 'error', 'text' => 'the service job could not be disabled' }
          next
        end
        path = File.join(dir, "#{Services::LABEL_PREFIX}#{name}.plist")
        begin
          st = Files.lstat(path)
          File.unlink(path) if st
        rescue StandardError
          results[name] = { 'state' => 'error', 'text' => 'the service plist could not be removed' }
          next
        end
        Services.clear_runner_crash_fields(home, name)
      end
      desired_names.sort.each do |name|
        spec = jobs[name]
        begin
          content = render(spec, root, home)
          path = File.join(dir, "#{Services::LABEL_PREFIX}#{name}.plist")
          old = Files.lstat(path)
          if old && (!old.file? || old.symlink? || old.uid != uid)
            results[name] = { 'state' => 'error', 'text' => plist_error }
            next
          end
          old_bytes = old ? Files.read(path, MAX_PLIST) : nil
          ownership_shared! if old && old_bytes.nil?
          if old_bytes && !managed_plist_content?(old_bytes, name, root, home)
            ownership_shared!
          end
          info = self.info(uid, name)
          if info['loaded'].nil?
            results[name] = { 'state' => 'error', 'text' => 'the launchd state could not be read' }
            next
          end
          loaded = info['loaded'] == true
          if loaded
            if info['path'].is_a?(String) && !info['path'].empty?
              ownership_shared! unless File.expand_path(info['path']) == File.expand_path(path)
            end
            if info['program'].is_a?(String) && !info['program'].empty?
              ownership_shared! unless info['program'] == '/usr/bin/ruby'
            end
            ownership_shared! if old_bytes.nil?
          end
          if old_bytes == content && loaded
            results[name] = { 'state' => 'ok', 'text' => 'unchanged' }
            next
          end
          begin
            Files.write(path, content, 0o644)
            if loaded
              bootout_deadline, timeout = bootout_budget(bootout_deadline)
              status = bootout(uid, name, timeout)
              unless status == :absent
                restore_plist(path, old_bytes, uid, false)
                results[name] = { 'state' => 'error', 'text' => unload_text(status) }
                next
              end
            end
            enabled, = run('enable', target(uid, name))
            unless enabled
              restore_plist(path, old_bytes, uid, loaded)
              results[name] = { 'state' => 'error', 'text' => 'the service job could not be enabled' }
              next
            end
            started = false
            tries = 5
            tries.times do
              ok, = run('bootstrap', "user/#{uid}", path)
              if ok
                started = true
                break
              end
              sleep 0.1
            end
            unless started
              restore_plist(path, old_bytes, uid, loaded)
              results[name] = { 'state' => 'error', 'text' => 'launchd did not load the service' }
              next
            end
            results[name] = { 'state' => 'ok', 'text' => 'loaded' }
          rescue UG::Error
            raise
          rescue StandardError
            results[name] = { 'state' => 'error', 'text' => 'the service could not be written safely' }
          end
        rescue Unsafe, UG::Error
          raise
        rescue StandardError
          results[name] = { 'state' => 'error', 'text' => 'the service could not be written safely' }
        end
      end
      results
    end
  end
end
