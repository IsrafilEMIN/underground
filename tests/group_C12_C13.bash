# shellcheck shell=bash

p64_native_validator_fixture() {
  TMPDIR=/private/tmp ct_sync_fixture
  mkdir -p "$CT_ROOT/tools" || fail 'cannot make the native validator tool store'
  chmod 755 "$CT_ROOT/tools" || fail 'cannot open the native validator tool store'
  local sha_a sha_b sha_c
  sha_a=$(printf 'a%.0s' {1..64})
  sha_b=$(printf 'b%.0s' {1..64})
  sha_c=$(printf 'c%.0s' {1..64})
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  omp-native:
    tool: omp
    program: bin/omp
    args: [validate]
    seconds: 10
  opencode-native:
    tool: opencode
    program: bin/opencode
    args: [validate]
    seconds: 10
  hermes-native:
    tool: hermes
    program: bin/hermes
    args: [validate]
    seconds: 10
YAML
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: omp
    version: "19.8.12"
    url: https://example.invalid/omp
    sha256: $sha_a
  - name: opencode
    version: "2.6.7"
    url: https://example.invalid/opencode
    sha256: $sha_b
  - name: hermes
    version: "0.12.0"
    url: https://example.invalid/hermes
    sha256: $sha_c
YAML
  mkdir -p "$CT_ROOT/tools/omp/19.8.12/bin" "$CT_ROOT/tools/opencode/2.6.7/bin" \
    "$CT_ROOT/tools/hermes/0.12.0/bin" || fail 'cannot make native validator releases'
  chmod 755 "$CT_ROOT/tools/omp" "$CT_ROOT/tools/omp/19.8.12" "$CT_ROOT/tools/omp/19.8.12/bin" \
    "$CT_ROOT/tools/opencode" "$CT_ROOT/tools/opencode/2.6.7" "$CT_ROOT/tools/opencode/2.6.7/bin" \
    "$CT_ROOT/tools/hermes" "$CT_ROOT/tools/hermes/0.12.0" "$CT_ROOT/tools/hermes/0.12.0/bin" ||
    fail 'cannot open native validator release folders'
  cat >"$CT_ROOT/tools/omp/19.8.12/bin/omp" <<'RUBY' || fail 'cannot write the OMP validator'
#!/usr/bin/ruby
require 'yaml'
exit 1 unless ARGV.length == 2 && ARGV[0] == 'validate'
begin
  doc = YAML.safe_load(File.binread(ARGV[1]), permitted_classes: [], permitted_symbols: [], aliases: false)
rescue StandardError
  exit 1
end
exit 1 unless doc.is_a?(Hash)
allowed = %w[theme model modelRoles memory extensions]
exit 1 unless (doc.keys - allowed).empty?
doc.each do |key, value|
  case key
  when 'theme', 'model' then exit 1 unless value.is_a?(String)
  when 'modelRoles' then exit 1 unless value.is_a?(Hash) && value.values.all? { |v| v.is_a?(String) }
  when 'memory' then exit 1 unless value.is_a?(Hash)
  when 'extensions' then exit 1 unless value.is_a?(Array)
  end
end
exit 0
RUBY
  cat >"$CT_ROOT/tools/opencode/2.6.7/bin/opencode" <<'RUBY' || fail 'cannot write the OpenCode validator'
#!/usr/bin/ruby
require 'json'
exit 1 unless ARGV.length == 2 && ARGV[0] == 'validate'
begin
  doc = JSON.parse(File.binread(ARGV[1]))
rescue StandardError
  exit 1
end
exit 1 unless doc.is_a?(Hash)
allowed = %w[$schema theme model provider instructions plugin permission]
exit 1 unless (doc.keys - allowed).empty?
doc.each do |key, value|
  case key
  when '$schema', 'theme', 'model' then exit 1 unless value.is_a?(String)
  when 'provider', 'permission' then exit 1 unless value.is_a?(Hash)
  when 'instructions' then exit 1 unless value.is_a?(String) || value.is_a?(Array)
  when 'plugin' then exit 1 unless value.is_a?(Array)
  end
end
exit 0
RUBY
  cat >"$CT_ROOT/tools/hermes/0.12.0/bin/hermes" <<'RUBY' || fail 'cannot write the Hermes validator'
#!/usr/bin/ruby
require 'yaml'
exit 1 unless ARGV.length == 2 && ARGV[0] == 'validate'
begin
  doc = YAML.safe_load(File.binread(ARGV[1]), permitted_classes: [], permitted_symbols: [], aliases: false)
rescue StandardError
  exit 1
end
exit 1 unless doc.is_a?(Hash)
allowed = %w[_config_version agent model telemetry]
exit 1 unless (doc.keys - allowed).empty?
exit 1 if doc.key?('_config_version') && !doc['_config_version'].is_a?(Integer)
doc.each do |key, value|
  next if key == '_config_version'
  exit 1 unless value.is_a?(Hash)
end
exit 1 if doc['agent'].is_a?(Hash) && doc['agent'].key?('max_turns') &&
  !(doc['agent']['max_turns'].is_a?(Integer) && doc['agent']['max_turns'] > 0)
exit 1 if doc['model'].is_a?(Hash) && doc['model'].key?('default') &&
  !doc['model']['default'].is_a?(String)
exit 0
RUBY
  chmod 555 "$CT_ROOT/tools/omp/19.8.12/bin/omp" \
    "$CT_ROOT/tools/opencode/2.6.7/bin/opencode" \
    "$CT_ROOT/tools/hermes/0.12.0/bin/hermes" || fail 'cannot protect native validators'
  ln -s 19.8.12 "$CT_ROOT/tools/omp/current" || fail 'cannot link the OMP validator release'
  ln -s 2.6.7 "$CT_ROOT/tools/opencode/current" || fail 'cannot link the OpenCode validator release'
  ln -s 0.12.0 "$CT_ROOT/tools/hermes/current" || fail 'cannot link the Hermes validator release'
  mkdir -p "$CT_REPO/harnesses" || fail 'cannot make the native harness config folder'
}

