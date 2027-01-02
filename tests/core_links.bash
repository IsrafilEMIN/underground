cl_fixture() {
  ug_mktemp_dir
  CL_T=$UG_TMPDIR
  CL_B=$CL_T/bin
  CL_HOME=$CL_T/home
  CL_OWNER_HOME=$CL_T/owner_home
  CL_LIVE_HOME=$CL_T/live_home
  CL_STORE_ROOT=$CL_T/opt
  CL_STORE=$CL_STORE_ROOT/config
  mkdir -p "$CL_B" "$CL_HOME" "$CL_STORE_ROOT/lib" "$CL_STORE_ROOT/bin" "$CL_STORE"
  chmod 700 "$CL_HOME"
  chmod 755 "$CL_STORE_ROOT" "$CL_STORE_ROOT/lib" "$CL_STORE_ROOT/bin" "$CL_STORE"
  printf '127.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA\n' \
    >"$CL_STORE_ROOT/lib/known_hosts"
  chmod 444 "$CL_STORE_ROOT/lib/known_hosts"
  printf '#!/usr/bin/ruby\nexit 0\n' >"$CL_STORE_ROOT/bin/ug-link"
  chmod 555 "$CL_STORE_ROOT/bin/ug-link"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' \
    >"$CL_T/id_test.pub"
  printf 'PRIVATE KEY\n' >"$CL_T/id_test"
  chmod 600 "$CL_T/id_test"
  printf 'mine\n' >"$CL_HOME/keep.txt"
  cl_write_ssh
  cl_write_stub
  CL_CFG=$(cl_cfg_json underground owner "$CL_STORE_ROOT" "$CL_T/id_test.pub")
  PATH="$CL_B:$PATH"
  export PATH
}

cl_cfg_json() {
  /usr/bin/ruby -rjson -e 'puts JSON.generate("account"=>{"name"=>ARGV[0],"owner"=>ARGV[1],"folder"=>ARGV[2],"login_keys"=>ARGV[3..-1]})' "$@"
}

cl_map() {
  /usr/bin/ruby -rjson -e 'puts JSON.generate(Hash[ARGV.each_slice(2).to_a])' "$@"
}

cl_jget() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); v=ARGV.inject(d){|x,k| x.is_a?(Hash) ? x[k] : nil}; puts(v.is_a?(Array) ? v.join(",") : v.to_s)' "$@"
}

cl_mode() {
  /usr/bin/ruby -e 'printf("%o\n", File.lstat(ARGV[0]).mode & 07777)' "$1"
}

cl_kh_write() {
  chmod 644 "$CL_STORE_ROOT/lib/known_hosts" 2>/dev/null || true
  printf '%s\n' "$1" >"$CL_STORE_ROOT/lib/known_hosts"
  chmod "${2:-444}" "$CL_STORE_ROOT/lib/known_hosts"
}

cl_write_ssh() {
  cat >"$CL_T/ssh.tmpl" <<'RUBY'
#!/usr/bin/ruby
require 'json'
log = '@LOG@'
out_file = '@OUT@'
rc_file = '@RC@'
input = STDIN.read
File.open(log, 'a') do |f|
  f.puts(JSON.generate('args' => ARGV, 'env' => ENV.keys.sort, 'input' => input))
end
rc = File.exist?(rc_file) ? File.read(rc_file).strip.to_i : 0
if File.exist?(out_file)
  STDOUT.write(File.read(out_file))
else
  STDOUT.write(JSON.generate('format' => 1, 'ok' => true, 'moved' => []))
end
exit rc
RUBY
  render "$CL_T/ssh.tmpl" "$CL_B/ssh" "LOG=$CL_T/ssh.log" "OUT=$CL_T/ssh.out" "RC=$CL_T/ssh.rc"
  chmod 755 "$CL_B/ssh"
}

cl_write_stub() {
  cat >"$CL_T/etc_stub.tmpl" <<'RUBY'
require 'etc'
module Etc
  class << self
    alias_method :__cl_getpwuid, :getpwuid
    alias_method :__cl_getpwnam, :getpwnam
    def getpwuid(uid = Process.uid)
      return Struct.new(:name, :dir).new('underground', '@HOME@') if uid == Process.uid
      __cl_getpwuid(uid)
    end
    def getpwnam(name)
      return Struct.new(:name, :dir, :uid).new(name, '@HOME@', Process.uid) if name == 'underground'
      return Struct.new(:name, :dir).new('owner', '@OWNER@') if name == 'owner'
      return Struct.new(:name, :dir).new('ugagent', '@LIVE@') if name == 'ugagent'
      __cl_getpwnam(name)
    end
  end
end
CL_HOME = '@HOME@'
CL_ROOT = '@ROOT@'
CL_AGENT_UID = @AGENT_UID@
class CLStat
  def initialize(stat, uid)
    @stat = stat
    @uid = uid
  end
  def uid
    @uid
  end
  def directory?
    @stat.directory?
  end
  def symlink?
    @stat.symlink?
  end
  def file?
    @stat.file?
  end
  def mode
    @stat.mode
  end
  def size
    @stat.size
  end
end
Process.define_singleton_method(:uid) { CL_AGENT_UID }
Process.define_singleton_method(:euid) { CL_AGENT_UID }
CL_REAL_LSTAT = File.method(:lstat)
File.define_singleton_method(:lstat) do |path|
  stat = CL_REAL_LSTAT.call(path)
  p = path.to_s
  if p == CL_HOME || p.start_with?(CL_HOME + '/')
    CLStat.new(stat, CL_AGENT_UID)
  elsif p == CL_ROOT || p.start_with?(CL_ROOT + '/')
    CLStat.new(stat, ENV['CL_PROTECTED_UID'] ? ENV['CL_PROTECTED_UID'].to_i : 0)
  else
    stat
  end
end
RUBY
  render "$CL_T/etc_stub.tmpl" "$CL_T/etc_stub.rb" \
    "HOME=$CL_HOME" "ROOT=$CL_STORE_ROOT" "AGENT_UID=4242" \
    "OWNER=$CL_OWNER_HOME" "LIVE=$CL_LIVE_HOME"
}

