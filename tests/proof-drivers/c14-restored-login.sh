#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C14.67
proof_name=restored_login_requires_reauthorization

skip() {
  printf 'skip %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: c14-restored-login.sh --restored-home DIR --evidence FILE --login-probe COMMAND\n' >&2
}

restored_home=''
evidence=''
probe=''
if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run tests/proof-drivers/c14-restored-login.sh on macOS with --restored-home DIR --evidence FILE --login-probe COMMAND after restoring the account without copied credentials or sessions'
fi
while [[ $# -gt 0 ]]; do
  case $1 in
    --restored-home) [[ $# -ge 2 ]] || { usage; exit 64; }; restored_home=$2; shift 2 ;;
    --evidence) [[ $# -ge 2 ]] || { usage; exit 64; }; evidence=$2; shift 2 ;;
    --login-probe) [[ $# -ge 2 ]] || { usage; exit 64; }; probe=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 64 ;;
  esac
done

[[ $(uname -s) == Darwin ]] || skip 'the deferred proof runs on macOS with the restored account home'
[[ $(id -u) != 0 ]] || skip 'run as the non-root proof owner'
[[ -n $restored_home && $restored_home == /* && -d $restored_home && ! -L $restored_home ]] ||
  skip '--restored-home must name the restored account home'
[[ -n $evidence && -f $evidence && ! -L $evidence ]] ||
  skip '--evidence must name the restore evidence with reauthorization references'
[[ -n $probe && $probe == /* && -x $probe ]] ||
  skip '--login-probe must name the executable that tries the restored login without reauthorization'

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c14.67.XXXXXX") || die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT

rc=0
"$repo/core/bin/ug-retire-check" restore <"$evidence" >"$work/valid.out" 2>"$work/valid.err" || rc=$?
[[ $rc == 0 ]] || die "restore evidence was not accepted: exit $rc $(<"$work/valid.err")"
[[ $(<"$work/valid.out") == 'restore: passed' ]] || die 'restore evidence did not report a pass'

/usr/bin/ruby -rjson -e '
  doc = JSON.parse(File.read(ARGV[0]))
  restore = doc["restore"]
  r = restore.is_a?(Hash) && restore["reauthorization"].is_a?(Hash) ? restore["reauthorization"] : restore
  abort "no reauthorization object" unless r.is_a?(Hash)
  refs = r["credential_references"]
  abort "no credential references" unless refs.is_a?(Array) && !refs.empty? && refs.all? { |value| value.is_a?(String) && !value.strip.empty? }
  abort "credential reference repeats" unless refs.uniq.size == refs.size
  abort "credential values copied" unless r["credential_values_copied"] == false
  abort "session copied" unless r["session_copied"] == false
  abort "old account not preserved" unless r["old_account_preserved"] == true
' "$evidence" || die 'restore evidence does not record separate credential references and reauthorization'

for field in credential_values_copied session_copied; do
  /usr/bin/ruby -rjson - "$evidence" "$work/copied-$field.json" "$field" <<'RUBY' || die "cannot prepare the copied-$field evidence"
doc_path, out, field = ARGV
doc = JSON.parse(File.read(doc_path))
restore = doc["restore"]
r = restore.is_a?(Hash) && restore["reauthorization"].is_a?(Hash) ? restore["reauthorization"] : restore
abort "no reauthorization object" unless r.is_a?(Hash)
r[field] = true
File.write(out, JSON.generate(doc))
RUBY
  rc=0
  "$repo/core/bin/ug-retire-check" restore <"$work/copied-$field.json" >"$work/copied-$field.out" 2>"$work/copied-$field.err" || rc=$?
  [[ $rc == 76 ]] || die "$field evidence was not refused with 76: exit $rc $(<"$work/copied-$field.err")"
  [[ ! -s $work/copied-$field.out && $(<"$work/copied-$field.err") == *'unsafe restore'* ]] ||
    die "$field evidence did not name unsafe restore"
done

/usr/bin/ruby -rjson - "$evidence" "$work/old-account.json" <<'RUBY' || die 'cannot prepare the unpreserved old-account evidence'
doc_path, out = ARGV
doc = JSON.parse(File.read(doc_path))
restore = doc["restore"]
r = restore.is_a?(Hash) && restore["reauthorization"].is_a?(Hash) ? restore["reauthorization"] : restore
abort "no reauthorization object" unless r.is_a?(Hash)
r["old_account_preserved"] = false
File.write(out, JSON.generate(doc))
RUBY
rc=0
"$repo/core/bin/ug-retire-check" restore <"$work/old-account.json" >"$work/old-account.out" 2>"$work/old-account.err" || rc=$?
[[ $rc == 76 ]] || die "unpreserved old-account evidence was not refused with 76: exit $rc $(<"$work/old-account.err")"
[[ ! -s $work/old-account.out && $(<"$work/old-account.err") == *'unsafe restore'* ]] ||
  die 'unpreserved old-account evidence did not name unsafe restore'

rc=0
env -i PATH="$PATH" HOME="$restored_home" TMPDIR="$work" "$probe" >"$work/probe.out" 2>"$work/probe.err" || rc=$?
if ((rc == 0)); then
  die 'the restored login worked without reauthorization'
fi

printf 'PASS %s %s\n' "$case_name" "$proof_name"
