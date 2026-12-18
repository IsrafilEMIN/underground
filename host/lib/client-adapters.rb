module ClientAdapters
  class Error < StandardError; end
  class Conflict < Error; end

  OMP_OWNERS = [
    ['modelRoles'],
    ['retry', 'fallbackChains'],
    ['skills', 'customDirectories'],
    ['contextFiles', 'extra'],
    ['guard']
  ].freeze

  CLAUDE_OWNERS = [
    ['model'],
    ['effortLevel'],
    ['fallbackModel'],
    ['apiKeyHelper'],
    ['guard']
  ].freeze

  CLAUDE_ENV_BLOCKED_PARTS = %w[AUTH TOKEN SECRET PASSWORD PASSWD PASS CREDENTIAL CREDENTIALS KEY URL].freeze
  PRIMARY_SLOTS = %w[main agent default].freeze
  OMP_PROVIDERS = %w[strata claude-agent anthropic openai openai-codex opencode-go].freeze
  OMP_SHARED_INSTRUCTIONS = %w[~/.agents/AGENTS.md ~/.agents/RULES.md ~/.agents/WATCHDOG.md].freeze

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

  def self.path_conflicts?(path, owner)
    owner == path ||
      owner[0, path.length] == path ||
      path[0, owner.length] == owner
  end

  def self.collect_paths(value, prefix, out)
    if value.is_a?(Hash) && !value.empty?
      value.each do |key, item|
        collect_paths(item, prefix + [key.to_s], out)
      end
    elsif !prefix.empty?
      out << prefix
    end
  end

  def self.check_overlay(harness, overlay, owners)
    return {} if overlay.nil?
    raise Error, 'overlay must be a hash' unless overlay.is_a?(Hash)
    value = stringify(overlay)
    paths = []
    collect_paths(value, [], paths)
    paths.each do |path|
      owners.each do |owner|
        next unless path_conflicts?(path, owner)
        raise Conflict, "overlay ownership conflict: #{harness} overlay #{path.join('.')} conflicts with compiler-owned #{owner.join('.')}"
      end
    end
    value
  end

  def self.forbidden_claude_env_key?(name)
    text = name.to_s.strip.upcase
    return true if text.start_with?('ANTHROPIC_', 'CLAUDE_')
    return true if text.include?('MODEL')
    return true if text.include?('PROXY')
    return true if text.include?('OAUTH')
    return true if text.include?('HEADER')
    return true if text.include?('API_KEY') || text.include?('APIKEY')
    return true if text.include?('BASE_URL') || text.include?('BASEURL')
    return true if text.include?('ENDPOINT') || text.include?('RELAY')
    return true if text.split('_').any? { |part| CLAUDE_ENV_BLOCKED_PARTS.include?(part) }
    text =~ /(?:^|_)(?:ACCESS|PRIVATE|SECRET|SIGNING|ENCRYPTION)_KEY(?:_|$)/
  end

  def self.check_claude_overlay(overlay)
    value = check_overlay('claude', overlay, CLAUDE_OWNERS)
    if value.key?('env')
      env = value['env']
      raise Error, 'claude overlay env must be a hash' unless env.is_a?(Hash)
      env.each_key do |name|
        next unless forbidden_claude_env_key?(name)
        raise Conflict, "overlay ownership conflict: claude overlay env.#{name} is forbidden on the unmodified CLI route"
      end
    end
    value
  end

  def self.load_shared(shared)
    return {} if shared.nil?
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

  def self.split_model(model, harness, slot)
    raise Error, "invalid model for #{harness}/#{slot}: #{model.inspect}" unless model.is_a?(String) && !model.empty?
    provider, id = model.split('/', 2)
    if provider.nil? || provider.empty? || id.nil? || id.empty?
      raise Error, "invalid model for #{harness}/#{slot}: expected provider/model"
    end
    [provider, id]
  end

  def self.resolve_role(models, harness, slot)
    value = models.resolve(harness, slot.to_s)
    raise Error, "no resolved target for #{harness}/#{slot}" unless value.is_a?(Hash)
    value = stringify(value)
    split_model(value['model'], harness, slot)
    fallback = value['fallback'].nil? ? [] : value['fallback']
    raise Error, "resolved fallback for #{harness}/#{slot} must be a list" unless fallback.is_a?(Array)
    value['fallback'] = fallback.map do |entry|
      raise Error, "resolved fallback for #{harness}/#{slot} must be a hash" unless entry.is_a?(Hash)
      item = stringify(entry)
      split_model(item['model'], harness, slot)
      item
    end
    value
  end

  def self.require_provider!(resolved, harness, slot, expected)
    provider, id = split_model(resolved['model'], harness, slot)
    raise Error, "unsupported route for #{harness}/#{slot}: #{provider}" unless provider == expected
    [provider, id]
  end

  def self.append_notice(models, harness, label)
    return unless models.respond_to?(:notices)
    notices = models.notices
    return unless notices.is_a?(Array)
    message = "unsupported #{label} for #{harness}"
    notices << message unless notices.include?(message)
  end

  def self.positive_integer?(value)
    value.is_a?(Integer) && value > 0
  end

  def self.native_effort(effort)
    return nil if effort.nil?
    text = effort.to_s
    return nil if text.empty?
    text == 'none' ? 'off' : text
  end

  def self.model_selector(resolved)
    text = resolved['model'].to_s
    effort = native_effort(resolved['effort'])
    effort ? "#{text}:#{effort}" : text
  end

  def self.primary_slot(slots)
    PRIMARY_SLOTS.each do |candidate|
      return candidate if slots.include?(candidate)
    end
    slots.first
  end

  def self.normalize_mcp_server(name, server)
    raise Error, "mcp server #{name} must be a hash" unless server.is_a?(Hash)
    value = stringify(server)
    kind = value['transport'] || value['type']
    command = value['command']
    args = value['args'].is_a?(Array) ? value['args'].map(&:to_s) : []
    if command.is_a?(Array)
      raise Error, "mcp server #{name} command list is empty" if command.empty?
      args = command[1..-1].map(&:to_s)
      command = command.first
    end
    url = value['url']
    transport = case kind
                when 'stdio', 'local' then 'stdio'
                when 'http' then 'http'
                when 'sse' then 'sse'
                when 'remote'
                  url ? 'http' : 'stdio'
                when nil, ''
                  url ? 'http' : 'stdio'
                else
                  raise Error, "mcp server #{name} has unsupported transport #{kind.inspect}"
                end
    env = value.key?('env') ? value['env'] : value['environment']
    enabled = if value.key?('enabled')
                value['enabled']
              elsif value.key?('disabled')
                !value['disabled']
              end
    {
      'transport' => transport,
      'command' => transport == 'stdio' ? command : nil,
      'args' => transport == 'stdio' ? args : nil,
      'env' => transport == 'stdio' && env.is_a?(Hash) ? env : nil,
      'cwd' => transport == 'stdio' ? value['cwd'] : nil,
      'url' => transport == 'stdio' ? nil : url,
      'headers' => transport == 'stdio' ? nil : (value['headers'].is_a?(Hash) ? value['headers'] : nil),
      'enabled' => enabled,
      'timeout' => value.key?('timeout_ms') ? value['timeout_ms'] : value['timeout']
    }
  end

  def self.omp_mcp(shared, models)
    mcp = shared['mcp']
    servers = mcp.is_a?(Hash) && mcp['servers'].is_a?(Hash) ? mcp['servers'] : {}
    if mcp.is_a?(Hash)
      mcp.each_key do |key|
        append_notice(models, 'omp', "shared.mcp.#{key}") unless key == 'servers'
      end
    end
    rendered = {}
    servers.each do |name, server|
      server = normalize_mcp_server(name.to_s, server)
      entry = { 'type' => server['transport'] }
      if server['transport'] == 'stdio'
        raise Error, "mcp server #{name} has no command" unless server['command'].is_a?(String) && !server['command'].empty?
        entry['command'] = server['command']
        entry['args'] = server['args'] unless server['args'].nil? || server['args'].empty?
        entry['env'] = server['env'] if server['env'] && !server['env'].empty?
        entry['cwd'] = server['cwd'] if server['cwd'].is_a?(String) && !server['cwd'].empty?
      else
        raise Error, "mcp server #{name} has no url" unless server['url'].is_a?(String) && !server['url'].empty?
        entry['url'] = server['url']
        entry['headers'] = server['headers'] if server['headers'] && !server['headers'].empty?
      end
      entry['enabled'] = false if server['enabled'] == false
      entry['timeout'] = server['timeout'] unless server['timeout'].nil?
      rendered[name.to_s] = entry
    end
    { 'mcpServers' => rendered }
  end

  def self.omp_providers
    if defined?(ModelDefaults) && ModelDefaults.const_defined?(:HARNESS_PROVIDERS)
      table = ModelDefaults::HARNESS_PROVIDERS
      if table.is_a?(Hash) && table['omp'].is_a?(Array)
        return table['omp'].map(&:to_s)
      end
    end
    OMP_PROVIDERS
  end

  def self.validate_omp_provider!(resolved, slot)
    provider, id = split_model(resolved['model'], 'omp', slot)
    raise Error, "unsupported route for omp/#{slot}: #{provider}" unless omp_providers.include?(provider)
    [provider, id]
  end

  def self.omp_strata_efforts(models)
    unless models.respond_to?(:strata_efforts)
      raise Error, 'models.strata_efforts must be defined'
    end
    efforts = models.strata_efforts
    unless efforts.is_a?(Array) && !efforts.empty? &&
           efforts.all? { |effort| effort.is_a?(String) && !effort.empty? } &&
           efforts.uniq.size == efforts.size
      raise Error, 'models.strata_efforts must be a non-empty unique list of strings'
    end
    efforts.dup
  end

  def self.omp_model_entry(resolved, efforts, compat, default_effort)
    _provider, id = split_model(resolved['model'], 'omp', 'model')
    entry = { 'id' => id }
    entry['contextWindow'] = resolved['context'] if positive_integer?(resolved['context'])
    entry['maxTokens'] = resolved['max_output'] if positive_integer?(resolved['max_output'])
    input = resolved['input']
    entry['input'] = input.dup if input.is_a?(Array) && !input.empty?
    entry['reasoning'] = true
    entry['thinking'] = {
      'mode' => 'effort',
      'efforts' => efforts.dup,
      'defaultLevel' => default_effort,
      'requiresEffort' => false
    }
    entry['compat'] = stringify(compat) unless compat.nil?
    entry
  end

  def self.omp_strata_entry(resolved, efforts, compat, entries)
    effort = resolved['effort'].to_s
    unless !effort.empty? && efforts.include?(effort)
      raise Error, "models.strata_efforts must include strata effort #{effort.inspect}"
    end
    entries[resolved['model']] ||= omp_model_entry(resolved, efforts, compat, effort)
  end

  def self.omp(overlay, shared, models)
    config = check_overlay('omp', overlay, OMP_OWNERS)
    shared = load_shared(shared)
    slots = Array(models.slots('omp')).map(&:to_s).uniq
    raise Error, 'omp main slot is required' unless slots.include?('main')
    main = resolve_role(models, 'omp', 'main')
    slots = ['main'] + slots.reject { |slot| slot == 'main' }
    roles = slots.map do |slot|
      resolved = slot == 'main' ? main : resolve_role(models, 'omp', slot)
      validate_omp_provider!(resolved, slot)
      resolved['fallback'].each { |entry| validate_omp_provider!(entry, slot) }
      [slot, resolved]
    end
    strata_present = roles.any? do |_slot, resolved|
      split_model(resolved['model'], 'omp', 'main').first == 'strata' ||
        resolved['fallback'].any? { |entry| split_model(entry['model'], 'omp', 'main').first == 'strata' }
    end
    efforts = nil
    compat = nil
    provider = nil
    if strata_present
      efforts = omp_strata_efforts(models)
      provider = stringify(models.strata)
      raise Error, 'models.strata must be a hash' unless provider.is_a?(Hash)
      compat = provider.delete('compat')
      raise Error, 'models.strata.compat must be a hash' unless compat.is_a?(Hash)
    end

    model_roles = {}
    fallback_chains = {}
    strata_entries = {}
    roles.each do |slot, resolved|
      provider_name, = validate_omp_provider!(resolved, slot)
      native_key = PRIMARY_SLOTS.include?(slot) ? 'default' : slot
      model_roles[native_key] = model_selector(resolved)
      omp_strata_entry(resolved, efforts, compat, strata_entries) if provider_name == 'strata'
      fallback_chains[native_key] = resolved['fallback'].map do |entry|
        entry_provider, = validate_omp_provider!(entry, slot)
        omp_strata_entry(entry, efforts, compat, strata_entries) if entry_provider == 'strata'
        model_selector(entry)
      end
    end

    config['modelRoles'] = model_roles
    existing_retry = config['retry'].nil? ? {} : config['retry']
    raise Error, 'omp overlay retry must be a hash' unless existing_retry.is_a?(Hash)
    config['retry'] = stringify(existing_retry).merge('fallbackChains' => fallback_chains)

    skills = shared['skills']
    if skills.is_a?(Array) && !skills.empty?
      existing_skills = config['skills'].nil? ? {} : config['skills']
      raise Error, 'omp overlay skills must be a hash' unless existing_skills.is_a?(Hash)
      config['skills'] = stringify(existing_skills).merge('customDirectories' => skills.dup)
    end
    instructions = shared['instructions']
    if instructions.is_a?(Array) && instructions.any? { |path| !OMP_SHARED_INSTRUCTIONS.include?(path) }
      append_notice(models, 'omp', 'shared.instructions')
    end
    shared.each_key do |key|
      append_notice(models, 'omp', "shared.#{key}") unless %w[instructions skills mcp].include?(key)
    end

    providers_doc = {}
    if strata_present
      providers_doc['strata'] = provider.merge('models' => strata_entries.values)
    end
    models_doc = { 'providers' => providers_doc }

    { 'config.yml' => config, 'models.yml' => models_doc, 'mcp.json' => omp_mcp(shared, models) }
  end

  def self.claude(overlay, shared, models)
    settings = check_claude_overlay(overlay)
    shared = load_shared(shared)
    slots = Array(models.slots('claude')).map(&:to_s).uniq
    raise Error, 'no claude slots' if slots.empty?
    primary_name = primary_slot(slots)
    primary = resolve_role(models, 'claude', primary_name)
    _provider, model_id = require_provider!(primary, 'claude', primary_name, 'claude-agent')
    settings['model'] = model_id
    if primary['effort'].nil? || primary['effort'].to_s.empty?
      settings.delete('effortLevel')
    else
      settings['effortLevel'] = primary['effort'].to_s
    end
    append_notice(models, 'claude', 'shared.instructions') if shared['instructions'].is_a?(Array) && !shared['instructions'].empty?
    append_notice(models, 'claude', 'shared.skills') if shared['skills'].is_a?(Array) && !shared['skills'].empty?
    mcp = shared['mcp']
    mcp_content = mcp.is_a?(Hash) && ((mcp['servers'].is_a?(Hash) && !mcp['servers'].empty?) || mcp.keys.any? { |key| key != 'servers' })
    append_notice(models, 'claude', 'shared.mcp') if mcp_content
    shared.each_key do |key|
      append_notice(models, 'claude', "shared.#{key}") unless %w[instructions skills mcp].include?(key)
    end
    settings
  end
end
