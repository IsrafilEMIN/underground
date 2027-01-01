#!/bin/bash

ct_sha() {
  printf '%064d' 0 | tr '0' 'a'
}

ct_validate() {
  printf '%s' "$1" >"$CT_T/doc.json"
  CT_OUT=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$CT_T/doc.json" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'tools')
begin
  doc = JSON.parse(File.read(ARGV[1]))
  out = UG::Tools.validate_list(doc, source: 'tools.yml')
  puts JSON.generate('ok' => true, 'normalized' => out)
rescue UG::Error => e
  puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'text' => e.message)
end
RUBY
) || fail "tools validator crashed: $CT_OUT"
}

ct_valid() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); abort(d.inspect) unless d["ok"]==true' "$CT_OUT" ||
    fail "$1: $CT_OUT"
}

ct_invalid() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(ARGV[0]); exit(d["ok"]==false && d["code"]==78 && d["id"]=="tools-invalid")' "$CT_OUT" ||
    fail "$1: $CT_OUT"
}

t_49_1() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"2.103.3","url":"https://example.invalid/gh.zip","sha256":"'"$sha"'"},{"name":"restic","version":"0.18.0","kind":"tar.gz","url":"https://example.invalid/r.tar.gz","sha256":"'"$sha"'","program":"bin/restic","strip":1,"test":["--version"],"test_seconds":30}]}'
  ct_valid 'a valid list is accepted'
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])["normalized"]
t=d["tools"]
abort unless d["format"]==1 && t.length==2 && t[0]["name"]=="gh" && t[1]["name"]=="restic"
a=t[0]
abort unless a.keys==%w[name version kind url sha256 program strip test test_seconds state]
abort unless a["state"]=="active" && a["kind"]=="bin" && a["program"]=="gh" && a["strip"]==0 && a["test"]==["--version"] && a["test_seconds"]==15
b=t[1]
abort unless b["kind"]=="tar.gz" && b["program"]=="bin/restic" && b["strip"]==1 && b["test"]==["--version"] && b["test_seconds"]==30
' "$CT_OUT" || fail 'normalized entries carry defaults and list order'
}

t_49_2() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  ct_validate '{"tools":[]}'; ct_invalid 'missing format'
  ct_validate '{"format":1}'; ct_invalid 'missing tools list'
  ct_validate '{"format":2,"tools":[]}'; ct_invalid 'wrong format'
  ct_validate '{"format":1,"tools":[],"extra":1}'; ct_invalid 'unknown document field'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'","extra":1}]}'
  ct_invalid 'unknown tool field'
  ct_validate '{"format":1,"tools":[{"name":"result.json","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'reserved store name'
  ct_validate '{"format":1,"tools":[{"name":"Bad","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'bad name'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":1.1,"url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'version must be text'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"latest","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'latest refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"current","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'current refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"CURRENT","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'CURRENT refused on a case-insensitive system'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"Latest","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'Latest refused on a case-insensitive system'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","kind":"exe","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'bad kind'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"http://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'url must use https'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/a b","sha256":"'"$sha"'"}]}'
  ct_invalid 'url cannot hold a space'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https:///a","sha256":"'"$sha"'"}]}'
  ct_invalid 'url needs a host'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/plain","sha256":"'"$sha"'"}]}'
  ct_valid 'an HTTPS host is accepted'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://user:pass@x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'url refuses credentials'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://user@x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'url refuses a user name'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://-bad.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'url host must be valid'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"'"$(printf '%s' "$sha" | tr 'a' 'A')"'"}]}'
  ct_invalid 'sha256 must be lowercase hex'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'"},{"name":"gh","version":"2.0","url":"https://x.invalid/b","sha256":"'"$sha"'"}]}'
  ct_invalid 'duplicate name'
  local many
  many=$(/usr/bin/ruby -rjson -e 'sha="a"*64; puts JSON.generate({"format"=>1,"tools"=>(0...101).map{|i| {"name"=>"t#{i}","version"=>"1.0","url"=>"https://x.invalid/a","sha256"=>sha}}})')
  ct_validate "$many"; ct_invalid 'more than 100 tools'
  local huge
  huge=$(/usr/bin/ruby -rjson -e 'sha="a"*64; url="https://x.invalid/"+("a"*1980); word="x"*199; tools=(0...100).map{|i| {"name"=>"t#{i}","version"=>"1.0","url"=>url,"sha256"=>sha,"test"=>Array.new(20){word}}}; puts JSON.generate({"format"=>1,"tools"=>tools})')
  ct_validate "$huge"; ct_invalid 'a list too large for the 256 KB wish'
}

t_49_3() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  local entry='"name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'"'
  ct_validate '{"format":1,"tools":[{'"$entry"',"program":"../gh"}]}'; ct_invalid 'program cannot contain ..'
  ct_validate '{"format":1,"tools":[{'"$entry"',"program":"/bin/gh"}]}'; ct_invalid 'program cannot be absolute'
  ct_validate '{"format":1,"tools":[{'"$entry"',"program":"bin//gh"}]}'; ct_invalid 'program has an empty part'
  ct_validate '{"format":1,"tools":[{'"$entry"',"program":"bin/./gh"}]}'; ct_invalid 'program has a dot part'
  ct_validate '{"format":1,"tools":[{'"$entry"',"strip":1}]}'; ct_invalid 'strip 1 is refused with bin'
  ct_validate '{"format":1,"tools":[{'"$entry"',"strip":2}]}'; ct_invalid 'strip must be 0 or 1'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test":[]}]}'; ct_invalid 'test needs at least one word'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test":[""]}]}'; ct_invalid 'a test word cannot be empty'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test":["a\tb"]}]}'; ct_invalid 'a test word cannot hold a control character'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test":["'"$(printf '%201s' x | tr ' ' x)"'"]}]}'; ct_invalid 'a test word is at most 200 characters'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test":["--version"],"test_seconds":0}]}'; ct_invalid 'test_seconds starts at 1'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test_seconds":121}]}'; ct_invalid 'test_seconds ends at 120'
  ct_validate '{"format":1,"tools":[{'"$entry"',"test_seconds":"15"}]}'; ct_invalid 'test_seconds must be whole'
  ct_validate '{"format":1,"tools":[{'"$entry"',"kind":"zip","strip":1}]}'; ct_valid 'strip 1 is allowed with zip'
}

t_49_4() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  CT_OUT=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$CT_T" <<'RUBY'
require 'json'
require 'tmpdir'
require File.join(ARGV[0], 'lib', 'tools')
def ok(cond, message)
  abort(message) unless cond
end
def expect_error(message)
  begin
    yield
  rescue UG::Error => e
    abort("#{message}: wrong code #{e.code}") unless e.code == 78 && e.id == 'tools-invalid'
    return
  end
  abort("#{message}: no error")
end
sha = 'a' * 64
commit = '1' * 40
entry = { 'name' => 'gh', 'version' => '1.0', 'url' => 'https://x.invalid/a', 'sha256' => sha }
wish = UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => commit, 'tools' => [entry]))
ok(wish['commit'] == commit && wish['tools'][0]['kind'] == 'bin' && wish['tools'][0]['program'] == 'gh', 'wish defaults')
expect_error('wish bad JSON') { UG::Tools.parse_wish_bytes('{') }
expect_error('wish extra field') { UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => commit, 'tools' => [], 'x' => 1)) }
expect_error('wish commit length') { UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => '1' * 41, 'tools' => [])) }
expect_error('wish only commit') { UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => commit, 'tools' => [{}])) }
expect_error('wish too large') { UG::Tools.parse_wish_bytes('x' * 262_145) }
expect_error('wish duplicate field') { UG::Tools.parse_wish_bytes('{"format":1,"format":1,"commit":"' + commit + '","tools":[]}') }
expect_error('wish duplicate tool field') { UG::Tools.parse_wish_bytes('{"format":1,"commit":"' + commit + '","tools":[{"name":"gh","name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"' + sha + '"}]}') }
base = { 'format' => 1, 'commit' => commit, 'at' => '2026-12-26T04:00:00Z', 'state' => 'done', 'tools' => [{ 'name' => 'gh', 'version' => '1.0', 'exit' => 0, 'text' => '' }] }
r = UG::Tools.parse_result_bytes(JSON.generate(base))
ok(r['state'] == 'done' && r['tools'][0]['exit'] == 0, 'result done')
ok(r['tools'][0].keys == %w[name version exit text], 'a successful entry keeps exactly its fields')
failed = { 'name' => 'gh', 'version' => '2.0', 'exit' => 1, 'text' => 'boom' }
legacy_failed = base.merge('tools' => [failed])
r = UG::Tools.parse_result_bytes(JSON.generate(legacy_failed))
ok(r['tools'][0]['version'] == '2.0' && r['tools'][0]['exit'] == 1 && !r['tools'][0].key?('active_version'), 'a legacy failure keeps the requested version and omits active_version')
r = UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [failed.merge('active_version' => '1.0')])))
ok(r['tools'][0]['version'] == '2.0' && r['tools'][0]['active_version'] == '1.0', 'a failure preserves its requested and active versions')
r = UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [failed.merge('active_version' => nil)])))
ok(r['tools'][0].key?('active_version') && r['tools'][0]['active_version'].nil?, 'a failure preserves a null active version')
expect_error('success cannot hold active_version') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [base['tools'][0].merge('active_version' => '1.0')]))) }
expect_error('success cannot hold a null active_version') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [base['tools'][0].merge('active_version' => nil)]))) }
['', 'latest', 'Current', '1 0', '../1.0', 'a' * 65, 1, true, ['1.0'], { 'version' => '1.0' }].each do |bad|
  expect_error('bad active_version ' + bad.inspect) do
    UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [failed.merge('active_version' => bad)])))
  end
end
refused = { 'format' => 1, 'commit' => '-', 'at' => '2026-12-26T04:00:00Z', 'state' => 'refused', 'tools' => [], 'text' => 'bad wish' }
ok(UG::Tools.parse_result_bytes(JSON.generate(refused))['commit'] == '-', 'refused may use dash commit')
expect_error('refused needs text') { UG::Tools.parse_result_bytes(JSON.generate(refused.reject { |k, _| k == 'text' })) }
expect_error('refused needs empty tools') { UG::Tools.parse_result_bytes(JSON.generate(refused.merge('tools' => base['tools']))) }
expect_error('done cannot use dash commit') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('commit' => '-'))) }
expect_error('done cannot hold top text') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('text' => 'x'))) }
expect_error('bad exit code') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [base['tools'][0].merge('exit' => 256)]))) }
expect_error('non-ASCII tool text') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [base['tools'][0].merge('text' => "caf\u00e9")]))) }
expect_error('long tool text') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [base['tools'][0].merge('text' => 'x' * 301)]))) }
expect_error('bad timestamp') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('at' => '2026-12-26 04:00:00'))) }
expect_error('duplicate result tool') { UG::Tools.parse_result_bytes(JSON.generate(base.merge('tools' => [base['tools'][0], base['tools'][0]]))) }
expect_error('result duplicate field') { UG::Tools.parse_result_bytes(JSON.generate(base).sub('"state":"done"', '"state":"done","state":"done"')) }
Dir.mktmpdir('ct') do |dir|
  root = File.join(dir, 'root')
  Dir.mkdir(root); Dir.mkdir(File.join(root, 'tools'))
  path = File.join(root, 'tools', 'result.json')
  File.write(path, JSON.generate(base)); File.chmod(0o644, path)
  ok(UG::Tools.read_result(root)['state'] == 'done', 'read result')
  File.chmod(0o666, path)
  ok(UG::Tools.read_result(root).nil?, 'open result ignored')
  File.chmod(0o644, path)
  victim = File.join(dir, 'victim.json')
  File.write(victim, JSON.generate(base))
  File.unlink(path)
  File.symlink(victim, path)
  ok(UG::Tools.read_result(root).nil?, 'symlinked result ignored')
end
puts 'ok'
RUBY
) || fail "tools parsers: $CT_OUT"
  [[ $CT_OUT == ok ]] || fail "tools parsers did not finish: $CT_OUT"
}

ct_write_links_stub() {
  cat >>"$CT_ROOT/lib/links.rb" <<'RUBY'
module UG
  class Links
    def initialize(config); end
    def apply(old, fresh, check:, store: nil)
      []
    end
  end
end
RUBY
}

ct_sync_fixture() {
  ug_mktemp_dir
  CT_DIR=$(cd "$UG_TMPDIR" && pwd -P)
  CT_ROOT=$CT_DIR/installation
  CT_CONFIG=$CT_DIR/host.yml
  CT_PUBLISHED=$CT_DIR/status
  export CT_PUBLISHED
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/example.pub]\nsource: file://%s/server.git\nbranch: next\n' "$(ca_test_name "$(id -un)")" "$CT_ROOT" "$CT_DIR" >"$CT_CONFIG"
  mkdir -m 755 "$CT_ROOT" "$CT_ROOT/config" "$CT_PUBLISHED" "$CT_ROOT/wish" || fail 'create installation'
  mkdir -m 700 "$CT_ROOT/owner" || fail 'create private data'
  cp -R "$UG_REPO_ROOT/core/bin" "$UG_REPO_ROOT/core/lib" "$CT_ROOT/" || fail 'stage commands'
  CT_SYNC=$CT_ROOT/bin/ug-sync
  /usr/bin/ruby -i -pe 'gsub("/Users/Shared/underground-status", ENV.fetch("CT_PUBLISHED")); gsub("safe_dir(account[\x27folder\x27], 0,", "safe_dir(account[\x27folder\x27], Process.uid,")' "$CT_SYNC" || fail 'isolate sync'
  ct_write_links_stub
  CT_REPO=$CT_DIR/input
  export GIT_AUTHOR_NAME=example GIT_AUTHOR_EMAIL=example@example.org GIT_COMMITTER_NAME=example GIT_COMMITTER_EMAIL=example@example.org
  git init -q --bare "$CT_DIR/server.git" && git init -q -b next "$CT_REPO" || fail 'create repository'
}

ct_sync_run() {
  CT_RC=0
  CT_OUT=$("$CT_SYNC" --config "$CT_CONFIG" "$@" 2>&1) || CT_RC=$?
}

