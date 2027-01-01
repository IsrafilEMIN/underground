#!/bin/bash

svs_run() {
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    PS_FOLDER=$SVS_ROOT
    PS_PUBLISHED=$SVS_PUBLISHED
    PS_OWNER_UID=$(/usr/bin/id -u)
    "$@"
  ) 2>"$SVS_ERR"
}

svs_check() {
  local want=$1 mpath=$2 marker=$3 what=$4 text=${5:-} rc=0
  svs_run ps_check_proof_status "$mpath" "$marker" >/dev/null || rc=$?
  assert_eq "$want" "$rc" "$what: exit $rc ($(<"$SVS_ERR"))"
  [[ -z $text ]] || assert_contains "$text" "$(<"$SVS_ERR")" "$what reports"
}

svs_manifest() {
  printf '{"format":1,"commit":"%s","real_commit":"%s"}\n' "$SVS_A" "${1-}" >"$SVS_MPATH"
}

svs_status() {
  printf '{"format":1,"facts":[{"name":"delivered commit","text":"%s"}]}\n' "$1" >"$SVS_PUBLISHED"
}

svs_marker() {
  local dir=$SVS_ROOT/config/$1/$2
  mkdir -p "$dir" || fail "cannot create marker dir $dir"
  printf '%s-marker %s\n' "$2" "$3" >"$dir/marker.txt"
}

t_50_93() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    PS_OWNER_UID=$(/usr/bin/id -u)
    ps_make_work
    local work=$PS_WORK rc=0 name
    local runtime='proof-services-old.marker.rb pslowtick.err switch.json.err agent.in collect-restore.tmp collect-state
      collect-cleanup-state collect-cleanup.out collect-cleanup.err collect-fail.step collect-fail.msg collect-fail.diag
      collect-failures.log'
    trap 'if [[ -d $work && ! -L $work ]]; then
      for name in $runtime; do /bin/rm -f -- "$work/$name"; done
      /bin/rm -f -- "$work"/{.prove-services-owned,.unrecognized,withdraw-check.err,withdraw-approve.log,proof-services-old.marker.sh,install.log,checkout/evidence}
      /bin/rmdir "$work/checkout" "$work" 2>/dev/null || :
    fi' EXIT
    mkdir "$work/checkout" || exit 91
    printf 'keep\n' >"$work/checkout/evidence"
    : >"$work/withdraw-check.err"
    : >"$work/withdraw-approve.log"
    : >"$work/proof-services-old.marker.sh"
    for name in $runtime; do : >"$work/$name"; done
    : >"$work/.unrecognized"
    ps_remove_work 2>"$UG_TMPDIR/err" || rc=$?
    [[ $rc == 1 && $(<"$UG_TMPDIR/err") == *'.unrecognized'* ]] || exit 92
    [[ -f $work/.unrecognized && -f $work/checkout/evidence && -f $work/.prove-services-owned ]] || exit 93
    /bin/rm "$work/.unrecognized" || exit 94
    ln -s "$UG_TMPDIR/err" "$work/install.log" || exit 95
    if ps_remove_work 2>"$UG_TMPDIR/link.err"; then exit 96; fi
    [[ -L $work/install.log && -f $UG_TMPDIR/err && -f $work/withdraw-approve.log ]] || exit 97
    /bin/rm "$work/install.log" || exit 98
    ps_remove_work || exit 99
    [[ ! -e $work && -z $PS_WORK ]]
  ) || fail "proof cleanup failed at step $?: unknown entries and links must preserve evidence; known artifacts must be removed"
}

