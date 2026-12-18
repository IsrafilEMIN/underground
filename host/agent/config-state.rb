#!/usr/bin/env ruby
require 'base64'
require 'digest'
require 'json'
require 'yaml'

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
NATIVE_TOKEN_RE = /\Anative-[0-9a-f]{64}\z/.freeze
MODEL_LIMIT_TARGETS = {
  '.omp/agent/models.yml' => :yaml,
  '.config/opencode/opencode.jsonc' => :json
}.freeze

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

def positive_integer(value)
  value if value.is_a?(Integer) && value.positive?
end

def parse_limits_doc(bytes, kind)
  return nil unless bytes.is_a?(String)
  text = bytes.dup.force_encoding(Encoding::UTF_8)
  return nil unless text.valid_encoding?
  value = kind == :yaml ? YAML.safe_load(text, [], [], false) : JSON.parse(text, object_class: StrictHash, create_additions: false)
  value.is_a?(Hash) ? value : nil
rescue Psych::Exception, JSON::ParserError, DuplicateKey, EncodingError, ArgumentError
  nil
end

def strata_model_limits(doc, kind)
  return {} unless doc.is_a?(Hash) && doc['providers'].is_a?(Hash)
  strata = doc['providers']['strata']
  models = strata.is_a?(Hash) ? strata['models'] : nil
  limits = {}
  if kind == :yaml && models.is_a?(Array)
    models.each do |entry|
      next unless entry.is_a?(Hash) && entry['id'].is_a?(String) && !entry['id'].empty?
      limits["strata/#{entry['id']}"] = [positive_integer(entry['contextWindow']), positive_integer(entry['maxTokens'])]
    end
  elsif kind == :json && models.is_a?(Hash)
    models.each do |id, entry|
      next unless id.is_a?(String) && !id.empty?
      limit = entry.is_a?(Hash) && entry['limit'].is_a?(Hash) ? entry['limit'] : {}
      limits["strata/#{id}"] = [positive_integer(limit['context']), positive_integer(limit['output'])]
    end
  end
  limits
end

def model_limit_notices(notices)
  Array(notices).map do |notice|
    next unless notice.is_a?(String)
    match = notice.match(/\Amodel limit (strata\/\S+) (contextWindow|maxTokens)=([1-9][0-9]*|unset) \((models\.yml|engine)\)\z/)
    next unless match
    [match[1], match[2], match[3] == 'unset' ? nil : match[3].to_i, match[4]]
  end.compact
end

def model_limit_lines(desired, actuals, notices)
  entries = model_limit_notices(notices)
  return [] if entries.empty?
  lines = []
  MODEL_LIMIT_TARGETS.each do |rel, kind|
    file = desired[rel]
    actual = actuals[rel]
    next unless file.is_a?(Hash) && actual.is_a?(Hash) && actual[:exists] && actual[:bytes].is_a?(String)
    desired_doc = parse_limits_doc(file[:bytes], kind)
    actual_doc = parse_limits_doc(actual[:bytes], kind)
    next if desired_doc.nil? || actual_doc.nil?
    desired_limits = strata_model_limits(desired_doc, kind)
    actual_limits = strata_model_limits(actual_doc, kind)
    entries.each do |model, field, value, source|
      next unless desired_limits.key?(model)
      old = actual_limits.fetch(model, [nil, nil])[field == 'contextWindow' ? 0 : 1]
      next if old == value
      line = "model limit #{rel} #{model} #{field}=#{old || 'unset'} -> #{value || 'unset'} (#{source})"
      lines << line unless lines.include?(line)
    end
  end
  lines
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
  fail!("refused #{path}: unknown keys") unless (doc.keys - %w[commit files notices native]).empty?
  fail!("refused #{path}: native must be true") if doc.key?('native') && doc['native'] != true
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

def write_manifest(home, commit, files, notices, native = false)
  path = manifest_path(home)
  st = lstat_or_nil(path)
  fail!("refused #{path}: symlink") if st && st.symlink?
  fail!("refused #{path}: not a regular file") if st && !st.file?
  doc = {
    'commit' => commit,
    'files' => files.keys.sort.each_with_object({}) { |rel, out| out[rel] = files[rel] },
    'notices' => notices
  }
  doc['native'] = true if native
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
  actual = {
    exists: true,
    path: path,
    sha256: Digest::SHA256.hexdigest(bytes),
    mode: format('%04o', st.mode & 0o777)
  }
  actual[:bytes] = bytes if MODEL_LIMIT_TARGETS.key?(rel)
  actual
end

def load_input(io)
  raw = parse_json(io.read, 'compiled input')
  unknown = raw.keys - %w[commit files notices executable native]
  fail!("compiled input: unknown key #{unknown.first}") unless unknown.empty?
  native = raw.key?('native') ? raw['native'] : false
  fail!('compiled input: native must be true or false') unless native == true || native == false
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
  { commit: raw['commit'], files: files, notices: notices, native: native }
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

