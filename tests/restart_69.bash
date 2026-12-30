# shellcheck shell=bash

g69_proof() {
  case $1 in
    C09.112) printf '%s' sync_tools_start_before_login_single_instance ;;
    C09.113) printf '%s' interrupted_sync_tool_work_resumes_once ;;
    C09.114) printf '%s' delayed_network_fails_closed_then_recovers_once ;;
    C09.115) printf '%s' missed_schedule_matches_declared_policy ;;
    C09.116) printf '%s' pending_event_same_id_one_receiver_effect ;;
    C09.117) printf '%s' runner_oncall_single_instance_one_effect ;;
    C09.118) printf '%s' uncertain_effect_stays_pending_no_duplicate ;;
    C09.119) printf '%s' disabled_off_and_crash_loop_stopped_reported ;;
    *) return 1 ;;
  esac
}

g69_new() {
  TMPDIR=/private/tmp ug_mktemp_dir
  G69_T=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the restart test folder'
  G69_HOME=$G69_T/home
  G69_TMP=$G69_T/tmp
  mkdir -p "$G69_HOME" "$G69_TMP" || fail 'cannot make driver temp folders'
  chmod 700 "$G69_HOME" "$G69_TMP" || fail 'cannot protect driver temp folders'
  G69_DRIVER=$UG_REPO_ROOT/tests/proof-drivers/c09-restart-driver.bash
  [[ -f $G69_DRIVER && ! -L $G69_DRIVER ]] || fail 'c09 restart proof driver is missing'
  [[ -x $G69_DRIVER ]] || fail 'c09 restart proof driver is not executable'
  /bin/bash -n "$G69_DRIVER" || fail 'c09 restart proof driver has invalid syntax'
}

g69_bundle() {
  local name=$1
  G69_B=$G69_T/bundle-$name
  mkdir -p "$G69_B/host/config" "$G69_B/host/tools" "$G69_B/host/owner" \
    "$G69_B/host/state" "$G69_B/source" "$G69_B/observer" \
    "$G69_B/host/snapshots/offline/config" "$G69_B/host/snapshots/offline/tools" ||
    fail "cannot make observation bundle $name"
  chmod 700 "$G69_B" "$G69_B/host" "$G69_B/host/config" "$G69_B/host/tools" \
    "$G69_B/host/owner" "$G69_B/host/state" "$G69_B/source" "$G69_B/observer" \
    "$G69_B/host/snapshots" "$G69_B/host/snapshots/offline" \
    "$G69_B/host/snapshots/offline/config" "$G69_B/host/snapshots/offline/tools" ||
    fail "cannot protect observation bundle $name"
  : >"$G69_B/observer/events.jsonl" || fail 'cannot create observer events'
  chmod 600 "$G69_B/observer/events.jsonl" || fail 'cannot protect observer events'
  G69_EV=$G69_B/observer/events.jsonl
}

g69_copy_bundle() {
  local src=$1 name=$2 dst=$G69_T/bundle-$2
  [[ ! -e $dst && ! -L $dst ]] || fail "bundle $name already exists"
  /usr/bin/ruby -rfileutils -e 'FileUtils.cp_r(ARGV[0], ARGV[1])' "$src" "$dst" ||
    fail "cannot copy observation bundle $name"
  chmod 700 "$dst" || fail "cannot protect copied bundle $name"
  G69_B=$dst
  G69_EV=$dst/observer/events.jsonl
}

g69_put() {
  local path=$1 content=$2
  mkdir -p "$(dirname "$path")" || fail "cannot make folder for $path"
  printf '%s\n' "$content" >"$path" || fail "cannot write $path"
}

g69_event() {
  local file=$1 kind=$2 phase=$3 time=$4
  shift 4
  /usr/bin/ruby -rjson - "$file" "$kind" "$phase" "$time" "$@" <<'RUBY' || fail 'cannot add observer event'
file, kind, phase, time, *pairs = ARGV
doc = { 'kind' => kind, 'phase' => phase, 'time' => Integer(time) }
pairs.each do |pair|
  key, value = pair.split('=', 2)
  abort "bad event field #{key.inspect}" if key.nil? || key.empty? || value.nil?
  doc[key] = case value
             when /\A-?[0-9]+\z/ then value.to_i
             when /\A-?[0-9]+\.[0-9]+\z/ then value.to_f
             else value
             end
end
File.open(file, 'a') { |output| output.puts JSON.generate(doc) }
RUBY
}

g69_driver() {
  local case_id=$1 bundle=$2 rc=0 out
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" --observe "$bundle" --case "$case_id" 2>&1) || rc=$?
  G69_RC=$rc
  G69_OUT=$out
}

g69_pass() {
  local case_id=$1 bundle=$2 proof
  proof=$(g69_proof "$case_id") || fail "unknown case $case_id"
  g69_driver "$case_id" "$bundle"
  assert_eq 0 "$G69_RC" "driver accepts $case_id ($G69_OUT)"
  assert_contains "PASS $case_id $proof" "$G69_OUT" "driver prints PASS for $case_id"
}

g69_reject() {
  local case_id=$1 bundle=$2 needle=$3 what=$4 proof
  proof=$(g69_proof "$case_id") || fail "unknown case $case_id"
  g69_driver "$case_id" "$bundle"
  assert_eq 1 "$G69_RC" "driver rejects $what ($G69_OUT)"
  assert_contains "FAIL $case_id $proof:" "$G69_OUT" "driver prints FAIL for $what"
  assert_contains "$needle" "$G69_OUT" "driver explains $what"
}

g69_copy_delivery() {
  local bundle=$1 root=$2 commit=$3 content=$4
  mkdir -p "$bundle/host/config/$commit" "$bundle/source/$commit" || fail 'cannot make delivery folders'
  cp -R "$root/config/$commit/." "$bundle/host/config/$commit/" || fail 'cannot copy production delivery'
  g69_put "$bundle/source/$commit/item.txt" "$content"
  [[ -f $bundle/host/config/$commit/item.txt && ! -L $bundle/host/config/$commit/item.txt ]] ||
    fail 'production delivery did not place item.txt'
  ln -s "$commit" "$bundle/host/config/current" || fail 'cannot link the delivered commit'
}

g69_make_tools() {
  local bundle=$1 prefix=$2 commit=$3 version=$4 dir=$1/$2/tools/demo/$4
  mkdir -p "$dir" || fail 'cannot make tool release'
  printf '#!/bin/sh\nprintf "demo %s\\n" "%s"\n' "$version" "$version" >"$dir/demo" || fail 'cannot write tool program'
  chmod 555 "$dir/demo" "$dir" || fail 'cannot protect tool release'
  ln -s "$version" "$bundle/$prefix/tools/demo/current" || fail 'cannot link the active tool version'
  /usr/bin/ruby -rjson - "$bundle/$prefix/tools/result.json" "$commit" "$version" <<'RUBY' || fail 'cannot write tools result'
require 'json'
file, commit, version = ARGV
doc = { 'format' => 1, 'commit' => commit, 'at' => '2026-12-29T00:00:00Z', 'state' => 'done',
        'tools' => [{ 'name' => 'demo', 'version' => version, 'exit' => 0, 'text' => '' }] }
File.write(file, JSON.generate(doc) + "\n")
RUBY
}

