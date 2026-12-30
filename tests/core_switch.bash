sv_old_plist() {
  local path=$1 label=$2 keep=${3:-} mode=${4:-}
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
  elif [[ $mode == at ]]; then
    cat >"$path" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$label</string>
  <key>StartCalendarInterval</key>
  <dict>
    <key>Hour</key>
    <integer>1</integer>
    <key>Minute</key>
    <integer>2</integer>
  </dict>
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
  sv_old_plist "$plist" "$label" '' "$mode"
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
  sv_proof_fixture one
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/print_error"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_proof_fixture one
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
  sv_sw_run --old gui/501/com.old.one "$bad" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq 78 "$(sv_sw_field code)" 'a plist whose top-level label differs is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the wrong label error id'
  assert_contains 'label' "$(sv_sw_field message)" 'the wrong label refusal names the label'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the wrong label changed nothing'
  if grep -q -E '^(disable|bootout|bootstrap) ' "$SV_ST/launchctl.log"; then
    fail 'the wrong label changed launchd'
  fi
  local target
  for target in gui/com.old.one system/501/com.old.one user//com.old.one bad/com.old.one gui/0/com.old.one; do
    sv_sw_run --old "$target" "$valid" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_sw_run --old system/com.old.one "$valid" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_proof_fixture one
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/disable_old_fail"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" off one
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
  sv_proof_fixture one
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq 124 "$(sv_sw_field code)" 'an at migration waits for a new scheduled run instead of mere loaded'
  assert_eq switch-timeout "$(sv_sw_field id)" 'the at migration timeout id'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the unproven at migration restored the off state'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the unproven at migration left the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the unproven at migration did not restore the old job'
  [[ ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the restored old job after the at timeout is disabled'
  printf 'move2\n' >"$SV_ST/proof_receipt_move"
  SV_PROOF_FLAGS=(--resource "$SV_PROOF_RES" --receipt "$SV_PROOF_REC" --move-id move2)
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_one"
  : >"$SV_ST/at_runs"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" off one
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
  sv_proof_fixture one
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/bootout_old_fail"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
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
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq 124 "$(sv_sw_field code)" 'a failed new proof rolls back to the old job'
  assert_eq switch-timeout "$(sv_sw_field id)" 'the failed new proof error id'
  assert_contains 'old service was restored' "$(sv_sw_field action)" 'the failed new proof reports the old service restored'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the failed new proof restored the off state'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the failed new proof left the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the failed new proof did not restore the old job'
  [[ ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the restored old job stays disabled'
  sv_sw_line "bootstrap gui/501 $plist" >/dev/null || fail 'the failed new proof did not bootstrap the old job again'
}

sw54_reset_off() {
  local uid
  uid=$(id -u)
  sv_sw_old_fixture "$SV_T/old/old.plist" com.old.one at
  rm -f "$SV_ST/disabled/gui_501_com_old_one"
  rm -f "$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist"
  rm -f "$SV_ST/loaded/user_${uid}_underground_svc_one" "$SV_ST/mode/user_${uid}_underground_svc_one" \
    "$SV_ST/disabled/user_${uid}_underground_svc_one"
  rm -f "$SV_OWNER_HOME/.local/state/underground/services/one.json"
  rm -f "$SV_DATA/services.switch.json" "$SV_DATA/services.state.json" "$SV_DATA/services.applied.json"
  cp "$SV_T/state.off" "$SV_DATA/services.state.json"
  cp "$SV_T/applied.off" "$SV_DATA/services.applied.json"
  chmod 600 "$SV_DATA/services.state.json" "$SV_DATA/services.applied.json"
}

sw54_reset_on() {
  rm -f "$SV_DATA/services.state.json" "$SV_DATA/services.applied.json"
  cp "$SV_T/state.on" "$SV_DATA/services.state.json"
  cp "$SV_T/applied.on" "$SV_DATA/services.applied.json"
  chmod 600 "$SV_DATA/services.state.json" "$SV_DATA/services.applied.json"
}

sw54_refuse() {
  local label=$1 file=$2 action=$3
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/sudo.log"
  sv_sw_run --old gui/501/com.old.one "$SV_T/old/old.plist" "${SV_PROOF_FLAGS[@]}" "$action" one
  assert_eq 77 "$(sv_sw_field code)" "$label is refused as unsafe"
  assert_eq services-unsafe "$(sv_sw_field id)" "$label refusal id"
  assert_contains "$file" "$(sv_sw_field message)" "$label refusal names the file"
  assert_contains "$file" "$(sv_sw_field action)" "$label refusal action names the file"
  if grep -q -E '^(disable|bootout|bootstrap|enable) ' "$SV_ST/launchctl.log"; then
    fail "$label changed launchd"
  fi
  [[ ! -s $SV_ST/sudo.log ]] || fail "$label used sudo"
}

t_50_54() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local state=$SV_DATA/services.state.json applied=$SV_DATA/services.applied.json
  local plist=$SV_T/old/old.plist new_plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local old_loaded=$SV_ST/loaded/gui_501_com_old_one old_disabled=$SV_ST/disabled/gui_501_com_old_one
  local uid new_loaded
  uid=$(id -u)
  new_loaded=$SV_ST/loaded/user_${uid}_underground_svc_one
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  sv_proof_fixture one
  cp "$state" "$SV_T/state.off"
  cp "$applied" "$SV_T/applied.off"
  chmod 600 "$SV_T/state.off" "$SV_T/applied.off"

  sw54_reset_off
  rm -f "$state" "$applied"
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "missing fresh state files allow switch on ($SV_SW_OUT)"
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$state")" 'fresh switch on records one enabled'
  [[ -f $new_plist ]] || fail 'fresh switch on did not write the new plist'
  [[ ! -e $old_loaded && -f $old_disabled ]] || fail 'fresh switch on did not replace the old job'

  local sb=(
    '{not json'
    '{"format":2,"enabled":[]}'
    '{"format":1,"enabled":["Bad Name"]}'
  )
  local ab=(
    '{not json'
    '{"format":2,"commit":"'"$SV_COMMIT"'","jobs":{},"routes":[]}'
    '{"format":1,"commit":"'"$SV_COMMIT"'","jobs":{"one":"bad"},"routes":[]}'
  )
  local i
  for i in "${!sb[@]}"; do
    sw54_reset_off
    printf '%s\n' "${sb[i]}" >"$state"
    chmod 600 "$state"
    cp "$state" "$SV_T/state.before"
    cp "$applied" "$SV_T/applied.before"
    sw54_refuse "on state case $((i + 1))" services.state.json on
    cmp -s "$state" "$SV_T/state.before" || fail "on state case $((i + 1)) changed the state file"
    cmp -s "$applied" "$SV_T/applied.before" || fail "on state case $((i + 1)) changed the applied file"
    [[ ! -e $new_plist ]] || fail "on state case $((i + 1)) started the new service"
    [[ -f $old_loaded && ! -e $old_disabled ]] || fail "on state case $((i + 1)) changed the old job"
    [[ ! -e $SV_DATA/services.switch.json ]] || fail "on state case $((i + 1)) recorded a switch"
  done
  sw54_reset_off
  cp "$state" "$SV_T/state.before"
  cp "$applied" "$SV_T/applied.before"
  chmod 000 "$state"
  sw54_refuse 'on unreadable state' services.state.json on
  assert_eq 0 "$(stat -f '%Lp' "$state")" 'unreadable switch state kept its mode'
  chmod 600 "$state"
  cmp -s "$state" "$SV_T/state.before" || fail 'on unreadable state changed the state file'
  cmp -s "$applied" "$SV_T/applied.before" || fail 'on unreadable state changed the applied file'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled && ! -e $SV_DATA/services.switch.json ]] ||
    fail 'on unreadable state changed the services'
  sw54_reset_off
  cp "$state" "$SV_T/state.link"
  cp "$applied" "$SV_T/applied.before"
  rm -f "$state"
  ln -s "$SV_T/state.link" "$state"
  sw54_refuse 'on symlink state' services.state.json on
  [[ -L $state && $(readlink "$state") == "$SV_T/state.link" ]] || fail 'on symlink state was replaced on refusal'
  cmp -s "$applied" "$SV_T/applied.before" || fail 'on symlink state changed the applied file'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled && ! -e $SV_DATA/services.switch.json ]] ||
    fail 'on symlink state changed the services'

  for i in "${!ab[@]}"; do
    sw54_reset_off
    printf '%s\n' "${ab[i]}" >"$applied"
    chmod 600 "$applied"
    cp "$state" "$SV_T/state.before"
    cp "$applied" "$SV_T/applied.before"
    sw54_refuse "on applied case $((i + 1))" services.applied.json on
    cmp -s "$state" "$SV_T/state.before" || fail "on applied case $((i + 1)) changed the state file"
    cmp -s "$applied" "$SV_T/applied.before" || fail "on applied case $((i + 1)) changed the applied file"
    [[ ! -e $new_plist ]] || fail "on applied case $((i + 1)) started the new service"
    [[ -f $old_loaded && ! -e $old_disabled ]] || fail "on applied case $((i + 1)) changed the old job"
    [[ ! -e $SV_DATA/services.switch.json ]] || fail "on applied case $((i + 1)) recorded a switch"
  done
  sw54_reset_off
  cp "$state" "$SV_T/state.before"
  cp "$applied" "$SV_T/applied.before"
  chmod 000 "$applied"
  sw54_refuse 'on unreadable applied' services.applied.json on
  assert_eq 0 "$(stat -f '%Lp' "$applied")" 'unreadable switch applied kept its mode'
  chmod 600 "$applied"
  cmp -s "$state" "$SV_T/state.before" || fail 'on unreadable applied changed the state file'
  cmp -s "$applied" "$SV_T/applied.before" || fail 'on unreadable applied changed the applied file'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled && ! -e $SV_DATA/services.switch.json ]] ||
    fail 'on unreadable applied changed the services'
  sw54_reset_off
  cp "$state" "$SV_T/state.before"
  cp "$applied" "$SV_T/applied.link"
  rm -f "$applied"
  ln -s "$SV_T/applied.link" "$applied"
  sw54_refuse 'on symlink applied' services.applied.json on
  [[ -L $applied && $(readlink "$applied") == "$SV_T/applied.link" ]] || fail 'on symlink applied was replaced on refusal'
  cmp -s "$state" "$SV_T/state.before" || fail 'on symlink applied changed the state file'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled && ! -e $SV_DATA/services.switch.json ]] ||
    fail 'on symlink applied changed the services'

  sw54_reset_off
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "valid files recover the switch on ($SV_SW_OUT)"
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$state")" 'recovered switch on records one enabled'
  [[ -f $new_plist && -e $new_loaded && ! -e $old_loaded && -f $old_disabled ]] ||
    fail 'recovered switch on did not replace the old job'
  cp "$state" "$SV_T/state.on"
  cp "$applied" "$SV_T/applied.on"
  cp "$SV_DATA/services.switch.json" "$SV_T/switch.keep"
  chmod 600 "$SV_T/state.on" "$SV_T/applied.on" "$SV_T/switch.keep"

  for i in "${!sb[@]}"; do
    sw54_reset_on
    printf '%s\n' "${sb[i]}" >"$state"
    chmod 600 "$state"
    cp "$state" "$SV_T/state.before"
    cp "$applied" "$SV_T/applied.before"
    sw54_refuse "off state case $((i + 1))" services.state.json off
    cmp -s "$state" "$SV_T/state.before" || fail "off state case $((i + 1)) changed the state file"
    cmp -s "$applied" "$SV_T/applied.before" || fail "off state case $((i + 1)) changed the applied file"
    [[ -e $new_plist && -f $new_loaded && ! -e $old_loaded && -f $old_disabled ]] ||
      fail "off state case $((i + 1)) changed the jobs"
    cmp -s "$SV_DATA/services.switch.json" "$SV_T/switch.keep" || fail "off state case $((i + 1)) recorded a switch"
  done

  for i in "${!ab[@]}"; do
    sw54_reset_on
    printf '%s\n' "${ab[i]}" >"$applied"
    chmod 600 "$applied"
    cp "$state" "$SV_T/state.before"
    cp "$applied" "$SV_T/applied.before"
    sw54_refuse "off applied case $((i + 1))" services.applied.json off
    cmp -s "$state" "$SV_T/state.before" || fail "off applied case $((i + 1)) changed the state file"
    cmp -s "$applied" "$SV_T/applied.before" || fail "off applied case $((i + 1)) changed the applied file"
    [[ -e $new_plist && -f $new_loaded && ! -e $old_loaded && -f $old_disabled ]] ||
      fail "off applied case $((i + 1)) changed the jobs"
    cmp -s "$SV_DATA/services.switch.json" "$SV_T/switch.keep" || fail "off applied case $((i + 1)) recorded a switch"
  done

  sw54_reset_on
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" off one
  assert_eq true "$(sv_sw_field ok)" "valid files recover the switch off ($SV_SW_OUT)"
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$state")" 'recovered switch off clears the enabled state'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'recovered switch off did not restore the old job'
}