def write_file(home, rel, desired, expected = :any, created_dirs = nil)
  parts = rel.split('/')
  current = home
  parts[0...-1].each do |part|
    current = File.join(current, part)
    st = lstat_or_nil(current)
    if st.nil?
      made = false
      begin
        Dir.mkdir(current, 0o700)
        made = true
      rescue Errno::EEXIST
        nil
      end
      created_dirs << current if made && created_dirs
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
  File.chmod(desired[:mode].to_i(8), tmp)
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
  rels = desired.keys.sort
  actions = {}
  rels.each { |rel| actions[rel] = classify(rel, desired[rel], old_files[rel], actuals[rel]) }
  writes = desired.select { |rel, _| actions[rel][0] == :write }
  model_limit_lines(writes, actuals, input[:notices]).each { |line| puts line }
  new_files = {}
  conflicts = []
  rels.each do |rel|
    action, reason = actions[rel]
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
  lines.concat(model_limit_lines(desired, actuals, input[:notices]))
  lines.each { |line| puts line }
  true
end

def native_preflight(home, desired, old_files)
  actuals = {}
  (desired.keys + old_files.keys).uniq.sort.each { |rel| actuals[rel] = probe(home, rel) }
  actions = {}
  desired.keys.sort.each do |rel|
    old = old_files[rel]
    actual = actuals[rel]
    actions[rel] = if old
      classify(rel, desired[rel], old, actual)
    elsif !actual[:exists]
      [:write, 'create']
    elsif actual[:sha256] == desired[rel][:sha256] && actual[:mode] == desired[rel][:mode]
      [:adopt, nil]
    else
      [:conflict, 'existing file is not in manifest']
    end
  end
  orphans = (old_files.keys - desired.keys).sort.select { |rel| actuals[rel][:exists] }
  { actuals: actuals, actions: actions, orphans: orphans }
end

def native_migration_token(home, input, actuals)
  desired = input[:files]
  files = desired.keys.sort.map do |rel|
    { 'path' => rel, 'sha256' => desired[rel][:sha256], 'mode' => desired[rel][:mode] }
  end
  observed = actuals.keys.sort.map do |rel|
    actual = actuals[rel]
    if actual[:exists]
      { 'path' => rel, 'exists' => true, 'sha256' => actual[:sha256], 'mode' => actual[:mode] }
    else
      { 'path' => rel, 'exists' => false }
    end
  end
  path = manifest_path(home)
  st = lstat_or_nil(path)
  manifest = st ? { 'sha256' => Digest::SHA256.hexdigest(File.binread(path)), 'mode' => format('%04o', st.mode & 0o777) } : nil
  doc = {
    'version' => 1,
    'desired' => { 'commit' => input[:commit], 'notices' => input[:notices], 'files' => files },
    'observed' => observed,
    'manifest' => manifest
  }
  "native-#{Digest::SHA256.hexdigest(JSON.generate(doc))}"
end

def rollback_native(home, applied, prior, desired, created_dirs)
  failures = []
  applied.reverse_each do |rel|
    begin
      if prior[rel]
        write_file(home, rel, prior[rel], manifest_entry(desired[rel]), created_dirs)
      else
        actual = probe(home, rel)
        fail!("#{rel} changed after write") unless actual[:exists] && actual[:sha256] == desired[rel][:sha256] && actual[:mode] == desired[rel][:mode]
        File.unlink(actual[:path])
      end
    rescue StandardError => e
      failures << "#{rel}: #{e.message}"
    end
  end
  created_dirs.reverse_each do |dir|
    begin
      Dir.rmdir(dir)
    rescue SystemCallError
      nil
    end
  end
  failures
end

