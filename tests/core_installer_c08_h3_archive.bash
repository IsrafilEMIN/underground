# shellcheck shell=bash

t_47_59() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  local c2=2222222222222222222222222222222222222222
  mkdir -p "$IN47_TOOLS/demo/1.0.0" || fail 'cannot make the archived tool version folder'
  printf 'demo\n' >"$IN47_TOOLS/demo/1.0.0/demo" || fail 'cannot write the archived tool binary'
  chmod 555 "$IN47_TOOLS/demo/1.0.0/demo"
  chmod 700 "$IN47_TOOLS/demo/1.0.0" "$IN47_TOOLS/demo"
  printf '%s\n' '{"format":1,"name":"demo","state":"archived","version":"2.0.0"}' \
    >"$IN47_TOOLS/demo/.lifecycle.json" || fail 'cannot write the lifecycle marker'
  chmod 600 "$IN47_TOOLS/demo/.lifecycle.json"
  mkdir -p "$IN47_ROOT/recovery" || fail 'cannot make the recovery folder'
  chmod 700 "$IN47_ROOT/recovery"
  printf '%s\n' '{"format":1,"tools":{"demo":{"accepted":{"version":"2.0.0"}}}}' \
    >"$IN47_ROOT/recovery/state.json" || fail 'cannot write the recovery state'
  chmod 600 "$IN47_ROOT/recovery/state.json"
  in47_write_wish "$c1"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an archived mismatch is handled ($in47_err)"
  assert_eq done "$(in47_result .state)" 'an archived mismatch finishes the wish'
  assert_eq 77 "$(in47_result '.tools[0].exit')" 'an archived mismatch records exit 77'
  assert_contains 'archived mismatch' "$(in47_result '.tools[0].text')" 'the mismatch gives its text'
  assert_contains 'demo@1.0.0' "$(in47_result '.tools[0].text')" 'the mismatch names the requested version'
  assert_contains 'demo@2.0.0' "$(in47_result '.tools[0].text')" 'the mismatch names the accepted version'
  assert_contains 'accepted session data' "$(in47_result '.tools[0].text')" 'the mismatch names the accepted session data'
  assert_eq recovery "$(in47_result '.tools[0].stage')" 'the mismatch records the recovery stage'
  assert_eq archived-mismatch "$(in47_result '.tools[0].error')" 'the mismatch records its error'
  assert_contains 'restore the accepted tool version' "$(in47_result '.tools[0].action')" 'the mismatch records its action'
  assert_eq 0 "$(in47_calls)" 'an archived mismatch does not call the installer'
  assert_eq 700 "$(ug_mode "$IN47_TOOLS/demo")" 'an archived mismatch keeps the tool folder closed'
  assert_eq 555 "$(ug_mode "$IN47_TOOLS/demo/1.0.0/demo")" 'an archived mismatch keeps the binary closed'
  [[ ! -e $IN47_TOOLS/demo/current ]] || fail 'an archived mismatch leaves no current link'
  [[ -f $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'an archived mismatch keeps the lifecycle marker'
  printf '%s\n' '{"format":1,"tools":{"demo":{"accepted":{"version":"1.0.0"}}}}' \
    >"$IN47_ROOT/recovery/state.json" || fail 'cannot rewrite the recovery state'
  chmod 600 "$IN47_ROOT/recovery/state.json"
  in47_write_wish "$c2" "[$(in47_tool demo 1.0.0 ',"state":"active"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a matching archived reactivation is accepted ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'a matching archived reactivation succeeds'
  assert_eq done "$(in47_result .state)" 'a matching archived reactivation finishes the wish'
  assert_eq 755 "$(ug_mode "$IN47_TOOLS/demo")" 'a matching archived reactivation opens the tool folder'
  [[ ! -e $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'a matching archived reactivation removes the lifecycle marker'
  [[ -f $IN47_TOOLS/demo/1.0.0/demo ]] || fail 'a matching archived reactivation keeps the accepted binary'
  assert_eq 1 "$(in47_calls)" 'a matching archived reactivation calls the installer once'
}
