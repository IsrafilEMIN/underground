#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C06.02
proof_name=start_test_is_isolated_staging_identity
trigger='sudo tests/proof-drivers/c06-stage-identity.sh --scratch-root /private/tmp/c06-identity-new'

c06_script=${BASH_SOURCE[0]}
[[ $c06_script == */* ]] || c06_script=./$c06_script
# shellcheck source=tests/proof-lib/drivers.bash
source "${c06_script%/*}/../proof-lib/drivers.bash" || exit 70
# shellcheck source=tests/proof-lib/c06.bash
source "${c06_script%/*}/../proof-lib/c06.bash" || exit 70
usage() {
  printf 'usage: c06-stage-identity.sh --scratch-root /private/tmp/NEW_DIR\n' >&2
}

scratch=''
if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run the root macOS start-test identity proof with the external proof trigger'
fi
c06_parse_stage_args "$@"
c06_require_scratch

[[ $(uname -s) == Darwin ]] || skip 'this proof needs macOS sandbox-exec and the _ugstage account'
[[ ${EUID:-$(id -u)} -eq 0 ]] || skip "run as root via sudo from the non-root owner: $trigger"

c06_find_repo "${BASH_SOURCE[0]}"
c06_require_stage_uid

owner_uid=''
if [[ -n ${SUDO_USER:-} ]]; then
  [[ $SUDO_USER != root ]] || skip 'the invoking owner must not be root; run sudo from the non-root owner'
  owner_uid=$(id -u "$SUDO_USER" 2>/dev/null || true)
  [[ $owner_uid =~ ^[1-9][0-9]*$ ]] || skip "cannot resolve a nonzero uid for the invoking owner $SUDO_USER"
  if [[ -n ${SUDO_UID:-} ]]; then
    [[ $SUDO_UID =~ ^[1-9][0-9]*$ && $SUDO_UID == "$owner_uid" ]] ||
      skip "SUDO_UID $SUDO_UID does not match the invoking owner $SUDO_USER ($owner_uid)"
  fi
else
  if [[ -n ${SUDO_UID:-} ]]; then
    owner_uid=$SUDO_UID
  else
    owner_uid=$(/usr/bin/stat -f '%u' "$repo" 2>/dev/null || true)
  fi
  [[ $owner_uid =~ ^[1-9][0-9]*$ ]] ||
    skip 'run via sudo from the non-root owner so SUDO_USER names the invoking owner (no nonzero SUDO_USER or SUDO_UID and the checkout owner is not non-root)'
fi
[[ $owner_uid != "$stage_uid" ]] || skip "_ugstage uid $stage_uid must differ from the invoking owner uid $owner_uid"

c06_require_stage_group
c06_require_sandbox_timeout
c06_init_scratch

observer=$scratch/observer
mkdir -- "$observer" || die 'cannot create the observer folder'
chmod 755 "$observer" || die 'cannot protect observer'
: >"$observer/raw"
chown "$stage_uid:$stage_gid" "$observer/raw" || die 'cannot assign observer file'

stage_copy=$scratch/copy
mkdir -- "$stage_copy" || die 'cannot create the staged copy folder'
{
  printf '#!/bin/bash\nset -eu\n'
  printf 'obs=%q\n' "$observer"
  cat <<'PAYLOAD'
{
  printf 'ruid=%s\n' "$(/usr/bin/id -ru)"
  printf 'euid=%s\n' "$(/usr/bin/id -u)"
  printf 'user=%s\n' "$(/usr/bin/id -un)"
  if [[ -n ${HOME+x} ]]; then
    printf 'home=set:%s\n' "$HOME"
  else
    printf 'home=unset\n'
  fi
  printf 'path=%s\n' "${PATH-}"
} >"$obs/raw" 2>&1 || exit 70
printf 'demo 1.0.0\n'
PAYLOAD
} >"$stage_copy/demo" || die 'cannot write the staged payload'
chown -R root:wheel "$stage_copy" || die 'cannot set the staged tree owner'
chmod 755 "$stage_copy" || die 'cannot set the staged copy folder mode'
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

identity=$observer/identity
identity_err=$scratch/identity.err
dd_rc=0
sudo -n -u _ugstage /bin/dd if="$observer/raw" bs=4096 count=1 >"$identity" 2>"$identity_err" || dd_rc=$?
if (( dd_rc != 0 )); then
  dd_err=$(/usr/bin/tail -n 20 "$identity_err")
  die "cannot collect observer identity (exit $dd_rc)${dd_err:+: $dd_err}"
fi

ruid=''
euid=''
user=''
home=''
seen_path=''
lines=0
while IFS= read -r line || [[ -n $line ]]; do
  lines=$((lines + 1))
  case $line in
    ruid=*)
      [[ -z $ruid ]] || die 'duplicate ruid in the identity observer'
      ruid=${line#ruid=}
      ;;
    euid=*)
      [[ -z $euid ]] || die 'duplicate euid in the identity observer'
      euid=${line#euid=}
      ;;
    user=*)
      [[ -z $user ]] || die 'duplicate user in the identity observer'
      user=${line#user=}
      ;;
    home=*)
      [[ -z $home ]] || die 'duplicate home in the identity observer'
      home=${line#home=}
      ;;
    path=*)
      [[ -z $seen_path ]] || die 'duplicate path in the identity observer'
      seen_path=${line#path=}
      ;;
    *) die "unexpected identity observer line: $line" ;;
  esac
done <"$identity"

[[ $lines == 5 ]] || die "the identity observer had $lines lines, not 5"
[[ $ruid =~ ^[1-9][0-9]*$ ]] || die "observed real uid '$ruid' is not a nonzero uid"
[[ $euid =~ ^[1-9][0-9]*$ ]] || die "observed effective uid '$euid' is not a nonzero uid"
[[ $ruid != 0 && $euid != 0 ]] || die 'the start test ran as root'
[[ $ruid == "$stage_uid" ]] || die "observed real uid $ruid is not _ugstage uid $stage_uid"
[[ $euid == "$stage_uid" ]] || die "observed effective uid $euid is not _ugstage uid $stage_uid"
[[ $ruid != "$owner_uid" && $euid != "$owner_uid" ]] ||
  die "the start test ran with the invoking owner uid $owner_uid"
[[ $user == _ugstage ]] || die "observed user name '$user' is not _ugstage"
[[ $home == unset ]] || die "HOME was visible to the start test: $home"
[[ $seen_path == /usr/bin:/bin ]] ||
  die "PATH in the start test was '$seen_path', not /usr/bin:/bin"

printf 'PASS %s %s\n' "$case_name" "$proof_name"
