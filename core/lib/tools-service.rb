#!/usr/bin/ruby
require 'json'
require 'digest'
require 'etc'
require 'time'
require 'rbconfig'
require_relative 'paths'
require_relative 'result'
require_relative 'schema'
require_relative 'tools'

module UG
  class ToolsService
    PROGRAM = 'ug-tools'
    MAX_WISH = 262_144
    MAX_STATE = 1_048_576
    MAX_ERR = 1_048_576
    DARWIN = RbConfig::CONFIG['host_os'].to_s.include?('darwin')
    DETAIL_PREFIX = 'ug-install-tool-detail: '.freeze
    STATE_SCHEMA = {
      'format' => { required: true, type: 'integer', value: 1 },
      'tools' => { required: true, type: 'array' }
    }.freeze

    def self.stop(code_name, detail)
      UG::Result.stop(PROGRAM, code_name, detail)
    end

    def self.usage
      stop('usage', 'usage: ug-tools --root DIR')
    end

    def initialize(root:, stage_user:, now:, root_mode:)
      @root = root
      @stage_user = stage_user
      @now = now
      @root_mode = root_mode
      @wish_dir = File.join(@root, 'wish')
      @tools_dir = File.join(@root, 'tools')
      @result_file = File.join(@tools_dir, 'result.json')
      @state_file = File.join(@tools_dir, '.tools-state.json')
      @lock_file = File.join(@tools_dir, '.tools.lock')
      @installer = File.join(@root, 'bin', 'ug-install-tool')
      @temps = []
    end

    def stop(code_name, detail)
      self.class.stop(code_name, detail)
    end

    def check_root_paths_root_mode!
      stop('unsafe', 'the root must be an absolute path without a link or trailing slash') unless Paths.plain_absolute?(@root)
      stop('unsafe', "#{@root} must be an existing folder with no link in its path") unless Paths.real_path(@root) == @root
      folder = @root
      top = true
      loop do
        check_root_folder!(folder, top)
        break if folder == '/'
        folder = File.dirname(folder)
        top = false
      end
      %w[bin lib tools].each do |leaf|
        check_root_folder!(File.join(@root, leaf), true, real: true)
      end
      tools = File.join(@root, 'tools')
      tst = Files.lstat(tools)
      unless ((tst.mode & 0o7777) & 0o005) == 0o005
        stop('settings', "other users cannot open #{tools}; give it mode 755")
      end
      code_files = [
        File.join(@root, 'bin', 'ug-install-tool'),
        File.join(@root, 'bin', 'ug-tools'),
        File.join(@root, 'lib', 'tools-service.rb'),
        File.join(@root, 'lib', 'tools.rb'),
        File.join(@root, 'lib', 'files.rb'),
        File.join(@root, 'lib', 'paths.rb'),
        File.join(@root, 'lib', 'snapshot.rb'),
        File.join(@root, 'lib', 'sync.rb'),
        File.join(@root, 'lib', 'schema.rb'),
        File.join(@root, 'lib', 'process.rb'),
        File.join(@root, 'lib', 'result.rb'),
        File.join(@root, 'lib', 'events.rb'),
        File.join(@root, 'lib', 'install-tool.bash'),
        File.join(@root, 'lib', 'base.bash'),
        File.join(@root, 'lib', 'exit-codes')
      ]
      code_files.each do |path|
        st = Files.lstat(path)
        stop('unsafe', "#{path} must be a plain file") unless st && st.file?
        stop('unsafe', "#{path} must belong to root") unless st.uid == 0
        stop('unsafe', "#{path} must not be writable by group or others") if ((st.mode & 0o7777) & 0o022) != 0
        stop('unsafe', "#{path} has an access list that gives extra rights") if Files.acl_allows?(path)
      end
    end

    def check_root_folder!(path, top, real: false)
      st = Files.lstat(path)
      stop('unsafe', "#{path} must be an existing folder") unless st && st.directory? && !st.symlink?
      stop('unsafe', "#{path} must have no link in its path") if real && Paths.real_path(path) != path
      stop('unsafe', "#{path} must belong to root") unless st.uid == 0
      if (st.mode & 0o022) != 0 && (top || (st.mode & 0o1000) == 0)
        stop('unsafe', "#{path} must be writable by root only")
      end
      stop('unsafe', "#{path} has an access list that gives extra rights") if Files.acl_allows?(path)
    end

    def check_root_paths_test_mode!
      [@root, @tools_dir].each do |path|
        st = Files.lstat(path)
        stop('unsafe', "#{path} must be an existing folder") unless st && st.directory? && st.uid == Process.uid
        stop('unsafe', "#{path} must not be writable by group or others") if ((st.mode & 0o7777) & 0o022) != 0
      end
      ist = Files.lstat(@installer)
      stop('unsafe', "#{@installer} must be an executable plain file") unless ist && ist.file? && ist.uid == Process.uid && File.executable?(@installer)
      stop('unsafe', "#{@installer} must not be writable by group or others") if ((ist.mode & 0o7777) & 0o022) != 0
    end

    def load_account_owner!
      owner_dir = File.join(@root, 'owner')
      ost = Files.lstat(owner_dir)
      stop('settings', "#{owner_dir} is missing; run ug-setup") unless ost
      stop('unsafe', "#{owner_dir} must be a plain folder") unless ost.directory?
      stop('unsafe', "#{owner_dir} must have no link in its path") unless Paths.real_path(owner_dir) == owner_dir
      stop('unsafe', "#{owner_dir} must have mode 700") unless (ost.mode & 0o7777) == 0o700
      stop('unsafe', "#{owner_dir} has an access list that gives extra rights") if Files.acl_allows?(owner_dir)
      uid = ost.uid
      stop('unsafe', "#{owner_dir} must belong to the owner of the Mac") if uid == 0
      pw = begin
        Etc.getpwuid(uid)
      rescue ArgumentError
        nil
      end
      stop('settings', "#{owner_dir} belongs to a user that does not exist") unless pw
      stage_pw = begin
        Etc.getpwnam('_ugstage')
      rescue ArgumentError
        nil
      end
      if pw.name == 'root' || pw.name == '_ugstage' || pw.uid == 0 || (stage_pw && pw.uid == stage_pw.uid)
        stop('unsafe', "#{owner_dir} must belong to the owner of the Mac")
      end
      home = Files.lstat(pw.dir)
      stop('unsafe', "#{owner_dir} does not belong to a regular account") unless home && home.directory? && home.uid == pw.uid
      record = File.join(@root, 'record')
      rst = Files.lstat(record)
      if rst && rst.file? && rst.uid == 0 && ((rst.mode & 0o7777) & 0o022) == 0 && rst.size <= 65_536
        text = Files.read(record, 65_536, uid: 0) || ''
        text.each_line do |line|
          parts = line.split
          if (parts[0] == 'user' || parts[0] == 'stageuser') && parts[2] == uid.to_s
            stop('unsafe', "#{owner_dir} must belong to the owner of the Mac")
          end
        end
      end
      uid
    end

    def acquire_lock!
      Files.lock(@lock_file, repair: true) || exit(0)
    rescue Files::Unsafe => e
      stop('unsafe', "#{@lock_file} #{e.message}")
    rescue SystemCallError => e
      stop('failed', "cannot open #{@lock_file}: #{e.message}")
    end

    def cleanup_stale!
      ['.wish.*', '.err.*', '.*.tmp.*'].each do |pat|
        Dir.glob(File.join(@tools_dir, pat)).each do |path|
          begin
            st = Files.lstat(path)
            File.unlink(path) if st && !st.directory?
          rescue SystemCallError
            nil
          end
        end
      end
    end

    def temp_file(prefix)
      path = nil
      loop do
        path = File.join(@tools_dir, "#{prefix}#{format('%06d', rand(1_000_000))}")
        begin
          f = File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600)
          f.close
          return path
        rescue Errno::EEXIST
          next
        end
      end
    end

    def at_time(now)
      Time.at(now).utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def clean_reason(raw)
      bytes = raw.to_s.b.bytes.map { |b| (b >= 0x20 && b <= 0x7e) ? b : 0x20 }.pack('C*')
      bytes.force_encoding(Encoding::UTF_8).strip[0, 300].to_s
    end

    def printable_text(raw)
      bytes = raw.to_s.b.bytes.select { |b| b >= 0x20 && b <= 0x7e }.pack('C*')
      bytes.force_encoding(Encoding::UTF_8)[0, 300].to_s.strip[0, 300]
    end

    def parse_installer_detail(raw)
      detail = nil
      raw.to_s.each_line do |line|
        next unless line.start_with?(DETAIL_PREFIX)
        doc = begin
          JSON.parse(line[DETAIL_PREFIX.size, line.length])
        rescue JSON::ParserError, TypeError
          nil
        end
        detail = doc if doc.is_a?(Hash)
      end
      detail
    end

    def failure_fallback(code, gate)
      retry_value = if code == 69
                      'after-300s'
                    elsif code == 75 || ((code == 2 || code == 77) && gate)
                      'next-look'
                    else
                      'none'
                    end
      if gate
        if code == 2
          return ['recovery', 'selection-held', 'resolve the held selection with ug-recover', retry_value]
        end
        return ['recovery', 'recovery-blocked', 'resolve the recovery state before installing', retry_value]
      end
      case code
      when 69 then ['download', 'download-unreachable', 'check the network and address, then retry', retry_value]
      when 75 then ['lock', 'busy', 'try again later', retry_value]
      when 2 then ['run', 'refused', 'read the reason; do not blindly retry', retry_value]
      when 77 then ['run', 'unsafe', 'fix what the message names; nothing was changed', retry_value]
      when 78 then ['run', 'settings', 'correct the named setting', retry_value]
      when 124 then ['start', 'timeout', 'read the log, then retry', retry_value]
      when 1 then ['run', 'failed', 'read the failure and fix it', retry_value]
      else ['run', "exit-#{code}", 'read the failure and fix it', retry_value]
      end
    end

    def failure_meta(detail, code, gate)
      fallback = failure_fallback(code, gate)
      doc = detail.is_a?(Hash) ? detail : {}
      stage = doc['stage']
      stage = fallback[0] unless UG::Tools.valid_failure_stage?(stage)
      error = doc['error']
      error = fallback[1] unless UG::Tools.valid_error_id?(error)
      action = doc['action']
      action = fallback[2] unless UG::Tools.valid_action?(action)
      [stage, error, action, fallback[3]]
    end

    def parse_state
      raw = Files.read(@state_file, MAX_STATE)
      return nil unless raw
      doc = begin
        UG::Schema.check(UG::Schema.parse_json(raw), STATE_SCHEMA, allow_extra: true)
      rescue UG::Schema::Invalid
        return nil
      end
      doc['tools'] = doc['tools'].select do |t|
        t.is_a?(Hash) && t['name'].is_a?(String) && t['version'].is_a?(String) &&
          t['exit'].is_a?(Integer) && t['exit'].between?(0, 255)
      end
      doc['state'] = doc['state'].to_s
      doc['text'] = doc['text'].to_s
      doc
    end

    def load_state(key, commit)
      doc = parse_state
      return nil unless doc && doc['wish'] == key && doc['commit'] == commit
      doc
    end

    def tool_digest(tool)
      Digest::SHA256.hexdigest(JSON.generate(tool))
    end

    def state_text(key, commit, at, state, text, tools)
      JSON.generate(
        'format' => 1, 'wish' => key, 'commit' => commit, 'at' => at,
        'state' => state, 'text' => text, 'tools' => tools
      ) + "\n"
    end

    def protected_directory?(stat, path)
      stat.directory? && stat.uid == Process.uid && (stat.mode & 0o022).zero? &&
        !(@root_mode && Files.acl_allows?(path))
    end

    # A missing selection is different from one we cannot safely identify.
    def active_version(name)
      dir = File.join(@tools_dir, name)
      folder = Files.lstat(dir)
      return nil unless folder
      return :unknown unless protected_directory?(folder, dir)
      path = UG::Tools.tool_current(@root, name)
      link = Files.lstat(path)
      return nil unless link
      return :unknown unless link.symlink? && link.uid == Process.uid
      version = File.readlink(path).b
      return :unknown unless UG::Tools.valid_version?(version)
      release = File.join(dir, version)
      target = Files.lstat(release)
      return :unknown unless target && protected_directory?(target, release)
      version
    rescue SystemCallError
      :unknown
    end

    def result_tools(state_tools, wish_tools)
      wish_tools.map do |w|
        t = state_tools.find { |e| e['name'] == w['name'] && e['version'] == w['version'] }
        t && t.slice(*UG::Tools::RESULT_TOOL_ALLOWED_FIELDS)
      end.compact
    end

    def result_text(commit, at, state, text, state_tools, wish_tools)
      result = { 'format' => 1, 'commit' => commit, 'at' => at, 'state' => state }
      result['text'] = text if state == 'refused'
      result['tools'] = state == 'refused' ? [] : result_tools(state_tools, wish_tools)
      JSON.generate(result) + "\n"
    end

    def publish_result(result)
      Files.write(@result_file, result, 0o644)
    rescue SystemCallError => e
      stop('failed', "cannot publish tool result (#{e.class}); check result.json and retry ug-tools")
    end

    # Commit retry deadlines before publishing. On restart the public copy can
    # be rebuilt from private state without running the installer again.
    def commit_result(state_doc, result)
      Files.write(@state_file, state_doc, 0o600)
      publish_result(result)
    end

    def repair_result(state, tools)
      expected = result_text(state['commit'], state['at'], state['state'], state['text'], state['tools'], tools)
      publish_result(expected) unless Files.read(@result_file, MAX_STATE) == expected
    end

    def refuse(commit, reason)
      at = at_time(@now)
      result_commit = commit.to_s.empty? ? '-' : commit
      text = clean_reason(reason)
      text = 'the wish was refused' if text.empty?
      key = "refused:#{Digest::SHA256.hexdigest(text)}"
      state = load_state(key, result_commit)
      return repair_result(state, []) if state && state['state'] == 'refused'
      result = result_text(result_commit, at, 'refused', text, [], [])
      state_doc = state_text(key, result_commit, at, 'refused', text, [])
      commit_result(state_doc, result)
      warn "#{PROGRAM}: refused: #{text}"
    end

    def seed(key, commit)
      finish_state!(new_state(key, commit), key, commit, [])
    end

    def new_state(key, commit, at = at_time(@now))
      { 'format' => 1, 'wish' => key, 'commit' => commit, 'at' => at, 'state' => 'working', 'text' => '', 'tools' => [] }
    end

    def finish_state!(state, key, commit, wish_tools, at = at_time(@now))
      included = result_tools(state['tools'], wish_tools)
      state['state'] = included.length >= wish_tools.length ? 'done' : 'working'
      state['at'] = at
      result = result_text(commit, at, state['state'], '', state['tools'], wish_tools)
      commit_result(state_text(key, commit, at, state['state'], '', state['tools']), result)
      state
    end

    def due?(entry)
      return true unless entry
      return true if entry['exit'] == 77 && entry['retry'] == 'next-look'
      case entry['exit']
      when 2 then entry['retry_gate'] == true
      when 69 then @now.to_i >= entry['retry_at'].to_i
      when 75 then true
      else false
      end
    end

    def run_installer(tool, stage_only: false)
      err_path = temp_file('.err.')
      begin
        args = [
          @installer, '--name', tool['name'], '--version', tool['version'], '--kind', tool['kind'],
          '--url', tool['url'], '--sha256', tool['sha256'], '--program', tool['program'],
          '--strip', tool['strip'].to_s, '--test-seconds', tool['test_seconds'].to_s,
          '--store', @tools_dir, '--stage-user', @stage_user
        ]
        args << '--stage-only' if stage_only
        tool['test'].each { |word| args << '--test'; args << word }
        env = { 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME' => '/var/empty' }
        pid = Process.spawn(env, *args, unsetenv_others: true, chdir: '/', in: File::NULL, out: File::NULL, err: err_path)
        _, status = Process.wait2(pid)
        rc = status.exitstatus || (128 + status.termsig.to_i)
        rc = 75 if rc == 126 || rc == 127
        raw = begin
          File.open(err_path, 'rb') { |f| f.read(MAX_ERR) } || ''
        rescue SystemCallError
          ''
        end
        lines = raw.to_s.lines.reject { |l| l.start_with?(DETAIL_PREFIX) }
        line = lines.last.to_s
        [rc, printable_text(line), parse_installer_detail(raw)]
      ensure
        begin
          File.unlink(err_path)
        rescue SystemCallError
          nil
        end
      end
    end

    def record(state, key, commit, wish_tools, tool, code, text, gate: false, detail: nil)
      at = at_time(@now)
      state = new_state(key, commit, at) if state.nil? || state['state'] == 'refused'
      tools_state = state['tools']
      entry = tools_state.find { |t| t['name'] == tool['name'] && t['version'] == tool['version'] }
      if entry.nil?
        entry = {}
        tools_state << entry
      end
      entry['name'] = tool['name']
      entry['version'] = tool['version']
      entry['key'] = tool_digest(tool)
      entry['exit'] = code
      entry.delete('active_version')
      unless code.zero?
        active = active_version(tool['name'])
        entry['active_version'] = active unless active == :unknown
      end
      entry['text'] = printable_text(text)
      if code.zero?
        %w[failed_at stage error action retry request requested_at].each { |key| entry.delete(key) }
      else
        entry['failed_at'] ||= at
        entry['requested_at'] ||= at
        entry['request'] = tool_digest(tool)
        stage, error, action, retry_value = failure_meta(detail, code, gate)
        entry['stage'] = stage
        entry['error'] = error
        entry['action'] = action
        entry['retry'] = retry_value
      end
      entry['retry_at'] = code == 69 ? @now.to_i + 300 : 0
      if gate && code == 2
        entry['retry_gate'] = true
      else
        entry.delete('retry_gate')
      end
      finish_state!(state, key, commit, wish_tools, at)
    end

    def recovery_gate(tool)
      UG::Tools.recovery_gate(@root, tool['name'], tool['version'],
                              uid: @root_mode ? 0 : Process.uid, state: UG::Tools.entry_state(tool))
    end

    def check_absent_tree(path)
      stack = [path]
      until stack.empty?
        dir = stack.pop
        entries = begin
          Dir.children(dir)
        rescue SystemCallError
          return false
        end
        entries.each do |entry|
          child = File.join(dir, entry)
          st = Files.lstat(child)
          return false unless st && (st.directory? || st.file?)
          stack << child if st.directory?
        end
      end
      true
    end

    def remove_absent_tree(path)
      st = Files.lstat(path)
      if st.directory?
        File.chmod(0o700, path)
        Dir.children(path).each do |entry|
          remove_absent_tree(File.join(path, entry))
        end
        Dir.rmdir(path)
      else
        File.unlink(path)
      end
    end

    def apply_archive(tool)
      name = tool['name']
      version = tool['version']
      dir = UG::Tools.tool_dir(@root, name)
      st = Files.lstat(dir)
      return [0, 'archived'] unless st
      unless protected_directory?(st, dir)
        return [77, "the tool folder #{name} is not a protected folder"]
      end
      link_path = UG::Tools.tool_current(@root, name)
      link = Files.lstat(link_path)
      if link && !link.symlink?
        return [77, "the current entry of #{name} is not a link"]
      end
      marker_path = UG::Tools.tool_state_path(@root, name)
      mst = Files.lstat(marker_path)
      if mst && !mst.file?
        return [77, "the lifecycle file of #{name} is not a plain file"]
      end
      begin
        File.chmod(0o700, dir)
        File.unlink(link_path) if link
        marker = {
          'format' => 1,
          'name' => name,
          'state' => 'archived',
          'version' => version
        }
        Files.write(marker_path, JSON.generate(marker) + "\n", 0o600)
      rescue SystemCallError => e
        return [77, "cannot archive #{name}: #{e.message}"]
      end
      [0, 'archived']
    end

    def apply_absent(tool)
      name = tool['name']
      dir = UG::Tools.tool_dir(@root, name)
      st = Files.lstat(dir)
      return [0, 'removed'] unless st
      unless protected_directory?(st, dir)
        return [77, "the tool folder #{name} is not a protected folder"]
      end
      if UG::Tools.path_in_use?(dir)
        return [2, "the tool #{name} is in use"]
      end
      entries = begin
        Dir.children(dir)
      rescue SystemCallError => e
        return [77, "cannot inspect the tool folder #{name}: #{e.message}"]
      end
      entries.each do |entry|
        path = File.join(dir, entry)
        est = Files.lstat(path)
        unless est
          return [77, "the tool folder #{name} changed while it was checked"]
        end
        if entry == 'current'
          unless est.symlink?
            return [77, "the tool folder #{name} holds a current entry that is not a link"]
          end
        elsif entry == '.lifecycle.json'
          unless est.file? && !est.symlink?
            return [77, "the tool folder #{name} holds an unexpected lifecycle file"]
          end
        elsif entry.start_with?('.manifest-', '.test-')
          version = entry.sub(/\A\.(?:manifest|test)-/, '')
          unless UG::Tools.valid_version?(version) && est.file? && !est.symlink?
            return [77, "the tool folder #{name} holds an unexpected file #{UG::Tools.safe_name(entry)}"]
          end
        elsif UG::Tools.valid_version?(entry)
          unless est.directory? && !est.symlink?
            return [77, "the tool folder #{name} holds an unexpected entry #{UG::Tools.safe_name(entry)}"]
          end
          unless check_absent_tree(path)
            return [77, "the version folder #{UG::Tools.safe_name(entry)} of #{name} holds an unexpected item"]
          end
        else
          return [77, "the tool folder #{name} holds an unexpected entry #{UG::Tools.safe_name(entry)}"]
        end
      end
      begin
        remove_absent_tree(dir)
      rescue SystemCallError => e
        return [77, "cannot remove #{name}: #{e.message}"]
      end
      [0, 'removed']
    end

    def restore_active_access(name)
      dir = UG::Tools.tool_dir(@root, name)
      st = Files.lstat(dir)
      return [true, nil] unless st
      unless protected_directory?(st, dir)
        return [false, "the tool folder #{name} is not a protected folder"]
      end
      marker = UG::Tools.tool_state_path(@root, name)
      mst = Files.lstat(marker)
      if mst && (!mst.file? || mst.symlink?)
        return [false, "the lifecycle file of #{name} is not a plain file"]
      end
      begin
        File.chmod(0o755, dir)
        File.unlink(marker) if mst
      rescue SystemCallError => e
        return [false, "cannot restore access for #{name}: #{e.message}"]
      end
      [true, nil]
    end

    def wish_dir_state(owner_uid)
      st = Files.lstat(@wish_dir)
      return [:missing, nil] unless st
      return [:unsafe, 'the wish folder is not a plain folder'] unless st.directory?
      return [:unsafe, 'the wish folder is not owned by the owner of the Mac'] unless st.uid == owner_uid
      return [:unsafe, 'the wish folder must have mode 755'] unless (st.mode & 0o7777) == 0o755
      return [:unsafe, 'the wish folder has an access list that gives extra rights'] if Files.acl_allows?(@wish_dir)
      if @root_mode && Paths.real_path(@wish_dir) != @wish_dir
        return [:unsafe, 'the wish folder must have no link in its path']
      end
      [:ok, nil]
    end

    def same_wish_state?(one, two)
      one && two && one.file? && two.file? && one.dev == two.dev && one.ino == two.ino &&
        one.uid == two.uid && one.mode == two.mode && one.size == two.size &&
        one.mtime == two.mtime && one.ctime == two.ctime
    end

    def read_wish(owner_uid)
      path = File.join(@wish_dir, 'tools.json')
      before = Files.lstat(path)
      begin
        fd = File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK)
      rescue Errno::ENOENT
        return [:missing, nil]
      rescue Errno::ELOOP
        return [:refused, '', 'the wish is a link']
      rescue SystemCallError => e
        return [:refused, '', "cannot open the wish: #{e.message}"]
      end
      begin
        st = fd.stat
        return [:refused, '', 'the wish is not a regular file'] unless st.file?
        return [:refused, '', 'the wish is not owned by the owner of the wish folder'] unless st.uid == owner_uid
        return [:refused, '', 'the wish is larger than 256 KB'] if st.size > MAX_WISH
        return [:refused, '', 'the wish is writable by group or others'] if ((st.mode & 0o7777) & 0o022) != 0
        return [:changed, nil] unless same_wish_state?(before, st)
        dir_before = Files.lstat(@wish_dir)
        bad_acl = Files.acl_allows?(path)
        after = Files.lstat(path)
        dir_after = Files.lstat(@wish_dir)
        unless same_wish_state?(after, st) && dir_before && dir_after &&
               dir_before.dev == dir_after.dev && dir_before.ino == dir_after.ino &&
               dir_before.ctime == dir_after.ctime && dir_before.mtime == dir_after.mtime
          return [:changed, nil]
        end
        return [:refused, '', 'the wish has an access list that gives extra rights'] if bad_acl
        data = fd.read(MAX_WISH + 1) || ''
        return [:refused, '', 'the wish is larger than 256 KB'] if data.bytesize > MAX_WISH
      ensure
        begin
          fd.close
        rescue StandardError
          nil
        end
      end
      copy = temp_file('.wish.')
      Files.write(copy, data, 0o600)
      @temps << copy
      bytes = Files.read(copy, MAX_WISH + 1)
      return [:refused, '', 'cannot read the wish copy'] unless bytes
      return [:refused, '', 'the wish is larger than 256 KB'] if bytes.bytesize > MAX_WISH
      begun = begin
        UG::Tools.parse_wish_bytes(bytes, max_bytes: MAX_WISH)
      rescue UG::Error => e
        return [:refused, UG::Tools.wish_commit(bytes), e.message.to_s]
      rescue StandardError => e
        return [:refused, UG::Tools.wish_commit(bytes), "the wish cannot be checked: #{e.class}"]
      end
      [:ok, begun, Digest::SHA256.hexdigest(bytes)]
    end

    def owner_selection(owner_uid)
      current = File.join(@root, 'config', 'current')
      st = Files.lstat(current)
      return @root_mode ? {} : nil unless st
      return {} unless st.symlink?
      target = begin
        File.readlink(current)
      rescue SystemCallError
        return {}
      end
      return {} unless UG::Tools::COMMIT_RE.match?(target)
      path = File.join(@root, 'owner', 'places', "#{target}.json")
      mst = Files.lstat(path)
      return {} unless mst
      unless mst.file? && !mst.symlink? && mst.uid == owner_uid &&
             (mst.mode & 0o022).zero? && mst.size <= MAX_STATE
        stop('unsafe', "#{path} is not an owner-only selection file; ask the owner")
      end
      raw = Files.read(path, MAX_STATE, uid: owner_uid)
      return {} unless raw
      doc = begin
        UG::Schema.check(UG::Schema.parse_json(raw), STATE_SCHEMA, allow_extra: true)
      rescue UG::Schema::Invalid
        return {}
      end
      out = {}
      doc['tools'].each do |item|
        return {} unless item.is_a?(Hash) && UG::Tools.valid_name?(item['name']) &&
                          UG::Tools.valid_version?(item['version'])
        state = item.key?('state') ? item['state'] : 'active'
        return {} unless UG::Tools.valid_lifecycle_state?(state)
        return {} if out.key?(item['name'])
        out[item['name']] = item.merge('state' => state)
      end
      out
    rescue SystemCallError
      {}
    end

    def owner_selected?(selection, tool)
      choice = selection[tool['name']]
      return false unless choice.is_a?(Hash)
      state = UG::Tools.entry_state(tool)
      return false if (@root_mode || choice.key?('request')) && choice['request'] != tool_digest(tool)
      choice['version'] == tool['version'] && choice['state'] == state
    end

    def run!
      if @root_mode
        check_root_paths_root_mode!
      else
        check_root_paths_test_mode!
      end
      owner_uid = load_account_owner!
      File.umask(0o022)
      lock = acquire_lock!
      @lock = lock
      begin
        cleanup_stale!
        kind, reason = wish_dir_state(owner_uid)
        if kind == :missing
          return
        elsif kind == :unsafe
          refuse('', reason)
          return
        end
        got = read_wish(owner_uid)
        status = got[0]
        if status == :missing || status == :changed
          return
        elsif status == :refused
          refuse(got[1], got[2])
          return
        end
        wish = got[1]
        key = got[2]
        commit = wish['commit']
        tools = wish['tools']
        if tools.empty?
          seed(key, commit)
          return
        end
        raw_state = parse_state
        exact = raw_state.is_a?(Hash) && raw_state['wish'] == key && raw_state['commit'] == commit
        if exact
          state = raw_state
        else
          # A new commit changes the result envelope, not an unchanged tool's retry clock.
          prior = {}
          raw_state['tools'].each { |entry| prior[entry['key']] = entry } if raw_state
          state = new_state(key, commit)
          tools.each do |tool|
            entry = prior[tool_digest(tool)]
            state['tools'] << entry if entry
          end
        end
        selection = owner_selection(owner_uid)
        ran_any = false
        tools.each do |tool|
          entry = state['tools'].find { |t| t['name'] == tool['name'] && t['version'] == tool['version'] }
          next unless due?(entry)
          gate = recovery_gate(tool)
          if gate
            rc, text, detail = gate
            state = record(state, key, commit, tools, tool, rc, text, gate: true, detail: detail)
          elsif selection && !owner_selected?(selection, tool)
            rc = 2
            text = 'not selected by owner'
            detail = { 'stage' => 'check', 'error' => 'not-selected-by-owner',
                       'action' => 'add the exact selection to tools.yml', 'retry' => 'none' }
            state = record(state, key, commit, tools, tool, rc, text, detail: detail)
          else
            case UG::Tools.entry_state(tool)
            when 'archived'
              rc, text = apply_archive(tool)
              state = record(state, key, commit, tools, tool, rc, text)
            when 'absent'
              rc, text = apply_absent(tool)
              detail = rc == 2 ? { 'stage' => 'check', 'error' => 'tool-in-use',
                                   'action' => 'stop the consumer first', 'retry' => 'none' } : nil
              state = record(state, key, commit, tools, tool, rc, text, detail: detail)
            else
              active = active_version(tool['name'])
              choice = selection && selection[tool['name']]
              stage_only = choice && choice['stateless'] != true && active && active != tool['version']
              next if stage_only && entry && entry['error'] == 'trial-required' && exact
              rc, text, detail = run_installer(tool, stage_only: stage_only)
              if rc.zero? && stage_only
                rc = 2
                text = "staged #{tool['name']}@#{tool['version']}; protect data and run the trial with ug-recover"
                detail = { 'stage' => 'recovery', 'error' => 'trial-required',
                           'action' => 'prepare, protect, try and accept with ug-recover', 'retry' => 'next-look' }
                state = record(state, key, commit, tools, tool, rc, text, gate: true, detail: detail)
                ran_any = true
                next
              end
              if rc.zero?
                ok, why = restore_active_access(tool['name'])
                unless ok
                  rc = 77
                  text = why
                end
              end
              state = record(state, key, commit, tools, tool, rc, text, detail: detail)
            end
          end
          ran_any = true
          printf "%s: %s %s exit %s%s\n", PROGRAM, tool['name'], tool['version'], rc, (text.empty? ? '' : ": #{text}")
        end
        return if ran_any
        if exact
          repair_result(state, tools) if %w[working done].include?(state['state'])
        else
          finish_state!(state, key, commit, tools)
        end
      ensure
        @temps.each do |t|
          begin
            File.unlink(t)
          rescue SystemCallError
            nil
          end
        end
      end
    end
  end
