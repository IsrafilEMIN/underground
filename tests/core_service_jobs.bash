cj_scripts() {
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
  cat >"$SV_T/req.rb" <<'RUBY'
require 'json'
name, log, home, root, action = ARGV
action ||= 'apply'
if action == 'status'
  req = { 'format' => 1, 'user' => 'underground', 'owner' => 'owner', 'home' => home,
          'root' => root, 'store' => File.join(root, 'config'), 'action' => 'status', 'names' => [name] }
else
  spec = { 'name' => name, 'when_kind' => 'every', 'interval' => 60, 'calendar' => nil, 'log' => log }
  req = { 'format' => 1, 'user' => 'underground', 'owner' => 'owner', 'home' => home,
          'root' => root, 'store' => File.join(root, 'config'), 'action' => 'apply',
          'jobs' => { name => spec } }
end
puts JSON.generate(req)
RUBY
}

cj_request() {
  /usr/bin/ruby "$SV_T/req.rb" "$@"
}

cj_recv_run() {
  local req=$1
  CJ_OUT=$(/usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/recv.rb" "$req" 2>"$SV_T/recv.err") || fail "receiver crashed: $(<"$SV_T/recv.err")"
}

cj_receiver_walls_env() {
  export SV_AGENT_UID=4242 SV_RECEIVER_UID=4242 SV_NO_LIVE=1 SV_RECEIVER=1
  SV_OWNER_UID=$(id -u)
  export SV_OWNER_UID
  unset SV_FAKE_UID SV_OWNER_PW_HOME SV_LIVE_HOME
}

cj_receiver_walls_done() {
  unset SV_AGENT_UID SV_NO_LIVE SV_FAKE_UID SV_OWNER_UID SV_OWNER_PW_HOME SV_LIVE_HOME SV_RECEIVER SV_RECEIVER_UID
}

cj_receiver_fixture() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  cj_scripts
  cj_receiver_walls_env
}

cj_wrap_launchctl() {
  local real=$SV_B/launchctl
  [[ ! -e $SV_B/launchctl.real ]] || return 0
  mv "$real" "$SV_B/launchctl.real"
  cat >"$real" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = ENV.fetch('SV_STATE')
if ARGV[0] == 'bootstrap'
  plist = ARGV[2].to_s
  if File.file?(plist)
    log = File.read(plist)[/<key>StandardOutPath<\/key>\s*<string>([^<]*)<\/string>/, 1]
    if log && !Dir.exist?(File.dirname(log))
      File.open(File.join(st, 'missing_log_parent'), 'a') { |f| f.puts(log) }
    end
  end
end
if ARGV[0] == 'enable' && File.exist?(File.join(st, 'enable_fail'))
  File.open(File.join(st, 'launchctl.log'), 'a') { |f| f.puts(ARGV.join(' ')) }
  exit 1
end
exec(File.join(ENV.fetch('SV_B'), 'launchctl.real'), *ARGV)
RUBY
  chmod +x "$real"
}

