class ModelDefaults
  SCHEMA = 2
  HARNESSES = %w[omp opencode claude].freeze
  PROVIDERS = %w[strata claude-agent anthropic openai openai-codex opencode-go].freeze
  MANUAL_PROVIDERS = %w[anthropic openai openai-codex opencode-go].freeze
  EFFORTS = %w[none minimal low medium high xhigh max].freeze
  HARNESS_EFFORTS = {
    'omp' => %w[minimal low medium high xhigh max].freeze,
    'opencode' => %w[none minimal low medium high xhigh max].freeze,
    'claude' => %w[low medium high xhigh].freeze
  }.freeze
  INPUTS = %w[text image].freeze
  OMP_SLOTS = %w[main slow advisor plan task smol commit tiny memory vision web dream].freeze
  NON_OPENCODE_SLOTS = ((OMP_SLOTS - %w[main]) + %w[title compaction compression summary build_plan]).uniq.freeze
  NO_RUNTIME_FALLBACK = %w[opencode claude].freeze
  HARNESS_PROVIDERS = {
    'omp' => %w[strata claude-agent anthropic openai openai-codex opencode-go].freeze,
    'opencode' => %w[strata claude-agent openai opencode-go].freeze,
    'claude' => %w[claude-agent].freeze
  }.freeze
  TOP_KEYS = %w[schema catalog providers defaults exceptions].freeze
  CATALOG_KEYS = %w[efforts context contextWindow input maxTokens manual].freeze
  PROVIDER_KEYS = %w[baseUrl apiKey api compat].freeze
  ROUTE_KEYS = %w[model effort fallback].freeze
  EXCEPTION_KEYS = %w[model effort fallback reason].freeze

  attr_reader :notices

  def initialize(doc, engine)
    raise ArgumentError, 'doc must be a hash' unless doc.is_a?(Hash)
    raise ArgumentError, 'engine must be a hash' unless engine.is_a?(Hash)
    @doc = doc
    @engine = engine
    @notices = NO_RUNTIME_FALLBACK.map { |harness| "#{harness.capitalize} (#{harness}) has no native runtime fallback chain" }
    validate_doc!
    @catalog = doc['catalog']
    @defaults = doc['defaults']
    @exceptions = doc['exceptions']
  end

  def resolve(harness, slot)
    validate_harness!(harness)
    validate_slot!(slot)
    route = route_for(harness, slot)
    raise ArgumentError, "no route for #{harness} #{slot}" unless route
    selected_index = nil
    if supported_provider?(harness, route['model'])
      primary = resolve_entry(harness, route)
    else
      pair = select_fallback(harness, route, slot, route['fallback'] || [])
      selected_index = pair[0]
      primary = pair[1]
    end
    entries = route['fallback'] || []
    if !entries.empty? && NO_RUNTIME_FALLBACK.include?(harness)
      add_notice("#{harness} #{slot} declares fallback but has no native runtime fallback chain")
    end
    fallbacks = []
    entries.each_with_index do |entry, index|
      next if index == selected_index
      next unless supported_provider?(harness, entry['model'])
      fallbacks << resolve_entry(harness, entry)
    end
    {
      'model' => primary['model'],
      'effort' => primary['effort'],
      'context' => primary['context'],
      'max_output' => primary['max_output'],
      'input' => primary['input'],
      'fallback' => fallbacks
    }
  end

  def slots(harness)
    validate_harness!(harness)
    candidates = @defaults.keys.dup
    if @exceptions.key?(harness)
      @exceptions[harness].each_key { |slot| candidates << slot unless candidates.include?(slot) }
    end
    case harness
    when 'omp'
      OMP_SLOTS.select { |slot| candidates.include?(slot) }
    when 'claude'
      candidates.include?('main') ? ['main'] : []
    else
      candidates.select { |slot| opencode_slot?(slot) }
    end
  end

  def strata
    @doc['providers']['strata']
  end

  def strata_efforts
    entry = @catalog['strata/current']
    entry ? entry['efforts'].dup : []
  end

  def route_defined?(harness, slot)
    validate_harness!(harness)
    validate_slot!(slot)
    !route_for(harness, slot).nil?
  end

  private

  def select_fallback(harness, route, slot, entries)
    entries.each_with_index do |entry, index|
      next unless supported_provider?(harness, entry['model'])
      resolved = resolve_entry(harness, entry)
      add_notice("#{harness} #{slot} selected fallback #{entry['model']} effort #{entry['effort']} (resolved #{resolved['model']} effort #{resolved['effort']})")
      return [index, resolved]
    end
    raise ArgumentError, "no usable fallback for #{harness} #{slot} from #{route['model']}"
  end

  def resolve_entry(harness, entry)
    effort = entry['effort']
    unless HARNESS_EFFORTS.fetch(harness).include?(effort)
      raise ArgumentError, "effort #{effort.inspect} is not supported by #{harness}"
    end
    model = entry['model']
    provider = parse_model!(model)
    catalog = @catalog[model]
    unless catalog['efforts'].include?(effort)
      raise ArgumentError, "effort #{effort.inspect} is not supported by #{model}"
    end
    if provider == 'strata'
      meta = strata_metadata(catalog)
      resolved_model = "strata/#{meta[:model]}"
      add_limit_notice(resolved_model, 'contextWindow', meta[:context], meta[:context_source])
      if meta[:max_output].nil?
        add_limit_notice(resolved_model, 'maxTokens', 'unset', 'engine')
      else
        add_limit_notice(resolved_model, 'maxTokens', meta[:max_output], meta[:max_output_source])
      end
      resolved_hash(resolved_model, effort, meta[:context], meta[:max_output], meta[:input])
    else
      context, context_source = catalog_context(catalog)
      max_output = catalog['maxTokens'] if catalog.key?('maxTokens')
      add_limit_notice(model, 'contextWindow', context, context_source) unless context.nil?
      add_limit_notice(model, 'maxTokens', max_output, 'models.yml') unless max_output.nil?
      resolved_hash(model, effort, context, max_output, catalog_input(catalog))
    end
  end

  def supported_provider?(harness, model)
    provider = parse_model!(model)
    HARNESS_PROVIDERS.fetch(harness).include?(provider)
  end

  def strata_metadata(catalog)
    entry = strata_engine_entry
    model = entry['model']
    unless model_segment?(model)
      raise ArgumentError, "engine model #{model.inspect} is not a plain model id"
    end
    context, context_source = catalog_context(catalog)
    if context.nil?
      context = entry['context']
      unless context.is_a?(Integer) && context.positive?
        raise ArgumentError, 'engine context must be a positive integer'
      end
      context_source = 'engine'
    end
    if catalog.key?('maxTokens')
      max_output = catalog['maxTokens']
      max_output_source = 'models.yml'
    else
      max_output = entry['maxOutput']
      unless max_output.nil? || (max_output.is_a?(Integer) && max_output.positive?)
        raise ArgumentError, 'engine maxOutput must be a positive integer'
      end
      max_output_source = 'engine'
    end
    input = catalog.key?('input') ? catalog['input'].dup : engine_input(entry)
    {
      model: model,
      context: context,
      context_source: context_source,
      max_output: max_output,
      max_output_source: max_output_source,
      input: input
    }
  end

  def strata_engine_entry
    providers = @engine['providers']
    raise ArgumentError, 'engine discovery has no providers mapping' unless providers.is_a?(Hash)
    entry = providers['strata']
    raise ArgumentError, 'engine discovery has no strata metadata' unless entry.is_a?(Hash)
    entry
  end

  def catalog_context(catalog)
    return [catalog['contextWindow'], 'models.yml'] if catalog.key?('contextWindow')
    return [catalog['context'], 'models.yml'] if catalog.key?('context')
    [nil, nil]
  end

  def catalog_input(catalog)
    catalog.key?('input') ? catalog['input'].dup : nil
  end

  def engine_input(entry)
    return nil unless entry.key?('input') && !entry['input'].nil?
    validate_input!(entry['input'], 'engine input')
  end

  def validate_input!(input, what)
    unless input.is_a?(Array) && !input.empty? && input.uniq.size == input.size &&
           input.all? { |kind| kind.is_a?(String) && INPUTS.include?(kind) }
      raise ArgumentError, "#{what} must be a non-empty array of text or image"
    end
    input.dup
  end

  def add_limit_notice(model, limit, value, source)
    add_notice("model limit #{model} #{limit}=#{value} (#{source})")
  end

  def resolved_hash(model, effort, context, max_output, input)
    {
      'model' => model,
      'effort' => effort,
      'context' => context,
      'max_output' => max_output,
      'input' => input
    }
  end

  def validate_doc!
    validate_exact_keys(@doc, TOP_KEYS, [], 'doc')
    raise ArgumentError, 'schema must be 2' unless @doc['schema'].is_a?(Integer) && @doc['schema'] == SCHEMA
    validate_catalog!(@doc['catalog'])
    validate_providers!(@doc['providers'])
    validate_defaults!(@doc['defaults'])
    validate_exceptions!(@doc['exceptions'])
  end

  def validate_exact_keys(hash, required, optional, what)
    raise ArgumentError, "#{what} must be a mapping" unless hash.is_a?(Hash)
    keys = hash.keys
    raise ArgumentError, "#{what} keys must be strings" unless keys.all? { |key| key.is_a?(String) }
    extra = keys - required - optional
    raise ArgumentError, "#{what} has unknown key #{extra.first.inspect}" unless extra.empty?
    missing = required - keys
    raise ArgumentError, "#{what} is missing #{missing.first.inspect}" unless missing.empty?
  end

  def validate_catalog!(catalog)
    raise ArgumentError, 'catalog must be a mapping' unless catalog.is_a?(Hash)
    catalog.each do |model, entry|
      provider = parse_model!(model)
      validate_exact_keys(entry, %w[efforts], %w[context contextWindow input maxTokens manual], "catalog #{model}")
      efforts = entry['efforts']
      unless efforts.is_a?(Array) && !efforts.empty? &&
             efforts.all? { |effort| effort.is_a?(String) && EFFORTS.include?(effort) } &&
             efforts.uniq.size == efforts.size
        raise ArgumentError, "catalog #{model} efforts must be unique supported effort names"
      end
      if MANUAL_PROVIDERS.include?(provider)
        raise ArgumentError, "catalog #{model} requires manual: true" unless entry['manual'].equal?(true)
      elsif entry.key?('manual')
        raise ArgumentError, "catalog #{model} cannot set manual"
      end
      if entry.key?('context') && entry.key?('contextWindow')
        raise ArgumentError, "catalog #{model} cannot set both context and contextWindow"
      end
      if entry.key?('context')
        unless MANUAL_PROVIDERS.include?(provider)
          raise ArgumentError, "catalog #{model} cannot set context"
        end
        context = entry['context']
        unless context.is_a?(Integer) && context.positive?
          raise ArgumentError, "catalog #{model} context must be a positive integer"
        end
      end
      if entry.key?('contextWindow')
        context_window = entry['contextWindow']
        unless context_window.is_a?(Integer) && context_window.positive?
          raise ArgumentError, "catalog #{model} contextWindow must be a positive integer"
        end
      end
      if entry.key?('maxTokens')
        max_tokens = entry['maxTokens']
        unless max_tokens.is_a?(Integer) && max_tokens.positive?
          raise ArgumentError, "catalog #{model} maxTokens must be a positive integer"
        end
      end
      if entry.key?('input')
        validate_input!(entry['input'], "catalog #{model} input")
      end
    end
  end

  def validate_providers!(providers)
    validate_exact_keys(providers, %w[strata], [], 'providers')
    strata = providers['strata']
    validate_exact_keys(strata, PROVIDER_KEYS, [], 'providers.strata')
    base_url = strata['baseUrl']
    unless base_url.is_a?(String) && !base_url.empty? && base_url !~ /\s/ && base_url !~ /@[A-Z_]+@/
      raise ArgumentError, 'providers.strata.baseUrl must be a non-empty string'
    end
    raise ArgumentError, 'providers.strata.apiKey must be STRATA_API_KEY' unless strata['apiKey'] == 'STRATA_API_KEY'
    raise ArgumentError, 'providers.strata.api must be openai-completions' unless strata['api'] == 'openai-completions'
    compat = strata['compat']
    raise ArgumentError, 'providers.strata.compat must be a mapping' unless compat.is_a?(Hash)
    compat.each do |key, value|
      raise ArgumentError, 'providers.strata.compat keys must be non-empty strings' unless key.is_a?(String) && !key.empty?
      unless value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Float) ||
             value.equal?(true) || value.equal?(false)
        raise ArgumentError, "providers.strata.compat #{key} has an invalid value"
      end
    end
  end

  def validate_defaults!(defaults)
    raise ArgumentError, 'defaults must be a mapping' unless defaults.is_a?(Hash)
    defaults.each do |slot, route|
      validate_slot_name!(slot)
      validate_route!(route, "defaults.#{slot}", false)
    end
  end

  def validate_exceptions!(exceptions)
    raise ArgumentError, 'exceptions must be a mapping' unless exceptions.is_a?(Hash)
    exceptions.each do |harness, slots|
      raise ArgumentError, "unknown harness #{harness.inspect}" unless harness.is_a?(String) && HARNESSES.include?(harness)
      raise ArgumentError, "exceptions.#{harness} must be a mapping" unless slots.is_a?(Hash)
      slots.each do |slot, route|
        validate_slot_name!(slot)
        unless slot_allowed?(harness, slot)
          raise ArgumentError, "slot #{slot.inspect} is not supported by #{harness}"
        end
        validate_route!(route, "exceptions.#{harness}.#{slot}", true)
        validate_harness_effort!(harness, route['effort'], "exceptions.#{harness}.#{slot} effort")
        (route['fallback'] || []).each_with_index do |item, index|
          validate_harness_effort!(harness, item['effort'], "exceptions.#{harness}.#{slot} fallback #{index} effort")
        end
      end
    end
  end

  def validate_route!(route, what, exception)
    if exception
      validate_exact_keys(route, %w[model effort reason], %w[fallback], what)
      reason = route['reason']
      raise ArgumentError, "#{what} reason must be a non-empty string" unless reason.is_a?(String) && !reason.strip.empty?
      if route.key?('fallback') && !route['fallback'].is_a?(Array)
        raise ArgumentError, "#{what} fallback must be an array"
      end
    else
      validate_exact_keys(route, ROUTE_KEYS, [], what)
      raise ArgumentError, "#{what} fallback must be an array" unless route['fallback'].is_a?(Array)
    end
    validate_model!(route['model'], "#{what} model")
    validate_effort!(route['model'], route['effort'], "#{what} effort")
    (route['fallback'] || []).each_with_index do |item, index|
      validate_exact_keys(item, %w[model effort], [], "#{what} fallback #{index}")
      validate_model!(item['model'], "#{what} fallback #{index} model")
      validate_effort!(item['model'], item['effort'], "#{what} fallback #{index} effort")
    end
  end

  def validate_model!(model, what)
    parse_model!(model)
    raise ArgumentError, "#{what} is not in catalog" unless @doc['catalog'].key?(model)
  end

  def validate_effort!(model, effort, what)
    unless effort.is_a?(String) && @doc['catalog'][model]['efforts'].include?(effort)
      raise ArgumentError, "#{what} #{effort.inspect} is not supported by #{model}"
    end
  end

  def validate_harness_effort!(harness, effort, what)
    unless HARNESS_EFFORTS.fetch(harness).include?(effort)
      raise ArgumentError, "#{what} #{effort.inspect} is not supported by #{harness}"
    end
  end

  def parse_model!(model)
    raise ArgumentError, 'model must be a provider/model string' unless model.is_a?(String)
    provider, id = model.split('/', 2)
    if provider.nil? || id.nil? || !PROVIDERS.include?(provider) || !model_segment?(id)
      raise ArgumentError, "invalid model #{model.inspect}"
    end
    raise ArgumentError, "invalid strata model #{model.inspect}" if provider == 'strata' && id != 'current'
    provider
  end

  def model_segment?(value)
    value.is_a?(String) && !value.empty? && value !~ /[#:\s\/]/ &&
      value !~ /[[:cntrl:]]/ && value !~ /@[A-Z_]+@/
  end

  def validate_harness!(harness)
    raise ArgumentError, "unknown harness #{harness.inspect}" unless harness.is_a?(String) && HARNESSES.include?(harness)
  end

  def validate_slot_name!(slot)
    unless slot.is_a?(String) && slot =~ /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/
      raise ArgumentError, "invalid slot #{slot.inspect}"
    end
  end

  def validate_slot!(slot)
    validate_slot_name!(slot)
  end

  def slot_allowed?(harness, slot)
    case harness
    when 'omp' then OMP_SLOTS.include?(slot)
    when 'claude' then slot == 'main'
    else opencode_slot?(slot)
    end
  end

  def opencode_slot?(slot)
    slot == 'main' || slot == 'local' || !NON_OPENCODE_SLOTS.include?(slot)
  end

  def route_for(harness, slot)
    return @exceptions[harness][slot] if @exceptions.key?(harness) && @exceptions[harness].key?(slot)
    @defaults[slot]
  end

  def add_notice(message)
    @notices << message unless @notices.include?(message)
  end
end
