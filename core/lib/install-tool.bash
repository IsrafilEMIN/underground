# shellcheck shell=bash
# The work of core/bin/ug-install-tool. Start that program, not this file: it
# empties the environment first. Anything more than what it passes on is refused.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  set -uo pipefail
  umask 022
  if [[ $PATH != /usr/bin:/bin:/usr/sbin:/sbin || $HOME != /var/empty ]]; then
    printf 'ug-install-tool: stopped for safety: start core/bin/ug-install-tool; PATH or HOME is not the fixed one\n' >&2
    exit 77
  fi
  for given in $(compgen -e); do
    case $given in
      PATH | HOME | PWD | OLDPWD | SHLVL | _) ;;
      *)
        printf 'ug-install-tool: stopped for safety: start core/bin/ug-install-tool; the environment has %s\n' "$given" >&2
        exit 77
        ;;
    esac
  done
fi

# Installs one pinned tool version into a store, or goes back to a stored one:
#   STORE/NAME/VERSION/            the files, read-only
#   STORE/NAME/.manifest-VERSION   what was installed: archive hash, file hashes
#   STORE/NAME/current             link to the version in use
#   STORE/install.log              one JSON line for each run that got the lock and
#                                  changed or failed: at, tool, version, archive,
#                                  event (installed, switched, failed), exit, reason
# Only _ugstage downloads, unpacks and starts tools for the root installer.
# Root reads staged files only after all non-system staging processes have ended.

ins_lib_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# A non-root installer serves a store owned by its caller: the files it writes
# belong to that user, so that user is the trusted owner for verification.
if (( EUID != 0 )) && [[ -z ${ug_trusted_owner:-} ]]; then
  ug_trusted_owner=$(/usr/bin/id -un 2>/dev/null) || ug_trusted_owner=
fi
# shellcheck source=core/lib/base.bash disable=SC1091
source "$ins_lib_dir/base.bash"
ins_src_root=$(cd "$ins_lib_dir/.." && pwd -P)

ins_reset() {
  ins_name=
  ins_version=
  ins_url=
  ins_sha256=
  ins_kind=bin
  ins_program=
  ins_store=
  ins_stage_user=_ugstage
  ins_stage_only=0
  ins_test_seconds=15
  ins_max_files=5000
  ins_max_bytes=$((512 * 1024 * 1024))
  ins_unpack_seconds=300
  ins_test_args=(--version)
  ins_has_test_args=0
  ins_tools=
  ins_strip=0
  ins_reason=
  ins_hook=
  ins_event=failed
  ins_uid=
  ins_stage_uid=
  ins_tool_dir=
  ins_dest=
  ins_current_link=
  ins_manifest=
  ins_test_file=
  ins_timeout_bin=
  ins_stage=
  ins_verified=
  ins_fail_stage=check
  ins_fail_error=
  ins_fail_action=
  ins_fail_retry=none
  ins_net_mode=none
  ins_net_bin=
  ins_net_ready=0
  ins_net_profile='(version 1)(allow default)(deny network*)'
}

ins_fail_at() {
  ins_fail_stage=$1
  ins_fail_error=$2
  ins_fail_action=$3
  ins_fail_retry=$4
}