CL_DRIVER='require "json"
require ARGV[0]
cfg=JSON.parse(File.read(ARGV[1]))
old=JSON.parse(File.read(ARGV[2]))
newm=JSON.parse(File.read(ARGV[3]))
check=ARGV[4]=="1"
begin
  moved=UG::Links.new(cfg).apply(old,newm,check:check)
  puts JSON.generate("ok"=>true,"moved"=>moved)
rescue UG::Error => e
  puts JSON.generate("ok"=>false,"code"=>e.code,"id"=>e.id,"message"=>e.message,"action"=>e.action)
  exit e.code
end'

cl_apply() {
  local cfg=$1 old=$2 new=$3 check=${4:-0}
  printf '%s' "$cfg" >"$CL_T/cfg.json"
  printf '%s' "$old" >"$CL_T/old.json"
  printf '%s' "$new" >"$CL_T/new.json"
  CL_OUT=$(/usr/bin/ruby -e "$CL_DRIVER" "$UG_REPO_ROOT/core/lib/links.rb" \
    "$CL_T/cfg.json" "$CL_T/old.json" "$CL_T/new.json" "$check" 2>"$CL_T/apply.err") && CL_RC=0 || CL_RC=$?
}

cl_ssh_count() {
  /usr/bin/ruby -e 'puts(File.exist?(ARGV[0]) ? File.readlines(ARGV[0]).size : 0)' "$CL_T/ssh.log"
}

# A socket path may hold at most 104 bytes, so agent sockets live in a short folder that the case removes.
cl_short_dir() {
  CL_SHORT=$(/usr/bin/mktemp -d /private/tmp/ug-agent.XXXXXX) || fail 'cannot make a short folder'
  UG_TMPDIRS+=("$CL_SHORT")
}

# A real listening socket in a private folder, like the key agent that launchd makes.
cl_agent_socket() {
  mkdir -p "$1" && chmod 700 "$1" || fail 'cannot make the agent folder'
  /usr/bin/ruby -rsocket -e 's = UNIXServer.new(ARGV[0]); Thread.new { sleep 120; exit }; loop { s.accept.close }' "$1/Listeners" >/dev/null 2>&1 &
  local i
  for ((i = 0; i < 100; i++)); do [[ -S $1/Listeners ]] && return 0; sleep 0.05; done
  fail 'the agent socket did not appear'
}

cl_last_ssh() {
  /usr/bin/ruby -e 'puts(File.readlines(ARGV[0]).last.to_s.chomp)' "$CL_T/ssh.log"
}

cl_ssh_reply() {
  printf '%s' "$1" >"$CL_T/ssh.out"
  printf '%s\n' "$2" >"$CL_T/ssh.rc"
}

cl_ssh_clear() {
  rm -f "$CL_T/ssh.out" "$CL_T/ssh.rc"
}

cl_refuse() {
  local code=$1 id=$2 what=$3
  assert_eq "$code" "$CL_RC" "$what exits $code ($CL_OUT)"
  assert_eq "$id" "$(printf '%s' "$CL_OUT" | cl_jget id)" "$what id is $id"
}

cl_run_input() {
  local raw=$1 lock=${2:-lock}
  printf '%s' "$raw" >"$CL_T/req.json"
  if [[ $lock == lock ]]; then chmod 0555 "$CL_STORE_ROOT" "$CL_STORE"; fi
  CL_OUT=$(/usr/bin/ruby -r "$CL_T/etc_stub.rb" "$UG_REPO_ROOT/core/bin/ug-link" \
    <"$CL_T/req.json" 2>"$CL_T/recv.err") && CL_RC=0 || CL_RC=$?
  if [[ $lock == lock ]]; then chmod 0755 "$CL_STORE_ROOT" "$CL_STORE"; fi
}

cl_req_vals() {
  /usr/bin/ruby -rjson -e 'puts JSON.generate("format"=>1,"user"=>ARGV[0],"owner"=>ARGV[1],"home"=>ARGV[2],"root"=>ARGV[3],"store"=>ARGV[4],"old"=>JSON.parse(ARGV[5]),"new"=>JSON.parse(ARGV[6]))' "$@"
}

cl_req() {
  cl_req_vals underground owner "$CL_HOME" "$CL_STORE_ROOT" "$CL_STORE" "$1" "$2"
}

cl_send() {
  cl_run_input "$(cl_req "$1" "$2")" "${3:-lock}"
}

cl_refuse_recv() {
  local code=$1 reason=$2 what=$3
  assert_eq "$code" "$CL_RC" "$what exits $code ($CL_OUT)"
  assert_eq "$reason" "$(printf '%s' "$CL_OUT" | cl_jget reason)" "$what reason is $reason"
}

