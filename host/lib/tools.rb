#!/usr/bin/env ruby
require 'json'
require 'yaml'

def invalid!(message)
  warn "tools.yml: #{message}"
  exit 1
end

def field_label(key)
  key.is_a?(String) && key.match?(/\A[A-Za-z0-9_.-]{1,64}\z/) ? key : '(unknown)'
end

def plain_relative_path?(value)
  return false unless value.is_a?(String) && !value.empty?
  return false if value.start_with?('/')
  return false if value.match?(/[[:space:][:cntrl:]]/)
  value.split('/', -1).none? { |part| part.empty? || part == '.' || part == '..' }
end

def clean_word?(value)
  value.is_a?(String) && !value.empty? && value.length <= 200 && !value.match?(/[[:cntrl:]]/)
end

def validate_entry(entry, index, seen)
  invalid!("entry #{index} must be a mapping") unless entry.is_a?(Hash)
  unless entry.key?('name')
    invalid!("entry #{index}: field name is missing")
  end
  name = entry['name']
  unless name.is_a?(String) && name.match?(/\A[a-z0-9][a-z0-9._-]{0,63}\z/)
    invalid!("entry #{index}: field name must match ^[a-z0-9][a-z0-9._-]{0,63}$")
  end
  label = "entry #{index} (#{name})"
  invalid!("#{label}: field name is reserved") if %w[result.json install.log].include?(name)
  invalid!("#{label}: field name is used more than once") if seen[name]
  seen[name] = true
  entry.each_key do |key|
    next if %w[name version kind url sha256 program strip test test_seconds].include?(key)
    invalid!("#{label}: field #{field_label(key)} is not known")
  end

  invalid!("#{label}: field version is missing") unless entry.key?('version')
  version = entry['version']
  unless version.is_a?(String) &&
      version.match?(/\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/) &&
      version != 'latest' && version != 'current'
    invalid!("#{label}: field version must match ^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$ and must not be latest or current")
  end

  kind = entry.key?('kind') ? entry['kind'] : 'bin'
  unless %w[bin tar tar.gz zip].include?(kind)
    invalid!("#{label}: field kind must be bin, tar, tar.gz or zip")
  end

  invalid!("#{label}: field url is missing") unless entry.key?('url')
  url = entry['url']
  unless url.is_a?(String) && url.start_with?('https://') && url.length <= 2000 &&
      !url.match?(/[[:space:][:cntrl:]]/)
    invalid!("#{label}: field url must start with https://, have no spaces or control characters and be at most 2000 characters")
  end

  invalid!("#{label}: field sha256 is missing") unless entry.key?('sha256')
  sha256 = entry['sha256']
  unless sha256.is_a?(String) && sha256.match?(/\A[0-9a-f]{64}\z/)
    invalid!("#{label}: field sha256 must be 64 lowercase hex digits")
  end

  program = entry.key?('program') ? entry['program'] : name
  unless plain_relative_path?(program)
    invalid!("#{label}: field program must be a plain relative path without . or .. parts")
  end

  strip = entry.key?('strip') ? entry['strip'] : 0
  unless strip.is_a?(Integer) && (strip == 0 || strip == 1)
    invalid!("#{label}: field strip must be 0 or 1")
  end
  if strip == 1 && kind == 'bin'
    invalid!("#{label}: field strip cannot be 1 with kind bin")
  end

  test = entry.key?('test') ? entry['test'] : ['--version']
  unless test.is_a?(Array) && test.length >= 1 && test.length <= 20
    invalid!("#{label}: field test must be a list of 1 to 20 words")
  end
  test.each do |word|
    unless clean_word?(word)
      invalid!("#{label}: field test must hold words of text without control characters, each at most 200 characters")
    end
  end

  test_seconds = entry.key?('test_seconds') ? entry['test_seconds'] : 15
  unless test_seconds.is_a?(Integer) && test_seconds >= 1 && test_seconds <= 120
    invalid!("#{label}: field test_seconds must be an integer from 1 to 120")
  end

  {
    'name' => name,
    'version' => version,
    'kind' => kind,
    'url' => url,
    'sha256' => sha256,
    'program' => program,
    'strip' => strip,
    'test' => test,
    'test_seconds' => test_seconds
  }
end

if ARGV.length != 2
  warn 'usage: tools.rb TOOLS_YML COMMIT'
  exit 64
end
path, commit = ARGV
invalid!('the commit is not 40 lowercase hex digits') unless commit.match?(/\A[0-9a-f]{40}\z/)
begin
  text = File.read(path, encoding: 'UTF-8')
rescue SystemCallError
  invalid!('cannot read the list')
end
invalid!('the list is not valid UTF-8 text') unless text.valid_encoding?
begin
  doc = YAML.safe_load(text)
rescue Psych::SyntaxError => e
  warn "tools.yml is not valid YAML (line #{e.line})"
  exit 1
rescue Psych::Exception, ArgumentError, EncodingError
  warn 'tools.yml is not valid YAML'
  exit 1
end
invalid!('the list must be a mapping') unless doc.is_a?(Hash)
doc.each_key do |key|
  next if key == 'format' || key == 'tools'
  invalid!("field #{field_label(key)} is not known")
end
invalid!('field format must be 1') unless doc['format'] == 1
tools = doc['tools']
invalid!('field tools must be a list') unless tools.is_a?(Array)
invalid!('field tools has more than 100 entries') if tools.length > 100

seen = {}
out = []
tools.each_with_index do |entry, i|
  out << validate_entry(entry, i + 1, seen)
end
wish = { 'format' => 1, 'commit' => commit, 'tools' => out }
json = JSON.generate(wish) + "\n"
invalid!('the list makes the wish larger than 256 KB') if json.bytesize > 262_144
$stdout.write(json)