t_50_35() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  cj_scripts
  cj_wrap_launchctl
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  [[ ! -e $SV_ST/missing_log_parent ]] || fail "owner bootstrap ran before the log folder existed: $(<"$SV_ST/missing_log_parent")"
  local p
  for p in "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground" \
    "$SV_OWNER_HOME/.local/state/underground/services"; do
    [[ -d $p && ! -L $p ]] || fail "owner log parent missing: $p"
    assert_eq 700 "$(stat -f '%Lp' "$p")" "owner log parent $p is private"
  done
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'owner plist missing after log preparation'
  cj_receiver_walls_env
  local log=$SV_AGENT_HOME/.local/state/underground/services/sub/one.log
  local req out
  req=$(cj_request one "$log" "$SV_AGENT_HOME" "$SV_ROOT" apply)
  cj_recv_run "$req"
  out=$CJ_OUT
  assert_eq true "$(printf '%s' "$out" | sv_jget ok)" "agent receiver accepted the job ($out)"
  [[ ! -e $SV_ST/missing_log_parent ]] || fail "agent bootstrap ran before the log folder existed: $(<"$SV_ST/missing_log_parent")"
  for p in "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" "$SV_AGENT_HOME/.local/state/underground" \
    "$SV_AGENT_HOME/.local/state/underground/services" "$SV_AGENT_HOME/.local/state/underground/services/sub"; do
    [[ -d $p && ! -L $p ]] || fail "agent log parent missing: $p"
    assert_eq 700 "$(stat -f '%Lp' "$p")" "agent log parent $p is private"
  done
  [[ -f $SV_AGENT_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'agent plist missing'
  cj_receiver_walls_done
}

t_50_36() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  cj_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one always owner)"
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  mkdir -p "$SV_T/elsewhere"
  ln -s "$SV_T/elsewhere" "$SV_OWNER_HOME/.local"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 77 "$(printf '%s' "$sv_engine_out" | sv_jget error code)" 'owner symlinked log parent is refused'
  assert_eq services-unsafe "$(printf '%s' "$sv_engine_out" | sv_jget error id)" 'owner log refusal id'
  [[ ! -e $plist ]] || fail 'unsafe owner log parent wrote a plist'
  assert_eq 0 "$(sv_launch_count bootstrap)" 'unsafe owner log parent did not bootstrap'
  rm -f "$SV_OWNER_HOME/.local"
  mkdir -p "$SV_OWNER_HOME/.local/state/underground/services"
  chmod 700 "$SV_OWNER_HOME/.local" "$SV_OWNER_HOME/.local/state" "$SV_OWNER_HOME/.local/state/underground"
  chmod 775 "$SV_OWNER_HOME/.local/state/underground/services"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 77 "$(printf '%s' "$sv_engine_out" | sv_jget error code)" 'owner writable log parent is refused'
  [[ ! -e $plist ]] || fail 'writable owner log parent wrote a plist'
  assert_eq 0 "$(sv_launch_count bootstrap)" 'writable owner log parent did not bootstrap'
  chmod 700 "$SV_OWNER_HOME/.local/state/underground/services"
  ln -s "$SV_T/elsewhere/one.log" "$SV_OWNER_HOME/.local/state/underground/services/one.log"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 77 "$(printf '%s' "$sv_engine_out" | sv_jget error code)" 'owner symlinked log file is refused'
  [[ ! -e $plist ]] || fail 'symlinked owner log file wrote a plist'
  cj_receiver_walls_env
  local log=$SV_AGENT_HOME/.local/state/underground/services/one.log
  local req out
  ln -s "$SV_T/elsewhere" "$SV_AGENT_HOME/.local"
  req=$(cj_request one "$log" "$SV_AGENT_HOME" "$SV_ROOT" apply)
  cj_recv_run "$req"
  out=$CJ_OUT
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" "agent symlinked log parent is refused ($out)"
  assert_eq unsafe_home "$(printf '%s' "$out" | sv_jget reason)" 'agent symlink refusal reason'
  [[ ! -e $SV_AGENT_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'agent symlink log parent wrote a plist'
  rm -f "$SV_AGENT_HOME/.local"
  mkdir -p "$SV_AGENT_HOME/.local/state/underground"
  chmod 700 "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" "$SV_AGENT_HOME/.local/state/underground"
  mkdir "$SV_AGENT_HOME/.local/state/underground/services"
  chmod 775 "$SV_AGENT_HOME/.local/state/underground/services"
  cj_recv_run "$req"
  out=$CJ_OUT
  assert_eq false "$(printf '%s' "$out" | sv_jget ok)" "agent writable log parent is refused ($out)"
  assert_eq unsafe_home "$(printf '%s' "$out" | sv_jget reason)" 'agent writable refusal reason'
  [[ ! -e $SV_AGENT_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'writable agent log parent wrote a plist'
  rm -rf "$SV_AGENT_HOME/.local"
  cj_receiver_walls_done
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' agent)"
  sed "s|@ST@|$SV_ST|g" >"$SV_B/ssh" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = '@ST@'
input = STDIN.read
File.open(File.join(st, 'ssh.log'), 'a') { |f| f.puts(input) }
begin
  req = JSON.parse(input)
rescue StandardError
  req = {}
end
if req['action'] == 'apply'
  out = { 'format' => 1, 'ok' => true, 'jobs' => {
    'one' => { 'state' => 'error', 'text' => 'INJECTED FREE TEXT' },
    'ghost' => { 'state' => 'error', 'text' => 'INJECTED GHOST' }
  } }
else
  out = { 'format' => 1, 'ok' => true, 'jobs' => {} }
end
STDOUT.write(JSON.generate(out))
RUBY
  chmod +x "$SV_B/ssh"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); p=d["problems"].find{|x| x["id"]=="service:one"}; puts (p && p["text"].include?("the service did not start") && !JSON.generate(d).include?("INJECTED") && d["problems"].none?{|x| x["id"].to_s.include?("ghost")}).to_s')" 'agent error text is generic and unknown names are ignored'
}

t_50_37() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  cj_scripts
  cj_wrap_launchctl
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  sv_engine_run "$SV_COMMIT" 'one'
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local uid target
  uid=$(id -u)
  target="user/$uid/underground.svc.one"
  cp "$plist" "$SV_T/one.old.plist"
  local boot0 enable0 out
  boot0=$(sv_launch_count 'bootstrap user/')
  enable0=$(sv_launch_count 'enable user/')
  : >"$SV_ST/print_error"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("launchd state could not be read")}.to_s')" 'print error fails closed with a service problem'
  cmp -s "$plist" "$SV_T/one.old.plist" || fail 'print error changed the plist'
  assert_eq "$boot0" "$(sv_launch_count 'bootstrap user/')" 'print error did not bootstrap'
  assert_eq "$enable0" "$(sv_launch_count 'enable user/')" 'print error did not enable'
  cat >"$SV_T/status.rb" <<'RUBY'
require 'json'
require 'services'
root = ENV['SV_ROOT']
cfg = { 'account' => { 'name' => 'underground', 'owner' => 'owner', 'folder' => root } }
engine = UG::Services::Engine.new(cfg, File.join(root, 'owner'), File.join(root, 'config'))
puts JSON.generate('job' => engine.job_status('one'), 'loaded' => engine.live_job_loaded?('one', 'owner'),
                   'info' => engine.live_job_info('one', 'owner'))
RUBY
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/status.rb" 2>"$SV_T/status.err") || fail "status crashed: $(<"$SV_T/status.err")"
  assert_eq true "$(printf '%s' "$out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts (d["job"]["loaded"].nil? && d["loaded"].nil? && d["info"]["loaded"].nil?).to_s')" 'owner job status reports loaded nil on print error'
  rm -f "$SV_ST/print_error"
  local sdir=$SV_OWNER_HOME/.local/state/underground/services
  printf '{"format":1,"name":"one","start_failed":true,"runs":1,"last_exit":0}\n' >"$sdir/one.json"
  chmod 600 "$sdir/one.json"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("the program could not start")}.to_s')" 'an owner start failure is reported immediately'
  rm -f "$sdir/one.json"
  : >"$SV_ST/bootout_fail"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][0]["when"]="every 120s"; d["services"][0]["interval"]=120; File.write(p, JSON.generate(d))' "$SV_DATA/services/$SV_COMMIT.json"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("could not be unloaded")}.to_s')" 'failed bootout fails closed before reload'
  cmp -s "$plist" "$SV_T/one.old.plist" || fail 'failed bootout changed the plist'
  assert_eq "$enable0" "$(sv_launch_count 'enable user/')" 'failed bootout did not enable'
  assert_eq "$boot0" "$(sv_launch_count 'bootstrap user/')" 'failed bootout did not bootstrap'
  [[ -f $SV_ST/loaded/user_${uid}_underground_svc_one ]] || fail 'failed bootout lost the loaded job'
  rm -f "$SV_ST/bootout_fail"
  : >"$SV_ST/enable_fail"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("could not be enabled")}.to_s')" 'failed enable fails closed before reload'
  cmp -s "$plist" "$SV_T/one.old.plist" || fail 'failed enable did not restore the old plist'
  [[ -f $SV_ST/loaded/user_${uid}_underground_svc_one ]] || fail 'failed enable did not restore the old loaded job'
  local bline eline
  bline=$(grep -n -x -F -- "bootout $target" "$SV_ST/launchctl.log" | tail -1 | cut -d: -f1)
  eline=$(grep -n -x -F -- "enable $target" "$SV_ST/launchctl.log" | tail -1 | cut -d: -f1)
  [[ -n $bline && -n $eline && $bline -lt $eline ]] || fail 'bootout was not checked before enable'
  rm -f "$SV_ST/enable_fail"
  sv_engine_run "$SV_COMMIT" 'one'
  grep -q '<integer>120</integer>' "$plist" || fail 'reload did not write the new schedule'
  [[ -f $SV_ST/loaded/user_${uid}_underground_svc_one ]] || fail 'reload did not load the service'
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].length')" 'good reload has no service problem'
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' agent)"
  sv_engine_run "$SV_COMMIT" ''
  sed "s|@ST@|$SV_ST|g" >"$SV_B/ssh" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = '@ST@'
