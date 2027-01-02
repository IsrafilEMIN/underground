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

cfw_old_account() {
  csetup_fixture
  csetup_install_account
  local record=$CA_FS/opt/underground/record
  chmod 644 "$record" || fail 'cannot make the old record writable'
  /usr/bin/ruby -e 'p=ARGV[0]; lines=File.readlines(p).reject { |l| l.start_with?("pfloader ", "pfdaemon ") }; File.write(p, lines.join)' "$record" || fail 'cannot strip the loader record lines'
  chmod 444 "$record" || fail 'cannot restore the old record mode'
  /bin/rm -f "$CA_FS/opt/underground/pf-load" "$CA_FS/Library/LaunchDaemons/underground.firewall.plist" || fail 'cannot remove the old loader files'
  /bin/rm -f "$CA_ST/firewall_loaded" "$CA_ST/firewall_runs" "$CA_ST/firewall_exit" || fail 'cannot mark the old firewall daemon unloaded'
  ca_load_config
}

cfw_assert_repair_refusal() {
  local code=$1 needle=$2 what=$3
  assert_eq "$code" "$CA_RC" "$what exits $code"
  assert_eq 'FAIL repair' "$(tail -n 1 "$CA_OUT")" "$what ends with FAIL repair"
  assert_contains "$needle" "$(<"$CA_ERR")" "$what names $needle"
}

cfw_repair_state() {
  local what=$1 before_record=$2 before_tree=$3 before_pf=$4 before_launch=$5
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" "$what leaves the record unchanged"
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" "$what leaves the installation folder unchanged"
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" "$what leaves the pf rules unchanged"
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail "$what does not touch launchd"; fi
}

cfw_assert_preserved_record() {
  local record=$1 line text
  shift
  [[ -f $record && ! -L $record ]] || fail 'the preserved record is a plain file'
  assert_eq 444 "$(ug_mode_of "$record")" 'the preserved record is mode 444'
  text=$(<"$record")
  for line in "$@"; do
    grep -qxF -- "$line" <<<"$text" || fail "the preserved record lacks: $line"
  done
  ( ug_record_load ) || fail 'the preserved record does not load'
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
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail "$what does not touch launchd"; fi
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
  assert_contains 'bootstrapped and kickstarted in the system domain' "$plan" 'the plan says the daemon is bootstrapped and kickstarted'
  assert_contains 'load pf anchor com.apple/opt-underground and keep it restored' "$plan" 'the plan says the anchor is kept restored'
  [[ ! -e $CA_FS/opt/underground/pf-load && ! -e $CA_FS/Library/LaunchDaemons/underground.firewall.plist ]] || fail 'the plan creates no loader files'
  cfw_baseline
  local loader=$CA_FS/opt/underground/pf-load plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist rec text line log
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
  log=$(<"$CA_ST/launchctl.log")
  if grep -q '^enable system/underground.firewall$' "$CA_ST/launchctl.log"; then fail 'account install does not auto-enable the firewall daemon'; fi
  assert_contains 'print-disabled system' "$log" 'account install checks launchd enablement'
  assert_contains "bootstrap system $plist" "$log" 'account install bootstraps the firewall daemon'
  assert_contains 'kickstart -k system/underground.firewall' "$log" 'account install kickstarts the firewall daemon'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'account install leaves the firewall daemon loaded'
  assert_eq 2 "$(cat "$CA_ST/firewall_runs" 2>/dev/null || printf 0)" 'account install runs the daemon once after bootstrap'
  assert_eq 0 "$(cat "$CA_ST/firewall_exit" 2>/dev/null || printf 0)" 'account install sees a clean daemon exit'
  if grep -Eq 'underground\.(tools|sources)' "$CA_ST/launchctl.log"; then fail 'account install touches no tools daemon or sync agent'; fi
  while IFS= read -r line; do
    case $line in
      *-E*|*-F*|*-d*) fail "install uses no pfctl enable or flush flag: $line" ;;
    esac
  done <"$CA_ST/pfctl.log"
  local before_anchor bootstraps kickstarts before_remove_log
  before_anchor=$(cfw_anchor_rules)
  bootstraps=$(grep -c "bootstrap system $plist" "$CA_ST/launchctl.log")
  kickstarts=$(grep -c 'kickstart -k system/underground.firewall' "$CA_ST/launchctl.log")
  ca_root install
  assert_eq 0 "$CA_RC" "second install succeeds ($(<"$CA_ERR"))"
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'second install leaves the loader anchor rules unchanged'
  assert_eq "$bootstraps" "$(grep -c "bootstrap system $plist" "$CA_ST/launchctl.log")" 'second install does not bootstrap the loaded daemon again'
  assert_eq "$((kickstarts + 1))" "$(grep -c 'kickstart -k system/underground.firewall' "$CA_ST/launchctl.log")" 'second install kickstarts the loaded daemon again'
  assert_eq 3 "$(cat "$CA_ST/firewall_runs" 2>/dev/null || printf 0)" 'second install increments the daemon run count'
  before_remove_log=$(wc -l <"$CA_ST/launchctl.log")
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove ends PASS'
  tail -n +"$((before_remove_log + 1))" "$CA_ST/launchctl.log" | grep -qx 'bootout system/underground.firewall' || fail 'remove boots the firewall daemon out'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'remove unloads the firewall daemon'
  [[ ! -e $loader && ! -e $plist ]] || fail 'remove deletes the loader and daemon plist'
  assert_eq '' "$(cfw_anchor_rules)" 'remove clears the anchor rules'
  ca_assert_gone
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

t_51_14() {
  csetup_fixture
  csetup_install_account
  local rc=0 out=$CA_T/cli-repair.out err=$CA_T/cli-repair.err
  ca_cli --config "$CA_CONFIG" --repair-firewall-loader --check >"$out" 2>"$err" || rc=$?
  assert_eq 64 "$rc" 'repair combined with another action exits usage'
  rc=0
  ca_cli --config "$CA_CONFIG" --repair-firewall-loader --repair-firewall-loader >"$out" 2>"$err" || rc=$?
  assert_eq 64 "$rc" 'a repeated repair flag exits usage'
  local sbin=$CA_T/sudo-bin tree=$CA_T/repair-cli
  mkdir -p "$sbin" "$tree" || fail 'cannot make the repair CLI fixture'
  cat >"$sbin/sudo" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$CA_STATE/sudo.args"
cat >"$CA_STATE/stdin.tar"
printf 'PASS\n'
exit 0
SH
  chmod +x "$sbin/sudo" || fail 'cannot make the sudo stand-in executable'
  ca_cli_copy "$tree/core" "$sbin:$CA_B"
  rc=0
  PATH="$sbin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$tree/core/bin/ug-setup" --config "$CA_CONFIG" --repair-firewall-loader >"$out" 2>"$err" || rc=$?
  assert_eq 0 "$rc" "repair reaches the root part through sudo ($(<"$err"))"
  assert_contains 'PASS' "$(<"$out")" 'the repair CLI prints the root result'
  grep -qx 'repair-firewall-loader' "$CA_ST/sudo.args" || fail 'the root part gets repair-firewall-loader'
  rc=0
  ca_cli --config "$CS_SYNC" --repair-firewall-loader >"$out" 2>"$err" || rc=$?
  assert_eq 2 "$rc" 'repair with a source config is refused'
  assert_contains 'account-only config without source' "$(<"$err")" 'the source config refusal says repair is account-only'
  csetup_stage_sync
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 2 'account-only config without source' 'repair with a source root config'
  ca_fixture
  ca_load_config
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 2 'account is not installed' 'repair without an installed account'
  csetup_fixture
  csetup_install_account
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB other@example\n' >"$CA_KEY" || fail 'cannot change the configured key'
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB other@example\n' >"$CA_ROOT/keys" || fail 'cannot change the staged key'
  ca_load_config
  local before_record before_tree before_pf before_launch
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'does not match the installed account or config' 'repair with changed login keys'
  cfw_repair_state 'the changed-key refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
}

t_51_15() {
  local loader plist keys before_record before_tree before_pf before_launch
  cfw_old_account
  loader=$CA_FS/opt/underground/pf-load
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  keys=$CA_FS/opt/underground/authorized_keys/$CA_NAME
  : >"$CA_ST/firewall_loaded" || fail 'cannot mark the firewall daemon loaded'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'LaunchDaemon underground.firewall is loaded' 'repair with a loaded firewall daemon'
  cfw_repair_state 'the loaded-daemon refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  cfw_old_account
  loader=$CA_FS/opt/underground/pf-load
  printf 'changed\n' >"$loader" || fail 'cannot write the undeclared loader'
  chmod 555 "$loader" || fail 'cannot set the undeclared loader mode'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'already exists and the record does not name it' 'repair with an undeclared loader file'
  assert_eq 'changed' "$(<"$loader")" 'the undeclared loader is not overwritten'
  cfw_repair_state 'the undeclared loader refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  cfw_old_account
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  printf '<plist/>\n' >"$plist" || fail 'cannot write the undeclared plist'
  chmod 644 "$plist" || fail 'cannot set the undeclared plist mode'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'already exists and the record does not name it' 'repair with an undeclared daemon plist'
  assert_eq '<plist/>' "$(<"$plist")" 'the undeclared plist is not overwritten'
  cfw_repair_state 'the undeclared plist refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  csetup_fixture
  csetup_install_account
  loader=$CA_FS/opt/underground/pf-load
  chmod 755 "$loader" || fail 'cannot make the loader writable for tampering'
  printf 'tampered\n' >"$loader" || fail 'cannot tamper with the loader'
  chmod 555 "$loader" || fail 'cannot restore the loader mode'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'exists but does not match the recorded firewall loader' 'repair with a changed loader'
  assert_eq 'tampered' "$(<"$loader")" 'a changed loader is not overwritten'
  cfw_repair_state 'the changed loader refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  csetup_fixture
  csetup_install_account
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  printf '<plist/>\n' >"$plist" || fail 'cannot tamper with the daemon plist'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'exists but does not match the recorded firewall loader' 'repair with a changed daemon plist'
  assert_eq '<plist/>' "$(<"$plist")" 'a changed daemon plist is not overwritten'
  cfw_repair_state 'the changed plist refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  cfw_old_account
  keys=$CA_FS/opt/underground/authorized_keys/$CA_NAME
  chmod 644 "$keys" || fail 'cannot make the keys file writable for tampering'
  printf 'bad\n' >"$keys" || fail 'cannot tamper with the keys file'
  chmod 444 "$keys" || fail 'cannot restore the keys file mode'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'does not match the installed account or config' 'repair with a changed keys file'
  cfw_repair_state 'the changed keys file refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  cfw_old_account
  : >"$CA_ST/pf_off" || fail 'cannot disable the pf stand-in'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  cfw_assert_repair_refusal 77 'pf is disabled' 'repair with pf disabled'
  cfw_repair_state 'the disabled pf refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
}

