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
      { ug_err "$tool" "in $file: \"$line\": plugins are not sources; omp plugins come from omp's github marketplace, and Claude plugins from the arkan marketplace"; return 1; }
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
      .omp/agent|*/.omp/agent|.config/opencode|.claude) ;;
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

ug_canon_path() {
  local path=$1
  ( cd -P -- "$path" 2>/dev/null && pwd -P ) || printf '%s\n' "$path"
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
    .omp/agent|*/.omp/agent|.config/opencode|.claude) printf 'format\n' ;;
    *) printf 'raw\n' ;;
  esac
}

ug_sync_current() {
  local agent=$1 unpack=$2 target=$3 key=$4
  [[ $key =~ ^[0-9a-f]{64}$ ]] || return 1
  ( cd / && sudo -n -u "$agent" "$unpack" --current "$target" "$key" </dev/null >/dev/null 2>&1 )
}

ug_sync_source_mode() {
  local path=$1 rev=$2 models= has_native_file=0 rc=0
  [[ -x /usr/bin/ruby ]] || { printf 'cannot read models.yml: ruby is missing\n'; return 1; }
  models=$(git -C "$path" show "$rev:models.yml" 2>/dev/null) || models=
  git -C "$path" cat-file -e "$rev:harnesses/omp/models.yml" 2>/dev/null && has_native_file=1
  printf '%s\n' "$models" |
    /usr/bin/ruby -ryaml -e '
      begin
        doc = YAML.safe_load(STDIN.read, [], [], false)
      rescue Psych::Exception => e
        warn "cannot read models.yml: #{e.message}"
        exit 1
      end
      has_native_file = ARGV[0] == "1"
      if doc.is_a?(Hash) && doc.key?("native")
        unless doc["native"].equal?(true)
          warn "models.yml native marker must be true"
          exit 1
        end
        if doc.key?("engineFallback")
          fallback = doc["engineFallback"]
          unless fallback.is_a?(String) && fallback.match?(/\A[A-Za-z0-9][A-Za-z0-9._-]*\z/)
            warn "models.yml native engineFallback must be a safe model id"
            exit 1
          end
        end
        puts "native"
      elsif has_native_file
        warn "partial native migration: harnesses/omp/models.yml exists without models.yml native: true"
        exit 1
      elsif doc.is_a?(Hash) && doc["schema"] == 2
        puts "schema2"
      else
        puts "legacy"
      end
    ' "$has_native_file" 2>&1
  rc=$?
  (( rc == 0 ))
}

ug_sync_compile() {
  local path=$1 rev=$2 package=$3 src=$4 engine=$5 root=$6
  local export tar rc=0
  export=$(mktemp -d "${TMPDIR:-/tmp}/ug-sync-export.XXXXXX") || return 1
  tar=$(mktemp "${TMPDIR:-/tmp}/ug-sync-export-tar.XXXXXX") || { rm -rf -- "$export"; return 1; }
  ug_sync_export "$path" "$rev" "$tar" &&
    /usr/bin/tar -xf "$tar" -C "$export" &&
    /usr/bin/ruby -rjson -rbase64 -e '
      begin
        require ARGV.shift
        export, engine, root, rev = ARGV
        result = ConfigCompiler.new(export, engine, root).compile
        executable = result.keys.select do |rel|
          file = File.join(export, "home", rel)
          File.file?(file) && (File.stat(file).mode & 0o111) != 0
        end
        files = {}
        result.keys.each { |rel| files[rel] = Base64.strict_encode64(result[rel]) }
        payload = {
          "commit" => rev,
          "files" => files,
          "notices" => Array(result.notices).map(&:to_s),
          "executable" => executable
        }
        payload["native"] = true if result.respond_to?(:native?) && result.native?
        puts JSON.generate(payload)
      rescue StandardError, LoadError => e
        warn "config-compiler: #{e.message}"
        exit 1
      end
    ' "$src/host/lib/config-compiler.rb" "$export" "$engine" "$root" "$rev" >"$package" || rc=$?
  rm -rf -- "$export"
  rm -f -- "$tar"
  return "$rc"
}