begin
  req = JSON.parse(STDIN.read)
rescue StandardError
  req = {}
end
if req['action'] == 'status'
  jobs = {}
  unless File.exist?(File.join(st, 'status_missing'))
    (req['names'] || []).each do |name|
      jobs[name] = if File.exist?(File.join(st, 'status_absent'))
                     { 'loaded' => false, 'pid' => nil, 'state' => nil, 'runs' => 0, 'last_exit' => nil }
                   else
                     item = { 'loaded' => true, 'state' => 'running', 'pid' => 99, 'runs' => 1, 'last_exit' => 0 }
                     item['start_failed'] = true if File.exist?(File.join(st, 'status_start_failed'))
                     item
                   end
    end
  end
  out = { 'format' => 1, 'ok' => true, 'jobs' => jobs }
else
  out = { 'format' => 1, 'ok' => true, 'jobs' => {} }
  (req['jobs'] || {}).each_key { |name| out['jobs'][name] = { 'state' => 'ok', 'text' => 'loaded' } }
end
STDOUT.write(JSON.generate(out))
RUBY
  chmod +x "$SV_B/ssh"
  : >"$SV_ST/status_missing"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("status could not be read")}.to_s')" 'a missing agent status is reported'
  rm -f "$SV_ST/status_missing"
  : >"$SV_ST/status_absent"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("could not start")}.to_s')" 'a service that is not loaded is reported'
  rm -f "$SV_ST/status_absent"
  : >"$SV_ST/status_start_failed"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?("program could not start")}.to_s')" 'an agent start failure is reported immediately'
  rm -f "$SV_ST/status_start_failed"
  cj_receiver_walls_env
  local log=$SV_AGENT_HOME/.local/state/underground/services/one.log
  local req sreq
  req=$(cj_request one "$log" "$SV_AGENT_HOME" "$SV_ROOT" apply)
  cj_recv_run "$req"
  assert_eq true "$(printf '%s' "$CJ_OUT" | sv_jget ok)" "receiver apply works ($CJ_OUT)"
  sreq=$(cj_request one "$log" "$SV_AGENT_HOME" "$SV_ROOT" status)
  cj_recv_run "$sreq"
  assert_eq true "$(printf '%s' "$CJ_OUT" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts (d["result"]["jobs"]["one"]["loaded"] == true).to_s')" 'receiver status reports a loaded job'
  printf '{"format":1,"start_failed":true,"runs":1,"last_exit":0}\n' >"$SV_AGENT_HOME/.local/state/underground/services/one.json"
  cj_recv_run "$sreq"
  assert_eq true "$(printf '%s' "$CJ_OUT" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts (d["result"]["jobs"]["one"]["start_failed"] == true).to_s')" 'receiver status merges start_failed for the agent role'
  rm -f "$SV_AGENT_HOME/.local/state/underground/services/one.json"
  local ab0 eb0
  ab0=$(sv_launch_count 'bootstrap user/')
  eb0=$(sv_launch_count 'enable user/')
  : >"$SV_ST/print_error"
  cj_recv_run "$sreq"
  assert_eq true "$(printf '%s' "$CJ_OUT" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); puts d["result"]["jobs"]["one"]["loaded"].nil?.to_s')" 'receiver status reports loaded nil on print error'
  cj_recv_run "$req"
  assert_eq true "$(printf '%s' "$CJ_OUT" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); r=d["result"]["jobs"]["one"]; puts (r.is_a?(Hash) && r["state"]=="error" && r["text"].include?("launchd state could not be read")).to_s')" 'receiver apply fails closed on print error'
  assert_eq "$ab0" "$(sv_launch_count 'bootstrap user/')" 'receiver print error did not bootstrap'
  assert_eq "$eb0" "$(sv_launch_count 'enable user/')" 'receiver print error did not enable'
  cj_receiver_walls_done
}

