# The suite can run as the default agent. Never install a test account over its owner.
ca_test_name() {
  if [[ $1 == underground-test ]]; then printf 'underground-alt\n'; else printf 'underground-test\n'; fi
}

ca_fixture() {
  ug_mktemp_dir
  CA_T=$UG_TMPDIR
  CA_FS=$CA_T/fs
  CA_ST=$CA_T/state
  CA_B=$CA_T/stubs
  CA_ROOT=$CA_T/root
  CA_TMP=$CA_T/tmp
  CA_USER=$(id -un)
  CA_GROUP=$(id -gn)
  CA_NAME=$(ca_test_name "$CA_USER")
  export CA_USER CA_NAME
  CA_HOME=/Users/$CA_USER
  CA_KEY=$CA_T/id_test.pub
  CA_CONFIG=$CA_T/host.yml
  printf 'private test key\n' >"$CA_T/id_test"
  export CA_STATE=$CA_ST
  export CA_FS=$CA_FS
  export TMPDIR=$CA_TMP
  mkdir -p "$CA_TMP" "$CA_ST" "$CA_B" "$CA_ROOT" \
    "$CA_FS/Users/$CA_USER/.ssh" "$CA_FS/Users/ugagent/.ssh" \
    "$CA_FS$CA_HOME/.local/share/underground/logs" \
    "$CA_FS$CA_HOME/.local/share/underground/status" \
    "$CA_FS$CA_HOME/.local/share/underground/services/host/bin" \
    "$CA_FS$CA_HOME/Library/LaunchAgents" "$CA_FS$CA_HOME/.local/bin" \
    "$CA_FS/Library/Underground/code/bin" "$CA_FS/Library/LaunchDaemons" \
    "$CA_FS/Library/LaunchAgents" "$CA_FS/etc/sudoers.d" \
    "$CA_FS/etc/ssh/sshd_config.d" "$CA_FS/etc/ssh/ssh_config.d" "$CA_FS/opt" || fail 'cannot make fixture folders'
  chmod 700 "$CA_FS/Users/$CA_USER" "$CA_FS/Users/ugagent"
  chmod 755 "$CA_FS/Users" "$CA_FS$CA_HOME/.local" "$CA_FS$CA_HOME/.local/share" \
    "$CA_FS/Library" "$CA_FS/Library/Underground" "$CA_FS/Library/Underground/code" \
    "$CA_FS/Library/Underground/code/bin" "$CA_FS/Library/LaunchDaemons" "$CA_FS/Library/LaunchAgents" \
    "$CA_FS/etc" "$CA_FS/etc/sudoers.d" "$CA_FS/etc/ssh" "$CA_FS/etc/ssh/sshd_config.d" \
    "$CA_FS/etc/ssh/ssh_config.d" "$CA_FS/opt" "$CA_FS/Users" || fail 'cannot set fixture modes'
  CA_KEY_LINE='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example'
  printf '%s\n' "$CA_KEY_LINE" >"$CA_KEY" || fail 'cannot write the test key'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG" || fail 'cannot write host.yml'
  printf 'name\t%s\nowner\t%s\nowner_home\t%s\nfolder\t/opt/underground\nkey_file\t%s\n' \
    "$CA_NAME" "$CA_USER" "$CA_HOME" "$CA_KEY" >"$CA_ROOT/values" || fail 'cannot write root values'
  printf '%s\n' "$CA_KEY_LINE" >"$CA_ROOT/keys" || fail 'cannot write root keys'
  mkdir -p "$CA_FS/private/var/run" || fail 'cannot make the lock folder'
  printf 'Include /etc/ssh/sshd_config.d/*\n' >"$CA_FS/etc/ssh/sshd_config"
  printf 'live ssh\n' >"$CA_FS/etc/ssh/sshd_config.d/000-pqc.conf"
  printf 'Match User ugagent\n    AuthorizedKeysFile /Library/Underground/code/authorized_keys/ugagent\nMatch all\n' \
    >"$CA_FS/etc/ssh/sshd_config.d/020-underground-agent-keys.conf"
  printf 'live ssh config\n' >"$CA_FS/etc/ssh/ssh_config.d/000-pqc.conf"
  printf 'live sudo\n' >"$CA_FS/etc/sudoers.d/underground"
  printf 'plist\n' >"$CA_FS/Library/LaunchDaemons/com.underground.agent-pf.plist"
  printf '<plist><dict><key>KeepAlive</key><true/></dict></plist>\n' >"$CA_FS$CA_HOME/Library/LaunchAgents/com.underground.agent-dream.plist"
  printf 'code\n' >"$CA_FS/Library/Underground/code/bin/ug-sync"
  printf 'sync\n' >"$CA_FS$CA_HOME/.local/share/underground/services/host/bin/ug-sync"
  printf 'secret\n' >"$CA_FS$CA_HOME/.local/share/underground/password"
  printf 'key\n' >"$CA_FS$CA_HOME/.local/share/underground/engine-key"
  printf 'normal\n' >"$CA_FS$CA_HOME/.local/share/underground/notes.txt"
  printf 'log\n' >"$CA_FS$CA_HOME/.local/share/underground/logs/a.log"
  printf 'state\n' >"$CA_FS$CA_HOME/.local/share/underground/status/state.json"
  printf 'db\n' >"$CA_FS$CA_HOME/.local/share/underground/state.db"
  ca_write_dscl
  ca_write_pf
  printf '123\t0\tcom.underground.agent-pf\n' >"$CA_ST/launchctl"
  : >"$CA_ST/launchctl.log"
  : >"$CA_ST/dscl.log"
  : >"$CA_ST/pfctl.log"
  : >"$CA_ST/sudo.log"
  : >"$CA_ST/sshd.log"
  : >"$CA_ST/chown.log"
  ca_write_stubs
  ca_source
}

ca_write_dscl() {
  local extra='' members='"ugagent"' member_guids='"GUID-ugagent"'
  if [[ $CA_USER != ugagent ]]; then
    extra=",\"ugagent\":{\"UniqueID\":\"502\",\"NFSHomeDirectory\":\"/Users/ugagent\",\"PrimaryGroupID\":\"20\",\"UserShell\":\"/bin/zsh\",\"Password\":\"*\",\"IsHidden\":\"1\",\"GeneratedUID\":\"GUID-ugagent\"}"
    members+=",\"$CA_USER\""
    member_guids+=",\"GUID-$CA_USER\""
  fi
  printf '{"users":{"%s":{"UniqueID":"502","NFSHomeDirectory":"%s","PrimaryGroupID":"20","UserShell":"/bin/zsh","Password":"*","IsHidden":"1","GeneratedUID":"GUID-%s"}%s},"groups":{"admin":{"members":["root","%s","kutluk"]},"com.apple.access_ssh":{"members":[%s],"NestedGroups":["NESTED-UUID"],"GroupMembers":[%s]}}}\n' \
    "$CA_USER" "$CA_HOME" "$CA_USER" "$extra" "$CA_USER" "$members" "$member_guids" >"$CA_ST/dscl.json" || fail 'cannot seed dscl'
}

ca_write_pf() {
  printf '%s\n' '{"enabled":true,"anchors":{"com.apple/underground":["pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port = 22","block return in quick proto tcp from any to any port = 22","block return in quick proto tcp from any to any port = 8377"]}}' >"$CA_ST/pf.json" || fail 'cannot seed pf'
}

