sv_old_plist() {
  local path=$1 label=$2 keep=${3:-}
  mkdir -p "$(dirname "$path")"
  if [[ -n $keep ]]; then
    cat >"$path" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
  <key>KeepAlive</key>
  <true/>
</dict>
</plist>
XML
  else
    cat >"$path" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
</dict>
</plist>
XML
  fi
  chmod 644 "$path"
}

sv_sw_line() {
  [[ -f $SV_ST/launchctl.log ]] || return 1
  local line
  line=$(grep -n -x -F -- "$1" "$SV_ST/launchctl.log" | head -1 | cut -d: -f1)
  [[ -n $line ]] || return 1
  printf '%s\n' "$line"
}

sv_sw_old_fixture() {
  local plist=$1 label=$2 mode=${3:-at} state=${4:-loaded}
  sv_old_plist "$plist" "$label"
  mkdir -p "$SV_ST/loaded" "$SV_ST/mode"
  if [[ $state == loaded ]]; then
    : >"$SV_ST/loaded/$(printf '%s' "gui/501/$label" | tr '/.' '__')"
    printf '%s\n' "$mode" >"$SV_ST/mode/$(printf '%s' "gui/501/$label" | tr '/.' '__')"
  fi
}

t_50_30() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/print_error"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq 77 "$(sv_sw_field code)" 'an unreadable old service state is refused as unsafe'
  assert_eq switch-old "$(sv_sw_field id)" 'an unreadable old service state error id'
  assert_contains 'could not be read' "$(sv_sw_field message)" 'the refusal names the unreadable state'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'an unreadable old state changed nothing'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'an unreadable old state started the new service'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'an unreadable old state unloaded the old job'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'an unreadable old state changed launchd'
  fi
  [[ ! -s $SV_ST/sudo.log ]] || fail 'a gui old target used sudo'
}

t_50_31() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  local valid=$SV_T/old/valid.plist bad=$SV_T/old/bad.plist
  sv_old_plist "$valid" com.old.one
  cat >"$bad" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.old.other</string>
  <key>ProgramArguments</key>
  <array>
    <string>com.old.one</string>
  </array>
</dict>
</plist>
XML
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$bad" on one
  assert_eq 78 "$(sv_sw_field code)" 'a plist whose top-level label differs is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the wrong label error id'
  assert_contains 'label' "$(sv_sw_field message)" 'the wrong label refusal names the label'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the wrong label changed nothing'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'the wrong label changed launchd'
  fi
  local target
  for target in gui/com.old.one system/501/com.old.one user//com.old.one bad/com.old.one gui/0/com.old.one; do
    sv_sw_run --old "$target" "$valid" on one
    assert_eq 78 "$(sv_sw_field code)" "the invalid domain $target is refused"
    assert_eq switch-settings "$(sv_sw_field id)" "the invalid domain $target error id"
  done
  local fake=$SV_T/fakebin saved_path=$PATH
  mkdir -p "$fake"
  printf '#!/bin/sh\ntouch %s/fake-sudo-ran\nexit 0\n' "$SV_T" >"$fake/sudo"
  chmod 755 "$fake/sudo"
  : >"$SV_ST/sudo.log"
  PATH="$fake:$PATH"
  export PATH
  sv_sw_run --old system/com.old.one "$valid" on one
  PATH=$saved_path
  export PATH
  assert_eq 77 "$(sv_sw_field code)" 'a system old plist outside LaunchDaemons is refused as unsafe'
  assert_eq switch-old "$(sv_sw_field id)" 'the unsafe system plist error id'
  assert_contains 'LaunchDaemons' "$(sv_sw_field message)" 'the unsafe system plist refusal names the approved folder'
  [[ ! -e $SV_T/fake-sudo-ran ]] || fail 'the switch ran an untrusted sudo from PATH'
  [[ ! -s $SV_ST/sudo.log ]] || fail 'the switch ran sudo for an untrusted system plist'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the unsafe system plist changed nothing'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the unsafe system plist started the new service'
}

