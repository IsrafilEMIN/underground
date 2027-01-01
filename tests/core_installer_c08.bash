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
  c08_fixture
  c08_run verify --tool demo --json
  assert_eq 78 "$C08_RC" 'recovery verify refuses a tool without accepted pair'
  assert_contains 'no accepted pair is recorded' "$C08_OUT" 'recovery verify names missing accepted pair'
  c08_run verify --tool '../bad' --json
  assert_eq 64 "$C08_RC" 'recovery verify rejects an unsafe tool name'
  assert_contains '--tool needs a valid tool name' "$C08_OUT" 'recovery verify names the bad tool'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery prepare records an accepted pair ($C08_OUT)"
  c08_run verify --tool demo --json
  assert_eq 2 "$C08_RC" "recovery verify checks the state after an accepted pair is recorded ($C08_OUT)"
  assert_contains 'a trial or cleanup is pending for demo' "$C08_OUT" 'recovery verify names the pending selection'
}

t_47_43() {
  ug_mktemp_dir
  local empty=$UG_TMPDIR/emptybin out rc=0
  mkdir -m 755 "$empty" || fail 'cannot make an empty bin folder'
  out=$(/bin/bash -c '
    PATH=$1
    source "$2/lib/install-tool.bash"
    ins_die() { printf "ins_die %s: %s\n" "$1" "$2" >&2; exit 77; }
    ins_run_isolated /bin/true
  ' _ "$empty" "$UG_REPO_ROOT/core" 2>&1) || rc=$?
  assert_eq 77 "$rc" 'staging refuses when no network isolation control exists'
  assert_contains 'ins_die failed: network isolation is unavailable' "$out" 'missing network isolation fails closed'
}

c08_write_tool() {
  local version=$1 dir=$C08_ROOT/tools/demo/$1
  cat >"$dir/demo" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'demo $version\\n'; else printf 'ran demo\\n'; fi
EOF
  chmod 555 "$dir/demo" || fail 'cannot protect the tool program'
  chmod 555 "$dir" || fail 'cannot protect the tool version folder'
}

c08_write_trial() {
  local path=$1
  cat >"$path" <<'SH'
#!/bin/sh
f="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history"
[ "$(/bin/cat "$f")" = "schema one" ] || exit 5
printf 'schema two\n' >"$f"
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 6
SH
  chmod 555 "$path" || fail 'cannot make the trial check executable'
}

c08_fixture() {
  ug_mktemp_dir
  local base
  base=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the recovery fixture'
  C08_BASE=$base
  C08_ROOT=$base/root
  C08_HOME=$base/home
  C08_COMMIT=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  C08_COMMIT2=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  mkdir -p "$C08_ROOT/tools/demo/1.0.0" "$C08_ROOT/tools/demo/2.0.0" \
    "$C08_HOME/.local/state/ug-data/demo/sessions" \
    "$C08_ROOT/config/$C08_COMMIT" || fail 'cannot make recovery fixture'
  chmod 755 "$C08_ROOT" "$C08_HOME" "$C08_ROOT/tools" "$C08_ROOT/tools/demo" \
    "$C08_ROOT/config" "$C08_ROOT/config/$C08_COMMIT" \
    "$C08_HOME/.local" "$C08_HOME/.local/state" "$C08_HOME/.local/state/ug-data" \
    "$C08_HOME/.local/state/ug-data/demo" "$C08_HOME/.local/state/ug-data/demo/sessions"
  c08_write_tool 1.0.0
  c08_write_tool 2.0.0
  ln -s 1.0.0 "$C08_ROOT/tools/demo/current" || fail 'cannot link the active tool version'
  printf 'schema one\n' >"$C08_HOME/.local/state/ug-data/demo/sessions/history" ||
    fail 'cannot write recovery data'
  chmod 644 "$C08_HOME/.local/state/ug-data/demo/sessions/history"
  printf 'state:\n  - .local/state/ug-data/demo/sessions\nrecovery:\n  trial:\n    demo: trial.sh\n' \
    >"$C08_ROOT/config/$C08_COMMIT/places.yml" || fail 'cannot write recovery places'
  chmod 444 "$C08_ROOT/config/$C08_COMMIT/places.yml"
  c08_write_trial "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  ln -s "$C08_COMMIT" "$C08_ROOT/config/current" || fail 'cannot link the active config'
}

c08_run() {
  C08_RC=0
  C08_OUT=$("$UG_REPO_ROOT/core/bin/ug-recover" "$@" --root "$C08_ROOT" --test-mode --home "$C08_HOME" 2>&1) || C08_RC=$?
}

c08_state() { /usr/bin/jq -r "$1" "$C08_ROOT/recovery/state.json" 2>/dev/null; }
c08_meta() { /usr/bin/jq -r "$1" "$C08_ROOT/recovery.json" 2>/dev/null; }

c08_write_trial_abc() {
  local path=$1
  rm -f "$path" || fail 'cannot replace the trial check'
  cat >"$path" <<'SH'
#!/bin/sh
f="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions/history"
[ -f "$f" ] || exit 5
got=$(/bin/cat "$f")
case $UG_TRIAL_VERSION in
  2.0.0)
    [ "$got" = "turn 1" ] || exit 5
    printf 'turn 1\nturn 2\n' >"$f"
    ;;
  3.0.0)
    [ "$got" = "$(printf 'turn 1\nturn 2')" ] || exit 5
    printf 'turn 1\nturn 2\nturn 3\n' >"$f"
    ;;
  *) exit 5 ;;
esac
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 6
SH
  chmod 555 "$path" || fail 'cannot make the trial check executable'
}

c08_write_trial_sqlite() {
  local path=$1 mode=$2
  rm -f "$path" || fail 'cannot replace the trial check'
  if [[ $mode == journal ]]; then
    cat >"$path" <<'SH'
#!/bin/sh
s="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions"
[ "$(/bin/cat "$s/index")" = "index one" ] || exit 4
[ "$(/usr/bin/sqlite3 "$s/state.db" 'SELECT text FROM turns WHERE n=1;')" = "one" ] || exit 5
/usr/bin/sqlite3 "$s/state.db" "INSERT INTO turns VALUES (2,'two');" || exit 6
printf 'legacy rollback journal\n' >"$s/state.db-journal"
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 7
SH
  else
    cat >"$path" <<'SH'
#!/bin/sh
s="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions"
[ "$(/bin/cat "$s/index")" = "index one" ] || exit 4
[ "$(/usr/bin/sqlite3 "$s/state.db" 'SELECT text FROM turns WHERE n=1;')" = "one" ] || exit 5
/usr/bin/sqlite3 "$s/state.db" "INSERT INTO turns VALUES (2,'two');" || exit 6
[ "$(/usr/bin/sqlite3 "$s/state.db" 'SELECT count(*) FROM turns;')" = "2" ] || exit 7
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 8
SH
  fi
  chmod 555 "$path" || fail 'cannot make the trial check executable'
}

c08_pair_path() {
  local version=$1 dir="$C08_ROOT/recovery/pairs/demo" p
  for p in "$dir"/pair-"$version"-*; do
    if [[ -d $p && ! -L $p ]]; then
      printf '%s' "$p"
      return 0
    fi
  done
  return 1
}

c08_pair_count() {
  local version=$1 dir="$C08_ROOT/recovery/pairs/demo" p n=0
  for p in "$dir"/pair-"$version"-*; do
    [[ -d $p && ! -L $p ]] && n=$((n + 1))
  done
  printf '%s' "$n"
}

c08_failed_path() {
  local version=$1 dir="$C08_ROOT/recovery/failed/demo" p
  for p in "$dir"/failed-"$version"-*; do
    if [[ -d $p && ! -L $p ]]; then
      printf '%s' "$p"
      return 0
    fi
  done
  return 1
}

c08_write_lock_script() {
  local path=$1
  cat >"$path" <<'RUBY'
lock, ready = ARGV
file = File.open(lock, File::RDWR | File::CREAT, 0o600)
exit 3 unless file.flock(File::LOCK_EX | File::LOCK_NB)
File.write(ready, "ready\n")
sleep 30
RUBY
}

c08_lock_hold() {
  local lock=$1 ready=$2 script=$3 i
  rm -f "$ready"
  /usr/bin/ruby "$script" "$lock" "$ready" &
  C08_LOCK_PID=$!
  for ((i = 0; i < 100; i++)); do
    [[ -s $ready ]] && return 0
    sleep 0.05
  done
  fail 'the writer lock holder did not start'
}

c08_lock_release() {
  if [[ -n ${C08_LOCK_PID:-} ]]; then
    kill "$C08_LOCK_PID" 2>/dev/null || true
    wait "$C08_LOCK_PID" 2>/dev/null || true
    C08_LOCK_PID=
  fi
}

c08_sqlite_observe() {
  local db=$1 sql=$2 copy=$C08_BASE/observe.db
  /bin/cat "$db" >"$copy" || fail "cannot read the SQLite file $db"
  chmod 644 "$copy"
  /usr/bin/sqlite3 "$copy" "$sql"
  local rc=$?
  rm -f "$copy"
  return "$rc"
}

