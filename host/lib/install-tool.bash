# shellcheck shell=bash
# The work of host/bin/ug-install-tool. Start that program, not this file: it
# empties the environment first. Anything more than what it passes on is refused.
if [[ $PATH != /usr/bin:/bin:/usr/sbin:/sbin || $HOME != /var/empty ]]; then
  printf 'ug-install-tool: stopped for safety: start host/bin/ug-install-tool; PATH or HOME is not the fixed one\n' >&2
  exit 77
fi
for given in $(compgen -e); do
  case $given in
    PATH | HOME | PWD | OLDPWD | SHLVL | _) ;;
    *)
      printf 'ug-install-tool: stopped for safety: start host/bin/ug-install-tool; the environment has %s\n' "$given" >&2
      exit 77
      ;;
  esac
done

# Installs one pinned tool version into a store, or goes back to a stored one:
#   STORE/NAME/VERSION/            the files, read-only
#   STORE/NAME/.manifest-VERSION   what was installed: archive hash, file hashes
#   STORE/NAME/current             link to the version in use
#   STORE/install.log              one JSON line for each run that got the lock and
#                                  changed or failed: at, tool, version, archive,
#                                  event (installed, switched, failed), exit, reason
# As root, foreign data is downloaded, unpacked and started only by _ugstage, and
# root reads what _ugstage wrote only after every process of _ugstage has ended.
set -uo pipefail
umask 022

src=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)
# shellcheck source=host/lib/ug.bash disable=SC1091
source "$src/host/lib/ug.bash"
# shellcheck source=host/lib/exit.bash disable=SC1091
source "$src/host/lib/exit.bash"
# shellcheck source=host/lib/downloads.bash disable=SC1091
source "$src/host/lib/downloads.bash"

name=
version=
url=
sha256=
kind=bin
program=
store=
stage_user=_ugstage
test_seconds=15
max_files=5000
max_bytes=$((512 * 1024 * 1024))
test_args=(--version)
has_test_args=0
tools=
strip=0

reason=
stop() {
  reason=$2
  ug_stop ug-install-tool "$1" "$2"
}

must() { "$@" || stop failed "this step failed: $*"; }

usage() {
  stop usage 'ug-install-tool --name NAME --version VER --url HTTPS_URL --sha256 HEX64 --store DIR [--kind bin|tar|tar.gz|zip] [--strip 0|1] [--program RELPATH] [--stage-user USER|none] [--test-seconds N] [--test ARG]... [--tools PATH: a program path for tests, refused as root]'
}

while (( $# )); do
  (( $# >= 2 )) || usage
  case $1 in
    --name) name=$2 ;;
    --version) version=$2 ;;
    --url) url=$2 ;;
    --sha256) sha256=$2 ;;
    --kind) kind=$2 ;;
    --program) program=$2 ;;
    --store) store=$2 ;;
    --stage-user) stage_user=$2 ;;
    --test-seconds) test_seconds=$2 ;;
    --tools) tools=$2 ;;
    --strip) strip=$2 ;;
    --test)
      (( has_test_args )) || test_args=()
      has_test_args=1
      test_args+=("$2")
      ;;
    *) usage ;;
  esac
  shift 2
done

if [[ -n $tools ]]; then
  (( EUID != 0 )) || stop unsafe '--tools is for tests and is refused as root; nothing changed'
  PATH=$tools
fi
[[ -n $name && -n $version && -n $url && -n $sha256 && -n $store ]] || usage
[[ -n $program ]] || program=$name

# Strict input validation: trust nothing in the request.
name_re='^[a-z0-9][a-z0-9._-]{0,63}$'
ver_re='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
hex_re='^[0-9a-f]{64}$'
prog_re='^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$'

[[ $name =~ $name_re ]] || stop settings "invalid tool name $name; use lowercase letters, digits, ., _, -"
[[ $name != result.json ]] || stop settings "invalid tool name result.json; that name is kept for the service result"
if [[ ! $version =~ $ver_re || $version == latest || $version == current ]]; then
  stop settings "invalid version $version; pin an exact version, never latest"
