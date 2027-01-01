cs_git() {
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null /usr/bin/git -c user.name=test -c user.email=test@example.invalid "$@"
}

cs_account_name() {
  local owner
  owner=$(id -un) || return 1
  if [[ $owner == underground ]]; then printf 'underground-test'; else printf 'underground'; fi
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
  elsif mode == 'binding' || mode == 'status' || mode == 'preview' || mode == 'approve'
    case mode
    when 'binding'
      source = UG::Source.new(request['config'], request['data'])
      result['value'] = source.binding
    when 'status'
      source = UG::Source.new(request['config'], '')
      binding = source.binding
      stored = request['data'].nil? ? nil : UG::Source.read_binding(request['data'])
      result['value'] = UG::Source.binding_state(binding, stored).merge('binding' => binding)
    when 'preview'
      result['value'] = UG::Source.preview(request['config'], data: request['data'])
    when 'approve'
      raw = File.read(request['preview_file'])
      doc = JSON.parse(raw)
      if doc.is_a?(Hash) && doc.key?('value') && doc['value'].is_a?(Hash)
        raw = JSON.generate(doc['value'])
      end
      result['value'] = UG::Source.approve_binding(request['data'], raw, request['plan'])
      result['binding'] = UG::Source.read_binding(request['data'])
    end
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
  CS_ACCOUNT=$(cs_account_name) || fail 'cannot read the current user'
  CS_INSTALL=$CS_BASE/installation
  CS_PREVIEW=$CS_BASE/preview.json
  CS_REMOTE=$CS_BASE/remote.git
  CS_WORK=$CS_BASE/work
  CS_CLONE=$CS_BASE/clone
  CS_DATA=$CS_BASE/data
  CS_REQ=$CS_BASE/request.json
  CS_OUT=$CS_BASE/out.json
  CS_ERR=$CS_BASE/err
  CS_SYNC=$UG_REPO_ROOT/core/lib/sync.rb
  CS_SOURCE=$UG_REPO_ROOT/core/lib/source.rb
  CS_PUBKEY=$CS_BASE/example.pub
  mkdir -p "$CS_DATA" || fail 'cannot make the data folder'
  chmod 700 "$CS_DATA" || fail 'cannot set the data folder mode'
  printf '%s\n' 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKey example@invalid' >"$CS_PUBKEY" || fail 'cannot write the example public key'
  chmod 644 "$CS_PUBKEY" || fail 'cannot set the example public key mode'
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
  local preview_file=${9:-${CS_PREVIEW_FILE:-}} plan=${10:-${CS_PLAN:-}}
  local account=${CS_ACCOUNT:-underground} folder=${CS_FOLDER:-$CS_INSTALL}
  CS_MODE=$mode CS_SOURCE=$source CS_BRANCH=$branch CS_DATA=$data CS_PREV=$previous \
  CS_AUTH=$auth CS_GITBIN=$gitbin CS_TIMEOUT=$timeout \
  CS_HOLD=${CS_HOLD:-} CS_READY=${CS_READY:-} CS_RETURN=${CS_RETURN:-} \
  CS_ACCOUNT=$account CS_OWNER=$(id -un) CS_FOLDER=$folder \
  CS_PREVIEW_FILE=$preview_file CS_PLAN=$plan \
  /usr/bin/ruby -rjson -retc -e '
    cfg = { "source" => ENV["CS_SOURCE"] }
    branch = ENV["CS_BRANCH"].to_s
    cfg["branch"] = branch unless branch == "__none__"
    auth = ENV["CS_AUTH"].to_s
    cfg["git_auth"] = auth unless auth.empty?
    folder = ENV["CS_FOLDER"].to_s
    folder = File.join(File.dirname(ENV["CS_DATA"].to_s), "installation") if folder.empty?
    owner = ENV["CS_OWNER"].to_s
    owner = Etc.getpwuid(Process.uid).name if owner.empty?
    cfg["account"] = {
      "name" => ENV["CS_ACCOUNT"].to_s,
      "owner" => owner,
      "folder" => folder,
      "login_keys" => ["/tmp/example.pub"]
    }
    req = { "mode" => ENV["CS_MODE"], "config" => cfg, "data" => ENV["CS_DATA"], "capture" => true }
    preview_file = ENV["CS_PREVIEW_FILE"].to_s
    req["preview_file"] = preview_file unless preview_file.empty?
    plan = ENV["CS_PLAN"].to_s
    req["plan"] = plan unless plan.empty?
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

cs_json_at() {
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    v = ARGV[1].split(".").inject(d) { |x, k| x.is_a?(Hash) ? x[k] : nil }
    if v.is_a?(Hash) || v.is_a?(Array)
      STDOUT.write(JSON.generate(v))
    elsif !v.nil?
      STDOUT.write(v.to_s)
    end
  ' "$1" "$2"
}

cs_get() {
  cs_json_at "$CS_OUT" "$1"
}

cs_file_get() {
  cs_json_at "$1" "$2"
}

cs_preview_field() {
  cs_get "value.$1"
}

cs_preview_binding_field() {
  cs_get "value.source_binding.$1"
}

cs_status_field() {
  cs_get "value.$1"
}

cs_status_binding_field() {
  cs_get "value.binding.$1"
}

cs_binding_field() {
  cs_get "value.$1"
}

cs_json_has() {
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    v = ARGV[1].split(".").inject(d) { |x, k| x.is_a?(Hash) ? x[k] : nil }
    exit(v.is_a?(Array) && v.include?(ARGV[2]) ? 0 : 1)
  ' "$1" "$2" "$3"
}

cs_out_has() {
  cs_json_has "$CS_OUT" "$1" "$2"
}

cs_installation_id() {
  /usr/bin/ruby -rdigest -e 'STDOUT.write(Digest::SHA256.hexdigest("#{ARGV[0]}:#{ARGV[1]}@#{ARGV[2]}"))' "$1" "$2" "$3"
}

cs_local_source_id() {
  /usr/bin/ruby -rjson -rdigest -e '
    mode, source, remote, branch = ARGV
    remote = nil if remote == "__nil__"
    branch = nil if branch == "__nil__"
    STDOUT.write(Digest::SHA256.hexdigest(JSON.generate([mode, source, remote, branch])))
  ' "$1" "$2" "$3" "$4"
}

cs_url_source_id() {
  /usr/bin/ruby -rjson -rdigest -e 'STDOUT.write(Digest::SHA256.hexdigest(JSON.generate([ARGV[0], ARGV[1]])))' "$1" "$2"
}

cs_binding_plan_id() {
  /usr/bin/ruby -rjson -rdigest -e '
    format, installation, mode, source, remote, branch, source_id = ARGV
    remote = nil if remote == "__nil__"
    branch = nil if branch == "__nil__"
    doc = { "format" => format.to_i, "installation" => installation, "mode" => mode, "source" => source, "remote" => remote, "branch" => branch, "source_id" => source_id }
    STDOUT.write(Digest::SHA256.hexdigest(JSON.generate(doc)))
  ' "$1" "$2" "$3" "$4" "$5" "$6" "$7"
}

cs_assert_binding_file() {
  local file=$1
  /usr/bin/ruby -rjson -e '
    path = ARGV[0]
    st = File.lstat(path)
    abort("not a plain owner file") unless st.file? && !st.symlink? && st.uid == Process.uid
    abort("not mode 600") unless (st.mode & 0o777) == 0o600
    doc = JSON.parse(File.read(path))
    keys = %w[format installation mode source remote branch source_id plan_id approved_at]
    abort("wrong keys: #{doc.keys.inspect}") unless doc.keys == keys
    abort("wrong format") unless doc["format"] == 1
    abort("wrong installation") unless doc["installation"].is_a?(String) && doc["installation"].match?(/\A[0-9a-f]{64}\z/)
    abort("wrong mode") unless %w[local-git folder].include?(doc["mode"])
    abort("wrong source") unless doc["source"].is_a?(String) && doc["source"].start_with?("/")
    if doc["mode"] == "folder"
      abort("wrong remote") unless doc["remote"].nil?
      abort("wrong branch") unless doc["branch"].nil?
    else
      abort("wrong remote") unless doc["remote"].is_a?(String) && !doc["remote"].empty?
      abort("wrong branch") unless doc["branch"].is_a?(String) && !doc["branch"].empty?
    end
    abort("wrong source_id") unless doc["source_id"].is_a?(String) && doc["source_id"].match?(/\A[0-9a-f]{64}\z/)
    abort("wrong plan_id") unless doc["plan_id"].is_a?(String) && doc["plan_id"].match?(/\A[0-9a-f]{64}\z/)
    abort("wrong approved_at") unless doc["approved_at"].is_a?(String) && !doc["approved_at"].empty? && doc["approved_at"].match?(/\A[^\x00-\x1f\x7f]+\z/)
  ' "$file" || fail "source-binding.json is not a safe stored binding: $file"
}

cs_write_host() {
  local path=$1 source=$2 branch=$3 folder=${4:-$CS_INSTALL} auth=${5:-}
  local owner
  owner=$(id -un) || fail 'cannot read the current user'
  {
    printf 'account:\n  name: %s\n  owner: %s\n  folder: %s\n  login_keys:\n    - %s\nsource: %s\n' \
      "$CS_ACCOUNT" "$owner" "$folder" "${CS_PUBKEY:-/tmp/example.pub}" "$source"
    if [[ $branch != __none__ ]]; then printf 'branch: %s\n' "$branch"; fi
    if [[ -n $auth ]]; then printf 'git_auth: %s\n' "$auth"; fi
  } >"$path" || fail "cannot write the host config: $path"
}

cs_prod_install() {
  local phys
  phys=$(cd "$CS_BASE" && pwd -P) || fail 'cannot resolve the production fixture base'
  CS_PROD=$phys/prod
  CS_PROD_OWNER=$CS_PROD/owner
  CS_PROD_STATUS=$phys/published
  CS_PROD_CONFIG=$phys/host.yml
  CS_PROD_ERR=$phys/prod.err
  CS_PROD_JSON=$phys/prod-output.json
  CS_PROD_BIN=$CS_PROD/bin/ug-sync
  CS_PROD_RC=0
  CS_PROD_OUT=
  CS_PROD_SETUP_RC=0
  CS_PROD_SETUP_OUT=
  CS_PROD_SETUP_ERR=$phys/setup.err
  mkdir -p "$CS_PROD/config" "$CS_PROD_STATUS" || fail 'cannot make the production fixture folders'
  chmod 755 "$CS_PROD" "$CS_PROD/config" "$CS_PROD_STATUS" || fail 'cannot set production fixture folder modes'
  mkdir "$CS_PROD_OWNER" || fail 'cannot make the production owner data folder'
  chmod 700 "$CS_PROD_OWNER" || fail 'cannot set the production owner data mode'
  cp -R "$UG_REPO_ROOT/core/bin" "$UG_REPO_ROOT/core/lib" "$CS_PROD/" || fail 'cannot stage production code'
  cat >>"$CS_PROD/lib/links.rb" <<'RUBY' || fail 'cannot install the production links observer'
require 'fileutils'
module UG
  class Links
    def initialize(config)
      @home = File.join(config['account']['folder'], 'agent-home')
    end
    def apply(old_links, fresh_links, check: false, store: nil)
      old_map = old_links || {}
      new_map = fresh_links || {}
      return [] if check
      changed = []
      (old_map.keys - new_map.keys).sort.each do |rel|
        path = File.join(@home, rel)
        if File.symlink?(path)
          File.unlink(path)
          changed << rel
        elsif File.exist?(path)
          raise 'unexpected file at a link target'
        end
      end
      new_map.each do |rel, source|
        path = File.join(@home, rel)
        if File.symlink?(path)
          next if File.readlink(path) == source
          File.unlink(path)
        elsif File.exist?(path)
          raise 'unexpected file at a link target'
        end
        FileUtils.mkdir_p(File.dirname(path))
        File.symlink(source, path)
        changed << rel
      end
      changed.sort.uniq
    end
  end
end
RUBY
  CS_PUBLISHED="$CS_PROD_STATUS" /usr/bin/ruby -i -pe 'gsub("/Users/Shared/underground-status", ENV.fetch("CS_PUBLISHED")); gsub("safe_dir(account[\x27folder\x27], 0,", "safe_dir(account[\x27folder\x27], Process.uid,")' "$CS_PROD_BIN" || fail 'cannot isolate production sync'
}

cs_prod_config() {
  local source=$1 branch=${2:-__none__} auth=${3:-}
  cs_write_host "$CS_PROD_CONFIG" "$source" "$branch" "$CS_PROD" "$auth"
}

cs_prod_run() {
  CS_PROD_RC=0
  CS_PROD_OUT=$("$CS_PROD_BIN" --config "$CS_PROD_CONFIG" "$@" 2>"$CS_PROD_ERR") || CS_PROD_RC=$?
}

cs_prod_setup() {
  CS_PROD_SETUP_RC=0
  CS_PROD_SETUP_OUT=$("$UG_REPO_ROOT/core/bin/ug-setup" --config "$CS_PROD_CONFIG" "$@" 2>"$CS_PROD_SETUP_ERR") || CS_PROD_SETUP_RC=$?
}

cs_save_prod_out() {
  printf '%s' "$CS_PROD_OUT" >"$CS_PROD_JSON" || fail 'cannot save the production output'
}

cs_prod_request() {
  local mode=$1 source=$2 branch=$3 preview_file=${4:-} plan=${5:-}
  CS_FOLDER=$CS_PROD cs_request "$mode" "$source" "$branch" "$CS_PROD_OWNER" nil '' '' '' "$preview_file" "$plan"
  cs_run
}

cs_validate() {
  CS_VALIDATE_RC=0
  CS_VALIDATE_OUT=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$1" 2>"$CS_BASE/validate.err") || CS_VALIDATE_RC=$?
  CS_VALIDATE_ERR=$(<"$CS_BASE/validate.err")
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
  local unreadable=$CS_BASE/unreadable-key
  : >"$unreadable" || fail 'cannot create the credential fixture'
  chmod 000 "$unreadable" || fail 'cannot close the credential fixture'
  cs_request capture 'ssh://git@example.invalid/repo.git' main "$CS_DATA" nil "$unreadable" "$CS_FAKE"
  cs_run
  assert_eq 78 "$(cs_error_field code)" 'an existing unreadable git_auth is refused'
  assert_eq source-settings "$(cs_error_field id)" 'the unreadable credential is a settings error'
  cs_error_safe "$unreadable"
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
  assert_eq local-b44994dc7ceb6863a330e0f78560eb084d8e9866192fa36570083349355c838e "$c1" \
    'the same folder retains its pre-upgrade ID, including raw bytes and executable bits'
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

t_41_14() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: item.txt' '  - from: notes.md' >"$CS_WORK/places.yml"
  printf '%s' 'good' >"$CS_WORK/item.txt"
  printf '%s' 'notes' >"$CS_WORK/notes.md"
  cs_publish one
  cs_clone_source
  printf '%s' 'LOCAL_ONLY_SECRET_VALUE' >"$CS_CLONE/untracked-secret.txt"
  local before
  before=$(tree_digest "$CS_DATA") || fail 'cannot digest the owner data'
  cs_request preview "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'first local Git preview is allowed'
  assert_eq "$CS_TIP" "$(cs_preview_field commit)" 'the preview commit is the remote tip'
  assert_eq '1' "$(cs_preview_binding_field format)" 'the preview binding has format 1'
  assert_eq 'approval-required' "$(cs_preview_binding_field status)" 'the first local Git source needs approval'
  assert_eq 'local-git' "$(cs_preview_binding_field mode)" 'the preview mode is local-git'
  assert_eq "$CS_CLONE" "$(cs_preview_binding_field source)" 'the preview names the normalized source path'
  assert_eq "$CS_REMOTE" "$(cs_preview_binding_field remote)" 'the preview binds the resolved remote'
  assert_eq 'main' "$(cs_preview_binding_field branch)" 'the preview keeps the explicit branch'
  assert_eq 'true' "$(cs_preview_binding_field requires_approval)" 'the preview requires approval'
  assert_eq '[]' "$(cs_preview_binding_field changes)" 'the first approval has no diff'
  assert_eq "$CS_TIP" "$(cs_preview_binding_field commit)" 'the binding preview names the commit'
  assert_eq '["item.txt","notes.md"]' "$(cs_preview_field placed)" 'the preview lists placed entries'
  assert_eq '[]' "$(cs_preview_field held)" 'the preview holds nothing'
  local plan source_id installation expected_install expected_source expected_plan
  plan=$(cs_preview_binding_field plan_id)
  [[ $plan =~ ^[0-9a-f]{64}$ ]] || fail "the preview plan id is not 64 hex: [$plan]"
  source_id=$(cs_preview_binding_field source_id)
  [[ $source_id =~ ^[0-9a-f]{64}$ ]] || fail "the preview source id is not 64 hex: [$source_id]"
  installation=$(cs_preview_binding_field installation)
  expected_install=$(cs_installation_id "$(id -un)" "$CS_ACCOUNT" "$CS_INSTALL")
  assert_eq "$expected_install" "$installation" 'the installation id binds owner, account and folder'
  expected_source=$(cs_local_source_id local-git "$CS_CLONE" "$CS_REMOTE" main)
  assert_eq "$expected_source" "$source_id" 'the local source id binds mode, path, remote and branch'
  expected_plan=$(cs_binding_plan_id 1 "$installation" local-git "$CS_CLONE" "$CS_REMOTE" main "$source_id")
  assert_eq "$expected_plan" "$plan" 'the plan id binds the planned binding'
  assert_eq "$before" "$(tree_digest "$CS_DATA")" 'a preview leaves the owner data unchanged'
  [[ ! -e "$CS_DATA/fetched" ]] || fail 'a preview left a fetched folder'
  [[ ! -e "$CS_DATA/source-binding.json" ]] || fail 'a preview wrote a source binding'
  [[ ! -e "$CS_INSTALL/config/current" && ! -L "$CS_INSTALL/config/current" ]] || fail 'a preview changed the config store'
  if [[ $(<"$CS_OUT") == *LOCAL_ONLY_SECRET_VALUE* ]]; then fail 'the preview leaked an untracked local file'; fi
  cp "$CS_OUT" "$CS_PREVIEW" || fail 'cannot save the preview'
  local wrong=0000000000000000000000000000000000000000000000000000000000000000
  [[ $plan != "$wrong" ]] || fail 'the plan id is all zeros'
  cs_request approve "$CS_CLONE" main "$CS_DATA" nil '' '' '' "$CS_PREVIEW" "$wrong"
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a wrong plan id is refused'
  assert_eq 'source-binding' "$(cs_error_field id)" 'the wrong plan error is a source binding error'
  assert_contains 'run ug-sync --check, then approve the source binding with ug-setup --approve-source <plan-id>' "$(cs_error_field action)" 'the refusal gives the preview and approval step'
  [[ ! -e "$CS_DATA/source-binding.json" ]] || fail 'a wrong plan wrote a source binding'
  cs_request approve "$CS_CLONE" main "$CS_DATA" nil '' '' '' "$CS_PREVIEW" "$plan"
  cs_run
  assert_eq '' "$(cs_error_field code)" 'the previewed plan approves the binding'
  cs_assert_binding_file "$CS_DATA/source-binding.json"
  assert_eq "$plan" "$(cs_file_get "$CS_DATA/source-binding.json" plan_id)" 'the stored binding records the approved plan'
  cs_request binding "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq 'local-git' "$(cs_binding_field mode)" 'the computed binding mode is local-git'
  assert_eq "$CS_CLONE" "$(cs_binding_field source)" 'the computed binding keeps the normalized source path'
  assert_eq "$CS_REMOTE" "$(cs_binding_field remote)" 'the computed binding keeps the resolved remote'
  assert_eq 'main' "$(cs_binding_field branch)" 'the computed binding keeps the branch'
  assert_eq "$source_id" "$(cs_binding_field source_id)" 'the computed binding keeps the source id'
  cs_request status "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'binding status works'
  assert_eq 'bound' "$(cs_status_field status)" 'the approved source is bound'
  assert_eq '[]' "$(cs_status_field changes)" 'a bound source has no changes'
  assert_eq 'false' "$(cs_status_field requires_approval)" 'a bound source needs no new approval'
  assert_eq "$plan" "$(cs_status_field plan_id)" 'a bound status keeps the plan id'
  chmod 644 "$CS_DATA/source-binding.json" || fail 'cannot loosen the binding mode'
  cs_request status "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'a binding file with an open mode is refused'
  assert_eq 'source-binding-unsafe' "$(cs_error_field id)" 'the open binding file error is named'
  chmod 600 "$CS_DATA/source-binding.json" || fail 'cannot restore the binding mode'
  printf '%s' 'not-json' >"$CS_DATA/source-binding.json"
  cs_request status "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '77' "$(cs_error_field code)" 'a binding file with invalid content is refused'
  assert_eq 'source-binding-unsafe' "$(cs_error_field id)" 'the invalid binding file error is named'

  cs_prod_install
  cs_prod_config "$CS_CLONE" main
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "production check previews the local source: $CS_PROD_OUT"
  if [[ $CS_PROD_OUT == *LOCAL_ONLY_SECRET_VALUE* ]]; then fail 'the production check leaked an untracked local file'; fi
  printf '%s' "$CS_PROD_OUT" >"$CS_PROD_JSON" || fail 'cannot save the production check output'
  local prod_preview=$CS_BASE/prod-preview.json
  cp "$CS_PROD_JSON" "$prod_preview" || fail 'cannot save the production preview'
  assert_eq 'approval-required' "$(cs_file_get "$CS_PROD_JSON" source_binding.status)" 'production check shows approval-required'
  assert_eq 'local-git' "$(cs_file_get "$CS_PROD_JSON" source_binding.mode)" 'production check uses local-git'
  assert_eq "$CS_REMOTE" "$(cs_file_get "$CS_PROD_JSON" source_binding.remote)" 'production check resolves the remote'
  assert_eq 'main' "$(cs_file_get "$CS_PROD_JSON" source_binding.branch)" 'production check keeps main'
  assert_eq 'true' "$(cs_file_get "$CS_PROD_JSON" source_binding.requires_approval)" 'production check requires approval'
  local prod_plan
  prod_plan=$(cs_file_get "$CS_PROD_JSON" source_binding.plan_id)
  [[ $prod_plan =~ ^[0-9a-f]{64}$ ]] || fail "the production plan id is not 64 hex: [$prod_plan]"
  assert_eq "$CS_TIP" "$(cs_file_get "$CS_PROD_JSON" commit)" 'production check names the remote tip'
  [[ ! -e "$CS_PROD_OWNER/source-binding.json" ]] || fail 'production check wrote a source binding'
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'production check changed the delivery'
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "unapproved production sync is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-binding' "$(cs_file_get "$CS_PROD_JSON" id)" 'unapproved sync names source-binding'
  assert_contains 'ug-setup --approve-source' "$(cs_file_get "$CS_PROD_JSON" do)" 'unapproved sync names the approval step'
  [[ ! -e "$CS_PROD_OWNER/source-binding.json" ]] || fail 'refused sync wrote a source binding'
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'refused sync created an active delivery'
  [[ ! -e "$CS_PROD/config/$CS_TIP" ]] || fail 'refused sync stored a commit'
  cs_prod_request approve "$CS_CLONE" main "$prod_preview" "$prod_plan"
  assert_eq '' "$(cs_error_field code)" 'production plan approval works'
  cs_assert_binding_file "$CS_PROD_OWNER/source-binding.json"
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "production check after approval: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'bound' "$(cs_file_get "$CS_PROD_JSON" source_binding.status)" 'production check sees the approved binding'
  assert_eq '[]' "$(cs_file_get "$CS_PROD_JSON" source_binding.changes)" 'the approved production binding has no changes'
  assert_eq 'false' "$(cs_file_get "$CS_PROD_JSON" source_binding.requires_approval)" 'the approved production binding needs no new approval'
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "production delivery after approval: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  [[ -L $current ]] || fail 'delivery did not create the current link'
  assert_eq "$CS_TIP" "$(readlink "$current")" 'delivery points at the approved commit'
  assert_eq 'good' "$(<"$CS_PROD/config/current/item.txt")" 'delivery placed the first item'
  assert_eq 'notes' "$(<"$CS_PROD/config/current/notes.md")" 'delivery placed the second item'
  local manifest=$CS_PROD_OWNER/places/$CS_TIP.json
  [[ -f $manifest ]] || fail 'delivery did not write the manifest'
  local stored_source_id
  stored_source_id=$(cs_file_get "$CS_PROD_OWNER/source-binding.json" source_id)
  assert_eq "$stored_source_id" "$(cs_file_get "$manifest" source_id)" 'the manifest records the binding source id'
  assert_eq "$(cs_local_source_id local-git "$CS_CLONE" "$CS_REMOTE" main)" "$stored_source_id" 'the production binding uses the shared source id'
}

t_41_15() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: item.txt' >"$CS_WORK/places.yml"
  printf '%s' 'one' >"$CS_WORK/item.txt"
  cs_publish one
  local tip1=$CS_TIP
  cs_clone_source
  local remote2=$CS_BASE/remote2.git
  cs_git init --bare --quiet --template= "$remote2" || fail 'cannot make the second remote'
  cs_git --git-dir="$remote2" symbolic-ref HEAD refs/heads/main || fail 'cannot set the second remote head'
  local work2=$CS_BASE/work2
  cs_git init --quiet --template= "$work2" || fail 'cannot make the second work repo'
  cs_git -C "$work2" checkout -q -b main || fail 'cannot make the second main branch'
  cs_git -C "$work2" remote add origin "$remote2" || fail 'cannot set the second work remote'
  printf '%s\n' 'places:' '  - from: item.txt' >"$work2/places.yml"
  printf '%s' 'two' >"$work2/item.txt"
  cs_git -C "$work2" add -A || fail 'cannot add the second files'
  cs_git -C "$work2" commit -q -m second || fail 'cannot commit the second files'
  cs_git -C "$work2" push -q origin main || fail 'cannot push the second files'
  local tip2
  tip2=$(cs_git --git-dir="$remote2" rev-parse main) || fail 'cannot read the second tip'

  cs_prod_install
  cs_prod_config "$CS_CLONE" main
  cs_prod_request preview "$CS_CLONE" main
  assert_eq '' "$(cs_error_field code)" 'the first local Git preview works'
  assert_eq 'approval-required' "$(cs_preview_binding_field status)" 'the first local Git source needs approval'
  assert_eq "$tip1" "$(cs_preview_field commit)" 'the first preview names the first remote tip'
  assert_eq "$CS_REMOTE" "$(cs_preview_binding_field remote)" 'the first preview binds the first remote'
  assert_eq 'main' "$(cs_preview_binding_field branch)" 'the first preview keeps main'
  local p1
  p1=$(cs_preview_binding_field plan_id)
  [[ $p1 =~ ^[0-9a-f]{64}$ ]] || fail "the first plan id is not 64 hex: [$p1]"
  cp "$CS_OUT" "$CS_PREVIEW" || fail 'cannot save the first preview'
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "the first production check works: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq "$p1" "$(cs_file_get "$CS_PROD_JSON" source_binding.plan_id)" 'production check and preview agree on the first plan'
  cs_prod_request approve "$CS_CLONE" main "$CS_PREVIEW" "$p1"
  assert_eq '' "$(cs_error_field code)" 'the first binding approval works'
  cs_assert_binding_file "$CS_PROD_OWNER/source-binding.json"
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "the first delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$tip1" "$(readlink "$current")" 'the first delivery points at the first tip'
  local binding_before=$CS_BASE/binding-before.json
  local manifest_before=$CS_BASE/manifest-before.json
  cp "$CS_PROD_OWNER/source-binding.json" "$binding_before" || fail 'cannot save the old binding'
  cp "$CS_PROD_OWNER/places/$tip1.json" "$manifest_before" || fail 'cannot save the old manifest'
  local s1
  s1=$(cs_file_get "$binding_before" source_id)

  cs_git -C "$CS_CLONE" remote set-url origin "$remote2" || fail 'cannot change the checkout remote'
  cs_prod_request preview "$CS_CLONE" main
  assert_eq '' "$(cs_error_field code)" 'a changed remote previews'
  assert_eq "$tip2" "$(cs_preview_field commit)" 'the changed remote preview uses the new tip'
  assert_eq 'changed' "$(cs_preview_binding_field status)" 'a changed remote needs a new binding'
  assert_eq 'true' "$(cs_preview_binding_field requires_approval)" 'a changed remote requires approval'
  assert_eq "$remote2" "$(cs_preview_binding_field remote)" 'the preview shows the new remote'
  assert_eq 'local-git' "$(cs_preview_binding_field mode)" 'the preview keeps local-git'
  assert_eq 'main' "$(cs_preview_binding_field branch)" 'the preview keeps main'
  cs_out_has 'value.source_binding.changes' remote || fail 'the change list omits the changed remote'
  local p2
  p2=$(cs_preview_binding_field plan_id)
  [[ $p2 =~ ^[0-9a-f]{64}$ ]] || fail "the new plan id is not 64 hex: [$p2]"
  [[ $p2 != "$p1" ]] || fail 'the changed remote keeps the old plan id'
  local remote2_preview=$CS_BASE/remote2-preview.json
  cp "$CS_OUT" "$remote2_preview" || fail 'cannot save the changed remote preview'
  cs_prod_request status "$CS_CLONE" main
  assert_eq '' "$(cs_error_field code)" 'status works for a changed remote'
  assert_eq 'changed' "$(cs_status_field status)" 'status reports changed'
  assert_eq 'true' "$(cs_status_field requires_approval)" 'status requires approval'
  assert_eq "$p2" "$(cs_status_field plan_id)" 'status names the new plan'
  cs_out_has 'value.changes' remote || fail 'status omits the changed remote'
  assert_eq "$(<"$binding_before")" "$(<"$CS_PROD_OWNER/source-binding.json")" 'a preview keeps the old binding'
  assert_eq "$tip1" "$(readlink "$current")" 'a preview keeps the old delivery'
  assert_eq "$s1" "$(cs_file_get "$CS_PROD_OWNER/places/$tip1.json" source_id)" 'a preview keeps the old manifest'
  assert_eq "$(<"$manifest_before")" "$(<"$CS_PROD_OWNER/places/$tip1.json")" 'a preview keeps the old manifest bytes'
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "the changed remote production check works: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'changed' "$(cs_file_get "$CS_PROD_JSON" source_binding.status)" 'production check reports the changed remote'
  assert_eq "$p2" "$(cs_file_get "$CS_PROD_JSON" source_binding.plan_id)" 'production check names the new plan'
  assert_eq "$tip2" "$(cs_file_get "$CS_PROD_JSON" commit)" 'production check names the new tip'
  cs_json_has "$CS_PROD_JSON" source_binding.changes remote || fail 'production check omits the changed remote'
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "an unapproved changed remote is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-binding' "$(cs_file_get "$CS_PROD_JSON" id)" 'the changed remote refusal is a source binding error'
  assert_eq "$tip1" "$(readlink "$current")" 'the refused changed remote keeps the old delivery'
  assert_eq "$(<"$binding_before")" "$(<"$CS_PROD_OWNER/source-binding.json")" 'the refused changed remote keeps the old binding'
  assert_eq "$s1" "$(cs_file_get "$CS_PROD_OWNER/places/$tip1.json" source_id)" 'the refused changed remote keeps the old manifest'
  [[ ! -e "$CS_PROD/config/$tip2" ]] || fail 'the refused changed remote stored a commit'
  local wrong=0000000000000000000000000000000000000000000000000000000000000000
  [[ $p2 != "$wrong" ]] || fail 'the new plan id is all zeros'
  cs_prod_request approve "$CS_CLONE" main "$remote2_preview" "$wrong"
  assert_eq '78' "$(cs_error_field code)" 'a wrong changed-remote plan is refused'
  assert_eq 'source-binding' "$(cs_error_field id)" 'the wrong changed-remote plan names source-binding'
  assert_eq "$(<"$binding_before")" "$(<"$CS_PROD_OWNER/source-binding.json")" 'a failed approval keeps the old binding'
  assert_eq "$tip1" "$(readlink "$current")" 'a failed approval keeps the old delivery'
  cs_prod_request approve "$CS_CLONE" main "$remote2_preview" "$p2"
  assert_eq '' "$(cs_error_field code)" 'the changed remote plan approval works'
  cs_assert_binding_file "$CS_PROD_OWNER/source-binding.json"
  assert_eq "$remote2" "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" remote)" 'the stored binding has the new remote'
  assert_eq 'local-git' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" mode)" 'the stored binding keeps local-git'
  assert_eq 'main' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" branch)" 'the stored binding keeps main'
  assert_eq "$p2" "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" plan_id)" 'the stored binding records the new plan'
  local s2
  s2=$(cs_file_get "$CS_PROD_OWNER/source-binding.json" source_id)
  [[ $s2 != "$s1" ]] || fail 'the changed remote keeps the old source id'
  cs_prod_request status "$CS_CLONE" main
  assert_eq 'bound' "$(cs_status_field status)" 'the approved changed remote is bound'
  assert_eq '[]' "$(cs_status_field changes)" 'the approved changed remote has no changes'
  assert_eq 'false' "$(cs_status_field requires_approval)" 'the approved changed remote needs no new approval'
  assert_eq "$tip1" "$(readlink "$current")" 'approval alone does not replace the old delivery'
  assert_eq "$s1" "$(cs_file_get "$CS_PROD_OWNER/places/$tip1.json" source_id)" 'approval alone keeps the old manifest'
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "delivery from the changed remote works: $CS_PROD_OUT"
  assert_eq "$tip2" "$(readlink "$current")" 'delivery replaces the old delivery only after a valid run'
  assert_eq 'two' "$(<"$CS_PROD/config/current/item.txt")" 'the changed remote content is delivered'
  assert_eq "$s2" "$(cs_file_get "$CS_PROD_OWNER/places/$tip2.json" source_id)" 'the new manifest records the new source id'
  local binding_after_remote=$CS_BASE/binding-after-remote.json
  cp "$CS_PROD_OWNER/source-binding.json" "$binding_after_remote" || fail 'cannot save the binding after the remote change'

  cs_git -C "$work2" checkout -q -b next || fail 'cannot make the next branch'
  printf '%s' 'next' >"$work2/item.txt"
  cs_git -C "$work2" add -A || fail 'cannot add the next files'
  cs_git -C "$work2" commit -q -m next || fail 'cannot commit the next files'
  cs_git -C "$work2" push -q origin next || fail 'cannot push the next branch'
  local tip_next
  tip_next=$(cs_git --git-dir="$remote2" rev-parse next) || fail 'cannot read the next tip'
  cs_prod_config "$CS_CLONE" next
  cs_prod_request preview "$CS_CLONE" next
  assert_eq '' "$(cs_error_field code)" 'a branch change previews'
  assert_eq "$tip_next" "$(cs_preview_field commit)" 'the branch change preview uses the next tip'
  assert_eq 'changed' "$(cs_preview_binding_field status)" 'a branch change needs a new binding'
  assert_eq 'true' "$(cs_preview_binding_field requires_approval)" 'a branch change requires approval'
  assert_eq 'next' "$(cs_preview_binding_field branch)" 'the preview shows the new branch'
  assert_eq "$remote2" "$(cs_preview_binding_field remote)" 'the branch change keeps the new remote'
  cs_out_has 'value.source_binding.changes' branch || fail 'the change list omits the changed branch'
  local p3
  p3=$(cs_preview_binding_field plan_id)
  [[ $p3 =~ ^[0-9a-f]{64}$ ]] || fail "the branch plan id is not 64 hex: [$p3]"
  [[ $p3 != "$p2" ]] || fail 'a branch change keeps the old plan id'
  local branch_preview=$CS_BASE/branch-preview.json
  cp "$CS_OUT" "$branch_preview" || fail 'cannot save the branch preview'
  cs_prod_request status "$CS_CLONE" next
  assert_eq 'changed' "$(cs_status_field status)" 'status reports the branch change'
  cs_out_has 'value.changes' branch || fail 'status omits the changed branch'
  assert_eq "$p3" "$(cs_status_field plan_id)" 'status names the branch plan'
  assert_eq "$tip2" "$(readlink "$current")" 'the branch change keeps the old delivery'
  assert_eq "$(<"$binding_after_remote")" "$(<"$CS_PROD_OWNER/source-binding.json")" 'the branch change keeps the old binding'
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "an unapproved branch change is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-binding' "$(cs_file_get "$CS_PROD_JSON" id)" 'the branch change refusal is a source binding error'
  assert_eq "$tip2" "$(readlink "$current")" 'the refused branch change keeps the old delivery'
  cs_prod_request approve "$CS_CLONE" next "$branch_preview" "$p3"
  assert_eq '' "$(cs_error_field code)" 'the branch change approval works'
  cs_assert_binding_file "$CS_PROD_OWNER/source-binding.json"
  assert_eq 'next' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" branch)" 'the stored binding has the new branch'
  assert_eq "$p3" "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" plan_id)" 'the stored binding records the branch plan'
  local s3
  s3=$(cs_file_get "$CS_PROD_OWNER/source-binding.json" source_id)
  [[ $s3 != "$s2" ]] || fail 'the branch change keeps the old source id'
  cs_prod_request status "$CS_CLONE" next
  assert_eq 'bound' "$(cs_status_field status)" 'the approved branch change is bound'
  assert_eq "$tip2" "$(readlink "$current")" 'branch approval alone does not replace the delivery'
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "delivery from the new branch works: $CS_PROD_OUT"
  assert_eq "$tip_next" "$(readlink "$current")" 'branch delivery replaces the old delivery after success'
  assert_eq 'next' "$(<"$CS_PROD/config/current/item.txt")" 'the next branch content is delivered'
  assert_eq "$s3" "$(cs_file_get "$CS_PROD_OWNER/places/$tip_next.json" source_id)" 'the next manifest records the branch source id'
  local binding_after_branch=$CS_BASE/binding-after-branch.json
  cp "$CS_PROD_OWNER/source-binding.json" "$binding_after_branch" || fail 'cannot save the branch binding'

  local clone2=$CS_BASE/clone2
  cs_git clone -q -b next "$remote2" "$clone2" || fail 'cannot clone the second checkout'
  cs_prod_config "$clone2" next
  cs_prod_request preview "$clone2" next
  assert_eq '' "$(cs_error_field code)" 'a source path change previews'
  assert_eq 'changed' "$(cs_preview_binding_field status)" 'a source path change needs a new binding'
  assert_eq 'true' "$(cs_preview_binding_field requires_approval)" 'a source path change requires approval'
  assert_eq "$clone2" "$(cs_preview_binding_field source)" 'the preview shows the new source path'
  assert_eq "$tip_next" "$(cs_preview_field commit)" 'the source path preview keeps the remote tip'
  cs_out_has 'value.source_binding.changes' source || fail 'the change list omits the changed source path'
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "an unapproved source path change is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq "$tip_next" "$(readlink "$current")" 'a refused source path change keeps the old delivery'
  assert_eq "$(<"$binding_after_branch")" "$(<"$CS_PROD_OWNER/source-binding.json")" 'a refused source path change keeps the old binding'

  cs_prod_config "$CS_CLONE" next
  printf '%s\n' 'places: [' >"$work2/places.yml"
  cs_git -C "$work2" add -A || fail 'cannot add the broken places file'
  cs_git -C "$work2" commit -q -m broken || fail 'cannot commit the broken places file'
  cs_git -C "$work2" push -q origin next || fail 'cannot push the broken places file'
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "an invalid revision is refused: $CS_PROD_OUT"
  assert_eq "$tip_next" "$(readlink "$current")" 'a failed delivery keeps the old delivery'
  assert_eq "$(<"$binding_after_branch")" "$(<"$CS_PROD_OWNER/source-binding.json")" 'a failed delivery keeps the old binding'
}