t_50_42() {
  sv_fixture
  local plist_one=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local plist_two=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.two.plist
  local plist_tool=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.toolsvc.plist
  local dig='puts File.read(ARGV[0])[/<!-- underground job digest: ([0-9a-f]{64}) -->/, 1].to_s'
  sv_place_prog "$SV_COMMIT" bin/run
  mkdir -p "$SV_STORE/$SV_COMMIT" "$SV_ROOT/tools/demo/1.0/bin" "$SV_ROOT/tools/demo"
  printf 'demo: true\n' >"$SV_STORE/$SV_COMMIT/demo.yml"
  chmod 444 "$SV_STORE/$SV_COMMIT/demo.yml"
  printf '#!/bin/sh\nexit 0\n' >"$SV_ROOT/tools/demo/1.0/bin/run"
  chmod 555 "$SV_ROOT/tools/demo/1.0/bin/run"
  ln -s 1.0 "$SV_ROOT/tools/demo/current"
  local m=$SV_DATA/services/$SV_COMMIT.json
  /usr/bin/ruby -rjson -e '
    path, commit = ARGV
    one = { "name" => "one", "run" => ["store:bin/run"], "as" => "owner", "when" => "always", "when_kind" => "always", "interval" => nil, "calendar" => nil, "requires" => nil, "route" => nil, "upstream" => nil, "allowed_args" => [], "limit" => nil }
    two = { "name" => "two", "run" => ["store:bin/run"], "as" => "owner", "when" => "every 60s", "when_kind" => "every", "interval" => 60, "calendar" => nil, "requires" => nil, "route" => nil, "upstream" => nil, "allowed_args" => [], "limit" => nil }
    tool = { "name" => "toolsvc", "run" => ["tool:demo/bin/run", "--config", "store:demo.yml"], "as" => "owner", "when" => "always", "when_kind" => "always", "interval" => nil, "calendar" => nil, "requires" => { "name" => "demo", "version" => "1.0" }, "route" => nil, "upstream" => nil, "allowed_args" => [], "limit" => nil }
    File.write(path, JSON.generate("format" => 1, "commit" => commit, "owner_only" => [], "tools" => {}, "services" => [one, two, tool]))
  ' "$m" "$SV_COMMIT"
  chmod 600 "$m"
  sv_engine_run "$SV_COMMIT" 'one,two,toolsvc'
  local d1 dt1 d2 dt2 dt3
  d1=$(/usr/bin/ruby -e "$dig" "$plist_one")
  dt1=$(/usr/bin/ruby -e "$dig" "$plist_tool")
  [[ $d1 =~ ^[0-9a-f]{64}$ ]] || fail "the always plist lacks a digest: [$d1]"
  [[ $dt1 =~ ^[0-9a-f]{64}$ ]] || fail "the tool always plist lacks a digest: [$dt1]"
  if grep -q 'underground job digest' "$plist_two"; then fail 'an every plist carries a job digest'; fi
  assert_eq 3 "$(sv_launch_count 'bootstrap user/')" 'all three services bootstrapped once'
  sv_engine_run "$SV_COMMIT" 'one,two,toolsvc'
  assert_eq 0 "$(sv_launch_count 'bootout user/')" 'unchanged always jobs are not booted out'
  assert_eq 3 "$(sv_launch_count 'bootstrap user/')" 'unchanged always jobs are not restarted'
  assert_eq "$d1" "$(/usr/bin/ruby -e "$dig" "$plist_one")" 'unchanged always job keeps its digest'
  cp "$plist_two" "$SV_T/two.before"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][0]["run"]=["store:bin/run","--changed"]; File.write(p, JSON.generate(d))' "$m"
  sv_engine_run "$SV_COMMIT" 'one,two,toolsvc'
  assert_eq 1 "$(sv_launch_count 'bootout user/')" 'changed always argv boots out once'
  assert_eq 4 "$(sv_launch_count 'bootstrap user/')" 'changed always argv restarts once'
  d2=$(/usr/bin/ruby -e "$dig" "$plist_one")
  [[ $d2 =~ ^[0-9a-f]{64}$ && $d2 != "$d1" ]] || fail 'the always digest did not change with argv'
  assert_eq "$dt1" "$(/usr/bin/ruby -e "$dig" "$plist_tool")" 'an unrelated always job keeps its digest'
  cmp -s "$plist_two" "$SV_T/two.before" || fail 'changing an always argv rewrote the every plist'
  mkdir -p "$SV_ROOT/tools/demo/2.0/bin"
  printf '#!/bin/sh\nexit 0\n' >"$SV_ROOT/tools/demo/2.0/bin/run"
  chmod 555 "$SV_ROOT/tools/demo/2.0/bin/run"
  ln -sfn 2.0 "$SV_ROOT/tools/demo/current"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][2]["requires"]={"name"=>"demo","version"=>"2.0"}; File.write(p, JSON.generate(d))' "$m"
  sv_engine_run "$SV_COMMIT" 'one,two,toolsvc'
  assert_eq 2 "$(sv_launch_count 'bootout user/')" 'a tool version change boots out once'
  assert_eq 5 "$(sv_launch_count 'bootstrap user/')" 'a tool version change restarts once'
  dt2=$(/usr/bin/ruby -e "$dig" "$plist_tool")
  [[ $dt2 =~ ^[0-9a-f]{64}$ && $dt2 != "$dt1" ]] || fail 'the always digest did not change with the tool version'
  assert_eq "$d2" "$(/usr/bin/ruby -e "$dig" "$plist_one")" 'a tool version change keeps the unrelated digest'
  mkdir -p "$SV_ROOT/tools/demo/3.0/bin"
  printf '#!/bin/sh\nexit 0\n' >"$SV_ROOT/tools/demo/3.0/bin/run"
  chmod 555 "$SV_ROOT/tools/demo/3.0/bin/run"
  ln -sfn 3.0 "$SV_ROOT/tools/demo/current"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][2]["requires"]={"name"=>"demo","version"=>"9.9"}; File.write(p, JSON.generate(d))' "$m"
  sv_engine_run "$SV_COMMIT" 'one,two,toolsvc'
  assert_eq held "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["states"]["toolsvc"]["state"]')" 'the always service is held for a missing tool'
  assert_eq "$dt2" "$(/usr/bin/ruby -e "$dig" "$plist_tool")" 'a held always job keeps its cached digest when tools/current changed'
  assert_eq 2 "$(sv_launch_count 'bootout user/')" 'a held always job is not booted out'
  assert_eq 5 "$(sv_launch_count 'bootstrap user/')" 'a held always job is not restarted'
  assert_eq 2.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); puts d["jobs"]["toolsvc"]["requires"]["version"]' "$SV_DATA/services.applied.json")" 'the held job keeps the previous requires version'
  mkdir -p "$SV_ROOT/tools/demo/9.9/bin"
  printf '#!/bin/sh\nexit 0\n' >"$SV_ROOT/tools/demo/9.9/bin/run"
  chmod 555 "$SV_ROOT/tools/demo/9.9/bin/run"
  ln -sfn 9.9 "$SV_ROOT/tools/demo/current"
  sv_engine_run "$SV_COMMIT" 'one,two,toolsvc'
  assert_eq 3 "$(sv_launch_count 'bootout user/')" 'hold release boots out once'
  assert_eq 6 "$(sv_launch_count 'bootstrap user/')" 'hold release restarts once'
  dt3=$(/usr/bin/ruby -e "$dig" "$plist_tool")
  [[ $dt3 =~ ^[0-9a-f]{64}$ && $dt3 != "$dt2" ]] || fail 'hold release did not update the digest'
  assert_eq on "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["states"]["toolsvc"]["state"]')" 'the released service is on'
  cj_receiver_fixture
  cat >"$SV_T/digest_req.rb" <<'RUBY'
