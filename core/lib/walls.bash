# shellcheck shell=bash
ug_user_can_list() { sudo -n -u "$1" -H /bin/ls -- "$2" >/dev/null 2>&1; }
ug_user_runs() { sudo -n -u "$1" -H /usr/bin/true >/dev/null 2>&1; }
ug_wall_pairs() {
  local live_home
  live_home=$(ug_user_attr "$ug_live_user" NFSHomeDirectory) || live_home=/Users/$ug_live_user
  [[ -n $live_home ]] || live_home=/Users/$ug_live_user
  printf '%s\t%s\n' "$cfg_name" "$cfg_owner_home"
  [[ $live_home == "$cfg_owner_home" ]] || printf '%s\t%s\n' "$cfg_name" "$live_home"
  printf '%s\t%s\n' "$ug_live_user" "$(ug_home_logical)"
}
ug_walls_check() {
  local user target extra=''
  while IFS=$'\t' read -r user target; do
    [[ -n $user ]] || continue
    ug_user_runs "$user" || { extra+="cannot run a command as $user; "; continue; }
    ug_user_can_list "$user" "$(ug_path "$target")" && extra+="$user can list $target; "
  done < <(ug_wall_pairs)
  [[ -z $extra ]] || { printf '%s\n' "${extra%; }" >&2; return 1; }
}
