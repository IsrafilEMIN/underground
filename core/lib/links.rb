require 'json'
require 'etc'
require 'shellwords'
require 'timeout'
require 'tmpdir'
require_relative 'sync'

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
    ROOT_RE = /\A\/[A-Za-z0-9._-]+(?:\/[A-Za-z0-9._-]+)*\z/.freeze
    USER_RE = /\A[A-Za-z_][A-Za-z0-9._-]*\z/.freeze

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

    def self.safe_root?(path)
      return false unless path.is_a?(String) && ROOT_RE.match?(path)
      parts = path.split('/', -1)[1..-1]
      !parts.nil? && !parts.empty? && parts.all? { |p| p != '.' && p != '..' }
    end

    def self.relative_path?(path)
      return false unless path.is_a?(String) && !path.empty? && path.valid_encoding?
      return false if path.bytesize > 4096
      return false if path =~ /[\p{Cc}\p{Cf}]/
      return false if path.start_with?('/') || path.end_with?('/')
      parts = path.split('/', -1)
      return false if parts.empty?
      parts.all? do |p|
        next false if p.empty? || p == '.' || p == '..' || p.bytesize > 255
        folded = p.downcase
        folded != '.git' && !folded.start_with?('.ug-')
      end
    end

    def self.fold_path(path)
      path.split('/').map(&:downcase).join('/')
    end

    def self.safe_absolute?(path)
      return false unless path.is_a?(String) && !path.empty? && path.valid_encoding?
      return false if path.bytesize > 4096
      return false if path =~ /[\p{Cc}\p{Cf}]/
      return false unless path.start_with?('/') && !path.end_with?('/')
      parts = path.split('/', -1)[1..-1]
      !parts.nil? && !parts.empty? && parts.all? { |p| !p.empty? && p != '.' && p != '..' && p.bytesize <= 255 }
    end

    def self.link_map(value, store)
      return {} if value.nil?
      raise failure('unsafe_path') unless value.is_a?(Hash) && safe_absolute?(store)
      current_prefix = store + '/current/'
      keys_prefix = store + '/keys/'
      out = {}
      value.each do |target, source|
        raise failure('unsafe_path') unless relative_path?(target)
        raise failure('unsafe_path') unless safe_absolute?(source)
        inside = source.start_with?(current_prefix) || source.start_with?(keys_prefix)
        raise failure('unsafe_path') unless inside
        prefix = source.start_with?(current_prefix) ? current_prefix : keys_prefix
        raise failure('unsafe_path') unless relative_path?(source[prefix.length..-1])
        out[target] = source
      end
      folded = {}
      out.each_key do |k|
        fk = fold_path(k)
        raise failure('unsafe_path') if folded.key?(fk)
        folded[fk] = true
      end
      folded.each_key do |fk|
        parts = fk.split('/')
        acc = ''
        parts[0...-1].each do |part|
          acc = acc.empty? ? part : "#{acc}/#{part}"
          raise failure('unsafe_path') if folded.key?(acc)
        end
      end
      out
    end

    def self.host_key?(data)
      text = data.dup.force_encoding(Encoding::UTF_8)
      return false unless text.valid_encoding?
      found = 0
      text.split(/\n/, -1).each do |line|
        line = line.chomp("\r")
        stripped = line.strip
        next if stripped.empty? || stripped.start_with?('#')
        return false if line =~ /[\x00-\x08\x0b-\x1f\x7f]/
        fields = stripped.split(/[ \t]+/)
        return false if fields.length < 3
        hosts = fields[0].split(',', -1)
        return false if hosts.empty?
        hosts.each { |h| return false unless h == '127.0.0.1' }
        return false unless fields[1] == 'ssh-ed25519'
        return false unless fields[2] =~ /\A[A-Za-z0-9+\/]+={0,2}\z/
        found += 1
      end
      found > 0
    end

    def initialize(config)
      @config = config
    end

    def apply(old_links, new_links, check: false)
      s = settings
      old_map = self.class.link_map(old_links, s[:store])
      new_map = self.class.link_map(new_links, s[:store])
      return planned_moves(old_map, new_map) if check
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
      raise self.class.setting('account.folder is not a safe absolute path') unless self.class.safe_root?(root)
      keys = account['login_keys']
      raise self.class.setting('account.login_keys is missing or empty') unless keys.is_a?(Array) && !keys.empty?
      keys.each do |pub|
        ok = self.class.safe_absolute?(pub) && pub.end_with?('.pub') && File.basename(pub).bytesize > 4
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

    def planned_moves(old_map, new_map)
      keys = (old_map.keys | new_map.keys).select { |k| old_map[k] != new_map[k] }
      keys.sort
    end

    def local_checks(s, command_name = 'ug-link')
      root = s[:root]
      rst = Files.lstat(root, SystemCallError)
      raise self.class.failure('unsafe_root') unless rst && rst.directory? && !rst.symlink? && (rst.mode & 022) == 0
      uid = rst.uid
      lib = File.join(root, 'lib')
      lst = Files.lstat(lib, SystemCallError)
      raise self.class.failure('unsafe_root') unless lst && lst.directory? && !lst.symlink? && lst.uid == uid && (lst.mode & 022) == 0
      kh = File.join(lib, 'known_hosts')
      kst = Files.lstat(kh, SystemCallError)
      safe_kh = kst && kst.file? && !kst.symlink? && kst.uid == uid && (kst.mode & 022) == 0 && kst.size > 0 && kst.size <= 65_536
      raise self.class.failure('unsafe_host_key') unless safe_kh && File.readable?(kh)
      data = begin
        File.open(kh, 'rb') { |f| f.read(65_537) }
      rescue StandardError
        nil
      end
      raise self.class.failure('unsafe_host_key') unless data && data.bytesize <= 65_536 && self.class.host_key?(data)
      bindir = File.join(root, 'bin')
      bst = Files.lstat(bindir, SystemCallError)
      raise self.class.failure('unsafe_command') unless bst && bst.directory? && !bst.symlink? && bst.uid == uid && (bst.mode & 022) == 0
      command = File.join(bindir, command_name)
      cst = Files.lstat(command, SystemCallError)
      safe_cmd = cst && cst.file? && !cst.symlink? && cst.uid == uid && (cst.mode & 022) == 0 && (cst.mode & 0111) != 0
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
      argv = [local[:ssh_bin], '-F', '/dev/null',
              '-o', 'BatchMode=yes',
              '-o', 'ForwardAgent=no',
              '-o', 'ForwardX11=no',
              '-o', 'ClearAllForwardings=yes',
              '-o', 'IdentitiesOnly=yes',
              '-o', "UserKnownHostsFile=#{local[:known_hosts]}",
              '-o', 'GlobalKnownHostsFile=/dev/null',
              '-o', 'StrictHostKeyChecking=yes',
              '-o', 'CheckHostIP=no',
              '-o', 'UpdateHostKeys=no',
              '-o', 'HostKeyAlgorithms=ssh-ed25519',
              '-o', 'ControlMaster=no',
              '-o', 'ControlPath=none',
              '-o', 'ControlPersist=no',
              '-o', 'ProxyCommand=none',
              '-o', 'ProxyJump=none',
              '-o', 'PermitLocalCommand=no',
              '-o', 'RequestTTY=no',
              '-o', 'PasswordAuthentication=no',
              '-o', 'PreferredAuthentications=publickey',
              '-o', 'ConnectTimeout=5',
              '-o', 'ConnectionAttempts=1',
              '-o', 'ServerAliveInterval=3',
              '-o', 'ServerAliveCountMax=2',
              '-o', 'LogLevel=ERROR',
              '-p', '22']
      local[:keys].each { |key| argv << '-i' << key }
      argv << '-l' << local[:user]
      argv << '127.0.0.1'
      argv << Shellwords.escape(local[:command])
      argv
    end

    def transport(local, request)
      payload = JSON.generate(request)
      Dir.mktmpdir('ug-link.') do |dir|
        input = File.join(dir, 'in')
        output = File.join(dir, 'out')
        File.open(input, File::WRONLY | File::CREAT | File::EXCL, 0600) { |f| f.write(payload) }
        File.open(output, File::WRONLY | File::CREAT | File::EXCL, 0600) {}
        env = {
          'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin',
          'LC_ALL' => 'C',
          'LANG' => 'C',
          'HOME' => local[:owner_home]
        }
        sock = ENV['SSH_AUTH_SOCK']
        env['SSH_AUTH_SOCK'] = sock if sock.is_a?(String) && !sock.empty?
        argv = ssh_argv(local)
        pid = nil
        status = nil
        timed_out = false
        begin
          begin
            pid = Process.spawn(env, *argv, in: input, out: output, err: '/dev/null',
                                unsetenv_others: true, pgroup: true, rlimit_fsize: MAX_REPLY)
          rescue SystemCallError
            raise self.class.failure('unreachable')
          end
          begin
            Timeout.timeout(SSH_TIMEOUT) do
              _, status = Process.wait2(pid)
              pid = nil
            end
          rescue Timeout::Error
            timed_out = true
            if pid
              begin
                Process.kill('KILL', -pid)
              rescue StandardError
              end
              begin
                Process.waitpid(pid)
              rescue StandardError
              end
              pid = nil
            end
          end
        ensure
          if pid
            begin
              Process.kill('KILL', -pid)
            rescue StandardError
            end
            begin
              Process.waitpid(pid)
            rescue StandardError
            end
          end
        end
        raise self.class.failure('timeout') if timed_out
        raw = read_cap(output, MAX_REPLY)
        code = status && status.exitstatus
        [raw, code]
      end
    end

    def read_cap(path, cap)
      File.open(path, 'rb') do |f|
        data = f.read(cap + 1)
        return nil if data.nil? || data.bytesize > cap
        data
      end
    rescue StandardError
      nil
    end

    def parse_json(raw)
      return nil unless raw.is_a?(String) && !raw.empty?
      JSON.parse(raw)
    rescue JSON::ParserError, EncodingError
      nil
    end

    def read_reply(raw, exit_code, new_map)
      data = parse_json(raw)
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

    class Receiver
      class Refused < StandardError
        attr_reader :reason

        def initialize(reason)
          @reason = reason
          super(reason)
        end
      end

      def initialize(raw)
        @raw = raw
        @home = nil
        @store = nil
      end

      def run
        req = parse_request(@raw)
        verify_request(req)
        old_map = map_or_refuse(req['old'])
        new_map = map_or_refuse(req['new'])
        apply_maps(old_map, new_map)
      end

      private

      def parse_request(raw)
        raise Refused.new('bad_request') unless raw.is_a?(String) && !raw.empty? && raw.bytesize <= MAX_REQUEST
        begin
          req = JSON.parse(raw)
        rescue JSON::ParserError, EncodingError
          raise Refused.new('bad_request')
        end
        raise Refused.new('bad_request') unless req.is_a?(Hash) && req['format'] == FORMAT
        %w[user owner home root store old new].each do |key|
          raise Refused.new('bad_request') unless req.key?(key)
        end
        %w[user owner home root store].each do |key|
          raise Refused.new('bad_request') unless req[key].is_a?(String)
        end
        raise Refused.new('bad_request') unless req['old'].nil? || req['old'].is_a?(Hash)
        raise Refused.new('bad_request') unless req['new'].nil? || req['new'].is_a?(Hash)
        req
      end

      def map_or_refuse(value)
        Links.link_map(value, @store)
      rescue UG::Error
        raise Refused.new('unsafe_path')
      end

      def protected_dir?(path, stat)
        stat && stat.directory? && !stat.symlink? && stat.uid != Process.uid &&
          (stat.mode & 022) == 0 && !File.writable?(path)
      end

      def directory_listable?(path)
        stat = Files.lstat(path, SystemCallError)
        return false unless stat && stat.directory? && !stat.symlink?
        begin
          dir = Dir.open(path)
          begin
            dir.each { |_entry| break }
          ensure
            begin
              dir.close
            rescue StandardError
            end
          end
          true
        rescue Errno::EACCES, Errno::EPERM
          false
        rescue SystemCallError
          false
        end
      end

      def check_home_wall!(name, agent_home)
        raise Refused.new('wall') unless name.is_a?(String) && Links.valid_user?(name)
        pw = begin
          Etc.getpwnam(name)
        rescue StandardError
          nil
        end
        raise Refused.new('wall') unless pw && pw.dir.is_a?(String) && Links.safe_root?(pw.dir)
        raise Refused.new('wall') if pw.dir == agent_home
        st = Files.lstat(pw.dir, SystemCallError)
        if st
          raise Refused.new('wall') unless st.directory? && !st.symlink?
          raise Refused.new('wall') if directory_listable?(pw.dir)
        end
        pw.dir
      end

      def verify_request(req)
        user = req['user']
        owner = req['owner']
        home = req['home']
        root = req['root']
        store = req['store']
        ok = Links.valid_user?(user) && Links.valid_user?(owner) && owner != user &&
             Links.safe_root?(home) && Links.safe_root?(root) && store == File.join(root, 'config')
        raise Refused.new('bad_request') unless ok
        raise Refused.new('identity') unless Process.uid == Process.euid && Process.uid != 0
        pw = begin
          Etc.getpwuid(Process.uid)
        rescue StandardError
          nil
        end
        raise Refused.new('identity') unless pw && pw.name == user && pw.dir == home
        hst = Files.lstat(home, SystemCallError)
        home_ok = hst && hst.directory? && !hst.symlink? && hst.uid == Process.uid && (hst.mode & 022) == 0
        raise Refused.new('identity') unless home_ok
        owner_home = check_home_wall!(owner, home)
        live = begin
          Etc.getpwnam(LIVE_USER)
        rescue StandardError
          nil
        end
        if live
          raise Refused.new('wall') unless live.dir.is_a?(String) && Links.safe_root?(live.dir)
          if live.dir != home && live.dir != owner_home
            st = Files.lstat(live.dir, SystemCallError)
            if st
              raise Refused.new('wall') unless st.directory? && !st.symlink?
              raise Refused.new('wall') if directory_listable?(live.dir)
            end
          end
        end
        rst = Files.lstat(root, SystemCallError)
        raise Refused.new('unsafe_store') unless protected_dir?(root, rst)
        sst = Files.lstat(store, SystemCallError)
        store_ok = protected_dir?(store, sst) && File.readable?(store) && File.executable?(store)
        raise Refused.new('unsafe_store') unless store_ok
        store_real = begin
          File.realpath(store)
        rescue StandardError
          nil
        end
        raise Refused.new('unsafe_store') unless store_real
        current = File.join(store, 'current')
        cst = Files.lstat(current, SystemCallError)
        if cst
          raise Refused.new('unsafe_store') unless cst.symlink?
          target = begin
            File.readlink(current)
          rescue StandardError
            nil
          end
          raise Refused.new('unsafe_store') unless Links.relative_path?(target)
          resolved = File.expand_path(target, store)
          raise Refused.new('unsafe_store') unless resolved.start_with?(store + '/')
          real = begin
            File.realpath(current)
          rescue Errno::ENOENT
            nil
          rescue SystemCallError
            raise Refused.new('unsafe_store')
          end
          if real && !(real == store_real || real.start_with?(store_real + '/'))
            raise Refused.new('unsafe_store')
          end
        end
        keys_dir = File.join(store, 'keys')
        kst = Files.lstat(keys_dir, SystemCallError)
        if kst
          keys_ok = protected_dir?(keys_dir, kst) && File.readable?(keys_dir) && File.executable?(keys_dir)
          raise Refused.new('unsafe_store') unless keys_ok
          kreal = begin
            File.realpath(keys_dir)
          rescue StandardError
            nil
          end
          raise Refused.new('unsafe_store') unless kreal && kreal.start_with?(store_real + '/')
        end
        @home = home
        @store = store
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
          missing = false
          acc = []
          key.split('/')[0...-1].each do |part|
            acc << part
            parent = File.join(@home, *acc)
            if missing
              add_missing(missing_dirs, missing_set, parent)
              next
            end
            st = Files.lstat(parent, SystemCallError)
            if st.nil?
              missing = true
              add_missing(missing_dirs, missing_set, parent)
            elsif st.symlink? || !st.directory?
              raise Refused.new('unsafe_parent')
            elsif st.uid != Process.uid || (st.mode & 022) != 0
              raise Refused.new('unsafe_parent')
            end
          end
          existing = missing ? nil : Files.lstat(path, SystemCallError)
          desired = new_map[key]
          old_value = old_map[key]
          if existing.nil?
            placements << [:create, key, path, desired, nil]
          elsif existing.symlink?
            link = begin
              File.readlink(path)
            rescue StandardError
              nil
            end
            if link == desired
              next
            elsif old_value && link == old_value
              placements << [:replace, key, path, desired, old_value]
            else
              backup_key = add_backup!(key, path, backup_set, target_keys)
              placements << [:backup_symlink, key, path, desired, backup_key]
            end
          elsif existing.file?
            backup_key = add_backup!(key, path, backup_set, target_keys)
            placements << [:backup_file, key, path, desired, backup_key]
          elsif existing.directory?
            entries = begin
              Dir.entries(path)
            rescue SystemCallError
              raise Refused.new('unsafe_conflict')
            end
            raise Refused.new('unsafe_conflict') unless (entries - ['.', '..']).empty?
            placements << [:replace_dir, key, path, desired, existing.mode & 0777]
          else
            raise Refused.new('unsafe_conflict')
          end
        end

        (old_map.keys - new_map.keys).sort.each do |key|
          path = File.join(@home, key)
          missing = false
          acc = []
          key.split('/')[0...-1].each do |part|
            acc << part
            parent = File.join(@home, *acc)
            next if missing
            st = Files.lstat(parent, SystemCallError)
            if st.nil?
              missing = true
            elsif st.symlink?
              raise Refused.new('unsafe_parent')
            elsif !st.directory?
              missing = true
            elsif st.uid != Process.uid || (st.mode & 022) != 0
              raise Refused.new('unsafe_parent')
            end
          end
          next if missing
          existing = Files.lstat(path, SystemCallError)
          next if existing.nil?
          link = existing.symlink? ? begin
            File.readlink(path)
          rescue StandardError
            nil
          end : nil
          removals << [key, path, old_map[key]] if link == old_map[key]
        end

        undo = []
        moved = []
        begin
          missing_dirs.sort_by { |d| [d.split('/').length, d] }.each do |dir|
            Dir.mkdir(dir, 0700)
            undo << [:rmdir, dir]
            File.chmod(0700, dir)
          end
          removals.each do |key, path, old_value|
            st = Files.lstat(path, SystemCallError)
            next if st.nil?
            raise Refused.new('unsafe_conflict') unless st.symlink? && File.readlink(path) == old_value
            File.unlink(path)
            undo << [:restore_unlinked, path, old_value]
          end
          placements.each do |op, key, path, desired, extra|
            case op
            when :create
              st = Files.lstat(path, SystemCallError)
              if st.nil?
                File.symlink(desired, path)
                undo << [:remove_created, path, desired]
              elsif st.symlink? && File.readlink(path) == desired
                next
              else
                raise Refused.new('unsafe_conflict')
              end
            when :replace
              st = Files.lstat(path, SystemCallError)
              raise Refused.new('unsafe_conflict') unless st && st.symlink? && File.readlink(path) == extra
              put_symlink(path, desired)
              undo << [:restore_link, path, extra]
            when :replace_dir
              st = Files.lstat(path, SystemCallError)
              raise Refused.new('unsafe_conflict') unless st && st.directory?
              entries = begin
                Dir.entries(path)
              rescue SystemCallError
                nil
              end
              raise Refused.new('unsafe_conflict') unless entries && (entries - ['.', '..']).empty?
              Dir.rmdir(path)
              undo << [:restore_dir, path, extra]
              File.symlink(desired, path)
              undo << [:remove_created, path, desired]
            when :backup_file, :backup_symlink
              backup_key = extra
              backup_path = File.join(@home, backup_key)
              raise Refused.new('unsafe_conflict') unless Files.lstat(backup_path, SystemCallError).nil?
              File.rename(path, backup_path)
              undo << [:restore_backup, path, backup_path]
              File.symlink(desired, path)
              undo << [:remove_created, path, desired]
              moved << backup_key
            end
          end
        rescue Refused
          rollback(undo)
          raise
        rescue SystemCallError, IOError
          rollback(undo)
          raise Refused.new('io_error')
        end
        { 'format' => FORMAT, 'ok' => true, 'moved' => moved.uniq.sort }
      end

      def add_missing(list, set, path)
        return if set[path]
        set[path] = true
        list << path
      end

      def add_backup!(key, _path, backup_set, target_keys)
        backup_key = key + BACKUP_SUFFIX
        backup_path = File.join(@home, backup_key)
        raise Refused.new('unsafe_path') unless Links.relative_path?(backup_key)
        folded_backup = Links.fold_path(backup_key)
        conflict = target_keys.any? do |k|
          fk = Links.fold_path(k)
          fk == folded_backup || fk.start_with?(folded_backup + '/') || folded_backup.start_with?(fk + '/')
        end
        raise Refused.new('unsafe_path') if conflict || backup_set[folded_backup]
        raise Refused.new('unsafe_conflict') unless Files.lstat(backup_path, SystemCallError).nil?
        backup_set[folded_backup] = true
        backup_key
      end

      def temp_link(path)
        dir = File.dirname(path)
        n = 0
        loop do
          candidate = File.join(dir, "#{TEMP_PREFIX}#{Process.pid}-#{n}")
          return candidate if Files.lstat(candidate, SystemCallError).nil?
          n += 1
        end
      end

      def put_symlink(path, target)
        tmp = temp_link(path)
        begin
          File.symlink(target, tmp)
          File.rename(tmp, path)
        rescue StandardError
          begin
            File.unlink(tmp)
          rescue StandardError
          end
          raise
        end
      end

      def rollback(undo)
        undo.reverse_each do |entry|
          begin
            case entry[0]
            when :rmdir
              Dir.rmdir(entry[1])
            when :restore_unlinked
              path = entry[1]
              target = entry[2]
              st = Files.lstat(path, SystemCallError)
              if st.nil?
                File.symlink(target, path)
              elsif st.symlink? && File.readlink(path) != target
                put_symlink(path, target)
              end
            when :remove_created
              path = entry[1]
              desired = entry[2]
              st = Files.lstat(path, SystemCallError)
              File.unlink(path) if st && st.symlink? && File.readlink(path) == desired
            when :restore_link
              path = entry[1]
              target = entry[2]
              st = Files.lstat(path, SystemCallError)
              put_symlink(path, target) if st.nil? || st.symlink?
            when :restore_dir
              path = entry[1]
              mode = entry[2]
              if Files.lstat(path, SystemCallError).nil?
                Dir.mkdir(path, mode)
                begin
                  File.chmod(mode, path)
                rescue StandardError
                end
              end
            when :restore_backup
              path = entry[1]
              backup_path = entry[2]
              if Files.lstat(backup_path, SystemCallError) && Files.lstat(path, SystemCallError).nil?
                File.rename(backup_path, path)
              end
            end
          rescue StandardError
            nil
          end
        end
      end
    end
  end
end
