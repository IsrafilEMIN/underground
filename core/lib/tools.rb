require 'json'
require 'timeout'
require 'uri'
require_relative 'files'

module UG
  module Tools
    MAX_TOOLS = 100
    MAX_WISH = 262_144
    MAX_RESULT = 1_048_576
    RETRY_SECONDS = 900
    URL_MAX = 2000
    TEST_WORD_MAX = 20
    TEST_WORD_LENGTH_MAX = 200
    TEST_SECONDS_MIN = 1
    TEST_SECONDS_MAX = 120
    TEXT_MAX = 300
    ACTION_MAX = 200
    MAX_RECOVERY_STATE = 1_048_576
    RECOVERY_PENDING_STAGES = %w[prepared preparing protecting protected trying trial reverting].freeze

    NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
    SHA_RE = /\A[0-9a-f]{64}\z/.freeze
    COMMIT_RE = /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.freeze
    PROGRAM_RE = %r{\A[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*\z}.freeze
    TIME_RE = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/.freeze
    CONTROL_RE = /[\x00-\x1f\x7f]/.freeze
    URL_BAD_RE = /[[:space:]\x00-\x1f\x7f]/.freeze
    PRINTABLE_ASCII_RE = /\A[\x20-\x7e]*\z/.freeze

    KINDS = %w[bin tar tar.gz zip].freeze
    STATES = %w[working done refused].freeze
    LIFECYCLE_STATES = %w[active archived absent].freeze
    RESERVED_NAMES = %w[result.json install.log].freeze
    LIST_FIELDS = %w[format tools].freeze
    ENTRY_FIELDS = %w[name version kind url sha256 program strip test test_seconds state].freeze
    WISH_FIELDS = %w[format commit tools].freeze
    RESULT_FIELDS = %w[format commit at state tools text].freeze
    RESULT_TOOL_FIELDS = %w[name version exit text].freeze
    FAILURE_STAGES = %w[input check lock recovery download verify unpack start activate cleanup run].freeze
    RETRY_DECISIONS = %w[none next-look after-300s].freeze
    ERROR_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
    RESULT_TOOL_OPTIONAL_FIELDS = %w[active_version failed_at stage error action retry request requested_at].freeze
    RESULT_TOOL_ALLOWED_FIELDS = (RESULT_TOOL_FIELDS + RESULT_TOOL_OPTIONAL_FIELDS).freeze
    FAILURE_FIELD_TEXT = {
      'active_version' => 'be an exact version or null',
      'failed_at' => 'be a UTC timestamp',
      'stage' => 'be a known stage',
      'error' => 'be a stable error id',
      'action' => 'be printable ASCII, at most 200 characters',
      'retry' => 'be a known decision',
      'request' => 'be a 64 hex digest',
      'requested_at' => 'be a UTC timestamp'
    }.freeze

    def self.wish_dir(root)
      File.join(root, 'wish')
    end

    def self.wish_path(root)
      File.join(root, 'wish', 'tools.json')
    end

    def self.tools_dir(root)
      File.join(root, 'tools')
    end

    def self.result_path(root)
      File.join(root, 'tools', 'result.json')
    end

    def self.tool_dir(root, name)
      File.join(root, 'tools', name)
    end

    def self.tool_current(root, name)
      File.join(root, 'tools', name, 'current')
    end

    def self.tool_current_path(root, name, program)
      File.join(root, 'tools', name, 'current', program)
    end

    def self.tool_state_path(root, name)
      File.join(root, 'tools', name, '.lifecycle.json')
    end

    def self.path_in_use?(target)
      return false unless target.is_a?(String) && target.start_with?('/') && target != '/'
      st = begin
        Files.lstat(target)
      rescue SystemCallError
        return true
      end
      return false unless st
      dir = st.directory? && !st.symlink?
      if File.directory?('/proc')
        proc_path_in_use?(target, dir)
      else
        lsof_path_in_use?(target, dir)
      end
    end

    def self.path_match?(path, target, dir)
      return false if path.nil? || path.empty?
      clean = path.sub(/ \(deleted\)\z/, '')
      dir ? (clean == target || clean.start_with?("#{target}/")) : clean == target
    end

    def self.proc_path_in_use?(target, dir)
      Dir.glob('/proc/[0-9]*').sort.each do |folder|
        pid = File.basename(folder).to_i
        next if pid == Process.pid
        %w[cwd exe].each do |name|
          begin
            return true if path_match?(File.readlink(File.join(folder, name)), target, dir)
          rescue SystemCallError
            next
          end
        end
        begin
          Dir.glob(File.join(folder, 'fd', '*')).sort.each do |fd|
            begin
              return true if path_match?(File.readlink(fd), target, dir)
            rescue SystemCallError
              next
            end
          end
        rescue SystemCallError
          nil
        end
        begin
          File.foreach(File.join(folder, 'maps')) do |line|
            fields = line.chomp.split(/\s+/, 6)
            next unless fields.length == 6
            return true if path_match?(fields[5], target, dir)
          end
        rescue SystemCallError
          next
        end
      end
      false
    end

    def self.lsof_path_in_use?(target, dir)
      lsof = ['/usr/sbin/lsof', '/usr/bin/lsof'].find do |path|
        st = Files.lstat(path)
        st&.file? && (st.mode & 0o022) == 0 && File.executable?(path)
      rescue SystemCallError
        false
      end
      return true if lsof.nil?
      cmd = [lsof, '-nP', '-F', 'p']
      cmd += dir ? ['+D', target] : [target]
      out = nil
      status = nil
      begin
        Timeout.timeout(5) do
          out = IO.popen(cmd, err: File::NULL, &:read)
          status = $?
        end
      rescue Timeout::Error, SystemCallError
        return true
      end
      pids = out.to_s.each_line.select { |line| line.start_with?('p') }.map { |line| line[1..-1].to_i }
      return true if pids.any? { |pid| pid != Process.pid }
      !status.is_a?(Process::Status) || (!status.success? && status.exitstatus != 1)
    end

    def self.entry_state(entry)
      state = entry.is_a?(Hash) ? entry['state'] : nil
      state.is_a?(String) && LIFECYCLE_STATES.include?(state) ? state : 'active'
    end

    def self.safe_name(value)
      text = value.to_s.gsub(CONTROL_RE, '?')
      text.length > 60 ? text[0, 60] + '...' : text
    end

    def self.invalid!(text, source, action = 'correct tools.yml and push it again')
      raise UG::Error.new(78, 'tools-invalid', "#{source}: #{text}", action)
    end

    def self.check_map_keys!(doc, allowed, source, where)
      doc.each_key do |key|
        unless key.is_a?(String) && allowed.include?(key)
          invalid!("unknown field #{safe_name(key)} in #{where}", source)
        end
      end
    end

    def self.string_field?(value)
      value.is_a?(String) && value.valid_encoding?
    end

    def self.control_free?(value)
      string_field?(value) && !value.match?(CONTROL_RE)
    end

    def self.valid_name?(name)
      string_field?(name) && NAME_RE.match?(name) && !RESERVED_NAMES.include?(name)
    end

    def self.valid_version?(value)
      string_field?(value) && VERSION_RE.match?(value) && !%w[latest current].include?(value.downcase)
    end

    def self.valid_sha256?(value)
      string_field?(value) && SHA_RE.match?(value)
    end

    def self.valid_kind?(value)
      string_field?(value) && KINDS.include?(value)
    end

    def self.valid_lifecycle_state?(value)
      string_field?(value) && LIFECYCLE_STATES.include?(value)
    end

    def self.valid_strip_value?(value)
      value.is_a?(Integer) && (value == 0 || value == 1)
    end

    def self.strip_conflict?(value, kind)
      value == 1 && kind == 'bin'
    end

    def self.test_word_error(word)
      return 'test-length' unless string_field?(word) && !word.empty? && word.length <= TEST_WORD_LENGTH_MAX
      return 'test-control' unless control_free?(word)
      return 'test-length' if word.strip.empty?
      nil
    end

    def self.valid_test_word?(word)
      test_word_error(word).nil?
    end

    def self.valid_test_seconds?(value)
      value.is_a?(Integer) && value >= TEST_SECONDS_MIN && value <= TEST_SECONDS_MAX
    end

    def self.valid_failure_stage?(value)
      string_field?(value) && FAILURE_STAGES.include?(value)
    end

    def self.valid_error_id?(value)
      string_field?(value) && ERROR_RE.match?(value)
    end

    def self.valid_action?(value)
      string_field?(value) && value.length.between?(1, ACTION_MAX) && PRINTABLE_ASCII_RE.match?(value)
    end

    def self.valid_text?(value)
      string_field?(value) && value.length <= TEXT_MAX && PRINTABLE_ASCII_RE.match?(value)
    end

    def self.failure_field_valid?(key, value)
      case key
      when 'active_version' then value.nil? || valid_version?(value)
      when 'failed_at', 'requested_at' then valid_utc_time?(value)
      when 'stage' then valid_failure_stage?(value)
      when 'error' then valid_error_id?(value)
      when 'action' then valid_action?(value)
      when 'retry' then string_field?(value) && RETRY_DECISIONS.include?(value)
      when 'request' then valid_sha256?(value)
      else false
      end
    end

    def self.install_check(args)
      name, version, url, sha256, kind, strip, program, seconds, given, *words = args
      return 'name' unless string_field?(name) && NAME_RE.match?(name)
      return 'reserved-name' if RESERVED_NAMES.include?(name)
      return 'version' unless valid_version?(version)
      return 'url' unless valid_url?(url)
      return 'sha256' unless valid_sha256?(sha256)
      return 'kind' unless valid_kind?(kind)
      return 'strip' unless string_field?(strip) && %w[0 1].include?(strip) && !strip_conflict?(strip.to_i, kind)
      return 'program' unless valid_program_path?(program)
      return 'seconds' unless string_field?(seconds) && seconds.match?(/\A[1-9][0-9]*\z/)
      return 'seconds' unless valid_test_seconds?(Integer(seconds, 10))
      if given == '1'
        return 'test-count' if words.length < 1 || words.length > TEST_WORD_MAX
        words.each do |word|
          problem = test_word_error(word)
          return problem if problem
        end
      end
      'ok'
    end

    def self.fold_segment(value)
      value.to_s.downcase.unicode_normalize(:nfc)
    rescue ArgumentError, Encoding::CompatibilityError
      value.to_s.downcase
    end

    def self.valid_program_path?(value)
      return false unless string_field?(value) && PROGRAM_RE.match?(value)
      value.split('/', -1).none? { |part| part == '.' || part == '..' || Files.reserved?(part) }
    end

    def self.release_unsafe!(text, id = 'tools-unsafe', action = 'restore the protected tool release or reinstall the selected version')
      raise UG::Error.new(77, id, text, action)
    end

    def self.release_lstat(path, id)
      Files.lstat(path)
    rescue SystemCallError
      release_unsafe!('the tool release path cannot be read', id)
    end

    def self.check_release_dir!(st, what, id)
      unless st.directory? && !st.symlink? && [0, Process.euid].include?(st.uid)
        release_unsafe!("#{what} is not a plain protected folder", id)
      end
      if (st.mode & 0o022) != 0
        release_unsafe!("#{what} is writable by group or others", id)
      end
      st
    end

    def self.protected_release_metadata?(entry, st)
      match = /\A\.(?:manifest|test)-(.+)\z/.match(entry)
      return false unless match
      version = match[1]
      return false unless valid_version?(version)
      st.file? && !st.symlink? && st.nlink == 1 &&
        [0, Process.euid].include?(st.uid) &&
        (st.mode & 0o222) == 0 && (st.mode & 0o111) == 0
    end

    def self.check_mixed_layout!(tool_dir, name, id = 'tools-unsafe')
      entries = begin
        Dir.children(tool_dir).sort
      rescue SystemCallError
        return true
      end
      versioned = entries.include?('current')
      flat = entries.any? do |entry|
        next false if entry == 'current' || entry == '.lifecycle.json'
        st = release_lstat(File.join(tool_dir, entry), id)
        next false unless st
        next false if protected_release_metadata?(entry, st)
        st.file? || st.symlink? || %w[bin lib share].include?(entry)
      end
      if versioned && flat
        release_unsafe!("mixed layout: tool #{name} has both flat and versioned release markers", id,
                        'remove the flat release files and reinstall the tool')
      end
      true
    end

    # Inspect the installed release without following an agent-replaceable link.
    # Missing pieces mean "not installed"; unsafe pieces are refused.
    def self.inspect_installed_release(root, name, id: 'tools-unsafe')
      return { 'status' => 'missing' } unless root.is_a?(String) && root.start_with?('/') && valid_name?(name)
      root_st = release_lstat(root, id)
      return { 'status' => 'missing' } if root_st.nil?
      check_release_dir!(root_st, 'the tool installation root', id)
      tools_st = release_lstat(File.join(root, 'tools'), id)
      return { 'status' => 'missing' } if tools_st.nil?
      check_release_dir!(tools_st, 'the tool store', id)
      tool_dir = File.join(root, 'tools', name)
      name_st = release_lstat(tool_dir, id)
      return { 'status' => 'missing' } if name_st.nil?
      check_release_dir!(name_st, 'the tool folder', id)
      check_mixed_layout!(tool_dir, name, id)
      current = File.join(tool_dir, 'current')
      curr_st = release_lstat(current, id)
      return { 'status' => 'missing' } if curr_st.nil?
      release_unsafe!('an installed tool current path is not a link', id) unless curr_st.symlink?
      target = begin
        File.readlink(current)
      rescue SystemCallError
        release_unsafe!('an installed tool current link cannot be read', id)
      end
      unless valid_version?(target)
        release_unsafe!('a tool current link does not point to a version folder', id)
      end
      vdir = File.join(tool_dir, target)
      vst = release_lstat(vdir, id)
      release_unsafe!('an installed tool current link is broken', id) if vst.nil?
      check_release_dir!(vst, 'an installed tool path', id)
      real_tool = begin
        File.realpath(tool_dir)
      rescue SystemCallError
        release_unsafe!('the tool folder cannot be resolved', id)
      end
      real_v = begin
        File.realpath(vdir)
      rescue SystemCallError
        release_unsafe!('the tool release cannot be resolved', id)
      end
      release_unsafe!('an installed tool path escapes its tool folder', id) unless real_v == File.join(real_tool, target)
      { 'status' => 'ok', 'version' => target, 'dir' => vdir, 'tool_dir' => tool_dir }
    end

    def self.release_program!(root, name, version, program, id: 'tools-unsafe')
      info = inspect_installed_release(root, name, id: id)
      return nil unless info['status'] == 'ok' && info['version'] == version
      return nil unless valid_program_path?(program)
      path = info['dir']
      parts = program.split('/')
      parts.each_with_index do |part, index|
        path = File.join(path, part)
        st = release_lstat(path, id)
        return nil if st.nil?
        release_unsafe!('the validator program contains a link', id) if st.symlink?
        final = index == parts.length - 1
        unless final
          check_release_dir!(st, 'the validator program parent', id)
          next
        end
        unless st.file? && st.nlink == 1 && [0, Process.euid].include?(st.uid) && (st.mode & 0o022) == 0
          release_unsafe!('the validator program is not a plain protected file', id)
        end
        return nil unless (st.mode & 0o111) != 0
      end
      path
    end

    def self.valid_utc_time?(value)
      return false unless string_field?(value) && TIME_RE.match?(value)
      Time.utc(*value.scan(/\d+/).map(&:to_i)).strftime('%Y-%m-%dT%H:%M:%SZ') == value
    rescue ArgumentError
      false
    end

    HOST_RE = /\A(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z/.freeze
    IPV6_RE = /\A\[?[0-9A-Fa-f:.]+\]?\z/.freeze

    def self.valid_url?(url)
      return false unless string_field?(url) && url.start_with?('https://')
      return false if url.length > URL_MAX || url.match?(URL_BAD_RE)
      authority = url['https://'.length..-1].split(%r{[/?#]}, 2).first.to_s
      return false if authority.include?('@')
      uri = begin
        URI.parse(url)
      rescue URI::InvalidURIError
        return false
      end
      return false unless uri.is_a?(URI::HTTPS)
      return false if uri.userinfo || uri.user || uri.password
      host = uri.host
      return false unless host.is_a?(String) && !host.empty?
      if host.include?(':')
        IPV6_RE.match?(host)
      else
        HOST_RE.match?(host)
      end
    end

    def self.validate_entry(item, index, source)
      where = "item #{index + 1}"
      invalid!("#{where} must be a map", source) unless item.is_a?(Hash)
      check_map_keys!(item, ENTRY_FIELDS, source, where)
      name = item['name']
      invalid!("#{where}: name must be a lowercase name, not a reserved store name", source) unless valid_name?(name)
      version = item['version']
      invalid!("#{where}: version must be given", source) unless item.key?('version')
      invalid!("#{where} (#{name}): version must be exact text, not latest or current", source) unless valid_version?(version)
      state = item.key?('state') ? item['state'] : 'active'
      unless valid_lifecycle_state?(state)
        invalid!("#{where} (#{name}): state must be active, archived or absent", source)
      end
      kind = item.key?('kind') ? item['kind'] : 'bin'
      invalid!("#{where} (#{name}): kind must be one of #{KINDS.join(', ')}", source) unless valid_kind?(kind)
      url = item['url']
      if state == 'active' || item.key?('url')
        invalid!("#{where} (#{name}): url must be https:// with a host, no credentials or spaces, and at most 2000 characters", source) unless valid_url?(url)
      end
      sha256 = item['sha256']
      if state == 'active' || item.key?('sha256')
        invalid!("#{where} (#{name}): sha256 must be 64 lowercase hex digits", source) unless valid_sha256?(sha256)
      end
      program = item.key?('program') ? item['program'] : name
      invalid!("#{where} (#{name}): program must be a plain relative path without . or .. or reserved parts", source) unless valid_program_path?(program)
      strip = item.key?('strip') ? item['strip'] : 0
      unless valid_strip_value?(strip)
        invalid!("#{where} (#{name}): strip must be 0 or 1", source)
      end
      if strip_conflict?(strip, kind)
        invalid!("#{where} (#{name}): strip cannot be 1 with bin", source)
      end
      test = item.key?('test') ? item['test'] : ['--version']
      unless test.is_a?(Array) && test.length >= 1 && test.length <= TEST_WORD_MAX
        invalid!("#{where} (#{name}): test must be a list of 1 to 20 words", source)
      end
      test.each do |word|
        invalid!("#{where} (#{name}): every test word must be text without control characters, at most 200 characters", source) unless valid_test_word?(word)
      end
      test_seconds = item.key?('test_seconds') ? item['test_seconds'] : 15
      invalid!("#{where} (#{name}): test_seconds must be a whole number from 1 to 120", source) unless valid_test_seconds?(test_seconds)
      entry = { 'name' => name, 'version' => version, 'kind' => kind }
      entry['url'] = url if state == 'active' || item.key?('url')
      entry['sha256'] = sha256 if state == 'active' || item.key?('sha256')
      entry['program'] = program
      entry['strip'] = strip
      entry['test'] = test.map { |word| word.dup }
      entry['test_seconds'] = test_seconds
      entry['state'] = state
      entry
    end

    def self.validate_entries(list, source)
      invalid!('tools must be a list', source) unless list.is_a?(Array)
      invalid!("the list has more than #{MAX_TOOLS} tools", source) if list.length > MAX_TOOLS
      seen = {}
      out = []
      list.each_with_index do |item, index|
        entry = validate_entry(item, index, source)
        name = entry['name']
        invalid!("a second entry uses the name #{name}", source) if seen[name]
        seen[name] = true
        out << entry
      end
      out
    end

    def self.validate_list(doc, source: 'tools.yml')
      invalid!('the document must be a map', source) unless doc.is_a?(Hash)
      check_map_keys!(doc, LIST_FIELDS, source, 'the list')
      invalid!('format must be 1', source) unless doc.key?('format') && doc['format'].is_a?(Integer) && doc['format'] == 1
      invalid!('tools must be given as a list', source) unless doc.key?('tools')
      tools = validate_entries(doc['tools'], source)
      wish_size = JSON.generate({ 'format' => 1, 'commit' => '0' * 70, 'tools' => tools }).bytesize + 1
      invalid!("the list is too large for the #{MAX_WISH / 1024} KB wish", source) if wish_size > MAX_WISH
      { 'format' => 1, 'tools' => tools }
    end

    def self.parse_map_bytes(bytes, max_bytes, source, action, what)
      unless bytes.is_a?(String) && bytes.bytesize <= max_bytes
        invalid!("#{what} is too large or not readable", source, action)
      end
      raw = bytes.dup.force_encoding('UTF-8')
      invalid!("#{what} is not valid UTF-8", source, action) unless raw.valid_encoding?
      doc = begin
        Files.strict_json(raw)
      rescue JSON::ParserError, EncodingError => e
        if e.message.start_with?('duplicate field ')
          invalid!("#{what} repeats the field #{safe_name(e.message.sub(/\Aduplicate field /, ''))}", source, action)
        end
        invalid!("#{what} is not valid JSON", source, action)
      end
      invalid!("#{what} must be a map", source, action) unless doc.is_a?(Hash)
      doc
    end

    def self.parse_wish_bytes(bytes, max_bytes: MAX_WISH, source: 'wish')
      action = 'check the wish folder and run ug-sync'
      doc = parse_map_bytes(bytes, max_bytes, source, action, 'the wish')
      check_map_keys!(doc, WISH_FIELDS, source, 'the wish')
      unless doc.key?('format') && doc['format'].is_a?(Integer) && doc['format'] == 1
        invalid!('format must be 1', source, action)
      end
      commit = doc['commit']
      unless string_field?(commit) && COMMIT_RE.match?(commit)
        invalid!('commit must be 40 or 64 lowercase hex digits, or a local snapshot', source, action)
      end
      invalid!('tools must be given as a list', source, action) unless doc.key?('tools')
      tools = validate_entries(doc['tools'], source)
      { 'format' => 1, 'commit' => commit, 'tools' => tools }
    end

    def self.wish_commit(bytes)
      doc = JSON.parse(bytes)
      commit = doc.is_a?(Hash) ? doc['commit'] : nil
      string_field?(commit) && COMMIT_RE.match?(commit) ? commit : ''
    rescue JSON::ParserError, EncodingError, TypeError
      ''
    end

    def self.validate_result_tool(item, index)
      where = "result tool #{index + 1}"
      invalid!("#{where} must be a map", 'result') unless item.is_a?(Hash)
      check_map_keys!(item, RESULT_TOOL_ALLOWED_FIELDS, 'result', where)
      RESULT_TOOL_FIELDS.each do |key|
        invalid!("#{where}: #{key} must be given", 'result') unless item.key?(key)
      end
      name = item['name']
      invalid!("#{where}: name is not valid", 'result') unless valid_name?(name)
      version = item['version']
      invalid!("#{where}: version is not valid", 'result') unless string_field?(version) && VERSION_RE.match?(version)
      code = item['exit']
      invalid!("#{where}: exit must be a whole number from 0 to 255", 'result') unless code.is_a?(Integer) && code >= 0 && code <= 255
      text = item['text']
      invalid!("#{where}: text must be printable ASCII, at most 300 characters", 'result') unless valid_text?(text)
      entry = { 'name' => name, 'version' => version, 'exit' => code, 'text' => text }
      RESULT_TOOL_OPTIONAL_FIELDS.each do |key|
        next unless item.key?(key)
        invalid!("#{where}: #{key} is only allowed on a failed entry", 'result') if code == 0
        value = item[key]
        unless failure_field_valid?(key, value)
          invalid!("#{where}: #{key} must #{FAILURE_FIELD_TEXT.fetch(key)}", 'result')
        end
        entry[key] = value
      end
      entry
    end

    def self.parse_result_bytes(bytes, max_bytes: MAX_RESULT)
      action = 'check the tool service and run ug-sync again'
      doc = parse_map_bytes(bytes, max_bytes, 'result', action, 'the result')
      check_map_keys!(doc, RESULT_FIELDS, 'result', 'the result')
      unless doc.key?('format') && doc['format'].is_a?(Integer) && doc['format'] == 1
        invalid!('format must be 1', 'result', action)
      end
      state = doc['state']
      invalid!('state must be working, done or refused', 'result', action) unless state.is_a?(String) && STATES.include?(state)
      commit = doc['commit']
      valid_commit = string_field?(commit) && COMMIT_RE.match?(commit)
      valid_commit = true if state == 'refused' && commit == '-'
      invalid!('commit must be 40 or 64 lowercase hex digits, a local snapshot, or the refused marker', 'result', action) unless valid_commit
      at = doc['at']
      invalid!('at must be a UTC timestamp', 'result', action) unless valid_utc_time?(at)
      raw_tools = doc.key?('tools') ? doc['tools'] : nil
      invalid!('tools must be a list', 'result', action) unless raw_tools.is_a?(Array)
      invalid!("tools has more than #{MAX_TOOLS} entries", 'result', action) if raw_tools.length > MAX_TOOLS
      seen = {}
      tools = raw_tools.each_with_index.map do |item, index|
        entry = validate_result_tool(item, index)
        invalid!("a second result entry uses the name #{entry['name']}", 'result', action) if seen[entry['name']]
        seen[entry['name']] = true
        entry
      end
      if state == 'refused'
        invalid!('a refused result must have an empty tools list', 'result', action) unless tools.empty?
        unless valid_text?(doc['text']) && !doc['text'].empty?
          invalid!('a refused result must carry a printable reason of at most 300 characters', 'result', action)
        end
      else
        invalid!('only a refused result may carry a top-level text', 'result', action) if doc.key?('text')
        invalid!('a working or done result must not use the refused commit marker', 'result', action) if commit == '-'
      end
      out = { 'format' => 1, 'commit' => commit, 'at' => at, 'state' => state, 'tools' => tools }
      out['text'] = doc['text'] if state == 'refused'
      out
    end

    def self.recovery_gate(root, tool_name, version, uid: Process.uid, state: 'active')
      path = File.join(root, 'recovery', 'state.json')
      damaged = [75, 'recovery state is damaged; resolve the recovery state']
      st = begin
        Files.lstat(path)
      rescue SystemCallError
        return damaged
      end
      return nil unless st
      raw = nil
      if st.file? && st.size <= MAX_RECOVERY_STATE && (st.mode & 0o022) == 0 && st.uid == uid
        raw = Files.read(path, MAX_RECOVERY_STATE, uid: uid)
      end
      return damaged unless raw
      text = raw.dup.force_encoding(Encoding::UTF_8)
      return damaged unless text.valid_encoding?
      doc = begin
        Files.strict_json(text)
      rescue JSON::ParserError, EncodingError
        return damaged
      end
      unless doc.is_a?(Hash) && doc['format'].is_a?(Integer) && doc['format'] == 1 && doc['tools'].is_a?(Hash)
        return damaged
      end
      doc['tools'].each do |name, item|
        unless name.is_a?(String) && valid_name?(name) && item.is_a?(Hash)
          return damaged
        end
        return [75, "recovery blocked for #{name}; resolve the recovery state"] if item['blocked'].is_a?(Hash)
        return [75, "recovery cleanup pending for #{name}; finish the recovery step"] if item['cleanup'].is_a?(Hash)
        pending = item['pending']
        if pending.is_a?(Hash) && RECOVERY_PENDING_STAGES.include?(pending['stage'].to_s)
          return damaged unless valid_version?(pending['version'])
          return [75, "trial in progress for #{name}@#{pending['version']}; finish the trial decision"]
        end
        next unless name == tool_name
        held = item['held']
        if held.is_a?(Hash) && held['version'] == version
          return [2, "rejected selection held for #{name}@#{version}; resolve it explicitly"]
        end
        next unless state == 'active'
        marker = Files.lstat(tool_state_path(root, name))
        accepted = item['accepted']
        if marker && marker.file? && accepted.is_a?(Hash) && string_field?(accepted['version']) && accepted['version'] != version
          return [77,
                  "archived mismatch: reactivating #{name}@#{version} does not match the accepted session data for #{name}@#{accepted['version']}; restore the accepted version and verify",
                  { 'stage' => 'recovery', 'error' => 'archived-mismatch',
                    'action' => 'restore the accepted tool version and verify recovery before starting',
                    'retry' => 'none' }]
        end
      end
      nil
    end

    def self.read_bytes(path, max_bytes, expected_uid = nil)
      st = Files.lstat(path)
      return nil unless st
      return :invalid unless st.file? && st.size <= max_bytes && (st.mode & 0o022) == 0
      return :invalid if expected_uid && st.uid != expected_uid
      bytes = Files.read(path, max_bytes, uid: expected_uid)
      return :invalid unless bytes
      [bytes, st.mtime.utc]
    rescue SystemCallError
      :invalid
    end

    def self.read_result(root, with_time: false)
      dir_st = begin
        Files.lstat(tools_dir(root))
      rescue SystemCallError
        nil
      end
      expected = nil
      if dir_st
        return nil unless dir_st.directory? && !dir_st.symlink?
        expected = 0 if dir_st.uid == 0
      end
      read = read_bytes(result_path(root), MAX_RESULT, expected)
      return nil unless read.is_a?(Array)
      parsed = parse_result_bytes(read[0])
      with_time ? [parsed, read[1]] : parsed
    rescue UG::Error
      nil
    end

    def self.read_wish(root)
      read = read_bytes(wish_path(root), MAX_WISH)
      return nil unless read.is_a?(Array)
      [parse_wish_bytes(read[0], source: 'wish'), read[1]]
    rescue UG::Error
      nil
    end

    def self.wish_time(root)
      st = Files.lstat(wish_path(root))
      st && st.mtime.utc
    rescue SystemCallError
      nil
    end

    def self.wish_bytes(commit, tools)
      invalid!('commit must be 40 or 64 lowercase hex digits, or a local snapshot', 'wish') unless commit.is_a?(String) && COMMIT_RE.match?(commit)
      normalized = validate_list({ 'format' => 1, 'tools' => tools }, source: 'wish')
      bytes = JSON.generate({ 'format' => 1, 'commit' => commit, 'tools' => normalized['tools'] }) + "\n"
      invalid!('the wish is larger than 256 KB', 'wish') if bytes.bytesize > MAX_WISH
      bytes
    end

    def self.write_wish(root, commit, tools)
      bytes = wish_bytes(commit, tools).b
      dir = wish_dir(root)
      st = begin
        Files.lstat(dir)
      rescue SystemCallError
        raise UG::Error.new(78, 'wish-missing', 'the wish folder cannot be checked', 'run ug-setup to repair the wish folder, then run ug-sync')
      end
      raise UG::Error.new(78, 'wish-missing', 'the wish folder is missing', 'run ug-setup to create the wish folder, then run ug-sync') unless st
      real_ok = begin
        File.realpath(dir) == dir
      rescue SystemCallError
        false
      end
      unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o755 && real_ok
        raise UG::Error.new(78, 'wish-missing', 'the wish folder is not a plain owner folder with mode 755', 'run ug-setup to repair the wish folder, then run ug-sync')
      end
      path = wish_path(root)
      existing = begin
        Files.lstat(path)
      rescue SystemCallError
        raise UG::Error.new(78, 'wish-missing', 'the wish file cannot be checked', 'run ug-setup to repair the wish folder, then run ug-sync')
      end
      if existing
        unless existing.file? && !existing.symlink? && existing.uid == Process.euid && (existing.mode & 0o022) == 0 && existing.size <= MAX_WISH
          raise UG::Error.new(78, 'wish-missing', 'the wish file is not a plain owner file', 'remove or repair the wish file, then run ug-sync')
        end
        current = Files.read(path, MAX_WISH)
        raise UG::Error.new(78, 'wish-missing', 'the wish file cannot be read', 'remove or repair the wish file, then run ug-sync') unless current
        return :unchanged if current == bytes
      end
      begin
        Files.write(path, bytes, 0o644)
      rescue SystemCallError
        raise UG::Error.new(78, 'wish-missing', 'the wish file cannot be written', 'check the wish folder owner and mode, then run ug-sync')
      end
      :written
    end
  end
end
