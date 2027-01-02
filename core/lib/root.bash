# shellcheck shell=bash
ug_root_dir=''; ug_root_work=''; ug_step_name=''; ug_open_steps=(); ug_rows=(); ug_prove=0
ug_root_load_values() {
  local file=$ug_root_dir/values keysfile=$ug_root_dir/keys hostfile=$ug_root_dir/host.json k v line count=0 sock='' sync_flag=0
  cfg_name=''; cfg_owner=''; cfg_owner_home=''; cfg_folder=''; cfg_ssh_auth_sock=''
  cfg_key_files=(); cfg_key_lines=()
  cfg_sync=0; cfg_sync_json=''; cfg_source=''; cfg_branch=''; cfg_every=''; cfg_log_days=''; cfg_proxy_port=''
  cfg_sync_at_boot=0
  [[ -f $file && ! -L $file ]] || { printf 'values file is missing\n' >&2; return 1; }
  while IFS=$'\t' read -r k v || [[ -n $k ]]; do
    [[ -n $k ]] || continue
    [[ $v != *$'\t'* ]] || { printf 'values line %s holds a tab\n' "$k" >&2; return 1; }
    case $k in
      name) [[ -z $cfg_name ]] || return 1; cfg_name=$v ;; owner) [[ -z $cfg_owner ]] || return 1; cfg_owner=$v ;;
      owner_home) [[ -z $cfg_owner_home ]] || return 1; cfg_owner_home=$v ;; folder) [[ -z $cfg_folder ]] || return 1; cfg_folder=$v ;;
      ssh_auth_sock) cfg_ssh_auth_sock=$v ;; key_file) cfg_key_files+=("$v") ;;
      sync) sync_flag=$v ;;
      *) printf 'unknown value %s\n' "$k" >&2; return 1 ;;
    esac
  done <"$file"
  [[ $cfg_name =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || { printf 'bad account name\n' >&2; return 1; }
  case $cfg_name in root|daemon|nobody|operator|_*) printf 'system account name %s\n' "$cfg_name" >&2; return 1 ;; esac
  [[ $cfg_owner =~ ^[A-Za-z0-9._-]+$ && $cfg_owner_home == /* && $cfg_folder == /* && $cfg_folder != / && $cfg_folder != */ ]] || { printf 'bad values\n' >&2; return 1; }
  case /$cfg_folder/ in */./*|*/../*) printf 'bad folder in values\n' >&2; return 1 ;; esac
  [[ -f $keysfile && ! -L $keysfile ]] || { printf 'keys file is missing\n' >&2; return 1; }
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -n $line ]] || continue
    [[ $line != *[[:cntrl:]]* && $line =~ ^(ssh|ecdsa|sk)-[A-Za-z0-9@._-]+[[:space:]]+[A-Za-z0-9+/=]+ ]] || { printf 'bad public key line\n' >&2; return 1; }
    cfg_key_lines+=("$line"); count=$((count + 1))
  done <"$keysfile"
  (( count > 0 )) || { printf 'no public key\n' >&2; return 1; }
  ((${#cfg_key_files[@]})) || { printf 'no key file name\n' >&2; return 1; }
  for line in "${cfg_key_files[@]}"; do [[ $line == /* && -f $line && ! -L $line ]] || { printf 'key file %s is not a plain file\n' "$line" >&2; return 1; }; done
  if [[ -n $cfg_ssh_auth_sock ]]; then ug_sock_ok "$cfg_ssh_auth_sock" || { printf 'ssh_auth_sock is not a safe socket of %s\n' "$cfg_owner" >&2; return 1; }; fi
  [[ $sync_flag == 0 || $sync_flag == 1 ]] || { printf 'bad sync value\n' >&2; return 1; }
  if (( sync_flag )); then
    [[ -f $hostfile && ! -L $hostfile ]] || { printf 'sync settings file is missing\n' >&2; return 1; }
    cfg_sync_json=$(/usr/bin/ruby "$ug_core_src/lib/sync.rb" --validate "$hostfile" 2>/dev/null) || { printf 'sync settings are not valid\n' >&2; return 1; }
    [[ -n $cfg_sync_json ]] || { printf 'sync settings gave no values\n' >&2; return 1; }
    ug_sync_normalize_root_config "$cfg_sync_json" || { printf 'sync settings do not match the account values\n' >&2; return 1; }
    cfg_sync=1
  elif [[ -e $hostfile || -L $hostfile ]]; then
    printf 'unexpected sync settings\n' >&2; return 1
  fi
  return 0
}
ug_root_make_work() { ug_root_work=$ug_root_dir/work; rm -rf -- "$ug_root_work"; mkdir -m 700 -- "$ug_root_work"; }
ug_root_start() { ug_root_load_values || { printf 'FAIL values\n'; return 1; }; ug_root_make_work || { printf 'FAIL work\n'; return 1; }; }
ug_live_before() {
  ug_live_snapshot "$ug_root_work/before" && return 0
  printf 'the live side cannot be read completely:\n' >&2
  grep -E '\((unreadable|failed|missing)\)|(hash|secret)=$' "$ug_root_work/before" >&2
  printf 'FAIL live-before\n'; return 1
}
ug_root_preflight() {
  local owner_home_dscl status=0
  owner_home_dscl=$(ug_user_attr "$cfg_owner" NFSHomeDirectory) || owner_home_dscl=''
  [[ $owner_home_dscl == "$cfg_owner_home" ]] || { printf 'ug-setup: %s: owner home %s does not match %s; %s\n' "$ug_what_settings" "$owner_home_dscl" "$cfg_owner_home" "$ug_todo_settings" >&2; printf 'FAIL preflight\n'; return "$ug_exit_settings"; }
  ug_plan_build
  if ((${#ug_plan_refusals[@]})); then ug_plan_print_refusals; printf 'FAIL preflight\n'; return "$(ug_plan_code)"; fi
  if (( ${cfg_sync:-0} )); then ug_firewall_start_check || { printf 'FAIL preflight\n'; return "$ug_exit_unsafe"; }; return 0; fi
  ug_pf_status || status=$?
  if (( status == 1 )); then printf 'ug-setup: %s: pf is disabled; the firewall is off, so nothing was changed; %s\n' "$ug_what_unsafe" "$ug_todo_unsafe" >&2; printf 'FAIL preflight\n'; return "$ug_exit_unsafe"; fi
  if (( status != 0 )); then printf 'cannot read pf status\n' >&2; printf 'FAIL preflight\n'; return 1; fi
  ug_pf_anchors >/dev/null || { printf 'cannot read the pf anchors\n' >&2; printf 'FAIL preflight\n'; return 1; }
  return 0
}
ug_stage_row() {
  local step=$1 exp=$2 real=$3 res=$4
  (( ug_prove )) && ug_rows+=("$step|$exp|$real|$res")
  [[ $res == PASS ]] || printf '%s: expected %s; real %s [%s]\n' "$step" "$exp" "$real" "$res" >&2
}
ug_root_look() {
  local out
  if (( ug_prove )); then
    if ! out=$(ug_live_look "$1" "$2" "$ug_root_work"); then ug_stage_row "$2" same changed FAIL; return 1; fi
    ug_stage_row "$2" same same PASS
  else ug_live_look "$1" "$2" "$ug_root_work" || return 1; fi
}
ug_fail_step() {
  local step=$1 rc=${2:-1} before=${ug_root_work:+$ug_root_work/before}
  trap '' INT TERM HUP
  ug_takeback || true
  if [[ -n ${before:-} && -s $before ]]; then ug_live_look "$before" 'live side after take-back' "$ug_root_work" || true; fi
  if (( ug_prove )) && ((${#ug_rows[@]})); then ug_table; fi
  printf 'FAIL %s\n' "$step"
  return "$rc"
}
ug_signal() {
  local sig=$1 code=$2 look='live side after take-back' fail="FAIL ${ug_step_name:-signal}"
  trap '' INT TERM HUP
  if (( ${ug_in_remove_sync:-0} )); then
    printf '\nug-setup: stopped by %s, finishing the sync removal\n' "$sig" >&2
    ug_sync_remove_runtime || true
    look='live after remove'; fail='FAIL remove-sync'
  elif (( ${ug_in_remove:-0} )); then
    printf '\nug-setup: stopped by %s, finishing the removal\n' "$sig" >&2
    ug_remove_all || true
    look='live after remove'; fail='FAIL remove'
  else
    printf '\nug-setup: stopped by %s, taking back this run\n' "$sig" >&2
    ug_takeback || true
  fi
  if [[ -n $ug_root_work && -s $ug_root_work/before ]]; then ug_live_look "$ug_root_work/before" "$look" "$ug_root_work" || true; fi
  printf '%s\n' "$fail"
  exit "$code"
}
ug_table() {
  local row a b c d
  printf '%-20s %-44s %-44s %s\n' STEP EXPECTED REAL RESULT
  for row in ${ug_rows[@]+"${ug_rows[@]}"}; do
    IFS='|' read -r a b c d <<<"$row"
    printf '%-20s %-44s %-44s %s\n' "$a" "$b" "$c" "$d"
  done
}
ug_install_steps() {
  local kind value
  for kind in "${ug_kinds[@]}"; do
    value=$(ug_item_value "$kind")
    case $kind in folder) ug_step_name=account-folder ;; user) ug_step_name=account-user ;; home) ug_step_name=account-home ;; keys) ug_step_name=account-keys ;; sshfile) ug_step_name=ssh-file ;; groupmember) ug_step_name=ssh-group ;; pfconf|anchor) ug_step_name=firewall ;; pfloader|pfdaemon) ug_step_name=firewall-loader ;; stagegroup) ug_step_name=stage-group ;; stageuser) ug_step_name=stage-user ;; esac
    ug_record_add "$kind $value" || return 1
    if ! ug_item_exists "$kind" "$value"; then ug_made_add "$kind $value"; fi
    ug_item_make "$kind" "$value" || return 1
  done
  ug_step_name=firewall-loader
  ug_firewall_activate || return $?
}
ug_walls_step() { ug_step_name=walls; ug_walls_check; }
ug_ssh_login_proof() {
  local key priv rc out kg_rc kg_out pass=0 open=0 open_key='' open_reason='' sock=$cfg_ssh_auth_sock name=$cfg_name
  local -a opts=() senv=()
  for key in "${cfg_key_files[@]}"; do
    priv=${key%.pub}
    if [[ ! -f $priv || -L $priv ]]; then open=1; open_key=$priv; open_reason="no private key $priv beside the public key"; continue; fi
    kg_rc=0; kg_out=$(sudo -n -u "$cfg_owner" -H /usr/bin/ssh-keygen -y -P '' -f "$priv" 2>&1) || kg_rc=$?
    local needs=0
    if (( kg_rc != 0 )); then
      case $kg_out in *passphrase*|*Passphrase*|*PASSPHRASE*) needs=1 ;; *) ug_proof "ssh login" "login as $name from $cfg_owner with $priv" "failed: $kg_out" FAIL; bad=1; continue ;; esac
    fi
    opts=(-i "$priv" -o IdentitiesOnly=yes -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o ConnectTimeout=15)
    if [[ -n $sock ]]; then opts+=(-o "IdentityAgent=$sock");     senv=(/usr/bin/env SSH_AUTH_SOCK="$sock" HOME="$cfg_owner_home"); else senv=(); fi
    rc=0; out=$(sudo -n -u "$cfg_owner" -H ${senv[@]+"${senv[@]}"} /usr/bin/ssh -o BatchMode=yes "${opts[@]}" "$name@$ug_loopback" /usr/bin/true 2>&1) || rc=$?
    if (( rc == 0 )); then pass=1; ug_proof "ssh login" "login as $name from $cfg_owner with $priv (BatchMode)" "login ok" PASS; break; fi
    if (( needs )); then
      if ug_has_tty; then
        printf '  ssh login needs your passphrase for %s; type it once on this terminal:\n' "$priv" >&2
        local tin=/dev/null; ( : </dev/tty ) 2>/dev/null && tin=/dev/tty
        rc=0
        sudo -n -u "$cfg_owner" -H ${senv[@]+"${senv[@]}"} /usr/bin/ssh "${opts[@]}" "$name@$ug_loopback" /usr/bin/true <"$tin" >&2 || rc=$?
        if (( rc == 0 )); then pass=1; ug_proof "ssh login" "login as $name from $cfg_owner with $priv (typed passphrase)" "login ok" PASS; break; fi
        open=1; open_key=$priv; open_reason="interactive login failed"
      else
        open=1; open_key=$priv; open_reason="key needs a passphrase"
      fi
    fi
  done
  if (( pass )); then return 0; fi
  if (( open )); then
    local exact="ssh -i $open_key $name@localhost /usr/bin/true"
    ug_proof "ssh login" "login as $name from $cfg_owner with $open_key (BatchMode)" "open: $open_reason; run: $exact" OPEN
    ug_open_steps+=("ssh-login")
    return 0
  fi
  ug_proof "ssh login" "login as $name from $cfg_owner with the configured key (BatchMode)" "failed: ${out:-no answer}" FAIL
  return 1
}
ug_root_proof() {
  local name=$cfg_name home folder uid hidden pw pw_state shell group_real status bad=0 before_ssh current_ssh port_ok=0 port_real live_rules new_rules anchor_real stage_uid stage_gid stage_real fw_mode proof_anchor
  home=$(ug_home_path); folder=$(ug_folder_path)
  uid=$(ug_user_uid "$name"); hidden=$(ug_user_attr "$name" IsHidden); pw=$(ug_user_attr "$name" Password)
  case $pw in '*') pw_state=locked ;; '') pw_state=missing ;; *) pw_state=set ;; esac
  shell=$(ug_user_attr "$name" UserShell)
  status=FAIL; if [[ -n $uid && $uid != 0 && $hidden == 1 && $pw_state == locked && -n $shell && -d $home && $(ug_mode_of "$home") == 700 && -d $folder && $(ug_mode_of "$folder") == 755 ]]; then status=PASS; else bad=1; fi
  ug_proof "user" "standard, hidden, no usable password, home /Users/$name mode 700" \
    "uid=${uid:-none} hidden=${hidden:-none} password=$pw_state shell=${shell:-none} home_mode=$(ug_mode_of "$home" 2>/dev/null || printf none) folder_mode=$(ug_mode_of "$folder" 2>/dev/null || printf none)" "$status"
  group_real="primary_gid=$(ug_user_attr "$name" PrimaryGroupID)"
  status=FAIL; if ug_ssh_group_member "$name" && ! ug_is_admin "$name" && [[ $(ug_user_attr "$name" PrimaryGroupID) == 20 ]]; then status=PASS; else bad=1; fi
  ug_proof "groups" "staff and $ug_ssh_group, not admin" "$group_real ssh_group_member=$(ug_ssh_group_member "$name" && printf yes || printf no) admin=$(ug_is_admin "$name" && printf yes || printf no)" "$status"
  if (( ${cfg_sync:-0} )); then
    stage_uid=''; stage_gid=''
    if [[ -n $(ug_record_value stageuser 2>/dev/null || true) ]]; then read -r _ stage_uid stage_gid <<<"$(ug_record_value stageuser)"; fi
    stage_real="uid=${stage_uid:-none} gid=${stage_gid:-none} hidden=$(ug_user_attr "$ug_stage_name" IsHidden 2>/dev/null || true) password=$(ug_user_attr "$ug_stage_name" Password 2>/dev/null || true) shell=$(ug_user_attr "$ug_stage_name" UserShell 2>/dev/null || true) home=$(ug_user_attr "$ug_stage_name" NFSHomeDirectory 2>/dev/null || true)"
    status=FAIL; if [[ -n $stage_uid && -n $stage_gid ]] && ug_stage_user_check "$stage_uid" "$stage_gid"; then status=PASS; else bad=1; fi
    ug_proof "stage user" "staging user $ug_stage_name hidden, locked, shell /usr/bin/false, home /var/empty, own group, uid/gid >= 400, not admin or member" "$stage_real" "$status"
  fi
  local wuser wtarget wreal wstatus
  while IFS=$'\t' read -r wuser wtarget; do
    [[ -n $wuser ]] || continue
    if ! ug_user_runs "$wuser"; then wreal="not tested, no command runs as $wuser"; wstatus=FAIL; bad=1
    elif ug_user_can_list "$wuser" "$(ug_path "$wtarget")"; then wreal=open; wstatus=FAIL; bad=1; else wreal=refused; wstatus=PASS; fi
    ug_proof "wall $wuser" "cannot list $wtarget" "$wreal" "$wstatus"
  done < <(ug_wall_pairs)
  ug_ssh_login_proof || bad=1
  before_ssh=$(grep '^sshd ' "$ug_root_work/before" 2>/dev/null | LC_ALL=C sort)
  current_ssh=$(ug_ssh_settings_all "$(ug_sshd_config_path)" | LC_ALL=C sort)
  if [[ -n $before_ssh && $before_ssh == "$current_ssh" ]]; then status=PASS; else status=FAIL; bad=1; fi
  port_real=$(ssh-keyscan -T 5 "$ug_loopback" 2>/dev/null) || port_real=''
  [[ $port_real == *ssh-* && $port_real == *"$ug_loopback"* ]] && port_ok=1 || bad=1
  ug_proof "ssh other users" "owner $cfg_owner and $ug_live_user have the same ssh settings; port 22 answers" \
    "settings=$status port22=$( ((port_ok)) && printf answers || printf no-answer )" "$( [[ $status == PASS && $port_ok == 1 ]] && printf PASS || printf FAIL )"
  fw_mode=$(ug_firewall_policy_mode 2>/dev/null) || fw_mode=coexistence
  if [[ $fw_mode == production ]]; then proof_anchor=$ug_prod_anchor; else proof_anchor=$ug_anchor; fi
  live_rules=$(ug_pf_anchor_rules "$ug_live_anchor" 2>/dev/null) || live_rules=''
  new_rules=$(ug_pf_anchor_rules "$proof_anchor" 2>/dev/null) || new_rules=''
  if (( ug_prove )); then
    anchor_real="live=[${live_rules//$'\n'/; }] new=[${new_rules//$'\n'/; }]"
  else
    printf '  anchors side by side:\n'
    printf '    %-48s | %s\n' "$ug_live_anchor (live)" "$proof_anchor (new)"
    paste -d '|' <(printf '%s\n' "${live_rules:-(none)}") <(printf '%s\n' "${new_rules:-(none)}") | sed 's/^/    /'
    anchor_real="live_lines=$(printf '%s\n' "${live_rules:-(none)}" | wc -l | tr -d ' ') new_lines=$(printf '%s\n' "${new_rules:-(none)}" | wc -l | tr -d ' ')"
  fi
  if ug_firewall_start_check; then status=PASS; else status=FAIL; bad=1; fi
  if [[ $fw_mode == production ]]; then
    ug_proof "pf anchors" "live and production anchors shown side by side; production anchor rules match" "$anchor_real" "$status"
    if ug_firewall_prod_conf_check && ug_firewall_prod_loader_check && ug_firewall_prod_daemon_check; then status=PASS; else status=FAIL; bad=1; fi
    ug_proof "firewall loader" "protected pf-load-production and underground.firewall-production LaunchDaemon at boot and every 30 s" "protected" "$status"
  else
    ug_proof "pf anchors" "live and new anchors shown side by side; new anchor rules match" "$anchor_real" "$status"
    if ug_firewall_loader_check && ug_firewall_daemon_check; then status=PASS; else status=FAIL; bad=1; fi
    ug_proof "firewall loader" "protected pf-load and underground.firewall LaunchDaemon at boot and every 30 s" "protected" "$status"
  fi
  return "$bad"
}
ug_account_install_once() { local rc=0; ug_install_steps || rc=$?; (( rc == 0 )) || return "$rc"; ug_walls_step || return 1; }
ug_open_line() {
  ((${#ug_open_steps[@]})) || return 1
  local IFS=,
  printf 'OPEN %s\n' "${ug_open_steps[*]}"
}
ug_root_install() {
  local prove=${1:-0} sync_rc=1 install_rc=0
  ug_root_start || return 1
  ug_made=(); ug_record_all=(); ug_rows=(); ug_open_steps=(); ug_prove=$prove
  trap 'ug_signal INT 130' INT; trap 'ug_signal TERM 143' TERM; trap 'ug_signal HUP 143' HUP
  if (( prove )) && [[ -e $(ug_record_path) || -L $(ug_record_path) ]] && (( ! ${cfg_sync:-0} )); then
    printf 'ug-setup: %s: prove needs an empty install; run --remove first; %s\n' "$ug_what_unsafe" "$ug_todo_unsafe" >&2
    printf 'FAIL prove\n'; return "$ug_exit_unsafe"
  fi
  ug_root_preflight || return $?
  ug_stage_row check 'no refusal' 'ok' PASS
  ug_live_before || return 1
  ug_stage_row 'live before' 'readable' 'readable' PASS
  if (( prove )) && (( ${cfg_sync:-0} )); then
    ug_sync_prove_body "$ug_root_work/before"
    return $?
  fi
  ug_step_name=install
  if (( ${cfg_sync:-0} )); then
    if ! ug_sync_install_steps; then sync_rc=$(ug_sync_fail_rc); ug_fail_step "${ug_step_name:-install}" "$sync_rc"; return "$sync_rc"; fi
  else
    ug_record_snapshot_prior
    install_rc=0
    ug_account_install_once || install_rc=$?
    if (( install_rc != 0 )); then ug_fail_step "${ug_step_name:-install}" "$install_rc"; return "$install_rc"; fi
  fi
  ug_step_name=proof
  if ! ug_root_proof; then ug_fail_step proof; return 1; fi
  if (( ${cfg_sync:-0} )); then if ! ug_sync_proof; then ug_fail_step proof; return 1; fi; fi
  ug_step_name=live-compare
  if ! ug_root_look "$ug_root_work/before" 'live after install'; then ug_fail_step live-compare; return 1; fi
  if (( ! prove )); then
    if ug_open_line; then return "$ug_exit_open"; fi
    printf 'PASS\n'; return 0
  fi
  ug_step_name=remove
  if ! ug_remove_all; then ug_fail_step remove; return 1; fi
  ug_stage_row remove 'taken back' 'ok' PASS
  if ! ug_root_look "$ug_root_work/before" 'live after remove'; then ug_fail_step live-compare; return 1; fi
  ug_step_name=install-again
  ug_record_all=(); ug_made=()
  install_rc=0
  ug_account_install_once || install_rc=$?
  if (( install_rc != 0 )); then ug_fail_step "${ug_step_name:-install}" "$install_rc"; return "$install_rc"; fi
  if ! ug_root_look "$ug_root_work/before" 'live after second install'; then ug_fail_step live-compare; return 1; fi
  ug_table
  if ug_open_line; then return "$ug_exit_open"; fi
  printf 'PASS\n'; return 0
}
ug_in_remove=0
ug_root_remove() {
  local status=0 line
  ug_root_start || return 1
  ug_remove_prepare || status=$?
  if (( status != 0 )); then
    if (( status == 2 )); then printf 'ug-setup: %s: %s; %s\n' "$ug_what_refused" "$ug_record_error" "$ug_todo_refused" >&2; printf 'FAIL remove\n'; return "$ug_exit_refused"; fi
    printf 'ug-setup: %s: %s; %s\n' "$ug_what_unsafe" "$ug_record_error" "$ug_todo_unsafe" >&2; printf 'FAIL remove\n'; return "$ug_exit_unsafe"
  fi
  ug_live_before || return 1
  printf 'ug-setup remove will take back exactly what %s/record names:\n' "$(ug_folder_path)"
  for line in "${ug_record_all[@]}"; do ug_plan_line "$line"; done
  ug_in_remove=1
  trap 'ug_signal INT 130' INT; trap 'ug_signal TERM 143' TERM; trap 'ug_signal HUP 143' HUP
  if ! ug_remove_all; then ug_in_remove=0; printf 'FAIL remove\n'; return 1; fi
  ug_in_remove=0
  if ! ug_live_look "$ug_root_work/before" 'live after remove' "$ug_root_work"; then printf 'FAIL live-side\n'; return 1; fi
  printf 'PASS\n'; return 0
}
ug_repair_refusal() {
  local code=$1 detail=$2 w=ug_what_unsafe t=ug_todo_unsafe
  if (( code == 2 )); then w=ug_what_refused; t=ug_todo_refused; fi
  printf 'ug-setup: %s: %s; %s\n' "${!w}" "$detail" "${!t}" >&2
  printf 'FAIL repair\n'
  return "$code"
}
ug_repair_item() {
  local kind=$1 value reason
  value=$(ug_item_value "$kind") || return 1
  if ug_record_has "$kind $value" && ug_item_check "$kind" "$value" >/dev/null 2>&1; then
    return 0
  fi
  case $kind in
    home) reason="home $value does not match the installed account" ;;
    keys) reason="keys file $value does not match the installed account or config" ;;
    sshfile) reason="ssh file $value does not match the installed account" ;;
    groupmember) reason="user $value is not in $ug_ssh_group as the record says" ;;
    pfconf) reason="file $value does not match the installed account" ;;
    anchor) reason="anchor $value does not match the installed account" ;;
  esac
  ug_repair_refusal "$ug_exit_unsafe" "$reason"
}
ug_root_repair_firewall_loader() {
  local kind value logical p uid status=0 owner_home_dscl fw_mode label
  local -a missing=()
  ug_root_load_values || { printf 'FAIL values\n'; return 1; }
  (( ${cfg_sync:-0} == 0 )) || { ug_repair_refusal "$ug_exit_refused" 'repair-firewall-loader needs an account-only config without source'; return $?; }
  ug_root_make_work || { printf 'FAIL work\n'; return 1; }
  ug_record_all=(); ug_record_error=''; ug_made=(); ug_record_present=0
  [[ -e $(ug_record_path) || -L $(ug_record_path) ]] || { ug_repair_refusal "$ug_exit_refused" "account is not installed at $cfg_folder; run ug-setup once without source first"; return $?; }
  ug_record_load || { ug_repair_refusal "$ug_exit_unsafe" "$ug_record_error"; return $?; }
  ug_record_present=1
  owner_home_dscl=$(ug_user_attr "$cfg_owner" NFSHomeDirectory) || owner_home_dscl=''
  [[ $owner_home_dscl == "$cfg_owner_home" ]] || { ug_repair_refusal "$ug_exit_unsafe" "owner home $owner_home_dscl does not match config $cfg_owner_home"; return $?; }
  ug_folder_check "$cfg_folder" && ug_record_has "folder $cfg_folder" || { ug_repair_refusal "$ug_exit_unsafe" "folder $cfg_folder does not match the installed account"; return $?; }
  ug_user_exists "$cfg_name" || { ug_repair_refusal "$ug_exit_unsafe" "user $cfg_name is missing from the installed account"; return $?; }
  uid=$(ug_user_uid "$cfg_name") || uid=''
  [[ $uid =~ ^[0-9]+$ ]] && ug_record_has "user $cfg_name $uid" || { ug_repair_refusal "$ug_exit_unsafe" "user $cfg_name does not match the record or config"; return $?; }
  ug_item_check user "$cfg_name $uid" >/dev/null 2>&1 || { ug_repair_refusal "$ug_exit_unsafe" "user $cfg_name does not match the installed account"; return $?; }
  for kind in home keys sshfile groupmember; do
    ug_repair_item "$kind" || return $?
  done
  fw_mode=$(ug_firewall_policy_mode 2>/dev/null) || fw_mode=coexistence
  ug_repair_item pfconf || return $?
  ug_pf_status || status=$?
  if (( status == 1 )); then ug_repair_refusal "$ug_exit_unsafe" 'pf is disabled; restore the firewall before repair'; return $?; fi
  if (( status != 0 )); then ug_repair_refusal "$ug_exit_unsafe" 'cannot read pf status'; return $?; fi
  ug_repair_item anchor || return $?
  for kind in pfloader pfdaemon; do
    value=$(ug_item_value "$kind"); logical=$value; p=$(ug_path "$value")
    if [[ ! -e $p && ! -L $p ]]; then missing+=("$kind"); continue; fi
    [[ -f $p && ! -L $p ]] || { ug_repair_refusal "$ug_exit_unsafe" "file $logical is not a plain file"; return $?; }
    ug_record_has "$kind $value" || { ug_repair_refusal "$ug_exit_unsafe" "file $logical already exists and the record does not name it"; return $?; }
    ug_item_check "$kind" "$value" >/dev/null 2>&1 || { ug_repair_refusal "$ug_exit_unsafe" "file $logical exists but does not match the recorded firewall loader"; return $?; }
  done
  for label in "$ug_fw_prod_daemon_label" "$ug_fw_loader_label"; do
    launchctl print "system/$label" >/dev/null 2>&1 && { ug_repair_refusal "$ug_exit_unsafe" "LaunchDaemon $label is loaded; boot it out before repair"; return $?; }
  done
  for kind in ${missing[@]+"${missing[@]}"}; do
    case $kind in
      pfloader)
        if [[ $fw_mode == production ]]; then ug_firewall_render_prod_loader >/dev/null; else ug_firewall_render_loader >/dev/null; fi || { ug_repair_refusal "$ug_exit_unsafe" 'cannot render the protected firewall loader'; return $?; } ;;
      pfdaemon)
        ug_launchd_parent_ok || { ug_repair_refusal "$ug_exit_unsafe" 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write'; return $?; }
        if [[ $fw_mode == production ]]; then ug_firewall_render_prod_daemon >/dev/null; else ug_firewall_render_daemon >/dev/null; fi || { ug_repair_refusal "$ug_exit_unsafe" 'cannot render the firewall LaunchDaemon plist'; return $?; } ;;
    esac
  done
  (( ${#missing[@]} != 0 )) || { printf 'firewall loader is intact; nothing was changed\nPASS\n'; return 0; }
  ug_record_snapshot_prior
  ug_made=()
  for kind in "${missing[@]}"; do
    value=$(ug_item_value "$kind")
    if ug_record_has "$kind $value"; then
      ug_made+=("$kind $value")
    elif ! ug_record_add "$kind $value"; then
      printf 'cannot write the account record\n' >&2
      ug_fail_step repair; return 1
    fi
    if ! ug_item_make "$kind" "$value"; then
      ug_fail_step repair; return 1
    fi
  done
  printf 'repaired firewall loader: %s\nPASS\n' "${missing[*]}"
  return 0
}
ug_fw_conv_refusal() {
  local detail=$1 action=${2:-}
  if [[ -n $action ]]; then
    printf 'ug-setup: %s: %s; %s\n' "$ug_what_unsafe" "$detail" "$action" >&2
  else
    printf 'ug-setup: %s: %s; %s\n' "$ug_what_unsafe" "$detail" "$ug_todo_unsafe" >&2
  fi
  printf 'FAIL firewall-production\n'
  return "$ug_exit_unsafe"
}
ug_conv_test_stopped=0; ug_conv_test_cleared=0; ug_conv_prod_anchor=0
ug_conv_created_conf=0; ug_conv_created_loader=0; ug_conv_created_daemon=0
ug_conv_record_committed=0; ug_conv_empty_live=0
ug_fw_conv_rollback() {
  local ok=1 test_plist
  if (( ug_conv_test_cleared )); then
    if ug_firewall_load_for coexistence; then
      ug_conv_test_cleared=0
    else
      printf 'takeback: cannot restore test firewall anchor %s\n' "$ug_anchor" >&2
      ok=0
    fi
  fi
  if (( ug_conv_test_stopped )); then
    if launchctl print "system/$ug_fw_loader_label" >/dev/null 2>&1; then
      if ug_firewall_loaded_check_for coexistence; then
        ug_conv_test_stopped=0
      else
        printf 'takeback: the loaded test firewall LaunchDaemon does not match\n' >&2
        ok=0
      fi
    else
      test_plist=$(ug_fw_daemon_path)
      if launchctl bootstrap system "$test_plist" >/dev/null 2>&1 &&
        launchctl print "system/$ug_fw_loader_label" >/dev/null 2>&1 &&
        ug_firewall_loaded_check_for coexistence; then
        ug_conv_test_stopped=0
      else
        printf 'takeback: cannot restore test firewall LaunchDaemon %s\n' "$ug_fw_loader_label" >&2
        ok=0
      fi
    fi
  fi
  if (( ok )); then
    if launchctl print "system/$ug_fw_prod_daemon_label" >/dev/null 2>&1; then
      if ! ug_firewall_loaded_check_for production; then
        printf 'takeback: the loaded production LaunchDaemon does not match\n' >&2
        ok=0
      elif ! launchctl bootout "system/$ug_fw_prod_daemon_label" >/dev/null 2>&1; then
        printf 'takeback: cannot unload LaunchDaemon %s\n' "$ug_fw_prod_daemon_label" >&2
        ok=0
      elif launchctl print "system/$ug_fw_prod_daemon_label" >/dev/null 2>&1; then
        printf 'takeback: LaunchDaemon %s is still loaded after bootout\n' "$ug_fw_prod_daemon_label" >&2
        ok=0
      fi
    fi
  fi
  if (( ok )) && (( ug_conv_prod_anchor )); then
    if ug_firewall_clear_for production; then ug_conv_prod_anchor=0
    else printf 'takeback: cannot clear production firewall anchor %s\n' "$ug_prod_anchor" >&2; ok=0
    fi
  fi
  if (( ok )); then
    if (( ug_conv_created_loader )); then ug_rm_exact "$(ug_fw_prod_loader_path)" || ok=0; (( ok )) && ug_conv_created_loader=0; fi
    if (( ok )) && (( ug_conv_created_daemon )); then ug_rm_exact "$(ug_fw_prod_daemon_path)" || ok=0; (( ok )) && ug_conv_created_daemon=0; fi
    if (( ok )) && (( ug_conv_created_conf )); then ug_rm_exact "$(ug_fw_prod_conf_path)" || ok=0; (( ok )) && ug_conv_created_conf=0; fi
  fi
  if (( ok )); then
    printf 'taken back: production firewall; test firewall restored\n'
    return 0
  fi
  printf 'takeback: cannot restore the full test firewall; production protection was kept\n' >&2
  return 1
}
ug_fw_conv_signal() {
  local sig=$1 code=$2
  trap '' INT TERM HUP
  printf '\nug-setup: stopped by %s\n' "$sig" >&2
  if (( ug_conv_record_committed )); then
    printf 'ug-setup: production firewall is active and recorded\n' >&2
  else
    ug_fw_conv_rollback || true
  fi
  printf 'FAIL firewall-production\n'
  exit "$code"
}
ug_fw_conv_record_commit() {
  local line kind inserted=0
  local -a prod out old
  prod=("pfconf $cfg_folder/$ug_prod_conf_name" "anchor $ug_prod_anchor" "pfloader $(ug_fw_prod_loader_logical)" "pfdaemon $(ug_fw_prod_daemon_logical)")
  out=(); old=(${ug_record_all[@]+"${ug_record_all[@]}"})
  for line in "${prod[@]}"; do ug_record_valid "$line" || return 1; done
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    kind=${line%% *}
    case $kind in
      pfconf|anchor|pfloader|pfdaemon)
        if (( inserted == 0 )); then out+=("${prod[@]}"); inserted=1; fi
        continue ;;
    esac
    out+=("$line")
  done
  (( inserted )) || out+=("${prod[@]}")
  ug_record_all=(${out[@]+"${out[@]}"})
  if ! ug_record_write; then ug_record_all=(${old[@]+"${old[@]}"}); return 1; fi
  return 0
}
ug_fw_conv_remove_test_files() {
  ug_firewall_check_conf && ug_firewall_loader_check && ug_firewall_daemon_check || return 1
  ug_rm_exact "$(ug_pf_conf_path)" || return 1
  ug_rm_exact "$(ug_fw_loader_path)" || return 1
  ug_rm_exact "$(ug_fw_daemon_path)" || return 1
  [[ ! -e $(ug_pf_conf_path) && ! -L $(ug_pf_conf_path) ]] || return 1
  [[ ! -e $(ug_fw_loader_path) && ! -L $(ug_fw_loader_path) ]] || return 1
  [[ ! -e $(ug_fw_daemon_path) && ! -L $(ug_fw_daemon_path) ]] || return 1
  return 0
}
ug_root_firewall_production() {
  local line kind status=0 boot_error live_rules prod_rules anchors='' conflict=''
  local test_count=0 prod_count=0 uid='' owner_home_dscl='' act_rc=0 gate_rc=0
  local -a test_lines prod_lines saved_record
  ug_root_start || return 1
  ug_conv_test_stopped=0; ug_conv_test_cleared=0; ug_conv_prod_anchor=0
  ug_conv_created_conf=0; ug_conv_created_loader=0; ug_conv_created_daemon=0
  ug_conv_record_committed=0; ug_conv_empty_live=0
  ug_record_all=(); ug_record_error=''; ug_record_present=0; ug_made=(); ug_prove=0
  [[ -e $(ug_record_path) || -L $(ug_record_path) ]] || { ug_fw_conv_refusal "account is not installed at $cfg_folder" "run ug-setup once first"; return $?; }
  ug_record_load || { ug_fw_conv_refusal "$ug_record_error" "repair the record first"; return $?; }
  ug_record_present=1
  [[ -d $(ug_folder_path) && ! -L $(ug_folder_path) ]] || { ug_fw_conv_refusal "folder $cfg_folder is not a plain folder" "restore the account folder first; nothing was changed"; return $?; }
  ug_record_has "folder $cfg_folder" || { ug_fw_conv_refusal "record does not name folder $cfg_folder" "use the matching host.yml; nothing was changed"; return $?; }
  ug_user_exists "$cfg_name" || { ug_fw_conv_refusal "user $cfg_name is missing from the installed account" "restore the account user first; nothing was changed"; return $?; }
  uid=$(ug_user_uid "$cfg_name") || uid=''
  [[ $uid =~ ^[0-9]+$ ]] && ug_record_has "user $cfg_name $uid" || { ug_fw_conv_refusal "user $cfg_name does not match the record or config" "use the matching host.yml; nothing was changed"; return $?; }
  owner_home_dscl=$(ug_user_attr "$cfg_owner" NFSHomeDirectory) || owner_home_dscl=''
  [[ $owner_home_dscl == "$cfg_owner_home" ]] || { ug_fw_conv_refusal "owner home $owner_home_dscl does not match config $cfg_owner_home" "use the matching host.yml; nothing was changed"; return $?; }
  for kind in home keys sshfile groupmember; do
    ug_record_value "$kind" >/dev/null 2>&1 || { ug_fw_conv_refusal "record does not name the installed account item $kind" "use the matching host.yml; nothing was changed"; return $?; }
  done
  ug_pf_status || status=$?
  if (( status == 1 )); then ug_fw_conv_refusal "pf is disabled; the firewall is off, so production cannot be activated" "enable pf first; nothing was changed"; return $?; fi
  if (( status != 0 )); then ug_fw_conv_refusal "cannot read pf status" "check pfctl and retry; nothing was changed"; return $?; fi
  anchors=$(ug_pf_anchors) || { ug_fw_conv_refusal "cannot read pf anchors" "check pfctl and retry; nothing was changed"; return $?; }
  live_rules=$(ug_pf_anchor_rules "$ug_live_anchor") || { ug_fw_conv_refusal "cannot read anchor $ug_live_anchor" "check pfctl and retry; nothing was changed"; return $?; }
  live_rules=$(printf '%s\n' "$live_rules" | sed '/^[[:space:]]*$/d')
  if [[ -n $live_rules ]]; then
    ug_fw_conv_refusal "live anchor $ug_live_anchor still holds rules" "stop com.underground.agent-pf and flush it first: sudo launchctl bootout system/com.underground.agent-pf && sudo pfctl -a $ug_live_anchor -F rules; then run ug-setup --config <host.yml> --firewall-production again"
    return $?
  fi
  if printf '%s\n' "$anchors" | grep -qxF -- "$ug_live_anchor"; then ug_conv_empty_live=1; else ug_conv_empty_live=0; fi
  test_lines=("pfconf $cfg_folder/pf.conf" "anchor $ug_anchor" "pfloader $(ug_fw_loader_logical)" "pfdaemon $(ug_fw_daemon_logical)")
  prod_lines=("pfconf $cfg_folder/$ug_prod_conf_name" "anchor $ug_prod_anchor" "pfloader $(ug_fw_prod_loader_logical)" "pfdaemon $(ug_fw_prod_daemon_logical)")
  for line in "${test_lines[@]}"; do if ug_record_has "$line"; then test_count=$((test_count + 1)); fi; done
  for line in "${prod_lines[@]}"; do if ug_record_has "$line"; then prod_count=$((prod_count + 1)); fi; done
  if (( prod_count == 4 && test_count == 0 )); then
    ug_firewall_prod_conf_check || { ug_fw_conv_refusal "production firewall config $(ug_fw_prod_conf_logical) does not match the protected rules" "restore the production firewall config first; nothing was changed"; return $?; }
    ug_firewall_prod_loader_check || { ug_fw_conv_refusal "production firewall loader $(ug_fw_prod_loader_logical) does not match the protected template" "restore the production firewall loader first; nothing was changed"; return $?; }
    ug_firewall_prod_daemon_check || { ug_fw_conv_refusal "production firewall LaunchDaemon $(ug_fw_prod_daemon_logical) does not match the protected plist" "restore the production firewall LaunchDaemon first; nothing was changed"; return $?; }
    ug_firewall_prod_loaded_check || { ug_fw_conv_refusal "LaunchDaemon $ug_fw_prod_daemon_label is not loaded or does not match the protected firewall loader and plist" "restore the production firewall daemon first; nothing was changed"; return $?; }
    boot_error=$(ug_firewall_system_daemon_boot_check "$ug_fw_prod_daemon_label") || { ug_fw_conv_refusal "${boot_error:-LaunchDaemon $ug_fw_prod_daemon_label enablement is unreadable}" "fix LaunchDaemon enablement first; nothing was changed"; return $?; }
    if ! conflict=$(ug_firewall_prod_coexist_check 2>&1); then
      ug_fw_conv_refusal "production firewall anchor conflict: ${conflict:-unknown}" "remove the conflicting anchor first; nothing was changed"; return $?
    fi
    ug_firewall_prod_verify_rules || { ug_fw_conv_refusal "production firewall anchor $ug_prod_anchor does not match the protected rules" "restore the production firewall anchor first; nothing was changed"; return $?; }
    printf 'firewall is already production; nothing was changed\nPASS\n'
    return 0
  fi
  if (( test_count != 4 || prod_count != 0 )); then
    ug_fw_conv_refusal "record firewall lines are not a complete coexistence or production policy" "repair the firewall record first; nothing was changed"; return $?
  fi
  ug_firewall_check_conf || { ug_fw_conv_refusal "test firewall config $cfg_folder/pf.conf does not match the protected test rules" "restore the test firewall files first; nothing was changed"; return $?; }
  ug_firewall_loader_check || { ug_fw_conv_refusal "test firewall loader $cfg_folder/pf-load does not match the protected template" "restore the test firewall files first; nothing was changed"; return $?; }
  ug_firewall_daemon_check || { ug_fw_conv_refusal "test firewall LaunchDaemon /Library/LaunchDaemons/underground.firewall.plist does not match the protected plist" "restore the test firewall files first; nothing was changed"; return $?; }
  ug_firewall_verify || { ug_fw_conv_refusal "test firewall anchor $ug_anchor does not match the installed rules" "restore the test firewall anchor first; nothing was changed"; return $?; }
  ug_firewall_loaded_check || { ug_fw_conv_refusal "LaunchDaemon $ug_fw_loader_label is not loaded or does not match the protected firewall loader and plist" "restore the test firewall daemon first; nothing was changed"; return $?; }
  boot_error=$(ug_firewall_system_daemon_boot_check "$ug_fw_loader_label") || { ug_fw_conv_refusal "${boot_error:-LaunchDaemon $ug_fw_loader_label enablement is unreadable}" "fix test LaunchDaemon enablement first; nothing was changed"; return $?; }
  if [[ -e $(ug_fw_prod_conf_path) || -L $(ug_fw_prod_conf_path) ]]; then
    ug_firewall_prod_conf_check || { ug_fw_conv_refusal "production firewall config $(ug_fw_prod_conf_logical) exists but does not match the protected rules" "remove or restore it first; nothing was changed"; return $?; }
  fi
  if [[ -e $(ug_fw_prod_loader_path) || -L $(ug_fw_prod_loader_path) ]]; then
    ug_firewall_prod_loader_check || { ug_fw_conv_refusal "production firewall loader $(ug_fw_prod_loader_logical) exists but does not match the protected template" "remove or restore it first; nothing was changed"; return $?; }
  fi
  if [[ -e $(ug_fw_prod_daemon_path) || -L $(ug_fw_prod_daemon_path) ]]; then
    ug_firewall_prod_daemon_check || { ug_fw_conv_refusal "production firewall LaunchDaemon $(ug_fw_prod_daemon_logical) exists but does not match the protected plist" "remove or restore it first; nothing was changed"; return $?; }
  fi
  if launchctl print "system/$ug_fw_prod_daemon_label" >/dev/null 2>&1; then
    ug_fw_conv_refusal "LaunchDaemon $ug_fw_prod_daemon_label is loaded while the test firewall policy is recorded" "boot it out or finish the conversion first; nothing was changed"; return $?
  fi
  prod_rules=$(ug_pf_anchor_rules "$ug_prod_anchor") || { ug_fw_conv_refusal "cannot read anchor $ug_prod_anchor" "check pfctl and retry; nothing was changed"; return $?; }
  prod_rules=$(printf '%s\n' "$prod_rules" | sed '/^[[:space:]]*$/d')
  if [[ -n $prod_rules ]]; then
    ug_firewall_prod_verify_rules || { ug_fw_conv_refusal "production firewall anchor $ug_prod_anchor holds different rules" "remove or restore the production anchor first; nothing was changed"; return $?; }
  fi
  trap 'ug_fw_conv_signal INT 130' INT
  trap 'ug_fw_conv_signal TERM 143' TERM
  trap 'ug_fw_conv_signal HUP 143' HUP
  if (( ug_conv_empty_live )); then
    if ! ug_firewall_empty_load "$ug_live_anchor"; then
      trap - INT TERM HUP
      ug_fw_conv_refusal "empty live anchor $ug_live_anchor cannot be cleared" "stop com.underground.agent-pf first; nothing was changed"; return $?
    fi
  fi
  [[ -e $(ug_fw_prod_conf_path) || -L $(ug_fw_prod_conf_path) ]] || ug_conv_created_conf=1
  [[ -e $(ug_fw_prod_loader_path) || -L $(ug_fw_prod_loader_path) ]] || ug_conv_created_loader=1
  [[ -e $(ug_fw_prod_daemon_path) || -L $(ug_fw_prod_daemon_path) ]] || ug_conv_created_daemon=1
  if (( ug_conv_created_conf )); then
    if ! ug_firewall_prod_conf_write; then
      ug_fw_conv_rollback || true
      ug_fw_conv_refusal "cannot write production firewall config $(ug_fw_prod_conf_logical)" "the test firewall is in place; check the folder and retry"
      return $?
    fi
  fi
  if (( ug_conv_created_loader )); then
    if ! ug_firewall_prod_loader_write; then
      ug_fw_conv_rollback || true
      ug_fw_conv_refusal "cannot write production firewall loader $(ug_fw_prod_loader_logical)" "the test firewall is in place; check the folder and retry"
      return $?
    fi
  fi
  if (( ug_conv_created_daemon )); then
    if ! ug_firewall_daemon_write_for production; then
      ug_fw_conv_rollback || true
      ug_fw_conv_refusal "cannot write production firewall LaunchDaemon plist" "the test firewall is in place; check /Library/LaunchDaemons and retry"
      return $?
    fi
  fi
  if [[ -z $prod_rules ]]; then
    ug_conv_prod_anchor=1
    if ! ug_firewall_load_for production; then
      ug_fw_conv_rollback || true
      ug_fw_conv_refusal "cannot load production firewall anchor $ug_prod_anchor" "the test firewall is in place; fix pfctl and retry"
      return $?
    fi
  fi
  ug_conv_test_stopped=1
  if ! ug_firewall_daemon_stop_for coexistence; then
    ug_fw_conv_rollback || true
    ug_fw_conv_refusal "cannot stop the test firewall daemon $ug_fw_loader_label" "the test firewall is in place; fix launchd and retry"
    return $?
  fi
  ug_conv_test_cleared=1
  if ! ug_firewall_clear_for coexistence; then
    ug_fw_conv_rollback || true
    ug_fw_conv_refusal "cannot clear the test firewall anchor $ug_anchor" "the test firewall is in place; fix pfctl and retry"
    return $?
  fi
  ug_firewall_activate production || act_rc=$?
  if (( act_rc != 0 )); then
    ug_fw_conv_rollback || true
    printf 'FAIL firewall-production\n'
    return "$act_rc"
  fi
  ug_firewall_start_check_for production || gate_rc=$?
  if (( gate_rc != 0 )); then
    ug_fw_conv_rollback || true
    printf 'FAIL firewall-production\n'
    return "$gate_rc"
  fi
  saved_record=(${ug_record_all[@]+"${ug_record_all[@]}"})
  if ! ug_fw_conv_record_commit; then
    ug_record_all=(${saved_record[@]+"${saved_record[@]}"})
    ug_fw_conv_rollback || true
    ug_fw_conv_refusal "cannot write the account record for the production firewall" "the test firewall is in place; fix $cfg_folder/record and retry"
    return $?
  fi
  ug_conv_record_committed=1
  if ! ug_fw_conv_remove_test_files; then
    trap - INT TERM HUP
    printf 'ug-setup: %s: production firewall is active and recorded but the test firewall files could not be removed cleanly; %s\n' "$ug_what_unsafe" "remove the remaining test firewall files in $cfg_folder and /Library/LaunchDaemons by hand" >&2
    printf 'FAIL firewall-production\n'
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_start_check; then
    trap - INT TERM HUP
    printf 'FAIL firewall-production\n'
    return "$ug_exit_unsafe"
  fi
  trap - INT TERM HUP
  printf 'firewall converted to production\nPASS\n'
  return 0
}
# The root part holds the lock on open file 9 until it ends, also when the terminal of the owner is gone.
# Only root can write in this folder; mode 600 keeps other users from taking the lock.
ug_root_lock() {
  local lock; lock=$(ug_path /private/var/run/ug-setup-second.lock)
  umask 077
  exec 9>>"$lock" || { printf 'FAIL lock\n'; ug_stop ug-setup crashed "cannot open $lock"; }
  umask 022
  /usr/bin/ruby -e 'exit(File.for_fd(9).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' && return 0
  printf 'FAIL lock\n'; ug_stop ug-setup busy 'another ug-setup run is still active; nothing was changed'
}
ug_root_main() {
  case ${1:-} in install|prove|remove|remove-sync|repair-firewall-loader|firewall-production) ug_root_lock ;; esac
  case ${1:-} in
    install) ug_root_install 0 ;;
    prove) ug_root_install 1 ;;
    remove) ug_root_remove ;;
    remove-sync) ug_sync_root_remove_sync ;;
    repair-firewall-loader) ug_root_repair_firewall_loader ;;
    firewall-production) ug_root_firewall_production ;;
    *) printf 'usage: ug-setup-root DIR install|prove|remove|remove-sync|repair-firewall-loader|firewall-production\n' >&2; return 64 ;;
  esac
}
