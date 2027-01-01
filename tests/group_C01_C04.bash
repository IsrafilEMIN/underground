# shellcheck shell=bash

g60_c01_lines_after() {
  local file=$1 offset=$2
  awk -v n="$offset" 'NR > n' "$file"
}

g60_c01_has_lifecycle() {
  printf '%s\n' "$1" | grep -Eq '^(enable|bootstrap|bootout|kickstart)([[:space:]]|$)'
}

g60_c01_install_chown_hook() {
  local dir=$1
  mkdir -p "$dir" || fail 'cannot make the chown hook folder'
  cat >"$dir/chown" <<'SH' || fail 'cannot write the chown hook'
#!/bin/bash
matched=0
for a in "$@"; do
  if [[ $a == *"/Users/$CA_NAME" ]]; then matched=1; fi
done
if (( matched )); then
  : >"$CA_STATE/home_chown_started"
  /bin/sleep 2
  "$CA_B/chown" "$@"
  rc=$?
  : >"$CA_STATE/home_chown_done"
  exit "$rc"
fi
exec "$CA_B/chown" "$@"
SH
  chmod +x "$dir/chown" || fail 'cannot make the chown hook executable'
}

t_60_1() {
  local home keep plist keep_sum plist_sum uid_before launch_off dscl_off after_launch after_dscl
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "first install succeeds ($(<"$CA_ERR"))"
  home=$CA_FS/Users/$CA_NAME
  keep=$home/keep-me
  plist=$home/Library/LaunchAgents/com.example.keep.plist
  printf 'keep me\n' >"$keep" || fail 'cannot plant a file in the agent home'
  mkdir -p "$home/Library/LaunchAgents" || fail 'cannot make the agent LaunchAgents folder'
  printf '<plist><dict><key>Label</key><string>com.example.keep</string></dict></plist>\n' >"$plist" ||
    fail 'cannot plant a synthetic job plist'
  printf '777\t0\tcom.example.keep\n' >>"$CA_ST/launchctl" || fail 'cannot plant a synthetic launchctl state line'
  keep_sum=$(ug_hash_file "$keep") || fail 'cannot hash the planted home file'
  plist_sum=$(ug_hash_file "$plist") || fail 'cannot hash the synthetic job plist'
  uid_before=$(ug_user_uid "$CA_NAME") || fail 'cannot read the matching user uid'
  launch_off=$(wc -l <"$CA_ST/launchctl.log" | tr -d ' ')
  dscl_off=$(wc -l <"$CA_ST/dscl.log" | tr -d ' ')
  ca_root install
  assert_eq 0 "$CA_RC" "a matching second install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'a matching second install ends PASS'
  after_launch=$(g60_c01_lines_after "$CA_ST/launchctl.log" "$launch_off")
  after_dscl=$(g60_c01_lines_after "$CA_ST/dscl.log" "$dscl_off")
  [[ -f $keep ]] || fail 'the planted home file was removed'
  [[ -f $plist ]] || fail 'the planted job plist was removed'
  assert_eq "$keep_sum" "$(ug_hash_file "$keep")" 'the planted home file stays unchanged'
  assert_eq "$plist_sum" "$(ug_hash_file "$plist")" 'the planted job plist stays unchanged'
  assert_contains $'777\t0\tcom.example.keep' "$(<"$CA_ST/launchctl")" 'the synthetic launchctl job stays listed'
  assert_eq "$uid_before" "$(ug_user_uid "$CA_NAME")" 'the matching user keeps its uid'
  if [[ $after_dscl == *"-create /Users/$CA_NAME"* || $after_dscl == *"-delete /Users/$CA_NAME"* ]]; then
    fail "the second install changed the user record: $after_dscl"
  fi
  if printf '%s\n' "$after_launch" | grep -Eq '(^|[[:space:]])(enable|bootstrap|bootout|kickstart)([[:space:]]|$).*com[.]example[.]keep'; then
    fail "the second install acted on the synthetic job: $after_launch"
  fi
}

t_60_2() {
  local keep sum home_before link_before err matched
  ca_fixture
  ca_load_config
  keep=$CA_FS$CA_HOME/keep
  printf 'keep me\n' >"$keep" || fail 'cannot plant the owner sentinel'
  sum=$(ug_hash_file "$keep") || fail 'cannot hash the owner sentinel'
  home_before=$(tree_digest "$CA_FS$CA_HOME")
  ln -s "$CA_HOME" "$CA_FS/Users/$CA_NAME" || fail 'cannot make the home alias'
  link_before=$(readlink "$CA_FS/Users/$CA_NAME") || fail 'cannot read the home alias'
  ca_root install
  assert_eq 77 "$CA_RC" "an alias home is refused ($(<"$CA_ERR"))"
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the alias refusal ends FAIL preflight'
  err=$(<"$CA_ERR")
  if [[ $err == *'is not a plain folder'* ]]; then fail 'the alias refusal must not be the plain-folder message'; fi
  matched=0
  [[ $err == *'conflicts with live path'* ]] && matched=1
  [[ $err == *'record does not name it'* ]] && matched=1
  (( matched )) || fail "the alias refusal names neither a live conflict nor the record: $err"
  assert_eq "$sum" "$(ug_hash_file "$keep")" 'the owner sentinel stays unchanged'
  assert_eq "$home_before" "$(tree_digest "$CA_FS$CA_HOME")" 'the owner home stays unchanged'
  [[ -L $CA_FS/Users/$CA_NAME ]] || fail 'the home alias stays a symlink'
  assert_eq "$link_before" "$(readlink "$CA_FS/Users/$CA_NAME")" 'the home alias keeps its target'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the refused alias creates no folder'
  if ug_user_exists "$CA_NAME"; then fail 'the refused alias creates no user'; fi

  ca_fixture
  ca_load_config
  keep=$CA_FS$CA_HOME/keep
  printf 'keep me\n' >"$keep" || fail 'cannot plant the second owner sentinel'
  sum=$(ug_hash_file "$keep") || fail 'cannot hash the second owner sentinel'
  home_before=$(tree_digest "$CA_FS$CA_HOME")
  ln -s "$CA_FS$CA_HOME/keep" "$CA_FS/Users/$CA_NAME" || fail 'cannot make the file alias'
  link_before=$(readlink "$CA_FS/Users/$CA_NAME") || fail 'cannot read the file alias'
  ca_root install
  assert_eq 77 "$CA_RC" "an alias to an owner file is refused ($(<"$CA_ERR"))"
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the file alias refusal ends FAIL preflight'
  err=$(<"$CA_ERR")
  assert_contains 'conflicts with live path' "$err" 'the file alias is refused as a live path conflict'
  assert_eq "$sum" "$(ug_hash_file "$keep")" 'the file alias target stays unchanged'
  assert_eq "$home_before" "$(tree_digest "$CA_FS$CA_HOME")" 'the owner home stays unchanged after the file alias refusal'
  [[ -L $CA_FS/Users/$CA_NAME ]] || fail 'the file alias stays a symlink'
  assert_eq "$link_before" "$(readlink "$CA_FS/Users/$CA_NAME")" 'the file alias keeps its target'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'the refused file alias creates no folder'
  if ug_user_exists "$CA_NAME"; then fail 'the refused file alias creates no user'; fi
}

t_60_3() {
  local before_record before_tree before_pf before_dscl launch_off dscl_off after_launch after_dscl err
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds before the admin check ($(<"$CA_ERR"))"
  /usr/bin/ruby -rjson -e 'p, n = ARGV; d=JSON.parse(File.read(p)); m=d["groups"]["admin"]["members"]; m << n unless m.include?(n); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json" "$CA_NAME" ||
    fail 'cannot add the agent to the admin group fixture'
  before_record=$(<"$CA_FS/opt/underground/record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_pf=$(ug_hash_file "$CA_ST/pf.json") || fail 'cannot hash pf state'
  before_dscl=$(ug_hash_file "$CA_ST/dscl.json") || fail 'cannot hash dscl state'
  launch_off=$(wc -l <"$CA_ST/launchctl.log" | tr -d ' ')
  dscl_off=$(wc -l <"$CA_ST/dscl.log" | tr -d ' ')
  ca_root install
  assert_eq 77 "$CA_RC" "an admin agent is refused ($(<"$CA_ERR"))"
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the admin refusal ends with FAIL preflight'
  err=$(<"$CA_ERR")
  assert_contains 'in group admin' "$err" 'the admin refusal names the group admin'
  assert_contains 'login policy is not relaxed' "$err" 'the admin refusal names the login policy'
  after_launch=$(g60_c01_lines_after "$CA_ST/launchctl.log" "$launch_off")
  after_dscl=$(g60_c01_lines_after "$CA_ST/dscl.log" "$dscl_off")
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the refused admin run leaves the record unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the refused admin run leaves the folder unchanged'
  assert_eq "$before_pf" "$(ug_hash_file "$CA_ST/pf.json")" 'the refused admin run leaves pf unchanged'
  assert_eq "$before_dscl" "$(ug_hash_file "$CA_ST/dscl.json")" 'the refused admin run leaves dscl unchanged'
  if g60_c01_has_lifecycle "$after_launch"; then fail "the admin refusal touched launchd: $after_launch"; fi
  if printf '%s\n' "$after_dscl" | grep -Eq -- '-(create|delete) /Users/'; then
    fail "the admin refusal changed a user: $after_dscl"
  fi
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["groups"]["admin"]["members"].include?(ARGV[1]) ? 0 : 1)' "$CA_ST/dscl.json" "$CA_NAME" ||
    fail 'the admin membership was removed'
}

t_60_4() {
  local record before_record before_tree before_ssh before_keys before_dscl before_launch
  local launch_off dscl_off after_launch after_dscl err
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds before the unreadable record check ($(<"$CA_ERR"))"
  record=$CA_FS/opt/underground/record
  before_record=$(<"$record")
  before_tree=$(tree_digest "$CA_FS/opt/underground")
  before_ssh=$(ug_hash_file "$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf") || fail 'cannot hash the ssh file'
  before_keys=$(ug_hash_file "$CA_FS/opt/underground/authorized_keys/$CA_NAME") || fail 'cannot hash the keys file'
  before_dscl=$(ug_hash_file "$CA_ST/dscl.json") || fail 'cannot hash dscl state'
  before_launch=$(ug_hash_file "$CA_ST/launchctl") || fail 'cannot hash launchctl state'
  chmod 000 "$record" || fail 'cannot close the record'
  launch_off=$(wc -l <"$CA_ST/launchctl.log" | tr -d ' ')
  dscl_off=$(wc -l <"$CA_ST/dscl.log" | tr -d ' ')
  ca_root install
  assert_eq 77 "$CA_RC" "an unreadable record is refused ($(<"$CA_ERR"))"
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the unreadable record ends FAIL preflight'
  err=$(<"$CA_ERR")
  assert_contains 'cannot be read' "$err" 'the refusal names the unreadable record'
  if [[ $err == *': ;'* ]]; then fail "the unreadable record refusal has an empty reason: $err"; fi
  after_launch=$(g60_c01_lines_after "$CA_ST/launchctl.log" "$launch_off")
  after_dscl=$(g60_c01_lines_after "$CA_ST/dscl.log" "$dscl_off")
  chmod 444 "$record" || fail 'cannot restore the record mode'
  assert_eq "$before_record" "$(<"$record")" 'the unreadable record stays unchanged'
  assert_eq "$before_tree" "$(tree_digest "$CA_FS/opt/underground")" 'the unreadable record run changes no account file'
  assert_eq "$before_ssh" "$(ug_hash_file "$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")" 'the ssh file stays unchanged'
  assert_eq "$before_keys" "$(ug_hash_file "$CA_FS/opt/underground/authorized_keys/$CA_NAME")" 'the keys file stays unchanged'
  assert_eq "$before_dscl" "$(ug_hash_file "$CA_ST/dscl.json")" 'the unreadable record run changes no user or group'
  assert_eq "$before_launch" "$(ug_hash_file "$CA_ST/launchctl")" 'the unreadable record run changes no launchctl state'
  if g60_c01_has_lifecycle "$after_launch"; then fail "the unreadable record run touched launchd: $after_launch"; fi
  if printf '%s\n' "$after_dscl" | grep -Eq -- '-(create|delete) /Users/'; then
    fail "the unreadable record run changed a user: $after_dscl"
  fi
  ug_user_exists "$CA_NAME" || fail 'the existing user stays after the unreadable record refusal'
}

t_60_5() {
  local record before_record stage_uid stage_gid altered tree_before sudo_before launch_before
  local launch_off dscl_off after_launch after_dscl err cur
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  record=$CA_FS/opt/underground/record
  before_record=$(<"$record")
  stage_uid=$(awk '$1 == "stageuser" { print $3 }' "$record")
  stage_gid=$(awk '$1 == "stageuser" { print $4 }' "$record")
  [[ -n $stage_uid && -n $stage_gid ]] || fail 'the sync install records the staging ids'
  assert_eq "$stage_uid" "$(ug_user_uid _ugstage)" 'the staging user matches the recorded uid before the change'
  ctsetup_mod_json 'd=JSON.parse(File.read(ARGV[0])); u=d["users"]["_ugstage"]; n=u["UniqueID"].to_i; u["UniqueID"]=((n >= 400 ? n : 400) + 7).to_s; File.write(ARGV[0],JSON.generate(d))'
  altered=$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["users"]["_ugstage"]["UniqueID"]' "$CA_ST/dscl.json") ||
    fail 'cannot read the altered staging uid'
  [[ $altered != "$stage_uid" ]] || fail 'the staging uid was not changed'
  [[ $altered =~ ^[0-9]+$ ]] && (( altered >= 400 )) || fail 'the altered staging uid is not a large number'
  tree_before=$(tree_digest "$CA_FS/opt/underground")
  sudo_before=$(ug_hash_file "$CA_ST/sudo.log") || fail 'cannot hash the sudo log'
  launch_before=$(ug_hash_file "$CA_ST/launchctl") || fail 'cannot hash launchctl state'
  launch_off=$(wc -l <"$CA_ST/launchctl.log" | tr -d ' ')
  dscl_off=$(wc -l <"$CA_ST/dscl.log" | tr -d ' ')
  ca_root install
  assert_eq 77 "$CA_RC" "a mismatched staging uid is refused ($(<"$CA_ERR"))"
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the staging mismatch ends FAIL preflight'
  err=$(<"$CA_ERR")
  assert_contains 'staging account _ugstage does not match the record' "$err" 'the staging mismatch is named'
  assert_contains 'fix it by hand' "$err" 'the staging refusal gives the manual repair'
  after_launch=$(g60_c01_lines_after "$CA_ST/launchctl.log" "$launch_off")
  after_dscl=$(g60_c01_lines_after "$CA_ST/dscl.log" "$dscl_off")
  assert_eq "$before_record" "$(<"$record")" 'the staging refusal leaves the record unchanged'
  assert_eq "$tree_before" "$(tree_digest "$CA_FS/opt/underground")" 'the staging refusal changes no account file'
  cur=$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["users"]["_ugstage"]["UniqueID"]' "$CA_ST/dscl.json") ||
    fail 'cannot read the staging uid after the refusal'
  assert_eq "$altered" "$cur" 'the staging user keeps the altered uid'
  if printf '%s\n' "$after_dscl" | grep -Eq -- '-(create|delete) /Users/_ugstage([[:space:]]|$)'; then
    fail "the staging refusal changed the staging user: $after_dscl"
  fi
  assert_eq "$sudo_before" "$(ug_hash_file "$CA_ST/sudo.log")" 'the staging refusal calls no sudo'
  assert_eq "$launch_before" "$(ug_hash_file "$CA_ST/launchctl")" 'the staging refusal changes no launchctl state'
  if g60_c01_has_lifecycle "$after_launch"; then fail "the staging refusal touched launchd: $after_launch"; fi
  ug_user_exists _ugstage || fail 'the staging user stays after the refusal'
  ug_group_exists _ugstage || fail 'the staging group stays after the refusal'
}

t_60_6() {
  local record keys sshf pf before_record before_keys before_ssh before_pf before_anchor
  local launch_off dscl_off sudo_off after_launch after_dscl after_sudo err out
  local hook old_path pid i rc
  ca_fixture
  ca_root install
  assert_eq 0 "$CA_RC" "install succeeds before the INT test ($(<"$CA_ERR"))"
  rmdir "$CA_FS/Users/$CA_NAME" || fail 'cannot remove the empty home before the INT test'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; n=ENV.fetch("CA_NAME"); d=JSON.parse(File.read(p)); d["users"].delete(n); g=d["groups"]["com.apple.access_ssh"]; g["members"].delete(n); (g["GroupMembers"]||=[]).delete("GUID-#{n}"); File.write(p,JSON.generate(d))' "$CA_ST/dscl.json" ||
    fail 'cannot remove the user and group member for the INT test'
  record=$CA_FS/opt/underground/record
  keys=$CA_FS/opt/underground/authorized_keys/$CA_NAME
  sshf=$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf
  pf=$CA_FS/opt/underground/pf.conf
  before_record=$(ug_hash_file "$record") || fail 'cannot hash the record'
  before_keys=$(ug_hash_file "$keys") || fail 'cannot hash the keys file'
  before_ssh=$(ug_hash_file "$sshf") || fail 'cannot hash the ssh file'
  before_pf=$(ug_hash_file "$pf") || fail 'cannot hash pf.conf'
  before_anchor=$(ug_pf_anchor_rules "$ug_anchor" 2>/dev/null) || fail 'cannot read the anchor rules before the INT test'
  hook=$CA_T/hook
  old_path=$PATH
  export CA_B
  g60_c01_install_chown_hook "$hook"
  launch_off=$(wc -l <"$CA_ST/launchctl.log" | tr -d ' ')
  dscl_off=$(wc -l <"$CA_ST/dscl.log" | tr -d ' ')
  sudo_off=$(wc -l <"$CA_ST/sudo.log" | tr -d ' ')
  PATH="$hook:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin"
  export PATH
  CA_OUT=$CA_T/out; CA_ERR=$CA_T/err; CA_RC=0
  set -m
  ( ug_root_main install ) >"$CA_OUT" 2>"$CA_ERR" &
  pid=$!
  set +m
  i=0
  while [[ ! -e $CA_ST/home_chown_started ]] && (( i < 150 )); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    i=$((i + 1))
  done
  if [[ ! -e $CA_ST/home_chown_started ]]; then
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    PATH=$old_path; export PATH
    fail "the home chown hook never started: $(<"$CA_ERR")"
  fi
  kill -INT "$pid" 2>/dev/null || true
  rc=0
  wait "$pid" || rc=$?
  CA_RC=$rc
  i=0
  while [[ ! -e $CA_ST/home_chown_done ]] && (( i < 50 )); do
    sleep 0.1
    i=$((i + 1))
  done
  PATH=$old_path; export PATH
  if [[ ! -e $CA_ST/home_chown_done ]]; then
    fail "the home chown hook did not finish: $(<"$CA_ERR")"
  fi
  after_launch=$(g60_c01_lines_after "$CA_ST/launchctl.log" "$launch_off")
  after_dscl=$(g60_c01_lines_after "$CA_ST/dscl.log" "$dscl_off")
  after_sudo=$(g60_c01_lines_after "$CA_ST/sudo.log" "$sudo_off")
  assert_eq 130 "$CA_RC" "INT exits with 130 ($(<"$CA_ERR"))"
  err=$(<"$CA_ERR"); out=$(<"$CA_OUT")
  assert_contains 'stopped by INT, taking back this run' "$err" 'INT reports the take-back'
  assert_contains 'taken back: home; user' "$out" 'INT takes back the new home and user'
  assert_contains 'live side after take-back' "$out" 'INT compares the live side after take-back'
  assert_eq 'FAIL account-home' "$(tail -n 1 "$CA_OUT")" 'INT ends with FAIL account-home'
  if ug_user_exists "$CA_NAME"; then fail 'the user made during the run was not taken back'; fi
  [[ ! -e $CA_FS/Users/$CA_NAME && ! -L $CA_FS/Users/$CA_NAME ]] || fail 'the home made during the run was not taken back'
  assert_eq "$before_record" "$(ug_hash_file "$record")" 'the pre-existing record stays unchanged'
  assert_eq "$before_keys" "$(ug_hash_file "$keys")" 'the pre-existing keys file stays unchanged'
  assert_eq "$before_ssh" "$(ug_hash_file "$sshf")" 'the pre-existing ssh file stays unchanged'
  assert_eq "$before_pf" "$(ug_hash_file "$pf")" 'the pre-existing pf.conf stays unchanged'
  assert_eq "$before_anchor" "$(ug_pf_anchor_rules "$ug_anchor" 2>/dev/null)" 'the pre-existing anchor stays unchanged'
  [[ -d $CA_FS/opt/underground && -f $keys && -f $sshf && -f $pf ]] || fail 'the pre-existing folder and files stay in place'
  if g60_c01_has_lifecycle "$after_launch"; then fail "the interrupted run touched launchd: $after_launch"; fi
  if printf '%s\n' "$after_dscl" | grep -Eq 'dseditgroup -o edit'; then
    fail "the interrupted run re-added the group member: $after_dscl"
  fi
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); n=ARGV[1]; g=d["groups"]["com.apple.access_ssh"]; abort "user present" if d["users"].key?(n); abort "member present" if g["members"].include?(n); abort "guid present" if (g["GroupMembers"]||[]).include?("GUID-#{n}")' "$CA_ST/dscl.json" "$CA_NAME" ||
    fail 'the user or ssh group membership was left behind'
  if printf '%s\n' "$after_sudo" | grep -Eq -- '/usr/bin/true|/bin/ls'; then
    fail "the interrupted run reached the wall checks: $after_sudo"
  fi
}

g60_c02_cli_policy() {
  G60_C02_RC=0
  G60_C02_OUT=$CA_T/g60-fw-policy.out
  G60_C02_ERR=$CA_T/g60-fw-policy.err
  /bin/bash "$UG_REPO_ROOT/core/bin/ug-firewall" policy >"$G60_C02_OUT" 2>"$G60_C02_ERR" || G60_C02_RC=$?
}

g60_c02_cli_evidence() {
  local file=$1
  G60_C02_RC=0
  G60_C02_OUT=$CA_T/g60-fw-evidence.out
  G60_C02_ERR=$CA_T/g60-fw-evidence.err
  ug_firewall_prod_evidence_check "$file" >"$G60_C02_OUT" 2>"$G60_C02_ERR" || G60_C02_RC=$?
}

g60_c02_cli_probe() {
  G60_C02_RC=0
  G60_C02_OUT=$CA_T/g60-fw-probe.out
  G60_C02_ERR=$CA_T/g60-fw-probe.err
  ( PATH="$CA_T/cli-bin:$CA_B:/usr/bin:/bin:/usr/sbin:/sbin"; export PATH; ug_root_prefix=$CA_FS; cfg_folder=/opt/underground; ug_trusted_owner=root; ug_firewall_prod_probe ) >"$G60_C02_OUT" 2>"$G60_C02_ERR" || G60_C02_RC=$?
}

