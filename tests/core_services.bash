sv_write_etc() {
  cat >"$SV_T/etc.rb" <<'RUBY'
require 'etc'
require 'json'
module UG
  module Files
    singleton_class.prepend(Module.new do
      def known_hosts
        super(File.join(ENV.fetch('SV_T'), 'host.pub'))
      end
    end)
  end
end
module Etc
  class << self
    alias_method :__sv_getpwuid, :getpwuid
    alias_method :__sv_getpwnam, :getpwnam
    def getpwuid(uid = Process.uid)
      if uid == Process.uid
        role = ENV['SV_AS'] || 'agent'
        name = role == 'owner' ? 'owner' : 'underground'
        dir = role == 'owner' ? ENV['SV_OWNER_HOME'] : ENV['SV_AGENT_HOME']
        return Struct.new(:name, :dir, :uid).new(name, dir, Process.uid)
      end
      __sv_getpwuid(uid)
    end
    def getpwnam(name)
      if name == 'owner'
        uid = ENV['SV_OWNER_UID'].to_s =~ /\A[0-9]+\z/ ? ENV['SV_OWNER_UID'].to_i : Process.uid
        return Struct.new(:name, :dir, :uid).new('owner', ENV['SV_OWNER_PW_HOME'] || ENV['SV_OWNER_HOME'], uid)
      elsif name == 'underground'
        uid = ENV['SV_AGENT_UID'].to_s =~ /\A[0-9]+\z/ ? ENV['SV_AGENT_UID'].to_i : (ENV['SV_FAKE_UID'] || Process.uid).to_i
        return Struct.new(:name, :dir, :uid).new('underground', ENV['SV_AGENT_HOME'], uid)
      elsif name == 'ugagent'
        return nil if ENV['SV_NO_LIVE'] == '1'
        return Struct.new(:name, :dir, :uid).new('ugagent', ENV['SV_LIVE_HOME'], 501)
      end
      __sv_getpwnam(name)
    end
  end
end
if ENV['SV_FAKE_UID'].to_s =~ /\A[0-9]+\z/ || ENV['SV_AGENT_UID'].to_s =~ /\A[0-9]+\z/
  SV_FAKE = ENV['SV_FAKE_UID'].to_s =~ /\A[0-9]+\z/ ? ENV['SV_FAKE_UID'].to_i : nil
  class SVStat
    def initialize(stat, uid)
      @stat = stat
      @uid = uid
    end
    def uid; @uid; end
    def directory?; @stat.directory?; end
    def symlink?; @stat.symlink?; end
    def file?; @stat.file?; end
    def mode; @stat.mode; end
    def size; @stat.size; end
    def nlink; @stat.nlink; end
    def dev; @stat.dev; end
    def ino; @stat.ino; end
  end
  process_uid = SV_FAKE || ENV['SV_RECEIVER_UID']&.to_i
  if process_uid
    Process.define_singleton_method(:uid) { process_uid }
    Process.define_singleton_method(:euid) { process_uid }
  end
  SV_REAL_LSTAT = File.method(:lstat)
  File.define_singleton_method(:lstat) do |path|
    st = SV_REAL_LSTAT.call(path)
    p = path.to_s
    agent_path = p == ENV['SV_AGENT_HOME'] || p.start_with?(ENV['SV_AGENT_HOME'] + '/')
    root_path = p == ENV['SV_ROOT'] || p.start_with?(ENV['SV_ROOT'] + '/')
    if SV_FAKE && agent_path
      SVStat.new(st, SV_FAKE)
    elsif SV_FAKE && root_path
      SVStat.new(st, 0)
    elsif agent_path && (p == ENV['SV_AGENT_HOME'] || ENV['SV_RECEIVER'] == '1') && ENV['SV_AGENT_UID'].to_s =~ /\A[0-9]+\z/
      SVStat.new(st, ENV['SV_AGENT_UID'].to_i)
    else
      st
    end
  end
end
RUBY
}

sv_write_stubs() {
  cat >"$SV_B/launchctl" <<'SH'
#!/bin/bash
st=$SV_STATE
printf '%s\n' "$*" >>"$st/launchctl.log"
key() { printf '%s' "$1" | tr '/.' '__'; }
case $1 in
  print)
    if [[ -f $st/print_malformed ]]; then echo "not a launchd print"; exit 0; fi
    if [[ -f $st/print_error ]]; then echo "Operation not permitted"; exit 1; fi
    k=$(key "$2")
    if [[ -f $st/lingering/$k ]]; then
      left=$(<"$st/lingering/$k")
      if ((left > 0)); then
        printf '%s\n' "$((left - 1))" >"$st/lingering/$k"
      else
        rm -f "$st/lingering/$k" "$st/loaded/$k" "$st/mode/$k"
      fi
    fi
    [[ -f $st/loaded/$k ]] || { echo "Could not find service"; exit 113; }
    if [[ -f $st/mode/$k ]]; then mode=$(<"$st/mode/$k"); else mode=always; fi
    case $mode in
      always) echo "	state = running"; echo "	pid = 4242";;
      every) echo "	state = not running"; if [[ -f $st/noruns ]]; then echo "	runs = 0"; else echo "	runs = 1"; fi; echo "	last exit code = 0";;
      at) echo "	state = not running";;
      *) echo "	state = not running";;
    esac
    exit 0 ;;
  bootstrap)
    plist=$3
    label=$(awk '
      /<key>[[:space:]]*Label[[:space:]]*<\/key>[[:space:]]*<string>/ {
        s=$0
        sub(/.*<key>[[:space:]]*Label[[:space:]]*<\/key>[[:space:]]*<string>/, "", s)
        sub(/<\/string>.*/, "", s)
        print s
        exit
      }
      /<key>[[:space:]]*Label[[:space:]]*<\/key>/ { want=1; next }
      want && /<string>/ {
        s=$0
        sub(/.*<string>/, "", s)
        sub(/<\/string>.*/, "", s)
        print s
        exit
      }
    ' "$plist")
    [[ -n $label ]] || label=$(basename "$plist" .plist)
    if [[ -f $st/bootstrap_fail ]] && grep -qxF "$label" "$st/bootstrap_fail"; then exit 1; fi
    k=$(key "$2/$label")
    if [[ -f $st/lingering/$k ]]; then echo "service is already loaded"; exit 1; fi
    if [[ -f $st/disabled/$k ]]; then echo "service is disabled"; exit 1; fi
    mkdir -p "$st/loaded" "$st/mode"
    : >"$st/loaded/$k"
    if [[ -f $st/proof_receipt_path && -f $st/proof_receipt_service && -f $st/proof_receipt_move ]]; then
      rpath=$(<"$st/proof_receipt_path")
      rservice=$(<"$st/proof_receipt_service")
      rmove=$(<"$st/proof_receipt_move")
      rmode=''
      case $label in
        underground.svc.*) [[ -f $st/proof_receipt_new ]] && rmode=$(<"$st/proof_receipt_new") ;;
        *) [[ -f $st/proof_receipt_old ]] && rmode=$(<"$st/proof_receipt_old") ;;
      esac
      case $rmode in
        fresh)
          printf '{"service":"%s","move_id":"%s"}\n' "$rservice" "$rmove" >>"$rpath" ;;
        duplicate)
          printf '{"service":"%s","move_id":"%s"}\n' "$rservice" "$rmove" >>"$rpath"
          printf '{"service":"%s","move_id":"%s"}\n' "$rservice" "$rmove" >>"$rpath" ;;
        wrong_move)
          printf '{"service":"%s","move_id":"wrong"}\n' "$rservice" >>"$rpath" ;;
        wrong_service)
          printf '{"service":"wrong","move_id":"%s"}\n' "$rmove" >>"$rpath" ;;
      esac
    fi
    if grep -q '<key>KeepAlive</key>' "$plist"; then echo always >"$st/mode/$k"
    elif grep -q '<key>StartInterval</key>' "$plist"; then echo every >"$st/mode/$k"
    elif grep -q '<key>StartCalendarInterval</key>' "$plist"; then echo at >"$st/mode/$k"
    else echo always >"$st/mode/$k"; fi
    write_run=0
    if grep -q '<key>StartInterval</key>' "$plist"; then write_run=1; fi
    if [[ -f $st/at_runs ]] && grep -q '<key>StartCalendarInterval</key>' "$plist"; then write_run=1; fi
    if [[ ${SV_AS:-} == owner && $label == underground.svc.* && ! -f $st/noruns && $write_run == 1 ]]; then
      name=${label#underground.svc.}
      dir=$SV_OWNER_HOME/.local/state/underground/services
      mkdir -p "$dir"
      now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
      /usr/bin/ruby -rjson -e 'p,name,now=ARGV; prev=(JSON.parse(File.read(p)) rescue {}); prev={} unless prev.is_a?(Hash); runs=prev["runs"].is_a?(Integer) ? prev["runs"]+1 : 1; st={"format"=>1,"name"=>name,"last_start"=>now,"last_end"=>now,"last_exit"=>0,"timeout"=>false,"limit"=>nil,"runs"=>runs,"failures"=>0,"start_failed"=>false}; File.write(p, JSON.generate(st)+"\n")' "$dir/$name.json" "$name" "$now"
    fi
    if [[ ${SV_AS:-} == owner && $label == underground.svc.* && ! -f $st/noruns ]] && grep -q '<key>KeepAlive</key>' "$plist"; then
      name=${label#underground.svc.}
      dir=$SV_OWNER_HOME/.local/state/underground/services
      mkdir -p "$dir"
      /usr/bin/ruby -rjson -e 'p,name,pid=ARGV; prev=(JSON.parse(File.read(p)) rescue {}); prev={} unless prev.is_a?(Hash); st={"format"=>1,"name"=>name,"commit"=>prev["commit"],"last_start"=>prev["last_start"],"last_end"=>prev["last_end"],"last_exit"=>prev["last_exit"],"timeout"=>prev["timeout"]==true,"limit"=>prev["limit"],"runs"=>prev["runs"].is_a?(Integer) ? prev["runs"] : 0,"failures"=>prev["failures"].is_a?(Integer) ? prev["failures"] : 0,"start_failed"=>false,"start_pid"=>pid.to_i}; File.write(p, JSON.generate(st)+"\n")' "$dir/$name.json" "$name" 4242
    fi
    exit 0 ;;
  bootout)
    if [[ $2 == *underground.svc.* ]]; then
      [[ -f $st/bootout_fail ]] && exit 1
    else
      [[ -f $st/bootout_old_fail ]] && exit 1
    fi
    k=$(key "$2")
    if [[ -f $st/bootout_stuck ]]; then exit 0; fi
    if [[ -f $st/bootout_unreadable ]]; then
      : >"$st/print_error"
      exit 0
    fi
    if [[ -f $st/bootout_delay && -f $st/loaded/$k ]]; then
      delay=$(<"$st/bootout_delay")
      mkdir -p "$st/lingering"
      printf '%s\n' "$delay" >"$st/lingering/$k"
      [[ -e $st/bootout_in_progress ]] && exit 36
      exit 0
    fi
    rm -f "$st/loaded/$k" "$st/mode/$k"
    exit 0 ;;
  print-disabled)
    [[ ! -f $st/overrides_unreadable ]] || exit 1
    printf 'disabled services = {\n'
    for f in "$st"/disabled/*; do
      [[ -f $f ]] || continue
      label=$(<"$f")
      [[ -n $label ]] || continue
      printf '    "%s" => disabled\n' "${label##*/}"
    done
    printf '}\n'
    exit 0 ;;
  disable)
    if [[ $2 == *underground.svc.* ]]; then
      [[ -f $st/disable_fail ]] && exit 1
    else
      [[ -f $st/disable_old_fail ]] && exit 1
    fi
    k=$(key "$2")
    if [[ -f $st/lingering/$k ]]; then echo "service is still loaded"; exit 1; fi
    mkdir -p "$st/disabled"
    printf '%s\n' "$2" >"$st/disabled/$k"
    exit 0 ;;
  enable)
    k=$(key "$2")
    if [[ -f $st/lingering/$k ]]; then echo "service is still loaded"; exit 1; fi
    rm -f "$st/disabled/$k"
    exit 0 ;;
  kickstart)
    exit 0 ;;
  *) exit 1 ;;
esac
SH
  cat >"$SV_B/sudo" <<'SH'
#!/bin/bash
printf 'sudo %s\n' "$*" >>"$SV_STATE/sudo.log"
exec "$@"
SH
  sed "s|@ST@|$SV_ST|g" >"$SV_B/tailscale" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = '@ST@'
host = 'mac.example.ts.net'
if ENV['SHLVL'].to_s.empty? && ENV['TAILSCALE_BE_CLI'] != '1'
  puts 'The Tailscale GUI failed to start'
  exit 0
end
File.open(File.join(st, 'tailscale.log'), 'a') { |f| f.puts(ARGV.join(' ')) }
state_path = File.join(st, 'tailscale_serve.json')
def load_serve(path)
  doc = (JSON.parse(File.read(path)) rescue nil)
  doc = {} unless doc.is_a?(Hash)
  doc['TCP'] = {} unless doc['TCP'].is_a?(Hash)
  doc['Web'] = {} unless doc['Web'].is_a?(Hash)
  doc
end
def save_serve(path, doc)
  File.write(path, JSON.generate(doc) + "\n")
end
def serve_status_output(doc)
  out = {}
  out['TCP'] = doc['TCP'] unless doc['TCP'].empty?
  out['Web'] = doc['Web'] unless doc['Web'].empty?
  out['AllowFunnel'] = doc['AllowFunnel'] if doc['AllowFunnel'].is_a?(Hash) && !doc['AllowFunnel'].empty?
  out
end
if ARGV == %w[serve status --json]
  if File.exist?(File.join(st, 'tailscale_fail')) || File.exist?(File.join(st, 'tailscale_status_fail'))
    STDERR.puts 'failed to get serve config'
    exit 1
  end
  if File.exist?(File.join(st, 'tailscale_status_malformed'))
    puts '{not json'
    exit 0
  end
  puts JSON.generate(serve_status_output(load_serve(state_path)))
  exit 0
end
exit 1 if File.exist?(File.join(st, 'tailscale_fail'))
exit 1 unless ARGV[0] == 'serve'
port = nil
path = nil
rest = []
i = 1
while i < ARGV.length
  arg = ARGV[i]
  case arg
  when '--bg', '--yes' then nil
  when /\A--https=(.+)\z/ then port = Regexp.last_match(1)
  when '--https' then i += 1; port = ARGV[i]
  when /\A--set-path=(.+)\z/ then path = Regexp.last_match(1)
  when '--set-path' then i += 1; path = ARGV[i]
  else rest << arg
  end
  i += 1
end
target = rest.last
if target == 'off'
  exit 1 if File.exist?(File.join(st, 'tailscale_off_fail'))
  exit 0 if File.exist?(File.join(st, 'tailscale_nochange'))
  doc = load_serve(state_path)
  web = "#{host}:#{port}"
  handlers = doc['Web'][web].is_a?(Hash) && doc['Web'][web]['Handlers'].is_a?(Hash) ? doc['Web'][web]['Handlers'] : {}
  if path
    handlers.delete(path)
  else
    handlers = {}
  end
  if handlers.empty?
    doc['Web'].delete(web)
    doc['TCP'].delete(port.to_s)
  else
    doc['Web'][web]['Handlers'] = handlers
  end
  save_serve(state_path, doc)
  exit 0
end
exit 1 if target.nil? || port.nil?
exit 0 if File.exist?(File.join(st, 'tailscale_nochange'))
path ||= '/'
doc = load_serve(state_path)
web = "#{host}:#{port}"
doc['TCP'][port.to_s] = { 'HTTPS' => true }
doc['Web'][web] = { 'Handlers' => {} } unless doc['Web'][web].is_a?(Hash) && doc['Web'][web]['Handlers'].is_a?(Hash)
proxy = target.start_with?('http://', 'https://', 'unix:') ? target : "http://#{target}"
doc['Web'][web]['Handlers'][path] = { 'Proxy' => proxy }
save_serve(state_path, doc)
exit 0
RUBY
  sed "s|@ST@|$SV_ST|g" >"$SV_B/ssh" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = '@ST@'
input = STDIN.read
File.open(File.join(st, 'ssh.log'), 'a') { |f| f.puts(input) }
exit 255 if File.exist?(File.join(st, 'ssh_fail'))
req = JSON.parse(input) rescue {}
jobs = req['jobs'].is_a?(Hash) ? req['jobs'] : {}
names = req['names'].is_a?(Array) ? req['names'] : jobs.keys
out = { 'format' => 1, 'ok' => true, 'jobs' => {} }
names.each do |name|
  if req['action'] == 'status'
    runs = File.exist?(File.join(st, 'noruns')) ? 0 : 1
    out['jobs'][name] = { 'loaded' => true, 'state' => 'running', 'pid' => 999, 'runs' => runs, 'last_exit' => 0 }
    if File.exist?(File.join(st, 'pending-action'))
      out['jobs'][name] = { 'loaded' => false, 'attempts' => 2,
                            'pending' => { 'effect' => "service #{name} started work" } }
    end
  else
    out['jobs'][name] = { 'state' => 'ok', 'text' => 'loaded' }
  end
end
STDOUT.write(JSON.generate(out))
RUBY
  chmod +x "$SV_B/launchctl" "$SV_B/sudo" "$SV_B/tailscale" "$SV_B/ssh"
}

sv_fixture() {
  ug_mktemp_dir
  SV_T=$UG_TMPDIR
  SV_B=$SV_T/bin
  SV_ST=$SV_T/state
  SV_OWNER_HOME=$SV_T/owner_home
  SV_AGENT_HOME=$SV_T/agent_home
  SV_LIVE_HOME=$SV_T/live_home
  SV_ROOT=$SV_T/opt
  SV_STORE=$SV_ROOT/config
  SV_DATA=$SV_ROOT/owner
  SV_COMMIT=0123456789abcdef0123456789abcdef01234567
  SV_COMMIT2=89abcdef0123456789abcdef0123456789abcdef
  mkdir -p "$SV_B" "$SV_ST" "$SV_OWNER_HOME" "$SV_AGENT_HOME" "$SV_LIVE_HOME" \
    "$SV_ROOT/bin" "$SV_ROOT/lib" "$SV_STORE/$SV_COMMIT" "$SV_DATA/services" \
    "$SV_DATA/commits" "$SV_DATA/places" "$SV_T/svc" || fail 'cannot make service fixture'
  chmod 700 "$SV_OWNER_HOME" "$SV_AGENT_HOME" "$SV_DATA" "$SV_LIVE_HOME"
  chmod 755 "$SV_ROOT" "$SV_STORE" "$SV_ROOT/bin" "$SV_ROOT/lib" "$SV_T"
  printf '127.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n' \
    >"$SV_ROOT/lib/known_hosts"
  chmod 444 "$SV_ROOT/lib/known_hosts"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n' >"$SV_T/host.pub"
  cp -R "$UG_REPO_ROOT/core/lib/." "$SV_ROOT/lib/" || fail 'cannot stage service libraries'
  cp -R "$UG_REPO_ROOT/core/bin/." "$SV_ROOT/bin/" || fail 'cannot stage service commands'
  chmod 555 "$SV_ROOT/bin/ug-run" "$SV_ROOT/bin/ug-service"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' \
    >"$SV_T/id_test.pub"
  printf 'PRIVATE KEY\n' >"$SV_T/id_test"
  chmod 600 "$SV_T/id_test"
  ln -s "$SV_COMMIT" "$SV_STORE/current"
  sv_write_etc
  sv_write_stubs
  export SV_STATE=$SV_ST SV_AS=agent SV_OWNER_HOME SV_AGENT_HOME SV_LIVE_HOME SV_ROOT SV_ST SV_STORE SV_DATA SV_T SV_B
  PATH="$SV_B:$PATH"
  export PATH
}

sv_config() {
  cat >"$SV_T/host.yml" <<YAML
account:
  name: underground
  owner: owner
  folder: $SV_ROOT
  login_keys:
    - $SV_T/id_test.pub
source: file://$SV_T/server.git
branch: next
proxy_port: 8443
YAML
}

sv_manifest() {
  local commit=$1 json=$2
  printf '%s\n' "$json" >"$SV_DATA/services/$commit.json"
  chmod 600 "$SV_DATA/services/$commit.json"
}

sv_place_prog() {
  local commit=$1 rel=$2
  mkdir -p "$SV_STORE/$commit/$(dirname "$rel")"
  printf '#!/bin/sh\nexit 0\n' >"$SV_STORE/$commit/$rel"
  chmod 555 "$SV_STORE/$commit/$rel"
}

sv_service_json() {
  local name=$1 when=$2 as=${3:-agent} program=${4:-bin/run}
  local kind=on_call interval=null cal=null
  case $when in
    always) kind=always ;;
    every\ *) kind=every; interval=${when#every }; interval=${interval%s} ;;
    at\ *) kind=at; cal='[1,2]' ;;
  esac
  printf '{"format":1,"commit":"%s","owner_only":[],"tools":{},"services":[{"name":"%s","run":["store:%s"],"as":"%s","when":"%s","when_kind":"%s","interval":%s,"calendar":%s,"requires":null,"route":null,"upstream":null,"allowed_args":[],"limit":null}]}' \
    "$SV_COMMIT" "$name" "$program" "$as" "$when" "$kind" "$interval" "$cal"
}