t_50_32() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/disable_old_fail"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq 77 "$(sv_sw_field code)" 'a failed old disable stops the switch'
  assert_eq switch-old "$(sv_sw_field id)" 'the failed old disable error id'
  assert_contains 'could not be disabled' "$(sv_sw_field message)" 'the failed old disable refusal names the disable'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the failed old disable changed nothing'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the failed old disable started the new service'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the failed old disable unloaded the old job'
  if grep -q -x -F -- 'bootout gui/501/com.old.one' "$SV_ST/launchctl.log"; then
    fail 'the old job was booted out after its disable failed'
  fi
  rm -f "$SV_ST/disable_old_fail"
  : >"$SV_ST/launchctl.log"
  printf '1\n' >"$SV_ST/bootout_delay"
  : >"$SV_ST/bootout_in_progress"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  rm -f "$SV_ST/bootout_delay" "$SV_ST/bootout_in_progress"
  assert_eq true "$(sv_sw_field ok)" "the switched service succeeds after disable works ($SV_SW_OUT)"
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the switched service is recorded on'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the switched service plist is missing'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the old job is still loaded after the switch'
  [[ -f $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the old job is not persistently disabled after the switch'
  local disable_line bootout_line enable_line bootstrap_line
  disable_line=$(sv_sw_line 'disable gui/501/com.old.one') || fail 'switch on did not disable the old job'
  bootout_line=$(sv_sw_line 'bootout gui/501/com.old.one') || fail 'switch on did not boot out the old job'
  [[ $disable_line -lt $bootout_line ]] || fail 'the old job was booted out before it was disabled'
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" off one
  assert_eq true "$(sv_sw_field ok)" "the switch off restores the old job ($SV_SW_OUT)"
  enable_line=$(sv_sw_line 'enable gui/501/com.old.one') || fail 'switch off did not enable the old job'
  bootstrap_line=$(sv_sw_line "bootstrap gui/501 $plist") || fail 'switch off did not bootstrap the old job'
  [[ $enable_line -lt $bootstrap_line ]] || fail 'the old job was bootstrapped before it was enabled'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the old job is not loaded after switch off'
  [[ ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the old job stays disabled after switch off'
}

t_50_33() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'at 01:02' owner)"
  local plist=$SV_T/old/old.plist state=$SV_OWNER_HOME/.local/state/underground/services/one.json
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq 124 "$(sv_sw_field code)" 'an at migration waits for a new scheduled run instead of mere loaded'
  assert_eq switch-timeout "$(sv_sw_field id)" 'the at migration timeout id'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the unproven at migration restored the off state'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the unproven at migration left the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the unproven at migration did not restore the old job'
  [[ ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the restored old job after the at timeout is disabled'
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_one"
  : >"$SV_ST/at_runs"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq true "$(sv_sw_field ok)" "an at migration succeeds after a new scheduled run ($SV_SW_OUT)"
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the at migration records the service on'
  [[ -f $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the at migration did not write the new plist'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the at migration left the old job loaded'
  [[ -f $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the at migration left the old job enabled'
  [[ -f $state ]] || fail 'the stub did not record the scheduled run for the at proof'
  sv_sw_old_fixture "$plist" com.old.one at
  rm -f "$SV_ST/disabled/gui_501_com_old_one"
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'on call' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq 2 "$(sv_sw_field code)" 'an on call old migration is refused on'
  assert_eq switch-unsupported "$(sv_sw_field id)" 'the on call migration refusal id on'
  assert_contains 'on-call' "$(sv_sw_field message)" 'the on call refusal says it is on-call'
  assert_contains 'not a launchd job' "$(sv_sw_field message)" 'the on call refusal says it is not a launchd job'
  assert_contains 'without --old' "$(sv_sw_field action)" 'the on call refusal suggests no hand migration'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the refused on call migration changed nothing'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the refused on call migration unloaded the old job'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the refused on call migration wrote a plist'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'the refused on call migration changed launchd'
  fi
  sv_sw_run on one
  assert_eq true "$(sv_sw_field ok)" "the on call service switches on without --old ($SV_SW_OUT)"
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" off one
  assert_eq 2 "$(sv_sw_field code)" 'an on call old migration is refused off'
  assert_eq switch-unsupported "$(sv_sw_field id)" 'the on call migration refusal id off'
  assert_contains 'not a launchd job' "$(sv_sw_field message)" 'the off refusal says it is not a launchd job'
  assert_contains 'without --old' "$(sv_sw_field action)" 'the off refusal suggests no hand migration'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the refused on call off left the service on'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the refused on call off unloaded the old job'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'the refused on call off changed launchd'
  fi
  assert_eq true "$(sv_runtime_item "$SV_STORE/services.json" one | sv_jget enabled)" 'the refused on call off kept the service enabled in the runtime manifest'
}

t_50_34() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/bootout_old_fail"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq 77 "$(sv_sw_field code)" 'a failed old bootout stops the switch'
  assert_eq switch-old "$(sv_sw_field id)" 'the failed old bootout error id'
  assert_contains 'could not be stopped' "$(sv_sw_field message)" 'the failed old bootout refusal names the stop'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the failed old bootout left the new service off'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the failed old bootout lost the old job'
  [[ ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the failed old bootout left the old job persistently disabled'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the failed old bootout started the new service'
  if grep -q -E '^bootstrap .*underground\.svc\.one' "$SV_ST/launchctl.log"; then
    fail 'the new service was bootstrapped while the old job could not be proven stopped'
  fi
  rm -f "$SV_ST/bootout_old_fail"
  : >"$SV_ST/noruns"
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" on one
  assert_eq 124 "$(sv_sw_field code)" 'a failed new proof rolls back to the old job'
  assert_eq switch-timeout "$(sv_sw_field id)" 'the failed new proof error id'
  assert_contains 'old service was restored' "$(sv_sw_field action)" 'the failed new proof reports the old service restored'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the failed new proof restored the off state'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the failed new proof left the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the failed new proof did not restore the old job'
  [[ ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the restored old job stays disabled'
  sv_sw_line "bootstrap gui/501 $plist" >/dev/null || fail 'the failed new proof did not bootstrap the old job again'
}