g60_c02_cli_stat_stub() {
  mkdir -p "$CA_T/cli-bin" || fail 'cannot make the CLI probe stand-in folder'
  cat >"$CA_T/cli-bin/stat" <<'SH'
#!/bin/sh
if [ "$1" = "-f" ] && [ "$2" = "%Su:%Sg" ]; then printf 'root:wheel\n'; exit 0; fi
exec /usr/bin/stat "$@"
SH
  chmod +x "$CA_T/cli-bin/stat" || fail 'cannot make the CLI stat stand-in executable'
}

g60_c02_assert_evidence_refused() {
  local file=$1 code=$2 needle=$3 what=$4
  g60_c02_cli_evidence "$file"
  assert_eq "$code" "$G60_C02_RC" "the ug-firewall evidence command rejects $what with exit $code"
  if [[ -n $needle ]]; then
    assert_contains "$needle" "$(<"$G60_C02_ERR")" "$what names $needle"
  else
    [[ -s $G60_C02_ERR ]] || fail "$what writes a message to stderr"
  fi
  [[ ! -s $G60_C02_OUT ]] || fail "$what prints no acceptance line"
}

g60_c02_make() {
  local kind=$1
  G60_C02_RC=0
  G60_C02_OUT=$CA_T/g60-make-$kind.out
  G60_C02_ERR=$CA_T/g60-make-$kind.err
  case $kind in
    sync-agent) ug_sync_agent_make >"$G60_C02_OUT" 2>"$G60_C02_ERR" || G60_C02_RC=$? ;;
    tools-daemon) ug_tools_daemon_make >"$G60_C02_OUT" 2>"$G60_C02_ERR" || G60_C02_RC=$? ;;
    *) fail "unknown make target $kind" ;;
  esac
}

g60_c02_driver_case() {
  local test_id=$1 pass_line=$2 skip_prefix=$3 rc=$4 out_file=$5 err_file=$6
  local out err
  out=$(<"$out_file")
  err=$(<"$err_file")
  case $rc in
    0)
      assert_contains "$pass_line" "$out" 'the proof driver prints its PASS line'
      ;;
    77)
      assert_contains "$skip_prefix" "$err" 'the proof driver reports its skip'
      printf 'skip %s: %s\n' "$test_id" "$(printf '%s' "$err" | tr '\n' ' ')" >&2
      ;;
    *)
      fail "the proof driver failed ($rc): $out $err"
      ;;
  esac
}

t_60_7() {
  cfw_prod_fixture
  g60_c02_cli_stat_stub
  local expected policy line idx=0 total=0 pass443_v4=0 pass443_v6=0 block443=0 final_all=0
  local conf loader rules_report want base lan_allow net_allow missing
  local before_pf before_prod before_test before_live
  local driver urc=0 uout uerr drc=0 dout derr dscope
  expected=$(cfw_prod_rules_expected)
  g60_c02_cli_policy
  assert_eq 0 "$G60_C02_RC" "the production firewall policy command succeeds ($(<"$G60_C02_ERR"))"
  [[ ! -s $G60_C02_ERR ]] || fail 'a healthy production firewall policy command is quiet'
  assert_eq "$expected" "$(<"$G60_C02_OUT")" 'the production firewall policy command prints the exact approved rules'
  policy=$(<"$G60_C02_OUT")
  [[ $policy != *8378* ]] || fail 'the production policy excludes the test port 8378'
  while IFS= read -r line; do
    idx=$((idx + 1))
    case $line in
      'pass in quick on lo0 all')
        (( idx == 1 )) || fail 'the loopback pass rule is first'
        ;;
      'pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443')
        pass443_v4=$idx
        ;;
      'pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443')
        pass443_v6=$idx
        ;;
      'block return in quick proto tcp from any to any port 443')
        block443=$idx
        ;;
      'block return in quick all')
        final_all=$idx
        ;;
    esac
  done <<<"$policy"
  total=$idx
  assert_eq 11 "$total" 'the production policy has eleven rules'
  (( pass443_v4 > 0 )) || fail 'the production policy passes tailnet IPv4 to TCP 443'
  (( pass443_v6 > 0 )) || fail 'the production policy passes tailnet IPv6 to TCP 443'
  (( block443 > pass443_v4 && block443 > pass443_v6 )) ||
    fail 'the TCP 443 block rule follows both tailnet pass rules'
  (( final_all == total )) || fail 'the final catch-all block is the last production rule'
  conf=$(ug_fw_prod_conf_path)
  loader=$(ug_fw_prod_loader_path)
  ug_firewall_prod_conf_write || fail 'the production firewall config writes'
  local saved_owner=$ug_trusted_owner
  ug_trusted_owner=root
  ug_firewall_prod_loader_write || { ug_trusted_owner=$saved_owner; fail 'the production firewall loader writes'; }
  ug_trusted_owner=$saved_owner
  assert_eq 444 "$(ug_mode_of "$conf")" 'the production config is mode 444'
  assert_eq 555 "$(ug_mode_of "$loader")" 'the production loader is mode 555'
  assert_eq "$expected" "$(<"$conf")" 'the production config holds the exact production rules'
  cfw_pf_only_prod "$expected"
  before_pf=$(<"$CA_ST/pf.json")
  before_prod=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  before_test=$(cfw_named_anchor_rules com.apple/opt-underground)
  before_live=$(cfw_named_anchor_rules com.apple/underground)
  cfw_lsof_stub
  cfw_lsof_good
  rules_report=$(printf '%s\n' "$expected" | sed 's/^/rule /')
  want=$(printf 'firewall-report 1\nanchor com.apple/opt-underground-prod\n%s\nscan tcp4 ok\nscan tcp6 ok\nscan udp4 ok\nscan udp6 ok\nlistener tcp4 *:22 101 node\nlistener tcp4 *:443 102 nginx\nlistener tcp4 127.0.0.1:9999 103 local\nlistener tcp6 *:22 104 node\nlistener tcp6 *:443 105 nginx\nlistener udp4 *:8377 106 tern\nlistener udp6 *:8377 107 tern' "$rules_report")
  g60_c02_cli_probe
  assert_eq 0 "$G60_C02_RC" "the production probe accepts approved listeners and a loopback-only local listener ($(<"$G60_C02_ERR"))"
  [[ ! -s $G60_C02_ERR ]] || fail "a healthy production probe is quiet: $(<"$G60_C02_ERR")"
  assert_eq "$want" "$(<"$G60_C02_OUT")" 'the production probe reports the exact policy, scans and listeners'
  cfw_lsof_good
  cat >>"$CA_ST/lsof.tcp4" <<'EOF'
p108
cevil
PTCP
n*:9999
EOF
  g60_c02_cli_probe
  assert_eq 77 "$G60_C02_RC" 'the production probe refuses a wildcard external listener on 9999'
  assert_contains 'external listener refused: tcp4 *:9999' "$(<"$G60_C02_ERR")" 'the wildcard listener refusal names the external listener'
  [[ ! -s $G60_C02_OUT ]] || fail 'the wildcard listener refusal prints no report'
  cfw_lsof_good
  cat >>"$CA_ST/lsof.tcp4" <<'EOF'
p109
ctest
PTCP
n*:8378
EOF
  g60_c02_cli_probe
  assert_eq 77 "$G60_C02_RC" 'the production probe refuses the test port 8378 as a listener'
  assert_contains 'external listener refused: tcp4 *:8378' "$(<"$G60_C02_ERR")" 'the test port listener refusal names the external listener'
  [[ ! -s $G60_C02_OUT ]] || fail 'the test port listener refusal prints no report'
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
  g60_c02_cli_probe
  assert_eq 77 "$G60_C02_RC" 'the production probe refuses a missing approved TCP 443 listener'
  assert_contains 'approved service listener missing on non-loopback: tcp:443' "$(<"$G60_C02_ERR")" 'the missing listener refusal names the approved service'
  [[ ! -s $G60_C02_OUT ]] || fail 'the missing listener refusal prints no report'
  base=$CA_T/g60-7-evidence
  cfw_evidence_valid >"$base" || fail 'cannot write the valid production evidence'
  g60_c02_cli_evidence "$base"
  assert_eq 0 "$G60_C02_RC" "the production evidence command accepts valid evidence ($(<"$G60_C02_ERR"))"
  [[ ! -s $G60_C02_ERR ]] || fail 'accepted production evidence prints nothing to stderr'
  assert_eq 'production firewall evidence accepted; nothing was changed' "$(<"$G60_C02_OUT")" 'the production evidence command prints the acceptance line'
  lan_allow=$CA_T/g60-7-lan-allow
  sed 's/^path lan 192\.168\.1\.5 4 tcp 443 refused$/path lan 192.168.1.5 4 tcp 443 allow/' "$base" >"$lan_allow" ||
    fail 'cannot write the LAN TCP 443 allow evidence'
  assert_contains 'path lan 192.168.1.5 4 tcp 443 allow' "$(<"$lan_allow")" 'the LAN evidence changes only the TCP 443 decision'
  g60_c02_assert_evidence_refused "$lan_allow" 1 'outside path reachable' 'a LAN allow at TCP 443'
  net_allow=$CA_T/g60-7-net-allow
  sed 's/^path internet 203\.0\.113\.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 allow/' "$base" >"$net_allow" ||
    fail 'cannot write the internet TCP 443 allow evidence'
  assert_contains 'path internet 203.0.113.5 4 tcp 443 allow' "$(<"$net_allow")" 'the internet evidence changes only the TCP 443 decision'
  g60_c02_assert_evidence_refused "$net_allow" 1 'outside path reachable' 'an internet allow at TCP 443'
  missing=$CA_T/g60-7-missing-path
  sed '/^path internet 203\.0\.113\.5 4 udp 8377 refused$/d' "$base" >"$missing" ||
    fail 'cannot write the missing path evidence'
  if grep -q '^path internet 203\.0\.113\.5 4 udp 8377 refused$' "$missing"; then
    fail 'the missing path evidence drops the IPv4 internet UDP 8377 decision'
  fi
  g60_c02_assert_evidence_refused "$missing" 1 'path evidence incomplete' 'missing IPv4 internet UDP 8377 path evidence'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the probe and evidence commands leave the pf fixture unchanged'
  assert_eq "$before_prod" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the probe and evidence commands leave the production anchor unchanged'
  assert_eq "$before_test" "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the probe and evidence commands leave the test anchor unchanged'
  assert_eq "$before_live" "$(cfw_named_anchor_rules com.apple/underground)" 'the probe and evidence commands leave the live anchor unchanged'
  driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-network-clients.bash
  [[ -f $driver && ! -L $driver ]] || fail 'the network clients proof driver is a plain file'
  [[ -x $driver ]] || fail 'the network clients proof driver is executable'
  /bin/bash -n "$driver" || fail 'the network clients proof driver passes bash -n'
  uout=$CA_T/g60-7-driver-usage.out
  uerr=$CA_T/g60-7-driver-usage.err
  "$driver" >"$uout" 2>"$uerr" || urc=$?
  assert_eq 64 "$urc" 'the network clients proof driver rejects a missing scope and target'
  assert_contains 'usage: firewall-network-clients.bash <tailnet|lan|internet> <target-ipv4> [target-ipv6]' "$(<"$uerr")" 'the network clients proof driver prints its usage'
  if [[ -n ${UG_FIREWALL_TARGET_IPV4:-} ]]; then
    dscope=${UG_FIREWALL_TARGET_SCOPE:-tailnet}
    local dargs=("$dscope" "$UG_FIREWALL_TARGET_IPV4")
    [[ -z ${UG_FIREWALL_TARGET_IPV6:-} ]] || dargs+=("$UG_FIREWALL_TARGET_IPV6")
    dout=$CA_T/g60-7-driver.out
    derr=$CA_T/g60-7-driver.err
    "$driver" "${dargs[@]}" >"$dout" 2>"$derr" || drc=$?
    g60_c02_driver_case t_60_7 'PASS C02.01 tailnet_three_ports_only_local_listeners_closed' 'skip C02.01' "$drc" "$dout" "$derr"
  else
    printf 'skip t_60_7: external client precondition absent; set UG_FIREWALL_TARGET_IPV4 (and UG_FIREWALL_TARGET_SCOPE=tailnet|lan|internet, optional UG_FIREWALL_TARGET_IPV6) on a separate non-root Mac; external proof trigger: tests/proof-drivers/firewall-network-clients.bash <tailnet|lan|internet> <target-ipv4> [target-ipv6]\n' >&2
  fi
}

t_60_8() {
  cfw_prod_entry_fixture
  local expected conf loader plist loader_text plist_text text log
  local driver urc=0 uout uerr drc=0 dout derr
  expected=$(cfw_prod_rules_expected)
  ca_root install
  assert_eq 0 "$CA_RC" "the production firewall install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the production firewall install ends PASS'
  conf=$CA_FS/opt/underground/pf-production.conf
  loader=$CA_FS/opt/underground/pf-load-production
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall-production.plist
  [[ -f $conf && ! -L $conf ]] || fail 'the installed production config is a plain file'
  assert_eq 444 "$(ug_mode_of "$conf")" 'the production config is mode 444'
  assert_eq "$expected" "$(<"$conf")" 'the production config holds the exact production rules'
  assert_eq 11 "$(wc -l <"$conf" | tr -d ' ')" 'the production config has eleven rules'
  [[ -f $loader && ! -L $loader ]] || fail 'the installed production loader is a plain file'
  assert_eq 555 "$(ug_mode_of "$loader")" 'the production loader is mode 555'
  text=$(<"$loader")
  assert_contains 'mode=production' "$text" 'the production loader renders in production mode'
  assert_contains 'anchor=com.apple/opt-underground-prod' "$text" 'the production loader names the production anchor'
  assert_contains 'conf=$root/pf-production.conf' "$text" 'the production loader names the production config'
  [[ -f $plist && ! -L $plist ]] || fail 'the production LaunchDaemon plist is a plain file'
  assert_eq 644 "$(ug_mode_of "$plist")" 'the production LaunchDaemon plist is mode 644'
  text=$(<"$plist")
  assert_contains '<string>underground.firewall-production</string>' "$text" 'the production daemon has its own label'
  assert_contains '<string>root</string>' "$text" 'the production daemon runs as root'
  assert_contains '<string>/opt/underground/pf-load-production</string>' "$text" 'the production daemon runs the installed production loader'
  assert_contains '<string>--root</string>' "$text" 'the production daemon passes --root'
  assert_contains '<string>/opt/underground</string>' "$text" 'the production daemon root is the account folder'
  assert_contains '<key>RunAtLoad</key>' "$text" 'the production daemon runs at startup'
  if ! awk '/<key>RunAtLoad<\/key>/ { getline; gsub(/^[[:space:]]+|[[:space:]]+$/, "", $0); exit !($0 == "<true/>") }' "$plist"; then
    fail 'the production daemon RunAtLoad value is true'
  fi
  assert_contains '<integer>30</integer>' "$text" 'the production daemon checks every 30 seconds'
  assert_contains '<string>/var/log/underground.firewall-production.log</string>' "$text" 'the production daemon has its own log'
  log=$(<"$CA_ST/launchctl.log")
  if grep -q '^enable system/underground.firewall-production$' "$CA_ST/launchctl.log"; then fail 'the production install does not auto-enable its daemon'; fi
  assert_contains 'print-disabled system' "$log" 'the production install checks launchd enablement'
  assert_contains "bootstrap system $plist" "$log" 'the production install bootstraps its daemon'
  assert_contains 'kickstart -k system/underground.firewall-production' "$log" 'the production install kickstarts its daemon'
  assert_contains 'print system/underground.firewall-production' "$log" 'the production install checks the loaded job'
  [[ -e $CA_ST/firewall_prod_loaded ]] || fail 'the production install leaves its daemon loaded'
  assert_eq 2 "$(cat "$CA_ST/firewall_prod_runs" 2>/dev/null || printf 0)" 'the production daemon runs fresh after install'
  assert_eq 0 "$(cat "$CA_ST/firewall_prod_exit" 2>/dev/null || printf 0)" 'the production install sees a clean daemon exit'
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the production anchor holds the exact approved rules'
  cfw_pf_drop com.apple/opt-underground-prod
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the simulated reboot drops the production anchor'
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores the anchor after a simulated reboot ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "the restored production loader run is quiet: $(<"$CFW_ERR")"
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the loader restores the exact production rules'
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the start check accepts the restored policy ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "the restored start check is quiet: $(<"$CFW_ERR")"
  loader_text=$(<"$loader")
  /bin/rm -f "$loader" || fail 'cannot remove the production loader for the restart check'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a missing production loader is refused at startup'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'the missing production loader names lost policy'
  assert_contains 'restore loader then retest' "$(<"$CFW_ERR")" 'the missing production loader says to restore it'
  printf '%s\n' "$loader_text" >"$loader" || fail 'cannot restore the production loader content'
  chmod 555 "$loader" || fail 'cannot restore the production loader mode'
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the restored loader is accepted at startup'
  plist_text=$(<"$plist")
  /usr/bin/ruby -e 'p=ARGV[0]; t=File.read(p); t.sub!("<integer>30</integer>", "<integer>60</integer>") or abort; File.write(p, t)' "$plist" ||
    fail 'cannot change the production daemon interval'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a changed production daemon interval is refused at startup'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'the changed interval names lost policy'
  assert_contains 'restore loader then retest' "$(<"$CFW_ERR")" 'the changed interval says to restore the loader'
  printf '%s\n' "$plist_text" >"$plist" || fail 'cannot restore the production plist content'
  chmod 644 "$plist" || fail 'cannot restore the production plist mode'
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the restored production plist is accepted at startup'
  driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-boot-restore.bash
  [[ -f $driver && ! -L $driver ]] || fail 'the boot restore proof driver is a plain file'
  [[ -x $driver ]] || fail 'the boot restore proof driver is executable'
  /bin/bash -n "$driver" || fail 'the boot restore proof driver passes bash -n'
  uout=$CA_T/g60-8-driver-usage.out
  uerr=$CA_T/g60-8-driver-usage.err
  "$driver" extra >"$uout" 2>"$uerr" || urc=$?
  assert_eq 64 "$urc" 'the boot restore proof driver rejects extra arguments'
  assert_contains 'usage: firewall-boot-restore.bash' "$(<"$uerr")" 'the boot restore proof driver prints its usage'
  dout=$CA_T/g60-8-driver.out
  derr=$CA_T/g60-8-driver.err
  "$driver" >"$dout" 2>"$derr" || drc=$?
  g60_c02_driver_case t_60_8 'PASS C02.02 firewall_restored_before_remote_exposure' 'skip C02.02' "$drc" "$dout" "$derr"
}

t_60_9() {
  cfw_prod_entry_fixture
  local expected conf loader plist loader_text plist_text extra wrong
  local driver urc=0 uout uerr drc=0 dout derr
  expected=$(cfw_prod_rules_expected)
  ca_root install
  assert_eq 0 "$CA_RC" "the production restart policy install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the production restart policy install ends PASS'
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the baseline production start check accepts the policy ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "the baseline production start check is quiet: $(<"$CFW_ERR")"
  assert_eq production "$(ug_firewall_policy_mode)" 'without live or test anchors the firewall policy mode is production'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/opt-underground)" 'the production install creates no test anchor'
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the production install creates no live anchor'
  conf=$CA_FS/opt/underground/pf-production.conf
  loader=$CA_FS/opt/underground/pf-load-production
  plist=$CA_FS/Library/LaunchDaemons/underground.firewall-production.plist
  [[ -f $conf && -f $loader && -f $plist ]] || fail 'the production restart fixture installs config, loader and plist'
  loader_text=$(<"$loader")
  plist_text=$(<"$plist")
  cfw_pf_drop com.apple/opt-underground-prod
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a dropped production anchor is refused at startup'
  assert_contains 'cannot verify com.apple/opt-underground-prod' "$(<"$CFW_ERR")" 'the dropped anchor names the production anchor'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the dropped anchor says to restore the firewall'
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores the dropped anchor ($(<"$CFW_ERR"))"
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the restored production anchor holds the exact rules'
  extra=$(printf '%s\n%s' "$expected" 'pass in quick inet proto tcp from any to any port 2222')
  cfw_pf_put com.apple/opt-underground-prod "$extra"
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'an extra production opening is refused at startup'
  assert_contains 'cannot verify com.apple/opt-underground-prod' "$(<"$CFW_ERR")" 'the extra opening names the production anchor'
  assert_contains 'opening not allowed' "$(<"$CFW_ERR")" 'the extra opening is named as not allowed'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the extra opening says to restore the firewall'
  wrong=$(printf '%s\n' "$expected" | sed '$d')
  cfw_pf_put com.apple/opt-underground-prod "$wrong"
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'missing production rules are refused at startup'
  assert_contains 'cannot verify com.apple/opt-underground-prod' "$(<"$CFW_ERR")" 'the wrong rules name the production anchor'
  assert_contains 'production firewall rules differ' "$(<"$CFW_ERR")" 'the wrong rules are named as different'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the wrong rules say to restore the firewall'
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores changed rules ($(<"$CFW_ERR"))"
  : >"$CA_ST/pf_off" || fail 'cannot disable the pf stand-in'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a disabled firewall is refused at startup'
  assert_contains 'pf is disabled' "$(<"$CFW_ERR")" 'the disabled firewall is named'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the disabled firewall says to restore the firewall'
  /bin/rm -f "$CA_ST/pf_off" || fail 'cannot enable the pf stand-in'
  /bin/rm -f "$loader" || fail 'cannot remove the production loader'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a missing production loader is refused at startup'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'the missing production loader names lost policy'
  assert_contains 'restore loader then retest' "$(<"$CFW_ERR")" 'the missing production loader says to restore it'
  printf '%s\n' "$loader_text" >"$loader" || fail 'cannot restore the production loader content'
  chmod 555 "$loader" || fail 'cannot restore the production loader mode'
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the restored production loader is accepted at startup'
  /bin/rm -f "$plist" || fail 'cannot remove the production LaunchDaemon plist'
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'a missing production LaunchDaemon plist is refused at startup'
  assert_contains 'policy lost after restart' "$(<"$CFW_ERR")" 'the missing production plist names lost policy'
  printf '%s\n' "$plist_text" >"$plist" || fail 'cannot restore the production plist content'
  chmod 644 "$plist" || fail 'cannot restore the production plist mode'
  cfw_start_check
  assert_eq 0 "$CFW_RC" 'the restored production plist is accepted at startup'
  driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-reboot-policy.bash
  [[ -f $driver && ! -L $driver ]] || fail 'the reboot policy proof driver is a plain file'
  [[ -x $driver ]] || fail 'the reboot policy proof driver is executable'
  /bin/bash -n "$driver" || fail 'the reboot policy proof driver passes bash -n'
  uout=$CA_T/g60-9-driver-usage.out
  uerr=$CA_T/g60-9-driver-usage.err
  "$driver" >"$uout" 2>"$uerr" || urc=$?
  assert_eq 64 "$urc" 'the reboot policy proof driver rejects a missing mode'
  assert_contains 'usage: firewall-reboot-policy.bash <restored|loader-absent|policy-dropped>' "$(<"$uerr")" 'the reboot policy proof driver prints its usage'
  urc=0
  "$driver" bogus >"$uout" 2>"$uerr" || urc=$?
  assert_eq 64 "$urc" 'the reboot policy proof driver rejects an unknown mode'
  dout=$CA_T/g60-9-driver.out
  derr=$CA_T/g60-9-driver.err
  "$driver" restored >"$dout" 2>"$derr" || drc=$?
  g60_c02_driver_case t_60_9 'PASS C02.07 restart_policy_verified_before_exposure' 'skip C02.07' "$drc" "$dout" "$derr"
}

