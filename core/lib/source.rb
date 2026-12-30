require_relative 'sync' unless defined?(UG::Error)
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
      return nil unless doc.is_a?(Hash)
      return nil unless BINDING_CORE_FIELDS.all? { |key| doc.key?(key) }
      BINDING_CORE_FIELDS.each_with_object({}) { |key, out| out[key] = doc[key] }
    end

    def self.plan_id(doc)
      core = binding_core(doc)
      return nil unless core
      Digest::SHA256.hexdigest(JSON.generate(core))
    end

    def self.binding_doc?(doc)
      return false unless doc.is_a?(Hash)
      core = binding_core(doc)
      return false unless core && binding_core_valid?(core)
      plan = doc['plan_id']
      return false unless plan.is_a?(String) && HEX64.match?(plan)
      return false unless plan == Digest::SHA256.hexdigest(JSON.generate(core))
      approved = doc['approved_at']
      approved.is_a?(String) && !approved.empty? && approved !~ /[\x00-\x1f\x7f]/
    end

    def self.binding_core_valid?(core)
      return false unless core.is_a?(Hash)
      return false unless core['format'] == 1
      installation = core['installation']
      return false unless installation.is_a?(String) && HEX64.match?(installation)
      mode = core['mode']
      return false unless BINDING_MODES.include?(mode)
      source = core['source']
      return false unless source.is_a?(String) && source.valid_encoding? && !source.empty? && source !~ /[\x00-\x1f\x7f]/
      remote = core['remote']
      branch = core['branch']
      case mode
      when 'local-git'
        return false unless normalized_local_path?(source)
        return false unless valid_binding_remote?(remote)
        return false unless branch.is_a?(String) && UG.valid_branch?(branch)
      when 'folder'
        return false unless normalized_local_path?(source)
        return false unless remote.nil? && branch.nil?
      when 'git-url'
        return false if source.start_with?('/')
        begin
          Source.validate_source!(source)
        rescue UG::Error
          return false
        end
        return false unless remote.nil?
        return false unless branch.is_a?(String) && UG.valid_branch?(branch)
      end
      expected =
        if mode == 'git-url'
          Digest::SHA256.hexdigest(JSON.generate([source, branch]))
        else
          Digest::SHA256.hexdigest(JSON.generate([mode, source, remote, branch]))
        end
      core['source_id'] == expected
    end

    def self.normalized_local_path?(path)
      path.is_a?(String) && path.valid_encoding? && path.start_with?('/') && path.length > 1 &&
        path !~ /[\x00-\x1f\x7f]/ && File.expand_path(path) == path
    end

    def self.valid_binding_remote?(remote)
      return false unless remote.is_a?(String) && remote.valid_encoding?
      return false if remote.empty? || remote.include?('~') || remote =~ /[\x00-\x1f\x7f]/
      return normalized_local_path?(remote) if remote.start_with?('/')
      begin
        Source.validate_source!(remote)
      rescue UG::Error
        return false
      end
      !remote.start_with?('/')
    end

    def self.binding_state(binding, stored)
      binding = {} unless binding.is_a?(Hash)
      mode = binding['mode']
      if mode == 'git-url'
        return { 'status' => 'explicit', 'changes' => [], 'requires_approval' => false, 'plan_id' => nil }
      end
      core = binding_core(binding)
      computed = core ? Digest::SHA256.hexdigest(JSON.generate(core)) : nil
      if stored.nil?
        if mode == 'folder'
          return { 'status' => 'plain-folder', 'changes' => [], 'requires_approval' => false, 'plan_id' => nil }
        end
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

    def self.binding_status(config, data: nil)
      source = new(config, '')
      binding = source.binding
      stored = data.nil? ? nil : read_binding(data)
      binding_state(binding, stored).merge('binding' => binding)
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

    def self.read_binding(data)
      dir = data.to_s
      dir_st = begin
        File.lstat(dir)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        raise binding_unsafe('the source binding path cannot be read')
      end
      if dir_st && (dir_st.symlink? || !dir_st.directory?)
        raise binding_unsafe('the owner data folder is missing or unsafe')
      end
      path = binding_path(dir)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        raise binding_unsafe('the source binding path cannot be read')
      end
      return nil unless st
      unless st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o600
        raise binding_unsafe('the source binding is not a plain owner file')
      end
      raise binding_unsafe('the source binding is not valid') if st.size > 65_536
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |file| file.read(65_537) }
      rescue SystemCallError
        raise binding_unsafe('the source binding path cannot be read')
      end
      raise binding_unsafe('the source binding is not valid') unless raw.is_a?(String) && raw.bytesize <= 65_536
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        raise binding_unsafe('the source binding is not valid')
      end
      raise binding_unsafe('the source binding is not valid') unless binding_doc?(doc)
      doc
    end

    def self.write_binding(data, doc, now: Time.now.utc.strftime('%Y-%m-%dT%H:%M:%SZ'))
      core = binding_core(doc)
      raise binding_unsafe('the source binding is not valid') unless core && binding_core_valid?(core)
      stored = core.merge(
        'plan_id' => Digest::SHA256.hexdigest(JSON.generate(core)),
        'approved_at' => now
      )
      raise binding_unsafe('the source binding is not valid') unless binding_doc?(stored)
      dir = data.to_s
      st = begin
        File.lstat(dir)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        raise binding_unsafe('the owner data folder is missing or unsafe')
      end
      unless st && st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o777) == 0o700
        raise binding_unsafe('the owner data folder is missing or unsafe')
      end
      path = binding_path(dir)
      existing = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        nil
      rescue SystemCallError
        raise binding_unsafe('the source binding path cannot be read')
      end
      if existing && !(existing.file? && !existing.symlink? && existing.uid == Process.euid)
        raise binding_unsafe('the source binding is not a plain owner file')
      end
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
      if doc.is_a?(Hash) && doc['error'].is_a?(Hash)
        failure = doc['error']
        raise Error.new(failure['code'].to_i, failure['id'].to_s, failure['text'].to_s, failure['do'].to_s)
      end
      if doc.is_a?(Hash) && doc.key?('code') && !doc.key?('source_binding') && !doc.key?('mode')
        raise Error.new(doc['code'].to_i, doc['id'].to_s, doc['text'].to_s, doc['do'].to_s)
      end
      preview =
        if doc.is_a?(Hash) && doc['source_binding'].is_a?(Hash)
          doc['source_binding']
        elsif doc.is_a?(Hash) && doc.key?('mode') && doc.key?('status')
          doc
        end
      raise binding_not_approved unless preview.is_a?(Hash)
      status = preview['status']
      if %w[bound explicit plain-folder].include?(status)
        raise Error.new(2, 'source-binding', 'nothing to approve', 'the source binding needs no approval')
      end
      raise binding_not_approved unless %w[approval-required changed].include?(status) && preview['requires_approval'] == true
      core = binding_core(preview)
      raise binding_not_approved unless core && binding_core_valid?(core)
      expected = Digest::SHA256.hexdigest(JSON.generate(core))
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
      temp = nil
      begin
        temp = Dir.mktmpdir('ug-source-preview-')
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
        enriched = config.merge('source_binding' => binding)
        places = UG::Places.new(enriched, owner, store)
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
      ensure
        FileUtils.rm_rf(temp) if temp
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

    def self.local_folder?(source)
      return false unless source.is_a?(String) && source.start_with?('/')
      st = File.lstat(source)
      return false unless st.directory? && !st.symlink?
      return false if File.exist?(File.join(source, '.git'))
      return false if File.file?(File.join(source, 'HEAD')) && File.directory?(File.join(source, 'objects'))
      true
    rescue SystemCallError
      false
    end

    def self.validate_source!(source)
      unless source.is_a?(String) && source.valid_encoding? && !source.empty? && source !~ /[\x00-\x1f\x7f]/ && !source.start_with?('-')
        raise settings_error('source is missing or invalid')
      end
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
      rest.start_with?('///') && !rest.start_with?('////') && rest.length > 3 && url !~ /[\x00-\x20\x7f]/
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

    def self.valid_https_url?(url)
      return false unless url =~ HTTPS_SCHEME
      return false if url =~ /[\x00-\x20\x7f]/
      auth = authority(url, HTTPS_SCHEME)
      return false if auth.empty? || auth.include?('@') || !host_port?(auth)
      uri = begin
        URI.parse(url)
      rescue URI::InvalidURIError, ArgumentError
        return false
      end
      return false unless uri.scheme && uri.scheme.downcase == 'https'
      return false unless uri.host && !uri.host.empty?
      return false if uri.userinfo || uri.password || uri.user
      true
    rescue URI::InvalidURIError, ArgumentError
      false
    end

    def self.valid_ssh_url?(url)
      return false unless url =~ SSH_SCHEME
      return false if url =~ /[\x00-\x20\x7f]/
      auth = authority(url, SSH_SCHEME)
      return false if auth.empty?
      hostport = auth
      if auth.include?('@')
        return false if auth.count('@') != 1
        userinfo, hostport = auth.split('@', 2)
        return false if userinfo.empty? || userinfo.include?(':')
        return false unless userinfo =~ /\A[A-Za-z0-9._-]+\z/
      end
      return false unless host_port?(hostport)
      uri = begin
        URI.parse(url)
      rescue URI::InvalidURIError, ArgumentError
        return false
      end
      return false unless uri.scheme && uri.scheme.downcase == 'ssh'
      return false unless uri.host && !uri.host.empty?
      return false if uri.password || uri.userinfo.to_s.include?(':')
      true
    rescue URI::InvalidURIError, ArgumentError
      false
    end

    def self.monotonic
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def self.kill_process(pid)
      return if pid.nil?
      begin
        Process.kill('TERM', -pid)
      rescue Errno::ESRCH, Errno::EPERM
        begin
          Process.kill('TERM', pid)
        rescue Errno::ESRCH, Errno::EPERM
        end
      end
      limit = monotonic + 0.5
      loop do
        reaped = begin
          Process.waitpid(pid, Process::WNOHANG)
        rescue Errno::ECHILD, Errno::ESRCH
          :gone
        end
        break if reaped
        break if monotonic > limit
        sleep 0.01
      end
      begin
        Process.kill('KILL', -pid)
      rescue Errno::ESRCH, Errno::EPERM
        begin
          Process.kill('KILL', pid)
        rescue Errno::ESRCH, Errno::EPERM
        end
      end
      begin
        Process.waitpid(pid)
      rescue Errno::ECHILD, Errno::ESRCH
      end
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
      source_id =
        if mode == 'git-url'
          Digest::SHA256.hexdigest(JSON.generate([source, branch]))
        else
          Digest::SHA256.hexdigest(JSON.generate([mode, source, remote, branch]))
        end
      {
        'format' => 1,
        'installation' => Source.installation_id(@config),
        'mode' => mode,
        'source' => source,
        'remote' => remote,
        'branch' => branch,
        'source_id' => source_id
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
      if !raw_branch.nil? && !raw_branch.is_a?(String)
        raise settings_error('branch must be text')
      end
      if raw_branch.is_a?(String) && raw_branch =~ /[\x00-\x1f\x7f]/
        raise settings_error('branch has a control character')
      end
      if raw_branch.is_a?(String) && !raw_branch.empty? && !valid_branch_name?(raw_branch)
        raise settings_error('branch is not valid')
      end

      auth = @config['git_auth']
      if auth
        raise settings_error('git_auth must be an absolute file path') unless auth.is_a?(String) && auth.start_with?('/') && auth !~ /[\x00-\x1f\x7f]/
        guard_credential!(auth)
      end

      kind =
        if source.start_with?('/')
          classify_local(source, auth)
        elsif source =~ FILE_SCHEME
          { kind: :git, url: source, protocols: 'file', ssh: false }
        elsif source =~ HTTPS_SCHEME
          { kind: :git, url: source, protocols: 'https:ssh', ssh: false }
        else
          { kind: :git, url: source, protocols: 'https:ssh', ssh: true }
        end

      if kind[:kind] == :folder
        raise settings_error('a plain local folder cannot name a branch') if @config.key?('branch')
        branch = nil
      else
        raise settings_error('missing branch') if raw_branch.nil? || raw_branch.empty?
        branch = raw_branch
      end
      mode =
        if source.start_with?('/')
          kind[:kind] == :folder ? 'folder' : 'local-git'
        else
          'git-url'
        end
      { branch: branch, git_auth: auth, mode: mode }.merge(kind)
    end

    def valid_branch_name?(branch)
      UG.valid_branch?(branch)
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
      st = begin
        File.lstat(auth)
      rescue Errno::ENOENT, Errno::ENOTDIR
        raise settings_error('git_auth cannot be read')
      rescue SystemCallError
        raise settings_error('git_auth cannot be read')
      end
      raise credential_guard_error unless st.file? && !st.symlink?
      raise credential_guard_error unless st.uid == Process.euid && (st.mode & 0o077).zero?
      parent = File.dirname(auth)
      pst = begin
        File.lstat(parent)
      rescue SystemCallError
        nil
      end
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
        entries = begin
          Dir.entries(current)
        rescue SystemCallError
          raise settings_error('the local source cannot be read')
        end
        entries.each do |name|
          next if name == '.' || name == '..'
          child = File.join(current, name)
          st = begin
            File.lstat(child)
          rescue SystemCallError
            raise settings_error('the local source cannot be read')
          end
          raise checkout_guard_error(:git) if current == path && name == '.git' && st.symlink?
          next if st.symlink?
          next unless st.directory? || st.file?
          raise checkout_guard_error(kind) unless protected_local_entry?(st)
          stack << child if st.directory?
        end
      end
    end

    def classify_local(source, auth)
      path = File.expand_path(source)
      unless path.start_with?('/') && path.length > 1 && path !~ /[\x00-\x1f\x7f]/
        raise settings_error('source is missing or invalid')
      end
      st = begin
        File.lstat(path)
      rescue SystemCallError
        nil
      end
      raise settings_error('the local source does not exist') unless st
      raise settings_error('the local source is not a folder') unless st.directory? && !st.symlink?
      if git_repo_at?(path)
        guard_local_tree!(path, st, :git)
        url, protocols, ssh = local_remote(path, auth)
        { kind: :git, local: path, url: url, protocols: protocols, ssh: ssh }
      else
        guard_local_tree!(path, st, :folder)
        readable = begin
          File.readable?(path) && File.executable?(path)
        rescue SystemCallError
          false
        end
        raise settings_error('the local source cannot be read') unless readable
        { kind: :folder, local: path }
      end
    end

    def git_repo_at?(path)
      return true if File.exist?(File.join(path, '.git'))
      File.file?(File.join(path, 'HEAD')) && File.directory?(File.join(path, 'objects'))
    rescue SystemCallError
      false
    end

    def local_remote(source, auth)
      env = build_env('file:https:ssh', auth, false)
      status, out, _ = run_command(git_command(['-C', source, 'remote']), env, FETCH_TIMEOUT)
      raise settings_error('cannot read the local source') unless status == 0
      names = out.split(/\r?\n/).map(&:strip).reject(&:empty?)
      raise settings_error('the local source has no remote') if names.empty?
      raise settings_error('the local source has more than one remote') if names.length > 1
      name = names.first
      status, out, _ = run_command(git_command(['-C', source, 'config', '--get', "remote.#{name}.url"]), env, FETCH_TIMEOUT)
      raise settings_error('cannot read the local source remote') unless status == 0
      raw = out.to_s.sub(/\n\z/, '')
      raise settings_error('the local source remote is not valid') if raw =~ /[\x00-\x1f\x7f]/
      url = raw.strip
      raise settings_error('the local source remote is not valid') if url.empty? || url.include?('~')
      resolved = resolve_local_remote(url, source)
      [resolved, local_protocols(resolved), ssh_url?(resolved)]
    end

    def ssh_url?(url)
      url =~ SSH_SCHEME || SCP_LIKE.match(url)
    end

    def resolve_local_remote(url, source)
      invalid = url.nil? || url.empty? || url.include?('~') || url =~ /[\x00-\x1f\x7f]/
      raise settings_error('the local source remote is not valid') if invalid
      return File.expand_path(url) if url.start_with?('/')
      return url if url.include?('://') || SCP_LIKE.match(url)
      raise settings_error('the local source remote is not valid') if url.include?(':')
      File.expand_path(url, source)
    end

    def local_protocols(url)
      Source.validate_source!(url)
      return 'file' if url.start_with?('/') || url =~ FILE_SCHEME
      'https:ssh'
    rescue UG::Error
      raise settings_error('the local source remote is not valid')
    end

    def prepare_fetched_dir
      raise settings_error('the data folder is not absolute') unless @data.start_with?('/') && @data !~ /[\x00-\x1f\x7f]/
      ensure_directory(@data, 0700, false)
      fetched = File.join(@data, 'fetched')
      ensure_directory(fetched, 0700, true)
      fetched
    end

    def ensure_directory(path, mode, fix_mode)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT
        nil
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
        st = begin
          File.lstat(path)
        rescue SystemCallError
          nil
        end
        raise unsafe_error('the source data folder is a link') if st && st.symlink?
        raise failed_error unless st && st.directory?
      end
    end

    def build_snapshot(settings, fetched, previous_commit)
      if settings[:kind] == :folder
        return build_folder_snapshot(settings[:local], fetched)
      end
      env = build_env(settings[:protocols], settings[:git_auth], settings[:ssh])
      mirror = File.join(fetched, 'repo.git')
      commit = fetch_commit(mirror, settings[:url], settings[:branch], env, previous_commit)
      if settings[:local]
        @unpushed = local_unpushed?(settings[:local], settings[:branch], commit, mirror, env)
      end
      snapshot = make_snapshot_dir(fetched)
      begin
        materialize_git_tree(mirror, commit, snapshot, env)
      rescue StandardError
        FileUtils.rm_rf(snapshot)
        raise
      end
      [snapshot, commit]
    end

    def make_snapshot_dir(fetched)
      begin
        Dir.mktmpdir('snapshot-', fetched)
      rescue SystemCallError
        raise failed_error
      end
    end

    def fetch_commit(mirror, url, branch, env, previous_commit)
      ensure_bare_mirror(mirror, env)
      refspec = "+refs/heads/#{branch}:refs/ug/candidate"
      status, _, err = run_command(
        git_command(['--git-dir=' + mirror, 'fetch', '--quiet', '--no-tags', '--prune', '--force', '--', url, refspec]),
        env,
        FETCH_TIMEOUT
      )
      if status != 0
        raise branch_missing_error if missing_branch?(err)
        raise unreachable_error
      end
      status, out, _ = run_command(
        git_command(['--git-dir=' + mirror, 'rev-parse', '--verify', '--quiet', 'refs/ug/candidate^{commit}']),
        env,
        FETCH_TIMEOUT
      )
      raise failed_error unless status == 0
      commit = out.strip
      raise failed_error unless commit =~ /\A[0-9a-f]{40,64}\z/

      if previous_commit
        prev = previous_commit.to_s
        raise previous_error unless prev =~ /\A[0-9a-fA-F]{40,64}\z/
        prev = prev.downcase
        unless prev == commit
          astat, _, _ = run_command(
            git_command(['--git-dir=' + mirror, 'merge-base', '--is-ancestor', prev, commit]),
            env,
            FETCH_TIMEOUT
          )
          raise rewritten_error unless astat == 0
        end
      end

      status, _, _ = run_command(
        git_command(['--git-dir=' + mirror, 'update-ref', 'refs/heads/current', commit]),
        env,
        FETCH_TIMEOUT
      )
      raise failed_error unless status == 0
      commit
    end

    def ensure_bare_mirror(mirror, env)
      st = begin
        File.lstat(mirror)
      rescue Errno::ENOENT
        nil
      rescue SystemCallError
        raise failed_error
      end
      if st
        raise unsafe_error('the source mirror is a link') if st.symlink?
        raise failed_error unless st.directory?
        raise failed_error unless File.directory?(File.join(mirror, 'objects')) && File.file?(File.join(mirror, 'HEAD'))
      else
        status, _, _ = run_command(
          git_command(['init', '--bare', '--quiet', '--template=', mirror]),
          env,
          FETCH_TIMEOUT
        )
        raise failed_error unless status == 0
      end
      status, _, _ = run_command(
        git_command(['--git-dir=' + mirror, 'symbolic-ref', 'HEAD', 'refs/heads/current']),
        env,
        FETCH_TIMEOUT
      )
      raise failed_error unless status == 0
    end

    def local_unpushed?(path, branch, fetched, mirror, env)
      status, out, _ = run_command(
        git_command(['-C', path, 'rev-parse', '--verify', '--quiet', "refs/heads/#{branch}^{commit}"]),
        env,
        FETCH_TIMEOUT
      )
      return false unless status == 0
      local = out.strip
      return false unless local =~ /\A[0-9a-f]{40,64}\z/
      return false if local == fetched
      status, _, _ = run_command(
        git_command(['--git-dir=' + mirror, 'cat-file', '-e', "#{local}^{commit}"]),
        env,
        FETCH_TIMEOUT
      )
      return true unless status == 0
      status, _, _ = run_command(
        git_command(['--git-dir=' + mirror, 'merge-base', '--is-ancestor', local, fetched]),
        env,
        FETCH_TIMEOUT
      )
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
      [GIT_BIN, '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false', '-c', 'core.autocrlf=false'] + args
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
      env['USER'] = ENV['USER'] if ENV['USER'] && !ENV['USER'].empty?
      env['LOGNAME'] = ENV['LOGNAME'] if ENV['LOGNAME'] && !ENV['LOGNAME'].empty?
      sock = ENV['SSH_AUTH_SOCK']
      env['SSH_AUTH_SOCK'] = sock if use_ssh && sock && !sock.empty?
      env
    end

    def ssh_command(auth)
      cmd = [
        SSH_BIN, '-F', '/dev/null',
        '-o', 'BatchMode=yes',
        '-o', 'StrictHostKeyChecking=yes',
        '-o', 'ForwardAgent=no',
        '-o', 'ForwardX11=no',
        '-o', 'ClearAllForwardings=yes',
        '-o', 'PermitLocalCommand=no',
        '-o', 'PasswordAuthentication=no',
        '-o', 'KbdInteractiveAuthentication=no',
        '-o', 'PreferredAuthentications=publickey',
        '-o', 'ConnectTimeout=15'
      ]
      if auth
        cmd << '-o' << 'IdentitiesOnly=yes'
        cmd << '-i' << auth
      end
      cmd.map { |part| Shellwords.escape(part) }.join(' ')
    end

    def run_command(cmd, env, timeout)
      out_r, out_w = IO.pipe
      err_r, err_w = IO.pipe
      pid = nil
      pgid = nil
      begin
        pid = Process.spawn(env, *cmd, in: '/dev/null', out: out_w, err: err_w, pgroup: true, unsetenv_others: true)
        pgid = pid
      rescue SystemCallError, ArgumentError
        [out_r, out_w, err_r, err_w].each { |io| begin; io.close; rescue StandardError; end }
        raise failed_error
      end
      out_w.close
      err_w.close
      out = ''.b
      err = ''.b
      deadline = Source.monotonic + timeout
      status = nil
      open = [out_r, err_r]
      begin
        loop do
          if status.nil?
            reaped = false
            begin
              wpid, st = Process.waitpid2(pid, Process::WNOHANG)
              if wpid
                status = st
                reaped = true
              end
            rescue Errno::ECHILD
              status = :gone
              reaped = true
            end
            pid = nil if reaped && status != :gone
          end
          ready = open.empty? ? nil : IO.select(open, nil, nil, status ? 0.0 : 0.02)
          if ready
            ready[0].each do |io|
              chunk = begin
                io.read_nonblock(65536)
              rescue IO::WaitReadable
                nil
              rescue EOFError
                :eof
              end
              if chunk == :eof
                open.delete(io)
                begin; io.close; rescue StandardError; end
              elsif chunk && !chunk.empty?
                if io == out_r
                  if out.bytesize + chunk.bytesize > OUT_LIMIT
                    raise failed_error
                  end
                  out << chunk
                else
                  err << chunk if err.bytesize < ERR_LIMIT
                end
              end
            end
          end
          break if status && open.empty?
          if Source.monotonic > deadline
            Source.kill_process(pgid) if pgid
            pid = nil
            pgid = nil
            raise timeout_error
          end
        end
      rescue UG::Error
        Source.kill_process(pgid) if pgid
        pid = nil
        pgid = nil
        raise
      rescue StandardError
        Source.kill_process(pgid) if pgid
        pid = nil
        pgid = nil
        raise failed_error
      ensure
        [out_r, err_r].each { |io| begin; io.close unless io.closed?; rescue StandardError; end }
        if pgid && pid
          Source.kill_process(pgid)
          pid = nil
          pgid = nil
        end
      end
      code = status.is_a?(Process::Status) ? (status.exitstatus || 1) : 1
      [code, out, err]
    end

    def read_tree(mirror, commit, env)
      status, out, _ = run_command(
        git_command(['--git-dir=' + mirror, 'ls-tree', '-r', '-z', '--full-tree', commit]),
        env,
        FETCH_TIMEOUT
      )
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
      raise unsafe_error('the source contains an unsafe path') if parts.empty?
      parts.each do |seg|
        down = seg.downcase
        if seg.empty? || seg == '.'.b || seg == '..'.b || down == '.git'.b || down.start_with?('.ug-'.b)
          raise unsafe_error('the source contains an unsafe path')
        end
      end
      parts
    end

    def create_parents(snapshot, parts)
      cur = snapshot.b
      parts[0...-1].each do |seg|
        cur = cur + '/'.b + seg
        begin
          Dir.mkdir(cur, 0700)
        rescue Errno::EEXIST
          st = begin
            File.lstat(cur)
          rescue SystemCallError
            raise failed_error
          end
          raise unsafe_error('the source contains an unsafe path') unless st.directory? && !st.symlink?
        rescue SystemCallError
          raise failed_error
        end
      end
      cur + '/'.b + parts[-1]
    end

    def materialize_git_tree(mirror, commit, snapshot, env)
      entries = read_tree(mirror, commit, env)
      reader = CatFile.new(mirror, env)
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
      snapshot = make_snapshot_dir(fetched)
      digest = Digest::SHA256.new
      begin
        walk_folder(path, ''.b, snapshot.b, digest)
      rescue StandardError
        FileUtils.rm_rf(snapshot)
        raise
      end
      [snapshot, "local-#{digest.hexdigest}"]
    end

    def walk_folder(src, rel, dest_root, digest)
      entries = begin
        Dir.entries(src)
      rescue SystemCallError
        raise failed_error
      end
      entries.sort_by { |name| name.b }.each do |name|
        next if name == '.' || name == '..'
        src_path = src.b + '/'.b + name.b
        rel_path = rel.empty? ? name.b : rel + '/'.b + name.b
        st = begin
          File.lstat(src_path)
        rescue SystemCallError
          raise failed_error
        end
        if st.symlink?
          raise unsafe_error('the source contains a link or special file')
        elsif st.directory?
          digest.update("D ".b + rel_path + "\0".b)
          dest_path = dest_root + '/'.b + rel_path
          begin
            Dir.mkdir(dest_path, 0700)
          rescue SystemCallError
            raise failed_error
          end
          walk_folder(src_path, rel_path, dest_root, digest)
        elsif st.file?
          executable = (st.mode & 0111) != 0
          digest.update("F ".b + rel_path + "\0".b + (executable ? 'x' : '-').b + "\0".b + st.size.to_s.b + "\0".b)
          dest_path = dest_root + '/'.b + rel_path
          copy_folder_file(src_path, dest_path, executable, digest)
        else
          raise unsafe_error('the source contains a link or special file')
        end
      end
    end

    def copy_folder_file(src, dest, executable, digest)
      source = begin
        File.open(src, 'rb')
      rescue SystemCallError
        raise failed_error
      end
      target = begin
        File.open(dest, File::WRONLY | File::CREAT | File::EXCL, 0600)
      rescue SystemCallError
        source.close rescue nil
        raise failed_error
      end
      begin
        target.binmode
        loop do
          chunk = source.read(65536)
          break if chunk.nil? || chunk.empty?
          digest.update(chunk)
          target.write(chunk)
        end
        target.flush
        target.chmod(executable ? 0500 : 0400)
      rescue SystemCallError
        raise failed_error
      ensure
        source.close rescue nil
        target.close rescue nil
      end
    end

    class CatFile
      def initialize(mirror, env)
        @deadline = Source.monotonic + FETCH_TIMEOUT
        @buf = ''.b
        @pid = nil
        in_r, @in = IO.pipe
        @out, out_w = IO.pipe
        @pid = Process.spawn(
          env,
          GIT_BIN, '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false',
          "--git-dir=#{mirror}", 'cat-file', '--batch',
          in: in_r, out: out_w, err: '/dev/null', pgroup: true, unsetenv_others: true
        )
        in_r.close
        out_w.close
      rescue StandardError
        begin; in_r.close if in_r && !in_r.closed?; rescue StandardError; end
        begin; out_w.close if out_w && !out_w.closed?; rescue StandardError; end
        begin; @in.close if @in && !@in.closed?; rescue StandardError; end
        begin; @out.close if @out && !@out.closed?; rescue StandardError; end
        Source.kill_process(@pid) if @pid
        @pid = nil
        raise UG::Error.new(1, 'source-failed', 'the source snapshot could not be made', 'read the log and fix the source')
      end

      def write_blob(sha, dest, mode)
        begin
          @in.write(sha + "\n")
          @in.flush
        rescue SystemCallError, IOError
          raise failed_error
        end
        line = read_line
        if line == "#{sha} missing"
          raise failed_error
        end
        m = /\A([0-9a-f]{40,64}) blob ([0-9]+)\z/.match(line)
        raise failed_error unless m && m[1] == sha
        size = m[2].to_i
        file = begin
          File.open(dest, File::WRONLY | File::CREAT | File::EXCL, 0600)
        rescue SystemCallError
          raise failed_error
        end
        begin
          file.binmode
          left = size
          while left > 0
            chunk = take_bytes([left, 65536].min)
            begin
              file.write(chunk)
            rescue SystemCallError, IOError
              raise failed_error
            end
            left -= chunk.bytesize
          end
          raise failed_error unless take_bytes(1) == "\n"
          begin
            file.flush
            file.chmod(mode)
          rescue SystemCallError, IOError
            raise failed_error
          end
        ensure
          begin; file.close; rescue StandardError; end
        end
      end

      def finish
        begin
          @in.close unless @in.closed?
        rescue IOError
        end
        status = wait_exit
        raise failed_error unless status && status.exitstatus == 0
      end

      def close
        begin; @in.close unless @in.closed?; rescue IOError; end
        begin; @out.close unless @out.closed?; rescue IOError; end
        if @pid
          Source.kill_process(@pid)
          @pid = nil
        end
      end

      private

      def failed_error
        UG::Error.new(1, 'source-failed', 'the source snapshot could not be made', 'read the log and fix the source')
      end

      def timeout_error
        UG::Error.new(124, 'source-timeout', 'the source fetch timed out', 'check the network, then try again')
      end

      def wait_exit
        loop do
          begin
            wpid, st = Process.waitpid2(@pid, Process::WNOHANG)
          rescue Errno::ECHILD
            @pid = nil
            return nil
          end
          if wpid
            @pid = nil
            return st
          end
          if @pid.nil?
            return nil
          end
          if Source.monotonic > @deadline
            Source.kill_process(@pid)
            @pid = nil
            raise timeout_error
          end
          sleep 0.005
        end
      end

      def read_line
        loop do
          idx = @buf.index("\n")
          if idx
            line = @buf.slice!(0, idx)
            @buf.slice!(0, 1)
            return line
          end
          raise failed_error if @buf.bytesize > 1024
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
        remaining = @deadline - Source.monotonic
        raise timeout_error if remaining <= 0
        ready = IO.select([@out], nil, nil, remaining)
        raise timeout_error unless ready
        chunk = begin
          @out.read_nonblock(65536)
        rescue IO::WaitReadable
          return
        rescue EOFError
          raise failed_error
        end
        raise failed_error if chunk.nil? || chunk.empty?
        @buf << chunk
      end
    end
  end
end
