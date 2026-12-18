#!/usr/bin/env ruby
require 'base64'
require 'digest'
require 'json'

class StateError < StandardError; end
class DuplicateKey < StateError; end

class StrictHash < Hash
  def []=(key, value)
    raise DuplicateKey, "duplicate key #{key.inspect}" if key?(key)
    super
  end

  def store(key, value)
    self[key] = value
  end
end

MANIFEST = '.ug-config-state.json'.freeze
TARGET_RE = %r{\A[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*\z}.freeze

def fail!(message)
  raise StateError, message
end

def safe_rel?(rel)
  rel.is_a?(String) && rel.match?(TARGET_RE) &&
    rel.split('/').none? { |part| part == '.' || part == '..' || part.downcase == '.git' || part.downcase.start_with?('.ug-') }
end

def lstat_or_nil(path)
  File.lstat(path)
rescue Errno::ENOENT, Errno::ENOTDIR
  nil
end

def validate_home(home)
  fail!('refused home: expected an absolute path') unless home.is_a?(String) && home.start_with?('/') && !home.include?("\0") && !home.end_with?('/')
  fail!('refused home: path escape') if home.split('/').any? { |part| part == '.' || part == '..' }
  st = lstat_or_nil(home)
  fail!("no such home #{home}") if st.nil?
  fail!("refused #{home}: symlink") if st.symlink?
  fail!("refused #{home}: not a folder") unless st.directory?
  home
end

def parse_json(text, label)
  value = JSON.parse(text, object_class: StrictHash, create_additions: false)
  fail!("#{label}: JSON must be an object") unless value.is_a?(Hash)
  plain(value)
rescue DuplicateKey, JSON::ParserError => e
  fail!("#{label}: #{e.message}")
end

def valid_commit?(value)
  value.is_a?(String) && !value.empty? && value.bytesize <= 256 && !value.match?(/[\x00-\x20\x7f]/)
end

def valid_notice?(value)
  value.is_a?(String) && !value.match?(/[\x00-\x1f\x7f]/)
end

def manifest_path(home)
  File.join(home, MANIFEST)
end

def load_manifest(home)
  path = manifest_path(home)
  st = lstat_or_nil(path)
  return nil if st.nil?
  fail!("refused #{path}: symlink") if st.symlink?
  fail!("refused #{path}: not a regular file") unless st.file?
  doc = parse_json(File.binread(path), path)
  fail!("refused #{path}: unknown keys") unless (doc.keys - %w[commit files notices]).empty?
  fail!("refused #{path}: commit is invalid") unless valid_commit?(doc['commit'])
  fail!("refused #{path}: files must be an object") unless doc['files'].is_a?(Hash)
  doc['files'].each do |rel, entry|
    fail!("refused #{path}: unsafe path #{rel.inspect}") unless safe_rel?(rel)
    fail!("refused #{path}: bad entry for #{rel}") unless entry.is_a?(Hash) && (entry.keys - %w[sha256 mode]).empty?
    fail!("refused #{path}: bad sha256 for #{rel}") unless entry['sha256'].is_a?(String) && entry['sha256'].match?(/\A[0-9a-f]{64}\z/)
    fail!("refused #{path}: bad mode for #{rel}") unless %w[0600 0700].include?(entry['mode'])
  end
  fail!("refused #{path}: notices must be strings") unless doc['notices'].is_a?(Array) && doc['notices'].all? { |n| valid_notice?(n) }
  doc
end

def write_manifest(home, commit, files, notices)
  path = manifest_path(home)
  st = lstat_or_nil(path)
  fail!("refused #{path}: symlink") if st && st.symlink?
  fail!("refused #{path}: not a regular file") if st && !st.file?
  doc = {
    'commit' => commit,
    'files' => files.keys.sort.each_with_object({}) { |rel, out| out[rel] = files[rel] },
    'notices' => notices
  }
  tmp = nil
  loop do
    tmp = File.join(home, ".ug-config-state.#{Process.pid}.#{rand(1_000_000_000)}.tmp")
    begin
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |io|
        io.binmode
        io.write(JSON.pretty_generate(doc) + "\n")
        io.flush
        io.fsync
      end
      break
    rescue Errno::EEXIST
      tmp = nil
    end
  end
  File.chmod(0o600, tmp)
  File.rename(tmp, path)
  tmp = nil
ensure
  File.unlink(tmp) if tmp && lstat_or_nil(tmp)
end

def probe(home, rel)
  fail!("unsafe path #{rel.inspect}") unless safe_rel?(rel)
  parts = rel.split('/')
  current = home
  parts[0...-1].each do |part|
    current = File.join(current, part)
    st = lstat_or_nil(current)
    return { exists: false, path: File.join(home, rel) } if st.nil?
    fail!("refused #{rel}: #{current} is a symlink") if st.symlink?
    fail!("refused #{rel}: #{current} is not a folder") unless st.directory?
  end
  path = File.join(home, rel)
  st = lstat_or_nil(path)
  return { exists: false, path: path } if st.nil?
  fail!("refused #{rel}: #{path} is a symlink") if st.symlink?
  fail!("refused #{rel}: #{path} is a folder") if st.directory?
  fail!("refused #{rel}: #{path} is not a regular file") unless st.file?
  bytes = File.binread(path)
  {
    exists: true,
    path: path,
    sha256: Digest::SHA256.hexdigest(bytes),
    mode: format('%04o', st.mode & 0o777)
  }
end

def load_input(io)
  raw = parse_json(io.read, 'compiled input')
  unknown = raw.keys - %w[commit files notices executable]
  fail!("compiled input: unknown key #{unknown.first}") unless unknown.empty?
  fail!('compiled input: commit must be a non-empty revision') unless valid_commit?(raw['commit'])
  fail!('compiled input: files must be an object') unless raw['files'].is_a?(Hash)
  notices = raw.key?('notices') ? raw['notices'] : []
  fail!('compiled input: notices must be strings') unless notices.is_a?(Array) && notices.all? { |n| valid_notice?(n) }
  executable = raw.key?('executable') ? raw['executable'] : []
  fail!('compiled input: executable must be an array') unless executable.is_a?(Array)
  exec_set = {}
  executable.each do |rel|
    fail!("compiled input: unsafe executable path #{rel.inspect}") unless safe_rel?(rel)
    fail!("compiled input: duplicate executable path #{rel}") if exec_set.key?(rel)
    exec_set[rel] = true
  end
  files = {}
  raw['files'].each do |rel, encoded|
    fail!("compiled input: unsafe path #{rel.inspect}") unless safe_rel?(rel)
    fail!("compiled input: #{rel} is not base64 text") unless encoded.is_a?(String)
    begin
      bytes = Base64.strict_decode64(encoded)
    rescue ArgumentError
      fail!("compiled input: #{rel} is not strict base64")
    end
    fail!("compiled input: #{rel} is not canonical base64") unless Base64.strict_encode64(bytes) == encoded
    files[rel] = {
      bytes: bytes,
      sha256: Digest::SHA256.hexdigest(bytes),
      mode: exec_set.key?(rel) ? '0700' : '0600'
    }
  end
  exec_set.each_key do |rel|
    fail!("compiled input: executable path #{rel} is not in files") unless files.key?(rel)
  end
  { commit: raw['commit'], files: files, notices: notices }
end

def classify(rel, desired, old, actual)
  if old
    if !actual[:exists]
      [:conflict, 'missing from placed']
    elsif actual[:sha256] == old['sha256'] && actual[:mode] == old['mode']
      if actual[:sha256] == desired[:sha256] && actual[:mode] == desired[:mode]
        [:unchanged, nil]
      else
        [:write, 'update']
      end
    else
      reason = []
      reason << 'content differs from manifest' if actual[:sha256] != old['sha256']
      reason << "mode is #{actual[:mode]}, not #{old['mode']}" if actual[:mode] != old['mode']
      [:conflict, reason.join(' and ')]
    end
  elsif actual[:exists]
    [:conflict, 'existing file is not in manifest']
  else
    [:write, 'create']
  end
end

def write_file(home, rel, desired, expected = :any)
  parts = rel.split('/')
  current = home
  parts[0...-1].each do |part|
    current = File.join(current, part)
    st = lstat_or_nil(current)
    if st.nil?
      begin
        Dir.mkdir(current, 0o700)
      rescue Errno::EEXIST
        nil
      end
      st = lstat_or_nil(current)
      File.chmod(0o700, current) if st && st.directory? && !st.symlink?
    end
    fail!("refused #{rel}: #{current} is a symlink") if st.nil? || st.symlink?
    fail!("refused #{rel}: #{current} is not a folder") unless st.directory?
  end
  target = File.join(home, rel)
  tmp = nil
  loop do
    tmp = File.join(File.dirname(target), ".ug-config-state.#{Process.pid}.#{rand(1_000_000_000)}.tmp")
    begin
      File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |io|
        io.binmode
        io.write(desired[:bytes])
        io.flush
        io.fsync
      end
      break
    rescue Errno::EEXIST
      tmp = nil
    end
  end
  st = lstat_or_nil(target)
  fail!("refused #{rel}: #{target} is a symlink") if st && st.symlink?
  fail!("refused #{rel}: #{target} is a folder") if st && st.directory?
  fail!("refused #{rel}: #{target} is not a regular file") if st && !st.file?
  if expected == :absent
    fail!("conflict #{rel}: existing file is not in manifest") if st
  elsif expected.is_a?(Hash)
    fail!("conflict #{rel}: destination changed during update") unless st && st.file?
    bytes = File.binread(target)
    actual_mode = format('%04o', st.mode & 0o777)
    unless Digest::SHA256.hexdigest(bytes) == expected['sha256'] && actual_mode == expected['mode']
      fail!("conflict #{rel}: destination changed during update")
    end
  end
  File.chmod(desired[:mode] == '0700' ? 0o700 : 0o600, tmp)
  File.rename(tmp, target)
  tmp = nil
ensure
  File.unlink(tmp) if tmp && lstat_or_nil(tmp)
end

def manifest_entry(desired)
  { 'sha256' => desired[:sha256], 'mode' => desired[:mode] }
end

def run_apply(home, input, old_files)
  desired = input[:files]
  actuals = {}
  (desired.keys + old_files.keys).uniq.each { |rel| actuals[rel] = probe(home, rel) }
  new_files = {}
  conflicts = []
  desired.keys.sort.each do |rel|
    action, reason = classify(rel, desired[rel], old_files[rel], actuals[rel])
    case action
    when :write
      expected = old_files[rel] ? old_files[rel] : :absent
      write_file(home, rel, desired[rel], expected)
      new_files[rel] = manifest_entry(desired[rel])
    when :unchanged
      new_files[rel] = manifest_entry(desired[rel])
    else
      new_files[rel] = old_files[rel] if old_files[rel]
      conflicts << [rel, reason]
    end
  end
  (old_files.keys - desired.keys).sort.each do |rel|
    actual = actuals[rel]
    if actual[:exists] && actual[:sha256] == old_files[rel]['sha256'] && actual[:mode] == old_files[rel]['mode']
      current = probe(home, rel)
      if current[:exists] && current[:sha256] == old_files[rel]['sha256'] && current[:mode] == old_files[rel]['mode']
        File.unlink(current[:path])
      end
    end
  end
  write_manifest(home, input[:commit], new_files, input[:notices])
  conflicts.each do |rel, reason|
    $stderr.puts "agent-unpack: conflict #{rel}: #{reason}; accept it with agent-unpack --compiled --accept #{rel}"
  end
  conflicts.empty?
end

def run_accept(home, input, old_files)
  rel = input[:accept_path]
  fail!("refused --accept #{rel.inspect}: unsafe path") unless safe_rel?(rel)
  fail!("refused --accept #{rel}: not in compiled files") unless input[:files].key?(rel)
  probe(home, rel)
  write_file(home, rel, input[:files][rel], :any)
  new_files = old_files.dup
  new_files[rel] = manifest_entry(input[:files][rel])
  write_manifest(home, input[:commit], new_files, input[:notices])
  true
end

def run_adopt_preview(home, input, old_files)
  desired = input[:files]
  actuals = {}
  (desired.keys + old_files.keys).uniq.each { |rel| actuals[rel] = probe(home, rel) }
  lines = []
  desired.keys.sort.each do |rel|
    action, reason = classify(rel, desired[rel], old_files[rel], actuals[rel])
    case action
    when :write then lines << "#{reason} #{rel}"
    when :conflict then lines << "adopt #{rel}: #{reason}"
    end
  end
  (old_files.keys - desired.keys).sort.each do |rel|
    actual = actuals[rel]
    if actual[:exists] && actual[:sha256] == old_files[rel]['sha256'] && actual[:mode] == old_files[rel]['mode']
      lines << "remove #{rel}"
    elsif actual[:exists]
      lines << "keep #{rel}: content differs from manifest"
    end
  end
  lines.each { |line| puts line }
  true
end

def run_check(home)
  path = manifest_path(home)
  st = lstat_or_nil(path)
  return true if st.nil?
  manifest = load_manifest(home)
  lines = []
  manifest['files'].keys.sort.each do |rel|
    entry = manifest['files'][rel]
    begin
      actual = probe(home, rel)
      if !actual[:exists]
        lines << "the compiled config #{rel} is missing (manifest commit #{manifest['commit']}); run ug-sync or accept it with agent-unpack --compiled --accept #{rel}"
      elsif actual[:sha256] != entry['sha256'] && actual[:mode] != entry['mode']
        lines << "the compiled config #{rel} differs from the manifest (commit #{manifest['commit']}) and has mode #{actual[:mode]}, not #{entry['mode']}; accept it with agent-unpack --compiled --accept #{rel}"
      elsif actual[:sha256] != entry['sha256']
        lines << "the compiled config #{rel} differs from the manifest (commit #{manifest['commit']}); accept it with agent-unpack --compiled --accept #{rel}"
      elsif actual[:mode] != entry['mode']
        lines << "the compiled config #{rel} has mode #{actual[:mode]}, not #{entry['mode']} (manifest commit #{manifest['commit']}); accept it with agent-unpack --compiled --accept #{rel}"
      end
    rescue StateError => e
      lines << "the compiled config #{rel} cannot be checked: #{e.message}"
    end
  end
  drift = !lines.empty?
  manifest['notices'].each { |notice| lines << notice }
  lines.each { |line| puts line }
  !drift
end

def plain(value)
  case value
  when Hash
    value.each_with_object({}) { |(key, item), out| out[key] = plain(item) }
  when Array
    value.map { |item| plain(item) }
  else
    value
  end
end

def parse_args(argv)
  home = nil
  mode = :apply
  compiled = false
  accept = nil
  action = nil
  args = argv.dup
  until args.empty?
    arg = args.shift
    case arg
    when '--compiled'
      fail!('--check cannot be combined with --compiled') if mode == :check
      compiled = true
    when '--adopt'
      fail!('only one of --adopt and --accept is allowed') if action
      action = :adopt
    when '--accept'
      fail!('only one of --adopt and --accept is allowed') if action
      accept = args.shift
      fail!('missing path for --accept') if accept.nil? || accept.empty?
      action = :accept
    when '--check'
      fail!('--check cannot be combined with --compiled') if compiled || action
      mode = :check
    else
      fail!("unknown argument #{arg}") if arg.start_with?('-')
      fail!('home was given twice') if home
      home = arg
    end
  end
  fail!('usage: config-state.rb <home> --compiled [--adopt|--accept PATH] | --check') if home.nil?
  fail!('missing --compiled') if mode != :check && !compiled
  mode = action if action
  if mode == :accept
    fail!('missing path for --accept') if accept.nil?
  end
  [home, mode, accept]
end

begin
  home, mode, accept_path = parse_args(ARGV)
  validate_home(home)
  if mode == :check
    exit(run_check(home) ? 0 : 1)
  end
  input = load_input($stdin)
  input[:accept_path] = accept_path
  manifest = load_manifest(home)
  old_files = manifest ? manifest['files'] : {}
  ok = case mode
       when :adopt
         run_adopt_preview(home, input, old_files)
       when :accept
         run_accept(home, input, old_files)
       else
         run_apply(home, input, old_files)
       end
  exit(ok ? 0 : 1)
rescue StateError => e
  $stderr.puts "agent-unpack: #{e.message}"
  exit 1
end