g69_service_json() {
  local name=$1 when=$2 as=$3 missed=${4:-} program=${5:-bin/run} json
  json=$(sv_service_json "$name" "$when" "$as" "$program")
  if [[ -n $missed ]]; then
    printf '%s' "$json" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); d["services"][0]["missed"]=ARGV[0]; puts JSON.generate(d)' "$missed"
  else
    printf '%s' "$json"
  fi
}

g69_join_json() {
  /usr/bin/ruby -rjson -e 'a=JSON.parse(ARGV.shift); ARGV.each{|x| b=JSON.parse(x); a["services"] += b["services"]}; puts JSON.generate(a)' "$@"
}

g69_service_dirs() {
  local home
  if [[ $1 == owner ]]; then home=$SV_OWNER_HOME; else home=$SV_AGENT_HOME; fi
  mkdir -p "$home/.local/state/underground/services" || fail 'cannot make service state folders'
  chmod 700 "$home/.local" "$home/.local/state" "$home/.local/state/underground" \
    "$home/.local/state/underground/services" || fail 'cannot protect service state folders'
}

g69_state_path() {
  local role=$1 name=$2 home
  g69_service_dirs "$role"
  if [[ $role == owner ]]; then home=$SV_OWNER_HOME; else home=$SV_AGENT_HOME; fi
  printf '%s\n' "$home/.local/state/underground/services/$name.json"
}

g69_write_state() {
  local path=$1 json=$2
  printf '%s\n' "$json" >"$path" || fail "cannot write state $path"
  chmod 600 "$path" || fail "cannot protect state $path"
}

g69_state_field() {
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
v = ARGV[1].split(".").inject(d) { |x, k| x.is_a?(Hash) ? x[k] : nil }
puts(v.nil? ? "" : v.to_s)
' "$1" "$2"
}

g69_run_service() {
  local role=$1
  shift
  SV_RUN_RC=0
  SV_AS=$role /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" "$@" \
    >"$SV_T/run.out" 2>"$SV_T/run.err" || SV_RUN_RC=$?
}

g69_job_status() {
  local file=$1 name=$2
  mkdir -p "$(dirname "$file")" || fail 'cannot make status folder'
  cat >"$G69_T/status.rb" <<'RUBY'
require 'json'
require 'services'
root = ENV['SV_ROOT']
cfg = { 'account' => { 'name' => 'underground', 'owner' => 'owner', 'folder' => root } }
engine = UG::Services::Engine.new(cfg, File.join(root, 'owner'), File.join(root, 'config'))
puts JSON.generate(engine.job_status(ARGV[0]))
RUBY
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$G69_T/status.rb" "$name" \
    >"$file" 2>"$G69_T/status.err" || fail "job status failed: $(<"$G69_T/status.err")"
}

g69_publish_status() {
  local file=$1 result=$2
  mkdir -p "$(dirname "$file")" || fail 'cannot make status output folder'
  printf '%s' "$result" >"$G69_T/engine-result.json" || fail 'cannot save the engine result'
  /usr/bin/ruby -rjson - "$UG_REPO_ROOT/core/lib" "$SV_DATA" "$file" "$G69_T/engine-result.json" \
    "$SV_ROOT" "$(id -un)" <<'RUBY' || fail 'cannot publish status from the engine result'
lib, data, out, result_path, root, owner = ARGV
$LOAD_PATH.unshift(lib)
require 'messages'
cfg = { 'account' => { 'owner' => owner, 'folder' => root }, 'every' => 60, 'log_days' => 30 }
result = { 'services' => JSON.parse(File.read(result_path)) }
UG::Messages.new(cfg, data, out).record(commit: nil, result: result, error: nil)
RUBY
}

t_69_1() {
  g69_new
  ct_sync_fixture
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places.yml'
  printf 'delivered-one\n' >"$CT_REPO/item.txt" || fail 'cannot write delivered item'
  ct_publish first
  ct_sync_run
  assert_eq 0 "$CT_RC" "production sync delivers the fixture ($CT_OUT)"
  local commit main
  commit=$(readlink "$CT_ROOT/config/current")
  [[ $commit =~ ^[0-9a-f]{40}$ ]] || fail 'production sync did not set config/current'
  assert_eq delivered-one "$(<"$CT_ROOT/config/current/item.txt")" 'production delivery has the source bytes'
  g69_bundle main
  main=$G69_B
  g69_copy_delivery "$main" "$CT_ROOT" "$commit" delivered-one
  g69_make_tools "$main" host "$commit" 1.0.0
  cp "$CT_PUBLISHED/underground.json" "$main/status.json" || fail 'cannot copy production status'
  g69_event "$G69_EV" process before-login 100 service=sync label=underground.sources pid=2101 ppid=1 user=owner command='ruby ug-sync --config host.yml'
  g69_event "$G69_EV" process before-login 101 service=tools label=underground.tools pid=2102 ppid=1 user=root command='ruby ug-tools --root root'
  g69_event "$G69_EV" sync before-login 110 result=delivered commit=$commit
  g69_event "$G69_EV" tools before-login 111 result=done commit=$commit version=1.0.0 output='demo 1.0.0'
  g69_event "$G69_EV" receiver before-login 112 effect_id=eff-boot service=sync
  g69_pass C09.112 "$main"

  g69_copy_bundle "$main" login-dup
  local dup=$G69_B
  g69_event "$G69_EV" process after-login 240 service=sync label=underground.sources pid=2103 ppid=1 user=owner command='ruby ug-sync --config host.yml'
  g69_reject C09.112 "$dup" 'GUI login' 'a second post-login sync process'

  g69_copy_bundle "$main" partial
  local partial=$G69_B
  chmod u+w "$partial/host/config/$commit/item.txt" || fail 'cannot open the delivered item'
  printf 'mixed\n' >"$partial/host/config/$commit/item.txt" || fail 'cannot change the delivered item'
  g69_reject C09.112 "$partial" 'partial or mixed' 'a changed delivery tree'
}

t_69_2() {
  g69_new
  ct_sync_fixture
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places.yml'
  printf 'resumed-one\n' >"$CT_REPO/item.txt" || fail 'cannot write resumed item'
  ct_publish first
  ct_sync_run
  assert_eq 0 "$CT_RC" "production sync delivers the resumed fixture ($CT_OUT)"
  local commit main
  commit=$(readlink "$CT_ROOT/config/current")
  [[ $commit =~ ^[0-9a-f]{40}$ ]] || fail 'production sync did not set config/current'
  g69_bundle main
  main=$G69_B
  g69_copy_delivery "$main" "$CT_ROOT" "$commit" resumed-one
  g69_make_tools "$main" host "$commit" 2.0.0
  cp "$CT_PUBLISHED/underground.json" "$main/status.json" || fail 'cannot copy production status'
  g69_event "$G69_EV" sync before-login 90 result=interrupted commit=$commit
  g69_event "$G69_EV" sync before-login 140 result=delivered commit=$commit
  g69_event "$G69_EV" tools before-login 91 result=interrupted commit=$commit version=2.0.0
  g69_event "$G69_EV" tools before-login 141 result=done commit=$commit version=2.0.0 output='demo 2.0.0'
  g69_event "$G69_EV" process before-login 100 service=sync label=underground.sources pid=2201 ppid=1 user=owner command='ruby ug-sync'
  g69_event "$G69_EV" process before-login 101 service=tools label=underground.tools pid=2202 ppid=1 user=root command='ruby ug-tools --root root'
  g69_event "$G69_EV" receiver before-login 142 effect_id=eff-resume service=sync
  g69_pass C09.113 "$main"

  g69_copy_bundle "$main" partial
  local partial=$G69_B
  chmod u+w "$partial/host/config/$commit/item.txt" || fail 'cannot open the resumed item'
  printf 'partial\n' >"$partial/host/config/$commit/item.txt" || fail 'cannot change the resumed item'
  g69_reject C09.113 "$partial" 'partial or mixed' 'a partial resumed delivery'
}