ca_write_stubs() {
  cat >"$CA_B/dscl" <<'RUBY'
#!/usr/bin/ruby --disable-gems
require 'json'
st=ENV['CA_STATE']
db=JSON.parse(File.read("#{st}/dscl.json"))
File.open("#{st}/dscl.log","a"){|f| f.puts ARGV.join(" ")}
plist = ARGV.first == '-plist'
a = ARGV.dup
a.shift if plist
case a[1]
when '-readall'
  exit 1 unless plist && a[2] == '/Groups'
  attrs = a[3..-1] || []
  xe = lambda { |s| s.to_s.gsub('&','&amp;').gsub('<','&lt;').gsub('>','&gt;') }
  recs = db['groups'].map do |name,g|
    d = {}
    attrs.each do |attr|
      vals = case attr
        when 'RecordName' then [name]
        when 'GroupMembership' then g['members'] || []
        when 'GroupMembers' then g['GroupMembers'] || []
        when 'NestedGroups' then g['NestedGroups'] || []
        when 'GeneratedUID' then g['GeneratedUID'] ? [g['GeneratedUID']] : []
        else []
      end
      vals = [vals] if vals.is_a?(String)
      next if vals.empty?
      d["dsAttrTypeStandard:#{attr}"] = vals
    end
    d
  end
  puts '<?xml version="1.0" encoding="UTF-8"?>'
  puts '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  puts '<plist version="1.0"><array>'
  recs.each do |d|
    puts '<dict>'
    d.each do |k,vals|
      puts "<key>#{xe.call(k)}</key><array>"
      vals.each { |v| puts "<string>#{xe.call(v)}</string>" }
      puts '</array>'
    end
    puts '</dict>'
  end
  puts '</array></plist>'
  exit 0
when '-read'
  path=a[2]; attr=a[3]
  if path =~ %r{\A/Users/(.+)\z}
    u=db['users'][$1] or exit 1
    if attr
      v=u[attr]; if v.nil? then puts "No such key: #{attr}"; exit 0 end
      puts "#{'dsAttrTypeNative:' if attr=='IsHidden'}#{attr}: #{v}"
    else
      u.each{|k,v| puts "#{k}: #{v}"}
    end
  elsif path =~ %r{\A/Groups/(.+)\z}
    g=db['groups'][$1] or exit 1
    if attr
      if File.exist?("#{st}/dscl_fail_read") && File.read("#{st}/dscl_fail_read").strip == attr
        File.delete("#{st}/dscl_fail_read")
        exit 1
      end
      if File.exist?("#{st}/dscl_malformed_read") && File.read("#{st}/dscl_malformed_read").strip == attr
        File.delete("#{st}/dscl_malformed_read")
        puts 'unexpected dscl answer'
        exit 0
      end
    end
    if attr == 'GroupMembership' || attr.nil?
      puts "GroupMembership: #{g['members'].join(' ')}"
    elsif attr
      v=g[attr]; if v.nil? then warn "No such key: #{attr}"; exit 0 end
      puts "#{attr}: #{v.is_a?(Array) ? v.join(' ') : v}"
    else exit 1
    end
  else exit 1
  end
when '-list'
  if a[2]=='/Users' && a[3]=='UniqueID'
    hide = File.exist?("#{st}/dscl_list_hide") ? File.read("#{st}/dscl_list_hide").split : []
    db['users'].each{|n,u| next if hide.include?(n); puts "#{n} #{u['UniqueID']}"}
  elsif a[2]=='/Users' && a[3].nil?
    db['users'].each_key{|n| puts n}
  elsif a[2]=='/Users' && a[3]=='NFSHomeDirectory'
    db['users'].each{|n,u| puts "#{n} #{u['NFSHomeDirectory']}"}
  elsif a[2]=='/Groups' && a[3].nil?
    db['groups'].each_key{|n| puts n}
  elsif a[2]=='/Groups' && a[3]=='PrimaryGroupID'
    db['groups'].each{|n,g| puts "#{n} #{g['PrimaryGroupID']}" if g['PrimaryGroupID']}
  elsif a[2]=='/Groups' && a[3]=='GroupMembership'
    db['groups'].each{|n,g| puts ([n] + (g['members']||[])).join(' ')}
  else exit 1
  end
when '-create'
  exit 1 if File.exist?("#{st}/dscl_fail_create")
  path=a[2]
  if path =~ %r{\A/Users/(.+)\z}
    name=$1
    if a[3].nil?
      db['users'][name]={'GeneratedUID'=>"GUID-#{name}"}
    else
      if File.exist?("#{st}/dscl_fail_attr") && File.read("#{st}/dscl_fail_attr").strip==a[3] then exit 1 end
      if a[3]=='GeneratedUID'
        warn '<dscl_cmd> DS Error: -14120 (eDSPermissionError)'
        exit 40
      end
      db['users'][name][a[3]]=a[4]
    end
  elsif path =~ %r{\A/Groups/(.+)\z}
    name=$1
    exit 1 if File.exist?("#{st}/dscl_fail_group_restore")
    if a[3].nil?
      db['groups'][name] ||= {'members'=>[], 'GroupMembers'=>[], 'GeneratedUID'=>"GUID-#{name}"}
    else
      g=db['groups'][name] or exit 1
      v=a[4..-1].join(' ')
      if a[3]=='GroupMembership'; g['members']=v.split(' ')
      elsif a[3]=='GroupMembers' || a[3]=='NestedGroups'; g[a[3]]=v.split(' ')
      else; g[a[3]]=v
      end
    end
  else exit 1
  end
when '-delete'
  if a[2] =~ %r{\A/Users/(.+)\z}
    exit 1 unless db['users'].key?($1)
    db['users'].delete($1)
  elsif a[2] =~ %r{\A/Groups/(.+)\z}
    g=db['groups'][$1] or exit 1
    if a[3]=='GroupMembership'; g['members']=[]
    elsif a[3]; g.delete(a[3])
    else db['groups'].delete($1)
    end
  else exit 1
  end
else exit 1
end
File.write("#{st}/dscl.json", JSON.generate(db))
RUBY
  cat >"$CA_B/dseditgroup" <<'RUBY'
#!/usr/bin/ruby --disable-gems
require 'json'
st=ENV['CA_STATE']
db=JSON.parse(File.read("#{st}/dscl.json"))
File.open("#{st}/dscl.log","a"){|f| f.puts 'dseditgroup '+ARGV.join(' ')}
a=ARGV
if a[0]=='-o' && a[1]=='checkmember' && a[2]=='-m'
  g=db['groups'][a[4]]
  exit 1 unless g
  exit(g['members'].include?(a[3]) ? 0 : 67)
elsif a[0]=='-o' && a[1]=='edit'
  exit 1 if File.exist?("#{st}/dseditgroup_fail_edit")
  g=db['groups'][a[6]] or exit 1
  u=db['users'][a[3]]
  guid=u && u['GeneratedUID']
  g['GroupMembers'] ||= []
  if a[2]=='-a'
    g['members'] << a[3] unless g['members'].include?(a[3])
    g['GroupMembers'] << guid if guid && !g['GroupMembers'].include?(guid)
  elsif a[2]=='-d'
    g['members'].delete(a[3])
    g['GroupMembers'].delete(guid) if guid
  else exit 1
  end
  if File.exist?("#{st}/dseditgroup_corrupt_group")
    g['NestedGroups']=(g['NestedGroups']||[])+['BAD-NESTED']
  end
  if File.exist?("#{st}/dseditgroup_drop_live")
    g['members'].delete('ugagent'); g['GroupMembers'].delete('GUID-ugagent')
  end
  File.write("#{st}/dscl.json", JSON.generate(db))
  exit 0
end
exit 1
RUBY
  cat >"$CA_B/sshd" <<'RUBY'
#!/usr/bin/ruby --disable-gems
st=ENV['CA_STATE']; fs=ENV['CA_FS']
File.open("#{st}/sshd.log","a"){|f| f.puts ARGV.join(" ")}
def expand(cfg)
  fs=ENV['CA_FS']
  raw=File.read(cfg) rescue (exit 255)
  text=''
  raw.each_line do |l|
    if l =~ /\AInclude\s+(\S+)\*/
      path=$1
      path = fs + path if !fs.to_s.empty? && path.start_with?('/etc/')
      Dir.glob(path+'*').sort.each{|f| text << File.read(f)}
    else
      text << l
    end
  end
  text
end
args=ARGV
if args[0]=='-t'
  cfg=args[args.index('-f')+1]
  text=expand(cfg)
  if File.exist?("#{st}/sshd_bad_config") && text.include?('Match User') then warn 'bad config'; exit 255 end
  if File.exist?("#{st}/sshd_after_fail") && cfg.start_with?("#{fs}/etc/ssh/sshd_config") && File.exist?("#{fs}/etc/ssh/sshd_config.d/021-opt-underground.conf") then warn 'bad after'; exit 255 end
  exit 0
elsif args[0]=='-T'
  cfg=args[args.index('-f')+1]
  user=''
  args.each{|x| user=$1 if x =~ /\Auser=([^,]+)/ }
  text=expand(cfg)
  akey="/Users/#{user}/.ssh/authorized_keys"
  cur=nil
  text.each_line do |l|
    if l =~ /\AMatch User (.+)/ then cur=$1.strip; next end
    if l =~ /\AMatch all/ then cur=nil; next end
    if cur==user && l =~ /AuthorizedKeysFile\s+(\S+)/ then akey=$1 end
  end
  puts "authorizedkeysfile #{akey}"
  puts "passwordauthentication no"
  puts "permitrootlogin no"
  if File.exist?("#{st}/sshd_extra_user") && File.read("#{st}/sshd_extra_user").strip==user && cfg.start_with?("#{fs}/etc/ssh/sshd_config") && File.exist?("#{fs}/etc/ssh/sshd_config.d/021-opt-underground.conf") then puts "kexalgorithms changed" end
  exit 0
end
exit 1
RUBY
  cat >"$CA_B/pfctl" <<'RUBY'
#!/usr/bin/ruby --disable-gems
require 'json'
st=ENV['CA_STATE']
db=JSON.parse(File.read("#{st}/pf.json"))
File.open("#{st}/pfctl.log","a"){|f| f.puts ARGV.join(" ")}
a=ARGV
if a[0]=='-s' && a[1]=='info'
  exit 1 if File.exist?("#{st}/pf_status_fail")
  if File.exist?("#{st}/pf_status_unknown") then puts 'Status: Unknown'
  elsif File.exist?("#{st}/pf_off") then puts 'Status: Disabled'
  else puts 'Status: Enabled' end
  exit 0
elsif a==['-s','Anchors']
  puts '  com.apple'; exit 0
elsif a==['-v','-s','Anchors']
  exit 1 if File.exist?("#{st}/pf_list_fail")
  (['com.apple','com.apple/200.AirDrop','com.apple/250.ApplicationFirewall'] | db['anchors'].keys).each{|k| puts "  #{k}"}; exit 0
elsif a[0]=='-q' && a[1]=='-a' && a[3]=='-f'
  exit 1 if File.exist?("#{st}/pf_load_fail")
  lines=File.read(a[4]).lines.map(&:chomp).reject(&:empty?)
  lines.pop if File.exist?("#{st}/pf_verify_fail")
  lines=lines.map{|l| l=l.sub(/port (\d+)/,'port = \1'); next l unless l.start_with?('pass'); l.include?('proto udp') ? "#{l} keep state" : "#{l} flags S/SA keep state"}
  if lines.empty? then db['anchors'].delete(a[2]) else db['anchors'][a[2]]=lines end
  File.write("#{st}/pf.json", JSON.generate(db)); exit 0
elsif a[0]=='-a' && a[2]=='-sr'
  exit 1 if a[1]=='com.apple/opt-underground' && File.exist?("#{st}/pf_rules_read_fail")
  exit 1 unless db['anchors'].key?(a[1])
  db['anchors'][a[1]].each{|l| puts l}; exit 0
end
exit 1
RUBY
  cat >"$CA_B/sudo" <<'RUBY'
#!/usr/bin/ruby --disable-gems
st=ENV['CA_STATE']; fs=ENV['CA_FS']
File.open("#{st}/sudo.log","a"){|f| f.puts ARGV.join(" ")}
a=ARGV
if a[0]=='-n' && a[1]=='-u' && a[3]=='-H'
  user=a[2]; cmd=a[4..-1]
  if cmd[0]=='/usr/bin/env'
    cmd=cmd.drop_while{|x| x.include?('=') || x=='/usr/bin/env'}
  end
  if cmd==['/usr/bin/true']
    exit(File.exist?("#{st}/sudo_fail") ? 1 : 0)
  elsif cmd[0]=='/bin/ls'
    target=cmd[cmd.index('--')+1] rescue ''
    allow=File.exist?("#{st}/wall_allow") ? File.read("#{st}/wall_allow").lines.map(&:strip) : []
    exit(allow.include?("#{user}\t#{target}") ? 0 : 1)
  elsif cmd[0]=='/usr/bin/ssh-keygen'
    if File.exist?("#{st}/ssh_key_pass")
      warn 'Load key: incorrect passphrase supplied to decrypt private key'
      exit 255
    elsif File.exist?("#{st}/ssh_key_fail")
      warn 'invalid key'
      exit 1
    end
    puts 'ssh-ed25519 AAAA'
    exit 0
  elsif cmd[0]=='/usr/bin/ssh'
    batch=cmd.include?('BatchMode=yes')
    if batch && File.exist?("#{st}/sleep_proof")
      File.write("#{st}/proof_started","1") rescue nil
      sleep 2
    end
    keypass=File.exist?("#{st}/ssh_key_pass")
    mode=File.exist?("#{st}/ssh_login") ? File.read("#{st}/ssh_login").strip : 'ok'
    if mode=='fail' || (batch && keypass)
      warn 'Permission denied (publickey)'
      exit 255
    end
    if mode=='pass' && !batch
      if File.exist?("#{st}/ssh_tty_fail")
        warn 'Permission denied (publickey)'
        exit 255
      end
      exit 0
    end
    if File.exist?("#{st}/mutate_live")
      File.open("#{fs}/Library/LaunchDaemons/com.underground.agent-pf.plist","a"){|f| f.puts 'changed'}
    end
    exit 0
  else exit 1
  end
end
exit 1
RUBY
  cat >"$CA_B/chown" <<'RUBY'
#!/usr/bin/ruby --disable-gems
require 'json'
st=ENV['CA_STATE']
File.open("#{st}/chown.log","a"){|f| f.puts ARGV.join(" ")}
if File.exist?("#{st}/pf_late_off")
  m=File.read("#{st}/pf_late_off").strip
  File.write("#{st}/pf_off", '') if !m.empty? && ARGV.join(' ').include?(m)
end
if File.exist?("#{st}/pf_late_drop")
  m=File.read("#{st}/pf_late_drop").strip
  if !m.empty? && ARGV.join(' ').include?(m)
    pf=JSON.parse(File.read("#{st}/pf.json"))
    rules=(pf['anchors']||{})['com.apple/opt-underground']
    rules.pop if rules.is_a?(Array)
    File.write("#{st}/pf.json", JSON.generate(pf))
  end
end
if File.exist?("#{st}/chown_fail_match")
  m=File.read("#{st}/chown_fail_match").strip
  exit 1 if !m.empty? && ARGV.join(' ').include?(m)
end
exit 0
RUBY
  printf '#!/bin/sh\nexit 0\n' >"$CA_B/dscacheutil"
  printf '#!/bin/sh\nexit 0\n' >"$CA_B/dsmemberutil"
  cat >"$CA_B/id" <<'RUBY'
#!/usr/bin/ruby --disable-gems
require 'json'
name=ENV.fetch('CA_NAME')
exec '/usr/bin/id', *ARGV unless ARGV.length == 2 && ARGV[0] == '-u' && [name, '_ugstage'].include?(ARGV[1])
st=ENV['CA_STATE']
u=JSON.parse(File.read("#{st}/dscl.json"))['users'][ARGV[1]]
exit 1 if u.nil? || u['UniqueID'].nil? || File.exist?("#{st}/id_late")
puts u['UniqueID']
RUBY
  cat >"$CA_B/launchctl" <<'SH'
#!/bin/sh
st=$CA_STATE
printf '%s\n' "$*" >>"$st/launchctl.log"
print_open=0
close_print() { [ "$print_open" = 0 ] || printf '}\n'; }
trap 'close_print' 0
case "$1" in
  list) cat "$st/launchctl" ;;
  print)
    case "$2" in
      gui/*/*) [ ! -e "$st/launchctl_gui_fail" ] || exit 1; [ "${2##*/}" = com.underground.agent-dream ] && { printf 'state = running\n\tpid = %s\n' "$(cat "$st/launchctl_gui_pid" 2>/dev/null || printf 456)"; exit 0; }; exit 1 ;;
      gui/*) [ ! -e "$st/launchctl_gui_fail" ] || exit 1; exit 0 ;;
      system/underground.firewall)
        [ -e "$st/firewall_loaded" ] || exit 1
        printf 'system/underground.firewall = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
        print_open=1
        if [ -e "$st/firewall_running" ]; then printf 'state = running\n'; else printf 'state = waiting\n'; fi
        if [ -e "$st/firewall_loaded_mismatch" ]; then
          printf 'path = /tmp/underground.firewall.plist\n'
          printf 'program = /tmp/other-loader\n'
          printf 'arguments = {\n'
          printf '/tmp/other-loader\n'
          printf -- '--root\n'
          printf '/tmp\n'
          printf '}\n'
        else
          printf 'path = /Library/LaunchDaemons/underground.firewall.plist\n'
          printf 'program = /opt/underground/pf-load\n'
          printf 'arguments = {\n'
          printf '/opt/underground/pf-load\n'
          printf -- '--root\n'
          printf '/opt/underground\n'
          printf '}\n'
        fi
        printf 'runs = %s\n' "$(cat "$st/firewall_runs" 2>/dev/null || printf 0)"
        printf 'last exit code = %s\n' "$(cat "$st/firewall_exit" 2>/dev/null || printf 0)"
        exit 0 ;;
      system/underground.firewall-production)
        [ -e "$st/firewall_prod_loaded" ] || exit 1
        printf 'system/underground.firewall-production = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
        print_open=1
        if [ -e "$st/firewall_prod_running" ]; then printf 'state = running\n'; else printf 'state = waiting\n'; fi
        if [ -e "$st/firewall_prod_loaded_mismatch" ]; then
          printf 'path = /tmp/underground.firewall-production.plist\n'
          printf 'program = /tmp/other-loader\n'
          printf 'arguments = {\n'
          printf '/tmp/other-loader\n'
          printf -- '--root\n'
          printf '/tmp\n'
          printf '}\n'
        else
          printf 'path = /Library/LaunchDaemons/underground.firewall-production.plist\n'
          printf 'program = /opt/underground/pf-load-production\n'
          printf 'arguments = {\n'
          printf '/opt/underground/pf-load-production\n'
          printf -- '--root\n'
          printf '/opt/underground\n'
          printf '}\n'
        fi
        printf 'runs = %s\n' "$(cat "$st/firewall_prod_runs" 2>/dev/null || printf 0)"
        printf 'last exit code = %s\n' "$(cat "$st/firewall_prod_exit" 2>/dev/null || printf 0)"
        exit 0 ;;
      *) exit 1 ;;
    esac ;;
  print-disabled)
    if [ "$2" = system ]; then
      if [ -e "$st/firewall_disabled_unreadable" ]; then exit 1; fi
      printf 'disabled services = {\n'
      if [ -e "$st/firewall_disabled" ]; then
        printf '\t"underground.firewall" => disabled\n'
      else
        printf '\t"underground.firewall" => enabled\n'
      fi
      if [ -e "$st/firewall_prod_disabled" ]; then
        printf '\t"underground.firewall-production" => disabled\n'
      else
        printf '\t"underground.firewall-production" => enabled\n'
      fi
      printf '}\n'
      exit 0
    fi
    exit 1 ;;
  enable) exit 0 ;;
  bootstrap)
    if [ -e "$st/launchctl_unsupported" ]; then printf 'Unrecognized subcommand: bootstrap\n' >&2; exit 64; fi
    case "$2" in
      system)
        case "$3" in
          */underground.firewall.plist)
            [ ! -e "$st/firewall_bootstrap_fail" ] || exit 1
            [ -f "$3" ] || exit 1
            touch "$st/firewall_loaded"
            printf '1' >"$st/firewall_runs"
            if [ -e "$st/firewall_run_exit" ]; then cat "$st/firewall_run_exit" >"$st/firewall_exit"; else printf '0' >"$st/firewall_exit"; fi
            exit 0 ;;
          */underground.firewall-production.plist)
            [ ! -e "$st/firewall_prod_bootstrap_fail" ] || exit 1
            [ -f "$3" ] || exit 1
            touch "$st/firewall_prod_loaded"
            printf '1' >"$st/firewall_prod_runs"
            if [ -e "$st/firewall_prod_run_exit" ]; then cat "$st/firewall_prod_run_exit" >"$st/firewall_prod_exit"; else printf '0' >"$st/firewall_prod_exit"; fi
            exit 0 ;;
          */underground.tools.plist)
            touch "$st/tools_daemon_loaded"
            exit 0 ;;
          *) exit 1 ;;
        esac ;;
      *) exit 1 ;;
    esac ;;
  kickstart)
    if [ -e "$st/launchctl_unsupported" ]; then printf 'Unrecognized subcommand: kickstart\n' >&2; exit 64; fi
    shift
    [ "${1:-}" = "-k" ] && shift
    case "${1:-}" in
      system/underground.firewall)
        [ -e "$st/firewall_loaded" ] || exit 3
        [ ! -e "$st/firewall_kickstart_fail" ] || exit 1
        runs=$(cat "$st/firewall_runs" 2>/dev/null || printf 0)
        [ -n "$runs" ] || runs=0
        printf '%s' "$((runs + 1))" >"$st/firewall_runs"
        if [ -e "$st/firewall_run_exit" ]; then cat "$st/firewall_run_exit" >"$st/firewall_exit"; else printf '0' >"$st/firewall_exit"; fi
        exit 0 ;;
      system/underground.firewall-production)
        [ -e "$st/firewall_prod_loaded" ] || exit 3
        [ ! -e "$st/firewall_prod_kickstart_fail" ] || exit 1
        runs=$(cat "$st/firewall_prod_runs" 2>/dev/null || printf 0)
        [ -n "$runs" ] || runs=0
        printf '%s' "$((runs + 1))" >"$st/firewall_prod_runs"
        if [ -e "$st/firewall_prod_run_exit" ]; then cat "$st/firewall_prod_run_exit" >"$st/firewall_prod_exit"; else printf '0' >"$st/firewall_prod_exit"; fi
        exit 0 ;;
      *) exit 1 ;;
    esac ;;
  bootout)
    case "$2" in
      system/underground.firewall)
        [ ! -e "$st/firewall_bootout_fail" ] || exit 1
        if [ -e "$st/firewall_loaded" ]; then rm -f "$st/firewall_loaded"; exit 0; fi
        exit 3 ;;
      system/underground.firewall-production)
        [ ! -e "$st/firewall_prod_bootout_fail" ] || exit 1
        if [ -e "$st/firewall_prod_loaded" ]; then rm -f "$st/firewall_prod_loaded"; exit 0; fi
        exit 3 ;;
      *) exit 0 ;;
    esac ;;
  *) exit 1 ;;
