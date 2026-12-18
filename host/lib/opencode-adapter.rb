module OpenCodeAdapter
  class Error < StandardError; end
  class Conflict < Error; end

  OWNED_KEYS = %w[instructions skills mcp agents default_agent model providers].freeze
  AGENT_KEYS = %w[request system description mode hidden color steps disabled permissions].freeze
  MODEL_REFERENCE = %r{\A[^/\s#]+/[^/\s#]+\z}.freeze
  PROVIDER_PACKAGE = '@opencode/ai/providers/openai-compatible'.freeze
  ENGINE_KEY_REFERENCE = '{file:/Library/Underground/engine-key}'.freeze

  def self.render(overlay, profiles, shared, models)
    native = load_overlay(overlay)
    profile_data = load_profiles(profiles)
    validate_profiles(models, profile_data)
    shared_data = load_shared(shared)
    agents = {}
    profile_data['agents'].each do |name, fields|
      resolved = resolve(models, name)
      agents[name] = build_agent(name, fields, model_reference(resolved, name, true))
    end
    root_model = agents[profile_data['default']]['model']
    local = resolve(models, 'local')
    config = {}
    config['$schema'] = native['$schema'] if native.key?('$schema')
    config['model'] = root_model
    config['providers'] = build_providers(models, local)
    config['plugins'] = native['plugins'] if native.key?('plugins')
    config['default_agent'] = profile_data['default']
    config['agents'] = agents
    config['mcp'] = normalize_mcp(shared_data['mcp']) if shared_data.key?('mcp')
    config['instructions'] = shared_data['instructions'] if shared_data.key?('instructions')
    config['skills'] = shared_data['skills'] if shared_data.key?('skills')
    config['experimental'] = native['experimental'] if native.key?('experimental')
    native.each do |key, value|
      next if OWNED_KEYS.include?(key)
      next if %w[$schema plugins experimental].include?(key)
      config[key] = value
    end
    config
  end

  def self.load_overlay(overlay)
    raise Error, 'overlay must be a hash' unless overlay.is_a?(Hash)
    value = stringify(overlay)
    if value['schema'] == 2 && value['harness'].to_s == 'opencode' && value['native'].is_a?(Hash)
      value = stringify(value['native'])
    end
    OWNED_KEYS.each do |key|
      next unless value.key?(key)
      raise Conflict, "overlay ownership conflict: opencode overlay #{key} conflicts with compiler-owned #{key}"
    end
    value
  end

  def self.load_profiles(profiles)
    raise Error, 'profiles must be a hash' unless profiles.is_a?(Hash)
    value = stringify(profiles)
    unknown = value.keys - %w[default agents]
    unless unknown.empty?
      raise Error, "profiles has unsupported key #{unknown.first.inspect}"
    end
    default = value['default']
    unless default.is_a?(String) && !default.empty?
      raise Error, 'profiles default must be a non-empty string'
    end
    agents = value['agents']
    raise Error, 'profiles agents must be a hash' unless agents.is_a?(Hash)
    raise Error, "profiles default #{default.inspect} has no agent" unless agents.key?(default)
    { 'default' => default, 'agents' => agents }
  end

  def self.validate_profiles(models, profile_data)
    names = profile_data['agents'].keys
    names.each do |name|
      fields = profile_data['agents'][name]
      fields = {} if fields.nil?
      raise Error, "profile agent #{name} must be a hash" unless fields.is_a?(Hash)
      if fields['disabled'] == true
        raise Error, "unused configured profile #{name.inspect} is disabled"
      end
    end
    return unless models.respond_to?(:slots)
    slots = Array(models.slots('opencode')).map(&:to_s)
    return if slots.empty?
    unsupported = names.select { |name| name == 'local' || !slots.include?(name) }
    unless unsupported.empty?
      raise Error, "unsupported configured profile #{unsupported.first.inspect}"
    end
    unused = slots.select { |slot| slot != 'local' && !names.include?(slot) }
    unless unused.empty?
      raise Error, "unused configured profile #{unused.first.inspect}"
    end
  end

  def self.load_shared(shared)
    raise Error, 'shared must be a hash' unless shared.is_a?(Hash)
    value = stringify(shared)
    %w[instructions skills].each do |key|
      next unless value.key?(key)
      list = value[key]
      raise Error, "shared #{key} must be a list" unless list.is_a?(Array)
      list.each do |item|
        raise Error, "shared #{key} entries must be non-empty strings" unless item.is_a?(String) && !item.empty?
      end
    end
    if value.key?('mcp')
      mcp = value['mcp']
      raise Error, 'shared mcp must be a hash' unless mcp.is_a?(Hash)
      if mcp.key?('servers') && !mcp['servers'].is_a?(Hash)
        raise Error, 'shared mcp.servers must be a hash'
      end
    end
    value
  end

  def self.normalize_mcp(mcp)
    servers = mcp['servers']
    return mcp unless servers.is_a?(Hash)
    out = mcp.dup
    normalized = {}
    servers.each do |name, server|
      normalized[name] = normalize_mcp_server(server)
    end
    out['servers'] = normalized
    out
  end

  def self.normalize_mcp_server(server)
    return server unless server.is_a?(Hash)
    return server if %w[local remote].include?(server['type'])
    transport = server['transport'] || server['type']
    if transport == 'stdio' || transport == 'local'
      command = server['command']
      command = if command.is_a?(Array)
                  command.dup
                else
                  [command].compact + (server['args'].is_a?(Array) ? server['args'] : [])
                end
      entry = { 'type' => 'local', 'command' => command }
      env = server['env'] || server['environment']
      entry['environment'] = env if env.is_a?(Hash) && !env.empty?
      entry['cwd'] = server['cwd'] if server['cwd'].is_a?(String)
      entry['disabled'] = true if server['enabled'] == false || server['disabled'] == true
      entry['timeout'] = server['timeout'] if server.key?('timeout')
      entry['timeout'] = server['timeout_ms'] if server.key?('timeout_ms')
      entry
    elsif transport == 'http' || transport == 'remote' || transport == 'sse'
      entry = { 'type' => 'remote', 'url' => server['url'] }
      entry['headers'] = server['headers'] if server['headers'].is_a?(Hash) && !server['headers'].empty?
      entry['disabled'] = true if server['enabled'] == false || server['disabled'] == true
      entry['timeout'] = server['timeout'] if server.key?('timeout')
      entry['timeout'] = server['timeout_ms'] if server.key?('timeout_ms')
      entry
    else
      server
    end
  end

  def self.build_agent(name, fields, reference)
    fields = {} if fields.nil?
    raise Error, "profile agent #{name} must be a hash" unless fields.is_a?(Hash)
    if fields.key?('model')
      raise Conflict, "overlay ownership conflict: profile agent #{name} sets compiler-owned model"
    end
    unknown = fields.keys - AGENT_KEYS
    unless unknown.empty?
      raise Error, "profile agent #{name} has unsupported key #{unknown.first.inspect}"
    end
    entry = {}
    fields.each { |key, value| entry[key] = value }
    entry['model'] = reference
    entry
  end

  def self.resolve(models, slot)
    raise Error, 'models must respond to resolve' unless models.respond_to?(:resolve)
    resolved = models.resolve('opencode', slot.to_s)
    raise Error, "no resolved model for opencode #{slot}" unless resolved.is_a?(Hash)
    resolved = stringify(resolved)
    model = resolved['model']
    unless model.is_a?(String) && model.match?(MODEL_REFERENCE)
      raise Error, "invalid resolved model for opencode #{slot}: #{model.inspect}"
    end
    resolved
  end

  def self.model_reference(resolved, slot, with_effort)
    model = resolved['model'].to_s
    return model unless with_effort
    effort = resolved['effort']
    return model if effort.nil? || effort.to_s.empty?
    "#{model}##{effort}"
  end

  def self.build_providers(models, local)
    raise Error, 'models must respond to strata' unless models.respond_to?(:strata)
    raw = stringify(models.strata)
    raise Error, 'models.strata must be a hash' unless raw.is_a?(Hash)
    provider, id = local['model'].to_s.split('/', 2)
    raise Error, 'local model must use the strata provider' unless provider == 'strata' && id && !id.empty?
    settings = {}
    settings['baseURL'] = raw['baseUrl'] if raw['baseUrl'].is_a?(String)
    key = api_key_reference(raw['apiKey'])
    settings['apiKey'] = key unless key.nil?
    entry = { 'name' => id }
    limit = {}
    limit['context'] = local['context'] if positive_integer?(local['context'])
    limit['output'] = local['max_output'] if positive_integer?(local['max_output'])
    entry['limit'] = limit unless limit.empty?
    {
      'strata' => {
        'name' => 'strata',
        'package' => PROVIDER_PACKAGE,
        'settings' => settings,
        'models' => { id => entry }
      }
    }
  end

  def self.api_key_reference(value)
    return nil unless value.is_a?(String) && !value.empty?
    name = value.sub(/\A\$/, '')
    return ENGINE_KEY_REFERENCE if name == 'STRATA_API_KEY'
    return name if name.start_with?('{env:', '{file:')
    "{env:#{name}}"
  end

  def self.positive_integer?(value)
    value.is_a?(Integer) && value > 0
  end

  def self.stringify(value)
    case value
    when Hash
      value.each_with_object({}) do |(key, item), out|
        out[key.to_s] = stringify(item)
      end
    when Array
      value.map { |item| stringify(item) }
    when String
      value.dup
    else
      value
    end
  end

  def self.dream_model_reference(models)
    return nil unless models.respond_to?(:route_defined?)
    return nil unless models.route_defined?('opencode', 'dream')
    resolved = resolve(models, 'dream')
    provider = resolved['model'].to_s.split('/', 2).first
    unless %w[strata claude-agent openai opencode-go].include?(provider)
      raise Error, "unsupported provider for opencode dream: #{provider.inspect}"
    end
    model_reference(resolved, 'dream', true)
  end

  private_class_method :load_overlay, :load_profiles, :validate_profiles, :load_shared,
                       :normalize_mcp, :normalize_mcp_server, :build_agent, :resolve,
                       :model_reference, :build_providers, :api_key_reference,
                       :positive_integer?, :stringify
end