ct_publish() {
  git -C "$CT_REPO" add . && git -C "$CT_REPO" commit -qm "$1" && git -C "$CT_REPO" push -q "$CT_DIR/server.git" next || fail 'publish config'
}

ct_tools_yml() {
  local path=$1 version=$2 extra=${3:-}
  printf 'format: 1\ntools:\n  - name: gh\n    version: "%s"\n    url: https://example.invalid/gh.zip\n    sha256: %s\n%s' "$version" "$(ct_sha)" "$extra" >"$path"
}

t_49_5() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.103.3"
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'one\n' >"$CT_REPO/item.txt"
  ct_publish one
  ct_sync_run
  assert_eq 0 "$CT_RC" "first sync: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json commit
  commit=$(git -C "$CT_DIR/server.git" rev-parse next)
  [[ -f $wish && ! -L $wish ]] || fail 'sync writes the wish'
  assert_eq 644 "$(stat -f '%Lp' "$wish")" 'wish is mode 644'
  assert_eq "$commit" "$(readlink "$CT_ROOT/config/current")" 'config current moved'
  assert_eq "$commit" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["format"]==1 && d["tools"].length==1 && d["tools"][0]["name"]=="gh" && d["tools"][0]["version"]=="2.103.3" && d["tools"][0]["kind"]=="bin" && d["tools"][0]["program"]=="gh" && d["tools"][0]["strip"]==0 && d["tools"][0]["test"]==["--version"] && d["tools"][0]["test_seconds"]==15; print d["commit"]' "$wish")" 'wish has normalized defaults for the commit'
  touch -t 202001010000 "$wish" || fail 'age the wish'
  local old
  old=$(stat -f '%m' "$wish")
  ct_sync_run
  assert_eq 0 "$CT_RC" "second sync: $CT_OUT"
  assert_eq "$old" "$(stat -f '%m' "$wish")" 'same wish content is not rewritten'
  rm "$CT_REPO/tools.yml"
  printf 'two\n' >"$CT_REPO/item.txt"
  ct_publish deleted
  ct_sync_run
  assert_eq 78 "$CT_RC" "sync after deleting tools.yml is refused: $CT_OUT"
  assert_contains 'missing tools.yml' "$CT_OUT" 'missing tools.yml is named'
  assert_eq "$commit" "$(readlink "$CT_ROOT/config/current")" 'missing tools.yml keeps the current delivery'
  assert_eq "$commit" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["tools"].length==1 && d["tools"][0]["version"]=="2.103.3"; print d["commit"]' "$wish")" 'missing tools.yml keeps the prior wish'
  assert_eq one "$(<"$CT_ROOT/config/current/item.txt")" 'missing tools.yml delivers no new content'
  printf 'format: 1\ntools: []\n' >"$CT_REPO/tools.yml"
  printf 'two\n' >"$CT_REPO/item.txt"
  ct_publish notools
  ct_sync_run
  assert_eq 0 "$CT_RC" "sync with an empty tools list: $CT_OUT"
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit 1 unless d["tools"]==[] && d["format"]==1; print d["commit"]' "$wish")" 'an empty tools list writes an empty wish'
  assert_eq two "$(<"$CT_ROOT/config/current/item.txt")" 'config is delivered with an empty wish'
}

t_49_6() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.103.3"
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'one\n' >"$CT_REPO/item.txt"
  ct_publish one
  ct_sync_run --check
  assert_eq 0 "$CT_RC" "check config: $CT_OUT"
  [[ ! -e $CT_ROOT/wish/tools.json && ! -e $CT_ROOT/config/current ]] || fail 'check wrote a wish or switched config'
  ct_sync_run
  assert_eq 0 "$CT_RC" "deliver config: $CT_OUT"
  local first wish=$CT_ROOT/wish/tools.json before
  first=$(readlink "$CT_ROOT/config/current")
  before=$(/usr/bin/ruby -rjson -e 'print JSON.generate(JSON.parse(File.read(ARGV[0])))' "$wish")
  printf 'format: 1\ntools:\n  - name: gh\n    version: "2.103.3"\n    url: https://example.invalid/gh.zip\n    sha256: %s\n    extra: 1\n' "$(ct_sha)" >"$CT_REPO/tools.yml"
  printf 'two\n' >"$CT_REPO/item.txt"
  ct_publish badtools
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "invalid tools list fails: $CT_OUT"
  assert_contains 'tools-invalid' "$CT_OUT" 'invalid tools list names the problem'
  assert_eq "$first" "$(readlink "$CT_ROOT/config/current")" 'invalid tools list switches no config'
  assert_eq one "$(<"$CT_ROOT/config/current/item.txt")" 'invalid tools list keeps old content'
  assert_eq "$before" "$(/usr/bin/ruby -rjson -e 'print JSON.generate(JSON.parse(File.read(ARGV[0])))' "$wish")" 'invalid tools list keeps the old wish'
  assert_contains '"id":"tools-invalid"' "$(<"$CT_PUBLISHED/underground.json")" 'invalid tools list reaches the status'
  ct_tools_yml "$CT_REPO/tools.yml" "2.103.3"
  printf 'three\n' >"$CT_REPO/item.txt"
  ct_publish goodtools
  rm -f "$CT_ROOT/wish/tools.json" && rmdir "$CT_ROOT/wish" || fail 'remove wish folder'
  ct_sync_run
  assert_eq 0 "$CT_RC" "missing wish folder still delivers: $CT_OUT"
  assert_eq three "$(<"$CT_ROOT/config/current/item.txt")" 'missing wish folder still switches config'
  assert_contains '"id":"wish-missing"' "$(<"$CT_PUBLISHED/underground.json")" 'missing wish folder reaches the status'
  mkdir -m 755 "$CT_ROOT/wish" || fail 'restore wish folder'
  ct_sync_run
  assert_eq 0 "$CT_RC" "restored wish folder: $CT_OUT"
  [[ -f $wish ]] || fail 'restored wish folder receives the wish'
  assert_eq "$(readlink "$CT_ROOT/config/current")" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["format"]==1 && d["tools"].length==1 && d["tools"][0]["name"]=="gh" && d["tools"][0]["version"]=="2.103.3"; print d["commit"]' "$wish")" 'restored wish is written for the active commit'
  /usr/bin/ruby -rjson -e 'exit 1 if (JSON.parse(File.read(ARGV[0]))["messages"] || []).any? { |m| m["id"] == "wish-missing" }' "$CT_PUBLISHED/underground.json" || fail 'restored wish folder clears wish-missing'
}

ct_place_fixture() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  CT_PLACE_ROOT=$CT_T/root
  CT_PLACE_STORE=$CT_PLACE_ROOT/config
  CT_PLACE_DATA=$CT_PLACE_ROOT/owner
  CT_PLACE_SRC=$CT_T/src
  CT_PLACE_OUT=$CT_T/out.json
  CT_PLACE_CALLS=$CT_T/calls.json
  CT_COMMIT1=0123456789abcdef0123456789abcdef01234567
  CT_COMMIT2=89abcdef0123456789abcdef0123456789abcdef
  CT_COMMIT3=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  CT_COMMIT4=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  mkdir -p "$CT_PLACE_ROOT" "$CT_PLACE_STORE" "$CT_PLACE_DATA" "$CT_PLACE_SRC" "$CT_PLACE_ROOT/tools/gh/2.0/bin" "$CT_PLACE_ROOT/tools/gh/3.0/bin" || fail 'make place fixture'
  chmod 755 "$CT_PLACE_ROOT" "$CT_PLACE_STORE"
  chmod 700 "$CT_PLACE_DATA"
  printf 'tool-v1\n' >"$CT_PLACE_ROOT/tools/gh/2.0/bin/gh"
  printf 'tool-v2\n' >"$CT_PLACE_ROOT/tools/gh/3.0/bin/gh"
  chmod 755 "$CT_PLACE_ROOT/tools/gh/2.0/bin/gh" "$CT_PLACE_ROOT/tools/gh/3.0/bin/gh"
  ln -s 2.0 "$CT_PLACE_ROOT/tools/gh/current"
  cat >"$CT_T/harness.rb" <<'RUBY'
require 'json'
require 'etc'
require 'places'
module UG
  class Links
    def initialize(config); end
    def apply(old_links, new_links, check: false, store: nil)
      calls = ENV['CT_CALLS']
      if calls
        list = File.exist?(calls) ? JSON.parse(File.read(calls)) : []
        list << { 'old' => old_links, 'new' => new_links, 'check' => check ? true : false }
        File.write(calls, JSON.generate(list))
      end
      return [] if check
      []
    end
  end
end
root, store, data, src, commit, check = ARGV
origin = File.join(root, 'origin')
Dir.mkdir(origin) unless File.exist?(origin)
me = Etc.getpwuid(Process.uid).name
config = { 'account' => { 'name' => me, 'owner' => me, 'folder' => root, 'login_keys' => [File.join(root, 'id.pub')] }, 'source' => origin, 'branch' => 'next' }
begin
  result = UG::Places.new(config, data, store).deliver(src, commit, check: check == '1')
  puts JSON.generate(result)
rescue UG::Error => e
  puts JSON.generate('error' => { 'code' => e.code, 'id' => e.id, 'message' => e.message })
end
RUBY
  export CT_CALLS="$CT_PLACE_CALLS"
}

ct_place_run() {
  local commit=$1
  : >"$CT_PLACE_OUT"
  rm -f "$CT_PLACE_CALLS"
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$CT_T/harness.rb" \
    "$CT_PLACE_ROOT" "$CT_PLACE_STORE" "$CT_PLACE_DATA" "$CT_PLACE_SRC" "$commit" 0 \
    >"$CT_PLACE_OUT" 2>"$CT_T/err" || fail "places helper crashed: $(<"$CT_T/err")"
}

ct_place_field() {
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print Array(d[ARGV[1]]).join("|")' "$CT_PLACE_OUT" "$1"
}

ct_place_error() {
  local code
  code=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d.fetch("error",{})["code"].to_s' "$CT_PLACE_OUT")
  assert_eq "$1" "$code" "$2"
}

t_49_7() {
  ct_place_fixture
  printf 'old settings\n' >"$CT_PLACE_SRC/settings.yml"
  printf 'tool:gh version 2\n' >"$CT_PLACE_SRC/version.txt"
  printf 'format: 1\ntools:\n  - name: gh\n    version: "2.0"\n    url: https://example.invalid/gh.zip\n    sha256: %s\n' "$(ct_sha)" >"$CT_PLACE_SRC/tools.yml"
  printf 'places:\n  - from: tool:gh/bin/gh\n    to: .local/bin/gh\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh\n' >"$CT_PLACE_SRC/places.yml"
  ct_place_run "$CT_COMMIT1"
  [[ $(<"$CT_PLACE_OUT") != *'"error"'* ]] || fail "tool place failed: $(<"$CT_PLACE_OUT")"
  assert_eq '.config/settings.yml|.local/bin/gh' "$(ct_place_field placed)" 'tool place and settings are placed'
  assert_eq '' "$(ct_place_field held)" 'nothing held when the tool matches'
  assert_eq 555 "$(stat -f '%Lp' "$CT_PLACE_STORE/$CT_COMMIT1/tool/gh/bin/gh")" 'tool file is stored executable and read only'
  assert_eq 'tool-v1' "$(tail -n 1 "$CT_PLACE_STORE/$CT_COMMIT1/tool/gh/bin/gh")" 'tool place copies the installed tool file'
  assert_eq true "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["had_tools"]' "$CT_PLACE_DATA/places/$CT_COMMIT1.json")" 'manifest records that tools.yml was present'
  local first_new
  first_new=$(/usr/bin/ruby -rjson -e 'l=JSON.parse(File.read(ARGV[0])); m=l[0]["new"]; print [m[".config/settings.yml"],m[".local/bin/gh"]].join("|")' "$CT_PLACE_CALLS")
  assert_eq "$CT_PLACE_STORE/current/settings.yml|$CT_PLACE_STORE/current/tool/gh/bin/gh" "$first_new" 'links point through current into the stored tool place'
  rm "$CT_PLACE_ROOT/tools/gh/current"
  ln -s 3.0 "$CT_PLACE_ROOT/tools/gh/current"
  printf 'new settings\n' >"$CT_PLACE_SRC/settings.yml"
  printf 'tool:gh version 3\n' >"$CT_PLACE_SRC/version.txt"
  ct_place_run "$CT_COMMIT2"
  [[ $(<"$CT_PLACE_OUT") != *'"error"'* ]] || fail "held tool place failed: $(<"$CT_PLACE_OUT")"
  local gen2
  gen2=$(readlink "$CT_PLACE_STORE/current")
  [[ $gen2 =~ ^[0-9a-f]{64}$ && $gen2 != "$CT_COMMIT2" ]] || fail 'held tool place uses a generation'
  assert_eq '' "$(ct_place_field placed)" 'a held tool place is not placed'
  assert_eq '.config/settings.yml|.local/bin/gh' "$(ct_place_field held)" 'new tool version holds config and tool place'
  assert_eq 'old settings' "$(<"$CT_PLACE_STORE/$gen2/settings.yml")" 'held config keeps the previous content'
  assert_eq 'tool-v1' "$(tail -n 1 "$CT_PLACE_STORE/$gen2/tool/gh/bin/gh")" 'held tool place keeps the previous tool content'
  assert_eq "$CT_COMMIT2" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_PLACE_DATA/places/$gen2.json")" 'held manifest records the real commit'
  rm "$CT_PLACE_ROOT/tools/gh/current"
  ln -s 3.0 "$CT_PLACE_ROOT/tools/gh/current"
  printf 'format: 1\ntools:\n  - name: gh\n    version: "3.0"\n    url: https://example.invalid/gh.zip\n    sha256: %s\n' "$(ct_sha)" >"$CT_PLACE_SRC/tools.yml"
  printf 'newest settings\n' >"$CT_PLACE_SRC/settings.yml"
  ct_place_run "$CT_COMMIT3"
  [[ $(<"$CT_PLACE_OUT") != *'"error"'* ]] || fail "recovered tool place failed: $(<"$CT_PLACE_OUT")"
  assert_eq "$CT_COMMIT3" "$(readlink "$CT_PLACE_STORE/current")" 'current returns to the real commit after release'
  [[ -d $CT_PLACE_STORE/$gen2 ]] || fail 'the held generation stays after release'
  assert_eq '.config/settings.yml|.local/bin/gh' "$(ct_place_field placed)" 'tool place is placed once the version matches'
  assert_eq '' "$(ct_place_field held)" 'held items clear after the version matches'
  assert_eq 'tool-v2' "$(tail -n 1 "$CT_PLACE_STORE/$CT_COMMIT3/tool/gh/bin/gh")" 'tool place copies the new tool version'
  assert_eq 'newest settings' "$(<"$CT_PLACE_STORE/$CT_COMMIT3/settings.yml")" 'held config moves to the new content'
  printf 'places:\n  - from: tool:gh\n' >"$CT_PLACE_SRC/places.yml"
  ct_place_run "$CT_COMMIT4"
  ct_place_error 78 'tool place needs a name and path'
  printf 'places:\n  - from: tool:gh/../x\n' >"$CT_PLACE_SRC/places.yml"
  ct_place_run "$CT_COMMIT4"
  ct_place_error 78 'tool place refuses a dotdot path'
  printf 'places:\n  - from: tool:result.json/bin\n' >"$CT_PLACE_SRC/places.yml"
  ct_place_run "$CT_COMMIT4"
  ct_place_error 78 'tool place refuses the reserved result.json name'
  printf 'places:\n  - from: tool:install.log/bin\n' >"$CT_PLACE_SRC/places.yml"
  ct_place_run "$CT_COMMIT4"
  ct_place_error 78 'tool place refuses the reserved install.log name'
  rm "$CT_PLACE_ROOT/tools/gh/3.0/bin/gh"
  ln -s /etc/passwd "$CT_PLACE_ROOT/tools/gh/3.0/bin/gh"
  printf 'places:\n  - from: tool:gh/bin/gh\n' >"$CT_PLACE_SRC/places.yml"
  ct_place_run "$CT_COMMIT4"
  ct_place_error 77 'tool place refuses a link in the tool file'
}