t_60_10() {
  csetup_fixture
  cfw_pf_drop com.apple/underground
  assert_eq '' "$(cfw_named_anchor_rules com.apple/underground)" 'the production boot gate fixture has no live anchor'
  ca_root install
  assert_eq 0 "$CA_RC" "the production boot gate install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the production boot gate install ends PASS'
  ca_load_config
  assert_eq production "$(ug_firewall_policy_mode)" 'the boot gate fixture is in production mode'
  local expected before_launch before_restore_launch
  local driver urc=0 uout uerr drc=0 dout derr
  expected=$(cfw_prod_rules_expected)
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the production anchor holds the exact approved rules'
  csetup_stage_sync
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the production start check accepts the installed policy ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "the healthy production start check is quiet: $(<"$CFW_ERR")"
  cfw_pf_drop com.apple/opt-underground-prod
  cfw_start_check
  assert_eq 77 "$CFW_RC" 'the production start check refuses a dropped production anchor'
  assert_contains 'cannot verify com.apple/opt-underground-prod' "$(<"$CFW_ERR")" 'the production start check verifies the production anchor'
  assert_contains 'restore firewall before exposure' "$(<"$CFW_ERR")" 'the production start check blocks exposure'
  [[ ! -s $CFW_OUT ]] || fail 'the refused production start check prints nothing to stdout'
  before_launch=$(wc -l <"$CA_ST/launchctl.log")
  g60_c02_make sync-agent
  assert_eq 1 "$G60_C02_RC" 'the sync agent make fails while the production anchor is missing'
  assert_eq 77 "$ug_sync_launch_rc" 'the sync agent make records the unsafe gate exit'
  assert_contains 'restore firewall before exposure' "$(<"$G60_C02_ERR")" 'the sync agent gate names the restore requirement'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootstrap gui/'; then
    fail 'the sync agent is not bootstrapped before the production anchor verifies'
  fi
  [[ ! -e $CA_ST/sync_agent_loaded ]] || fail 'the sync agent is not loaded before the production anchor verifies'
  g60_c02_make tools-daemon
  assert_eq 1 "$G60_C02_RC" 'the tools daemon make fails while the production anchor is missing'
  assert_eq 77 "$ug_sync_launch_rc" 'the tools daemon make records the unsafe gate exit'
  assert_contains 'restore firewall before exposure' "$(<"$G60_C02_ERR")" 'the tools daemon gate names the restore requirement'
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootstrap system'; then
    fail 'the tools daemon is not bootstrapped before the production anchor verifies'
  fi
  if tail -n +"$((before_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'underground.tools.plist'; then
    fail 'the tools daemon plist is not bootstrapped before the production anchor verifies'
  fi
  [[ ! -e $CA_ST/tools_daemon_loaded ]] || fail 'the tools daemon is not loaded before the production anchor verifies'
  cfw_prod_loader_run
  assert_eq 0 "$CFW_RC" "the production loader restores the anchor ($(<"$CFW_ERR"))"
  assert_eq "$expected" "$(cfw_named_anchor_rules com.apple/opt-underground-prod | ug_pf_normalize)" 'the restored production anchor holds the exact approved rules'
  cfw_start_check
  assert_eq 0 "$CFW_RC" "the restored production start check accepts the policy ($(<"$CFW_ERR"))"
  [[ ! -s $CFW_ERR ]] || fail "the restored production start check is quiet: $(<"$CFW_ERR")"
  before_restore_launch=$(wc -l <"$CA_ST/launchctl.log")
  g60_c02_make sync-agent
  assert_eq 0 "$G60_C02_RC" "the sync agent starts after the production anchor verifies ($(<"$G60_C02_ERR"))"
  tail -n +"$((before_restore_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootstrap gui/' || fail 'the restored gate bootstraps the sync agent'
  [[ -e $CA_ST/sync_agent_loaded ]] || fail 'the restored gate loads the sync agent'
  g60_c02_make tools-daemon
  assert_eq 0 "$G60_C02_RC" "the tools daemon starts after the production anchor verifies ($(<"$G60_C02_ERR"))"
  tail -n +"$((before_restore_launch + 1))" "$CA_ST/launchctl.log" | grep -q 'bootstrap system' || fail 'the restored gate bootstraps the tools daemon'
  [[ -e $CA_ST/tools_daemon_loaded ]] || fail 'the restored gate loads the tools daemon'
  driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-boot-gate.bash
  [[ -f $driver && ! -L $driver ]] || fail 'the boot gate proof driver is a plain file'
  [[ -x $driver ]] || fail 'the boot gate proof driver is executable'
  /bin/bash -n "$driver" || fail 'the boot gate proof driver passes bash -n'
  uout=$CA_T/g60-10-driver-usage.out
  uerr=$CA_T/g60-10-driver-usage.err
  "$driver" >"$uout" 2>"$uerr" || urc=$?
  assert_eq 64 "$urc" 'the boot gate proof driver rejects a missing target'
  assert_contains 'usage: firewall-boot-gate.bash <target-ipv4> [target-ipv6]' "$(<"$uerr")" 'the boot gate proof driver prints its usage'
  if [[ -n ${UG_FIREWALL_BOOT_GATE_IPV4:-} ]]; then
    dout=$CA_T/g60-10-driver.out
    derr=$CA_T/g60-10-driver.err
    if [[ -n ${UG_FIREWALL_BOOT_GATE_IPV6:-} ]]; then
      "$driver" "$UG_FIREWALL_BOOT_GATE_IPV4" "$UG_FIREWALL_BOOT_GATE_IPV6" >"$dout" 2>"$derr" || drc=$?
    else
      "$driver" "$UG_FIREWALL_BOOT_GATE_IPV4" >"$dout" 2>"$derr" || drc=$?
    fi
    g60_c02_driver_case t_60_10 'PASS C02.08 no_accept_before_anchor_verified' 'skip C02.08' "$drc" "$dout" "$derr"
  else
    printf 'skip t_60_10: external boot observer precondition absent; start this driver on a separate non-root Mac with UG_FIREWALL_BOOT_GATE_IPV4=<target-ipv4> (optional UG_FIREWALL_BOOT_GATE_IPV6), reboot the target, and touch UG_FIREWALL_VERIFIED_MARKER after the anchor verifies; external proof trigger: tests/proof-drivers/firewall-boot-gate.bash <target-ipv4> [target-ipv6]\n' >&2
  fi
}

t_60_11() {
  cfw_prod_fixture
  local expected policy line idx=0 total=0 pass443_v4=0 pass443_v6=0 block443=0 final_all=0
  local before_pf before_test before_live before_prod base lan_allow net_allow timeout_file
  local driver urc=0 uout uerr drc=0 dout derr
  expected=$(cfw_prod_rules_expected)
  g60_c02_cli_policy
  assert_eq 0 "$G60_C02_RC" "the production firewall policy command succeeds ($(<"$G60_C02_ERR"))"
  [[ ! -s $G60_C02_ERR ]] || fail 'a healthy production firewall policy command is quiet'
  assert_eq "$expected" "$(<"$G60_C02_OUT")" 'the production firewall policy command prints the exact approved rules'
  policy=$(<"$G60_C02_OUT")
  [[ $policy != *8378* ]] || fail 'the production policy excludes the test port 8378'
  while IFS= read -r line; do
    idx=$((idx + 1))
    case $line in
      'pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443')
        pass443_v4=$idx
        ;;
      'pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443')
        pass443_v6=$idx
        ;;
      'block return in quick proto tcp from any to any port 443')
        block443=$idx
        ;;
      'block return in quick all')
        final_all=$idx
        ;;
    esac
  done <<<"$policy"
  total=$idx
  assert_eq 11 "$total" 'the production policy has eleven rules'
  (( pass443_v4 > 0 && pass443_v6 > 0 )) || fail 'the production policy passes tailnet IPv4 and IPv6 to TCP 443'
  (( block443 > pass443_v4 && block443 > pass443_v6 )) ||
    fail 'the TCP 443 block rule follows both tailnet pass rules'
  (( final_all == total && final_all > block443 )) ||
    fail 'the final catch-all block rule is the last production rule'
  cfw_pf_put com.apple/opt-underground "$(ug_firewall_rules)"
  before_pf=$(<"$CA_ST/pf.json")
  before_test=$(cfw_anchor_rules)
  before_live=$(cfw_named_anchor_rules com.apple/underground)
  before_prod=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  base=$CA_T/g60-11-evidence
  cfw_evidence_valid >"$base" || fail 'cannot write the valid production evidence'
  assert_contains 'path lan 192.168.1.5 4 tcp 443 refused' "$(<"$base")" 'the valid evidence declares the LAN TCP 443 refusal'
  g60_c02_cli_evidence "$base"
  assert_eq 0 "$G60_C02_RC" "the ug-firewall evidence command accepts valid evidence ($(<"$G60_C02_ERR"))"
  [[ ! -s $G60_C02_ERR ]] || fail 'accepted production evidence prints nothing to stderr'
  assert_eq 'production firewall evidence accepted; nothing was changed' "$(<"$G60_C02_OUT")" 'the ug-firewall evidence command prints the acceptance line'
  lan_allow=$CA_T/g60-11-lan-allow
  sed 's/^path lan 192\.168\.1\.5 4 tcp 443 refused$/path lan 192.168.1.5 4 tcp 443 allow/' "$base" >"$lan_allow" ||
    fail 'cannot write the LAN TCP 443 allow evidence'
  assert_contains 'path lan 192.168.1.5 4 tcp 443 allow' "$(<"$lan_allow")" 'the LAN evidence changes only the TCP 443 decision'
  g60_c02_assert_evidence_refused "$lan_allow" 1 'outside path reachable' 'a LAN allow at TCP 443'
  net_allow=$CA_T/g60-11-net-allow
  sed 's/^path internet 203\.0\.113\.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 allow/' "$base" >"$net_allow" ||
    fail 'cannot write the internet TCP 443 allow evidence'
  assert_contains 'path internet 203.0.113.5 4 tcp 443 allow' "$(<"$net_allow")" 'the internet evidence changes only the TCP 443 decision'
  g60_c02_assert_evidence_refused "$net_allow" 1 'outside path reachable' 'an internet allow at TCP 443'
  timeout_file=$CA_T/g60-11-internet-timeout
  sed 's/^path internet 203\.0\.113\.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 timeout/' "$base" >"$timeout_file" ||
    fail 'cannot write the internet TCP 443 timeout evidence'
  assert_contains 'path internet 203.0.113.5 4 tcp 443 timeout' "$(<"$timeout_file")" 'the internet evidence changes only the TCP 443 decision'
  g60_c02_assert_evidence_refused "$timeout_file" 124 'probe timed out; timeout is not closed' 'an internet TCP 443 probe timeout'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'the evidence command leaves the pf fixture unchanged'
  assert_eq "$before_test" "$(cfw_anchor_rules)" 'the evidence command leaves the test anchor unchanged'
  assert_eq "$before_live" "$(cfw_named_anchor_rules com.apple/underground)" 'the evidence command leaves the live anchor unchanged'
  assert_eq "$before_prod" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the evidence command leaves the production anchor unchanged'
  driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-lan-client.bash
  [[ -f $driver && ! -L $driver ]] || fail 'the LAN client proof driver is a plain file'
  [[ -x $driver ]] || fail 'the LAN client proof driver is executable'
  /bin/bash -n "$driver" || fail 'the LAN client proof driver passes bash -n'
  uout=$CA_T/g60-11-driver-usage.out
  uerr=$CA_T/g60-11-driver-usage.err
  "$driver" >"$uout" 2>"$uerr" || urc=$?
  assert_eq 64 "$urc" 'the LAN client proof driver rejects a missing address'
  assert_contains 'usage: firewall-lan-client.bash <mac-lan-ipv4>' "$(<"$uerr")" 'the LAN client proof driver prints its usage'
  if [[ -n ${UG_FIREWALL_LAN_IP:-} ]]; then
    dout=$CA_T/g60-11-driver.out
    derr=$CA_T/g60-11-driver.err
    "$driver" "$UG_FIREWALL_LAN_IP" >"$dout" 2>"$derr" || drc=$?
    g60_c02_driver_case t_60_11 'PASS C02.09 external_connection_refused' 'skip C02.09' "$drc" "$dout" "$derr"
  else
    printf 'skip t_60_11: external LAN client precondition absent; external proof trigger: UG_FIREWALL_LAN_IP=<production Mac LAN IPv4> tests/proof-drivers/firewall-lan-client.bash <mac-lan-ipv4>\n' >&2
  fi
}

g60_c03_commit_field() {
  printf '%s' "$1" | /usr/bin/ruby -rjson -e '
d = JSON.parse(STDIN.read)
v = d["commit"]
abort "missing commit" unless v.is_a?(String) && !v.empty?
puts v
'
}

g60_c03_plist_interval() {
  /usr/bin/ruby -e '
text = File.read(ARGV[0])
m = text.match(%r{<key>StartInterval</key>\s*<integer>([0-9]+)</integer>})
abort "no StartInterval integer in #{ARGV[0]}" unless m
puts m[1]
' "$1"
}

g60_c03_now() {
  /usr/bin/ruby -e 'printf "%.6f\n", Process.clock_gettime(Process::CLOCK_MONOTONIC)'
}

g60_c03_add() {
  /usr/bin/ruby -e 'printf "%.6f\n", Float(ARGV[0]) + Float(ARGV[1])' "$1" "$2"
}

g60_c03_float_ge() {
  /usr/bin/ruby -e 'exit(Float(ARGV[0]) >= Float(ARGV[1]) ? 0 : 1)' "$1" "$2"
}

g60_c03_float_le() {
  /usr/bin/ruby -e 'exit(Float(ARGV[0]) <= Float(ARGV[1]) ? 0 : 1)' "$1" "$2"
}

g60_c03_stop_scheduler() {
  local pid=$1 stop=$2 done=$3 i=0
  : >"$stop" || true
  while [[ ! -e $done ]] && (( i < 150 )); do
    sleep 0.1
    i=$((i + 1))
  done
  if [[ ! -e $done ]]; then
    kill -TERM "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || true
}

g60_c03_stop_fail() {
  local pid=$1 stop=$2 done=$3 msg=$4
  g60_c03_stop_scheduler "$pid" "$stop" "$done"
  fail "$msg"
}

g60_c03_service_fixture() {
  cs_fixture
  cs_prod_install
  # Launchd validates log paths with Links.relative_path?; load it before the link observer.
  cp "$UG_REPO_ROOT/core/lib/links.rb" "$CS_PROD/lib/service-links.rb" || fail 'cannot stage service path checks'
  G60_BASE=$(cd "$CS_BASE" && pwd -P) || fail 'cannot resolve the service fixture base'
  G60_OWNER_NAME=$(id -un) || fail 'cannot read the current user'
  G60_OWNER_HOME=$G60_BASE/fake-owner-home
  G60_AGENT_HOME=$G60_BASE/fake-agent-home
  G60_STUB=$G60_BASE/stub-bin
  G60_STATE=$G60_BASE/launchd-state
  G60_ETC=$G60_BASE/fake-etc.rb
  mkdir -p "$G60_OWNER_HOME" "$G60_AGENT_HOME" "$G60_STUB" "$G60_STATE" "$CS_PROD/wish" ||
    fail 'cannot make the service fixture folders'
  chmod 700 "$G60_OWNER_HOME" "$G60_AGENT_HOME" "$G60_STATE" ||
    fail 'cannot close the fake homes and launch state'
  chmod 755 "$G60_STUB" "$CS_PROD/wish" || fail 'cannot open the stub folder and wish folder'
  cat >"$G60_ETC" <<'RUBY' || fail 'cannot write the fake Etc helper'
require 'etc'
module Etc
  class << self
    alias_method :__g60_c03_getpwuid, :getpwuid
    alias_method :__g60_c03_getpwnam, :getpwnam
    def getpwuid(uid = Process.uid)
      if uid == Process.uid
        return Struct.new(:name, :dir, :uid).new(ENV.fetch('G60_OWNER_NAME'), ENV.fetch('G60_OWNER_HOME'), Process.uid)
      end
      __g60_c03_getpwuid(uid)
    end
    def getpwnam(name)
      if name == ENV.fetch('G60_OWNER_NAME')
        return Struct.new(:name, :dir, :uid).new(name, ENV.fetch('G60_OWNER_HOME'), Process.uid)
      elsif name == ENV.fetch('G60_AGENT_NAME')
        return Struct.new(:name, :dir, :uid).new(name, ENV.fetch('G60_AGENT_HOME'), Process.uid)
      end
      __g60_c03_getpwnam(name)
    end
  end
end
RUBY
  cat >"$G60_STUB/launchctl" <<'SH' || fail 'cannot write the launchctl stub'
#!/bin/sh
st=$G60_LAUNCHD_STATE
key() { printf '%s' "$1" | tr '/.' '__'; }
case $1 in
  print)
    k=$(key "$2")
    if [ -f "$st/loaded/$k" ]; then
      printf 'state = running\n'
      printf 'pid = 4242\n'
      exit 0
    fi
    printf 'Could not find service\n'
    exit 113 ;;
  enable|disable|kickstart) exit 0 ;;
  bootstrap)
    k=$(key "$2/$(basename "$3" .plist)")
    mkdir -p "$st/loaded"
    : >"$st/loaded/$k"
    exit 0 ;;
  bootout)
    k=$(key "$2")
    rm -f "$st/loaded/$k"
    exit 0 ;;
  *) exit 1 ;;
esac
SH
  cat >"$G60_STUB/tailscale" <<'RUBY' || fail 'cannot write the tailscale stub'
#!/usr/bin/ruby
require 'json'
st = ENV.fetch('G60_LAUNCHD_STATE')
host = 'mac.example.ts.net'
begin
  File.open(File.join(st, 'tailscale.log'), 'a') { |f| f.puts(ARGV.join(' ')) }
rescue StandardError
  nil
end
state_path = File.join(st, 'tailscale_serve.json')
def g60_c03_load_serve(path)
  doc = (JSON.parse(File.read(path)) rescue nil)
  doc = {} unless doc.is_a?(Hash)
  doc['TCP'] = {} unless doc['TCP'].is_a?(Hash)
  doc['Web'] = {} unless doc['Web'].is_a?(Hash)
  doc
end
def g60_c03_save_serve(path, doc)
  File.write(path, JSON.generate(doc) + "\n")
end
if ARGV == %w[serve status --json]
  doc = g60_c03_load_serve(state_path)
  out = {}
  out['TCP'] = doc['TCP'] unless doc['TCP'].empty?
  out['Web'] = doc['Web'] unless doc['Web'].empty?
  puts JSON.generate(out)
  exit 0
end
exit 1 unless ARGV[0] == 'serve'
port = nil
path = nil
rest = []
i = 1
while i < ARGV.length
  arg = ARGV[i]
  case arg
  when '--bg', '--yes' then nil
  when /\A--https=(.+)\z/ then port = Regexp.last_match(1)
  when '--https' then i += 1; port = ARGV[i]
  when /\A--set-path=(.+)\z/ then path = Regexp.last_match(1)
  when '--set-path' then i += 1; path = ARGV[i]
  else rest << arg
  end
  i += 1
end
target = rest.last
if target == 'off'
  doc = g60_c03_load_serve(state_path)
  web = "#{host}:#{port}"
  handlers = doc['Web'][web].is_a?(Hash) && doc['Web'][web]['Handlers'].is_a?(Hash) ? doc['Web'][web]['Handlers'] : {}
  if path
    handlers.delete(path)
  else
    handlers = {}
  end
  if handlers.empty?
    doc['Web'].delete(web)
    doc['TCP'].delete(port.to_s)
  else
    doc['Web'][web]['Handlers'] = handlers
  end
  g60_c03_save_serve(state_path, doc)
  exit 0
end
exit 1 if target.nil? || port.nil?
path ||= '/'
doc = g60_c03_load_serve(state_path)
web = "#{host}:#{port}"
doc['TCP'][port.to_s] = { 'HTTPS' => true }
doc['Web'][web] = { 'Handlers' => {} } unless doc['Web'][web].is_a?(Hash) && doc['Web'][web]['Handlers'].is_a?(Hash)
proxy = target.start_with?('http://', 'https://', 'unix:') ? target : "http://#{target}"
doc['Web'][web]['Handlers'][path] = { 'Proxy' => proxy }
g60_c03_save_serve(state_path, doc)
exit 0
RUBY
  chmod 755 "$G60_STUB/launchctl" "$G60_STUB/tailscale" ||
    fail 'cannot make the service stubs executable'
  cs_prod_config "file://$CS_REMOTE" main
  printf 'proxy_port: 8443\n' >>"$CS_PROD_CONFIG" || fail 'cannot configure the route port'
  chmod 600 "$CS_PROD_CONFIG" || fail 'cannot close the production service host config'
}

g60_c03_run() {
  G60_RC=0
  G60_OUT=$(PATH="$G60_STUB:$PATH" \
    G60_OWNER_NAME="$G60_OWNER_NAME" G60_OWNER_HOME="$G60_OWNER_HOME" \
    G60_AGENT_NAME="$CS_ACCOUNT" G60_AGENT_HOME="$G60_AGENT_HOME" G60_LAUNCHD_STATE="$G60_STATE" \
    /usr/bin/ruby -r "$G60_ETC" -r "$CS_PROD/lib/service-links.rb" "$CS_PROD_BIN" --config "$CS_PROD_CONFIG" "$@" 2>"$G60_BASE/sync.err") || G60_RC=$?
}

g60_c03_save_out() {
  printf '%s' "$G60_OUT" >"$1" || fail 'cannot save the sync output'
}

g60_c03_install_tool() {
  mkdir -p "$CS_PROD/tools/alpha/1.0/bin" || fail 'cannot make the installed tool folders'
  chmod 755 "$CS_PROD/tools" "$CS_PROD/tools/alpha" "$CS_PROD/tools/alpha/1.0" \
    "$CS_PROD/tools/alpha/1.0/bin" || fail 'cannot open the installed tool folders'
  printf 'tool-one\n' >"$CS_PROD/tools/alpha/1.0/bin/run" || fail 'cannot write the installed tool program'
  chmod 755 "$CS_PROD/tools/alpha/1.0/bin/run" || fail 'cannot make the installed tool program executable'
  ln -s 1.0 "$CS_PROD/tools/alpha/current" || fail 'cannot point the tool current link at 1.0'
}

