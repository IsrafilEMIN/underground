sv_c10_fixture() {
  sv_fixture
  sv_config
  sv_switch_scripts
  sv_place_prog "$SV_COMMIT" bin/run
}

sv_c10_prep_off() {
  SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" -I "$UG_REPO_ROOT/core/lib" "$SV_T/prep.rb" "$SV_COMMIT" || fail 'prep failed'
  : >"$SV_ST/launchctl.log"
  : >"$SV_ST/tailscale.log"
}

sv_c10_refuse() {
  local code=$1 id=$2 message=$3 rc=0 tool cmd
  shift 3
  case " $* " in
    *' --old '*)
      tool=("$UG_REPO_ROOT/migrate/ug-migrate" handover)
      ;;
    *)
      tool=("$UG_REPO_ROOT/core/bin/ug-switch")
      ;;
  esac
  SV_SW_OUT=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "${tool[@]}" \
    --config "$SV_T/host.yml" --json --wait 1 "$@" 2>"$SV_T/sw.err") || rc=$?
  assert_eq "$code" "$rc" "ug-switch $* exit ($SV_SW_OUT $(<"$SV_T/sw.err"))"
  assert_eq "$code" "$(sv_sw_field code)" "ug-switch $* error code"
  assert_eq "$id" "$(sv_sw_field id)" "ug-switch $* error id"
  assert_contains "$message" "$(sv_sw_field text)" "ug-switch $* gives the reason"
  [[ ! -e $SV_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist ]] || fail 'the switch left a new plist'
  [[ ! -e $SV_DATA/services.switch.json ]] || fail 'the switch recorded a successful change'
}

sv_c10_no_calls() {
  [[ ! -s $SV_ST/launchctl.log ]] || fail 'the refused switch called launchctl'
  [[ ! -s $SV_ST/tailscale.log ]] || fail 'the refused switch called tailscale'
}

sv_c10_route_fixture() {
  sv_c10_fixture
  sv_route_manifest "$SV_COMMIT" one /one http://127.0.0.1:8123
  sv_c10_prep_off
  sv_ts_add 8443 /one http://127.0.0.1:8123
}

sv_c10_unsafe() {
  local message=$1 action file
  local files=("$SV_DATA/services.state.json" "$SV_DATA/services.applied.json" "$SV_STORE/services.json" "$SV_ST/tailscale_serve.json")
  for file in "${files[@]}"; do
    cp "$file" "$SV_T/${file##*/}.before" || fail "cannot save $file"
  done
  for action in on off; do
    sv_c10_refuse 77 services-unsafe "$message" "$action" one
    for file in "${files[@]}"; do
      cmp -s "$file" "$SV_T/${file##*/}.before" || fail "switch $action changed $file"
    done
    sv_c10_no_calls
  done
}

t_50_86() {
  sv_c10_route_fixture
  printf '{broken\n' >"$SV_DATA/services.applied.json"
  sv_c10_unsafe 'services.applied.json is not valid JSON'
}

t_50_87() {
  sv_c10_route_fixture
  sv_set_enabled_file '"one"'
  sv_c10_unsafe 'services.state.json needs a list of unique service names'
}

sv_c10_assert_off() {
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["enabled"].inspect' "$SV_DATA/services.state.json")" 'the service is off'
}

t_50_88() {
  sv_c10_fixture
  sv_manifest "$SV_COMMIT" "$(sv_service_json one 'every 60s' owner)"
  sv_c10_prep_off
  sv_sw_old_fixture "$SV_T/old/old.plist" com.old.one
  sv_proof_fixture one
  sv_c10_refuse 78 switch-settings '--old needs --old-plist' --old gui/501/com.old.one "${SV_PROOF_FLAGS[@]}" on one
  sv_c10_assert_off
  [[ -f $SV_ST/loaded/gui_501_com_old_one ]] || fail 'the switch unloaded the old service'
  sv_c10_no_calls
}