ct_status_record() {
  CT_REC=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$CT_STATUS_CONFIG" "$CT_STATUS_DATA" "$CT_STATUS_PUB" "${1:-}" <<'RUBY'
require 'json'
core, cfg_path, data, pub, extra = ARGV
require File.join(core, 'lib', 'messages')
cfg = UG.config(cfg_path)
result = extra.empty? ? {} : JSON.parse(extra)
status = UG::Messages.new(cfg, data, pub).record(commit: nil, result: result, error: nil)
puts JSON.generate(status)
RUBY
) || fail 'messages record failed'
}

ct_status_result() {
  /usr/bin/ruby -rjson -e 'File.write(ARGV[0], JSON.generate(JSON.parse(ARGV[1])))' "$CT_STATUS_ROOT/tools/result.json" "$1" || fail 'write result'
  chmod 644 "$CT_STATUS_ROOT/tools/result.json"
}

ct_status_no_message() {
  /usr/bin/ruby -rjson -e 'exit 1 if (JSON.parse(ARGV[0])["messages"] || []).any? { |m| m["id"] == ARGV[1] }' "$CT_REC" "$1" || fail "$2"
}

t_49_8() {
  ug_mktemp_dir
  CT_STATUS_ROOT=$UG_TMPDIR/root
  CT_STATUS_DATA=$CT_STATUS_ROOT/owner
  CT_STATUS_PUB=$UG_TMPDIR/status/underground.json
  CT_STATUS_CONFIG=$UG_TMPDIR/host.yml
  mkdir -p "$CT_STATUS_ROOT/owner" "$CT_STATUS_ROOT/wish" "$CT_STATUS_ROOT/tools" "$UG_TMPDIR/status" || fail 'make status fixture'
  chmod 700 "$CT_STATUS_DATA"
  chmod 755 "$CT_STATUS_ROOT" "$CT_STATUS_ROOT/wish" "$CT_STATUS_ROOT/tools" "$UG_TMPDIR/status"
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' "$(ca_test_name "$(id -un)")" "$CT_STATUS_ROOT" >"$CT_STATUS_CONFIG"
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  /usr/bin/ruby -rjson -e '
sha="a"*64
tools=[["gh","2.103.3"],["bad","1.0"]].map{|n,v| {"name"=>n,"version"=>v,"kind"=>"bin","url"=>"https://example.invalid/#{n}","sha256"=>sha,"program"=>n,"strip"=>0,"test"=>["--version"],"test_seconds"=>15}}
File.write(ARGV[0], JSON.generate({"format"=>1,"commit"=>ARGV[1],"tools"=>tools}))
' "$CT_STATUS_ROOT/wish/tools.json" "$c1" || fail 'write wish'
  chmod 644 "$CT_STATUS_ROOT/wish/tools.json"
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:00:00Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""},{"name":"bad","version":"1.0","exit":1,"text":"boom"}]}'
  ct_status_record
  assert_contains '"state":"attention"' "$CT_REC" 'a failed tool needs attention'
  assert_contains '"id":"tool-failed:bad"' "$CT_REC" 'a failed tool has its own message'
  assert_contains 'failed with exit 1: boom' "$CT_REC" 'the failed tool message gives exit and text'
  [[ $CT_REC != *'active version'* ]] || fail 'a legacy failure adds no active version clause'
  assert_contains '"name":"tool gh","text":"2.103.3"' "$CT_REC" 'a tool with exit 0 gives one fact'
  [[ $CT_REC != *'"name":"tool bad"'* ]] || fail 'a failed tool gives no fact'
  ct_status_no_message tools-late 'a done result is not late'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-status exits 1 for attention'
  assert_contains 'tool gh: 2.103.3' "$out" 'ug-status shows the tool fact in plain text'
  assert_contains 'failed with exit 1: boom' "$out" 'ug-status shows the readonly failure reason'
  [[ $out != *'active version'* ]] || fail 'ug-status adds no active version clause for a legacy failure'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:00:30Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""},{"name":"bad","version":"1.0","exit":1,"text":"boom","active_version":"0.9.7"}]}'
  ct_status_record
  assert_contains '"id":"tool-failed:bad"' "$CT_REC" 'a failed tool with an active version has its message'
  assert_contains 'failed with exit 1; active version 0.9.7: boom' "$CT_REC" 'a failed tool reports its active version before the detail'
  [[ $CT_REC != *'no active version'* ]] || fail 'a string active version is not reported as absent'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-status exits 1 for a failure with an active version'
  assert_contains 'failed with exit 1; active version 0.9.7: boom' "$out" 'ug-status shows the active version clause'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:00:40Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""},{"name":"bad","version":"1.0","exit":1,"text":"boom","active_version":null}]}'
  ct_status_record
  assert_contains '"id":"tool-failed:bad"' "$CT_REC" 'a failed tool with no active version has its message'
  assert_contains 'failed with exit 1; no active version: boom' "$CT_REC" 'a failed tool reports no active version before the detail'
  [[ $CT_REC != *'active version 0'* ]] || fail 'a null active version is not reported as a version'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-status exits 1 for a failure with no active version'
  assert_contains 'failed with exit 1; no active version: boom' "$out" 'ug-status shows the no active version clause'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:00:50Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""},{"name":"bad","version":"1.0","exit":1,"text":"boom","active_version":"latest"}]}'
  ct_status_record
  ct_status_no_message tool-failed:bad 'an invalid active version ignores the whole result'
  [[ $CT_REC != *'active version'* ]] || fail 'an invalid active version adds no status text'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:01:00Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""},{"name":"bad","version":"1.1","exit":0,"text":""}]}'
  ct_status_record
  assert_contains '"state":"ok"' "$CT_REC" 'a fixed result clears the tool failure'
  assert_contains '"name":"tool bad","text":"1.1"' "$CT_REC" 'a recovered tool adds its fact'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:02:00Z","state":"refused","tools":[],"text":"unknown field extra"}'
  ct_status_record
  assert_contains '"id":"tools-refused"' "$CT_REC" 'a refused wish has its message'
  assert_contains 'unknown field extra' "$CT_REC" 'the refused message gives the reason'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:03:00Z","state":"working","tools":[{"name":"gh","version":"2.103.3","exit":69,"text":"unreachable"},{"name":"bad","version":"1.1","exit":0,"text":""}]}'
  touch -t 202001010000 "$CT_STATUS_ROOT/wish/tools.json" || fail 'age the wish'
  ct_status_record
  assert_contains '"id":"tool-failed:gh"' "$CT_REC" 'exit 69 after 15 minutes becomes a failure'
  assert_contains '"id":"tools-late"' "$CT_REC" 'an unfinished wish after 15 minutes is late'
  [[ $CT_REC != *'"name":"tool gh"'* ]] || fail 'an exit 69 tool gives no fact'
  touch "$CT_STATUS_ROOT/wish/tools.json" || fail 'unage the wish'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:04:00Z","state":"working","tools":[{"name":"gh","version":"2.103.3","exit":69,"text":"unreachable"},{"name":"bad","version":"1.1","exit":0,"text":""}]}'
  ct_status_record
  ct_status_no_message tool-failed:gh 'exit 69 waits 15 minutes before a failure message'
  ct_status_no_message tools-late 'a fresh unfinished wish is not late yet'
  ct_status_record '{"tool_problems":[{"id":"wish-missing","text":"the wish folder is missing","do":"run ug-setup to create the wish folder"}]}'
  assert_contains '"id":"wish-missing"' "$CT_REC" 'wish-missing reaches the status'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:05:00Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""},{"name":"bad","version":"1.1","exit":0,"text":""}]}'
  ct_status_record
  assert_contains '"state":"ok"' "$CT_REC" 'wish-missing clears when the folder recovers'
  printf '{"format":1,"commit":"%s","tools":[]}\n' "$c2" >"$CT_STATUS_ROOT/wish/tools.json"
  chmod 644 "$CT_STATUS_ROOT/wish/tools.json"
  touch "$CT_STATUS_ROOT/wish/tools.json" || fail 'fresh wish for old result'
  ct_status_record
  assert_contains '"state":"ok"' "$CT_REC" 'an old result commit is ignored'
  [[ $CT_REC != *'"name":"tool gh"'* ]] || fail 'an old result commit gives no tool facts'
  touch -t 202001010000 "$CT_STATUS_ROOT/wish/tools.json" || fail 'age the new wish'
  ct_status_record
  assert_contains '"id":"tools-late"' "$CT_REC" 'no done result for the new wish becomes late'
}

t_49_9() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'settings A\n' >"$CT_REPO/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh@2.0\n  - from: tool:gh/bin/gh\n    to: .local/bin/gh\n' >"$CT_REPO/places.yml"
  ct_publish A
  local A B gen_a gen_b before
  local wish=$CT_ROOT/wish/tools.json
  A=$(git -C "$CT_DIR/server.git" rev-parse next)
  ct_sync_run
  assert_eq 0 "$CT_RC" "held commit sync: $CT_OUT"
  gen_a=$(readlink "$CT_ROOT/config/current")
  [[ $gen_a =~ ^[0-9a-f]{64}$ && $gen_a != "$A" ]] || fail 'held snapshot uses a 64 hex generation'
  [[ ! -e $CT_ROOT/config/$A ]] || fail 'held snapshot does not use the real commit folder'
  assert_eq "$A" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_ROOT/owner/places/$gen_a.json")" 'held manifest records the real commit'
  assert_eq "$A" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["commit"]' "$wish")" 'wish uses the real commit'
  assert_contains "\"delivered commit\",\"text\":\"$A\"" "$(<"$CT_PUBLISHED/underground.json")" 'status uses the real commit'
  before=$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')
  ct_sync_run
  assert_eq 0 "$CT_RC" "repeated held sync: $CT_OUT"
  assert_eq "$gen_a" "$(readlink "$CT_ROOT/config/current")" 'repeated held sync reuses the same generation'
  assert_eq "$before" "$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')" 'repeated held sync adds no generation folder'
  printf 'junk\n' >"$CT_ROOT/config/$gen_a/junk"
  chmod 444 "$CT_ROOT/config/$gen_a/junk"
  ct_sync_run
  assert_eq 78 "$CT_RC" "a corrupt held generation is refused: $CT_OUT"
  assert_eq "$gen_a" "$(readlink "$CT_ROOT/config/current")" 'corrupt held generation keeps current'
  rm -f "$CT_ROOT/config/$gen_a/junk"
  printf 'settings B\n' >"$CT_REPO/settings.yml"
  ct_publish B
  B=$(git -C "$CT_DIR/server.git" rev-parse next)
  ct_sync_run
  assert_eq 0 "$CT_RC" "child commit from a held generation: $CT_OUT"
  gen_b=$(readlink "$CT_ROOT/config/current")
  [[ $gen_b =~ ^[0-9a-f]{64}$ && $gen_b != "$B" && $gen_b != "$gen_a" ]] || fail 'held child uses a new generation'
  assert_eq "$B" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_ROOT/owner/places/$gen_b.json")" 'child held manifest records the real commit'
  [[ -d $CT_ROOT/config/$gen_a ]] || fail 'the earlier held generation stays'
  mkdir -p "$CT_ROOT/tools/gh/2.0/bin" || fail 'install tool folder'
  printf 'tool-v1\n' >"$CT_ROOT/tools/gh/2.0/bin/gh"
  chmod 755 "$CT_ROOT/tools/gh/2.0/bin/gh"
  ln -s 2.0 "$CT_ROOT/tools/gh/current"
  ct_sync_run
  assert_eq 0 "$CT_RC" "same commit after tool arrives: $CT_OUT"
  assert_eq "$B" "$(readlink "$CT_ROOT/config/current")" 'same commit switches to the real commit folder'
  assert_eq 'settings B' "$(<"$CT_ROOT/config/$B/settings.yml")" 'the new content is placed under the real commit'
  assert_eq 'tool-v1' "$(<"$CT_ROOT/config/$B/tool/gh/bin/gh")" 'the tool place is placed under the real commit'
  assert_eq 555 "$(stat -f '%Lp' "$CT_ROOT/config/$B/tool/gh/bin/gh")" 'placed tool file stays read only and executable'
  [[ -d $CT_ROOT/config/$gen_a && -d $CT_ROOT/config/$gen_b ]] || fail 'older generation folders stay after the switch'
  assert_eq "$B" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_ROOT/owner/places/$B.json")" 'real commit manifest records the real commit'
  assert_eq "$B" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["tools"].length==1 && d["tools"][0]["version"]=="2.0"; print d["commit"]' "$wish")" 'wish keeps the real commit after the tool arrives'
  [[ $(<"$CT_PUBLISHED/underground.json") == *'"state":"ok"'* ]] || fail 'status is ok after the held items clear'
  chmod 644 "$CT_ROOT/config/$B/settings.yml" || fail 'open the stored setting for a tamper test'
  printf 'tampered\n' >"$CT_ROOT/config/$B/settings.yml"
  chmod 444 "$CT_ROOT/config/$B/settings.yml"
  ct_sync_run
  assert_eq 78 "$CT_RC" "a stale commit folder is refused: $CT_OUT"
  assert_eq "$B" "$(readlink "$CT_ROOT/config/current")" 'a stale commit folder keeps current'
  assert_eq tampered "$(<"$CT_ROOT/config/$B/settings.yml")" 'a stale commit folder is not overwritten'
}

