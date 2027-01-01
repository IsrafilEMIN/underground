require_relative 'sync' unless defined?(UG::GRANT_AUDIENCE_RE)
require_relative 'process'

module UG
  module Secrets
    STATE_FILE = 'secret-state.json'.freeze
    STATE_MAX = 1_048_576
    SECRET_MAX = 4_194_304
    BROKER_LIMIT = 16_384
    BROKER_TIMEOUT = 10
    DEFAULT_ACTION = 'fix what the message names; nothing was changed'.freeze
    DIR_BAD = { not_folder: :not_dir, open: :mode }.freeze

    def self.iso(now = Time.now.utc)
      now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def self.file_status(path, uid: Process.euid, mode: nil, mask: nil, max: nil, acl: false)
      st = Files.lstat(path)
      return :missing unless st
      bad = Paths.file_problem(path, st, uid: uid, max: max)
      return bad if bad
      return :mode if mask ? (st.mode & mask) != 0 : (mode && (st.mode & 0o777) != mode)
      return :empty if st.size == 0
      return :acl if acl && Files.acl_allows?(path)
      :ok
    rescue SystemCallError
      :unreadable
    end

    def self.dir_status(path, uid: Process.euid, mask: nil, acl: false)
      st = Files.lstat(path)
      return :missing unless st
      bad = Paths.dir_problem(path, st, uids: uid && [uid], mask: mask)
      return DIR_BAD.fetch(bad, bad) if bad
      return :acl if acl && Files.acl_allows?(path)
      :ok
    rescue SystemCallError
      :unreadable
    end

    def self.unsafe!(text, action = DEFAULT_ACTION)
      raise UG::Error.new(77, 'secret-state-unsafe', text, action)
    end

    def self.refuse!(message, action, id)
      raise UG::Error.new(77, id, message, action)
    end

    def self.secret_error!(code, id, message, action = DEFAULT_ACTION)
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
      snapshot = { 'audience' => grant['audience'].to_s, 'access' => grant['access'].to_s,
                   'operations' => operations }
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
    REVOKED_FIELDS = {
      'at' => { type: 'string', required: true },
      'reason' => { type: 'string', value: %w[revoked withdrawn expired] }
    }.freeze
    STATE_FIELDS = {
      'format' => { type: 'any', value: 1, required: true },
      'grants' => { type: 'map', max: 1000, required: true, key: { type: 'string', pattern: KEY_NAME_RE },
                    values: { type: 'map', fields: SNAPSHOT_FIELDS } },
      'revoked' => { type: 'map', max: 1000, required: true, key: { type: 'string', pattern: KEY_NAME_RE },
                     values: { type: 'map', fields: REVOKED_FIELDS } }
    }.freeze

    def self.valid_state?(doc)
      Schema.valid?(doc, STATE_FIELDS)
    end

    def self.load_state(data)
      path = File.join(data.to_s, STATE_FILE)
      status = file_status(path, mask: 0o077, max: STATE_MAX)
      return { 'format' => 1, 'grants' => {}, 'revoked' => {} } if status == :missing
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
        Files.write(File.join(data.to_s, STATE_FILE), JSON.generate(state), 0o600)
      rescue StandardError
        unsafe!('the secret grant state could not be saved')
      end
    end

    def self.revoked?(state, name)
      state.is_a?(Hash) && state['revoked'].is_a?(Hash) && state['revoked'].key?(name)
    end

    def self.grant_expired?(grant, now = Time.now.utc)
      return false unless grant.is_a?(Hash) && grant['expires_at'].is_a?(String)
      Time.iso8601(grant['expires_at']) <= now
    rescue ArgumentError
      true
    end

    def self.reconcile!(config, data, check: false)
      state = load_state(data)
      grants = UG.secret_grants(config)
      now = Time.now.utc
      stamp = iso(now)
      expired = grants.select { |_name, grant| grant_expired?(grant, now) }.keys
      out = check ? { 'format' => 1, 'grants' => {}, 'revoked' => state['revoked'].dup } : state
      changed = false
      state['grants'].keys.each do |name|
        grant = grants[name]
        active = grant && !expired.include?(name)
        if check
          out['grants'][name] = state['grants'][name] if active
          out['revoked'][name] ||= { 'at' => stamp, 'reason' => grant ? 'expired' : 'withdrawn' } unless active
        elsif !active && !grant
          out['revoked'][name] ||= { 'at' => stamp, 'reason' => 'withdrawn' }
          out['grants'].delete(name)
          changed = true
        end
      end
      expired.each do |name|
        if check
          out['revoked'][name] ||= { 'at' => stamp, 'reason' => 'expired' }
        else
          out['grants'].delete(name)
          unless out['revoked'].key?(name)
            out['revoked'][name] = { 'at' => stamp, 'reason' => 'expired' }
            changed = true
          end
        end
      end
      save_state(data, out) if changed
      out
    end

    def self.active_grant(config, data, name, caller: nil, state: nil, id: 'secret-grant')
      state ||= load_state(data)
      grants = UG.secret_grants(config)
      grant = grants[name]
      revoked_error! if revoked?(state, name)
      revoked_error! if grant_expired?(grant)
      if grant.nil?
        revoked_error! if state['grants'].key?(name)
        undeclared_error!(id)
      end
      snapshot = state['grants'][name]
      if snapshot.is_a?(Hash)
        if snapshot['access'] != 'readable' && grant['access'] == 'readable'
          refuse!('owner_only cannot be placed', 'use mediated operation', id)
        end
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
      grant = UG.secret_grants(config)[name]
      undeclared_error! if grant.nil?
      revoked_error! if grant_expired?(grant)
      state = load_state(data)
      state['revoked'].delete(name)
      state['grants'][name] = grant_snapshot(grant)
      save_state(data, state)
      state
    end

    def self.lstat_or_unsafe(path, text)
      Files.lstat(path)
    rescue SystemCallError
      unsafe!(text)
    end

    def self.remove_revoked_keys!(store, state, only: nil)
      return if store.nil? || store.to_s.empty?
      keys = File.join(store.to_s, 'keys')
      st = lstat_or_unsafe(keys, 'the store keys folder cannot be checked')
      return unless st
      unless Paths.dir_problem(keys, st, uids: [Process.euid], mask: 0o022).nil?
        unsafe!('the store keys folder is not a plain owner folder')
      end
      names = only || state['revoked'].keys
      names.each do |name|
        next unless name.is_a?(String) && KEY_NAME_RE.match?(name)
        path = File.join(keys, name)
        kst = lstat_or_unsafe(path, 'a revoked key file cannot be checked')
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

    def self.read_secret_file(config, grant, name)
      path = grant['file'].is_a?(String) ? grant['file'] : nil
      key_dir = config.is_a?(Hash) ? config['key_dir'] : nil
      path = File.join(key_dir, name) if path.nil? && key_dir.is_a?(String)
      if path.nil? || path.empty?
        secret_error!(78, 'secret-settings', 'the secret grant has no file', 'set file or key_dir in host policy')
      end
      status = file_status(path, max: SECRET_MAX, mask: 0o077, acl: true)
      unless status == :ok
        if %i[missing empty].include?(status)
          secret_error!(78, 'secret-settings', "the secret file is #{status}",
                        'ask the owner to restore the secret file')
        elsif status == :unreadable
          secret_error!(77, 'secret-unsafe', 'the secret file cannot be checked')
        else
          secret_error!(77, 'secret-unsafe', 'the secret file is not a closed owner file')
        end
      end
      unless dir_status(File.dirname(path), mask: 0o077, acl: true) == :ok
        secret_error!(77, 'secret-unsafe', 'the secret file is not a closed owner file')
      end
      if grant['file'].nil? && config['key_dir'].is_a?(String)
        real_dir = Paths.real_path(config['key_dir'])
        real = Paths.real_path(path)
        unless real_dir && real && File.dirname(real) == real_dir
          secret_error!(77, 'secret-unsafe', 'the secret file escapes key_dir')
        end
      end
      raw = Files.read(path, SECRET_MAX)
      secret_error!(77, 'secret-unsafe', 'the secret file cannot be read') unless raw
      if raw.empty?
        secret_error!(78, 'secret-settings', 'the secret file is empty', 'ask the owner to restore the secret file')
      end
      secret_error!(77, 'secret-unsafe', 'the secret file is not valid') if raw.include?("\x00")
      raw = raw.byteslice(0, raw.bytesize - 1) if raw.end_with?("\n")
      raw
    end

    def self.read_store_key(store, name)
      unless name.is_a?(String) && KEY_NAME_RE.match?(name)
        secret_error!(78, 'secret-settings', 'the service secret name is not valid',
                      'correct services.yml and run the sync again')
      end
      dir = File.join(store.to_s, 'keys')
      st = Files.lstat(dir)
      secret_error!(78, 'secret-settings', 'the service secret is missing',
                    'ask the owner to grant the key and run ug-sync') if st.nil?
      unless Paths.dir_problem(dir, st, uids: nil, mask: 0o022).nil?
        secret_error!(77, 'secret-unsafe', 'the secret key store is not safe')
      end
      path = File.join(dir, name)
      key_st = Files.lstat(path)
      if key_st.nil?
        secret_error!(78, 'secret-settings', 'the service secret is missing',
                      'ask the owner to grant the key and run ug-sync')
      end
      status = file_status(path, uid: nil, mask: 0o077, max: SECRET_MAX)
      unless status == :ok
        if %i[missing empty].include?(status)
          secret_error!(78, 'secret-settings', "the service secret is #{status}",
                        'ask the owner to grant the key and run ug-sync')
        elsif status == :unreadable
          secret_error!(77, 'secret-unsafe', 'the service secret cannot be checked')
        else
          secret_error!(77, 'secret-unsafe', 'the service secret is not a closed owner file')
        end
      end
      raw = Files.read(path, SECRET_MAX, before: key_st)
      secret_error!(77, 'secret-unsafe', 'the service secret cannot be read') unless raw
      raw = raw.byteslice(0, raw.bytesize - 1) if raw.end_with?("\n")
      if raw.empty?
        secret_error!(78, 'secret-settings', 'the service secret is empty',
                      'ask the owner to grant the key and run ug-sync')
      end
      secret_error!(77, 'secret-unsafe', 'the service secret is not valid') if raw.include?("\x00")
      raw
    end

    def self.secret_paths(config)
      paths = config.is_a?(Hash) && config['secrets'].is_a?(Hash) ? config['secrets'].values.grep(String) : []
      paths += begin
        UG.secret_grant_paths(config).values.grep(String)
      rescue UG::Error
        []
      end
      paths.reject(&:empty?).uniq
    end

    def self.scan_values(config)
      secret_paths(config).map do |path|
        raw = Files.read(path, SECRET_MAX, uid: Process.euid)
        next unless raw
        raw = raw.chomp
        raw.dup.force_encoding(Encoding::BINARY) unless raw.empty?
      end.compact.uniq
    end

    def self.safe_text(text)
      value = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub('')
      value.gsub(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/, ' ')
    end

    def self.run_brokered_command(name, operation, argv, secret)
      home = begin
        Etc.getpwuid(Process.uid).dir
      rescue ArgumentError
        '/var/empty'
      end
      env = { 'UG_SECRET' => secret, 'UG_SECRET_NAME' => name, 'HOME' => home,
              'PATH' => '/usr/bin:/bin:/usr/sbin:/sbin' }
      status, out, err = begin
        ChildProcess.run(argv, env: env, timeout: BROKER_TIMEOUT, max_output: BROKER_LIMIT, stderr: BROKER_LIMIT)
      rescue Timeout::Error
        raise UG::Error.new(124, 'secret-broker', 'the brokered operation timed out', 'request a faster approved operation')
      rescue SystemCallError, ArgumentError
        raise UG::Error.new(77, 'secret-broker', 'the brokered operation could not start', 'ask the owner to check the operation')
      end
      code = status.exitstatus
      unless code
        raise UG::Error.new(77, 'secret-broker', 'the brokered operation ended abnormally', 'ask the owner to check the operation')
      end
      { 'format' => 1, 'program' => 'ug-secret', 'state' => code.zero? ? 'ok' : 'attention',
        'name' => name, 'operation' => operation, 'ok' => code.zero?, 'exit' => code,
        'stdout' => safe_text(out)[0, BROKER_LIMIT] || '', 'stderr' => safe_text(err)[0, BROKER_LIMIT] || '' }
    end

    def self.broker(config, data, name, operation, args = [], caller: nil)
      blanket = (name.is_a?(String) && %w[* all any].include?(name)) ||
                (operation.is_a?(String) && (operation.empty? || %w[* all any].include?(operation))) || operation.nil?
      refuse!('blanket proxy refused', 'name one permitted operation', 'secret-broker') if blanket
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
        result = { 'format' => 1, 'program' => 'ug-secret', 'state' => 'ok',
                   'name' => name, 'operation' => operation, 'ok' => true, 'exit' => 0 }
      elsif operations.key?(operation)
        secret = read_secret_file(config, grant, name)
        result = run_brokered_command(name, operation, operations[operation], secret)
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
