ctsetup_mod_json() {
  local code=$1; shift
  /usr/bin/ruby -rjson -e "$code" "$CA_ST/dscl.json" "$@" || fail 'cannot edit dscl fixture'
}
ctsetup_json_format() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["format"]' "$1" || fail 'cannot read JSON fixture'
}
ctsetup_record_rewrite() {
  chmod 644 "$CA_FS/opt/underground/record" || fail 'cannot open record for test edit'
  : >"$CA_T/rec.new" || fail 'cannot make the new record file'
  /usr/bin/ruby -e "$1" "$CA_FS/opt/underground/record" "$CA_T/rec.new" || fail 'cannot rewrite record'
  /bin/mv -- "$CA_T/rec.new" "$CA_FS/opt/underground/record" || fail 'cannot replace record'
  chmod 444 "$CA_FS/opt/underground/record" || fail 'cannot restore record mode'
}

t_48_1() {
  csetup_fixture
  csetup_install_account
  if ug_user_exists _ugstage; then fail 'account-only install does not create the staging user'; fi
  csetup_install_sync
  local rec uid gid
  ug_user_exists _ugstage || fail 'staging user is created with source'
  assert_eq /usr/bin/false "$(ug_user_attr _ugstage UserShell)" 'staging shell is false'
  assert_eq /var/empty "$(ug_user_attr _ugstage NFSHomeDirectory)" 'staging home is /var/empty'
  assert_eq 1 "$(ug_user_attr _ugstage IsHidden)" 'staging user is hidden'
  assert_eq '*' "$(ug_user_attr _ugstage Password)" 'staging user has no usable password'
  uid=$(ug_user_uid _ugstage); gid=$(ug_user_attr _ugstage PrimaryGroupID)
  [[ $uid =~ ^[0-9]+$ && $uid -ge 400 && $gid =~ ^[0-9]+$ && $gid -ge 400 ]] || fail 'staging uid and gid are at least 400'
  assert_eq "$gid" "$(ug_group_primary_gid _ugstage)" 'staging user is in its own group'
  if ug_is_admin _ugstage; then fail 'staging user is not admin'; fi
  if ug_ssh_group_member _ugstage; then fail 'staging user is not in the ssh group'; fi
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "stagegroup _ugstage $gid" "$rec" 'record names the staging group'
  assert_contains "stageuser _ugstage $uid $gid" "$rec" 'record names the staging user'
}

t_48_2() {
  csetup_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "account-only install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'account-only install ends PASS'
  local p rec log
  for p in bin lib owner config wish tools logs; do
    [[ ! -e $CA_FS/opt/underground/$p ]] || fail "account-only install creates no $p folder"
  done
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'account-only install creates no tools daemon plist'
  if grep -Eq 'underground\.tools|underground\.sources' "$CA_ST/launchctl.log"; then fail 'account-only install touches no tools daemon or LaunchAgent'; fi
  log=$(<"$CA_ST/launchctl.log")
  assert_contains "bootstrap system $CA_FS/Library/LaunchDaemons/underground.firewall.plist" "$log" 'account-only install bootstraps the firewall daemon'
  assert_contains 'kickstart -k system/underground.firewall' "$log" 'account-only install kickstarts the firewall daemon'
  if ug_user_exists _ugstage; then fail 'account-only install does not create the staging user'; fi
  if ug_group_exists _ugstage; then fail 'account-only install does not create the staging group'; fi
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec != *tools* && $rec != *sync* && $rec != *stage* ]] || fail 'account-only record names no sync, tools or staging lines'
  ca_root remove
  assert_eq 0 "$CA_RC" "account-only remove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'account-only remove ends PASS'
  ca_assert_gone
}

t_48_3() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  assert_eq 0 "$CA_RC" "sync and tools install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'sync and tools install ends PASS'
  local p f plist text log rec
  for p in wish tools logs; do assert_eq 755 "$(ug_mode_of "$CA_FS/opt/underground/$p")" "$p folder mode is 755"; done
  for f in ug-sync ug-status ug-log ug-secret ug-link ug-tools ug-install-tool; do
    assert_eq 555 "$(ug_mode_of "$CA_FS/opt/underground/bin/$f")" "command $f mode is 555"
    cmp -s "$UG_REPO_ROOT/core/bin/$f" "$CA_FS/opt/underground/bin/$f" || fail "command $f matches core/bin"
  done
  for f in sync.rb source.rb places.rb links.rb messages.rb exit-codes base.bash tools.rb tools-service.rb install-tool.bash; do
    assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/lib/$f")" "library $f mode is 444"
    cmp -s "$UG_REPO_ROOT/core/lib/$f" "$CA_FS/opt/underground/lib/$f" || fail "library $f matches core/lib"
  done
  assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/lib/known_hosts")" 'known_hosts mode is 444'
  plist=$CA_FS/Library/LaunchDaemons/underground.tools.plist
  assert_eq 644 "$(ug_mode_of "$plist")" 'tools LaunchDaemon plist mode is 644'
  text=$(<"$plist")
  assert_contains '<string>underground.tools</string>' "$text" 'the daemon label is underground.tools'
  assert_contains '<string>root</string>' "$text" 'the daemon runs as root'
  assert_contains '<string>/opt/underground/bin/ug-tools</string>' "$text" 'the daemon runs the installed ug-tools'
  assert_contains '<string>--root</string>' "$text" 'the daemon passes --root'
  assert_contains '<string>/opt/underground</string>' "$text" 'the daemon root is the account folder'
  assert_contains '<integer>30</integer>' "$text" 'the daemon interval is 30 seconds'
  assert_contains '<string>/opt/underground/logs/ug-tools.log</string>' "$text" 'the daemon log is in the logs folder'
  assert_contains '<string>/usr/bin:/bin:/usr/sbin:/sbin</string>' "$text" 'the daemon PATH is fixed'
  log=$(<"$CA_ST/launchctl.log")
  assert_contains 'enable system/underground.tools' "$log" 'the daemon is enabled in the system domain'
  assert_contains "bootstrap system $plist" "$log" 'the daemon is bootstrapped in the system domain'
  [[ -e $CA_ST/tools_daemon_loaded ]] || fail 'the tools daemon is loaded'
  rec=$(<"$CA_FS/opt/underground/record")
  for f in toolswish toolstools toolslog toolsdaemon; do
    awk -v k="$f" '$1 == k { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail "the record names $f once"
  done
}