t_41_16() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: item.txt' >"$CS_WORK/places.yml"
  printf '%s' 'one' >"$CS_WORK/item.txt"
  cs_publish one
  local main_tip=$CS_TIP
  cs_clone_source
  cs_git -C "$CS_WORK" checkout -q -b next || fail 'cannot make the next branch'
  printf '%s' 'next' >"$CS_WORK/item.txt"
  cs_git -C "$CS_WORK" add -A || fail 'cannot add the next branch'
  cs_git -C "$CS_WORK" commit -q -m next || fail 'cannot commit the next branch'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" next || fail 'cannot push the next branch'
  local next_tip
  next_tip=$(cs_git --git-dir="$CS_REMOTE" rev-parse next) || fail 'cannot read the next tip'
  cs_git -C "$CS_WORK" checkout -q -b release-test main || fail 'cannot make the release-test branch'
  printf '%s' 'release' >"$CS_WORK/item.txt"
  cs_git -C "$CS_WORK" add -A || fail 'cannot add the release-test branch'
  cs_git -C "$CS_WORK" commit -q -m release || fail 'cannot commit the release-test branch'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" release-test || fail 'cannot push the release-test branch'
  local release_tip
  release_tip=$(cs_git --git-dir="$CS_REMOTE" rev-parse release-test) || fail 'cannot read the release-test tip'

  cs_request status "file://$CS_REMOTE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'an explicit file URL has binding status'
  assert_eq 'explicit' "$(cs_status_field status)" 'an explicit file URL needs no stored binding'
  assert_eq '[]' "$(cs_status_field changes)" 'an explicit file URL has no binding changes'
  assert_eq 'false' "$(cs_status_field requires_approval)" 'an explicit file URL needs no approval'
  assert_eq '' "$(cs_status_field plan_id)" 'an explicit file URL has no binding plan'
  assert_eq 'git-url' "$(cs_status_binding_field mode)" 'an explicit file URL uses git-url mode'
  assert_eq "$(cs_url_source_id "file://$CS_REMOTE" main)" "$(cs_status_binding_field source_id)" 'an explicit file URL keeps the old source id formula'
  [[ ! -e "$CS_DATA/source-binding.json" ]] || fail 'git-url status wrote a source binding'
  cs_request preview "file://$CS_REMOTE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'an explicit file URL previews'
  assert_eq "$main_tip" "$(cs_preview_field commit)" 'the explicit file URL preview uses the tip'
  assert_eq 'explicit' "$(cs_preview_binding_field status)" 'the explicit file URL preview is explicit'
  assert_eq 'git-url' "$(cs_preview_binding_field mode)" 'the explicit file URL preview uses git-url'
  assert_eq 'false' "$(cs_preview_binding_field requires_approval)" 'the explicit file URL preview needs no approval'
  assert_eq '[]' "$(cs_preview_binding_field changes)" 'the explicit file URL preview has no changes'
  assert_eq '' "$(cs_preview_binding_field plan_id)" 'the explicit file URL preview has no plan'
  assert_eq '["item.txt"]' "$(cs_preview_field placed)" 'the explicit file URL preview validates root declarations'
  [[ ! -e "$CS_DATA/source-binding.json" ]] || fail 'git-url preview wrote a source binding'

  local branch tip
  for branch in main next release-test; do
    case $branch in
      main) tip=$main_tip ;;
      next) tip=$next_tip ;;
      release-test) tip=$release_tip ;;
    esac
    cs_request binding "$CS_CLONE" "$branch" "$CS_DATA" nil
    cs_run
    assert_eq '' "$(cs_error_field code)" "the local branch [$branch] has a binding"
    assert_eq 'local-git' "$(cs_binding_field mode)" "the local branch [$branch] uses local-git"
    assert_eq "$branch" "$(cs_binding_field branch)" "the local binding keeps branch [$branch]"
    assert_eq "$CS_REMOTE" "$(cs_binding_field remote)" "the local binding resolves the remote for [$branch]"
    cs_request preview "$CS_CLONE" "$branch" "$CS_DATA" nil
    cs_run
    assert_eq '' "$(cs_error_field code)" "the local branch [$branch] previews"
    assert_eq "$tip" "$(cs_preview_field commit)" "the preview uses the tip of [$branch]"
    assert_eq 'approval-required' "$(cs_preview_binding_field status)" "the first local source on [$branch] needs approval"
    assert_eq "$branch" "$(cs_preview_binding_field branch)" "the preview keeps branch [$branch]"
    assert_eq 'true' "$(cs_preview_binding_field requires_approval)" "the preview requires approval for [$branch]"
    assert_eq '["item.txt"]' "$(cs_preview_field placed)" "the preview places the root item for [$branch]"
  done

  cs_git -C "$CS_CLONE" remote set-url origin '../remote.git' || fail 'cannot set the relative remote'
  cs_request binding "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'a relative remote resolves'
  assert_eq "$CS_REMOTE" "$(cs_binding_field remote)" 'a relative remote resolves against the checkout'
  cs_request preview "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'a relative remote previews'
  assert_eq "$CS_REMOTE" "$(cs_preview_binding_field remote)" 'the preview shows the resolved absolute remote'
  cs_git -C "$CS_CLONE" remote set-url origin '~/secret-remote.git' || fail 'cannot set the tilde remote'
  cs_request preview "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a tilde remote is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the tilde remote is a settings error'
  assert_eq 'the local source remote is not valid' "$(cs_error_field text)" 'the tilde remote has the safe message'
  cs_error_safe 'secret-remote'
  cs_git -C "$CS_CLONE" remote set-url origin $'/tmp/bad\tremote' || fail 'cannot set the control-character remote'
  cs_request preview "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a control-character remote is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the control-character remote is a settings error'
  assert_eq 'the local source remote is not valid' "$(cs_error_field text)" 'the control-character remote has the safe message'
  cs_git -C "$CS_CLONE" remote set-url origin "$CS_REMOTE" || fail 'cannot restore the checkout remote'

  local multi=$CS_BASE/multi
  cs_git init --quiet --template= "$multi" || fail 'cannot make the multi-remote repo'
  cs_git -C "$multi" remote add origin "$CS_REMOTE" || fail 'cannot add the first remote'
  cs_git -C "$multi" remote add mirror "$CS_BASE/mirror.git" || fail 'cannot add the second remote'
  cs_request preview "$multi" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a local Git repo with two remotes is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the two-remote error is a settings error'
  cs_error_safe "$CS_BASE"
  cs_error_safe "$CS_REMOTE"
  cs_request status "$multi" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'binding status refuses two remotes'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the two-remote status error is a settings error'
  local no_remote=$CS_BASE/no-remote
  cs_git init --quiet --template= "$no_remote" || fail 'cannot make the repo without a remote'
  cs_request preview "$no_remote" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a local Git repo without a remote is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the no-remote error is a settings error'
  local broken_remote=$CS_BASE/broken-remote
  cs_git init --quiet --template= "$broken_remote" || fail 'cannot make the broken remote checkout'
  cs_git -C "$broken_remote" remote add origin "$CS_BASE/absent.git" || fail 'cannot add the broken remote'
  printf '%s\n' 'places:' '  - from: item.txt' >"$broken_remote/places.yml"
  printf '%s' 'local' >"$broken_remote/item.txt"
  cs_request preview "$broken_remote" main "$CS_DATA" nil
  cs_run
  assert_eq '69' "$(cs_error_field code)" 'a failed local Git fetch is not treated as a plain folder'
  assert_eq 'source-unreachable' "$(cs_error_field id)" 'the failed local Git fetch is unreachable'
  cs_error_safe "$CS_BASE"
  cs_request preview "$CS_BASE/not-here" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a missing local path is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the missing local path error is a settings error'
  cs_error_safe "$CS_BASE/not-here"

  local plain_branch=$CS_BASE/plain-branch
  mkdir -p "$plain_branch" || fail 'cannot make the plain branch folder'
  printf '%s\n' 'places:' '  - from: item.txt' >"$plain_branch/places.yml"
  printf '%s' 'plain' >"$plain_branch/item.txt"
  cs_request preview "$plain_branch" main "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a plain folder with a branch is refused'
  assert_eq 'source-settings' "$(cs_error_field id)" 'the plain folder branch error is a settings error'
  cs_error_safe "$plain_branch"

  local plain=$CS_BASE/plain
  mkdir -p "$plain" || fail 'cannot make the plain folder'
  printf '%s\n' 'places:' '  - from: item.txt' >"$plain/places.yml"
  printf '%s' 'plain' >"$plain/item.txt"
  cs_request preview "$plain" __none__ "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'a plain folder previews'
  assert_eq 'folder' "$(cs_preview_binding_field mode)" 'the plain folder mode is folder'
  assert_eq '' "$(cs_preview_binding_field remote)" 'a plain folder has no remote'
  assert_eq '' "$(cs_preview_binding_field branch)" 'a plain folder has no branch'
  assert_eq 'plain-folder' "$(cs_preview_binding_field status)" 'a new plain folder has plain-folder status'
  assert_eq 'false' "$(cs_preview_binding_field requires_approval)" 'a plain folder needs no approval'
  assert_eq '[]' "$(cs_preview_binding_field changes)" 'a plain folder has no changes'
  assert_eq '' "$(cs_preview_binding_field plan_id)" 'a plain folder has no plan'
  local folder_commit
  folder_commit=$(cs_preview_field commit)
  [[ $folder_commit == local-* && ${#folder_commit} == 70 ]] || fail "the plain folder commit is wrong: [$folder_commit]"
  assert_eq "$folder_commit" "$(cs_preview_binding_field commit)" 'the plain folder preview names the folder commit'
  assert_eq '["item.txt"]' "$(cs_preview_field placed)" 'the plain folder preview validates root declarations'
  assert_eq "$(cs_preview_binding_field source_id)" "$(cs_local_source_id folder "$plain" __nil__ __nil__)" 'the plain folder source id binds mode and path'
  [[ ! -e "$CS_DATA/source-binding.json" ]] || fail 'a plain folder preview wrote a source binding'
  local empty_folder=$CS_BASE/empty-folder
  mkdir -p "$empty_folder" || fail 'cannot make the empty plain folder'
  cs_request preview "$empty_folder" __none__ "$CS_DATA" nil
  cs_run
  assert_eq '78' "$(cs_error_field code)" 'a plain folder without root declarations is refused'
  assert_eq 'source-root' "$(cs_error_field id)" 'the empty folder refusal names the missing root declaration'
  cs_error_safe "$empty_folder"

  cs_prod_install
  cs_prod_config "$plain" __none__
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "the plain folder production check works: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'plain-folder' "$(cs_file_get "$CS_PROD_JSON" source_binding.status)" 'production check reports plain-folder'
  assert_eq 'false' "$(cs_file_get "$CS_PROD_JSON" source_binding.requires_approval)" 'the plain folder production check needs no approval'
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "the first plain folder delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$folder_commit" "$(readlink "$current")" 'the plain folder delivery points at the folder commit'
  cs_assert_binding_file "$CS_PROD_OWNER/source-binding.json"
  assert_eq 'folder' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" mode)" 'the auto-recorded folder binding has mode folder'
  assert_eq '' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" remote)" 'the auto-recorded folder binding has no remote'
  assert_eq '' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" branch)" 'the auto-recorded folder binding has no branch'
  assert_eq "$plain" "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" source)" 'the auto-recorded folder binding keeps the source'
  local folder_source_id
  folder_source_id=$(cs_file_get "$CS_PROD_OWNER/source-binding.json" source_id)
  assert_eq "$(cs_local_source_id folder "$plain" __nil__ __nil__)" "$folder_source_id" 'the auto-recorded folder source id uses the local formula'
  assert_eq "$folder_source_id" "$(cs_file_get "$CS_PROD_OWNER/places/$folder_commit.json" source_id)" 'the folder manifest records the folder source id'
  cs_prod_request status "$plain" __none__
  assert_eq 'bound' "$(cs_status_field status)" 'the auto-recorded folder is bound'
  assert_eq 'false' "$(cs_status_field requires_approval)" 'the bound folder needs no approval'
  assert_eq '[]' "$(cs_status_field changes)" 'the bound folder has no changes'

  local plain_remote=$CS_BASE/plain-remote.git
  cs_git init --bare --quiet --template= "$plain_remote" || fail 'cannot make the plain folder remote'
  cs_git --git-dir="$plain_remote" symbolic-ref HEAD refs/heads/main || fail 'cannot set the plain folder remote head'
  cs_git init --quiet --template= "$plain" || fail 'cannot turn the plain folder into a Git checkout'
  cs_git -C "$plain" symbolic-ref HEAD refs/heads/main || fail 'cannot make the converted main branch'
  cs_git -C "$plain" remote add origin "$plain_remote" || fail 'cannot add the converted remote'
  cs_git -C "$plain" add -A || fail 'cannot add the converted files'
  cs_git -C "$plain" commit -q -m converted || fail 'cannot commit the converted files'
  cs_git -C "$plain" push -q origin main || fail 'cannot push the converted files'
  local converted_tip
  converted_tip=$(cs_git --git-dir="$plain_remote" rev-parse main) || fail 'cannot read the converted tip'
  cs_prod_config "$plain" main
  cs_prod_request preview "$plain" main
  assert_eq '' "$(cs_error_field code)" 'the folder to Git change previews'
  assert_eq 'local-git' "$(cs_preview_binding_field mode)" 'the converted checkout uses local-git'
  assert_eq 'changed' "$(cs_preview_binding_field status)" 'replacing a folder with Git needs approval'
  assert_eq 'true' "$(cs_preview_binding_field requires_approval)" 'the folder to Git change requires approval'
  assert_eq 'main' "$(cs_preview_binding_field branch)" 'the converted checkout keeps its branch'
  assert_eq "$plain_remote" "$(cs_preview_binding_field remote)" 'the converted checkout resolves its remote'
  assert_eq "$converted_tip" "$(cs_preview_field commit)" 'the converted preview uses its remote tip'
  cs_out_has 'value.source_binding.changes' mode || fail 'the folder to Git change list omits the mode'
  local converted_plan
  converted_plan=$(cs_preview_binding_field plan_id)
  [[ $converted_plan =~ ^[0-9a-f]{64}$ ]] || fail "the folder to Git plan id is not 64 hex: [$converted_plan]"
  cp "$CS_OUT" "$CS_PREVIEW" || fail 'cannot save the folder to Git preview'
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "a folder to Git change is refused without approval: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-binding' "$(cs_file_get "$CS_PROD_JSON" id)" 'the folder to Git refusal is a source binding error'
  assert_eq "$folder_commit" "$(readlink "$current")" 'the refused folder to Git change keeps the old delivery'
  assert_eq 'folder' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" mode)" 'the refused folder to Git change keeps the folder binding'
  cs_prod_request approve "$plain" main "$CS_PREVIEW" "$converted_plan"
  assert_eq '' "$(cs_error_field code)" 'the folder to Git approval works'
  cs_assert_binding_file "$CS_PROD_OWNER/source-binding.json"
  assert_eq 'local-git' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" mode)" 'the approved binding has mode local-git'
  assert_eq "$plain_remote" "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" remote)" 'the approved binding has the converted remote'
  assert_eq 'main' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" branch)" 'the approved binding has the converted branch'
  assert_eq "$folder_commit" "$(readlink "$current")" 'the folder to Git approval alone keeps the old delivery'

  local plain2=$CS_BASE/plain2
  mkdir -p "$plain2" || fail 'cannot make the second plain folder'
  printf '%s\n' 'places:' '  - from: item.txt' >"$plain2/places.yml"
  printf '%s' 'plain2' >"$plain2/item.txt"
  cs_prod_config "$plain2" __none__
  cs_prod_request status "$plain2" __none__
  assert_eq '' "$(cs_error_field code)" 'the Git to folder status works'
  assert_eq 'folder' "$(cs_status_binding_field mode)" 'the Git to folder status uses mode folder'
  assert_eq '' "$(cs_status_binding_field remote)" 'the Git to folder status has no remote'
  assert_eq '' "$(cs_status_binding_field branch)" 'the Git to folder status has no branch'
  assert_eq 'changed' "$(cs_status_field status)" 'replacing Git with a folder needs approval'
  assert_eq 'true' "$(cs_status_field requires_approval)" 'the Git to folder change requires approval'
  cs_out_has 'value.changes' mode || fail 'the Git to folder change list omits the mode'
  local folder_plan
  folder_plan=$(cs_status_field plan_id)
  [[ $folder_plan =~ ^[0-9a-f]{64}$ ]] || fail "the Git to folder plan id is not 64 hex: [$folder_plan]"
  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "a Git to folder change is refused without approval: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-binding' "$(cs_file_get "$CS_PROD_JSON" id)" 'the Git to folder refusal is a source binding error'
  assert_eq "$folder_commit" "$(readlink "$current")" 'the refused Git to folder change keeps the old delivery'
  assert_eq 'local-git' "$(cs_file_get "$CS_PROD_OWNER/source-binding.json" mode)" 'the refused Git to folder change keeps the Git binding'

  local cfg=$CS_BASE/validate.yml
  cs_write_host "$cfg" "$CS_CLONE" release-test
  cs_validate "$cfg"
  assert_eq '0' "$CS_VALIDATE_RC" "validation accepts a local Git source with a custom branch: $CS_VALIDATE_ERR"
  printf '%s' "$CS_VALIDATE_OUT" >"$CS_BASE/validated.json" || fail 'cannot save the validation output'
  assert_eq 'release-test' "$(cs_file_get "$CS_BASE/validated.json" branch)" 'validation keeps the custom branch'
  cs_write_host "$cfg" "$multi" main
  cs_validate "$cfg"
  assert_eq '78' "$CS_VALIDATE_RC" 'validation refuses a two-remote checkout'
  if [[ $CS_VALIDATE_ERR == *"$CS_BASE"* ]]; then fail 'validation leaked the multi-remote path'; fi
  cs_write_host "$cfg" "$no_remote" main
  cs_validate "$cfg"
  assert_eq '78' "$CS_VALIDATE_RC" 'validation refuses a checkout without a remote'
  if [[ $CS_VALIDATE_ERR == *"$CS_BASE"* ]]; then fail 'validation leaked the no-remote path'; fi
  cs_write_host "$cfg" "$CS_BASE/not-here" main
  cs_validate "$cfg"
  assert_eq '78' "$CS_VALIDATE_RC" 'validation refuses a missing local source'
  if [[ $CS_VALIDATE_ERR == *"$CS_BASE"* ]]; then fail 'validation leaked the missing path'; fi
  cs_write_host "$cfg" "$plain2" main
  cs_validate "$cfg"
  assert_eq '78' "$CS_VALIDATE_RC" 'validation refuses a plain folder with a branch'
  if [[ $CS_VALIDATE_ERR == *"$CS_BASE"* ]]; then fail 'validation leaked the plain folder path'; fi
  cs_write_host "$cfg" "$plain2" __none__
  cs_validate "$cfg"
  assert_eq '0' "$CS_VALIDATE_RC" "validation accepts a plain folder without a branch: $CS_VALIDATE_ERR"
  printf '%s' "$CS_VALIDATE_OUT" >"$CS_BASE/validated.json" || fail 'cannot save the folder validation output'
  assert_eq '' "$(cs_file_get "$CS_BASE/validated.json" branch)" 'validation leaves a plain folder without a branch'
}