sv_route_manifest() {
  local commit=$1 file=$SV_DATA/services/$1.json
  shift
  /usr/bin/ruby -rjson -e '
    path, commit, *rest = ARGV
    services = []
    until rest.empty?
      name, route, upstream = rest.shift(3)
      services << {
        "name" => name, "run" => ["store:bin/run"], "as" => "owner",
        "when" => "always", "when_kind" => "always", "interval" => nil,
        "calendar" => nil, "requires" => nil, "route" => route,
        "upstream" => upstream, "allowed_args" => [], "limit" => nil
      }
    end
    File.write(path, JSON.generate("format" => 1, "commit" => commit, "owner_only" => [], "tools" => {}, "services" => services))
  ' "$file" "$commit" "$@"
  chmod 600 "$file"
}

sv_engine_rb() {
  cat >"$SV_T/engine.rb" <<'RUBY'
require 'json'
require 'services'
root = ENV['SV_ROOT']
account = { 'name' => 'underground', 'owner' => 'owner', 'folder' => root, 'login_keys' => [File.join(ENV['SV_T'], 'id_test.pub')] }
config = { 'account' => account, 'source' => 'file:///tmp/example.git', 'branch' => 'next' }
config['proxy_port'] = ENV['SV_PROXY'].to_i if ENV['SV_PROXY'].to_s =~ /\A[0-9]+\z/
commit = ARGV[0]
enabled = ARGV[1].to_s.split(',').reject(&:empty?)
data = File.join(root, 'owner')
store = File.join(root, 'config')
unless ENV['SV_KEEP_STATE'] == '1'
  File.write(File.join(data, 'services.state.json'), JSON.generate('format' => 1, 'enabled' => enabled))
end
begin
  engine = UG::Services::Engine.new(config, data, store)
  result = engine.apply(commit: commit)
  puts JSON.generate(result)
rescue UG::Error => e
  puts JSON.generate('error' => { 'code' => e.code, 'id' => e.id, 'message' => e.message })
end
RUBY
}

sv_engine_run() {
  local commit=$1 enabled=$2
  sv_engine_rb
  sv_engine_out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/engine.rb" "$commit" "$enabled" 2>"$SV_T/engine.err") || fail "engine crashed: $(<"$SV_T/engine.err")"
}

sv_parse_services() {
  local yaml=$1 tools=${2:-'{}'} owner_only=${3:-'[]'}
  mkdir -p "$SV_T/svc"
  printf '%s\n' "$yaml" >"$SV_T/svc/services.yml"
  cat >"$SV_T/parse.rb" <<'RUBY'
require 'json'
require 'services'
src = ARGV[0]
tools = JSON.parse(ARGV[1])
owner_only = JSON.parse(ARGV[2])
begin
  list = UG::Services.parse_services(src, tools, owner_only)
  puts JSON.generate('ok' => true, 'services' => list)
rescue UG::Error => e
  puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'message' => e.message)
end
RUBY
  sv_parse_out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$SV_T/parse.rb" "$SV_T/svc" "$tools" "$owner_only" 2>"$SV_T/parse.err") || fail "parse crashed: $(<"$SV_T/parse.err")"
}

sv_jget() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); v=ARGV.inject(d){|x,k| x.is_a?(Hash) ? x[k] : nil}; puts(v.is_a?(Array) ? v.join(",") : v.to_s)' "$@"
}

sv_parse_ok() {
  assert_eq true "$(printf '%s' "$sv_parse_out" | sv_jget ok)" "$1 parses ($sv_parse_out)"
}

sv_parse_bad() {
  local code=$1 what=$2
  assert_eq false "$(printf '%s' "$sv_parse_out" | sv_jget ok)" "$what is refused ($sv_parse_out)"
  assert_eq "$code" "$(printf '%s' "$sv_parse_out" | sv_jget code)" "$what exits $code"
}

sv_launch_count() {
  if [[ -f $SV_ST/launchctl.log ]]; then grep -c -- "$1" "$SV_ST/launchctl.log" || true; else printf 0; fi
}

sv_fact() {
  printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); f=d["facts"].find{|x| x["name"]=="service "+ARGV[0]}; puts f ? f["text"].to_s : ""' "$1"
}

sv_ts_host=mac.example.ts.net

sv_ts_add() {
  local port=$1 path=$2 upstream=$3
  SV_TSP=$SV_ST/tailscale_serve.json SV_TPORT=$port SV_TPATH=$path SV_TUP=$upstream SV_THOST=$sv_ts_host \
    /usr/bin/ruby -rjson -e '
      p, port, path, upstream, host = ENV.values_at("SV_TSP", "SV_TPORT", "SV_TPATH", "SV_TUP", "SV_THOST")
      doc = (JSON.parse(File.read(p)) rescue nil)
      doc = {} unless doc.is_a?(Hash)
      doc["TCP"] = {} unless doc["TCP"].is_a?(Hash)
      doc["Web"] = {} unless doc["Web"].is_a?(Hash)
      doc["TCP"][port] = { "HTTPS" => true }
      web = host + ":" + port
      doc["Web"][web] = { "Handlers" => {} } unless doc["Web"][web].is_a?(Hash)
      doc["Web"][web]["Handlers"][path] = { "Proxy" => upstream.start_with?("http://", "https://", "unix:") ? upstream : "http://" + upstream }
      File.write(p, JSON.generate(doc) + "\n")
    '
}

sv_ts_paths() {
  local port=$1
  SV_TSP=$SV_ST/tailscale_serve.json SV_TPORT=$port SV_THOST=$sv_ts_host \
    /usr/bin/ruby -rjson -e '
      p, port, host = ENV.values_at("SV_TSP", "SV_TPORT", "SV_THOST")
      doc = (JSON.parse(File.read(p)) rescue nil)
      doc = {} unless doc.is_a?(Hash)
      web = doc["Web"].is_a?(Hash) ? doc["Web"][host + ":" + port] : nil
      h = web.is_a?(Hash) && web["Handlers"].is_a?(Hash) ? web["Handlers"] : {}
      puts h.keys.sort.map { |k| "#{k}=#{h[k]["Proxy"]}" }.join(",")
    '
}

sv_ts_funnel() {
  local port=$1 on=${2:-on}
  SV_TSP=$SV_ST/tailscale_serve.json SV_TPORT=$port SV_TON=$on SV_THOST=$sv_ts_host \
    /usr/bin/ruby -rjson -e '
      p, port, on, host = ENV.values_at("SV_TSP", "SV_TPORT", "SV_TON", "SV_THOST")
      doc = (JSON.parse(File.read(p)) rescue nil)
      doc = {} unless doc.is_a?(Hash)
      doc["AllowFunnel"] = {} unless doc["AllowFunnel"].is_a?(Hash)
      key = host + ":" + port
      if on == "on"
        doc["AllowFunnel"][key] = true
      else
        doc["AllowFunnel"].delete(key)
      end
      File.write(p, JSON.generate(doc) + "\n")
    '
}

sv_ts_line() {
  [[ -f $SV_ST/tailscale.log ]] || return 1
  local line
  line=$(grep -n -F -- "$1" "$SV_ST/tailscale.log" | head -1 | cut -d: -f1)
  [[ -n $line ]] || return 1
  printf '%s\n' "$line"
}

sv_ts_mutations() {
  [[ -f $SV_ST/tailscale.log ]] || { printf 0; return 0; }
  grep -c -E '^serve .*--bg' "$SV_ST/tailscale.log" || true
}

sv_has_problem() {
  printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].to_a.any?{|p| p["id"]==ARGV[0]}.to_s' "$1"
}

sv_tcp_listener_start() {
  local port_file=$SV_T/listener.port err=$SV_T/listener.err
  rm -f "$port_file" "$err"
  /usr/bin/ruby -rsocket -e '
    port_file = ARGV[0]
    parent = Process.ppid
    srv = TCPServer.new("127.0.0.1", 0)
    tmp = port_file + ".tmp"
    File.write(tmp, "#{srv.addr[1]}\n")
    File.rename(tmp, port_file)
    loop do
      if IO.select([srv], nil, nil, 0.2)
        begin
          sock = srv.accept_nonblock
          sock.close
        rescue IO::WaitReadable, Errno::EAGAIN, Errno::ECONNABORTED, Errno::EPIPE
          nil
        end
      end
      break if Process.ppid != parent
    end
  ' "$port_file" </dev/null >/dev/null 2>"$err" &
  SV_TCP_LISTENER_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do
    if [[ -s $port_file ]]; then
      SV_TCP_LISTENER_PORT=$(<"$port_file")
      [[ $SV_TCP_LISTENER_PORT =~ ^[0-9]+$ ]] || fail "the disposable listener wrote a bad port: $SV_TCP_LISTENER_PORT"
      return 0
    fi
    kill -0 "$SV_TCP_LISTENER_PID" 2>/dev/null || break
    sleep 0.05
  done
  fail "the disposable listener did not start: $(cat "$err" 2>/dev/null)"
}

sv_tcp_listener_stop() {
  local pid=${SV_TCP_LISTENER_PID:-}
  SV_TCP_LISTENER_PID=''
  [[ -n $pid ]] || return 0
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

sv_unix_listener_start() {
  local path=$1 ready=$SV_T/unix.ready err=$SV_T/unix.err
  rm -f "$path" "$ready" "$err"
  /usr/bin/ruby -rsocket -e '
    path, ready = ARGV
    parent = Process.ppid
    srv = UNIXServer.new(path)
    File.write(ready, "ready\n")
    loop do
      if IO.select([srv], nil, nil, 0.2)
        begin
          sock = srv.accept_nonblock
          sock.close
        rescue IO::WaitReadable, Errno::EAGAIN, Errno::ECONNABORTED, Errno::EPIPE
          nil
        end
      end
      break if Process.ppid != parent
    end
  ' "$path" "$ready" </dev/null >/dev/null 2>"$err" &
  SV_UNIX_LISTENER_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do
    if [[ -s $ready ]]; then return 0; fi
    kill -0 "$SV_UNIX_LISTENER_PID" 2>/dev/null || break
    sleep 0.05
  done
  fail "the disposable unix listener did not start: $(cat "$err" 2>/dev/null)"
}

sv_unix_listener_stop() {
  local pid=${SV_UNIX_LISTENER_PID:-}
  SV_UNIX_LISTENER_PID=''
  [[ -n $pid ]] || return 0
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

sv_free_tcp_port() {
  /usr/bin/ruby -rsocket -e 'srv = TCPServer.new("127.0.0.1", 0); print srv.addr[1]; srv.close'
}

t_50_1() {
  sv_fixture
  sv_parse_services $'format: 1\nservices:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n  - name: two\n    run: ["store:bin/two"]\n    as: owner\n    when: at 20:00\n    limit: 4h\n'
  sv_parse_ok 'a valid services list'
  assert_eq one,two "$(printf '%s' "$sv_parse_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"].map{|s| s["name"]}.join(",")')" 'two services parse'
  assert_eq 14400 "$(printf '%s' "$sv_parse_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][1]["limit"]')" 'limit is converted to seconds'
  sv_parse_services $'services:\n  - name: Bad\n    run: ["store:bin/x"]\n    when: always\n'
  sv_parse_bad 78 'an invalid name'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/x"]\n    when: always\n  - name: one\n    run: ["store:bin/y"]\n    when: on call\n'
  sv_parse_bad 78 'a repeated name'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/x"]\n    when: always\n    extra: 1\n'
  sv_parse_bad 78 'an unknown field'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/x"]\n    when: always\n    when: on call\n'
  sv_parse_bad 78 'a duplicate YAML field'
}

t_50_2() {
  sv_fixture
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one", --config, "store:one.yml"]\n    when: on call\n'
  sv_parse_ok 'a store program with a store config'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n'
  sv_parse_ok 'a store program without a config'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one", --config, /etc/passwd]\n    when: always\n'
  sv_parse_bad 78 'a --config outside the store'
  sv_parse_services $'services:\n  - name: one\n    run: ["tool:demo/bin/demo"]\n    when: always\n'
  sv_parse_bad 78 'a tool run without --config'
  sv_parse_services $'services:\n  - name: one\n    run: ["tool:demo/bin/demo", --config, "store:demo.yml"]\n    when: always\n'
  sv_parse_ok 'a tool run with a store config'
  sv_parse_services $'services:\n  - name: one\n    run: ["source:owner/run.sh"]\n    as: agent\n    when: always\n'
  sv_parse_bad 78 'source: for the agent'
  mkdir -p "$SV_T/svc/owner"
  printf '#!/bin/sh\n' >"$SV_T/svc/owner/run.sh"
  sv_parse_services $'services:\n  - name: one\n    run: ["source:owner/run.sh"]\n    as: owner\n    when: always\n'
  sv_parse_bad 78 'source: without an owner_only list'
  sv_parse_services $'services:\n  - name: one\n    run: ["source:owner/run.sh"]\n    as: owner\n    when: always\n' '{}' '["owner"]'
  sv_parse_ok 'source: for the owner inside owner_only'
  sv_parse_services $'services:\n  - name: one\n    run: ["source:other/run.sh"]\n    as: owner\n    when: always\n' '{}' '["owner"]'
  sv_parse_bad 78 'source: outside owner_only'
}

t_50_3() {
  sv_fixture
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: every 0s\n'
  sv_parse_bad 78 'every zero seconds'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: at 24:00\n'
  sv_parse_bad 78 'an invalid time'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: on call\n    allowed_args: ["[unclosed"]\n'
  sv_parse_bad 78 'an invalid allowed argument pattern'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n    allowed_args: [ok]\n'
  sv_parse_bad 78 'allowed_args without on call'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n    route: /one\n'
  sv_parse_bad 78 'a route without upstream'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n    upstream: 8080\n'
  sv_parse_bad 78 'an upstream without route'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n    route: /one\n    upstream: 10.0.0.5:8080\n'
  sv_parse_bad 78 'a non-loopback upstream'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n    route: /same\n    upstream: 8080\n  - name: two\n    run: ["store:bin/two"]\n    when: always\n    route: /same\n    upstream: 8081\n'
  sv_parse_bad 78 'a repeated route'
  sv_parse_services $'services:\n  - name: one\n    run: ["store:bin/one"]\n    when: every 10s\n    route: /one/two\n    upstream: unix:/tmp/one.sock\n    limit: 5m\n  - name: two\n    run: ["store:bin/two"]\n    when: every 5s\n'
  sv_parse_ok 'a nested route with a unix upstream'
  assert_eq 300 "$(printf '%s' "$sv_parse_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][0]["limit"]')" 'limit is seconds'
  assert_eq 1800 "$(printf '%s' "$sv_parse_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][1]["limit"]')" 'default limit is 30m'
}

t_50_4() {
  cp_fixture
  printf 'services:\n  - name: one\n    run: ["store:bin/run"]\n    when: always\n' >"$CP_SRC/services.yml"
  mkdir -p "$CP_SRC/bin" "$CP_SRC/owner/sub"
  printf '#!/bin/sh\n' >"$CP_SRC/bin/run"
  printf 'secret\n' >"$CP_SRC/owner/conf.yml"
  printf 'nested secret\n' >"$CP_SRC/owner/sub/note.txt"
  printf '#!/bin/sh\necho nested\n' >"$CP_SRC/owner/sub/run.sh"
  chmod 644 "$CP_SRC/owner/sub/note.txt"
  chmod 755 "$CP_SRC/owner/sub/run.sh"
  printf 'places: []\nowner_only:\n  - owner\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local m=$CP_DATA/services/$CP_COMMIT.json
  local copy=$CP_DATA/commits/$CP_COMMIT
  [[ -f $m && ! -L $m ]] || fail 'services manifest missing'
  assert_eq 600 "$(stat -f '%Lp' "$m")" 'services manifest is private'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"][0]["name"]' "$m")" 'manifest holds the service'
  assert_eq 700 "$(stat -f '%Lp' "$copy")" 'owner commit copy is closed'
  assert_eq 700 "$(stat -f '%Lp' "$copy/owner")" 'owner subfolder is private'
  assert_eq 700 "$(stat -f '%Lp' "$copy/owner/sub")" 'nested owner subfolder is private'
  assert_eq 400 "$(stat -f '%Lp' "$copy/owner/sub/note.txt")" 'nested private file is owner read only'
  assert_eq 500 "$(stat -f '%Lp' "$copy/owner/sub/run.sh")" 'nested private program is owner read and run only'
  assert_eq secret "$(<"$copy/owner/conf.yml")" 'owner_only file is in the closed copy'
  assert_eq 'nested secret' "$(<"$copy/owner/sub/note.txt")" 'nested owner_only file is in the closed copy'
  [[ ! -e $CP_STORE/$CP_COMMIT/owner ]] || fail 'owner_only file reached the agent store'
  printf 'services:\n  - name: one\n    run: ["store:bin/run"]\n    when: nonsense\n' >"$CP_SRC2/services.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'invalid services stop the delivery'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'bad services kept the old current'
  [[ ! -e $CP_DATA/services/$CP_COMMIT2.json ]] || fail 'a refused services manifest was written'
}

t_50_5() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq off "$(sv_fact one)" 'a declared service is off by default'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'an off service wrote a plist'
  assert_eq 0 "$(sv_launch_count bootstrap)" 'an off service did not bootstrap'
  [[ -f $SV_STORE/services.json && -f $SV_STORE/services-agent.json ]] || fail 'runtime manifests missing'
  assert_eq 600 "$(stat -f '%Lp' "$SV_STORE/services.json")" 'owner runtime manifest is private'
  assert_eq 444 "$(stat -f '%Lp' "$SV_STORE/services-agent.json")" 'agent runtime manifest is read only'
  assert_eq '' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"].map{|s| s["name"]}.join(",")' "$SV_STORE/services-agent.json")" 'owner service is not in the agent manifest'
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always agent)"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"].map{|s| s["name"]}.join(",")' "$SV_STORE/services-agent.json")" 'agent service is in the agent manifest'
  assert_eq false "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"][0]["enabled"].to_s' "$SV_STORE/services-agent.json")" 'agent manifest says off by default'
}

t_50_6() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  [[ -f $plist && ! -L $plist ]] || fail 'owner service plist missing'
  assert_eq 644 "$(stat -f '%Lp' "$plist")" 'plist mode is 644'
  grep -q '<string>underground.svc.one</string>' "$plist" || fail 'plist label is wrong'
  grep -q '<string>Background</string>' "$plist" || fail 'plist lacks the headless session type'
  grep -q '<key>KeepAlive</key>' "$plist" || fail 'always service lacks KeepAlive'
  grep -q '<string>--job</string>' "$plist" || fail 'plist does not run ug-run --job'
  grep -q "$SV_ROOT/bin/ug-run" "$plist" || fail 'plist does not name the installed runner'
  assert_eq 1 "$(sv_launch_count 'bootstrap user/')" 'owner service bootstrapped in the user domain'
  assert_eq 1 "$(sv_launch_count 'enable user/')" 'owner service enabled'
  assert_eq 'on (always)' "$(sv_fact one)" 'status fact says on'
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 1 "$(sv_launch_count 'bootstrap user/')" 'unchanged service is not bootstrapped again'
  sv_engine_run "$SV_COMMIT" ''
  [[ ! -e $plist ]] || fail 'switched-off service plist remains'
  assert_eq 1 "$(sv_launch_count 'bootout user/')" 'switched-off service was booted out'
}

t_50_7() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  cj_receiver_walls_env
  cat >"$SV_T/recv.rb" <<'RUBY'
require 'json'
require 'services'
raw = ARGV[0]
begin
  out = UG::Services::Receiver.new(raw).run
  puts JSON.generate('ok' => true, 'result' => out)
rescue UG::Services::Receiver::Refused => e
  puts JSON.generate('ok' => false, 'reason' => e.reason)
end
RUBY
  cat >"$SV_T/job.rb" <<'RUBY'
require 'json'
name = ARGV[0] || 'one'
kind = ARGV[1] || 'every'
spec = { 'name' => name, 'when_kind' => kind, 'interval' => (kind == 'every' ? 60 : nil),
         'calendar' => (kind == 'at' ? [1, 2] : nil),
         'log' => File.join(ENV['SV_AGENT_HOME'], '.local/state/underground/services', "#{name}.log") }
req = { 'format' => 1, 'user' => 'underground', 'owner' => 'owner', 'home' => ENV['SV_AGENT_HOME'],
        'root' => ENV['SV_ROOT'], 'store' => File.join(ENV['SV_ROOT'], 'config'), 'action' => 'apply',
        'jobs' => { name => spec } }