t_48_4() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  mkdir -p "$CA_FS/opt/underground/tools/demo/current/bin" || fail 'cannot make the tool store fixture'
  printf '{"format":1,"commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","tools":[]}\n' >"$CA_FS/opt/underground/wish/tools.json" || fail 'cannot write the wish fixture'
  printf '{"format":1}\n' >"$CA_FS/opt/underground/tools/result.json" || fail 'cannot write the result fixture'
  printf 'log line\n' >"$CA_FS/opt/underground/logs/ug-tools.log" || fail 'cannot write the log fixture'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync with tools succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync with tools ends PASS'
  csetup_assert_sync_runtime_gone
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'remove-sync deletes the tools plist'
  local rec f
  rec=$(<"$CA_FS/opt/underground/record")
  for f in syncagent synchost syncbin synclib toolsdaemon; do [[ $rec != *"$f "* ]] || fail "remove-sync drops $f"; done
  for f in syncowner syncconfig syncstatus toolswish toolstools toolslog; do [[ $rec == *"$f "* ]] || fail "remove-sync keeps $f"; done
  assert_eq 'log line' "$(<"$CA_FS/opt/underground/logs/ug-tools.log")" 'the tools log stays'
  assert_eq 1 "$(ctsetup_json_format "$CA_FS/opt/underground/wish/tools.json")" 'the wish stays'
  assert_eq 1 "$(ctsetup_json_format "$CA_FS/opt/underground/tools/result.json")" 'the result stays'
  [[ -d $CA_FS/opt/underground/tools/demo/current/bin ]] || fail 'the tool store stays'
  ug_user_exists "$CA_NAME" || fail 'the account user stays'
  ug_user_exists _ugstage || fail 'the staging user stays'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" 'a second remove-sync with only markers succeeds'
  assert_contains 'not installed' "$(<"$CA_OUT")" 'the second remove-sync says sync is not installed'
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "re-enable with tools succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 're-enable with tools ends PASS'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist && -e $CA_ST/tools_daemon_loaded ]] || fail 're-enable restores the tools runtime'
  assert_eq 1 "$(ctsetup_json_format "$CA_FS/opt/underground/wish/tools.json")" 're-enable keeps the wish'
  assert_eq 'log line' "$(<"$CA_FS/opt/underground/logs/ug-tools.log")" 're-enable keeps the tools log'
  for f in syncowner syncconfig syncstatus toolswish toolstools toolslog synchost syncbin synclib syncagent toolsdaemon; do
    awk -v k="$f" '$1 == k { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail "the record names $f once after re-enable"
  done
}

t_48_5() {
  csetup_fixture
  csetup_install_account
  local before rec f
  before=$(<"$CA_FS/opt/underground/record")
  csetup_stage_sync
  : >"$CA_ST/launchctl_system_bootstrap_fail"
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed tools daemon bootstrap fails the run'
  assert_eq 'FAIL tools-daemon' "$(tail -n 1 "$CA_OUT")" 'the last line names the tools daemon step'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed install reports the take-back'
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before" "$rec" 'the account record lines stay after the failed tools install'
  for f in syncagent synchost syncbin synclib toolsdaemon; do [[ $rec != *"$f "* ]] || fail "failed tools install drops $f"; done
  assert_contains 'syncstatus ' "$rec" 'the published status marker stays'
  csetup_assert_sync_runtime_gone
  [[ ! -e $CA_FS/opt/underground/wish && ! -e $CA_FS/opt/underground/tools && ! -e $CA_FS/opt/underground/logs ]] || fail 'empty tool folders are taken back'
  ug_user_exists "$CA_NAME" || fail 'the account user stays after the failed tools install'
  if ug_user_exists _ugstage; then fail 'the staging user created in the failed run is taken back'; fi
  if ug_group_exists _ugstage; then fail 'the staging group created in the failed run is taken back'; fi
}

t_48_6() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  : >"$CA_ST/launchctl_system_bootout_fail"
  ca_root remove-sync
  assert_eq 1 "$CA_RC" 'a failed tools daemon unload fails remove-sync'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the failed tools unload ends FAIL remove-sync'
  assert_contains 'cannot unload LaunchDaemon underground.tools' "$(<"$CA_ERR")" 'the failed tools unload is named'
  [[ -e $CA_ST/tools_daemon_loaded && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'the tools daemon stays when unload fails'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -f $CA_FS/opt/underground/owner/host.yml && -e $CA_ST/sync_agent_loaded ]] || fail 'the runtime stays when the tools daemon cannot be unloaded'
  local rec; rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *'toolsdaemon '* ]] || fail 'the record keeps the toolsdaemon line on failed unload'
  /bin/rm -f "$CA_ST/launchctl_system_bootout_fail"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds after the tools unload works ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the recovered remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
}

