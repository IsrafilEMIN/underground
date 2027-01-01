require 'json'
require 'digest'
require 'etc'
require 'socket'
require 'time'
require_relative 'sync'

module UG
  class Recovery
    PROGRAM = 'ug-recover'
    FORMAT = 1
    MAX_STATE = 4 * 1024 * 1024
    MAX_PAIR_JSON = 8 * 1024 * 1024
    MAX_FILE = 64 * 1024 * 1024
    MAX_TOOL_FILE = 512 * 1024 * 1024
    MAX_TOTAL = 1024 * 1024 * 1024
    MAX_META = 65_536
    MAX_OUTPUT = 65_536
    TRIAL_SECONDS = 120
    JOURNAL_RE = /-(?:journal|wal|shm)\z/.freeze
    MASTER_JOURNAL_RE = /-mj [0-9A-Fa-f]{8}\z/.freeze
    NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze
    COMMIT_RE = /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.freeze
    STAGES = %w[prepared preparing protecting protected trying trial reverting accepted].freeze
    DATA_ROOTS = {
      'state' => '.local/state/ug-data/',
      'cache' => '.cache/ug-data/'
    }.freeze
    RECOVERY_KEYS = %w[stateless trial external shared dependencies].freeze

    def self.stop(code_name, detail)
      code = 70
      what = 'unexpected internal error'
      todo = 'read the log and fix the program'
      path = File.join(__dir__, 'exit-codes')
      if File.file?(path) && !File.symlink?(path)
        File.foreach(path) do |line|
          name, c, w, t = line.chomp.split('|', 4)
          next unless name == code_name
          code = c.to_i
          what = w.to_s
          todo = t.to_s
          break
        end
      end
      warn "#{PROGRAM}: #{what}: #{detail}; #{todo}"
      exit code
    end

    def self.usage(detail = 'call it as the message shows')
      stop('usage', detail)
    end

    def self.safe_version?(value)
      value.is_a?(String) && VERSION_RE.match?(value)
    end

    def self.safe_time?(value)
      return false unless value.is_a?(String) && /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/.match?(value)
      parsed = begin
        Time.utc(*value.scan(/\d+/).map(&:to_i))
      rescue ArgumentError
        nil
      end
      parsed && parsed.utc.strftime('%Y-%m-%dT%H:%M:%SZ') == value
    end

    def self.sanitize_metadata(doc)
      unless doc.is_a?(Hash) && doc['format'] == 1 && doc['tools'].is_a?(Hash)
        raise UG::Error.new(77, 'unsafe', 'the recovery metadata is not valid', 'check the protected recovery store')
      end
      out = { 'format' => 1, 'tools' => {} }
      out['updated_at'] = doc['updated_at'] if safe_time?(doc['updated_at'])
      doc['tools'].each do |name, item|
        next unless name.is_a?(String) && NAME_RE.match?(name) && item.is_a?(Hash)
        safe = {}
        %w[running accepted pending held].each do |key|
          value = item[key]
          safe[key] = value if safe_version?(value)
        end
        if item['stage'].is_a?(String) && STAGES.include?(item['stage'])
          safe['stage'] = item['stage']
        end
        if item['trial_digest'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(item['trial_digest'])
          safe['trial_digest'] = item['trial_digest']
        end
        safe['pairs'] = item['pairs'].select { |v| safe_version?(v) }.uniq if item['pairs'].is_a?(Array)
        safe['failed'] = item['failed'].select { |v| safe_version?(v) }.uniq if item['failed'].is_a?(Array)
        safe['cleanup_pending'] = true if item['cleanup_pending'] == true
        safe['blocked'] = true if item['blocked'] == true
        out['tools'][name] = safe
      end
      out
    end

    def self.read_metadata(root)
      root = root.to_s
      raise UG::Error.new(64, 'usage', '--root needs a path', 'call it as the message shows') if root.empty?
      root = File.expand_path(root)
      path = File.join(root, 'recovery.json')
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return { 'format' => 1, 'tools' => {} }
      rescue SystemCallError
        raise UG::Error.new(77, 'unsafe', "#{path} cannot be checked", 'check the protected root')
      end
      unless st.file? && !st.symlink? && st.size <= MAX_META && (st.mode & 0o022) == 0
        raise UG::Error.new(77, 'unsafe', "#{path} must be a plain protected metadata file", 'check the protected root')
      end
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(MAX_META + 1) }
      rescue SystemCallError
        raise UG::Error.new(77, 'unsafe', "#{path} cannot be read", 'check the protected root')
      end
      raw = raw.to_s.force_encoding(Encoding::UTF_8)
      unless raw.valid_encoding? && raw.bytesize <= MAX_META
        raise UG::Error.new(77, 'unsafe', "#{path} is not valid metadata", 'check the protected root')
      end
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise UG::Error.new(77, 'unsafe', "#{path} is not valid JSON", 'check the protected root')
      end
      sanitize_metadata(doc)
    end

    def initialize(root:, test_mode:, home: nil, store: nil, free_bytes: nil, stop_at: nil, pause_at: nil, pause_file: nil)
      @root = root
      @test_mode = test_mode
      @home_override = home
      @store_override = store
      @free_override = free_bytes
      @stop_at = stop_at
      @pause_at = pause_at
      @pause_file = pause_file
      @root_mode = Process.uid == 0
      @tool = nil
    end

    def lstat_or_nil(path)
      File.lstat(path)
    rescue Errno::ENOENT, Errno::ENOTDIR
      nil
    end

    def exists_lstat?(path)
      !lstat_or_nil(path).nil?
    end

    def account_context?
      @in_account || !@root_mode
    end

    def drop_to_account!
      return if Process.uid == @account_uid && Process.euid == @account_uid &&
                Process.gid == @account_gid && Process.egid == @account_gid
      Process.initgroups(@account_name, @account_gid)
      Process::Sys.setgid(@account_gid)
      Process::Sys.setuid(@account_uid)
      unless Process.uid == @account_uid && Process.euid == @account_uid &&
             Process.gid == @account_gid && Process.egid == @account_gid
        raise 'privilege drop failed'
      end
    end

    def prepare_account_child!
      drop_to_account!
      @root_mode = false
      @in_account = true
    end

    def account_error_payload(error)
      if error.is_a?(UG::Error)
        [:ug_error, error.code, error.id, error.message, error.action]
      elsif error.is_a?(SystemCallError)
        [:system_error, error.message]
      else
        [:error, error.class.name, error.message]
      end
    end

    # Never deserialize Ruby objects from a process running as the tool account.
    def read_account_message(source)
      raw = source.is_a?(String) ? source : source.gets(MAX_STATE + 1)
      if raw && raw.bytesize <= MAX_STATE
        message = JSON.parse(raw, max_nesting: 32)
        return message if message.is_a?(Array) && message.first.is_a?(String)
      end
      raise unsafe!('the account helper returned an invalid result')
    rescue JSON::ParserError
      raise unsafe!('the account helper returned invalid JSON')
    end

    def raise_account_payload(payload)
      case payload[0]
      when 'ug_error'
        raise UG::Error.new(payload[1], payload[2], payload[3], payload[4])
      when 'system_error'
        raise SystemCallError.new(payload[1])
      when 'error'
        raise unsafe!("the account helper failed: #{payload[1]}: #{payload[2]}")
      else
        raise unsafe!('the account helper returned an invalid result')
      end
    end

    def run_as_account
      return yield if account_context?
      rd, wr = IO.pipe
      pid = fork do
        rd.close
        begin
          prepare_account_child!
          value = yield
          wr.puts(JSON.generate([:ok, value]))
        rescue Exception => error
          begin
            wr.puts(JSON.generate(account_error_payload(error)))
          rescue StandardError
            nil
          end
        ensure
          begin
            wr.close
          rescue StandardError
            nil
          end
        end
        exit!(0)
      end
      wr.close
      raw = begin
        rd.read(MAX_STATE + 1)
      ensure
        begin
          rd.close
        rescue StandardError
          nil
        end
      end
      _, status = Process.wait2(pid)
      if raw.nil? || raw.empty?
        raise unsafe!("the account helper failed without a result (#{status.inspect})")
      end
      message = read_account_message(raw)
      raise_account_payload(message) unless message[0] == 'ok'
      message[1]
    end

    def write_all_bytes(io, data)
      remaining = data
      until remaining.empty?
        written = io.write(remaining)
        raise IOError, 'short write' if written.nil? || written <= 0
        remaining = remaining.byteslice(written..-1)
      end
    end

    def remove_account_tree_as_root!(path)
      st = File.lstat(path)
      raise unsafe!("#{path} is a link; refusing to remove the trial folder", 'check the protected paths') if st.symlink?
      if st.directory?
        if Process.euid == 0
          File.chown(0, 0, path)
          File.chmod(0o700, path)
        end
        Dir.children(path).sort.each do |name|
          child = File.join(path, name)
          cst = File.lstat(child)
          if cst.directory? && !cst.symlink?
            remove_account_tree_as_root!(child)
          else
            File.unlink(child)
          end
        end
        Dir.rmdir(path)
      else
        File.unlink(path)
      end
    end

    def remove_trial_dir!(path)
      return unless exists_lstat?(path)
      if @root_mode && !@in_account
        parent = File.dirname(path)
        pst = File.lstat(parent)
        unless pst.directory? && !pst.symlink? && pst.uid == Process.euid && (pst.mode & 0o022).zero?
          raise unsafe!("#{parent} must be a protected folder", 'check the protected paths')
        end
        remove_account_tree_as_root!(path)
      else
        remove_managed_tree!(path)
      end
    end

    def handoff_tree_to_account!(path)
      st = File.lstat(path)
      raise unsafe!("#{path} is a link; refusing to hand it to the account", 'check the protected paths') if st.symlink?
      raise unsafe!("#{path} is not a plain file or folder", 'check the protected paths') unless st.directory? || st.file?
      if st.directory?
        Dir.children(path).sort.each { |name| handoff_tree_to_account!(File.join(path, name)) }
      end
      return if st.uid == @account_uid && st.gid == @account_gid
      File.chown(@account_uid, @account_gid, path)
    end

    def iso(time = Time.now.utc)
      time.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def safe_field(value)
      text = value.to_s.gsub(/[^ -~]/, '?')
      text.length > 60 ? text[0, 60] + '...' : text
    end

    def acl_allow?(path)
      return false unless RbConfig::CONFIG['host_os'].to_s.include?('darwin')
      out = nil
      ok = false
      begin
        IO.popen([{ 'LC_ALL' => 'C' }, '/bin/ls', '-lde', path], err: File::NULL) { |io| out = io.read }
        ok = $?.nil? || $?.success?
      rescue SystemCallError
        ok = false
      end
      return true unless ok && out
      lines = out.to_s.split("\n")
      return false if lines.length <= 1
      lines[1..-1].any? { |line| line =~ /\A\s*\d+:/ && line =~ /\ballow\b/ }
    end

    def trusted_uid
      @root_mode ? 0 : Process.uid
    end

    def trusted_gid
      @root_mode ? 0 : Process.gid
    end

    def store
      @store_override || File.join(@root, 'recovery')
    end

    def config_store
      File.join(@root, 'config')
    end

    def metadata_file
      File.join(@root, 'recovery.json')
    end

    def state_file
      File.join(store, 'state.json')
    end

    def pairs_dir
      File.join(store, 'pairs')
    end

    def failed_dir
      File.join(store, 'failed')
    end

    def staging_dir
      File.join(store, 'staging')
    end

    def trial_root
      File.join(@root, 'trial')
    end

    def plain_abs?(value)
      value.is_a?(String) && !value.empty? && value.start_with?('/') && value != '/' &&
        !value.include?("\0") && value == File.expand_path(value) && !value.end_with?('/')
    rescue ArgumentError
      false
    end

    def plain_rel?(value)
      return false unless value.is_a?(String) && !value.empty?
      return false if value.start_with?('/') || value.end_with?('/')
      return false if value.match?(/[\x00-\x1f\x7f]/)
      parts = value.split('/', -1)
      return false if parts.any? { |part| part.empty? || part == '.' || part == '..' }
      parts.none? { |part| part == '.git' || part.start_with?('.ug-') }
    end

    def snapshot_rel_safe?(value)
      return false unless value.is_a?(String) && !value.empty?
      return false if value.start_with?('/') || value.include?("\0")
      parts = value.split('/', -1)
      parts.none? { |part| part.empty? || part == '.' || part == '..' }
    end

    def safe_read_plain(path, max)
      st = lstat_or_nil(path)
      return nil unless st && st.file? && !st.symlink? && st.size <= max
      File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
        data = file.read(max + 1) || ''
        return nil if data.bytesize > max
        data
      end
    rescue SystemCallError
      nil
    end

    def sha256_file(path, max_bytes: MAX_FILE)
      digest = Digest::SHA256.new
      size = 0
      lst = File.lstat(path)
      File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
        st = file.stat
        unless st.file? && st.dev == lst.dev && st.ino == lst.ino
          raise unsafe!("snapshot verification: #{path} changed while reading", 'keep the live pair and retry')
        end
        buf = ''
        while file.read(65_536, buf)
          size += buf.bytesize
          raise unsafe!("#{path} is too large", 'use a smaller data set') if size > max_bytes
          digest.update(buf)
        end
      end
      after = File.lstat(path)
      unless after.dev == lst.dev && after.ino == lst.ino && after.size == size
        raise unsafe!("snapshot verification: #{path} changed while reading", 'keep the live pair and retry')
      end
      digest.hexdigest
    end

    def write_atomic(path, bytes, mode, uid: nil, gid: nil)
      dir = File.dirname(path)
      base = File.basename(path)
      tmp = nil
      begin
        loop do
          tmp = File.join(dir, ".#{base}.tmp.#{Process.pid}.#{rand(1_000_000)}")
          begin
            file = File.open(tmp, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
            begin
              file.binmode
              file.write(bytes)
              file.flush
              file.fsync
            ensure
              file.close
            end
            break
          rescue Errno::EEXIST
            next
          end
        end
        File.chmod(mode, tmp)
        chown_if_root!(tmp, uid, gid) if uid && gid
        File.rename(tmp, path)
        tmp = nil
      ensure
        begin
          File.unlink(tmp) if tmp && exists_lstat?(tmp)
        rescue SystemCallError
          nil
        end
      end
    end

    def chown_if_root!(path, uid, gid)
      return unless @root_mode
      File.chown(uid, gid, path)
    end

    def remove_any!(path)
      st = lstat_or_nil(path)
      return unless st
      if st.directory? && !st.symlink?
        File.chmod(0o700, path)
        Dir.children(path).sort.each { |child| remove_any!(File.join(path, child)) }
        Dir.rmdir(path)
      else
        File.unlink(path)
      end
    end

    def remove_managed_tree!(path)
      st = lstat_or_nil(path)
      return unless st
      raise unsafe!("#{path} is a link; refusing to remove it", 'check the protected recovery store') if st.symlink?
      remove_any!(path)
    end

    def ensure_dir!(path, mode)
      expected = trusted_uid
      st = lstat_or_nil(path)
      if st
        raise unsafe!("#{path} must be a plain folder", 'check the protected paths') if st.symlink? || !st.directory?
        raise unsafe!("#{path} has an access list that gives extra rights", 'check the protected paths') if acl_allow?(path)
        raise unsafe!("#{path} belongs to another user", 'check the protected paths') if st.uid != expected
        return if (st.mode & 0o7777) == mode
        raise unsafe!("#{path} must have mode #{format('%o', mode)}", 'fix the folder mode')
      end
      Dir.mkdir(path, mode)
      File.chmod(mode, path)
      chown_if_root!(path, trusted_uid, trusted_gid)
    end

    def protected_dir?(st, path)
      st && st.directory? && !st.symlink? && st.uid == trusted_uid &&
        (st.mode & 0o022).zero? && File.realpath(path) == path && !acl_allow?(path)
    rescue SystemCallError
      false
    end

    def unsafe!(text, action = 'fix what the message names; nothing was changed')
      UG::Error.new(77, 'unsafe', text, action)
    end

    def settings!(text, action = 'correct places.yml or the tool selection')
      UG::Error.new(78, 'settings', text, action)
    end

    def refused!(text, action = 'read the reason; do not blindly retry')
      UG::Error.new(2, 'refused', text, action)
    end

    def snapshot_bad!(text, code = 77)
      id = code == 77 ? 'snapshot-verification' : 'snapshot'
      UG::Error.new(code, id, text, 'restore a valid snapshot')
    end

    def busy!(text, action = 'stop the writer and retry')
      UG::Error.new(75, 'busy', text, action)
    end

    def ensure_no_data_executable!(st, rel)
      return unless st.file?
      raise unsafe!("executable in data boundary: #{rel}") if (st.mode & 0o111) != 0
    end

    def journal_sidecar?(name)
      JOURNAL_RE.match?(name) || MASTER_JOURNAL_RE.match?(name)
    end

    def ensure_no_open_journal!(st, rel, name)
      return unless st.file? && st.size > 0 && journal_sidecar?(name)
      raise UG::Error.new(2, 'consistent',
                          "consistent: #{rel} is an open journal; stop writers and retake the snapshot",
                          'stop writers and retake the snapshot')
    end

    def block_tool!(ts, state, reason, stage)
      ts['blocked'] = { 'reason' => reason.to_s, 'stage' => stage, 'at' => iso }
      save_state(state)
    rescue StandardError
      nil
    end

    def accepted_layout_matches?(accepted, decls)
      return true unless accepted.is_a?(Hash)
      return false unless (accepted['stateless'] == true) == decls[:stateless]
      access = accepted['access']
      paths = access.is_a?(Hash) ? access['paths'] : nil
      paths = [] unless paths.is_a?(Array)
      paths.map(&:to_s).sort == decls[:rel_paths].sort
    end

    def metadata_for(state)
      tools = {}
      (state['tools'] || {}).sort.each do |name, ts|
        next unless ts.is_a?(Hash)
        item = {}
        item['running'] = ts['running'] if self.class.safe_version?(ts['running'])
        accepted = ts['accepted']
        item['accepted'] = accepted['version'] if accepted.is_a?(Hash) && self.class.safe_version?(accepted['version'])
        pending = ts['pending']
        if pending.is_a?(Hash)
          item['pending'] = pending['version'] if self.class.safe_version?(pending['version'])
          item['stage'] = pending['stage'] if pending['stage'].is_a?(String) && STAGES.include?(pending['stage'])
          if pending['trial_digest'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(pending['trial_digest'])
            item['trial_digest'] = pending['trial_digest']
          end
        end
        held = ts['held']
        item['held'] = held['version'] if held.is_a?(Hash) && self.class.safe_version?(held['version'])
        if ts['pairs'].is_a?(Array)
          item['pairs'] = ts['pairs'].map { |p| p.is_a?(Hash) ? p['version'] : nil }
            .select { |v| self.class.safe_version?(v) }
        end
        if ts['failed'].is_a?(Array)
          item['failed'] = ts['failed'].map { |f| f.is_a?(Hash) ? f['version'] : nil }
            .select { |v| self.class.safe_version?(v) }
        end
        item['cleanup_pending'] = true if ts['cleanup'].is_a?(Hash)
        item['blocked'] = true if ts['blocked'].is_a?(Hash)
        tools[name] = item
      end
      { 'format' => 1, 'updated_at' => iso, 'tools' => tools }
    end

    def write_metadata(state)
      path = metadata_file
      st = lstat_or_nil(path)
      raise unsafe!("#{path} must not be a folder or link", 'check the protected root') if st && (st.symlink? || !st.file?)
      data = JSON.generate(metadata_for(state)) + "\n"
      write_atomic(path, data, 0o644)
    end

    def staging_uid
      Etc.getpwnam('_ugstage').uid
    rescue ArgumentError
      nil
    end

    def staging_account?
      uid = staging_uid
      !uid.nil? && Process.uid == uid
    end

    def check_store_stage_denied!
      stage_uid = staging_uid
      [store, pairs_dir, failed_dir, staging_dir, state_file].each do |path|
        st = lstat_or_nil(path)
        next unless st
        if (st.mode & 0o077) != 0 ||
           (stage_uid && st.uid == stage_uid) ||
           (st.directory? && acl_allow?(path))
          raise UG::Error.new(77, 'recovery-store-denied',
                              "recovery store denied: the staging account _ugstage can access #{path}",
                              "keep the recovery store root-only with mode 700 and close #{path} to _ugstage")
        end
      end
    end

    def authorize!
      if staging_account?
        raise UG::Error.new(77, 'recovery-store-denied',
                            'recovery store denied: the staging account _ugstage cannot use the trusted recovery store',
                            'run ug-recover as root for the owner')
      end
      if @root_mode
        if @test_mode || @home_override || @store_override || @free_override || @stop_at ||
           @pause_at || @pause_file
          raise unsafe!('test options are refused as root; nothing changed')
        end
      else
        unless @test_mode
          raise UG::Error.new(77, 'recovery-store-denied',
                              'recovery store denied: the trusted recovery operation must run as root',
                              'the recovery store is owner-only; run ug-recover as root with the trusted recovery operation')
        end
        if @home_override.nil? || @home_override.to_s.empty?
          raise UG::Error.new(64, 'usage', '--home is needed with --test-mode', 'call it as the message shows')
        end
      end
    end

    def validate_root!
      unless plain_abs?(@root)
        raise unsafe!('the root must be an absolute path without a link or trailing slash')
      end
      real = begin
        File.realpath(@root)
      rescue SystemCallError
        nil
      end
      raise unsafe!("#{@root} must be an existing folder with no link in its path") unless real == @root
      st = lstat_or_nil(@root)
      raise unsafe!("#{@root} must be an existing folder") unless st && st.directory? && !st.symlink?
      if @root_mode
        raise unsafe!("#{@root} must belong to root") unless st.uid == 0
        raise unsafe!("#{@root} must be writable by root only") if (st.mode & 0o022) != 0
      else
        raise unsafe!("#{@root} must belong to its owner") unless st.uid == Process.uid
        raise unsafe!("#{@root} must not be writable by group or others") if (st.mode & 0o022) != 0
      end
      raise unsafe!("#{@root} has an access list that gives extra rights") if acl_allow?(@root)

      tools = File.join(@root, 'tools')
      tst = lstat_or_nil(tools)
      raise unsafe!("#{tools} must be an existing folder") unless tst && tst.directory? && !tst.symlink? && File.realpath(tools) == tools
      raise unsafe!("#{tools} must belong to #{@root_mode ? 'root' : 'its owner'}") unless tst.uid == trusted_uid
      raise unsafe!("#{tools} must not be writable by group or others") if (tst.mode & 0o022) != 0
      raise unsafe!("#{tools} has an access list that gives extra rights") if acl_allow?(tools)

      cfg = config_store
      if exists_lstat?(cfg)
        cst = lstat_or_nil(cfg)
        raise unsafe!("#{cfg} must be a plain folder") unless cst && cst.directory? && !cst.symlink? && File.realpath(cfg) == cfg
        raise unsafe!("#{cfg} has an access list that gives extra rights") if acl_allow?(cfg)
      end

      if @root_mode
        owner_dir = File.join(@root, 'owner')
        ost = lstat_or_nil(owner_dir)
        raise settings!("#{owner_dir} is missing; run ug-setup") unless ost
        raise unsafe!("#{owner_dir} must be a plain folder") unless ost.directory? && !ost.symlink?
        raise unsafe!("#{owner_dir} must have no link in its path") unless File.realpath(owner_dir) == owner_dir
        raise unsafe!("#{owner_dir} must have mode 700") unless (ost.mode & 0o7777) == 0o700
        raise unsafe!("#{owner_dir} has an access list that gives extra rights") if acl_allow?(owner_dir)
        uid = ost.uid
        raise unsafe!("#{owner_dir} must belong to the owner of the Mac") if uid == 0
        pw = begin
          Etc.getpwuid(uid)
        rescue ArgumentError
          nil
        end
        raise settings!("#{owner_dir} belongs to a user that does not exist") unless pw
        stage = begin
          Etc.getpwnam('_ugstage')
        rescue ArgumentError
          nil
        end
        if pw.name == 'root' || pw.name == '_ugstage' || pw.uid == 0 || (stage && pw.uid == stage.uid)
          raise unsafe!("#{owner_dir} must belong to the owner of the Mac")
        end
        record = File.join(@root, 'record')
        rst = lstat_or_nil(record)
        unless rst && rst.file? && !rst.symlink? && rst.uid == 0 &&
               (rst.mode & 0o022).zero? && rst.size <= 65_536
          raise unsafe!("#{record} must be a plain root-owned record file", 'run ug-setup to repair the installation')
        end
        raw = begin
          File.open(record, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) { |file| file.read(65_537) } || ''
        rescue SystemCallError
          ''
        end
        raw = raw.force_encoding(Encoding::UTF_8)
        unless raw.valid_encoding? && raw.bytesize <= 65_536
          raise unsafe!("#{record} is not valid", 'run ug-setup to repair the installation')
        end
        user_lines = raw.lines.map(&:split).select { |parts| parts[0] == 'user' }
        home_lines = raw.lines.map(&:split).select { |parts| parts[0] == 'home' }
        unless user_lines.length == 1 && user_lines[0].length == 3 &&
               user_lines[0][1].match?(/\A[a-z][a-z0-9_-]{0,30}\z/) &&
               user_lines[0][2].match?(/\A\d+\z/) &&
               (home_lines.empty? || (home_lines.length == 1 && home_lines[0][1] == "/Users/#{user_lines[0][1]}"))
          raise unsafe!("#{record} must name one installed account user", 'run ug-setup to repair the installation')
        end
        account = begin
          Etc.getpwnam(user_lines[0][1])
        rescue ArgumentError
          nil
        end
        raise settings!("#{record} names a user that does not exist") unless account
        unless account.uid == user_lines[0][2].to_i && account.name == user_lines[0][1] &&
               account.uid != 0 && account.name != '_ugstage' &&
               (stage.nil? || account.uid != stage.uid) && account.uid != uid
          raise unsafe!("#{record} account does not match the installed user", 'run ug-setup to repair the installation')
        end
        @account_uid = account.uid
        @account_gid = account.gid
        @account_name = account.name
        @owner_uid = uid
        @home = account.dir
        hst = lstat_or_nil(@home)
        unless hst && hst.directory? && !hst.symlink? && hst.uid == account.uid &&
               File.realpath(@home) == @home && (hst.mode & 0o022).zero?
          raise unsafe!("#{@home} does not belong to the installed account")
        end
      else
        @account_uid = Process.uid
        @account_gid = Process.gid
        @account_name = begin
          Etc.getpwuid(Process.uid).name
        rescue ArgumentError
          'owner'
        end
        @owner_uid = Process.uid
        @home = @home_override
        raise unsafe!('the test home path must be absolute') unless plain_abs?(@home)
        hst = lstat_or_nil(@home)
        raise unsafe!("#{@home} must be an existing folder with no link") unless hst && hst.directory? && !hst.symlink? && File.realpath(@home) == @home
        raise unsafe!("#{@home} must belong to the test owner") unless hst.uid == Process.uid
        raise unsafe!("#{@home} must not be writable by group or others") if (hst.mode & 0o022) != 0
      end
    end

    def same_or_nested_path?(one, two)
      one = File.expand_path(one)
      two = File.expand_path(two)
      one == two || one.start_with?(two + '/') || two.start_with?(one + '/')
    end

    def check_store_separation!
      cfg = config_store
      st = store
      raise unsafe!('the recovery store path must be absolute') unless plain_abs?(st)
      if same_or_nested_path?(st, cfg)
        raise UG::Error.new(77, 'recovery-store',
                            "recovery store separate: #{st} must not be or contain the protected config store #{cfg}",
                            'choose a separate recovery store')
      end
      if exists_lstat?(st) && exists_lstat?(cfg)
        rst = begin
          File.realpath(st)
        rescue SystemCallError
          nil
        end
        rcfg = begin
          File.realpath(cfg)
        rescue SystemCallError
          nil
        end
        if rst && rcfg && same_or_nested_path?(rst, rcfg)
          raise UG::Error.new(77, 'recovery-store',
                              "recovery store separate: #{st} resolves into the protected config store #{cfg}",
                              'choose a separate recovery store')
        end
      end
    end

    def ensure_store!
      check_store_separation!
      check_store_stage_denied!
      ensure_dir!(store, 0o700)
      ensure_dir!(pairs_dir, 0o700)
      ensure_dir!(failed_dir, 0o700)
      ensure_dir!(staging_dir, 0o700)
      sf = state_file
      st = lstat_or_nil(sf)
      if st
        unless st.file? && !st.symlink? && st.uid == trusted_uid && (st.mode & 0o7777) == 0o600 && st.size <= MAX_STATE
          raise unsafe!("#{sf} must be a plain protected state file", 'restore the protected recovery store')
        end
      end
    end

    def load_state
      raw = safe_read_plain(state_file, MAX_STATE)
      return { 'format' => FORMAT, 'tools' => {} } if raw.nil? && !exists_lstat?(state_file)
      if raw.nil?
        raise unsafe!('recovery state is damaged; restore the protected recovery store', 'restore the protected store')
      end
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise unsafe!('recovery state is damaged; restore the protected recovery store', 'restore the protected store')
      end
      unless doc.is_a?(Hash) && doc['format'] == FORMAT && doc['tools'].is_a?(Hash)
        raise unsafe!('recovery state is damaged; restore the protected recovery store', 'restore the protected store')
      end
      doc
    end

    def save_state(state)
      state['format'] = FORMAT
      state['tools'] = {} unless state['tools'].is_a?(Hash)
      state['updated_at'] = iso
      ensure_dir!(store, 0o700)
      write_atomic(state_file, JSON.generate(state) + "\n", 0o600)
      write_metadata(state)
    end

    def tool_state(state, name)
      entry = state['tools'][name]
      unless entry.is_a?(Hash)
        entry = {}
        state['tools'][name] = entry
      end
      entry
    end

    def config_revision!
      cur = File.join(config_store, 'current')
      st = lstat_or_nil(cur)
      raise settings!('the protected config store is missing; run ug-sync') unless st
      raise unsafe!("#{cur} must be a link to a protected commit") unless st.symlink?
      target = File.readlink(cur)
      raise unsafe!('the active config version is not a valid commit') unless COMMIT_RE.match?(target)
      dir = File.join(config_store, target)
      dst = lstat_or_nil(dir)
      raise unsafe!("#{dir} must be a protected commit folder") unless dst && dst.directory? && !dst.symlink? && File.realpath(dir) == dir
      places = File.join(dir, 'places.yml')
      pst = lstat_or_nil(places)
      raise settings!('places.yml is missing; restore places.yml or declare the tool stateless') unless pst
      raise unsafe!('places.yml must be a plain file') unless pst.file? && !pst.symlink?
      real = begin
        File.realpath(places)
      rescue SystemCallError
        nil
      end
      raise unsafe!('places.yml must stay inside the protected config store') unless real && real.start_with?(dir + '/')
      raw = begin
        File.open(places, File::RDONLY | File::NOFOLLOW) { |file| file.read(2_097_153) }
      rescue SystemCallError
        raise unsafe!('places.yml cannot be read')
      end
      raw = raw.to_s
      raise settings!('places.yml is too large') if raw.bytesize > 2_097_152
      doc = begin
        UG.yaml(places)
      rescue UG::Error => e
        raise settings!("places.yml is invalid: #{e.message}")
      end
      raise settings!('places.yml must hold a map') unless doc.is_a?(Hash)
      [target, dir, doc, Digest::SHA256.hexdigest(raw)]
    end

    def validate_tool_list!(value, where)
      return [] if value.nil?
      raise settings!("#{where} must be a list of tools") unless value.is_a?(Array)
      value.each do |name|
        unless name.is_a?(String) && NAME_RE.match?(name)
          raise settings!("#{where} must name tools with a valid name")
        end
      end
      value
    end

    def resolve_config_file!(config_dir, rel, what, executable: false)
      raise settings!("places.yml: #{what} path must be plain relative") unless plain_rel?(rel)
      path = config_dir
      parts = rel.split('/')
      parts.each_with_index do |part, index|
        path = File.join(path, part)
        st = lstat_or_nil(path)
        raise settings!("places.yml: #{what} file #{rel} is missing in the protected config store") if st.nil?
        raise unsafe!("the #{what} path #{rel} contains a link") if st.symlink?
        if index < parts.length - 1
          raise unsafe!("the #{what} path #{rel} is not a plain folder path") unless st.directory?
        else
          raise unsafe!("the #{what} #{rel} must be a plain file") unless st.file?
        end
      end
      real = begin
        File.realpath(path)
      rescue SystemCallError
        nil
      end
      raise unsafe!("the #{what} #{rel} must stay inside the protected config store") unless real && real.start_with?(config_dir + '/')
      if executable && (File.lstat(path).mode & 0o111).zero?
        raise settings!("places.yml: trial check #{rel} must be an executable plain file")
      end
      path
    end

    def check_nested_paths!(paths, message)
      seen = {}
      paths.each do |path|
        parts = path.split('/')
        (1...parts.length).each do |i|
          prefix = parts[0...i].join('/')
          raise settings!(message) if seen[prefix]
        end
        raise settings!(message) if seen[path]
        seen[path] = true
      end
    end

    def declarations(tool)
      config_commit, config_dir, doc, config_digest = config_revision!
      state_map = {}
      cache_map = {}
      DATA_ROOTS.each do |field, prefix|
        list = doc.key?(field) ? doc[field] : []
        raise settings!("places.yml: #{field} must be a list") unless list.is_a?(Array)
        list.each do |path|
          unless plain_rel?(path) && path.start_with?(prefix)
            raise settings!("places.yml: #{field} path #{safe_field(path)} must be below #{prefix}<tool>/")
          end
          rest = path[prefix.length..-1]
          name, child = rest.split('/', 2)
          unless name && child && NAME_RE.match?(name) && plain_rel?(child)
            raise settings!("places.yml: #{field} path #{safe_field(path)} must name a tool folder")
          end
          target = field == 'state' ? state_map : cache_map
          target[name] ||= []
          target[name] << path
        end
      end
      rel_paths = (((state_map[tool] || []) + (cache_map[tool] || [])).uniq).sort
      check_nested_paths!(rel_paths, 'places.yml: data boundaries repeat or nest')

      rec = doc.key?('recovery') ? doc['recovery'] : {}
      raise settings!('places.yml: recovery must be a map') unless rec.is_a?(Hash)
      rec.each_key do |key|
        unless key.is_a?(String) && RECOVERY_KEYS.include?(key)
          raise settings!("places.yml: unknown recovery field #{safe_field(key)}")
        end
      end

      stateless_list = validate_tool_list!(rec['stateless'], 'places.yml: recovery.stateless')
      stateless = stateless_list.include?(tool)

      shared = rec.key?('shared') ? rec['shared'] : []
      raise settings!('places.yml: recovery.shared must be a list of tool groups') unless shared.is_a?(Array)
      shared.each do |group|
        unless group.is_a?(Array) && group.length >= 2 && group.all? { |n| n.is_a?(String) && NAME_RE.match?(n) }
          raise settings!('places.yml: recovery.shared groups must list at least two tool names')
        end
        if group.include?(tool)
          others = group.reject { |n| n == tool }.join(', ')
          raise UG::Error.new(2, 'shared-store',
                              "shared store: #{tool} shares state with #{others}; stop and recover all affected consumers together",
                              'stop all consumers together')
        end
      end

      trial_map = rec.key?('trial') ? rec['trial'] : {}
      raise settings!('places.yml: recovery.trial must be a map') unless trial_map.is_a?(Hash)
      trial_map.each_value do |value|
        raise settings!('places.yml: recovery.trial paths must be plain relative') unless plain_rel?(value)
      end
      trial_path = nil
      if trial_map.key?(tool)
        trial_path = resolve_config_file!(config_dir, trial_map[tool], 'trial check', executable: true)
      elsif !stateless
        raise settings!("trial check must be declared for #{tool} in places.yml recovery.trial")
      end

      external_map = rec.key?('external') ? rec['external'] : {}
      raise settings!('places.yml: recovery.external must be a map') unless external_map.is_a?(Hash)
      plan_digest = nil
      if external_map.key?(tool)
        rel = external_map[tool]
        if rel.nil? || rel == ''
          raise UG::Error.new(2, 'recovery-plan',
                              "recovery plan required for #{tool}: a local snapshot cannot undo external effects",
                              'provide a separate recovery plan')
        end
        raise settings!('places.yml: recovery.external paths must be plain relative') unless plain_rel?(rel)
        path = File.join(config_dir, rel)
        pst = lstat_or_nil(path)
        unless pst && pst.file? && !pst.symlink? && pst.size > 0
          raise UG::Error.new(2, 'recovery-plan',
                              "recovery plan required for #{tool}: the plan file is missing or empty",
                              'provide a separate recovery plan')
        end
        real = begin
          File.realpath(path)
        rescue SystemCallError
          nil
        end
        unless real && real.start_with?(config_dir + '/')
          raise UG::Error.new(2, 'recovery-plan',
                              "recovery plan required for #{tool}: the plan is outside the protected config store",
                              'provide a separate recovery plan')
        end
        plan_digest = sha256_file(path)
      end

      dep_map = rec.key?('dependencies') ? rec['dependencies'] : {}
      raise settings!('places.yml: recovery.dependencies must be a map') unless dep_map.is_a?(Hash)
      deps = dep_map.key?(tool) ? dep_map[tool] : []
      raise settings!('places.yml: recovery.dependencies must be a list of tools') unless deps.is_a?(Array)
      deps.each do |name|
        raise settings!('places.yml: recovery.dependencies must name tools') unless name.is_a?(String) && NAME_RE.match?(name)
      end

      if stateless && !rel_paths.empty?
        raise settings!("#{tool} cannot be both stateless and declare data paths")
      end
      if !stateless && rel_paths.empty?
        raise settings!("#{tool}: declare the data boundary in places.yml state or cache, or mark it stateless")
      end
      abs_paths = rel_paths.map { |rel| File.join(@home, rel) }
      {
        tool: tool,
        config_commit: config_commit,
        config_dir: config_dir,
        config_digest: config_digest,
        rel_paths: rel_paths,
        abs_paths: abs_paths,
        stateless: stateless,
        trial_path: trial_path,
        external_plan_digest: plan_digest,
        deps: deps
      }
    end

    def check_home_paths!(rel, include_leaf: true)
      parts = rel.split('/')
      parts = parts[0...-1] unless include_leaf
      current = @home
      parts.each do |part|
        current = File.join(current, part)
        st = lstat_or_nil(current)
        break unless st
        raise unsafe!("symlink in the data boundary at #{current}; replace it with a real path") if st.symlink?
        raise unsafe!("#{current} must be a plain folder") unless st.directory?
        raise unsafe!("#{current} must belong to the tool account") unless st.uid == @account_uid
      end
    end

    def tool_root_rel(tool, kind)
      DATA_ROOTS.fetch(kind) + tool
    end

    def writer_lock_path(tool)
      File.join(@home, tool_root_rel(tool, 'state'), '.ug-writer.lock')
    end

    def check_dependencies!(decls)
      decls[:deps].each do |dep|
        version = begin
          current_version(dep)
        rescue UG::Error
          nil
        end
        unless version
          raise UG::Error.new(1, 'dependency', "dependency missing for #{decls[:tool]}: #{dep} is not installed",
                              'install the dependency and retry')
        end
      end
    end

    def check_boundary!(decls)
      return if decls[:stateless]
      return check_boundary_local!(decls) if account_context?
      run_as_account { check_boundary_local!(decls) }
    end

    def check_boundary_local!(decls)
      tool = decls[:tool]
      declared = decls[:abs_paths]
      lock = writer_lock_path(tool)
      DATA_ROOTS.each_value do |prefix|
        rel_root = prefix + tool
        check_home_paths!(rel_root)
        root = File.join(@home, rel_root)
        rst = lstat_or_nil(root)
        next unless rst
        raise unsafe!("#{root} must be a plain folder") unless rst.directory? && !rst.symlink? && rst.uid == @account_uid
        walk_boundary_root(root, rel_root, declared, lock)
      end
    end

    def walk_boundary_root(root, rel_root, declared, lock)
      Dir.children(root).sort.each do |name|
        path = File.join(root, name)
        rel = rel_root + '/' + name
        st = File.lstat(path)
        raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        if st.file?
          raise unsafe!("#{rel} is a hard link") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, name) if path != lock
        end
        covered = declared.any? { |d| path == d || path.start_with?(d + '/') } ||
                  (st.directory? && declared.any? { |d| d.start_with?(path + '/') }) ||
                  (st.file? && path == lock)
        unless covered
          raise UG::Error.new(2, 'unassigned-state',
                              "unassigned state: #{rel} is outside the declared data boundary",
                              'declare the data boundary or remove the file')
        end
        walk_boundary_root(path, rel, declared, lock) if st.directory?
      end
    end

    def current_version(name)
      dir = File.join(@root, 'tools', name)
      fst = lstat_or_nil(dir)
      return nil unless fst
      raise unsafe!("#{dir} is not a protected tool folder") unless protected_dir?(fst, dir)
      link_path = File.join(dir, 'current')
      link = lstat_or_nil(link_path)
      return nil unless link
      unless link.symlink? && link.uid == trusted_uid
        raise unsafe!("#{link_path} is not a protected link")
      end
      version = File.readlink(link_path)
      unless VERSION_RE.match?(version) && !%w[current latest].include?(version.downcase)
        raise unsafe!("#{link_path} does not name an exact version")
      end
      vdir = File.join(dir, version)
      vst = lstat_or_nil(vdir)
      raise unsafe!("#{vdir} is not a protected version folder") unless vst && protected_dir?(vst, vdir)
      version
    end

    def switch_current(name, version)
      dir = File.join(@root, 'tools', name)
      fst = lstat_or_nil(dir)
      raise unsafe!("#{dir} must be a protected tool folder") unless fst && protected_dir?(fst, dir)
      vdir = File.join(dir, version)
      vst = lstat_or_nil(vdir)
      raise unsafe!("#{vdir} must be a protected version folder") unless vst && protected_dir?(vst, vdir)
      tmp = File.join(dir, ".current.#{Process.pid}.#{rand(1_000_000)}")
      begin
        File.symlink(version, tmp)
        begin
          File.lchmod(0o755, tmp)
        rescue StandardError, NotImplementedError
          nil
        end
        File.rename(tmp, File.join(dir, 'current'))
        tmp = nil
      ensure
        begin
          File.unlink(tmp) if tmp && exists_lstat?(tmp)
        rescue SystemCallError
          nil
        end
      end
    end

    def entry_for(path, rel, st, max_bytes: MAX_FILE)
      size = st.file? ? st.size : 0
      raise unsafe!("#{rel} is too large", 'use a smaller data set') if size > max_bytes
      sha = st.file? ? sha256_file(path, max_bytes: max_bytes) : nil
      {
        'path' => rel,
        'type' => st.directory? ? 'dir' : 'file',
        'size' => size,
        'mode' => st.mode & 0o7777,
        'uid' => st.uid,
        'gid' => st.gid,
        'sha256' => sha
      }
    end

    def digest_entries(entries)
      Digest::SHA256.hexdigest(JSON.generate(entries))
    end

    def content_entries(entries)
      entries.map { |e| { 'path' => e['path'], 'type' => e['type'], 'size' => e['size'], 'sha256' => e['sha256'] } }
    end

    def checked_account_entries(entries, roots)
      total = 0
      valid = entries.is_a?(Array) && entries.all? do |entry|
        next false unless entry.is_a?(Hash)
        path = entry['path']
        next false unless plain_rel?(path) && roots.any? { |root| path == root || path.start_with?(root + '/') }
        size = entry['size']
        next false unless size.is_a?(Integer) && size.between?(0, MAX_FILE)
        total += size
        next false if total > MAX_TOTAL
        case entry['type']
        when 'dir' then size.zero? && entry['sha256'].nil?
        when 'file' then entry['sha256'].is_a?(String) && /\A[0-9a-f]{64}\z/.match?(entry['sha256'])
        else false
        end
      end
      raise unsafe!('the account helper returned an invalid data boundary') unless valid
      entries
    end

    def walk_home_entries(rel_paths)
      return walk_home_entries_local(rel_paths) if account_context?
      checked_account_entries(run_as_account { walk_home_entries_local(rel_paths) }, rel_paths)
    end

    def walk_home_entries_local(rel_paths)
      entries = []
      total = 0
      rel_paths.sort.each do |rel|
        check_home_paths!(rel)
        abs = File.join(@home, rel)
        st = lstat_or_nil(abs)
        next unless st
        raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, File.basename(rel))
          total += st.size
          raise unsafe!('the data set is too large', 'use a smaller data set') if total > MAX_TOTAL
          entries << entry_for(abs, rel, st)
        else
          entries << entry_for(abs, rel, st)
          walk_home_dir!(abs, rel, entries) do |file_size|
            total += file_size
            raise unsafe!('the data set is too large', 'use a smaller data set') if total > MAX_TOTAL
          end
        end
      end
      entries.sort_by { |e| e['path'] }
    end

    def walk_home_dir!(abs_dir, rel_dir, entries, &block)
      Dir.children(abs_dir).sort.each do |name|
        path = File.join(abs_dir, name)
        rel = rel_dir + '/' + name
        st = File.lstat(path)
        raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, name)
          block.call(st.size) if block
          entries << entry_for(path, rel, st)
        else
          entries << entry_for(path, rel, st)
          walk_home_dir!(path, rel, entries, &block)
        end
      end
    end

    def tool_entries_for(version, tool_name = @tool)
      dir = File.join(@root, 'tools', tool_name, version)
      fst = lstat_or_nil(dir)
      raise unsafe!("#{dir} is not a protected version folder") unless fst && protected_dir?(fst, dir)
      entries = []
      walk_tool_dir!(dir, '', entries)
      entries.sort_by { |e| e['path'] }
    end

    def walk_tool_dir!(dir, rel_dir, entries)
      Dir.children(dir).sort.each do |name|
        path = File.join(dir, name)
        rel = rel_dir.empty? ? name : rel_dir + '/' + name
        st = File.lstat(path)
        raise unsafe!("the tool version contains the link #{rel}") if st.symlink?
        raise unsafe!("the tool version contains the special file #{rel}") unless st.directory? || st.file?
        raise unsafe!("#{rel} is not protected from group or others") if (st.mode & 0o022) != 0
        raise unsafe!("#{rel} must belong to #{@root_mode ? 'root' : 'its owner'}") unless st.uid == trusted_uid
        if st.file?
          raise unsafe!("the tool version contains the hard link #{rel}") if st.nlink > 1
          entries << entry_for(path, rel, st, max_bytes: MAX_TOOL_FILE)
        else
          entries << entry_for(path, rel, st, max_bytes: MAX_TOOL_FILE)
          walk_tool_dir!(path, rel, entries)
        end
      end
    end

    def copy_file_verified!(src, dst, expected_sha, expected_size, mode:, uid: nil, gid: nil, max_bytes: MAX_FILE)
      lst = File.lstat(src)
      raise snapshot_bad!("snapshot verification: #{src} is not a plain file", 1) unless lst.file? && !lst.symlink?
      digest = Digest::SHA256.new
      size = 0
      File.open(src, File::RDONLY | File::NOFOLLOW) do |inp|
        st = inp.stat
        unless st.file? && st.dev == lst.dev && st.ino == lst.ino
          raise snapshot_bad!("snapshot verification: #{src} changed while copying", 1)
        end
        File.open(dst, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o600) do |out|
          buf = ''
          while inp.read(65_536, buf)
            size += buf.bytesize
            raise unsafe!('the data is too large', 'use a smaller data set') if size > max_bytes
            digest.update(buf)
            out.write(buf)
          end
          out.flush
          out.fsync
        end
      end
      if (expected_sha && digest.hexdigest != expected_sha) || (expected_size && size != expected_size)
        raise snapshot_bad!("snapshot verification: #{src} changed while copying", 1)
      end
      File.chmod(mode, dst)
      chown_if_root!(dst, uid, gid) if uid && gid
      digest.hexdigest
    end

    def mkdir_parents!(path, mode = 0o700)
      current = File.dirname(path)
      missing = []
      until exists_lstat?(current)
        missing << current
        parent = File.dirname(current)
        break if parent == current
        current = parent
      end
      missing.reverse.each do |dir|
        Dir.mkdir(dir, mode)
        File.chmod(mode, dir)
      end
    end

    def mkdir_parents_for_copy!(path, uid, gid, mode = 0o700)
      current = File.dirname(path)
      missing = []
      until exists_lstat?(current)
        missing << current
        parent = File.dirname(current)
        break if parent == current
        current = parent
      end
      missing.reverse.each do |dir|
        Dir.mkdir(dir, mode)
        File.chmod(mode, dir)
        chown_if_root!(dir, uid, gid) if uid && gid
      end
    end

    def copy_entries!(src_root, entries, dst_root, mode_for:, dir_mode_for: nil)
      sorted = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      sorted.each do |entry|
        src = File.join(src_root, entry['path'])
        dst = File.join(dst_root, entry['path'])
        if entry['type'] == 'dir'
          mkdir_parents!(dst, 0o700)
          Dir.mkdir(dst) unless exists_lstat?(dst)
          File.chmod(0o700, dst)
        else
          parent = File.dirname(dst)
          mkdir_parents!(dst, 0o700)
          Dir.mkdir(parent) unless exists_lstat?(parent)
          File.chmod(0o700, parent)
          copy_file_verified!(src, dst, entry['sha256'], entry['size'],
                              mode: mode_for.call(entry), uid: nil, gid: nil, max_bytes: MAX_TOOL_FILE)
        end
      end
      if dir_mode_for
        sorted.select { |entry| entry['type'] == 'dir' }.reverse.each do |entry|
          File.chmod(dir_mode_for.call(entry), File.join(dst_root, entry['path']))
        end
      end
    end

    def seal_tree!(root)
      walk = lambda do |path|
        st = File.lstat(path)
        if st.directory? && !st.symlink?
          Dir.children(path).sort.each { |child| walk.call(File.join(path, child)) }
          File.chmod(0o500, path)
        else
          File.chmod((st.mode & 0o111) != 0 ? 0o500 : 0o400, path)
        end
      end
      walk.call(root)
    end

    def data_tree_entries!(root, entries)
      recorded = {}
      ancestors = {}
      entries.each do |entry|
        path = entry['path'].to_s
        recorded[path] = true
        parts = path.split('/')
        (1...parts.length).each { |i| ancestors[parts[0...i].join('/')] = true }
      end
      tree_entries!(root).select do |entry|
        path = entry['path']
        recorded[path] || !ancestors[path]
      end
    end

    def tree_entries!(root, max_bytes: MAX_FILE)
      raise snapshot_bad!("snapshot verification: #{root} is missing", 77) unless exists_lstat?(root)
      rst = File.lstat(root)
      raise snapshot_bad!("snapshot verification: #{root} is not a plain folder", 77) unless rst.directory? && !rst.symlink?
      entries = []
      walk = lambda do |dir, rel_dir|
        Dir.children(dir).sort.each do |name|
          path = File.join(dir, name)
          rel = rel_dir.empty? ? name : rel_dir + '/' + name
          st = File.lstat(path)
          raise snapshot_bad!("snapshot verification: #{rel} is a link", 77) if st.symlink?
          raise snapshot_bad!("snapshot verification: #{rel} is a special file", 77) unless st.directory? || st.file?
          if st.file?
            raise unsafe!("the protected pair contains the hard link #{rel}") if st.nlink > 1
            entries << entry_for(path, rel, st, max_bytes: max_bytes)
          else
            entries << entry_for(path, rel, st, max_bytes: max_bytes)
            walk.call(path, rel)
          end
        end
      end
      walk.call(root, '')
      entries.sort_by { |e| e['path'] }
    end

    def pair_digest_for(record)
      fields = %w[tool version tool_digest data_digest config_commit dependencies external_plan_digest access tool_entries data_entries stateless]
      Digest::SHA256.hexdigest(JSON.generate(fields.map { |key| record[key] }))
    end

    def pair_path(slot, tool_name)
      File.join(pairs_dir, tool_name, slot)
    end

    def verify_pair!(slot, tool_name)
      dir = pair_path(slot, tool_name)
      raise snapshot_bad!("snapshot verification: pair #{slot} is missing", 77) unless exists_lstat?(dir)
      dst = File.lstat(dir)
      raise snapshot_bad!("snapshot verification: pair #{slot} is not a plain folder", 77) unless dst.directory? && !dst.symlink?
      jpath = File.join(dir, 'pair.json')
      raw = safe_read_plain(jpath, MAX_PAIR_JSON)
      raise snapshot_bad!("snapshot verification: pair #{slot} has no readable manifest", 77) if raw.nil?
      record = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise snapshot_bad!("snapshot verification: pair #{slot} manifest is not valid JSON", 77)
      end
      unless record.is_a?(Hash) && record['format'] == 1 && record['tool'] == tool_name &&
             record['version'].is_a?(String) && VERSION_RE.match?(record['version']) &&
             record['tool_entries'].is_a?(Array) && record['data_entries'].is_a?(Array) &&
             record['tool_digest'].is_a?(String) && record['data_digest'].is_a?(String) &&
             record['pair_digest'].is_a?(String)
        raise snapshot_bad!("snapshot verification: pair #{slot} manifest is incomplete", 77)
      end
      unless record['pair_digest'] == pair_digest_for(record)
        raise snapshot_bad!("snapshot verification: pair #{slot} manifest digest does not match", 77)
      end
      unless record['tool_digest'] == digest_entries(record['tool_entries']) &&
             record['data_digest'] == digest_entries(record['data_entries'])
        raise snapshot_bad!("snapshot verification: pair #{slot} record digest does not match", 77)
      end
      tool_actual = tree_entries!(File.join(dir, 'tool'), max_bytes: MAX_TOOL_FILE)
      data_actual = data_tree_entries!(File.join(dir, 'data'), record['data_entries'])
      unless content_entries(tool_actual) == content_entries(record['tool_entries']) &&
             content_entries(data_actual) == content_entries(record['data_entries'])
        raise snapshot_bad!("snapshot verification: pair #{slot} does not match its manifest", 77)
      end
      record
    end

    def copy_account_tree_into_root!(base, entries, dst_root, file_mode_for:, dir_mode_for: nil)
      ordered = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      files = ordered.select { |e| e['type'] == 'file' }
      data_r, data_w = IO.pipe
      ctl_r, ctl_w = IO.pipe
      pid = fork do
        data_r.close
        ctl_r.close
        begin
          prepare_account_child!
          files.each_with_index do |entry, index|
            ctl_w.puts(JSON.generate([:file, index]))
            src = File.join(base, entry['path'])
            lst = File.lstat(src)
            unless lst.file? && !lst.symlink?
              raise snapshot_bad!("snapshot verification: #{src} is not a plain file", 1)
            end
            size = 0
            File.open(src, File::RDONLY | File::NOFOLLOW) do |inp|
              st = inp.stat
              unless st.file? && st.dev == lst.dev && st.ino == lst.ino
                raise snapshot_bad!("snapshot verification: #{src} changed while copying", 1)
              end
              buf = ''
              while inp.read(65_536, buf)
                if size + buf.bytesize > entry['size'].to_i
                  raise snapshot_bad!("snapshot verification: #{src} changed while copying", 1)
                end
                size += buf.bytesize
                raise unsafe!('the data is too large', 'use a smaller data set') if size > MAX_FILE
                write_all_bytes(data_w, buf)
              end
            end
            if size != entry['size']
              raise snapshot_bad!("snapshot verification: #{src} changed while copying", 1)
            end
          end
          ctl_w.puts(JSON.generate([:done]))
        rescue Exception => error
          begin
            ctl_w.puts(JSON.generate(account_error_payload(error)))
          rescue StandardError
            nil
          end
        ensure
          [data_w, ctl_w].each do |io|
            begin
              io.close
            rescue StandardError
              nil
            end
          end
        end
        exit!(0)
      end
      data_w.close
      ctl_w.close
      begin
        ordered.each do |entry|
          rel = entry['path'].to_s
          raise snapshot_bad!("snapshot verification: unsafe snapshot path #{safe_field(rel)}", 1) unless snapshot_rel_safe?(rel)
          dst = File.join(dst_root, rel)
          if entry['type'] == 'dir'
            mkdir_parents!(dst, 0o700) if File.dirname(dst) != dst_root
            Dir.mkdir(dst) unless exists_lstat?(dst)
            File.chmod(0o700, dst)
          end
        end
        files.each_with_index do |entry, index|
          message = read_account_message(ctl_r)
          unless message[0] == 'file' && message[1] == index
            raise_account_payload(message)
          end
          dst = File.join(dst_root, entry['path'])
          parent = File.dirname(dst)
          if parent != dst_root
            mkdir_parents!(dst, 0o700)
            Dir.mkdir(parent) unless exists_lstat?(parent)
            File.chmod(0o700, parent)
          end
          digest = Digest::SHA256.new
          remaining = entry['size'].to_i
          File.open(dst, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o600) do |out|
            while remaining > 0
              chunk = data_r.read([65_536, remaining].min)
              raise snapshot_bad!("snapshot verification: #{dst} copy ended early", 1) if chunk.nil? || chunk.empty?
              out.write(chunk)
              digest.update(chunk)
              remaining -= chunk.bytesize
            end
            out.flush
            out.fsync
          end
          if digest.hexdigest != entry['sha256']
            raise snapshot_bad!("snapshot verification: #{dst} does not match the recorded digest", 1)
          end
          File.chmod(file_mode_for.call(entry), dst)
        end
        final = read_account_message(ctl_r)
        raise_account_payload(final) unless final[0] == 'done'
      ensure
        [data_r, ctl_r].each do |io|
          begin
            io.close
          rescue StandardError
            nil
          end
        end
        begin
          Process.wait2(pid)
        rescue StandardError
          nil
        end
      end
      if dir_mode_for
        ordered.select { |entry| entry['type'] == 'dir' }.reverse.each do |entry|
          File.chmod(dir_mode_for.call(entry), File.join(dst_root, entry['path']))
        end
      end
      ordered
    end

    def copy_data_from_tree!(src_root, entries, dst_root, uid:, gid:)
      Dir.mkdir(dst_root) unless exists_lstat?(dst_root)
      File.chmod(0o700, dst_root)
      chown_if_root!(dst_root, uid, gid) if uid && gid
      sorted = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      sorted.each do |entry|
        dst = File.join(dst_root, entry['path'])
        if entry['type'] == 'dir'
          mkdir_parents_for_copy!(dst, uid, gid, 0o700)
          Dir.mkdir(dst) unless exists_lstat?(dst)
          File.chmod(0o700, dst)
          chown_if_root!(dst, uid, gid) if uid && gid
        else
          parent = File.dirname(dst)
          mkdir_parents_for_copy!(dst, uid, gid, 0o700)
          Dir.mkdir(parent) unless exists_lstat?(parent)
          File.chmod(0o700, parent)
          chown_if_root!(parent, uid, gid) if uid && gid
          copy_file_verified!(File.join(src_root, entry['path']), dst, entry['sha256'], entry['size'],
                              mode: entry['mode'], uid: uid, gid: gid)
        end
      end
      sorted.select { |entry| entry['type'] == 'dir' }.reverse.each do |entry|
        dst = File.join(dst_root, entry['path'])
        File.chmod(entry['mode'], dst)
        chown_if_root!(dst, uid, gid) if uid && gid
      end
    end

    def ensure_trial_root!
      st = lstat_or_nil(trial_root)
      if st
        raise unsafe!("#{trial_root} must be a plain folder") unless st.directory? && !st.symlink? && st.uid == trusted_uid
        real = begin
          File.realpath(trial_root)
        rescue SystemCallError
          nil
        end
        raise unsafe!("#{trial_root} must have no link in its path") unless real == trial_root
        raise unsafe!("#{trial_root} has an access list that gives extra rights") if acl_allow?(trial_root)
        raise unsafe!("#{trial_root} must not be writable by group or others") if (st.mode & 0o022) != 0
      else
        Dir.mkdir(trial_root, 0o755)
        File.chmod(0o755, trial_root)
      end
    end

    def dir_size(dir)
      total = 0
      Dir.children(dir).each do |child|
        path = File.join(dir, child)
        st = File.lstat(path)
        if st.symlink?
          raise unsafe!("symlink in the data boundary at #{path}; replace it with a real path")
        elsif st.directory?
          total += dir_size(path)
        elsif st.file?
          total += st.size
        end
      end
      total
    end

    def home_data_bytes(rel_paths)
      measure = lambda do
        total = 0
        rel_paths.each do |rel|
          abs = File.join(@home, rel)
          st = lstat_or_nil(abs)
          next unless st
          total += st.directory? ? dir_size(abs) : st.size
        end
        total
      end
      account_context? ? measure.call : run_as_account { measure.call }
    end

    def check_space!(decls, tool, version)
      need = 4096
      need += home_data_bytes(decls[:rel_paths]) unless decls[:stateless]
      cdir = File.join(@root, 'tools', tool, version)
      cst = lstat_or_nil(cdir)
      need += cst.directory? ? dir_size(cdir) : 0
      need *= 2
      free = @free_override.nil? ? available_bytes : @free_override
      if free < need
        raise UG::Error.new(1, 'recovery-space',
                            "recovery space: #{need} bytes are needed but only #{free} are available",
                            'free space and retry')
      end
    end

    def available_bytes
      out = begin
        IO.popen(['/bin/df', '-k', @root], err: File::NULL, &:read)
      rescue SystemCallError
        nil
      end
      return 1_000_000_000_000 if out.nil? || !$?.success?
      line = out.lines[1]
      fields = line.to_s.split
      return 1_000_000_000_000 unless fields.length >= 4 && fields[3] =~ /\A\d+\z/
      fields[3].to_i * 1024
    end

    def acquire_writer_lock!(tool, stateful)
      return nil unless stateful
      return acquire_writer_lock_local!(tool) if account_context?
      acquire_writer_lock_as_account!(tool)
    end

    def acquire_writer_lock_local!(tool)
      rel_root = tool_root_rel(tool, 'state')
      check_home_paths!(rel_root)
      root = File.join(@home, rel_root)
      rst = lstat_or_nil(root)
      return nil unless rst
      raise unsafe!("#{root} must be a plain folder") unless rst.directory? && !rst.symlink? && rst.uid == @account_uid
      lock = File.join(root, '.ug-writer.lock')
      lst = lstat_or_nil(lock)
      raise unsafe!("#{lock} must not be a link") if lst && lst.symlink?
      file = begin
        File.open(lock, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600)
      rescue SystemCallError => e
        raise busy!("writer active for #{tool}: #{e.message}")
      end
      unless lst
        begin
          File.chmod(0o600, lock)
          chown_if_root!(lock, @account_uid, @account_gid)
        rescue SystemCallError
          file.close
          raise unsafe!("#{lock} cannot be prepared for the tool account")
        end
      end
      return file if file.flock(File::LOCK_EX | File::LOCK_NB)
      file.close
      raise busy!("writer active for #{tool}; stop trial writers first")
    end

    def writer_lock_child(tool, status_w, sock_child)
      rel_root = tool_root_rel(tool, 'state')
      check_home_paths!(rel_root)
      root = File.join(@home, rel_root)
      rst = lstat_or_nil(root)
      if rst.nil?
        status_w.puts(JSON.generate([:none]))
        return
      end
      raise unsafe!("#{root} must be a plain folder") unless rst.directory? && !rst.symlink? && rst.uid == @account_uid
      lock = File.join(root, '.ug-writer.lock')
      lst = lstat_or_nil(lock)
      raise unsafe!("#{lock} must not be a link in the account folder") if lst && lst.symlink?
      file = begin
        File.open(lock, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600)
      rescue SystemCallError => e
        status_w.puts(JSON.generate([:busy, "writer active for #{tool}: #{e.message}"]))
        return
      end
      unless lst
        begin
          File.chmod(0o600, lock)
        rescue SystemCallError
          file.close
          raise unsafe!("#{lock} cannot be prepared for the tool account")
        end
      end
      if file.flock(File::LOCK_EX | File::LOCK_NB)
        status_w.puts(JSON.generate([:locked]))
        sock_child.send_io(file)
        file.close
      else
        file.close
        status_w.puts(JSON.generate([:busy, "writer active for #{tool}; stop trial writers first"]))
      end
    end

    def acquire_writer_lock_as_account!(tool)
      status_r, status_w = IO.pipe
      sock_parent, sock_child = UNIXSocket.pair
      pid = fork do
        sock_parent.close
        status_r.close
        begin
          prepare_account_child!
          writer_lock_child(tool, status_w, sock_child)
        rescue Exception => error
          begin
            status_w.puts(JSON.generate(account_error_payload(error)))
          rescue StandardError
            nil
          end
        ensure
          begin
            status_w.close
          rescue StandardError
            nil
          end
          begin
            sock_child.close
          rescue StandardError
            nil
          end
        end
        exit!(0)
      end
      sock_child.close
      status_w.close
      raw = begin
        status_r.read(MAX_STATE + 1)
      ensure
        begin
          status_r.close
        rescue StandardError
          nil
        end
      end
      message = if raw.nil? || raw.empty?
                  ['error', 'RuntimeError', 'the account helper returned no status']
                else
                  read_account_message(raw)
                end
      if message[0] == 'locked'
        handle = begin
          sock_parent.recv_io(File)
        rescue StandardError
          nil
        end
        Process.wait2(pid)
        begin
          sock_parent.close
        rescue StandardError
          nil
        end
        raise unsafe!("#{File.join(@home, tool_root_rel(tool, 'state'))} has no writer lock") unless handle
        return handle
      end
      Process.wait2(pid)
      begin
        sock_parent.close
      rescue StandardError
        nil
      end
      case message[0]
      when 'none'
        nil
      when 'busy'
        raise busy!(message[1])
      else
        raise_account_payload(message)
      end
    end

    def acquire_tools_lock!
      path = File.join(@root, 'tools', '.tools.lock')
      st = lstat_or_nil(path)
      raise unsafe!("#{path} must be a plain file", 'check the protected tool store') if st && !st.file?
      raise unsafe!("#{path} belongs to another user", 'check the protected tool store') if st && st.uid != trusted_uid
      file = begin
        File.open(path, File::RDWR | File::CREAT | File::NOFOLLOW, 0o600)
      rescue Errno::ELOOP
        raise unsafe!("#{path} must be a plain file", 'check the protected tool store')
      rescue SystemCallError => e
        raise unsafe!("#{path} cannot be opened: #{e.message}", 'check the protected tool store')
      end
      begin
        fst = file.stat
        raise unsafe!("#{path} must be a plain file", 'check the protected tool store') unless fst.file?
        raise unsafe!("#{path} belongs to another user", 'check the protected tool store') unless fst.uid == trusted_uid
        file.chmod(0o600) unless (fst.mode & 0o7777) == 0o600
        unless file.flock(File::LOCK_EX | File::LOCK_NB)
          file.close
          raise busy!('tools busy: the tools daemon holds the tools lock; wait for it to finish',
                      'wait for the tools daemon and retry')
        end
        file
      rescue Exception
        begin
          file.close unless file.closed?
        rescue StandardError
          nil
        end
        raise
      end
    end

    def acquire_tool_lock!(tool)
      path = File.join(@root, 'tools', tool)
      st = lstat_or_nil(path)
      raise unsafe!("#{path} must be a protected tool folder") unless st && protected_dir?(st, path)
      file = begin
        File.open(path, File::RDONLY)
      rescue SystemCallError => e
        raise unsafe!("#{path} cannot be opened: #{e.message}")
      end
      begin
        if file.flock(File::LOCK_EX | File::LOCK_NB)
          file
        else
          file.close
          raise busy!("tool busy: another operation is changing #{tool}; wait for it to finish",
                      'wait for the other operation and retry')
        end
      rescue Exception
        begin
          file.close unless file.closed?
        rescue StandardError
          nil
        end
        raise
      end
    end

    def release_lock_handle!(handle)
      return unless handle
      begin
        handle.flock(File::LOCK_UN)
      rescue StandardError
        nil
      end
      begin
        handle.close
      rescue StandardError
        nil
      end
    end

    def with_modify_locks(tool = nil)
      return yield if @in_account
      tools_lock = acquire_tools_lock!
      tool_lock = nil
      begin
        tool_lock = acquire_tool_lock!(tool) if tool
        yield
      ensure
        release_lock_handle!(tool_lock)
        release_lock_handle!(tools_lock)
      end
    end

    def with_tool_lock(tool)
      return yield if @in_account
      handle = acquire_tool_lock!(tool)
      begin
        yield
      ensure
        release_lock_handle!(handle)
      end
    end

    def release_writer_lock(handle)
      return unless handle
      begin
        handle.flock(File::LOCK_UN)
      rescue StandardError
        nil
      end
      begin
        handle.close
      rescue StandardError
        nil
      end
    end

    def test_stop!(stage)
      if @stop_at == stage
        $stderr.puts "#{PROGRAM}: interrupted at #{stage}"
        $stderr.flush
        exit!(143)
      end
      return unless @pause_at == stage
      raise unsafe!('test pause needs an absolute pause file') unless plain_abs?(@pause_file)
      File.open(@pause_file, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o600) do |file|
        file.write("paused at #{stage} pid #{Process.pid}\n")
        file.flush
        file.fsync
      end
      $stderr.puts "#{PROGRAM}: paused at #{stage}"
      $stderr.flush
      loop { sleep 60 }
    end

    def active_pair_slot(ts, version)
      pairs = ts['pairs'].is_a?(Array) ? ts['pairs'] : []
      entry = pairs.reverse.find { |p| p.is_a?(Hash) && p['version'] == version }
      entry && entry['slot']
    end

    def accepted_record_from(tool, version, tool_digest, data_digest, decls, stateless)
      {
        'version' => version,
        'tool_digest' => tool_digest,
        'data_digest' => data_digest,
        'config_commit' => decls[:config_commit],
        'config_digest' => decls[:config_digest],
        'external_plan_digest' => decls[:external_plan_digest],
        'dependencies' => decls[:deps],
        'stateless' => stateless,
        'access' => {
          'account_uid' => @account_uid,
          'account_gid' => @account_gid,
          'paths' => decls[:rel_paths]
        },
        'accepted_at' => iso
      }
    end

    def initialize_accepted!(ts, tool, decls)
      return ts['accepted'] if ts['accepted'].is_a?(Hash)
      version = current_version(tool)
      raise unsafe!("#{tool} has no protected active version to protect") unless version
      @tool = tool
      tool_entries = tool_entries_for(version)
      data_entries = decls[:stateless] ? [] : walk_home_entries(decls[:rel_paths])
      accepted = accepted_record_from(tool, version, digest_entries(tool_entries),
                                      digest_entries(data_entries), decls, decls[:stateless])
      ts['accepted'] = accepted
      ts['running'] = version
      accepted
    end

    def owner_manifest_path(commit)
      File.join(@root, 'owner', 'places', "#{commit}.json")
    end

    def managed_artifacts_present?(commit)
      exists_lstat?(owner_manifest_path(commit)) ||
        exists_lstat?(File.join(@root, 'wish', 'tools.json')) ||
        exists_lstat?(File.join(@root, 'tools', 'result.json'))
    end

    def read_owner_manifest!(commit)
      dir = File.join(@root, 'owner', 'places')
      dst = lstat_or_nil(dir)
      if dst.nil?
        raise refused!("owner approval: the owner places manifest for commit #{commit} is missing; approve the update in tools.yml and run ug-sync",
                       'approve the exact tool in tools.yml and run ug-sync')
      end
      real = begin
        File.realpath(dir)
      rescue SystemCallError
        nil
      end
      unless dst.directory? && !dst.symlink? && dst.uid == @owner_uid &&
             (dst.mode & 0o077).zero? && real == dir
        raise unsafe!("#{dir} is not an owner-only selection folder; ask the owner",
                      'ask the owner to repair the owner selection folder')
      end
      path = owner_manifest_path(commit)
      st = lstat_or_nil(path)
      if st.nil?
        raise refused!("owner approval: the owner places manifest for commit #{commit} is missing; approve the update in tools.yml and run ug-sync",
                       'approve the exact tool in tools.yml and run ug-sync')
      end
      unless st.file? && !st.symlink? && st.uid == @owner_uid &&
             (st.mode & 0o022).zero? && st.size <= 1_048_576
        raise unsafe!("#{path} is not an owner-only selection file; ask the owner",
                      'ask the owner to repair the owner places manifest')
      end
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) do |file|
          file.binmode
          file.read(1_048_577)
        end
      rescue SystemCallError
        raise unsafe!("#{path} cannot be read; ask the owner", 'ask the owner to repair the owner places manifest')
      end
      if raw.nil? || raw.bytesize > 1_048_576
        raise unsafe!("#{path} is too large; ask the owner", 'ask the owner to repair the owner places manifest')
      end
      raw = raw.force_encoding(Encoding::UTF_8)
      unless raw.valid_encoding?
        raise unsafe!("#{path} is not valid UTF-8; ask the owner", 'ask the owner to repair the owner places manifest')
      end
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise unsafe!("#{path} is not valid JSON; ask the owner", 'ask the owner to repair the owner places manifest')
      end
      unless doc.is_a?(Hash) && doc['format'] == 1 && doc['commit'] == commit &&
             doc['tools'].is_a?(Array) && doc['tools'].length <= UG::Tools::MAX_TOOLS
        raise unsafe!("#{path} is not a valid owner places manifest; ask the owner",
                      'ask the owner to repair the owner places manifest')
      end
      doc
    end

    def verify_owner_staged_candidate!(tool, version, decls)
      return unless @root_mode || managed_artifacts_present?(decls[:config_commit])
      @owner_uid ||= Process.uid
      manifest = read_owner_manifest!(decls[:config_commit])
      entry = manifest['tools'].find { |item| item.is_a?(Hash) && item['name'] == tool }
      unless entry && entry['version'] == version && (entry['state'] || 'active') == 'active'
        raise refused!("owner approval: the owner did not select #{tool}@#{version} as active",
                       'approve the exact name and version in tools.yml and run ug-sync')
      end
      request = entry['request']
      unless request.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(request)
        raise refused!("owner approval: the owner places manifest for #{tool}@#{version} has no request digest; run ug-sync",
                       'run ug-sync to record the owner request')
      end
      wish_path = File.join(@root, 'wish', 'tools.json')
      wst = lstat_or_nil(wish_path)
      wish = UG::Tools.read_wish(@root)
      unless wst && wst.file? && !wst.symlink? && wst.uid == @owner_uid &&
             (wst.mode & 0o022).zero? && wish.is_a?(Array)
        raise refused!("owner approval: the owner wish for #{tool}@#{version} is missing or invalid; run ug-sync",
                       'run ug-sync and retry')
      end
      wish_doc = wish[0]
      wish_entry = wish_doc['tools'].find { |item| item.is_a?(Hash) && item['name'] == tool }
      unless wish_entry && wish_entry['version'] == version && wish_entry['state'] == 'active'
        raise refused!("owner approval: the owner wish does not select #{tool}@#{version} as active",
                       'approve the exact name and version in tools.yml and run ug-sync')
      end
      unless Digest::SHA256.hexdigest(JSON.generate(wish_entry)) == request
        raise refused!("owner approval: the owner wish request does not match the owner places manifest for #{tool}@#{version}",
                       'run ug-sync and retry')
      end
      return if entry['stateless'] == true || decls[:stateless]
      result = UG::Tools.read_result(@root)
      unless result.is_a?(Hash) && result['tools'].is_a?(Array)
        raise refused!("trial-required: the tools service has no staged result for #{tool}@#{version}; let ug-tools stage the owner-approved update",
                       'run the tools service and retry')
      end
      if result['commit'] != wish_doc['commit']
        raise refused!("trial-required: the staged result is for another wish commit, not #{tool}@#{version}",
                       'run ug-sync and the tools service, then retry')
      end
      staged = result['tools'].find { |item| item.is_a?(Hash) && item['name'] == tool && item['version'] == version }
      unless staged && staged['exit'] == 2 && staged['stage'] == 'recovery' &&
             staged['error'] == 'trial-required'
        raise refused!("trial-required: #{tool}@#{version} is not staged for trial; let ug-tools stage the owner-approved update",
                       'run the tools service and retry')
      end
      unless staged['request'] == request
        raise refused!("owner approval: the staged result request does not match the owner places manifest for #{tool}@#{version}",
                       'run ug-sync and stage the exact owner-approved request again')
      end
    end

    def prepare_action(opts)
      tool = validate_tool!(opts[:tool])
      version = validate_version!(opts[:version])
      @tool = tool
      state = load_state
      raise refined_held(tool, version) if held?(state, tool, version)
      ensure_no_pending!(state)
      ensure_no_cleanup!(state)
      decls = declarations(tool)
      verify_owner_staged_candidate!(tool, version, decls)
      ts_existing = state['tools'][tool]
      accepted_existing = ts_existing.is_a?(Hash) ? ts_existing['accepted'] : nil
      if accepted_existing.is_a?(Hash) && !accepted_layout_matches?(accepted_existing, decls)
        raise snapshot_bad!('mixed layout: the candidate data boundary does not match the accepted pair', 77)
      end
      validate_candidate_exists!(tool, version)
      check_dependencies!(decls)
      check_boundary!(decls) unless decls[:stateless]
      check_space!(decls, tool, version)
      lock = acquire_writer_lock!(tool, !decls[:stateless])
      begin
        check_boundary!(decls) unless decls[:stateless]
        ts = tool_state(state, tool)
        accepted = initialize_accepted!(ts, tool, decls)
        if accepted['version'] == version
          raise refused!("no upgrade: #{tool}@#{version} is already accepted")
        end
        candidate_entries = tool_entries_for(version, tool)
        tool_digest = digest_entries(candidate_entries)
        tool_stage_parent = File.join(staging_dir, tool)
        Dir.mkdir(tool_stage_parent, 0o700) unless exists_lstat?(tool_stage_parent)
        File.chmod(0o700, tool_stage_parent)
        staged_dir = File.join(tool_stage_parent, version)
        remove_managed_tree!(staged_dir) if exists_lstat?(staged_dir)
        Dir.mkdir(staged_dir, 0o700)
        copy_entries!(File.join(@root, 'tools', tool, version), candidate_entries, staged_dir,
                      mode_for: ->(entry) { (entry['mode'] & 0o111) != 0 ? 0o500 : 0o400 })
        staged_actual = tree_entries!(staged_dir, max_bytes: MAX_TOOL_FILE)
        unless content_entries(staged_actual) == content_entries(candidate_entries)
          raise unsafe!('integrity: the staged candidate does not match the installed version')
        end
        seal_tree!(staged_dir)
        ts['pending'] = {
          'version' => version,
          'stage' => 'prepared',
          'from_version' => accepted['version'],
          'tool_digest' => tool_digest,
          'config_commit' => decls[:config_commit],
          'config_digest' => decls[:config_digest],
          'dependencies' => decls[:deps],
          'rel_paths' => decls[:rel_paths],
          'stateless' => decls[:stateless],
          'prepared_at' => iso
        }
        save_state(state)
        puts JSON.generate('format' => 1, 'tool' => tool, 'version' => version, 'from' => accepted['version'], 'stage' => 'prepared')
      ensure
        release_writer_lock(lock)
      end
    end

    def protect_action(opts)
      tool = validate_tool!(opts[:tool])
      version = validate_version!(opts[:version])
      @tool = tool
      state = load_state
      ts = state['tools'][tool]
      unless ts.is_a?(Hash) && ts['pending'].is_a?(Hash)
        raise refused!("prepare #{tool}@#{version} first")
      end
      pending = ts['pending']
      unless pending['version'] == version
        raise refused!("the pending selection for #{tool} is #{pending['version']}, not #{version}")
      end
      if %w[protected trial].include?(pending['stage'])
        puts JSON.generate('format' => 1, 'tool' => tool, 'version' => version, 'stage' => pending['stage'],
                           'pair' => pending['from_pair'], 'pair_digest' => pending['pair_digest'])
        return
      end
      unless %w[prepared protecting].include?(pending['stage'])
        raise refused!("prepare #{tool}@#{version} first")
      end
      decls = declarations(tool)
      if decls[:config_commit] != pending['config_commit'] || decls[:config_digest] != pending['config_digest']
        raise settings!("the data boundary changed during prepare; prepare #{tool}@#{version} again")
      end
      check_dependencies!(decls)
      check_boundary!(decls) unless decls[:stateless]
      check_space!(decls, tool, version)
      lock = acquire_writer_lock!(tool, !decls[:stateless])
      begin
        check_boundary!(decls) unless decls[:stateless]
        accepted = ts['accepted']
        unless accepted.is_a?(Hash) && accepted['version'] == pending['from_version']
          raise snapshot_bad!('snapshot verification: the accepted record is missing', 1)
        end
        pending['stage'] = 'protecting'
        pending['protecting_at'] = iso
        save_state(state)
        test_stop!('quiesce')
        pair = create_pair!(tool, ts, pending, decls, accepted)
        pending['stage'] = 'protected'
        pending['from_pair'] = pair['slot']
        pending['pair_digest'] = pair['pair_digest']
        pending['protected_at'] = iso
        save_state(state)
        puts JSON.generate('format' => 1, 'tool' => tool, 'version' => version, 'stage' => 'protected',
                           'pair' => pair['slot'], 'pair_digest' => pair['pair_digest'])
      ensure
        release_writer_lock(lock)
      end
    end

    def create_pair!(tool, ts, _pending, decls, accepted)
      @tool = tool
      version = accepted['version']
      pairs_tool_dir = File.join(pairs_dir, tool)
      Dir.mkdir(pairs_tool_dir, 0o700) unless exists_lstat?(pairs_tool_dir)
      File.chmod(0o700, pairs_tool_dir)
      partial = File.join(pairs_tool_dir, ".partial-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(partial, 0o700)
      begin
        tool_source = File.join(@root, 'tools', tool, version)
        tool_entries = tool_entries_for(version, tool)
        tool_dst = File.join(partial, 'tool')
        Dir.mkdir(tool_dst, 0o700)
        copy_entries!(tool_source, tool_entries, tool_dst,
                      mode_for: ->(entry) { (entry['mode'] & 0o111) != 0 ? 0o500 : 0o400 })
        stopped = false
        stop_after = lambda do
          if (@stop_at == 'snapshot' || @pause_at == 'snapshot') && !stopped
            stopped = true
            test_stop!('snapshot')
          end
        end
        data_entries = []
        data_dst = File.join(partial, 'data')
        Dir.mkdir(data_dst, 0o700)
        if decls[:stateless]
          stop_after.call
        elsif @root_mode
          data_entries = walk_home_entries(decls[:rel_paths])
          copy_account_tree_into_root!(@home, data_entries, data_dst,
                                       file_mode_for: ->(_entry) { 0o400 })
          again = walk_home_entries(decls[:rel_paths])
          unless content_entries(again) == content_entries(data_entries)
            raise snapshot_bad!('snapshot verification: the live data changed during the snapshot', 1)
          end
        else
          data_entries = walk_home_entries(decls[:rel_paths])
          sorted = data_entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
          sorted.each do |entry|
            dst = File.join(data_dst, entry['path'])
            if entry['type'] == 'dir'
              mkdir_parents!(dst, 0o700)
              Dir.mkdir(dst) unless exists_lstat?(dst)
              File.chmod(0o700, dst)
            else
              parent = File.dirname(dst)
              mkdir_parents!(dst, 0o700)
              Dir.mkdir(parent) unless exists_lstat?(parent)
              File.chmod(0o700, parent)
              copy_file_verified!(File.join(@home, entry['path']), dst, entry['sha256'], entry['size'],
                                  mode: 0o400)
              stop_after.call
            end
          end
          again = walk_home_entries(decls[:rel_paths])
          unless content_entries(again) == content_entries(data_entries)
            raise snapshot_bad!('snapshot verification: the live data changed during the snapshot', 1)
          end
        end
        actual_tool = tree_entries!(File.join(partial, 'tool'), max_bytes: MAX_TOOL_FILE)
        unless content_entries(actual_tool) == content_entries(tool_entries)
          raise snapshot_bad!('snapshot verification: the snapshot tool copy is incomplete', 1)
        end
        actual_data = data_tree_entries!(File.join(partial, 'data'), data_entries)
        unless content_entries(actual_data) == content_entries(data_entries)
          raise snapshot_bad!('snapshot verification: the snapshot data copy is incomplete', 1)
        end
        record = {
          'format' => 1,
          'tool' => tool,
          'version' => version,
          'tool_digest' => digest_entries(tool_entries),
          'data_digest' => digest_entries(data_entries),
          'config_commit' => decls[:config_commit],
          'config_digest' => decls[:config_digest],
          'external_plan_digest' => decls[:external_plan_digest],
          'dependencies' => decls[:deps],
          'access' => accepted['access'],
          'tool_entries' => tool_entries,
          'data_entries' => data_entries,
          'stateless' => decls[:stateless],
          'verified_at' => iso
        }
        digest = pair_digest_for(record)
        record['pair_digest'] = digest
        write_atomic(File.join(partial, 'pair.json'), JSON.generate(record) + "\n", 0o400)
        seal_tree!(partial)
        slot = "pair-#{version}-#{digest[0, 12]}"
        final = File.join(pairs_tool_dir, slot)
        if exists_lstat?(final)
          existing = verify_pair!(slot, tool)
          if existing['pair_digest'] == digest
            begin
              remove_managed_tree!(partial)
            rescue UG::Error
              nil
            end
          else
            slot = "#{slot}-#{rand(1_000_000)}"
            final = File.join(pairs_tool_dir, slot)
            File.rename(partial, final)
          end
        else
          File.rename(partial, final)
        end
        partial = nil
        verified = verify_pair!(slot, tool)
        pairs = ts['pairs'].is_a?(Array) ? ts['pairs'] : []
        unless pairs.any? { |p| p.is_a?(Hash) && p['slot'] == slot }
          pairs << {
            'version' => version,
            'slot' => slot,
            'pair_digest' => verified['pair_digest'],
            'tool_digest' => verified['tool_digest'],
            'data_digest' => verified['data_digest'],
            'created_at' => iso
          }
        end
        ts['pairs'] = pairs
        { 'slot' => slot, 'pair_digest' => verified['pair_digest'] }
      rescue UG::Error
        remove_managed_tree!(partial) if partial && exists_lstat?(partial)
        raise
      rescue SystemCallError => e
        remove_managed_tree!(partial) if partial && exists_lstat?(partial)
        raise snapshot_bad!("snapshot verification: #{e.message}", 1)
      end
    end

    def try_action(opts)
      tool = validate_tool!(opts[:tool])
      version = validate_version!(opts[:version])
      @tool = tool
      state = load_state
      ts = state['tools'][tool]
      unless ts.is_a?(Hash) && ts['pending'].is_a?(Hash)
        raise refused!("prepare and protect #{tool}@#{version} first")
      end
      pending = ts['pending']
      unless pending['version'] == version
        raise refused!("the pending selection for #{tool} is #{pending['version']}, not #{version}")
      end
      if pending['stage'] == 'trial'
        raise refused!("the trial of #{tool}@#{version} is already recorded; accept or revert it")
      end
      unless pending['stage'] == 'protected'
        raise refused!("protect #{tool}@#{version} before the trial")
      end
      decls = declarations(tool)
      if decls[:config_commit] != pending['config_commit'] || decls[:config_digest] != pending['config_digest']
        raise settings!('the protected config revision changed during the trial setup; revert or prepare again')
      end
      lock = acquire_writer_lock!(tool, !pending['stateless'])
      begin
        pair_rec = verify_pair!(pending['from_pair'], tool)
        accepted = ts['accepted']
        unless accepted.is_a?(Hash) && accepted['version'] == pending['from_version']
          raise snapshot_bad!('snapshot verification: the accepted record is missing', 1)
        end
        candidate_entries = tool_entries_for(version, tool)
        unless digest_entries(candidate_entries) == pending['tool_digest']
          raise unsafe!("integrity: #{tool}@#{version} changed after staging", 'reinstall the exact release')
        end
        ensure_trial_root!
        tool_trial_parent = File.join(trial_root, tool)
        if exists_lstat?(tool_trial_parent)
          stp = lstat_or_nil(tool_trial_parent)
          unless stp && stp.directory? && !stp.symlink? && stp.uid == trusted_uid
            raise unsafe!("#{tool_trial_parent} must be a plain folder")
          end
          real = begin
            File.realpath(tool_trial_parent)
          rescue SystemCallError
            nil
          end
          raise unsafe!("#{tool_trial_parent} must have no link in its path") unless real == tool_trial_parent
          raise unsafe!("#{tool_trial_parent} has an access list that gives extra rights") if acl_allow?(tool_trial_parent)
          raise unsafe!("#{tool_trial_parent} must not be writable by group or others") if (stp.mode & 0o022) != 0
        else
          Dir.mkdir(tool_trial_parent, 0o755)
          File.chmod(0o755, tool_trial_parent)
        end
        trial_dir = File.join(tool_trial_parent, version)
        remove_trial_dir!(trial_dir) if exists_lstat?(trial_dir)
        if @root_mode
          Dir.mkdir(trial_dir, 0o711)
          File.chmod(0o711, trial_dir)
        else
          Dir.mkdir(trial_dir, 0o700)
          File.chmod(0o700, trial_dir)
          chown_if_root!(trial_dir, @account_uid, @account_gid)
        end
        trial_home = File.join(trial_dir, 'home')
        trial_data = File.join(trial_dir, 'data')
        trial_tmp = File.join(trial_dir, 'tmp')
        [trial_home, trial_data, trial_tmp].each do |path|
          Dir.mkdir(path, 0o700)
          File.chmod(0o700, path)
          chown_if_root!(path, @account_uid, @account_gid) unless @root_mode
        end
        if @root_mode
          unless pending['stateless']
            copy_data_from_tree!(File.join(pair_path(pending['from_pair'], tool), 'data'),
                                 pair_rec['data_entries'], trial_data, uid: nil, gid: nil)
          end
          handoff_tree_to_account!(trial_data)
          [trial_home, trial_tmp].each do |path|
            st = File.lstat(path)
            File.chown(@account_uid, @account_gid, path) unless st.uid == @account_uid && st.gid == @account_gid
          end
        end
        unless pending['stateless'] || @root_mode
          copy_data_from_tree!(File.join(pair_path(pending['from_pair'], tool), 'data'),
                               pair_rec['data_entries'], trial_data, uid: @account_uid, gid: @account_gid)
        end
        pending['stage'] = 'trying'
        pending['trial_slot'] = version
        pending['trying_at'] = iso
        save_state(state)
        test_stop!('migration')
        if pending['stateless']
          check = decls[:trial_path]
          if check
            rc, _out = run_trial_check!(tool, version, check, trial_home, trial_data, trial_tmp)
          else
            rc, _out = run_program_check!(discover_program!(tool, version), version, trial_home, trial_tmp)
          end
          if rc != 0
            ts['pending']['stage'] = 'protected'
            save_state(state)
            raise UG::Error.new(1, 'failed', "the trial check for #{tool}@#{version} ended with exit #{rc}", 'fix the release or test')
          end
          trial_entries = []
        else
          check = decls[:trial_path]
          raise settings!("trial check must be declared for #{tool} in places.yml recovery.trial") unless check
          rc, _out = run_trial_check!(tool, version, check, trial_home, trial_data, trial_tmp)
          if rc != 0
            ts['pending']['stage'] = 'protected'
            save_state(state)
            raise UG::Error.new(1, 'failed', "the trial check for #{tool}@#{version} ended with exit #{rc}", 'fix the release or test')
          end
          verify_pair!(pending['from_pair'], tool)
          trial_entries = begin
            walk_home_entries_in!(trial_data, decls[:rel_paths])
          rescue UG::Error => e
            if e.code == 2 && e.message.start_with?('consistent:')
              remove_trial_dir!(trial_dir) if exists_lstat?(trial_dir)
              ts['pending']['stage'] = 'protected'
              ts['pending'].delete('trial_slot')
              save_state(state)
            end
            raise
          end
          if content_entries(trial_entries) == content_entries(pair_rec['data_entries'])
            ts['pending']['stage'] = 'protected'
            save_state(state)
            raise refused!("useful result: the trial did not change the isolated data for #{tool}@#{version}", 'complete the reopen trial')
          end
        end
        unless pending['stateless']
          live = walk_home_entries(decls[:rel_paths])
          unless digest_entries(live) == pair_rec['data_digest']
            raise snapshot_bad!('snapshot verification: the live data changed during the trial; revert and retry', 1)
          end
        end
        trial_data_digest = digest_entries(trial_entries)
        check_digest = decls[:trial_path] ? sha256_file(decls[:trial_path]) : nil
        trial_digest = Digest::SHA256.hexdigest(JSON.generate(
          'format' => 1, 'tool' => tool, 'version' => version,
          'tool_digest' => pending['tool_digest'], 'trial_data_digest' => trial_data_digest,
          'config_commit' => pending['config_commit'],
          'check_digest' => check_digest
        ))
        pending['stage'] = 'trial'
        pending['trial_data_digest'] = trial_data_digest
        pending['trial_digest'] = trial_digest
        pending['trial_at'] = iso
        save_state(state)
        switch_current(tool, version)
        ts['running'] = version
        save_state(state)
        test_stop!('switch')
        puts JSON.generate('format' => 1, 'tool' => tool, 'version' => version, 'stage' => 'trial',
                           'trial_digest' => trial_digest, 'useful' => true)
      ensure
        release_writer_lock(lock)
      end
    end

    def walk_home_entries_in!(base, rel_paths)
      return walk_home_entries_in_local!(base, rel_paths) if account_context?
      checked_account_entries(run_as_account { walk_home_entries_in_local!(base, rel_paths) }, rel_paths)
    end

    def walk_home_entries_in_local!(base, rel_paths)
      entries = []
      rel_paths.sort.each do |rel|
        abs = File.join(base, rel)
        st = lstat_or_nil(abs)
        next unless st
        raise unsafe!("symlink in the trial data at #{rel}") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} in the trial data must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link in the trial data") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, File.basename(rel))
          entries << entry_for(abs, rel, st)
        else
          entries << entry_for(abs, rel, st)
          walk_trial_dir!(abs, rel, entries)
        end
      end
      entries.sort_by { |e| e['path'] }
    end

    def walk_trial_dir!(dir, rel_dir, entries)
      Dir.children(dir).sort.each do |name|
        path = File.join(dir, name)
        rel = rel_dir + '/' + name
        st = File.lstat(path)
        raise unsafe!("symlink in the trial data at #{rel}") if st.symlink?
        raise unsafe!("#{rel} is not a plain file or folder") unless st.directory? || st.file?
        raise unsafe!("#{rel} in the trial folder must belong to the tool account") unless st.uid == @account_uid
        if st.file?
          raise unsafe!("#{rel} is a hard link in the trial folder") if st.nlink > 1
          ensure_no_data_executable!(st, rel)
          ensure_no_open_journal!(st, rel, name)
          entries << entry_for(path, rel, st)
        else
          entries << entry_for(path, rel, st)
          walk_trial_dir!(path, rel, entries)
        end
      end
    end

    def discover_program!(tool, version)
      dir = File.join(@root, 'tools', tool, version)
      direct = File.join(dir, tool)
      dst = lstat_or_nil(direct)
      return direct if dst && dst.file?
      bin = File.join(dir, 'bin', tool)
      bst = lstat_or_nil(bin)
      return bin if bst && bst.file?
      entries = tool_entries_for(version, tool).select { |e| e['type'] == 'file' && (e['mode'] & 0o111) != 0 }
      raise unsafe!("#{tool}@#{version} has no executable program for the trial") if entries.empty?
      File.join(dir, entries.first['path'])
    end

    def run_trial_check!(tool, version, check_path, trial_home, trial_data, trial_tmp)
      env = {
        'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin',
        'HOME' => trial_home,
        'TMPDIR' => trial_tmp,
        'UG_TRIAL_TOOL_DIR' => File.join(@root, 'tools', tool, version),
        'UG_TRIAL_PROGRAM' => discover_program!(tool, version),
        'UG_TRIAL_DATA' => trial_data,
        'UG_TRIAL_HOME' => trial_home,
        'UG_TRIAL_VERSION' => version
      }
      run_command_captured!(check_path, [], env, trial_home)
    end

    def run_program_check!(program, _version, trial_home, trial_tmp)
      env = { 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin', 'HOME' => trial_home, 'TMPDIR' => trial_tmp }
      run_command_captured!(program, ['--version'], env, trial_home)
    end

    def run_command_captured!(program, args, env, chdir)
      out_path = nil
      out_io = nil
      loop do
        out_path = File.join(store, ".out.#{Process.pid}.#{rand(1_000_000)}")
        begin
          out_io = File.open(out_path, File::RDWR | File::CREAT | File::EXCL | File::NOFOLLOW, 0o600)
          out_io.binmode
          break
        rescue Errno::EEXIST
          next
        end
      end
      argv = if @root_mode
               ['/usr/bin/sudo', '-n', '-u', @account_name, '--', '/usr/bin/env', '-i'] +
                 env.map { |k, v| "#{k}=#{v}" } +
                 ['/bin/sh', '-c', 'cd "$HOME" || exit 125; exec "$@"', 'sh', program] + args
             else
               [program] + args
             end
      pid = nil
      begin
        if @root_mode
          pid = Process.spawn(*argv, chdir: @root, in: File::NULL, out: out_io, err: [:child, :out], unsetenv_others: true)
        else
          pid = Process.spawn(env, *argv, chdir: chdir, in: File::NULL, out: out_io, err: [:child, :out], unsetenv_others: true, pgroup: true)
        end
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TRIAL_SECONDS
        status = nil
        loop do
          _, st = Process.wait2(pid, Process::WNOHANG)
          if st
            status = st
            break
          end
          if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
            begin
              Process.kill('KILL', -pid)
            rescue StandardError
              begin
                Process.kill('KILL', pid)
              rescue StandardError
                nil
              end
            end
            begin
              Process.wait2(pid)
            rescue StandardError
              nil
            end
            return [124, '']
          end
          sleep 0.05
        end
        rc = status.exitstatus || (128 + status.termsig.to_i)
        out = begin
          out_io.rewind
          out_io.read(MAX_OUTPUT) || ''
        rescue SystemCallError
          ''
        end
        [rc, out.to_s]
      rescue SystemCallError
        [77, '']
      ensure
        begin
          out_io.close if out_io && !out_io.closed?
        rescue StandardError
          nil
        end
        begin
          File.unlink(out_path) if out_path && exists_lstat?(out_path)
        rescue SystemCallError
          nil
        end
      end
    end

    def accept_action(opts)
      tool = validate_tool!(opts[:tool])
      version = validate_version!(opts[:version])
      @tool = tool
      state = load_state
      ts = state['tools'][tool]
      unless ts.is_a?(Hash) && ts['pending'].is_a?(Hash) && ts['pending']['stage'] == 'trial'
        raise refused!("useful result: complete the trial and reopen #{tool}@#{version} before accepting", 'complete the reopen trial')
      end
      pending = ts['pending']
      unless pending['version'] == version
        raise refused!("useful result: the pending trial is #{pending['version']}, not #{version}", 'complete the reopen trial')
      end
      if opts[:confirm].to_s.empty? || opts[:confirm] != pending['trial_digest']
        raise refused!("owner acceptance: record explicit owner acceptance of the exact trial #{pending['trial_digest']}", 'record explicit owner acceptance')
      end
      decls = declarations(tool)
      if decls[:config_commit] != pending['config_commit'] || decls[:config_digest] != pending['config_digest']
        raise settings!('the protected config revision changed during the trial; resolve it before accepting')
      end
      lock = acquire_writer_lock!(tool, !pending['stateless'])
      begin
        pair_slot = pending['from_pair'] || active_pair_slot(ts, pending['from_version'])
        raise snapshot_bad!("snapshot verification: no protected pair for #{pending['from_version']}", 77) unless pair_slot
        pair = verify_pair!(pair_slot, tool)
        candidate_entries = tool_entries_for(version, tool)
        unless digest_entries(candidate_entries) == pending['tool_digest']
          raise unsafe!("integrity: #{tool}@#{version} changed after its trial", 'reinstall the exact release')
        end
        trial_data = File.join(trial_root, tool, version, 'data')
        trial_entries = if pending['stateless']
                          []
                        else
                          walk_home_entries_in!(trial_data, decls[:rel_paths])
                        end
        if !pending['stateless'] && digest_entries(trial_entries) != pending['trial_data_digest']
          raise refused!('useful result: the recorded trial data is missing or changed', 'complete the reopen trial')
        end
        accepted_before = ts['accepted']
        unless accepted_before.is_a?(Hash) && accepted_before['version'] == pending['from_version']
          raise snapshot_bad!('snapshot verification: the accepted record is missing', 1)
        end
        if !pending['stateless']
          live = walk_home_entries(decls[:rel_paths])
          unless digest_entries(live) == pair['data_digest']
            raise snapshot_bad!('data mismatch: the production data changed during the trial; keep starts blocked', 77)
          end
        end
        pairs = ts['pairs'].is_a?(Array) ? ts['pairs'] : []
        keep = pairs.find { |p| p.is_a?(Hash) && p['slot'] == pair_slot }
        keep ||= { 'version' => pending['from_version'], 'slot' => pair_slot, 'pair_digest' => pair['pair_digest'],
                   'tool_digest' => pair['tool_digest'], 'data_digest' => pair['data_digest'] }
        prune_slots = pairs.map { |p| p.is_a?(Hash) ? p['slot'] : nil }.compact.reject { |s| s == pair_slot }
        access = {
          'account_uid' => @account_uid,
          'account_gid' => @account_gid,
          'paths' => decls[:rel_paths]
        }
        accepted = {
          'version' => version,
          'tool_digest' => pending['tool_digest'],
          'data_digest' => pending['stateless'] ? digest_entries([]) : pending['trial_data_digest'],
          'config_commit' => pending['config_commit'],
          'config_digest' => pending['config_digest'],
          'external_plan_digest' => decls[:external_plan_digest],
          'dependencies' => pending['dependencies'] || [],
          'stateless' => pending['stateless'] == true,
          'access' => access,
          'accepted_at' => iso
        }
        promote = nil
        unless pending['stateless']
          promote = {
            'trial_slot' => version,
            'version' => version,
            'trial_data_digest' => pending['trial_data_digest'],
            'paths' => decls[:rel_paths]
          }
        end
        ts['accepted'] = accepted
        ts['running'] = version
        ts['pairs'] = [keep]
        ts['pending'] = nil
        ts['held'] = nil
        ts['blocked'] = nil
        ts['cleanup'] = {
          'keep_slot' => pair_slot,
          'keep_version' => pending['from_version'],
          'prune_slots' => prune_slots,
          'accepted_version' => version,
          'decision_at' => iso,
          'promote' => promote
        }
        save_state(state)
        test_stop!('acceptance')
        finish_cleanup!(tool, ts, state)
        puts JSON.generate('format' => 1, 'tool' => tool, 'version' => version, 'stage' => 'accepted',
                           'pairs' => [keep['version']])
      ensure
        release_writer_lock(lock)
      end
    end

    def finish_cleanup!(tool, ts, state)
      cleanup = ts['cleanup']
      return unless cleanup.is_a?(Hash)
      @tool = tool
      if cleanup['promote'].is_a?(Hash) && !cleanup['promote'].empty?
        promote = cleanup['promote']
        version = promote['version']
        trial_data = File.join(trial_root, tool, version, 'data')
        entries = walk_home_entries_in!(trial_data, promote['paths'])
        unless digest_entries(entries) == promote['trial_data_digest']
          ts['blocked'] = { 'reason' => 'promote-failed', 'stage' => 'accepted', 'at' => iso }
          save_state(state)
          raise UG::Error.new(1, 'promote-failed',
                              "restore failed: the accepted trial data for #{tool}@#{version} is missing or changed",
                              'keep starts blocked and report the failed step')
        end
        begin
          deploy_data_entries!(promote['paths'], trial_data, entries)
        rescue UG::Error => e
          ts['blocked'] = { 'reason' => e.message, 'stage' => 'accepted', 'at' => iso }
          save_state(state)
          raise UG::Error.new(1, 'promote-failed',
                              "restore failed: cannot promote the accepted trial data: #{e.message}",
                              'keep starts blocked and report the failed step')
        rescue SystemCallError => e
          ts['blocked'] = { 'reason' => e.message, 'stage' => 'accepted', 'at' => iso }
          save_state(state)
          raise UG::Error.new(1, 'promote-failed',
                              "restore failed: cannot promote the accepted trial data: #{e.message}",
                              'keep starts blocked and report the failed step')
        end
        switch_current(tool, version)
        ts['running'] = version
        cleanup['promote'] = nil
        save_state(state)
      end
      prune = cleanup['prune_slots'].is_a?(Array) ? cleanup['prune_slots'] : []
      prune.each do |slot|
        next unless slot.is_a?(String) && !slot.empty?
        begin
          pair_dir = pair_path(slot, tool)
          if exists_lstat?(pair_dir)
            moved = File.join(pairs_dir, tool, ".pruning-#{slot}-#{Process.pid}-#{rand(1_000_000)}")
            File.rename(pair_dir, moved)
            test_stop!('prune')
            remove_managed_tree!(moved)
          end
          pdir = File.join(pairs_dir, tool)
          if exists_lstat?(pdir)
            Dir.children(pdir).sort.each do |name|
              next unless name.start_with?(".pruning-#{slot}-")
              remove_managed_tree!(File.join(pdir, name))
            end
          end
        rescue UG::Error => e
          raise cleanup_failed!(e.message)
        rescue SystemCallError => e
          raise cleanup_failed!(e.message)
        end
      end
      ts['cleanup'] = nil
      ts['blocked'] = nil
      save_state(state)
    end

    def cleanup_failed!(detail)
      UG::Error.new(1, 'cleanup-failed',
                    "cleanup failed for the superseded recovery pair: #{detail}; the extra copy is kept",
                    'free space or retry cleanup')
    end

    def revert_action(opts)
      tool = validate_tool!(opts[:tool])
      @tool = tool
      state = load_state
      ts = state['tools'][tool]
      unless ts.is_a?(Hash) && ts['pending'].is_a?(Hash)
        raise refused!("no trial is pending for #{tool}")
      end
      pending = ts['pending']
      if opts[:version]
        version = validate_version!(opts[:version])
        unless pending['version'] == version
          raise refused!("the pending selection for #{tool} is #{pending['version']}, not #{version}")
        end
      end
      lock = acquire_writer_lock!(tool, !pending['stateless'])
      begin
        pair_slot = pending['from_pair'] || active_pair_slot(ts, pending['from_version'])
        pair_record = nil
        begin
          if pair_slot
            pair_record = verify_pair!(pair_slot, tool)
          else
            verify_live_matches_accepted!(tool, ts, pending)
          end
        rescue UG::Error => e
          block_tool!(ts, state, e.message, 'restoring')
          raise
        end
        if pending['trial_slot'] && exists_lstat?(File.join(trial_root, tool, pending['version']))
          preserve_failed!(tool, pending, ts, state)
        end
        unless pending['stage'] == 'reverting' || pair_record.nil?
          begin
            verify_live_data_matches_snapshot!(pair_record, pending)
          rescue UG::Error => e
            block_tool!(ts, state, e.message, 'restoring')
            raise
          end
        end
        ts['blocked'] = { 'reason' => 'restoring', 'stage' => 'restoring', 'at' => iso }
        pending['stage'] = 'reverting'
        save_state(state)
        test_stop!('rollback')
        restore_from_pair_or_live!(tool, ts, state, pending, pair_slot)
        puts JSON.generate('format' => 1, 'tool' => tool, 'stage' => 'reverted',
                           'version' => pending['from_version'], 'held' => pending['version'])
      ensure
        release_writer_lock(lock)
      end
    end

    def verify_live_matches_accepted!(tool, ts, pending)
      accepted = ts['accepted']
      raise snapshot_bad!('snapshot verification: the accepted record is missing', 1) unless accepted.is_a?(Hash)
      current = current_version(tool)
      unless current == accepted['version']
        raise snapshot_bad!('snapshot verification: the live version does not match the accepted version', 77)
      end
      entries = tool_entries_for(accepted['version'], tool)
      unless digest_entries(entries) == accepted['tool_digest']
        raise snapshot_bad!('snapshot verification: the live tool does not match the accepted record', 77)
      end
      return if pending['stateless']
      paths = accepted.dig('access', 'paths') || pending['rel_paths'] || []
      live = walk_home_entries(paths)
      unless digest_entries(live) == accepted['data_digest']
        raise snapshot_bad!('snapshot verification: the live data does not match the accepted record', 77)
      end
    end

    def verify_live_data_matches_snapshot!(pair_record, pending)
      return if pending['stateless'] || pair_record['stateless'] == true
      access = pair_record['access']
      paths = access.is_a?(Hash) ? access['paths'] : nil
      paths = pending['rel_paths'] unless paths.is_a?(Array)
      live = walk_home_entries(paths || [])
      unless digest_entries(live) == pair_record['data_digest']
        raise snapshot_bad!('data mismatch: the live data changed after the protected snapshot; keep starts blocked and report the failed step', 77)
      end
    end

    def preserve_failed!(tool, pending, ts, _state)
      version = pending['version']
      trial_dir = File.join(trial_root, tool, version)
      return unless exists_lstat?(trial_dir)
      @tool = tool
      tool_entries = tool_entries_for(version, tool)
      data_entries = if pending['stateless']
                       []
                     else
                       begin
                         walk_home_entries_in!(File.join(trial_dir, 'data'), pending['rel_paths'] || [])
                       rescue UG::Error => e
                         if e.code == 2 && e.message.start_with?('consistent:')
                           remove_trial_dir!(trial_dir) if exists_lstat?(trial_dir)
                           return
                         end
                         raise
                       end
                     end
      parent = File.join(failed_dir, tool)
      Dir.mkdir(parent, 0o700) unless exists_lstat?(parent)
      File.chmod(0o700, parent)
      partial = File.join(parent, ".partial-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(partial, 0o700)
      begin
        tool_dst = File.join(partial, 'tool')
        Dir.mkdir(tool_dst, 0o700)
        copy_entries!(File.join(@root, 'tools', tool, version), tool_entries, tool_dst,
                      mode_for: ->(entry) { (entry['mode'] & 0o111) != 0 ? 0o500 : 0o400 })
        data_dst = File.join(partial, 'data')
        Dir.mkdir(data_dst, 0o700)
        unless pending['stateless']
          if @root_mode
            copy_account_tree_into_root!(File.join(trial_dir, 'data'), data_entries, data_dst,
                                         file_mode_for: ->(entry) { entry['mode'] },
                                         dir_mode_for: ->(entry) { entry['mode'] })
          else
            copy_data_from_tree!(File.join(trial_dir, 'data'), data_entries, data_dst,
                                 uid: trusted_uid, gid: trusted_gid)
          end
        end
        record = {
          'format' => 1,
          'tool' => tool,
          'version' => version,
          'tool_digest' => digest_entries(tool_entries),
          'data_digest' => digest_entries(data_entries),
          'tool_entries' => tool_entries,
          'data_entries' => data_entries,
          'rejected_at' => iso,
          'trial_digest' => pending['trial_digest']
        }
        digest = Digest::SHA256.hexdigest(JSON.generate(record.values_at('tool', 'version', 'tool_digest', 'data_digest')))
        record['failed_digest'] = digest
        write_atomic(File.join(partial, 'failed.json'), JSON.generate(record) + "\n", 0o400)
        seal_tree!(partial)
        slot = "failed-#{version}-#{digest[0, 12]}"
        final = File.join(parent, slot)
        if exists_lstat?(final)
          begin
            remove_managed_tree!(partial)
          rescue UG::Error
            nil
          end
        else
          File.rename(partial, final)
        end
        partial = nil
        failed = ts['failed'].is_a?(Array) ? ts['failed'] : []
        unless failed.any? { |f| f.is_a?(Hash) && f['slot'] == slot }
          failed << { 'version' => version, 'slot' => slot, 'at' => iso, 'trial_digest' => pending['trial_digest'] }
        end
        ts['failed'] = failed
        remove_trial_dir!(trial_dir) if exists_lstat?(trial_dir)
      rescue UG::Error
        remove_managed_tree!(partial) if partial && exists_lstat?(partial)
        raise
      rescue SystemCallError => e
        remove_managed_tree!(partial) if partial && exists_lstat?(partial)
        raise unsafe!("preserve failed trial work: #{e.message}; the previous pair was not changed")
      end
    end

    def restore_from_pair_or_live!(tool, ts, state, pending, pair_slot)
      @tool = tool
      previous_version = pending['from_version']
      rejected_version = pending['version']
      record = nil
      if pair_slot
        record = verify_pair!(pair_slot, tool)
        previous_version = record['version']
      end
      begin
        if record
          restore_tool_version!(tool, record, pair_slot)
          if pending['stateless']
            live_entries = []
          else
            paths = record.dig('access', 'paths') || pending['rel_paths'] || []
            deploy_data_entries!(paths, File.join(pair_path(pair_slot, tool), 'data'), record['data_entries'])
            live_entries = walk_home_entries(paths)
          end
          unless record['stateless'] || digest_entries(live_entries) == record['data_digest']
            raise snapshot_bad!('data mismatch: the restored data does not match the protected snapshot', 77)
          end
          switch_current(tool, previous_version)
          current = current_version(tool)
          raise snapshot_bad!('snapshot verification: the switched version is not the restored pair', 77) unless current == previous_version
          accepted = {
            'version' => previous_version,
            'tool_digest' => record['tool_digest'],
            'data_digest' => record['data_digest'],
            'config_commit' => record['config_commit'],
            'config_digest' => record['config_digest'],
            'external_plan_digest' => record['external_plan_digest'],
            'dependencies' => record['dependencies'],
            'stateless' => record['stateless'] == true,
            'access' => record['access'],
            'accepted_at' => iso
          }
        else
          accepted = ts['accepted']
          previous_version = accepted['version']
          switch_current(tool, previous_version)
        end
        ts['accepted'] = accepted
        ts['running'] = previous_version
        ts['pending'] = nil
        ts['held'] = { 'version' => rejected_version, 'at' => iso, 'reason' => 'rejected' }
        ts['blocked'] = nil
        save_state(state)
      rescue UG::Error => e
        ts['blocked'] = { 'reason' => e.message, 'stage' => 'restoring', 'at' => iso }
        save_state(state) rescue nil
        raise if e.code == 77
        raise UG::Error.new(1, 'restore-failed', "restore failed: #{e.message}", 'keep starts blocked and report the failed step')
      rescue SystemCallError => e
        ts['blocked'] = { 'reason' => e.message, 'stage' => 'restoring', 'at' => iso }
        save_state(state) rescue nil
        raise UG::Error.new(1, 'restore-failed', "restore failed: #{e.message}", 'keep starts blocked and report the failed step')
      end
    end

    def restore_tool_version!(tool, record, pair_slot)
      version = record['version']
      dir = File.join(@root, 'tools', tool)
      fst = lstat_or_nil(dir)
      raise unsafe!("#{dir} must be a protected tool folder") unless fst && protected_dir?(fst, dir)
      target = File.join(dir, version)
      existing = lstat_or_nil(target)
      if existing && existing.directory? && !existing.symlink?
        begin
          entries = tool_entries_for(version, tool)
          return if digest_entries(entries) == record['tool_digest']
        rescue UG::Error
          nil
        end
      end
      remove_managed_tree!(target) if exists_lstat?(target)
      staged = File.join(dir, ".restore-#{version}-#{Process.pid}-#{rand(1_000_000)}")
      Dir.mkdir(staged, 0o700)
      begin
        copy_entries!(File.join(pair_path(pair_slot, tool), 'tool'), record['tool_entries'], staged,
                      mode_for: ->(entry) { entry['mode'] },
                      dir_mode_for: ->(entry) { entry['mode'] })
        staged_entries = tree_entries!(staged, max_bytes: MAX_TOOL_FILE)
        unless content_entries(staged_entries) == content_entries(record['tool_entries'])
          raise snapshot_bad!('snapshot verification: restored tool bytes do not match the protected pair', 77)
        end
        File.rename(staged, target)
        staged = nil
      ensure
        remove_managed_tree!(staged) if staged && exists_lstat?(staged)
      end
      actual = tool_entries_for(version, tool)
      unless digest_entries(actual) == record['tool_digest']
        raise snapshot_bad!('snapshot verification: restored tool does not match the protected pair', 77)
      end
    end

    def deploy_data_entries!(rel_paths, source_root, entries)
      if @root_mode && !@in_account
        if source_root.start_with?(trial_root + '/')
          return run_as_account { deploy_data_entries_local!(rel_paths, source_root, entries) }
        end
        return deploy_data_entries_from_root!(rel_paths, source_root, entries)
      end
      deploy_data_entries_local!(rel_paths, source_root, entries)
    end

    def deploy_data_entries_local!(rel_paths, source_root, entries)
      canonical = entries.sort_by { |e| e['path'] }
      entries = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      rel_paths.sort.each do |rel|
        check_home_paths!(rel, include_leaf: false)
        dest = File.join(@home, rel)
        st = lstat_or_nil(dest)
        if st
          raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
          validate_no_symlinks!(dest, rel)
          remove_any!(dest)
        end
        parent = File.dirname(dest)
        mkdir_parents_for_account!(File.dirname(rel)) unless exists_lstat?(parent)
        subset = entries.select { |e| e['path'] == rel || e['path'].start_with?(rel + '/') }
        next if subset.empty?
        subset.each do |entry|
          dst = File.join(@home, entry['path'])
          if entry['type'] == 'dir'
            Dir.mkdir(dst) unless exists_lstat?(dst)
            File.chmod(0o700, dst)
            chown_if_root!(dst, entry['uid'], entry['gid'])
          else
            parent_dir = File.dirname(dst)
            Dir.mkdir(parent_dir) unless exists_lstat?(parent_dir)
            File.chmod(0o700, parent_dir)
            chown_if_root!(parent_dir, entry['uid'], entry['gid'])
            copy_file_verified!(File.join(source_root, entry['path']), dst, entry['sha256'], entry['size'],
                                mode: entry['mode'], uid: entry['uid'], gid: entry['gid'])
          end
        end
        subset.select { |e| e['type'] == 'dir' }.reverse.each do |entry|
          dst = File.join(@home, entry['path'])
          File.chmod(entry['mode'], dst)
          chown_if_root!(dst, entry['uid'], entry['gid'])
        end
      end
      live = walk_home_entries(rel_paths)
      unless digest_entries(live) == digest_entries(canonical)
        raise snapshot_bad!('data mismatch: the restored data does not match the protected pair', 77)
      end
    end

    def stream_root_entry_to_account!(src, entry, data_w)
      lst = File.lstat(src)
      unless lst.file? && !lst.symlink?
        raise snapshot_bad!("snapshot verification: #{src} is not a plain file", 77)
      end
      digest = Digest::SHA256.new
      size = 0
      File.open(src, File::RDONLY | File::NOFOLLOW) do |inp|
        st = inp.stat
        unless st.file? && st.dev == lst.dev && st.ino == lst.ino
          raise snapshot_bad!("snapshot verification: #{src} changed while copying", 77)
        end
        buf = ''
        while inp.read(65_536, buf)
          if size + buf.bytesize > entry['size'].to_i
            raise snapshot_bad!("snapshot verification: #{src} changed while copying", 77)
          end
          digest.update(buf)
          write_all_bytes(data_w, buf)
          size += buf.bytesize
        end
      end
      if size != entry['size'].to_i || digest.hexdigest != entry['sha256']
        raise snapshot_bad!("snapshot verification: #{src} changed while copying", 77)
      end
    end

    def copy_stream_to_account_file!(data_r, dst, size, mode, sha, rel)
      digest = Digest::SHA256.new
      remaining = size
      File.open(dst, File::WRONLY | File::CREAT | File::TRUNC | File::NOFOLLOW, 0o600) do |out|
        while remaining > 0
          chunk = data_r.read([65_536, remaining].min)
          raise snapshot_bad!("snapshot verification: #{rel} copy ended early", 77) if chunk.nil? || chunk.empty?
          out.write(chunk)
          digest.update(chunk)
          remaining -= chunk.bytesize
        end
        out.flush
        out.fsync
      end
      if digest.hexdigest != sha
        raise snapshot_bad!("snapshot verification: #{rel} does not match the recorded digest", 77)
      end
      File.chmod(mode, dst)
    end

    def deploy_data_entries_child!(rel_paths, entries, canonical, ctl_w, data_r)
      rel_paths.sort.each do |rel|
        check_home_paths!(rel, include_leaf: false)
        dest = File.join(@home, rel)
        st = lstat_or_nil(dest)
        if st
          raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path") if st.symlink?
          validate_no_symlinks!(dest, rel)
          remove_any!(dest)
        end
        parent = File.dirname(dest)
        mkdir_parents_for_account!(File.dirname(rel)) unless exists_lstat?(parent)
        subset = entries.select { |e| e['path'] == rel || e['path'].start_with?(rel + '/') }
        next if subset.empty?
        subset.each do |entry|
          dst = File.join(@home, entry['path'])
          if entry['type'] == 'dir'
            Dir.mkdir(dst) unless exists_lstat?(dst)
            File.chmod(0o700, dst)
          else
            unless entry['uid'] == @account_uid && entry['gid'] == @account_gid
              raise unsafe!("the snapshot entry #{entry['path']} belongs to another user")
            end
            parent_dir = File.dirname(dst)
            Dir.mkdir(parent_dir) unless exists_lstat?(parent_dir)
            File.chmod(0o700, parent_dir)
            ctl_w.puts(JSON.generate([:file, entry['path']]))
            copy_stream_to_account_file!(data_r, dst, entry['size'].to_i, entry['mode'], entry['sha256'], entry['path'])
          end
        end
        subset.select { |e| e['type'] == 'dir' }.reverse.each do |entry|
          dst = File.join(@home, entry['path'])
          File.chmod(entry['mode'], dst)
        end
      end
      live = walk_home_entries_local(rel_paths)
      unless digest_entries(live) == digest_entries(canonical)
        raise snapshot_bad!('data mismatch: the restored data does not match the protected pair', 77)
      end
    end

    def deploy_data_entries_from_root!(rel_paths, source_root, entries)
      canonical = entries.sort_by { |e| e['path'] }
      ordered = entries.sort_by { |e| [e['path'].split('/').length, e['path']] }
      ctl_r, ctl_w = IO.pipe
      data_r, data_w = IO.pipe
      pid = fork do
        data_w.close
        ctl_r.close
        begin
          prepare_account_child!
          deploy_data_entries_child!(rel_paths, ordered, canonical, ctl_w, data_r)
          ctl_w.puts(JSON.generate([:done]))
        rescue Exception => error
          begin
            ctl_w.puts(JSON.generate(account_error_payload(error)))
          rescue StandardError
            nil
          end
        ensure
          begin
            ctl_w.close
          rescue StandardError
            nil
          end
          begin
            data_r.close
          rescue StandardError
            nil
          end
        end
        exit!(0)
      end
      ctl_w.close
      data_r.close
      begin
        loop do
          message = read_account_message(ctl_r)
          case message[0]
          when 'file'
            rel = message[1]
            entry = ordered.find { |e| e['path'] == rel && e['type'] == 'file' }
            raise unsafe!('the account helper requested an unknown file') unless entry
            stream_root_entry_to_account!(File.join(source_root, rel), entry, data_w)
          when 'done'
            break
          else
            raise_account_payload(message)
          end
        end
      ensure
        [ctl_r, data_w].each do |io|
          begin
            io.close
          rescue StandardError
            nil
          end
        end
        begin
          Process.wait2(pid)
        rescue StandardError
          nil
        end
      end
    end

    def validate_no_symlinks!(path, rel)
      st = File.lstat(path)
      if st.symlink?
        raise unsafe!("symlink in the data boundary at #{rel}; replace it with a real path")
      elsif st.directory?
        Dir.children(path).sort.each { |child| validate_no_symlinks!(File.join(path, child), rel + '/' + child) }
      end
    end

    def mkdir_parents_for_account!(rel_dir)
      current = @home
      rel_dir.split('/').each do |part|
        current = File.join(current, part)
        st = lstat_or_nil(current)
        if st
          raise unsafe!("symlink at #{current}; replace it with a real path") if st.symlink?
          raise unsafe!("#{current} must be a plain folder") unless st.directory?
          raise unsafe!("#{current} must belong to the tool account") unless st.uid == @account_uid
        else
          Dir.mkdir(current, 0o700)
          File.chmod(0o700, current)
          chown_if_root!(current, @account_uid, @account_gid)
        end
      end
    end

    def recover_action(opts)
      state = load_state
      tools = opts[:tool] ? [validate_tool!(opts[:tool])] : state['tools'].keys.sort
      summary = []
      tools.each do |tool|
        ts = state['tools'][tool]
        next unless ts.is_a?(Hash)
        if opts[:tool].nil?
          with_tool_lock(tool) { recover_tool!(tool, ts, state, summary) }
        else
          recover_tool!(tool, ts, state, summary)
        end
      end
      puts JSON.generate('format' => 1, 'tools' => summary)
    end

    def recover_tool!(tool, ts, state, summary)
        @tool = tool
        if ts['cleanup'].is_a?(Hash)
          stateful = !(ts['accepted'].is_a?(Hash) && ts['accepted']['stateless'] == true)
          lock = acquire_writer_lock!(tool, stateful)
          begin
            finish_cleanup!(tool, ts, state)
          ensure
            release_writer_lock(lock)
          end
          summary << { 'tool' => tool, 'stage' => 'cleanup' }
          return
        end
        pending = ts['pending']
        unless pending.is_a?(Hash)
          summary << { 'tool' => tool, 'stage' => ts['blocked'].is_a?(Hash) ? 'blocked' : 'clean' }
          return
        end
        lock = acquire_writer_lock!(tool, !pending['stateless'])
        begin
          pair_slot = pending['from_pair']
          if pair_slot
            pair_record = nil
            begin
              pair_record = verify_pair!(pair_slot, tool)
            rescue UG::Error => e
              block_tool!(ts, state, e.message, 'restoring')
              raise
            end
            if pending['trial_slot'] && exists_lstat?(File.join(trial_root, tool, pending['version']))
              preserve_failed!(tool, pending, ts, state)
            end
            unless pending['stage'] == 'reverting'
              begin
                verify_live_data_matches_snapshot!(pair_record, pending)
              rescue UG::Error => e
                block_tool!(ts, state, e.message, 'restoring')
                raise
              end
            end
            ts['blocked'] = { 'reason' => 'recovering', 'stage' => 'restoring', 'at' => iso }
            pending['stage'] = 'reverting'
            save_state(state)
            restore_from_pair_or_live!(tool, ts, state, pending, pair_slot)
            summary << { 'tool' => tool, 'stage' => 'restored', 'version' => pending['from_version'] }
          else
            begin
              verify_live_matches_accepted!(tool, ts, pending)
            rescue UG::Error => e
              block_tool!(ts, state, e.message, 'recovering')
              raise
            end
            if pending['trial_slot'] && exists_lstat?(File.join(trial_root, tool, pending['version']))
              preserve_failed!(tool, pending, ts, state)
            end
            remove_partials!(tool)
            staging_target = File.join(staging_dir, tool, pending['version'])
            remove_managed_tree!(staging_target) if exists_lstat?(staging_target)
            ts['pending'] = nil
            ts['held'] = { 'version' => pending['version'], 'at' => iso, 'reason' => 'interrupted' }
            ts['blocked'] = nil
            save_state(state)
            summary << { 'tool' => tool, 'stage' => 'held', 'version' => pending['from_version'] }
          end
        ensure
          release_writer_lock(lock)
        end
    end

    def remove_partials!(tool)
      pdir = File.join(pairs_dir, tool)
      return unless exists_lstat?(pdir)
      Dir.children(pdir).sort.each do |name|
        next unless name.start_with?('.partial-')
        remove_managed_tree!(File.join(pdir, name))
      end
    end

    def resolve_action(opts)
      tool = validate_tool!(opts[:tool])
      state = load_state
      ts = state['tools'][tool]
      unless ts.is_a?(Hash) && ts['held'].is_a?(Hash)
        raise refused!("no held selection is recorded for #{tool}")
      end
      version = ts['held']['version']
      if opts[:version]
        want = validate_version!(opts[:version])
        unless want == version
          raise refused!("the held selection for #{tool} is #{version}, not #{want}")
        end
      end
      ts['held'] = nil
      save_state(state)
      puts JSON.generate('format' => 1, 'tool' => tool, 'resolved' => version)
    end

    def verify_action(opts)
      tool = validate_tool!(opts[:tool])
      @tool = tool
      state = load_state
      ts = state['tools'][tool]
      raise settings!("no accepted pair is recorded for #{tool}; prepare it first") unless ts.is_a?(Hash) && ts['accepted'].is_a?(Hash)
      if ts['pending'].is_a?(Hash) || ts['cleanup'].is_a?(Hash)
        raise refused!("a trial or cleanup is pending for #{tool}; finish it before verifying the accepted pair")
      end
      accepted = ts['accepted']
      current = current_version(tool)
      unless current == accepted['version']
        raise snapshot_bad!('data mismatch: binary-only revert refused; the program and data do not match the accepted pair', 77)
      end
      entries = tool_entries_for(accepted['version'], tool)
      unless digest_entries(entries) == accepted['tool_digest']
        raise snapshot_bad!('integrity: the active tool bytes do not match the accepted pair', 77)
      end
      paths = accepted.dig('access', 'paths') || []
      live_digest = accepted['stateless'] ? digest_entries([]) : digest_entries(walk_home_entries(paths))
      unless live_digest == accepted['data_digest']
        raise snapshot_bad!('data mismatch: the active data does not match the accepted pair', 77)
      end
      puts JSON.generate('format' => 1, 'tool' => tool, 'version' => current,
                         'tool_digest' => accepted['tool_digest'], 'data_digest' => accepted['data_digest'])
    end

    def validate_tool!(value)
      unless value.is_a?(String) && NAME_RE.match?(value)
        raise UG::Error.new(64, 'usage', '--tool needs a valid tool name', 'call it as the message shows')
      end
      value
    end

    def validate_version!(value)
      unless value.is_a?(String) && VERSION_RE.match?(value) && !%w[current latest].include?(value.downcase)
        raise UG::Error.new(64, 'usage', '--version needs an exact version', 'call it as the message shows')
      end
      value
    end

    def validate_candidate_exists!(tool, version)
      dir = File.join(@root, 'tools', tool, version)
      st = lstat_or_nil(dir)
      raise settings!("the candidate #{tool}@#{version} is not installed in the tool store; install it without switching first") unless st
      raise unsafe!("#{dir} is not a protected version folder") unless protected_dir?(st, dir)
      tool_entries_for(version, tool)
    end

    def held?(state, tool, version)
      ts = state['tools'][tool]
      held = ts.is_a?(Hash) ? ts['held'] : nil
      held.is_a?(Hash) && held['version'] == version
    end

    def refined_held(tool, version)
      UG::Error.new(2, 'held-selection',
                    "rejected selection held for #{tool}@#{version}; resolve it explicitly",
                    'resolve the rejected selection explicitly')
    end

    def ensure_no_pending!(state)
      (state['tools'] || {}).each do |name, ts|
        next unless ts.is_a?(Hash) && ts['pending'].is_a?(Hash)
        pending = ts['pending']
        raise busy!("trial in progress for #{name}@#{pending['version']}; finish the trial decision",
                    'finish the trial decision')
      end
    end

    def ensure_no_cleanup!(state)
      (state['tools'] || {}).each do |name, ts|
        next unless ts.is_a?(Hash) && ts['cleanup'].is_a?(Hash)
        raise busy!("recovery cleanup pending for #{name}; finish the recovery step",
                    'finish the recovery step')
      end
    end

    def output_status(_action, opts)
      doc = self.class.read_metadata(@root)
      if opts[:json]
        puts JSON.generate(doc)
      else
        puts "recovery: #{doc['tools'].length} tool(s)"
        doc['tools'].each do |name, item|
          parts = []
          parts << "running #{item['running']}" if item['running']
          parts << "accepted #{item['accepted']}" if item['accepted']
          parts << "#{item['stage']} #{item['pending']}" if item['pending'] && item['stage']
          parts << "held #{item['held']}" if item['held']
          parts << 'cleanup pending' if item['cleanup_pending']
          parts << 'blocked' if item['blocked']
          puts "  #{name}: #{parts.join(', ')}"
        end
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  args = ARGV.dup
  if args == ['help', 'exits']
    puts File.read(File.expand_path('../lib/exit-codes', __dir__))
    exit 0
  end
  opts = { test_mode: false, json: false }
  positional = []
  need = lambda do |args_left, flag|
    value = args_left.shift
    UG::Recovery.usage("#{flag} needs a value") if value.nil? || value.empty?
    value
  end
  until args.empty?
    arg = args.shift
    case arg
    when '--root' then opts[:root] = need.call(args, arg)
    when '--home' then opts[:home] = need.call(args, arg)
    when '--store' then opts[:store] = need.call(args, arg)
    when '--test-mode' then opts[:test_mode] = true
    when '--json' then opts[:json] = true
    when '--tool' then opts[:tool] = need.call(args, arg)
    when '--version' then opts[:version] = need.call(args, arg)
    when '--confirm' then opts[:confirm] = need.call(args, arg)
    when '--test-free-bytes', '--free-bytes'
      value = need.call(args, arg)
      UG::Recovery.usage("#{arg} needs a whole number") unless value =~ /\A\d+\z/
      opts[:free_bytes] = value.to_i
    when '--test-stop-at'
      opts[:stop_at] = need.call(args, arg)
    when '--test-pause-at'
      opts[:pause_at] = need.call(args, arg)
    when '--test-pause-file'
      opts[:pause_file] = need.call(args, arg)
    when /\A--(root|home|store|tool|version|confirm|test-free-bytes|free-bytes)=(.*)\z/
      key = Regexp.last_match(1)
      value = Regexp.last_match(2)
      case key
      when 'root' then opts[:root] = value
      when 'home' then opts[:home] = value
      when 'store' then opts[:store] = value
      when 'tool' then opts[:tool] = value
      when 'version' then opts[:version] = value
      when 'confirm' then opts[:confirm] = value
      when 'test-free-bytes', 'free-bytes'
        UG::Recovery.usage('--test-free-bytes needs a whole number') unless value =~ /\A\d+\z/
        opts[:free_bytes] = value.to_i
      end
    when /\A--/
      UG::Recovery.usage("unknown option #{arg}")
    else
      positional << arg
    end
  end

  action = positional.shift
  if action.nil? || action.empty?
    UG::Recovery.usage('usage: ug-recover --root DIR <prepare|protect|try|accept|revert|recover|resolve|verify|status> [options]')
  end
  unless positional.empty?
    UG::Recovery.usage("unexpected argument #{positional.first}")
  end
  unless opts[:root]
    UG::Recovery.usage('--root needs a path')
  end
  if opts[:pause_at].nil? != opts[:pause_file].nil?
    UG::Recovery.usage('--test-pause-at and --test-pause-file must be given together')
  end

  begin
    if action == 'status'
      recovery = UG::Recovery.new(root: opts[:root], test_mode: false)
      recovery.output_status(action, opts)
      exit 0
    end
    unless %w[prepare protect try accept revert recover resolve verify].include?(action)
      UG::Recovery.usage("unknown command #{action}")
    end
    recovery = UG::Recovery.new(
      root: opts[:root],
      test_mode: opts[:test_mode],
      home: opts[:home],
      store: opts[:store],
      free_bytes: opts[:free_bytes],
      stop_at: opts[:stop_at],
      pause_at: opts[:pause_at],
      pause_file: opts[:pause_file]
    )
    recovery.authorize!
    recovery.validate_root!
    if %w[prepare protect try accept revert recover resolve].include?(action)
      lock_tool = opts[:tool] ? recovery.validate_tool!(opts[:tool]) : nil
      recovery.with_modify_locks(lock_tool) do
        recovery.ensure_store!
        case action
        when 'prepare' then recovery.prepare_action(opts)
        when 'protect' then recovery.protect_action(opts)
        when 'try' then recovery.try_action(opts)
        when 'accept' then recovery.accept_action(opts)
        when 'revert' then recovery.revert_action(opts)
        when 'recover' then recovery.recover_action(opts)
        when 'resolve' then recovery.resolve_action(opts)
        end
      end
    else
      recovery.ensure_store!
      recovery.verify_action(opts)
    end
  rescue UG::Error => e
    warn "ug-recover: #{e.message}; #{e.action}"
    exit e.code
  rescue StandardError => e
    warn "ug-recover: crashed: #{e.class}: #{e.message}"
    exit 70
  end
end
