require 'json'
require 'etc'
require 'shellwords'
require_relative 'process'
require_relative 'paths'
require_relative 'sync'
require_relative 'transaction'

module UG
  class Links
    FORMAT = 1
    SSH_TIMEOUT = 5
    MAX_REPLY = 65_536
    MAX_REQUEST = 4_194_304
    BACKUP_SUFFIX = '.before-underground'
    TEMP_PREFIX = '.ug-link-'
    LIVE_USER = 'ugagent'

    FAILURES = {
      'unsafe_path' => [77, 'link_path', 'a link path is not safe or one link lies inside another', 'use relative home targets and store paths without . or .. and without control characters; nothing was changed'],
      'unsafe_parent' => [77, 'link_parent', 'a parent folder of a link is not safe', 'remove the symlink or file at the parent path and run again; nothing was changed'],
      'unsafe_store' => [77, 'link_store', 'the protected store is not safe', 'run ug-setup to repair the program folder; nothing was changed'],
      'unsafe_root' => [77, 'link_root', 'the program folder is not safe', 'run ug-setup to repair the program folder; nothing was changed'],
      'unsafe_command' => [77, 'link_command', 'the agent link command is missing or unsafe', 'run ug-setup to install the command again; nothing was changed'],
      'unsafe_host_key' => [77, 'link_host_key', 'the pinned ssh host key is missing or unsafe', 'run ug-setup to install the pinned host key again; nothing was changed'],
      'identity' => [77, 'link_identity', 'the link command did not run as the agent account', 'check the agent account and its home; nothing was changed'],
      'bad_request' => [77, 'link_request', 'the link request was refused by the agent side', 'check the agent account and run again; nothing was changed'],
      'unsafe_conflict' => [77, 'link_conflict', 'a link target holds a file that cannot be handled safely', 'check the link target and its .before-underground backup; nothing was changed'],
      'wall' => [77, 'link_wall', 'the agent account can list a protected home folder', 'run ug-setup to close the walls; nothing was changed'],
      'io_error' => [1, 'link_failed', 'the links could not be updated and were put back', 'check the agent home and run again; nothing was changed'],
      'identity_key' => [78, 'link_key', 'no readable private key matches account.login_keys', 'put the private key beside the .pub file and run again'],
      'timeout' => [124, 'link_timeout', 'the link update took too long', 'check the agent account and run again'],
      'unreachable' => [69, 'link_ssh', 'the agent account did not answer over ssh', 'check the login key and the pinned host key, then run again'],
      'reply' => [69, 'link_reply', 'the agent account returned an invalid link result', 'check the agent account and run again']
    }.freeze
    RECEIVER_REASONS = %w[unsafe_path unsafe_parent unsafe_store identity bad_request unsafe_conflict wall io_error].freeze
    USER_RE = /\A[A-Za-z_][A-Za-z0-9._-]*\z/.freeze
    SSH_OPTIONS_HEAD = %w[
      BatchMode=yes ForwardAgent=no ForwardX11=no ClearAllForwardings=yes IdentitiesOnly=yes
    ].freeze
    SSH_OPTIONS_TAIL = %w[
      GlobalKnownHostsFile=/dev/null StrictHostKeyChecking=yes CheckHostIP=no UpdateHostKeys=no
      HostKeyAlgorithms=ssh-ed25519 ControlMaster=no ControlPath=none ControlPersist=no
      ProxyCommand=none ProxyJump=none PermitLocalCommand=no RequestTTY=no
      PasswordAuthentication=no PreferredAuthentications=publickey ConnectTimeout=5
      ConnectionAttempts=1 ServerAliveInterval=3 ServerAliveCountMax=2 LogLevel=ERROR
    ].freeze

    def self.failure(reason)
      code, id, text, action = FAILURES.fetch(reason)
      UG::Error.new(code, id, text, action)
    end

    def self.setting(text)
      UG::Error.new(78, 'link_setting', text, 'correct account.name, account.owner, account.folder and account.login_keys in the host settings')
    end

    def self.valid_user?(name)
      name.is_a?(String) && USER_RE.match?(name) && name != 'root'
    end

    def self.passwd(name)
      Etc.getpwnam(name)
    rescue StandardError
      nil
    end

    def self.relative_path?(path)
      Paths.plain_relative?(path)
    end

    def self.link_map_table(store, extra = {}, &allowed)
      prefixes = ["#{store}/current/", "#{store}/keys/"]
      valid_source = lambda do |source|
        prefix = prefixes.find { |p| source.start_with?(p) }
        prefix && allowed.call(source) && Paths.plain_relative?(source.delete_prefix(prefix))
      end
      {
        type: :map, required: true,
        key: { type: :string, pattern: Paths.method(:plain_relative?) },
        values: { type: :string, pattern: valid_source }
      }.merge(extra)
    end

    def self.link_map(value, store)
      return {} if value.nil?
      raise failure('unsafe_path') unless value.is_a?(Hash) && Paths.plain_absolute?(store)
      spec = link_map_table(store, unique_fold: true, no_nested: true) { |path| Paths.plain_absolute?(path) }
      begin
        Schema.validate_map(value, spec, [])
      rescue Schema::Invalid
        raise failure('unsafe_path')
      end
      value
    end

    def self.host_key?(data)
      text = data.dup.force_encoding(Encoding::UTF_8)
      return false unless text.valid_encoding?
      found = false
      text.split(/\n/, -1).each do |line|
        line = line.chomp("\r")
        stripped = line.strip
        next if stripped.empty? || stripped.start_with?('#')
        return false if line =~ /[\x00-\x08\x0b-\x1f\x7f]/
        fields = stripped.split(/[ \t]+/)
        return false unless fields.length >= 3 && fields[0].split(',', -1).all? { |h| h == LOOPBACK }
        return false unless fields[1] == 'ssh-ed25519' && fields[2] =~ /\A[A-Za-z0-9+\/]+={0,2}\z/
        found = true
      end
      found
    end

    def self.plain_dir!(path, reason, uid = nil)
      st = Files.lstat(path, SystemCallError)
      raise failure(reason) unless st && Paths.dir_problem(path, st, uids: [uid || st.uid], mask: 0o022).nil?
      st.uid
    end

    def initialize(config)
      @config = config
    end

    def apply(old_links, new_links, check: false)
      s = settings
      old_map = self.class.link_map(old_links, s[:store])
      new_map = self.class.link_map(new_links, s[:store])
      return (old_map.keys | new_map.keys).select { |k| old_map[k] != new_map[k] }.sort if check
      local = local_checks(s)
      request = {
        'format' => FORMAT,
        'user' => s[:user],
        'owner' => s[:owner],
        'home' => s[:home],
        'root' => s[:root],
        'store' => s[:store],
        'old' => old_map,
        'new' => new_map
      }
      raw, code = transport(local, request)
      read_reply(raw, code, new_map)
    end

    # Sends one request to a root-installed receiver command in <root>/bin and
    # returns the raw reply and exit code. The caller validates the reply shape.
    def call_receiver(command_name, request)
      unless %w[ug-link ug-service].include?(command_name)
        raise self.class.failure('unsafe_command')
      end
      s = settings
      local = local_checks(s, command_name)
      transport(local, request)
    end

    private

    def settings
      cfg = @config
      raise self.class.setting('the account settings for links are missing') unless cfg.is_a?(Hash) && cfg['account'].is_a?(Hash)
      account = cfg['account']
      name = account['name']
      raise self.class.setting('account.name is not a valid account name') unless self.class.valid_user?(name)
      owner = account['owner']
      raise self.class.setting('account.owner is not a valid account name') unless self.class.valid_user?(owner)
      raise self.class.setting('account.owner must differ from account.name') if owner == name
      root = account['folder']
      raise self.class.setting('account.folder is not a safe absolute path') unless Paths.safe_root?(root)
      keys = account['login_keys']
      raise self.class.setting('account.login_keys is missing or empty') unless keys.is_a?(Array) && !keys.empty?
      keys.each do |pub|
        ok = Paths.plain_absolute?(pub) && pub.end_with?('.pub') && File.basename(pub).bytesize > 4
        raise self.class.setting('account.login_keys must list absolute .pub files') unless ok
      end
      {
        user: name,
        owner: owner,
        root: root,
        store: File.join(root, 'config'),
        home: "/Users/#{name}",
        login_keys: keys
      }
    end

    def local_checks(s, command_name = 'ug-link')
      root = s[:root]
      uid = self.class.plain_dir!(root, 'unsafe_root')
      lib = File.join(root, 'lib')
      self.class.plain_dir!(lib, 'unsafe_root', uid)
      kh = File.join(lib, 'known_hosts')
      kst = Files.lstat(kh, SystemCallError)
      safe_kh = Paths.file_problem(kh, kst, uid: uid, max: MAX_REPLY).nil? &&
                (kst.mode & 0o022) == 0 && kst.size > 0
      raise self.class.failure('unsafe_host_key') unless safe_kh
      data = Files.read(kh, MAX_REPLY, uid: uid, before: kst)
      raise self.class.failure('unsafe_host_key') unless data && self.class.host_key?(data)
      bindir = File.join(root, 'bin')
      self.class.plain_dir!(bindir, 'unsafe_command', uid)
      command = File.join(bindir, command_name)
      cst = Files.lstat(command, SystemCallError)
      safe_cmd = Paths.file_problem(command, cst, uid: uid).nil? &&
                 (cst.mode & 0o022) == 0 && (cst.mode & 0o111) != 0
      raise self.class.failure('unsafe_command') unless safe_cmd
      private_keys = []
      s[:login_keys].each do |pub|
        raise self.class.failure('identity_key') unless File.file?(pub) && File.readable?(pub)
        priv = pub[0...-4]
        private_keys << priv if File.file?(priv) && File.readable?(priv) && File.size(priv) > 0
      end
      raise self.class.failure('identity_key') if private_keys.empty?
      owner_home = begin
        pw = Etc.getpwuid(Process.uid)
        pw && pw.dir.is_a?(String) && pw.dir.start_with?('/') ? pw.dir : '/'
      rescue StandardError
        '/'
      end
      {
        user: s[:user],
        root: root,
        home: s[:home],
        store: s[:store],
        keys: private_keys,
        command: command,
        known_hosts: kh,
        owner_home: owner_home,
        ssh_bin: self.class.find_ssh
      }
    end

    def self.find_ssh
      ENV['PATH'].to_s.split(':').each do |dir|
        next unless dir.start_with?('/')
        candidate = File.join(dir, 'ssh')
        return candidate if File.file?(candidate) && File.executable?(candidate)
      end
      '/usr/bin/ssh'
    end

    def ssh_argv(local)
      argv = [local[:ssh_bin], '-F', '/dev/null']
      SSH_OPTIONS_HEAD.each { |option| argv.push('-o', option) }
      argv.push('-o', "UserKnownHostsFile=#{local[:known_hosts]}")
      SSH_OPTIONS_TAIL.each { |option| argv.push('-o', option) }
      argv.push('-p', '22')
      local[:keys].each { |key| argv << '-i' << key }
      argv << '-l' << local[:user]
      argv << LOOPBACK
      argv << Shellwords.escape(local[:command])
      argv
    end

    def transport(local, request)
      env = { 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL' => 'C',
              'LANG' => 'C', 'HOME' => local[:owner_home] }
      sock = ENV['SSH_AUTH_SOCK']
      env['SSH_AUTH_SOCK'] = sock unless sock.to_s.empty?
      status, raw = ChildProcess.run(ssh_argv(local), env: env, stdin: JSON.generate(request),
                                     timeout: SSH_TIMEOUT, max_output: MAX_REPLY + 1,
                                     stderr: 0, file_limit: MAX_REPLY)
      [raw.bytesize <= MAX_REPLY ? raw : nil, status.exitstatus]
    rescue Timeout::Error
      raise self.class.failure('timeout')
    rescue SystemCallError
      raise self.class.failure('unreachable')
    end

    def read_reply(raw, exit_code, new_map)
      data = begin
        (raw.is_a?(String) && !raw.empty?) ? Files.strict_json(raw) : nil
      rescue JSON::ParserError, EncodingError
        nil
      end
      if exit_code == 0
        valid = data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == true && data['moved'].is_a?(Array)
        raise self.class.failure('reply') unless valid
        allowed = {}
        new_map.each_key { |key| allowed[key + BACKUP_SUFFIX] = true }
        moved = []
        seen = {}
        data['moved'].each do |name|
          raise self.class.failure('reply') unless name.is_a?(String) && allowed.key?(name) && !seen.key?(name)
          seen[name] = true
          moved << name
        end
        moved.sort
      else
        if data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == false &&
           data['reason'].is_a?(String) && RECEIVER_REASONS.include?(data['reason'])
          raise self.class.failure(data['reason'])
        end
        raise self.class.failure('timeout') if exit_code == 124
        if exit_code == 255 || exit_code == 126 || exit_code == 127
          raise self.class.failure('unreachable')
        end
        raise self.class.failure('reply')
      end
    end

    class AgentRequest
      class Refused < StandardError
        attr_reader :reason, :action

        def initialize(reason, text = nil, action = nil)
          @reason, @action = reason, action
          super(text || reason)
        end
      end

      def self.main
        result = new(STDIN.read(self::MAX_REQUEST + 1)).run
        puts JSON.generate(result)
      rescue Refused => e
        refuse(e)
      rescue StandardError
        refuse(Refused.new('io_error'))
      end

      def self.refuse(error)
        code, id = self::FAILURES.fetch(error.reason, self::FAILURES.fetch('io_error'))
        out = { 'format' => FORMAT, 'ok' => false, 'code' => code, 'reason' => error.reason }
        out['id'] = id if self::INCLUDE_ID
        out['message'] = error.message if error.message != error.reason
        out['action'] = error.action if error.action.is_a?(String) && !error.action.empty?
        puts JSON.generate(out)
        exit code
      end

      def initialize(raw)
        @raw = raw
      end

      private

      def parse_request(raw)
        raise Refused.new('bad_request') unless raw.is_a?(String) && raw.bytesize <= self.class::MAX_REQUEST
        req = Files.strict_json(raw)
        raise Refused.new('bad_request') unless req.is_a?(Hash) && req['format'] == FORMAT
        %w[user owner home root store].each do |key|
          raise Refused.new('bad_request') unless req[key].is_a?(String)
        end
        req
      rescue JSON::ParserError, EncodingError
        raise Refused.new('bad_request')
      end

      def verify_request(req)
        user, owner, home, root, store = req.values_at('user', 'owner', 'home', 'root', 'store')
        ok = Links.valid_user?(user) && Links.valid_user?(owner) && owner != user &&
             Paths.safe_root?(home) && Paths.safe_root?(root) && store == File.join(root, 'config')
        raise Refused.new('bad_request') unless ok
        raise Refused.new('identity') unless Process.uid == Process.euid && Process.uid != 0
        pw = Etc.getpwuid(Process.uid)
        raise Refused.new('identity') unless pw && pw.name == user && pw.dir == home
        agent = Etc.getpwnam(user)
        raise Refused.new('identity') unless agent && agent.name == user && agent.uid == Process.uid && agent.dir == pw.dir
        agent
      rescue ArgumentError, SystemCallError
        raise Refused.new('identity')
      end
    end

    class Receiver < AgentRequest
      MAX_REQUEST = Links::MAX_REQUEST
      FAILURES = Links::FAILURES
      INCLUDE_ID = false

      def run
        req = parse_request(@raw)
        %w[old new].each do |key|
          raise Refused.new('bad_request') unless req.key?(key) && (req[key].nil? || req[key].is_a?(Hash))
        end
        verify_request(req)
        apply_maps(map_or_refuse(req['old']), map_or_refuse(req['new']))
      end

      private

      def map_or_refuse(value)
        Links.link_map(value, @store)
      rescue UG::Error
        raise Refused.new('unsafe_path')
      end

      def protected_dir?(path, stat)
        Paths.dir_problem(path, stat, uids: nil, mask: 0o022).nil? &&
          stat.uid != Process.uid && !File.writable?(path)
      end

      def directory_listable?(path)
        st = Files.lstat(path, SystemCallError)
        return false unless st && st.directory? && !st.symlink?
        Dir.empty?(path)
        true
      rescue SystemCallError
        false
      end

      def check_wall_home!(dir)
        st = Files.lstat(dir, SystemCallError)
        return unless st
        raise Refused.new('wall') unless Paths.dir_problem(dir, st, uids: nil).nil?
        raise Refused.new('wall') if directory_listable?(dir)
      end

      def check_home_wall!(name, agent_home)
        raise Refused.new('wall') unless name.is_a?(String) && Links.valid_user?(name)
        pw = Links.passwd(name)
        raise Refused.new('wall') unless pw && pw.dir.is_a?(String) && Paths.safe_root?(pw.dir)
        raise Refused.new('wall') if pw.dir == agent_home
        check_wall_home!(pw.dir)
        pw.dir
      end

      def verify_request(req)
        super
        owner, home, root, store = req.values_at('owner', 'home', 'root', 'store')
        hst = Files.lstat(home, SystemCallError)
        raise Refused.new('identity') unless Paths.dir_problem(home, hst, uids: [Process.uid], mask: 0o022).nil?
        owner_home = check_home_wall!(owner, home)
        live = Links.passwd(LIVE_USER)
        if live
          raise Refused.new('wall') unless live.dir.is_a?(String) && Paths.safe_root?(live.dir)
          check_wall_home!(live.dir) if live.dir != home && live.dir != owner_home
        end
        raise Refused.new('unsafe_store') unless protected_dir?(root, Files.lstat(root, SystemCallError))
        raise Refused.new('unsafe_store') unless protected_dir?(store, Files.lstat(store, SystemCallError)) &&
                                                   File.readable?(store) && File.executable?(store)
        store_real = Paths.real_path(store)
        raise Refused.new('unsafe_store') unless store_real
        current = File.join(store, 'current')
        cst = Files.lstat(current, SystemCallError)
        if cst
          raise Refused.new('unsafe_store') unless cst.symlink?
          target = read_link(current)
          raise Refused.new('unsafe_store') unless Links.relative_path?(target) && Paths.under?(File.expand_path(target, store), store)
          real = begin
            File.realpath(current)
          rescue Errno::ENOENT
            nil
          rescue SystemCallError
            raise Refused.new('unsafe_store')
          end
          raise Refused.new('unsafe_store') if real && !Paths.under?(real, store_real)
        end
        keys_dir = File.join(store, 'keys')
        kst = Files.lstat(keys_dir, SystemCallError)
        if kst
          raise Refused.new('unsafe_store') unless protected_dir?(keys_dir, kst) && File.readable?(keys_dir) && File.executable?(keys_dir)
          kreal = Paths.real_path(keys_dir)
          raise Refused.new('unsafe_store') unless kreal && Paths.under?(kreal, store_real)
        end
        @home = home
        @store = store
      end

      def check_parents!(key, missing_dirs, missing_set, strict)
        missing = false
        acc = []
        key.split('/')[0...-1].each do |part|
          acc << part
          parent = File.join(@home, *acc)
          if missing
            add_missing(missing_dirs, missing_set, parent) if missing_dirs
            next
          end
          st = Files.lstat(parent, SystemCallError)
          if st.nil?
            missing = true
            add_missing(missing_dirs, missing_set, parent) if missing_dirs
          elsif st.symlink?
            raise Refused.new('unsafe_parent')
          elsif !st.directory?
            raise Refused.new('unsafe_parent') if strict
            missing = true
          elsif Paths.dir_problem(parent, st, uids: [Process.uid], mask: 0o022)
            raise Refused.new('unsafe_parent')
          end
        end
        !missing
      end

      def apply_maps(old_map, new_map)
        missing_dirs = []
        missing_set = {}
        removals = []
        placements = []
        backup_set = {}
        target_keys = old_map.keys | new_map.keys

        new_map.keys.sort.each do |key|
          path = File.join(@home, key)
          missing = !check_parents!(key, missing_dirs, missing_set, true)
          existing = missing ? nil : Files.lstat(path, SystemCallError)
          desired = new_map[key]
          old_value = old_map[key]
          if existing.nil?
            placements << [:create, key, path, desired, nil]
          elsif existing.symlink?
            link = read_link(path)
            if link == desired
              next
            elsif old_value && link == old_value
              placements << [:replace, key, path, desired, old_value]
            else
              backup_key = add_backup!(key, backup_set, target_keys)
              placements << [:backup, key, path, desired, backup_key]
            end
          elsif existing.file?
            backup_key = add_backup!(key, backup_set, target_keys)
            placements << [:backup, key, path, desired, backup_key]
          elsif existing.directory?
            raise Refused.new('unsafe_conflict') unless empty_dir?(path)
            placements << [:replace_dir, key, path, desired, existing.mode & 0777]
          else
            raise Refused.new('unsafe_conflict')
          end
        end

        (old_map.keys - new_map.keys).sort.each do |key|
          path = File.join(@home, key)
          next unless check_parents!(key, nil, nil, false)
          existing = Files.lstat(path, SystemCallError)
          next if existing.nil?
          removals << [key, path, old_map[key]] if existing.symlink? && read_link(path) == old_map[key]
        end

        tx = Transaction.new(undo_order: :reverse)
        moved = []
        missing_dirs.sort_by { |d| [d.split('/').length, d] }.each do |dir|
          tx.step(run: ->(_) { Dir.mkdir(dir, 0o700) }, undo: ->(_) { Dir.rmdir(dir) })
          tx.step(run: ->(_) { File.chmod(0o700, dir) })
        end
        removals.each do |_key, path, old_value|
          tx.step(run: ->(_) {
            st = Files.lstat(path, SystemCallError)
            next :skip if st.nil?
            raise Refused.new('unsafe_conflict') unless st.symlink? && File.readlink(path) == old_value
            File.unlink(path)
          }, undo: ->(_) {
            st = Files.lstat(path, SystemCallError)
            if st.nil?
              File.symlink(old_value, path)
            elsif st.symlink? && File.readlink(path) != old_value
              put_symlink(path, old_value)
            end
          })
        end
        placements.each do |op, _key, path, desired, extra|
          case op
          when :create
            tx.step(run: ->(_) { ensure_link(path, desired) }, undo: ->(_) { unlink_link(path, desired) })
          when :replace
            tx.step(run: ->(_) {
              st = Files.lstat(path, SystemCallError)
              raise Refused.new('unsafe_conflict') unless st && st.symlink? && File.readlink(path) == extra
              put_symlink(path, desired)
            }, undo: ->(_) {
              st = Files.lstat(path, SystemCallError)
              put_symlink(path, extra) if st.nil? || st.symlink?
            })
          when :replace_dir
            tx.step(run: ->(_) {
              st = Files.lstat(path, SystemCallError)
              raise Refused.new('unsafe_conflict') unless st && st.directory? && empty_dir?(path)
              Dir.rmdir(path)
            }, undo: ->(_) {
              if Files.lstat(path, SystemCallError).nil?
                Dir.mkdir(path, extra)
                begin
                  File.chmod(extra, path)
                rescue StandardError
                  nil
                end
              end
            })
            tx.step(run: ->(_) { File.symlink(desired, path) }, undo: ->(_) { unlink_link(path, desired) })
          when :backup
            backup_path = File.join(@home, extra)
            tx.step(run: ->(_) {
              raise Refused.new('unsafe_conflict') unless Files.lstat(backup_path, SystemCallError).nil?
              File.rename(path, backup_path)
            }, undo: ->(_) {
              if Files.lstat(backup_path, SystemCallError) && Files.lstat(path, SystemCallError).nil?
                File.rename(backup_path, path)
              end
            })
            tx.step(run: ->(_) {
              File.symlink(desired, path)
              moved << extra
            }, undo: ->(_) { unlink_link(path, desired) })
          end
        end
        begin
          tx.run!
        rescue Refused
          tx.undo!
          raise
        rescue SystemCallError, IOError
          tx.undo!
          raise Refused.new('io_error')
        end
        { 'format' => FORMAT, 'ok' => true, 'moved' => moved.uniq.sort }
      end

      def add_missing(list, set, path)
        return if set[path]
        set[path] = true
        list << path
      end

      def add_backup!(key, backup_set, target_keys)
        backup_key = key + BACKUP_SUFFIX
        backup_path = File.join(@home, backup_key)
        raise Refused.new('unsafe_path') unless Links.relative_path?(backup_key)
        folded_backup = Paths.fold(backup_key)
        conflict = target_keys.any? { |k| Paths.overlap?(folded_backup, Paths.fold(k)) }
        raise Refused.new('unsafe_path') if conflict || backup_set[folded_backup]
        raise Refused.new('unsafe_conflict') unless Files.lstat(backup_path, SystemCallError).nil?
        backup_set[folded_backup] = true
        backup_key
      end

      def read_link(path)
        File.readlink(path)
      rescue StandardError
        nil
      end

      def ensure_link(path, desired)
        st = Files.lstat(path, SystemCallError)
        return :skip if st && st.symlink? && File.readlink(path) == desired
        raise Refused.new('unsafe_conflict') unless st.nil?
        File.symlink(desired, path)
      end

      def unlink_link(path, desired)
        st = Files.lstat(path, SystemCallError)
        File.unlink(path) if st && st.symlink? && File.readlink(path) == desired
      end

      def empty_dir?(path)
        Dir.empty?(path)
      rescue SystemCallError
        false
      end

      def temp_link(path)
        dir = File.dirname(path)
        n = 0
        n += 1 while Files.lstat(File.join(dir, "#{TEMP_PREFIX}#{Process.pid}-#{n}"), SystemCallError)
        File.join(dir, "#{TEMP_PREFIX}#{Process.pid}-#{n}")
      end

      def put_symlink(path, target)
        Files.publish_link(path, target, temp_link(path))
      end

    end
  end
end