puts JSON.generate(req)
RUBY
  local req out
  req=$(/usr/bin/ruby "$SV_T/job.rb" one every)
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req" 2>"$SV_T/recv.err") || fail "receiver crashed: $(<"$SV_T/recv.err")"
  assert_eq true "$(printf '%s' "$out" | sv_jget ok)" "receiver accepts a valid job ($out)"
  local plist=$SV_AGENT_HOME/Library/LaunchAgents/underground.svc.one.plist
  [[ -f $plist && ! -L $plist ]] || fail 'agent plist missing'
  grep -q '<string>underground.svc.one</string>' "$plist" || fail 'agent plist label is wrong'
  grep -q '<integer>60</integer>' "$plist" || fail 'agent plist lost the interval'
  grep -q '<string>Background</string>' "$plist" || fail 'agent plist lacks the headless session type'
  local shell_req='{"format":1,"user":"underground","owner":"owner","home":"'$SV_AGENT_HOME'","root":"'$SV_ROOT'","store":"'$SV_STORE'","action":"status","names":["one"]}'
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$shell_req" 2>/dev/null) || fail 'receiver status crashed'
  local status_out=$out
  local valid_req=$req
  req=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["jobs"]["one"]["log"]="/tmp/x.log"; puts JSON.generate(d)' <<<"$valid_req")
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req" 2>/dev/null) || fail 'receiver crashed on a bad job'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a log outside the agent state folder is refused'
  assert_eq unsafe_job "$(printf '%s' "$out" | sv_jget reason)" 'bad job reason is unsafe_job'
  req=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["jobs"]["one"]["name"]="two"; puts JSON.generate(d)' <<<"$valid_req")
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req" 2>/dev/null) || fail 'receiver crashed on a mismatched name'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a job spec with another name is refused'
  assert_eq unsafe_job "$(printf '%s' "$out" | sv_jget reason)" 'a mismatched job name is unsafe_job'
  local req_at
  req_at=$(/usr/bin/ruby "$SV_T/job.rb" one at)
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req_at" 2>/dev/null) || fail 'receiver crashed on an at job'
  assert_eq true "$(printf '%s' "$out" | sv_jget ok)" 'receiver accepts a valid at job'
  local bad_at
  bad_at=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["jobs"]["one"]["calendar"]=[24,0]; puts JSON.generate(d)' <<<"$req_at")
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$bad_at" 2>/dev/null) || fail 'receiver crashed on a bad hour'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'an hour outside 0..23 is refused'
  assert_eq unsafe_job "$(printf '%s' "$out" | sv_jget reason)" 'a bad hour is unsafe_job'
  bad_at=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["jobs"]["one"]["calendar"]=[1,60]; puts JSON.generate(d)' <<<"$req_at")
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$bad_at" 2>/dev/null) || fail 'receiver crashed on a bad minute'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a minute outside 0..59 is refused'
  assert_eq unsafe_job "$(printf '%s' "$out" | sv_jget reason)" 'a bad minute is unsafe_job'
  chmod 755 "$SV_AGENT_HOME"
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req_at" 2>/dev/null) || fail 'receiver crashed on an open agent home'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'an agent home open to others is refused'
  assert_eq wall "$(printf '%s' "$out" | sv_jget reason)" 'an open agent home is a wall refusal'
  chmod 700 "$SV_AGENT_HOME"
  chmod 555 "$SV_ROOT"
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req_at" 2>/dev/null) || fail 'receiver crashed on an unsafe root'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a protected root with the wrong mode is refused'
  assert_eq wall "$(printf '%s' "$out" | sv_jget reason)" 'an unsafe protected root is a wall refusal'
  chmod 755 "$SV_ROOT"
  out=$(SV_OWNER_UID=1 /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req_at" 2>/dev/null) || fail 'receiver crashed on an untrusted owner'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a folder owned by another user is refused'
  assert_eq wall "$(printf '%s' "$out" | sv_jget reason)" 'an untrusted owner is a wall refusal'
  out=$(SV_OWNER_PW_HOME=$SV_T/missing_owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req_at" 2>/dev/null) || fail 'receiver crashed on a missing owner home'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a missing owner home is refused'
  assert_eq wall "$(printf '%s' "$out" | sv_jget reason)" 'a missing owner home is a wall refusal'
  chmod 755 "$SV_ROOT/bin/ug-run"
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req_at" 2>/dev/null) || fail 'receiver crashed on a writable runner'
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" 'a writable service runner is refused'
  assert_eq unsafe_store "$(printf '%s' "$out" | sv_jget reason)" 'a writable runner is an unsafe_store refusal'
  chmod 555 "$SV_ROOT/bin/ug-run"
  cj_receiver_walls_done
  assert_eq true "$(printf '%s' "$status_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts (d["ok"] && d["result"]["jobs"]["one"]["loaded"]).to_s')" 'receiver reports a loaded job'
}

t_50_8() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' agent)"
  sv_engine_run "$SV_COMMIT" 'one'
  [[ -s $SV_ST/ssh.log ]] || fail 'agent service did not reach the receiver over ssh'
  local req
  req=$(/usr/bin/ruby -rjson -e 'lines=File.readlines(ARGV[0]).map{|l| JSON.parse(l)}; puts JSON.generate(lines.find{|r| r["action"]=="apply"} || {})' "$SV_ST/ssh.log")
  assert_eq apply "$(printf '%s' "$req" | sv_jget action)" 'receiver request is apply'
  assert_eq 60 "$(printf '%s' "$req" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["jobs"]["one"]["interval"]')" 'receiver got the schedule'
  assert_eq "on (every 60s)" "$(sv_fact one)" 'agent service status is on'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"].map{|s| s["name"]}.join(",")' "$SV_STORE/services-agent.json")" 'agent manifest lists the agent service'
  : >"$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].any?{|p| p["id"]=="service:one"}.to_s')" 'an unreachable agent is a service problem, not a sync crash'
}

t_50_9() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  mkdir -p "$SV_ROOT/tools/demo/1.0" "$SV_ROOT/tools/demo"
  ln -s 1.0 "$SV_ROOT/tools/demo/current"
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][0]["requires"]={"name"=>"demo","version"=>"1.0"}; File.write(p, JSON.generate(d))' "$SV_DATA/services/$SV_COMMIT.json"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq '' "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["held"].join(",")')" 'installed required tool starts the service'
  mkdir -p "$SV_STORE/$SV_COMMIT2/bin"
  printf '#!/bin/sh\nexit 2\n' >"$SV_STORE/$SV_COMMIT2/bin/run"
  chmod 555 "$SV_STORE/$SV_COMMIT2/bin/run"
  sv_manifest "$SV_COMMIT2" "$(sv_service_json one 'every 60s' owner)"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["commit"]=ARGV[1]; d["services"][0]["requires"]={"name"=>"demo","version"=>"2.0"}; File.write(p, JSON.generate(d))' "$SV_DATA/services/$SV_COMMIT2.json" "$SV_COMMIT2"
  sv_engine_run "$SV_COMMIT2" 'one'
  assert_eq one "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["held"].join(",")')" 'a missing tool version holds the service'
  assert_eq "$SV_COMMIT" "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"]["one"]["commit"]' "$SV_DATA/services.applied.json")" 'held service keeps the previous launcher'
  mkdir -p "$SV_ROOT/tools/demo/2.0"
  ln -sfn 2.0 "$SV_ROOT/tools/demo/current"
  sv_engine_run "$SV_COMMIT2" 'one'
  assert_eq "$SV_COMMIT2" "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"]["one"]["commit"]' "$SV_DATA/services.applied.json")" 'installing the tool version starts the new launcher'
}

t_50_10() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" '{"format":1,"commit":"0123456789abcdef0123456789abcdef01234567","owner_only":[],"tools":{},"services":[{"name":"web","run":["store:bin/run"],"as":"owner","when":"always","when_kind":"always","interval":null,"calendar":null,"requires":null,"route":"/web","upstream":"http://127.0.0.1:8123","allowed_args":[],"limit":null}]}'
  sv_engine_run "$SV_COMMIT" 'web'
  grep -q -- 'serve --bg --yes --https=8443 --set-path=/web http://127.0.0.1:8123' "$SV_ST/tailscale.log" || fail 'route was not set with the proxy port'
  assert_eq 8443 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"][0]["port"]' "$SV_DATA/services.applied.json")" 'applied route remembers the port'
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq 0 "$(sv_ts_mutations)" 'unchanged route is not set again'
  rm -f "$SV_ST/tailscale_serve.json"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'sync restores a missing route on a free port'
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  grep -q -- 'set-path=/web off' "$SV_ST/tailscale.log" || fail 'removed route was not turned off'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'removed route leaves applied state'
  : >"$SV_ST/tailscale_fail"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].any?{|p| p["id"].to_s.start_with?("service-route:")}.to_s')" 'a tailscale failure is reported'
  rm -f "$SV_ST/tailscale_fail"
}

t_50_11() {
  sv_fixture
  local owner
  owner=$(id -un)
  cat >"$SV_T/msgs.rb" <<'RUBY'
require 'json'
require 'messages'
cfg = { 'account' => { 'owner' => ENV['SV_REAL_OWNER'], 'folder' => ENV['SV_T'] }, 'every' => 60, 'log_days' => 30 }
data = ENV['SV_DATA']
pub = File.join(ENV['SV_T'], 'published.json')
result = {
  'placed' => ['a'], 'held' => [], 'moved' => [], 'unpushed' => false,
  'services' => {
    'facts' => [{ 'name' => 'service web', 'text' => 'on (always)' }],
    'held' => ['slow'],
    'problems' => [{ 'id' => 'service:web', 'text' => 'service web failed: it keeps crashing', 'do' => 'read the log with: ug-log web' }]
  }
}
status = UG::Messages.new(cfg, data, pub).record(commit: 'a' * 40, result: result, error: nil)
puts JSON.generate(status)
RUBY
  sv_engine_out=$(SV_REAL_OWNER="$owner" SV_DATA="$SV_DATA" SV_T="$SV_T" /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$SV_T/msgs.rb" 2>"$SV_T/msgs.err") || fail "messages crashed: $(<"$SV_T/msgs.err")"
  assert_eq attention "$(printf '%s' "$sv_engine_out" | sv_jget state)" 'service problems make the status attention'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["facts"].any?{|f| f["name"]=="service web" && f["text"]=="on (always)"}.to_s')" 'status carries the service fact'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["messages"].any?{|m| m["id"]=="service:web"}.to_s')" 'status carries the service problem'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts (d["messages"].any?{|m| m["id"]=="service-held"} && d["facts"].any?{|f| f["name"]=="services held"}).to_s')" 'status carries held services'
}

sv_runner_fixture() {
  sv_fixture
  local copy=$SV_T/core
  cp -R "$UG_REPO_ROOT/core" "$copy" || fail 'cannot copy core'
  cat >"$copy/lib/guard.rb" <<'RUBY'
module UG
  class Guard
    def initialize(config)
      @config = config
    end
    def check_start!(paths: [])
      if ENV['SV_GUARD_LOG']
        File.open(ENV['SV_GUARD_LOG'], 'a') do |f|
          f.puts(JSON.generate('folder' => @config['account']['folder'], 'paths' => paths))
        end
      end
      raise UG::Error.new(77, 'guard-wall', 'a wall is open', 'fix the walls') if ENV['SV_GUARD_FAIL'] == '1'
      true
    end
  end
end
RUBY
  # These fixtures live in the temp folder of the test account, so the runner gets one of its own.
  mkdir -p "$SV_T/agent-temp" || fail 'cannot make the agent temp folder'
  printf '\nUG::Services::Confinement.define_singleton_method(:temp_dirs) { ["%s"] }\n' "$SV_T/agent-temp" \
    >>"$copy/lib/services.rb" || fail 'cannot set the agent temp folder'
  SV_CORE=$copy
  printf '#!/bin/sh\necho "args:$*"\nexit 0\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  cat >"$SV_T/manifest.rb" <<'RUBY'
require 'json'
role = ENV['SV_AS'] || 'agent'
acct = { 'name' => 'underground', 'owner' => 'owner', 'folder' => ENV['SV_ROOT'] }
services = JSON.parse(ENV['SV_SERVICES'])
doc = { 'format' => 1, 'commit' => '0123456789abcdef0123456789abcdef01234567', 'account' => acct, 'services' => services }
if ENV['SV_WRITABLE'].to_s != ''
  doc['writable'] = JSON.parse(ENV['SV_WRITABLE'])
  doc['protected'] = JSON.parse(ENV['SV_PROTECTED'].to_s == '' ? '[]' : ENV['SV_PROTECTED'])
end
File.write(File.join(ENV['SV_STORE'], role == 'owner' ? 'services.json' : 'services-agent.json'), JSON.generate(doc))
RUBY
  export SV_STORE
}

sv_runner_run() {
  local json=$1
  shift
  SV_SERVICES="$json" /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_T/manifest.rb" || fail 'cannot write runner manifest'
  SV_RUN_RC=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" "$@" >"$SV_T/run.out" 2>"$SV_T/run.err" || SV_RUN_RC=$?
}

sv_agent_service() {
  local limit=${1:-1}
  printf '[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":["--status","job-[a-z]+"],"limit":%s,"argv":["%s","job-a"],"paths":["%s"],"enabled":true,"held":false}]' \
    "$limit" "$SV_ROOT/prog.sh" "$SV_ROOT/prog.sh"
}

t_50_12() {
  sv_runner_fixture
  local svc
  svc=$(sv_agent_service 1)
  export SV_AS=agent
  sv_runner_run "$svc" ask --status
  assert_eq 0 "$SV_RUN_RC" "allowed on-call run succeeds ($(<"$SV_T/run.err"))"
  assert_contains 'args:job-a --status' "$(<"$SV_T/run.out")" 'child receives the allowed argument'
  sv_runner_run "$svc" ask --bad
  assert_eq 2 "$SV_RUN_RC" 'a disallowed argument is refused'
  sv_runner_run "$svc" --json ask --status
  assert_eq 0 "$SV_RUN_RC" 'json on-call run succeeds'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["runner_exit"]==0 && d["child_exit"]==0 && d["stdout"].include?("args:job-a --status") && d.key?("stderr"))' "$SV_T/run.out" || fail 'json output shape is wrong'
  printf '#!/bin/sh\nexit 3\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  sv_runner_run "$svc" ask --status
  assert_eq 3 "$SV_RUN_RC" 'default exit is the child exit code'
  sv_runner_run "$svc" --runner-code ask --status
  assert_eq 0 "$SV_RUN_RC" 'runner-code exits the runner code'
  printf '#!/bin/sh\nsleep 5\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  sv_runner_run "$svc" --json ask
  assert_eq 124 "$SV_RUN_RC" 'a timed-out run uses 124'
  local state=$SV_AGENT_HOME/.local/state/underground/services/ask.json
  assert_eq timeout "$(sv_jget pending reason <"$state")" 'the timed-out side effect stays pending'
  sv_runner_run "$svc" --json ask
  assert_eq 76 "$SV_RUN_RC" 'a timed-out side effect refuses a blind retry'
  mkdir -p "$SV_STORE/receipts" || fail 'cannot make the receipt folder'
  chmod 755 "$SV_STORE/receipts"
  /usr/bin/ruby -rjson -e '
    st = JSON.parse(File.read(ARGV[0]))
    p = st.fetch("pending")
    receipt = { "format" => 1, "service" => "ask", "action" => p["id"],
                "generation" => p["generation"], "outcome" => "confirmed" }
    File.write(ARGV[1], JSON.generate(receipt) + "\n")
  ' "$state" "$SV_STORE/receipts/ask.receipt.json" || fail 'cannot write the test receipt'
  chmod 600 "$SV_STORE/receipts/ask.receipt.json"
  SV_AS=agent /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --reconcile ask \
    >"$SV_T/reconcile.out" 2>"$SV_T/reconcile.err" || fail 'reconcile after timeout failed'
  assert_contains 'effect confirmed' "$(<"$SV_T/reconcile.out")" 'the timeout receipt reconciled the action'
  sv_runner_run "$svc" --job ask
  assert_eq 2 "$SV_RUN_RC" 'a launchd job cannot invoke an on-call service'
  printf '#!/bin/sh\nprintf "\\\\377"\n' >"$SV_ROOT/prog.sh"
  sv_runner_run "$svc" --json ask
  assert_eq 0 "$SV_RUN_RC" 'non-UTF8 child output still gives a JSON response'
  assert_eq ' ' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0])).fetch("stdout")' "$SV_T/run.out")" 'unreadable bytes are scrubbed'
  printf '#!/bin/sh\nexit 0\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  local owner_svc='[{"name":"own","as":"owner","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'$SV_ROOT/prog.sh'"],"paths":[],"enabled":true,"held":false}]'
  sv_runner_run "$owner_svc" own
  assert_eq 2 "$SV_RUN_RC" 'the agent is refused an owner service'
  sv_runner_run '[{"name":"off","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'$SV_ROOT/prog.sh'"],"paths":[],"enabled":false,"held":false}]' off
  assert_eq 2 "$SV_RUN_RC" 'a switched-off service is refused'
  export SV_GUARD_FAIL=1
  sv_runner_run "$svc" ask
  assert_eq 77 "$SV_RUN_RC" 'an open wall stops the start'
  sv_runner_run "${svc/on_call/always}" --job ask
  assert_eq 77 "$SV_RUN_RC" 'a scheduled start refuses an open wall'
  assert_eq true "$(sv_jget start_failed <"$SV_AGENT_HOME/.local/state/underground/services/ask.json")" 'a refused scheduled start reaches service state'
  unset SV_GUARD_FAIL
  export SV_GUARD_LOG=$SV_T/guard.log
  : >"$SV_GUARD_LOG"
  sv_runner_run "$svc" ask
  assert_eq 0 "$SV_RUN_RC" 'a guarded start succeeds'
  grep -q "$SV_ROOT/prog.sh" "$SV_GUARD_LOG" || fail 'guard did not see the program path'
  unset SV_GUARD_LOG
  printf '#!/bin/sh\necho job\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  sv_runner_run "${svc/on_call/always}" --job ask
  assert_eq 0 "$SV_RUN_RC" "job mode runs the wrapper ($(<"$SV_T/run.err"))"
  assert_eq false "$(sv_jget start_failed <"$SV_AGENT_HOME/.local/state/underground/services/ask.json")" 'a good run clears the start failure'
  grep -q 'service ask exited 0' "$SV_AGENT_HOME/.local/state/underground/log.jsonl" || fail 'job mode writes a common log line'
}

t_50_13() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'at 01:02' owner)"
  sv_config
  cat >"$SV_T/sw.rb" <<'RUBY'
require 'json'
require 'etc'
require 'switch'
cfg = UG.config(ENV['SV_T'] + '/host.yml')
sw = UG::Switch.new(cfg)
sw.wait = 2
  action = ARGV.shift
  begin
    r = action == 'on' ? sw.on(ARGV[0]) : (action == 'off' ? sw.off(ARGV[0]) : sw.status)
    puts JSON.generate('ok' => true, 'result' => r)
  rescue UG::Error => e
    puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'message' => e.message, 'action' => e.action.to_s)
  end
RUBY
  cat >"$SV_T/prep.rb" <<'RUBY'
require 'json'
require 'etc'
require 'services'
cfg = UG.config(ENV['SV_T'] + '/host.yml')
e = UG::Services::Engine.new(cfg, File.join(ENV['SV_ROOT'], 'owner'), File.join(ENV['SV_ROOT'], 'config'))
e.set_enabled([])
e.apply(commit: ARGV[0])
RUBY
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  local out plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local sdir=$SV_OWNER_HOME/.local/state/underground/services
  mkdir -p "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" "$sdir"
  chmod 700 "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" "$sdir"
  printf '{"format":1,"name":"one","commit":"%s","last_start":"2020-01-01T00:00:00Z","last_end":"2020-01-01T00:00:00Z","last_exit":2,"timeout":false,"limit":null,"runs":4,"failures":2,"start_failed":true}\n' "$SV_COMMIT" >"$sdir/one.json"
  chmod 600 "$sdir/one.json"
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json status 2>"$SV_T/sw.err") || fail "switch cli crashed: $(<"$SV_T/sw.err")"
  assert_eq 1 "$(printf '%s' "$out" | sv_jget format)" 'switch cli prints format 1 status'
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" on one 2>"$SV_T/sw.err") || fail "switch on crashed: $(<"$SV_T/sw.err")"
  assert_eq true "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["ok"].to_s')" "switch on succeeds ($out)"
  assert_eq true "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["start_failed"].to_s' "$sdir/one.json")" 'an at switch on does not veto on stale start_failed'
  [[ -f $plist ]] || fail 'switch on did not write the plist'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'switch on records the enabled service'
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" on one 2>"$SV_T/sw.err") || fail "switch on twice crashed: $(<"$SV_T/sw.err")"
  assert_eq 2 "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["code"]')" 'switching on twice is refused'
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" off one 2>"$SV_T/sw.err") || fail "switch off crashed: $(<"$SV_T/sw.err")"
  assert_eq true "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["ok"].to_s')" "switch off succeeds ($out)"
  [[ ! -e $plist ]] || fail 'switch off did not remove the plist'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'switch off clears the enabled list'
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" off one 2>"$SV_T/sw.err") || fail "switch off twice crashed: $(<"$SV_T/sw.err")"
  assert_eq 2 "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["code"]')" 'switching off twice is refused'
}

t_50_14() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  sv_config
  mkdir -p "$SV_T/old"
  sv_proof_fixture one
  printf '<plist><dict><key>Label</key><string>com.old.one</string></dict></plist>\n' >"$SV_T/old/old.plist"
  cat >"$SV_T/sw.rb" <<'RUBY'
require 'json'
require 'etc'
require 'switch'
require File.join(ENV.fetch('UG_REPO_ROOT'), 'migrate/handover')
cfg = UG.config(ENV['SV_T'] + '/host.yml')
sw = UG::Handover.new(cfg)
args = ARGV.dup
sw.wait = 1
if args[0] == '--old'
  sw.old_target = args[1]
  sw.old_plist = args[2]
  args = args[3..-1]