g60_c03_assert_route() {
  local serve=$1 path=$2 prox=$3
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
web = (d["Web"].is_a?(Hash) ? d["Web"]["mac.example.ts.net:8443"] : nil)
handlers = web.is_a?(Hash) ? web["Handlers"] : nil
entry = handlers.is_a?(Hash) ? handlers[ARGV[1]] : nil
exit 1 unless entry.is_a?(Hash) && entry["Proxy"] == ARGV[2]
' "$serve" "$path" "$prox" || fail "the tailscale route $path is missing or changed"
}

t_60_12() {
  csy_install_without_links
  local remote=$CS_DIR/server.git repo=$CS_DIR/work
  local main_tip tip1 tip2 out content
  cs_git init -q --bare "$remote" || fail 'cannot create bare server repository'
  cs_git init -q -b main "$repo" || fail 'cannot create work repository'
  printf 'places: [{from: item.txt}]\n' >"$repo/places.yml" || fail 'cannot write places config'
  printf 'main-content\n' >"$repo/item.txt" || fail 'cannot write main item'
  cs_git -C "$repo" add places.yml item.txt || fail 'cannot add main files'
  cs_git -C "$repo" commit -qm main || fail 'cannot commit main'
  main_tip=$(cs_git -C "$repo" rev-parse HEAD) || fail 'cannot read main tip'
  cs_git -C "$repo" checkout -q -b next || fail 'cannot create next branch'
  printf 'next-content\n' >"$repo/item.txt" || fail 'cannot write next item'
  cs_git -C "$repo" commit -qam next || fail 'cannot commit next'
  cs_git -C "$repo" checkout -q -b release-test || fail 'cannot create release-test branch'
  printf 'release-test-one\n' >"$repo/item.txt" || fail 'cannot write release-test item'
  cs_git -C "$repo" commit -qam 'release-test one' || fail 'cannot commit release-test one'
  tip1=$(cs_git -C "$repo" rev-parse HEAD) || fail 'cannot read release-test tip'
  cs_git -C "$repo" push -q "$remote" main next release-test || fail 'cannot push all branches'

  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/example.pub]\nsource: file://%s\nbranch: release-test\n' \
    "$(ca_test_name "$(id -un)")" "$CS_ROOT" "$remote" >"$CS_CONFIG" || fail 'cannot write release-test host config'

  csy_run --check --json
  assert_eq 0 "$CS_RC" "a release-test preview succeeds: $CS_OUT"
  out=$(g60_c03_commit_field "$CS_OUT") || fail "preview output is not JSON: $CS_OUT"
  assert_eq "$tip1" "$out" 'preview commit is the release-test tip'
  printf '%s' "$CS_OUT" | /usr/bin/ruby -rjson -e '
d = JSON.parse(STDIN.read)
abort d.inspect unless Array(d["placed"]).include?("item.txt")
' || fail 'preview does not name placed item.txt'
  [[ ! -e $CS_ROOT/config/current && ! -L $CS_ROOT/config/current ]] || fail 'preview wrote a current link'
  [[ ! -e $CS_PUBLISHED/underground.json && ! -L $CS_PUBLISHED/underground.json ]] || fail 'preview wrote published status'

  csy_run --json
  assert_eq 0 "$CS_RC" "release-test delivery succeeds: $CS_OUT"
  out=$(g60_c03_commit_field "$CS_OUT") || fail "delivery output is not JSON: $CS_OUT"
  assert_eq "$tip1" "$out" 'delivery commit is the release-test tip'
  assert_eq "$tip1" "$(readlink "$CS_ROOT/config/current")" 'current points at the release-test tip'
  assert_eq "$tip1" "$(cs_git -C "$CS_ROOT/owner/fetched/repo.git" rev-parse refs/ug/candidate)" 'fetched candidate is the release-test tip'
  content=$(<"$CS_ROOT/config/current/item.txt")
  assert_eq 'release-test-one' "$content" 'release-test content was delivered'
  [[ $content != main-content && $content != next-content ]] || fail 'main or next content was delivered'
  [[ $(readlink "$CS_ROOT/config/current") != "$main_tip" ]] || fail 'the main tip was delivered instead of release-test'
  [[ -f $CS_PUBLISHED/underground.json && ! -L $CS_PUBLISHED/underground.json ]] || fail 'delivery did not publish status'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
facts = d["facts"].is_a?(Array) ? d["facts"] : []
f = facts.find { |x| x.is_a?(Hash) && x["name"] == "delivered commit" }
abort d.inspect unless d["state"] == "ok" && f && f["text"] == ARGV[1]
' "$CS_PUBLISHED/underground.json" "$tip1" || fail 'published status does not name the release-test commit'

  printf 'release-test-two\n' >"$repo/item.txt" || fail 'cannot write second release-test item'
  cs_git -C "$repo" commit -qam 'release-test two' || fail 'cannot commit release-test two'
  tip2=$(cs_git -C "$repo" rev-parse HEAD) || fail 'cannot read second release-test tip'
  [[ $tip2 != "$tip1" ]] || fail 'second release-test commit did not advance the tip'
  cs_git -C "$repo" push -q "$remote" release-test || fail 'cannot push second release-test commit'

  csy_run --json
  assert_eq 0 "$CS_RC" "second release-test delivery succeeds: $CS_OUT"
  out=$(g60_c03_commit_field "$CS_OUT") || fail "second delivery output is not JSON: $CS_OUT"
  assert_eq "$tip2" "$out" 'second delivery commit is the new release-test tip'
  assert_eq "$tip2" "$(readlink "$CS_ROOT/config/current")" 'current moves to the new release-test tip'
  assert_eq 'release-test-two' "$(<"$CS_ROOT/config/current/item.txt")" 'new release-test content was delivered'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
facts = d["facts"].is_a?(Array) ? d["facts"] : []
f = facts.find { |x| x.is_a?(Hash) && x["name"] == "delivered commit" }
abort d.inspect unless d["state"] == "ok" && f && f["text"] == ARGV[1]
' "$CS_PUBLISHED/underground.json" "$tip2" || fail 'published status does not name the new release-test commit'
}