t_43_1() {
  cl_fixture
  local new last input
  new=$(cl_map '.config/app' "$CL_STORE/current/home/app" \
    '.agents/AGENTS.md' "$CL_STORE/current/.agents/AGENTS.md")
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 0 "$CL_RC" "owner apply succeeds ($CL_OUT)"
  assert_eq true "$(printf '%s' "$CL_OUT" | cl_jget ok)" 'owner apply reports ok'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'link changes are not reported as moved'
  assert_eq 1 "$(cl_ssh_count)" 'one ssh call is made'
  last=$(cl_last_ssh)
  input=$(printf '%s' "$last" | cl_jget input)
  assert_eq underground "$(printf '%s' "$input" | cl_jget user)" 'request user comes from account.name'
  assert_eq owner "$(printf '%s' "$input" | cl_jget owner)" 'request owner comes from account.owner'
  assert_eq /Users/underground "$(printf '%s' "$input" | cl_jget home)" 'request home is the agent home'
  assert_eq "$CL_STORE_ROOT" "$(printf '%s' "$input" | cl_jget root)" 'request root is account.folder'
  assert_eq "$CL_STORE" "$(printf '%s' "$input" | cl_jget store)" 'request store is root/config'
  assert_contains "\"new\":{\".config/app\":\"$CL_STORE/current/home/app\"" "$input" 'request carries absolute store links'
  assert_contains ',"127.0.0.1",' "$last" 'ssh targets loopback'
  assert_contains "\"$CL_STORE_ROOT/bin/ug-link\"" "$last" 'command is the absolute installed receiver'
  assert_contains '"-l","underground"' "$last" 'ssh logs in as the agent account'
  assert_eq '' "$(cat "$CL_T/apply.err")" 'owner apply writes no stderr'
}

t_43_2() {
  cl_fixture
  cl_short_dir
  cl_agent_socket "$CL_SHORT/agent"
  export SSH_AUTH_SOCK=$CL_SHORT/agent/Listeners SSH_AGENT_PID=12345
  local new last envs
  new=$(cl_map '.config/app' "$CL_STORE/current/home/app")
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 0 "$CL_RC" "owner apply with ssh flags succeeds ($CL_OUT)"
  last=$(cl_last_ssh)
  assert_contains '"-F","/dev/null"' "$last" 'ssh ignores user and system config'
  assert_contains '"-o","BatchMode=yes"' "$last" 'ssh runs without prompts'
  assert_contains '"-o","ForwardAgent=no"' "$last" 'ssh never forwards the agent'
  assert_contains '"-o","IdentitiesOnly=yes"' "$last" 'only the configured key is offered'
  [[ $last != *IdentityAgent* ]] || fail 'ssh must not disable the identity agent for passphrase keys'
  assert_contains '"-o","UserKnownHostsFile='"$CL_STORE_ROOT"'/lib/known_hosts"' "$last" 'host key comes from pinned known_hosts'
  assert_contains '"-o","GlobalKnownHostsFile=/dev/null"' "$last" 'global known hosts are disabled'
  assert_contains '"-o","StrictHostKeyChecking=yes"' "$last" 'host key checking is strict'
  assert_contains '"-o","UpdateHostKeys=no"' "$last" 'known_hosts is never updated'
  assert_contains '"-o","HostKeyAlgorithms=ssh-ed25519"' "$last" 'only the pinned ed25519 host key is accepted'
  assert_contains '"-i","'"$CL_T"'/id_test"' "$last" 'identity is login_keys without .pub'
  assert_contains '"-l","underground"' "$last" 'login user is account.name'
  envs=$(printf '%s' "$last" | cl_jget env)
  [[ $envs == *SSH_AUTH_SOCK* ]] || fail 'SSH_AUTH_SOCK must pass through for passphrase keys'
  [[ $envs != *SSH_AGENT_PID* ]] || fail 'other ssh agent variables must not reach the child'
  [[ $last != *'id_test.pub'* ]] || fail 'the public key path must not be passed to ssh'
}

t_43_3() {
  cl_fixture
  printf 'PRIVATE2\n' >"$CL_T/id_two"
  chmod 600 "$CL_T/id_two"
  printf 'ssh-ed25519 AAAA two@example\n' >"$CL_T/id_two.pub"
  local cfg new last
  new=$(cl_map '.x' "$CL_STORE/current/x")
  cfg=$(cl_cfg_json underground owner "$CL_STORE_ROOT" "$CL_T/id_test.pub" "$CL_T/id_two.pub")
  cl_apply "$cfg" '{}' "$new" 0
  assert_eq 0 "$CL_RC" "two login keys are accepted ($CL_OUT)"
  last=$(cl_last_ssh)
  assert_contains '"-i","'"$CL_T"'/id_test"' "$last" 'first private key is used'
  assert_contains '"-i","'"$CL_T"'/id_two"' "$last" 'second private key is used'
  printf 'ssh-ed25519 AAAA x@example\n' >"$CL_T/id_pubonly.pub"
  cfg=$(cl_cfg_json underground owner "$CL_STORE_ROOT" "$CL_T/id_pubonly.pub")
  cl_apply "$cfg" '{}' "$new" 0
  cl_refuse 78 link_key 'a pub key without a private key'
  assert_contains 'private key' "$(printf '%s' "$CL_OUT" | cl_jget message)" 'missing private key message is clear'
  cfg=$(cl_cfg_json underground owner "$CL_STORE_ROOT" "$CL_T/id_test")
  cl_apply "$cfg" '{}' "$new" 0
  cl_refuse 78 link_setting 'a login key without .pub'
  cfg=$(cl_cfg_json underground owner relative/path "$CL_T/id_test.pub")
  cl_apply "$cfg" '{}' "$new" 0
  cl_refuse 78 link_setting 'a relative folder'
  cfg=$(cl_cfg_json underground underground "$CL_STORE_ROOT" "$CL_T/id_test.pub")
  cl_apply "$cfg" '{}' "$new" 0
  cl_refuse 78 link_setting 'owner equal to name'
  cfg=$(cl_cfg_json underground owner "$CL_STORE_ROOT")
  cl_apply "$cfg" '{}' "$new" 0
  cl_refuse 78 link_setting 'empty login_keys'
  assert_eq 1 "$(cl_ssh_count)" 'settings errors never start ssh'
}

