csy_run() {
  CS_RC=0
  CS_OUT=$("$CS_BIN" --config "$CS_CONFIG" "$@" 2>&1) || CS_RC=$?
}

csy_fixture() {
  ug_mktemp_dir
  CS_DIR=$(cd "$UG_TMPDIR" && pwd -P)
  CS_BIN=$UG_REPO_ROOT/core/bin/ug-sync
  CS_CONFIG=$CS_DIR/host.yml
  CS_ROOT=$CS_DIR/installation
  local name
  name=$(ca_test_name "$(id -un)")
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/example.pub]\nsource: file://%s/server.git\nbranch: next\n' "$name" "$CS_ROOT" "$CS_DIR" >"$CS_CONFIG"
}

t_46_1() {
  csy_fixture
  printf 'account:\n  name: %s\n  folder: %s\n' "$(ca_test_name "$(id -un)")" "$CS_ROOT" >"$CS_CONFIG"
  csy_run --json
  assert_eq 0 "$CS_RC" 'an account without a source works'
  assert_contains '"connected":false' "$CS_OUT" 'no source means nothing connected'
  local rc=0
  "$CS_BIN" --check >/dev/null 2>&1 || rc=$?
  assert_eq 78 "$rc" 'no implicit settings file'
  mkdir -p "$CS_ROOT/config" "$CS_ROOT/owner"
  ln -s 0123456789abcdef0123456789abcdef01234567 "$CS_ROOT/config/current"
  csy_run --json
  assert_eq 78 "$CS_RC" 'an account-only config keeps an active delivery'
  assert_contains 'missing source' "$CS_OUT" 'the missing source is named'
  assert_contains 'restore source in host.yml or withdraw' "$CS_OUT" 'the missing source gives the next step'
  rm "$CS_ROOT/config/current"
  rm "$CS_CONFIG"
  csy_run --json
  assert_eq 78 "$CS_RC" 'a missing host config is refused'
  assert_contains 'host settings missing' "$CS_OUT" 'the missing host config is named'
  assert_contains 'restore host.yml or withdraw' "$CS_OUT" 'the missing host config gives the next step'
}

t_46_2() {
  csy_fixture
  printf 'branch: next\n' >>"$CS_CONFIG"
  csy_run
  assert_eq 78 "$CS_RC" 'duplicate keys are refused'
  assert_contains 'YAML field' "$CS_OUT" 'duplicate keys reported before normalization'
  printf 'account: {}\n---\nsource: /tmp/second\n' >"$CS_CONFIG"
  csy_run
  assert_eq 78 "$CS_RC" 'a second document cannot hide settings'
}

t_46_3() {
  csy_fixture
  local rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_CONFIG" >"$CS_DIR/normalized" || fail 'named branch refused'
  /usr/bin/ruby -rjson -e 'h=JSON.parse(File.read(ARGV.first)); exit(h["branch"]=="next" && h["every"]==60 && h["account"]["folder"]==ARGV.last)' "$CS_DIR/normalized" "$CS_ROOT" || fail 'wrong launch settings'
  sed 's/^branch: next/branch: main/' "$CS_CONFIG" >"$CS_DIR/main.yml"
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_DIR/main.yml" >"$CS_DIR/main.json" || fail 'explicit main branch refused'
  /usr/bin/ruby -rjson -e 'exit(JSON.parse(File.read(ARGV.first))["branch"]=="main")' "$CS_DIR/main.json" || fail 'main branch not kept'
  sed 's/^branch: next/branch: release-test/' "$CS_CONFIG" >"$CS_DIR/custom.yml"
  /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_DIR/custom.yml" >/dev/null || fail 'explicit custom branch refused'
  sed '/^branch: next/d' "$CS_CONFIG" >"$CS_DIR/missing.yml"
  rc=0; /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_DIR/missing.yml" >/dev/null 2>"$CS_DIR/missing.err" || rc=$?
  assert_eq 78 "$rc" 'a missing branch is refused'
  assert_contains 'missing branch' "$(<"$CS_DIR/missing.err")" 'the missing branch is named'
  sed 's|^branch: next|branch: ../bad|' "$CS_CONFIG" >"$CS_DIR/bad.yml"
  rc=0; /usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_DIR/bad.yml" >/dev/null 2>"$CS_DIR/bad.err" || rc=$?
  assert_eq 78 "$rc" 'an invalid branch is refused'
}