t_60_13() {
  csetup_fixture
  csetup_install_account
  csetup_sync_config 2
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "sync install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'sync install ends PASS'
  local host plist p interval
  host=$(<"$CA_FS/opt/underground/owner/host.yml")
  assert_contains '"every":2' "$host" 'installed host.yml holds every 2'
  plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist
  [[ -f $plist && ! -L $plist ]] || fail 'rendered LaunchAgent plist is missing'
  p=$(<"$plist")
  assert_contains '<integer>2</integer>' "$p" 'rendered LaunchAgent StartInterval is 2'
  assert_contains '<string>/usr/bin/ruby</string>' "$p" 'LaunchAgent runs system Ruby'
  assert_contains '<string>/opt/underground/bin/ug-sync</string>' "$p" 'LaunchAgent runs the installed ug-sync'
  assert_contains '<string>--config</string>' "$p" 'LaunchAgent passes --config'
  assert_contains '<string>/opt/underground/owner/host.yml</string>' "$p" 'LaunchAgent passes the installed host.yml'
  interval=$(g60_c03_plist_interval "$plist") || fail 'cannot extract StartInterval from the rendered plist'
  assert_eq 2 "$interval" 'rendered StartInterval integer is 2'

  csy_install_without_links
  local remote=$CS_DIR/server.git repo=$CS_DIR/work
  local commit1 commit2 single_line single_run single_rc
  local stop=$CS_DIR/scheduler.stop ran=$CS_DIR/scheduler.ran done=$CS_DIR/scheduler.done log=$CS_DIR/scheduler.log
  local sched_pid start first_deadline push_time deadline arrival timeout bound elapsed now current content
  cs_git init -q --bare "$remote" || fail 'cannot create bare server repository'
  cs_git init -q -b next "$repo" || fail 'cannot create work repository'
  printf 'places: [{from: item.txt}]\n' >"$repo/places.yml" || fail 'cannot write places config'
  printf 'one\n' >"$repo/item.txt" || fail 'cannot write first item'
  cs_git -C "$repo" add places.yml item.txt || fail 'cannot add first files'
  cs_git -C "$repo" commit -qm one || fail 'cannot commit first item'
  commit1=$(cs_git -C "$repo" rev-parse HEAD) || fail 'cannot read first commit'
  cs_git -C "$repo" push -q "$remote" next || fail 'cannot push first commit'
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/example.pub]\nsource: file://%s\nbranch: next\nevery: %s\n' \
    "$(ca_test_name "$(id -un)")" "$CS_ROOT" "$remote" "$interval" >"$CS_CONFIG" || fail 'cannot write sync host config'

  csy_run --json
  assert_eq 0 "$CS_RC" "initial production delivery succeeds: $CS_OUT"
  assert_eq "$commit1" "$(readlink "$CS_ROOT/config/current")" 'initial delivery points at commit1'
  assert_eq one "$(<"$CS_ROOT/config/current/item.txt")" 'initial delivery has content one'

  single_line=$(/usr/bin/ruby -e '
t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
ok = system(ARGV[0], "--config", ARGV[1], out: File::NULL, err: File::NULL)
t1 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
printf("%.6f %d\n", t1 - t0, ok ? 0 : 1)
' "$CS_ROOT/bin/ug-sync" "$CS_CONFIG") || fail 'cannot time a no-change production sync'
  single_run=${single_line%% *}
  single_rc=${single_line##* }
  assert_eq 0 "$single_rc" 'a no-change production sync succeeds'
  /usr/bin/ruby -e 't = Float(ARGV[0]); abort "bad single_run #{ARGV[0]}" unless t > 0' "$single_run" ||
    fail "invalid no-change duration [$single_run]"

  rm -f "$stop" "$ran" "$done" "$log"
  (
    while [[ ! -e $stop ]]; do
      "$CS_ROOT/bin/ug-sync" --config "$CS_CONFIG" >>"$log" 2>&1 || true
      : >"$ran"
      tick=0
      while (( tick < interval * 10 )) && [[ ! -e $stop ]]; do
        sleep 0.1
        tick=$((tick + 1))
      done
    done
    : >"$done"
  ) &
  sched_pid=$!

  start=$(g60_c03_now) || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot read the monotonic clock'
  first_deadline=$(g60_c03_add "$start" "$(g60_c03_add "$single_run" 15)") ||
    g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot compute the first run deadline'
  while [[ ! -e $ran ]]; do
    now=$(g60_c03_now) || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot read the monotonic clock'
    if g60_c03_float_ge "$now" "$first_deadline"; then
      g60_c03_stop_fail "$sched_pid" "$stop" "$done" "the scheduler did not finish its first run within the measured start timeout; log: $(tail -n 5 "$log" 2>/dev/null || true)"
    fi
    sleep 0.05
  done

  printf 'two\n' >"$repo/item.txt" || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot write second item'
  cs_git -C "$repo" commit -qam two || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot commit second item'
  commit2=$(cs_git -C "$repo" rev-parse HEAD) || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot read second commit'
  cs_git -C "$repo" push -q "$remote" next || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot push second commit'
  push_time=$(g60_c03_now) || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot read the monotonic clock'

  timeout=$(g60_c03_add "$interval" "$single_run") ||
    g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot compute the arrival timeout'
  timeout=$(g60_c03_add "$timeout" 15) ||
    g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot compute the arrival timeout'
  deadline=$(g60_c03_add "$push_time" "$timeout") ||
    g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot compute the arrival deadline'
  arrival=''
  while :; do
    current=$(readlink "$CS_ROOT/config/current" 2>/dev/null || true)
    if [[ $current == "$commit2" && -f $CS_ROOT/config/current/item.txt ]]; then
      content=$(<"$CS_ROOT/config/current/item.txt")
      if [[ $content == two ]]; then
        arrival=$(g60_c03_now) || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot read the monotonic clock'
        break
      fi
    fi
    now=$(g60_c03_now) || g60_c03_stop_fail "$sched_pid" "$stop" "$done" 'cannot read the monotonic clock'
    if g60_c03_float_ge "$now" "$deadline"; then
      g60_c03_stop_fail "$sched_pid" "$stop" "$done" "commit2 did not arrive within the measured budget: interval=$interval single_run=$single_run timeout=$timeout current=[$current] log=$(tail -n 5 "$log" 2>/dev/null || true)"
    fi
    sleep 0.05
  done

  g60_c03_stop_scheduler "$sched_pid" "$stop" "$done"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
facts = d["facts"].is_a?(Array) ? d["facts"] : []
f = facts.find { |x| x.is_a?(Hash) && x["name"] == "delivered commit" }
abort d.inspect unless d["state"] == "ok" && f && f["text"] == ARGV[1]
' "$CS_PUBLISHED/underground.json" "$commit2" || fail 'published status does not name commit2 after the scheduled delivery'
  assert_eq two "$(<"$CS_ROOT/config/current/item.txt")" 'commit2 content two arrived in the store'
  assert_eq "$commit2" "$(readlink "$CS_ROOT/config/current")" 'current moved to commit2'
  elapsed=$(/usr/bin/ruby -e 'printf "%.6f\n", Float(ARGV[0]) - Float(ARGV[1])' "$arrival" "$push_time") ||
    fail 'cannot compute the measured arrival elapsed time'
  bound=$(g60_c03_add "$interval" "$single_run") || fail 'cannot compute the measured arrival bound'
  bound=$(g60_c03_add "$bound" 3.0) || fail 'cannot compute the measured arrival bound'
  g60_c03_float_ge "$elapsed" 0 ||
    fail "arrival elapsed time was negative: elapsed=$elapsed arrival=$arrival push=$push_time"
  if ! g60_c03_float_le "$elapsed" "$bound"; then
    fail "arrival exceeded the measured plist interval budget: elapsed=$elapsed bound=$bound interval=$interval single_run=$single_run"
  fi
  assert_eq 2 "$interval" 'the measured arrival budget uses the rendered plist interval 2'
}

t_60_14() {
  g60_c03_service_fixture
  local tip1 tip2 plan
  local plist=$G60_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local loaded=$G60_STATE/loaded/user_$(id -u)_underground_svc_one
  local applied=$CS_PROD_OWNER/services.applied.json
  local serve=$G60_STATE/tailscale_serve.json
  local link=$CS_PROD/agent-home
  local approval=$CS_PROD_OWNER/withdrawal-approval.json
  mkdir -p "$CS_WORK/bin" || fail 'cannot make the work bin folder'
  printf 'keep\n' >"$CS_WORK/keep.txt" || fail 'cannot write keep.txt'
  printf 'gone\n' >"$CS_WORK/gone.txt" || fail 'cannot write gone.txt'
  printf '#!/bin/sh\nexit 0\n' >"$CS_WORK/bin/run" || fail 'cannot write bin/run'
  chmod 755 "$CS_WORK/bin/run" || fail 'cannot make bin/run executable'
  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write places.yml'
places:
  - from: keep.txt
    to: .config/keep.txt
  - from: gone.txt
    to: .config/gone.txt
  - from: bin/run
    to: .config/bin/run
YAML
  cat >"$CS_WORK/services.yml" <<'YAML' || fail 'cannot write services.yml'
format: 1
services:
  - name: one
    run: ["store:bin/run"]
    as: owner
    when: always
    route: /one
    upstream: 127.0.0.1:8123
YAML
  cat >"$CS_WORK/tools.yml" <<'YAML' || fail 'cannot write tools.yml'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha
    sha256: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
YAML
  g60_c03_install_tool
  printf '{"format":1,"enabled":["one"]}\n' >"$CS_PROD_OWNER/services.state.json" ||
    fail 'cannot enable the service'
  chmod 600 "$CS_PROD_OWNER/services.state.json" || fail 'cannot close the service state file'
  cs_publish first
  tip1=$CS_TIP

  g60_c03_run --json
  assert_eq 0 "$G60_RC" "the initial service delivery works: $G60_OUT $(<"$G60_BASE/sync.err")"
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'the initial delivery points at the first commit'
  [[ -L $link/.config/keep.txt ]] || fail 'the initial delivery did not link keep.txt'
  assert_eq keep "$(<"$link/.config/keep.txt")" 'the keep link reads its content'
  [[ -L $link/.config/gone.txt ]] || fail 'the initial delivery did not link gone.txt'
  assert_eq gone "$(<"$link/.config/gone.txt")" 'the gone link reads its content'
  [[ -f $plist && ! -L $plist ]] || fail 'the initial delivery did not write the service plist'
  [[ -f $loaded ]] || fail 'the initial delivery did not load the service job'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
r = Array(d["routes"])
j = d["jobs"].is_a?(Hash) ? d["jobs"]["one"] : nil
exit 1 unless d["commit"] == ARGV[1] && j.is_a?(Hash) && j["commit"] == ARGV[1] &&
              r.length == 1 && r[0]["path"] == "/one" && r[0]["upstream"] == "http://127.0.0.1:8123"
' "$applied" "$tip1" || fail 'the initial delivery did not record the service job and route'
  g60_c03_assert_route "$serve" /one http://127.0.0.1:8123

  rm "$CS_WORK/gone.txt" || fail 'cannot remove gone.txt from the work tree'
  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write the second places.yml'
places:
  - from: keep.txt
    to: .config/keep.txt
  - from: bin/run
    to: .config/bin/run
YAML
  cs_publish second
  tip2=$CS_TIP

  g60_c03_run --json
  assert_eq 78 "$G60_RC" "an unapproved withdrawal is refused: $G60_OUT"
  g60_c03_save_out "$G60_BASE/unapproved.json"
  assert_eq withdrawal "$(cs_file_get "$G60_BASE/unapproved.json" id)" 'the unapproved withdrawal error is named'
  assert_contains 'withdrawal not approved' "$(cs_file_get "$G60_BASE/unapproved.json" text)" 'the unapproved withdrawal names the missing approval'
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'the unapproved withdrawal keeps the old delivery'
  [[ -L $link/.config/gone.txt ]] || fail 'the unapproved withdrawal removed the gone link'
  [[ ! -e $approval ]] || fail 'the refused withdrawal wrote an approval'

  g60_c03_run --check --json
  assert_eq 0 "$G60_RC" "the withdrawal preview works: $G60_OUT"
  g60_c03_save_out "$G60_BASE/preview.json"
  assert_eq "$tip2" "$(cs_file_get "$G60_BASE/preview.json" commit)" 'the plan previews the second tip'
  [[ ! -e $approval && ! -L $approval ]] || fail 'the preview wrote an approval'
  plan=$(/usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
w = d["withdrawal"]
abort d.inspect unless w.is_a?(Hash) && w["removals"] == ["place:.config/gone.txt"] && w["plan_id"].is_a?(String)
puts w["plan_id"]
' "$G60_BASE/preview.json") || fail 'the withdrawal preview does not name the gone place'
  [[ $plan =~ ^[0-9a-f]{64}$ ]] || fail "the withdrawal plan id is not 64 hex: [$plan]"
  cp "$plist" "$G60_BASE/plist.before" || fail 'cannot save the service plist before approval'
  cp "$applied" "$G60_BASE/applied.before" || fail 'cannot save the applied jobs before approval'
  cp "$serve" "$G60_BASE/serve.before" || fail 'cannot save the routes before approval'

  cs_prod_setup --approve-withdrawal "$plan"
  assert_eq 0 "$CS_PROD_SETUP_RC" "ug-setup approves the withdrawal: $CS_PROD_SETUP_OUT $CS_PROD_SETUP_ERR"
  assert_contains "withdrawal approved: $plan" "$CS_PROD_SETUP_OUT" 'ug-setup prints the recorded plan'
  [[ -f $approval && ! -L $approval ]] || fail 'ug-setup did not write the withdrawal approval'
  assert_eq 600 "$(stat -f '%Lp' "$approval")" 'the withdrawal approval is owner only'
  assert_eq "$plan" "$(cs_file_get "$approval" plan_id)" 'the approval records the previewed plan'
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'approval alone changes no delivery'
  [[ -L $link/.config/gone.txt ]] || fail 'approval alone removed the gone link'
  cmp -s "$G60_BASE/plist.before" "$plist" || fail 'approval changed the service plist'
  cmp -s "$G60_BASE/applied.before" "$applied" || fail 'approval changed the applied jobs'
  cmp -s "$G60_BASE/serve.before" "$serve" || fail 'approval changed the serve routes'
  [[ -f $loaded ]] || fail 'approval unloaded the service job'

  g60_c03_run --json
  assert_eq 0 "$G60_RC" "the approved withdrawal delivers: $G60_OUT $(<"$G60_BASE/sync.err")"
  assert_eq "$tip2" "$(readlink "$CS_PROD/config/current")" 'the approved withdrawal switches current to the new tip'
  [[ ! -e $link/.config/gone.txt && ! -L $link/.config/gone.txt ]] || fail 'the withdrawn link remains in the agent home'
  [[ ! -e $CS_PROD/config/current/gone.txt ]] || fail 'the withdrawn file remains active'
  [[ -L $link/.config/keep.txt ]] || fail 'the unrelated keep link was removed'
  assert_eq keep "$(<"$link/.config/keep.txt")" 'the unrelated keep link still reads its content'
  [[ -f $CS_PROD/config/$tip1/gone.txt ]] || fail 'the old generation data was deleted'
  assert_eq gone "$(<"$CS_PROD/config/$tip1/gone.txt")" 'the old generation still holds the withdrawn content'
  [[ -f $CS_PROD/config/$tip1/keep.txt ]] || fail 'the old generation lost the keep content'
  [[ ! -e $approval ]] || fail 'the committed withdrawal did not consume the approval'
  [[ -f $plist && ! -L $plist ]] || fail 'the approved withdrawal removed the service plist'
  [[ -f $loaded ]] || fail 'the approved withdrawal unloaded the service job'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
r = Array(d["routes"])
j = d["jobs"].is_a?(Hash) ? d["jobs"]["one"] : nil
exit 1 unless d["commit"] == ARGV[1] && j.is_a?(Hash) && j["commit"] == ARGV[1] &&
              r.length == 1 && r[0]["path"] == "/one" && r[0]["upstream"] == "http://127.0.0.1:8123"
' "$applied" "$tip2" || fail 'the approved withdrawal lost the service job or route'
  g60_c03_assert_route "$serve" /one http://127.0.0.1:8123
  /usr/bin/ruby -e '
lines = File.readlines(ARGV[0])
exit 1 if lines.any? { |line| line.split.include?("off") }
' "$G60_STATE/tailscale.log" || fail 'the approved withdrawal removed the unrelated route'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
tools = Array(d["tools"])
t = tools.find { |x| x.is_a?(Hash) && x["name"] == "alpha" }
abort d.inspect unless d["commit"] == ARGV[1] && tools.length == 1 && t && t["version"] == "1.0"
' "$CS_PROD/wish/tools.json" "$tip2" || fail 'the wish does not keep tool alpha 1.0'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
exit 1 unless d["tools"].is_a?(Hash) && d["tools"]["alpha"] == "1.0"
' "$CS_PROD_OWNER/services/$tip2.json" || fail 'the services manifest does not keep tool alpha 1.0'
  [[ -f $CS_PROD/tools/alpha/1.0/bin/run ]] || fail 'the installed tool was deleted'
  assert_eq tool-one "$(<"$CS_PROD/tools/alpha/1.0/bin/run")" 'the installed tool content is intact'
  assert_eq 1.0 "$(readlink "$CS_PROD/tools/alpha/current")" 'the installed tool current link is intact'
}

t_60_15() {
  g60_c03_service_fixture
  local tip1 tip2
  local plist=$G60_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local loaded=$G60_STATE/loaded/user_$(id -u)_underground_svc_one
  local applied=$CS_PROD_OWNER/services.applied.json
  local link=$CS_PROD/agent-home
  local approval=$CS_PROD_OWNER/withdrawal-approval.json
  mkdir -p "$CS_WORK/bin" || fail 'cannot make the work bin folder'
  printf 'keep\n' >"$CS_WORK/keep.txt" || fail 'cannot write keep.txt'
  printf '#!/bin/sh\nexit 0\n' >"$CS_WORK/bin/run" || fail 'cannot write bin/run'
  chmod 755 "$CS_WORK/bin/run" || fail 'cannot make bin/run executable'
  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write places.yml'
places:
  - from: keep.txt
    to: .config/keep.txt
  - from: bin/run
    to: .config/bin/run
YAML
  cat >"$CS_WORK/services.yml" <<'YAML' || fail 'cannot write services.yml'
format: 1
services:
  - name: one
    run: ["store:bin/run"]
    as: owner
    when: always
YAML
  printf '{"format":1,"enabled":["one"]}\n' >"$CS_PROD_OWNER/services.state.json" ||
    fail 'cannot enable the service'
  chmod 600 "$CS_PROD_OWNER/services.state.json" || fail 'cannot close the service state file'
  cs_publish first
  tip1=$CS_TIP

  g60_c03_run --json
  assert_eq 0 "$G60_RC" "the initial service delivery works: $G60_OUT $(<"$G60_BASE/sync.err")"
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'the initial delivery points at the first commit'
  [[ -L $link/.config/keep.txt ]] || fail 'the initial delivery did not link keep.txt'
  assert_eq keep "$(<"$link/.config/keep.txt")" 'the keep link reads its content'
  [[ -f $plist && ! -L $plist ]] || fail 'the initial delivery did not write the service plist'
  [[ -f $loaded ]] || fail 'the initial delivery did not load the service job'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
j = d["jobs"].is_a?(Hash) ? d["jobs"]["one"] : nil
exit 1 unless d["commit"] == ARGV[1] && j.is_a?(Hash) && j["commit"] == ARGV[1]
' "$applied" "$tip1" || fail 'the initial delivery did not record the service job'

  local tree_before
  tree_before=$(tree_digest "$CS_PROD/config")
  cp "$plist" "$G60_BASE/plist.before" || fail 'cannot save the service plist'
  cp "$applied" "$G60_BASE/applied.before" || fail 'cannot save the applied jobs'

  rm "$CS_WORK/services.yml" || fail 'cannot remove services.yml from the work tree'
  cs_publish 'missing services'
  tip2=$CS_TIP

  g60_c03_run --json
  assert_eq 78 "$G60_RC" "a missing services.yml is refused: $G60_OUT $(<"$G60_BASE/sync.err")"
  g60_c03_save_out "$G60_BASE/missing.json"
  assert_eq places-invalid "$(cs_file_get "$G60_BASE/missing.json" id)" 'a missing services.yml names the places error'
  assert_eq 'missing services.yml' "$(cs_file_get "$G60_BASE/missing.json" text)" 'a missing services.yml names the missing file'
  assert_eq 'restore services.yml or approve withdrawal' "$(cs_file_get "$G60_BASE/missing.json" do)" 'a missing services.yml gives the next step'
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'a missing services.yml keeps the current delivery'
  assert_eq "$tree_before" "$(tree_digest "$CS_PROD/config")" 'a missing services.yml leaves the config store unchanged'
  [[ -L $link/.config/keep.txt ]] || fail 'a missing services.yml removed the existing link'
  assert_eq keep "$(<"$link/.config/keep.txt")" 'a missing services.yml keeps the link readable'
  [[ ! -e $CS_PROD/config/$tip2 ]] || fail 'a missing services.yml stored the refused commit'
  [[ ! -e $CS_PROD_OWNER/services/$tip2.json ]] || fail 'a missing services.yml wrote a services manifest for the refused commit'
  [[ ! -e $approval ]] || fail 'a missing services.yml wrote an approval'
  cmp -s "$G60_BASE/plist.before" "$plist" || fail 'a missing services.yml changed the service plist'
  cmp -s "$G60_BASE/applied.before" "$applied" || fail 'a missing services.yml changed the applied jobs'
  [[ -f $loaded ]] || fail 'a missing services.yml unloaded the service job'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
j = d["jobs"].is_a?(Hash) ? d["jobs"]["one"] : nil
exit 1 unless d["commit"] == ARGV[1] && j.is_a?(Hash) && j["commit"] == ARGV[1]
' "$applied" "$tip1" || fail 'a missing services.yml changed the recorded service job'
}

t_60_16() {
  cs_fixture
  printf 'a\n' >"$CS_WORK/a.txt" || fail 'cannot write a.txt'
  printf 'b\n' >"$CS_WORK/b.txt" || fail 'cannot write b.txt'
  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write places.yml'
places:
  - from: a.txt
    to: .config/a.txt
  - from: b.txt
    to: .config/b.txt
YAML
  cs_publish one
  local tip1=$CS_TIP
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the initial delivery works: $CS_PROD_OUT $(<"$CS_PROD_ERR")"
  local current=$CS_PROD/config/current
  local agent=$CS_PROD/agent-home
  assert_eq "$tip1" "$(readlink "$current")" 'the initial delivery points at tip1'
  [[ -L $agent/.config/a.txt && -L $agent/.config/b.txt ]] || fail 'the initial delivery did not create both links'
  assert_eq a "$(<"$agent/.config/a.txt")" 'the a link reads its content'
  assert_eq b "$(<"$agent/.config/b.txt")" 'the b link reads its content'
  local before
  before=$(tree_digest "$CS_PROD/config")

  printf 'changed\n' >"$CS_WORK/a.txt" || fail 'cannot change the first listed file'
  rm "$CS_WORK/b.txt" || fail 'cannot remove b.txt from the work tree'
  cs_publish two
  local tip2=$CS_TIP
  cs_prod_run --json
  assert_eq 78 "$CS_PROD_RC" "a missing listed file is refused: $CS_PROD_OUT $(<"$CS_PROD_ERR")"
  cs_save_prod_out
  assert_eq places-invalid "$(cs_file_get "$CS_PROD_JSON" id)" 'a missing listed file names the places error'
  assert_eq 'places.yml: from b.txt is missing in the commit' "$(cs_file_get "$CS_PROD_JSON" text)" 'a missing listed file names the missing commit file'
  assert_eq "$tip1" "$(readlink "$current")" 'a missing listed file keeps the previous active delivery'
  assert_eq "$before" "$(tree_digest "$CS_PROD/config")" 'a missing listed file leaves the config store unchanged'
  [[ -L $agent/.config/a.txt && -L $agent/.config/b.txt ]] || fail 'a missing listed file removed an existing link'
  assert_eq a "$(<"$agent/.config/a.txt")" 'a missing listed file leaves the a link readable'
  assert_eq b "$(<"$agent/.config/b.txt")" 'a missing listed file leaves the b link readable'
  [[ ! -e $CS_PROD/config/$tip2 ]] || fail 'a missing listed file stored the refused commit'
  [[ ! -e $CS_PROD_OWNER/places/$tip2.json ]] || fail 'a missing listed file wrote a manifest for the refused commit'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
facts = d["facts"].is_a?(Array) ? d["facts"] : []
f = facts.find { |x| x.is_a?(Hash) && x["name"] == "delivered commit" }
exit 1 unless d["state"] == "attention" && f && f["text"] == ARGV[1] && !Array(d["messages"]).empty?
' "$CS_PROD_STATUS/underground.json" "$tip1" || fail 'published status does not keep attention on the previous commit'
}

t_60_17() {
  g60_c03_service_fixture
  local tip1 tip2
  local plist1=$G60_OWNER_HOME/Library/LaunchAgents/underground.svc.one.plist
  local plist2=$G60_OWNER_HOME/Library/LaunchAgents/underground.svc.two.plist
  local loaded1=$G60_STATE/loaded/user_$(id -u)_underground_svc_one
  local loaded2=$G60_STATE/loaded/user_$(id -u)_underground_svc_two
  local applied=$CS_PROD_OWNER/services.applied.json
  local serve=$G60_STATE/tailscale_serve.json
  local tslog=$G60_STATE/tailscale.log
  local link=$CS_PROD/agent-home
  local approval=$CS_PROD_OWNER/withdrawal-approval.json
  mkdir -p "$CS_WORK/bin" || fail 'cannot make the work bin folder'
  printf 'keep\n' >"$CS_WORK/keep.txt" || fail 'cannot write keep.txt'
  printf '#!/bin/sh\nexit 0\n' >"$CS_WORK/bin/run" || fail 'cannot write bin/run'
  chmod 755 "$CS_WORK/bin/run" || fail 'cannot make bin/run executable'
  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write places.yml'
places:
  - from: keep.txt
    to: .config/keep.txt
  - from: bin/run
    to: .config/bin/run
YAML
  cat >"$CS_WORK/services.yml" <<'YAML' || fail 'cannot write services.yml'
format: 1
services:
  - name: one
    run: ["store:bin/run"]
    as: owner
    when: always
    route: /one
    upstream: 127.0.0.1:8123
  - name: two
    run: ["store:bin/run"]
    as: owner
    when: always
YAML
  printf '{"format":1,"enabled":["one","two"]}\n' >"$CS_PROD_OWNER/services.state.json" ||
    fail 'cannot enable the services'
  chmod 600 "$CS_PROD_OWNER/services.state.json" || fail 'cannot close the service state file'
  cs_publish first
  tip1=$CS_TIP

  g60_c03_run --json
  assert_eq 0 "$G60_RC" "the initial service delivery works: $G60_OUT $(<"$G60_BASE/sync.err")"
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'the initial delivery points at the first commit'
  [[ -L $link/.config/keep.txt ]] || fail 'the initial delivery did not link keep.txt'
  assert_eq keep "$(<"$link/.config/keep.txt")" 'the keep link reads its content'
  [[ -f $plist1 && ! -L $plist1 ]] || fail 'the initial delivery did not write the one plist'
  [[ -f $plist2 && ! -L $plist2 ]] || fail 'the initial delivery did not write the two plist'
  [[ -f $loaded1 && -f $loaded2 ]] || fail 'the initial delivery did not load both service jobs'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
jobs = d["jobs"].is_a?(Hash) ? d["jobs"] : {}
r = Array(d["routes"])
exit 1 unless d["commit"] == ARGV[1] && jobs.key?("one") && jobs.key?("two") &&
              jobs["one"]["commit"] == ARGV[1] && jobs["two"]["commit"] == ARGV[1] &&
              r.length == 1 && r[0]["path"] == "/one" && r[0]["upstream"] == "http://127.0.0.1:8123"
' "$applied" "$tip1" || fail 'the initial delivery did not record both jobs and the route'
  g60_c03_assert_route "$serve" /one http://127.0.0.1:8123

  local tree_before
  tree_before=$(tree_digest "$CS_PROD/config")
  cp "$plist1" "$G60_BASE/one.plist.before" || fail 'cannot save the one plist'
  cp "$plist2" "$G60_BASE/two.plist.before" || fail 'cannot save the two plist'
  cp "$applied" "$G60_BASE/applied.before" || fail 'cannot save the applied jobs'
  cp "$serve" "$G60_BASE/serve.before" || fail 'cannot save the routes'
  cp "$tslog" "$G60_BASE/tailscale.before" || fail 'cannot save the tailscale log'

  cat >"$CS_WORK/services.yml" <<'YAML' || fail 'cannot write the second services.yml'
format: 1
services:
  - name: two
    run: ["store:bin/run"]
    as: owner
    when: always
YAML
  cs_publish 'remove one'
  tip2=$CS_TIP

  g60_c03_run --json
  assert_eq 78 "$G60_RC" "an unapproved service withdrawal is refused: $G60_OUT $(<"$G60_BASE/sync.err")"
  g60_c03_save_out "$G60_BASE/unapproved.json"
  assert_eq withdrawal "$(cs_file_get "$G60_BASE/unapproved.json" id)" 'the unapproved service withdrawal error is named'
  assert_eq 'withdrawal not approved' "$(cs_file_get "$G60_BASE/unapproved.json" text)" 'the unapproved service withdrawal names the missing approval'
  assert_eq 'record explicit owner withdrawal' "$(cs_file_get "$G60_BASE/unapproved.json" do)" 'the unapproved service withdrawal gives the next step'
  assert_eq "$tip1" "$(readlink "$CS_PROD/config/current")" 'the unapproved service withdrawal keeps the current delivery'
  assert_eq "$tree_before" "$(tree_digest "$CS_PROD/config")" 'the unapproved service withdrawal leaves the config store unchanged'
  [[ -L $link/.config/keep.txt ]] || fail 'the unapproved service withdrawal removed the existing link'
  assert_eq keep "$(<"$link/.config/keep.txt")" 'the unapproved service withdrawal keeps the link readable'
  [[ ! -e $approval ]] || fail 'the unapproved service withdrawal wrote an approval'
  [[ ! -e $CS_PROD/config/$tip2 ]] || fail 'the unapproved service withdrawal stored the refused commit'
  [[ ! -e $CS_PROD_OWNER/services/$tip2.json ]] || fail 'the unapproved service withdrawal wrote a manifest for the refused commit'
  cmp -s "$G60_BASE/one.plist.before" "$plist1" || fail 'the unapproved service withdrawal changed the one plist'
  cmp -s "$G60_BASE/two.plist.before" "$plist2" || fail 'the unapproved service withdrawal changed the two plist'
  [[ -f $loaded1 && -f $loaded2 ]] || fail 'the unapproved service withdrawal unloaded a service job'
  cmp -s "$G60_BASE/applied.before" "$applied" || fail 'the unapproved service withdrawal changed the applied jobs'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
jobs = d["jobs"].is_a?(Hash) ? d["jobs"] : {}
r = Array(d["routes"])
exit 1 unless d["commit"] == ARGV[1] && jobs.key?("one") && jobs.key?("two") &&
              jobs["one"]["commit"] == ARGV[1] && jobs["two"]["commit"] == ARGV[1] &&
              r.length == 1 && r[0]["path"] == "/one" && r[0]["upstream"] == "http://127.0.0.1:8123"
' "$applied" "$tip1" || fail 'the unapproved service withdrawal changed the recorded jobs or route'
  cmp -s "$G60_BASE/serve.before" "$serve" || fail 'the unapproved service withdrawal changed the serve routes'
  g60_c03_assert_route "$serve" /one http://127.0.0.1:8123
  cmp -s "$G60_BASE/tailscale.before" "$tslog" || fail 'the unapproved service withdrawal called tailscale'
  /usr/bin/ruby -e '
lines = File.readlines(ARGV[0])
exit 1 if lines.any? { |line| line.split.include?("off") }
' "$tslog" || fail 'the unapproved service withdrawal called tailscale off'
}

t_60_18() {
  cs_fixture
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  mkdir -p "$CS_PROD/wish" || fail 'cannot make the wish folder'
  chmod 755 "$CS_PROD/wish" || fail 'cannot open the wish folder'

  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write the bare tool places.yml'
places:
  - from: item.txt
    to: .local/bin/run
    requires_tool: absent
YAML
  printf 'bare\n' >"$CS_WORK/item.txt" || fail 'cannot write item.txt'
  cs_publish 'bare requires tool'
  local bad=$CS_TIP
  cs_prod_run --json
  assert_eq 78 "$CS_PROD_RC" "bare requires_tool without tools.yml is refused: $CS_PROD_OUT $(<"$CS_PROD_ERR")"
  cs_save_prod_out
  assert_eq places-invalid "$(cs_file_get "$CS_PROD_JSON" id)" 'bare requires_tool names the places error'
  assert_eq 'places.yml item 1: requires_tool without a version needs a tools.yml entry' "$(cs_file_get "$CS_PROD_JSON" text)" 'bare requires_tool gives the exact missing-entry wording'
  [[ ! -e $CS_PROD/config/current && ! -L $CS_PROD/config/current ]] || fail 'bare requires_tool wrote a current link'
  [[ ! -e $CS_PROD/config/$bad ]] || fail 'bare requires_tool stored a commit folder'

  g60_c03_install_tool
  rm "$CS_WORK/item.txt" || fail 'cannot remove item.txt from the work tree'
  cat >"$CS_WORK/places.yml" <<'YAML' || fail 'cannot write the tool places.yml'
places:
  - from: tool:alpha/bin/run
    to: .local/bin/run
YAML
  cat >"$CS_WORK/tools.yml" <<'YAML' || fail 'cannot write tools.yml'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha
    sha256: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
YAML
  cs_publish 'tool place'
  local tip1=$CS_TIP
  local current=$CS_PROD/config/current
  local link=$CS_PROD/agent-home/.local/bin/run
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the tool place delivers: $CS_PROD_OUT $(<"$CS_PROD_ERR")"
  assert_eq "$tip1" "$(readlink "$current")" 'the tool place current points at the first tip'
  [[ -L $link ]] || fail 'the tool place did not create the link'
  assert_eq "$CS_PROD/config/current/tool/alpha/bin/run" "$(readlink "$link")" 'the tool link points at the tool path in current'
  assert_eq tool-one "$(<"$link")" 'the tool link reads tool-one'
  [[ -f $CS_PROD/config/$tip1/tool/alpha/bin/run ]] || fail 'the tool place did not store the tool file'
  assert_eq tool-one "$(<"$CS_PROD/config/$tip1/tool/alpha/bin/run")" 'the stored tool file holds tool-one'

  cat >"$CS_WORK/tools.yml" <<'YAML' || fail 'cannot write the bumped tools.yml'
format: 1
tools:
  - name: alpha
    version: "2.0"
    url: https://example.invalid/alpha
    sha256: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
YAML
  cs_publish 'tool version bump'
  local tip2=$CS_TIP
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "a held tool change delivers a generation: $CS_PROD_OUT $(<"$CS_PROD_ERR")"
  cs_save_prod_out
  assert_eq '[".local/bin/run"]' "$(cs_file_get "$CS_PROD_JSON" held)" 'the changed tool pin holds the existing link'
  current=$(readlink "$CS_PROD/config/current")
  [[ $current =~ ^[0-9a-f]{64}$ ]] || fail "the held tool delivery is not a 64-hex generation: [$current]"
  [[ -d $CS_PROD/config/$current ]] || fail 'the held generation folder is missing'
  assert_eq "$CS_PROD/config/current/tool/alpha/bin/run" "$(readlink "$link")" 'the held delivery kept the link target'
  assert_eq tool-one "$(<"$link")" 'the held delivery kept tool-one readable'
  [[ -f $CS_PROD/config/$tip1/tool/alpha/bin/run ]] || fail 'the held delivery deleted the previous tool file'
  assert_eq tool-one "$(<"$CS_PROD/config/$tip1/tool/alpha/bin/run")" 'the previous tool file still holds tool-one'
  assert_eq "$tip2" "$(cs_file_get "$CS_PROD_OWNER/places/$current.json" real_commit)" 'the held manifest records the bumped source commit'
}

g60_c04a_no_write() {
  /usr/bin/ruby -e '
    ARGV.each do |path|
      begin
        File.open(path, File::WRONLY) { abort "opened for write: #{path}" }
      rescue Errno::EPERM, Errno::EACCES
      end
    end
  ' "$@" || fail 'placed bytes must deny opening for write'
}

g60_c04a_absent() {
  /usr/bin/ruby -rfind -e '
    marker = ARGV.shift
    ARGV.each do |root|
      next unless File.exist?(root)
      Find.find(root, ignore_error: false) do |path|
        next unless File.lstat(path).file?
        abort "marker in #{path}" if File.binread(path).include?(marker)
      end
    end
  ' "$@" || fail 'private marker escaped'
}

g60_c04a_release() {
  local dir=$1/tools/gh/$2/bin
  mkdir -p "$dir" || fail 'make gh release'
  printf 'gh %s\n' "$2" >"$dir/gh"
  chmod 755 "$1/tools" "$1/tools/gh" "$1/tools/gh/$2" "$dir" "$dir/gh" || fail 'protect gh release'
  ln -s "$2" "$1/tools/gh/current" || fail 'select gh release'
}

g60_c04a_listed() {
  cs_fixture
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  local store=$CS_PROD/config home=$CS_PROD/agent-home keys=$CS_PROD/host-keys
  local marker=C04-private-recovery-19 path n=0
  local files=("$home/.config/other" "$store/other" "$store/keys/unlisted" "$keys/unlisted" "$CS_WORK/other")
  mkdir -p "$home/.config" "$store/keys" "$CS_PROD/wish" "$keys" || fail 'make delivery folders'
  chmod 700 "$keys"
  # The fixture account is not installed. Grant the real ACL to the test user.
  /usr/bin/ruby -i -pe 'gsub(%q{user:#{@agent} allow read}, %q{user:#{@owner} allow read})' "$CS_PROD/lib/places.rb" || fail 'map the fixture ACL recipient'
  printf 'listed key bytes\n' >"$keys/engine"
  chmod 600 "$keys/engine"
  printf 'key_dir: %s\nsecret_grants:\n  engine: {audience: agent, access: readable}\n' "$keys" >>"$CS_PROD_CONFIG"
  for path in "${files[@]}"; do
    n=$((n+1))
    printf 'unlisted %s\n' "$n" >"$path" && chmod 600 "$path" || fail 'protect unlisted file'
  done
  cs_work_file settings.yml $'native: yes\n# keep\n'
  cs_work_file snippets/item $'folder bytes\n'
  cs_work_file owner/backup "$marker"
  g60_c04a_release "$CS_PROD" 2.0
  ct_tools_yml "$CS_WORK/tools.yml" 2.0
  cat >"$CS_WORK/places.yml" <<'YAML'
owner_only: [owner]
state: [.local/state/ug-data/gh/sessions]
cache: [.cache/ug-data/gh/models]
writes:
  - {tool: gh, kind: state, path: .local/state/ug-data/gh/sessions/db}
  - {tool: gh, kind: cache, path: .cache/ug-data/gh/models/blob}
places:
  - {from: settings.yml, to: .config/settings.yml}
  - {from: snippets, to: .config/snippets}
  - {from: 'tool:gh/bin/gh', to: .local/bin/gh}
  - {from: 'key:engine', to: .config/engine}
YAML
  cs_publish listed
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "listed delivery: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq "$CS_TIP" "$(readlink "$store/current")" 'listed commit is active'
  /usr/bin/ruby -rjson - "$CS_PROD_JSON" "$CS_PROD_OWNER/places/$CS_TIP.json" "$home" "$store" <<'RUBY' || fail 'listed paths, keys or links differ'
result, manifest, home, store = ARGV
links = {'.config/settings.yml'=>'current/settings.yml', '.config/snippets'=>'current/snippets',
         '.local/bin/gh'=>'current/tool/gh/bin/gh', '.config/engine'=>'keys/engine'}
links.transform_values! { |name| File.join(store, name) }
doc = JSON.parse(File.read(manifest))
abort unless JSON.parse(File.read(result)).fetch('placed') == links.keys.sort
abort unless doc.fetch('keys') == ['engine'] && doc.fetch('links') == links
links.each { |name, target| abort unless File.readlink(File.join(home, name)) == target }
RUBY
  cmp "$CS_WORK/settings.yml" "$home/.config/settings.yml" && cmp "$CS_WORK/snippets/item" "$home/.config/snippets/item" &&
    cmp "$CS_PROD/tools/gh/current/bin/gh" "$home/.local/bin/gh" && cmp "$keys/engine" "$home/.config/engine" || fail 'listed bytes differ through home'
  assert_eq 600 "$(cl_mode "$store/keys/engine")" 'only the owner and the read grant can read the key'
  n=0
  for path in "${files[@]}"; do
    n=$((n+1))
    [[ -f $path && ! -L $path ]] && cmp "$path" <(printf 'unlisted %s\n' "$n") || fail "unlisted file $n changed"
    assert_eq 600 "$(cl_mode "$path")" "unlisted mode $n"
  done
  [[ ! -e $store/current/other && ! -e $home/other && ! -L $home/other ]] || fail 'an unlisted file was delivered'
}

t_60_19() {
  # C04.01 listed_readonly_both_paths_owner_only_closed_unlisted_untouched
  g60_c04a_listed
  local current=$CS_PROD/config/current home=$CS_PROD/agent-home marker=C04-private-recovery-19
  assert_eq 444 "$(cl_mode "$current/settings.yml")" 'placed plain file'
  assert_eq 755 "$(cl_mode "$current/snippets")" 'placed folder'
  assert_eq 444 "$(cl_mode "$current/snippets/item")" 'placed folder child'
  assert_eq 555 "$(cl_mode "$current/tool/gh/bin/gh")" 'placed program'
  g60_c04a_no_write "$current/settings.yml" "$home/.config/settings.yml" "$current/snippets/item" "$home/.config/snippets/item" "$current/tool/gh/bin/gh" "$home/.local/bin/gh"
  [[ ! -e $home/.local/state && ! -e $home/.cache && ! -e $current/.local/state && ! -e $current/.cache ]] || fail 'delivery created writable data'
  cmp "$CS_WORK/owner/backup" "$CS_PROD_OWNER/commits/$CS_TIP/owner/backup" || fail 'owner copy missing'
  [[ ! -e $current/owner && ! -L $home/owner && -s $CS_PROD_OWNER/log.jsonl && -s $CS_PROD_STATUS/underground.json ]] || fail 'owner boundary or delivery reports missing'
  g60_c04a_absent "$marker" "$CS_PROD/config" "$home" "$CS_PROD_JSON" "$CS_PROD_ERR" "$CS_PROD_OWNER/log.jsonl" "$CS_PROD_STATUS/underground.json"
}

g60_c04a_publish_pair() {
  ct_tools_yml "$CT_REPO/tools.yml" "$2"
  printf 'settings %s\n' "$1" >"$CT_REPO/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh@%s\n  - from: tool:gh/bin/gh\n    to: .local/bin/gh\n' "$2" >"$CT_REPO/places.yml"
  ct_publish "$1"
}

g60_c04a_hold_pair() {
  ct_sync_fixture
  g60_c04a_release "$CT_ROOT" 2.0
  g60_c04a_publish_pair A 2.0
  ct_sync_run --json
  assert_eq 0 "$CT_RC" "deliver pair A: $CT_OUT"
  local current=$CT_ROOT/config/current
  assert_eq "$(git -C "$CT_REPO" rev-parse HEAD)" "$(readlink "$current")" 'A was not held'
  assert_eq 'settings A' "$(<"$current/settings.yml")" 'initial settings'
  assert_eq 'gh 2.0' "$(<"$current/tool/gh/bin/gh")" 'initial tool'
  g60_c04a_publish_pair B 3.0
  G60_C04A_B=$(git -C "$CT_REPO" rev-parse HEAD)
  ct_sync_run --json
  assert_eq 0 "$CT_RC" "hold B while gh 2.0 is installed: $CT_OUT"
  G60_C04A_HELD=$(readlink "$current")
  [[ $G60_C04A_HELD =~ ^[0-9a-f]{64}$ && ! -e $CT_ROOT/config/$G60_C04A_B ]] || fail 'B published before the matching release'
  /usr/bin/ruby -rjson -e '
    doc = JSON.parse(ARGV[0])
    abort unless doc.fetch("held") == %w[.config/settings.yml .local/bin/gh] && doc.fetch("placed").empty?
    abort unless JSON.parse(File.read(ARGV[1])).fetch("real_commit") == ARGV[2]
  ' "$CT_OUT" "$CT_ROOT/owner/places/$G60_C04A_HELD.json" "$G60_C04A_B" || fail 'B did not hold both entries'
}

g60_c04a_switch_pair() {
  # The reader owns both descriptors while it runs the production sync as a child.
  /usr/bin/ruby - "$CT_ROOT" "$CT_CONFIG" "$G60_C04A_HELD" "$G60_C04A_B" <<'RUBY' || fail 'reader saw a missing or mixed pair'
root, config, held, target = ARGV
store = File.join(root, 'config')
current = File.join(store, 'current')
paths = %w[settings.yml tool/gh/bin/gh].map { |rel| File.join(current, rel) }
old = paths.map { |path| File.open(path, 'rb') }
a = ["settings A\n", "gh 2.0\n"]
abort unless old.map(&:read) == a
File.write(File.join(File.dirname(config), 'reader-ready'), held)
tool = File.join(root, 'tools/gh')
Dir.mkdir(File.join(tool, '3.0'), 0755)
Dir.mkdir(File.join(tool, '3.0/bin'), 0755)
program = File.join(tool, '3.0/bin/gh')
File.write(program, "gh 3.0\n")
File.chmod(0755, program)
File.symlink('3.0', File.join(tool, 'next'))
File.rename(File.join(tool, 'next'), File.join(tool, 'current'))
abort unless File.readlink(current) == held && paths.map { |p| File.binread(p) } == a
abort unless system(File.join(root, 'bin/ug-sync'), '--config', config, out: File::NULL)
abort unless File.readlink(current) == target && File.directory?(File.join(store, held))
abort unless paths.map { |p| File.binread(p) } == ["settings B\n", "gh 3.0\n"]
old.each(&:rewind)
abort unless old.map(&:read) == a
old.each(&:close)
RUBY
  assert_eq "$G60_C04A_HELD" "$(<"$CT_DIR/reader-ready")" 'reader opened the held pair'
  assert_eq "$G60_C04A_B" "$(readlink "$CT_ROOT/config/current")" 'verified B is active'
}

t_60_20() {
  # C04.02 verified_pair_switched_together_reader_consistent
  g60_c04a_hold_pair
  g60_c04a_switch_pair
  touch -t 202001010000 "$CT_ROOT/config/$G60_C04A_HELD" || fail 'age released generation'
  ct_sync_run
  assert_eq 0 "$CT_RC" "prune after reader exit: $CT_OUT"
  [[ ! -e $CT_ROOT/config/$G60_C04A_HELD && ! -e $CT_ROOT/owner/places/$G60_C04A_HELD.json ]] || fail 'released generation was not pruned'
  assert_eq "$G60_C04A_B" "$(readlink "$CT_ROOT/config/current")" 'pruning kept B'
}

t_60_21() {
  # C04.04 native_check_on_isolated_staged_copy
  # The sandbox denies the owner's home, including CI's default temporary folder.
  TMPDIR=/private/tmp ct_sync_fixture
  g60_c04a_release "$CT_ROOT" 2.0
  ct_tools_yml "$CT_REPO/tools.yml" 2.0
  local validator=$CT_ROOT/tools/gh/2.0/bin/gh-check driver=$UG_REPO_ROOT/tests/proof-drivers/validator-staging-identity.bash rc=0 out
  printf 'validators:\n  gh-check: {tool: gh, program: bin/gh-check, args: [--check], seconds: 5}\n' >>"$CT_CONFIG"
  printf 'places:\n  - {from: settings.yml, to: .config/settings.yml, requires_tool: gh, validator: gh-check}\n' >"$CT_REPO/places.yml"
  printf 'ok: true\n# keep this comment\n' >"$CT_REPO/settings.yml"
  cat >"$validator" <<'RUBY'
#!/usr/bin/ruby
require 'socket'
root = File.expand_path('../../../..', __dir__)
base = File.dirname(root)
expected = ['/usr/bin:/bin', '/var/empty', '/var/empty', 'C', 'C']
exit 10 unless ENV.values_at('PATH', 'HOME', 'TMPDIR', 'LANG', 'LC_ALL') == expected
flag, staged = ARGV
exit 11 unless ARGV.length == 2 && flag == '--check'
exit 12 unless File.realpath(staged) == staged && File.dirname(File.dirname(staged)) == File.join(root, 'config')
exit 13 unless File.basename(File.dirname(staged)).start_with?('.places-') && File.basename(staged) == 'settings.yml'
exit 14 unless File.binread(staged) == "ok: true\n# keep this comment\n"
port = Integer(File.read(File.join(base, 'port')))
connected = wrote = false
begin
  TCPSocket.open('127.0.0.1', port) { connected = true }
rescue Errno::EACCES, Errno::EPERM
end
begin
  File.write(File.join(base, 'validator-wrote'), 'escaped')
  wrote = true
rescue Errno::EACCES, Errno::EPERM
end
exit 15 if connected || wrote
RUBY
  chmod 755 "$validator"
  ct_publish native
  /usr/bin/ruby -rsocket - "$CT_DIR" "$CT_SYNC" "$CT_CONFIG" <<'RUBY' || fail 'native validator isolation failed'
base, sync, config = ARGV
TCPServer.open('127.0.0.1', 0) do |server|
  File.write(File.join(base, 'port'), server.addr[1])
  ok = system(sync, '--config', config, out: File::NULL)
  abort 'validator connected' if IO.select([server], nil, nil, 0)
  abort 'validator wrote outside' if File.exist?(File.join(base, 'validator-wrote'))
  abort 'validator rejected the staged copy' unless ok
end
RUBY
  cmp "$CT_REPO/settings.yml" "$CT_ROOT/config/current/settings.yml" || fail 'native bytes or comments changed'
  local good
  good=$(readlink "$CT_ROOT/config/current")
  printf 'ok: false\n' >"$CT_REPO/settings.yml"
  ct_publish rejected
  ct_sync_run
  assert_eq 78 "$CT_RC" "native checker must run: $CT_OUT"
  assert_contains 'validation failed' "$CT_OUT" 'invalid native bytes refused'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'invalid input kept the accepted settings'
  [[ -x $driver ]] && bash -n "$driver" || fail 'missing or invalid staging identity proof driver'
  out=$("$driver" --case C04.04 2>&1) || rc=$?
  case $rc in
    0) assert_contains 'PASS C04.04' "$out" 'staging identity proof' ;;
    77) printf 'skip t_60_21: %s\n' "$out" >&2 ;;
    *) fail "staging identity driver returned $rc: $out" ;;
  esac
}

