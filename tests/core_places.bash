cp_write_harness() {
  cat >"$CP_T/harness.rb" <<'RUBY'
require 'json'
require 'etc'
require 'places'
unless ENV['CP_REAL_LINKS'] == '1'
module UG
  class Links
    def initialize(config)
      @config = config
    end
    def apply(old_links, new_links, check: false, store: nil)
      calls = ENV['CP_CALLS']
      if calls
        list = File.exist?(calls) ? JSON.parse(File.read(calls)) : []
        current = File.join(ENV.fetch('CP_STORE'), 'current')
        mode = (File.lstat(current).mode & 0o777).to_s(8) if File.symlink?(current)
        list << { 'old' => old_links, 'new' => new_links, 'check' => check ? true : false, 'current' => mode }
        File.write(calls, JSON.generate(list))
      end
      if ENV['CP_LINKS_FAIL'] == '1'
        raise UG::Error.new(69, 'links-unreachable', 'links test failure', 'retry')
      end
      if ENV['CP_LINKS_CURRENT_DIR'] == '1' && !check && calls && JSON.parse(File.read(calls)).length == 1
        Dir.mkdir(ENV['CP_CURRENT_DIR'])
      end
      return [] if check
      ENV['CP_LINKS_MOVED'].to_s.split(',').sort.uniq
    end
  end
end
end
root, store, data, src, commit, check, key_dir = ARGV
origin = File.join(root, 'origin')
Dir.mkdir(origin) unless File.exist?(origin)
me = Etc.getpwuid(Process.uid).name
agent = ENV['CP_AGENT'].to_s.empty? ? me : ENV['CP_AGENT']
config = { 'account' => { 'name' => agent, 'owner' => me, 'folder' => root, 'login_keys' => [File.join(root, 'id_test.pub')] }, 'source' => origin, 'branch' => 'next' }
config['key_dir'] = key_dir if key_dir && !key_dir.empty?
config['secrets'] = JSON.parse(ENV['CP_SECRETS']) if ENV.key?('CP_SECRETS')
config['security_rules'] = JSON.parse(ENV['CP_RULES']) if ENV.key?('CP_RULES')
if ENV.key?('CP_GRANTS')
  config['secret_grants'] = JSON.parse(ENV['CP_GRANTS'])
elsif key_dir && !key_dir.empty? && File.directory?(key_dir)
  names = Dir.entries(key_dir).reject { |n| n == '.' || n == '..' }.sort
  unless names.empty?
    config['secret_grants'] = {}
    names.each { |n| config['secret_grants'][n] = { 'audience' => 'agent', 'access' => 'readable' } }
  end
end
begin
  if ENV['CP_MODE'] == 'source_id'
    value = UG::Places.new(config, data, store).source_id(commit)
    puts JSON.generate('source_id' => value)
  else
    places = UG::Places.new(config, data, store)
    crash_phase = ENV['CP_CRASH'].to_s
    unless crash_phase.empty?
      hook = Module.new do
        define_method(:advance_journal!) do |doc, next_phase|
          if next_phase == crash_phase
            doc['phase'] = next_phase
            write_journal(doc)
            raise Interrupt
          end
          super(doc, next_phase)
        end
      end
      places.singleton_class.prepend(hook)
    end
    if ENV['CP_FAULT'] == 'mixed_pair'
      fault = Module.new do
        define_method(:held?) { |_entry| false }
      end
      places.singleton_class.prepend(fault)
    end
    is_check = check == '1'
    if !is_check && ENV['CP_APPROVE'] != '0' && File.symlink?(File.join(store, 'current'))
      calls = ENV['CP_CALLS']
      saved = calls && File.exist?(calls) ? File.read(calls) : nil
      preview = begin
        places.deliver(src, commit, check: true)
      rescue UG::Error
        nil
      end
      if calls
        if saved
          File.write(calls, saved)
        elsif File.exist?(calls)
          File.unlink(calls)
        end
      end
      w = preview.is_a?(Hash) ? preview['withdrawal'] : nil
      if w.is_a?(Hash) && w['removals'].is_a?(Array) && !w['removals'].empty? &&
         w['dependents'].is_a?(Array) && w['dependents'].empty?
        UG::Places.write_approval(data, w)
      end
    end
    result = places.deliver(src, commit, check: is_check)
    puts JSON.generate(result)
  end
rescue Interrupt
  puts JSON.generate('crash' => ENV['CP_CRASH'].to_s)
rescue UG::Error => e
  puts JSON.generate('error' => { 'code' => e.code, 'id' => e.id, 'message' => e.message, 'action' => e.action })
end
RUBY
}

cp_fixture() {
  ug_mktemp_dir
  CP_T=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the placement fixture root'
  CP_ROOT=$CP_T/root
  CP_STORE=$CP_ROOT/config
  CP_DATA=$CP_ROOT/owner
  CP_SRC=$CP_T/src
  CP_SRC2=$CP_T/src2
  CP_SRC3=$CP_T/src3
  CP_KEYS=$CP_T/keys
  CP_OUT=$CP_T/out.json
  CP_CALLS=$CP_T/calls.json
  CP_COMMIT=0123456789abcdef0123456789abcdef01234567
  CP_COMMIT2=89abcdef0123456789abcdef0123456789abcdef
  CP_COMMIT3=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  CP_COMMIT4=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  CP_ME=$(id -un)
  mkdir -p "$CP_ROOT" "$CP_STORE" "$CP_DATA" "$CP_SRC" "$CP_SRC2" "$CP_SRC3" "$CP_KEYS" "$CP_ROOT/origin" || fail 'cannot make fixture folders'
  chmod 755 "$CP_ROOT" "$CP_STORE"
  chmod 700 "$CP_DATA" "$CP_KEYS"
  cp_write_harness
  export CP_CALLS CP_STORE
}

cp_tools() {
  local a b
  a=$(printf '%064d' 0 | tr '0' 'a')
  b=$(printf '%064d' 0 | tr '0' 'b')
  printf 'format: 1\ntools:\n  - name: alpha\n    version: "1.0"\n    url: https://example.invalid/alpha\n    sha256: %s\n  - name: beta\n    version: "1.0"\n    url: https://example.invalid/beta\n    sha256: %s\n' "$a" "$b" >"$CP_SRC/tools.yml"
}

cp_run() {
  local check=${1:-0} keydir=${2:-} src=${3:-$CP_SRC} commit=${4-$CP_COMMIT}
  : >"$CP_OUT"
  rm -f "$CP_CALLS"
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$CP_T/harness.rb" \
    "$CP_ROOT" "$CP_STORE" "$CP_DATA" "$src" "$commit" "$check" "$keydir" \
    >"$CP_OUT" 2>"$CP_T/err" || fail "places helper crashed: $(<"$CP_T/err")"
}

cp_list() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print Array(d[ARGV[1]]).join("|")' "$CP_OUT" "$1"
}

cp_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); v=d[ARGV[1]]; print v.nil? ? "" : v.to_s' "$CP_OUT" "$1"
}

cp_safe() {
  local body
  body=$(<"$CP_OUT")
  [[ $body != *"$CP_T"* ]] || fail 'output leaked a private path'
}

cp_ok() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort("error: "+d["error"].inspect) if d.key?("error")' "$CP_OUT" ||
    fail "expected success: $(<"$CP_OUT")"
  cp_safe
}

cp_err() {
  local code
  code=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d.fetch("error",{})["code"].to_s' "$CP_OUT")
  assert_eq "$1" "$code" "$2"
  cp_safe
}

cp_calls() {
  /usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0])).length' "$CP_CALLS"
}

cp_call_field() {
  /usr/bin/ruby -rjson -e 'l=JSON.parse(File.read(ARGV[0])); print l[ARGV[1].to_i][ARGV[2]].to_s' "$CP_CALLS" "$1" "$2"
}

cp_map() {
  /usr/bin/ruby -rjson -e 'l=JSON.parse(File.read(ARGV[0])); v=l[ARGV[1].to_i][ARGV[2]]; print v.keys.sort.map{|k| k+">"+v[k]}.join("|")' "$CP_CALLS" "$1" "$2"
}

cp_target() {
  /usr/bin/ruby -rjson -e 'l=JSON.parse(File.read(ARGV[0])); print l[0]["new"][ARGV[1]].to_s' "$CP_CALLS" "$1"
}

cp_err_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print((d["error"] || {})[ARGV[1]].to_s)' "$CP_OUT" "$1"
}

cp_withdrawal_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); w=d["withdrawal"]||{}; v=w[ARGV[1]]; print(v.is_a?(Array) ? v.join(",") : v.to_s)' "$CP_OUT" "$1"
}

cp_crashed() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["crash"].to_s' "$CP_OUT"
}

cp_save_approval() {
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson -e '
    data, out = ARGV
    doc = JSON.parse(File.read(out))
    UG::Places.write_approval(data, doc.fetch("withdrawal"))
  ' "$CP_DATA" "$CP_OUT" || fail 'cannot write approval'
}


t_42_1() {
  cp_fixture
  printf 'rules\n' >"$CP_SRC/AGENTS.md"
  printf 'tern\n' >"$CP_SRC/t.json"
  mkdir -p "$CP_SRC/skills/demo" "$CP_SRC/bin"
  printf 'skill\n' >"$CP_SRC/skills/demo/SKILL.md"
  printf '#!/bin/sh\n' >"$CP_SRC/bin/run"
  chmod 755 "$CP_SRC/bin/run"
  cat >"$CP_SRC/places.yml" <<'YAML'
places:
  - from: AGENTS.md
    to: .agents/AGENTS.md
  - from: skills
  - from: bin/run
    to: .local/bin/run
  - from: AGENTS.md
    to: .omp/agent/AGENTS.md
  - from: t.json
    to: Library/Application Support/Tern/settings.json
YAML
  cp_run 0
  cp_ok
  assert_eq '.agents/AGENTS.md|.local/bin/run|.omp/agent/AGENTS.md|Library/Application Support/Tern/settings.json|skills' "$(cp_list placed)" 'placed names are relative names for the owner'
  assert_eq '' "$(cp_list held)" 'nothing is held'
  assert_eq '' "$(cp_list moved)" 'moved holds only backups'
  assert_eq 444 "$(stat -f '%Lp' "$CP_STORE/$CP_COMMIT/AGENTS.md")" 'store file is read only'
  assert_eq 555 "$(stat -f '%Lp' "$CP_STORE/$CP_COMMIT/bin/run")" 'executable stays executable and read only'
  assert_eq 755 "$(stat -f '%Lp' "$CP_STORE/$CP_COMMIT/skills")" 'store folder is readable'
  assert_eq rules "$(<"$CP_STORE/$CP_COMMIT/AGENTS.md")" 'store holds the source bytes'
  assert_eq skill "$(<"$CP_STORE/$CP_COMMIT/skills/demo/SKILL.md")" 'store copies children'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'current is a relative link to the commit'
  assert_eq 600 "$(stat -f '%Lp' "$CP_DATA/places/$CP_COMMIT.json")" 'manifest is private'
  assert_eq 1 "$(cp_calls)" 'links applied once'
  assert_eq false "$(cp_call_field 0 check)" 'apply is not check mode'
  assert_eq '' "$(cp_map 0 old)" 'first apply has no old links'
  assert_eq ".agents/AGENTS.md>$CP_STORE/current/AGENTS.md|.local/bin/run>$CP_STORE/current/bin/run|.omp/agent/AGENTS.md>$CP_STORE/current/AGENTS.md|Library/Application Support/Tern/settings.json>$CP_STORE/current/t.json" \
    "$(cp_map 0 new)" 'apply receives absolute store paths through current'
}

t_42_2() {
  cp_fixture
  printf 'a1\n' >"$CP_SRC/a.txt"
  printf 'b1\n' >"$CP_SRC/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: b.txt\n    to: .config/b.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'a2\n' >"$CP_SRC2/a.txt"
  printf 'c1\n' >"$CP_SRC2/c.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: c.txt\n    to: .config/c.txt\n' >"$CP_SRC2/places.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq '.config/a.txt|.config/c.txt' "$(cp_list placed)" 'second commit places its entries'
  assert_eq '' "$(cp_list moved)" 'moved holds only backups'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'current moves to the second commit'
  assert_eq a2 "$(<"$CP_STORE/$CP_COMMIT2/a.txt")" 'new commit holds the new bytes'
  [[ -d $CP_STORE/$CP_COMMIT ]] || fail 'previous commit folder stays'
  assert_eq ".config/a.txt>$CP_STORE/current/a.txt|.config/b.txt>$CP_STORE/current/b.txt" "$(cp_map 0 old)" 'old map comes from the previous manifest'
  assert_eq ".config/a.txt>$CP_STORE/current/a.txt|.config/c.txt>$CP_STORE/current/c.txt" "$(cp_map 0 new)" 'new map has the new entries'
  assert_eq "$CP_COMMIT2" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["commit"]' "$CP_DATA/places/$CP_COMMIT2.json")" 'manifest names its commit'
}

t_42_3() {
  cp_fixture
  printf 'x\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'readme\n' >"$CP_SRC2/readme.txt"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq '' "$(cp_list placed)" 'no places means nothing is placed'
  assert_eq '' "$(cp_list moved)" 'moved holds only backups'
  assert_eq '' "$(cp_map 0 new)" 'desired links are empty'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'current moves to the commit without places'
  [[ -d $CP_STORE/$CP_COMMIT ]] || fail 'old commit folder is kept'
  assert_eq '' "$(ls -A "$CP_STORE/$CP_COMMIT2")" 'commit folder without places is empty'
}

t_42_4() {
  cp_fixture
  printf 'v1\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  ( umask 077; cp_run 0 )
  cp_ok
  assert_eq 755 "$(stat -f '%Lp' "$CP_STORE/current")" 'current link is readable under umask 077'
  local before_manifest before_tree
  before_manifest=$(<"$CP_DATA/places/$CP_COMMIT.json")
  chmod -h 700 "$CP_STORE/current" || fail 'cannot lower the current link mode'
  before_tree=$(tree_digest "$CP_ROOT")
  printf 'v1\n' >"$CP_SRC2/a.txt"
  printf 'n\n' >"$CP_SRC2/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: b.txt\n    to: .config/b.txt\n' >"$CP_SRC2/places.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq '.config/a.txt|.config/b.txt' "$(cp_list placed)" 'check plans placed names'
  assert_eq '' "$(cp_list moved)" 'check has no backups to report'
  assert_eq true "$(cp_call_field 0 check)" 'check passes check true to Links'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'check keeps current'
  assert_eq 700 "$(stat -f '%Lp' "$CP_STORE/current")" 'check leaves the current link mode unchanged'
  [[ ! -e $CP_STORE/$CP_COMMIT2 ]] || fail 'check made no commit folder'
  [[ ! -e $CP_DATA/places/$CP_COMMIT2.json ]] || fail 'check made no manifest'
  assert_eq "$before_manifest" "$(<"$CP_DATA/places/$CP_COMMIT.json")" 'check leaves the manifest'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'check changes nothing under the owner and store folders'
  ( export CP_REAL_LINKS=1; export CP_AGENT=zz_other_agent; cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2" )
  cp_ok
  assert_eq '.config/a.txt|.config/b.txt' "$(cp_list placed)" 'real Links check plans placed names'
  assert_eq '' "$(cp_list moved)" 'real Links check reports no moved backups'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'real Links check changes nothing'
  ( umask 077; cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2" )
  cp_ok
  assert_eq 755 "$(stat -f '%Lp' "$CP_STORE/current")" 'delivery repairs the current link mode under umask 077'
  assert_eq 755 "$(cp_call_field 0 current)" 'the receiver sees the readable current link'
}

t_42_5() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'b\n' >"$CP_SRC/b.txt"
  mkdir -p "$CP_SRC/skills/sub"
  printf 's\n' >"$CP_SRC/skills/sub/x"
  printf 'bogus: 1\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'unknown top field'
  printf 'places:\n  - from: a.txt\n    extra: 1\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'unknown entry field'
  printf 'places:\n  - from: /etc/passwd\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'absolute from'
  printf 'places:\n  - from: a.txt\n    to: ../x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'dotdot to'
  assert_contains 'to must be a plain relative path' "$(cp_err_field message)" 'the escape message names the path rule'
  assert_contains 'correct places.yml' "$(cp_err_field action)" 'the escape action names the declaration'
  printf 'places:\n  - from: a.txt\n    to: .config/x\n  - from: b.txt\n    to: .config/x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'duplicate to'
  printf 'places:\n  - from: a.txt\n    to: .config/x\n  - from: b.txt\n    to: .config/x/y\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'nested to'
  printf 'places:\n  - from: a.txt\n    to: .config/X\n  - from: b.txt\n    to: .config/x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'case variant to'
  printf 'places:\n  - from: skills\n  - from: skills/sub\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'overlapping from'
  printf 'places:\n  - from: a.txt\n  - from: A.txt\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'case variant from'
  printf 'places:\n  - from: a.txt\n    to: .config/x\n    requires_tool: x@latest\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'unexact requires_tool'
  printf 'places:\n  - from: a.txt\n    to: .config/x\n    requires_tool: x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'bare requires_tool without tools'
  printf 'places:\n  - from: a.txt\n    to: .git/config\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'git to'
  printf 'places:\n  - from: a.txt\n    to: .ug-lock\n  - from: b.txt\n    to: .config/b\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'ug to'
  [[ ! -e $CP_STORE/current && ! -e $CP_STORE/$CP_COMMIT && ! -e $CP_DATA/places ]] || fail 'invalid manifests changed the store'
}

t_42_6() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n    prepare: {run: a.txt}\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 2 'prepare is refused'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\ntools:\n  - name: gh\n    version: 1.0\n' >"$CP_SRC/tools.yml"
  cp_run 0; cp_err 78 'an invalid tools list is refused'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d.fetch("error")["id"]=="tools-invalid")' "$CP_OUT" || fail 'invalid tools list uses tools-invalid'
  rm "$CP_SRC/tools.yml"
  printf 'format: 1\nservices:\n  - name: one\n' >"$CP_SRC/services.yml"
  cp_run 0; cp_err 78 'invalid services are refused'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d.fetch("error")["id"]=="services-invalid")' "$CP_OUT" || fail 'invalid services list uses services-invalid'
  [[ ! -e $CP_STORE/current && ! -e $CP_DATA/places && ! -e $CP_DATA/services ]] || fail 'a refused list changed the store'
  rm "$CP_SRC/services.yml"
  printf 'places:\n  - from: tool:gh/bin/gh\n    to: .config/gh\n' >"$CP_SRC/places.yml"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT2"; cp_ok
  assert_eq '' "$(cp_list placed)" 'a tool place waits for its tool'
  assert_eq '.config/gh' "$(cp_list held)" 'a missing tool holds its place'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC/tools.yml"
  printf 'format: 1\nservices: []\n' >"$CP_SRC/services.yml"
  cp_run 0; cp_ok
  assert_eq '.config/a.txt' "$(cp_list placed)" 'empty tools and services lists are accepted'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'valid manifest switched current'
}