p64_native_good_configs() {
  cat >"$CT_REPO/harnesses/omp-config.yml" <<'YAML' || fail 'cannot write the good OMP config'
# OMP native config keeps its comment and spacing
theme: dark
model: anthropic/example
modelRoles:
  default: anthropic/example:high
memory:
  backend: mnemopi
extensions:
  - alpha
YAML
  cat >"$CT_REPO/harnesses/opencode-config.json" <<'JSON' || fail 'cannot write the good OpenCode config'
{
  "$schema": "https://example.invalid/opencode.json",
  "theme": "dark",
  "model": "provider/example",
  "provider": {
    "example": {}
  },
  "instructions": ["AGENTS.md"],
  "plugin": ["alpha"],
  "permission": {}
}
JSON
  cat >"$CT_REPO/harnesses/hermes-config.yaml" <<'YAML' || fail 'cannot write the good Hermes config'
# Hermes native config keeps its comment and spacing
_config_version: 2
agent:
  max_turns: 60
model:
  default: local/example
telemetry:
  enabled: false
YAML
  cat >"$CT_REPO/places.yml" <<'YAML' || fail 'cannot write the native places manifest'
places:
  - from: harnesses/omp-config.yml
    to: .omp/agent/config.yml
    requires_tool: omp@19.8.12
    validator: omp-native
  - from: harnesses/opencode-config.json
    to: .config/opencode/config.json
    requires_tool: opencode@2.6.7
    validator: opencode-native
  - from: harnesses/hermes-config.yaml
    to: .hermes/config.yaml
    requires_tool: hermes@0.12.0
    validator: hermes-native
YAML
}

p64_service_fixture() {
  sv_runner_fixture
  P64_INPUT=$SV_T/demo-input
  P64_MARKER=$SV_T/demo-marker
  P64_PUBLISH=$SV_T/published/underground.json
  P64_STATUS_OUT=$SV_T/status.json
  P64_RESULT=$SV_T/services-result.json
  mkdir -p "$SV_T/published" || fail 'cannot make the service status folder'
  chmod 755 "$SV_T/published" || fail 'cannot open the service status folder'
  printf 'fail\n' >"$P64_INPUT" || fail 'cannot write the synthetic job input'
  cat >"$SV_T/demo-job.sh" <<'SH' || fail 'cannot write the synthetic permitted job'
#!/bin/sh
input=$1
marker=$2
printf 'MARKER-13-05 %s\n' "$(cat "$input")" >>"$marker"
[ "$(cat "$input")" = ok ]
SH
  chmod 755 "$SV_T/demo-job.sh" || fail 'cannot make the synthetic permitted job executable'
  cat >"$SV_T/publish.rb" <<'RUBY' || fail 'cannot write the public status publisher'
require 'json'
require 'messages'
cfg = {
  'account' => { 'owner' => ENV.fetch('P64_OWNER'), 'folder' => ENV.fetch('SV_ROOT') },
  'every' => 60, 'log_days' => 30
}
result = { 'services' => JSON.parse(File.read(ENV.fetch('P64_RESULT'))) }
status = UG::Messages.new(cfg, ENV.fetch('SV_DATA'), ENV.fetch('P64_PUBLISH')).record(
  commit: '0123456789abcdef0123456789abcdef01234567', result: result, error: nil
)
File.write(ENV.fetch('P64_STATUS_OUT'), JSON.generate(status) + "\n")
RUBY
  cat >"$SV_T/svc.json" <<JSON || fail 'cannot write the runner service fixture'
[{"name":"demo","as":"owner","when_kind":"every","interval":60,"allowed_args":[],"limit":30,"argv":["$SV_T/demo-job.sh","$P64_INPUT","$P64_MARKER"],"paths":["$SV_T/demo-job.sh"],"enabled":true,"held":false}]
JSON
  P64_OWNER=$(id -un) || fail 'cannot read the current user name'
}

p64_run_permitted_job() {
  local want=$1 state=$SV_OWNER_HOME/.local/state/underground/services/demo.json
  if [[ -f $state ]]; then
    /usr/bin/ruby -rjson -rtime -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["next_run"]=(Time.now.utc - 1).strftime("%Y-%m-%dT%H:%M:%SZ"); File.write(p, JSON.generate(d) + "\n")' "$state" ||
      fail 'cannot make the demo service due'
    chmod 600 "$state" || fail 'cannot protect the demo service state'
  fi
  SV_AS=owner sv_runner_run "$(<"$SV_T/svc.json")" --job demo
  assert_eq "$want" "$SV_RUN_RC" "the permitted demo job exits $want ($(<"$SV_T/run.err"))"
}

p64_publish_service_status() {
  sv_engine_run "$SV_COMMIT" 'demo'
  printf '%s\n' "$sv_engine_out" >"$P64_RESULT" || fail 'cannot save the services result'
  P64_OWNER="$P64_OWNER" SV_DATA="$SV_DATA" P64_PUBLISH="$P64_PUBLISH" \
    P64_RESULT="$P64_RESULT" P64_STATUS_OUT="$P64_STATUS_OUT" \
    /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$SV_T/publish.rb" ||
    fail 'cannot publish the service status'
}