t_48_7() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  : >"$CA_ST/tools_daemon_running"
  ug_tools_idle_wait=1
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'a running tools daemon stops remove-sync before changes'
  assert_contains 'still running; not booted out' "$(<"$CA_ERR")" 'the refusal names the running tools daemon'
  [[ -e $CA_ST/tools_daemon_loaded && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'the running tools daemon stays loaded'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -f $CA_FS/opt/underground/owner/host.yml ]] || fail 'the runtime stays while the tools daemon runs'
  /bin/rm -f "$CA_ST/tools_daemon_running"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds after the tools daemon stops ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the remove-sync after the daemon stops ends PASS'
  csetup_assert_sync_runtime_gone
}

t_48_8() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  ug_config_load "$CS_SYNC" || fail "sync config loads ($ug_config_error)"
  mkdir "$CA_FS/opt/underground/wish" || fail 'cannot make the conflicting wish folder'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing wish folder without a record is refused'
  assert_contains 'wish already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the wish refusal names the folder'
  rmdir "$CA_FS/opt/underground/wish" || fail 'cannot remove the wish fixture'
  mkdir "$CA_FS/opt/underground/tools" || fail 'cannot make the conflicting tools folder'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing tools folder without a record is refused'
  assert_contains 'tools already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the tools refusal names the folder'
  rmdir "$CA_FS/opt/underground/tools" || fail 'cannot remove the tools fixture'
  mkdir "$CA_FS/opt/underground/logs" || fail 'cannot make the conflicting logs folder'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing logs folder without a record is refused'
  rmdir "$CA_FS/opt/underground/logs" || fail 'cannot remove the logs fixture'
  printf '<plist/>\n' >"$CA_FS/Library/LaunchDaemons/underground.tools.plist" || fail 'cannot write the conflicting tools plist'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing tools plist without a record is refused'
  assert_contains 'underground.tools.plist already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the plist refusal names the file'
  /bin/rm -f "$CA_FS/Library/LaunchDaemons/underground.tools.plist"
  : >"$CA_ST/tools_daemon_loaded"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a loaded tools daemon without a record is refused'
  assert_contains 'LaunchDaemon underground.tools is loaded and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the loaded refusal names the daemon'
  /bin/rm -f "$CA_ST/tools_daemon_loaded"
  ca_root install
  assert_eq 0 "$CA_RC" "tools install succeeds ($(<"$CA_ERR"))"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds before the mode check ($(<"$CA_ERR"))"
  chmod 700 "$CA_FS/opt/underground/wish" || fail 'cannot narrow the recorded wish folder'
  ug_config_load "$CS_SYNC" || fail "sync config loads again ($ug_config_error)"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a recorded wish folder with a wrong mode is refused'
  assert_contains 'wish exists but does not hold what ug-setup wrote' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the wrong-mode refusal names the wish folder'
  chmod 755 "$CA_FS/opt/underground/wish" || fail 'cannot restore the wish folder mode'
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'a fixed recorded wish folder allows re-enable'
}

t_48_9() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["users"]["_ugstage"]={"UniqueID"=>"450","PrimaryGroupID"=>"20","NFSHomeDirectory"=>"/var/empty","UserShell"=>"/usr/bin/false","IsHidden"=>"1","Password"=>"*","GeneratedUID"=>"GUID-_ugstage"}; File.write(ARGV[0],JSON.generate(d))'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing staging user without a record is refused'
  assert_contains 'staging user _ugstage already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the existing staging user is named'
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"]={"members"=>["bob"],"GroupMembers"=>["GUID-bob"],"PrimaryGroupID"=>"450"}; File.write(ARGV[0],JSON.generate(d))'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing staging group without a record is refused'
  assert_contains 'staging group _ugstage already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the existing staging group is named'
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  assert_eq 0 "$CA_RC" "source install succeeds before staging safety ($(<"$CA_ERR"))"
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["users"]["_ugstage"]["UserShell"]="/bin/zsh"; File.write(ARGV[0],JSON.generate(d))'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a staging user with a login shell is refused'
  assert_contains 'staging user _ugstage exists but is not safe' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the unsafe staging user is named'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["users"]["_ugstage"]["UserShell"]="/usr/bin/false"; d["groups"]["admin"]["members"] << "_ugstage"; File.write(ARGV[0],JSON.generate(d))'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a staging user in group admin is refused'
  assert_contains 'staging user _ugstage exists but is not safe' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the admin staging user is named'
  if ug_stage_group_check 399; then fail 'a staging gid below 400 is refused'; fi
  if ug_stage_user_check 399 400; then fail 'a staging uid below 400 is refused'; fi
}

