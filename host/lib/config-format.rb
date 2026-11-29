#!/usr/bin/env ruby
require 'json'
require 'yaml'

VALID_COMPAT = %w[
  supportsStore supportsDeveloperRole supportsReasoningEffort supportsUsageInStreaming
  supportsFinishReason maxTokensField requiresToolResultName requiresAssistantAfterToolResult
  requiresNonNullAssistantContent requiresToolsWithToolHistory requiresThinkingAsText
  requiresReasoningContentOnAssistantMessages thinkingFormat chatTemplateKwargs chatTemplateArgs
  openRouterRouting vercelGatewayRouting zaiToolStream thinkingTokenBudgetField
  supportsThinkingTokenBudget supportsOpenAIGrammarTools supportsMidConvoSystemMessages
  supportsMidConvoToolAdditions supportsStrictMode cacheControlFormat sendSessionAffinityHeaders
  sessionAffinityFormat promptCacheKeyMode supportsLongCacheRetention vllmPriority
  supportsAdditionalTools supportsToolSearch supportsExplicitPromptCacheMode supportsMidConvoEffort
  supportsMaxOutputTokens supportsEagerToolInputStreaming supportsCacheControlOnTools
  supportsTemperature forceAdaptiveThinking allowEmptySignature supportsStrictTools
  supportsMidConvoToolChanges supportsMessageThreads allowedFallbackModels supportsReasoningReplay
  imageInput sendImageOptInHeader
].freeze

def fail!(message)
  warn "config-format: #{message}"
  exit 1
end

def parse_args(argv)
  opts = { root: nil, gateway: '', token: '' }
  until argv.empty?
    arg = argv.shift
    case arg
    when '--root' then opts[:root] = argv.shift
    when '--gateway' then opts[:gateway] = argv.shift
    when '--token' then opts[:token] = argv.shift
    else fail!("unknown argument #{arg}")
    end
  end
  fail!('missing --root') unless opts[:root]
  fail!("no such folder #{opts[:root]}") unless File.directory?(opts[:root])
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
    text = value.gsub('@GATEWAY@', gateway.to_s)
    text = text.gsub('@GATEWAY_TOKEN@', token.to_s.empty? ? '' : "$#{token}")
    left = text[/@[A-Z_]+@/]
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

def api_key(value, gateway, token)
  text = expand(value, gateway, token)
  return nil if text.nil?
  return nil if text.is_a?(String) && text.empty?
  return text unless text.is_a?(String)
  return text if text.start_with?('$', '!')
  return "$#{text}" if text =~ /\A[A-Z_][A-Z0-9_]*\z/
  text
end

def filtered_compat(value)
  return nil unless value.is_a?(Hash)
  out = value.select { |key, _| VALID_COMPAT.include?(key) }
  out.empty? ? nil : out
end

def thinking_map(thinking)
  efforts = Array(thinking['efforts']).map(&:to_s)
  map = {}
  map['off'] = 'off' if efforts.include?('off')
  %w[minimal low medium high xhigh max].each do |level|
    map[level] = efforts.include?(level) ? level : nil
  end
  map
end

def convert_model(model, gateway, token)
  fail!('a model entry is not a mapping') unless model.is_a?(Hash)
  out = {}
  out['id'] = model['id'] if model.key?('id')
  out['name'] = model['name'] if model.key?('name')
  out['api'] = model['api'] if model.key?('api')
  out['baseUrl'] = expand(model['baseUrl'], gateway, token) if model.key?('baseUrl')
  out['reasoning'] = model['reasoning'] if model.key?('reasoning')
  if model['thinking'].is_a?(Hash)
    out['reasoning'] = true
    map = thinking_map(model['thinking'])
    out['thinkingLevelMap'] = map unless map.empty?
  end
  %w[input inputLimits cost promptCache contextWindow maxTokens samplingParams
     samplingParamsByThinkingLevel headers].each do |key|
    out[key] = expand(model[key], gateway, token) if model.key?(key)
  end
  compat = filtered_compat(model['compat'])
  out['compat'] = compat if compat
  out
end

