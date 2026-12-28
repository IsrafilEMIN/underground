cs_git() {
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null /usr/bin/git -c user.name=test -c user.email=test@example.invalid "$@"
}

cs_make_runner() {
  cat >"$CS_BASE/runner.rb" <<'RUBY'
require 'json'
require 'base64'
sync_path = ARGV[0]
source_path = ARGV[1]
request_path = ARGV[2]
out_path = ARGV[3]
require sync_path
require source_path
request = JSON.parse(File.read(request_path))
if request['git_bin']
  UG::Source.send(:remove_const, :GIT_BIN)
  UG::Source.const_set(:GIT_BIN, request['git_bin'])
end
if request['timeout']
  UG::Source.send(:remove_const, :FETCH_TIMEOUT)
  UG::Source.const_set(:FETCH_TIMEOUT, request['timeout'])
end
source = nil
result = {}
yielded_dir = nil
begin
  mode = request['mode'] || 'capture'
  if mode == 'validate_batch'
    batch = { 'good' => [], 'bad' => [] }
    request['good'].each do |source_string|
      begin
        value = UG::Source.validate_source!(source_string)
        batch['good'] << { 'source' => source_string, 'ok' => true, 'value' => value }
      rescue UG::Error => e
        batch['good'] << { 'source' => source_string, 'ok' => false, 'code' => e.code, 'id' => e.id, 'text' => e.message, 'action' => e.action }
      end
    end
    request['bad'].each do |source_string|
      begin
        value = UG::Source.validate_source!(source_string)
        batch['bad'] << { 'source' => source_string, 'ok' => true, 'value' => value }
      rescue UG::Error => e
        batch['bad'] << { 'source' => source_string, 'ok' => false, 'code' => e.code, 'id' => e.id, 'text' => e.message, 'action' => e.action }
      end
    end
    result['value'] = batch
  else
    source = UG::Source.new(request['config'], request['data'])
    value = source.with_snapshot(request['previous']) do |dir, commit|
      yielded_dir = dir
      info = { 'dir' => dir, 'commit' => commit, 'exists' => File.directory?(dir) }
      if request['capture']
        entries = []
        walk = lambda do |root, rel|
          Dir.entries(root).sort.each do |name|
            next if name == '.' || name == '..'
            path = File.join(root, name)
            rel_path = rel.empty? ? name : rel + '/' + name
            st = File.lstat(path)
            entry = { 'path' => rel_path, 'mode' => (st.mode & 0777).to_s(8) }
            if st.symlink?
              entry['kind'] = 'symlink'
            elsif st.directory?
              entry['kind'] = 'dir'
              entries << entry
              walk.call(path, rel_path)
              next
            elsif st.file?
              entry['kind'] = 'file'
              entry['data'] = Base64.strict_encode64(File.binread(path))
            else
              entry['kind'] = 'other'
            end
            entries << entry
          end
        end
        walk.call(dir, '')
        info['entries'] = entries
      end
      File.write(request['ready'], '1') if request['ready']
      sleep request['hold'].to_f if request['hold']
      raise 'block-boom' if mode == 'raise'
      if request['return'].is_a?(String)
        request['return']
      else
        info
      end
    end
    result['value'] = value
  end
rescue UG::Error => e
  result['error'] = { 'code' => e.code, 'id' => e.id, 'text' => e.message, 'action' => e.action }
rescue StandardError => e
  result['raised'] = e.class.name
  result['raised_message'] = e.message
end
if yielded_dir
  result['cleaned'] = !File.exist?(yielded_dir)
  result['dir'] = yielded_dir
end
if source
  result['unpushed'] = source.unpushed
end
File.write(out_path, JSON.generate(result))
RUBY
}

