#!/bin/bash

t_70_6() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json ask 'on call' owner)"
  sv_engine_rb
  /usr/bin/ruby -rjson - "$SV_T" "$SV_COMMIT" "$UG_REPO_ROOT/core/lib" <<'RUBY' || fail 'live and interrupted calls have the same status'
require 'open3'
require 'fileutils'
root, commit, lib = ARGV
dir = File.join(ENV.fetch('SV_OWNER_HOME'), '.local/state/underground/services')
FileUtils.mkdir_p(dir)
File.write(File.join(dir, 'ask.json'), JSON.generate('format' => 1, 'name' => 'ask', 'pending' => { 'attempt' => 1 }))
status = lambda do
  out, err, rc = Open3.capture3('/usr/bin/ruby', '-r', "#{root}/etc.rb", '-I', lib, "#{root}/engine.rb", commit, 'ask')
  abort err unless rc.success?
  doc = JSON.parse(out)
  [doc.fetch('facts').find { |f| f['name'] == 'service ask completion' }.fetch('text'),
   doc.fetch('problems').map { |p| p['id'] }]
end
File.open(File.join(dir, 'ask.lock'), 'w', 0600) do |f|
  f.flock(File::LOCK_EX)
  abort unless status.call == ['in progress', []]
end
abort unless status.call == ['pending', ['service:ask']]
RUBY
}

t_70_5() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json ask 'on call' agent)"
  : >"$SV_ST/pending-action"
  sv_engine_run "$SV_COMMIT" ask
  /usr/bin/ruby -rjson -e '
    doc = JSON.parse(ARGV.fetch(0))
    facts = doc.fetch("facts").map { |f| f.values_at("name", "text") }.to_h
    abort unless facts["service ask completion"] == "pending" && facts["service ask attempts"] == "2"
    abort unless doc.fetch("problems").any? { |p| p["id"] == "service:ask" && p["text"].include?("effect uncertain") }
  ' "$sv_engine_out" || fail 'agent on-call uncertainty is absent from sync status'
  /bin/rm -f "$SV_ST/pending-action"
  sv_engine_run "$SV_COMMIT" ask
  /usr/bin/ruby -rjson -e '
    doc = JSON.parse(ARGV.fetch(0))
    abort unless doc.fetch("problems").empty? && doc.fetch("facts").none? { |f| f["text"] == "pending" }
  ' "$sv_engine_out" || fail 'confirmed agent action still reports a problem'
}

t_70_3() {
  /usr/bin/ruby - "$UG_REPO_ROOT/tests/proof-drivers/boot-registration.rb" <<'RUBY' || fail 'boot registration accepted a login-only, disabled or mismatched job'
require ARGV.fetch(0)
label = 'example.boot'
user = 'service'
program = '/opt/example/service'
plist = { 'Label' => label, 'UserName' => user, 'RunAtLoad' => true, 'ProgramArguments' => [program] }
job = "path = /Library/LaunchDaemons/#{label}.plist\nprogram = #{program}\nusername = #{user}\n"
check = lambda do |definition, loaded, overrides, expected|
  code, problem, action = BootRegistration.inspect_job(label, user, [program], definition, loaded, overrides)
  abort "expected #{expected}, got #{code}" unless code == expected
  abort 'missing diagnostic' if code != 0 && (problem.to_s.empty? || action.to_s.empty?)
end
check.call(plist, job, '"example.boot.other" => disabled', 0)
check.call(plist, job, '"example.boot" => disabled', 76)
check.call(plist.merge('Disabled' => true), job, '"example.boot" => enabled', 0)
check.call(plist.merge('Disabled' => true), job, '', 76)
args = [program, '--config', '/opt/example/host.yml']
full = job + "arguments = {\n\t#{args.join("\n\t")}\n}\n"
with_args = plist.merge('ProgramArguments' => args)
abort unless BootRegistration.inspect_job(label, user, args, with_args, full, '').first == 0
abort unless BootRegistration.inspect_job(label, user, args, with_args, full.sub('host.yml', 'old.yml'), '').first == 76
abort unless BootRegistration.inspect_job(label, user, args, plist, full, '').first == 77
check.call(plist.merge('RunAtLoad' => false), job, '', 76)
check.call(plist.merge('UserName' => 'root'), job, '', 77)
check.call(plist, job.sub('LaunchDaemons', 'LaunchAgents'), '', 76)
check.call(plist, job.sub('username = service', 'username = root'), '', 76)
check.call(plist, job.sub(program, '/opt/example/old'), '', 76)
RUBY
  local code=0 result
  result=$(/usr/bin/ruby "$UG_REPO_ROOT/tests/proof-drivers/boot-registration.rb" \
    "example.absent.$$.${RANDOM}" "$(id -un)" /bin/false) || code=$?
  assert_eq 76 "$code" 'absence of the requested system job is not a pass'
  assert_contains '"exit":76' "$result" 'missing registration reports structured status'
}