t_69_3() {
  g69_new
  ct_sync_fixture
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places.yml'
  printf 'old-good\n' >"$CT_REPO/item.txt" || fail 'cannot write old item'
  ct_publish first
  ct_sync_run
  assert_eq 0 "$CT_RC" "production sync delivers the old fixture ($CT_OUT)"
  local previous main off
  previous=$(readlink "$CT_ROOT/config/current")
  [[ $previous =~ ^[0-9a-f]{40}$ ]] || fail 'production sync did not set the old delivery'
  g69_bundle main
  main=$G69_B
  off=$main/host/snapshots/offline
  mkdir -p "$off/config/$previous" "$main/source/$previous" || fail 'cannot make offline delivery folders'
  cp -R "$CT_ROOT/config/$previous/." "$off/config/$previous/" || fail 'cannot copy old production delivery'
  g69_put "$main/source/$previous/item.txt" 'old-good'
  ln -s "$previous" "$off/config/current" || fail 'cannot link the old delivery'
  g69_make_tools "$main" host/snapshots/offline "$previous" 1.0.0
  cm_fixture
  cm_record ok "$previous" ''
  assert_eq 0 "$CM_rc" "production initial status records the last delivery ($CM_OUT)"
  local source_action='check the network and the source login, then try again'
  local i
  for i in 1 2 3; do
    cm_record err source-unreachable 'cannot fetch the source' "$source_action" 69
    assert_eq 0 "$CM_rc" "production offline status write $i succeeds ($CM_OUT)"
    /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
facts = d["facts"].map { |f| [f["name"], f["text"]] }.to_h
abort unless facts["delivered commit"] == ARGV[1] && facts["failed source attempts"] == ARGV[2] &&
             facts["source next action"] == ARGV[3] && !facts.key?("source recovery time")
m = d["messages"].find { |x| x["id"] == "source-unreachable" }
abort unless m && m["do"] == ARGV[3] && facts["source next action"] == m["do"]
' "$CM_OUT" "$previous" "$i" "$source_action" || fail 'offline status lost exact attempts, old delivery or repair advice'
  done
  cp "$CM_PUB" "$off/status.json" || fail 'cannot copy the offline published status'
  printf 'new-good\n' >"$CT_REPO/item.txt" || fail 'cannot write new item'
  ct_publish second
  ct_sync_run
  assert_eq 0 "$CT_RC" "production sync delivers after the network returns ($CT_OUT)"
  local commit
  commit=$(readlink "$CT_ROOT/config/current")
  [[ $commit =~ ^[0-9a-f]{40}$ && $commit != "$previous" ]] || fail 'production sync did not deliver the new commit'
  g69_copy_delivery "$main" "$CT_ROOT" "$commit" new-good
  g69_make_tools "$main" host "$commit" 2.0.0
  cm_record ok "$commit" ''
  assert_eq 0 "$CM_rc" "production recovered status write succeeds ($CM_OUT)"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
facts = d["facts"].map { |f| [f["name"], f["text"]] }.to_h
abort unless facts["delivered commit"] == ARGV[1] && facts["failed source attempts"] == "3" &&
             facts["source recovery time"].to_s =~ /\A[0-9]+ seconds\z/ &&
             !facts.key?("source next action") && d["messages"].empty?
' "$CM_OUT" "$commit" || fail 'recovered status did not clear the problem or report numeric recovery'
  cp "$CM_PUB" "$main/status.json" || fail 'cannot copy the recovered published status'
  g69_event "$G69_EV" network before-login 100 state=down
  g69_event "$G69_EV" network before-login 200 state=up
  local tools_action='check the network and address, then retry'
  g69_event "$G69_EV" sync before-login 110 result=failed attempt=1 next_action="$source_action"
  g69_event "$G69_EV" tools before-login 111 result=failed attempt=1 next_action="$tools_action"
  g69_event "$G69_EV" sync before-login 140 result=failed attempt=2 next_action="$source_action"
  g69_event "$G69_EV" tools before-login 141 result=failed attempt=2 next_action="$tools_action"
  g69_event "$G69_EV" sync before-login 180 result=failed attempt=3 next_action="$source_action"
  g69_event "$G69_EV" tools before-login 181 result=failed attempt=3 next_action="$tools_action"
  g69_event "$G69_EV" sync before-login 220 result=delivered commit=$commit
  g69_event "$G69_EV" tools before-login 221 result=done commit=$commit version=2.0.0 output='demo 2.0.0'
  g69_event "$G69_EV" process before-login 222 service=sync label=underground.sources pid=3101 ppid=1 user=owner command='ruby ug-sync'
  g69_event "$G69_EV" process before-login 223 service=tools label=underground.tools pid=3102 ppid=1 user=root command='ruby ug-tools --root root'
  g69_event "$G69_EV" receiver before-login 224 effect_id=eff-after service=sync
  g69_pass C09.114 "$main"

  g69_copy_bundle "$main" offline-partial
  local partial=$G69_B
  chmod u+w "$partial/host/snapshots/offline/config/$previous/item.txt" || fail 'cannot open the old item'
  printf 'lost\n' >"$partial/host/snapshots/offline/config/$previous/item.txt" || fail 'cannot change the old item'
  g69_reject C09.114 "$partial" 'partial or mixed' 'a damaged offline last-good delivery'

  g69_copy_bundle "$main" success-while-down
  local early=$G69_B
  g69_event "$G69_EV" sync before-login 150 result=delivered commit=$commit
  g69_reject C09.114 "$early" 'network was down' 'a sync success claimed while network was down'

  g69_copy_bundle "$main" tools-while-down
  local tools_early=$G69_B
  g69_event "$G69_EV" tools before-login 151 result=done commit=$commit version=2.0.0 output='demo 2.0.0'
  g69_reject C09.114 "$tools_early" 'tools claimed success while network was down' 'a tools success claimed while network was down'

  g69_copy_bundle "$main" late-network-up
  local late=$G69_B
  /usr/bin/ruby -rjson - "$late/observer/events.jsonl" <<'RUBY' || fail 'cannot move the network restore after login'
require 'json'
path = ARGV[0]
rows = File.readlines(path).reject(&:empty?).map { |line| JSON.parse(line) }
rows.each { |row| row['phase'] = 'after-login' if row['kind'] == 'network' && row['state'] == 'up' }
File.write(path, rows.map { |row| JSON.generate(row) }.join("\n") + "\n")
RUBY
  g69_reject C09.114 "$late" 'observer phases are out of time order' 'a post-login network restore before pre-login events'

  g69_copy_bundle "$main" bogus-attempts
  local bogus=$G69_B
  /usr/bin/ruby -rjson - "$bogus/status.json" <<'RUBY' || fail 'cannot make the text-only attempts status'
require 'json'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['facts'].each { |fact| fact['text'] = '3 attempts' if fact['name'] == 'failed source attempts' }
File.write(path, JSON.generate(doc) + "\n")
RUBY
  g69_reject C09.114 "$bogus" 'failed source attempts' 'a text-only attempts field'

  g69_copy_bundle "$main" bogus-recovery
  local bogus_recovery=$G69_B
  /usr/bin/ruby -rjson - "$bogus_recovery/status.json" <<'RUBY' || fail 'cannot make the text-only recovery status'
require 'json'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['facts'].each { |fact| fact['text'] = 'recovered in seconds' if fact['name'] == 'source recovery time' }
File.write(path, JSON.generate(doc) + "\n")
RUBY
  g69_reject C09.114 "$bogus_recovery" 'source recovery time' 'a text-only recovery time'
}