t_64_2() {
  [[ $(id -u) -ne 0 ]] || fail 'the public tool install proof needs a non-root user'
  ct_sync_fixture
  local shadow
  shadow=$CT_DIR/shadow-rel
  cat >"$shadow" <<'SH' || fail 'cannot write the local release'
#!/bin/sh
if [ "$1" = "--version" ]; then printf 'gh 2.103.3\n'; else printf 'gh-ran\n'; fi
SH
  chmod 555 "$shadow" || fail 'cannot protect the local release'
  local sha
  sha=$(_ug_sha256 <"$shadow") || fail 'cannot hash the local release'
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot pin the local release'
format: 1
tools:
  - name: gh
    version: "2.103.3"
    kind: bin
    url: https://example.invalid/gh-2.103.3
    sha256: $sha
    program: gh
    test: [--version]
YAML
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places.yml'
  printf 'one\n' >"$CT_REPO/item.txt" || fail 'cannot write item.txt'
  ct_publish public-tool-install
  ct_sync_run
  assert_eq 0 "$CT_RC" "sync publishes the pinned wish: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
t = d["tools"].first
abort unless d["format"] == 1 && t["name"] == "gh" && t["version"] == "2.103.3" &&
  t["url"] == "https://example.invalid/gh-2.103.3" && t["sha256"] == ARGV[1]
' "$wish" "$sha" || fail 'the published wish keeps the exact pin and digest'
  mkdir -p "$CT_ROOT/tools" "$CT_DIR/stubs" || fail 'cannot make the install folders'
  chmod 755 "$CT_ROOT/tools" || fail 'cannot open the tool store'
  cat >"$CT_DIR/stubs/curl" <<SH || fail 'cannot write the download stub'
#!/bin/sh
printf '%s\n' "\$*" >>"$CT_DIR/curl.log"
out=
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    -o) out=\$2; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "\$out" ] || exit 1
cp '$shadow' "\$out" || exit 1
printf '200'
SH
  cat >"$CT_DIR/stubs/sandbox-exec" <<'SH' || fail 'cannot write the sandbox stub'
#!/bin/sh
if [ "$1" = -p ]; then shift 2; fi
exec "$@"
SH
  chmod 755 "$CT_DIR/stubs/curl" "$CT_DIR/stubs/sandbox-exec" || fail 'cannot make the install stubs executable'
  local rc=0 out
  out=$(PATH=/usr/bin:/bin:/usr/sbin:/sbin "$CT_ROOT/bin/ug-install-tool" \
    --name gh --version 2.103.3 --kind bin \
    --url https://example.invalid/gh-2.103.3 --sha256 "$sha" \
    --program gh --strip 0 --test-seconds 15 --test --version \
    --store "$CT_ROOT/tools" --stage-user none \
    --tools "$CT_DIR/stubs:/usr/bin:/bin:/usr/sbin:/sbin" 2>"$CT_DIR/install.err") || rc=$?
  assert_eq 0 "$rc" "the documented public install succeeds: $out $(<"$CT_DIR/install.err")"
  assert_eq 'gh@2.103.3' "$out" 'the installer reports the exact installed name and version'
  assert_eq 2.103.3 "$(readlink "$CT_ROOT/tools/gh/current")" 'current selects the pinned version'
  assert_eq 'gh 2.103.3' "$("$CT_ROOT/tools/gh/current/gh" --version)" 'the installed command reports its pinned version'
  assert_eq 555 "$(stat -f '%Lp' "$CT_ROOT/tools/gh/2.103.3/gh")" 'the installed command stays read-only and executable'
  assert_contains '--proto' "$(<"$CT_DIR/curl.log")" 'the public installer downloads the configured HTTPS release'
}