ug_sync_compiled_conflict() {
  local package=$1 target=$2 file
  [[ $target != .omp/agent ]] || return 1
  while IFS= read -r file; do
    [[ -n $file ]] || continue
    case $file in
      "$target"|"$target"/*) return 0 ;;
    esac
    case $target in
      "$file"|"$file"/*) return 0 ;;
    esac
  done < <(jq -r '.files | keys[]' "$package")
  return 1
}

ug_sync_compiled_deliver() {
  local agent=$1 unpack=$2 package=$3 mode=${4:-} path=${5:-}
  local -a args=(--compiled)
  case $mode in
    adopt) args+=(--adopt) ;;
    accept) args+=(--accept "$path") ;;
  esac
  ( cd / && sudo -n -u "$agent" "$unpack" "${args[@]}" <"$package" >&2 )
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
  local path=$1 target=$2 agent=$3 unpack=$4 src=${5:-} discovered=${6:-} omp=${7:-} core=${8:-} format=${9:-}
  local tmp tar rc=0 inline= rev key kind
  rev=$(git -C "$path" rev-parse --verify --quiet HEAD 2>/dev/null) || return 1
  [[ -n $rev ]] || return 1
  kind=$(ug_sync_kind "$target")
  if [[ $target == .claude ]]; then
    [[ $(ug_canon_path "$path") == "$(ug_canon_path "$omp")" ]] || inline=--claude-inline
  fi
  case $kind in
    format) key=$(ug_sync_fingerprint format "$rev" "$target" "$format" "${inline:-none}") ;;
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
      rm -rf "$tmp/harnesses" "$tmp/home" &&
      ug_sync_pack "$tmp" "$tar" &&
      ug_sync_deliver "$agent" "$unpack" "$target" "$key" "$tar" || rc=$?
  elif [[ $target == .config/opencode ]]; then
    mkdir -p "$tmp/src" "$tmp/out" &&
      ug_sync_export "$path" "$rev" "$tar" &&
      /usr/bin/tar -xf "$tar" -C "$tmp/src" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp/src" --discovered "$discovered" --harness opencode &&
      [[ -f $tmp/src/opencode.jsonc ]] &&
      cp "$tmp/src/opencode.jsonc" "$tmp/out/opencode.jsonc" &&
      { [[ ! -f $tmp/src/harnesses/opencode/cli.json ]] || cp "$tmp/src/harnesses/opencode/cli.json" "$tmp/out/cli.json"; } &&
      ug_sync_pack "$tmp/out" "$tar" &&
      ug_sync_deliver "$agent" "$unpack" "$target" "$key" "$tar" || rc=$?
  elif [[ $target == .claude ]]; then
    mkdir -p "$tmp/src" "$tmp/out" &&
      ug_sync_export "$path" "$rev" "$tar" &&
      /usr/bin/tar -xf "$tar" -C "$tmp/src" &&
      [[ -x /usr/bin/ruby && -f $src/host/lib/config-format.rb ]] &&
      /usr/bin/ruby "$src/host/lib/config-format.rb" --root "$tmp/src" --discovered "$discovered" --harness claude ${inline:+"$inline"} &&
      { [[ ! -f $tmp/src/CLAUDE.md ]] || cp "$tmp/src/CLAUDE.md" "$tmp/out/CLAUDE.md"; } &&
      { [[ ! -f $tmp/src/settings.json ]] || cp "$tmp/src/settings.json" "$tmp/out/settings.json"; } &&
      { [[ ! -d $tmp/src/skills ]] || cp -R "$tmp/src/skills" "$tmp/out/skills"; } &&
      { [[ ! -d $tmp/src/agents ]] || cp -R "$tmp/src/agents" "$tmp/out/agents"; } &&
      { [[ ! -d $tmp/src/commands ]] || cp -R "$tmp/src/commands" "$tmp/out/commands"; } &&
      ug_sync_pack "$tmp/out" "$tar" &&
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

ug_sync_sources() {
  local sources=$1 owner_home=$2 agent=$3 unpack=$4 tool=$5 src=${6:-} discovered=${7:-} mode=${8:-} selected=${9:-}
  local -a paths=() targets=() pids=()
  local pairs path target n failed=0 omp_cfg_path= has_opencode_cfg=0 claude_source=0
  local snapshot core format root primary_rev= compiled=0 package= rc=0 source_mode=legacy
  pairs=$(ug_read_sources "$sources" "$owner_home" "$tool") || return 1
  while IFS=$'\t' read -r path target; do
    [[ $target != .omp/agent ]] || omp_cfg_path=$path
  done <<<"$pairs"
  if [[ -n $omp_cfg_path ]]; then
    primary_rev=$(git -C "$omp_cfg_path" rev-parse --verify --quiet HEAD 2>/dev/null) || primary_rev=
    if [[ -n $primary_rev ]]; then
      if source_mode=$(ug_sync_source_mode "$omp_cfg_path" "$primary_rev"); then
        case $source_mode in
          native|schema2) compiled=1 ;;
        esac
      else
        ug_err "$tool" "$omp_cfg_path: $source_mode"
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
  if (( compiled )); then
    package=$(mktemp "${TMPDIR:-/tmp}/ug-sync-package.XXXXXX") || {
      ug_err "$tool" "cannot make a package for $omp_cfg_path"
      rm -f "$snapshot"
      return 1
    }
    if ! ug_sync_compile "$omp_cfg_path" "$primary_rev" "$package" "$src" "$snapshot" "$root"; then
      ug_err "$tool" "cannot compile $omp_cfg_path; nothing changed"
      rm -f "$snapshot" "$package"
      return 1
    fi
  fi
  format+=$(printf '\nengine-binding.rb\t%s' "$(ug_sync_file_hash "$src/host/lib/engine-binding.rb")")
  if [[ -n $mode ]] && (( ! compiled )); then
    ug_err "$tool" "--$mode needs a schema 2 or native .omp/agent source"
    rm -f "$snapshot"
    return 1
  fi
  while IFS=$'\t' read -r path target; do
    [[ -n $path ]] || continue
    if [[ $target == .omp/agent ]]; then
      (( ! compiled )) || continue
    fi
    paths+=("$path") targets+=("$target")
    [[ $target != .config/opencode ]] || has_opencode_cfg=1
  done <<<"$pairs"
  if (( ! compiled )) && [[ -n $omp_cfg_path && $has_opencode_cfg -eq 0 && -d $omp_cfg_path/harnesses/opencode ]]; then
    ug_target_add .config/opencode "$omp_cfg_path"
  fi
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
  if (( compiled )); then
    for target in ${targets[@]+"${targets[@]}"}; do
      if ug_sync_compiled_conflict "$package" "$target"; then
        ug_err "$tool" "target $target conflicts with compiled outputs of $omp_cfg_path"
        rm -f "$snapshot" "$package"
        return 1
      fi
    done
  fi
  if [[ -n $mode ]]; then
    if [[ $mode == accept ]]; then
      if jq -e '.native == true' "$package" >/dev/null 2>&1; then
        if [[ ! $selected =~ ^native-[0-9a-f]{64}$ ]]; then
          ug_err "$tool" "$selected is not a native migration token for $omp_cfg_path; native accepts only --accept native-<64hex>, not a per-path accept"
          rm -f "$snapshot" "$package"
          return 1
        fi
      elif ! jq -e --arg p "$selected" '.files | has($p)' "$package" >/dev/null 2>&1; then
        ug_err "$tool" "$selected is not a compiled output of $omp_cfg_path"
        rm -f "$snapshot" "$package"
        return 1
      fi
    fi
    rc=0
    ug_sync_compiled_deliver "$agent" "$unpack" "$package" "$mode" "$selected" || rc=$?
    rm -f "$snapshot" "$package"
    return "$rc"
  fi
  if (( ! compiled )) && [[ -n $omp_cfg_path ]]; then
    for target in AGENTS.md RULES.md WATCHDOG.md settings.json; do
      [[ ! -f $omp_cfg_path/$target ]] || claude_source=1
    done
    for target in skills agents commands harnesses/claude; do
      [[ ! -d $omp_cfg_path/$target ]] || claude_source=1
    done
  fi
  if (( ! compiled )) && [[ $claude_source -eq 1 ]]; then
    ug_target_add .claude "$omp_cfg_path"
  fi
  if (( ! compiled )) && [[ -n $omp_cfg_path ]]; then
    if ! ug_place_home "$omp_cfg_path" "$agent" "$unpack" "$tool" "${targets[@]}"; then
      ug_err "$tool" "cannot place the home/ files and AGENTS.md, RULES.md and WATCHDOG.md of $omp_cfg_path"
      failed=1
    fi
  fi
  if (( compiled )); then
    if ! ug_sync_compiled_deliver "$agent" "$unpack" "$package"; then
      if jq -e '.native == true' "$package" >/dev/null 2>&1; then
        ug_err "$tool" "cannot sync compiled outputs of $omp_cfg_path as $agent; preview drift with --adopt and repair it with --accept native-<64hex>"
      else
        ug_err "$tool" "cannot sync compiled outputs of $omp_cfg_path as $agent; preview drift with --adopt and repair it with --accept PATH"
      fi
      rm -f "$snapshot" "$package"
      return 1
    fi
    printf '%s\n' .omp/agent
  fi
  for (( n=0; n<${#paths[@]}; n++ )); do
    ( ug_sync_one "${paths[n]}" "${targets[n]}" "$agent" "$unpack" "$src" "$snapshot" "$omp_cfg_path" "$core" "$format" ) &
    pids+=($!)
  done
  for (( n=0; n<${#pids[@]}; n++ )); do
    if ! wait "${pids[n]}"; then
      ug_err "$tool" "cannot sync ${paths[n]} to $agent:${targets[n]}; is it a git repository with a HEAD commit, and did host/bin/ug-setup grant the unpack helper?"
      failed=1
    fi
  done
  rm -f "$snapshot"
  [[ -z $package ]] || rm -f "$package"
  return $failed
}