g69_run_program() {
  local rel=${1:-bin/run} file
  sv_place_prog "$SV_COMMIT" "$rel"
  file=$SV_STORE/$SV_COMMIT/$rel
  chmod u+w "$file" || fail "cannot open store program $rel"
  cat >"$file" || fail "cannot write store program $rel"
  chmod 555 "$file" || fail "cannot protect store program $rel"
}

g69_schedule_state() {
  local policy=$1
  /usr/bin/ruby -rtime -rjson - "$SV_COMMIT" "$policy" <<'RUBY'
require 'json'
require 'time'
commit, policy = ARGV
now = Time.now.utc
doc = { 'format' => 1, 'name' => 'tick', 'commit' => commit,
        'last_start' => '2026-01-01T00:00:00Z', 'last_end' => '2026-01-01T00:00:01Z',
        'last_exit' => 0, 'timeout' => false, 'limit' => 30, 'runs' => 2, 'failures' => 0,
        'start_failed' => false, 'missed' => 0, 'missed_total' => 0,
        'schedule' => 'every:60', 'missed_policy' => policy,
        'next_run' => (now - 150).strftime('%Y-%m-%dT%H:%M:%SZ') }
puts JSON.generate(doc)
RUBY
}

t_69_4() {
  g69_new
  sv_runner_fixture
  g69_run_program <<SH
#!/bin/sh
printf 'ran\\n' >>"$SV_T/effect"
SH
  local state skip coalesce
  sv_manifest "$SV_COMMIT" "$(g69_service_json tick 'every 60s' owner skip)"
  sv_engine_run "$SV_COMMIT" 'tick'
  local engine_result=$sv_engine_out
  state=$(g69_state_path owner tick)
  g69_write_state "$state" "$(g69_schedule_state skip)"
  g69_run_service owner --job tick
  assert_eq 0 "$SV_RUN_RC" "production skip policy invocation exits cleanly ($(<"$SV_T/run.err"))"
  [[ ! -e $SV_T/effect ]] || fail 'production skip policy started the child for missed slots'
  assert_eq 2 "$(g69_state_field "$state" runs)" 'production skip policy did not change runs'
  assert_eq 3 "$(g69_state_field "$state" missed)" 'production skip policy reports three missed slots'
  assert_eq skip "$(g69_state_field "$state" missed_policy)" 'production skip policy is recorded'
  local next_run
  next_run=$(g69_state_field "$state" next_run)
  [[ $next_run =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
    fail 'production skip policy did not record an ISO next_run'
  g69_job_status "$G69_T/skip-job.json" tick
  assert_eq 3 "$(sv_jget missed <"$G69_T/skip-job.json")" 'production service status reports the missed slots'
  assert_eq skip "$(sv_jget missed_policy <"$G69_T/skip-job.json")" 'production service status reports the policy'
  assert_eq "$next_run" "$(sv_jget next_run <"$G69_T/skip-job.json")" 'production service status reports the next run'
  SV_KEEP_STATE=1 sv_engine_run "$SV_COMMIT" 'tick'
  engine_result=$sv_engine_out
  if ! /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); fs=d["facts"].map{|f| [f["name"], f["text"]]}.to_h; exit(fs["service tick missed slots"]=="3" && fs["service tick next run"]==ARGV[1] ? 0 : 1)' "$engine_result" "$next_run"; then
    fail 'production published facts do not report missed slots and next run'
  fi

  g69_bundle skip
  skip=$G69_B
  cp "$state" "$skip/host/state/tick.json" || fail 'cannot copy skip state'
  cp "$G69_T/skip-job.json" "$skip/host/job-status.json" || fail 'cannot copy skip job status'
  cp "$SV_STORE/services.json" "$skip/declaration.json" || fail 'cannot copy runtime manifest'
  g69_publish_status "$skip/status.json" "$engine_result"
  g69_event "$G69_EV" missed before-login 10 service=tick slot=slot-1
  g69_event "$G69_EV" missed before-login 70 service=tick slot=slot-2
  g69_event "$G69_EV" missed before-login 130 service=tick slot=slot-3
  g69_event "$G69_EV" run before-login 200 service=tick run_id=normal-1 slot=slot-4 exit=0 effect_id=eff-normal
  g69_event "$G69_EV" receiver before-login 200 effect_id=eff-normal service=tick
  g69_pass C09.115 "$skip"

  g69_copy_bundle "$skip" reject-catchup
  local badskip=$G69_B
  g69_event "$G69_EV" run before-login 190 service=tick run_id=bad-catch slot=slot-1 exit=0 effect_id=eff-catch
  g69_event "$G69_EV" receiver before-login 190 effect_id=eff-catch service=tick
  g69_reject C09.115 "$badskip" 'missed-slot' 'a skip service with a catch-up run'

  sv_manifest "$SV_COMMIT" "$(g69_service_json tick 'every 60s' owner coalesce)"
  sv_engine_run "$SV_COMMIT" 'tick'
  engine_result=$sv_engine_out
  rm -f "$SV_T/effect" || fail 'cannot clear the effect marker'
  g69_write_state "$state" "$(g69_schedule_state coalesce)"
  g69_run_service owner --job tick
  assert_eq 0 "$SV_RUN_RC" "production coalesce policy invocation exits cleanly ($(<"$SV_T/run.err"))"
  assert_eq 1 "$(wc -l <"$SV_T/effect" | tr -d ' ')" 'production coalesce policy ran the child once'
  assert_eq 3 "$(g69_state_field "$state" runs)" 'production coalesce policy increased runs once'
  assert_eq 3 "$(g69_state_field "$state" missed)" 'production coalesce policy reports three missed slots'
  assert_eq coalesce "$(g69_state_field "$state" missed_policy)" 'production coalesce policy is recorded'
  g69_job_status "$G69_T/coalesce-job.json" tick
  assert_eq coalesce "$(sv_jget missed_policy <"$G69_T/coalesce-job.json")" 'production service status reports coalesce'
  SV_KEEP_STATE=1 sv_engine_run "$SV_COMMIT" 'tick'
  engine_result=$sv_engine_out
  if ! /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); fs=d["facts"].map{|f| [f["name"], f["text"]]}.to_h; exit(fs["service tick missed slots"]=="3" && !fs["service tick next run"].to_s.empty? ? 0 : 1)' "$engine_result"; then
    fail 'production published facts do not report coalesce missed slots'
  fi
  g69_bundle coalesce
  coalesce=$G69_B
  cp "$state" "$coalesce/host/state/tick.json" || fail 'cannot copy coalesce state'
  cp "$G69_T/coalesce-job.json" "$coalesce/host/job-status.json" || fail 'cannot copy coalesce job status'
  cp "$SV_STORE/services.json" "$coalesce/declaration.json" || fail 'cannot copy runtime manifest'
  g69_publish_status "$coalesce/status.json" "$engine_result"
  g69_event "$G69_EV" missed before-login 10 service=tick slot=slot-1
  g69_event "$G69_EV" missed before-login 70 service=tick slot=slot-2
  g69_event "$G69_EV" missed before-login 130 service=tick slot=slot-3
  g69_event "$G69_EV" run before-login 190 service=tick run_id=catch-1 slot=slot-2 exit=0 effect_id=eff-catch
  g69_event "$G69_EV" run before-login 200 service=tick run_id=normal-1 slot=slot-4 exit=0 effect_id=eff-normal
  g69_event "$G69_EV" receiver before-login 190 effect_id=eff-catch service=tick
  g69_event "$G69_EV" receiver before-login 200 effect_id=eff-normal service=tick
  g69_pass C09.115 "$coalesce"
}