end
while args.first && args.first.start_with?('--')
  opt = args.shift
  val = args.shift
  case opt
  when '--resource' then sw.resource = val
  when '--receipt' then sw.receipt = val
  when '--move-id' then sw.move_id = val
  else raise ArgumentError, "unknown option #{opt}"
  end
end
action = args.shift
begin
  r = action == 'on' ? sw.on(args[0]) : sw.off(args[0])
  puts JSON.generate('ok' => true, 'result' => r)
rescue UG::Error => e
  puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'message' => e.message)
end
RUBY
  cat >"$SV_T/prep.rb" <<'RUBY'
require 'json'
require 'etc'
require 'services'
cfg = UG.config(ENV['SV_T'] + '/host.yml')
e = UG::Services::Engine.new(cfg, File.join(ENV['SV_ROOT'], 'owner'), File.join(ENV['SV_ROOT'], 'config'))
e.set_enabled([])
e.apply(commit: ARGV[0])
RUBY
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  mkdir -p "$SV_ST/loaded" "$SV_ST/mode"
  : >"$SV_ST/loaded/gui_501_com_old_one"
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_one"
  : >"$SV_ST/noruns"
  local out plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || fail "switch crashed: $(<"$SV_T/sw.err")"
  assert_eq 124 "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["code"]')" 'a missing good run times out'
  [[ ! -e $plist ]] || fail 'failed switch left the new plist behind'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'failed switch restored the off state'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'rollback did not restart the old service'
  printf 'move2\n' >"$SV_ST/proof_receipt_move"
  SV_PROOF_FLAGS=(--resource "$SV_PROOF_RES" --receipt "$SV_PROOF_REC" --move-id move2)
  rm -f "$SV_ST/noruns"
  printf 'always\n' >"$SV_ST/mode/gui_501_com_old_one"
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || fail "switch crashed: $(<"$SV_T/sw.err")"
  assert_eq 75 "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["code"]')" 'a running old service blocks the switch'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'blocked switch left the new service off'
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_one"
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || fail "switch crashed: $(<"$SV_T/sw.err")"
  assert_eq true "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["ok"].to_s')" "switch on with a good run succeeds ($out)"
  [[ -f $plist && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'switch on did not replace the old service'
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" off one 2>"$SV_T/sw.err") || fail "switch off crashed: $(<"$SV_T/sw.err")"
  assert_eq true "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["ok"].to_s')" "switch off starts the old service again ($out)"
  [[ ! -e $plist && -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'switch off did not restore the old service'
  [[ ! -s $SV_ST/sudo.log ]] || fail 'a gui old target does not use sudo'
}

t_50_15() {
  sv_fixture
  local owner out rc
  owner=$(id -un)
  # A fixed test agent name: the runner can itself be the underground account (Mac CI),
  # and an owner equal to the agent is refused.
  cat >"$SV_T/host.yml" <<YAML
account:
  name: ugtestagent
  owner: $owner
  folder: $SV_ROOT
  login_keys:
    - $SV_T/id_test.pub
source: file:///tmp/example.git
branch: next
proxy_port: 8443
YAML
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$SV_T/host.yml" 2>"$SV_T/v.err") || fail "validate failed: $(<"$SV_T/v.err")"
  assert_eq 8443 "$(printf '%s' "$out" | sv_jget proxy_port)" 'proxy_port is normalized'
  sed 's/^proxy_port: 8443$/proxy_port: 70000/' "$SV_T/host.yml" >"$SV_T/bad.yml"
  rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$SV_T/bad.yml" >/dev/null 2>&1 || rc=$?
  assert_eq 78 "$rc" 'a proxy_port above 65535 is refused'
  sed '/^proxy_port:/d' "$SV_T/host.yml" >"$SV_T/default.yml"
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$SV_T/default.yml" 2>/dev/null) || fail 'default proxy_port validate failed'
  assert_eq '' "$(printf '%s' "$out" | sv_jget proxy_port)" 'an omitted proxy_port has no implicit default'
  rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/config.rb" "$SV_T/host.yml" >/dev/null 2>"$SV_T/c.err" || rc=$?
  assert_eq 0 "$rc" "config.rb accepts proxy_port ($(<"$SV_T/c.err"))"
  rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/config.rb" "$SV_T/default.yml" >/dev/null 2>"$SV_T/c2.err" || rc=$?
  assert_eq 0 "$rc" "config.rb accepts a missing proxy_port ($(<"$SV_T/c2.err"))"
  csy_install
  local base=$CS_DIR/base.yml port
  cp "$CS_CONFIG" "$base"
  for port in 22 8377 443; do
    cp "$base" "$CS_CONFIG"
    printf 'proxy_port: %s\n' "$port" >>"$CS_CONFIG"
    csy_run --json
    assert_eq 78 "$CS_RC" "ug-sync refuses the live proxy_port $port ($CS_OUT)"
    assert_contains 'live port' "$CS_OUT" "ug-sync names the live port $port"
    assert_contains 'choose a test port' "$CS_OUT" "ug-sync says to choose a test port for $port"
  done
  [[ ! -L $CS_ROOT/config/current && ! -e $CS_PUBLISHED/underground.json ]] || fail 'a refused live proxy_port changed delivery or status'
}

t_50_16() {
  sv_fixture
  export SV_AS=agent SV_OWNER_UID=600
  mkdir -p "$SV_AGENT_HOME/.local/state/underground"
  chmod 700 "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" "$SV_AGENT_HOME/.local/state/underground"
  local log=$SV_AGENT_HOME/.local/state/underground/log.jsonl
  printf '%s\n' \
    '{"format":1,"time":"2026-12-26T01:00:00Z","level":"info","run":"1","block":"ask","text":"service ask exited 0"}' \
    '{"format":1,"time":"2026-12-26T01:00:01Z","level":"info","run":"2","block":"other","text":"another line"}' >"$log"
  chmod 600 "$log"
  printf '{"format":1,"commit":"0123456789abcdef0123456789abcdef01234567","account":{"name":"underground","owner":"owner","folder":"%s"},"services":[]}\n' "$SV_ROOT" >"$SV_STORE/services-agent.json"
  chmod 444 "$SV_STORE/services-agent.json"
  local out rc
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-log" --config "$SV_STORE/services-agent.json" ask 2>"$SV_T/log.err") || fail "agent ug-log failed: $(<"$SV_T/log.err")"
  assert_contains 'service ask exited 0' "$out" 'the agent reads its own service log'
  [[ $out != *another\ line* ]] || fail 'the agent ug-log did not filter the service name'
  chmod 644 "$log"
  rc=0; /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-log" --config "$SV_STORE/services-agent.json" ask >/dev/null 2>&1 || rc=$?
  assert_eq 78 "$rc" 'an agent log open to others is refused'
  chmod 600 "$log"
  mv "$log" "$log.real"
  ln -s "$log.real" "$log"
  rc=0; /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-log" --config "$SV_STORE/services-agent.json" ask >/dev/null 2>&1 || rc=$?
  assert_eq 78 "$rc" 'a symlinked agent log is refused'
}

t_50_17() {
  sv_fixture
  unset SV_PROXY
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" '{"format":1,"commit":"0123456789abcdef0123456789abcdef01234567","owner_only":[],"tools":{},"services":[{"name":"web","run":["store:bin/run"],"as":"owner","when":"always","when_kind":"always","interval":null,"calendar":null,"requires":null,"route":"/web","upstream":"http://127.0.0.1:8123","allowed_args":[],"limit":null}]}'
  sv_engine_run "$SV_COMMIT" 'web'
  [[ ! -e $SV_ST/tailscale.log || ! -s $SV_ST/tailscale.log ]] || fail 'a route was applied without proxy_port'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service-route:web" && p["text"].include?("proxy_port")}.to_s')" 'a missing proxy_port reports a route problem'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'no route is recorded without proxy_port'
  export SV_PROXY=8443
  sv_engine_run "$SV_COMMIT" 'web'
  grep -q -- '--https=8443 --set-path=/web http://127.0.0.1:8123' "$SV_ST/tailscale.log" || fail 'an explicit proxy_port applies the route'
  unset SV_PROXY
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  grep -q -- 'set-path=/web off' "$SV_ST/tailscale.log" || fail 'removing proxy_port turns the old route off'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'no route is recorded after proxy_port removal'
}

t_50_18() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  export SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1
  unset SV_PROXY
  sv_place_prog "$SV_COMMIT" bin/run
  chmod 755 "$SV_STORE/$SV_COMMIT" "$SV_STORE/$SV_COMMIT/bin"
  local prog=$SV_STORE/$SV_COMMIT/bin/run
  local sdir=$SV_STORE/$SV_COMMIT/bin/data
  mkdir -p "$sdir"
  chmod 755 "$sdir"
  cat >"$SV_STORE/services-agent.json" <<JSON
{"format":1,"commit":"$SV_COMMIT","account":{"name":"underground","owner":"owner","folder":"$SV_ROOT"},"services":[{"name":"ask","as":"agent","when_kind":"on_call","interval":null,"calendar":null,"argv":["$prog","$sdir"],"paths":["$prog","$sdir"],"limit":30,"allowed_args":[],"enabled":true,"held":false}]}
JSON
  chmod 444 "$SV_STORE/services-agent.json"
  local out rc
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" ask 2>"$SV_T/run.err") || rc=$?
  rc=${rc:-0}
  assert_eq 0 "$rc" "the real guard permits a safe start ($(<"$SV_T/run.err"))"
  chmod 755 "$prog"
  rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" ask >/dev/null 2>"$SV_T/run2.err" || rc=$?
  assert_eq 77 "$rc" 'the real guard refuses a writable store program'
  assert_contains 'writable' "$(<"$SV_T/run2.err")" 'the guard names the unsafe store file'
  chmod 555 "$prog"
  rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" ask >/dev/null 2>"$SV_T/run_data.err" || rc=$?
  assert_eq 0 "$rc" "the real guard permits a directory store path ($(<"$SV_T/run_data.err"))"
  chmod 775 "$sdir"
  rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" ask >/dev/null 2>"$SV_T/run_data2.err" || rc=$?
  assert_eq 77 "$rc" 'the real guard refuses a group-writable directory store path'
  assert_contains 'writable' "$(<"$SV_T/run_data2.err")" 'the guard names the writable directory store path'
  chmod 755 "$sdir"
  mkdir -p "$SV_DATA/commits/$SV_COMMIT/owner"
  chmod 700 "$SV_DATA/commits" "$SV_DATA/commits/$SV_COMMIT" "$SV_DATA/commits/$SV_COMMIT/owner"
  local own=$SV_DATA/commits/$SV_COMMIT/owner/sub/own.sh
  mkdir -p "$SV_DATA/commits" "$SV_DATA/commits/$SV_COMMIT/owner/sub"
  chmod 700 "$SV_DATA/commits" "$SV_DATA/commits/$SV_COMMIT" "$SV_DATA/commits/$SV_COMMIT/owner" "$SV_DATA/commits/$SV_COMMIT/owner/sub"
  printf '#!/bin/sh\nexit 0\n' >"$own"
  chmod 500 "$own"
  local odir=$SV_DATA/commits/$SV_COMMIT/owner/data
  mkdir -p "$odir"
  chmod 700 "$odir"
  cat >"$SV_STORE/services.json" <<JSON
{"format":1,"commit":"$SV_COMMIT","account":{"name":"underground","owner":"owner","folder":"$SV_ROOT"},"services":[{"name":"own","as":"owner","when_kind":"on_call","interval":null,"calendar":null,"argv":["$own","--data","$odir"],"paths":["$own","$odir"],"limit":30,"allowed_args":[],"enabled":true,"held":false}]}
JSON
  chmod 600 "$SV_STORE/services.json"
  export SV_AS=owner
  rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" own >/dev/null 2>"$SV_T/run3.err" || rc=$?
  assert_eq 0 "$rc" "the real guard permits an owner_only source start ($(<"$SV_T/run3.err"))"
  chmod 775 "$SV_DATA/commits/$SV_COMMIT/owner/sub"
  rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" own >/dev/null 2>"$SV_T/run4.err" || rc=$?
  assert_eq 77 "$rc" 'the real guard refuses a group-writable nested owner folder'
  assert_contains 'writable' "$(<"$SV_T/run4.err")" 'the guard names the writable nested folder'
  chmod 700 "$SV_DATA/commits/$SV_COMMIT/owner/sub"
  chmod 775 "$odir"
  rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" own >/dev/null 2>"$SV_T/run5.err" || rc=$?
  assert_eq 77 "$rc" 'the real guard refuses a group-writable directory argv path'
  assert_contains 'writable' "$(<"$SV_T/run5.err")" 'the guard names the writable directory path'
  chmod 700 "$odir"
}

t_50_19() {
  csetup_fixture
  printf 'account:\n  name: ugtestagent\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\nsource: https://example.invalid/config.git\nbranch: next\nproxy_port: 443\n' "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  local rc=0
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'the config parser refuses the shared live port'
  assert_contains 'proxy_port 443 is a live port' "$ug_config_error" 'the config error names the live port'
  cfg_sync=1
  cfg_proxy_port=443
  ug_plan_refusal_checks
  local found=0 msg
  for msg in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do
    [[ $msg == *'proxy_port 443 is a live port'* ]] && found=1
  done
  assert_eq 1 "$found" 'setup refuses an explicit live proxy_port'
  sed 's/^proxy_port: 443$/proxy_port: 8443/' "$CA_CONFIG" >"$CA_CONFIG.tmp"
  mv "$CA_CONFIG.tmp" "$CA_CONFIG"
  ca_load_config
  ug_plan_refusals=()
  ug_plan_refusal_checks
  found=0
  for msg in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do
    [[ $msg == *'proxy_port'* ]] && found=1
  done
  assert_eq 0 "$found" 'a separate explicit proxy_port is allowed'
  sed '/^proxy_port:/d' "$CA_CONFIG" >"$CA_CONFIG.tmp"
  mv "$CA_CONFIG.tmp" "$CA_CONFIG"
  ca_load_config
  assert_eq '' "$cfg_proxy_port" 'proxy_port is optional during coexistence'
  ug_plan_refusals=()
  ug_plan_refusal_checks
  found=0
  for msg in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do
    [[ $msg == *'proxy_port'* ]] && found=1
  done
  assert_eq 0 "$found" 'an omitted proxy_port is not refused by setup'
}

sv_switch_scripts() {
  cat >"$SV_T/sw.rb" <<'RUBY'
require 'json'
require 'etc'
require 'switch'
require File.join(ENV.fetch('UG_REPO_ROOT'), 'migrate/handover')
cfg = UG.config(ENV['SV_T'] + '/host.yml')
sw = UG::Handover.new(cfg)
args = ARGV.dup
sw.wait = 1
if args[0] == '--old'
  sw.old_target = args[1]
  if args[2] && !args[2].start_with?('--')
    sw.old_plist = args[2]
    args = args[3..-1]
  else
    args = args[2..-1]
  end
end
while args.first && args.first.start_with?('--')
  opt = args.shift
  val = args.shift
  case opt
  when '--old-plist' then sw.old_plist = val
  when '--resource' then sw.resource = val
  when '--receipt' then sw.receipt = val
  when '--move-id' then sw.move_id = val
  else raise ArgumentError, "unknown option #{opt}"
  end
end
action = args.shift
begin
  r = action == 'on' ? sw.on(args[0]) : (action == 'off' ? sw.off(args[0]) : sw.switch.status)
  puts JSON.generate('ok' => true, 'result' => r)
rescue UG::Error => e
  puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'message' => e.message, 'action' => e.action.to_s)
end
RUBY
  cat >"$SV_T/prep.rb" <<'RUBY'
require 'json'
require 'etc'
require 'services'
cfg = UG.config(ENV['SV_T'] + '/host.yml')
e = UG::Services::Engine.new(cfg, File.join(ENV['SV_ROOT'], 'owner'), File.join(ENV['SV_ROOT'], 'config'))
e.set_enabled([])
e.apply(commit: ARGV[0])
RUBY
}

sv_sw_run() {
  SV_SW_OUT=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw.rb" "$@" 2>"$SV_T/sw.err") || { SV_SW_RC=$?; SV_SW_OUT=''; return 0; }
  SV_SW_RC=0
}

sv_sw_field() {
  printf '%s' "$SV_SW_OUT" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); v=ARGV[0].split(".").inject(d){|x,k| x.is_a?(Hash) ? x[k] : nil}; puts(v.nil? ? "" : v.to_s)' "$1"
}

sv_proof_fixture() {
  local service=$1 res=${2:-} rec=${3:-} move=${4:-move1}
  [[ -n $res ]] || res=$SV_T/old/resource.lock
  [[ -n $rec ]] || rec=$SV_T/old/receipt.jsonl
  mkdir -p "$(dirname "$res")" "$(dirname "$rec")"
  : >"$res"
  chmod 600 "$res"
  : >"$rec"
  chmod 600 "$rec"
  SV_PROOF_RES=$res
  SV_PROOF_REC=$rec
  SV_PROOF_MOVE=$move
  SV_PROOF_FLAGS=(--resource "$res" --receipt "$rec" --move-id "$move")
  printf '%s\n' "$rec" >"$SV_ST/proof_receipt_path"
  printf '%s\n' "$service" >"$SV_ST/proof_receipt_service"
  printf '%s\n' "$move" >"$SV_ST/proof_receipt_move"
  printf 'fresh\n' >"$SV_ST/proof_receipt_new"
  printf 'fresh\n' >"$SV_ST/proof_receipt_old"
}

sv_set_enabled_file() {
  printf '{"format":1,"enabled":%s}\n' "$1" >"$SV_DATA/services.state.json"
  chmod 600 "$SV_DATA/services.state.json"
}

sv_runtime_item() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); s=d["services"].find{|x| x["name"]==ARGV[1]}; puts s.nil? ? "" : JSON.generate(s)' "$1" "$2"
}

t_50_20() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  mkdir -p "$SV_T/old" "$SV_ST/loaded" "$SV_ST/mode"
  sv_proof_fixture one
  printf '<plist><dict><key>Label</key><string>com.old.one</string></dict></plist>\n' >"$SV_T/old/old.plist"
  : >"$SV_ST/loaded/gui_501_com_old_one"
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_one"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/noruns"
  : >"$SV_ST/bootout_fail"
  sv_sw_run --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq 1 "$(sv_sw_field code)" 'the rollback failure is a distinct switch failure'
  assert_eq switch-rollback "$(sv_sw_field id)" 'the rollback failure id is switch-rollback'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the failed rollback records the service off'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the old service was started while the new one is still active'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the new plist was removed despite a failed bootout'
  "$SV_B/launchctl" print "user/$(id -u)/underground.svc.one" >/dev/null 2>&1 || fail 'the new job is not still loaded'
}

t_50_21() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_tcp_listener_start
  local manifest='{"format":1,"commit":"'"$SV_COMMIT"'","owner_only":[],"tools":{},"services":[{"name":"web","run":["store:bin/run"],"as":"owner","when":"at 01:02","when_kind":"at","interval":null,"calendar":[1,2],"requires":null,"route":"/web","upstream":"http://127.0.0.1:'"$SV_TCP_LISTENER_PORT"'","allowed_args":[],"limit":null}]}'
  sv_manifest "$SV_COMMIT" "$manifest"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/tailscale_fail"
  sv_sw_run on web
  assert_eq 1 "$(sv_sw_field code)" 'a failed route stops the switch'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the failed route switch left the service off'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist ]] || fail 'the failed route switch left the job plist'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'the failed route switch left no route'
  rm -f "$SV_ST/tailscale_fail"
  : >"$SV_ST/tailscale.log"
  sv_sw_run on web
  assert_eq true "$(sv_sw_field ok)" "a good route switch succeeds ($SV_SW_OUT)"
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'the good switch records the route'
  sv_tcp_listener_stop
  : >"$SV_ST/tailscale_off_fail"
  : >"$SV_ST/tailscale.log"
  sv_sw_run off web
  assert_eq 1 "$(sv_sw_field code)" 'a failed route removal stops the switch off'
  assert_contains 'rolled back' "$(sv_sw_field action)" 'the failed route off says rolled back'
  grep -q -- 'set-path=/web off' "$SV_ST/tailscale.log" || fail 'switch off did not try to remove the route'
  assert_eq web "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the failed route off restored the enabled service'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist ]] || fail 'the failed route off left the job stopped'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'the failed route off kept the route recorded'
  rm -f "$SV_ST/tailscale_off_fail"
  : >"$SV_ST/tailscale.log"
  sv_sw_run off web
  assert_eq true "$(sv_sw_field ok)" "a good switch off succeeds ($SV_SW_OUT)"
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the good switch off cleared enabled'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist ]] || fail 'the good switch off left the plist'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'the good switch off cleared the route'
}