t_60_22() {
  # C04.05 unlisted_files_unchanged
  g60_c04a_listed
  g60_c04a_absent 'unlisted ' "$CS_PROD/config/$CS_TIP" "$CS_PROD_OWNER/places/$CS_TIP.json"
  [[ ! -e $CS_PROD/agent-home/.config/unlisted && ! -L $CS_PROD/agent-home/.config/unlisted ]] || fail 'unlisted key linked'
}

g60_c04a_previous() {
  ct_sync_fixture
  g60_c04a_release "$CT_ROOT" 2.0
  ct_tools_yml "$CT_REPO/tools.yml" 2.0
  printf 'settings A\n' >"$CT_REPO/settings.yml"
  printf 'places: [{from: settings.yml, to: .config/settings.yml}]\n' >"$CT_REPO/places.yml"
  ct_publish A
  ct_sync_run
  assert_eq 0 "$CT_RC" "deliver A: $CT_OUT"
  G60_C04A_A=$(git -C "$CT_REPO" rev-parse HEAD)
  cp "$CT_ROOT/owner/places/$G60_C04A_A.json" "$CT_DIR/A.json" && cp "$CT_ROOT/wish/tools.json" "$CT_DIR/A-wish.json" || fail 'save active manifest and wish'
}

g60_c04a_retained() {
  local rejected
  rejected=$(git -C "$CT_REPO" rev-parse HEAD)
  assert_eq "$G60_C04A_A" "$(readlink "$CT_ROOT/config/current")" 'refusal retained A'
  assert_eq 'settings A' "$(<"$CT_ROOT/config/current/settings.yml")" 'refusal kept A bytes'
  cmp "$CT_DIR/A.json" "$CT_ROOT/owner/places/$G60_C04A_A.json" && cmp "$CT_DIR/A-wish.json" "$CT_ROOT/wish/tools.json" || fail 'refusal changed manifest or wish'
  [[ ! -e $CT_ROOT/config/$rejected && ! -e $CT_ROOT/owner/places/$rejected.json && ! -e $CT_ROOT/owner/commits/$rejected ]] || fail 'refused commit was published'
}

t_60_23() {
  # C04.06 required_inputs_complete_previous_active
  g60_c04a_previous
  local from where
  for from in missing.yml tool:gh/bin/missing; do
    case $from in tool:*) where=tool ;; *) where=commit ;; esac
    printf 'places:\n  - from: %s\n    to: .config/settings.yml\n' "$from" >"$CT_REPO/places.yml"
    ct_publish "missing-$where"
    ct_sync_run --json
    assert_eq 78 "$CT_RC" "missing $where input: $CT_OUT"
    assert_contains "is missing in the $where" "$CT_OUT" 'correct missing input named'
    g60_c04a_retained
  done
}

t_60_24() {
  # C04.09 unsafe_link_refused_previous_active
  g60_c04a_previous
  ln -s settings.yml "$CT_REPO/link" || fail 'make Git link'
  printf 'places: [{from: link, to: .config/settings.yml}]\n' >"$CT_REPO/places.yml"
  ct_publish link
  ct_sync_run --json
  assert_eq 77 "$CT_RC" "Git link: $CT_OUT"
  assert_contains 'link' "$CT_OUT" 'Git snapshot refuses the link'
  g60_c04a_retained
  # Git rejects links before delivery and cannot represent a FIFO or a hard link.
  cp_fixture
  cp_tools
  printf 'settings A\n' >"$CP_SRC/settings.yml"
  printf 'places: [{from: settings.yml, to: .config/settings.yml}]\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  cp "$CP_DATA/places/$CP_COMMIT.json" "$CP_T/A.json" && cp "$CP_SRC/tools.yml" "$CP_SRC2/tools.yml" || fail 'save manifest and tools'
  mkdir "$CP_SRC2/tree" "$CP_SRC2/special" && printf 'B\n' >"$CP_SRC2/real" && ln -s real "$CP_SRC2/link" && ln "$CP_SRC2/real" "$CP_SRC2/hard" &&
    mkfifo "$CP_SRC2/pipe" "$CP_SRC2/special/pipe" && ln -s ../real "$CP_SRC2/tree/link" || fail 'make unsafe inputs'
  local from message
  for from in link hard pipe tree special; do
    case $from in
      link|tree) message='holds a link' ;;
      hard) message='hard-linked' ;;
      pipe) message='not a plain file or folder' ;;
      special) message='holds a special file' ;;
    esac
    printf 'places: [{from: %s, to: .config/settings.yml}]\n' "$from" >"$CP_SRC2/places.yml"
    cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
    cp_err 77 "refuse unsafe $from"
    assert_contains "$message" "$(cp_err_field message)" "reason for $from"
    assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'unsafe input kept A'
    cmp "$CP_SRC/settings.yml" "$CP_STORE/current/settings.yml" && cmp "$CP_T/A.json" "$CP_DATA/places/$CP_COMMIT.json" || fail 'unsafe input changed A'
    [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json ]] || fail 'unsafe B was published'
  done
}

t_60_25() {
  # C04.11 substitution_refused_store_unchanged
  cl_fixture
  local mode req
  mkdir "$CL_STORE/active" && ln -s active "$CL_STORE/current" && printf 'protected\n' >"$CL_STORE/active/x" || fail 'make placed file'
  chmod 444 "$CL_STORE/active/x"
  chmod 555 "$CL_STORE"
  ln -s "$CL_STORE/current/x" "$CL_HOME/.old" || fail 'make previous home link'
  req=$(cl_req "$(cl_map .old "$CL_STORE/current/x")" "$(cl_map .new "$CL_STORE/current/x")")
  # 0557 tests the mode check independently of the owner's write access.
  for mode in 0777 0557; do
    chmod "$mode" "$CL_STORE_ROOT" || fail 'open the store parent to others'
    cl_run_input "$req" unlocked
    cl_refuse_recv 77 unsafe_store "substitutable parent $mode"
    assert_eq active "$(readlink "$CL_STORE/current")" 'unchanged store link'
    assert_eq "$CL_STORE/current/x" "$(readlink "$CL_HOME/.old")" 'unchanged home link'
    assert_eq 444 "$(cl_mode "$CL_STORE/active/x")" 'unchanged placed mode'
    cmp "$CL_STORE/active/x" <(printf 'protected\n') || fail 'placed bytes changed'
    [[ ! -e $CL_HOME/.new && ! -L $CL_HOME/.new ]] || fail 'created a link under an unsafe parent'
  done
  chmod 755 "$CL_STORE_ROOT" "$CL_STORE"
  cs_fixture
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cp -p "$CS_PROD_CONFIG" "$CS_BASE/before" || fail 'save host file'
  chmod 0777 "$CS_PROD" || fail 'open account folder'
  cs_prod_run --json
  assert_eq 77 "$CS_PROD_RC" "unsafe sync parent: $CS_PROD_OUT"
  assert_eq unsafe "$(cl_jget id <<<"$CS_PROD_OUT")" 'unsafe sync id'
  assert_eq 'unsafe sync folder' "$(cl_jget text <<<"$CS_PROD_OUT")" 'unsafe mode, not a missing or non-folder path'
  cmp "$CS_BASE/before" "$CS_PROD_CONFIG" || fail 'refusal changed host settings'
  assert_eq "$(cl_mode "$CS_BASE/before")" "$(cl_mode "$CS_PROD_CONFIG")" 'unchanged host mode'
}

t_60_26() {
  # C04.17 read_only_home_and_source
  cp_fixture
  printf 'plain\n' >"$CP_SRC/a.txt"
  printf '#!/bin/sh\nexit 0\n' >"$CP_SRC/run"
  chmod 755 "$CP_SRC/run"
  printf 'places: [{from: a.txt, to: .config/a.txt}, {from: run, to: .config/run}]\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local home=$CP_T/home/.config current=$CP_STORE/current file root=${UG_PROOF_ROOT:-/Library/Underground} out
  mkdir -p "$home" || fail 'make agent home'
  for file in a.txt run; do
    ln -s "$current/$file" "$home/$file" && cmp "$CP_SRC/$file" "$home/$file" || fail 'read through managed home link'
    g60_c04a_no_write "$home/$file" "$current/$file"
    c04_guard_expect "$current/$file" ok || fail 'guard refused a read-only file'
  done
  chmod 644 "$current/a.txt" || fail 'make the managed file writable'
  c04_guard_expect "$current/a.txt" 'is writable' || fail 'writable target not refused'
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rguard - "$CP_ROOT" "$CP_ME" "$CP_T" "$home/a.txt" <<'RUBY' || fail 'guard did not distinguish a home alias from its writable target'
root, owner, home, link = ARGV
root = File.realpath(root)
guard = UG::Guard.new({'account'=>{'name'=>'agent','owner'=>owner,'folder'=>root}},
  users: {'owner'=>{uid: Process.uid, home: home}, 'agent'=>nil, 'live'=>nil})
[[link, 78, 'outside the protected folder'], [File.realpath(link), 77, 'is writable']].each do |path, code, text|
  begin
    guard.check_path!(path)
    abort 'guard accepted the path'
  rescue UG::Error => e
    abort e.message unless e.code == code && e.message.include?(text)
  end
end
RUBY
  if [[ ! -d $root/config/current ]]; then
    printf 'skip t_60_26: installed proof store absent; external proof trigger: as the installed agent run tests/proof-drivers/c04-account.sh /Library/Underground\n' >&2
    return 0
  fi
  out=$(bash "$UG_REPO_ROOT/tests/proof-drivers/c04-account.sh" "$root" 2>&1) || fail "installed account proof: $out"
  assert_contains 'ok c04-account unchanged' "$out" 'installed account cannot write'
}

t_60_27() {
  # C04.18 managed_settings_not_in_writable_state
  cp_fixture
  cp_tools
  cp_writable_home
  local data=.local/state/ug-data/alpha/sessions code
  printf '{}\n' >"$CP_SRC/settings.json"
  printf 'places: [{from: settings.json, to: .config/settings.json}]\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  cp "$CP_DATA/places/$CP_COMMIT.json" "$CP_T/A.json" || fail 'save manifest'
  printf 'places: [{from: settings.json, to: %s/settings.json}]\n' "$data" >"$CP_SRC/places.yml"
  for code in 77 78; do
    if [[ $code == 78 ]]; then printf 'state: [%s]\n' "$data" >>"$CP_SRC/places.yml"; fi
    cp_run 0 '' "$CP_SRC" "$CP_COMMIT2"
    cp_err "$code" 'managed setting in writable state'
    if [[ $code == 77 ]]; then
      assert_contains 'managed setting' "$(cp_err_field message)" 'names the managed setting'
      assert_contains 'writable state' "$(cp_err_field message)" 'names the unsafe location'
    else
      assert_contains 'writable and protected paths must be separate' "$(cp_err_field message)" 'explicit overlap remains a settings error'
    fi
    assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'kept the protected generation'
    cmp "$CP_T/A.json" "$CP_DATA/places/$CP_COMMIT.json" && cmp "$CP_SRC/settings.json" "$CP_STORE/current/settings.json" || fail 'protected delivery changed'
    [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json && ! -e $CP_HOME/$data/settings.json ]] || fail 'state target was materialized'
  done
}

