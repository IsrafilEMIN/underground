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

t_47_29() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  mkdir -p "$IN47_ROOT/recovery" || fail 'cannot make the recovery folder'
  chmod 700 "$IN47_ROOT/recovery"
  write_recovery_state() {
    printf '%s\n' "$1" >"$IN47_ROOT/recovery/state.json" || fail 'cannot write the recovery state'
    chmod 600 "$IN47_ROOT/recovery/state.json"
  }
  in47_write_wish "$c1" "[$(in47_tool demo 2.0.0)]"
  write_recovery_state '{"format":1,"tools":{"demo":{"pending":{"version":"2.0.0","stage":"trial"}}}}'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a pending recovery trial is handled ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'a pending trial does not call the installer'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'a pending trial records exit 75'
  assert_contains 'trial in progress for demo@2.0.0' "$(in47_result '.tools[0].text')" 'a pending trial gives its text'
  write_recovery_state '{"format":1,"tools":{"other":{"blocked":{"reason":"fixture"}}}}'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a blocked recovery tool is handled ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'a blocked recovery tool does not call the installer'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'a blocked recovery tool records exit 75'
  assert_contains 'recovery blocked for other' "$(in47_result '.tools[0].text')" 'a blocked recovery tool gives its text'
  write_recovery_state '{"format":1,"tools":{"other":{"cleanup":{"keep_slot":"1.0.0"}}}}'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a recovery cleanup is handled ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'a recovery cleanup does not call the installer'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'a recovery cleanup records exit 75'
  assert_contains 'recovery cleanup pending for other' "$(in47_result '.tools[0].text')" 'a recovery cleanup gives its text'
  write_recovery_state '{'
  in47_tools_run
  assert_eq 0 "$in47_rc" "damaged recovery JSON is handled ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'damaged recovery JSON does not call the installer'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'damaged recovery JSON records exit 75'
  assert_contains 'recovery state is damaged' "$(in47_result '.tools[0].text')" 'damaged recovery JSON gives the damaged text'
  printf '{"format":1,"tools":{}}\n' >"$IN47_ROOT/recovery-target.json" || fail 'cannot write the recovery link target'
  rm -f "$IN47_ROOT/recovery/state.json"
  ln -s "$IN47_ROOT/recovery-target.json" "$IN47_ROOT/recovery/state.json" || fail 'cannot make the recovery state link'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a linked recovery state is handled ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'a linked recovery state does not call the installer'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'a linked recovery state records exit 75'
  assert_contains 'recovery state is damaged' "$(in47_result '.tools[0].text')" 'a linked recovery state gives the damaged text'
  rm -f "$IN47_ROOT/recovery/state.json"
  write_recovery_state '{"format":1,"tools":{"demo":{"held":{"version":"2.0.0"}}}}'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a held recovery selection is handled ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'a held selection does not call the installer'
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'a held selection records exit 2'
  assert_contains 'rejected selection held for demo@2.0.0' "$(in47_result '.tools[0].text')" 'a held selection gives its text'
  in47_reply demo 0
  write_recovery_state '{"format":1,"tools":{"demo":{"held":null}}}'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a resolved hold is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'a resolved hold calls the installer once'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'a resolved hold installs the tool'
  assert_eq '' "$(in47_result '.tools[0].text')" 'a resolved hold has empty text'
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  mkdir -p "$IN47_CORE/recovery" || fail 'cannot make the installer recovery folder'
  chmod 700 "$IN47_CORE/recovery"
  printf '%s\n' '{"format":1,"tools":{"demo":{"pending":{"version":"1.0.0","stage":"trial"}}}}' >"$IN47_CORE/recovery/state.json" ||
    fail 'cannot write the installer recovery state'
  chmod 600 "$IN47_CORE/recovery/state.json"
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 75 "$IN47_RC" 'the installer refuses a pending recovery trial'
  assert_contains 'trial in progress for demo@1.0.0' "$IN47_ERR" 'the installer names the pending trial'
  [[ ! -e $IN47_STORE/demo/1.0.0 ]] || fail 'a pending trial creates no version folder'
  [[ ! -e $IN47_STORE/install.log ]] || fail 'a pending trial writes no install log'
  in47_cleanup_fixture
}

