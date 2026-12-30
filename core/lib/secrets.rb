require_relative 'sync' unless defined?(UG::GRANT_AUDIENCE_RE)
require_relative 'process'

module UG
  module Secrets
    STATE_FILE = 'secret-state.json'.freeze
    STATE_MAX = 1_048_576
    SECRET_MAX = 4_194_304
    BROKER_LIMIT = 16_384
    BROKER_TIMEOUT = 10
    DIR_BAD = { not_folder: :not_dir, open: :mode }.freeze

    def self.iso(now = Time.now.utc)
      now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def self.lstat_status(path)
      Files.lstat(path) || :missing
    rescue SystemCallError
      :unreadable
    end

    def self.file_status(path, uid: Process.euid, mode: nil, mask: nil, max: nil, acl: false)
      st = lstat_status(path)
      return st if st.is_a?(Symbol)
      bad = Paths.file_problem(path, st, uid: uid, max: max)
      return bad if bad
      return :mode if mask ? (st.mode & mask) != 0 : (mode && (st.mode & 0o777) != mode)
      return :empty if st.size == 0
      return :acl if acl && Files.acl_allows?(path)
      :ok
    end

    def self.dir_status(path, uid: Process.euid, mask: nil, acl: false)
      st = lstat_status(path)
      return st if st.is_a?(Symbol)
      bad = Paths.dir_problem(path, st, uids: uid && [uid], mask: mask)
      return DIR_BAD.fetch(bad, bad) if bad
      return :acl if acl && Files.acl_allows?(path)
      :ok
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

    def self.secret_error!(code, id, message, action = 'fix what the message names; nothing was changed')
      raise UG::Error.new(code, id, message, action)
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

    SNAPSHOT_FIELDS = {
      'audience' => { type: 'string', pattern: GRANT_AUDIENCE_RE, required: true },
      'access' => { type: 'string', value: GRANT_ACCESS, required: true },
      'operations' => { type: 'array', required: true, of: { type: 'string', pattern: GRANT_OPERATION_RE } },
      'expires_at' => { type: 'string', pattern: lambda do |value|
        Time.iso8601(value)
        true
      rescue ArgumentError
        false
      end }
    }.freeze
    STATE_FIELDS = {
      'format' => { type: 'any', value: 1, required: true },
      'grants' => { type: 'map', max: 1000, required: true, key: { type: 'string', pattern: KEY_NAME_RE },
                    values: { type: 'map', fields: SNAPSHOT_FIELDS } },
      'revoked' => { type: 'map', max: 1000, required: true, key: { type: 'string', pattern: KEY_NAME_RE },
                     values: { type: 'map', fields: {
                       'at' => { type: 'string', required: true },
                       'reason' => { type: 'string', value: %w[revoked withdrawn expired] }
                     } } }
    }.freeze

    def self.valid_state?(doc)
      Schema.valid?(doc, STATE_FIELDS)
    end

    def self.load_state(data)
      path = state_path(data)
      status = file_status(path, mask: 0o077, max: STATE_MAX)
      return empty_state if status == :missing
      unsafe!('the secret grant state cannot be checked') if status == :unreadable
      unsafe!('the secret grant state is not a closed owner file') unless %i[ok empty].include?(status)
      raw = Files.read(path, STATE_MAX)
      unsafe!('the secret grant state cannot be read') unless raw
      doc = begin
        Files.strict_json(raw)
      rescue JSON::ParserError, EncodingError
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
      expired = grants.select { |_name, grant| grant_expired?(grant, now) }.keys
      if check
        effective = { 'format' => 1, 'grants' => {}, 'revoked' => state['revoked'].dup }
        state['grants'].each do |name, snapshot|
          grant = grants[name]
          if grant && !expired.include?(name)
            effective['grants'][name] = snapshot
          else
            effective['revoked'][name] ||= { 'at' => stamp, 'reason' => grant ? 'expired' : 'withdrawn' }
          end
        end
        expired.each { |name| effective['revoked'][name] ||= { 'at' => stamp, 'reason' => 'expired' } }
        return effective
      end
      changed = false
      state['grants'].keys.each do |name|
        next if grants.key?(name)
        state['revoked'][name] ||= { 'at' => stamp, 'reason' => 'withdrawn' }
        state['grants'].delete(name)
        changed = true
      end
      expired.each do |name|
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
        refuse!('owner_only cannot be placed', 'use mediated operation', id) if snapshot['access'] != 'readable' && grant['access'] == 'readable'
        audience_error!(id) if snapshot['audience'].is_a?(String) && snapshot['audience'] != grant['audience'].to_s
      end
      consumer = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account']['name'].to_s : ''
      audience_error!(id) if caller && !caller.to_s.empty? && caller.to_s != consumer && caller.to_s != 'agent'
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
        next if state['grants'][name] == snapshot
        state['grants'][name] = snapshot
        changed = true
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
        Files.lstat(keys)
      rescue SystemCallError
        unsafe!('the store keys folder cannot be checked')
      end
      return unless st
      unless Paths.dir_problem(keys, st, uids: [Process.euid], mask: 0o022).nil?
        unsafe!('the store keys folder is not a plain owner folder')
      end
      names = only || state['revoked'].keys
      names.each do |name|
        next unless name.is_a?(String) && KEY_NAME_RE.match?(name)
        path = File.join(keys, name)
        kst = begin
          Files.lstat(path)
        rescue SystemCallError
          unsafe!('a revoked key file cannot be checked')
        end
        next unless kst
        unless Paths.file_problem(path, kst, uid: Process.euid).nil?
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
      undeclared_error! unless grants.key?(name) || state['grants'].key?(name) || state['revoked'].key?(name)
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
      secret_error!(78, 'secret-settings', 'the secret grant has no file', 'set file or key_dir in host policy') if path.nil? || path.empty?
      case file_status(path, max: SECRET_MAX, mask: 0o077, acl: true)
      when :ok then nil
      when :missing
        secret_error!(78, 'secret-settings', 'the secret file is missing', 'ask the owner to restore the secret file')
      when :unreadable then secret_error!(77, 'secret-unsafe', 'the secret file cannot be checked')
      when :empty
        secret_error!(78, 'secret-settings', 'the secret file is empty', 'ask the owner to restore the secret file')
      else secret_error!(77, 'secret-unsafe', 'the secret file is not a closed owner file')
      end
      secret_error!(77, 'secret-unsafe', 'the secret file is not a closed owner file') unless dir_status(File.dirname(path), mask: 0o077, acl: true) == :ok
      if grant['file'].nil? && config['key_dir'].is_a?(String)
        real_dir = Paths.real_path(config['key_dir'])
        real = Paths.real_path(path)
        secret_error!(77, 'secret-unsafe', 'the secret file escapes key_dir') unless real_dir && real && File.dirname(real) == real_dir
      end
      raw = Files.read(path, SECRET_MAX)
      secret_error!(77, 'secret-unsafe', 'the secret file cannot be read') unless raw
      secret_error!(78, 'secret-settings', 'the secret file is empty', 'ask the owner to restore the secret file') if raw.empty?
      secret_error!(77, 'secret-unsafe', 'the secret file is not valid') if raw.include?("\x00")
      raw = raw.byteslice(0, raw.bytesize - 1) if raw.end_with?("\n")
      raw
    end

    def self.secret_paths(config)
      paths = config.is_a?(Hash) && config['secrets'].is_a?(Hash) ? config['secrets'].values.grep(String) : []
      begin
        UG.secret_grant_paths(config).each_value { |p| paths << p if p.is_a?(String) }
      rescue UG::Error
        nil
      end
      paths.reject(&:empty?).uniq
    end

    def self.scan_values(config)
      values = []
      secret_paths(config).each do |path|
        raw = Files.read(path, SECRET_MAX, uid: Process.euid)
        next unless raw
        raw = raw.chomp
        values << raw.dup.force_encoding(Encoding::BINARY) unless raw.empty?
      end
      values.uniq
    end

    def self.safe_text(text)
      value = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub('')
      value.gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/, ' ')
    end

    def self.run_brokered_command(config, name, operation, argv, secret)
      home = begin
        Etc.getpwuid(Process.uid).dir
      rescue ArgumentError
        '/var/empty'
      end
      env = { 'UG_SECRET' => secret, 'UG_SECRET_NAME' => name, 'HOME' => home, 'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin' }
      begin
        status, out, err = ChildProcess.run(argv, env: env, timeout: BROKER_TIMEOUT, max_output: BROKER_LIMIT, stderr: BROKER_LIMIT)
      rescue Timeout::Error
        raise UG::Error.new(124, 'secret-broker', 'the brokered operation timed out', 'request a faster approved operation')
      rescue SystemCallError, ArgumentError
        raise UG::Error.new(77, 'secret-broker', 'the brokered operation could not start', 'ask the owner to check the operation')
      end
      code = status.exitstatus
      unless code
        raise UG::Error.new(77, 'secret-broker', 'the brokered operation ended abnormally', 'ask the owner to check the operation')
      end
      {
        'format' => 1, 'program' => 'ug-secret', 'state' => code.zero? ? 'ok' : 'attention',
        'name' => name, 'operation' => operation, 'ok' => code.zero?,
        'exit' => code,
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
      unless args.nil? || (args.is_a?(Array) && args.empty?)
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
      record_grants!(data, UG.secret_grants(config), [name])
      payload = begin
        JSON.generate(result)
      rescue StandardError
        ''
      end
      binary = payload.to_s.b
      bad = scan_values(config).any? { |value| binary.include?(value) } ||
            secret_paths(config).any? { |path| payload.to_s.include?(path) }
      if bad
        raise UG::Error.new(77, 'secret-broker', 'secret value not allowed', 'return a safe result')
      end
      result
    end
  end
end
