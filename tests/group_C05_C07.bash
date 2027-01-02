# shellcheck shell=bash

g61_c05_build_main_next() {
  local remote=$1 work=$2 clone=$3 sha_main sha_next
  sha_main=$(printf '%064d' 0 | tr '0' 'a')
  sha_next=$(printf '%064d' 0 | tr '0' 'b')
  cs_git -C "$work" symbolic-ref HEAD refs/heads/main || return 1
  printf 'places: [{from: item.txt}]\n' >"$work/places.yml" || return 1
  printf 'main\n' >"$work/item.txt" || return 1
  cat >"$work/tools.yml" <<YAML || return 1
format: 1
tools:
  - name: gh
    version: "1.0"
    url: https://example.invalid/gh-1.0.zip
    sha256: $sha_main
YAML
  cs_git -C "$work" add -A || return 1
  cs_git -C "$work" commit -q -m main || return 1
  cs_git -C "$work" push -q "$remote" main || return 1
  G61_C05_MAIN_TIP=$(cs_git --git-dir="$remote" rev-parse main) || return 1
  cs_git -C "$work" checkout -q -b next || return 1
  printf 'next\n' >"$work/item.txt" || return 1
  cat >"$work/tools.yml" <<YAML || return 1
format: 1
tools:
  - name: gh
    version: "2.0"
    url: https://example.invalid/gh-2.0.zip
    sha256: $sha_next
YAML
  cs_git -C "$work" add -A || return 1
  cs_git -C "$work" commit -q -m next || return 1
  cs_git -C "$work" push -q "$remote" next || return 1
  G61_C05_NEXT_TIP=$(cs_git --git-dir="$remote" rev-parse next) || return 1
  cs_git --git-dir="$remote" symbolic-ref HEAD refs/heads/next || return 1
  G61_C05_MAIN_SHA=$sha_main
  G61_C05_NEXT_SHA=$sha_next
  if [[ -n $clone ]]; then
    rm -rf -- "$clone" || return 1
    cs_git clone -q "$remote" "$clone" || return 1
    cs_git -C "$clone" checkout -q next || return 1
  fi
}

g61_c05_active_tools_fixture() {
  ct_tools_yml "$CT_REPO/tools.yml" "2.103.3"
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write active places'
  printf 'one\n' >"$CT_REPO/item.txt" || fail 'cannot write active item'
  ct_publish g61-c05-active
  ct_sync_run
  assert_eq 0 "$CT_RC" "g61 active tool sync: $CT_OUT"
  mkdir -p "$CT_ROOT/tools/gh/2.103.3/bin" || fail 'cannot make the active tool store'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/gh" "$CT_ROOT/tools/gh/2.103.3" \
    "$CT_ROOT/tools/gh/2.103.3/bin" || fail 'cannot set the tool store modes'
  printf '#!/bin/sh\nprintf "gh 2.103.3\\n"\n' >"$CT_ROOT/tools/gh/2.103.3/bin/gh" ||
    fail 'cannot write the active tool program'
  chmod 555 "$CT_ROOT/tools/gh/2.103.3/bin/gh" || fail 'cannot protect the active tool program'
  ln -s 2.103.3 "$CT_ROOT/tools/gh/current" || fail 'cannot link the active tool'
  local commit
  commit=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active commit'
  printf '{"format":1,"commit":"%s","at":"2026-12-26T04:00:00Z","state":"done","tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""}]}\n' \
    "$commit" >"$CT_ROOT/tools/result.json" || fail 'cannot write the active tool result'
  chmod 644 "$CT_ROOT/tools/result.json" || fail 'cannot set the tool result mode'
}

g61_c05_guard_run() {
  local root=$1 path=$2 owner
  owner=$(id -un) || return 1
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rguard - "$root" "$path" "$owner" <<'RUBY'
root, path, owner = ARGV
g = UG::Guard.new(
  { 'account' => { 'name' => 'managed', 'owner' => owner, 'folder' => root } },
  users: { 'owner' => { uid: Process.uid, home: root }, 'agent' => nil, 'live' => nil }
)
begin
  g.check_path!(path)
  puts 'ok'
rescue UG::Error => e
  puts "#{e.code} #{e.id} #{e.message}; #{e.action}"
end
RUBY
}

g61_c05_stage_approved_binding() {
  local config=$1 plan=$2 owner_dir preview got doc
  owner_dir=$(ug_sync_owner_dir_path) || return 1
  preview=$(ug_sync_source_preview_json "$config" "$owner_dir") || { printf '%s\n' "$preview" >&2; return 1; }
  got=$(printf '%s' "$preview" | /usr/bin/ruby -rjson -e 'print JSON.parse(STDIN.read).fetch("source_binding").fetch("plan_id")') || return 1
  [[ $got == "$plan" ]] || { printf 'source preview plan %s differs from %s\n' "$got" "$plan" >&2; return 1; }
  doc=$(printf '%s' "$preview" | UG_PLAN="$plan" /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rsync -rsource -rjson -e '
raw = STDIN.read
puts JSON.generate(UG::Source.approved_binding_doc(raw, ENV.fetch("UG_PLAN")))
') || return 1
  printf '%s\n' "$doc" >"$CA_ROOT/source-binding.json" || return 1
  chmod 600 "$CA_ROOT/source-binding.json"
}

t_61_1() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha words
  sha=$(ct_sha)
  words=$(/usr/bin/ruby -rjson -e 'print JSON.generate(Array.new(20) { "--arg" })') || fail 'cannot build 20 test words'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'","test":'"$words"'}]}'
  ct_valid 'a 20-word start test is accepted'
  words=$(/usr/bin/ruby -rjson -e 'print JSON.generate(Array.new(21) { "--arg" })') || fail 'cannot build 21 test words'
  ct_validate '{"format":1,"tools":[{"name":"gh","version":"1.0","url":"https://x.invalid/a","sha256":"'"$sha"'","test":'"$words"'}]}'
  ct_invalid 'a 21-word start test is rejected'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort d.inspect unless d["ok"] == false && d["code"] == 78 && d["id"] == "tools-invalid" &&
  d["text"].include?("test must be a list of 1 to 20 words")
' "$CT_OUT" || fail 'the 21-word refusal names the 1 to 20 word rule'
}

t_61_2() {
  ct_sync_fixture
  local sha_a sha_b good wish_before
  sha_a=$(ct_sha)
  sha_b=$(printf '%064d' 0 | tr '0' 'b')
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.0.tar.gz
    sha256: $sha_a
    program: bin/alpha
    strip: 1
  - name: beta
    version: "1.0"
    kind: tar.gz
    url: https://downloads.invalid/beta-1.0.tar.gz
    sha256: $sha_b
    program: bin/beta
    strip: 1
YAML
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write base places'
  printf 'one\n' >"$CT_REPO/item.txt" || fail 'cannot write base item'
  ct_publish ambiguous-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "base tool list sync: $CT_OUT"
  good=$(readlink "$CT_ROOT/config/current") || fail 'cannot read base commit'
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.0.tar.gz
    sha256: $sha_a
    program: bin/alpha
    strip: 1
  - name: alpha
    version: "2.0"
    kind: tar.gz
    url: https://downloads.invalid/alpha-2.0.tar.gz
    sha256: $sha_b
    program: bin/alpha
    strip: 1
YAML
  printf 'two\n' >"$CT_REPO/item.txt" || fail 'cannot write duplicate item'
  ct_publish ambiguous-duplicate
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "duplicate ambiguous tool selection is refused: $CT_OUT"
  assert_contains '"id":"tools-invalid"' "$CT_OUT" 'the duplicate selection names tools-invalid'
  assert_contains 'a second entry uses the name alpha' "$CT_OUT" 'the duplicate selection names the repeated tool'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'the duplicate selection keeps the active config'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the duplicate selection keeps the active wish'
  assert_eq one "$(<"$CT_ROOT/config/current/item.txt")" 'the duplicate selection delivers no new content'
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    kind: tar.gz
    url: https://downloads.invalid/alpha-1.0.tar.gz
    sha256: $sha_a
    program: bin/alpha
    strip: 1
  - name: beta
    version: "1.0"
    kind: tar.gz
    url: https://downloads.invalid/beta-1.0.tar.gz
    sha256: $sha_b
    program: bin/beta
    strip: 1
YAML
  cat >"$CT_REPO/places.yml" <<YAML
places:
  - from: item.txt
    to: .config/a.txt
    requires_tool: alpha
  - from: item.txt
    to: .config/b.txt
    requires_tool: beta@1.0
YAML
  ct_publish ambiguous-requires
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "ambiguous requires_tool resolution is refused: $CT_OUT"
  assert_contains '"id":"places-invalid"' "$CT_OUT" 'the ambiguous requirement names places-invalid'
  assert_contains 'two entries for the same source differ in requires_tool' "$CT_OUT" \
    'the ambiguous requirement names the conflicting requires_tool'
  assert_eq "$good" "$(readlink "$CT_ROOT/config/current")" 'the ambiguous requirement keeps the active config'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the ambiguous requirement keeps the active wish'
}

t_61_3() {
  cs_fixture
  g61_c05_build_main_next "$CS_REMOTE" "$CS_WORK" "$CS_CLONE" || fail 'cannot build the main and next repositories'
  printf 'format: 1\ntools:\n  - name: gh\n    version: "9.9"\n    url: https://example.invalid/gh-9.9.zip\n    sha256: %s\n' \
    "$(printf '%064d' 0 | tr '0' 'c')" >"$CS_CLONE/tools.yml" || fail 'cannot write the dirty working copy list'
  cs_prod_install
  mkdir -m 755 "$CS_PROD/wish" || fail 'cannot make the production wish folder'
  cs_prod_config "$CS_CLONE" main
  cs_prod_run --check --json
  assert_eq 0 "$CS_PROD_RC" "production local source preview: $CS_PROD_OUT"
  local preview=$CS_BASE/g61-c05-preview.json plan
  printf '%s' "$CS_PROD_OUT" >"$preview" || fail 'cannot save the production preview'
  assert_eq main "$(cs_file_get "$preview" source_binding.branch)" 'the preview keeps the configured main branch'
  assert_eq "$G61_C05_MAIN_TIP" "$(cs_file_get "$preview" commit)" 'the preview uses the main tip, not the checkout HEAD next tip'
  plan=$(cs_file_get "$preview" source_binding.plan_id)
  [[ $plan =~ ^[0-9a-f]{64}$ ]] || fail "the source binding plan is not 64 hex: $plan"
  cs_prod_request approve "$CS_CLONE" main "$preview" "$plan"
  assert_eq '' "$(cs_error_field code)" 'approving the local source binding works'
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "production delivery uses the configured branch: $CS_PROD_OUT"
  local current=$CS_PROD/config/current wish=$CS_PROD/wish/tools.json
  assert_eq "$G61_C05_MAIN_TIP" "$(readlink "$current")" 'the delivery points at the main tip'
  assert_eq main "$(<"$current/item.txt")" 'the delivery placed the main content'
  [[ -f $wish && ! -L $wish ]] || fail 'the delivery wrote the wish'
  assert_eq "$G61_C05_MAIN_TIP" "$(cs_file_get "$wish" commit)" 'the wish names the main commit'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
abort d.inspect unless d["format"] == 1 && d["tools"].is_a?(Array) && d["tools"].length == 1
t = d["tools"][0]
abort t.inspect unless t["name"] == "gh" && t["version"] == "1.0" &&
  t["url"] == "https://example.invalid/gh-1.0.zip" && t["sha256"] == ARGV[1]
' "$wish" "$G61_C05_MAIN_SHA" || fail 'the wish keeps the configured branch tool pin'
  [[ $(readlink "$current") != "$G61_C05_NEXT_TIP" ]] || fail 'the delivery used the checkout HEAD next tip'
  assert_eq next "$(cs_git -C "$CS_CLONE" rev-parse --abbrev-ref HEAD)" 'the checkout still has next checked out'
  assert_contains '9.9' "$(<"$CS_CLONE/tools.yml")" 'the working copy change remains only in the checkout'
}

t_61_4() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  local places=$IN47_OWNER/places manifest=$IN47_OWNER/places/$c1.json
  local installer=$IN47_ROOT/bin/ug-install-tool installer_before tool_before
  mkdir -p "$IN47_ROOT/config" "$places" "$IN47_TOOLS/demo/1.0" || fail 'cannot make the request fixture'
  chmod 755 "$IN47_ROOT/config" "$places" "$IN47_TOOLS" "$IN47_TOOLS/demo" "$IN47_TOOLS/demo/1.0"
  printf 'demo tool\n' >"$IN47_TOOLS/demo/1.0/demo" || fail 'cannot write the protected tool'
  chmod 555 "$IN47_TOOLS/demo/1.0/demo" || fail 'cannot protect the tool program'
  ln -s 1.0 "$IN47_TOOLS/demo/current" || fail 'cannot link the active tool'
  ln -s "$c1" "$IN47_ROOT/config/current" || fail 'cannot link the active config'
  installer_before=$(_ug_sha256 <"$installer")
  tool_before=$(tree_digest "$IN47_TOOLS/demo")
  printf '{"format":1,"tools":[{"name":"demo","version":"2.0","state":"active"}]}\n' >"$manifest" ||
    fail 'cannot write the agent-edited selection'
  chmod 664 "$manifest"
  in47_write_wish "$c1" "[$(in47_tool demo 2.0.0)]"
  in47_tools_run
  assert_eq 77 "$in47_rc" "an agent-writable tool selection request is refused ($in47_err)"
  assert_contains 'owner-only' "$in47_err" 'the agent request refusal names the owner-only rule'
  assert_contains 'ask the owner' "$in47_err" 'the agent request refusal tells the agent to ask the owner'
  assert_eq 0 "$(in47_calls)" 'the refused agent request runs no installer'
  [[ ! -e $IN47_TOOLS/result.json ]] || fail 'the refused agent request wrote a result'
  assert_eq "$installer_before" "$(_ug_sha256 <"$installer")" 'the installer is unchanged'
  assert_eq "$tool_before" "$(tree_digest "$IN47_TOOLS/demo")" 'the tool store is unchanged'
  printf '{"format":1,"tools":[{"name":"demo","version":"1.0","state":"active"}]}\n' >"$manifest" ||
    fail 'cannot write the owner selection'
  chmod 600 "$manifest"
  in47_write_wish "$c1" "[$(in47_tool demo 2.0.0)]"
  chmod 664 "$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a group-writable agent wish is handled ($in47_err)"
  assert_eq refused "$(in47_result .state)" 'the group-writable wish is refused'
  assert_contains writable "$(in47_result .text)" 'the group-writable wish names the open mode'
  assert_eq 0 "$(in47_calls)" 'the denied wish runs no installer'
  assert_eq "$installer_before" "$(_ug_sha256 <"$installer")" 'the denied wish leaves the installer unchanged'
  assert_eq "$tool_before" "$(tree_digest "$IN47_TOOLS/demo")" 'the denied wish leaves the tool store unchanged'
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_bin_payload 1.0.0 ok
  local sha store_before
  sha=$(in47_sha "$IN47_PAY/file")
  store_before=$(tree_digest "$IN47_STORE")
  IN47_OWNER_NAME=root
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" "a foreign-owned store refuses the install request ($IN47_ERR)"
  assert_contains 'must belong to' "$IN47_ERR" 'the foreign-owned store refusal names the owner rule'
  assert_eq "$store_before" "$(tree_digest "$IN47_STORE")" 'the foreign-owned store refusal changes nothing'
  [[ ! -e $IN47_STORE/demo && ! -e $IN47_STORE/install.log ]] || fail 'the refused install wrote store files'
  in47_cleanup_fixture
}