def run_native(home, input, old_files, token)
  if token && !token.match?(NATIVE_TOKEN_RE)
    fail!("refused --accept #{token.inspect}: native packages accept only a single native-<64hex> migration token, not a per-path accept; preview with ug-sync --adopt and accept with ug-sync --accept native-<64hex>")
  end
  desired = input[:files]
  plan = native_preflight(home, desired, old_files)
  actuals = plan[:actuals]
  actions = plan[:actions]
  if token
    expected = native_migration_token(home, input, actuals)
    unless token == expected
      fail!("refused --accept #{token}: stale or wrong native migration token; preview again with ug-sync --adopt and accept with ug-sync --accept native-<64hex>")
    end
  else
    conflicts = desired.keys.sort.select { |rel| actions[rel][0] == :conflict }
    unless conflicts.empty?
      conflicts.each { |rel| $stderr.puts "agent-unpack: conflict #{rel}: #{actions[rel][1]}" }
      $stderr.puts 'agent-unpack: preview the migration with ug-sync --adopt, then accept its native token with ug-sync --accept native-<64hex>'
      return false
    end
  end
  write_rels = desired.keys.sort.select { |rel| actions[rel][0] == :write || (token && actions[rel][0] == :conflict) }
  prior = {}
  created_dirs = []
  applied = []
  limit_lines = []
  begin
    expectations = {}
    write_rels.each do |rel|
      actual = actuals[rel]
      expectations[rel] = actual[:exists] ? { 'sha256' => actual[:sha256], 'mode' => actual[:mode] } : :absent
      prior[rel] = actual[:exists] ? { bytes: File.binread(actual[:path]), mode: actual[:mode] } : nil
    end
    writes = desired.select { |rel, _| write_rels.include?(rel) }
    limit_lines = model_limit_lines(writes, actuals, input[:notices])
    write_rels.each do |rel|
      write_file(home, rel, desired[rel], expectations[rel], created_dirs)
      applied << rel
    end
    new_files = {}
    desired.keys.sort.each { |rel| new_files[rel] = manifest_entry(desired[rel]) }
    write_manifest(home, input[:commit], new_files, input[:notices], true)
  rescue StandardError => e
    failures = rollback_native(home, applied, prior, desired, created_dirs)
    message = e.is_a?(StateError) ? e.message : "native write failed (#{e.class}: #{e.message})"
    if failures.empty?
      message += applied.empty? ? '; no files changed' : '; earlier writes rolled back'
    else
      message += "; rollback incomplete: #{failures.join('; ')}"
    end
    raise StateError, message
  end
  limit_lines.each { |line| puts line }
  plan[:orphans].each do |rel|
    $stderr.puts "agent-unpack: orphaned former managed file #{rel}; left in place because native outputs are never deleted silently"
  end
  true
end

def run_native_adopt_preview(home, input, old_files)
  desired = input[:files]
  plan = native_preflight(home, desired, old_files)
  actuals = plan[:actuals]
  actions = plan[:actions]
  lines = []
  desired.keys.sort.each do |rel|
    action, reason = actions[rel]
    case action
    when :write then lines << "#{reason} #{rel}"
    when :adopt then lines << "adopt #{rel}: identical content and mode"
    when :conflict then lines << "adopt #{rel}: #{reason}"
    end
  end
  plan[:orphans].each do |rel|
    lines << "orphan #{rel}: no longer in compiled output; left in place"
  end
  lines.concat(model_limit_lines(desired, actuals, input[:notices]))
  lines << "accept #{native_migration_token(home, input, actuals)}"
  lines.each { |line| puts line }
  true
end

def run_check(home)
  path = manifest_path(home)
  st = lstat_or_nil(path)
  return true if st.nil?
  manifest = load_manifest(home)
  native = manifest['native'] == true
  hint = native ? 'preview drift with ug-sync --adopt and accept the migration with ug-sync --accept native-<64hex>' : nil
  lines = []
  manifest['files'].keys.sort.each do |rel|
    entry = manifest['files'][rel]
    begin
      actual = probe(home, rel)
      if !actual[:exists]
        lines << "the compiled config #{rel} is missing (manifest commit #{manifest['commit']}); #{hint || "run ug-sync or accept it with agent-unpack --compiled --accept #{rel}"}"
      elsif actual[:sha256] != entry['sha256'] && actual[:mode] != entry['mode']
        lines << "the compiled config #{rel} differs from the manifest (commit #{manifest['commit']}) and has mode #{actual[:mode]}, not #{entry['mode']}; #{hint || "accept it with agent-unpack --compiled --accept #{rel}"}"
      elsif actual[:sha256] != entry['sha256']
        lines << "the compiled config #{rel} differs from the manifest (commit #{manifest['commit']}); #{hint || "accept it with agent-unpack --compiled --accept #{rel}"}"
      elsif actual[:mode] != entry['mode']
        lines << "the compiled config #{rel} has mode #{actual[:mode]}, not #{entry['mode']} (manifest commit #{manifest['commit']}); #{hint || "accept it with agent-unpack --compiled --accept #{rel}"}"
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
  ok = if input[:native]
         case mode
         when :adopt
           run_native_adopt_preview(home, input, old_files)
         when :accept
           run_native(home, input, old_files, accept_path)
         else
           run_native(home, input, old_files, nil)
         end
       else
         case mode
         when :adopt
           run_adopt_preview(home, input, old_files)
         when :accept
           run_accept(home, input, old_files)
         else
           run_apply(home, input, old_files)
         end
       end
  exit(ok ? 0 : 1)
rescue StateError => e
  $stderr.puts "agent-unpack: #{e.message}"
  exit 1
end
