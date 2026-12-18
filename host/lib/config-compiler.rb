#!/usr/bin/env ruby
require 'digest'
require 'json'
require 'yaml'
require_relative 'model-defaults'
require_relative 'opencode-adapter'
require_relative 'client-adapters'
require_relative 'engine-binding'

class ConfigCompiler
  class Error < StandardError; end
  class DuplicateKey < StandardError; end

  class StrictHash < Hash
    def []=(key, value)
      raise DuplicateKey, "duplicate key #{key.inspect}" if key?(key)
      super
    end

    def store(key, value)
      self[key] = value
    end
  end

  class Result < Hash
    attr_reader :notices

    def initialize(files, notices, native = false)
      super()
      files.each { |key, value| self[key] = value }
      @notices = notices
      @native = native ? true : false
    end

    def native?
      @native
    end
  end

  INSTRUCTIONS = %w[AGENTS.md RULES.md WATCHDOG.md].freeze
  CLAUDE_DIRS = %w[skills agents commands].freeze
  OPENCODE_DIRS = %w[skills agents commands plugins].freeze
  MANAGED = %w[.omp/agent .config/opencode .claude .agents].freeze
  MODEL_LIMIT_TARGETS = %w[.omp/agent/models.yml .config/opencode/opencode.jsonc].freeze
  ENGINE_MODEL_TOKEN = '@ENGINE_MODEL@'.freeze

  attr_accessor :placed

  def initialize(root, engine = nil, ug_root = nil, placed = nil, **opts)
    placed = opts[:placed] if opts.key?(:placed)
    @root_arg = root
    @engine_arg = engine
    @ug_root_arg = ug_root
    @placed_arg = placed
    @placed = placed
  end

  def compile
    @root = validate_dir(@root_arg, 'root')
    ug_root = resolve_ug_root(@ug_root_arg)
    engine = load_external_hash(@engine_arg, 'engine discovery')

    models = load_yaml(@root, 'models.yml', true)
    return compile_native(ug_root, engine, models) if native_models?(models)
    @native = false
    profiles = load_yaml(@root, 'profiles.yml', false) || {}
    shared = load_yaml(@root, 'shared.yml', false) || {}
    overlays = {
      omp: load_mapping(@root, 'harnesses/omp/config.yml', :yaml),
      opencode: load_mapping(@root, 'harnesses/opencode/opencode.jsonc', :json),
      claude: load_mapping(@root, 'harnesses/claude/settings.json', :json)
    }

    models = resolve_paths(models, ug_root, 'models.yml')
    profiles = resolve_paths(profiles, ug_root, 'profiles.yml')
    shared = resolve_paths(shared, ug_root, 'shared.yml')
    overlays.each { |name, doc| overlays[name] = resolve_paths(doc, ug_root, "harnesses/#{name}") }
    engine = resolve_paths(engine, ug_root, 'engine discovery')

    defaults = ModelDefaults.new(models, engine)
    omp_docs = ClientAdapters.omp(overlays[:omp], shared, defaults)
    claude_doc = ClientAdapters.claude(overlays[:claude], shared, defaults)
    opencode_doc = OpenCodeAdapter.render(overlays[:opencode], profiles, shared, defaults)
    raise Error, 'adapters must return mappings' unless [omp_docs, claude_doc, opencode_doc].all? { |v| v.is_a?(Hash) }
    EngineBinding.validate!(omp_docs['config.yml'], :omp)
    EngineBinding.validate!(omp_docs['models.yml'], :omp)
    EngineBinding.validate!(opencode_doc, :opencode)

    files = build_files(@root, omp_docs, opencode_doc, claude_doc, shared, OpenCodeAdapter.dream_model_reference(defaults))
    finish_compile(files, Array(defaults.notices), false)
  end

  def self.run(argv)
    opts = {}
    args = argv.dup
    until args.empty?
      arg = args.shift
      case arg
      when '--root' then opts[:root] = value(args, arg)
      when '--discovered' then opts[:engine] = value(args, arg)
      when '--placed' then opts[:placed] = value(args, arg)
      when '--ug-root' then opts[:ug_root] = value(args, arg)
      else raise Error, "unknown argument #{arg}"
      end
    end
    raise Error, 'missing --root' unless opts[:root]
    result = new(opts[:root], opts[:engine], opts[:ug_root], opts[:placed]).compile
    result.notices.each { |notice| $stderr.puts "config-compiler: #{notice}" }
    payload = { 'files' => {}, 'notices' => result.notices }
    result.keys.each { |key| payload['files'][key] = Digest::SHA256.hexdigest(result[key]) }
    $stdout.write(JSON.pretty_generate(payload) + "\n")
    0
  rescue StandardError => e
    warn "config-compiler: #{e.message}"
    1
  end

  def self.value(args, flag)
    raise Error, "missing value for #{flag}" if args.empty?
    args.shift
  end
  private_class_method :value

  private

  def finish_compile(files, source_notices, native)
    ordered = {}
    files.keys.sort.each { |key| ordered[key] = files[key] }
    notices = []
    source_notices.each { |notice| notices << notice.to_s unless notices.include?(notice.to_s) }
    diff_against_placed(ordered, @placed.nil? ? @placed_arg : @placed, notices).each do |notice|
      notices << notice unless notices.include?(notice)
    end
    Result.new(ordered, notices, native)
  end

  def native_models?(models)
    models.is_a?(Hash) && models['native'].equal?(true)
  end

  def validate_native_models!(models)
    unknown = models.keys - %w[native engineFallback]
    raise Error, "native models.yml has unknown key #{unknown.first.inspect}" unless unknown.empty?
    raise Error, 'native models.yml native must be true' unless models['native'].equal?(true)
    return unless models.key?('engineFallback')
    fallback = models['engineFallback']
    raise Error, 'native models.yml engineFallback must be a safe model id' unless safe_model_id?(fallback)
  end

  def safe_model_id?(value)
    value.is_a?(String) && value.match?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
  end

  def compile_native(ug_root, engine, models)
    @native = true
    validate_native_models!(models)
    omp_config = load_mapping(@root, 'harnesses/omp/config.yml', :yaml, true)
    omp_models = load_mapping(@root, 'harnesses/omp/models.yml', :yaml, true)
    opencode_doc = load_mapping(@root, 'harnesses/opencode/opencode.jsonc', :json, true)
    dream_selector = load_native_dream_selector(@root)
    engine_model = native_engine_model(engine, models)
    omp_config = resolve_native_value(omp_config, ug_root, 'harnesses/omp/config.yml', engine_model)
    omp_models = resolve_native_value(omp_models, ug_root, 'harnesses/omp/models.yml', engine_model)
    opencode_doc = resolve_native_value(opencode_doc, ug_root, 'harnesses/opencode/opencode.jsonc', engine_model)
    unless dream_selector.nil?
      dream_selector = resolve_native_value(dream_selector, ug_root, 'harnesses/opencode/dream-model', engine_model)
      validate_dream_selector!(dream_selector, 'harnesses/opencode/dream-model')
    end
    EngineBinding.validate!(omp_config, :omp)
    EngineBinding.validate!(omp_models, :omp)
    EngineBinding.validate!(opencode_doc, :opencode)
    omp_docs = { 'config.yml' => omp_config, 'models.yml' => omp_models }
    files = build_files(@root, omp_docs, opencode_doc, nil, nil, dream_selector)
    finish_compile(files, [], true)
  end

  def load_native_dream_selector(root)
    bytes = read_file(root, 'harnesses/opencode/dream-model', false)
    return nil if bytes.nil?
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    raise Error, 'cannot read harnesses/opencode/dream-model: invalid encoding' unless text.valid_encoding?
    text = text.sub(/\n\z/, '')
    raise Error, 'harnesses/opencode/dream-model must be a plain selector' if text.empty?
    text
  end

  def validate_dream_selector!(value, label)
    unless value.is_a?(String) && value.match?(/\A[\x21-\x3f\x41-\x7e]+\z/)
      raise Error, "#{label} must be a plain selector"
    end
  end

  def native_engine_model(engine, models)
    fallback = models['engineFallback'] if models.key?('engineFallback')
    trusted = EngineBinding.url
    if trusted.is_a?(String) && !trusted.empty?
      trusted = trusted.sub(%r{/+\z}, '')
      providers = engine.is_a?(Hash) ? engine['providers'] : nil
      strata = providers.is_a?(Hash) ? providers['strata'] : nil
      base_url = strata.is_a?(Hash) ? strata['baseUrl'] : nil
      if base_url.is_a?(String) && base_url.sub(%r{/+\z}, '') == trusted &&
         safe_model_id?(strata['model'])
        return strata['model']
      end
    end
    fallback
  end

  def resolve_native_value(value, ug_root, label, engine_model)
    case value
    when String
      text = value
      if text.include?(ENGINE_MODEL_TOKEN)
        if engine_model.nil?
          raise Error, "cannot resolve #{ENGINE_MODEL_TOKEN} in #{label}: engine discovery has no trusted strata model and models.yml has no engineFallback"
        end
        text = text.gsub(ENGINE_MODEL_TOKEN, engine_model)
      end
      resolve_paths(text, ug_root, label)
    when Array
      value.map { |item| resolve_native_value(item, ug_root, label, engine_model) }
    when Hash
      value.each_with_object({}) do |(key, item), out|
        resolved_key = resolve_native_value(key, ug_root, label, engine_model)
        raise Error, "duplicate key #{resolved_key.inspect} in #{label}" if out.key?(resolved_key)
        out[resolved_key] = resolve_native_value(item, ug_root, label, engine_model)
      end
    else
      value
    end
  end

  def validate_dir(path, label)
    raise Error, "missing --#{label}" if path.nil?
    raise Error, "#{label} must be a path" unless path.is_a?(String) && !path.empty?
    path = path.sub(%r{/+\z}, '')
    path = '/' if path.empty?
    begin
      st = File.lstat(path)
    rescue SystemCallError
      raise Error, "no such #{label} folder #{path}"
    end
    raise Error, "refused #{path}: symlink" if st.symlink?
    raise Error, "refused #{path}: not a folder" unless st.directory?
    path
  end

  def resolve_ug_root(value)
    root = value.nil? ? facts_root : value
    return nil if root.nil? || root.empty?
    raise Error, '--ug-root must be absolute' unless root.is_a?(String) && root.start_with?('/') && !root.include?("\0")
    root = root.sub(%r{/+\z}, '')
    root = '/' if root.empty?
    raise Error, 'refused --ug-root: path escape' if root.split('/').any? { |part| part == '.' || part == '..' }
    root
  end

  def facts_root
    path = File.join(File.expand_path('../..', __dir__), 'host', 'facts')
    return nil unless File.file?(path)
    File.foreach(path) do |line|
      match = line.chomp.match(/\Aroot=(.*)\z/)
      return match[1] if match
    end
    nil
  rescue SystemCallError
    nil
  end

  def safe_parts(rel)
    raise Error, "invalid path #{rel.inspect}" unless rel.is_a?(String) && !rel.empty? && !rel.include?("\0") && !rel.start_with?('/')
    parts = rel.split('/', -1)
    raise Error, "invalid path #{rel}" if parts.any? { |part| part.empty? || part == '.' || part == '..' }
    parts
  end

  def locate(base, rel, required)
    parts = safe_parts(rel)
    current = base
    parts.each_with_index do |part, index|
      current = File.join(current, part)
      begin
        st = File.lstat(current)
      rescue Errno::ENOENT, Errno::ENOTDIR
        return nil unless required
        raise Error, "missing #{current}"
      rescue SystemCallError => e
        raise Error, "cannot read #{current}: #{e.message}"
      end
      raise Error, "refused #{current}: symlink" if st.symlink?
      raise Error, "refused #{current}: not a folder" if index < parts.length - 1 && !st.directory?
    end
    current
  end

  def read_bytes(path)
    data = File.binread(path)
    text = data.dup.force_encoding(Encoding::UTF_8)
    text.valid_encoding? ? data.force_encoding(Encoding::UTF_8) : data
  rescue SystemCallError => e
    raise Error, "cannot read #{path}: #{e.message}"
  end

  def read_file(base, rel, required)
    path = locate(base, rel, required)
    return nil if path.nil?
    st = File.lstat(path)
    raise Error, "refused #{path}: not a regular file" unless st.file?
    read_bytes(path)
  end

  def walk(base, rel, skip_hidden: false)
    path = locate(base, rel, false)
    return [] unless path
    st = File.lstat(path)
    raise Error, "refused #{path}: not a folder" unless st.directory?
    collect_files(path, '', skip_hidden)
  rescue SystemCallError => e
    raise Error, "cannot read #{path}: #{e.message}"
  end

  def collect_files(dir, prefix, skip_hidden)
    Dir.children(dir).sort.flat_map do |name|
      next [] if skip_hidden && name.start_with?('.')
      child = File.join(dir, name)
      st = File.lstat(child)
      raise Error, "refused #{child}: symlink" if st.symlink?
      child_rel = prefix.empty? ? name : "#{prefix}/#{name}"
      if st.directory?
        collect_files(child, child_rel, skip_hidden)
      elsif st.file?
        [child_rel]
      else
        raise Error, "refused #{child}: not a regular file"
      end
    end
  end

  def check_yaml_dups(text, label)
    Psych.parse_stream(text).children.each { |doc| scan_yaml_node(doc, label) }
  rescue Psych::Exception => e
    raise Error, "cannot read #{label}: #{e.message}"
  end

  def scan_yaml_node(node, label)
    return unless node.respond_to?(:children)
    if node.is_a?(Psych::Nodes::Mapping)
      seen = {}
      (node.children || []).each_slice(2) do |key, value|
        if key.is_a?(Psych::Nodes::Scalar)
          ident = [key.tag, key.value]
          raise Error, "duplicate key #{key.value.inspect} in #{label}" if seen[ident]
          seen[ident] = true
        end
        scan_yaml_node(key, label)
        scan_yaml_node(value, label)
      end
    else
      (node.children || []).each { |child| scan_yaml_node(child, label) }
    end
  end

  def validate_tree(value, label)
    case value
    when Hash
      value.each do |key, item|
        raise Error, "#{label}: mapping key must be a string" unless key.is_a?(String)
        validate_tree(item, label)
      end
    when Array
      value.each { |item| validate_tree(item, label) }
    end
    value
  end

  def parse_yaml(text, label)
    check_yaml_dups(text, label)
    value = YAML.safe_load(text, [], [], false)
    validate_tree(value, label)
    value
  rescue Psych::Exception => e
    raise Error, "cannot read #{label}: #{e.message}"
  end

  def plain(value)
    case value
    when Hash then value.each_with_object({}) { |(key, item), out| out[key] = plain(item) }
    when Array then value.map { |item| plain(item) }
    else value
    end
  end

  def parse_json(text, label)
    raw = JSON.parse(text, object_class: StrictHash, array_class: Array, create_additions: false)
    validate_tree(plain(raw), label)
  rescue DuplicateKey => e
    raise Error, "#{label}: #{e.message}"
  rescue JSON::ParserError => e
    raise Error, "cannot read #{label}: #{e.message}"
  end

  def load_yaml(base, rel, required)
    text = read_file(base, rel, required)
    return nil if text.nil?
    utf8 = text.dup.force_encoding(Encoding::UTF_8)
    raise Error, "cannot read #{rel}: invalid encoding" unless utf8.valid_encoding?
    parse_yaml(utf8, rel)
  end

  def load_mapping(base, rel, kind, required = false)
    bytes = read_file(base, rel, required)
    return {} if bytes.nil?
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    raise Error, "cannot read #{rel}: invalid encoding" unless text.valid_encoding?
    doc = kind == :yaml ? parse_yaml(text, rel) : parse_json(text, rel)
    raise Error, "#{rel} must be a mapping" unless doc.is_a?(Hash)
    doc
  end

  def load_external_hash(value, label)
    return {} if value.nil?
    if value.is_a?(Hash)
      validate_tree(value, label)
      return value
    end
    raise Error, "#{label} must be a mapping path or hash" unless value.is_a?(String) && !value.empty?
    begin
      st = File.lstat(value)
    rescue Errno::ENOENT
      return {}
    rescue SystemCallError => e
      raise Error, "cannot read #{label}: #{e.message}"
    end
    raise Error, "refused #{value}: symlink" if st.symlink?
    raise Error, "refused #{value}: not a regular file" unless st.file?
    text = File.binread(value).force_encoding(Encoding::UTF_8)
    doc = parse_json(text, label)
    raise Error, "#{label} must be a mapping" unless doc.is_a?(Hash)
    doc
  rescue SystemCallError => e
    raise Error, "cannot read #{label}: #{e.message}"
  end

  def resolve_paths(value, ug_root, label)
    case value
    when String
      if value.start_with?('@UG_ROOT@/')
        raise Error, "@UG_ROOT@ in #{label} needs --ug-root" if ug_root.nil? || ug_root.empty?
        rest = value['@UG_ROOT@/'.length..-1]
        parts = rest.split('/', -1)
        if rest.empty? || parts.any? { |part| part.empty? || part == '.' || part == '..' }
          raise Error, "refused @UG_ROOT@ path in #{label}: path escape"
        end
        resolved = ug_root == '/' ? "/#{rest}" : "#{ug_root}/#{rest}"
        raise Error, "placeholder in #{label} is not accepted" if resolved.match?(/@[A-Z][A-Z0-9_]*@/)
        resolved
      elsif value.include?('@UG_ROOT@')
        raise Error, "refused @UG_ROOT@ placeholder in #{label}: only @UG_ROOT@/ paths resolve"
      elsif (placeholder = value[/@[A-Z][A-Z0-9_]*@/])
        raise Error, "placeholder #{placeholder} is not accepted in #{label}"
      else
        value
      end
    when Array
      value.map { |item| resolve_paths(item, ug_root, label) }
    when Hash
      value.each_with_object({}) { |(key, item), out| out[key] = resolve_paths(item, ug_root, label) }
    else
      value
    end
  end

  def yaml_out(value)
    YAML.dump(value)
  end

  def json_out(value)
    JSON.pretty_generate(value) + "\n"
  end

  def put(files, rel, bytes)
    safe_parts(rel)
    if @native
      conflict = if files.key?(rel)
                   rel
                 else
                   files.keys.find { |key| key.start_with?("#{rel}/") || rel.start_with?("#{key}/") }
                 end
      raise Error, "duplicate output ownership: #{rel} conflicts with #{conflict}" if conflict
    end
    files[rel] = bytes
  end

  def validate_asset(rel, bytes)
    text = bytes.dup.force_encoding(Encoding::UTF_8)
    return unless text.valid_encoding?
    case File.extname(rel).downcase
    when '.yml', '.yaml' then parse_yaml(text, rel)
    when '.json', '.jsonc' then parse_json(text, rel)
    end
  end

  def add_tree(root, files, source, dest, skip_hidden: false)
    walk(root, source, skip_hidden: skip_hidden).each do |suffix|
      full = "#{source}/#{suffix}"
      bytes = read_file(root, full, true)
      validate_asset(full, bytes)
      put(files, "#{dest}/#{suffix}", bytes)
    end
  end

  def build_files(root, omp_docs, opencode_doc, claude_doc, shared, dream_reference)
    files = {}
    walk(root, 'home').each do |rel|
      raise Error, "refused home file #{rel}: inside a managed target" if MANAGED.any? { |prefix| rel == prefix || rel.start_with?("#{prefix}/") }
      put(files, rel, read_file(root, "home/#{rel}", true))
    end
    instructions = {}
    INSTRUCTIONS.each do |name|
      bytes = read_file(root, name, false)
      next if bytes.nil?
      instructions[name] = bytes
      put(files, ".agents/#{name}", bytes)
      put(files, ".omp/agent/#{name}", bytes) unless name == 'AGENTS.md'
    end
    walk(root, 'skills').each do |rel|
      bytes = read_file(root, "skills/#{rel}", true)
      put(files, ".omp/agent/skills/#{rel}", bytes)
      put(files, ".claude/skills/#{rel}", bytes) unless @native
    end
    unless @native
      %w[agents commands].each do |dir|
        walk(root, dir).each { |rel| put(files, ".claude/#{dir}/#{rel}", read_file(root, "#{dir}/#{rel}", true)) }
      end
    end
    walk(root, 'extensions', skip_hidden: true).each do |rel|
      full = "extensions/#{rel}"
      bytes = read_file(root, full, true)
      validate_asset(full, bytes)
      put(files, ".omp/agent/#{full}", bytes)
    end
    walk(root, 'harnesses/omp', skip_hidden: true).each do |rel|
      next if rel == 'config.yml' || (@native && rel == 'models.yml')
      if INSTRUCTIONS.include?(rel) && instructions.key?(rel)
        raise Error, "overlay ownership conflict: omp overlay harnesses/omp/#{rel} conflicts with compiler-owned #{rel}"
      end
      full = "harnesses/omp/#{rel}"
      bytes = read_file(root, full, true)
      validate_asset(full, bytes)
      put(files, ".omp/agent/#{rel}", bytes)
    end
    cli = read_file(root, 'harnesses/opencode/cli.json', false)
    if cli
      text = cli.dup.force_encoding(Encoding::UTF_8)
      parse_json(text, 'harnesses/opencode/cli.json') if text.valid_encoding?
      put(files, '.config/opencode/cli.json', cli)
    end
    OPENCODE_DIRS.each { |dir| add_tree(root, files, "harnesses/opencode/#{dir}", ".config/opencode/#{dir}", skip_hidden: true) }
    unless @native
      claude_md = read_file(root, 'harnesses/claude/CLAUDE.md', false) || read_file(root, 'CLAUDE.md', false)
      if claude_md.nil? && !instructions.empty?
        lines = INSTRUCTIONS.select { |name| instructions.key?(name) }.map { |name| "@~/.agents/#{name}" }
        claude_md = "#{lines.join("\n")}\n"
      end
      put(files, '.claude/CLAUDE.md', claude_md) if claude_md
      CLAUDE_DIRS.each { |dir| add_tree(root, files, "harnesses/claude/#{dir}", ".claude/#{dir}", skip_hidden: true) }
    end

    omp_docs.each do |name, doc|
      raise Error, 'ClientAdapters.omp must return filename keys' unless name.is_a?(String) && !name.empty?
      rel = name.start_with?('.omp/agent/') ? name : ".omp/agent/#{name}"
      bytes = if doc.is_a?(String)
                doc
              elsif %w[.json .jsonc].include?(File.extname(rel).downcase)
                json_out(doc)
              else
                yaml_out(doc)
              end
      put(files, rel, bytes)
    end
    put(files, '.config/opencode/opencode.jsonc', json_out(opencode_doc))
    put(files, '.config/opencode/dream-model', "#{dream_reference}\n") unless dream_reference.nil?
    put(files, '.claude/settings.json', json_out(claude_doc)) unless @native
    files
  end

  def diff_against_placed(files, placed, source_notices = [])
    return [] if placed.nil?
    base = validate_dir(placed.to_s, 'placed')
    notices = []
    limit_entries = model_limit_entries(source_notices)
    files.keys.sort.each do |rel|
      desired_bytes = files[rel]
      placed_bytes = read_file(base, rel, false)
      if placed_bytes.nil?
        notices << "#{rel}: missing from placed (edit #{source_for(rel)})"
        next
      end
      kind = { '.yml' => :yaml, '.yaml' => :yaml, '.json' => :json, '.jsonc' => :json }[File.extname(rel).downcase]
      if kind.nil?
        notices << "#{rel}: differs from placed (edit #{source_for(rel)})" unless placed_bytes == desired_bytes
        next
      end
      desired_text = desired_bytes.dup.force_encoding(Encoding::UTF_8)
      placed_text = placed_bytes.dup.force_encoding(Encoding::UTF_8)
      desired = kind == :yaml ? parse_yaml(desired_text, rel) : parse_json(desired_text, rel)
      actual = kind == :yaml ? parse_yaml(placed_text, rel) : parse_json(placed_text, rel)
      if MODEL_LIMIT_TARGETS.include?(rel) && !limit_entries.empty?
        notices.concat(model_limit_diff_notices(rel, desired, actual, limit_entries))
      end
      diff_values(desired, actual, rel, [], notices)
    end
    notices
  end

  def model_limit_entries(notices)
    Array(notices).each_with_object([]) do |notice, entries|
      match = notice.to_s.match(/\Amodel limit (strata\/\S+) (contextWindow|maxTokens)=([0-9]+|unset) \((models\.yml|engine)\)\z/)
      next unless match
      value = match[3] == 'unset' ? nil : match[3].to_i
      entry = [match[1], match[2], value, match[4]]
      entries << entry unless entries.include?(entry)
    end
  end

  def model_limit_diff_notices(rel, desired, actual, entries)
    return [] unless desired.is_a?(Hash) && actual.is_a?(Hash)
    desired_limits = rel == '.omp/agent/models.yml' ? omp_model_limits(desired) : opencode_model_limits(desired)
    actual_limits = rel == '.omp/agent/models.yml' ? omp_model_limits(actual) : opencode_model_limits(actual)
    entries.each_with_object([]) do |(model, field, value, source), lines|
      next unless desired_limits.key?(model)
      old_value = actual_limits.fetch(model, {})[field]
      next if old_value == value
      old_text = old_value.nil? ? 'unset' : old_value.to_s
      new_text = value.nil? ? 'unset' : value.to_s
      line = "model limit #{rel} #{model} #{field}=#{old_text} -> #{new_text} (#{source})"
      lines << line unless lines.include?(line)
    end
  end

  def omp_model_limits(doc)
    return {} unless doc.is_a?(Hash) && doc['providers'].is_a?(Hash)
    strata = doc['providers']['strata']
    models = strata.is_a?(Hash) ? strata['models'] : nil
    return {} unless models.is_a?(Array)
    models.each_with_object({}) do |entry, out|
      next unless entry.is_a?(Hash)
      id = entry['id']
      next unless id.is_a?(String) && !id.empty?
      out["strata/#{id}"] = {
        'contextWindow' => positive_limit(entry['contextWindow']),
        'maxTokens' => positive_limit(entry['maxTokens'])
      }
    end
  end

  def opencode_model_limits(doc)
    return {} unless doc.is_a?(Hash) && doc['providers'].is_a?(Hash)
    strata = doc['providers']['strata']
    models = strata.is_a?(Hash) ? strata['models'] : nil
    return {} unless models.is_a?(Hash)
    models.each_with_object({}) do |(id, entry), out|
      next unless id.is_a?(String) && !id.empty? && entry.is_a?(Hash)
      limit = entry['limit'].is_a?(Hash) ? entry['limit'] : {}
      out["strata/#{id}"] = {
        'contextWindow' => positive_limit(limit['context']),
        'maxTokens' => positive_limit(limit['output'])
      }
    end
  end

  def positive_limit(value)
    value if value.is_a?(Integer) && value > 0
  end

  def diff_values(desired, actual, rel, path, notices)
    if desired.is_a?(Hash) && actual.is_a?(Hash)
      (desired.keys + actual.keys).uniq.sort.each do |key|
        child = path + [key.to_s]
        if !desired.key?(key)
          notices << "#{rel}: #{child.join('.')} extra in placed (edit #{source_for(rel, child.join('.'))})"
        elsif !actual.key?(key)
          notices << "#{rel}: #{child.join('.')} missing from placed (edit #{source_for(rel, child.join('.'))})"
        else
          diff_values(desired[key], actual[key], rel, child, notices)
        end
      end
    elsif desired != actual
      key = path.join('.')
      suffix = key.empty? ? '' : "#{key} "
      notices << "#{rel}: #{suffix}differs from placed (edit #{source_for(rel, key)})"
    end
  end

  def root_file?(rel)
    path = File.join(@root, rel)
    File.file?(path) && !File.symlink?(path)
  end

  def source_for(rel, key = nil)
    path = key.to_s
    case rel
    when '.omp/agent/config.yml'
      return 'harnesses/omp/config.yml' if @native
      return 'models.yml' if path =~ /\A(modelRoles|retry\.fallbackChains)(\.|\z)/
      return 'shared.yml' if path =~ /\Askills\.customDirectories(\.|\z)/
      'harnesses/omp/config.yml'
    when '.omp/agent/models.yml' then @native ? 'harnesses/omp/models.yml' : 'models.yml'
    when '.omp/agent/mcp.json' then @native ? 'harnesses/omp/mcp.json' : 'shared.yml'
    when '.omp/agent/AGENTS.md', '.omp/agent/RULES.md', '.omp/agent/WATCHDOG.md'
      name = File.basename(rel)
      root_file?(name) ? name : "harnesses/omp/#{name}"
    when '.config/opencode/opencode.jsonc'
      return 'harnesses/opencode/opencode.jsonc' if @native
      return 'shared.yml' if path =~ /\A(instructions|skills|mcp)(\.|\z)/
      return 'profiles.yml' if path =~ /\A(agents|default_agent)(\.|\z)/ && path !~ /\Aagents\.[^.]+\.model(\.|\z)/
      return 'models.yml' if path =~ /\A(model|providers)(\.|\z)/ || path =~ /\Aagents\.[^.]+\.model(\.|\z)/
      'harnesses/opencode/opencode.jsonc'
    when '.config/opencode/dream-model' then @native ? 'harnesses/opencode/dream-model' : 'models.yml'
    when '.claude/settings.json'
      return 'models.yml' if path =~ /\A(model|effortLevel)(\.|\z)/
      'harnesses/claude/settings.json'
    when '.claude/CLAUDE.md'
      if root_file?('harnesses/claude/CLAUDE.md')
        'harnesses/claude/CLAUDE.md'
      elsif root_file?('CLAUDE.md')
        'CLAUDE.md'
      else
        'AGENTS.md'
      end
    when %r{\A\.agents/(.+)\z} then Regexp.last_match(1)
    when %r{\A\.omp/agent/skills/(.+)\z} then "skills/#{Regexp.last_match(1)}"
    when %r{\A\.omp/agent/extensions/(.+)\z} then "extensions/#{Regexp.last_match(1)}"
    when %r{\A\.omp/agent/(.+)\z} then "harnesses/omp/#{Regexp.last_match(1)}"
    when %r{\A\.config/opencode/(.+)\z} then "harnesses/opencode/#{Regexp.last_match(1)}"
    when %r{\A\.claude/skills/(.+)\z}
      suffix = Regexp.last_match(1)
      root_file?("harnesses/claude/skills/#{suffix}") ? "harnesses/claude/skills/#{suffix}" : "skills/#{suffix}"
    when %r{\A\.claude/(agents|commands)/(.+)\z}
      dir = Regexp.last_match(1)
      suffix = Regexp.last_match(2)
      root_file?("harnesses/claude/#{dir}/#{suffix}") ? "harnesses/claude/#{dir}/#{suffix}" : "#{dir}/#{suffix}"
    else
      root_file?("home/#{rel}") ? "home/#{rel}" : rel
    end
  end
end

if File.expand_path($PROGRAM_NAME) == File.expand_path(__FILE__)
  exit ConfigCompiler.run(ARGV)
end