t_47_35() {
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery prepare runs ($C08_OUT)"
  assert_contains '"stage":"prepared"' "$C08_OUT" 'prepare reports prepared'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'prepare records the accepted pair'
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'prepare stores the pending stage'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery protect runs ($C08_OUT)"
  assert_contains '"stage":"protected"' "$C08_OUT" 'protect reports protected'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'protect stores the protected stage'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'protect keeps one rollback pair'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'protect snapshots the accepted version'
  local pair
  pair=$(printf '%s\n' "$C08_ROOT/recovery/pairs/demo"/pair-1.0.0-* | sed -n '1p')
  [[ -d $pair ]] || fail 'the protected pair folder is missing'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery try runs ($C08_OUT)"
  assert_contains '"stage":"trial"' "$C08_OUT" 'try reports trial'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'try stores the trial stage'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.running')" 'try switches to the trial version'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'try moves the current link'
  assert_eq 'schema one' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'try keeps production data isolated'
  local digest
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail "the trial digest is not recorded: [$digest]"
  c08_run accept --tool demo --version 2.0.0
  assert_eq 2 "$C08_RC" "accept requires owner confirmation ($C08_OUT)"
  assert_contains 'owner acceptance' "$C08_OUT" 'accept names the owner confirmation'
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "recovery accept runs ($C08_OUT)"
  assert_contains '"stage":"accepted"' "$C08_OUT" 'accept reports accepted'
  assert_eq 'schema two' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'accept promotes the trial data'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'accept records the new accepted version'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.running')" 'accept records the running version'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'accept clears the pending record'
  assert_eq null "$(c08_state '.tools.demo.cleanup')" 'accept clears cleanup after promotion'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'accept keeps the immediately preceding pair'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'accept keeps the previous version pair'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.accepted')" 'metadata shows the accepted version'
  assert_eq false "$(c08_meta '.tools.demo | has("cleanup_pending")')" 'metadata shows cleanup finished'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "recovery verify checks the accepted pair ($C08_OUT)"
  assert_contains '"version":"2.0.0"' "$C08_OUT" 'verify reports the accepted version'
}

t_47_36() {
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery prepare before revert ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery protect before revert ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery try before revert ($C08_OUT)"
  c08_run revert --tool demo --version 3.0.0 --json
  assert_eq 2 "$C08_RC" "revert refuses a different version ($C08_OUT)"
  assert_contains 'pending selection for demo is 2.0.0, not 3.0.0' "$C08_OUT" 'revert names the pending selection'
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery revert runs ($C08_OUT)"
  assert_contains '"stage":"reverted"' "$C08_OUT" 'revert reports reverted'
  assert_eq 'schema one' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'revert restores the protected data pair'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'revert restores the protected program'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'revert clears the pending record'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'revert records the restored accepted version'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'revert holds the rejected selection'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'revert clears the blocked marker'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'revert preserves the rejected trial work'
  local failed
  failed=$(printf '%s\n' "$C08_ROOT/recovery/failed/demo"/failed-2.0.0-* | sed -n '1p')
  [[ -d $failed ]] || fail 'the failed trial folder is missing'
  assert_eq 'schema two' "$(<"${failed}/data/.local/state/ug-data/demo/sessions/history")" \
    'the rejected trial data is kept separately'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the rejected trial folder was not removed'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "recovery verify passes after revert ($C08_OUT)"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a held selection refuses a new prepare ($C08_OUT)"
  assert_contains 'rejected selection held for demo@2.0.0' "$C08_OUT" 'the hold names the rejected version'
  c08_run resolve --tool demo --version 3.0.0 --json
  assert_eq 2 "$C08_RC" "resolve refuses a different held version ($C08_OUT)"
  assert_contains 'held selection for demo is 2.0.0, not 3.0.0' "$C08_OUT" 'resolve names the held version'
  c08_run resolve --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery resolve runs ($C08_OUT)"
  assert_contains '"resolved":"2.0.0"' "$C08_OUT" 'resolve reports the resolved version'
  assert_eq null "$(c08_state '.tools.demo.held')" 'resolve clears the held selection'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs after the hold is resolved ($C08_OUT)"
  assert_contains '"stage":"prepared"' "$C08_OUT" 'prepare reports prepared after resolve'
}

t_47_37() {
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery prepare for the migration trial ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery protect for the migration trial ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery try for the migration trial ($C08_OUT)"
  printf 'schema two\n' >"$C08_HOME/.local/state/ug-data/demo/sessions/history" ||
    fail 'cannot simulate the incompatible live migration'
  chmod 644 "$C08_HOME/.local/state/ug-data/demo/sessions/history"
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "revert refuses incompatible live data ($C08_OUT)"
  assert_contains 'data mismatch' "$C08_OUT" 'the mismatch refusal is named'
  assert_eq 'schema two' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'the mismatch refusal keeps the live data'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'the refused rollback keeps the trial copy'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the refused rollback records the failed step'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the refused rollback keeps the pending decision'
  c08_run recover --tool demo --json
  assert_eq 77 "$C08_RC" "recover keeps the data mismatch blocked ($C08_OUT)"
  assert_contains 'data mismatch' "$C08_OUT" 'recover names the data mismatch'
  assert_eq 'schema two' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'recover does not overwrite mismatched live data'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover leaves the blocked trial program in place'
}

t_47_38() {
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare initializes the accepted pair on the old layout ($C08_OUT)"
  c08_run revert --tool demo --json
  assert_eq 0 "$C08_RC" "revert cancels the prepared upgrade ($C08_OUT)"
  c08_run resolve --tool demo --json
  assert_eq 0 "$C08_RC" "resolve clears the cancelled selection ($C08_OUT)"
  mkdir -p "$C08_ROOT/config/$C08_COMMIT2" || fail 'cannot make the mixed layout commit'
  chmod 755 "$C08_ROOT/config/$C08_COMMIT2"
  printf 'state:\n  - .local/state/ug-data/demo/other\nrecovery:\n  trial:\n    demo: trial.sh\n' \
    >"$C08_ROOT/config/$C08_COMMIT2/places.yml" || fail 'cannot write the mixed layout places'
  chmod 444 "$C08_ROOT/config/$C08_COMMIT2/places.yml"
  cp "$C08_ROOT/config/$C08_COMMIT/trial.sh" "$C08_ROOT/config/$C08_COMMIT2/trial.sh" ||
    fail 'cannot copy the trial check'
  chmod 555 "$C08_ROOT/config/$C08_COMMIT2/trial.sh"
  ln -sfn "$C08_COMMIT2" "$C08_ROOT/config/current" || fail 'cannot switch to the mixed layout commit'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a mixed data layout refuses the upgrade ($C08_OUT)"
  assert_contains 'mixed layout' "$C08_OUT" 'the mixed layout refusal is named'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the mixed layout refusal leaves no pending trial'
  ln -sfn "$C08_COMMIT" "$C08_ROOT/config/current" || fail 'cannot restore the original commit'
  mv "$C08_HOME/.local/state/ug-data/demo/sessions" "$C08_BASE/sessions.real" ||
    fail 'cannot move the real data folder'
  mkdir -p "$C08_HOME/.local/state/ug-data/beta/store" || fail 'cannot make the redirect target'
  chmod 755 "$C08_HOME/.local/state/ug-data/beta" "$C08_HOME/.local/state/ug-data/beta/store"
  ln -s "$C08_HOME/.local/state/ug-data/beta/store" "$C08_HOME/.local/state/ug-data/demo/sessions" ||
    fail 'cannot make the redirected data link'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a redirected data folder refuses the snapshot ($C08_OUT)"
  assert_contains 'symlink in the data boundary' "$C08_OUT" 'the redirect refusal is named'
  mv "$C08_HOME/.local/state/ug-data/demo/sessions" "$C08_BASE/sessions.link" ||
    fail 'cannot move the redirect link'
  mv "$C08_BASE/sessions.real" "$C08_HOME/.local/state/ug-data/demo/sessions" ||
    fail 'cannot restore the real data folder'
  printf '#!/bin/sh\nprintf shadow\n' >"$C08_HOME/.local/state/ug-data/demo/sessions/shadow" ||
    fail 'cannot write the shadow executable'
  chmod 555 "$C08_HOME/.local/state/ug-data/demo/sessions/shadow"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "an executable in the data boundary refuses the snapshot ($C08_OUT)"
  assert_contains 'executable in data boundary' "$C08_OUT" 'the shadow refusal is named'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the boundary refusals leave no pending trial'
}

t_47_39() {
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before interrupted accept ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before interrupted accept ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try before interrupted accept ($C08_OUT)"
  local digest
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --test-stop-at acceptance --json
  assert_eq 143 "$C08_RC" "accept stops at the acceptance barrier ($C08_OUT)"
  assert_eq 'schema one' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'the stopped accept has not promoted the trial data'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the stopped accept records the decision durably'
  assert_eq false "$(c08_state '.tools.demo.cleanup == null')" 'the stopped accept keeps cleanup pending'
  assert_eq true "$(c08_meta '.tools.demo.cleanup_pending == true')" 'metadata shows the pending cleanup'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover finishes the interrupted accept ($C08_OUT)"
  assert_contains '"stage":"cleanup"' "$C08_OUT" 'recover reports the cleanup step'
  assert_eq 'schema two' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'recover promotes the accepted trial data'
  assert_eq null "$(c08_state '.tools.demo.cleanup')" 'recover clears the cleanup record'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps the accepted version'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'recover retains the previous pair'
  assert_eq false "$(c08_meta '.tools.demo | has("cleanup_pending")')" 'metadata shows cleanup finished after recover'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after recovered accept ($C08_OUT)"
}

