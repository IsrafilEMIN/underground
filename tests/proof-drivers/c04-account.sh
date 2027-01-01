#!/bin/bash
# Deferred device proof driver for C04.12-C04.16: run as the installed agent
# account against a read-only protected config store. It never mutates files.
set -uo pipefail
if [[ $# -ne 1 || $1 == -h || $1 == --help ]]; then
  printf 'usage: c04-account.sh /path/to/protected-root\n' >&2
  exit 64
fi
root=$1
[[ $root == /* && -d $root/config/current ]] || { printf 'c04-account: missing active protected store\n' >&2; exit 2; }
if [[ $(id -u) -eq 0 ]]; then printf 'c04-account: run as the installed agent user, not root\n' >&2; exit 2; fi
store=$(CDPATH='' cd -P "$root/config/current" && pwd -P) || exit 2
file=$(find "$store" -type f -print -quit 2>/dev/null)
[[ -n $file && -f $file ]] || { printf 'c04-account: no placed file found\n' >&2; exit 2; }
before=$(/usr/bin/shasum -a 256 -- "$file" 2>/dev/null || /usr/bin/sha256sum -- "$file") || exit 2
/usr/bin/ruby - "$root" "$file" <<'RUBY' || exit 1
root, path = ARGV
st = File.stat(path)
parent = File.dirname(path)
pst = File.stat(parent)
owner = File.stat(root).uid
euid = Process.euid
abort 'running as the store owner' if euid == owner
abort 'file is writable by this account' if File.writable?(path)
begin
  File.open(path, File::WRONLY | File::NOFOLLOW) { |f| f.syswrite('x') }
  abort 'open for write succeeded'
rescue Errno::EACCES, Errno::EPERM
end
abort 'parent folder is writable; rename/delete/replace not denied' if File.writable?(parent)
abort 'file belongs to this account; chmod not denied' if st.uid == euid
abort 'special mode bits are present' unless (st.mode & 0o7000).zero?
abort 'file has group/other write bits' unless (st.mode & 0o022).zero?
abort 'parent has group/other write bits' unless (pst.mode & 0o022).zero?
puts "ok c04-account #{File.basename(path)} mode=#{format('%o', st.mode & 0o777)}"
RUBY
after=$(/usr/bin/shasum -a 256 -- "$file" 2>/dev/null || /usr/bin/sha256sum -- "$file") || exit 2
[[ $before == "$after" ]] || { printf 'c04-account: file bytes changed\n' >&2; exit 1; }
printf 'ok c04-account unchanged\n'
