#!/bin/bash
# C04.80 narrow_data_subdir_rw_outside_release
# Usage: as the installed agent after ug-sync enables a tool with a narrow state root,
# run UG_PROOF_ROOT=/opt/underground tests/proof-drivers/c04-runtime.bash
# Exercise the runner's profile on the device, not the service or its live jobs.
set -uo pipefail
proof='C04.80 narrow_data_subdir_rw_outside_release'
skip() { printf 'skip %s: %s; external proof trigger: as the installed non-root agent run UG_PROOF_ROOT=/opt/underground tests/proof-drivers/c04-runtime.bash after ug-sync\n' "$proof" "$1"; exit 77; }
[[ $(uname -s) == Darwin ]] || skip 'requires macOS'
[[ $EUID != 0 ]] || skip 'run as the installed agent, not root'
root=${UG_PROOF_ROOT:-/opt/underground}
[[ $root == /* && -r $root && -x $root/bin/ug-run && -r $root/bin/ug-run && -d $root/config/current && -r $root/config/current && -r $root/config/services-agent.json ]] || skip 'requires a readable active installation'
[[ -x /usr/bin/sandbox-exec ]] || skip 'sandbox-exec is unavailable'
lib=$root/lib
result=$(/usr/bin/ruby -I "$lib" -rservices -rfind - "$root" <<'RUBY'
def skip(reason)
  puts reason
  exit 77
end

def controlled(path, owner)
  st = File.lstat(path)
  st.uid == owner && !st.symlink? && (st.mode & 0o022).zero? && !File.writable?(path)
end

root = File.expand_path(ARGV.first)
agent = Etc.getpwuid(Process.euid)
begin
  doc = UG::Services::Runner.load_manifest(root, 'agent')
  skip 'not the installed agent' unless doc['account']['name'] == agent.name
  owner = Etc.getpwnam(doc['account'].fetch('owner')).uid
  skip 'requires distinct owner and agent accounts' if owner == agent.uid
  states = Array(doc.dig('writable', 'state'))
  entry = doc['services'].find do |s|
    next unless s['as'] == 'agent' && s['enabled'] == true && !s['held']
    program = Array(s['argv']).first.to_s
    match = %r{\A#{Regexp.escape(root)}/tools/([a-z0-9][a-z0-9._-]*)/[^/]+/}.match(program)
    match && File.executable?(program) && states.any? { |p| p.start_with?(".local/state/ug-data/#{match[1]}/") }
  end
  skip 'requires an enabled agent tool with declared state' unless entry
  program = entry['argv'].first
  dir = File.join(root, 'tools', program.delete_prefix(root + '/tools/').split('/').first)
  version = File.readlink(File.join(dir, 'current'))
  skip 'requires a versioned release' unless UG::Services::VERSION_RE.match?(version) && version != '..'
  release = File.join(dir, version)
  skip 'requires root-controlled release parents' unless [root, File.join(root, 'tools'), dir, release].all? { |p| controlled(p, 0) && File.directory?(p) }
  binary = File.realpath(program)
  skip 'program is not in the selected release' unless binary.start_with?(File.realpath(release) + '/') && File.file?(binary)
  Find.find(release, ignore_error: false) do |path|
    st = File.lstat(path)
    skip 'requires root-controlled release files and folders' unless controlled(path, 0)
    next if st.directory?
    skip 'requires release files with mode 555 or 444' unless st.file? && [0o555, 0o444].include?(st.mode & 0o7777)
  end
rescue UG::Error, SystemCallError, ArgumentError, KeyError => e
  skip "installation is not ready (#{e.class})"
end
runner = UG::Services::Runner.new(root, doc, 'agent')
confine = runner.confinement_for(entry, agent.dir)
state = confine.fetch('env').fetch('HOME')
unless File.directory?(state)
  skip 'the declared state folder is not provisioned' unless File.basename(state).match?(/\Aproof-[0-9a-f]{32}\z/)
  FileUtils.mkdir_p(state, mode: 0700)
  at_exit { Dir.rmdir(state) }
end
state = File.realpath(state)
abort 'state is inside the installation' if state == File.realpath(root) || state.start_with?(File.realpath(root) + '/')
probe = <<~'PROBE'
  require 'tempfile'
  begin
    Tempfile.create('ug-outside-', '..') { abort 'undeclared sibling writable' }
  rescue Errno::EPERM, Errno::EACCES
  end
  require 'tempfile'
  Tempfile.create('ug-c04-', '.') do |file|
    file.write('narrow')
    file.rewind
    abort 'sentinel read failed' unless file.read == 'narrow'
  end
PROBE
ok = system({'PATH' => '/usr/bin:/bin'}, confine.fetch('sandbox'), '-p', confine.fetch('profile'),
            '/usr/bin/ruby', '-e', probe, chdir: state, unsetenv_others: true)
abort 'sandboxed state write/read failed' unless ok
RUBY
) || {
  rc=$?
  [[ $rc != 77 ]] || skip "$result"
  printf 'FAIL %s: runtime assertions failed\n' "$proof" >&2
  exit 1
}
printf 'PASS %s\n' "$proof"
