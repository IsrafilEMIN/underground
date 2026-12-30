require 'etc'
require 'digest'
require 'json'
require 'open3'
require 'time'
require 'timeout'
require 'yaml'
require 'tempfile'
require_relative 'tools'

module UG
  LIVE_PORTS = [22, 8377, 443].freeze

  def self.validate_proxy_port!(port)
    return unless port.is_a?(Integer) && LIVE_PORTS.include?(port)
    raise Error.new(78, 'settings', "proxy_port #{port} is a live port; choose a test port until the live installation is off",
                    'choose a test port that is not 22, 8377 or 443, then run ug-sync again')
  end

  def self.source_id(config)
    binding = config.is_a?(Hash) ? config['source_binding'] : nil
    if binding.is_a?(Hash) && binding['source_id'].is_a?(String) &&
       /\A[0-9a-f]{64}\z/.match?(binding['source_id'])
      return binding['source_id']
    end
    Digest::SHA256.hexdigest(JSON.generate(config.values_at('source', 'branch')))
  end

  KEY_NAME_RE = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/.freeze
  GRANT_AUDIENCE_RE = /\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}\z/.freeze
  GRANT_ACCESS = %w[readable mediated owner_only].freeze
  GRANT_OPERATION_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
  VALIDATOR_NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
  VALIDATOR_TYPES = %w[string map array boolean integer any].freeze
  VALIDATOR_FORMATS = %w[yaml json].freeze

  # Owner-pinned native validators. A repo can only name one of these; it cannot
  # add a program, timeout or grant.
  def self.validators(config)
    raw = config.is_a?(Hash) ? config['validators'] : nil
    return {} if raw.nil?
    invalid('validators') unless raw.is_a?(Hash) && raw.length <= 100
    out = {}
    raw.each do |name, spec|
      invalid('validators') unless name.is_a?(String) && VALIDATOR_NAME_RE.match?(name)
      section = "validators.#{name}"
      invalid(section) unless spec.is_a?(Hash)
      fields(spec, %w[tool program args seconds schema], section)
      seconds = spec.key?('seconds') ? spec['seconds'] : 15
      invalid(section) unless seconds.is_a?(Integer) && seconds.between?(1, 120)
      if spec.key?('schema')
        invalid(section) if spec.key?('tool') || spec.key?('program') || spec.key?('args')
        schema = spec['schema']
        invalid(section) unless schema.is_a?(Hash) && schema.keys.sort == %w[format keys]
        format = schema['format']
        invalid(section) unless format.is_a?(String) && VALIDATOR_FORMATS.include?(format)
        keys = schema['keys']
        invalid(section) unless keys.is_a?(Hash) && keys.length <= 1000
        keys.each do |key, type|
          valid_type = if type.is_a?(String)
                         VALIDATOR_TYPES.include?(type)
                       else
                         type.is_a?(Array) && !type.empty? &&
                           type.all? { |one| one.is_a?(String) && VALIDATOR_TYPES.include?(one) }
                       end
          invalid(section) unless text?(key) && key.length <= 200 && valid_type
        end
        out[name] = { 'schema' => { 'format' => format, 'keys' => keys.dup }, 'seconds' => seconds }
        next
      end
      tool = spec['tool']
      invalid(section) unless tool.is_a?(String) && UG::Tools.valid_name?(tool)
      program = spec.key?('program') ? spec['program'] : tool
      invalid(section) unless program.is_a?(String) && UG::Tools.valid_program_path?(program)
      args = spec.key?('args') ? spec['args'] : []
      invalid(section) unless args.is_a?(Array) && args.length <= 50 &&
                              args.all? { |arg| text?(arg) && arg.length <= 200 }
      out[name] = {
        'tool' => tool, 'program' => program, 'args' => args.map(&:dup), 'seconds' => seconds
      }
    end
    out
  end

  def self.secret_grant(name, spec, home, default_audience)
    invalid('secret_grants') unless name.is_a?(String) && KEY_NAME_RE.match?(name)
    invalid('secret_grants') unless spec.is_a?(Hash)
    fields(spec, %w[file audience access operations expires_at], "secret_grants.#{name}")
    grant = {}
    if spec.key?('file')
      value = spec['file']
      invalid("secret_grants.#{name}.file") if home.nil? && value.is_a?(String) && value.start_with?('~/')
      grant['file'] = absolute(value, home, "secret_grants.#{name}.file")
    end
    audience = spec.key?('audience') ? spec['audience'] : default_audience
    unless audience.is_a?(String) && GRANT_AUDIENCE_RE.match?(audience)
      invalid("secret_grants.#{name}.audience")
    end
    grant['audience'] = audience
    access = spec.key?('access') ? spec['access'] : 'readable'
    unless access.is_a?(String) && GRANT_ACCESS.include?(access)
      invalid("secret_grants.#{name}.access")
    end
    grant['access'] = access
    if spec.key?('operations')
      raw_ops = spec['operations']
      invalid("secret_grants.#{name}.operations") unless raw_ops.is_a?(Hash)
      operations = {}
      raw_ops.each do |op, argv|
        unless op.is_a?(String) && GRANT_OPERATION_RE.match?(op) && argv.is_a?(Array) && argv.length.between?(1, 64)
          invalid("secret_grants.#{name}.operations")
        end
        args = argv.map do |arg|
          unless arg.is_a?(String) && !arg.empty? && arg.bytesize <= 4096 && !arg.match?(/[\x00-\x1f\x7f]/)
            invalid("secret_grants.#{name}.operations")
          end
          arg
        end
        invalid("secret_grants.#{name}.operations") unless args[0].start_with?('/') && args[0].length > 1
        operations[op] = args
      end
      grant['operations'] = operations
    end
    if spec.key?('expires_at')
      value = spec['expires_at']
      unless value.is_a?(String) && /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/.match?(value)
        invalid("secret_grants.#{name}.expires_at")
      end
      begin
        Time.iso8601(value)
      rescue ArgumentError
        invalid("secret_grants.#{name}.expires_at")
      end
      grant['expires_at'] = value
    end
    grant
  end

  def self.secret_grants(config, home: nil)
    raw = config.is_a?(Hash) ? config['secret_grants'] : nil
    return {} if raw.nil?
    invalid('secret_grants') unless raw.is_a?(Hash)
    if home.nil?
      home = begin
        owner = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account']['owner'] : nil
        owner.is_a?(String) && !owner.empty? ? Etc.getpwnam(owner).dir : nil
      rescue ArgumentError
        nil
      end
    end
    default_audience = if config.is_a?(Hash) && config['account'].is_a?(Hash) &&
                          config['account']['name'].is_a?(String) && !config['account']['name'].empty?
                         config['account']['name']
                       else
                         'agent'
                       end
    out = {}
    folded = {}
    raw.each do |name, spec|
      grant = secret_grant(name, spec, home, default_audience)
      key = name.downcase
      begin
        key = key.unicode_normalize(:nfc)
      rescue ArgumentError, Encoding::CompatibilityError
        nil
      end
      invalid('secret_grants') if folded[key]
      folded[key] = true
      out[name] = grant
    end
    out
  end

  def self.secret_grant_paths(config)
    grants = secret_grants(config)
    key_dir = config.is_a?(Hash) && config['key_dir'].is_a?(String) ? config['key_dir'] : nil
    out = {}
    grants.each do |name, grant|
      path = grant['file']
      path = File.join(key_dir, name) if path.nil? && key_dir
      out[name] = path if path
    end
    out
  end

  module Secrets
    STATE_FILE = 'secret-state.json'.freeze
    STATE_MAX = 1_048_576
    SECRET_MAX = 4_194_304
    BROKER_LIMIT = 16_384
    BROKER_TIMEOUT = 10

    def self.iso(now = Time.now.utc)
      now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def self.state_path(data)
      File.join(data.to_s, STATE_FILE)
    end

    def self.empty_state
      { 'format' => 1, 'grants' => {}, 'revoked' => {} }
    end

    def self.unsafe!(text, action = 'fix what the message names; nothing was changed')
      raise UG::Error.new(77, 'secret-state-unsafe', text, action)
    end

    def self.refuse!(message, action, id)
      raise UG::Error.new(77, id, message, action)
    end

    def self.revoked_error!
      refuse!('grant revoked', 'request explicit owner grant', 'secret-revoked')
    end

    def self.undeclared_error!(id = 'secret-grant')
      refuse!('key not granted', 'ask owner to grant opaque key', id)
    end

    def self.audience_error!(id = 'secret-grant')
      refuse!('mismatched audience', 'bind key to consumer', id)
    end

    def self.grant_snapshot(grant)
      operations = grant['operations'].is_a?(Hash) ? grant['operations'].keys.sort : []
      snapshot = {
        'audience' => grant['audience'].to_s,
        'access' => grant['access'].to_s,
        'operations' => operations
      }
      snapshot['expires_at'] = grant['expires_at'] if grant['expires_at'].is_a?(String)
      snapshot
    end

    def self.valid_snapshot?(value)
      return false unless value.is_a?(Hash)
      return false unless (value.keys - %w[audience access operations expires_at]).empty?
      return false unless value['audience'].is_a?(String) && GRANT_AUDIENCE_RE.match?(value['audience'])
      return false unless value['access'].is_a?(String) && GRANT_ACCESS.include?(value['access'])
      return false unless value['operations'].is_a?(Array) &&
                          value['operations'].all? { |op| op.is_a?(String) && GRANT_OPERATION_RE.match?(op) }
      return true unless value.key?('expires_at')
      return false unless value['expires_at'].is_a?(String)
      begin
        Time.iso8601(value['expires_at'])
      rescue ArgumentError
        return false
      end
      true
    end

    def self.valid_revocation?(value)
      return false unless value.is_a?(Hash)
      return false unless (value.keys - %w[at reason]).empty?
      return false unless value['at'].is_a?(String)
      return false if value.key?('reason') && !%w[revoked withdrawn expired].include?(value['reason'])
      true
    end

    def self.valid_state?(doc)
      doc.is_a?(Hash) && (doc.keys - %w[format grants revoked]).empty? &&
        doc['format'] == 1 && doc['grants'].is_a?(Hash) && doc['revoked'].is_a?(Hash) &&
        doc['grants'].length <= 1000 && doc['revoked'].length <= 1000 &&
        doc['grants'].all? { |name, snapshot| name.is_a?(String) && KEY_NAME_RE.match?(name) && valid_snapshot?(snapshot) } &&
        doc['revoked'].all? { |name, info| name.is_a?(String) && KEY_NAME_RE.match?(name) && valid_revocation?(info) }
    end

    def self.load_state(data)
      path = state_path(data)
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return empty_state
      rescue SystemCallError
        unsafe!('the secret grant state cannot be checked')
      end
      unless st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o077) == 0 && st.size <= STATE_MAX
        unsafe!('the secret grant state is not a closed owner file')
      end
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(STATE_MAX + 1) }
      rescue SystemCallError
        unsafe!('the secret grant state cannot be read')
      end
      unsafe!('the secret grant state is not valid') if raw.bytesize > STATE_MAX
      doc = begin
        JSON.parse(raw)
      rescue JSON::ParserError
        unsafe!('the secret grant state is not valid')
      end
      unsafe!('the secret grant state is not valid') unless valid_state?(doc)
      doc
    end

    def self.save_state(data, state)
      unsafe!('the secret grant state is not valid') unless valid_state?(state)
      begin
        Files.write(state_path(data), JSON.generate(state), 0o600)
      rescue StandardError
        unsafe!('the secret grant state could not be saved')
      end
    end

    def self.revoked?(state, name)
      state.is_a?(Hash) && state['revoked'].is_a?(Hash) && state['revoked'].key?(name)
    end

    def self.grant_expired?(grant, now = Time.now.utc)
      return false unless grant.is_a?(Hash) && grant['expires_at'].is_a?(String)
      begin
        Time.iso8601(grant['expires_at']) <= now
      rescue ArgumentError
        true
      end
    end

    def self.reconcile!(config, data, check: false)
      state = load_state(data)
      grants = UG.secret_grants(config)
      now = Time.now.utc
      stamp = iso(now)
      if check
        effective = { 'format' => 1, 'grants' => {}, 'revoked' => state['revoked'].dup }
        state['grants'].each do |name, snapshot|
          grant = grants[name]
          if grant && !grant_expired?(grant, now)
            effective['grants'][name] = snapshot
          else
            effective['revoked'][name] ||= { 'at' => stamp, 'reason' => grant ? 'expired' : 'withdrawn' }
          end
        end
        grants.each_key do |name|
          if grant_expired?(grants[name], now)
            effective['revoked'][name] ||= { 'at' => stamp, 'reason' => 'expired' }
          end
        end
        return effective
      end
      changed = false
      state['grants'].keys.each do |name|
        next if grants.key?(name)
        state['revoked'][name] ||= { 'at' => stamp, 'reason' => 'withdrawn' }
        state['grants'].delete(name)
        changed = true
      end
      grants.each do |name, grant|
        next unless grant_expired?(grant, now)
        state['grants'].delete(name)
        unless state['revoked'].key?(name)
          state['revoked'][name] = { 'at' => stamp, 'reason' => 'expired' }
          changed = true
        end
      end
      save_state(data, state) if changed
      state
    end

    def self.active_grant(config, data, name, caller: nil, state: nil, id: 'secret-grant')
      state ||= load_state(data)
      grants = UG.secret_grants(config)
      grant = grants[name]
      revoked_error! if revoked?(state, name)
      revoked_error! if grant_expired?(grant)
      if grant.nil?
        revoked_error! if state['grants'].is_a?(Hash) && state['grants'].key?(name)
        undeclared_error!(id)
      end
      snapshot = state['grants'].is_a?(Hash) ? state['grants'][name] : nil
      if snapshot.is_a?(Hash)
        if snapshot['access'] != 'readable' && grant['access'] == 'readable'
          refuse!('owner_only cannot be placed', 'use mediated operation', id)
        end
        if snapshot['audience'].is_a?(String) && snapshot['audience'] != grant['audience'].to_s
          audience_error!(id)
        end
      end
      consumer = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account']['name'].to_s : ''
      if caller && !caller.to_s.empty? && caller.to_s != consumer && caller.to_s != 'agent'
        audience_error!(id)
      end
      audience = grant['audience'].to_s
      audience_error!(id) unless audience == consumer || audience == 'agent'
      grant
    end

    def self.record_grants!(data, grants, names)
      state = load_state(data)
      changed = false
      now = Time.now.utc
      names.each do |name|
        grant = grants[name]
        next unless grant.is_a?(Hash)
        revoked_error! if revoked?(state, name)
        if grant_expired?(grant, now)
          state['grants'].delete(name)
          state['revoked'][name] ||= { 'at' => iso(now), 'reason' => 'expired' }
          save_state(data, state)
          revoked_error!
        end
        snapshot = grant_snapshot(grant)
        if state['grants'][name] != snapshot
          state['grants'][name] = snapshot
          changed = true
        end
      end
      save_state(data, state) if changed
      state
    end

    def self.grant!(config, data, name)
      grants = UG.secret_grants(config)
      grant = grants[name]
      undeclared_error! if grant.nil?
      revoked_error! if grant_expired?(grant)
      state = load_state(data)
      state['revoked'].delete(name)
      state['grants'][name] = grant_snapshot(grant)
      save_state(data, state)
      state
    end

    def self.remove_revoked_keys!(store, state, only: nil)
      return if store.nil? || store.to_s.empty?
      keys = File.join(store.to_s, 'keys')
      st = begin
        File.lstat(keys)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return
      rescue SystemCallError
        unsafe!('the store keys folder cannot be checked')
      end
      unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o022) == 0
        unsafe!('the store keys folder is not a plain owner folder')
      end
      names = only || state['revoked'].keys
      names.each do |name|
        next unless name.is_a?(String) && KEY_NAME_RE.match?(name)
        path = File.join(keys, name)
        kst = begin
          File.lstat(path)
        rescue Errno::ENOENT, Errno::ENOTDIR
          next
        rescue SystemCallError
          unsafe!('a revoked key file cannot be checked')
        end
        unless kst.file? && !kst.symlink? && kst.uid == Process.euid
          unsafe!('a revoked key file is not a plain owner file')
        end
        begin
          File.unlink(path)
        rescue SystemCallError
          unsafe!('a revoked key file could not be removed')
        end
      end
    end

    def self.revoke!(config, data, name, store: nil)
      state = load_state(data)
      grants = config ? UG.secret_grants(config) : {}
      unless grants.key?(name) || state['grants'].key?(name) || state['revoked'].key?(name)
        undeclared_error!
      end
      state['revoked'][name] = { 'at' => iso, 'reason' => 'revoked' }
      state['grants'].delete(name)
      save_state(data, state)
      remove_revoked_keys!(store, state, only: [name]) if store
      state
    end

    def self.ensure_not_revoked!(data, name)
      revoked_error! if revoked?(load_state(data), name)
      nil
    end

    def self.grant_path(config, grant, name)
      return grant['file'] if grant['file'].is_a?(String)
      key_dir = config.is_a?(Hash) ? config['key_dir'] : nil
      key_dir.is_a?(String) ? File.join(key_dir, name) : nil
    end

    def self.read_secret_file(config, grant, name)
      path = grant_path(config, grant, name)
      if path.nil? || path.empty?
        raise UG::Error.new(78, 'secret-settings', 'the secret grant has no file', 'set file or key_dir in host policy')
      end
      st = begin
        File.lstat(path)
      rescue Errno::ENOENT, Errno::ENOTDIR
        raise UG::Error.new(78, 'secret-settings', 'the secret file is missing', 'ask the owner to restore the secret file')
      rescue SystemCallError
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file cannot be checked', 'fix what the message names; nothing was changed')
      end
      unless st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o077) == 0 && st.size <= SECRET_MAX
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file is not a closed owner file', 'fix what the message names; nothing was changed')
      end
      if grant['file'].nil? && config['key_dir'].is_a?(String)
        real_dir = begin
          File.realpath(config['key_dir'])
        rescue SystemCallError
          nil
        end
        real = begin
          File.realpath(path)
        rescue SystemCallError
          nil
        end
        unless real_dir && real && File.dirname(real) == real_dir
          raise UG::Error.new(77, 'secret-unsafe', 'the secret file escapes key_dir', 'fix what the message names; nothing was changed')
        end
      end
      raw = begin
        File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(SECRET_MAX + 1) }
      rescue SystemCallError
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file cannot be read', 'fix what the message names; nothing was changed')
      end
      if raw.nil? || raw.empty?
        raise UG::Error.new(78, 'secret-settings', 'the secret file is empty', 'ask the owner to restore the secret file')
      end
      if raw.include?("\x00")
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file is not valid', 'fix what the message names; nothing was changed')
      end
      raw = raw.byteslice(0, raw.bytesize - 1) if raw.end_with?("\n")
      raw
    end

    def self.scan_values(config)
      paths = []
      if config.is_a?(Hash) && config['secrets'].is_a?(Hash)
        paths.concat(config['secrets'].values.select { |p| p.is_a?(String) })
      end
      begin
        UG.secret_grant_paths(config).each_value { |p| paths << p if p.is_a?(String) }
      rescue UG::Error
        nil
      end
      values = []
      paths.uniq.each do |path|
        begin
          st = File.lstat(path)
          next unless st.file? && !st.symlink? && st.uid == Process.euid && st.size <= SECRET_MAX
          raw = File.open(path, File::RDONLY | File::NOFOLLOW) { |f| f.read(SECRET_MAX + 1) }
          raw = raw.to_s.chomp
          values << raw.dup.force_encoding(Encoding::BINARY) unless raw.empty?
        rescue SystemCallError
          nil
        end
      end
      values.uniq
    end

    def self.safe_text(text)
      value = text.to_s.dup.force_encoding(Encoding::UTF_8)
      value = value.scrub('')
      value.gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/, ' ')
    end

    def self.run_brokered_command(config, name, operation, argv, secret)
      env = {
        'UG_SECRET' => secret,
        'UG_SECRET_NAME' => name,
        'HOME' => begin
          Etc.getpwuid(Process.uid).dir
        rescue ArgumentError
          '/var/empty'
        end,
        'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin'
      }
      out = err = status = nil
      begin
        Timeout.timeout(BROKER_TIMEOUT) do
          out, err, status = Open3.capture3(env, *argv, { unsetenv_others: true, stdin_data: '' })
        end
      rescue Timeout::Error
        raise UG::Error.new(124, 'secret-broker', 'the brokered operation timed out', 'request a faster approved operation')
      rescue SystemCallError
        raise UG::Error.new(77, 'secret-broker', 'the brokered operation could not start', 'ask the owner to check the operation')
      end
      unless status && status.exitstatus
        raise UG::Error.new(77, 'secret-broker', 'the brokered operation ended abnormally', 'ask the owner to check the operation')
      end
      {
        'format' => 1, 'program' => 'ug-secret', 'state' => status.success? ? 'ok' : 'attention',
        'name' => name, 'operation' => operation, 'ok' => status.success?,
        'exit' => status.exitstatus,
        'stdout' => safe_text(out)[0, BROKER_LIMIT] || '',
        'stderr' => safe_text(err)[0, BROKER_LIMIT] || ''
      }
    end

    def self.broker(config, data, name, operation, args = [], caller: nil)
      if (name.is_a?(String) && %w[* all any].include?(name)) ||
         (operation.is_a?(String) && (operation.empty? || %w[* all any].include?(operation))) ||
         operation.nil?
        refuse!('blanket proxy refused', 'name one permitted operation', 'secret-broker')
      end
      unless name.is_a?(String) && KEY_NAME_RE.match?(name) &&
             operation.is_a?(String) && GRANT_OPERATION_RE.match?(operation)
        refuse!('operation not allowed', 'request approved operation', 'secret-broker')
      end
      args = [] if args.nil?
      unless args.is_a?(Array) && args.empty?
        refuse!('operation not allowed', 'request approved operation', 'secret-broker')
      end
      state = load_state(data)
      grant = active_grant(config, data, name, caller: caller, state: state, id: 'secret-broker')
      operations = grant['operations'].is_a?(Hash) ? grant['operations'] : {}
      if operation == 'status'
        read_secret_file(config, grant, name)
        result = {
          'format' => 1, 'program' => 'ug-secret', 'state' => 'ok',
          'name' => name, 'operation' => operation, 'ok' => true, 'exit' => 0
        }
      elsif operations.key?(operation)
        secret = read_secret_file(config, grant, name)
        result = run_brokered_command(config, name, operation, operations[operation], secret)
      else
        refuse!('operation not allowed', 'request approved operation', 'secret-broker')
      end
      revoked_error! if revoked?(load_state(data), name)
      record_grants!(data, UG.secret_grants(config), [name])
      values = scan_values(config)
      payload = begin
        JSON.generate(result)
      rescue StandardError
        ''
      end
      binary = payload.to_s.b
      if values.any? { |value| binary.include?(value) }
        raise UG::Error.new(77, 'secret-broker', 'secret value not allowed', 'return a safe result')
      end
      paths = []
      paths.concat(config['secrets'].values.select { |p| p.is_a?(String) }) if config['secrets'].is_a?(Hash)
      begin
        UG.secret_grant_paths(config).each_value { |p| paths << p if p.is_a?(String) }
      rescue UG::Error
        nil
      end
      paths = paths.compact.select { |path| !path.empty? }
      if paths.any? { |path| payload.to_s.include?(path) }
        raise UG::Error.new(77, 'secret-broker', 'secret value not allowed', 'return a safe result')
      end
      result
    end
  end

  def self.invalid(field)
    raise Error.new(78, 'settings', "missing or invalid #{field}", 'correct the settings and try again')
  end

  def self.invalid_yaml!(path)
    name = File.basename(path.to_s)
    raise Error.new(78, 'settings', "#{name} is not valid YAML", "correct #{name}")
  end

  def self.check_node(node, path, depth = 0)
    invalid_yaml!(path) if depth > 48 || node.alias? || node.tag
    if node.mapping?
      seen = {}
      node.children.each_slice(2) do |key, value|
        invalid('YAML field') unless key.scalar? && key.value != '<<' && !seen.key?(key.value)
        seen[key.value] = true
        check_node(value, path, depth + 1)
      end
    elsif node.sequence?
      node.children.each { |child| check_node(child, path, depth + 1) }
    end
  end

  def self.yaml(path)
    raw = File.read(path, 2_097_153).to_s.force_encoding('UTF-8')
    invalid_yaml!(path) unless raw.valid_encoding? && raw.bytesize <= 2_097_152
    docs = YAML.parse_stream(raw).children
    invalid_yaml!(path) unless docs.size == 1 && docs.first.root
    check_node(docs.first.root, path)
    YAML.safe_load(raw)
  rescue Psych::Exception, ArgumentError, SystemCallError
    invalid_yaml!(path)
  end

  def self.text?(str)
    str.is_a?(String) && !str.strip.empty? && !str.match?(/[\p{Cc}\p{Cf}]/)
  end

  def self.valid_branch?(branch)
    return false unless branch.is_a?(String) && !branch.empty?
    return false if branch == 'HEAD'
    return false if branch.start_with?('-', '/', '.')
    return false if branch.end_with?('/', '.', '.lock')
    return false if branch.include?('..') || branch.include?('//') || branch.include?('@{')
    return false if branch.match?(/[\x00-\x20\x7f~^:?*\[\\]/)
    branch.split('/').none? { |part| part.empty? || part.start_with?('.') || part.end_with?('.lock') || part == '@' }
  end

  def self.plain_home_rel?(value)
    return false unless value.is_a?(String) && !value.empty? && value.valid_encoding?
    return false unless text?(value)
    return false if value.start_with?('/', ' ') || value.end_with?('/', ' ')
    parts = value.split('/', -1)
    return false if parts.any? { |part| part.empty? || part == '.' || part == '..' }
    parts.none? { |part| Files.reserved?(part) }
  rescue ArgumentError
    false
  end

  def self.security_rules(raw)
    invalid('security_rules') unless raw.is_a?(Array) && raw.length <= 200
    seen = {}
    raw.each do |path|
      invalid('security_rules') unless plain_home_rel?(path)
      folded = path.downcase.unicode_normalize(:nfc)
      invalid('security_rules') if seen.key?(folded)
      seen[folded] = true
    end
    raw.sort
  end

  def self.fields(map, allowed, section)
    invalid(section) unless map.is_a?(Hash)
    map.each_key do |key|
      unless key.is_a?(String) && key.match?(/\A[a-z_][a-z0-9_]*\z/) && allowed.include?(key)
        raise Error.new(78, 'settings', "unknown field #{section}.#{key}", 'correct host.yml and push it again')
      end
    end
  end

  def self.absolute(value, home, field)
    invalid(field) unless text?(value)
    value = File.join(home, value[2..-1]) if value.start_with?('~/')
    invalid(field) unless value.start_with?('/') && value != '/' && value == File.expand_path(value)
    value
  end

  def self.config(path, c = yaml(path))
    fields(c, %w[account source branch every git_auth alert secrets secret_grants validators security_rules key_dir log_days proxy_port sync_at_boot], 'host')
    invalid('sync_at_boot') if c.key?('sync_at_boot') && c['sync_at_boot'] != true && c['sync_at_boot'] != false
    a = c.fetch('account', {})
    fields(a, %w[name owner folder login_keys], 'account')
    c['account'] = a
    a['name'] = a.fetch('name', 'underground')
    a['owner'] = a.fetch('owner') { Etc.getpwuid(Process.uid).name }
    %w[name owner].each do |key|
      invalid("account.#{key}") unless a[key].is_a?(String) && a[key].match?(/\A[a-z][a-z0-9_-]{0,30}\z/)
    end
    invalid('account.name') if a['name'] == a['owner'] || %w[root daemon nobody operator].include?(a['name'])
    home = Etc.getpwnam(a['owner']).dir
    a['folder'] = absolute(a.fetch('folder', '/opt/underground'), home, 'account.folder')
    invalid('account.folder') unless a['folder'].match?(%r{\A/[a-zA-Z0-9_./-]+\z})
    keys = a.fetch('login_keys') { Dir.glob(File.join(home, '.ssh/id_*.pub')).sort }
    keys = [keys] if keys.is_a?(String)
    invalid('account.login_keys') unless keys.is_a?(Array) && !keys.empty?
    a['login_keys'] = keys.map { |key| absolute(key, home, 'account.login_keys') }
    require_relative 'source'
    Source.validate_source!(c['source'])
    if Source.local_folder?(c['source'])
      if c.key?('branch')
        raise Error.new(78, 'settings', 'a plain local folder cannot name a branch', 'correct the source settings in host.yml')
      end
    elsif c['branch'].nil? || (c['branch'].is_a?(String) && c['branch'].empty?)
      raise Error.new(78, 'settings', 'missing branch', 'set explicit branch in host.yml')
    elsif !valid_branch?(c['branch'])
      invalid('branch')
    end
    Source.validate_local_settings!(c)
    {'every' => 60, 'log_days' => 30}.each do |key, default|
      c[key] = c.fetch(key, default)
      invalid(key) unless c[key].is_a?(Integer) && c[key].between?(1, 2_147_483_647)
    end
    if c.key?('proxy_port')
      invalid('proxy_port') unless c['proxy_port'].is_a?(Integer) && c['proxy_port'].between?(1, 65_535)
    end
    %w[git_auth key_dir].each { |key| c[key] = absolute(c[key], home, key) if c.key?(key) }
    if c.key?('alert')
      cmd = c['alert']
      invalid('alert') unless cmd.is_a?(Array) && cmd.all? { |s| text?(s) } && cmd.first.to_s.start_with?('/')
    end
    if c.key?('secrets')
      invalid('secrets') unless c['secrets'].is_a?(Hash)
      c['secrets'].each do |key, file|
        invalid('secrets') unless text?(key) && key.match?(/\A[a-zA-Z0-9_.-]{1,64}\z/)
        c['secrets'][key] = absolute(file, home, 'secrets')
      end
    end
    if c.key?('secret_grants')
      c['secret_grants'] = secret_grants(c, home: home)
    end
    if c.key?('validators')
      c['validators'] = validators(c)
    end
    if c.key?('security_rules')
      c['security_rules'] = security_rules(c['security_rules'])
    end
    c
  rescue ArgumentError
    invalid('account.owner')
  end
end

if __FILE__ == $PROGRAM_NAME
  begin
    UG.invalid('--validate PATH') unless ARGV.length == 2 && ARGV.first == '--validate'
    config = UG.config(ARGV.last)
    UG.validate_proxy_port!(config['proxy_port'])
    puts JSON.generate(config)
  rescue UG::Error => e
    warn "ug-sync: #{e.message}; #{e.action}"
    exit e.code
  end
end
