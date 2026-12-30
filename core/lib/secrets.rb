require_relative 'sync' unless defined?(UG::Error)
require_relative 'process'

module UG
  module Secrets
    STATE_FILE = 'secret-state.json'.freeze
    STATE_MAX = 1_048_576
    SECRET_MAX = 4_194_304
    BROKER_LIMIT = 16_384
    BROKER_TIMEOUT = 10

    def self.iso(now = Time.now.utc)
      now.utc.strftime('%Y-%m-%dT%H:%M:%SZ')
    end

    def self.file_status(path, uid: Process.euid, mode: nil, mask: nil, max: nil, acl: false)
      st = begin
        Files.lstat(path)
      rescue SystemCallError
        return :unreadable
      end
      return :missing unless st
      return :not_file if st.symlink? || !st.file?
      return :owner if !uid.nil? && st.uid != uid
      return :large if max && st.size > max
      return :mode if mask ? (st.mode & mask) != 0 : (mode && (st.mode & 0o777) != mode)
      return :empty if st.size == 0
      return :acl if acl && Files.acl_allows?(path)
      :ok
    end

    def self.dir_status(path, uid: Process.euid, mask: nil, acl: false)
      st = begin
        Files.lstat(path)
      rescue SystemCallError
        return :unreadable
      end
      return :missing unless st
      return :not_dir if st.symlink? || !st.directory?
      return :owner if !uid.nil? && st.uid != uid
      return :mode if mask && (st.mode & mask) != 0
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
        Files.lstat(path)
      rescue SystemCallError
        unsafe!('the secret grant state cannot be checked')
      end
      return empty_state unless st
      unless st.file? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o077) == 0 && st.size <= STATE_MAX
        unsafe!('the secret grant state is not a closed owner file')
      end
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
        Files.lstat(keys)
      rescue SystemCallError
        unsafe!('the store keys folder cannot be checked')
      end
      return unless st
      unless st.directory? && !st.symlink? && st.uid == Process.euid && (st.mode & 0o022) == 0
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
      case file_status(path, max: SECRET_MAX, mask: 0o077, acl: true)
      when :ok
        nil
      when :missing
        raise UG::Error.new(78, 'secret-settings', 'the secret file is missing', 'ask the owner to restore the secret file')
      when :unreadable
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file cannot be checked', 'fix what the message names; nothing was changed')
      when :empty
        raise UG::Error.new(78, 'secret-settings', 'the secret file is empty', 'ask the owner to restore the secret file')
      else
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file is not a closed owner file', 'fix what the message names; nothing was changed')
      end
      unless dir_status(File.dirname(path), mask: 0o077, acl: true) == :ok
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file is not a closed owner file', 'fix what the message names; nothing was changed')
      end
      if grant['file'].nil? && config['key_dir'].is_a?(String)
        real_dir = Paths.real_path(config['key_dir'])
        real = Paths.real_path(path)
        unless real_dir && real && File.dirname(real) == real_dir
          raise UG::Error.new(77, 'secret-unsafe', 'the secret file escapes key_dir', 'fix what the message names; nothing was changed')
        end
      end
      raw = Files.read(path, SECRET_MAX)
      unless raw
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file cannot be read', 'fix what the message names; nothing was changed')
      end
      if raw.empty?
        raise UG::Error.new(78, 'secret-settings', 'the secret file is empty', 'ask the owner to restore the secret file')
      end
      if raw.include?("\x00")
        raise UG::Error.new(77, 'secret-unsafe', 'the secret file is not valid', 'fix what the message names; nothing was changed')
      end
      raw = raw.byteslice(0, raw.bytesize - 1) if raw.end_with?("\n")
      raw
    end

    def self.secret_paths(config)
      paths = []
      if config.is_a?(Hash) && config['secrets'].is_a?(Hash)
        paths.concat(config['secrets'].values.select { |p| p.is_a?(String) })
      end
      begin
        UG.secret_grant_paths(config).each_value { |p| paths << p if p.is_a?(String) }
      rescue UG::Error
        nil
      end
      paths.compact.reject(&:empty?).uniq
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