esac
SH
  cat >"$CA_B/ssh-keyscan" <<'SH'
#!/bin/sh
[ ! -e "$CA_STATE/sleep_keyscan" ] || sleep 1
[ ! -e "$CA_STATE/ssh_keyscan_fail" ] || exit 1
printf '127.0.0.1 ssh-ed25519 AAAA\n'
SH
  chmod +x "$CA_B/dscl" "$CA_B/dseditgroup" "$CA_B/sshd" "$CA_B/pfctl" "$CA_B/sudo" \
    "$CA_B/chown" "$CA_B/launchctl" "$CA_B/ssh-keyscan" \
    "$CA_B/id" "$CA_B/dscacheutil" "$CA_B/dsmemberutil" || fail 'cannot make stubs executable'
}

ca_source() {
  for f in base launchd config account ssh firewall walls plan live root; do source "$UG_REPO_ROOT/core/lib/$f.bash" || fail "cannot read $f.bash"; done
  ug_compare_retry=0
  ug_core_src=$UG_REPO_ROOT/core
  ug_root_prefix=$CA_FS
  ug_trusted_owner=$(id -un)
  ug_trusted_group=$(id -gn)
  ug_live_user=ugagent
  ug_root_dir=$CA_ROOT
  PATH="$CA_B:/usr/bin:/bin:/usr/sbin:/sbin"
  export PATH
}

ca_cli_copy() {
  local dst=$1 path=$2
  cp -R -- "$UG_REPO_ROOT/core" "$dst" || fail 'cannot copy core'
  /usr/bin/ruby -rshellwords -e '
    file, path, root = ARGV
    cli = File.read(file)
    cli.sub!("PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH") { "PATH=#{Shellwords.escape(path)}:/usr/bin:/bin:/usr/sbin:/sbin; export PATH" } or abort "no PATH line"
    cli.gsub!("ug_root_prefix=\x27\x27; ug_trusted_owner=root") { "ug_root_prefix=#{Shellwords.escape(root)}; ug_trusted_owner=$(id -un)" } or abort "no root prefix"
    File.write(file, cli)
  ' "$dst/bin/ug-setup" "$path" "$CA_FS" || fail 'cannot isolate copied CLI'
}
ca_config_default() {
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
}

# The program sets its own PATH, so only this copy meets the stand-ins; the original would call the real sudo.
ca_cli() {
  if [[ ! -d $CA_T/cli ]]; then mkdir "$CA_T/cli" && ca_cli_copy "$CA_T/cli/core" "${ca_cli_path:-$CA_B}"; fi
  "$CA_T/cli/core/bin/ug-setup" "$@"
}

ca_load_config() {
  local rc=0
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 0 "$rc" "config loads ($ug_config_error)"
}

ca_root() {
  local mode=$1
  CA_OUT=$CA_T/out
  CA_ERR=$CA_T/err
  CA_RC=0
  # ug-setup runs with set -uo pipefail; the root code runs here with the same options.
  ( set -uo pipefail; ug_root_main "$mode" ) >"$CA_OUT" 2>"$CA_ERR" || CA_RC=$?
}

ca_assert_gone() {
  [[ ! -e $CA_FS/opt/underground ]] || fail "folder was left behind"
  [[ ! -e $CA_FS/Users/$CA_NAME && ! -L $CA_FS/Users/$CA_NAME ]] || fail "home was left behind"
  [[ ! -e $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf ]] || fail "ssh file was left behind"
  ug_user_exists "$CA_NAME" && fail "user $CA_NAME was left behind"
  ug_user_exists _ugstage && fail "staging user _ugstage was left behind"
  if /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["groups"].key?("_ugstage") ? 0 : 1)' "$CA_ST/dscl.json"; then fail "staging group _ugstage was left behind"; fi
  if ug_ssh_group_member "$CA_NAME"; then fail "user $CA_NAME was left in the ssh group"; fi
  local rules
  rules=$(CA_STATE=$CA_ST CA_FS=$CA_FS "$CA_B/pfctl" -a com.apple/opt-underground -sr 2>/dev/null)
  assert_eq '' "$rules" 'the new anchor has no rules after take-back'
  [[ ! -e $CA_FS/opt/underground/pf.conf ]] || fail 'pf.conf was left behind'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the firewall daemon is still loaded'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall.plist ]] || fail 'the firewall plist was left behind'
  [[ ! -e $CA_FS/opt/underground/pf-load ]] || fail 'the firewall loader was left behind'
  [[ ! -e $CA_FS/opt/underground/pf-production.conf && ! -e $CA_FS/opt/underground/pf-load-production ]] || fail 'production firewall files were left behind'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the production firewall plist was left behind'
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the production firewall daemon is still loaded'
}

t_40_1() {
  ca_fixture
  ca_load_config
  assert_eq "$CA_NAME" "$cfg_name" 'name is read'
  assert_eq "$CA_USER" "$cfg_owner" 'owner is read'
  assert_eq /opt/underground "$cfg_folder" 'folder is read'
  assert_eq "$CA_HOME" "$cfg_owner_home" 'owner home comes from dscl'
  assert_eq "$CA_KEY" "${cfg_key_files[0]}" 'login key file is read'
  assert_eq "$CA_KEY_LINE" "${cfg_key_lines[0]}" 'login key line is read'
  printf 'account:\n  login_keys:\n    - %s\n' "$CA_KEY" >"$CA_CONFIG"
  ca_load_config
  assert_eq underground "$cfg_name" 'name defaults to underground'
  assert_eq "$CA_USER" "$cfg_owner" 'owner defaults to the invoking user'
  assert_eq /opt/underground "$cfg_folder" 'folder defaults to /opt/underground'
}

t_40_2() {
  ca_fixture
  local rc=0
  for v in modules guard_extra env_keys; do
    printf 'account:\n  name: %s\n  owner: %s\n  login_keys: [%s]\n%s: x\n' "$CA_NAME" "$CA_USER" "$CA_KEY" "$v" >"$CA_CONFIG"
    rc=0
    ug_config_load "$CA_CONFIG" || rc=$?
    assert_eq 78 "$rc" "later field $v is refused"
    assert_contains "$v: not built yet" "$ug_config_error" "later field $v says not built yet"
  done
  printf 'account:\n  name: %s\n  owner: %s\n  login_keys: [%s]\nweird: 1\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  rc=0
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'an unknown top field is refused'
  assert_contains 'weird' "$ug_config_error" 'the unknown top field is named'
  printf 'account:\n  name: %s\n  owner: %s\n  login_keys: [%s]\n  bogus: 1\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  rc=0
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'an unknown account field is refused'
  assert_contains 'account.bogus' "$ug_config_error" 'the unknown account field is named'
}

t_40_3() {
  ca_fixture
  local rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  login_keys: []\n' "$CA_NAME" "$CA_USER" >"$CA_CONFIG"
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'empty login_keys is refused'
  assert_contains 'login_keys' "$ug_config_error" 'empty login_keys is named'
  rc=0
  printf 'account:\n  name: ""\n  owner: %s\n  login_keys: [%s]\n' "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'an empty value is refused'
  assert_contains 'account.name' "$ug_config_error" 'the empty value is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  login_keys: [%s]\n' "$CA_NAME" "$CA_USER" "$CA_T/nope.pub" >"$CA_CONFIG"
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'a missing key file is refused'
  assert_contains 'cannot read' "$ug_config_error" 'the missing key file is named'
  printf 'not a key\n' >"$CA_T/bad.pub"
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  login_keys: [%s]\n' "$CA_NAME" "$CA_USER" "$CA_T/bad.pub" >"$CA_CONFIG"
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'an invalid public key is refused'
  assert_contains 'not an ssh public key' "$ug_config_error" 'the invalid key is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n' "$CA_NAME" "$CA_USER" >"$CA_CONFIG"
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'missing login_keys with no default key is refused'
  assert_contains 'login_keys is missing' "$ug_config_error" 'default login_keys is named'
}

t_40_4() {
  ca_fixture
  local rc=0 out err
  out=$UG_TMPDIR/check.out
  err=$UG_TMPDIR/check.err
  ca_cli --config "$CA_CONFIG" --check >"$out" 2>"$err" || rc=$?
  assert_eq 0 "$rc" "check with a good config exits 0 ($(<"$err"))"
  assert_contains 'ug-setup plan for /opt/underground' "$(<"$out")" 'check prints the plan'
  assert_contains "create user $CA_NAME" "$(<"$out")" 'check lists the user'
  assert_contains 'load pf anchor com.apple/opt-underground' "$(<"$out")" 'check lists the anchor'
  assert_contains 'no refusal visible without root' "$(<"$out")" 'check says no visible refusal'
  [[ -z $(ls -A "$CA_TMP") ]] || fail 'check created files in TMPDIR'
  [[ ! -e $CA_ST/sudo.args ]] || fail 'check called sudo'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /Library/Underground\n  login_keys: [%s]\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  rc=0
  : >"$err"
  ca_cli --config "$CA_CONFIG" --check >"$out" 2>"$err" || rc=$?
  assert_eq 77 "$rc" 'check with a live conflict refuses with unsafe'
  assert_contains 'ug-setup plan for' "$(<"$out")" 'check still prints the plan with refusals'
  assert_contains 'conflicts with live path' "$(<"$err")" 'check prints the conflict refusal'
  rc=0
  ca_cli --check >/dev/null 2>"$err" || rc=$?
  assert_eq 78 "$rc" 'missing --config exits settings'
  assert_contains 'missing --config' "$(<"$err")" 'missing --config is named'
  rc=0
  ca_cli --bogus >/dev/null 2>"$err" || rc=$?
  assert_eq 64 "$rc" 'a bad flag exits usage'
}

t_40_5() {
  ca_fixture
  ca_load_config
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'the default plan has no refusal'
  printf 'account:\n  name: ugagent\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\n' "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  ca_load_config
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a live user name is refused'
  local all
  all=$(printf '%s\n' "${ug_plan_refusals[@]}")
  assert_contains 'already exists' "$all" 'the live user refusal names the user'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /Library/Underground\n  login_keys: [%s]\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  ca_load_config
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a live folder is refused'
  all=$(printf '%s\n' "${ug_plan_refusals[@]}")
  assert_contains 'conflicts with live path' "$all" 'the live folder refusal names the conflict'
  ca_fixture
  ca_load_config
  ln -s "$CA_FS/Library/Underground" "$CA_FS/opt/underground"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a folder linked into the live root is refused'
  all=$(printf '%s\n' "${ug_plan_refusals[@]}")
  assert_contains 'conflicts with live path' "$all" 'the linked path refusal names the conflict'
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["anchors"]["com.apple/opt-underground/x"]=["x"]; File.write(p,JSON.generate(d))' "$CA_ST/pf.json"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an anchor inside the new anchor is refused'
  all=$(printf '%s\n' "${ug_plan_refusals[@]}")
  assert_contains 'conflicts with existing anchor' "$all" 'the anchor refusal names the conflict'
  ca_write_pf
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["anchors"]["com.apple/underground"] << "block return in quick proto udp from any to any port = 8378"; File.write(p,JSON.generate(d))' "$CA_ST/pf.json"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a live port is refused'
  all=$(printf '%s\n' "${ug_plan_refusals[@]}")
  assert_contains 'port 8378' "$all" 'the port refusal names the port'
}