t_50_22() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'at 01:02' owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  : >"$SV_ST/bootout_fail"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].any?{|p| p["id"]=="service:one"}.to_s')" 'a failed bootout during removal reports a service problem'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.join(",")' "$SV_DATA/services.applied.json")" 'a failed removal keeps the previous job recorded'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'a failed bootout unlinked the plist'
  rm -f "$SV_ST/bootout_fail"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.inspect' "$SV_DATA/services.applied.json")" 'a retried removal clears the applied job'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'a successful retry left the plist'
  sv_engine_run "$SV_COMMIT" 'one'
  sv_switch_scripts
  : >"$SV_ST/bootout_fail"
  sv_sw_run off one
  assert_eq 1 "$(sv_sw_field code)" 'switch off fails when the job cannot be unloaded'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'switch off rollback records the service on'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'switch off rollback left the plist gone'
  rm -f "$SV_ST/bootout_fail"
  sv_sw_run off one
  assert_eq true "$(sv_sw_field ok)" 'the on service switches off cleanly before the agent phase'
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' agent)"
  sv_engine_run "$SV_COMMIT" 'one'
  : >"$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.join(",")' "$SV_DATA/services.applied.json")" 'an unreachable receiver keeps the previous agent job for retry'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].any?{|p| p["id"]=="services-agent"}.to_s')" 'an unreachable receiver during removal reports a problem'
  rm -f "$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.inspect' "$SV_DATA/services.applied.json")" 'a retried agent removal clears the applied job'
  sv_engine_run "$SV_COMMIT" 'one'
  sv_manifest "$SV_COMMIT" "$(sv_service_json two 'every 60s' agent)"
  : >"$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" 'two'
  assert_eq one,two "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.sort.join(",")' "$SV_DATA/services.applied.json")" 'a replacement cannot hide an unconfirmed removal'
  rm -f "$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" 'two'
  assert_eq two "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.join(",")' "$SV_DATA/services.applied.json")" 'the previous job clears after the receiver answers'
}

t_50_23() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  sv_sw_run off one
  assert_eq true "$(sv_sw_field ok)" "a kept-alive service switches off directly ($SV_SW_OUT)"
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the always service is off'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the always service plist remains'
  mkdir -p "$SV_T/old" "$SV_ST/loaded" "$SV_ST/mode"
  sv_proof_fixture one
  printf '<plist><dict><key>Label</key><string>com.old.keep</string><key>KeepAlive</key><true/></dict></plist>\n' >"$SV_T/old/keep.plist"
  : >"$SV_ST/loaded/gui_501_com_old_keep"
  printf 'always\n' >"$SV_ST/mode/gui_501_com_old_keep"
  local sdir=$SV_OWNER_HOME/.local/state/underground/services state=$SV_OWNER_HOME/.local/state/underground/services/one.json
  mkdir -p "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" "$sdir"
  chmod 700 "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" "$sdir"
  printf '{"format":1,"name":"one","commit":"%s","last_start":"2020-01-01T00:00:00Z","last_end":"2020-01-01T00:00:00Z","last_exit":0,"timeout":false,"limit":null,"runs":3,"failures":2,"start_failed":false,"start_pid":9999}\n' "$SV_COMMIT" >"$state"
  chmod 600 "$state"
  : >"$SV_ST/noruns"
  sv_sw_run --old gui/501/com.old.keep "$SV_T/old/keep.plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq 124 "$(sv_sw_field code)" 'an always proof does not pass before the wrapper records a matching start pid'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the unproven always start restored the off state'
  [[ -f $SV_ST/loaded/gui_501_com_old_keep ]] || fail 'the unproven always start did not restore the old job'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the unproven always start left the new plist'
  printf 'move2\n' >"$SV_ST/proof_receipt_move"
  SV_PROOF_FLAGS=(--resource "$SV_PROOF_RES" --receipt "$SV_PROOF_REC" --move-id move2)
  rm -f "$SV_ST/noruns"
  printf '{"format":1,"name":"one","commit":"%s","last_start":"2020-01-01T00:00:00Z","last_end":"2020-01-01T00:00:00Z","last_exit":2,"timeout":false,"limit":null,"runs":3,"failures":2,"start_failed":true}\n' "$SV_COMMIT" >"$state"
  chmod 600 "$state"
  sv_sw_run --old gui/501/com.old.keep "$SV_T/old/keep.plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "a KeepAlive old job switches without an idle wait ($SV_SW_OUT)"
  assert_eq false "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["start_failed"].to_s' "$state")" 'the wrapper start cleared stale start_failed'
  assert_eq 4242 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["start_pid"]' "$state")" 'the wrapper start recorded the launchd pid'
  assert_eq 3 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["runs"]' "$state")" 'the wrapper start kept the previous run count'
  assert_eq 2 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["failures"]' "$state")" 'the wrapper start preserved crash counting'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_keep ]] || fail 'the KeepAlive old job is still loaded'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the new plist is missing'
}

t_50_24() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  local sdir=$SV_OWNER_HOME/.local/state/underground/services
  mkdir -p "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" "$sdir"
  chmod 700 "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" "$sdir"
  printf '{"format":1,"name":"one","commit":"%s","last_start":"2020-01-01T00:00:00Z","last_end":"2020-01-01T00:00:00Z","last_exit":0,"timeout":false,"limit":1800,"runs":5,"failures":0}\n' "$SV_COMMIT" >"$sdir/one.json"
  chmod 600 "$sdir/one.json"
  : >"$SV_ST/noruns"
  sv_sw_run on one
  assert_eq 124 "$(sv_sw_field code)" 'a stale successful run does not prove the switched service'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the stale proof was rolled back'
  rm -f "$SV_ST/noruns"
  sv_sw_run on one
  assert_eq true "$(sv_sw_field ok)" "a new successful run proves the service ($SV_SW_OUT)"
  assert_eq 6 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["runs"]' "$sdir/one.json")" 'the proof used the new run count'
}

t_50_25() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'on call' owner)"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][0]["requires"]={"name"=>"demo","version"=>"2.0"}; File.write(p, JSON.generate(d))' "$SV_DATA/services/$SV_COMMIT.json"
  mkdir -p "$SV_ROOT/tools/demo/1.0"
  ln -s 1.0 "$SV_ROOT/tools/demo/current"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq held "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["states"]["one"]["state"]')" 'the held on-call service is marked held'
  local item
  item=$(sv_runtime_item "$SV_STORE/services.json" one)
  assert_eq false "$(printf '%s' "$item" | sv_jget enabled)" 'the held service without a previous job is disabled in the runtime manifest'
  assert_eq true "$(printf '%s' "$item" | sv_jget held)" 'the runtime manifest marks the service held'
  local rc=0
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" one >/dev/null 2>&1 || rc=$?
  assert_eq 2 "$rc" 'ug-run refuses a held service without a previous job'
  sv_set_enabled_file '[]'
  sv_sw_run on one
  assert_eq 1 "$(sv_sw_field code)" 'the switch refuses a held service'
  assert_contains 'held' "$(sv_sw_field message)" 'the held switch failure names the held state'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the held switch rollback leaves the service off'
  item=$(sv_runtime_item "$SV_STORE/services.json" one)
  assert_eq true "$(printf '%s' "$item" | sv_jget held)" 'the runtime manifest keeps the held flag after rollback'
}

t_50_26() {
  sv_fixture
  sv_config
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the service is on before removal from the list'
  printf '{"format":1,"commit":"%s","owner_only":[],"tools":{},"services":[]}\n' "$SV_COMMIT2" >"$SV_DATA/services/$SV_COMMIT2.json"
  chmod 600 "$SV_DATA/services/$SV_COMMIT2.json"
  export SV_KEEP_STATE=1
  sv_engine_run "$SV_COMMIT2" ''
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'an enabled name missing from services.yml is pruned'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the removed service plist stays'
  local c3=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  sv_place_prog "$c3" bin/run
  sv_manifest "$c3" "$(sv_service_json one always owner)"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["commit"]=ARGV[1]; File.write(p, JSON.generate(d))' "$SV_DATA/services/$c3.json" "$c3"
  sv_engine_run "$c3" ''
  assert_eq off "$(sv_fact one)" 'a re-added service starts off'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the re-added service started without a switch'
  unset SV_KEEP_STATE
  sv_engine_run "$c3" 'one'
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always agent)"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq off "$(sv_fact one)" 'a change of account requires a new switch'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the old account still has a job'
}

t_50_27() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" '{"format":1,"commit":"0123456789abcdef0123456789abcdef01234567","owner_only":[],"tools":{},"services":[{"name":"web","run":["store:bin/run"],"as":"agent","when":"every 60s","when_kind":"every","interval":60,"calendar":null,"requires":null,"route":"/web","upstream":"http://127.0.0.1:8123","allowed_args":[],"limit":null}]}'
  : >"$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" 'web'
  [[ ! -e $SV_ST/tailscale.log || ! -s $SV_ST/tailscale.log ]] || fail 'a route was opened for a service whose start failed'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a failed start records no route'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].any?{|p| p["id"]=="service:web"}.to_s')" 'the failed start is reported'
  rm -f "$SV_ST/ssh_fail"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'a good start records the route'
  : >"$SV_ST/ssh_fail"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  grep -q -- 'set-path=/web off' "$SV_ST/tailscale.log" || fail 'a failed start did not close its old route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a failed start leaves no route recorded'
}

t_50_28() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local state=$CA_FS/opt/underground/owner/services.state.json plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.svc.one.plist
  printf '{"format":1,"enabled":["one"]}\n' >"$state"
  chmod 600 "$state"
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync refuses while a service is enabled'
  assert_contains 'services are enabled' "$(<"$CA_ERR")" 'remove-sync names the enabled service refusal'
  [[ -f $CA_FS/opt/underground/bin/ug-sync && -f $CA_FS/opt/underground/lib/services.rb ]] || fail 'remove-sync changed the runtime before refusing'
  printf '{"format":1,"enabled":[]}\n' >"$state"
  chmod 600 "$state"
  mkdir -p "$(dirname "$plist")"
  printf '<plist/>\n' >"$plist"
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync refuses while a service plist remains'
  assert_contains 'service plist' "$(<"$CA_ERR")" 'remove-sync names the remaining service plist'
  [[ -f $CA_FS/opt/underground/bin/ug-sync ]] || fail 'remove-sync changed the runtime before refusing on a plist'
  rm -f "$plist"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds when services are off and gone ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
}

t_50_29() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'at 01:02' owner)"
  : >"$SV_ST/at_runs"
  sv_engine_run "$SV_COMMIT" 'one'
  mkdir -p "$SV_T/old" "$SV_ST/loaded" "$SV_ST/mode"
  sv_proof_fixture one
  printf '<plist><dict><key>Label</key><string>com.old.fail</string></dict></plist>\n' >"$SV_T/old/old.plist"
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_fail"
  printf 'com.old.fail\n' >"$SV_ST/bootstrap_fail"
  sv_sw_run --old gui/501/com.old.fail "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" off one
  assert_eq 1 "$(sv_sw_field code)" 'switch off fails when the old service cannot start'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the failed old start rollback kept the new service on'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the failed old start rollback left the new plist gone'
  "$SV_B/launchctl" print "user/$(id -u)/underground.svc.one" >/dev/null 2>&1 || fail 'the new job is not loaded after rollback'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_fail ]] || fail 'the old job is loaded despite the failed start'
  rm -f "$SV_ST/bootstrap_fail"
  sv_sw_run --old gui/501/com.old.fail "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" off one
  assert_eq true "$(sv_sw_field ok)" "the retried switch off succeeds ($SV_SW_OUT)"
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the retried switch off cleared enabled'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the retried switch off left the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_fail ]] || fail 'the retried switch off did not start the old service'
}

t_50_47() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  local before status_line mutation_line
  sv_ts_add 8443 /other http://127.0.0.1:8123
  before=$(sv_ts_paths 8443)
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(sv_has_problem service-route:web)" 'a foreign handler on the port refuses the route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a refused route is not recorded'
  assert_eq "$before" "$(sv_ts_paths 8443)" 'refusing the route left the foreign handler unchanged'
  assert_eq 0 "$(sv_ts_mutations)" 'refusing the route did not change tailscale'
  status_line=$(sv_ts_line 'serve status') || fail 'the route check did not read serve status'
  [[ $status_line -ge 1 ]] || fail 'the status query line is invalid'

  rm -f "$SV_ST/tailscale_serve.json"
  sv_ts_add 8443 /web http://127.0.0.1:8123
  before=$(sv_ts_paths 8443)
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(sv_has_problem service-route:web)" 'a foreign handler at the desired path and upstream refuses the route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a matching foreign handler is not claimed'
  assert_eq "$before" "$(sv_ts_paths 8443)" 'a matching foreign handler is left unchanged'
  assert_eq 0 "$(sv_ts_mutations)" 'a matching foreign handler is not overwritten or removed'

  rm -f "$SV_ST/tailscale_serve.json"
  sv_ts_add 9443 /other http://127.0.0.1:8123
  before=$(sv_ts_paths 9443)
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "a foreign handler on another port does not refuse the route ($sv_engine_out)"
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'the route on the free port is recorded'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the route is set on its port'
  assert_eq "$before" "$(sv_ts_paths 9443)" 'a foreign handler on another port is preserved'
  status_line=$(sv_ts_line 'serve status') || fail 'applying a route did not query serve status'
  mutation_line=$(grep -n -E '^serve .*--bg' "$SV_ST/tailscale.log" | head -1 | cut -d: -f1)
  [[ -n $mutation_line && $status_line -lt $mutation_line ]] || fail 'the route changed before serve status was read'
}

t_50_48() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" alpha /alpha http://127.0.0.1:8123 beta /beta http://127.0.0.1:8124
  sv_ts_add 9443 /other http://127.0.0.1:8123
  sv_ts_funnel 9443 on
  local foreign
  foreign=$(sv_ts_paths 9443)
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'alpha,beta'
  assert_eq false "$(sv_has_problem service-route:alpha)" "alpha applies on a shared managed port ($sv_engine_out)"
  assert_eq false "$(sv_has_problem service-route:beta)" "beta applies on a shared managed port ($sv_engine_out)"
  assert_eq '/alpha=http://127.0.0.1:8123,/beta=http://127.0.0.1:8124' "$(sv_ts_paths 8443)" 'both managed paths exist on one port'
  assert_eq 2 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'both managed routes are recorded'
  assert_eq "$foreign" "$(sv_ts_paths 9443)" 'the foreign handler on another port is preserved'
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'alpha'
  assert_eq false "$(sv_has_problem service-route:beta)" "removing one shared path has no route problem ($sv_engine_out)"
  assert_eq '/alpha=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'removing beta keeps the shared alpha path'
  assert_eq alpha "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].map{|r| r["name"]}.join(",")' "$SV_DATA/services.applied.json")" 'removing beta keeps only the alpha route recorded'
  assert_eq "$foreign" "$(sv_ts_paths 9443)" 'removing a shared path keeps the foreign handler'
  if ! grep -q -F -- '--https=8443 --set-path=/beta off' "$SV_ST/tailscale.log"; then
    fail 'removing a shared path did not turn off only that path'
  fi
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq false "$(sv_has_problem service-route:alpha)" "removing the last managed path has no route problem ($sv_engine_out)"
  assert_eq '' "$(sv_ts_paths 8443)" 'removing the last managed path clears the port'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'removing the last managed path clears recorded routes'
  assert_eq "$foreign" "$(sv_ts_paths 9443)" 'removing managed paths keeps the foreign handler'
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq '' "$(<"$SV_ST/tailscale.log")" 'no tailscale command runs when there are no routes'
}

t_50_49() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the initial route is set'
  sv_ts_add 8443 /web http://127.0.0.1:9999
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(sv_has_problem service-route:web)" 'a changed upstream refuses route removal'
  assert_eq '/web=http://127.0.0.1:9999' "$(sv_ts_paths 8443)" 'a changed upstream is preserved'
  assert_eq web "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].map{|r| r["name"]}.join(",")' "$SV_DATA/services.applied.json")" 'a refused removal keeps the applied route recorded'
  assert_eq 0 "$(sv_ts_mutations)" 'a changed upstream is not turned off'
  local status_line
  status_line=$(sv_ts_line 'serve status') || fail 'route removal did not query serve status'
  [[ $status_line -ge 1 ]] || fail 'the status query line is invalid'
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(sv_has_problem service-route:web)" 'the changed upstream still refuses a retried removal'
  assert_eq '/web=http://127.0.0.1:9999' "$(sv_ts_paths 8443)" 'the retried removal preserves the changed upstream'
}

t_50_50() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  : >"$SV_ST/tailscale_status_fail"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(sv_has_problem service-route:web)" 'an unreadable serve status refuses the route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'an unreadable status records no route'
  assert_eq 0 "$(sv_ts_mutations)" 'an unreadable status does not change tailscale'
  assert_eq '' "$(sv_ts_paths 8443)" 'an unreadable status leaves no handler'
  rm -f "$SV_ST/tailscale_status_fail"
  : >"$SV_ST/tailscale_status_malformed"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(sv_has_problem service-route:web)" 'a malformed serve status refuses the route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a malformed status records no route'
  assert_eq 0 "$(sv_ts_mutations)" 'a malformed status does not change tailscale'
  assert_eq '' "$(sv_ts_paths 8443)" 'a malformed status leaves no handler'
  rm -f "$SV_ST/tailscale_status_malformed"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "a readable status sets the route ($sv_engine_out)"
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the readable status route is set'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'the readable status route is recorded'
  : >"$SV_ST/tailscale_status_fail"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(sv_has_problem service-route:web)" 'an unreadable status refuses route removal'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'an unreadable status preserves the handler'
  assert_eq web "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].map{|r| r["name"]}.join(",")' "$SV_DATA/services.applied.json")" 'an unreadable status keeps the applied route'
  assert_eq 0 "$(sv_ts_mutations)" 'an unreadable status does not turn off the route'
  rm -f "$SV_ST/tailscale_status_fail"
  sv_ts_funnel 8443 on
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(sv_has_problem service-route:web)" 'a Funnel on the port refuses route removal'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'a Funnel preserves the handler'
  assert_eq web "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].map{|r| r["name"]}.join(",")' "$SV_DATA/services.applied.json")" 'a Funnel keeps the applied route'
  assert_eq 0 "$(sv_ts_mutations)" 'a Funnel is not turned off'
  assert_eq true "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); puts d["AllowFunnel"].to_a.any?{|k,v| k.end_with?(":8443") && v==true}.to_s' "$SV_ST/tailscale_serve.json")" 'the Funnel setting is preserved'
  sv_ts_funnel 8443 off
  : >"$SV_ST/tailscale_nochange"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(sv_has_problem service-route:web)" 'a removal that leaves the handler refuses the off'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'a removal that leaves the handler keeps it'
  assert_eq web "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].map{|r| r["name"]}.join(",")' "$SV_DATA/services.applied.json")" 'a removal that leaves the handler keeps the applied route'
  rm -f "$SV_ST/tailscale_nochange"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq false "$(sv_has_problem service-route:web)" "a verified removal clears the route ($sv_engine_out)"
  assert_eq '' "$(sv_ts_paths 8443)" 'the verified removal clears the handler'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'the verified removal clears applied routes'
  rm -f "$SV_ST/tailscale_serve.json"
  : >"$SV_ST/tailscale_nochange"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(sv_has_problem service-route:web)" 'a set that leaves no handler refuses the route'
  assert_eq '' "$(sv_ts_paths 8443)" 'a set that leaves no handler keeps no handler'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a set that leaves no handler records no route'
  rm -f "$SV_ST/tailscale_nochange"
}

t_50_51() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  unset SHLVL TAILSCALE_BE_CLI
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq false "$(sv_has_problem service-route:web)" "setting a route without a shell has no problem ($sv_engine_out)"
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'setting a route without a shell creates the handler'
  sv_engine_run "$SV_COMMIT" ''
  assert_eq false "$(sv_has_problem service-route:web)" "removing a route without a shell has no problem ($sv_engine_out)"
  assert_eq '' "$(sv_ts_paths 8443)" 'removing a route without a shell clears the handler'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'removing a route without a shell clears applied routes'
}

t_50_90() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_tcp_listener_start
  local upstream="http://127.0.0.1:$SV_TCP_LISTENER_PORT" rc=0 out start end elapsed pid f i
  sv_route_manifest "$SV_COMMIT" web /web "$upstream"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  mv "$SV_B/tailscale" "$SV_B/tailscale.real"
  cat >"$SV_B/tailscale" <<'SH'