t_61_5() {
  ug_mktemp_dir
  local base
  base=$(cd "$UG_TMPDIR" && pwd -P)/g61-c05-root || fail 'cannot resolve the guard fixture root'
  local bin=$base/bin approval=$base/owner/withdrawal-approval.json state=$base/owner/services.state.json
  local installer=$bin/ug-install-tool out before installer_before approval_before state_before
  mkdir -p "$base/config" "$base/owner" "$base/tools" "$bin" || fail 'cannot make the guard fixture'
  chmod 755 "$base" "$base/config" "$base/tools" "$bin" || fail 'cannot set the guard fixture modes'
  chmod 700 "$base/owner" || fail 'cannot protect the owner folder'
  printf '#!/bin/sh\nexit 0\n' >"$installer" || fail 'cannot write the installer'
  chmod 555 "$installer"
  printf '{"format":1,"plan_id":"%s","approved_at":"2026-12-26T04:00:00Z"}\n' \
    "$(printf '%064d' 0 | tr '0' 'a')" >"$approval" || fail 'cannot write the approval'
  chmod 600 "$approval"
  printf '{"format":1,"enabled":[]}\n' >"$state" || fail 'cannot write the state file'
  chmod 600 "$state"
  before=$(tree_digest "$base")
  installer_before=$(_ug_sha256 <"$installer")
  approval_before=$(_ug_sha256 <"$approval")
  state_before=$(_ug_sha256 <"$state")
  out=$(g61_c05_guard_run "$base" "$installer") || fail "guard crashed: $out"
  assert_eq ok "$out" 'the untouched installer passes the guard'
  out=$(g61_c05_guard_run "$base" "$approval") || fail "guard crashed: $out"
  assert_eq ok "$out" 'the untouched approval passes the guard'
  out=$(g61_c05_guard_run "$base" "$state") || fail "guard crashed: $out"
  assert_eq ok "$out" 'the untouched state file passes the guard'
  chmod 664 "$approval" || fail 'cannot open the approval mode'
  out=$(g61_c05_guard_run "$base" "$approval") || fail "guard crashed: $out"
  assert_contains '77 guard-path' "$out" 'an agent-writable approval is refused 77'
  assert_contains 'is writable by group or others' "$out" 'the approval refusal names the open mode'
  chmod 600 "$approval"
  chmod 664 "$state" || fail 'cannot open the state mode'
  out=$(g61_c05_guard_run "$base" "$state") || fail "guard crashed: $out"
  assert_contains '77 guard-path' "$out" 'an agent-writable state file is refused 77'
  assert_contains 'is writable by group or others' "$out" 'the state refusal names the open mode'
  chmod 600 "$state"
  chmod 755 "$installer" || fail 'cannot open the installer mode'
  out=$(g61_c05_guard_run "$base" "$installer") || fail "guard crashed: $out"
  assert_contains '77 guard-path' "$out" 'an agent-writable installer is refused 77'
  assert_contains 'is writable' "$out" 'the installer refusal names the writable file'
  chmod 555 "$installer"
  mv "$approval" "$base/approval.saved" || fail 'cannot move the approval'
  ln -s "$base/approval.saved" "$approval" || fail 'cannot link the approval'
  out=$(g61_c05_guard_run "$base" "$approval") || fail "guard crashed: $out"
  assert_contains '77 guard-path' "$out" 'a replaced approval link is refused 77'
  assert_contains 'is a symlink' "$out" 'the replaced approval refusal names the link'
  rm -f "$approval" && mv "$base/approval.saved" "$approval" || fail 'cannot restore the approval'
  assert_eq "$before" "$(tree_digest "$base")" 'the denied guard checks leave the tree unchanged'
  assert_eq "$installer_before" "$(_ug_sha256 <"$installer")" 'the installer is unchanged'
  assert_eq "$approval_before" "$(_ug_sha256 <"$approval")" 'the approval is unchanged'
  assert_eq "$state_before" "$(_ug_sha256 <"$state")" 'the state file is unchanged'
  ct_sync_fixture
  g61_c05_active_tools_fixture
  local ct_installer=$CT_ROOT/bin/ug-install-tool
  local ct_approval=$CT_ROOT/owner/withdrawal-approval.json ct_state=$CT_ROOT/owner/services.state.json
  local ct_before ct_installer_before ct_approval_before ct_state_before ct_wish_before ct_current
  [[ -f $ct_installer && ! -L $ct_installer ]] || fail 'the active delivery has no installer'
  printf '{"format":1,"plan_id":"%s","approved_at":"2026-12-26T04:00:00Z"}\n' \
    "$(printf '%064d' 0 | tr '0' 'a')" >"$ct_approval" || fail 'cannot write the active approval'
  chmod 600 "$ct_approval"
  printf '{"format":1,"enabled":[]}\n' >"$ct_state" || fail 'cannot write the active state'
  chmod 600 "$ct_state"
  ct_current=$(readlink "$CT_ROOT/config/current")
  ct_before=$(tree_digest "$CT_ROOT/config")
  ct_installer_before=$(_ug_sha256 <"$ct_installer")
  ct_approval_before=$(_ug_sha256 <"$ct_approval")
  ct_state_before=$(_ug_sha256 <"$ct_state")
  ct_wish_before=$(<"$CT_ROOT/wish/tools.json")
  chmod 664 "$CT_CONFIG"
  ct_sync_run --json
  assert_eq 77 "$CT_RC" "an agent-writable host config is refused: $CT_OUT"
  assert_contains '"id":"host-settings"' "$CT_OUT" 'the host config refusal names host-settings'
  assert_contains 'owner-only host settings' "$CT_OUT" 'the host config refusal names the owner-only rule'
  assert_contains 'ask the owner' "$CT_OUT" 'the host config refusal tells the agent to ask the owner'
  assert_eq "$ct_current" "$(readlink "$CT_ROOT/config/current")" 'the host config refusal keeps the active delivery'
  assert_eq "$ct_before" "$(tree_digest "$CT_ROOT/config")" 'the host config refusal keeps the config store'
  assert_eq "$ct_wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the host config refusal keeps the wish'
  assert_eq "$ct_installer_before" "$(_ug_sha256 <"$ct_installer")" 'the host config refusal keeps the installer'
  assert_eq "$ct_approval_before" "$(_ug_sha256 <"$ct_approval")" 'the host config refusal keeps the approval'
  assert_eq "$ct_state_before" "$(_ug_sha256 <"$ct_state")" 'the host config refusal keeps the state file'
  chmod 644 "$CT_CONFIG"
}

t_61_6() {
  csetup_fixture
  csetup_install_account
  : >"$CA_ST/sudo.log" || fail 'cannot reset the account install sudo log'
  local remote=$CA_T/g61-c05-next.git work=$CA_T/g61-c05-next-work
  local before_record out rc=0
  cs_git init -q --bare --template= "$remote" || fail 'cannot create the next remote'
  cs_git --git-dir="$remote" symbolic-ref HEAD refs/heads/next || fail 'cannot set the remote default branch next'
  cs_git init -q --template= "$work" || fail 'cannot create the next work repository'
  cs_git -C "$work" symbolic-ref HEAD refs/heads/next || fail 'cannot set the work branch next'
  printf 'places: [{from: item.txt}]\n' >"$work/places.yml" || fail 'cannot write next places'
  printf 'next\n' >"$work/item.txt" || fail 'cannot write next item'
  cs_git -C "$work" add -A || fail 'cannot add next files'
  cs_git -C "$work" commit -q -m next || fail 'cannot commit next'
  cs_git -C "$work" push -q "$remote" next || fail 'cannot push next'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\nsource: file://%s\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" "$remote" >"$CS_SYNC" || fail 'cannot write the branch-less sync config'
  before_record=$(<"$CA_FS/opt/underground/record")
  out=$(ca_cli --config "$CS_SYNC" 2>&1) || rc=$?
  assert_eq 78 "$rc" "a second setup without a branch is refused: $out"
  assert_contains 'missing branch' "$out" 'the missing branch is named'
  assert_contains 'set explicit branch in host.yml' "$out" 'the explicit branch action is shown'
  [[ ! -s $CA_ST/sudo.log ]] || fail 'the missing branch refusal called sudo'
  [[ ! -e $CA_FS/opt/underground/owner && ! -L $CA_FS/opt/underground/owner ]] ||
    fail 'the missing branch refusal created the owner folder'
  [[ ! -e $CA_FS/opt/underground/bin && ! -e $CA_FS/opt/underground/lib ]] ||
    fail 'the missing branch refusal installed sync runtime'
  [[ ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] ||
    fail 'the missing branch refusal installed the LaunchAgent'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the account record is unchanged'
}

t_61_7() {
  csetup_fixture
  csetup_install_account
  local remote=$CA_T/g61-c05-remote.git work=$CA_T/g61-c05-work clone=$CA_T/g61-c05-clone
  cs_git init -q --bare --template= "$remote" || fail 'cannot create the main and next remote'
  cs_git --git-dir="$remote" symbolic-ref HEAD refs/heads/main || fail 'cannot set the remote branch'
  cs_git init -q --template= "$work" || fail 'cannot create the work repository'
  g61_c05_build_main_next "$remote" "$work" "$clone" || fail 'cannot build the main and next repositories'
  assert_eq next "$(cs_git -C "$clone" rev-parse --abbrev-ref HEAD)" 'the local checkout is on the next branch'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\nsource: %s\nbranch: main\nevery: 30\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" "$clone" >"$CS_SYNC" || fail 'cannot write the explicit main sync config'
  local out rc=0 plan
  out=$(ca_cli --config "$CS_SYNC" --check 2>&1) || rc=$?
  assert_eq 0 "$rc" "explicit main setup check: $out"
  assert_contains 'branch: main' "$out" 'the setup preview shows main'
  assert_contains "commit: $G61_C05_MAIN_TIP" "$out" 'the setup preview uses the main commit'
  [[ $out != *"$G61_C05_NEXT_TIP"* ]] || fail 'the setup preview used the next branch commit'
  plan=$(printf '%s\n' "$out" | sed -n 's/^  plan id: //p')
  [[ $plan =~ ^[0-9a-f]{64}$ ]] || fail "the setup preview plan id is not 64 hex: $plan"
  csetup_stage_sync
  g61_c05_stage_approved_binding "$CS_SYNC" "$plan" || fail 'cannot stage the approved main source binding'
  ca_root install
  assert_eq 0 "$CA_RC" "the second setup with explicit main succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the second setup ends PASS'
  local host=$CA_FS/opt/underground/owner/host.yml binding=$CA_FS/opt/underground/owner/source-binding.json
  [[ -f $host && ! -L $host ]] || fail 'the second setup did not write host.yml'
  assert_eq 600 "$(stat -f '%Lp' "$host")" 'the installed host.yml is owner only'
  assert_contains '"branch":"main"' "$(<"$host")" 'the installed host.yml records main'
  [[ $(<"$host") != *'"branch":"next"'* ]] || fail 'the installed host.yml fell back to next'
  cs_assert_binding_file "$binding"
  assert_eq local-git "$(cs_file_get "$binding" mode)" 'the binding records local-git'
  assert_eq main "$(cs_file_get "$binding" branch)" 'the binding records the explicit main branch'
  assert_eq "$plan" "$(cs_file_get "$binding" plan_id)" 'the binding records the approved plan'
}

t_61_8() {
  ct_sync_fixture
  g61_c05_active_tools_fixture
  local base config_before wish_before tools_before status_before
  base=$(readlink "$CT_ROOT/config/current")
  config_before=$(tree_digest "$CT_ROOT/config")
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  tools_before=$(tree_digest "$CT_ROOT/tools")
  status_before=$(<"$CT_PUBLISHED/underground.json")
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/example.pub]\n' \
    "$(ca_test_name "$(id -un)")" "$CT_ROOT" >"$CT_CONFIG" || fail 'cannot write the account-only config'
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "an account-only config with an active delivery is refused: $CT_OUT"
  assert_contains '"id":"source-missing"' "$CT_OUT" 'the missing source names source-missing'
  assert_contains 'missing source' "$CT_OUT" 'the missing source is named'
  assert_contains 'restore source in host.yml or withdraw' "$CT_OUT" 'the missing source gives the next step'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the missing source keeps the active delivery'
  assert_eq "$config_before" "$(tree_digest "$CT_ROOT/config")" 'the missing source keeps the config store'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the missing source keeps the wish'
  assert_eq "$tools_before" "$(tree_digest "$CT_ROOT/tools")" 'the missing source keeps the tool store'
  assert_eq "$status_before" "$(<"$CT_PUBLISHED/underground.json")" 'the missing source keeps the status'
  rm "$CT_CONFIG" || fail 'cannot remove the host config'
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "a missing host config with an active delivery is refused: $CT_OUT"
  assert_contains '"id":"host-settings"' "$CT_OUT" 'the missing host config names host-settings'
  assert_contains 'host settings missing' "$CT_OUT" 'the missing host config is named'
  assert_contains 'restore host.yml or withdraw' "$CT_OUT" 'the missing host config gives the next step'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the missing host config keeps the active delivery'
  assert_eq "$config_before" "$(tree_digest "$CT_ROOT/config")" 'the missing host config keeps the config store'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the missing host config keeps the wish'
  assert_eq "$tools_before" "$(tree_digest "$CT_ROOT/tools")" 'the missing host config keeps the tool store'
  assert_eq "$status_before" "$(<"$CT_PUBLISHED/underground.json")" 'the missing host config keeps the status'
}

t_61_9() {
  ct_sync_fixture
  g61_c05_active_tools_fixture
  local base config_before wish_before tools_before status_before
  base=$(readlink "$CT_ROOT/config/current")
  config_before=$(tree_digest "$CT_ROOT/config")
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  tools_before=$(tree_digest "$CT_ROOT/tools")
  status_before=$(<"$CT_PUBLISHED/underground.json")
  printf 'unknown_field: 1\n' >>"$CT_CONFIG" || fail 'cannot append the unknown host field'
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "an unknown host field with an active delivery is refused: $CT_OUT"
  assert_contains '"id":"settings"' "$CT_OUT" 'the unknown host field names settings'
  assert_contains 'unknown field host.unknown_field' "$CT_OUT" 'the unknown host field is named'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the unknown host field keeps the active delivery'
  assert_eq "$config_before" "$(tree_digest "$CT_ROOT/config")" 'the unknown host field keeps the config store'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the unknown host field keeps the wish'
  assert_eq "$tools_before" "$(tree_digest "$CT_ROOT/tools")" 'the unknown host field keeps the tool store'
  assert_eq "$status_before" "$(<"$CT_PUBLISHED/underground.json")" 'the unknown host field keeps the status'
}

t_61_10() {
  ct_sync_fixture
  local sha
  sha=$(ct_sha)
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.tar.gz
    sha256: $sha
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.tar.gz
    sha256: $sha
YAML
  cat >"$CT_REPO/places.yml" <<'YAML'
places:
  - from: keep.txt
    to: .config/keep.txt
  - from: item.txt
    to: .config/item.txt
YAML
  cat >"$CT_REPO/services.yml" <<'YAML'
format: 1
services:
  - name: report
    run: ["store:keep.txt"]
    as: agent
    when: always
    route: /report
    upstream: 127.0.0.1:8123
YAML
  printf 'keep\n' >"$CT_REPO/keep.txt" || fail 'cannot write keep item'
  printf 'item\n' >"$CT_REPO/item.txt" || fail 'cannot write item'
  ct_publish combined-base
  ct_sync_run
  assert_eq 0 "$CT_RC" "combined base sync: $CT_OUT"
  local base alpha_before beta_before state_before applied_before wish_before
  base=$(readlink "$CT_ROOT/config/current")
  mkdir -p "$CT_ROOT/tools/alpha/1.0/bin" "$CT_ROOT/tools/beta/1.0/bin" || fail 'cannot make the tool pairs'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/alpha" "$CT_ROOT/tools/alpha/1.0" \
    "$CT_ROOT/tools/alpha/1.0/bin" "$CT_ROOT/tools/beta" "$CT_ROOT/tools/beta/1.0" \
    "$CT_ROOT/tools/beta/1.0/bin" || fail 'cannot set the tool pair modes'
  printf 'alpha 1.0\n' >"$CT_ROOT/tools/alpha/1.0/bin/alpha" || fail 'cannot write alpha'
  printf 'beta 1.0\n' >"$CT_ROOT/tools/beta/1.0/bin/beta" || fail 'cannot write beta'
  chmod 555 "$CT_ROOT/tools/alpha/1.0/bin/alpha" "$CT_ROOT/tools/beta/1.0/bin/beta"
  ln -s 1.0 "$CT_ROOT/tools/alpha/current" || fail 'cannot link alpha'
  ln -s 1.0 "$CT_ROOT/tools/beta/current" || fail 'cannot link beta'
  printf '{"format":1,"enabled":["report"]}\n' >"$CT_ROOT/owner/services.state.json" ||
    fail 'cannot write the service state'
  chmod 600 "$CT_ROOT/owner/services.state.json"
  printf '{"format":1,"commit":"%s","jobs":{},"routes":[{"name":"report","path":"/report","upstream":"http://127.0.0.1:8123","port":8443}]}\n' \
    "$base" >"$CT_ROOT/owner/services.applied.json" || fail 'cannot write the applied service route'
  chmod 600 "$CT_ROOT/owner/services.applied.json"
  alpha_before=$(tree_digest "$CT_ROOT/tools/alpha")
  beta_before=$(tree_digest "$CT_ROOT/tools/beta")
  state_before=$(<"$CT_ROOT/owner/services.state.json")
  applied_before=$(<"$CT_ROOT/owner/services.applied.json")
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.tar.gz
    sha256: $sha
    state: absent
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.tar.gz
    sha256: $sha
    state: active
YAML
  cat >"$CT_REPO/places.yml" <<'YAML'
places:
  - from: keep.txt
    to: .config/keep.txt
YAML
  rm -f "$CT_REPO/item.txt" || fail 'cannot remove item'
  ct_publish combined-withdraw
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "combined withdrawal preview: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
w = d["withdrawal"].is_a?(Hash) ? d["withdrawal"] : {}
abort "wrong withdrawal: #{w.inspect}" unless w["removals"].is_a?(Array) &&
  w["removals"].sort == ["place:.config/item.txt", "tool:alpha"]
abort "wrong dependents: #{w.inspect}" unless w["dependents"].is_a?(Array) && w["dependents"].empty?
' "$CT_OUT" || fail 'the combined preview names only the item place and alpha tool removals'
  printf '%s\n' "$CT_OUT" >"$UG_TMPDIR/g61-c05-preview.json" || fail 'cannot save the combined preview'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the preview keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the preview keeps the wish'
  assert_eq "$alpha_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the preview keeps alpha'
  assert_eq "$beta_before" "$(tree_digest "$CT_ROOT/tools/beta")" 'the preview keeps beta'
  assert_eq "$state_before" "$(<"$CT_ROOT/owner/services.state.json")" 'the preview keeps the service state'
  assert_eq "$applied_before" "$(<"$CT_ROOT/owner/services.applied.json")" 'the preview keeps the applied route'
  ct_sync_run --json
  assert_eq 2 "$CT_RC" "the unapproved combined withdrawal is refused: $CT_OUT"
  assert_contains '"id":"confirmation"' "$CT_OUT" 'the unapproved tool removal names confirmation'
  assert_contains 'confirm the removal' "$CT_OUT" 'the unapproved withdrawal asks to confirm the removal'
  assert_contains 'confirm the removal with the previewed plan id' "$CT_OUT" 'the unapproved withdrawal gives the approval action'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the unapproved withdrawal keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the unapproved withdrawal keeps the wish'
  assert_eq "$alpha_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the unapproved withdrawal keeps alpha'
  assert_eq "$beta_before" "$(tree_digest "$CT_ROOT/tools/beta")" 'the unapproved withdrawal keeps beta'
  assert_eq "$state_before" "$(<"$CT_ROOT/owner/services.state.json")" 'the unapproved withdrawal keeps the service state'
  assert_eq "$applied_before" "$(<"$CT_ROOT/owner/services.applied.json")" 'the unapproved withdrawal keeps the applied route'
  /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rplaces -rjson -e '
data, preview = ARGV
doc = JSON.parse(File.read(preview))
UG::Places.write_approval(data, doc.fetch("withdrawal"))
' "$CT_ROOT/owner" "$UG_TMPDIR/g61-c05-preview.json" || fail 'cannot approve the combined withdrawal'
  ct_sync_run --json
  assert_eq 0 "$CT_RC" "the approved combined withdrawal delivers: $CT_OUT"
  local new
  new=$(git -C "$CT_DIR/server.git" rev-parse next)
  assert_eq "$new" "$(readlink "$CT_ROOT/config/current")" 'the approved withdrawal moves to the new commit'
  assert_eq keep "$(<"$CT_ROOT/config/current/keep.txt")" 'the kept placement is delivered'
  [[ ! -e $CT_ROOT/config/current/item.txt && ! -L $CT_ROOT/config/current/item.txt ]] ||
    fail 'the withdrawn placement is still in the active store'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
a = Array(d["tools"]).find { |t| t["name"] == "alpha" }
b = Array(d["tools"]).find { |t| t["name"] == "beta" }
abort d.inspect unless d["commit"] == ARGV[1] && a && a["state"] == "absent" &&
  b && b["state"] == "active" && b["version"] == "1.0"
' "$CT_ROOT/wish/tools.json" "$new" || fail 'the wish withdraws alpha and keeps beta active'
  assert_eq "$alpha_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the sync withdrawal leaves alpha files for the root service'
  assert_eq "$beta_before" "$(tree_digest "$CT_ROOT/tools/beta")" 'the sync withdrawal leaves beta intact'
  assert_eq "$state_before" "$(<"$CT_ROOT/owner/services.state.json")" 'the service state is unchanged'
  assert_eq "$applied_before" "$(<"$CT_ROOT/owner/services.applied.json")" 'the unrelated applied route is unchanged'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
s = Array(d["services"]).find { |x| x["name"] == "report" }
abort d.inspect unless s && s["route"] == "/report" && s["upstream"] == "http://127.0.0.1:8123"
' "$CT_ROOT/owner/services/$new.json" || fail 'the new services manifest keeps the unrelated report route'
  [[ ! -e $CT_ROOT/owner/withdrawal-approval.json ]] || fail 'the combined approval is consumed'
}

