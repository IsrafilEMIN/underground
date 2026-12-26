# shellcheck shell=bash
ug_ssh_file_logical=/etc/ssh/sshd_config.d/021-opt-underground.conf
ug_ssh_group=com.apple.access_ssh
ug_ssh_file_path() { ug_path "$ug_ssh_file_logical"; }
ug_sshd_config_path() { ug_path /etc/ssh/sshd_config; }
ug_sshd_dir_path() { ug_path /etc/ssh/sshd_config.d; }
ug_group_exists() { dscl . -read "/Groups/$1" >/dev/null 2>&1; }
ug_ssh_group_exists() { ug_group_exists "$ug_ssh_group"; }
ug_group_attr_list() { local raw; raw=$(dscl . -read "/Groups/$1" "$2" 2>/dev/null) || return 1; printf '%s\n' "$raw" | sed -n "s/^$2: //p" | tr ' ' '\n' | sed '/^$/d' | LC_ALL=C sort; }
ug_group_value() {
  local raw value
  if raw=$(dscl . -read "/Groups/$ug_ssh_group" "$1" 2>&1); then
    # Only this explicit answer permits rollback to delete an attribute.
    [[ $raw != "No such key: $1" ]] || return 0
    value=${raw#"$1: "}
    if [[ $value != "$raw" && $value =~ ^[[:alnum:]_.-]+(\ [[:alnum:]_.-]+)*$ ]]; then
      printf '%s\n' "$value"
      return 0
    fi
  fi
  printf 'cannot read %s of %s safely\n' "$1" "$ug_ssh_group" >&2
  return 1
}
ug_group_tokens() { printf '%s\n' "$1" | tr ' ' '\n' | sed '/^$/d' | LC_ALL=C sort; }
ug_group_expect() { local b=$1 op=$2 t=$3; if [[ $op == add ]]; then { ug_group_tokens "$b"; [[ -z $t ]] || printf '%s\n' "$t"; } | sed '/^$/d' | LC_ALL=C sort -u; else ug_group_tokens "$b" | awk -v x="$t" 'x=="" || $0 != x'; fi; }
ug_group_snap() {
  ug_gm=$(ug_group_value GroupMembership) || return 1
  ug_ng=$(ug_group_value NestedGroups) || return 1
  ug_gm2=$(ug_group_value GroupMembers) || return 1
  ug_gm_has=${#ug_gm}
  ug_ng_has=${#ug_ng}
  ug_gm2_has=${#ug_gm2}
}
ug_group_restore_attr() {
  local g=$1 attr=$2 has=$3 val=$4
  local -a vals=()
  if (( has )); then
    read -r -a vals <<<"$val"
    if ((${#vals[@]})); then
      dscl . -create "/Groups/$g" "$attr" "${vals[@]}" || return 1
    else
      dscl . -delete "/Groups/$g" "$attr" >/dev/null 2>&1 || true
    fi
  else
    dscl . -delete "/Groups/$g" "$attr" >/dev/null 2>&1 || true
  fi
}
ug_group_restore() {
  local g=$ug_ssh_group rc=0 cur
  ug_group_restore_attr "$g" GroupMembership "$1" "$2" || rc=1
  ug_group_restore_attr "$g" NestedGroups "$3" "$4" || rc=1
  ug_group_restore_attr "$g" GroupMembers "$5" "$6" || rc=1
  cur=$(ug_group_tokens "$(ug_group_value GroupMembership 2>/dev/null || true)")
  [[ $cur == "$(ug_group_tokens "$2")" ]] || rc=1
  cur=$(ug_group_tokens "$(ug_group_value NestedGroups 2>/dev/null || true)")
  [[ $cur == "$(ug_group_tokens "$4")" ]] || rc=1
  cur=$(ug_group_tokens "$(ug_group_value GroupMembers 2>/dev/null || true)")
  [[ $cur == "$(ug_group_tokens "$6")" ]] || rc=1
  ug_ssh_group_member "$cfg_owner" || rc=1
  ug_ssh_group_member "$ug_live_user" || rc=1
  (( rc == 0 )) || printf 'cannot verify restore of %s; check it with dscl . -read /Groups/%s\n' "$g" "$g" >&2
  return "$rc"
}
ug_group_verify() { local m=$1 n=$2 gid cur; gid=$(ug_user_attr "$n" GeneratedUID 2>/dev/null || true); cur=$(ug_group_tokens "$(ug_group_value GroupMembership 2>/dev/null || true)"); [[ $cur == "$(ug_group_expect "$ug_gm" "$m" "$n")" ]] || return 1; cur=$(ug_group_tokens "$(ug_group_value NestedGroups 2>/dev/null || true)"); [[ $cur == "$(ug_group_tokens "$ug_ng")" ]] || return 1; cur=$(ug_group_tokens "$(ug_group_value GroupMembers 2>/dev/null || true)"); [[ $cur == "$(ug_group_expect "$ug_gm2" "$m" "$gid")" ]]; }
ug_snap_group_attr() { local t=$1 a=$2 o=$3 l any=0; while IFS= read -r l; do [[ -n $l ]] && { any=1; printf '%s %s\n' "$t" "$l" >>"$o"; }; done < <(ug_group_attr_list "$ug_ssh_group" "$a" 2>/dev/null); (( any )) || printf '%s (none)\n' "$t" >>"$o"; }
ug_ssh_group_member() { dseditgroup -o checkmember -m "$1" "$ug_ssh_group" >/dev/null 2>&1; }
ug_ssh_render() { printf 'Match User %s\n    AuthorizedKeysFile %s\nMatch all\n' "$cfg_name" "$(ug_keys_file_logical)"; }
ug_sshd_users() { printf '%s\n' "$cfg_owner"; [[ $ug_live_user == "$cfg_owner" ]] || printf '%s\n' "$ug_live_user"; }
ug_sshd_user_settings() {
  local cfg=$1 user=$2
  sshd -T -f "$cfg" -C "user=$user,host=localhost,addr=127.0.0.1" 2>/dev/null | awk -v u="$user" '{ printf "sshd %s %s\n", u, $0 }'
}
ug_ssh_settings_all() {
  local cfg=$1 u rc=0 out
  for u in $(ug_sshd_users); do
    out=$(ug_sshd_user_settings "$cfg" "$u") || { rc=1; break; }
    [[ -n $out ]] || { rc=1; break; }
    printf '%s\n' "$out"
  done
  return "$rc"
}
ug_ssh_other() { ug_ssh_settings_all "$1" | LC_ALL=C sort; }
ug_ssh_precheck() {
  local work=$1 tmp=$1/sshd new=$1/new-ssh-file f settings
  rm -rf -- "$tmp"; mkdir -p "$tmp/sshd_config.d" || return 1
  cp -- "$(ug_sshd_config_path)" "$tmp/sshd_config" || return 1
  for f in "$(ug_sshd_dir_path)"/*; do [[ -e $f || -L $f ]] || continue; [[ ${f##*/} == "${ug_ssh_file_logical##*/}" ]] && continue; cp -- "$f" "$tmp/sshd_config.d/${f##*/}" || return 1; done
  sed "s|^[[:space:]]*Include[[:space:]][[:space:]]*/etc/ssh/sshd_config.d/.*|Include $tmp/sshd_config.d/*|" "$tmp/sshd_config" >"$tmp/sshd_config.new" || return 1
  mv -f -- "$tmp/sshd_config.new" "$tmp/sshd_config" || return 1
  ug_ssh_render >"$new" || return 1
  cp -- "$new" "$tmp/sshd_config.d/021-opt-underground.conf" || return 1
  if ! settings=$(sshd -t -f "$tmp/sshd_config" 2>&1); then printf 'sshd -t rejects the new ssh file in a copy of the configuration: %s\n' "$settings" >&2; return 1; fi
  settings=$(ug_sshd_user_settings "$tmp/sshd_config" "$cfg_name") || { printf 'sshd -T cannot read the new ssh file in a copy of the configuration\n' >&2; return 1; }
  printf '%s\n' "$settings" | grep -qix "sshd $cfg_name authorizedkeysfile $(ug_keys_file_logical)" || { printf 'sshd -T in a copy of the configuration does not give %s AuthorizedKeysFile %s\n' "$cfg_name" "$(ug_keys_file_logical)" >&2; return 1; }
  return 0
}
ug_ssh_make() {
  local work=$1 tmp=$1/sshd new=$1/new-ssh-file file before=$1/ssh-before other=$1/ssh-other after=$1/ssh-after placed
  ug_ssh_precheck "$work" || return 1
  file=$(ug_ssh_file_path); local parent=${file%/*}
  [[ -d $parent && ! -L $parent ]] || { printf '%s is not a plain folder\n' "$parent" >&2; return 1; }
  ug_ssh_other "$(ug_sshd_config_path)" >"$before" || { printf 'cannot read the existing ssh settings for %s and %s\n' "$cfg_owner" "$ug_live_user" >&2; return 1; }
  ug_ssh_other "$tmp/sshd_config" >"$other" || { printf 'cannot read the ssh settings from the copied configuration\n' >&2; return 1; }
  cmp -s "$before" "$other" || { printf 'the new ssh file would change the ssh settings of %s or %s\n' "$cfg_owner" "$ug_live_user" >&2; return 1; }
  [[ ! -L $file ]] || { printf '%s is a symlink\n' "$file" >&2; return 1; }
  local staged; staged=$(mktemp "$parent/.021.XXXXXX") || return 1
  cp -- "$new" "$staged" && chmod 444 "$staged" && chown root:wheel "$staged" && mv -f -- "$staged" "$file" || { rm -f -- "$staged"; return 1; }
  if ! sshd -t -f "$(ug_sshd_config_path)" >/dev/null 2>&1; then rm -f -- "$file"; printf 'sshd -t rejects the placed ssh file; it was taken back\n' >&2; return 1; fi
  if ! ug_ssh_other "$(ug_sshd_config_path)" >"$after" || ! cmp -s "$before" "$after"; then rm -f -- "$file"; printf 'the placed ssh file changed the ssh settings of %s or %s; it was taken back\n' "$cfg_owner" "$ug_live_user" >&2; return 1; fi
  placed=$(ug_sshd_user_settings "$(ug_sshd_config_path)" "$cfg_name") || { rm -f -- "$file"; return 1; }
  printf '%s\n' "$placed" | grep -qix "sshd $cfg_name authorizedkeysfile $(ug_keys_file_logical)" || { rm -f -- "$file"; printf 'the placed ssh file does not give %s its key file; it was taken back\n' "$cfg_name" >&2; return 1; }
  return 0
}
ug_ssh_check() {
  local file; file=$(ug_ssh_file_path)
  [[ -f $file && ! -L $file && $(ug_mode_of "$file") == 444 && $(<"$file") == "$(ug_ssh_render)" ]]
}
ug_ssh_undo() {
  local file; file=$(ug_ssh_file_path)
  [[ -e $file || -L $file ]] || return 0
  [[ ! -L $file ]] || { printf '%s is a symlink\n' "$file" >&2; return 1; }
  [[ $(<"$file") == "$(ug_ssh_render)" ]] || { printf '%s does not hold what ug-setup wrote\n' "$file" >&2; return 1; }
  ug_rm_exact "$file"
}
ug_ssh_group_add() {
  local name=$1 added=0 ob=0 lb=0 oa=0 la=0
  if ! ug_ssh_group_exists; then printf 'group %s does not exist; it is not created because that would lock other users out\n' "$ug_ssh_group" >&2; return 1; fi
  ug_ssh_group_member "$cfg_owner" && ob=1; ug_ssh_group_member "$ug_live_user" && lb=1
  ug_group_snap || return 1
  if ! ug_ssh_group_member "$name"; then dseditgroup -o edit -a "$name" -t user "$ug_ssh_group" || { ug_group_restore "$ug_gm_has" "$ug_gm" "$ug_ng_has" "$ug_ng" "$ug_gm2_has" "$ug_gm2"; return 1; }; added=1; fi
  if ! ug_ssh_group_member "$name"; then (( added )) && dseditgroup -o edit -d "$name" -t user "$ug_ssh_group" >/dev/null 2>&1 || true; ug_group_restore "$ug_gm_has" "$ug_gm" "$ug_ng_has" "$ug_ng" "$ug_gm2_has" "$ug_gm2"; return 1; fi
  ug_ssh_group_member "$cfg_owner" && oa=1; ug_ssh_group_member "$ug_live_user" && la=1
  if [[ $oa != "$ob" || $la != "$lb" ]] || ! ug_group_verify add "$name"; then printf 'ssh group edit changed unexpected membership or attributes\n' >&2; ug_group_restore "$ug_gm_has" "$ug_gm" "$ug_ng_has" "$ug_ng" "$ug_gm2_has" "$ug_gm2"; return 1; fi
}
ug_ssh_group_remove() {
  local name=$1 ob=0 lb=0 oa=0 la=0
  ug_ssh_group_exists || return 1
  ug_ssh_group_member "$cfg_owner" && ob=1
  ug_ssh_group_member "$ug_live_user" && lb=1
  ug_group_snap || return 1
  if ug_ssh_group_exists && ug_ssh_group_member "$name"; then dseditgroup -o edit -d "$name" -t user "$ug_ssh_group" || { ug_group_restore "$ug_gm_has" "$ug_gm" "$ug_ng_has" "$ug_ng" "$ug_gm2_has" "$ug_gm2"; return 1; }; fi
  if ug_ssh_group_exists && ug_ssh_group_member "$name"; then printf '%s is still in %s\n' "$name" "$ug_ssh_group" >&2; ug_group_restore "$ug_gm_has" "$ug_gm" "$ug_ng_has" "$ug_ng" "$ug_gm2_has" "$ug_gm2"; return 1; fi
  if ug_ssh_group_exists; then ug_ssh_group_member "$cfg_owner" && oa=1; ug_ssh_group_member "$ug_live_user" && la=1; if [[ $oa != "$ob" || $la != "$lb" ]] || ! ug_group_verify remove "$name"; then printf 'ssh group edit changed unexpected membership or attributes\n' >&2; ug_group_restore "$ug_gm_has" "$ug_gm" "$ug_ng_has" "$ug_ng" "$ug_gm2_has" "$ug_gm2"; return 1; fi; fi
}
