cfw_start_check() {
  CFW_RC=0
  CFW_OUT=$CA_T/fw-start.out
  CFW_ERR=$CA_T/fw-start.err
  ug_firewall_start_check >"$CFW_OUT" 2>"$CFW_ERR" || CFW_RC=$?
}

cfw_anchor_rules() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); r=(d["anchors"]||{})["com.apple/opt-underground"]; puts(r.is_a?(Array) ? r : "")' "$CA_ST/pf.json"
}

cfw_save_pf() {
  cp -- "$CA_ST/pf.json" "$CA_T/pf.baseline" || fail 'cannot save the baseline pf state'
}

cfw_restore_pf() {
  cp -- "$CA_T/pf.baseline" "$CA_ST/pf.json" || fail 'cannot restore the baseline pf state'
}

cfw_change_pf() {
  local op=$1
  /usr/bin/ruby -rjson -e '
    path, op = ARGV
    db = JSON.parse(File.read(path))
    rules = db["anchors"]["com.apple/opt-underground"]
    case op
    when "drop_anchor" then db["anchors"].delete("com.apple/opt-underground")
    when "drop_rule" then rules.pop
    when "extra_rule" then rules << "pass in quick inet proto tcp from any to any port = 2222"
    when "reorder" then rules.reverse!
    else abort "unknown op #{op}"
    end
    File.write(path, JSON.generate(db))
  ' "$CA_ST/pf.json" "$op" || fail "cannot change the test pf rules: $op"
}

cfw_baseline() {
  ca_fixture
  ca_load_config
  ca_root install
  assert_eq 0 "$CA_RC" "baseline install succeeds ($(<"$CA_ERR"))"
  cfw_save_pf
}

cfw_run_loader() {
  CFW_RC=0
  CFW_OUT=$CA_T/loader.out
  CFW_ERR=$CA_T/loader.err
  "$CA_FS/opt/underground/pf-load" --root "$CA_FS/opt/underground" >"$CFW_OUT" 2>"$CFW_ERR" || CFW_RC=$?
}

cfw_assert_loader_fault() {
  local needle=$1 what=$2
  assert_eq 77 "$CFW_RC" "$what exits 77"
  assert_contains "$needle" "$(<"$CFW_ERR")" "$what names $needle"
  assert_contains 'exposure blocked' "$(<"$CFW_ERR")" "$what blocks exposure"
  assert_contains 'report this fault' "$(<"$CFW_ERR")" "$what reports the fault"
}

cfw_assert_start_refusal() {
  local needle=$1 what=$2
  assert_eq 77 "$CFW_RC" "$what exits 77"
  assert_contains "$needle" "$(<"$CFW_ERR")" "$what names $needle"
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" "$what says to restore the firewall"
}

cfw_assert_no_sync_side_effects() {
  local what=$1 before_record=$2 before_tree=$3 before_pf=$4 before_launch=$5
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" "$what leaves the record unchanged"
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" "$what leaves the installation folder unchanged"
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" "$what leaves the pf rules unchanged"
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable'; then fail "$what does not touch launchd"; fi
  [[ ! -e $CA_FS/opt/underground/bin && ! -e $CA_FS/opt/underground/lib && ! -e $CA_FS/opt/underground/owner && ! -e $CA_FS/opt/underground/config ]] || fail "$what creates no runtime folders"
  [[ ! -e $CA_FS/Users/Shared/underground-status ]] || fail "$what creates no status folder"
  csetup_assert_sync_runtime_gone
}

t_51_1() {
  cfw_baseline
  local before_anchor before_log
  before_anchor=$(cfw_anchor_rules)
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_start_check
  assert_eq 0 "$CFW_RC" "enabled pf with exact ordered normalized rules is accepted ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "an accepted firewall check is quiet: $(<"$CFW_ERR")"
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the second start check accepts the same rules'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'the start check leaves the anchor rules unchanged'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the start check does not reload the anchor'; fi
}

