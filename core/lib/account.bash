# shellcheck shell=bash
ug_live_user=ugagent
ug_home_logical() { printf '/Users/%s\n' "$cfg_name"; }
ug_home_path() { ug_path "$(ug_home_logical)"; }
ug_folder_path() { ug_path "$cfg_folder"; }
ug_keys_dir_path() { printf '%s/authorized_keys\n' "$(ug_folder_path)"; }
ug_keys_file_path() { printf '%s/%s\n' "$(ug_keys_dir_path)" "$cfg_name"; }
ug_keys_file_logical() { printf '%s/authorized_keys/%s\n' "$cfg_folder" "$cfg_name"; }
ug_pf_conf_path() { printf '%s/pf.conf\n' "$(ug_folder_path)"; }
ug_record_path() { printf '%s/record\n' "$(ug_folder_path)"; }
ug_user_exists() { dscl . -read "/Users/$1" UniqueID >/dev/null 2>&1; }
# dscl prints IsHidden as "dsAttrTypeNative:IsHidden: 1".
ug_user_attr() { dscl . -read "/Users/$1" "$2" 2>/dev/null | sed -nE "s/^(dsAttrTypeNative:)?$2: //p"; }
ug_user_uid() { ug_user_attr "$1" UniqueID; }
ug_account_inspect() {
  local kind=$1 name=$2 pw state
  case $kind in
    user|stageuser)
      if ! ug_user_exists "$name"; then printf 'exists=0\n'; return 0; fi
      pw=$(ug_user_attr "$name" Password)
      case $pw in '*') state=locked ;; '') state=missing ;; *) state=set ;; esac
      printf 'exists=1 uid=%s gid=%s hidden=%s shell=%s home=%s password=%s admin=%s\n' \
        "$(ug_user_attr "$name" UniqueID)" "$(ug_user_attr "$name" PrimaryGroupID)" \
        "$(ug_user_attr "$name" IsHidden)" "$(ug_user_attr "$name" UserShell)" \
        "$(ug_user_attr "$name" NFSHomeDirectory)" "$state" \
        "$(ug_is_admin "$name" && printf yes || printf no)"
      ;;
    stagegroup)
      if ! ug_group_exists "$name"; then printf 'exists=0\n'; return 0; fi
      printf 'exists=1 gid=%s\n' "$(ug_group_primary_gid "$name" 2>/dev/null)"
      ;;
    sshgroup)
      if ! ug_group_exists "$name"; then printf 'exists=0\n'; return 0; fi
      printf 'exists=1 owner_member=%s live_member=%s\n' \
        "$(ug_ssh_group_member "$cfg_owner" && printf yes || printf no)" \
        "$(ug_ssh_group_member "$ug_live_user" && printf yes || printf no)"
      ;;
    *) return 1 ;;
  esac
}
ug_account_field() {
  local rest=" $1 " key=$2
  rest=${rest#*" $key="}
  [[ $rest != " $1 " ]] || return 1
  printf '%s\n' "${rest%% *}"
}
ug_account_compare() {
  local actual=$1 kv key val cur
  shift
  [[ $(ug_account_field "$actual" exists) == 1 ]] || return 1
  for kv in "$@"; do
    key=${kv%%=*}; val=${kv#*=}
    cur=$(ug_account_field "$actual" "$key") || return 1
    if [[ $val == '*' ]]; then [[ -n $cur ]] || return 1; else [[ $cur == "$val" ]] || return 1; fi
  done
}
ug_account_user_unique() {
  local name=$1 uid=$2 out
  if ! ug_user_create "$name" UniqueID "$uid"; then
    if out=$(dscl . -read "/Users/$name" UniqueID 2>&1) && [[ $out == 'No such key: UniqueID' ]]; then
      dscl . -delete "/Users/$name" >/dev/null 2>&1 || true
    fi
    return 1
  fi
}
ug_account_user_attrs() {
  local name=$1 gid=$2 real=$3 home=$4 shell=$5
  ug_user_create "$name" PrimaryGroupID "$gid" &&
    ug_user_create "$name" RealName "$real" &&
    ug_user_create "$name" NFSHomeDirectory "$home" &&
    ug_user_create "$name" UserShell "$shell" &&
    ug_user_create "$name" IsHidden 1 &&
    ug_user_create "$name" Password '*'
}
ug_account_user_undo() {
  local name=$1 uid=${2:-}
  if ug_user_exists "$name"; then
    [[ -z $uid || $(ug_user_uid "$name") == "$uid" ]] || { printf '%s has uid %s, not the recorded %s\n' "$name" "$(ug_user_uid "$name")" "$uid" >&2; return 1; }
    dscl . -delete "/Users/$name" || return 1
  fi
  ! ug_user_exists "$name"
}
ug_account_group_create() {
  local name=$1 gid=$2 real=$3
  dscl . -create "/Groups/$name" || { printf 'cannot create group %s\n' "$name" >&2; return 1; }
  if ! dscl . -create "/Groups/$name" PrimaryGroupID "$gid" ||
     ! dscl . -create "/Groups/$name" RealName "$real" ||
     ! dscl . -create "/Groups/$name" Password '*'; then
    dscl . -delete "/Groups/$name" >/dev/null 2>&1 || true
    printf 'cannot set the attributes of group %s\n' "$name" >&2
    return 1
  fi
}
ug_next_uid() {
  local u; u=$(dscl . -list /Users UniqueID 2>/dev/null | awk '$2 ~ /^[0-9]+$/ && $2 > m { m=$2 } END { print m+1 }') || u=0; (( u < 501 )) && u=501; printf '%s\n' "$u"
}
ug_uid_holders() {
  local want=$1 n v
  while IFS= read -r n; do
    [[ -n $n ]] || continue
    v=$(ug_user_uid "$n" 2>/dev/null || true)
    [[ $v == "$want" ]] && printf '%s\n' "$n"
  done < <(dscl . -list /Users 2>/dev/null)
}
ug_gid_holders() {
  local want=$1 g v
  while IFS= read -r g; do
    [[ -n $g ]] || continue
    v=$(ug_group_primary_gid "$g" 2>/dev/null || true)
    [[ $v == "$want" ]] && printf '%s\n' "$g"
  done < <(dscl . -list /Groups 2>/dev/null)
}
ug_uid_holder_other() {
  local n
  while IFS= read -r n; do
    [[ -n $n && $n != "$2" ]] && { printf '%s\n' "$n"; return 0; }
  done < <(ug_uid_holders "$1")
  return 1
}
ug_gid_holder_other() {
  local g
  while IFS= read -r g; do
    [[ -n $g && $g != "$2" ]] && { printf '%s\n' "$g"; return 0; }
  done < <(ug_gid_holders "$1")
  return 1
}
ug_identity_check_uid() {
  local uid=$1 owner=$2 holder
  [[ $uid =~ ^[0-9]+$ ]] || return 0
  if holder=$(ug_uid_holder_other "$uid" "$owner"); then
    printf 'identity number already used: uid %s is held by %s; choose another identity\n' "$uid" "$holder" >&2
    return 1
  fi
  return 0
}
ug_identity_check_gid() {
  local gid=$1 owner=$2 holder
  [[ $gid =~ ^[0-9]+$ ]] || return 0
  if holder=$(ug_gid_holder_other "$gid" "$owner"); then
    printf 'identity number already used: gid %s is held by %s; choose another identity\n' "$gid" "$holder" >&2
    return 1
  fi
  return 0
}
ug_is_admin() { dseditgroup -o checkmember -m "$1" admin >/dev/null 2>&1; }
ug_user_wait=10
ug_flush_users() { dscacheutil -flushcache || true; dsmemberutil flushcache || true; }
# The system can answer "no such user" from its cache for some seconds after dscl made the user.
ug_user_visible() {
  local n=0
  ug_flush_users
  until [[ $(id -u "$1" 2>/dev/null) == "$2" ]]; do
    n=$((n + 1)); (( n <= ug_user_wait )) || { printf 'the system does not show the new user %s after %s seconds\n' "$1" "$ug_user_wait" >&2; return 1; }
    sleep 1
  done
}
ug_user_create() {
  dscl . -create "/Users/$1" "${@:2}" && return 0
  printf 'cannot create %s for user %s\n' "${2:-record}" "$1" >&2
  return 1
}
ug_user_make() {
  if ug_user_exists "$1"; then return 0; fi
  ug_identity_check_uid "$2" "$1" || return 1
  # macOS assigns GeneratedUID when it creates the record and forbids replacing it.
  ug_user_create "$1" || return 1
  ug_account_user_unique "$1" "$2" || return 1
  ug_account_user_attrs "$1" 20 'Underground agent' "/Users/$1" /bin/zsh || return 1
  [[ -n $(ug_user_attr "$1" GeneratedUID) ]] || { printf 'cannot read GeneratedUID for user %s\n' "$1" >&2; return 1; }
}
ug_user_check() {
  ug_account_compare "$(ug_account_inspect user "$1")" "uid=$2" gid=20 hidden=1 'shell=*' password=locked admin=no
}
ug_user_undo() { ug_account_user_undo "$1" "${2:-}"; }
ug_home_make() {
  local h; h=$(ug_home_path); [[ ! -L $h ]] || { printf '%s is a symlink\n' "$h" >&2; return 1; }
  if [[ ! -e $h ]]; then mkdir -- "$h" || return 1; elif [[ ! -d $h ]]; then printf '%s is not a folder\n' "$h" >&2; return 1; fi
  chmod 700 "$h" && chown "$cfg_name:staff" "$h"
}
ug_home_undo() {
  local h m; h=$(ug_home_path); [[ -e $h || -L $h ]] || return 0; [[ -d $h && ! -L $h ]] || { printf '%s is not a plain folder\n' "$h" >&2; return 1; }
  rmdir -- "$h" 2>/dev/null && return 0
  m="${h}.removed-$(date -u +%Y%m%d-%H%M%S)"; [[ ! -e $m && ! -L $m ]] || { printf '%s already exists\n' "$m" >&2; return 1; }
  mv -- "$h" "$m" && chown root:wheel "$m" && chmod 700 "$m" || { printf 'cannot move %s to %s\n' "$h" "$m" >&2; return 1; }
  printf 'home was not empty; moved to %s (delete it yourself)\n' "$m"
}
ug_folder_make() {
  local d t; d=$(ug_path "$1"); [[ ! -L $d ]] || { printf '%s is a symlink\n' "$d" >&2; return 1; }
  if [[ -e $d ]]; then [[ -d $d ]] || { printf '%s is not a folder\n' "$d" >&2; return 1; }; chmod 755 "$d" || return 1; chown root:wheel "$d"; return; fi
  t=$(mktemp -d "${d%/*}/.ug-folder.XXXXXX") || return 1
  if ! chmod 755 "$t" || ! chown root:wheel "$t" || ! ug_put_file "$t/record" 444 root:wheel "folder $1"$'\n'; then ug_rm_exact "$t/record" >/dev/null 2>&1 || true; rmdir -- "$t" 2>/dev/null || true; return 1; fi
  mv -- "$t" "$d" || { ug_rm_exact "$t/record" >/dev/null 2>&1 || true; rmdir -- "$t" 2>/dev/null || true; return 1; }
}
ug_folder_check() {
  local d; d=$(ug_path "$1")
  [[ -d $d && ! -L $d && $(ug_mode_of "$d") == 755 && -f $(ug_record_path) && ! -L $(ug_record_path) && $(ug_mode_of "$(ug_record_path)") == 444 ]] || return 1
  [[ ! -e $(ug_keys_dir_path) && ! -L $(ug_keys_dir_path) ]] || [[ -d $(ug_keys_dir_path) && ! -L $(ug_keys_dir_path) && $(ug_mode_of "$(ug_keys_dir_path)") == 755 ]]
}
ug_folder_undo() {
  local d; d=$(ug_path "$1")
  [[ -e $(ug_record_path) || -L $(ug_record_path) ]] && ug_rm_exact "$(ug_record_path)" || true
  [[ -d $(ug_keys_dir_path) ]] && rmdir -- "$(ug_keys_dir_path)" 2>/dev/null || true
  [[ ! -e $d && ! -L $d ]] || ug_rm_exact "$d" || { printf 'cannot remove folder %s; it is not empty\n' "$d" >&2; return 1; }
}
ug_keys_make() {
  local d f c='' l; d=$(ug_keys_dir_path); f=$(ug_keys_file_path); [[ ! -L $d ]] || { printf '%s is a symlink\n' "$d" >&2; return 1; }
  if [[ ! -e $d ]]; then mkdir -- "$d" || return 1; elif [[ ! -d $d ]]; then printf '%s is not a folder\n' "$d" >&2; return 1; fi
  chmod 755 "$d" && chown root:wheel "$d" || return 1
  for l in "${cfg_key_lines[@]}"; do c+="$l"$'\n'; done; ug_put_file "$f" 444 root:wheel "$c"
}
ug_keys_check() {
  local f c='' l; f=$(ug_keys_file_path); [[ -f $f && ! -L $f && $(ug_mode_of "$f") == 444 ]] || return 1
  for l in "${cfg_key_lines[@]}"; do c+="$l"$'\n'; done; [[ $(<"$f") == "${c%$'\n'}" ]]
}
ug_keys_undo() {
  local dir
  dir=$(ug_keys_dir_path)
  [[ ! -L $dir ]] || return 1
  ug_rm_exact "$(ug_keys_file_path)" || return 1
  [[ ! -d $dir ]] || rmdir -- "$dir"
}
ug_stage_name=_ugstage
ug_group_primary_gid() {
  local raw v
  raw=$(dscl . -read "/Groups/$1" PrimaryGroupID 2>/dev/null) || return 1
  v=$(printf '%s\n' "$raw" | sed -n 's/^PrimaryGroupID: //p' | head -1)
  [[ $v =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$v"
}
ug_next_gid() {
  local g
  g=$(dscl . -list /Groups PrimaryGroupID 2>/dev/null | awk '$NF ~ /^[0-9]+$/ && $NF > m { m = $NF } END { print m + 1 }') || g=0
  (( g < 400 )) && g=400
  printf '%s\n' "$g"
}
ug_stage_group_dump() {
  local raw
  raw=$(dscl -plist . -readall /Groups RecordName GroupMembership GroupMembers NestedGroups GeneratedUID 2>/dev/null) || return 1
  [[ -n $raw ]] || return 1
  printf '%s\n' "$raw" | /usr/bin/plutil -convert json -o - -- - 2>/dev/null
}
ug_stage_group_clean() {
  local user_guid='' json
  if ug_user_exists "$ug_stage_name"; then
    user_guid=$(ug_user_attr "$ug_stage_name" GeneratedUID 2>/dev/null) || return 1
    [[ -n $user_guid ]] || return 1
  fi
  json=$(ug_stage_group_dump) || return 1
  [[ -n $json ]] || return 1
  printf '%s\n' "$json" | /usr/bin/ruby -rjson -e '
data = JSON.parse(STDIN.read)
exit(1) unless data.is_a?(Array)
key = "dsAttrTypeStandard:"
ug = ARGV[0].to_s
user_guid = ARGV[1].to_s
own = data.select { |r| r.is_a?(Hash) && (r[key + "RecordName"] || []).include?(ug) }
exit(1) unless own.length == 1
own = own[0]
names = own[key + "RecordName"] || []
exit(1) unless names.length == 1 && names[0] == ug
g_guid = (own[key + "GeneratedUID"] || []).first.to_s
exit(1) if g_guid.empty?
exit(1) unless (own[key + "GroupMembership"] || []).all? { |m| m == ug }
exit(1) unless (own[key + "NestedGroups"] || []).empty?
exit(1) unless (own[key + "GroupMembers"] || []).all? { |m| !user_guid.empty? && m == user_guid }
data.each do |r|
  next unless r.is_a?(Hash)
  next if r.equal?(own)
  (r[key + "GroupMembership"] || []).each { |m| exit(1) if m == ug }
  (r[key + "GroupMembers"] || []).each { |m| exit(1) if (!user_guid.empty? && m == user_guid) || m == g_guid }
  (r[key + "NestedGroups"] || []).each { |n| exit(1) if n == g_guid }
end
exit(0)
' "$ug_stage_name" "$user_guid" >/dev/null 2>&1
}
ug_stage_group_check() {
  local gid=$1 count
  [[ $gid =~ ^[0-9]+$ ]] && (( gid >= 400 )) || return 1
  ug_account_compare "$(ug_account_inspect stagegroup "$ug_stage_name")" "gid=$gid" || return 1
  count=$(dscl . -list /Groups PrimaryGroupID 2>/dev/null | awk -v id="$gid" '$NF == id { n++ } END { print n + 0 }') || return 1
  [[ $count == 1 ]] || return 1
  ug_stage_group_clean || return 1
  return 0
}
ug_stage_user_check() {
  local uid=$1 gid=$2 count
  [[ $uid =~ ^[0-9]+$ && $gid =~ ^[0-9]+$ ]] && (( uid >= 400 && gid >= 400 )) || return 1
  ug_stage_group_check "$gid" || return 1
  ug_account_compare "$(ug_account_inspect stageuser "$ug_stage_name")" "uid=$uid" "gid=$gid" hidden=1 shell=/usr/bin/false home=/var/empty password=locked admin=no || return 1
  count=$(dscl . -list /Users UniqueID 2>/dev/null | awk -v id="$uid" '$NF == id { n++ } END { print n + 0 }') || return 1
  [[ $count == 1 ]] || return 1
  return 0
}
ug_stage_group_make() {
  local gid=$1
  [[ $gid =~ ^[0-9]+$ ]] && (( gid >= 400 )) || { printf 'bad staging group id %s\n' "$gid" >&2; return 1; }
  if ug_group_exists "$ug_stage_name"; then ug_stage_group_check "$gid"; return; fi
  ug_identity_check_gid "$gid" "$ug_stage_name" || return 1
  ug_account_group_create "$ug_stage_name" "$gid" 'Underground staging' || return 1
  ug_flush_users
  ug_stage_group_check "$gid"
}
ug_stage_user_make() {
  local uid=$1 gid=$2
  [[ $uid =~ ^[0-9]+$ && $gid =~ ^[0-9]+$ ]] && (( uid >= 400 && gid >= 400 )) || { printf 'bad staging user ids %s %s\n' "$uid" "$gid" >&2; return 1; }
  ug_stage_group_check "$gid" || { printf 'staging group %s is not ready for gid %s\n' "$ug_stage_name" "$gid" >&2; return 1; }
  if ug_user_exists "$ug_stage_name"; then ug_stage_user_check "$uid" "$gid"; return; fi
  ug_identity_check_uid "$uid" "$ug_stage_name" || return 1
  ug_user_create "$ug_stage_name" || { printf 'cannot create user %s\n' "$ug_stage_name" >&2; return 1; }
  ug_account_user_unique "$ug_stage_name" "$uid" || { printf 'cannot set the user number of %s\n' "$ug_stage_name" >&2; return 1; }
  if ! ug_account_user_attrs "$ug_stage_name" "$gid" 'Underground staging' /var/empty /usr/bin/false; then
    dscl . -delete "/Users/$ug_stage_name" >/dev/null 2>&1 || true
    printf 'cannot set the attributes of user %s\n' "$ug_stage_name" >&2
    return 1
  fi
  ug_flush_users
  if ! ug_user_visible "$ug_stage_name" "$uid"; then
    dscl . -delete "/Users/$ug_stage_name" >/dev/null 2>&1 || true
    return 1
  fi
  ug_stage_user_check "$uid" "$gid"
}
ug_stage_user_undo() { ug_account_user_undo "$ug_stage_name" "${1:-}"; }
ug_stage_group_undo() {
  local gid=$1 cur
  if ug_group_exists "$ug_stage_name"; then
    cur=$(ug_group_primary_gid "$ug_stage_name" 2>/dev/null) || cur=''
    [[ -z $gid || -z $cur || $cur == "$gid" ]] || { printf '%s has gid %s, not the recorded %s\n' "$ug_stage_name" "$cur" "$gid" >&2; return 1; }
    if ug_user_exists "$ug_stage_name"; then printf 'staging user %s still exists; remove it before group %s\n' "$ug_stage_name" "$ug_stage_name" >&2; return 1; fi
    ug_stage_group_clean || { printf 'group %s still has members or group references, or has no GeneratedUID\n' "$ug_stage_name" >&2; return 1; }
    dscl . -delete "/Groups/$ug_stage_name" || return 1
  fi
  ! ug_group_exists "$ug_stage_name"
}
ug_account_plan_check() {
  local kind=$1 uid gid recorded
  case $kind in
    user)
      if ug_user_exists "$cfg_name"; then
        uid=$(ug_user_uid "$cfg_name"); recorded=''
        if (( ${ug_record_present:-0} )); then recorded=$(ug_record_value user 2>/dev/null) || recorded=''; fi
        if (( ${ug_record_present:-0} )) && [[ -n $recorded && ${recorded%% *} == "$cfg_name" ]]; then
          [[ ${recorded##* } == "$uid" ]] || ug_refuse 77 "user $cfg_name exists with uid $uid but the record names uid ${recorded##* }; identity differs from the record; repair the mismatch without deleting the account"
          ug_is_admin "$cfg_name" && ug_refuse 77 "user $cfg_name is in group admin; login policy is not relaxed"
        else
          ug_refuse 77 "user $cfg_name already exists and the record does not name it"
        fi
      else
        uid=$(ug_item_value user); uid=${uid##* }
        if ug_uid_holder_other "$uid" "$cfg_name" >/dev/null; then
          ug_refuse 77 "identity number already used: uid $uid is held by another local user; choose another identity"
        fi
      fi ;;
    stagegroup)
      if ug_group_exists "$ug_stage_name"; then
        gid=$(ug_group_primary_gid "$ug_stage_name" 2>/dev/null) || gid=''
        if (( ${ug_record_present:-0} )) && [[ -n $gid ]] && ug_record_has "stagegroup $ug_stage_name $gid"; then
          ug_stage_group_check "$gid" || ug_refuse 77 "staging group $ug_stage_name exists but is not safe"
        else
          ug_refuse 77 "staging group $ug_stage_name already exists and the record does not name it"
        fi
      else
        gid=$(ug_item_value stagegroup); gid=${gid##* }
        if ug_gid_holder_other "$gid" "$ug_stage_name" >/dev/null; then
          ug_refuse 77 "identity number already used: gid $gid is held by another local group; choose another identity"
        fi
      fi ;;
    stageuser)
      if ug_user_exists "$ug_stage_name"; then
        uid=$(ug_user_uid "$ug_stage_name"); gid=$(ug_user_attr "$ug_stage_name" PrimaryGroupID 2>/dev/null || true)
        if (( ${ug_record_present:-0} )) && [[ -n $uid && -n $gid ]] && ug_record_has "stageuser $ug_stage_name $uid $gid"; then
          ug_stage_user_check "$uid" "$gid" || ug_refuse 77 "staging user $ug_stage_name exists but is not safe"
        else
          ug_refuse 77 "staging user $ug_stage_name already exists and the record does not name it"
        fi
      else
        uid=$(ug_item_value stageuser); set -- $uid; uid=${2:-}
        if [[ -n $uid ]] && ug_uid_holder_other "$uid" "$ug_stage_name" >/dev/null; then
          ug_refuse 77 "identity number already used: uid $uid is held by another local user; choose another identity"
        fi
      fi ;;
    sshgroup)
      if ug_user_exists "$cfg_name" && ug_ssh_group_member "$cfg_name"; then (( ${ug_record_present:-0} )) && ug_record_has "groupmember $cfg_name" || ug_refuse 77 "user $cfg_name is in $ug_ssh_group and the record does not name it"; fi
      ug_ssh_group_exists || ug_refuse 77 "group $ug_ssh_group does not exist; it is not created because that would lock other users out" ;;
    *) return 1 ;;
  esac
}