t_42_7() {
  cp_fixture
  mkdir -p "$CP_SRC/owner" "$CP_SRC/Owner" "$CP_SRC/home/owner" "$CP_SRC/home/other"
  printf 'TOPSECRET\n' >"$CP_SRC/owner/secret.txt"
  printf 'TOPSECRET\n' >"$CP_SRC/Owner/secret.txt"
  printf 'TOPSECRET\n' >"$CP_SRC/home/owner/secret.txt"
  printf 'other\n' >"$CP_SRC/home/other/file.txt"
  printf 'owner_only:\n  - owner\nplaces:\n  - from: owner/secret.txt\n    to: .config/s\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'direct owner_only place is unsafe'
  local body
  body=$(<"$CP_OUT"); [[ $body != *TOPSECRET* ]] || fail 'owner_only content leaked to the result'
  printf 'owner_only:\n  - owner\nplaces:\n  - from: Owner/secret.txt\n    to: .config/s\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'owner_only name with other case is unsafe'
  printf 'owner_only:\n  - home/owner\nplaces:\n  - from: home\n    to: .config/h\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'owner_only item inside a placed folder is unsafe'
  printf 'owner_only:\n  - owner\nplaces:\n  - from: home/other/file.txt\n    to: .config/other\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_ok
  assert_eq '.config/other' "$(cp_list placed)" 'a sibling of owner_only is placed'
  if grep -rq TOPSECRET "$CP_STORE"; then fail 'owner_only content reached the store'; fi
}

t_42_8() {
  cp_fixture
  printf 'real\n' >"$CP_SRC/real.txt"
  ln -s real.txt "$CP_SRC/link.txt"
  printf 'places:\n  - from: link.txt\n    to: .config/x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'a symlinked from is unsafe'
  printf 'hard\n' >"$CP_SRC/h1.txt"
  ln "$CP_SRC/h1.txt" "$CP_SRC/h2.txt"
  printf 'places:\n  - from: h1.txt\n    to: .config/x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'a hard-linked from is unsafe'
  mkfifo "$CP_SRC/pipe"
  printf 'places:\n  - from: pipe\n    to: .config/x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'a special file from is unsafe'
  mkdir -p "$CP_SRC/dir"
  printf 'ok\n' >"$CP_SRC/dir/ok.txt"
  ln -s ../real.txt "$CP_SRC/dir/link.txt"
  printf 'places:\n  - from: dir\n    to: .config/d\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'a link inside a from folder is unsafe'
  [[ ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] || fail 'unsafe sources changed the store'
}

t_42_9() {
  cp_fixture
  printf 'KEYVALUE-SECRET-1\n' >"$CP_KEYS/engine"
  chmod 600 "$CP_KEYS/engine"
  printf 'kit\n' >"$CP_SRC/kit.txt"
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n  - from: kit.txt\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_ok
  assert_eq '.config/engine-key|kit.txt' "$(cp_list placed)" 'key and plain entries are placed'
  assert_eq "KEYVALUE-SECRET-1" "$(<"$CP_STORE/keys/engine")" 'key bytes are copied'
  assert_eq 600 "$(stat -f '%Lp' "$CP_STORE/keys/engine")" 'key file is owner only'
  assert_eq " 0: user:$CP_ME allow read" "$(/bin/ls -le "$CP_STORE/keys/engine" | sed '1d')" 'key grants read only to the agent account'
  assert_eq "$CP_STORE/keys/engine" "$(cp_target .config/engine-key)" 'link points at the key path in the store'
  assert_eq "$CP_STORE/keys/engine" "$(cp_map 0 new | sed 's/.*>//' | sed -n '1p')" 'map value is the keys path'
  local body
  body=$(<"$CP_OUT"); [[ $body != *KEYVALUE-SECRET-1* ]] || fail 'key value leaked to the result'
  body=$(<"$CP_DATA/places/$CP_COMMIT.json"); [[ $body != *KEYVALUE-SECRET-1* ]] || fail 'key value leaked to the manifest'
}

t_42_10() {
  cp_fixture
  printf 'k\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'places:\n  - from: key:k\n    to: .config/k\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS='{"k":{"audience":"agent","access":"readable"}}'; cp_run 0 '' "$CP_SRC" "$CP_COMMIT" )
  cp_err 78 'a key place needs key_dir'
  chmod 755 "$CP_KEYS"
  cp_run 0 "$CP_KEYS"; cp_err 77 'an open key_dir is unsafe'
  chmod 700 "$CP_KEYS"
  printf 'real\n' >"$CP_KEYS/real"
  chmod 600 "$CP_KEYS/real"
  rm "$CP_KEYS/k"
  ln -s real "$CP_KEYS/k"
  cp_run 0 "$CP_KEYS"; cp_err 77 'a symlinked key is unsafe'
  rm "$CP_KEYS/k"
  printf 'k\n' >"$CP_KEYS/k"
  chmod 644 "$CP_KEYS/k"
  cp_run 0 "$CP_KEYS"; cp_err 77 'an open key file is unsafe'
  chmod 600 "$CP_KEYS/k"
  : >"$CP_KEYS/k"
  cp_run 0 "$CP_KEYS"; cp_err 78 'an empty key is refused'
  printf 'places:\n  - from: key:../k\n    to: .config/k\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"; cp_err 78 'a key name with a slash is refused'
  [[ ! -e $CP_STORE/keys/k && ! -e $CP_STORE/current ]] || fail 'refused keys changed the store'
}

t_42_11() {
  cp_fixture
  printf 'one\n' >"$CP_KEYS/one"
  printf 'two-a\n' >"$CP_KEYS/two"
  chmod 600 "$CP_KEYS/one" "$CP_KEYS/two"
  printf 'places:\n  - from: key:one\n    to: .config/one\n  - from: key:two\n    to: .config/two\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_ok
  printf 'unlisted\n' >"$CP_KEYS/other"
  chmod 600 "$CP_KEYS/other"
  printf 'unlisted-store\n' >"$CP_STORE/keys/unlisted"
  chmod 444 "$CP_STORE/keys/unlisted"
  printf 'two-b\n' >"$CP_KEYS/two"
  printf 'places:\n  - from: key:two\n    to: .config/two\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS" "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq '.config/two' "$(cp_list placed)" 'only the kept key is placed'
  assert_eq '' "$(cp_list moved)" 'moved holds only backups'
  [[ ! -e $CP_STORE/keys/one ]] || fail 'the removed key file is gone'
  assert_eq 'two-b' "$(<"$CP_STORE/keys/two")" 'the kept key is rotated'
  assert_eq 'unlisted-store' "$(<"$CP_STORE/keys/unlisted")" 'an unlisted store file is kept'
  assert_eq 'unlisted' "$(<"$CP_KEYS/other")" 'an unlisted key_dir file is untouched'
  assert_eq '["two"]' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["keys"].inspect' "$CP_DATA/places/$CP_COMMIT2.json")" 'manifest keeps only current keys'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["drop"].inspect' "$CP_DATA/places/$CP_COMMIT2.json")" 'manifest has no pending drop'
}

t_42_12() {
  cp_fixture
  printf 'old settings\n' >"$CP_SRC/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'new settings\n' >"$CP_SRC2/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: backup@2.0\n' >"$CP_SRC2/places.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq '' "$(cp_list placed)" 'a held entry is not placed'
  assert_eq '.config/settings.yml' "$(cp_list held)" 'the held entry is reported'
  assert_eq '' "$(cp_list moved)" 'the held entry keeps its link'
  local gen2
  gen2=$(readlink "$CP_STORE/current")
  [[ $gen2 =~ ^[0-9a-f]{64}$ && $gen2 != "$CP_COMMIT2" ]] || fail 'a held snapshot uses a 64 hex generation'
  [[ ! -e $CP_STORE/$CP_COMMIT2 ]] || fail 'a held snapshot does not take the commit folder'
  assert_eq 'old settings' "$(<"$CP_STORE/$gen2/settings.yml")" 'the previous file is preserved in the held generation'
  assert_eq "$CP_COMMIT2" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CP_DATA/places/$gen2.json")" 'the held manifest keeps the real commit'
  assert_eq ".config/settings.yml>$CP_STORE/current/settings.yml" "$(cp_map 0 new)" 'the held link target is unchanged'
  mkdir -p "$CP_ROOT/tools/backup/2.0"
  ln -s 2.0 "$CP_ROOT/tools/backup/current"
  printf 'v3 settings\n' >"$CP_SRC3/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: backup@2.0\n' >"$CP_SRC3/places.yml"
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_ok
  assert_eq '.config/settings.yml' "$(cp_list placed)" 'the entry is placed when the tool version matches'
  assert_eq '' "$(cp_list held)" 'nothing is held after the tool version matches'
  assert_eq 'v3 settings' "$(<"$CP_STORE/$CP_COMMIT3/settings.yml")" 'the new file is placed after the tool version matches'
  assert_eq "$CP_COMMIT3" "$(readlink "$CP_STORE/current")" 'current moves to the real commit when the tool matches'
  [[ -d $CP_STORE/$gen2 ]] || fail 'the held generation folder stays after the switch'
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: backup\n' >"$CP_SRC3/places.yml"
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'a bare requires_tool without tools.yml is refused'
}

t_42_13() {
  cp_fixture
  printf 'K1\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'places:\n  - from: key:k\n    to: .config/k\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_ok
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["drop"]=["stale"]; File.write(p, JSON.generate(d))' "$CP_DATA/places/$CP_COMMIT.json"
  printf 'STALEKEY\n' >"$CP_STORE/keys/stale"
  chmod 444 "$CP_STORE/keys/stale"
  printf 'readme\n' >"$CP_SRC2/readme.txt"
  cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  [[ ! -e $CP_STORE/keys/k && ! -e $CP_STORE/keys/stale ]] || fail 'keys marked for drop are removed'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["keys"].inspect' "$CP_DATA/places/$CP_COMMIT2.json")" 'manifest keys are empty'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["drop"].inspect' "$CP_DATA/places/$CP_COMMIT2.json")" 'pending drop is cleared after the sweep'
}

t_42_14() {
  cp_fixture
  mkdir -p "$CP_STORE/$CP_COMMIT"
  ln -s "$CP_COMMIT" "$CP_STORE/current"
  printf 'places:\n  - from: a.txt\n' >"$CP_SRC/places.yml"
  printf 'a\n' >"$CP_SRC/a.txt"
  cp_run 0
  cp_err 78 'a missing manifest for current is fail closed'
  mkdir -p "$CP_DATA/places"
  chmod 700 "$CP_DATA/places"
  ln -s /dev/null "$CP_DATA/places/$CP_COMMIT.json"
  cp_run 0
  cp_err 77 'a symlinked manifest is unsafe'
  cp_fixture
  mkdir -p "$CP_STORE/current"
  printf 'places: []\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_err 77 'a current folder instead of a symlink is unsafe'
  rmdir "$CP_STORE/current"
  cp_run 0
  cp_ok
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a valid store works after the bad one is fixed'
}

t_42_15() {
  cp_fixture
  printf 'one\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local old untracked orphan
  old=dddddddddddddddddddddddddddddddddddddddd
  untracked=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  orphan=ffffffffffffffffffffffffffffffffffffffff
  mkdir -p "$CP_STORE/$old" "$CP_STORE/$untracked"
  printf 'old\n' >"$CP_STORE/$old/a"
  printf 'untracked\n' >"$CP_STORE/$untracked/a"
  printf 'keep\n' >"$CP_STORE/keep.txt"
  printf '{"format":1,"commit":"%s","source_id":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","links":{},"keys":[],"drop":[]}\n' "$old" >"$CP_DATA/places/$old.json"
  printf '{"format":1,"commit":"%s","source_id":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","links":{},"keys":[],"drop":[]}\n' "$orphan" >"$CP_DATA/places/$orphan.json"
  printf 'notes\n' >"$CP_DATA/places/notes.txt"
  printf 'keepkey\n' >"$CP_STORE/keys/keepkey"
  chmod 444 "$CP_STORE/keys/keepkey"
  touch -t 202001010000 "$CP_STORE/$old/a" "$CP_STORE/$untracked/a" "$CP_STORE/keep.txt" \
    "$CP_DATA/places/$old.json" "$CP_DATA/places/$orphan.json" "$CP_DATA/places/notes.txt" ||
    fail 'cannot age fixture files'
  touch -t 202001010000 "$CP_STORE/$old" "$CP_STORE/$untracked" || fail 'cannot age fixture folders'
  printf 'readme\n' >"$CP_SRC2/readme.txt"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  [[ ! -e $CP_STORE/$old ]] || fail 'an old commit folder with a manifest is pruned'
  [[ ! -e $CP_DATA/places/$old.json ]] || fail 'its manifest is pruned'
  [[ ! -e $CP_DATA/places/$orphan.json ]] || fail 'an old orphan manifest is pruned'
  [[ -d $CP_STORE/$untracked ]] || fail 'a folder without a manifest is never removed'
  [[ -f $CP_STORE/keep.txt && -f $CP_DATA/places/notes.txt ]] || fail 'unlisted files are never removed'
  [[ -f $CP_STORE/keys/keepkey ]] || fail 'unlisted store keys are never removed'
  [[ -d $CP_STORE/$CP_COMMIT ]] || fail 'a recent commit folder stays'
}

t_42_16() {
  cp_fixture
  printf 'v1\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local before
  before=$(<"$CP_DATA/places/$CP_COMMIT.json")
  cp_run 0
  cp_ok
  assert_eq '.config/a.txt' "$(cp_list placed)" 'the same commit delivers again'
  assert_eq '' "$(cp_list moved)" 'unchanged links do not move'
  assert_eq "$before" "$(<"$CP_DATA/places/$CP_COMMIT.json")" 'the manifest is unchanged'
  chmod 644 "$CP_STORE/$CP_COMMIT/a.txt"
  printf 'tampered\n' >"$CP_STORE/$CP_COMMIT/a.txt"
  chmod 444 "$CP_STORE/$CP_COMMIT/a.txt"
  cp_run 0
  cp_err 78 'a commit folder with different content is refused'
  assert_eq tampered "$(<"$CP_STORE/$CP_COMMIT/a.txt")" 'the existing commit folder is not overwritten'
  assert_eq "$before" "$(<"$CP_DATA/places/$CP_COMMIT.json")" 'the manifest is not overwritten'
  rm -rf "$CP_STORE/$CP_COMMIT"
  ln -s "$CP_ROOT" "$CP_STORE/$CP_COMMIT"
  cp_run 0
  cp_err 77 'a commit path that is a link is unsafe'
}

