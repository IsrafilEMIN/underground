#!/usr/bin/env ruby
require 'fileutils'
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

HARNESSES = %w[omp pi opencode claude hermes].freeze
ENGINE_KEY = 'STRATA_API_KEY'.freeze
ENGINE_TOKEN = '@ENGINE_MODEL@'.freeze
DEFAULT_MAX_TOKENS = 32_768

def fail!(message)
  warn "config-format: #{message}"
  exit 1
end

def plain_directory?(path)
  File.lstat(path).directory?
rescue SystemCallError
  false
end

def plain_file?(path)
  File.lstat(path).file?
rescue SystemCallError
  false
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
  opts = { root: nil, gateway: '', token: '', harness: 'pi', discovered: nil, claude_inline: false }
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

def resolve_engine_models(models, discovered)
  tokens = {}
  providers = models['providers']
  return tokens unless providers.is_a?(Hash)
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
      context = positive_integer(entry['context'])
      template['context'] = context if context
      input = discovery_input(entry)
      template['input'] = input if input
      wanted = positive_integer(template['maxTokens']) || DEFAULT_MAX_TOKENS
      cap = positive_integer(entry['maxOutput'])
      template['maxTokens'] = cap ? [wanted, cap].min : wanted
    elsif template['fallback'].is_a?(String) && !template['fallback'].empty?
      resolved = template['fallback']
      template['maxTokens'] = positive_integer(template['maxTokens']) || DEFAULT_MAX_TOKENS
    end
    next unless resolved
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
    text = text.gsub("#{provider}/#{ENGINE_TOKEN}", "#{provider}/#{id}")
  end
  tokens.size == 1 ? text.gsub(ENGINE_TOKEN, tokens.values.first) : text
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
  out['contextWindow'] = expand(model['context'], gateway, token) if model.key?('context')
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
    entry = { 'name' => (model['name'] || id).to_s }
    context = expand(model['context'], gateway, token) if model.key?('context')
    entry['limit'] = { 'context' => context } unless context.nil?
    out[id] = entry
  end
  out
end

def convert_opencode(models, gateway, token, template)
  providers = models['providers']
  fail!('models.yml has no providers mapping') unless providers.is_a?(Hash)
  out = template.is_a?(Hash) ? template : {}
  converted = {}
  providers.each do |id, provider|
    fail!('a provider entry is not a mapping') unless provider.is_a?(Hash)
    settings = {}
    settings['baseURL'] = expand(provider['baseUrl'], gateway, token) if provider.key?('baseUrl')
    key = opencode_api_key(provider['apiKey'], gateway, token) if provider.key?('apiKey')
    settings['apiKey'] = key if key
    converted[id] = {
      'name' => id,
      'package' => '@opencode/ai/providers/openai-compatible',
      'settings' => settings,
      'models' => opencode_models(provider, gateway, token)
    }
  end
  out['providers'] = converted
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

