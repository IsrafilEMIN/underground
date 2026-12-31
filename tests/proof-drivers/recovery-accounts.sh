#!/bin/bash -p
# Only on a disconnected disposable Mac with the matching core installed.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CDPATH RUBYOPT RUBYLIB
umask 022
case_id=${1:-}
skip() { printf 'SKIP %s: %s\n' "$case_id" "$1" >&2; exit 77; }
die() { printf 'FAIL %s: %s\n' "$case_id" "$1" >&2; exit 1; }
case "$case_id" in
  C08.09|C08.49|C08.50|C08.55|C08.85) ;;
  *) skip 'specify C08.09, C08.49, C08.50, C08.55 or C08.85' ;;
esac
[[ ${UG_C08_DEVICE_PROOF:-} == 1 && ${UG_C08_DISPOSABLE_MAC:-} == offline ]] ||
  skip 'set UG_C08_DEVICE_PROOF=1 and UG_C08_DISPOSABLE_MAC=offline only on an offline disposable Mac'
[[ $EUID == 0 && $(uname -s) == Darwin ]] || skip 'requires root on macOS'
links=$(ifconfig -a) || skip 'cannot check network interfaces'
[[ $links != *'status: active'* ]] || skip 'disconnect active network interfaces first'
installed=/opt/underground
[[ -d /Library/Underground && -d $installed/owner && ! -L $installed/owner && -x $installed/bin/ug-recover ]] ||
  skip 'requires the installed host and source-enabled /opt/underground'
repo=$(cd -P "${BASH_SOURCE[0]%/*}/../.." && pwd -P) || skip 'cannot locate the reviewed source'
for file in bin/ug-recover lib/recovery.rb lib/tools.rb lib/sync.rb lib/places.rb lib/exit-codes; do
  cmp -s "$installed/$file" "$repo/core/$file" || skip "install the matching $file first"
done
owner_uid=$(stat -f %u "$installed/owner") || skip 'cannot identify the installed owner'
owner=$(id -un "$owner_uid") || skip 'no owner login'
agent_uid=$(id -u underground) || skip 'missing underground account'
host_uid=$(id -u ugagent) || skip 'missing ugagent account'
[[ $owner_uid != 0 && $agent_uid != 0 && $host_uid != 0 && $owner_uid != "$agent_uid" &&
   $owner_uid != "$host_uid" && $agent_uid != "$host_uid" && $owner != _ugstage ]] || skip 'requires distinct owner and agent logins'
as_user() {
  local user=$1
  shift
  sudo -n -u "$user" -- env -i PATH="$PATH" HOME=/var/empty "$@"
}
cd /private/tmp
for login in "$owner" underground ugagent; do
  [[ $(as_user "$login" id -un) == "$login" ]] || skip "cannot run as $login"