cs_fixture() {
  ug_mktemp_dir
  CS_BASE=$UG_TMPDIR
  CS_REMOTE=$CS_BASE/remote.git
  CS_WORK=$CS_BASE/work
  CS_CLONE=$CS_BASE/clone
  CS_DATA=$CS_BASE/data
  CS_REQ=$CS_BASE/request.json
  CS_OUT=$CS_BASE/out.json
  CS_ERR=$CS_BASE/err
  CS_SYNC=$UG_REPO_ROOT/core/lib/sync.rb
  CS_SOURCE=$UG_REPO_ROOT/core/lib/source.rb
  mkdir -p "$CS_DATA" || fail 'cannot make the data folder'
  chmod 700 "$CS_DATA" || fail 'cannot set the data folder mode'
  cs_make_runner
  cs_git init --bare --quiet --template= "$CS_REMOTE" || fail 'cannot make the remote'
  cs_git --git-dir="$CS_REMOTE" symbolic-ref HEAD refs/heads/main || fail 'cannot set the remote branch'
  cs_git init --quiet --template= "$CS_WORK" || fail 'cannot make the work repo'
  cs_git -C "$CS_WORK" checkout -q -b main || fail 'cannot make the work branch'
  cs_git -C "$CS_WORK" remote add origin "$CS_REMOTE" || fail 'cannot set the work remote'
  printf '%s\n' '#!/bin/sh' 'exit 3' >"$CS_BASE/fake-exit"
  chmod +x "$CS_BASE/fake-exit" || fail 'cannot make the fake git'
  CS_FAKE=$CS_BASE/fake-exit
}