t_50_89() {
  sv_c10_fixture
  local manifest action item requires='"requires":{"name":"demo","version":"2.0"}'
  manifest=$(sv_service_json one 'on call' owner)
  sv_manifest "$SV_COMMIT" "${manifest/\"requires\":null/$requires}"
  mkdir -p "$SV_ROOT/tools/demo/1.0"
  ln -s 1.0 "$SV_ROOT/tools/demo/current"
  sv_engine_run "$SV_COMMIT" one
  sv_set_enabled_file '[]'
  : >"$SV_ST/launchctl.log"
  sv_c10_refuse 1 switch-failed 'held: needs demo@2.0' on one
  action=$(sv_sw_field do)
  assert_contains 'install the required tool version' "$action" 'the switch explains how to release the hold'
  assert_contains 'rolled back' "$action" 'the switch reports the rollback'
  sv_c10_assert_off
  item=$(sv_runtime_item "$SV_STORE/services.json" one)
  assert_eq true "$(printf '%s' "$item" | sv_jget held)" 'the service stays held after rollback'
  if grep -q '^bootstrap ' "$SV_ST/launchctl.log"; then
    fail 'the switch started a held service'
  fi
  mv "$SV_ROOT/tools/demo/1.0" "$SV_ROOT/tools/demo/previous"
  sv_c10_refuse 1 switch-failed 'held: needs demo@2.0' on one
  sv_c10_assert_off
}

t_50_95() {
  sv_fixture
  sv_config
  mkdir -p "$SV_ROOT/lib" "$SV_ROOT/bin"
  cp "$UG_REPO_ROOT/core/lib/services.rb" "$SV_ROOT/lib/services.rb"
  printf '\n' >>"$SV_ROOT/lib/services.rb"
  local out rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json on one 2>"$SV_T/version.err") || rc=$?
  assert_eq 77 "$rc" 'a different installed build is refused'
  assert_eq handover-version "$(printf '%s' "$out" | sv_jget id)" 'the different build error id'
  assert_eq 'the installed Underground is not the same build as this checkout' "$(printf '%s' "$out" | sv_jget text)" 'the different build text'
  assert_eq 'use the checkout of the installed revision; nothing was changed' "$(printf '%s' "$out" | sv_jget do)" 'the different build action'
  [[ ! -e $SV_DATA/services.state.json && ! -e $SV_DATA/services.applied.json && ! -e $SV_DATA/services.switch.json ]] ||
    fail 'a different build changed state'
  cp "$UG_REPO_ROOT/core/lib/services.rb" "$SV_ROOT/lib/services.rb"
  mv "$SV_ROOT/lib/code_search.json" "$SV_T/saved-code-search"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json on one 2>"$SV_T/version.err") || rc=$?
  assert_eq 77 "$rc" 'an incomplete installed build is refused'
  assert_eq handover-version "$(printf '%s' "$out" | sv_jget id)" 'missing runtime file error id'
  [[ ! -e $SV_DATA/services.state.json && ! -e $SV_DATA/services.applied.json && ! -e $SV_DATA/services.switch.json ]] ||
    fail 'an incomplete build changed state'
  mv "$SV_T/saved-code-search" "$SV_ROOT/lib/code_search.json"
  mv "$SV_ROOT/lib/known_hosts" "$SV_T/original-pin"
  printf '127.0.0.1 ssh-ed25519 AAAAreplaced\n' >"$SV_ROOT/lib/known_hosts"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json on one 2>"$SV_T/version.err") || rc=$?
  assert_eq 77 "$rc" 'a replaced installed host key is refused'
  assert_eq handover-version "$(printf '%s' "$out" | sv_jget id)" 'a different host key fails before migration'
  mv "$SV_T/original-pin" "$SV_ROOT/lib/known_hosts"
  rc=0
  out=$(SV_AS=owner /usr/bin/ruby -r "$SV_T/etc.rb" "$UG_REPO_ROOT/migrate/ug-migrate" handover --config "$SV_T/host.yml" --json status 2>"$SV_T/version.err") || rc=$?
  assert_eq 64 "$rc" 'a matching installed build passes the version check'
  assert_eq usage "$(printf '%s' "$out" | sv_jget id)" 'the matching build reaches normal usage handling'
}