t_41_17() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: item.txt' >"$CS_WORK/places.yml"
  printf '%s' 'trusted' >"$CS_WORK/item.txt"
  cs_publish one
  local main_tip=$CS_TIP
  cs_clone_source
  cs_git -C "$CS_CLONE" checkout -q -b agent-proposal || fail 'cannot make the checkout branch'
  printf '%s' 'agent-branch' >"$CS_CLONE/item.txt"
  cs_git -C "$CS_CLONE" add -A || fail 'cannot add the checkout branch file'
  cs_git -C "$CS_CLONE" commit -q -m agent || fail 'cannot commit the checkout branch file'

  cs_prod_install
  cs_prod_config "$CS_CLONE" main
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "a safe local checkout previews with its explicit branch: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq "$main_tip" "$(cs_file_get "$CS_PROD_JSON" commit)" 'the preview uses the configured remote branch, not checkout HEAD'
  assert_eq 'main' "$(cs_file_get "$CS_PROD_JSON" source_binding.branch)" 'the preview keeps the trusted branch'
  assert_eq 'approval-required' "$(cs_file_get "$CS_PROD_JSON" source_binding.status)" 'the local checkout still needs approval'
  [[ ! -e "$CS_PROD_OWNER/source-binding.json" ]] || fail 'a checkout preview wrote a source binding'
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'a checkout preview changed the delivery'

  cs_prod_config "$CS_CLONE" release-test
  cs_prod_run --check --json
  assert_eq '78' "$CS_PROD_RC" "a missing trusted branch is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-branch-missing' "$(cs_file_get "$CS_PROD_JSON" id)" 'the missing trusted branch error is named'
  assert_contains 'does not have the configured branch' "$(cs_file_get "$CS_PROD_JSON" text)" 'the missing trusted branch is identified'
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'a missing branch guessed a delivery'
  cs_prod_config "$CS_CLONE" main

  local digest
  digest=$(tree_digest "$CS_CLONE") || fail 'cannot digest the selected checkout'
  chmod 664 "$CS_CLONE/places.yml" || fail 'cannot open the checkout file for group write'
  cs_prod_run --check --json
  assert_eq '77' "$CS_PROD_RC" "a group-writable checkout file is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-checkout' "$(cs_file_get "$CS_PROD_JSON" id)" 'the checkout guard error is named'
  assert_contains 'protected checkout ref' "$(cs_file_get "$CS_PROD_JSON" text)" 'the checkout guard names the protected ref'
  assert_contains 'ask the owner' "$(cs_file_get "$CS_PROD_JSON" do)" 'the checkout guard asks the owner'
  assert_eq "$digest" "$(tree_digest "$CS_CLONE")" 'the checkout guard leaves the checkout content unchanged'
  assert_eq '664' "$(stat -f '%Lp' "$CS_CLONE/places.yml")" 'the checkout guard leaves the checkout mode unchanged'
  [[ ! -e "$CS_PROD_OWNER/source-binding.json" ]] || fail 'the checkout guard wrote a source binding'
  chmod 644 "$CS_CLONE/places.yml" || fail 'cannot restore the checkout file mode'

  local before
  before=$(<"$CS_PROD_CONFIG")
  chmod 666 "$CS_PROD_CONFIG" || fail 'cannot open host settings for group write'
  cs_prod_run --check --json
  assert_eq '77' "$CS_PROD_RC" "group-writable host settings are refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'host-settings' "$(cs_file_get "$CS_PROD_JSON" id)" 'the host settings guard error is named'
  assert_contains 'owner-only host settings' "$(cs_file_get "$CS_PROD_JSON" text)" 'the host settings guard names the owner setting'
  assert_contains 'ask the owner' "$(cs_file_get "$CS_PROD_JSON" do)" 'the host settings guard asks the owner'
  assert_eq "$before" "$(<"$CS_PROD_CONFIG")" 'the host settings guard leaves the settings unchanged'
  assert_eq "$digest" "$(tree_digest "$CS_CLONE")" 'the host settings guard leaves the checkout unchanged'
  chmod 644 "$CS_PROD_CONFIG" || fail 'cannot restore the host settings mode'
}