t_40_6() {
  ca_fixture
  ca_load_config
  chmod 777 "$CA_FS/opt"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a writable parent is refused'
  assert_contains 'can be written by someone other than root' "${ug_plan_refusals[0]}" 'the writable parent is named'
  chmod 755 "$CA_FS/opt"
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'a root-owned parent passes'
  ug_trusted_owner=root
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a parent not owned by root is refused'
  assert_contains 'can be written by someone other than root' "${ug_plan_refusals[0]}" 'the wrong owner is named'
}

t_40_7() {
  ca_fixture
  ca_load_config
  mkdir "$CA_FS/opt/underground"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing folder without a record is refused'
  assert_contains 'already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the existing folder refusal names why'
  rmdir "$CA_FS/opt/underground"
  printf 'x\n' >"$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing ssh file without a record is refused'
  assert_contains 'ssh file' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the existing ssh file is named'
  /bin/rm -f "$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf"
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds before the record check ($(<"$CA_ERR"))"
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'the own record allows a second plan'
  chmod 644 "$CA_FS/opt/underground/record"
  printf 'anchor com.apple/other\n' >>"$CA_FS/opt/underground/record"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a tampered record is refused'
  assert_contains 'does not own' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the tampered record line is named'
}

t_40_8() {
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["groups"].delete("com.apple.access_ssh"); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a missing ssh group is refused'
  assert_contains 'does not exist' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the missing group is named'
  ca_write_dscl
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["groups"]["admin"]["members"].delete(ARGV[1]); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json" "$CA_USER"
  ug_plan_build
  assert_eq 2 "$(ug_plan_code)" 'a non-admin owner is refused'
  assert_contains 'not in group admin' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the non-admin refusal is named'
  ca_fixture
  mkdir "$CA_T/otherbin"
  printf '#!/bin/sh\nprintf "Linux\\n"\n' >"$CA_T/otherbin/uname"
  chmod +x "$CA_T/otherbin/uname"
  local rc=0 err=$CA_T/err ca_cli_path=$CA_T/otherbin:$CA_B
  ca_cli --config "$CA_CONFIG" --check >/dev/null 2>"$err" || rc=$?
  assert_eq 2 "$rc" 'a non-macOS host is refused'
  assert_contains 'not macOS' "$(<"$err")" 'the non-macOS refusal is named'
}

t_40_9() {
  ca_fixture
  local tree=$CA_T/tree out rc=0 sbin=$CA_T/sudo-bin
  mkdir -p "$tree/sub" "$sbin"
  printf 'one\n' >"$tree/a"
  printf 'two\n' >"$tree/sub/b"
  out=$(/bin/bash "$UG_REPO_ROOT/core/lib/hash-tree" "$tree") || fail 'hash-tree failed'
  assert_contains './a' "$out" 'hash-tree names a file'
  assert_contains './sub/b' "$out" 'hash-tree names a nested file'
  local sum
  sum=$(shasum -a 256 "$tree/a" | cut -d' ' -f1)
  assert_contains "$sum" "$out" 'hash-tree prints the sha256 of a file'
  mkdir -p "$CA_T/fakebin"
  chmod 755 "$CA_T/fakebin"
  rc=0
  PATH="$CA_T/fakebin:/usr/bin:/bin" /bin/bash "$UG_REPO_ROOT/core/lib/root-path" >/dev/null 2>"$CA_T/rp.err" || rc=$?
  assert_eq 77 "$rc" 'root-path refuses a PATH folder owned by the user'
  assert_contains 'not root' "$(<"$CA_T/rp.err")" 'root-path names the owner problem'
  rc=0
  PATH="/usr/bin:/bin" /bin/bash "$UG_REPO_ROOT/core/lib/root-path" || rc=$?
  assert_eq 0 "$rc" 'root-path accepts the system PATH'
  cat >"$sbin/sudo" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$CA_STATE/sudo.args"
cat >"$CA_STATE/stdin.tar"
printf 'PASS\n'
exit 0
SH
  chmod +x "$sbin/sudo"
  ca_cli_copy "$CA_T/core" "$sbin:$CA_B"
  out=$CA_T/cli.out
  local err=$CA_T/cli.err
  PATH="$sbin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/core/bin/ug-setup" --config "$CA_CONFIG" >"$out" 2>"$err" || rc=$?
  assert_eq 0 "$rc" "install reaches the root part through sudo ($(<"$err"))"
  assert_contains 'PASS' "$(<"$out")" 'the CLI prints the root part result'
  grep -qx -- '-p' "$CA_ST/sudo.args" || fail 'the root part runs bash -p'
  assert_contains 'ug-setup-root' "$(<"$CA_ST/sudo.args")" 'the root part is ug-setup-root'
  assert_contains 'install' "$(<"$CA_ST/sudo.args")" 'the root part gets install'
  mkdir "$CA_T/arch"
  tar -xf "$CA_ST/stdin.tar" -C "$CA_T/arch" || fail 'the staged archive cannot be read'
  [[ -f $CA_T/arch/core/bin/ug-setup-root ]] || fail 'the staged archive lacks ug-setup-root'
  [[ -f $CA_T/arch/core/lib/root.bash ]] || fail 'the staged archive lacks the libs'
  assert_contains "$(printf 'name\t%s' "$CA_NAME")" "$(<"$CA_T/arch/values")" 'the staged values carry the name'
  assert_contains 'key_file	' "$(<"$CA_T/arch/values")" 'the staged values carry the key file'
  assert_eq "$CA_KEY_LINE" "$(<"$CA_T/arch/keys")" 'the staged keys carry the public key'
}

t_40_10() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the last line is PASS'
  assert_eq 1 "$(ug_user_attr "$CA_NAME" IsHidden)" 'the user is hidden'
  assert_eq '*' "$(ug_user_attr "$CA_NAME" Password)" 'the user has no usable password'
  assert_eq 20 "$(ug_user_attr "$CA_NAME" PrimaryGroupID)" 'the user has the staff group'
  [[ $(ug_user_uid "$CA_NAME") != 0 && -n $(ug_user_attr "$CA_NAME" NFSHomeDirectory) ]] || fail 'the user has a uid and home'
  if ug_is_admin "$CA_NAME"; then fail 'the user is not admin'; fi
  assert_eq 700 "$(ug_mode_of "$CA_FS/Users/$CA_NAME")" 'the home is mode 700'
  assert_eq 755 "$(ug_mode_of "$CA_FS/opt/underground")" 'the folder is mode 755'
  assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/authorized_keys/$CA_NAME")" 'the key file is mode 444'
  assert_eq "$CA_KEY_LINE" "$(<"$CA_FS/opt/underground/authorized_keys/$CA_NAME")" 'the key file holds the public key'
  assert_contains "user $CA_NAME " "$(<"$CA_FS/opt/underground/record")" 'the record names the user'
}

t_40_11() {
  ca_fixture
  : >"$CA_ST/sshd_bad_config"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a bad ssh copy must fail the run'
  assert_contains 'sshd -t rejects the new ssh file in a copy' "$(<"$CA_ERR")" 'the precheck failure is named'
  assert_eq "FAIL ssh-file" "$(tail -n 1 "$CA_OUT")" 'the last line names the ssh-file step'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the take-back is reported'
  ca_assert_gone
}

t_40_12() {
  ca_fixture
  printf '%s\n' "$CA_USER" >"$CA_ST/sshd_extra_user"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a changed ssh setting for another user must fail'
  assert_contains 'changed the ssh settings' "$(<"$CA_ERR")" 'the other-user change is named'
  assert_eq "FAIL ssh-file" "$(tail -n 1 "$CA_OUT")" 'the last line names the ssh-file step'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the take-back is reported'
  ca_assert_gone
}

t_40_13() {
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["groups"].delete("com.apple.access_ssh"); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json"
  ug_plan_build
  printf '%s\n' "${ug_plan_refusals[@]}" | grep -q 'does not exist' || fail 'a missing group refusal is missing'
  ca_root install
  assert_eq 77 "$CA_RC" 'install with a missing group refuses'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'nothing may be created when the group is missing'
  if /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["groups"].key?("com.apple.access_ssh") ? 0 : 1)' "$CA_ST/dscl.json"; then
    fail 'the group was created'
  fi
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  ug_ssh_group_member "$CA_NAME" || fail "$CA_NAME is in the ssh group"
  ug_ssh_group_member ugagent || fail 'ugagent stays in the ssh group'
  assert_contains "-o edit -a $CA_NAME -t user com.apple.access_ssh" "$(<"$CA_ST/dscl.log")" "the add names only $CA_NAME"
  ug_ssh_group_remove "$CA_NAME" || fail "removing $CA_NAME from the group works"
  if ug_ssh_group_member "$CA_NAME"; then fail "$CA_NAME left the group"; fi
  ug_ssh_group_member ugagent || fail "removing $CA_NAME keeps ugagent in the group"
}

t_40_14() {
  ca_fixture
  local rules pf_out
  rules=$(ug_firewall_rules)
  assert_eq 'pass in quick on lo0 proto udp from any to any port 8378
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8378
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8378
block return in quick proto udp from any to any port 8378' "$rules" 'the anchor rules use only test port 8378 and the tailnet and block the rest'
  [[ $rules != *8377* && $rules != *'port 22'* ]] || fail 'the new rules must not hold a live port'
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  if ! pf_out=$(/sbin/pfctl -n -a com.apple/opt-underground -f "$CA_FS/opt/underground/pf.conf" 2>&1); then
    fail "the real pfctl rejects the saved pf.conf: $pf_out"
  fi
  assert_contains '-q -a com.apple/opt-underground -f ' "$(<"$CA_ST/pfctl.log")" 'pfctl loads only the new anchor'
  local line
  while IFS= read -r line; do
    case $line in
      *-F*|*-d*|*-E*) fail "pfctl must not use a flush, disable or enable flag: $line" ;;
      *-f*)
        case $line in *' -a '*) ;; *) fail "pfctl -f must carry -a: $line" ;; esac
        ;;
    esac
  done <"$CA_ST/pfctl.log"
  local live new
  live=$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["anchors"]["com.apple/underground"].join("\n")' "$CA_ST/pf.json")
  new=$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["anchors"]["com.apple/opt-underground"].join("\n")' "$CA_ST/pf.json")
  assert_contains 'port = 8377' "$live" 'the live anchor keeps its port 8377 rule'
  assert_contains '8378' "$new" 'the new anchor holds port 8378'
  [[ $new != *8377* ]] || fail 'the new anchor must not hold port 8377'
  ca_fixture
  : >"$CA_ST/pf_off"
  ca_root install
  assert_eq 77 "$CA_RC" 'a disabled pf stops the run with unsafe'
  assert_contains 'pf is disabled' "$(<"$CA_ERR")" 'the disabled firewall is named'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'nothing is created while pf is off'
  if grep -q -- '-q -a' "$CA_ST/pfctl.log"; then fail 'no anchor is loaded while pf is off'; fi
}

t_40_15() {
  ca_fixture
  : >"$CA_ST/pf_load_fail"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed anchor load must fail the run'
  assert_eq "FAIL firewall" "$(tail -n 1 "$CA_OUT")" 'the last line names the firewall step'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the take-back is reported'
  ca_assert_gone
  ca_fixture
  : >"$CA_ST/pf_verify_fail"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a wrong anchor after loading must fail the run'
  assert_eq "FAIL firewall" "$(tail -n 1 "$CA_OUT")" 'a missing rule fails the firewall step'
  ca_assert_gone
}

t_40_16() {
  ca_fixture
  ca_load_config
  chmod 755 "$CA_FS$CA_HOME"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a home readable by others is refused before changes'
  assert_contains 'walls need it mode 700' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the open home is named'
  ca_fixture
  printf '%s\t%s\n' "$CA_NAME" "$CA_FS$CA_HOME" >"$CA_ST/wall_allow"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'an open wall must fail the run'
  assert_eq "FAIL walls" "$(tail -n 1 "$CA_OUT")" 'the last line names the walls step'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the take-back is reported'
  ca_assert_gone
  assert_contains 'ugagent' "$(<"$CA_ST/sudo.log")" 'walls check runs as ugagent'
  assert_contains "$CA_NAME" "$(<"$CA_ST/sudo.log")" 'walls check runs as the target user'
}

