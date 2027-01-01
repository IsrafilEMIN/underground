require 'json'
require 'yaml'
require_relative 'files' unless defined?(UG::Files)

module UG
  module Schema
    class Invalid < StandardError
      attr_reader :reason, :path, :role

      def initialize(reason, path = [], role = nil)
        super(reason.to_s)
        @reason, @path, @role = reason, path, role
      end
    end

    HOST_FIELDS = %w[account source branch every git_auth alert secrets secret_grants
                     validators security_rules unsandboxed_services key_dir log_days proxy_port sync_at_boot].freeze
    ACCOUNT_FIELDS = %w[name owner folder login_keys].freeze
    DEFAULT_FOLDER = '/opt/underground'.freeze

    module_function

    def invalid!(reason, path = [], role = nil)
      raise Invalid.new(reason, path, role)
    end

    def read_config(path)
      raw = Files.read(path, 1_048_576) || invalid!(:unreadable)
      raw.force_encoding(Encoding::UTF_8).valid_encoding? ? raw : invalid!(:encoding)
    end

    def check_node(node, depth)
      invalid!(:depth) if depth > 48
      invalid!(:node) if node.nil? || node.alias? || node.tag
      if node.mapping?
        seen = {}
        node.children.each_slice(2) do |key, value|
          invalid!(:key) unless key.scalar? && !key.tag
          name = key.value
          invalid!(:duplicate) if name == '<<' || seen.key?(name)
          seen[name] = true
          check_node(value, depth + 1)
        end
      elsif node.sequence? then node.children.each { |child| check_node(child, depth + 1) }
      elsif !node.scalar? then invalid!(:node)
      end
    end

    def load_yaml(raw)
      invalid!(:document) unless (docs = YAML.parse_stream(raw).children).length == 1 && docs.first.root
      check_node(docs.first.root, 0)
      YAML.safe_load(raw)
    rescue Psych::Exception, ArgumentError
      invalid!(:syntax)
    end

    def parse_yaml(raw)
      doc = load_yaml(raw)
      doc.is_a?(Hash) ? check_keys(doc) && doc : invalid!(:root)
    end

    def check_keys(value)
      invalid!(:key) if value.is_a?(Hash) && value.keys.any? { |key| !key.is_a?(String) }
      (value.is_a?(Hash) ? value.values : value.is_a?(Array) ? value : []).each { |child| check_keys(child) }
    end

    def parse_json(raw)
      doc = Files.strict_json(raw, max_nesting: 64)
      doc.is_a?(Hash) ? doc : invalid!(:root)
    rescue JSON::ParserError, EncodingError
      invalid!(:syntax)
    end

    def parse_strict(format, raw)
      format == 'json' ? parse_json(raw) : parse_yaml(raw)
    end

    def type_ok?(value, type)
      case type.to_s
      when 'map' then value.is_a?(Hash)
      when 'boolean' then value == true || value == false
      when 'any' then true
      else !!(klass = { 'string' => String, 'array' => Array, 'integer' => Integer }[type.to_s]) && value.is_a?(klass)
      end
    end

    def schema_ok?(schema)
      schema.is_a?(Hash) && schema.keys.sort == %w[format keys] && %w[yaml json].include?(schema['format']) &&
        (keys = schema['keys']).is_a?(Hash) && keys.length <= 1000 && keys.all? do |key, type|
          types = type.is_a?(Array) ? type : [type]
          key.is_a?(String) && key.length <= 200 && !key.strip.empty? && key !~ /[\p{Cc}\p{Cf}]/u && !types.empty? &&
            types.all? { |one| one.is_a?(String) && %w[string map array boolean integer any].include?(one) }
        end
    end

    def validate_config(schema, path)
      doc = schema_ok?(schema) ? parse_strict(schema['format'], read_config(path)) : invalid!(:schema)
      doc.each do |key, value|
        invalid!(:unknown, [key]) unless schema['keys'].key?(key)
        invalid!(:type, [key]) unless Array(schema['keys'][key]).any? { |t| type_ok?(value, t) }
      end
      true
    end

    def check(doc, table, allow_extra: false, path: [])
      invalid!(:type, path, :root) unless doc.is_a?(Hash)
      doc.each_key { |field| invalid!(:unknown, path + [field], :field) unless allow_extra || table.key?(field) }
      table.each do |field, spec|
        next validate(doc[field], spec, path + [field], :field, doc) if doc.key?(field)
        invalid!(:missing, path + [field], :field) if spec[:required]
      end
      doc
    end

    def valid?(doc, table, allow_extra: false)
      check(doc, table, allow_extra: allow_extra) && true
    rescue Invalid
      false
    end

    def validate_map(value, spec, path)
      check(value, spec[:fields], allow_extra: spec[:extra] == true, path: path) if spec[:fields]
      value.each do |key, child|
        validate(key, spec[:key], path + [key], :key) if spec[:key]
        validate(child, spec[:values], path + [key], :value) if spec[:values]
      end if spec[:values] || spec[:key]
      invalid!(:duplicate, path, :key) if (spec[:unique_fold] || spec[:no_nested]) &&
        Files.key_conflict?(value.each_key, unique: spec[:unique_fold], nested: spec[:no_nested])
    end

    def validate(value, spec, path, role, parent = nil)
      invalid!(:type, path, role) if value.nil? && !spec[:allow_nil]
      return if value.nil?
      invalid!(:value, path, role) if spec.key?(:value) && !Array(spec[:value]).include?(value)
      invalid!(:type, path, role) unless Array(spec[:type]).any? { |type| type_ok?(value, type) }
      if (pattern = spec[:pattern])
        ok = pattern.is_a?(Regexp) ? pattern.match?(value.to_s) :
          pattern.arity == 2 ? pattern.call(value, parent) : pattern.call(value)
        invalid!(:pattern, path, role) unless ok
      end
      if value.respond_to?(:length)
        invalid!(:max, path, role) if spec[:max] && value.length > spec[:max]
        invalid!(:min, path, role) if spec[:min] && value.length < spec[:min]
      end
      if value.is_a?(Hash)
        validate_map(value, spec, path)
      elsif value.is_a?(Array)
        value.each_with_index { |item, index| validate(item, spec[:of], path + [index], :item) if spec[:of] }
        invalid!(:duplicate, path, :item) if spec[:unique] && value.uniq.length != value.length
        folds = value.map { |item| Files.fold(item.to_s) } if spec[:unique_fold]
        invalid!(:duplicate, path, :item) if folds && folds.uniq.length != folds.length
      end
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  exit 1 if Process.euid == 0 || ARGV.length != 2
  result = begin
    UG::Schema.validate_config(UG::Files.strict_json(ARGV[0]), ARGV[1])
  rescue JSON::ParserError, UG::Schema::Invalid, ArgumentError
    false
  end
  exit(result ? 0 : 1)
end
