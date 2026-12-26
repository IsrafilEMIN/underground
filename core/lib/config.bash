# shellcheck shell=bash
ug_config_error=''
ug_config_rc=0
ug_config_load() {
  local path=$1 out rc=0 tag value file line key seen added name owner folder omitted=0
  local -a files=()
  cfg_key_files=(); cfg_key_lines=(); cfg_name=''; cfg_owner=''; cfg_folder=''; cfg_owner_home=''
  ug_config_error=''; ug_config_rc=0
  [[ -n $path ]] || { ug_config_error='missing --config <path>'; ug_config_rc=78; return 78; }
  out=$(/usr/bin/ruby "$ug_core_src/lib/config.rb" "$path" 2>&1) || rc=$?
  if (( rc != 0 )); then ug_config_error=${out:-"cannot read $path"}; ug_config_rc=$rc; return "$rc"; fi
  while IFS=$'\t' read -r tag value; do
    case $tag in
      name) name=$value ;; owner) owner=$value ;; folder) folder=$value ;;
      login_keys_omitted) omitted=$value ;; key_file) files+=("$value") ;;
      *) ug_config_error="unknown config output $tag"; ug_config_rc=70; return 70 ;;
    esac
  done <<<"$out"
  [[ $name =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || { ug_config_error="account.name \"$name\" is not a plain lowercase user name"; ug_config_rc=78; return 78; }
  case $name in root|daemon|nobody|operator|_*) ug_config_error="account.name \"$name\" is a system user name"; ug_config_rc=78; return 78 ;; esac
  [[ $folder == /* && $folder != / && $folder != */ && $folder != *[[:space:]]* ]] || { ug_config_error="account.folder \"$folder\" must be an absolute path without spaces or a trailing slash"; ug_config_rc=78; return 78; }
  case /$folder/ in */./*|*/../*) ug_config_error="account.folder \"$folder\" has a . or .. component"; ug_config_rc=78; return 78 ;; esac
  [[ $(id -un) == "$owner" ]] || { ug_config_error="account.owner is $owner, but this runs as $(id -un); run ug-setup as $owner"; ug_config_rc=2; return 2; }
  uid=$(dscl . -read "/Users/$owner" UniqueID 2>/dev/null | sed -n 's/^UniqueID: //p') || uid=''
  [[ -n $uid ]] || { ug_config_error="account.owner: no such user $owner"; ug_config_rc=78; return 78; }
  cfg_owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p') || cfg_owner_home=''
  [[ $cfg_owner_home == /* ]] || { ug_config_error='account.owner has no absolute home folder'; ug_config_rc=78; return 78; }
  cfg_name=$name; cfg_owner=$owner; cfg_folder=$folder
  if (( omitted )); then local pub; for pub in "$cfg_owner_home"/.ssh/id_*.pub; do [[ -f $pub && ! -L $pub ]] && files+=("$pub"); done; fi
  ((${#files[@]})) || { ug_config_error='account.login_keys is missing: no public key file named'; ug_config_rc=78; return 78; }
  for file in "${files[@]}"; do
    case $file in '~') file=$cfg_owner_home ;; '~/'*) file=$cfg_owner_home/${file#\~/} ;; esac
    [[ $file == /* ]] || { ug_config_error="account.login_keys entry \"$file\" is not an absolute or ~ path"; ug_config_rc=78; return 78; }
    [[ -f $file && ! -L $file && -r $file ]] || { ug_config_error="account.login_keys cannot read $file as a plain file"; ug_config_rc=78; return 78; }
    cfg_key_files+=("$file"); added=0
    while IFS= read -r line || [[ -n $line ]]; do
      line=${line%$'\r'}; [[ -n $line && $line != '#'* ]] || continue
      [[ $line != *[[:cntrl:]]* && $line =~ ^(ssh|ecdsa|sk)-[A-Za-z0-9@._-]+[[:space:]]+[A-Za-z0-9+/=]+ ]] || { ug_config_error="account.login_keys $file holds a line that is not an ssh public key"; ug_config_rc=78; return 78; }
      seen=0
      for key in ${cfg_key_lines[@]+"${cfg_key_lines[@]}"}; do [[ $key == "$line" ]] && { seen=1; break; }; done
      (( seen )) || cfg_key_lines+=("$line"); added=1
    done <"$file"
    (( added )) || { ug_config_error="account.login_keys $file holds no public key"; ug_config_rc=78; return 78; }
  done
  ((${#cfg_key_lines[@]})) || { ug_config_error='account.login_keys holds no public key'; ug_config_rc=78; return 78; }
  return 0
}