t_51_16() {
  local loader plist record
  local before_record before_pf before_launch expected keys_sum pfconf_sum ssh_sum dscl_sum after_repair
  cfw_old_account
  loader=$CA_FS/opt/underground/pf-load
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  record=$CA_FS/opt/underground/record
  before_record=$(<"$record")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  keys_sum=$(ug_hash_file "$CA_FS/opt/underground/authorized_keys/$CA_NAME")
  pfconf_sum=$(ug_hash_file "$CA_FS/opt/underground/pf.conf")
  ssh_sum=$(ug_hash_file "$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")
  dscl_sum=$(ug_hash_file "$CA_ST/dscl.json")
  ca_root repair-firewall-loader
  assert_eq 0 "$CA_RC" "old account repair succeeds ($(<"$CA_ERR"))"
  assert_eq 'PASS' "$(tail -n 1 "$CA_OUT")" 'the repair ends PASS'
  assert_contains 'repaired firewall loader: pfloader pfdaemon' "$(<"$CA_OUT")" 'the repair names both installed items'
  expected=$(printf '%s\npfloader /opt/underground/pf-load\npfdaemon /Library/LaunchDaemons/underground.firewall.plist' "$before_record")
  assert_eq "$expected" "$(<"$record")" 'repair appends only the two missing record lines'
  assert_eq 444 "$(ug_mode_of "$record")" 'the repaired record is mode 444'
  assert_eq 555 "$(ug_mode_of "$loader")" 'the repaired loader is mode 555'
  assert_eq 644 "$(ug_mode_of "$plist")" 'the repaired daemon plist is mode 644'
  ug_firewall_loader_check || fail 'the repaired loader matches the protected template'
  ug_firewall_daemon_check || fail 'the repaired daemon matches the protected template'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'repair leaves pf rules unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail 'repair does not touch launchd'; fi
  assert_eq "$keys_sum" "$(ug_hash_file "$CA_FS/opt/underground/authorized_keys/$CA_NAME")" 'repair leaves keys unchanged'
  assert_eq "$pfconf_sum" "$(ug_hash_file "$CA_FS/opt/underground/pf.conf")" 'repair leaves pf.conf unchanged'
  assert_eq "$ssh_sum" "$(ug_hash_file "$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")" 'repair leaves ssh file unchanged'
  assert_eq "$dscl_sum" "$(ug_hash_file "$CA_ST/dscl.json")" 'repair leaves accounts and groups unchanged'
  [[ ! -e $CA_FS/opt/underground/bin && ! -e $CA_FS/opt/underground/owner && ! -e $CA_FS/opt/underground/config ]] || fail 'repair creates no sync or tools folders'
  after_repair=$(tree_digest "$CA_FS/opt/underground")
  ca_root repair-firewall-loader
  assert_eq 0 "$CA_RC" "a second repair succeeds ($(<"$CA_ERR"))"
  assert_eq 'PASS' "$(tail -n 1 "$CA_OUT")" 'the intact repair ends PASS'
  assert_contains 'firewall loader is intact' "$(<"$CA_OUT")" 'the intact repair says nothing was changed'
  assert_eq "$after_repair" "$(tree_digest "$CA_FS/opt/underground")" 'the intact repair changes nothing'
  csetup_fixture
  ca_load_config
  csetup_install_account
  local loader2=$CA_FS/opt/underground/pf-load plist2=$CA_FS/Library/LaunchDaemons/underground.firewall.plist record2=$CA_FS/opt/underground/record
  local before_record2 loader2_sum
  chmod 644 "$record2" || fail 'cannot make the partial record writable'
  /usr/bin/ruby -e 'p=ARGV[0]; lines=File.readlines(p).reject { |l| l.start_with?("pfdaemon ") }; File.write(p, lines.join)' "$record2" || fail 'cannot strip only the daemon record line'
  chmod 444 "$record2" || fail 'cannot restore the partial record mode'
  /bin/rm -f "$plist2" || fail 'cannot remove only the daemon plist'
  /bin/rm -f "$CA_ST/firewall_loaded" "$CA_ST/firewall_runs" "$CA_ST/firewall_exit" || fail 'cannot mark the partial firewall daemon unloaded'
  loader2_sum=$(ug_hash_file "$loader2")
  before_record2=$(<"$record2")
  ca_root repair-firewall-loader
  assert_eq 0 "$CA_RC" "partial repair succeeds ($(<"$CA_ERR"))"
  assert_contains 'repaired firewall loader: pfdaemon' "$(<"$CA_OUT")" 'the partial repair installs only the missing daemon'
  assert_eq "$(printf '%s\npfdaemon /Library/LaunchDaemons/underground.firewall.plist' "$before_record2")" "$(<"$record2")" 'the partial repair appends only the missing daemon record line'
  assert_eq "$loader2_sum" "$(ug_hash_file "$loader2")" 'the partial repair leaves the existing loader unchanged'
  [[ -f $plist2 && ! -L $plist2 ]] || fail 'the partial repair installs the missing daemon plist'
  ug_firewall_daemon_check || fail 'the partially repaired daemon matches the protected template'
  csetup_fixture
  ca_load_config
  csetup_install_account
  local record3=$CA_FS/opt/underground/record before_record3
  before_record3=$(<"$record3")
  /bin/rm -f "$CA_FS/opt/underground/pf-load" "$CA_FS/Library/LaunchDaemons/underground.firewall.plist" || fail 'cannot remove the recorded loader files'
  /bin/rm -f "$CA_ST/firewall_loaded" "$CA_ST/firewall_runs" "$CA_ST/firewall_exit" || fail 'cannot mark the missing firewall daemon unloaded'
  ca_root repair-firewall-loader
  assert_eq 0 "$CA_RC" "repair of missing files with record lines succeeds ($(<"$CA_ERR"))"
  assert_eq "$before_record3" "$(<"$record3")" 'repair of missing files keeps the record unchanged'
  ug_firewall_loader_check || fail 'the repaired loader matches the protected template'
  ug_firewall_daemon_check || fail 'the repaired daemon matches the protected template'
}
t_51_13() {
  csetup_fixture
  csetup_install_account
  ca_load_config
  local plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist loader=$CA_FS/opt/underground/pf-load before_record before_tree before_pf before_launch before_anchor before_line log
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the baseline startup check accepts the protected loader ($(<"$CFW_ERR"))"
  log=$(<"$CA_ST/launchctl.log")
  assert_contains "bootstrap system $plist" "$log" 'account install bootstraps the firewall daemon'
  assert_contains 'kickstart -k system/underground.firewall' "$log" 'account install kickstarts the firewall daemon'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'account install leaves the firewall daemon loaded'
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

t_51_17() {
  ca_fixture
  ca_load_config
  ca_root install
  assert_eq 0 "$CA_RC" "account install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'account install ends PASS'
  local plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist loader=$CA_FS/opt/underground/pf-load log
  log=$(<"$CA_ST/launchctl.log")
  if grep -q '^enable system/underground.firewall$' "$CA_ST/launchctl.log"; then fail 'account install does not auto-enable the firewall daemon'; fi
  assert_contains 'print-disabled system' "$log" 'account install checks launchd enablement'
  assert_contains "bootstrap system $plist" "$log" 'account install bootstraps the firewall daemon'
  assert_contains 'kickstart -k system/underground.firewall' "$log" 'account install kickstarts the firewall daemon'
  assert_contains 'print system/underground.firewall' "$log" 'account install prints the firewall daemon job'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'account install leaves the firewall daemon loaded'
  assert_eq 2 "$(cat "$CA_ST/firewall_runs" 2>/dev/null || printf 0)" 'account install runs the daemon once after bootstrap'
  assert_eq 0 "$(cat "$CA_ST/firewall_exit" 2>/dev/null || printf 0)" 'account install sees a clean daemon exit'
  if grep -Eq 'underground\.(tools|sources)' "$CA_ST/launchctl.log"; then fail 'account install touches no tools daemon or sync agent'; fi
  local before_anchor bootstraps before_remove_log
  before_anchor=$(cfw_anchor_rules)
  bootstraps=$(grep -c "bootstrap system $plist" "$CA_ST/launchctl.log")
  ca_root install
  assert_eq 0 "$CA_RC" "second install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'second install ends PASS'
  assert_eq "$bootstraps" "$(grep -c "bootstrap system $plist" "$CA_ST/launchctl.log")" 'second install does not bootstrap the loaded daemon again'
  assert_eq 2 "$(grep -c 'kickstart -k system/underground.firewall' "$CA_ST/launchctl.log")" 'second install kickstarts the loaded daemon again'
  assert_eq 3 "$(cat "$CA_ST/firewall_runs" 2>/dev/null || printf 0)" 'second install increments the daemon run count'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'second install leaves the anchor rules unchanged'
  before_remove_log=$(wc -l <"$CA_ST/launchctl.log")
  ca_root remove
  assert_eq 0 "$CA_RC" "remove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove ends PASS'
  tail -n +"$((before_remove_log + 1))" "$CA_ST/launchctl.log" | grep -qx 'bootout system/underground.firewall' || fail 'remove boots the firewall daemon out'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'remove unloads the firewall daemon'
  [[ ! -e $plist && ! -e $loader ]] || fail 'remove deletes the firewall plist and loader'
  assert_eq '' "$(cfw_anchor_rules)" 'remove clears the anchor rules'
  ca_assert_gone
}

t_51_18() {
  ca_fixture
  ca_load_config
  ug_os=Linux
  ca_root install
  assert_eq 77 "$CA_RC" 'install on Linux exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the Linux refusal ends with FAIL preflight'
  assert_contains 'unsupported' "$(<"$CA_ERR")" 'the Linux refusal says launchctl is unsupported'
  ca_assert_gone
  if grep -Eq 'enable|bootstrap|kickstart|bootout' "$CA_ST/launchctl.log"; then fail 'the Linux refusal touches no firewall daemon'; fi
  ca_fixture
  ca_load_config
  : >"$CA_ST/launchctl_unsupported" || fail 'cannot mark launchctl unsupported'
  ca_root install
  assert_eq 77 "$CA_RC" 'an unsupported bootstrap exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the unsupported bootstrap ends with FAIL firewall-loader'
  assert_contains 'unsupported' "$(<"$CA_ERR")" 'the unsupported bootstrap is named'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the unsupported bootstrap takes its work back'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the unsupported bootstrap leaves no daemon loaded'
  ca_assert_gone
  ca_fixture
  ca_load_config
  : >"$CA_ST/firewall_bootstrap_fail" || fail 'cannot mark the firewall bootstrap failure'
  ca_root install
  assert_eq 77 "$CA_RC" 'a failed firewall bootstrap exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the failed firewall bootstrap ends with FAIL firewall-loader'
  assert_contains 'launchctl bootstrap of underground.firewall failed' "$(<"$CA_ERR")" 'the failed firewall bootstrap is named'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed firewall bootstrap takes its work back'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the failed firewall bootstrap leaves no daemon loaded'
  ca_assert_gone
  ca_fixture
  ca_load_config
  : >"$CA_ST/firewall_kickstart_fail" || fail 'cannot mark the firewall kickstart failure'
  ca_root install
  assert_eq 77 "$CA_RC" 'a failed firewall kickstart exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the failed firewall kickstart ends with FAIL firewall-loader'
  assert_contains 'launchctl kickstart of underground.firewall failed' "$(<"$CA_ERR")" 'the failed firewall kickstart is named'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed firewall kickstart takes its work back'
  grep -qx 'bootout system/underground.firewall' "$CA_ST/launchctl.log" || fail 'the failed kickstart boots the loaded daemon out'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the failed kickstart leaves no daemon loaded'
  ca_assert_gone
  ca_fixture
  ca_load_config
  printf '77' >"$CA_ST/firewall_run_exit" || fail 'cannot mark the firewall run exit'
  ca_root install
  assert_eq 77 "$CA_RC" 'a firewall daemon run that exits 77 exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the failing firewall run ends with FAIL firewall-loader'
  assert_contains 'exited 77' "$(<"$CA_ERR")" 'the failing firewall run names exit 77'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failing firewall run takes its work back'
  grep -qx 'bootout system/underground.firewall' "$CA_ST/launchctl.log" || fail 'the failing run boots the loaded daemon out'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the failing run leaves no daemon loaded'
  ca_assert_gone
}

t_51_19() {
  csetup_fixture
  ca_load_config
  ca_root install
  assert_eq 0 "$CA_RC" "baseline account install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'baseline account install ends PASS'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'baseline account install leaves the firewall daemon loaded'
  local before_record before_tree before_pf before_launch before_anchor rc=0 err=$CA_T/activate.err
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  before_anchor=$(cfw_anchor_rules)
  : >"$CA_ST/firewall_loaded_mismatch" || fail 'cannot mark the firewall daemon mismatched'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a loaded mismatched firewall daemon is refused by the plan'
  assert_contains 'loaded but does not match' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the loaded mismatch is named by the plan'
  ca_root install
  assert_eq 77 "$CA_RC" 'install with a loaded mismatched firewall daemon exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the loaded mismatch refusal ends with FAIL preflight'
  assert_contains 'loaded but does not match' "$(<"$CA_ERR")" 'the loaded mismatch is named by install'
  cfw_repair_state 'the loaded mismatch preflight refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'the loaded mismatch refusal leaves the anchor rules unchanged'
  ( ug_firewall_activate ) >/dev/null 2>"$err" || rc=$?
  assert_eq 77 "$rc" 'direct activation with a loaded mismatch exits unsafe'
  assert_contains 'loaded but does not match' "$(<"$err")" 'direct activation names the loaded mismatch'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'start check with a loaded mismatch exits unsafe'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'start check with a loaded mismatch names lost policy'
  ca_root remove
  assert_eq 77 "$CA_RC" 'remove with a loaded mismatched firewall daemon exits unsafe'
  assert_eq 'FAIL remove' "$(tail -n 1 "$CA_OUT")" 'the loaded mismatch remove refusal ends with FAIL remove'
  assert_contains 'loaded but does not match' "$(<"$CA_ERR")" 'the loaded mismatch remove refusal names the mismatch'
  cfw_repair_state 'the loaded mismatch remove refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  ca_root repair-firewall-loader
  assert_eq 77 "$CA_RC" 'repair with a loaded mismatched firewall daemon exits unsafe'
  assert_eq 'FAIL repair' "$(tail -n 1 "$CA_OUT")" 'the loaded daemon repair refusal ends with FAIL repair'
  assert_contains 'LaunchDaemon underground.firewall is loaded' "$(<"$CA_ERR")" 'the loaded daemon repair refusal names the loaded daemon'
  cfw_repair_state 'the loaded daemon repair refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  /bin/rm -f "$CA_ST/firewall_loaded_mismatch" || fail 'cannot clear the firewall mismatch marker'
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the matching loaded daemon is accepted again ($(<"$CFW_ERR"))"
  /bin/rm -f "$CA_ST/firewall_loaded" || fail 'cannot unload the firewall daemon fixture'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'start check with an unloaded firewall daemon exits unsafe'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'start check with an unloaded daemon names lost policy'
  local before_repair_launch
  before_repair_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root repair-firewall-loader
  assert_eq 0 "$CA_RC" "repair of an intact unloaded account succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the intact unloaded repair ends PASS'
  if tail -n +"$((before_repair_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail 'repair of an intact unloaded account does not activate launchd'; fi
  ca_root install
  assert_eq 0 "$CA_RC" "installing again after the unloaded repair succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the install after repair ends PASS'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'the install after repair activates the firewall daemon'
  assert_eq "$before_anchor" "$(cfw_anchor_rules)" 'the install after repair leaves the anchor rules unchanged'
}

cfw_prod_fixture() {
  ca_fixture
  ca_load_config
  mkdir -p "$CA_FS/opt/underground" || fail 'cannot make the production fixture folder'
  chmod 755 "$CA_FS/opt/underground" || fail 'cannot set the production fixture mode'
}

cfw_prod_rules_expected() {
  cat <<'EOF'
pass in quick on lo0 all
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 22
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8377
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8377
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 8443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8443
block return in quick proto tcp from any to any port 22
block return in quick proto udp from any to any port 8377
block return in quick proto tcp from any to any port 443
block return in quick proto tcp from any to any port 8443
block return in quick all
EOF
}

cfw_pf_put() {
  local anchor=$1 rules=$2
  /usr/bin/ruby -rjson -e '
    path, anchor, rules = ARGV
    db = JSON.parse(File.read(path))
    db["anchors"] ||= {}
    db["anchors"][anchor] = rules.split("\n")
    File.write(path, JSON.generate(db))
  ' "$CA_ST/pf.json" "$anchor" "$rules" || fail "cannot seed anchor $anchor"
}

cfw_pf_drop() {
  local anchor=$1
  /usr/bin/ruby -rjson -e '
    path, anchor = ARGV
    db = JSON.parse(File.read(path))
    (db["anchors"] || {}).delete(anchor)
    File.write(path, JSON.generate(db))
  ' "$CA_ST/pf.json" "$anchor" || fail "cannot drop anchor $anchor"
}

cfw_prod_entry_fixture() {
  ca_fixture
  ca_load_config
  cfw_pf_drop com.apple/underground
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the production entry fixture has no live anchor'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the production entry fixture has no test anchor'
}

cfw_pf_only_prod() {
  local rules=$1
  /usr/bin/ruby -rjson -e '
    path, rules = ARGV
    db = JSON.parse(File.read(path))
    db["anchors"] = {"com.apple/opt-underground-prod" => rules.split("\n")}
    File.write(path, JSON.generate(db))
  ' "$CA_ST/pf.json" "$rules" || fail 'cannot seed the production-only pf state'
}

cfw_named_anchor_rules() {
  local anchor=$1
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    r = (d["anchors"] || {})[ARGV[1]]
    arr = r.is_a?(Array) ? r : []
    puts arr.join("\n") unless arr.empty?
  ' "$CA_ST/pf.json" "$anchor"
}

cfw_prod_loader_run() {
  CFW_RC=0
  CFW_OUT=$CA_T/prod-loader.out
  CFW_ERR=$CA_T/prod-loader.err
  "$CA_FS/opt/underground/pf-load-production" --root "$CA_FS/opt/underground" >"$CFW_OUT" 2>"$CFW_ERR" || CFW_RC=$?
}

cfw_assert_prod_fault() {
  local needle=$1 what=$2
  assert_eq 77 "$CFW_RC" "$what exits 77"
  assert_contains "$needle" "$(<"$CFW_ERR")" "$what names $needle"
  assert_contains 'exposure blocked' "$(<"$CFW_ERR")" "$what blocks exposure"
}

cfw_probe_run() {
  CFW_RC=0
  CFW_OUT=$CA_T/probe.out
  CFW_ERR=$CA_T/probe.err
  ug_firewall_prod_probe >"$CFW_OUT" 2>"$CFW_ERR" || CFW_RC=$?
}

cfw_evidence_run() {
  local file=$1
  CFW_RC=0
  CFW_OUT=$CA_T/evidence.out
  CFW_ERR=$CA_T/evidence.err
  ug_firewall_prod_evidence_check "$file" >"$CFW_OUT" 2>"$CFW_ERR" || CFW_RC=$?
}

cfw_assert_evidence() {
  local code=$1 needle=$2 file=$3 what=$4
  cfw_evidence_run "$file"
  assert_eq "$code" "$CFW_RC" "$what exits $code"
  if [[ -n $needle ]]; then
    assert_contains "$needle" "$(<"$CFW_ERR")" "$what names $needle"
  elif [[ $code == 0 ]]; then
    [[ ! -s $CFW_ERR ]] || fail "$what writes a message to stderr: $(<"$CFW_ERR")"
  else
    [[ -s $CFW_ERR ]] || fail "$what returned no diagnostic"
  fi
  if [[ $code == 0 ]]; then
    assert_eq 'production firewall evidence accepted; nothing was changed' "$(<"$CFW_OUT")" "$what prints the acceptance line"
  else
    [[ ! -s $CFW_OUT ]] || fail "$what prints no success line"
  fi
}

cfw_lsof_stub() {
  cat >"$CA_B/lsof" <<'SH'
#!/bin/sh
st=$CA_STATE
printf '%s\n' "$*" >>"$st/lsof.log"
kind=tcp4
case " $* " in
  *" 4TCP "*) kind=tcp4 ;;
  *" 6TCP "*) kind=tcp6 ;;
  *" 4UDP "*) kind=udp4 ;;
  *" 6UDP "*) kind=udp6 ;;