t_43_4() {
  cl_fixture
  local old new
  old=$(cl_map '.a' "$CL_STORE/current/a" '.b' "$CL_STORE/current/b" '.c' "$CL_STORE/current/c")
  new=$(cl_map '.a' "$CL_STORE/current/a" '.b' "$CL_STORE/current/b2" '.d' "$CL_STORE/current/d")
  cl_apply "$CL_CFG" "$old" "$new" 1
  assert_eq 0 "$CL_RC" "check mode succeeds ($CL_OUT)"
  assert_eq '.b,.c,.d' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'check mode returns only changed keys'
  assert_eq 0 "$(cl_ssh_count)" 'check mode makes no ssh call'
  [[ ! -e $CL_HOME/.a && ! -L $CL_HOME/.a ]] || fail 'check mode creates no link'
  new=$(cl_map '../bad' "$CL_STORE/current/x")
  cl_apply "$CL_CFG" '{}' "$new" 1
  cl_refuse 77 link_path 'check mode with an unsafe path'
  assert_eq 0 "$(cl_ssh_count)" 'a refused check makes no ssh call'
}

t_43_5() {
  cl_fixture
  local v="$CL_STORE/current/home/a"
  cl_apply "$CL_CFG" '{}' "$(cl_map '../escape' "$v")" 0
  cl_refuse 77 link_path 'a .. target'
  cl_apply "$CL_CFG" '{}' "$(cl_map '/abs' "$v")" 0
  cl_refuse 77 link_path 'an absolute target'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'a//b' "$v")" 0
  cl_refuse 77 link_path 'an empty target component'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'a/./b' "$v")" 0
  cl_refuse 77 link_path 'a dot target component'
  cl_apply "$CL_CFG" '{}' "$(cl_map $'bad\nname' "$v")" 0
  cl_refuse 77 link_path 'a control character target'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'a' "$v" 'a/b' "$v")" 0
  cl_refuse 77 link_path 'nested targets'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'x' '/etc/passwd')" 0
  cl_refuse 77 link_path 'a value outside the store'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'x' "$CL_STORE/current/../keys/x")" 0
  cl_refuse 77 link_path 'a value with ..'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'x' "$CL_STORE/other/x")" 0
  cl_refuse 77 link_path 'a value outside current or keys'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'x' "$CL_STORE/current")" 0
  cl_refuse 77 link_path 'a value without an entry path'
  cl_apply "$CL_CFG" "$(cl_map '../old' "$v")" '{}' 0
  cl_refuse 77 link_path 'an unsafe old target'
  cl_apply "$CL_CFG" '[]' '{}' 0
  cl_refuse 77 link_path 'a non-map link list'
  assert_eq 0 "$(cl_ssh_count)" 'hostile maps never start ssh'
}

t_43_6() {
  cl_fixture
  cl_apply "$CL_CFG" '{}' '{}' 0
  assert_eq 0 "$CL_RC" "empty apply succeeds ($CL_OUT)"
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'empty apply moves nothing'
  assert_eq 1 "$(cl_ssh_count)" 'empty apply still runs the receiver over ssh'
  local new last input
  new=$(cl_map '.k' "$CL_STORE/keys/token" '.c' "$CL_STORE/current/home/c")
  cl_apply "$CL_CFG" 'null' "$new" 0
  assert_eq 0 "$CL_RC" "null old links are accepted ($CL_OUT)"
  last=$(cl_last_ssh)
  input=$(printf '%s' "$last" | cl_jget input)
  assert_contains '"old":{}' "$input" 'null old links are sent as an empty map'
  assert_contains "\"$CL_STORE/keys/token\"" "$input" 'key store links are sent'
  cl_ssh_reply '{"format":1,"ok":true,"moved":[".k.before-underground"]}' 0
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 0 "$CL_RC" "backup moved names are accepted ($CL_OUT)"
  assert_eq '.k.before-underground' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'moved keeps backup names'
  cl_ssh_clear
}

t_43_7() {
  cl_fixture
  local new valid alt cfg
  new=$(cl_map '.x' "$CL_STORE/current/x")
  valid='127.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  cl_kh_write '127.0.0.1 ssh-rsa AAAA'
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'a known_hosts with another key type'
  cl_kh_write '* ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'a wildcard host entry'
  cl_kh_write '|1|abc|def ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'a hashed host entry'
  cl_kh_write '[127.0.0.1]:22 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'a host entry with a port'
  cl_kh_write "$valid"$'\n''localhost ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA'
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'a second host entry'
  cl_kh_write ''
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'an empty known_hosts'
  cl_kh_write "$valid" 666
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_host_key 'a writable known_hosts'
  chmod 444 "$CL_STORE_ROOT/lib/known_hosts"
  chmod 644 "$CL_STORE_ROOT/bin/ug-link"
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_command 'a non-executable receiver'
  chmod 555 "$CL_STORE_ROOT/bin/ug-link"
  chmod 775 "$CL_STORE_ROOT/lib"
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_root 'a writable lib folder'
  chmod 755 "$CL_STORE_ROOT/lib"
  chmod 775 "$CL_STORE_ROOT"
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 77 link_root 'a writable root folder'
  chmod 755 "$CL_STORE_ROOT"
  alt="$CL_T/altroot"
  ln -s "$CL_STORE_ROOT" "$alt"
  cfg=$(cl_cfg_json underground owner "$alt" "$CL_T/id_test.pub")
  cl_apply "$cfg" '{}' "$(cl_map '.x' "$alt/config/current/x")" 0
  cl_refuse 77 link_root 'a symlink root folder'
  assert_eq 0 "$(cl_ssh_count)" 'local refusals never start ssh'
}

