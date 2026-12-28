#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C14.55
proof_name=isolated_restore_without_original

skip() {
  printf 'skip %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: c14-isolated-restore.sh --restored ROOT --manifest FILE --evidence FILE --program PATH --old-home ABSENT_PATH\n' >&2
}

restored=''
manifest=''
evidence=''
program=''
old_home=''
if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run tests/proof-drivers/c14-isolated-restore.sh on macOS after the archive restore with --restored ROOT --manifest FILE --evidence FILE --program PATH --old-home ABSENT_PATH while the old account home is absent'
fi
while [[ $# -gt 0 ]]; do
  case $1 in
    --restored) [[ $# -ge 2 ]] || { usage; exit 64; }; restored=$2; shift 2 ;;
    --manifest) [[ $# -ge 2 ]] || { usage; exit 64; }; manifest=$2; shift 2 ;;
    --evidence) [[ $# -ge 2 ]] || { usage; exit 64; }; evidence=$2; shift 2 ;;
    --program) [[ $# -ge 2 ]] || { usage; exit 64; }; program=$2; shift 2 ;;
    --old-home) [[ $# -ge 2 ]] || { usage; exit 64; }; old_home=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 64 ;;
  esac
done

[[ $(uname -s) == Darwin ]] || skip 'the deferred proof runs on macOS with the restored proof installation'
[[ $(id -u) != 0 ]] || skip 'run as the non-root proof owner'
[[ -n $restored && $restored == /* && -d $restored && ! -L $restored ]] ||
  skip '--restored must name the restored account root created from the compact archive'
[[ -n $manifest && -f $manifest && ! -L $manifest ]] ||
  skip '--manifest must name the copied account manifest'
[[ -n $evidence && -f $evidence && ! -L $evidence ]] ||
  skip '--evidence must name the accepted restore evidence'
[[ -n $program && $program == /* && -x $program ]] ||
  skip '--program must name the matching installed program that reopens the restored stores and journal'
[[ -n $old_home && $old_home == /* && ! -e $old_home && ! -L $old_home ]] ||
  skip '--old-home must name the absent old account home path; hide or remove the old account first'

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c14.55.XXXXXX") || die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT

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
      puts "#{kind} #{path.sub(root, "")} #{hash}"
    end
  ' "$1"
}

before=$(digest_tree "$restored")
rc=0
out=$("$repo/core/bin/ug-inventory" verify --manifest "$manifest" --root "$restored" \
  --evidence "$evidence" --json 2>"$work/verify.err") || rc=$?
[[ $rc == 0 ]] || die "manifest verify failed with exit $rc: $out $(<"$work/verify.err")"
/usr/bin/ruby -rjson -e '
  doc = JSON.parse(ARGV[0])
  abort "verify did not accept the restored root" unless doc["ok"] == true && doc["restore_accepted"] == true
' "$out" || die 'manifest verify did not accept the restored root'

stores=()
while IFS= read -r -d '' file; do
  stores+=("$file")
done < <(find "$restored" -type f \( -name '*.db' -o -name '*.sqlite' -o -name '*.sqlite3' \) -print0)
[[ ${#stores[@]} -gt 0 ]] ||
  skip '--restored must hold at least one SQLite store to reopen with the matching program'
n=0
for db in "${stores[@]}"; do
  copy=$work/store-$n.db
  cp -- "$db" "$copy" || die "cannot copy the restored store $(basename "$db")"
  check=$(/usr/bin/sqlite3 "$copy" 'pragma integrity_check;' 2>&1) ||
    die "the restored store $(basename "$db") did not open: $check"
  [[ $check == ok ]] || die "the restored store $(basename "$db") failed integrity_check: $check"
  n=$((n + 1))
done

journals=()
while IFS= read -r -d '' file; do
  journals+=("$file")
done < <(find "$restored" -type f \( -name 'journal.jsonl' -o -name '*.journal.jsonl' \) -print0)
[[ ${#journals[@]} -gt 0 ]] ||
  skip '--restored must hold at least one copied journal.jsonl to reopen'
for journal in "${journals[@]}"; do
  /usr/bin/ruby -rjson -e '
    File.binread(ARGV[0]).split("\n", -1).each do |line|
      next if line.empty?
      text = line.force_encoding(Encoding::UTF_8)
      abort "journal line is not UTF-8" unless text.valid_encoding?
      JSON.parse(text)
    end
  ' "$journal" || die "the restored journal $(basename "$journal") did not reopen"
done

env -i PATH="$PATH" HOME="$restored" TMPDIR="$work" "$program" --version >/dev/null 2>"$work/program.err" ||
  die "the matching program did not run without the old account: $(<"$work/program.err")"

after=$(digest_tree "$restored")
[[ $before == "$after" ]] || die 'reopening the restored stores changed the restored root'
printf 'PASS %s %s\n' "$case_name" "$proof_name"
