# shellcheck shell=bash

proof_manifest_rows() {
  local repo=$1
  [[ -n $repo && -f $repo/core/lib/sync-setup.bash && -f $repo/core/lib/install-manifest ]] || return 1
  (
    ug_core_src=$repo/core
    # shellcheck source=/dev/null
    source "$repo/core/lib/sync-setup.bash" || exit 1
    local i=0
    while (( i < ${#ug_manifest_paths[@]} )); do
      printf '%s %s\n' "${ug_manifest_paths[i]}" "${ug_manifest_modes[i]}"
      i=$((i+1))
    done
  )
}

proof_manifest_entries() {
  local repo=$1 rel mode first=1
  while read -r rel mode; do
    if (( first )); then printf '%s:%s' "$rel" "$mode"; first=0
    else printf ' %s:%s' "$rel" "$mode"; fi
  done < <(proof_manifest_rows "$repo")
  (( first == 0 ))
}

proof_manifest_count() {
  proof_manifest_rows "$1" | /usr/bin/wc -l | /usr/bin/tr -d ' '
}

proof_list_has() {
  local needle=$1 item
  shift
  for item in "$@"; do
    [[ $item == "$needle" ]] && return 0
  done
  return 1
}

proof_installed_files() {
  local repo=$1 folder=$2 rel mode
  while read -r rel mode; do
    printf '%s/%s\n' "$folder" "$rel"
  done < <(proof_manifest_rows "$repo")
}

proof_installed_verify() {
  local repo=$1 folder=$2 rel mode p entry
  local -a bins=() libs=()
  [[ -d $folder/bin && ! -L $folder/bin && $(mode_of "$folder/bin") == 755 && $(uid_of "$folder/bin") == 0 ]] ||
    die "installed bin folder is not root 755" 1
  [[ -d $folder/lib && ! -L $folder/lib && $(mode_of "$folder/lib") == 755 && $(uid_of "$folder/lib") == 0 ]] ||
    die "installed lib folder is not root 755" 1
  while read -r rel mode; do
    case $rel in
      bin/*) p="$folder/$rel"; bins+=("${rel#bin/}") ;;
      lib/*) p="$folder/$rel"; libs+=("${rel#lib/}") ;;
      *) die "installed manifest has an unexpected path: $rel" 1 ;;
    esac
    [[ -f $p && ! -L $p ]] || die "installed $rel is missing or a link" 1
    [[ $(mode_of "$p") == "$mode" && $(uid_of "$p") == 0 ]] ||
      die "installed $rel is not root $mode" 1
  done < <(proof_manifest_rows "$repo")
  while IFS= read -r entry; do
    [[ -n $entry ]] || continue
    proof_list_has "$entry" ${bins[@]+"${bins[@]}"} || die "unexpected entry in installed bin: $entry" 1
  done < <(/bin/ls -A "$folder/bin" 2>/dev/null || true)
  while IFS= read -r entry; do
    [[ -n $entry ]] || continue
    proof_list_has "$entry" ${libs[@]+"${libs[@]}"} || die "unexpected entry in installed lib: $entry" 1
  done < <(/bin/ls -A "$folder/lib" 2>/dev/null || true)
  (( ${#bins[@]} > 0 && ${#libs[@]} > 0 ))
}

proof_manifest_parity() {
  local repo=$1 ruby
  ruby=${JSON_RUBY:-${RUBY:-${PS_RUBY:-${PR_RUBY:-/usr/bin/ruby}}}}
  proof_manifest_rows "$repo" | "$ruby" -e '
repo = ARGV.fetch(0)
manifest = {}
STDIN.read.each_line do |line|
  rel, mode = line.chomp.split(" ", 2)
  abort "bad manifest row: #{line.inspect}" unless rel && mode =~ /\A[45][0-9]{2}\z/ && !manifest.key?(rel)
  manifest[rel] = mode.to_i(8)
end
abort "empty manifest" if manifest.empty?
%w[bin/ug-tools bin/ug-recover lib/tools-service.rb lib/recovery.rb lib/install-manifest lib/known_hosts].each do |rel|
  abort "manifest omits #{rel}" unless manifest.key?(rel)
end
manifest.each do |rel, mode|
  expected = rel.start_with?("bin/") ? 0o555 : 0o444
  abort "manifest has wrong mode for #{rel}" unless mode == expected
  next if rel == "lib/known_hosts"
  abort "manifest path #{rel} has no source file" unless File.file?(File.join(repo, "core", rel))
end
def checked_libs(path)
  names = File.read(path).each_line.map do |line|
    m = /\A\s*w_check_file "\$lib\/([^"]+)"\s*\z/.match(line)
    m && m[1]
  end.compact
  abort "duplicate loader check in #{File.basename(path)}" unless names.uniq.length == names.length
  names
end
def ruby_closure(lib_dir, start)
  seen = []
  walk = lambda do |name|
    next if seen.include?(name)
    seen << name
    path = File.join(lib_dir, name)
    abort "missing loaded ruby library #{name}" unless File.file?(path)
    File.read(path).scan(/require_relative ["\x27]([^"\x27]+)["\x27]/).flatten.each do |dep|
      walk.call(dep.end_with?(".rb") ? dep : "#{dep}.rb")
    end
  end
  walk.call(start)
  seen.sort
end
lib_dir = File.join(repo, "core", "lib")
{
  "ug-tools" => ["tools-service.rb", ["exit-codes"]],
  "ug-recover" => ["recovery.rb", ["exit-codes", "code_search.json"]],
}.each do |command, (start, extra)|
  checked = checked_libs(File.join(repo, "core", "bin", command))
  expected = (ruby_closure(lib_dir, start) + extra).uniq.sort
  abort "#{command} checks #{(checked.sort - expected).join(",")} and misses #{(expected - checked.sort).join(",")}" unless checked.uniq.sort == expected
  checked.each do |lib|
    abort "#{command} checks unlisted lib/#{lib}" unless manifest["lib/#{lib}"] == 0o444
  end
end
checked_libs(File.join(repo, "core", "bin", "ug-install-tool")).each do |lib|
  abort "ug-install-tool checks unlisted lib/#{lib}" unless manifest["lib/#{lib}"] == 0o444
end
' "$repo"
}

proof_manifest_parity "$(cd "${BASH_SOURCE[0]%/*}/../.." && pwd -P)" || {
  printf 'proof-lib/attacks: install manifest and trusted loader checks are out of parity\n' >&2
  return 1
}