fi
if [[ ! $url =~ ^https://[^[:space:]]+$ ]]; then
  stop unsafe "the URL must use https:// ($url)"
fi
[[ $sha256 =~ $hex_re ]] || stop settings 'sha256 must be 64 lowercase hex digits'
[[ $kind == bin || $kind == tar || $kind == tar.gz || $kind == zip ]] || stop settings "unknown kind $kind; use bin, tar, tar.gz, or zip"
[[ $strip == 0 || ( $strip == 1 && $kind != bin ) ]] || stop settings '--strip must be 0, or 1 for an archive'
if [[ ! $program =~ $prog_re || /$program/ == */./* || /$program/ == */../* ]]; then
  stop settings "invalid program path $program; use a plain relative path"
fi
[[ $store == /* ]] || stop settings "the store must be an absolute path ($store)"
[[ $test_seconds =~ ^[1-9][0-9]{0,2}$ ]] || stop settings "--test-seconds must be 1 to 999, not $test_seconds"
if ! timeout_bin=$(command -v timeout); then
  stop settings 'this system has no timeout program, so the start test would have no limit; nothing changed'
fi

if [[ $(id -u) -eq 0 ]]; then
  if [[ $stage_user != _ugstage ]]; then
    stop unsafe "as root only the staging user _ugstage is accepted, not $stage_user; nothing changed"
  fi
  stage_uid=$(id -u _ugstage 2>/dev/null) || stage_uid=
  if [[ ! $stage_uid =~ ^[1-9][0-9]*$ ]]; then
    stop unsafe "_ugstage must exist and must not have user number 0 (got \"$stage_uid\"); nothing changed"
  fi
elif [[ $stage_user != none ]]; then
  stop refused "the staging user $stage_user needs root"
fi

tool_dir=$store/$name
dest=$tool_dir/$version
current_link=$tool_dir/current
manifest=$tool_dir/.manifest-$version

# As root: $1 and every folder above it belong to root and nobody else can write
# in them. Above $1 a sticky folder such as /private/var/tmp is safe too, because
# others cannot rename in it.
check_folders() {
  local folder=$1 mode owner
  [[ $(id -u) -eq 0 ]] || return 0
  if [[ $(cd "$folder" 2>/dev/null && pwd -P) != "$folder" ]]; then
    stop unsafe "$folder must be an existing folder with no link in its path"
  fi
  while :; do
    read -r mode _ _ _ owner _ < <(/bin/bash "$src/host/agent/ug-file-info" "$folder") || mode=
    [[ -n $mode && $owner == root ]] || stop unsafe "$folder must belong to root"
    if (( (8#$mode & 8#022) != 0 )) && [[ $folder == "$1" || $mode != 1* ]]; then
      stop unsafe "$folder must be writable by root only"
    fi
    if [[ $OSTYPE == darwin* && $(/bin/ls -lde "$folder") == *' allow '* ]]; then
      stop unsafe "$folder has an access list that gives extra rights"
    fi
    [[ $folder != / ]] || return 0
    folder=${folder%/*}
    folder=${folder:-/}
  done
}

check_folders "$src/host/bin"
check_folders "$src/host/lib"
check_folders "$src/host/agent"
check_folders "$store"
if [[ -L $tool_dir || ( -e $tool_dir && ! -d $tool_dir ) ]]; then
  stop unsafe "$tool_dir is not a tool folder; a tool folder never takes the place of an existing file"
fi
must mkdir -p "$tool_dir"
check_folders "$tool_dir"
if [[ $(id -u) -eq 0 ]]; then
  # A closed folder would install fine and then be useless for the agent.
  must chmod 755 "$tool_dir"
  read -r mode _ < <(/bin/bash "$src/host/agent/ug-file-info" "$store")
  (( (8#$mode & 8#005) == 5 )) || stop settings "other users cannot open the store $store; give it mode 755"
fi

# One installation at a time. The lock belongs to this process through file 9
# and ends with it. Another account that could open the lock file could hold it
# and block every update.
lock=$store/.install.lock
(umask 077 && : >>"$lock") || stop failed "cannot write $lock"
must chmod 600 "$lock"
exec 9>>"$lock" || stop failed "cannot open $lock"
rc=0
ruby -e 'exit(File.for_fd(9, autoclose: false).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 75)' || rc=$?
(( rc != ug_exit_busy )) || stop busy "another installation uses $store"
(( rc == 0 )) || stop crashed "cannot lock $lock (exit $rc)"

event=failed
# Removes what this run, or a run that lost power, left half done. Only the run
# that holds the lock gets here.
sweep() {
  local left
  for left in "$store"/.stage.* "$tool_dir"/.new-* "$tool_dir"/.current.* "$tool_dir"/.manifest.*; do
    [[ -e $left || -L $left ]] || continue
    [[ -L $left ]] || chmod -R u+w -- "$left" 2>/dev/null || true
    rm -rf -- "$left"
  done
}
finish() {
  local rc=$?
  # With a foreign process still alive, root removes nothing; the next run does.
  if end_stage_processes; then
    sweep
  fi
  reason=${reason//[^A-Za-z0-9 .,:;\/_@()-]/ }
  [[ $event == unchanged ]] || printf '{"at":"%s","tool":"%s","version":"%s","archive":"%s","event":"%s","exit":%s,"reason":"%s"}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$name" "$version" "$sha256" "$event" "$rc" "$reason" >>"$store/install.log"
}
trap finish EXIT

# _ugstage may not be able to read the caller's working directory.
must cd /

# A process that foreign code left behind could still change files of _ugstage.
end_stage_processes() {
  local try rc
  [[ $stage_user != none ]] || return 0
  for try in 1 2 3 4 5 6 7 8 9 10; do
    pkill -KILL -U "$stage_uid"
    # 1 means "no process"; anything higher is an error of pgrep itself.
    rc=0
    pgrep -U "$stage_uid" >/dev/null || rc=$?
    (( rc != 1 )) || return 0
    sleep 0.1
  done
  return 1
}
clear_stage_user() {
  end_stage_processes || stop unsafe 'cannot end the processes of _ugstage'
}
# Takes a folder away from _ugstage: closed first, then no process is left in it.
take_back() {
  [[ $stage_user != none ]] || return 0
  must chown root "$1"
  must chmod 700 "$1"
  clear_stage_user
}
clear_stage_user
sweep

run_as_stage() {
  # Without file 9, so that foreign code cannot keep the lock.
  if [[ $stage_user == none ]]; then
    "$@" 9>&-
  else
    sudo -n -u "$stage_user" -- "$@" 9>&-
  fi
}

# Everything that must stay the same in an installed version: the wish it came
# from, each folder, each file with its hash, and anything with a wrong type,
# mode or owner.
describe() {
  printf 'archive %s\nkind %s\nstrip %s\nprogram %s\n' "$sha256" "$kind" "$strip" "$program"
  (
    cd "$1" || exit 1
    find . -type d | LC_ALL=C sort | sed 's/^/folder /' &&
      find . -type f -perm 555 | LC_ALL=C sort | sed 's/^/runs /' &&
      find . ! -type d ! -type f | LC_ALL=C sort | sed 's/^/special /' &&
      find . ! -perm 555 ! -perm 444 | LC_ALL=C sort | sed 's/^/mode /' &&
      find . -type d ! -perm 555 | LC_ALL=C sort | sed 's/^/mode /' &&
      find . ! -user "$(id -u)" | LC_ALL=C sort | sed 's/^/owner /' &&
      find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256
  )
}

# Makes a tree read-only: 555 for folders and programs, 444 for other files.
lock_down() {
  find "$1" -type f \( -perm -100 -o -perm -010 -o -perm -001 \) -exec chmod 555 {} + &&
    find "$1" -type f ! -perm 555 -exec chmod 444 {} + &&
    find "$1" -type d -exec chmod 555 {} +
}

smoke_test() {
  local rc=0
  run_as_stage env -i PATH=/usr/bin:/bin "$timeout_bin" -k 5 "$test_seconds" "$1/$program" "${test_args[@]}" </dev/null >/dev/null 2>&1 || rc=$?
  clear_stage_user
  if (( rc == 124 || rc == 137 )); then
    stop timeout "the start test of $name@$version took more than $test_seconds seconds; the version in use stays"
  elif (( rc != 0 )); then
    stop failed "the start test of $name@$version ended with exit $rc; the version in use stays"
  fi
}

# One rename(2) replaces the link itself, so "current" is never missing.
switch_current() {
  local new_link=$tool_dir/.current.$$
  must ln -s "$version" "$new_link"
  ruby -e 'File.rename(ARGV[0], ARGV[1])' "$new_link" "$current_link" 2>/dev/null ||
    stop failed "cannot switch $name to $version; the version in use stays"
}

if [[ -e $dest || -L $dest ]]; then
  if [[ -L $dest || ! -d $dest || -L $manifest || ! -f $manifest ]] ||
    ! found=$(describe "$dest") || [[ $found != "$(cat "$manifest")" ]]; then
    stop unsafe "the stored $name@$version is not what was installed or not what is asked for; the version in use stays"
  fi
  if [[ $(readlink "$current_link") == "$version" ]]; then
    event=unchanged
  else
    smoke_test "$dest"
    switch_current
    event=switched
  fi
  printf '%s@%s\n' "$name" "$version"
  exit 0
fi

stage=$(mktemp -d "$store/.stage.XXXXXX") || stop failed "cannot make a staging folder in $store"
must mkdir -p "$stage/dl" "$stage/unpack" "$stage/copy"

if [[ $stage_user != none ]]; then
  # Traverse-only parent so _ugstage can reach its own 0700 subdirs without listing siblings.
  must chmod 711 "$stage"
  must chown "$stage_user" "$stage/dl"
  # For a single file root writes into unpack itself, so _ugstage must not own it.
  [[ $kind == bin ]] || must chown "$stage_user" "$stage/unpack"
  must chmod 700 "$stage/dl" "$stage/unpack"
  must chmod 755 "$stage/copy"
fi

archive=$stage/dl/payload
if ! run_as_stage env -i PATH="$PATH" curl -q -fsSL --proto '=https' --connect-timeout 10 --max-time 120 --max-filesize "$max_bytes" -o "$archive" "$url"; then
  stop unreachable "the download failed: $url; the version in use stays"
fi
take_back "$stage/dl"
[[ -f $archive && ! -L $archive ]] || stop unsafe 'the downloaded archive is not a regular file'

# Hash and unpack a file that belongs to root, so _ugstage cannot swap it.
verified=$stage/verified
must cp -- "$archive" "$verified"
must chmod 444 "$verified"

got=$(ug_checksum 256 "$verified") || stop failed 'cannot read the downloaded archive'
if [[ $got != "$sha256" ]]; then
  stop unsafe "sha256 mismatch for $name@$version (got $got, want $sha256); the version in use stays"
fi

unpack_tar() {
  local entries
  entries=$(run_as_stage /usr/bin/tar -tf "$1" 2>/dev/null | head -n "$((max_files + 1))" | wc -l)
  (( entries <= max_files )) || stop unsafe "the archive lists more than $max_files entries"
  # tar's own messages can carry names from the archive, so they are not shown.
  run_as_stage /usr/bin/tar -xf "$1" -C "$stage/unpack" 2>/dev/null || stop failed 'cannot unpack the archive'
}

unpack_zip() {
  local entries bytes
  entries=$(run_as_stage /usr/bin/unzip -Z1 "$1" 2>/dev/null | head -n "$((max_files + 1))" | wc -l)
  (( entries <= max_files )) || stop unsafe "the zip archive lists more than $max_files entries"
  bytes=$(run_as_stage /usr/bin/unzip -Zt "$1" 2>/dev/null | awk '{ print $3 }')
  [[ $bytes =~ ^[0-9]+$ ]] || stop failed 'cannot read the archive'
  (( bytes <= max_bytes )) || stop unsafe 'the expanded archive is too large'
  # The archive could lie about its size, so no single file may pass the limit either.
  # shellcheck disable=SC2016
  run_as_stage /bin/sh -c 'ulimit -f "$1"; exec /usr/bin/unzip -qq -o "$2" -d "$3"' sh "$((max_bytes / 512))" "$1" "$stage/unpack" \
    </dev/null >/dev/null 2>&1 || stop failed 'cannot unpack the archive'
}

case $kind in
  zip) unpack_zip "$verified" ;;
  bin)
    must mkdir -p "$stage/unpack/$(dirname "$program")"
    must cp "$verified" "$stage/unpack/$program"
    must chmod 555 "$stage/unpack/$program"
    ;;
  tar) unpack_tar "$verified" ;;
  tar.gz)
    # Expand up to the limit only, so a small archive cannot fill the disk.
    run_as_stage /usr/bin/gzip -dc <"$verified" 2>/dev/null | head -c "$((max_bytes + 1))" >"$stage/plain"
    expanded=("${PIPESTATUS[@]}")
    size=$(wc -c <"$stage/plain") || stop failed 'cannot read the expanded archive'
    (( size <= max_bytes )) || stop unsafe 'the expanded archive is too large'
    (( expanded[0] == 0 && expanded[1] == 0 )) || stop failed 'cannot expand the archive'
    unpack_tar "$stage/plain"
    ;;
esac
take_back "$stage/unpack"
# A hard link could bring a file into the store that only root may read.
linked=$(find "$stage/unpack" -type f -links +1) || stop failed 'cannot read the unpacked files'
[[ -z $linked ]] || stop unsafe 'the archive contains a hard link'

# Validate the unpacked tree: no links, no special files, no setuid/setgid, bounded count and size.
count=0
total_bytes=0
while IFS= read -r -d '' entry; do
  shown=${entry#"$stage/unpack/"}
  # Such a name could control the terminal that shows the message.
  [[ $shown != *[[:cntrl:]]* ]] || stop unsafe 'a file name in the archive has a control character'
  count=$((count + 1))
  (( count <= max_files )) || stop unsafe "the archive has more than $max_files entries"
  [[ ! -L $entry ]] || stop unsafe "the archive contains the link $shown"
  [[ -f $entry || -d $entry ]] || stop unsafe "the archive contains the special file $shown"
  [[ ! -u $entry && ! -g $entry ]] || stop unsafe "the archive contains the setuid/setgid file $shown"
  if [[ -f $entry ]]; then
    size=$(wc -c <"$entry") || stop failed "cannot read $shown"
    total_bytes=$((total_bytes + size))
    (( total_bytes <= max_bytes )) || stop unsafe 'the archive is too large'
  fi
done < <(find "$stage/unpack" -mindepth 1 -print0)
from=$stage/unpack
if [[ $strip == 1 ]]; then
  # Exactly one folder at the top, which is left out: its name often has the version.
  top=$(find "$stage/unpack" -mindepth 1 -maxdepth 1) || stop failed 'cannot read the unpacked files'
  [[ -n $top && $top != *$'\n'* && -d $top ]] || stop unsafe 'the archive does not have exactly one folder at its top'
  from=$top
fi
[[ -f $from/$program ]] || stop failed "the archive has no program $program"

# The start test runs on a copy that _ugstage cannot change.
must cp -R "$from/." "$stage/copy/"
must lock_down "$stage/copy"
tested=$(describe "$stage/copy") || stop failed 'cannot read the unpacked files'
smoke_test "$stage/copy"

# Build the version on the store's own disk, compare it with what was tested, then switch.
tmp_dest=$tool_dir/.new-$version-$$
must mkdir "$tmp_dest"
must cp -R "$stage/copy/." "$tmp_dest/"
must lock_down "$tmp_dest"
[[ $(describe "$tmp_dest") == "$tested" ]] || stop unsafe "$name@$version changed after its start test; the version in use stays"
printf '%s\n' "$tested" >"$tool_dir/.manifest.$$" || stop failed 'cannot write the manifest'
must chmod 444 "$tool_dir/.manifest.$$"
must mv -f "$tool_dir/.manifest.$$" "$manifest"
sync
must mv "$tmp_dest" "$dest"
switch_current
event=installed

printf '%s@%s\n' "$name" "$version"