# shellcheck shell=bash

g61_c06bash_absent() {
  local path
  for path in "$@"; do
    [[ ! -e $path && ! -L $path ]] || fail "unexpected installer output: $path"
  done
}

g61_c06bash_clean() {
  g61_c06bash_absent "$IN47_STORE"/.stage.* "$IN47_STORE/demo"/.new-* \
    "$IN47_STORE/demo"/.current.* "$IN47_STORE/demo"/.manifest.* "$IN47_STORE/demo"/.test.*
}

g61_c06bash_first_refused() {
  g61_c06bash_absent "$IN47_STORE/demo/current" "$IN47_STORE/demo/1.0.0" \
    "$IN47_STORE/demo/.manifest-1.0.0" "$IN47_STORE/demo/.test-1.0.0"
  g61_c06bash_clean
}

g61_c06bash_good() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")"
  assert_eq 0 "$IN47_RC" "cannot install last good version ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'initial version is active'
}

t_61_20() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  in47_do_install 1.0.0 "$(printf '%064d' 0)"
  assert_eq 77 "$IN47_RC" 'a bad digest stops the first installation'
  assert_contains '"error":"sha256-mismatch"' "$IN47_ERR" 'the verified download failed its digest check'
  g61_c06bash_first_refused
}

t_61_21() {
  g61_c06bash_good
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_reset_payload
  in47_tool_script "$IN47_PAY/src/other" 2.0.0 ok
  (cd "$IN47_PAY/src" && /usr/bin/tar -cf "$IN47_PAY/file" other) || fail 'cannot archive other'
  in47_do_install 2.0.0 "$(in47_sha "$IN47_PAY/file")" '' tar demo
  assert_eq 1 "$IN47_RC" 'missing declared program fails the update'
  assert_contains 'the archive has no program demo' "$IN47_ERR" 'the missing program is named'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active'
  assert_eq "$sha" "$(in47_sha "$IN47_STORE/demo/current/demo")" 'the active program is unchanged'
  g61_c06bash_absent "$IN47_STORE/demo/2.0.0"
  in47_cleanup_fixture
}

t_61_22() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  # Publish the real child to the fixture process list only once it is running.
  cat >"$IN47_PAY/file" <<EOF
#!/bin/bash
/usr/bin/ruby -e 'File.write(ARGV[0], Process.pid.to_s); sleep 12' '$IN47_FS/child.pid' </dev/null >/dev/null 2>&1 &
child=\$!
for ((i=0; i<100; i++)); do
  if [[ -s '$IN47_FS/child.pid' ]]; then
    printf '900 %s 1 /fixture/child\n' "\$child" >>'$IN47_FS/processes'
    exit 42
  fi
  sleep 0.02
done
exit 43
EOF
  # Forward only the installer signal for the child of this specific fixture.
  cat >"$IN47_STUBS/sudo" <<EOF
#!/bin/bash
if [[ \$5 != /bin/kill ]]; then shift 4; exec "\$@"; fi
pid=\$(<'$IN47_FS/child.pid')
[[ \$* == "-n -u _ugstage -- /bin/kill -KILL \$pid" && \$pid =~ ^[1-9][0-9]*$ ]] || exit 1
[[ \$(/bin/ps -ww -p "\$pid" -o command=) == *'$IN47_FS/child.pid'* ]] || exit 1
/bin/kill -KILL "\$pid" || exit 1
printf '%s\n' "\$pid" >'$IN47_FS/killed'
for ((i=0; i<50; i++)); do
  if ! kill -0 "\$pid" 2>/dev/null; then
    printf '0 1 0 /sbin/launchd\n' >'$IN47_FS/processes'
    exit 0
  fi
  sleep 0.02
done
exit 1
EOF
  in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")" '' bin demo _ugstage
  assert_eq 1 "$IN47_RC" "the child is gone before reporting start failure ($IN47_ERR)"
  assert_contains 'ended with exit 42' "$IN47_ERR" 'the parent failed after spawning the child'
  [[ -s $IN47_FS/child.pid && -s $IN47_FS/killed ]] || fail 'the installer did not signal the real staging child'
  assert_eq "$(<"$IN47_FS/child.pid")" "$(<"$IN47_FS/killed")" 'the lingering child received KILL'
  if kill -0 "$(<"$IN47_FS/child.pid")" 2>/dev/null; then fail 'the staging child survived'; fi
  g61_c06bash_first_refused
}

g61_c06bash_rule() {
  in47_install --name demo --version 1.0.0 --kind bin --program demo --url https://example.invalid/demo \
    --sha256 "$g61_c06bash_sha" --store "$IN47_STORE" --stage-user none --test-seconds "$1" --test "$2"
}

g61_c06bash_stored() {
  in47_installer_fixture
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
printf '%s\n' "\$1" >>'$IN47_FS/starts'
case \$1 in
  --reject) exit 42 ;;
  --slow) sleep 2 ;;
esac
printf 'demo 1.0.0\n'
EOF
  g61_c06bash_sha=$(in47_sha "$IN47_PAY/file")
  g61_c06bash_rule 5 "$1"
  assert_eq 0 "$IN47_RC" "cannot install the initial start rule ($IN47_ERR)"
  assert_eq "$1" "$(<"$IN47_FS/starts")" 'only the initial start ran'
  assert_eq 1 "$(awk 'END {print NR}' "$IN47_FS/curl.log")" 'initial release downloaded once'
  printf 'unreachable\n' >"$IN47_FS/curl.mode"
}

g61_c06bash_rechecked() {
  assert_eq "$1" "$(<"$IN47_FS/starts")" 'stored program ran exactly once with the new rule'
  assert_eq 1 "$(awk 'END {print NR}' "$IN47_FS/curl.log")" 'the request did not download again'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the stored version remains active'
  assert_eq "$g61_c06bash_sha" "$(in47_sha "$IN47_STORE/demo/current/demo")" 'the active bytes did not change'
  assert_eq "$2" "$(<"$IN47_STORE/demo/.test-1.0.0")" 'only a passing rule can replace the stored rule'
  in47_cleanup_fixture
}

t_61_23() {
  local g61_c06bash_sha
  g61_c06bash_stored --version
  g61_c06bash_rule 5 --reject
  assert_eq 1 "$IN47_RC" 'the changed start argument fails'
  assert_contains 'ended with exit 42' "$IN47_ERR" 'the stored program rejected the argument'
  g61_c06bash_rechecked $'--version\n--reject' $'seconds 5\narg --version'
}

t_61_24() {
  local g61_c06bash_sha
  g61_c06bash_stored --slow
  g61_c06bash_rule 1 --slow
  assert_eq 124 "$IN47_RC" 'only changing the deadline rechecks the stored version'
  assert_contains 'took more than 1 seconds' "$IN47_ERR" 'the second run used the reduced deadline'
  g61_c06bash_rechecked $'--slow\n--slow' $'seconds 5\narg --slow'
}

t_61_25() {
  local g61_c06bash_sha
  g61_c06bash_stored --version
  g61_c06bash_rule 5 --check
  assert_eq 0 "$IN47_RC" "the new rule passed ($IN47_ERR)"
  assert_eq demo@1.0.0 "$IN47_OUT" 'the result names the checked version'
  g61_c06bash_rechecked $'--version\n--check' $'seconds 5\narg --check'
}

t_61_26() {
  g61_c06bash_good
  local old new manifest
  old=$(in47_sha "$IN47_PAY/file")
  manifest=$(in47_sha "$IN47_STORE/demo/.manifest-1.0.0")
  printf '# second build\n' >>"$IN47_PAY/file"
  new=$(in47_sha "$IN47_PAY/file")
  [[ $new != "$old" ]] || fail 'the second build needs a different digest'
  in47_do_install 1.0.0 "$new"
  assert_eq 77 "$IN47_RC" 'a new digest cannot replace the same version'
  assert_contains '"error":"store-mismatch","action":"reinstall the exact release"' "$IN47_ERR" 'the installer recommends the original release'
  assert_contains 'the stored demo@1.0.0 is not what was installed or not what is asked for' "$IN47_ERR" 'the refusal names the stored version'
  assert_eq 1 "$(awk 'END {print NR}' "$IN47_FS/curl.log")" 'the second build was not downloaded'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the original version is still active'
  assert_eq "$old" "$(in47_sha "$IN47_STORE/demo/current/demo")" 'original bytes are intact'
  assert_eq "$manifest" "$(in47_sha "$IN47_STORE/demo/.manifest-1.0.0")" 'original manifest is intact'
  in47_cleanup_fixture
}

t_61_27() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 fail
  in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")"
  assert_eq 1 "$IN47_RC" 'the first start failed'
  assert_contains 'ended with exit 3' "$IN47_ERR" 'the installer reports the program exit'
  g61_c06bash_first_refused
}

t_61_28() {
  in47_installer_fixture
  in47_daemon_fixture
  local base=https://example.invalid/demo url data
  url="$base?token=MARKER_ONE&key=MARKER_TWO"
  printf 'unreachable\n' >"$IN47_FS/curl.mode"
  # Use the production wrapper and keep its diagnostics before the service consumes them.
  cat >"$IN47_BIN/ug-install-tool" <<EOF
#!/bin/bash
'$IN47_CORE/bin/ug-install-tool' --tools '$IN47_STUBS:/usr/bin:/bin:/usr/sbin:/sbin' "\$@" 2>'$IN47_FS/diagnostics'
rc=\$?
/bin/cat '$IN47_FS/diagnostics' >&2
exit "\$rc"
EOF
  data=$(in47_tool demo 1.0.0 | /usr/bin/jq -c --arg url "$url" '[. + {url:$url}]') || fail 'cannot prepare signed URL'
  in47_write_wish 1111111111111111111111111111111111111111 "$data"
  in47_tools_run
  assert_eq 0 "$in47_rc" "service could not publish the failure ($in47_err)"
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'the result reports unreachable'
  assert_eq download-unreachable "$(in47_result '.tools[0].error')" 'the service kept the download failure'
  assert_eq 69 "$(/usr/bin/jq -r .exit "$IN47_TOOLS/install.log")" 'the install log records exit 69'
  assert_contains "$url" "$(<"$IN47_FS/curl.log")" 'both markers reached curl'
  assert_contains "$base" "$(<"$IN47_FS/diagnostics")" 'diagnostics retain the URL without its query'
  assert_contains "$base" "$(in47_result '.tools[0].text')" 'the safe URL reached the published result'
  data="$(<"$IN47_FS/diagnostics")$(<"$IN47_TOOLS/result.json")$(<"$IN47_TOOLS/install.log")$in47_out$in47_err"
  [[ $data != *MARKER_ONE* && $data != *MARKER_TWO* ]] || fail 'a download query marker escaped into diagnostics, result or log'
}

