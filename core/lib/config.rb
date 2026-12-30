#!/usr/bin/env ruby
require_relative 'schema'
require 'etc'
LATER = %w[modules guard_extra env_keys].freeze
class Bad < StandardError; end
def bad!(t); raise Bad, t; end
def str!(v, f)
  bad!("#{f} is missing") if v.nil?
  bad!("#{f} must be text") unless v.is_a?(String)
  bad!("#{f} is empty") if v.strip.empty?
  bad!("#{f} holds a control character") if v =~ /[\p{Cc}\p{Cf}]/
  v
end
begin
  path = ARGV[0]
  bad!('missing --config <path>') if path.nil? || path.empty?
  bad!("#{path} is not a readable file") unless File.file?(path) && File.readable?(path)
  begin
    doc = UG::Schema.load_yaml(UG::Schema.read_config(path))
  rescue UG::Schema::Invalid => e
    bad!('missing or invalid YAML field') if %i[key duplicate].include?(e.reason)
    bad!("#{path} is not valid YAML: #{(e.cause || e).message.lines.first.to_s.strip}")
  end
  doc = {} if doc.nil?
  bad!("#{path} must hold a map") unless doc.is_a?(Hash)
  sync_field = false
  doc.each_key do |k|
    next if k == 'account'
    bad!("#{k}: not built yet") if LATER.include?(k)
    if UG::Schema::HOST_FIELDS.include?(k)
      sync_field = true
      next
    end
    bad!("unknown field #{k.inspect}")
  end
  if sync_field
    begin
      require_relative 'sync'
      config = UG.config(path, doc.merge('account' => doc.fetch('account', {}).dup))
    rescue StandardError, LoadError => e
      if e.respond_to?(:code) && e.respond_to?(:action)
        warn "#{e.message}; #{e.action}"
        exit e.code
      end
      bad!(e.is_a?(LoadError) ? 'sync validation is missing' : e.message)
    end
  end
  a = doc.fetch('account', {})
  bad!('account must be a map of name, owner, folder, login_keys') unless a.is_a?(Hash)
  a.each_key { |k| bad!("unknown field account.#{k}") unless UG::Schema::ACCOUNT_FIELDS.include?(k) }
  me = Etc.getpwuid(Process.uid).name
  name = a.key?('name') ? str!(a['name'], 'account.name') : 'underground'
  owner = a.key?('owner') ? str!(a['owner'], 'account.owner') : me
  folder = a.key?('folder') ? str!(a['folder'], 'account.folder') : UG::Schema::DEFAULT_FOLDER
  puts "name\t#{name}", "owner\t#{owner}", "folder\t#{folder}"
  puts "sync_field\t#{sync_field ? 1 : 0}"
  unless a.key?('login_keys')
    puts "login_keys_omitted\t1"
  else
    keys = a['login_keys']; keys = [keys] if keys.is_a?(String)
    bad!('account.login_keys must be a list of public key files') unless keys.is_a?(Array)
    bad!('account.login_keys is missing') if keys.empty?
    keys.each { |e| bad!('account.login_keys must list public key files as text') unless e.is_a?(String); puts "key_file\t#{str!(e, 'account.login_keys entry')}" }
  end
  if sync_field && ENV['UG_CONFIG_SETUP'] == '1'
    puts "source\t#{config['source']}", "branch\t#{config['branch']}", "every\t#{config['every']}", "log_days\t#{config['log_days']}"
    puts "proxy_port\t#{config['proxy_port']}" if config.key?('proxy_port')
    puts "sync_at_boot\t#{config['sync_at_boot'] == true ? 1 : 0}", "sync_json\t#{JSON.generate(config)}"
    begin
      UG.validate_proxy_port!(config['proxy_port'])
    rescue UG::Error => e
      puts "sync_error_rc\t#{e.code}", "sync_error\t#{UG::Result.error_line('ug-sync', e, 'check the settings')}"
    end
  end
rescue Bad => e
  warn e.message
  exit 78
end