t_50_43() {
  ug_mktemp_dir
  SVS_T=$UG_TMPDIR
  SVS_ROOT=$SVS_T/root
  SVS_PUBLISHED=$SVS_T/underground.json
  SVS_ERR=$SVS_T/stderr
  SVS_A=0123456789abcdef0123456789abcdef01234567
  SVS_GEN=${SVS_A}0123456789abcdef01234567
  SVS_B=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  SVS_C=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  SVS_D=cccccccccccccccccccccccccccccccccccccccc
  SVS_MPATH=$SVS_ROOT/owner/places/$SVS_A.json
  SVS_MARKER_SVC=$SVS_ROOT/config/$SVS_A/proof-services/marker.txt
  SVS_MARKER_TOOLS=$SVS_ROOT/config/$SVS_A/proof-tools/marker.txt
  mkdir -p "$SVS_ROOT/owner/places" || fail 'cannot create status fixture'
  svs_marker "$SVS_A" proof-services 11111111111111111111111111111111
  svs_marker "$SVS_A" proof-tools 11111111111111111111111111111111

  svs_manifest "$SVS_A"
  svs_status "$SVS_A"
  svs_check 0 "$SVS_MPATH" "$SVS_MARKER_TOOLS" 'ordinary matching status'

  local generation="$SVS_ROOT/owner/places/$SVS_GEN.json" body
  printf '{"format":1,"commit":"%s","real_commit":"%s"}\n' "$SVS_GEN" "$SVS_A" >"$generation"
  svs_marker "$SVS_GEN" proof-services 11111111111111111111111111111111
  svs_check 0 "$generation" "$SVS_ROOT/config/$SVS_GEN/proof-services/marker.txt" 'held generation uses the source commit'

  svs_status "$SVS_B"
  svs_check 77 "$SVS_MPATH" "$SVS_MARKER_SVC" 'unrelated status' \
    'published status does not belong to the retained proof'

  printf '{"format":1,"facts":[]}\n' >"$SVS_PUBLISHED"
  svs_check 77 "$SVS_MPATH" "$SVS_MARKER_SVC" 'missing delivered commit fact' \
    'published status does not belong to the retained proof'

  printf '{"format":1,"real_commit":"not-a-commit"}\n' >"$SVS_MPATH"
  svs_status "$SVS_A"
  svs_check 77 "$SVS_MPATH" "$SVS_MARKER_SVC" 'invalid places manifest' \
    'has no valid real_commit'

  svs_manifest "$SVS_A"
  svs_status "$SVS_C"
  svs_marker "$SVS_C" proof-services 11111111111111111111111111111111
  svs_check 0 "$SVS_MPATH" "$SVS_MARKER_SVC" 'stale same-marker status recovery'

  svs_status "$SVS_D"
  svs_marker "$SVS_D" proof-services 22222222222222222222222222222222
  svs_check 77 "$SVS_MPATH" "$SVS_MARKER_SVC" 'different-marker status rejection' \
    'published status does not belong to the retained proof'

  printf '{"format":1,"enabled":["two","one"]}\n' >"$SVS_ROOT/owner/services.state.json"
  assert_eq one,two "$(svs_run ps_owner_enabled_list)" 'enabled names are sorted'
  for body in '{"format":2,"enabled":["one"]}' '{"format":1,"enabled":"one"}' '{not json'; do
    printf '%s\n' "$body" >"$SVS_ROOT/owner/services.state.json"
    assert_eq '<unreadable>' "$(svs_run ps_owner_enabled_list)" "invalid enabled state is unreadable: $body"
  done
}

svs_proof_checkout() {
  local c=$1 tool=$2 alt=$3
  mkdir -p "$c/proof-services/owner" || fail 'cannot create proof checkout fixture'
  printf 'owner_only:\n  - proof-services/owner\n' >"$c/places.yml"
  : >"$c/proof-services/owner/own.sh"
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    PS_CHECKOUT=$c
    PS_TOOL_NAME=$tool
    PS_TOOL_ALT=$alt
    ps_write_failure_program
    ps_write_services_yml
  ) 2>"$UG_TMPDIR/yml.err" || fail "cannot write proof services.yml: $(<"$UG_TMPDIR/yml.err")"
}

t_50_94() {
  ug_mktemp_dir
  local c=$UG_TMPDIR/checkout
  svs_proof_checkout "$c" proof-tool 1.0.0
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices - "$c" <<'RUBY' || fail 'late launchd wakes did not produce three pfail failures after the initial success'
root = ARGV.fetch(0)
entry = UG::Services.parse_services(root, { 'proof-tool' => '1.0.0' }).find { |s| s['name'] == 'pfail' }
runner = UG::Services::Runner.new(root, {}, 'owner')
program = File.join(root, entry.fetch('run').first.sub(/\Astore:/, ''))
# The recorded times are completion times. Exercise both sides of a one-second boundary.
[[0, 10, 21, 31, 41], [0, 10, 20, 30, 41]].each_with_index do |times, i|
  [0, 1].each do |offset|
    state = {}
    exits = []
    home = File.join(root, "home-#{i}-#{offset}")
    times.each do |elapsed|
      now = Time.at(1000 + elapsed - (elapsed.zero? ? offset : 0)).utc
      decision = UG::Schedule.decision(entry, state, now)
      state.merge!(decision.fetch('updates'))
      next unless decision.fetch('run')
      system({ 'HOME' => home }, '/bin/sh', program, err: File::NULL)
      exits << $?.exitstatus
    end
    abort "pfail exits #{exits.inspect} at #{times.inspect}, offset #{offset}" unless exits.take(4) == [0, 3, 3, 3]
  end
end
RUBY
}

