require 'json'
require 'yaml'

module StrictConfig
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
  FORMATS = %w[yaml json].freeze
  TYPES = %w[string map array boolean integer any].freeze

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

  def self.type_ok?(value, type)
    return type.any? { |one| type_ok?(value, one) } if type.is_a?(Array)
    case type
    when 'any' then true
    when 'string' then value.is_a?(String)
    when 'map' then value.is_a?(Hash)
    when 'array' then value.is_a?(Array)
    when 'boolean' then value == true || value == false
    when 'integer' then value.is_a?(Integer)
    else false
    end
  end

  def self.types_ok?(type)
    if type.is_a?(String)
      TYPES.include?(type)
    else
      type.is_a?(Array) && !type.empty? && type.all? { |one| one.is_a?(String) && TYPES.include?(one) }
    end
  end

  def self.schema_ok?(schema)
    schema.is_a?(Hash) && schema.keys.sort == %w[format keys] &&
      schema['format'].is_a?(String) && FORMATS.include?(schema['format']) &&
      schema['keys'].is_a?(Hash) &&
      schema['keys'].all? { |key, type| key.is_a?(String) && !key.empty? && types_ok?(type) }
  end

  def self.validate(schema, path)
    invalid! unless schema_ok?(schema)
    raw = read_file(path)
    doc = schema['format'] == 'json' ? parse_json(raw) : parse_yaml(raw)
    keys = schema['keys']
    doc.each do |key, value|
      invalid! unless keys.key?(key)
      invalid! unless type_ok?(value, keys[key])
    end
    true
  end
end

exit 1 if Process.euid == 0 || ARGV.length != 2
result = begin
  StrictConfig.validate(JSON.parse(ARGV[0]), ARGV[1])
rescue Exception
  false
end
exit(result ? 0 : 1)