t_60_28() {
  # C04.21 settings_b_held_pair_a_preserved
  g60_c04a_hold_pair
  local held=$CT_ROOT/config/$G60_C04A_HELD
  g60_c04a_absent 'settings B' "$held"
  g60_c04a_absent 'gh 3.0' "$held"
  /usr/bin/ruby -rjson -e '
    wish = JSON.parse(File.read(ARGV[0]))
    abort unless wish.fetch("commit") == ARGV[1] && wish.fetch("tools").first.values_at("name", "version") == ["gh", "3.0"]
    links = JSON.parse(File.read(ARGV[2])).fetch("links")
    abort unless links == {".config/settings.yml"=>ARGV[3]+"/settings.yml", ".local/bin/gh"=>ARGV[3]+"/tool/gh/bin/gh"}
  ' "$CT_ROOT/wish/tools.json" "$G60_C04A_B" "$CT_ROOT/owner/places/$G60_C04A_HELD.json" "$CT_ROOT/config/current" || fail 'held A lost its links or did not request B'
  g60_c04a_switch_pair
}

t_60_29() {
  # C04.27 owner_only_marker_absent
  g60_c04a_previous
  local marker=C04-owner-recovery-secret-27 code text action
  printf '%s\n' "$marker" >"$CT_DIR/secret"
  chmod 600 "$CT_DIR/secret"
  printf 'secrets:\n  backup: %s/secret\n' "$CT_DIR" >>"$CT_CONFIG"
  mkdir "$CT_REPO/owner" && cp "$CT_DIR/secret" "$CT_REPO/owner/backup.yml" || fail 'make owner-only source'
  for code in 77 78; do
    if [[ $code == 77 ]]; then
      printf 'owner_only: [owner/backup.yml]\n' >>"$CT_REPO/places.yml"
      text='secret value not allowed'
      action='exclude secret from bundle'
    else
      printf 'places: [{from: settings.yml, to: .config/settings.yml}]\nowner_only: [../escape]\n' >"$CT_REPO/places.yml"
      text='owner_only entries must be plain relative names'
      action='correct the named file and run the sync again'
    fi
    ct_publish "owner-only-$code"
    ct_sync_run --json
    [[ $CT_OUT != *"$marker"* ]] || fail 'owner marker escaped to stdout or stderr'
    assert_eq "$code" "$CT_RC" "owner-only refusal: $CT_OUT"
    assert_contains "$text" "$(cl_jget text <<<"$CT_OUT")" 'owner-only reason'
    assert_eq "$action" "$(cl_jget do <<<"$CT_OUT")" 'owner-only action'
    g60_c04a_retained
    [[ -s $CT_ROOT/owner/log.jsonl && -s $CT_PUBLISHED/underground.json ]] || fail 'missing log or status'
    g60_c04a_absent "$marker" "$CT_ROOT/owner/log.jsonl" "$CT_PUBLISHED/underground.json" "$CT_ROOT/config" "$CT_ROOT/owner/commits" "$CT_ROOT/owner/places"
  done
}

g60_c04b_clean() {
  /usr/bin/ruby -rfind - "$@" <<'RUBY' || fail 'private bytes escaped into a result or delivery'
needle = ARGV.shift.b
ARGV.each do |root|
  Find.find(root) do |path|
    next unless File.lstat(path).file?
    abort if File.binread(path).include?(needle)
  end
end
RUBY
}

g60_c04b_sync() {
  cs_publish "$1"
  cs_prod_run --json
  assert_eq "$2" "$CS_PROD_RC" "$1: $CS_PROD_OUT"
  cs_save_prod_out
}

t_60_30() {
  cs_fixture
  cs_work_file settings.txt 'original'
  cs_work_file places.yml $'places: [{from: settings.txt}]\n'
  cs_publish initial
  cs_clone_source
  cs_prod_install
  cs_prod_config "$CS_CLONE" main
  local digest old field
  digest=$(tree_digest "$CS_CLONE") || fail 'digest checkout'
  cp "$CS_PROD_CONFIG" "$CS_BASE/expected"
  chmod 666 "$CS_PROD_CONFIG"
  cs_prod_run --json
  assert_eq 77 "$CS_PROD_RC" 'refuse writable host policy'
  cs_save_prod_out
  assert_eq host-settings "$(cs_file_get "$CS_PROD_JSON" id)" 'host refusal id'
  assert_contains 'owner-only host settings' "$(cs_file_get "$CS_PROD_JSON" text)" 'policy boundary'
  assert_contains 'ask the owner' "$(cs_file_get "$CS_PROD_JSON" text)" 'owner remedy'
  assert_eq 'ask the owner' "$(cs_file_get "$CS_PROD_JSON" do)" 'host refusal action'
  cmp "$CS_PROD_CONFIG" "$CS_BASE/expected" || fail 'writable policy changed'
  assert_eq "$digest" "$(tree_digest "$CS_CLONE")" 'checkout unchanged'
  [[ ! -L $CS_PROD/config/current && ! -e $CS_PROD/config/current && ! -e $CS_PROD_STATUS/underground.json ]] || fail 'unsafe policy produced delivery or status'
  chmod 600 "$CS_PROD_CONFIG"
  cs_prod_config "file://$CS_REMOTE" main
  printf 'secret_grants:\n  engine: {audience: agent, access: mediated}\n' >>"$CS_PROD_CONFIG"
  cp "$CS_PROD_CONFIG" "$CS_BASE/expected"
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "initial policy: $CS_PROD_OUT"
  old=$(readlink "$CS_PROD/config/current")
  for field in 'secret_grants: {engine: {audience: agent, access: readable}}' 'secrets: {engine: /etc/passwd}' 'audience: other' 'access: readable' "places: [{from: 'key:engine', to: .engine, access: readable}]"; do
    printf '%s\n' "$field" >"$CS_WORK/places.yml"
    g60_c04b_sync "$field" 77
    assert_contains 'repo cannot grant' "$(cs_file_get "$CS_PROD_JSON" text)" 'repo grant refused'
    assert_eq 'grant only in host policy' "$(cs_file_get "$CS_PROD_JSON" do)" 'only host can grant'
    cmp "$CS_BASE/expected" "$CS_PROD_CONFIG" || fail 'repo changed host grant'
    assert_eq "$old" "$(readlink "$CS_PROD/config/current")" 'repo grant kept current'
  done
}