require 'json'
log, home, root, digest, kind = ARGV
spec = { 'name' => 'one', 'when_kind' => kind, 'interval' => (kind == 'every' ? 60 : nil),
         'calendar' => nil, 'log' => log }
spec['job_digest'] = digest unless digest.empty?
req = { 'format' => 1, 'user' => 'underground', 'owner' => 'owner', 'home' => home,
        'root' => root, 'store' => File.join(root, 'config'), 'action' => 'apply',
        'jobs' => { 'one' => spec } }
puts JSON.generate(req)
RUBY
  local log=$SV_AGENT_HOME/.local/state/underground/services/one.log
  local good bad short req plist
  good=$(/usr/bin/ruby -e 'print "a" * 64')
  bad=$(/usr/bin/ruby -e 'print "A" * 64')
  short=$(/usr/bin/ruby -e 'print "a" * 63')
  plist=$SV_AGENT_HOME/Library/LaunchAgents/underground.svc.one.plist
  req=$(/usr/bin/ruby "$SV_T/digest_req.rb" "$log" "$SV_AGENT_HOME" "$SV_ROOT" '' always)
  SV_AGENT_UID=4243 cj_recv_run "$req"
  assert_eq identity "$(printf '%s' "$CJ_OUT" | sv_jget reason)" 'a mismatched account number is refused before job validation'
  cj_recv_run "$req"
  assert_eq false "$(printf '%s' "$CJ_OUT" | sv_jget ok)" 'an always job without a digest is refused'
  assert_eq unsafe_job "$(printf '%s' "$CJ_OUT" | sv_jget reason)" 'missing digest reason is unsafe_job'
  [[ ! -e $plist ]] || fail 'an always job without a digest wrote a plist'
  req=$(/usr/bin/ruby "$SV_T/digest_req.rb" "$log" "$SV_AGENT_HOME" "$SV_ROOT" "$short" always)
  cj_recv_run "$req"
  assert_eq unsafe_job "$(printf '%s' "$CJ_OUT" | sv_jget reason)" 'a short digest is refused'
  req=$(/usr/bin/ruby "$SV_T/digest_req.rb" "$log" "$SV_AGENT_HOME" "$SV_ROOT" "$bad" always)
  cj_recv_run "$req"
  assert_eq unsafe_job "$(printf '%s' "$CJ_OUT" | sv_jget reason)" 'a non-hex digest is refused'
  req=$(/usr/bin/ruby "$SV_T/digest_req.rb" "$log" "$SV_AGENT_HOME" "$SV_ROOT" "$good" every)
  cj_recv_run "$req"
  assert_eq unsafe_job "$(printf '%s' "$CJ_OUT" | sv_jget reason)" 'a digest on a non-always job is refused'
  [[ ! -e $plist ]] || fail 'refused receiver digest requests wrote a plist'
  req=$(/usr/bin/ruby "$SV_T/digest_req.rb" "$log" "$SV_AGENT_HOME" "$SV_ROOT" "$good" always)
  cj_recv_run "$req"
  assert_eq true "$(printf '%s' "$CJ_OUT" | sv_jget ok)" "the receiver accepted a valid always digest ($CJ_OUT)"
  [[ -f $plist ]] || fail 'the receiver did not write the always plist'
  assert_eq "$good" "$(/usr/bin/ruby -e 'puts File.read(ARGV[0])[/<!-- underground job digest: ([0-9a-f]{64}) -->/, 1].to_s' "$plist")" 'the receiver rendered the digest in the always plist'
  assert_eq 1 "$(sv_launch_count 'bootstrap user/')" 'the receiver bootstrapped the valid always job'
  req=$(/usr/bin/ruby "$SV_T/digest_req.rb" "$log" "$SV_AGENT_HOME" "$SV_ROOT" '' every)
  cj_recv_run "$req"
  assert_eq true "$(printf '%s' "$CJ_OUT" | sv_jget ok)" "the receiver accepted a non-always job without a digest ($CJ_OUT)"
  if grep -q 'underground job digest' "$plist"; then fail 'a non-always plist carries a digest'; fi
  cj_receiver_walls_done
}