t_50_45() {
  ug_mktemp_dir
  local t=$UG_TMPDIR c=$UG_TMPDIR/checkout out tool=proof-tool alt=1.0.0
  svs_proof_checkout "$c" "$tool" "$alt"
  cat >"$t/aone.rb" <<'RUBY'
require 'services'
root, tool, alt = ARGV
entry = UG::Services.parse_services(root, { tool => alt }).find { |s| s['name'] == 'aone' }
abort 'proof services.yml has no aone service' unless entry
runner = UG::Services::Runner.new(root, {}, 'agent')
[%w[--status], %w[--job job-5], %w[--job 1], ['--job', 'a' * 40]].each do |args|
  runner.check_args!(entry, args)
end
[%w[--evil], %w[-x], %w[--job BAD], ['--job', 'a' * 41]].each do |args|
  begin
    runner.check_args!(entry, args)
    abort "aone accepted #{args.inspect}"
  rescue UG::Error => e
    raise unless e.code == 2 && e.id == 'service-refused'
  end
end
puts 'ok'
RUBY
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$t/aone.rb" "$c" "$tool" "$alt" 2>&1) ||
    fail "aone parser check failed: $out"
  assert_eq ok "$out" 'proof aone allowed argument boundaries'
}

t_50_46() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    PS_WORK=$UG_TMPDIR
    local attempts text lock='another service update is running'
    ps_switch_once() {
      attempts=$((attempts + 1))
      if (( attempts == 1 )); then
        PS_SWITCH_RC=75
        PS_SWITCH_OUT="{\"format\":1,\"code\":75,\"id\":\"switch-busy\",\"text\":\"$text\"}"
      else
        PS_SWITCH_RC=2
        PS_SWITCH_OUT='{"format":1,"code":2,"id":"switch-refused","text":"service atick is already on"}'
      fi
      printf '%s\n' "$PS_SWITCH_OUT" >"$PS_WORK/switch.json"
    }

    attempts=0
    text=$lock
    ps_switch_capture on atick
    assert_eq 2 "$PS_SWITCH_RC" 'duplicate start is still refused after sync releases the lock'
    assert_contains 'already on' "$PS_SWITCH_OUT" 'duplicate refusal replaces the lock message'

    attempts=0
    text='service pslow is still running'
    ps_switch_capture off pslow
    assert_eq 75 "$PS_SWITCH_RC" 'a running service is not retried'

    attempts=0
    text=$lock
    sleep() { SECONDS=$((SECONDS + 11)); }
    ps_switch_capture on atick
    assert_eq 75 "$PS_SWITCH_RC" 'lock contention past the deadline remains a failure'
  ) || fail 'service switch contention check failed'
}