sw58_json() {
  /usr/bin/ruby -rjson -e 'puts JSON.generate(ARGV)' "$@"
}

sw58_boundary_line() {
  [[ -f $SW58_BOUNDARY ]] || return 1
  local line
  line=$(grep -n -x -F -- "$(sw58_json "$@")" "$SW58_BOUNDARY" | head -1 | cut -d: -f1)
  [[ -n $line ]] || return 1
  printf '%s\n' "$line"
}

sw58_assert_fixed() {
  local bad
  bad=$(/usr/bin/ruby -rjson -e '
    bad = []
    File.readlines(ARGV[0]).each do |line|
      argv = JSON.parse(line)
      next if argv[0] == "/usr/bin/plutil"
      next if argv[0] == "/usr/bin/sudo" && argv[1] == "/bin/launchctl"
      bad << argv
    end
    bad.each { |argv| puts argv.join(" ") }
    exit(bad.empty? ? 0 : 1)
  ' "$SW58_BOUNDARY") || fail "$1: unfixed command argv: $bad"
}

sw58_no_boundary_sudo() {
  if [[ -s $SW58_BOUNDARY ]] && grep -q -F -- '"/usr/bin/sudo"' "$SW58_BOUNDARY"; then
    fail "$1"
  fi
}

sw58_no_boundary_cmd() {
  local cmd=$1 what=$2
  if [[ -s $SW58_BOUNDARY ]] && grep -q -F -- "\"$cmd\"" "$SW58_BOUNDARY"; then
    fail "$what"
  fi
}

sw58_no_mutation() {
  local what=$1
  if [[ -s $SV_ST/launchctl.log ]] && grep -q -E '^(disable|bootout|bootstrap|enable) ' "$SV_ST/launchctl.log"; then
    fail "$what changed launchd: $(<"$SV_ST/launchctl.log")"
  fi
  if [[ -s $SW58_BOUNDARY ]] && grep -q -E '"(disable|bootout|bootstrap|enable)"' "$SW58_BOUNDARY"; then
    fail "$what issued an old migration command"
  fi
}

sw58_enabled() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json"
}

sw58_receipt_summary() {
  /usr/bin/ruby -rjson -e 'lines=File.readlines(ARGV[0]); rec=lines.length==1 ? (JSON.parse(lines[0]) rescue {}) : {}; puts "#{lines.length}|#{rec.is_a?(Hash) ? rec["service"] : nil}|#{rec.is_a?(Hash) ? rec["move_id"] : nil}"' "$SW58_RECEIPT"
}

sw58_write_runner() {
  cat >"$SV_T/sw58.rb" <<'RUBY'
require 'json'
require 'etc'
require 'switch'
require File.join(ENV.fetch('UG_REPO_ROOT'), 'migrate/handover')

class SW58Stat
  def initialize(kind, uid, mode, size = 128)
    @dir = kind == :dir
    @file = kind == :file
    @uid = uid
    @mode = mode
    @size = size
  end
  attr_reader :uid, :mode, :size
  def directory?; @dir; end
  def file?; @file; end
  def symlink?; false; end
  def dev; 1; end
  def ino; 1; end
  def nlink; 1; end
end

SYNTH_OLD_PLIST = '/Library/LaunchDaemons/com.old.one.plist'.freeze
synthetic = {
  '/Library' => SW58Stat.new(:dir, ENV.fetch('SW58_UP_UID', '0').to_i, ENV.fetch('SW58_UP_MODE', '0755').to_i(8)),
  '/Library/LaunchDaemons' => SW58Stat.new(:dir, ENV.fetch('SW58_DIR_UID', '0').to_i, ENV.fetch('SW58_DIR_MODE', '0755').to_i(8)),
  SYNTH_OLD_PLIST => SW58Stat.new(:file, ENV.fetch('SW58_FILE_UID', '0').to_i, ENV.fetch('SW58_FILE_MODE', '0644').to_i(8))
}
real_lstat = UG::Files.method(:lstat)
UG::Files.define_singleton_method(:lstat) do |path, *missing|
  synthetic[path.to_s] || real_lstat.call(path, *missing)
end

class SW58Status
  def initialize(ok); @ok = ok; end
  def success?; @ok; end
end

module SW58Boundary
  def sw58_exec(argv)
    out = nil
    status = nil
    begin
      IO.popen(argv, err: [:child, :out]) { |io| out = io.read }
      status = $?
    rescue SystemCallError
      return [false, '', nil]
    end
    [status ? status.success? : false, out.to_s, status]
  end

  def sw58_system_launchctl(args)
    args = args.map(&:to_s)
    if args[0] == 'print' && args.length == 2 && args[1].start_with?('system/')
      key = args[1].tr('/.', '__')
      loaded = File.join(ENV.fetch('SV_ST'), 'loaded', key)
      body = ENV['SW58_PRINT_FILE']
      if File.file?(loaded) && body && File.file?(body)
        return [true, File.binread(body), nil]
      end
    end
    mapped = args.map { |arg| arg == SYNTH_OLD_PLIST ? ENV.fetch('SW58_REAL_PLIST') : arg }
    sw58_exec([File.join(ENV.fetch('SV_B'), 'launchctl'), *mapped])
  end

  def capture(argv)
    args = argv.map(&:to_s)
    return super(argv) if args[0] == 'launchctl'
    File.open(ENV.fetch('SW58_BOUNDARY'), 'a') { |file| file.puts(JSON.generate(args)) }
    if args[0] == '/usr/bin/sudo' && args[1] == '/bin/launchctl'
      return sw58_system_launchctl(args[2..-1])
    end
    if args[0] == '/usr/bin/plutil'
      mapped = args.map { |arg| arg == SYNTH_OLD_PLIST ? ENV.fetch('SW58_REAL_PLIST') : arg }
      return sw58_exec(mapped)
    end
    if args[0] == File.join(ENV.fetch('SV_B'), 'launchctl')
      return sw58_system_launchctl(args[1..-1])
    end
    [false, '', SW58Status.new(false)]
  end
end
class << UG::Launchd
  prepend SW58Boundary
end

module SW58ReceiptTrigger
  def job_status(name, commit = nil)
    result = super
    if ENV['SW58_RECEIPT_TRIGGER'] == '1' && ENV['SW58_RECEIPT'] && !File.exist?(ENV.fetch('SW58_TRIGGER_MARK'))
      File.open(ENV.fetch('SW58_TRIGGER_MARK'), 'w') {}
      File.open(ENV.fetch('SW58_RECEIPT'), 'a') do |file|
        file.puts JSON.generate('service' => name, 'move_id' => ENV.fetch('SW58_MOVE_ID'))
      end
    end
    result
  end
end
UG::Services::Engine.prepend(SW58ReceiptTrigger)

cfg = UG.config(ENV.fetch('SV_T') + '/host.yml')
sw = UG::Handover.new(cfg)
sw.wait = 1
args = ARGV.dup
begin
  while args.first && args.first.start_with?('--')
    opt = args.shift
    val = args.shift
    case opt
    when '--old' then sw.old_target = val
    when '--old-plist' then sw.old_plist = val
    when '--resource' then sw.resource = val
    when '--receipt' then sw.receipt = val
    when '--move-id' then sw.move_id = val
    else raise ArgumentError, "unknown option #{opt}"
    end
  end
  action = args.shift
  result = case action
           when 'on' then sw.on(args[0])
           when 'off' then sw.off(args[0])
           else sw.switch.status
           end
  puts JSON.generate('ok' => true, 'result' => result)
rescue UG::Error => e
  puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'message' => e.message, 'action' => e.action.to_s)