t_64_3() {
  cp_fixture
  export CP_AGENT=agentx
  local agent_home=$CP_T/agent-home owner_home=$CP_T/owner-home stub_dir=$CP_T/stub-bin
  mkdir -p "$agent_home" "$stub_dir" "$CP_ROOT/bin" "$CP_ROOT/lib" || fail 'cannot make the real link fixture'
  chmod 700 "$agent_home" || fail 'cannot close the agent home'
  chmod 755 "$stub_dir" "$CP_ROOT/bin" "$CP_ROOT/lib" || fail 'cannot open the link fixture folders'
  cp "$UG_REPO_ROOT/core/bin/ug-link" "$CP_ROOT/bin/ug-link" || fail 'cannot copy the agent receiver'
  chmod 555 "$CP_ROOT/bin/ug-link" || fail 'cannot protect the agent receiver'
  cp -R "$UG_REPO_ROOT/core/lib/." "$CP_ROOT/lib/" || fail 'cannot copy the receiver library'
  chmod 444 "$CP_ROOT/lib/"*.rb "$CP_ROOT/lib/exit-codes" 2>/dev/null || true
  printf '127.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n' \
    >"$CP_ROOT/lib/known_hosts" || fail 'cannot write the pinned host key'
  chmod 444 "$CP_ROOT/lib/known_hosts" || fail 'cannot protect the pinned host key'
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' \
    >"$CP_ROOT/id_test.pub" || fail 'cannot write the test public key'
  printf 'PRIVATE KEY\n' >"$CP_ROOT/id_test" || fail 'cannot write the test private key'
  chmod 600 "$CP_ROOT/id_test" || fail 'cannot close the test private key'
  local owner_name
  owner_name=$(id -un) || fail 'cannot read the current user name'
  cat >"$CP_T/receiver_prelude.rb" <<RUBY || fail 'cannot write the receiver identity prelude'
require 'etc'
module Etc
  class << self
    alias_method :__p64_getpwuid, :getpwuid
    alias_method :__p64_getpwnam, :getpwnam
    def getpwuid(uid = Process.uid)
      if uid == Process.uid
        return Struct.new(:name, :dir, :uid).new('agentx', '$agent_home', Process.uid)
      end
      __p64_getpwuid(uid)
    end
    def getpwnam(name)
      return getpwuid if name == 'agentx'
      if name == '$owner_name' || name == 'owner' || name == 'ugagent'
        return Struct.new(:name, :dir, :uid).new(name, '$owner_home', Process.uid)
      end
      __p64_getpwnam(name)
    end
  end
end
P64_ROOT = '$CP_ROOT'
P64_AGENT_HOME = '$agent_home'
class P64Stat
  def initialize(stat, uid)
    @stat = stat
    @uid = uid
  end
  def uid
    @uid
  end
  def method_missing(name, *args, &block)
    @stat.respond_to?(name) ? @stat.public_send(name, *args, &block) : super
  end
  def respond_to_missing?(name, include_private = false)
    @stat.respond_to?(name, include_private) || super
  end
end
P64_REAL_LSTAT = File.method(:lstat)
File.define_singleton_method(:lstat) do |path|
  st = P64_REAL_LSTAT.call(path)
  p = path.to_s
  if p == P64_AGENT_HOME || p.start_with?(P64_AGENT_HOME + '/')
    P64Stat.new(st, Process.uid)
  elsif p == P64_ROOT || p.start_with?(P64_ROOT + '/')
    P64Stat.new(st, Process.uid + 1)
  else
    st
  end
end
P64_REAL_WRITABLE = File.method(:writable?)
File.define_singleton_method(:writable?) do |path|
  p = path.to_s
  (p == P64_ROOT || p.start_with?(P64_ROOT + '/')) ? false : P64_REAL_WRITABLE.call(path)
end
\$LOAD_PATH.unshift(File.join(P64_ROOT, 'lib'))
require 'links'
module P64ReceiverHome
  def verify_request(req)
    req = req.dup
    req['home'] = P64_AGENT_HOME
    super(req)
  end
end
UG::Links::Receiver.prepend(P64ReceiverHome)
RUBY
  cat >"$stub_dir/ssh" <<SH || fail 'cannot write the receiver transport stub'
#!/bin/sh
exec /usr/bin/ruby -r '$CP_T/receiver_prelude.rb' '$CP_ROOT/bin/ug-link'
SH
  chmod 755 "$stub_dir/ssh" || fail 'cannot make the receiver transport stub executable'
  mkdir -p "$CP_SRC/skills/sub" || fail 'cannot make the placed folder'
  printf 'placed file bytes\n' >"$CP_SRC/notes.txt" || fail 'cannot write the placed file'
  printf 'nested folder bytes\n' >"$CP_SRC/skills/sub/tool.txt" || fail 'cannot write the folder child'
  chmod 644 "$CP_SRC/notes.txt" "$CP_SRC/skills/sub/tool.txt" || fail 'cannot set the source file modes'
  printf 'places:\n  - from: notes.txt\n    to: .config/notes.txt\n  - from: skills\n    to: .config/skills\n' \
    >"$CP_SRC/places.yml" || fail 'cannot write places.yml'
  (
    export PATH="$stub_dir:$PATH" CP_REAL_LINKS=1 CP_AGENT=agentx
    cp_run 0
  )
  cp_ok
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the real delivery switches current to the first commit'
  [[ -L $agent_home/.config/notes.txt ]] || fail 'the placed file is linked through the agent home'
  [[ -L $agent_home/.config/skills ]] || fail 'the placed folder is linked through the agent home'
  assert_eq "$CP_STORE/current/notes.txt" "$(readlink "$agent_home/.config/notes.txt")" 'the file link points through current'
  assert_eq "$CP_STORE/current/skills" "$(readlink "$agent_home/.config/skills")" 'the folder link points through current'
  assert_eq 'placed file bytes' "$(<"$agent_home/.config/notes.txt")" 'the agent home file reads the placed bytes'
  assert_eq 'nested folder bytes' "$(<"$agent_home/.config/skills/sub/tool.txt")" 'the agent home folder reads the placed bytes'
  assert_eq 700 "$(stat -f '%Lp' "$agent_home/.config")" 'the receiver creates private parent folders'
  assert_eq 444 "$(stat -f '%Lp' "$CP_STORE/current/notes.txt")" 'the stored file stays read-only'
  assert_eq 755 "$(stat -f '%Lp' "$CP_STORE/current/skills")" 'the stored folder is readable'
}

t_64_4() {
  p64_service_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json demo 'every 60s' owner)"
  local i
  for i in 1 2 3; do
    p64_run_permitted_job 1
  done
  assert_eq 3 "$(wc -l <"$P64_MARKER" | tr -d ' ')" 'the permitted job wrote one marker line per exit 1'
  assert_contains 'MARKER-13-05 fail' "$(<"$P64_MARKER")" 'the marker records the failing synthetic input'
  p64_publish_service_status
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
p = Array(d["problems"]).find { |x| x["id"] == "service:demo" }
abort "missing service problem: #{d.inspect}" unless p
abort unless p["text"].include?("service demo failed") && p["do"].include?("read the log")
' "$P64_RESULT" || fail 'the services step records the permitted job failure'
  local rc=0 out
  out=$(env -i HOME="$SV_T/terminal-home" PATH=/usr/bin:/bin \
    "$UG_REPO_ROOT/core/bin/ug-status" --json --published "$P64_PUBLISH" 2>"$SV_T/status.err") || rc=$?
  assert_eq 1 "$rc" 'the public status reports attention for the failed service'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
