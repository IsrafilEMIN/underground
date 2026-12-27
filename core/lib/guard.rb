require 'etc'
require 'json'
require_relative 'sync' unless defined?(UG::Error)

module UG
  class Guard
    LIVE_USER = 'ugagent'.freeze
    COMMIT_RE = /\A(?:[0-9a-f]{40}(?:[0-9a-f]{24})?|local-[0-9a-f]{64})\z/.freeze
    VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/.freeze

    def initialize(config, users: nil)
      settings!('the settings have no account') unless config.is_a?(Hash) && config['account'].is_a?(Hash)
      account = config['account']
      @agent = account['name']
      @owner = account['owner']
      @root = account['folder']
      settings!('account.name is missing or invalid') unless @agent.is_a?(String) && @agent.match?(/\A[a-z][a-z0-9_-]{0,30}\z/)
      settings!('account.owner is missing or invalid') unless @owner.is_a?(String) && @owner.match?(/\A[a-z][a-z0-9_-]{0,30}\z/)
      settings!('account.name and account.owner must differ') if @agent == @owner
      unless @root.is_a?(String) && @root.start_with?('/') && @root != '/' && @root == File.expand_path(@root)
        settings!('account.folder is not a plain absolute path')
      end
      resolve_users(users)
      @store = File.join(@root, 'config')
      @data = File.join(@root, 'owner')
      @tools = File.join(@root, 'tools')
    end

    def check_walls!
      check_protected_dir!(@root, 'protected folder', [0, @owner_uid], 0o755)
      check_parent_chain!(@root, 'protected folder')
      check_protected_dir!(@store, 'config store', [@owner_uid], 0o755)
      check_parent_chain!(@store, 'config store')
      check_protected_dir!(@data, 'owner data folder', [@owner_uid], 0o700)
      check_parent_chain!(@data, 'owner data folder')
      %w[bin lib].each do |name|
        path = File.join(@root, name)
        next unless lstat_or_nil(path)
        check_protected_dir!(path, "#{name} folder", [0, @owner_uid], 0o755)
        check_parent_chain!(path, "#{name} folder")
      end
      if lstat_or_nil(@tools)
        check_protected_dir!(@tools, 'tools folder', [0, @owner_uid], 0o755)
        check_parent_chain!(@tools, 'tools folder')
      end
      check_home_wall!(@owner_home, 'owner home', @owner_uid) if @owner_home
      check_home_wall!(@agent_home, 'agent home', @agent_uid) if @agent_home
      if @live_home && @live_uid != @owner_uid && @live_home != @owner_home && @live_home != @agent_home
        check_home_wall!(@live_home, 'live agent home', @live_uid)
      end
      true
    end

    def check_start!(paths: [])
      check_walls!
      Array(paths).each do |path|
        id = path.is_a?(String) && path.start_with?("#{@tools}/") ? 'guard-tool' : 'guard-path'
        check_path!(path, id: id)
      end
      true
    end

    def check_path!(path, id: 'guard-path')
      unless path.is_a?(String) && path.start_with?('/') && path != '/' && path == File.expand_path(path) && !path.include?("\0")
        settings!("the path #{path.inspect} is not a plain absolute path")
      end
      unless path.start_with?("#{@root}/")
        settings!("the path #{path} is outside the protected folder")
      end
      check_protected_dir!(@root, 'protected folder', [0, @owner_uid], 0o755)
      segments = path[(@root.length + 1)..-1].split('/')
      current = @root
      index = 0
      while index < segments.length
        name = segments[index]
        next_path = File.join(current, name)
        st = lstat_or_nil(next_path)
        settings!("#{next_path} is missing") unless st
        if st.symlink?
          if name == 'current' && current == @store
            current = resolve_store_current!(@store, id)
            index += 1
            next
          elsif name == 'current' && File.dirname(current) == @tools && current != @tools
            current = resolve_tool_current!(File.dirname(current), next_path, id)
            index += 1
            next
          else
            path!("#{next_path} is a symlink", id)
          end
        end
        zone = zone_for(next_path)
        if index == segments.length - 1
          if st.directory?
            validate_dir!(st, next_path, zone, id)
          else
            validate_file!(st, next_path, zone, id)
          end
        else
          validate_dir!(st, next_path, zone, id)
          current = next_path
        end
        index += 1
      end
      true
    end

    private

    def settings!(text)
      raise UG::Error.new(78, 'guard-settings', text, 'correct the named setting and try again')
    end

    def wall!(text)
      raise UG::Error.new(77, 'guard-wall', text, 'run ug-setup to close the walls; nothing was changed')
    end

    def path!(text, id = 'guard-path')
      raise UG::Error.new(77, id, text, 'fix what the message names; nothing was changed')
    end

    def resolve_users(users)
      owner = user_info(users, 'owner', @owner)
      settings!("account.owner #{@owner} does not exist") unless owner && owner[:home].is_a?(String) && owner[:home].start_with?('/')
      @owner_uid = owner[:uid]
      @owner_home = File.expand_path(owner[:home])
      agent = user_info(users, 'agent', @agent)
      @agent_uid = agent && agent[:uid]
      @agent_home = agent && agent[:home].is_a?(String) && agent[:home].start_with?('/') ? File.expand_path(agent[:home]) : nil
      live = user_info(users, 'live', LIVE_USER)
      @live_uid = live && live[:uid]
      @live_home = live && live[:home].is_a?(String) && live[:home].start_with?('/') ? File.expand_path(live[:home]) : nil
      settings!('account.owner is not allowed to be the agent account') if @agent_uid && @agent_uid == @owner_uid
    end

    def user_info(users, key, name)
      if users.is_a?(Hash)
        lookup = users.key?(key) ? key : key.to_sym
        return nil if users.key?(lookup) && users[lookup].nil?
        if users.key?(lookup)
          raw = users[lookup]
          return nil unless raw.is_a?(Hash)
          uid = raw.key?(:uid) ? raw[:uid] : raw['uid']
          home = raw.key?(:home) ? raw[:home] : raw['home']
          return { uid: uid, home: home }
        end
      end
      pw = begin
        Etc.getpwnam(name)
      rescue StandardError
        nil
      end
      return nil unless pw
      { uid: pw.uid, home: pw.dir }
    end

    def trusted_uid?(uid)
      uid == 0 || uid == @owner_uid
    end

    def lstat_or_nil(path)
      File.lstat(path)
    rescue Errno::ENOENT, Errno::ENOTDIR, Errno::EACCES, Errno::ELOOP
      nil
    end

    def acl_allows?(path)
      out = nil
      ok = false
      begin
        IO.popen([{ 'LC_ALL' => 'C' }, '/bin/ls', '-lde', path], err: File::NULL) { |io| out = io.read }
        ok = $?.nil? || $?.success?
      rescue StandardError
        ok = false
      end
      return true unless ok && out
      lines = out.split("\n")
      return false if lines.length <= 1
      lines[1..-1].any? { |line| line =~ /\A\s*\d+:/ && line =~ /\ballow\b/ }
    end

    def check_protected_dir!(path, label, allowed_uids, mode_required)
      st = lstat_or_nil(path)
      settings!("the #{label} #{path} is missing; run ug-setup first") unless st
      wall!("the #{label} #{path} is not a plain folder") if st.symlink? || !st.directory?
      wall!("the #{label} #{path} belongs to another user") unless allowed_uids.include?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
      mode = st.mode & 0o777
      wall!("the #{label} #{path} is open to group or others") if (st.mode & 0o7022) != 0
      wall!("the #{label} #{path} has mode #{format('%o', mode)}, not #{format('%o', mode_required)}") unless mode == mode_required
      wall!("the #{label} #{path} has an access list") if acl_allows?(path)
    end

    def check_home_wall!(path, label, expected_uid)
      st = lstat_or_nil(path)
      settings!("#{label} #{path} is missing") unless st
      wall!("#{label} #{path} is not a plain folder") if st.symlink? || !st.directory?
      wall!("#{label} #{path} belongs to another user") if expected_uid && st.uid != expected_uid
      wall!("#{label} #{path} is open to group or others") if (st.mode & 0o077) != 0
      wall!("#{label} #{path} has an access list") if acl_allows?(path)
      check_parent_chain!(path, label)
    end

    def check_parent_chain!(path, label)
      parts = path.split('/')
      parts.shift
      current = ''
      parts[0...-1].each do |part|
        current += "/#{part}"
        st = lstat_or_nil(current)
        settings!("the parent folder #{current} of #{label} is missing") unless st
        wall!("the parent folder #{current} of #{label} is not a plain folder") if st.symlink? || !st.directory?
        mode = st.mode & 0o7777
        if (mode & 0o022) != 0
          wall!("the parent folder #{current} of #{label} is writable by group or others") unless (mode & 0o1000) != 0 && trusted_uid?(st.uid)
        else
          wall!("the parent folder #{current} of #{label} belongs to another user") unless trusted_uid?(st.uid)
        end
        wall!("the parent folder #{current} of #{label} has an access list") if acl_allows?(current)
      end
    end

    def resolve_store_current!(store, id = 'guard-path')
      current = File.join(store, 'current')
      st = lstat_or_nil(current)
      path!('the config store current link is missing', id) unless st && st.symlink?
      target = begin
        File.readlink(current)
      rescue SystemCallError
        path!('the config store current link cannot be read', id)
      end
      path!('the config store current link points to an unexpected name', id) unless COMMIT_RE.match?(target)
      dir = File.join(store, target)
      check_commit_dir!(dir, id)
      dir
    end

    def check_commit_dir!(dir, id = 'guard-path')
      st = lstat_or_nil(dir)
      settings!("the config commit folder #{dir} is missing") unless st
      path!("#{dir} is not a plain folder", id) if st.symlink? || !st.directory?
      path!("#{dir} belongs to another user", id) unless st.uid == @owner_uid
      path!("#{dir} is open to group or others", id) if (st.mode & 0o022) != 0
      path!("#{dir} has an unexpected mode", id) unless (st.mode & 0o777) == 0o755
      path!("#{dir} has an access list", id) if acl_allows?(dir)
    end

    def resolve_tool_current!(tool_dir, current, id = 'guard-path')
      st = lstat_or_nil(current)
      path!("#{current} is not a symlink", id) unless st && st.symlink?
      target = begin
        File.readlink(current)
      rescue SystemCallError
        path!("#{current} cannot be read", id)
      end
      unless VERSION_RE.match?(target) && !%w[latest current].include?(target)
        path!("#{current} points to an unexpected version", id)
      end
      dir = File.join(tool_dir, target)
      check_tool_dir!(dir, 'tool version folder', id)
      dir
    end

    def check_tool_dir!(path, label, id = 'guard-path')
      st = lstat_or_nil(path)
      settings!("#{label} #{path} is missing") unless st
      path!("#{label} #{path} is not a plain folder", id) if st.symlink? || !st.directory?
      path!("#{label} #{path} belongs to another user", id) unless trusted_uid?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
      path!("#{label} #{path} is writable by group or others", id) if (st.mode & 0o022) != 0
      path!("#{label} #{path} has an access list", id) if acl_allows?(path)
      path!("#{label} #{path} is not readable by the agent", id) unless (st.mode & 0o005) == 0o005
    end

    def zone_for(path)
      rel = path[(@root.length + 1)..-1].to_s
      return :root if rel.empty?
      first = rel.split('/').first
      case first
      when 'config' then :store
      when 'tools' then :tools
      when 'owner' then :owner
      when 'bin', 'lib' then :program
      else :root
      end
    end

    def validate_dir!(st, path, zone, id)
      path!("#{path} is a symlink", id) if st.symlink?
      path!("#{path} is not a folder", id) unless st.directory?
      case zone
      when :root
        if path == @root
          begin
            check_protected_dir!(@root, 'protected folder', [0, @owner_uid], 0o755)
          rescue UG::Error => error
            raise error if error.code == 78
            raise UG::Error.new(77, id, error.message, error.action)
          end
        else
          path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
          path!("#{path} belongs to another user", id) unless trusted_uid?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
        end
      when :store
        path!("#{path} belongs to another user", id) unless st.uid == @owner_uid
        path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
        path!("#{path} is not readable by the agent", id) unless (st.mode & 0o005) == 0o005
      when :tools
        path!("#{path} belongs to another user", id) unless trusted_uid?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
        path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
        path!("#{path} is not readable by the agent", id) unless (st.mode & 0o005) == 0o005
      when :program
        path!("#{path} belongs to another user", id) unless trusted_uid?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
        path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
        path!("#{path} is not readable by the agent", id) unless (st.mode & 0o005) == 0o005
      when :owner
        path!("#{path} belongs to another user", id) unless st.uid == @owner_uid
        path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
      end
      path!("#{path} has an access list", id) if acl_allows?(path)
    end

    def validate_file!(st, path, zone, id)
      path!("#{path} has an access list", id) if acl_allows?(path)
      path!("#{path} is not a plain file", id) unless st.file?
      path!("#{path} has more than one link", id) unless st.nlink == 1
      path!("#{path} has special mode bits", id) unless (st.mode & 0o7000) == 0
      case zone
      when :store
        path!("#{path} belongs to another user", id) unless st.uid == @owner_uid
        path!("#{path} is writable", id) if (st.mode & 0o222) != 0
        path!("#{path} is not readable by the agent", id) unless (st.mode & 0o004) != 0
      when :tools, :program
        path!("#{path} belongs to another user", id) unless trusted_uid?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
        path!("#{path} is writable", id) if (st.mode & 0o222) != 0
        path!("#{path} is not readable by the agent", id) unless (st.mode & 0o004) != 0
      when :owner
        path!("#{path} belongs to another user", id) unless st.uid == @owner_uid
        path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
      else
        path!("#{path} belongs to another user", id) unless trusted_uid?(st.uid) && !(@agent_uid && st.uid == @agent_uid)
        path!("#{path} is writable by group or others", id) if (st.mode & 0o022) != 0
      end
    end
  end
end