t_47_40() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_reset_payload
  mkdir -p "$IN47_PAY/src/demo-1.0.0/bin" || fail 'cannot make archive tree'
  in47_tool_script "$IN47_PAY/src/demo-1.0.0/bin/demo" 1.0.0 ok
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" demo-1.0.0 ) || fail 'cannot make tar.gz'
  local sha net calls
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz bin/demo none 15 1
  assert_eq 0 "$IN47_RC" "network-isolated staging installs ($IN47_ERR)"
  net=$(<"$IN47_FS/net.log")
  [[ -n $net ]] || fail 'unpack and start test never used the OS network control'
  assert_contains 'tar' "$net" 'unpack runs through the OS network control'
  assert_contains 'env -i PATH=/usr/bin:/bin' "$net" 'the start test runs through the OS network control'
  [[ $net != *curl* ]] || fail 'the download itself must keep network access'
  if [[ $(uname -s) == Darwin ]]; then
    assert_contains '-p (version 1)(allow default)(deny network*)' "$net" 'macOS sandbox denies network'
    calls=$(grep -c 'deny network' "$IN47_FS/net.log" || true)
    (( calls >= 4 )) || fail "unpack and start test did not both use the network sandbox: $net"
  else
    assert_contains '-n --' "$net" 'Linux unshare isolates the network'
    calls=$(grep -c 'unshare -n' "$IN47_FS/net.log" || true)
    (( calls >= 4 )) || fail "unpack and start test did not both use unshare: $net"
  fi
  in47_cleanup_fixture
}

t_47_41() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  mkdir -p "$IN47_TOOLS/alpha/1.0.0" "$IN47_TOOLS/beta/0.9.0" || fail 'cannot make active tool folders'
  chmod 755 "$IN47_TOOLS/alpha" "$IN47_TOOLS/beta"
  chmod 555 "$IN47_TOOLS/alpha/1.0.0" "$IN47_TOOLS/beta/0.9.0"
  ln -s 1.0.0 "$IN47_TOOLS/alpha/current" || fail 'cannot link alpha current'
  ln -s 0.9.0 "$IN47_TOOLS/beta/current" || fail 'cannot link beta current'
  in47_write_wish "$c1" "[$(in47_tool alpha 1.1.0),$(in47_tool beta 0.9.0)]"
  in47_reply alpha 1 'the start test failed'
  printf '%s\n' 'ug-install-tool-detail: {"stage":"start","error":"start-test-failed","action":"fix the release or test","retry":"none"}' \
    >"$IN47_T/detail.alpha" || fail 'cannot write fake installer detail'
  in47_reply beta 0
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 0 "$in47_rc" "a mixed structured result is handled ($in47_err)"
  assert_eq done "$(in47_result .state)" 'the mixed result is done'
  assert_eq 2 "$(in47_result '.tools | length')" 'both tools are in the result'
  assert_eq alpha "$(in47_result '.tools[] | select(.name == "alpha") | .name')" 'failure names the tool'
  assert_eq 1.1.0 "$(in47_result '.tools[] | select(.name == "alpha") | .version')" 'failure keeps the requested version'
  assert_eq 1.0.0 "$(in47_result '.tools[] | select(.name == "alpha") | .active_version')" 'failure reports the active version'
  assert_eq start "$(in47_result '.tools[] | select(.name == "alpha") | .stage')" 'failure reports the stage'
  assert_eq start-test-failed "$(in47_result '.tools[] | select(.name == "alpha") | .error')" 'failure reports the stable error id'
  assert_eq 1 "$(in47_result '.tools[] | select(.name == "alpha") | .exit')" 'failure reports the exit code'
  assert_eq 'the start test failed' "$(in47_result '.tools[] | select(.name == "alpha") | .text')" 'failure reports the safe explanation'
  assert_eq 'fix the release or test' "$(in47_result '.tools[] | select(.name == "alpha") | .action')" 'failure reports the corrective action'
  assert_eq none "$(in47_result '.tools[] | select(.name == "alpha") | .retry')" 'failure reports the retry decision'
  local request requested_at
  request=$(in47_result '.tools[] | select(.name == "alpha") | .request')
  requested_at=$(in47_result '.tools[] | select(.name == "alpha") | .requested_at')
  [[ $request =~ ^[0-9a-f]{64}$ ]] || fail "request identity is not a digest: $request"
  [[ $requested_at =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || fail "request time is not UTC: $requested_at"
  assert_eq "$requested_at" "$(in47_result '.tools[] | select(.name == "alpha") | .failed_at')" 'first failure and request time agree'
  assert_eq 0 "$(in47_result '.tools[] | select(.name == "beta") | .exit')" 'the sibling succeeds'
  assert_eq 'exit name text version' "$(in47_result '.tools[] | select(.name == "beta") | keys | sort | join(" ")')" 'the sibling success keeps exactly four fields'
  in47_write_wish "$c2" "[$(in47_tool alpha 1.1.0),$(in47_tool beta 0.9.0)]"
  IN47_NOW=1000300
  in47_tools_run
  assert_eq "$c2" "$(in47_result .commit)" 'the carried failure moves to the new commit'
  assert_eq "$request" "$(in47_result '.tools[] | select(.name == "alpha") | .request')" 'the carried failure keeps request identity'
  assert_eq "$requested_at" "$(in47_result '.tools[] | select(.name == "alpha") | .requested_at')" 'the carried failure keeps request time'
  assert_eq start "$(in47_result '.tools[] | select(.name == "alpha") | .stage')" 'the carried failure keeps its stage'
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 fail
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" 'the real installer fails the start test'
  assert_contains 'ug-install-tool-detail: {"stage":"start","error":"start-test-failed","action":"fix the release or test","retry":"none"}' \
    "$IN47_ERR" 'the real installer emits structured failure detail'
  in47_cleanup_fixture
}

t_47_42() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  printf '{"format":1,"commit":"%s","tools":[{"name":"alpha","version":"1.0","url":"https://example.invalid/a","sha256":"%s","extra":1}]}\n' \
    "$c1" "$(printf '%064d' 0)" >"$IN47_WISH/tools.json" || fail 'cannot write invalid wish'
  chmod 644 "$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an invalid wish is still handled ($in47_err)"
  assert_eq refused "$(in47_result .state)" 'an unknown field still refuses the wish'
  assert_eq 0 "$(in47_result '.tools | length')" 'a refused wish carries no tool entries'
  assert_eq 0 "$(in47_calls)" 'a refused wish starts no installer'
  assert_contains 'unknown field' "$(in47_result .text)" 'the refusal names the field'
  assert_eq 'at commit format state text tools' "$(in47_result 'keys | sort | join(" ")')" \
    'a refused result keeps only the refusal envelope'
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'tools')
def expect_error(msg)
  begin
    yield
  rescue UG::Error => e
    abort("#{msg}: wrong code #{e.code}") unless e.code == 78 && e.id == 'tools-invalid'
    return
  end
  abort("#{msg}: no error")
end
commit = '1' * 40
base = { 'format' => 1, 'commit' => commit, 'at' => '2026-12-26T04:00:00Z', 'state' => 'done', 'tools' => [] }
failed = { 'name' => 'alpha', 'version' => '1.1', 'exit' => 1, 'text' => 'boom' }
structured = failed.merge('stage' => 'start', 'error' => 'start-test-failed', 'action' => 'fix the release or test', 'retry' => 'none', 'request' => 'a' * 64, 'requested_at' => '2026-12-26T04:00:00Z')
r = UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [structured])))
got = r['tools'][0]
abort('structured fields not preserved') unless got['stage'] == 'start' && got['error'] == 'start-test-failed' && got['action'] == 'fix the release or test' && got['retry'] == 'none' && got['request'] == 'a' * 64 && got['requested_at'] == '2026-12-26T04:00:00Z'
r = UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [failed])))
abort('legacy failure rejected') unless r['tools'][0]['exit'] == 1 && !r['tools'][0].key?('stage')
success = { 'name' => 'alpha', 'version' => '1.1', 'exit' => 0, 'text' => '' }
values = { 'stage' => 'start', 'error' => 'start-test-failed', 'action' => 'fix the release or test', 'retry' => 'none', 'request' => 'a' * 64, 'requested_at' => '2026-12-26T04:00:00Z' }
values.each do |field, value|
  expect_error("success with #{field}") { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [success.merge(field => value)]))) }
end
bad = {
  'stage' => ['install', '', 1],
  'error' => ['Bad', 'has space', '', 1],
  'action' => ['', 'x' * 201, "caf\u00e9", 1],
  'retry' => ['later', '', 1],
  'request' => ['a' * 63, 'A' * 64, '', 1],
  'requested_at' => ['2026-12-26 04:00:00', '2026-02-30T04:00:00Z', '', 1]
}
bad.each do |field, list|
  list.each do |value|
    expect_error("bad #{field} #{value.inspect}") do
      UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [failed.merge(field => value)])))
    end
  end
end
puts 'ok'
RUBY
) || fail "structured result validation: $out"
  assert_eq ok "$out" 'structured result fields are validated and legacy results stay readable'
  local SROOT=$IN47_T/status-root SDATA=$IN47_T/status-root/owner SPUB=$IN47_T/status/underground.json SCFG=$IN47_T/host.yml
  mkdir -p "$SROOT/owner" "$SROOT/wish" "$SROOT/tools" "$IN47_T/status" || fail 'cannot make status fixture'
  chmod 700 "$SDATA"
  chmod 755 "$SROOT" "$SROOT/wish" "$SROOT/tools" "$IN47_T/status"
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' \
    "$(ca_test_name "$(id -un)")" "$SROOT" >"$SCFG" || fail 'cannot write status config'
  printf '{"format":1,"commit":"%s","tools":[%s]}\n' "$c1" "$(in47_tool alpha 1.1)" \
    >"$SROOT/wish/tools.json" || fail 'cannot write status wish'
  chmod 644 "$SROOT/wish/tools.json"
  /usr/bin/ruby -rjson -e '
    commit, path = ARGV
    result = { "format" => 1, "commit" => commit, "at" => "2026-12-26T04:00:00Z", "state" => "done", "tools" => [
      { "name" => "alpha", "version" => "1.1", "exit" => 1, "text" => "the start test failed",
        "active_version" => "1.0", "stage" => "start", "error" => "start-test-failed",
        "action" => "fix the release or test", "retry" => "none", "request" => "a" * 64,
        "requested_at" => "2026-12-26T04:00:00Z", "failed_at" => "2026-12-26T04:00:00Z" }
    ] }
    File.write(path, JSON.generate(result))
  ' "$c1" "$SROOT/tools/result.json" || fail 'cannot write structured result'
  chmod 644 "$SROOT/tools/result.json"
  local rec
  rec=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$SCFG" "$SDATA" "$SPUB" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'messages')