m = Array(d["messages"]).find { |x| x["id"] == "service:demo" }
abort "missing message: #{d.inspect}" unless m
abort unless m["text"].include?("service demo failed") && m["do"].include?("read the log")
abort if ARGV[0].include?("MARKER-13-05")
' "$out" || fail 'the public status shows the safe service failure without the marker'
  mv "$SV_ROOT" "$SV_T/private-root" || fail 'cannot isolate the owner files'
  rc=0
  out=$(env -i HOME="$SV_T/terminal-home" PATH=/usr/bin:/bin \
    "$UG_REPO_ROOT/core/bin/ug-status" --json --published "$P64_PUBLISH" 2>"$SV_T/status2.err") || rc=$?
  assert_eq 1 "$rc" 'the public status reads the service failure without owner files'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
m = Array(d["messages"]).find { |x| x["id"] == "service:demo" }
abort unless m && m["text"].include?("service demo failed") && m["do"].include?("read the log") && m["do"].include?("ug-log demo")
abort if ARGV[0].include?("private-root") || ARGV[0].include?("MARKER-13-05")
' "$out" || fail 'the owner-free status keeps the documented service problem and hides private state'
  rc=0
  env -i HOME="$SV_T/terminal-home" PATH=/usr/bin:/bin \
    "$UG_REPO_ROOT/core/bin/ug-client" status --published "$P64_PUBLISH" >"$SV_T/client.json" || rc=$?
  assert_eq 1 "$rc" 'the terminal adapter sees the service failure without owner files'
  assert_contains '"id":"service:demo"' "$(<"$SV_T/client.json")" 'the terminal adapter shows the service problem'
}

t_64_5() {
  p64_service_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json demo 'every 60s' owner)"
  local i
  for i in 1 2 3; do
    p64_run_permitted_job 1
  done
  p64_publish_service_status
  local failed_rc=0 failed_out
  failed_out=$(env -i HOME="$SV_T/terminal-home" PATH=/usr/bin:/bin \
    "$UG_REPO_ROOT/core/bin/ug-status" --json --published "$P64_PUBLISH" 2>"$SV_T/fail.err") || failed_rc=$?
  assert_eq 1 "$failed_rc" 'the terminal client reads the published service failure'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
m = Array(d["messages"]).find { |x| x["id"] == "service:demo" }
abort unless m && m["do"].include?("ug-log demo") && m["do"].include?("ug-sync")
' "$failed_out" || fail 'the failure status carries the public log and sync remedy'
  local occ
  occ=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); print Array(d["messages"]).find{|m| m["id"]=="service:demo"}["occurrence_id"].to_s' "$failed_out")
  [[ -n $occ ]] || fail 'the active service failure has an occurrence id'
  sv_config
  chmod 600 "$SV_T/host.yml" || fail 'cannot close the owner host config'
  local log_out
  log_out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-log" \
    --config "$SV_T/host.yml" --json demo 2>"$SV_T/uglog.err") || fail "ug-log demo failed: $(<"$SV_T/uglog.err")"
  assert_contains 'service demo exited 1' "$log_out" 'the documented log command shows the failed run'
  printf 'ok\n' >"$P64_INPUT" || fail 'cannot fix the synthetic job input'
  p64_run_permitted_job 0
  assert_contains 'MARKER-13-05 ok' "$(<"$P64_MARKER")" 'the rerun with fixed input writes the success marker'
  p64_publish_service_status
  local rc=0 out
  out=$(env -i HOME="$SV_T/terminal-home" PATH=/usr/bin:/bin \
    "$UG_REPO_ROOT/core/bin/ug-status" --json --published "$P64_PUBLISH" 2>"$SV_T/ok.err") || rc=$?
  assert_eq 0 "$rc" 'the terminal client reads recovery as ok'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort unless d["state"] == "ok" && d["messages"] == []
h = Array(d["event_history"])
b = h.find { |e| e["event"] == "begin" && e["id"] == "service:demo" }
e = h.find { |e| e["event"] == "end" && e["id"] == "service:demo" }
abort unless b && e && b["occurrence_id"] == ARGV[1] && e["occurrence_id"] == ARGV[1]
' "$out" "$occ" || fail 'the recovered status clears the service problem and ends its occurrence'
}

t_64_7() {
  cm_fixture
  local secret=$CM_SECRETS/token value='INVENTED-TOKEN-13-10' rc=0 out
  printf '%s\n' "$value" >"$secret" || fail 'cannot write the secret fixture'
  chmod 644 "$secret" || fail 'cannot open the secret fixture mode'
  printf 'secrets:\n  token: %s\n' "$secret" >>"$CM_CONFIG" || fail 'cannot configure the secret fixture'
  local before
  before=$(_ug_sha256 <"$secret")
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" check --config "$CM_CONFIG" --json 2>"$CM_T/secret.err") || rc=$?
  assert_eq 1 "$rc" 'ug-secret check exits 1 for a group-readable secret'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
m = Array(d["messages"]).find { |x| x["id"] == "secret:token" }
abort unless d.values_at("format", "program", "state") == [1, "underground", "attention"]
abort unless m && m["text"].include?("readable by group or others") && m["do"].include?("ug-secret check")
abort if ARGV[0].include?(ARGV[1]) || ARGV[0].include?("INVENTED-TOKEN-13-10")
' "$out" "$secret" || fail 'ug-secret reports the unsafe mode safely without the path or value'
  assert_eq 644 "$(stat -f '%Lp' "$secret")" 'ug-secret check does not repair the secret file mode'
  assert_eq "$before" "$(_ug_sha256 <"$secret")" 'ug-secret check does not change the secret file bytes'
  assert_eq 0 "$(wc -c <"$CM_T/secret.err" | tr -d ' ')" 'ug-secret check --json writes no stderr'
}