t_48_10() {
  csetup_fixture
  csetup_install_account
  if ug_user_exists _ugstage; then fail 'the old step1 account has no staging user'; fi
  csetup_stage_sync
  ug_config_load "$CS_SYNC" || fail "sync config loads ($ug_config_error)"
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'an old account record without staging lines is upgraded'
  local out rec
  out=$(ug_plan_print)
  assert_contains 'create staging group _ugstage' "$out" 'the plan adds the staging group'
  assert_contains 'create staging user _ugstage' "$out" 'the plan adds the staging user'
  ca_root install
  assert_eq 0 "$CA_RC" "upgrade sync and tools install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'upgrade sync and tools install ends PASS'
  ug_user_exists _ugstage || fail 'the upgrade creates the staging user'
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *"stagegroup _ugstage "* && $rec == *"stageuser _ugstage "* ]] || fail 'the upgrade adds the staging record lines'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -e $CA_ST/tools_daemon_loaded ]] || fail 'the upgrade installs the tools runtime'
}

t_48_11() {
  csetup_fixture
  csetup_install_account
  local before uid out rec
  before=$(<"$CA_FS/opt/underground/record")
  csetup_stage_sync
  ca_root prove
  assert_eq 0 "$CA_RC" "tools prove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'tools prove ends PASS'
  out=$(<"$CA_OUT")
  assert_contains 'tools dirs' "$out" 'the proof table has the tools dirs row'
  assert_contains 'tools daemon' "$out" 'the proof table has the tools daemon row'
  assert_contains 'stage user' "$out" 'the proof table has the staging user row'
  assert_contains 'sync agent' "$out" 'the proof table keeps the sync agent row'
  assert_contains 'live after second install' "$out" 'the proof table has the second live comparison'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist && -e $CA_ST/tools_daemon_loaded ]] || fail 'prove leaves the tools runtime installed'
  [[ -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist && -e $CA_ST/sync_agent_loaded ]] || fail 'prove leaves sync installed'
  uid=$(ug_user_uid "$CA_USER")
  [[ $(grep -c 'bootstrap system ' "$CA_ST/launchctl.log") -ge 1 ]] || fail 'the tools daemon is bootstrapped during prove'
  [[ $(grep -c 'bootout system/underground.tools' "$CA_ST/launchctl.log") -ge 1 ]] || fail 'the tools daemon is unloaded during prove'
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before" "$rec" 'prove keeps the account record lines'
  local k
  for k in syncowner syncconfig syncstatus toolswish toolstools toolslog synchost syncbin synclib syncagent toolsdaemon; do
    [[ $rec == *"$k "* ]] || fail "prove leaves $k in the record"
  done
}

t_48_12() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local rc=0 out
  out=$(ug_tools_proof 2>&1) || rc=$?
  assert_eq 0 "$rc" 'tools proof passes on the installed tools'
  assert_contains 'tools daemon' "$out" 'tools proof prints the tools daemon row'
  /bin/rm -f "$CA_ST/tools_daemon_loaded" || fail 'cannot unload the tools daemon fixture'
  rc=0; out=$(ug_tools_proof 2>&1) || rc=$?
  assert_eq 1 "$rc" 'tools proof fails when the daemon is not loaded'
  assert_contains 'not loaded' "$out" 'tools proof says the daemon is not loaded'
}