t_69_5() {
  g69_new
  cm_fixture
  local obs=$CM_T/receiver
  mkdir "$obs" || fail 'cannot make the alert receiver folder'
  cat >"$CM_T/receiver.rb" <<'RUBY'
#!/usr/bin/ruby
require 'json'
obs = ARGV.fetch(0)
raw = STDIN.read.strip
doc = JSON.parse(raw)
File.open(File.join(obs, 'deliveries.jsonl'), 'a') { |file| file.puts raw }
id = doc.fetch('event_id')
effect = File.join(obs, "effect-#{id}")
unless File.exist?(effect)
  File.write(effect, raw)
  File.open(File.join(obs, 'effects.jsonl'), 'a') { |file| file.puts raw }
end
failed = File.exist?(File.join(obs, 'fail-once'))
File.unlink(File.join(obs, 'fail-once')) if failed
File.open(File.join(obs, 'acks.jsonl'), 'a') { |file| file.puts JSON.generate('event_id' => id, 'exit' => failed ? 1 : 0) }
exit(failed ? 1 : 0)
RUBY
  chmod 755 "$CM_T/receiver.rb" || fail 'cannot protect the alert receiver'
  printf 'alert:\n  - %s\n  - %s\n' "$CM_T/receiver.rb" "$obs" >>"$CM_CONFIG" || fail 'cannot add the alert receiver'
  : >"$obs/fail-once" || fail 'cannot arm the failed acknowledgement'
  cm_record err fetch-failed 'the server did not answer' '' 69
  assert_eq 0 "$CM_rc" "production alert delivery survives an uncertain acknowledgement ($CM_OUT)"
  assert_eq 1 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'first failed acknowledgement applied one receiver effect'
  cm_record err fetch-failed 'the server did not answer' '' 69
  assert_eq 0 "$CM_rc" "production alert retry completes ($CM_OUT)"
  assert_eq 2 "$(wc -l <"$obs/deliveries.jsonl" | tr -d ' ')" 'the same alert event was delivered twice'
  assert_eq 1 "$(wc -l <"$obs/effects.jsonl" | tr -d ' ')" 'the receiver effect stayed one'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["pending"].inspect' "$CM_DATA/messages.json")" 'acknowledgement cleared the pending event'

  g69_bundle main
  local main=$G69_B
  cp "$CM_DATA/messages.json" "$main/host/owner/messages.json" || fail 'cannot copy production message state'
  cp "$CM_PUB" "$main/status.json" || fail 'cannot copy production status'
  /usr/bin/ruby -rjson - "$G69_EV" "$obs" <<'RUBY' || fail 'cannot write alert observations'
require 'json'
events_path, obs = ARGV
deliveries = File.readlines(File.join(obs, 'deliveries.jsonl')).map(&:strip).reject(&:empty?)
effects = File.readlines(File.join(obs, 'effects.jsonl')).map(&:strip).reject(&:empty?)
acks = File.readlines(File.join(obs, 'acks.jsonl')).map(&:strip).reject(&:empty?)
File.open(events_path, 'a') do |file|
  deliveries.each_with_index do |raw, index|
    doc = JSON.parse(raw)
    file.puts JSON.generate('time' => 100 + index, 'phase' => 'before-login', 'kind' => 'delivery',
      'event_id' => doc['event_id'], 'payload' => raw)
  end
  effects.each_with_index do |raw, index|
    doc = JSON.parse(raw)
    file.puts JSON.generate('time' => 200 + index, 'phase' => 'before-login', 'kind' => 'receiver',
      'event_id' => doc['event_id'], 'payload' => raw, 'effect_id' => "eff-#{doc['event_id']}")
  end
  acks.each_with_index do |raw, index|
    doc = JSON.parse(raw)
    file.puts JSON.generate('time' => 300 + index, 'phase' => 'before-login', 'kind' => 'ack',
      'event_id' => doc['event_id'], 'exit' => doc['exit'])
  end
end
RUBY
  g69_pass C09.116 "$main"

  g69_copy_bundle "$main" changed-payload
  local changed=$G69_B
  /usr/bin/ruby -rjson - "$G69_EV" <<'RUBY' || fail 'cannot make a changed retry payload'
require 'json'
path = ARGV[0]
rows = File.readlines(path).map { |line| JSON.parse(line) }
base = rows.find { |row| row['kind'] == 'delivery' }
abort unless base
doc = JSON.parse(base['payload'])
doc['replayed'] = true
row = base.merge('payload' => JSON.generate(doc), 'time' => base['time'] + 5)
File.open(path, 'a') { |file| file.puts JSON.generate(row) }
RUBY
  g69_reject C09.116 "$changed" 'changed the payload' 'a retry with a changed alert payload'
}

