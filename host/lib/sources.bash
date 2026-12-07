# shellcheck shell=bash

ug_sources_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

ug_source_paths() {
  local file=$1 home=$2 tool=$3
  local pairs path target seen=$'\n'
  pairs=$(ug_read_sources "$file" "$home" "$tool") || return 1
  while IFS=$'\t' read -r path target; do
    [[ -n $path ]] || continue
    case $seen in
      *$'\n'"$path"$'\n'*) continue ;;
    esac
    seen+="$path"$'\n'
    printf '%s\n' "$path"
  done <<<"$pairs"
}

ug_expand_home() {
  case $1 in
    '~') printf '%s\n' "$2" ;;
    '~/'*) printf '%s\n' "$2/${1#\~/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

ug_read_sources() {
  local file=$1 home=$2 tool=$3
  local target_re='^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$'
  local line path target extra prev n
  local -a targets=()
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -n $line && $line != '#'* ]] || continue
    read -r path target extra <<<"$line"
    [[ -n $path ]] || continue
    [[ $path != plugin ]] ||
      { ug_err "$tool" "in $file: \"$line\": plugins are not sources; omp plugins come from omp's github marketplace, Claude plugins from the arkan marketplace, and agy plugins from a .gemini/config/plugins/<name> target"; return 1; }
    [[ -n $target && -z $extra ]] ||
      { ug_err "$tool" "in $file: \"$line\": a source is a repo path and a target, and nothing else"; return 1; }
    path=$(ug_expand_home "$path" "$home")
    [[ $path == /* ]] ||
      { ug_err "$tool" "in $file: $path is not an absolute path or a ~ path"; return 1; }
    [[ $target =~ $target_re ]] ||
      { ug_err "$tool" "in $file: target $target is not a plain relative path"; return 1; }
    case /$target/ in
      */./*|*/../*) ug_err "$tool" "in $file: target $target has a . or .. component"; return 1 ;;
    esac
    [[ $target != .gemini/config/plugins/underground ]] ||
      { ug_err "$tool" "in $file: target $target is reserved for the root-owned underground plugin"; return 1; }
    for (( n=0; n<${#targets[@]}; n++ )); do
      prev=${targets[n]}
      [[ $target != "$prev" ]] ||
        { ug_err "$tool" "in $file: two sources share the target $target"; return 1; }
      case $target in
        "$prev"/*) ug_err "$tool" "in $file: target $target lies inside $prev"; return 1 ;;
      esac
      case $prev in
        "$target"/*) ug_err "$tool" "in $file: target $prev lies inside $target"; return 1 ;;
      esac
    done
    targets+=("$target")
    printf '%s\t%s\n' "$path" "$target"
  done <"$file"
}

ug_format_agy_plugin() {
  local src=$1 out=$2 name=$3 unpack=$4
  local script=$ug_sources_dir/format-agy-plugin.py root
  root=${unpack%/code/bin/*}
  [[ $root != "$unpack" ]] || root=/Library/Underground
  /usr/bin/python3 "$script" "$src" "$out" "$name" "$root"
}

ug_sync_one() {
  local path=$1 target=$2 agent=$3 unpack=$4 src=${5:-}
  local plugin_name tmp rc=0
  if [[ $target == .omp/agent || $target == */.omp/agent ]]; then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-omp.XXXXXX") || return 1
    ( cd / && git -C "$path" archive --format=tar HEAD ) | /usr/bin/tar -xf - -C "$tmp" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp" --harness omp &&
      rm -rf "$tmp/harnesses" "$tmp/home" &&
      ( cd / && /usr/bin/tar -C "$tmp" -cf - . | sudo -n -u "$agent" "$unpack" "$target" ) || rc=$?
    rm -rf -- "$tmp"
    return "$rc"
  elif [[ $target == .pi/agent || $target == */.pi/agent ]]; then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-pi.XXXXXX") || return 1
    ( cd / && git -C "$path" archive --format=tar HEAD ) | /usr/bin/tar -xf - -C "$tmp" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp" --harness pi &&
      rm -rf "$tmp/harnesses" "$tmp/home" &&
      ( cd / && /usr/bin/tar -C "$tmp" -cf - . | sudo -n -u "$agent" "$unpack" "$target" ) || rc=$?
    rm -rf -- "$tmp"
    return "$rc"
  elif [[ $target == .config/opencode ]]; then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-opencode.XXXXXX") || return 1
    mkdir -p "$tmp/src" "$tmp/out" &&
      ( cd / && git -C "$path" archive --format=tar HEAD ) | /usr/bin/tar -xf - -C "$tmp/src" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp/src" --harness opencode &&
      [[ -f $tmp/src/opencode.jsonc ]] &&
      cp "$tmp/src/opencode.jsonc" "$tmp/out/opencode.jsonc" &&
      { [[ ! -f $tmp/src/harnesses/opencode/cli.json ]] || cp "$tmp/src/harnesses/opencode/cli.json" "$tmp/out/cli.json"; } &&
      ( cd / && /usr/bin/tar -C "$tmp/out" -cf - . | sudo -n -u "$agent" "$unpack" "$target" ) || rc=$?
    rm -rf -- "$tmp"
    return "$rc"
  elif [[ $target == .claude ]]; then
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-claude.XXXXXX") || return 1
    mkdir -p "$tmp/src" "$tmp/out" &&
      ( cd / && git -C "$path" archive --format=tar HEAD ) | /usr/bin/tar -xf - -C "$tmp/src" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp/src" --harness claude &&
      { [[ ! -f $tmp/src/CLAUDE.md ]] || cp "$tmp/src/CLAUDE.md" "$tmp/out/CLAUDE.md"; } &&
      { [[ ! -f $tmp/src/settings.json ]] || cp "$tmp/src/settings.json" "$tmp/out/settings.json"; } &&
      { [[ ! -d $tmp/src/skills ]] || cp -R "$tmp/src/skills" "$tmp/out/skills"; } &&
      { [[ ! -d $tmp/src/agents ]] || cp -R "$tmp/src/agents" "$tmp/out/agents"; } &&
      { [[ ! -d $tmp/src/commands ]] || cp -R "$tmp/src/commands" "$tmp/out/commands"; } &&
      ( cd / && /usr/bin/tar -C "$tmp/out" -cf - . | sudo -n -u "$agent" "$unpack" "$target" ) || rc=$?
    rm -rf -- "$tmp"
    return "$rc"
  elif [[ $target == .gemini/config/plugins/* && ${target#.gemini/config/plugins/} != */* ]]; then
    plugin_name=${target#.gemini/config/plugins/}
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-agy.XXXXXX") || return 1
    mkdir -p "$tmp/src" "$tmp/out" &&
      ( cd / && git -C "$path" archive --format=tar HEAD ) | /usr/bin/tar -xf - -C "$tmp/src" &&
      ug_format_agy_plugin "$tmp/src" "$tmp/out" "$plugin_name" "$unpack" &&
      ( cd / && /usr/bin/tar -C "$tmp/out" -cf - . | sudo -n -u "$agent" "$unpack" "$target" ) || rc=$?
    rm -rf -- "$tmp"
    return "$rc"
  else
    ( cd / && git -C "$path" archive --format=tar HEAD | sudo -n -u "$agent" "$unpack" "$target" )
  fi
}

