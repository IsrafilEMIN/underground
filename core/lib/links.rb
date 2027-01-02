require 'json'
require 'etc'
require 'shellwords'
require_relative 'paths'
require_relative 'schema'
require_relative 'process'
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
    NC = '; nothing was changed'.freeze
    AGAIN = 'check the agent account and run again'.freeze
    FAILURES = {
      'unsafe_path' => [77, 'link_path', 'a link path is not safe or one link lies inside another',
                        'use relative home targets and store paths without . or .. and without control characters' + NC],
      'unsafe_parent' => [77, 'link_parent', 'a parent folder of a link is not safe',
                          'remove the symlink or file at the parent path and run again' + NC],
      'unsafe_store' => [77, 'link_store', 'the protected store is not safe',
                         'run ug-setup to repair the program folder' + NC],
      'unsafe_root' => [77, 'link_root', 'the program folder is not safe',
                        'run ug-setup to repair the program folder' + NC],
      'unsafe_command' => [77, 'link_command', 'the agent link command is missing or unsafe',
                           'run ug-setup to install the command again' + NC],
      'unsafe_host_key' => [77, 'link_host_key', 'the pinned ssh host key is missing or unsafe',
                            'run ug-setup to install the pinned host key again' + NC],
      'identity' => [77, 'link_identity', 'the link command did not run as the agent account',
                     'check the agent account and its home' + NC],
      'bad_request' => [77, 'link_request', 'the link request was refused by the agent side', AGAIN + NC],
      'unsafe_conflict' => [77, 'link_conflict', 'a link target holds a file that cannot be handled safely',
                            'check the link target and its .before-underground backup' + NC],
      'wall' => [77, 'link_wall', 'the agent account can list a protected home folder',
                 'run ug-setup to close the walls' + NC],
      'io_error' => [1, 'link_failed', 'the links could not be updated and were put back',
                     'check the agent home and run again' + NC],
      'identity_key' => [78, 'link_key', 'no readable private key matches account.login_keys',
                         'put the private key beside the .pub file and run again'],
      'timeout' => [124, 'link_timeout', 'the link update took too long', AGAIN],
      'unreachable' => [69, 'link_ssh', 'the agent account did not answer over ssh',
                        'check the login key and the pinned host key, then run again'],
      'reply' => [69, 'link_reply', 'the agent account returned an invalid link result', AGAIN]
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

    # launchd gives each login session one key agent; its socket moves at every restart.
    AGENT_SOCKETS = '/private/var/run/com.apple.launchd.*/Listeners'

    # The owner's key agent for jobs that launchd starts without it: a socket of this account
    # in a folder that only this account can open. A link or a shared folder never counts.
    def self.agent_socket(uid = Process.uid, pattern = AGENT_SOCKETS)
      own = ENV['SSH_AUTH_SOCK'].to_s
      (own.empty? ? [] : [own]).concat(Dir.glob(pattern).sort).find { |path| own_socket?(path, uid) }
    end

    def self.own_socket?(path, uid)
      return false unless Paths.plain_absolute?(path)
      st = Files.lstat(path, SystemCallError)
      dir = Files.lstat(File.dirname(path), SystemCallError)
      !st.nil? && st.socket? && st.uid == uid && !dir.nil? && dir.directory? && !dir.symlink? &&
        dir.uid == uid && (dir.mode & 0o077) == 0
    end

    def self.failure(reason)
      UG::Error.new(*FAILURES.fetch(reason))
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

    def self.link_map_table(store, extra = {}, &allowed)
      prefixes = ["#{store}/current/", "#{store}/keys/"]
      valid = lambda do |source|
        prefix = prefixes.find { |p| source.start_with?(p) }
        prefix && allowed.call(source) && Paths.plain_relative?(source.delete_prefix(prefix))
      end
      { type: :map, required: true, key: { type: :string, pattern: Paths.method(:plain_relative?) },
        values: { type: :string, pattern: valid } }.merge(extra)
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

    # A source preview plans into a temporary store, so a check names the store that it planned for.
    def apply(old_links, new_links, check: false, store: nil)
      s = settings
      planned = check && store ? store : s[:store]
      old_map = self.class.link_map(old_links, planned)
      new_map = self.class.link_map(new_links, planned)
      return (old_map.keys | new_map.keys).select { |k| old_map[k] != new_map[k] }.sort if check
      request = { 'format' => FORMAT, 'user' => s[:user], 'owner' => s[:owner], 'home' => s[:home],
                  'root' => s[:root], 'store' => s[:store], 'old' => old_map, 'new' => new_map }
      raw, code = transport(local_checks(s), request)
      read_reply(raw, code, new_map)
    end

    def call_receiver(command_name, request)
      raise self.class.failure('unsafe_command') unless %w[ug-link ug-service].include?(command_name)
      transport(local_checks(settings, command_name), request)
    end

    private

    def settings
      cfg = @config
      raise self.class.setting('the account settings for links are missing') unless cfg.is_a?(Hash) && cfg['account'].is_a?(Hash)
      name, owner, root, keys = cfg['account'].values_at('name', 'owner', 'folder', 'login_keys')
      raise self.class.setting('account.name is not a valid account name') unless self.class.valid_user?(name)
      raise self.class.setting('account.owner is not a valid account name') unless self.class.valid_user?(owner)
      raise self.class.setting('account.owner must differ from account.name') if owner == name
      raise self.class.setting('account.folder is not a safe absolute path') unless Paths.safe_root?(root)
      raise self.class.setting('account.login_keys is missing or empty') unless keys.is_a?(Array) && !keys.empty?
      ok = keys.all? { |pub| Paths.plain_absolute?(pub) && pub.end_with?('.pub') && File.basename(pub).bytesize > 4 }
      raise self.class.setting('account.login_keys must list absolute .pub files') unless ok
      { user: name, owner: owner, root: root, store: File.join(root, 'config'),
        home: "/Users/#{name}", login_keys: keys }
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
        dir = Etc.getpwuid(Process.uid)&.dir
        dir.is_a?(String) && dir.start_with?('/') ? dir : '/'
      rescue StandardError
        '/'
      end
      { user: s[:user], root: root, home: s[:home], store: s[:store], keys: private_keys,
        command: command, known_hosts: kh, owner_home: owner_home, ssh_bin: find_ssh }
    end

    def find_ssh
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
    end

    def transport(local, request)
      env = { 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin', 'LC_ALL' => 'C', 'LANG' => 'C',
              'HOME' => local[:owner_home] }
      sock = self.class.agent_socket
      env['SSH_AUTH_SOCK'] = sock if sock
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
        raw.is_a?(String) && !raw.empty? ? Files.strict_json(raw) : nil
      rescue JSON::ParserError, EncodingError
        nil
      end
      if exit_code == 0
        valid = data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == true && data['moved'].is_a?(Array)
        raise self.class.failure('reply') unless valid
        allowed = new_map.keys.map { |key| key + BACKUP_SUFFIX }
        seen = {}
        moved = data['moved'].map do |name|
          raise self.class.failure('reply') unless name.is_a?(String) && allowed.include?(name) && !seen[name]
          seen[name] = true
          name
        end
        moved.sort
      else
        known = data.is_a?(Hash) && data['format'] == FORMAT && data['ok'] == false &&
                data['reason'].is_a?(String) && RECEIVER_REASONS.include?(data['reason'])
        raise self.class.failure(data['reason']) if known
        raise self.class.failure('timeout') if exit_code == 124
        raise self.class.failure('unreachable') if [255, 126, 127].include?(exit_code)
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
        out['message'] = error.message unless error.message == error.reason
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
        raise Refused.new('bad_request') unless %w[user owner home root store].all? { |k| req[k].is_a?(String) }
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
        ok = %w[old new].all? { |k| req.key?(k) && (req[k].nil? || req[k].is_a?(Hash)) }
        raise Refused.new('bad_request') unless ok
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

      def wall_dir!(dir)
        st = Files.lstat(dir, SystemCallError)
        return unless st
        raise Refused.new('wall') unless Paths.dir_problem(dir, st, uids: nil).nil?
        Dir.empty?(dir)
        raise Refused.new('wall')
      rescue SystemCallError
        nil
      end

      def verify_request(req)
        super
        owner, home, root, store = req.values_at('owner', 'home', 'root', 'store')
        hst = Files.lstat(home, SystemCallError)
        raise Refused.new('identity') unless Paths.dir_problem(home, hst, uids: [Process.uid], mask: 0o022).nil?
        raise Refused.new('wall') unless Links.valid_user?(owner)
        pw = Links.passwd(owner)
        ok = pw && pw.dir.is_a?(String) && Paths.safe_root?(pw.dir) && pw.dir != home
        raise Refused.new('wall') unless ok
        wall_dir!(pw.dir)
        live = Links.passwd(LIVE_USER)
        if live
          raise Refused.new('wall') unless live.dir.is_a?(String) && Paths.safe_root?(live.dir)
          wall_dir!(live.dir) if live.dir != home && live.dir != pw.dir
        end
        raise Refused.new('unsafe_store') unless protected_dir?(root, Files.lstat(root, SystemCallError))
        store_ok = protected_dir?(store, Files.lstat(store, SystemCallError)) &&
                   File.readable?(store) && File.executable?(store)
        raise Refused.new('unsafe_store') unless store_ok
        store_real = Paths.real_path(store)
        raise Refused.new('unsafe_store') unless store_real
        current = File.join(store, 'current')
        cst = Files.lstat(current, SystemCallError)
        if cst
          raise Refused.new('unsafe_store') unless cst.symlink?
          target = read_link(current)
          ok = Paths.plain_relative?(target) && Paths.under?(File.expand_path(target, store), store)
          raise Refused.new('unsafe_store') unless ok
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
          ok = protected_dir?(keys_dir, kst) && File.readable?(keys_dir) && File.executable?(keys_dir)
          kreal = Paths.real_path(keys_dir)
          raise Refused.new('unsafe_store') unless ok && kreal && Paths.under?(kreal, store_real)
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
          st = missing ? nil : Files.lstat(parent, SystemCallError)
          if st.nil?
            missing = true
            (missing_set[parent] ||= missing_dirs << parent) if missing_dirs
            next
          end
          raise Refused.new('unsafe_parent') if st.symlink?
          if !st.directory?
            raise Refused.new('unsafe_parent') if strict
            missing = true
            next
          end
          raise Refused.new('unsafe_parent') if Paths.dir_problem(parent, st, uids: [Process.uid], mask: 0o022)
        end
        !missing
      end

      def apply_maps(old_map, new_map)
        missing_dirs = []
        missing_set = {}
        placements = []
        removals = []
        backup_set = {}
        target_keys = old_map.keys | new_map.keys
        new_map.keys.sort.each do |key|
          path = File.join(@home, key)
          missing = !check_parents!(key, missing_dirs, missing_set, true)
          existing = missing ? nil : Files.lstat(path, SystemCallError)
          desired = new_map[key]
          old_value = old_map[key]
          if existing.nil?
            placements << [:swap, path, nil, desired]
          elsif existing.symlink? && read_link(path) == desired
            next
          elsif existing.symlink? && old_value && read_link(path) == old_value
            placements << [:swap, path, old_value, desired]
          elsif existing.symlink? || existing.file?
            backup_key = add_backup!(key, backup_set, target_keys)
            placements << [:rename, path, File.join(@home, backup_key)]
            placements << [:link, path, desired, backup_key]
          elsif existing.directory? && empty_dir?(path)
            placements << [:rmdir, path, existing.mode & 0777]
            placements << [:link, path, desired, nil]
          else
            raise Refused.new('unsafe_conflict')
          end
        end
        (old_map.keys - new_map.keys).sort.each do |key|
          path = File.join(@home, key)
          next unless check_parents!(key, nil, nil, false)
          existing = Files.lstat(path, SystemCallError)
          next if existing.nil?
          removals << [:swap, path, old_map[key], nil] if existing.symlink? && read_link(path) == old_map[key]
        end
        dir_ops = missing_dirs.sort_by { |d| [d.split('/').length, d] }.flat_map do |dir|
          [[:mkdir, dir], [:chmod, dir]]
        end
        ops = dir_ops + removals + placements
        tx = Transaction.new(undo_order: :reverse)
        @moved = []
        ops.each { |op| tx.step(run: ->(_) { run_op(op) }, undo: ->(_) { undo_op(op) }) }
        begin
          tx.run!
        rescue Refused => error
          raise(tx.undo!.empty? ? error : Refused.new('unsafe_conflict'))
        rescue SystemCallError, IOError
          # io_error says the links were put back; an undo that failed leaves a target to check.
          raise Refused.new(tx.undo!.empty? ? 'io_error' : 'unsafe_conflict')
        end
        { 'format' => FORMAT, 'ok' => true, 'moved' => @moved.uniq.sort }
      end

      def run_op(op)
        case op[0]
        when :mkdir
          Dir.mkdir(op[1], 0o700)
        when :chmod
          File.chmod(0o700, op[1])
        when :swap
          swap_link(op[1], op[2], op[3])
        when :rmdir
          st = Files.lstat(op[1], SystemCallError)
          raise Refused.new('unsafe_conflict') unless st && st.directory? && empty_dir?(op[1])
          Dir.rmdir(op[1])
        when :rename
          raise Refused.new('unsafe_conflict') unless Files.lstat(op[2], SystemCallError).nil?
          File.rename(op[1], op[2])
        when :link
          File.symlink(op[2], op[1])
          @moved << op[3] if op[3]
        end
      end

      def undo_op(op)
        case op[0]
        when :mkdir
          Dir.rmdir(op[1])
        when :swap
          path, from, to = op[1], op[2], op[3]
          st = Files.lstat(path, SystemCallError)
          link = File.readlink(path) if st&.symlink?
          if to.nil?
            File.symlink(from, path) if st.nil?
            put_symlink(path, from) if st&.symlink? && link != from
          elsif from.nil?
            File.unlink(path) if link == to
          elsif st.nil? || st.symlink?
            put_symlink(path, from)
          end
        when :rmdir
          if Files.lstat(op[1], SystemCallError).nil?
            Dir.mkdir(op[1], op[2])
            begin
              File.chmod(op[2], op[1])
            rescue StandardError
              nil
            end
          end
        when :rename
          if Files.lstat(op[2], SystemCallError) && Files.lstat(op[1], SystemCallError).nil?
            File.rename(op[2], op[1])
          end
        when :link
          st = Files.lstat(op[1], SystemCallError)
          File.unlink(op[1]) if st&.symlink? && File.readlink(op[1]) == op[2]
        end
      end

      def swap_link(path, from, to)
        st = Files.lstat(path, SystemCallError)
        if to.nil?
          return :skip if st.nil?
          raise Refused.new('unsafe_conflict') unless st.symlink? && File.readlink(path) == from
          File.unlink(path)
        elsif st.nil?
          raise Refused.new('unsafe_conflict') unless from.nil?
          File.symlink(to, path)
        elsif st.symlink? && File.readlink(path) == (from || to)
          from.nil? ? :skip : put_symlink(path, to)
        else
          raise Refused.new('unsafe_conflict')
        end
      end

      def add_backup!(key, backup_set, target_keys)
        backup_key = key + BACKUP_SUFFIX
        folded = Files.fold(backup_key)
        bad = !Paths.plain_relative?(backup_key) || backup_set[folded] ||
              target_keys.any? { |k| Paths.overlap?(folded, Files.fold(k)) }
        raise Refused.new('unsafe_path') if bad
        raise Refused.new('unsafe_conflict') unless Files.lstat(File.join(@home, backup_key), SystemCallError).nil?
        backup_set[folded] = true
        backup_key
      end

      def read_link(path)
        File.readlink(path)
      rescue StandardError
        nil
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