t_43_8() {
  cl_fixture
  local new
  new=$(cl_map '.x' "$CL_STORE/current/x")
  cl_ssh_reply '' 255
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 69 link_ssh 'an ssh exit 255'
  assert_eq '' "$(printf '%s' "$CL_OUT" | grep -F "$CL_T" || true)" 'ssh failure output leaks no path'
  cl_ssh_reply 'not json' 0
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 69 link_reply 'a garbage success reply'
  cl_ssh_reply '{"format":1,"ok":true,"moved":["/etc/passwd"]}' 0
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 69 link_reply 'a moved path outside the requested maps'
  cl_ssh_reply '{"format":1,"ok":true,"moved":[".x"]}' 0
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 69 link_reply 'a plain link change in moved'
  cl_ssh_reply '{"format":1,"ok":true,"moved":[".x.before-underground",".x.before-underground"]}' 0
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 69 link_reply 'duplicate moved names'
  cl_ssh_reply '{"format":1,"ok":true,"moved":[".x.before-underground"],"extra":1}' 0
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 0 "$CL_RC" "added reply fields are accepted ($CL_OUT)"
  assert_eq '.x.before-underground' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'only backup names are kept'
  cl_ssh_reply '' 127
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 69 "$CL_RC" 'a missing remote command is unreachable'
  cl_ssh_clear
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 0 "$CL_RC" "the default reply works again ($CL_OUT)"
}