g60_c04b_rollback() {
  local reason=$1 invalid=$2 first=ENGINE-KEY-ONE-32 second=ENGINE-KEY-TWO-32
  cp_fixture
  printf "places: [{from: 'key:engine', to: .config/engine}]\n" >"$CP_SRC/places.yml"
  cp "$CP_SRC/places.yml" "$CP_SRC2/places.yml"
  printf '%s\n' "$first" >"$CP_KEYS/engine"
  chmod 600 "$CP_KEYS/engine"
  cp_run 0 "$CP_KEYS"
  cp_ok
  cmp "$CP_KEYS/engine" "$CP_STORE/keys/engine" || fail 'first key not delivered'
  printf '%s\n' "$second" >"$CP_KEYS/engine"
  ( export CP_CRASH=switched; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  assert_eq switched "$(cp_crashed)" 'crash before switching current'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'crash kept old commit'
  cmp "$CP_KEYS/engine" "$CP_STORE/keys/engine" || fail 'rotation not applied before crash'
  /usr/bin/ruby -rjson -rbase64 - "$CP_DATA/withdrawal-journal.json" "$first" <<'RUBY' || fail 'missing original key in journal'
abort unless Base64.strict_decode64(JSON.parse(File.read(ARGV[0])).fetch('keys_before').fetch('engine')) == ARGV[1] + "\n"
RUBY
  printf '{"format":1,"grants":{},"revoked":{"engine":{"at":"2000-01-01T00:00:00Z","reason":"%s"}}}\n' "$reason" >"$CP_DATA/secret-state.json"
  chmod 600 "$CP_DATA/secret-state.json"
  if [[ $invalid == yes ]]; then
    printf 'places: [\n' >"$CP_SRC3/places.yml"
    ( export CP_APPROVE=0; cp_run 0 "$CP_KEYS" "$CP_SRC3" "$CP_COMMIT3" )
    cp_err 78 'bad next config is refused after rollback'
    [[ ! -e $CP_STORE/keys/engine ]] || fail 'bad candidate restored key'
  fi
  ( export CP_APPROVE=0; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 77 "$reason grant remains refused"
  assert_contains 'grant revoked' "$(cp_err_field message)" 'revocation survives rollback'
  [[ ! -e $CP_STORE/keys/engine && ! -L $CP_STORE/keys/engine && ! -e $CP_DATA/withdrawal-journal.json ]] || fail 'rollback retained key or journal'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'rollback kept current'
  g60_c04b_clean "$first" "$CP_OUT" "$CP_T/err" "$CP_DATA/places" "$CP_DATA/services" "$CP_STORE"
  g60_c04b_clean "$second" "$CP_OUT" "$CP_T/err" "$CP_DATA/places" "$CP_DATA/services" "$CP_STORE"
}

t_60_31() {
  g60_c04b_rollback revoked no
  g60_c04b_rollback expired no
  g60_c04b_rollback revoked yes
}

g60_c04b_secret_fixture() {
  ct_sync_fixture
  printf '%s\n' "$1" >"$CT_DIR/private"
  chmod 600 "$CT_DIR/private"
  printf 'secrets: {engine: "%s/private"}\n' "$CT_DIR" >>"$CT_CONFIG"
  ct_tools_yml "$CT_REPO/tools.yml" 2.0
  printf 'places: [{from: settings.txt}]\n' >"$CT_REPO/places.yml"
  printf 'original\n' >"$CT_REPO/settings.txt"
  ct_publish baseline
  ct_sync_run --json
  assert_eq 0 "$CT_RC" "baseline: $CT_OUT"
  G60_C04B_OLD=$(readlink "$CT_ROOT/config/current")
  cp "$CT_ROOT/wish/tools.json" "$CT_DIR/original-wish"
}

g60_c04b_refusal() {
  ct_sync_run --json
  assert_eq "$2" "$CT_RC" 'refuse unsafe candidate'
  assert_contains "$3" "$CT_OUT" 'safe diagnostic'
  [[ $CT_OUT != *"$1"* ]] || fail 'secret in sync output'
  assert_eq "$G60_C04B_OLD" "$(readlink "$CT_ROOT/config/current")" 'refusal kept current'
  assert_eq original "$(<"$CT_ROOT/config/current/settings.txt")" 'old settings intact'
  g60_c04b_clean "$1" "$CT_ROOT/owner/log.jsonl" "$CT_PUBLISHED/underground.json" "$CT_ROOT/config" "$CT_ROOT/owner/places" "$CT_ROOT/owner/services"
}

t_60_32() {
  local marker=MARKER-33-GIT-CONFIG wish
  g60_c04b_secret_fixture "$marker"
  wish=$CT_ROOT/wish/tools.json
  cp "$CT_CONFIG" "$CT_DIR/clean.yml"
  printf 'secret_grants:\n  job:\n    access: mediated\n    operations: {backup: [/usr/bin/true, %s]}\n' "$marker" >>"$CT_CONFIG"
  g60_c04b_refusal "$marker" 77 'secret value not allowed'
  assert_contains 'move secret to host grant' "$CT_OUT" 'host secret remedy'
  cmp "$wish" "$CT_DIR/original-wish" || fail 'host refusal changed wish'
  cp "$CT_DIR/clean.yml" "$CT_CONFIG"
  printf '# %s\n' "$marker" >>"$CT_REPO/places.yml"
  ct_publish repo-config
  g60_c04b_refusal "$marker" 77 'secret value not allowed'
  assert_contains 'move secret to host grant' "$CT_OUT" 'repo config remedy'
  printf 'places: [{from: settings.txt}]\n' >"$CT_REPO/places.yml"
  printf '%s\n' "$marker" >"$CT_REPO/settings.txt"
  ct_publish regular-file
  g60_c04b_refusal "$marker" 77 'secret value not allowed'
  assert_contains 'move secret to host grant' "$CT_OUT" 'repo file remedy'
  cmp "$wish" "$CT_DIR/original-wish" || fail 'repo refusal changed wish'
  printf 'clean\n' >"$CT_REPO/settings.txt"
  ct_publish clean
  printf '{"format":1,"tools":[],"note":"%s"}\n' "$marker" >"$wish"
  cp "$wish" "$CT_DIR/input-wish"
  g60_c04b_refusal "$marker" 77 'secret value not allowed'
  assert_contains 'move secret to host grant' "$CT_OUT" 'wish remedy'
  cmp "$wish" "$CT_DIR/input-wish" || fail 'refusal rewrote input wish'
}

g60_c04b_tool() {
  G60_C04B_TOOL=$1/tools/gh/2.0/bin/gh-check
  mkdir -p "${G60_C04B_TOOL%/*}" || fail 'make tool release'
  printf '#!/bin/sh\nexit 0\n' >"${G60_C04B_TOOL%/*}/gh"
  chmod 755 "${G60_C04B_TOOL%/*}/gh"
  ln -s 2.0 "$1/tools/gh/current"
  ct_tools_yml "$2/tools.yml" 2.0
  printf '  gh-check: {tool: gh, program: bin/gh-check, seconds: 5}\n' >>"$3"
}

g60_c04b_validator() {
  ct_sync_fixture
  printf 'validators:\n' >>"$CT_CONFIG"
  g60_c04b_tool "$CT_ROOT" "$CT_REPO" "$CT_CONFIG"
  printf 'places: [{from: settings.yml, to: .config/settings.yml, requires_tool: gh, validator: gh-check}]\n' >"$CT_REPO/places.yml"
  printf 'ok: true\n' >"$CT_REPO/settings.yml"
  cp "$CT_REPO/settings.yml" "$CT_DIR/expected"
}

t_60_33() {
  TMPDIR=/private/tmp g60_c04b_validator
  local old
  cat >"$G60_C04B_TOOL" <<'RUBY'
#!/usr/bin/ruby
require 'socket'
root = File.expand_path('../../../..', __dir__)
base = File.dirname(root)
exit 2 if Process.euid.zero?
exit 3 unless ENV.values_at('PATH', 'HOME', 'TMPDIR', 'LANG', 'LC_ALL') == ['/usr/bin:/bin', '/var/empty', '/var/empty', 'C', 'C']
file = File.realpath(ARGV.fetch(0))
exit 4 unless file.start_with?(root + '/config/.places-') && File.binread(file) == "ok: true\n"
port = Integer(File.read(File.join(base, 'port')))
begin
  TCPSocket.new('127.0.0.1', port).close
  exit 5
rescue Errno::EPERM, Errno::EACCES
end
begin
  File.write(File.join(base, 'escaped'), 'wrote')
  exit 6
rescue Errno::EPERM, Errno::EACCES
end
RUBY
  chmod 755 "$G60_C04B_TOOL"
  ct_publish isolated
  cat >"$CT_DIR/observe.rb" <<'RUBY'
require_relative 'installation/lib/places'
module ObserveSpawn
  def run_bounded_command(argv, env, seconds)
    File.write(File.join(__dir__, 'validator-started'), argv.last)
    super
  end
end
UG::Places.prepend(ObserveSpawn)
RUBY
  /usr/bin/ruby -rsocket - "$CT_DIR" "$CT_SYNC" "$CT_CONFIG" <<'RUBY' || fail 'isolated validator failed or connected'
base, sync, config = ARGV
TCPServer.open('127.0.0.1', 0) do |listener|
  File.write(File.join(base, 'port'), listener.addr[1].to_s)
  abort unless system('/usr/bin/ruby', '-r', File.join(base, 'observe.rb'), sync, '--config', config, '--json', out: File.join(base, 'result'))
  abort if IO.select([listener], nil, nil, 0)
end
RUBY
  [[ -s $CT_DIR/validator-started && ! -e $CT_DIR/escaped ]] || fail 'validator missing or wrote outside stage'
  rm "$CT_DIR/validator-started"
  cmp "$CT_DIR/expected" "$CT_REPO/settings.yml" || fail 'validator changed source'
  old=$(readlink "$CT_ROOT/config/current")
  assert_eq "$(git -C "$CT_REPO" rev-parse HEAD)" "$old" 'isolated delivery selected'
  # Simulate root only while parsing places. A later spawn guard must not hide a missing admission check.
  cat >"$CT_DIR/root.rb" <<'RUBY'
require_relative 'observe'
module RootDuringAdmission
  def euid
    site = caller_locations(1, 1).first
    return 0 if site.base_label == 'parse_validator' && File.basename(site.path) == 'places.rb'
    super
  end
end
Process.singleton_class.prepend(RootDuringAdmission)
RUBY
  printf '# next\n' >>"$CT_REPO/places.yml"
  ct_publish privileged
  CT_RC=0
  CT_OUT=$(/usr/bin/ruby -r "$CT_DIR/root.rb" "$CT_SYNC" --config "$CT_CONFIG" --json 2>&1) || CT_RC=$?
  assert_eq 77 "$CT_RC" 'root validator admission refused'
  assert_contains 'validator not isolated' "$CT_OUT" 'privileged validator refusal'
  assert_contains 'hold change or approve isolated validator' "$CT_OUT" 'validator remedy'
  assert_eq "$old" "$(readlink "$CT_ROOT/config/current")" 'privileged attempt kept current'
  [[ ! -e $CT_DIR/validator-started && ! -e $CT_DIR/escaped ]] || fail 'privileged validator started'
}

t_60_34() {
  TMPDIR=/private/tmp cs_fixture
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  mkdir -m 755 "$CS_PROD/wish"
  local marker=OWNER-ONLY-38-CONTENT old copy driver proof rc=0
  printf 'validators:\n' >>"$CS_PROD_CONFIG"
  g60_c04b_tool "$CS_PROD" "$CS_WORK" "$CS_PROD_CONFIG"
  cs_work_file owner/secret.txt "$marker"
  cs_work_file settings.yml $'ok: true\n'
  printf 'places: [{from: settings.yml, to: .config/settings.yml, requires_tool: gh, validator: gh-check}]\nowner_only: [owner/secret.txt]\n' >"$CS_WORK/places.yml"
  printf '#!/bin/sh\nexit 0\n' >"$G60_C04B_TOOL"
  chmod 755 "$G60_C04B_TOOL"
  g60_c04b_sync owner-copy 0
  old=$(readlink "$CS_PROD/config/current")
  copy=$CS_PROD_OWNER/commits/$old/owner/secret.txt
  cmp "$copy" "$CS_WORK/owner/secret.txt" || fail 'missing previous private copy'
  # Record the actual source snapshot and successful validator exit outside the write-denied sandbox.
  cat >"$CS_BASE/observe.rb" <<'RUBY'
require_relative 'prod/lib/places'
module ObserveValidator
  def run_native_validator!(entry, staged, source)
    private_file = File.join(source, 'owner/secret.txt')
    abort unless File.readable?(private_file)
    File.write(File.join(__dir__, 'snapshot'), private_file)
    super
    File.write(File.join(__dir__, 'ran'), staged)
  end
end
UG::Places.prepend(ObserveValidator)
RUBY
  printf '%s\n' "$copy" >"$CS_BASE/copy"
  cat >"$G60_C04B_TOOL" <<'RUBY'
#!/usr/bin/ruby
root = File.expand_path('../../../..', __dir__)
base = File.dirname(root)
exit 2 unless File.read(ARGV.fetch(0)) == "ok: true\n"
%w[snapshot copy].each do |item|
  path = File.read(File.join(base, item)).chomp
  begin
    File.binread(path)
    exit 3
  rescue Errno::EPERM, Errno::EACCES
  end
end
begin
  Dir.entries(File.join(root, 'owner'))
  exit 4
rescue Errno::EACCES, Errno::EPERM
end
RUBY
  printf '# second\n' >>"$CS_WORK/places.yml"
  cs_publish owner-isolated
  CS_PROD_OUT=$(/usr/bin/ruby -r "$CS_BASE/observe.rb" "$CS_PROD_BIN" --config "$CS_PROD_CONFIG" --json 2>&1) || fail "validator could read owner files: $CS_PROD_OUT"
  [[ -s $CS_BASE/ran && ! -e $CS_PROD/config/current/owner && $CS_PROD_OUT != *"$marker"* ]] || fail 'missing validation or private delivery'
  old=$(readlink "$CS_PROD/config/current")
  assert_eq "$CS_TIP" "$old" 'isolated validator accepted settings'
  copy=$CS_PROD_OWNER/commits/$old/owner/secret.txt
  cmp "$copy" "$CS_WORK/owner/secret.txt" || fail 'owner copy changed'
  assert_eq 700 "$(stat -f '%Lp' "${copy%/*}")" 'private directory'
  assert_eq 400 "$(stat -f '%Lp' "$copy")" 'private file'
  cmp "$CS_WORK/settings.yml" "$CS_PROD/agent-home/.config/settings.yml" || fail 'missing agent settings'
  g60_c04b_clean "$marker" "$CS_PROD/config" "$CS_PROD/agent-home" "$CS_PROD_OWNER/log.jsonl" "$CS_PROD_STATUS"
  printf 'places: [{from: owner/secret.txt, to: .secret}]\nowner_only: [owner/secret.txt]\n' >"$CS_WORK/places.yml"
  g60_c04b_sync expose-owner 77
  assert_contains 'owner_only item' "$CS_PROD_OUT" 'owner-only refusal'
  assert_eq "$old" "$(readlink "$CS_PROD/config/current")" 'direct placement kept current'
  [[ ! -L $CS_PROD/agent-home/.secret ]] || fail 'private agent link created'
  driver=$UG_REPO_ROOT/tests/proof-drivers/validator-staging-identity.bash
  [[ -x $driver ]] && /bin/bash -n "$driver" || fail 'invalid staging proof driver'
  proof=$("$driver" --case C04.38 2>&1) || rc=$?
  case $rc in
    0) assert_contains 'PASS C04.38 owner_only_not_in_staging' "$proof" 'staging proof' ;;
    77) assert_contains 'skip C04.38 owner_only_not_in_staging:' "$proof" 'staging precondition'; printf 'skip t_60_34: %s\n' "$proof" >&2 ;;
    *) fail "$proof" ;;
  esac
}

t_60_35() {
  local marker=MARKER-39-XYZ
  g60_c04b_secret_fixture "$marker"
  printf '"%s": true\n' "$marker" >>"$CT_REPO/places.yml"
  ct_publish unsafe-field
  g60_c04b_refusal "$marker" 78 'unknown field'
  assert_contains '[removed]' "$CT_OUT" 'redacted field in error'
}

g60_c04b_broker() {
  local rc=0 out
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation "$1" --json 2>&1) || rc=$?
  assert_eq "$2" "$rc" "broker $1"
  [[ $out != *"$marker"* && $out != *"$CP_T"* ]] || fail 'broker exposed credential or private path'
  assert_contains "$3" "$out" 'broker result'
  if [[ $# == 4 ]]; then assert_contains "$4" "$out" 'broker action'; fi
  g60_c04b_clean "$marker" "$CP_ROOT"
  g60_c04b_clean "$CP_KEYS/broker" "$CP_ROOT"
}

t_60_36() {
  cp_fixture
  local marker=MARKER-40-OWNER-ONLY
  printf '%s\n' "$marker" >"$CP_KEYS/broker"
  chmod 600 "$CP_KEYS/broker"
  cp "$CP_KEYS/broker" "$CP_T/original"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' >"$CP_T/id_test.pub"
  cat >"$CP_T/host.yml" <<YAML
account:
  name: agent
  owner: $CP_ME
  folder: $CP_ROOT
  login_keys: [$CP_T/id_test.pub]
source: https://github.com/example/example.git
branch: next
key_dir: $CP_KEYS
secret_grants:
  broker:
    audience: agent
    access: mediated
    operations:
      backup: [$CP_T/job]
YAML
  printf '#!/bin/sh\nprintf "%%s\\n" "$UG_SECRET"\n' >"$CP_T/job"
  chmod 755 "$CP_T/job"
  g60_c04b_broker backup 77 'secret value not allowed' 'return a safe result'
  printf '#!/bin/sh\n[ -n "$UG_SECRET" ] || exit 1\necho SAFE-40\n' >"$CP_T/job"
  g60_c04b_broker backup 0 SAFE-40
  g60_c04b_broker status 0 'status'
  g60_c04b_broker delete 77 'operation not allowed'
  assert_eq 600 "$(stat -f '%Lp' "$CP_DATA/secret-state.json")" 'private broker state'
  assert_eq 600 "$(stat -f '%Lp' "$CP_KEYS/broker")" 'private owner credential'
  cmp "$CP_T/original" "$CP_KEYS/broker" || fail 'broker changed owner credential'
}

t_60_37() {
  cp_fixture
  local marker=SECRET-42-VALUE-XYZ path
  printf '%s\n' "$marker" >"$CP_SRC/settings.txt"
  printf 'places: [{from: settings.txt, to: .config/settings.txt}]\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  cp "$CP_SRC/settings.txt" "$CP_KEYS/secret"
  chmod 600 "$CP_KEYS/secret"
  printf 'benign\n' >"$CP_SRC2/settings.txt"
  printf 'places: [{from: settings.txt, to: .config/settings.txt, requires_tool: backup@2.0}]\n' >"$CP_SRC2/places.yml"
  ( export CP_SECRETS="{\"secret\":\"$CP_KEYS/secret\"}" CP_GRANTS='{}'; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 77 'held file refused after becoming secret'
  assert_contains 'secret value not allowed' "$(cp_err_field message)" 'held secret refusal'
  assert_eq 'exclude secret from bundle' "$(cp_err_field action)" 'bundle remedy'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'old delivery retained'
  cmp "$CP_KEYS/secret" "$CP_STORE/current/settings.txt" || fail 'old file changed'
  [[ ! -e $CP_STORE/$CP_COMMIT2 ]] || fail 'refused stage published'
  for path in "$CP_STORE"/.places-*; do [[ ! -e $path && ! -L $path ]] || fail 'staging residue'; done
  g60_c04b_clean "$marker" "$CP_OUT" "$CP_T/err" "$CP_DATA"
  for path in "$CP_STORE"/*; do
    [[ $path != "$CP_STORE/$CP_COMMIT" && $path != "$CP_STORE/current" ]] || continue
    g60_c04b_clean "$marker" "$path"
  done
}

t_60_38() {
  cs_fixture
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  mkdir -m 755 "$CS_PROD/wish"
  printf 'validators:\n  omp-native:\n    schema:\n      format: yaml\n      keys:\n        theme: string\n        model: string\n    seconds: 5\n' >>"$CS_PROD_CONFIG"
  g60_c04b_tool "$CS_PROD" "$CS_WORK" "$CS_PROD_CONFIG"
  printf '#!/bin/sh\n/usr/bin/grep -q "^theme: dark" "$1"\n' >"$G60_C04B_TOOL"
  chmod 755 "$G60_C04B_TOOL"
  local kind old home=$CS_PROD/agent-home/.omp/agent/config.yml current=$CS_PROD/config/current
  for kind in omp-native gh-check; do
    printf 'places: [{from: native.yml, to: .omp/agent/config.yml, validator: %s}]\n' "$kind" >"$CS_WORK/places.yml"
    printf '\n# %s preserves spacing\ntheme: dark  \nmodel: anthropic/example\n\n' "$kind" >"$CS_WORK/native.yml"
    cp "$CS_WORK/native.yml" "$CS_BASE/expected"
    g60_c04b_sync "$kind-valid" 0
    old=$(readlink "$current")
    assert_eq "$CS_TIP" "$old" 'native settings delivered'
    assert_eq "$current/native.yml" "$(readlink "$home")" 'home link uses current'
    cmp "$CS_BASE/expected" "$CS_WORK/native.yml" && cmp "$CS_BASE/expected" "$current/native.yml" && cmp "$CS_BASE/expected" "$home" || fail 'native bytes changed'
    printf 'bogus_native_setting: true\n' >"$CS_WORK/native.yml"
    g60_c04b_sync "$kind-invalid" 78
    if [[ $kind == omp-native ]]; then
      assert_contains 'invalid native setting' "$CS_PROD_OUT" 'harness rejected invalid input'
    else
      assert_contains 'validation failed' "$CS_PROD_OUT" 'tool rejected invalid input'
    fi
    assert_eq "$old" "$(readlink "$current")" 'invalid native config kept current'
    cmp "$CS_BASE/expected" "$home" || fail 'invalid candidate changed accepted bytes'
  done
}

g60_c04c_setup() {
  sv_confined_setup
  local dir=$SV_ROOT/tools/alpha
  chmod 755 "$SV_ROOT/tools" "$dir" "$dir/1.0" "$dir/1.0/bin" || fail 'cannot protect the release parents'
  export SV_WRITABLE="$SV_CONF_WRITABLE"
}

g60_c04c_seal() {
  chmod 555 "$SV_CONF_TOOL" && cp "$SV_CONF_TOOL" "$SV_T/original" || fail 'cannot save the release bytes'
}

g60_c04c_unchanged() {
  local program=$SV_ROOT/tools/alpha/1.0/bin/alpha
  assert_eq 1.0 "$(readlink "$SV_ROOT/tools/alpha/current")" 'the selected release did not change'
  assert_eq 555 "$(stat -f '%Lp' "$program")" 'the program mode did not change'
  cmp -s "$SV_T/original" "$program" || fail 'the program bytes changed'
}

g60_c04c_marker() {
  g60_c04c_setup
  printf '#!/bin/sh\nprintf ran > "%s/ran"\n' "$SV_CONF_CACHE" >"$SV_CONF_TOOL"
  g60_c04c_seal
}

g60_c04c_refused() {
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 77 "$SV_RUN_RC" "unsafe launch must fail: $1 ($(<"$SV_T/run.err"))"
  assert_contains "$1" "$(<"$SV_T/run.err")" 'the refusal names the unsafe condition'
  [[ ! -e $SV_CONF_CACHE/ran ]] || fail 'the refused child ran'
  g60_c04c_unchanged
}

g60_c04c_restored() {
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 0 "$SV_RUN_RC" "restored launch failed ($(<"$SV_T/run.err"))"
  assert_eq ran "$(<"$SV_CONF_CACHE/ran")" 'the restored child ran'
  g60_c04c_unchanged
}

t_60_39() {
  g60_c04c_setup
  cat >"$SV_CONF_TOOL" <<SH
#!/bin/sh
printf state > "$SV_CONF_STATE/inside" || exit 11
printf cache > "$SV_CONF_CACHE/inside" || exit 12
if printf changed >> "$SV_ROOT/tools/alpha/1.0/bin/alpha"; then exit 13; fi
if printf escaped > "$SV_T/outside"; then exit 14; fi
exit 0
SH
  g60_c04c_seal
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 0 "$SV_RUN_RC" "confined writes failed ($(<"$SV_T/run.err"))"
  assert_eq state "$(<"$SV_CONF_STATE/inside")" 'declared state is writable'
  assert_eq cache "$(<"$SV_CONF_CACHE/inside")" 'declared cache is writable'
  [[ ! -e $SV_T/outside ]] || fail 'the sandbox allowed a write outside the narrow roots'
  g60_c04c_unchanged
  local driver=$UG_REPO_ROOT/tests/proof-drivers/c04-runtime.bash rc=0 output
  [[ -f $driver && -x $driver ]] && /bin/bash -n "$driver" || fail 'invalid C04.80 device driver'
  output=$("$driver" 2>&1) || rc=$?
  case $rc in
    77) [[ $output == 'skip C04.80 narrow_data_subdir_rw_outside_release: '?* ]] || fail "invalid skip: $output"
        printf 'skip t_60_39: %s\n' "$output" >&2 ;;
    0) assert_eq 'PASS C04.80 narrow_data_subdir_rw_outside_release' "$output" 'device proof result' ;;
    *) fail "C04.80 device proof exited $rc: $output" ;;
  esac
}

t_60_40() {
  g60_c04c_setup
  cat >"$SV_CONF_TOOL" <<'SH'
#!/bin/sh
printf 'HOME=%s\nXDG_CACHE_HOME=%s\nTMPDIR=%s\nTMP=%s\n' "$HOME" "$XDG_CACHE_HOME" "$TMPDIR" "$TMP"
mkdir -p "$HOME/.config/alpha" "$XDG_CACHE_HOME/alpha" || exit 11
printf settings > "$HOME/.config/alpha/settings" || exit 12
printf cache > "$XDG_CACHE_HOME/alpha/cache" || exit 13
SH
  g60_c04c_seal
  local escape=$SV_AGENT_HOME/escaped svc
  svc='[{"env":{"HOME":"'"$escape-home"'","XDG_CACHE_HOME":"'"$escape-cache"'","TMPDIR":"'"$escape-tmpdir"'","TMP":"'"$escape-tmp"'"},'${SV_CONF_MANIFEST:2}
  sv_runner_run "$svc" ask
  assert_eq 0 "$SV_RUN_RC" "default settings failed ($(<"$SV_T/run.err"))"
  assert_eq "HOME=$SV_CONF_STATE
XDG_CACHE_HOME=$SV_CONF_CACHE
TMPDIR=$SV_CONF_CACHE
TMP=$SV_CONF_CACHE" "$(<"$SV_T/run.out")" 'the narrow roots override all four manifest paths'
  assert_eq settings "$(<"$SV_CONF_STATE/.config/alpha/settings")" 'native settings stay in state'
  assert_eq cache "$(<"$SV_CONF_CACHE/alpha/cache")" 'native cache stays in cache'
  [[ ! -e $escape-home && ! -e $escape-cache && ! -e $escape-tmpdir && ! -e $escape-tmp ]] || fail 'a hostile default was used'
  g60_c04c_unchanged
}

t_60_41() {
  cp_fixture
  cp_tools
  cp_writable_home
  printf 'keep\n' >"$CP_SRC/helper.txt"
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: helper.txt
    to: .config/helper.txt
YAML
  cp_run 0
  cp_ok
  sv_runner_fixture
  export SV_ROOT=$CP_ROOT SV_STORE=$CP_STORE SV_AGENT_HOME=$CP_HOME SV_AS=agent
  SV_WRITABLE=$(/usr/bin/ruby -rjson -e 'print JSON.generate(JSON.parse(File.read(ARGV.first)).fetch("writable"))' "$CP_DATA/places/$CP_COMMIT.json") || fail 'missing delivered writable layout'
  export SV_WRITABLE
  local state=$CP_HOME/.local/state/ug-data/alpha/sessions dir=$CP_ROOT/tools/alpha svc
  mkdir -p "$dir/1.0/bin" && ln -s 1.0 "$dir/current" || fail 'cannot install alpha'
  SV_CONF_TOOL=$dir/current/bin/alpha
  cat >"$SV_CONF_TOOL" <<'SH'
#!/bin/sh
cat "$HOME/settings.yml" || exit 11
if [ -f "$HOME/session" ]; then cat "$HOME/session" || exit 12; fi
printf 'session record\n' >> "$HOME/session"
SH
  g60_c04c_seal
  svc='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$SV_CONF_TOOL"'"],"paths":[],"enabled":true,"held":false}]'
  printf '# user comment\nplugins: []\n' >"$state/settings.yml"
  sv_runner_run "$svc" ask
  assert_eq 0 "$SV_RUN_RC" "first native run failed ($(<"$SV_T/run.err"))"
  cmp -s "$state/settings.yml" "$SV_T/run.out" || fail 'first launch did not read native settings'
  printf '# user edit\nplugins: []\n' >"$CP_T/edited"
  cp "$CP_T/edited" "$state/settings.yml" || fail 'cannot edit settings'
  sv_runner_run "$svc" ask
  assert_eq 0 "$SV_RUN_RC" "native reopen failed ($(<"$SV_T/run.err"))"
  { cat "$CP_T/edited"; printf 'session record\n'; } | cmp -s - "$SV_T/run.out" || fail 'reopen lost the user edit or previous session'
  printf 'session record\nsession record\n' >"$CP_T/records"
  cmp -s "$CP_T/edited" "$state/settings.yml" && cmp -s "$CP_T/records" "$state/session" || fail 'native bytes changed on reopen'
  printf 'keep\n' >"$CP_STORE/unrelated"
  printf 'keep\n' >"$CP_HOME/unrelated"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the second commit is active'
  cmp -s "$CP_T/edited" "$state/settings.yml" && cmp -s "$CP_T/records" "$state/session" || fail 'delivery changed native bytes'
  cmp -s "$CP_SRC/helper.txt" "$CP_STORE/unrelated" && cmp -s "$CP_SRC/helper.txt" "$CP_HOME/unrelated" || fail 'delivery changed unrelated bytes'
  [[ ! -e $CP_HOME/session ]] || fail 'session escaped to account home'
  g60_c04c_unchanged
}

t_60_42() {
  g60_c04c_setup
  export SV_WRITABLE='{"state":[".local/state/ug-data/alpha/sessions"],"cache":[],"writes":[]}'
  cat >"$SV_CONF_TOOL" <<SH
#!/bin/sh
printf 'HOME=%s\nTMPDIR=%s\nTMP=%s\n' "\$HOME" "\$TMPDIR" "\$TMP"
if [ -f "\$HOME/history" ]; then cat "\$HOME/history" || exit 11; fi
printf 'saved session\n' >> "\$HOME/history" || exit 12
if printf escape > "$SV_AGENT_HOME/escape"; then exit 13; fi
exit 0
SH
  g60_c04c_seal
  local svc=${SV_CONF_MANIFEST/on_call/always} bad
  sv_runner_run "$svc" --job ask
  assert_eq 0 "$SV_RUN_RC" "session save failed ($(<"$SV_T/run.err"))"
  sv_runner_run "$svc" --job ask
  assert_eq 0 "$SV_RUN_RC" "session reopen failed ($(<"$SV_T/run.err"))"
  assert_eq "HOME=$SV_CONF_STATE
TMPDIR=$SV_CONF_STATE
TMP=$SV_CONF_STATE
saved session" "$(<"$SV_T/run.out")" 'the restarted job reads the previous session under state-only redirects'
  [[ ! -e $SV_AGENT_HOME/escape ]] || fail 'the job wrote outside its state root'
  bad='[{"env":{"PATH":"'"$SV_AGENT_HOME"'"},'${svc:2}
  sv_runner_run "$bad" --job ask
  assert_eq 77 "$SV_RUN_RC" 'agent home is not a native code search root'
  assert_contains 'untrusted code search path' "$(<"$SV_T/run.err")" 'code search refusal'
  printf 'saved session\nsaved session\n' | cmp -s - "$SV_CONF_STATE/history" || fail 'session records changed or the refused job ran'
  g60_c04c_unchanged
}

t_60_43() {
  g60_c04c_marker
  local target before
  mkdir "$SV_STORE/current/$SV_COMMIT" || fail 'cannot prepare active config target'
  rmdir "$SV_CONF_STATE" || fail 'cannot prepare state redirect'
  for target in "$SV_ROOT/tools/alpha/1.0/bin" "$SV_DATA/commits" "$SV_STORE/current/$SV_COMMIT"; do
    before=$(stat -f '%i:%Lp:%m' "$target") || fail 'cannot inspect redirect target'
    ln -s "$target" "$SV_CONF_STATE" || fail 'cannot redirect state'
    g60_c04c_refused 'data path inside verified package'
    assert_eq "$target" "$(readlink "$SV_CONF_STATE")" 'the refused redirect is intact'
    assert_eq "$before" "$(stat -f '%i:%Lp:%m' "$target")" 'the target folder is unchanged'
    rm "$SV_CONF_STATE" || fail 'cannot unlink state redirect'
  done
  mkdir -m 700 "$SV_CONF_STATE" || fail 'cannot restore plain state root'
  g60_c04c_restored
}

t_60_44() {
  cp_fixture
  cp_tools
  cp_writable_home
  local doc=$CP_T/layout.json
  printf '%s\n' '{"state":[".local/state/ug-data/alpha/sessions"],"cache":[".cache/ug-data/alpha/models"],"writes":[]}' >"$doc"
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson - "$doc" "$CP_HOME" "$CP_T/roots.json" <<'RUBY' || fail 'a different owner was not refused'
path, home, roots = ARGV
begin
  UG::Places::Writable.new(JSON.parse(File.read(path)), home: home, protected: [],
    protected_roots: JSON.parse(File.read(roots)), uid: Process.euid + 1).validate_layout!
  abort 'wrong uid accepted'
rescue UG::Error => e
  raise unless e.code == 77 && e.message.include?('data parent not trusted')
end
RUBY
  [[ -z $(find "$CP_HOME" -type f -print) ]] || fail 'owner refusal created files'
  mv "$CP_HOME/.cache" "$CP_T/cache" && ln -s "$CP_DATA" "$CP_HOME/.cache" || fail 'cannot redirect cache parent'
  cp_boundary "$doc" "$CP_HOME" layout
  assert_eq 77 "$(cp_field_path error.code)" 'a symlink parent is refused'
  assert_contains 'data path outside assigned subdir' "$(cp_field_path error.message)" 'the refusal identifies the redirect'
  [[ ! -e $CP_DATA/ug-data && -L $CP_HOME/.cache ]] || fail 'the refused cache path was changed'
  rm "$CP_HOME/.cache" && mv "$CP_T/cache" "$CP_HOME/.cache" || fail 'cannot restore cache parent'
  cp_boundary "$doc" "$CP_HOME" layout
  cp_ok
  assert_eq true "$(cp_field_path ok)" 'the account owns the restored layout'
}

t_60_45() {
  g60_c04c_marker
  local flat=$SV_ROOT/tools/alpha/bin
  mkdir "$flat" && printf 'flat\n' >"$flat/alpha" || fail 'cannot add flat release marker'
  g60_c04c_refused 'mixed layout'
  assert_eq flat "$(<"$flat/alpha")" 'flat marker is intact'
  rm "$flat/alpha" && rmdir "$flat" || fail 'cannot remove flat release marker'
  local tool=$SV_ROOT/tools/alpha
  local meta=$tool/.manifest-1.0 rule=$tool/.test-1.0
  printf 'archive %064d\n' 0 >"$meta" || fail 'cannot write release metadata'
  printf 'seconds 15\narg --version\n' >"$rule" || fail 'cannot write start rule metadata'
  chmod 444 "$meta" "$rule" || fail 'cannot protect release metadata'
  mv "$meta" "$SV_T/manifest-real" && ln -s "$SV_T/manifest-real" "$meta" || fail 'cannot link release metadata'
  g60_c04c_refused 'mixed layout'
  rm "$meta" && mv "$SV_T/manifest-real" "$meta" || fail 'cannot restore release metadata'
  chmod 644 "$meta" || fail 'cannot make release metadata writable'
  g60_c04c_refused 'mixed layout'
  chmod 444 "$meta" || fail 'cannot protect restored release metadata'
  chmod 555 "$rule" || fail 'cannot make start rule metadata executable'
  g60_c04c_refused 'mixed layout'
  chmod 444 "$rule" || fail 'cannot protect restored start rule metadata'
  g60_c04c_restored
}

t_60_46() {
  g60_c04c_marker
  local shadow
  printf 'keep\n' >"$SV_CONF_STATE/session"
  for shadow in "$SV_CONF_STATE/shadow" "${SV_CONF_STATE%/*}/shadow"; do
    printf '#!/bin/sh\nexit 1\n' >"$shadow" && chmod 555 "$shadow" || fail 'cannot create executable shadow'
    g60_c04c_refused 'executable in data boundary'
    rm "$shadow" || fail 'cannot remove executable shadow'
  done
  ln -s "$SV_CONF_TOOL" "$SV_CONF_STATE/shadow" || fail 'cannot create symlink shadow'
  g60_c04c_refused 'symlink in the data boundary'
  rm "$SV_CONF_STATE/shadow" || fail 'cannot remove symlink shadow'
  printf 'keep\n' | cmp -s - "$SV_CONF_STATE/session" || fail 'the refusal changed session bytes'
  g60_c04c_restored
}

t_60_47() {
  g60_c04c_setup
  # Keep state undeclared here: the executable boundary check is a separate refusal.
  export SV_WRITABLE='{"state":[],"cache":[".cache/ug-data/alpha/models"],"writes":[]}'
  local shadow
  for shadow in "$SV_AGENT_HOME/alpha" "$SV_CONF_STATE/alpha"; do
    printf '#!/bin/sh\nprintf shadow > "%s/shadow"\n' "$SV_CONF_CACHE" >"$shadow" && chmod 555 "$shadow" || fail 'cannot place PATH shadow'
  done
  cat >"$SV_CONF_TOOL" <<'SH'
#!/bin/sh
printf 'PATH=%s\nprogram=%s\n' "$PATH" "$0"
printf pinned > "$XDG_CACHE_HOME/receipt" || exit 11
if command -v alpha >/dev/null; then alpha; fi
SH
  g60_c04c_seal
  sv_runner_run "$SV_CONF_MANIFEST" ask
  assert_eq 0 "$SV_RUN_RC" "pinned launch failed ($(<"$SV_T/run.err"))"
  assert_eq pinned "$(<"$SV_CONF_CACHE/receipt")" 'the pinned release ran'
  [[ ! -e $SV_CONF_CACHE/shadow ]] || fail 'a shadow executable ran'
  assert_eq "PATH=/usr/bin:/bin:/usr/sbin:/sbin
program=$SV_ROOT/tools/alpha/1.0/bin/alpha" "$(<"$SV_T/run.out")" 'the runner uses an absolute tool path and system PATH'
  g60_c04c_unchanged
}

t_60_48() {
  g60_c04c_marker
  local tool=$SV_ROOT/tools/alpha
  # The installer's switch link sits beside current until its rename; a reader in that window must not refuse.
  ln -s 1.0 "$tool/.current.4242" || fail 'cannot add the installer switch link'
  g60_c04c_restored
  rm "$SV_CONF_CACHE/ran" && rm "$tool/.current.4242" || fail 'cannot reset the switch link case'
  ln -s ../outside "$tool/.current.4242" || fail 'cannot add a switch link to a non-version target'
  g60_c04c_refused 'mixed layout'
  rm "$tool/.current.4242" && ln -s 1.0 "$tool/.current.next" || fail 'cannot add a link with a non-numeric suffix'
  g60_c04c_refused 'mixed layout'
  rm "$tool/.current.next" || fail 'cannot remove the non-numeric link'
  g60_c04c_restored
}

