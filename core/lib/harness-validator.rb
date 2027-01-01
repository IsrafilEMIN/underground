require 'json'
require 'yaml'

module HarnessValidator
  class Invalid < StandardError; end

  class StrictMap < Hash
    def []=(key, value)
      raise Invalid if key?(key)
      super
    end

    def store(key, value)
      raise Invalid if key?(key)
      super
    end
  end

  MAX_BYTES = 1_048_576
  HARNESSES = %w[omp opencode hermes].freeze

  OMP_KEYS = %w[
    advisor autoResume autolearn bash bashInterceptor browser colorBlindMode commands
    compaction composer contextFiles dev disabledExtensions disabledProviders display
    doubleEscapeAction enabledProviders extensions github hideThinkingBlock ida images
    inlineToolDescriptors marketplace mcp memories memory mnemopi model providers
    modelRole modelRoleStorage modelRoles personality plan prewalk python retry
    shellCommandPrefix shellMinimizer shellPath skills spotlight startup statusLine
    steeringTarget stt symbolPreset task terminal theme toolInterceptor ttsr tui
    workspace worktree hooks permissions env logging
  ].freeze
  OMP_MAP_KEYS = %w[
    memory modelRoles retry memories autolearn compaction startup skills commands mcp
    task bash bashInterceptor shellMinimizer python browser mnemopi display github
    images plan prewalk spotlight stt terminal toolInterceptor tui workspace worktree
  ].freeze
  OMP_ARRAY_KEYS = %w[
    extensions disabledExtensions enabledProviders disabledProviders contextFiles
  ].freeze
  OMP_STRING_KEYS = %w[model modelRole].freeze

  OPENCODE_KEYS = %w[
    $schema theme model small_model provider agent default_agent share autoupdate
    disable formatter lsp instructions permission command keybinds keybind plugin mcp
    tools experimental username mode snapshot server debug disabled_providers
    enabled_providers compaction watcher
  ].freeze
  OPENCODE_MAP_KEYS = %w[
    provider agent formatter lsp permission command keybinds keybind mcp tools
    experimental server compaction watcher
  ].freeze
  OPENCODE_ARRAY_KEYS = %w[plugin disabled_providers enabled_providers].freeze
  OPENCODE_STRING_KEYS = %w[
    $schema theme model small_model default_agent share username
  ].freeze
  OPENCODE_BOOLEAN_KEYS = %w[disable snapshot debug].freeze

  HERMES_KEYS = %w[
    _config_version agent telemetry model dashboard providers tools mcp skills memory
    sessions logging platforms plugins extensions terminal server web security llm
    voice stt tts
  ].freeze
  HERMES_MAP_KEYS = %w[
    agent telemetry model dashboard providers tools mcp skills memory sessions logging
    platforms plugins extensions terminal server web security llm voice stt tts
  ].freeze

  def self.invalid!
    raise Invalid
  end

  def self.read_file(path)
    raw = begin
      File.open(path, 'rb') { |file| file.read(MAX_BYTES + 1) }
    rescue SystemCallError
      nil
    end
    invalid! unless raw.is_a?(String) && raw.bytesize <= MAX_BYTES
    raw.force_encoding(Encoding::UTF_8)
    invalid! unless raw.valid_encoding?
    raw
  end

  def self.check_node(node, depth)
    invalid! if depth > 64 || node.nil? || node.alias? || node.tag
    if node.mapping?
      seen = {}
      node.children.each_slice(2) do |key, value|
        invalid! unless key.scalar?
        name = key.value
        invalid! if name == '<<' || seen.key?(name)
        seen[name] = true
        check_node(value, depth + 1)
      end
    elsif node.sequence?
      node.children.each { |child| check_node(child, depth + 1) }
    elsif !node.scalar?
      invalid!
    end
  end

  def self.check_string_keys(value)
    case value
    when Hash
      value.each do |key, child|
        invalid! unless key.is_a?(String)
        check_string_keys(child)
      end
    when Array
      value.each { |child| check_string_keys(child) }
    end
  end

  def self.parse_yaml(raw)
    docs = YAML.parse_stream(raw).children
    invalid! unless docs.length == 1 && docs.first && docs.first.root
    root = docs.first.root
    check_node(root, 0)
    doc = YAML.safe_load(raw, permitted_classes: [], permitted_symbols: [], aliases: false)
    invalid! unless doc.is_a?(Hash)
    check_string_keys(doc)
    doc
  end

  def self.parse_json(raw)
    doc = JSON.parse(raw, object_class: StrictMap, max_nesting: 64, allow_duplicate_key: false)
    invalid! unless doc.is_a?(Hash)
    check_string_keys(doc)
    doc
  end

  def self.validate_omp(doc)
    OMP_MAP_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(Hash)
    end
    OMP_ARRAY_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(Array)
    end
    OMP_STRING_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(String)
    end
    if doc.key?('modelRoles')
      doc['modelRoles'].each_value { |value| invalid! unless value.is_a?(String) }
    end
  end

  def self.validate_opencode(doc)
    OPENCODE_MAP_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(Hash)
    end
    OPENCODE_ARRAY_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(Array)
    end
    OPENCODE_STRING_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(String)
    end
    OPENCODE_BOOLEAN_KEYS.each do |key|
      invalid! if doc.key?(key) && doc[key] != true && doc[key] != false
    end
    if doc.key?('autoupdate') && doc['autoupdate'] != true && doc['autoupdate'] != false &&
       !doc['autoupdate'].is_a?(String)
      invalid!
    end
    if doc.key?('mode') && !doc['mode'].is_a?(String) && !doc['mode'].is_a?(Hash)
      invalid!
    end
    if doc.key?('instructions')
      value = doc['instructions']
      invalid! unless value.is_a?(String) || value.is_a?(Array)
    end
  end

  def self.validate_hermes(doc)
    if doc.key?('_config_version')
      invalid! unless doc['_config_version'].is_a?(Integer)
    end
    HERMES_MAP_KEYS.each do |key|
      invalid! if doc.key?(key) && !doc[key].is_a?(Hash)
    end
    if doc['agent'].is_a?(Hash) && doc['agent'].key?('max_turns')
      turns = doc['agent']['max_turns']
      invalid! unless turns.is_a?(Integer) && turns > 0
    end
    if doc['model'].is_a?(Hash) && doc['model'].key?('default')
      invalid! unless doc['model']['default'].is_a?(String)
    end
  end

  def self.validate(harness, path)
    invalid! unless HARNESSES.include?(harness)
    raw = read_file(path)
    extension = File.extname(path).downcase
    json = if harness == 'opencode'
             extension != '.yaml' && extension != '.yml'
           else
             extension == '.json'
           end
    doc = json ? parse_json(raw) : parse_yaml(raw)
    allowed = case harness
              when 'omp' then OMP_KEYS
              when 'opencode' then OPENCODE_KEYS
              else HERMES_KEYS
              end
    doc.each_key do |key|
      invalid! unless key.is_a?(String) && allowed.include?(key)
    end
    case harness
    when 'omp' then validate_omp(doc)
    when 'opencode' then validate_opencode(doc)
    when 'hermes' then validate_hermes(doc)
    end
    true
  end
end

exit 1 if Process.euid == 0 || ARGV.length != 2
result = begin
  HarnessValidator.validate(ARGV[0], ARGV[1])
rescue Exception
  false
end
exit(result ? 0 : 1)