def convert_provider(provider, gateway, token)
  fail!('a provider entry is not a mapping') unless provider.is_a?(Hash)
  out = {}
  out['name'] = provider['name'] if provider.key?('name')
  base = expand(provider['baseUrl'], gateway, token) if provider.key?('baseUrl')
  out['baseUrl'] = base if base
  key = api_key(provider['apiKey'], gateway, token) if provider.key?('apiKey')
  out['apiKey'] = key if key
  out['api'] = provider['api'] if provider.key?('api')
  out['authHeader'] = provider['authHeader'] if provider.key?('authHeader')
  out['authHeader'] = true if key && !key.empty?
  out['headers'] = expand(provider['headers'], gateway, token) if provider.key?('headers')
  compat = filtered_compat(provider['compat'])
  out['compat'] = compat if compat
  models = provider['models']
  out['models'] = models.map { |model| convert_model(model, gateway, token) } if models.is_a?(Array)
  out['modelOverrides'] = expand(provider['modelOverrides'], gateway, token) if provider.key?('modelOverrides')
  out
end

def convert_models(models, gateway, token)
  providers = models['providers']
  fail!('models.yml has no providers mapping') unless providers.is_a?(Hash)
  out = { 'providers' => {} }
  providers.each do |id, provider|
    out['providers'][id] = convert_provider(provider, gateway, token)
  end
  out
end

def model_ref(value, roles, seen)
  return nil unless value.is_a?(String) && !value.empty?
  if value.start_with?('@')
    role = value[1..-1]
    return nil if role.empty? || seen.include?(role)
    return model_ref(roles[role], roles, seen + [role])
  end
  provider, rest = value.split('/', 2)
  return nil if provider.nil? || provider.empty? || rest.nil? || rest.empty?
  model = rest
  level = nil
  if rest =~ /\A(.+):(off|minimal|low|medium|high|xhigh|max)\z/
    model = Regexp.last_match(1)
    level = Regexp.last_match(2)
  end
  [provider, model, level]
end

def deep_merge(base, overlay)
  return overlay unless base.is_a?(Hash) && overlay.is_a?(Hash)
  out = base.dup
  overlay.each do |key, value|
    out[key] = out.key?(key) ? deep_merge(out[key], value) : value
  end
  out
end

def convert_settings(config, overlay)
  out = {}
  roles = config['modelRoles'].is_a?(Hash) ? config['modelRoles'] : {}
  ref = model_ref(roles['default'], roles, [])
  if ref
    out['defaultProvider'] = ref[0]
    out['defaultModel'] = ref[1]
    out['defaultThinkingLevel'] = ref[2] if ref[2]
  end
  %w[hideThinkingBlock doubleEscapeAction shellPath shellCommandPrefix].each do |key|
    out[key] = config[key] if config.key?(key) && !config[key].nil?
  end
  terminal = config['terminal']
  if terminal.is_a?(Hash) && terminal.key?('showProgress')
    out['terminal'] = { 'showTerminalProgress' => terminal['showProgress'] }
  end
  skills = config['skills']
  out['enableSkillCommands'] = skills['enabled'] if skills.is_a?(Hash) && skills.key?('enabled')
  deep_merge(out, overlay)
end

opts = parse_args(ARGV.dup)
root = opts[:root]
gateway = opts[:gateway]
token = opts[:token]
models_path = File.join(root, 'models.yml')
config_path = File.join(root, 'config.yml')
overlay_path = File.join(root, 'pi-settings.json')

if File.file?(models_path)
  out = convert_models(load_yaml(models_path), gateway, token)
  File.write(File.join(root, 'models.json'), JSON.pretty_generate(out) + "\n")
  File.delete(models_path)
end

settings = nil
settings = convert_settings(load_yaml(config_path), {}) if File.file?(config_path)
if File.file?(overlay_path)
  overlay = JSON.parse(File.read(overlay_path))
  fail!("#{overlay_path} is not a json object") unless overlay.is_a?(Hash)
  settings = deep_merge(settings || {}, overlay)
  File.delete(overlay_path)
end
if settings
  File.write(File.join(root, 'settings.json'), JSON.pretty_generate(settings) + "\n")
  File.delete(config_path) if File.file?(config_path)
end

%w[RULES.md WATCHDOG.md].each do |name|
  path = File.join(root, name)
  File.delete(path) if File.file?(path)
end