t_41_18() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: item.txt' >"$CS_WORK/places.yml"
  printf '%s' 'one' >"$CS_WORK/item.txt"
  cs_publish one
  cs_clone_source
  local keydir=$CS_BASE/keys
  mkdir -m 700 "$keydir" || fail 'cannot make the key folder'
  local auth=$keydir/id_ed25519
  printf '%s\n' 'PRIVATE KEY TEST MATERIAL' >"$auth" || fail 'cannot make the key file'
  chmod 600 "$auth" || fail 'cannot protect the key file'
  local before
  before=$(<"$auth")

  cs_prod_install
  cs_prod_config "$CS_CLONE" main "$auth"
  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "an owner-only key works: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'approval-required' "$(cs_file_get "$CS_PROD_JSON" source_binding.status)" 'the guarded key allows a preview'
  assert_eq "$CS_TIP" "$(cs_file_get "$CS_PROD_JSON" commit)" 'the guarded key fetches the trusted branch'
  [[ ! -e "$CS_PROD_OWNER/source-binding.json" ]] || fail 'a keyed preview wrote a source binding'

  chmod 644 "$auth" || fail 'cannot expose the key to group and others'
  cs_prod_run --check --json
  assert_eq '77' "$CS_PROD_RC" "an exposed key is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-credential' "$(cs_file_get "$CS_PROD_JSON" id)" 'the credential guard error is named'
  assert_contains 'owner credential refused' "$(cs_file_get "$CS_PROD_JSON" text)" 'the credential guard refuses the owner credential'
  assert_contains 'ask the owner' "$(cs_file_get "$CS_PROD_JSON" do)" 'the credential guard asks the owner'
  assert_eq '644' "$(stat -f '%Lp' "$auth")" 'the credential guard leaves the key mode unchanged'
  assert_eq "$before" "$(<"$auth")" 'the credential guard leaves the key bytes unchanged'
  [[ ! -e "$CS_PROD_OWNER/source-binding.json" ]] || fail 'the credential guard wrote a source binding'
  chmod 600 "$auth" || fail 'cannot restore the key mode'

  local linkkey=$keydir/link_ed25519
  ln -s "$auth" "$linkkey" || fail 'cannot make the linked key'
  cs_prod_config "$CS_CLONE" main "$linkkey"
  cs_prod_run --check --json
  assert_eq '77' "$CS_PROD_RC" "a linked key is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-credential' "$(cs_file_get "$CS_PROD_JSON" id)" 'the linked key guard error is named'
  assert_contains 'owner credential refused' "$(cs_file_get "$CS_PROD_JSON" text)" 'the linked key is refused as an owner credential'
  rm "$linkkey" || fail 'cannot remove the linked key'

  chmod 777 "$keydir" || fail 'cannot open the key folder'
  cs_prod_config "$CS_CLONE" main "$auth"
  cs_prod_run --check --json
  assert_eq '77' "$CS_PROD_RC" "a key in an open folder is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-credential' "$(cs_file_get "$CS_PROD_JSON" id)" 'the open key folder guard error is named'
  assert_contains 'owner credential refused' "$(cs_file_get "$CS_PROD_JSON" text)" 'the open key folder is refused as an owner credential'
  chmod 700 "$keydir" || fail 'cannot restore the key folder mode'
}