t_51_2() {
  cfw_baseline
  local before_anchor before_log
  before_anchor=$(cfw_anchor_rules)
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  : >"$CA_ST/pf_off"
  cfw_start_check
  cfw_assert_start_refusal 'pf is disabled' 'a disabled firewall'
  /bin/rm -f "$CA_ST/pf_off"
  : >"$CA_ST/pf_status_fail"
  cfw_start_check
  cfw_assert_start_refusal 'cannot read pf status' 'an unreadable pf status'
  /bin/rm -f "$CA_ST/pf_status_fail"
  : >"$CA_ST/pf_status_unknown"
  cfw_start_check
  cfw_assert_start_refusal 'cannot read pf status' 'an unknown pf status'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'the status refusals leave the anchor rules unchanged'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the status refusals do not reload the anchor'; fi
}

t_51_3() {
  cfw_baseline
  local before_anchor
  before_anchor=$(cfw_anchor_rules)
  : >"$CA_ST/pf_rules_read_fail"
  cfw_start_check
  cfw_assert_start_refusal 'rule state unreadable' 'an unreadable anchor rule table'
  /bin/rm -f "$CA_ST/pf_rules_read_fail"
  : >"$CA_ST/pf_list_fail"
  cfw_start_check
  cfw_assert_start_refusal 'rule state unreadable' 'an unreadable anchor list'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'unreadable rule checks leave the anchor rules unchanged'
}

t_51_4() {
  cfw_baseline
  local op before_anchor after_anchor
  for op in drop_anchor drop_rule extra_rule reorder; do
    cfw_restore_pf
    cfw_change_pf "$op"
    before_anchor=$(cfw_anchor_rules)
    cfw_start_check
    cfw_assert_start_refusal 'firewall rules differ' "a $op anchor"
    after_anchor=$(cfw_anchor_rules)
    assert_eq "$before_anchor" "$after_anchor" "a $op anchor keeps its rules"
  done
  cfw_restore_pf
}

t_51_5() {
  csetup_fixture
  csetup_install_account
  local before_record before_tree before_pf before_launch
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  : >"$CA_ST/pf_off"
  csetup_stage_sync
  ca_root install
  assert_eq 77 "$CA_RC" 'sync install with pf disabled exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the disabled refusal ends with FAIL preflight'
  assert_contains 'pf is disabled' "$(<"$CA_ERR")" 'the disabled firewall is named'
  assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" 'the disabled refusal says to restore the firewall'
  cfw_assert_no_sync_side_effects 'the disabled sync refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
}

t_51_6() {
  csetup_fixture
  csetup_install_account
  cfw_save_pf
  csetup_stage_sync
  local op before_record before_tree before_pf before_launch
  for op in drop_anchor drop_rule extra_rule reorder; do
    cfw_restore_pf
    cfw_change_pf "$op"
    before_record=$(<"$CA_FS/opt/underground/record")
    before_tree=$(tree_digest "$CA_FS/opt/underground")
    before_pf=$(<"$CA_ST/pf.json")
    before_launch=$(wc -l <"$CA_ST/launchctl.log")
    ca_root install
    assert_eq 77 "$CA_RC" "sync install with a $op anchor exits unsafe"
    assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" "the $op refusal ends with FAIL preflight"
    assert_contains 'firewall rules differ' "$(<"$CA_ERR")" "the $op anchor difference is named"
    assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" "the $op refusal says to restore the firewall"
    cfw_assert_no_sync_side_effects "the $op sync refusal" "$before_record" "$before_tree" "$before_pf" "$before_launch"
  done
  cfw_restore_pf
}

t_51_7() {
  csetup_fixture
  csetup_install_account
  local before_record before_tree before_pf before_launch
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  csetup_stage_sync
  : >"$CA_ST/pf_rules_read_fail"
  ca_root prove
  assert_eq 77 "$CA_RC" 'sync prove with unreadable rules exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the unreadable prove refusal ends with FAIL preflight'
  assert_contains 'rule state unreadable' "$(<"$CA_ERR")" 'the unreadable rule state is named'
  assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" 'the prove refusal says to restore the firewall'
  cfw_assert_no_sync_side_effects 'the unreadable prove refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
}

