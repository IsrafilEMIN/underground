require 'etc'
require_relative 'sync' unless defined?(UG::Error)
require_relative 'paths' unless defined?(UG::Paths)
require_relative 'tools'

module UG
  class Guard
    LIVE_USER = 'ugagent'.freeze
    NAME_RE = /\A[a-z][a-z0-9_-]{0,30}\z/.freeze
    DIRECTORY_ERRORS = {
      not_folder: 'is not a plain folder', owner: 'belongs to another user',
      open: 'is open to group or others', acl: 'has an access list'
    }.freeze

    def initialize(config, users: nil)
      settings!('the settings have no account') unless config.is_a?(Hash) && config['account'].is_a?(Hash)
      account = config['account']
      @agent, @owner, @root = account['name'], account['owner'], account['folder']
      settings!('account.name is missing or invalid') unless @agent.is_a?(String) && @agent.match?(NAME_RE)
      settings!('account.owner is missing or invalid') unless @owner.is_a?(String) && @owner.match?(NAME_RE)
      settings!('account.name and account.owner must differ') if @agent == @owner
      settings!('account.folder is not a plain absolute path') unless Paths.plain_absolute?(@root)
      @owner_uid, @owner_home = user_info(users, 'owner', @owner)
      @agent_uid, @agent_home = user_info(users, 'agent', @agent)
      @live_uid, @live_home = user_info(users, 'live', LIVE_USER)
      settings!("account.owner #{@owner} does not exist") unless @owner_home
      settings!('account.owner is not allowed to be the agent account') if @agent_uid && @agent_uid == @owner_uid
      @trusted = [0, @owner_uid] - [@agent_uid]
      @store, @data, @tools = %w[config owner tools].map { |name| File.join(@root, name) }
    end

    def check_walls!
      check_wall!(@root, 'the protected folder', 'protected folder', @trusted, 0o7022, 0o755)
      check_wall!(@store, 'the config store', 'config store', [@owner_uid], 0o7022, 0o755)
      check_wall!(@data, 'the owner data folder', 'owner data folder', [@owner_uid], 0o7022, 0o700)
      %w[bin lib tools].each do |name|
        path = File.join(@root, name)
        next unless Files.lstat(path, Errno::EACCES, Errno::ELOOP)
        check_wall!(path, "the #{name} folder", "#{name} folder", @trusted, 0o7022, 0o755)
      end
      check_wall!(@owner_home, 'owner home', 'owner home', @owner_uid && [@owner_uid], 0o077, nil)
      if @agent_home
        check_wall!(@agent_home, 'agent home', 'agent home', @agent_uid && [@agent_uid], 0o077, nil)
      end
      if @live_home && @live_uid != @owner_uid && @live_home != @owner_home && @live_home != @agent_home
        check_wall!(@live_home, 'live agent home', 'live agent home', @live_uid && [@live_uid], 0o077, nil)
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
      settings!("the path #{path.inspect} is not a plain absolute path") unless Paths.plain_absolute?(path)
      settings!("the path #{path} is outside the protected folder") unless path.start_with?("#{@root}/")
      check_wall!(@root, 'the protected folder', 'protected folder', @trusted, 0o7022, 0o755)
      segments = path.delete_prefix("#{@root}/").split('/')
      public_read = %w[config tools bin lib].include?(segments.first)
      uids = %w[config owner].include?(segments.first) ? [@owner_uid] : @trusted
      current = @root
      segments.each_with_index do |name, index|
        child = File.join(current, name)
        settings!("#{child} is missing") unless (st = Files.lstat(child, Errno::EACCES, Errno::ELOOP))
        if st.symlink?
          allowed = name == 'current' && (current == @store || File.dirname(current) == @tools)
          path!("#{child} is a symlink", id) unless allowed
          current = resolve_current!(current, child, id)
          next
        end
        if index == segments.length - 1 && !st.directory?
          check_file!(child, st, uids, public_read, id)
        else
          path!("#{child} is not a folder", id) unless st.directory?
          bad = Paths.dir_problem(child, st, uids: uids, mask: 0o022)
          path!("#{child} #{directory_error(bad)}", id) if bad
          check_readable!(child, st, 0o005, id) if public_read
          path!("#{child} has an access list", id) if Files.acl_allows?(child)
        end
        current = child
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

    def directory_error(reason)
      reason == :open ? 'is writable by group or others' : DIRECTORY_ERRORS.fetch(reason)
    end

    def check_readable!(path, st, bits, id)
      path!("#{path} is not readable by the agent", id) unless (st.mode & bits) == bits
    end

    def user_info(users, key, name)
      if users.is_a?(Hash) && (users.key?(key) || users.key?(key.to_sym))
        raw = users.fetch(key) { users[key.to_sym] }
        return unless raw.is_a?(Hash)
        uid, home = raw[:uid] || raw['uid'], raw[:home] || raw['home']
      else
        pw = Etc.getpwnam(name)
        return unless pw
        uid, home = pw.uid, pw.dir
      end
      [uid, (File.expand_path(home) if home.is_a?(String) && home.start_with?('/'))]
    rescue ArgumentError, SystemCallError
      nil
    end

    def check_wall!(path, title, label, uids, mask, mode)
      st = Files.lstat(path, Errno::EACCES, Errno::ELOOP)
      bad = Paths.dir_problem(path, st, uids: uids, mask: mask, mode: mode, acl: true)
      subject = "#{title} #{path}"
      if bad == :missing
        settings!("#{subject} is missing#{'; run ug-setup first' if mode}")
      elsif bad == :mode
        wall!("#{subject} has mode #{(st.mode & 0o777).to_s(8)}, not #{mode.to_s(8)}")
      elsif bad
        wall!("#{subject} #{DIRECTORY_ERRORS.fetch(bad)}")
      end
      reason, parent = Paths.chain_problem(path, uids: @trusted, acl: true)
      return unless reason
      subject = "the parent folder #{parent} of #{label}"
      return settings!("#{subject} is missing") if reason == :missing
      wall!("#{subject} #{directory_error(reason)}")
    end

    def resolve_current!(parent, link, id)
      store = parent == @store
      subject = store ? 'the config store current link' : link
      symlink = Files.lstat(link, Errno::EACCES, Errno::ELOOP)&.symlink?
      path!(store ? "#{subject} is missing" : "#{subject} is not a symlink", id) unless symlink
      name = File.readlink(link)
      valid = store ? COMMIT_RE.match?(name) : Tools.valid_version?(name)
      path!("#{subject} points to an unexpected #{store ? 'name' : 'version'}", id) unless valid
      dir = File.join(parent, name)
      st = Files.lstat(dir, Errno::EACCES, Errno::ELOOP)
      label = store ? 'the config commit folder' : 'tool version folder'
      settings!("#{label} #{dir} is missing") unless st
      bad = Paths.dir_problem(dir, st, uids: store ? [@owner_uid] : @trusted,
                              mask: 0o022, mode: store ? 0o755 : nil, acl: true)
      if bad
        path!("#{dir} has an unexpected mode", id) if bad == :mode
        message = store ? "#{dir} #{DIRECTORY_ERRORS.fetch(bad)}" : "#{label} #{dir} #{directory_error(bad)}"
        path!(message, id)
      end
      check_readable!("#{label} #{dir}", st, 0o005, id) unless store
      dir
    rescue SystemCallError
      path!("#{subject} cannot be read", id)
    end

    def check_file!(path, st, uids, public_read, id)
      path!("#{path} has an access list", id) if Files.acl_allows?(path)
      bad = Paths.file_problem(path, st, uid: nil, hardlink: true)
      path!("#{path} is not a plain file", id) if bad == :not_file
      path!("#{path} has more than one link", id) if bad == :hardlink
      path!("#{path} has special mode bits", id) unless (st.mode & 0o7000) == 0
      path!("#{path} belongs to another user", id) unless uids.include?(st.uid)
      path!("#{path} is writable", id) if public_read && (st.mode & 0o222) != 0
      path!("#{path} is writable by group or others", id) if !public_read && (st.mode & 0o022) != 0
      check_readable!(path, st, 0o004, id) if public_read
    end
  end
end
