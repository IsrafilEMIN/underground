require 'etc'
require 'digest'
require 'json'
require 'yaml'
require 'tempfile'
require_relative 'tools'

module UG

  def self.source_id(config)
    Digest::SHA256.hexdigest(JSON.generate(config.values_at('source', 'branch')))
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
    fields(c, %w[account source branch every git_auth alert secrets key_dir log_days proxy_port], 'host')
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
