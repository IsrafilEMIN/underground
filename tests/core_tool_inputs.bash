#!/bin/bash

t_49_16() {
  local numeric out
  ug_mktemp_dir
  numeric=$(printf '1234%.0s' {1..16})
  out=$(
    /bin/bash -c '
      source "$1/tests/prove-tools" || exit 1
      root=$2
      OMP_OLD_SHA=$3
      OMP_NEW_SHA=$3
      GH_FIRST_SHA=$3
      GH_NEW_SHA=$3
      GH_SECOND_SHA=$3
      work_token=proof-inputs
      for mode in empty old new revert missing-version bad-checksum bad-start missing-release recover; do
        checkout=$root/$mode
        mkdir -p "$checkout" || exit 1
        write_tools_yml "$mode" || exit 1
      done
    ' bash "$UG_REPO_ROOT" "$UG_TMPDIR" "$numeric" 2>&1
  ) || fail "write_tools_yml generated the cases: $out"
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$UG_TMPDIR" "$numeric" 2>&1 <<'RUBY'
require File.join(ARGV[0], 'lib', 'sync')

root = ARGV[1]
numeric = ARGV[2]
zero = '0' * 64
modes = %w[empty old new revert missing-version bad-checksum bad-start missing-release recover]
sha = lambda do |tools, name|
  entry = tools.find { |t| t['name'] == name }
  abort "#{name} is missing" unless entry
  entry['sha256']
end
modes.each do |mode|
  path = File.join(root, mode, 'tools.yml')
  abort "#{mode}: tools.yml is missing" unless File.file?(path)
  doc = UG.yaml(path)
  if mode == 'missing-version'
    begin
      UG::Tools.validate_list(doc, source: 'tools.yml')
      abort 'missing-version was accepted'
    rescue UG::Error => e
      unless e.code == 78 && e.id == 'tools-invalid' && e.message.include?('version must be given')
        abort "missing-version: wrong error #{e.code} #{e.id}: #{e.message}"
      end
    end
    next
  end
  tools = UG::Tools.validate_list(doc, source: 'tools.yml')['tools']
  if mode == 'empty'
    abort "empty: tools list is not empty" unless tools.empty?
    next
  end
  omp = sha.call(tools, 'omp')
  gh = sha.call(tools, 'gh')
  abort "#{mode}: omp sha256 is #{omp.inspect}, not the all-numeric hash" unless omp == numeric
  if %w[bad-checksum missing-release].include?(mode)
    abort "#{mode}: gh sha256 is #{gh.inspect}, not 64 zeros" unless gh == zero
  else
    abort "#{mode}: gh sha256 is #{gh.inspect}, not the all-numeric hash" unless gh == numeric
  end
end
puts 'ok'
RUBY
  ) || fail "prove-tools tools.yml cases: $out"
  [[ $out == ok ]] || fail "tools.yml validator did not finish: $out"
}

t_49_17() {
  local out rc=0
  ug_mktemp_dir
  out=$(
    source "$UG_REPO_ROOT/tests/prove-tools"
    work=$UG_TMPDIR
    folder=$work
    published=$work/status.json
    mkdir "$folder/owner"
    printf '%s\n' '{"active":{"held":{"alerted":true}},"pending":[{"event":"begin","id":"held"}]}' >"$folder/owner/messages.json"
    printf '%s\n' '{"format":1,"program":"underground","event":"begin","id":"held"}' '{"format":1,"program":"underground","event":"end","id":"held"}' >"$work/alert-capture.jsonl"
    check_setup_alerts "$(retained_alerts)"
    printf '%s\n' '{"format":1,"program":"underground","event":"begin","id":"held","text":"waiting","do":"install","since":"now"}' >>"$work/alert-capture.jsonl"
    alert_summary
    printf '%s\n' '{"last_run":"now","messages":[{"id":"tools-invalid","since":"earlier","text":"invalid checksum","do":"fix the hash"}]}' >"$published"
    TOOLS_WAIT=0
    wait_result_commit new done earlier 2>&1
  ) || rc=$?
  assert_eq 1 "$rc" 'a fresh sync rejection fails before the tool timeout'
  assert_contains '1 events: begin:held=1' "$out" 'only the retained recovery is excluded'
  assert_contains 'tools-invalid: invalid checksum (fix the hash)' "$out" 'the proof shows the sync error and action'
}