cj44_schedule() {
  /usr/bin/ruby -rjson -e 'p,inter=ARGV; d=JSON.parse(File.read(p)); d["services"][0]["when"]="every #{inter}s"; d["services"][0]["interval"]=inter.to_i; File.write(p, JSON.generate(d))' "$1" "$2"
}

t_50_44() {
  local saved_tmp=${TMPDIR:-}
  TMPDIR=/private/tmp
  sv_fixture
  TMPDIR=$saved_tmp
  sv_place_prog "$SV_COMMIT" bin/run
  local manifest=$SV_DATA/services/$SV_COMMIT.json
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local uid plist applied loaded disabled
  uid=$(id -u)
  plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  loaded=$SV_ST/loaded/user_${uid}_underground_svc_one
  disabled=$SV_ST/disabled/user_${uid}_underground_svc_one
  applied=$SV_DATA/services.applied.json
  local has_problem='d=JSON.parse(STDIN.read); puts d["problems"].any?{|p| p["id"]=="service:one" && p["text"].include?(ARGV[0])}.to_s'
  local problems='puts JSON.parse(STDIN.read)["problems"].length'
  local keys='puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.join(",")'
  local interval='puts JSON.parse(File.read(ARGV[0]))["jobs"]["one"]["interval"]'
  local actions=(remove remove replace replace)
  local kinds=(stuck unreadable stuck unreadable)
  local texts=('still loaded' 'state could not be read' 'still loaded' 'state could not be read')
  local nexts=(0 0 180 240)
  local i action kind text next enabled old=120

  sv_engine_run "$SV_COMMIT" 'one'
  [[ -f $plist && -f $loaded ]] || fail 'initial owner job did not load'

  printf '1\n' >"$SV_ST/bootout_delay"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e "$problems")" 'delayed removal has no problem'
  [[ ! -e $plist && ! -e $loaded && -f $disabled ]] || fail 'delayed removal did not clear the plist and disable the job'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.inspect' "$applied")" 'delayed removal cleared the applied job'
  rm -f "$SV_ST/bootout_delay"

  sv_engine_run "$SV_COMMIT" 'one'
  cj44_schedule "$manifest" 120
  printf '2\n' >"$SV_ST/bootout_delay"
  : >"$SV_ST/bootout_in_progress"
  sv_engine_run "$SV_COMMIT" 'one'
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e "$problems")" 'delayed replacement has no problem'
  grep -q '<integer>120</integer>' "$plist" || fail 'delayed replacement did not write the new schedule'
  [[ -f $loaded ]] || fail 'delayed replacement did not load the new job'
  assert_eq 120 "$(/usr/bin/ruby -rjson -e "$interval" "$applied")" 'delayed replacement recorded the new interval'
  rm -f "$SV_ST/bootout_delay" "$SV_ST/bootout_in_progress"

  for i in 0 1 2 3; do
    action=${actions[i]}
    kind=${kinds[i]}
    text=${texts[i]}
    next=${nexts[i]}
    enabled=''
    [[ $action == remove ]] || enabled=one
    sv_engine_run "$SV_COMMIT" 'one'
    cp "$plist" "$SV_T/one.keep.plist"
    [[ $action == remove ]] || cj44_schedule "$manifest" "$next"
    : >"$SV_ST/bootout_$kind"
    sv_engine_run "$SV_COMMIT" "$enabled"
    assert_eq true "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e "$has_problem" "$text")" "failed $action reports $text"
    cmp -s "$plist" "$SV_T/one.keep.plist" || fail "failed $action did not keep the old plist ($kind)"
    [[ -f $loaded && ! -e $disabled ]] || fail "failed $action lost the loaded job or disabled it ($kind)"
    assert_eq one "$(/usr/bin/ruby -rjson -e "$keys" "$applied")" "failed $action kept the applied job ($kind)"
    assert_eq "$old" "$(/usr/bin/ruby -rjson -e "$interval" "$applied")" "failed $action kept the previous applied interval ($kind)"
    rm -f "$SV_ST/bootout_$kind" "$SV_ST/print_error"
    sv_engine_run "$SV_COMMIT" "$enabled"
    assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e "$problems")" "retried $action after $kind has no problem"
    if [[ $action == remove ]]; then
      [[ ! -e $plist && ! -e $loaded && -f $disabled ]] || fail "retried removal after $kind did not clear the plist and disable the job"
      assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["jobs"].keys.inspect' "$applied")" "retried removal after $kind cleared the applied job"
    else
      grep -q "<integer>$next</integer>" "$plist" || fail "retried replacement after $kind did not write the new schedule"
      [[ -f $loaded ]] || fail "retried replacement after $kind did not load the new job"
      assert_eq "$next" "$(/usr/bin/ruby -rjson -e "$interval" "$applied")" "retried replacement after $kind recorded the new interval"
      old=$next
    fi
  done
}