t_48_100() {
  csetup_fixture
  csetup_install_account
  : >"$CA_ST/ssh_key_pass"
  : >"$CA_ST/sudo.log"
  csetup_stage_sync
  ca_root install
  assert_eq 2 "$CA_RC" 'sync is refused when the job agent cannot use the login key'
  assert_contains 'the sync job cannot log in as' "$(<"$CA_ERR")" 'the refusal names the background login'
  assert_contains 'FAIL preflight' "$(<"$CA_OUT")" 'the refusal stops before any change'
  [[ ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'no sync job is installed'
  [[ $(<"$CA_FS/opt/underground/record") != *syncagent* ]] || fail 'the record names no sync job'
  assert_contains 'IdentityAgent=none' "$(<"$CA_ST/sudo.log")" 'the check uses the job agent, not the terminal agent'
  /bin/rm -f "$CA_ST/ssh_key_pass"
  ca_root install
  assert_eq 0 "$CA_RC" "sync installs once the job can log in ($(<"$CA_ERR"))"
}

t_48_101() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  [[ -e $CA_ST/tools_daemon_loaded && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'the tools daemon is installed and loaded'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync unloads and removes a loaded tools daemon ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync of a loaded tools daemon ends PASS'
  [[ ! -e $CA_ST/tools_daemon_loaded ]] || fail 'remove-sync leaves the tools daemon loaded'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'remove-sync leaves the tools daemon plist'
  [[ $(<"$CA_FS/opt/underground/record") != *'toolsdaemon '* ]] || fail 'remove-sync leaves the toolsdaemon record line'
}

t_48_13() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  printf 'evil\n' >"$CA_FS/opt/underground/lib/evil" || fail 'cannot write the extra lib file'
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'an extra lib file refuses remove-sync'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the extra lib refusal ends FAIL remove-sync'
  assert_contains 'holds files ug-setup did not make' "$(<"$CA_ERR")" 'the extra lib file is named'
  [[ -e $CA_ST/tools_daemon_loaded && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist && -x $CA_FS/opt/underground/bin/ug-tools ]] || fail 'a refused remove-sync keeps the tools runtime'
  /bin/rm -f "$CA_FS/opt/underground/lib/evil"
  printf 'evil\n' >"$CA_FS/opt/underground/bin/evil" || fail 'cannot write the extra bin file'
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'an extra bin file refuses remove-sync'
  /bin/rm -f "$CA_FS/opt/underground/bin/evil"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds after cleanup ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync after cleanup ends PASS'
  csetup_assert_sync_runtime_gone
  printf 'stale\n' >"$CA_FS/Library/LaunchDaemons/underground.tools.plist" || fail 'cannot write the leftover tools plist'
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'a leftover tools plist refuses a clean report'
  assert_contains 'remain without record lines' "$(<"$CA_ERR")" 'the leftover tools plist is named'
  /bin/rm -f "$CA_FS/Library/LaunchDaemons/underground.tools.plist"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" 'remove-sync with only markers succeeds after cleanup'
  assert_contains 'not installed' "$(<"$CA_OUT")" 'the clean marker-only remove-sync says sync is not installed'
}

t_48_14() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds before the marker test ($(<"$CA_ERR"))"
  ctsetup_record_rewrite 'File.readlines(ARGV[0]).reject { |l| l.match?(/\A(?:syncowner|syncconfig|syncstatus) /) }.each { |l| File.open(ARGV[1], "a") { |f| f.write(l) } }'
  ca_root remove
  assert_eq 77 "$CA_RC" 'retained tool markers refuse account removal'
  assert_eq 'FAIL remove' "$(tail -n 1 "$CA_OUT")" 'the retained tool marker refusal ends FAIL remove'
  assert_contains 'remove-sync' "$(<"$CA_ERR")" 'the retained tool marker refusal names remove-sync'
  ug_user_exists "$CA_NAME" || fail 'the account user stays when tool markers remain'
  [[ -d $CA_FS/opt/underground/wish && -d $CA_FS/opt/underground/tools && -d $CA_FS/opt/underground/logs ]] || fail 'the retained tool folders stay'
  ug_config_load "$CA_CONFIG" || fail "account-only config loads ($ug_config_error)"
  ug_plan_build
  assert_eq 2 "$(ug_plan_code)" 'an account-only plan refuses retained tool markers'
  assert_contains 'sync is installed' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the refusal names the retained markers'
}

t_48_15() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local uid gid
  uid=$(awk '$1 == "stageuser" { print $3 }' "$CA_FS/opt/underground/record")
  gid=$(awk '$1 == "stagegroup" { print $3 }' "$CA_FS/opt/underground/record")
  [[ -n $uid && -n $gid ]] || fail 'the source install records the staging ids'
  if ug_stage_user_undo 999 2>"$CA_T/undo.err"; then fail 'a staging user uid mismatch refuses undo'; fi
  assert_contains 'not the recorded' "$(<"$CA_T/undo.err")" 'the staging uid mismatch is named'
  ug_user_exists _ugstage || fail 'the mismatched staging user stays'
  ug_group_exists _ugstage || fail 'the staging group stays when user undo fails'
  ug_stage_user_undo "$uid" || fail 'staging user undo succeeds with the recorded uid'
  if ug_user_exists _ugstage; then fail 'the staging user is gone after undo'; fi
  ug_group_exists _ugstage || fail 'the staging group stays until group undo'
  ug_stage_group_undo "$gid" || fail 'staging group undo succeeds with the recorded gid'
  if ug_group_exists _ugstage; then fail 'the staging group is gone after undo'; fi
}

t_48_16() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  local before out before_sudo before_launch
  ug_config_load "$CS_SYNC" || fail "sync config loads ($ug_config_error)"
  before=$(tree_digest "$CA_FS/opt/underground")
  before_sudo=$(wc -l <"$CA_ST/sudo.log" | tr -d ' ')
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'the tools plan has no refusal'
  out=$(ug_plan_print)
  assert_contains 'create or keep wish folder /opt/underground/wish' "$out" 'the plan lists the wish folder'
  assert_contains 'create or keep tool store /opt/underground/tools' "$out" 'the plan lists the tool store'
  assert_contains 'create or keep tools log folder /opt/underground/logs' "$out" 'the plan lists the tools log folder'
  assert_contains 'install LaunchDaemon underground.tools' "$out" 'the plan lists the tools daemon'
  assert_contains 'create staging group _ugstage' "$out" 'the plan lists the staging group'
  assert_contains 'create staging user _ugstage' "$out" 'the plan lists the staging user'
  assert_eq "$before" "$(tree_digest "$CA_FS/opt/underground")" 'planning the tools changes nothing'
  assert_eq "$before_sudo" "$(wc -l <"$CA_ST/sudo.log" | tr -d ' ')" 'planning the tools does not call sudo'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail 'planning the tools does not touch launchd'; fi
}