#!/bin/bash
export SV_STATE SV_B
st=$SV_STATE
if [[ $# -eq 3 && $1 == serve && $2 == status && $3 == --json ]]; then
  printf '%s\n' "$$" >"$st/tailscale_status_pid"
  sleep 30 &
  printf '%s\n' "$!" >"$st/tailscale_status_child_pid"
  wait
  exit 0
fi
exec "$SV_B/tailscale.real" "$@"
SH
  chmod 755 "$SV_B/tailscale"
  rm -f "$SV_ST/tailscale_status_pid" "$SV_ST/tailscale_status_child_pid" "$SV_ST/tailscale_serve.json"
  : >"$SV_ST/tailscale.log"
  start=$(/usr/bin/ruby -e 'printf "%.3f", Process.clock_gettime(Process::CLOCK_MONOTONIC)')
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json on web 2>"$SV_T/sw.err") || rc=$?
  sv_tcp_listener_stop
  end=$(/usr/bin/ruby -e 'printf "%.3f", Process.clock_gettime(Process::CLOCK_MONOTONIC)')
  elapsed=$(/usr/bin/ruby -e 'printf "%.3f", ARGV[1].to_f - ARGV[0].to_f' "$start" "$end")
  /usr/bin/ruby -e 'exit(ARGV[0].to_f >= 15 && ARGV[0].to_f <= 28 ? 0 : 1)' "$elapsed" ||
    fail "the timed-out serve status probe took ${elapsed}s, not near the 20s limit"
  assert_eq 1 "$rc" "the timed-out status probe fails the switch ($out $(<"$SV_T/sw.err"))"
  assert_eq switch-failed "$(printf '%s' "$out" | sv_jget id)" 'the timed-out status probe reports switch-failed'
  assert_contains 'tailscale serve status could not be read' "$(printf '%s' "$out" | sv_jget text)" 'the timed-out status probe reports an unreadable status'
  assert_contains 'fix the route' "$(printf '%s' "$out" | sv_jget do)" 'the timed-out status probe says to fix the route'
  assert_contains 'rolled back' "$(printf '%s' "$out" | sv_jget do)" 'the timed-out status probe reports the rollback'
  for f in "$SV_ST/tailscale_status_pid" "$SV_ST/tailscale_status_child_pid"; do
    [[ -s $f ]] || fail "the timed-out status probe did not record its pid in $f"
    pid=$(<"$f")
    [[ $pid =~ ^[0-9]+$ ]] || fail "the timed-out status probe wrote a bad pid: $pid"
    for ((i = 0; i < 100; i++)); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.05
    done
    if kill -0 "$pid" 2>/dev/null; then
      kill -KILL "$pid" 2>/dev/null || true
      fail 'the timed-out status probe left a child process running'
    fi
  done
  assert_eq '' "$(sv_ts_paths 8443)" 'the timed-out status probe left no handler'
  assert_eq 0 "$(sv_ts_mutations)" 'the timed-out status probe did not change tailscale'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'the timed-out status probe recorded no route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the timed-out status probe left the service off'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist ]] || fail 'the timed-out status probe left the new plist'
  [[ -s $SV_ST/tailscale_status_pid ]] || fail 'the timed-out status probe never tried to read tailscale serve status'
  if [[ -s $SV_ST/tailscale.log ]] && grep -q -F -- 'serve --bg' "$SV_ST/tailscale.log"; then
    fail 'the timed-out status probe changed tailscale serve routes'
  fi
}

t_50_55() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  export SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1
  unset SV_PROXY
  mkdir -p "$SV_ROOT/tools/demo/1.0/bin" || fail 'cannot make the tool folder'
  chmod 755 "$SV_ROOT/tools" "$SV_ROOT/tools/demo" "$SV_ROOT/tools/demo/1.0" "$SV_ROOT/tools/demo/1.0/bin"
  printf '#!/bin/sh\nexit 0\n' >"$SV_ROOT/tools/demo/1.0/bin/demo"
  chmod 555 "$SV_ROOT/tools/demo/1.0/bin/demo"
  ln -s 1.0 "$SV_ROOT/tools/demo/current"
  local tool=$SV_ROOT/tools/demo/current/bin/demo
  cat >"$SV_STORE/services-agent.json" <<JSON
{"format":1,"commit":"$SV_COMMIT","account":{"name":"underground","owner":"owner","folder":"$SV_ROOT"},"services":[{"name":"ask","as":"agent","when_kind":"on_call","interval":null,"calendar":null,"argv":["$tool"],"paths":["$tool"],"limit":30,"allowed_args":[],"enabled":true,"held":false}]}
JSON
  chmod 444 "$SV_STORE/services-agent.json"
  local rc=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$SV_ROOT" ask >/dev/null 2>"$SV_T/run_tool.err" || rc=$?
  assert_eq 0 "$rc" "the real guard permits a tool current path ($(<"$SV_T/run_tool.err"))"
}

t_52_5() {
  ug_mktemp_dir
  local root=$UG_TMPDIR owner agent out rc=0
  owner=$(id -un)
  agent=$(ca_test_name "$owner")
  mkdir "$root/config" || fail 'create the agent manifest folder'
  cat >"$root/config/services-agent.json" <<JSON
{"format":1,"account":{"name":"$agent","owner":"$owner","folder":"$root"},"services":[{"name":"ask","as":"agent","enabled":true,"held":false}]}
JSON
  out=$(env -i PATH=/usr/bin:/bin HOME="$root" "$UG_REPO_ROOT/core/bin/ug-switch" --root "$root" --json status) || rc=$?
  assert_eq 2 "$rc" 'another account cannot use the agent switch view'
  /usr/bin/ruby -rjson -e '
    row = JSON.parse(ARGV.fetch(0))
    exit 1 unless row["id"] == "switch-refused" && row["code"] == 2 && !row.key?("enabled")
  ' "$out" || fail 'a refusal must not return the enabled list'
}

sv56_manifest() {
  local mode=$1 route=$2 upstream=$3
  /usr/bin/ruby -rjson -e '
    path, commit, mode, route, upstream = ARGV
    entry = {
      "name" => "web", "run" => ["store:bin/run"], "as" => "owner",
      "when" => "always", "when_kind" => "always", "interval" => nil,
      "calendar" => nil, "requires" => nil, "route" => route,
      "upstream" => upstream, "allowed_args" => [], "limit" => nil
    }
    if mode == "missing"
      entry.delete("upstream")
    elsif mode == "nil"
      entry["upstream"] = nil
    end
    doc = { "format" => 1, "commit" => commit, "owner_only" => [], "tools" => {},
            "services" => [entry] }
    File.write(path, JSON.generate(doc) + "\n")
  ' "$SV_DATA/services/$SV_COMMIT.json" "$SV_COMMIT" "$mode" "$route" "$upstream"
  chmod 600 "$SV_DATA/services/$SV_COMMIT.json"
}

sv56_enabled() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json"
}

sv56_applied_jobs() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.sort.inspect' "$SV_DATA/services.applied.json"
}

sv56_applied_routes() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json"
}

sv56_prestop_case() {
  local label=$1 mode=$2 route=$3 upstream=$4
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  sv56_manifest "$mode" "$route" "$upstream"
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  rm -f "$SV_ST/tailscale_serve.json"
  sv_sw_run --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" on web
  assert_eq false "$(sv_sw_field ok)" "$label is refused"
  assert_eq 77 "$(sv_sw_field code)" "$label exits 77"
  assert_eq switch-upstream "$(sv_sw_field id)" "$label is switch-upstream"
  assert_contains 'upstream' "$(sv_sw_field message)" "$label names the upstream"
  assert_eq '[]' "$(sv56_enabled)" "$label leaves the service off"
  assert_eq '[]' "$(sv56_applied_jobs)" "$label leaves no applied job"
  assert_eq '[]' "$(sv56_applied_routes)" "$label leaves no applied route"
  [[ ! -e $plist ]] || fail "$label wrote the new plist"
  [[ -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail "$label changed the old job"
  if grep -q -E '^(disable|bootout|bootstrap|enable) ' "$SV_ST/launchctl.log"; then
    fail "$label changed launchd"
  fi
  assert_eq 0 "$(sv_ts_mutations)" "$label wrote no Serve route"
  [[ ! -e $SV_ST/tailscale_serve.json ]] || fail "$label wrote the Serve config"
  [[ ! -e $SV_DATA/services.switch.json ]] || fail "$label recorded a switch"
}

sv56_probe_case() {
  local label=$1 mode=$2 route=$3 upstream=$4
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  sv56_manifest "$mode" "$route" "$upstream"
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  rm -f "$SV_ST/tailscale_serve.json"
  sv_sw_run on web
  assert_eq false "$(sv_sw_field ok)" "$label does not succeed"
  assert_eq 77 "$(sv_sw_field code)" "$label exits 77"
  assert_eq switch-upstream "$(sv_sw_field id)" "$label is switch-upstream"
  assert_contains 'upstream' "$(sv_sw_field message)" "$label names the upstream"
  assert_contains 'rolled back' "$(sv_sw_field action)" "$label reports a rollback"
  assert_eq '[]' "$(sv56_enabled)" "$label leaves the service off"
  assert_eq '[]' "$(sv56_applied_jobs)" "$label leaves no applied job"
  assert_eq '[]' "$(sv56_applied_routes)" "$label leaves no applied route"
  [[ ! -e $plist ]] || fail "$label left the new plist"
  grep -q 'bootstrap user/' "$SV_ST/launchctl.log" || fail "$label did not activate the job before the probe"
  grep -q 'bootout user/' "$SV_ST/launchctl.log" || fail "$label did not roll back the job"
  assert_eq 0 "$(sv_ts_mutations)" "$label wrote no Serve route"
  [[ ! -e $SV_ST/tailscale_serve.json ]] || fail "$label wrote the Serve config"
  [[ ! -e $SV_DATA/services.switch.json ]] || fail "$label recorded a switch"
}

t_50_56() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 5s' owner)"
  local plist=$SV_T/old/old.plist res=$SV_T/one.lock
  local new_plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local old_loaded=$SV_ST/loaded/gui_501_com_old_one old_disabled=$SV_ST/disabled/gui_501_com_old_one
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  sv_proof_fixture one "$res"
  local out rc

  rm -f "$res"
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 77 "$rc" "a missing resource refuses on ($out)"
  assert_contains 'resource state could not be read' "$(printf '%s' "$out" | sv_jget text)" 'the missing resource refusal names the unreadable state'
  assert_contains 'check the resource' "$(printf '%s' "$out" | sv_jget do)" 'the missing resource refusal tells the owner to check the resource'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the missing resource changed the enabled list'
  [[ ! -e $new_plist ]] || fail 'the missing resource started the new service'
  [[ -f $old_loaded && ! -e $old_disabled ]] || fail 'the missing resource changed the old service state'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'the missing resource changed launchd'
  fi

  : >"$res"
  chmod 000 "$res"
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 77 "$rc" "an unreadable resource refuses on ($out)"
  assert_contains 'resource state could not be read' "$(printf '%s' "$out" | sv_jget text)" 'the unreadable resource refusal names the unreadable state'
  assert_contains 'check the resource' "$(printf '%s' "$out" | sv_jget do)" 'the unreadable resource refusal tells the owner to check the resource'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the unreadable resource changed the enabled list'
  [[ ! -e $new_plist ]] || fail 'the unreadable resource started the new service'
  [[ -f $old_loaded && ! -e $old_disabled ]] || fail 'the unreadable resource changed the old service state'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'the unreadable resource changed launchd'
  fi
  chmod 600 "$res"

  : >"$res"
  chmod 600 "$res"
  exec 9>>"$res"
  /usr/bin/ruby -e 'exit(File.for_fd(9).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' || fail 'cannot hold the resource lock'
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || rc=$?
  exec 9>&-
  assert_eq 75 "$rc" "a held resource blocks on ($out)"
  assert_contains 'resource still held' "$(printf '%s' "$out" | sv_jget text)" 'the held resource refusal names the held resource'
  assert_contains 'release the resource' "$(printf '%s' "$out" | sv_jget do)" 'the held resource refusal tells the owner to release the resource'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the held resource enabled the new service'
  [[ ! -e $new_plist ]] || fail 'the held resource left the new plist'
  if grep -q -E 'bootstrap .*underground\.svc\.one' "$SV_ST/launchctl.log"; then
    fail 'the held resource bootstrapped the new service'
  fi
  [[ ! -e $old_loaded ]] || fail 'the held resource left the old service loaded'
  if grep -q -x -F -- "bootstrap gui/501 $plist" "$SV_ST/launchctl.log"; then
    fail 'the held resource restarted the old service'
  fi

  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  sv_sw_old_fixture "$plist" com.old.one at
  rm -f "$old_disabled" "$new_plist"
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 0 "$rc" "a free resource permits on ($out)"
  assert_eq on "$(printf '%s' "$out" | sv_jget state)" 'the free resource switch on reports on'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the free resource switch on recorded one enabled'
  [[ -f $new_plist && ! -e $old_loaded && -f $old_disabled ]] || fail 'the free resource switch on did not replace the old job'

  rm -f "$res"
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" off one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 77 "$rc" "a missing resource refuses off ($out)"
  assert_contains 'resource state could not be read' "$(printf '%s' "$out" | sv_jget text)" 'the missing resource off names the unreadable state'
  assert_contains 'check the resource' "$(printf '%s' "$out" | sv_jget do)" 'the missing resource off tells the owner to check the resource'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the missing resource off changed the enabled list'
  [[ -f $new_plist ]] || fail 'the missing resource off stopped the new service'
  [[ ! -e $old_loaded ]] || fail 'the missing resource off started the old service'
  if grep -q -E '^(disable|bootout|bootstrap|enable) ' "$SV_ST/launchctl.log"; then
    fail 'the missing resource off changed launchd'
  fi

  : >"$res"
  chmod 000 "$res"
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" off one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 77 "$rc" "an unreadable resource refuses off ($out)"
  assert_contains 'resource state could not be read' "$(printf '%s' "$out" | sv_jget text)" 'the unreadable resource off names the unreadable state'
  assert_contains 'check the resource' "$(printf '%s' "$out" | sv_jget do)" 'the unreadable resource off tells the owner to check the resource'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the unreadable resource off changed the enabled list'
  [[ -f $new_plist ]] || fail 'the unreadable resource off stopped the new service'
  [[ ! -e $old_loaded ]] || fail 'the unreadable resource off started the old service'
  if grep -q -E '^(disable|bootout|bootstrap|enable) ' "$SV_ST/launchctl.log"; then
    fail 'the unreadable resource off changed launchd'
  fi
  chmod 600 "$res"

  : >"$res"
  chmod 600 "$res"
  exec 9>>"$res"
  /usr/bin/ruby -e 'exit(File.for_fd(9).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' || fail 'cannot hold the resource lock'
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" off one 2>"$SV_T/sw.err") || rc=$?
  exec 9>&-
  assert_eq 75 "$rc" "a held resource blocks off ($out)"
  assert_contains 'resource still held' "$(printf '%s' "$out" | sv_jget text)" 'the held resource off names the held resource'
  assert_contains 'release the resource' "$(printf '%s' "$out" | sv_jget do)" 'the held resource off tells the owner to release the resource'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the held resource off left the new service enabled'
  [[ ! -e $new_plist ]] || fail 'the held resource off left the new service running'
  [[ ! -e $old_loaded ]] || fail 'the held resource off started the old service'
  if grep -q -E 'bootstrap .*underground\.svc\.one' "$SV_ST/launchctl.log"; then
    fail 'the held resource off restarted the new service'
  fi
  if grep -q -x -F -- "bootstrap gui/501 $plist" "$SV_ST/launchctl.log"; then
    fail 'the held resource off started the old service'
  fi

  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "the reset switch on succeeds ($SV_SW_OUT)"
  : >"$SV_ST/launchctl.log"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 1 --old gui/501/com.old.one --old-plist "$plist" "${SV_PROOF_FLAGS[@]}" off one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 0 "$rc" "a free resource permits off ($out)"
  assert_eq off "$(printf '%s' "$out" | sv_jget state)" 'the free resource switch off reports off'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the free resource switch off cleared the enabled list'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'the free resource switch off did not restore the old service'
}

t_50_57() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 5s' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  local rec=$SV_T/receipt.jsonl new_plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local out rc
  : >"$rec"
  chmod 600 "$rec"
  printf '%s\n' "$rec" >"$SV_ST/receipt_path"
  : >"$SV_ST/receipt_mode"
  mv "$SV_B/launchctl" "$SV_B/launchctl.real"
  cat >"$SV_B/launchctl" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = ENV.fetch('SV_STATE')
if ARGV[0] == 'bootstrap' && ARGV[2].to_s.end_with?('/underground.svc.one.plist')
  mf = File.join(st, 'receipt_mode')
  pf = File.join(st, 'receipt_path')
  if File.file?(mf) && File.file?(pf)
    mode = File.read(mf).strip
    rec = File.read(pf).strip
    append = lambda { |h| File.open(rec, 'a') { |f| f.puts(JSON.generate(h)) } }
    case mode
    when 'fresh'
      append.call('service' => 'one', 'move_id' => 'move1')
    when 'duplicate'
      2.times { append.call('service' => 'one', 'move_id' => 'move1') }
    when 'wrong_move'
      append.call('service' => 'one', 'move_id' => 'other')
    when 'wrong_service'
      append.call('service' => 'two', 'move_id' => 'move1')
    end
  end
end
exec(File.join(ENV.fetch('SV_B'), 'launchctl.real'), *ARGV)
RUBY
  chmod 755 "$SV_B/launchctl"

  printf 'fresh\n' >"$SV_ST/receipt_mode"
  : >"$rec"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 2 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 0 "$rc" "a scheduled service with one fresh receipt succeeds ($out)"
  assert_eq on "$(printf '%s' "$out" | sv_jget state)" 'the scheduled switch reports on'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the scheduled switch recorded one enabled'
  [[ -f $new_plist ]] || fail 'the scheduled switch did not write the plist'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$rec")" 'the scheduled switch has one receipt line'
  assert_eq move1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.readlines(ARGV[0]).last)["move_id"]' "$rec")" 'the scheduled receipt carries the move id'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.readlines(ARGV[0]).last)["service"]' "$rec")" 'the scheduled receipt carries the service'

  printf 'none\n' >"$SV_ST/receipt_mode"
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'always' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$rec"
  printf 'fresh\n' >"$SV_ST/receipt_mode"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 2 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 0 "$rc" "an always-running service with one fresh receipt succeeds ($out)"
  assert_eq on "$(printf '%s' "$out" | sv_jget state)" 'the always switch reports on'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the always switch recorded one enabled'
  [[ -f $new_plist ]] || fail 'the always switch did not write the plist'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$rec")" 'the always switch has one receipt line'

  printf 'none\n' >"$SV_ST/receipt_mode"
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'at 01:02' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$rec"
  printf 'fresh\n' >"$SV_ST/receipt_mode"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 1 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 0 "$rc" "an at service with one fresh receipt succeeds ($out)"
  assert_eq on "$(printf '%s' "$out" | sv_jget state)" 'the at switch reports on'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$rec")" 'the at switch has one receipt line'

  printf 'none\n' >"$SV_ST/receipt_mode"
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 5s' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$rec"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 1 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 124 "$rc" "an absent receipt times out ($out)"
  assert_contains 'did not prove' "$(printf '%s' "$out" | sv_jget text)" 'the absent receipt timeout says it did not prove'
  assert_contains 'check the receiver' "$(printf '%s' "$out" | sv_jget do)" 'the absent receipt timeout action names the receiver'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the absent receipt rollback cleared enabled'
  [[ ! -e $new_plist ]] || fail 'the absent receipt rollback left the new plist'

  printf 'none\n' >"$SV_ST/receipt_mode"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  printf '%s\n' '{"service":"one","move_id":"move1"}' >"$rec"
  chmod 600 "$rec"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 1 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 124 "$rc" "a stale receipt times out ($out)"
  assert_contains 'did not prove' "$(printf '%s' "$out" | sv_jget text)" 'the stale receipt timeout says it did not prove'
  assert_contains 'check the receiver' "$(printf '%s' "$out" | sv_jget do)" 'the stale receipt timeout action names the receiver'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the stale receipt rollback cleared enabled'
  [[ ! -e $new_plist ]] || fail 'the stale receipt rollback left the new plist'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).length' "$rec")" 'the stale receipt was left unchanged'

  printf 'none\n' >"$SV_ST/receipt_mode"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$rec"
  printf 'duplicate\n' >"$SV_ST/receipt_mode"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 2 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 1 "$rc" "a duplicate receipt is refused ($out)"
  assert_contains 'duplicate' "$(printf '%s' "$out" | sv_jget text)" 'the duplicate receipt refusal names duplicate'
  assert_contains 'check the receiver' "$(printf '%s' "$out" | sv_jget do)" 'the duplicate receipt refusal action names the receiver'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the duplicate receipt rollback cleared enabled'
  [[ ! -e $new_plist ]] || fail 'the duplicate receipt rollback left the new plist'
  assert_eq 2 "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$rec")" 'the duplicate receipt wrote two lines'

  printf 'none\n' >"$SV_ST/receipt_mode"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$rec"
  printf 'wrong_move\n' >"$SV_ST/receipt_mode"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 1 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 1 "$rc" "a receipt for another move is refused ($out)"
  assert_contains 'mismatched' "$(printf '%s' "$out" | sv_jget text)" 'the wrong move receipt refusal names mismatched'
  assert_contains 'check the receiver' "$(printf '%s' "$out" | sv_jget do)" 'the wrong move receipt refusal action names the receiver'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the wrong move receipt rollback cleared enabled'
  [[ ! -e $new_plist ]] || fail 'the wrong move receipt rollback left the new plist'

  printf 'none\n' >"$SV_ST/receipt_mode"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$rec"
  printf 'wrong_service\n' >"$SV_ST/receipt_mode"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json --wait 1 --receipt "$rec" --move-id move1 on one 2>"$SV_T/sw.err") || rc=$?
  assert_eq 1 "$rc" "a receipt for another service is refused ($out)"
  assert_contains 'mismatched' "$(printf '%s' "$out" | sv_jget text)" 'the wrong service receipt refusal names mismatched'
  assert_contains 'check the receiver' "$(printf '%s' "$out" | sv_jget do)" 'the wrong service receipt refusal action names the receiver'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the wrong service receipt rollback cleared enabled'
  [[ ! -e $new_plist ]] || fail 'the wrong service receipt rollback left the new plist'
}

