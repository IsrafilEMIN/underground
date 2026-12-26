# shellcheck shell=bash
ug_user_can_list() { sudo -n -u "$1" -H /bin/ls -- "$2" >/dev/null 2>&1; }
# Without this, a sudo that cannot start as the user would look like a closed wall.
ug_user_runs() { sudo -n -u "$1" -H /usr/bin/true >/dev/null 2>&1; }
ug_wall_pairs() {
  local owner=$cfg_owner live=$ug_live_user owner_home=$cfg_owner_home live_home
  live_home=$(dscl . -read "/Users/$live" NFSHomeDirectory 2>/dev/null | sed -n 's/^NFSHomeDirectory: //p') || live_home=/Users/$live
  [[ -n $live_home ]] || live_home=/Users/$live
  printf '%s\t%s\n' "$cfg_name" "$owner_home"
  [[ $live_home == "$owner_home" ]] || printf '%s\t%s\n' "$cfg_name" "$live_home"
  printf '%s\t%s\n' "$live" "$(ug_home_logical)"
}
ug_walls_check() {
  local user target bad=0 extra=''
  while IFS=$'\t' read -r user target; do
    [[ -n $user ]] || continue
    ug_user_runs "$user" || { extra+="cannot run a command as $user; "; bad=1; continue; }
    if ug_user_can_list "$user" "$(ug_path "$target")"; then extra+="$user can list $target; "; bad=1; fi
  done < <(ug_wall_pairs)
  [[ -z $extra ]] || { printf '%s\n' "${extra%; }" >&2; return 1; }
  return "$bad"
}