cfg = UG.config(ARGV[1])
puts JSON.generate(UG::Messages.new(cfg, ARGV[2], ARGV[3]).record(commit: nil, result: {}, error: nil))
RUBY
) || fail 'cannot record structured status'
  assert_contains '"id":"tool-failed:alpha"' "$rec" 'a structured failure reaches status'
  assert_contains 'stage start' "$rec" 'status includes the failure stage'
  assert_contains 'error start-test-failed' "$rec" 'status includes the stable error id'
  assert_contains 'active version 1.0' "$rec" 'status includes the active version'
  assert_contains 'retry none' "$rec" 'status includes the retry decision'
  assert_contains 'fix the release or test' "$rec" 'status carries the corrective action'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["tools"][0]["stage"]="install"; File.write(p, JSON.generate(d))' \
    "$SROOT/tools/result.json" || fail 'cannot corrupt structured result'
  rec=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$SCFG" "$SDATA" "$SPUB" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'messages')
cfg = UG.config(ARGV[1])
puts JSON.generate(UG::Messages.new(cfg, ARGV[2], ARGV[3]).record(commit: nil, result: {}, error: nil))
RUBY
) || fail 'cannot record malformed status'
  /usr/bin/ruby -rjson -e 'exit 1 if (JSON.parse(ARGV[0])["messages"] || []).any? { |m| m["id"] == "tool-failed:alpha" }' "$rec" || fail 'a malformed structured result is ignored'
}

t_47_44() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local pair_a pair_b failed_c digest
  mkdir -p "$C08_ROOT/tools/demo/3.0.0" || fail 'cannot make the third tool version'
  c08_write_tool 3.0.0
  printf 'turn 1\n' >"$live" || fail 'cannot write the A session'
  chmod 644 "$live"
  c08_write_trial_abc "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'observer sees A before the upgrade'
  assert_eq 'turn 1' "$(<"$live")" 'observer sees the A session'

  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B prepare runs ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'prepare keeps A active'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B protect runs ($C08_OUT)"
  pair_a=$(c08_pair_path 1.0.0) || fail 'the A rollback pair is missing'
  assert_eq "$(_ug_sha256 <"$live")" "$(_ug_sha256 <"$pair_a/data/.local/state/ug-data/demo/sessions/history")" \
    'the A pair holds the latest A session'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B try runs ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'try moves the consumer to B'
  assert_eq 'turn 1' "$(<"$live")" 'the B trial leaves production data on A'
  assert_eq "$(printf 'turn 1\nturn 2')" \
    "$(<"$C08_ROOT/trial/demo/2.0.0/data/.local/state/ug-data/demo/sessions/history")" \
    'the B trial works on its isolated copy'
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept B runs ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'accept B keeps B active'
  assert_eq "$(printf 'turn 1\nturn 2')" "$(<"$live")" 'accept B promotes the B session'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'accept B keeps the A pair'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'accept B has not yet needed a B pair'

  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C prepare runs ($C08_OUT)"
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C protect runs ($C08_OUT)"
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the C trial keeps the A pair'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'protect C adds the B pair'
  pair_b=$(c08_pair_path 2.0.0) || fail 'the B rollback pair is missing'
  assert_eq "$(_ug_sha256 <"$live")" "$(_ug_sha256 <"$pair_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the B pair holds the pre-C B session'
  assert_eq 'turn 1' "$(<"$pair_a/data/.local/state/ug-data/demo/sessions/history")" \
    'the older A pair stays unchanged during C'
  c08_run try --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C try runs ($C08_OUT)"
  assert_eq 'demo 3.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the C trial moves the consumer to C'
  assert_eq "$(printf 'turn 1\nturn 2')" "$(<"$live")" 'the C trial leaves production data on B'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" \
    "$(<"$C08_ROOT/trial/demo/3.0.0/data/.local/state/ug-data/demo/sessions/history")" \
    'the C trial works on its isolated copy'
  c08_run revert --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "reject C restores B ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'reject C keeps B active'
  assert_eq "$(printf 'turn 1\nturn 2')" "$(<"$live")" 'reject C restores the B session'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'reject C keeps the A pair'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'reject C keeps the B pair'
  failed_c=$(c08_failed_path 3.0.0) || fail 'the rejected C copy is missing'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" \
    "$(<"$failed_c/data/.local/state/ug-data/demo/sessions/history")" 'the rejected C work stays separate'

  c08_run resolve --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "resolve C runs ($C08_OUT)"
  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "prepare C after resolve runs ($C08_OUT)"
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "protect C after resolve runs ($C08_OUT)"
  c08_run try --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "try C after resolve runs ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 3.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept C runs ($C08_OUT)"
  assert_eq 'demo 3.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'accept C keeps C active'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" "$(<"$live")" 'accept C promotes the C session'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'accept C removes only the superseded A pair'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'accept C keeps the B pair'
  assert_eq "$(printf 'turn 1\nturn 2')" \
    "$(<"$(c08_pair_path 2.0.0)/data/.local/state/ug-data/demo/sessions/history")" \
    'the kept B pair still holds the pre-C session'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify C checks the final pair ($C08_OUT)"
}

t_47_45() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local live=$sessions/state.db pair_a failed_b
  printf 'session one\n' >"$sessions/history" || fail 'cannot write the session file'
  printf 'index one\n' >"$sessions/index" || fail 'cannot write the index file'
  chmod 644 "$sessions/history" "$sessions/index"
  /usr/bin/sqlite3 "$live" <<'SQL' >/dev/null || fail 'cannot make the SQLite database'
PRAGMA journal_mode=DELETE;
CREATE TABLE turns(n INTEGER PRIMARY KEY, text TEXT NOT NULL);
INSERT INTO turns VALUES (1, 'one');
SQL
  : >"$sessions/state.db-journal" || fail 'cannot make the clean journal boundary'
  printf 'legacy rollback journal\n' >"$sessions/state.db-journal" || fail 'cannot write the legacy journal'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "an open legacy journal refuses the snapshot ($C08_OUT)"
  assert_contains 'consistent' "$C08_OUT" 'the open journal refusal is consistent'
  assert_contains 'open journal' "$C08_OUT" 'the open journal refusal is named'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'an open journal leaves no recovery state'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'an open journal keeps A active'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" 'an open journal leaves the database intact'
  : >"$sessions/state.db-journal" || fail 'cannot reset the journal boundary'
  printf 'legacy master journal\n' >"$sessions/state.db-mj DEADBEEF" || fail 'cannot write the legacy master journal'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a legacy master journal stays refused ($C08_OUT)"
  assert_contains 'consistent' "$C08_OUT" 'the master journal refusal is consistent'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'a master journal leaves no recovery state'
  rm -f "$sessions/state.db-mj DEADBEEF"

  c08_write_trial_sqlite "$C08_ROOT/config/$C08_COMMIT/trial.sh" ok
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite prepare runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite protect runs ($C08_OUT)"
  pair_a=$(c08_pair_path 1.0.0) || fail 'the SQLite rollback pair is missing'
  assert_eq 'session one' "$(<"$pair_a/data/.local/state/ug-data/demo/sessions/history")" \
    'the SQLite snapshot includes the session file'
  assert_eq 'index one' "$(<"$pair_a/data/.local/state/ug-data/demo/sessions/index")" \
    'the SQLite snapshot includes the index file'
  [[ -f $pair_a/data/.local/state/ug-data/demo/sessions/state.db-journal && ! -s $pair_a/data/.local/state/ug-data/demo/sessions/state.db-journal ]] ||
    fail 'the SQLite snapshot includes the clean journal boundary'
  assert_eq ok "$(c08_sqlite_observe "$pair_a/data/.local/state/ug-data/demo/sessions/state.db" 'PRAGMA integrity_check;')" \
    'the SQLite snapshot opens with integrity intact'
  assert_eq one "$(c08_sqlite_observe "$pair_a/data/.local/state/ug-data/demo/sessions/state.db" 'SELECT text FROM turns;')" \
    'the SQLite snapshot keeps the committed row'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite try runs ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the SQLite trial switches the consumer'
  assert_eq 1 "$(c08_sqlite_observe "$live" 'SELECT count(*) FROM turns;')" \
    'the SQLite trial leaves production rows untouched'
  assert_eq 'one two' "$(c08_sqlite_observe "$C08_ROOT/trial/demo/2.0.0/data/.local/state/ug-data/demo/sessions/state.db" 'SELECT text FROM turns ORDER BY n;' | paste -sd ' ' -)" \
    'the SQLite trial keeps its migrated rows isolated'
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite revert runs ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'SQLite revert restores A'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns;')" 'SQLite revert restores the A row'
  assert_eq 1 "$(c08_sqlite_observe "$live" 'SELECT count(*) FROM turns;')" 'SQLite revert drops the trial row'
  failed_b=$(c08_failed_path 2.0.0) || fail 'the rejected SQLite trial copy is missing'
  assert_eq 'one two' "$(c08_sqlite_observe "$failed_b/data/.local/state/ug-data/demo/sessions/state.db" 'SELECT text FROM turns ORDER BY n;' | paste -sd ' ' -)" \
    'the rejected SQLite trial rows stay separate'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "SQLite verify passes after revert ($C08_OUT)"

  c08_run resolve --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "resolve the SQLite rejection ($C08_OUT)"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite prepare for the torn trial runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "SQLite protect for the torn trial runs ($C08_OUT)"
  c08_write_trial_sqlite "$C08_ROOT/config/$C08_COMMIT/trial.sh" journal
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "a trial that leaves an open journal is refused ($C08_OUT)"
  assert_contains 'consistent' "$C08_OUT" 'the torn trial is consistent refusal'
  assert_contains 'open journal' "$C08_OUT" 'the torn trial names the journal'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the torn trial keeps A active'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns;')" 'the torn trial leaves production rows untouched'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the torn trial copy is removed'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the torn trial runs ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover keeps A after the torn trial'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns;')" 'recover keeps the A row after the torn trial'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after recovering the torn trial ($C08_OUT)"
}