t_43_9() {
  cl_fixture
  local new pair reason rest code id
  new=$(cl_map '.x' "$CL_STORE/current/x")
  for pair in 'unsafe_path:77:link_path' 'unsafe_parent:77:link_parent' \
    'unsafe_store:77:link_store' 'identity:77:link_identity' \
    'bad_request:77:link_request' 'unsafe_conflict:77:link_conflict' \
    'wall:77:link_wall' 'io_error:1:link_failed'; do
    reason=${pair%%:*}
    rest=${pair#*:}
    code=${rest%%:*}
    id=${rest#*:}
    printf '{"format":1,"ok":false,"code":999,"reason":"%s","text":"SECRET /private/PATH","action":"evil"}' \
      "$reason" >"$CL_T/ssh.out"
    printf '255\n' >"$CL_T/ssh.rc"
    cl_apply "$CL_CFG" '{}' "$new" 0
    cl_refuse "$code" "$id" "receiver reason $reason"
    [[ $CL_OUT != *SECRET* && $CL_OUT != *private/PATH* && $CL_OUT != *evil* ]] ||
      fail "receiver text must not be trusted for $reason"
  done
  cl_ssh_reply '{"format":1,"ok":false,"code":77,"reason":"evil","text":"SECRET"}' 77
  cl_apply "$CL_CFG" '{}' "$new" 0
  cl_refuse 69 link_reply 'an unknown receiver reason'
  [[ $CL_OUT != *SECRET* ]] || fail 'unknown receiver text must not be echoed'
  cl_ssh_reply 'garbage' 77
  cl_apply "$CL_CFG" '{}' "$new" 0
  assert_eq 69 "$CL_RC" 'garbage error output is refused'
  cl_ssh_clear
}

t_43_10() {
  cl_fixture
  local req
  cl_send '{}' '{}'
  assert_eq 0 "$CL_RC" "receiver accepts empty maps ($CL_OUT)"
  assert_eq true "$(printf '%s' "$CL_OUT" | cl_jget ok)" 'empty receiver ok'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'empty receiver moves nothing'
  mkdir "$CL_OWNER_HOME"
  chmod 755 "$CL_OWNER_HOME"
  cl_send '{}' "$(cl_map '.x' "$CL_STORE/current/x")"
  cl_refuse_recv 77 wall 'a listable owner home'
  [[ ! -e $CL_HOME/.x && ! -L $CL_HOME/.x ]] || fail 'wall refusal must create no link'
  rmdir "$CL_OWNER_HOME"
  mkdir "$CL_LIVE_HOME"
  chmod 755 "$CL_LIVE_HOME"
  cl_send '{}' '{}'
  cl_refuse_recv 77 wall 'a listable existing live home'
  rmdir "$CL_LIVE_HOME"
  req=$(cl_req_vals underground underground "$CL_HOME" "$CL_STORE_ROOT" "$CL_STORE" '{}' '{}')
  cl_run_input "$req"
  cl_refuse_recv 77 bad_request 'owner equal to user'
  assert_eq '' "$(cat "$CL_T/recv.err")" 'receiver writes no stderr'
}

t_43_11() {
  cl_fixture
  local v1="$CL_STORE/current/home/app" v2="$CL_STORE/current/home/app2" \
    vk="$CL_STORE/keys/token" vn="$CL_STORE/current/home/nested/x" m1 m2
  m1=$(cl_map '.config/app' "$v1" '.nested/x' "$vn" '.key' "$vk")
  cl_send '{}' "$m1"
  assert_eq 0 "$CL_RC" "receiver creates links ($CL_OUT)"
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'created links are not reported as moved'
  assert_eq "$v1" "$(readlink "$CL_HOME/.config/app")" 'app link points into current'
  assert_eq "$vk" "$(readlink "$CL_HOME/.key")" 'key link points into keys'
  assert_eq 700 "$(cl_mode "$CL_HOME/.config")" 'missing parent folder is created private'
  assert_eq "$vn" "$(readlink "$CL_HOME/.nested/x")" 'nested parent folders are created'
  assert_eq mine "$(cat "$CL_HOME/keep.txt")" 'unrelated home files stay'
  cl_send "$m1" "$m1"
  assert_eq 0 "$CL_RC" 'same maps succeed'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'same links report no move'
  rm -f "$CL_HOME/.key"
  cl_send "$m1" "$m1"
  assert_eq 0 "$CL_RC" 'repairing a missing link succeeds'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'a repaired link is not reported as moved'
  assert_eq "$vk" "$(readlink "$CL_HOME/.key")" 'repaired link points to keys'
  m2=$(cl_map '.config/app' "$v2" '.nested/x' "$vn")
  cl_send "$m1" "$m2"
  assert_eq 0 "$CL_RC" 'retarget succeeds'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'retarget and removal are not reported as moved'
  assert_eq "$v2" "$(readlink "$CL_HOME/.config/app")" 'retargeted link points at the new value'
  [[ ! -e $CL_HOME/.key && ! -L $CL_HOME/.key ]] || fail 'removed link is unlinked'
  cl_send "$m1" "$m2"
  assert_eq 0 "$CL_RC" 'a repeated retarget succeeds'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'a retry with a stale old map reports no move'
  assert_eq "$v2" "$(readlink "$CL_HOME/.config/app")" 'a repeated retarget keeps the link'
  [[ ! -e $CL_HOME/.config/app.before-underground && ! -L $CL_HOME/.config/app.before-underground ]] ||
    fail 'an already correct link is not backed up'
}

t_43_12() {
  cl_fixture
  printf 'keep me\n' >"$CL_HOME/.file"
  mkdir "$CL_HOME/.emptydir"
  chmod 751 "$CL_HOME/.emptydir"
  mkdir "$CL_HOME/.full"
  printf 'x\n' >"$CL_HOME/.full/child"
  ln -s /tmp/elsewhere "$CL_HOME/.oldlink"
  local v="$CL_STORE/current/home/v" m
  m=$(cl_map '.file' "$v" '.oldlink' "$v" '.emptydir' "$v")
  cl_send '{}' "$m"
  assert_eq 0 "$CL_RC" "backup and empty folder replacement succeed ($CL_OUT)"
  assert_eq '.file.before-underground,.oldlink.before-underground' \
    "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'moved returns only genuine backup names'
  assert_eq "$v" "$(readlink "$CL_HOME/.file")" 'unmanaged file target is now a link'
  assert_eq 'keep me' "$(cat "$CL_HOME/.file.before-underground")" 'unmanaged file is kept once'
  assert_eq "$v" "$(readlink "$CL_HOME/.oldlink")" 'unmanaged symlink target is now a link'
  assert_eq /tmp/elsewhere "$(readlink "$CL_HOME/.oldlink.before-underground")" 'unmanaged symlink is moved aside as a symlink'
  assert_eq "$v" "$(readlink "$CL_HOME/.emptydir")" 'empty folder is replaced by a link'
  cl_send '{}' "$(cl_map '.full' "$v" '.other' "$v")"
  cl_refuse_recv 77 unsafe_conflict 'a non-empty folder'
  [[ ! -e $CL_HOME/.other && ! -L $CL_HOME/.other ]] || fail 'a refused request changes nothing'
  [[ -d $CL_HOME/.full && -f $CL_HOME/.full/child ]] || fail 'non-empty folder stays'
  printf 'other\n' >"$CL_HOME/.collide"
  printf 'old backup\n' >"$CL_HOME/.collide.before-underground"
  cl_send '{}' "$(cl_map '.collide' "$v")"
  cl_refuse_recv 77 unsafe_conflict 'an existing backup path'
  assert_eq other "$(cat "$CL_HOME/.collide")" 'colliding target stays untouched'
  cl_send '{}' "$(cl_map '.collide' "$v" '.collide.before-underground' "$v")"
  cl_refuse_recv 77 unsafe_path 'a backup name that is also a target'
  assert_eq other "$(cat "$CL_HOME/.collide")" 'target stays after backup name conflict'
}

t_43_13() {
  cl_fixture
  local req v="$CL_STORE/current/x"
  cl_run_input 'not json'
  cl_refuse_recv 77 bad_request 'malformed JSON'
  cl_run_input '{"format":1,"user":"underground","home":"'"$CL_HOME"'","root":"'"$CL_STORE_ROOT"'","store":"'"$CL_STORE"'","old":{},"new":{}}'
  cl_refuse_recv 77 bad_request 'a request without owner'
  req=$(cl_req_vals otheruser owner "$CL_HOME" "$CL_STORE_ROOT" "$CL_STORE" '{}' '{}')
  cl_run_input "$req"
  cl_refuse_recv 77 identity 'a wrong user'
  mkdir "$CL_HOME/otherhome"
  chmod 700 "$CL_HOME/otherhome"
  req=$(cl_req_vals underground owner "$CL_HOME/otherhome" "$CL_STORE_ROOT" "$CL_STORE" '{}' '{}')
  cl_run_input "$req"
  cl_refuse_recv 77 identity 'a wrong home'
  req=$(cl_req_vals underground root "$CL_HOME" "$CL_STORE_ROOT" "$CL_STORE" '{}' '{}')
  cl_run_input "$req"
  cl_refuse_recv 77 bad_request 'an invalid owner name'
  req=$(cl_req_vals underground owner "$CL_HOME" "$CL_T/otherroot" "$CL_STORE" '{}' '{}')
  cl_run_input "$req"
  cl_refuse_recv 77 bad_request 'a store not under root/config'
  req=$(cl_req "$(cl_map '.x' "$v")" '{}')
  cl_run_input "$req" unlocked
  cl_refuse_recv 77 unsafe_store 'a writable root folder'
  chmod 0555 "$CL_STORE_ROOT"
  chmod 0755 "$CL_STORE"
  cl_run_input "$(cl_req '{}' '{}')" unlocked
  cl_refuse_recv 77 unsafe_store 'a writable store folder'
  chmod 0755 "$CL_STORE_ROOT" "$CL_STORE"
  export CL_PROTECTED_UID=4242
  cl_send '{}' '{}'
  cl_refuse_recv 77 unsafe_store 'an own-owned protected root'
  unset CL_PROTECTED_UID
  mkdir "$CL_STORE/keys"
  chmod 0755 "$CL_STORE/keys"
  cl_send '{}' '{}'
  cl_refuse_recv 77 unsafe_store 'a writable keys folder'
  chmod 0555 "$CL_STORE/keys"
  cl_send '{}' '{}'
  assert_eq 0 "$CL_RC" "a protected keys folder is accepted ($CL_OUT)"
  chmod 0755 "$CL_STORE/keys"
  rmdir "$CL_STORE/keys"
  ln -s commit "$CL_STORE/current"
  mkdir "$CL_STORE/commit"
  cl_send '{}' '{}'
  assert_eq 0 "$CL_RC" "a relative current symlink is accepted ($CL_OUT)"
  rm -f "$CL_STORE/current"
  ln -s ../outside "$CL_STORE/current"
  cl_send '{}' '{}'
  cl_refuse_recv 77 unsafe_store 'a current symlink escaping the store'
  rm -f "$CL_STORE/current"
}

t_43_14() {
  cl_fixture
  local v="$CL_STORE/current/home/x" long outside
  cl_send '{}' "$(cl_map '../x' "$v")"
  cl_refuse_recv 77 unsafe_path 'a .. target in the receiver'
  cl_send '{}' "$(cl_map 'x' '/etc/passwd')"
  cl_refuse_recv 77 unsafe_path 'a value outside the store in the receiver'
  cl_send '{}' "$(cl_map 'x' "$CL_STORE/current/../keys/x")"
  cl_refuse_recv 77 unsafe_path 'a value with .. in the receiver'
  cl_send '{}' "$(cl_map 'a' "$v" 'a/b' "$v")"
  cl_refuse_recv 77 unsafe_path 'nested targets in the receiver'
  cl_send "$(cl_map '../old' "$v")" '{}'
  cl_refuse_recv 77 unsafe_path 'an unsafe old target in the receiver'
  [[ ! -e $CL_HOME/x && ! -L $CL_HOME/x ]] || fail 'hostile requests create no link'
  outside=$CL_T/outside
  mkdir "$outside"
  ln -s "$outside" "$CL_HOME/.bad"
  cl_send '{}' "$(cl_map '.bad/x' "$v")"
  cl_refuse_recv 77 unsafe_parent 'a symlink parent'
  [[ ! -e $outside/x && ! -L $outside/x ]] || fail 'a symlink parent is never followed'
  rm -f "$CL_HOME/.bad"
  printf 'not a folder\n' >"$CL_HOME/.notdir"
  cl_send '{}' "$(cl_map '.notdir/x' "$v")"
  cl_refuse_recv 77 unsafe_parent 'a file parent'
  mkdir "$CL_HOME/.pub"
  chmod 775 "$CL_HOME/.pub"
  cl_send '{}' "$(cl_map '.pub/x' "$v")"
  cl_refuse_recv 77 unsafe_parent 'a group-writable parent'
  chmod 755 "$CL_HOME/.pub"
  ln -s "$outside" "$CL_HOME/.oldbad"
  cl_send "$(cl_map '.oldbad/x' "$v")" '{}'
  cl_refuse_recv 77 unsafe_parent 'a symlink parent on an old target'
  rm -f "$CL_HOME/.oldbad"
  printf 'keep\n' >"$CL_HOME/.oldfile"
  cl_send "$(cl_map '.oldfile' "$v")" '{}'
  assert_eq 0 "$CL_RC" 'an old target replaced by an unmanaged file is skipped'
  assert_eq '' "$(printf '%s' "$CL_OUT" | cl_jget moved)" 'a skipped old target is not reported'
  assert_eq keep "$(cat "$CL_HOME/.oldfile")" 'unmanaged file at an old target stays'
  long=$(/usr/bin/ruby -e 'print "a" * 240')
  printf 'long\n' >"$CL_HOME/$long"
  cl_send '{}' "$(cl_map "$long" "$v")"
  cl_refuse_recv 77 unsafe_path 'a backup name that is too long'
  [[ $CL_OUT != *"$CL_T"* ]] || fail 'receiver errors must not include private paths'
  assert_eq '' "$(cat "$CL_T/recv.err")" 'receiver errors write no stderr'
}

t_43_15() {
  cl_fixture
  local v1="$CL_STORE/current/home/a" v2="$CL_STORE/current/home/b" vx="$CL_STORE/current/home/x"
  cl_send '{}' "$(cl_map '.a' "$v1")"
  assert_eq 0 "$CL_RC" 'initial link is created'
  mkdir "$CL_HOME/.ro"
  chmod 555 "$CL_HOME/.ro"
  cl_send "$(cl_map '.a' "$v1")" "$(cl_map '.a' "$v2" '.ro/x' "$vx" '.new/deep/y' "$vx")"
  cl_refuse_recv 1 io_error 'an IO failure'
  assert_eq "$v1" "$(readlink "$CL_HOME/.a")" 'replaced link is restored after rollback'
  [[ ! -e $CL_HOME/.ro/x && ! -L $CL_HOME/.ro/x ]] || fail 'failed placement is not left behind'
  [[ ! -e $CL_HOME/.new && ! -L $CL_HOME/.new ]] || fail 'created parent folders are removed on rollback'
  [[ ! -e $CL_HOME/.ro.before-underground ]] || fail 'rollback leaves no backup'
  chmod 755 "$CL_HOME/.ro"
}

t_43_19() {
  cl_fixture
  local vx="$CL_STORE/current/home/x" stub=$CL_T/undo_fail.rb
  printf '%s\n' "require '$UG_REPO_ROOT/core/lib/links'" \
    'module CLUndoFail; def undo_op(op); raise Errno::EBUSY if op[0] == :mkdir; super; end; end' \
    'UG::Links::Receiver.prepend(CLUndoFail)' >"$stub"
  mkdir "$CL_HOME/.ro"
  chmod 555 "$CL_HOME/.ro"
  printf '%s' "$(cl_req '{}' "$(cl_map '.ro/x' "$vx" '.new/deep/y' "$vx")")" >"$CL_T/req.json"
  chmod 0555 "$CL_STORE_ROOT" "$CL_STORE"
  CL_OUT=$(/usr/bin/ruby -r "$CL_T/etc_stub.rb" -r "$stub" "$UG_REPO_ROOT/core/bin/ug-link" \
    <"$CL_T/req.json" 2>"$CL_T/recv.err") && CL_RC=0 || CL_RC=$?
  chmod 0755 "$CL_STORE_ROOT" "$CL_STORE"
  cl_refuse_recv 77 unsafe_conflict 'an IO failure whose undo also fails'
  [[ -d $CL_HOME/.new/deep ]] || fail 'the stub left the created folder in place'
  chmod 755 "$CL_HOME/.ro"
}

t_43_16() {
  cl_fixture
  local new start end
  new=$(cl_map '.x' "$CL_STORE/current/x")
  printf '#!/bin/sh\nsleep 7\n' >"$CL_B/ssh"
  chmod 755 "$CL_B/ssh"
  start=$(date +%s)
  cl_apply "$CL_CFG" '{}' "$new" 0
  end=$(date +%s)
  cl_refuse 124 link_timeout 'a hanging ssh'
  (( end - start >= 4 && end - start <= 7 )) || fail "timeout should be about 5s, took $((end - start))s"
}

t_43_17() {
  cl_fixture
  local v="$CL_STORE/current/home/x"
  cl_apply "$CL_CFG" '{}' "$(cl_map '.GIT/config' "$v")" 0
  cl_refuse 77 link_path 'a .GIT target'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'dir/.UG-hooks/x' "$v")" 0
  cl_refuse 77 link_path 'a .ug- target in any case'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'Dir/File' "$v" 'dir/File' "$v")" 0
  cl_refuse 77 link_path 'two targets that differ only by case'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'Dir' "$v" 'dir/sub' "$v")" 0
  cl_refuse 77 link_path 'targets that overlap after folding case'
  cl_apply "$CL_CFG" '{}' "$(cl_map 'x' "$CL_STORE/current/.GIT/config")" 0
  cl_refuse 77 link_path 'a value with a .GIT segment'
  cl_send '{}' "$(cl_map 'A' "$v" 'a/b' "$v")"
  cl_refuse_recv 77 unsafe_path 'folded overlap in the receiver'
  assert_eq 0 "$(cl_ssh_count)" 'folded path refusals never start ssh'
}