done
work=$(mktemp -d /private/tmp/ug-c08.XXXXXXXX) || die 'cannot make a temporary proof root'
live=
created_parents=()
cleanup() {
  local rc=$? bad=0 out='' rm_rc=0 i
  trap - EXIT INT TERM HUP
  if [[ -n ${live:-} ]]; then
    out=$(as_user underground /bin/rm -rf -- "$live" 2>&1) || rm_rc=$?
    if (( rm_rc != 0 )); then
      printf 'FAIL %s: cannot remove the temporary proof data (exit %s): %s\n' \
        "$case_id" "$rm_rc" "$(printf '%s\n' "$out" | /usr/bin/tail -n 20)" >&2
      bad=1
    fi
  fi
  if (( ${#created_parents[@]} > 0 )); then
    for ((i=${#created_parents[@]}-1; i>=0; i--)); do
      as_user underground /bin/rmdir -- "${created_parents[i]}" 2>/dev/null || true
    done
  fi
  rm_rc=0
  out=$(/bin/rm -rf -- "$work" 2>&1) || rm_rc=$?
  if (( rm_rc != 0 )); then
    printf 'FAIL %s: cannot remove the temporary proof root (exit %s): %s\n' \
      "$case_id" "$rm_rc" "$(printf '%s\n' "$out" | /usr/bin/tail -n 20)" >&2
    bad=1
  fi
  if (( rc == 0 && bad != 0 )); then rc=1; fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
chmod 755 "$work"
root=$work/root
store=$root/recovery
command=$installed/bin/ug-recover
commit=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
config=$root/config/$commit
mkdir -p "$root/owner" "$config"
chmod 700 "$root/owner"
printf 'user underground %s\nhome /Users/underground\n' "$agent_uid" >"$root/record"
chmod 444 "$root/record"
ln -s "$commit" "$root/config/current"
tool=c08proof
if [[ $case_id == C08.55 || $case_id == C08.85 ]]; then
  base=/Users/underground/.local/state/ug-data
  parent_rc=0
  parent_out=''
  parent_out=$(as_user underground /usr/bin/ruby -retc -e '
    user = Etc.getpwnam("underground")
    abort unless user.dir == "/Users/underground"
    base = ARGV.fetch(0)
    abort unless base == "/Users/underground/.local/state/ug-data"
    cur = user.dir
    s = File.lstat(cur)
    abort unless s.directory? && !s.symlink? && s.uid == user.uid &&
                 (s.mode & 0o022).zero? && File.realpath(cur) == cur
    base.sub("/Users/underground/", "").split("/").each do |part|
      cur = File.join(cur, part)
      begin
        s = File.lstat(cur)
        abort unless s.directory? && !s.symlink? && s.uid == user.uid &&
                     (s.mode & 0o022).zero? && File.realpath(cur) == cur
      rescue Errno::ENOENT
        Dir.mkdir(cur, 0o700)
        File.chmod(0o700, cur)
        puts cur
      end
    end
  ' "$base" 2>&1) || parent_rc=$?
  if (( parent_rc != 0 )); then
    skip "cannot prepare a private underground .local/state/ug-data without redirects (exit $parent_rc): $parent_out"
  fi
  while IFS= read -r line; do
    if [[ -n $line ]]; then created_parents+=("$line"); fi
  done <<<"$parent_out"
  tool=c08proof-$(uuidgen | tr 'A-Z' 'a-z')
  as_user underground /bin/mkdir -m 700 "$base/$tool" || die 'cannot create temporary tool data'
  live=$base/$tool
  rel=.local/state/ug-data/$tool/sessions
  as_user underground mkdir "$live/sessions"
  as_user underground /bin/sh -c 'printf "schema one\n" >"$1/history"' _ "$live/sessions"
  printf 'state:\n  - %s\nrecovery:\n  trial:\n    %s: trial.sh\n' "$rel" "$tool" >"$config/places.yml"
  cat >"$config/trial.sh" <<'TRIAL'
#!/bin/sh
set -eu
[ "$(id -un)" = underground ]
[ "$HOME" = "$UG_TRIAL_HOME" ]
[ "$PWD" = "$HOME" ]
[ "$UG_TRIAL_DATA" = "${HOME%/home}/data" ]
[ "$TMPDIR" = "${HOME%/home}/tmp" ]
tool=${UG_TRIAL_PROGRAM##*/}
history=$UG_TRIAL_DATA/.local/state/ug-data/$tool/sessions/history
[ "$(cat "$history")" = 'schema one' ]
[ "$("$UG_TRIAL_PROGRAM" --version)" = '2.0.0' ]
printf 'schema two\n' >"$history"
id -u >"$HOME/trial.uid"
TRIAL
  chmod 555 "$config/trial.sh"
else
  printf 'recovery:\n  stateless: [%s]\n' "$tool" >"$config/places.yml"
fi
chmod 444 "$config/places.yml"
for v in 1.0.0 2.0.0; do
  dir=$root/tools/$tool/$v
  mkdir -p "$dir"
  printf '#!/bin/sh\necho %s\n' "$v" >"$dir/$tool"
  chmod 555 "$dir/$tool" "$dir"
done
ln -s 1.0.0 "$root/tools/$tool/current"
# These offline cases exercise account boundaries, not download or daemon staging.
# Build the selection fixture before handing its folders to the owner.
mkdir -m 700 "$root/owner/places"
mkdir "$root/wish"
/usr/bin/ruby -I "$installed/lib" -rtools -rdigest -rtime - "$root" "$commit" "$tool" <<'SELECTION'
root, commit, name = ARGV
program = File.join(root, 'tools', name, '2.0.0', name)
tool = {'name'=>name, 'version'=>'2.0.0', 'kind'=>'bin', 'program'=>name,
        'url'=>'https://example.invalid/offline', 'sha256'=>Digest::SHA256.file(program).hexdigest,
        'test'=>['--version'], 'test_seconds'=>10}
wish = UG::Tools.wish_bytes(commit, [tool])
File.write(File.join(root, 'wish/tools.json'), wish)
request = Digest::SHA256.hexdigest(JSON.generate(UG::Tools.parse_wish_bytes(wish)['tools'].first))
entry = {'name'=>name, 'version'=>'2.0.0', 'request'=>request}
doc = {'format'=>1, 'commit'=>commit, 'tools'=>[entry.merge('state'=>'active')]}
File.write(File.join(root, 'owner/places', "#{commit}.json"), JSON.generate(doc))
result = doc.merge('state'=>'done', 'at'=>Time.now.utc.iso8601,
                   'tools'=>[entry.merge('exit'=>2, 'text'=>'offline fixture', 'stage'=>'recovery', 'error'=>'trial-required')])
File.write(File.join(root, 'tools/result.json'), JSON.generate(result))
UG::Tools.parse_result_bytes(File.binread(File.join(root, 'tools/result.json')))
SELECTION
chmod 600 "$root/owner/places/$commit.json"
chown "$owner_uid" "$root/owner/places/$commit.json" "$root/wish/tools.json"
chown "$owner_uid" "$root/owner/places" "$root/wish"
chown "$owner_uid" "$root/owner"
recover() { "$command" "$1" --root "$root" --tool "$tool" --version 2.0.0 --json; }
hashes() { (cd "$1" && find . -type f -exec shasum -a 256 {} + | LC_ALL=C sort); }
recover prepare
if [[ $case_id == C08.85 ]]; then
  mkdir -p "$work/beta/store"
  printf 'beta private\n' >"$work/beta/store/history"
  chmod 700 "$work/beta/store"
  chown "$owner_uid" "$work/beta/store" "$work/beta/store/history"
  as_user underground /bin/rm "$live/sessions/history"
  as_user underground /bin/rmdir "$live/sessions"
  as_user underground ln -s "$work/beta/store" "$live/sessions"
  before=$(hashes "$store")
  rc=0
  out=$(recover protect 2>&1) || rc=$?
  [[ $rc == 77 && $out == *"symlink in the data boundary at $rel"* ]] || die "unexpected redirect result: $rc $out"
  [[ $(hashes "$store") == "$before" && ! -e $store/pairs/$tool ]] || die 'redirect created a snapshot or changed recovery state'
  [[ $(cat "$work/beta/store/history") == 'beta private' && -L $live/sessions ]] || die 'redirect changed the target or link'
  printf 'PASS %s\n' "$case_id"
  exit 0
fi
recover protect
pair=("$store/pairs/$tool"/pair-1.0.0-*)
[[ ${#pair[@]} == 1 && -f ${pair[0]}/pair.json ]] || die 'missing protected snapshot'
state=$store/state.json
[[ $(stat -f '%u:%Lp' "$store") == 0:700 && $(stat -f '%u:%Lp' "$state") == 0:600 ]] || die 'unsafe store ownership or mode'
case "$case_id" in
  C08.49|C08.50)
    before=$(hashes "$store")
    if [[ $case_id == C08.49 ]]; then users=(underground ugagent); else users=("$owner"); fi
    for login in "${users[@]}"; do
      mkdir "$work/$login"
      chown "$login" "$work/$login"
      as_user "$login" /usr/bin/ruby - "$store" "$work/$login" "${pair[0]}/pair.json" <<'PROBE'
store, scratch, manifest = ARGV
state = File.join(store, 'state.json')
def denied(operation)
  yield
  abort "unexpected access: #{operation}"
rescue Errno::EACCES, Errno::EPERM
end
replacement = File.join(scratch, 'replacement')
File.write(replacement, 'replacement')
denied('list') { Dir.children(store) }
[state, manifest].each do |path|
  denied('read') { File.read(path) }
  denied('replace') { File.rename(replacement, path) }
  denied('delete') { File.unlink(path) }
end
PROBE
    done
    if [[ $case_id == C08.50 ]]; then
      rc=0
      out=$(as_user "$owner" "$command" recover --root "$root" --tool "$tool" 2>&1) || rc=$?
      [[ $rc == 77 && $out == *'run ug-recover as root'* && $out == *'trusted recovery operation'* ]] || die "wrong owner guidance: $rc $out"
    fi
    [[ $(hashes "$store") == "$before" ]] || die 'account probe changed the store'
    ;;
  C08.55)
    before=$(hashes "${pair[0]}")
    [[ $(cat "${pair[0]}/data/$rel/history") == 'schema one' ]] || die 'snapshot lacks the original session'
    recover try
    trial=$root/trial/$tool/2.0.0
    [[ $(cat "$trial/home/trial.uid") == "$agent_uid" && $(stat -f %u "$trial/home/trial.uid") == "$agent_uid" ]] || die 'trial did not run as underground'
    [[ $(cat "$trial/data/$rel/history") == 'schema two' && $(cat "$live/sessions/history") == 'schema one' ]] || die 'trial migration was not isolated'
    [[ $(hashes "${pair[0]}") == "$before" ]] || die 'protected snapshot hashes changed during trial'
    ;;
  C08.09)
    recover try
    digest=$(as_user underground /usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0])).fetch("tools").fetch(ARGV[1]).fetch("trial_digest")' "$root/recovery.json" "$tool")
    [[ $digest =~ ^[a-f0-9]{64}$ ]] || die 'no public trial digest'
    before=$(hashes "$store")
    for login in underground ugagent; do
      rc=0
      out=$(as_user "$login" "$command" accept --root "$root" --tool "$tool" --version 2.0.0 --confirm "$digest" 2>&1) || rc=$?
      [[ $rc == 77 && $out == *owner-only* ]] || die "wrong confirmation result for $login: $rc $out"
    done
    [[ $(hashes "$store") == "$before" ]] || die 'agent confirmation altered the pending trial'
    approval=$root/owner/withdrawal-approval.json
    as_user "$owner" /usr/bin/ruby -I "$installed/lib" -rplaces - "$root/owner" <<'APPROVE'
plan = {'format'=>1, 'plan_id'=>'a'*64, 'source_id'=>'b'*64, 'candidate'=>'c'*64,
        'removals'=>['tool:c08proof'], 'missing'=>[], 'dependents'=>[], 'installation'=>'proof'}
written = UG::Places.write_approval(ARGV[0], plan)
abort unless UG::Places.read_approval(ARGV[0]) == written
APPROVE
    chown "$agent_uid" "$approval"
    [[ $(stat -f %Lp "$approval") == 600 ]] || die 'approval mode changed'
    as_user "$owner" /usr/bin/ruby -I "$installed/lib" -rplaces - "$root/owner" <<'DENY'
begin
  UG::Places.read_approval(ARGV[0])
  abort 'read an agent-owned approval'
rescue UG::Error => e
  abort unless e.code == 77 && e.id == 'withdrawal-unsafe' && e.message.include?('plain owner file')
end
DENY
    ;;
esac
printf 'PASS %s\n' "$case_id"