cj53_restore() {
  local state=$1 applied=$2
  rm -f "$state" "$applied"
  cp "$SV_T/state.keep" "$state"
  cp "$SV_T/applied.keep" "$applied"
  chmod 600 "$state" "$applied"
}

cj53_refuse() {
  local label=$1 file=$2 uid
  uid=$(id -u)
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq 77 "$(printf '%s' "$sv_engine_out" | sv_jget error code)" "$label is refused as unsafe"
  assert_eq services-unsafe "$(printf '%s' "$sv_engine_out" | sv_jget error id)" "$label refusal id"
  assert_contains "$file" "$(printf '%s' "$sv_engine_out" | sv_jget error message)" "$label refusal names the file"
  cmp -s "$SV_T/plist.keep" "$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist" || fail "$label changed the running plist"
  [[ -f $SV_ST/loaded/user_${uid}_underground_svc_web ]] || fail "$label unloaded the running job"
  assert_eq 0 "$(sv_launch_count 'bootout ')" "$label did not boot out the job"
  assert_eq 0 "$(sv_launch_count 'disable ')" "$label did not disable the job"
  assert_eq 0 "$(sv_launch_count 'bootstrap ')" "$label did not bootstrap a job"
  [[ ! -s $SV_ST/tailscale.log ]] || fail "$label changed Tailscale Serve"
}