t_43_18() {
  /usr/bin/ruby -rtmpdir -r "$UG_REPO_ROOT/core/lib/files.rb" -e '
    Dir.mktmpdir do |dir|
      current, tmp = %w[current staging].map { |name| File.join(dir, name) }
      File.symlink("old", current)
      begin
        UG::Files.publish_link(current, "candidate", tmp) do |staged|
          abort "published before validation" unless File.readlink(current) == "old" && File.readlink(staged) == "candidate"
          raise Errno::EACCES
        end
        abort "accepted failed validation"
      rescue Errno::EACCES
        abort "left a staging link" if File.symlink?(tmp)
        abort "lost previous selection" unless File.readlink(current) == "old"
      end
      File.symlink("foreign", tmp)
      begin
        UG::Files.publish_link(current, "candidate", tmp)
        abort "overwrote another operation"
      rescue Errno::EEXIST
        abort "removed another link" unless File.readlink(tmp) == "foreign"
        abort "changed current on collision" unless File.readlink(current) == "old"
      end
      File.unlink(tmp)
      UG::Files.publish_link(current, "candidate", tmp)
      abort "failed to publish" unless File.readlink(current) == "candidate" && !File.symlink?(tmp)
    end
  ' || fail 'atomic link replacement must clean only its own failed staging link'
}