esac
if [ -e "$st/lsof_timeout_$kind" ] || [ -e "$st/lsof_timeout" ]; then exit 124; fi
if [ -e "$st/lsof_fail_$kind" ] || [ -e "$st/lsof_fail" ]; then exit 2; fi
if [ -e "$st/lsof_none_$kind" ] || [ -e "$st/lsof_none" ]; then exit 1; fi
if [ -f "$st/lsof.$kind" ]; then cat "$st/lsof.$kind"; exit 0; fi
exit 1
SH
  chmod +x "$CA_B/lsof" || fail 'cannot make the lsof stand-in executable'
}

cfw_lsof_good() {
  cat >"$CA_ST/lsof.tcp4" <<'EOF'
p101
cnode
PTCP
n*:22
p102
cnginx
PTCP
n*:443
p103
clocal
PTCP
n127.0.0.1:9999
EOF
  cat >"$CA_ST/lsof.tcp6" <<'EOF'
p104
cnode
PTCP
n*:22
p105
cnginx
PTCP
n*:443
EOF
  cat >"$CA_ST/lsof.udp4" <<'EOF'
p106
ctern
PUDP
n*:8377
EOF
  cat >"$CA_ST/lsof.udp6" <<'EOF'
p107
ctern
PUDP
n*:8377
EOF
}

cfw_evidence_valid() {
  local ipv6=${1:-available} fam addr_tail addr_loop addr_lan addr_net svc proto port
  printf 'firewall-report 1\n'
  printf 'anchor com.apple/opt-underground-prod\n'
  cfw_prod_rules_expected | sed 's/^/rule /'
  printf 'scan tcp4 ok\nscan tcp6 ok\nscan udp4 ok\nscan udp6 ok\n'
  cat <<'EOF'
listener tcp4 *:22 101 node
listener tcp4 *:443 102 nginx
listener tcp4 127.0.0.1:9999 103 local
listener tcp6 *:22 104 node
listener tcp6 *:443 105 nginx
listener udp4 *:8377 106 tern
listener udp6 *:8377 107 tern
EOF
  printf 'ipv6 %s\n' "$ipv6"
  printf 'service ssh tcp 22 running\n'
  printf 'service tern udp 8377 running\n'
  printf 'service https tcp 443 running\n'
  for fam in 4 6; do
    if [[ $fam == 6 && $ipv6 == unavailable ]]; then continue; fi
    if [[ $fam == 4 ]]; then
      addr_tail=100.64.0.1
      addr_loop=127.0.0.1
      addr_lan=192.168.1.5
      addr_net=203.0.113.5
    else
      addr_tail=fd7a:115c:a1e0::1
      addr_loop=::1
      addr_lan=fd00::5
      addr_net=2001:db8::5
    fi
    for svc in 'tcp 22' 'udp 8377' 'tcp 443'; do
      proto=${svc%% *}
      port=${svc#* }
      printf 'path tailnet %s %s %s %s allow\n' "$addr_tail" "$fam" "$proto" "$port"
      printf 'path loopback %s %s %s %s allow\n' "$addr_loop" "$fam" "$proto" "$port"
      printf 'path lan %s %s %s %s refused\n' "$addr_lan" "$fam" "$proto" "$port"
      printf 'path internet %s %s %s %s refused\n' "$addr_net" "$fam" "$proto" "$port"
    done
  done
  printf 'path loopback 127.0.0.1 4 tcp 9999 allow\n'
  printf 'path internet 203.0.113.5 4 tcp 9999 refused\n'
}

t_51_20() {
  cfw_prod_fixture
  local expected want_test test_rules conf loader rendered live_rules
  local before_log observed before_anchor rc=0
  local policy=$CA_T/policy.out policy_err=$CA_T/policy.err
  expected=$(cfw_prod_rules_expected)
  test_rules=$(ug_firewall_rules)
  assert_eq "$expected" "$(ug_firewall_prod_rules)" 'the production rules match the approved policy'
  /bin/bash "$UG_REPO_ROOT/core/bin/ug-firewall" policy >"$policy" 2>"$policy_err" || rc=$?
  assert_eq 0 "$rc" "the ug-firewall policy command succeeds ($(<"$policy_err"))"
  assert_eq "$expected" "$(<"$policy")" 'the ug-firewall policy command prints the production rules'
  rc=0
  /bin/bash "$UG_REPO_ROOT/core/bin/ug-firewall" >"$policy" 2>"$policy_err" || rc=$?
  assert_eq 64 "$rc" 'the ug-firewall CLI rejects an empty action'
  rc=0
  /bin/bash "$UG_REPO_ROOT/core/bin/ug-firewall" nonsense >"$policy" 2>"$policy_err" || rc=$?
  assert_eq 64 "$rc" 'the ug-firewall CLI rejects an unknown action'
  assert_eq 'com.apple/opt-underground-prod' "$ug_prod_anchor" 'the production anchor is its own anchor'
  assert_eq '22 443 8443' "$ug_prod_tcp_ports" 'the production TCP ports are SSH and the two Tailscale Serve HTTPS ports'
  assert_eq '8377' "$ug_prod_udp_ports" 'the production UDP port is Tern'
  assert_eq '22 8377 443 8443' "$ug_prod_ports" 'the production port list keeps the approved order'
  assert_eq 'tcp:22 udp:8377 tcp:443 tcp:8443' "$ug_prod_rule_services" 'the production services are SSH, Tern and HTTPS on 443 and 8443'
  assert_eq 'pf-production.conf' "$ug_prod_conf_name" 'the production config has its own name'
  assert_eq 'pf-load-production' "$ug_prod_loader_name" 'the production loader has its own name'
  assert_eq '/opt/underground/pf-load-production' "$(ug_fw_prod_loader_logical)" 'the production loader logical path is separate'
  assert_eq "$CA_FS/opt/underground/pf-load-production" "$(ug_fw_prod_loader_path)" 'the production loader path is under the fixture root'
  assert_eq '/opt/underground/pf-production.conf' "$(ug_fw_prod_conf_logical)" 'the production config logical path is separate'
  assert_eq "$CA_FS/opt/underground/pf-production.conf" "$(ug_fw_prod_conf_path)" 'the production config path is under the fixture root'
  want_test=$(cat <<'EOF'
pass in quick on lo0 proto udp from any to any port 8378
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8378
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8378
block return in quick proto udp from any to any port 8378
EOF
)
  assert_eq "$want_test" "$test_rules" 'the test anchor rules still use UDP 8378'
  [[ $expected != *8378* ]] || fail 'the production rules do not use the test port 8378'
  conf=$(ug_fw_prod_conf_path)
  ug_firewall_prod_conf_write || fail 'the production firewall config writes'
  [[ -f $conf && ! -L $conf ]] || fail 'the production config is a plain file'
  assert_eq 444 "$(ug_mode_of "$conf")" 'the production config is mode 444'
  assert_eq "$expected" "$(<"$conf")" 'the production config carries the exact approved rules'
  assert_eq 14 "$(wc -l <"$conf" | tr -d ' ')" 'the production config ends with a newline after every rule'
  ug_firewall_prod_conf_check || fail 'the production firewall config matches'
  chmod 644 "$conf" || fail 'cannot make the production config writable for checking'
  if ug_firewall_prod_conf_check; then fail 'a writable production config is refused'; fi
  chmod 644 "$conf" || fail 'cannot make the production config writable for tampering'
  printf 'pass in quick all\n' >>"$conf" || fail 'cannot tamper with the production config'
  chmod 444 "$conf" || fail 'cannot restore the production config mode'
  if ug_firewall_prod_conf_check; then fail 'a changed production config is refused'; fi
  ug_firewall_prod_conf_write || fail 'the production firewall config rewrites'
  ug_firewall_prod_conf_check || fail 'the rewritten production firewall config matches'
  rendered=$(ug_firewall_render_prod_loader) || fail 'the production loader renders'
  assert_contains 'pf-production.conf' "$rendered" 'the production loader names the production config'
  assert_contains 'com.apple/opt-underground-prod' "$rendered" 'the production loader names the production anchor'
  assert_contains 'com.apple/underground' "$rendered" 'the production loader knows the live anchor'
  loader=$(ug_fw_prod_loader_path)
  ug_firewall_prod_loader_write || fail 'the production firewall loader writes'
  [[ -f $loader && ! -L $loader ]] || fail 'the production loader is a plain file'
  assert_eq 555 "$(ug_mode_of "$loader")" 'the production loader is mode 555'
  assert_eq "$rendered" "$(<"$loader")" 'the production loader carries the rendered content'
  ug_firewall_prod_loader_check || fail 'the production firewall loader matches'
  chmod 755 "$loader" || fail 'cannot make the production loader writable for checking'
  if ug_firewall_prod_loader_check; then fail 'a writable production loader is refused'; fi
  printf 'changed\n' >"$loader" || fail 'cannot tamper with the production loader'
  chmod 555 "$loader" || fail 'cannot restore the production loader mode'
  if ug_firewall_prod_loader_check; then fail 'a changed production loader is refused'; fi
  ug_firewall_prod_loader_write || fail 'the production firewall loader rewrites'
  ug_firewall_prod_loader_check || fail 'the rewritten production firewall loader matches'
  cfw_pf_put com.apple/opt-underground "$test_rules"
  live_rules=$(cfw_named_anchor_rules com.apple/underground)
  cfw_pf_drop com.apple/underground
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  cfw_assert_prod_fault 'coexistence test anchor' 'the production loader with a test anchor'
  assert_eq "$test_rules" "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the conflicting test anchor rules stay unchanged'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the production anchor is not loaded while the test anchor exists'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the production loader does not load with a test anchor present'; fi
  cfw_pf_drop com.apple/opt-underground
  cfw_pf_put com.apple/underground "$live_rules"
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  cfw_assert_prod_fault 'live anchor' 'the production loader with a live anchor'
  assert_eq "$live_rules" "$(cfw_named_anchor_rules com.apple/underground)" 'the conflicting live anchor rules stay unchanged'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the production loader does not load with a live anchor present'; fi
  cfw_pf_drop com.apple/underground
  : >"$CA_ST/pf_list_fail" || fail 'cannot make the anchor list unreadable'
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  cfw_assert_prod_fault 'rule state unreadable' 'the production loader with an unreadable anchor list'
  /bin/rm -f "$CA_ST/pf_list_fail" || fail 'cannot clear the unreadable anchor list marker'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the production loader does not load while the anchor list is unreadable'; fi
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores the missing production anchor ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "a healthy production loader run is quiet: $(<"$CFW_ERR")"
  observed=$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)
  assert_eq "$expected" "$observed" 'the production loader restores the exact production rules'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the production loader does not create the test anchor'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the production loader does not create the live anchor'
  tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a com.apple/opt-underground-prod -f' || fail 'the production loader loads the production anchor file'
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "a second healthy production loader run succeeds ($(<"$CFW_ERR"))"
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'a healthy production loader verifies without reloading'; fi
  local wrong
  wrong=$(printf '%s\n' "$expected" | sed '$d')
  cfw_pf_put com.apple/opt-underground-prod "$wrong"
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores changed rules ($(<"$CFW_ERR"))"
  observed=$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)
  assert_eq "$expected" "$observed" 'the changed production anchor is restored'
  tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a com.apple/opt-underground-prod -f' || fail 'the production loader reloads the production anchor'
  cfw_pf_put com.apple/opt-underground-prod "$wrong"
  : >"$CA_ST/pf_verify_fail" || fail 'cannot make the production rule verification fail'
  cfw_prod_loader_run
  cfw_assert_prod_fault 'firewall rules differ for com.apple/opt-underground-prod' 'a production rule mismatch after loading'
  /bin/rm -f "$CA_ST/pf_verify_fail" || fail 'cannot clear the verification failure marker'
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores after a verification failure ($(<"$CFW_ERR"))"
  : >"$CA_ST/pf_off" || fail 'cannot disable the pf stand-in'
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  cfw_assert_prod_fault 'pf is disabled' 'the production loader with pf disabled'
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'a disabled pf leaves the production anchor unchanged'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'a disabled pf is not loaded'; fi
  /bin/rm -f "$CA_ST/pf_off" || fail 'cannot enable the pf stand-in'
  cfw_pf_put com.apple/opt-underground-prod "$wrong"
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  chmod 644 "$conf" || fail 'cannot make the production config writable for tampering'
  printf 'pass in quick all\n' >>"$conf" || fail 'cannot tamper with the production config'
  chmod 444 "$conf" || fail 'cannot restore the production config mode'
  before_log=$(wc -l <"$CA_ST/pfctl.log")
  cfw_prod_loader_run
  assert_eq 77 "$CFW_RC" 'the production loader with a tampered config exits 77'
  assert_contains 'exposure blocked' "$(<"$CFW_ERR")" 'the tampered production config blocks exposure'
  [[ -s $CFW_ERR ]] || fail 'the tampered production config refusal names the fault'
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'a tampered config leaves the production anchor unchanged'
  if tail -n +"$((before_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'a tampered production config is not loaded'; fi
  ug_firewall_prod_conf_write || fail 'the production firewall config rewrites after tampering'
  ug_firewall_prod_conf_check || fail 'the production firewall config matches after tampering'
}

