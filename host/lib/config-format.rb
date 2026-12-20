#!/usr/bin/env ruby
require 'fileutils'
require 'json'
require 'yaml'
require_relative 'engine-binding'

HARNESSES = %w[omp opencode claude].freeze
ENGINE_KEY = 'STRATA_API_KEY'.freeze
ENGINE_TOKEN = '@ENGINE_MODEL@'.freeze

def fail!(message)
  warn "config-format: #{message}"
  exit 1
end

def validate_engine_binding!(doc, harness)
  EngineBinding.validate!(doc, harness)
rescue StandardError => e
  fail!(e.message)
end

FACTS_PATH = File.join(File.expand_path('../..', __dir__), 'host', 'facts').freeze

def facts_value(name)
  return nil unless File.file?(FACTS_PATH)
  File.foreach(FACTS_PATH) do |line|
    value = line[/\A#{Regexp.escape(name)}=(.*)/, 1]
    return value if value
  end
  nil
end

UG_ROOT = (facts_value('root') || '').freeze

def parse_args(argv)
  opts = { root: nil, gateway: '', token: '', harness: nil, discovered: nil, claude_inline: false }
  until argv.empty?
    arg = argv.shift
    case arg
    when '--root' then opts[:root] = argv.shift
    when '--gateway' then opts[:gateway] = argv.shift
    when '--token' then opts[:token] = argv.shift
    when '--harness' then opts[:harness] = argv.shift
    when '--discovered' then opts[:discovered] = argv.shift
    when '--claude-inline' then opts[:claude_inline] = true
    else fail!("unknown argument #{arg}")
    end
  end
  fail!('missing --root') unless opts[:root]
  fail!("no such folder #{opts[:root]}") unless File.directory?(opts[:root])
  fail!('missing --harness') unless opts[:harness]
  fail!("unknown harness #{opts[:harness]}; use #{HARNESSES.join(', ')}") unless HARNESSES.include?(opts[:harness])
  opts
end

def load_yaml(path)
  value = YAML.safe_load(File.read(path), [], [], false)
  fail!("#{path} is not a mapping") unless value.is_a?(Hash)
  value
rescue Psych::Exception => e
  fail!("cannot read #{path}: #{e.message}")
end

def expand(value, gateway, token)
  case value
  when String
    fail!("@UG_ROOT@ needs a root fact in #{FACTS_PATH}") if value.include?('@UG_ROOT@') && UG_ROOT.empty?
    text = value.gsub('@GATEWAY@', gateway.to_s)
    text = text.gsub('@GATEWAY_TOKEN@', token.to_s.empty? ? '' : "$#{token}")
    text = text.gsub('@UG_ROOT@', UG_ROOT)
    left = text.scan(/@[A-Z_]+@/).find { |placeholder| placeholder != ENGINE_TOKEN }
    fail!("unknown placeholder #{left} in #{value}") if left
    text
  when Array
    value.map { |item| expand(item, gateway, token) }
  when Hash
    value.each_with_object({}) { |(key, item), out| out[key] = expand(item, gateway, token) }
  else
    value
  end
end

def load_discovery(path)
  return {} if path.nil? || path.empty? || !File.file?(path)
  value = JSON.parse(File.read(path))
  return {} unless value.is_a?(Hash)
  providers = value['providers']
  return {} unless providers.is_a?(Hash)
  providers.each_with_object({}) do |(id, entry), out|
    next unless entry.is_a?(Hash)
    model = entry['model']
    next unless model.is_a?(String) && !model.empty?
    out[id] = entry
  end
rescue JSON::ParserError, SystemCallError
  {}
end

def engine_provider?(provider)
  provider.is_a?(Hash) && provider['apiKey'] == ENGINE_KEY
end

def discovery_input(entry)
  input = entry['input']
  return nil unless input.is_a?(Array)
  kinds = input.map(&:to_s).select { |kind| %w[text image].include?(kind) }.uniq
  kinds.empty? ? nil : kinds
end

def positive_integer(value)
  value.is_a?(Integer) && value.positive? ? value : nil
end

def endpoint_key(value)
  value.is_a?(String) ? value.sub(%r{/+\z}, '') : nil
end

def same_endpoint?(left, right)
  left.is_a?(String) && right.is_a?(String) && endpoint_key(left) == endpoint_key(right)
end

def discovery_matches?(provider, entry)
  return true unless entry.key?('baseUrl')
  cached = endpoint_key(entry['baseUrl'])
  return false if cached.nil? || cached.empty?
  current = endpoint_key(provider['baseUrl'])
  !current.nil? && !current.empty? && cached == current
end

def matched_discovery(providers, discovered)
  return {} unless discovered.is_a?(Hash)
  discovered.each_with_object({}) do |(id, entry), out|
    provider = providers[id]
    next unless provider.is_a?(Hash) && entry.is_a?(Hash)
    out[id] = entry if discovery_matches?(provider, entry)
  end
end

def safe_engine_model_id?(value)
  value.is_a?(String) && value.match?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
end

def engine_token_provider_count(models)
  providers = models['providers']
  return 0 unless providers.is_a?(Hash)
  providers.count do |_id, provider|
    engine_provider?(provider) && provider['models'].is_a?(Array) &&
      provider['models'].any? { |model| model.is_a?(Hash) && model['id'] == ENGINE_TOKEN }
  end
end

def resolve_engine_models(models, discovered)
  tokens = {}
  providers = models['providers']
  return tokens unless providers.is_a?(Hash)
  discovered = matched_discovery(providers, discovered)
  providers.each do |id, provider|
    next unless engine_provider?(provider)
    entries = provider['models']
    next unless entries.is_a?(Array)
    template = entries.find { |model| model.is_a?(Hash) && model['id'] == ENGINE_TOKEN }
    next unless template
    entry = discovered[id]
    resolved = nil
    if entry
      resolved = entry['model'] if entry['model'].is_a?(String) && !entry['model'].empty?
    end
    if resolved
      if template['context'].nil? && template['contextWindow'].nil?
        context = positive_integer(entry['context'])
        template['context'] = context if context
      end
      if template['input'].nil?
        input = discovery_input(entry)
        template['input'] = input if input
      end
      if template['maxTokens'].nil?
        max_output = positive_integer(entry['maxOutput'])
        template['maxTokens'] = max_output if max_output
      end
    elsif template['fallback'].is_a?(String) && !template['fallback'].empty?
      resolved = template['fallback']
    end
    next unless resolved
    fail!("engine model #{resolved.inspect} is not a safe model id") unless safe_engine_model_id?(resolved)
    template['id'] = resolved
    template.delete('fallback')
    name = template['name']
    template['name'] = resolved if !name.is_a?(String) || name.empty?
    tokens[id] = resolved
  end
  tokens
end

def substitute_engine_token(text, tokens)
  tokens.each do |provider, id|
    text = text.gsub("#{provider}/#{ENGINE_TOKEN}") { "#{provider}/#{id}" }
  end
  if tokens.size == 1 && $engine_token_bare
    text = text.gsub(/(?<!\/)#{Regexp.escape(ENGINE_TOKEN)}/) { tokens.values.first }
  end
  text
end

def resolve_engine_refs(value, tokens)
  return value if tokens.empty?
  case value
  when String then substitute_engine_token(value, tokens)
  when Array then value.map { |item| resolve_engine_refs(item, tokens) }
  when Hash
    value.each_with_object({}) do |(key, item), out|
      out[substitute_engine_token(key, tokens)] = resolve_engine_refs(item, tokens)
    end
  else value
  end
end

def resolve_engine_file(path, tokens)
  return if tokens.empty? || !File.file?(path)
  text = File.read(path)
  resolved = substitute_engine_token(text, tokens)
  File.write(path, resolved) unless resolved == text
end

def install_omp_harness(root)
  harness = File.join(root, 'harnesses/omp')
  return unless File.directory?(harness)
  Dir.children(harness).sort.each do |name|
    next if name.start_with?('.')
    FileUtils.cp_r(File.join(harness, name), root, remove_destination: true)
  end
end

def write_claude_md(root, inline)
  path = File.join(root, 'CLAUDE.md')
  File.delete(path) if File.file?(path)
  names = %w[AGENTS.md RULES.md WATCHDOG.md].select { |name| File.file?(File.join(root, name)) }
  if inline
    sections = names.map { |name| "## #{name}\n\n#{File.read(File.join(root, name)).strip}\n" }
    File.write(path, sections.join("\n")) unless sections.empty?
  else
    lines = names.map { |name| "@~/.agents/#{name}" }
    File.write(path, "#{lines.join("\n")}\n") unless lines.empty?
  end
end

def install_claude_harness(root)
  harness = File.join(root, 'harnesses/claude')
  return unless File.directory?(harness)
  Dir.children(harness).sort.each do |name|
    next if name.start_with?('.')
    FileUtils.cp_r(File.join(harness, name), root, remove_destination: true)
  end
end

def convert_omp(models, gateway, token)
  out = expand(models, gateway, token)
  providers = out['providers']
  fail!('models.yml has no providers mapping') unless providers.is_a?(Hash)
  out.delete('default')
  providers.each do |_id, provider|
    fail!('a provider entry is not a mapping') unless provider.is_a?(Hash)
    provider.delete('transport')
    next unless provider['models'].is_a?(Array)
    provider['models'].each do |model|
      fail!('a model entry is not a mapping') unless model.is_a?(Hash)
      model['contextWindow'] = model.delete('context') if model.key?('context')
      model.delete('transport')
    end
  end
  out
end

def opencode_api_key(value, gateway, token)
  text = expand(value, gateway, token)
  return nil unless text.is_a?(String) && !text.empty?
  name = text.sub(/\A\$/, '')
  return '{file:/Library/Underground/engine-key}' if name == 'STRATA_API_KEY'
  return name if name.start_with?('{env:', '{file:')
  "{env:#{name}}"
end

def opencode_models(provider, gateway, token)
  models = provider['models']
  return {} unless models.is_a?(Array)
  out = {}
  models.each do |model|
    fail!('a model entry is not a mapping') unless model.is_a?(Hash)
    id = model['id']
    fail!('a model entry has no id') unless id.is_a?(String) && !id.empty?
    next if model['kind'] == 'stt'
    entry = { 'name' => (model['name'] || id).to_s }
    context = if model.key?('context') && !model['context'].nil?
                expand(model['context'], gateway, token)
              elsif model.key?('contextWindow') && !model['contextWindow'].nil?
                expand(model['contextWindow'], gateway, token)
              end
    max_tokens = expand(model['maxTokens'], gateway, token) if model.key?('maxTokens')
    limit = {}
    limit['context'] = context unless context.nil?
    limit['output'] = max_tokens unless max_tokens.nil?
    entry['limit'] = limit unless limit.empty?
    out[id] = entry
  end
  out
end

def engine_settings_conflict(template_settings, generated_settings)
  return 'template settings is not a mapping' unless template_settings.is_a?(Hash)
  extra = template_settings.keys - %w[baseURL apiKey]
  return "unexpected template settings field #{extra.first}" unless extra.empty?
  if template_settings.key?('baseURL') &&
     !same_endpoint?(template_settings['baseURL'], generated_settings['baseURL'])
    return 'provider endpoint differs'
  end
  if template_settings.key?('apiKey') && template_settings['apiKey'] != generated_settings['apiKey']
    return 'provider auth differs'
  end
  nil
end

def engine_models_conflict(template_models, generated_models)
  return 'template models is not a mapping' unless template_models.is_a?(Hash)
  template_models.each do |id, entry|
    return "unexpected template model #{id}" unless generated_models.key?(id)
    return "template model #{id} is not a mapping" unless entry.is_a?(Hash)
    extra = entry.keys - %w[name limit]
    return "unexpected template model field #{extra.first}" unless extra.empty?
    if entry.key?('name') && !entry['name'].is_a?(String)
      return "template model #{id} name is not a string"
    end
    next unless entry.key?('limit')
    limit = entry['limit']
    return "template model #{id} limit is not a mapping" unless limit.is_a?(Hash)
    extra = limit.keys - %w[context output]
    return "unexpected template model limit field #{extra.first}" unless extra.empty?
    generated_limit = generated_models[id]['limit']
    limit.each do |key, value|
      unless generated_limit.is_a?(Hash) && generated_limit.key?(key)
        return "template model #{id} has no generated limit #{key}"
      end
      if value.is_a?(Hash) || value.is_a?(Array)
        return "unexpected template model limit value #{id}.#{key}"
      end
    end
  end
  nil
end

def engine_stub_conflict(template_provider, generated_provider, model_provider)
  return 'provider is not an engine provider' unless engine_provider?(model_provider)
  return 'template provider is not a mapping' unless template_provider.is_a?(Hash)
  extra = template_provider.keys - %w[name package settings models]
  return "unexpected template provider field #{extra.first}" unless extra.empty?
  if template_provider.key?('name') && !template_provider['name'].is_a?(String)
    return 'template provider name is not a string'
  end
  if template_provider.key?('package') && template_provider['package'] != generated_provider['package']
    return 'provider package differs'
  end
  if template_provider.key?('settings')
    conflict = engine_settings_conflict(template_provider['settings'], generated_provider['settings'])
    return conflict if conflict
  end
  if template_provider.key?('models')
    conflict = engine_models_conflict(template_provider['models'], generated_provider['models'])
    return conflict if conflict
  end
  nil
end

def convert_opencode(models, gateway, token, template)
  providers = models['providers']
  fail!('models.yml has no providers mapping') unless providers.is_a?(Hash)
  out = template.is_a?(Hash) ? template : {}
  template_providers = out.key?('providers') ? out['providers'] : {}
  fail!('opencode template providers is not a mapping') unless template_providers.is_a?(Hash)
  converted = {}
  providers.each do |id, provider|
    fail!('a provider entry is not a mapping') unless provider.is_a?(Hash)
    chat_models = opencode_models(provider, gateway, token)
    next if chat_models.empty? && provider['models'].is_a?(Array) && !provider['models'].empty?
    settings = {}
    settings['baseURL'] = expand(provider['baseUrl'], gateway, token) if provider.key?('baseUrl')
    key = opencode_api_key(provider['apiKey'], gateway, token) if provider.key?('apiKey')
    settings['apiKey'] = key if key
    converted[id] = {
      'name' => id,
      'package' => '@opencode/ai/providers/openai-compatible',
      'settings' => settings,
      'models' => chat_models
    }
  end
  merged = {}
  template_providers.each do |id, native|
    if converted.key?(id)
      conflict = engine_stub_conflict(native, converted[id], providers[id])
      fail!("opencode provider #{id} conflicts with the template: #{conflict}") if conflict
      merged[id] = converted[id]
    else
      merged[id] = native
    end
  end
  converted.each do |id, generated|
    merged[id] = generated unless merged.key?(id)
  end
  out['providers'] = merged
  if out.key?('model')
    warn "config-format: the opencode template model #{out['model']} is replaced by the models.yml default"
  end
  out.delete('model')
  default = models['default']
  model = default if default.is_a?(String) && !default.empty?
  if model.nil?
    first_id, first = converted.first
    first_model = first && first['models'].keys.first
    model = "#{first_id}/#{first_model}" if first_id && first_model
  end
  out['model'] = model if model
  out
end

def load_json(path)
  value = JSON.parse(File.read(path))
  fail!("#{path} is not a json object") unless value.is_a?(Hash)
  value
rescue JSON::ParserError => e
  fail!("cannot read #{path}: #{e.message}")
end

opts = parse_args(ARGV.dup)
root = opts[:root]
gateway = opts[:gateway]
token = opts[:token]
harness = opts[:harness]
models_path = File.join(root, 'models.yml')
config_path = File.join(root, 'config.yml')
discovered = load_discovery(opts[:discovered])
models = File.file?(models_path) ? load_yaml(models_path) : nil
$engine_token_bare = models ? engine_token_provider_count(models) == 1 : false
tokens = models ? resolve_engine_models(models, discovered) : {}
models = resolve_engine_refs(models, tokens) if models

if harness == 'omp'
  install_omp_harness(root)
  File.delete(File.join(root, 'AGENTS.md')) if File.file?(File.join(root, 'AGENTS.md'))
end
resolve_engine_file(config_path, tokens) if harness == 'omp'

if harness == 'opencode'
  template_path = File.join(root, 'harnesses/opencode/opencode.jsonc')
  template = File.file?(template_path) ? resolve_engine_refs(load_json(template_path), tokens) : {}
  out = if models
          convert_opencode(models, gateway, token, expand(template, gateway, token))
        else
          expand(template, gateway, token)
        end
  validate_engine_binding!(out, :opencode)
  File.write(File.join(root, 'opencode.jsonc'), JSON.pretty_generate(out) + "\n")
elsif models && harness == 'omp'
  converted = convert_omp(models, gateway, token)
  validate_engine_binding!(converted, :omp)
  File.write(models_path, YAML.dump(converted))
elsif harness == 'omp' && File.file?(models_path)
  validate_engine_binding!(load_yaml(models_path), :omp)
end

if harness == 'claude'
  FileUtils.rm_rf(File.join(root, 'rules'))
  install_claude_harness(root)
  write_claude_md(root, opts[:claude_inline])
  FileUtils.rm_rf(File.join(root, 'harnesses'))
end