end
RUBY
}

sw58_meta_reset() {
  export SW58_FILE_UID=0 SW58_FILE_MODE=0644 SW58_DIR_UID=0 SW58_DIR_MODE=0755 SW58_UP_UID=0 SW58_UP_MODE=0755
  export SW58_REAL_PLIST=$SW58_REAL SW58_PRINT_FILE=$SV_T/old/print.waiting
  unset SW58_RECEIPT_TRIGGER
}

sw58_prepare() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  mkdir -p "$SV_T/old"
  SW58_OLD_TARGET=system/com.old.one
  SW58_PLIST=/Library/LaunchDaemons/com.old.one.plist
  SW58_REAL=$SV_T/old/com.old.one.plist
  SW58_BAD=$SV_T/old/com.old.bad.plist
  SW58_RESOURCE=$SV_T/old/resource.lock
  SW58_RECEIPT=$SV_T/old/receipt.jsonl
  SW58_BOUNDARY=$SV_T/old/boundary.jsonl
  SW58_TRIGGER_MARK=$SV_T/old/receipt.triggered
  sv_old_plist "$SW58_REAL" com.old.one
  sv_old_plist "$SW58_BAD" com.old.other
  printf '\tstate = waiting\n' >"$SV_T/old/print.waiting"
  printf '\tstate = not running\n' >"$SV_T/old/print.idle"
  printf '\tstate = loaded\n' >"$SV_T/old/print.malformed"
  : >"$SW58_RESOURCE"
  chmod 644 "$SW58_RESOURCE"
  : >"$SW58_RECEIPT"
  chmod 600 "$SW58_RECEIPT"
  printf '%s\n' "$SW58_RECEIPT" >"$SV_ST/proof_receipt_path"
  printf 'one\n' >"$SV_ST/proof_receipt_service"
  printf 'move1\n' >"$SV_ST/proof_receipt_move"
  printf 'fresh\n' >"$SV_ST/proof_receipt_new"
  printf 'fresh\n' >"$SV_ST/proof_receipt_old"
  mkdir -p "$SV_ST/loaded" "$SV_ST/mode"
  : >"$SV_ST/loaded/system_com_old_one"
  printf 'waiting\n' >"$SV_ST/mode/system_com_old_one"
  export SW58_OLD_TARGET SW58_PLIST SW58_REAL SW58_BAD SW58_RESOURCE SW58_RECEIPT
  export SW58_BOUNDARY SW58_TRIGGER_MARK
  sw58_meta_reset
  sw58_write_runner
}

sw58_run() {
  : >"$SW58_BOUNDARY"
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/sudo.log"
  SV_SW_OUT=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/sw58.rb" "$@" 2>"$SV_T/sw58.err") || { SV_SW_RC=$?; SV_SW_OUT=''; return 0; }
  SV_SW_RC=0
}

t_50_58() {
  sw58_prepare
  local uid new_loaded new_plist old_loaded=$SV_ST/loaded/system_com_old_one old_disabled=$SV_ST/disabled/system_com_old_one
  uid=$(id -u)
  new_loaded=$SV_ST/loaded/user_${uid}_underground_svc_one
  new_plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist

  sw58_meta_reset
  sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --receipt "$SW58_RECEIPT" --move-id move1 on one
  assert_eq 77 "$(sv_sw_field code)" 'a system old target without --resource is refused'
  assert_eq switch-resource "$(sv_sw_field id)" 'the missing system resource error id'
  assert_eq 'resource state could not be read' "$(sv_sw_field message)" 'the missing system resource refusal names the unreadable state'
  assert_eq 'check the resource' "$(sv_sw_field action)" 'the missing system resource refusal names check the resource'
  sw58_boundary_line /usr/bin/plutil -extract Label raw -o - "$SW58_PLIST" >/dev/null ||
    fail 'the missing system resource refusal did not validate the plist first'
  sw58_no_boundary_sudo 'the missing system resource refusal ran a system command'
  sw58_no_mutation 'the missing system resource refusal'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the missing system resource refusal started launchctl'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'the missing system resource refusal changed the services'
  assert_eq '' "$(sw58_enabled)" 'the missing system resource refusal left the service off'
  [[ ! -s $SW58_RECEIPT ]] || fail 'the missing system resource refusal wrote the receipt'

  local case_name
  for case_name in file_mode file_uid dir_mode; do
    sw58_meta_reset
    case $case_name in
      file_mode) export SW58_FILE_MODE=0664 ;;
      file_uid) export SW58_FILE_UID=501 ;;
      dir_mode) export SW58_DIR_MODE=0777 ;;
    esac
    sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --resource "$SW58_RESOURCE" --receipt "$SW58_RECEIPT" --move-id move1 on one
    assert_eq 77 "$(sv_sw_field code)" "unsafe system metadata $case_name is refused"
    assert_eq switch-old "$(sv_sw_field id)" "the unsafe system metadata $case_name error id"
    case $case_name in
      dir_mode) assert_contains 'folder is not safe for root' "$(sv_sw_field message)" 'the unsafe system folder refusal names the folder' ;;
      *) assert_contains 'not owned by root or is writable' "$(sv_sw_field message)" 'the unsafe system file refusal names the owner or mode' ;;
    esac
    sw58_no_boundary_sudo "unsafe system metadata $case_name ran a system command"
    [[ ! -s $SW58_BOUNDARY ]] || fail "unsafe system metadata $case_name reached a command"
    [[ ! -s $SV_ST/launchctl.log ]] || fail "unsafe system metadata $case_name changed launchd"
    [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail "unsafe system metadata $case_name changed the services"
    [[ ! -s $SW58_RECEIPT ]] || fail "unsafe system metadata $case_name wrote the receipt"
  done

  sw58_meta_reset
  export SW58_REAL_PLIST=$SW58_BAD
  sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --resource "$SW58_RESOURCE" --receipt "$SW58_RECEIPT" --move-id move1 on one
  assert_eq 78 "$(sv_sw_field code)" 'a system plist with the wrong label is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the wrong system label error id'
  assert_contains 'does not hold the old label' "$(sv_sw_field message)" 'the wrong system label refusal names the label'
  sw58_boundary_line /usr/bin/plutil -extract Label raw -o - "$SW58_PLIST" >/dev/null ||
    fail 'the wrong system label refusal did not read the plist label'
  sw58_no_boundary_sudo 'the wrong system label refusal ran a system command'
  sw58_no_mutation 'the wrong system label refusal'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the wrong system label refusal started launchctl'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'the wrong system label refusal changed the services'
  [[ ! -s $SW58_RECEIPT ]] || fail 'the wrong system label refusal wrote the receipt'

  sw58_meta_reset
  export SW58_PRINT_FILE=$SV_T/old/print.malformed
  sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --resource "$SW58_RESOURCE" --receipt "$SW58_RECEIPT" --move-id move1 on one
  assert_eq 77 "$(sv_sw_field code)" 'a successful system print with no recognized state or pid is refused'
  assert_eq switch-old "$(sv_sw_field id)" 'the malformed system print error id'
  assert_contains 'could not be read' "$(sv_sw_field message)" 'the malformed system print refusal names the unreadable state'
  sw58_boundary_line /usr/bin/sudo /bin/launchctl print "$SW58_OLD_TARGET" >/dev/null ||
    fail 'the malformed system print refusal did not use the fixed print command'
  sw58_assert_fixed 'the malformed system print refusal used an unfixed command'
  sw58_no_mutation 'the malformed system print refusal'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the malformed system print refusal changed launchd'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'the malformed system print refusal changed the services'
  assert_eq '' "$(sw58_enabled)" 'the malformed system print refusal left the service off'
  [[ ! -s $SW58_RECEIPT ]] || fail 'the malformed system print refusal wrote the receipt'

  sw58_meta_reset
  : >"$SW58_RECEIPT"
  sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --resource "$SW58_RESOURCE" --receipt "$SW58_RECEIPT" --move-id move1 on one
  assert_eq true "$(sv_sw_field ok)" "the system forward switch succeeds ($SV_SW_OUT)"
  assert_eq on "$(sv_sw_field result.state)" 'the system forward result is on'
  assert_eq system/com.old.one "$(sv_sw_field result.old)" 'the system forward result reports the old target'
  assert_eq one "$(sw58_enabled)" 'the system forward switch records one enabled'
  [[ -f $new_plist && -f $new_loaded && ! -e $old_loaded && -f $old_disabled ]] || fail 'the system forward switch did not replace the old job'
  assert_eq '1|one|move1' "$(sw58_receipt_summary)" 'the system forward switch appended one matching receipt line'
  local print_line disable_line bootout_line
  print_line=$(sw58_boundary_line /usr/bin/sudo /bin/launchctl print "$SW58_OLD_TARGET") || fail 'the system forward switch did not print the old job'
  disable_line=$(sw58_boundary_line /usr/bin/sudo /bin/launchctl disable "$SW58_OLD_TARGET") || fail 'the system forward switch did not disable the old job'
  bootout_line=$(sw58_boundary_line /usr/bin/sudo /bin/launchctl bootout "$SW58_OLD_TARGET") || fail 'the system forward switch did not boot out the old job'
  [[ $print_line -lt $disable_line && $disable_line -lt $bootout_line ]] || fail 'the system forward switch used the wrong command order'
  sw58_assert_fixed 'the system forward switch used an unfixed command'
  sw58_no_boundary_cmd enable 'the system forward switch enabled the old job'
  sw58_no_boundary_cmd bootstrap 'the system forward switch bootstrapped the old job'
  [[ ! -s $SV_ST/sudo.log ]] || fail 'the system forward switch ran a PATH sudo'
  sv_sw_line 'disable system/com.old.one' >/dev/null || fail 'the system forward switch did not disable the old job'
  sv_sw_line 'bootout system/com.old.one' >/dev/null || fail 'the system forward switch did not boot out the old job'

  sw58_meta_reset
  sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --receipt "$SW58_RECEIPT" --move-id move1 off one
  assert_eq 77 "$(sv_sw_field code)" 'a system old target off without --resource is refused'
  assert_eq switch-resource "$(sv_sw_field id)" 'the off missing system resource error id'
  assert_eq 'resource state could not be read' "$(sv_sw_field message)" 'the off missing system resource refusal names the unreadable state'
  assert_eq 'check the resource' "$(sv_sw_field action)" 'the off missing system resource refusal names check the resource'
  sw58_boundary_line /usr/bin/plutil -extract Label raw -o - "$SW58_PLIST" >/dev/null ||
    fail 'the off missing system resource refusal did not validate the plist first'
  sw58_no_boundary_sudo 'the off missing system resource refusal ran a system command'
  sw58_no_mutation 'the off missing system resource refusal'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the off missing system resource refusal started launchctl'
  [[ -f $new_plist && -f $new_loaded && ! -e $old_loaded && -f $old_disabled ]] || fail 'the off missing system resource refusal changed the jobs'
  assert_eq one "$(sw58_enabled)" 'the off missing system resource refusal left the new service on'
  assert_eq '1|one|move1' "$(sw58_receipt_summary)" 'the off missing system resource refusal changed the receipt'

  sw58_meta_reset
  : >"$SW58_RECEIPT"
  export SW58_PRINT_FILE=$SV_T/old/print.idle
  sw58_run --old "$SW58_OLD_TARGET" --old-plist "$SW58_PLIST" --resource "$SW58_RESOURCE" --receipt "$SW58_RECEIPT" --move-id move1 off one
  assert_eq true "$(sv_sw_field ok)" "the system reverse switch succeeds ($SV_SW_OUT)"
  assert_eq off "$(sv_sw_field result.state)" 'the system reverse result is off'
  assert_eq '' "$(sw58_enabled)" 'the system reverse switch clears the enabled service'
  [[ ! -e $new_plist && ! -e $new_loaded && -e $old_loaded && ! -e $old_disabled ]] || fail 'the system reverse switch did not restore the old job'
  assert_eq '1|one|move1' "$(sw58_receipt_summary)" 'the system reverse switch changed the receipt'
  local enable_line bootstrap_line
  enable_line=$(sw58_boundary_line /usr/bin/sudo /bin/launchctl enable "$SW58_OLD_TARGET") || fail 'the system reverse switch did not enable the old job'
  bootstrap_line=$(sw58_boundary_line /usr/bin/sudo /bin/launchctl bootstrap system "$SW58_PLIST") || fail 'the system reverse switch did not bootstrap the old plist'
  [[ $enable_line -lt $bootstrap_line ]] || fail 'the system reverse switch bootstrapped the old job before enabling it'
  sw58_assert_fixed 'the system reverse switch used an unfixed command'
  sw58_no_boundary_cmd disable 'the system reverse switch disabled the old job'
  [[ ! -s $SV_ST/sudo.log ]] || fail 'the system reverse switch ran a PATH sudo'
  sv_sw_line 'enable system/com.old.one' >/dev/null || fail 'the system reverse switch did not enable the old job'
  sv_sw_line "bootstrap system $SW58_REAL" >/dev/null || fail 'the system reverse switch did not bootstrap the old job'
}

