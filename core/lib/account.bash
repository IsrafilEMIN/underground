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
ug_next_uid() {
  local u; u=$(dscl . -list /Users UniqueID 2>/dev/null | awk '$2 ~ /^[0-9]+$/ && $2 > m { m=$2 } END { print m+1 }') || u=0; (( u < 501 )) && u=501; printf '%s\n' "$u"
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
  # macOS assigns GeneratedUID when it creates the record and forbids replacing it.
  ug_user_create "$1" || return 1
  if ! ug_user_create "$1" UniqueID "$2"; then
    local uid
    if uid=$(dscl . -read "/Users/$1" UniqueID 2>&1) && [[ $uid == 'No such key: UniqueID' ]]; then
      dscl . -delete "/Users/$1" || return 1
    fi
    return 1
  fi
  ug_user_create "$1" PrimaryGroupID 20 &&
    ug_user_create "$1" RealName 'Underground agent' &&
    ug_user_create "$1" NFSHomeDirectory "/Users/$1" &&
    ug_user_create "$1" UserShell /bin/zsh &&
    ug_user_create "$1" IsHidden 1 &&
    ug_user_create "$1" Password '*' || return 1
  [[ -n $(ug_user_attr "$1" GeneratedUID) ]] || { printf 'cannot read GeneratedUID for user %s\n' "$1" >&2; return 1; }
}
ug_user_check() {
  local pw state
  ug_user_exists "$1" || return 1
  [[ $(ug_user_uid "$1") == "$2" && $(ug_user_attr "$1" IsHidden) == 1 && $(ug_user_attr "$1" PrimaryGroupID) == 20 && -n $(ug_user_attr "$1" UserShell) ]] || return 1
  pw=$(ug_user_attr "$1" Password); case $pw in '*') state=locked ;; '') state=missing ;; *) state=set ;; esac
  [[ $state == locked ]] && ! ug_is_admin "$1"
}
ug_user_undo() {
  if ug_user_exists "$1"; then [[ -z $2 || $(ug_user_uid "$1") == "$2" ]] || { printf '%s has uid %s, not the recorded %s\n' "$1" "$(ug_user_uid "$1")" "$2" >&2; return 1; }; dscl . -delete "/Users/$1" || return 1; fi
  ! ug_user_exists "$1"
}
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
ug_keys_undo() { ug_rm_exact "$(ug_keys_file_path)" || return 1; }
