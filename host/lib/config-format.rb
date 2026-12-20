#!/usr/bin/env ruby
require 'fileutils'
require 'json'
require 'yaml'
require_relative 'engine-binding'

HARNESSES = %w[omp].freeze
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
  opts = { root: nil, gateway: '', token: '', harness: nil, discovered: nil }
  until argv.empty?
    arg = argv.shift
    case arg
    when '--root' then opts[:root] = argv.shift
    when '--gateway' then opts[:gateway] = argv.shift
    when '--token' then opts[:token] = argv.shift
    when '--harness' then opts[:harness] = argv.shift
    when '--discovered' then opts[:discovered] = argv.shift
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

opts = parse_args(ARGV.dup)
root = opts[:root]
gateway = opts[:gateway]
token = opts[:token]
models_path = File.join(root, 'models.yml')
config_path = File.join(root, 'config.yml')
discovered = load_discovery(opts[:discovered])
models = File.file?(models_path) ? load_yaml(models_path) : nil
$engine_token_bare = models ? engine_token_provider_count(models) == 1 : false
tokens = models ? resolve_engine_models(models, discovered) : {}
models = resolve_engine_refs(models, tokens) if models

install_omp_harness(root)
File.delete(File.join(root, 'AGENTS.md')) if File.file?(File.join(root, 'AGENTS.md'))
resolve_engine_file(config_path, tokens)

if models
  converted = convert_omp(models, gateway, token)
  validate_engine_binding!(converted, :omp)
  File.write(models_path, YAML.dump(converted))
elsif File.file?(models_path)
  validate_engine_binding!(load_yaml(models_path), :omp)
end
