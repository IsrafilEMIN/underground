require 'json'
require 'uri'
require_relative 'files'

module UG
  module Tools
    MAX_TOOLS = 100
    MAX_WISH = 262_144
    MAX_RESULT = 1_048_576
    RETRY_SECONDS = 900

    NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/
    CONTROL_RE = /[\x00-\x1f\x7f]/
    PRINTABLE_ASCII_RE = /\A[\x20-\x7e]*\z/
    HOST_RE = /\A(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*\z/
    IPV6_RE = /\A\[?[0-9A-Fa-f:.]+\]?\z/

    KINDS = %w[bin tar tar.gz zip bz2].freeze
    IDENTITIES = %w[version checksum].freeze
    LIFECYCLE_STATES = %w[active archived absent].freeze
    RESERVED_NAMES = %w[result.json install.log].freeze
    ENTRY_FIELDS = %w[name version kind url sha256 program strip test test_seconds state].freeze
    FAILURE_STAGES = %w[input check lock recovery download verify unpack start activate cleanup run].freeze
    RETRY_DECISIONS = %w[none next-look after-300s].freeze
    FAILURE_FIELDS = {
      'active_version' => ['be an exact version or null', ->(value) { value.nil? || valid_version?(value) }],
      'failed_at' => ['be a UTC timestamp', ->(value) { valid_utc_time?(value) }],
      'stage' => ['be a known stage', ->(value) { valid_failure_stage?(value) }],
      'error' => ['be a stable error id', ->(value) { valid_error_id?(value) }],
      'action' => ['be printable ASCII, at most 200 characters', ->(value) { valid_action?(value) }],
      'retry' => ['be a known decision', ->(value) { string_field?(value) && RETRY_DECISIONS.include?(value) }],
      'request' => ['be a 64 hex digest', ->(value) { valid_sha256?(value) }],
      'requested_at' => ['be a UTC timestamp', ->(value) { valid_utc_time?(value) }]
    }.freeze
    RESULT_TOOL_FIELDS = %w[name version exit text].freeze
    RESULT_TOOL_ALLOWED_FIELDS = (RESULT_TOOL_FIELDS + FAILURE_FIELDS.keys).freeze

    def self.tool_dir(root, name)
      File.join(root, 'tools', name)
    end

    def self.tool_current(root, name)
      File.join(root, 'tools', name, 'current')
    end

    def self.tool_state_path(root, name)
      File.join(root, 'tools', name, '.lifecycle.json')
    end

    def self.entry_state(entry)
      state = entry.is_a?(Hash) ? entry['state'] : nil
      valid_lifecycle_state?(state) ? state : 'active'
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
        invalid!("unknown field #{safe_name(key)} in #{where}", source) unless key.is_a?(String) && allowed.include?(key)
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
      string_field?(value) && VERSION_RE.match?(value) && value !~ /\A(?:latest|current)\z/i
    end

    def self.valid_commit?(value)
      string_field?(value) && COMMIT_RE.match?(value)
    end

    def self.valid_sha256?(value)
      string_field?(value) && /\A[0-9a-f]{64}\z/.match?(value)
    end

    def self.valid_kind?(value)
      string_field?(value) && KINDS.include?(value)
    end

    def self.valid_identity?(value)
      string_field?(value) && IDENTITIES.include?(value)
    end

    def self.valid_lifecycle_state?(value)
      string_field?(value) && LIFECYCLE_STATES.include?(value)
    end

    def self.strip_conflict?(value, kind)
      value == 1 && (kind == 'bin' || kind == 'bz2')
    end

    def self.test_word_error(word)
      return 'test-length' unless string_field?(word) && !word.empty? && word.length <= 200
      return 'test-control' unless control_free?(word)
      return 'test-length' if word.strip.empty?
      nil
    end

    def self.valid_test_seconds?(value)
      value.is_a?(Integer) && value.between?(1, 120)
    end

    def self.valid_failure_stage?(value)
      string_field?(value) && FAILURE_STAGES.include?(value)
    end

    def self.valid_error_id?(value)
      string_field?(value) && NAME_RE.match?(value)
    end

    def self.valid_action?(value)
      string_field?(value) && value.length.between?(1, 200) && PRINTABLE_ASCII_RE.match?(value)
    end

    def self.valid_text?(value)
      string_field?(value) && value.length <= 300 && PRINTABLE_ASCII_RE.match?(value)
    end

    def self.valid_utc_time?(value)
      return false unless string_field?(value) && value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/)
      Time.utc(*value.scan(/\d+/).map(&:to_i)).strftime('%Y-%m-%dT%H:%M:%SZ') == value
    rescue ArgumentError
      false
    end

    def self.valid_url?(url)
      return false unless string_field?(url) && url.start_with?('https://')
      return false if url.length > 2000 || url.match?(/[[:space:]\x00-\x1f\x7f]/)
      authority = url['https://'.length..-1].split(%r{[/?#]}, 2).first.to_s
      return false if authority.include?('@')
      uri = URI.parse(url)
      return false unless uri.is_a?(URI::HTTPS) && !uri.userinfo && !uri.user && !uri.password
      host = uri.host
      return false unless host.is_a?(String) && !host.empty?
      (host.include?(':') ? IPV6_RE : HOST_RE).match?(host)
    rescue URI::InvalidURIError
      false
    end

    def self.valid_program_path?(value)
      return false unless string_field?(value) && %r{\A[A-Za-z0-9._-]+(?:/[A-Za-z0-9._-]+)*\z}.match?(value)
      value.split('/', -1).none? { |part| part == '.' || part == '..' || Files.reserved?(part) }
    end

    def self.requirement(value, tools, where)
      unless control_free?(value) && !value.empty?
        yield "#{where}: requires_tool must be given as text"
      end
      name, version = value.split('@', 2)
      unless valid_name?(name) && (!version || VERSION_RE.match?(version))
        yield "#{where}: requires_tool must be name or name@version"
      end
      if version.nil?
        yield "#{where}: requires_tool without a version needs a tools.yml entry" unless tools.key?(name)
        version = tools[name]
      end
      yield "#{where}: requires_tool version is not exact" unless valid_version?(version)
      [name, version]
    end

    def self.install_check(args)
      name, version, url, sha256, kind, strip, program, seconds, identity, given, *words = args
      return 'name' unless string_field?(name) && NAME_RE.match?(name)
      return 'reserved-name' if RESERVED_NAMES.include?(name)
      checks = [
        ['version', valid_version?(version)], ['url', valid_url?(url)], ['sha256', valid_sha256?(sha256)],
        ['kind', valid_kind?(kind)],
        ['strip', string_field?(strip) && %w[0 1].include?(strip) && !strip_conflict?(strip.to_i, kind)],
        ['program', valid_program_path?(program)],
        ['seconds', string_field?(seconds) && seconds.match?(/\A[1-9][0-9]*\z/) && valid_test_seconds?(Integer(seconds, 10))],
        ['identity', valid_identity?(identity)]
      ]
      bad = checks.find { |_, ok| !ok }
      return bad[0] if bad
      return 'ok' unless given == '1'
      return 'test-count' if words.length < 1 || words.length > 20
      words.each do |word|
        problem = test_word_error(word)
        return problem if problem
      end
      'ok'
    end

    class UnavailableRelease < UG::Error
    end

    def self.release_unsafe!(text, id = 'tools-unsafe',
                             action = 'restore the protected tool release or reinstall the selected version')
      raise UnavailableRelease.new(77, id, text, action)
    end

    def self.release_lstat(path, id)
      Files.lstat(path)
    rescue SystemCallError
      release_unsafe!('the tool release path cannot be read', id)
    end

    def self.check_release_dir!(st, what, id)
      unless st.directory? && !st.symlink? && Files.protected_entry?(st, 0)
        release_unsafe!("#{what} is not a plain protected folder", id)
      end
      release_unsafe!("#{what} is writable by group or others", id) if (st.mode & 0o022) != 0
      st
    end

    def self.protected_release_metadata?(entry, st)
      version = entry[/\A\.(?:manifest|test)-(.+)\z/, 1]
      return false unless valid_version?(version)
      st.file? && !st.symlink? && st.nlink == 1 && Files.protected_entry?(st) && (st.mode & 0o311).zero?
    end

    # ug-install-tool makes this link beside current and renames it over current; a reader can see both.
    def self.installer_switch_link?(tool_dir, entry, st)
      return false unless st.symlink? && entry.match?(/\A\.current\.\d+\z/)
      return false unless st.uid.zero? || st.uid == Process.euid
      valid_version?(File.readlink(File.join(tool_dir, entry)))
    rescue SystemCallError
      false
    end

    def self.check_mixed_layout!(tool_dir, name, id = 'tools-unsafe')
      entries = Dir.children(tool_dir).sort
      flat = entries.any? do |entry|
        next false if entry == 'current' || entry == '.lifecycle.json'
        st = release_lstat(File.join(tool_dir, entry), id)
        next false unless st
        next false if protected_release_metadata?(entry, st)
        next false if installer_switch_link?(tool_dir, entry, st)
        st.file? || st.symlink? || %w[bin lib share].include?(entry)
      end
      if entries.include?('current') && flat
        raise UG::Error.new(77, id, "mixed layout: tool #{name} has both flat and versioned release markers",
                            'remove the flat release files and reinstall the tool')
      end
      true
    rescue SystemCallError
      true
    end

    def self.inspect_installed_release(root, name, id: 'tools-unsafe')
      return { 'status' => 'missing' } unless root.is_a?(String) && root.start_with?('/') && valid_name?(name)
      tool_dir = File.join(root, 'tools', name)
      [[root, 'the tool installation root'], [File.dirname(tool_dir), 'the tool store'],
       [tool_dir, 'the tool folder']].each do |path, what|
        st = release_lstat(path, id)
        return { 'status' => 'missing' } if st.nil?
        check_release_dir!(st, what, id)
      end
      check_mixed_layout!(tool_dir, name, id)
      current = File.join(tool_dir, 'current')
      curr_st = release_lstat(current, id)
      return { 'status' => 'missing' } if curr_st.nil?
      release_unsafe!('an installed tool current path is not a link', id) unless curr_st.symlink?
      target = File.readlink(current) rescue release_unsafe!('an installed tool current link cannot be read', id)
      release_unsafe!('a tool current link does not point to a version folder', id) unless valid_version?(target)
      vdir = File.join(tool_dir, target)
      vst = release_lstat(vdir, id)
      release_unsafe!('an installed tool current link is broken', id) if vst.nil?
      check_release_dir!(vst, 'an installed tool path', id)
      real_tool = File.realpath(tool_dir) rescue release_unsafe!('the tool folder cannot be resolved', id)
      real_v = File.realpath(vdir) rescue release_unsafe!('the tool release cannot be resolved', id)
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
        unless index == parts.length - 1
          check_release_dir!(st, 'the validator program parent', id)
          next
        end
        unless st.file? && st.nlink == 1 && Files.protected_entry?(st)
          release_unsafe!('the validator program is not a plain protected file', id)
        end
        return nil unless (st.mode & 0o111) != 0
      end
      path
    end

    def self.validate_entry(item, index, source)
      where = "item #{index + 1}"
      invalid!("#{where} must be a map", source) unless item.is_a?(Hash)
      identity = item.fetch('identity', 'version')
      # identity is a known field validated below, separate from ENTRY_FIELDS.
      item = item.reject { |key, _| key == 'identity' }
      check_map_keys!(item, ENTRY_FIELDS, source, where)
      name = item['name']
      invalid!("#{where}: name must be a lowercase name, not a reserved store name", source) unless valid_name?(name)
      context = "#{where} (#{name})"
      invalid!("#{where}: version must be given", source) unless item.key?('version')
      version = item['version']
      invalid!("#{context}: version must be exact text, not latest or current", source) unless valid_version?(version)
      state = item.fetch('state', 'active')
      invalid!("#{context}: state must be active, archived or absent", source) unless valid_lifecycle_state?(state)
      kind = item.fetch('kind', 'bin')
      invalid!("#{context}: kind must be one of #{KINDS.join(', ')}", source) unless valid_kind?(kind)
      entry = { 'name' => name, 'version' => version, 'kind' => kind }
      [['url', 'url must be https:// with a host, no credentials or spaces, and at most 2000 characters'],
       ['sha256', 'sha256 must be 64 lowercase hex digits']].each do |key, why|
        next unless state == 'active' || item.key?(key)
        valid = key == 'url' ? valid_url?(item[key]) : valid_sha256?(item[key])
        invalid!("#{context}: #{why}", source) unless valid
        entry[key] = item[key]
      end
      program = item.fetch('program', name)
      unless valid_program_path?(program)
        invalid!("#{context}: program must be a plain relative path without . or .. or reserved parts", source)
      end
      strip = item.fetch('strip', 0)
      invalid!("#{context}: strip must be 0 or 1", source) unless strip.is_a?(Integer) && (strip == 0 || strip == 1)
      invalid!("#{context}: strip cannot be 1 with bz2", source) if strip_conflict?(strip, kind) && kind == 'bz2'
      invalid!("#{context}: strip cannot be 1 with bin", source) if strip_conflict?(strip, kind)
      test = item.fetch('test', ['--version'])
      unless test.is_a?(Array) && test.length.between?(1, 20)
        invalid!("#{context}: test must be a list of 1 to 20 words", source)
      end
      test.each do |word|
        unless test_word_error(word).nil?
          invalid!("#{context}: every test word must be text without control characters, at most 200 characters", source)
        end
      end
      test_seconds = item.fetch('test_seconds', 15)
      unless valid_test_seconds?(test_seconds)
        invalid!("#{context}: test_seconds must be a whole number from 1 to 120", source)
      end
      invalid!("#{context}: identity must be version or checksum", source) unless valid_identity?(identity)
      entry.merge!('program' => program, 'strip' => strip, 'test' => test.map(&:dup),
                   'test_seconds' => test_seconds)
      entry['identity'] = identity unless identity == 'version'
      entry['state'] = state
      entry
    end

    def self.validate_entries(list, source)
      invalid!('tools must be a list', source) unless list.is_a?(Array)
      invalid!("the list has more than #{MAX_TOOLS} tools", source) if list.length > MAX_TOOLS
      seen = {}
      list.each_with_index.map do |item, index|
        entry = validate_entry(item, index, source)
        name = entry['name']
        invalid!("a second entry uses the name #{name}", source) if seen[name]
        seen[name] = true
        entry
      end
    end

    def self.validate_list(doc, source: 'tools.yml')
      invalid!('the document must be a map', source) unless doc.is_a?(Hash)
      check_map_keys!(doc, %w[format tools], source, 'the list')
      invalid!('format must be 1', source) unless doc['format'].is_a?(Integer) && doc['format'] == 1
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
      check_map_keys!(doc, %w[format commit tools], source, 'the wish')
      invalid!('format must be 1', source, action) unless doc['format'].is_a?(Integer) && doc['format'] == 1
      commit = doc['commit']
      unless valid_commit?(commit)
        invalid!('commit must be 40 or 64 lowercase hex digits, or a local snapshot', source, action)
      end
      invalid!('tools must be given as a list', source, action) unless doc.key?('tools')
      { 'format' => 1, 'commit' => commit, 'tools' => validate_entries(doc['tools'], source) }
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
      name, version, code, text = item.values_at('name', 'version', 'exit', 'text')
      invalid!("#{where}: name is not valid", 'result') unless valid_name?(name)
      invalid!("#{where}: version is not valid", 'result') unless string_field?(version) && VERSION_RE.match?(version)
      unless code.is_a?(Integer) && code.between?(0, 255)
        invalid!("#{where}: exit must be a whole number from 0 to 255", 'result')
      end
      invalid!("#{where}: text must be printable ASCII, at most 300 characters", 'result') unless valid_text?(text)
      entry = { 'name' => name, 'version' => version, 'exit' => code, 'text' => text }
      (FAILURE_FIELDS.keys & item.keys).each do |key|
        invalid!("#{where}: #{key} is only allowed on a failed entry", 'result') if code == 0
        unless FAILURE_FIELDS[key][1].call(item[key])
          invalid!("#{where}: #{key} must #{FAILURE_FIELDS[key][0]}", 'result')
        end
        entry[key] = item[key]
      end
      entry
    end

    def self.parse_result_bytes(bytes, max_bytes: MAX_RESULT)
      action = 'check the tool service and run ug-sync again'
      doc = parse_map_bytes(bytes, max_bytes, 'result', action, 'the result')
      check_map_keys!(doc, %w[format commit at state tools text], 'result', 'the result')
      invalid!('format must be 1', 'result', action) unless doc['format'].is_a?(Integer) && doc['format'] == 1
      state = doc['state']
      invalid!('state must be working, done or refused', 'result', action) unless %w[working done refused].include?(state)
      commit = doc['commit']
      valid = valid_commit?(commit) || (state == 'refused' && commit == '-')
      unless valid
        invalid!('commit must be 40 or 64 lowercase hex digits, a local snapshot, or the refused marker', 'result', action)
      end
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
      read = read_bytes(path, MAX_RESULT, uid)
      return nil if read.nil?
      return damaged unless read.is_a?(Array)
      text = read[0].dup.force_encoding(Encoding::UTF_8)
      doc = text.valid_encoding? ? (Files.strict_json(text) rescue nil) : nil
      unless doc.is_a?(Hash) && doc['format'].is_a?(Integer) && doc['format'] == 1 && doc['tools'].is_a?(Hash)
        return damaged
      end
      doc['tools'].each do |name, item|
        return damaged unless name.is_a?(String) && valid_name?(name) && item.is_a?(Hash)
        return [75, "recovery blocked for #{name}; resolve the recovery state"] if item['blocked'].is_a?(Hash)
        return [75, "recovery cleanup pending for #{name}; finish the recovery step"] if item['cleanup'].is_a?(Hash)
        pending = item['pending']
        pending_stages = %w[prepared preparing protecting protected trying trial reverting]
        if pending.is_a?(Hash) && pending_stages.include?(pending['stage'].to_s)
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
        next unless marker && marker.file? && accepted.is_a?(Hash) &&
                    string_field?(accepted['version']) && accepted['version'] != version
        message = "archived mismatch: reactivating #{name}@#{version} does not match the accepted " \
                  "session data for #{name}@#{accepted['version']}; restore the accepted version and verify"
        return [77, message,
                { 'stage' => 'recovery', 'error' => 'archived-mismatch',
                  'action' => 'restore the accepted tool version and verify recovery before starting',
                  'retry' => 'none' }]
      end
      nil
    end

    def self.read_bytes(path, max_bytes, expected_uid = nil)
      st = Files.lstat(path)
      return nil unless st
      valid = st.file? && st.size <= max_bytes && (st.mode & 0o022) == 0
      return :invalid unless valid && (expected_uid.nil? || st.uid == expected_uid)
      bytes = Files.read(path, max_bytes, uid: expected_uid, before: st)
      bytes ? [bytes, st.mtime.utc] : :invalid
    rescue SystemCallError
      :invalid
    end

    def self.read_result(root, with_time: false)
      dir_st = Files.lstat(File.join(root, 'tools')) rescue nil
      return nil if dir_st && (!dir_st.directory? || dir_st.symlink?)
      read = read_bytes(File.join(root, 'tools', 'result.json'), MAX_RESULT, dir_st && dir_st.uid == 0 ? 0 : nil)
      return nil unless read.is_a?(Array)
      parsed = parse_result_bytes(read[0])
      with_time ? [parsed, read[1]] : parsed
    rescue UG::Error
      nil
    end

    def self.read_wish(root)
      read = read_bytes(File.join(root, 'wish', 'tools.json'), MAX_WISH)
      return nil unless read.is_a?(Array)
      [parse_wish_bytes(read[0], source: 'wish'), read[1]]
    rescue UG::Error
      nil
    end

    def self.wish_time(root)
      st = Files.lstat(File.join(root, 'wish', 'tools.json'))
      st && st.mtime.utc
    rescue SystemCallError
      nil
    end

    def self.wish_bytes(commit, tools)
      unless valid_commit?(commit)
        invalid!('commit must be 40 or 64 lowercase hex digits, or a local snapshot', 'wish')
      end
      normalized = validate_list({ 'format' => 1, 'tools' => tools }, source: 'wish')
      bytes = JSON.generate({ 'format' => 1, 'commit' => commit, 'tools' => normalized['tools'] }) + "\n"
      invalid!('the wish is larger than 256 KB', 'wish') if bytes.bytesize > MAX_WISH
      bytes
    end

    def self.wish_error!(text, action = 'run ug-setup to repair the wish folder, then run ug-sync')
      raise UG::Error.new(78, 'wish-missing', text, action)
    end

    def self.write_wish(root, commit, tools)
      bytes = wish_bytes(commit, tools).b
      dir = File.join(root, 'wish')
      st = Files.lstat(dir) rescue wish_error!('the wish folder cannot be checked')
      wish_error!('the wish folder is missing', 'run ug-setup to create the wish folder, then run ug-sync') unless st
      real_ok = (File.realpath(dir) == dir) rescue false
      valid = st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o755 && real_ok
      wish_error!('the wish folder is not a plain owner folder with mode 755') unless valid
      path = File.join(dir, 'tools.json')
      existing = Files.lstat(path) rescue wish_error!('the wish file cannot be checked')
      if existing
        valid = existing.file? && !existing.symlink? && existing.uid == Process.euid
        valid &&= (existing.mode & 0o022) == 0 && existing.size <= MAX_WISH
        unless valid
          wish_error!('the wish file is not a plain owner file', 'remove or repair the wish file, then run ug-sync')
        end
        current = Files.read(path, MAX_WISH)
        wish_error!('the wish file cannot be read', 'remove or repair the wish file, then run ug-sync') unless current
        return :unchanged if current == bytes
      end
      begin
        Files.write(path, bytes, 0o644)
      rescue SystemCallError
        wish_error!('the wish file cannot be written', 'check the wish folder owner and mode, then run ug-sync')
      end
      :written
    end
  end
end