t_40_17() {
  ca_fixture
  ca_load_config
  local snap=$CA_T/snap out=$CA_T/cmp
  ug_live_snapshot "$snap" || fail 'the live snapshot failed'
  local text
  text=$(<"$snap")
  assert_contains 'code bin/ug-sync hash=' "$text" 'the snapshot hashes the live code'
  assert_contains 'plist /Library/LaunchDaemons/com.underground.agent-pf.plist hash=' "$text" 'the snapshot hashes a discovered plist'
  assert_contains 'file /etc/sudoers.d/underground hash=' "$text" 'the snapshot hashes the sudo file'
  assert_contains 'file /etc/ssh/sshd_config.d/000-pqc.conf hash=' "$text" 'the snapshot hashes a live ssh drop-in'
  assert_contains "sync $CA_HOME/.local/share/underground/services/host/bin/ug-sync hash=" "$text" 'the snapshot hashes the installed sync'
  assert_contains "data	notes.txt	size=" "$text" 'the snapshot names sizes in the owner data folder'
  assert_contains 'secret=' "$text" 'password and keys are recorded only as a hash'
  assert_contains 'data	password	size=' "$text" 'the password file is recorded'
  assert_contains "moving	logs/a.log" "$text" 'a log is named as moving'
  assert_contains "moving	state.db" "$text" 'a database is named as moving'
  assert_contains 'svc system com.underground.agent-pf loaded=yes' "$text" 'a non-KeepAlive service is compared as loaded'
  assert_contains 'svc gui com.underground.agent-dream pid=456' "$text" 'a KeepAlive owner service is compared by pid'
  assert_contains 'anchor pass in quick inet proto tcp from 100.64.0.0/10' "$text" 'the snapshot has the live anchor rules'
  assert_contains 'group ugagent' "$text" 'the snapshot has the ssh group members'
  assert_contains "sshd $CA_USER authorizedkeysfile" "$text" 'the snapshot has sshd -T for the owner'
  assert_contains 'sshd ugagent authorizedkeysfile' "$text" 'the snapshot has sshd -T for ugagent'
  local rc=0
  ug_live_compare "$snap" "$snap" >"$out" || rc=$?
  assert_eq 0 "$rc" 'an unchanged live side compares equal'
  assert_contains 'live side: same' "$(<"$out")" 'the comparison says same'
  printf 'changed\n' >"$CA_FS$CA_HOME/.local/share/underground/notes.txt"
  printf 'newsecret\n' >"$CA_FS$CA_HOME/.local/share/underground/password"
  printf 'newsecret\n' >"$CA_FS$CA_HOME/.local/share/underground/hark-alert-token"
  printf 'newlog\n' >>"$CA_FS$CA_HOME/.local/share/underground/logs/a.log"
  ug_live_snapshot "$CA_T/snap2" || fail 'the second live snapshot failed'
  rc=0
  ug_live_compare "$snap" "$CA_T/snap2" >"$out" || rc=$?
  assert_eq 1 "$rc" 'a changed live file is detected'
  assert_contains 'live secret password: changed' "$(<"$out")" 'a password change is reported only as changed'
  assert_contains 'live secret hark-alert-token: changed' "$(<"$out")" 'a new alert token is reported without its digest'
  local newhash
  newhash=$(shasum -a 256 < <(printf 'newsecret\n') | cut -d' ' -f1)
  [[ $(<"$out") != *"$newhash"* ]] || fail 'the password hash must not be printed'
  assert_contains 'live side changed' "$(<"$out")" 'the changed file is named'
  [[ $(<"$out") == *'moving (not compared)'* ]] || fail 'moving files are named'
}

t_40_18() {
  ca_fixture
  : >"$CA_ST/mutate_live"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a live side change must fail the run'
  assert_eq "FAIL live-compare" "$(tail -n 1 "$CA_OUT")" 'the last line names the live compare'
  assert_contains 'live side changed' "$(<"$CA_OUT")" 'the changed live side is shown'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the take-back is reported'
  ca_assert_gone
}

t_40_19() {
  ca_fixture
  printf 'IsHidden\n' >"$CA_ST/dscl_fail_attr"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed user creation must fail the run'
  assert_eq "FAIL account-user" "$(tail -n 1 "$CA_OUT")" 'the last line names the account step'
  assert_contains 'IsHidden' "$(<"$CA_ERR")" 'the error names the user attribute that failed'
  ca_assert_gone
  # A failed UniqueID write leaves an incomplete user record; the take-back must remove it.
  printf 'UniqueID\n' >"$CA_ST/dscl_fail_attr"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed uid write must fail the run'
  assert_eq "FAIL account-user" "$(tail -n 1 "$CA_OUT")" 'the last line names the account step after a uid failure'
  if dscl . -read "/Users/$CA_NAME" >/dev/null 2>&1; then fail 'the incomplete user record was left behind'; fi
  ca_assert_gone
  printf 'IsHidden\n' >"$CA_ST/dscl_fail_attr"
  # A killed run takes nothing back; only the record on disk is left for --remove.
  ug_takeback() { return 0; }
  ca_root install
  ug_user_exists "$CA_NAME" || fail 'the killed run leaves a half-made user'
  assert_contains "user $CA_NAME" "$(<"$CA_FS/opt/underground/record")" 'the record names the user before the step is done'
  ca_root remove
  assert_eq 0 "$CA_RC" "remove takes back a killed run ($(<"$CA_ERR"))"
  ca_assert_gone
}

t_40_20() {
  ca_fixture
  printf '/Users/%s\n' "$CA_NAME" >"$CA_ST/chown_fail_match"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed home creation must fail the run'
  assert_eq "FAIL account-home" "$(tail -n 1 "$CA_OUT")" 'the last line names the home step'
  ca_assert_gone
  ca_fixture
  printf '/opt/.ug-folder\n' >"$CA_ST/chown_fail_match"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed folder creation must fail the run'
  assert_eq "FAIL account-folder" "$(tail -n 1 "$CA_OUT")" 'the last line names the folder step'
  ca_assert_gone
  [[ -z $(ls -A "$CA_FS/opt") ]] || fail 'a failed folder step leaves no temporary sibling'
  ca_fixture
  printf 'authorized_keys\n' >"$CA_ST/chown_fail_match"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed key write must fail the run'
  assert_eq "FAIL account-keys" "$(tail -n 1 "$CA_OUT")" 'the last line names the keys step'
  ca_assert_gone
}

t_40_21() {
  ca_fixture
  : >"$CA_ST/dseditgroup_fail_edit"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed group edit must fail the run'
  assert_eq "FAIL ssh-group" "$(tail -n 1 "$CA_OUT")" 'the last line names the ssh group step'
  ca_assert_gone
}

t_40_22() {
  ca_fixture
  : >"$CA_ST/pf_load_fail"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed firewall step must fail the run'
  assert_eq "FAIL firewall" "$(tail -n 1 "$CA_OUT")" 'the last line names the firewall step'
  ca_assert_gone
}

t_40_23() {
  ca_fixture
  printf 'fail\n' >"$CA_ST/ssh_login"
  ca_root install
  [[ $CA_RC == 1 ]] || fail 'a failed ssh login proof must fail the run'
  assert_eq "FAIL proof" "$(tail -n 1 "$CA_OUT")" 'the last line names the proof step'
  ca_assert_gone
}

t_40_24() {
  ca_fixture
  local before
  before=$(tree_digest "$CA_FS/Library")
  ca_root install
  assert_eq 0 "$CA_RC" "first install succeeds ($(<"$CA_ERR"))"
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove ends with PASS'
  ca_assert_gone
  assert_eq "$before" "$(tree_digest "$CA_FS/Library")" 'remove leaves the live folder unchanged'
  assert_contains 'live after remove' "$(<"$CA_OUT")" 'remove prints the live comparison'
  ca_root remove
  assert_eq 2 "$CA_RC" 'a second remove is refused'
  assert_eq "FAIL remove" "$(tail -n 1 "$CA_OUT")" 'a second remove ends with FAIL remove'
  assert_contains 'no record' "$(<"$CA_ERR")" 'a second remove names the missing record'
  ca_root install
  assert_eq 0 "$CA_RC" "a second install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'a second install ends with PASS'
}

t_40_25() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  chmod 644 "$CA_FS/opt/underground/record"
  printf 'evil /etc/passwd\n' >>"$CA_FS/opt/underground/record"
  ca_root remove
  assert_eq 77 "$CA_RC" 'a tampered record is refused'
  assert_eq "FAIL remove" "$(tail -n 1 "$CA_OUT")" 'the tampered record ends with FAIL remove'
  assert_contains 'does not own' "$(<"$CA_ERR")" 'the tampered line is named'
  ug_user_exists "$CA_NAME" || fail 'nothing is removed from a tampered record'
  [[ -f $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf ]] || fail 'the ssh file stays on a tampered record'
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  printf 'extra\n' >"$CA_FS/opt/underground/keep-me"
  ca_root remove
  assert_eq 77 "$CA_RC" 'an extra folder file is refused before removal'
  assert_contains 'which ug-setup did not make' "$(<"$CA_ERR")" 'the extra folder file is named'
  ug_user_exists "$CA_NAME" || fail 'the user stays when the folder holds extra files'
  [[ -f $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf ]] || fail 'the ssh file stays when removal is refused'
}

t_40_26() {
  ca_fixture
  local lock=$CA_FS/private/var/run/ug-setup-second.lock
  ug_root_lock
  assert_eq 600 "$(ug_mode_of "$lock")" 'other users cannot open the lock'
  ca_root install
  assert_eq 75 "$CA_RC" 'a second run is busy'
  assert_contains 'another ug-setup run is still active' "$(<"$CA_ERR")" 'the busy message gives the reason'
  assert_eq 'FAIL lock' "$(tail -n 1 "$CA_OUT")" 'the last line names the lock'
  ca_assert_gone
  exec 9>&-
  ca_root install
  assert_eq 0 "$CA_RC" "the lock is free when its holder is gone ($(<"$CA_ERR"))"
  ca_fixture
  : >"$CA_ST/ssh_key_pass"
  printf 'pass\n' >"$CA_ST/ssh_login"
  ca_root install
  assert_eq 76 "$CA_RC" "a passphrase key with no terminal exits open ($(<"$CA_ERR"))"
  assert_eq 'OPEN ssh-login' "$(tail -n 1 "$CA_OUT")" 'the last line is OPEN with the open step'
  assert_contains 'key needs a passphrase' "$(<"$CA_OUT")" 'the passphrase step is reported open'
  assert_contains '[OPEN]' "$(<"$CA_OUT")" 'the passphrase login step is marked open'
  local exact="ssh -i ${CA_KEY%.pub} $CA_NAME@localhost /usr/bin/true"
  assert_contains "$exact" "$(<"$CA_OUT")" 'the exact command is printed for the owner'
  [[ -d $CA_FS/Users/$CA_NAME && -f $CA_FS/opt/underground/record ]] || fail 'the installation stays when a step is open'
}

t_40_27() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds ($(<"$CA_ERR"))"
  assert_eq 'live ssh' "$(<"$CA_FS/etc/ssh/sshd_config.d/000-pqc.conf")" 'the live ssh file is untouched by remove'
  assert_eq 'code' "$(<"$CA_FS/Library/Underground/code/bin/ug-sync")" 'the live code is untouched by remove'
}

t_40_28() {
  ca_fixture
  CA_OUT=$CA_T/out; CA_ERR=$CA_T/err; CA_RC=0
  ( ug_root_main prove ) >"$CA_OUT" 2>"$CA_ERR" || CA_RC=$?
  assert_eq 0 "$CA_RC" "prove succeeds ($(<"$CA_ERR"))"
  assert_eq STEP "$(awk 'NR==1 { print $1 }' "$CA_OUT")" 'prove prints one table at the end'
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'prove ends with PASS'
  local out; out=$(<"$CA_OUT")
  assert_contains 'live after install' "$out" 'the prove table names the first comparison'
  assert_contains 'live after remove' "$out" 'the prove table names the comparison after remove'
  assert_contains 'live after second install' "$out" 'the prove table names the second install comparison'
  assert_contains 'remove' "$out" 'the prove table has a remove row'
  [[ $out != *'anchor com.apple/opt-underground loaded once'* ]] || fail 'prove must print only the table'
  [[ $out != *'live after install:'* ]] || fail 'prove must not print the live look outside the table'
  [[ -d $CA_FS/Users/$CA_NAME && -f $CA_FS/opt/underground/record ]] || fail 'prove leaves the second install in place'
}

t_40_29() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  CA_OUT=$CA_T/out; CA_ERR=$CA_T/err; CA_RC=0
  ( ug_root_main prove ) >"$CA_OUT" 2>"$CA_ERR" || CA_RC=$?
  assert_eq 77 "$CA_RC" 'prove refuses an existing installation'
  assert_eq 'FAIL prove' "$(tail -n 1 "$CA_OUT")" 'the refused prove ends with FAIL prove'
  assert_contains 'prove needs an empty install' "$(<"$CA_ERR")" 'the existing installation is named'
  [[ -d $CA_FS/Users/$CA_NAME && -f $CA_FS/opt/underground/record ]] || fail 'a refused prove keeps the installation'
}

t_40_30() {
  ca_fixture
  : >"$CA_ST/sleep_proof"
  CA_OUT=$CA_T/out; CA_ERR=$CA_T/err; CA_RC=0
  ( ug_root_main install ) >"$CA_OUT" 2>"$CA_ERR" &
  local pid=$! i=0
  while [[ ! -e $CA_ST/proof_started && $i -lt 150 ]]; do sleep 0.1; i=$((i + 1)); done
  [[ -e $CA_ST/proof_started ]] || fail 'the proof step never started'
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid" || CA_RC=$?
  assert_eq 143 "$CA_RC" 'TERM exits with 143'
  assert_contains 'taking back this run' "$(<"$CA_ERR")" 'the signal reports the take-back'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the signal takes back everything'
  assert_contains 'live side after take-back' "$(<"$CA_OUT")" 'the signal compares the live side after take-back'
  assert_eq 'FAIL proof' "$(tail -n 1 "$CA_OUT")" 'the signal ends with FAIL proof'
  ca_assert_gone
}

t_40_31() {
  ca_fixture
  ca_load_config
  ug_folder_make "$cfg_folder" || fail 'cannot make the folder'
  rm -f -- "$(ug_record_path)"
  printf 'folder /opt/underground\nuser %s 503\nhome /Users/%s\n' "$CA_NAME" "$CA_NAME" >"$(ug_record_path)"
  chmod 444 "$(ug_record_path)"
  ca_root remove
  assert_eq 0 "$CA_RC" "remove accepts an incomplete record ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'removing an incomplete record ends PASS'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the folder is gone after removing an incomplete record'
}

t_40_32() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  printf 'keep me\n' >"$CA_FS/Users/$CA_NAME/keep-me"
  ca_root remove
  assert_eq 0 "$CA_RC" "remove with a non-empty home succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove with a non-empty home ends PASS'
  assert_contains 'home was not empty; moved to ' "$(<"$CA_OUT")" 'the moved home path is printed'
  [[ ! -e $CA_FS/Users/$CA_NAME ]] || fail 'the old home is gone'
  local moved
  moved=$(ls -d "$CA_FS/Users"/$CA_NAME.removed-* 2>/dev/null | head -1)
  [[ -n $moved && -f $moved/keep-me ]] || fail 'the moved home keeps its file'
  assert_eq 700 "$(ug_mode_of "$moved")" 'the moved home is mode 700'
  ug_user_exists "$CA_NAME" && fail 'the user is removed'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the folder is removed'
}