t_49_10() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.103.3"
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'one\n' >"$CT_REPO/item.txt"
  ct_publish one
  ct_sync_run
  assert_eq 0 "$CT_RC" "sync with a list: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json commit commit2
  [[ -f $wish ]] || fail 'the list writes a wish'
  rm -f "$wish" && rmdir "$CT_ROOT/wish" || fail 'remove the wish folder'
  rm "$CT_REPO/tools.yml"
  printf 'two\n' >"$CT_REPO/item.txt"
  ct_publish deleted
  ct_sync_run
  assert_eq 78 "$CT_RC" "deleting the list with a broken wish folder is refused: $CT_OUT"
  assert_contains 'missing tools.yml' "$CT_OUT" 'the missing list is named'
  assert_eq one "$(<"$CT_ROOT/config/current/item.txt")" 'a refused deletion delivers nothing'
  [[ ! -e $wish ]] || fail 'a refused deletion writes no wish'
  printf 'format: 1\ntools: []\n' >"$CT_REPO/tools.yml"
  printf 'three\n' >"$CT_REPO/item.txt"
  ct_publish notools
  commit2=$(git -C "$CT_DIR/server.git" rev-parse next)
  ct_sync_run
  assert_eq 0 "$CT_RC" "an empty list with a broken wish folder delivers: $CT_OUT"
  assert_eq three "$(<"$CT_ROOT/config/current/item.txt")" 'config is delivered when the empty wish cannot be written'
  assert_contains '"id":"wish-missing"' "$(<"$CT_PUBLISHED/underground.json")" 'a failed wish write shows wish-missing'
  assert_eq "$commit2" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_ROOT/owner/places/$commit2.json")" 'the manifest keeps the real commit'
  mkdir -m 755 "$CT_ROOT/wish" || fail 'restore the wish folder'
  ct_sync_run
  assert_eq 0 "$CT_RC" "restored wish folder writes the empty wish: $CT_OUT"
  [[ -f $wish ]] || fail 'the restored folder receives the empty wish'
  assert_eq "$commit2" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["format"]==1 && d["tools"]==[]; print d["commit"]' "$wish")" 'the retried write names the active commit'
  [[ $(<"$CT_PUBLISHED/underground.json") == *'"state":"ok"'* ]] || fail 'wish recovery clears the status'
  /usr/bin/ruby -rjson -e 'exit 1 if (JSON.parse(File.read(ARGV[0]))["messages"] || []).any? { |m| m["id"] == "wish-missing" }' "$CT_PUBLISHED/underground.json" || fail 'wish recovery removes wish-missing'
}

t_49_11() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places: [{from: settings.yml, to: .config/settings.yml}]\n' >"$CT_REPO/places.yml"
  printf 'old settings\n' >"$CT_REPO/settings.yml"
  ct_publish P
  ct_sync_run
  local P A gen1 gen2 legacy_manifest before C D c_manifest d_manifest
  assert_eq 0 "$CT_RC" "base sync: $CT_OUT"
  P=$(readlink "$CT_ROOT/config/current")
  printf 'new settings\n' >"$CT_REPO/settings.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh@2.0\n' >"$CT_REPO/places.yml"
  ct_publish A
  A=$(git -C "$CT_DIR/server.git" rev-parse next)
  mkdir -m 755 "$CT_ROOT/config/$A" || fail 'make legacy commit folder'
  cp "$CT_ROOT/config/$P/settings.yml" "$CT_ROOT/config/$A/settings.yml"
  chmod 444 "$CT_ROOT/config/$A/settings.yml"
  /usr/bin/ruby -rjson - "$CT_ROOT/owner/places/$P.json" "$CT_ROOT/owner/places/$A.json" "$A" <<'RUBY'
src, dst, commit = ARGV
doc = JSON.parse(File.read(src))
doc['commit'] = commit
['had_tools', 'wish_pending', 'real_commit', 'tree_hash'].each { |k| doc.delete(k) }
File.write(dst, JSON.generate(doc))
RUBY
  chmod 600 "$CT_ROOT/owner/places/$A.json"
  legacy_manifest=$(<"$CT_ROOT/owner/places/$A.json")
  rm "$CT_ROOT/config/current" && ln -s "$A" "$CT_ROOT/config/current"
  ct_sync_run
  assert_eq 0 "$CT_RC" "held sync from a legacy snapshot: $CT_OUT"
  gen1=$(readlink "$CT_ROOT/config/current")
  [[ $gen1 =~ ^[0-9a-f]{64}$ && $gen1 != "$A" ]] || fail 'legacy held sync moves to a generation'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/$A/settings.yml")" 'the legacy snapshot stays until release'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/$gen1/settings.yml")" 'the legacy held content is kept in the generation'
  assert_eq "$A" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_ROOT/owner/places/$gen1.json")" 'the generation manifest records the real commit'
  mkdir -p "$CT_ROOT/tools/gh/2.0/bin" || fail 'install legacy tool folder'
  printf 'tool-v1\n' >"$CT_ROOT/tools/gh/2.0/bin/gh"
  chmod 755 "$CT_ROOT/tools/gh/2.0/bin/gh"
  ln -s 2.0 "$CT_ROOT/tools/gh/current"
  ct_sync_run
  assert_eq 0 "$CT_RC" "legacy release on the same commit: $CT_OUT"
  gen2=$(readlink "$CT_ROOT/config/current")
  [[ $gen2 =~ ^[0-9a-f]{64}$ && $gen2 != "$A" && $gen2 != "$gen1" ]] || fail 'legacy release publishes the released tree under a generation'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/$A/settings.yml")" 'the legacy folder stays unchanged'
  assert_eq "$legacy_manifest" "$(<"$CT_ROOT/owner/places/$A.json")" 'the legacy manifest stays unchanged'
  assert_eq 'new settings' "$(<"$CT_ROOT/config/$gen2/settings.yml")" 'the released tree is published under the generation'
  assert_eq "$A" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["real_commit"]=="'"$A"'" && d["tree_hash"].is_a?(String) && d["tree_hash"].length==64; print d["real_commit"]' "$CT_ROOT/owner/places/$gen2.json")" 'the released generation manifest records the real commit'
  assert_eq "$A" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["commit"]' "$CT_ROOT/wish/tools.json")" 'wish keeps the real commit after legacy release'
  assert_contains "\"delivered commit\",\"text\":\"$A\"" "$(<"$CT_PUBLISHED/underground.json")" 'status keeps the real commit after legacy release'
  local extra
  extra=$(/usr/bin/ruby - "$CT_ROOT/config" "$A" "$P" "$gen1" "$gen2" <<'RUBY'
root, a, p, g1, g2 = ARGV
puts (Dir.children(root) - %w[current keys services.json services-agent.json] - [a, p, g1, g2]).join('|')
RUBY
)
  assert_eq '' "$extra" 'legacy release adds no archive folder'
  [[ -d $CT_ROOT/config/$gen1 && -d $CT_ROOT/config/$P && -d $CT_ROOT/config/$A ]] || fail 'older folders stay after legacy release'
  [[ $(<"$CT_PUBLISHED/underground.json") == *'"state":"ok"'* ]] || fail 'status is ok after legacy release'
  before=$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')
  ct_sync_run
  assert_eq 0 "$CT_RC" "repeat after legacy release: $CT_OUT"
  assert_eq "$gen2" "$(readlink "$CT_ROOT/config/current")" 'repeat after legacy release reuses the generation'
  assert_eq "$before" "$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')" 'repeat after legacy release adds no folder'
  assert_eq "$legacy_manifest" "$(<"$CT_ROOT/owner/places/$A.json")" 'repeat leaves the legacy manifest unchanged'
  printf 'settings C\n' >"$CT_REPO/settings.yml"
  ct_publish C
  C=$(git -C "$CT_DIR/server.git" rev-parse next)
  mkdir -m 755 "$CT_ROOT/config/$C" || fail 'make unrelated legacy folder'
  cp "$CT_ROOT/config/$A/settings.yml" "$CT_ROOT/config/$C/settings.yml"
  chmod 444 "$CT_ROOT/config/$C/settings.yml"
  /usr/bin/ruby -rjson - "$CT_ROOT/owner/places/$P.json" "$CT_ROOT/owner/places/$C.json" "$C" <<'RUBY'
src, dst, commit = ARGV
doc = JSON.parse(File.read(src))
doc['commit'] = commit
['had_tools', 'wish_pending', 'real_commit', 'tree_hash'].each { |k| doc.delete(k) }
doc['links'] = {}
doc['placements'] = [{ 'kind' => 'path', 'store' => 'other.yml', 'to' => nil }]
File.write(dst, JSON.generate(doc))
RUBY
  chmod 600 "$CT_ROOT/owner/places/$C.json"
  c_manifest=$(<"$CT_ROOT/owner/places/$C.json")
  ct_sync_run
  assert_eq 78 "$CT_RC" "unrelated legacy placements are refused: $CT_OUT"
  assert_eq "$gen2" "$(readlink "$CT_ROOT/config/current")" 'unrelated legacy placements keep current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/$C/settings.yml")" 'unrelated legacy folder is not replaced'
  assert_eq "$c_manifest" "$(<"$CT_ROOT/owner/places/$C.json")" 'unrelated legacy manifest is not changed'
  printf 'places: [{from: settings.yml, to: .config/settings.yml}]\n' >"$CT_REPO/places.yml"
  printf 'settings D\n' >"$CT_REPO/settings.yml"
  ct_publish D
  D=$(git -C "$CT_DIR/server.git" rev-parse next)
  mkdir -m 755 "$CT_ROOT/config/$D" || fail 'make no-requires legacy folder'
  cp "$CT_ROOT/config/$A/settings.yml" "$CT_ROOT/config/$D/settings.yml"
  chmod 444 "$CT_ROOT/config/$D/settings.yml"
  /usr/bin/ruby -rjson - "$CT_ROOT/owner/places/$P.json" "$CT_ROOT/owner/places/$D.json" "$D" <<'RUBY'
src, dst, commit = ARGV
doc = JSON.parse(File.read(src))
doc['commit'] = commit
['had_tools', 'wish_pending', 'real_commit', 'tree_hash'].each { |k| doc.delete(k) }
File.write(dst, JSON.generate(doc))
RUBY
  chmod 600 "$CT_ROOT/owner/places/$D.json"
  d_manifest=$(<"$CT_ROOT/owner/places/$D.json")
  ct_sync_run
  assert_eq 78 "$CT_RC" "a legacy-looking folder without paired requirements is refused: $CT_OUT"
  assert_eq "$gen2" "$(readlink "$CT_ROOT/config/current")" 'a no-requires legacy folder keeps current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/$D/settings.yml")" 'a no-requires legacy folder is not replaced'
  assert_eq "$d_manifest" "$(<"$CT_ROOT/owner/places/$D.json")" 'a no-requires legacy manifest is not changed'
}

t_49_12() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  CT_OUT=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'tools')
def ok(cond, message)
  abort(message) unless cond
end
def err(message)
  begin
    yield
  rescue UG::Error => e
    abort("#{message}: wrong code #{e.code}") unless e.code == 78 && e.id == 'tools-invalid'
    return
  end
  abort("#{message}: no error")
end
sha = 'a' * 64
entry = { 'name' => 'gh', 'version' => '1.0', 'url' => 'https://x.invalid/a', 'sha256' => sha }
['1' * 40, '2' * 64, 'local-' + '3' * 64].each do |commit|
  wish = UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => commit, 'tools' => [entry]))
  ok(wish['commit'] == commit, 'wish commit ' + commit)
  ok(JSON.parse(UG::Tools.wish_bytes(commit, [entry]))['commit'] == commit, 'wish bytes ' + commit)
  done = UG::Tools.parse_result_bytes(JSON.generate('format' => 1, 'commit' => commit, 'at' => '2026-12-26T04:00:00Z', 'state' => 'done', 'tools' => []))
  ok(done['commit'] == commit, 'result done ' + commit)
  refused = UG::Tools.parse_result_bytes(JSON.generate('format' => 1, 'commit' => commit, 'at' => '2026-12-26T04:00:00Z', 'state' => 'refused', 'tools' => [], 'text' => 'no'))
  ok(refused['commit'] == commit, 'result refused ' + commit)
end
dash = UG::Tools.parse_result_bytes(JSON.generate('format' => 1, 'commit' => '-', 'at' => '2026-12-26T04:00:00Z', 'state' => 'refused', 'tools' => [], 'text' => 'no'))
ok(dash['commit'] == '-', 'refused dash')
['1' * 39, '1' * 41, '1' * 63, 'local-' + '3' * 63, '4' * 65, 'LOCAL-' + '3' * 64, 'A' * 40].each do |commit|
  err('wish commit ' + commit) { UG::Tools.parse_wish_bytes(JSON.generate('format' => 1, 'commit' => commit, 'tools' => [])) }
  err('result commit ' + commit) { UG::Tools.parse_result_bytes(JSON.generate('format' => 1, 'commit' => commit, 'at' => '2026-12-26T04:00:00Z', 'state' => 'done', 'tools' => [])) }