t_48_17() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  printf '{"format":1,"commit":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","tools":[]}\n' >"$CA_FS/opt/underground/wish/tools.json" || fail 'cannot write the retained wish'
  printf '{"format":1}\n' >"$CA_FS/opt/underground/tools/result.json" || fail 'cannot write the retained result'
  printf 'log line\n' >"$CA_FS/opt/underground/logs/ug-tools.log" || fail 'cannot write the retained log'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync before re-enable succeeds ($(<"$CA_ERR"))"
  csetup_stage_sync
  : >"$CA_ST/launchctl_system_bootstrap_fail"
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed tools daemon bootstrap fails the re-enable'
  assert_eq 'FAIL tools-daemon' "$(tail -n 1 "$CA_OUT")" 'the failed re-enable ends FAIL tools-daemon'
  [[ ! -e $CA_ST/tools_daemon_loaded && ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'no tools daemon is left after the failed re-enable'
  [[ ! -e $CA_ST/sync_agent_loaded ]] || fail 'the sync agent is unloaded after the failed re-enable'
  ug_user_exists _ugstage || fail 'the prior staging user stays after rollback'
  assert_eq 1 "$(ctsetup_json_format "$CA_FS/opt/underground/wish/tools.json")" 'the retained wish stays after rollback'
  assert_eq '{"format":1}' "$(<"$CA_FS/opt/underground/tools/result.json")" 'the retained result stays after rollback'
  assert_eq 'log line' "$(<"$CA_FS/opt/underground/logs/ug-tools.log")" 'the retained log stays after rollback'
  local rec f
  rec=$(<"$CA_FS/opt/underground/record")
  for f in toolswish toolstools toolslog; do [[ $rec == *"$f "* ]] || fail "rollback keeps $f"; done
  for f in toolsdaemon syncagent synchost syncbin synclib; do [[ $rec != *"$f "* ]] || fail "rollback drops $f"; done
  /bin/rm -f "$CA_ST/launchctl_system_bootstrap_fail"
  ca_root install
  assert_eq 0 "$CA_RC" "re-enable succeeds after the bootstrap failure clears ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the recovered re-enable ends PASS'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist && -e $CA_ST/tools_daemon_loaded ]] || fail 'the recovered re-enable restores the tools runtime'
  assert_eq 1 "$(ctsetup_json_format "$CA_FS/opt/underground/wish/tools.json")" 'the retained wish stays after re-enable'
}

t_48_102() {
  csetup_fixture
  local pub=$CA_T/underground.json
  local held='{"id":"held","text":"the sync held back 2 item(s)","do":"install the required tool or fix places.yml, then run: ug-sync","since":"2026-12-26T00:00:00Z"}'
  local moved='{"id":"moved","text":"the sync moved 1 existing item(s) aside","do":"check the moved files in the agent home, then run: ug-sync","since":"2026-12-26T00:00:00Z"}'
  local failed='{"id":"sync-failed","text":"the sync failed","do":"check the log","since":"2026-12-26T00:00:00Z"}'
  ctsetup_attention() {
    printf '{"format":1,"program":"underground","state":"attention","facts":[{"name":"delivered commit","text":"%s"}],"messages":[%s]}\n' \
      aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "$1" >"$pub" || fail 'cannot write the status'
  }
  ctsetup_attention "$moved"
  ug_sync_published_ok "$pub" || fail 'a delivery that moved an existing file aside is accepted'
  ctsetup_attention "$held,$moved"
  ug_sync_published_ok "$pub" || fail 'a delivery with held and moved items is accepted'
  ctsetup_attention "$moved,$failed"
  if ug_sync_published_ok "$pub"; then fail 'moved plus a failure is refused'; fi
  ctsetup_attention "${moved/moved 1 existing/lost 1 existing}"
  if ug_sync_published_ok "$pub"; then fail 'arbitrary moved text is refused'; fi
}

t_48_18() {
  csetup_fixture
  local pub=$CA_T/underground.json
  printf '{"format":1,"program":"underground","state":"attention","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"messages":[{"id":"held","text":"the sync held back 2 item(s)","do":"install the required tool or fix places.yml, then run: ug-sync","since":"2026-12-26T00:00:00Z"}]}\n' >"$pub" || fail 'cannot write the held status'
  ug_sync_published_ok "$pub" || fail 'a held-only attention status is accepted'
  printf '{"format":1,"program":"underground","state":"attention","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"messages":[{"id":"held","text":"the sync held back 2 item(s)","do":"install the required tool or fix places.yml, then run: ug-sync","since":"x"},{"id":"moved","text":"x","do":"y","since":"x"}]}\n' >"$pub"
  if ug_sync_published_ok "$pub"; then fail 'held plus another message is refused'; fi
  printf '{"format":1,"program":"underground","state":"attention","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"messages":[{"id":"held","text":"something else","do":"install the required tool or fix places.yml, then run: ug-sync","since":"x"}]}\n' >"$pub"
  if ug_sync_published_ok "$pub"; then fail 'arbitrary held text is refused'; fi
  printf '{"format":1,"program":"underground","state":"attention","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"messages":[{"id":"sync-failed","text":"the sync failed","do":"check the log","since":"x"}]}\n' >"$pub"
  if ug_sync_published_ok "$pub"; then fail 'an arbitrary attention status is refused'; fi
  printf '{"format":1,"program":"underground","state":"attention","facts":[],"messages":[{"id":"held","text":"the sync held back 2 item(s)","do":"install the required tool or fix places.yml, then run: ug-sync","since":"x"}]}\n' >"$pub"
  if ug_sync_published_ok "$pub"; then fail 'a held status without delivered commit is refused'; fi
  printf '{"format":1,"program":"underground","state":"ok","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"messages":[]}\n' >"$pub"
  ug_sync_published_ok "$pub" || fail 'an ok status is still accepted'
}

t_48_19() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  ug_config_load "$CS_SYNC" || fail "sync config loads ($ug_config_error)"
  ug_root_work=$CA_T/work; mkdir -m 700 "$ug_root_work" || fail 'cannot make the root work folder'
  ug_prove=0; ug_made=(); ug_record_all=(); ug_sync_created_dirs=(); ug_sync_created_files=()
  ug_record_present=1; ug_record_load || fail 'the account record loads'
  ug_sync_install_steps || fail 'the first prove install phase succeeds'
  ug_user_exists _ugstage || fail 'the first prove phase creates the staging user'
  local uid gid rec
  uid=$(awk '$1 == "stageuser" { print $3 }' "$CA_FS/opt/underground/record")
  gid=$(awk '$1 == "stagegroup" { print $3 }' "$CA_FS/opt/underground/record")
  [[ -n $uid && -n $gid ]] || fail 'the first prove phase records the staging ids'
  ug_sync_remove_runtime || fail 'the prove runtime removal succeeds'
  : >"$CA_ST/launchctl_system_bootstrap_fail"
  if ug_sync_install_steps; then fail 'the second prove install phase fails at the tools daemon'; fi
  ug_takeback || true
  ug_user_exists _ugstage || fail 'second-phase rollback keeps the staging user from the first phase'
  ug_group_exists _ugstage || fail 'second-phase rollback keeps the staging group from the first phase'
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *"stagegroup _ugstage $gid"* && $rec == *"stageuser _ugstage $uid $gid"* ]] || fail 'second-phase rollback keeps the staging record lines'
  [[ -d $CA_FS/opt/underground/wish && -d $CA_FS/opt/underground/tools && -d $CA_FS/opt/underground/logs ]] || fail 'second-phase rollback keeps the tool folders'
  [[ ! -e $CA_ST/tools_daemon_loaded && ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'second-phase rollback leaves no tools daemon'
  [[ ! -e $CA_ST/sync_agent_loaded ]] || fail 'second-phase rollback unloads the sync agent'
}

t_48_20() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local uid gid rec rc=0 out
  uid=$(awk '$1 == "stageuser" { print $3 }' "$CA_FS/opt/underground/record")
  gid=$(awk '$1 == "stagegroup" { print $3 }' "$CA_FS/opt/underground/record")
  [[ -n $uid && -n $gid ]] || fail 'the source install records the staging ids'
  ug_record_load || fail 'the record loads'
  ug_record_snapshot_prior
  ug_made=("stagegroup _ugstage $gid" "stageuser _ugstage $uid $gid")
  ug_stage_user_undo() { printf 'simulated stage user undo failure\n' >&2; return 1; }
  ug_stage_group_undo() { printf 'stage group undo must not run\n' >&2; return 0; }
  out=$(ug_takeback 2>&1) || rc=$?
  assert_eq 1 "$rc" 'takeback fails when the stage user undo fails'
  assert_contains 'cannot undo stageuser' "$out" 'takeback names the failed stage user line'
  if [[ $out == *'stage group undo must not run'* ]]; then fail 'stagegroup undo is blocked while stageuser undo fails'; fi
  ug_user_exists _ugstage || fail 'the staging user stays after the blocked takeback'
  ug_group_exists _ugstage || fail 'the staging group stays after the blocked takeback'
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *"stagegroup _ugstage $gid"* && $rec == *"stageuser _ugstage $uid $gid"* ]] || fail 'the record keeps both staging lines'
}