t_51_8() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  local marker before_record before_tree before_pf before_launch
  for marker in pf_status_fail pf_status_unknown; do
    /bin/rm -f "$CA_ST/pf_status_fail" "$CA_ST/pf_status_unknown"
    : >"$CA_ST/$marker"
    before_record=$(<"$CA_FS/opt/underground/record")
    before_tree=$(tree_digest "$CA_FS/opt/underground")
    before_pf=$(<"$CA_ST/pf.json")
    before_launch=$(wc -l <"$CA_ST/launchctl.log")
    ca_root install
    assert_eq 77 "$CA_RC" "sync install with $marker exits unsafe"
    assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" "the $marker refusal ends with FAIL preflight"
    assert_contains 'cannot read pf status' "$(<"$CA_ERR")" "$marker names the unreadable status"
    assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" "$marker says to restore the firewall"
    cfw_assert_no_sync_side_effects "the $marker sync refusal" "$before_record" "$before_tree" "$before_pf" "$before_launch"
  done
}

t_51_9() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  printf '.underground.sources.' >"$CA_ST/pf_late_off" || fail 'cannot set the late firewall fault'
  local before_record before_anchor before_launch
  before_record=$(<"$CA_FS/opt/underground/record")
  before_anchor=$(cfw_anchor_rules)
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'a firewall fault before the sync agent bootstrap exits unsafe'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the late sync agent failure is named'
  assert_contains 'pf is disabled' "$(<"$CA_ERR")" 'the late disabled firewall is named'
  assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" 'the late refusal says to restore the firewall'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the refused install takes its work back'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap gui/'; then fail 'the sync agent is not bootstrapped after the firewall fault'; fi
  csetup_assert_sync_runtime_gone
  [[ ! -e $CA_FS/opt/underground/owner && ! -e $CA_FS/opt/underground/config && ! -e $CA_FS/Users/Shared/underground-status ]] || fail 'the empty sync folders are taken back'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the account record returns to the step1 baseline'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'the late fault leaves the anchor rules unchanged'
  [[ ! -e $CA_ST/sync_agent_loaded ]] || fail 'the sync agent is not loaded'
}

t_51_10() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  printf '.underground.tools.' >"$CA_ST/pf_late_drop" || fail 'cannot set the late rule fault'
  local before_record before_launch rec k rules
  before_record=$(<"$CA_FS/opt/underground/record")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'a rule change before the tools daemon bootstrap exits unsafe'
  assert_eq 'FAIL tools-daemon' "$(tail -n 1 "$CA_OUT")" 'the late tools daemon failure is named'
  assert_contains 'firewall rules differ' "$(<"$CA_ERR")" 'the late rule change is named'
  assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" 'the late rule refusal says to restore the firewall'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the refused install takes its work back'
  tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootstrap gui/' || fail 'the sync agent started before the late rule fault'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootstrap system'; then fail 'the tools daemon is not bootstrapped after the rule change'; fi
  csetup_assert_sync_runtime_gone
  [[ ! -e $CA_FS/opt/underground/owner && ! -e $CA_FS/opt/underground/config ]] || fail 'the empty sync folders are taken back'
  [[ -f $CA_FS/Users/Shared/underground-status/underground.json ]] || fail 'the published status stays after take-back'
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_record" "$rec" 'the account record lines stay'
  [[ $rec == *'syncstatus /Users/Shared/underground-status'* ]] || fail 'the retained status marker stays'
  for k in synchost syncbin synclib syncagent toolsdaemon; do [[ $rec != *"$k "* ]] || fail "the take-back drops $k"; done
  [[ ! -e $CA_ST/sync_agent_loaded && ! -e $CA_ST/tools_daemon_loaded ]] || fail 'no job stays loaded'
  rules=$(cfw_anchor_rules)
  [[ $rules != *'block return in quick proto udp from any to any port = 8378'* ]] || fail 'the changed anchor rules are preserved'
}