t_69_6() {
  g69_new
  sv_runner_fixture
  g69_run_program <<SH
#!/bin/sh
printf '%s\\n' "\$\$" >"$SV_T/child.pid"
printf 'effect\\n' >>"$SV_T/receiver"
SH
  local run_json ask_json child_pid main state
  run_json=$(sv_service_json run always owner)
  ask_json=$(sv_service_json ask 'on call' owner)
  sv_manifest "$SV_COMMIT" "$(g69_join_json "$run_json" "$ask_json")"
  sv_engine_run "$SV_COMMIT" 'run,ask'
  local engine_result=$sv_engine_out
  g69_run_service owner ask
  assert_eq 0 "$SV_RUN_RC" "production permitted on-call run succeeds ($(<"$SV_T/run.err"))"
  child_pid=$(<"$SV_T/child.pid")
  [[ $child_pid =~ ^[0-9]+$ ]] || fail 'on-call child did not record its pid'
  assert_eq effect "$(<"$SV_T/receiver")" 'on-call child reached the receiver once'
  state=$(g69_state_path owner ask)
  assert_eq 1 "$(g69_state_field "$state" runs)" 'production on-call run recorded one run'
  assert_eq 1 "$(g69_state_field "$state" attempts)" 'production on-call run recorded one attempt'
  assert_eq 0 "$(g69_state_field "$state" last_exit)" 'production on-call run recorded its success'
  assert_eq '' "$(g69_state_field "$state" pending.state)" 'production on-call run cleared its pending effect'

  g69_bundle main
  main=$G69_B
  cp "$SV_STORE/services.json" "$main/declaration.json" || fail 'cannot copy the runtime manifest'
  cp "$state" "$main/host/state/ask.json" || fail 'cannot copy the on-call state'
  g69_publish_status "$main/status.json" "$engine_result"
  g69_event "$G69_EV" process before-login 100 service=run label=underground.svc.run pid=4101 ppid=1 user=owner command='ruby ug-run --job run'
  g69_event "$G69_EV" process before-login 101 service=ask label=ug-run.ask pid=$child_pid ppid=4200 user=agent command='ug-run ask'
  g69_event "$G69_EV" process after-login 300 service=run label=underground.svc.run pid=4101 ppid=1 user=owner command='ruby ug-run --job run'
  g69_event "$G69_EV" request before-login 110 service=ask request=req-1 start=110 end=150 pid=$child_pid exit=0 effect_id=eff-ask
  g69_event "$G69_EV" request before-login 120 service=ask request=req-2 start=120 end=121 exit=75
  g69_event "$G69_EV" lock before-login 115 service=ask lock=services-ask.lock holder_pid=$child_pid state=held
  g69_event "$G69_EV" receiver before-login 130 effect_id=eff-ask service=ask pid=$child_pid
  g69_pass C09.117 "$main"

  g69_copy_bundle "$main" second-oncall
  local duplicate=$G69_B
  g69_event "$G69_EV" process before-login 125 service=ask label=ug-run.ask pid=9999 ppid=4200 user=agent command='ug-run ask'
  g69_reject C09.117 "$duplicate" 'active on-call process' 'a second active on-call process'
}

g69_crash_ask() {
  local runner_pid child_pid i
  rm -f "$SV_T/started" "$SV_T/child.pid" || fail 'cannot clear the crash markers'
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$SV_CORE/bin/ug-run" --root "$SV_ROOT" --json ask \
    >"$SV_T/crash.out" 2>"$SV_T/crash.err" &
  runner_pid=$!
  for ((i = 0; i < 200; i++)); do
    [[ -e $SV_T/started ]] && break
    kill -0 "$runner_pid" 2>/dev/null || break
    sleep 0.05
  done
  [[ -e $SV_T/started ]] || fail 'side-effecting service did not start before the crash'
  child_pid=$(<"$SV_T/child.pid")
  kill -KILL "$runner_pid" 2>/dev/null || true
  wait "$runner_pid" 2>/dev/null || true
  kill -KILL "$child_pid" 2>/dev/null || true
}

g69_seed_ask_state() {
  local state=$1
  g69_write_state "$state" '{"format":1,"name":"ask","commit":"'"$SV_COMMIT"'","last_start":"2026-01-01T00:00:00Z","last_end":"2026-01-01T00:00:01Z","last_exit":0,"timeout":false,"limit":30,"runs":1,"failures":0,"start_failed":false}'
}

t_69_7() {
  g69_new
  sv_runner_fixture
  g69_run_program <<SH
#!/bin/sh
printf 'start\\n' >>"$SV_T/starts"
printf '%s\\n' "\$\$" >"$SV_T/child.pid"
: >"$SV_T/started"
exec sleep 30
SH
  local ask_json state pending generation confirmed absent engine_result
  ask_json=$(sv_service_json ask 'on call' owner)
  sv_manifest "$SV_COMMIT" "$ask_json"
  sv_engine_run "$SV_COMMIT" 'ask'
  state=$(g69_state_path owner ask)
  g69_seed_ask_state "$state"
  g69_crash_ask
  assert_eq 'reconcile receiver evidence before retrying' "$(g69_state_field "$state" pending.next)" 'production crash left a pending effect'
  assert_eq 1 "$(g69_state_field "$state" attempts)" 'production crash counted one attempt'
  assert_eq 0 "$(g69_state_field "$state" last_exit)" 'production crash kept the last confirmed exit'
  assert_eq '2026-01-01T00:00:01Z' "$(g69_state_field "$state" last_end)" 'production crash kept the last confirmed end'
  pending=$(g69_state_field "$state" pending.id)
  [[ $pending =~ ^[0-9a-f]{32}$ ]] || fail 'production pending effect has no action id'
  generation=$(g69_state_field "$state" pending.generation)
  [[ $generation =~ ^[1-9][0-9]*$ ]] || fail 'production pending effect has no generation'
  assert_eq "$generation" "$(g69_state_field "$state" generation)" 'production state carries the pending generation'
  g69_job_status "$G69_T/ask-job.json" ask
  assert_eq uncertain "$(sv_jget pending state <"$G69_T/ask-job.json")" 'production service status reports the uncertain effect'
  assert_eq false "$(sv_jget completed <"$G69_T/ask-job.json")" 'production service status reports no completion'
  assert_eq 1 "$(sv_jget attempts <"$G69_T/ask-job.json")" 'production service status reports one attempt'
  SV_KEEP_STATE=1 sv_engine_run "$SV_COMMIT" 'ask'
  engine_result=$sv_engine_out
  if ! /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); fs=d["facts"].map{|f| [f["name"], f["text"]]}.to_h; exit(fs["service ask uncertain effect"].to_s != "" && fs["service ask completion"]=="pending" && fs["service ask next action"].to_s.include?("reconcile receiver evidence before retrying") ? 0 : 1)' "$engine_result"; then
    fail 'production engine status does not report the uncertain effect facts'
  fi

  g69_bundle uncertain
  local uncertain=$G69_B
  cp "$state" "$uncertain/host/state/ask.json" || fail 'cannot copy uncertain state'
  cp "$G69_T/ask-job.json" "$uncertain/host/job-status.json" || fail 'cannot copy uncertain job status'
  cp "$SV_STORE/services.json" "$uncertain/declaration.json" || fail 'cannot copy runtime manifest'
  g69_publish_status "$uncertain/status.json" "$engine_result"
  g69_event "$G69_EV" action before-login 100 state=dispatched effect_id=$pending attempt=1 service=ask
  g69_pass C09.118 "$uncertain"

  g69_copy_bundle "$uncertain" blind-retry
  local blind=$G69_B
  g69_event "$G69_EV" action before-login 155 state=retried effect_id=$pending attempt=2 service=ask
  g69_reject C09.118 "$blind" 'blind retry' 'a retry without an absence probe'

  g69_copy_bundle "$uncertain" completed-claim
  local completed=$G69_B
  /usr/bin/ruby -rjson - "$completed/status.json" <<'RUBY' || fail 'cannot change the completion claim'
