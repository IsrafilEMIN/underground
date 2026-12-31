#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 022

die() {
  printf 'FAIL C08.51 recovery_store_stage_denied: %s\n' "$1" >&2
  exit 1
}

[[ $EUID == 0 ]] || { printf 'Run as root.\n' >&2; exit 77; }
[[ $(/usr/bin/uname -s) == Darwin ]] || { printf 'Run on macOS.\n' >&2; exit 77; }
stage_uid=$(/usr/bin/id -u _ugstage 2>/dev/null) || {
  printf 'The staging account _ugstage is missing.\n' >&2
  exit 77
}
[[ $stage_uid =~ ^[0-9]+$ && $stage_uid != 0 ]] || {
  printf 'The staging account _ugstage has no usable uid.\n' >&2
  exit 77
}

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(CDPATH='' cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
work=$(mktemp -d /private/tmp/ug-recovery-stage.XXXXXX) || die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == /private/tmp/ug-recovery-stage.* ]]; then
    chmod -R -- u+w "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

chmod 755 "$work" || die 'cannot open the proof work folder'
root=$work/root
home=$work/home
mkdir -p "$root/tools" "$root/owner" "$root/recovery" "$home" "$work/ug/bin" "$work/ug/lib" ||
  die 'cannot make the proof folders'
chmod 755 "$root" "$root/tools" "$home" "$work/ug" "$work/ug/bin" "$work/ug/lib" ||
  die 'cannot open the proof folders'
chmod 700 "$root/owner" "$root/recovery" || die 'cannot protect the proof folders'
printf 'marker\n' >"$root/recovery/state.json" || die 'cannot write the proof state'
chmod 600 "$root/recovery/state.json" || die 'cannot protect the proof state'

cp "$repo/core/bin/ug-recover" "$work/ug/bin/ug-recover" || die 'cannot copy ug-recover'
cp "$repo/core/lib/recovery.rb" "$repo/core/lib/sync.rb" "$repo/core/lib/tools.rb" \
  "$repo/core/lib/exit-codes" "$work/ug/lib/" || die 'cannot copy the recovery library'
chmod 755 "$work/ug/bin/ug-recover" || die 'cannot open the copied ug-recover'
chmod 644 "$work/ug/lib/recovery.rb" "$work/ug/lib/sync.rb" "$work/ug/lib/tools.rb" \
  "$work/ug/lib/exit-codes" || die 'cannot open the copied recovery library'

out=''
if out=$(/usr/bin/sudo -n -u _ugstage /bin/cat "$root/recovery/state.json" 2>/dev/null); then
  die 'the staging account read the recovery state'
fi
[[ -z $out ]] || die 'the staging account saw recovery state text'

if /usr/bin/sudo -n -u _ugstage /bin/ls "$root/recovery" >/dev/null 2>&1; then
  die 'the staging account listed the recovery store'
fi

rc=0
out=$(/usr/bin/sudo -n -u _ugstage /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty \
  /bin/bash "$work/ug/bin/ug-recover" prepare --root "$root" --test-mode --home "$home" \
  --tool demo --version 1.0.0 2>&1) || rc=$?
[[ $rc == 77 ]] || die "the staging account run exited $rc instead of 77: $out"
[[ $out == *'recovery store denied'* ]] || die "the denial does not say recovery store denied: $out"
[[ $out == *'_ugstage'* ]] || die "the denial does not name _ugstage: $out"
[[ $out == *'run ug-recover as root'* ]] || die "the denial does not say to run ug-recover as root: $out"

printf 'PASS C08.51 recovery_store_stage_denied\n'
