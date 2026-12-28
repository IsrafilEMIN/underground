require 'etc'
require 'digest'
require 'json'
require 'yaml'
require 'tempfile'
require_relative 'tools'

module UG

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

  def self.secret_grant(name, spec, home, default_audience)
    invalid('secret_grants') unless name.is_a?(String) && KEY_NAME_RE.match?(name)
    invalid('secret_grants') unless spec.is_a?(Hash)
    fields(spec, %w[file audience access], "secret_grants.#{name}")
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

  def self.atomic(path, bytes, mode = 0600)
    Tempfile.create('.ug-', File.dirname(path)) do |file|
      file.binmode
      file.write(bytes)
      file.chmod(mode)
      file.fsync
      File.rename(file.path, path)
    end
  end

  def self.invalid(field)
    raise Error.new(78, 'settings', "missing or invalid #{field}", 'correct the settings and try again')
  end

  def self.check_node(node, depth = 0)
    invalid('YAML structure') if depth > 48 || node.alias? || node.tag
    if node.mapping?
      seen = {}
      node.children.each_slice(2) do |key, value|
        invalid('YAML field') unless key.scalar? && key.value != '<<' && !seen.key?(key.value)
        seen[key.value] = true
        check_node(value, depth + 1)
      end
    elsif node.sequence?
      node.children.each { |child| check_node(child, depth + 1) }
    end
  end

  def self.yaml(path)
    raw = File.read(path, 2_097_153).to_s.force_encoding('UTF-8')
    invalid('YAML size or encoding') unless raw.valid_encoding? && raw.bytesize <= 2_097_152
    docs = YAML.parse_stream(raw).children
    invalid('YAML document') unless docs.size == 1 && docs.first.root
    check_node(docs.first.root)
    YAML.safe_load(raw)
  rescue Psych::Exception, ArgumentError, SystemCallError
    invalid('YAML document')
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
    fields(c, %w[account source branch every git_auth alert secrets secret_grants key_dir log_days proxy_port], 'host')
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
    c
  rescue ArgumentError
    invalid('account.owner')
  end
end

if __FILE__ == $PROGRAM_NAME
  begin
    UG.invalid('--validate PATH') unless ARGV.length == 2 && ARGV.first == '--validate'
    puts JSON.generate(UG.config(ARGV.last))
  rescue UG::Error => e
    warn "ug-sync: #{e.message}; #{e.action}"
    exit e.code
  end
end
