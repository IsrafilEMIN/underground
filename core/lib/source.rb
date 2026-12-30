require_relative 'sync' unless defined?(UG::Error)
require_relative 'paths'
require_relative 'process'
require 'digest'
require 'fileutils'
require 'json'
require 'shellwords'
require 'tmpdir'
require 'uri'

module UG
  class Source
    FETCH_TIMEOUT = 60
    GIT_BIN = '/usr/bin/git'
    SSH_BIN = '/usr/bin/ssh'
    GIT_OPTIONS = %w[-c core.hooksPath=/dev/null -c core.fsmonitor=false].freeze
    SSH_OPTIONS = %w[
      -F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=yes -o ForwardAgent=no
      -o ForwardX11=no -o ClearAllForwardings=yes -o PermitLocalCommand=no
      -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no
      -o PreferredAuthentications=publickey -o ConnectTimeout=15
    ].freeze
    CONTROL_RE = /[\x00-\x1f\x7f]/.freeze
    URL_CONTROL_RE = /[\x00-\x20\x7f]/.freeze
    HTTPS_SCHEME = %r{\Ahttps://}i.freeze
    SSH_SCHEME = %r{\Assh://}i.freeze
    FILE_SCHEME = %r{\Afile:///}i.freeze
    SCP_LIKE = %r{\A[A-Za-z0-9._-]+@(?:\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]+):[^\s]+\z}.freeze
    HOST_PORT = /\A(?:\[[0-9A-Fa-f:.]+\]|(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)*[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)(?::([0-9]{1,5}))?\z/.freeze
    OUT_LIMIT = 16 * 1024 * 1024
    ERR_LIMIT = 8192
    BINDING_FILE = 'source-binding.json'.freeze
    BINDING_CORE_FIELDS = %w[format installation mode source remote branch source_id].freeze
    BINDING_MODES = %w[local-git folder git-url].freeze
    BINDING_CHANGE_FIELDS = %w[installation mode source remote branch source_id].freeze
    HEX64 = /\A[0-9a-f]{64}\z/.freeze
    APPROVAL_ACTION = 'run ug-sync --check, then approve the source binding with ug-setup --approve-source <plan-id>'.freeze

    attr_reader :unpushed

    def self.plain_text?(value)
      value.is_a?(String) && value.valid_encoding? && !value.empty? && !CONTROL_RE.match?(value)
    end

    def self.settings_error(text)
      UG::Error.new(78, 'source-settings', text, 'correct the source settings in host.yml')
    end

    def self.binding_path(data)
      File.join(data.to_s, BINDING_FILE)
    end

    def self.installation_id(config)
      account = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account'] : {}
      Digest::SHA256.hexdigest("#{account['owner']}:#{account['name']}@#{account['folder']}")
    end

    def self.binding_core(doc)
      return nil unless doc.is_a?(Hash) && BINDING_CORE_FIELDS.all? { |key| doc.key?(key) }
      BINDING_CORE_FIELDS.each_with_object({}) { |key, out| out[key] = doc[key] }
    end

    def self.plan_id(doc)
      core = binding_core(doc)
      binding_digest(core) if core
    end

    def self.binding_digest(core)
      Digest::SHA256.hexdigest(JSON.generate(core))
    end

    def self.binding_source_id(mode, source, remote, branch)
      values = mode == 'git-url' ? [source, branch] : [mode, source, remote, branch]
      Digest::SHA256.hexdigest(JSON.generate(values))
    end

    def self.binding_doc?(doc)
      return false unless doc.is_a?(Hash)
      core = binding_core(doc)
      return false unless core && binding_core_valid?(core)
      plan = doc['plan_id']
      plan.is_a?(String) && HEX64.match?(plan) && plan == binding_digest(core) &&
        plain_text?(doc['approved_at'])
    end

    def self.binding_core_valid?(core)
      return false unless core.is_a?(Hash) && core['format'] == 1
      installation = core['installation']
      return false unless installation.is_a?(String) && HEX64.match?(installation)
      mode = core['mode']
      return false unless BINDING_MODES.include?(mode)
      source = core['source']
      return false unless plain_text?(source)
      remote = core['remote']
      branch = core['branch']
      valid =
        case mode
        when 'local-git'
          normalized_local_path?(source) && valid_binding_remote?(remote) &&
            branch.is_a?(String) && UG.valid_branch?(branch)
        when 'folder'
          normalized_local_path?(source) && remote.nil? && branch.nil?
        when 'git-url'
          !source.start_with?('/') && valid_source?(source) &&
            remote.nil? && branch.is_a?(String) && UG.valid_branch?(branch)
        end
      valid && core['source_id'] == binding_source_id(mode, source, remote, branch)
    end

    def self.normalized_local_path?(path)
      plain_text?(path) && path.start_with?('/') && path.length > 1 && File.expand_path(path) == path
    end

    def self.valid_source?(source)
      validate_source!(source)
      true
    rescue UG::Error
      false
    end

    def self.valid_binding_remote?(remote)
      return false unless plain_text?(remote) && !remote.include?('~')
      return normalized_local_path?(remote) if remote.start_with?('/')
      valid_source?(remote)
    end

    def self.binding_state(binding, stored)
      binding = {} unless binding.is_a?(Hash)
      mode = binding['mode']
      return { 'status' => 'explicit', 'changes' => [], 'requires_approval' => false, 'plan_id' => nil } if mode == 'git-url'
      computed = plan_id(binding)
      if stored.nil?
        return { 'status' => 'plain-folder', 'changes' => [], 'requires_approval' => false, 'plan_id' => nil } if mode == 'folder'
        return { 'status' => 'approval-required', 'changes' => [], 'requires_approval' => true, 'plan_id' => computed }
      end
      stored_hash = stored.is_a?(Hash) ? stored : {}
      changes = BINDING_CHANGE_FIELDS.reject { |field| binding[field] == stored_hash[field] }
      if changes.empty?
        { 'status' => 'bound', 'changes' => [], 'requires_approval' => false, 'plan_id' => computed }
      else
        { 'status' => 'changed', 'changes' => changes, 'requires_approval' => true, 'plan_id' => computed }
      end
    end

    def self.binding_preview(binding, state, commit: nil)
      core = binding_core(binding) || {}
      core.merge(
        'status' => state['status'],
        'changes' => state['changes'],
        'requires_approval' => state['requires_approval'],
        'plan_id' => state['plan_id'],
        'commit' => commit
      )
    end

    def self.binding_stat(path)
      Files.lstat(path)
    rescue SystemCallError
      raise binding_unsafe('the source binding path cannot be read')
    end

    def self.read_binding(data)
      dir = data.to_s
      dir_st = binding_stat(dir)
      raise binding_unsafe('the owner data folder is missing or unsafe') if dir_st && Paths.dir_problem(dir, dir_st, uids: nil)
      path = binding_path(dir)
      st = binding_stat(path)
      return nil unless st
      problem = Paths.file_problem(path, st, uid: Process.euid, mode: 0o600, max: 65_536)
      if problem
        raise binding_unsafe(problem == :large ? 'the source binding is not valid' : 'the source binding is not a plain owner file')
      end
      raw = Files.read(path, 65_536, uid: Process.euid)
      raise binding_unsafe('the source binding path cannot be read') if raw.nil? && !File.readable?(path)
      doc = begin
        raw && Files.strict_json(raw)
      rescue JSON::ParserError, EncodingError
        nil
      end
      raise binding_unsafe('the source binding is not valid') unless doc && binding_doc?(doc)
      doc
    end

    def self.write_binding(data, doc, now: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'))
      core = binding_core(doc)
      raise binding_unsafe('the source binding is not valid') unless core && binding_core_valid?(core)
      stored = core.merge(
        'plan_id' => binding_digest(core),
        'approved_at' => now
      )
      raise binding_unsafe('the source binding is not valid') unless binding_doc?(stored)
      dir = data.to_s
      st = Files.lstat(dir, SystemCallError)
      unless st && Paths.dir_problem(dir, st, uids: [Process.euid], mode: 0o700).nil?
        raise binding_unsafe('the owner data folder is missing or unsafe')
      end
      path = binding_path(dir)
      existing = binding_stat(path)
      raise binding_unsafe('the source binding is not a plain owner file') if existing && Paths.file_problem(path, existing, uid: Process.euid)
      begin
        Files.write(path, JSON.generate(stored) + "\n", 0o600)
      rescue SystemCallError
        raise binding_unsafe('the source binding cannot be written')
      end
      stored
    end

    def self.approved_binding_doc(preview_json, plan_id)
      doc =
        if preview_json.is_a?(Hash)
          preview_json
        else
          begin
            JSON.parse(preview_json.to_s)
          rescue JSON::ParserError
            nil
          end
        end
      if doc.is_a?(Hash)
        failure = doc['error'].is_a?(Hash) ? doc['error'] : nil
        failure ||= doc if doc.key?('code') && !doc.key?('source_binding') && !doc.key?('mode')
        raise Error.new(failure['code'].to_i, failure['id'].to_s, failure['text'].to_s, failure['do'].to_s) if failure
      end
      preview = doc['source_binding'] if doc.is_a?(Hash) && doc['source_binding'].is_a?(Hash)
      preview = doc if preview.nil? && doc.is_a?(Hash) && doc.key?('mode') && doc.key?('status')
      raise binding_not_approved unless preview.is_a?(Hash)
      status = preview['status']
      if %w[bound explicit plain-folder].include?(status)
        raise Error.new(2, 'source-binding', 'nothing to approve', 'the source binding needs no approval')
      end
      raise binding_not_approved unless %w[approval-required changed].include?(status) && preview['requires_approval'] == true
      core = binding_core(preview)
      raise binding_not_approved unless core && binding_core_valid?(core)
      expected = binding_digest(core)
      raise binding_not_approved unless preview['plan_id'] == expected && plan_id == expected
      core.merge(
        'plan_id' => expected,
        'approved_at' => Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
      )
    end

    def self.approve_binding(data, preview_json, plan_id)
      doc = approved_binding_doc(preview_json, plan_id)
      write_binding(data, doc, now: doc['approved_at'])
    end

    def self.preview(config, data: nil)
      require_relative 'places' unless defined?(UG::Places)
      stored = data.nil? ? nil : read_binding(data)
      Dir.mktmpdir('ug-source-preview-') do |temp|
        File.chmod(0o700, temp)
        owner = File.join(temp, 'owner')
        store = File.join(temp, 'config')
        Dir.mkdir(owner, 0o700)
        File.chmod(0o700, owner)
        Dir.mkdir(store, 0o755)
        File.chmod(0o755, store)
        source = new(config, owner)
        binding = source.binding
        state = binding_state(binding, stored)
        places = UG::Places.new(config.merge('source_binding' => binding), owner, store)
        result = nil
        commit = nil
        source.with_snapshot(nil) do |dir, version|
          result = places.deliver(dir, version, check: true)
          commit = version
          result['source_binding'] = binding_preview(binding, state, commit: version)
        end
        result['commit'] = commit
        result['unpushed'] = source.unpushed
        result
      end
    end

    def self.binding_unsafe(text, action = 'fix what the message names; nothing was changed')
      Error.new(77, 'source-binding-unsafe', text, action)
    end

    def self.binding_not_approved
      Error.new(78, 'source-binding', 'source binding not approved', APPROVAL_ACTION)
    end

    def self.validate_local_settings!(config)
      return config unless config.is_a?(Hash)
      source = config['source']
      return config unless source.is_a?(String) && source.start_with?('/')
      new(config, '').send(:validate_config)
      config
    end

    def self.bare_repo_at?(path)
      File.file?(File.join(path, 'HEAD')) && File.directory?(File.join(path, 'objects'))
    rescue SystemCallError
      false
    end

    def self.git_repo_at?(path)
      File.exist?(File.join(path, '.git')) || bare_repo_at?(path)
    rescue SystemCallError
      false
    end

    def self.local_folder?(source)
      return false unless source.is_a?(String) && source.start_with?('/')
      st = Files.lstat(source, SystemCallError)
      return false unless st && st.directory? && !st.symlink?
      !git_repo_at?(source)
    end

    def self.validate_source!(source)
      raise settings_error('source is missing or invalid') unless plain_text?(source) && !source.start_with?('-')
      return source if source.start_with?('/') && source.length > 1
      if source =~ FILE_SCHEME
        raise settings_error('source URL is not valid') unless valid_file_url?(source)
        return source
      end
      if source.include?('://')
        if source =~ HTTPS_SCHEME
          raise settings_error('source URL cannot contain credentials') if url_credentials?(source, HTTPS_SCHEME)
          raise settings_error('source URL is not valid') unless valid_https_url?(source)
          return source
        elsif source =~ SSH_SCHEME
          raise settings_error('source URL cannot contain credentials') if ssh_url_credentials?(source)
          raise settings_error('source URL is not valid') unless valid_ssh_url?(source)
          return source
        end
        raise settings_error('source must be an absolute path or an SSH or HTTPS git URL')
      end
      return source if SCP_LIKE.match(source)
      raise settings_error('source must be an absolute path or an SSH or HTTPS git URL')
    end

    def self.valid_file_url?(url)
      return false unless url =~ FILE_SCHEME
      rest = url.sub(/\Afile:/i, '')
      rest.start_with?('///') && !rest.start_with?('////') && rest.length > 3 && !URL_CONTROL_RE.match?(url)
    end

    def self.authority(url, scheme)
      url.sub(scheme, '').split(%r{[/?#]}, 2).first.to_s
    end

    def self.url_credentials?(url, scheme)
      authority(url, scheme).include?('@')
    end

    def self.ssh_url_credentials?(url)
      authority = authority(url, SSH_SCHEME)
      authority.include?('@') && authority.split('@', 2).first.to_s.include?(':')
    end

    def self.host_port?(text)
      match = HOST_PORT.match(text)
      return false unless match
      port = match[1]
      return true if port.nil?
      number = port.to_i
      number >= 1 && number <= 65_535
    end

    def self.parse_uri(url)
      URI.parse(url)
    rescue URI::InvalidURIError, ArgumentError
      nil
    end

    def self.valid_https_url?(url)
      return false unless url =~ HTTPS_SCHEME && !URL_CONTROL_RE.match?(url)
      auth = authority(url, HTTPS_SCHEME)
      return false if auth.empty? || auth.include?('@') || !host_port?(auth)
      uri = parse_uri(url)
      return false unless uri && uri.scheme && uri.scheme.downcase == 'https'
      return false unless uri.host && !uri.host.empty?
      return false if uri.userinfo || uri.password || uri.user
      true
    end

    def self.valid_ssh_url?(url)
      return false unless url =~ SSH_SCHEME && !URL_CONTROL_RE.match?(url)
      auth = authority(url, SSH_SCHEME)
      return false if auth.empty?
      hostport = auth
      if auth.include?('@')
        return false if auth.count('@') != 1
        userinfo, hostport = auth.split('@', 2)
        return false if userinfo.empty? || userinfo.include?(':') || !userinfo.match?(/\A[A-Za-z0-9._-]+\z/)
      end
      return false unless host_port?(hostport)
      uri = parse_uri(url)
      return false unless uri && uri.scheme && uri.scheme.downcase == 'ssh'
      return false unless uri.host && !uri.host.empty?
      return false if uri.password || uri.userinfo.to_s.include?(':')
      true
    end

    def initialize(config, data)
      @config = config
      @data = data.to_s
      @unpushed = false
    end

    def binding
      @binding ||= build_binding(resolved_settings)
    end

    def with_snapshot(previous_commit = nil)
      raise ArgumentError, 'with_snapshot needs a block' unless block_given?
      @unpushed = false
      settings = resolved_settings
      fetched = prepare_fetched_dir
      snapshot = nil
      begin
        snapshot, commit = build_snapshot(settings, fetched, previous_commit)
        yield snapshot, commit
      ensure
        FileUtils.rm_rf(snapshot) if snapshot
      end
    end

    private

    def resolved_settings
      @resolved_settings ||= validate_config
    end

    def build_binding(settings)
      mode = settings[:mode]
      source = mode == 'git-url' ? @config['source'] : settings[:local]
      remote = mode == 'local-git' ? settings[:url] : nil
      branch = settings[:branch]
      {
        'format' => 1,
        'installation' => Source.installation_id(@config),
        'mode' => mode,
        'source' => source,
        'remote' => remote,
        'branch' => branch,
        'source_id' => Source.binding_source_id(mode, source, remote, branch)
      }
    end

    def settings_error(text)
      self.class.settings_error(text)
    end

    def unsafe_error(text = 'the source contains a link or special file')
      UG::Error.new(77, 'source-unsafe', text, 'remove the unsafe entry from the source')
    end

    def timeout_error
      UG::Error.new(124, 'source-timeout', 'the source fetch timed out', 'check the network, then try again')
    end

    def rewritten_error
      UG::Error.new(2, 'source-rewritten', 'the source history was rewritten', 'check the source branch; the previous commit is kept')
    end

    def previous_error
      UG::Error.new(2, 'source-previous', 'the previous commit is not valid', 'check the previous commit and run ug-sync again')
    end

    def branch_missing_error
      UG::Error.new(78, 'source-branch-missing', 'the source does not have the configured branch', 'correct branch in host.yml')
    end

    def unreachable_error
      UG::Error.new(69, 'source-unreachable', 'cannot fetch the source', 'check the network and the source login, then try again')
    end

    def failed_error
      UG::Error.new(1, 'source-failed', 'the source snapshot could not be made', 'read the log and fix the source')
    end

    def validate_config
      raise settings_error('the source settings are missing') unless @config.is_a?(Hash)
      source = @config['source']
      Source.validate_source!(source)

      raw_branch = @config['branch']
      raise settings_error('branch must be text') if !raw_branch.nil? && !raw_branch.is_a?(String)
      raise settings_error('branch has a control character') if raw_branch.is_a?(String) && CONTROL_RE.match?(raw_branch)
      if raw_branch.is_a?(String) && !raw_branch.empty? && !UG.valid_branch?(raw_branch)
        raise settings_error('branch is not valid')
      end

      auth = @config['git_auth']
      if auth
        raise settings_error('git_auth must be an absolute file path') unless Source.plain_text?(auth) && auth.start_with?('/')
        guard_credential!(auth)
      end

      kind =
        if source.start_with?('/')
          classify_local(source, auth)
        elsif source =~ FILE_SCHEME
          { mode: 'git-url', url: source, protocols: 'file', ssh: false }
        elsif source =~ HTTPS_SCHEME
          { mode: 'git-url', url: source, protocols: 'https:ssh', ssh: false }
        else
          { mode: 'git-url', url: source, protocols: 'https:ssh', ssh: true }
        end

      if kind[:mode] == 'folder'
        raise settings_error('a plain local folder cannot name a branch') if @config.key?('branch')
        branch = nil
      else
        raise settings_error('missing branch') if raw_branch.nil? || raw_branch.empty?
        branch = raw_branch
      end
      { branch: branch, git_auth: auth }.merge(kind)
    end

    def credential_guard_error
      UG::Error.new(77, 'source-credential', 'owner credential refused: git_auth is not a private owner file', 'ask the owner to protect the key file')
    end

    def checkout_guard_error(kind)
      what = kind == :folder ? 'local source folder' : 'checkout'
      UG::Error.new(77, 'source-checkout', "protected checkout ref refused: the #{what} is not owner-protected", 'ask the owner to fix its ownership and mode')
    end

    def protected_local_entry?(st)
      (st.uid == Process.euid || st.uid == 0) && (st.mode & 0o022).zero?
    end

    def guard_credential!(auth)
      st = Files.lstat(auth, SystemCallError)
      raise settings_error('git_auth cannot be read') unless st
      raise credential_guard_error unless st.file? && !st.symlink?
      raise credential_guard_error unless st.uid == Process.euid && (st.mode & 0o077).zero?
      parent = File.dirname(auth)
      pst = Files.lstat(parent, SystemCallError)
      protected_parent = pst && pst.directory? && !pst.symlink? &&
                         (pst.uid == Process.euid || pst.uid == 0) &&
                         ((pst.mode & 0o022).zero? || (pst.mode & 0o1000) != 0)
      raise credential_guard_error unless protected_parent
      readable = begin
        File.file?(auth) && File.readable?(auth)
      rescue SystemCallError
        false
      end
      raise settings_error('git_auth cannot be read') unless readable
    end

    def guard_local_tree!(path, root_st, kind)
      raise checkout_guard_error(kind) unless protected_local_entry?(root_st)
      stack = [path]
      until stack.empty?
        current = stack.pop
        Dir.children(current).each do |name|
          child = File.join(current, name)
          st = Files.lstat(child, SystemCallError)
          raise settings_error('the local source cannot be read') unless st
          raise checkout_guard_error(:git) if current == path && name == '.git' && st.symlink?
          next if st.symlink?
          next unless st.directory? || st.file?
          raise checkout_guard_error(kind) unless protected_local_entry?(st)
          stack << child if st.directory?
        end
      end
    rescue SystemCallError
      raise settings_error('the local source cannot be read')
    end

    def classify_local(source, auth)
      path = File.expand_path(source)
      raise settings_error('source is missing or invalid') unless Source.normalized_local_path?(path)
      st = Files.lstat(path, SystemCallError)
      raise settings_error('the local source does not exist') unless st
      raise settings_error('the local source is not a folder') unless st.directory? && !st.symlink?
      if Source.git_repo_at?(path)
        guard_local_tree!(path, st, :git)
        url, protocols, ssh = local_remote(path, auth)
        { mode: 'local-git', local: path, url: url, protocols: protocols, ssh: ssh }
      else
        guard_local_tree!(path, st, :folder)
        readable = begin
          File.readable?(path) && File.executable?(path)
        rescue SystemCallError
          false
        end
        raise settings_error('the local source cannot be read') unless readable
        { mode: 'folder', local: path }
      end
    end

    def local_remote(source, auth)
      env = build_env('file:https:ssh', auth, false)
      status, out, _ = git(env, '-C', source, 'remote')
      raise settings_error('cannot read the local source') unless status == 0
      names = out.split(/\r?\n/).map(&:strip).reject(&:empty?)
      raise settings_error('the local source has no remote') if names.empty?
      raise settings_error('the local source has more than one remote') if names.length > 1
      name = names.first
      status, out, _ = git(env, '-C', source, 'config', '--get', "remote.#{name}.url")
      raise settings_error('cannot read the local source remote') unless status == 0
      resolved = resolve_local_remote(out, source)
      [resolved, *local_transport(resolved)]
    end

    def resolve_local_remote(raw, source)
      raw = raw.to_s.sub(/\n\z/, '')
      raise settings_error('the local source remote is not valid') if CONTROL_RE.match?(raw)
      url = raw.strip
      raise settings_error('the local source remote is not valid') if url.empty? || url.include?('~')
      return File.expand_path(url) if url.start_with?('/')
      return url if url.include?('://') || SCP_LIKE.match(url)
      raise settings_error('the local source remote is not valid') if url.include?(':')
      File.expand_path(url, source)
    end

    def local_transport(url)
      Source.validate_source!(url)
      return ['file', false] if url.start_with?('/') || url =~ FILE_SCHEME
      ['https:ssh', !!(url =~ SSH_SCHEME || SCP_LIKE.match(url))]
    rescue UG::Error
      raise settings_error('the local source remote is not valid')
    end

    def prepare_fetched_dir
      raise settings_error('the data folder is not absolute') unless @data.start_with?('/') && !CONTROL_RE.match?(@data)
      ensure_directory(@data, 0700, false)
      fetched = File.join(@data, 'fetched')
      ensure_directory(fetched, 0700, true)
      fetched
    end

    def ensure_directory(path, mode, fix_mode)
      st = begin
        Files.lstat(path)
      rescue SystemCallError
        raise unsafe_error('the source data folder cannot be read')
      end
      if st
        raise unsafe_error('the source data folder is a link') if st.symlink?
        raise unsafe_error('the source data folder is not a folder') unless st.directory?
        if fix_mode
          begin
            File.chmod(mode, path)
          rescue SystemCallError
            raise failed_error
          end
        end
      else
        begin
          FileUtils.mkdir_p(path, mode: mode)
          File.chmod(mode, path)
        rescue SystemCallError
          raise failed_error
        end
        st = Files.lstat(path, SystemCallError)
        raise unsafe_error('the source data folder is a link') if st && st.symlink?
        raise failed_error unless st && st.directory?
      end
    end

    def build_snapshot(settings, fetched, previous_commit)
      return build_folder_snapshot(settings[:local], fetched) if settings[:mode] == 'folder'
      env = build_env(settings[:protocols], settings[:git_auth], settings[:ssh])
      mirror = File.join(fetched, 'repo.git')
      commit = fetch_commit(mirror, settings[:url], settings[:branch], env, previous_commit)
      if settings[:local]
        @unpushed = local_unpushed?(settings[:local], settings[:branch], commit, mirror, env)
      end
      snapshot = with_new_snapshot(fetched) do |dir|
        materialize_git_tree(mirror, commit, dir, env)
        dir
      end
      [snapshot, commit]
    end

    def with_new_snapshot(fetched)
      dir = begin
        Dir.mktmpdir('snapshot-', fetched)
      rescue SystemCallError
        raise failed_error
      end
      begin
        yield dir
      rescue StandardError
        FileUtils.rm_rf(dir)
        raise
      end
    end

    def fetch_commit(mirror, url, branch, env, previous_commit)
      ensure_bare_mirror(mirror, env)
      refspec = "+refs/heads/#{branch}:refs/ug/candidate"
      status, _, err = git(env, '--git-dir=' + mirror, 'fetch', '--quiet', '--no-tags', '--prune', '--force', '--', url, refspec)
      if status != 0
        raise branch_missing_error if missing_branch?(err)
        raise unreachable_error
      end
      status, out, _ = git(env, '--git-dir=' + mirror, 'rev-parse', '--verify', '--quiet', 'refs/ug/candidate^{commit}')
      raise failed_error unless status == 0
      commit = out.strip
      raise failed_error unless commit =~ /\A[0-9a-f]{40,64}\z/

      if previous_commit
        prev = previous_commit.to_s
        raise previous_error unless prev =~ /\A[0-9a-fA-F]{40,64}\z/
        prev = prev.downcase
        unless prev == commit
          astat, _, _ = git(env, '--git-dir=' + mirror, 'merge-base', '--is-ancestor', prev, commit)
          raise rewritten_error unless astat == 0
        end
      end

      status, _, _ = git(env, '--git-dir=' + mirror, 'update-ref', 'refs/heads/current', commit)
      raise failed_error unless status == 0
      commit
    end

    def ensure_bare_mirror(mirror, env)
      st = begin
        Files.lstat(mirror)
      rescue SystemCallError
        raise failed_error
      end
      if st
        raise unsafe_error('the source mirror is a link') if st.symlink?
        raise failed_error unless st.directory? && Source.bare_repo_at?(mirror)
      else
        status, _, _ = git(env, 'init', '--bare', '--quiet', '--template=', mirror)
        raise failed_error unless status == 0
      end
      status, _, _ = git(env, '--git-dir=' + mirror, 'symbolic-ref', 'HEAD', 'refs/heads/current')
      raise failed_error unless status == 0
    end

    def local_unpushed?(path, branch, fetched, mirror, env)
      status, out, _ = git(env, '-C', path, 'rev-parse', '--verify', '--quiet', "refs/heads/#{branch}^{commit}")
      return false unless status == 0
      local = out.strip
      return false unless local =~ /\A[0-9a-f]{40,64}\z/
      return false if local == fetched
      status, _, _ = git(env, '--git-dir=' + mirror, 'cat-file', '-e', "#{local}^{commit}")
      return true unless status == 0
      status, _, _ = git(env, '--git-dir=' + mirror, 'merge-base', '--is-ancestor', local, fetched)
      status != 0
    end

    def missing_branch?(text)
      text = text.to_s
      text.include?("couldn't find remote ref") ||
        text.include?('Remote branch') ||
        text.include?('not a valid ref') ||
        text.include?("could not find remote ref")
    end

    def git_command(args)
      [GIT_BIN, *GIT_OPTIONS, '-c', 'core.autocrlf=false', *args]
    end

    def build_env(protocols, auth, use_ssh = false)
      home = ENV['HOME']
      home = (Dir.home rescue '/') if home.nil? || home.empty?
      env = {
        'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin',
        'HOME' => home,
        'TMPDIR' => (ENV['TMPDIR'] && !ENV['TMPDIR'].empty? ? ENV['TMPDIR'] : '/tmp'),
        'LANG' => 'C',
        'LC_ALL' => 'C',
        'GIT_CONFIG_GLOBAL' => '/dev/null',
        'GIT_CONFIG_NOSYSTEM' => '1',
        'GIT_TERMINAL_PROMPT' => '0',
        'GIT_ASKPASS' => '/usr/bin/false',
        'SSH_ASKPASS' => '/usr/bin/false',
        'SSH_ASKPASS_REQUIRE' => 'never',
        'GIT_ALLOW_PROTOCOL' => protocols,
        'GIT_SSH_VARIANT' => 'ssh',
        'GIT_SSH_COMMAND' => ssh_command(auth),
        'GIT_LFS_SKIP_SMUDGE' => '1',
        'GIT_ATTR_NOSYSTEM' => '1'
      }
      %w[USER LOGNAME].each { |key| env[key] = ENV[key] unless ENV[key].to_s.empty? }
      sock = ENV['SSH_AUTH_SOCK']
      env['SSH_AUTH_SOCK'] = sock if use_ssh && sock && !sock.empty?
      env
    end

    def ssh_command(auth)
      cmd = [SSH_BIN, *SSH_OPTIONS]
      cmd.push('-o', 'IdentitiesOnly=yes', '-i', auth) if auth
      cmd.map { |part| Shellwords.escape(part) }.join(' ')
    end

    def run_command(cmd, env, timeout)
      status, out, err = ChildProcess.run(cmd, env: env, timeout: timeout, max_output: OUT_LIMIT + 1, stderr: ERR_LIMIT)
      raise failed_error if out.bytesize > OUT_LIMIT
      [status.exitstatus || 1, out, err]
    rescue Timeout::Error
      raise timeout_error
    rescue SystemCallError, ArgumentError
      raise failed_error
    end

    def git(env, *args)
      run_command(git_command(args), env, FETCH_TIMEOUT)
    end

    def read_tree(mirror, commit, env)
      status, out, _ = git(env, '--git-dir=' + mirror, 'ls-tree', '-r', '-z', '--full-tree', commit)
      raise failed_error unless status == 0
      entries = []
      out.split("\0".b).each do |record|
        next if record.empty?
        m = /\A([0-7]{6}) ([a-z]+) ([0-9a-f]{40,64})\t(.+)\z/m.match(record)
        raise failed_error unless m
        entries << [m[1], m[2], m[3], m[4]]
      end
      entries
    end

    def safe_parts(raw_path)
      raise unsafe_error('the source contains an unsafe path') if raw_path.empty? || raw_path.start_with?('/'.b)
      parts = raw_path.split('/'.b, -1)
      raise unsafe_error('the source contains an unsafe path') if Paths.parts_problem(parts)
      parts
    end

    def create_parents(snapshot, parts)
      rel = parts.join('/')
      error = lambda { |_reason, _path, _st| raise unsafe_error('the source contains an unsafe path') }
      begin
        Paths.make_copy_parents(snapshot, rel, true, nil, nil, error)
      rescue SystemCallError
        raise failed_error
      end
      File.join(snapshot, rel)
    end

    def materialize_git_tree(mirror, commit, snapshot, env)
      entries = read_tree(mirror, commit, env)
      reader = CatFile.new(mirror, env, failed: -> { failed_error }, timeout: -> { timeout_error })
      begin
        entries.each do |mode, type, sha, raw_path|
          unless (mode == '100644' || mode == '100755') && type == 'blob'
            raise unsafe_error('the source contains a link or submodule')
          end
          parts = safe_parts(raw_path)
          dest = create_parents(snapshot, parts)
          reader.write_blob(sha, dest, mode == '100755' ? 0500 : 0400)
        end
        reader.finish
      ensure
        reader.close
      end
    end

    def build_folder_snapshot(path, fetched)
      with_new_snapshot(fetched) do |snapshot|
        digest = Digest::SHA256.new
        walk_folder(path, snapshot, digest)
        [snapshot, "local-#{digest.hexdigest}"]
      end
    end

    def walk_folder(src, snapshot, digest)
      error = lambda do |reason, _path, _st|
        if reason == :link || reason == :special
          raise unsafe_error('the source contains a link or special file')
        end
        raise failed_error
      end
      Paths.walk(src, error: error) do |rel, path, st|
        dest = File.join(snapshot, rel)
        if st.directory?
          digest.update("D #{rel}\0")
          begin
            Dir.mkdir(dest, 0700)
          rescue SystemCallError
            raise failed_error
          end
        else
          executable = (st.mode & 0111) != 0
          digest.update("F #{rel}\0#{executable ? 'x' : '-'}\0#{st.size}\0")
          Paths.copy_file(path, dest, lst: st, mode: executable ? 0o500 : 0o400, error: error) do |bytes|
            digest.update(bytes)
          end
        end
      end
    rescue UG::Error
      raise
    rescue SystemCallError
      raise failed_error
    end

    class CatFile
      def initialize(mirror, env, failed:, timeout:)
        @failed = failed
        @timeout = timeout
        @deadline = ChildProcess.monotonic + FETCH_TIMEOUT
        @buf = ''.b
        @pid = nil
        in_r, @in = IO.pipe
        @out, out_w = IO.pipe
        @pid = Process.spawn(
          env, GIT_BIN, *GIT_OPTIONS,
          "--git-dir=#{mirror}", 'cat-file', '--batch',
          in: in_r, out: out_w, err: '/dev/null', pgroup: true, unsetenv_others: true
        )
        in_r.close
        out_w.close
      rescue StandardError
        [in_r, out_w, @in, @out].each { |io| close_io(io) }
        ChildProcess.stop(@pid, grace: 0.5) if @pid
        @pid = nil
        raise @failed.call
      end

      def write_blob(sha, dest, mode)
        @in.write(sha + "\n")
        @in.flush
        line = read_line
        m = /\A([0-9a-f]{40,64}) blob ([0-9]+)\z/.match(line)
        raise @failed.call unless m && m[1] == sha
        size = m[2].to_i
        file = File.open(dest, File::WRONLY | File::CREAT | File::EXCL, 0600)
        begin
          file.binmode
          left = size
          while left > 0
            chunk = take_bytes([left, 65536].min)
            file.write(chunk)
            left -= chunk.bytesize
          end
          raise @failed.call unless take_bytes(1) == "\n"
          file.flush
          file.chmod(mode)
        ensure
          close_io(file)
        end
      rescue SystemCallError, IOError
        raise @failed.call
      end

      def finish
        close_io(@in)
        status = wait_exit
        raise @failed.call unless status && status.exitstatus == 0
      end

      def close
        close_io(@in)
        close_io(@out)
        ChildProcess.stop(@pid, grace: 0.5) if @pid
        @pid = nil
      end

      private

      def close_io(io)
        io.close if io && !io.closed?
      rescue StandardError
        nil
      end

      def wait_exit
        status = ChildProcess.wait_until(@pid, @deadline)
        unless status
          ChildProcess.stop(@pid, grace: 0.5)
          raise @timeout.call
        end
        status
      rescue Errno::ECHILD
        nil
      ensure
        @pid = nil
      end

      def read_line
        loop do
          idx = @buf.index("\n")
          if idx
            line = @buf.slice!(0, idx)
            @buf.slice!(0, 1)
            return line
          end
          raise @failed.call if @buf.bytesize > 1024
          fill
        end
      end

      def take_bytes(count)
        out = ''.b
        while out.bytesize < count
          fill if @buf.empty?
          take = [count - out.bytesize, @buf.bytesize].min
          out << @buf.slice!(0, take)
        end
        out
      end

      def fill
        remaining = @deadline - ChildProcess.monotonic
        raise @timeout.call if remaining <= 0
        ready = IO.select([@out], nil, nil, remaining)
        raise @timeout.call unless ready
        chunk = begin
          @out.read_nonblock(65536)
        rescue IO::WaitReadable
          return
        rescue EOFError
          raise @failed.call
        end
        raise @failed.call if chunk.nil? || chunk.empty?
        @buf << chunk
      end
    end
  end
end