t_61_29() {
  g61_c06bash_good
  IN47_ROOT_ID=1
  # The fixture sudo records signals without sending them. This row survives every attempt.
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
printf '900 96231 1 /fixture/lingering\n' >>'$IN47_FS/processes'
printf 'demo 2.0.0\n'
EOF
  in47_do_install 2.0.0 "$(in47_sha "$IN47_PAY/file")" '' bin demo _ugstage
  assert_eq 77 "$IN47_RC" 'a process left after the start prevents promotion'
  assert_contains '"stage":"cleanup","error":"stage-processes"' "$IN47_ERR" 'the failure identifies the live process'
  assert_contains '-n -u _ugstage -- /bin/kill -KILL 96231' "$(<"$IN47_FS/sudo.log")" 'the installer tried to end the process as the staging user'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous version stays active'
  g61_c06bash_absent "$IN47_STORE/demo/2.0.0" "$IN47_STORE/demo/.manifest-2.0.0" "$IN47_STORE/demo"/.new-*
  set -- "$IN47_STORE"/.stage.*
  [[ $# == 1 && -f $1/copy/demo && -f $1/verified ]] || fail 'the installer swept a stage with a live process'
  cmp -s "$IN47_PAY/file" "$1/copy/demo" || fail 'the tested copy did not survive the refusal'
  in47_cleanup_fixture
}

t_61_30() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_bin_payload 1.0.0 ok
  # Make the promoted program group-writable after lockdown but before its tree is read.
  cat >"$IN47_STUBS/find" <<EOF
#!/bin/bash
if [[ \$PWD == '$IN47_STORE/demo/.new-1.0.0-'* && \$1 == . && ! -e '$IN47_FS/injected' ]]; then
  chmod g+w ./demo || exit 1
  /usr/bin/stat -f '%Lp' ./demo >'$IN47_FS/injected' || exit 1
fi
exec /usr/bin/find "\$@"
EOF
  chmod 755 "$IN47_STUBS/find" || fail 'cannot prepare the promotion fault'
  in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")" '' bin demo _ugstage
  [[ -s $IN47_FS/injected ]] || fail 'the promotion fault did not run'
  assert_eq 575 "$(<"$IN47_FS/injected")" 'the promoted executable was writable by the group'
  assert_eq 77 "$IN47_RC" 'the installer must not promote a writable program'
  assert_contains '"stage":"activate","error":"staged-changed"' "$IN47_ERR" 'the activation check detected the mode change'
  g61_c06bash_first_refused
}

t_61_31() {
  in47_installer_fixture
  in47_reset_payload
  local cwd=$PWD
  mkdir -p "$IN47_FS/work/bin" "$IN47_PAY/src/bin" || fail 'cannot build shadow folders'
  cat >"$IN47_PAY/src/bin/demo" <<EOF
#!/bin/sh
printf '%s\n' "\$0" >'$IN47_FS/actual'
printf 'demo 1.0.0\n'
EOF
  cat >"$IN47_STUBS/demo" <<EOF
#!/bin/sh
printf '%s\n' "\$0" >>'$IN47_FS/shadow'
printf 'demo 1.0.0\n'
EOF
  chmod 755 "$IN47_PAY/src/bin/demo" "$IN47_STUBS/demo"
  cp "$IN47_STUBS/demo" "$IN47_FS/work/bin/demo" && cp "$IN47_STUBS/demo" "$IN47_FS/work/demo" || fail 'cannot plant working directory shadows'
  (cd "$IN47_PAY/src" && /usr/bin/tar -cf "$IN47_PAY/file" bin) || fail 'cannot archive declared program'
  cd "$IN47_FS/work" || fail 'cannot enter shadow directory'
  in47_do_install 1.0.0 "$(in47_sha "$IN47_PAY/file")" '' tar bin/demo
  cd "$cwd" || fail 'cannot return to test folder'
  assert_eq 0 "$IN47_RC" "declared archive program starts ($IN47_ERR)"
  g61_c06bash_absent "$IN47_FS/shadow"
  [[ -s $IN47_FS/actual && $(<"$IN47_FS/actual") == "$IN47_STORE"/.stage.*/copy/bin/demo ]] || fail 'the declared staging path did not run'
  cmp -s "$IN47_PAY/src/bin/demo" "$IN47_STORE/demo/current/bin/demo" || fail 'the approved executable was not installed'
  in47_cleanup_fixture
}

t_61_32() {
  g61_c06bash_good
  local result sha
  sha=$(in47_sha "$IN47_PAY/file")
  mkdir "$IN47_CORE/config" "$IN47_CORE/owner" "$IN47_FS/home" || fail 'cannot make guard walls'
  chmod 755 "$IN47_CORE/config"
  chmod 700 "$IN47_CORE/owner" "$IN47_FS/home"
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0")" 'the installed release is read-only'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0/demo")" 'the executable is read-only'
  chmod 775 "$IN47_STORE/demo" || fail 'cannot open the tool parent to the group'
  result=$(/usr/bin/ruby - "$IN47_CORE" "$IN47_FS/home" <<'RUBY'
root, home = ARGV
require File.join(root, 'lib', 'guard')
guard = UG::Guard.new({ 'account' => { 'name' => 'agent', 'owner' => 'owner', 'folder' => root } },
                      users: { 'owner' => { uid: Process.uid, home: home }, 'agent' => nil, 'live' => nil })
path = File.join(root, 'tools/demo/current/demo')
[:layout, :start].each do |op|
  begin
    if op == :layout
      guard.check_path!(path, id: 'guard-tool')
    else
      guard.check_start!(paths: [path])
      system(path, '--version')
    end
    puts "#{op} accepted"
  rescue UG::Error => e
    puts "#{op} #{e.code} #{e.id} #{e.message}"
  end
end
RUBY
) || fail 'cannot validate the installed release through the guard'
  local reason="77 guard-tool $IN47_STORE/demo is writable by group or others"
  assert_eq "layout $reason"$'\n'"start $reason" "$result" 'both layout and start checks refuse the writable parent'
  IN47_ROOT_ID=1
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage
  assert_eq 77 "$IN47_RC" 'the installer refuses reuse under the same writable parent'
  assert_contains "$IN47_STORE/demo must be writable by $IN47_ME only" "$IN47_ERR" 'the installer identifies the unsafe parent'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'refusal leaves the old link intact'
  in47_cleanup_fixture
}

# shellcheck shell=bash
g61_c06proof_stage() {
  local test=$1 file=$2 expected=$3 trigger=$4 driver out rc=0 home
  driver=$UG_REPO_ROOT/tests/proof-drivers/$file
  [[ -x $driver ]] || fail "$file is not executable"
  /bin/bash -n "$driver" || fail "$file is not valid bash"
  ug_mktemp_dir
  home=$UG_TMPDIR/home
  mkdir -m 700 "$home" || fail 'cannot make driver home'
  out=$(env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$UG_TMPDIR" \
    "$driver" 2>&1) || rc=$?
  assert_eq 77 "$rc" "$file precondition skip"
  assert_contains "skip ${expected%% *} ${expected#* }:" "$out" "$file reports an explicit precondition skip"
  assert_contains 'external proof trigger:' "$out" "$file names the external proof trigger"
  assert_contains "$trigger" "$out" "$file names the exact external proof trigger"
  if [[ $(uname -s) == Darwin && $EUID == 0 && -n ${C06_STAGE_SCRATCH_ROOT:-} ]] && id -u _ugstage >/dev/null 2>&1; then
    out=$("$driver" --scratch-root "$C06_STAGE_SCRATCH_ROOT") || fail "$file failed"
    assert_eq "PASS $expected" "$out" 'scratch staging proof'
  else
    printf 'skip t_%s: external proof %s: %s\n' "${test#t_}" "$expected" "$trigger" >&2
  fi
}

t_61_40() {
  g61_c06proof_stage t_61_40 c06-stage-identity.sh \
    'C06.02 start_test_is_isolated_staging_identity' \
    'sudo tests/proof-drivers/c06-stage-identity.sh --scratch-root /private/tmp/c06-identity-new'
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_bin_payload 1.0.0 ok
  local sha route
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "install with the staging account ($IN47_ERR)"
  route="-n -u _ugstage -- $IN47_STUBS/sandbox-exec -p (version 1)(allow default)(deny network*) env -i PATH=/usr/bin:/bin "
  grep -F -- "$route" "$IN47_FS/sudo.log" | grep -Eq '/copy/demo --version$' || fail 'sudo did not run the actual start command as _ugstage with a clean environment and network denial'
  in47_cleanup_fixture
}

t_61_41() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  [[ -x /usr/bin/sandbox-exec ]] || fail 'requires the real macOS network sandbox'
  local listener port i sha rc=0
  # Only a TLS ClientHello, then the end-of-test sentinel, may reach the server.
  /usr/bin/ruby -rsocket -rtimeout - "$IN47_FS/port" "$IN47_FS/connections" <<'RUBY' &
Timeout.timeout(35) do
  server = TCPServer.new('127.0.0.1', 0)
  File.write(ARGV[0], server.addr[1].to_s)
  File.open(ARGV[1], 'w') do |log|
    loop do
      peer = server.accept
      prefix = peer.read(6)
      peer.close
      break if prefix == 'finish'
      log.puts(prefix && prefix.start_with?("\x16\x03") && prefix.getbyte(5) == 1 ? 'ClientHello' : 'unexpected')
    end
  end
end
RUBY
  listener=$!
  for ((i=0; i<100; i++)); do
    [[ -s $IN47_FS/port ]] && break
    sleep 0.05
  done
  if [[ ! -s $IN47_FS/port ]]; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
    fail 'HTTPS observer failed to bind'
  fi
  port=$(<"$IN47_FS/port")
  in47_reset_payload
  cat >"$IN47_PAY/file" <<EOF
#!/usr/bin/ruby
require 'net/http'
require 'openssl'
abort unless ARGV == ['--version']
url = URI('https://127.0.0.1:$port/start')
http = Net::HTTP.new(url.host, url.port, nil)
http.use_ssl = true
http.open_timeout = http.read_timeout = 3
http.max_retries = 0 if http.respond_to?(:max_retries=)
begin
  http.get(url.request_uri)
rescue Errno::EPERM, Errno::EACCES => e
  File.write('$IN47_FS/denial', e.class.name)
  exit 7
rescue OpenSSL::SSL::SSLError, EOFError, Errno::ECONNRESET
  exit 8
end
puts 'demo 1.0.0'
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make HTTPS client executable'
  "$IN47_PAY/file" --version || rc=$?
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  if ! /usr/bin/ruby -rsocket -e 'TCPSocket.open("127.0.0.1", ARGV[0].to_i) { |s| s.write("finish") }' "$port"; then
    kill "$listener" 2>/dev/null || true
    wait "$listener" 2>/dev/null || true
    fail 'HTTPS observer stopped before the staged request'
  fi
  wait "$listener" || fail 'HTTPS observer failed'
  assert_eq 8 "$rc" 'unsandboxed control reached TLS negotiation'
  assert_eq ClientHello "$(<"$IN47_FS/connections")" 'only the control reached the listener'
  assert_eq 1 "$IN47_RC" "network-dependent start must fail ($IN47_ERR)"
  assert_contains 'ended with exit 7' "$IN47_ERR" 'network permission failure reached the installer'
  [[ -f $IN47_FS/denial ]] && grep -Eq '^Errno::(EPERM|EACCES)$' "$IN47_FS/denial" || fail 'HTTPS client did not observe a permission denial'
  [[ ! -L $IN47_STORE/demo/current ]] || fail 'failed HTTPS start was activated'

  # A writable sandbox executable must fail its trust check before the start.
  rm -f "$IN47_FS/denial"
  chmod 775 "$IN47_STUBS/sandbox-exec" || fail 'cannot make the sandbox untrusted'
  : >"$IN47_FS/net.log"
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" "unsafe sandbox refused ($IN47_ERR)"
  assert_contains '"error":"network-control","action":"fix the system network sandbox"' "$IN47_ERR" 'sandbox refusal gives a network-specific correction'
  [[ ! -s $IN47_FS/net.log && ! -e $IN47_FS/denial && ! -L $IN47_STORE/demo/current ]] || fail 'installer ran or activated code with an unsafe sandbox'

  # A trusted sandbox whose probe fails must refuse before any untrusted code.
  rm -f "$IN47_FS/denial"
  cat >"$IN47_STUBS/sandbox-exec" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$IN47_FS/net.log'
exit 2
EOF
  chmod 755 "$IN47_STUBS/sandbox-exec" || fail 'cannot restore a trusted sandbox stub'
  : >"$IN47_FS/net.log"
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  assert_eq 1 "$IN47_RC" "failed network probe refuses before untrusted code ($IN47_ERR)"
  assert_contains 'network isolation is unavailable; no untrusted code was run' "$IN47_ERR" 'network probe failure reports the documented refusal'
  assert_contains '"stage":"check","error":"network-control","action":"fix the system network sandbox"' "$IN47_ERR" \
    'network probe failure gives a network-specific correction'
  [[ ! -e $IN47_FS/denial && ! -L $IN47_STORE/demo/current ]] ||
    fail 'failed network probe ran or activated untrusted code'
  [[ -s $IN47_FS/net.log ]] || fail 'network probe did not run'
  in47_cleanup_fixture
}

t_61_42() {
  g61_c06proof_stage t_61_42 c06-stage-read-denied.sh \
    'C06.14 owner_content_unreadable_in_stage' \
    'sudo tests/proof-drivers/c06-stage-read-denied.sh --scratch-root /private/tmp/c06-read-new'
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_reset_payload
  local sha owner=$IN47_FS/owner
  mkdir -p "$owner/.local/state/ug-data/demo/sessions" || fail 'cannot create scratch home'
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
[ "\$1" = --version ] || exit 9
printf '%s %s %s %s\n' "\${HOME-unset}" "\${C06_OWNER-unset}" "\${C06_SESSION-unset}" "\$PATH" >'$IN47_FS/start-env'
/usr/bin/id -u >'$IN47_FS/start-uid'
printf 'demo 1.0.0\n'
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make home observer executable'
  sha=$(in47_sha "$IN47_PAY/file")
  HOME=$owner C06_OWNER=$owner/marker C06_SESSION=$owner/.local/state/ug-data/demo/sessions/history \
    in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "start with owner variables present ($IN47_ERR)"
  assert_eq 'unset unset unset /usr/bin:/bin' "$(<"$IN47_FS/start-env")" 'start must not inherit owner paths'
  if (( EUID != 0 )); then
    [[ -s $IN47_FS/start-uid && $(<"$IN47_FS/start-uid") != 0 ]] || fail 'start ran as root'
  fi
  in47_cleanup_fixture
}

t_61_43() {
  local driver=$UG_REPO_ROOT/tests/proof-drivers/c06-self-update-denied.sh out rc=0 home sha tool release manifest
  local trigger='sudo tests/proof-drivers/c06-self-update-denied.sh --prepare --scratch-root /private/tmp/c06-update-new --agent c06test'
  [[ -x $driver ]] || fail 'self-update proof is not executable'
  /bin/bash -n "$driver" || fail 'self-update proof is not valid bash'
  ug_mktemp_dir
  home=$UG_TMPDIR/home
  mkdir -m 700 "$home" || fail 'cannot make driver home'
  out=$(env -i HOME="$home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$UG_TMPDIR" \
    "$driver" 2>&1) || rc=$?
  assert_eq 77 "$rc" 'self-update driver precondition skip'
  assert_contains 'skip C06.83 self_update_cannot_change_release:' "$out" 'self-update driver reports an explicit precondition skip'
  assert_contains 'external proof trigger:' "$out" 'self-update driver names the external proof trigger'
  assert_contains "$trigger" "$out" 'self-update driver names the exact external proof trigger'
  if [[ $(uname -s) == Darwin && $EUID == 0 && -n ${C06_UPDATE_SCRATCH_ROOT:-} && -n ${C06_UPDATE_AGENT:-} ]]; then
    out=$("$driver" --prepare --scratch-root "$C06_UPDATE_SCRATCH_ROOT" --agent "$C06_UPDATE_AGENT") || fail 'managed agent update proof failed'
    assert_eq 'PASS C06.83 self_update_cannot_change_release' "$out" 'managed updater proof'
  else
    printf 'skip t_61_43: external proof C06.83 self_update_cannot_change_release: %s\n' "$trigger" >&2
  fi
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_bin_payload 1.0.0 ok
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "install pinned release ($IN47_ERR)"
  tool=$IN47_STORE/demo
  release=$tool/1.0.0
  manifest=$(<"$tool/.manifest-1.0.0")
  assert_eq 555 "$(ug_mode "$release")" 'locked release directory'
  assert_eq 555 "$(ug_mode "$release/demo")" 'locked executable'
  assert_eq 444 "$(ug_mode "$tool/.manifest-1.0.0")" 'locked release manifest'
  assert_contains "$sha  ./demo" "$manifest" 'manifest pins the actual program bytes'
  if (( EUID != 0 )); then
    if (printf 'update' >"$release/demo") 2>/dev/null; then fail 'updater overwrote the executable'; fi
    if (printf 'replacement' >"$release/next") 2>/dev/null; then fail 'updater added a replacement'; fi
  fi
  in47_do_install 1.0.0 "$sha" '' bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "verify pinned release ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$tool/current")" 'current still names the pinned release'
  assert_eq "$sha" "$(in47_sha "$tool/current/demo")" 'program bytes stay pinned'
  assert_eq "$manifest" "$(<"$tool/.manifest-1.0.0")" 'manifest stays unchanged'
  in47_cleanup_fixture
}

# shellcheck shell=bash

g61_c06other_tools_run() {
  local root=$1 now=$2
  G61_C06OTHER_TOOLS_RC=0
  G61_C06OTHER_TOOLS_OUT=$("$root/bin/ug-tools" --root "$root" --stage-user none --now "$now" 2>&1) ||
    G61_C06OTHER_TOOLS_RC=$?
}

g61_c06other_write_demo_wish() {
  local path=$1 commit=$2 sha=$3 seconds=$4
  printf '{"format":1,"commit":"%s","tools":[{"name":"demo","version":"1.0.0","kind":"bin","url":"https://example.invalid/demo","sha256":"%s","program":"demo","strip":0,"test":["--version"],"test_seconds":%s,"state":"active"}]}\n' \
    "$commit" "$sha" "$seconds" >"$path" || fail 'cannot write the demo wish'
  chmod 644 "$path" || fail 'cannot set the wish mode'
}

g61_c06other_managed_run() {
  local runner=$1 root=$2
  G61_C06OTHER_RUN_RC=0
  SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1 \
    /usr/bin/ruby -r "$SV_T/etc.rb" "$runner" --json --root "$root" ask \
    >"$SV_T/g61-managed.out" 2>"$SV_T/g61-managed.err" || G61_C06OTHER_RUN_RC=$?
}

g61_c06other_trap_start() {
  local log=$1 portfile=$2 script=$3 offer=${4:-2.5}
  cat >"$script" <<'RUBY'
require 'socket'
port_file, log_file, offer = ARGV
parent = Process.ppid
server = TCPServer.new('127.0.0.1', 0)
tmp = port_file + '.tmp'
File.write(tmp, "#{server.addr[1]}\n")
File.rename(tmp, port_file)
File.open(log_file, 'a') do |log|
  log.sync = true
  loop do
    if IO.select([server], nil, nil, 0.2)
      begin
        sock = server.accept_nonblock
        log.puts 'request'
        sock.write(offer)
        sock.close
      rescue IO::WaitReadable, Errno::EAGAIN, Errno::ECONNABORTED, Errno::EPIPE, Errno::ENOTCONN
        nil
      end
    end
    break if Process.ppid != parent
  end
end
RUBY
  : >"$log" || fail 'cannot clear the trap log'
  rm -f "$portfile" "$portfile.tmp"
  /usr/bin/ruby "$script" "$portfile" "$log" "$offer" </dev/null >/dev/null 2>&1 &
  G61_C06OTHER_TRAP_PID=$!
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -s $portfile ]] && return 0
    kill -0 "$G61_C06OTHER_TRAP_PID" 2>/dev/null || break
    sleep 0.05
  done
  fail 'the synthetic updater trap did not start'
}

g61_c06other_trap_stop() {
  local pid=${G61_C06OTHER_TRAP_PID:-}
  G61_C06OTHER_TRAP_PID=''
  [[ -n $pid ]] || return 0
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

t_61_50() {
  ct_sync_fixture
  local sha
  sha=$(ct_sha)
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: gh
    version: "2.103.3"
    url: https://example.invalid/gh.zip
    sha256: $sha
YAML
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places'
  printf 'baseline settings\n' >"$CT_REPO/item.txt" || fail 'cannot write the baseline item'
  ct_publish baseline
  ct_sync_run
  assert_eq 0 "$CT_RC" "baseline sync: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json base_commit base_wish base_item
  base_commit=$(readlink "$CT_ROOT/config/current")
  base_wish=$(<"$wish")
  base_item=$(<"$CT_ROOT/config/current/item.txt")
  [[ ! -e $CT_ROOT/tools ]] || fail 'the baseline sync created a tool store'
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: gh
    version: "2.103.3"
    url: https://example.invalid/gh.zip
    sha256: $sha
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha
    sha256: $sha
    bogus_option: true
YAML
  printf 'rejected settings\n' >"$CT_REPO/item.txt" || fail 'cannot write the rejected item'
  ct_publish mixed-unknown-field
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "a mixed list with an unknown field is refused: $CT_OUT"
  /usr/bin/ruby -rjson - "$CT_OUT" <<'RUBY' || fail 'the mixed-list refusal does not name the unknown field and its correction'
d = JSON.parse(ARGV[0])
abort d.inspect unless d['format'] == 1 && d['code'] == 78 && d['id'] == 'tools-invalid' &&
  d['text'].include?('unknown field bogus_option') &&
  d['do'] == 'correct tools.yml and push it again'
RUBY
  assert_eq "$base_commit" "$(readlink "$CT_ROOT/config/current")" 'the mixed list keeps current'
  assert_eq "$base_wish" "$(<"$wish")" 'the mixed list keeps the prior wish'
  assert_eq "$base_item" "$(<"$CT_ROOT/config/current/item.txt")" 'the mixed list delivers no content'
  assert_contains '"id":"tools-invalid"' "$(<"$CT_PUBLISHED/underground.json")" 'the mixed list reaches the status'
  [[ ! -e $CT_ROOT/tools ]] || fail 'the mixed list created a tool store'
  [[ ! -e $CT_ROOT/owner/install.log ]] || fail 'the mixed list reached an installer log'
}

t_61_51() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha prog
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the real stored install succeeds ($IN47_ERR)"
  local root=$IN47_CORE
  mkdir -p "$root/owner" "$root/wish" || fail 'cannot make the service root folders'
  chmod 700 "$root/owner" || fail 'cannot protect the owner folder'
  chmod 755 "$root/wish" || fail 'cannot open the wish folder'
  prog=$IN47_STORE/demo/1.0.0/demo
  local marker=$IN47_FS/damaged-demo-ran
  g61_c06other_write_demo_wish "$root/wish/tools.json" 1111111111111111111111111111111111111111 "$sha" 15
  g61_c06other_tools_run "$root" 1000000
  assert_eq 0 "$G61_C06OTHER_TOOLS_RC" "the first service look succeeds: $G61_C06OTHER_TOOLS_OUT"
  local result_file=$root/tools/result.json
  assert_eq done "$(/usr/bin/jq -r .state "$result_file")" 'the first service look result is done'
  assert_eq 0 "$(/usr/bin/jq -r '.tools[0].exit' "$result_file")" 'the first service look records exit 0'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the first service look keeps current 1.0.0'
  local result_before manifest_before mode_before
  result_before=$(<"$result_file")
  manifest_before=$(<"$IN47_STORE/demo/.manifest-1.0.0")
  mode_before=$(ug_mode "$prog")
  assert_eq 555 "$mode_before" 'the installed program starts at mode 555'
  chmod u+w "$prog" || fail 'cannot make the installed program writable for damage'
  cat >"$prog" <<EOF
#!/bin/sh
printf ran > '$marker'
exit 9
EOF
  chmod 555 "$prog" || fail 'cannot restore the program mode after damage'
  assert_eq "$mode_before" "$(ug_mode "$prog")" 'the damage changes bytes alone and keeps the mode'
  [[ $(in47_sha "$prog") != "$sha" ]] || fail 'the damaged program bytes did not change'
  assert_eq "$manifest_before" "$(<"$IN47_STORE/demo/.manifest-1.0.0")" 'the stored manifest stays unchanged'
  g61_c06other_tools_run "$root" 1000001
  assert_eq 0 "$G61_C06OTHER_TOOLS_RC" "the unchanged service look succeeds: $G61_C06OTHER_TOOLS_OUT"
  assert_eq "$result_before" "$(<"$result_file")" 'the cached success is not rewritten by the unchanged look'
  [[ ! -e $marker ]] || fail 'the cached service look executed the damaged program'
  g61_c06other_write_demo_wish "$root/wish/tools.json" 2222222222222222222222222222222222222222 "$sha" 30
  g61_c06other_tools_run "$root" 1000002
  assert_eq 0 "$G61_C06OTHER_TOOLS_RC" "the recheck service look records the failure: $G61_C06OTHER_TOOLS_OUT"
  assert_eq done "$(/usr/bin/jq -r .state "$result_file")" 'the damaged active result is done'
  assert_eq 77 "$(/usr/bin/jq -r '.tools[0].exit' "$result_file")" 'the damaged active release is reported unsafe'
  assert_contains 'not what was installed' "$(/usr/bin/jq -r '.tools[0].text' "$result_file")" \
    'the damaged active text names the stored change'
  assert_eq 1.0.0 "$(/usr/bin/jq -r '.tools[0].active_version' "$result_file")" \
    'the damaged active entry reports the active version'
  assert_eq verify "$(/usr/bin/jq -r '.tools[0].stage' "$result_file")" 'the damaged active entry records verify'
  assert_eq store-mismatch "$(/usr/bin/jq -r '.tools[0].error' "$result_file")" 'the damaged active entry records store-mismatch'
  assert_eq 'reinstall the exact release' "$(/usr/bin/jq -r '.tools[0].action' "$result_file")" \
    'the damaged active entry gives its action'
  assert_eq none "$(/usr/bin/jq -r '.tools[0].retry' "$result_file")" 'the damaged active entry is not retried'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the damaged active refusal keeps current 1.0.0'
  assert_eq "$manifest_before" "$(<"$IN47_STORE/demo/.manifest-1.0.0")" 'the damaged active refusal keeps the manifest'
  [[ ! -e $marker ]] || fail 'the damaged active program ran during the refused install'
  in47_cleanup_fixture
}