t_41_19() {
  cs_fixture
  printf '%s' 'keep' >"$CS_WORK/keep.txt"
  printf '%s' 'gone' >"$CS_WORK/gone.txt"
  cat >"$CS_WORK/places.yml" <<'YAML'
places:
  - from: keep.txt
    to: .config/keep.txt
  - from: gone.txt
    to: .config/gone.txt
YAML
  cs_publish one
  local tip1=$CS_TIP
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main

  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "the first withdrawal check works: $CS_PROD_OUT"
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'the first check changed the delivery'
  [[ ! -e "$CS_PROD/agent-home" ]] || fail 'the first check created links'
  [[ ! -e "$CS_PROD_OWNER/withdrawal-approval.json" ]] || fail 'the first check wrote an approval'

  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "initial delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$tip1" "$(readlink "$current")" 'initial delivery points at the first commit'
  assert_eq "$CS_PROD/config/current/keep.txt" "$(readlink "$CS_PROD/agent-home/.config/keep.txt")" 'the keep link points at the store'
  assert_eq "$CS_PROD/config/current/gone.txt" "$(readlink "$CS_PROD/agent-home/.config/gone.txt")" 'the gone link points at the store'
  assert_eq 'keep' "$(<"$CS_PROD/agent-home/.config/keep.txt")" 'the keep link reads its content'
  assert_eq 'gone' "$(<"$CS_PROD/agent-home/.config/gone.txt")" 'the gone link reads its content'

  cat >"$CS_WORK/places.yml" <<'YAML'
places:
  - from: keep.txt
    to: .config/keep.txt
YAML
  cs_publish two
  local tip2=$CS_TIP

  cs_prod_run --json
  assert_eq '78' "$CS_PROD_RC" "an unapproved withdrawal is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'withdrawal' "$(cs_file_get "$CS_PROD_JSON" id)" 'the unapproved withdrawal error is named'
  assert_contains 'withdrawal not approved' "$(cs_file_get "$CS_PROD_JSON" text)" 'the unapproved withdrawal names the missing approval'
  assert_eq "$tip1" "$(readlink "$current")" 'the unapproved withdrawal keeps the old delivery'
  [[ -L "$CS_PROD/agent-home/.config/gone.txt" ]] || fail 'the unapproved withdrawal removed the gone link'
  [[ -L "$CS_PROD/agent-home/.config/keep.txt" ]] || fail 'the unapproved withdrawal removed the keep link'
  [[ ! -e "$CS_PROD/config/$tip2" ]] || fail 'the unapproved withdrawal stored a commit'
  [[ ! -e "$CS_PROD_OWNER/withdrawal-approval.json" ]] || fail 'the refused withdrawal wrote an approval'

  cs_prod_run --check --json
  assert_eq '0' "$CS_PROD_RC" "the withdrawal plan previews: $CS_PROD_OUT"
  cs_save_prod_out
  local plan
  plan=$(cs_file_get "$CS_PROD_JSON" withdrawal.plan_id)
  [[ $plan =~ ^[0-9a-f]{64}$ ]] || fail "the withdrawal plan id is not 64 hex: [$plan]"
  assert_eq '["place:.config/gone.txt"]' "$(cs_file_get "$CS_PROD_JSON" withdrawal.removals)" 'the preview names the exact removed placement'
  assert_eq "$tip2" "$(cs_file_get "$CS_PROD_JSON" commit)" 'the preview names the candidate commit'
  assert_eq "$tip1" "$(readlink "$current")" 'the withdrawal preview keeps the old delivery'
  [[ -L "$CS_PROD/agent-home/.config/gone.txt" ]] || fail 'the withdrawal preview removed the gone link'
  [[ ! -e "$CS_PROD_OWNER/withdrawal-approval.json" ]] || fail 'the withdrawal preview wrote an approval'

  local wrong=0000000000000000000000000000000000000000000000000000000000000000
  local busy=0
  /usr/bin/ruby -e '
    File.open(ARGV.shift, "r+") do |lock|
      lock.flock(File::LOCK_EX | File::LOCK_NB) or abort "cannot hold sync lock"
      system(*ARGV)
      exit $?.exitstatus
    end
  ' "$CS_PROD_OWNER/sync.lock" "$UG_REPO_ROOT/core/bin/ug-setup" --config "$CS_PROD_CONFIG" \
    --approve-withdrawal "$plan" 2>"$CS_PROD_SETUP_ERR" || busy=$?
  assert_eq 75 "$busy" 'a busy withdrawal preview remains retryable'
  assert_contains 'sync already running' "$(<"$CS_PROD_SETUP_ERR")" 'busy approval reports the lock'
  [[ ! -e "$CS_PROD_OWNER/withdrawal-approval.json" ]] || fail 'busy preview wrote an approval'
  [[ $plan != "$wrong" ]] || fail 'the withdrawal plan id is all zeros'
  cs_prod_setup --approve-withdrawal "$wrong"
  assert_eq '78' "$CS_PROD_SETUP_RC" "a wrong withdrawal plan is refused: $CS_PROD_SETUP_OUT $CS_PROD_SETUP_ERR"
  assert_contains 'withdrawal not approved' "$(<"$CS_PROD_SETUP_ERR")" 'the wrong withdrawal plan is named'
  [[ ! -e "$CS_PROD_OWNER/withdrawal-approval.json" ]] || fail 'a wrong withdrawal plan wrote an approval'
  assert_eq "$tip1" "$(readlink "$current")" 'a wrong withdrawal plan keeps the old delivery'

  cs_prod_setup --approve-withdrawal "$plan"
  assert_eq '0' "$CS_PROD_SETUP_RC" "production ug-setup records the approval: $CS_PROD_SETUP_OUT $CS_PROD_SETUP_ERR"
  assert_contains "withdrawal approved: $plan" "$CS_PROD_SETUP_OUT" 'ug-setup prints the recorded plan'
  local approval=$CS_PROD_OWNER/withdrawal-approval.json
  [[ -f $approval && ! -L $approval ]] || fail 'ug-setup did not write the withdrawal approval'
  assert_eq '600' "$(stat -f '%Lp' "$approval")" 'the withdrawal approval is owner only'
  assert_eq "$plan" "$(cs_file_get "$approval" plan_id)" 'the approval records the previewed plan'
  assert_eq "$tip1" "$(readlink "$current")" 'approval alone changes no delivery'
  [[ -L "$CS_PROD/agent-home/.config/gone.txt" ]] || fail 'approval alone removed the gone link'

  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "the approved withdrawal delivers: $CS_PROD_OUT"
  assert_eq "$tip2" "$(readlink "$current")" 'the approved withdrawal switches current to the candidate'
  [[ ! -e "$CS_PROD/config/current/gone.txt" && ! -L "$CS_PROD/config/current/gone.txt" ]] || fail 'the withdrawn file remains in the active commit'
  assert_eq 'keep' "$(<"$CS_PROD/config/current/keep.txt")" 'the unrelated file remains in the active commit'
  [[ -f "$CS_PROD/config/$tip1/gone.txt" ]] || fail 'the old delivery and data were deleted'
  [[ -L "$CS_PROD/agent-home/.config/keep.txt" ]] || fail 'the unrelated link was removed'
  [[ ! -e "$CS_PROD/agent-home/.config/gone.txt" && ! -L "$CS_PROD/agent-home/.config/gone.txt" ]] || fail 'the withdrawn link remains in the agent home'
  assert_eq 'keep' "$(<"$CS_PROD/agent-home/.config/keep.txt")" 'the remaining link still reads its content'
  [[ ! -e "$approval" ]] || fail 'the committed withdrawal did not consume the approval'
}