t_40_33() {
  ca_fixture
  ca_load_config
  local data=$CA_FS$CA_HOME/.local/share/underground
  mkdir -p "$data/backup" "$data/carly"
  printf 'last\n' >"$data/backup/last"
  printf 'c\n' >"$data/carly/x"
  printf 'e\n' >"$data/engine-models.json"
  printf 'l\n' >"$data/ug-sync.lock"
  printf 'a\n' >"$data/alerts-active"
  printf 's\n' >"$data/status.json"
  ug_live_snapshot "$CA_T/snap" || fail 'snapshot failed'
  local text; text=$(<"$CA_T/snap")
  assert_contains 'keep com.underground.agent-dream' "$text" 'the KeepAlive plist is recorded'
  assert_contains 'svc system com.underground.agent-pf loaded=yes' "$text" 'a non-KeepAlive service records loaded only'
  assert_contains 'svc gui com.underground.agent-dream pid=456' "$text" 'an owner KeepAlive service records its pid'
  for name in 'backup/last' 'carly/x' 'engine-models.json' 'ug-sync.lock' 'alerts-active' 'status.json'; do
    assert_contains "moving	$name" "$text" "$name is moving"
  done
  printf '789\n' >"$CA_ST/launchctl_gui_pid"
  ug_live_snapshot "$CA_T/snap2" || fail 'second snapshot failed'
  local rc=0 out
  out=$(ug_live_compare "$CA_T/snap" "$CA_T/snap2") || rc=$?
  assert_eq 1 "$rc" 'a KeepAlive pid change is detected'
  assert_contains 'pid=456' "$out" 'the old pid is shown'
  assert_contains 'pid=789' "$out" 'the new pid is shown'
  : >"$CA_ST/launchctl"
  ug_live_snapshot "$CA_T/snap3" || fail 'third snapshot failed'
  rc=0; out=$(ug_live_compare "$CA_T/snap2" "$CA_T/snap3") || rc=$?
  assert_eq 1 "$rc" 'a loaded change is detected'
  assert_contains 'loaded=yes' "$out" 'the loaded service is shown'
  assert_contains 'loaded=no' "$out" 'the stopped service is shown'
  ca_fixture
  : >"$CA_ST/launchctl_gui_fail"
  ca_root install
  assert_eq 1 "$CA_RC" 'an unreadable owner domain stops the run'
  assert_eq 'FAIL live-before' "$(tail -n 1 "$CA_OUT")" 'an unreadable snapshot stops before changes'
  [[ ! -e $CA_FS/Users/$CA_NAME && ! -e $CA_FS/opt/underground ]] || fail 'an unreadable snapshot creates nothing'
}

t_40_34() {
  ca_fixture
  ca_load_config
  local work=$CA_T/work before=$CA_T/before; mkdir -p "$work"
  ug_live_snapshot "$before" || fail 'before snapshot failed'
  local def; def=$(declare -f ug_live_snapshot)
  eval "${def/#ug_live_snapshot/ug_live_snapshot_real}"
  calls=0
  ug_live_snapshot() {
    calls=$((calls + 1))
    if (( calls == 1 )); then printf 'changed\n' >"$CA_FS$CA_HOME/.local/share/underground/notes.txt"; else printf 'normal\n' >"$CA_FS$CA_HOME/.local/share/underground/notes.txt"; fi
    ug_live_snapshot_real "$@"
  }
  local rc=0 out
  out=$(ug_live_look "$before" 'transient' "$work") || rc=$?
  assert_eq 0 "$rc" 'a difference gone on the second look does not fail'
  assert_contains 'look 1' "$out" 'the first look is printed'
  assert_contains 'look 2' "$out" 'the second look is printed'
  assert_contains 'live side: same' "$out" 'the second look reports same'
}

t_40_35() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  : >"$CA_ST/pf_off"
  local out rc=0
  out=$(ug_firewall_clear 2>&1) || rc=$?
  assert_eq 0 "$rc" 'clear with pf off exits 0'
  assert_contains 'pf is disabled; anchor com.apple/opt-underground still shows:' "$out" 'clear reads and reports the anchor while pf is off'
  assert_contains '8378' "$out" 'clear reports the rule it saw'
  [[ $out != *'not loaded'* ]] || fail 'clear must not claim not loaded without looking'
  : >"$CA_T/empty"
  CA_STATE=$CA_ST CA_FS=$CA_FS "$CA_B/pfctl" -q -a com.apple/opt-underground -f "$CA_T/empty"
  out=$(ug_firewall_clear 2>&1) || rc=$?
  assert_eq 0 "$rc" 'clear of an empty anchor exits 0'
  assert_contains 'has no rules' "$out" 'clear reports an empty anchor'
}

t_40_36() {
  ca_fixture
  local sock=/tmp/ug-40.36-$$.sock
  rm -f -- "$sock"
  /usr/bin/ruby -rsocket -e 's=UNIXServer.new(ARGV[0]); s.close' "$sock" || fail 'cannot make a socket'
  printf 'ssh_auth_sock\t%s\n' "$sock" >>"$CA_ROOT/values"
  ca_root install
  assert_eq 0 "$CA_RC" "install with SSH_AUTH_SOCK succeeds ($(<"$CA_ERR"))"
  local log; log=$(<"$CA_ST/sudo.log")
  assert_contains 'ssh-keygen -y -P' "$log" 'the key passphrase is checked with ssh-keygen -y -P empty'
  assert_contains "-f ${CA_KEY%.pub}" "$log" 'the key passphrase check names the private key'
  assert_contains "SSH_AUTH_SOCK=$sock" "$log" 'SSH_AUTH_SOCK is passed to ssh'
  assert_contains "IdentityAgent=$sock" "$log" 'the socket is given as IdentityAgent'
  ca_fixture
  local sbin=$CA_T/sudo-bin arch=$CA_T/arch rc=0
  mkdir -p "$sbin" "$arch"
  cat >"$sbin/sudo" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$CA_STATE/sudo.args"
cat >"$CA_STATE/stdin.tar"
printf 'PASS\n'
exit 0
SH
  chmod +x "$sbin/sudo"
  ca_cli_copy "$CA_T/core" "$sbin:$CA_B"
  printf 'not a socket\n' >"$CA_T/not.sock"
  SSH_AUTH_SOCK=$CA_T/not.sock PATH="$sbin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/core/bin/ug-setup" --config "$CA_CONFIG" >/dev/null 2>&1 || true
  tar -xf "$CA_STATE/stdin.tar" -C "$arch" || fail 'cannot read the staged archive'
  [[ $(<"$arch/values") != *ssh_auth_sock* ]] || fail 'a regular file is not passed as SSH_AUTH_SOCK'
  rm -rf -- "$arch"; mkdir "$arch"
  SSH_AUTH_SOCK=$sock PATH="$sbin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/core/bin/ug-setup" --config "$CA_CONFIG" >/dev/null 2>&1 || true
  tar -xf "$CA_STATE/stdin.tar" -C "$arch" || fail 'cannot read the second staged archive'
  assert_contains "ssh_auth_sock	$sock" "$(<"$arch/values")" 'a socket of the owner is passed through'
  rm -f -- "$sock"
}

t_40_45() {
  ca_fixture
  : >"$CA_ST/dseditgroup_corrupt_group"
  ca_root install
  assert_eq 1 "$CA_RC" 'a corrupted group edit fails the install'
  assert_eq 'FAIL ssh-group' "$(tail -n 1 "$CA_OUT")" 'the last line names the ssh group step'
  assert_contains 'unexpected membership or attributes' "$(<"$CA_ERR")" 'the group change refusal is clear'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u].uniq.sort && g["NestedGroups"]==["NESTED-UUID"] && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}"].uniq.sort' "$CA_ST/dscl.json" || fail 'the group attributes are restored after a corrupt add'
  assert_contains '-create /Groups/com.apple.access_ssh GroupMembership ugagent' "$(<"$CA_ST/dscl.log")" 'restore uses dscl -create'
  ca_assert_gone
  ca_fixture
  : >"$CA_ST/dseditgroup_drop_live"
  ca_root install
  assert_eq 1 "$CA_RC" 'losing live user access fails the install'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].include?("ugagent") && g["GroupMembers"].include?("GUID-ugagent")' "$CA_ST/dscl.json" || fail 'lost live membership is restored'
  ca_assert_gone
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds before remove restore ($(<"$CA_ERR"))"
  : >"$CA_ST/dseditgroup_corrupt_group"
  ca_root remove
  assert_eq 1 "$CA_RC" 'a corrupted group edit during remove fails'
  assert_eq 'FAIL remove' "$(tail -n 1 "$CA_OUT")" 'the remove failure is named'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); n=ENV.fetch("CA_NAME"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u,n].uniq.sort && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}","GUID-#{n}"].uniq.sort && g["NestedGroups"]==["NESTED-UUID"]' "$CA_ST/dscl.json" || fail 'the group attributes are restored after a corrupt remove'
  rm -f -- "$CA_ST/dseditgroup_corrupt_group"
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds after the restored group ($(<"$CA_ERR"))"
  ca_assert_gone
}

t_40_46() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds before the restore test ($(<"$CA_ERR"))"
  rmdir "$CA_FS/Users/$CA_NAME" || fail 'cannot remove the empty home'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; n=ENV.fetch("CA_NAME"); d=JSON.parse(File.read(p)); d["users"].delete(n); g=d["groups"]["com.apple.access_ssh"]; g["members"].delete(n); (g["GroupMembers"]||=[]).delete("GUID-#{n}"); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json"
  printf 'fail\n' >"$CA_ST/ssh_login"
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed restore fails the run'
  assert_eq 'FAIL proof' "$(tail -n 1 "$CA_OUT")" 'the last line names the proof'
  ug_user_exists "$CA_NAME" && fail 'the restored user is taken back'
  [[ ! -e $CA_FS/Users/$CA_NAME ]] || fail 'the restored home is taken back'
  ug_ssh_group_member "$CA_NAME" && fail 'the restored group member is taken back'
  [[ -e $CA_FS/opt/underground/authorized_keys/$CA_NAME && -e $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf && -e $CA_FS/opt/underground/pf.conf ]] || fail 'pre-existing files stay after a failed restore'
  [[ -n $(ug_pf_anchor_rules "$ug_anchor") ]] || fail 'the pre-existing anchor stays after a failed restore'
}

t_40_37() {
  ca_fixture
  : >"$CA_ST/ssh_key_pass"
  printf 'pass\n' >"$CA_ST/ssh_login"
  ug_has_tty() { return 0; }
  ca_root install
  assert_eq 0 "$CA_RC" "interactive passphrase login succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the interactive login run ends PASS'
  assert_contains 'type it once on this terminal' "$(<"$CA_ERR")" 'the terminal prompt is announced'
  assert_contains 'real: login ok [PASS]' "$(<"$CA_OUT")" 'the interactive login is marked passed'
}

t_40_38() {
  ca_fixture
  assert_eq '# shellcheck shell=bash' "$(head -1 "$UG_REPO_ROOT/core/lib/live.bash")" 'live.bash starts with the shellcheck directive'
  assert_contains 'ug_kinds=(folder user home keys sshfile groupmember pfconf anchor)' "$(<"$UG_REPO_ROOT/core/lib/plan.bash")" 'one list drives plan, record, take-back and removal'
  local out rc=0
  out=$(ca_cli help exits 2>&1) || rc=$?
  assert_eq 0 "$rc" 'help exits succeeds'
  assert_contains 'open|76|' "$out" 'help exits lists the open code'
}

t_40_39() {
  ca_fixture
  : >"$CA_ST/ssh_key_pass"
  printf 'pass\n' >"$CA_ST/ssh_login"
  CA_OUT=$CA_T/out; CA_ERR=$CA_T/err; CA_RC=0
  ( ug_root_main prove ) >"$CA_OUT" 2>"$CA_ERR" || CA_RC=$?
  assert_eq 76 "$CA_RC" 'prove with an open step exits 76'
  assert_eq STEP "$(awk 'NR==1 { print $1 }' "$CA_OUT")" 'prove still prints the table'
  assert_eq 'OPEN ssh-login' "$(tail -n 1 "$CA_OUT")" 'prove ends with OPEN and the step'
  [[ $(<"$CA_OUT") == *'ssh login'*'OPEN'* ]] || fail 'the table marks the ssh login step open'
  [[ -d $CA_FS/Users/$CA_NAME && -f $CA_FS/opt/underground/record ]] || fail 'an open prove leaves the second install in place'
}

t_40_40() {
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; n=ENV.fetch("CA_NAME"); d=JSON.parse(File.read(p)); d["users"][n]["Password"]="********"; File.write(p,JSON.generate(d))' "$CA_ST/dscl.json"
  ca_root install
  assert_eq 1 "$CA_RC" 'a real password shown as ******** fails the proof'
  assert_eq 'FAIL proof' "$(tail -n 1 "$CA_OUT")" 'the last line names the proof'
  assert_contains 'password=set' "$(<"$CA_OUT")" 'the masked password is not treated as locked'
  [[ -d $CA_FS/Users/$CA_NAME && -d $CA_FS/opt/underground ]] || fail 'a failed reinstall keeps the existing account folder'
  [[ -e $CA_FS/opt/underground/authorized_keys/$CA_NAME && -e $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf && -e $CA_FS/opt/underground/pf.conf ]] || fail 'a failed reinstall keeps pre-existing files'
  [[ -n $(ug_pf_anchor_rules "$ug_anchor") ]] || fail 'a failed reinstall keeps the pre-existing anchor'
}