require 'json'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['facts'].each { |fact| fact['text'] = 'completed' if fact['name'] == 'service ask completion' }
File.write(path, JSON.generate(doc) + "\n")
RUBY
  g69_reject C09.118 "$completed" 'completed effect while pending' 'a completion claim for an uncertain effect'

  local receipts=$SV_ROOT/owner/receipts receipt=$SV_ROOT/owner/receipts/ask.receipt.json
  mkdir -p "$receipts" || fail 'cannot make the receipt folder'
  chmod 700 "$receipts" || fail 'cannot restrict the receipt folder'
  /usr/bin/ruby -rjson - "$receipt" "$pending" "$generation" <<'RUBY' || fail 'cannot write the reconcile receipt'
require 'json'
file, action, generation = ARGV
File.write(file, JSON.generate('format' => 1, 'service' => 'ask', 'action' => action,
  'generation' => generation.to_i, 'outcome' => 'confirmed') + "\n")
RUBY
  chmod 600 "$receipt" || fail 'cannot restrict the receipt file'
  g69_run_service owner --reconcile ask
  assert_eq 0 "$SV_RUN_RC" "production reconciliation confirms the effect ($(<"$SV_T/run.err"))"
  assert_eq confirmed "$(g69_state_field "$state" last_reconcile)" 'confirmed reconciliation records the outcome'
  assert_eq 1 "$(g69_state_field "$state" attempts)" 'confirmed reconciliation keeps attempts'
  assert_eq "$generation" "$(g69_state_field "$state" generation)" 'confirmed reconciliation retains generation'
  g69_job_status "$G69_T/ask-job.json" ask
  assert_eq true "$(sv_jget completed <"$G69_T/ask-job.json")" 'confirmed service status reports completion'
  SV_KEEP_STATE=1 sv_engine_run "$SV_COMMIT" 'ask'
  engine_result=$sv_engine_out
  g69_bundle confirmed
  confirmed=$G69_B
  cp "$state" "$confirmed/host/state/ask.json" || fail 'cannot copy confirmed state'
  cp "$G69_T/ask-job.json" "$confirmed/host/job-status.json" || fail 'cannot copy confirmed job status'
  cp "$SV_STORE/services.json" "$confirmed/declaration.json" || fail 'cannot copy runtime manifest'
  g69_publish_status "$confirmed/status.json" "$engine_result"
  g69_event "$G69_EV" action before-login 100 state=dispatched effect_id=$pending attempt=1 service=ask
  g69_event "$G69_EV" action before-login 160 state=reconciled effect_id=$pending service=ask
  g69_event "$G69_EV" receiver before-login 120 effect_id=$pending service=ask
  g69_pass C09.118 "$confirmed"

  g69_copy_bundle "$confirmed" wrong-effect
  local wrong=$G69_B
  /usr/bin/ruby -rjson - "$wrong/observer/events.jsonl" <<'RUBY' || fail 'cannot change the confirmed receiver effect id'
require 'json'
path = ARGV[0]
rows = File.readlines(path).reject(&:empty?).map { |line| JSON.parse(line) }
rows.each { |row| row['effect_id'] = 'eff-other' if row['kind'] == 'receiver' }
File.write(path, rows.map { |row| JSON.generate(row) }.join("\n") + "\n")
RUBY
  g69_reject C09.118 "$wrong" 'confirmed effect' 'a confirmed receiver effect with another action id'

  g69_seed_ask_state "$state"
  g69_crash_ask
  pending=$(g69_state_field "$state" pending.id)
  generation=$(g69_state_field "$state" pending.generation)
  /usr/bin/ruby -rjson - "$receipt" "$pending" "$generation" <<'RUBY' || fail 'cannot write the absent reconcile receipt'
require 'json'
file, action, generation = ARGV
File.write(file, JSON.generate('format' => 1, 'service' => 'ask', 'action' => action,
  'generation' => generation.to_i, 'outcome' => 'absent') + "\n")
RUBY
  chmod 600 "$receipt" || fail 'cannot restrict the receipt file'
  g69_run_service owner --reconcile ask
  assert_eq 0 "$SV_RUN_RC" "production reconciliation proves absence ($(<"$SV_T/run.err"))"
  assert_eq absent "$(g69_state_field "$state" last_reconcile)" 'absence reconciliation records the outcome'
  assert_eq '' "$(g69_state_field "$state" pending.state)" 'absence reconciliation cleared pending'
  assert_eq 1 "$(g69_state_field "$state" runs)" 'absence reconciliation keeps runs'
  assert_eq 0 "$(g69_state_field "$state" last_exit)" 'absence reconciliation keeps the last confirmed exit'
  assert_eq "$generation" "$(g69_state_field "$state" generation)" 'absence reconciliation retains generation'
  g69_job_status "$G69_T/ask-job.json" ask
  assert_eq true "$(sv_jget completed <"$G69_T/ask-job.json")" 'absence service status reports completion'
  SV_KEEP_STATE=1 sv_engine_run "$SV_COMMIT" 'ask'
  engine_result=$sv_engine_out
  g69_bundle absent
  absent=$G69_B
  cp "$state" "$absent/host/state/ask.json" || fail 'cannot copy absent state'
  cp "$G69_T/ask-job.json" "$absent/host/job-status.json" || fail 'cannot copy absent job status'
  cp "$SV_STORE/services.json" "$absent/declaration.json" || fail 'cannot copy runtime manifest'
  g69_publish_status "$absent/status.json" "$engine_result"
  g69_event "$G69_EV" action before-login 100 state=dispatched effect_id=$pending attempt=1 service=ask
  g69_event "$G69_EV" action before-login 150 state=probed effect_id=$pending observed=absent
  g69_event "$G69_EV" action before-login 160 state=retried effect_id=$pending attempt=2 service=ask
  g69_pass C09.118 "$absent"
}