t_47_30() {
  ug_mktemp_dir
  local CT_STATUS_ROOT=$UG_TMPDIR/root
  local CT_STATUS_DATA=$CT_STATUS_ROOT/owner
  local CT_STATUS_PUB=$UG_TMPDIR/status/underground.json
  local CT_STATUS_CONFIG=$UG_TMPDIR/host.yml
  mkdir -p "$CT_STATUS_ROOT/owner" "$CT_STATUS_ROOT/wish" "$CT_STATUS_ROOT/tools" "$UG_TMPDIR/status" || fail 'make status fixture'
  chmod 700 "$CT_STATUS_DATA"
  chmod 755 "$CT_STATUS_ROOT" "$CT_STATUS_ROOT/wish" "$CT_STATUS_ROOT/tools" "$UG_TMPDIR/status"
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' "$(ca_test_name "$(id -un)")" "$CT_STATUS_ROOT" >"$CT_STATUS_CONFIG"
  printf '%s\n' '{"format":1,"tools":{"demo":{"running":"2.0.0","accepted":"1.0.0","pending":"2.0.0","stage":"trial","held":"3.0.0","cleanup_pending":true,"blocked":true},"Bad Name":{"accepted":"1.0.0"},"badver":{"pending":"../x","stage":"trial"}}}' >"$CT_STATUS_ROOT/recovery.json" ||
    fail 'write recovery metadata'
  chmod 644 "$CT_STATUS_ROOT/recovery.json"
  ct_status_record
  assert_contains '"name":"recovery demo"' "$CT_REC" 'recovery metadata adds a fact'
  assert_contains 'trial 2.0.0' "$CT_REC" 'the recovery fact gives the trial stage'
  assert_contains 'accepted 1.0.0' "$CT_REC" 'the recovery fact gives the accepted version'
  assert_contains 'held 3.0.0' "$CT_REC" 'the recovery fact gives the held version'
  assert_contains 'cleanup pending' "$CT_REC" 'the recovery fact gives the pending cleanup'
  assert_contains 'blocked' "$CT_REC" 'the recovery fact gives the block'
  [[ $CT_REC != *'Bad Name'* ]] || fail 'an unsafe recovery tool name is ignored'
  [[ $CT_REC != *'../x'* ]] || fail 'an unsafe recovery version is ignored'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" 'ug-status exits 0 for a recovery fact'
  assert_contains 'recovery demo:' "$out" 'ug-status shows the recovery fact in plain text'
  printf '{\n' >"$CT_STATUS_ROOT/recovery.json"
  ct_status_record
  [[ $CT_REC != *'recovery demo'* ]] || fail 'invalid recovery metadata adds no fact'
  printf '%s\n' '{"format":1,"tools":{"demo":{"accepted":"1.0.0"}}}' >"$CT_STATUS_ROOT/recovery-target.json" ||
    fail 'write recovery link target'
  rm -f "$CT_STATUS_ROOT/recovery.json"
  ln -s "$CT_STATUS_ROOT/recovery-target.json" "$CT_STATUS_ROOT/recovery.json" || fail 'make recovery metadata link'
  ct_status_record
  [[ $CT_REC != *'recovery demo'* ]] || fail 'linked recovery metadata adds no fact'
  rm -f "$CT_STATUS_ROOT/recovery.json"
  ct_status_record
  [[ $CT_REC != *'recovery demo'* ]] || fail 'missing recovery metadata adds no fact'
}