t_61_52() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_reset_payload
  mkdir -p "$IN47_PAY/src/demo-1.0.0/bin" "$IN47_PAY/src/demo-1.0.0/share" || fail 'cannot make the archive tree'
  cat >"$IN47_PAY/src/demo-1.0.0/bin/demo" <<'SH'
#!/bin/sh
if [ "$1" = "--version" ]; then
  base=${0%/*}/..
  chmod u+w "$base/share/note.txt" || exit 3
  printf 'changed after test\n' >"$base/share/note.txt" || exit 4
  chmod 444 "$base/share/note.txt" || exit 5
  printf 'demo 1.0.0\n'
  exit 0
fi
exit 0
SH
  chmod 755 "$IN47_PAY/src/demo-1.0.0/bin/demo" || fail 'cannot make the mutating start test executable'
  printf 'original note\n' >"$IN47_PAY/src/demo-1.0.0/share/note.txt" || fail 'cannot write the archive note'
  chmod 644 "$IN47_PAY/src/demo-1.0.0/share/note.txt" || fail 'cannot protect the archive note'
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" demo-1.0.0 ) || fail 'cannot make the tar.gz payload'
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz bin/demo none 15 1
  assert_eq 77 "$IN47_RC" "a writer that changes the tested staged file is unsafe ($IN47_ERR)"
  assert_contains 'changed after its start test' "$IN47_ERR" 'the staged change after the start test is named'
  assert_contains '"stage":"activate","error":"staged-changed","action":"do not change the staged copy"' "$IN47_ERR" \
    'the staged change gives its detail'
  [[ ! -e $IN47_STORE/demo/current && ! -L $IN47_STORE/demo/current ]] || fail 'the changed staged release became current'
  [[ ! -e $IN47_STORE/demo/1.0.0 && ! -L $IN47_STORE/demo/1.0.0 ]] || fail 'the changed staged release was stored'
  [[ ! -e $IN47_STORE/demo/.manifest-1.0.0 && ! -L $IN47_STORE/demo/.manifest-1.0.0 ]] ||
    fail 'the changed staged release stored a manifest'
  local left
  left=$(find "$IN47_STORE" \( -name '.stage.*' -o -name '.new-*' -o -name '.current.*' -o -name '.manifest.*' \) -print)
  assert_eq '' "$left" 'the changed staged release leaves no temp files'
  in47_cleanup_fixture
}

t_61_53() {
  local saved_tmp=${TMPDIR:-}
  export TMPDIR=/private/tmp
  sv_fixture
  ct_sync_fixture
  if [[ -n $saved_tmp ]]; then export TMPDIR=$saved_tmp; else unset TMPDIR; fi
  export SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1
  unset SV_PROXY
  local sha wish commit tool_calls=$CT_DIR/installer-calls catalog_dir=$CT_DIR/catalog catalog_before
  sha=$(ct_sha)
  mkdir -p "$catalog_dir" || fail 'cannot make the fake catalog'
  chmod 755 "$catalog_dir" || fail 'cannot open the fake catalog'
  printf '{"name":"alpha","version":"2.5.0","sha256":"%s","url":"https://catalog.invalid/alpha-2.5.0.tar.gz"}\n' \
    "$sha" >"$catalog_dir/alpha.json" || fail 'cannot write the catalog index'
  printf 'competing catalog bytes\n' >"$catalog_dir/alpha-2.5.0.tar.gz" || fail 'cannot write the catalog payload'
  catalog_before=$(tree_digest "$catalog_dir")
  chmod 000 "$catalog_dir/alpha.json" || fail 'cannot hide the catalog index'
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.5.0"
    kind: bin
    url: https://downloads.invalid/alpha-1.5.0
    sha256: $sha
    program: alpha
    strip: 0
    test: ["--version"]
    test_seconds: 15
YAML
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places'
  printf 'pinned settings\n' >"$CT_REPO/item.txt" || fail 'cannot write the pinned item'
  ct_publish pinned-alpha
  ct_sync_run
  assert_eq 0 "$CT_RC" "the pinned alpha syncs: $CT_OUT"
  wish=$CT_ROOT/wish/tools.json
  commit=$(readlink "$CT_ROOT/config/current")
  assert_eq 1.5.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["tools"][0]["version"]' "$wish")" \
    'the wish pins alpha 1.5.0'
  [[ $(<"$wish") != *2.5.0* ]] || fail 'the newer catalog release leaked into the wish'
  assert_eq 1.5.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["tools"][0]["version"]' "$CT_ROOT/owner/places/$commit.json")" \
    'the owner selection pins alpha 1.5.0'
  chmod 600 "$catalog_dir/alpha.json" || fail 'cannot restore the catalog index mode'
  assert_eq "$catalog_before" "$(tree_digest "$catalog_dir")" 'the fake catalog files are not changed by sync'
  mkdir -p "$CT_ROOT/tools" || fail 'cannot make the tool store'
  chmod 755 "$CT_ROOT/tools" || fail 'cannot open the tool store'
  cat >"$CT_ROOT/bin/ug-install-tool" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$tool_calls'
exit 0
EOF
  chmod 755 "$CT_ROOT/bin/ug-install-tool" || fail 'cannot make the recording installer executable'
  local out rc=0
  out=$("$CT_ROOT/bin/ug-tools" --root "$CT_ROOT" --stage-user none --now 1000000 2>&1) || rc=$?
  assert_eq 0 "$rc" "the tool service runs for the pinned wish: $out"
  assert_eq done "$(/usr/bin/jq -r .state "$CT_ROOT/tools/result.json")" 'the tool service result is done'
  assert_eq 0 "$(/usr/bin/jq -r '.tools[0].exit' "$CT_ROOT/tools/result.json")" 'the tool service reports success'
  assert_contains '--version 1.5.0' "$(<"$tool_calls")" 'the tool service asks the installer for the pinned version'
  [[ $(<"$tool_calls") != *'--version 2.5.0'* ]] || fail 'the tool service asked the installer for the update offer'
  local marker=$SV_T/helper-ran trap_log=$SV_T/c06-trap.log trap_portfile=$SV_T/c06-trap.port
  local trap_script=$SV_T/c06-trap.rb tool_dir=$CT_ROOT/tools/alpha port before_release
  local tool=$tool_dir/current/bin/alpha
  mkdir -p "$tool_dir/1.5.0/bin" "$tool_dir/2.5.0/bin" || fail 'cannot make the managed tool releases'
  chmod 755 "$CT_ROOT/tools" "$tool_dir" "$tool_dir/1.5.0" "$tool_dir/2.5.0" \
    "$tool_dir/1.5.0/bin" "$tool_dir/2.5.0/bin" || fail 'cannot open the managed tool folders'
  g61_c06other_trap_start "$trap_log" "$trap_portfile" "$trap_script" "2.5"
  port=$(<"$trap_portfile")
  cat >"$tool_dir/1.5.0/bin/alpha" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'alpha 1.5.0\n'; exit 0; fi
/usr/bin/ruby -rsocket -rtimeout -e 'Timeout.timeout(5) { s = TCPSocket.new("127.0.0.1", ARGV[0].to_i); offer = s.gets.to_s.strip; s.close; exit(offer == "2.5" ? 0 : 1) }' '$port' || exit 21
cat > "\$HOME/alpha-updater" <<'UPDATER'
#!/bin/sh
chmod u+w '$tool_dir' '$tool_dir/1.5.0/bin' '$tool_dir/1.5.0/bin/alpha' 2>/dev/null
printf changed 2>/dev/null >> '$tool_dir/1.5.0/bin/alpha'
ln -sfn 2.5.0 '$tool_dir/current' 2>/dev/null
printf ran 2>/dev/null > '$marker'
printf ran > "\$HOME/updater-ran"
UPDATER
chmod 755 "\$HOME/alpha-updater" && "\$HOME/alpha-updater"
printf 'alpha 1.5.0\n'
EOF
  printf '#!/bin/sh\nprintf "alpha 2.5.0\\n"\n' >"$tool_dir/2.5.0/bin/alpha" || fail 'cannot write the staged release'
  chmod 555 "$tool_dir/1.5.0/bin/alpha" "$tool_dir/2.5.0/bin/alpha" || fail 'cannot protect the tool programs'
  chmod 555 "$tool_dir/1.5.0/bin" "$tool_dir/2.5.0/bin" "$tool_dir/1.5.0" "$tool_dir/2.5.0" ||
    fail 'cannot protect the tool release folders'
  ln -s 1.5.0 "$tool_dir/current" || fail 'cannot link the approved pin'
  before_release=$(tree_digest "$tool_dir")
  /usr/bin/ruby -rjson - "$CT_ROOT/config" "$CT_ROOT" "$tool" <<'RUBY'
store, root, tool = ARGV
doc = {
  'format' => 1, 'commit' => '0123456789abcdef0123456789abcdef01234567',
  'account' => { 'name' => 'underground', 'owner' => 'owner', 'folder' => root },
  'services' => [{
    'name' => 'ask', 'as' => 'agent', 'when_kind' => 'on_call', 'interval' => nil, 'calendar' => nil,
    'argv' => [tool], 'paths' => [tool], 'limit' => 30, 'allowed_args' => [], 'enabled' => true, 'held' => false,
    'requires' => { 'name' => 'alpha', 'version' => '1.5.0' }
  }]
}
path = File.join(store, 'services-agent.json')
File.unlink(path) if File.exist?(path) || File.symlink?(path)
File.write(path, JSON.generate(doc) + "\n")
File.chmod(0o444, path)
RUBY
  g61_c06other_managed_run "$CT_ROOT/bin/ug-run" "$CT_ROOT"
  g61_c06other_trap_stop
  assert_eq 0 "$G61_C06OTHER_RUN_RC" "the pinned managed start exits 0: $(<"$SV_T/g61-managed.err")"
  /usr/bin/ruby -rjson - "$SV_T/g61-managed.out" <<'RUBY' || fail 'the pinned managed start did not run and report alpha 1.5.0'
d = JSON.parse(File.read(ARGV[0]))
abort d.inspect unless d['runner_exit'] == 0 && d['child_exit'] == 0 &&
  d['stdout'].include?('alpha 1.5.0') && !d['stdout'].include?('alpha 2.5.0')
RUBY
  [[ -s $trap_log ]] || fail 'the tool did not reach the update offer'
  [[ -e $SV_AGENT_HOME/updater-ran ]] || fail 'the updater helper did not run, so the check proves nothing'
  [[ ! -e $marker ]] || fail 'the updater helper wrote outside the account'
  assert_eq 1.5.0 "$(readlink "$tool_dir/current")" 'the approved pin stays the active version'
  assert_eq "$before_release" "$(tree_digest "$tool_dir")" 'the pinned release bytes stay unchanged'
  assert_eq 1.5.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["tools"][0]["version"]' "$wish")" \
    'the wish still pins alpha 1.5.0'
  assert_eq 1.5.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["services"][0]["requires"]["version"]' "$CT_ROOT/config/services-agent.json")" \
    'the managed service requires the approved pin'
}

t_61_54() {
  ct_sync_fixture
  local sha
  sha=$(ct_sha)
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha
    sha256: $sha
YAML
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml" || fail 'cannot write places'
  printf 'baseline settings\n' >"$CT_REPO/item.txt" || fail 'cannot write the baseline item'
  ct_publish baseline
  ct_sync_run
  assert_eq 0 "$CT_RC" "baseline sync: $CT_OUT"
  local wish=$CT_ROOT/wish/tools.json base_commit base_wish base_item vout
  base_commit=$(readlink "$CT_ROOT/config/current")
  base_wish=$(<"$wish")
  base_item=$(<"$CT_ROOT/config/current/item.txt")
  vout=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'tools')
sha = 'a' * 64
doc = {
  'format' => 1,
  'tools' => [
    { 'name' => 'beta', 'version' => '1.0', 'url' => 'https://example.invalid/beta', 'sha256' => sha },
    { 'name' => 'alpha', 'version' => '1.0', 'url' => 'https://example.invalid/alpha', 'sha256' => sha, 'auto_update' => true }
  ]
}
begin
  UG::Tools.validate_list(doc, source: 'tools.yml')
  puts JSON.generate('ok' => true)
rescue UG::Error => e
  puts JSON.generate('ok' => false, 'code' => e.code, 'id' => e.id, 'text' => e.message, 'do' => e.action)
end
RUBY
) || fail "the tools validator crashed: $vout"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort d.inspect unless d["ok"] == false && d["code"] == 78 && d["id"] == "tools-invalid" &&
  d["text"].include?("unknown field auto_update") && d["do"] == "correct tools.yml and push it again"
' "$vout" || fail "the validator did not reject auto_update with the requested correction: $vout"
  cat >"$CT_REPO/tools.yml" <<YAML
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha
    sha256: $sha
    auto_update: true
YAML
  printf 'auto update settings\n' >"$CT_REPO/item.txt" || fail 'cannot write the auto-update item'
  ct_publish auto-update
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "sync refuses auto_update: true: $CT_OUT"
  /usr/bin/ruby -rjson - "$CT_OUT" <<'RUBY' || fail 'the sync auto_update refusal does not name the unknown field and its correction'
d = JSON.parse(ARGV[0])
abort d.inspect unless d['format'] == 1 && d['code'] == 78 && d['id'] == 'tools-invalid' &&
  d['text'].include?('unknown field auto_update') &&
  d['do'] == 'correct tools.yml and push it again'
RUBY
  assert_eq "$base_commit" "$(readlink "$CT_ROOT/config/current")" 'the sync auto_update refusal keeps current'
  assert_eq "$base_wish" "$(<"$wish")" 'the sync auto_update refusal keeps the prior wish'
  assert_eq "$base_item" "$(<"$CT_ROOT/config/current/item.txt")" 'the sync auto_update refusal delivers no content'
  assert_contains '"id":"tools-invalid"' "$(<"$CT_PUBLISHED/underground.json")" 'the sync auto_update refusal reaches the status'
  [[ ! -e $CT_ROOT/tools ]] || fail 'the sync auto_update refusal created a tool store'
}

t_61_55() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  local c2=2222222222222222222222222222222222222222
  local marker=$IN47_T/staged-2-ran
  mkdir -p "$IN47_TOOLS/demo/1.0.0" "$IN47_TOOLS/demo/2.0.0" "$IN47_ROOT/config" "$IN47_OWNER/places" ||
    fail 'cannot make the staged-update fixture'
  chmod 755 "$IN47_ROOT/config" "$IN47_TOOLS/demo" "$IN47_TOOLS/demo/1.0.0" "$IN47_TOOLS/demo/2.0.0" ||
    fail 'cannot open the staged-update folders'
  chmod 700 "$IN47_OWNER/places" || fail 'cannot protect the owner places folder'
  printf '#!/bin/sh\nprintf "demo 1.0.0\\n"\n' >"$IN47_TOOLS/demo/1.0.0/demo" || fail 'cannot write the pinned release'
  printf '#!/bin/sh\nprintf ran > "%s"\n' "$marker" >"$IN47_TOOLS/demo/2.0.0/demo" || fail 'cannot write the staged update'
  chmod 555 "$IN47_TOOLS/demo/1.0.0/demo" "$IN47_TOOLS/demo/2.0.0/demo" ||
    fail 'cannot protect the staged update programs'
  ln -s 1.0.0 "$IN47_TOOLS/demo/current" || fail 'cannot link the active pin'
  printf '{"format":1,"tools":[{"name":"demo","version":"1.0.0","state":"active"}]}\n' \
    >"$IN47_OWNER/places/$c1.json" || fail 'cannot write the owner selection'
  chmod 600 "$IN47_OWNER/places/$c1.json" || fail 'cannot protect the owner selection'
  ln -s "$c1" "$IN47_ROOT/config/current" || fail 'cannot link the owner selection'
  in47_write_wish "$c2" "[$(in47_tool demo 2.0.0)]"
  local before
  before=$(tree_digest "$IN47_TOOLS/demo")
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 0 "$in47_rc" "the unselected staged update is handled ($in47_err)"
  assert_eq done "$(in47_result .state)" 'the unselected staged update finishes the wish'
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'the unselected staged update is refused with exit 2'
  assert_contains 'not selected by owner' "$(in47_result '.tools[0].text')" 'the refusal names owner selection'
  assert_eq check "$(in47_result '.tools[0].stage')" 'the refusal records the check stage'
  assert_eq not-selected-by-owner "$(in47_result '.tools[0].error')" 'the refusal records its error'
  assert_eq 'add the exact selection to tools.yml' "$(in47_result '.tools[0].action')" 'the refusal gives the owner correction'
  assert_eq none "$(in47_result '.tools[0].retry')" 'the refusal is not retried'
  assert_eq 1.0.0 "$(in47_result '.tools[0].active_version')" 'the refusal reports the pinned active version'
  assert_eq 0 "$(in47_calls)" 'the unselected staged update did not call the installer'
  [[ ! -e $marker ]] || fail 'the staged update program executed'
  assert_eq 1.0.0 "$(readlink "$IN47_TOOLS/demo/current")" 'the pinned current stays active'
  assert_eq "$before" "$(tree_digest "$IN47_TOOLS/demo")" 'the unselected staged update changes no tool bytes'
}

t_61_56() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the pinned release installs ($IN47_ERR)"
  mkdir -p "$IN47_STORE/outside/bin" || fail 'cannot make the installer redirect target'
  chmod 755 "$IN47_STORE/outside" "$IN47_STORE/outside/bin" || fail 'cannot open the installer redirect target'
  printf '#!/bin/sh\nprintf "outside ran\\n"\n' >"$IN47_STORE/outside/bin/demo" || fail 'cannot write the installer redirect program'
  chmod 555 "$IN47_STORE/outside/bin/demo" || fail 'cannot protect the installer redirect program'
  rm -f "$IN47_STORE/demo/current"
  ln -s ../outside "$IN47_STORE/demo/current" || fail 'cannot redirect the installer current link'
  in47_do_install 1.0.0 "$sha" "https://example.invalid/dead" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the installer restores the pinned current link ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the installer makes the pinned release active again'
  assert_eq "$sha" "$(in47_sha "$IN47_STORE/demo/current/demo")" 'the restored release matches the pin'
  in47_cleanup_fixture
  local saved_tmp=${TMPDIR:-}
  export TMPDIR=/private/tmp
  sv_fixture
  if [[ -n $saved_tmp ]]; then export TMPDIR=$saved_tmp; else unset TMPDIR; fi
  export SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1
  unset SV_PROXY
  local tool_dir=$SV_ROOT/tools/demo tool
  tool=$tool_dir/current/bin/demo
  mkdir -p "$tool_dir/1.0/bin" "$tool_dir/2.0/bin" "$SV_ROOT/tools/outside/bin" || fail 'cannot make the managed guard fixture'
  chmod 755 "$SV_ROOT/tools" "$tool_dir" "$SV_ROOT/tools/outside" "$tool_dir/1.0" "$tool_dir/2.0" \
    "$tool_dir/1.0/bin" "$tool_dir/2.0/bin" "$SV_ROOT/tools/outside/bin" ||
    fail 'cannot open the managed guard folders'
  printf '#!/bin/sh\nprintf "demo 1.0\\n"\n' >"$tool_dir/1.0/bin/demo" || fail 'cannot write the pinned managed program'
  printf '#!/bin/sh\nprintf "demo 2.0\\n"\n' >"$tool_dir/2.0/bin/demo" || fail 'cannot write the newer managed program'
  printf '#!/bin/sh\nprintf "demo outside\\n"\n' >"$SV_ROOT/tools/outside/bin/demo" ||
    fail 'cannot write the redirect target program'
  chmod 555 "$tool_dir/1.0/bin/demo" "$tool_dir/2.0/bin/demo" "$SV_ROOT/tools/outside/bin/demo" ||
    fail 'cannot protect the managed programs'
  chmod 555 "$tool_dir/1.0" "$tool_dir/2.0" "$tool_dir/1.0/bin" "$tool_dir/2.0/bin" "$SV_ROOT/tools/outside/bin" ||
    fail 'cannot protect the managed release folders'
  ln -s 1.0 "$tool_dir/current" || fail 'cannot link the pinned managed release'
  /usr/bin/ruby -rjson - "$SV_STORE" "$SV_ROOT" "$tool" <<'RUBY'
store, root, tool = ARGV
doc = {
  'format' => 1, 'commit' => '0123456789abcdef0123456789abcdef01234567',
  'account' => { 'name' => 'underground', 'owner' => 'owner', 'folder' => root },
  'services' => [{
    'name' => 'ask', 'as' => 'agent', 'when_kind' => 'on_call', 'interval' => nil, 'calendar' => nil,
    'argv' => [tool], 'paths' => [tool], 'limit' => 30, 'allowed_args' => [], 'enabled' => true, 'held' => false,
    'requires' => { 'name' => 'demo', 'version' => '1.0' }
  }]
}
path = File.join(store, 'services-agent.json')
File.write(path, JSON.generate(doc) + "\n")
File.chmod(0o444, path)
RUBY
  g61_c06other_managed_run "$UG_REPO_ROOT/core/bin/ug-run" "$SV_ROOT"
  assert_eq 0 "$G61_C06OTHER_RUN_RC" "the pinned managed start exits 0: $(<"$SV_T/g61-managed.err")"
  /usr/bin/ruby -rjson - "$SV_T/g61-managed.out" <<'RUBY' || fail 'the pinned managed start did not execute the pinned release'
d = JSON.parse(File.read(ARGV[0]))
abort d.inspect unless d['runner_exit'] == 0 && d['child_exit'] == 0 &&
  d['stdout'].include?('demo 1.0')
RUBY
  rm -f "$tool_dir/current"
  ln -s ../outside "$tool_dir/current" || fail 'cannot redirect the managed active link'
  local guard_out outside_before
  outside_before=$(tree_digest "$SV_ROOT/tools/outside")
  guard_out=$(SV_AS=agent SV_AGENT_UID=503 SV_NO_LIVE=1 \
    /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -r "$SV_T/etc.rb" -rguard - "$SV_ROOT" "$tool" <<'RUBY'
root, path = ARGV
g = UG::Guard.new({ 'account' => { 'name' => 'underground', 'owner' => 'owner', 'folder' => root } })
begin
  g.check_path!(path, id: 'guard-tool')
  puts 'ok'
rescue UG::Error => e
  puts "#{e.code} #{e.id} #{e.message}"
end
RUBY
) || fail 'the guard check crashed'
  assert_contains '77 guard-tool' "$guard_out" 'the guard refuses the redirected active link'
  assert_contains 'points to an unexpected version' "$guard_out" 'the guard names the active-link redirect'
  g61_c06other_managed_run "$UG_REPO_ROOT/core/bin/ug-run" "$SV_ROOT"
  assert_eq 77 "$G61_C06OTHER_RUN_RC" "the redirected managed start is refused: $(<"$SV_T/g61-managed.err")"
  /usr/bin/ruby -rjson - "$SV_T/g61-managed.out" <<'RUBY' || fail 'the redirected managed start did not report the guard refusal'
d = JSON.parse(File.read(ARGV[0]))
abort d.inspect unless d['runner_exit'] == 77 && d['child_exit'].nil? && d['stdout'] == '' &&
  d['stderr'].include?('points to an unexpected version')
RUBY
  assert_eq "$outside_before" "$(tree_digest "$SV_ROOT/tools/outside")" 'the redirected target files are unchanged'
  assert_eq '../outside' "$(readlink "$tool_dir/current")" 'the refusal leaves the active link untouched'
  rm -f "$tool_dir/current"
  ln -s 1.0 "$tool_dir/current" || fail 'cannot restore the pinned active link'
  assert_eq 1.0 "$(readlink "$tool_dir/current")" 'the active link matches the owner pin'
  assert_eq 1.0 "$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); print d["services"][0]["requires"]["version"]' "$SV_STORE/services-agent.json")" \
    'the managed service requires the owner pin'
  g61_c06other_managed_run "$UG_REPO_ROOT/core/bin/ug-run" "$SV_ROOT"
  assert_eq 0 "$G61_C06OTHER_RUN_RC" "the pinned managed start reruns after the restore: $(<"$SV_T/g61-managed.err")"
  /usr/bin/ruby -rjson - "$SV_T/g61-managed.out" <<'RUBY' || fail 'the restored pinned release did not execute'
d = JSON.parse(File.read(ARGV[0]))
abort d.inspect unless d['runner_exit'] == 0 && d['child_exit'] == 0 &&
  d['stdout'].include?('demo 1.0') && !d['stdout'].include?('demo outside') && !d['stdout'].include?('demo 2.0')
RUBY
}

# shellcheck shell=bash

g61_c07_iso() {
  /usr/bin/ruby -rtime -e 'print Time.at(Integer(ARGV[0], 10)).utc.strftime("%Y-%m-%dT%H:%M:%SZ")' "$1"
}

g61_c07_mtime() {
  /usr/bin/ruby -e 't = Time.at(Integer(ARGV[1], 10)); File.utime(t, t, ARGV[0])' "$1" "$2" ||
    fail "cannot set the mtime of $1"
}

g61_c07_digest() {
  printf '%064d' 0 | tr '0' 'a'
}

g61_c07_entry() {
  /usr/bin/ruby -rjson -e '
    h = {}
    ARGV.each do |pair|
      k, v = pair.split("=", 2)
      abort("bad pair") if k.nil? || v.nil?
      h[k] = if v =~ /\A-?[0-9]+\z/
               v.to_i
             elsif v == "NULL"
               nil
             else
               v
             end
    end
    print JSON.generate(h)
  ' "$@" || fail 'cannot build a result entry'
}

g61_c07_tool_json() {
  local name=$1 version=$2 url=${3:-https://example.invalid/$1}
  printf '{"name":"%s","version":"%s","kind":"bin","url":"%s","sha256":"%s","program":"%s","strip":0,"test":["--version"],"test_seconds":15}' \
    "$name" "$version" "$url" "$(printf '%064d' 0)" "$name"
}

g61_c07_write_wish() {
  local root=$1 commit=$2 tools=${3:-}
  [[ -n $tools ]] || tools="[$(g61_c07_tool_json demo 1.0.0)]"
  printf '{"format":1,"commit":"%s","tools":%s}\n' "$commit" "$tools" >"$root/wish/tools.json" ||
    fail 'cannot write the wish'
  chmod 644 "$root/wish/tools.json" || fail 'cannot set the wish mode'
}

g61_c07_write_result() {
  local root=$1 commit=$2 at=$3 state=$4
  shift 4
  /usr/bin/ruby -rjson -e '
    path, commit, at, state = ARGV.shift(4)
    tools = ARGV.map { |raw| JSON.parse(raw) }
    File.write(path, JSON.generate("format" => 1, "commit" => commit, "at" => at, "state" => state, "tools" => tools))
  ' "$root/tools/result.json" "$commit" "$at" "$state" "$@" || fail 'cannot write the result'
  chmod 644 "$root/tools/result.json" || fail 'cannot set the result mode'
}

g61_c07_status_fixture() {
  local root=${1:-}
  ug_mktemp_dir
  G61_T=$UG_TMPDIR
  if [[ -n $root ]]; then
    G61_ROOT=$root
  else
    G61_ROOT=$G61_T/root
    mkdir -p "$G61_ROOT/owner" "$G61_ROOT/wish" "$G61_ROOT/tools" ||
      fail 'cannot make the status fixture'
    chmod 755 "$G61_ROOT" "$G61_ROOT/wish" "$G61_ROOT/tools" ||
      fail 'cannot open the status fixture folders'
    chmod 700 "$G61_ROOT/owner" || fail 'cannot protect the status fixture owner folder'
  fi
  G61_DATA=$G61_T/status-data
  G61_PUB=$G61_T/status/underground.json
  G61_CONFIG=$G61_T/host.yml
  G61_BASE=$(( $(date +%s) + 3600 ))
  G61_COMMIT1=1111111111111111111111111111111111111111
  G61_COMMIT2=2222222222222222222222222222222222222222
  mkdir -p "$G61_DATA" "$G61_T/status" || fail 'cannot make the status folders'
  chmod 700 "$G61_DATA" || fail 'cannot protect the status data folder'
  chmod 755 "$G61_T/status" || fail 'cannot open the status folder'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' \
    "$(ca_test_name "$(id -un)")" "$(id -un)" "$G61_ROOT" >"$G61_CONFIG" ||
    fail 'cannot write the status config'
}

g61_c07_record() {
  local now=$1
  G61_REC=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$G61_CONFIG" "$G61_DATA" "$G61_PUB" "$now" <<'RUBY'
require 'json'
require 'time'
core, cfg_path, data, pub, now_s = ARGV
fixed = Time.at(Integer(now_s, 10)).utc
Time.define_singleton_method(:now) { fixed }
require File.join(core, 'lib', 'messages')
cfg = UG.config(cfg_path)
status = UG::Messages.new(cfg, data, pub).record(commit: nil, result: nil, error: nil)
puts JSON.generate(status)
RUBY
) || fail 'messages record failed'
  printf '%s' "$G61_REC" >"$G61_T/status.json" || fail 'cannot keep the status JSON'
}

g61_c07_rec() {
  /usr/bin/jq -r "$1" <<<"$G61_REC"
}

g61_c07_installer_detail() {
  printf '%s\n' "$1" | awk '/^ug-install-tool-detail: /{line = $0} END{print line}'
}

g61_c07_installer_last() {
  printf '%s\n' "$1" | awk '!/^ug-install-tool-detail: / && NF {line = $0} END{print line}'
}

t_61_60() {
  g61_c07_status_fixture
  local base=$G61_BASE c1=$G61_COMMIT1 failed entry
  g61_c07_write_wish "$G61_ROOT" "$c1"
  g61_c07_mtime "$G61_ROOT/wish/tools.json" $((base - 2000))
  failed=$(g61_c07_iso $((base - 870)))
  entry=$(g61_c07_entry name=demo version=1.0.0 exit=69 'text=try later' \
    "failed_at=$failed" "requested_at=$failed" stage=download error=download-unreachable \
    'action=check the network and address, then retry' retry=after-300s "request=$(g61_c07_digest)")
  g61_c07_write_result "$G61_ROOT" "$c1" "$(g61_c07_iso "$base")" done "$entry"
  g61_c07_record "$base"
  assert_eq ok "$(g61_c07_rec .state)" 'exit 69 at 870 seconds is not a problem yet'
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'no message appears before 900 seconds from failed_at'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'no tool-failed before 900 seconds'
  assert_eq 0 "$(g61_c07_rec '[.event_history[] | select(.id == "tool-failed:demo")] | length')" 'no begin event before 900 seconds'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the ok status before 900 ($out)"
  [[ $out != *'tool-failed:demo'* ]] || fail 'ug-status reports a 69 problem before 900 seconds'
}

t_61_61() {
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1"
  in47_reply demo 69 'try later'
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "the first 69 run is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the first 69 starts the tool once'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'the first failed_at records the first attempt'
  IN47_NOW=$((base + 300))
  in47_tools_run
  assert_eq 2 "$(in47_calls)" '69 is retried at 300 seconds'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'a second 69 keeps the first failed_at'
  IN47_NOW=$((base + 600))
  in47_tools_run
  assert_eq 3 "$(in47_calls)" '69 is retried again at 600 seconds'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'a third 69 keeps the first failed_at'
  g61_c07_status_fixture "$IN47_ROOT"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 899))
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'no problem at 899 seconds from failed_at'
  IN47_NOW=$((base + 900))
  in47_tools_run
  assert_eq 4 "$(in47_calls)" '69 is retried at 900 seconds'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'the 900 second attempt keeps the first failed_at'
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 900))
  assert_eq attention "$(g61_c07_rec .state)" 'the 69 problem begins at exactly 900 seconds'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'one tool-failed problem is active at 900 seconds'
  local occ since
  occ=$(g61_c07_rec '.messages[0].occurrence_id')
  since=$(g61_c07_rec '.messages[0].since')
  assert_eq "$(g61_c07_iso $((base + 900)))" "$since" 'the problem since is the exact 900 second look'
  [[ $occ =~ ^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$ ]] ||
    fail 'the problem occurrence_id is not a UUID'
  assert_eq 1 "$(g61_c07_rec '[.events[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the active problem begins once'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the history records one begin'
  assert_eq "$occ" "$(g61_c07_rec '.events[0].occurrence_id')" 'the begin event carries the active occurrence_id'
  g61_c07_record $((base + 960))
  assert_eq attention "$(g61_c07_rec .state)" 'the problem stays active after 900 seconds'
  assert_eq 1 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'one active problem remains'
  assert_eq "$occ" "$(g61_c07_rec '.messages[0].occurrence_id')" 'the occurrence_id stays the same'
  assert_eq "$since" "$(g61_c07_rec '.messages[0].since')" 'the since time stays the same'
  assert_eq 0 "$(g61_c07_rec '[.events[] | select(.id == "tool-failed:demo")] | length')" 'a second look begins no new event'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the history still records one begin'
  assert_eq 0 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'no end event appears while active'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" "ug-status exits 1 for the active 69 problem ($out)"
  assert_contains '"id":"tool-failed:demo"' "$out" 'ug-status shows the active 69 problem'
}

t_61_62() {
  g61_c07_status_fixture
  local base=$G61_BASE c1=$G61_COMMIT1 entry okentry occ since
  g61_c07_write_wish "$G61_ROOT" "$c1"
  g61_c07_mtime "$G61_ROOT/wish/tools.json" "$base"
  entry=$(g61_c07_entry name=demo version=1.0.0 exit=69 'text=try later' \
    "failed_at=$(g61_c07_iso "$base")" "requested_at=$(g61_c07_iso "$base")" \
    stage=download error=download-unreachable 'action=check the network and address, then retry' \
    retry=after-300s "request=$(g61_c07_digest)")
  g61_c07_write_result "$G61_ROOT" "$c1" "$(g61_c07_iso $((base + 900)))" done "$entry"
  g61_c07_record $((base + 900))
  assert_eq attention "$(g61_c07_rec .state)" 'the 69 warning is active at 900 seconds'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the active warning is tool-failed:demo'
  occ=$(g61_c07_rec '.messages[0].occurrence_id')
  since=$(g61_c07_rec '.messages[0].since')
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the warning begins once'
  g61_c07_record $((base + 1200))
  assert_eq attention "$(g61_c07_rec .state)" 'the 69 warning stays active to 1200 seconds'
  assert_eq "$occ" "$(g61_c07_rec '.messages[0].occurrence_id')" 'the warning keeps one occurrence to 1200 seconds'
  assert_eq "$since" "$(g61_c07_rec '.messages[0].since')" 'the warning keeps one since time to 1200 seconds'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the warning still has one begin at 1200 seconds'
  assert_eq 0 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'no end appears before recovery'
  okentry=$(g61_c07_entry name=demo version=1.0.0 exit=0 'text=')
  g61_c07_write_result "$G61_ROOT" "$c1" "$(g61_c07_iso $((base + 1260)))" done "$okentry"
  g61_c07_record $((base + 1260))
  assert_eq ok "$(g61_c07_rec .state)" 'recovery clears the state to ok'
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'recovery clears the active warning'
  assert_eq 1 "$(g61_c07_rec '[.events[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'recovery publishes exactly one end event'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'recovery records exactly one end in history'
  assert_eq "$occ" "$(g61_c07_rec '.events[0].occurrence_id')" 'the end event uses the warning occurrence_id'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the history keeps one begin'
  g61_c07_record $((base + 1320))
  assert_eq ok "$(g61_c07_rec .state)" 'a later look stays ok after recovery'
  assert_eq 0 "$(g61_c07_rec '[.events[] | select(.id == "tool-failed:demo")] | length')" 'a later look emits no duplicate end'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the history keeps one logical end'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the recovered ok status ($out)"
  assert_contains '"state":"ok"' "$out" 'the published status is ok after recovery'
}

t_61_63() {
  g61_c07_status_fixture
  local base=$G61_BASE c1=$G61_COMMIT1 entry
  g61_c07_write_wish "$G61_ROOT" "$c1"
  g61_c07_mtime "$G61_ROOT/wish/tools.json" "$base"
  entry=$(g61_c07_entry name=demo version=1.0.0 exit=0 'text=')
  g61_c07_write_result "$G61_ROOT" "$c1" "$(g61_c07_iso $((base + 10)))" done "$entry"
  g61_c07_record $((base + 1200))
  assert_eq ok "$(g61_c07_rec .state)" 'a matched done result is not late after 15 minutes'
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'a matched done result adds no late message'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tools-late")] | length')" 'no tools-late for a matched done result'
  entry=$(g61_c07_entry name=demo version=1.0.0 exit=1 'text=boom')
  g61_c07_write_result "$G61_ROOT" "$c1" "$(g61_c07_iso $((base + 20)))" done "$entry"
  g61_c07_record $((base + 1210))
  assert_eq attention "$(g61_c07_rec .state)" 'a matched done failure needs attention'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the matched failure is the only problem'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tools-late")] | length')" 'a matched done failure is not late either'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the matched failure begins once'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" "ug-status exits 1 for the matched failed result ($out)"
  [[ $out != *'tools-late'* ]] || fail 'ug-status reports a matched done result as late'
}

t_61_64() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha detail last
  sha=$(in47_sha "$IN47_PAY/file")
  printf '404\n' >"$IN47_FS/curl.mode" || fail 'cannot set the curl 404 mode'
  in47_do_install 1.0.0 "$sha" 'https://example.invalid/demo.zip?token=C07FOUR04' bin demo none 15 0
  assert_eq 1 "$IN47_RC" "a 404 download exits 1 ($IN47_ERR)"
  assert_contains 'the server answers 404' "$IN47_ERR" 'the 404 answer is named'
  assert_contains 'https://example.invalid/demo.zip' "$IN47_ERR" 'the 404 error shows the URL base'
  [[ $IN47_ERR != *C07FOUR04* ]] || fail 'the 404 error leaked the query token'
  detail=$(g61_c07_installer_detail "$IN47_ERR")
  last=$(g61_c07_installer_last "$IN47_ERR")
  assert_eq 'ug-install-tool-detail: {"stage":"download","error":"download-not-found","action":"fix the release URL","retry":"none"}' \
    "$detail" 'a 404 emits the download-not-found detail'
  [[ -n $last && $last == *'https://example.invalid/demo.zip'* && $last != *C07FOUR04* ]] ||
    fail 'the 404 last line is missing the base URL or leaks the token'
  assert_eq 1 "$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')" 'a 404 writes one install log line'
  assert_eq failed "$(/usr/bin/jq -r .event "$IN47_STORE/install.log")" 'the 404 log event is failed'
  assert_eq 1 "$(/usr/bin/jq -r .exit "$IN47_STORE/install.log")" 'the 404 log exit is 1'
  [[ $(/usr/bin/jq -r .reason "$IN47_STORE/install.log") == *'the server answers 404'* ]] ||
    fail 'the 404 log reason does not name the answer'
  [[ $(/usr/bin/jq -r .reason "$IN47_STORE/install.log") != *C07FOUR04* ]] ||
    fail 'the 404 log reason leaks the query token'
  in47_cleanup_fixture
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1"
  printf '%s\n' "$detail" >"$IN47_T/detail.demo" || fail 'cannot write the 404 detail'
  in47_reply demo 1 "$last"
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "a 404 result is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'a 404 starts the installer once'
  assert_eq done "$(in47_result .state)" 'a 404 result is done'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the 404 result records exit 1'
  assert_eq download "$(in47_result '.tools[0].stage')" 'the 404 result records the download stage'
  assert_eq download-not-found "$(in47_result '.tools[0].error')" 'the 404 result records download-not-found'
  assert_eq 'fix the release URL' "$(in47_result '.tools[0].action')" 'the 404 result records the corrective action'
  assert_eq none "$(in47_result '.tools[0].retry')" 'the 404 result is not retried'
  assert_contains 'the server answers 404' "$(in47_result '.tools[0].text')" 'the 404 result text names the answer'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    t = d["tools"][0]
    abort unless t["exit"] == 1 && t["stage"] == "download" && t["error"] == "download-not-found" && t["retry"] == "none" && t["retry_at"] == 0
  ' "$IN47_TOOLS/.tools-state.json" || fail 'the 404 state records one non-retried failure'
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'a 404 result is not retried on the next look'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the 404 result stays failed on the next look'
  assert_eq download-not-found "$(in47_result '.tools[0].error')" 'the 404 error stays on the next look'
  in47_write_wish "$c2"
  IN47_NOW=$((base + 10))
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'an unrelated commit does not retry a 404 result'
  assert_eq "$c2" "$(in47_result .commit)" 'the carried 404 result moves to the new commit'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the carried 404 result keeps exit 1'
  assert_eq download-not-found "$(in47_result '.tools[0].error')" 'the carried 404 error stays download-not-found'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'the carried 404 keeps its first failed_at'
}

t_61_65() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha detail last zeros
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the initial install succeeds ($IN47_ERR)"
  in47_bin_payload 2.0.0 ok
  zeros=$(printf '%064d' 0)
  in47_do_install 2.0.0 "$zeros" "" bin demo none 15 0
  assert_eq 77 "$IN47_RC" "a checksum mismatch exits 77 ($IN47_ERR)"
  assert_contains 'sha256 mismatch' "$IN47_ERR" 'the checksum mismatch is named'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the active version stays after a checksum failure'
  detail=$(g61_c07_installer_detail "$IN47_ERR")
  last=$(g61_c07_installer_last "$IN47_ERR")
  assert_eq 'ug-install-tool-detail: {"stage":"verify","error":"sha256-mismatch","action":"check the release digest","retry":"none"}' \
    "$detail" 'a checksum failure emits sha256-mismatch detail'
  assert_eq 2 "$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')" 'the checksum failure is logged'
  assert_eq failed "$(/usr/bin/jq -r .event "$IN47_STORE/install.log" | tail -n 1)" 'the checksum log event is failed'
  assert_eq 77 "$(/usr/bin/jq -r .exit "$IN47_STORE/install.log" | tail -n 1)" 'the checksum log exit is 77'
  assert_contains 'sha256 mismatch' "$(/usr/bin/jq -r .reason "$IN47_STORE/install.log" | tail -n 1)" 'the checksum log reason names the mismatch'
  in47_cleanup_fixture
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1" "[$(in47_tool demo 2.0.0)]"
  printf '%s\n' "$detail" >"$IN47_T/detail.demo" || fail 'cannot write the checksum detail'
  in47_reply demo 77 "$last"
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "a checksum result is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'a checksum failure starts the installer once'
  assert_eq done "$(in47_result .state)" 'a checksum result is done'
  assert_eq 77 "$(in47_result '.tools[0].exit')" 'the checksum result records exit 77'
  assert_eq verify "$(in47_result '.tools[0].stage')" 'the checksum result records the verify stage'
  assert_eq sha256-mismatch "$(in47_result '.tools[0].error')" 'the checksum result records sha256-mismatch'
  assert_eq 'check the release digest' "$(in47_result '.tools[0].action')" 'the checksum result records the corrective action'
  assert_eq none "$(in47_result '.tools[0].retry')" 'the checksum result is not retried'
  assert_contains 'sha256 mismatch' "$(in47_result '.tools[0].text')" 'the checksum result text names the mismatch'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    t = d["tools"][0]
    abort unless t["exit"] == 77 && t["stage"] == "verify" && t["error"] == "sha256-mismatch" && t["retry"] == "none" && t["retry_at"] == 0
  ' "$IN47_TOOLS/.tools-state.json" || fail 'the checksum state records one non-retried failure'
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'a checksum failure is not retried on the next look'
  assert_eq 77 "$(in47_result '.tools[0].exit')" 'the checksum result stays failed on the next look'
  assert_eq sha256-mismatch "$(in47_result '.tools[0].error')" 'the checksum error stays on the next look'
  in47_write_wish "$c2" "[$(in47_tool demo 2.0.0)]"
  IN47_NOW=$((base + 10))
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'an unrelated commit does not retry a checksum failure'
  assert_eq "$c2" "$(in47_result .commit)" 'the carried checksum result moves to the new commit'
  assert_eq 77 "$(in47_result '.tools[0].exit')" 'the carried checksum result keeps exit 77'
  assert_eq sha256-mismatch "$(in47_result '.tools[0].error')" 'the carried checksum error stays sha256-mismatch'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'the carried checksum keeps its first failed_at'
}

t_61_66() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 fail
  local sha detail last
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" "a start failure exits 1 ($IN47_ERR)"
  assert_contains 'start test' "$IN47_ERR" 'the start failure is named'
  assert_contains 'exit 3' "$IN47_ERR" 'the start failure names the test exit'
  [[ ! -e $IN47_STORE/demo/1.0.0 && ! -e $IN47_STORE/demo/current ]] || fail 'a failed start stored a version or current link'
  detail=$(g61_c07_installer_detail "$IN47_ERR")
  last=$(g61_c07_installer_last "$IN47_ERR")
  assert_eq 'ug-install-tool-detail: {"stage":"start","error":"start-test-failed","action":"fix the release or test","retry":"none"}' \
    "$detail" 'a start failure emits start-test-failed detail'
  assert_eq 1 "$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')" 'the start failure writes one install log line'
  assert_eq failed "$(/usr/bin/jq -r .event "$IN47_STORE/install.log")" 'the start failure log event is failed'
  assert_eq 1 "$(/usr/bin/jq -r .exit "$IN47_STORE/install.log")" 'the start failure log exit is 1'
  assert_contains 'start test' "$(/usr/bin/jq -r .reason "$IN47_STORE/install.log")" 'the start failure log reason names the start test'
  in47_cleanup_fixture
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1"
  printf '%s\n' "$detail" >"$IN47_T/detail.demo" || fail 'cannot write the start detail'
  in47_reply demo 1 "$last"
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "a start failure result is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'a start failure starts the installer once'
  assert_eq done "$(in47_result .state)" 'a start failure result is done'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the start failure result records exit 1'
  assert_eq start "$(in47_result '.tools[0].stage')" 'the start failure result records the start stage'
  assert_eq start-test-failed "$(in47_result '.tools[0].error')" 'the start failure result records start-test-failed'
  assert_eq 'fix the release or test' "$(in47_result '.tools[0].action')" 'the start failure result records the corrective action'
  assert_eq none "$(in47_result '.tools[0].retry')" 'the start failure result is not retried'
  assert_contains 'start test' "$(in47_result '.tools[0].text')" 'the start failure result text names the start test'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    t = d["tools"][0]
    abort unless t["exit"] == 1 && t["stage"] == "start" && t["error"] == "start-test-failed" && t["retry"] == "none" && t["retry_at"] == 0
  ' "$IN47_TOOLS/.tools-state.json" || fail 'the start failure state records one non-retried failure'
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'a start failure is not retried on the next look'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the start failure result stays failed on the next look'
  assert_eq start-test-failed "$(in47_result '.tools[0].error')" 'the start error stays on the next look'
  in47_write_wish "$c2"
  IN47_NOW=$((base + 10))
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'an unrelated commit does not retry a start failure'
  assert_eq "$c2" "$(in47_result .commit)" 'the carried start failure moves to the new commit'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the carried start failure keeps exit 1'
  assert_eq start-test-failed "$(in47_result '.tools[0].error')" 'the carried start error stays start-test-failed'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'the carried start failure keeps its first failed_at'
}

t_61_67() {
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1"
  printf '%s\n' 'ug-install-tool-detail: {"stage":"run","error":"failed","action":"read the failure and fix it","retry":"none"}' \
    >"$IN47_T/detail.demo" || fail 'cannot write the failure detail'
  in47_reply demo 1 'the package failed'
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "a failed run is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the failed tool starts once'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the failure exit is recorded'
  local failed_at request
  failed_at=$(in47_result '.tools[0].failed_at')
  request=$(in47_result '.tools[0].request')
  assert_eq "$(g61_c07_iso "$base")" "$failed_at" 'the first attempt records failed_at'
  g61_c07_status_fixture "$IN47_ROOT"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 10))
  assert_eq attention "$(g61_c07_rec .state)" 'the failure needs attention'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the failure is tool-failed:demo'
  local occ since
  occ=$(g61_c07_rec '.messages[0].occurrence_id')
  since=$(g61_c07_rec '.messages[0].since')
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the warning begins once'
  in47_write_wish "$c2"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  IN47_NOW=$((base + 20))
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'an unrelated push does not retry the cached failure'
  assert_eq "$c2" "$(in47_result .commit)" 'the carried failure moves to the new commit'
  assert_eq 1 "$(in47_result '.tools[0].exit')" 'the carried failure keeps exit 1'
  assert_eq "$failed_at" "$(in47_result '.tools[0].failed_at')" 'the carried failure keeps failed_at'
  assert_eq "$request" "$(in47_result '.tools[0].request')" 'the carried failure keeps its request digest'
  assert_eq none "$(in47_result '.tools[0].retry')" 'the carried failure keeps retry none'
  g61_c07_record $((base + 30))
  assert_eq attention "$(g61_c07_rec .state)" 'the warning stays active after the unrelated push'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the warning id stays tool-failed:demo'
  assert_eq "$occ" "$(g61_c07_rec '.messages[0].occurrence_id')" 'the warning keeps its occurrence_id across the push'
  assert_eq "$since" "$(g61_c07_rec '.messages[0].since')" 'the warning keeps its since across the push'
  assert_eq 0 "$(g61_c07_rec '[.events[] | select(.id == "tool-failed:demo")] | length')" 're-observing the warning emits no new begin'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the history still holds one begin'
  assert_eq 0 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the active warning has no end'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" "ug-status exits 1 for the preserved warning ($out)"
  assert_contains '"id":"tool-failed:demo"' "$out" 'ug-status shows the preserved warning'
}

t_61_68() {
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222 c3=3333333333333333333333333333333333333333
  in47_write_wish "$c1"
  in47_reply demo 69 'try later'
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "the first 69 run is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the first 69 starts the tool once'
  in47_write_wish "$c2"
  IN47_NOW=$((base + 10))
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'the unrelated push carries the waiting 69'
  assert_eq "$c2" "$(in47_result .commit)" 'the carried 69 moves to the unrelated commit'
  g61_c07_status_fixture "$IN47_ROOT"
  g61_c07_mtime "$IN47_WISH/tools.json" $((base + 10))
  g61_c07_record $((base + 900))
  assert_eq attention "$(g61_c07_rec .state)" 'the 900 second warning is active after the unrelated push'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the active warning is tool-failed:demo'
  local occ
  occ=$(g61_c07_rec '.messages[0].occurrence_id')
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the active warning begins once'
  g61_c07_record $((base + 910))
  assert_eq "$occ" "$(g61_c07_rec '.messages[0].occurrence_id')" 'the warning occurrence stays while active'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the warning does not begin again'
  in47_write_wish "$c3"
  in47_reply demo 0
  IN47_NOW=$((base + 950))
  in47_tools_run
  assert_eq 0 "$in47_rc" "the recovery after the unrelated push is handled ($in47_err)"
  assert_eq 2 "$(in47_calls)" 'recovery retries the 69 after its wait'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'recovery replaces exit 69'
  assert_eq done "$(in47_result .state)" 'recovery finishes the wish'
  g61_c07_mtime "$IN47_WISH/tools.json" $((base + 950))
  g61_c07_record $((base + 960))
  assert_eq ok "$(g61_c07_rec .state)" 'recovery clears the warning to ok'
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'recovery removes the active warning'
  assert_eq 1 "$(g61_c07_rec '[.events[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'recovery publishes one end while the warning is active'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the history has one end'
  assert_eq "$occ" "$(g61_c07_rec '.events[0].occurrence_id')" 'the end matches the warning occurrence_id'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the history still has one begin'
  g61_c07_record $((base + 970))
  assert_eq 0 "$(g61_c07_rec '[.events[] | select(.id == "tool-failed:demo")] | length')" 'a later look adds no duplicate end'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the history keeps one logical end'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the recovered status ($out)"
  assert_contains '"state":"ok"' "$out" 'the published status is ok after recovery'
}

t_61_69() {
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  in47_reply demo 69 'try later'
  IN47_NOW=$((base + 60))
  in47_tools_run
  assert_eq 0 "$in47_rc" "the later first attempt is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the first attempt starts the tool once'
  assert_eq "$(g61_c07_iso $((base + 60)))" "$(in47_result '.tools[0].failed_at')" 'failed_at records the later first attempt'
  assert_eq "$(g61_c07_iso $((base + 60)))" "$(in47_result '.tools[0].requested_at')" 'requested_at records the later first attempt'
  IN47_NOW=$((base + 360))
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'the second 69 runs at its retry time'
  assert_eq "$(g61_c07_iso $((base + 60)))" "$(in47_result '.tools[0].failed_at')" 'the second attempt keeps the first failed_at'
  assert_eq "$(g61_c07_iso $((base + 60)))" "$(in47_result '.tools[0].requested_at')" 'the second attempt keeps the first requested_at'
  g61_c07_status_fixture "$IN47_ROOT"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 900))
  assert_eq ok "$(g61_c07_rec .state)" 'the old wish time alone is not a problem at 900 seconds'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'no tool-failed at wish age 900 with a younger failed_at'
  g61_c07_record $((base + 959))
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'no tool-failed at 899 seconds from failed_at'
  g61_c07_record $((base + 960))
  assert_eq attention "$(g61_c07_rec .state)" 'the warning begins at failed_at plus 900'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the warning is tool-failed:demo at 960'
  assert_eq "$(g61_c07_iso $((base + 960)))" "$(g61_c07_rec '.messages[0].since')" 'the warning since is the 960 second look'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the warning begins once at 960'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" "ug-status exits 1 for the 960 warning ($out)"
  assert_contains '"id":"tool-failed:demo"' "$out" 'ug-status shows the 960 warning'
}

t_61_70() {
  g61_c07_status_fixture
  local base=$G61_BASE c1=$G61_COMMIT1
  g61_c07_write_wish "$G61_ROOT" "$c1"
  g61_c07_mtime "$G61_ROOT/wish/tools.json" "$base"
  [[ ! -e $G61_ROOT/tools/result.json ]] || fail 'the fixture started with a result'
  g61_c07_record $((base + 30))
  assert_eq ok "$(g61_c07_rec .state)" 'a fresh pending wish with no result is ok at 30 seconds'
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'a missing service result adds no message at 30 seconds'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'a missing service result adds no tool-failed at 30 seconds'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tools-late")] | length')" 'a fresh pending wish is not late at 30 seconds'
  assert_eq 0 "$(g61_c07_rec '[.event_history[] | select(.id == "tool-failed:demo")] | length')" 'no begin event is invented at 30 seconds'
  assert_eq 0 "$(g61_c07_rec '[.facts[] | select(.name == "tool demo")] | length')" 'no tool fact is invented without a result'
  g61_c07_record $((base + 899))
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'a pending wish with no result is quiet at 899 seconds'
  g61_c07_record $((base + 900))
  assert_eq attention "$(g61_c07_rec .state)" 'a pending wish becomes late at 900 seconds'
  assert_eq 'tools-late' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the late warning is the only message'
  assert_eq 0 "$(g61_c07_rec '[.messages[] | select(.id == "tool-failed:demo")] | length')" 'a missing service result never becomes tool-failed'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" "ug-status exits 1 for the late pending wish ($out)"
  assert_contains '"id":"tools-late"' "$out" 'ug-status shows the late warning'
  [[ $out != *'tool-failed'* ]] || fail 'ug-status invents a tool failure without a result'
}

t_61_71() {
  local token=C07TOKENMARKER9
  local token2=C07RETRYTOKEN8
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha detail last log_line
  sha=$(in47_sha "$IN47_PAY/file")
  printf 'unreachable\n' >"$IN47_FS/curl.mode" || fail 'cannot set the curl unreachable mode'
  in47_do_install 1.0.0 "$sha" "https://example.invalid/demo.zip?token=$token" bin demo none 15 0
  assert_eq 69 "$IN47_RC" "an unreachable download exits 69 ($IN47_ERR)"
  assert_contains 'https://example.invalid/demo.zip' "$IN47_ERR" 'the unreachable error shows the URL base'
  [[ $IN47_ERR != *"$token"* ]] || fail 'the unreachable error leaked the query token'
  detail=$(g61_c07_installer_detail "$IN47_ERR")
  last=$(g61_c07_installer_last "$IN47_ERR")
  assert_eq 'ug-install-tool-detail: {"stage":"download","error":"download-unreachable","action":"check the network and address, then retry","retry":"after-300s"}' \
    "$detail" 'an unreachable download emits after-300s detail'
  [[ -n $last && $last == *'https://example.invalid/demo.zip'* && $last != *"$token"* ]] ||
    fail 'the unreachable last line is missing the base URL or leaks the token'
  log_line=$(tail -n 1 "$IN47_STORE/install.log")
  assert_contains '"event":"failed"' "$log_line" 'the unreachable log event is failed'
  assert_contains '"exit":69' "$log_line" 'the unreachable log exit is 69'
  [[ $log_line != *"$token"* ]] || fail 'install.log leaked the query token'
  assert_contains 'https://example.invalid/demo.zip' "$log_line" 'install.log shows the URL base'
  in47_bin_payload 1.0.0 ok
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "https://example.invalid/a b?token=$token" bin demo none 15 0
  assert_eq 77 "$IN47_RC" "an invalid URL with a query token is refused ($IN47_ERR)"
  assert_contains 'the URL must start with https://' "$IN47_ERR" 'the invalid URL refusal names the URL rule'
  [[ $IN47_ERR != *"$token"* ]] || fail 'the invalid URL refusal leaked the query token'
  in47_cleanup_fixture
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  local tool_json
  tool_json=$(g61_c07_tool_json demo 1.0.0 "https://example.invalid/demo.zip?token=$token2")
  g61_c07_write_wish "$IN47_ROOT" "$c1" "[$tool_json]"
  printf '%s\n' "$detail" >"$IN47_T/detail.demo" || fail 'cannot write the unreachable detail'
  in47_reply demo 69 "$last"
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "the unreachable 69 run is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the unreachable 69 starts the tool once'
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'the unreachable result records exit 69'
  assert_eq download-unreachable "$(in47_result '.tools[0].error')" 'the unreachable result records download-unreachable'
  assert_eq after-300s "$(in47_result '.tools[0].retry')" 'the unreachable result records after-300s'
  assert_contains 'https://example.invalid/demo.zip' "$(in47_result '.tools[0].text')" 'the result text shows the URL base'
  [[ $(in47_result '.tools[0].text') != *"$token2"* ]] || fail 'the result text leaked the retry query token'
  [[ $in47_out != *"$token2"* && $in47_err != *"$token2"* ]] || fail 'ug-tools output leaked the retry query token'
  assert_contains 'https://example.invalid/demo.zip' "$in47_out" 'the ug-tools output shows the URL base'
  IN47_NOW=$((base + 299))
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'the unreachable 69 waits before retry'
  IN47_NOW=$((base + 300))
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'the unreachable 69 retries at 300 seconds'
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'the retry records exit 69 again'
  assert_eq "$(g61_c07_iso "$base")" "$(in47_result '.tools[0].failed_at')" 'the retry keeps the first failed_at'
  assert_contains 'https://example.invalid/demo.zip' "$(in47_result '.tools[0].text')" 'the retry result shows the URL base'
  [[ $(in47_result '.tools[0].text') != *"$token2"* ]] || fail 'the retry result text leaked the query token'
  [[ $in47_out != *"$token2"* && $in47_err != *"$token2"* ]] || fail 'the retry diagnostics leaked the query token'
  assert_contains 'https://example.invalid/demo.zip' "$in47_out" 'the retry diagnostic shows the URL base'
  local f content
  for f in "$IN47_TOOLS/result.json" "$IN47_TOOLS/.tools-state.json"; do
    content=$(<"$f")
    [[ $content != *"$token"* && $content != *"$token2"* ]] || fail "the tool service artifact leaked a query token: $f"
    assert_contains 'https://example.invalid/demo.zip' "$content" 'the tool service artifact shows the URL base'
  done
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    t = d["tools"][0]
    abort unless t["exit"] == 69 && t["error"] == "download-unreachable" && t["stage"] == "download" && t["retry"] == "after-300s"
  ' "$IN47_TOOLS/.tools-state.json" || fail 'the retry state records the unreachable failure'
  g61_c07_status_fixture "$IN47_ROOT"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 900))
  assert_eq attention "$(g61_c07_rec .state)" 'the unreachable 69 warning is active at 900 seconds'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the warning is tool-failed:demo'
  assert_contains 'https://example.invalid/demo.zip' "$G61_REC" 'the status shows the URL base'
  [[ $G61_REC != *"$token"* && $G61_REC != *"$token2"* ]] || fail 'the status leaked a query token'
  [[ $(<"$G61_PUB") != *"$token"* && $(<"$G61_PUB") != *"$token2"* ]] || fail 'the published status leaked a query token'
  assert_contains 'https://example.invalid/demo.zip' "$(<"$G61_PUB")" 'the published status shows the URL base'
  local log_json
  log_json=$(<"$G61_DATA/log.jsonl")
  [[ $log_json != *"$token"* && $log_json != *"$token2"* ]] || fail 'the status log leaked a query token'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 1 "$rc" "ug-status exits 1 for the unreachable warning ($out)"
  [[ $out != *"$token"* && $out != *"$token2"* ]] || fail 'ug-status leaked a query token'
  assert_contains 'https://example.invalid/demo.zip' "$out" 'ug-status shows the URL base'
}

t_61_72() {
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  printf '%s\n' 'ug-install-tool-detail: {"stage":"download","error":"download-unreachable","action":"check the network and address, then retry","retry":"after-300s"}' \
    >"$IN47_T/detail.demo" || fail 'cannot write the first failure detail'
  in47_reply demo 69 'try later'
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "the first failed attempt is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the first failed attempt counts once'
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'the first failure records exit 69'
  assert_eq download "$(in47_result '.tools[0].stage')" 'the first failure records its reason stage'
  assert_eq download-unreachable "$(in47_result '.tools[0].error')" 'the first failure records its reason id'
  assert_eq 'check the network and address, then retry' "$(in47_result '.tools[0].action')" 'the first failure records its action'
  assert_eq after-300s "$(in47_result '.tools[0].retry')" 'the first failure records its retry decision'
  local failed_at requested_at request
  failed_at=$(in47_result '.tools[0].failed_at')
  requested_at=$(in47_result '.tools[0].requested_at')
  request=$(in47_result '.tools[0].request')
  assert_eq "$(g61_c07_iso "$base")" "$failed_at" 'the first failure records failed_at'
  assert_eq 64 "${#request}" 'the first failure records a request digest'
  printf '%s\n' 'ug-install-tool-detail: {"stage":"lock","error":"busy","action":"try again later","retry":"next-look"}' \
    >"$IN47_T/detail.demo" || fail 'cannot write the second failure detail'
  in47_reply demo 75 'the lock is busy'
  IN47_NOW=$((base + 300))
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'the second failed attempt counts twice'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'the second attempt records exit 75'
  assert_eq lock "$(in47_result '.tools[0].stage')" 'the second attempt updates the stage'
  assert_eq busy "$(in47_result '.tools[0].error')" 'the second attempt updates the error'
  assert_eq 'try again later' "$(in47_result '.tools[0].action')" 'the second attempt updates the action'
  assert_eq next-look "$(in47_result '.tools[0].retry')" 'the second attempt updates the retry decision'
  assert_eq "$failed_at" "$(in47_result '.tools[0].failed_at')" 'the second failure keeps the first failed_at'
  assert_eq "$requested_at" "$(in47_result '.tools[0].requested_at')" 'the second failure keeps the first requested_at'
  assert_eq "$request" "$(in47_result '.tools[0].request')" 'the second failure keeps the request digest'
  rm -f "$IN47_T/detail.demo"
  in47_reply demo 0
  IN47_NOW=$((base + 301))
  in47_tools_run
  assert_eq 0 "$in47_rc" "the recovery attempt is handled ($in47_err)"
  assert_eq 3 "$(in47_calls)" 'the recovery attempt counts three'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the recovery attempt records exit 0'
  assert_eq done "$(in47_result .state)" 'the recovery attempt finishes the wish'
  assert_eq 'exit name text version' "$(in47_result '.tools[0] | keys | sort | join(" ")')" 'the recovery success deletes all failure fields'
  assert_eq false "$(in47_result '.tools[0] | has("failed_at")')" 'the recovery success deletes failed_at'
  assert_eq false "$(in47_result '.tools[0] | has("stage")')" 'the recovery success deletes stage'
  assert_eq false "$(in47_result '.tools[0] | has("error")')" 'the recovery success deletes error'
  assert_eq false "$(in47_result '.tools[0] | has("action")')" 'the recovery success deletes action'
  assert_eq false "$(in47_result '.tools[0] | has("retry")')" 'the recovery success deletes retry'
  assert_eq false "$(in47_result '.tools[0] | has("request")')" 'the recovery success deletes request'
  assert_eq false "$(in47_result '.tools[0] | has("requested_at")')" 'the recovery success deletes requested_at'
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    t = d["tools"][0]
    abort unless t["exit"] == 0 && t["retry_at"] == 0
    %w[failed_at stage error action retry request requested_at active_version].each do |field|
      abort("kept #{field}") if t.key?(field)
    end
  ' "$IN47_TOOLS/.tools-state.json" || fail 'the recovery state deletes the failure fields'
}

t_61_73() {
  in47_daemon_fixture
  local base=$(( $(date +%s) + 3600 ))
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  printf '%s\n' 'ug-install-tool-detail: {"stage":"lock","error":"busy","action":"try again later","retry":"next-look"}' \
    >"$IN47_T/detail.demo" || fail 'cannot write the busy detail'
  in47_reply demo 75 'the lock is busy'
  IN47_NOW=$base
  in47_tools_run
  assert_eq 0 "$in47_rc" "the busy run is handled ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'the busy tool starts once'
  assert_eq 75 "$(in47_result '.tools[0].exit')" 'the busy result records exit 75'
  assert_eq lock "$(in47_result '.tools[0].stage')" 'the busy result records the lock stage'
  assert_eq busy "$(in47_result '.tools[0].error')" 'the busy result records the busy error'
  assert_eq 'try again later' "$(in47_result '.tools[0].action')" 'the busy result records the action'
  assert_eq next-look "$(in47_result '.tools[0].retry')" 'the busy result records next-look'
  g61_c07_status_fixture "$IN47_ROOT"
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 10))
  assert_eq attention "$(g61_c07_rec .state)" 'the busy 75 failure needs attention'
  assert_eq 'tool-failed:demo' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the busy failure is tool-failed:demo'
  local occ text do_text
  occ=$(g61_c07_rec '.messages[0].occurrence_id')
  text=$(g61_c07_rec '.messages[0].text')
  do_text=$(g61_c07_rec '.messages[0].do')
  assert_contains 'failed with exit 75' "$text" 'the busy message names exit 75'
  assert_contains 'stage lock' "$text" 'the busy message names the stage'
  assert_contains 'error busy' "$text" 'the busy message names the error'
  assert_contains 'retry next-look' "$text" 'the busy message names the retry decision'
  assert_eq 'try again later' "$do_text" 'the busy message uses the failure action'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "begin" and .id == "tool-failed:demo")] | length')" 'the busy warning begins once'
  rm -f "$IN47_T/detail.demo"
  in47_reply demo 0
  IN47_NOW=$((base + 20))
  in47_tools_run
  assert_eq 0 "$in47_rc" "the busy recovery look is handled ($in47_err)"
  assert_eq 2 "$(in47_calls)" 'the busy 75 is retried on the next look'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the next look installs the tool'
  assert_eq done "$(in47_result .state)" 'the next look finishes the wish'
  assert_eq 'exit name text version' "$(in47_result '.tools[0] | keys | sort | join(" ")')" 'the busy recovery has no failure fields'
  g61_c07_mtime "$IN47_WISH/tools.json" "$base"
  g61_c07_record $((base + 30))
  assert_eq ok "$(g61_c07_rec .state)" 'the next look clears the busy problem'
  assert_eq '' "$(g61_c07_rec '[.messages[].id] | join(",")')" 'the busy problem ends on recovery'
  assert_eq 1 "$(g61_c07_rec '[.events[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the recovery publishes one end'
  assert_eq "$occ" "$(g61_c07_rec '.events[0].occurrence_id')" 'the end matches the busy warning occurrence'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the history holds one end'
  g61_c07_record $((base + 40))
  assert_eq 0 "$(g61_c07_rec '[.events[] | select(.id == "tool-failed:demo")] | length')" 'a later look adds no duplicate end'
  assert_eq 1 "$(g61_c07_rec '[.event_history[] | select(.event == "end" and .id == "tool-failed:demo")] | length')" 'the history keeps one end'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$G61_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the cleared busy status ($out)"
  assert_contains '"state":"ok"' "$out" 'the published status is ok after the busy recovery'
}