t_69_8() {
  g69_new
  sv_runner_fixture
  sv_place_prog "$SV_COMMIT" bin/off
  local off_prog=$SV_STORE/$SV_COMMIT/bin/off
  chmod u+w "$off_prog" || fail 'cannot open the disabled program'
  cat >"$off_prog" <<SH
#!/bin/sh
printf 'ran\\n' >>"$SV_T/off.starts"
SH
  chmod 555 "$off_prog" || fail 'cannot protect the disabled program'
  sv_place_prog "$SV_COMMIT" bin/boom
  local boom_prog=$SV_STORE/$SV_COMMIT/bin/boom
  chmod u+w "$boom_prog" || fail 'cannot open the crash program'
  cat >"$boom_prog" <<SH
#!/bin/sh
printf 'ran\\n' >>"$SV_T/boom.starts"
exit 7
SH
  chmod 555 "$boom_prog" || fail 'cannot protect the crash program'
  local off_json boom_json state main engine_result
  off_json=$(sv_service_json off always owner bin/off)
  boom_json=$(sv_service_json boom always owner bin/boom)
  sv_manifest "$SV_COMMIT" "$(g69_join_json "$off_json" "$boom_json")"
  sv_engine_run "$SV_COMMIT" 'boom'
  g69_run_service owner --job off
  assert_eq 2 "$SV_RUN_RC" 'production runner refuses the disabled service'
  [[ ! -e $SV_T/off.starts ]] || fail 'production disabled service started a process'
  state=$(g69_state_path owner boom)
  local attempt
  for attempt in 1 2 3; do
    if [[ $attempt -gt 1 ]]; then
      /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d.delete("restart_after"); File.write(p, JSON.generate(d)+"\n")' "$state" ||
        fail 'cannot clear the production backoff'
      chmod 600 "$state" || fail 'cannot protect the production state'
    fi
    g69_run_service owner --job boom
    assert_eq 7 "$SV_RUN_RC" "production crash attempt $attempt exits with the child code"
  done
  assert_eq 3 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'production crash loop made three attempts'
  assert_eq true "$(g69_state_field "$state" crash_loop)" 'production crash loop stopped'
  assert_eq true "$(g69_state_field "$state" unready)" 'production crash loop is unready'
  assert_eq 'service exited immediately after each start (exit 7)' "$(g69_state_field "$state" cause)" 'production crash loop records its cause'
  assert_eq 3 "$(g69_state_field "$state" attempts)" 'production crash loop counted three attempts'
  assert_eq '' "$(g69_state_field "$state" restart_after)" 'production crash loop cleared its backoff'
  g69_run_service owner --job boom
  assert_eq 77 "$SV_RUN_RC" 'production stopped crash loop refuses further starts'
  assert_contains 'crash loop: restarts stopped' "$(<"$SV_T/run.err")" 'production stopped crash loop names the stop'
  assert_contains 'stop restarting, inspect the crash cause and repair before retrying' "$(<"$SV_T/run.err")" 'production stopped crash loop gives the repair action'
  assert_eq 3 "$(wc -l <"$SV_T/boom.starts" | tr -d ' ')" 'production stopped crash loop started no further child'
  assert_eq 3 "$(g69_state_field "$state" attempts)" 'production stopped crash loop added no attempt'
  g69_job_status "$G69_T/boom-job.json" boom
  assert_eq true "$(sv_jget unready <"$G69_T/boom-job.json")" 'production service status reports unready'
  assert_eq true "$(sv_jget crash_loop <"$G69_T/boom-job.json")" 'production service status reports the crash loop'
  assert_eq 'service exited immediately after each start (exit 7)' "$(sv_jget cause <"$G69_T/boom-job.json")" 'production service status reports the cause'
  SV_KEEP_STATE=1 sv_engine_run "$SV_COMMIT" 'boom'
  engine_result=$sv_engine_out
  if ! /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit(d["problems"].any?{|p| p["id"]=="service:boom" && p["text"].to_s.include?("crash loop: restarts stopped")} ? 0 : 1)' "$engine_result"; then
    fail 'production engine status does not report the stopped crash loop'
  fi

  g69_bundle main
  main=$G69_B
  cp "$state" "$main/host/state/boom.json" || fail 'cannot copy crash-loop state'
  cp "$G69_T/boom-job.json" "$main/host/job-status.json" || fail 'cannot copy crash-loop job status'
  cp "$SV_STORE/services.json" "$main/declaration.json" || fail 'cannot copy runtime manifest'
  g69_publish_status "$main/status.json" "$engine_result"
  g69_event "$G69_EV" process before-login 100 service=boom label=underground.svc.boom pid=5100 ppid=1 user=owner command='ruby ug-run --job boom'
  g69_event "$G69_EV" run before-login 110 service=boom attempt=1 pid=5001 exit=7
  g69_event "$G69_EV" run before-login 130 service=boom attempt=2 pid=5002 exit=7
  g69_event "$G69_EV" run before-login 170 service=boom attempt=3 pid=5003 exit=7
  g69_pass C09.119 "$main"

  g69_copy_bundle "$main" disabled-run
  local disabled=$G69_B
  g69_event "$G69_EV" run before-login 120 service=off run_id=bad-off slot=slot-1 exit=0 effect_id=eff-off
  g69_reject C09.119 "$disabled" 'disabled service' 'a disabled service that ran'

  g69_copy_bundle "$main" disabled-status
  local bad_status=$G69_B
  /usr/bin/ruby -rjson - "$bad_status/status.json" <<'RUBY' || fail 'cannot mark the disabled service on in status'
require 'json'
path = ARGV[0]
doc = JSON.parse(File.read(path))
doc['facts'].each { |fact| fact['text'] = 'on (always)' if fact['name'] == 'service off' }
File.write(path, JSON.generate(doc) + "\n")
RUBY
  g69_reject C09.119 "$bad_status" 'disabled service' 'a disabled service status marked on'

  g69_copy_bundle "$main" endless-crash
  local endless=$G69_B
  g69_event "$G69_EV" run before-login 210 service=boom attempt=4 pid=5004 exit=7
  g69_event "$G69_EV" run before-login 260 service=boom attempt=5 pid=5005 exit=7
  g69_event "$G69_EV" run before-login 320 service=boom attempt=6 pid=5006 exit=7
  g69_reject C09.119 "$endless" 'crash attempts' 'a crash loop that did not stop after bounded attempts'
}

t_69_9() {
  g69_new
  local rc=0 out
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" --help 2>&1) || rc=$?
  assert_eq 0 "$rc" "--help exits 0"
  [[ -n $out ]] || fail '--help printed nothing'

  rc=0
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" 2>&1) || rc=$?
  assert_eq 64 "$rc" 'missing --case is refused'

  rc=0
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" --check --case C09.999 2>&1) || rc=$?
  assert_eq 64 "$rc" 'an unknown case is refused'

  rc=0
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" --observe /Library/Underground --case C09.112 2>&1) || rc=$?
  assert_eq 77 "$rc" 'a live system path is refused'
  assert_contains 'live or system path' "$out" 'the live path refusal names the forbidden path'

  ln -s "$G69_T" "$G69_T/alias" || fail 'cannot make the symlink probe'
  rc=0
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" --observe "$G69_T/alias" --case C09.112 2>&1) || rc=$?
  assert_eq 77 "$rc" 'a symlinked bundle is refused'
  assert_contains 'symlink not allowed' "$out" 'the symlink refusal names the link'

  g69_bundle incoming
  rm -f "$G69_B/observer/events.jsonl" || fail 'cannot remove the observer events'
  g69_reject C09.118 "$G69_B" 'missing observer/events.jsonl' 'an incomplete observation bundle'

  rc=0
  out=$(env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$G69_HOME" TMPDIR="$G69_TMP" \
    "$G69_DRIVER" --check --case C09.112 2>&1) || rc=$?
  assert_eq 77 "$rc" 'the device-only check skips without opt-in'
  assert_contains 'skip C09.112 sync_tools_start_before_login_single_instance:' "$out" 'the device-only skip names the case and proof'
  assert_contains 'external proof trigger:' "$out" 'the skip names the external proof trigger'
  assert_contains '--case C09.112' "$out" 'the trigger names the case'
}