sw6_wrap_launchctl() {
  mv "$SV_B/launchctl" "$SV_B/launchctl.real"
  cat >"$SV_B/launchctl" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = ENV.fetch('SV_STATE')
def sw6_read(path)
  File.file?(path) ? File.read(path).strip : ''
end
def sw6_append(st, mode)
  return if mode.empty? || mode == 'none'
  path = sw6_read(File.join(st, 'receipt_path'))
  return if path.empty?
  service = sw6_read(File.join(st, 'service_name'))
  service = 'one' if service.empty?
  move = sw6_read(File.join(st, 'move_id'))
  line = lambda { |h| File.open(path, 'a') { |f| f.puts(JSON.generate(h)) } }
  case mode
  when 'fresh' then line.call('service' => service, 'move_id' => move)
  when 'duplicate' then 2.times { line.call('service' => service, 'move_id' => move) }
  when 'wrong_move' then line.call('service' => service, 'move_id' => 'other')
  when 'wrong_service' then line.call('service' => 'other', 'move_id' => move)
  end
end
def sw6_hold(st)
  res = sw6_read(File.join(st, 'resource_path'))
  return if res.empty?
  pidfile = File.join(st, 'holder_pid')
  ready = File.join(st, 'holder_ready')
  File.delete(ready) if File.exist?(ready)
  code = "f=File.open(#{res.inspect}, 'r+'); exit 1 unless f.flock(File::LOCK_EX); File.write(#{pidfile.inspect}, Process.pid.to_s); File.write(#{ready.inspect}, '1'); sleep 4"
  pid = Process.spawn('/usr/bin/ruby', '-e', code, in: File::NULL, out: File::NULL, err: File::NULL)
  Process.detach(pid)
  deadline = Time.now + 2
  sleep 0.01 until File.file?(ready) || Time.now >= deadline
end
if ARGV[0] == 'bootstrap'
  plist = ARGV[2].to_s
  old = ENV['SW6_OLD_PLIST'].to_s
  if !old.empty? && plist == old
    sw6_append(st, sw6_read(File.join(st, 'old_receipt')))
  elsif plist.end_with?('/underground.svc.one.plist')
    sw6_append(st, sw6_read(File.join(st, 'new_receipt')))
  end
elsif ARGV[0] == 'bootout'
  target = ARGV[1].to_s
  old_target = ENV['SW6_OLD_TARGET'].to_s
  if !old_target.empty? && target == old_target && File.exist?(File.join(st, 'hold_on_old_bootout'))
    sw6_hold(st)
  elsif target.end_with?('/underground.svc.one') && File.exist?(File.join(st, 'hold_on_new_bootout'))
    sw6_hold(st)
  end
end
exec(File.join(ENV.fetch('SV_B'), 'launchctl.real'), *ARGV)
RUBY
  chmod 755 "$SV_B/launchctl"
}

sw6_prep() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 5s' owner)"
  SW6_PLIST=$SV_T/old/old.plist
  SW6_TARGET=gui/501/com.old.one
  SW6_RES=$SV_T/old/resource.lock
  SW6_REC=$SV_T/old/receipt.jsonl
  SW6_NEW_PLIST=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  sv_sw_old_fixture "$SW6_PLIST" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  mkdir -p "$SV_T/old"
  : >"$SW6_RES"
  chmod 600 "$SW6_RES"
  : >"$SW6_REC"
  chmod 600 "$SW6_REC"
  printf '%s\n' "$SW6_REC" >"$SV_ST/receipt_path"
  printf '%s\n' "$SW6_RES" >"$SV_ST/resource_path"
  printf 'one\n' >"$SV_ST/service_name"
  printf 'move1\n' >"$SV_ST/move_id"
  printf 'none\n' >"$SV_ST/new_receipt"
  printf 'none\n' >"$SV_ST/old_receipt"
  export SW6_OLD_PLIST="$SW6_PLIST" SW6_OLD_TARGET="$SW6_TARGET"
  sw6_wrap_launchctl
}

sw6_switch() {
  local out rc=0
  case " $* " in
    *' --old '*) out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json "$@" 2>"$SV_T/sw6.err") || rc=$? ;;
    *) out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json "$@" 2>"$SV_T/sw6.err") || rc=$? ;;
  esac
  SW6_OUT=$out
  SW6_RC=$rc
}

sw6_field() {
  printf '%s' "$SW6_OUT" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); v=ARGV[0].split(".").inject(d){|x,k| x.is_a?(Hash) ? x[k] : nil}; puts(v.nil? ? "" : v.to_s)' "$1"
}

