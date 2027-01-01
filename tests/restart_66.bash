# shellcheck shell=bash

g66_system_config() {
  csetup_sync_config "${1:-30}"
  printf 'sync_at_boot: true\n' >>"$CS_SYNC" || fail 'cannot add sync_at_boot'
}

# C09.112: sync and tools start before login from one system job each.
t_66_1() {
  csetup_fixture
  csetup_install_account
  g66_system_config 30
  local out rc=0 check_rc=0 plist p log rec rc2=0
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_SYNC" 2>"$CA_T/v.err") || rc=$?
  assert_eq 0 "$rc" "sync validation accepts sync_at_boot true ($(<"$CA_T/v.err"))"
  assert_contains '"sync_at_boot":true' "$out" 'normalized sync settings keep sync_at_boot true'
  rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/config.rb" "$CS_SYNC" >/dev/null 2>"$CA_T/c.err" || rc=$?
  assert_eq 0 "$rc" "config.rb accepts sync_at_boot true ($(<"$CA_T/c.err"))"
  sed 's/^sync_at_boot: true$/sync_at_boot: "true"/' "$CS_SYNC" >"$CA_T/bad-boot.yml" || fail 'cannot write the bad sync_at_boot config'
  rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CA_T/bad-boot.yml" >/dev/null 2>"$CA_T/bad-boot.err" || rc=$?
  assert_eq 78 "$rc" 'a non-boolean sync_at_boot is refused'
  assert_contains 'sync_at_boot' "$(<"$CA_T/bad-boot.err")" 'the sync_at_boot refusal names the field'
  ca_cli --config "$CS_SYNC" --check >"$CA_T/check.out" 2>"$CA_T/check.err" || check_rc=$?
  assert_eq 0 "$check_rc" "ug-setup --check accepts sync_at_boot true ($(<"$CA_T/check.err"))"
  assert_contains 'install LaunchDaemon underground.sources' "$(<"$CA_T/check.out")" 'the plan names the system sync LaunchDaemon'
  assert_contains "running as $CA_USER" "$(<"$CA_T/check.out")" 'the plan names the unprivileged owner'
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'system sync install ends PASS'
  plist=$CA_FS/Library/LaunchDaemons/underground.sources.plist
  [[ -f $plist && ! -L $plist ]] || fail 'system sync LaunchDaemon plist is missing'
  assert_eq 644 "$(ug_mode_of "$plist")" 'system sync LaunchDaemon plist mode is 644'
  p=$(<"$plist")
  assert_contains '<string>underground.sources</string>' "$p" 'the daemon label is underground.sources'
  assert_contains '<key>UserName</key>' "$p" 'the daemon drops privileges to the owner user'
  assert_contains "<string>$CA_USER</string>" "$p" 'the daemon runs as the owner, not root'
  [[ $p != *'<string>root</string>'* ]] || fail 'the system sync daemon does not run as root'
  assert_contains '<key>GroupName</key>' "$p" 'the daemon names an unprivileged group'
  assert_contains '<string>staff</string>' "$p" 'the daemon runs in group staff'
  assert_contains '<string>/opt/underground/bin/ug-sync</string>' "$p" 'the daemon runs the installed ug-sync executable'
  [[ $p != *'<string>/usr/bin/ruby</string>'* ]] || fail 'the system sync daemon is not the direct ug-sync executable'
  assert_contains '<string>/opt/underground/owner/host.yml</string>' "$p" 'the daemon passes the installed config'
  assert_contains '<string>/opt/underground/logs/ug-sync.log</string>' "$p" 'the daemon logs in the root-owned logs folder'
  assert_contains "<string>$CA_HOME</string>" "$p" 'the daemon sets HOME to the owner home'
  assert_contains '<integer>30</integer>' "$p" 'the daemon StartInterval is every'
  [[ ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'sync_at_boot installed a GUI LaunchAgent'
  [[ ! -e $CA_ST/sync_agent_loaded ]] || fail 'sync_at_boot loaded a GUI LaunchAgent'
  [[ -e $CA_ST/sync_system_loaded && -e $CA_ST/tools_daemon_loaded ]] || fail 'the system sync and tools daemons are not both loaded'
  log=$(<"$CA_ST/launchctl.log")
  if printf '%s\n' "$log" | grep -q 'enable system/underground.sources'; then fail 'sync_at_boot must not override the system enable policy'; fi
  assert_contains "bootstrap system $plist" "$log" 'the system sync daemon is bootstrapped in the system domain'
  assert_contains 'print system/underground.sources' "$log" 'the system sync daemon is checked in the system domain'
  if printf '%s\n' "$log" | grep -Eq 'bootstrap gui/|bootout gui/|enable gui/'; then fail 'sync_at_boot touched a GUI sync job'; fi
  assert_eq 644 "$(ug_mode_of "$CA_FS/Library/LaunchDaemons/underground.tools.plist")" 'the tools LaunchDaemon plist mode is 644'
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains 'syncagent /Library/LaunchDaemons/underground.sources.plist' "$rec" 'the record names the system sync plist'
  [[ $rec != *"$CA_HOME/Library/LaunchAgents/underground.sources.plist"* ]] || fail 'the record names a GUI sync plist'
  awk '$1 == "syncagent" { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail 'the record names syncagent once'
  awk '$1 == "toolsdaemon" { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail 'the record names toolsdaemon once'
  out=$(ug_sync_proof 2>&1) || rc2=$?
  assert_eq 0 "$rc2" "system sync proof passes ($out)"
  assert_contains 'registered and loaded in system' "$out" 'proof names the system registration'
  assert_contains "as $CA_USER (not root)" "$out" 'proof names the unprivileged owner'
}

# C09.112 safety: system opt-in refuses existing GUI jobs and unsafe log paths.
t_66_2() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local gui_plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist
  local before_plist before_rec
  before_plist=$(<"$gui_plist")
  before_rec=$(<"$CA_FS/opt/underground/record")
  printf 'sync_at_boot: true\n' >>"$CS_SYNC" || fail 'cannot enable sync_at_boot'
  csetup_stage_sync
  ca_root install
  assert_eq 2 "$CA_RC" 'sync_at_boot refuses while a recorded GUI sync is installed'
  assert_contains 'remove-sync' "$(<"$CA_ERR")" 'the active GUI refusal names remove-sync'
  assert_eq "$before_plist" "$(<"$gui_plist")" 'the refusal leaves the GUI sync plist unchanged'
  assert_eq "$before_rec" "$(<"$CA_FS/opt/underground/record")" 'the refusal leaves the record unchanged'
  [[ -e $CA_ST/sync_agent_loaded && ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'the refusal left the GUI job loaded or installed the system job'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "explicit remove-sync clears the recorded GUI job ($(<"$CA_ERR"))"
  csetup_assert_sync_runtime_gone
  [[ ! -e $gui_plist && ! -e $CA_ST/sync_agent_loaded && ! -e $CA_ST/sync_system_loaded ]] || fail 'explicit remove-sync left a sync job behind'

  csetup_fixture
  csetup_install_account
  printf '<plist/>\n' >"$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist" || fail 'cannot write the legacy GUI plist'
  : >"$CA_ST/sync_agent_loaded" || fail 'cannot mark the legacy GUI job loaded'
  before_rec=$(<"$CA_FS/opt/underground/record")
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 77 "$CA_RC" 'sync_at_boot refuses an unrecorded owner LaunchAgent'
  assert_contains 'owner LaunchAgent underground.sources exists or is loaded' "$(<"$CA_ERR")" 'the refusal names the GUI job'
  [[ -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist && -e $CA_ST/sync_agent_loaded ]] || fail 'the unrecorded GUI job was removed or unloaded'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'sync_at_boot installed a system job beside the GUI job'
  assert_eq "$before_rec" "$(<"$CA_FS/opt/underground/record")" 'the refused install leaves the account record unchanged'

  csetup_fixture
  csetup_install_account
  mkdir -p "$CA_FS/opt/underground/logs" || fail 'cannot make the logs folder'
  chmod 777 "$CA_FS/opt/underground/logs" || fail 'cannot open the logs folder'
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 77 "$CA_RC" 'sync_at_boot refuses a group/other writable log folder'
  assert_contains 'system sync log path /opt/underground/logs/ug-sync.log' "$(<"$CA_ERR")" 'the refusal names the unsafe log path'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'an unsafe log folder installed the system job'
  assert_eq 777 "$(ug_mode_of "$CA_FS/opt/underground/logs")" 'the refusal does not change the unsafe folder mode'
  chmod 755 "$CA_FS/opt/underground/logs" || fail 'cannot restore the logs folder mode'
  ln -s /etc/passwd "$CA_FS/opt/underground/logs/ug-sync.log" || fail 'cannot write the log symlink'
  csetup_stage_sync
  ca_root install
  assert_eq 77 "$CA_RC" 'sync_at_boot refuses a symlink log file'
  assert_contains 'system sync log path /opt/underground/logs/ug-sync.log' "$(<"$CA_ERR")" 'the symlink refusal names the log path'
  [[ -L $CA_FS/opt/underground/logs/ug-sync.log && ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist ]] || fail 'the symlink refusal removed the link or installed the job'
  /bin/rm -f "$CA_FS/opt/underground/logs/ug-sync.log"
  printf 'unsafe log\n' >"$CA_FS/opt/underground/logs/ug-sync.log" || fail 'cannot write the unsafe log file'
  chmod 666 "$CA_FS/opt/underground/logs/ug-sync.log" || fail 'cannot open the log file mode'
  csetup_stage_sync
  ca_root install
  assert_eq 77 "$CA_RC" 'sync_at_boot refuses a writable log file'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'a writable log file installed the system job'
}

# C09.113: proof/teardown/reinstall keep one system run and reject lost registration.
t_66_3() {
  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  local out rc=0 rec pout proof_rc=0
  ca_root prove
  assert_eq 0 "$CA_RC" "system sync prove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'system sync prove ends PASS'
  out=$(<"$CA_OUT")
  assert_contains 'sync daemon' "$out" 'the proof table names the sync daemon'
  assert_contains 'registered and loaded in system' "$out" 'the proof table names the system registration'
  [[ -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && -e $CA_ST/sync_system_loaded ]] || fail 'prove leaves the system sync daemon installed'
  [[ ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist && ! -e $CA_ST/sync_agent_loaded ]] || fail 'prove created a GUI sync job'
  [[ $(grep -c "bootstrap system $CA_FS/Library/LaunchDaemons/underground.sources.plist" "$CA_ST/launchctl.log") -ge 2 ]] || fail 'prove bootstraps the system sync daemon again'
  [[ $(grep -c 'bootout system/underground.sources' "$CA_ST/launchctl.log") -ge 1 ]] || fail 'prove unloads the system sync daemon for teardown'
  rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
  assert_eq 0 "$rc" 'the installed system registration checks cleanly'
  /bin/rm -f "$CA_ST/sync_system_loaded"
  printf '<plist/>\n' >"$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist" || fail 'cannot write a prior GUI plist'
  : >"$CA_ST/sync_agent_loaded" || fail 'cannot mark a prior GUI job loaded'
  rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
  assert_eq 1 "$rc" 'a missing system registration fails even with a loaded GUI job present'
  proof_rc=0; pout=$(ug_sync_proof 2>&1) || proof_rc=$?
  assert_eq 1 "$proof_rc" 'proof does not pass on a missing system registration'
  assert_contains 'missing, disabled or different' "$pout" 'proof names the missing system registration'
  /bin/rm -f "$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist" "$CA_ST/sync_agent_loaded"
  : >"$CA_ST/sync_system_loaded"
  : >"$CA_ST/sync_system_disabled"
  rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
  assert_eq 1 "$rc" 'a disabled system registration fails proof/check'
  /bin/rm -f "$CA_ST/sync_system_disabled"
  rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
  assert_eq 0 "$rc" 'the restored system registration checks cleanly'
  csetup_seed_data
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "system remove-sync succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'system remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec != *'syncagent '* ]] || fail 'remove-sync drops the system syncagent line'
  [[ $(<"$CA_FS/opt/underground/owner/fetched/blob") == data ]] || fail 'remove-sync keeps retained owner data'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit1 ]] || fail 'remove-sync keeps the last good delivery'
  [[ -e $CA_FS/Users/Shared/underground-status/underground.json ]] || fail 'remove-sync keeps published status'
}

# C09.112/C09.114: default proof mode stays GUI; system opt-in uses boot triggers and retry interval.
t_66_4() {
  csetup_fixture
  csetup_install_account
  csetup_sync_config 30
  csetup_stage_sync
  assert_eq 0 "$cfg_sync_at_boot" 'omitted sync_at_boot keeps the non-boot mode'
  ca_root install
  assert_eq 0 "$CA_RC" "default GUI sync install succeeds ($(<"$CA_ERR"))"
  [[ -f $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist && -e $CA_ST/sync_agent_loaded ]] || fail 'default mode does not use the owner LaunchAgent'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'default mode installed a system sync daemon'
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "syncagent $CA_HOME/Library/LaunchAgents/underground.sources.plist" "$rec" 'the default record names the owner LaunchAgent'

  csetup_fixture
  csetup_install_account
  g66_system_config 7
  csetup_stage_sync
  assert_eq 1 "$cfg_sync_at_boot" 'sync_at_boot true selects the system mode'
  ca_root install
  assert_eq 0 "$CA_RC" "system retry sync install succeeds ($(<"$CA_ERR"))"
  local p t
  p=$(<"$CA_FS/Library/LaunchDaemons/underground.sources.plist")
  assert_contains '<key>RunAtLoad</key>' "$p" 'the system sync daemon starts at boot without login'
  assert_contains '<key>StartInterval</key>' "$p" 'the system sync daemon has a retry interval'
  assert_contains '<integer>7</integer>' "$p" 'the system sync daemon retries at the configured every value'
  t=$(<"$CA_FS/Library/LaunchDaemons/underground.tools.plist")
  assert_contains '<key>RunAtLoad</key>' "$t" 'the tools daemon starts at boot without login'
  assert_contains '<integer>30</integer>' "$t" 'the tools daemon keeps its bounded retry interval'
  [[ -e $CA_ST/sync_system_loaded && -e $CA_ST/tools_daemon_loaded && ! -e $CA_ST/sync_agent_loaded ]] || fail 'system opt-in did not load only system daemons'
  [[ ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'system retry config installed a GUI job'
  [[ -e $CA_FS/Users/Shared/underground-status/underground.json ]] || fail 'system sync install published a fresh status'
}

# C09.112 safety: disabled/unreadable system policy is refused, never enabled;
# pre-bootstrap policy changes and unrelated loaded jobs are not overridden.
t_66_5() {
  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  : >"$CA_ST/sync_system_disabled"
  ca_root install
  assert_eq 77 "$CA_RC" 'a disabled system sync job is refused before install'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the disabled job refusal ends with FAIL preflight'
  assert_contains 'LaunchDaemon underground.sources is disabled in the system domain' "$(<"$CA_ERR")" 'the refusal names the disabled daemon'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'a disabled daemon was installed or loaded'
  if grep -q 'enable system/underground.sources' "$CA_ST/launchctl.log"; then fail 'setup enabled a disabled system daemon'; fi

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  : >"$CA_ST/sync_system_disabled_unreadable"
  ca_root install
  assert_eq 77 "$CA_RC" 'unreadable system enablement is refused before install'
  assert_contains 'cannot verify system LaunchDaemon enablement for underground.sources' "$(<"$CA_ERR")" 'the refusal names unreadable enablement'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'unreadable enablement installed or loaded the daemon'
  if grep -q 'enable system/underground.sources' "$CA_ST/launchctl.log"; then fail 'setup enabled a daemon with unreadable policy'; fi

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  : >"$CA_ST/sync_system_disabled_toggle"
  ca_root install
  assert_eq 1 "$CA_RC" 'a system policy change before bootstrap fails the install'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the pre-bootstrap policy refusal names the sync agent step'
  assert_contains 'LaunchDaemon underground.sources is disabled in the system domain' "$(<"$CA_ERR")" 'the pre-bootstrap refusal names the disabled daemon'
  if grep -q 'bootstrap system .*underground.sources.plist' "$CA_ST/launchctl.log"; then fail 'the sync daemon was bootstrapped after policy changed to disabled'; fi
  if grep -q 'enable system/underground.sources' "$CA_ST/launchctl.log"; then fail 'setup enabled the system daemon before bootstrap'; fi
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'the pre-bootstrap policy change left the system job or plist'
  [[ $(<"$CA_FS/opt/underground/record") != *'syncagent '* ]] || fail 'the pre-bootstrap policy change kept a syncagent record line'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  : >"$CA_ST/sync_system_appear_after_plan"
  : >"$CA_ST/sync_system_unrelated"
  ca_root install
  assert_eq 1 "$CA_RC" 'an unrelated loaded system job fails the install'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the unrelated job refusal names the sync agent step'
  assert_contains 'already loaded and does not match this installation; not booting it out' "$(<"$CA_ERR")" 'the refusal says the unrelated job stays loaded'
  if grep -q 'bootout system/underground.sources' "$CA_ST/launchctl.log"; then fail 'an unrelated loaded job was booted out'; fi
  if grep -q 'enable system/underground.sources' "$CA_ST/launchctl.log"; then fail 'setup enabled the system daemon beside an unrelated job'; fi
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded ]] || fail 'the unrelated job install left the sync daemon plist or loaded marker'
  [[ $(<"$CA_FS/opt/underground/record") != *'syncagent '* ]] || fail 'the unrelated job install kept a syncagent record line'

  csetup_fixture
  g66_system_config 30
  csetup_stage_sync
  local log_rc=0 check_rc=0
  ug_sync_system_log_ok || log_rc=$?
  assert_eq 0 "$log_rc" 'missing config and log folders with safe ancestors pass system log preflight'
  ca_cli --config "$CS_SYNC" --check >"$CA_T/fresh.out" 2>"$CA_T/fresh.err" || check_rc=$?
  assert_eq 2 "$check_rc" 'fresh host sync_at_boot check still asks for the account first'
  [[ $(<"$CA_T/fresh.err") != *'system sync log path'* ]] || fail 'fresh host failed system log preflight'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'fresh host preflight created the config folder'
}

# C09.112/C09.113: changed settings still remove the recorded system daemon;
# wrong loaded identity or full argv fails status proof and removal.
t_66_6() {
  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds before settings change ($(<"$CA_ERR"))"
  sed -e 's/^every: 30$/every: 45/' -e 's/^sync_at_boot: true$/sync_at_boot: false/' "$CS_SYNC" >"$CA_T/changed.yml" || fail 'cannot write the changed sync config'
  /bin/mv -- "$CA_T/changed.yml" "$CS_SYNC" || fail 'cannot replace the sync config'
  csetup_stage_sync
  assert_eq 0 "$cfg_sync_at_boot" 'changed settings select the non-boot mode'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync uses the recorded system path after settings change ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync after settings change ends PASS'
  csetup_assert_sync_runtime_gone
  local rec before_rec rc=0 proof_rc=0 pout
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec != *'syncagent '* && $rec != *'toolsdaemon '* ]] || fail 'remove-sync drops the recorded system jobs after settings change'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds before wrong-identity checks ($(<"$CA_ERR"))"
  : >"$CA_ST/sync_system_wrong_identity"
  rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
  assert_eq 1 "$rc" 'a loaded system job with the wrong username fails status check'
  /bin/rm -f "$CA_ST/sync_system_wrong_identity"
  : >"$CA_ST/sync_system_wrong_args"
  rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
  assert_eq 1 "$rc" 'a loaded system job with the wrong full argv fails status check'
  proof_rc=0; pout=$(ug_sync_proof 2>&1) || proof_rc=$?
  assert_eq 1 "$proof_rc" 'proof does not pass with the wrong loaded full argv'
  before_rec=$(<"$CA_FS/opt/underground/record")
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync refuses a loaded system job with the wrong full argv'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the wrong-argv refusal ends FAIL remove-sync'
  assert_contains 'LaunchDaemon underground.sources is loaded but does not match this installation' "$(<"$CA_ERR")" 'the wrong-argv refusal names the loaded mismatch'
  if grep -q 'bootout system/underground.sources' "$CA_ST/launchctl.log"; then fail 'remove-sync booted out a system job with the wrong full argv'; fi
  if grep -q 'bootout system/underground.tools' "$CA_ST/launchctl.log"; then fail 'remove-sync touched tools after the sync mismatch'; fi
  assert_eq "$before_rec" "$(<"$CA_FS/opt/underground/record")" 'the wrong-argv refusal leaves the record unchanged'

  /bin/rm -f "$CA_ST/sync_system_wrong_args"
  : >"$CA_ST/tools_daemon_wrong_args"
  rc=0; ug_tools_item_check toolsdaemon "$(ug_tools_daemon_logical)" || rc=$?
  assert_eq 1 "$rc" 'a loaded tools daemon with the wrong full argv fails status check'
  /bin/rm -f "$CA_ST/tools_daemon_wrong_args"
  : >"$CA_ST/tools_daemon_wrong_identity"
  rc=0; ug_tools_item_check toolsdaemon "$(ug_tools_daemon_logical)" || rc=$?
  assert_eq 1 "$rc" 'a loaded tools daemon with the wrong username fails status check'
  /bin/rm -f "$CA_ST/tools_daemon_wrong_identity"
  : >"$CA_ST/tools_daemon_wrong_args"
  before_rec=$(<"$CA_FS/opt/underground/record")
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync refuses a loaded tools daemon with the wrong full argv'
  assert_contains 'LaunchDaemon underground.tools is loaded but does not match this installation' "$(<"$CA_ERR")" 'the tools refusal names the loaded mismatch'
  if grep -q 'bootout system/underground.tools' "$CA_ST/launchctl.log"; then fail 'remove-sync booted out a tools daemon with the wrong full argv'; fi
  if grep -q 'bootout system/underground.sources' "$CA_ST/launchctl.log"; then fail 'remove-sync touched sync after the tools mismatch'; fi
  assert_eq "$before_rec" "$(<"$CA_FS/opt/underground/record")" 'the tools wrong-argv refusal leaves the record unchanged'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  : >"$CA_ST/sync_system_wrong_identity"
  ca_root install
  assert_eq 1 "$CA_RC" 'a wrong loaded identity after bootstrap fails the install'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the wrong loaded identity install names the sync agent step'
  assert_contains 'loaded identity or arguments do not match' "$(<"$CA_ERR")" 'the install refusal names the loaded identity mismatch'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist ]] || fail 'the wrong loaded identity install left the plist'
  [[ $(<"$CA_FS/opt/underground/record") != *'syncagent '* ]] || fail 'the wrong loaded identity install kept a syncagent record line'

  csetup_fixture
  csetup_install_account
  before_rec=$(<"$CA_FS/opt/underground/record")
  g66_system_config 30
  csetup_stage_sync
  : >"$CA_ST/tools_daemon_appear_after_plan"
  : >"$CA_ST/tools_daemon_unrelated"
  ca_root install
  assert_eq 1 "$CA_RC" 'an unrelated loaded tools job fails installation'
  assert_eq 'FAIL tools-daemon' "$(tail -n 1 "$CA_OUT")" 'the unrelated tools job failure names the tools daemon step'
  assert_contains 'LaunchDaemon underground.tools is already loaded and does not match this installation; not booting it out' "$(<"$CA_ERR")" 'the failure keeps the unrelated tools job'
  if grep -q 'bootout system/underground.tools' "$CA_ST/launchctl.log"; then fail 'rollback booted out an unrelated tools job'; fi
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'rollback created or left the tools plist'
  assert_eq "$before_rec" "$(<"$CA_FS/opt/underground/record")" 'failed tools install rolls back the sync runtime record'
  [[ ! -e $CA_FS/opt/underground/bin && ! -e $CA_FS/opt/underground/lib && ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist && ! -e $CA_ST/sync_system_loaded && ! -e $CA_ST/tools_daemon_loaded ]] || fail 'failed tools install left the sync runtime behind'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds before rollback content checks ($(<"$CA_ERR"))"
  local tp sp urc=0 src=0
  tp=$CA_FS/Library/LaunchDaemons/underground.tools.plist
  sp=$CA_FS/Library/LaunchDaemons/underground.sources.plist
  printf '<plist>replaced tools</plist>\n' >"$tp" || fail 'cannot replace the tools plist'
  ug_sync_explicit_undo=0
  ug_sync_created_files=("$tp")
  ug_tools_item_undo toolsdaemon || urc=$?
  assert_eq 1 "$urc" 'rollback cannot confirm ownership of a replaced tools plist'
  [[ -e $CA_ST/tools_daemon_loaded ]] || fail 'rollback unloaded a job with a replaced tools plist'
  assert_eq '<plist>replaced tools</plist>' "$(<"$tp")" 'rollback leaves a replaced tools plist in place'
  printf '<plist>replaced sync</plist>\n' >"$sp" || fail 'cannot replace the sync plist'
  ug_sync_created_files=("$sp")
  ug_sync_item_undo syncagent /Library/LaunchDaemons/underground.sources.plist || src=$?
  assert_eq 0 "$src" 'rollback skips a replaced sync plist without failing'
  assert_eq '<plist>replaced sync</plist>' "$(<"$sp")" 'rollback leaves a replaced sync plist in place'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds before missing-plist teardown ($(<"$CA_ERR"))"
  sp=$CA_FS/Library/LaunchDaemons/underground.sources.plist
  tp=$CA_FS/Library/LaunchDaemons/underground.tools.plist
  /bin/rm -f "$sp" "$tp" || fail 'cannot remove the recorded plists'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync unloads recorded jobs whose plists are missing ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'missing-plist remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
  [[ $(<"$CA_FS/opt/underground/record") != *'syncagent '* && $(<"$CA_FS/opt/underground/record") != *'toolsdaemon '* ]] || fail 'missing-plist remove-sync drops the daemon record lines'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds before dangling-link teardown ($(<"$CA_ERR"))"
  sp=$CA_FS/Library/LaunchDaemons/underground.sources.plist
  /bin/rm -f "$sp" || fail 'cannot remove the sync plist for the symlink case'
  ln -s /tmp/missing-underground-sync "$sp" || fail 'cannot write the dangling sync plist link'
  before_rec=$(<"$CA_FS/opt/underground/record")
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync refuses a dangling sync plist link'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the dangling-link refusal ends FAIL remove-sync'
  assert_contains 'not a plain file' "$(<"$CA_ERR")" 'the dangling-link refusal names the unsafe plist'
  [[ -L $sp ]] || fail 'the dangling plist link was removed'
  if grep -q 'bootout system/underground.sources' "$CA_ST/launchctl.log"; then fail 'a dangling plist link still unloaded the job'; fi
  assert_eq "$before_rec" "$(<"$CA_FS/opt/underground/record")" 'the dangling-link refusal leaves the record unchanged'
}

