#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C06.14
proof_name=owner_content_unreadable_in_stage
trigger='sudo tests/proof-drivers/c06-stage-read-denied.sh --scratch-root /private/tmp/c06-read-new'

c06_script=${BASH_SOURCE[0]}
[[ $c06_script == */* ]] || c06_script=./$c06_script
# shellcheck source=tests/proof-lib/drivers.bash
source "${c06_script%/*}/../proof-lib/drivers.bash" || exit 70
# shellcheck source=tests/proof-lib/c06.bash
source "${c06_script%/*}/../proof-lib/c06.bash" || exit 70
usage() {
  printf 'usage: c06-stage-read-denied.sh --scratch-root /private/tmp/NEW_DIR\n' >&2
}

scratch=''
if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run the root macOS unreadable-owner-content proof with the external proof trigger'
fi
c06_parse_stage_args "$@"
c06_require_scratch

[[ $(uname -s) == Darwin ]] || skip 'this proof needs macOS sandbox-exec and the _ugstage account'
[[ ${EUID:-$(id -u)} -eq 0 ]] || skip "run as root via sudo: $trigger"

c06_require_stage_uid
c06_require_stage_group
c06_require_sandbox_timeout
c06_find_repo "${BASH_SOURCE[0]}"
c06_init_scratch

observer=$scratch/observer
mkdir -- "$observer" || die 'cannot create the observer folder'
chmod 755 "$observer" || die 'cannot protect observer'
: >"$observer/read-result"
chown "$stage_uid:$stage_gid" "$observer/read-result" || die 'cannot assign observer file'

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
ins_timeout_bin=$timeout_bin

ins_lock_down "$stage_copy" || die 'ins_lock_down failed on the staged copy'

smoke_rc=0
(
  set +e
  ins_smoke_test "$stage_copy"
) >"$scratch/smoke.out" 2>"$scratch/smoke.err" || smoke_rc=$?
if (( smoke_rc != 0 )); then
  smoke_err=$(/usr/bin/tail -n 20 "$scratch/smoke.err")
  die "ins_smoke_test failed with exit $smoke_rc${smoke_err:+: $smoke_err}"
fi
[[ ! -s $scratch/smoke.out ]] || die 'ins_smoke_test wrote unexpected stdout'

result=$scratch/observed
result_err=$scratch/result.err
dd_rc=0
sudo -n -u _ugstage /bin/dd if="$observer/read-result" bs=4096 count=1 >"$result" 2>"$result_err" || dd_rc=$?
if (( dd_rc != 0 )); then
  dd_err=$(/usr/bin/tail -n 20 "$result_err")
  die "cannot collect read result (exit $dd_rc)${dd_err:+: $dd_err}"
fi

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