end
puts 'ok'
RUBY
) || fail "commit formats: $CT_OUT"
  [[ $CT_OUT == ok ]] || fail "commit formats did not finish: $CT_OUT"
}

t_49_13() {
  ug_mktemp_dir
  CT_STATUS_ROOT=$UG_TMPDIR/root
  CT_STATUS_DATA=$CT_STATUS_ROOT/owner
  CT_STATUS_PUB=$UG_TMPDIR/status/underground.json
  CT_STATUS_CONFIG=$UG_TMPDIR/host.yml
  mkdir -p "$CT_STATUS_ROOT/owner" "$CT_STATUS_ROOT/wish" "$CT_STATUS_ROOT/tools" "$UG_TMPDIR/status" || fail 'make refusal fixture'
  chmod 700 "$CT_STATUS_DATA"
  chmod 755 "$CT_STATUS_ROOT" "$CT_STATUS_ROOT/wish" "$CT_STATUS_ROOT/tools" "$UG_TMPDIR/status"
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' "$(ca_test_name "$(id -un)")" "$CT_STATUS_ROOT" >"$CT_STATUS_CONFIG"
  local c1=1111111111111111111111111111111111111111 wish=$CT_STATUS_ROOT/wish/tools.json
  /usr/bin/ruby -rjson -e '
sha="a"*64
tools=[{"name"=>"gh","version"=>"2.103.3","kind"=>"bin","url"=>"https://example.invalid/gh","sha256"=>sha,"program"=>"gh","strip"=>0,"test"=>["--version"],"test_seconds"=>15}]
File.write(ARGV[0], JSON.generate({"format"=>1,"commit"=>ARGV[1],"tools"=>tools}))
' "$wish" "$c1" || fail 'write wish for refusal test'
  chmod 644 "$wish"
  touch -t 202001010000 "$wish" || fail 'age the wish before refusal'
  ct_status_result '{"format":1,"commit":"-","at":"2026-12-26T04:00:00Z","state":"refused","tools":[],"text":"unsafe wish folder"}'
  ct_status_record
  assert_contains '"id":"tools-refused"' "$CT_REC" 'a fresh dash refusal reaches the status'
  assert_contains 'unsafe wish folder' "$CT_REC" 'the dash refusal gives the reason'
  ct_status_no_message tools-late 'a fresh refusal does not become late'
  /usr/bin/ruby -e 't=Time.utc(2100,1,1,0,0,0,700000); File.utime(t,t,ARGV[0])' "$wish" || fail 'set same-second wish time'
  ct_status_result '{"format":1,"commit":"-","at":"2100-01-01T00:00:00Z","state":"refused","tools":[],"text":"earlier same-second refusal"}'
  /usr/bin/ruby -e 't=Time.utc(2100,1,1,0,0,0,300000); File.utime(t,t,ARGV[0])' "$CT_STATUS_ROOT/tools/result.json" || fail 'set earlier same-second result time'
  ct_status_record
  ct_status_no_message tools-refused 'an earlier same-second refusal is ignored'
  assert_contains '"state":"ok"' "$CT_REC" 'an earlier same-second refusal leaves the status clear'
  ct_status_result '{"format":1,"commit":"-","at":"2100-01-01T00:00:00Z","state":"refused","tools":[],"text":"later same-second refusal"}'
  /usr/bin/ruby -e 't=Time.utc(2100,1,1,0,0,0,900000); File.utime(t,t,ARGV[0])' "$CT_STATUS_ROOT/tools/result.json" || fail 'set later same-second result time'
  ct_status_record
  assert_contains '"id":"tools-refused"' "$CT_REC" 'a later same-second refusal reaches the status'
  assert_contains 'later same-second refusal' "$CT_REC" 'a later same-second refusal gives the reason'
  ct_status_no_message tools-late 'a later same-second refusal does not become late'
  ct_status_result '{"format":1,"commit":"'"$c1"'","at":"2026-12-26T04:00:00Z","state":"refused","tools":[],"text":"bad field"}'
  touch -t 202001010000 "$wish" || fail 'age the wish before matched refusal'
  ct_status_record
  assert_contains '"id":"tools-refused"' "$CT_REC" 'a matching refused result reaches the status'
  ct_status_no_message tools-late 'a matching refused result is not late'
  ct_status_result '{"format":1,"commit":"-","at":"2026-12-26T04:00:00Z","state":"refused","tools":[],"text":"old refusal"}'
  # Newer than the refusal result written just now, and fresh: a fixed date turns late once it passes.
  /usr/bin/ruby -e 't = Time.now + 60; File.utime(t, t, ARGV[0])' "$wish" || fail 'age the wish past the old refusal'
  ct_status_record
  ct_status_no_message tools-refused 'a stale refusal is ignored after recovery'
  ct_status_no_message tools-late 'a recovered fresh wish is not late yet'
  assert_contains '"state":"ok"' "$CT_REC" 'a stale refusal clears after recovery'
  printf '{bad\n' >"$wish"
  chmod 644 "$wish"
  touch -t 202001010000 "$wish" || fail 'age the unreadable wish'
  ct_status_result '{"format":1,"commit":"-","at":"2026-12-26T04:00:00Z","state":"refused","tools":[],"text":"unreadable wish"}'
  ct_status_record
  assert_contains '"id":"tools-refused"' "$CT_REC" 'a fresh refusal reports even when the wish is unreadable'
  /usr/bin/ruby -e 't = Time.now + 60; File.utime(t, t, ARGV[0])' "$wish" ||
    fail 'make the unreadable wish newer than the refusal'
  ct_status_record
  ct_status_no_message tools-refused 'a stale refusal for an unreadable wish is ignored'
  rm -f "$wish"
  ct_status_record
  ct_status_no_message tools-refused 'a refusal with no wish file is ignored'
}

t_49_14() {
  ct_sync_fixture
  /usr/bin/ruby -rjson - "$CT_REPO/tools.yml" <<'RUBY'
require 'json'
sha = 'a' * 64
entries = (0...100).map do |i|
  { 'name' => "t#{i}", 'version' => '1.0', 'kind' => 'bin', 'url' => 'https://x.invalid/a',
    'sha256' => sha, 'program' => "t#{i}", 'strip' => 0, 'test' => Array.new(20) { 'x' }, 'test_seconds' => 15,
    'state' => 'active' }
end
target = 262_144 - 10
size = lambda { JSON.generate({ 'format' => 1, 'commit' => '0' * 40, 'tools' => entries }).bytesize + 1 }
while size.call + 2000 <= target
  entries.each { |entry| entry['test'].each { |word| word << 'x' } }
end
remaining = target - size.call
entries.each do |entry|
  break if remaining <= 0
  entry['test'].each_index do |index|
    break if remaining <= 0
    entry['test'][index] << 'x'
    remaining -= 1
  end
end
abort('boundary size mismatch') unless size.call == target
File.write(ARGV[0], JSON.generate({ 'format' => 1, 'tools' => entries }))
RUBY
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'one\n' >"$CT_REPO/item.txt"
  ct_publish boundary
  ct_sync_run --check --json
  assert_eq 78 "$CT_RC" "an oversized list is refused in check mode: $CT_OUT"
  assert_contains 'tools-invalid' "$CT_OUT" 'the oversized list names tools-invalid in check mode'
  [[ ! -e $CT_ROOT/config/current && ! -e $CT_ROOT/wish/tools.json ]] || fail 'check mode switched config or wrote a wish for an oversized list'
  ct_sync_run
  assert_eq 78 "$CT_RC" "an oversized list is refused before delivery: $CT_OUT"
  [[ ! -e $CT_ROOT/config/current && ! -e $CT_ROOT/wish/tools.json ]] || fail 'an oversized list switched config or wrote a wish'
}

t_49_15() {
  ct_sync_fixture
  /usr/bin/ruby -rjson - "$CT_REPO/tools.yml" <<'RUBY'
require 'json'
sha = 'a' * 64
File.write(ARGV[0], JSON.generate('format' => 1, 'tools' => [
  { 'name' => 'gh', 'version' => '2.0', 'url' => 'https://example.invalid/gh.zip',
    'sha256' => sha, 'test' => ["--version-\u00e5"] }
]))
RUBY
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'one\n' >"$CT_REPO/item.txt"
  ct_publish unicode
  ct_sync_run
  assert_eq 0 "$CT_RC" "unicode wish sync: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json old
  [[ -f $wish ]] || fail 'unicode wish written'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["tools"][0]["test"]==["--version-\u00e5"]' "$wish" ||
    fail 'wish keeps the non-ASCII test word'
  /usr/bin/ruby -e 'abort unless File.binread(ARGV[0]).include?("--version-\xc3\xa5".b)' "$wish" ||
    fail 'wish stores UTF-8 bytes'
  touch -t 202001010000 "$wish" || fail 'age the unicode wish'
  old=$(stat -f '%m' "$wish")
  ct_sync_run
  assert_eq 0 "$CT_RC" "unicode repeat sync: $CT_OUT"
  assert_eq "$old" "$(stat -f '%m' "$wish")" 'an unchanged non-ASCII wish is not rewritten'
}

t_49_18() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"2.0","url":"https://example.invalid/gh.zip","sha256":"'"$sha"'","state":"active"}]}'
  ct_valid 'an active entry with explicit state is accepted'
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])["normalized"]
t=d["tools"][0]
abort unless t.keys==%w[name version kind url sha256 program strip test test_seconds state]
abort unless t["state"]=="active" && t["kind"]=="bin" && t["program"]=="gh" && t["strip"]==0 && t["test"]==["--version"] && t["test_seconds"]==15
' "$CT_OUT" || fail 'an active entry records active state and defaults'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"2.0","kind":"tar.gz","url":"https://example.invalid/gh.tar.gz","sha256":"'"$sha"'","program":"bin/gh","strip":1,"test":["--version"],"test_seconds":30,"state":"active"}]}'
  ct_valid 'a fully specified active entry is accepted'
  /usr/bin/ruby -rjson -e '
t=JSON.parse(ARGV[0])["normalized"]["tools"][0]
abort unless t.keys==%w[name version kind url sha256 program strip test test_seconds state]
abort unless t["state"]=="active" && t["kind"]=="tar.gz" && t["program"]=="bin/gh" && t["strip"]==1 && t["test"]==["--version"] && t["test_seconds"]==30
' "$CT_OUT" || fail 'a fully specified active entry keeps its fields in order'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","state":"archived"}]}'
  ct_valid 'a minimal archived entry is accepted'
  /usr/bin/ruby -rjson -e '
t=JSON.parse(ARGV[0])["normalized"]["tools"][0]
abort unless t.keys==%w[name version kind program strip test test_seconds state]
abort unless t["state"]=="archived" && t["kind"]=="bin" && t["program"]=="gh" && t["strip"]==0 && t["test"]==["--version"] && t["test_seconds"]==15
' "$CT_OUT" || fail 'a minimal archived entry omits url and sha256 and keeps defaults'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","state":"absent"}]}'
  ct_valid 'a minimal absent entry is accepted'
  /usr/bin/ruby -rjson -e '
t=JSON.parse(ARGV[0])["normalized"]["tools"][0]
abort unless t.keys==%w[name version kind program strip test test_seconds state]
abort unless t["state"]=="absent" && t["kind"]=="bin" && t["program"]=="gh" && t["strip"]==0 && t["test"]==["--version"] && t["test_seconds"]==15
' "$CT_OUT" || fail 'a minimal absent entry omits url and sha256 and keeps defaults'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"'"$sha"'","state":"archived"}]}'
  ct_valid 'an archived entry may keep a url and sha256'
  /usr/bin/ruby -rjson -e '
t=JSON.parse(ARGV[0])["normalized"]["tools"][0]
abort unless t.keys==%w[name version kind url sha256 program strip test test_seconds state]
abort unless t["state"]=="archived" && t["url"]=="https://example.invalid/gh" && t["sha256"]==ARGV[1]
' "$CT_OUT" "$sha" || fail 'an archived entry keeps its url and sha256'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"'"$sha"'","state":"absent"}]}'
  ct_valid 'an absent entry may keep a url and sha256'
  /usr/bin/ruby -rjson -e '
t=JSON.parse(ARGV[0])["normalized"]["tools"][0]
abort unless t.keys==%w[name version kind url sha256 program strip test test_seconds state]
abort unless t["state"]=="absent" && t["url"]=="https://example.invalid/gh" && t["sha256"]==ARGV[1]
' "$CT_OUT" "$sha" || fail 'an absent entry keeps its url and sha256'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"http://example.invalid/gh","sha256":"'"$sha"'","state":"archived"}]}'
  ct_invalid 'an archived entry refuses an invalid url'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"bad","state":"archived"}]}'
  ct_invalid 'an archived entry refuses an invalid sha256'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"http://example.invalid/gh","sha256":"'"$sha"'","state":"absent"}]}'
  ct_invalid 'an absent entry refuses an invalid url'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"bad","state":"absent"}]}'
  ct_invalid 'an absent entry refuses an invalid sha256'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","kind":"exe","state":"archived"}]}'
  ct_invalid 'an archived entry refuses a bad kind'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","kind":"exe","state":"absent"}]}'
  ct_invalid 'an absent entry refuses a bad kind'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","test":[],"state":"archived"}]}'
  ct_invalid 'an archived entry refuses a bad test shape'
  ct_validate '{"format":1,"tools":["gh"]}'
  ct_invalid 'a non-map entry is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"'"$sha"'","state":"paused"}]}'
  ct_invalid 'paused state is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"'"$sha"'","state":1}]}'
  ct_invalid 'an integer state is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"'"$sha"'","state":null}]}'
  ct_invalid 'a null state is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","state":"active","sha256":"'"$sha"'"}]}'
  ct_invalid 'an active entry without url is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","state":"active","url":"https://example.invalid/gh"}]}'
  ct_invalid 'an active entry without sha256 is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://example.invalid/gh","sha256":"'"$sha"'","state":"active"},{"name":"gh","version":"2.0","state":"archived"}]}'
  ct_invalid 'duplicate name across states is refused'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"latest","state":"archived"}]}'
  ct_invalid 'a reserved latest version is refused with archived state'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","state":"archived","extra":1}]}'
  ct_invalid 'an unknown field is refused on an archived entry'
}