# C09.112/C09.113: GUI remove-sync and rollback verify the loaded LaunchAgent
# path, script and config before booting it out.
t_66_7() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  local marker rec uid rc=0 proof_rc=0 sp
  local gui_plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist
  uid=$(ug_user_uid "$CA_USER")
  for marker in sync_agent_wrong_identity sync_agent_wrong_args sync_agent_wrong_config; do
    : >"$CA_ST/$marker"
    rc=0; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || rc=$?
    assert_eq 1 "$rc" "$marker fails the sync agent check"
    proof_rc=0; ug_sync_proof >/dev/null 2>&1 || proof_rc=$?
    assert_eq 1 "$proof_rc" "$marker fails the sync proof"
    rec=$(<"$CA_FS/opt/underground/record")
    : >"$CA_ST/launchctl.log"
    ca_root remove-sync
    assert_eq 77 "$CA_RC" "$marker refuses remove-sync"
    assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" "$marker refusal ends FAIL remove-sync"
    assert_contains 'LaunchAgent underground.sources is loaded but does not match this installation' "$(<"$CA_ERR")" "$marker refusal names the loaded mismatch"
    if grep -q "bootout gui/$uid/underground.sources" "$CA_ST/launchctl.log"; then fail "$marker booted out a wrong GUI job"; fi
    assert_eq "$rec" "$(<"$CA_FS/opt/underground/record")" "$marker leaves the record unchanged"
    [[ -f $gui_plist && -e $CA_ST/sync_agent_loaded ]] || fail "$marker removed the installed GUI job"
    /bin/rm -f "$CA_ST/$marker"
  done
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "matching GUI identity allows remove-sync ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'matching GUI identity remove-sync ends PASS'
  csetup_assert_sync_runtime_gone

  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  : >"$CA_ST/sync_agent_wrong_identity"
  ca_root install
  assert_eq 1 "$CA_RC" 'a wrong loaded GUI identity fails the install'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the wrong loaded GUI identity names the sync agent step'
  assert_contains 'LaunchAgent underground.sources loaded identity or arguments do not match' "$(<"$CA_ERR")" 'the GUI install refusal names the loaded mismatch'
  uid=$(ug_user_uid "$CA_USER")
  if grep -q "bootout gui/$uid/underground.sources" "$CA_ST/launchctl.log"; then fail 'rollback booted out a wrong GUI job'; fi
  [[ -e $CA_ST/sync_agent_loaded ]] || fail 'rollback unloaded the wrong GUI job'
  [[ ! -e $gui_plist ]] || fail 'rollback left the GUI sync plist'
  [[ $(<"$CA_FS/opt/underground/record") != *'syncagent '* ]] || fail 'rollback kept a syncagent record line'

  csetup_fixture
  csetup_install_account
  g66_system_config 30
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "system sync install succeeds before lost system plist coverage ($(<"$CA_ERR"))"
  sp=$CA_FS/Library/LaunchDaemons/underground.sources.plist
  /bin/rm -f "$sp" || fail 'cannot remove the system sync plist'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync unloads the recorded system job whose plist is missing ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'lost system plist remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
  [[ $(<"$CA_FS/opt/underground/record") != *'syncagent '* && $(<"$CA_FS/opt/underground/record") != *'toolsdaemon '* ]] || fail 'lost system plist remove-sync drops the system daemon records'
}
