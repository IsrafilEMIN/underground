# shellcheck shell=bash

digest_tree() {
  /usr/bin/ruby -rdigest -e '
    root = ARGV[0]
    paths = Dir.glob(File.join(root, "**", "*"), File::FNM_DOTMATCH).reject do |path|
      base = File.basename(path)
      base == "." || base == ".."
    end
    paths.sort.each do |path|
      st = File.lstat(path)
      kind = st.symlink? ? "l" : (st.directory? ? "d" : "f")
      hash = st.file? ? Digest::SHA256.file(path).hexdigest : ""
      detail = st.symlink? ? File.readlink(path) : ""
      puts "#{kind} #{format("%04o", st.mode & 0o7777)} #{path.sub(root, "")} #{hash} #{detail}"
    end
  ' "$1"
}

snapshot_hashes() {
  local list=$1 f out='' meta h
  while IFS= read -r f; do
    [[ -n $f ]] || continue
    if [[ -L $f ]]; then
      meta=$(/usr/bin/stat -f '%u %g %Lp %i %c %m %z %l' "$f" 2>/dev/null) || return 1
      out+="$f link $(readlink "$f") meta $meta"$'\n'
    elif [[ -f $f ]]; then
      meta=$(/usr/bin/stat -f '%u %g %Lp %i %c %m %z %l' "$f" 2>/dev/null) || return 1
      if [[ -r $f ]]; then
        h=$(file_hash "$f") || return 1
        [[ -n $h ]] || return 1
        out+="$f file meta $meta sha256 $h"$'\n'
      else
        out+="$f root-only meta $meta"$'\n'
      fi
    else
      out+="$f absent"$'\n'
    fi
  done <<<"$list"
  printf '%s' "$out"
}
