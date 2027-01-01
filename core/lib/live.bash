# shellcheck shell=bash
ug_live_root_logical=/Library/Underground
ug_live_sudo_logical=/etc/sudoers.d/underground
ug_live_ssh_keys_logical=/etc/ssh/sshd_config.d/020-underground-agent-keys.conf
ug_live_ssh_pqc_logical=/etc/ssh/ssh_config.d/000-pqc.conf
ug_live_data_logical() { printf '%s/.local/share/underground\n' "$cfg_owner_home"; }
ug_data_moving() {
  local rel=$1 base=${1##*/}
  case $rel in carly|carly/*|fetched|fetched/*|logs|logs/*|status|status/*|backup/last|backup/.last.*|backup/.config.*|status.json|alerts-active|ug-sync.lock|engine-models.json|.engine-models.*|delivered|config-checked|tools-69-since) return 0 ;; esac
  case $rel in .tools-69.*) return 0 ;; esac
  case $base in *.log|*.log.jsonl|*.db|*.db-wal|*.db-shm|*.sqlite|*.sqlite3|*.sqlite3-wal|*.sqlite3-shm|*.lock) return 0 ;; esac
  return 1
}
ug_data_secret() { case ${1##*/} in *password*|*token*|*key*|*.pem|id_*|authorized_keys) return 0 ;; esac; return 1; }
ug_live_paths() {
  local u home f
  printf '%s\n' "$ug_live_root_logical" "$ug_live_sudo_logical" "$ug_live_ssh_keys_logical" "$ug_live_ssh_pqc_logical" "$cfg_owner_home/.local/share/underground" "$cfg_owner_home/.local/bin" "/Users/$ug_live_user"
  for f in "$(ug_path /etc/ssh/sshd_config.d)"/000-*; do [[ -e $f || -L $f ]] && printf '/etc/ssh/sshd_config.d/%s\n' "${f##*/}"; done
  for f in "$(ug_path /Library/LaunchDaemons)"/com.underground.*.plist "$(ug_path "$cfg_owner_home/Library/LaunchAgents")"/com.underground.*.plist; do
    [[ -e $f || -L $f ]] || continue
    case $f in "$(ug_path /Library/LaunchDaemons)"/com.underground.*) printf '/Library/LaunchDaemons/%s\n' "${f##*/}" ;; *) printf '%s/Library/LaunchAgents/%s\n' "$cfg_owner_home" "${f##*/}" ;; esac
  done
  while read -r u home; do [[ -n $u && -n $home && $u != "$cfg_name" && $home == /* ]] && printf '%s\n' "$home"; done < <(dscl . -list /Users NFSHomeDirectory 2>/dev/null)
}
ug_plan_refusal_checks() {
  local logical rel parent canon_code entry uid gid logical_fs f home folder keys_dir keys_file pfconf record recorded sshfile rules anchors line live_rules port owner_mode rc=0 fw_mode fw_conf fw_loader
  local -a live=()
  while IFS= read -r entry; do [[ -n $entry ]] && live+=("$entry"); done < <(ug_live_paths)
  ug_record_present=0
  if [[ -e $(ug_record_path) || -L $(ug_record_path) ]]; then ug_record_load || rc=$?; if (( rc != 0 )); then ug_refuse 77 "$ug_record_error"; else ug_record_present=1; fi; fi
  for logical in "/Users/$cfg_name" "$cfg_folder" "$ug_ssh_file_logical"; do for entry in ${live[@]+"${live[@]}"}; do ug_paths_conflict "$(ug_path "$logical")" "$(ug_path "$entry")" && ug_refuse 77 "new path $logical conflicts with live path $entry"; done; done
  ug_names_conflict "$ug_anchor" "$ug_live_anchor" && ug_refuse 77 "anchor $ug_anchor conflicts with live anchor $ug_live_anchor"
  anchors=$(ug_pf_anchors 2>/dev/null) || anchors=''
  fw_mode=$(ug_firewall_policy_mode 2>/dev/null) || fw_mode=coexistence
  if [[ $fw_mode == production ]]; then
    if printf '%s\n' "$anchors" | grep -qxF -- "$ug_live_anchor"; then ug_refuse 77 "live anchor $ug_live_anchor is present; production firewall requires the live installation removed"; fi
    if printf '%s\n' "$anchors" | grep -qxF -- "$ug_anchor"; then ug_refuse 77 "coexistence test anchor $ug_anchor is present; production firewall requires it removed"; fi
  fi
  # The parent com.apple belongs to macOS: /etc/pf.conf reads every anchor below it.
  while IFS= read -r line; do
    [[ -n $line && $line != "$ug_anchor" && $line != "${ug_anchor%/*}" ]] || continue
    ug_names_conflict "$ug_anchor" "$line" && ug_refuse 77 "anchor $ug_anchor conflicts with existing anchor $line"
  done <<<"$anchors"
  if [[ $fw_mode == production ]]; then
    while IFS= read -r line; do
      [[ -n $line && $line != "$ug_prod_anchor" && $line != "${ug_prod_anchor%/*}" ]] || continue
      ug_names_conflict "$ug_prod_anchor" "$line" && ug_refuse 77 "anchor $ug_prod_anchor conflicts with existing anchor $line"
    done <<<"$anchors"
  fi
  live_rules=$(ug_pf_anchor_rules "$ug_live_anchor" 2>/dev/null) || live_rules=''
  [[ -n $live_rules ]] && ug_pf_rules_cover "$live_rules" "$ug_pf_port" && ug_refuse 77 "port $ug_pf_port is already used by the live anchor $ug_live_anchor"
  for port in $ug_live_ports; do [[ $port == "$ug_pf_port" ]] && ug_refuse 77 "port $ug_pf_port is a live port"; done
  if (( ${cfg_sync:-0} )) && [[ -n ${cfg_proxy_port:-} ]]; then
    for port in $ug_live_ports; do [[ $port == "$cfg_proxy_port" ]] && ug_refuse 77 "proxy_port $cfg_proxy_port is a live port; choose another port until the live installation is off"; done
  fi
  for logical in "$cfg_folder" "/Users/$cfg_name" "$ug_ssh_file_logical"; do
    parent=${logical%/*}; [[ -n $parent ]] || parent=/; canon_code=$(ug_path "$parent"); canon_code=$(ug_canon "$canon_code") || { ug_refuse 77 "cannot resolve parent folder of $logical"; continue; }
    ug_is_root_owned_path "$canon_code" || ug_refuse 77 "parent folder $parent of $logical can be written by someone other than root"
  done
  if ug_user_exists "$cfg_name"; then
    uid=$(ug_user_uid "$cfg_name"); recorded=''
    if (( ug_record_present )); then recorded=$(ug_record_value user 2>/dev/null) || recorded=''; fi
    if (( ug_record_present )) && [[ -n $recorded && ${recorded%% *} == "$cfg_name" ]]; then
      [[ ${recorded##* } == "$uid" ]] || ug_refuse 77 "user $cfg_name exists with uid $uid but the record names uid ${recorded##* }; identity differs from the record; repair the mismatch without deleting the account"
      ug_is_admin "$cfg_name" && ug_refuse 77 "user $cfg_name is in group admin; login policy is not relaxed"
    else
      ug_refuse 77 "user $cfg_name already exists and the record does not name it"
    fi
  fi
  if ! ug_user_exists "$cfg_name"; then
    uid=$(ug_item_value user); uid=${uid##* }
    if ug_uid_holder_other "$uid" "$cfg_name" >/dev/null; then
      ug_refuse 77 "identity number already used: uid $uid is held by another local user; choose another identity"
    fi
  fi
  if (( ${cfg_sync:-0} )); then
    if ug_group_exists "$ug_stage_name"; then
      gid=$(ug_group_primary_gid "$ug_stage_name" 2>/dev/null) || gid=''
      if (( ug_record_present )) && [[ -n $gid ]] && ug_record_has "stagegroup $ug_stage_name $gid"; then
        ug_stage_group_check "$gid" || ug_refuse 77 "staging group $ug_stage_name exists but is not safe"
      else
        ug_refuse 77 "staging group $ug_stage_name already exists and the record does not name it"
      fi
    else
      gid=$(ug_item_value stagegroup); gid=${gid##* }
      if ug_gid_holder_other "$gid" "$ug_stage_name" >/dev/null; then
        ug_refuse 77 "identity number already used: gid $gid is held by another local group; choose another identity"
      fi
    fi
    if ug_user_exists "$ug_stage_name"; then
      uid=$(ug_user_uid "$ug_stage_name"); gid=$(ug_user_attr "$ug_stage_name" PrimaryGroupID 2>/dev/null || true)
      if (( ug_record_present )) && [[ -n $uid && -n $gid ]] && ug_record_has "stageuser $ug_stage_name $uid $gid"; then
        ug_stage_user_check "$uid" "$gid" || ug_refuse 77 "staging user $ug_stage_name exists but is not safe"
      else
        ug_refuse 77 "staging user $ug_stage_name already exists and the record does not name it"
      fi
    else
      uid=$(ug_item_value stageuser); set -- $uid; uid=${2:-}
      if [[ -n $uid ]] && ug_uid_holder_other "$uid" "$ug_stage_name" >/dev/null; then
        ug_refuse 77 "identity number already used: uid $uid is held by another local user; choose another identity"
      fi
    fi
  fi
  home=$(ug_home_path); folder=$(ug_folder_path); keys_dir=$(ug_keys_dir_path); keys_file=$(ug_keys_file_path); pfconf=$(ug_pf_conf_path); record=$(ug_record_path); sshfile=$(ug_ssh_file_path)
  if [[ -e $home || -L $home ]]; then if (( ug_record_present )) && ug_record_has "home /Users/$cfg_name"; then [[ -d $home && ! -L $home && $(ug_mode_of "$home") == 700 ]] || ug_refuse 77 "home $home exists but is not a plain folder mode 700"; else ug_refuse 77 "home $home already exists and the record does not name it"; fi; fi
  if [[ -e $folder || -L $folder ]]; then if (( ug_record_present )) && ug_record_has "folder $cfg_folder"; then ug_folder_check "$cfg_folder" || ug_refuse 77 "folder $cfg_folder does not hold what ug-setup wrote"; else ug_refuse 77 "folder $cfg_folder already exists and the record does not name it"; fi; fi
  for logical_fs in "$keys_dir" "$keys_file" "$pfconf" "$record"; do
    [[ -e $logical_fs || -L $logical_fs ]] || continue
    [[ $logical_fs == "$record" ]] && { (( ug_record_present )) && continue; }
    if [[ $logical_fs == "$keys_dir" || $logical_fs == "$keys_file" ]]; then (( ug_record_present )) && ug_record_has "keys $cfg_folder/authorized_keys/$cfg_name" && continue
    elif [[ $logical_fs == "$pfconf" ]]; then (( ug_record_present )) && ug_record_has "pfconf $cfg_folder/pf.conf" && continue; fi
    ug_refuse 77 "$logical_fs already exists and the record does not name it"
  done
  logical_fs=$(ug_fw_loader_path)
  if [[ -e $logical_fs || -L $logical_fs ]]; then
    if (( ug_record_present )) && ug_record_has "pfloader $(ug_fw_loader_logical)"; then
      [[ -f $logical_fs && ! -L $logical_fs ]] || ug_refuse 77 "file $(ug_fw_loader_logical) is not a plain file"
    else
      ug_refuse 77 "file $(ug_fw_loader_logical) already exists and the record does not name it"
    fi
  fi
  fw_conf=$(ug_fw_prod_conf_logical)
  f=$(ug_path "$fw_conf")
  if [[ -e $f || -L $f ]]; then
    if (( ug_record_present )) && ug_record_has "pfconf $fw_conf"; then
      [[ -f $f && ! -L $f ]] || ug_refuse 77 "file $fw_conf is not a plain file"
    else
      ug_refuse 77 "file $fw_conf already exists and the record does not name it"
    fi
  fi
  fw_loader=$(ug_fw_prod_loader_logical)
  f=$(ug_path "$fw_loader")
  if [[ -e $f || -L $f ]]; then
    if (( ug_record_present )) && ug_record_has "pfloader $fw_loader"; then
      [[ -f $f && ! -L $f ]] || ug_refuse 77 "file $fw_loader is not a plain file"
    else
      ug_refuse 77 "file $fw_loader already exists and the record does not name it"
    fi
  fi
  if [[ -e $sshfile || -L $sshfile ]]; then if (( ug_record_present )) && ug_record_has "sshfile $ug_ssh_file_logical"; then ug_ssh_check || ug_refuse 77 "ssh file $ug_ssh_file_logical exists but does not hold what ug-setup wrote"; else ug_refuse 77 "ssh file $ug_ssh_file_logical already exists and the record does not name it"; fi; fi
  rules=$(ug_pf_anchor_rules "$ug_anchor" 2>/dev/null) || rules=''; [[ -n $rules ]] && { (( ug_record_present )) && ug_record_has "anchor $ug_anchor" || ug_refuse 77 "anchor $ug_anchor already holds rules and the record does not name it"; }
  rules=$(ug_pf_anchor_rules "$ug_prod_anchor" 2>/dev/null) || rules=''; [[ -n $rules ]] && { (( ug_record_present )) && ug_record_has "anchor $ug_prod_anchor" || ug_refuse 77 "anchor $ug_prod_anchor already holds rules and the record does not name it"; }
  for f in "$(ug_path /Library/LaunchDaemons)"/underground.*.plist; do
    [[ -e $f || -L $f ]] || continue
    if [[ ${f##*/} == underground.firewall.plist ]]; then
      if (( ug_record_present )) && ug_record_has "pfdaemon /Library/LaunchDaemons/underground.firewall.plist"; then
        [[ -f $f && ! -L $f ]] || ug_refuse 77 "/Library/LaunchDaemons/underground.firewall.plist is not a plain file"
        continue
      fi
      ug_refuse 77 "/Library/LaunchDaemons/underground.firewall.plist already exists and the record does not name it"
      continue
    fi
    if [[ ${f##*/} == underground.firewall-production.plist ]]; then
      if (( ug_record_present )) && ug_record_has "pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist"; then
        [[ -f $f && ! -L $f ]] || ug_refuse 77 "/Library/LaunchDaemons/underground.firewall-production.plist is not a plain file"
        continue
      fi
      ug_refuse 77 "/Library/LaunchDaemons/underground.firewall-production.plist already exists and the record does not name it"
      continue
    fi
    if [[ ${f##*/} == underground.tools.plist ]]; then
      if (( ${cfg_sync:-0} )); then continue; fi
      if (( ug_record_present )) && ug_record_has "toolsdaemon /Library/LaunchDaemons/underground.tools.plist"; then continue; fi
    fi
    if [[ ${f##*/} == underground.sources.plist ]]; then
      if (( ${cfg_sync:-0} )); then continue; fi
      if (( ug_record_present )) && ug_record_has "syncagent /Library/LaunchDaemons/underground.sources.plist"; then continue; fi
    fi
    ug_refuse 77 "service file $f exists and ug-setup does not make services"
  done
  if launchctl print "system/$ug_fw_loader_label" >/dev/null 2>&1; then
    if ! (( ug_record_present )) || ! ug_record_has "pfdaemon /Library/LaunchDaemons/underground.firewall.plist"; then
      ug_refuse 77 "LaunchDaemon $ug_fw_loader_label is loaded and the record does not name it"
    elif ! ug_firewall_loaded_check; then
      ug_refuse 77 "LaunchDaemon $ug_fw_loader_label is loaded but does not match the protected firewall loader and plist"
    fi
  fi
  if launchctl print "system/$ug_fw_prod_daemon_label" >/dev/null 2>&1; then
    if ! (( ug_record_present )) || ! ug_record_has "pfdaemon /Library/LaunchDaemons/underground.firewall-production.plist"; then
      ug_refuse 77 "LaunchDaemon $ug_fw_prod_daemon_label is loaded and the record does not name it"
    elif ! ug_firewall_prod_loaded_check; then
      ug_refuse 77 "LaunchDaemon $ug_fw_prod_daemon_label is loaded but does not match the protected firewall loader and plist"
    fi
  fi
  if (( ${cfg_sync:-0} == 0 )); then
    if [[ ${ug_os:-unknown} != Darwin ]]; then
      ug_refuse 77 "firewall activation is unsupported on ${ug_os:-unknown}; account setup needs macOS launchd"
    elif ! command -v launchctl >/dev/null 2>&1; then
      ug_refuse 77 "firewall activation is unsupported without launchctl"
    elif ! ug_firewall_launch_parent_ok; then
      ug_refuse 77 "parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write"
    fi
  fi
  for f in "$(ug_path "$cfg_owner_home/Library/LaunchAgents")"/underground.*.plist; do
    [[ -e $f || -L $f ]] || continue
    case ${f##*/} in underground.svc.*.plist) continue ;; esac
    if [[ ${f##*/} == underground.sources.plist ]]; then
      if (( ${cfg_sync:-0} )); then continue; fi
      if (( ug_record_present )) && ug_record_has "syncagent $cfg_owner_home/Library/LaunchAgents/underground.sources.plist"; then continue; fi
    fi
    ug_refuse 77 "service file $f exists and ug-setup does not make services"
  done
  if ug_user_exists "$cfg_name" && ug_ssh_group_member "$cfg_name"; then (( ug_record_present )) && ug_record_has "groupmember $cfg_name" || ug_refuse 77 "user $cfg_name is in $ug_ssh_group and the record does not name it"; fi
  ug_ssh_group_exists || ug_refuse 77 "group $ug_ssh_group does not exist; it is not created because that would lock other users out"
  ug_is_admin "$cfg_owner" || ug_refuse 2 "$cfg_owner is not in group admin"
  for entry in "$cfg_owner_home" "/Users/$ug_live_user"; do [[ -d $(ug_path "$entry") ]] || continue; owner_mode=$(ug_mode_of "$(ug_path "$entry")" 2>/dev/null) || continue; (( (8#$owner_mode & 077) == 0 )) || ug_refuse 77 "home $entry is mode $owner_mode; walls need it mode 700"; done
  if (( ug_record_present )) && (( ${cfg_sync:-0} == 0 )) && ug_record_has_sync; then
    ug_refuse 2 "sync is installed or its data is retained; use a host.yml with source and run ug-setup, or run ug-setup --remove-sync"
  fi
  if (( ${cfg_sync:-0} )); then ug_sync_plan_refusals; fi
}
ug_live_snapshot() {
  local out=$1 data rel f logical line size sum any domain label kept pid rc=0 rules settings code syncp owner_uid gui_ok=1 keeps=$'\n' listed=''
  local -a sys_labels=() owner_labels=()
  : >"$out" || return 1
  for spec in "code:$ug_live_root_logical/code" "bin:$cfg_owner_home/.local/bin" "ssh:$ug_live_root_logical/ssh"; do pref=${spec%%:*}; dir=$(ug_path "${spec#*:}"); if [[ -d $dir ]]; then any=0; while IFS= read -r rel; do [[ -n $rel ]] || continue; any=1; f=$dir/$rel; if [[ -L $f ]]; then printf '%s %s link=%s\n' "$pref" "$rel" "$(readlink -- "$f")" >>"$out"; elif [[ -f $f ]]; then sum=$(ug_hash_file "$f") || rc=1; printf '%s %s hash=%s\n' "$pref" "$rel" "$sum" >>"$out"; else printf '%s %s special\n' "$pref" "$rel" >>"$out"; fi; done < <(cd "$dir" && find . -type f -o -type l | LC_ALL=C sort | sed 's|^\./||'); (( any )) || printf '%s (empty)\n' "$pref" >>"$out"; else printf '%s (absent)\n' "$pref" >>"$out"; fi; done
  syncp=$(ug_live_data_logical)/services/host/bin/ug-sync; if [[ -f $(ug_path "$syncp") ]]; then sum=$(ug_hash_file "$(ug_path "$syncp")") || rc=1; printf 'sync %s hash=%s\n' "$syncp" "$sum" >>"$out"; else printf 'sync %s absent\n' "$syncp" >>"$out"; fi
  for f in "$(ug_path /Library/LaunchDaemons)"/com.underground.*.plist "$(ug_path "$cfg_owner_home/Library/LaunchAgents")"/com.underground.*.plist; do
    [[ -f $f && ! -L $f ]] || continue
    logical=${f##*/}; logical=${logical%.plist}
    case $f in "$(ug_path /Library/LaunchDaemons)"/*) sys_labels+=("$logical") ;; *) owner_labels+=("$logical") ;; esac
    local pl; pl=${f##*/}; [[ $f == "$(ug_path /Library/LaunchDaemons)"/* ]] && pl=/Library/LaunchDaemons/$pl || pl=$cfg_owner_home/Library/LaunchAgents/$pl
    sum=$(ug_hash_file "$f") || rc=1; printf 'plist %s hash=%s\n' "$pl" "$sum" >>"$out"
    if grep -q '<key>KeepAlive</key>' "$f" 2>/dev/null; then printf 'keep %s\n' "$logical" >>"$out"; keeps+="${logical}"$'\n'; fi
  done
  for f in "$ug_live_sudo_logical" "$ug_live_ssh_keys_logical" "$ug_live_ssh_pqc_logical"; do if [[ -f $(ug_path "$f") && ! -L $(ug_path "$f") ]]; then sum=$(ug_hash_file "$(ug_path "$f")") || rc=1; printf 'file %s hash=%s\n' "$f" "$sum" >>"$out"; else printf 'file %s absent\n' "$f" >>"$out"; fi; done
  for f in "$(ug_path /etc/ssh/sshd_config.d)"/000-*; do [[ -f $f && ! -L $f ]] && { sum=$(ug_hash_file "$f") || rc=1; printf 'file /etc/ssh/sshd_config.d/%s hash=%s\n' "${f##*/}" "$sum" >>"$out"; }; done
  data=$(ug_path "$(ug_live_data_logical)")
  if [[ -d $data ]]; then any=0; while IFS= read -r rel; do
    [[ -n $rel ]] || continue; any=1; f=$data/$rel
    if ug_data_moving "$rel"; then printf 'moving\t%s\n' "$rel" >>"$out"; continue; fi
    if [[ -L $f ]]; then printf 'data\t%s\tlink=%s\t-\n' "$rel" "$(readlink -- "$f")" >>"$out"; elif [[ -d $f ]]; then printf 'dir\t%s\t-\t-\n' "$rel" >>"$out"; elif [[ -f $f ]]; then size=$(ug_size_of "$f"); sum=$(ug_hash_file "$f") || rc=1; if ug_data_secret "$rel"; then printf 'data\t%s\tsize=%s\tsecret=%s\n' "$rel" "$size" "$sum" >>"$out"; else printf 'data\t%s\tsize=%s\thash=%s\n' "$rel" "$size" "$sum" >>"$out"; fi; else printf 'special\t%s\t-\t-\n' "$rel" >>"$out"; fi
  done < <(cd "$data" && find . -mindepth 1 -print | LC_ALL=C sort | sed 's|^\./||'); (( any )) || printf 'data\t(empty)\t-\t-\n' >>"$out"; else printf 'data\t(absent)\t-\t-\n' >>"$out"; fi
  listed=$(launchctl list 2>/dev/null) || { printf 'svc (unreadable)\n' >>"$out"; rc=1; listed=''; }
  owner_uid=$(ug_user_uid "$cfg_owner")
  if ((${#owner_labels[@]})); then if [[ -z $owner_uid ]] || ! launchctl print "gui/$owner_uid" >/dev/null 2>&1; then printf 'svc (unreadable)\n' >>"$out"; rc=1; gui_ok=0; fi; fi
  for label in ${sys_labels[@]+"${sys_labels[@]}"}; do line=$(printf '%s\n' "$listed" | awk -v l="$label" '$3 == l { print $1; exit }'); pid=${line:-none}; [[ $pid == '-' ]] && pid=none; case $keeps in *$'\n'"$label"$'\n'*) printf 'svc system %s pid=%s\n' "$label" "$pid" >>"$out" ;; *) if [[ -n $line ]]; then printf 'svc system %s loaded=yes\n' "$label" >>"$out"; else printf 'svc system %s loaded=no\n' "$label" >>"$out"; fi ;; esac; done
  if (( gui_ok )); then for label in ${owner_labels[@]+"${owner_labels[@]}"}; do local gp ldd=no; gp=$(launchctl print "gui/$owner_uid/$label" 2>/dev/null) && ldd=yes; pid=''; if [[ $ldd == yes ]]; then pid=$(printf '%s\n' "$gp" | sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p' | head -1); [[ -n $pid ]] || pid=none; fi; case $keeps in *$'\n'"$label"$'\n'*) printf 'svc gui %s pid=%s\n' "$label" "${pid:-none}" >>"$out" ;; *) printf 'svc gui %s loaded=%s\n' "$label" "$ldd" >>"$out" ;; esac; done; fi
  if rules=$(ug_pf_anchor_rules "$ug_live_anchor"); then if [[ -z $(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d') ]]; then printf 'anchor (empty)\n' >>"$out"; else while IFS= read -r line; do [[ -n ${line//[[:space:]]/} ]] && printf 'anchor %s\n' "$line" >>"$out"; done <<<"$rules"; fi; else printf 'anchor (unreadable)\n' >>"$out"; rc=1; fi
  if ug_group_exists "$ug_ssh_group"; then ug_snap_group_attr group GroupMembership "$out"; ug_snap_group_attr nested NestedGroups "$out"; ug_snap_group_attr gmember GroupMembers "$out"; local ug; ug=$(ug_user_attr "$cfg_name" GeneratedUID 2>/dev/null || true); [[ -z $ug ]] || printf 'userguid %s %s\n' "$cfg_name" "$ug" >>"$out"; else printf 'group (missing)\n' >>"$out"; fi
  if settings=$(ug_ssh_settings_all "$(ug_sshd_config_path)"); then printf '%s\n' "$settings" >>"$out"; else printf 'sshd (failed)\n' >>"$out"; rc=1; fi
  local sorted; sorted=$(mktemp "${TMPDIR:-/tmp}/ug-live.XXXXXX") || return 1; LC_ALL=C sort "$out" >"$sorted" && mv -f -- "$sorted" "$out" || { rm -f -- "$sorted"; return 1; }
  return "$rc"
}
ug_live_filter() { local guid; guid=$(awk -v n="$cfg_name" '$1=="userguid" && $2==n {print $3}' "$1"); awk -v skip="group $cfg_name" -v skipu="userguid $cfg_name " -v sku="gmember $guid" -v guid="$guid" '/^moving\t/ || /\tsecret=/ || /^keep / { next } index($0, skipu) == 1 { next } $0 == skip || ( guid != "" && $0 == sku ) { next } /^group / { g=1 } { print } END { if (!g) print "group (none)" }' "$1"; }
ug_live_compare() {
  local before=$1 after=$2 diff secret_changed=0 moving rel h1 h2 seen s
  local -a secrets=()
  moving=$(awk -F '\t' '/^moving\t/ { print $2 }' "$before" | tr '\n' ' ')
  diff=$(diff <(ug_live_filter "$before") <(ug_live_filter "$after")) || true
  while IFS=$'\t' read -r _ rel _ _; do
    [[ -n $rel && $rel != '(absent)' && $rel != '(empty)' ]] || continue; seen=0
    for s in ${secrets[@]+"${secrets[@]}"}; do [[ $s == "$rel" ]] && { seen=1; break; }; done; (( seen )) || secrets+=("$rel")
  done < <(awk -F '\t' 'index($0, "\tsecret=") { print }' "$before" "$after")
  for rel in ${secrets[@]+"${secrets[@]}"}; do h1=$(awk -F '\t' -v r="$rel" 'index($0, "\tsecret=") && $2 == r { print $4 }' "$before" | head -1); h2=$(awk -F '\t' -v r="$rel" 'index($0, "\tsecret=") && $2 == r { print $4 }' "$after" | head -1); if [[ $h1 == "$h2" ]]; then printf '  live secret %s: same\n' "$rel"; else printf '  live secret %s: changed\n' "$rel"; secret_changed=1; fi; done
  [[ -z $moving ]] || printf '  moving (not compared): %s\n' "${moving% }"
  if [[ -n $diff ]]; then printf '  live side changed:\n%s\n' "$diff"; return 1; fi
  (( secret_changed == 0 )) || return 1
  printf '  live side: same (%s items compared)\n' "$(awk '/^moving\t/ || /\tsecret=/ || /^keep / { next } { n++ } END { print n + 0 }' "$before")"
}
ug_live_look() {
  local before=$1 label=$2 work=$3 rc=0 out rc2=0 out2 after after2
  after=$work/${label// /_}.after; after2=$work/${label// /_}.after2
  ug_live_snapshot "$after" || { printf '  %s: snapshot unreadable\n' "$label"; return 1; }
  out=$(ug_live_compare "$before" "$after") || rc=$?
  if (( rc == 0 )); then printf '  %s:\n%s\n' "$label" "$out"; return 0; fi
  printf '  %s look 1:\n%s\n' "$label" "$out"; sleep "$ug_compare_retry"
  ug_live_snapshot "$after2" || { printf '  %s look 2: snapshot unreadable\n' "$label"; return 1; }
  out2=$(ug_live_compare "$before" "$after2") || rc2=$?
  printf '  %s look 2:\n%s\n' "$label" "$out2"; return "$rc2"
}