t_51_21() {
  cfw_prod_fixture
  cfw_lsof_stub
  cfw_lsof_good
  local expected want rules_report conf loader parsed input bad rc
  local before_pf before_anchor err=$CA_T/coexist.err
  expected=$(cfw_prod_rules_expected)
  assert_eq '22 8377 443 8443' "$ug_prod_ports" 'the production port list excludes the test port'
  cfw_pf_only_prod "$expected"
  conf=$(ug_fw_prod_conf_path)
  loader=$(ug_fw_prod_loader_path)
  ug_firewall_prod_conf_write || fail 'the production firewall config writes for probing'
  ug_firewall_prod_loader_write || fail 'the production firewall loader writes for probing'
  rules_report=$(printf '%s\n' "$expected" | sed 's/^/rule /')
  want=$(printf 'firewall-report 1\nanchor com.apple/opt-underground-prod\n%s\nscan tcp4 ok\nscan tcp6 ok\nscan udp4 ok\nscan udp6 ok\nlistener tcp4 *:22 101 node\nlistener tcp4 *:443 102 nginx\nlistener tcp4 127.0.0.1:9999 103 local\nlistener tcp6 *:22 104 node\nlistener tcp6 *:443 105 nginx\nlistener udp4 *:8377 106 tern\nlistener udp6 *:8377 107 tern' "$rules_report")
  before_pf=$(<"$CA_ST/pf.json")
  cfw_probe_run
  assert_eq 0 "$CFW_RC" "the production probe accepts approved listeners and a loopback local listener ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "a healthy production probe is quiet: $(<"$CFW_ERR")"
  assert_eq "$want" "$(<"$CFW_OUT")" 'the production probe report lists the anchor, normalized rules, scans and listeners'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the production probe leaves the pf rules unchanged'
  grep -qxF -- '-nP -FpcnPT -i 4TCP -sTCP:LISTEN' "$CA_ST/lsof.log" || fail 'the tcp4 scan uses the listener lsof arguments'
  grep -qxF -- '-nP -FpcnPT -i 6TCP -sTCP:LISTEN' "$CA_ST/lsof.log" || fail 'the tcp6 scan uses the listener lsof arguments'
  grep -qxF -- '-nP -FpcnP -i 4UDP' "$CA_ST/lsof.log" || fail 'the udp4 scan uses the lsof arguments'
  grep -qxF -- '-nP -FpcnP -i 6UDP' "$CA_ST/lsof.log" || fail 'the udp6 scan uses the lsof arguments'
  assert_eq 4 "$(awk 'END { print NR }' "$CA_ST/lsof.log")" 'the production probe runs one scan per kind'
  input=$(printf 'listener tcp4 *:22 101 node\nlistener tcp4 *:443 102 nginx\nlistener tcp4 127.0.0.1:9999 103 local\nlistener tcp6 *:22 104 node\nlistener tcp6 *:443 105 nginx\nlistener udp4 *:8377 106 tern\nlistener udp6 *:8377 107 tern')
  printf '%s\n' "$input" | ug_firewall_prod_listeners_check >/dev/null || fail 'the listener check accepts the approved listeners and a local-only loopback listener'
  for bad in 'listener tcp9 127.0.0.1:22 1 node' 'listener tcp4 127.0.0.1:nope 1 node' 'listener tcp4 badaddr 1 node'; do
    rc=0
    printf '%s\n' "$bad" | ug_firewall_prod_listeners_check >/dev/null 2>"$CA_T/listeners.err" || rc=$?
    assert_eq 1 "$rc" "the listener check refuses an invalid listener: $bad"
  done
  parsed=$(printf 'p201\ncnode\nPTCP\nn*:22\np202\ncother\nPTCP\nn127.0.0.1:5555->127.0.0.1:443\np203\ncudp\nPUDP\nn*:8377\n' | ug_firewall_prod_parse_lsof tcp4) || fail 'the lsof parser reads the scan output'
  assert_eq 'listener tcp4 *:22 201 node' "$parsed" 'the lsof parser keeps the listener, skips connected entries and filters UDP'
  rc=0
  ug_firewall_prod_coexist_check >/dev/null 2>"$err" || rc=$?
  assert_eq 0 "$rc" "the production pf state has no test or live anchor ($(<"$err"))"
  cfw_pf_put com.apple/opt-underground "$(ug_firewall_rules)"
  rc=0
  ug_firewall_prod_coexist_check >/dev/null 2>"$err" || rc=$?
  assert_eq 1 "$rc" 'the production coexist check refuses the test anchor'
  assert_contains 'coexistence test anchor com.apple/opt-underground' "$(<"$err")" 'the coexist check names the test anchor'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses the coexisting test anchor'
  assert_contains 'coexistence test anchor com.apple/opt-underground' "$(<"$CFW_ERR")" 'the probe names the coexisting test anchor'
  [[ ! -s $CFW_OUT ]] || fail 'the probe prints no report when the test anchor coexists'
  cfw_pf_drop com.apple/opt-underground
  cfw_pf_put com.apple/underground 'pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port = 22'
  rc=0
  ug_firewall_prod_coexist_check >/dev/null 2>"$err" || rc=$?
  assert_eq 1 "$rc" 'the production coexist check refuses the live anchor'
  assert_contains 'live anchor com.apple/underground' "$(<"$err")" 'the coexist check names the live anchor'
  cfw_pf_drop com.apple/underground
  : >"$CA_ST/pf_list_fail" || fail 'cannot make the anchor list unreadable for the coexist check'
  rc=0
  ug_firewall_prod_coexist_check >/dev/null 2>"$err" || rc=$?
  assert_eq 1 "$rc" 'the production coexist check fails safe when the anchor list is unreadable'
  [[ -s $err ]] || fail 'the unreadable coexist check writes a message'
  /bin/rm -f "$CA_ST/pf_list_fail" || fail 'cannot clear the unreadable anchor list marker'
  chmod 644 "$conf" || fail 'cannot make the production config writable for probing'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses a writable production config'
  [[ -s $CFW_ERR ]] || fail 'the writable production config refusal writes a clear message'
  [[ ! -s $CFW_OUT ]] || fail 'the writable production config refusal prints no report'
  ug_firewall_prod_conf_write || fail 'the production firewall config rewrites after probing'
  chmod 755 "$loader" || fail 'cannot make the production loader writable for probing'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses a writable production loader'
  [[ -s $CFW_ERR ]] || fail 'the writable production loader refusal writes a clear message'
  [[ ! -s $CFW_OUT ]] || fail 'the writable production loader refusal prints no report'
  ug_firewall_prod_loader_write || fail 'the production firewall loader rewrites after probing'
  : >"$CA_ST/pf_off" || fail 'cannot disable the pf stand-in for probing'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses a disabled firewall'
  assert_contains 'disabled' "$(<"$CFW_ERR")" 'the probe names the disabled firewall'
  [[ ! -s $CFW_OUT ]] || fail 'the disabled firewall refusal prints no report'
  /bin/rm -f "$CA_ST/pf_off" || fail 'cannot enable the pf stand-in for probing'
  cfw_lsof_good
  cat >>"$CA_ST/lsof.tcp4" <<'EOF'
p108
cevil
PTCP
n*:9999
EOF
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses an unapproved wildcard listener'
  assert_contains 'external listener refused: tcp4 *:9999' "$(<"$CFW_ERR")" 'the wildcard listener refusal names the external listener'
  [[ ! -s $CFW_OUT ]] || fail 'the external listener refusal prints no report'
  cfw_lsof_good
  cat >>"$CA_ST/lsof.tcp4" <<'EOF'
p109
ctest
PTCP
n*:8378
EOF
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses the test port 8378 as a listener'
  assert_contains 'external listener refused: tcp4 *:8378' "$(<"$CFW_ERR")" 'the test-port listener refusal names the external listener'
  [[ ! -s $CFW_OUT ]] || fail 'the test-port listener refusal prints no report'
  cfw_lsof_good
  cat >"$CA_ST/lsof.tcp4" <<'EOF'
p101
cnode
PTCP
n*:22
p103
clocal
PTCP
n127.0.0.1:9999
EOF
  cat >"$CA_ST/lsof.tcp6" <<'EOF'
p104
cnode
PTCP
n*:22
EOF
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses a missing approved listener'
  assert_contains 'approved service listener missing on non-loopback: tcp:443' "$(<"$CFW_ERR")" 'the missing listener refusal names the approved service'
  [[ ! -s $CFW_OUT ]] || fail 'the missing listener refusal prints no report'
  cfw_lsof_good
  : >"$CA_ST/lsof_fail_tcp6" || fail 'cannot make the tcp6 listener scan fail'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses a failed listener scan'
  assert_contains 'listener scan tcp6 failed' "$(<"$CFW_ERR")" 'the failed scan refusal names the scan'
  [[ ! -s $CFW_OUT ]] || fail 'the failed scan refusal prints no report'
  /bin/rm -f "$CA_ST/lsof_fail_tcp6" || fail 'cannot clear the failed scan marker'
  : >"$CA_ST/lsof_timeout_udp4" || fail 'cannot make the udp4 listener scan time out'
  cfw_probe_run
  assert_eq 124 "$CFW_RC" 'the production probe returns 124 when a listener scan times out'
  assert_contains 'listener scan udp4 timed out' "$(<"$CFW_ERR")" 'the timed-out scan refusal names the scan'
  [[ ! -s $CFW_OUT ]] || fail 'the timed-out scan prints no report'
  /bin/rm -f "$CA_ST/lsof_timeout_udp4" || fail 'cannot clear the timeout marker'
  cfw_pf_only_prod "$(printf '%s\npass in quick inet proto tcp from any to any port 2222' "$expected")"
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the production probe refuses an extra opening in the production anchor'
  assert_contains 'production firewall rules differ for com.apple/opt-underground-prod' "$(<"$CFW_ERR")" 'the extra opening names the production rules'
  assert_contains 'opening not allowed' "$(<"$CFW_ERR")" 'the extra opening says the opening is not allowed'
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the refused extra opening leaves the production anchor unchanged'
  [[ ! -s $CFW_OUT ]] || fail 'the extra opening refusal prints no report'
  cfw_pf_only_prod "$expected"
  cfw_lsof_good
  local saved_owner=$ug_trusted_owner
  ug_trusted_owner=root
  if ! ug_firewall_prod_loader_write; then ug_trusted_owner=$saved_owner; fail 'cannot write the root-owned production loader fixture'; fi
  ug_trusted_owner=$saved_owner
  mkdir -p "$CA_T/cli-bin" || fail 'cannot make the CLI probe stand-in folder'
  cat >"$CA_T/cli-bin/stat" <<'SH'
#!/bin/sh
if [ "$1" = "-f" ] && [ "$2" = "%Su:%Sg" ]; then printf 'root:wheel\n'; exit 0; fi
exec /usr/bin/stat "$@"
SH
  chmod +x "$CA_T/cli-bin/stat" || fail 'cannot make the CLI stat stand-in executable'
  local cli_rc=0 cli_out=$CA_T/cli-probe.out cli_err=$CA_T/cli-probe.err
  ( PATH="$CA_T/cli-bin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin"; export PATH; ug_root_prefix=$CA_FS; cfg_folder=/opt/underground; ug_trusted_owner=root; ug_firewall_prod_probe ) >"$cli_out" 2>"$cli_err" || cli_rc=$?
  assert_eq 0 "$cli_rc" "the production probe accepts the fixture ($(<"$cli_err"))"
  assert_eq "$want" "$(<"$cli_out")" 'the production probe prints the production report'
}

t_51_22() {
  cfw_prod_fixture
  local base=$CA_T/evidence-valid test_rules before_pf before_test before_live
  test_rules=$(ug_firewall_rules)
  cfw_pf_put com.apple/opt-underground "$test_rules"
  before_test=$(cfw_anchor_rules)
  before_live=$(cfw_named_anchor_rules com.apple/underground)
  before_pf=$(<"$CA_ST/pf.json")
  assert_contains 'port 8378' "$before_test" 'the test anchor fixture keeps the test port 8378'
  cfw_evidence_valid >"$base" || fail 'cannot write the valid production evidence'
  cfw_assert_evidence 0 '' "$base" 'the complete production evidence'
  local cli_rc=0 cli_out=$CA_T/cli-evidence.out cli_err=$CA_T/cli-evidence.err
  ug_firewall_prod_evidence_check "$base" >"$cli_out" 2>"$cli_err" || cli_rc=$?
  assert_eq 0 "$cli_rc" "the evidence verifier accepts the evidence ($(<"$cli_err"))"
  assert_eq 'production firewall evidence accepted; nothing was changed' "$(<"$cli_out")" 'the evidence verifier prints the acceptance line'
  sed -E '/^rule pass /s/ port ([0-9]+)$/ port = \1 keep state/' "$base" >"$CA_T/evidence-raw"
  cfw_assert_evidence 0 '' "$CA_T/evidence-raw" 'production rules normalized from pfctl output'
  cfw_evidence_valid unavailable >"$CA_T/evidence-no6"
  cfw_assert_evidence 0 '' "$CA_T/evidence-no6" 'evidence with IPv6 declared unavailable'
  { cat "$base"; printf 'rule pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8378\n'; } >"$CA_T/bad-8378"
  cfw_assert_evidence 1 'test ports are not production evidence' "$CA_T/bad-8378" 'a rule with port 8378'
  sed 's/^anchor com.apple\/opt-underground-prod$/anchor com.apple\/opt-underground/' "$base" >"$CA_T/bad-test-anchor"
  cfw_assert_evidence 1 'test ports are not production evidence' "$CA_T/bad-test-anchor" 'a report naming the test anchor'
  sed 's/^anchor com.apple\/opt-underground-prod$/anchor com.apple\/underground/' "$base" >"$CA_T/bad-live-anchor"
  cfw_assert_evidence 1 'test ports are not production evidence' "$CA_T/bad-live-anchor" 'a report naming the live anchor'
  sed 's/^rule block return in quick proto tcp from any to any port 22$/rule block return in quick proto tcp from any to any port 2222/' "$base" >"$CA_T/bad-rules"
  cfw_assert_evidence 1 'production firewall rules differ' "$CA_T/bad-rules" 'a changed production rule'
  sed 's/^service ssh tcp 22 running$/service ssh tcp 22 stopped/' "$base" >"$CA_T/bad-stopped"
  cfw_assert_evidence 1 'stopped service is not isolation evidence' "$CA_T/bad-stopped" 'a stopped service'
  sed '/^service https tcp 443 running$/d' "$base" >"$CA_T/bad-service"
  cfw_assert_evidence 1 'service evidence incomplete or not running' "$CA_T/bad-service" 'a missing service line'
  sed '/^scan udp6 ok$/d' "$base" >"$CA_T/bad-scan"
  cfw_assert_evidence 1 'TCP, UDP and IPv6 listener scan incomplete' "$CA_T/bad-scan" 'a missing UDP scan'
  sed -e '/^scan udp4 ok$/d' -e '/^scan udp6 ok$/d' "$base" >"$CA_T/bad-tcp-only"
  cfw_assert_evidence 1 'TCP, UDP and IPv6 listener scan incomplete' "$CA_T/bad-tcp-only" 'a TCP-only scan report'
  sed -e 's/^scan tcp4 ok$/scan tcp4 timeout/' -e 's/^scan udp4 ok$/scan udp4 fail/' "$base" >"$CA_T/bad-scan-timeout"
  cfw_assert_evidence 124 'probe timed out; timeout is not closed' "$CA_T/bad-scan-timeout" 'a timed-out listener scan'
  sed 's/^path internet 203.0.113.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 timeout/' "$base" >"$CA_T/bad-path-timeout"
  cfw_assert_evidence 124 'probe timed out; timeout is not closed' "$CA_T/bad-path-timeout" 'a timed-out path decision'
  sed 's/^path lan 192.168.1.5 4 udp 8377 refused$/path lan 192.168.1.5 4 udp 8377 silent/' "$base" >"$CA_T/bad-silent"
  cfw_assert_evidence 1 'UDP silence is inconclusive' "$CA_T/bad-silent" 'a silent UDP path'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path lan 192.168.1.5 4 tcp 443 allow/' "$base" >"$CA_T/bad-lan"
  cfw_assert_evidence 1 'outside path reachable' "$CA_T/bad-lan" 'a LAN allow for an approved service'
  sed 's/^path internet 203.0.113.5 4 tcp 22 refused$/path internet 203.0.113.5 4 tcp 22 allow/' "$base" >"$CA_T/bad-net"
  cfw_assert_evidence 1 'outside path reachable' "$CA_T/bad-net" 'an internet allow for an approved service'
  { cat "$base"; printf 'path tailnet 100.64.0.1 4 tcp 9999 allow\n'; } >"$CA_T/bad-opening"
  cfw_assert_evidence 1 'external opening observed' "$CA_T/bad-opening" 'an external allow for an unapproved port'
  sed '/^path internet 203.0.113.5 4 udp 8377 refused$/d' "$base" >"$CA_T/bad-path"
  cfw_assert_evidence 1 'path evidence incomplete' "$CA_T/bad-path" 'a missing required path'
  sed 's/^path tailnet 100.64.0.1 4 tcp 22 allow$/path tailnet 100.64.0.1 4 tcp 22 refused/' "$base" >"$CA_T/bad-decision"
  cfw_assert_evidence 1 'path decision mismatch' "$CA_T/bad-decision" 'a wrong path decision'
  sed '/^ipv6 /d' "$base" >"$CA_T/bad-no6"
  cfw_assert_evidence 1 'IPv6 coverage is not declared' "$CA_T/bad-no6" 'a missing IPv6 declaration'
  { cat "$base"; printf 'ipv6 unavailable\n'; } >"$CA_T/bad-dup6"
  cfw_assert_evidence 1 'IPv6 coverage is not declared' "$CA_T/bad-dup6" 'a duplicate IPv6 declaration'
  sed 's/^path tailnet 100.64.0.1 4 tcp 22 allow$/path tailnet 100.64.0.1 4 tcp 22 maybe/' "$base" >"$CA_T/bad-unknown"
  cfw_assert_evidence 1 '' "$CA_T/bad-unknown" 'an unknown path decision'
  sed '1s/.*/firewall-report 2/' "$base" >"$CA_T/bad-header"
  cfw_assert_evidence 1 '' "$CA_T/bad-header" 'a bad evidence header'
  sed '/^anchor /d' "$base" >"$CA_T/bad-anchor"
  cfw_assert_evidence 1 '' "$CA_T/bad-anchor" 'a missing anchor line'
  ln -s "$base" "$CA_T/evidence-link" || fail 'cannot make an evidence symlink'
  cfw_assert_evidence 1 '' "$CA_T/evidence-link" 'a symlinked evidence file'
  cfw_assert_evidence 1 '' "$CA_T/no-such-evidence" 'a missing evidence file'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the evidence gate leaves the pf fixture unchanged'
  assert_eq "$before_test" "$(cfw_anchor_rules)" 'the evidence gate leaves the test anchor rules unchanged'
  assert_eq "$before_live" "$(cfw_named_anchor_rules com.apple/underground)" 'the evidence gate leaves the live anchor rules unchanged'
  assert_eq 'com.apple/opt-underground-prod' "$ug_prod_anchor" 'the evidence gate keeps the production anchor separate'
}

