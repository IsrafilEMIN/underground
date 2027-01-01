# shellcheck shell=bash

ps_proof_serve_live_check() {
  # Ask the installed guard about the active port without claiming any handlers.
  "$PS_RUBY" -I "$PS_FOLDER/lib" -rservices -e '
    port = Integer(ARGV[1])
    engine = UG::Services::Engine.new({"proxy_port" => port}, nil, nil)
    state, conflict = engine.route_port_check(ARGV[0], port, {})
    exit 1 unless state && conflict == "port #{port} has other serve handlers"
  ' "$PS_SERVE_TAILSCALE" "$PS_SERVE_PORT" || ps_die 'the guard did not reject the occupied port' 1
  ps_serve_route_on_ok || ps_die 'Serve changed during the ownership check' 1
  ps_ok 'the installed guard refused an unowned port; the test page and existing routes are unchanged'
}

ps_proof_locked_sync() {
  # The helper holds services.lock. Wait for a complete automatic sync attempt.
  "$PS_RUBY" -rjson -ropen3 -e '
    root, host, published, target = ARGV
    clock = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    sync = File.open("#{root}/owner/sync.lock", File::RDWR | File::CREAT, 0o600)
    lock_deadline = clock.call + 30
    until sync.flock(File::LOCK_EX | File::LOCK_NB)
      abort "no sync lock" if clock.call >= lock_deadline
      sleep 0.1
    end
    job = lambda do
      text, status = Open3.capture2("/bin/launchctl", "print", target)
      abort "cannot read sync job" unless status.success?
      running = text.match?(/^\s*(?:state = running|pid = [1-9]\d*)$/)
      code = text[/^\s*last exit (?:code|status) = (\d+)/, 1]
      [Integer(text[/^\s*runs = (\d+)/, 1]), running, code]
    end
    begin
      snapshot = File.read(published)
      before = job.call.first
    ensure
      sync.flock(File::LOCK_UN)
      sync.close
    end
    deadline = clock.call + 30
    loop do
      runs, running, code = job.call
      break if runs > before && !running && code == "75"
      abort "no busy sync exit" if clock.call >= deadline
      sleep 0.5
    end
    abort "busy sync changed status" unless File.read(published) == snapshot
    %w[services.state.json services.applied.json].each do |name|
      File.open("#{root}/owner/#{name}", File::RDONLY | File::NOFOLLOW) do |f|
        st = f.stat
        abort "unexpected proof state" unless st.file? && st.uid == Process.uid && st.nlink == 1 && (st.mode & 07777) == 0600
        begin
          f.chmod(0000)
          out, status = Open3.capture2("#{root}/bin/ug-switch", "--config", host, "--json", "status")
          abort "unreadable #{name} was not refused" unless status.exitstatus == 77 && JSON.parse(out)["id"] == "services-unsafe"
        ensure
          f.chmod(0600)
        end
      end
    end
  ' "$PS_FOLDER" "$PS_INSTALLED_HOST" "$PS_PUBLISHED" "gui/$PS_OWNER_UID/underground.sources" ||
    ps_die 'busy sync or unreadable service state check failed' 1
  ps_owner_loaded ptick || ps_die 'ptick stopped during the state checks' 1
  ps_ok 'busy sync returned 75 without changing status; unreadable state files were refused and ptick stayed loaded'
}