sw6_mode() {
  printf '%s\n' "$2" >"$SV_ST/$1"
}

sw6_receipt_lines() {
  /usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$SW6_REC"
}

sw6_receipt_last() {
  /usr/bin/ruby -rjson -e 'l=File.readlines(ARGV[0]).reject(&:empty?); puts(l.empty? ? "" : l.last)' "$SW6_REC"
}

sw6_kill_holder() {
  local pid i=0
  if [[ -f $SV_ST/holder_pid ]]; then
    pid=$(<"$SV_ST/holder_pid")
    if [[ $pid =~ ^[0-9]+$ ]]; then
      kill "$pid" 2>/dev/null || true
      while kill -0 "$pid" 2>/dev/null && ((i < 100)); do
        sleep 0.01
        i=$((i + 1))
      done
    fi
  fi
  rm -f "$SV_ST/holder_pid" "$SV_ST/holder_ready"
}

sw6_enabled() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json"
}

t_50_62() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one
  assert_eq 124 "$SW6_RC" "a missing new receipt times out ($SW6_OUT)"
  assert_eq 124 "$(sw6_field code)" 'the forward timeout code'
  assert_eq switch-timeout "$(sw6_field id)" 'the forward timeout id'
  assert_contains 'did not prove' "$(sw6_field text)" 'the forward timeout says it did not prove'
  assert_contains 'check the receiver' "$(sw6_field do)" 'the forward timeout action names the receiver'
  assert_contains 'old service was restored' "$(sw6_field do)" 'the forward rollback reports the old service restored'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the forward rollback left the service off'
  [[ ! -e $SW6_NEW_PLIST ]] || fail 'the forward rollback left the new plist'
  [[ -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the forward rollback did not restore the old job'
  assert_eq 1 "$(sw6_receipt_lines)" 'the restored old service wrote one fresh receipt'
  assert_contains '"move_id":"move1"' "$(sw6_receipt_last)" 'the restored old receipt carries the move id'
  local bootout_new boot_old
  bootout_new=$(sv_sw_line "bootout user/$(id -u)/underground.svc.one") || fail 'the forward rollback did not stop the new job'
  boot_old=$(sv_sw_line "bootstrap gui/501 $plist") || fail 'the forward rollback did not start the old job'
  [[ $bootout_new -lt $boot_old ]] || fail 'the old job was restored before the new job stopped'

  : >"$rec"
  chmod 600 "$rec"
  : >"$SV_ST/launchctl.log"
  sw6_mode new_receipt none
  sw6_mode old_receipt none
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one
  assert_eq 1 "$SW6_RC" "a restored old service without a fresh receipt fails rollback ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the unproven old restore is a rollback failure'
  assert_contains 'did not prove a fresh result' "$(sw6_field text)" 'the unproven old restore names the missing result'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the unproven old restore left the new service off'
  [[ ! -e $SW6_NEW_PLIST ]] || fail 'the unproven old restore left the new plist'
  assert_eq 0 "$(sw6_receipt_lines)" 'the unproven old restore wrote no receipt'
}

t_50_63() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST uid
  chmod 444 "$res" || fail 'cannot make the resource read-only'
  uid=$(id -u)
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  printf 'forward\n' >"$SV_ST/move_id"
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id forward on one
  assert_eq 0 "$SW6_RC" "the forward move for the reverse fixture succeeds ($SW6_OUT)"
  /usr/bin/ruby -e 'exit((File.stat(ARGV.first).mode & 0777) == 0444)' "$res" || fail 'the resource probe changed the read-only file mode'
  assert_eq one "$(sw6_enabled)" 'the reverse fixture recorded the new service on'
  [[ -f $SW6_NEW_PLIST && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the reverse fixture did not replace the old job'

  : >"$rec"
  chmod 600 "$rec"
  : >"$SV_ST/launchctl.log"
  printf 'reverse1\n' >"$SV_ST/move_id"
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id reverse1 off one
  assert_eq 0 "$SW6_RC" "a reverse move with a fresh restored receipt succeeds ($SW6_OUT)"
  assert_eq off "$(sw6_field state)" 'the reverse move reports off'
  assert_eq '' "$(sw6_enabled)" 'the reverse move cleared the enabled service'
  [[ ! -e $SW6_NEW_PLIST && ! -e $SV_ST/loaded/user_${uid}_underground_svc_one && -e $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the reverse move did not stop the new job and restore the old job'
  assert_eq 1 "$(sw6_receipt_lines)" 'the reverse move recorded one restored receipt'
  assert_contains '"move_id":"reverse1"' "$(sw6_receipt_last)" 'the reverse receipt carries the reverse move id'
  local bootout_new boot_old
  bootout_new=$(sv_sw_line "bootout user/$uid/underground.svc.one") || fail 'the reverse move did not stop the new job'
  boot_old=$(sv_sw_line "bootstrap gui/501 $plist") || fail 'the reverse move did not restore the old job'
  [[ $bootout_new -lt $boot_old ]] || fail 'the reverse move started the old job before the new job stopped'

  : >"$rec"
  chmod 600 "$rec"
  : >"$SV_ST/launchctl.log"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  printf 'forward2\n' >"$SV_ST/move_id"
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id forward2 on one
  assert_eq 0 "$SW6_RC" "the second forward fixture succeeds ($SW6_OUT)"
  assert_eq one "$(sw6_enabled)" 'the second forward fixture recorded the new service on'

  : >"$rec"
  chmod 600 "$rec"
  : >"$SV_ST/launchctl.log"
  printf 'reverse2\n' >"$SV_ST/move_id"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id reverse2 off one
  assert_eq 124 "$SW6_RC" "a reverse move without a fresh restored receipt times out ($SW6_OUT)"
  assert_eq switch-timeout "$(sw6_field id)" 'the reverse timeout id'
  assert_contains 'did not prove' "$(sw6_field text)" 'the reverse timeout says it did not prove'
  assert_contains 'check the receiver' "$(sw6_field do)" 'the reverse timeout action names the receiver'
  assert_contains 'rolled back' "$(sw6_field do)" 'the reverse timeout reports the rollback'
  assert_eq one "$(sw6_enabled)" 'the failed reverse restored the new service on'
  [[ -f $SW6_NEW_PLIST && -e $SV_ST/loaded/user_${uid}_underground_svc_one && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the failed reverse did not restore the new job or left the old job loaded'
  assert_eq 1 "$(sw6_receipt_lines)" 'the reverse rollback recorded one fresh new receipt'
  assert_contains '"move_id":"reverse2"' "$(sw6_receipt_last)" 'the reverse rollback receipt carries the move id'
  local boot_old2 bootout_old boot_new2
  boot_old2=$(sv_sw_line "bootstrap gui/501 $plist") || fail 'the failed reverse did not start the old job'
  bootout_old=$(sv_sw_line 'bootout gui/501/com.old.one') || fail 'the reverse rollback did not stop the old job'
  boot_new2=$(sv_sw_line "bootstrap user/$uid $SW6_NEW_PLIST") || fail 'the reverse rollback did not restore the new job'
  [[ $boot_old2 -lt $bootout_old && $bootout_old -lt $boot_new2 ]] || fail 'the reverse rollback order was wrong'
}

t_50_64() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST uid
  uid=$(id -u)
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  : >"$SV_ST/hold_on_new_bootout"
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id holdf on one
  sw6_kill_holder
  assert_eq 1 "$SW6_RC" "a resource held after the new job stops fails the forward rollback ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the held forward rollback id'
  assert_contains 'resource' "$(sw6_field text)" 'the held forward rollback names the resource'
  assert_contains 'must not both run' "$(sw6_field do)" 'the held forward rollback warns about both jobs'
  assert_eq '' "$(sw6_enabled)" 'the held forward rollback left the new service off'
  [[ ! -e $SW6_NEW_PLIST ]] || fail 'the held forward rollback left the new plist'
  [[ ! -e $SV_ST/loaded/gui_501_com_old_one && -f $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the held forward rollback restarted the old job while the resource was held'
  assert_eq 0 "$(sw6_receipt_lines)" 'the held forward rollback wrote no receipt'
  rm -f "$SV_ST/hold_on_new_bootout"

  : >"$rec"
  chmod 600 "$rec"
  : >"$SV_ST/launchctl.log"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  sw6_switch --wait 2 on one
  assert_eq 0 "$SW6_RC" "the reverse fixture switches the new service on ($SW6_OUT)"
  assert_eq one "$(sw6_enabled)" 'the reverse fixture recorded the new service on'

  : >"$rec"
  chmod 600 "$rec"
  : >"$SV_ST/launchctl.log"
  printf 'reverse\n' >"$SV_ST/move_id"
  : >"$SV_ST/hold_on_old_bootout"
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id reverse off one
  sw6_kill_holder
  assert_eq 1 "$SW6_RC" "a resource held after the old job stops fails the reverse rollback ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the held reverse rollback id'
  assert_contains 'resource' "$(sw6_field text)" 'the held reverse rollback names the resource'
  assert_contains 'must not both run' "$(sw6_field do)" 'the held reverse rollback warns about both jobs'
  assert_eq '' "$(sw6_enabled)" 'the held reverse rollback left the new service off'
  [[ ! -e $SW6_NEW_PLIST && ! -e $SV_ST/loaded/user_${uid}_underground_svc_one && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the held reverse rollback left a job active'
  assert_eq 0 "$(sw6_receipt_lines)" 'the held reverse rollback wrote no receipt'
}

t_50_68() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist new_plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local old_loaded=$SV_ST/loaded/gui_501_com_old_one old_disabled=$SV_ST/disabled/gui_501_com_old_one
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  sv_proof_fixture one
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" --receipt "$SV_PROOF_REC" --move-id move1 on one
  assert_eq 77 "$(sv_sw_field code)" 'a gui move without --resource is refused'
  assert_eq switch-resource "$(sv_sw_field id)" 'the missing gui resource error id'
  assert_eq 'resource state could not be read' "$(sv_sw_field message)" 'the missing gui resource refusal names the unreadable state'
  assert_eq 'check the resource' "$(sv_sw_field action)" 'the missing gui resource refusal action'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the missing gui resource left the service off'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'the missing gui resource changed the jobs'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the missing gui resource changed launchd'
  [[ ! -s $SV_PROOF_REC ]] || fail 'the missing gui resource wrote the receipt'

  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" --receipt "$SV_PROOF_REC" --move-id move1 on one
  assert_eq true "$(sv_sw_field ok)" "the gui move with proof succeeds ($SV_SW_OUT)"
  local lines
  lines=$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$SV_PROOF_REC")
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" --receipt "$SV_PROOF_REC" --move-id move1 off one
  assert_eq 77 "$(sv_sw_field code)" 'a gui reverse move without --resource is refused'
  assert_eq switch-resource "$(sv_sw_field id)" 'the missing gui reverse resource error id'
  assert_eq 'resource state could not be read' "$(sv_sw_field message)" 'the missing gui reverse refusal names the unreadable state'
  assert_eq 'check the resource' "$(sv_sw_field action)" 'the missing gui reverse refusal action'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the missing gui reverse resource left the service on'
  [[ -f $new_plist && -e $SV_ST/loaded/user_$(id -u)_underground_svc_one && ! -e $old_loaded && -f $old_disabled ]] || fail 'the missing gui reverse resource changed the jobs'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the missing gui reverse resource changed launchd'
  assert_eq "$lines" "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$SV_PROOF_REC")" 'the missing gui reverse resource changed the receipt'
}

t_50_69() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  local plist=$SV_T/old/old.plist new_plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local old_loaded=$SV_ST/loaded/gui_501_com_old_one old_disabled=$SV_ST/disabled/gui_501_com_old_one
  local missing=$SV_T/old/missing-receipt.jsonl
  sv_sw_old_fixture "$plist" com.old.one at
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  sv_proof_fixture one
  rm -f "$missing"
  : >"$SV_ST/launchctl.log"

  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" on one
  assert_eq 78 "$(sv_sw_field code)" 'a move without receipt or move id is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the missing receipt and move id error id'
  assert_contains 'receipt' "$(sv_sw_field message)" 'the missing receipt and move id refusal names the receipt'
  assert_contains 'move-id' "$(sv_sw_field message)" 'the missing receipt and move id refusal names the move id'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled ]] || fail 'the missing receipt and move id refusal changed the jobs'
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the missing receipt and move id refusal changed launchd'
  [[ ! -s $SV_PROOF_REC ]] || fail 'the missing receipt and move id refusal wrote the receipt'

  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" --receipt "$SV_PROOF_REC" on one
  assert_eq 78 "$(sv_sw_field code)" 'a move without --move-id is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the missing move id error id'
  assert_contains '--receipt needs --move-id' "$(sv_sw_field message)" 'the missing move id refusal names the pair'

  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" --move-id move1 on one
  assert_eq 78 "$(sv_sw_field code)" 'a move without --receipt is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the missing receipt error id'
  assert_contains '--receipt needs --move-id' "$(sv_sw_field message)" 'the missing receipt refusal names the pair'

  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" --receipt "$missing" --move-id move1 on one
  assert_eq 77 "$(sv_sw_field code)" 'a missing receipt file is refused before changes'
  assert_eq switch-receipt "$(sv_sw_field id)" 'the missing receipt file error id'
  assert_contains 'could not be read' "$(sv_sw_field message)" 'the missing receipt file refusal names the unreadable file'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled && ! -s $SV_ST/launchctl.log ]] || fail 'the missing receipt file refusal changed the handover'

  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" --receipt "$SV_PROOF_REC" --move-id 'bad move' on one
  assert_eq 78 "$(sv_sw_field code)" 'a bad move id is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the bad move id error id'
  assert_contains 'safe identifier' "$(sv_sw_field message)" 'the bad move id refusal names the identifier rule'
  [[ ! -e $new_plist && -f $old_loaded && ! -e $old_disabled && ! -s $SV_ST/launchctl.log ]] || fail 'the bad move id refusal changed the handover'

  sv_sw_run --old gui/501/com.old.one "$plist" "${SV_PROOF_FLAGS[@]}" on one
  assert_eq true "$(sv_sw_field ok)" "the proof-complete move succeeds ($SV_SW_OUT)"
  : >"$SV_ST/launchctl.log"
  sv_sw_run --old gui/501/com.old.one "$plist" --resource "$SV_PROOF_RES" off one
  assert_eq 78 "$(sv_sw_field code)" 'a reverse move without receipt or move id is refused'
  assert_eq switch-settings "$(sv_sw_field id)" 'the reverse missing receipt and move id error id'
  assert_eq one "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].join(",")' "$SV_DATA/services.state.json")" 'the refused reverse move left the service on'
  [[ -f $new_plist && ! -s $SV_ST/launchctl.log ]] || fail 'the refused reverse move changed the jobs or launchd'
}

t_50_70() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST uid
  uid=$(id -u)
  sv_old_plist "$plist" com.old.one keep
  sw6_mode new_receipt fresh
  sw6_mode old_receipt none
  printf 'open\n' >"$SV_ST/move_id"
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id open on one
  assert_eq 0 "$SW6_RC" "the forward proof fixture succeeds ($SW6_OUT)"
  assert_eq one "$(sw6_enabled)" 'the forward proof fixture left the new service on'

  : >"$rec"
  chmod 600 "$rec"
  printf 'failnew\n' >"$SV_ST/move_id"
  sw6_mode new_receipt none
  sw6_mode old_receipt none
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id failnew off one
  assert_eq 1 "$SW6_RC" "a reverse rollback without a fresh restored new receipt fails rollback ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the unproven reverse rollback id'
  assert_contains 'did not prove a fresh result after rollback' "$(sw6_field text)" 'the unproven reverse rollback names the missing new result'
  assert_eq one "$(sw6_enabled)" 'the failed reverse rollback kept the new service on'
  [[ -f $SW6_NEW_PLIST && -e $SV_ST/loaded/user_${uid}_underground_svc_one && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the failed reverse rollback left the jobs wrong'

  : >"$rec"
  chmod 600 "$rec"
  printf 'failservice\n' >"$SV_ST/move_id"
  sw6_mode new_receipt wrong_service
  sw6_mode old_receipt wrong_service
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id failservice off one
  assert_eq 1 "$SW6_RC" "a restored new service with a wrong-service receipt fails rollback ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the wrong-service reverse rollback id'
  assert_contains 'mismatched' "$(sw6_field text)" 'the wrong-service reverse rollback names the mismatch'
  assert_eq one "$(sw6_enabled)" 'the wrong-service reverse rollback kept the new service on'
  [[ -f $SW6_NEW_PLIST && -e $SV_ST/loaded/user_${uid}_underground_svc_one && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the wrong-service reverse rollback left the jobs wrong'

  : >"$rec"
  chmod 600 "$rec"
  printf 'failmove\n' >"$SV_ST/move_id"
  sw6_mode new_receipt wrong_move
  sw6_mode old_receipt wrong_move
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id failmove off one
  assert_eq 1 "$SW6_RC" "a restored new service with a wrong-move receipt fails rollback ($SW6_OUT)"
  assert_eq switch-rollback "$(sw6_field id)" 'the wrong-move reverse rollback id'
  assert_contains 'mismatched' "$(sw6_field text)" 'the wrong-move reverse rollback names the mismatch'
  assert_eq one "$(sw6_enabled)" 'the wrong-move reverse rollback kept the new service on'
  [[ -f $SW6_NEW_PLIST && -e $SV_ST/loaded/user_${uid}_underground_svc_one && ! -e $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the wrong-move reverse rollback left the jobs wrong'
}

sw7_wrap_order() {
  local cmd
  for cmd in launchctl tailscale; do
    [[ -f $SV_B/$cmd ]] || fail "the $cmd stub is missing"
    [[ ! -e $SV_B/$cmd.real ]] || continue
    mv "$SV_B/$cmd" "$SV_B/$cmd.real"
    cat >"$SV_B/$cmd" <<SH
#!/bin/bash
printf '%s %s\n' "\${0##*/}" "\$*" >>"$SV_ST/order.log"
exec "$SV_B/$cmd.real" "\$@"
SH
    chmod 755 "$SV_B/$cmd"
  done
}

sw7_order_line() {
  local pattern=$1 file=$SV_ST/order.log line
  [[ -f $file ]] || return 1
  line=$(grep -n -F -- "$pattern" "$file" | head -1 | cut -d: -f1)
  [[ -n $line ]] || return 1
  printf '%s\n' "$line"
}

sw7_prep() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
  sv_tcp_listener_start
  SW7_PORT=$SV_TCP_LISTENER_PORT
  SW7_UP="http://127.0.0.1:$SW7_PORT"
  sv_route_manifest "$SV_COMMIT" web /web "$SW7_UP"
  SW7_PLIST=$SV_T/old/old.plist
  SW7_TARGET=gui/501/com.old.one
  SW7_NEW_PLIST=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  sv_old_plist "$SW7_PLIST" com.old.one keep
  mkdir -p "$SV_ST/loaded" "$SV_ST/mode"
  : >"$SV_ST/loaded/gui_501_com_old_one"
  printf 'at\n' >"$SV_ST/mode/gui_501_com_old_one"
  sv_proof_fixture web
  sw7_wrap_order
  : >"$SV_ST/order.log"
}

sw7_state_enabled() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json"
}

sw7_applied_routes() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json"
}

sw7_applied_route_names() {
  /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].map{|r| r["name"]}.join(",")' "$SV_DATA/services.applied.json"
}

sw7_receipt_lines() {
  /usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$SV_PROOF_REC"
}

sw7_set_receipts() {
  printf '%s\n' "$1" >"$SV_ST/proof_receipt_new"
  printf '%s\n' "$2" >"$SV_ST/proof_receipt_old"
}

t_50_71() {
  sv_fixture
  export SV_PROXY=8443
  sv_place_prog "$SV_COMMIT" bin/run
  sv_route_manifest "$SV_COMMIT" web /web http://127.0.0.1:8123
  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the withdrawal fixture set the web route'
  sw7_wrap_order
  local uid plist=$SV_OWNER_HOME/Library/LaunchAgents/underground.svc.web.plist
  uid=$(id -u)
  : >"$SV_ST/order.log"
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq false "$(sv_has_problem service-route:web)" 'a route withdrawal has no problem'
  assert_eq '' "$(sv_ts_paths 8443)" 'the withdrawal removed the Serve route'
  assert_eq '[]' "$(sw7_applied_routes)" 'the withdrawal cleared the applied route'
  [[ ! -e $plist ]] || fail 'the withdrawal left the job plist'
  local off_line boot_line
  off_line=$(sw7_order_line 'tailscale serve --bg --yes --https=8443 --set-path=/web off') ||
    fail 'the withdrawal did not turn the Serve route off'
  boot_line=$(sw7_order_line "launchctl bootout user/$uid/underground.svc.web") ||
    fail 'the withdrawal did not stop the job'
  [[ $off_line -lt $boot_line ]] || fail 'the job was stopped before its Serve route was removed'

  sv_engine_run "$SV_COMMIT" 'web'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'the retry fixture set the web route'
  : >"$SV_ST/tailscale_off_fail"
  : >"$SV_ST/order.log"
  : >"$SV_ST/launchctl.log"
  sv_engine_run "$SV_COMMIT" ''
  assert_eq true "$(sv_has_problem service-route:web)" 'a failed route withdrawal is reported'
  assert_eq '/web=http://127.0.0.1:8123' "$(sv_ts_paths 8443)" 'a failed route withdrawal keeps the route'
  assert_eq web "$(sw7_applied_route_names)" 'a failed route withdrawal keeps the applied route'
  [[ -f $plist && -e $SV_ST/loaded/user_${uid}_underground_svc_web ]] ||
    fail 'a failed route withdrawal removed or stopped the job'
  ! grep -q '^launchctl bootout ' "$SV_ST/order.log" ||
    fail 'a failed route withdrawal stopped the job'
  rm -f "$SV_ST/tailscale_off_fail"
}

t_50_72() {
  sw7_prep
  local uid plist=$SW7_PLIST new_plist=$SW7_NEW_PLIST
  uid=$(id -u)
  sv_sw_run --old "$SW7_TARGET" "$plist" "${SV_PROOF_FLAGS[@]}" on web
  assert_eq true "$(sv_sw_field ok)" "the reverse route fixture switched on ($SV_SW_OUT)"
  assert_eq "/web=$SW7_UP" "$(sv_ts_paths 8443)" 'the reverse route fixture set the route'
  : >"$SV_PROOF_REC"
  chmod 600 "$SV_PROOF_REC"
  : >"$SV_ST/order.log"
  sv_sw_run --old "$SW7_TARGET" "$plist" "${SV_PROOF_FLAGS[@]}" off web
  assert_eq true "$(sv_sw_field ok)" "the route reverse switch succeeded ($SV_SW_OUT)"
  assert_eq off "$(sv_sw_field result.state)" 'the route reverse switch reported off'
  assert_eq '[]' "$(sw7_state_enabled)" 'the route reverse switch cleared enabled'
  assert_eq '' "$(sv_ts_paths 8443)" 'the route reverse switch removed the Serve route'
  assert_eq '[]' "$(sw7_applied_routes)" 'the route reverse switch cleared applied routes'
  [[ ! -e $new_plist && ! -e $SV_ST/loaded/user_${uid}_underground_svc_web &&
     -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] ||
    fail 'the route reverse switch did not stop the new job and restore the old job'
  assert_eq 1 "$(sw7_receipt_lines)" 'the route reverse switch recorded one fresh old receipt'
  local off_line boot_new boot_old
  off_line=$(sw7_order_line 'tailscale serve --bg --yes --https=8443 --set-path=/web off') ||
    fail 'the route reverse switch did not turn the Serve route off'
  boot_new=$(sw7_order_line "launchctl bootout user/$uid/underground.svc.web") ||
    fail 'the route reverse switch did not stop the new job'
  boot_old=$(sw7_order_line "launchctl bootstrap gui/501 $plist") ||
    fail 'the route reverse switch did not restore the old job'
  [[ $off_line -lt $boot_new && $boot_new -lt $boot_old ]] ||
    fail 'the route reverse switch removed the route or restored the old job in the wrong order'

  : >"$SV_PROOF_REC"
  chmod 600 "$SV_PROOF_REC"
  sv_sw_run --old "$SW7_TARGET" "$plist" "${SV_PROOF_FLAGS[@]}" on web
  assert_eq true "$(sv_sw_field ok)" "the reverse rollback fixture switched on ($SV_SW_OUT)"
  assert_eq "/web=$SW7_UP" "$(sv_ts_paths 8443)" 'the reverse rollback fixture set the route'
  : >"$SV_PROOF_REC"
  chmod 600 "$SV_PROOF_REC"
  sw7_set_receipts fresh none
  : >"$SV_ST/order.log"
  sv_sw_run --old "$SW7_TARGET" "$plist" "${SV_PROOF_FLAGS[@]}" off web
  assert_eq 124 "$(sv_sw_field code)" "a reverse rollback without an old receipt times out ($SV_SW_OUT)"
  assert_eq switch-timeout "$(sv_sw_field id)" 'the reverse rollback timeout id'
  assert_contains 'rolled back' "$(sv_sw_field action)" 'the reverse rollback reports rollback'
  assert_eq "[\"web\"]" "$(sw7_state_enabled)" 'the failed reverse rollback restored enabled'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].length' "$SV_DATA/services.applied.json")" 'the reverse rollback restored one applied route'
  assert_eq web "$(sw7_applied_route_names)" 'the reverse rollback restored the web route record'
  assert_eq "/web=$SW7_UP" "$(sv_ts_paths 8443)" 'the reverse rollback restored the Serve route once'
  [[ -f $new_plist && -e $SV_ST/loaded/user_${uid}_underground_svc_web &&
     ! -e $SV_ST/loaded/gui_501_com_old_one ]] ||
    fail 'the reverse rollback did not restore the new job and stop the old job'
  assert_eq 1 "$(sw7_receipt_lines)" 'the reverse rollback recorded one fresh new receipt'
  local boot_old2 bootout_old boot_new2 set_line
  boot_old2=$(sw7_order_line "launchctl bootstrap gui/501 $plist") ||
    fail 'the reverse rollback fixture did not start the old job'
  bootout_old=$(sw7_order_line 'launchctl bootout gui/501/com.old.one') ||
    fail 'the reverse rollback did not stop the old job'
  boot_new2=$(sw7_order_line "launchctl bootstrap user/$uid $new_plist") ||
    fail 'the reverse rollback did not restore the new job'
  set_line=$(sw7_order_line "tailscale serve --bg --yes --https=8443 --set-path=/web $SW7_UP") ||
    fail 'the reverse rollback did not restore the Serve route'
  [[ $boot_old2 -lt $bootout_old && $bootout_old -lt $boot_new2 && $boot_new2 -lt $set_line ]] ||
    fail 'the reverse rollback restored Serve before the new job started or left the old job running'
  assert_eq 1 "$(grep -c -F -- "tailscale serve --bg --yes --https=8443 --set-path=/web $SW7_UP" "$SV_ST/order.log")" 'the reverse rollback set the Serve route once'
  sv_tcp_listener_stop
}

t_50_73() {
  sw7_prep
  local uid plist=$SW7_PLIST new_plist=$SW7_NEW_PLIST
  uid=$(id -u)
  sw7_set_receipts none fresh
  : >"$SV_ST/order.log"
  sv_sw_run --old "$SW7_TARGET" "$plist" "${SV_PROOF_FLAGS[@]}" on web
  assert_eq 124 "$(sv_sw_field code)" "a forward route move without a new receipt times out ($SV_SW_OUT)"
  assert_eq switch-timeout "$(sv_sw_field id)" 'the forward route timeout id'
  assert_contains 'old service was restored' "$(sv_sw_field action)" 'the forward route rollback reports the old service restored'
  assert_eq '[]' "$(sw7_state_enabled)" 'the forward route rollback left the service off'
  assert_eq '[]' "$(sw7_applied_routes)" 'the forward route rollback cleared the stale route record'
  assert_eq '' "$(sv_ts_paths 8443)" 'the forward route rollback cleared the Serve route'
  [[ ! -e $new_plist && ! -e $SV_ST/loaded/user_${uid}_underground_svc_web &&
     -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] ||
    fail 'the forward route rollback did not stop the new job and restore the old job'
  assert_eq 1 "$(sw7_receipt_lines)" 'the forward route rollback recorded one fresh old receipt'
  local set_line off_line boot_new boot_old
  set_line=$(sw7_order_line "tailscale serve --bg --yes --https=8443 --set-path=/web $SW7_UP") ||
    fail 'the forward route fixture did not set the Serve route'
  off_line=$(sw7_order_line 'tailscale serve --bg --yes --https=8443 --set-path=/web off') ||
    fail 'the forward route rollback did not remove the Serve route'
  boot_new=$(sw7_order_line "launchctl bootout user/$uid/underground.svc.web") ||
    fail 'the forward route rollback did not stop the new job'
  boot_old=$(sw7_order_line "launchctl bootstrap gui/501 $plist") ||
    fail 'the forward route rollback did not restore the old job'
  [[ $set_line -lt $off_line && $off_line -lt $boot_new && $boot_new -lt $boot_old ]] ||
    fail 'the forward route rollback removed the route, stopped the new job or restored the old job in the wrong order'
  sv_tcp_listener_stop
}

t_50_75() {
  local signal
  for signal in INT TERM HUP; do
    sw6_interrupt "$signal"
  done
}

sw6_interrupt() {
  local signal=$1
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST uid pid rc=0 ready=0 i out
  uid=$(id -u)
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json --wait 30 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one >"$SV_T/sw.out" 2>"$SV_T/sw.err" &
  pid=$!
  for ((i = 0; i < 200; i++)); do
    if [[ -f $SW6_NEW_PLIST && -f $SV_ST/loaded/user_${uid}_underground_svc_one ]] &&
      /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["jobs"].is_a?(Hash) && d["jobs"]["one"].is_a?(Hash) ? 0 : 1)' "$SV_DATA/services.applied.json" 2>/dev/null; then
      ready=1
      break
    fi
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.05
  done
  if ((ready == 0)); then
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail "the replacement never started before SIG$signal ($(<"$SV_T/sw.err"))"
  fi
  kill -"$signal" "$pid"
  wait "$pid" || rc=$?
  out=$(<"$SV_T/sw.out")
  assert_eq 1 "$rc" "SIG$signal rolls the move back and exits 1 ($out $(<"$SV_T/sw.err"))"
  assert_eq switch-interrupted "$(printf '%s' "$out" | sv_jget id)" 'the interrupted switch error id'
  assert_contains 'interrupted' "$(printf '%s' "$out" | sv_jget text)" 'the interrupted switch names interruption'
  assert_contains 'rolled back' "$(printf '%s' "$out" | sv_jget do)" 'the interrupted switch reports rollback'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the interrupted switch left the new service off'
  [[ ! -e $SW6_NEW_PLIST ]] || fail 'the interrupted switch left the new plist'
  [[ ! -e $SV_ST/loaded/user_${uid}_underground_svc_one ]] || fail 'the interrupted switch left the replacement loaded'
  [[ -f $SV_ST/loaded/gui_501_com_old_one && ! -e $SV_ST/disabled/gui_501_com_old_one ]] || fail 'the interrupted switch did not restore the old job'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'puts File.readlines(ARGV[0]).reject(&:empty?).length' "$rec")" 'the interrupted rollback recorded one fresh old receipt'
  assert_contains '"move_id":"move1"' "$(/usr/bin/ruby -rjson -e 'l=File.readlines(ARGV[0]).reject(&:empty?); puts(l.empty? ? "" : l.last)' "$rec")" 'the interrupted rollback receipt carries the move id'
  [[ ! -e $SV_DATA/services.switch.json ]] || fail 'the interrupted switch recorded a completed switch'
}

t_50_92() {
  sw6_prep
  local res=$SW6_RES rec=$SW6_REC plist=$SW6_PLIST old_disabled=$SV_ST/disabled/gui_501_com_old_one
  mkdir -p "$SV_ST/disabled"
  printf '%s\n' "$SW6_TARGET" >"$old_disabled"
  : >"$SV_ST/overrides_unreadable"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id unreadable on one
  assert_eq 77 "$SW6_RC" "unreadable launch policy must stop the move ($SW6_OUT)"
  assert_contains 'enablement could not be read' "$SW6_OUT" 'the policy failure names the missing evidence'
  [[ -f $old_disabled && -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'unreadable policy changed the old job'
  rm -f "$SV_ST/overrides_unreadable"
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 1 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move1 on one
  assert_eq 124 "$SW6_RC" "a failed new proof with a pre-disabled old job times out ($SW6_OUT)"
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the pre-disabled rollback left the new service off'
  [[ -f $old_disabled ]] || fail 'rollback re-enabled a previously disabled old job'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'rollback did not restore the pre-disabled old job'

  rm -f "$SV_ST/loaded/gui_501_com_old_one"
  : >"$rec"
  chmod 600 "$rec"
  printf 'move2\n' >"$SV_ST/move_id"
  sw6_mode new_receipt none
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 2 on one
  assert_eq 0 "$SW6_RC" "the replacement switches on beside the disabled old job ($SW6_OUT)"
  : >"$rec"
  chmod 600 "$rec"
  printf 'move3\n' >"$SV_ST/move_id"
  sw6_mode old_receipt fresh
  : >"$SV_ST/launchctl.log"
  sw6_switch --wait 2 --old "$SW6_TARGET" --old-plist "$plist" --resource "$res" --receipt "$rec" --move-id move3 off one
  assert_eq 0 "$SW6_RC" "the reverse move restores the pre-disabled old job ($SW6_OUT)"
  [[ -f $old_disabled ]] || fail 'switch off re-enabled a previously disabled old job'
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'switch off did not restore the pre-disabled old job'
  local boot_old disable_old
  boot_old=$(sv_sw_line "bootstrap gui/501 $plist") || fail 'switch off did not bootstrap the old job'
  disable_old=$(grep -n -x -F -- "disable $SW6_TARGET" "$SV_ST/launchctl.log" | tail -1 | cut -d: -f1)
  [[ -n $disable_old && $boot_old -lt $disable_old ]] || fail 'switch off left the old job enabled after restoring it'
}

t_50_76() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sed 's/^proxy_port: 8443$/proxy_port: 19443/' "$SV_T/host.yml" >"$SV_T/host.yml.tmp" || fail 'cannot prepare the route port'
  mv "$SV_T/host.yml.tmp" "$SV_T/host.yml"
  sv_place_prog "$SV_COMMIT" bin/run
  sv_tcp_listener_start
  local upstream="http://127.0.0.1:$SV_TCP_LISTENER_PORT" rc=0 out
  sv_route_manifest "$SV_COMMIT" report /report "$upstream"
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  mv "$SV_B/tailscale" "$SV_B/tailscale.real"
  cat >"$SV_B/tailscale" <<'RUBY'
#!/usr/bin/ruby
require 'json'
st = ENV.fetch('SV_STATE')
marker = File.join(st, 'foreign_added')
if ARGV[0] == 'serve' && ARGV.any? { |a| a.start_with?('--set-path=/report') } && !ARGV.include?('off') && !File.exist?(marker)
  path = File.join(st, 'tailscale_serve.json')
  doc = (JSON.parse(File.read(path)) rescue nil)
  doc = {} unless doc.is_a?(Hash)
  doc['TCP'] = {} unless doc['TCP'].is_a?(Hash)
  doc['Web'] = {} unless doc['Web'].is_a?(Hash)
  key = 'mac.example.ts.net:19443'
  doc['TCP']['19443'] = { 'HTTPS' => true }
  doc['Web'][key] = { 'Handlers' => {} } unless doc['Web'][key].is_a?(Hash)
  doc['Web'][key]['Handlers']['/beta'] = { 'Proxy' => 'http://127.0.0.1:9124' }
  File.write(path, JSON.generate(doc) + "\n")
  File.write(marker, "1\n")
end
exec(File.join(ENV.fetch('SV_B'), 'tailscale.real'), *ARGV)
RUBY
  chmod 755 "$SV_B/tailscale"
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
  rm -f "$SV_ST/tailscale_serve.json" "$SV_ST/foreign_added"
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/core/bin/ug-switch" --config "$SV_T/host.yml" --json on report 2>"$SV_T/sw.err") || rc=$?
  assert_eq 1 "$rc" "a concurrent foreign handler refuses the route switch ($out $(<"$SV_T/sw.err"))"
  assert_contains 'other serve handlers' "$(printf '%s' "$out" | sv_jget text)" 'the concurrent edit refusal names other serve handlers'
  assert_contains 'fix the route' "$(printf '%s' "$out" | sv_jget do)" 'the concurrent edit refusal says to fix the route'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the concurrent edit rollback left the service off'
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.report.plist ]] || fail 'the concurrent edit rollback left the new plist'
  assert_eq '/beta=http://127.0.0.1:9124' "$(sv_ts_paths 19443)" 'the foreign handler was preserved and only the owned route was removed'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["routes"].inspect' "$SV_DATA/services.applied.json")" 'the concurrent edit rollback recorded no route'
  grep -q -F -- '--https=19443 --set-path=/report off' "$SV_ST/tailscale.log" || fail 'the rollback did not remove only the owned route'
  ! grep -q -F -- '--set-path=/beta' "$SV_ST/tailscale.log" || fail 'the switch touched the foreign route'
  sv_tcp_listener_stop
}

t_50_99() {
  local out
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rcli -e '
    print UG::CLI.parse("ug-switch", ["--root="])[:error]
  ')
  assert_eq '--root needs a path' "$out" 'ug-switch --root= names the needed root path'
}