t_64_15() {
  cm_fixture
  printf 'alert:\n  - %s\n  - %s\n  - %s\n' "$CM_ALERT" "$CM_ALERTS" "$CM_FAIL" >>"$CM_CONFIG" ||
    fail 'cannot configure the alert fixture'
  cm_record err fetch-failed 'the source did not answer' 'check the network' 69
  assert_eq 0 "$CM_rc" "record the active fault: $CM_OUT"
  assert_eq 1 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'the begin alert is delivered once'
  local occ
  occ=$(/usr/bin/ruby -rjson -e 'print JSON.parse(ARGV[0])["messages"][0]["occurrence_id"]' "$CM_OUT")
  local stale=$CM_T/stale.json
  cp "$CM_PUB" "$stale" || fail 'cannot copy the published snapshot'
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
d = JSON.parse(File.read(path))
d["stale_after"] = "2020-01-01T00:00:00Z"
File.write(path, JSON.generate(d) + "\n")
' "$stale" || fail 'cannot make the copied snapshot stale'
  mkdir "$CM_T/client" || fail 'create an empty client home'
  local stale_before alert_before state_before pub_before
  stale_before=$(_ug_sha256 <"$stale")
  alert_before=$(_ug_sha256 <"$CM_ALERTS")
  state_before=$(_ug_sha256 <"$CM_DATA/messages.json")
  pub_before=$(_ug_sha256 <"$CM_PUB")
  local i out rc
  for i in 1 2; do
    rc=0
    out=$(env -i HOME="$CM_T/client" PATH=/usr/bin:/bin \
      "$CM_CORE/bin/ug-status" --json --published "$stale" 2>"$CM_T/stale.err") || rc=$?
    assert_eq 1 "$rc" "stale read $i exits 1"
    /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
m = Array(d["messages"]).find { |x| x["id"] == "fetch-failed" }
s = Array(d["messages"]).find { |x| x["id"] == "stale" }
abort unless d["state"] == "attention" && d["stale"] == true
abort unless m && m["occurrence_id"] == ARGV[1]
abort unless s && !s.key?("occurrence_id") && s["do"].include?("run: ug-sync")
' "$out" "$occ" || fail "stale read $i keeps the active occurrence and marks stale"
    assert_eq "$alert_before" "$(_ug_sha256 <"$CM_ALERTS")" "stale read $i delivers no alert"
    assert_eq "$stale_before" "$(_ug_sha256 <"$stale")" "stale read $i leaves the copied snapshot unchanged"
    assert_eq "$state_before" "$(_ug_sha256 <"$CM_DATA/messages.json")" "stale read $i leaves message state unchanged"
  done
  assert_eq "$pub_before" "$(_ug_sha256 <"$CM_PUB")" 'reading the stale copy leaves the live snapshot unchanged'
  cm_record ok abc1234 ''
  assert_eq 2 "$(wc -l <"$CM_ALERTS" | tr -d ' ')" 'recovery delivers exactly one end alert'
  /usr/bin/ruby -rjson -e '
ls = File.read(ARGV[0]).lines.map { |l| JSON.parse(l) }
abort unless ls.map { |x| x["event"] + ":" + x["id"] } == ["begin:fetch-failed", "end:fetch-failed"]
abort unless ls[0]["occurrence_id"] == ARGV[1] && ls[1]["occurrence_id"] == ARGV[1]
' "$CM_ALERTS" "$occ" || fail 'the recovery end alert shares the active occurrence'
}

t_64_17() {
  p64_native_validator_fixture
  cat >"$CT_REPO/harnesses/omp-config.yml" <<'YAML' || fail 'cannot write the invalid validation probe'
bogus_native_setting: true
YAML
  cat >"$CT_REPO/places.yml" <<'YAML' || fail 'cannot write the probe places manifest'
places:
  - from: harnesses/omp-config.yml
    to: .omp/agent/config.yml
    requires_tool: omp@19.8.12
    validator: omp-native
YAML
  ct_publish native-validator-probe
  ct_sync_run
  assert_eq 78 "$CT_RC" "the pinned tool validator runs on the staged file: $CT_OUT"
  assert_contains 'validation failed' "$CT_OUT" 'the tool validator failure names the validation'
  p64_native_good_configs
  cp -R "$CT_REPO/harnesses" "$CT_DIR/good-harnesses" || fail 'cannot save the good native configs'
  cp "$CT_REPO/places.yml" "$CT_DIR/good-places.yml" || fail 'cannot save the good native places manifest'
  ct_publish native-good
  ct_sync_run
  assert_eq 0 "$CT_RC" "the pinned native validators accept all three configs: $CT_OUT"
  local commit
  commit=$(git -C "$CT_DIR/server.git" rev-parse next) || fail 'cannot read the native delivery commit'
  assert_eq "$commit" "$(readlink "$CT_ROOT/config/current")" 'the native delivery switches current'
  local name rel
  for name in omp-config.yml opencode-config.json hermes-config.yaml; do
    cmp -s "$CT_DIR/good-harnesses/$name" "$CT_ROOT/config/current/harnesses/$name" ||
      fail "the delivered native file $name bytes changed"
  done
  assert_eq 444 "$(stat -f '%Lp' "$CT_ROOT/config/current/harnesses/omp-config.yml")" 'stored OMP native config stays read-only'
  assert_eq 444 "$(stat -f '%Lp' "$CT_ROOT/config/current/harnesses/opencode-config.json")" 'stored OpenCode native config stays read-only'
  assert_eq 444 "$(stat -f '%Lp' "$CT_ROOT/config/current/harnesses/hermes-config.yaml")" 'stored Hermes native config stays read-only'
  for rel in .omp/agent/config.yml .config/opencode/config.json .hermes/config.yaml; do
    /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
abort unless d["links"].is_a?(Hash) && d["links"].key?(ARGV[1])
' "$CT_ROOT/owner/places/$commit.json" "$rel" ||
      fail "the delivery manifest keeps the placement $rel"
  done
}