t_51_11() {
  ca_fixture
  ca_load_config
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'the initial plan has no refusal'
  local plan
  plan=$(ug_plan_print)
  assert_contains 'install firewall loader /opt/underground/pf-load' "$plan" 'the plan lists the protected loader'
  assert_contains 'install LaunchDaemon /Library/LaunchDaemons/underground.firewall.plist' "$plan" 'the plan lists the boot daemon'
  assert_contains 'load pf anchor com.apple/opt-underground and keep it restored' "$plan" 'the plan says the anchor is kept restored'
  [[ ! -e $CA_FS/opt/underground/pf-load && ! -e $CA_FS/Library/LaunchDaemons/underground.firewall.plist ]] || fail 'the plan creates no loader files'
  cfw_baseline
  local loader=$CA_FS/opt/underground/pf-load plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist rec text line
  assert_eq 555 "$(ug_mode_of "$loader")" 'the loader is mode 555'
  assert_eq 644 "$(ug_mode_of "$plist")" 'the firewall LaunchDaemon plist is mode 644'
  ug_firewall_loader_check || fail 'the installed loader matches the protected template'
  ug_firewall_daemon_check || fail 'the installed plist matches the protected template'
  text=$(<"$plist")
  assert_contains '<string>underground.firewall</string>' "$text" 'the daemon label is underground.firewall'
  assert_contains '<string>root</string>' "$text" 'the daemon runs as root'
  assert_contains '<string>/opt/underground/pf-load</string>' "$text" 'the daemon runs the installed loader'
  assert_contains '<string>--root</string>' "$text" 'the daemon passes --root'
  assert_contains '<string>/opt/underground</string>' "$text" 'the daemon root is the account folder'
  assert_contains '<key>RunAtLoad</key>' "$text" 'the loader runs at startup'
  assert_contains '<integer>30</integer>' "$text" 'the loader checks every 30 seconds'
  assert_contains '<string>/var/log/underground.firewall.log</string>' "$text" 'the daemon log is fixed'
  assert_contains '<string>/usr/bin:/bin:/usr/sbin:/sbin</string>' "$text" 'the daemon PATH is fixed'
  rec=$(<"$CA_FS/opt/underground/record")
  awk -v k=pfloader '$1 == k { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail 'the record names pfloader once'
  awk -v k=pfdaemon '$1 == k { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail 'the record names pfdaemon once'
  assert_contains 'pfloader /opt/underground/pf-load' "$rec" 'the record names the protected loader'
  assert_contains 'pfdaemon /Library/LaunchDaemons/underground.firewall.plist' "$rec" 'the record names the boot daemon'
  if grep -Eq 'bootstrap|bootout|enable.*underground\.firewall' "$CA_ST/launchctl.log"; then fail 'account install does not activate the firewall daemon live'; fi
  while IFS= read -r line; do
    case $line in
      *-E*|*-F*|*-d*) fail "install uses no pfctl enable or flush flag: $line" ;;
    esac
  done <"$CA_ST/pfctl.log"
  local before_anchor
  before_anchor=$(cfw_anchor_rules)
  ca_root install
  assert_eq 0 "$CA_RC" "second install succeeds ($(<"$CA_ERR"))"
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'second install leaves the loader anchor rules unchanged'
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove ends PASS'
  ca_assert_gone
  [[ ! -e $loader && ! -e $plist ]] || fail 'remove deletes the loader and daemon plist'
  ca_fixture
  ca_load_config
  printf '<plist/>\n' >"$CA_FS/Library/LaunchDaemons/underground.firewall.plist" || fail 'cannot write the conflicting firewall plist'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing firewall plist without a record is refused'
  assert_contains 'underground.firewall.plist already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the plist refusal names the record'
}

