# shellcheck shell=bash

proof_installed_files() {
  local repo=$1 folder=$2 rel
  [[ -f $repo/core/lib/sync-setup.bash && -f $repo/core/lib/tools-setup.bash ]] || return 1
  (
    # shellcheck source=/dev/null
    source "$repo/core/lib/sync-setup.bash" || exit 1
    # shellcheck source=/dev/null
    source "$repo/core/lib/tools-setup.bash" || exit 1
    local name
    for name in "${ug_sync_commands[@]}"; do printf 'bin/%s\n' "$name"; done
    for name in "${ug_tools_commands[@]}"; do printf 'bin/%s\n' "$name"; done
    for name in "${ug_sync_libs[@]}"; do printf 'lib/%s\n' "$name"; done
    for name in "${ug_tools_libs[@]}"; do printf 'lib/%s\n' "$name"; done
    printf 'lib/known_hosts\n'
  ) | LC_ALL=C /usr/bin/sort -u | while IFS= read -r rel; do
    printf '%s/%s\n' "$folder" "$rel"
  done
}