t_41_22() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: item.txt' '    to: .config/item.txt' >"$CS_WORK/places.yml"
  printf '%s' 'good' >"$CS_WORK/item.txt"
  cs_publish one
  cs_clone_source
  cs_request preview "$CS_CLONE" main "$CS_DATA" nil
  cs_run
  assert_eq '' "$(cs_error_field code)" 'a local source that places a link previews'
  assert_eq "$CS_TIP" "$(cs_preview_field commit)" 'the preview names the commit'
  assert_eq '[".config/item.txt"]' "$(cs_preview_field placed)" 'the preview names the linked item'
}

t_41_23() {
  cs_fixture
  printf '%s\n' 'places:' '  - from: keep.txt' '  - from: gone.txt' >"$CS_WORK/places.yml"
  printf '%s' 'keep' >"$CS_WORK/keep.txt"
  printf '%s' 'gone' >"$CS_WORK/gone.txt"
  cs_publish one
  cs_prod_install
  cs_prod_config "file://${CS_REMOTE#file://}" main
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "the first delivery succeeds: $CS_PROD_OUT"
  printf '%s\n' 'places:' '  - from: keep.txt' >"$CS_WORK/places.yml"
  cs_publish two
  cs_prod_run --check --json
  cs_save_prod_out
  local plan tree=$CS_BASE/tree/core approval=$CS_PROD_OWNER/withdrawal-approval.json rc=0
  plan=$(cs_file_get "$CS_PROD_JSON" withdrawal.plan_id)

  mkdir -p "$tree" || fail 'cannot make the unpacked source tree'
  mv "$CS_PROD/bin" "$CS_PROD/lib" "$tree/" || fail 'cannot take the installed sync back'
  "$tree/bin/ug-setup" --config "$CS_PROD_CONFIG" --approve-withdrawal "${plan//[0-9a-f]/0}" \
    >/dev/null 2>"$CS_PROD_SETUP_ERR" || rc=$?
  assert_eq '78' "$rc" 'a wrong plan is refused without an installed sync'
  [[ ! -e $approval ]] || fail 'the wrong plan wrote an approval'
  rc=0
  "$tree/bin/ug-setup" --config "$CS_PROD_CONFIG" --approve-withdrawal "$plan" \
    >/dev/null 2>"$CS_PROD_SETUP_ERR" || rc=$?
  assert_eq '0' "$rc" "the approval works without an installed sync: $(<"$CS_PROD_SETUP_ERR")"
  assert_eq "$plan" "$(cs_file_get "$approval" plan_id)" 'the approval records the previewed plan'
}

