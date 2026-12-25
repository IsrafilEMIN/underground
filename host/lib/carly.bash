# shellcheck shell=bash

ug_carly_dir() { printf '%s/Library/Application Support/Tern/carly' "$1"; }

# Carly rewrites these files in the owner's Tern folder, and the owner edits them in agent-config.
# $data/carly/<name> holds the blob id that both sides last shared, so a sync can tell who changed a file.
ug_carly_sync() (
  repo=$1 owner_home=$2 data=$3 secrets=$4 tool=$5
  live_dir=$(ug_carly_dir "$owner_home") base_dir=$data/carly
  failed=0 names=() ids=()
  export GIT_TERMINAL_PROMPT=0

  rev=$(git -C "$repo" rev-parse --verify --quiet HEAD) || exit 0
  git -C "$repo" cat-file -e "$rev:carly" 2>/dev/null || exit 0
  for dir in "${live_dir%/*}" "$live_dir"; do
    [[ ! -L $dir ]] || { ug_err "$tool" "refused symlink $dir"; exit 1; }
  done
  mkdir -p "$live_dir" "$base_dir" || exit 1
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ug-carly.XXXXXX") || exit 1
  trap 'rm -rf -- "$tmp" "$live_dir"/.ug-carly.*' EXIT

  for name in SOUL.md USER.md MEMORY.md HEARTBEAT.md; do
    ug_carly_file "$name" || failed=1
  done
  if (( ${#names[@]} )); then
    ug_carly_push || failed=1
  fi
  exit "$failed"
)

ug_carly_file() {
  local name=$1 live=$live_dir/$1 entry mode want have='' base='' new
  entry=$(git -C "$repo" ls-tree "$rev" -- "carly/$name") || return 1
  if [[ -z $entry ]]; then
    rm -f -- "$base_dir/$name"
    return
  fi
  read -r mode _ want _ <<<"$entry"
  [[ $mode == 100* ]] || { ug_err "$tool" "carly/$name in $repo is not a regular file"; return 1; }
  if [[ -e $live || -L $live ]]; then
    [[ -f $live && ! -L $live ]] || { ug_err "$tool" "$live is not a regular file"; return 1; }
    cp -- "$live" "$tmp/$name" && have=$(git hash-object --no-filters -- "$tmp/$name") || return 1
  fi
  [[ ! -f $base_dir/$name ]] || base=$(<"$base_dir/$name")

  if [[ $have == "$want" ]]; then
    [[ $base == "$want" ]] || ug_carly_shared "$name" "$want"
  elif [[ -z $have || $have == "$base" ]] || { [[ -z $base ]] && ug_carly_blank "$tmp/$name"; }; then
    new=$(mktemp "$live_dir/.ug-carly.XXXXXX") && git -C "$repo" cat-file blob "$want" >"$new" || return 1
    # Carly may have written since the copy above; the next run then sees her change.
    [[ -z $have ]] || cmp -s -- "$live" "$tmp/$name" || return 0
    [[ -n $have || ! -e $live ]] || return 0
    mv -f -- "$new" "$live" && ug_carly_shared "$name" "$want" || return 1
    printf 'placed carly/%s\n' "$name"
  elif [[ $base == "$want" ]]; then
    names+=("$name") ids+=("$have")
  else
    ug_err "$tool" "carly/$name in $repo and $live both changed; make the two files equal and commit"
    return 1
  fi
}

ug_carly_shared() {
  printf '%s\n' "$2" >"$tmp/base" && mv -f -- "$tmp/base" "$base_dir/$1"
}

# Tern seeds a new file with only headings and HTML comments.
ug_carly_blank() {
  /usr/bin/ruby -e 'exit File.binread(ARGV[0]).gsub(/<!--.*?-->/mn, "").each_line.all? { |l| l.strip.empty? || l.start_with?("#") }' "$1"
}

# Pushes before the clone moves, so a failed push leaves the owner's repo as it was.
ug_carly_push() {
  local n branch remote ref tip tree commit rc held=0
  local -a done_names=() done_ids=()
  [[ -s $secrets ]] || { ug_err "$tool" "cannot read $secrets; Carly's changes stay on this Mac"; return 1; }
  [[ $(git -C "$repo" status --porcelain -- carly && printf ok) == ok ]] ||
    { ug_err "$tool" "$repo has uncommitted changes in carly/; commit them first"; return 1; }
  branch=$(git -C "$repo" symbolic-ref --quiet --short HEAD) &&
    remote=$(git -C "$repo" config "branch.$branch.remote") &&
    ref=$(git -C "$repo" config "branch.$branch.merge") ||
    { ug_err "$tool" "$repo is not on a branch with an upstream; Carly's changes stay on this Mac"; return 1; }
  tip=$(git -C "$repo" ls-remote --exit-code "$remote" "$ref") ||
    { ug_err "$tool" "cannot reach $remote of $repo; Carly's changes stay on this Mac"; return 1; }
  [[ ${tip%%[[:space:]]*} == "$rev" ]] ||
    { ug_err "$tool" "$repo and its remote differ; run git pull --ff-only or git push there"; return 1; }

  export GIT_INDEX_FILE=$tmp/index
  git -C "$repo" read-tree "$rev" || return 1
  for (( n = 0; n < ${#names[@]}; n++ )); do
    grep -Eqf "$secrets" -- "$tmp/${names[n]}" && rc=0 || rc=$?
    if (( rc != 1 )); then
      ug_err "$tool" "$live_dir/${names[n]} may hold a secret; remove it so the file can go to agent-config"
      held=1
      continue
    fi
    git -C "$repo" hash-object -w --no-filters -- "$tmp/${names[n]}" >/dev/null &&
      git -C "$repo" update-index --cacheinfo "100644,${ids[n]},carly/${names[n]}" || return 1
    done_names+=("${names[n]}") done_ids+=("${ids[n]}")
  done
  (( ${#done_names[@]} )) || return 1
  tree=$(git -C "$repo" write-tree) &&
    commit=$(git -C "$repo" commit-tree "$tree" -p "$rev" -m "carly: update ${done_names[*]}") || return 1
  unset GIT_INDEX_FILE
  git -C "$repo" push --quiet "$remote" "$commit:$ref" >&2 ||
    { ug_err "$tool" "cannot push Carly's changes from $repo; they stay on this Mac"; return 1; }
  git -C "$repo" merge --quiet --ff-only "$commit" >&2 ||
    { ug_err "$tool" "pushed Carly's changes, but $repo did not move; run git pull --ff-only there"; return 1; }
  for (( n = 0; n < ${#done_names[@]}; n++ )); do
    ug_carly_shared "${done_names[n]}" "${done_ids[n]}" || return 1
    printf 'saved carly/%s\n' "${done_names[n]}"
  done
  return "$held"
}