ug_place_home() {
  local path=$1 agent=$2 unpack=$3 tool=$4 tmp file target has_home=0 has_agents=0 rc=0
  local -a files=()
  shift 4
  ! git -C "$path" cat-file -e HEAD:home 2>/dev/null || has_home=1
  ! git -C "$path" cat-file -e HEAD:AGENTS.md 2>/dev/null || has_agents=1
  if (( has_home )); then
    while IFS= read -r file; do
      files+=("$file")
    done < <(git -C "$path" ls-tree -r --name-only HEAD:home)
  fi
  (( ! has_agents )) || files+=(.agents/AGENTS.md)
  for file in ${files[@]+"${files[@]}"}; do
    for target in "$@"; do
      case $file in
        "$target"|"$target"/*) ug_err "$tool" "home file $file lies inside the sync target $target"; return 1 ;;
      esac
    done
  done
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-place.XXXXXX") || return 1
  mkdir -p "$tmp/out" &&
    { (( ! has_home )) || ( cd / && git -C "$path" archive --format=tar HEAD:home ) | /usr/bin/tar -xf - -C "$tmp/out"; } &&
    { (( ! has_agents )) || { mkdir -p "$tmp/out/.agents" && git -C "$path" show HEAD:AGENTS.md >"$tmp/out/.agents/AGENTS.md"; }; } &&
    ( cd / && /usr/bin/tar -C "$tmp/out" -cf - . | sudo -n -u "$agent" "$unpack" --place ) || rc=$?
  rm -rf -- "$tmp"
  return "$rc"
}

ug_target_add() {
  local want=$1 path=$2 n prev
  for ((n = 0; n < ${#targets[@]}; n++)); do
    prev=${targets[n]}
    [[ $want != "$prev" ]] || return 0
    case $want in
      "$prev"/*) return 0 ;;
    esac
    case $prev in
      "$want"/*) return 0 ;;
    esac
  done
  paths+=("$path")
  targets+=("$want")
}

ug_sync_sources() {
  local sources=$1 owner_home=$2 agent=$3 unpack=$4 tool=$5 src=${6:-}
  local -a paths=() targets=() pids=()
  local pairs path target n failed=0 omp_cfg_path= has_agy_cfg=0 has_opencode_cfg=0 has_pi_cfg=0 claude_source=0
  pairs=$(ug_read_sources "$sources" "$owner_home" "$tool") || return 1
  while IFS=$'\t' read -r path target; do
    [[ -n $path ]] || continue
    paths+=("$path") targets+=("$target")
    [[ $target != .omp/agent ]] || omp_cfg_path=$path
    [[ $target != .gemini/config/plugins/agent-config ]] || has_agy_cfg=1
    [[ $target != .config/opencode ]] || has_opencode_cfg=1
    [[ $target != .pi/agent ]] || has_pi_cfg=1
  done <<<"$pairs"
  if [[ -n $omp_cfg_path && $has_agy_cfg -eq 0 ]]; then
    ug_target_add .gemini/config/plugins/agent-config "$omp_cfg_path"
  fi
  if [[ -n $omp_cfg_path && $has_opencode_cfg -eq 0 && -d $omp_cfg_path/harnesses/opencode ]]; then
    ug_target_add .config/opencode "$omp_cfg_path"
  fi
  if [[ -n $omp_cfg_path && $has_pi_cfg -eq 0 && -f $omp_cfg_path/pi-settings.json ]]; then
    ug_target_add .pi/agent "$omp_cfg_path"
  fi
  if [[ -n $omp_cfg_path && -f $omp_cfg_path/skill-repos ]]; then
    while IFS= read -r repo || [[ -n $repo ]]; do
      [[ -n $repo && $repo != '#'* ]] || continue
      repo=$(ug_expand_home "$repo" "$owner_home")
      [[ $repo == /* && -d $repo ]] || continue
      name=${repo##*/}
      [[ $name =~ ^[A-Za-z0-9._-]+$ && $name != underground ]] || continue
      ug_target_add ".agents/$name" "$repo"
      ug_target_add ".gemini/config/plugins/$name" "$repo"
    done <"$omp_cfg_path/skill-repos"
  fi
  if [[ -n $omp_cfg_path ]]; then
    for target in AGENTS.md RULES.md WATCHDOG.md settings.json; do
      [[ ! -f $omp_cfg_path/$target ]] || claude_source=1
    done
    for target in skills agents commands harnesses/claude; do
      [[ ! -d $omp_cfg_path/$target ]] || claude_source=1
    done
  fi
  if [[ $claude_source -eq 1 ]]; then
    ug_target_add .claude "$omp_cfg_path"
  fi
  for (( n=0; n<${#paths[@]}; n++ )); do
    ( ug_sync_one "${paths[n]}" "${targets[n]}" "$agent" "$unpack" "$src" ) &
    pids+=($!)
  done
  for (( n=0; n<${#pids[@]}; n++ )); do
    if wait "${pids[n]}"; then
      printf '%s\n' "${targets[n]}"
    else
      ug_err "$tool" "cannot sync ${paths[n]} to $agent:${targets[n]}; is it a git repository with a HEAD commit, and did host/bin/ug-setup grant the unpack helper?"
      failed=1
    fi
  done
  if [[ -n $omp_cfg_path ]]; then
    if ug_place_home "$omp_cfg_path" "$agent" "$unpack" "$tool" "${targets[@]}"; then
      printf '%s\n' 'home files'
    else
      ug_err "$tool" "cannot place the home/ files and AGENTS.md of $omp_cfg_path"
      failed=1
    fi
  fi
  return $failed
}