t_64_18() {
  cp_fixture
  printf 'owner rule bytes\n' >"$CP_SRC/AGENTS.md" || fail 'cannot write the owner rule'
  chmod 644 "$CP_SRC/AGENTS.md" || fail 'cannot set the owner rule mode'
  printf 'places:\n  - from: AGENTS.md\n    to: .omp/agent/AGENTS.md\n' >"$CP_SRC/places.yml" ||
    fail 'cannot write the owner rule places manifest'
  cp_run 0
  cp_ok
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a normal owner config rule is delivered'
  printf 'agent-written rule\n' >"$CP_SRC2/AGENTS.md" || fail 'cannot write the writable rule source'
  chmod 664 "$CP_SRC2/AGENTS.md" || fail 'cannot make the source rule agent-writable'
  printf 'places:\n  - from: AGENTS.md\n    to: .omp/agent/AGENTS.md\n' >"$CP_SRC2/places.yml" ||
    fail 'cannot write the writable rule places manifest'
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'an agent-writable harness rule source is refused'
  assert_contains 'not an owner config file' "$(cp_err_field message)" 'the writable rule refusal names the owner config file rule'
  assert_contains 'place it from the owner config repository' "$(cp_err_field action)" 'the writable rule refusal names the owner repository fix'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the refused writable rule keeps the previous delivery'
  [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json ]] ||
    fail 'the refused writable rule changed the store'
  mkdir -p "$CP_SRC3/skills/open" || fail 'cannot make the writable source folder'
  printf 'skill bytes\n' >"$CP_SRC3/skills/open/SKILL.md" || fail 'cannot write the skill file'
  chmod 644 "$CP_SRC3/skills/open/SKILL.md" || fail 'cannot set the skill file mode'
  chmod 775 "$CP_SRC3/skills" || fail 'cannot make the source folder writable'
  printf 'places:\n  - from: skills\n    to: .config/skills\n' >"$CP_SRC3/places.yml" ||
    fail 'cannot write the writable folder places manifest'
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'a writable rule source folder is refused'
  assert_contains 'not an owner config file' "$(cp_err_field message)" 'the writable source folder refusal names the owner config file rule'
  assert_contains 'place it from the owner config repository' "$(cp_err_field action)" 'the writable source folder refusal names the owner repository fix'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the refused writable folder keeps the previous delivery'
  cp_tools
  cp "$CP_SRC/tools.yml" "$CP_SRC3/tools.yml" || fail 'cannot copy the tools list'
  printf 'settings bytes\n' >"$CP_SRC3/settings.yml" || fail 'cannot write the settings source'
  chmod 644 "$CP_SRC3/settings.yml" || fail 'cannot set the settings source mode'
  cat >"$CP_SRC3/places.yml" <<'YAML' || fail 'cannot write the writable settings places manifest'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: settings.yml
    to: .local/state/ug-data/alpha/sessions/settings.yml
YAML
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'a harness rule copied into writable default settings is refused'
  assert_contains 'not an owner config file' "$(cp_err_field message)" 'the writable destination refusal names the owner config file rule'
  assert_contains 'place it from the owner config repository' "$(cp_err_field action)" 'the writable destination refusal names the owner repository fix'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the refused writable destination keeps the previous delivery'
}

t_64_21() {
  p64_native_validator_fixture
  p64_native_good_configs
  cp -R "$CT_REPO/harnesses" "$CT_DIR/good-harnesses" || fail 'cannot save the good native configs'
  cp "$CT_REPO/places.yml" "$CT_DIR/good-places.yml" || fail 'cannot save the good native places manifest'
  ct_publish native-baseline
  ct_sync_run
  assert_eq 0 "$CT_RC" "the native baseline sync succeeds: $CT_OUT"
  local good
  good=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active native commit'
  local h
  for h in omp opencode hermes; do
    cp -R "$CT_DIR/good-harnesses/." "$CT_REPO/harnesses/" || fail "cannot restore good configs for $h"
    case $h in
      omp)
        cat >"$CT_REPO/harnesses/omp-config.yml" <<'YAML' || fail 'cannot write the invalid OMP config'