t_41_20() {
  cs_fixture
  local blob inner tree commit
  blob=$(printf 'same\n' | cs_git -C "$CS_WORK" hash-object -w --stdin) ||
    fail 'cannot write the collision blob'
  inner=$(printf '100644 blob %s\trun\n' "$blob" | cs_git -C "$CS_WORK" mktree) ||
    fail 'cannot make the collision subfolder'
  tree=$(printf '040000 tree %s\tBin\n100644 blob %s\tTools.yml\n100644 blob %s\tbin\n100644 blob %s\tcafe\314\201.txt\n100644 blob %s\tcaf\303\251.txt\n100644 blob %s\ttools.yml\n' \
    "$inner" "$blob" "$blob" "$blob" "$blob" "$blob" | cs_git -C "$CS_WORK" mktree) ||
    fail 'cannot make the collision tree'
  commit=$(cs_git -C "$CS_WORK" commit-tree "$tree" -m collision) ||
    fail 'cannot make the collision commit'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" "$commit:refs/heads/collision" ||
    fail 'cannot push the collision commit'
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" collision
  cs_prod_run --json
  assert_eq '77' "$CS_PROD_RC" "colliding names are refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq 'source-unsafe' "$(cs_file_get "$CS_PROD_JSON" id)" 'collisions keep the source-unsafe error id'
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'a colliding source was delivered'
  [[ ! -e "$CS_PROD/agent-home" ]] || fail 'a colliding source created agent files'
}

t_41_21() {
  cs_fixture
  printf '%s\n' '* text eol=crlf' '* ident' >"$CS_WORK/.gitattributes" ||
    fail 'cannot write .gitattributes'
  printf 'line1\nline2\n$Id$\n' >"$CS_WORK/bytes.txt" || fail 'cannot write filtered bytes'
  printf 'places:\n  - from: bytes.txt\n' >"$CS_WORK/places.yml" || fail 'cannot write places'
  cs_publish attributes
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cs_prod_run --json
  assert_eq '0' "$CS_PROD_RC" "a commit with text and ident attributes delivers: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$CS_TIP" "$(readlink "$current")" 'the filtered commit is the active delivery'
  printf 'line1\nline2\n$Id$\n' >"$CS_BASE/expected-blob" || fail 'cannot write expected blob bytes'
  cmp "$CS_BASE/expected-blob" "$current/bytes.txt" || fail 'eol or ident changed the delivered blob bytes'
}
