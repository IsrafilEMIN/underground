#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C14.62
proof_name=expired_hold_fallback_available

skip() {
  printf 'skip %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: c14-expired-hold-fallback.sh --manifest FILE --evidence FILE --old-root DIR --new-root DIR\n' >&2
}

manifest=''
evidence=''
old_root=''
new_root=''
if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run tests/proof-drivers/c14-expired-hold-fallback.sh on macOS after 30 full days without approval with --manifest FILE --evidence FILE --old-root DIR --new-root DIR'
fi
while [[ $# -gt 0 ]]; do
  case $1 in
    --manifest) [[ $# -ge 2 ]] || { usage; exit 64; }; manifest=$2; shift 2 ;;
    --evidence) [[ $# -ge 2 ]] || { usage; exit 64; }; evidence=$2; shift 2 ;;
    --old-root) [[ $# -ge 2 ]] || { usage; exit 64; }; old_root=$2; shift 2 ;;
    --new-root) [[ $# -ge 2 ]] || { usage; exit 64; }; new_root=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 64 ;;
  esac
done

[[ $(uname -s) == Darwin ]] || skip 'the deferred proof runs on macOS with the intact proof accounts'
[[ $(id -u) != 0 ]] || skip 'run as the non-root proof owner'
[[ -n $manifest && -f $manifest && ! -L $manifest ]] ||
  skip '--manifest must name the old account manifest'
[[ -n $evidence && -f $evidence && ! -L $evidence ]] ||
  skip '--evidence must name the expired hold evidence without approval'
[[ -n $old_root && $old_root == /* && -d $old_root && ! -L $old_root ]] ||
  skip '--old-root must name the intact old account root'
[[ -n $new_root && $new_root == /* && -d $new_root && ! -L $new_root ]] ||
  skip '--new-root must name the new account root with any newer work'

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(cd -P "${script%/*}/../.." && pwd -P) || die 'cannot find the source tree'
now=$(date +%s)
/usr/bin/ruby -rjson -e '
  doc = JSON.parse(File.read(ARGV[0]))
  abort "evidence approval present" if doc.key?("approval")
  inactive = doc["inactive_since"]
  handovers = doc["handovers"]
  abort "missing inactive_since" unless inactive.is_a?(Integer)
  abort "missing handovers" unless handovers.is_a?(Array) && !handovers.empty? && handovers.all? { |t| t.is_a?(Integer) }
  review = [handovers.max, inactive].max + (30 * 86_400)
  abort "hold active" if ARGV[1].to_i < review
' "$evidence" "$now" 2>/dev/null ||
  skip 'the expired hold proof requires evidence without approval and a time at least 30 full days after the last handover and shutdown'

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
      detail = st.symlink? ? File.readlink(path) : ""
      puts "#{kind} #{format("%04o", st.mode & 0o7777)} #{path.sub(root, "")} #{hash} #{detail}"
    end
  ' "$1"
}

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c14.62.XXXXXX") || die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT

old_before=$(digest_tree "$old_root")
new_before=$(digest_tree "$new_root")

rc=0
out=$("$repo/migrate/ug-migrate" account retire --manifest "$manifest" --root "$old_root" \
  --evidence "$evidence" --now "$now" --json 2>"$work/retire.err") || rc=$?
[[ $rc == 2 ]] || die "retire did not demand explicit owner approval after expiry: exit $rc $out $(<"$work/retire.err")"
/usr/bin/ruby -rjson -e '
  doc = JSON.parse(ARGV[0])
  abort "wrong refusal" unless doc["ok"] == false && doc["id"] == "owner_approval"
' "$out" || die 'retire did not refuse without explicit owner approval'

rc=0
out=$("$repo/migrate/ug-migrate" account return --manifest "$manifest" --source "$old_root" \
  --newer "$new_root" --held "$work/held-newer" --target "$work/restored-old" \
  --evidence "$evidence" --now "$now" --json 2>"$work/return.err") || rc=$?
[[ $rc == 0 ]] || die "fallback return failed with exit $rc: $out $(<"$work/return.err")"
/usr/bin/ruby -rjson -e '
  doc = JSON.parse(ARGV[0])
  abort "return was not accepted" unless doc["ok"] == true && doc["return_gate"] == true &&
    doc["restored_old_copy"] == true && doc["newer_work_preserved_separately"] == true &&
    doc["old_copy_verified"] == true && doc["held_copy_verified"] == true &&
    doc["no_merge"] == true && doc["merged"] == false && doc["remove"] == false
' "$out" || die 'fallback return did not report the restored old copy and held newer copy'

[[ $(digest_tree "$work/restored-old") == "$old_before" ]] || die 'restored old copy differs from the intact old account'
[[ $(digest_tree "$work/held-newer") == "$new_before" ]] || die 'held newer copy differs from the new account'
[[ $(digest_tree "$old_root") == "$old_before" ]] || die 'fallback return changed the intact old account'
[[ $(digest_tree "$new_root") == "$new_before" ]] || die 'fallback return changed the new account'
printf 'PASS %s %s\n' "$case_name" "$proof_name"
