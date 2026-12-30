require 'json'
require 'yaml'
require_relative 'files' unless defined?(UG::Files)

module UG
  module Schema
    class Invalid < StandardError
      attr_reader :reason, :path, :role

      def initialize(reason, path = [], role = nil)
        @reason = reason
        @path = path
        @role = role
        super(reason.to_s)
      end
    end

    MAX_BYTES = 1_048_576
    FORMATS = %w[yaml json].freeze
    TYPES = %w[string map array boolean integer any].freeze

    module_function

    def invalid!(reason, path = [], role = nil)
      raise Invalid.new(reason, path, role)
    end

    def read_config(path)
      raw = Files.read(path, MAX_BYTES)
      invalid!(:unreadable) unless raw.is_a?(String)
      raw.force_encoding(Encoding::UTF_8)
      invalid!(:encoding) unless raw.valid_encoding?
      raw
    end

    def check_node(node, depth)
      invalid!(:depth) if depth > 64
      invalid!(:node) if node.nil? || node.alias? || node.tag
      if node.mapping?
        seen = {}
        node.children.each_slice(2) do |key, value|
          invalid!(:key) unless key.scalar?
          name = key.value
          invalid!(:duplicate) if name == '<<' || seen.key?(name)
          seen[name] = true
          check_node(value, depth + 1)
        end
      elsif node.sequence?
        node.children.each { |child| check_node(child, depth + 1) }
      elsif !node.scalar?
        invalid!(:node)
      end
    end

    def check_string_keys(value)
      case value
      when Hash
        value.each do |key, child|
          invalid!(:key) unless key.is_a?(String)
          check_string_keys(child)
        end
      when Array
        value.each { |child| check_string_keys(child) }
      end
    end

    def check_json_depth(value, depth)
      invalid!(:depth) if depth > 64
      case value
      when Hash
        value.each_value { |child| check_json_depth(child, depth + 1) }
      when Array
        value.each { |child| check_json_depth(child, depth + 1) }
      end
    end

    def parse_yaml(raw)
      docs = YAML.parse_stream(raw).children
      invalid!(:document) unless docs.length == 1 && docs.first && docs.first.root
      check_node(docs.first.root, 0)
      doc = YAML.safe_load(raw, permitted_classes: [], permitted_symbols: [], aliases: false)
      invalid!(:root) unless doc.is_a?(Hash)
      check_string_keys(doc)
      doc
    rescue Psych::Exception, ArgumentError
      invalid!(:syntax)
    end

    def parse_json(raw)
      doc = Files.strict_json(raw)
      invalid!(:root) unless doc.is_a?(Hash)
      check_json_depth(doc, 0)
      check_string_keys(doc)
      doc
    rescue JSON::ParserError, EncodingError
      invalid!(:syntax)
    end

    def parse_strict(format, raw)
      format == 'json' ? parse_json(raw) : parse_yaml(raw)
    end

    def type_ok?(value, type)
      case type.to_s
      when 'any' then true
      when 'string' then value.is_a?(String)
      when 'map' then value.is_a?(Hash)
      when 'array' then value.is_a?(Array)
      when 'boolean' then value == true || value == false
      when 'integer' then value.is_a?(Integer)
      else false
      end
    end

    def types_ok?(type)
      if type.is_a?(Array)
        !type.empty? && type.all? { |one| one.is_a?(String) && TYPES.include?(one) }
      else
        type.is_a?(String) && TYPES.include?(type)
      end
    end

    def schema_ok?(schema)
      schema.is_a?(Hash) && schema.keys.sort == %w[format keys] &&
        schema['format'].is_a?(String) && FORMATS.include?(schema['format']) &&
        schema['keys'].is_a?(Hash) &&
        schema['keys'].all? { |key, type| key.is_a?(String) && !key.empty? && types_ok?(type) }
    end

    def validate_config(schema, path)
      invalid!(:schema) unless schema_ok?(schema)
      raw = read_config(path)
      doc = parse_strict(schema['format'], raw)
      keys = schema['keys']
      doc.each do |key, value|
        invalid!(:unknown, [key]) unless keys.key?(key)
        types = keys[key]
        ok = types.is_a?(Array) ? types.any? { |one| type_ok?(value, one) } : type_ok?(value, types)
        invalid!(:type, [key]) unless ok
      end
      true
    end

    def check(doc, table, allow_extra: false, path: [])
      invalid!(:type, path, :root) unless doc.is_a?(Hash)
      doc.each_key do |field|
        invalid!(:unknown, path + [field], :field) unless allow_extra || table.key?(field)
      end
      table.each do |field, spec|
        unless doc.key?(field)
          invalid!(:missing, path + [field], :field) if spec[:required]
          next
        end
        validate(doc[field], spec, path + [field], :field, doc)
      end
      doc
    end

    def valid?(doc, table, allow_extra: false)
      check(doc, table, allow_extra: allow_extra)
      true
    rescue Invalid
      false
    end

    def validate(value, spec, path, role, _parent = nil)
      invalid!(:type, path, role) if value.nil? && !spec[:allow_nil]
      return if value.nil?
      if spec.key?(:value)
        allowed = spec[:value].is_a?(Array) ? spec[:value] : [spec[:value]]
        invalid!(:value, path, role) unless allowed.include?(value)
      end
      types = Array(spec[:type]).map(&:to_s)
      invalid!(:type, path, role) unless types.any? { |type| type_ok?(value, type) }
      if spec[:pattern]
        pattern = spec[:pattern]
        ok = if pattern.is_a?(Regexp)
               pattern.match?(value.to_s)
             elsif pattern.arity == 2
               pattern.call(value, _parent)
             else
               pattern.call(value)
             end
        invalid!(:pattern, path, role) unless ok
      end
      if spec[:max] && value.respond_to?(:length) && value.length > spec[:max]
        invalid!(:max, path, role)
      end
      if spec[:min] && value.respond_to?(:length) && value.length < spec[:min]
        invalid!(:min, path, role)
      end
      if value.is_a?(Hash)
        check(value, spec[:fields], allow_extra: spec[:extra] == true, path: path) if spec[:fields]
        validate_map(value, spec, path)
      elsif value.is_a?(Array)
        validate_array(value, spec, path)
      end
    end

    def validate_map(value, spec, path)
      values_spec = spec[:values]
      key_spec = spec[:key]
      if values_spec || key_spec
        value.each do |key, child|
          validate(key, key_spec, path + [key], :key) if key_spec
          validate(child, values_spec, path + [key], :value) if values_spec
        end
      end
      invalid!(:duplicate, path, :key) if spec[:unique] && value.length != value.keys.uniq.length
      if spec[:unique_fold]
        folds = value.keys.map { |key| Files.fold(key.to_s) }
        invalid!(:duplicate, path, :key) if folds.uniq.length != folds.length
      end
      return unless spec[:no_nested]
      folded = value.keys.map { |key| Files.fold(key.to_s) }.sort
      seen = {}
      folded.each do |key|
        parts = key.split('/')
        (1...parts.length).each do |index|
          invalid!(:duplicate, path, :key) if seen[parts[0...index].join('/')]
        end
        seen[key] = true
      end
    end

    def validate_array(value, spec, path)
      item_spec = spec[:of]
      if item_spec
        value.each_with_index { |item, index| validate(item, item_spec, path + [index], :item) }
      end
      invalid!(:duplicate, path, :item) if spec[:unique] && value.uniq.length != value.length
      if spec[:unique_fold]
        folds = value.map { |item| Files.fold(item.to_s) }
        invalid!(:duplicate, path, :item) if folds.uniq.length != folds.length
      end
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  exit 1 if Process.euid == 0 || ARGV.length != 2
  result = begin
    UG::Schema.validate_config(JSON.parse(ARGV[0]), ARGV[1])
  rescue Exception
    false
  end
  exit(result ? 0 : 1)
end