t_50_59() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv56_manifest normal /web http://127.0.0.1:8123
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  sv_sw_old_fixture "$SV_T/old/old.plist" com.old.one at
  sv_proof_fixture web
  sv56_prestop_case 'a route with a missing upstream' missing /web ''
  sv56_prestop_case 'a route with a null upstream' nil /web ''
  sv56_prestop_case 'a non-loopback upstream' normal /web http://10.0.0.5:8123
  sv56_prestop_case 'an unnormalized loopback upstream' normal /web http://localhost:8123
  sv56_prestop_case 'a relative unix upstream' normal /web unix:relative.sock
  sv56_prestop_case 'a malformed route with an upstream' normal /web/ http://127.0.0.1:8123
  sv56_prestop_case 'an upstream that is the proxy port' normal /web http://127.0.0.1:8443
  local free_port
  free_port=$(sv_free_tcp_port) || fail 'cannot choose a free loopback port'
  [[ $free_port =~ ^[0-9]+$ ]] || fail "the free loopback port is invalid: $free_port"
  sv56_probe_case 'a missing TCP listener' normal /web "http://127.0.0.1:$free_port"
  local missing_sock=$SV_T/missing.sock regular=$SV_T/not-a-socket.sock
  rm -f "$missing_sock"
  sv56_probe_case 'a missing unix socket' normal /web "unix:$missing_sock"
  printf 'not a socket\n' >"$regular"
  chmod 600 "$regular"
  sv56_probe_case 'a unix regular file upstream' normal /web "unix:$regular"
  local sockdir target link plist
  sockdir=$(mktemp -d /tmp/ug-50.56.XXXXXX) || fail 'cannot make a short socket folder'
  UG_TMPDIRS+=("$sockdir")
  target=$sockdir/live.sock
  link=$sockdir/link.sock
  sv_unix_listener_start "$target"
  ln -s "$target" "$link"
  sv56_probe_case 'a unix symlink upstream' normal /web "unix:$link"
  sv_unix_listener_stop
  target=$sockdir/good.sock
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  sv_unix_listener_start "$target"
  sv56_manifest normal /web "unix:$target"
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  rm -f "$SV_ST/tailscale_serve.json"
  sv_sw_run on web
  assert_eq true "$(sv_sw_field ok)" "a live Unix socket upstream allows switch on ($SV_SW_OUT)"
  assert_eq '["web"]' "$(sv56_enabled)" 'the good Unix switch enables the service'
  assert_eq '["web"]' "$(sv56_applied_jobs)" 'the good Unix switch records the job'
  assert_eq "/web=unix:$target" "$(sv_ts_paths 8443)" 'the good Unix switch writes the route'
  grep -q -F -- "--https=8443 --set-path=/web unix:$target" "$SV_ST/tailscale.log" || fail 'the good Unix switch did not call serve with the unix upstream'
  sv_unix_listener_stop
  : >"$SV_ST/tailscale.log"
  sv_sw_run off web
  assert_eq true "$(sv_sw_field ok)" "switch off succeeds after the Unix listener stops ($SV_SW_OUT)"
  assert_eq '[]' "$(sv56_enabled)" 'switch off clears the enabled service'
  assert_eq '[]' "$(sv56_applied_jobs)" 'switch off clears the applied job'
  assert_eq '[]' "$(sv56_applied_routes)" 'switch off clears the route'
  [[ ! -e $plist ]] || fail 'switch off left the plist'
}

sv_confined_setup() {
  sv_runner_fixture
  export SV_AS=agent
  SV_CONF_STATE="$SV_AGENT_HOME/.local/state/ug-data/alpha/sessions"
  SV_CONF_CACHE="$SV_AGENT_HOME/.cache/ug-data/alpha/models"
  mkdir -p "$SV_CONF_STATE" "$SV_CONF_CACHE" "$SV_ROOT/tools/alpha/1.0/bin" || fail 'cannot make confinement fixture'
  ln -s 1.0 "$SV_ROOT/tools/alpha/current" || fail 'cannot pin the alpha release'
  chmod 755 "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" "$SV_AGENT_HOME/.local/state/ug-data" \
    "$SV_AGENT_HOME/.local/state/ug-data/alpha" "$SV_AGENT_HOME/.cache" "$SV_AGENT_HOME/.cache/ug-data" \
    "$SV_AGENT_HOME/.cache/ug-data/alpha" || fail 'cannot set confinement parent modes'
  chmod 700 "$SV_CONF_STATE" "$SV_CONF_CACHE" || fail 'cannot set confinement data modes'
  SV_CONF_TOOL="$SV_ROOT/tools/alpha/current/bin/alpha"
  SV_CONF_WRITABLE='{"state":[".local/state/ug-data/alpha/sessions"],"cache":[".cache/ug-data/alpha/models"],"writes":[]}'
  SV_CONF_MANIFEST='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$SV_CONF_TOOL"'"],"paths":[],"enabled":true,"held":false}]'
}

t_50_65() {
  sv_confined_setup
  local target=$SV_STORE/$SV_COMMIT/bin/run
  mkdir -p "$(dirname "$target")" || fail 'cannot make the protected program folder'
  printf '#!/bin/sh\nexit 0\n' >"$target"
  chmod 555 "$target"
  cat >"$SV_CONF_TOOL" <<SH
#!/bin/sh
printf 'inside\n' > "$SV_CONF_STATE/allowed.txt" || exit 11
printf 'home\n' > "$SV_AGENT_HOME/home.txt" || exit 12
printf 'temp\n' > "$SV_T/agent-temp/temp.txt" || exit 17
if printf 'escape\n' > "$SV_T/escaped-outside.txt" 2>/dev/null; then exit 13; fi
if chmod 600 "$target" 2>/dev/null; then exit 14; fi
if rm -f "$target" 2>/dev/null; then exit 15; fi
if mv "$target" "$SV_AGENT_HOME/moved.txt" 2>/dev/null; then exit 16; fi
exit 0
SH
  chmod 755 "$SV_CONF_TOOL"
  export SV_WRITABLE="$SV_CONF_WRITABLE"
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 0 "$SV_RUN_RC" "a confined service writes inside its declared root ($(<"$SV_T/run.err"))"
  [[ -f $SV_CONF_STATE/allowed.txt ]] || fail 'the declared state write did not reach its root'
  [[ -f $SV_AGENT_HOME/home.txt && -f $SV_T/agent-temp/temp.txt ]] || fail 'the home and the private temp folder are not writable'
  [[ ! -e $SV_T/escaped-outside.txt ]] || fail 'a write outside the home and the temp folder was allowed'
  assert_eq 555 "$(stat -f '%Lp' "$target")" 'the protected store mode is unchanged'
  assert_eq '#!/bin/sh
exit 0' "$(<"$target")" 'the protected store content is unchanged'
}

t_50_66() {
  sv_confined_setup
  cat >"$SV_CONF_TOOL" <<'SH'
#!/bin/sh
printf 'HOME=%s\nTMPDIR=%s\nTMP=%s\nXDG_CACHE_HOME=%s\n' "$HOME" "$TMPDIR" "$TMP" "$XDG_CACHE_HOME"
printf 'run\n' >> "$HOME/history.txt" || exit 21
printf 'ok\n' > "$TMPDIR/tmp.txt" || exit 22
printf 'ok\n' > "$XDG_CACHE_HOME/cache.txt" || exit 23
exit 0
SH
  chmod 755 "$SV_CONF_TOOL"
  local svc='[{"name":"ask","as":"agent","when_kind":"always","allowed_args":[],"limit":30,"argv":["'"$SV_CONF_TOOL"'"],"paths":[],"enabled":true,"held":false}]'
  export SV_WRITABLE="$SV_CONF_WRITABLE"
  sv_runner_run "$svc" --job ask
  assert_eq 0 "$SV_RUN_RC" "a confined scheduled service succeeds ($(<"$SV_T/run.err"))"
  assert_contains "HOME=$SV_CONF_STATE" "$(<"$SV_T/run.out")" 'HOME redirects to the declared state root'
  assert_contains "TMPDIR=$SV_CONF_CACHE" "$(<"$SV_T/run.out")" 'TMPDIR redirects to the declared cache root'
  assert_contains "TMP=$SV_CONF_CACHE" "$(<"$SV_T/run.out")" 'TMP redirects to the declared cache root'
  assert_contains "XDG_CACHE_HOME=$SV_CONF_CACHE" "$(<"$SV_T/run.out")" 'XDG_CACHE_HOME redirects to the declared cache root'
  [[ -f $SV_CONF_STATE/history.txt && -f $SV_CONF_CACHE/tmp.txt && -f $SV_CONF_CACHE/cache.txt ]] ||
    fail 'declared redirects did not write inside the declared roots'
  assert_eq 1 "$(/usr/bin/ruby -e 'puts File.readlines(ARGV[0]).length' "$SV_CONF_STATE/history.txt")" 'the first run saves state in the declared root'
  [[ ! -e $SV_AGENT_HOME/history.txt && ! -e $SV_AGENT_HOME/tmp.txt ]] || fail 'a redirect wrote into the account home'
  sv_runner_run "$svc" --job ask
  assert_eq 0 "$SV_RUN_RC" 'a restarted confined service succeeds'
  assert_eq 2 "$(/usr/bin/ruby -e 'puts File.readlines(ARGV[0]).length' "$SV_CONF_STATE/history.txt")" 'declared state persists across restart'
}

t_50_67() {
  sv_confined_setup
  local marker=$SV_AGENT_HOME/started.txt
  printf '#!/bin/sh\nprintf ran > "%s"\nexit 0\n' "$marker" >"$SV_CONF_TOOL"
  chmod 755 "$SV_CONF_TOOL"
  export SV_WRITABLE="$SV_CONF_WRITABLE"
  rmdir "$SV_CONF_STATE" || fail 'cannot prepare the redirected state root'
  ln -s "$SV_STORE" "$SV_CONF_STATE" || fail 'cannot link the redirected state root'
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 77 "$SV_RUN_RC" "a redirected state root is refused before starting ($(<"$SV_T/run.err"))"
  assert_contains 'data path outside assigned subdir' "$(<"$SV_T/run.err")" 'the refusal names the redirected path'
  [[ ! -e $marker ]] || fail 'the refused service still started'
  rm -f "$SV_CONF_STATE" || fail 'cannot remove the redirect link'
  mkdir "$SV_CONF_STATE" || fail 'cannot restore the state root'
  chmod 700 "$SV_CONF_STATE" || fail 'cannot set the state root mode'
  /usr/bin/ruby -e '
    path, replacement = ARGV
    src = File.read(path)
    old = "      SANDBOX = \x27/usr/bin/sandbox-exec\x27.freeze"
    abort "sandbox constant not found" unless src.include?(old)
    File.write(path, src.sub(old, "      SANDBOX = \x27#{replacement}\x27.freeze"))
  ' "$SV_CORE/lib/services.rb" "$SV_T/missing-sandbox" || fail 'cannot stub the missing sandbox'
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 77 "$SV_RUN_RC" "a missing sandbox tool is refused before starting ($(<"$SV_T/run.err"))"
  assert_contains 'service confinement is not available' "$(<"$SV_T/run.err")" 'the missing sandbox refusal names confinement'
  [[ ! -e $marker ]] || fail 'the missing sandbox still ran the service'
}

t_50_74() {
  sv_runner_fixture
  local svc marker=$SV_ROOT/guard-child-ran rc=0
  svc=$(sv_agent_service 30)
  export SV_AS=agent
  printf '#!/bin/sh\n: > "%s"\nexit 0\n' "$marker" >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  rm -f "$SV_CORE/lib/guard.rb"
  sv_runner_run "$svc" ask --status
  assert_eq 77 "$SV_RUN_RC" "a missing required guard exits 77 ($(<"$SV_T/run.err"))"
  assert_contains 'required guard is missing' "$(<"$SV_T/run.err")" 'the missing guard refusal names the required guard'
  assert_contains 'run ug-setup' "$(<"$SV_T/run.err")" 'the missing guard refusal says to run ug-setup'
  [[ ! -e $marker ]] || fail 'the child ran without the required guard'
  sv_runner_run "$svc" --json ask --status
  assert_eq 77 "$SV_RUN_RC" 'the missing required guard JSON refusal exits 77'
  assert_eq 77 "$(sv_jget runner_exit <"$SV_T/run.out")" 'the JSON refusal reports runner_exit 77'
  assert_contains 'required guard is missing' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["stderr"].to_s' "$SV_T/run.out")" 'the JSON refusal reports the missing guard'
  [[ ! -e $marker ]] || fail 'the JSON child ran without the required guard'
}

t_50_96() {
  sv_fixture
  sv_parse_services 'false'
  sv_parse_bad 78 'a false services file is refused'
  assert_eq services-invalid "$(printf '%s' "$sv_parse_out" | sv_jget id)" 'a false services file is invalid input'
  assert_eq 'services.yml must hold a map' "$(printf '%s' "$sv_parse_out" | sv_jget message)" 'a false services file keeps the map refusal'
}

t_50_97() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  mv "$SV_B/tailscale" "$SV_B/tailscale.real"
  cat >"$SV_B/tailscale" <<'SH'
#!/bin/bash
if [[ ${1:-} == serve && ${2:-} == status && ${3:-} == --json ]]; then
  printf 'false\n'
  exit 0
fi
exec "$SV_B/tailscale.real" "$@"
SH
  chmod 755 "$SV_B/tailscale"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service-route:web" && p["text"].include?("the tailscale serve status is malformed")}.to_s')" 'a false Serve status is reported malformed'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'a false Serve status records no route'
}

t_50_98() {
  local out
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -rjson -e '
    saved = { "state" => "running", "last_confirmed" => "forged", "next_action" => "forged", "runs" => 3 }
    puts JSON.generate(UG::Launchd.with_saved({}, saved, true))
  ') || fail 'with_saved could not be evaluated'
  assert_eq '{"runs":3,"start_failed":false,"timeout":false}' "$out" \
    'saved status never supplies launchd state, confirmation or next action'
}

t_42_50() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  cj_scripts
  cj_receiver_walls_env
  local dir=$SV_AGENT_HOME/Library/LaunchAgents foreign=$SV_AGENT_HOME/Library/LaunchAgents/underground.svc.one.plist
  mkdir -p "$dir" || fail 'cannot make the agent LaunchAgents folder'
  chmod 755 "$dir" || fail 'cannot set the LaunchAgents folder mode'
  cat >"$foreign" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>underground.svc.one</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/sh</string>
    <string>-c</string>
    <string>echo agent</string>
  </array>
</dict>
</plist>
PLIST
  chmod 644 "$foreign" || fail 'cannot set the agent plist mode'
  local before req out rc=0
  before=$(_ug_sha256 <"$foreign")
  req=$(cj_request one "$SV_AGENT_HOME/.local/state/underground/services/one.log" "$SV_AGENT_HOME" "$SV_ROOT" apply)
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$UG_REPO_ROOT/core/bin/ug-service" <<<"$req" 2>"$SV_T/agent.err") || rc=$?
  assert_eq 77 "$rc" 'an agent-created job sharing a managed label exits 77'
  assert_eq 77 "$(printf '%s' "$out" | sv_jget code)" 'the refusal JSON reports code 77'
  assert_eq 'job ownership shared' "$(printf '%s' "$out" | sv_jget message)" 'the refusal names the shared job ownership'
  assert_eq 'separate managed and agent jobs' "$(printf '%s' "$out" | sv_jget action)" 'the refusal says to separate managed and agent jobs'
  assert_eq "$before" "$(_ug_sha256 <"$foreign")" 'the agent-created plist is unchanged'
  assert_eq 0 "$(sv_launch_count 'bootstrap')" 'the refused job is not bootstrapped'
  assert_eq 0 "$(sv_launch_count 'bootout')" 'the refused job is not booted out'
  rm -f "$foreign" || fail 'cannot remove the agent plist'
  local other=$dir/com.agent.own.plist other_before
  printf '<plist><dict><key>Label</key><string>com.agent.own</string></dict></plist>\n' >"$other"
  chmod 644 "$other"
  other_before=$(_ug_sha256 <"$other")
  rc=0
  req=$(cj_request one "$SV_AGENT_HOME/.local/state/underground/services/one.log" "$SV_AGENT_HOME" "$SV_ROOT" apply)
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$UG_REPO_ROOT/core/bin/ug-service" <<<"$req" 2>"$SV_T/agent.err") || rc=$?
  assert_eq 0 "$rc" "a managed agent job loads separately ($out)"
  [[ -f $dir/underground.svc.one.plist ]] || fail 'the managed agent plist was not written'
  assert_eq "$other_before" "$(_ug_sha256 <"$other")" 'the agent-created job with its own label stays unchanged'
  rm -f "$dir/underground.svc.one.plist" || fail 'cannot remove the managed plist'
  mkdir -p "$SV_ST/loaded" "$SV_ST/mode"
  : >"$SV_ST/loaded/user_4242_underground_svc_one"
  rc=0
  out=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$UG_REPO_ROOT/core/bin/ug-service" <<<"$req" 2>"$SV_T/agent.err") || rc=$?
  assert_eq 77 "$rc" 'a loaded agent-created job sharing a managed label exits 77'
  assert_eq 'job ownership shared' "$(printf '%s' "$out" | sv_jget message)" 'the loaded foreign job refusal names the ownership'
  assert_eq 'separate managed and agent jobs' "$(printf '%s' "$out" | sv_jget action)" 'the loaded foreign job refusal names the action'
  assert_eq 0 "$(sv_launch_count 'bootout')" 'the loaded foreign job is not booted out'
  cj_receiver_walls_done
}

t_42_57() {
  sv_runner_fixture
  printf '#!/bin/sh\n/usr/bin/env | /usr/bin/sort\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  local svc receipt
  svc=$(sv_agent_service 1)
  export SV_AS=agent RUBYLIB=/tmp/ug-evil NODE_PATH=/tmp/ug-evil PYTHONPATH=/tmp/ug-evil LD_PRELOAD=/tmp/ug-evil.so
  sv_runner_run "$svc" ask --status
  unset SV_AS RUBYLIB NODE_PATH PYTHONPATH LD_PRELOAD
  assert_eq 0 "$SV_RUN_RC" "clean launch succeeds ($(<"$SV_T/run.err"))"
  receipt=$(<"$SV_T/run.out")
  assert_contains 'PATH=/usr/bin:/bin:/usr/sbin:/sbin' "$receipt" 'clean launch sets the fixed PATH'
  [[ $receipt != *RUBYLIB* && $receipt != *NODE_PATH* && $receipt != *PYTHONPATH* && $receipt != *LD_PRELOAD* ]] ||
    fail 'hostile plugin/library search variables leaked into the verified release launch'
}

t_50_101() {
  local out
  out=$(/usr/bin/ruby -rtimeout - "$UG_REPO_ROOT/core" <<'RUBY'
require 'timeout'
require File.join(ARGV[0], 'lib', 'process')
begin
  status, _out, _err, timed_out = Timeout.timeout(3) do
    UG::ChildProcess.run(['/usr/bin/true'], env: { 'PATH' => '/usr/bin:/bin' }, timeout: 5,
                         max_output: 65_536, stdin: 'x' * 1_048_576)
  end
  abort 'stdin EPIPE handling timed out' if timed_out
  abort 'stdin EPIPE handling changed the exit status' unless status.success?
rescue Timeout::Error
  abort 'stdin EPIPE handling stalled'
end
class IO
  alias_method :prim_write_nonblock, :write_nonblock
  def write_nonblock(*)
    raise Errno::EIO, 'stub'
  end
end
begin
  # The child must still be alive when the runner first writes, or the stubbed write never runs.
  UG::ChildProcess.run(['/bin/sleep', '2'], env: { 'PATH' => '/usr/bin:/bin' }, timeout: 5,
                       max_output: 65_536, stdin: 'x' * 1024)
  abort 'a non-EPIPE stdin write error was swallowed'
rescue Errno::EIO
end
puts 'ok'
RUBY
) || fail "stdin EPIPE handling failed: $out"
  assert_eq 'ok' "$out" 'child stdin EPIPE closes the sender and other errors raise'
}

t_50_100() {
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require File.join(ARGV[0], 'lib', 'process')
abort 'a missing process raised' unless UG::ChildProcess.stop(999_999_999, grace: 0).nil?
class << Process
  alias_method :prim_orig_kill, :kill
  def kill(*)
    raise Errno::EPERM, 'stub'
  end
end
begin
  UG::ChildProcess.stop(999_999_999, grace: 0)
  abort 'EPERM from a process signal was swallowed'
rescue Errno::EPERM
  puts 'ok'
end
RUBY
) || fail "signal ESRCH handling failed: $out"
  assert_eq 'ok' "$out" 'only ESRCH is ignored when signaling a process group'
}

t_50_103() {
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require File.join(ARGV[0], 'lib', 'process')
begin
  UG::ChildProcess.run(['/usr/bin/true'], env: {}, timeout: 10, max_output: 100) do
    sleep 0.3
    raise Interrupt
  end
  abort 'the interrupted run returned'
rescue Interrupt
  puts 'ok'
rescue StandardError => e
  abort "the interrupt was replaced by #{e.class}: #{e.message}"
end
RUBY
) || fail "an interrupted child run lost its interrupt: $out"
  assert_eq 'ok' "$out" 'an interrupt while the child has exited unreaped reaches the caller'
}

t_50_102() {
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require File.join(ARGV[0], 'lib', 'process')
status, text, = UG::ChildProcess.run(['/bin/sh', '-c', 'printf left-in-pipe'], env: {}, timeout: 10,
                                     max_output: 100) { sleep 0.3 }
abort "the child failed: #{status.inspect}" unless status.success?
puts text
RUBY
) || fail "the final output drain failed: $out"
  assert_eq 'left-in-pipe' "$out" 'output still in the pipe after the child exits is kept'
}