ins_detail_safe() {
  local v=$1
  v=${v//[^A-Za-z0-9 .,:;_-]/ }
  printf '%s' "$v"
}

ins_emit_detail() {
  local kind=$1 t action
  action=$ins_fail_action
  if [[ -z $action ]]; then
    t=ug_todo_$kind
    action=${!t}
    [[ -n $action ]] || action='read the failure and fix it'
  fi
  printf 'ug-install-tool-detail: {"stage":"%s","error":"%s","action":"%s","retry":"%s"}\n' \
    "$(ins_detail_safe "${ins_fail_stage:-check}")" \
    "$(ins_detail_safe "${ins_fail_error:-$kind}")" \
    "$(ins_detail_safe "$action")" \
    "$(ins_detail_safe "${ins_fail_retry:-none}")" >&2
}

ins_die() {
  ins_reason=$2
  ins_emit_detail "$1"
  ug_stop ug-install-tool "$1" "$2"
}

ins_must() { "$@" || ins_die failed "this step failed: $*"; }

ins_usage() {
  ins_die usage 'ug-install-tool --name NAME --version VER --url HTTPS_URL --sha256 HEX64 --store DIR [--kind bin|tar|tar.gz|zip] [--strip 0|1] [--program RELPATH] [--stage-user USER|none] [--test-seconds N] [--test ARG]... [--tools PATH: a program path for tests, refused as root]'
}

ins_is_root() { [[ $(id -u) -eq 0 ]]; }

ins_acl_bad() {
  local out
  [[ $ug_os == Darwin ]] || return 1
  out=$(/bin/ls -lde "$1" 2>/dev/null) || return 0
  [[ -n $out ]] || return 0
  [[ $out == *' allow '* ]]
}

# As root: $1 and every folder above it belong to ug_trusted_owner and nobody
# else can write in them. Above $1 a sticky folder such as /private/var/tmp is
# safe too, because others cannot rename in it. A test root prefix stops the walk.
ins_check_folders() {
  local top=$1 folder=$1 mode owner meta stop='' sticky
  ins_is_root || return 0
  if [[ -n $ug_root_prefix ]]; then stop=$(ug_canon "$ug_root_prefix") || stop=$ug_root_prefix; fi
  [[ -d $folder && ! -L $folder ]] || ins_die unsafe "$folder must be an existing folder with no link in its path"
  [[ $(ug_canon "$folder") == "$folder" ]] || ins_die unsafe "$folder must be an existing folder with no link in its path"
  while :; do
    meta=$(ug_owner_of "$folder") || ins_die unsafe "$folder cannot be read"
    mode=$(ug_mode_of "$folder") || ins_die unsafe "$folder cannot be read"
    owner=${meta%%:*}
    [[ $owner == "$ug_trusted_owner" ]] || ins_die unsafe "$folder must belong to $ug_trusted_owner"
    sticky=0
    if (( (8#$mode & 8#1000) != 0 )); then sticky=1; fi
    if (( (8#$mode & 8#022) != 0 )) && { [[ $folder == "$top" ]] || (( sticky == 0 )); }; then
      ins_die unsafe "$folder must be writable by $ug_trusted_owner only"
    fi
    if ins_acl_bad "$folder"; then
      ins_die unsafe "$folder has an access list that gives extra rights"
    fi
    if [[ $folder == / || ( -n $stop && $folder == "${stop%/}" ) ]]; then return 0; fi
    folder=${folder%/*}
    folder=${folder:-/}
  done
}

ins_check_file() {
  local file=$1 meta mode
  [[ -f $file && ! -L $file ]] || ins_die unsafe "$file must be a plain file"
  ins_is_root || return 0
  meta=$(ug_owner_of "$file") || ins_die unsafe "$file cannot be read"
  mode=$(ug_mode_of "$file") || ins_die unsafe "$file cannot be read"
  [[ ${meta%%:*} == "$ug_trusted_owner" ]] || ins_die unsafe "$file must belong to $ug_trusted_owner"
  (( (8#$mode & 8#022) == 0 )) || ins_die unsafe "$file must not be writable by group or others"
  if ins_acl_bad "$file"; then ins_die unsafe "$file has an access list that gives extra rights"; fi
}
# Refuses before the store changes when recovery blocks, cleans up or holds
# this tool. A missing recovery folder means there is no recovery state.
ins_recovery_gate() {
  local root="${ins_store%/}" state out rc=0
  root=${root%/*}
  [[ -n $root ]] || root=/
  state="$root/recovery/state.json"
  out=$(/usr/bin/ruby -rjson - "$state" "$ins_name" "$ins_version" <<'RUBY'
state_path, tool_name, tool_version = ARGV
DAMAGED = 'recovery state is damaged; resolve the recovery state'
STAGES = %w[prepared preparing protecting protected trying trial reverting].freeze
NAME_RE = /\A[a-z0-9][a-z0-9._-]{0,63}\z/
VERSION_RE = /\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/
MAX_STATE = 4 * 1024 * 1024

def damage!
  puts DAMAGED
  exit 75
end

st = begin
  File.lstat(state_path)
rescue Errno::ENOENT, Errno::ENOTDIR
  exit 0
rescue SystemCallError
  damage!
end
damage! unless st.file? && !st.symlink? && st.uid == Process.uid &&
                 (st.mode & 0o022) == 0 && st.size <= MAX_STATE
raw = begin
  File.open(state_path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
    file.read(MAX_STATE + 1) || ''
  end
rescue SystemCallError
  damage!
end
damage! if raw.bytesize > MAX_STATE
raw = raw.force_encoding(Encoding::UTF_8)
damage! unless raw.valid_encoding?
doc = begin
  JSON.parse(raw)
rescue JSON::ParserError
  damage!
end
damage! unless doc.is_a?(Hash) && doc['format'] == 1 && doc['tools'].is_a?(Hash)
doc['tools'].each do |name, item|
  damage! unless name.is_a?(String) && NAME_RE.match?(name) && item.is_a?(Hash)
  if item['blocked'].is_a?(Hash)
    puts "recovery blocked for #{name}; resolve the recovery state"
    exit 75
  end
  if item['cleanup'].is_a?(Hash)
    puts "recovery cleanup pending for #{name}; finish the recovery step"
    exit 75
  end
  pending = item['pending']
  if pending.is_a?(Hash) && STAGES.include?(pending['stage'].to_s)
    version = pending['version']
    damage! unless version.is_a?(String) && VERSION_RE.match?(version)
    puts "trial in progress for #{name}@#{version}; finish the trial decision"
    exit 75
  end
  next unless name == tool_name
  held = item['held']
  if held.is_a?(Hash) && held['version'] == tool_version
    puts "rejected selection held for #{name}@#{tool_version}; resolve it explicitly"
    exit 2
  end
end
exit 0
RUBY
) || rc=$?
  case $rc in
    0) ;;
    2) ins_fail_at recovery selection-held 'resolve the held selection with ug-recover' next-look
      ins_die refused "$out" ;;
    75) ins_fail_at recovery recovery-blocked 'resolve the recovery state before installing' next-look
      ins_die busy "$out" ;;
    *) ins_fail_at recovery recovery-check 'resolve the recovery state before installing' none
      ins_die failed "cannot check the recovery state: exit $rc" ;;
  esac
}

# A process that foreign code left behind could still change files of _ugstage.
ins_end_stage_processes() {
  local try rows pid name
  [[ $ins_stage_user != none ]] || return 0
  for try in 1 2 3 4 5 6 7 8 9 10; do
    rows=$(ug_stage_leftovers "$ins_stage_uid") || return 1
    [[ -n $rows ]] || return 0
    while read -r pid name; do
      # Signal as the staging user, never as root against a possibly reused PID.
      ins_run_as_stage /bin/kill -KILL "$pid" 2>/dev/null || true
    done <<<"$rows"
    sleep 0.1
  done
  rows=$(ug_stage_leftovers "$ins_stage_uid") && [[ -z $rows ]]
}

ins_clear_stage_user() {
  if ! ins_end_stage_processes; then
    ins_fail_at cleanup stage-processes 'remove the lingering staging process' none
    ins_die unsafe 'cannot end the processes of _ugstage'
  fi
}

# Takes a folder away from _ugstage: closed first, then no process is left in it.
ins_take_back() {
  [[ $ins_stage_user != none ]] || return 0
  ins_must chown "$ug_trusted_owner" "$1"
  ins_must chmod 700 "$1"
  ins_clear_stage_user
}

ins_run_as_stage() {
  # Without file 9, so that foreign code cannot keep the lock.
  if [[ $ins_stage_user == none ]]; then
    "$@" 9>&-
  else
    sudo -n -u "$ins_stage_user" -- "$@" 9>&-
  fi
}

# Unpacking and the start test run without network through the system's own
# control (Seatbelt on macOS, a network namespace on Linux) when available and
# its probe passes; without that control, no untrusted code runs.
ins_net_detect() {
  local bin='' probe_ok=0
  local action='fix the system network isolation tool'
  if [[ $ug_os == Darwin ]]; then
    action='fix the system network sandbox'
  fi
  ins_fail_at check network-control "$action" none
  ins_net_mode=none
  ins_net_bin=
  if command -v sandbox-exec >/dev/null 2>&1; then
    bin=$(command -v sandbox-exec)
    ins_fail_at check network-control 'fix the system network sandbox' none
    ins_check_file "$bin"
    [[ -x $bin ]] || ins_die unsafe "the network sandbox $bin is not executable"
    probe_ok=0
    ins_run_as_stage "$bin" -p "$ins_net_profile" /usr/bin/true >/dev/null 2>&1 && probe_ok=1
    if (( probe_ok == 1 )); then
      ins_net_bin=$bin
      ins_net_mode=sandbox
    fi
  elif command -v unshare >/dev/null 2>&1; then
    bin=$(command -v unshare)
    ins_fail_at check network-control 'fix the system network isolation tool' none
    ins_check_file "$bin"
    [[ -x $bin ]] || ins_die unsafe "the network isolator $bin is not executable"
    probe_ok=0
    if [[ $ins_stage_user != none && ${ins_uid:-} -eq 0 ]]; then
      "$bin" -n -- /usr/bin/true >/dev/null 2>&1 && probe_ok=1
    else
      ins_run_as_stage "$bin" -n -- /usr/bin/true >/dev/null 2>&1 && probe_ok=1
    fi
    if (( probe_ok == 1 )); then
      ins_net_bin=$bin
      ins_net_mode=unshare
    fi
  fi
}

ins_net_ensure() {
  [[ $ins_net_ready == 0 ]] || return 0
  ins_net_saved_stage=$ins_fail_stage
  ins_net_saved_error=$ins_fail_error
  ins_net_saved_action=$ins_fail_action
  ins_net_saved_retry=$ins_fail_retry
  ins_net_detect
  if [[ $ins_net_mode == none ]]; then
    ins_die failed 'network isolation is unavailable; no untrusted code was run'
  fi
  ins_fail_stage=$ins_net_saved_stage
  ins_fail_error=$ins_net_saved_error
  ins_fail_action=$ins_net_saved_action
  ins_fail_retry=$ins_net_saved_retry
  ins_net_ready=1
}

ins_run_isolated() {
  ins_net_ensure
  case $ins_net_mode in
    sandbox) ins_run_as_stage "$ins_net_bin" -p "$ins_net_profile" "$@" ;;
    unshare)
      if [[ $ins_stage_user != none && ${ins_uid:-} -eq 0 ]]; then
        "$ins_net_bin" -n -- sudo -n -u "$ins_stage_user" -- "$@" 9>&-
      else
        ins_run_as_stage "$ins_net_bin" -n -- "$@"
      fi
      ;;
    *) ins_die failed 'network isolation is unavailable; no untrusted code was run' ;;
  esac
}

ins_sweep() {
  local left
  for left in "$ins_store"/.stage.* "$ins_tool_dir"/.new-* "$ins_tool_dir"/.current.* "$ins_tool_dir"/.manifest.* "$ins_tool_dir"/.test.*; do
    [[ -e $left || -L $left ]] || continue
    [[ -L $left ]] || chmod -R u+w -- "$left" 2>/dev/null || true
    rm -rf -- "$left"
  done
}

ins_finish() {
  local rc=$? sanitized
  # With a foreign process still alive, root removes nothing; the next run does.
  if ins_end_stage_processes; then
    ins_sweep
  fi
  sanitized=${ins_reason//[^A-Za-z0-9 .,:;\/_@()-]/ }
  if [[ $ins_event != unchanged && ! -L $ins_store/install.log ]]; then
    printf '{"at":"%s","tool":"%s","version":"%s","archive":"%s","event":"%s","exit":%s,"reason":"%s"}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ins_name" "$ins_version" "$ins_sha256" "$ins_event" "$rc" "$sanitized" >>"$ins_store/install.log"
  fi
}

# Everything that must stay the same in an installed version: the wish it came
# from, each folder, each file with its hash, and anything with a wrong type,
# mode or owner.
ins_describe() {
  local p="$1"
  printf 'archive %s\nkind %s\nstrip %s\nprogram %s\n' "$ins_sha256" "$ins_kind" "$ins_strip" "$ins_program"
  (
    cd "$p" || exit 1
    find . -type d | LC_ALL=C sort | sed 's/^/folder /' &&
      find . -type f -perm 555 | LC_ALL=C sort | sed 's/^/runs /' &&
      find . ! -type d ! -type f | LC_ALL=C sort | sed 's/^/special /' &&
      find . ! -perm 555 ! -perm 444 | LC_ALL=C sort | sed 's/^/mode /' &&
      find . -type d ! -perm 555 | LC_ALL=C sort | sed 's/^/mode /' &&
      find . ! -user "$ug_trusted_owner" | LC_ALL=C sort | sed 's/^/owner /' &&
      if command -v shasum >/dev/null 2>&1; then
        find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256
      else
        find . -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum
      fi
  ) || return 1
}

# Makes a tree read-only: 555 for folders and programs, 444 for other files.
ins_lock_down() {
  find "$1" -type f \( -perm -100 -o -perm -010 -o -perm -001 \) -exec chmod 555 {} + &&
    find "$1" -type f ! -perm 555 -exec chmod 444 {} + &&
    find "$1" -type d -exec chmod 555 {} +
}

ins_test_spec() {
  local word
  printf 'seconds %s\n' "$ins_test_seconds"
  for word in ${ins_test_args[@]+"${ins_test_args[@]}"}; do
    printf 'arg %s\n' "$word"
  done
}

ins_store_test_spec() {
  local spec=$1 tmp="$ins_tool_dir/.test.$$"
  printf '%s\n' "$spec" >"$tmp" || return 1
  chmod 444 "$tmp" || return 1
  mv -f -- "$tmp" "$ins_test_file"
}

ins_smoke_test() {
  local rc
  local -a ended
  ins_fail_at start start-test-failed 'fix the release or test' none
  ins_net_ensure
  # Keep only the first line. Drain the rest without logging it or giving the
  # program SIGPIPE. Bound the reader too: a child can keep stdout open.
  ins_run_isolated env -i PATH=/usr/bin:/bin "$ins_timeout_bin" -k 5 "$ins_test_seconds" "$1/$ins_program" "${ins_test_args[@]}" </dev/null 2>/dev/null |
    "$ins_timeout_bin" -k 5 "$((ins_test_seconds + 5))" /usr/bin/ruby -e '
      name, pin = ARGV
      line = STDIN.binmode.gets(4098).to_s.chomp
      IO.copy_stream(STDIN, File::NULL)
      exit 2 if line.bytesize > 4096 || line.match?(/[^ -~\t]/)
      words = line.split
      if words.first == name && words.size > 1
        reported = words[1] == "version" ? words[2] : words[1]
      elsif words.size == 1
        reported = words.first
        reported = reported[name.size + 1..] if reported.start_with?("#{name}/")
      end
      exit 2 unless reported && reported.match?(/\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\z/)
      exit 3 unless reported == pin
    ' "$ins_name" "$ins_version" 2>/dev/null
  ended=("${PIPESTATUS[@]}")
  rc=${ended[0]}
  ins_clear_stage_user
  if (( rc == 124 || rc == 137 )); then
    ins_fail_at start start-test-timeout 'raise test_seconds or fix the program' none
    ins_die timeout "the start test of $ins_name@$ins_version took more than $ins_test_seconds seconds; the version in use stays"
  elif (( rc != 0 )); then
    ins_fail_at start start-test-failed 'fix the release or test' none
    ins_die failed "the start test of $ins_name@$ins_version ended with exit $rc; the version in use stays"
  elif (( ended[1] == 3 )); then
    ins_fail_at start version-mismatch 'publish the matching release or select the reported version' none
    ins_die failed "version mismatch for $ins_name@$ins_version; publish the matching release or select the reported version"
  elif (( ended[1] != 0 )); then
    ins_fail_at start release-identity-missing 'publish exact version output' none
    ins_die failed "cannot verify the release identity of $ins_name@$ins_version; publish exact version output"
  fi
}

# One rename(2) replaces the link itself, so "current" is never missing.
ins_link_mode() {
  local m
  m=$(/usr/bin/ruby -e 'begin; print(File.lstat(ARGV[0]).mode & 0o777); rescue SystemCallError; exit 1; end' "$1" 2>/dev/null) || return 1
  printf '%o\n' "$m"
}

ins_switch_current() {
  local new_link=$ins_tool_dir/.current.$$
  ( umask 022; ln -s "$ins_version" "$new_link" ) || ins_die failed "cannot link $new_link"
  /usr/bin/ruby -e 'begin; File.lchmod(0o755, ARGV[0]); rescue StandardError, NotImplementedError; end' "$new_link" 2>/dev/null || true
  if [[ $ug_os == Darwin && $(ins_link_mode "$new_link" 2>/dev/null) != 755 ]]; then
    ins_die unsafe "the current link $new_link must have mode 755"
  fi
  /usr/bin/ruby -e 'File.rename(ARGV[0], ARGV[1])' "$new_link" "$ins_current_link" 2>/dev/null ||
    ins_die failed "cannot switch $ins_name to $ins_version; the version in use stays"
}

ins_unpack_tar() {
  local entries
  ins_net_ensure
  entries=$(ins_run_isolated /usr/bin/tar -tf "$1" 2>/dev/null | head -n "$((ins_max_files + 1))" | wc -l)
  if (( entries > ins_max_files )); then
    ins_fail_at unpack archive-too-many-entries 'use a smaller archive' none
    ins_die unsafe "the archive lists more than $ins_max_files entries"
  fi
  # tar's own messages can carry names from the archive, so they are not shown.
  if ! ins_run_isolated "$ins_timeout_bin" -k 5 "$ins_unpack_seconds" /usr/bin/tar -xf "$1" -C "$ins_stage/unpack" 2>/dev/null; then
    ins_fail_at unpack archive-unpack-failed 'replace the release archive' none
    ins_die failed 'cannot unpack the archive'
  fi
}

# Expands into one file of root, up to the limit only, so a small archive cannot
# fill the disk, whatever it says about its own size.
ins_unpack_expanded() {
  local size
  local -a ended
  ins_net_ensure
  ins_run_isolated "$ins_timeout_bin" -k 5 "$ins_unpack_seconds" "$@" <"$ins_verified" 2>/dev/null | head -c "$((ins_max_bytes + 1))" >"$ins_stage/plain"
  ended=("${PIPESTATUS[@]}")
  size=$(wc -c <"$ins_stage/plain") || ins_die failed 'cannot read the expanded archive'
  if (( size > ins_max_bytes )); then
    ins_fail_at unpack archive-too-large 'use a smaller archive' none
    ins_die unsafe 'the expanded archive is too large'
  fi
  if (( ended[0] != 0 || ended[1] != 0 )); then
    ins_fail_at unpack archive-unpack-failed 'replace the release archive' none
    ins_die failed 'cannot expand the archive'
  fi
  ins_unpack_tar "$ins_stage/plain"
}

# The folder of an archived tool is closed to other users, so test a stored
# version through a locked-down copy under the store when needed.
ins_smoke_test_stored() {
  local dir=$1 parent=${1%/*} mode parent_mode direct=1 stage
  [[ $parent == "$dir" ]] && parent=.
  mode=$(ug_mode_of "$dir" 2>/dev/null) || mode=
  parent_mode=$(ug_mode_of "$parent" 2>/dev/null) || parent_mode=
  if [[ -n $mode ]] && (( (8#$mode & 8#005) != 8#005 )); then direct=0; fi
  if ins_is_root && [[ -n $parent_mode ]] && (( (8#$parent_mode & 8#005) != 8#005 )); then direct=0; fi
  if (( direct == 1 )); then
    ins_smoke_test "$dir"
    return
  fi
  stage=$(mktemp -d "$ins_store/.stage.XXXXXX") || ins_die failed 'cannot make a staging folder for the start test'
  ins_must chmod 755 "$stage"
  ins_must mkdir "$stage/copy"
  ins_must cp -R "$dir/." "$stage/copy/"
  ins_must ins_lock_down "$stage/copy"
  ins_smoke_test "$stage/copy"
  chmod -R u+w -- "$stage" 2>/dev/null || true
  rm -rf -- "$stage" 2>/dev/null || true
}

ug_install_main() {
  ins_reset
  local given rc mode got found linked count total_bytes entry shown top tested tmp_dest answer archive from url_mod
  while (( $# )); do
    if [[ $1 == --stage-only ]]; then
      ins_stage_only=1
      shift
      continue
    fi
    (( $# >= 2 )) || ins_usage
    case $1 in
      --name) ins_name=$2 ;;
      --version) ins_version=$2 ;;
      --url) ins_url=$2 ;;
      --sha256) ins_sha256=$2 ;;
      --kind) ins_kind=$2 ;;
      --program) ins_program=$2 ;;
      --store) ins_store=$2 ;;
      --stage-user) ins_stage_user=$2 ;;
      --test-seconds) ins_test_seconds=$2 ;;
      --tools) ins_tools=$2 ;;
      --strip) ins_strip=$2 ;;
      --test)
        (( ins_has_test_args )) || ins_test_args=()
        ins_has_test_args=1
        ins_test_args+=("$2")
        ;;
      *) ins_usage ;;
    esac
    shift 2
  done

  if [[ -n $ins_tools ]]; then
    (( EUID != 0 )) || ins_die unsafe '--tools is for tests and is refused as root; nothing changed'
    PATH=$ins_tools
  fi
  [[ -n $ins_name && -n $ins_version && -n $ins_url && -n $ins_sha256 && -n $ins_store ]] || ins_usage
  [[ -n $ins_program ]] || ins_program=$ins_name
  ins_fail_at input invalid-request 'correct tools.yml and push it again' none

  # Strict input validation: trust nothing in the request.
  local name_re='^[a-z0-9][a-z0-9._-]{0,63}$'
  local ver_re='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  local hex_re='^[0-9a-f]{64}$'
  local prog_re='^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*$'

  [[ $ins_name =~ $name_re ]] || ins_die settings "invalid tool name $ins_name; use lowercase letters, digits, ., _, -"
  [[ $ins_name != result.json && $ins_name != install.log ]] || ins_die settings "invalid tool name $ins_name; the store has a file with that name"
  if [[ ! $ins_version =~ $ver_re || $ins_version == latest || $ins_version == current ]]; then
    ins_die settings "invalid version $ins_version; pin an exact version, never latest"
  fi
  if [[ $ins_url != https://* || ${#ins_url} -gt 2000 || $ins_url == *[[:space:]]* || $ins_url == *[[:cntrl:]]* ]]; then
    ins_die unsafe "the URL must start with https://, have no spaces or control characters and be at most 2000 characters (${ins_url%%\?*})"
  fi
  [[ $ins_sha256 =~ $hex_re ]] || ins_die settings 'sha256 must be 64 lowercase hex digits'
  [[ $ins_kind == bin || $ins_kind == tar || $ins_kind == tar.gz || $ins_kind == zip ]] || ins_die settings "unknown kind $ins_kind; use bin, tar, tar.gz, or zip"
  if [[ $ins_kind == zip && $ug_os != Darwin ]]; then
    ins_die settings 'the kind zip works on macOS only'
  fi
  [[ $ins_strip == 0 || ( $ins_strip == 1 && $ins_kind != bin ) ]] || ins_die settings '--strip must be 0, or 1 for an archive'
  if [[ ! $ins_program =~ $prog_re ]]; then
    ins_die settings "invalid program path $ins_program; use a plain relative path"
  fi
  case "/$ins_program/" in
    */./* | */../*) ins_die settings "invalid program path $ins_program; use a plain relative path" ;;
  esac
  [[ $ins_store == /* && $ins_store != / ]] || ins_die settings "the store must be an absolute path ($ins_store)"
  if [[ ! $ins_test_seconds =~ ^[1-9][0-9]*$ ]] || (( ins_test_seconds < 1 || ins_test_seconds > 120 )); then
    ins_die settings "--test-seconds must be 1 to 120, not $ins_test_seconds"
  fi
  if (( ins_has_test_args )); then
    (( ${#ins_test_args[@]} >= 1 && ${#ins_test_args[@]} <= 20 )) || ins_die settings 'the test must be 1 to 20 words'
    for given in "${ins_test_args[@]}"; do
      [[ -n $given && ${#given} -le 200 ]] || ins_die settings 'each test word must be text of 1 to 200 characters'
      if [[ $given == *[[:cntrl:]]* ]]; then ins_die settings 'each test word must be text without control characters'; fi
    done
  else
    ins_test_args=(--version)
  fi
  ins_timeout_bin=$(command -v timeout) || ins_die settings 'this system has no timeout program, so the start test would have no limit; nothing changed'

  ins_uid=$(id -u)
  if [[ $ins_uid -eq 0 ]]; then
    if [[ $ins_stage_user != _ugstage ]]; then
      ins_die unsafe "as root only the staging user _ugstage is accepted, not $ins_stage_user; nothing changed"
    fi
    ins_stage_uid=$(id -u _ugstage 2>/dev/null) || ins_stage_uid=
    if [[ ! $ins_stage_uid =~ ^[1-9][0-9]*$ ]]; then
      ins_die unsafe "_ugstage must exist and must not have user number 0 (got \"$ins_stage_uid\"); nothing changed"
    fi
  elif [[ $ins_stage_user != none ]]; then
    ins_die refused "the staging user $ins_stage_user needs root"
  fi

  ins_tool_dir=$ins_store/$ins_name
  ins_dest=$ins_tool_dir/$ins_version
  ins_current_link=$ins_tool_dir/current
  ins_manifest=$ins_tool_dir/.manifest-$ins_version
  ins_test_file=$ins_tool_dir/.test-$ins_version

  umask 022
  if ins_is_root; then
    ins_check_folders "$ins_src_root"
    ins_check_folders "$ins_src_root/bin"
    ins_check_folders "$ins_src_root/lib"
    ins_check_file "$ins_lib_dir/install-tool.bash"
    ins_check_file "$ins_lib_dir/base.bash"
    ins_check_file "$ins_lib_dir/exit-codes"
    ins_check_file "$ins_src_root/bin/ug-install-tool"
  fi
  [[ -d $ins_store && ! -L $ins_store ]] || ins_die unsafe "$ins_store must be an existing folder"
  ins_check_folders "$ins_store"
  for given in "$ins_store/install.log" "$ins_store/.install.lock"; do
    if [[ -L $given || ( -e $given && ! -f $given ) ]]; then ins_die unsafe "$given must be a plain file"; fi
  done
  if [[ -e $ins_store/install.log ]] && ins_is_root; then
    mode=$(ug_mode_of "$ins_store/install.log") || ins_die unsafe "cannot read the mode of $ins_store/install.log"
    (( (8#$mode & 8#022) == 0 )) || ins_die unsafe "$ins_store/install.log must not be writable by group or others"
  fi
  ins_recovery_gate
  if [[ -L $ins_tool_dir || ( -e $ins_tool_dir && ! -d $ins_tool_dir ) ]]; then
    ins_die unsafe "$ins_tool_dir is not a tool folder; a tool folder never takes the place of an existing file"
  fi
  ins_must mkdir -p "$ins_tool_dir"
  ins_check_folders "$ins_tool_dir"
  if ins_is_root; then
    mode=$(ug_mode_of "$ins_store") || ins_die unsafe "cannot read the mode of $ins_store"
    (( (8#$mode & 8#005) == 5 )) || ins_die settings "other users cannot open the store $ins_store; give it mode 755"
  fi

  # One installation at a time. The lock belongs to this process through file 9
  # and ends with it. Another account that could open the lock file could hold it
  # and block every update.
  local lock=$ins_store/.install.lock
  ( umask 077; : >>"$lock" ) || ins_die failed "cannot write $lock"
  ins_must chmod 600 "$lock"
  exec 9>>"$lock" || ins_die failed "cannot open $lock"
  rc=0
  /usr/bin/ruby -e 'exit(File.for_fd(9, autoclose: false).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 75)' || rc=$?
  ins_fail_at lock busy 'try again later' next-look
  if (( rc == 75 )); then ins_die busy "another installation uses $ins_store"; fi
  (( rc == 0 )) || ins_die crashed "cannot lock $lock (exit $rc)"

  ins_event=failed
  trap ins_finish EXIT
  ins_must cd /
  ins_clear_stage_user
  ins_sweep
  test_spec=$(ins_test_spec) || ins_die failed 'cannot describe the start test'

  if [[ -e $ins_dest || -L $ins_dest ]]; then
    ins_fail_at verify store-mismatch 'reinstall the exact release' none
    if [[ -L $ins_dest || ! -d $ins_dest || -L $ins_manifest || ! -f $ins_manifest ]] ||
      ! found=$(ins_describe "$ins_dest") || [[ $found != "$(cat "$ins_manifest")" ]]; then
      ins_die unsafe "the stored $ins_name@$ins_version is not what was installed or not what is asked for; the version in use stays"
    fi
    local stored_spec='' test_changed=0 current_ok=0
    if [[ -f $ins_test_file && ! -L $ins_test_file ]]; then
      stored_spec=$(<"$ins_test_file")
    fi
    [[ $stored_spec == "$test_spec" ]] || test_changed=1
    if [[ $(readlink "$ins_current_link" 2>/dev/null) == "$ins_version" && $(ins_link_mode "$ins_current_link" 2>/dev/null) == 755 ]]; then
      current_ok=1
    fi
    if (( current_ok == 1 && test_changed == 0 )); then
      ins_event=unchanged
    else
      ins_smoke_test_stored "$ins_dest"
      if (( test_changed == 1 )); then
        ins_must ins_store_test_spec "$test_spec"
      fi
      if (( current_ok == 1 || ins_stage_only )); then
        ins_event=unchanged
      else
        ins_switch_current
        ins_event=switched
      fi
    fi
    if (( ! ins_stage_only )) && ins_is_root; then
      # A closed folder would install fine and then be useless for the agent.
      ins_must chmod 755 "$ins_tool_dir"
    fi
    printf '%s@%s\n' "$ins_name" "$ins_version"
    exit 0
  fi

  ins_stage=$(mktemp -d "$ins_store/.stage.XXXXXX") || ins_die failed "cannot make a staging folder in $ins_store"
  ins_must mkdir -p "$ins_stage/dl" "$ins_stage/unpack" "$ins_stage/copy"

  if [[ $ins_stage_user != none ]]; then
    # Traverse-only parent so _ugstage can reach its own 0700 subdirs without listing siblings.
    ins_must chmod 711 "$ins_stage"
    ins_must chown "$ins_stage_user" "$ins_stage/dl"
    # For a single file root writes into unpack itself, so _ugstage must not own it.
    [[ $ins_kind == bin ]] || ins_must chown "$ins_stage_user" "$ins_stage/unpack"
    ins_must chmod 700 "$ins_stage/dl" "$ins_stage/unpack"
    ins_must chmod 755 "$ins_stage/copy"
  fi

  archive=$ins_stage/dl/payload
  answer=
  ins_fail_at download download-unreachable 'check the network and address, then retry' after-300s
  if ! answer=$(ins_run_as_stage env -i PATH="$PATH" curl -q -fsSL --proto '=https' --connect-timeout 10 --max-time 120 --max-filesize "$ins_max_bytes" -w '%{http_code}' -o "$archive" "$ins_url"); then
    # Without what follows a question mark: that part can hold a key.
    shown=${ins_url%%\?*}
    if [[ $answer == 4[0-9][0-9] ]]; then
      ins_fail_at download download-not-found 'fix the release URL' none
    fi
    # The server answered that the file is not there or not for us: waiting does not help.
    [[ $answer != 4[0-9][0-9] ]] || ins_die failed "the server answers $answer for $shown; the version in use stays"
    ins_fail_at download download-unreachable 'check the network and address, then retry' after-300s
    ins_die unreachable "the download failed: $shown; the version in use stays"
  fi
  ins_fail_at download download-invalid-file 'replace the release archive' none
  ins_take_back "$ins_stage/dl"
  [[ -f $archive && ! -L $archive ]] || ins_die unsafe 'the downloaded archive is not a regular file'

  # Hash and unpack a file that belongs to root, so _ugstage cannot swap it.
  ins_verified=$ins_stage/verified
  ins_fail_at verify download-unreadable 'replace the release archive' none
  ins_must cp -- "$archive" "$ins_verified"
  ins_must chmod 444 "$ins_verified"

  got=$(ug_hash_file "$ins_verified") || ins_die failed 'cannot read the downloaded archive'
  if [[ $got != "$ins_sha256" ]]; then
    ins_fail_at verify sha256-mismatch 'check the release digest' none
    ins_die unsafe "sha256 mismatch for $ins_name@$ins_version (got $got, want $ins_sha256); the version in use stays"
  fi
  ins_fail_at unpack archive-invalid 'use a plain archive' none

  case $ins_kind in
    zip)
      # The tar of macOS turns a zip into a tar stream; other systems have no such tar.
      [[ $ug_os == Darwin ]] || ins_die settings 'the kind zip works on macOS only'
      ins_unpack_expanded /usr/bin/tar -cf - "@$ins_verified"
      ;;
    bin)
      ins_must mkdir -p "$ins_stage/unpack/$(dirname "$ins_program")"
      ins_must cp "$ins_verified" "$ins_stage/unpack/$ins_program"
      ins_must chmod 555 "$ins_stage/unpack/$ins_program"
      ;;
    tar) ins_unpack_tar "$ins_verified" ;;
    tar.gz) ins_unpack_expanded /usr/bin/gzip -dc ;;
  esac
  ins_take_back "$ins_stage/unpack"
  # A hard link could bring a file into the store that only root may read.
  ins_fail_at unpack archive-hard-link 'use a plain archive' none
  linked=$(find "$ins_stage/unpack" -type f -links +1) || ins_die failed 'cannot read the unpacked files'
  [[ -z $linked ]] || ins_die unsafe 'the archive contains a hard link'
  ins_fail_at unpack archive-unsafe 'use a plain archive' none

  # Validate the unpacked tree: no links, no special files, no setuid/setgid, bounded count and size.
  count=0
  total_bytes=0
  while IFS= read -r -d '' entry; do
    shown=${entry#"$ins_stage/unpack/"}
    # Such a name could control the terminal that shows the message.
    if [[ $shown == *[[:cntrl:]]* ]]; then ins_die unsafe 'a file name in the archive has a control character'; fi
    count=$((count + 1))
    (( count <= ins_max_files )) || ins_die unsafe "the archive has more than $ins_max_files entries"
    [[ ! -L $entry ]] || ins_die unsafe "the archive contains the link $shown"
    [[ -f $entry || -d $entry ]] || ins_die unsafe "the archive contains the special file $shown"
    [[ ! -u $entry && ! -g $entry ]] || ins_die unsafe "the archive contains the setuid/setgid file $shown"
    if [[ -f $entry ]]; then
      if [[ -z $ins_hook ]]; then
        case ${shown##*/} in
          post_install|post-install|pre_install|pre-install|postinstall|preinstall|postinst|preinst|postinst.sh|preinst.sh|postrm|prerm|postrm.sh|prerm.sh|post_install.sh|post-install.sh|pre_install.sh|pre-install.sh|postinstall.sh|preinstall.sh|setup_hook|setup-hook|setup_hook.sh|setup-hook.sh|install_hook|install-hook|install_hook.sh|install-hook.sh)
            ins_hook=$shown ;;
        esac
      fi
      size=$(wc -c <"$entry") || ins_die failed "cannot read $shown"
      total_bytes=$((total_bytes + size))
      (( total_bytes <= ins_max_bytes )) || ins_die unsafe 'the archive is too large'
    fi
  done < <(find "$ins_stage/unpack" -mindepth 1 -print0)
  if [[ -n $ins_hook ]]; then
    ins_fail_at unpack root-hook 'remove the hook' none
    ins_die unsafe "root hook: remove the hook $ins_hook from the package"
  fi
  from=$ins_stage/unpack
  if [[ $ins_strip == 1 ]]; then
    ins_fail_at unpack archive-strip-invalid 'use a plain archive' none
    # Exactly one folder at the top, which is left out: its name often has the version.
    top=$(find "$ins_stage/unpack" -mindepth 1 -maxdepth 1) || ins_die failed 'cannot read the unpacked files'
    [[ -n $top && $top != *$'\n'* && -d $top ]] || ins_die unsafe 'the archive does not have exactly one folder at its top'
    from=$top
  fi
  if [[ ! -f $from/$ins_program ]]; then
    ins_fail_at unpack archive-no-program 'fix the release archive' none
    ins_die failed "the archive has no program $ins_program"
  fi

  # The start test runs on a copy that _ugstage cannot change.
  ins_fail_at unpack archive-invalid 'replace the release archive' none
  ins_must cp -R "$from/." "$ins_stage/copy/"
  ins_must ins_lock_down "$ins_stage/copy"
  tested=$(ins_describe "$ins_stage/copy") || ins_die failed 'cannot read the unpacked files'
  ins_smoke_test "$ins_stage/copy"

  # Build the version on the store's own disk, compare it with what was tested, then switch.
  ins_fail_at activate staged-changed 'do not change the staged copy' none
  tmp_dest=$ins_tool_dir/.new-$ins_version-$$
  ins_must mkdir "$tmp_dest"
  ins_must cp -R "$ins_stage/copy/." "$tmp_dest/"
  ins_must ins_lock_down "$tmp_dest"
  [[ $(ins_describe "$tmp_dest") == "$tested" ]] || ins_die unsafe "$ins_name@$ins_version changed after its start test; the version in use stays"
  printf '%s\n' "$tested" >"$ins_tool_dir/.manifest.$$" || ins_die failed 'cannot write the manifest'
  ins_must chmod 444 "$ins_tool_dir/.manifest.$$"
  ins_must mv -f "$ins_tool_dir/.manifest.$$" "$ins_manifest"
  ins_must ins_store_test_spec "$test_spec"
  sync
  ins_must mv "$tmp_dest" "$ins_dest"
  if (( ins_stage_only )); then
    ins_event=staged
    printf '%s@%s staged\n' "$ins_name" "$ins_version"
    return 0
  fi
  ins_fail_at activate activate-failed 'check the tool store and try again' none
  ins_switch_current
  ins_event=installed
  if ins_is_root; then
    # A closed folder would install fine and then be useless for the agent.
    ins_must chmod 755 "$ins_tool_dir"
  fi

  printf '%s@%s\n' "$ins_name" "$ins_version"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  ug_install_main "$@"
fi
