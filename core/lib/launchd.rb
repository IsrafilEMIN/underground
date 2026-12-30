module UG
  module Launchd
    FIELD = /\A([^={}\s](?:[^={}]*[^={}\s])?) (=|=>) (.+)\z/.freeze

    module_function

    def scan_print(text)
      raw = text.to_s.lines.map(&:strip)
      res = { rooted: false, valid: true, header: nil, lines: raw, scalars: [], arguments: [], argument_blocks: 0 }
      pos = raw.index { |line| !line.empty? }
      return res unless pos && raw[pos].split(/[ \t]/, 2).first.to_s.include?('/')
      header = raw[pos]
      hm = FIELD.match(header)
      res[:rooted] = true
      res[:header] = header
      unless pos.zero? && hm && hm[2] == '=' && hm[3] == '{' &&
             hm[1].match?(/\A[^\/\s]+(?:\/[^\/\s]+)+\z/)
        return res.merge(valid: false, lines: [])
      end
      lines = []
      scalars = []
      arguments = []
      blocks = 0
      depth = 1
      in_args = closed = bad = false
      raw.each_with_index do |line, index|
        next if index <= pos || bad
        f = FIELD.match(line)
        if closed
          bad = true unless line.empty?
        elsif in_args
          arguments << line unless line == '}'
          in_args, depth = false, 1 if line == '}'
        elsif depth > 1
          depth -= 1 if line == '}'
          depth += 1 if f && f[3] == '{'
          bad = true if line != '}' && !f && line.match?(/[{}]/)
        elsif line == '}'
          closed = true
          depth = 0
        elsif !line.empty? && f && f[2] == '=' && f[3] == '{'
          args = f[1] == 'arguments'
          blocks += 1 if args
          bad = true if !args && line.split(/[ \t]/, 2).first.to_s.include?('/')
          in_args, depth = args, 2 unless bad
        elsif !line.empty? && f && f[2] == '='
          lines << line
          scalars << [f[1], f[3]]
        elsif !line.empty? && (line.match?(/[{}]/) || line.include?('='))
          bad = true
        end
      end
      res[:valid] = !bad && closed && depth.zero? && !in_args
      res.merge(lines: lines, scalars: scalars, arguments: arguments, argument_blocks: blocks)
    end

    def identity_ok?(text, daemon, program, label, type, domain, user, user_mode, root, expected_args)
      scan = scan_print(text)
      return false unless scan[:rooted] && scan[:valid] &&
                          scan[:header] == "#{domain}/#{label} = {" &&
                          scan[:argument_blocks] == 1 && scan[:arguments] == expected_args
      rules = {
        'path' => ->(value) { value == daemon },
        'program' => ->(value) { value == program },
        'type' => ->(value) { value == type },
        'domain' => lambda do |value|
          prefix = "#{domain} ["
          value == domain || (value.start_with?(prefix) && value.end_with?(']') &&
                              value[prefix.length...-1].match?(/\A[0-9]+\z/))
        end,
        'username' => ->(value) { user_mode == 'exact' ? value == user : (root ? value == 'root' : false) },
        'uid' => ->(value) { root ? value == '0' : value =~ /\A[0-9]+\z/ }
      }
      counts = Hash.new(0)
      bad = false
      scan[:scalars].each do |key, val|
        next unless rules.key?(key)
        counts[key] += 1
        bad = true unless rules[key].call(val)
      end
      ok = !bad && %w[path program type domain].all? { |name| counts[name] == 1 }
      return ok && counts['username'] == 1 && counts['uid'] <= 1 if user_mode == 'exact'
      return ok && counts['username'] <= 1 && counts['uid'] <= 1 if root
      ok && counts['username'].zero? && counts['uid'].zero?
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

    private_class_method :identity_ok?, :identity_command, :job_state_fields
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
    STATUS_INTS = %w[runs last_exit failures missed missed_total attempts rapid_exits].freeze
    STATUS_TEXTS = {
      'state' => 64, 'last_start' => 64, 'last_end' => 64,
      'missed_policy' => 128, 'next_run' => 128, 'restart_after' => 128, 'cause' => 128,
      'last_confirmed' => 200, 'next_action' => 200
    }.freeze
    UNLOAD_TEXT = {
      failed: 'the service job could not be unloaded',
      loaded: 'the service job is still loaded'
    }.freeze
    CRASH_ACTION = 'stop restarting, inspect the crash cause and repair before retrying'.freeze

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
      after = wait_until_absent(timeout) do
        loaded = info(uid, name)['loaded']
        loaded == true ? :loaded : (loaded == false ? :absent : :error)
      end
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
      UNLOAD_TEXT.fetch(status, 'the launchd state could not be read')
    end

    def copy_text(out, item, key, limit)
      value = item[key]
      out[key] = value if value.is_a?(String) && value.length <= limit && Services::PRINTABLE_RE.match?(value)
    end

    def status_fields(out, item, stamps:, saved:)
      STATUS_INTS.each { |key| out[key] = item[key] if item[key].is_a?(Integer) }
      %w[start_failed timeout].each { |key| out[key] = item[key] == true if saved || item.key?(key) }
      %w[crash_loop unready].each { |key| out[key] = item[key] == true if item.key?(key) }
      pid = item['start_pid']
      out['start_pid'] = pid if pid.is_a?(Integer) && pid > 0
      STATUS_TEXTS.each do |key, limit|
        next if %w[last_start last_end].include?(key) && !stamps
        copy_text(out, item, key, limit)
      end
      clean_pending(item['pending'])
    end

    def clean_status(item)
      out = missing(nil)
      return out unless item.is_a?(Hash)
      out['loaded'] = item['loaded'] if [true, false].include?(item['loaded'])
      out['pid'] = item['pid'] if item['pid'].is_a?(Integer)
      copy_text(out, item, 'state', 64)
      pending = status_fields(out, item, stamps: true, saved: false)
      %w[last_confirmed next_action].each { |key| copy_text(out, item, key, 200) }
      out['pending'] = pending if pending
      out['completed'] = item['completed'] == true if item.key?('completed')
      out['in_progress'] = true if item['in_progress'] == true && !pending
      out
    end

    def clean_pending(value)
      return nil unless value.is_a?(Hash)
      out = { 'state' => 'uncertain', 'next' => 'reconcile receiver evidence before retrying' }
      copy_text(out, value, 'effect', 200)
      out['attempt'] = value['attempt'] if value['attempt'].is_a?(Integer)
      copy_text(out, value, 'started', 64)
      reason = value['reason']
      out['reason'] = reason if %w[timeout signal].include?(reason)
      out['exit'] = value['exit'] if out['reason'] && value['exit'].is_a?(Integer)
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
        info['next_action'] = CRASH_ACTION if saved['crash_loop'] == true || saved['unready'] == true
      end
      info
    end

    def prepare_dirs(home, uid, path, mode)
      return :unsafe unless home.is_a?(String) && home.start_with?('/') && path.is_a?(String)
      return :unsafe unless Paths.under?(path, home)
      parts = path == home ? [] : path[(home.length + 1)..-1].split('/', -1)
      return :unsafe if parts.any? { |part| part.empty? || part == '.' || part == '..' }
      dirs = [home]
      parts.each { |part| dirs << File.join(dirs.last, part) }
      dirs.each_with_index do |dir, index|
        st = Files.lstat(dir)
        if st.nil? && index.positive?
          begin
            Dir.mkdir(dir, mode)
            File.chmod(mode, dir)
          rescue Errno::EEXIST
          rescue SystemCallError
            return :unsafe
          end
          st = Files.lstat(dir)
        end
        return :unsafe if Paths.dir_problem(dir, st, uids: [uid], mask: 0o022)
      end
      :ok
    end

    def ensure_log_parent!(home, uid, log)
      base = File.join(home, Services::STATE_DIR)
      bad = 'the service log folder is not safe'
      raise Unsafe.new(bad) unless log.is_a?(String) && log.start_with?("#{base}/")
      rel = log[(base.length + 1)..-1]
      raise Unsafe.new(bad) unless Paths.plain_relative?(rel) && rel.end_with?('.log')
      raise Unsafe.new(bad) unless prepare_dirs(home, uid, File.dirname(log), 0o700) == :ok
      st = Files.lstat(log)
      if st && (Paths.file_problem(log, st, uid: uid) || (st.mode & 0o022) != 0)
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
      line.push('  <key>Label</key>', "  <string>#{xml_escape(label)}</string>",
                '  <key>LimitLoadToSessionType</key>', '  <string>Background</string>',
                '  <key>ProgramArguments</key>', '  <array>')
      args.each { |arg| line << "    <string>#{xml_escape(arg)}</string>" }
      line.push('  </array>', '  <key>WorkingDirectory</key>', "  <string>#{xml_escape(home)}</string>")
      kind = spec['when_kind'] || spec['kind']
      line << '  <key>RunAtLoad</key>'
      line << (%w[always every at].include?(kind) ? '  <true/>' : '  <false/>')
      if kind == 'always'
        digest = spec['job_digest']
        digest = Services.job_digest(spec, root) unless digest.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(digest)
        line.push('  <key>KeepAlive</key>', '  <true/>', '  <key>ThrottleInterval</key>', '  <integer>10</integer>')
        line << "  <!-- underground job digest: #{digest} -->"
      elsif kind == 'every'
        line.push('  <key>StartInterval</key>', "  <integer>#{spec['interval'].to_i}</integer>")
      elsif kind == 'at'
        cal = spec['calendar'] || [0, 0]
        line.push('  <key>StartCalendarInterval</key>', '  <dict>', '    <key>Hour</key>',
                  "    <integer>#{cal[0].to_i}</integer>", '    <key>Minute</key>',
                  "    <integer>#{cal[1].to_i}</integer>", '  </dict>')
      end
      log_path = "  <string>#{xml_escape(log)}</string>"
      line.push('  <key>StandardOutPath</key>', log_path, '  <key>StandardErrorPath</key>', log_path,
                '  <key>EnvironmentVariables</key>', '  <dict>', '    <key>HOME</key>',
                "    <string>#{xml_escape(home)}</string>", '    <key>PATH</key>',
                '    <string>/usr/bin:/bin:/usr/sbin:/sbin</string>', '  </dict>', '</dict>', '</plist>')
      line.join("\n") + "\n"
    end

    def managed_plist_content?(content, name, root, home)
      return false unless content.is_a?(String)
      args = plist_args(name, root)
      needles = [
        "<key>Label</key>\n  <string>#{xml_escape(label(name))}</string>",
        "<key>LimitLoadToSessionType</key>\n  <string>Background</string>",
        "<key>WorkingDirectory</key>\n  <string>#{xml_escape(home)}</string>"
      ]
      needles.all? { |needle| content.include?(needle) } &&
        args.all? { |arg| content.include?("<string>#{xml_escape(arg)}</string>") }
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
      dir = File.join(home, 'Library', 'LaunchAgents')
      raise Unsafe.new('the LaunchAgents folder is not safe') unless prepare_dirs(home, uid, dir, 0o755) == :ok
      results = {}
      desired_names = jobs.keys.sort
      desired_names.each { |name| ensure_log_parent!(home, uid, job_log(jobs[name], home, name)) }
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
        raw = begin
          Files.read(path, MAX_PLIST)
        rescue StandardError
          nil
        end
        ownership_shared! unless raw.is_a?(String) && managed_plist_content?(raw, name, root, home)
      end
      failed = lambda do |name, text|
        results[name] = { 'state' => 'error', 'text' => text }
      end
      bootout_deadline = nil
      (existing - desired_names).sort.each do |name|
        bootout_deadline, timeout = bootout_budget(bootout_deadline)
        status = bootout(uid, name, timeout)
        next failed.call(name, unload_text(status)) unless status == :absent
        disabled, = run('disable', target(uid, name))
        next failed.call(name, 'the service job could not be disabled') unless disabled
        path = File.join(dir, "#{label(name)}.plist")
        begin
          File.unlink(path) if Files.lstat(path)
        rescue StandardError
          next failed.call(name, 'the service plist could not be removed')
        end
        Services.clear_runner_crash_fields(home, name)
      end
      desired_names.each do |name|
        begin
          content = render(jobs[name], root, home)
          path = File.join(dir, "#{label(name)}.plist")
          old = Files.lstat(path)
          if old && Paths.file_problem(path, old, uid: uid)
            next failed.call(name, plist_error)
          end
          old_bytes = old ? Files.read(path, MAX_PLIST) : nil
          ownership_shared! if old && old_bytes.nil?
          ownership_shared! if old_bytes && !managed_plist_content?(old_bytes, name, root, home)
          info = self.info(uid, name)
          next failed.call(name, 'the launchd state could not be read') if info['loaded'].nil?
          loaded = info['loaded'] == true
          if loaded
            bad_path = info['path'].is_a?(String) && !info['path'].empty? &&
                       File.expand_path(info['path']) != File.expand_path(path)
            bad_program = info['program'].is_a?(String) && !info['program'].empty? &&
                          info['program'] != '/usr/bin/ruby'
            ownership_shared! if bad_path || bad_program || old_bytes.nil?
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
              next failed.call(name, unload_text(status))
            end
          end
          error = start_job(uid, name, path)
          restore_plist(path, old_bytes, uid, loaded) if error
          results[name] = { 'state' => error ? 'error' : 'ok', 'text' => error || 'loaded' }
        rescue Unsafe, UG::Error
          raise
        rescue StandardError
          failed.call(name, 'the service could not be written safely')
        end
      end
      results
    end
  end
end