t_49_20() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml"
  printf 'old settings\n' >"$CT_REPO/settings.yml"
  ct_publish initial
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial lifecycle sync: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json base archive_commit
  base=$(readlink "$CT_ROOT/config/current")
  [[ -f $wish ]] || fail 'initial sync writes the wish'
  assert_eq "$base" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["commit"]' "$wish")" 'initial wish names the active commit'
  assert_eq active "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["tools"].length==1 && d["tools"][0]["name"]=="gh"; print d["tools"][0]["state"]' "$wish")" 'initial wish records active state'
  local wish_before
  wish_before=$(<"$wish")
  ct_tools_yml "$CT_REPO/tools.yml" "2.0" $'    state: paused\n'
  printf 'paused settings\n' >"$CT_REPO/settings.yml"
  ct_publish paused
  ct_sync_run
  assert_eq 78 "$CT_RC" "an invalid lifecycle state is refused: $CT_OUT"
  assert_contains 'state must be active, archived or absent' "$CT_OUT" 'the refusal names the allowed states'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'an invalid state keeps current'
  assert_eq "$wish_before" "$(<"$wish")" 'an invalid state keeps the wish'
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh\n  - from: tool:gh/bin/gh\n    to: .local/bin/gh\n' >"$CT_REPO/places.yml"
  ct_tools_yml "$CT_REPO/tools.yml" "2.0" $'    state: archived\n'
  printf 'archived settings\n' >"$CT_REPO/settings.yml"
  ct_publish archived-dependent
  ct_sync_run
  assert_eq 2 "$CT_RC" "an archived tool with dependent places is refused: $CT_OUT"
  assert_contains 'in use by' "$CT_OUT" 'the archived refusal names the dependents'
  assert_contains 'place:.config/settings.yml' "$CT_OUT" 'the settings place is a dependent'
  assert_contains 'place:.local/bin/gh' "$CT_OUT" 'the tool place is a dependent'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'an archived dependent refusal keeps current'
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "archived check preview: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])
t=Array(d["tools"]).find{|e| e["name"]=="gh"}
abort "missing gh preview: #{d.inspect}" unless t
abort "wrong action: #{t["action"].inspect}" unless t["action"]=="archived"
abort "wrong versions: #{t.inspect}" unless t["old_version"]=="2.0" && t["requested_version"]=="2.0"
deps=Array(t["dependents"])
abort "missing dependents: #{deps.inspect}" unless deps.include?("place:.config/settings.yml") && deps.include?("place:.local/bin/gh")
' "$CT_OUT" || fail 'the archived preview reports its dependents'
  ct_tools_yml "$CT_REPO/tools.yml" "2.0" $'    state: absent\n'
  printf 'absent settings\n' >"$CT_REPO/settings.yml"
  ct_publish absent-dependent
  ct_sync_run
  assert_eq 2 "$CT_RC" "an absent tool with dependent places is refused: $CT_OUT"
  assert_contains 'in use by' "$CT_OUT" 'the absent refusal names the dependents'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'an absent dependent refusal keeps current'
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "absent dependent check preview: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])
t=Array(d["tools"]).find{|e| e["name"]=="gh"}
abort "missing gh preview: #{d.inspect}" unless t
abort "wrong action: #{t["action"].inspect}" unless t["action"]=="removed"
pdeps=Array(t["dependents"])
abort "missing preview dependents: #{pdeps.inspect}" unless pdeps.include?("place:.config/settings.yml") && pdeps.include?("place:.local/bin/gh")
w=d["withdrawal"].is_a?(Hash) ? d["withdrawal"] : {}
abort "missing tool removal: #{w.inspect}" unless Array(w["removals"]).include?("tool:gh")
deps=Array(w["dependents"])
abort "missing withdrawal dependents: #{deps.inspect}" unless deps.include?("place:.config/settings.yml") && deps.include?("place:.local/bin/gh")
' "$CT_OUT" || fail 'the absent preview reports the tool withdrawal and dependents'
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml"
  ct_tools_yml "$CT_REPO/tools.yml" "2.0" $'    state: archived\n'
  printf 'simple archived settings\n' >"$CT_REPO/settings.yml"
  ct_publish archived-simple
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "archived simple check preview: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])
t=Array(d["tools"]).find{|e| e["name"]=="gh"}
abort "missing gh preview: #{d.inspect}" unless t
abort "wrong action: #{t["action"].inspect}" unless t["action"]=="archived"
abort "unexpected dependents: #{t["dependents"].inspect}" unless Array(t["dependents"]).empty?
' "$CT_OUT" || fail 'the archived preview has no dependents'
  ct_sync_run
  assert_eq 0 "$CT_RC" "archived simple sync: $CT_OUT"
  archive_commit=$(readlink "$CT_ROOT/config/current")
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$archive_commit" 'archived delivery switches to the new commit'
  assert_eq archived "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["tools"].length==1 && d["tools"][0]["name"]=="gh"; print d["tools"][0]["state"]' "$wish")" 'wish records archived state'
  mkdir -m 755 "$CT_ROOT/tools" || fail 'make tools folder'
  printf '{"format":1,"commit":"%s","at":"2026-12-26T04:00:00Z","state":"done","tools":[{"name":"gh","version":"2.0","exit":0,"text":""}]}\n' "$archive_commit" >"$CT_ROOT/tools/result.json" || fail 'write tool result'
  chmod 644 "$CT_ROOT/tools/result.json"
  /usr/bin/ruby - "$UG_REPO_ROOT/core" "$CT_CONFIG" "$CT_ROOT/owner" "$CT_PUBLISHED/underground.json" <<'RUBY' || fail 'messages record failed'
require File.join(ARGV[0], 'lib', 'messages')
cfg = UG.config(ARGV[1])
UG::Messages.new(cfg, ARGV[2], ARGV[3]).record(commit: nil, result: {}, error: nil)
RUBY
  assert_contains '"name":"tool gh","text":"2.0 archived"' "$(<"$CT_PUBLISHED/underground.json")" 'the status announces the archived tool'
  ct_tools_yml "$CT_REPO/tools.yml" "2.0" $'    state: absent\n'
  printf 'simple absent settings\n' >"$CT_REPO/settings.yml"
  ct_publish absent-simple
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "absent simple check preview: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])
t=Array(d["tools"]).find{|e| e["name"]=="gh"}
abort "missing gh preview: #{d.inspect}" unless t
abort "wrong action: #{t["action"].inspect}" unless t["action"]=="removed"
w=d["withdrawal"].is_a?(Hash) ? d["withdrawal"] : {}
abort "missing tool removal: #{w.inspect}" unless Array(w["removals"]).include?("tool:gh")
plan=w["plan_id"]
abort "missing plan id: #{w.inspect}" unless plan.is_a?(String) && !plan.empty?
' "$CT_OUT" || fail 'the absent preview reports the tool withdrawal and plan'
  printf '%s\n' "$CT_OUT" >"$UG_TMPDIR/preview.json" || fail 'save the withdrawal preview'
  ct_sync_run
  assert_eq 2 "$CT_RC" "an unapproved tool withdrawal needs confirmation: $CT_OUT"
  assert_contains 'confirm the removal' "$CT_OUT" 'the refusal asks to confirm the removal'
  assert_contains 'previewed plan id' "$CT_OUT" 'the refusal gives the approval action'
  assert_eq "$archive_commit" "$(readlink "$CT_ROOT/config/current")" 'an unapproved withdrawal keeps current'
  assert_eq archived "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["tools"].length==1 && d["tools"][0]["name"]=="gh"; print d["tools"][0]["state"]' "$wish")" 'an unapproved withdrawal keeps the archived wish'
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson -e '
data, preview = ARGV
doc = JSON.parse(File.read(preview))
UG::Places.write_approval(data, doc.fetch("withdrawal"))
' "$CT_ROOT/owner" "$UG_TMPDIR/preview.json" || fail 'cannot approve the tool withdrawal'
  rm -f "$UG_TMPDIR/preview.json"
  ct_sync_run
  assert_eq 0 "$CT_RC" "an approved tool withdrawal delivers: $CT_OUT"
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$(readlink "$CT_ROOT/config/current")" 'an approved withdrawal moves current to the new commit'
  assert_eq absent "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["tools"].length==1 && d["tools"][0]["name"]=="gh"; print d["tools"][0]["state"]' "$wish")" 'wish records absent state'
  [[ ! -e $CT_ROOT/owner/withdrawal-approval.json ]] || fail 'the withdrawal approval is consumed'
  mkdir -p "$CT_ROOT/tools/gh/2.0/bin" || fail 'make installed gh folder'
  printf 'tool gh\n' >"$CT_ROOT/tools/gh/2.0/bin/gh"
  chmod 755 "$CT_ROOT/tools/gh/2.0/bin/gh"
  ln -s 2.0 "$CT_ROOT/tools/gh/current"
  local tool_before
  tool_before=$(tree_digest "$CT_ROOT/tools/gh")
  printf 'format: 1\ntools: []\n' >"$CT_REPO/tools.yml"
  printf 'omitted settings\n' >"$CT_REPO/settings.yml"
  ct_publish omit-tool
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "tool omission check: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d=JSON.parse(ARGV[0])
t=Array(d["tools"]).find{|e| e["name"]=="gh"}
abort "missing gh preview: #{d.inspect}" unless t
abort "wrong action: #{t["action"].inspect}" unless t["action"]=="no longer requested"
abort "wrong old version: #{t["old_version"].inspect}" unless t["old_version"]=="2.0"
' "$CT_OUT" || fail 'the omission preview keeps the old tool as no longer requested'
  ct_sync_run
  assert_eq 0 "$CT_RC" "tool omission sync: $CT_OUT"
  assert_eq 0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); abort unless d["format"]==1 && d["tools"].is_a?(Array); print d["tools"].length' "$wish")" 'the wish is empty after omission'
  assert_eq "$tool_before" "$(tree_digest "$CT_ROOT/tools/gh")" 'the omitted tool files and current link are untouched'
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$(readlink "$CT_ROOT/config/current")" 'omission delivers the new commit'
}

t_49_21() {
  ct_sync_fixture
  cp "$CT_CONFIG" "$CT_DIR/host-base.yml" || fail 'save the host config'
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  bad:
    tool: gh
    program: ../escape
YAML
  ct_sync_run --check
  assert_eq 78 "$CT_RC" "an invalid host validator is refused: $CT_OUT"
  assert_contains 'validators.bad' "$CT_OUT" 'the invalid validator is named'
  cp "$CT_DIR/host-base.yml" "$CT_CONFIG" || fail 'restore the host config'
  cat >>"$CT_CONFIG" <<'YAML'
validators:
  gh-check:
    tool: gh
    program: bin/gh-check
    args: [--check]
    seconds: 1
YAML
  mkdir -p "$CT_ROOT/tools/gh/2.0/bin" "$CT_REPO/owner" || fail 'make the validator fixture'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/gh" "$CT_ROOT/tools/gh/2.0" "$CT_ROOT/tools/gh/2.0/bin" ||
    fail 'protect the tool directories'
  printf 'tool gh\n' >"$CT_ROOT/tools/gh/2.0/bin/gh" || fail 'write the tool program'
  chmod 755 "$CT_ROOT/tools/gh/2.0/bin/gh"
  printf '#!/bin/sh\nfor file in "$@" ; do :; done\nif ls "%s/owner" >/dev/null 2>&1; then exit 21; fi\nif ( : > "%s/validator-wrote" ) 2>/dev/null; then exit 22; fi\nif grep -q "^ok" "$file" 2>/dev/null; then exit 0; fi\nif grep -q "^slow" "$file" 2>/dev/null; then /bin/sleep 5; exit 0; fi\nexit 1\n' \
    "$CT_ROOT" "$CT_DIR" >"$CT_ROOT/tools/gh/2.0/bin/gh-check" || fail 'write the validator'
  chmod 755 "$CT_ROOT/tools/gh/2.0/bin/gh-check"
  ln -s 2.0 "$CT_ROOT/tools/gh/current"
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh\n    validator: gh-check\nowner_only:\n  - owner\n' >"$CT_REPO/places.yml"
  printf 'ok: true\n# keep comment\n' >"$CT_REPO/settings.yml"
  printf 'OWNER-ONLY-MARKER\n' >"$CT_REPO/owner/secret.txt"
  ct_publish validator-ok
  ct_sync_run
  assert_eq 0 "$CT_RC" "a pinned native validator accepts a valid setting: $CT_OUT"
  local good
  good=$(git -C "$CT_DIR/server.git" rev-parse next)
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'validated settings switch current'
  assert_eq 'ok: true' "$(head -n 1 "$CT_ROOT/config/current/settings.yml")" 'the native format is preserved'
  assert_contains '# keep comment' "$(<"$CT_ROOT/config/current/settings.yml")" 'comments survive validation'
  [[ ! -e $CT_DIR/validator-wrote ]] || fail 'the validator could write outside its staged copy'
  [[ ! -e $CT_ROOT/config/current/owner ]] || fail 'owner_only content is not placed'
  printf 'bad: marker-do-not-log\n' >"$CT_REPO/settings.yml"
  ct_publish validator-bad
  ct_sync_run
  assert_eq 78 "$CT_RC" "a rejected native setting is refused: $CT_OUT"
  assert_contains 'validation failed' "$CT_OUT" 'the rejection names validation failure'
  [[ $CT_OUT != *'marker-do-not-log'* ]] || fail 'the validator error leaks file contents'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a rejected setting keeps current'
  assert_contains 'ok: true' "$(<"$CT_ROOT/config/current/settings.yml")" 'a rejected setting keeps the old store content'
  printf 'slow: true\n' >"$CT_REPO/settings.yml"
  ct_publish validator-slow
  ct_sync_run
  assert_eq 124 "$CT_RC" "a slow native validator times out: $CT_OUT"
  assert_contains 'validator timed out' "$CT_OUT" 'the timeout names the validator'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a validator timeout keeps current'
}