s74_service() {
  printf '[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,'
  printf '"argv":["%s"],"paths":["%s"],"secret_env":{"TOKEN":"api-token"},' "$1" "$1"
  printf '"enabled":true,"held":false}]'
}

s74_prog() {
  cat >"$SV_ROOT/prog.sh" <<'SH'
#!/bin/sh
printf '[%s]\n' "${TOKEN-}"
exit 0
SH
  chmod 755 "$SV_ROOT/prog.sh"
}

t_74_1() {
  sv_fixture
  local base=$'format: 1\nservices:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n'
  sv_parse_services "${base}"$'    secret_env:\n      TOKEN: api-token\n'
  sv_parse_ok 'a service with secret_env'
  local token
  token=$(printf '%s' "$sv_parse_out" |
    /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][0]["secret_env"]["TOKEN"]')
  assert_eq api-token "$token" 'the secret_env map is preserved'
  sv_parse_services "${base}"$'    secret_env:\n      TOKEN: ../escape\n'
  sv_parse_bad 78 'an unsafe secret grant name'
  sv_parse_services "${base}"$'    secret_env:\n      BAD-NAME: api-token\n'
  sv_parse_bad 78 'an invalid secret environment name'
  sv_parse_services "${base}"$'    env:\n      TOKEN: plain\n    secret_env:\n      TOKEN: api-token\n'
  sv_parse_bad 78 'a secret_env key that repeats env'
  sv_parse_services "${base}"$'    secret_env: [api-token]\n'
  sv_parse_bad 78 'secret_env that is not a map'
}

t_74_4() {
  sv_runner_fixture
  local marker=SERVICE-SECRET-74-4
  mkdir -p "$SV_STORE/keys" || fail 'cannot make the key store folder'
  printf '%s\n' "$marker" >"$SV_STORE/keys/api-token"
  chmod 600 "$SV_STORE/keys/api-token"
  s74_prog
  local svc
  svc=$(s74_service "$SV_ROOT/prog.sh")
  export SV_AS=agent
  sv_runner_run "$svc" ask
  assert_eq 0 "$SV_RUN_RC" "service secret env starts the service ($(<"$SV_T/run.err"))"
  assert_eq "[$marker]" "$(<"$SV_T/run.out")" \
    'the service receives the secret as an environment variable'
  local state=$SV_AGENT_HOME/.local/state/underground/services/ask.json
  local log=$SV_AGENT_HOME/.local/state/underground/log.jsonl
  [[ $(<"$state") != *"$marker"* ]] || fail 'the service secret leaked to the service state'
  [[ ! -e $log || $(<"$log") != *"$marker"* ]] || fail 'the service secret leaked to the log'
}

t_74_5() {
  sv_runner_fixture
  s74_prog
  local svc
  svc=$(s74_service "$SV_ROOT/prog.sh")
  export SV_AS=agent
  sv_runner_run "$svc" ask
  assert_eq 78 "$SV_RUN_RC" 'a missing service secret key is refused'
  assert_contains 'the service secret is missing' "$(<"$SV_T/run.err")" \
    'the missing service secret message is shown'
  [[ ! -s $SV_T/run.out ]] || fail 'the service started without its secret key'
  mkdir -p "$SV_STORE/keys" || fail 'cannot make the key store folder'
  : >"$SV_STORE/keys/api-token"
  chmod 600 "$SV_STORE/keys/api-token"
  sv_runner_run "$svc" ask
  assert_eq 78 "$SV_RUN_RC" 'an empty service secret key is refused'
  assert_contains 'the service secret is empty' "$(<"$SV_T/run.err")" \
    'the empty service secret message is shown'
  [[ ! -s $SV_T/run.out ]] || fail 'the service started with an empty secret key'
}

t_74_6() {
  sv_runner_fixture
  s74_prog
  local svc
  svc=$(s74_service "$SV_ROOT/prog.sh")
  export SV_AS=agent
  mkdir -p "$SV_STORE/keys" || fail 'cannot make the key store folder'
  printf 'UNSAFE-74-6\n' >"$SV_STORE/keys/api-token"
  chmod 644 "$SV_STORE/keys/api-token"
  sv_runner_run "$svc" ask
  assert_eq 77 "$SV_RUN_RC" 'an open service secret key is refused'
  assert_contains 'the service secret is not a closed owner file' "$(<"$SV_T/run.err")" \
    'the open key refusal names the file check'
  [[ ! -s $SV_T/run.out ]] || fail 'the service started with an open secret key'
  chmod 600 "$SV_STORE/keys/api-token"
  mv "$SV_STORE/keys/api-token" "$SV_T/plain-token"
  ln -s "$SV_T/plain-token" "$SV_STORE/keys/api-token"
  sv_runner_run "$svc" ask
  assert_eq 77 "$SV_RUN_RC" 'a symlinked service secret key is refused'
  [[ ! -s $SV_T/run.out ]] || fail 'the service started with a symlinked secret key'
  rm -f "$SV_STORE/keys/api-token"
  chmod 777 "$SV_STORE/keys"
  printf 'OPEN-DIR\n' >"$SV_STORE/keys/api-token"
  chmod 600 "$SV_STORE/keys/api-token"
  sv_runner_run "$svc" ask
  assert_eq 77 "$SV_RUN_RC" 'a writable key store folder is refused'
  assert_contains 'the secret key store is not safe' "$(<"$SV_T/run.err")" \
    'the open key store refusal names the check'
}

t_74_7() {
  sv_fixture
  sv_place_prog "$SV_COMMIT" bin/run
  local json
  json=$(sv_service_json one always agent)
  json=$(printf '%s' "$json" | /usr/bin/ruby -rjson -e '
    d = JSON.parse(STDIN.read)
    d["services"][0]["secret_env"] = { "TOKEN" => "api-token" }
    puts JSON.generate(d)
  ')
  sv_manifest "$SV_COMMIT" "$json"
  sv_engine_run "$SV_COMMIT" 'one'
  local item
  item=$(sv_runtime_item "$SV_STORE/services-agent.json" one)
  assert_eq api-token "$(printf '%s' "$item" | sv_jget secret_env TOKEN)" \
    'the agent runtime manifest keeps the secret_env declaration'
  local digest1
  digest1=$(printf '%s' "$item" | sv_jget definition_digest)
  json=$(printf '%s' "$json" | /usr/bin/ruby -rjson -e '
    d = JSON.parse(STDIN.read)
    d["services"][0]["secret_env"] = { "TOKEN" => "other-token" }
    puts JSON.generate(d)
  ')
  sv_manifest "$SV_COMMIT" "$json"
  sv_engine_run "$SV_COMMIT" 'one'
  item=$(sv_runtime_item "$SV_STORE/services-agent.json" one)
  assert_eq other-token "$(printf '%s' "$item" | sv_jget secret_env TOKEN)" \
    'a changed secret_env declaration reaches the runtime manifest'
  [[ $(printf '%s' "$item" | sv_jget definition_digest) != "$digest1" ]] ||
    fail 'a changed secret_env declaration kept the same definition digest'
}

t_76_1() {
  sv_fixture
  local base=$'format: 1\nservices:\n  - name: one\n    run: ["store:bin/one"]\n    when: always\n' out
  sv_parse_services "${base}"$'    sandbox: false\n'
  sv_parse_ok 'an agent service without the sandbox'
  out=$(printf '%s' "$sv_parse_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][0]["sandbox"].inspect')
  assert_eq false "$out" 'the choice is kept'
  sv_parse_services "${base}"$'    sandbox: true\n'
  sv_parse_ok 'an agent service with the sandbox'
  out=$(printf '%s' "$sv_parse_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["services"][0]["sandbox"].inspect')
  assert_eq nil "$out" 'the sandbox is the default'
  sv_parse_services "${base}"$'    sandbox: "off"\n'
  sv_parse_bad 78 'a sandbox value that is not true or false'
  sv_parse_services "${base}"$'    as: owner\n    sandbox: false\n'
  sv_parse_bad 78 'a sandbox choice for an owner service'
}

s76_fixture() {
  sv_runner_fixture
  export SV_AS=agent
  local i
  mkdir -p "$SV_STORE/$SV_COMMIT/bin" || fail 'cannot make the program folder'
  cat >"$SV_STORE/$SV_COMMIT/bin/one" <<'PROG' || fail 'cannot write the program'
#!/bin/sh
if (printf x >"$HOME/made-by-service") 2>/dev/null; then printf 'home:yes '; else printf 'home:no '; fi
if (printf x >"$1") 2>/dev/null; then printf 'outside:yes '; else printf 'outside:no '; fi
if /usr/bin/ruby -rsocket -e 'TCPSocket.new("127.0.0.1", ARGV[0].to_i).close' "$2" 2>/dev/null
then echo net:yes; else echo net:no; fi
PROG
  chmod 755 "$SV_STORE/$SV_COMMIT/bin/one"
  /usr/bin/ruby -rsocket -e 's = TCPServer.new("127.0.0.1", 0); File.write(ARGV[0], s.addr[1].to_s); Thread.new { sleep 60; exit }; loop { s.accept.close }' \
    "$SV_T/port" >/dev/null 2>&1 &
  S76_PID=$!
  for ((i = 0; i < 100; i++)); do [[ ! -s $SV_T/port ]] || break; sleep 0.05; done
  [[ -s $SV_T/port ]] || fail 'the loopback listener did not start'
}

s76_apply() {
  local extra=${1:-}
  sv_manifest "$SV_COMMIT" '{"format":1,"commit":"'"$SV_COMMIT"'","owner_only":[],"tools":{},"services":[{"name":"one","run":["store:bin/one","'"$SV_T/outside.txt"'","'"$(<"$SV_T/port")"'"],"as":"agent","when":"on call","when_kind":"on_call","interval":null,"calendar":null,"requires":null,"route":null,"upstream":null,"allowed_args":[],"limit":30'"$extra"'}]}'
  sv_engine_run "$SV_COMMIT" one
  SV_RUN_RC=0
  /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" one >"$SV_T/run.out" 2>"$SV_T/run.err" || SV_RUN_RC=$?
  assert_eq 0 "$SV_RUN_RC" "the service runs ($(<"$SV_T/run.err"))"
}

t_76_2() {
  s76_fixture
  s76_apply
  assert_eq 'home:yes outside:no net:yes' "$(<"$SV_T/run.out")" 'a narrow tool has its home and the network, and nothing outside'
  assert_eq 'on (on call)' "$(sv_fact one)" 'the status of a narrow tool is unchanged'
  s76_apply ',"sandbox":false'
  assert_eq 'home:yes outside:yes net:yes' "$(<"$SV_T/run.out")" 'a general job runner runs plainly as the account'
  assert_eq 'on (on call), without the sandbox' "$(sv_fact one)" 'the status shows a service without the sandbox'
  kill "$S76_PID"
}

t_76_3() {
  local out
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -e '
    list = UG::Services::Confinement.temp_dirs
    abort "no private temp folder" if list.empty?
    abort "a shared folder is on the list: #{list}" if list.any? { |d| ["/tmp", "/private/tmp", "/var/tmp"].include?(File.realpath(d)) }
    abort "another account owns it: #{list}" unless list.all? { |d| File.stat(d).uid == Process.uid && File.stat(d).mode & 0o022 == 0 }
    puts "ok"') || fail "wrong temp folders: $out"
  assert_eq ok "$out" 'the writable temp folders belong to this account only'
}

t_76_4() {
  sv_runner_fixture
  local out
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -e '
    spec = { "name" => "one", "as" => "agent", "commit" => "a" * 40, "argv" => ["/x"], "paths" => [] }
    a = UG::Services.job_digest(spec); b = UG::Services.job_digest(spec.merge("sandbox" => false))
    puts a == b ? "same" : "different"')
  assert_eq different "$out" 'a changed sandbox choice restarts the running job'
}

t_76_5() {
  local out dir
  ug_mktemp_dir
  dir=$(cd "$UG_TMPDIR" && pwd -P)
  mkdir -p "$dir/real" "$dir/open" && chmod 700 "$dir/real" && chmod 777 "$dir/open" && ln -s /private/tmp "$dir/link" ||
    fail 'cannot make the folders'
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -e '
    c = UG::Services::Confinement; d = ARGV[0]
    puts %w[real link open none].map { |n| c.own_folder?("#{d}/#{n}") }.join(" ")
    puts c.own_folder?("#{d}/real", Process.uid + 1)' "$dir") || fail "the check crashed: $out"
  assert_eq $'true false false false\nfalse' "$out" 'only a real private folder of the account counts as its temp folder'
}

t_76_6() {
  sv_fixture
  sv_manifest "$SV_COMMIT" "$(s76_held false null)"
  mkdir -p "$SV_STORE/$SV_COMMIT/bin" && printf '#!/bin/sh\nexit 0\n' >"$SV_STORE/$SV_COMMIT/bin/one" &&
    chmod 755 "$SV_STORE/$SV_COMMIT/bin/one" || fail 'cannot make the program'
  sv_engine_run "$SV_COMMIT" one
  assert_eq false "$(s76_field sandbox)" 'the plain service is marked'
  local before
  before=$(s76_field job_digest)
  sv_manifest "$SV_COMMIT" "$(s76_held true '{"name":"gamma","version":"9.9"}')"
  sv_engine_run "$SV_COMMIT" one
  assert_contains held "$(sv_fact one)" 'the service is held'
  assert_eq nil "$(s76_field sandbox)" 'a held service gets the sandbox back'
  [[ $(s76_field job_digest) != "$before" ]] || fail 'the running job does not restart in the sandbox'
  sv_manifest "$SV_COMMIT" "$(s76_held false null)"
  sv_engine_run "$SV_COMMIT" one
  sv_manifest "$SV_COMMIT" "$(s76_held false '{"name":"gamma","version":"9.9"}')"
  sv_engine_run "$SV_COMMIT" one
  assert_eq false "$(s76_field sandbox)" 'a held service keeps the choice that the config still has'
}

s76_held() {
  local extra=
  [[ $1 == true ]] || extra=',"sandbox":false'
  printf '{"format":1,"commit":"%s","owner_only":[],"tools":{},"services":[{"name":"one","run":["store:bin/one"],"as":"agent","when":"always","when_kind":"always","interval":null,"calendar":null,"requires":%s,"route":null,"upstream":null,"allowed_args":[],"limit":null%s}]}' \
    "$SV_COMMIT" "$2" "$extra"
}

s76_field() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"][0][ARGV[1]].inspect' "$SV_STORE/services-agent.json" "$1"
}

t_76_7() {
  sv_runner_fixture
  export SV_AS=agent
  printf '#!/bin/sh\nprintf "%%s\\n" "$TMPDIR"\n' >"$SV_ROOT/prog.sh"
  local base='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$SV_ROOT/prog.sh"'"],"paths":[],"enabled":true,"held":false'
  sv_runner_run "$base}]" ask
  assert_eq "$SV_T/agent-temp" "$(<"$SV_T/run.out")" 'a narrow tool gets the private temp folder'
  sv_runner_run "$base"',"env":{"TMPDIR":"'"$SV_AGENT_HOME"'"}}]' ask
  assert_eq "$SV_AGENT_HOME" "$(<"$SV_T/run.out")" 'the temp folder from services.yml wins'
}

t_76_8() {
  sv_runner_fixture
  local short agent
  short=$(/usr/bin/mktemp -d /private/tmp/ug-agent.XXXXXX) || fail 'cannot make a short folder'
  UG_TMPDIRS+=("$short")
  agent=$short/launchd.x
  mkdir -p "$agent" && chmod 700 "$agent" || fail 'cannot make the agent folder'
  /usr/bin/ruby -rsocket -e 's = UNIXServer.new(ARGV[0]); Thread.new { sleep 120; exit }; loop { s.accept.close }' "$agent/Listeners" >/dev/null 2>&1 &
  local i
  for ((i = 0; i < 100; i++)); do [[ -S $agent/Listeners ]] && break; sleep 0.05; done
  printf '\nUG::Links.send(:remove_const, :AGENT_SOCKETS)\nUG::Links.const_set(:AGENT_SOCKETS, "%s/launchd.*/Listeners")\n' "$short" >>"$SV_CORE/lib/links.rb" ||
    fail 'cannot point the core at the test agent'
  printf '#!/bin/sh\nprintf "%%s" "${SSH_AUTH_SOCK:-none}"\n' >"$SV_ROOT/prog.sh"
  chmod 755 "$SV_ROOT/prog.sh"
  local svc='[{"name":"own","as":"%s","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'$SV_ROOT/prog.sh'"],"paths":[],"enabled":true,"held":false}]'
  SV_AS=owner sv_runner_run "$(printf "$svc" owner)" own
  assert_eq 0 "$SV_RUN_RC" "the owner service runs ($(<"$SV_T/run.err"))"
  assert_eq "$agent/Listeners" "$(<"$SV_T/run.out")" 'an owner service gets the key agent of the login session'
  SV_AS=agent sv_runner_run "$(printf "$svc" agent)" own
  assert_eq 0 "$SV_RUN_RC" "the agent service runs ($(<"$SV_T/run.err"))"
  assert_eq none "$(<"$SV_T/run.out")" 'an agent service never gets the key agent of the owner'
}

t_76_9() {
  local d out pid
  d=$(/usr/bin/mktemp -d /private/tmp/ug-agent.XXXXXX) || fail 'cannot make a short folder'
  UG_TMPDIRS+=("$d")
  ssh-keygen -q -t ed25519 -N secretpw -f "$d/locked" && ssh-keygen -q -t ed25519 -N '' -f "$d/open" || fail 'cannot make keys'
  printf '#!/bin/sh\necho secretpw\n' >"$d/pass" && chmod 755 "$d/pass"
  pid=$(/usr/bin/ssh-agent -a "$d/agent" -s | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')
  [[ -n $pid ]] || fail 'cannot start a test agent'
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -e '
    s = UG::Services; d = ARGV[0]; sock = "#{d}/agent"
    puts s.missing_agent_key(["#{d}/open.pub"], sock).inspect
    puts s.missing_agent_key(["#{d}/open.pub", "#{d}/locked.pub"], sock)
    puts s.missing_agent_key(["#{d}/locked.pub"], nil)
    system({ "SSH_AUTH_SOCK" => sock, "SSH_ASKPASS" => "#{d}/pass", "SSH_ASKPASS_REQUIRE" => "force" },
           "/usr/bin/ssh-add", "#{d}/locked", in: "/dev/null", err: "/dev/null") or abort "ssh-add failed"
    puts s.missing_agent_key(["#{d}/locked.pub"], sock).inspect' "$d" 2>&1)
  kill "$pid" 2>/dev/null
  assert_eq "nil
$d/locked
$d/locked
nil" "$out" 'a passphrase login key counts as missing until the key agent holds it'
}

t_76_10() {
  local out
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -e '
    e = UG::Services::Engine.allocate
    info = { "loaded" => true, "failures" => 1, "last_exit" => 3 }
    puts e.send(:job_problem, info, false, "at").inspect
    puts e.send(:job_problem, info, false, "every").inspect
    puts e.send(:job_problem, info.merge("failures" => 0), false, "at").inspect')
  assert_eq '"its last run failed (exit 3)"
nil
nil' "$out" 'a daily job reports its first failed run, a frequent job waits for three'
}

t_76_11() {
  local d out pid
  d=$(/usr/bin/mktemp -d /private/tmp/ug-agent.XXXXXX) || fail 'cannot make a short folder'
  UG_TMPDIRS+=("$d")
  ssh-keygen -q -t ed25519 -N secretpw -f "$d/locked" || fail 'cannot make a key'
  printf '#!/bin/sh\necho secretpw\n' >"$d/pass" && chmod 755 "$d/pass"
  # Stands in for macOS: loads the key from "the keychain" (here the helper above) without typing.
  printf '#!/bin/sh\n[ "$1" = --apple-load-keychain ] || exit 9\nSSH_ASKPASS=%s/pass SSH_ASKPASS_REQUIRE=force exec /usr/bin/ssh-add %s/locked </dev/null 2>/dev/null\n' "$d" "$d" >"$d/ssh-add"
  chmod 755 "$d/ssh-add"
  pid=$(/usr/bin/ssh-agent -a "$d/agent" -s | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')
  [[ -n $pid ]] || fail 'cannot start a test agent'
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -e '
    d = ARGV[0]
    UG::Links.define_singleton_method(:agent_socket) { |*| "#{d}/agent" }
    e = UG::Services::Engine.allocate
    e.instance_variable_set(:@config, { "account" => { "login_keys" => ["#{d}/locked.pub"] } })
    UG::Services.send(:remove_const, :SSH_ADD); UG::Services.const_set(:SSH_ADD, "#{d}/missing")
    puts e.send(:login_key_problems).map { |p| p["id"] }.inspect
    UG::Services.send(:remove_const, :SSH_ADD); UG::Services.const_set(:SSH_ADD, "#{d}/ssh-add")
    puts e.send(:login_key_problems).inspect' "$d" 2>&1)
  kill "$pid" 2>/dev/null
  assert_eq '["login-key"]
[]' "$out" 'a sync refills an empty key agent from the keychain, and reports only what it cannot refill'
}
