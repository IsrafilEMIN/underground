# shellcheck shell=bash
ug_config_error=''
ug_config_rc=0
ug_config_fail() { ug_config_error=$1; ug_config_rc=${2:-78}; return "$ug_config_rc"; }
ug_config_load() {
  local path=$1 out rc=0 tag value file line key seen added pub omitted=0 sync_field=0 sync_out='' sync_error='' sync_error_rc=''
  local -a files=()
  cfg_key_files=(); cfg_key_lines=(); cfg_name=''; cfg_owner=''; cfg_folder=''; cfg_owner_home=''
  cfg_sync=0; cfg_sync_json=''; cfg_source=''; cfg_branch=''; cfg_every=''; cfg_log_days=''; cfg_proxy_port=''; cfg_sync_at_boot=0
  ug_config_error=''; ug_config_rc=0
  out=$(UG_CONFIG_SETUP=1 /usr/bin/ruby "$ug_core_src/lib/config.rb" "$path" 2>&1) || { rc=$?; ug_config_fail "${out:-cannot read $path}" "$rc"; return "$rc"; }
  while IFS=$'\t' read -r tag value; do
    case $tag in
      name) cfg_name=$value ;; owner) cfg_owner=$value ;; folder) cfg_folder=$value ;;
      login_keys_omitted) omitted=$value ;; key_file) files+=("$value") ;;
      sync_field) sync_field=$value ;; sync_json) sync_out=$value ;;
      source) cfg_source=$value ;; branch) cfg_branch=$value ;; every) cfg_every=$value ;;
      log_days) cfg_log_days=$value ;; proxy_port) cfg_proxy_port=$value ;; sync_at_boot) cfg_sync_at_boot=$value ;;
      sync_error_rc) sync_error_rc=$value ;; sync_error) sync_error=$value ;;
      *) ug_config_fail "unknown config output $tag" 70; return 70 ;;
    esac
  done <<<"$out"
  [[ $cfg_name =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || { ug_config_fail "account.name \"$cfg_name\" is not a plain lowercase user name"; return 78; }
  case $cfg_name in root|daemon|nobody|operator|_*) ug_config_fail "account.name \"$cfg_name\" is a system user name"; return 78 ;; esac
  [[ $cfg_folder == /* && $cfg_folder != / && $cfg_folder != */ && $cfg_folder != *[[:space:]]* ]] || { ug_config_fail "account.folder \"$cfg_folder\" must be an absolute path without spaces or a trailing slash"; return 78; }
  case /$cfg_folder/ in */./*|*/../*) ug_config_fail "account.folder \"$cfg_folder\" has a . or .. component"; return 78 ;; esac
  [[ $(id -un) == "$cfg_owner" ]] || { ug_config_fail "account.owner is $cfg_owner, but this runs as $(id -un); run ug-setup as $cfg_owner" 2; return 2; }
  uid=$(ug_user_uid "$cfg_owner") || uid=''
  [[ -n $uid ]] || { ug_config_fail "account.owner: no such user $cfg_owner"; return 78; }
  cfg_owner_home=$(ug_user_attr "$cfg_owner" NFSHomeDirectory) || cfg_owner_home=''
  [[ $cfg_owner_home == /* ]] || { ug_config_fail 'account.owner has no absolute home folder'; return 78; }
  if (( omitted )); then for pub in "$cfg_owner_home"/.ssh/id_*.pub; do [[ -f $pub && ! -L $pub ]] && files+=("$pub"); done; fi
  ((${#files[@]})) || { ug_config_fail 'account.login_keys is missing: no public key file named'; return 78; }
  for file in "${files[@]}"; do
    case $file in '~') file=$cfg_owner_home ;; '~/'*) file=$cfg_owner_home/${file#\~/} ;; esac
    [[ $file == /* ]] || { ug_config_fail "account.login_keys entry \"$file\" is not an absolute or ~ path"; return 78; }
    [[ -f $file && ! -L $file && -r $file ]] || { ug_config_fail "account.login_keys cannot read $file as a plain file"; return 78; }
    cfg_key_files+=("$file"); added=0
    while IFS= read -r line || [[ -n $line ]]; do
      line=${line%$'\r'}; [[ -n $line && $line != '#'* ]] || continue
      [[ $line != *[[:cntrl:]]* && $line =~ ^(ssh|ecdsa|sk)-[A-Za-z0-9@._-]+[[:space:]]+[A-Za-z0-9+/=]+ ]] || { ug_config_fail "account.login_keys $file holds a line that is not an ssh public key"; return 78; }
      seen=0
      for key in ${cfg_key_lines[@]+"${cfg_key_lines[@]}"}; do [[ $key == "$line" ]] && { seen=1; break; }; done
      (( seen )) || { cfg_key_lines+=("$line"); added=1; }
    done <"$file"
    (( added )) || { ug_config_fail "account.login_keys $file holds no public key"; return 78; }
  done
  ((${#cfg_key_lines[@]})) || { ug_config_fail 'account.login_keys holds no public key'; return 78; }
  if (( sync_field )); then
    if [[ -n $sync_error_rc || -n $sync_error ]]; then
      ug_config_fail "${sync_error:-"cannot validate $path"}" "${sync_error_rc:-78}"
      return "$ug_config_rc"
    fi
    [[ -n $sync_out ]] || { ug_config_fail 'sync settings gave no normalized values'; return 78; }
    cfg_sync=1; cfg_sync_json=$sync_out
    [[ $cfg_every =~ ^[0-9]+$ && $cfg_log_days =~ ^[0-9]+$ && ( -z $cfg_proxy_port || $cfg_proxy_port =~ ^[1-9][0-9]*$ ) && ( $cfg_sync_at_boot == 0 || $cfg_sync_at_boot == 1 ) ]] || { ug_config_fail 'sync settings are not valid'; return 78; }
  fi
  return 0
}