t_50_52() {
  csy_install_without_links
  local name repo=$CS_DIR/repo alert=$CS_DIR/bin/alert alerts=$CS_DIR/alerts.jsonl status=$CS_PUBLISHED/underground.json
  name=$(ca_test_name "$(id -un)")
  mkdir -p "$CS_DIR/bin" "$CS_DIR/agent_home" || fail 'cannot create sync fixture dirs'
  printf '#!/bin/sh\n[ ! -e "$2" ] || exit 1\ncat >> "$1"\n' >"$alert" || fail 'cannot write alert command'
  chmod +x "$alert"
  cat >>"$CS_CONFIG" <<EOF
alert:
  - $alert
  - $alerts
  - $CS_DIR/alert.fail
EOF
  cat >"$CS_ROOT/lib/cs52_etc.rb" <<RUBY
require 'etc'
module Etc
  class << self
    alias_method :__cs52_getpwnam, :getpwnam
    def getpwnam(name)
      return Struct.new(:name, :dir, :uid).new(name, "$CS_DIR/agent_home", 1000) if name == "$name"
      __cs52_getpwnam(name)
    end
  end
end
RUBY
  /usr/bin/ruby -e 'p=ARGV[0]; s=File.read(p); File.write(p, s.sub(/\A#!.*\n/) { |h| h + "require_relative \x27../lib/cs52_etc\x27\n" })' "$CS_BIN" ||
    fail 'cannot add the test account stub'
  export GIT_AUTHOR_NAME=example GIT_AUTHOR_EMAIL=example@example.org GIT_COMMITTER_NAME=example GIT_COMMITTER_EMAIL=example@example.org
  git init -q --bare "$CS_DIR/server.git" && git init -q -b next "$repo" || fail 'cannot create the sync source'
  printf 'places: [{from: item.txt}]\n' >"$repo/places.yml"
  printf 'good\n' >"$repo/item.txt"
  cat >"$repo/services.yml" <<'YAML'
format: 1
services:
  - name: pfail
    run: ["store:bin/missing"]
    as: owner
    when: always
    limit: none
YAML
  printf '%s\n' '{"format":1,"enabled":["pfail"]}' >"$CS_ROOT/owner/services.state.json" || fail 'cannot enable the failing service'
  git -C "$repo" add . && git -C "$repo" commit -qm first && git -C "$repo" push -q "$CS_DIR/server.git" next ||
    fail 'cannot publish the sync source'

  csy_run --json
  assert_eq 0 "$CS_RC" "first sync with a failing service succeeds: $CS_OUT"
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["state"]=="attention" && d["messages"].any?{|m| m["id"]=="service:pfail"} && d["facts"].any?{|f| f["name"]=="service pfail" && f["text"].include?("missing")}' "$status" ||
    fail 'first sync publishes the service problem and fact'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls.length==1 && ls[0]["event"]=="begin" && ls[0]["id"]=="service:pfail"' "$alerts" ||
    fail 'first sync sends one begin alert'

  cp "$status" "$CS_DIR/before.json" && cp "$CS_ROOT/owner/messages.json" "$CS_DIR/before-messages.json" &&
    cp "$CS_ROOT/owner/log.jsonl" "$CS_DIR/before-log" || fail 'cannot snapshot the published status'
  exec 8>>"$CS_ROOT/owner/services.lock"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' || fail 'cannot hold services.lock'
  csy_run --json
  exec 8>&-
  assert_eq 75 "$CS_RC" "sync during a service switch exits 75: $CS_OUT"
  /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); exit 1 unless d["format"]==1 && d["code"]==75 && d["id"]=="services-busy"' <<<"$CS_OUT" ||
    fail "busy sync does not report services-busy: $CS_OUT"
  cmp -s "$CS_DIR/before.json" "$status" || fail 'busy sync changed the published status'
  cmp -s "$CS_DIR/before-messages.json" "$CS_ROOT/owner/messages.json" || fail 'busy sync changed the message state'
  cmp -s "$CS_DIR/before-log" "$CS_ROOT/owner/log.jsonl" || fail 'busy sync wrote the log'
  assert_eq 1 "$(wc -l <"$alerts" | tr -d ' ')" 'busy sync sends no alert'

  csy_run --json
  assert_eq 0 "$CS_RC" "sync after release succeeds: $CS_OUT"
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); s=JSON.parse(File.read(ARGV[1])); exit 1 unless d["state"]=="attention" && d["messages"].any?{|m| m["id"]=="service:pfail"} && d["facts"].any?{|f| f["name"]=="service pfail"} && s["run"]==2' "$status" "$CS_ROOT/owner/messages.json" ||
    fail 'sync after release keeps the service problem and skips the busy run'
  assert_eq 1 "$(wc -l <"$alerts" | tr -d ' ')" 'sync after release does not alert again'

  printf '%s\n' '{"format":1,"enabled":[]}' >"$CS_ROOT/owner/services.state.json" || fail 'cannot disable the failing service'
  csy_run --json
  assert_eq 0 "$CS_RC" "sync after the service turns off succeeds: $CS_OUT"
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["state"]=="ok" && d["messages"].empty? && d["facts"].any?{|f| f["name"]=="service pfail" && f["text"]=="off"}' "$status" ||
    fail 'sync after recovery clears the service problem'
  /usr/bin/ruby -rjson -e 'ls=File.read(ARGV[0]).lines.map{|l| JSON.parse(l)}; exit 1 unless ls.length==2 && ls[0]["event"]=="begin" && ls[1]["event"]=="end" && ls[1]["id"]=="service:pfail"' "$alerts" ||
    fail 'sync after recovery ends the service alert'
}

