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

t_50_45() {
  ug_mktemp_dir
  local t=$UG_TMPDIR c=$UG_TMPDIR/checkout out tool=proof-tool alt=1.0.0
  mkdir -p "$c/proof-services/owner" || fail 'cannot create proof checkout fixture'
  printf 'owner_only:\n  - proof-services/owner\n' >"$c/places.yml"
  : >"$c/proof-services/owner/own.sh"
  (
    source "$UG_REPO_ROOT/tests/prove-services" || exit 90
    PS_CHECKOUT=$c
    PS_TOOL_NAME=$tool
    PS_TOOL_ALT=$alt
    ps_write_services_yml
  ) 2>"$t/yml.err" || fail "cannot write proof services.yml: $(<"$t/yml.err")"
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