end

allowed = %w[PATH HOME PWD OLDPWD SHLVL _ __CF_USER_TEXT_ENCODING]
extra = ENV.keys - allowed
unless extra.empty?
  warn "ug-tools: stopped for safety: start ug-tools directly; the environment has #{extra.first}"
  exit 77
end
unless ENV['PATH'] == '/usr/bin:/bin:/usr/sbin:/sbin' && ENV['HOME'] == '/var/empty'
  warn 'ug-tools: stopped for safety: start ug-tools directly; PATH or HOME is not the fixed one'
  exit 77
end

root = nil
stage_user = '_ugstage'
now = nil
test_given = false
args = ARGV.dup
until args.empty?
  opt = args.shift
  case opt
  when '--root'
    UG::ToolsService.usage if args.empty?
    root = args.shift
  when '--stage-user'
    UG::ToolsService.usage if args.empty?
    stage_user = args.shift
    test_given = true
  when '--now'
    UG::ToolsService.usage if args.empty?
    now = args.shift
    test_given = true
  else
    UG::ToolsService.usage
  end
end
UG::ToolsService.usage if root.nil? || root.empty?
root_mode = Process.uid == 0
if root_mode
  if test_given
    UG::ToolsService.stop('unsafe', '--stage-user and --now are for tests and are refused as root; nothing changed')
  end
  stage_user = '_ugstage'
  stage_pw = begin
    Etc.getpwnam('_ugstage')
  rescue ArgumentError
    nil
  end
  if stage_pw.nil? || stage_pw.uid == 0
    UG::ToolsService.stop('unsafe', "_ugstage must exist and must not have user number 0 (got \"#{stage_pw ? stage_pw.uid : ''}\"); nothing changed")
  end
else
  unless stage_user == 'none'
    UG::ToolsService.stop('refused', "the staging user #{stage_user} needs root; run as a normal user with --stage-user none")
  end
end
if now.nil?
  now_i = Time.now.to_i
else
  now_i = begin
    Integer(now, 10)
  rescue ArgumentError, TypeError
    UG::ToolsService.stop('usage', "--now must be a time in seconds, not #{now}")
  end
  UG::ToolsService.stop('usage', "--now must be a time in seconds, not #{now}") if now_i < 0
end
UG::ToolsService.new(root: root, stage_user: stage_user, now: now_i, root_mode: root_mode).run!