t_51_12() {
  cfw_baseline
  local expected live before_line line
  expected=$(cfw_anchor_rules)
  live=$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["anchors"]["com.apple/underground"].join("\n")' "$CA_ST/pf.json")
  cfw_run_loader
  assert_eq 0 "$CFW_RC" "the loader accepts exact rules ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "a healthy loader run is quiet: $(<"$CFW_ERR")"
  before_line=$(wc -l <"$CA_ST/pfctl.log")
  cfw_run_loader
  assert_eq 0 "$CFW_RC" 'a second healthy loader run succeeds'
  if tail -n +"$((before_line + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'a healthy loader verifies without reloading'; fi
  cfw_change_pf drop_anchor
  before_line=$(wc -l <"$CA_ST/pfctl.log")
  cfw_run_loader
  assert_eq 0 "$CFW_RC" "the loader restores a missing anchor ($(<"$CFW_ERR"))"
  assert_eq "$expected" "$(cfw_anchor_rules)" 'the loader restores the exact anchor rules'
  tail -n +"$((before_line + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a com.apple/opt-underground -f' || fail 'the loader loads the protected anchor file'
  cfw_change_pf drop_rule
  cfw_run_loader
  assert_eq 0 "$CFW_RC" "the loader restores a missing rule ($(<"$CFW_ERR"))"
  assert_eq "$expected" "$(cfw_anchor_rules)" 'a changed anchor is restored'
  : >"$CA_ST/pf_off"
  before_line=$(wc -l <"$CA_ST/pfctl.log")
  cfw_run_loader
  cfw_assert_loader_fault 'pf is disabled' 'a disabled pf at startup'
  assert_eq "$expected" "$(cfw_anchor_rules)" 'a disabled pf leaves the anchor rules unchanged'
  if tail -n +"$((before_line + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'a disabled pf is not loaded'; fi
  /bin/rm -f "$CA_ST/pf_off"
  cfw_change_pf drop_anchor
  : >"$CA_ST/pf_load_fail"
  cfw_run_loader
  cfw_assert_loader_fault 'pfctl cannot load' 'a failed anchor load'
  assert_eq '' "$(cfw_anchor_rules)" 'a failed load leaves the anchor missing'
  /bin/rm -f "$CA_ST/pf_load_fail"
  : >"$CA_ST/pf_verify_fail"
  cfw_run_loader
  cfw_assert_loader_fault 'firewall rules differ' 'a rule mismatch after loading'
  /bin/rm -f "$CA_ST/pf_verify_fail"
  cfw_change_pf drop_anchor
  : >"$CA_ST/pf_rules_read_fail"
  : >"$CA_ST/pf_list_fail"
  cfw_run_loader
  cfw_assert_loader_fault 'rule state unreadable' 'an unreadable anchor rule table'
  /bin/rm -f "$CA_ST/pf_rules_read_fail" "$CA_ST/pf_list_fail"
  while IFS= read -r line; do
    case $line in
      *-E*|*-F*|*-d*) fail "the loader must not use an enable or flush flag: $line" ;;
    esac
  done <"$CA_ST/pfctl.log"
  assert_eq "$live" "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["anchors"]["com.apple/underground"].join("\n")' "$CA_ST/pf.json")" 'the loader leaves the live anchor unchanged'
}

t_51_13() {
  csetup_fixture
  csetup_install_account
  ca_load_config
  local plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist loader=$CA_FS/opt/underground/pf-load before_record before_tree before_pf before_launch before_anchor before_line
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the baseline startup check accepts the protected loader ($(<"$CFW_ERR"))"
  if grep -Eq 'bootstrap|bootout|enable.*underground\.firewall' "$CA_ST/launchctl.log"; then fail 'account install activates no firewall daemon live'; fi
  before_anchor=$(cfw_anchor_rules)
  before_line=$(wc -l <"$CA_ST/pfctl.log")
  /usr/bin/ruby -e 'p=ARGV[0]; t=File.read(p); t.sub!("<integer>30</integer>", "<integer>60</integer>") or abort; File.write(p, t)' "$plist" || fail 'cannot change the loader interval'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a changed loader interval is refused at startup'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'the interval refusal names lost policy'
  assert_contains 'restore loader then retest' "$(<"$CFW_ERR")" 'the interval refusal says to restore the loader'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'the interval refusal leaves the anchor rules unchanged'
  if tail -n +"$((before_line + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the interval refusal does not reload the anchor'; fi
  ca_root install
  assert_eq 0 "$CA_RC" "repairing the loader succeeds ($(<"$CA_ERR"))"
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the repaired loader interval is accepted'
  /bin/rm -f "$loader"
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a missing loader is refused at startup'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'the missing loader names lost policy'
  assert_contains 'restore loader then retest' "$(<"$CFW_ERR")" 'the missing loader says to restore it'
  ca_root install
  assert_eq 0 "$CA_RC" "repairing the missing loader succeeds ($(<"$CA_ERR"))"
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the restored loader is accepted'
  csetup_stage_sync
  /bin/rm -f "$plist"
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'source install with the loader missing exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the loader refusal ends with FAIL preflight'
  assert_contains 'policy lost after restart' "$(<"$CA_ERR")" 'the source refusal names lost policy'
  assert_contains 'restore loader then retest' "$(<"$CA_ERR")" 'the source refusal says to restore the loader'
  cfw_assert_no_sync_side_effects 'the missing loader refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
}