t_42_17() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  ( export CP_LINKS_FAIL=1; cp_run 0 )
  cp_err 69 'a links failure is reported'
  [[ ! -e $CP_STORE/$CP_COMMIT && ! -e $CP_DATA/places/$CP_COMMIT.json && ! -e $CP_STORE/current ]] ||
    fail 'a links failure leaves no commit, manifest or current'
  ( export CP_LINKS_CURRENT_DIR=1; export CP_CURRENT_DIR="$CP_STORE/current"; cp_run 0 )
  cp_err 77 'a current switch failure is unsafe'
  assert_eq 2 "$(cp_calls)" 'links were applied and then rolled back'
  assert_eq ".config/a.txt>$CP_STORE/current/a.txt" "$(cp_map 0 new)" 'first call applies the new map'
  assert_eq ".config/a.txt>$CP_STORE/current/a.txt" "$(cp_map 1 old)" 'rollback call gets the new map as old'
  assert_eq '' "$(cp_map 1 new)" 'rollback call restores the old map'
  [[ ! -e $CP_STORE/$CP_COMMIT && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'rollback removes the new commit and manifest'
  rmdir "$CP_STORE/current"
  cp_run 0
  cp_ok
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a normal run works after the bad current is fixed'
}

t_42_18() {
  cp_fixture
  printf 'v1\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  assert_eq "$CP_STORE/current/a.txt" "$(cp_target .config/a.txt)" 'link value goes through current'
  printf 'v2\n' >"$CP_SRC2/a.txt"
  cp "$CP_SRC/places.yml" "$CP_SRC2/places.yml" || fail 'cannot copy places.yml'
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq '' "$(cp_list moved)" 'same link map does not move'
  assert_eq "$(cp_map 0 old)" "$(cp_map 0 new)" 'old and new maps are equal'
  assert_eq v2 "$(<"$CP_STORE/$CP_COMMIT2/a.txt")" 'content changes through current'
  printf 'v3\n' >"$CP_SRC3/a.txt"
  cp "$CP_SRC/places.yml" "$CP_SRC3/places.yml" || fail 'cannot copy places.yml'
  ( export CP_LINKS_MOVED='.config/a.txt.before-underground'; cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3" )
  cp_ok
  assert_eq '.config/a.txt.before-underground' "$(cp_list moved)" 'moved passes backups through'
  assert_eq v3 "$(<"$CP_STORE/$CP_COMMIT3/a.txt")" 'third content is placed'
}

t_42_19() {
  cp_fixture
  printf 'SECRETKEYVALUE999\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'places:\n  - from: key:k\n    to: .config/k\n  - from: missing.txt\n    to: .config/m.txt\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_err 78 'a missing from is refused'
  local body
  body=$(<"$CP_OUT"); [[ $body != *SECRETKEYVALUE999* ]] || fail 'key value leaked to an error'
  [[ ! -e $CP_STORE/keys/k && ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'a refused manifest writes no key, current or manifest'
  printf 'places: [\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_err 78 'broken YAML is refused'
}

t_42_20() {
  cp_fixture
  local lc1 lc2
  lc1="local-$(/usr/bin/ruby -e 'print "a" * 64')"
  lc2="local-$(/usr/bin/ruby -e 'print "b" * 64')"
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0 '' "$CP_SRC" "$lc1"
  cp_ok
  assert_eq "$lc1" "$(readlink "$CP_STORE/current")" 'a local source commit switches current'
  assert_eq a "$(<"$CP_STORE/$lc1/a.txt")" 'a local commit stores its file'
  assert_eq 600 "$(stat -f '%Lp' "$CP_DATA/places/$lc1.json")" 'a local commit manifest is private'
  touch -t 202001010000 "$CP_STORE/$lc1/a.txt" "$CP_DATA/places/$lc1.json" || fail 'cannot age local files'
  touch -t 202001010000 "$CP_STORE/$lc1" || fail 'cannot age local folder'
  printf 'readme\n' >"$CP_SRC2/readme.txt"
  cp_run 0 '' "$CP_SRC2" "$lc2"
  cp_ok
  assert_eq "$lc2" "$(readlink "$CP_STORE/current")" 'current moves to the second local commit'
  [[ ! -e $CP_STORE/$lc1 && ! -e $CP_DATA/places/$lc1.json ]] || fail 'an old local commit is pruned with its manifest'
}

t_42_21() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local sid
  sid=$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["source_id"].to_s' "$CP_DATA/places/$CP_COMMIT.json")
  [[ $sid =~ ^[0-9a-f]{64}$ ]] || fail 'the manifest holds a hex source id'
  ( export CP_MODE=source_id; cp_run 0 '' "$CP_SRC" "$CP_COMMIT" )
  cp_ok
  assert_eq "$sid" "$(cp_field source_id)" 'source_id reads the manifest source id'
  ( export CP_MODE=source_id; cp_run 0 '' "$CP_SRC" '' )
  cp_ok
  assert_eq '' "$(cp_field source_id)" 'source_id is nil without a current commit'
  rm "$CP_DATA/places/$CP_COMMIT.json"
  ( export CP_MODE=source_id; cp_run 0 '' "$CP_SRC" "$CP_COMMIT" )
  cp_err 78 'source_id fails closed on a missing manifest'
  printf '{"format":1,"commit":"%s","links":{},"keys":[],"drop":[]}\n' "$CP_COMMIT" >"$CP_DATA/places/$CP_COMMIT.json"
  ( export CP_MODE=source_id; cp_run 0 '' "$CP_SRC" "$CP_COMMIT" )
  cp_err 78 'source_id fails closed without a source_id field'
  printf '{"format":1,"commit":"%s","source_id":"bad","links":{},"keys":[],"drop":[]}\n' "$CP_COMMIT" >"$CP_DATA/places/$CP_COMMIT.json"
  ( export CP_MODE=source_id; cp_run 0 '' "$CP_SRC" "$CP_COMMIT" )
  cp_err 78 'source_id fails closed on an invalid source id'
}

t_42_22() {
  cp_fixture
  printf 'K\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'places:\n  - from: key:k\n    to: .config/k\n' >"$CP_SRC/places.yml"
  ( export CP_AGENT=no_such_agent_42; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a failed read grant fails closed'
  [[ ! -e $CP_STORE/keys/k && ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'a failed grant writes no key, current or manifest'
  assert_eq 2 "$(cp_calls)" 'links roll back after the grant failure'
  assert_eq '' "$(ls -A "$CP_STORE/keys")" 'no temporary key file is left behind'
}

t_42_23() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .GIT/hooks/post-checkout\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a case-variant git to path is refused'
  printf 'places:\n  - from: a.txt\n    to: .UG-lock\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a case-variant ug to path is refused'
  mkdir -p "$CP_SRC/dir/.GIT"
  printf 'x\n' >"$CP_SRC/dir/.GIT/config"
  printf 'places:\n  - from: dir\n    to: .config/d\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'a source tree with a case-variant git folder is refused'
  mkdir -p "$CP_SRC/other"
  printf 'x\n' >"$CP_SRC/other/.Ug-private"
  printf 'places:\n  - from: other\n    to: .config/o\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 77 'a source tree with a case-variant ug name is refused'
  /usr/bin/ruby -e 'd=ARGV[0]; s=File.join(d, "cafe\u0301"); Dir.mkdir(s); File.write(File.join(s, "secret"), "x"); File.write(File.join(d, "places.yml"), "owner_only:\n  - \"" + "caf\u00e9" + "\"\nplaces:\n  - from: \"" + "cafe\u0301/secret" + "\"\n    to: .config/s\n")' "$CP_SRC"
  cp_run 0; cp_err 77 'a normalization-variant owner_only path is refused'
  printf 'K\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'places:\n  - from: key:K\n    to: .config/k1\n  - from: key:k\n    to: .config/k2\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"; cp_err 78 'key names differing only by case are refused'
  [[ ! -e $CP_STORE/current ]] || fail 'case and normalization refusals changed current'
}

t_42_24() {
  cp_fixture
  mkdir -p "$CP_SRC/a" "$CP_SRC/a-b" "$CP_SRC/a/c"
  printf '1\n' >"$CP_SRC/a/f"
  printf '2\n' >"$CP_SRC/a-b/f"
  printf '3\n' >"$CP_SRC/a/c/f"
  printf 'places:\n  - from: a\n  - from: a-b\n  - from: a/c\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'non-adjacent from overlap is refused'
  cp_run 1; cp_err 78 'check mode refuses non-adjacent from overlap'
  printf 'places:\n  - from: a/c\n  - from: a\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'reversed from overlap is refused'
  cp_run 1; cp_err 78 'check mode refuses reversed from overlap'
  printf 'x\n' >"$CP_SRC/x"
  printf 'y\n' >"$CP_SRC/y"
  printf 'z\n' >"$CP_SRC/z"
  printf 'places:\n  - from: x\n    to: .config/a\n  - from: y\n    to: .config/a-b\n  - from: z\n    to: .config/a/c\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'non-adjacent to overlap is refused'
  cp_run 1; cp_err 78 'check mode refuses non-adjacent to overlap'
  printf 'places:\n  - from: x\n    to: .config/a/c\n  - from: y\n    to: .config/a\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'reversed to overlap is refused'
  cp_run 1; cp_err 78 'check mode refuses reversed to overlap'
  [[ ! -e $CP_STORE/current ]] || fail 'overlap refusals changed current'
}

t_42_25() {
  cp_fixture
  printf 'old\n' >"$CP_SRC/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/old.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'places:\n  - from: settings.yml\n    to: .config/new.yml\n    requires_tool: backup@2.0\n' >"$CP_SRC/places.yml"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq '' "$(cp_list placed)" 'held rename is not placed'
  assert_eq '.config/new.yml' "$(cp_list held)" 'held rename is reported by its new target'
  assert_eq '' "$(cp_list moved)" 'held rename moves nothing aside'
  assert_eq ".config/old.yml>$CP_STORE/current/settings.yml" "$(cp_map 0 new)" 'the previous link stays'
  local gen2 gen3
  gen2=$(readlink "$CP_STORE/current")
  [[ $gen2 =~ ^[0-9a-f]{64}$ && $gen2 != "$CP_COMMIT2" ]] || fail 'a held rename uses a generation'
  assert_eq old "$(<"$CP_STORE/$gen2/settings.yml")" 'the previous content is kept in the held generation'
  assert_eq "$CP_COMMIT2" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CP_DATA/places/$gen2.json")" 'the held rename manifest keeps the real commit'
  assert_eq 'path settings.yml .config/old.yml' "$(/usr/bin/ruby -rjson -e 'p=JSON.parse(File.read(ARGV[0]))["placements"][0]; print [p["kind"],p["store"],p["to"]].join(" ")' "$CP_DATA/places/$gen2.json")" 'manifest records the preserved placement'
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT3"
  cp_ok
  gen3=$(readlink "$CP_STORE/current")
  [[ $gen3 =~ ^[0-9a-f]{64}$ && $gen3 != "$CP_COMMIT2" && $gen3 != "$gen2" ]] || fail 'a second held commit uses a new generation'
  assert_eq ".config/old.yml>$CP_STORE/current/settings.yml" "$(cp_map 0 new)" 'the previous link stays on a second held commit'
  assert_eq old "$(<"$CP_STORE/$gen3/settings.yml")" 'the previous content stays on a second held commit'
  [[ -d $CP_STORE/$gen2 ]] || fail 'the first held generation stays'
  mkdir -p "$CP_ROOT/tools/backup/2.0"
  ln -s 2.0 "$CP_ROOT/tools/backup/current"
  printf 'new\n' >"$CP_SRC/settings.yml"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT4"
  cp_ok
  assert_eq '.config/new.yml' "$(cp_list placed)" 'the renamed target is placed when the tool matches'
  assert_eq '' "$(cp_list held)" 'nothing is held after the tool matches'
  assert_eq ".config/new.yml>$CP_STORE/current/settings.yml" "$(cp_map 0 new)" 'only the new target is linked'
  assert_eq new "$(<"$CP_STORE/$CP_COMMIT4/settings.yml")" 'new content is placed after the tool matches'
}

t_42_26() {
  cp_fixture
  printf 'old\n' >"$CP_SRC/old.yml"
  printf 'places:\n  - from: old.yml\n    to: .config/x.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'new\n' >"$CP_SRC/new.yml"
  printf 'places:\n  - from: new.yml\n    to: .config/x.yml\n    requires_tool: backup@2.0\n' >"$CP_SRC/places.yml"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq '.config/x.yml' "$(cp_list held)" 'the held entry is reported'
  assert_eq ".config/x.yml>$CP_STORE/current/old.yml" "$(cp_map 0 new)" 'the previous link and content path stay'
  local gen2
  gen2=$(readlink "$CP_STORE/current")
  [[ $gen2 =~ ^[0-9a-f]{64}$ && $gen2 != "$CP_COMMIT2" ]] || fail 'a held rename uses a generation'
  assert_eq old "$(<"$CP_STORE/$gen2/old.yml")" 'the previous file is kept under its old store path'
  [[ ! -e $CP_STORE/$gen2/new.yml ]] || fail 'the held new source is not copied'
  printf 'other\n' >"$CP_SRC/other.yml"
  printf 'places:\n  - from: other.yml\n    to: .config/other.yml\n    requires_tool: backup@2.0\n' >"$CP_SRC/places.yml"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT3"
  cp_err 78 'an ambiguous held rename is refused'
  assert_eq "$gen2" "$(readlink "$CP_STORE/current")" 'an ambiguous refusal keeps current'
  [[ ! -e $CP_DATA/places/$CP_COMMIT3.json && ! -e $CP_STORE/$CP_COMMIT3 ]] || fail 'an ambiguous refusal writes nothing'
  assert_eq old "$(<"$CP_STORE/current/old.yml")" 'the previous content stays reachable through current'
}

t_42_27() {
  cp_fixture
  printf 'K1\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'places:\n  - from: key:k\n    to: .config/k\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_ok
  printf 'K2\n' >"$CP_KEYS/k"
  printf 'places:\n  - from: key:k\n    to: .config/kk\n    requires_tool: backup@2.0\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS" "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq '.config/kk' "$(cp_list held)" 'the held key rename is reported'
  assert_eq ".config/k>$CP_STORE/keys/k" "$(cp_map 0 new)" 'the previous key link stays'
  assert_eq K1 "$(<"$CP_STORE/keys/k")" 'the previous key stays until the tool matches'
  mkdir -p "$CP_ROOT/tools/backup/2.0"
  ln -s 2.0 "$CP_ROOT/tools/backup/current"
  cp_run 0 "$CP_KEYS" "$CP_SRC" "$CP_COMMIT3"
  cp_ok
  assert_eq '.config/kk' "$(cp_list placed)" 'the renamed key target is placed'
  assert_eq ".config/kk>$CP_STORE/keys/k" "$(cp_map 0 new)" 'the key link moves to the new target'
  assert_eq K2 "$(<"$CP_STORE/keys/k")" 'the key content rotates when the tool matches'
}

t_42_28() {
  cp_fixture
  printf 'old\n' >"$CP_SRC/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/one.yml\n  - from: settings.yml\n    to: .config/two.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  assert_eq '.config/one.yml|.config/two.yml' "$(cp_list placed)" 'one source is placed to two targets'
  printf 'places:\n  - from: settings.yml\n    to: .config/one.yml\n    requires_tool: backup@2.0\n  - from: settings.yml\n    to: .config/two.yml\n    requires_tool: backup@2.0\n' >"$CP_SRC/places.yml"
  cp_run 0 '' "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq '' "$(cp_list placed)" 'the held multi-target source is not placed'
  assert_eq '.config/one.yml|.config/two.yml' "$(cp_list held)" 'both held targets are reported'
  assert_eq ".config/one.yml>$CP_STORE/current/settings.yml|.config/two.yml>$CP_STORE/current/settings.yml" "$(cp_map 0 new)" 'both previous links stay'
  local gen2
  gen2=$(readlink "$CP_STORE/current")
  [[ $gen2 =~ ^[0-9a-f]{64}$ && $gen2 != "$CP_COMMIT2" ]] || fail 'a held multi-target source uses a generation'
  assert_eq old "$(<"$CP_STORE/$gen2/settings.yml")" 'the previous content is kept once'
  assert_eq 2 "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["placements"].length' "$CP_DATA/places/$gen2.json")" 'both preserved placements stay in the manifest'
  assert_eq "$CP_COMMIT2" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CP_DATA/places/$gen2.json")" 'the held manifest keeps the real commit'
}

t_42_29() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC/tools.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:other.txt"]\n    when: always\n' >"$CP_SRC/services.yml"
  cp_run 0
  cp_ok
  local cur
  cur=$(readlink "$CP_STORE/current")
  printf 'readme\n' >"$CP_SRC2/readme.txt"
  printf 'format: 1\ntools: []\n' >"$CP_SRC2/tools.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:other.txt"]\n    when: always\n' >"$CP_SRC2/services.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'place:.config/a.txt' "$(cp_withdrawal_field removals)" 'the preview lists the missing declaration removal'
  [[ $(cp_withdrawal_field plan_id) =~ ^[0-9a-f]{64}$ ]] || fail 'the preview gives a plan id'
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'missing places.yml is refused'
  assert_contains 'missing places.yml' "$(cp_err_field message)" 'the missing declaration is named'
  assert_contains 'restore places.yml or approve withdrawal' "$(cp_err_field action)" 'the missing declaration action is shown'
  assert_eq "$cur" "$(readlink "$CP_STORE/current")" 'missing declarations keep the current delivery'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC3/places.yml"
  printf 'a\n' >"$CP_SRC3/a.txt"
  printf 'format: 1\ntools: []\n' >"$CP_SRC3/tools.yml"
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'missing services.yml is refused'
  assert_contains 'missing services.yml' "$(cp_err_field message)" 'the missing services file is named'
  assert_contains 'restore services.yml or approve withdrawal' "$(cp_err_field action)" 'the services action is shown'
  assert_eq "$cur" "$(readlink "$CP_STORE/current")" 'missing services keeps the current delivery'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC3/places.yml"
  printf 'a\n' >"$CP_SRC3/a.txt"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:other.txt"]\n    when: always\n' >"$CP_SRC3/services.yml"
  rm -f "$CP_SRC3/tools.yml"
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'missing tools.yml is refused'
  assert_contains 'missing tools.yml' "$(cp_err_field message)" 'the missing tools file is named'
  assert_contains 'restore tools.yml' "$(cp_err_field action)" 'the tools action is shown'
  assert_eq "$cur" "$(readlink "$CP_STORE/current")" 'missing tools keeps the current delivery'
  unset CP_APPROVE
}

t_42_30() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'b\n' >"$CP_SRC/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: b.txt\n    to: .config/b.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'b\n' >"$CP_SRC2/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'an unapproved removed entry is refused'
  assert_contains 'withdrawal not approved' "$(cp_err_field message)" 'the unapproved removal message is named'
  assert_contains 'record explicit owner withdrawal' "$(cp_err_field action)" 'the unapproved removal action is shown'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'an unapproved removal keeps the current delivery'
  printf 'places: []\n' >"$CP_SRC2/places.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'an unapproved empty list is refused'
  assert_contains 'withdrawal not approved' "$(cp_err_field message)" 'the empty list message is named'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'an unapproved empty list keeps the current delivery'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  unset CP_APPROVE
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'place:.config/b.txt' "$(cp_withdrawal_field removals)" 'the preview names the withdrawn placement'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the preview keeps the current delivery'
  cp_save_approval
  local ap=$CP_DATA/withdrawal-approval.json
  assert_eq 600 "$(stat -f '%Lp' "$ap")" 'the approval file is owner only'
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the approved withdrawal moves current'
  assert_eq '.config/a.txt' "$(cp_list placed)" 'only the kept placement is linked'
  [[ ! -e $ap ]] || fail 'the approval is consumed by the committed transition'
  assert_eq 1 "$(cp_calls)" 'the approved withdrawal applies links once'
  unset CP_APPROVE
}

t_42_31() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'b\n' >"$CP_SRC/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: b.txt\n    to: .config/b.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  cp_save_approval
  printf 'extra\n' >"$CP_SRC2/extra.txt"
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'a stale approval is refused'
  assert_contains 'withdrawal not approved' "$(cp_err_field message)" 'the stale approval message is named'
  assert_contains 'record explicit owner withdrawal' "$(cp_err_field action)" 'the stale approval action is shown'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a stale approval keeps the current delivery'
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  cp_save_approval
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'a fresh approval delivers'
  unset CP_APPROVE
}

t_42_32() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:a.txt"]\n    when: always\n' >"$CP_SRC/services.yml"
  cp_run 0
  cp_ok
  printf 'places: []\n' >"$CP_SRC2/places.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:a.txt"]\n    when: always\n' >"$CP_SRC2/services.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'place:.config/a.txt' "$(cp_withdrawal_field removals)" 'the preview lists the withdrawn placement'
  assert_eq 'service:one' "$(cp_withdrawal_field dependents)" 'the preview lists the dependent service'
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 2 'a dependent withdrawal is refused'
  assert_contains 'dependent items remain' "$(cp_err_field message)" 'the dependent refusal names the problem'
  assert_contains 'remove dependents with owner approval' "$(cp_err_field action)" 'the dependent refusal gives the next action'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a dependent refusal keeps the current delivery'
  printf 'format: 1\nservices: []\n' >"$CP_SRC2/services.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'place:.config/a.txt,service:one' "$(cp_withdrawal_field removals)" 'the preview lists both withdrawn items'
  assert_eq '' "$(cp_withdrawal_field dependents)" 'withdrawing the service clears its dependency'
  cp_save_approval
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the approved dependent withdrawal delivers'
  unset CP_APPROVE
}