t_47_31() {
  cp_fixture
  cp_tools
  printf 'a\n' >"$CP_SRC/a.txt"
  printf '#!/bin/sh\n' >"$CP_SRC/trial.sh"
  chmod 755 "$CP_SRC/trial.sh"
  printf 'plan\n' >"$CP_SRC/plan.md"
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: a.txt
    to: .config/a.txt
recovery:
  stateless:
    - beta
  trial:
    alpha: trial.sh
  external:
    alpha: plan.md
  dependencies:
    alpha:
      - beta
  shared:
    - [alpha, beta]
YAML
  cp_run 0
  cp_ok
  assert_eq '.config/a.txt' "$(cp_list placed)" 'recovery files are not placed'
  [[ -f $CP_STORE/$CP_COMMIT/places.yml && ! -L $CP_STORE/$CP_COMMIT/places.yml ]] || fail 'the commit stores places.yml'
  assert_eq 444 "$(ug_mode "$CP_STORE/$CP_COMMIT/places.yml")" 'the stored places.yml is mode 444'
  [[ -f $CP_STORE/$CP_COMMIT/trial.sh && ! -L $CP_STORE/$CP_COMMIT/trial.sh ]] || fail 'the commit stores the trial file'
  assert_eq 555 "$(ug_mode "$CP_STORE/$CP_COMMIT/trial.sh")" 'the stored trial file is mode 555'
  [[ -f $CP_STORE/$CP_COMMIT/plan.md && ! -L $CP_STORE/$CP_COMMIT/plan.md ]] || fail 'the commit stores the external plan'
  assert_eq 444 "$(ug_mode "$CP_STORE/$CP_COMMIT/plan.md")" 'the stored external plan is mode 444'
  printf 'recovery:\n  bogus: 1\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'an unknown recovery field is refused'
  printf 'recovery:\n  stateless: beta\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a non-list stateless field is refused'
  printf 'recovery:\n  stateless:\n    - gamma\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'stateless must name listed tools'
  printf 'recovery:\n  trial:\n    gamma: trial.sh\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'trial must name listed tools'
  printf 'recovery:\n  trial:\n    alpha: ../x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a trial path must be plain and relative'
  printf 'recovery:\n  external:\n    gamma: plan.md\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'external must name listed tools'
  printf 'recovery:\n  shared:\n    - [alpha]\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a shared group needs two tools'
  printf 'recovery:\n  dependencies:\n    gamma:\n      - alpha\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'dependencies must name listed tools'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
recovery:
  stateless:
    - alpha
YAML
  cp_run 0; cp_err 78 'a stateless tool cannot declare state'
  assert_contains 'cannot be both stateless' "$(cp_err_field message)" 'the error names the stateless conflict'
}

t_47_32() {
  ug_mktemp_dir
  local root=$UG_TMPDIR/root out rc=0
  mkdir -m 755 "$root" || fail 'cannot make recovery root'
  printf '%s\n' '{"format":1,"tools":{"demo":{"accepted":"1.0.0","pending":"2.0.0","stage":"trial","held":"3.0.0"}}}' >"$root/recovery.json"
  chmod 600 "$root/recovery.json"
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" status --root "$root" --json) || rc=$?
  assert_eq 0 "$rc" "recovery status json reads metadata ($out)"
  assert_contains '"accepted":"1.0.0"' "$out" 'recovery status json keeps accepted version'
  assert_contains '"stage":"trial"' "$out" 'recovery status json keeps trial stage'
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" status --root "$root") || rc=$?
  assert_eq 0 "$rc" "recovery status plain reads metadata ($out)"
  assert_contains 'demo: accepted 1.0.0, trial 2.0.0, held 3.0.0' "$out" 'recovery plain status lists stages'
  rm -f "$root/recovery.json"
  ln -s "$root" "$root/recovery.json" || fail 'cannot link recovery metadata'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" status --root "$root" --json 2>&1) || rc=$?
  assert_eq 77 "$rc" 'recovery status refuses linked metadata'
  assert_contains 'must be a plain protected metadata file' "$out" 'recovery status names the linked metadata'
}

t_47_33() {
  ug_mktemp_dir
  local root=$UG_TMPDIR/root out rc=0
  mkdir -m 755 "$root" || fail 'cannot make recovery root'
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" prepare --root "$root" --tool demo --version 1.0.0 2>&1) || rc=$?
  assert_eq 77 "$rc" 'recovery prepare requires root outside test mode'
  assert_contains 'trusted recovery operation must run as root' "$out" 'recovery root denial is named'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" prepare --root "$root" --test-mode --tool demo --version 1.0.0 2>&1) || rc=$?
  assert_eq 64 "$rc" 'recovery test mode requires a home'
  assert_contains '--home is needed with --test-mode' "$out" 'recovery test mode names missing home'
}

t_47_34() {
  ug_mktemp_dir
  local root=$UG_TMPDIR/root home=$UG_TMPDIR/home out rc=0
  mkdir -m 755 "$root" "$home" || fail 'cannot make recovery verify fixture'
  mkdir -m 755 "$root/tools" || fail 'cannot make recovery verify tools folder'
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" verify --root "$root" --test-mode --home "$home" --tool demo --json 2>&1) || rc=$?
  assert_eq 78 "$rc" 'recovery verify refuses a tool without accepted pair'
  assert_contains 'no accepted pair is recorded' "$out" 'recovery verify names missing accepted pair'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" verify --root "$root" --test-mode --home "$home" --tool '../bad' --json 2>&1) || rc=$?
  assert_eq 64 "$rc" 'recovery verify rejects an unsafe tool name'
  assert_contains '--tool needs a valid tool name' "$out" 'recovery verify names the bad tool'
}
