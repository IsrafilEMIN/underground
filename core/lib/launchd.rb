module UG
  module Launchd
    module_function

    def opens?(line)
      line.length > 4 && line.end_with?(' = {')
    end

    def scan_print(text)
      raw = text.to_s.lines.map(&:strip)
      res = { rooted: false, valid: true, header: nil, lines: raw, scalars: [], arguments: [], argument_blocks: 0 }
      pos = raw.index { |line| !line.empty? }
      return res unless pos && raw[pos].split(/[ \t]/, 2).first.to_s.include?('/')
      header = raw[pos]
      key = opens?(header) ? header[0...-4] : ''
      res[:rooted] = true
      res[:header] = header
      return res.merge(valid: false, lines: []) unless pos.zero? && key.match?(/\A[^\/\s]+(?:\/[^\/\s]+)+\z/)
      lines = []
      scalars = []
      arguments = []
      blocks = 0
      depth = 1
      in_args = closed = bad = false
      raw.each_with_index do |line, index|
        next if index <= pos || bad
        if closed
          bad = true unless line.empty?
        elsif in_args
          if line == '}'
            in_args = false
            depth = 1
          else
            arguments << line
          end
        elsif depth > 1
          if line == '}'
            depth -= 1
          elsif opens?(line) || (line.length > 5 && line.end_with?(' => {'))
            depth += 1
          elsif line.match?(/[{}]/)
            bad = true
          end
        elsif !line.empty?
          if line == '}'
            closed = true
            depth = 0
          elsif line == 'arguments = {'
            blocks += 1
            in_args = true
            depth = 2
          elsif opens?(line)
            bad = true if line.split(/[ \t]/, 2).first.to_s.include?('/')
            depth = 2 unless bad
          elsif line.match?(/[{}]/) || (line.include?('=') && !line.include?(' = '))
            bad = true
          elsif (at = line.index(' = '))
            name = line[0...at]
            val = line[(at + 3)..-1]
            if at.zero? || name != name.strip || name.empty? || val.empty? || val.start_with?(' ', "\t")
              bad = true
            else
              lines << line
              scalars << [name, val]
            end
          end
        end
      end
      res[:valid] = !bad && closed && depth.zero? && !in_args
      res.merge(lines: lines, scalars: scalars, arguments: arguments, argument_blocks: blocks)
    end

    def domain_ok?(value, want)
      return true if value == want
      prefix = "#{want} ["
      return false unless value.start_with?(prefix) && value.end_with?(']')
      value[prefix.length...-1].match?(/\A[0-9]+\z/)
    end

    def identity_ok?(text, daemon, program, label, type, domain, user, user_mode, root, expected_args)
      scan = scan_print(text)
      return false unless scan[:rooted] && scan[:valid] &&
                          scan[:header] == "#{domain}/#{label} = {" &&
                          scan[:argument_blocks] == 1 && scan[:arguments] == expected_args
      expected = { 'path' => daemon, 'program' => program, 'type' => type }
      counts = Hash.new(0)
      bad = false
      scan[:scalars].each do |key, val|
        case key
        when 'path', 'program', 'type'
          counts[key] += 1
          bad = true if val != expected[key]
        when 'domain'
          counts[key] += 1
          bad = true unless domain_ok?(val, domain)
        when 'username'
          counts[key] += 1
          if user_mode == 'exact'
            bad = true if val != user
          elsif root
            bad = true if val != 'root'
          else
            bad = true
          end
        when 'uid'
          counts[key] += 1
          bad = true if (root ? val != '0' : val !~ /\A[0-9]+\z/)
        end
      end
      ok = !bad && %w[path program type domain].all? { |name| counts[name] == 1 }
      if user_mode == 'exact'
        ok && counts['username'] == 1 && counts['uid'] <= 1
      elsif root
        ok && counts['username'] <= 1 && counts['uid'] <= 1
      else
        ok && counts['username'].zero? && counts['uid'].zero?
      end
    end

    def identity_command(argv, text)
      return 2 unless argv.length >= 9 && argv[8] == '--'
      daemon, program, label, type, domain, user, user_mode, root_mode = argv[0, 8]
      root = root_mode == '1'
      return 2 unless %w[none exact].include?(user_mode) && %w[0 1].include?(root_mode)
      ok = identity_ok?(text, daemon, program, label, type, domain, user, user_mode, root, argv[9..-1] || [])
      ok ? 0 : 1
    end

    def job_state_fields(text)
      scan = scan_print(text)
      return ['', '', '', ''] if scan[:rooted] && !scan[:valid]
      state = runs = code = pid = ''
      scan[:lines].each do |line|
        state = $1 if state.empty? && line =~ /\Astate = (.*)\z/
        runs = $1 if runs.empty? && line =~ /\Aruns = ([0-9]+)\z/
        code = $1 if code.empty? && line =~ /\Alast exit (?:code|status) = (-?[0-9]+)\z/
        pid = $1 if pid.empty? && line =~ /\Apid = ([1-9][0-9]*)\z/
      end
      [state, runs, code, pid]
    end

    def cli(argv, text)
      return identity_command(argv[1..-1] || [], text) if argv[0] == 'identity'
      return 2 unless argv[0] == 'state'
      puts job_state_fields(text).join('|')
      0
    end

    private_class_method :opens?, :scan_print, :domain_ok?, :identity_ok?, :identity_command, :job_state_fields
  end