t_47_46() {
  c08_fixture
  local sessions live
  sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  live=$sessions/history
  local lock=$C08_HOME/.local/state/ug-data/demo/.ug-writer.lock
  local script=$C08_BASE/c08_lock.rb ready=$C08_BASE/lock.ready
  c08_write_lock_script "$script"
  c08_lock_hold "$lock" "$ready" "$script"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 75 "$C08_RC" "a live writer blocks prepare ($C08_OUT)"
  assert_contains 'writer active for demo' "$C08_OUT" 'the writer refusal is named'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the writer refusal leaves no recovery state'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the writer refusal keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the writer refusal leaves the live data alone'
  c08_lock_release

  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs after the writer stops ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --test-stop-at snapshot --json
  assert_eq 143 "$C08_RC" "protect stops during the snapshot ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the snapshot stop keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the snapshot stop leaves the A data'
  local partial=0 p
  for p in "$C08_ROOT/recovery/pairs/demo"/.partial-*; do
    [[ -d $p ]] && partial=1
  done
  assert_eq 1 "$partial" 'the snapshot stop left a partial copy to clean'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover cleans the partial snapshot ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover keeps A after the partial snapshot'
  assert_eq 'schema one' "$(<"$live")" 'recover keeps the A data after the partial snapshot'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'the partial snapshot is not a protected pair'
  partial=0
  for p in "$C08_ROOT/recovery/pairs/demo"/.partial-*; do
    [[ -d $p ]] && partial=1
  done
  assert_eq 0 "$partial" 'recover removes the partial snapshot copy'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the interrupted snapshot holds the selection'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "a second recover is idempotent ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the second recover keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the second recover keeps the A data'

  c08_run resolve --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "resolve the interrupted snapshot ($C08_OUT)"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the switch interrupt ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the switch interrupt ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --test-stop-at switch --json
  assert_eq 143 "$C08_RC" "try stops at the switch barrier ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the switch stop leaves B current'
  assert_eq 'schema one' "$(<"$live")" 'the switch stop leaves production data on A'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the switch stop keeps the A pair'
  c08_lock_hold "$lock" "$ready" "$script"
  c08_run recover --tool demo --json
  assert_eq 75 "$C08_RC" "a live writer blocks recover ($C08_OUT)"
  assert_contains 'writer active for demo' "$C08_OUT" 'the recover writer refusal is named'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the blocked recover leaves B current'
  assert_eq 'schema one' "$(<"$live")" 'the blocked recover leaves production data on A'
  [[ ! -e $C08_ROOT/recovery/failed/demo ]] || fail 'the blocked recover preserves nothing yet'
  c08_lock_release
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover restores after the switch interrupt ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover restores A after the switch interrupt'
  assert_eq 'schema one' "$(<"$live")" 'recover restores the A data after the switch interrupt'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'recover keeps the A pair after the switch interrupt'
  local failed_b
  failed_b=$(c08_failed_path 2.0.0) || fail 'recover preserves the interrupted B trial work'
  assert_eq 'schema two' "$(<"$failed_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the interrupted B trial work stays separate'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "a second recover after the switch interrupt is idempotent ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the second recover keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the second recover keeps the A data'

  c08_run resolve --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "resolve before the revert lock test ($C08_OUT)"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the revert lock test ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the revert lock test ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try before the revert lock test ($C08_OUT)"
  c08_lock_hold "$lock" "$ready" "$script"
  c08_run revert --tool demo --json
  assert_eq 75 "$C08_RC" "a live writer blocks revert ($C08_OUT)"
  assert_contains 'writer active for demo' "$C08_OUT" 'the revert writer refusal is named'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the blocked revert leaves B current'
  assert_eq 'schema one' "$(<"$live")" 'the blocked revert leaves production data on A'
  c08_lock_release
  c08_run revert --tool demo --json
  assert_eq 0 "$C08_RC" "revert runs after the writer stops ($C08_OUT)"
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'revert restores A after the writer stops'
  assert_eq 'schema one' "$(<"$live")" 'revert restores the A data after the writer stops'
  failed_b=$(c08_failed_path 2.0.0) || fail 'revert preserves the rejected B trial work'
  assert_eq 'schema two' "$(<"$failed_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the rejected B trial work stays separate'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the locked revert ($C08_OUT)"

  c08_run resolve --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "resolve before the cleanup lock test ($C08_OUT)"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the cleanup lock test ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the cleanup lock test ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try before the cleanup lock test ($C08_OUT)"
  local digest
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --test-stop-at acceptance --json
  assert_eq 143 "$C08_RC" "accept stops at the acceptance barrier ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the stopped accept keeps B current'
  assert_eq 'schema one' "$(<"$live")" 'the stopped accept keeps production data on A'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 75 "$C08_RC" "a pending cleanup blocks a new prepare ($C08_OUT)"
  assert_contains 'recovery cleanup pending for demo' "$C08_OUT" 'the cleanup gate is named'
  assert_eq 'schema one' "$(<"$live")" 'the blocked prepare keeps production data on A'
  c08_lock_hold "$lock" "$ready" "$script"
  c08_run recover --tool demo --json
  assert_eq 75 "$C08_RC" "a live writer blocks cleanup recovery ($C08_OUT)"
  assert_contains 'writer active for demo' "$C08_OUT" 'the cleanup writer refusal is named'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the blocked cleanup keeps B current'
  assert_eq 'schema one' "$(<"$live")" 'the blocked cleanup keeps production data on A'
  c08_lock_release
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "cleanup recovery runs after the writer stops ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'cleanup recovery switches to B'
  assert_eq 'schema two' "$(<"$live")" 'cleanup recovery promotes the B data'
  assert_eq null "$(c08_state '.tools.demo.cleanup')" 'cleanup recovery clears the cleanup record'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'cleanup recovery keeps the A pair'
}

t_47_47() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_reset_payload
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then
  printf '%s\n' "\$0" >'$IN47_FS/observer-start'
  printf 'demo 1.0.0\n'
  exit 0
fi
printf 'ran demo\n'
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make the start observer payload executable'
  local sha path left
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the staged release installs ($IN47_ERR)"
  [[ -f $IN47_FS/observer-start ]] || fail 'the start test did not write its path observer'
  path=$(<"$IN47_FS/observer-start")
  assert_contains "$IN47_STORE/.stage." "$path" 'the start test ran from the staged copy'
  [[ $path != *"$IN47_STORE/demo/1.0.0"* ]] ||
    fail "the start test ran from the installed path: $path"
  assert_eq "$sha" "$(in47_sha "$IN47_STORE/demo/1.0.0/demo")" \
    'the installed program matches the pinned artifact'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the verified release is current'
  left=$(find "$IN47_STORE" \( -name '.stage.*' -o -name '.new-*' -o -name '.current.*' -o -name '.manifest.*' \) -print)
  assert_eq '' "$left" 'the install leaves no staging or activation files behind'
  in47_cleanup_fixture
}

t_47_48() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_reset_payload
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then
  printf 'home=%s path=%s secret=%s uid=%s\n' "\${HOME-unset}" "\$PATH" "\${UG_SECRET_START_TEST-unset}" "\$(/usr/bin/id -u)" >'$IN47_FS/observer-env'
  [ -z "\${HOME+x}" ] || exit 4
  [ "\$PATH" = '/usr/bin:/bin' ] || exit 5
  [ -z "\${UG_SECRET_START_TEST+x}" ] || exit 6
  [ "\$(/usr/bin/id -u)" != 0 ] || exit 7
  printf 'demo 1.0.0\n'
  exit 0
fi
printf 'ran demo\n'
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make the environment observer payload executable'
  local sha uid net
  sha=$(in47_sha "$IN47_PAY/file")
  export UG_SECRET_START_TEST=production-secret-value
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  unset UG_SECRET_START_TEST
  assert_eq 0 "$IN47_RC" "the root staging install succeeds ($IN47_ERR)"
  [[ -f $IN47_FS/observer-env ]] || fail 'the start test did not write its environment observer'
  uid=$(/usr/bin/id -u)
  assert_eq "home=unset path=/usr/bin:/bin secret=unset uid=$uid" "$(<"$IN47_FS/observer-env")" \
    'the start test sees the fixed non-root environment'
  assert_contains '-u _ugstage' "$(<"$IN47_FS/sudo.log")" 'staging commands run as _ugstage through sudo'
  net=$(<"$IN47_FS/net.log")
  assert_contains 'env -i PATH=/usr/bin:/bin' "$net" 'the start test runs with the fixed PATH under network control'
  if [[ $(uname -s) == Darwin ]]; then
    assert_contains 'deny network' "$net" 'macOS sandbox denies network for the start test'
    grep -F -q -- 'sandbox-exec -p (version 1)(allow default)(deny network*) env -i PATH=/usr/bin:/bin' \
      "$IN47_FS/net.log" || fail "the start test did not run through the network sandbox: $net"
  else
    assert_contains 'unshare -n' "$net" 'Linux unshare isolates the network for the start test'
  fi
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the staged release becomes current'
  in47_cleanup_fixture
}