t_51_23() {
  cfw_prod_entry_fixture
  local expected plan rc=0 out=$CA_T/check23.out err=$CA_T/check23.err
  local before_pf before_anchor bootstraps before_remove_log conf loader plist rec text log line
  expected=$(cfw_prod_rules_expected)
  before_pf=$(<"$CA_ST/pf.json")
  ca_cli --config "$CA_CONFIG" --check >"$out" 2>"$err" || rc=$?
  assert_eq 0 "$rc" "the production plan check exits 0 ($(<"$err"))"
  plan=$(<"$out")
  assert_contains 'write /opt/underground/pf-production.conf (SSH TCP 22, Tern UDP 8377, HTTPS TCP 443' "$plan" 'the plan lists the production config and approved ports'
  assert_contains 'load pf anchor com.apple/opt-underground-prod and keep it restored by the production loader' "$plan" 'the plan lists the production anchor and loader'
  assert_contains 'install production firewall loader /opt/underground/pf-load-production' "$plan" 'the plan lists the production loader file'
  assert_contains 'install LaunchDaemon /Library/LaunchDaemons/underground.firewall-production.plist' "$plan" 'the plan lists the production LaunchDaemon'
  [[ ! -e $CA_FS/opt/underground/pf-production.conf && ! -e $CA_FS/opt/underground/pf-load-production ]] || fail 'the check creates no production loader files'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the check creates no production LaunchDaemon plist'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the check leaves pf unchanged'
  if grep -Eq 'enable|bootstrap|bootout|kickstart' "$CA_ST/launchctl.log"; then fail 'the check touches no launchd job'; fi
  ca_root install
  assert_eq 0 "$CA_RC" "the production install through the root entry succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the production install ends PASS'
  conf=$CA_FS/opt/underground/pf-production.conf
  loader=$CA_FS/opt/underground/pf-load-production
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall-production.plist
  [[ -f $conf && ! -L $conf ]] || fail 'the installed production config is a plain file'
  assert_eq 444 "$(ug_mode_of "$conf")" 'the production config is mode 444'
  assert_eq "$expected" "$(<"$conf")" 'the production config holds the exact production rules'
  assert_eq 14 "$(wc -l <"$conf" | tr -d ' ')" 'the production config ends with a newline after every rule'
  [[ -f $loader && ! -L $loader ]] || fail 'the installed production loader is a plain file'
  assert_eq 555 "$(ug_mode_of "$loader")" 'the production loader is mode 555'
  assert_contains 'pf-production.conf' "$(<"$loader")" 'the production loader names its config'
  assert_contains 'com.apple/opt-underground-prod' "$(<"$loader")" 'the production loader names its anchor'
  assert_contains 'mode=production' "$(<"$loader")" 'the production loader renders in production mode'
  [[ -f $plist && ! -L $plist ]] || fail 'the production LaunchDaemon plist is a plain file'
  assert_eq 644 "$(ug_mode_of "$plist")" 'the production LaunchDaemon plist is mode 644'
  text=$(<"$plist")
  assert_contains '<string>underground.firewall-production</string>' "$text" 'the production daemon has its own label'
  assert_contains '<string>root</string>' "$text" 'the production daemon runs as root'
  assert_contains '<string>/opt/underground/pf-load-production</string>' "$text" 'the production daemon runs the installed production loader'
  assert_contains '<string>--root</string>' "$text" 'the production daemon passes --root'
  assert_contains '<string>/opt/underground</string>' "$text" 'the production daemon root is the account folder'
  assert_contains '<key>RunAtLoad</key>' "$text" 'the production daemon runs at startup'
  assert_contains '<integer>30</integer>' "$text" 'the production daemon checks every 30 seconds'
  assert_contains '<string>/var/log/underground.firewall-production.log</string>' "$text" 'the production daemon has its own log'
  [[ ! -e $CA_FS/opt/underground/pf.conf && ! -e $CA_FS/opt/underground/pf-load ]] || fail 'production install creates no test firewall files'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall.plist ]] || fail 'production install creates no test firewall plist'
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains 'pfconf /opt/underground/pf-production.conf' "$rec" 'the record names the production config'
  assert_contains 'anchor com.apple/opt-underground-prod' "$rec" 'the record names the production anchor'
  assert_contains 'pfloader /opt/underground/pf-load-production' "$rec" 'the record names the production loader'
  assert_contains 'pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist' "$rec" 'the record names the production daemon'
  if grep -qx 'pfconf /opt/underground/pf.conf' <<<"$rec"; then fail 'the record does not name the test config'; fi
  if grep -qx 'anchor com.apple/opt-underground' <<<"$rec"; then fail 'the record does not name the test anchor'; fi
  if grep -qx 'pfloader /opt/underground/pf-load' <<<"$rec"; then fail 'the record does not name the test loader'; fi
  if grep -qx 'pfdaemon /Library/LaunchDaemons/underground.firewall.plist' <<<"$rec"; then fail 'the record does not name the test daemon'; fi
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the installed production anchor holds the exact production rules'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the production install creates no test anchor'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the production install creates no live anchor'
  grep -q -- '-q -a com.apple/opt-underground-prod -f ' "$CA_ST/pfctl.log" || fail 'the root entry loads the production anchor file'
  while IFS= read -r line; do
    case $line in
      *-E*|*-F*|*-d*) fail "production setup uses no pfctl enable or flush flag: $line" ;;
    esac
  done <"$CA_ST/pfctl.log"
  log=$(<"$CA_ST/launchctl.log")
  if grep -q '^enable system/underground.firewall-production$' "$CA_ST/launchctl.log"; then fail 'the production install does not auto-enable its daemon'; fi
  assert_contains 'print-disabled system' "$log" 'the production install checks launchd enablement'
  assert_contains "bootstrap system $plist" "$log" 'the production install bootstraps its daemon'
  assert_contains 'kickstart -k system/underground.firewall-production' "$log" 'the production install kickstarts its daemon'
  assert_contains 'print system/underground.firewall-production' "$log" 'the production install checks the loaded job'
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the production install leaves its daemon loaded'
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the production install does not load the test daemon'
  assert_eq 2 "$(cat "$CA_ST/firewall_prod_runs" 2>/dev/null || printf 0)" 'the production daemon runs once after bootstrap'
  assert_eq 0 "$(cat "$CA_ST/firewall_prod_exit" 2>/dev/null || printf 0)" 'the production install sees a clean daemon exit'
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  bootstraps=$(grep -c "bootstrap system $plist" "$CA_ST/launchctl.log")
  ca_root install
  assert_eq 0 "$CA_RC" "a second production install succeeds ($(<"$CA_ERR"))"
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the second production install leaves its anchor unchanged'
  assert_eq "$bootstraps" "$(grep -c "bootstrap system $plist" "$CA_ST/launchctl.log")" 'the second production install does not bootstrap again'
  assert_eq 3 "$(cat "$CA_ST/firewall_prod_runs" 2>/dev/null || printf 0)" 'the second production install kickstarts the loaded daemon again'
  before_remove_log=$(wc -l <"$CA_ST/launchctl.log")
  ca_root remove
  assert_eq 0 "$CA_RC" "production remove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'production remove ends PASS'
  tail -n +"$((before_remove_log + 1))" "$CA_ST/launchctl.log" | grep -qx 'bootout system/underground.firewall-production' || fail 'production remove boots its daemon out'
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'production remove unloads its daemon'
  [[ ! -e $conf && ! -e $loader && ! -e $plist ]] || fail 'production remove deletes its config, loader and plist'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'production remove clears its anchor'
  ca_assert_gone
}

t_51_24() {
  ca_fixture
  ca_load_config
  local before_live rules
  before_live=$(cfw_named_anchor_rules com.apple/underground)
  ca_root install
  assert_eq 0 "$CA_RC" "the coexistence install succeeds ($(<"$CA_ERR"))"
  assert_eq "$before_live" "$(cfw_named_anchor_rules com.apple/underground)" 'the coexistence install leaves the live anchor unchanged'
  rules=$(cfw_named_anchor_rules com.apple/opt-underground)
  assert_contains '8378' "$rules" 'the coexistence install uses only the test anchor'
  [[ ! -e $CA_FS/opt/underground/pf-production.conf && ! -e $CA_FS/opt/underground/pf-load-production ]] || fail 'the coexistence install creates no production files'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the coexistence install creates no production plist'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the coexistence install creates no production anchor'
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the coexistence install loads no production daemon'
  if grep -Eq '^(enable|bootstrap|bootout|kickstart).*underground\.firewall-production' "$CA_ST/launchctl.log"; then fail 'the coexistence install never acts on the production daemon'; fi
  if grep -q "underground\.firewall-production\.plist" "$CA_ST/launchctl.log"; then fail 'the coexistence install never bootstraps the production plist'; fi
  ca_fixture
  ca_load_config
  cfw_pf_drop com.apple/underground
  cfw_pf_put com.apple/opt-underground "$(ug_firewall_rules)"
  local before_test before_pf before_launch
  before_test=$(cfw_named_anchor_rules com.apple/opt-underground)
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'production install with a coexistence test anchor exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the test anchor barrier ends at preflight'
  assert_contains 'coexistence test anchor com.apple/opt-underground' "$(<"$CA_ERR")" 'the test anchor barrier names the test anchor'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the refused production install creates no account folder'
  assert_eq "$before_test" "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the test anchor rules stay unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the refused production install leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'enable|bootstrap|bootout|kickstart'; then fail 'the refused production install touches no launchd job'; fi
  cfw_prod_entry_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "the production install before the live conflict succeeds ($(<"$CA_ERR"))"
  local before_record before_tree before_anchor
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  cfw_pf_put com.apple/underground 'pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port = 22'
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'production reinstall with the live anchor present exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the live anchor barrier ends at preflight'
  assert_contains 'live anchor com.apple/underground' "$(<"$CA_ERR")" 'the live anchor barrier names the live anchor'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the live anchor barrier leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the live anchor barrier leaves the installation unchanged'
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the live anchor barrier leaves the production anchor unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the live anchor barrier leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'enable|bootstrap|bootout|kickstart'; then fail 'the live anchor barrier touches no launchd job'; fi
}