end

if __FILE__ == $PROGRAM_NAME
  exit UG::Launchd.cli(ARGV, STDIN.read)
end

require_relative 'paths'
require_relative 'process'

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
      status, out = ChildProcess.run(argv, env: ENV.to_h, timeout: 30, max_output: MAX_PLIST + 1)
      return [false, '', nil] if out.bytesize > MAX_PLIST
      [status.success?, out.force_encoding(Encoding::UTF_8), status]
    rescue SystemCallError, Timeout::Error
      [false, '', nil]
    end

    def run(*args)
      ok, out, = capture(['launchctl', *args])
      [ok, out]
    end

    def target(uid, name)
      "user/#{uid}/#{label(name)}"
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
        scan = scan_print(out)
        return 'unknown' if scan[:rooted] && !scan[:valid]
        running = false
        idle = false
        scan[:lines].each do |line|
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
      scan = scan_print(text)
      return missing(nil) if scan[:rooted] && !scan[:valid]
      out = missing(true)
      recognized = false
      scan[:lines].each do |line|
        case line
        when /\A\s*state = (\S+)/ then out['state'] = $1
        when /\A\s*(pid|runs) = ([0-9]+)/ then out[$1] = $2.to_i
        when /\A\s*last exit (?:code|status) = ([0-9]+)/ then out['last_exit'] = $1.to_i
        when /\A\s*(path|program) = (.+?)\s*\z/ then out[$1] = $2
        else next
        end
        recognized = true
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
      deadline = ChildProcess.monotonic + timeout
      loop do
        current = yield
        return current unless current == :loaded
        return :loaded if ChildProcess.monotonic >= deadline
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
      now = ChildProcess.monotonic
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

    def status_text(out, item, key, limit)
      value = item[key]
      out[key] = value if value.is_a?(String) && value.length <= limit && Services::PRINTABLE_RE.match?(value)
    end

    def status_fields(out, item, stamps:, saved:)
      %w[runs last_exit failures missed missed_total attempts rapid_exits].each do |key|
        out[key] = item[key] if item[key].is_a?(Integer)
      end
      %w[start_failed timeout].each { |key| out[key] = item[key] == true if saved || item.key?(key) }
      %w[crash_loop unready].each { |key| out[key] = item[key] == true if item.key?(key) }
      pid = item['start_pid']
      out['start_pid'] = pid if pid.is_a?(Integer) && pid > 0
      %w[last_start last_end].each { |key| status_text(out, item, key, 64) } if stamps
      %w[missed_policy next_run restart_after cause].each { |key| status_text(out, item, key, 128) }
      clean_pending(item['pending'])
    end

    def clean_status(item)
      out = missing(nil)
      return out unless item.is_a?(Hash)
      out['loaded'] = item['loaded'] if [true, false].include?(item['loaded'])
      out['pid'] = item['pid'] if item['pid'].is_a?(Integer)
      status_text(out, item, 'state', 64)
      pending = status_fields(out, item, stamps: true, saved: false)
      %w[last_confirmed next_action].each { |key| status_text(out, item, key, 200) }
      out['pending'] = pending if pending
      out['completed'] = item['completed'] == true if item.key?('completed')
      out['in_progress'] = true if item['in_progress'] == true && !pending
      out
    end

    def clean_pending(value)
      return nil unless value.is_a?(Hash)
      out = { 'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying' }
      status_text(out, value, 'effect', 200)
      out['attempt'] = value['attempt'] if value['attempt'].is_a?(Integer)
      status_text(out, value, 'started', 64)
      reason = value['reason']
      if %w[timeout signal].include?(reason)
        out['reason'] = reason
        out['exit'] = value['exit'] if value['exit'].is_a?(Integer)
      end
      out
    end

    def with_saved(info, saved, stamps = false)
      return info unless saved.is_a?(Hash)
      pending = status_fields(info, saved, stamps: stamps, saved: true)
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
        info['next_action'] = pending['next']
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
      return :unsafe unless Paths.under?(path, home)
      parts = path == home ? [] : path[(home.length + 1)..-1].split('/', -1)
      return :unsafe if parts.any? { |p| p.empty? || p == '.' || p == '..' }
      owners = [uid]
      return :unsafe if Paths.dir_problem(home, Files.lstat(home), uids: owners, mask: 0o022)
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
        end
        return :unsafe if Paths.dir_problem(cur, st, uids: owners, mask: 0o022)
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
      unless Paths.plain_relative?(rel) && rel.end_with?('.log')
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
      label = self.label(spec['name'])
      args = plist_args(spec['name'], root)
      log = job_log(spec, home)
      line = Services::PLIST_HEADER.dup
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
      line << '  <key>RunAtLoad</key>'
      line << (%w[always every at].include?(kind) ? '  <true/>' : '  <false/>')
      if kind == 'always'
        digest = spec['job_digest']
        digest = Services.job_digest(spec, root) unless digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(digest)
        line << '  <key>KeepAlive</key>'
        line << '  <true/>'
        line << '  <key>ThrottleInterval</key>'
        line << '  <integer>10</integer>'
        line << "  <!-- underground job digest: #{digest} -->"
      elsif kind == 'every'
        line << '  <key>StartInterval</key>'
        line << "  <integer>#{spec['interval'].to_i}</integer>"
      elsif kind == 'at'
        cal = spec['calendar'] || [0, 0]
        line << '  <key>StartCalendarInterval</key>'
        line << '  <dict>'
        line << '    <key>Hour</key>'
        line << "    <integer>#{cal[0].to_i}</integer>"
        line << '    <key>Minute</key>'
        line << "    <integer>#{cal[1].to_i}</integer>"
        line << '  </dict>'
      end
      log_path = "  <string>#{xml_escape(log)}</string>"
      line << '  <key>StandardOutPath</key>' << log_path
      line << '  <key>StandardErrorPath</key>' << log_path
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

    def job_log(spec, home, name = spec['name'])
      spec['log'] || File.join(home, Services::STATE_DIR, "#{name}.log")
    end

    def start_job(uid, name, path)
      enabled, = run('enable', target(uid, name))
      return 'the service job could not be enabled' unless enabled
      5.times do
        ok, = run('bootstrap', "user/#{uid}", path)
        return if ok
        sleep 0.1
      end
      'launchd did not load the service'
    end

    def install(jobs, home, uid, root, plist_error)
      dir = prepare_launch_dir!(home, uid)
      results = {}
      desired_names = jobs.keys.sort
      desired_names.each do |name|
        ensure_log_parent!(home, uid, job_log(jobs[name], home, name))
      end
      existing = []
      begin
        Dir.entries(dir).sort.each do |entry|
          next unless entry.start_with?(Services::LABEL_PREFIX) && entry.end_with?('.plist')
          name = entry[Services::LABEL_PREFIX.length...-6]
          existing << name if Services::NAME_RE.match?(name)
        end
      rescue SystemCallError
        raise Unsafe.new('the LaunchAgents folder is not safe')
      end
      existing.each do |name|
        path = File.join(dir, "#{label(name)}.plist")
        ownership_shared! unless managed_plist_file?(path, name, root, home)
      end
      bootout_deadline = nil
      (existing - desired_names).sort.each do |name|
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
        path = File.join(dir, "#{label(name)}.plist")
        begin
          File.unlink(path) if Files.lstat(path)
        rescue StandardError
          results[name] = { 'state' => 'error', 'text' => 'the service plist could not be removed' }
          next
        end
        Services.clear_runner_crash_fields(home, name)
      end
      desired_names.each do |name|
        begin
          content = render(jobs[name], root, home)
          path = File.join(dir, "#{label(name)}.plist")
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
          error = start_job(uid, name, path)
          restore_plist(path, old_bytes, uid, loaded) if error
          results[name] = { 'state' => error ? 'error' : 'ok', 'text' => error || 'loaded' }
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