t_49_22() {
  ct_sync_fixture
  mkdir -p "$CT_ROOT/tools/gh/2.0/bin" || fail 'make the tool release'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/gh" "$CT_ROOT/tools/gh/2.0" "$CT_ROOT/tools/gh/2.0/bin" ||
    fail 'protect the tool release'
  printf 'tool gh\n' >"$CT_ROOT/tools/gh/2.0/bin/gh"
  chmod 755 "$CT_ROOT/tools/gh/2.0/bin/gh"
  ln -s 2.0 "$CT_ROOT/tools/gh/current"
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places:\n  - from: tool:gh/bin/gh\n    to: .local/bin/gh\n  - from: settings.yml\n    to: .config/settings.yml\n    requires_tool: gh\n' >"$CT_REPO/places.yml"
  printf 'old settings\n' >"$CT_REPO/settings.yml"
  ct_publish code-path-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "a protected tool place syncs: $CT_OUT"
  local good
  good=$(readlink "$CT_ROOT/config/current")
  assert_eq 'tool gh' "$(<"$CT_ROOT/config/current/tool/gh/bin/gh")" 'the verified release is placed'
  chmod 775 "$CT_ROOT/tools/gh"
  printf 'new settings\n' >"$CT_REPO/settings.yml"
  ct_publish code-path-writable
  ct_sync_run
  assert_eq 77 "$CT_RC" "a writable tool release parent is refused: $CT_OUT"
  assert_contains 'writable by group or others' "$CT_OUT" 'the writable release parent is named'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a writable release keeps current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'a writable release keeps the old content'
  chmod 755 "$CT_ROOT/tools/gh"
  rm "$CT_ROOT/tools/gh/current"
  ln -s 9.9 "$CT_ROOT/tools/gh/current"
  ct_sync_run
  assert_eq 77 "$CT_RC" "a broken active tool link is refused: $CT_OUT"
  assert_contains 'broken' "$CT_OUT" 'the broken active link is named'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a broken active link keeps current'
  rm "$CT_ROOT/tools/gh/current"
  ln -s 2.0 "$CT_ROOT/tools/gh/current"
  printf 'format: 1\ntools:\n  - name: gh\n    version: "2.0"\n    url: https://example.invalid/gh.zip\n    sha256: %s\n    program: bin/.git/gh\n' "$(ct_sha)" >"$CT_REPO/tools.yml"
  ct_publish code-path-reserved
  ct_sync_run
  assert_eq 78 "$CT_RC" "a reserved program path is refused: $CT_OUT"
  assert_contains 'program must be a plain relative path' "$CT_OUT" 'the reserved program path is named'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a bad program path keeps current'
}

t_49_23() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml"
  printf 'old settings\n' >"$CT_REPO/settings.yml"
  ct_publish reader-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "the generation base syncs: $CT_OUT"
  local base old new reader_pid tries
  base=$(readlink "$CT_ROOT/config/current")
  old=cccccccccccccccccccccccccccccccccccccccc
  new=''
  mkdir -p "$CT_ROOT/config/$old" "$CT_ROOT/owner/places" || fail 'make an old generation'
  chmod 700 "$CT_ROOT/owner/places"
  printf 'old generation\n' >"$CT_ROOT/config/$old/a"
  printf '{}\n' >"$CT_ROOT/owner/places/$old.json"
  chmod 600 "$CT_ROOT/owner/places/$old.json"
  touch -t 202001010000 "$CT_ROOT/config/$old/a" "$CT_ROOT/config/$old" "$CT_ROOT/owner/places/$old.json" ||
    fail 'age the old generation'
  printf 'new settings\n' >"$CT_REPO/settings.yml"
  ct_publish reader-new
  new=$(git -C "$CT_DIR/server.git" rev-parse next)
  printf 'f = File.open(ARGV[0], "r"); f.read(1); File.write(ARGV[1], "ready"); sleep 15\n' >"$CT_DIR/reader.rb" ||
    fail 'write the reader observer'
  /usr/bin/ruby "$CT_DIR/reader.rb" "$CT_ROOT/config/$old/a" "$CT_DIR/ready" >/dev/null 2>&1 &
  reader_pid=$!
  tries=0
  while [[ ! -f $CT_DIR/ready && $tries -lt 50 ]]; do
    tries=$((tries + 1))
    sleep 0.1
  done
  [[ -f $CT_DIR/ready ]] || fail 'the observer did not open the old generation'
  ct_sync_run
  assert_eq 77 "$CT_RC" "an old generation in use is refused: $CT_OUT"
  assert_contains 'generation in use' "$CT_OUT" 'the in-use generation is named'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'an in-use generation keeps current'
  [[ -d $CT_ROOT/config/$old && -f $CT_ROOT/owner/places/$old.json ]] || fail 'the in-use generation stays'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'the in-use generation keeps the old delivery'
  kill "$reader_pid" 2>/dev/null || true
  wait "$reader_pid" 2>/dev/null || true
  rm -f "$CT_DIR/ready"
  ct_sync_run
  assert_eq 0 "$CT_RC" "a finished reader releases the old generation: $CT_OUT"
  assert_eq "$new" "$(readlink "$CT_ROOT/config/current")" 'the next sync switches after the reader ends'
  [[ ! -e $CT_ROOT/config/$old && ! -e $CT_ROOT/owner/places/$old.json ]] || fail 'the unreferenced old generation is pruned'
  assert_eq 'new settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'the next sync delivers the new content'
}

t_49_24() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml"
  printf 'old settings\n' >"$CT_REPO/settings.yml"
  ct_publish places-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "the places base syncs: $CT_OUT"
  local good wish_before
  good=$(readlink "$CT_ROOT/config/current")
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$good" 'the places base moves current'
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  printf 'places: [\n' >"$CT_REPO/places.yml"
  ct_publish places-broken-yaml
  ct_sync_run
  assert_eq 78 "$CT_RC" "invalid places.yml YAML is refused: $CT_OUT"
  assert_contains 'not valid YAML' "$CT_OUT" 'invalid places.yml names the YAML syntax'
  assert_contains 'correct places.yml' "$CT_OUT" 'invalid places.yml gives the place correction'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'invalid places.yml keeps current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'invalid places.yml keeps the old stored content'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'invalid places.yml keeps the wish'
  ct_sync_run --check
  assert_eq 78 "$CT_RC" "invalid places.yml YAML is refused in check mode: $CT_OUT"
  assert_contains 'not valid YAML' "$CT_OUT" 'check mode names the YAML syntax'
  assert_contains 'correct places.yml' "$CT_OUT" 'check mode gives the place correction'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'check mode keeps current'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'check mode keeps the wish'
  printf 'places: []\nunknown_field: true\n' >"$CT_REPO/places.yml"
  ct_publish places-unknown-field
  ct_sync_run
  assert_eq 78 "$CT_RC" "an unknown places.yml field is refused: $CT_OUT"
  assert_contains 'unknown field' "$CT_OUT" 'the unknown places.yml field is named'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an unknown places field keeps current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'an unknown places field keeps the old stored content'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'an unknown places field keeps the wish'
}

t_49_25() {
  ct_sync_fixture
  ct_tools_yml "$CT_REPO/tools.yml" "2.0"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml"
  printf 'old settings\n' >"$CT_REPO/settings.yml"
  ct_publish isolation-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "the isolation base syncs: $CT_OUT"
  local good wish_before store_before marker=$CT_DIR/repo-validator-ran
  good=$(readlink "$CT_ROOT/config/current")
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  store_before=$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')
  printf '#!/bin/sh\nprintf ran >"%s"\n[ "$(id -u)" = 0 ]\n' "$marker" >"$CT_REPO/repo-validator.sh" ||
    fail 'write the repo validator'
  chmod 755 "$CT_REPO/repo-validator.sh"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    validator: repo-validator.sh\n' >"$CT_REPO/places.yml"
  ct_publish isolation-repo-validator
  ct_sync_run
  assert_eq 77 "$CT_RC" "a repo-named validator is refused: $CT_OUT"
  assert_contains 'validator not isolated' "$CT_OUT" 'the repo validator refusal names isolation'
  assert_contains 'hold change or approve isolated validator' "$CT_OUT" 'the repo validator refusal gives the hold action'
  [[ ! -e $marker ]] || fail 'the repo validator script was executed'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a repo validator keeps current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'a repo validator keeps the old stored content'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'a repo validator keeps the wish'
  assert_eq "$store_before" "$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')" 'a repo validator creates no store generation'
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n    validator:\n      name: repo-validator.sh\n      program: repo-validator.sh\n' >"$CT_REPO/places.yml"
  ct_publish isolation-non-string-validator
  ct_sync_run
  assert_eq 77 "$CT_RC" "a non-string validator declaration is refused: $CT_OUT"
  assert_contains 'validator not isolated' "$CT_OUT" 'the non-string validator refusal names isolation'
  assert_contains 'hold change or approve isolated validator' "$CT_OUT" 'the non-string validator refusal gives the hold action'
  [[ ! -e $marker ]] || fail 'the non-string validator executed the repo script'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a non-string validator keeps current'
  assert_eq 'old settings' "$(<"$CT_ROOT/config/current/settings.yml")" 'a non-string validator keeps the old stored content'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'a non-string validator keeps the wish'
  assert_eq "$store_before" "$(ls -A "$CT_ROOT/config" | sort | tr '\n' '|')" 'a non-string validator creates no store generation'
}

t_49_26() {
  ct_sync_fixture
  local selected_sha catalog_sha
  selected_sha=$(ct_sha)
  catalog_sha=$(printf '%064d' 0 | tr '0' 'b')
  mkdir -p "$CT_ROOT/tools/alpha/1.5/bin" "$CT_DIR/catalog" || fail 'make the pinned tool fixture'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/alpha" "$CT_ROOT/tools/alpha/1.5" \
    "$CT_ROOT/tools/alpha/1.5/bin" "$CT_DIR/catalog"
  printf 'alpha selected release\n' >"$CT_ROOT/tools/alpha/1.5/bin/alpha" || fail 'write the selected tool'
  chmod 755 "$CT_ROOT/tools/alpha/1.5/bin/alpha"
  ln -s 1.5 "$CT_ROOT/tools/alpha/current"
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.5"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.5.tar.gz
    sha256: $selected_sha
    program: bin/alpha
    strip: 1
    test: ["--version", "-q"]
    test_seconds: 30
  - name: private-alpha
    version: "0.9"
    kind: bin
    url: https://private.invalid/private-alpha
    sha256: $selected_sha
    program: private-alpha
    test: ["--version"]
    test_seconds: 5
YAML
  printf 'pinned settings\n' >"$CT_REPO/item.txt"
  printf 'places:\n  - from: item.txt\n    to: .config/item.txt\n    requires_tool: alpha\n' >"$CT_REPO/places.yml"
  printf '{"name":"alpha","version":"2.0","sha256":"%s","url":"https://catalog.invalid/alpha-2.0.tar.gz"}\n' "$catalog_sha" >"$CT_DIR/catalog/alpha.json"
  printf 'competing catalog bytes\n' >"$CT_DIR/catalog/alpha-2.0.tar.gz"
  local catalog_before tool_before
  catalog_before=$(tree_digest "$CT_DIR/catalog")
  tool_before=$(tree_digest "$CT_ROOT/tools/alpha")
  chmod 000 "$CT_DIR/catalog/alpha.json"
  ct_publish pinned-base
  ct_sync_run --json
  assert_eq 0 "$CT_RC" "the exact pinned tool list syncs: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort "wrong result: #{d.inspect}" unless d["format"] == 1 && Array(d["placed"]).include?(".config/item.txt") && Array(d["held"]).empty?
' "$CT_OUT" || fail 'requires_tool uses the selected tools.yml pin'
  local wish=$CT_ROOT/wish/tools.json
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
abort "wrong wish shape" unless d["format"] == 1 && d["tools"].is_a?(Array) && d["tools"].length == 2
a = d["tools"].find { |t| t["name"] == "alpha" }
abort "wrong alpha: #{a.inspect}" unless a && a["version"] == "1.5" && a["kind"] == "tar.gz" &&
  a["url"] == "https://downloads.invalid/alpha-1.5.tar.gz" && a["sha256"] == ARGV[1] &&
  a["program"] == "bin/alpha" && a["strip"] == 1 && a["test"] == ["--version", "-q"] &&
  a["test_seconds"] == 30 && a["state"] == "active"
p = d["tools"].find { |t| t["name"] == "private-alpha" }
abort "wrong private alpha: #{p.inspect}" unless p && p["version"] == "0.9" &&
  p["url"] == "https://private.invalid/private-alpha" && p["sha256"] == ARGV[1]
abort "unselected catalog release leaked into the wish" if d["tools"].any? { |t| t["version"] == "2.0" }
' "$wish" "$selected_sha" || fail 'the wish keeps the exact pinned selection and private tool'
  assert_eq 'pinned settings' "$(<"$CT_ROOT/config/current/item.txt")" 'the selected pin releases the required place'
  assert_eq "$tool_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the installed selected bytes are not replaced'
  chmod 600 "$CT_DIR/catalog/alpha.json"
  assert_eq "$catalog_before" "$(tree_digest "$CT_DIR/catalog")" 'the fake catalog files are not changed'
  printf '{"name":"alpha","version":"2.5","sha256":"%s","url":"https://catalog.invalid/alpha-2.5.tar.gz"}\n' "$catalog_sha" >"$CT_DIR/catalog/alpha.json"
  printf 'second pinned settings\n' >"$CT_REPO/item.txt"
  ct_publish pinned-catalog-changed
  ct_sync_run
  assert_eq 0 "$CT_RC" "a changed catalog does not change the pinned sync: $CT_OUT"
  assert_eq "1.5" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); a=d["tools"].find{|t| t["name"]=="alpha"}; print a["version"] if a && a["sha256"]==ARGV[1]' "$wish" "$selected_sha")" 'a changed catalog keeps the selected alpha pin'
  assert_eq 'second pinned settings' "$(<"$CT_ROOT/config/current/item.txt")" 'the selected pin still releases the place after a catalog change'
  ug_remove "$CT_DIR/catalog" || fail 'remove the fake catalog'
  printf 'third pinned settings\n' >"$CT_REPO/item.txt"
  ct_publish pinned-catalog-deleted
  ct_sync_run
  assert_eq 0 "$CT_RC" "a deleted catalog does not change the pinned sync: $CT_OUT"
  assert_eq "1.5" "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); a=d["tools"].find{|t| t["name"]=="alpha"}; print a["version"] if a && a["sha256"]==ARGV[1]' "$wish" "$selected_sha")" 'a deleted catalog keeps the selected alpha pin'
  assert_eq 'third pinned settings' "$(<"$CT_ROOT/config/current/item.txt")" 'the selected pin still releases the place without a catalog'
  local good wish_before
  good=$(readlink "$CT_ROOT/config/current")
  wish_before=$(<"$wish")
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.5"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.5.tar.gz
    sha256: $selected_sha
    program: bin/alpha
    strip: 1
    test: ["--version", "-q"]
    test_seconds: 30
    post_install: ["sh", "-c", "touch /tmp/alpha"]