def model_ref(value, roles, seen, hermes: false)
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
  pattern = if hermes
              /\A(.+)[:#](off|none|minimal|low|medium|high|xhigh|max|ultra)\z/
            else
              /\A(.+):(off|minimal|low|medium|high|xhigh|max)\z/
            end
  if rest =~ pattern
    model = Regexp.last_match(1)
    level = Regexp.last_match(2)
  end
  [provider, model, level]
end

def render_hermes(doc, text, models)
  return text unless models.is_a?(Hash) && models.key?('default') && !models['default'].nil?
  default = models['default']
  ref = model_ref(default, {}, [], hermes: true)
  fail!("unsupported Hermes model #{default.inspect}: expected claude-agent/model#effort") unless ref
  provider, model, effort = ref
  unless provider == 'claude-agent' && !model.empty? && model !~ /[[:space:]#:]/ && default !~ /@[A-Z_]+@/
    fail!("unsupported Hermes model #{default.inspect}: only claude-agent/model#effort is supported")
  end
  effort = { 'off' => 'none', 'none' => 'none', 'minimal' => 'low', 'ultra' => 'max' }.fetch(effort, effort)
  agent = doc['agent']
  fail!('cannot render Hermes config: agent is not a mapping') if !agent.nil? && !agent.is_a?(Hash)
  model_cfg = doc['model'].is_a?(Hash) ? doc['model'].dup : {}
  model_cfg.delete('model')
  model_cfg['default'] = model
  model_cfg['provider'] = provider
  out = doc.dup
  out['model'] = model_cfg
  agent = (agent || {}).dup
  if effort
    agent['reasoning_effort'] = effort
  else
    agent.delete('reasoning_effort')
  end
  agent.empty? ? out.delete('agent') : out['agent'] = agent
  YAML.dump(out)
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
  known = %w[modelRoles hideThinkingBlock doubleEscapeAction shellPath shellCommandPrefix terminal skills]
  dropped = config.keys - known
  warn "config-format: pi settings drop config.yml keys: #{dropped.sort.join(', ')}" unless dropped.empty?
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
overlay_path = File.join(root, 'pi-settings.json')
discovered = load_discovery(opts[:discovered])
models = File.file?(models_path) ? load_yaml(models_path) : nil
tokens = models ? resolve_engine_models(models, discovered) : {}
models = resolve_engine_refs(models, tokens) if models

if harness == 'omp'
  install_omp_harness(root)
  File.delete(File.join(root, 'AGENTS.md')) if File.file?(File.join(root, 'AGENTS.md'))
end
resolve_engine_file(config_path, tokens) if %w[omp pi].include?(harness)

if harness == 'opencode'
  template_path = File.join(root, 'harnesses/opencode/opencode.jsonc')
  template = File.file?(template_path) ? resolve_engine_refs(load_json(template_path), tokens) : {}
  out = if models
          convert_opencode(models, gateway, token, expand(template, gateway, token))
        else
          expand(template, gateway, token)
        end
  File.write(File.join(root, 'opencode.jsonc'), JSON.pretty_generate(out) + "\n")
elsif harness == 'hermes'
  harness_dir = File.join(root, 'harnesses')
  hermes_dir = File.join(harness_dir, 'hermes')
  template_path = File.join(hermes_dir, 'config.yaml')
  fail!("refused #{root}: not a plain folder") unless plain_directory?(root)
  if File.symlink?(harness_dir) || (File.exist?(harness_dir) && !plain_directory?(harness_dir))
    fail!("refused #{harness_dir}: not a plain folder")
  end
  if File.symlink?(hermes_dir) || (File.exist?(hermes_dir) && !plain_directory?(hermes_dir))
    fail!("refused #{hermes_dir}: not a plain folder")
  end
  fail!("missing #{template_path}") unless File.exist?(template_path) || File.symlink?(template_path)
  fail!("refused #{template_path}: symlink") if File.symlink?(template_path)
  fail!("refused #{template_path}: not a regular file") unless plain_file?(template_path)
  text = File.read(template_path)
  begin
    doc = YAML.safe_load(text, [], [], false)
  rescue Psych::Exception
    fail!("cannot read #{template_path}")
  end
  fail!("#{template_path} is not a mapping") unless doc.is_a?(Hash)
  dashboard = doc['dashboard']
  fail!("#{template_path} is not a mapping") if !dashboard.nil? && !dashboard.is_a?(Hash)
  if dashboard.is_a?(Hash) && dashboard.key?('basic_auth')
    fail!("#{template_path} must not set dashboard.basic_auth; it is local to ~/.hermes/config.yaml")
  end
  text = render_hermes(doc, text, models)
  output_path = File.join(root, 'config.yaml')
  fail!("refused #{output_path}: symlink") if File.symlink?(output_path)
  begin
    File.open(output_path, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
      file.write(text)
    end
  rescue Errno::EEXIST
    fail!("refused #{output_path}: already exists")
  rescue SystemCallError, IOError
    fail!("cannot write #{output_path}")
  end
elsif models
  case harness
  when 'omp'
    File.write(models_path, YAML.dump(convert_omp(models, gateway, token)))
  when 'pi'
    out = convert_models(models, gateway, token)
    File.write(File.join(root, 'models.json'), JSON.pretty_generate(out) + "\n")
    File.delete(models_path)
  end
end

if harness == 'claude'
  FileUtils.rm_rf(File.join(root, 'rules'))
  install_claude_harness(root)
  write_claude_md(root, opts[:claude_inline])
  FileUtils.rm_rf(File.join(root, 'harnesses'))
end

if harness == 'pi'
  settings = nil
  settings = convert_settings(load_yaml(config_path), {}) if File.file?(config_path)
  if File.file?(overlay_path)
    resolve_engine_file(overlay_path, tokens)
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
end