cs_work_file() {
  local name=$1 content=$2
  case $name in
    */*) mkdir -p "$CS_WORK/${name%/*}" || fail 'cannot make a work folder' ;;
  esac
  printf '%s' "$content" >"$CS_WORK/$name" || fail "cannot write $name"
}

cs_publish() {
  cs_git -C "$CS_WORK" add -A || fail 'cannot add work files'
  cs_git -C "$CS_WORK" commit -q -m "$1" || fail 'cannot commit work files'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" main || fail 'cannot push work files'
  cs_git --git-dir="$CS_REMOTE" symbolic-ref HEAD refs/heads/main || fail 'cannot set the remote head'
  CS_TIP=$(cs_git --git-dir="$CS_REMOTE" rev-parse main) || fail 'cannot read the remote tip'
}

cs_clone_source() {
  cs_git clone -q "$CS_REMOTE" "$CS_CLONE" || fail 'cannot clone the source'
}

cs_request() {
  local mode=${1:-capture} source=$2 branch=$3 data=$4 previous=${5:-}
  local auth=${6:-} gitbin=${7:-} timeout=${8:-}
  CS_MODE=$mode CS_SOURCE=$source CS_BRANCH=$branch CS_DATA=$data CS_PREV=$previous \
  CS_AUTH=$auth CS_GITBIN=$gitbin CS_TIMEOUT=$timeout \
  CS_HOLD=${CS_HOLD:-} CS_READY=${CS_READY:-} CS_RETURN=${CS_RETURN:-} \
  /usr/bin/ruby -rjson -e '
    cfg = { "source" => ENV["CS_SOURCE"] }
    branch = ENV["CS_BRANCH"].to_s
    cfg["branch"] = branch unless branch == "__none__"
    auth = ENV["CS_AUTH"].to_s
    cfg["git_auth"] = auth unless auth.empty?
    req = { "mode" => ENV["CS_MODE"], "config" => cfg, "data" => ENV["CS_DATA"], "capture" => true }
    prev = ENV["CS_PREV"].to_s
    req["previous"] = prev unless prev.empty? || prev == "nil"
    gitbin = ENV["CS_GITBIN"].to_s
    req["git_bin"] = gitbin unless gitbin.empty?
    timeout = ENV["CS_TIMEOUT"].to_s
    req["timeout"] = timeout.to_f unless timeout.empty?
    hold = ENV["CS_HOLD"].to_s
    req["hold"] = hold.to_f unless hold.empty?
    ready = ENV["CS_READY"].to_s
    req["ready"] = ready unless ready.empty?
    ret = ENV["CS_RETURN"].to_s
    req["return"] = ret unless ret.empty?
    STDOUT.write(JSON.generate(req))
  ' >"$CS_REQ" || fail 'cannot build the request'
}

cs_run() {
  local rc=0
  : >"$CS_OUT"
  /usr/bin/ruby "$CS_BASE/runner.rb" "$CS_SYNC" "$CS_SOURCE" "$CS_REQ" "$CS_OUT" >/dev/null 2>"$CS_ERR" || rc=$?
  if ((rc != 0)); then
    fail "the source runner exited $rc: $(<"$CS_ERR")"
  fi
}

cs_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); v=d[ARGV[1]]; print(v.nil? ? "" : v.to_s)' "$CS_OUT" "$1"
}

cs_value_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); v=d["value"]; v=v[ARGV[1]] if v.is_a?(Hash); print(v.nil? ? "" : v.to_s)' "$CS_OUT" "$1"
}

cs_error_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); v=(d["error"]||{})[ARGV[1]]; print(v.nil? ? "" : v.to_s)' "$CS_OUT" "$1"
}

cs_entry_data() {
  /usr/bin/ruby -rjson -rbase64 -e 'd=JSON.parse(File.read(ARGV[0])); v=d["value"]; es=(v.is_a?(Hash) && v["entries"]) || []; e=es.find{|x| x["path"]==ARGV[1]}; exit 2 unless e && e["data"]; STDOUT.write(Base64.decode64(e["data"]))' "$CS_OUT" "$1"
}

cs_get_file() {
  local out
  out=$(cs_entry_data "$1") || fail "no file $1 in the snapshot"
  printf '%s' "$out"
}

cs_entry_mode() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); v=d["value"]; es=(v.is_a?(Hash) && v["entries"]) || []; e=es.find{|x| x["path"]==ARGV[1]}; exit 2 unless e; print(e["mode"].to_s)' "$CS_OUT" "$1"
}

cs_has_entry() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); v=d["value"]; es=(v.is_a?(Hash) && v["entries"]) || []; exit(es.any?{|x| x["path"]==ARGV[1]} ? 0 : 1)' "$CS_OUT" "$1"
}

cs_error_safe() {
  local bad=$1 id text action
  id=$(cs_error_field id)
  text=$(cs_error_field text)
  action=$(cs_error_field action)
  case "$id$text$action" in
    *"$bad"*) fail 'the error leaks a private value' ;;
  esac
}

cs_check_env() {
  local log=$1 auth=$2 sock=$3
  /usr/bin/ruby -rshellwords -e '
    text = File.read(ARGV[0])
    auth = ARGV[1]
    sock = ARGV[2]
    ["tty=no", "GIT_TERMINAL_PROMPT=0", "GIT_ASKPASS=/usr/bin/false", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_ALLOW_PROTOCOL=https:ssh"].each do |needle|
      abort("missing #{needle}") unless text.include?(needle)
    end
    if sock.empty?
      abort("SSH_AUTH_SOCK passed without SSH") if text.include?("SSH_AUTH_SOCK")
    else
      abort("SSH_AUTH_SOCK not inherited") unless text.include?("SSH_AUTH_SOCK=#{sock}")
    end
    line = text.lines.find { |l| l.start_with?("GIT_SSH_COMMAND=") }
    abort("missing GIT_SSH_COMMAND") unless line
    parts = Shellwords.split(line.chomp.sub(/\AGIT_SSH_COMMAND=/, ""))
    abort("bad ssh options: #{parts.inspect}") unless parts.include?("-F") && parts.include?("/dev/null")
    [["BatchMode", "yes"], ["StrictHostKeyChecking", "yes"], ["ForwardAgent", "no"], ["IdentitiesOnly", "yes"]].each do |key, val|
      abort("missing #{key}=#{val}") unless parts.each_cons(2).include?(["-o", "#{key}=#{val}"])
    end
    idx = parts.index("-i")
    abort("bad identity") unless idx && parts[idx + 1] == auth
  ' "$log" "$auth" "$sock" || fail 'the git environment is not safe'
}

t_41_1() {
  cs_fixture
  mkdir -p "$CS_WORK/sub" || fail 'cannot make sub'
  printf '%s' 'hello' >"$CS_WORK/a.txt"
  printf '%s' 'space' >"$CS_WORK/sub/b file.txt"
  printf '%s' 'echo hi' >"$CS_WORK/run.sh"
  chmod 755 "$CS_WORK/run.sh" || fail 'cannot set the exec bit'
  cs_publish one
  cs_clone_source
  cs_request capture "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'a clean fetch has no error'
  assert_eq "$CS_TIP" "$(cs_value_field commit)" 'the snapshot commit is the branch tip'
  assert_eq 'hello' "$(cs_get_file a.txt)" 'regular file content is delivered'
  assert_eq 'space' "$(cs_get_file 'sub/b file.txt')" 'nested file with a space is delivered'
  assert_eq '500' "$(cs_entry_mode run.sh)" 'the executable bit is kept read-only'
  assert_eq '400' "$(cs_entry_mode a.txt)" 'a regular file is read-only'
  assert_eq 'true' "$(cs_field cleaned)" 'the snapshot folder is removed after the block'
  local dir=$(cs_field dir)
  [[ $dir == "$CS_DATA/fetched/snapshot-"* ]] || fail "snapshot dir is not private: [$dir]"
  [[ ! -e $dir ]] || fail 'the snapshot folder still exists'
}

t_41_2() {
  cs_fixture
  cs_work_file a.txt 'one'
  cs_publish one
  cs_clone_source
  local first=$CS_TIP
  cs_request capture "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq "$first" "$(cs_value_field commit)" 'the first snapshot is the first commit'
  cs_work_file b.txt 'two'
  cs_publish two
  local second=$CS_TIP
  cs_request capture "$CS_CLONE" main "$CS_DATA" "$first"
  cs_run
  assert_eq "$second" "$(cs_value_field commit)" 'a fast-forward is accepted'
  cs_git -C "$CS_WORK" push -q -f "$CS_REMOTE" "$first:refs/heads/main" || fail 'cannot roll back the remote'
  cs_request capture "$CS_CLONE" main "$CS_DATA" "$second"
  cs_run
  assert_eq '2' "$(cs_error_field code)" 'a rollback is refused'
  assert_eq 'source-rewritten' "$(cs_error_field id)" 'the rollback error is named'
  assert_eq "$second" "$(cs_git --git-dir="$CS_DATA/fetched/repo.git" rev-parse refs/heads/current)" 'the mirror keeps the previous commit after a rollback'
  cs_git -C "$CS_WORK" checkout -q --orphan rewritten || fail 'cannot make the rewritten branch'
  cs_git -C "$CS_WORK" rm -q -rf . || fail 'cannot clear the rewritten branch'
  cs_work_file c.txt 'rewritten'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add rewritten files'
  cs_git -C "$CS_WORK" commit -q -m rewritten || fail 'cannot commit rewritten files'
  cs_git -C "$CS_WORK" push -q -f "$CS_REMOTE" HEAD:refs/heads/main || fail 'cannot rewrite the remote'
  cs_request capture "$CS_CLONE" main "$CS_DATA" "$second"
  cs_run
  assert_eq '2' "$(cs_error_field code)" 'rewritten history is refused'
  assert_eq 'source-rewritten' "$(cs_error_field id)" 'the rewrite error is named'
  assert_eq "$second" "$(cs_git --git-dir="$CS_DATA/fetched/repo.git" rev-parse refs/heads/current)" 'the mirror keeps the previous commit after a rewrite'
  cs_request capture "$CS_CLONE" main "$CS_DATA" not-a-sha
  cs_run
  assert_eq '2' "$(cs_error_field code)" 'an invalid previous commit is refused'
  assert_eq 'source-previous' "$(cs_error_field id)" 'the previous commit error is named'
}

t_41_3() {
  cs_fixture
  cs_work_file a.txt 'one'
  cs_publish one
  cs_clone_source
  local first=$CS_TIP
  cs_request capture "$CS_CLONE" __none__ "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'an omitted branch is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the omitted branch is a settings error'
  assert_contains 'missing branch' "$(cs_error_field text)" 'the omitted branch names the missing branch'
  cs_request capture "$CS_CLONE" nope "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a missing branch is a settings error'
  assert_eq 'source-branch-missing' "$(cs_error_field id)" 'the missing branch error is named'
  local bad
  for bad in '../main' '-bad' 'bad..branch' 'bad branch'; do
    cs_request capture "$CS_CLONE" "$bad" "$CS_DATA" nil
    cs_run
    assert_eq '78' "$(cs_error_field code)" "branch [$bad] is refused"
    assert_eq 'source-settings' "$(cs_error_field id)" "branch [$bad] names settings"
  done
}

t_41_4() {
  cs_fixture
  cs_request capture '../x' main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a relative source is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the relative source error is named'
  cs_request capture 'http://user:SECRET_TOKEN@example.invalid/x.git' main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'an HTTP source is refused'
  cs_error_safe SECRET_TOKEN
  cs_error_safe example.invalid
  cs_request capture 'git://example.invalid/x.git' main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a git scheme is refused'
  local ext="$CS_BASE/ext-ran"
  cs_request capture "ext::sh -c touch $ext" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'an ext source is refused'
  [[ ! -e $ext ]] || fail 'the ext source ran a command'
  cs_request capture 'file://host/tmp/repo.git' main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a file URL with a host is refused'
  cs_request capture "$CS_BASE/not-here" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a missing local source is refused'
  cs_error_safe "$CS_BASE/not-here"
  cs_request capture 'ssh://git@example.invalid/repo.git' main "$CS_DATA" nil 'relative-key' "$CS_FAKE"
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a relative git_auth is refused'
  cs_request capture 'ssh://git@example.invalid/repo.git' main "$CS_DATA" nil "$CS_BASE/no-key" "$CS_FAKE"
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a missing git_auth is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the missing git_auth error is named'
  cs_error_safe "$CS_BASE/no-key"
  cs_error_safe 'example.invalid'
}

t_41_5() {
  cs_fixture
  local folder=$CS_BASE/plain
  mkdir -p "$folder/d" || fail 'cannot make the plain folder'
  printf '%s' 'one' >"$folder/x y.txt"
  printf '%s' '#!/bin/sh' >"$folder/d/e.sh"
  chmod 755 "$folder/d/e.sh" || fail 'cannot set the plain folder exec bit'
  cs_request capture "$folder" __none__ "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'a plain folder is accepted'
  local c1=$(cs_value_field commit)
  [[ $c1 == local-* && ${#c1} == 70 ]] || fail "plain folder commit is wrong: [$c1]"
  assert_eq 'one' "$(cs_get_file 'x y.txt')" 'plain folder file content is delivered'
  assert_eq '500' "$(cs_entry_mode d/e.sh)" 'plain folder executable bit is kept'
  assert_eq 'true' "$(cs_field cleaned)" 'the folder snapshot is cleaned'
  cs_request capture "$folder" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a plain local folder with a branch is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the plain folder branch error is named'
  cs_request capture "$folder" __none__ "$CS_DATA" nil
  cs_run
  assert_eq "$c1" "$(cs_value_field commit)" 'an unchanged plain folder has the same commit'
  printf '%s' 'two' >"$folder/x y.txt"
  cs_request capture "$folder" __none__ "$CS_DATA" nil
  cs_run
  local c2=$(cs_value_field commit)
  [[ $c2 != "$c1" ]] || fail 'a changed plain folder keeps the old commit'
  ln -s /etc/passwd "$folder/link" || fail 'cannot make the link'
  cs_request capture "$folder" __none__ "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'a link in a plain folder is unsafe'
  assert_eq 'source-unsafe' "$(cs_error_field id)" 'the plain folder link error is named'
  rm -f "$folder/link" || fail 'cannot remove the link'
  mkfifo "$folder/pipe" || fail 'cannot make the fifo'
  cs_request capture "$folder" __none__ "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'a fifo in a plain folder is unsafe'
  rm -f "$folder/pipe" || fail 'cannot remove the fifo'
  local noremote=$CS_BASE/no-remote
  cs_git init --quiet --template= "$noremote" || fail 'cannot make a repo without a remote'
  cs_request capture "$noremote" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a local Git repo without a remote is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the no-remote error is named'
}

t_41_6() {
  cs_fixture
  cs_work_file a.txt 'one'
  cs_publish one
  cs_clone_source
  cs_work_file b.txt 'two'
  cs_publish two
  local second=$CS_TIP
  printf '%s' 'dirty' >"$CS_CLONE/dirty.txt"
  local hook=$CS_BASE/hook-ran
  printf '%s\n' '#!/bin/sh' "touch '$hook'" >"$CS_CLONE/.git/hooks/post-fetch"
  chmod +x "$CS_CLONE/.git/hooks/post-fetch" || fail 'cannot make the hook executable'
  cs_request capture "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq "$second" "$(cs_value_field commit)" 'a local repo path fetches its remote branch'
  [[ ! -e $hook ]] || fail 'the local checkout hook ran'
  if cs_has_entry dirty.txt; then fail 'uncommitted checkout files are delivered'; fi
  cs_request capture "file://$CS_REMOTE" main "$CS_DATA" nil
  cs_run
  assert_eq "$second" "$(cs_value_field commit)" 'an explicit file URL fetches the bare remote'
  cs_request capture "file://$CS_REMOTE" nope "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a missing file URL branch is a settings error'
  assert_eq 'source-branch-missing' "$(cs_error_field id)" 'the file URL branch error is named'
  cs_git -C "$CS_WORK" checkout -q -b next || fail 'cannot make next'
  cs_work_file next.txt 'next'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add next files'
  cs_git -C "$CS_WORK" commit -q -m next || fail 'cannot commit next'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" next || fail 'cannot push next'
  local next_tip=$(cs_git --git-dir="$CS_REMOTE" rev-parse next) || fail 'cannot read next'
  cs_request capture "$CS_CLONE" next "$CS_DATA" nil
  cs_run
  assert_eq "$next_tip" "$(cs_value_field commit)" 'a named branch fetches refs/heads/next'
}

t_41_7() {
  cs_fixture
  cs_work_file a.txt 'one'
  cs_publish one
  local base_commit=$CS_TIP
  cs_clone_source
  cs_git -C "$CS_WORK" checkout -q -b linked || fail 'cannot make the linked branch'
  ln -s a.txt "$CS_WORK/link.txt" || fail 'cannot make the repo link'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add the repo link'
  cs_git -C "$CS_WORK" commit -q -m linked || fail 'cannot commit the repo link'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" linked || fail 'cannot push the repo link'
  cs_request capture "file://$CS_REMOTE" linked "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'a link in the tree is unsafe'
  assert_eq 'source-unsafe' "$(cs_error_field id)" 'the tree link error is named'
  cs_git -C "$CS_WORK" checkout -q main || fail 'cannot return to main'
  cs_git -C "$CS_WORK" checkout -q -b submodule || fail 'cannot make the submodule branch'
  cs_git -C "$CS_WORK" update-index --add --cacheinfo "160000,$base_commit,mod" || fail 'cannot add a gitlink'
  local tree=$(cs_git -C "$CS_WORK" write-tree) || fail 'cannot write the submodule tree'
  local commit=$(cs_git -C "$CS_WORK" commit-tree "$tree" -m submodule) || fail 'cannot make the submodule commit'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" "$commit:refs/heads/submodule" || fail 'cannot push the submodule branch'
  cs_request capture "file://$CS_REMOTE" submodule "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'a submodule is unsafe'
  assert_eq 'source-unsafe' "$(cs_error_field id)" 'the submodule error is named'
  local leftovers
  leftovers=$(ls "$CS_DATA/fetched" | grep -v -x repo.git) || true
  [[ -z $leftovers ]] || fail "snapshots were left behind: [$leftovers]"
}

t_41_8() {
  cs_fixture
  local fake=$CS_BASE/sleep-git
  local pid1=$CS_BASE/pid1
  local pid2=$CS_BASE/pid2
  printf '%s\n' '#!/bin/sh' "echo \$\$ > '$pid1'" 'sleep 30 &' "echo \$! > '$pid2'" 'wait' >"$fake"
  chmod +x "$fake" || fail 'cannot make the slow fake git'
  local started=$SECONDS
  cs_request capture 'https://example.invalid/repo.git' main "$CS_DATA" nil '' "$fake" 1
  cs_run
  local elapsed=$((SECONDS - started))
  assert_eq '124' "$(cs_error_field code)" 'a slow fetch times out'
  assert_eq 'source-timeout' "$(cs_error_field id)" 'the timeout error is named'
  ((elapsed < 5)) || fail "the timeout took ${elapsed}s"
  cs_error_safe 'example.invalid'
  cs_error_safe "$CS_BASE"
  local p1=$(<"$pid1")
  local p2=$(<"$pid2")
  local p
  for p in "$p1" "$p2"; do
    if kill -0 "$p" 2>/dev/null; then fail 'the timed-out git process still runs'; fi
  done
}

t_41_9() {
  cs_fixture
  local fake=$CS_BASE/env-git
  local log=$CS_BASE/git.log
  printf '%s\n' '#!/bin/sh' '{' "  printf 'tty=%s\\n' \"\$([ -t 0 ] && echo yes || echo no)\"" "  printf 'arg=%s\\n' \"\$@\"" '  env | LC_ALL=C sort' "} > '$log'" 'exit 3' >"$fake"
  chmod +x "$fake" || fail 'cannot make the env fake git'
  local auth="$CS_BASE/id key"
  printf '%s' 'key' >"$auth"
  chmod 600 "$auth" || fail 'cannot set the key mode'
  SSH_AUTH_SOCK=$CS_BASE/agent.sock
  export SSH_AUTH_SOCK
  cs_request capture 'ssh://git@example.invalid/repo.git' main "$CS_DATA" nil "$auth" "$fake"
  cs_run
  assert_eq '1' "$(cs_error_field code)" 'a failing git reports a failed source'
  assert_eq 'source-failed' "$(cs_error_field id)" 'the failed source error is named'
  cs_error_safe "$CS_BASE"
  cs_error_safe example.invalid
  cs_check_env "$log" "$auth" "$CS_BASE/agent.sock"
  cs_request capture 'https://example.invalid/x.git' main "$CS_DATA" nil "$auth" "$fake" 1
  cs_run
  unset SSH_AUTH_SOCK
  cs_error_safe example.invalid
  cs_check_env "$log" "$auth" ''
}

t_41_10() {
  cs_fixture
  cs_work_file a.txt 'one'
  cs_publish one
  cs_clone_source
  cs_request raise "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq 'RuntimeError' "$(cs_field raised)" 'a block error passes through'
  assert_eq 'block-boom' "$(cs_field raised_message)" 'the block error text is kept'
  assert_eq 'true' "$(cs_field cleaned)" 'the snapshot is removed after a block error'
  local dir=$(cs_field dir)
  [[ ! -e $dir ]] || fail 'the snapshot folder remains after a block error'
  CS_RETURN='done-value'
  cs_request capture "$CS_CLONE" main "$CS_DATA" nil
  unset CS_RETURN
  cs_run
  assert_eq 'done-value' "$(cs_field value)" 'the block result is returned'
  assert_eq 'true' "$(cs_field cleaned)" 'the snapshot is removed after a normal block'
  local leftovers
  leftovers=$(ls "$CS_DATA/fetched" | grep -v -x repo.git) || true
  [[ -z $leftovers ]] || fail "private leftovers remain: [$leftovers]"
}

t_41_11() {
  cs_fixture
  cs_work_file a.txt 'one'
  cs_publish one
  local first=$CS_TIP
  cs_clone_source
  local other=$CS_BASE/other
  cs_git clone -q "$CS_REMOTE" "$other" || fail 'cannot clone the other checkout'
  cs_request capture "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq 'false' "$(cs_field unpushed)" 'a checkout at the remote tip is not unpushed'
  cs_work_file local.txt 'local'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add local files'
  cs_git -C "$CS_WORK" commit -q -m local || fail 'cannot commit local files'
  cs_request capture "$CS_WORK" main "$CS_DATA" nil
  cs_run
  assert_eq 'true' "$(cs_field unpushed)" 'local commits before the remote are unpushed'
  assert_eq "$first" "$(cs_value_field commit)" 'the snapshot still uses the remote tip'
  local second
  cs_git -C "$other" fetch -q origin main || fail 'cannot fetch into other'
  cs_git -C "$other" checkout -q -B main origin/main || fail 'cannot reset other'
  printf '%s' 'two' >"$other/b.txt"
  cs_git -C "$other" add -A || fail 'cannot add other files'
  cs_git -C "$other" commit -q -m two || fail 'cannot commit other files'
  cs_git -C "$other" push -q "$CS_REMOTE" main || fail 'cannot push other main'
  second=$(cs_git --git-dir="$CS_REMOTE" rev-parse main) || fail 'cannot read second'
  local behind=$CS_BASE/behind
  cs_git clone -q "$CS_REMOTE" "$behind" || fail 'cannot clone behind'
  cs_git -C "$behind" reset -q --hard "$first" || fail 'cannot reset behind'
  printf '%s' 'dirty' >"$behind/dirty.txt"
  cs_request capture "$behind" main "$CS_DATA" nil
  cs_run
  assert_eq 'false' "$(cs_field unpushed)" 'a checkout behind the remote with dirty files is not unpushed'
  assert_eq "$second" "$(cs_value_field commit)" 'the behind checkout receives the remote tip'
  cs_work_file diverge.txt 'diverge'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add local commits'
  cs_git -C "$CS_WORK" commit -q -m diverge || fail 'cannot commit local commits'
  cs_request capture "$CS_WORK" main "$CS_DATA" nil
  cs_run
  assert_eq 'true' "$(cs_field unpushed)" 'diverged local commits are unpushed'
  cs_git -C "$other" checkout -q -b onlyremote origin/main || fail 'cannot make onlyremote'
  printf '%s' 'only' >"$other/only.txt"
  cs_git -C "$other" add -A || fail 'cannot add onlyremote files'
  cs_git -C "$other" commit -q -m only || fail 'cannot commit onlyremote'
  cs_git -C "$other" push -q "$CS_REMOTE" onlyremote || fail 'cannot push onlyremote'
  cs_request capture "$CS_WORK" onlyremote "$CS_DATA" nil
  cs_run
  assert_eq 'false' "$(cs_field unpushed)" 'a missing local branch does not fall back to main'
  cs_request capture "file://$CS_REMOTE" main "$CS_DATA" nil
  cs_run
  assert_eq 'false' "$(cs_field unpushed)" 'a URL source has no unpushed checkout'
}

t_41_12() {
  cs_fixture
  CS_DATA=$CS_DATA /usr/bin/ruby -rjson -e '
    good = [
      "/definitely/not/here/secret-location",
      "file:///definitely/not/here/secret.git",
      "https://github.com/owner/repo.git",
      "HTTPS://GitHub.com/owner/repo.git",
      "ssh://git@github.com:22/owner/repo.git",
      "git@github.com:owner/repo.git"
    ]
    bad = [
      "banana",
      "../repo",
      "http://user:SECRET@example.invalid/repo.git",
      "https://user:SECRET@example.invalid/repo.git",
      "https://user@example.invalid/repo.git",
      "https://",
      "https:///repo.git",
      "https://host:bad/repo",
      "https://host:99999/repo",
      "https://example.invalid/repo with space",
      "ssh://",
      "ssh://user:pass@example.invalid/repo.git",
      "file://host/tmp/repo.git",
      "file:///",
      "file:////tmp/repo.git",
      "git://example.invalid/repo.git",
      "ext::sh -c touch /tmp/nope",
      ""
    ]
    STDOUT.write(JSON.generate({ "mode" => "validate_batch", "good" => good, "bad" => bad, "data" => ENV["CS_DATA"] }))
  ' >"$CS_REQ" || fail 'cannot build the validation request'
  cs_run
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    abort("runner error") if d["error"] || d["raised"] || d["raised_message"]
    v = d["value"]
    abort("wrong shape") unless v.is_a?(Hash) && v["good"].is_a?(Array) && v["bad"].is_a?(Array)
    abort("wrong good count") unless v["good"].length == 6
    v["good"].each do |row|
      abort("valid source refused: #{row.inspect}") unless row["ok"] == true && row["value"] == row["source"]
    end
    abort("wrong bad count") unless v["bad"].length == 18
    v["bad"].each do |row|
      abort("invalid source accepted: #{row["source"].inspect}") unless row["ok"] == false
      abort("bad code: #{row.inspect}") unless row["code"] == 78 && row["id"] == "source-settings"
      text = row["text"].to_s + row["action"].to_s
      ["SECRET", "example.invalid", "banana", "/repo", "/tmp"].each do |bad|
        abort("leaked #{bad}") if text.include?(bad)
      end
    end
  ' "$CS_OUT" || fail 'source syntax validation is wrong'
}

t_41_13() {
  cs_fixture
  local blob inner outer commit
  blob=$(printf '%s' 'bad' | cs_git -C "$CS_WORK" hash-object -w --stdin) || fail 'cannot write the first blob'
  inner=$(printf '100644 blob %s\tconfig\n' "$blob" | cs_git -C "$CS_WORK" mktree) || fail 'cannot make the .GIT inner tree'
  outer=$(printf '040000 tree %s\t.GIT\n' "$inner" | cs_git -C "$CS_WORK" mktree) || fail 'cannot make the .GIT tree'
  commit=$(cs_git -C "$CS_WORK" commit-tree "$outer" -m casegit) || fail 'cannot make the .GIT commit'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" "$commit:refs/heads/casegit" || fail 'cannot push .GIT'
  cs_request capture "file://$CS_REMOTE" casegit "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'an uppercase .GIT segment is unsafe'
  assert_eq 'source-unsafe' "$(cs_error_field id)" 'the uppercase .GIT error is named'
  blob=$(printf '%s' 'bad' | cs_git -C "$CS_WORK" hash-object -w --stdin) || fail 'cannot write the second blob'
  inner=$(printf '100644 blob %s\tfile\n' "$blob" | cs_git -C "$CS_WORK" mktree) || fail 'cannot make the .UG- inner tree'
  outer=$(printf '040000 tree %s\t.UG-cache\n' "$inner" | cs_git -C "$CS_WORK" mktree) || fail 'cannot make the .UG- tree'
  commit=$(cs_git -C "$CS_WORK" commit-tree "$outer" -m caseug) || fail 'cannot make the .UG- commit'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" "$commit:refs/heads/caseug" || fail 'cannot push .UG-'
  cs_request capture "file://$CS_REMOTE" caseug "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'an uppercase .UG- segment is unsafe'
  assert_eq 'source-unsafe' "$(cs_error_field id)" 'the uppercase .UG- error is named'
}