ps_proof_invalid_push() {
  ps_step 'Proof: invalid services.yml keeps the previous delivery and reports the cause'
  local path=$PS_CHECKOUT/services.yml
  printf 'format: 2\nservices: []\n' >"$path"
  ps_commit_push 'proof: unsupported service format'
  ps_wait_status_message "$PS_INITIAL_COMMIT" services-invalid 'services.yml: format must be 1' 60 ||
    ps_die 'invalid service format was not reported against the last good delivery' 1
  ps_expect_eq "$PS_INITIAL_COMMIT" "$(/usr/bin/readlink "$PS_FOLDER/config/current")" 'invalid push kept current'
  ps_expect_eq '' "$(ps_owner_enabled_list)" 'invalid push left services off'
  ps_check_applied_empty
  ps_switch_capture status
  ps_expect_eq 0 "$PS_SWITCH_RC" 'switch status after invalid push'
  ps_expect_eq "$PS_INITIAL_COMMIT" "$(ps_json_scalar "$PS_WORK/switch.json" commit)" 'switch kept the previous commit'
  "$PS_RUBY" -rjson -e '
    events = File.readlines(ARGV.fetch(0)).map { |line| JSON.parse(line) }
    errors = events.select { |ev| ev["event"] == "begin" && ev["id"] == "services-invalid" }
    exit 1 unless errors.size == 1 && errors.first["text"] == "services.yml: format must be 1" &&
      errors.first["do"] == "correct services.yml and run the sync again"
  ' "$PS_WORK/alert-capture.jsonl" || ps_die 'expected one local services-invalid alert with cause and action' 1
  ps_git -C "$PS_CHECKOUT" show "$PS_INITIAL_COMMIT:services.yml" >"$path"
  ps_commit_push 'proof: restore valid service declarations'
  ps_wait_status_ok "$PS_LAST_COMMIT" 60
  PS_INITIAL_COMMIT=$PS_LAST_COMMIT
  ps_expect_eq "$PS_INITIAL_COMMIT" "$(/usr/bin/readlink "$PS_FOLDER/config/current")" 'revert delivered'
  ps_ok 'invalid services refused, previous delivery retained, one alert captured and recovery confirmed'
}

ps_proof_protection() {
  ps_step 'Proof: agent cannot write, replace, rename or delete installed commands and libraries'
  local result entries count
  entries=$(proof_manifest_entries "$PS_REPO") || ps_die 'cannot read the install manifest' 77
  count=$(proof_manifest_count "$PS_REPO") || ps_die 'cannot read the install manifest' 77
  result=$(ps_agent_ssh "/usr/bin/ruby - $(ps_shq "$PS_FOLDER") $PS_ACCOUNT_UID $(ps_shq "$entries")" <<'RUBY'
require 'digest'
require 'tmpdir'
root = ARGV.fetch(0)
abort 'wrong agent identity' unless Process.uid == Integer(ARGV.fetch(1)) && Process.uid != 0
abort 'unexpected installation path' unless File.realpath(root) == root
files = ARGV.fetch(2).split.map do |item|
  rel, mode = item.split(':', 2)
  [rel, Integer(mode, 8)]
end
abort 'empty install manifest' if files.empty?

def protected_stat(path, mode)
  st = File.lstat(path)
  acl = IO.popen(['/bin/ls', '-lde', path], &:read)
  abort "unsafe permissions: #{path}" unless $?.success? && !acl.include?(' allow ') && st.uid.zero? &&
    (st.mode & 07777) == mode && !File.writable?(path) &&
    (mode == 0755 ? st.directory? : st.file? && st.nlink == 1)
  st
end

def refused(operation, path)
  yield
  abort "agent could #{operation} #{path}"
rescue Errno::EACCES, Errno::EPERM
  # Any other failure (including a cross-device rename) is not proof.
end

snapshot = lambda do
  [root, "#{root}/bin", "#{root}/lib"].each { |p| protected_stat(p, 0755) }
  files.map do |rel, mode|
    path = File.join(root, rel)
    st = protected_stat(path, mode)
    [path, st.ino, st.ctime, Digest::SHA256.file(path).hexdigest]
  end
end
before = snapshot.call
Dir.mktmpdir('proof-service-', Dir.home) do |dir|
  copy = File.join(dir, 'copy')
  File.write(copy, 'proof')
  before.each do |path, *_|
    refused('write', path) { File.open(path, File::WRONLY | File::NOFOLLOW) { } }
    refused('replace', path) { File.rename(copy, path) }
    refused('rename', path) { File.rename(path, File.join(dir, 'moved')) }
    refused('delete', path) { File.unlink(path) }
  end
end
abort 'installed files changed' unless before == snapshot.call
puts "#{before.size * 4} permission refusals; #{before.size} installed files unchanged"
RUBY
  ) || ps_die 'agent protection checks failed' 1
  ps_expect_eq "$((count * 4)) permission refusals; $count installed files unchanged" "$result" 'installed file protections'
  ps_ok "$result"
}