t_50_104() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    local t=$UG_TMPDIR calls=$UG_TMPDIR/calls checkout=$UG_TMPDIR/checkout rc=0
    mkdir -p "$checkout/.git" || exit 91
    printf 'format: 1\nservices: []\n' >"$checkout/services.yml" || exit 92
    PS_WORK=$t
    PS_RUNTIME_OWNED=1
    PS_RUNTIME_INSTALLED=1
    PS_CHECKOUT=$checkout
    PS_LAST_COMMIT=''
    ps_runtime_is_ours() { return 0; }
    ps_stop_lock_helper() { printf 'lock\n' >>"$calls"; }
    ps_disable_all_services() { printf 'disable\n' >>"$calls"; }
    ps_stop_fixture_jobs() { printf 'fixtures %s\n' "${1:-none}" >>"$calls"; }
    ps_stop_fixture_markers() { printf 'markers\n' >>"$calls"; }
    pd_stop_holder() { printf 'holder\n' >>"$calls"; }
    svc_fail=none
    svc_approve=0
    svc_wait=0
    ps_git() {
      local args="$*"
      printf 'git %s\n' "$args" >>"$calls"
      case $args in
        *" add -A"*) [[ $svc_fail != add ]] || return 1 ;;
        *" diff --cached --quiet"*) return 1 ;;
        *" commit "*) [[ $svc_fail != commit ]] || return 1 ;;
        *" push "*) [[ $svc_fail != push ]] || return 1 ;;
        *" rev-parse HEAD"*) printf '0123456789abcdef0123456789abcdef01234567\n' ;;
      esac
      return 0
    }
    ps_approve_withdrawal() {
      printf 'approve\n' >>"$calls"
      if (( svc_approve == 0 )); then
        printf 'FAIL: withdrawal plan is missing\n' >&2
        exit 2
      fi
    }
    ps_wait_status_ok() {
      printf 'wait %s %s\n' "$#" "${2:-default}" >>"$calls"
      if (( svc_wait == 0 )); then
        printf 'FAIL: timed out waiting for status\n' >&2
        return 124
      fi
    }
    : >"$calls"
    ps_cleanup_services 2>"$t/err" || rc=$?
    assert_eq 1 "$rc" 'cleanup fails when withdrawal approval exits'
    assert_contains 'proof cleanup: withdrawal approval failed (exit 2)' "$(<"$t/err")" \
      'cleanup reports the approval failure'
    assert_contains 'FAIL: withdrawal plan is missing' "$(<"$t/err")" \
      'cleanup keeps the approval diagnostics'
    assert_eq 'lock disable fixtures holder markers' \
      "$(/usr/bin/awk 'NR <= 5 { printf "%s%s", (NR > 1 ? " " : ""), $1 }' "$calls")" \
      'cleanup stops services and holder before removing markers'
    assert_contains 'fixtures --keep-markers' "$(<"$calls")" \
      'cleanup defers marker removal until the holder check'
    if /usr/bin/grep -q '^wait ' "$calls"; then exit 93; fi

    svc_fail=push
    svc_approve=1
    : >"$calls"
    rc=0
    ps_cleanup_services 2>"$t/err" || rc=$?
    assert_eq 1 "$rc" 'cleanup fails when the cleanup push fails'
    assert_contains 'proof cleanup: cannot push the empty services.yml' "$(<"$t/err")" \
      'cleanup reports the push failure'
    if /usr/bin/grep -q '^approve$' "$calls"; then exit 94; fi
    if /usr/bin/grep -q '^wait ' "$calls"; then exit 95; fi
    assert_contains 'fixtures --keep-markers' "$(<"$calls")" \
      'cleanup still stopped fixtures after a push failure'

    svc_fail=none
    svc_approve=1
    svc_wait=0
    : >"$calls"
    rc=0
    ps_cleanup_services 2>"$t/err" || rc=$?
    assert_eq 1 "$rc" 'cleanup fails when delivery is not confirmed'
    assert_contains 'proof cleanup: delivery of' "$(<"$t/err")" \
      'cleanup reports the missing delivery confirmation'
    assert_contains 'wait 1 default' "$(<"$calls")" \
      'cleanup waits with the normal status deadline'

    svc_wait=1
    : >"$calls"
    rc=0
    ps_cleanup_services 2>"$t/err" || rc=$?
    assert_eq 0 "$rc" 'cleanup succeeds when delivery is confirmed'
  ) || fail 'service proof cleanup failure-path check failed'
}