csy_install() {
  csy_fixture
  export CS_PUBLISHED=$CS_DIR/status
  mkdir -m 755 "$CS_ROOT" "$CS_ROOT/config" "$CS_DIR/status" || fail 'create installation'
  mkdir -m 700 "$CS_ROOT/owner" || fail 'create private data'
  cp -R "$UG_REPO_ROOT/core/bin" "$UG_REPO_ROOT/core/lib" "$CS_ROOT/" || fail 'stage commands'
  CS_BIN=$CS_ROOT/bin/ug-sync
  /usr/bin/ruby -i -pe 'gsub("/Users/Shared/underground-status", ENV.fetch("CS_PUBLISHED")); gsub("safe_dir(account[\x27folder\x27], 0,", "safe_dir(account[\x27folder\x27], Process.uid,")' "$CS_BIN" || fail 'isolate published status and installation user'
}

t_46_4() {
  csy_install
  exec 8>>"$CS_ROOT/owner/sync.lock"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' || fail 'hold sync lock'
  csy_run
  exec 8>&-
  assert_eq 75 "$CS_RC" "a second sync cannot start: $CS_OUT"
  [[ ! -e $CS_ROOT/owner/fetched ]] || fail 'a busy sync fetched'
}

csy_install_without_links() {
  csy_install
  printf '\n%s\n' 'module UG' '  class Links' '    def initialize(config); end' '    def apply(old, fresh, check:, store: nil); raise unless old.empty? && fresh.empty?; []; end' '  end' 'end' >>"$CS_ROOT/lib/links.rb"
}

t_46_5() {
  csy_install_without_links
  local repo=$CS_DIR/input current=$CS_ROOT/config/current
  export GIT_AUTHOR_NAME=example GIT_AUTHOR_EMAIL=example@example.org GIT_COMMITTER_NAME=example GIT_COMMITTER_EMAIL=example@example.org
  git init -q --bare "$CS_DIR/server.git" && git init -q -b next "$repo" || fail 'create repository'
  printf 'places: [{from: item.txt}]\n' >"$repo/places.yml"
  printf 'good\n' >"$repo/item.txt"
  git -C "$repo" add . && git -C "$repo" commit -qm first && git -C "$repo" push -q "$CS_DIR/server.git" next || fail 'publish initial config'
  csy_run --check
  assert_eq 0 "$CS_RC" "check config: $CS_OUT"
  [[ ! -L $current && ! -e $CS_PUBLISHED/underground.json ]] || fail 'check changed delivery or status'
  csy_run
  assert_eq 0 "$CS_RC" "deliver config: $CS_OUT"
  assert_eq good "$(<"$current/item.txt")" 'content reached store'
  local first
  first=$(readlink "$current")
  printf 'places: [\n' >"$repo/places.yml"
  git -C "$repo" commit -qam invalid && git -C "$repo" push -q "$CS_DIR/server.git" next || fail 'publish invalid config'
  csy_run --json
  assert_eq 78 "$CS_RC" "reject invalid config: $CS_OUT"
  assert_eq "$first" "$(readlink "$current")" 'bad push retained good config'
  assert_contains '"attention"' "$(<"$CS_PUBLISHED/underground.json")" 'bad push reached status'
  assert_contains "$first" "$(<"$CS_PUBLISHED/underground.json")" 'status names last delivered commit'
  printf 'places: []\n' >"$repo/places.yml"
  git -C "$repo" commit -qam remove && git -C "$repo" push -q "$CS_DIR/server.git" next || fail 'publish removal'
  csy_run --json
  assert_eq 78 "$CS_RC" "an unapproved withdrawal is refused: $CS_OUT"
  assert_contains 'withdrawal not approved' "$CS_OUT" 'the refusal names the unapproved withdrawal'
  assert_eq "$first" "$(readlink "$current")" 'an unapproved withdrawal keeps the good config'
  csy_run --check --json
  assert_eq 0 "$CS_RC" "a withdrawal preview: $CS_OUT"
  assert_contains '"removals":["place:item.txt"]' "$CS_OUT" 'the preview names the removed placement'
  local plan_id
  plan_id=$(printf '%s' "$CS_OUT" | /usr/bin/ruby -rjson -e 'puts JSON.parse(STDIN.read)["withdrawal"]["plan_id"]')
  [[ $plan_id =~ ^[0-9a-f]{64}$ ]] || fail 'the preview gives a plan id'
  printf '%s' "$CS_OUT" | /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson -e 'UG::Places.write_approval(ARGV[0], JSON.parse(STDIN.read)["withdrawal"])' "$CS_ROOT/owner" || fail 'cannot write the approval'
  csy_run
  assert_eq 0 "$CS_RC" "resume delivery: $CS_OUT"
  [[ ! -e $current/item.txt && -f $CS_ROOT/config/$first/item.txt ]] || fail 'removed item is active or old copy gone'
  [[ ! -e $CS_ROOT/owner/withdrawal-approval.json ]] || fail 'the approval is consumed'
}