t_49_19() {
  in47_daemon_fixture
  mkdir -p "$IN47_TOOLS/demo/1.0.0" || fail 'make demo tool folder'
  printf 'demo\n' >"$IN47_TOOLS/demo/1.0.0/demo"
  chmod 555 "$IN47_TOOLS/demo/1.0.0/demo"
  ln -s 1.0.0 "$IN47_TOOLS/demo/current" || fail 'cannot link the archived tool current'
  chmod 555 "$IN47_TOOLS/demo/1.0.0" "$IN47_TOOLS/demo"
  printf 'keep\n' >"$IN47_TOOLS/keep.txt"
  mkdir -p "$IN47_TOOLS/guard/1.0" || fail 'make guard tool folder'
  printf 'guard\n' >"$IN47_TOOLS/guard/1.0/guard"
  chmod 555 "$IN47_TOOLS/guard/1.0/guard"
  ln -s 1.0 "$IN47_TOOLS/guard/current" || fail 'cannot link the refused tool current'
  printf 'unexpected\n' >"$IN47_TOOLS/guard/unrelated.txt"
  chmod 555 "$IN47_TOOLS/guard/1.0" "$IN47_TOOLS/guard"
  local c1=1111111111111111111111111111111111111111
  local c2=2222222222222222222222222222222222222222
  local c3=3333333333333333333333333333333333333333
  local c4=4444444444444444444444444444444444444444
  local c5=5555555555555555555555555555555555555555
  local c6=6666666666666666666666666666666666666666
  local c7=7777777777777777777777777777777777777777
  local c8=8888888888888888888888888888888888888888
  local c9=9999999999999999999999999999999999999999
  in47_write_wish "$c1" "[$(in47_tool demo 1.0.0 ',"state":"archived"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an archived wish is accepted ($in47_err)"
  assert_eq done "$(in47_result .state)" 'the archive result is done'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the archive succeeds'
  assert_eq archived "$(in47_result '.tools[0].text')" 'the archive reports archived'
  [[ ! -e $IN47_TOOLS/demo/current && ! -L $IN47_TOOLS/demo/current ]] || fail 'the archive removes current'
  assert_eq 700 "$(ug_mode "$IN47_TOOLS/demo")" 'the archive locks the tool folder'
  assert_eq demo "$(<"$IN47_TOOLS/demo/1.0.0/demo")" 'the archive keeps the installed version'
  [[ -f $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the archive writes the lifecycle marker'
  assert_eq 600 "$(ug_mode "$IN47_TOOLS/demo/.lifecycle.json")" 'the lifecycle marker is mode 600'
  assert_eq keep "$(<"$IN47_TOOLS/keep.txt")" 'the archive keeps sibling files'
  local calls
  calls=$(in47_calls)
  in47_write_wish "$c2"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an active wish is accepted ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the active start succeeds'
  assert_eq 755 "$(ug_mode "$IN47_TOOLS/demo")" 'the active start restores the tool folder mode'
  [[ ! -e $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the active start removes the lifecycle marker'
  assert_eq "$((calls + 1))" "$(in47_calls)" 'the active start runs the installer once'
  in47_write_wish "$c3" "[$(in47_tool demo 1.0.0 ',"state":"archived"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a second archive is accepted ($in47_err)"
  assert_eq archived "$(in47_result '.tools[0].text')" 'the second archive reports archived'
  assert_eq 700 "$(ug_mode "$IN47_TOOLS/demo")" 'the second archive locks the tool folder'
  [[ -f $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the second archive writes the lifecycle marker'
  in47_reply demo 1 'start failed'
  in47_write_wish "$c4"
  in47_tools_run
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the failed active start is recorded'
  assert_contains 'start failed' "$(in47_result '.tools[0].text')" 'the failed active start reports the installer text'
  assert_eq 700 "$(ug_mode "$IN47_TOOLS/demo")" 'the failed active start keeps the tool folder locked'
  [[ ! -e $IN47_TOOLS/demo/current && ! -L $IN47_TOOLS/demo/current ]] || fail 'the failed active start keeps current absent'
  [[ -f $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the failed active start keeps the lifecycle marker'
  in47_write_wish "$c5" "[$(in47_tool demo 1.0.0 ',"state":"archived"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a third archive is accepted ($in47_err)"
  assert_eq archived "$(in47_result '.tools[0].text')" 'the third archive reports archived'
  rm -f "$IN47_T/reply.demo"
  in47_write_wish "$c6"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an active wish without a reply is accepted ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the active start without a reply succeeds'
  assert_eq 755 "$(ug_mode "$IN47_TOOLS/demo")" 'the active start restores access without a reply'
  [[ ! -e $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the active start without a reply removes the marker'
  in47_write_wish "$c7" "[$(in47_tool demo 1.0.0 ',"state":"absent"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an absent wish is accepted ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the absent removal succeeds'
  assert_eq removed "$(in47_result '.tools[0].text')" 'the absent removal reports removed'
  [[ ! -e $IN47_TOOLS/demo ]] || fail 'the absent removal deletes the tool folder'
  assert_eq keep "$(<"$IN47_TOOLS/keep.txt")" 'the absent removal keeps sibling files'
  in47_write_wish "$c8" "[$(in47_tool guard 1.0 ',"state":"absent"')]"
  in47_tools_run
  assert_eq 77 "$(in47_result '.tools[0].exit')" 'an unexpected file refuses the absent removal'
  assert_contains unexpected "$(in47_result '.tools[0].text')" 'the refused removal names the unexpected item'
  [[ -d $IN47_TOOLS/guard && -f $IN47_TOOLS/guard/unrelated.txt ]] || fail 'the refused removal keeps the tool folder and its unexpected file'
  assert_eq guard "$(<"$IN47_TOOLS/guard/1.0/guard")" 'the refused removal keeps the tool version'
  mkdir -p "$IN47_TOOLS/stay/2.0" || fail 'make stay tool folder'
  printf 'stay\n' >"$IN47_TOOLS/stay/2.0/stay"
  chmod 555 "$IN47_TOOLS/stay/2.0/stay"
  ln -s 2.0 "$IN47_TOOLS/stay/current" || fail 'cannot link the stay tool current'
  chmod 555 "$IN47_TOOLS/stay/2.0" "$IN47_TOOLS/stay"
  local stay_mode stay_dir_mode
  stay_mode=$(ug_mode "$IN47_TOOLS/stay/2.0/stay")
  stay_dir_mode=$(ug_mode "$IN47_TOOLS/stay")
  in47_write_wish "$c9" '[]'
  in47_tools_run
  assert_eq 0 "$in47_rc" "an empty wish is accepted ($in47_err)"
  assert_eq done "$(in47_result .state)" 'the omitted tool wish is done'
  assert_eq 0 "$(in47_result '.tools | length')" 'the omitted tool wish has no tool result'
  [[ -L $IN47_TOOLS/stay/current && $(readlink "$IN47_TOOLS/stay/current") == 2.0 ]] ||
    fail 'omission keeps the tool current link'
  assert_eq stay "$(<"$IN47_TOOLS/stay/2.0/stay")" 'omission keeps the tool file'
  assert_eq "$stay_mode" "$(ug_mode "$IN47_TOOLS/stay/2.0/stay")" 'omission keeps the tool file mode'
  assert_eq "$stay_dir_mode" "$(ug_mode "$IN47_TOOLS/stay")" 'omission keeps the tool folder mode'
}