t_43_20() {
  cl_short_dir
  local d=$CL_SHORT out
  cl_agent_socket "$d/launchd.good"
  cl_agent_socket "$d/launchd.open" && chmod 755 "$d/launchd.open"
  mkdir -p "$d/launchd.file" && chmod 700 "$d/launchd.file" && : >"$d/launchd.file/Listeners"
  mkdir -p "$d/launchd.link" && chmod 700 "$d/launchd.link" && ln -s "$d/launchd.good/Listeners" "$d/launchd.link/Listeners"
  out=$(env -u SSH_AUTH_SOCK /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rlinks -e '
    l = UG::Links; d = ARGV[0]
    puts l.agent_socket(Process.uid, "#{d}/launchd.*/Listeners")
    puts %w[good open file link].map { |n| l.own_socket?("#{d}/launchd.#{n}/Listeners", Process.uid) }.join(" ")
    puts l.own_socket?("#{d}/launchd.good/Listeners", Process.uid + 1)
    puts l.agent_socket(Process.uid, "#{d}/none.*/Listeners").inspect
    ENV["SSH_AUTH_SOCK"] = "#{d}/launchd.open/Listeners"
    puts l.agent_socket(Process.uid, "#{d}/launchd.good/Listeners")' "$d") || fail "the lookup crashed: $out"
  assert_eq "$d/launchd.good/Listeners
true false false false
false
nil
$d/launchd.good/Listeners" "$out" 'only a socket of this account in a private folder is the key agent'
}