t_50_53() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" '{"format":1,"commit":"'"$SV_COMMIT"'","owner_only":[],"tools":{},"services":[{"name":"web","run":["store:bin/run"],"as":"owner","when":"always","when_kind":"always","interval":null,"calendar":null,"requires":null,"route":"/web","upstream":"http://127.0.0.1:8123","allowed_args":[],"limit":null}]}'
  local state=$SV_DATA/services.state.json applied=$SV_DATA/services.applied.json
  local plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  export SV_KEEP_STATE=1
  rm -f "$state" "$applied"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq '' "$(printf '%s' "$sv_engine_out" | sv_jget error)" "missing state and applied are allowed as fresh ($sv_engine_out)"
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].length')" 'fresh reconciliation has no problems'
  [[ ! -e $state && ! -L $state ]] || fail 'fresh reconciliation created a state file'
  assert_eq '{}' "$(/usr/bin/ruby -rjson -e 'puts JSON.generate(JSON.parse(File.read(ARGV[0]))["jobs"])' "$applied")" 'fresh reconciliation recorded no applied jobs'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$applied")" 'fresh reconciliation recorded no applied routes'
  unset SV_KEEP_STATE
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq '' "$(printf '%s' "$sv_engine_out" | sv_jget error)" "baseline service starts ($sv_engine_out)"
  [[ -f $plist ]] || fail 'baseline service wrote no plist'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$applied")" 'baseline applied the route'
  cp "$state" "$SV_T/state.keep"
  cp "$applied" "$SV_T/applied.keep"
  cp "$plist" "$SV_T/plist.keep"
  chmod 600 "$SV_T/state.keep" "$SV_T/applied.keep"

  local bodies=(
    '{not json'
    '{"format":2,"enabled":["web"]}'
    '{"format":1,"enabled":["web","Bad Name"]}'
  )
  local abodies=(
    '{not json'
    '{"format":2,"commit":"'"$SV_COMMIT"'","jobs":{},"routes":[]}'
    '{"format":1,"commit":"'"$SV_COMMIT"'","jobs":{"web":"bad"},"routes":[]}'
    '{"format":1,"commit":"'"$SV_COMMIT"'","jobs":{},"routes":["bad"]}'
  )
  local i
  export SV_KEEP_STATE=1
  for i in "${!bodies[@]}"; do
    cj53_restore "$state" "$applied"
    printf '%s\n' "${bodies[i]}" >"$state"
    chmod 600 "$state"
    cp "$state" "$SV_T/state.before"
    cp "$applied" "$SV_T/applied.before"
    cj53_refuse "state case $((i + 1))" services.state.json
    cmp -s "$state" "$SV_T/state.before" || fail "state case $((i + 1)) changed the state file"
    cmp -s "$applied" "$SV_T/applied.before" || fail "state case $((i + 1)) changed the applied file"
  done
  cj53_restore "$state" "$applied"
  cp "$state" "$SV_T/state.before"
  cp "$applied" "$SV_T/applied.before"
  chmod 000 "$state"
  cj53_refuse 'unreadable state' services.state.json
  assert_eq 0 "$(stat -f '%Lp' "$state")" 'unreadable state kept its mode'
  chmod 600 "$state"
  cmp -s "$state" "$SV_T/state.before" || fail 'unreadable state changed the state file'
  cmp -s "$applied" "$SV_T/applied.before" || fail 'unreadable state changed the applied file'
  cj53_restore "$state" "$applied"
  cp "$state" "$SV_T/state.link"
  cp "$applied" "$SV_T/applied.before"
  rm -f "$state"
  ln -s "$SV_T/state.link" "$state"
  cj53_refuse 'symlink state' services.state.json
  [[ -L $state && $(readlink "$state") == "$SV_T/state.link" ]] || fail 'symlink state was replaced on refusal'
  cmp -s "$applied" "$SV_T/applied.before" || fail 'symlink state changed the applied file'

  for i in "${!abodies[@]}"; do
    cj53_restore "$state" "$applied"
    printf '%s\n' "${abodies[i]}" >"$applied"
    chmod 600 "$applied"
    cp "$state" "$SV_T/state.before"
    cp "$applied" "$SV_T/applied.before"
    cj53_refuse "applied case $((i + 1))" services.applied.json
    cmp -s "$state" "$SV_T/state.before" || fail "applied case $((i + 1)) changed the state file"
    cmp -s "$applied" "$SV_T/applied.before" || fail "applied case $((i + 1)) changed the applied file"
  done
  cj53_restore "$state" "$applied"
  cp "$state" "$SV_T/state.before"
  cp "$applied" "$SV_T/applied.before"
  chmod 000 "$applied"
  cj53_refuse 'unreadable applied' services.applied.json
  assert_eq 0 "$(stat -f '%Lp' "$applied")" 'unreadable applied kept its mode'
  chmod 600 "$applied"
  cmp -s "$state" "$SV_T/state.before" || fail 'unreadable applied changed the state file'
  cmp -s "$applied" "$SV_T/applied.before" || fail 'unreadable applied changed the applied file'
  cj53_restore "$state" "$applied"
  cp "$state" "$SV_T/state.before"
  cp "$applied" "$SV_T/applied.link"
  rm -f "$applied"
  ln -s "$SV_T/applied.link" "$applied"
  cj53_refuse 'symlink applied' services.applied.json
  [[ -L $applied && $(readlink "$applied") == "$SV_T/applied.link" ]] || fail 'symlink applied was replaced on refusal'
  cmp -s "$state" "$SV_T/state.before" || fail 'symlink applied changed the state file'

  cj53_restore "$state" "$applied"
  unset SV_KEEP_STATE
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq '' "$(printf '%s' "$sv_engine_out" | sv_jget error)" "valid files recover reconciliation ($sv_engine_out)"
  assert_eq 0 "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["problems"].length')" 'recovered reconciliation has no problems'
  assert_eq on "$(printf '%s' "$sv_engine_out" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["states"]["web"]["state"]')" 'recovered reconciliation keeps web on'
  assert_eq web "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$state")" 'recovered reconciliation keeps the enabled state'
}