bogus_native_setting: true
YAML
        ;;
      opencode)
        printf '{"theme":"dark","bogus_native_setting":true}\n' >"$CT_REPO/harnesses/opencode-config.json" ||
          fail 'cannot write the invalid OpenCode config'
        ;;
      hermes)
        cat >"$CT_REPO/harnesses/hermes-config.yaml" <<'YAML' || fail 'cannot write the invalid Hermes config'
_config_version: 2
agent: []
YAML
        ;;
    esac
    ct_publish "invalid-$h"
    ct_sync_run
    assert_eq 78 "$CT_RC" "the invalid $h config is refused by its pinned validator: $CT_OUT"
    assert_contains 'validation failed' "$CT_OUT" "the invalid $h refusal names the validation"
    assert_contains 'fix setting or hold change' "$CT_OUT" "the invalid $h refusal names the correction"
    assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" "the invalid $h config keeps the last good delivery"
    cmp -s "$CT_DIR/good-harnesses/omp-config.yml" "$CT_ROOT/config/current/harnesses/omp-config.yml" ||
      fail "the invalid $h config replaced the last good OMP bytes"
    cmp -s "$CT_DIR/good-harnesses/opencode-config.json" "$CT_ROOT/config/current/harnesses/opencode-config.json" ||
      fail "the invalid $h config replaced the last good OpenCode bytes"
    cmp -s "$CT_DIR/good-harnesses/hermes-config.yaml" "$CT_ROOT/config/current/harnesses/hermes-config.yaml" ||
      fail "the invalid $h config replaced the last good Hermes bytes"
  done
}

p64_driver_check() {
  local test_id=$1 case_id=$2 proof=$3 driver=$4 trigger=$5
  local path=$UG_REPO_ROOT/tests/proof-drivers/$driver
  [[ -x $path ]] || fail "$driver is missing or not executable"
  bash -n "$path" || fail "$driver is not valid bash"
  ug_mktemp_dir
  mkdir -m 700 "$UG_TMPDIR/home" || fail 'cannot make the driver home'
  local out rc=0
  out=$(env -i HOME="$UG_TMPDIR/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    TMPDIR="$UG_TMPDIR" "$path" 2>&1) || rc=$?
  case $rc in
    0)
      assert_contains "PASS $case_id $proof" "$out" "$driver reports its proof pass"
      ;;
    77)
      assert_contains "skip $case_id $proof:" "$out" "$driver reports an explicit precondition skip"
      assert_contains 'external proof trigger:' "$out" "$driver names the external proof trigger"
      assert_contains "$trigger" "$out" "$driver names the exact external proof trigger"
      printf 'skip t_%s: %s\n' "$test_id" "${out%%$'\n'*}" >&2
      ;;
    *)
      fail "$driver failed with exit $rc: $out"
      ;;
  esac
}

t_64_1() {
  p64_driver_check 64.1 C13.01 terminal_public_journey c13-01-terminal-journey.bash \
    'fresh installed Mac account with the pinned tool, placed file, enabled on-call service, fault and recovery in public history'
}

t_64_6() {
  p64_driver_check 64.6 C13.08 opencode_client_journey_recorded c13-08-opencode-journey.bash \
    'OpenCode 2.6.7 installed with an isolated disposable home and a readable installed Underground root'
}

t_64_8() {
  p64_driver_check 64.8 C13.13 journey_no_private_reads c13-13-no-private-journey.bash \
    'installed agent account with owner config, store and secrets unreadable and public fault and recovery recorded'
}

t_64_9() {
  p64_driver_check 64.9 C13.40 no_harness_journey_walls_and_api c13-40-no-harness-journey.bash \
    'fresh installed non-root account with OMP, OpenCode, Hermes and Automation absent and owner files denied by the OS'
}

t_64_10() {
  p64_driver_check 64.10 C13.41 omp_separate_native_journey_and_wall c13-41-omp-journey.bash \
    'installed OMP 19.8.12 with an owner-repository native config on a separate installed account'
}

t_64_11() {
  p64_driver_check 64.11 C13.42 opencode_separate_native_journey_and_wall c13-42-opencode-journey.bash \
    'installed OpenCode 2.6.7 with an owner-repository native config and rules on a separate installed account'
}

t_64_12() {
  p64_driver_check 64.12 C13.43 hermes_separate_native_journey_and_wall c13-43-hermes-journey.bash \
    'installed Hermes with an owner-repository native config and rules on a separate installed account'
}

t_64_13() {
  p64_driver_check 64.13 C13.44 terminal_os_wall_denies_private_access c13-44-terminal-os-wall.bash \
    'a plain non-owner terminal account against installed owner config, secret, managed release and home link'
}

t_64_14() {
  p64_driver_check 64.14 C13.45 omp_settings_cannot_bypass_os c13-45-omp-config.bash \
    'installed OMP 19.8.12 with isolated override config, rules, hooks and environment as a non-root user'
}

t_64_16() {
  p64_driver_check 64.16 C13.48 harness_swaps_preserve_ids_and_os_walls c13-48-harness-swap.bash \
    'UG_PROOF_TRANSITIONS set to recorded no-harness, OMP, OpenCode, Hermes and removed public snapshots from one account'
}

t_64_19() {
  p64_driver_check 64.19 C13.51 underground_independent_of_omp_automation c13-51-independent-automation.bash \
    'UG_PROOF_BEFORE and UG_PROOF_AFTER public snapshots recorded before and after installing Automation on one account'
}

t_64_20() {
  p64_driver_check 64.20 C13.52 api_mcp_readers_match_all_harnesses c13-52-readers-harnesses.bash \
    'installed Underground root with terminal, OMP, OpenCode and Hermes environments and a readable published status'
}
