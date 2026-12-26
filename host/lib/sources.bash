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
      { ug_err "$tool" "in $file: \"$line\": plugins are not sources; omp plugins come from omp's github marketplace"; return 1; }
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
    case $target in
      .config/opencode|.claude) continue ;;
    esac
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
    case $target in
      .agents/*)
        [[ ${target#.agents/} =~ ^[A-Za-z0-9._-]+$ ]] ||
          { ug_err "$tool" "in $file: target $target is not a supported sync target"; return 1; }
        ;;
      .omp/agent|*/.omp/agent) ;;
      *) ug_err "$tool" "in $file: target $target is not a supported sync target"; return 1 ;;
    esac
    targets+=("$target")
    printf '%s\t%s\n' "$path" "$target"
  done <"$file"
}

ug_engine_configured() {
  local path=$1 file text
  for file in models.yml harnesses/omp/models.yml; do
    text=$(git -C "$path" show "HEAD:$file" 2>/dev/null) || continue
    if grep -qE 'STRATA_API_KEY|engine-key|@ENGINE_MODEL@' <<<"$text"; then
      return 0
    fi
  done
  return 1
}

ug_engine_urls() {
  local engine=$1 root
  [[ $engine =~ ^http://[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]{1,5})?(/[A-Za-z0-9._~-]+)*$ ]] || return 1
  root=$engine
  [[ $root != */v1 ]] || root=${root%/v1}
  printf '%s\n%s\n' "$engine/models" "$root/props"
}

ug_engine_fetch() {
  local url=$1 key=$2 out=$3 headers rc=0 config_headers
  [[ -n $key && $key != *[[:cntrl:]]* ]] || return 1
  headers=$(mktemp "${TMPDIR:-/tmp}/ug-engine-headers.XXXXXX") || return 1
  config_headers=${headers//\\/\\\\}
  config_headers=${config_headers//\"/\\\"}
  printf 'url = "%s"\ndump-header = "%s"\nconnect-timeout = 3\nmax-time = 8\nsilent\nshow-error\nfail\nheader = "@/dev/fd/4"\n' \
    "$url" "$config_headers" |
    env -u http_proxy -u https_proxy -u all_proxy -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY \
      curl --disable --globoff --noproxy '*' --max-redirs 0 --proto '=http' --config - >"$out" 2>/dev/null \
      4< <(printf 'Authorization: Bearer %s\n' "$key")
  rc=$?
  if (( rc != 0 )); then
    rm -f -- "$headers"
    return "$rc"
  fi
  if [[ -s $headers ]] && ! awk '/^HTTP\// { code=$2 } END { gsub(/\r/, "", code); exit !(code ~ /^2[0-9][0-9]$/) }' "$headers"; then
    rm -f -- "$headers"
    return 22
  fi
  rm -f -- "$headers"
  return 0
}

ug_engine_discover() {
  local sources=$1 owner_home=$2 data=$3 tool=$4
  local pairs path target omp_cfg= engine= urls= models_url= props_url= base= key key_file
  local tmp props_tmp entry model context max_output input n_ctx cache_json
  pairs=$(ug_read_sources "$sources" "$owner_home" "$tool") || return 0
  while IFS=$'\t' read -r path target; do
    [[ $target != .omp/agent ]] || { omp_cfg=$path; break; }
  done <<<"$pairs"
  [[ -n $omp_cfg ]] || return 0
  ug_engine_configured "$omp_cfg" || return 0
  engine=$(ug_fact engine_url 2>/dev/null) || {
    ug_err "$tool" "engine discovery: host/facts has no engine_url; keeping the cached engine models"
    return 0
  }
  urls=$(ug_engine_urls "$engine") || {
    ug_err "$tool" "engine discovery: host/facts engine_url is invalid; keeping the cached engine models"
    return 0
  }
  models_url=${urls%%$'\n'*}
  props_url=${urls#*$'\n'}
  base=$engine
  key_file=$data/engine-key
  if [[ ! -r $key_file ]]; then
    ug_err "$tool" "engine discovery: no readable $key_file; keeping the cached engine models"
    return 0
  fi
  key=$(tr -d '[:space:]' <"$key_file") || return 0
  if [[ -z $key ]]; then
    ug_err "$tool" "engine discovery: $key_file is empty; keeping the cached engine models"
    return 0
  fi
  tmp=$(mktemp "${TMPDIR:-/tmp}/ug-engine-models.XXXXXX") || return 0
  if ! ug_engine_fetch "$models_url" "$key" "$tmp"; then
    ug_err "$tool" "engine discovery: cannot read $models_url; keeping the cached engine models"
    rm -f "$tmp"
    return 0
  fi
  entry=$(jq -ce '
    def loaded_status:
      (.status? | if type == "object" then .value else null end) // "loaded";
    def clean_input:
      if type == "array" then
        reduce .[] as $kind ([];
          if ($kind == "text" or $kind == "image") and (index($kind) == null) then . + [$kind] else . end
        )
        | if length == 0 then null else . end
      else null end;
    if type != "object" or (.data? | type) != "array" then error("data") else . end
    | [.data[] | select(type == "object" and (loaded_status == "loaded"))] as $loaded
    | if ($loaded | length) != 1 then error("loaded") else $loaded[0] end
    | .id as $id
    | if ($id | type) != "string" or ($id | test("\\A[A-Za-z0-9][A-Za-z0-9._-]*\\z") | not) then error("id") else . end
    | {model: .id,
       context: (.limit.context // .max_model_len // .context_length // .meta.n_ctx // null),
       maxOutput: (.limit.output // .max_output_tokens // null),
       input: (((.architecture? | if type == "object" then .input_modalities else null end) // .input_modalities?) | clean_input)}
  ' "$tmp" 2>/dev/null) || entry=
  rm -f "$tmp"
  if [[ -z $entry || $entry == null ]]; then
    ug_err "$tool" "engine discovery: $models_url has no single loaded model with a safe id; keeping the cached engine models"
    return 0
  fi
  model=$(jq -r '.model // empty' <<<"$entry")
  context=$(jq -r '.context // empty' <<<"$entry")
  max_output=$(jq -r '.maxOutput // empty' <<<"$entry")
  input=$(jq -c '.input // null' <<<"$entry")
  if [[ ! $model =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
    ug_err "$tool" "engine discovery: $models_url has no safe model id; keeping the cached engine models"
    return 0
  fi
  props_tmp=$(mktemp "${TMPDIR:-/tmp}/ug-engine-props.XXXXXX") || return 0
  if ug_engine_fetch "$props_url" "$key" "$props_tmp"; then
    n_ctx=$(jq -r '.default_generation_settings.n_ctx // empty' "$props_tmp" 2>/dev/null) || n_ctx=
    [[ ! $n_ctx =~ ^[1-9][0-9]*$ ]] || context=$n_ctx
  fi
  rm -f "$props_tmp"
  cache_json=$(jq -c --arg base "$base" --arg model "$model" \
    --argjson context "${context:-null}" --argjson maxOutput "${max_output:-null}" --argjson input "$input" \
    '.providers.strata = ({baseUrl: $base, model: $model, context: $context, maxOutput: $maxOutput}
      + (if $input == null then {} else {input: $input} end))' \
    <<<'{"version":1,"providers":{}}') || return 0
  tmp=$(mktemp "$data/.engine-models.XXXXXX") || {
    ug_err "$tool" "engine discovery: cannot write $data/engine-models.json; keeping the cached engine models"
    return 0
  }
  if printf '%s\n' "$cache_json" >"$tmp" && chmod 600 "$tmp" && mv -f "$tmp" "$data/engine-models.json"; then
    return 0
  fi
  rm -f "$tmp"
  ug_err "$tool" "engine discovery: cannot write $data/engine-models.json; keeping the cached engine models"
  return 0
}

ug_sync_file_hash() {
  local file=$1
  if [[ -f $file && -r $file ]]; then
    shasum -a 256 "$file" | cut -d' ' -f1
  else
    printf 'missing\n'
  fi
}

ug_sync_core_inputs() {
  local src=$1
  printf 'ug-sync\t%s\nsources.bash\t%s\n' \
    "$(ug_sync_file_hash "$src/host/bin/ug-sync")" \
    "$(ug_sync_file_hash "$src/host/lib/sources.bash")"
}

ug_sync_fingerprint() {
  local kind=$1 head=$2 target=$3 inputs=$4 extra=${5:-}
  printf '%s\nhead=%s\ntarget=%s\n%s\nextra=%s\n' "$kind" "$head" "$target" "$inputs" "$extra" |
    shasum -a 256 | cut -d' ' -f1
}

ug_sync_kind() {
  case $1 in
    .omp/agent|*/.omp/agent) printf 'format\n' ;;
    *) printf 'raw\n' ;;
  esac
}

ug_sync_current() {
  local agent=$1 unpack=$2 target=$3 key=$4
  [[ $key =~ ^[0-9a-f]{64}$ ]] || return 1
  ( cd / && sudo -n -u "$agent" "$unpack" --current "$target" "$key" </dev/null >/dev/null 2>&1 )
}

ug_sync_check_legacy() {
  local path=$1 rev=$2 models= has_native_file=0
  [[ -x /usr/bin/ruby ]] || { printf 'cannot read models.yml: ruby is missing\n'; return 1; }
  models=$(git -C "$path" show "$rev:models.yml" 2>/dev/null) || models=
  git -C "$path" cat-file -e "$rev:harnesses/omp/models.yml" 2>/dev/null && has_native_file=1
  printf '%s\n' "$models" |
    /usr/bin/ruby -ryaml -e '
      begin
        doc = YAML.safe_load(STDIN.read)
      rescue Psych::Exception => e
        warn "cannot read models.yml: #{e.message}"
        exit 1
      end
      if doc.is_a?(Hash) && doc.key?("native")
        warn "unsupported config format: native is no longer supported; use the legacy omp config layout"
        exit 1
      elsif ARGV[0] == "1"
        warn "unsupported config format: harnesses/omp/models.yml is no longer supported; use the legacy omp config layout"
        exit 1
      elsif doc.is_a?(Hash) && doc["schema"] == 2
        warn "unsupported config format: schema 2 is no longer supported; use the legacy omp config layout"
        exit 1
      end
    ' "$has_native_file" 2>&1
}

ug_sync_export() {
  local path=$1 rev=$2 out=$3
  ( cd / && git -C "$path" archive --format=tar "$rev" ) >"$out"
}

ug_sync_pack() {
  local dir=$1 out=$2
  /usr/bin/tar -C "$dir" -cf "$out" .
}

ug_sync_deliver() {
  local agent=$1 unpack=$2 target=$3 key=$4 out=$5
  ( cd / && sudo -n -u "$agent" "$unpack" "$target" "$key" <"$out" )
}

ug_sync_one() {
  local path=$1 target=$2 agent=$3 unpack=$4 src=${5:-} discovered=${6:-} core=${7:-} format=${8:-}
  local tmp tar rc=0 rev key kind
  rev=$(git -C "$path" rev-parse --verify --quiet HEAD 2>/dev/null) || return 1
  [[ -n $rev ]] || return 1
  kind=$(ug_sync_kind "$target")
  case $kind in
    format) key=$(ug_sync_fingerprint format "$rev" "$target" "$format") ;;
    *) key=$(ug_sync_fingerprint raw "$rev" "$target" "$core") ;;
  esac
  ug_sync_current "$agent" "$unpack" "$target" "$key" && return 0
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-target.XXXXXX") || return 1
  tar=$(mktemp "${TMPDIR:-/tmp}/ug-sync-tar.XXXXXX") || { rm -rf "$tmp"; return 1; }
  if [[ $target == .omp/agent || $target == */.omp/agent ]]; then
    ug_sync_export "$path" "$rev" "$tar" &&
      /usr/bin/tar -xf "$tar" -C "$tmp" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp" --discovered "$discovered" --harness omp &&
      rm -f "$tmp/tools.yml" &&
      rm -rf "$tmp/harnesses" "$tmp/home" "$tmp/dream" "$tmp/carly" &&
      ug_sync_pack "$tmp" "$tar" &&
      ug_sync_deliver "$agent" "$unpack" "$target" "$key" "$tar" || rc=$?
  else
    ug_sync_export "$path" "$rev" "$tar" &&
      ug_sync_deliver "$agent" "$unpack" "$target" "$key" "$tar" || rc=$?
  fi
  rm -rf -- "$tmp"
  rm -f -- "$tar"
  (( rc == 0 )) || return "$rc"
  printf '%s\n' "$target"
}

ug_place_shared_files() {
  local path=$1 rev=$2 out=$3 name rc=0
  shift 3
  mkdir -p "$out" || return 1
  for name in "$@"; do
    git -C "$path" show "$rev:$name" >"$out/$name" || rc=1
  done
  return "$rc"
}

ug_place_home() {
  local path=$1 agent=$2 unpack=$3 tool=$4 tmp tar file target has_home=0 has_shared=0 rc=0
  local -a files=() shared=()
  local rev key src
  shift 4
  src=$(cd "$ug_sources_dir/../.." && pwd -P) || return 1
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-place.XXXXXX") || return 1
  tar=$(mktemp "${TMPDIR:-/tmp}/ug-sync-tar.XXXXXX") || { rm -rf "$tmp"; return 1; }
  rev=$(git -C "$path" rev-parse --verify --quiet HEAD 2>/dev/null) || {
    ug_err "$tool" "cannot read $path; is it a git repository with a HEAD commit?"
    rm -rf -- "$tmp"
    rm -f -- "$tar"
    return 1
  }
  [[ -n $rev ]] || rev=HEAD
  if ! git -C "$path" ls-tree -r -z --name-only "$rev" -- home AGENTS.md RULES.md WATCHDOG.md >"$tmp/list" 2>/dev/null; then
    ug_err "$tool" "cannot read $path; is it a git repository with a HEAD commit?"
    rm -rf -- "$tmp"
    rm -f -- "$tar"
    return 1
  fi
  while IFS= read -r -d '' file; do
    case $file in
      home/*) files+=("${file#home/}"); has_home=1 ;;
      AGENTS.md|RULES.md|WATCHDOG.md) files+=(".agents/$file"); shared+=("$file"); has_shared=1 ;;
    esac
  done <"$tmp/list"
  for file in ${files[@]+"${files[@]}"}; do
    for target in "$@"; do
      case $file in
        "$target"|"$target"/*) ug_err "$tool" "home file $file lies inside the sync target $target"; rm -rf -- "$tmp"; rm -f -- "$tar"; return 1 ;;
      esac
    done
  done
  key=$(ug_sync_fingerprint place "$rev" --place "$(ug_sync_core_inputs "$src")")
  if ug_sync_current "$agent" "$unpack" --place "$key"; then
    rm -rf -- "$tmp"
    rm -f -- "$tar"
    return 0
  fi
  mkdir -p "$tmp/out" &&
    { (( ! has_home )) || { ug_sync_export "$path" "$rev:home" "$tar" && /usr/bin/tar -xf "$tar" -C "$tmp/out"; }; } &&
    { (( ! has_shared )) || ug_place_shared_files "$path" "$rev" "$tmp/out/.agents" "${shared[@]}"; } &&
    ug_sync_pack "$tmp/out" "$tar" &&
    ug_sync_deliver "$agent" "$unpack" --place "$key" "$tar" || rc=$?
  rm -rf -- "$tmp"
  rm -f -- "$tar"
  (( rc == 0 )) || return "$rc"
  printf '%s\n' 'home files'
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

ug_dream_export() {
  local repo=$1 rev=$2 out=$3 name marker
  while IFS='|' read -r name marker; do
    git -C "$repo" cat-file blob "$rev:dream/$name.md" >"$out/$name.md" 2>/dev/null ||
      { printf 'dream/%s.md is missing' "$name"; return 1; }
    grep -Fq -- "$marker" "$out/$name.md" ||
      { printf 'dream/%s.md does not ask for %s, which the dream program reads' "$name" "$marker"; return 1; }
  done <<'EOF'
instructions|Summary:
instructions|Window:
instructions|## Proposals
instructions|~~~diff
instructions|Status: pending
instructions|## Memory files
instructions|{"complaints":
research|{"complaints":
report|Summary:
report|## Memory files
complaint-rule|{"rules":
complaint-keep|{"lost":
complaint-check|{"broken":
EOF
}

ug_sync_dream() {
  local repo=$1 rev=$2 tool=$3 dest tmp problem file rc=0
  dest=$(ug_fact root)/dream
  [[ -d $dest && -O $dest ]] || return 0
  git -C "$repo" cat-file -e "$rev:dream" 2>/dev/null || return 0
  tmp=$(mktemp -d "$dest/.new.XXXXXX") || return 1
  if problem=$(ug_dream_export "$repo" "$rev" "$tmp"); then
    for file in "$tmp"/*.md; do
      cmp -s "$file" "$dest/${file##*/}" && continue
      chmod 444 "$file" && mv -f "$file" "$dest/" || rc=1
    done
  else
    ug_err "$tool" "$repo: $problem; the installed dream instructions stay"
    rc=1
  fi
  rm -rf -- "$tmp"
  return "$rc"
}

ug_sync_tern() {
  local repo=$1 rev=$2 owner_home=$3 agent=$4 unpack=$5
  local path=backups/tern/settings.json helper=${unpack%/*}/tern-settings.rb entry settings
  entry=$(git -C "$repo" ls-tree "$rev" -- "$path") || return 1
  [[ -n $entry ]] || return 0
  [[ $entry == 100* && -f $helper && ! -L $helper ]] || {
    printf 'ug-sync: expected a regular %s and an installed tern-settings.rb; check the source and run host/bin/ug-agent-setup\n' "$path" >&2
    return 1
  }
  settings=$(git -C "$repo" show "$rev:$path") || return 1
  sudo -n -u "$agent" "$unpack" --tern-settings <<<"$settings" &&
    /usr/bin/ruby "$helper" "$owner_home" <<<"$settings"
}

ug_sync_sources() {
  local sources=$1 owner_home=$2 agent=$3 unpack=$4 tool=$5 src=${6:-} discovered=${7:-}
  local -a paths=() targets=() pids=()
  local pairs path target n failed=0 omp_cfg_path=
  local snapshot core format root primary_rev= err=
  pairs=$(ug_read_sources "$sources" "$owner_home" "$tool") || return 1
  while IFS=$'\t' read -r path target; do
    [[ $target != .omp/agent ]] || omp_cfg_path=$path
  done <<<"$pairs"
  if [[ -n $omp_cfg_path ]]; then
    primary_rev=$(git -C "$omp_cfg_path" rev-parse --verify --quiet HEAD 2>/dev/null) || primary_rev=
    if [[ -n $primary_rev ]]; then
      if ! err=$(ug_sync_check_legacy "$omp_cfg_path" "$primary_rev"); then
        ug_err "$tool" "$omp_cfg_path: $err"
        return 1
      fi
    fi
  fi
  snapshot=$(mktemp "${TMPDIR:-/tmp}/ug-sync-engine.XXXXXX") || {
    ug_err "$tool" "cannot snapshot $discovered"
    return 1
  }
  if [[ -n $discovered && -e $discovered ]]; then
    if ! { [[ -r $discovered ]] && cat -- "$discovered" >"$snapshot"; }; then
      ug_err "$tool" "cannot read $discovered; not rendering an empty engine cache"
      rm -f "$snapshot"
      return 1
    fi
  elif ! printf '{}\n' >"$snapshot"; then
    ug_err "$tool" "cannot write $snapshot; not rendering an empty engine cache"
    rm -f "$snapshot"
    return 1
  fi
  if [[ ! -s $snapshot ]] && ! printf '{}\n' >"$snapshot"; then
    ug_err "$tool" "cannot write $snapshot; not rendering an empty engine cache"
    rm -f "$snapshot"
    return 1
  fi
  root=$(ug_fact root 2>/dev/null) || root=
  core=$(ug_sync_core_inputs "$src")
  format=$(printf '%s\nconfig-format.rb\t%s\nfacts\t%s\nroot\t%s\nengine-models.json\t%s\n' \
    "$core" \
    "$(ug_sync_file_hash "$src/host/lib/config-format.rb")" \
    "$(ug_sync_file_hash "$src/host/facts")" \
    "$root" \
    "$(ug_sync_file_hash "$snapshot")")
  format+=$(printf '\nengine-binding.rb\t%s' "$(ug_sync_file_hash "$src/host/lib/engine-binding.rb")")
  while IFS=$'\t' read -r path target; do
    [[ -n $path ]] || continue
    paths+=("$path") targets+=("$target")
  done <<<"$pairs"
  if [[ -n $omp_cfg_path && -f $omp_cfg_path/skill-repos ]]; then
    while IFS= read -r repo || [[ -n $repo ]]; do
      [[ -n $repo && $repo != '#'* ]] || continue
      repo=$(ug_expand_home "$repo" "$owner_home")
      [[ $repo == /* && -d $repo ]] || continue
      name=${repo##*/}
      [[ $name =~ ^[A-Za-z0-9._-]+$ && $name != underground ]] || continue
      ug_target_add ".agents/$name" "$repo"
    done <"$omp_cfg_path/skill-repos"
  fi
  if [[ -n $omp_cfg_path ]]; then
    if ! ug_place_home "$omp_cfg_path" "$agent" "$unpack" "$tool" "${targets[@]}"; then
      ug_err "$tool" "cannot place the home/ files and AGENTS.md, RULES.md and WATCHDOG.md of $omp_cfg_path"
      failed=1
    fi
  fi
  for (( n=0; n<${#paths[@]}; n++ )); do
    ( ug_sync_one "${paths[n]}" "${targets[n]}" "$agent" "$unpack" "$src" "$snapshot" "$core" "$format" ) &
    pids+=($!)
  done
  for (( n=0; n<${#pids[@]}; n++ )); do
    if ! wait "${pids[n]}"; then
      ug_err "$tool" "cannot sync ${paths[n]} to $agent:${targets[n]}; is it a git repository with a HEAD commit, and did host/bin/ug-setup grant the unpack helper?"
      failed=1
    fi
  done
  rm -f "$snapshot"
  if (( ! failed )) && [[ -n $primary_rev ]]; then
    ug_sync_dream "$omp_cfg_path" "$primary_rev" "$tool" || failed=1
    ug_sync_tern "$omp_cfg_path" "$primary_rev" "$owner_home" "$agent" "$unpack" || return 1
  fi
  return $failed
}

ug_sync_secret_check() {
  local text=$1 pattern_file=$2
  [[ -r $pattern_file ]] || return 0
  if printf '%s\n' "$text" | grep -qEf "$pattern_file"; then
    return 1
  fi
  return 0
}

# True when the server answered and said no: waiting does not help then.
# Sorts a failed git call by its message: 68 the server said no, 69 the server
# cannot be reached, 70 anything else. Only 69 can pass by itself.
ug_sync_git_error() {
  ug_sync_refused "$1" && return 68
  grep -qiE 'could not resolve|timed out|timeout|connection (refused|reset|closed)|network is (unreachable|down)|no route to host|failed to connect|couldn.t connect' "$1" &&
    return 69
  return 70
}

ug_sync_refused() {
  grep -qiE 'authentication failed|permission denied|could not read username|repository not found|access denied|remote branch .* not found' "$1"
}

# Prints the main branch as the server names it now. A local note about it can be
# old, so there is no fallback: 66 means that the server names none.
ug_sync_server_branch() {
  local url=$1 timeout_sec=$2 err=$3 rc=0 branch
  # Into a file: a child that outlives the limit could keep a pipe open.
  GIT_TERMINAL_PROMPT=0 timeout -k 5 "$timeout_sec" git ls-remote --symref "$url" HEAD >"$err.out" 2>"$err" </dev/null || rc=$?
  (( rc != 124 && rc != 137 )) || return 124
  (( rc == 0 )) || { ug_sync_git_error "$err"; return; }
  branch=$(awk '$1 == "ref:" && $3 == "HEAD" { sub("^refs/heads/", "", $2); print $2; exit }' "$err.out")
  [[ -n $branch ]] || return 66
  printf '%s\n' "$branch"
}

ug_sync_fetch_remote() {
  local repo_url=$1 mirror=$2 timeout_sec=${3:-60} tool=${4:-ug-sync} branch=${5:-main}
  local old_head= new_head= rc=0
  local -a run=(timeout -k 5 "$timeout_sec")
  local -x GIT_TERMINAL_PROMPT=0
  command -v timeout >/dev/null ||
    { ug_err "$tool" 'this system has no timeout program, so a fetch would have no limit; nothing fetched'; return 78; }
  if [[ ! -d $mirror/.git && ! -f $mirror/HEAD ]]; then
    mkdir -p "$(dirname "$mirror")" || return 1
    rm -rf -- "$mirror.new"
    "${run[@]}" git clone --quiet --branch "$branch" --single-branch "$repo_url" "$mirror.new" >/dev/null 2>"$mirror.err" || rc=$?
    if (( rc == 124 )); then
      ug_err "$tool" "fetch timed out after ${timeout_sec}s for $repo_url"
      return 124
    elif (( rc != 0 )); then
      ug_err "$tool" "cannot clone $repo_url (exit $rc)"
      ug_sync_git_error "$mirror.err"
      return
    fi
    mv -- "$mirror.new" "$mirror"
    return
  fi
  old_head=$(git -C "$mirror" rev-parse --verify --quiet HEAD 2>/dev/null) || old_head=
  "${run[@]}" git -C "$mirror" fetch --quiet origin "$branch" >/dev/null 2>"$mirror.err" || rc=$?
  if (( rc == 124 )); then
    ug_err "$tool" "fetch timed out after ${timeout_sec}s for $repo_url"
    return 124
  elif (( rc != 0 )); then
    ug_err "$tool" "cannot fetch $repo_url (exit $rc)"
    ug_sync_git_error "$mirror.err"
    return
  fi
  new_head=$(git -C "$mirror" rev-parse --verify --quiet FETCH_HEAD 2>/dev/null) || new_head=
  if [[ -z $new_head ]]; then
    ug_err "$tool" "missing FETCH_HEAD after fetching $repo_url"
    return 69
  fi
  if [[ -n $old_head && $old_head != "$new_head" ]]; then
    if ! git -C "$mirror" merge-base --is-ancestor "$old_head" "$new_head" >/dev/null 2>&1; then
      ug_err "$tool" "refused rewritten history for $repo_url ($old_head is not an ancestor of $new_head)"
      return 2
    fi
  fi
  git -C "$mirror" merge --ff-only --quiet "$new_head" >/dev/null 2>&1 || {
    ug_err "$tool" "cannot fast-forward $mirror to $new_head"
    return 2
  }
  return 0
}

# Writes to $5 the source list to deliver from: a source whose origin is on a
# server is replaced by our own fetched copy, any other source stays as it is.
# Adds "<problem id><TAB><text>" lines to $6, "<name><TAB><text>" facts to $7, and
# to $8 the id of each problem that it looked for and did not find.
# The owner's folder is never changed.
ug_sync_fetch_sources() {
  local sources=$1 owner_home=$2 data=$3 tool=$4 out=$5 problems=$6 facts=$7 good=$8
  local pairs path target url branch known mirror rc stays old head seconds used=$'\n'
  seconds=$(ug_fact fetch_seconds 2>/dev/null) || seconds=60
  pairs=$(ug_read_sources "$sources" "$owner_home" "$tool") || return 1
  : >"$out" || return 1
  while IFS=$'\t' read -r path target; do
    [[ -n $path ]] || continue
    url=$(git -C "$path" config --get remote.origin.url 2>/dev/null) || url=
    case $url in
      https://* | ssh://* | file://* | git@*:*) ;;
      *)
        # Read from its folder, so no problem of a server can be left.
        for known in unreachable no-access branch-unknown branch-changed history-rewritten fetch-failed; do
          printf '%s:%s\n' "$known" "$target" >>"$good"
        done
        printf '%s %s\n' "$path" "$target" >>"$out"
        continue
        ;;
    esac
    mirror=$data/fetched/$(printf '%s' "$url" | shasum -a 256 | cut -c 1-16)
    mkdir -p "$data/fetched" || return 1
    used+=$mirror$'\n'
    stays='the last good version stays'
    [[ -d $mirror ]] || stays='it was never fetched, so nothing of it is delivered'
    rc=0
    known=
    [[ ! -d $mirror ]] || known=$(git -C "$mirror" symbolic-ref --quiet --short HEAD) || known=
    branch=$(ug_sync_server_branch "$url" "$seconds" "$mirror.err") || rc=$?
    # Any answer but "no connection" means that the server can be reached again.
    case $rc in 0 | 66 | 68 | 70) printf 'unreachable:%s\n' "$target" >>"$good" ;; esac
    case $rc in 0 | 66) printf 'no-access:%s\n' "$target" >>"$good" ;; esac
    (( rc != 0 )) || printf 'branch-unknown:%s\n' "$target" >>"$good"
    if (( rc == 0 )) && [[ -n $known && $known != "$branch" ]]; then
      printf 'branch-changed:%s\tthe main branch of %s on the server is now %s, before it was %s; %s\n' \
        "$target" "$target" "$branch" "$known" "$stays" >>"$problems"
      printf 'fetch-failed:%s\n' "$target" >>"$good"
      printf '%s %s\n' "$mirror" "$target" >>"$out"
      continue
    fi
    (( rc != 0 )) || printf 'branch-changed:%s\n' "$target" >>"$good"
    (( rc != 0 )) || ug_sync_fetch_remote "$url" "$mirror" "$seconds" "$tool" "$branch" || rc=$?
    # git works again when the server gave a clear answer, also a bad one. Without a
    # connection nobody knows, so then an earlier error does not count as solved.
    case $rc in 0 | 2 | 66 | 68) printf 'fetch-failed:%s\n' "$target" >>"$good" ;; esac
    case $rc in
      0)
        printf 'history-rewritten:%s\n' "$target" >>"$good"
        head=$(git -C "$path" rev-parse --verify --quiet HEAD) || head=
        if [[ -n $head ]] && ! git -C "$mirror" merge-base --is-ancestor "$head" HEAD 2>/dev/null; then
          printf 'not pushed\t%s has commits that are not on %s of the server; the agent does not get them\n' "$path" "$branch" >>"$facts"
        fi
        ;;
      66) printf 'branch-unknown:%s\tthe server names no main branch for %s; %s\n' "$target" "$target" "$stays" >>"$problems" ;;
      2) printf 'history-rewritten:%s\tthe history of %s on the server was rewritten; %s\n' "$target" "$target" "$stays" >>"$problems" ;;
      68) printf 'no-access:%s\tthe server refused the login or does not have the source of %s; %s\n' "$target" "$target" "$stays" >>"$problems" ;;
      69 | 124) printf 'unreachable:%s\tcannot fetch the source of %s; %s\n' "$target" "$target" "$stays" >>"$problems" ;;
      *) printf 'fetch-failed:%s\tcannot fetch the source of %s (exit %s); %s\n' "$target" "$target" "$rc" "$stays" >>"$problems" ;;
    esac
    [[ ! -d $mirror ]] || printf '%s %s\n' "$mirror" "$target" >>"$out"
  done <<<"$pairs"
  # Copies of sources that are no longer in the list.
  for old in "$data"/fetched/*; do
    known=${old##*/}
    [[ -e $old && $used != *$'\n'"$data/fetched/${known%%.*}"$'\n'* ]] || continue
    rm -rf -- "$old"
  done
}

# Every YAML and JSON file of the config repo must parse before anything of it is
# delivered. Prints the first broken file. $3 remembers the last good commit.
ug_sync_check_config() {
  local repo=$1 rev=$2 checked=$3 tmp rc=0
  [[ ! -f $checked || $(<"$checked") != "$rev" ]] || return 0
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-check.XXXXXX") || return 1
  # The messages name the file only: a parser could quote a secret from it.
  git -C "$repo" archive --format=tar "$rev" | /usr/bin/tar -xf - -C "$tmp" &&
    /usr/bin/ruby -ryaml -rjson -e '
      Dir.chdir(ARGV[0])
      Dir.glob("**/*.{yml,yaml,json}", File::FNM_DOTMATCH).sort.each do |file|
        next if File.symlink?(file) || !File.file?(file)
        text = File.read(file, encoding: "UTF-8")
        begin
          file.end_with?(".json") ? JSON.parse(text) : YAML.parse_stream(text)
        rescue Psych::SyntaxError => e
          puts "#{file} is not valid YAML (line #{e.line})"
          exit 1
        rescue JSON::ParserError, ArgumentError, EncodingError
          puts "#{file} is not valid"
          exit 1
        end
      end
    ' "$tmp" || rc=1
  rm -rf -- "$tmp"
  (( rc == 0 )) || return 1
  printf '%s\n' "$rev" >"$checked"
}

ug_sync_alert() {
  local alert_cmd=$1 program=$2 event=$3 id=$4 text=$5 do_hint=$6 since=$7 state_file=$8 pattern_file=$9
  local payload tmp safe_text=$text active=0 state_dir
  [[ -n $alert_cmd ]] || return 0
  [[ $event == begin || $event == end ]] || return 64
  state_dir=${state_file%/*}
  [[ -d $state_dir ]] || mkdir -p "$state_dir" || return 1
  if [[ -f $state_file ]] && grep -qxF "$id" "$state_file" 2>/dev/null; then
    active=1
  fi
  if [[ $event == begin && $active == 1 ]]; then
    return 0
  fi
  if [[ $event == end && $active == 0 ]]; then
    return 0
  fi
  if ! ug_sync_secret_check "$safe_text" "$pattern_file"; then
    safe_text='message redacted: matched secret pattern'
  fi
  payload=$(jq -c -n \
    --argjson format 1 \
    --arg program "$program" \
    --arg event "$event" \
    --arg id "$id" \
    --arg text "$safe_text" \
    --arg do "$do_hint" \
    --arg since "$since" \
    '{format:$format,program:$program,event:$event,id:$id,text:$text,do:$do,since:$since}') || return 1
  if ! printf '%s\n' "$payload" | timeout -k 5 30 bash -c "$alert_cmd" >/dev/null 2>&1; then
    return 1
  fi
  tmp=$(mktemp "$state_dir/.alerts.XXXXXX") || return 1
  if [[ $event == begin ]]; then
    { [[ ! -f $state_file ]] || cat "$state_file"; printf '%s\n' "$id"; } | sort -u >"$tmp"
  else
    { [[ ! -f $state_file ]] || grep -vxF "$id" "$state_file" || true; } >"$tmp"
  fi
  chmod 600 "$tmp" && mv -f -- "$tmp" "$state_file"
}

ug_sync_write_status() {
  # $5: a file with one line per message: id, text and what to do, with tabs between.
  # $6: a file with one line per further fact: name and text, with a tab between.
  local status_file=$1 state=$2 commit=$3 checked_at=$4 messages=${5:-} facts=${6:-}
  local dir tmp payload
  dir=${status_file%/*}
  [[ -d $dir ]] || mkdir -p "$dir" || return 1
  [[ ! -L $status_file ]] || return 1
  [[ -n $messages && -e $messages ]] || messages=/dev/null
  [[ -n $facts && -e $facts ]] || facts=/dev/null
  payload=$(jq -c -R -s \
    --arg state "$state" --arg commit "$commit" --arg checked_at "$checked_at" --arg more "$(<"$facts")" \
    '{format: 1, program: "underground", state: $state,
      facts: ([{name: "delivered commit", text: $commit}, {name: "last look", text: $checked_at}]
        + [$more | split("\n")[] | select(. != "") | split("\t") | {name: .[0], text: .[1]}]),
      messages: [split("\n")[] | select(. != "") | split("\t") | {id: .[0], text: .[1], do: .[2], since: $checked_at}]}' \
    <"$messages") || return 1
  tmp=$(mktemp "$dir/.status.XXXXXX") || return 1
  if printf '%s\n' "$payload" >"$tmp" && chmod 644 "$tmp" && mv -f -- "$tmp" "$status_file"; then
    return 0
  fi
  rm -f -- "$tmp"
  return 1
}

ug_sync_tools_wish_dir_ok() {
  local dir=$1
  [[ -n $dir && -d $dir && ! -L $dir && -O $dir ]] || return 1
  [[ -z $(find "$dir" -maxdepth 0 \( -perm -020 -o -perm -002 \) 2>/dev/null) ]]
}

ug_sync_tools_write_wish() {
  local dir=$1 file=$2 src=$3 tmp
  ug_sync_tools_wish_dir_ok "$dir" || return 1
  if [[ -f $file && ! -L $file ]] && cmp -s "$src" "$file"; then
    return 0
  fi
  tmp=$(mktemp "$dir/.tools.json.XXXXXX") || return 1
  if ! { cat "$src" >"$tmp" && chmod 644 "$tmp" && mv -f -- "$tmp" "$file"; }; then
    rm -f -- "$tmp"
    return 1
  fi
}

ug_sync_tools_time() {
  local value=$1
  [[ $value =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  /usr/bin/ruby -rtime -e 'begin; print Time.iso8601(ARGV[0]).to_i; rescue ArgumentError; exit 1; end' -- "$value" 2>/dev/null
}

ug_sync_tools_mtime() {
  /usr/bin/ruby -e 'print File.mtime(ARGV[0]).to_i' -- "$1" 2>/dev/null
}

ug_sync_tools_problem() {
  local id=$1 text=$2 problems=$3
  text=$(printf '%s' "$text" | tr -d '\000-\037\177')
  printf '%s\t%s\n' "$id" "$text" >>"$problems"
}

ug_sync_tools_wish() {
  local src=$1 config=$2 rev=$3 sources_ok=$4 config_in_sources=$5 wish_dir=$6 problems=$7 good=$8 work=$9
  local list=$work/tools.yml msg wish=$wish_dir/tools.json
  if [[ -n $config && -n $rev ]]; then
    if git -C "$config" cat-file -e "$rev:tools.yml" 2>/dev/null; then
      : >"$list"
      if ! git -C "$config" show "$rev:tools.yml" >"$list" 2>/dev/null; then
        ug_sync_tools_problem tools-invalid "commit ${rev:0:7}: tools.yml cannot be read" "$problems"
      elif ! /usr/bin/ruby "$src/host/lib/tools.rb" "$list" "$rev" >"$work/wish.json" 2>"$work/tools.err"; then
        msg=$(tr '\n\t' '  ' <"$work/tools.err")
        ug_sync_tools_problem tools-invalid "commit ${rev:0:7}: ${msg:-tools.yml is not valid}" "$problems"
        if [[ -f $wish && ! -L $wish ]]; then
          jq -r '.tools[]? | select(type == "object") | .name // empty' "$wish" 2>/dev/null >"$work/tools-names" || :
        fi
        if ug_sync_tools_wish_dir_ok "$wish_dir"; then
          printf 'wish-missing\n' >>"$good"
        else
          ug_sync_tools_problem wish-missing "the wish folder ${wish_dir:-?} is missing or cannot be used" "$problems"
        fi
      else
        printf 'tools-invalid\n' >>"$good"
        jq -r '.tools[]? | select(type == "object") | .name // empty' "$work/wish.json" 2>/dev/null >"$work/tools-names" || :
        if ! ug_sync_tools_wish_dir_ok "$wish_dir"; then
          ug_sync_tools_problem wish-missing "the wish folder ${wish_dir:-?} is missing or cannot be used; the wish was not written" "$problems"
        elif ! ug_sync_tools_write_wish "$wish_dir" "$wish" "$work/wish.json"; then
          ug_sync_tools_problem wish-missing "the wish in $wish_dir cannot be written" "$problems"
        else
          printf 'wish-missing\n' >>"$good"
        fi
      fi
    elif git -C "$config" log -1 --format=%H "$rev" -- tools.yml 2>/dev/null | grep -q .; then
      printf 'tools-invalid\n' >>"$good"
      : >"$work/tools-names"
      printf '{"format":1,"commit":"%s","tools":[]}\n' "$rev" >"$work/wish.json"
      if ! ug_sync_tools_wish_dir_ok "$wish_dir"; then
        ug_sync_tools_problem wish-missing "the wish folder ${wish_dir:-?} is missing or cannot be used; the wish was not written" "$problems"
      elif ! ug_sync_tools_write_wish "$wish_dir" "$wish" "$work/wish.json"; then
        ug_sync_tools_problem wish-missing "the wish in $wish_dir cannot be written" "$problems"
      else
        printf 'wish-missing\n' >>"$good"
      fi
    else
      printf 'tools-invalid\n' >>"$good"
      printf 'wish-missing\n' >>"$good"
      : >"$work/tools-names"
    fi
  elif (( sources_ok )) && [[ -z $config_in_sources ]]; then
    printf 'tools-invalid\n' >>"$good"
    printf 'wish-missing\n' >>"$good"
    : >"$work/tools-names"
  fi
}

ug_sync_tools_result() {
  local wish_dir=$1 tools_dir=$2 data=$3 problems=$4 good=$5 facts=$6 work=$7 now_epoch=$8
  local wish=$wish_dir/tools.json result=$tools_dir/result.json state_file=$data/tools-69-since
  local wish_commit= result_commit= result_state= result_text= result_at= result_at_epoch=
  local wish_at= wish_done=0 tools= name exit_code version text start existing tmp
  if ! ug_sync_tools_wish_dir_ok "$wish_dir" || [[ ! -f $wish || -L $wish ]]; then
    return 0
  fi
  wish_commit=$(jq -r 'if .format == 1 and ((.commit | type) == "string") and (.commit | test("^[0-9a-f]{40}$")) and ((.tools | type) == "array") then .commit else empty end' "$wish" 2>/dev/null) || wish_commit=
  [[ -n $wish_commit ]] || return 0
  jq -r '.tools[]? | select(type == "object") | .name // empty' "$wish" 2>/dev/null >"$work/wish-names" || :
  wish_at=$(ug_sync_tools_mtime "$wish") || wish_at=
  if [[ -n $tools_dir && -f $result && ! -L $result ]]; then
    result_commit=$(jq -r 'if .format == 1 and ((.commit | type) == "string") then .commit else empty end' "$result" 2>/dev/null) || result_commit=
  fi
  if [[ -n $result_commit && $result_commit == "$wish_commit" ]]; then
    result_state=$(jq -r 'if (.state | type) == "string" then .state else empty end' "$result" 2>/dev/null) || result_state=
    result_text=$(jq -r 'if (.text | type) == "string" then .text[0:300] else "" end' "$result" 2>/dev/null) || result_text=
    result_at=$(jq -r 'if (.at | type) == "string" then .at else empty end' "$result" 2>/dev/null) || result_at=
    result_at_epoch=$(ug_sync_tools_time "$result_at") || result_at_epoch=
    case $result_state in
      done | working | refused) ;;
      *) result_state= ;;
    esac
  fi
  if [[ -n $result_state ]]; then
    case $result_state in
      done)
        printf 'tools-late\n' >>"$good"
        printf 'tools-refused\n' >>"$good"
        wish_done=1
        ;;
      working) printf 'tools-refused\n' >>"$good" ;;
      refused)
        if [[ -n $result_text ]]; then
          ug_sync_tools_problem tools-refused "the root service refused the wish of commit ${wish_commit:0:7}: $result_text" "$problems"
        else
          ug_sync_tools_problem tools-refused "the root service refused the wish of commit ${wish_commit:0:7}" "$problems"
        fi
        ;;
    esac
    if [[ $result_state == refused ]]; then
      rm -f -- "$state_file"
    else
      tools=$(jq -r '
        if (.tools | type) == "array" then
          .tools[] |
          select((.name | type) == "string") |
          select(.name | test("^[a-z0-9][a-z0-9._-]{0,63}$")) |
          select((.exit | type) == "number") |
          select(.exit == (.exit | floor)) |
          select((.version | type) == "string") |
          select(.version | test("^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$")) |
          [.name, (.exit | tostring), .version, (if (.text | type) == "string" then .text[0:300] else "" end)] | @tsv
        else empty end' "$result" 2>/dev/null) || tools=
      : >"$work/tools-69-current"
      while IFS=$'\t' read -r name exit_code version text; do
        [[ -n $name ]] || continue
        grep -qxF -- "$name" "$work/wish-names" || continue
        if [[ $exit_code == 0 ]]; then
          printf 'tool-failed:%s\n' "$name" >>"$good"
          printf 'tool %s\t%s\n' "$name" "$version" >>"$facts"
        elif [[ $exit_code == 69 ]]; then
          start=$now_epoch
          existing=$(awk -F '\t' -v c="$wish_commit" -v n="$name" '$1 == c && $2 == n { print $3; exit }' "$state_file" 2>/dev/null) || existing=
          if [[ $existing =~ ^[0-9]+$ ]] && (( existing < start )); then start=$existing; fi
          if [[ $result_at_epoch =~ ^[0-9]+$ ]] && (( result_at_epoch < start )); then start=$result_at_epoch; fi
          printf '%s\t%s\t%s\n' "$wish_commit" "$name" "$start" >>"$work/tools-69-current"
          if (( now_epoch - start >= 900 )); then
            if [[ -n $text ]]; then
              ug_sync_tools_problem "tool-failed:$name" "tool $name cannot be reached (exit 69) at commit ${wish_commit:0:7}: $text" "$problems"
            else
              ug_sync_tools_problem "tool-failed:$name" "tool $name cannot be reached (exit 69) at commit ${wish_commit:0:7}" "$problems"
            fi
          fi
        else
          if [[ -n $text ]]; then
            ug_sync_tools_problem "tool-failed:$name" "tool $name failed with exit $exit_code at commit ${wish_commit:0:7}: $text" "$problems"
          else
            ug_sync_tools_problem "tool-failed:$name" "tool $name failed with exit $exit_code at commit ${wish_commit:0:7}" "$problems"
          fi
        fi
      done <<<"$tools"
      if [[ -s $work/tools-69-current ]]; then
        tmp=$(mktemp "$data/.tools-69.XXXXXX") || tmp=
        if [[ -n $tmp ]] && cat "$work/tools-69-current" >"$tmp" && chmod 600 "$tmp" && mv -f -- "$tmp" "$state_file"; then
          :
        else
          [[ -z $tmp ]] || rm -f -- "$tmp"
        fi
      else
        rm -f -- "$state_file"
      fi
    fi
  fi
  if (( ! wish_done )) && [[ $wish_at =~ ^[0-9]+$ ]] && (( now_epoch - wish_at >= 900 )); then
    ug_sync_tools_problem tools-late "no done result for the wish of commit ${wish_commit:0:7} 15 minutes after it was written" "$problems"
  fi
}