t_48_21() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local uid gid
  uid=$(awk '$1 == "stageuser" { print $3 }' "$CA_FS/opt/underground/record")
  gid=$(awk '$1 == "stagegroup" { print $3 }' "$CA_FS/opt/underground/record")
  [[ -n $uid && -n $gid ]] || fail 'the source install records the staging ids'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["admin"]["GroupMembers"]=["GUID-_ugstage"]; File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_user_check "$uid" "$gid"; then fail 'GUID-only membership in admin is refused'; fi
  if ug_stage_group_check "$gid"; then fail 'GUID-only membership makes the staging group unsafe'; fi
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["admin"].delete("GroupMembers"); d["groups"]["com.apple.access_ssh"]["NestedGroups"] << "GUID-_ugstage"; File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_user_check "$uid" "$gid"; then fail 'nested staging group in the ssh group is refused'; fi
  if ug_stage_group_check "$gid"; then fail 'nested membership makes the staging group unsafe'; fi
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["com.apple.access_ssh"]["NestedGroups"].delete("GUID-_ugstage"); d["groups"]["_ugstage"]["GroupMembers"]=["GUID-other"]; File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_group_check "$gid"; then fail 'another GUID member in the staging group is refused'; fi
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"]["GroupMembers"]=[]; File.write(ARGV[0],JSON.generate(d))'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["Group With Space"]={"members"=>["Some Member","_ugstage"],"GroupMembers"=>[],"GeneratedUID"=>"GUID-space"}; File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_user_check "$uid" "$gid"; then fail 'membership in a group name with spaces is refused'; fi
  if ug_stage_group_check "$gid"; then fail 'membership in a group name with spaces makes the group unsafe'; fi
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"].delete("Group With Space"); File.write(ARGV[0],JSON.generate(d))'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"].delete("GeneratedUID"); File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_group_check "$gid"; then fail 'a staging group without GeneratedUID is refused'; fi
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"]["GeneratedUID"]="GUID-_ugstage"; File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_group_undo "$gid" 2>"$CA_T/undo.err"; then fail 'staging group undo refuses while the staging user exists'; fi
  assert_contains 'still exists' "$(<"$CA_T/undo.err")" 'the group undo refusal names the staging user'
  ug_group_exists _ugstage || fail 'the staging group stays after the refused undo'
  ug_stage_user_check "$uid" "$gid" || fail 'the clean staging account passes the check'
  ug_stage_user_undo "$uid" || fail 'the staging user undo succeeds'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"].delete("GeneratedUID"); File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_group_undo "$gid" 2>"$CA_T/undo.err"; then fail 'staging group undo refuses without GeneratedUID'; fi
  assert_contains 'GeneratedUID' "$(<"$CA_T/undo.err")" 'the group undo refusal names the missing GeneratedUID'
  ug_group_exists _ugstage || fail 'the staging group stays without GeneratedUID'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"]["GeneratedUID"]="GUID-_ugstage"; File.write(ARGV[0],JSON.generate(d))'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"]["GroupMembers"]=["GUID-other"]; File.write(ARGV[0],JSON.generate(d))'
  if ug_stage_group_undo "$gid" 2>"$CA_T/undo.err"; then fail 'staging group undo refuses extra GUID members'; fi
  assert_contains 'still has members' "$(<"$CA_T/undo.err")" 'the group undo refusal names GUID members'
  ug_group_exists _ugstage || fail 'the staging group stays after the extra-member refusal'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["groups"]["_ugstage"]["GroupMembers"]=[]; File.write(ARGV[0],JSON.generate(d))'
  ug_stage_group_undo "$gid" || fail 'staging group undo succeeds when clean'
  if ug_group_exists _ugstage; then fail 'the staging group is gone after undo'; fi
}

