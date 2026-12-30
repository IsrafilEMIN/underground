# shellcheck shell=bash
ug_kinds=(folder user home keys sshfile groupmember pfconf anchor)
ug_kinds+=(pfloader pfdaemon)
ug_plan_items=(); ug_plan_refusals=(); ug_record_all=(); ug_made=(); ug_record_error=''
ug_record_prior_set=0; ug_record_prior_had=0; ug_record_prior_lines=()
ug_refuse() {
  local e="$1|$2" old
  for old in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do [[ $old == "$e" ]] && return 0; done
  ug_plan_refusals+=("$e")
}
ug_item_rows=()
ug_item_row_add() { ug_item_rows+=("$1|$2|$3|$4|$5|$6|$7|$8|$9"); }
ug_item_field() {
  local kind=$1 n=$2 line i=1
  for line in ${ug_item_rows[@]+"${ug_item_rows[@]}"}; do
    [[ $line == "$kind|"* ]] || continue
    while (( i < n )); do line=${line#*|}; i=$((i + 1)); done
    printf '%s\n' "${line%%|*}"
    return 0
  done
  return 1
}
ug_item_value() {
  local kind=$1 fn
  fn=$(ug_item_field "$kind" 2) || return 1
  [[ $fn == - ]] && return 1
  "$fn" "$kind"
}
ug_item_path() {
  local kind=$1 fn
  fn=$(ug_item_field "$kind" 3) || return 1
  [[ $fn == - ]] && return 1
  "$fn" "$kind"
}
ug_item_owner() {
  local kind=$1 fn
  fn=$(ug_item_field "$kind" 4) || return 1
  [[ $fn == - ]] && return 1
  "$fn" "$kind"
}
ug_item_value_folder() { printf '%s\n' "$cfg_folder"; }
ug_item_value_sshfile() { printf '%s\n' "$ug_ssh_file_logical"; }
ug_item_value_groupmember() { printf '%s\n' "$cfg_name"; }
ug_item_value_user() {
  if ug_user_exists "$cfg_name"; then printf '%s %s\n' "$cfg_name" "$(ug_user_uid "$cfg_name")"; else printf '%s %s\n' "$cfg_name" "$(ug_next_uid)"; fi
}
ug_item_value_stagegroup() {
  local v
  v=$(ug_record_value stagegroup 2>/dev/null) && { printf '%s\n' "$v"; return 0; }
  if ug_group_exists "$ug_stage_name"; then printf '%s %s\n' "$ug_stage_name" "$(ug_group_primary_gid "$ug_stage_name")"; return 0; fi
  printf '%s %s\n' "$ug_stage_name" "$(ug_next_gid)"
}
ug_item_value_stageuser() {
  local v sg sgid
  v=$(ug_record_value stageuser 2>/dev/null) && { printf '%s\n' "$v"; return 0; }
  if ug_user_exists "$ug_stage_name"; then printf '%s %s %s\n' "$ug_stage_name" "$(ug_user_uid "$ug_stage_name")" "$(ug_user_attr "$ug_stage_name" PrimaryGroupID)"; return 0; fi
  sgid=''; sg=$(ug_record_value stagegroup 2>/dev/null) || sg=''
  if [[ -n $sg ]]; then sgid=${sg##* }; elif ug_group_exists "$ug_stage_name"; then sgid=$(ug_group_primary_gid "$ug_stage_name"); else sgid=$(ug_next_gid); fi
  printf '%s %s %s\n' "$ug_stage_name" "$(ug_next_uid)" "$sgid"
}
ug_owner_root() { printf 'root:wheel\n'; }
ug_owner_owner_staff() { printf '%s:staff\n' "$cfg_owner"; }
ug_owner_account_staff() { printf '%s:staff\n' "$cfg_name"; }
ug_owner_trusted_wheel() { printf '%s:wheel\n' "$ug_trusted_owner"; }
ug_owner_syncagent() { if ug_sync_boot_mode; then printf '%s:wheel\n' "$ug_trusted_owner"; else printf '%s:staff\n' "$cfg_owner"; fi; }
ug_item_plan() {
  local k=$1 v=$2
  case $k in
    folder) printf 'create folder %s (root, mode 755) with authorized_keys/%s (%s public key(s))\n' "$v" "$cfg_name" "${#cfg_key_lines[@]}" ;;
    user) printf 'create user %s (standard, hidden, no usable password, home /Users/%s mode 700)\n' "$cfg_name" "$cfg_name" ;;
    home) printf 'create home %s mode 700\n' "$v" ;;
    keys) printf 'write %s from the owner public keys\n' "$v" ;;
    sshfile) printf 'write %s (Match User %s, closed by Match all)\n' "$v" "$cfg_name" ;;
    groupmember) printf 'add %s to %s\n' "$v" "$ug_ssh_group" ;;
    pfconf) if [[ $v == "$cfg_folder/$ug_prod_conf_name" ]]; then printf 'write %s (SSH TCP 22, Tern UDP 8377, HTTPS TCP 443 from and to the tailnet, block the rest)\n' "$v"; else printf 'write %s (UDP %s from and to the tailnet, block the rest)\n' "$v" "$ug_pf_port"; fi ;;
    anchor) if [[ $v == "$ug_prod_anchor" ]]; then printf 'load pf anchor %s and keep it restored by the production loader\n' "$v"; else printf 'load pf anchor %s and keep it restored by the protected loader\n' "$v"; fi ;;
    pfloader) if [[ $v == "$(ug_fw_prod_loader_logical)" ]]; then printf 'install production firewall loader %s (root, mode 555, restores and verifies %s at boot and every 30 s)\n' "$v" "$ug_prod_anchor"; else printf 'install firewall loader %s (root, mode 555, restores and verifies %s at boot and every 30 s)\n' "$v" "$ug_anchor"; fi ;;
    pfdaemon) printf 'install LaunchDaemon %s (root, RunAtLoad, StartInterval 30, bootstrapped and kickstarted in the system domain)\n' "$v" ;;
    stagegroup) set -- $v; printf 'create staging group %s (gid %s, no members)\n' "$1" "$2" ;;
    stageuser) set -- $v; printf 'create staging user %s (uid %s, group %s, shell /usr/bin/false, home /var/empty, hidden, locked, no admin)\n' "$1" "$2" "$3" ;;
    syncowner) printf 'create or keep owner data folder %s (owner, mode 700)\n' "$(ug_sync_owner_dir_logical)" ;;
    syncconfig) printf 'create or keep store folder %s (owner, mode 755)\n' "$(ug_sync_store_logical)" ;;
    syncstatus) printf 'create or keep status folder %s (owner, mode 755)\n' "$(ug_sync_status_logical)" ;;
    synchost) printf 'write %s (owner, mode 600, normalized host settings)\n' "$(ug_sync_host_logical)" ;;
    syncbin) printf 'install commands under %s (root-owned, mode 555): %s\n' "$(ug_sync_bin_logical)" "${ug_sync_commands[*]}" ;;
    synclib) printf 'install libraries under %s (root-owned, mode 444): %s, known_hosts\n' "$(ug_sync_lib_logical)" "${ug_sync_libs[*]}" ;;
    syncagent)
      if ug_sync_boot_mode; then
        printf 'install LaunchDaemon underground.sources in system running as %s (every %s s, --config %s, log %s)\n' "$cfg_owner" "${cfg_every:-60}" "$(ug_sync_host_logical)" "$(ug_sync_system_log_logical)"
      else
        printf 'install LaunchAgent underground.sources for %s (every %s s, --config %s)\n' "$cfg_owner" "${cfg_every:-60}" "$(ug_sync_host_logical)"
      fi ;;
    toolswish) printf 'create or keep wish folder %s (owner, mode 755)\n' "$(ug_tools_wish_logical)" ;;
    toolstools) printf 'create or keep tool store %s (root, mode 755)\n' "$(ug_tools_store_logical)" ;;
    toolslog) printf 'create or keep tools log folder %s (root, mode 755)\n' "$(ug_tools_logs_logical)" ;;
    toolsdaemon) printf 'install LaunchDaemon %s (root, every 30 s, --root %s)\n' "$ug_tools_daemon_label" "$cfg_folder" ;;
  esac
}
ug_item_make() {
  local kind=$1 value=$2 fn
  fn=$(ug_item_field "$kind" 6) || return 1
  [[ $fn == - ]] && return 1
  "$fn" "$value" "$kind"
}
ug_item_undo() {
  local kind=$1 value=${2:-} fn
  fn=$(ug_item_field "$kind" 8) || return 1
  [[ $fn == - ]] && return 1
  "$fn" "$value" "$kind"
}
ug_item_exists() {
  local kind=$1 value=$2 fn path
  fn=$(ug_item_field "$kind" 9) || return 1
  if [[ $fn != - ]]; then "$fn" "$value" "$kind"; return $?; fi
  path=$(ug_item_path "$kind") || return 1
  [[ -e $path || -L $path ]]
}
ug_item_check() {
  local kind=$1 value=$2 fn
  fn=$(ug_item_field "$kind" 7) || return 1
  [[ $fn == - ]] && return 1
  "$fn" "$value" "$kind"
}
ug_item_user_make() { set -- $1; ug_user_make "$1" "$2" && ug_user_visible "$1" "$2"; }
ug_item_user_check() { set -- $1; ug_user_check "$1" "$2"; }
ug_item_user_undo() { set -- $1; ug_user_undo "$1" "${2:-}"; }
ug_item_user_exists() { ug_user_exists "${1%% *}"; }
ug_item_home_check() { local h; h=$(ug_home_path); [[ -d $h && ! -L $h && $(ug_mode_of "$h") == 700 ]]; }
ug_item_sshfile_make() { ug_ssh_make "$ug_root_work"; }
ug_item_groupmember_make() { ug_ssh_group_add "$1" && ug_flush_users; }
ug_item_stagegroup_make() { set -- $1; ug_stage_group_make "$2"; }
ug_item_stagegroup_check() { set -- $1; ug_stage_group_check "$2"; }
ug_item_stagegroup_undo() { set -- $1; ug_stage_group_undo "$2"; }
ug_item_stagegroup_exists() { ug_group_exists "$ug_stage_name"; }
ug_item_stageuser_make() { set -- $1; ug_stage_user_make "$2" "$3"; }
ug_item_stageuser_check() { set -- $1; ug_stage_user_check "$2" "$3"; }
ug_item_stageuser_undo() { set -- $1; ug_stage_user_undo "$2" "$3"; }
ug_item_stageuser_exists() { ug_user_exists "$ug_stage_name"; }
ug_item_pfconf_make() { if [[ $1 == "$cfg_folder/$ug_prod_conf_name" ]]; then ug_firewall_prod_conf_write; else ug_firewall_write_conf; fi; }
ug_item_pfconf_check() { if [[ $1 == "$cfg_folder/$ug_prod_conf_name" ]]; then ug_firewall_prod_conf_check; else ug_firewall_check_conf; fi; }
ug_item_pfconf_undo() { if [[ $1 == "$cfg_folder/$ug_prod_conf_name" ]]; then ug_firewall_prod_conf_undo; else ug_firewall_conf_undo; fi; }
ug_item_anchor_make() { if [[ $1 == "$ug_prod_anchor" ]]; then ug_firewall_prod_make; else ug_firewall_make; fi; }
ug_item_anchor_check() { if [[ $1 == "$ug_prod_anchor" ]]; then ug_firewall_prod_verify_rules; else ug_firewall_verify; fi; }
ug_item_anchor_undo() { if [[ $1 == "$ug_prod_anchor" ]]; then ug_firewall_prod_clear; else ug_firewall_clear; fi; }
ug_item_anchor_exists() { [[ -n $(ug_pf_anchor_rules "$1" 2>/dev/null) ]]; }
ug_item_pfloader_make() { if [[ $1 == "$(ug_fw_prod_loader_logical)" ]]; then ug_firewall_prod_loader_write; else ug_firewall_loader_write; fi; }
ug_item_pfloader_check() { if [[ $1 == "$(ug_fw_prod_loader_logical)" ]]; then ug_firewall_prod_loader_check; else ug_firewall_loader_check; fi; }
ug_item_pfloader_undo() { if [[ $1 == "$(ug_fw_prod_loader_logical)" ]]; then ug_firewall_prod_loader_undo; else ug_firewall_loader_undo; fi; }
ug_item_pfdaemon_make() { if [[ $1 == "$(ug_fw_prod_daemon_logical)" ]]; then ug_firewall_prod_daemon_write; else ug_firewall_daemon_write; fi; }
ug_item_pfdaemon_check() { if [[ $1 == "$(ug_fw_prod_daemon_logical)" ]]; then ug_firewall_prod_daemon_check; else ug_firewall_daemon_check; fi; }
ug_item_pfdaemon_undo() { if [[ $1 == "$(ug_fw_prod_daemon_logical)" ]]; then ug_firewall_prod_daemon_undo; else ug_firewall_daemon_undo; fi; }
ug_item_dir_make() {
  local kind=$2 path owner mode
  path=$(ug_item_path "$kind") || return 1
  owner=$(ug_item_owner "$kind") || return 1
  mode=$(ug_item_field "$kind" 5) || return 1
  ug_sync_make_dir "$path" "$owner" "$mode"
}
ug_item_dir_check() {
  local kind=$2 path owner mode
  path=$(ug_item_path "$kind") || return 1
  owner=$(ug_item_owner "$kind") || return 1
  mode=$(ug_item_field "$kind" 5) || return 1
  ug_sync_dir_is "$path" "${owner%%:*}" "$mode"
}
ug_item_dir_undo() {
  local value=$1 kind=$2 path
  path=$(ug_item_path "$kind") || return 1
  if [[ -e $path || -L $path ]]; then
    if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_dir_created "$path"; then return 0; fi
    [[ -d $path && ! -L $path ]] || return 1
    rmdir -- "$path" 2>/dev/null || { printf 'retained data stays in %s\n' "$value" >&2; return 1; }
  fi
}
ug_item_dir_exists() { local p; p=$(ug_item_path "$2") || return 1; [[ -d $p && ! -L $p ]]; }
ug_item_row_add folder ug_item_value_folder ug_folder_path ug_owner_root 755 ug_folder_make ug_folder_check ug_folder_undo ug_item_dir_exists
ug_item_row_add user ug_item_value_user - - - ug_item_user_make ug_item_user_check ug_item_user_undo ug_item_user_exists
ug_item_row_add home ug_home_logical ug_home_path ug_owner_account_staff 700 ug_home_make ug_item_home_check ug_home_undo ug_item_dir_exists
ug_item_row_add keys ug_keys_file_logical ug_keys_file_path ug_owner_root 444 ug_keys_make ug_keys_check ug_keys_undo -
ug_item_row_add sshfile ug_item_value_sshfile ug_ssh_file_path ug_owner_root 444 ug_item_sshfile_make ug_ssh_check ug_ssh_undo -
ug_item_row_add groupmember ug_item_value_groupmember - - - ug_item_groupmember_make ug_ssh_group_member ug_ssh_group_remove ug_ssh_group_member
ug_item_row_add pfconf ug_fw_item_conf_logical ug_fw_item_conf_path ug_owner_root 444 ug_item_pfconf_make ug_item_pfconf_check ug_item_pfconf_undo -
ug_item_row_add anchor ug_fw_item_anchor - - - ug_item_anchor_make ug_item_anchor_check ug_item_anchor_undo ug_item_anchor_exists
ug_item_row_add pfloader ug_fw_item_loader_logical ug_fw_item_loader_path ug_owner_root 555 ug_item_pfloader_make ug_item_pfloader_check ug_item_pfloader_undo -
ug_item_row_add pfdaemon ug_fw_item_daemon_logical ug_fw_item_daemon_path ug_owner_root 644 ug_item_pfdaemon_make ug_item_pfdaemon_check ug_item_pfdaemon_undo -
ug_item_row_add stagegroup ug_item_value_stagegroup - - - ug_item_stagegroup_make ug_item_stagegroup_check ug_item_stagegroup_undo ug_item_stagegroup_exists
ug_item_row_add stageuser ug_item_value_stageuser - - - ug_item_stageuser_make ug_item_stageuser_check ug_item_stageuser_undo ug_item_stageuser_exists
ug_item_row_add syncowner ug_sync_owner_dir_logical ug_sync_owner_dir_path ug_owner_owner_staff 700 ug_item_dir_make ug_item_dir_check ug_item_dir_undo -
ug_item_row_add syncconfig ug_sync_store_logical ug_sync_store_path ug_owner_owner_staff 755 ug_item_dir_make ug_item_dir_check ug_item_dir_undo -
ug_item_row_add syncstatus ug_sync_status_logical ug_sync_status_path ug_owner_owner_staff 755 ug_sync_status_make ug_sync_status_check ug_item_dir_undo -
ug_item_row_add synchost ug_sync_host_logical ug_sync_host_path ug_owner_owner_staff 600 ug_sync_host_make ug_sync_host_check ug_sync_host_undo -
ug_item_row_add syncbin ug_sync_bin_logical ug_sync_bin_path ug_owner_trusted_wheel 755 ug_sync_bin_make ug_sync_bin_check ug_sync_bin_undo -
ug_item_row_add synclib ug_sync_lib_logical ug_sync_lib_path ug_owner_trusted_wheel 755 ug_sync_lib_make ug_sync_lib_check ug_sync_lib_undo -
ug_item_row_add syncagent ug_sync_agent_logical ug_sync_agent_path ug_owner_syncagent 644 ug_sync_agent_make ug_sync_agent_check ug_sync_agent_undo -
ug_item_row_add toolswish ug_tools_wish_logical ug_tools_wish_path ug_owner_owner_staff 755 ug_item_dir_make ug_item_dir_check ug_item_dir_undo -
ug_item_row_add toolstools ug_tools_store_logical ug_tools_store_path ug_owner_trusted_wheel 755 ug_item_dir_make ug_item_dir_check ug_item_dir_undo -
ug_item_row_add toolslog ug_tools_logs_logical ug_tools_logs_path ug_owner_trusted_wheel 755 ug_item_dir_make ug_item_dir_check ug_item_dir_undo -
ug_item_row_add toolsdaemon ug_tools_daemon_logical ug_tools_daemon_path ug_owner_trusted_wheel 644 ug_tools_daemon_make ug_tools_daemon_check ug_tools_daemon_undo -
ug_record_valid() {
  local line=$1 kind value expected
  kind=${line%% *}; value=${line#"$kind"}; value=${value# }
  [[ $kind != "$line" ]] || return 1
  case $kind in
    user) [[ $value =~ ^$cfg_name\ [0-9]+$ ]] ;;
    folder) [[ $value == "$cfg_folder" ]] ;;
    home) [[ $value == "/Users/$cfg_name" ]] ;;
    keys) [[ $value == "$cfg_folder/authorized_keys/$cfg_name" ]] ;;
    sshfile) [[ $value == /etc/ssh/sshd_config.d/021-opt-underground.conf ]] ;;
    groupmember) [[ $value == "$cfg_name" ]] ;;
    pfconf) [[ $value == "$cfg_folder/pf.conf" || $value == "$cfg_folder/$ug_prod_conf_name" ]] ;;
    anchor) [[ $value == com.apple/opt-underground || $value == "$ug_prod_anchor" ]] ;;
    pfloader) [[ $value == "$cfg_folder/pf-load" || $value == "$cfg_folder/$ug_prod_loader_name" ]] ;;
    pfdaemon) [[ $value == /Library/LaunchDaemons/underground.firewall.plist || $value == /Library/LaunchDaemons/underground.firewall-production.plist ]] ;;
    syncowner) [[ $value == "$cfg_folder/owner" ]] ;;
    syncconfig) [[ $value == "$cfg_folder/config" ]] ;;
    syncstatus) [[ $value == /Users/Shared/underground-status ]] ;;
    synchost) [[ $value == "$cfg_folder/owner/host.yml" ]] ;;
    syncbin) [[ $value == "$cfg_folder/bin" ]] ;;
    synclib) [[ $value == "$cfg_folder/lib" ]] ;;
    syncagent) [[ $value == "$cfg_owner_home/Library/LaunchAgents/underground.sources.plist" || $value == /Library/LaunchDaemons/underground.sources.plist ]] ;;
    stagegroup) [[ $value =~ ^_ugstage\ [0-9]+$ ]] ;;
    stageuser) [[ $value =~ ^_ugstage\ [0-9]+\ [0-9]+$ ]] ;;
    toolswish) [[ $value == "$cfg_folder/wish" ]] ;;
    toolstools) [[ $value == "$cfg_folder/tools" ]] ;;
    toolslog) [[ $value == "$cfg_folder/logs" ]] ;;
    toolsdaemon) [[ $value == /Library/LaunchDaemons/underground.tools.plist ]] ;;
    *) return 1 ;;
  esac
}
ug_record_load() {
  local path line old
  ug_record_all=(); ug_record_error=''
  path=$(ug_record_path)
  [[ -e $path || -L $path ]] || return 1
  [[ -f $path && ! -L $path ]] || { ug_record_error="record $path is not a plain file"; return 2; }
  [[ -r $path ]] || { ug_record_error="record $path cannot be read"; return 2; }
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ -z $line ]]; then ug_record_error="record $path holds an empty line"; return 2; fi
    if ! ug_record_valid "$line"; then ug_record_error="record $path holds a line ug-setup does not own: $line"; return 2; fi
    for old in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
      [[ ${old%% *} == "${line%% *}" ]] && { ug_record_error="record $path names ${line%% *} twice"; return 2; }
    done
    ug_record_all+=("$line")
  done <"$path"
  return 0
}
ug_record_has() {
  local want=$1 line
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do [[ $line == "$want" ]] && return 0; done
  return 1
}
ug_record_value() {
  local kind=$1 line
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do [[ ${line%% *} == "$kind" ]] && { printf '%s\n' "${line#"$kind" }"; return 0; }; done
  return 1
}
ug_record_write() {
  local folder record content='' line
  folder=$(ug_folder_path); [[ -d $folder ]] || return 0
  record=$(ug_record_path)
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do content+="$line"$'\n'; done
  ug_put_file "$record" 444 root:wheel "$content"
}
ug_record_add() {
  local line=$1 old
  ug_record_valid "$line" || { printf 'not a record line: %s\n' "$line" >&2; return 1; }
  for old in ${ug_record_all[@]+"${ug_record_all[@]}"}; do [[ $old == "$line" ]] && return 0; done
  ug_record_all+=("$line"); ug_made+=("$line")
  ug_record_write
}
ug_record_drop() {
  local kind=$1 line
  local -a kept=()
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do [[ ${line%% *} == "$kind" ]] || kept+=("$line"); done
  ug_record_all=(${kept[@]+"${kept[@]}"})
  ug_record_write
}
ug_record_snapshot_prior() {
  local line
  ug_record_prior_set=1
  ug_record_prior_had=0
  [[ -e $(ug_record_path) && ! -L $(ug_record_path) ]] && ug_record_prior_had=1
  ug_record_prior_lines=()
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do ug_record_prior_lines+=("$line"); done
  return 0
}
ug_record_has_sync() {
  local line
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    case ${line%% *} in syncowner|syncconfig|syncstatus|synchost|syncbin|synclib|syncagent) return 0 ;; toolswish|toolstools|toolslog|toolsdaemon) return 0 ;; esac
  done
  return 1
}
ug_takeback() {
  local i line kind value failures=0 shown='' kept p sync_blocked=0 stage_blocked=0 firewall_blocked=0
  local -a kept_lines=()
  i=$((${#ug_made[@]} - 1))
  while (( i >= 0 )); do
    line=${ug_made[i]}; i=$((i - 1)); kind=${line%% *}; value=${line#"$kind" }; value=${value# }
    case $kind in
      syncowner|syncconfig|syncstatus|synchost|syncbin|synclib|syncagent)
        if (( sync_blocked )); then kept_lines+=("$line"); continue; fi ;;
    esac
    case $kind in
      toolswish|toolstools|toolslog|toolsdaemon)
        if (( sync_blocked )); then kept_lines+=("$line"); continue; fi ;;
      stageuser)
        if (( sync_blocked )); then kept_lines+=("$line"); continue; fi ;;
      stagegroup)
        if (( sync_blocked || stage_blocked )); then kept_lines+=("$line"); continue; fi ;;
    esac
    case $kind in
      syncowner|syncconfig|syncstatus)
        p=$(ug_path "$value")
        if [[ -d $p && ! -L $p && -n $(ls -A "$p" 2>/dev/null) ]]; then kept_lines+=("$line"); continue; fi ;;
    esac
    if (( firewall_blocked )); then
      case $kind in
        pfconf|anchor|pfloader|pfdaemon|folder) kept_lines+=("$line"); continue ;;
      esac
    fi
    case $kind in
      toolswish|toolstools|toolslog)
        p=$(ug_path "$value")
        if [[ -d $p && ! -L $p ]] && [[ -n $(ls -A "$p" 2>/dev/null) ]]; then kept_lines+=("$line"); continue; fi ;;
    esac
    if ! ug_item_undo "$kind" "$value"; then
      printf 'takeback: cannot undo %s\n' "$line" >&2
      failures=1
      kept_lines+=("$line")
      case $kind in syncowner|syncconfig|syncstatus|synchost|syncbin|synclib|syncagent) sync_blocked=1 ;; esac
      case $kind in toolswish|toolstools|toolslog|toolsdaemon) sync_blocked=1 ;; esac
      case $kind in stageuser) stage_blocked=1 ;; esac
      case $kind in pfconf|anchor|pfloader|pfdaemon) firewall_blocked=1 ;; esac
      continue
    fi
    shown+="$kind; "
  done
  ug_made=()
  if (( ${ug_record_prior_set:-0} )); then
    ug_record_all=(${ug_record_prior_lines[@]+"${ug_record_prior_lines[@]}"})
    for ((i=${#kept_lines[@]}-1; i>=0; i--)); do
      kept=${kept_lines[i]}
      ug_record_has "$kept" || ug_record_all+=("$kept")
    done
    if [[ -d $(ug_folder_path) ]] && { (( ${ug_record_prior_had:-0} )) || ((${#kept_lines[@]})); }; then ug_record_write || failures=1; fi
    ug_record_prior_set=0
  fi
  if [[ -n $shown ]]; then printf 'taken back: %s\n' "${shown%; }"; else printf 'taken back: nothing\n'; fi
  return "$failures"
}
ug_remove_prepare() {
  local kind value folder keys_dir keys_file pfconf record home extra logical p a
  ug_record_error=''
  if [[ ! -e $(ug_record_path) && ! -L $(ug_record_path) ]]; then ug_record_error="no record at $(ug_record_path)"; return 2; fi
  ug_record_load || return 1
  if ug_record_has_sync; then ug_record_error="sync is installed or its retained data remains; run ug-setup --remove-sync first; removing the account is refused"; return 1; fi
  if declare -F ug_sync_services_refusal >/dev/null 2>&1; then
    if ! ug_sync_services_refusal; then return 1; fi
  fi
  folder=$(ug_folder_path); keys_dir=$(ug_keys_dir_path); keys_file=$(ug_keys_file_path); pfconf=$(ug_pf_conf_path); record=$(ug_record_path); home=$(ug_home_path)
  if [[ ! -d $folder || -L $folder ]]; then ug_record_error="folder $folder is not a plain folder"; return 1; fi
  for extra in $(ls -A "$folder"); do
    case $extra in record|pf.conf|pf-load|pf-production.conf|pf-load-production|authorized_keys) ;; *) ug_record_error="folder $folder holds $extra, which ug-setup did not make"; return 1 ;; esac
  done
  if [[ -e $keys_dir || -L $keys_dir ]]; then
    for extra in $(ls -A "$keys_dir"); do [[ $extra == "$cfg_name" ]] || { ug_record_error="$keys_dir holds $extra, which ug-setup did not make"; return 1; }; done
  fi
  for kind in "${ug_kinds[@]}"; do
    value=$(ug_record_value "$kind") || value=''
    case $kind in
      folder) ;;
      user) if ug_user_exists "$cfg_name"; then
              [[ -n $value && ${value#* } == "$(ug_user_uid "$cfg_name")" ]] || { ug_record_error="user $cfg_name has a different uid or no record line"; return 1; }
              ! ug_is_admin "$cfg_name" || { ug_record_error="user $cfg_name is in group admin"; return 1; }
            fi ;;
      home) if [[ -e $home || -L $home ]]; then
              [[ -n $value ]] || { ug_record_error="home $home exists and the record does not name it"; return 1; }
              [[ -d $home && ! -L $home ]] || { ug_record_error="home $home is not a plain folder"; return 1; }
            fi ;;
      keys) if [[ -e $keys_file || -L $keys_file ]]; then
              [[ -n $value ]] || { ug_record_error="keys file $keys_file exists and the record does not name it"; return 1; }
              ug_item_check keys "$value" || { ug_record_error="keys file $keys_file does not hold what ug-setup wrote"; return 1; }
            fi ;;
      sshfile) if [[ -e $(ug_ssh_file_path) || -L $(ug_ssh_file_path) ]]; then
              [[ -n $value ]] || { ug_record_error="ssh file $(ug_ssh_file_logical) exists and the record does not name it"; return 1; }
              ug_item_check sshfile "$value" || { ug_record_error="ssh file $(ug_ssh_file_logical) does not hold what ug-setup wrote"; return 1; }
            fi ;;
      pfconf) for logical in "$cfg_folder/pf.conf" "$(ug_fw_prod_conf_logical)"; do
                p=$(ug_path "$logical")
                [[ -e $p || -L $p ]] || continue
                ug_record_has "pfconf $logical" || { ug_record_error="file $p exists and the record does not name it"; return 1; }
                ug_item_check pfconf "$logical" || { ug_record_error="file $p does not hold what ug-setup wrote"; return 1; }
              done ;;
      groupmember) if ug_ssh_group_member "$cfg_name"; then [[ -n $value ]] || { ug_record_error="user $cfg_name is in $ug_ssh_group and the record does not name it"; return 1; }; fi ;;
      anchor) for a in "$ug_anchor" "$ug_prod_anchor"; do
                if [[ -n $(ug_pf_anchor_rules "$a" 2>/dev/null) ]]; then
                  ug_record_has "anchor $a" || { ug_record_error="anchor $a holds rules and the record does not name it"; return 1; }
                fi
              done ;;
      pfloader) for logical in "$(ug_fw_loader_logical)" "$(ug_fw_prod_loader_logical)"; do
                  p=$(ug_path "$logical")
                  [[ -e $p || -L $p ]] || continue
                  ug_record_has "pfloader $logical" || { ug_record_error="file $p exists and the record does not name it"; return 1; }
                  ug_item_check pfloader "$logical" || { ug_record_error="file $p does not hold what ug-setup wrote"; return 1; }
                done ;;
      pfdaemon) for logical in "$(ug_fw_daemon_logical)" "$(ug_fw_prod_daemon_logical)"; do
                  p=$(ug_path "$logical")
                  [[ -e $p || -L $p ]] || continue
                  ug_record_has "pfdaemon $logical" || { ug_record_error="file $logical exists and the record does not name it"; return 1; }
                  ug_item_check pfdaemon "$logical" || { ug_record_error="file $logical does not hold what ug-setup wrote"; return 1; }
                done
                if ug_firewall_daemon_loaded; then
                  [[ -n $value && $value == "$(ug_fw_daemon_logical)" ]] || { ug_record_error="LaunchDaemon $ug_fw_loader_label is loaded and the record does not name it"; return 1; }
                  ug_firewall_loaded_check || { ug_record_error="LaunchDaemon $ug_fw_loader_label is loaded but does not match the protected firewall loader and plist"; return 1; }
                fi
                if ug_firewall_prod_daemon_loaded; then
                  [[ -n $value && $value == "$(ug_fw_prod_daemon_logical)" ]] || { ug_record_error="LaunchDaemon $ug_fw_prod_daemon_label is loaded and the record does not name it"; return 1; }
                  ug_firewall_prod_loaded_check || { ug_record_error="LaunchDaemon $ug_fw_prod_daemon_label is loaded but does not match the protected firewall loader and plist"; return 1; }
                fi ;;
    esac
  done
  return 0
}
ug_remove_all() {
  local i line kind value
  for (( i = ${#ug_record_all[@]} - 1; i >= 0; i-- )); do
    line=${ug_record_all[i]}; kind=${line%% *}; value=${line#"$kind" }; value=${value# }
    ug_item_undo "$kind" "$value" || return 1
    [[ ${ug_prove:-0} == 1 ]] || printf 'removed %s\n' "$line"
  done
  return 0
}
ug_plan_build() {
  local kind value
  ug_plan_items=(); ug_plan_refusals=(); ug_record_all=(); ug_record_error=''
  ug_plan_refusal_checks
  if (( ${cfg_sync:-0} )); then
    ug_plan_items+=("keep account $cfg_name in $cfg_folder unchanged (user, home, keys, SSH, group, firewall)")
    for kind in "${ug_sync_kinds[@]}"; do
      value=$(ug_sync_item_value "$kind") || continue
      ug_plan_items+=("$(ug_sync_item_plan "$kind" "$value")")
    done
    for kind in stagegroup stageuser; do
      value=$(ug_item_value "$kind") || continue
      if (( ug_record_present )) && ug_record_has "$kind $value"; then continue; fi
      ug_plan_items+=("$(ug_item_plan "$kind" "$value")")
    done
    if [[ $cfg_owner == "$ug_live_user" ]]; then ug_plan_items+=("check walls: $cfg_name cannot list $cfg_owner_home, and $ug_live_user cannot list /Users/$cfg_name")
    else ug_plan_items+=("check walls: $cfg_name cannot list $cfg_owner_home or /Users/$ug_live_user, and $ug_live_user cannot list /Users/$cfg_name"); fi
  else
    for kind in "${ug_kinds[@]}"; do
      value=$(ug_item_value "$kind")
      if (( ug_record_present )); then value=$(ug_record_value "$kind") || value=$(ug_item_value "$kind"); fi
      ug_plan_items+=("$(ug_item_plan "$kind" "$value")")
    done
    if [[ $cfg_owner == "$ug_live_user" ]]; then ug_plan_items+=("check walls: $cfg_name cannot list $cfg_owner_home, and $ug_live_user cannot list /Users/$cfg_name")
    else ug_plan_items+=("check walls: $cfg_name cannot list $cfg_owner_home or /Users/$ug_live_user, and $ug_live_user cannot list /Users/$cfg_name"); fi
  fi
  ug_plan_items+=("write record $(ug_folder_path)/record")
}
ug_plan_print() {
  local item
  ug_say "ug-setup plan for $cfg_folder (user $cfg_name, owner $cfg_owner):"
  for item in ${ug_plan_items[@]+"${ug_plan_items[@]}"}; do ug_plan_line "$item"; done
}
ug_plan_code() {
  local e
  for e in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do [[ ${e%%|*} == 77 ]] && { printf '77\n'; return; }; done
  for e in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do [[ ${e%%|*} == 78 ]] && { printf '78\n'; return; }; done
  for e in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do [[ ${e%%|*} == 2 ]] && { printf '2\n'; return; }; done
  printf '0\n'
}
ug_plan_print_refusals() {
  local e c d w t
  for e in ${ug_plan_refusals[@]+"${ug_plan_refusals[@]}"}; do
    c=${e%%|*}; d=${e#*|}
    case $c in 77) w=$ug_what_unsafe; t=$ug_todo_unsafe ;; 2) w=$ug_what_refused; t=$ug_todo_refused ;; *) w=$ug_what_settings; t=$ug_todo_settings ;; esac
    printf 'ug-setup: %s: %s; %s\n' "$w" "$d" "$t" >&2
  done
}
