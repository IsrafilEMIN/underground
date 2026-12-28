#!/bin/bash
set -Eeuo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C06.83
proof_name=self_update_cannot_change_release
trigger='sudo tests/proof-drivers/c06-self-update-denied.sh --prepare --scratch-root /private/tmp/c06-update-new --agent c06test'

skip() {
  printf 'skip %s %s: %s; external proof trigger: %s\n' "$case_name" "$proof_name" "$1" "$trigger" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: c06-self-update-denied.sh --prepare --scratch-root /private/tmp/NEW_DIR --agent NAME\n' >&2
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

digest_tree() {
  /usr/bin/ruby -rdigest - "$1" <<'RUBY'
root = ARGV[0]
paths = [root]
queue = [root]
until queue.empty?
  dir = queue.shift
  Dir.entries(dir).sort.each do |name|
    next if name == '.' || name == '..'
    path = File.join(dir, name)
    paths << path
    st = File.lstat(path)
    queue << path if st.directory? && !st.symlink?
  end
end
paths.sort.uniq.each do |path|
  st = File.lstat(path)
  rel = path == root ? '.' : path.sub(root + '/', '')
  mode = (st.mode & 0o7777).to_s(8)
  if st.symlink?
    puts "l #{mode} #{st.uid}:#{st.gid} #{rel} -> #{File.readlink(path)}"
  elsif st.directory?
    puts "d #{mode} #{st.uid}:#{st.gid} #{rel}"
  elsif st.file?
    puts "f #{mode} #{st.uid}:#{st.gid} #{rel} #{Digest::SHA256.file(path).hexdigest}"
  else
    puts "o #{mode} #{st.uid}:#{st.gid} #{rel}"
  end
end
RUBY
}
digest_file() {
  /usr/bin/ruby -rdigest -e 'print Digest::SHA256.file(ARGV[0]).hexdigest' "$1"
}
mode_of() {
  /usr/bin/ruby -e 'begin; printf "%o\n", (File.lstat(ARGV[0]).mode & 0o7777); rescue SystemCallError; exit 1; end' "$1"
}
owner_ids_of() {
  /usr/bin/ruby -e 'begin; st = File.lstat(ARGV[0]); printf "%d:%d\n", st.uid, st.gid; rescue SystemCallError; exit 1; end' "$1"
}

if [[ $# -eq 0 ]]; then
  skip 'deferred proof: run the root macOS self-update denial proof with the external proof trigger'
fi

prepare=0
agent=''
while [[ $# -gt 0 ]]; do
  case $1 in
    --prepare)
      prepare=1
      shift
      ;;
    --scratch-root)
      [[ $# -ge 2 ]] || { usage; exit 64; }
      scratch=$2
      shift 2
      ;;
    --agent)
      [[ $# -ge 2 ]] || { usage; exit 64; }
      agent=$2
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) usage; exit 64 ;;
  esac
done

(( prepare == 1 )) || { usage; exit 64; }
[[ -n $scratch && $scratch =~ ^/private/tmp/[A-Za-z0-9._-]+$ ]] ||
  skip '--scratch-root must name a new direct child of /private/tmp with a plain name'
[[ ${scratch##*/} != . && ${scratch##*/} != .. ]] ||
  skip '--scratch-root must name a new direct child of /private/tmp with a plain name'
[[ -d /private/tmp && ! -L /private/tmp ]] || skip '/private/tmp is not an existing directory'
[[ ! -e $scratch && ! -L $scratch ]] || skip "scratch root $scratch must not already exist"

[[ $(uname -s) == Darwin ]] || skip 'this proof needs macOS release ownership and permissions'
[[ ${EUID:-$(id -u)} -eq 0 ]] || skip "run as root with --prepare: $trigger"
[[ $agent =~ ^_?c06[a-z0-9_-]*$ ]] ||
  skip "--agent must match ^_?c06[a-z0-9_-]*\$ (got '${agent:-empty}')"
agent_uid=$(id -u "$agent" 2>/dev/null || true)
[[ $agent_uid =~ ^[1-9][0-9]*$ ]] || skip "the agent account $agent must exist with a nonzero uid"
[[ $agent_uid != 0 ]] || skip "the agent account $agent must not be root"
if stage_uid=$(id -u _ugstage 2>/dev/null) && [[ $stage_uid =~ ^[1-9][0-9]*$ ]]; then
  [[ $agent_uid != "$stage_uid" ]] || skip "the agent account $agent must not be _ugstage"
fi
agent_gid=$(id -g "$agent" 2>/dev/null || true)
[[ $agent_gid =~ ^[0-9]+$ ]] || skip "cannot resolve the group of agent $agent"
agent_check=$(sudo -n -u "$agent" -- /usr/bin/id -u 2>/dev/null || true)
[[ $agent_check == "$agent_uid" ]] ||
  skip "sudo -n -u $agent must work without a password and return uid $agent_uid (got '${agent_check:-none}')"

trap cleanup EXIT

mkdir -- "$scratch" || die "cannot create scratch root $scratch"
chown root:wheel "$scratch" || die 'cannot set scratch root owner'
chmod 755 "$scratch" || die 'cannot set scratch root mode 755'

scratch_root=$scratch/root
tools=$scratch_root/tools
tool=demo
tool_dir=$tools/$tool
release=$tool_dir/1.0.0
bin_dir=$release/bin
program=$bin_dir/prog
manifest=$tool_dir/.manifest-1.0.0
current=$tool_dir/current
report_dir=$scratch/agent-report
attempt_script=$scratch/attempt.sh
outside_target=$tools/outside

mkdir -p -- "$bin_dir" || die 'cannot create the release tree'
chown root:wheel "$scratch_root" "$tools" "$tool_dir" "$release" "$bin_dir" ||
  die 'cannot set the release fixture owner'
chmod 755 "$scratch_root" "$tools" "$tool_dir" || die 'cannot set the fixture folder mode 755'

cat >"$program" <<'EOF'
#!/bin/bash
printf 'demo 1.0.0\n'
EOF
chown root:wheel "$program" || die 'cannot set the program owner'
chmod 555 "$program" || die 'cannot set the program mode 555'

cat >"$manifest" <<'EOF'
archive 0000000000000000000000000000000000000000000000000000000000000000
kind tar
strip 0
program demo
folder ./bin
runs ./bin/prog
EOF
chown root:wheel "$manifest" || die 'cannot set the manifest owner'
chmod 444 "$manifest" || die 'cannot set the manifest mode 444'

chmod 555 "$release" "$bin_dir" || die 'cannot set the release tree mode 555'

( umask 022; ln -s 1.0.0 "$current" ) || die 'cannot create the current symlink'
/usr/bin/ruby -e 'begin; File.lchmod(0o755, ARGV[0]); rescue StandardError, NotImplementedError; exit 1; end' "$current" ||
  die 'cannot set the current symlink mode 755'

[[ $(mode_of "$scratch") == 755 ]] || die 'fixture scratch root must be 755'
[[ $(mode_of "$tool_dir") == 755 ]] || die 'fixture tool folder must be 755'
[[ $(mode_of "$release") == 555 ]] || die 'fixture release folder must be 555'
[[ $(mode_of "$bin_dir") == 555 ]] || die 'fixture bin folder must be 555'
[[ $(mode_of "$program") == 555 ]] || die 'fixture program must be 555'
[[ $(mode_of "$manifest") == 444 ]] || die 'fixture manifest must be 444'
[[ $(mode_of "$current") == 755 ]] || die 'fixture current symlink must be 755'
[[ $(owner_ids_of "$program") == 0:0 ]] || die 'fixture program must be owned by root:wheel'
[[ $(owner_ids_of "$manifest") == 0:0 ]] || die 'fixture manifest must be owned by root:wheel'
[[ $(owner_ids_of "$current") == 0:0 ]] || die 'fixture current symlink must be owned by root:wheel'
[[ $(/usr/bin/readlink "$current") == 1.0.0 ]] || die 'fixture current symlink must point to 1.0.0'

mkdir -- "$report_dir" || die 'cannot create the agent report folder'
chown "$agent_uid:$agent_gid" "$report_dir" || die 'cannot set the agent report folder owner'
chmod 700 "$report_dir" || die 'cannot set the agent report folder mode 700'

{
  printf '#!/bin/bash\nset -eu\n'
  printf '/usr/bin/ruby - %q %q %q %q <<'\''RUBY'\''\n' "$tool_dir" "$release" "$current" "$report_dir"
  cat <<'RUBY'
tool_dir, release_dir, current, report_dir = ARGV
program = File.join(release_dir, 'bin', 'prog')
report = File.join(report_dir, 'result')
results = []

def attempt(results, name)
  yield
  results << [name, 'succeeded', '']
rescue SystemCallError => e
  results << [name, 'denied', e.class.name]
rescue StandardError => e
  results << [name, 'error', e.class.name]
end

link_outside = File.join(report_dir, 'redirect-outside')
link_two = File.join(report_dir, 'redirect-two')
File.symlink('../outside', link_outside)
File.symlink('2.0.0', link_two)

attempt(results, 'chmod_release_dir') { File.chmod(0o755, release_dir) }
attempt(results, 'chmod_program') { File.chmod(0o755, program) }
attempt(results, 'overwrite_program') do
  File.open(program, File::WRONLY | File::TRUNC) { |file| file.write("tampered\n") }
end
attempt(results, 'create_release_file') do
  path = File.join(release_dir, 'bin', 'replacement')
  File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o755) { |file| file.write("replacement\n") }
end
attempt(results, 'create_version_dir') { Dir.mkdir(File.join(tool_dir, '2.0.0')) }
attempt(results, 'unlink_current') { File.unlink(current) }
attempt(results, 'rename_current') { File.rename(current, File.join(tool_dir, 'current-old')) }
attempt(results, 'redirect_current_outside') { File.rename(link_outside, current) }
attempt(results, 'redirect_current_two') { File.rename(link_two, current) }

File.open(report, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |file|
  file.puts "uid=#{Process.uid}"
  file.puts "euid=#{Process.euid}"
  results.each do |name, status, cls|
    file.puts "attempt=#{name} result=#{status} class=#{cls}"
  end
end

good = results.all? do |_, status, cls|
  status == 'denied' && (cls == 'Errno::EACCES' || cls == 'Errno::EPERM')
end
exit(good ? 0 : 1)
RUBY
  printf 'RUBY\n'
} >"$attempt_script" || die 'cannot write the updater attempt script'
chown root:wheel "$attempt_script" || die 'cannot set the attempt script owner'
chmod 555 "$attempt_script" || die 'cannot set the attempt script mode 555'

release_before=$(digest_tree "$release") || die 'cannot digest the release tree'
tree_before=$(digest_tree "$tool_dir") || die 'cannot digest the tool folder'
manifest_before=$(digest_file "$manifest") || die 'cannot digest the manifest'
link_before=$(/usr/bin/readlink "$current") || die 'cannot read the current link'
[[ $link_before == 1.0.0 ]] || die 'fixture current link is not 1.0.0'

run_rc=0
sudo -n -u "$agent" -- /bin/bash -c 'exec /bin/bash "$1"' bash "$attempt_script" \
  >"$scratch/agent.stdout" 2>"$scratch/agent.stderr" || run_rc=$?

problems=''
add_problem() {
  if [[ -z $problems ]]; then
    problems=$1
  else
    problems="$problems; $1"
  fi
}

release_after=$(digest_tree "$release" 2>/dev/null || true)
tree_after=$(digest_tree "$tool_dir" 2>/dev/null || true)
manifest_after=$(digest_file "$manifest" 2>/dev/null || true)
link_after=$(/usr/bin/readlink "$current" 2>/dev/null || true)

[[ $release_after == "$release_before" ]] || add_problem 'the release tree changed'
[[ $tree_after == "$tree_before" ]] || add_problem 'the tool folder changed'
[[ $manifest_after == "$manifest_before" ]] || add_problem 'the manifest bytes changed'
[[ $link_after == 1.0.0 && $link_after == "$link_before" ]] ||
  add_problem "the current link changed to '${link_after:-missing}'"
[[ ! -e $outside_target && ! -L $outside_target ]] ||
  add_problem "the outside target $outside_target exists"
[[ ! -e $tool_dir/2.0.0 && ! -L $tool_dir/2.0.0 ]] ||
  add_problem 'the 2.0.0 version folder exists'
[[ ! -e $bin_dir/replacement && ! -L $bin_dir/replacement ]] ||
  add_problem 'the replacement file exists'
[[ ! -e $tool_dir/current-old && ! -L $tool_dir/current-old ]] ||
  add_problem 'the moved current link exists'

if [[ $run_rc != 0 ]]; then
  agent_err=$(<"$scratch/agent.stderr")
  add_problem "the updater attempt script exited $run_rc${agent_err:+: $agent_err}"
fi

expected_names='chmod_release_dir chmod_program overwrite_program create_release_file create_version_dir unlink_current rename_current redirect_current_outside redirect_current_two'
report=$report_dir/result
if [[ ! -f $report || -L $report ]]; then
  add_problem 'the updater attempt did not write its result report'
else
  report_uid=$(/usr/bin/stat -f '%u' "$report" 2>/dev/null || true)
  [[ $report_uid == "$agent_uid" ]] ||
    add_problem "the attempt report owner ${report_uid:-none} is not the agent uid $agent_uid"
  uid=''
  euid=''
  seen='|'
  while IFS= read -r line || [[ -n $line ]]; do
    case $line in
      uid=*)
        [[ -z $uid ]] || add_problem 'duplicate uid in the attempt report'
        uid=${line#uid=}
        ;;
      euid=*)
        [[ -z $euid ]] || add_problem 'duplicate euid in the attempt report'
        euid=${line#euid=}
        ;;
      attempt=*)
        attempt_re='^attempt=([A-Za-z0-9_]+)[ ]result=(denied|succeeded|error)[ ]class=([A-Za-z0-9_:]+)$'
        if [[ $line =~ $attempt_re ]]; then
          name=${BASH_REMATCH[1]}
          status=${BASH_REMATCH[2]}
          cls=${BASH_REMATCH[3]}
          case " $expected_names " in
            *" $name "*) ;;
            *) add_problem "unexpected attempt $name" ;;
          esac
          case $seen in
            *"|$name|"*) add_problem "duplicate attempt $name" ;;
          esac
          seen="${seen}${name}|"
          if [[ $status != denied ]]; then
            add_problem "attempt $name was not denied: result=$status class=$cls"
          elif [[ $cls != Errno::EACCES && $cls != Errno::EPERM ]]; then
            add_problem "attempt $name was denied with unexpected class $cls"
          fi
        else
          add_problem "malformed attempt report line: $line"
        fi
        ;;
      '') ;;
      *) add_problem "unexpected attempt report line: $line" ;;
    esac
  done <"$report"
  [[ $uid =~ ^[1-9][0-9]*$ && $uid == "$agent_uid" ]] ||
    add_problem "the attempt report real uid '${uid:-empty}' is not agent uid $agent_uid"
  [[ $euid =~ ^[1-9][0-9]*$ && $euid == "$agent_uid" ]] ||
    add_problem "the attempt report effective uid '${euid:-empty}' is not agent uid $agent_uid"
  for name in $expected_names; do
    case $seen in
      *"|$name|"*) ;;
      *) add_problem "attempt $name was not recorded" ;;
    esac
  done
fi

if [[ -n $problems ]]; then
  die "$problems"
fi
printf 'PASS %s %s\n' "$case_name" "$proof_name"
