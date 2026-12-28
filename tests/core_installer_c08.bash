# shellcheck shell=bash

t_47_24() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222 c3=3333333333333333333333333333333333333333
  mkdir -p "$IN47_TOOLS/demo/1.0.0" || fail 'cannot make the active tool folder'
  chmod 755 "$IN47_TOOLS/demo"
  chmod 555 "$IN47_TOOLS/demo/1.0.0"
  ln -s 1.0.0 "$IN47_TOOLS/demo/current" || fail 'cannot make the current link'
  in47_write_wish "$c1" "[$(in47_tool demo 2.0.0)]"
  in47_reply demo 75 'the newer version failed'
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 0 "$in47_rc" "a failed install is handled ($in47_err)"
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'the failure exit is recorded'
  assert_eq '2.0.0' "$(in47_result '.tools[0].version')" 'the failed entry keeps the requested version'
  assert_eq '1.0.0' "$(in47_result '.tools[0].active_version')" 'the failed entry reports the older active version'
  assert_eq true "$(in47_result '.tools[0] | has("active_version")')" 'the older active version is a field'
  in47_reply demo 0
  IN47_NOW=1000001
  in47_tools_run
  assert_eq 0 "$in47_rc" "a later success is handled ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the later success replaces the failure'
  assert_eq '' "$(in47_result '.tools[0].text')" 'the later success has empty text'
  assert_eq false "$(in47_result '.tools[0] | has("active_version")')" 'a later success drops active_version'
  assert_eq 'exit name text version' "$(in47_result '.tools[0] | keys | sort | join(" ")')" \
    'a later success keeps exactly the four fields'
  mkdir -p "$IN47_TOOLS/plain" || fail 'cannot make a tool folder without current'
  chmod 755 "$IN47_TOOLS/plain"
  in47_write_wish "$c2" "[$(in47_tool plain 1.0.0)]"
  in47_reply plain 75 'the plain tool failed'
  IN47_NOW=1000002
  in47_tools_run
  assert_eq 0 "$in47_rc" "a tool folder without current is handled ($in47_err)"
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'the plain failure exit is recorded'
  assert_eq true "$(in47_result '.tools[0] | has("active_version")')" 'a tool folder without current keeps active_version'
  assert_eq null "$(in47_result '.tools[0].active_version')" 'a tool folder without current has no active version'
  in47_write_wish "$c3" "[$(in47_tool absent 1.0.0)]"
  in47_reply absent 75 'the absent tool failed'
  IN47_NOW=1000003
  in47_tools_run
  assert_eq 0 "$in47_rc" "a missing tool folder is handled ($in47_err)"
  assert_eq true "$(in47_result '.tools[0] | has("active_version")')" 'a missing tool folder keeps active_version'
  assert_eq null "$(in47_result '.tools[0].active_version')" 'a missing tool folder has no active version'
}

t_47_25() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  mkdir -p "$IN47_TOOLS/dangle" "$IN47_TOOLS/vlink/1.0.0" "$IN47_TOOLS/loose/2.0.0" ||
    fail 'cannot make the unsafe tool folders'
  chmod 755 "$IN47_TOOLS/dangle" "$IN47_TOOLS/vlink" "$IN47_TOOLS/loose"
  chmod 555 "$IN47_TOOLS/vlink/1.0.0"
  chmod 777 "$IN47_TOOLS/loose/2.0.0"
  ln -s 2.0.0 "$IN47_TOOLS/dangle/current" || fail 'cannot make the dangling current link'
  ln -s 1.0.0 "$IN47_TOOLS/vlink/2.0.0" || fail 'cannot make the version link'
  ln -s 2.0.0 "$IN47_TOOLS/vlink/current" || fail 'cannot make the vlink current link'
  ln -s 2.0.0 "$IN47_TOOLS/loose/current" || fail 'cannot make the loose current link'
  in47_write_wish "$c1" "[$(in47_tool dangle 3.0.0),$(in47_tool vlink 3.0.0),$(in47_tool loose 3.0.0)]"
  in47_reply dangle 75 'the dangling tool failed'
  in47_reply vlink 75 'the version link tool failed'
  in47_reply loose 75 'the unsafe version tool failed'
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 0 "$in47_rc" "unsafe current links are handled ($in47_err)"
  assert_eq 3 "$(in47_result '.tools | length')" 'all unsafe cases have results'
  assert_eq '75 75 75' "$(in47_result '[.tools[].exit] | join(" ")')" 'the unsafe cases stay failed entries'
  assert_eq '3.0.0 3.0.0 3.0.0' "$(in47_result '[.tools[].version] | join(" ")')" 'the unsafe cases keep the requested versions'
  assert_eq false "$(in47_result '.tools[0] | has("active_version")')" 'a dangling current link omits active_version'
  assert_eq false "$(in47_result '.tools[1] | has("active_version")')" 'a version symlink omits active_version'
  assert_eq false "$(in47_result '.tools[2] | has("active_version")')" 'an unsafe version folder omits active_version'
}