t_42_33() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:a.txt"]\n    when: always\n  - name: two\n    run: ["store:a.txt"]\n    when: always\n' >"$CP_SRC/services.yml"
  cp_run 0
  cp_ok
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  printf 'format: 1\nservices:\n  - name: two\n    run: ["store:a.txt"]\n    when: always\n' >"$CP_SRC2/services.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'service:one' "$(cp_withdrawal_field removals)" 'the preview names the withdrawn service'
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'an unapproved removed service is refused'
  assert_contains 'withdrawal not approved' "$(cp_err_field message)" 'the unapproved service message is named'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'an unapproved service removal keeps the current delivery'
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  cp_save_approval
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq two "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(File.read(ARGV[0]))["services"].map{|s| s["name"]}.join(",")' "$CP_DATA/services/$CP_COMMIT2.json")" 'the manifest keeps only the approved service set'
  unset CP_APPROVE
}

t_42_34() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'places: []\n' >"$CP_SRC2/places.yml"
  printf 'readme\n' >"$CP_SRC2/readme.txt"
  ln -s /dev/null "$CP_DATA/withdrawal-approval.json"
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'a symlinked approval is refused'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'an unsafe approval keeps the current delivery'
  rm "$CP_DATA/withdrawal-approval.json"
  printf '{"format":1}\n' >"$CP_DATA/withdrawal-approval.json"
  chmod 600 "$CP_DATA/withdrawal-approval.json"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'a malformed approval is refused'
  rm -f "$CP_DATA/withdrawal-approval.json"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'place:.config/a.txt' "$(cp_withdrawal_field removals)" 'the preview still lists the removal'
  unset CP_APPROVE
}

t_50_41() {
  cp_fixture
  printf 'one\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local old gen stale stale_gen id
  old=dddddddddddddddddddddddddddddddddddddddd
  gen=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
  stale=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
  stale_gen=ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff
  for id in "$old" "$gen" "$stale" "$stale_gen"; do
    mkdir -p "$CP_STORE/$id" "$CP_DATA/commits/$id/owner"
    chmod 700 "$CP_DATA/commits" "$CP_DATA/commits/$id" "$CP_DATA/commits/$id/owner"
    printf 'old\n' >"$CP_STORE/$id/a"
    printf '{"format":1,"commit":"%s","source_id":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","links":{},"keys":[],"drop":[]}\n' "$id" >"$CP_DATA/places/$id.json"
    printf '{"format":1,"commit":"%s","services":[]}\n' "$id" >"$CP_DATA/services/$id.json"
    printf 'secret\n' >"$CP_DATA/commits/$id/owner/secret.txt"
    chmod 600 "$CP_DATA/places/$id.json" "$CP_DATA/services/$id.json"
    chmod 400 "$CP_DATA/commits/$id/owner/secret.txt"
    touch -t 202001010000 "$CP_STORE/$id/a" "$CP_DATA/places/$id.json" "$CP_DATA/services/$id.json" \
      "$CP_DATA/commits/$id/owner/secret.txt" || fail 'cannot age commit files'
    touch -t 202001010000 "$CP_STORE/$id" "$CP_DATA/commits/$id/owner" "$CP_DATA/commits/$id" ||
      fail 'cannot age commit folders'
  done
  /usr/bin/ruby -rjson -e '
out, store, data, old, gen, commit = ARGV
doc = {
  "format" => 1, "commit" => commit,
  "jobs" => {
    "one" => {
      "commit" => old,
      "argv" => ["#{store}/#{old}/a"],
      "paths" => [File.join(data, "commits", old, "owner", "secret.txt")]
    },
    "two" => {
      "argv" => ["#{store}/#{gen}/a"],
      "paths" => [File.join(data, "commits", gen, "owner", "secret.txt")]
    }
  },
  "routes" => []
}
File.write(out, JSON.generate(doc))
' "$CP_DATA/services.applied.json" "$CP_STORE" "$CP_DATA" "$old" "$gen" "$CP_COMMIT" || fail 'cannot write applied services'
  chmod 600 "$CP_DATA/services.applied.json"
  printf 'places: []\n' >"$CP_SRC2/places.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  [[ -d $CP_STORE/$old && -f $CP_DATA/places/$old.json && -f $CP_DATA/services/$old.json && -f $CP_DATA/commits/$old/owner/secret.txt ]] ||
    fail 'an old commit referenced by an applied job keeps its store, manifests and private copy'
  [[ -d $CP_STORE/$gen && -f $CP_DATA/places/$gen.json && -f $CP_DATA/services/$gen.json && -f $CP_DATA/commits/$gen/owner/secret.txt ]] ||
    fail 'an old 64-hex generation referenced by an applied job path keeps its files'
  [[ ! -e $CP_STORE/$stale && ! -e $CP_DATA/places/$stale.json && ! -e $CP_DATA/services/$stale.json && ! -e $CP_DATA/commits/$stale ]] ||
    fail 'an unreferenced old commit and its private copy are pruned'
  [[ ! -e $CP_STORE/$stale_gen && ! -e $CP_DATA/places/$stale_gen.json && ! -e $CP_DATA/services/$stale_gen.json && ! -e $CP_DATA/commits/$stale_gen ]] ||
    fail 'an unreferenced old 64-hex generation and its private copy are pruned'
}

t_42_35() {
  cp_fixture
  printf 'helper\n' >"$CP_SRC/helper.txt"
  cp_tools
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
  - .local/state/ug-data/alpha/empty
cache:
  - .cache/ug-data/alpha/models
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions/one/two.json
  - tool: alpha
    kind: cache
    path: .cache/ug-data/alpha/models/blob
places:
  - from: helper.txt
    to: .config/helper.txt
YAML
  cp_run 0
  cp_ok
  assert_eq '.config/helper.txt' "$(cp_list placed)" 'state and cache writes are not placed'
  assert_eq '' "$(cp_list held)" 'state and cache writes are not held'
  assert_eq '' "$(cp_list moved)" 'state and cache writes move nothing'
  assert_eq ".config/helper.txt>$CP_STORE/current/helper.txt" "$(cp_map 0 new)" 'only real places become links'
  assert_eq 1 "$(cp_calls)" 'state and cache writes are not applied separately'
  assert_eq 1 "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["placements"].length' "$CP_DATA/places/$CP_COMMIT.json")" 'state and cache declarations add no placements'
  [[ ! -e $CP_ROOT/.local && ! -e $CP_ROOT/.cache ]] || fail 'state and cache declarations are not materialized'
  cp_run 1 '' "$CP_SRC" "$CP_COMMIT2"
  cp_ok
  assert_eq '.config/helper.txt' "$(cp_list placed)" 'check mode accepts state and cache writes without placing them'
  assert_eq '' "$(cp_list moved)" 'check mode moves nothing for state and cache writes'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'check mode keeps current for state and cache writes'
  [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json ]] || fail 'check mode writes nothing for state and cache writes'
}