t_40_41() {
  ca_fixture
  ca_load_config
  ug_live_snapshot "$CA_T/before" || fail 'cannot snapshot before install'
  assert_contains 'nested NESTED-UUID' "$(<"$CA_T/before")" 'the snapshot has NestedGroups'
  assert_contains 'gmember GUID-ugagent' "$(<"$CA_T/before")" 'the snapshot has GroupMembers'
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  ug_live_snapshot "$CA_T/after" || fail 'cannot snapshot after install'
  assert_contains "gmember GUID-$CA_NAME" "$(<"$CA_T/after")" 'the new user UUID is in GroupMembers'
  assert_contains "userguid $CA_NAME GUID-$CA_NAME" "$(<"$CA_T/after")" 'the snapshot records the new GUID'
  local out rc=0
  out=$(ug_live_compare "$CA_T/before" "$CA_T/after") || rc=$?
  assert_eq 0 "$rc" "only the new user UUID is ignored ($out)"
  printf 'userguid other OTHER-GUID\n' >>"$CA_T/after"
  rc=0; out=$(ug_live_compare "$CA_T/before" "$CA_T/after") || rc=$?
  assert_eq 1 "$rc" 'a userguid line of another user is not ignored'
  assert_contains 'userguid other OTHER-GUID' "$out" 'the other user GUID difference is shown'
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds ($(<"$CA_ERR"))"
  local count
  count=$(awk '/checkmember -m ugagent com.apple.access_ssh/ { n++ } END { print n+0 }' "$CA_ST/dscl.log")
  if [[ $CA_USER == ugagent ]]; then (( count >= 8 )) || fail "owner/live membership was not checked after add and remove ($count)"; else
    (( count >= 4 )) || fail "live membership was not checked after add and remove ($count)"
    awk -v u="$CA_USER" '$0 ~ ("checkmember -m " u " com.apple.access_ssh") { n++ } END { exit !(n >= 4) }' "$CA_ST/dscl.log" || fail 'owner membership was not checked after add and remove'
  fi
}

t_40_42() {
  ca_fixture
  ca_load_config
  local data=$CA_FS$CA_HOME/.local/share/underground
  mkdir -p "$data/fetched" "$CA_FS$CA_HOME/.local/bin" "$CA_FS/Library/Underground/ssh"
  printf 'f\n' >"$data/fetched/a"; printf 'd\n' >"$data/delivered"; printf 'c\n' >"$data/config-checked"; printf 't\n' >"$data/tools-69-since"
  printf 'bin\n' >"$CA_FS$CA_HOME/.local/bin/tool"; printf 'ssh\n' >"$CA_FS/Library/Underground/ssh/file"
  mkfifo "$data/pipe" || fail 'cannot make a fifo'
  ug_live_snapshot "$CA_T/s" || fail 'snapshot with a fifo must not fail'
  local text; text=$(<"$CA_T/s")
  assert_contains "moving	fetched/a" "$text" 'fetched files are moving'
  assert_contains "moving	delivered" "$text" 'delivered is moving'
  assert_contains "moving	config-checked" "$text" 'config-checked is moving'
  assert_contains "moving	tools-69-since" "$text" 'tools-69-since is moving'
  assert_contains 'bin tool hash=' "$text" 'the owner .local/bin is included'
  assert_contains 'ssh file hash=' "$text" 'the live ssh folder is included'
  assert_contains "special	pipe	-" "$text" 'a fifo is recorded without hashing it'
}

t_40_43() {
  ca_fixture
  ca_load_config
  ug_folder_make "$cfg_folder" || fail 'cannot make the atomic folder'
  [[ -d $CA_FS/opt/underground && ! -L $CA_FS/opt/underground ]] || fail 'the folder is not a plain folder'
  assert_eq 'folder /opt/underground' "$(<"$CA_FS/opt/underground/record")" 'the folder starts with its record'
  assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/record")" 'the initial record is root-read-only mode 444'
  assert_eq underground "$(ls -A "$CA_FS/opt")" 'the atomic rename leaves no temporary sibling'
  ug_folder_undo "$cfg_folder" || fail 'cannot undo the folder'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'folder undo removes the folder'
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds ($(<"$CA_ERR"))"
  assert_eq 'folder /opt/underground' "$(awk 'NR==1 { print }' "$CA_FS/opt/underground/record")" 'the record starts with folder'
  assert_eq underground "$(ls -A "$CA_FS/opt")" 'install leaves no temporary sibling'
}

t_40_48() {
  local rc=0 ug_user_wait=1
  ca_fixture
  ca_load_config
  : >"$CA_ST/id_late"
  ug_user_make "$CA_NAME" 505 || fail 'the user is made'
  ug_user_visible "$CA_NAME" 505 2>"$CA_T/late.err" || rc=$?
  assert_eq 1 "$rc" 'a user that the system never shows is a failure'
  assert_contains "does not show the new user $CA_NAME" "$(<"$CA_T/late.err")" 'the message names the user'
  rm -f -- "$CA_ST/id_late"
  ug_user_visible "$CA_NAME" 505 || fail 'a visible user passes'
  ug_walls_check || fail 'closed walls pass'
  : >"$CA_ST/sudo_fail"
  rc=0; ug_walls_check 2>"$CA_T/wall.err" || rc=$?
  assert_eq 1 "$rc" 'a wall that could not be tested does not pass'
  assert_contains "cannot run a command as $CA_NAME" "$(<"$CA_T/wall.err")" 'the message says that the wall was not tested'
}

t_40_49() {
  local rc=0 out
  ca_fixture
  ca_load_config
  printf 'NestedGroups\n' >"$CA_ST/dscl_fail_read"
  rc=0; ug_ssh_group_add "$CA_NAME" 2>"$CA_T/read.err" || rc=$?
  assert_eq 1 "$rc" 'a one-shot failed dscl attribute read stops the group add'
  [[ ! -e $CA_ST/dscl_fail_read ]] || fail 'the one-shot read failure was not used during add'
  if grep -Eq '^(\. -(create|delete) /Groups/|dseditgroup -o edit)' "$CA_ST/dscl.log"; then fail 'a failed group add read makes no group edits'; fi
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u].uniq.sort && g["NestedGroups"]==["NESTED-UUID"] && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}"].uniq.sort' "$CA_ST/dscl.json" || fail 'all three group attributes remain intact after a failed add read'

  ca_fixture
  ca_load_config
  ug_user_make "$CA_NAME" 505 || fail 'the user is made for the remove test'
  ug_ssh_group_add "$CA_NAME" || fail 'the group add before the remove test works'
  ug_ssh_group_member "$CA_NAME" || fail "$CA_NAME is in the group before remove"
  : >"$CA_ST/dscl.log"
  printf 'NestedGroups\n' >"$CA_ST/dscl_fail_read"
  rc=0; ug_ssh_group_remove "$CA_NAME" 2>"$CA_T/read.err" || rc=$?
  assert_eq 1 "$rc" 'a one-shot failed dscl attribute read stops the group remove'
  [[ ! -e $CA_ST/dscl_fail_read ]] || fail 'the one-shot read failure was not used during remove'
  if grep -Eq '^(\. -(create|delete) /Groups/|dseditgroup -o edit)' "$CA_ST/dscl.log"; then fail 'a failed group remove read makes no group edits'; fi
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); n=ENV.fetch("CA_NAME"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u,n].uniq.sort && g["NestedGroups"]==["NESTED-UUID"] && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}","GUID-#{n}"].uniq.sort' "$CA_ST/dscl.json" || fail 'all three group attributes remain intact after a failed remove read'

  ca_fixture
  ca_load_config
  ug_user_make "$CA_NAME" 505 || fail 'the user is made for the missing attribute test'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["groups"]["com.apple.access_ssh"].delete("NestedGroups"); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json" || fail 'cannot remove NestedGroups from the group fixture'
  rc=0; out=$(dscl . -read /Groups/com.apple.access_ssh NestedGroups 2>&1) || rc=$?
  assert_eq 0 "$rc" 'reading a missing group attribute exits 0'
  assert_eq 'No such key: NestedGroups' "$out" 'the missing attribute read says no such key'
  ug_ssh_group_add "$CA_NAME" || fail 'group add works when NestedGroups is missing'
  ug_ssh_group_remove "$CA_NAME" || fail 'group remove works when NestedGroups is missing'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u].uniq.sort && !g.key?("NestedGroups") && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}"].uniq.sort' "$CA_ST/dscl.json" || fail 'a missing NestedGroups stays missing after add and remove'

  ca_fixture
  ca_load_config
  printf 'NestedGroups\n' >"$CA_ST/dscl_malformed_read"
  rc=0; ug_ssh_group_add "$CA_NAME" 2>"$CA_T/read.err" || rc=$?
  assert_eq 1 "$rc" 'a malformed dscl attribute read stops the group add'
  [[ ! -e $CA_ST/dscl_malformed_read ]] || fail 'the malformed read was not used during add'
  if grep -Eq '^(\. -(create|delete) /Groups/|dseditgroup -o edit)' "$CA_ST/dscl.log"; then fail 'a malformed add read makes no group edits'; fi
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u].uniq.sort && g["NestedGroups"]==["NESTED-UUID"] && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}"].uniq.sort' "$CA_ST/dscl.json" || fail 'all three group attributes remain intact after a malformed add read'

  ca_fixture
  ca_load_config
  ug_user_make "$CA_NAME" 505 || fail 'the user is made for the malformed remove test'
  ug_ssh_group_add "$CA_NAME" || fail 'the group add before the malformed remove test works'
  : >"$CA_ST/dscl.log"
  printf 'NestedGroups\n' >"$CA_ST/dscl_malformed_read"
  rc=0; ug_ssh_group_remove "$CA_NAME" 2>"$CA_T/read.err" || rc=$?
  assert_eq 1 "$rc" 'a malformed dscl attribute read stops the group remove'
  [[ ! -e $CA_ST/dscl_malformed_read ]] || fail 'the malformed read was not used during remove'
  if grep -Eq '^(\. -(create|delete) /Groups/|dseditgroup -o edit)' "$CA_ST/dscl.log"; then fail 'a malformed remove read makes no group edits'; fi
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); u=ENV.fetch("CA_USER"); n=ENV.fetch("CA_NAME"); g=d["groups"]["com.apple.access_ssh"]; exit 1 unless g["members"].sort==["ugagent",u,n].uniq.sort && g["NestedGroups"]==["NESTED-UUID"] && g["GroupMembers"].sort==["GUID-ugagent","GUID-#{u}","GUID-#{n}"].uniq.sort' "$CA_ST/dscl.json" || fail 'all three group attributes remain intact after a malformed remove read'
}

