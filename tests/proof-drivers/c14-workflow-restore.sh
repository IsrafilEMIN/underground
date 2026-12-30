#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C14.58
proof_name=workflow_failure_blocks_restore

skip() {
  printf 'skip %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: c14-workflow-restore.sh --restored ROOT --manifest FILE --evidence FILE --workflow COMMAND --missing-link PATH\n' >&2
}

restored=''
manifest=''
evidence=''
workflow=''
missing_link=''
if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run tests/proof-drivers/c14-workflow-restore.sh on macOS with --restored ROOT --manifest FILE --evidence FILE --workflow COMMAND --missing-link PATH where COMMAND is the restored workflow program that needs the missing config link'
fi
while [[ $# -gt 0 ]]; do
  case $1 in
    --restored) [[ $# -ge 2 ]] || { usage; exit 64; }; restored=$2; shift 2 ;;
    --manifest) [[ $# -ge 2 ]] || { usage; exit 64; }; manifest=$2; shift 2 ;;
    --evidence) [[ $# -ge 2 ]] || { usage; exit 64; }; evidence=$2; shift 2 ;;
    --workflow) [[ $# -ge 2 ]] || { usage; exit 64; }; workflow=$2; shift 2 ;;
    --missing-link) [[ $# -ge 2 ]] || { usage; exit 64; }; missing_link=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 64 ;;
  esac
done

[[ $(uname -s) == Darwin ]] || skip 'the deferred proof runs on macOS with the restored proof installation'
[[ $(id -u) != 0 ]] || skip 'run as the non-root proof owner'
[[ -n $restored && $restored == /* && -d $restored && ! -L $restored ]] ||
  skip '--restored must name the restored account root'
[[ -n $manifest && -f $manifest && ! -L $manifest ]] ||
  skip '--manifest must name the copied account manifest'
[[ -n $evidence && -f $evidence && ! -L $evidence ]] ||
  skip '--evidence must name the restore evidence for the restored account'
[[ -n $workflow && $workflow == /* && -x $workflow ]] ||
  skip '--workflow must name the matching restored workflow program'
[[ -n $missing_link && $missing_link == /* && ! -e $missing_link && ! -L $missing_link ]] ||
  skip '--missing-link must name the absent config link that breaks the restored workflow'

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c14.58.XXXXXX") || die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT

stores=()
while IFS= read -r -d '' file; do
  stores+=("$file")
done < <(find "$restored" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0)
[[ ${#stores[@]} -gt 0 ]] || skip '--restored must hold at least one restored SQLite database with committed rows'
found_rows=0
n=0
for db in "${stores[@]}"; do
  copy=$work/store-$n.db
  cp -- "$db" "$copy" || die 'cannot copy the restored database for a read-only row check'
  for suffix in -wal -journal; do
    if [[ -f $db$suffix ]]; then
      cp -- "$db$suffix" "$copy$suffix" || die 'cannot copy a restored database sidecar for a read-only row check'
    fi
  done
  check=$(/usr/bin/sqlite3 "$copy" 'pragma integrity_check;' 2>&1) ||
    die "the restored database did not open: $check"
  [[ $check == ok ]] || die "the restored database failed integrity_check: $check"
  while IFS= read -r table; do
    [[ -n $table ]] || continue
    rows=$(/usr/bin/sqlite3 "$copy" "select count(*) from \"$table\";")
    if [[ $rows =~ ^[0-9]+$ ]] && ((rows >= 1)); then
      found_rows=1
      break
    fi
  done < <(/usr/bin/sqlite3 "$copy" "select name from sqlite_master where type='table' order by name;")
  if ((found_rows)); then
    break
  fi
  n=$((n + 1))
done
((found_rows)) || die 'the restored database has no table with committed rows'

rc=0
env -i PATH="$PATH" HOME="$restored" TMPDIR="$work" "$workflow" >"$work/workflow.out" 2>"$work/workflow.err" || rc=$?
if ((rc == 0)); then
  die 'the restored workflow succeeded with the missing config link absent'
fi

/usr/bin/ruby -rjson -e '
  doc = JSON.parse(File.read(ARGV[0]))
  doc["restore"]["workflow_passed"] = false
  File.write(ARGV[1], JSON.generate(doc))
' "$evidence" "$work/blocked-evidence.json" || die 'cannot prepare the failed-workflow evidence'

rc=0
out=$("$repo/migrate/ug-migrate" account verify --manifest "$manifest" --root "$restored" \
  --evidence "$work/blocked-evidence.json" --json 2>"$work/verify.err") || rc=$?
[[ $rc == 1 ]] || die "verify did not return 1 for the failed workflow: exit $rc $out $(<"$work/verify.err")"
/usr/bin/ruby -rjson -e '
  doc = JSON.parse(ARGV[0])
  abort "wrong refusal" unless doc["ok"] == false && doc["code"] == 1 && doc["id"] == "workflow_failed"
' "$out" || die 'verify did not refuse with workflow_failed'

printf 'PASS %s %s\n' "$case_name" "$proof_name"