t_42_36() {
  cp_fixture
  cp_tools
  cat >"$CP_SRC/places.yml" <<'YAML'
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions/one
YAML
  cp_run 0; cp_err 77 'a write without declarations is unsafe'
  assert_contains 'places.yml: writes[0] is outside the declared data directories' \
    "$(cp_field_path error.message)" 'undeclared write names the places.yml write'
  cp_run 1; cp_err 77 'check mode refuses a write without declarations'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions2/one
YAML
  cp_run 0; cp_err 77 'a write under a sibling prefix is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions-other/one
YAML
  cp_run 0; cp_err 77 'a write under a hyphen sibling prefix is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions/one
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions
YAML
  cp_run 0; cp_err 77 'a write above the declared directory is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: beta
    kind: state
    path: .local/state/ug-data/alpha/sessions/one
YAML
  cp_run 0; cp_err 77 'a write for another tool is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
cache:
  - .cache/ug-data/alpha/models
writes:
  - tool: alpha
    kind: state
    path: .cache/ug-data/alpha/models/one
YAML
  cp_run 0; cp_err 77 'a cache path written as state is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: cache
    path: .local/state/ug-data/alpha/sessions/one
YAML
  cp_run 0; cp_err 77 'a state path written as cache is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions/../escape
YAML
  cp_run 0; cp_err 77 'a traversal write is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: /tmp/ug-escape
YAML
  cp_run 0; cp_err 77 'an absolute write is unsafe'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/Sessions/one
YAML
  cp_run 0; cp_err 77 'a case variant write path is unsafe'
  [[ ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] || fail 'undeclared writes changed the store'
}

t_42_37() {
  cp_fixture
  printf 'live\n' >"$CP_SRC/live.txt"
  cp_tools
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: live.txt
    to: .local/state/ug-data/alpha/sessions/live
YAML
  cp_run 0; cp_err 78 'a state declaration containing a protected to is refused'
  cp_run 1; cp_err 78 'check mode refuses a protected overlap'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions/sub
places:
  - from: live.txt
    to: .local/state/ug-data/alpha/sessions
YAML
  cp_run 0; cp_err 78 'a state declaration below a protected to is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
cache:
  - .cache/ug-data/alpha/models
places:
  - from: live.txt
    to: .cache/ug-data/alpha/models/blob
YAML
  cp_run 0; cp_err 78 'a cache declaration containing a protected to is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
cache:
  - .cache/ug-data/alpha/models/sub
places:
  - from: live.txt
    to: .cache/ug-data/alpha/models
YAML
  cp_run 0; cp_err 78 'a cache declaration below a protected to is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: live.txt
    to: .local/state/ug-data/alpha/sessions
YAML
  cp_run 0; cp_err 78 'an exact protected and declared path is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: live.txt
    to: .local/state/ug-data/alpha/sessions/live
    requires_tool: backup@2.0
YAML
  cp_run 0; cp_err 78 'a held protected to is still refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: live.txt
    to: .local/state/ug-data/alpha/Sessions/live
YAML
  cp_run 0; cp_err 78 'a case variant protected overlap is refused'
  /usr/bin/ruby -e 'File.write(File.join(ARGV[0], "places.yml"), "state:\n  - \".local/state/ug-data/alpha/caf\u00e9\"\nplaces:\n  - from: live.txt\n    to: \".local/state/ug-data/alpha/cafe\u0301/live\"\n")' "$CP_SRC"
  cp_run 0; cp_err 78 'a normalization variant protected overlap is refused'
  printf 'state: nope\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a non-list state declaration is refused'
  cp_run 1; cp_err 78 'check mode refuses a bad declaration'
  printf 'cache:\n  models: x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a map cache declaration is refused'
  printf 'state:\n  - 42\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a non-string state declaration is refused'
  printf 'state:\n  - .local/state/ug-data/alpha\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a declaration at the tool root is refused'
  printf 'state:\n  - .cache/ug-data/alpha/models\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a state declaration under cache is refused'
  printf 'cache:\n  - .local/state/ug-data/alpha/sessions\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a cache declaration under state is refused'
  printf 'state:\n  - .local/state/ug-data/gamma/sessions\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a declaration for an unlisted tool is refused'
  printf 'state:\n  - .local/state/ug-data/Alpha/sessions\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a declaration for a case variant tool is refused'
  printf 'state:\n  - .local/state/ug-data/alpha/../beta/x\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a traversal state declaration is refused'
  printf 'state:\n  - /tmp/alpha/sessions\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'an absolute state declaration is refused'
  printf 'cache:\n  - .cache/ug-data/alpha/.git\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a reserved cache declaration is refused'
  printf 'state:\n  - .local/state/ug-data/alpha/sessions\n  - .local/state/ug-data/alpha/sessions\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'duplicate state declarations are refused'
  printf 'cache:\n  - .cache/ug-data/alpha/models\n  - .cache/ug-data/alpha/Models\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'case variant duplicate cache declarations are refused'
  printf 'state:\n  - .local/state/ug-data/alpha/sessions\n  - .local/state/ug-data/alpha/sessions/sub\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'nested state declarations are refused'
  printf 'cache:\n  - .cache/ug-data/alpha/models\n  - .cache/ug-data/alpha/models/sub\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'nested cache declarations are refused'
  /usr/bin/ruby -e 'File.write(File.join(ARGV[0], "places.yml"), "state:\n  - \".local/state/ug-data/alpha/caf\u00e9\"\n  - \".local/state/ug-data/alpha/cafe\u0301\"\n")' "$CP_SRC"
  cp_run 0; cp_err 78 'normalization variant duplicate declarations are refused'
  printf 'writes: nope\n' >"$CP_SRC/places.yml"
  cp_run 0; cp_err 78 'a non-list writes field is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - nope
YAML
  cp_run 0; cp_err 78 'a non-map write entry is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
YAML
  cp_run 0; cp_err 78 'a write without a path is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: .local/state/ug-data/alpha/sessions/one
    extra: 1
YAML
  cp_run 0; cp_err 78 'a write with an extra field is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: other
    path: .local/state/ug-data/alpha/sessions/one
YAML
  cp_run 0; cp_err 78 'a write with an unknown kind is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: 1
    kind: state
    path: .local/state/ug-data/alpha/sessions/one
YAML
  cp_run 0; cp_err 78 'a write with a non-string tool is refused'
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
writes:
  - tool: alpha
    kind: state
    path: 42
YAML
  cp_run 0; cp_err 78 'a write with a non-string path is refused'
  [[ ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] || fail 'bad declarations changed the store'
}

cp_writable_home() {
  CP_HOME=$CP_T/home
  mkdir -p "$CP_HOME/.local/state/ug-data/alpha/sessions" "$CP_HOME/.cache/ug-data/alpha/models" || fail 'cannot make writable home'
  chmod 755 "$CP_HOME" || fail 'cannot set writable home mode'
  chmod 755 "$CP_HOME/.local" "$CP_HOME/.local/state" "$CP_HOME/.local/state/ug-data" "$CP_HOME/.local/state/ug-data/alpha" || fail 'cannot set writable parent modes'
  chmod 700 "$CP_HOME/.local/state/ug-data/alpha/sessions" "$CP_HOME/.cache" "$CP_HOME/.cache/ug-data" "$CP_HOME/.cache/ug-data/alpha" "$CP_HOME/.cache/ug-data/alpha/models" || fail 'cannot set data modes'
  printf '[]\n' >"$CP_T/protected.json"
  printf '["%s","%s","%s"]\n' "$CP_STORE" "$CP_DATA" "$CP_ROOT/tools" >"$CP_T/roots.json"
}

cp_field_path() {
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    ARGV[1].split(".").each { |k| d = d.is_a?(Hash) ? d[k] : nil }
    if d.is_a?(Array)
      print d.map { |x| x.is_a?(Hash) ? x.values_at("tool", "kind", "path").compact.join(":") : x.to_s }.join("|")
    else
      print d.to_s
    end
  ' "$CP_OUT" "$1"
}

cp_boundary() {
  local doc=$1 home=$2 method=$3
  shift 3
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson -e '
    doc_path, home, protected_path, roots_path, method, *args = ARGV
    raw = JSON.parse(File.read(doc_path))
    doc = raw["writable"].is_a?(Hash) ? raw["writable"] : raw
    protected_paths = File.exist?(protected_path) ? JSON.parse(File.read(protected_path)) : []
    protected_roots = File.exist?(roots_path) ? JSON.parse(File.read(roots_path)) : []
    boundary = UG::Places::Writable.new(doc, home: home, protected: protected_paths,
      protected_roots: protected_roots, uid: Process.euid)
    out = begin
      case method
      when "layout" then { "ok" => true, "report" => boundary.validate_layout! }
      when "write" then boundary.check_write!(args[0], args[1], args[2])
      else raise "bad method"
      end
    rescue UG::Error => e
      { "error" => { "code" => e.code, "id" => e.id, "message" => e.message, "action" => e.action } }
    end
    puts JSON.generate(out)
  ' "$doc" "$home" "$CP_T/protected.json" "$CP_T/roots.json" "$method" "$@" \
    >"$CP_OUT" 2>"$CP_T/err" || fail "writable helper crashed: $(<"$CP_T/err")"
  cp_safe
}

cp_runner_check() {
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rservices -rjson -e '
    manifest_path, root, role, home, program = ARGV
    runner = UG::Services::Runner.new(root, JSON.parse(File.read(manifest_path)), role)
    out = begin
      { "ok" => runner.writable_layout!({ "argv" => [program] }, home) }
    rescue UG::Error => e
      { "error" => { "code" => e.code, "id" => e.id, "message" => e.message, "action" => e.action } }
    end
    puts JSON.generate(out)
  ' "$1" "$2" "$3" "$4" "$5" >"$CP_OUT" 2>"$CP_T/err" || fail "runner check crashed: $(<"$CP_T/err")"
  cp_safe
}

t_42_38() {
  cp_fixture
  cp_tools
  cp_writable_home
  printf 'helper\n' >"$CP_SRC/helper.txt"
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
cache:
  - .cache/ug-data/alpha/models
writes:
  - {tool: alpha, kind: state, path: .local/state/ug-data/alpha/sessions}
  - {tool: alpha, kind: state, path: .local/state/ug-data/alpha/sessions/one/two.json}
  - {tool: alpha, kind: cache, path: .cache/ug-data/alpha/models/blob}
places:
  - from: helper.txt
    to: .config/helper.txt
YAML
  cp_run 0
  cp_ok
  assert_eq '.local/state/ug-data/alpha/sessions' "$(cp_field_path writable.state)" 'delivery reports the declared state root'
  assert_eq '.cache/ug-data/alpha/models' "$(cp_field_path writable.cache)" 'delivery reports the declared cache root'
  assert_eq 'alpha:cache:.cache/ug-data/alpha/models/blob|alpha:state:.local/state/ug-data/alpha/sessions|alpha:state:.local/state/ug-data/alpha/sessions/one/two.json' "$(cp_field_path writable.writes)" 'delivery reports declared writes safely'
  assert_eq '.local/state/ug-data/alpha/sessions' "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["writable"]["state"].join("|")' "$CP_DATA/places/$CP_COMMIT.json")" 'manifest records the writable declaration'
  assert_eq '.config/helper.txt' "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["protected"].join("|")' "$CP_DATA/services/$CP_COMMIT.json")" 'services manifest records protected paths'
  cp_boundary "$CP_DATA/places/$CP_COMMIT.json" "$CP_HOME" layout
  cp_ok
  assert_eq '.local/state/ug-data/alpha/sessions' "$(cp_field_path report.state)" 'layout check reports the safe state root'
  assert_eq '.cache/ug-data/alpha/models' "$(cp_field_path report.cache)" 'layout check reports the safe cache root'
  cp_boundary "$CP_DATA/places/$CP_COMMIT.json" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/one/two.json
  cp_ok
  assert_eq true "$(cp_field_path ok)" 'a declared state write is accepted'
  assert_eq '.local/state/ug-data/alpha/sessions/one/two.json' "$(cp_field_path path)" 'the safe result names only the relative path'
  cp_boundary "$CP_DATA/places/$CP_COMMIT.json" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions
  cp_ok
  cp_boundary "$CP_DATA/places/$CP_COMMIT.json" "$CP_HOME" write alpha cache .cache/ug-data/alpha/models/blob
  cp_ok
}

t_42_39() {
  cp_fixture
  cp_tools
  cp_writable_home
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
cache:
  - .cache/ug-data/alpha/models
writes:
  - {tool: alpha, kind: state, path: .local/state/ug-data/alpha/sessions/one}
YAML
  cp_run 0
  cp_ok
  local doc=$CP_DATA/places/$CP_COMMIT.json
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/other/file
  cp_err 77 'a write outside the declared root is refused'
  assert_contains 'outside the declared data directories' "$(cp_field_path error.message)" 'undeclared write message'
  cp_boundary "$doc" "$CP_HOME" write beta state .local/state/ug-data/alpha/sessions/one
  cp_err 77 'a write for another tool is refused'
  cp_boundary "$doc" "$CP_HOME" write alpha cache .local/state/ug-data/alpha/sessions/one
  cp_err 77 'a write with the wrong kind is refused'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/../escape
  cp_err 77 'a traversal write is refused'
  assert_contains 'data path outside assigned subdir' "$(cp_field_path error.message)" 'traversal write message'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/missing/../escape
  cp_err 77 'a traversal below a missing folder is refused'
  assert_contains 'data path outside assigned subdir' "$(cp_field_path error.message)" 'missing traversal message'
  cp_boundary "$doc" "$CP_HOME" write alpha state /tmp/ug-escape
  cp_err 77 'an absolute write outside home is refused'
  cp_boundary "$doc" "$CP_HOME" write alpha state "$CP_HOME/../escape"
  cp_err 77 'an absolute write with a traversal part is refused'
  ln -s "$CP_STORE" "$CP_HOME/.local/state/ug-data/alpha/sessions/redirect" || fail 'cannot make a redirect link'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/redirect/file
  cp_err 77 'a symlink redirect is refused'
  assert_contains 'data path outside assigned subdir' "$(cp_field_path error.message)" 'symlink redirect message'
  rm "$CP_HOME/.local/state/ug-data/alpha/sessions/redirect" || fail 'cannot remove the redirect link'
  rmdir "$CP_HOME/.local/state/ug-data/alpha/sessions" || fail 'cannot remove the sessions folder'
  ln -s "$CP_STORE" "$CP_HOME/.local/state/ug-data/alpha/sessions" || fail 'cannot link the state root'
  cp_boundary "$doc" "$CP_HOME" layout
  cp_err 77 'a redirected state root is refused'
  assert_contains 'data path outside assigned subdir' "$(cp_field_path error.message)" 'redirected root message'
  cp_runner_check "$CP_DATA/services/$CP_COMMIT.json" "$CP_ROOT" agent "$CP_HOME" "$CP_ROOT/tools/alpha/current/bin/alpha"
  cp_err 77 'a service launch refuses a redirected state root'
  assert_contains 'data path outside assigned subdir' "$(cp_field_path error.message)" 'service redirect message'
  rm "$CP_HOME/.local/state/ug-data/alpha/sessions" || fail 'cannot remove the state root link'
  mkdir "$CP_HOME/.local/state/ug-data/alpha/sessions" || fail 'cannot restore the state root'
  chmod 700 "$CP_HOME/.local/state/ug-data/alpha/sessions" || fail 'cannot restore the state root mode'
  chmod 777 "$CP_HOME/.local/state/ug-data" || fail 'cannot open the parent mode'
  cp_boundary "$doc" "$CP_HOME" layout
  cp_err 77 'a group and other writable parent is refused'
  assert_contains 'data parent not trusted' "$(cp_field_path error.message)" 'untrusted parent message'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/one
  cp_err 77 'a write below an untrusted parent is refused'
  chmod 755 "$CP_HOME/.local/state/ug-data" || fail 'cannot restore the parent mode'
  mv "$CP_HOME/.cache" "$CP_HOME/.cache-real" || fail 'cannot move the cache root'
  ln -s "$CP_DATA" "$CP_HOME/.cache" || fail 'cannot link the cache parent'
  cp_boundary "$doc" "$CP_HOME" layout
  cp_err 77 'a symlink parent folder is refused'
  [[ ! -e $CP_HOME/.local/state/ug-data/alpha/sessions/one ]] || fail 'boundary checks create nothing'
}

t_42_40() {
  cp_fixture
  cp_tools
  cp_writable_home
  printf 'helper\n' >"$CP_SRC/helper.txt"
  cat >"$CP_SRC/places.yml" <<'YAML'
state:
  - .local/state/ug-data/alpha/sessions
places:
  - from: helper.txt
    to: .config/helper.txt
YAML
  cp_run 0
  cp_ok
  assert_eq '.config/helper.txt' "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["protected"].join("|")' "$CP_DATA/services/$CP_COMMIT.json")" 'services manifest records protected links'
  local doc=$CP_DATA/places/$CP_COMMIT.json
  printf '[".local/state/ug-data/alpha/sessions/locked"]\n' >"$CP_T/protected.json"
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/locked/file
  cp_err 77 'a write inside a protected path is refused'
  assert_contains 'write path overlaps a protected path' "$(cp_field_path error.message)" 'protected overlap message'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions
  cp_err 77 'a write to the protected parent is refused'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/safe/file
  cp_ok
  assert_eq '.local/state/ug-data/alpha/sessions/safe/file' "$(cp_field_path path)" 'a sibling declared write is allowed'
  cp_boundary "$doc" "$CP_HOME" layout
  cp_err 77 'a declared root overlapping protected data is refused'
  printf '[]\n' >"$CP_T/protected.json"
  printf '["%s"]\n' "$CP_HOME/.local/state/ug-data/alpha" >"$CP_T/roots.json"
  cp_boundary "$doc" "$CP_HOME" layout
  cp_err 77 'a declared root inside a protected folder is refused'
  assert_contains 'write path overlaps a protected path' "$(cp_field_path error.message)" 'protected root message'
  printf '["%s","%s","%s"]\n' "$CP_STORE" "$CP_DATA" "$CP_ROOT/tools" >"$CP_T/roots.json"
  ln -s "$CP_STORE" "$CP_HOME/.local/state/ug-data/alpha/sessions/out" || fail 'cannot link into the store'
  cp_boundary "$doc" "$CP_HOME" write alpha state .local/state/ug-data/alpha/sessions/out/x
  cp_err 77 'a write through a link into the store is refused'
}
t_42_41() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC/tools.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:a.txt"]\n    when: always\n' >"$CP_SRC/services.yml"
  cp_run 0; cp_ok
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d.delete("had_services"); File.write(p, JSON.generate(d))' "$CP_DATA/places/$CP_COMMIT.json" || fail 'cannot make the manifest old'
  chmod 600 "$CP_DATA/places/$CP_COMMIT.json"
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC2/tools.yml"
  printf 'format: 1\nservices: []\n' >"$CP_SRC2/services.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'service:one' "$(cp_withdrawal_field removals)" 'an old manifest still uses its stored services manifest'
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'withdrawing a service from an old manifest needs approval'
  assert_contains 'withdrawal not approved' "$(cp_err_field message)" 'the old manifest withdrawal message is shown'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the refused old manifest withdrawal keeps current'
  rm -f "$CP_DATA/services/$CP_COMMIT.json"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'unknown service history refuses a candidate with services.yml'
  assert_contains 'service history is unknown' "$(cp_err_field message)" 'the unknown service history is named'
  assert_contains 'restore the previous services manifest' "$(cp_err_field action)" 'the unknown history action restores the manifest'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'unknown service history keeps current'
  printf 'a\n' >"$CP_SRC3/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC3/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC3/tools.yml"
  cp_run 1 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_ok
  assert_eq 'services.yml' "$(cp_withdrawal_field missing)" 'missing services.yml is listed as a withdrawal when history is unknown'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the preview keeps the current delivery'
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'missing services.yml with unknown history is refused without approval'
  assert_contains 'missing services.yml' "$(cp_err_field message)" 'the missing services declaration is named'
  assert_contains 'restore services.yml or approve withdrawal' "$(cp_err_field action)" 'the missing services action asks for approval'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'unapproved missing services keeps current'
  cp_run 1 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_ok
  cp_save_approval
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_ok
  assert_eq "$CP_COMMIT3" "$(readlink "$CP_STORE/current")" 'the approved missing declaration moves current'
  assert_eq false "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["had_services"]' "$CP_DATA/places/$CP_COMMIT3.json")" 'the new manifest records known services history'
  [[ ! -e $CP_DATA/withdrawal-approval.json ]] || fail 'the approval is consumed by the committed transition'
  unset CP_APPROVE
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC/tools.yml"
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:a.txt"]\n    when: always\n' >"$CP_SRC/services.yml"
  cp_run 0; cp_ok
  rm -f "$CP_DATA/services/$CP_COMMIT.json"
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  printf 'format: 1\ntools: []\n' >"$CP_SRC2/tools.yml"
  printf 'format: 1\nservices: []\n' >"$CP_SRC2/services.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'a missing previous services manifest with had_services true is refused'
  assert_contains 'the previous services manifest is missing' "$(cp_err_field message)" 'the missing previous services manifest is named'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the missing previous services manifest keeps current'
}

t_42_42() {
  cp_fixture
  printf 'GRANTED-ENGINE-SECRET-42\n' >"$CP_KEYS/engine"
  chmod 600 "$CP_KEYS/engine"
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS='{}'; cp_run 0 "$CP_KEYS" )
  cp_err 77 'an undeclared key is refused'
  assert_contains 'key not granted' "$(cp_err_field message)" 'the undeclared key message is shown'
  assert_contains 'ask owner to grant opaque key' "$(cp_err_field action)" 'the undeclared key action asks the owner'
  local body
  body=$(<"$CP_OUT"); [[ $body != *GRANTED-ENGINE-SECRET-42* ]] || fail 'an undeclared key value leaked to the error'
  [[ ! -e $CP_STORE/keys/engine && ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'an undeclared key changed the store'
  ( export CP_GRANTS='{"engine":{"audience":"another-agent","access":"readable"}}'; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a grant for another consumer is refused'
  assert_contains 'mismatched audience' "$(cp_err_field message)" 'the audience mismatch is named'
  assert_contains 'bind key to consumer' "$(cp_err_field action)" 'the audience action names the consumer'
  ( export CP_GRANTS='{"engine":{"audience":"agent","access":"readable"}}'; cp_run 0 "$CP_KEYS" )
  cp_ok
  assert_eq '.config/engine-key' "$(cp_list placed)" 'the granted key is placed'
  assert_eq 'GRANTED-ENGINE-SECRET-42' "$(<"$CP_STORE/keys/engine")" 'the granted key bytes are copied'
  assert_eq 600 "$(stat -f '%Lp' "$CP_STORE/keys/engine")" 'the granted key is owner only'
  assert_eq " 0: user:$CP_ME allow read" "$(/bin/ls -le "$CP_STORE/keys/engine" | sed '1d')" 'the granted key is readable only by the agent'
  body=$(<"$CP_OUT"); [[ $body != *GRANTED-ENGINE-SECRET-42* ]] || fail 'the granted key value leaked to the result'
  body=$(<"$CP_DATA/places/$CP_COMMIT.json"); [[ $body != *GRANTED-ENGINE-SECRET-42* ]] || fail 'the granted key value leaked to the manifest'
  body=$(<"$CP_DATA/services/$CP_COMMIT.json"); [[ $body != *GRANTED-ENGINE-SECRET-42* ]] || fail 'the granted key value leaked to the services manifest'
  printf 'GRANTED-ENGINE-SECRET-42\n' >"$CP_SRC2/leak.txt"
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n  - from: leak.txt\n    to: .config/leak.txt\n' >"$CP_SRC2/places.yml"
  ( export CP_GRANTS='{"engine":{"audience":"agent","access":"readable"}}'; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 77 'a secret value in a repo file is refused'
  assert_contains 'secret value not allowed' "$(cp_err_field message)" 'the repo secret refusal is safe'
  assert_contains 'move secret to host grant' "$(cp_err_field action)" 'the repo secret action names the host grant'
  body=$(<"$CP_OUT"); [[ $body != *GRANTED-ENGINE-SECRET-42* ]] || fail 'the refused repo secret value leaked to the error'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a repo secret refusal keeps current'
  mkdir -p "$CP_ROOT/wish"
  printf '{"format":1,"tools":[],"note":"GRANTED-ENGINE-SECRET-42"}\n' >"$CP_ROOT/wish/tools.json"
  ( export CP_GRANTS='{"engine":{"audience":"agent","access":"readable"}}'; cp_run 0 "$CP_KEYS" "$CP_SRC" "$CP_COMMIT2" )
  cp_err 77 'a secret value in the tool wish is refused'
  assert_contains 'secret value not allowed' "$(cp_err_field message)" 'the wish secret refusal is safe'
  assert_contains 'move secret to host grant' "$(cp_err_field action)" 'the wish secret action names the host grant'
  body=$(<"$CP_OUT"); [[ $body != *GRANTED-ENGINE-SECRET-42* ]] || fail 'the wish secret value leaked to the error'
}

t_42_43() {
  cp_fixture
  printf 'ENGINE-GRANT-SECRET-43\n' >"$CP_KEYS/engine"
  chmod 600 "$CP_KEYS/engine"
  local grants='{"engine":{"audience":"agent","access":"readable"}}'
  printf 'secret_grants:\n  engine:\n    audience: agent\nplaces:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a repo secret grant map is refused'
  assert_contains 'repo cannot grant' "$(cp_err_field message)" 'the repo grant refusal is named'
  assert_contains 'grant only in host policy' "$(cp_err_field action)" 'the repo grant action names host policy'
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n    audience: other-agent\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a repo audience change is refused'
  assert_contains 'repo cannot grant' "$(cp_err_field message)" 'the repo audience refusal is named'
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n    access: readable\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a repo access change is refused'
  printf 'secrets:\n  engine: /etc/passwd\nplaces:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a repo secret map is refused'
  assert_contains 'repo cannot grant' "$(cp_err_field message)" 'the repo secret map refusal is named'
  local body
  body=$(<"$CP_OUT"); [[ $body != *ENGINE-GRANT-SECRET-43* ]] || fail 'a repo grant refusal leaked the key value'
  [[ ! -e $CP_STORE/keys/engine && ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'repo grant refusals changed the store'
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_ok
  assert_eq "$CP_STORE/keys/engine" "$(cp_target .config/engine-key)" 'the host grant still delivers after repo attempts'
}

t_42_44() {
  cp_fixture
  local owner_secret=$CP_T/owner-secret sec_json body
  printf 'OWNER-ONLY-SECRET-44\n' >"$owner_secret"
  chmod 600 "$owner_secret"
  sec_json=$(/usr/bin/ruby -rjson -e 'puts JSON.generate({"engine" => ARGV[0]})' "$owner_secret")
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS='{}'; export CP_SECRETS="$sec_json"; cp_run 0 "$CP_KEYS" )
  cp_err 77 'an owner-only secret cannot become a readable key'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" 'the owner-only refusal is named'
  assert_contains 'use mediated operation' "$(cp_err_field action)" 'the owner-only action names mediation'
  ( export CP_GRANTS='{"engine":{"audience":"mediated","access":"mediated"}}'; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a mediated grant cannot become a readable key'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" 'the mediated refusal is named'
  ( export CP_GRANTS='{"engine":{"audience":"agent","access":"owner_only"}}'; cp_run 0 "$CP_KEYS" )
  cp_err 77 'an owner_only access grant cannot become a readable key'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" 'the owner_only access refusal is named'
  printf 'owner_only:\n  - engine\nplaces:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS='{"engine":{"audience":"agent","access":"readable"}}'; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a repo owner_only item cannot become a readable key'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" 'the repo owner_only refusal is named'
  body=$(<"$CP_OUT"); [[ $body != *OWNER-ONLY-SECRET-44* ]] || fail 'a mediated refusal leaked the owner secret'
  [[ ! -e $CP_STORE/keys/engine && ! -e $CP_STORE/current && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'mediated refusals changed the store'
  cp_fixture
  local bundle_secret=$CP_T/bundle-secret bundle_json
  printf 'BUNDLE-SECRET-44-X\n' >"$bundle_secret"
  chmod 600 "$bundle_secret"
  bundle_json=$(/usr/bin/ruby -rjson -e 'puts JSON.generate({"backup" => ARGV[0]})' "$bundle_secret")
  mkdir -p "$CP_SRC/owner"
  printf 'BUNDLE-SECRET-44-X\n' >"$CP_SRC/owner/backup.yml"
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'owner_only:\n  - owner/backup.yml\nplaces:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS='{}'; export CP_SECRETS="$bundle_json"; cp_run 0 )
  cp_err 77 'a secret value in an owner_only recovery copy is refused'
  assert_contains 'secret value not allowed' "$(cp_err_field message)" 'the recovery secret refusal is safe'
  assert_contains 'exclude secret from bundle' "$(cp_err_field action)" 'the recovery secret action excludes the bundle'
  body=$(<"$CP_OUT"); [[ $body != *BUNDLE-SECRET-44-X* ]] || fail 'the recovery secret value leaked to the error'
  [[ ! -e $CP_STORE/current && ! -e $CP_STORE/$CP_COMMIT && ! -e $CP_DATA/commits/$CP_COMMIT ]] ||
    fail 'a recovery secret refusal wrote staged content'
}
t_42_45() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: ../escape\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_err 77 'a path escape in to is refused as unsafe'
  assert_contains 'to must be a plain relative path' "$(cp_err_field message)" 'the escape message names the destination rule'
  assert_contains 'correct places.yml' "$(cp_err_field action)" 'the escape action says to correct the declaration'
  [[ ! -e $CP_STORE/current && ! -e $CP_STORE/$CP_COMMIT && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'a path escape changed the store'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'places:\n  - from: a.txt\n    to: ../escape\n' >"$CP_SRC2/places.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'a later path escape keeps the previous delivery'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the path escape leaves current unchanged'
  printf 'KEY-FOR-45\n' >"$CP_KEYS/engine"
  chmod 600 "$CP_KEYS/engine"
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC2/places.yml"
  ( export CP_GRANTS='{}'; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 77 'an undeclared key is refused'
  assert_contains 'key not granted' "$(cp_err_field message)" 'the undeclared key message is shown'
  ( export CP_GRANTS='{"engine":{"audience":"other-agent","access":"readable"}}'; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 77 'a changed audience is refused'
  assert_contains 'mismatched audience' "$(cp_err_field message)" 'the audience mismatch is named'
  ( export CP_GRANTS='{"engine":{"audience":"agent","access":"mediated"}}'; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 77 'a mediated grant cannot convert to a readable key'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" 'the mediated conversion is refused'
  assert_contains 'use mediated operation' "$(cp_err_field action)" 'the conversion action names mediation'
  local body
  body=$(<"$CP_OUT"); [[ $body != *KEY-FOR-45* ]] || fail 'a refused key leaked its value'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'secret policy refusals keep current'
  [[ ! -e $CP_STORE/keys/engine ]] || fail 'a refused key reached the store'
}

t_42_46() {
  cp_fixture
  local secret=$CP_KEYS/broker marker=$CP_T/broker-ran out rc=0 body
  printf 'BROKER-OWNER-SECRET-46\n' >"$secret"
  chmod 600 "$secret"
  cat >"$CP_T/broker-job" <<SH
#!/bin/sh
printf 'ran\n' >>"$CP_T/broker-ran" 2>/dev/null || true
if [ "\$UG_SECRET" = "BROKER-OWNER-SECRET-46" ]; then
  printf 'SAFE-BROKER-RESULT-46\n'
else
  printf 'bad credential\n' >&2
  exit 1
fi
SH
  chmod +x "$CP_T/broker-job"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' >"$CP_T/id_test.pub"
  cat >"$CP_T/host.yml" <<YAML
account:
  name: agent
  owner: $CP_ME
  folder: $CP_ROOT
  login_keys:
    - $CP_T/id_test.pub
source: https://github.com/example/example.git
branch: next
key_dir: $CP_KEYS
secret_grants:
  broker:
    audience: agent
    access: mediated
    operations:
      backup:
        - $CP_T/broker-job
YAML
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation backup --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'a permitted mediated operation succeeds'
  assert_contains 'SAFE-BROKER-RESULT-46' "$out" 'the broker returns the permitted result'
  [[ $out != *BROKER-OWNER-SECRET-46* && $out != *"$CP_T"* && $out != *"$secret"* ]] ||
    fail 'the broker result leaked the owner secret or a private path'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation status --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the safe status mediated action succeeds'
  [[ $out != *BROKER-OWNER-SECRET-46* && $out != *"$CP_T"* ]] || fail 'the status result leaked the owner secret or a path'
  rm -f "$CP_T/broker-ran"
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation backup --json /etc/passwd 2>&1) || rc=$?
  assert_eq 77 "$rc" 'an extra path argument to a mediated action is refused'
  assert_contains 'operation not allowed' "$out" 'the scope refusal is named'
  assert_contains 'request approved operation' "$out" 'the scope action names an approved operation'
  [[ ! -e "$CP_T/broker-ran" ]] || fail 'a refused mediated request ran the job'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation '*' --json 2>&1) || rc=$?
  assert_eq 77 "$rc" 'a blanket proxy request is refused'
  assert_contains 'blanket proxy refused' "$out" 'the blanket refusal is named'
  assert_contains 'name one permitted operation' "$out" 'the blanket action names one operation'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant ghost --operation status --json 2>&1) || rc=$?
  assert_eq 77 "$rc" 'an undeclared broker grant is refused'
  assert_contains 'key not granted' "$out" 'the undeclared broker grant is named'
  /usr/bin/sed 's/audience: agent/audience: other-agent/' "$CP_T/host.yml" >"$CP_T/host-other.yml"
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host-other.yml" --grant broker --operation backup --json 2>&1) || rc=$?
  assert_eq 77 "$rc" 'a grant for another consumer is refused'
  assert_contains 'mismatched audience' "$out" 'the broker audience mismatch is named'
  printf 'places:\n  - from: key:broker\n    to: .config/broker-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS='{"broker":{"audience":"agent","access":"mediated"}}'; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a mediated grant cannot become a readable key file'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" 'the mediated conversion refusal is named'
  assert_contains 'use mediated operation' "$(cp_err_field action)" 'the conversion action names mediation'
  assert_eq 600 "$(stat -f '%Lp' "$secret")" 'the owner-only secret stays closed'
  [[ -f $CP_DATA/secret-state.json && ! -L $CP_DATA/secret-state.json ]] || fail 'the grant state is recorded'
  assert_eq 600 "$(stat -f '%Lp' "$CP_DATA/secret-state.json")" 'the grant state is owner only'
  body=$(<"$CP_DATA/secret-state.json"); [[ $body != *BROKER-OWNER-SECRET-46* && $body != *"$CP_T"* ]] ||
    fail 'the grant state holds no secret value or path'
}

t_42_47() {
  cp_fixture
  local out rc=0 grants body
  printf 'ENGINE-SECRET-47\n' >"$CP_KEYS/engine"; chmod 600 "$CP_KEYS/engine"
  printf 'OTHER-SECRET-47\n' >"$CP_KEYS/other"; chmod 600 "$CP_KEYS/other"
  printf 'BROKER-SECRET-47\n' >"$CP_KEYS/broker"; chmod 600 "$CP_KEYS/broker"
  printf 'OLD-SECRET-47\n' >"$CP_KEYS/old"; chmod 600 "$CP_KEYS/old"
  cat >"$CP_T/broker-job" <<SH
#!/bin/sh
if [ "\$UG_SECRET" = "BROKER-SECRET-47" ]; then
  printf 'SAFE-BROKER-RESULT-47\n'
else
  printf 'bad credential\n' >&2
  exit 1
fi
SH
  chmod +x "$CP_T/broker-job"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' >"$CP_T/id_test.pub"
  cat >"$CP_T/host.yml" <<YAML
account:
  name: agent
  owner: $CP_ME
  folder: $CP_ROOT
  login_keys:
    - $CP_T/id_test.pub
source: https://github.com/example/example.git
branch: next
key_dir: $CP_KEYS
secret_grants:
  engine:
    audience: agent
    access: readable
  other:
    audience: agent
    access: readable
  broker:
    audience: agent
    access: mediated
    operations:
      backup:
        - $CP_T/broker-job
YAML
  grants=$(/usr/bin/ruby -rjson -e 'puts JSON.generate({"engine"=>{"audience"=>"agent","access"=>"readable"},"other"=>{"audience"=>"agent","access"=>"readable"},"broker"=>{"audience"=>"agent","access"=>"mediated","operations"=>{"backup"=>[ARGV[0]]}},"old"=>{"audience"=>"agent","access"=>"readable","expires_at"=>"2000-01-01T00:00:00Z"}})' "$CP_T/broker-job")
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n  - from: key:other\n    to: .config/other-key\n' >"$CP_SRC/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_ok
  assert_eq 'ENGINE-SECRET-47' "$(<"$CP_STORE/keys/engine")" 'the readable key is delivered'
  assert_eq 'OTHER-SECRET-47' "$(<"$CP_STORE/keys/other")" 'the unrelated key is delivered'
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation backup --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the mediated action works before revocation'
  assert_contains 'SAFE-BROKER-RESULT-47' "$out" 'the mediated result is bounded'
  [[ $out != *BROKER-SECRET-47* && $out != *"$CP_T"* ]] || fail 'the mediated result leaked a secret or path'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" revoke --config "$CP_T/host.yml" engine --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the owner can revoke a readable grant'
  [[ ! -e $CP_STORE/keys/engine ]] || fail 'revocation removes the delivered readable key'
  assert_eq 'OTHER-SECRET-47' "$(<"$CP_STORE/keys/other")" 'an unrelated key stays readable'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" revoke --config "$CP_T/host.yml" broker --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the owner can revoke a brokered permission'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation backup --json 2>&1) || rc=$?
  assert_eq 77 "$rc" 'a revoked brokered permission fails closed'
  assert_contains 'grant revoked' "$out" 'the revoked broker refusal is named'
  assert_contains 'request explicit owner grant' "$out" 'the revoked broker action asks the owner'
  [[ $out != *BROKER-SECRET-47* && $out != *"$CP_T"* ]] || fail 'the revoked refusal leaked a secret or path'
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" )
  cp_err 77 'a revoked readable grant stays refused on the next sync'
  assert_contains 'grant revoked' "$(cp_err_field message)" 'the revoked placement is named'
  assert_contains 'request explicit owner grant' "$(cp_err_field action)" 'the revoked placement asks the owner'
  [[ ! -e $CP_STORE/keys/engine ]] || fail 'the refused sync did not recreate the revoked key'
  printf 'places:\n  - from: key:other\n    to: .config/other-key\n' >"$CP_SRC2/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2" )
  cp_ok
  assert_eq 'OTHER-SECRET-47' "$(<"$CP_STORE/keys/other")" 'the unrelated grant still delivers'
  printf 'secret_grants: [\n' >"$CP_T/host-bad.yml"
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" check --config "$CP_T/host-bad.yml" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'an invalid config update is refused'
  printf 'places:\n  - from: key:old\n    to: .config/old-key\n' >"$CP_SRC3/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" "$CP_SRC3" "$CP_COMMIT3" )
  cp_err 77 'an expired grant fails closed'
  assert_contains 'grant revoked' "$(cp_err_field message)" 'the expired grant is named as revoked'
  printf 'places:\n  - from: key:engine\n    to: .config/engine-key\n' >"$CP_SRC3/places.yml"
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" "$CP_SRC3" "$CP_COMMIT3" )
  cp_err 77 'a failed config update does not restore a revoked grant'
  assert_contains 'grant revoked' "$(cp_err_field message)" 'the rolled back grant stays revoked'
  [[ ! -e $CP_STORE/keys/engine ]] || fail 'the revoked key stayed absent after the config failure'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" grant --config "$CP_T/host.yml" engine --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'an explicit owner grant restores readable access'
  ( export CP_GRANTS="$grants"; cp_run 0 "$CP_KEYS" "$CP_SRC3" "$CP_COMMIT3" )
  cp_ok
  assert_eq 'ENGINE-SECRET-47' "$(<"$CP_STORE/keys/engine")" 'the regranted key is delivered again'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" grant --config "$CP_T/host.yml" broker --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'an explicit owner grant restores brokered access'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-secret" broker --config "$CP_T/host.yml" --grant broker --operation backup --json 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the regranted broker operation succeeds again'
  assert_contains 'SAFE-BROKER-RESULT-47' "$out" 'the regranted broker result is bounded'
  body=$(<"$CP_DATA/secret-state.json"); [[ $body != *ENGINE-SECRET-47* && $body != *"$CP_T"* ]] ||
    fail 'the grant state leaked a secret or path'
}
t_45_28() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'b\n' >"$CP_SRC/b.txt"
  printf 'oldkey\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  cat >"$CP_SRC/places.yml" <<'YAML'
places:
  - from: a.txt
    to: .config/a.txt
  - from: b.txt
    to: .config/b.txt
  - from: key:k
    to: .config/k
YAML
  cp_run 0 "$CP_KEYS"
  cp_ok
  local old=$CP_COMMIT
  local old_map=".config/a.txt>$CP_STORE/current/a.txt|.config/b.txt>$CP_STORE/current/b.txt|.config/k>$CP_STORE/keys/k"
  local new_map=".config/a.txt>$CP_STORE/current/a.txt|.config/k>$CP_STORE/keys/k"
  printf 'newkey\n' >"$CP_KEYS/k"
  printf 'a\n' >"$CP_SRC2/a.txt"
  cat >"$CP_SRC2/places.yml" <<'YAML'
places:
  - from: a.txt
    to: .config/a.txt
  - from: key:k
    to: .config/k
YAML
  ( export CP_CRASH=manifest; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2")
  assert_eq manifest "$(cp_crashed)" 'the delivery stopped at the manifest phase'
  assert_eq "$old" "$(readlink "$CP_STORE/current")" 'the pre-switch crash keeps the old generation active'
  assert_eq newkey "$(<"$CP_STORE/keys/k")" 'the interrupted transition wrote the new key'
  [[ -f $CP_DATA/withdrawal-journal.json && -f $CP_DATA/withdrawal-approval.json ]] ||
    fail 'the interrupted withdrawal kept its journal and approval'
  [[ ! -e $CP_DATA/places/$CP_COMMIT2.json && ! -e $CP_STORE/$CP_COMMIT2 ]] ||
    fail 'the crash before the manifest wrote no new manifest or commit folder'
  printf 'places: [\n' >"$CP_SRC3/places.yml"
  ( export CP_APPROVE=0; cp_run 0 "$CP_KEYS" "$CP_SRC3" "$CP_COMMIT3" )
  cp_err 78 'the next run rolls back before refusing bad settings'
  assert_eq "$old" "$(readlink "$CP_STORE/current")" 'rollback recovery keeps the old generation'
  assert_eq oldkey "$(<"$CP_STORE/keys/k")" 'rollback recovery restores the old key bytes'
  [[ ! -e $CP_DATA/withdrawal-journal.json && -f $CP_DATA/withdrawal-approval.json ]] ||
    fail 'rollback clears the journal and keeps the approval'
  [[ ! -e $CP_DATA/places/$CP_COMMIT2.json && ! -e $CP_DATA/places/$CP_COMMIT3.json && ! -e $CP_STORE/$CP_COMMIT2 ]] ||
    fail 'rollback removes partial manifests and commit folders'
  assert_eq 1 "$(cp_calls)" 'rollback recovery applies the reverse link map once'
  assert_eq "$new_map" "$(cp_map 0 old)" 'rollback treats the partial new map as old'
  assert_eq "$old_map" "$(cp_map 0 new)" 'rollback restores the previous link map'
  unset CP_APPROVE
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  old=$CP_COMMIT
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'b\n' >"$CP_SRC2/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: b.txt\n    to: .config/b.txt\n' >"$CP_SRC2/places.yml"
  ( export CP_CRASH=switched; cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2")
  assert_eq switched "$(cp_crashed)" 'the delivery stopped before the current switch'
  assert_eq "$old" "$(readlink "$CP_STORE/current")" 'the switch crash keeps the old generation active'
  [[ -d $CP_STORE/$CP_COMMIT2 && -f $CP_DATA/places/$CP_COMMIT2.json ]] ||
    fail 'the switch crash leaves the staged target to recover'
  printf 'places: [\n' >"$CP_SRC3/places.yml"
  cp_run 0 '' "$CP_SRC3" "$CP_COMMIT3"
  cp_err 78 'the next run rolls back the staged target before refusing'
  [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json && ! -e $CP_DATA/withdrawal-journal.json ]] ||
    fail 'rollback removes the staged target and journal'
  assert_eq "$old" "$(readlink "$CP_STORE/current")" 'the switch rollback keeps the old delivery'
  cp_fixture
  printf 'oldkey\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: key:k\n    to: .config/k\n' >"$CP_SRC/places.yml"
  cp_run 0 "$CP_KEYS"
  cp_ok
  local same=$CP_COMMIT
  printf 'newkey\n' >"$CP_KEYS/k"
  ( export CP_CRASH=manifest; cp_run 0 "$CP_KEYS" "$CP_SRC" "$same" )
  assert_eq manifest "$(cp_crashed)" 'the same-commit redeploy stopped at the manifest phase'
  assert_eq newkey "$(<"$CP_STORE/keys/k")" 'the same-commit crash wrote the new key'
  [[ -f $CP_DATA/withdrawal-journal.json ]] || fail 'the same-commit crash kept its journal'
  printf 'places: [\n' >"$CP_SRC3/places.yml"
  ( export CP_APPROVE=0; cp_run 0 "$CP_KEYS" "$CP_SRC3" "$CP_COMMIT3" )
  cp_err 78 'same-commit recovery rolls back before refusing bad settings'
  assert_eq oldkey "$(<"$CP_STORE/keys/k")" 'same-commit rollback restores the old key bytes'
  [[ ! -e $CP_DATA/withdrawal-journal.json ]] || fail 'same-commit rollback clears the journal'
  assert_eq "$same" "$(readlink "$CP_STORE/current")" 'same-commit rollback keeps the current delivery'
}

t_45_29() {
  cp_fixture
  printf 'oldkey\n' >"$CP_KEYS/k"
  chmod 600 "$CP_KEYS/k"
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'b\n' >"$CP_SRC/b.txt"
  cat >"$CP_SRC/places.yml" <<'YAML'
places:
  - from: a.txt
    to: .config/a.txt
  - from: b.txt
    to: .config/b.txt
  - from: key:k
    to: .config/k
YAML
  cp_run 0 "$CP_KEYS"
  cp_ok
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC2/places.yml"
  ( export CP_CRASH=cleanup; cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2")
  assert_eq cleanup "$(cp_crashed)" 'the delivery stopped after the switch'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the post-switch crash keeps the new generation active'
  [[ -f $CP_DATA/withdrawal-journal.json && -f $CP_DATA/withdrawal-approval.json ]] ||
    fail 'the post-switch crash kept its journal and approval'
  [[ -f $CP_STORE/keys/k ]] || fail 'the post-switch crash removed the stale key before recovery'
  cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'recovery completes the committed delivery'
  [[ ! -e $CP_DATA/withdrawal-journal.json && ! -e $CP_DATA/withdrawal-approval.json && ! -e $CP_STORE/keys/k ]] ||
    fail 'recovery removes the journal, approval and stale key'
  assert_eq '[]' "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["drop"].inspect' "$CP_DATA/places/$CP_COMMIT2.json")" 'recovery clears the pending drop'
  local manifest
  manifest=$(<"$CP_DATA/places/$CP_COMMIT2.json")
  cp_run 0 "$CP_KEYS" "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$manifest" "$(<"$CP_DATA/places/$CP_COMMIT2.json")" 'a replayed recovery leaves the same manifest'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'a replayed recovery keeps the same generation'
  [[ ! -e $CP_DATA/withdrawal-journal.json ]] || fail 'a replayed recovery leaves no journal'
}

t_45_30() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  printf 'a\n' >"$CP_SRC2/a.txt"
  printf 'b\n' >"$CP_SRC2/b.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: b.txt\n    to: .config/b.txt\n' >"$CP_SRC2/places.yml"
  ( export CP_CRASH=cleanup; cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2")
  assert_eq cleanup "$(cp_crashed)" 'the valid journal was made by a stopped delivery'
  local journal=$CP_DATA/withdrawal-journal.json
  local save=$CP_T/journal.save
  cp "$journal" "$save" || fail 'cannot save the journal'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["phase"]="unknown"; File.write(p, JSON.generate(d))' "$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'an unknown journal phase is refused'
  assert_eq withdrawal-unsafe "$(cp_err_field id)" 'the damaged journal uses the withdrawal-unsafe id'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the unknown phase keeps the active delivery'
  [[ ! -e $CP_CALLS && -f $journal ]] || fail 'the unknown phase refuses before touching links and keeps the journal'
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'check mode refuses a damaged journal without writing'
  [[ -f $journal ]] || fail 'check mode keeps the damaged journal for inspection'
  cp "$save" "$journal" || fail 'cannot restore the saved journal'
  rm "$journal"
  ln -s /dev/null "$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'a symlinked journal is refused'
  rm "$journal"
  cp "$save" "$journal" || fail 'cannot restore the saved journal'
  chmod 644 "$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'an open journal mode is refused'
  chmod 600 "$journal"
  printf '{bad\n' >"$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'malformed journal JSON is refused'
  : >"$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'an empty journal cannot be treated as an absent journal'
  assert_eq withdrawal-unsafe "$(cp_err_field id)" 'the empty journal reports unsafe withdrawal'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the empty journal keeps the active delivery'
  [[ ! -e $CP_CALLS && -f $journal && ! -s $journal ]] || fail 'the empty journal must remain untouched'
  cp "$save" "$journal" || fail 'cannot restore the saved journal'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["format"]=2; File.write(p, JSON.generate(d))' "$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'an unknown journal format is refused'
  cp "$save" "$journal" || fail 'cannot restore the saved journal'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["new_links"]={"../bad"=>"/tmp"}; File.write(p, JSON.generate(d))' "$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 77 'a journal with unsafe link data is refused'
  cp "$save" "$journal" || fail 'cannot restore the saved journal'
  chmod 600 "$journal"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the repaired journal finishes the delivery'
  [[ ! -e $journal && ! -e $CP_DATA/withdrawal-approval.json ]] || fail 'the completed recovery consumes the journal'
  [[ -f $CP_STORE/$CP_COMMIT2/b.txt ]] || fail 'the recovered delivery stores the new entry'
  unset CP_CRASH
}

t_42_48() {
  cp_fixture
  cp_tools
  cp_writable_home
  local copy=$CP_T/core
  cp -R "$UG_REPO_ROOT/core" "$copy" || fail 'cannot copy core'
  cat >"$copy/lib/guard.rb" <<'RUBY'
module UG
  class Guard
    def initialize(config)
      @config = config
    end
    def check_start!(paths: [])
      File.open(ENV.fetch('CP_GUARD_LOG'), 'a') { |f| f.puts(JSON.generate('folder' => @config['account']['folder'], 'paths' => paths)) } if ENV['CP_GUARD_LOG']
      true
    end
  end
end
RUBY
  cat >"$CP_T/etc.rb" <<'RUBY'
require 'etc'
module Etc
  class << self
    alias_method :__cp_getpwuid, :getpwuid
    def getpwuid(uid = Process.uid)
      return __cp_getpwuid(uid) unless uid == Process.uid
      Struct.new(:name, :dir, :uid).new('agent', ENV.fetch('CP_HOME'), Process.uid)
    end
  end
end
RUBY
  local rel=$CP_ROOT/tools/alpha/1.0 cfg=$CP_STORE/$CP_COMMIT/config.yml
  mkdir -p "$rel/bin" "$rel/plugins" "$CP_STORE/$CP_COMMIT" || fail 'cannot make launch fixture'
  cat >"$rel/bin/alpha" <<'SH'
#!/bin/sh
printf 'ran\n' > "$HOME/marker" || exit 11
exit 0
SH
  chmod 755 "$rel/bin/alpha"
  ln -s 1.0 "$CP_ROOT/tools/alpha/current" || fail 'cannot link the tool release'
  /usr/bin/ruby -rjson -e '
    root, commit, program, config = ARGV
    doc = {
      "format" => 1, "commit" => commit,
      "account" => {"name" => "agent", "owner" => "owner", "folder" => root},
      "writable" => {"state" => [".local/state/ug-data/alpha/sessions"], "cache" => [".cache/ug-data/alpha/models"], "writes" => []},
      "protected" => [],
      "services" => [{"name" => "ask", "as" => "agent", "when_kind" => "on_call", "allowed_args" => [],
                      "limit" => 30, "argv" => [program, "--config", config], "paths" => [],
                      "enabled" => true, "held" => false}]
    }
    File.write(File.join(root, "config", "services-agent.json"), JSON.generate(doc))
  ' "$CP_ROOT" "$CP_COMMIT" "$rel/bin/alpha" "$cfg"
  local marker=$CP_HOME/.local/state/ug-data/alpha/sessions/marker guardlog=$CP_T/guard.log
  run_launch() {
    local rc=0
    CP_HOME="$CP_HOME" CP_GUARD_LOG="$guardlog" /usr/bin/ruby -r "$CP_T/etc.rb" "$copy/bin/ug-run" --root "$CP_ROOT" ask >"$CP_T/run.out" 2>"$CP_T/run.err" || rc=$?
    printf '%s\n' "$rc"
  }
  cat >"$cfg" <<YAML
plugins:
  - $CP_HOME/plugins/evil
YAML
  local rc; rc=$(run_launch)
  assert_eq 77 "$rc" "a native plugin path in the agent home is refused ($(<"$CP_T/run.err"))"
  assert_contains 'untrusted code search path' "$(<"$CP_T/run.err")" 'the native refusal names the untrusted code search path'
  assert_contains 'remove the untrusted code search path' "$(<"$CP_T/run.err")" 'the native refusal names the action'
  [[ ! -e $marker ]] || fail 'the refused native path still ran the program'
  [[ -s $guardlog && $(<"$guardlog") == *"$CP_ROOT"* ]] || fail 'the guard was not checked before the code search refusal'
  printf 'extensions:\n  - %s\n' "$CP_HOME/.local/state/ug-data/alpha/sessions/plugins" >"$cfg"
  rc=$(run_launch)
  assert_eq 77 "$rc" 'a native extension path in the narrow data subdir is refused'
  [[ ! -e $marker ]] || fail 'the narrow data extension still ran the program'
  printf "plugins:\n  - ./plugins/evil\n" >"$cfg"
  rc=$(run_launch)
  assert_eq 77 "$rc" 'a relative native plugin path at cwd is refused'
  [[ ! -e $marker ]] || fail 'the relative native path still ran the program'
  printf 'plugins:\n  - /tmp/ug-outside-plugins\n' >"$cfg"
  rc=$(run_launch)
  assert_eq 77 "$rc" 'a native plugin path outside the verified release is refused'
  [[ ! -e $marker ]] || fail 'the outside plugin path still ran the program'
  printf 'plugins:\n  - %s\n' "$CP_ROOT/tools/alpha/current/plugins" >"$cfg"
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][0]["env"]={"NODE_PATH"=>ARGV[1]}; File.write(p, JSON.generate(d))' "$CP_STORE/services-agent.json" "$CP_HOME/plugins"
  rc=$(run_launch)
  assert_eq 77 "$rc" "an untrusted launch environment is refused ($(<"$CP_T/run.err"))"
  assert_contains 'untrusted code search path' "$(<"$CP_T/run.err")" 'the launch env refusal names the untrusted code search path'
  assert_contains 'remove the untrusted code search path' "$(<"$CP_T/run.err")" 'the launch env refusal names the action'
  [[ ! -e $marker ]] || fail 'the refused launch environment still ran the program'
  /usr/bin/ruby -rjson -e 'p=ARGV[0]; d=JSON.parse(File.read(p)); d["services"][0].delete("env"); File.write(p, JSON.generate(d))' "$CP_STORE/services-agent.json"
  rc=$(run_launch)
  assert_eq 0 "$rc" "a code search path inside the verified release is accepted ($(<"$CP_T/run.err"))"
  [[ -f $marker ]] || fail 'the accepted managed launch did not run the program'
}
t_42_49() {
  cp_fixture
  local home=$CP_T/home host_key=$CP_T/host-key.pub out rc=0 target
  mkdir -p "$home/.config/app" || fail 'cannot make home fixture'
  printf 'HOST-RULE-49\n' >"$home/.config/app/security.yml"
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test@example\n' >"$host_key"
  printf 'override\n' >"$CP_SRC/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/app/security.yml\n' >"$CP_SRC/places.yml"
  ( export CP_RULES='[".config/app/security.yml"]'; cp_run 0 )
  cp_err 77 'a placement over a host security rule is refused'
  assert_contains 'host rule overrides user' "$(cp_err_field message)" 'the host rule precedence message is shown'
  assert_contains 'remove conflicting override' "$(cp_err_field action)" 'the override refusal names the action'
  assert_eq 'HOST-RULE-49' "$(<"$home/.config/app/security.yml")" 'the host security rule file is unchanged'
  [[ ! -e $CP_STORE/current && ! -e $CP_STORE/$CP_COMMIT && ! -e $CP_DATA/places/$CP_COMMIT.json ]] ||
    fail 'a host override refusal changed the store'
  ( export CP_RULES='[".config/app/security.yml"]'; cp_run 1 )
  cp_err 77 'check mode refuses a host override'
  for target in .config/App/Security.yml .config/app .config/app/security.yml/sub; do
    printf 'places:\n  - from: settings.yml\n    to: %s\n' "$target" >"$CP_SRC/places.yml"
    ( export CP_RULES='[".config/app/security.yml"]'; cp_run 0 )
    cp_err 77 "a conflicting override at $target is refused"
    assert_contains 'host rule overrides user' "$(cp_err_field message)" "the conflicting override message is shown for $target"
  done
  printf 'security_rules:\n  - .config/app/security.yml\nplaces: []\n' >"$CP_SRC/places.yml"
  ( export CP_RULES='[".config/app/security.yml"]'; cp_run 0 )
  cp_err 77 'a repo security rule override is refused'
  assert_contains 'host rule overrides user' "$(cp_err_field message)" 'the repo rule override names the host precedence'
  printf 'places:\n  - from: settings.yml\n    to: .config/app/security.yml\n    override: true\n' >"$CP_SRC/places.yml"
  ( export CP_RULES='[".config/app/security.yml"]'; cp_run 0 )
  cp_err 77 'a repo entry override field is refused'
  assert_contains 'remove conflicting override' "$(cp_err_field action)" 'the entry override names the removal action'
  printf 'places:\n  - from: settings.yml\n    to: .config/app/other.yml\n' >"$CP_SRC/places.yml"
  ( export CP_RULES='[".config/app/security.yml"]'; cp_run 0 )
  cp_ok
  assert_eq '.config/app/other.yml' "$(cp_list placed)" 'a non-conflicting sibling placement is delivered'
  assert_eq 'HOST-RULE-49' "$(<"$home/.config/app/security.yml")" 'the host rule survives a sibling delivery'
  cat >"$CP_T/host.yml" <<YAML
account:
  name: agent
  owner: $CP_ME
  folder: $CP_ROOT
  login_keys:
    - $host_key
source: file:///tmp/example.git
branch: next
security_rules:
  - .config/app/security.yml
YAML
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CP_T/host.yml" 2>"$CP_T/v.err") || fail "security_rules validation failed: $(<"$CP_T/v.err")"
  assert_contains '.config/app/security.yml' "$out" 'host validation keeps security_rules'
  printf 'security_rules:\n  - ../escape\n' >"$CP_T/host-bad.yml"
  rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CP_T/host-bad.yml" >/dev/null 2>&1 || rc=$?
  assert_eq 78 "$rc" 'an escaping host security rule is refused'
}

t_42_51() {
  cp_fixture
  local sha
  sha=$(printf '%064d' 0 | tr '0' 'a')
  mkdir -p "$CP_ROOT/tools/sample/1.0/bin" || fail 'cannot make the sample tool release'
  chmod 755 "$CP_ROOT/tools" "$CP_ROOT/tools/sample" "$CP_ROOT/tools/sample/1.0" "$CP_ROOT/tools/sample/1.0/bin" || fail 'cannot set sample folder modes'
  printf '1.0\n' >"$CP_ROOT/tools/sample/1.0/version"
  chmod 444 "$CP_ROOT/tools/sample/1.0/version"
  printf '#!/bin/sh\nprintf "1.0\\n"\n' >"$CP_ROOT/tools/sample/1.0/bin/sample"
  chmod 755 "$CP_ROOT/tools/sample/1.0/bin/sample"
  ln -s 1.0 "$CP_ROOT/tools/sample/current" || fail 'cannot link sample 1.0'
  printf 'format: 1\ntools:\n  - name: sample\n    version: "1.0"\n    url: https://example.invalid/sample\n    sha256: %s\n' "$sha" >"$CP_SRC/tools.yml"
  printf 'settings-A\n' >"$CP_SRC/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: sample\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  cp_pair_51() {
    local settings version
    settings=$(<"$CP_STORE/current/settings.yml")
    version=$(<"$CP_ROOT/tools/sample/current/version")
    printf '%s/%s\n' "${settings#settings-}" "$version"
  }
  assert_eq 'A/1.0' "$(cp_pair_51)" 'the initial settings and tool pair matches'
  printf 'format: 1\ntools:\n  - name: sample\n    version: "2.0"\n    url: https://example.invalid/sample\n    sha256: %s\n' "$sha" >"$CP_SRC2/tools.yml"
  printf 'settings-B\n' >"$CP_SRC2/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: sample\n' >"$CP_SRC2/places.yml"
  ( export CP_FAULT=mixed_pair; cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2" )
  cp_err 1 'a mixed settings and tool generation is refused'
  assert_contains 'mixed version pair' "$(cp_err_field message)" 'the mixed pair refusal names the mismatch'
  assert_contains 'switch verified pair together' "$(cp_err_field action)" 'the mixed pair action names switching the pair'
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'the mixed pair keeps the previous generation active'
  assert_eq 'settings-A' "$(<"$CP_STORE/current/settings.yml")" 'the previous settings bytes stay reachable'
  assert_eq 'A/1.0' "$(cp_pair_51)" 'the reader still observes the previous matched pair'
  [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json ]] ||
    fail 'the refused mixed pair left generated content behind'
  mkdir -p "$CP_ROOT/tools/sample/2.0/bin" || fail 'cannot make the sample 2.0 release'
  chmod 755 "$CP_ROOT/tools/sample/2.0" "$CP_ROOT/tools/sample/2.0/bin" || fail 'cannot set 2.0 folder modes'
  printf '2.0\n' >"$CP_ROOT/tools/sample/2.0/version"
  chmod 444 "$CP_ROOT/tools/sample/2.0/version"
  printf '#!/bin/sh\nprintf "2.0\\n"\n' >"$CP_ROOT/tools/sample/2.0/bin/sample"
  chmod 755 "$CP_ROOT/tools/sample/2.0/bin/sample"
  rm -f "$CP_ROOT/tools/sample/current" || fail 'cannot replace the sample current link'
  ln -s 2.0 "$CP_ROOT/tools/sample/current" || fail 'cannot link sample 2.0'
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq 'settings-B' "$(<"$CP_STORE/current/settings.yml")" 'the verified B settings are published'
  assert_eq 'B/2.0' "$(cp_pair_51)" 'the reader observes the matched B pair after the tool is installed'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the matched pair switches to the new generation'
}

c04_store_fixture() {
  cp_fixture
  printf 'plain\n' >"$CP_SRC/a.txt"
  printf '#!/bin/sh\nexit 0\n' >"$CP_SRC/run"
  chmod 755 "$CP_SRC/run"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: run\n    to: .config/run\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
}

c04_guard_expect() {
  local path=$1 expected=$2 out
  out=$(
    /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rguard - "$CP_ROOT" "$CP_ME" "$CP_T" "$path" "$expected" 2>&1 <<'RUBY'
root, owner, home, path, expected = ARGV
g = UG::Guard.new({ 'account' => { 'name' => 'agent', 'owner' => owner, 'folder' => root } },
                  users: { 'owner' => { uid: Process.uid, home: home }, 'agent' => nil, 'live' => nil })
begin
  g.check_path!(path)
  abort "guard accepted #{path}" unless expected == 'ok'
rescue UG::Error => e
  abort "guard refused #{path}: #{e.message}" if expected == 'ok'
  abort "wrong refusal #{e.message}" unless e.message.include?(expected)
end
RUBY
  ) || fail "guard expectation for $path failed: $out"
}

t_42_52() {
  c04_store_fixture
  bash -n "$UG_REPO_ROOT/tests/proof-drivers/c04-account.sh" || fail 'C04 account proof driver syntax'
  local file=$CP_STORE/current/a.txt
  c04_guard_expect "$file" ok
  chmod 644 "$file" || fail 'cannot make store file writable'
  c04_guard_expect "$file" 'is writable'
}

t_42_53() {
  c04_store_fixture
  local file=$CP_STORE/current/a.txt
  assert_eq 444 "$(stat -f '%Lp' "$file")" 'a placed plain file is read only'
  /usr/bin/ruby -e 'begin; File.open(ARGV[0], File::WRONLY) { |f| f.syswrite("x") }; exit 1; rescue Errno::EACCES, Errno::EPERM; end' "$file" ||
    fail 'a read-only placed file must deny open for write'
}

t_42_54() {
  c04_store_fixture
  local run=$CP_STORE/current/run
  assert_eq 555 "$(stat -f '%Lp' "$run")" 'a placed executable stays executable and read only'
  /usr/bin/ruby -e 'begin; File.open(ARGV[0], File::WRONLY) { |f| f.syswrite("x") }; exit 1; rescue Errno::EACCES, Errno::EPERM; end' "$run" ||
    fail 'a read-only placed executable must deny open for write'
}

t_42_55() {
  c04_store_fixture
  local file=$CP_STORE/current/a.txt
  assert_eq 444 "$(stat -f '%Lp' "$file")" 'a plain placed file mode is exactly 0444'
  /usr/bin/ruby -e 'abort unless (File.stat(ARGV[0]).mode & 0o777) == 0o444' "$file" ||
    fail 'the placed file mode is not exactly read-only'
}

t_42_56() {
  c04_store_fixture
  local file=$CP_STORE/current/a.txt
  chmod 4644 "$file" || fail 'cannot set a special mode bit'
  c04_guard_expect "$file" 'special mode bits'
}

t_42_58() {
  cp_fixture
  local old=$CP_COMMIT new=$CP_COMMIT2
  mkdir -p "$CP_DATA/places" "$CP_STORE/$old" "$CP_STORE/$new" || fail 'cannot make prune fixture folders'
  chmod 700 "$CP_DATA/places" || fail 'cannot protect the manifest folder'
  printf 'old\n' >"$CP_STORE/$old/a"
  printf 'new\n' >"$CP_STORE/$new/a"
  printf '{"format":1,"commit":"%s","source_id":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","links":{},"keys":[],"drop":[]}\n' "$old" >"$CP_DATA/places/$old.json"
  printf '{"format":1,"commit":"%s","source_id":"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","links":{},"keys":[],"drop":[]}\n' "$new" >"$CP_DATA/places/$new.json"
  chmod 600 "$CP_DATA/places/$old.json" "$CP_DATA/places/$new.json"
  touch -t 202001010000 "$CP_STORE/$old/a" "$CP_DATA/places/$old.json" || fail 'cannot age old commit files'
  touch -t 202001010000 "$CP_STORE/$old" || fail 'cannot age old commit folder'
  [[ ! -e $CP_DATA/services.applied.json ]] || fail 'fixture unexpectedly has an applied services record'
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces - "$CP_ROOT" "$CP_STORE" "$CP_DATA" "$old" "$new" <<'RUBY' || fail 'prune_commits raised for a kept previous commit'
root, store, data, old, new = ARGV
config = { 'account' => { 'name' => 'agent', 'owner' => 'owner', 'folder' => root } }
places = UG::Places.new(config, data, store)
places.define_singleton_method(:active_reader?) { |commit| commit == old }
abort 'active_reader stub is not active' unless places.send(:active_reader?, old)
places.send(:prune_commits, new, [old])
RUBY
  [[ -f $CP_DATA/places/$old.json && -d $CP_STORE/$old ]] ||
    fail 'a kept previous commit manifest and folder stay while it is active'
  [[ -f $CP_DATA/places/$new.json && -d $CP_STORE/$new ]] ||
    fail 'the active commit manifest and folder stay'
}

t_73_1() {
  cp_fixture
  cat >"$CP_SRC/values.yml" <<'YAML'
MODEL: model-two
ROOT: /opt/example
YAML
  cat >"$CP_SRC/models.yml" <<'YAML'
# keep comment
model: "@MODEL@"
role: "owner/@MODEL@:high"
root: "@ROOT@"
literal: "@lowercase@"
YAML
  cat >"$CP_SRC/roles.yml" <<'YAML'
keeping:
  role: "owner/@MODEL@:high"
YAML
  cat >"$CP_SRC/places.yml" <<'YAML'
places:
  - from: models.yml
    to: .config/models.yml
    values: values.yml
  - from: roles.yml
    to: .config/roles.yml
    values: values.yml
YAML
  cp_run 0
  cp_ok
  local stored=$CP_STORE/$CP_COMMIT/models.yml before_tree expected
  expected=$'# keep comment\nmodel: "model-two"\nrole: "owner/model-two:high"\n'
  expected+=$'root: "/opt/example"\nliteral: "@lowercase@"'
  assert_eq "$expected" "$(<"$stored")" 'values render in the placed file and keep other bytes'
  assert_eq $'keeping:\n  role: "owner/model-two:high"' "$(<"$CP_STORE/$CP_COMMIT/roles.yml")" \
    'one values file renders several places'
  [[ ! -e $CP_STORE/$CP_COMMIT/values.yml ]] || fail 'the values file is not placed'
  assert_eq 444 "$(/usr/bin/ruby -e 'print((File.stat(ARGV[0]).mode & 0o777).to_s(8))' "$stored")" \
    'the rendered file stays read only'
  cp_run 0
  cp_ok
  assert_eq "$CP_COMMIT" "$(readlink "$CP_STORE/current")" 'a repeated delivery reuses the rendered commit'
  before_tree=$(tree_digest "$CP_ROOT")
  cp "$CP_SRC/models.yml" "$CP_SRC2/models.yml" || fail 'cannot copy the template'
  cp "$CP_SRC/roles.yml" "$CP_SRC2/roles.yml" || fail 'cannot copy the template'
  cp "$CP_SRC/values.yml" "$CP_SRC2/values.yml" || fail 'cannot copy the values'
  cp "$CP_SRC/places.yml" "$CP_SRC2/places.yml" || fail 'cannot copy the places'
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'check mode validates values and changes nothing'
  [[ ! -e $CP_STORE/$CP_COMMIT2 ]] || fail 'check mode wrote a rendered commit'
  printf 'MODEL: model-three\nROOT: /opt/example\n' >"$CP_SRC2/values.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  assert_contains 'owner/model-three:high' "$(<"$CP_STORE/$CP_COMMIT2/roles.yml")" \
    'changed values render a new generation'
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'the new rendered generation is active'
}

t_73_2() {
  cp_fixture
  printf 'stable\n' >"$CP_SRC/stable.txt"
  printf 'places:\n  - from: stable.txt\n    to: .config/stable.txt\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_ok
  local current before_tree
  current=$(readlink "$CP_STORE/current")
  before_tree=$(tree_digest "$CP_ROOT")
  printf 'KNOWN: value\n' >"$CP_SRC2/values.yml"
  printf 'id: "@MISSING@"\n' >"$CP_SRC2/config.yml"
  printf 'places:\n  - from: config.yml\n    to: .config/config.yml\n    values: values.yml\n' >"$CP_SRC2/places.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'an unknown placeholder is refused'
  assert_contains 'unknown placeholder' "$(cp_err_field message)" 'the refusal names the unknown placeholder'
  assert_contains '@MISSING@' "$(cp_err_field message)" 'the refusal names the token'
  assert_eq "$current" "$(readlink "$CP_STORE/current")" 'an unknown placeholder keeps current'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'an unknown placeholder changes nothing'
  [[ ! -e $CP_STORE/$CP_COMMIT2 && ! -e $CP_DATA/places/$CP_COMMIT2.json ]] ||
    fail 'an unknown placeholder wrote a commit or manifest'
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_err 78 'check mode refuses an unknown placeholder'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'a check refusal changes nothing'
}

t_73_3() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n    values: values.yml\n' >"$CP_SRC/places.yml"
  local before_tree
  before_tree=$(tree_digest "$CP_ROOT")
  printf 'bad-name: text\n' >"$CP_SRC/values.yml"
  cp_run 0
  cp_err 78 'an unsafe token name is refused'
  assert_contains 'unsafe token name' "$(cp_err_field message)" 'the unsafe token message names the token rule'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'an unsafe token name changes nothing'
  cat >"$CP_SRC/values.yml" <<'YAML'
TOKEN: "two\nlines"
YAML
  cp_run 0
  cp_err 78 'a value with a newline is refused'
  assert_contains 'must be safe text' "$(cp_err_field message)" 'the unsafe value message names safe text'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'an unsafe value changes nothing'
  cat >"$CP_SRC/values.yml" <<'YAML'
TOKEN: "see @OTHER@"
YAML
  cp_run 0
  cp_err 78 'a value with a placeholder is refused'
  assert_contains 'must be safe text' "$(cp_err_field message)" 'the nested placeholder message names safe text'
  printf 'KNOWN: ok\n' >"$CP_SRC/values.yml"
  printf 'id: "@1BAD@"\n' >"$CP_SRC/a.txt"
  cp_run 0
  cp_err 78 'a malformed placeholder is refused'
  assert_contains 'unknown placeholder' "$(cp_err_field message)" 'a malformed token counts as unknown'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'unsafe values change nothing'
}

t_73_4() {
  cp_fixture
  printf 'a\n' >"$CP_SRC/a.txt"
  printf 'KNOWN: value\n' >"$CP_SRC/values.yml"
  printf 'KNOWN: other\n' >"$CP_SRC/other.yml"
  local before_tree
  before_tree=$(tree_digest "$CP_ROOT")
  cat >"$CP_SRC/places.yml" <<'YAML'
places:
  - from: a.txt
    to: .config/a.txt
    values: values.yml
  - from: a.txt
    to: .config/b.txt
    values: other.yml
YAML
  cp_run 0
  cp_err 78 'one source cannot use two values files'
  assert_contains 'differ in values' "$(cp_err_field message)" 'the values conflict message is shown'
  printf 'places:\n  - from: a.txt\n    values: /etc/passwd\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_err 78 'an absolute values path is refused'
  mkdir -p "$CP_SRC/dir"
  printf 'inside\n' >"$CP_SRC/dir/file"
  printf 'places:\n  - from: dir\n    to: .config/dir\n    values: values.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_err 78 'a folder source cannot use values'
  assert_contains 'values needs a plain file source' "$(cp_err_field message)" \
    'the folder refusal names the plain file rule'
  printf 'places:\n  - from: tool:gh/bin/gh\n    values: values.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_err 78 'a tool source cannot use values'
  assert_contains 'values can be used only with a plain file' "$(cp_err_field message)" \
    'the tool refusal names the plain file rule'
  printf 'places:\n  - from: key:k\n    values: values.yml\n' >"$CP_SRC/places.yml"
  cp_run 0
  cp_err 78 'a key source cannot use values'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n    values: values.yml\n' >"$CP_SRC/places.yml"
  printf -- '- one\n- two\n' >"$CP_SRC/values.yml"
  cp_run 0
  cp_err 78 'a values file that is not a map is refused'
  assert_contains 'must hold a map' "$(cp_err_field message)" 'the values map refusal is named'
  printf 'KNOWN: [unclosed\n' >"$CP_SRC/values.yml"
  cp_run 0
  cp_err 78 'invalid values YAML is refused'
  assert_contains 'is not valid YAML' "$(cp_err_field message)" 'the values YAML refusal is named'
  assert_eq "$before_tree" "$(tree_digest "$CP_ROOT")" 'invalid values declarations change nothing'
  printf 'KNOWN: value\n' >"$CP_SRC/values.yml"
  cp_run 0
  cp_ok
  assert_eq 'a' "$(<"$CP_STORE/$CP_COMMIT/a.txt")" 'values without tokens keep the source bytes'
}

t_74_2() {
  cp_fixture
  local marker=KEYVALUE-SERVICE-SECRET-74-2
  printf '%s\n' "$marker" >"$CP_KEYS/api-token"
  chmod 600 "$CP_KEYS/api-token"
  printf 'format: 1\ntools: []\n' >"$CP_SRC/tools.yml"
  printf 'places: []\n' >"$CP_SRC/places.yml"
  printf 'format: 1\nservices:\n  - name: one\n' >"$CP_SRC/services.yml"
  printf '    run: ["store:app"]\n    when: always\n' >>"$CP_SRC/services.yml"
  printf '    secret_env:\n      TOKEN: api-token\n' >>"$CP_SRC/services.yml"
  export CP_GRANTS='{"api-token":{"audience":"agent","access":"readable"}}'
  cp_run 0 "$CP_KEYS"
  unset CP_GRANTS
  cp_ok
  local key=$CP_STORE/keys/api-token
  assert_eq "$marker" "$(<"$key")" 'the service secret key is copied to the store'
  assert_eq 600 "$(stat -f '%Lp' "$key")" 'the service secret key file is owner only'
  assert_eq " 0: user:$CP_ME allow read" "$(/bin/ls -le "$key" | sed '1d')" \
    'the service secret key grants read to the agent'
  local body
  body=$(<"$CP_DATA/services/$CP_COMMIT.json")
  [[ $body != *"$marker"* ]] || fail 'the service secret value leaked to the services manifest'
  assert_contains 'api-token' "$body" 'the services manifest names the opaque key'
  printf 'format: 1\ntools: []\n' >"$CP_SRC2/tools.yml"
  printf 'places: []\n' >"$CP_SRC2/places.yml"
  printf 'format: 1\nservices:\n  - name: one\n' >"$CP_SRC2/services.yml"
  printf '    run: ["store:app"]\n    when: always\n' >>"$CP_SRC2/services.yml"
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"
  cp_ok
  [[ ! -e $key ]] || fail 'a dropped service secret key stays in the store'
}

t_74_3() {
  cp_fixture
  printf 'VALUE-74-3\n' >"$CP_KEYS/api-token"
  chmod 600 "$CP_KEYS/api-token"
  printf 'format: 1\ntools: []\n' >"$CP_SRC/tools.yml"
  printf 'places: []\n' >"$CP_SRC/places.yml"
  printf 'format: 1\nservices:\n  - name: one\n' >"$CP_SRC/services.yml"
  printf '    run: ["store:app"]\n    when: always\n' >>"$CP_SRC/services.yml"
  printf '    secret_env:\n      TOKEN: api-token\n' >>"$CP_SRC/services.yml"
  export CP_GRANTS='{}'
  cp_run 0 "$CP_KEYS"
  unset CP_GRANTS
  cp_err 77 'an undeclared service secret is refused'
  assert_contains 'services.yml: key not granted' "$(cp_err_field message)" \
    'the refusal names services.yml'
  assert_contains 'ask owner to grant opaque key' "$(cp_err_field action)" \
    'the refusal asks for a grant'
  [[ ! -e $CP_STORE/keys/api-token && ! -e $CP_STORE/current ]] ||
    fail 'a refused service secret reached the store'
  export CP_GRANTS='{"api-token":{"audience":"other","access":"readable"}}'
  cp_run 0 "$CP_KEYS"
  unset CP_GRANTS
  cp_err 77 'a service secret for another audience is refused'
  assert_contains 'mismatched audience' "$(cp_err_field message)" 'the audience mismatch is named'
  export CP_GRANTS='{"api-token":{"audience":"agent","access":"mediated"}}'
  cp_run 0 "$CP_KEYS"
  unset CP_GRANTS
  cp_err 77 'a mediated service secret is refused'
  assert_contains 'owner_only cannot be placed' "$(cp_err_field message)" \
    'the mediated refusal is named'
  export CP_GRANTS='{"api-token":{"audience":"agent","access":"readable"}}'
  cp_run 1 "$CP_KEYS"
  unset CP_GRANTS
  cp_ok
  [[ ! -e $CP_STORE/keys/api-token ]] || fail 'a check preview wrote a service secret key'
}