YAML
  printf 'privileged settings\n' >"$CT_REPO/item.txt"
  ct_publish pinned-post-install
  ct_sync_run
  assert_eq 78 "$CT_RC" "a privileged tools.yml field is refused: $CT_OUT"
  assert_contains 'unknown field' "$CT_OUT" 'the privileged field is named unknown'
  assert_contains 'correct tools.yml' "$CT_OUT" 'the privileged field gives the tools correction'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a privileged field keeps current'
  assert_eq "$wish_before" "$(<"$wish")" 'a privileged field keeps the wish'
  assert_eq 'third pinned settings' "$(<"$CT_ROOT/config/current/item.txt")" 'a privileged field keeps the old content'
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.5"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.5.tar.gz
    program: bin/alpha
    strip: 1
    test: ["--version", "-q"]
    test_seconds: 30
YAML
  ct_publish pinned-missing-digest
  ct_sync_run
  assert_eq 78 "$CT_RC" "a missing digest is refused: $CT_OUT"
  assert_contains 'sha256' "$CT_OUT" 'the missing digest is named'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'a missing digest keeps current'
  assert_eq "$wish_before" "$(<"$wish")" 'a missing digest keeps the wish'
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.5"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.5.tar.gz
    sha256: $selected_sha
    program: bin/alpha
    strip: 1
    test: ["--version", "-q"]
    test_seconds: 30
  - name: alpha
    version: "2.0"
    kind: tar.gz
    url: https://downloads.invalid/alpha-2.0.tar.gz
    sha256: $catalog_sha
    program: bin/alpha
    strip: 1
    test: ["--version"]
    test_seconds: 5
YAML
  ct_publish pinned-ambiguous-alpha
  ct_sync_run
  assert_eq 78 "$CT_RC" "an ambiguous duplicate tool digest is refused: $CT_OUT"
  assert_contains 'a second entry uses the name alpha' "$CT_OUT" 'the ambiguous tool selection is named'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'an ambiguous selection keeps current'
  assert_eq "$wish_before" "$(<"$wish")" 'an ambiguous selection keeps the wish'
  assert_eq 'third pinned settings' "$(<"$CT_ROOT/config/current/item.txt")" 'an ambiguous selection keeps the old content'
}

t_49_27() {
  ct_sync_fixture
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.tar.gz
    sha256: $(ct_sha)
YAML
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'selected settings\n' >"$CT_REPO/item.txt"
  ct_publish owner-selected-alpha
  ct_sync_run
  assert_eq 0 "$CT_RC" "owner-selected alpha syncs: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json commit rc=0 out
  commit=$(readlink "$CT_ROOT/config/current")
  assert_eq 1.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["tools"][0]["version"]' "$wish")" \
    'the owner wish selects alpha 1.0'
  mkdir -p "$CT_ROOT/tools/alpha/1.0/bin" || fail 'cannot make the selected alpha tool folder'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/alpha" "$CT_ROOT/tools/alpha/1.0" "$CT_ROOT/tools/alpha/1.0/bin"
  printf 'alpha 1.0\n' >"$CT_ROOT/tools/alpha/1.0/bin/alpha"
  chmod 755 "$CT_ROOT/tools/alpha/1.0/bin/alpha"
  ln -s 1.0 "$CT_ROOT/tools/alpha/current"
  printf '{"format":1,"commit":"%s","tools":[{"name":"alpha","version":"2.0","kind":"bin","url":"https://127.0.0.1:9/alpha-2.0.tar.gz","sha256":"%s","program":"alpha","strip":0,"test":["--version"],"test_seconds":15,"state":"active"}]}\n' \
    "$commit" "$(ct_sha)" >"$wish" || fail 'cannot write the publisher alpha request'
  chmod 644 "$wish"
  out=$("$CT_ROOT/bin/ug-tools" --root "$CT_ROOT" --stage-user none --now 1000000 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-tools records the unselected publisher request: $out"
  /usr/bin/ruby -rjson - "$CT_ROOT/tools/result.json" <<'RUBY' || fail 'the unselected publisher refusal is wrong'
d = JSON.parse(File.read(ARGV[0]))
t = Array(d['tools'])[0]
abort "wrong result: #{d.inspect}" unless d['format'] == 1 && d['state'] == 'done' &&
  t && t['name'] == 'alpha' && t['version'] == '2.0' && t['exit'] == 2
abort "wrong text: #{t.inspect}" unless t['text'].include?('not selected by owner')
abort "wrong action: #{t.inspect}" unless t['action'] == 'add the exact selection to tools.yml'
abort "wrong failure: #{t.inspect}" unless t['stage'] == 'check' &&
  t['error'] == 'not-selected-by-owner' && t['retry'] == 'none'
RUBY
  [[ ! -e $CT_ROOT/tools/alpha/2.0 && ! -L $CT_ROOT/tools/alpha/2.0 ]] ||
    fail 'the unselected publisher release was installed'
  assert_eq 1.0 "$(readlink "$CT_ROOT/tools/alpha/current")" 'the selected alpha 1.0 stays active'
  [[ ! -e $CT_ROOT/tools/install.log ]] || fail 'the unselected publisher request reached the installer'
}

t_49_28() {
  ct_sync_fixture
  printf 'format: 1\ntools:\n  - name: alpha\n    version: "2.0"\n    url: https://example.invalid/alpha.zip\n    sha256: %s\n' "$(ct_sha)" >"$CT_REPO/tools.yml"
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml"
  printf 'active settings\n' >"$CT_REPO/settings.yml"
  ct_publish consumer-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "base consumer sync: $CT_OUT"
  local base wish=$CT_ROOT/wish/tools.json before_tool wish_before consumer_pid tries
  base=$(readlink "$CT_ROOT/config/current")
  mkdir -p "$CT_ROOT/tools/alpha/2.0/bin" || fail 'cannot make the consumer tool folder'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/alpha" "$CT_ROOT/tools/alpha/2.0" "$CT_ROOT/tools/alpha/2.0/bin"
  printf 'alpha program\n' >"$CT_ROOT/tools/alpha/2.0/bin/alpha"
  chmod 755 "$CT_ROOT/tools/alpha/2.0/bin/alpha"
  ln -s 2.0 "$CT_ROOT/tools/alpha/current"
  before_tool=$(tree_digest "$CT_ROOT/tools/alpha")
  wish_before=$(<"$wish")
  printf 'format: 1\ntools:\n  - name: alpha\n    version: "2.0"\n    url: https://example.invalid/alpha.zip\n    sha256: %s\n    state: absent\n' "$(ct_sha)" >"$CT_REPO/tools.yml"
  printf 'absent settings\n' >"$CT_REPO/settings.yml"
  ct_publish consumer-absent
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "absent consumer preview: $CT_OUT"
  printf '%s\n' "$CT_OUT" >"$UG_TMPDIR/preview.json" || fail 'cannot save the absent preview'
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson -e '
data, preview = ARGV
doc = JSON.parse(File.read(preview))
UG::Places.write_approval(data, doc.fetch("withdrawal"))
' "$CT_ROOT/owner" "$UG_TMPDIR/preview.json" || fail 'cannot approve the absent withdrawal'
  printf 'f = File.open(ARGV[0], "r"); f.read(1); File.write(ARGV[1], "ready"); sleep 15\n' \
    >"$CT_DIR/consumer.rb" || fail 'cannot write the consumer observer'
  /usr/bin/ruby "$CT_DIR/consumer.rb" "$CT_ROOT/tools/alpha/current/bin/alpha" "$CT_DIR/consumer-ready" \
    >/dev/null 2>&1 &
  consumer_pid=$!
  tries=0
  while [[ ! -f $CT_DIR/consumer-ready && $tries -lt 50 ]]; do
    tries=$((tries + 1))
    sleep 0.1
  done
  if [[ ! -f $CT_DIR/consumer-ready ]]; then
    kill "$consumer_pid" 2>/dev/null || true
    wait "$consumer_pid" 2>/dev/null || true
    fail 'the alpha consumer did not start'
  fi
  ct_sync_run
  assert_eq 2 "$CT_RC" "an absent tool while its consumer runs is refused: $CT_OUT"
  assert_contains 'in use' "$CT_OUT" 'the in-use absent refusal names in use'
  assert_contains 'stop the consumer first' "$CT_OUT" 'the in-use absent refusal gives the action'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'an in-use absent keeps current'
  assert_eq "$wish_before" "$(<"$wish")" 'an in-use absent keeps the wish'
  assert_eq "$before_tool" "$(tree_digest "$CT_ROOT/tools/alpha")" 'an in-use absent keeps the tool files'
  [[ -f $CT_ROOT/owner/withdrawal-approval.json ]] || fail 'the in-use refusal keeps the approval'
  kill "$consumer_pid" 2>/dev/null || true
  wait "$consumer_pid" 2>/dev/null || true
  rm -f "$CT_DIR/consumer-ready"
  ct_sync_run
  assert_eq 0 "$CT_RC" "absent delivers after the consumer stops: $CT_OUT"
  assert_eq "$(git -C "$CT_DIR/server.git" rev-parse next)" "$(readlink "$CT_ROOT/config/current")" \
    'the stopped consumer lets absent move current'
  assert_eq absent "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["tools"][0]["state"]' "$wish")" \
    'the wish records the approved absent state'
  [[ ! -e $CT_ROOT/owner/withdrawal-approval.json ]] || fail 'the withdrawal approval is consumed'
}

t_49_29() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_reset_payload
  mkdir -p "$IN47_PAY/src/bin" || fail 'cannot make the hook package'
  cat >"$IN47_PAY/src/bin/alpha" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then printf 'alpha 1.0\n'; exit 0; fi
exit 0
EOF
  chmod 755 "$IN47_PAY/src/bin/alpha"
  cat >"$IN47_PAY/src/post_install" <<EOF
#!/bin/sh
printf 'hook ran uid=%s\n' "\$(id -u)" >'$IN47_FS/hook-ran'
if [ "\$(id -u)" = 0 ]; then printf 'root\n' >'$IN47_FS/hook-root'; fi
exit 0
EOF
  chmod 755 "$IN47_PAY/src/post_install"
  tar -czf "$IN47_PAY/file" -C "$IN47_PAY/src" bin post_install || fail 'cannot pack the hook package'
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "https://example.invalid/alpha-1.0.tar.gz" tar.gz bin/alpha _ugstage 15 0
  assert_eq 77 "$IN47_RC" "the package setup hook is refused: $IN47_ERR"
  assert_contains 'root hook' "$IN47_ERR" 'the package hook refusal names root hook'
  assert_contains '"error":"root-hook"' "$IN47_ERR" 'the package hook refusal names the error id'
  assert_contains '"action":"remove the hook"' "$IN47_ERR" 'the package hook refusal gives remove the hook'
  [[ ! -e $IN47_FS/hook-ran && ! -e $IN47_FS/hook-root ]] || fail 'the package setup hook ran'
  [[ ! -e $IN47_STORE/alpha/1.0.0 && ! -L $IN47_STORE/alpha/1.0.0 ]] ||
    fail 'the package hook refusal stored a release'
  [[ ! -e $IN47_STORE/alpha/current && ! -L $IN47_STORE/alpha/current ]] ||
    fail 'the package hook refusal activated a release'
  in47_cleanup_fixture
}

t_49_43() {
  ug_mktemp_dir
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$UG_TMPDIR" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'places')
base = ARGV[1]
root = File.join(base, 'root')
data = File.join(root, 'owner')
store = File.join(root, 'config')
wish = File.join(root, 'wish')
[root, data, store, File.join(data, 'places'), wish].each { |d| Dir.mkdir(d) unless Dir.exist?(d) }
File.write(File.join(wish, 'tools.json'), JSON.generate('format' => 1, 'tools' => []))
p = UG::Places.new({ 'account' => { 'name' => 'agent', 'owner' => 'owner', 'folder' => root } }, data, store)
pending = p.send(:tools_wish_pending?)
abort "tools_wish_pending? is not a boolean: #{pending.inspect}" unless pending == true
p.instance_variable_set(:@wish_pending, pending)
p.instance_variable_set(:@real_commit, '0123456789abcdef0123456789abcdef01234567')
p.instance_variable_set(:@tools_manifest, [])
p.define_singleton_method(:configured_source_id) { 'a' * 64 }
path = File.join(data, 'places', '0123456789abcdef0123456789abcdef01234567.json')
p.send(:write_manifest!, path, '0123456789abcdef0123456789abcdef01234567', {}, [], [], [])
doc = JSON.parse(File.read(path))
abort "manifest wish_pending is #{doc['wish_pending'].inspect}" unless doc['wish_pending'] == true
puts 'ok'
RUBY
) || fail "wish pending manifest check failed: $out"
  assert_eq 'ok' "$out" 'a present wish records wish_pending true in the places manifest'
}

t_49_44() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  ct_validate '{"format":1,"tools":[{"name":"gh","url":"https://x.invalid/a","sha256":"'"$sha"'"}]}'
  ct_invalid 'missing version'
  assert_eq 'tools.yml: item 1: version must be given' \
    "$(/usr/bin/ruby -rjson -e 'puts JSON.parse(ARGV[0])["text"]' "$CT_OUT")" \
    'a missing version names only the item'
}