t_48_22() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); d["users"]["_ugstage"]["UserShell"]="/bin/zsh"; File.write(ARGV[0],JSON.generate(d))'
  ug_config_load "$CS_SYNC" || fail "sync config loads ($ug_config_error)"
  ug_plan_build
  local all
  all=$(printf '%s\n' ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"})
  assert_contains 'staging account _ugstage does not match the record' "$all" 'the staging record mismatch is named'
  assert_contains 'fix it by hand' "$all" 'the refusal gives the truthful manual path'
  if [[ $all == *'without source'* ]]; then fail 'the refusal does not promise a no-source repair'; fi
}

t_48_23() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  ug_config_load "$CS_SYNC" || fail "sync config loads ($ug_config_error)"
  chmod 777 "$CA_FS/Library/LaunchDaemons" || fail 'cannot open the LaunchDaemons folder'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a world-writable LaunchDaemons folder is refused'
  assert_contains 'LaunchDaemons' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the LaunchDaemons refusal names the folder'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'planning does not create a daemon plist'
  chmod 755 "$CA_FS/Library/LaunchDaemons" || fail 'cannot restore the LaunchDaemons folder mode'
  ug_launchd_parent_ok || fail 'a root-owned LaunchDaemons folder passes'
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'a safe LaunchDaemons folder allows the plan'
  ca_root install
  assert_eq 0 "$CA_RC" "install with a safe LaunchDaemons folder succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'install with a safe LaunchDaemons folder ends PASS'
}

t_48_24() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  : >"$CA_ST/tools_daemon_wrong_identity"
  ca_root install
  assert_eq 1 "$CA_RC" 'a foreign username after bootstrap fails installation'
  assert_contains 'loaded identity or arguments do not match after bootstrap' "$(<"$CA_ERR")" 'the refusal names the failed check'
  assert_contains 'takeback: cannot undo toolsdaemon' "$(<"$CA_ERR")" 'rollback reports the job that still needs attention'
  if grep -q 'bootout system/underground.tools' "$CA_ST/launchctl.log"; then fail 'rollback unloaded a foreign job'; fi
  [[ -e $CA_ST/tools_daemon_loaded && -f $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'rollback discarded the loaded job or its plist'
  [[ -x $CA_FS/opt/underground/bin/ug-tools && -f $CA_FS/opt/underground/lib/tools.rb ]] || fail 'rollback removed files needed by a scheduled job'
  local kind
  for kind in toolsdaemon syncagent syncbin synclib; do
    assert_contains "$kind " "$(<"$CA_FS/opt/underground/record")" "rollback records $kind"
  done
  /bin/rm -f "$CA_ST/tools_daemon_wrong_identity"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "the owner can remove the runtime after resolving the mismatch ($(<"$CA_ERR"))"
  csetup_assert_sync_runtime_gone
}

t_48_25() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local out rc=0
  out=$(ug_tools_daemon_print) || fail 'cannot read the system daemon'
  ug_tools_daemon_loaded_expected "$out" || fail 'the system root job with no username must match'
  : >"$CA_ST/tools_explicit_root"
  ug_tools_item_check toolsdaemon || fail 'the explicit root job must match'
  if ug_tools_daemon_loaded_expected "${out/domain = system/domain = gui\/501}"; then fail 'the GUI domain passed as system'; fi
  if ug_tools_daemon_loaded_expected "$out"$'\nuid = 501'; then fail 'a non-root uid passed as implicit root'; fi
  if ug_tools_daemon_loaded_expected "${out/--root/--other}"; then fail 'the wrong argument passed without a username'; fi
  : >"$CA_ST/launchctl_system_print_fail"
  ug_sync_explicit_undo=1
  ug_tools_item_undo toolsdaemon 2>"$CA_T/unload.err" || rc=$?
  assert_eq 1 "$rc" 'a failed launchctl read is not a missing job'
  assert_contains 'cannot confirm LaunchDaemon underground.tools is unloaded' "$(<"$CA_T/unload.err")" 'the error names the unresolved job'
  [[ -f $CA_FS/Library/LaunchDaemons/underground.tools.plist && -e $CA_ST/tools_daemon_loaded ]] || fail 'unknown job state lost the plist or job'
}
