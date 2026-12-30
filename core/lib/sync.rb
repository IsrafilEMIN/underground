require 'etc'
require 'digest'
require 'json'
require 'time'
require 'yaml'
require 'tempfile'
require_relative 'result'
require_relative 'tools'
require_relative 'paths'

module UG
  LIVE_PORTS = [22, 8377, 443].freeze

  def self.validate_proxy_port!(port)
    return unless port.is_a?(Integer) && LIVE_PORTS.include?(port)
    raise Error.new(78, 'settings', "proxy_port #{port} is a live port; choose a test port until the live installation is off",
                    'choose a test port that is not 22, 8377 or 443, then run ug-sync again')
  end

  def self.source_id(config)
    binding = config.is_a?(Hash) ? config['source_binding'] : nil
    if binding.is_a?(Hash) && binding['source_id'].is_a?(String) &&
       /\A[0-9a-f]{64}\z/.match?(binding['source_id'])
      return binding['source_id']
    end
    Digest::SHA256.hexdigest(JSON.generate(config.values_at('source', 'branch')))
  end

  KEY_NAME_RE = /\A[A-Za-z0-9][A-Za-z0-9._-]{0,63}\z/.freeze
  GRANT_AUDIENCE_RE = /\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}\z/.freeze
  GRANT_ACCESS = %w[readable mediated owner_only].freeze
  GRANT_OPERATION_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
  VALIDATOR_NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/.freeze
  VALIDATOR_TYPES = %w[string map array boolean integer any].freeze
  VALIDATOR_FORMATS = %w[yaml json].freeze

  # Owner-pinned native validators. A repo can only name one of these; it cannot
  # add a program, timeout or grant.
  def self.validators(config)
    raw = config.is_a?(Hash) ? config['validators'] : nil
    return {} if raw.nil?
    invalid('validators') unless raw.is_a?(Hash) && raw.length <= 100
    out = {}
    raw.each do |name, spec|
      invalid('validators') unless name.is_a?(String) && VALIDATOR_NAME_RE.match?(name)
      section = "validators.#{name}"
      invalid(section) unless spec.is_a?(Hash)
      fields(spec, %w[tool program args seconds schema], section)
      seconds = spec.key?('seconds') ? spec['seconds'] : 15
      invalid(section) unless seconds.is_a?(Integer) && seconds.between?(1, 120)
      if spec.key?('schema')
        invalid(section) if spec.key?('tool') || spec.key?('program') || spec.key?('args')
        schema = spec['schema']
        invalid(section) unless schema.is_a?(Hash) && schema.keys.sort == %w[format keys]
        format = schema['format']
        invalid(section) unless format.is_a?(String) && VALIDATOR_FORMATS.include?(format)
        keys = schema['keys']
        invalid(section) unless keys.is_a?(Hash) && keys.length <= 1000
        keys.each do |key, type|
          valid_type = if type.is_a?(String)
                         VALIDATOR_TYPES.include?(type)
                       else
                         type.is_a?(Array) && !type.empty? &&
                           type.all? { |one| one.is_a?(String) && VALIDATOR_TYPES.include?(one) }
                       end
          invalid(section) unless text?(key) && key.length <= 200 && valid_type
        end
        out[name] = { 'schema' => { 'format' => format, 'keys' => keys.dup }, 'seconds' => seconds }
        next
      end
      tool = spec['tool']
      invalid(section) unless tool.is_a?(String) && UG::Tools.valid_name?(tool)
      program = spec.key?('program') ? spec['program'] : tool
      invalid(section) unless program.is_a?(String) && UG::Tools.valid_program_path?(program)
      args = spec.key?('args') ? spec['args'] : []
      invalid(section) unless args.is_a?(Array) && args.length <= 50 &&
                              args.all? { |arg| text?(arg) && arg.length <= 200 }
      out[name] = {
        'tool' => tool, 'program' => program, 'args' => args.map(&:dup), 'seconds' => seconds
      }
    end
    out
  end

  def self.secret_grant(name, spec, home, default_audience)
    invalid('secret_grants') unless name.is_a?(String) && KEY_NAME_RE.match?(name)
    invalid('secret_grants') unless spec.is_a?(Hash)
    fields(spec, %w[file audience access operations expires_at], "secret_grants.#{name}")
    grant = {}
    if spec.key?('file')
      value = spec['file']
      invalid("secret_grants.#{name}.file") if home.nil? && value.is_a?(String) && value.start_with?('~/')
      grant['file'] = absolute(value, home, "secret_grants.#{name}.file")
    end
    audience = spec.key?('audience') ? spec['audience'] : default_audience
    unless audience.is_a?(String) && GRANT_AUDIENCE_RE.match?(audience)
      invalid("secret_grants.#{name}.audience")
    end
    grant['audience'] = audience
    access = spec.key?('access') ? spec['access'] : 'readable'
    unless access.is_a?(String) && GRANT_ACCESS.include?(access)
      invalid("secret_grants.#{name}.access")
    end
    grant['access'] = access
    if spec.key?('operations')
      raw_ops = spec['operations']
      invalid("secret_grants.#{name}.operations") unless raw_ops.is_a?(Hash)
      operations = {}
      raw_ops.each do |op, argv|
        unless op.is_a?(String) && GRANT_OPERATION_RE.match?(op) && argv.is_a?(Array) && argv.length.between?(1, 64)
          invalid("secret_grants.#{name}.operations")
        end
        args = argv.map do |arg|
          unless arg.is_a?(String) && !arg.empty? && arg.bytesize <= 4096 && !arg.match?(/[\x00-\x1f\x7f]/)
            invalid("secret_grants.#{name}.operations")
          end
          arg
        end
        invalid("secret_grants.#{name}.operations") unless args[0].start_with?('/') && args[0].length > 1
        operations[op] = args
      end
      grant['operations'] = operations
    end
    if spec.key?('expires_at')
      value = spec['expires_at']
      unless value.is_a?(String) && /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z\z/.match?(value)
        invalid("secret_grants.#{name}.expires_at")
      end
      begin
        Time.iso8601(value)
      rescue ArgumentError
        invalid("secret_grants.#{name}.expires_at")
      end
      grant['expires_at'] = value
    end
    grant
  end

  def self.secret_grants(config, home: nil)
    raw = config.is_a?(Hash) ? config['secret_grants'] : nil
    return {} if raw.nil?
    invalid('secret_grants') unless raw.is_a?(Hash)
    if home.nil?
      home = begin
        owner = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account']['owner'] : nil
        owner.is_a?(String) && !owner.empty? ? Etc.getpwnam(owner).dir : nil
      rescue ArgumentError
        nil
      end
    end
    default_audience = if config.is_a?(Hash) && config['account'].is_a?(Hash) &&
                          config['account']['name'].is_a?(String) && !config['account']['name'].empty?
                         config['account']['name']
                       else
                         'agent'
                       end
    out = {}
    folded = {}
    raw.each do |name, spec|
      grant = secret_grant(name, spec, home, default_audience)
      key = name.downcase
      begin
        key = key.unicode_normalize(:nfc)
      rescue ArgumentError, Encoding::CompatibilityError
        nil
      end
      invalid('secret_grants') if folded[key]
      folded[key] = true
      out[name] = grant
    end
    out
  end

  def self.secret_grant_paths(config)
    grants = secret_grants(config)
    key_dir = config.is_a?(Hash) && config['key_dir'].is_a?(String) ? config['key_dir'] : nil
    out = {}
    grants.each do |name, grant|
      path = grant['file']
      path = File.join(key_dir, name) if path.nil? && key_dir
      out[name] = path if path
    end
    out
  end

  def self.invalid(field)
    raise Error.new(78, 'settings', "missing or invalid #{field}", 'correct the settings and try again')
  end

  def self.invalid_yaml!(path)
    name = File.basename(path.to_s)
    raise Error.new(78, 'settings', "#{name} is not valid YAML", "correct #{name}")
  end

  def self.check_node(node, path, depth = 0)
    invalid_yaml!(path) if depth > 48 || node.alias? || node.tag
    if node.mapping?
      seen = {}
      node.children.each_slice(2) do |key, value|
        invalid('YAML field') unless key.scalar? && key.value != '<<' && !seen.key?(key.value)
        seen[key.value] = true
        check_node(value, path, depth + 1)
      end
    elsif node.sequence?
      node.children.each { |child| check_node(child, path, depth + 1) }
    end
  end

  def self.yaml(path)
    raw = File.read(path, 2_097_153).to_s.force_encoding('UTF-8')
    invalid_yaml!(path) unless raw.valid_encoding? && raw.bytesize <= 2_097_152
    docs = YAML.parse_stream(raw).children
    invalid_yaml!(path) unless docs.size == 1 && docs.first.root
    check_node(docs.first.root, path)
    YAML.safe_load(raw)
  rescue Psych::Exception, ArgumentError, SystemCallError
    invalid_yaml!(path)
  end

  def self.text?(str)
    str.is_a?(String) && !str.strip.empty? && !str.match?(/[\p{Cc}\p{Cf}]/)
  end

  def self.valid_branch?(branch)
    return false unless branch.is_a?(String) && !branch.empty?
    return false if branch == 'HEAD'
    return false if branch.start_with?('-', '/', '.')
    return false if branch.end_with?('/', '.', '.lock')
    return false if branch.include?('..') || branch.include?('//') || branch.include?('@{')
    return false if branch.match?(/[\x00-\x20\x7f~^:?*\[\\]/)
    branch.split('/').none? { |part| part.empty? || part.start_with?('.') || part.end_with?('.lock') || part == '@' }
  end

  def self.plain_home_rel?(value)
    return false unless value.is_a?(String) && !value.empty? && value.valid_encoding?
    return false unless text?(value)
    return false if value.start_with?('/', ' ') || value.end_with?('/', ' ')
    parts = value.split('/', -1)
    return false if parts.any? { |part| part.empty? || part == '.' || part == '..' }
    parts.none? { |part| Files.reserved?(part) }
  rescue ArgumentError
    false
  end

  def self.security_rules(raw)
    invalid('security_rules') unless raw.is_a?(Array) && raw.length <= 200
    seen = {}
    raw.each do |path|
      invalid('security_rules') unless plain_home_rel?(path)
      folded = path.downcase.unicode_normalize(:nfc)
      invalid('security_rules') if seen.key?(folded)
      seen[folded] = true
    end
    raw.sort
  end

  def self.fields(map, allowed, section)
    invalid(section) unless map.is_a?(Hash)
    map.each_key do |key|
      unless key.is_a?(String) && key.match?(/\A[a-z_][a-z0-9_]*\z/) && allowed.include?(key)
        raise Error.new(78, 'settings', "unknown field #{section}.#{key}", 'correct host.yml and push it again')
      end
    end
  end

  def self.absolute(value, home, field)
    invalid(field) unless text?(value)
    value = File.join(home, value[2..-1]) if value.start_with?('~/')
    invalid(field) unless value.start_with?('/') && value != '/' && value == File.expand_path(value)
    value
  end

  def self.config(path, c = yaml(path))
    fields(c, %w[account source branch every git_auth alert secrets secret_grants validators security_rules key_dir log_days proxy_port sync_at_boot], 'host')
    invalid('sync_at_boot') if c.key?('sync_at_boot') && c['sync_at_boot'] != true && c['sync_at_boot'] != false
    a = c.fetch('account', {})
    fields(a, %w[name owner folder login_keys], 'account')
    c['account'] = a
    a['name'] = a.fetch('name', 'underground')
    a['owner'] = a.fetch('owner') { Etc.getpwuid(Process.uid).name }
    %w[name owner].each do |key|
      invalid("account.#{key}") unless a[key].is_a?(String) && a[key].match?(/\A[a-z][a-z0-9_-]{0,30}\z/)
    end
    invalid('account.name') if a['name'] == a['owner'] || %w[root daemon nobody operator].include?(a['name'])
    home = Etc.getpwnam(a['owner']).dir
    a['folder'] = absolute(a.fetch('folder', '/opt/underground'), home, 'account.folder')
    invalid('account.folder') unless a['folder'].match?(%r{\A/[a-zA-Z0-9_./-]+\z})
    keys = a.fetch('login_keys') { Dir.glob(File.join(home, '.ssh/id_*.pub')).sort }
    keys = [keys] if keys.is_a?(String)
    invalid('account.login_keys') unless keys.is_a?(Array) && !keys.empty?
    a['login_keys'] = keys.map { |key| absolute(key, home, 'account.login_keys') }
    require_relative 'source'
    Source.validate_source!(c['source'])
    if Source.local_folder?(c['source'])
      if c.key?('branch')
        raise Error.new(78, 'settings', 'a plain local folder cannot name a branch', 'correct the source settings in host.yml')
      end
    elsif c['branch'].nil? || (c['branch'].is_a?(String) && c['branch'].empty?)
      raise Error.new(78, 'settings', 'missing branch', 'set explicit branch in host.yml')
    elsif !valid_branch?(c['branch'])
      invalid('branch')
    end
    Source.validate_local_settings!(c)
    {'every' => 60, 'log_days' => 30}.each do |key, default|
      c[key] = c.fetch(key, default)
      invalid(key) unless c[key].is_a?(Integer) && c[key].between?(1, 2_147_483_647)
    end
    if c.key?('proxy_port')
      invalid('proxy_port') unless c['proxy_port'].is_a?(Integer) && c['proxy_port'].between?(1, 65_535)
    end
    %w[git_auth key_dir].each { |key| c[key] = absolute(c[key], home, key) if c.key?(key) }
    if c.key?('alert')
      cmd = c['alert']
      invalid('alert') unless cmd.is_a?(Array) && cmd.all? { |s| text?(s) } && cmd.first.to_s.start_with?('/')
    end
    if c.key?('secrets')
      invalid('secrets') unless c['secrets'].is_a?(Hash)
      c['secrets'].each do |key, file|
        invalid('secrets') unless text?(key) && key.match?(/\A[a-zA-Z0-9_.-]{1,64}\z/)
        c['secrets'][key] = absolute(file, home, 'secrets')
      end
    end
    if c.key?('secret_grants')
      c['secret_grants'] = secret_grants(c, home: home)
    end
    if c.key?('validators')
      c['validators'] = validators(c)
    end
    if c.key?('security_rules')
      c['security_rules'] = security_rules(c['security_rules'])
    end
    c
  rescue ArgumentError
    invalid('account.owner')
  end
end

require_relative 'secrets'

if __FILE__ == $PROGRAM_NAME
  begin
    UG.invalid('--validate PATH') unless ARGV.length == 2 && ARGV.first == '--validate'
    config = UG.config(ARGV.last)
    UG.validate_proxy_port!(config['proxy_port'])
    puts JSON.generate(config)
  rescue UG::Error => e
    warn UG::Result.error_line('ug-sync', e, 'check the settings')
    exit e.code
  end
end