t_51_25() {
  cfw_prod_entry_fixture
  local before_pf before_launch before_record before_tree before_anchor
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  : >"$CA_ST/pf_load_fail" || fail 'cannot mark the production anchor load failure'
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed production anchor load fails the install'
  assert_eq 'FAIL firewall' "$(tail -n 1 "$CA_OUT")" 'the failed production anchor load names the firewall step'
  assert_contains 'pfctl cannot load' "$(<"$CA_ERR")" 'the failed production anchor load is named'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed production anchor load takes its work back'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the failed production anchor load removes the account folder'
  [[ ! -e $CA_FS/opt/underground/pf-production.conf && ! -e $CA_FS/opt/underground/pf-load-production ]] || fail 'the failed production anchor load leaves no production files'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the failed production anchor load leaves no production plist'
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the failed production anchor load leaves no daemon loaded'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the failed production anchor load leaves no production anchor'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the failed production anchor load leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'enable|bootstrap|bootout|kickstart'; then fail 'the failed production anchor load touches no launchd job'; fi
  /bin/rm -f "$CA_ST/pf_load_fail" || fail 'cannot clear the production anchor load failure'
  ca_fixture
  ca_load_config
  cfw_pf_drop com.apple/underground
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  : >"$CA_ST/firewall_prod_bootstrap_fail" || fail 'cannot mark the production bootstrap failure'
  ca_root install
  assert_eq 77 "$CA_RC" 'a failed production bootstrap exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the failed production bootstrap names the loader step'
  assert_contains 'launchctl bootstrap of underground.firewall-production failed' "$(<"$CA_ERR")" 'the failed production bootstrap is named'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed production bootstrap takes its work back'
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the failed production bootstrap leaves no daemon loaded'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the failed production bootstrap removes the account folder'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the failed production bootstrap leaves no production plist'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the failed production bootstrap clears the production anchor'
  cfw_prod_entry_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "the production install before the mismatch refusal succeeds ($(<"$CA_ERR"))"
  : >"$CA_ST/firewall_prod_loaded_mismatch" || fail 'cannot mark the loaded production daemon mismatch'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'reinstall with a mismatched loaded production daemon exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the production loaded mismatch refusal ends at preflight'
  assert_contains 'loaded but does not match' "$(<"$CA_ERR")" 'the production loaded mismatch is named'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the production loaded mismatch refusal leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the production loaded mismatch refusal leaves the installation unchanged'
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the production loaded mismatch refusal leaves the anchor unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the production loaded mismatch refusal leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'enable|bootstrap|bootout|kickstart'; then fail 'the production loaded mismatch refusal touches no launchd job'; fi
  ca_root remove
  assert_eq 77 "$CA_RC" 'remove with a mismatched loaded production daemon exits unsafe'
  assert_eq 'FAIL remove' "$(tail -n 1 "$CA_OUT")" 'the production loaded mismatch remove ends with FAIL remove'
  assert_contains 'loaded but does not match' "$(<"$CA_ERR")" 'the production loaded mismatch remove refusal names the mismatch'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the production loaded mismatch remove leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the production loaded mismatch remove leaves the installation unchanged'
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the production loaded mismatch remove leaves the anchor unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the production loaded mismatch remove leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootout system/underground.firewall-production'; then fail 'the mismatched production daemon is not booted out'; fi
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the mismatched production daemon stays loaded'
  [[ -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the mismatched production plist stays'
}

t_51_26() {
  ca_fixture
  ca_load_config
  local plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  local loader=$CA_FS/opt/underground/pf-load conf=$CA_FS/opt/underground/pf.conf record=$CA_FS/opt/underground/record
  printf '%s\t%s\n' "$CA_NAME" "$CA_FS$CA_HOME" >"$CA_ST/wall_allow" || fail 'cannot mark the open wall'
  : >"$CA_ST/firewall_bootout_fail" || fail 'cannot mark the firewall bootout failure'
  ca_root install
  assert_eq 1 "$CA_RC" 'the failed install after activation exits 1'
  assert_eq 'FAIL walls' "$(tail -n 1 "$CA_OUT")" 'the failed install names the walls step'
  assert_contains 'takeback: cannot undo pfdaemon /Library/LaunchDaemons/underground.firewall.plist' "$(<"$CA_ERR")" 'takeback names the failed pfdaemon undo'
  if grep -Eq '^(user|home|keys|sshfile|groupmember) ' "$record"; then fail 'the record still names removed account items'; fi
  if ug_user_exists "$CA_NAME"; then fail 'the failed wall check left a new user behind'; fi
  [[ -e $CA_ST/firewall_loaded ]] || fail 'the loaded firewall daemon stays loaded'
  [[ -f $plist && ! -L $plist ]] || fail 'the firewall plist stays'
  [[ -f $loader && ! -L $loader ]] || fail 'the firewall loader stays'
  [[ -f $conf && ! -L $conf ]] || fail 'the firewall config stays'
  ug_firewall_loader_check || fail 'the preserved loader matches the protected template'
  ug_firewall_daemon_check || fail 'the preserved plist matches the protected template'
  ug_firewall_check_conf || fail 'the preserved firewall config matches'
  ug_firewall_verify || fail 'the preserved anchor rules match'
  cfw_assert_preserved_record "$record" \
    'folder /opt/underground' \
    'pfconf /opt/underground/pf.conf' \
    'anchor com.apple/opt-underground' \
    'pfloader /opt/underground/pf-load' \
    'pfdaemon /Library/LaunchDaemons/underground.firewall.plist'
  /bin/rm -f "$CA_ST/firewall_bootout_fail" "$CA_ST/wall_allow" || fail 'cannot clear the wall and bootout markers'
  ca_root install
  assert_eq 0 "$CA_RC" "reinstall after the preserved takeback succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'reinstall after the preserved takeback ends PASS'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'reinstall after the preserved takeback loads the daemon'
  ug_firewall_loader_check || fail 'reinstall after the preserved takeback keeps the loader'
  ug_firewall_daemon_check || fail 'reinstall after the preserved takeback keeps the plist'
  ca_root remove
  assert_eq 0 "$CA_RC" "remove after the preserved takeback succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove after the preserved takeback ends PASS'
  ca_assert_gone
}

t_51_27() {
  cfw_prod_entry_fixture
  local plist=$CA_FS/Library/LaunchDaemons/underground.firewall-production.plist
  local loader=$CA_FS/opt/underground/pf-load-production conf=$CA_FS/opt/underground/pf-production.conf record=$CA_FS/opt/underground/record
  printf '%s\t%s\n' "$CA_NAME" "$CA_FS$CA_HOME" >"$CA_ST/wall_allow" || fail 'cannot mark the open wall'
  : >"$CA_ST/firewall_prod_bootout_fail" || fail 'cannot mark the production bootout failure'
  ca_root install
  assert_eq 1 "$CA_RC" 'the failed production install after activation exits 1'
  assert_eq 'FAIL walls' "$(tail -n 1 "$CA_OUT")" 'the failed production install names the walls step'
  assert_contains 'takeback: cannot undo pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist' "$(<"$CA_ERR")" 'takeback names the failed production pfdaemon undo'
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the loaded production firewall daemon stays loaded'
  [[ -f $plist && ! -L $plist ]] || fail 'the production firewall plist stays'
  [[ -f $loader && ! -L $loader ]] || fail 'the production firewall loader stays'
  [[ -f $conf && ! -L $conf ]] || fail 'the production firewall config stays'
  ug_firewall_prod_loader_check || fail 'the preserved production loader matches the protected template'
  ug_firewall_prod_daemon_check || fail 'the preserved production plist matches the protected template'
  ug_firewall_prod_conf_check || fail 'the preserved production firewall config matches'
  ug_firewall_prod_verify_rules || fail 'the preserved production anchor rules match'
  cfw_assert_preserved_record "$record" \
    'folder /opt/underground' \
    'pfconf /opt/underground/pf-production.conf' \
    'anchor com.apple/opt-underground-prod' \
    'pfloader /opt/underground/pf-load-production' \
    'pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist'
  /bin/rm -f "$CA_ST/firewall_prod_bootout_fail" "$CA_ST/wall_allow" || fail 'cannot clear the production wall and bootout markers'
  ca_root install
  assert_eq 0 "$CA_RC" "production reinstall after the preserved takeback succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'production reinstall after the preserved takeback ends PASS'
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'production reinstall after the preserved takeback loads the daemon'
  ug_firewall_prod_loader_check || fail 'production reinstall after the preserved takeback keeps the loader'
  ug_firewall_prod_daemon_check || fail 'production reinstall after the preserved takeback keeps the plist'
  ca_root remove
  assert_eq 0 "$CA_RC" "production remove after the preserved takeback succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'production remove after the preserved takeback ends PASS'
  ca_assert_gone
}

t_51_28() {
  ca_fixture
  ca_load_config
  local plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  local loader=$CA_FS/opt/underground/pf-load conf=$CA_FS/opt/underground/pf.conf record=$CA_FS/opt/underground/record
  : >"$CA_ST/firewall_loaded_mismatch" || fail 'cannot mark the mismatched loaded firewall daemon'
  ca_root install
  assert_eq 77 "$CA_RC" 'the mismatched loaded firewall install exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the mismatched loaded firewall install names the step'
  assert_contains 'loaded but does not match the protected firewall loader and plist' "$(<"$CA_ERR")" 'the mismatch is named'
  assert_contains 'takeback: cannot undo pfdaemon /Library/LaunchDaemons/underground.firewall.plist' "$(<"$CA_ERR")" 'takeback refuses the mismatched loaded daemon'
  if grep -q '^bootout ' "$CA_ST/launchctl.log"; then fail 'takeback does not boot out the mismatched loaded daemon'; fi
  [[ -e $CA_ST/firewall_loaded ]] || fail 'the mismatched loaded firewall daemon stays loaded'
  [[ -f $plist && ! -L $plist ]] || fail 'the mismatched firewall plist stays'
  [[ -f $loader && ! -L $loader ]] || fail 'the mismatched firewall loader stays'
  [[ -f $conf && ! -L $conf ]] || fail 'the mismatched firewall config stays'
  ug_firewall_loader_check || fail 'the preserved loader matches the protected template'
  ug_firewall_daemon_check || fail 'the preserved plist matches the protected template'
  ug_firewall_check_conf || fail 'the preserved firewall config matches'
  ug_firewall_verify || fail 'the preserved anchor rules match'
  cfw_assert_preserved_record "$record" \
    'folder /opt/underground' \
    'pfconf /opt/underground/pf.conf' \
    'anchor com.apple/opt-underground' \
    'pfloader /opt/underground/pf-load' \
    'pfdaemon /Library/LaunchDaemons/underground.firewall.plist'
  /bin/rm -f "$CA_ST/firewall_loaded_mismatch" || fail 'cannot clear the coexistence mismatch marker'
  ca_root remove
  assert_eq 0 "$CA_RC" "remove after clearing the mismatch succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove after clearing the mismatch ends PASS'
  ca_assert_gone

  cfw_prod_entry_fixture
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall-production.plist
  loader=$CA_FS/opt/underground/pf-load-production
  conf=$CA_FS/opt/underground/pf-production.conf
  record=$CA_FS/opt/underground/record
  : >"$CA_ST/firewall_prod_loaded_mismatch" || fail 'cannot mark the mismatched loaded production daemon'
  ca_root install
  assert_eq 77 "$CA_RC" 'the mismatched loaded production firewall install exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the mismatched loaded production install names the step'
  assert_contains 'loaded but does not match the protected firewall loader and plist' "$(<"$CA_ERR")" 'the production mismatch is named'
  assert_contains 'takeback: cannot undo pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist' "$(<"$CA_ERR")" 'takeback refuses the mismatched loaded production daemon'
  if grep -q '^bootout ' "$CA_ST/launchctl.log"; then fail 'takeback does not boot out the mismatched loaded production daemon'; fi
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the mismatched loaded production daemon stays loaded'
  [[ -f $plist && ! -L $plist ]] || fail 'the mismatched production plist stays'
  [[ -f $loader && ! -L $loader ]] || fail 'the mismatched production loader stays'
  [[ -f $conf && ! -L $conf ]] || fail 'the mismatched production config stays'
  ug_firewall_prod_loader_check || fail 'the preserved production loader matches the protected template'
  ug_firewall_prod_daemon_check || fail 'the preserved production plist matches the protected template'
  ug_firewall_prod_conf_check || fail 'the preserved production config matches'
  ug_firewall_prod_verify_rules || fail 'the preserved production anchor rules match'
  cfw_assert_preserved_record "$record" \
    'folder /opt/underground' \
    'pfconf /opt/underground/pf-production.conf' \
    'anchor com.apple/opt-underground-prod' \
    'pfloader /opt/underground/pf-load-production' \
    'pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist'
  /bin/rm -f "$CA_ST/firewall_prod_loaded_mismatch" || fail 'cannot clear the production mismatch marker'
  ca_root remove
  assert_eq 0 "$CA_RC" "production remove after clearing the mismatch succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'production remove after clearing the mismatch ends PASS'
  ca_assert_gone
}

t_51_29() {
  local before_record before_tree before_pf before_launch
  ca_fixture
  ca_load_config
  : >"$CA_ST/firewall_disabled" || fail 'cannot mark the firewall daemon disabled'
  ca_root install
  assert_eq 77 "$CA_RC" 'install with a disabled firewall daemon exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the disabled daemon refusal ends at firewall-loader'
  assert_contains 'LaunchDaemon underground.firewall is disabled in the system domain' "$(<"$CA_ERR")" 'the disabled daemon refusal names the daemon'
  if grep -Eq '^(enable|bootstrap|kickstart) ' "$CA_ST/launchctl.log"; then fail 'the disabled daemon refusal does not enable, bootstrap or kickstart'; fi
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the disabled daemon refusal leaves no daemon loaded'
  ca_assert_gone

  ca_fixture
  ca_load_config
  : >"$CA_ST/firewall_disabled_unreadable" || fail 'cannot mark launchd enablement unreadable'
  ca_root install
  assert_eq 77 "$CA_RC" 'install with unreadable enablement exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the unreadable enablement refusal ends at firewall-loader'
  assert_contains 'cannot verify system LaunchDaemon enablement for underground.firewall' "$(<"$CA_ERR")" 'the unreadable enablement refusal names the daemon'
  if grep -Eq '^(enable|bootstrap|kickstart) ' "$CA_ST/launchctl.log"; then fail 'the unreadable enablement refusal does not enable, bootstrap or kickstart'; fi
  [[ ! -e $CA_ST/firewall_loaded ]] || fail 'the unreadable enablement refusal leaves no daemon loaded'
  ca_assert_gone

  ca_fixture
  ca_load_config
  ca_root install
  assert_eq 0 "$CA_RC" "the baseline install succeeds ($(<"$CA_ERR"))"
  [[ -e $CA_ST/firewall_loaded ]] || fail 'the baseline install loads the firewall daemon'
  : >"$CA_ST/firewall_disabled" || fail 'cannot mark the loaded firewall daemon disabled'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'start check with a disabled firewall daemon exits unsafe'
  assert_contains 'LaunchDaemon underground.firewall is disabled in the system domain' "$(<"$CFW_ERR")" 'the disabled start check names the daemon'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the disabled start check says to restore the firewall'
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  ca_root install
  assert_eq 77 "$CA_RC" 'the rerun with a loaded disabled daemon exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the loaded disabled rerun ends at firewall-loader'
  assert_contains 'LaunchDaemon underground.firewall is disabled in the system domain' "$(<"$CA_ERR")" 'the loaded disabled rerun names the daemon'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the loaded disabled rerun leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the loaded disabled rerun leaves the installation unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the loaded disabled rerun leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq '^(enable|bootstrap|bootout|kickstart) '; then fail 'the loaded disabled rerun does not touch the daemon state'; fi
  [[ -e $CA_ST/firewall_loaded ]] || fail 'the loaded disabled rerun leaves the daemon loaded'
  ug_firewall_loader_check || fail 'the loaded disabled rerun leaves the loader intact'
  ug_firewall_daemon_check || fail 'the loaded disabled rerun leaves the plist intact'
  ug_firewall_verify || fail 'the loaded disabled rerun leaves the anchor intact'

  /bin/rm -f "$CA_ST/firewall_disabled" || fail 'cannot clear the disabled marker'
  : >"$CA_ST/firewall_disabled_unreadable" || fail 'cannot mark enablement unreadable'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'start check with unreadable enablement exits unsafe'
  assert_contains 'cannot verify system LaunchDaemon enablement for underground.firewall' "$(<"$CFW_ERR")" 'the unreadable start check names the daemon'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the unreadable start check says to restore the firewall'
  [[ -e $CA_ST/firewall_loaded ]] || fail 'the unreadable start check leaves the daemon loaded'

  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  : >"$CA_ST/firewall_disabled" || fail 'cannot mark the firewall daemon disabled for the source gate'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'the source-enabled preflight with a disabled daemon exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the disabled source preflight ends at preflight'
  assert_contains 'LaunchDaemon underground.firewall is disabled in the system domain' "$(<"$CA_ERR")" 'the disabled source preflight names the daemon'
  assert_contains 'restore firewall before exposure' "$(<"$CA_ERR")" 'the disabled source preflight says to restore the firewall'
  cfw_repair_state 'the disabled source preflight refusal' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  if grep -q '^enable ' "$CA_ST/launchctl.log"; then fail 'no step auto-enables the firewall daemon'; fi
}

t_51_30() {
  local before_record before_tree before_pf before_launch
  cfw_prod_entry_fixture
  : >"$CA_ST/firewall_prod_disabled" || fail 'cannot mark the production firewall daemon disabled'
  ca_root install
  assert_eq 77 "$CA_RC" 'production install with a disabled daemon exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the disabled production daemon refusal ends at firewall-loader'
  assert_contains 'LaunchDaemon underground.firewall-production is disabled in the system domain' "$(<"$CA_ERR")" 'the disabled production daemon refusal names the daemon'
  if grep -Eq '^(enable|bootstrap|kickstart) ' "$CA_ST/launchctl.log"; then fail 'the disabled production daemon refusal does not enable, bootstrap or kickstart'; fi
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the disabled production daemon refusal leaves no daemon loaded'
  ca_assert_gone
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the disabled production daemon refusal clears its anchor'

  cfw_prod_entry_fixture
  : >"$CA_ST/firewall_disabled_unreadable" || fail 'cannot mark launchd enablement unreadable'
  ca_root install
  assert_eq 77 "$CA_RC" 'production install with unreadable enablement exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the unreadable production enablement refusal ends at firewall-loader'
  assert_contains 'cannot verify system LaunchDaemon enablement for underground.firewall-production' "$(<"$CA_ERR")" 'the unreadable production enablement refusal names the daemon'
  if grep -Eq '^(enable|bootstrap|kickstart) ' "$CA_ST/launchctl.log"; then fail 'the unreadable production enablement refusal does not enable, bootstrap or kickstart'; fi
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the unreadable production enablement refusal leaves no daemon loaded'
  ca_assert_gone
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the unreadable production enablement refusal clears its anchor'

  cfw_prod_entry_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "the baseline production install succeeds ($(<"$CA_ERR"))"
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the baseline production install loads the daemon'
  : >"$CA_ST/firewall_prod_disabled" || fail 'cannot mark the loaded production daemon disabled'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'production start check with a disabled daemon exits unsafe'
  assert_contains 'LaunchDaemon underground.firewall-production is disabled in the system domain' "$(<"$CFW_ERR")" 'the disabled production start check names the daemon'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the disabled production start check says to restore the firewall'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root install
  assert_eq 77 "$CA_RC" 'the production rerun with a loaded disabled daemon exits unsafe'
  assert_eq 'FAIL firewall-loader' "$(tail -n 1 "$CA_OUT")" 'the loaded disabled production rerun ends at firewall-loader'
  assert_contains 'LaunchDaemon underground.firewall-production is disabled in the system domain' "$(<"$CA_ERR")" 'the loaded disabled production rerun names the daemon'
  cfw_repair_state 'the loaded disabled production rerun' "$before_record" "$before_tree" "$before_pf" "$before_launch"
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the loaded disabled production rerun leaves the daemon loaded'
  ug_firewall_prod_loader_check || fail 'the loaded disabled production rerun leaves the loader intact'
  ug_firewall_prod_daemon_check || fail 'the loaded disabled production rerun leaves the plist intact'
  ug_firewall_prod_conf_check || fail 'the loaded disabled production rerun leaves the config intact'
  ug_firewall_prod_verify_rules || fail 'the loaded disabled production rerun leaves the anchor intact'

  /bin/rm -f "$CA_ST/firewall_prod_disabled" || fail 'cannot clear the production disabled marker'
  : >"$CA_ST/firewall_disabled_unreadable" || fail 'cannot mark production enablement unreadable'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'production start check with unreadable enablement exits unsafe'
  assert_contains 'cannot verify system LaunchDaemon enablement for underground.firewall-production' "$(<"$CFW_ERR")" 'the unreadable production start check names the daemon'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the unreadable production start check says to restore the firewall'
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the unreadable production start check leaves the daemon loaded'
  if grep -q '^enable ' "$CA_ST/launchctl.log"; then fail 'no step auto-enables the production firewall daemon'; fi
}

t_51_31() {
  ca_fixture
  ca_load_config
  local calls=0 base spoof args truncated
  mkdir -p "$CA_T/fwbin" || fail 'cannot make the firewall print stub folder'
  cat >"$CA_T/fwbin/launchctl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >>"$CA_STATE/fw_print_calls"
[ "$1" = print ] && [ "$2" = system/underground.firewall ] || exit 2
cat "$CA_STATE/fw_print"
SH
  chmod 755 "$CA_T/fwbin/launchctl" || fail 'cannot make the firewall print stub executable'
  : >"$CA_ST/fw_print_calls"
  fw_put() { printf '%s\n' "$1" >"$CA_ST/fw_print" || fail 'cannot write the firewall print fixture'; }
  fw_expect() {
    local want="$1" what="$2" rc=0 saved="$PATH"
    calls=$((calls + 1))
    PATH=$CA_T/fwbin:$PATH
    ug_firewall_loaded_check >/dev/null 2>&1 || rc=$?
    PATH=$saved
    if [[ $want == accept ]]; then
      assert_eq 0 "$rc" "$what is accepted"
    else
      assert_eq 1 "$rc" "$what is refused"
    fi
  }
  fw_refuse() {
    local what="$1" old="$2" new="$3" text="$base"
    [[ $text == *"$old"* ]] || fail "the firewall print fixture lacks $what"
    fw_put "${text/$old/$new}"
    fw_expect refuse "$what"
  }
  base=$(printf '%s\n' \
    'system/underground.firewall = {' \
    $'\tevent triggers = {' \
    $'\t\tlabel => {' \
    $'\t\t\tstate = active' \
    $'\t\t}' \
    $'\t}' \
    $'\tactive count = 0' \
    $'\tmetadata = {}' \
    $'\tpath = /Library/LaunchDaemons/underground.firewall.plist' \
    $'\ttype = LaunchDaemon' \
    $'\tstate = waiting' \
    $'\tdomain = system' \
    $'\tpid = 4242' \
    $'\truns = 7' \
    $'\tlast exit code = 0' \
    $'\tprogram = /opt/underground/pf-load' \
    $'\targuments = {' \
    $'\t\t/opt/underground/pf-load' \
    $'\t\t--root' \
    $'\t\t/opt/underground' \
    $'\t}' \
    $'\tenvironment = {' \
    $'\t\tPATH => /usr/bin:/bin:/usr/sbin:/sbin' \
    $'\t\tNAME => {value}' \
    $'\t}' \
    $'\tresource coalition = {' \
    $'\t\ttype = resource' \
    $'\t\tid = 1234' \
    $'\t}' \
    $'\tnested = {' \
    $'\t\tstate = active' \
    $'\t\tpid = 9999' \
    $'\t\truns = 99' \
    $'\t\tprogram = /tmp/nested-program' \
    $'\t\tpath = /tmp/nested.plist' \
    $'\t}' \
    $'\tjetsam coalition = {' \
    $'\t\ttype = jetsam' \
    $'\t\tid = 5678' \
    $'\t}' \
    $'\tusername = root' \
    $'\tuid = 0' \
    '}')
  fw_put "$base"
  fw_expect accept 'the captured matching root firewall daemon'
  assert_eq 'print system/underground.firewall' "$(<"$CA_ST/fw_print_calls")" 'the isolated launchctl stub served the loaded job print'
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rlaunchd - "$CA_ST/fw_print" <<'RUBY' || fail 'UG::Launchd.parse does not keep the top-level job fields'
info = UG::Launchd.parse(File.read(ARGV.fetch(0)))
want = {
  'loaded' => true,
  'state' => 'waiting',
  'pid' => 4242,
  'runs' => 7,
  'last_exit' => 0,
  'program' => '/opt/underground/pf-load',
  'path' => '/Library/LaunchDaemons/underground.firewall.plist'
}
want.each { |key, value| abort "parse #{key}=#{info[key].inspect}" unless info[key] == value }
RUBY
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rlaunchd <<'RUBY' || fail 'UG::Launchd.parse mishandles flat braces or a malformed rooted output'
flat = UG::Launchd.parse("program = {}\nruns = 7\n")
abort "flat program/runs parse: #{flat.inspect}" unless flat['loaded'] == true && flat['program'] == '{}' && flat['runs'] == 7
broken = UG::Launchd.parse("system/underground.firewall = {\n\tstate = waiting\n")
abort "malformed rooted parse: #{broken.inspect}" unless broken['loaded'].nil? && broken['state'].nil?
RUBY
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rlaunchd <<'RUBY' || fail 'UG::Launchd.parse rejects rooted scalar braces or loses the program'
[
  "system/underground.firewall = {\n\tpid = 2025\n\tprogram = /tmp/{x}\n\tstate = running\n}\n",
  "system/underground.firewall = {\n\tprogram = /tmp/{x}\n\tstate = running\n\tpid = 2025\n}\n"
].each do |text|
  got = UG::Launchd.parse(text)
  abort "rooted brace parse: #{got.inspect}" unless got['loaded'] == true && got['pid'] == 2025 && got['state'] == 'running' && got['program'] == '/tmp/{x}'
end
RUBY
  fw_refuse 'changed top-level type' $'\ttype = LaunchDaemon\n' $'\ttype = LaunchAgent\n'
  fw_refuse 'changed top-level path' $'\tpath = /Library/LaunchDaemons/underground.firewall.plist\n' $'\tpath = /tmp/underground.firewall.plist\n'
  fw_refuse 'changed top-level program' $'\tprogram = /opt/underground/pf-load\n' $'\tprogram = /tmp/other-loader\n'
  fw_refuse 'changed top-level domain' $'\tdomain = system\n' $'\tdomain = gui/501\n'
  fw_refuse 'changed top-level argument value' $'\t\t/opt/underground\n' $'\t\t/tmp\n'
  fw_refuse 'an extra top-level argument' $'\t\t--root\n' $'\t\t--root\n\t\t--extra\n'
  fw_refuse 'changed top-level root user' $'\tusername = root\n' $'\tusername = nobody\n'
  fw_refuse 'changed top-level root uid' $'\tuid = 0\n' $'\tuid = 501\n'
  fw_refuse 'duplicated top-level type' $'\ttype = LaunchDaemon\n' $'\ttype = LaunchDaemon\n\ttype = LaunchDaemon\n'
  fw_refuse 'duplicated top-level path' $'\tpath = /Library/LaunchDaemons/underground.firewall.plist\n' $'\tpath = /Library/LaunchDaemons/underground.firewall.plist\n\tpath = /Library/LaunchDaemons/underground.firewall.plist\n'
  fw_refuse 'duplicated top-level program' $'\tprogram = /opt/underground/pf-load\n' $'\tprogram = /opt/underground/pf-load\n\tprogram = /opt/underground/pf-load\n'
  fw_refuse 'duplicated top-level domain' $'\tdomain = system\n' $'\tdomain = system\n\tdomain = system\n'
  fw_refuse 'duplicated top-level username' $'\tusername = root\n' $'\tusername = root\n\tusername = root\n'
  fw_refuse 'duplicated top-level uid' $'\tuid = 0\n' $'\tuid = 0\n\tuid = 0\n'
  args=$'\targuments = {\n\t\t/opt/underground/pf-load\n\t\t--root\n\t\t/opt/underground\n\t}\n'
  fw_refuse 'duplicated top-level arguments' "$args" "$args$args"
  truncated=${base%?}
  [[ $truncated != "$base" ]] || fail 'the firewall print fixture has no closing root'
  fw_put "$truncated"
  fw_expect refuse 'a truncated root brace'
  fw_refuse 'an unclosed nested coalition' $'\t\ttype = resource\n\t\tid = 1234\n\t}\n' $'\t\ttype = resource\n\t\tid = 1234\n'
  fw_refuse 'an extra closing brace' $'\tuid = 0\n}' $'\tuid = 0\n\t}\n}'
  spoof=$(printf '%s\n' \
    'system/underground.firewall = {' \
    $'\tactive count = 0' \
    $'\tspoof = {' \
    $'\t\tpath = /Library/LaunchDaemons/underground.firewall.plist' \
    $'\t\tprogram = /opt/underground/pf-load' \
    $'\t\ttype = LaunchDaemon' \
    $'\t\tdomain = system' \
    $'\t\tusername = root' \
    $'\t\tuid = 0' \
    $'\t\targuments = {' \
    $'\t\t\t/opt/underground/pf-load' \
    $'\t\t\t--root' \
    $'\t\t\t/opt/underground' \
    $'\t\t}' \
    $'\t}' \
    $'\tstate = waiting' \
    '}')
  fw_put "$spoof"
  fw_expect refuse 'a spoofed nested-only identity'
  assert_eq "$calls" "$(wc -l <"$CA_ST/fw_print_calls" | tr -d ' ')" 'the isolated matcher exercised launchctl once per fixture'
  if grep -qvxF 'print system/underground.firewall' "$CA_ST/fw_print_calls"; then fail 'the matcher used an unexpected launchctl request'; fi
}

cfw_conv_install_sync() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
}

cfw_conv_assert_refusal() {
  local needle=$1 what=$2 before_record before_tree before_pf before_launch
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root firewall-production
  assert_eq 77 "$CA_RC" "$what exits unsafe"
  assert_eq 'FAIL firewall-production' "$(tail -n 1 "$CA_OUT")" "$what ends with FAIL firewall-production"
  assert_contains "$needle" "$(<"$CA_ERR")" "$what names $needle"
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" "$what leaves the record unchanged"
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" "$what leaves the installation folder unchanged"
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" "$what leaves pf unchanged"
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail "$what touches no launchd job"; fi
}

cfw_conv_assert_test_policy() {
  local what=$1 before_record=$2 before_tree=$3 before_pf=$4 before_anchor=$5 test_conf=$CA_FS/opt/underground/pf.conf test_loader=$CA_FS/opt/underground/pf-load test_plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" "$what keeps the test record"
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" "$what keeps the test installation folder"
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" "$what keeps pf on the test policy"
  assert_eq "$before_anchor" "$(cfw_named_anchor_rules com.apple/opt-underground)" "$what keeps the test anchor rules"
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" "$what leaves no production anchor"
  [[ -f $test_conf && -f $test_loader && -f $test_plist ]] || fail "$what keeps the test firewall files"
  [[ -e $CA_ST/firewall_loaded ]] || fail "$what keeps the test firewall daemon loaded"
  [[ ! -e $CA_ST/firewall_prod_loaded ]] || fail "$what leaves no production daemon loaded"
  [[ ! -e $CA_FS/opt/underground/pf-production.conf && ! -e $CA_FS/opt/underground/pf-load-production ]] || fail "$what leaves no production files"
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail "$what leaves no production plist"
}

t_51_33() {
  cfw_conv_install_sync
  cfw_pf_drop com.apple/underground
  local rc=0 out=$CA_T/conv33.out err=$CA_T/conv33.err
  local sync_plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist
  local tools_plist=$CA_FS/Library/LaunchDaemons/underground.tools.plist host=$CA_FS/opt/underground/owner/host.yml
  local sync_sum tools_sum host_sum before_record before_launch rec sync_line tools_line line
  [[ -f $sync_plist && -f $tools_plist && -f $host ]] || fail 'the sync fixture installs its host and plists'
  sync_sum=$(ug_hash_file "$sync_plist") || fail 'cannot hash the sync plist'
  tools_sum=$(ug_hash_file "$tools_plist") || fail 'cannot hash the tools plist'
  host_sum=$(ug_hash_file "$host") || fail 'cannot hash host.yml'
  ca_cli --config "$CS_SYNC" --firewall-production --check >"$out" 2>"$err" || rc=$?
  assert_eq 64 "$rc" 'firewall-production combined with check exits usage'
  rc=0
  ca_cli --config "$CS_SYNC" --firewall-production --firewall-production >"$out" 2>"$err" || rc=$?
  assert_eq 64 "$rc" 'a repeated firewall-production flag exits usage'
  local sbin=$CA_T/conv33-sudo-bin tree=$CA_T/conv33-cli
  mkdir -p "$sbin" "$tree" || fail 'cannot make the conversion CLI fixture'
  cat >"$sbin/sudo" <<'SH'
#!/bin/bash
printf '%s\n' "$@" >"$CA_STATE/sudo.args"
cat >"$CA_STATE/stdin.tar"
printf 'PASS\n'
exit 0
SH
  chmod +x "$sbin/sudo" || fail 'cannot make the conversion sudo stand-in executable'
  ca_cli_copy "$tree/core" "$sbin:$CA_B"
  rc=0
  PATH="$sbin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin" "$tree/core/bin/ug-setup" --config "$CS_SYNC" --firewall-production >"$out" 2>"$err" || rc=$?
  assert_eq 0 "$rc" "firewall-production reaches the root part through sudo ($(<"$err"))"
  assert_eq 'firewall-production' "$(tail -n 1 "$CA_ST/sudo.args")" 'the root part gets firewall-production'
  assert_contains 'PASS' "$(<"$out")" 'the conversion CLI prints the root result'
  before_record=$(<"$CA_FS/opt/underground/record")
  assert_contains 'pfconf /opt/underground/pf.conf' "$before_record" 'the fixture starts with the test firewall record'
  sync_line=$(printf '%s\n' "$before_record" | awk '$1 == "syncagent" { print; exit }')
  tools_line=$(printf '%s\n' "$before_record" | awk '$1 == "toolsdaemon" { print; exit }')
  [[ -n $sync_line && -n $tools_line ]] || fail 'the sync fixture records its sync and tools jobs'
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root firewall-production
  assert_eq 0 "$CA_RC" "the firewall production conversion succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the conversion ends PASS'
  assert_contains 'firewall converted to production' "$(<"$CA_OUT")" 'the conversion prints its result'
  local expected conf loader plist
  expected=$(cfw_prod_rules_expected)
  conf=$CA_FS/opt/underground/pf-production.conf
  loader=$CA_FS/opt/underground/pf-load-production
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall-production.plist
  [[ -f $conf && ! -L $conf ]] || fail 'the production config is installed'
  assert_eq 444 "$(ug_mode_of "$conf")" 'the production config is mode 444'
  assert_eq "$expected" "$(<"$conf")" 'the production config holds the approved rules'
  [[ -f $loader && ! -L $loader ]] || fail 'the production loader is installed'
  assert_eq 555 "$(ug_mode_of "$loader")" 'the production loader is mode 555'
  assert_contains 'pf-production.conf' "$(<"$loader")" 'the production loader names its config'
  assert_contains 'mode=production' "$(<"$loader")" 'the production loader renders in production mode'
  [[ -f $plist && ! -L $plist ]] || fail 'the production plist is installed'
  assert_eq 644 "$(ug_mode_of "$plist")" 'the production plist is mode 644'
  assert_contains '<string>underground.firewall-production</string>' "$(<"$plist")" 'the production plist names its label'
  [[ ! -e $CA_FS/opt/underground/pf.conf && ! -e $CA_FS/opt/underground/pf-load && ! -e $CA_FS/Library/LaunchDaemons/underground.firewall.plist ]] || fail 'the test firewall files are removed'
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the production anchor holds the approved rules'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the test anchor is empty'
  if ug_pf_anchors | grep -qxF -- com.apple/opt-underground; then fail 'the cleared test anchor is not listed'; fi
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'no live anchor rules remain'
  [[ -e $CA_ST/firewall_prod_loaded && ! -e $CA_ST/firewall_loaded ]] || fail 'the production daemon is loaded and the test daemon is unloaded'
  grep -qx 'bootout system/underground.firewall' "$CA_ST/launchctl.log" || fail 'the conversion boots out the test firewall daemon'
  grep -q "bootstrap system $plist" "$CA_ST/launchctl.log" || fail 'the conversion bootstraps the production firewall daemon'
  grep -qx 'kickstart -k system/underground.firewall-production' "$CA_ST/launchctl.log" || fail 'the conversion kickstarts the production firewall daemon'
  if grep -Eq '^enable .*underground\.firewall-production' "$CA_ST/launchctl.log"; then fail 'the conversion does not auto-enable the production daemon'; fi
  rec=$(<"$CA_FS/opt/underground/record")
  assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/record")" 'the record keeps mode 444'
  assert_contains 'pfconf /opt/underground/pf-production.conf' "$rec" 'the record names the production config'
  assert_contains 'anchor com.apple/opt-underground-prod' "$rec" 'the record names the production anchor'
  assert_contains 'pfloader /opt/underground/pf-load-production' "$rec" 'the record names the production loader'
  assert_contains 'pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist' "$rec" 'the record names the production daemon'
  for line in 'pfconf /opt/underground/pf.conf' 'anchor com.apple/opt-underground' 'pfloader /opt/underground/pf-load' 'pfdaemon /Library/LaunchDaemons/underground.firewall.plist'; do
    if grep -qxF -- "$line" <<<"$rec"; then fail "the production record does not name the test line: $line"; fi
  done
  grep -qxF -- "$sync_line" <<<"$rec" || fail 'the conversion keeps the sync record line'
  grep -qxF -- "$tools_line" <<<"$rec" || fail 'the conversion keeps the tools record line'
  ug_record_load || fail 'the converted record loads'
  assert_eq production "$(ug_firewall_policy_mode)" 'the converted record selects production'
  ug_firewall_prod_conf_check || fail 'the production config matches'
  ug_firewall_prod_loader_check || fail 'the production loader matches'
  ug_firewall_prod_daemon_check || fail 'the production plist matches'
  ug_firewall_prod_loaded_check || fail 'the loaded production daemon matches'
  assert_eq "$sync_sum" "$(ug_hash_file "$sync_plist")" 'the conversion leaves the sync plist unchanged'
  assert_eq "$tools_sum" "$(ug_hash_file "$tools_plist")" 'the conversion leaves the tools plist unchanged'
  assert_eq "$host_sum" "$(ug_hash_file "$host")" 'the conversion leaves host.yml unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'underground\.(sources|tools)'; then fail 'the conversion touches no sync or tools job'; fi
}

t_51_34() {
  cfw_conv_install_sync
  cfw_pf_drop com.apple/underground
  ca_root firewall-production
  assert_eq 0 "$CA_RC" "the first conversion succeeds ($(<"$CA_ERR"))"
  local before_record before_tree before_pf before_launch before_pf_log
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  before_pf_log=$(wc -l <"$CA_ST/pfctl.log")
  ca_root firewall-production
  assert_eq 0 "$CA_RC" "the idempotent rerun succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the idempotent rerun ends PASS'
  assert_contains 'already production' "$(<"$CA_OUT")" 'the idempotent rerun reports already production'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the idempotent rerun leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the idempotent rerun leaves the folder unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the idempotent rerun leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail 'the idempotent rerun touches no launchd job'; fi
  if tail -n +"$((before_pf_log + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a'; then fail 'the idempotent rerun loads no anchor'; fi
}

t_51_35() {
  cfw_conv_install_sync
  local before_record before_tree before_pf before_launch live_rules
  live_rules=$(cfw_named_anchor_rules com.apple/underground)
  [[ -n $live_rules ]] || fail 'the fixture keeps the live anchor rules'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  ca_root firewall-production
  assert_eq 77 "$CA_RC" 'conversion with live anchor rules exits unsafe'
  assert_eq 'FAIL firewall-production' "$(tail -n 1 "$CA_OUT")" 'the live anchor refusal ends with FAIL firewall-production'
  assert_contains 'live anchor com.apple/underground still holds rules' "$(<"$CA_ERR")" 'the live anchor refusal names the anchor'
  assert_contains 'stop com.underground.agent-pf' "$(<"$CA_ERR")" 'the live anchor refusal names the old job'
  assert_contains 'sudo launchctl bootout system/com.underground.agent-pf' "$(<"$CA_ERR")" 'the live anchor refusal prints the stop command'
  assert_contains 'sudo pfctl -a com.apple/underground -F rules' "$(<"$CA_ERR")" 'the live anchor refusal prints the flush command'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the live anchor refusal leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the live anchor refusal leaves the folder unchanged'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the live anchor refusal leaves pf unchanged'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -Eq 'bootstrap|bootout|enable|kickstart'; then fail 'the live anchor refusal touches no launchd job'; fi
  [[ ! -e $CA_FS/opt/underground/pf-production.conf && ! -e $CA_FS/opt/underground/pf-load-production && ! -e $CA_FS/Library/LaunchDaemons/underground.firewall-production.plist ]] || fail 'the live anchor refusal creates no production files'
  cfw_pf_put com.apple/underground ''
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the live anchor is empty'
  ca_root firewall-production
  assert_eq 0 "$CA_RC" "conversion with an empty live anchor succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'conversion with an empty live anchor ends PASS'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the empty live anchor stays empty'
  if ug_pf_anchors | grep -qxF -- com.apple/underground; then fail 'the empty live anchor is cleared from the anchor list'; fi
  [[ -e $CA_ST/firewall_prod_loaded && ! -e $CA_ST/firewall_loaded ]] || fail 'the empty live anchor conversion swaps the firewall daemon'
}

t_51_36() {
  cfw_conv_install_sync
  cfw_pf_drop com.apple/underground
  local conf=$CA_FS/opt/underground/pf.conf loader=$CA_FS/opt/underground/pf-load plist=$CA_FS/Library/LaunchDaemons/underground.firewall.plist record=$CA_FS/opt/underground/record prod_conf=$CA_FS/opt/underground/pf-production.conf
  local original_conf original_loader original_plist original_record
  original_conf=$(<"$conf"); original_loader=$(<"$loader"); original_plist=$(<"$plist"); original_record=$(<"$record")
  chmod 644 "$conf" || fail 'cannot make the test config writable'
  printf 'pass in quick all\n' >>"$conf" || fail 'cannot tamper with the test config'
  chmod 444 "$conf" || fail 'cannot restore the test config mode'
  cfw_conv_assert_refusal 'test firewall config /opt/underground/pf.conf does not match' 'a tampered test config'
  chmod 644 "$conf" || fail 'cannot make the test config writable for restore'
  printf '%s' "$original_conf" >"$conf" || fail 'cannot restore the test config'
  chmod 444 "$conf" || fail 'cannot restore the test config mode'
  chmod 755 "$loader" || fail 'cannot make the test loader writable'
  printf 'changed\n' >"$loader" || fail 'cannot tamper with the test loader'
  chmod 555 "$loader" || fail 'cannot restore the test loader mode'
  cfw_conv_assert_refusal 'test firewall loader /opt/underground/pf-load does not match' 'a tampered test loader'
  chmod 755 "$loader" || fail 'cannot make the test loader writable for restore'
  printf '%s' "$original_loader" >"$loader" || fail 'cannot restore the test loader'
  chmod 555 "$loader" || fail 'cannot restore the test loader mode'
  chmod 644 "$plist" || fail 'cannot make the test plist writable'
  printf 'changed\n' >>"$plist" || fail 'cannot tamper with the test plist'
  cfw_conv_assert_refusal 'test firewall LaunchDaemon /Library/LaunchDaemons/underground.firewall.plist does not match' 'a tampered test plist'
  printf '%s' "$original_plist" >"$plist" || fail 'cannot restore the test plist'
  chmod 644 "$plist" || fail 'cannot restore the test plist mode'
  : >"$CA_ST/firewall_loaded_mismatch" || fail 'cannot mark the test daemon mismatch'
  cfw_conv_assert_refusal 'LaunchDaemon underground.firewall is not loaded or does not match' 'a loaded test daemon mismatch'
  /bin/rm -f "$CA_ST/firewall_loaded_mismatch" || fail 'cannot clear the test daemon mismatch'
  chmod 644 "$record" || fail 'cannot make the record writable'
  printf '%s\n' "$original_record" | sed '/^pfconf /d' >"$record" || fail 'cannot tamper with the record'
  chmod 444 "$record" || fail 'cannot restore the record mode'
  cfw_conv_assert_refusal 'record firewall lines are not a complete coexistence or production policy' 'an incomplete firewall record'
  chmod 644 "$record" || fail 'cannot make the record writable for restore'
  printf '%s' "$original_record" >"$record" || fail 'cannot restore the record'
  chmod 444 "$record" || fail 'cannot restore the record mode'
  printf 'not the production config\n' >"$prod_conf" || fail 'cannot write a mismatched production config'
  chmod 444 "$prod_conf" || fail 'cannot set the production config mode'
  cfw_conv_assert_refusal 'production firewall config /opt/underground/pf-production.conf exists but does not match' 'a mismatched production config'
  /bin/rm -f "$prod_conf" || fail 'cannot remove the mismatched production config'
  [[ -e $CA_ST/firewall_loaded && ! -e $CA_ST/firewall_prod_loaded ]] || fail 'the mismatch refusals leave the test daemon in place'
  assert_eq "$original_conf" "$(<"$conf")" 'the mismatch refusals end with the original test config'
  assert_eq "$original_loader" "$(<"$loader")" 'the mismatch refusals end with the original test loader'
  assert_eq "$original_plist" "$(<"$plist")" 'the mismatch refusals end with the original test plist'
  assert_eq "$original_record" "$(<"$record")" 'the mismatch refusals end with the original record'
}

t_51_37() {
  cfw_conv_install_sync
  cfw_pf_drop com.apple/underground
  local before_record before_tree before_pf before_anchor out=$CA_T/conv37.out err=$CA_T/conv37.err rc=0
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(<"$CA_ST/pf.json")
  before_anchor=$(cfw_named_anchor_rules com.apple/opt-underground)
  : >"$CA_ST/firewall_prod_kickstart_fail" || fail 'cannot mark the production kickstart failure'
  ca_root firewall-production
  assert_eq 77 "$CA_RC" 'a failed production kickstart exits unsafe'
  assert_eq 'FAIL firewall-production' "$(tail -n 1 "$CA_OUT")" 'the failed production kickstart ends with FAIL firewall-production'
  assert_contains 'launchctl kickstart of underground.firewall-production failed' "$(<"$CA_ERR")" 'the failed production kickstart is named'
  assert_contains 'taken back: production firewall; test firewall restored' "$(<"$CA_OUT")" 'the failed production kickstart takes back the conversion'
  cfw_conv_assert_test_policy 'the failed production kickstart' "$before_record" "$before_tree" "$before_pf" "$before_anchor"
  /bin/rm -f "$CA_ST/firewall_prod_kickstart_fail" || fail 'cannot clear the production kickstart failure'
  printf '1' >"$CA_ST/firewall_prod_run_exit" || fail 'cannot mark a failed production loader run'
  ca_root firewall-production
  assert_eq 77 "$CA_RC" 'a failed production loader run exits unsafe'
  assert_eq 'FAIL firewall-production' "$(tail -n 1 "$CA_OUT")" 'the failed production loader run ends with FAIL firewall-production'
  assert_contains 'the firewall loader run exited 1' "$(<"$CA_ERR")" 'the failed production loader run is named'
  assert_contains 'taken back: production firewall; test firewall restored' "$(<"$CA_OUT")" 'the failed production loader run takes back the conversion'
  cfw_conv_assert_test_policy 'the failed production loader run' "$before_record" "$before_tree" "$before_pf" "$before_anchor"
  /bin/rm -f "$CA_ST/firewall_prod_run_exit" || fail 'cannot clear the failed production loader run'
  ug_firewall_check_conf || fail 'the test firewall config is back after rollback'
  ug_firewall_loaded_check || fail 'the test firewall daemon matches after rollback'
  ug_firewall_verify || fail 'the test firewall anchor verifies after rollback'
  ug_firewall_system_daemon_boot_check "$ug_fw_loader_label" || fail 'the test firewall daemon stays enabled after rollback'
  ca_root firewall-production
  assert_eq 0 "$CA_RC" "the conversion succeeds after the rollbacks ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the conversion after the rollbacks ends PASS'
  assert_contains 'pfconf /opt/underground/pf-production.conf' "$(<"$CA_FS/opt/underground/record")" 'the retry records the production policy'
}

t_51_38() {
  cfw_conv_install_sync
  cfw_pf_drop com.apple/underground
  ca_root firewall-production
  assert_eq 0 "$CA_RC" "the conversion before the start check succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the conversion before the start check ends PASS'
  ug_record_load || fail 'the converted record loads'
  assert_eq production "$(ug_firewall_policy_mode)" 'the converted record selects the production policy'
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the services start check accepts the production policy ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "the production services start check is quiet: $(<"$CFW_ERR")"
  [[ ! -e $CA_FS/opt/underground/pf.conf && ! -e $CA_FS/opt/underground/pf-load && ! -e $CA_FS/Library/LaunchDaemons/underground.firewall.plist ]] || fail 'the start check sees only the production firewall files'
}

t_51_32() {
  ug_mktemp_dir
  local tree=$UG_TMPDIR/fw out order=$UG_TMPDIR/order err=$UG_TMPDIR/err rc=0 lib
  mkdir -p "$tree/bin" "$tree/lib" || fail 'cannot make the firewall tree'
  tree=$(cd "$tree" && pwd -P) || fail 'cannot resolve the firewall tree'
  cp "$UG_REPO_ROOT/core/bin/ug-firewall" "$tree/bin/ug-firewall" || fail 'cannot copy ug-firewall'
  for lib in base launchd firewall; do
    printf 'printf "%s\\n" >>%q\n' "$lib" "$order" >"$tree/lib/$lib.bash" ||
      fail "cannot write the $lib library"
  done
  printf 'ug_firewall_prod_rules() { printf "rules\\n"; }\n' >>"$tree/lib/firewall.bash" ||
    fail 'cannot define the rules stub'
  out=$(/bin/bash "$tree/bin/ug-firewall" policy 2>"$err") || rc=$?
  assert_eq 0 "$rc" "the firewall script succeeds ($(<"$err"))"
  assert_eq $'base\nlaunchd\nfirewall' "$(<"$order")" \
    'the firewall libraries are sourced in base, launchd, firewall order'
  assert_eq rules "$out" 'the firewall policy command calls the rules function'
  : >"$order" || fail 'cannot clear the source order log'
  /bin/rm -f "$tree/lib/firewall.bash" "$tree/lib/launchd.bash" || fail 'cannot remove the firewall libraries'
  rc=0
  out=$(/bin/bash "$tree/bin/ug-firewall" policy 2>"$err") || rc=$?
  assert_eq 70 "$rc" 'a missing firewall library exits 70'
  assert_contains "cannot read $tree/lib/firewall.bash" "$(<"$err")" 'the check order reads base, firewall, launchd'
  assert_eq '' "$(<"$order")" 'no library is sourced before all checks pass'
}