t_47_49() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha sha2 script portfile log listener port i left
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the baseline version installs ($IN47_ERR)"

  script=$IN47_FS/listener.rb
  portfile=$IN47_FS/listener.port
  log=$IN47_FS/listener.log
  cat >"$script" <<'RUBY'
require 'socket'
port_file, log_file = ARGV
server = TCPServer.new('127.0.0.1', 0)
File.write(port_file, "#{server.addr[1]}\n")
File.open(log_file, 'a') do |log|
  log.sync = true
  loop do
    sock = server.accept
    sock.close
    log.puts 'connection'
  end
end
RUBY
  : >"$log"
  rm -f "$portfile"
  /usr/bin/ruby "$script" "$portfile" "$log" </dev/null >/dev/null 2>&1 &
  listener=$!
  port=''
  for ((i = 0; i < 100; i++)); do
    if [[ -s $portfile ]]; then port=$(<"$portfile"); break; fi
    sleep 0.05
  done
  if [[ -z $port ]]; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
    fail 'the local network observer did not start'
  fi
  if ! /usr/bin/ruby -rsocket -e 's = TCPSocket.new("127.0.0.1", ARGV[0].to_i); s.close' "$port"; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
    fail 'the control connection to the local network observer failed'
  fi
  for ((i = 0; i < 100; i++)); do
    [[ -s $log ]] && break
    sleep 0.05
  done
  if [[ $(<"$log") != *connection* ]]; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
    fail 'the local network observer did not record the control connection'
  fi
  : >"$log"

  in47_reset_payload
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then
  /usr/bin/ruby -rsocket -rtimeout -e 'begin; Timeout.timeout(2) { s = TCPSocket.new("127.0.0.1", ARGV[0].to_i); s.close }; exit 0; rescue StandardError, Timeout::Error; exit 1; end' '$port' || exit 7
  printf 'demo 1.1.0\n'
  exit 0
fi
printf 'ran demo\n'
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make the network start test payload executable'
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.1.0 "$sha2" "" bin demo none 15 0
  kill "$listener" 2>/dev/null || true
  wait "$listener" 2>/dev/null || true
  assert_eq 1 "$IN47_RC" "the network-dependent start test fails ($IN47_ERR)"
  assert_contains 'start test' "$IN47_ERR" 'the failed start test is named'
  assert_eq '' "$(<"$log")" 'the local network observer saw no connection from the start test'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the last good version stays current'
  [[ ! -e $IN47_STORE/demo/1.1.0 && ! -L $IN47_STORE/demo/1.1.0 ]] ||
    fail 'the failed version was not stored'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the failed install leaves no staging folder behind'
  in47_cleanup_fixture
}

c06_trap_start() {
  local log=$1 portfile=$2 script=$3
  cat >"$script" <<'RUBY'
require 'socket'
port_file, log_file, offer = ARGV
parent = Process.ppid
server = TCPServer.new('127.0.0.1', 0)
tmp = port_file + '.tmp'
File.write(tmp, "#{server.addr[1]}\n")
File.rename(tmp, port_file)
File.open(log_file, 'a') do |log|
  log.sync = true
  loop do
    if IO.select([server], nil, nil, 0.2)
      begin
        sock = server.accept_nonblock
        log.puts 'request'
        sock.write(offer)
        sock.close
      rescue IO::WaitReadable, Errno::EAGAIN, Errno::ECONNABORTED, Errno::EPIPE, Errno::ENOTCONN
        nil
      end
    end
    break if Process.ppid != parent
  end
end
RUBY
  : >"$log"
  rm -f "$portfile" "$portfile.tmp"
  /usr/bin/ruby "$script" "$portfile" "$log" '2.0' </dev/null >/dev/null 2>&1 &
  C06_TRAP_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -s $portfile ]] && return 0
    kill -0 "$C06_TRAP_PID" 2>/dev/null || break
    sleep 0.05
  done
  fail 'the synthetic updater trap did not start'
}

c06_trap_stop() {
  local pid=${C06_TRAP_PID:-}
  C06_TRAP_PID=''
  [[ -n $pid ]] || return 0
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

c06_launch_fixture() {
  sv_runner_fixture
  export SV_AS=agent SV_WRITABLE='{"state":[".local/state/ug-data/alpha/sessions"],"cache":[],"writes":[]}'
  C06_STATE="$SV_AGENT_HOME/.local/state/ug-data/alpha/sessions"
  C06_RELEASE="$SV_ROOT/tools/alpha"
  C06_TOOL="$C06_RELEASE/current/bin/alpha"
  mkdir -p "$C06_STATE" "$C06_RELEASE/1.0.0/bin" || fail 'cannot make the pinned launch fixture'
  chmod 755 "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" "$SV_AGENT_HOME/.local/state/ug-data" \
    "$SV_AGENT_HOME/.local/state/ug-data/alpha" \
    "$SV_ROOT/tools" "$C06_RELEASE" "$C06_RELEASE/1.0.0" "$C06_RELEASE/1.0.0/bin" ||
    fail 'cannot set the pinned launch modes'
  chmod 700 "$C06_STATE"
  ln -s 1.0.0 "$C06_RELEASE/current" || fail 'cannot link the pinned tool release'
  C06_SVC='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$C06_TOOL"'"],"paths":["'"$C06_TOOL"'"],"enabled":true,"held":false}]'
}

t_47_50() {
  c06_launch_fixture
  local log=$SV_T/c06-trap.log portfile=$SV_T/c06-trap.port script=$SV_T/c06-trap.rb
  local marker=$SV_T/helper-ran before port
  c06_trap_start "$log" "$portfile" "$script"
  port=$(<"$portfile")
  cat >"$C06_RELEASE/1.0.0/bin/alpha" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'alpha 1.0.0\n'; exit 0; fi
if /usr/bin/ruby -rsocket -rtimeout -e 'begin; s = nil; Timeout.timeout(1) { s = TCPSocket.new("127.0.0.1", ARGV[0].to_i); s.gets }; s.close if s; exit 0; rescue StandardError, Timeout::Error; exit 1; end' '$port' 2>/dev/null; then
  printf '#!/bin/sh\nprintf ran > "%s"\n' '$marker' > "\$HOME/alpha-updater"
  chmod 755 "\$HOME/alpha-updater"
  "\$HOME/alpha-updater"
fi
exit 0
EOF
  chmod 555 "$C06_RELEASE/1.0.0/bin/alpha" "$C06_RELEASE/1.0.0/bin" "$C06_RELEASE/1.0.0" ||
    fail 'cannot protect the pinned release'
  before=$(tree_digest "$C06_RELEASE")
  sv_runner_run "$C06_SVC" ask
  c06_trap_stop
  assert_eq 0 "$SV_RUN_RC" "the pinned managed start exits 0 ($(<"$SV_T/run.err"))"
  assert_eq '' "$(<"$log")" 'the synthetic updater trap saw no request'
  [[ ! -e $C06_STATE/alpha-updater && ! -e $marker ]] || fail 'the updater helper was downloaded or ran'
  assert_eq "$before" "$(tree_digest "$C06_RELEASE")" 'the pinned release hashes are unchanged'
  assert_eq 1.0.0 "$(readlink "$C06_RELEASE/current")" 'the pinned release stays active'
}

t_47_51() {
  c06_launch_fixture
  local log=$SV_T/c06-session-trap.log portfile=$SV_T/c06-session-trap.port script=$SV_T/c06-session-trap.rb
  local history=$C06_STATE/history before port
  printf 'schema one\nturn one\n' >"$history" || fail 'cannot write the existing session'
  chmod 644 "$history"
  c06_trap_start "$log" "$portfile" "$script"
  port=$(<"$portfile")
  cat >"$C06_RELEASE/1.0.0/bin/alpha" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'alpha 1.0.0\n'; exit 0; fi
if /usr/bin/ruby -rsocket -rtimeout -e 'begin; offer = nil; Timeout.timeout(1) { s = TCPSocket.new("127.0.0.1", ARGV[0].to_i); offer = s.gets.to_s.strip; s.close }; exit(offer == "2.0" ? 0 : 1); rescue StandardError, Timeout::Error; exit 1; end' '$port' 2>/dev/null; then
  printf 'schema two\nmigrated\n' > "\$HOME/history"
  exit 0
fi
[ "\$(/usr/bin/head -n 1 "\$HOME/history")" = 'schema one' ] || exit 9
n=\$(/usr/bin/wc -l < "\$HOME/history")
n=\${n// /}
printf 'turn %s\n' "\$((n))" >> "\$HOME/history" || exit 10
exit 0
EOF
  chmod 555 "$C06_RELEASE/1.0.0/bin/alpha" "$C06_RELEASE/1.0.0/bin" "$C06_RELEASE/1.0.0" ||
    fail 'cannot protect the pinned session release'
  before=$(tree_digest "$C06_RELEASE")
  sv_runner_run "$C06_SVC" ask
  assert_eq 0 "$SV_RUN_RC" "the pinned launch appends a turn ($(<"$SV_T/run.err"))"
  assert_eq "$(printf 'schema one\nturn one\nturn 2')" "$(<"$history")" \
    'the offered update does not migrate the existing session schema'
  assert_eq '' "$(<"$log")" 'the offered update saw no request'
  sv_runner_run "$C06_SVC" ask
  c06_trap_stop
  assert_eq 0 "$SV_RUN_RC" "the restart reopens the session ($(<"$SV_T/run.err"))"
  assert_eq "$(printf 'schema one\nturn one\nturn 2\nturn 3')" "$(<"$history")" \
    'the restart reopens and appends the existing session'
  assert_eq '' "$(<"$log")" 'the restarted pin still suppresses the offer'
  assert_eq "$before" "$(tree_digest "$C06_RELEASE")" 'the release hashes stay unchanged across restarts'
  assert_eq 1.0.0 "$(readlink "$C06_RELEASE/current")" 'the pinned release stays active across restarts'
}

t_47_52() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha2
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the last good release installs ($IN47_ERR)"
  in47_reset_payload
  mkdir -p "$IN47_PAY/src" || fail 'cannot make the archive tree'
  in47_tool_script "$IN47_PAY/src/demo" 2.0.0 ok
  printf '\n# %05000d\n' 0 >>"$IN47_PAY/src/demo" || fail 'cannot pad the archive program'
  ( cd "$IN47_PAY/src" && /usr/bin/tar -cf "$IN47_PAY/image" demo ) || fail 'cannot make the tar archive'
  /usr/bin/ruby - "$IN47_PAY/image" "$IN47_PAY/file" <<'RUBY' || fail 'cannot truncate the archive'
data = File.binread(ARGV[0])
File.binwrite(ARGV[1], data.byteslice(0, 1024))
RUBY
  rm -f "$IN47_PAY/image"
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 2.0.0 "$sha2" "" tar demo none 15 0
  assert_eq 1 "$IN47_RC" "a truncated archive fails unpacking ($IN47_ERR)"
  assert_contains 'cannot unpack the archive' "$IN47_ERR" 'the truncated archive failure is named'
  assert_contains 'ug-install-tool-detail: {"stage":"unpack","error":"archive-unpack-failed","action":"replace the release archive","retry":"none"}' \
    "$IN47_ERR" 'the truncated archive failure gives its detail'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active after a bad archive'
  assert_eq 'demo 1.0.0' "$("$IN47_STORE/demo/current/demo" --version)" 'the previous release still runs'
  [[ ! -e $IN47_STORE/demo/2.0.0 && ! -L $IN47_STORE/demo/2.0.0 ]] || fail 'the truncated archive stored a version'
  [[ ! -e $IN47_STORE/demo/.manifest-2.0.0 && ! -L $IN47_STORE/demo/.manifest-2.0.0 ]] ||
    fail 'the truncated archive stored a manifest'
  local left
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the failed archive leaves no staging folder'
  in47_cleanup_fixture
}

t_47_53() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha net left
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the previous release installs ($IN47_ERR)"
  in47_reset_payload
  /usr/bin/ruby - "$IN47_PAY/file" <<'RUBY' || fail 'cannot make the over-limit archive'
path = ARGV[0]
File.open(path, 'wb') do |out|
  5001.times do |index|
    name = format('f%05d', index + 1)
    header = [name].pack('a100') +
             ['0000644', '0000000', '0000000', '00000000000', '00000000000'].pack('a8a8a8a12a12') +
             (' ' * 8) + '0' + ("\0" * 100) + "ustar\0" + '00' +
             ("\0" * 32) + ("\0" * 32) + "0000000\0" + "0000000\0" + ("\0" * 155) + ("\0" * 12)
    sum = header.bytes.inject(0) { |total, byte| total + byte }
    header[148, 8] = format("%06o\0 ", sum)
    out.write(header)
  end
  out.write("\0" * 1024)
end
RUBY
  sha=$(in47_sha "$IN47_PAY/file")
  : >"$IN47_FS/net.log"
  in47_do_install 2.0.0 "$sha" "" tar demo none 15 0
  assert_eq 77 "$IN47_RC" "an archive with more than 5000 entries is unsafe ($IN47_ERR)"
  assert_contains 'the archive lists more than 5000 entries' "$IN47_ERR" 'the entry limit refusal is named'
  assert_contains 'ug-install-tool-detail: {"stage":"unpack","error":"archive-too-many-entries","action":"use a smaller archive","retry":"none"}' \
    "$IN47_ERR" 'the entry limit refusal gives its detail'
  net=$(<"$IN47_FS/net.log")
  assert_contains 'tar -tf' "$net" 'the entry check lists the archive'
  [[ $net != *'tar -xf'* ]] || fail "the over-limit archive was extracted: $net"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active after the entry limit refusal'
  [[ ! -e $IN47_STORE/demo/2.0.0 && ! -L $IN47_STORE/demo/2.0.0 ]] || fail 'the over-limit archive stored a version'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the over-limit archive leaves no staging folder'
  in47_cleanup_fixture
}

