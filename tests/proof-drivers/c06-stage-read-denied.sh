#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C06.14
proof_name=owner_content_unreadable_in_stage
trigger='sudo tests/proof-drivers/c06-stage-read-denied.sh --scratch-root /private/tmp/c06-read-new'

skip() {
  printf 'skip %s %s: %s; external proof trigger: %s\n' "$case_name" "$proof_name" "$1" "$trigger" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: c06-stage-read-denied.sh --scratch-root /private/tmp/NEW_DIR\n' >&2
}

scratch=''
cleanup() {
  local rc=$?
  if [[ -n ${scratch:-} && ( -e $scratch || -L $scratch ) ]]; then
    chmod -R u+w -- "$scratch" 2>/dev/null || true
    rm -rf -- "$scratch" 2>/dev/null || true
  fi
  exit "$rc"
}

if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run the root macOS unreadable-owner-content proof with the external proof trigger'
fi
while [[ $# -gt 0 ]]; do
  case $1 in
    --scratch-root)
      [[ $# -ge 2 ]] || { usage; exit 64; }
      scratch=$2
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 64 ;;
  esac
done

[[ -n $scratch && $scratch =~ ^/private/tmp/[A-Za-z0-9._-]+$ ]] ||
  skip '--scratch-root must name a new direct child of /private/tmp with a plain name'
[[ ${scratch##*/} != . && ${scratch##*/} != .. ]] ||
  skip '--scratch-root must name a new direct child of /private/tmp with a plain name'
[[ -d /private/tmp && ! -L /private/tmp ]] || skip '/private/tmp is not an existing directory'
[[ ! -e $scratch && ! -L $scratch ]] || skip "scratch root $scratch must not already exist"

[[ $(uname -s) == Darwin ]] || skip 'this proof needs macOS sandbox-exec and the _ugstage account'
[[ ${EUID:-$(id -u)} -eq 0 ]] || skip "run as root via sudo: $trigger"

stage_uid=$(id -u _ugstage 2>/dev/null || true)
[[ $stage_uid =~ ^[1-9][0-9]*$ ]] || skip 'the _ugstage account must exist with a nonzero uid'
[[ $stage_uid != 0 ]] || skip '_ugstage must not be root'
stage_gid=$(id -g _ugstage 2>/dev/null || true)
[[ $stage_gid =~ ^[0-9]+$ ]] || skip 'cannot resolve the _ugstage group'
stage_check=$(sudo -n -u _ugstage -- /usr/bin/id -u 2>/dev/null || true)
[[ $stage_check == "$stage_uid" ]] ||
  skip "sudo -n -u _ugstage must work without a password and return uid $stage_uid (got '${stage_check:-none}')"

sandbox_bin=$(command -v sandbox-exec 2>/dev/null || true)
[[ -n $sandbox_bin && $sandbox_bin == /* && -x $sandbox_bin ]] ||
  skip 'sandbox-exec is missing; the production network isolation cannot run'
unset -f timeout 2>/dev/null || true
timeout_bin=$(command -v timeout 2>/dev/null || true)
[[ -n $timeout_bin && $timeout_bin == /* && -x $timeout_bin ]] ||
  skip 'timeout is missing from the fixed PATH; the production start test has no limit'

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(cd -P "${script%/*}/../.." && pwd -P) || skip 'cannot find the source tree'
lib=$repo/core/lib/install-tool.bash
[[ -f $lib && ! -L $lib && -f $repo/core/lib/base.bash && -f $repo/core/lib/exit-codes ]] ||
  skip "the production install library is missing under $repo/core/lib"

# shellcheck source=core/lib/install-tool.bash disable=SC1091
source "$lib"

trap cleanup EXIT

mkdir -- "$scratch" || die "cannot create scratch root $scratch"
chown root:wheel "$scratch" || die 'cannot set scratch root owner'
chmod 755 "$scratch" || die 'cannot set scratch root mode 755'

observer=$scratch/observer
mkdir -- "$observer" || die 'cannot create the observer folder'
chown "$stage_uid:$stage_gid" "$observer" || die 'cannot set the observer owner'
chmod 700 "$observer" || die 'cannot set the observer mode 700'

secret_marker='OWNER_MARKER_CONTENT_7c1e9a'
secret_history='SESSION_HISTORY_CONTENT_4b2d8f'

owner_home=$scratch/owner-home
marker=$owner_home/owner-marker
session_dir=$owner_home/.local/state/ug-data/demo/sessions
history=$session_dir/history
mkdir -p -- "$session_dir" || die 'cannot create the protected fixture folders'
chown -R root:wheel "$owner_home" || die 'cannot set the protected fixture owner'
chmod 700 "$owner_home" \
  "$owner_home/.local" \
  "$owner_home/.local/state" \
  "$owner_home/.local/state/ug-data" \
  "$owner_home/.local/state/ug-data/demo" \
  "$session_dir" || die 'cannot set the protected fixture folder modes'
printf '%s\n' "$secret_marker" >"$marker" || die 'cannot write the owner marker'
printf '%s\n' "$secret_history" >"$history" || die 'cannot write the session history'
chown root:wheel "$marker" "$history" || die 'cannot set the protected file owner'
chmod 600 "$marker" "$history" || die 'cannot set the protected file mode 600'

stage_copy=$scratch/copy
mkdir -- "$stage_copy" || die 'cannot create the staged copy folder'
cat >"$stage_copy/check.rb" <<'RUBY'
marker_path, history_path, observer_dir = ARGV
results = {}
[['marker', marker_path], ['session', history_path]].each do |key, path|
  begin
    File.read(path)
    results[key] = 'UNEXPECTED_READ_OK'
  rescue SystemCallError => e
    results[key] = e.class.name
  rescue StandardError => e
    results[key] = e.class.name
  end
end
File.open(File.join(observer_dir, 'read-result'), File::WRONLY | File::CREAT | File::TRUNC, 0o600) do |file|
  file.puts "uid=#{Process.uid}"
  file.puts "euid=#{Process.euid}"
  file.puts "marker=#{results['marker']}"
  file.puts "session=#{results['session']}"
end
denied = %w[marker session].all? do |key|
  value = results[key]
  value == 'Errno::EACCES' || value == 'Errno::EPERM'
end
exit(denied ? 0 : 1)
RUBY
{
  printf '#!/bin/bash\nset -u\nrc=0\n'
  printf '/usr/bin/ruby %q %q %q %q || rc=$?\n' "$stage_copy/check.rb" "$marker" "$history" "$observer"
  printf '[[ $rc == 0 ]] || exit "$rc"\n'
  printf 'printf "demo 1.0.0\\n"\n'
} >"$stage_copy/demo" || die 'cannot write the staged payload'
chown -R root:wheel "$stage_copy" || die 'cannot set the staged tree owner'
chmod 755 "$stage_copy" || die 'cannot set the staged copy folder mode'
chmod 444 "$stage_copy/check.rb" || die 'cannot set the check file mode'
chmod 555 "$stage_copy/demo" || die 'cannot set the payload mode'

ins_reset
ins_name=demo
ins_version=1.0.0
ins_program=demo
ins_test_args=(--version)
ins_test_seconds=15
ins_stage_user=_ugstage
ins_stage_uid=$stage_uid
ins_uid=0
ins_fail_at start start-test-failed 'fix the release or test' none
ins_timeout_bin=$(command -v timeout)

ins_lock_down "$stage_copy" || die 'ins_lock_down failed on the staged copy'

smoke_rc=0
(
  set +e
  ins_smoke_test "$stage_copy"
) >"$scratch/smoke.out" 2>"$scratch/smoke.err" || smoke_rc=$?
if (( smoke_rc != 0 )); then
  smoke_err=$(<"$scratch/smoke.err")
  die "ins_smoke_test failed with exit $smoke_rc${smoke_err:+: $smoke_err}"
fi
[[ ! -s $scratch/smoke.out ]] || die 'ins_smoke_test wrote unexpected stdout'

result=$observer/read-result
[[ -f $result && ! -L $result ]] || die 'the start test did not write the observer read result'
result_uid=$(/usr/bin/stat -f '%u' "$result" 2>/dev/null || true)
[[ $result_uid == "$stage_uid" ]] ||
  die "the observer read result owner ${result_uid:-none} is not _ugstage uid $stage_uid"

uid=''
euid=''
marker_class=''
session_class=''
lines=0
while IFS= read -r line || [[ -n $line ]]; do
  lines=$((lines + 1))
  case $line in
    uid=*)
      [[ -z $uid ]] || die 'duplicate uid in the observer read result'
      uid=${line#uid=}
      ;;
    euid=*)
      [[ -z $euid ]] || die 'duplicate euid in the observer read result'
      euid=${line#euid=}
      ;;
    marker=*)
      [[ -z $marker_class ]] || die 'duplicate marker result in the observer read result'
      marker_class=${line#marker=}
      ;;
    session=*)
      [[ -z $session_class ]] || die 'duplicate session result in the observer read result'
      session_class=${line#session=}
      ;;
    *) die "unexpected observer read result line: $line" ;;
  esac
done <"$result"

[[ $lines == 4 ]] || die "the observer read result had $lines lines, not 4"
[[ $uid =~ ^[1-9][0-9]*$ ]] || die "observed uid '$uid' is not a nonzero uid"
[[ $euid =~ ^[1-9][0-9]*$ ]] || die "observed euid '$euid' is not a nonzero uid"
[[ $uid != 0 && $euid != 0 ]] || die 'the start test ran as root'
[[ $uid == "$stage_uid" && $euid == "$stage_uid" ]] ||
  die "observed uid $uid and euid $euid are not _ugstage uid $stage_uid"
case $marker_class in
  Errno::EACCES|Errno::EPERM) ;;
  *) die "the owner marker read was not denied by permissions: ${marker_class:-empty}" ;;
esac
case $session_class in
  Errno::EACCES|Errno::EPERM) ;;
  *) die "the session history read was not denied by permissions: ${session_class:-empty}" ;;
esac

for file in "$result" "$scratch/smoke.out" "$scratch/smoke.err"; do
  [[ -f $file ]] || continue
  content=$(<"$file")
  [[ $content != *"$secret_marker"* ]] || die "owner marker content leaked into ${file#"$scratch"/}"
  [[ $content != *"$secret_history"* ]] || die "session history content leaked into ${file#"$scratch"/}"
done

printf 'PASS %s %s\n' "$case_name" "$proof_name"
