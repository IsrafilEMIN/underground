require 'json'
require 'tempfile'

def replace(path, bytes, mode)
  Tempfile.create('ug-tern', File.dirname(path)) do |tmp|
    tmp.chmod(mode)
    tmp.write(bytes)
    tmp.close
    File.rename(tmp.path, path)
  end
end

def parse(bytes)
  JSON.parse(bytes)
rescue JSON::ParserError
  abort 'ug-sync: invalid Tern settings JSON'
end

bytes = STDIN.read
settings = parse(bytes)
abort 'ug-sync: expected a Tern settings object' unless settings.is_a?(Hash)

dir = ARGV.fetch(0)
['Library', 'Application Support', 'Tern'].each do |name|
  dir = File.join(dir, name)
  abort "ug-sync: refused symlink #{dir}" if File.symlink?(dir)
  Dir.mkdir(dir, 0700) unless File.directory?(dir)
end
path = File.join(dir, 'settings.json')
backup = "#{path}.bak"
[path, backup].each do |file|
  abort "ug-sync: refused #{file}" if File.symlink?(file) || (File.exist?(file) && !File.file?(file))
end
mode = 0600
if File.exist?(path)
  previous = File.read(path)
  exit if previous == bytes || parse(previous) == settings
  mode = File.stat(path).mode & 0777
  replace(backup, previous, 0600)
  warn "ug-sync: saved previous Tern settings in #{backup}"
end
replace(path, bytes, mode)