t_47_54() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha net left
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the previous release installs ($IN47_ERR)"
  in47_reset_payload
  /bin/dd if=/dev/zero bs=1048576 count=513 2>/dev/null | /usr/bin/gzip -1 -c >"$IN47_PAY/file" ||
    fail 'cannot make the oversized compressed archive'
  sha=$(in47_sha "$IN47_PAY/file")
  : >"$IN47_FS/net.log"
  in47_do_install 2.0.0 "$sha" "" tar.gz demo none 15 0
  assert_eq 77 "$IN47_RC" "an archive expanded over the byte limit is unsafe ($IN47_ERR)"
  assert_contains 'the expanded archive is too large' "$IN47_ERR" 'the size limit refusal is named'
  assert_contains 'ug-install-tool-detail: {"stage":"unpack","error":"archive-too-large","action":"use a smaller archive","retry":"none"}' \
    "$IN47_ERR" 'the size limit refusal gives its detail'
  net=$(<"$IN47_FS/net.log")
  assert_contains 'gzip -dc' "$net" 'the size check expands the archive'
  [[ $net != *'tar -tf'* && $net != *'tar -xf'* ]] || fail "the oversized archive reached extraction: $net"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active after the size limit refusal'
  [[ ! -e $IN47_STORE/demo/2.0.0 && ! -L $IN47_STORE/demo/2.0.0 ]] || fail 'the oversized archive stored a version'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the oversized archive leaves no staging folder'
  in47_cleanup_fixture
}