t_46_6() {
  local out
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rresult -e '
    print UG::Result.error_fields(UG::Error.new(78, "id", "text", ""))["action"].inspect
  ')
  assert_eq '""' "$out" 'an empty action stays an empty string without a fallback'
}

t_46_7() {
  csy_fixture
  local long path out rc=0
  long=$(printf '%*s' 256 '' | tr ' ' 'a')
  path=$(printf 'part%.0s/' {1..820})
  path="${path}file"
  printf 'security_rules:\n  - %s\n  - %s\n' "$long" "$path" >>"$CS_CONFIG"
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_CONFIG" 2>"$CS_DIR/v.err") || rc=$?
  assert_eq 0 "$rc" "long security rules load: $(<"$CS_DIR/v.err")"
  assert_contains "\"$long\"" "$out" 'the 256-byte security rule is kept'
  assert_contains "\"$path\"" "$out" 'the rule longer than 4096 bytes is kept'
}

t_46_8() {
  csy_fixture
  local out rc=0
  cp "$CS_CONFIG" "$CS_DIR/duplicate.yml"
  printf '%s\n' 'secret_grants:' '  A:' '    bogus: 1' '  a: {}' >>"$CS_CONFIG"
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_CONFIG" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'a grant with an unknown field is refused'
  assert_contains 'unknown field secret_grants.A.bogus' "$out" 'the per-grant field error comes first'
  assert_contains 'correct host.yml and push it again' "$out" 'the field error keeps the host action'
  printf '%s\n' 'secret_grants:' '  A:' '    access: readable' '  a:' '    access: readable' \
    >>"$CS_DIR/duplicate.yml"
  rc=0
  out=$(/usr/bin/ruby "$UG_REPO_ROOT/core/lib/sync.rb" --validate "$CS_DIR/duplicate.yml" 2>&1) || rc=$?
  assert_eq 78 "$rc" 'case-folded duplicate grants are refused'
  assert_contains 'missing or invalid secret_grants' "$out" 'the duplicate grant is named'
}

t_76_6() {
  csy_install
  cat >>"$CS_ROOT/lib/services.rb" <<'RUBY' || fail 'cannot install the services observer'
module UG
  module Services
    class Engine
      def initialize(*); end
      def sandbox_permission_withdrawn?; ENV['CS_WITHDRAWN'] == '1'; end
      def apply(**); File.write(ENV.fetch('CS_APPLIED'), 'applied'); {}; end
    end
  end
end
RUBY
  export CS_APPLIED=$CS_DIR/applied
  csy_run
  [[ $CS_RC != 0 ]] || fail 'the delivery from a missing source succeeded'
  [[ ! -e $CS_APPLIED ]] || fail 'a failed delivery updated the services without a reason'
  export CS_WITHDRAWN=1
  csy_run
  [[ $CS_RC != 0 ]] || fail 'the delivery from a missing source succeeded'
  [[ -e $CS_APPLIED ]] || fail 'a failed delivery kept a permission that the owner took back'
}