# The real pfctl lists the parent com.apple, prints "keep state", and may fail on a missing anchor.
t_40_47() {
  local all rc=0
  ca_fixture
  ca_load_config
  ug_plan_build
  assert_contains 'com.apple' "$(ug_pf_anchors)" 'the parent of macOS is listed'
  all=$(printf '%s\n' ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"})
  [[ $all != *'existing anchor'* ]] || fail "the parent anchor of macOS is no conflict: $all"
  assert_eq '' "$(ug_pf_anchor_rules com.apple/missing)" 'a missing anchor holds no rules'
  ug_pf_anchor_rules com.apple/missing || fail 'a missing anchor is no read failure'
  assert_eq 'pass in quick proto udp from any to any port 8378' "$(printf 'pass in quick proto udp from any to any port = 8378 keep state\n' | ug_pf_normalize)" 'the form of the real pfctl equals our rule'
  assert_eq 'pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22' "$(printf 'pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port = 22 flags S/SA keep state\n' | ug_pf_normalize)" 'real pfctl adds TCP flags to a pass rule; they are not part of our rule'
  assert_eq 'pass in quick on lo0 all' "$(printf 'pass in quick on lo0 all flags S/SA keep state\n' | ug_pf_normalize)" 'real pfctl adds TCP flags to a pass-all rule'
  assert_eq 'block return in quick all' "$(printf 'block return in quick all\n' | ug_pf_normalize)" 'a block rule is printed as written'
  : >"$CA_ST/pf_list_fail"
  if ug_pf_anchor_rules com.apple/missing; then fail 'an unreadable list is a read failure'; fi
  ug_root_preflight >"$CA_T/list.out" 2>&1 || rc=$?
  assert_eq 1 "$rc" 'an unreadable anchor list stops the run'
  assert_contains 'cannot read the pf anchors' "$(<"$CA_T/list.out")" 'the message names the anchor list'
}

t_40_44() {
  ca_fixture
  ca_load_config
  local zw rc=0 out err
  zw=$(printf '\342\200\213')
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/under%sground\n  login_keys:\n    - %s\n' "$CA_NAME" "$CA_USER" "$zw" "$CA_KEY" >"$CA_CONFIG"
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 78 "$rc" 'a Unicode format character in a setting is refused'
  assert_contains 'control character' "$ug_config_error" 'the Unicode format character message is clear'
  printf 'ssh-ed25519 AAAA\001 test@example\n' >"$CA_T/badkey"
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\n' "$CA_NAME" "$CA_USER" "$CA_T/badkey" >"$CA_CONFIG"
  rc=0; ug_config_load "$CA_CONFIG" 2>/dev/null || rc=$?
  assert_eq 78 "$rc" 'a control character on a public key line is refused'
  assert_contains 'not an ssh public key' "$ug_config_error" 'the public key control message is clear'
  printf 'ssh-ed25519 AAAA\001 test@example\n' >"$CA_ROOT/keys"
  rc=0; ug_root_load_values 2>"$CA_T/rootkey.err" || rc=$?
  assert_eq 1 "$rc" 'root values refuse a control character in the key file'
  ca_config_default
  ca_load_config
  local pd=/tmp/ug44-$$ s1=/tmp/ug44=$$.sock s2="/tmp/ug44 $$.sock"
  rm -rf -- "$pd" "$s1" "$s2"
  mkdir "$pd"; chmod 777 "$pd"
  /usr/bin/ruby -rsocket -e 's=UNIXServer.new(ARGV[0]); s.close' "$pd/sock" || fail 'cannot make a socket'
  ug_sock_ok "$pd/sock" && fail 'a non-sticky writable parent is refused'
  chmod 1777 "$pd"; ug_sock_ok "$pd/sock" || fail 'a sticky writable parent is accepted'
  chmod 755 "$pd"; ug_sock_ok "$pd/sock" || fail 'an owner directory is accepted'
  /usr/bin/ruby -rsocket -e 's=UNIXServer.new(ARGV[0]); s.close' "$s1" || fail 'cannot make the = socket'
  ug_sock_ok "$s1" && fail 'a socket path with = is refused'
  /usr/bin/ruby -rsocket -e 's=UNIXServer.new(ARGV[0]); s.close' "$s2" || fail 'cannot make the space socket'
  ug_sock_ok "$s2" && fail 'a socket path with whitespace is refused'
  rm -rf -- "$pd" "$s1" "$s2"
  mkdir -p "$CA_T/treewrap"
  ca_cli_copy "$CA_T/treewrap/core" "$CA_B"
  chmod g+w "$CA_T/treewrap/core/lib/config.rb"
  rc=0; PATH="$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/treewrap/core/bin/ug-setup" --config "$CA_CONFIG" --check >/dev/null 2>"$CA_T/tree.err" || rc=$?
  assert_eq 77 "$rc" 'a group-writable core tree is refused'
  assert_contains 'writable by group or others' "$(<"$CA_T/tree.err")" 'the writable tree refusal is clear'
  mkdir -p "$CA_T/symwrap"; ca_cli_copy "$CA_T/symwrap/core" "$CA_B"
  ln -s ../lib/config.rb "$CA_T/symwrap/core/bin/link"
  rc=0; PATH="$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/symwrap/core/bin/ug-setup" --config "$CA_CONFIG" --check >/dev/null 2>"$CA_T/sym.err" || rc=$?
  assert_eq 77 "$rc" 'a symlink inside the core tree is refused'
  assert_contains 'is a symlink' "$(<"$CA_T/sym.err")" 'the symlink refusal names the reason'
  mkdir -p "$CA_T/badparent"; chmod 777 "$CA_T/badparent"; ca_cli_copy "$CA_T/badparent/core" "$CA_B"
  rc=0; PATH="$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/badparent/core/bin/ug-setup" --config "$CA_CONFIG" --check >/dev/null 2>"$CA_T/par.err" || rc=$?
  assert_eq 77 "$rc" 'a writable parent folder is refused'
  assert_contains 'writable by group or others' "$(<"$CA_T/par.err")" 'the writable parent refusal is clear'
  mkdir -p "$CA_T/stickyparent"; chmod 1777 "$CA_T/stickyparent"; ca_cli_copy "$CA_T/stickyparent/core" "$CA_B"
  rc=0; PATH="$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$CA_T/stickyparent/core/bin/ug-setup" --config "$CA_CONFIG" --check >/dev/null 2>"$CA_T/sticky.err" || rc=$?
  assert_eq 0 "$rc" "a sticky parent like /tmp is allowed ($(<"$CA_T/sticky.err"))"
  assert_contains 'PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH' "$(<"$UG_REPO_ROOT/core/bin/ug-setup")" 'owner PATH is fixed before staging'
  assert_contains "trap 'fwd QUIT' QUIT" "$(<"$UG_REPO_ROOT/core/bin/ug-setup")" 'bootstrap traps QUIT'
}

t_40_50() {
  local rc=0 out err
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e '
    p = ARGV[0]
    d = JSON.parse(File.read(p))
    d["users"]["stranger"] = {"UniqueID"=>"7001", "NFSHomeDirectory"=>"/var/empty", "PrimaryGroupID"=>"20", "UserShell"=>"/usr/bin/false", "Password"=>"*", "IsHidden"=>"1", "GeneratedUID"=>"GUID-stranger"}
    d["users"]["pad"] = {"UniqueID"=>"7000", "NFSHomeDirectory"=>"/var/empty", "PrimaryGroupID"=>"20", "UserShell"=>"/usr/bin/false", "Password"=>"*", "IsHidden"=>"1", "GeneratedUID"=>"GUID-pad"}
    d["groups"]["strangergrp"] = {"members"=>[], "GroupMembers"=>[], "NestedGroups"=>[], "PrimaryGroupID"=>"7001", "GeneratedUID"=>"GUID-strangergrp"}
    File.write(p, JSON.generate(d))
  ' "$CA_ST/dscl.json"
  printf 'stranger\n' >"$CA_ST/dscl_list_hide"
  out=$CA_T/out; err=$CA_T/err
  ca_cli --config "$CA_CONFIG" --check >"$out" 2>"$err" || rc=$?
  assert_eq 77 "$rc" 'a planned uid held by another local user is refused'
  assert_contains 'identity number already used' "$(<"$err")" 'the identity refusal names the collision'
  assert_contains 'choose another identity' "$(<"$err")" 'the identity refusal says to choose another identity'
  [[ ! -e $CA_ST/dscl.log || -z $(grep -E -- '-(create|delete) /Users/|dscl .* -create /Users/' "$CA_ST/dscl.log" 2>/dev/null) ]] || fail 'the identity refusal created a user'
  ca_root install
  assert_eq 77 "$CA_RC" "the root install refuses the colliding uid ($(<"$CA_ERR"))"
  assert_contains 'identity number already used' "$(<"$CA_ERR")" 'the root install names the colliding identity'
  [[ ! -e $CA_FS/opt/underground && ! -e $CA_FS/Users/$CA_NAME ]] || fail 'the identity refusal left files behind'
  ug_user_exists "$CA_NAME" && fail 'the identity refusal created the account'
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e '
    p = ARGV[0]
    d = JSON.parse(File.read(p))
    d["groups"]["strangergrp"] = {"members"=>[], "GroupMembers"=>[], "NestedGroups"=>[], "PrimaryGroupID"=>"7001", "GeneratedUID"=>"GUID-strangergrp"}
    File.write(p, JSON.generate(d))
  ' "$CA_ST/dscl.json"
  rc=0; err=$CA_T/gid.err
  ug_stage_group_make 7001 2>"$err" || rc=$?
  assert_eq 1 "$rc" 'a planned stage gid held by another local group is refused'
  assert_contains 'identity number already used' "$(<"$err")" 'the stage gid refusal names the collision'
  assert_contains 'choose another identity' "$(<"$err")" 'the stage gid refusal says to choose another identity'
  if ug_group_exists _ugstage; then fail 'the refused stage group was created'; fi
}

t_40_51() {
  local all user before
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e '
    p = ARGV[0]
    d = JSON.parse(File.read(p))
    d["users"][ARGV[1]] = {"UniqueID"=>"503", "NFSHomeDirectory"=>"/Users/#{ARGV[1]}", "PrimaryGroupID"=>"20", "UserShell"=>"/bin/zsh", "Password"=>"*", "IsHidden"=>"1", "GeneratedUID"=>"GUID-#{ARGV[1]}", "RealName"=>"Existing Agent"}
    File.write(p, JSON.generate(d))
  ' "$CA_ST/dscl.json" "$CA_NAME"
  mkdir "$CA_FS/opt/underground"
  chmod 755 "$CA_FS/opt/underground"
  printf 'folder /opt/underground\nuser %s 503\nhome /Users/%s\n' "$CA_NAME" "$CA_NAME" >"$CA_FS/opt/underground/record"
  chmod 444 "$CA_FS/opt/underground/record"
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'a matching existing account is not refused'
  ca_root install
  assert_eq 0 "$CA_RC" "the install with a matching existing account succeeds ($(<"$CA_ERR"))"
  user=$(/usr/bin/ruby -rjson -e 'u=JSON.parse(File.read(ARGV[0]))["users"][ARGV[1]]; puts "#{u && u["UniqueID"]} #{u && u["RealName"]}"' "$CA_ST/dscl.json" "$CA_NAME")
  assert_eq '503 Existing Agent' "$user" 'the existing account keeps its uid and name'
  if grep -qF -- "-create /Users/$CA_NAME" "$CA_ST/dscl.log"; then fail 'the matching install recreated the account'; fi
  if grep -qF -- "-delete /Users/$CA_NAME" "$CA_ST/dscl.log"; then fail 'the matching install deleted the account'; fi
  ca_fixture
  ca_load_config
  /usr/bin/ruby -rjson -e '
    p = ARGV[0]
    d = JSON.parse(File.read(p))
    d["users"][ARGV[1]] = {"UniqueID"=>"503", "NFSHomeDirectory"=>"/Users/#{ARGV[1]}", "PrimaryGroupID"=>"20", "UserShell"=>"/bin/zsh", "Password"=>"*", "IsHidden"=>"1", "GeneratedUID"=>"GUID-#{ARGV[1]}", "RealName"=>"Existing Agent"}
    File.write(p, JSON.generate(d))
  ' "$CA_ST/dscl.json" "$CA_NAME"
  mkdir "$CA_FS/opt/underground"
  chmod 755 "$CA_FS/opt/underground"
  printf 'folder /opt/underground\nuser %s 504\nhome /Users/%s\n' "$CA_NAME" "$CA_NAME" >"$CA_FS/opt/underground/record"
  chmod 444 "$CA_FS/opt/underground/record"
  before=$(<"$CA_FS/opt/underground/record")
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing account with a different recorded uid is refused'
  all=$(printf '%s\n' ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"})
  assert_contains 'identity differs from the record' "$all" 'the mismatch refusal names the identity difference'
  assert_contains 'repair the mismatch without deleting the account' "$all" 'the mismatch refusal gives the non-destructive repair'
  assert_contains 'uid 503' "$all" 'the mismatch refusal names the existing uid'
  assert_contains 'uid 504' "$all" 'the mismatch refusal names the recorded uid'
  ca_root install
  assert_eq 77 "$CA_RC" "the root install refuses the mismatched uid ($(<"$CA_ERR"))"
  assert_contains 'identity differs from the record' "$(<"$CA_ERR")" 'the root install names the identity difference'
  assert_contains 'repair the mismatch without deleting the account' "$(<"$CA_ERR")" 'the root install gives the non-destructive repair'
  user=$(/usr/bin/ruby -rjson -e 'u=JSON.parse(File.read(ARGV[0]))["users"][ARGV[1]]; puts "#{u && u["UniqueID"]} #{u && u["RealName"]}"' "$CA_ST/dscl.json" "$CA_NAME")
  assert_eq '503 Existing Agent' "$user" 'the refused install leaves the existing account unchanged'
  if grep -qF -- "-create /Users/$CA_NAME" "$CA_ST/dscl.log"; then fail 'the refused install created the account'; fi
  if grep -qF -- "-delete /Users/$CA_NAME" "$CA_ST/dscl.log"; then fail 'the refused install deleted the account'; fi
  [[ ! -e $CA_FS/Users/$CA_NAME ]] || fail 'the refused install created a home'
  [[ ! -e $CA_FS/opt/underground/authorized_keys ]] || fail 'the refused install wrote the key folder'
  assert_eq "$before" "$(<"$CA_FS/opt/underground/record")" 'the refused install leaves the record unchanged'
}

t_40_52() {
  ca_fixture
  local rc=0 out err=$CA_T/err
  printf 'account:\n  name: %s\n  owner: %s\n  folder: ""\n  login_keys: [%s]\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CA_CONFIG"
  out=$(UG_CONFIG_SETUP=1 /usr/bin/ruby "$UG_REPO_ROOT/core/lib/config.rb" "$CA_CONFIG" 2>"$err") || rc=$?
  assert_eq 78 "$rc" 'an empty account folder is refused'
  assert_eq '' "$out" 'a refused config prints nothing on stdout'
  assert_contains 'account.folder is empty' "$(<"$err")" 'the refused empty folder is named'
}

t_40_53() {
  ca_fixture
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\n    - %s\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" "$CA_KEY" >"$CA_CONFIG"
  local rc=0
  ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 0 "$rc" "repeated login key files load ($ug_config_error)"
  assert_eq 1 "${#cfg_key_lines[@]}" 'a repeated login key file keeps one key line'
  assert_eq "$CA_KEY_LINE" "${cfg_key_lines[0]}" 'the kept login key line is the public key'
  assert_eq 2 "${#cfg_key_files[@]}" 'both login key file entries are kept'
}

t_40_54() {
  ca_fixture
  ca_load_config
  local all line loaded agent parent i
  printf '<plist/>\n' >"$CA_FS$CA_HOME/Library/LaunchAgents/underground.extra.plist"
  : >"$CA_ST/firewall_loaded"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'the loaded LaunchDaemon and extra LaunchAgent are refused'
  all=$(printf '%s\n' ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"})
  loaded=0
  agent=0
  i=0
  while IFS= read -r line; do
    i=$((i + 1))
    case $line in
      *'LaunchDaemon underground.firewall is loaded'*) loaded=$i ;;
      *'service file'*'underground.extra.plist'*) agent=$i ;;
    esac
  done <<<"$all"
  if (( loaded == 0 || agent == 0 || loaded > agent )); then
    fail 'the loaded LaunchDaemon refusal prints before the LaunchAgent service refusal'
  fi
  /bin/rm -f "$CA_ST/firewall_loaded"
  chmod 777 "$CA_FS/Library/LaunchDaemons"
  ug_plan_build
  all=$(printf '%s\n' ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"})
  parent=0
  agent=0
  i=0
  while IFS= read -r line; do
    i=$((i + 1))
    case $line in
      *'parent folder /Library/LaunchDaemons'*) parent=$i ;;
      *'service file'*'underground.extra.plist'*) agent=$i ;;
    esac
  done <<<"$all"
  if (( parent == 0 || agent == 0 || parent > agent )); then
    fail 'the LaunchDaemons parent refusal prints before the LaunchAgent service refusal'
  fi
}