t_50_105() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    local t=$UG_TMPDIR calls=$UG_TMPDIR/calls owner=$UG_TMPDIR/owner agent=$UG_TMPDIR/agent rc=0 n
    local ostate=$owner/.local/state/underground/services
    local astate=$agent/.local/state/underground/services
    mkdir -p "$ostate" "$astate" "$agent/Library/LaunchAgents" || exit 91
    for n in ptick pat; do
      : >"$ostate/$n.json"
      : >"$ostate/$n.log"
      : >"$ostate/$n.lock"
    done
    for n in atick aone; do
      : >"$astate/$n.json"
      : >"$astate/$n.log"
      : >"$astate/$n.lock"
    done
    : >"$ostate/proof-services-resource.marker"
    : >"$ostate/proof-services-holder.marker"
    : >"$ostate/proof-services-old.marker"
    PS_FIXTURE_OWNED=1
    PS_SSH_OPEN=1
    PS_OWNER_UID=$(/usr/bin/id -u)
    PS_ACCOUNT_UID=501
    PS_OWNER_HOME=$owner
    PS_AGENT_HOME=$agent
    PS_FIXTURE_NAMES=(atick aone ptick pat)
    ps_owner_plist_is_ours() { return 1; }
    ps_manifest_has_service() { return 1; }
    ps_agent_plist_is_ours() {
      [[ $2 == atick || $2 == aone ]]
    }
    ps_agent_capture() {
      printf 'agent %s\n' "$1" >>"$calls"
      PS_AGENT_RC=0
      return 0
    }
    ps_agent_sh() {
      printf 'agent-sh %s\n' "$1" >>"$calls"
      PS_AGENT_RC=0
      return 0
    }
    ps_wait_unloaded() {
      printf 'wait-unloaded %s %s\n' "$1" "$2" >>"$calls"
      [[ $1 != agent || $2 != underground.svc.atick ]]
    }
    ps_stop_old_job() { printf 'old\n' >>"$calls"; return 0; }
    ps_stop_fixture_jobs 2>"$t/err" || rc=$?
    assert_eq 1 "$rc" 'fixture cleanup reports an unconfirmed agent stop'
    assert_contains 'cannot confirm removal of agent job atick' "$(<"$t/err")" \
      'cleanup reports the SSH removal failure'
    [[ -e $astate/atick.json && -e $astate/atick.log && -e $astate/atick.lock ]] ||
      fail 'unconfirmed agent job state was removed'
    [[ ! -e $ostate/ptick.json && ! -e $ostate/ptick.lock && ! -e $ostate/pat.json ]] ||
      fail 'remaining owner fixture state was not cleaned after the SSH failure'
    [[ ! -e $ostate/proof-services-resource.marker &&
       ! -e $ostate/proof-services-holder.marker &&
       ! -e $ostate/proof-services-old.marker ]] ||
      fail 'proof markers were not cleaned after the SSH failure'
    assert_contains 'old' "$(<"$calls")" 'old proof job was cleaned after the SSH failure'
    assert_contains "$astate/aone.json" "$(<"$calls")" \
      'later agent state was cleaned after the SSH failure'
    if /usr/bin/grep -q "$astate/atick.json" "$calls"; then
      fail 'unconfirmed agent state removal was attempted'
    fi
    assert_contains 'agent-sh' "$(<"$calls")" 'agent marker cleanup was attempted'

    : >"$ostate/proof-services-resource.marker"
    : >"$calls"
    rc=0
    ps_stop_fixture_jobs --keep-markers 2>"$t/err" || rc=$?
    assert_eq 1 "$rc" 'keep-markers cleanup still reports failures'
    [[ -e $ostate/proof-services-resource.marker ]] || fail 'keep-markers removed a proof marker'
    if /usr/bin/grep -q '^agent-sh ' "$calls"; then fail 'keep-markers removed agent markers'; fi
    ps_stop_fixture_markers 2>"$t/err" || fail 'marker cleanup failed after keep-markers'
    [[ ! -e $ostate/proof-services-resource.marker ]] || fail 'marker cleanup left a proof marker'
  ) || fail 'service proof fixture SSH cleanup check failed'
}