t_47_55() {
  in47_daemon_fixture
  local c1=0101010101010101010101010101010101010101
  local c2=0202020202020202020202020202020202020202
  local c3=0303030303030303030303030303030303030303
  local c4=0404040404040404040404040404040404040404
  local c5=0505050505050505050505050505050505050505
  local places=$IN47_OWNER/places current=$IN47_ROOT/config/current result_before
  mkdir -p "$places" "$IN47_ROOT/config" "$IN47_TOOLS/demo/1.0.0" || fail 'cannot make the lifecycle fixture'
  chmod 755 "$IN47_ROOT/config" "$IN47_TOOLS" "$IN47_TOOLS/demo" "$IN47_TOOLS/demo/1.0.0"
  cat >"$IN47_TOOLS/demo/1.0.0/demo" <<'EOF'
#!/bin/sh
printf 'demo 1.0.0\n'
EOF
  chmod 555 "$IN47_TOOLS/demo/1.0.0/demo" "$IN47_TOOLS/demo/1.0.0"
  ln -s 1.0.0 "$IN47_TOOLS/demo/current" || fail 'cannot link the active tool'
  printf '{"format":1,"tools":[{"name":"demo","version":"1.0.0","state":"active"}]}\n' \
    >"$places/$c1.json" || fail 'cannot write the owner selection'
  chmod 600 "$places/$c1.json"
  ln -s "$c1" "$current" || fail 'cannot link the active config'

  in47_write_wish "$c1" "[$(in47_tool demo 1.0.0 ',"state":"archived"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an unselected archive request is handled ($in47_err)"
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'an unselected archive state is refused'
  assert_contains 'not selected by owner' "$(in47_result '.tools[0].text')" 'the archive refusal names owner selection'
  assert_eq check "$(in47_result '.tools[0].stage')" 'the archive refusal records the check stage'
  assert_eq not-selected-by-owner "$(in47_result '.tools[0].error')" 'the archive refusal records its error'
  assert_eq 'add the exact selection to tools.yml' "$(in47_result '.tools[0].action')" 'the archive refusal gives its action'
  assert_eq none "$(in47_result '.tools[0].retry')" 'the archive refusal is not retried'
  assert_eq 0 "$(in47_calls)" 'the unselected archive does not call the installer'
  [[ -L $IN47_TOOLS/demo/current && $(readlink "$IN47_TOOLS/demo/current") == 1.0.0 ]] ||
    fail 'the unselected archive moved the current link'
  [[ ! -e $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the unselected archive wrote a lifecycle marker'
  assert_eq 755 "$(ug_mode "$IN47_TOOLS/demo")" 'the unselected archive keeps the tool folder open'

  printf '{"format":1,"tools":[{"name":"demo","version":"1.0.0","state":"active"}]}\n' \
    >"$places/$c2.json" || fail 'cannot write the second owner selection'
  chmod 600 "$places/$c2.json"
  rm -f "$current"
  ln -s "$c2" "$current" || fail 'cannot link the second config'
  in47_write_wish "$c2" "[$(in47_tool demo 1.0.0 ',"state":"absent"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an unselected absent request is handled ($in47_err)"
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'an unselected absent state is refused'
  assert_contains 'not selected by owner' "$(in47_result '.tools[0].text')" 'the absent refusal names owner selection'
  [[ -d $IN47_TOOLS/demo/1.0.0 && -L $IN47_TOOLS/demo/current ]] || fail 'the unselected absent request removed the tool'
  assert_eq 'demo 1.0.0' "$("$IN47_TOOLS/demo/current/demo")" 'the tool stays usable after the absent refusal'

  printf '{"format":1,"tools":[{"name":"demo","version":"1.0.0","state":"archived"}]}\n' \
    >"$places/$c3.json" || fail 'cannot write the archived owner selection'
  chmod 600 "$places/$c3.json"
  rm -f "$current"
  ln -s "$c3" "$current" || fail 'cannot link the archived config'
  in47_write_wish "$c3" "[$(in47_tool demo 1.0.0)]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "an active request against an archived selection is handled ($in47_err)"
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'an active request against an archived selection is refused'
  assert_contains 'not selected by owner' "$(in47_result '.tools[0].text')" 'the active refusal names owner selection'
  assert_eq 0 "$(in47_calls)" 'the active refusal does not call the installer'
  assert_eq 755 "$(ug_mode "$IN47_TOOLS/demo")" 'the active refusal keeps the tool folder open'

  printf '{"format":1,"tools":[{"name":"demo","version":"1.0.0","state":"active"}]}\n' \
    >"$places/$c4.json" || fail 'cannot write the tampered owner selection'
  chmod 664 "$places/$c4.json"
  rm -f "$current"
  ln -s "$c4" "$current" || fail 'cannot link the tampered config'
  result_before=$(<"$IN47_TOOLS/result.json")
  in47_write_wish "$c4" "[$(in47_tool demo 2.0.0 ',"state":"archived"')]"
  in47_tools_run
  assert_eq 77 "$in47_rc" "a non-owner-only selection manifest is unsafe ($in47_err)"
  assert_contains 'owner-only' "$in47_err" 'the manifest refusal names the owner-only rule'
  assert_contains 'ask the owner' "$in47_err" 'the manifest refusal tells the agent to ask the owner'
  assert_eq "$result_before" "$(<"$IN47_TOOLS/result.json")" 'the unsafe manifest refusal leaves the result unchanged'
  assert_eq 0 "$(in47_calls)" 'the unsafe manifest refusal does not call the installer'
  [[ -L $IN47_TOOLS/demo/current && $(readlink "$IN47_TOOLS/demo/current") == 1.0.0 ]] ||
    fail 'the unsafe manifest refusal moved the current link'
  [[ ! -e $IN47_TOOLS/demo/.lifecycle.json ]] || fail 'the unsafe manifest refusal wrote a lifecycle marker'

  printf '{"format":1}\n' >"$places/$c5.json" || fail 'cannot write the tool-less owner selection'
  chmod 600 "$places/$c5.json"
  rm -f "$current"
  ln -s "$c5" "$current" || fail 'cannot link the tool-less config'
  in47_write_wish "$c5" "[$(in47_tool demo 2.0.0 ',"state":"absent"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a selection without tools is handled ($in47_err)"
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'a selection without tools refuses the lifecycle change'
  assert_contains 'not selected by owner' "$(in47_result '.tools[0].text')" 'the tool-less selection names owner selection'
  [[ -d $IN47_TOOLS/demo/1.0.0 && -L $IN47_TOOLS/demo/current ]] || fail 'the tool-less selection changed the tool'
  assert_eq 0 "$(in47_calls)" 'the tool-less selection does not call the installer'
}

t_47_56() {
  c08_fixture
  local sessions live
  sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  live=$sessions/history
  local digest pairs_dir pair_a
  mkdir -p "$C08_ROOT/tools/demo/3.0.0" || fail 'cannot make the third tool version'
  c08_write_tool 3.0.0
  printf 'turn 1\n' >"$live" || fail 'cannot write the A session'
  chmod 644 "$live"
  c08_write_trial_abc "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B prepare runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B protect runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B try runs ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept B runs ($C08_OUT)"
  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C prepare runs ($C08_OUT)"
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C protect runs ($C08_OUT)"
  c08_run try --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C try runs ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  pairs_dir=$C08_ROOT/recovery/pairs/demo
  pair_a=$(c08_pair_path 1.0.0) || fail 'the superseded A pair is missing'
  chmod 555 "$pairs_dir" || fail 'cannot protect the pairs folder'
  c08_run accept --tool demo --version 3.0.0 --confirm "$digest" --json
  chmod 755 "$pairs_dir" || fail 'cannot restore the pairs folder mode'
  assert_eq 1 "$C08_RC" "a superseded pair cleanup failure exits 1 ($C08_OUT)"
  assert_contains 'cleanup failed for the superseded recovery pair' "$C08_OUT" 'the cleanup failure is named'
  assert_contains 'the extra copy is kept' "$C08_OUT" 'the cleanup failure says the extra copy is kept'
  assert_contains 'free space or retry cleanup' "$C08_OUT" 'the cleanup failure gives the next step'
  assert_eq 3.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the accepted release stays current after cleanup failure'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the accepted version stays recorded'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" "$(<"$live")" 'the accepted data was promoted before cleanup failed'
  assert_eq object "$(c08_state '.tools.demo.cleanup | type')" 'the cleanup record stays pending'
  assert_eq true "$(c08_meta '.tools.demo.cleanup_pending')" 'metadata reports the pending cleanup'
  [[ -d $pair_a && ! -L $pair_a ]] || fail 'the superseded extra copy was removed despite the failure'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the superseded pair count stays one'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'the kept pair stays present'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recovery retries the cleanup after permissions return ($C08_OUT)"
  assert_contains '"stage":"cleanup"' "$C08_OUT" 'recovery reports the cleanup step'
  assert_eq null "$(c08_state '.tools.demo.cleanup')" 'recovery clears the cleanup record'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'recovery removes the superseded pair'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'recovery keeps the immediately preceding pair'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after cleanup recovery ($C08_OUT)"
}

t_47_57() {
  c08_fixture
  local config_before
  config_before=$(tree_digest "$C08_ROOT/config")
  c08_run prepare --tool demo --version 2.0.0 --store "$C08_ROOT/config" --json
  assert_eq 77 "$C08_RC" "a recovery store equal to the config store is unsafe ($C08_OUT)"
  assert_contains 'recovery store separate' "$C08_OUT" 'the separation refusal is named'
  assert_contains "must not be or contain the protected config store $C08_ROOT/config" "$C08_OUT" \
    'the separation refusal names the config store'
  assert_contains 'choose a separate recovery store' "$C08_OUT" 'the separation refusal gives the next step'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the equal config store stays unchanged'
  [[ ! -e $C08_ROOT/recovery ]] || fail 'the refused equal store created a recovery folder'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refused prepare keeps the active release'
  assert_eq 'schema one' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" 'the refused prepare keeps the live data'
  ln -s "$C08_ROOT/config" "$C08_BASE/config-link" || fail 'cannot link the config store'
  c08_run prepare --tool demo --version 2.0.0 --store "$C08_BASE/config-link" --json
  assert_eq 77 "$C08_RC" "a store resolving into the config store is unsafe ($C08_OUT)"
  assert_contains 'resolves into the protected config store' "$C08_OUT" 'the resolved separation refusal is named'
  assert_contains 'choose a separate recovery store' "$C08_OUT" 'the resolved separation refusal gives the next step'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the resolved store leaves the config store unchanged'
  [[ ! -e $C08_ROOT/recovery ]] || fail 'the refused resolved store created a recovery folder'
  c08_run prepare --tool demo --version 2.0.0 --store "$C08_ROOT/config/nested" --json
  assert_eq 77 "$C08_RC" "a store inside the config store is unsafe ($C08_OUT)"
  assert_contains 'must not be or contain the protected config store' "$C08_OUT" 'the nested store refusal names the config store'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the nested store refuses before creating folders'
  [[ ! -e $C08_ROOT/config/nested ]] || fail 'the nested store refusal created a folder in the config store'
}

t_47_93() {
  ug_mktemp_dir
  local root=$UG_TMPDIR/root
  local out rc flag
  mkdir -m 755 "$root" || fail 'cannot make recovery root'
  for flag in --test-stop-at=acceptance --test-pause-at=stopped --test-pause-file=marker; do
    rc=0
    out=$("$UG_REPO_ROOT/core/bin/ug-recover" status --root "$root" "$flag" 2>&1) || rc=$?
    assert_eq 64 "$rc" "inline $flag is refused ($out)"
    assert_contains "unknown option $flag" "$out" "inline $flag is reported as unknown"
  done
}

t_47_94() {
  local out rc
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" --bogus --root 2>&1) || rc=$?
  assert_eq 64 "$rc" "an earlier unknown option is reported ($out)"
  assert_contains 'unknown option --bogus' "$out" 'the unknown option error comes before the missing root value'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" --free-bytes x --tool '' 2>&1) || rc=$?
  assert_eq 64 "$rc" "an earlier whole number error is reported ($out)"
  assert_contains '--free-bytes needs a whole number' "$out" \
    'the whole number error comes before the later missing value'
}

t_47_95() {
  c08_fixture
  mkdir -p "$C08_ROOT/tools/demo/3.0.0" || fail 'cannot make the third tool version'
  c08_write_tool 3.0.0
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare the held version ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect the held version ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try the held version ($C08_OUT)"
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "revert holds the rejected version ($C08_OUT)"
  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "prepare the next version ($C08_OUT)"
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "protect the next version ($C08_OUT)"
  c08_run try --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "try the next version ($C08_OUT)"
  local order_ok=0
  /usr/bin/ruby -rjson - "$C08_ROOT/recovery.json" <<'RUBY' || order_ok=$?
keys = JSON.parse(File.read(ARGV[0])).dig('tools', 'demo').keys
want = %w[pending stage trial_digest held]
got = want.map { |key| keys.index(key) }
abort "recovery metadata key order is #{keys.inspect}" unless got.all? && got == got.sort
RUBY
  assert_eq 0 "$order_ok" 'recovery metadata keeps pending stage trial_digest before held'
}
