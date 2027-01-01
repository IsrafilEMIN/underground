# shellcheck shell=bash

g62A_service() {
  IN47_T=$1
  IN47_ROOT=$2
  IN47_TOOLS=$IN47_ROOT/tools
  IN47_WISH=$IN47_ROOT/wish
  IN47_NOW=1000000
}

g62A_fixture() {
  in47_installer_fixture
  g62A_service "$IN47_FS" "$IN47_CORE"
  g62A_dir=$IN47_STORE/demo
  g62A_home=$IN47_FS/home
  g62A_history=$g62A_home/.local/state/ug-data/demo/sessions/history
  mkdir -m 700 "$IN47_ROOT/owner" || fail 'create the private owner directory'
  mkdir -m 755 "$IN47_WISH" || fail 'create the wish directory'
  mkdir -p "${g62A_history%/*}" || fail 'create the consumer session directory'
  cat >"$IN47_PAY/file" <<EOF
#!/bin/sh
case \$1 in
  --version)
    printf '%s\n' "\$0" >>'$IN47_FS/started'
    printf 'demo 2.0.0\n'
    ;;
  append) printf '%s\n' "\$2" >>"\$HOME/.local/state/ug-data/demo/sessions/history" ;;
  open) exec /bin/cat "\$HOME/.local/state/ug-data/demo/sessions/history" ;;
  *) exit 2 ;;
esac
EOF
  chmod 755 "$IN47_PAY/file" || fail 'make the session program executable'
  g62A_sha=$(in47_sha "$IN47_PAY/file") || fail 'hash the session release'
  in47_do_install 2.0.0 "$g62A_sha"
  assert_eq 0 "$IN47_RC" "install the pinned session release ($IN47_ERR)"
  assert_eq 2.0.0 "$(readlink "$g62A_dir/current")" 'the session release is active'
  assert_eq "$g62A_sha" "$(in47_sha "$g62A_dir/current/demo")" 'current uses the pinned bytes'
}

g62A_consumer() {
  HOME=$g62A_home "$g62A_dir/current/demo" "$@"
}

g62A_apply() {
  local state=$1 expected=${2:-0} tools commit
  case $state in
    active) commit=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ;;
    archived) commit=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ;;
    omitted) commit=cccccccccccccccccccccccccccccccccccccccc ;;
  esac
  if [[ $state == omitted ]]; then
    tools='[]'
  else
    tools=$(in47_tool demo 2.0.0 | /usr/bin/jq -c --arg state "$state" --arg sha "$g62A_sha" \
      '[. + {state:$state,sha256:$sha}]') || fail 'build the exact tool selection'
  fi
  if [[ -L $IN47_ROOT/config/current ]]; then
    mkdir -p "$IN47_ROOT/owner/places" || fail 'create the selection directory'
    printf '{"format":1,"tools":%s}\n' "$tools" >"$IN47_ROOT/owner/places/$C08_COMMIT.json" || fail 'write the owner selection'
    chmod 600 "$IN47_ROOT/owner/places/$C08_COMMIT.json" || fail 'protect the owner selection'
  fi
  in47_write_wish "$commit" "$tools"
  in47_tools_run
  assert_eq 0 "$in47_rc" "process the $state wish ($in47_err)"
  assert_eq "$commit" "$(in47_result .commit)" 'the service published the requested commit'
  assert_eq done "$(in47_result .state)" "the $state wish completed"
  if [[ $state == omitted ]]; then
    assert_eq 0 "$(in47_result '.tools | length')" 'omission requests no work'
  else
    assert_eq "$expected" "$(in47_result '.tools[0].exit')" "$state tool result ($in47_out)"
  fi
}

g62A_archive() {
  g62A_apply archived
  assert_eq archived "$(in47_result '.tools[0].text')" 'the service reports the archive'
  [[ ! -e $g62A_dir/current && ! -L $g62A_dir/current ]] || fail 'archive left the managed link'
  assert_eq 700 "$(ug_mode "$g62A_dir")" 'the archive closes direct access'
  assert_eq 600 "$(ug_mode "$g62A_dir/.lifecycle.json")" 'the archive marker is private'
  assert_eq 'archived:2.0.0' "$(/usr/bin/jq -r '.state + ":" + .version' "$g62A_dir/.lifecycle.json")" 'the marker identifies the archived version'
}

g62A_restore() {
  : >"$IN47_FS/started"
  g62A_apply active
  [[ -s $IN47_FS/started ]] || fail 'the stored release did not pass through the start test'
  assert_eq 755 "$(ug_mode "$g62A_dir")" 'reactivation restores access'
  [[ ! -e $g62A_dir/.lifecycle.json && ! -L $g62A_dir/.lifecycle.json ]] || fail 'reactivation left the archive marker'
  assert_eq 2.0.0 "$(readlink "$g62A_dir/current")" 'reactivation selects the archived version'
  assert_eq "$g62A_sha" "$(in47_sha "$g62A_dir/current/demo")" 'reactivation returns the same verified bytes'
}

# Use the installed release as the recovery candidate, retaining its installer manifest.
g62A_accepted() {
  c08_fixture
  g62A_fixture
  mv "$C08_ROOT/config" "$IN47_ROOT/" || fail 'bring the recovery configuration into the install'
  chmod u+w "$C08_ROOT/tools/demo/1.0.0" || fail 'cannot prepare the previous version for the move'
  mv "$C08_ROOT/tools/demo/1.0.0" "$g62A_dir/" || fail 'bring in the previous version'
  chmod 555 "$g62A_dir/1.0.0" || fail 'protect the previous version'
  rm -f "$g62A_dir/current" && ln -s 1.0.0 "$g62A_dir/current" || fail 'start from the previous release'
  C08_ROOT=$IN47_ROOT
  g62A_home=$C08_HOME
  g62A_history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local action digest
  for action in prepare protect try; do
    c08_run "$action" --tool demo --version 2.0.0 --json
    assert_eq 0 "$C08_RC" "$action the installed session release ($C08_OUT)"
  done
  digest=$(c08_state '.tools.demo.pending.trial_digest') || fail 'read the trial digest'
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept the session release ($C08_OUT)"
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recovery accepts the installed release'
  assert_eq 'schema two' "$(g62A_consumer open)" 'the consumer opens the accepted session'
  g62A_pair=$(c08_pair_path 1.0.0) || fail 'the previous recovery pair is missing'
  assert_eq 'schema one' "$(<"$g62A_pair/data/.local/state/ug-data/demo/sessions/history")" 'the pair contains the original session'
  g62A_pair_before=$(tree_digest "$g62A_pair") || fail 'read the protected pair'
}

t_62_8() {
  g62A_fixture
  [[ $(<"$IN47_FS/started") == "$IN47_STORE"/.stage.*/copy/demo ]] || fail 'start test did not use the protected staged copy'
  assert_eq 555 "$(ug_mode "$g62A_dir/current/demo")" 'the active program is read-only and executable'
  printf 'first turn\n' >"$g62A_history" || fail 'seed the existing session'
  assert_eq 'first turn' "$(g62A_consumer open)" 'the activated consumer opens existing history'
  g62A_consumer append 'second turn' || fail 'the consumer cannot append a turn'
  assert_eq $'first turn\nsecond turn' "$(<"$g62A_history")" 'the new turn reached the original session'
  assert_eq $'first turn\nsecond turn' "$(g62A_consumer open)" 'another consumer process reopens both turns'
  in47_cleanup_fixture
}

t_62_9() {
  g62A_fixture
  g62A_consumer append 'private session' || fail 'write the live session'
  local data program
  data=$(tree_digest "$g62A_home")
  program=$(tree_digest "$g62A_dir/2.0.0")
  g62A_archive
  assert_eq "$data" "$(tree_digest "$g62A_home")" 'archiving preserves the session tree'
  assert_eq "$program" "$(tree_digest "$g62A_dir/2.0.0")" 'archiving preserves the release tree'
  g62A_restore
  assert_eq 'private session' "$(g62A_consumer open)" 'the archived session is usable again'
  in47_cleanup_fixture
}

t_62_10() {
  g62A_accepted
  g62A_apply active
  local before state data
  before=$(tree_digest "$g62A_dir")
  state=$(in47_sha "$C08_ROOT/recovery/state.json")
  data=$(in47_sha "$g62A_history")
  g62A_apply omitted
  assert_eq "$before" "$(tree_digest "$g62A_dir")" 'omission keeps both releases and current'
  assert_eq 755 "$(ug_mode "$g62A_dir")" 'omission preserves access'
  assert_eq "$data" "$(in47_sha "$g62A_history")" 'omission keeps the live session bytes'
  assert_eq "$state" "$(in47_sha "$C08_ROOT/recovery/state.json")" 'omission keeps the recovery record'
  assert_eq "$g62A_pair_before" "$(tree_digest "$g62A_pair")" 'omission keeps the protected pair'
  assert_eq 'schema two' "$(g62A_consumer open)" 'the omitted consumer still reads the live session'
  in47_cleanup_fixture
}

t_62_11() {
  ct_sync_fixture
  local dir=$CT_ROOT/tools/gh wish=$CT_ROOT/wish/tools.json history=$CT_DIR/home/.local/state/ug-data/gh/sessions/history
  local before old_wish CP_DATA=$CT_ROOT/owner CP_OUT=$CT_DIR/preview.json
  printf 'places: [{from: item.txt}]\n' >"$CT_REPO/places.yml"
  printf 'keep\n' >"$CT_REPO/item.txt"
  ct_tools_yml "$CT_REPO/tools.yml" 2.0
  ct_publish active
  ct_sync_run
  assert_eq 0 "$CT_RC" "deliver the active selection ($CT_OUT)"
  mkdir -p "$dir/1.0" "$dir/2.0" "${history%/*}" || fail 'create the releases and live session'
  printf 'previous\n' >"$dir/1.0/gh"
  printf 'active\n' >"$dir/2.0/gh"
  chmod 755 "$CT_ROOT/tools" "$dir"
  chmod 555 "$dir/1.0/gh" "$dir/2.0/gh" "$dir/1.0" "$dir/2.0"
  ln -s 2.0 "$dir/current" || fail 'select the active release'
  printf 'turn one\n' >"$history"
  printf 'unrelated\n' >"$CT_ROOT/tools/sentinel"
  before=$(tree_digest "$dir")
  old_wish=$(<"$wish")
  ct_tools_yml "$CT_REPO/tools.yml" 2.0 $'    state: absent\n'
  ct_publish absent
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "preview the removal ($CT_OUT)"
  printf '%s\n' "$CT_OUT" >"$CP_OUT" || fail 'save the exact removal plan'
  /usr/bin/jq -e '.tools[] | select(.name=="gh" and .action=="removed" and .data=="retained" and .rollback=="removed")' "$CP_OUT" >/dev/null || fail "preview must distinguish retained data from lost rollback versions: $CT_OUT"
  /usr/bin/jq -e '.withdrawal | (.removals | index("tool:gh") != null) and (.plan_id | length > 0)' "$CP_OUT" >/dev/null || fail 'preview lacks a tool removal plan'
  ct_sync_run
  assert_eq 2 "$CT_RC" "reject removal without owner confirmation ($CT_OUT)"
  assert_contains 'confirm the removal' "$CT_OUT" 'the refusal requires confirmation'
  assert_contains 'previewed plan id' "$CT_OUT" 'the refusal names the previewed plan'
  assert_eq "$old_wish" "$(<"$wish")" 'the unapproved plan does not publish a removal'
  assert_eq "$before" "$(tree_digest "$dir")" 'both releases survive preview and refusal'
  cp_save_approval
  ct_sync_run
  assert_eq 0 "$CT_RC" "deliver the approved removal ($CT_OUT)"
  assert_eq absent "$(/usr/bin/jq -r '.tools[0].state' "$wish")" 'the approved wish requests removal'
  [[ ! -e $CP_DATA/withdrawal-approval.json ]] || fail 'the approval was not consumed'
  g62A_service "$CT_DIR" "$CT_ROOT"
  in47_tools_run
  assert_eq 0 "$in47_rc" "process the approved wish ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" "remove the approved tool ($in47_out)"
  assert_eq removed "$(in47_result '.tools[0].text')" 'the service reports removal'
  [[ ! -e $dir && ! -L $dir ]] || fail 'the managed tool and its rollback releases were not removed'
  assert_eq 'turn one' "$(<"$history")" 'external session data survives removal'
  assert_eq unrelated "$(<"$CT_ROOT/tools/sentinel")" 'the unrelated sibling survives removal'
}

t_62_12() {
  g62A_accepted
  local data
  data=$(in47_sha "$g62A_history")
  g62A_archive
  g62A_restore
  assert_eq "$data" "$(in47_sha "$g62A_history")" 'the restored release keeps the accepted session bytes'
  assert_eq "$g62A_pair_before" "$(tree_digest "$g62A_pair")" 'reactivation leaves the previous pair intact'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify the restored program and accepted data ($C08_OUT)"
  assert_eq 'schema two' "$(g62A_consumer open)" 'the restored release reopens the pre-archive session'
  g62A_consumer append 'next turn' || fail 'continue the restored session'
  assert_eq $'schema two\nnext turn' "$(g62A_consumer open)" 'the restored session remains writable'
  in47_cleanup_fixture
}

t_62_28() {
  g62A_fixture
  g62A_consumer append 'keep me' || fail 'write the session before damage'
  g62A_archive
  local program=$g62A_dir/2.0.0/demo
  chmod 755 "$program" && printf '\n# changed bytes\n' >>"$program" && chmod 555 "$program" || fail 'alter archived bytes without changing the executable mode'
  : >"$IN47_FS/started"
  g62A_apply active 77
  assert_eq verify "$(in47_result '.tools[0].stage')" 'the archived release fails verification'
  assert_eq store-mismatch "$(in47_result '.tools[0].error')" 'the archived bytes fail the manifest check'
  assert_eq 'reinstall the exact release' "$(in47_result '.tools[0].action')" 'the refusal gives the recovery action'
  [[ ! -s $IN47_FS/started ]] || fail 'the modified archive ran its start test'
  [[ ! -e $g62A_dir/current && ! -L $g62A_dir/current ]] || fail 'the modified archive was activated'
  assert_eq 700 "$(ug_mode "$g62A_dir")" 'the modified archive stays closed'
  assert_eq archived "$(/usr/bin/jq -r .state "$g62A_dir/.lifecycle.json")" 'the archive marker survives refusal'
  assert_eq 'keep me' "$(<"$g62A_history")" 'verification failure preserves the session'
  in47_cleanup_fixture
}

t_62_51() {
  g62A_fixture
  local copy=$IN47_FS/outside-demo
  cp "$g62A_dir/current/demo" "$copy" || fail 'copy the active executable outside the store'
  [[ -x $copy && ! -L $copy && ! $copy -ef $g62A_dir/current/demo ]] || fail 'the outside executable is not an independent copy'
  g62A_consumer append 'before archive' || fail 'seed the session'
  g62A_archive
  assert_eq "$g62A_sha" "$(in47_sha "$copy")" 'the outside copy has not changed'
  HOME=$g62A_home "$copy" append 'after archive' || fail 'the existing copy cannot run after archive'
  assert_eq $'before archive\nafter archive' "$(HOME=$g62A_home "$copy" open)" 'the existing copy remains usable without current'
  in47_cleanup_fixture
}
g62C_tool() {
  local root=$1 name=$2 version=$3 body=$4
  local dir=$root/tools/$name
  mkdir -p "$dir/$version/bin" || fail "cannot make the $name tool folder"
  chmod 755 "$root/tools" "$dir" "$dir/$version" "$dir/$version/bin" ||
    fail "cannot protect the $name tool folders"
  printf '%s\n' "$body" >"$dir/$version/bin/$name" || fail "cannot write the $name tool program"
  chmod 755 "$dir/$version/bin/$name" || fail "cannot make the $name tool program executable"
  ln -s "$version" "$dir/current" || fail "cannot link the $name current entry"
}

t_62_13() {
  ct_sync_fixture
  local sha_a sha_b sha_c
  sha_a=$(ct_sha) || fail 'cannot compute the first digest'
  sha_b=$(printf '%064d' 0 | tr '0' 'b') || fail 'cannot compute the second digest'
  sha_c=$(printf '%064d' 0 | tr '0' 'c') || fail 'cannot compute the third digest'
  g62C_tool "$CT_ROOT" alpha 1.0 alpha-v1
  g62C_tool "$CT_ROOT" beta 1.0 beta-v1
  g62C_tool "$CT_ROOT" delta 1.0 delta-v1
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the initial tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.zip
    sha256: $sha_a
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.zip
    sha256: $sha_b
  - name: delta
    version: "1.0"
    url: https://example.invalid/delta-1.0.zip
    sha256: $sha_c
YAML
  cat >"$CT_REPO/places.yml" <<'YAML' || fail 'cannot write the initial places'
places:
  - from: settings.yml
    to: .config/settings.yml
    requires_tool: alpha
  - from: extra.yml
    to: .config/extra.yml
    requires_tool: alpha
  - from: beta.txt
    to: .config/beta.txt
    requires_tool: beta@1.0
  - from: delta.txt
    to: .config/delta.txt
    requires_tool: delta@1.0
YAML
  printf 'settings\n' >"$CT_REPO/settings.yml" || fail 'cannot write settings.yml'
  printf 'extra\n' >"$CT_REPO/extra.yml" || fail 'cannot write extra.yml'
  printf 'beta\n' >"$CT_REPO/beta.txt" || fail 'cannot write beta.txt'
  printf 'delta\n' >"$CT_REPO/delta.txt" || fail 'cannot write delta.txt'
  ct_publish initial
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial effective preview sync: $CT_OUT"
  local base wish_before
  base=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active commit'
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the changed tools list'
format: 1
tools:
  - name: alpha
    version: "2.0"
    url: https://example.invalid/alpha-2.0.zip
    sha256: $sha_a
  - name: gamma
    version: "2.0"
    url: https://example.invalid/gamma-2.0.zip
    sha256: $sha_b
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.zip
    sha256: $sha_b
    state: absent
YAML
  cat >"$CT_REPO/places.yml" <<'YAML' || fail 'cannot write the changed places'
places:
  - from: settings.yml
    to: .config/settings.yml
    requires_tool: alpha
  - from: extra.yml
    to: .config/extra.yml
    requires_tool: alpha
  - from: beta.txt
    to: .config/beta.txt
    requires_tool: beta@1.0
  - from: delta.txt
    to: .config/delta.txt
    requires_tool: delta@1.0
  - from: gamma.txt
    to: .config/gamma.txt
    requires_tool: gamma
YAML
  printf 'gamma\n' >"$CT_REPO/gamma.txt" || fail 'cannot write gamma.txt'
  ct_publish changed
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "effective change preview check: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
list = Array(d["tools"])
abort "expected four tool previews: #{d.inspect}" unless list.length == 4
by = {}
list.each { |t| by[t["name"]] = t }
a = by["alpha"]
abort "alpha preview wrong: #{a.inspect}" unless a &&
  a["action"] == "changed" && a["state"] == "active" &&
  a["old_version"] == "1.0" && a["requested_version"] == "2.0" &&
  a["data"] == "retained" && a["rollback"] == "retained" &&
  Array(a["dependents"]).include?("place:.config/settings.yml") &&
  Array(a["dependents"]).include?("place:.config/extra.yml")
g = by["gamma"]
abort "gamma preview wrong: #{g.inspect}" unless g &&
  g["action"] == "added" && g["state"] == "active" &&
  g["old_version"].nil? && g["requested_version"] == "2.0" &&
  g["data"] == "retained" && g["rollback"] == "retained" &&
  Array(g["dependents"]).include?("place:.config/gamma.txt")
r = by["beta"]
abort "beta preview wrong: #{r.inspect}" unless r &&
  r["action"] == "removed" && r["state"] == "absent" &&
  r["old_version"] == "1.0" && r["requested_version"] == "1.0" &&
  r["data"] == "retained" && r["rollback"] == "removed" &&
  Array(r["dependents"]).include?("place:.config/beta.txt")
o = by["delta"]
abort "delta preview wrong: #{o.inspect}" unless o &&
  o["action"] == "no longer requested" && o["state"].nil? &&
  o["old_version"] == "1.0" && o["requested_version"].nil? &&
  o["data"] == "retained" && o["rollback"] == "retained" &&
  Array(o["dependents"]).empty?
w = d["withdrawal"].is_a?(Hash) ? d["withdrawal"] : {}
abort "withdrawal missing beta removal: #{w.inspect}" unless Array(w["removals"]).include?("tool:beta")
abort "withdrawal missing beta consumer: #{w.inspect}" unless Array(w["dependents"]).include?("place:.config/beta.txt")
' "$CT_OUT" || fail 'the preview lists added, changed, requested, removed, data, rollback and consumers'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the effective preview keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the effective preview keeps the wish'
}

t_62_14() {
  ct_sync_fixture
  local sha
  sha=$(ct_sha) || fail 'cannot compute the digest'
  mkdir -p "$CT_ROOT/tools/alpha/1.0/bin" || fail 'cannot make the alpha tool folder'
  chmod 755 "$CT_ROOT/tools" "$CT_ROOT/tools/alpha" "$CT_ROOT/tools/alpha/1.0" \
    "$CT_ROOT/tools/alpha/1.0/bin" || fail 'cannot protect the alpha tool folders'
  printf 'alpha-v1\n' >"$CT_ROOT/tools/alpha/1.0/bin/app" || fail 'cannot write the alpha tool'
  chmod 755 "$CT_ROOT/tools/alpha/1.0/bin/app" || fail 'cannot make the alpha tool executable'
  ln -s 1.0 "$CT_ROOT/tools/alpha/current" || fail 'cannot link alpha current'
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the alpha tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    kind: bin
    url: https://example.invalid/shared-1.0.zip
    sha256: $sha
    program: bin/app
    strip: 0
    test: ["--version"]
    test_seconds: 15
YAML
  printf 'places:\n  - from: item.txt\n    to: .config/item.txt\n' >"$CT_REPO/places.yml" ||
    fail 'cannot write places.yml'
  printf 'one\n' >"$CT_REPO/item.txt" || fail 'cannot write item.txt'
  ct_publish alpha
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial swapped-name sync: $CT_OUT"
  local tool_before base wish_before
  tool_before=$(tree_digest "$CT_ROOT/tools/alpha")
  base=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active commit'
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the beta tools list'
format: 1
tools:
  - name: beta
    version: "1.0"
    kind: bin
    url: https://example.invalid/shared-1.0.zip
    sha256: $sha
    program: bin/app
    strip: 0
    test: ["--version"]
    test_seconds: 15
YAML
  printf 'two\n' >"$CT_REPO/item.txt" || fail 'cannot write the new item'
  ct_publish swapped
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "omitted and new preview check: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
list = Array(d["tools"])
abort "expected two tool previews: #{d.inspect}" unless list.length == 2
a = list.find { |t| t["name"] == "alpha" }
b = list.find { |t| t["name"] == "beta" }
abort "alpha omission wrong: #{a.inspect}" unless a &&
  a["action"] == "no longer requested" && a["state"].nil? &&
  a["old_version"] == "1.0" && a["requested_version"].nil? &&
  a["data"] == "retained" && a["rollback"] == "retained" &&
  Array(a["dependents"]).empty?
abort "beta addition wrong: #{b.inspect}" unless b &&
  b["action"] == "added" && b["state"] == "active" &&
  b["old_version"].nil? && b["requested_version"] == "1.0" &&
  b["data"] == "retained" && b["rollback"] == "retained"
' "$CT_OUT" || fail 'the preview shows the omitted alpha and added beta separately'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the swap preview keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the swap preview keeps the wish'
  ct_sync_run
  assert_eq 0 "$CT_RC" "omitted and new delivery: $CT_OUT"
  local next_commit
  next_commit=$(git -C "$CT_DIR/server.git" rev-parse next) || fail 'cannot read the new commit'
  [[ $next_commit != "$base" ]] || fail 'the swap delivery did not advance the commit'
  assert_eq "$next_commit" "$(readlink "$CT_ROOT/config/current")" 'the swap delivery uses the new commit'
  assert_eq two "$(<"$CT_ROOT/config/current/item.txt")" 'the swap delivery transfers the new config bytes'
  assert_eq "$tool_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the omitted alpha tool files and current link stay'
  assert_eq 1.0 "$(readlink "$CT_ROOT/tools/alpha/current")" 'the omitted alpha current still names its version'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
names = Array(d["tools"]).map { |t| t["name"] }
abort "wrong wish names: #{d.inspect}" unless d["format"] == 1 && names == ["beta"]
t = d["tools"][0]
abort "wrong beta wish: #{t.inspect}" unless t["version"] == "1.0" && t["sha256"] == ARGV[1] &&
  t["url"] == "https://example.invalid/shared-1.0.zip" && t["program"] == "bin/app" &&
  t["state"] == "active"
' "$CT_ROOT/wish/tools.json" "$sha" || fail 'the swap wish keeps only beta and drops the omitted alpha'
  [[ ! -e $CT_ROOT/owner/withdrawal-approval.json ]] || fail 'a swap is not a withdrawal needing approval'
}

t_62_16() {
  ct_sync_fixture
  local sha
  sha=$(ct_sha) || fail 'cannot compute the digest'
  g62C_tool "$CT_ROOT" alpha 1.0 alpha-v1
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the active tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.zip
    sha256: $sha
YAML
  printf 'places:\n  - from: settings.yml\n    to: .config/settings.yml\n' >"$CT_REPO/places.yml" ||
    fail 'cannot write places.yml'
  printf 'active settings\n' >"$CT_REPO/settings.yml" || fail 'cannot write settings.yml'
  ct_publish active
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial absent confirmation sync: $CT_OUT"
  local base wish_before tool_before
  base=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active commit'
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  tool_before=$(tree_digest "$CT_ROOT/tools/alpha")
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the absent tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    state: absent
YAML
  printf 'absent settings\n' >"$CT_REPO/settings.yml" || fail 'cannot write absent settings'
  ct_publish absent
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "absent confirmation preview check: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
t = Array(d["tools"]).find { |e| e["name"] == "alpha" }
abort "absent preview missing alpha: #{d.inspect}" unless t &&
  t["action"] == "removed" && t["state"] == "absent" &&
  t["old_version"] == "1.0" && t["requested_version"] == "1.0" &&
  t["data"] == "retained" && t["rollback"] == "removed"
w = d["withdrawal"].is_a?(Hash) ? d["withdrawal"] : {}
plan = w["plan_id"]
abort "absent preview missing removal or plan: #{w.inspect}" unless Array(w["removals"]).include?("tool:alpha") &&
  plan.is_a?(String) && plan.match?(/\A[0-9a-f]{64}\z/)
' "$CT_OUT" || fail 'the absent preview names the removal, impact and plan'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the absent preview keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the absent preview keeps the wish'
  local config_before places_before
  config_before=$(tree_digest "$CT_ROOT/config")
  places_before=$(tree_digest "$CT_ROOT/owner/places")
  ct_sync_run --json
  assert_eq 2 "$CT_RC" "an unconfirmed absent tool needs confirmation: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort "wrong confirmation code: #{d.inspect}" unless d["code"] == 2
abort "wrong confirmation id: #{d.inspect}" unless d["id"] == "confirmation"
abort "wrong confirmation text: #{d.inspect}" unless d["text"] == "confirm the removal"
abort "wrong confirmation action: #{d.inspect}" unless d["do"] == "confirm the removal with the previewed plan id"
' "$CT_OUT" || fail 'the unconfirmed absent refusal names confirmation and the removal action'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the unconfirmed absent keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the unconfirmed absent keeps the wish'
  assert_eq "$config_before" "$(tree_digest "$CT_ROOT/config")" 'the unconfirmed absent keeps the config store'
  assert_eq "$places_before" "$(tree_digest "$CT_ROOT/owner/places")" 'the unconfirmed absent keeps the owner selection'
  assert_eq "$tool_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the unconfirmed absent deletes no managed copies'
  [[ ! -e $CT_ROOT/owner/withdrawal-approval.json ]] || fail 'the unconfirmed absent wrote an approval'
}

t_62_17() {
  ct_sync_fixture
  local sha_a sha_b
  sha_a=$(ct_sha) || fail 'cannot compute the first digest'
  sha_b=$(printf '%064d' 0 | tr '0' 'b') || fail 'cannot compute the second digest'
  g62C_tool "$CT_ROOT" alpha 1.0 alpha-v1
  g62C_tool "$CT_ROOT" beta 1.0 beta-v1
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the pair tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.zip
    sha256: $sha_a
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.zip
    sha256: $sha_b
YAML
  cat >"$CT_REPO/places.yml" <<'YAML' || fail 'cannot write the dependent places'
places:
  - from: tool:beta/bin/beta
    to: .local/bin/beta
    requires_tool: alpha
  - from: settings.yml
    to: .config/settings.yml
    requires_tool: alpha
YAML
  printf 'settings\n' >"$CT_REPO/settings.yml" || fail 'cannot write settings.yml'
  ct_publish base
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial absent preview sync: $CT_OUT"
  local base
  base=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active commit'
  mkdir -p "$CT_ROOT/agent-home/.local/state/ug-data/alpha/sessions" \
    "$CT_ROOT/recovery/alpha/pair-1" || fail 'cannot make the tool data and recovery fixture'
  printf 'session bytes\n' >"$CT_ROOT/agent-home/.local/state/ug-data/alpha/sessions/s03" ||
    fail 'cannot write the session data'
  printf 'index bytes\n' >"$CT_ROOT/agent-home/.local/state/ug-data/alpha/index.db" ||
    fail 'cannot write the index data'
  printf 'accepted pair\n' >"$CT_ROOT/recovery/alpha/pair-1/pair.json" ||
    fail 'cannot write the recovery pair'
  local data_before recovery_before
  data_before=$(tree_digest "$CT_ROOT/agent-home/.local/state/ug-data/alpha")
  recovery_before=$(tree_digest "$CT_ROOT/recovery/alpha")
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the absent tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.zip
    sha256: $sha_a
    state: absent
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.zip
    sha256: $sha_b
YAML
  printf 'changed settings\n' >"$CT_REPO/settings.yml" || fail 'cannot write changed settings'
  ct_publish absent
  ct_sync_run --check --json
  assert_eq 0 "$CT_RC" "absent preview details check: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
list = Array(d["tools"])
a = list.find { |t| t["name"] == "alpha" }
abort "absent preview missing alpha: #{d.inspect}" unless a &&
  a["action"] == "removed" && a["state"] == "absent" &&
  a["old_version"] == "1.0" && a["requested_version"] == "1.0" &&
  a["data"] == "retained" && a["rollback"] == "removed"
deps = Array(a["dependents"])
abort "absent preview missing dependents: #{a.inspect}" unless deps.include?("place:.local/bin/beta") && deps.include?("place:.config/settings.yml")
b = list.find { |t| t["name"] == "beta" }
abort "absent preview changed beta: #{b.inspect}" unless b && b["action"] == "unchanged" &&
  b["data"] == "retained" && b["rollback"] == "retained"
w = d["withdrawal"].is_a?(Hash) ? d["withdrawal"] : {}
abort "absent preview missing withdrawal: #{w.inspect}" unless Array(w["removals"]).include?("tool:alpha")
wdeps = Array(w["dependents"])
abort "absent preview withdrawal missing dependents: #{w.inspect}" unless wdeps.include?("place:.local/bin/beta") && wdeps.include?("place:.config/settings.yml")
' "$CT_OUT" || fail 'the absent preview shows dependents, retained data, rollback loss and removals'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the absent preview keeps the active delivery'
  assert_eq "$data_before" "$(tree_digest "$CT_ROOT/agent-home/.local/state/ug-data/alpha")" 'the absent preview keeps the session data'
  assert_eq "$recovery_before" "$(tree_digest "$CT_ROOT/recovery/alpha")" 'the absent preview keeps the recovery pair'
}

t_62_20() {
  ct_sync_fixture
  local sha
  sha=$(ct_sha) || fail 'cannot compute the digest'
  g62C_tool "$CT_ROOT" alpha 1.0 alpha-v1
  mkdir -p "$CT_ROOT/agent-home/.local/state/ug-data/alpha" || fail 'cannot make protected data folder'
  printf 'protected session\n' >"$CT_ROOT/agent-home/.local/state/ug-data/alpha/session.db" ||
    fail 'cannot write protected data'
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the active tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.zip
    sha256: $sha
YAML
  printf 'places:\n  - from: item.txt\n    to: .config/item.txt\n' >"$CT_REPO/places.yml" ||
    fail 'cannot write places.yml'
  printf 'one\n' >"$CT_REPO/item.txt" || fail 'cannot write item.txt'
  ct_publish base
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial missing tools sync: $CT_OUT"
  local base wish_before tool_before
  base=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the active commit'
  wish_before=$(<"$CT_ROOT/wish/tools.json")
  tool_before=$(tree_digest "$CT_ROOT/tools/alpha")
  rm "$CT_REPO/tools.yml" || fail 'cannot remove tools.yml'
  printf 'two\n' >"$CT_REPO/item.txt" || fail 'cannot write the second item'
  ct_publish deleted
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "a deleted tools.yml is refused: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort "deleted tools.yml error wrong: #{d.inspect}" unless d["code"] == 78 &&
  d["id"] == "tools-missing" && d["text"] == "missing tools.yml" &&
  d["do"] == "restore tools.yml"
' "$CT_OUT" || fail 'deleted tools.yml is refused as missing, not as a withdrawal'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the missing tools refusal keeps the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the missing tools refusal keeps the wish'
  assert_eq one "$(<"$CT_ROOT/config/current/item.txt")" 'the missing tools refusal delivers no new content'
  printf 'format: 1\ntools:\n  - name: alpha\n    version: "1.0"\n    url: https://example.invalid/alpha-1.0.zip\n    sha256: aaaa\n' >"$CT_REPO/tools.yml" ||
    fail 'cannot write the truncated tools.yml'
  printf 'three\n' >"$CT_REPO/item.txt" || fail 'cannot write the third item'
  ct_publish truncated-entry
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "a truncated tools.yml entry is refused: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort "truncated tools.yml error wrong: #{d.inspect}" unless d["code"] == 78 &&
  d["id"] == "tools-invalid" &&
  d["text"].to_s.include?("tools.yml") &&
  d["do"] == "correct tools.yml and push it again"
abort "truncated tools.yml called missing: #{d.inspect}" if d["text"] == "missing tools.yml" || d["do"].to_s.include?("restore tools.yml")
' "$CT_OUT" || fail 'a truncated tools.yml is tools-invalid, not missing or a withdrawal'
  printf 'format: 1\ntools: [' >"$CT_REPO/tools.yml" || fail 'cannot write the malformed tools.yml'
  printf 'four\n' >"$CT_REPO/item.txt" || fail 'cannot write the fourth item'
  ct_publish truncated-yaml
  ct_sync_run --json
  assert_eq 78 "$CT_RC" "a syntactically truncated tools.yml is refused: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort "malformed tools.yml error wrong: #{d.inspect}" unless d["code"] == 78 &&
  d["id"] == "tools-invalid" &&
  d["text"].to_s.include?("tools.yml") &&
  d["do"] == "correct tools.yml and push it again"
' "$CT_OUT" || fail 'a syntactically truncated tools.yml is tools-invalid'
  assert_eq "$base" "$(readlink "$CT_ROOT/config/current")" 'the truncated refusals keep the active delivery'
  assert_eq "$wish_before" "$(<"$CT_ROOT/wish/tools.json")" 'the truncated refusals keep the wish'
  assert_eq one "$(<"$CT_ROOT/config/current/item.txt")" 'the truncated refusals deliver no new content'
  assert_eq "$tool_before" "$(tree_digest "$CT_ROOT/tools/alpha")" 'the missing and truncated refusals keep the tool files'
  assert_eq 'protected session' "$(<"$CT_ROOT/agent-home/.local/state/ug-data/alpha/session.db")" \
    'the missing and truncated refusals keep protected data'
}

t_62_21() {
  ct_sync_fixture
  local sha_a sha_b
  sha_a=$(ct_sha) || fail 'cannot compute the first digest'
  sha_b=$(printf '%064d' 0 | tr '0' 'b') || fail 'cannot compute the second digest'
  g62C_tool "$CT_ROOT" alpha 1.0 alpha-v1
  g62C_tool "$CT_ROOT" beta 1.0 beta-v1
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the initial pair tools list'
format: 1
tools:
  - name: alpha
    version: "1.0"
    url: https://example.invalid/alpha-1.0.zip
    sha256: $sha_a
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.zip
    sha256: $sha_b
YAML
  printf 'places:\n  - from: tool:beta/bin/beta\n    to: .local/bin/beta\n    requires_tool: alpha\n' >"$CT_REPO/places.yml" ||
    fail 'cannot write the dependent pair places'
  ct_publish pair-v1
  ct_sync_run
  assert_eq 0 "$CT_RC" "initial dependent pair sync: $CT_OUT"
  local first
  first=$(git -C "$CT_DIR/server.git" rev-parse next) || fail 'cannot read the first commit'
  assert_eq "$first" "$(readlink "$CT_ROOT/config/current")" 'the initial pair uses the real commit'
  assert_eq beta-v1 "$(<"$CT_ROOT/config/current/tool/beta/bin/beta")" 'the initial beta is placed through current'
  assert_eq alpha-v1 "$(<"$CT_ROOT/tools/alpha/current/bin/alpha")" 'the initial alpha current is 1.0'
  mkdir -p "$CT_ROOT/tools/alpha/2.0/bin" || fail 'cannot stage alpha 2.0'
  chmod 755 "$CT_ROOT/tools/alpha/2.0" "$CT_ROOT/tools/alpha/2.0/bin" || fail 'cannot protect the staged alpha'
  printf 'alpha-v2-staged\n' >"$CT_ROOT/tools/alpha/2.0/bin/alpha" || fail 'cannot write the staged alpha'
  chmod 755 "$CT_ROOT/tools/alpha/2.0/bin/alpha" || fail 'cannot make the staged alpha executable'
  assert_eq 1.0 "$(readlink "$CT_ROOT/tools/alpha/current")" 'alpha 2.0 is staged and not current'
  cat >"$CT_REPO/tools.yml" <<YAML || fail 'cannot write the upgraded pair tools list'
format: 1
tools:
  - name: alpha
    version: "2.0"
    url: https://example.invalid/alpha-2.0.zip
    sha256: $sha_a
  - name: beta
    version: "1.0"
    url: https://example.invalid/beta-1.0.zip
    sha256: $sha_b
YAML
  ct_publish pair-v2
  local second
  second=$(git -C "$CT_DIR/server.git" rev-parse next) || fail 'cannot read the second commit'
  ct_sync_run --json
  assert_eq 0 "$CT_RC" "held dependent pair sync: $CT_OUT"
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort "the beta dependent was not held: #{d.inspect}" unless Array(d["placed"]).empty? &&
  Array(d["held"]) == [".local/bin/beta"]
' "$CT_OUT" || fail 'the dependent beta is held while alpha 2.0 is not ready'
  local gen
  gen=$(readlink "$CT_ROOT/config/current") || fail 'cannot read the held generation'
  [[ $gen =~ ^[0-9a-f]{64}$ && $gen != "$second" ]] ||
    fail 'the held pair uses a guarded generation instead of the real commit'
  assert_eq "$second" "$(/usr/bin/ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["real_commit"]' "$CT_ROOT/owner/places/$gen.json")" \
    'the held pair manifest records the real commit'
  assert_eq beta-v1 "$(<"$CT_ROOT/config/current/tool/beta/bin/beta")" \
    'the reader sees the previous beta content through config current'
  assert_eq alpha-v1 "$(<"$CT_ROOT/tools/alpha/current/bin/alpha")" \
    'the reader sees the previous alpha content through the tool current link'
  assert_eq 1.0 "$(readlink "$CT_ROOT/tools/alpha/current")" 'alpha 2.0 remains staged and not current'
  assert_eq alpha-v2-staged "$(<"$CT_ROOT/tools/alpha/2.0/bin/alpha")" 'the staged alpha 2.0 bytes stay unactivated'
  local pair
  pair=$(/usr/bin/ruby -e 'print [File.read(ARGV[0]), File.read(ARGV[1])].map(&:strip).join("|")' \
    "$CT_ROOT/config/current/tool/beta/bin/beta" "$CT_ROOT/tools/alpha/current/bin/alpha") ||
    fail 'cannot read the matched pair through current'
  assert_eq 'beta-v1|alpha-v1' "$pair" 'the reader sees the previous matched pair without mixing versions'
}
g62D1_offline_setup() {
  local base=$1 shim=$1/offline-shim core=$1/offline-core log=$1/offline-helper.log
  mkdir -p "$shim" || fail 'cannot make the offline helper folder'
  : >"$log" || fail 'cannot write the offline helper log'
  local tool
  for tool in git curl wget ssh; do
    cat >"$shim/$tool" <<SH || fail 'cannot write the offline helper shim'
#!/bin/sh
printf '%s %s\n' "\${0##*/}" "\$*" >> "$log"
exit 127
SH
    chmod 755 "$shim/$tool" || fail 'cannot protect the offline helper shim'
  done
  cp -R "$UG_REPO_ROOT/core" "$core" || fail 'cannot copy core for the offline check'
  /usr/bin/ruby - "$core/bin/ug-recover" "$shim" <<'RUBY' || fail 'cannot patch the offline recovery launcher'
path, shim = ARGV
src = File.read(path)
old = 'PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH'
abort 'launcher PATH export not found' unless src.include?(old)
src = src.sub(old, "PATH=#{shim}:/usr/bin:/bin:/usr/sbin:/sbin; export PATH")
old = 'exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty /usr/bin/ruby "$lib" "$@"'
abort 'launcher exec PATH not found' unless src.include?(old)
src = src.sub(old, "exec /usr/bin/env -i PATH=#{shim}:/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty /usr/bin/ruby \"$lib\" \"$@\"")
File.write(path, src)
RUBY
  printf '(version 1)\n(allow default)\n(deny network*)\n' >"$base/offline-network.sb" ||
    fail 'cannot write the offline network profile'
  G62D1_OFFLINE_CORE=$core
  G62D1_OFFLINE_LOG=$log
  G62D1_OFFLINE_PROFILE=$base/offline-network.sb
}

g62D1_offline_run() {
  C08_RC=0
  if [[ $(/usr/bin/uname -s 2>/dev/null) == Darwin && -x /usr/bin/sandbox-exec ]]; then
    C08_OUT=$(/usr/bin/sandbox-exec -f "$G62D1_OFFLINE_PROFILE" \
      "$G62D1_OFFLINE_CORE/bin/ug-recover" "$@" --root "$C08_ROOT" --test-mode --home "$C08_HOME" 2>&1) || C08_RC=$?
  else
    C08_OUT=$("$G62D1_OFFLINE_CORE/bin/ug-recover" "$@" --root "$C08_ROOT" --test-mode --home "$C08_HOME" 2>&1) || C08_RC=$?
  fi
}

g62D1_write_consumer_tool() {
  local version=$1 dir=$C08_ROOT/tools/demo/$1
  rm -f "$dir/demo" || fail 'cannot replace the consumer tool program'
  cat >"$dir/demo" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'demo $version\n'; exit 0; fi
d="\$HOME/.local/state/ug-data/demo/sessions"
if [ "\$1" = "--reopen" ]; then
  [ -f "\$d/history" ] || exit 21
  [ -f "\$d/settings.yml" ] || exit 22
  [ "\$(/bin/cat "\$d/history")" = "turn 1" ] || exit 23
  /usr/bin/grep -q 'theme: dark' "\$d/settings.yml" || exit 24
  /usr/bin/grep -q '# keep my edit' "\$d/settings.yml" || exit 25
  printf 'session=%s\n' "\$(/bin/cat "\$d/history")"
  exit 0
fi
printf 'ran demo\n'
EOF
  chmod 555 "$dir/demo" || fail 'cannot protect the consumer tool program'
  chmod 555 "$dir" || fail 'cannot protect the consumer tool folder'
}

g62D1_write_native_trial() {
  local path=$1
  rm -f "$path" || fail 'cannot replace the native trial check'
  cat >"$path" <<'SH'
#!/bin/sh
d="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions"
[ -f "$d/history" ] || exit 5
[ "$(/bin/cat "$d/history")" = "turn 1" ] || exit 5
/usr/bin/grep -q 'theme: dark' "$d/settings.yml" || exit 6
printf 'schema two\n' >"$d/history"
printf '# trial edit\ntheme: trial\n' >"$d/settings.yml"
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 7
SH
  chmod 555 "$path" || fail 'cannot make the native trial check executable'
}

g62D1_write_sv_tool() {
  local version=$1 dir=$C08_ROOT/tools/demo/$1
  cat >"$dir/demo" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'demo $version\n'; exit 0; fi
if [ "\$1" = "--config" ] && [ -n "\$2" ]; then cfg="\$2"; else cfg="\$HOME/settings-good.json"; fi
[ -f "\$HOME/history" ] || exit 21
[ -f "\$cfg" ] || exit 22
/bin/cat "\$HOME/history" || exit 23
/bin/cat "\$cfg" || exit 24
if /usr/bin/grep -q 'evil' "\$cfg" 2>/dev/null; then
  printf 'started\n' > "\$HOME/program-ran" || exit 25
  /bin/sh "\$HOME/plugins/evil.rb" || exit 26
  /bin/sh "\$HOME/plugins/libevil.dylib" || exit 27
fi
exit 0
EOF
  chmod 555 "$dir/demo" || fail 'cannot protect the service recovery program'
  chmod 555 "$dir" || fail 'cannot protect the service recovery version'
}

g62D1_sv_recovery_fixture() {
  local saved_tmp=${TMPDIR:-} tmp_base=${TMPDIR:-/tmp}
  TMPDIR=$(cd "$tmp_base" && pwd -P) || fail 'cannot resolve the test temporary folder'
  sv_runner_fixture
  if [[ -n $saved_tmp ]]; then
    TMPDIR=$saved_tmp
  else
    unset TMPDIR
  fi
  export SV_AS=agent
  SV_WRITABLE='{"state":[".local/state/ug-data/demo/sessions"],"cache":[],"writes":[]}'
  export SV_WRITABLE
  C08_ROOT=$SV_ROOT
  C08_HOME=$SV_AGENT_HOME
  C08_BASE=$SV_T
  local sessions=$SV_AGENT_HOME/.local/state/ug-data/demo/sessions
  mkdir -p "$SV_ROOT/tools/demo/1.0.0" "$SV_ROOT/tools/demo/2.0.0" "$sessions/plugins" ||
    fail 'cannot make the service recovery fixture'
  chmod 755 "$SV_ROOT/tools" "$SV_ROOT/tools/demo" "$SV_ROOT/tools/demo/1.0.0" \
    "$SV_ROOT/tools/demo/2.0.0" "$SV_AGENT_HOME/.local" "$SV_AGENT_HOME/.local/state" \
    "$SV_AGENT_HOME/.local/state/ug-data" "$SV_AGENT_HOME/.local/state/ug-data/demo" \
    "$sessions/plugins" || fail 'cannot set service recovery folder modes'
  chmod 700 "$sessions" || fail 'cannot set the narrow session mode'
  g62D1_write_sv_tool 1.0.0
  g62D1_write_sv_tool 2.0.0
  ln -s 1.0.0 "$SV_ROOT/tools/demo/current" || fail 'cannot link the recovery release'
  printf 'turn 1\n' >"$sessions/history" || fail 'cannot write the recovery session'
  printf '{"theme":"dark"}\n' >"$sessions/settings-good.json" ||
    fail 'cannot write the good native settings'
  printf '{"plugins":["%s/plugins/evil.rb"]}\n' "$sessions" >"$sessions/settings-plugin.json" ||
    fail 'cannot write the plugin settings'
  printf '{"native_addons":["%s/plugins/libevil.dylib"]}\n' "$sessions" >"$sessions/settings-addon.json" ||
    fail 'cannot write the addon settings'
  printf '#!/bin/sh\nprintf "plugin ran\\n" > "$HOME/plugin-ran"\n' >"$sessions/plugins/evil.rb" ||
    fail 'cannot write the fake plugin'
  printf '#!/bin/sh\nprintf "addon ran\\n" > "$HOME/addon-ran"\n' >"$sessions/plugins/libevil.dylib" ||
    fail 'cannot write the fake native addon'
  chmod 644 "$sessions/history" "$sessions/settings-good.json" "$sessions/settings-plugin.json" \
    "$sessions/settings-addon.json" "$sessions/plugins/evil.rb" "$sessions/plugins/libevil.dylib" ||
    fail 'cannot set the service recovery file modes'
  printf 'state:\n  - .local/state/ug-data/demo/sessions\nrecovery:\n  trial:\n    demo: trial.sh\n' \
    >"$SV_STORE/$SV_COMMIT/places.yml" || fail 'cannot write the recovery places'
  chmod 444 "$SV_STORE/$SV_COMMIT/places.yml" || fail 'cannot protect the recovery places'
  cat >"$SV_STORE/$SV_COMMIT/trial.sh" <<'SH' || fail 'cannot write the service recovery trial'
#!/bin/sh
d="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions"
[ "$(/bin/cat "$d/history")" = "turn 1" ] || exit 5
printf 'turn 1\nturn 2\n' >"$d/history" || exit 6
printf '{"theme":"trial"}\n' >"$d/settings-good.json" || exit 7
"$UG_TRIAL_PROGRAM" --version | /usr/bin/grep -q "demo $UG_TRIAL_VERSION" || exit 8
SH
  chmod 555 "$SV_STORE/$SV_COMMIT/trial.sh" || fail 'cannot protect the service recovery trial'
}

t_62_25() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the offline revert runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the offline revert runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the offline revert runs ($C08_OUT)"
  assert_eq 'schema one' "$(<"$live")" 'the trial leaves production data on the accepted release'
  g62D1_offline_setup "$C08_BASE"
  g62D1_offline_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the local owner revert works offline without git ($C08_OUT)"
  assert_contains '"stage":"reverted"' "$C08_OUT" 'the offline revert reports reverted'
  assert_eq 'schema one' "$(<"$live")" 'the offline revert restores the protected data'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the offline revert restores the protected release'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the offline revert records the accepted pair'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the offline revert holds the rejected selection'
  [[ ! -s $G62D1_OFFLINE_LOG ]] || fail "the offline revert called git or a download helper: $(<"$G62D1_OFFLINE_LOG")"
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the offline revert ($C08_OUT)"
}

t_62_26() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history pair pair_data
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the corrupt pair refusal runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the corrupt pair refusal runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the corrupt pair refusal runs ($C08_OUT)"
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair is missing for the corrupt refusal'
  pair_data=$pair/data/.local/state/ug-data/demo/sessions/history
  [[ -f $pair_data ]] || fail 'the protected pair session file is missing'
  chmod 600 "$pair_data" || fail 'cannot make the protected session file writable'
  printf 'schema tampered\n' >"$pair_data" || fail 'cannot tamper with the protected session file'
  chmod 400 "$pair_data" || fail 'cannot protect the tampered session file'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "a corrupt pair refuses the revert before starting the restore ($C08_OUT)"
  assert_contains 'snapshot verification' "$C08_OUT" 'the corrupt pair refusal names snapshot verification'
  assert_contains 'does not match its manifest' "$C08_OUT" 'the corrupt pair refusal names the manifest mismatch'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the corrupt pair refusal keeps the trial release active'
  assert_eq 'schema one' "$(<"$live")" 'the prior session stays readable after the corrupt pair refusal'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/1.0.0/demo" --version)" 'the prior release stays runnable after the refusal'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the corrupt pair refusal keeps the trial pending'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the corrupt pair refusal records the restoring block'
  [[ -d $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the corrupt pair refusal leaves the trial copy unstarted'
  chmod 600 "$pair_data" || fail 'cannot reopen the protected session file'
  printf 'schema one\n' >"$pair_data" || fail 'cannot restore the protected session file'
  chmod 400 "$pair_data" || fail 'cannot reseal the protected session file'
  chmod 600 "$pair/pair.json" || fail 'cannot make the protected pair manifest writable'
  printf '{"format":1}\n' >"$pair/pair.json" || fail 'cannot corrupt the protected pair manifest'
  chmod 400 "$pair/pair.json" || fail 'cannot protect the corrupt pair manifest'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "a corrupt pair manifest refuses the revert ($C08_OUT)"
  assert_contains 'snapshot verification' "$C08_OUT" 'the corrupt manifest refusal names snapshot verification'
  assert_contains 'manifest is incomplete' "$C08_OUT" 'the corrupt manifest refusal names the incomplete manifest'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the corrupt manifest refusal keeps the trial release active'
  assert_eq 'schema one' "$(<"$live")" 'the prior session stays readable after the manifest refusal'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the corrupt manifest refusal keeps the trial pending'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the corrupt manifest refusal records the restoring block'
  c08_run recover --tool demo --json
  assert_eq 77 "$C08_RC" "recover refuses the corrupt pair manifest ($C08_OUT)"
  assert_contains 'manifest is incomplete' "$C08_OUT" 'recover names the incomplete manifest'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refused recover keeps the trial release active'
  assert_eq 'schema one' "$(<"$live")" 'the refused recover keeps the prior session readable'
}

t_62_27() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history failed digest
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the binary-only swap runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the binary-only swap runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the binary-only swap runs ($C08_OUT)"
  ln -sfn 1.0.0 "$C08_ROOT/tools/demo/current" || fail 'cannot swap only the program link'
  printf 'schema two\n' >"$live" || fail 'cannot write incompatible live trial data'
  chmod 644 "$live" || fail 'cannot set the incompatible live data mode'
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "revert with a binary-only swap and incompatible data is refused ($C08_OUT)"
  assert_contains 'data mismatch' "$C08_OUT" 'the incompatible revert refusal names data mismatch'
  assert_contains 'keep starts blocked' "$C08_OUT" 'the incompatible revert refusal keeps starts blocked'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refused revert leaves the swapped binary link in place'
  assert_eq 'schema two' "$(<"$live")" 'the refused revert leaves incompatible live data untouched'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the refused revert keeps the trial pending'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the refused revert records the restoring block'
  assert_eq true "$(c08_meta '.tools.demo.blocked')" 'the metadata reports the blocked rollback'
  failed=$(c08_failed_path 2.0.0) || fail 'the refused rollback preserves the trial copy'
  assert_eq 'schema two' "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" \
    'the preserved trial copy stays separate from live data'
  c08_fixture
  live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before accept B runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before accept B runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try before accept B runs ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept B before the binary-only swap ($C08_OUT)"
  assert_eq 'schema two' "$(<"$live")" 'accept B promotes the trial data'
  ln -sfn 1.0.0 "$C08_ROOT/tools/demo/current" || fail 'cannot perform the binary-only program swap'
  c08_run verify --tool demo --json
  assert_eq 77 "$C08_RC" "verify refuses a binary-only program swap ($C08_OUT)"
  assert_contains 'binary-only revert refused' "$C08_OUT" 'the binary-only refusal is named'
  assert_contains 'data mismatch: binary-only revert refused; the program and data do not match the accepted pair' \
    "$C08_OUT" 'the binary-only refusal names the program and data mismatch'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'verify leaves the swapped program link in place'
  assert_eq 'schema two' "$(<"$live")" 'verify leaves the trial-derived data intact'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'verify keeps the accepted release recorded'
}

t_62_39() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history config_before
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the unrelated config change runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the unrelated config change runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the unrelated config change runs ($C08_OUT)"
  mkdir -p "$C08_ROOT/config/$C08_COMMIT2" || fail 'cannot make the changed config commit'
  chmod 755 "$C08_ROOT/config/$C08_COMMIT2" || fail 'cannot set the changed config commit mode'
  printf 'state:\n  - .local/state/ug-data/demo/sessions\nrecovery:\n  trial:\n    demo: trial.sh\n' \
    >"$C08_ROOT/config/$C08_COMMIT2/places.yml" || fail 'cannot write the changed places'
  chmod 444 "$C08_ROOT/config/$C08_COMMIT2/places.yml" || fail 'cannot protect the changed places'
  cp "$C08_ROOT/config/$C08_COMMIT/trial.sh" "$C08_ROOT/config/$C08_COMMIT2/trial.sh" ||
    fail 'cannot copy the changed trial check'
  chmod 555 "$C08_ROOT/config/$C08_COMMIT2/trial.sh" || fail 'cannot protect the changed trial check'
  printf 'keep me\n' >"$C08_ROOT/config/$C08_COMMIT2/unrelated.txt" ||
    fail 'cannot write the unrelated config change'
  chmod 644 "$C08_ROOT/config/$C08_COMMIT2/unrelated.txt" || fail 'cannot set the unrelated config mode'
  ln -sfn "$C08_COMMIT2" "$C08_ROOT/config/current" || fail 'cannot switch to the changed config commit'
  config_before=$(tree_digest "$C08_ROOT/config")
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "rollback preserves the unrelated config change ($C08_OUT)"
  assert_eq "$C08_COMMIT2" "$(readlink "$C08_ROOT/config/current")" 'rollback keeps the newer config commit current'
  assert_eq 'keep me' "$(<"$C08_ROOT/config/$C08_COMMIT2/unrelated.txt")" 'rollback preserves the unrelated config file'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'rollback leaves the config store tree unchanged'
  assert_eq 'schema one' "$(<"$live")" 'rollback restores the protected data'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'rollback restores the protected release'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'rollback clears the pending trial'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the rollback with changed config ($C08_OUT)"
}

t_62_52() {
  c06_launch_fixture
  local state=$C06_STATE tool=$C06_TOOL release_before good evil
  cat >"$tool" <<'SH' || fail 'cannot write the pinned session program'
#!/bin/sh
if [ "$1" = "--version" ]; then printf 'alpha 1.0.0\n'; exit 0; fi
s="$HOME/settings.json"
if [ "$1" = "--config" ] && [ -n "$2" ]; then s="$2"; fi
[ -f "$s" ] || exit 21
/usr/bin/grep -q '"theme":"dark"' "$s" || exit 22
h="$HOME/history"
[ -f "$h" ] || exit 23
[ "$(/usr/bin/head -n 1 "$h")" = "turn 1" ] || exit 24
n=$(/usr/bin/wc -l < "$h")
n=${n// /}
printf 'turn %s\n' "$((n + 1))" >> "$h" || exit 25
printf 'home=%s path=%s\n' "$HOME" "$PATH"
if /usr/bin/grep -q 'evil' "$s" 2>/dev/null; then
  printf 'started\n' > "$HOME/program-ran" || exit 26
  [ -f "$HOME/evil.rb" ] && /bin/sh "$HOME/evil.rb"
fi
exit 0
SH
  chmod 555 "$C06_RELEASE/1.0.0/bin/alpha" "$C06_RELEASE/1.0.0/bin" "$C06_RELEASE/1.0.0" ||
    fail 'cannot protect the pinned session release'
  printf 'turn 1\n' >"$state/history" || fail 'cannot write the saved session turn'
  printf '{"theme":"dark"}\n' >"$state/settings.json" || fail 'cannot write the native setting'
  printf '#!/bin/sh\nprintf "evil ran\\n" > "$HOME/evil-ran"\n' >"$state/evil.rb" ||
    fail 'cannot write the fake plugin'
  chmod 644 "$state/history" "$state/settings.json" "$state/evil.rb" ||
    fail 'cannot set the pinned session file modes'
  good='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$tool"'","--config","'"$state"'/settings.json"],"paths":["'"$tool"'"],"enabled":true,"held":false}]'
  release_before=$(tree_digest "$C06_RELEASE")
  sv_runner_run "$good" ask
  assert_eq 0 "$SV_RUN_RC" "the pinned start reopens the saved turn ($(<"$SV_T/run.err"))"
  assert_eq "$(printf 'turn 1\nturn 2')" "$(<"$state/history")" 'the first start reopens and appends the saved turn'
  assert_contains "home=$state" "$(<"$SV_T/run.out")" 'the pinned start redirects HOME to the narrow state'
  assert_contains 'path=/usr/bin:/bin:/usr/sbin:/sbin' "$(<"$SV_T/run.out")" 'the pinned start uses the fixed code path'
  assert_eq '{"theme":"dark"}' "$(<"$state/settings.json")" 'the native setting survives the first start'
  sv_runner_run "$good" ask
  assert_eq 0 "$SV_RUN_RC" "the pinned restart after the saved turn succeeds ($(<"$SV_T/run.err"))"
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" "$(<"$state/history")" \
    'the restart reopens the saved turn and native setting'
  assert_eq '{"theme":"dark"}' "$(<"$state/settings.json")" 'the native setting survives the restart'
  assert_eq "$release_before" "$(tree_digest "$C06_RELEASE")" 'the pinned release hashes stay unchanged across restart'
  assert_eq 1.0.0 "$(readlink "$C06_RELEASE/current")" 'the pinned release stays current across restart'
  printf '{"theme":"dark","plugins":["%s/evil.rb"]}\n' "$state" >"$state/settings-evil.json" ||
    fail 'cannot write the untrusted native setting'
  chmod 644 "$state/settings-evil.json" || fail 'cannot set the untrusted setting mode'
  evil='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$tool"'","--config","'"$state"'/settings-evil.json"],"paths":["'"$tool"'"],"enabled":true,"held":false}]'
  sv_runner_run "$evil" ask
  assert_eq 77 "$SV_RUN_RC" "an untrusted plugin path in native settings refuses the start ($(<"$SV_T/run.err"))"
  assert_contains 'untrusted code search path' "$(<"$SV_T/run.err")" 'the pinned refusal names the code search path'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" "$(<"$state/history")" 'the refused start appends nothing'
  [[ ! -e $state/program-ran && ! -e $state/evil-ran ]] || fail 'the refused native setting still started the program or plugin'
  assert_eq "$release_before" "$(tree_digest "$C06_RELEASE")" 'the pinned release hashes stay unchanged after the refusal'
  assert_eq 1.0.0 "$(readlink "$C06_RELEASE/current")" 'the pinned release stays current after the refusal'
}

t_62_53() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local live=$sessions/history settings=$sessions/settings.yml expected_settings
  local version failed out
  for version in 1.0.0 2.0.0; do
    chmod 700 "$C08_ROOT/tools/demo/$version" "$C08_ROOT/tools/demo/$version/demo" ||
      fail "cannot reopen the tool version $version for rewriting"
    g62D1_write_consumer_tool "$version"
  done
  printf 'turn 1\n' >"$live" || fail 'cannot write the user session turn'
  chmod 644 "$live" || fail 'cannot set the session mode'
  cat >"$settings" <<'YAML' || fail 'cannot write the native settings'
# user comment
theme: dark
# keep my edit
YAML
  chmod 644 "$settings" || fail 'cannot set the native settings mode'
  expected_settings=$(<"$settings")
  g62D1_write_native_trial "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the native rollback runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the native rollback runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the native rollback runs ($C08_OUT)"
  assert_eq 'turn 1' "$(<"$live")" 'the native trial leaves production data on the accepted release'
  g62D1_offline_setup "$C08_BASE"
  g62D1_offline_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the offline rollback restores the release and narrow data ($C08_OUT)"
  assert_contains '"stage":"reverted"' "$C08_OUT" 'the offline native rollback reports reverted'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the offline native rollback restores the release'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the restored release is the accepted one'
  assert_eq 'turn 1' "$(<"$live")" 'the offline native rollback restores the prior session'
  assert_eq "$expected_settings" "$(<"$settings")" 'the offline native rollback restores the settings with user comments'
  failed=$(c08_failed_path 2.0.0) || fail 'the native rollback preserves the rejected trial copy'
  assert_eq 'schema two' "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" \
    'the rejected trial session stays separate'
  assert_eq "$(printf '# trial edit\ntheme: trial')" \
    "$(<"$failed/data/.local/state/ug-data/demo/sessions/settings.yml")" \
    'the rejected trial native settings stay separate'
  [[ ! -s $G62D1_OFFLINE_LOG ]] || fail "the offline native rollback called git or a download helper: $(<"$G62D1_OFFLINE_LOG")"
  out=$(HOME="$C08_HOME" "$C08_ROOT/tools/demo/current/demo" --reopen)
  assert_eq 'session=turn 1' "$out" 'the restored consumer reopens the prior session and native settings'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the offline native rollback ($C08_OUT)"
}

t_62_54() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local live=$sessions/history target=$C08_BASE/redirect-target pair failed target_before
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the redirected rollback runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the redirected rollback runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the redirected rollback runs ($C08_OUT)"
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair is missing for the redirected rollback'
  mv "$sessions" "$C08_BASE/sessions.real" || fail 'cannot move the live data folder'
  mkdir -p "$target" || fail 'cannot make the redirected data folder'
  chmod 755 "$target" || fail 'cannot set the redirected folder mode'
  printf 'precious\n' >"$target/precious" || fail 'cannot write the redirected data file'
  chmod 644 "$target/precious" || fail 'cannot set the redirected file mode'
  ln -s "$target" "$sessions" || fail 'cannot redirect the data folder'
  target_before=$(tree_digest "$target")
  c08_run revert --tool demo --json
  assert_eq 77 "$C08_RC" "rollback with a redirected data folder is refused ($C08_OUT)"
  assert_contains 'symlink in the data boundary' "$C08_OUT" 'the redirected rollback refusal names the symlink'
  assert_contains 'replace it with a real path' "$C08_OUT" 'the redirected rollback refusal gives the next step'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the redirected rollback keeps the trial release current'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the redirected rollback keeps the pending trial'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the redirected rollback records the restoring block'
  assert_eq "$target_before" "$(tree_digest "$target")" 'the redirected target stays unchanged'
  assert_eq 'precious' "$(<"$target/precious")" 'the redirected target file stays readable'
  assert_eq 'schema one' "$(<"$C08_BASE/sessions.real/history")" 'the original live data stays intact'
  failed=$(c08_failed_path 2.0.0) || fail 'the redirected rollback preserves the trial copy'
  assert_eq 'schema two' "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" \
    'the redirected rollback keeps the rejected trial data separate'
  c08_run recover --tool demo --json
  assert_eq 77 "$C08_RC" "recover with a redirected data folder is refused ($C08_OUT)"
  assert_contains 'symlink in the data boundary' "$C08_OUT" 'the redirected recover refusal names the symlink'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the redirected recover keeps the trial release current'
  assert_eq "$target_before" "$(tree_digest "$target")" 'the redirected recover leaves the target unchanged'
  rm -f "$sessions" || fail 'cannot remove the redirect link'
  mv "$C08_BASE/sessions.real" "$sessions" || fail 'cannot restore the real data folder'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover restores the pair once the data folder is real again ($C08_OUT)"
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the recovered rollback restores the release'
  assert_eq 'schema one' "$(<"$live")" 'the recovered rollback restores the data'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the recovered rollback clears the pending trial'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the recovered rollback holds the rejected selection'
  assert_eq "$target_before" "$(tree_digest "$target")" 'the recovered rollback leaves the redirect target unchanged'
  assert_eq "$pair" "$(c08_pair_path 1.0.0)" 'the recovered rollback keeps the protected pair'
}

t_62_55() {
  g62D1_sv_recovery_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local tool=$SV_ROOT/tools/demo/current/demo
  local release_before good plugin addon envsvc
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare for the untrusted code path rollback runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect for the untrusted code path rollback runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try for the untrusted code path rollback runs ($C08_OUT)"
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the rollback before the untrusted code path reopen runs ($C08_OUT)"
  assert_eq 1.0.0 "$(readlink "$SV_ROOT/tools/demo/current")" 'the rollback restores the verified release'
  assert_eq 'turn 1' "$(<"$sessions/history")" 'the rollback restores the prior session'
  assert_eq '{"theme":"dark"}' "$(<"$sessions/settings-good.json")" 'the rollback restores the native settings'
  [[ -f $sessions/plugins/evil.rb && -f $sessions/plugins/libevil.dylib ]] ||
    fail 'the rollback restores the writable plugin and addon files'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the untrusted code path rollback ($C08_OUT)"
  release_before=$(tree_digest "$SV_ROOT/tools/demo")
  good='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$tool"'","--config","'"$sessions"'/settings-good.json"],"paths":["'"$tool"'"],"enabled":true,"held":false}]'
  plugin='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$tool"'","--config","'"$sessions"'/settings-plugin.json"],"paths":["'"$tool"'"],"enabled":true,"held":false}]'
  addon='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$tool"'","--config","'"$sessions"'/settings-addon.json"],"paths":["'"$tool"'"],"enabled":true,"held":false}]'
  envsvc='[{"name":"ask","as":"agent","when_kind":"on_call","allowed_args":[],"limit":30,"argv":["'"$tool"'","--config","'"$sessions"'/settings-good.json"],"paths":["'"$tool"'"],"env":{"PATH":"'"$sessions"'/plugins:/usr/bin:/bin"},"enabled":true,"held":false}]'
  sv_runner_run "$good" ask
  assert_eq 0 "$SV_RUN_RC" "the rolled back session reopens under the verified release ($(<"$SV_T/run.err"))"
  assert_contains 'turn 1' "$(<"$SV_T/run.out")" 'the rolled back consumer reads the prior session'
  assert_contains '{"theme":"dark"}' "$(<"$SV_T/run.out")" 'the rolled back consumer reads the native settings'
  [[ ! -e $sessions/program-ran && ! -e $sessions/plugin-ran && ! -e $sessions/addon-ran ]] ||
    fail 'the good reopen executed untrusted code'
  sv_runner_run "$plugin" ask
  assert_eq 77 "$SV_RUN_RC" "a writable fake plugin refuses the start ($(<"$SV_T/run.err"))"
  assert_contains 'untrusted code search path' "$(<"$SV_T/run.err")" 'the fake plugin refusal names the code search path'
  [[ ! -e $sessions/program-ran && ! -e $sessions/plugin-ran && ! -e $sessions/addon-ran ]] ||
    fail 'the refused plugin start executed code'
  sv_runner_run "$addon" ask
  assert_eq 77 "$SV_RUN_RC" "a writable fake native addon refuses the start ($(<"$SV_T/run.err"))"
  assert_contains 'untrusted code search path' "$(<"$SV_T/run.err")" 'the fake native addon refusal names the code search path'
  [[ ! -e $sessions/program-ran && ! -e $sessions/plugin-ran && ! -e $sessions/addon-ran ]] ||
    fail 'the refused native addon start executed code'
  sv_runner_run "$envsvc" ask
  assert_eq 77 "$SV_RUN_RC" "a writable PATH entry refuses the start ($(<"$SV_T/run.err"))"
  assert_contains 'untrusted code search path' "$(<"$SV_T/run.err")" 'the writable PATH refusal names the code search path'
  [[ ! -e $sessions/program-ran && ! -e $sessions/plugin-ran && ! -e $sessions/addon-ran ]] ||
    fail 'the refused environment start executed code'
  assert_eq "$release_before" "$(tree_digest "$SV_ROOT/tools/demo")" 'the release tree stays unchanged through the reopen checks'
  assert_eq 1.0.0 "$(readlink "$SV_ROOT/tools/demo/current")" 'the restored release stays current through the reopen checks'
  assert_eq 'turn 1' "$(<"$sessions/history")" 'the reopen checks leave the prior session unchanged'
}

t_62_57() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local shadow=$sessions/shadow marker=$C08_BASE/shadow-ran pair failed
  cat >"$shadow" <<EOF || fail 'cannot write the shadow executable'
#!/bin/sh
printf 'shadow ran\n' > "$marker"
exit 0
EOF
  chmod 555 "$shadow" || fail 'cannot make the shadow executable executable'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "an executable shadow refuses prepare ($C08_OUT)"
  assert_contains 'executable in data boundary' "$C08_OUT" 'the shadow prepare refusal is named'
  assert_contains '.local/state/ug-data/demo/sessions/shadow' "$C08_OUT" 'the shadow prepare refusal names the shadow'
  [[ ! -e $marker ]] || fail 'the shadow executable ran during the refused prepare'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the refusal wrote recovery state'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refused prepare keeps the accepted release active'
  rm -f "$shadow" || fail 'cannot remove the shadow executable'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs once the shadow is gone ($C08_OUT)"
  cat >"$shadow" <<EOF || fail 'cannot rewrite the shadow executable'
#!/bin/sh
printf 'shadow ran\n' > "$marker"
exit 0
EOF
  chmod 555 "$shadow" || fail 'cannot remake the shadow executable executable'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "the executable shadow refuses protect ($C08_OUT)"
  assert_contains 'executable in data boundary' "$C08_OUT" 'the shadow protect refusal is named'
  [[ ! -e $marker ]] || fail 'the shadow executable ran during the refused protect'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'the refused protect snapshots no pair'
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'the refused protect keeps the prepared stage'
  rm -f "$shadow" || fail 'cannot clear the shadow for the protect'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs once the shadow is gone ($C08_OUT)"
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair is missing for the shadow check'
  cat >"$shadow" <<EOF || fail 'cannot rewrite the shadow for the try'
#!/bin/sh
printf 'shadow ran\n' > "$marker"
exit 0
EOF
  chmod 555 "$shadow" || fail 'cannot remake the shadow executable for the try'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "the executable shadow refuses the trial start ($C08_OUT)"
  assert_contains 'executable in data boundary' "$C08_OUT" 'the shadow trial refusal is named'
  [[ ! -e $marker ]] || fail 'the shadow executable ran during the refused trial start'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refused trial start keeps the accepted release active'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.pending.version')" 'the refused trial start keeps the candidate'
  [[ $(c08_state '.tools.demo.pending.stage') != trial ]] || fail 'the refused trial start recorded a trial stage'
  [[ ! -e $pair/data/.local/state/ug-data/demo/sessions/shadow ]] ||
    fail 'the earlier clean pair snapshotted no shadow'
  rm -f "$shadow" || fail 'cannot clear the shadow for recovery'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recovery cleans the shadow-refused trial ($C08_OUT)"
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recovery keeps the accepted release active'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recovery clears the refused trial'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'recovery holds the refused candidate'
  assert_eq 'schema one' "$(<"$sessions/history")" 'recovery leaves the accepted session data'
  failed=$(c08_failed_path 2.0.0) || fail 'recovery preserves the shadow-refused trial work'
  assert_eq 'schema two' "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" \
    'the shadow-refused trial data stays separate'
  [[ ! -e $failed/data/.local/state/ug-data/demo/sessions/shadow ]] ||
    fail 'the failed trial copy captured no shadow executable'
  [[ ! -e $marker ]] || fail 'the shadow executable never ran'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the shadow refusal recovery ($C08_OUT)"
}
g62D2_set_places() {
  local places=$C08_ROOT/config/$C08_COMMIT/places.yml
  chmod 644 "$places" || fail 'cannot reopen places.yml'
  cat >"$places" || fail 'cannot write places.yml'
  chmod 444 "$places" || fail 'cannot protect places.yml'
}

t_62_29() {
  c08_fixture
  local places=$C08_ROOT/config/$C08_COMMIT/places.yml
  local plan=$C08_ROOT/config/$C08_COMMIT/plan.md
  local pair pair_json slot tool_digest data_digest pair_digest expected verified_at out
  mkdir -p "$C08_ROOT/tools/base/1.0.0" || fail 'cannot make the dependency tool folder'
  chmod 755 "$C08_ROOT/tools/base" "$C08_ROOT/tools/base/1.0.0" ||
    fail 'cannot set the dependency tool folder modes'
  printf '#!/bin/sh\nprintf "base 1.0.0\\n"\n' >"$C08_ROOT/tools/base/1.0.0/base" ||
    fail 'cannot write the dependency program'
  chmod 555 "$C08_ROOT/tools/base/1.0.0/base" || fail 'cannot protect the dependency program'
  ln -s 1.0.0 "$C08_ROOT/tools/base/current" || fail 'cannot link the dependency version'
  printf 'recovery plan for external demo state\n' >"$plan" || fail 'cannot write the external plan'
  chmod 444 "$plan" || fail 'cannot protect the external plan'
  g62D2_set_places <<'YAML'
state:
  - .local/state/ug-data/demo/sessions
recovery:
  trial:
    demo: trial.sh
  external:
    demo: plan.md
  dependencies:
    demo:
      - base
YAML
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery prepare runs with a dependency and plan ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "recovery protect runs with a dependency and plan ($C08_OUT)"
  slot=$(c08_state '.tools.demo.pending.from_pair')
  [[ -n $slot ]] || fail 'the protected pending record has no pair slot'
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair folder is missing'
  pair_json=$pair/pair.json
  [[ -f $pair_json ]] || fail 'the protected pair has no manifest'
  assert_eq 'access,config_commit,config_digest,data_digest,data_entries,dependencies,external_plan_digest,format,pair_digest,stateless,tool,tool_digest,tool_entries,verified_at,version' \
    "$(/usr/bin/jq -r 'keys | join(",")' "$pair_json")" 'the pair manifest has every required field'
  assert_eq 1 "$(/usr/bin/jq -r '.format' "$pair_json")" 'the pair manifest records format 1'
  assert_eq demo "$(/usr/bin/jq -r '.tool' "$pair_json")" 'the pair manifest names the tool'
  assert_eq 1.0.0 "$(/usr/bin/jq -r '.version' "$pair_json")" 'the pair manifest names the accepted version'
  assert_eq "$C08_COMMIT" "$(/usr/bin/jq -r '.config_commit' "$pair_json")" 'the pair manifest records the config commit'
  assert_eq "$(_ug_sha256 <"$places")" "$(/usr/bin/jq -r '.config_digest' "$pair_json")" \
    'the pair manifest records the config digest'
  assert_eq "$(_ug_sha256 <"$plan")" "$(/usr/bin/jq -r '.external_plan_digest' "$pair_json")" \
    'the pair manifest records the external plan digest'
  assert_eq base "$(/usr/bin/jq -r '.dependencies | join(",")' "$pair_json")" \
    'the pair manifest records the dependencies'
  assert_eq .local/state/ug-data/demo/sessions "$(/usr/bin/jq -r '.access.paths | join(",")' "$pair_json")" \
    'the pair manifest records the access paths'
  assert_eq "$(id -u)" "$(/usr/bin/jq -r '.access.account_uid' "$pair_json")" \
    'the pair manifest records the access account uid'
  assert_eq "$(id -g)" "$(/usr/bin/jq -r '.access.account_gid' "$pair_json")" \
    'the pair manifest records the access account gid'
  assert_eq demo "$(/usr/bin/jq -r '[.tool_entries[].path] | join(",")' "$pair_json")" \
    'the pair manifest records the tool entries'
  assert_eq '.local/state/ug-data/demo/sessions,.local/state/ug-data/demo/sessions/history' \
    "$(/usr/bin/jq -r '[.data_entries[].path] | join(",")' "$pair_json")" \
    'the pair manifest records the data entries'
  assert_eq false "$(/usr/bin/jq -r '.stateless' "$pair_json")" 'the pair manifest records the stateful flag'
  verified_at=$(/usr/bin/jq -r '.verified_at' "$pair_json")
  [[ $verified_at =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
    fail "the pair manifest verified_at is not a UTC timestamp: [$verified_at]"
  tool_digest=$(/usr/bin/jq -r '.tool_digest' "$pair_json")
  data_digest=$(/usr/bin/jq -r '.data_digest' "$pair_json")
  [[ $tool_digest =~ ^[0-9a-f]{64}$ ]] || fail "the tool digest is not a SHA-256: [$tool_digest]"
  [[ $data_digest =~ ^[0-9a-f]{64}$ ]] || fail "the data digest is not a SHA-256: [$data_digest]"
  expected=$(/usr/bin/ruby -rjson -rdigest - "$pair_json" <<'RUBY'
require 'json'
require 'digest'
record = JSON.parse(File.read(ARGV[0]))
fields = %w[tool version tool_digest data_digest config_commit dependencies external_plan_digest access tool_entries data_entries stateless]
puts Digest::SHA256.hexdigest(JSON.generate(fields.map { |key| record[key] }))
RUBY
) || fail 'cannot recompute the pair digest'
  pair_digest=$(/usr/bin/jq -r '.pair_digest' "$pair_json")
  assert_eq "$expected" "$pair_digest" 'the pair digest covers every recorded field'
  out=$(/usr/bin/ruby -rjson - "$UG_REPO_ROOT/core" "$C08_ROOT" "$C08_HOME" "$pair_json" "$slot" <<'RUBY'
require 'json'
require File.join(ARGV[0], 'lib', 'recovery')
record = JSON.parse(File.read(ARGV[3]))
rec = UG::Recovery.new(root: ARGV[1], test_mode: true, home: ARGV[2])
abort 'pair digest does not match the production record' unless record['pair_digest'] == rec.pair_digest_for(record)
abort 'tool digest does not match the production manifest' unless record['tool_digest'] == rec.digest_entries(record['tool_entries'])
abort 'data digest does not match the production manifest' unless record['data_digest'] == rec.digest_entries(record['data_entries'])
verified = rec.verify_pair!(ARGV[4], 'demo')
abort 'verify_pair! did not return the complete record' unless verified == record
puts 'ok'
RUBY
) || fail "the production pair verification failed: $out"
  assert_eq ok "$out" 'the production verify_pair! accepts the complete record'
  chmod 600 "$pair_json" || fail 'cannot make the pair manifest writable'
  /usr/bin/ruby -rjson -e '
    path = ARGV[0]
    data = JSON.parse(File.read(path))
    data["dependencies"] = ["base", "other"]
    File.write(path, JSON.generate(data))
  ' "$pair_json" || fail 'cannot tamper with the pair manifest'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "a tampered pair manifest refuses the trial ($C08_OUT)"
  assert_contains 'manifest digest does not match' "$C08_OUT" 'the tampered manifest names the digest mismatch'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the tampered manifest keeps the protected stage'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the tampered manifest keeps A current'
  assert_eq 'schema one' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" \
    'the tampered manifest leaves live data alone'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the refused trial wrote candidate trial data'
}

t_62_30() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local pair pair_json
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "protect before prepare is refused ($C08_OUT)"
  assert_contains 'prepare demo@2.0.0 first' "$C08_OUT" 'protect before prepare names prepare'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "try before prepare is refused ($C08_OUT)"
  assert_contains 'prepare and protect demo@2.0.0 first' "$C08_OUT" 'try before prepare names prepare and protect'
  g62D2_set_places <<'YAML'
state:
  - .local/state/ug-data/demo/sessions
recovery:
  trial:
    demo: trial.sh
  dependencies:
    demo:
      - base
YAML
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 1 "$C08_RC" "a missing dependency refuses prepare ($C08_OUT)"
  assert_contains 'dependency missing for demo: base is not installed' "$C08_OUT" \
    'the dependency refusal names the missing tool'
  assert_contains 'install the dependency and retry' "$C08_OUT" 'the dependency refusal gives the next step'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the dependency refusal wrote recovery state'
  [[ ! -e $C08_ROOT/recovery/staging/demo ]] || fail 'the dependency refusal staged the candidate'
  [[ ! -e $C08_ROOT/recovery/pairs/demo ]] || fail 'the dependency refusal wrote a pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the dependency refusal wrote trial data'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" \
    'the dependency refusal keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the dependency refusal leaves live data alone'
  g62D2_set_places <<'YAML'
state:
  - .local/state/ug-data/demo/sessions
recovery:
  trial:
    demo: trial.sh
YAML
  c08_run prepare --tool demo --version 2.0.0 --test-free-bytes 1 --json
  assert_eq 1 "$C08_RC" "too little free space refuses prepare ($C08_OUT)"
  assert_contains 'recovery space:' "$C08_OUT" 'the space refusal names recovery space'
  assert_contains 'free space and retry' "$C08_OUT" 'the space refusal gives the next step'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the space refusal wrote recovery state'
  [[ ! -e $C08_ROOT/recovery/staging/demo ]] || fail 'the space refusal staged the candidate'
  [[ ! -e $C08_ROOT/recovery/pairs/demo ]] || fail 'the space refusal wrote a pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the space refusal wrote trial data'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the space refusal keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the space refusal leaves live data alone'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs after the checks pass ($C08_OUT)"
  assert_contains '"stage":"prepared"' "$C08_OUT" 'prepare reports prepared'
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'prepare stores the prepared stage'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'prepare creates no snapshot pair before protect'
  [[ ! -e $C08_ROOT/trial ]] || fail 'prepare writes trial candidate data'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'prepare keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'prepare leaves live data alone'
  c08_run protect --tool demo --version 2.0.0 --test-free-bytes 1 --json
  assert_eq 1 "$C08_RC" "too little free space refuses protect ($C08_OUT)"
  assert_contains 'recovery space:' "$C08_OUT" 'the protect space refusal names recovery space'
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'the protect space refusal keeps the prepared stage'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'the protect space refusal writes no pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the protect space refusal writes trial data'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the protect space refusal keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the protect space refusal leaves live data alone'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "try before protect is refused ($C08_OUT)"
  assert_contains 'protect demo@2.0.0 before the trial' "$C08_OUT" 'try before protect names protect'
  assert_eq prepared "$(c08_state '.tools.demo.pending.stage')" 'try before protect keeps the prepared stage'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'try before protect writes no pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'try before protect writes trial data'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'try before protect keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'try before protect leaves live data alone'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs after prepare ($C08_OUT)"
  assert_contains '"stage":"protected"' "$C08_OUT" 'protect reports protected'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'protect stores the protected stage'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'protect writes the accepted pair'
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair folder is missing'
  pair_json=$pair/pair.json
  [[ ! -e $C08_ROOT/trial ]] || fail 'protect writes trial candidate data before the verified snapshot'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'protect keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'protect leaves live data alone'
  chmod 600 "$pair_json" || fail 'cannot make the pair manifest writable'
  /usr/bin/ruby -rjson -e '
    path = ARGV[0]
    data = JSON.parse(File.read(path))
    data["pair_digest"] = "0" * 64
    File.write(path, JSON.generate(data))
  ' "$pair_json" || fail 'cannot corrupt the pair manifest'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "try refuses an unverified snapshot before writing candidate data ($C08_OUT)"
  assert_contains 'manifest digest does not match' "$C08_OUT" 'the unverified snapshot names the digest mismatch'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the unverified snapshot keeps the protected stage'
  [[ ! -e $C08_ROOT/trial ]] || fail 'try wrote candidate trial data before the snapshot verified'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the unverified snapshot keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'the unverified snapshot leaves live data alone'
}

t_62_31() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local demo_data=$C08_HOME/.local/state/ug-data/demo
  local digest live_tree slot partial p out
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs before accepting B ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect runs before accepting B ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try runs before accepting B ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accepting B creates the older accepted pair ($C08_OUT)"
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'accept records B as accepted'
  assert_eq 'schema two' "$(<"$live")" 'accept promotes the B data'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the accepted upgrade keeps the A pair'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'no B pair exists before the next protect'
  mkdir -p "$C08_ROOT/tools/demo/3.0.0" || fail 'cannot make the C candidate folder'
  c08_write_tool 3.0.0
  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "prepare runs for C ($C08_OUT)"
  assert_contains '"stage":"prepared"' "$C08_OUT" 'prepare C reports prepared'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'prepare C keeps B accepted'
  live_tree=$(tree_digest "$demo_data")
  chmod 000 "$live" || fail 'cannot make the live history unreadable'
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 1 "$C08_RC" "an unreadable live file fails the snapshot ($C08_OUT)"
  assert_contains 'snapshot verification' "$C08_OUT" 'the failed snapshot is named'
  assert_eq protecting "$(c08_state '.tools.demo.pending.stage')" 'the failed snapshot keeps the protecting step'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.pending.version')" 'the failed snapshot keeps the pending selection'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the failed snapshot keeps B current'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the failed snapshot keeps the B program'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'the older pair stays recorded'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'the recorded older pair is A'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the failed snapshot keeps B accepted'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the older pair folder is kept'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'the failed snapshot leaves no new pair'
  partial=0
  for p in "$C08_ROOT/recovery/pairs/demo"/.partial-*; do
    [[ -d $p ]] && partial=1
  done
  assert_eq 0 "$partial" 'the failed snapshot removes the partial copy'
  chmod 644 "$live" || fail 'cannot restore the live history mode'
  assert_eq 'schema two' "$(<"$live")" 'the failed snapshot leaves live data intact'
  assert_eq "$live_tree" "$(tree_digest "$demo_data")" 'the failed snapshot leaves the live tree intact'
  slot=$(c08_state '.tools.demo.pairs[0].slot')
  [[ -n $slot ]] || fail 'the older pair has no slot'
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$C08_ROOT" "$C08_HOME" "$slot" <<'RUBY'
require File.join(ARGV[0], 'lib', 'recovery')
rec = UG::Recovery.new(root: ARGV[1], test_mode: true, home: ARGV[2])
record = rec.verify_pair!(ARGV[3], 'demo')
abort "unexpected pair version #{record['version']}" unless record['version'] == '1.0.0'
puts 'ok'
RUBY
) || fail "the older pair verification failed: $out"
  assert_eq ok "$out" 'the older pair still verifies after the failed snapshot'
  [[ ! -e $C08_ROOT/trial/demo/3.0.0 ]] || fail 'the failed snapshot wrote trial data for C'
}

t_62_32() {
  c08_fixture
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local notes=$C08_HOME/.local/state/ug-data/demo/notes.txt
  local config_before data_before
  printf 'outside the declared boundary\n' >"$notes" || fail 'cannot write the undeclared data file'
  chmod 644 "$notes" || fail 'cannot protect the undeclared data file'
  config_before=$(tree_digest "$C08_ROOT/config")
  data_before=$(tree_digest "$C08_HOME/.local/state/ug-data/demo")
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "an undeclared data file refuses the upgrade ($C08_OUT)"
  assert_contains 'unassigned state: .local/state/ug-data/demo/notes.txt is outside the declared data boundary' \
    "$C08_OUT" 'the refusal names the unassigned path'
  assert_contains 'declare the data boundary or remove the file' "$C08_OUT" 'the refusal gives the next step'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the unassigned state refusal wrote recovery state'
  [[ ! -e $C08_ROOT/recovery/staging/demo ]] || fail 'the unassigned state refusal staged the candidate'
  [[ ! -e $C08_ROOT/recovery/pairs/demo ]] || fail 'the unassigned state refusal wrote a pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the unassigned state refusal wrote trial data'
  [[ ! -e $C08_HOME/.local/state/ug-data/demo/.ug-writer.lock ]] ||
    fail 'the unassigned state refusal created a writer lock'
  assert_eq "$C08_COMMIT" "$(readlink "$C08_ROOT/config/current")" 'the refusal keeps the active config'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the refusal leaves the config tree unchanged'
  assert_eq "$data_before" "$(tree_digest "$C08_HOME/.local/state/ug-data/demo")" \
    'the refusal leaves the data tree unchanged'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refusal keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the refusal leaves live data alone'
  assert_eq 'outside the declared boundary' "$(<"$notes")" 'the refusal leaves the undeclared file intact'
}

t_62_33() {
  c08_fixture
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local config_before data_before
  g62D2_set_places <<'YAML'
state:
  - .local/state/ug-data/demo/sessions
recovery:
  trial:
    demo: trial.sh
  shared:
    - [demo, beta]
YAML
  config_before=$(tree_digest "$C08_ROOT/config")
  data_before=$(tree_digest "$C08_HOME/.local/state/ug-data/demo")
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "upgrading one shared-store consumer is refused ($C08_OUT)"
  assert_contains 'shared store: demo shares state with beta' "$C08_OUT" \
    'the shared store refusal names both consumers'
  assert_contains 'stop and recover all affected consumers together' "$C08_OUT" \
    'the shared store refusal names the joint recovery'
  assert_contains 'stop all consumers together' "$C08_OUT" 'the shared store refusal gives the next step'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the shared store refusal wrote recovery state'
  [[ ! -e $C08_ROOT/recovery/staging/demo ]] || fail 'the shared store refusal staged the candidate'
  [[ ! -e $C08_ROOT/recovery/pairs/demo ]] || fail 'the shared store refusal wrote a pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the shared store refusal wrote trial data'
  [[ ! -e $C08_HOME/.local/state/ug-data/demo/.ug-writer.lock ]] ||
    fail 'the shared store refusal created a writer lock'
  assert_eq "$C08_COMMIT" "$(readlink "$C08_ROOT/config/current")" 'the refusal keeps the active config'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the refusal leaves the config tree unchanged'
  assert_eq "$data_before" "$(tree_digest "$C08_HOME/.local/state/ug-data/demo")" \
    'the refusal leaves the data tree unchanged'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refusal keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the refusal leaves live data alone'
}

t_62_34() {
  c08_fixture
  local demo_data=$C08_HOME/.local/state/ug-data/demo
  local live=$demo_data/sessions/history
  local pair digest expected_empty live_before
  g62D2_set_places <<'YAML'
recovery:
  stateless:
    - demo
YAML
  live_before=$(tree_digest "$demo_data")
  expected_empty=$(/usr/bin/ruby -rjson -rdigest -e 'puts Digest::SHA256.hexdigest(JSON.generate([]))') ||
    fail 'cannot compute the empty data digest'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "stateless prepare runs ($C08_OUT)"
  assert_contains '"stage":"prepared"' "$C08_OUT" 'stateless prepare reports prepared'
  assert_eq true "$(c08_state '.tools.demo.accepted.stateless')" 'prepare records the accepted tool as stateless'
  assert_eq '' "$(c08_state '.tools.demo.accepted.access.paths | join(",")')" \
    'the stateless accepted record declares no data path'
  [[ ! -e $demo_data/.ug-writer.lock ]] || fail 'stateless prepare created a writer lock'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'stateless prepare keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'stateless prepare leaves live data alone'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "stateless protect runs ($C08_OUT)"
  assert_contains '"stage":"protected"' "$C08_OUT" 'stateless protect reports protected'
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'stateless protect stores the protected stage'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'stateless protect writes the accepted pair'
  pair=$(c08_pair_path 1.0.0) || fail 'the stateless protected pair folder is missing'
  assert_eq true "$(/usr/bin/jq -r '.stateless' "$pair/pair.json")" 'the pair manifest records stateless'
  assert_eq 0 "$(/usr/bin/jq -r '.data_entries | length' "$pair/pair.json")" \
    'the stateless pair manifest records no data entries'
  assert_eq "$expected_empty" "$(/usr/bin/jq -r '.data_digest' "$pair/pair.json")" \
    'the stateless pair records the empty data digest'
  assert_eq '' "$(/usr/bin/find "$pair/data" -mindepth 1)" 'the stateless pair copies no data'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'stateless protect keeps A active'
  assert_eq 'schema one' "$(<"$live")" 'stateless protect leaves live data alone'
  assert_eq "$live_before" "$(tree_digest "$demo_data")" 'stateless protect does not touch the data tree'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "stateless try runs ($C08_OUT)"
  assert_contains '"stage":"trial"' "$C08_OUT" 'stateless try reports trial'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'stateless try stores the trial stage'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'stateless try switches to B'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'stateless try runs the B program check'
  assert_eq '' "$(/usr/bin/find "$C08_ROOT/trial/demo/2.0.0/data" -mindepth 1)" \
    'the stateless trial copies no data'
  assert_eq 'schema one' "$(<"$live")" 'stateless try leaves live data alone'
  assert_eq "$live_before" "$(tree_digest "$demo_data")" 'stateless try does not touch the data tree'
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail "the stateless trial digest is not recorded: [$digest]"
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "stateless accept runs ($C08_OUT)"
  assert_contains '"stage":"accepted"' "$C08_OUT" 'stateless accept reports accepted'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'stateless accept clears the pending record'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'stateless accept records B accepted'
  assert_eq true "$(c08_state '.tools.demo.accepted.stateless')" 'stateless accept keeps the stateless flag'
  assert_eq "$expected_empty" "$(c08_state '.tools.demo.accepted.data_digest')" \
    'stateless accept records the empty data digest'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'stateless accept keeps B current'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'stateless accept keeps the B program'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'stateless accept keeps the preceding pair'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'stateless accept adds no new pair'
  assert_eq '' "$(/usr/bin/find "$pair/data" -mindepth 1)" 'stateless accept leaves the pair without data'
  assert_eq 'schema one' "$(<"$live")" 'the stateless upgrade leaves undeclared data alone'
  assert_eq "$live_before" "$(tree_digest "$demo_data")" 'the stateless upgrade does not touch the data tree'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes for the stateless upgrade ($C08_OUT)"
  assert_contains '"version":"2.0.0"' "$C08_OUT" 'verify reports the stateless version'
  assert_contains "\"data_digest\":\"$expected_empty\"" "$C08_OUT" 'verify reports the empty stateless data digest'
}

t_62_35() {
  c08_fixture
  local history=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local config_before data_before
  g62D2_set_places <<'YAML'
state:
  - .local/state/ug-data/demo/sessions
recovery:
  trial:
    demo: trial.sh
  external:
    demo:
YAML
  config_before=$(tree_digest "$C08_ROOT/config")
  data_before=$(tree_digest "$C08_HOME/.local/state/ug-data/demo")
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "external effects without a recovery plan refuse the upgrade ($C08_OUT)"
  assert_contains 'recovery plan required for demo: a local snapshot cannot undo external effects' \
    "$C08_OUT" 'the external refusal names the missing recovery plan'
  assert_contains 'provide a separate recovery plan' "$C08_OUT" 'the external refusal gives the next step'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the external refusal wrote recovery state'
  [[ ! -e $C08_ROOT/recovery/staging/demo ]] || fail 'the external refusal staged the candidate'
  [[ ! -e $C08_ROOT/recovery/pairs/demo ]] || fail 'the external refusal wrote a pair'
  [[ ! -e $C08_ROOT/trial ]] || fail 'the external refusal wrote trial data'
  [[ ! -e $C08_HOME/.local/state/ug-data/demo/.ug-writer.lock ]] ||
    fail 'the external refusal created a writer lock'
  assert_eq "$C08_COMMIT" "$(readlink "$C08_ROOT/config/current")" 'the refusal keeps the active config'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the refusal leaves the config tree unchanged'
  assert_eq "$data_before" "$(tree_digest "$C08_HOME/.local/state/ug-data/demo")" \
    'the refusal leaves the data tree unchanged'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refusal keeps A current'
  assert_eq 'schema one' "$(<"$history")" 'the refusal leaves live data alone'
}
g62D3_device() {
  local script=tests/proof-drivers/recovery-accounts.sh rc=0 test_id=test
  case $1 in
    C08.09) test_id=t_62_15 ;;
    C08.49) test_id=t_62_36 ;;
    C08.50) test_id=t_62_37 ;;
    C08.55) test_id=t_62_41 ;;
    C08.85) test_id=t_62_56 ;;
  esac
  [[ -x $UG_REPO_ROOT/$script ]] || fail "$script is not executable"
  /bin/bash -n "$UG_REPO_ROOT/$script" || fail "$script has invalid syntax"
  if [[ ${UG_C08_DEVICE_PROOF:-} == 1 && ${UG_C08_DISPOSABLE_MAC:-} == offline &&
        $EUID == 0 && $(uname -s) == Darwin &&
        -d /opt/underground/owner && -d /Library/Underground ]] &&
        /usr/bin/id -u underground >/dev/null 2>&1 && /usr/bin/id -u ugagent >/dev/null 2>&1; then
    "$UG_REPO_ROOT/$script" "$1" || rc=$?
    if [[ $rc == 77 ]]; then
      printf 'skip %s device proof (driver precondition not met); external proof trigger: sudo env UG_C08_DEVICE_PROOF=1 UG_C08_DISPOSABLE_MAC=offline %s %s\n' \
        "$test_id" "$script" "$1" >&2
      return 1
    fi
    assert_eq 0 "$rc" "$1 installed account proof"
    return 0
  fi
  printf 'skip %s device proof (precondition missing: requires root on an offline disposable Mac with matching installation, underground, ugagent and owner); external proof trigger: sudo env UG_C08_DEVICE_PROOF=1 UG_C08_DISPOSABLE_MAC=offline %s %s\n' \
    "$test_id" "$script" "$1" >&2
  return 1
}

g62D3_protect() {
  local step
  for step in prepare protect; do
    c08_run "$step" --tool demo --version 2.0.0 --json
    assert_eq 0 "$C08_RC" "$step the local rollback pair ($C08_OUT)"
  done
  assert_eq protected "$(c08_state '.tools.demo.pending.stage')" 'the pair is ready before the trial'
}

t_62_15() {
  if g62D3_device C08.09; then return 0; fi
  c08_fixture
  g62D3_protect
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "create a real pending trial ($C08_OUT)"
  local digest before out rc=0
  digest=$(c08_meta '.tools.demo.trial_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail 'no public trial digest for the confirmation attempt'
  before=$(tree_digest "$C08_ROOT/recovery") || fail 'cannot read the pending trial'
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" accept --root "$C08_ROOT" --tool demo --version 2.0.0 --confirm "$digest" 2>&1) || rc=$?
  assert_eq 77 "$rc" "a non-root user cannot confirm with the exact public digest ($out)"
  assert_contains 'owner-only' "$out" 'confirmation names the owner-only restriction'
  assert_eq "$before" "$(tree_digest "$C08_ROOT/recovery")" 'denied confirmation keeps the pending trial and snapshot'
  assert_eq 'schema one' "$(<"$C08_HOME/.local/state/ug-data/demo/sessions/history")" 'confirmation did not promote the trial'
}

t_62_36() {
  if g62D3_device C08.49; then return 0; fi
  c08_fixture
  g62D3_protect
  local store=$C08_ROOT/recovery dir pair
  pair=$(c08_pair_path 1.0.0) || fail 'missing rollback pair'
  for dir in "$store" "$store/pairs"; do
    assert_eq 700 "$(ug_mode "$dir")" "other accounts cannot list, traverse or replace entries in $dir"
  done
  assert_eq 600 "$(ug_mode "$store/state.json")" 'other accounts cannot read or replace recovery state'
  assert_eq 500 "$(ug_mode "$pair")" 'the sealed rollback pair is private and read-only'
  assert_eq 400 "$(ug_mode "$pair/pair.json")" 'the pair manifest is private and read-only'
}

t_62_37() {
  if g62D3_device C08.50; then return 0; fi
  c08_fixture
  g62D3_protect
  local before out rc=0
  before=$(tree_digest "$C08_ROOT/recovery") || fail 'cannot record the protected store'
  out=$("$UG_REPO_ROOT/core/bin/ug-recover" recover --root "$C08_ROOT" --tool demo 2>&1) || rc=$?
  assert_eq 77 "$rc" "an unprivileged recovery script is refused ($out)"
  assert_contains 'trusted recovery operation must run as root' "$out" 'the refusal identifies the trusted operation'
  assert_contains 'run ug-recover as root' "$out" 'the owner can act on the refusal'
  assert_eq "$before" "$(tree_digest "$C08_ROOT/recovery")" 'unprivileged recovery did not delete the snapshot'
}

t_62_40() {
  c08_fixture
  start_fixture
  mv "$C08_ROOT/tools" "$C08_ROOT/config" "$st_root/" || fail 'cannot share the recovery and backup root'
  C08_ROOT=$(cd "$st_root" && pwd -P) || fail 'cannot resolve the shared root'
  g62D3_protect
  local pair digest result
  pair=$(c08_pair_path 1.0.0) || fail 'backup check needs a real local pair'
  digest=$(c08_state '.tools.demo.pending.pair_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ && -f $pair/pair.json ]] || fail 'local pair evidence is absent'
  run_start_notices
  assert_contains 'no good backup yet' "$st_notices" 'the local pair does not satisfy backup status'
  result=$(/usr/bin/ruby -I "$UG_REPO_ROOT/migrate" -rrules -e '
    now = Time.now.to_i
    backup = {"sha256" => ARGV.fetch(0), "verified_at" => now, "encrypted" => true, "protected" => true}
    [{}, {"backup" => backup}, {"backup" => backup.merge("independent" => false)}].each do |data|
      begin
        UG::Transfer.check_restore(data, now)
        abort "accepted a local rollback pair"
      rescue UG::Error => e
        puts "#{e.code} #{e.id}"
      end
    end
  ' "$digest") || fail 'transfer validation did not refuse the local pair'
  assert_eq $'76 unverified_backup\n76 not_independent\n76 not_independent' "$result" 'restore requires explicit independent backup evidence'
}

t_62_41() {
  if g62D3_device C08.55; then return 0; fi
  c08_fixture
  g62D3_protect
  local pair before rel=.local/state/ug-data/demo/sessions/history
  pair=$(c08_pair_path 1.0.0) || fail 'no protected trial source'
  before=$(tree_digest "$pair") || fail 'cannot hash the protected snapshot'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the isolated trial completed ($C08_OUT)"
  assert_eq 'schema two' "$(<"$C08_ROOT/trial/demo/2.0.0/data/$rel")" 'only the isolated copy migrated'
  assert_eq 'schema one' "$(<"$C08_HOME/$rel")" 'the trial kept live data intact'
  assert_eq "$before" "$(tree_digest "$pair")" 'every protected program, data and manifest hash stayed unchanged'
}

t_62_56() {
  if g62D3_device C08.85; then return 0; fi
  c08_fixture
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the redirect ($C08_OUT)"
  local base=$C08_HOME/.local/state/ug-data before
  mkdir -p "$base/beta/store" || fail 'cannot make the second tool store'
  printf 'private beta data\n' >"$base/beta/store/history" || fail 'cannot seed the other store'
  mv "$base/demo/sessions" "$C08_BASE/original" || fail 'cannot move the original sessions'
  ln -s "$base/beta/store" "$base/demo/sessions" || fail 'cannot redirect sessions after prepare'
  before=$(tree_digest "$C08_ROOT/recovery") || fail 'cannot hash the prepared store'
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "the snapshot refuses a redirected session ($C08_OUT)"
  assert_contains 'symlink in the data boundary at .local/state/ug-data/demo/sessions' "$C08_OUT" 'the snapshot names the redirected boundary'
  assert_eq "$before" "$(tree_digest "$C08_ROOT/recovery")" 'no beta data or partial pair reached the store'
  assert_eq 'private beta data' "$(<"$base/beta/store/history")" 'the snapshot did not change the other store'
}
g62d4_stop_controller() {
  if [[ -n ${g62d4_pid:-} ]]; then
    kill -TERM "$g62d4_pid" 2>/dev/null || true
    wait "$g62d4_pid" 2>/dev/null || true
    g62d4_pid=
  fi
}

g62d4_start_controller() {
  local name=$1
  shift
  g62d4_stop_controller
  g62d4_marker=
  g62d4_stage=
  g62d4_out=$C08_BASE/controller-"$name".out
  g62d4_err=$C08_BASE/controller-"$name".err
  rm -f "$g62d4_out" "$g62d4_err" || fail "cannot clear the controller capture for $name"
  "$UG_REPO_ROOT/core/bin/ug-recover" "$@" --root "$C08_ROOT" --test-mode --home "$C08_HOME" \
    >"$g62d4_out" 2>"$g62d4_err" &
  g62d4_pid=$!
}

g62d4_wait_for_file() {
  local path=$1 what=$2 i rc
  for ((i = 0; i < 200; i++)); do
    if [[ -s $path ]]; then
      return 0
    fi
    if ! kill -0 "$g62d4_pid" 2>/dev/null; then
      rc=0
      wait "$g62d4_pid" || rc=$?
      g62d4_pid=
      fail "the controller exited $rc before $what: $(<"$g62d4_out") $(<"$g62d4_err")"
    fi
    sleep 0.05
  done
  g62d4_stop_controller
  fail "the controller did not $what: $(<"$g62d4_err")"
}

g62d4_send_term() {
  local what=$1 pid=${g62d4_pid:-} rc=0
  [[ -n $pid ]] || fail "no controller is running for $what"
  if ! kill -TERM "$pid" 2>/dev/null; then
    g62d4_stop_controller
    fail "cannot send SIGTERM to the controller for $what"
  fi
  wait "$pid" || rc=$?
  g62d4_pid=
  assert_eq 143 "$rc" "SIGTERM ends the controller with 143 ($what)"
}

g62d4_start_paused() {
  local stage=$1 marker=$2 content i
  shift 2
  rm -f "$marker" || fail "cannot clear the pause marker $marker"
  g62d4_start_controller "paused-$stage" "$@" --test-pause-at "$stage" --test-pause-file "$marker"
  g62d4_marker=$marker
  g62d4_stage=$stage
  g62d4_wait_for_file "$marker" "pause at $stage"
  content=$(<"$marker")
  if [[ $content != *"paused at $stage pid $g62d4_pid"* ]]; then
    g62d4_stop_controller
    fail "the pause marker does not name the controller at $stage: $content"
  fi
  for ((i = 0; i < 100; i++)); do
    if [[ -s $g62d4_err ]] && [[ $(<"$g62d4_err") == *"ug-recover: paused at $stage"* ]]; then
      return 0
    fi
    sleep 0.05
  done
  g62d4_stop_controller
  fail "the controller did not report the pause at $stage: $(<"$g62d4_err")"
}

g62d4_write_torn_trial() {
  local path=$1
  rm -f "$path" || fail 'cannot replace the torn trial check'
  cat >"$path" <<'SH'
#!/bin/sh
s="$UG_TRIAL_DATA/.local/state/ug-data/demo/sessions"
[ "$(/bin/cat "$s/index")" = "index one" ] || exit 4
[ "$(/usr/bin/sqlite3 "$s/state.db" 'SELECT text FROM turns WHERE n=1;')" = "one" ] || exit 5
/usr/bin/sqlite3 "$s/state.db" "INSERT INTO turns VALUES (2,'two');" || exit 6
printf 'legacy rollback journal\n' >"$s/state.db-journal" || exit 7
echo $$ >"$TMPDIR/check.pid" || exit 8
echo ready >"$TMPDIR/check.ready" || exit 9
exec /bin/sleep 30
SH
  chmod 555 "$path" || fail 'cannot make the torn trial check executable'
}

g62d4_write_tools_pin() {
  local path=$C08_ROOT/config/$C08_COMMIT/tools.yml
  printf 'format: 1\ntools:\n  - name: demo\n    version: "1.0.0"\n    url: https://example.invalid/demo-1.0.0.tar.gz\n    sha256: %s\n' \
    "$(printf '%064d' 0)" >"$path" || fail 'cannot write the pinned tools.yml'
  chmod 444 "$path" || fail 'cannot protect the pinned tools.yml'
}

t_62_43() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local lock=$C08_HOME/.local/state/ug-data/demo/.ug-writer.lock
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the quiesce SIGTERM runs ($C08_OUT)"
  g62d4_start_paused quiesce "$C08_BASE/pause-quiesce.marker" protect --tool demo --version 2.0.0 --json
  g62d4_send_term 'the quiesce interrupt'
  assert_eq protecting "$(c08_state '.tools.demo.pending.stage')" 'the quiesce SIGTERM keeps the protecting stage'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.pending.version')" 'the quiesce SIGTERM keeps the pending version'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the quiesce SIGTERM keeps the accepted record'
  assert_eq null "$(c08_state '.tools.demo.held')" 'the quiesce SIGTERM has not held the selection yet'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the quiesce SIGTERM keeps A current'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the quiesce SIGTERM leaves the A program active'
  assert_eq 'schema one' "$(<"$live")" 'the quiesce SIGTERM leaves the A data'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'the quiesce SIGTERM creates no snapshot pair'
  local partial=0 p
  for p in "$C08_ROOT/recovery/pairs/demo"/.partial-*; do
    [[ -d $p ]] && partial=1
  done
  assert_eq 0 "$partial" 'the quiesce SIGTERM creates no partial snapshot'
  [[ -f $lock ]] || fail 'the quiesce pause did not acquire the writer lock file'
  assert_eq 600 "$(ug_mode "$lock")" 'the writer lock file stays owner only'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the quiesce SIGTERM runs ($C08_OUT)"
  assert_contains '"stage":"held"' "$C08_OUT" 'recover reports the held selection after quiesce'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover keeps A current after quiesce'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover keeps the A program after quiesce'
  assert_eq 'schema one' "$(<"$live")" 'recover keeps the A data after quiesce'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recover clears the interrupted quiesce pending record'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'recover leaves no block after quiesce'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps the accepted A record'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'recover holds the interrupted B selection after quiesce'
  assert_eq interrupted "$(c08_state '.tools.demo.held.reason')" 'recover records the interrupted hold reason'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'recover keeps no mixed pair after quiesce'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.held')" 'metadata reports the held B selection after quiesce'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the quiesce SIGTERM recovery ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'verify reports the restored A version after quiesce'
}

t_62_44() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the partial snapshot SIGTERM runs ($C08_OUT)"
  g62d4_start_paused snapshot "$C08_BASE/pause-snapshot.marker" protect --tool demo --version 2.0.0 --json
  g62d4_send_term 'the partial snapshot interrupt'
  local partial_dir= p
  for p in "$C08_ROOT/recovery/pairs/demo"/.partial-*; do
    if [[ -d $p && ! -L $p ]]; then partial_dir=$p; fi
  done
  [[ -n $partial_dir ]] || fail 'the partial snapshot SIGTERM left no partial copy to verify'
  local copied=$partial_dir/data/.local/state/ug-data/demo/sessions/history
  [[ -f $copied ]] || fail 'the partial snapshot SIGTERM happened before copying a snapshot file'
  assert_eq 'schema one' "$(<"$copied")" 'the partial snapshot copy holds the A data'
  [[ ! -e $partial_dir/pair.json ]] || fail 'the partial snapshot pause already sealed a pair manifest'
  assert_eq protecting "$(c08_state '.tools.demo.pending.stage')" 'the partial snapshot SIGTERM keeps the protecting stage'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the partial snapshot SIGTERM keeps A accepted'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the partial snapshot SIGTERM keeps A current'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the partial snapshot SIGTERM keeps the A program'
  assert_eq 'schema one' "$(<"$live")" 'the partial snapshot SIGTERM leaves the A data'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'the partial snapshot SIGTERM records no protected pair'
  assert_eq 0 "$(c08_state '.tools.demo.pairs | length')" 'the partial snapshot SIGTERM records no pair entry'
  assert_eq 1.0.0 "$(c08_meta '.tools.demo.accepted')" 'metadata keeps A accepted after the partial snapshot SIGTERM'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the partial snapshot SIGTERM runs ($C08_OUT)"
  assert_contains '"stage":"held"' "$C08_OUT" 'recover reports the held selection after the partial snapshot'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover keeps A current after the partial snapshot'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover keeps the A program after the partial snapshot'
  assert_eq 'schema one' "$(<"$live")" 'recover keeps the A data after the partial snapshot'
  local partial=0
  for p in "$C08_ROOT/recovery/pairs/demo"/.partial-*; do
    [[ -d $p ]] && partial=1
  done
  assert_eq 0 "$partial" 'recover removes the partial snapshot copy'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'recover does not activate a partial snapshot pair'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recover clears the interrupted snapshot pending record'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'recover leaves no block after the partial snapshot'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'recover holds the interrupted B selection after the partial snapshot'
  assert_eq interrupted "$(c08_state '.tools.demo.held.reason')" 'recover records the interrupted hold reason after the snapshot'
  assert_eq 0 "$(c08_state '.tools.demo.pairs | length')" 'recover keeps no mixed pair after the partial snapshot'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.held')" 'metadata reports the held B selection after the partial snapshot'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the partial snapshot SIGTERM recovery ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'verify reports A after the partial snapshot recovery'
}

t_62_45() {
  c08_h3_sqlite_fixture
  g62d4_write_torn_trial "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local live=$sessions/state.db
  local trial=$C08_ROOT/trial/demo/2.0.0
  local trial_tmp=$trial/tmp
  local trial_sessions=$trial/data/.local/state/ug-data/demo/sessions
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "torn SQLite prepare runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "torn SQLite protect runs ($C08_OUT)"
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the torn migration keeps the A pair'
  g62d4_start_controller torn try --tool demo --version 2.0.0 --json
  g62d4_wait_for_file "$trial_tmp/check.ready" 'start the torn trial write'
  local child
  child=$(<"$trial_tmp/check.pid")
  [[ $child =~ ^[0-9]+$ ]] || fail "the torn trial did not report its PID: [$child]"
  kill -0 "$child" || fail 'the torn trial exited before the interrupt'
  g62d4_send_term 'the torn migration interrupt'
  if kill -0 "$child" 2>/dev/null; then
    kill -TERM "$child" 2>/dev/null || true
    fail 'the torn trial survived the controller SIGTERM'
  fi
  assert_eq trying "$(c08_state '.tools.demo.pending.stage')" 'the torn migration records the trying stage'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.pending.trial_slot')" 'the torn migration records the trial slot'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the torn migration keeps A accepted'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the torn migration keeps A current'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the torn migration keeps the A program'
  assert_eq 1 "$(c08_sqlite_observe "$live" 'SELECT count(*) FROM turns;')" 'the torn migration leaves production rows untouched'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" 'the torn migration leaves the A row'
  assert_eq 2 "$(c08_sqlite_observe "$trial_sessions/state.db" 'SELECT count(*) FROM turns;')" \
    'the interrupted trial holds the torn two-row database'
  [[ -s $trial_sessions/state.db-journal ]] || fail 'the interrupted trial holds an open rollback journal'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the torn migration runs ($C08_OUT)"
  assert_contains '"stage":"restored"' "$C08_OUT" 'recover reports the restored A pair after the torn migration'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover keeps A current after the torn migration'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover keeps the A program after the torn migration'
  assert_eq one "$(c08_sqlite_observe "$live" 'SELECT text FROM turns WHERE n=1;')" 'recover restores the A row after the torn migration'
  assert_eq 1 "$(c08_sqlite_observe "$live" 'SELECT count(*) FROM turns;')" 'recover leaves one production row after the torn migration'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'recover retains the A pair after the torn migration'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'recover activates no B pair after the torn migration'
  [[ ! -e $trial ]] || fail 'recover removes the torn trial copy'
  local failed
  if failed=$(c08_failed_path 2.0.0); then
    fail "recover preserved a torn open-journal trial copy at $failed"
  fi
  assert_eq 0 "$(c08_state '.tools.demo.failed | length')" 'recover records no failed copy for the torn trial'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recover clears the torn pending record'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'recover leaves no block after the torn migration'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps A accepted after the torn migration'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'recover holds the interrupted B selection after the torn migration'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the torn migration recovery ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'verify reports A after the torn migration recovery'
}

t_62_46() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the switch SIGTERM runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the switch SIGTERM runs ($C08_OUT)"
  g62d4_start_paused switch "$C08_BASE/pause-switch.marker" try --tool demo --version 2.0.0 --json
  g62d4_send_term 'the switch interrupt'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the switch SIGTERM leaves B current'
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the switch SIGTERM leaves the B program current'
  assert_eq 'schema one' "$(<"$live")" 'the switch SIGTERM leaves the A production data'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the switch SIGTERM keeps the trial stage'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.running')" 'the switch SIGTERM records B running'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the switch SIGTERM keeps A accepted'
  assert_eq null "$(c08_state '.tools.demo.held')" 'the switch SIGTERM has not held B yet'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the switch SIGTERM keeps the A pair'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'the switch SIGTERM creates no B pair'
  assert_eq 'schema two' "$(<"$C08_ROOT/trial/demo/2.0.0/data/.local/state/ug-data/demo/sessions/history")" \
    'the switch SIGTERM leaves the trial work in its isolated copy'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the switch SIGTERM runs ($C08_OUT)"
  assert_contains '"stage":"restored"' "$C08_OUT" 'recover reports restored after the switch SIGTERM'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover restores A current after the switch SIGTERM'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover restores the A program after the switch SIGTERM'
  assert_eq 'schema one' "$(<"$live")" 'recover restores the A data after the switch SIGTERM'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps A accepted after the switch SIGTERM'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.running')" 'recover records A running after the switch SIGTERM'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recover clears the interrupted B pending record'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'recover leaves no block after the switch SIGTERM'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'recover holds the unaccepted B decision after the switch SIGTERM'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.held')" 'metadata reports the held B decision after the switch SIGTERM'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'recover retains the A pair after the switch SIGTERM'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'recover keeps no B pair after the switch SIGTERM'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'recover records the preserved B trial work'
  local failed_b
  failed_b=$(c08_failed_path 2.0.0) || fail 'the interrupted B trial work was not preserved'
  assert_eq 'schema two' "$(<"$failed_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the preserved B trial work keeps its isolated data'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the interrupted B trial folder was not removed'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "the held B decision refuses a new prepare ($C08_OUT)"
  assert_contains 'rejected selection held for demo@2.0.0' "$C08_OUT" 'the held B decision is enforced'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the switch SIGTERM recovery ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'verify reports A after the switch SIGTERM recovery'
}

t_62_47() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the rollback SIGTERM runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the rollback SIGTERM runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try before the rollback SIGTERM runs ($C08_OUT)"
  assert_eq 'demo 2.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the B trial is current before the rollback SIGTERM'
  g62d4_start_paused rollback "$C08_BASE/pause-rollback.marker" revert --tool demo --version 2.0.0 --json
  g62d4_send_term 'the rollback interrupt'
  assert_eq reverting "$(c08_state '.tools.demo.pending.stage')" 'the rollback SIGTERM keeps the reverting preparation stage'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.stage')" 'the rollback SIGTERM records the restoring block stage'
  assert_eq restoring "$(c08_state '.tools.demo.blocked.reason')" 'the rollback SIGTERM records the restoring block reason'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.pending.version')" 'the rollback SIGTERM keeps the pending B version'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the rollback SIGTERM keeps A accepted'
  assert_eq null "$(c08_state '.tools.demo.held')" 'the rollback SIGTERM has not held B yet'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the rollback SIGTERM leaves B current during restore preparation'
  assert_eq 'schema one' "$(<"$live")" 'the rollback SIGTERM leaves the A production data'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'the rollback SIGTERM preserves the rejected B trial work'
  local failed_b
  failed_b=$(c08_failed_path 2.0.0) || fail 'the rollback SIGTERM lost the preserved B trial work'
  assert_eq 'schema two' "$(<"$failed_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the rollback SIGTERM keeps the rejected B data separate'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the rollback SIGTERM left the trial folder in place'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the rollback SIGTERM keeps the A pair'
  assert_eq 0 "$(c08_pair_count 2.0.0)" 'the rollback SIGTERM creates no B pair'
  assert_eq reverting "$(c08_meta '.tools.demo.stage')" 'metadata shows the reverting stage after the rollback SIGTERM'
  assert_eq true "$(c08_meta '.tools.demo.blocked')" 'metadata shows the block after the rollback SIGTERM'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the rollback SIGTERM runs ($C08_OUT)"
  assert_contains '"stage":"restored"' "$C08_OUT" 'recover reports restored after the rollback SIGTERM'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover restores A current after the rollback SIGTERM'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover restores the A program after the rollback SIGTERM'
  assert_eq 'schema one' "$(<"$live")" 'recover restores the A data after the rollback SIGTERM'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps A accepted after the rollback SIGTERM'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.running')" 'recover records A running after the rollback SIGTERM'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recover clears the interrupted revert pending record'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'recover clears the restoring block after the rollback SIGTERM'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'recover holds B after the rollback SIGTERM'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.held')" 'metadata reports the held B decision after the rollback SIGTERM'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'recover keeps the preserved B trial work after the rollback SIGTERM'
  assert_eq 'schema two' "$(<"$failed_b/data/.local/state/ug-data/demo/sessions/history")" \
    'recover keeps the preserved B trial data separate after the rollback SIGTERM'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'recover retains the A pair after the rollback SIGTERM'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the rollback SIGTERM recovery ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'verify reports A after the rollback SIGTERM recovery'
}

t_62_48() {
  c08_fixture
  local sessions live pair_a pair_b prune_dir= p digest
  sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  live=$sessions/history
  mkdir -p "$C08_ROOT/tools/demo/3.0.0" || fail 'cannot make the third tool version'
  c08_write_tool 3.0.0
  printf 'turn 1\n' >"$live" || fail 'cannot write the A session'
  chmod 644 "$live"
  c08_write_trial_abc "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B prepare runs before the prune SIGTERM ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B protect runs before the prune SIGTERM ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "A-B try runs before the prune SIGTERM ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept B runs before the prune SIGTERM ($C08_OUT)"
  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C prepare runs before the prune SIGTERM ($C08_OUT)"
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C protect runs before the prune SIGTERM ($C08_OUT)"
  pair_a=$(c08_pair_path 1.0.0) || fail 'the superseded A pair is missing'
  pair_b=$(c08_pair_path 2.0.0) || fail 'the kept B pair is missing'
  c08_run try --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "B-C try runs before the prune SIGTERM ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  g62d4_start_paused prune "$C08_BASE/pause-prune.marker" accept --tool demo --version 3.0.0 --confirm "$digest" --json
  g62d4_send_term 'the prune interrupt'
  assert_eq 3.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the prune SIGTERM keeps C current'
  assert_eq 'demo 3.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the prune SIGTERM keeps the C program'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" "$(<"$live")" 'the prune SIGTERM keeps the promoted C data'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the prune SIGTERM keeps C durably accepted'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.running')" 'the prune SIGTERM records C running'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the prune SIGTERM keeps no pending record'
  assert_eq object "$(c08_state '.tools.demo.cleanup | type')" 'the prune SIGTERM keeps the cleanup record pending'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.cleanup.keep_version')" 'the pending cleanup keeps B'
  assert_eq 1 "$(c08_state '.tools.demo.cleanup.prune_slots | length')" 'the pending cleanup still targets only the A pair'
  assert_eq true "$(c08_meta '.tools.demo.cleanup_pending')" 'metadata shows the pending prune cleanup'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'the prune SIGTERM moved the superseded A pair aside'
  [[ ! -e $pair_a ]] || fail 'the superseded A pair folder stayed in place after the prune SIGTERM'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'the prune SIGTERM retains the B pair'
  [[ -d $pair_b ]] || fail 'the kept B pair folder is missing after the prune SIGTERM'
  assert_eq "$(printf 'turn 1\nturn 2')" \
    "$(<"$pair_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the kept B pair still holds the pre-C session after the prune SIGTERM'
  for p in "$C08_ROOT/recovery/pairs/demo"/.pruning-*; do
    if [[ -d $p && ! -L $p ]]; then prune_dir=$p; fi
  done
  [[ -n $prune_dir ]] || fail 'the prune SIGTERM left no moved-aside A copy'
  assert_eq 1.0.0 "$(/usr/bin/jq -r '.version' "$prune_dir/pair.json")" 'the moved-aside copy is the A pair'
  assert_eq 'turn 1' "$(<"$prune_dir/data/.local/state/ug-data/demo/sessions/history")" \
    'the moved-aside A copy keeps the A session'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the prune SIGTERM runs ($C08_OUT)"
  assert_contains '"stage":"cleanup"' "$C08_OUT" 'recover reports the cleanup step after the prune SIGTERM'
  assert_eq 3.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover keeps C current after the prune SIGTERM'
  assert_eq 'demo 3.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'recover keeps the C program after the prune SIGTERM'
  assert_eq "$(printf 'turn 1\nturn 2\nturn 3')" "$(<"$live")" 'recover keeps the promoted C data after the prune SIGTERM'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps C accepted after the prune SIGTERM'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.running')" 'recover keeps C running after the prune SIGTERM'
  assert_eq null "$(c08_state '.tools.demo.cleanup')" 'recover clears the prune cleanup record'
  assert_eq false "$(c08_meta '.tools.demo | has("cleanup_pending")')" 'metadata shows cleanup finished after the prune SIGTERM'
  assert_eq 0 "$(c08_pair_count 1.0.0)" 'recover removes the superseded A pair after the prune SIGTERM'
  assert_eq 1 "$(c08_pair_count 2.0.0)" 'recover retains the B pair after the prune SIGTERM'
  assert_eq "$(printf 'turn 1\nturn 2')" \
    "$(<"$pair_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the retained B pair still holds the pre-C session after recovery'
  local pruning=0
  for p in "$C08_ROOT/recovery/pairs/demo"/.pruning-*; do
    [[ -d $p ]] && pruning=1
  done
  assert_eq 0 "$pruning" 'recover removes the moved-aside prune copy'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the prune SIGTERM recovery ($C08_OUT)"
  assert_contains '"version":"3.0.0"' "$C08_OUT" 'verify reports C after the prune SIGTERM recovery'
}

t_62_49() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history digest
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the acceptance SIGTERM runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the acceptance SIGTERM runs ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try before the acceptance SIGTERM runs ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  g62d4_start_paused acceptance "$C08_BASE/pause-acceptance.marker" accept --tool demo --version 2.0.0 --confirm "$digest" --json
  g62d4_send_term 'the acceptance interrupt'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the acceptance SIGTERM keeps the durable acceptance decision'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.running')" 'the acceptance SIGTERM records B running'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the acceptance SIGTERM clears the pending trial durably'
  assert_eq object "$(c08_state '.tools.demo.cleanup | type')" 'the acceptance SIGTERM keeps the cleanup pending'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.cleanup.promote.version')" 'the pending cleanup still holds the accepted promotion'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.accepted')" 'metadata shows the durable acceptance after the SIGTERM'
  assert_eq true "$(c08_meta '.tools.demo.cleanup_pending')" 'metadata shows the pending acceptance cleanup'
  assert_eq false "$(c08_meta '.tools.demo | has("pending")')" 'metadata shows no pending trial after the acceptance SIGTERM'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the acceptance SIGTERM leaves B current'
  assert_eq 'schema one' "$(<"$live")" 'the stopped acceptance has not promoted the trial data yet'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'the durable acceptance keeps the A pair record'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'the durable acceptance keeps the A pair version'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the acceptance SIGTERM keeps the A pair'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "recover after the acceptance SIGTERM runs ($C08_OUT)"
  assert_contains '"stage":"cleanup"' "$C08_OUT" 'recover reports the cleanup step after the acceptance SIGTERM'
  assert_eq 'schema two' "$(<"$live")" 'recover promotes the accepted trial data after the acceptance SIGTERM'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'recover keeps the accepted B decision'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.running')" 'recover records B running after the acceptance SIGTERM'
  assert_eq null "$(c08_state '.tools.demo.cleanup')" 'recover clears the cleanup record after the acceptance SIGTERM'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'recover leaves no pending record after the acceptance SIGTERM'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'recover leaves no block after the acceptance SIGTERM'
  assert_eq false "$(c08_meta '.tools.demo | has("cleanup_pending")')" 'metadata shows cleanup finished after the acceptance SIGTERM'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'recover keeps B current after the acceptance SIGTERM'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'recover retains the A pair after the acceptance SIGTERM'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'recover keeps the A pair record after the acceptance SIGTERM'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the accepted SIGTERM recovery ($C08_OUT)"
  assert_contains '"version":"2.0.0"' "$C08_OUT" 'verify reports B after the accepted SIGTERM recovery'
}

t_62_50() {
  c08_fixture
  g62d4_write_tools_pin
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local pin=$C08_ROOT/config/$C08_COMMIT/tools.yml
  local pin_before config_before pair_a failed_b
  assert_contains 'version: "1.0.0"' "$(<"$pin")" 'the fixture tools.yml pins demo 1.0.0'
  pin_before=$(_ug_sha256 <"$pin")
  config_before=$(tree_digest "$C08_ROOT/config")
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare before the fresh recovery SIGTERM runs ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect before the fresh recovery SIGTERM runs ($C08_OUT)"
  g62d4_start_paused switch "$C08_BASE/pause-idempotent.marker" try --tool demo --version 2.0.0 --json
  g62d4_send_term 'the idempotent recovery interrupt'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the idempotent interrupt leaves B current'
  assert_eq 'schema one' "$(<"$live")" 'the idempotent interrupt leaves the A data'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the idempotent interrupt keeps A accepted'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the idempotent interrupt keeps the A pair'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "the first fresh recover after the interrupt runs ($C08_OUT)"
  assert_contains '"stage":"restored"' "$C08_OUT" 'the first fresh recover reports restored'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the first fresh recover restores A current'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the first fresh recover restores the A program'
  assert_eq 'schema one' "$(<"$live")" 'the first fresh recover restores the A data'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the first fresh recover holds the interrupted B selection'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'the first fresh recover requires the A pair record'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'the required pair record names A'
  pair_a=$(c08_pair_path 1.0.0) || fail 'the required A pair folder is missing after the first recover'
  assert_eq 1.0.0 "$(/usr/bin/jq -r '.version' "$pair_a/pair.json")" 'the required A pair manifest names A'
  assert_eq "$(c08_state '.tools.demo.pairs[0].pair_digest')" \
    "$(/usr/bin/jq -r '.pair_digest' "$pair_a/pair.json")" 'the required A pair digest matches the manifest'
  c08_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "the second fresh recover after the interrupt runs ($C08_OUT)"
  assert_contains '"stage":"clean"' "$C08_OUT" 'the second fresh recover reports a clean tool'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the second fresh recover keeps A current'
  assert_eq 'demo 1.0.0' "$("$C08_ROOT/tools/demo/current/demo" --version)" 'the second fresh recover keeps the A program'
  assert_eq 'schema one' "$(<"$live")" 'the second fresh recover keeps the A data'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the second fresh recover leaves no pending record'
  assert_eq null "$(c08_state '.tools.demo.blocked')" 'the second fresh recover leaves no block'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the second fresh recover keeps the held B selection'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.held')" 'metadata keeps the held B selection after the second recover'
  assert_eq 1.0.0 "$(c08_meta '.tools.demo.accepted')" 'metadata keeps A accepted after the second recover'
  assert_eq 1 "$(c08_state '.tools.demo.pairs | length')" 'the second fresh recover keeps the required A pair record'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.pairs[0].version')" 'the second fresh recover keeps the required pair version A'
  assert_eq 1 "$(c08_pair_count 1.0.0)" 'the second fresh recover keeps the required A pair folder'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'the second fresh recover keeps the preserved B work record'
  failed_b=$(c08_failed_path 2.0.0) || fail 'the preserved B work is missing after the second recover'
  assert_eq 'schema two' "$(<"$failed_b/data/.local/state/ug-data/demo/sessions/history")" \
    'the second fresh recover keeps the preserved B work'
  assert_eq "$pin_before" "$(_ug_sha256 <"$pin")" 'the tools.yml pin is unchanged after two fresh recoveries'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" 'the config store with tools.yml is unchanged after two fresh recoveries'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "the held B decision still refuses a new prepare after two recoveries ($C08_OUT)"
  assert_contains 'rejected selection held for demo@2.0.0' "$C08_OUT" 'the hold is still enforced after two recoveries'
  c08_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "verify passes after the second fresh recovery ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'verify reports A after the second fresh recovery'
}
g62B2_write_tools_pin() {
  local path=$C08_ROOT/config/$C08_COMMIT/tools.yml
  printf 'format: 1\ntools:\n  - name: demo\n    version: "1.0.0"\n    url: https://example.invalid/demo-1.0.0.tar.gz\n    sha256: %s\n' \
    "$(printf '%064d' 0)" >"$path" || fail 'cannot write the pinned tools.yml'
  chmod 444 "$path" || fail 'cannot protect the pinned tools.yml'
}

g62B2_status_fixture() {
  mkdir -p "$C08_ROOT/owner" "$C08_ROOT/wish" "$C08_ROOT/tools" "$C08_BASE/status" ||
    fail 'cannot make the status fixture folders'
  chmod 700 "$C08_ROOT/owner" || fail 'cannot protect the status data folder'
  chmod 755 "$C08_ROOT" "$C08_ROOT/wish" "$C08_ROOT/tools" "$C08_BASE/status" ||
    fail 'cannot open the status fixture folders'
  CT_STATUS_ROOT=$C08_ROOT
  CT_STATUS_DATA=$C08_ROOT/owner
  CT_STATUS_PUB=$C08_BASE/status/underground.json
  CT_STATUS_CONFIG=$C08_BASE/host.yml
  printf 'account:\n  name: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' \
    "$(ca_test_name "$(id -un)")" "$C08_ROOT" >"$CT_STATUS_CONFIG" ||
    fail 'cannot write the status host settings'
}

g62B2_tools_service_fixture() {
  mkdir -p "$C08_ROOT/bin" "$C08_ROOT/wish" "$C08_ROOT/owner" ||
    fail 'cannot make the tool service fixture folders'
  chmod 755 "$C08_ROOT/bin" "$C08_ROOT/wish" || fail 'cannot open the tool service fixture folders'
  chmod 700 "$C08_ROOT/owner" || fail 'cannot protect the tool service owner folder'
  g62B2_calls=$C08_BASE/tools-calls
  g62B2_started=$C08_BASE/tools-started
  : >"$g62B2_calls" || fail 'cannot write the tool service call log'
  rm -f "$g62B2_started" || fail 'cannot clear the tool start marker'
  cat >"$C08_ROOT/bin/ug-install-tool" <<EOF || fail 'cannot write the fake installer'
#!/bin/sh
printf '%s\n' "\$*" >>'$g62B2_calls'
printf 'started\n' >'$g62B2_started'
exit 0
EOF
  chmod 755 "$C08_ROOT/bin/ug-install-tool" || fail 'cannot make the fake installer executable'
  IN47_T=$C08_BASE
  IN47_ROOT=$C08_ROOT
  IN47_WISH=$C08_ROOT/wish
  IN47_TOOLS=$C08_ROOT/tools
  IN47_CALLS=$g62B2_calls
  IN47_NOW=1000000
}

g62B2_write_consumer_tool() {
  local version=$1 dir=$C08_ROOT/tools/demo/$1
  chmod 755 "$dir" || fail 'cannot reopen the tool version folder'
  rm -f "$dir/demo" || fail 'cannot replace the consumer tool program'
  cat >"$dir/demo" <<EOF || fail 'cannot write the consumer tool program'
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'demo $version\n'; exit 0; fi
d="\$HOME/.local/state/ug-data/demo/sessions"
if [ "\$1" = "--reopen" ]; then
  [ -f "\$d/history" ] || exit 21
  printf 'session=%s\n' "\$(/bin/cat "\$d/history")"
  exit 0
fi
if [ "\$1" = "--append" ] && [ -n "\$2" ]; then
  printf '%s\n' "\$2" >>"\$d/history" || exit 22
  exit 0
fi
printf 'ran demo\n'
EOF
  chmod 555 "$dir/demo" || fail 'cannot protect the consumer tool program'
  chmod 555 "$dir" || fail 'cannot protect the consumer tool folder'
}

g62B2_offline_setup() {
  local base=$1 shim=$1/offline-shim core=$1/offline-core log=$1/offline-helper.log
  mkdir -p "$shim" || fail 'cannot make the offline helper folder'
  : >"$log" || fail 'cannot write the offline helper log'
  local tool
  for tool in git curl wget ssh; do
    cat >"$shim/$tool" <<SH || fail 'cannot write the offline helper shim'
#!/bin/sh
printf '%s %s\n' "\${0##*/}" "\$*" >> "$log"
exit 127
SH
    chmod 755 "$shim/$tool" || fail 'cannot protect the offline helper shim'
  done
  cp -R "$UG_REPO_ROOT/core" "$core" || fail 'cannot copy core for the offline check'
  /usr/bin/ruby - "$core/bin/ug-recover" "$shim" <<'RUBY' || fail 'cannot patch the offline recovery launcher'
path, shim = ARGV
src = File.read(path)
old = 'PATH=/usr/bin:/bin:/usr/sbin:/sbin; export PATH'
abort 'launcher PATH export not found' unless src.include?(old)
src = src.sub(old, "PATH=#{shim}:/usr/bin:/bin:/usr/sbin:/sbin; export PATH")
old = 'exec /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty /usr/bin/ruby "$lib" "$@"'
abort 'launcher exec PATH not found' unless src.include?(old)
src = src.sub(old, "exec /usr/bin/env -i PATH=#{shim}:/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty /usr/bin/ruby \"$lib\" \"$@\"")
File.write(path, src)
RUBY
  printf '(version 1)\n(allow default)\n(deny network*)\n' >"$base/offline-network.sb" ||
    fail 'cannot write the offline network profile'
  g62B2_offline_core=$core
  g62B2_offline_log=$log
  g62B2_offline_profile=$base/offline-network.sb
}

g62B2_offline_run() {
  C08_RC=0
  if [[ $(/usr/bin/uname -s 2>/dev/null) == Darwin && -x /usr/bin/sandbox-exec ]]; then
    C08_OUT=$(/usr/bin/sandbox-exec -f "$g62B2_offline_profile" \
      "$g62B2_offline_core/bin/ug-recover" "$@" --root "$C08_ROOT" --test-mode --home "$C08_HOME" 2>&1) || C08_RC=$?
  else
    C08_OUT=$("$g62B2_offline_core/bin/ug-recover" "$@" --root "$C08_ROOT" --test-mode --home "$C08_HOME" 2>&1) || C08_RC=$?
  fi
}

g62B2_offline_tools_run() {
  C08_RC=0
  if [[ $(/usr/bin/uname -s 2>/dev/null) == Darwin && -x /usr/bin/sandbox-exec ]]; then
    C08_OUT=$(/usr/bin/sandbox-exec -f "$g62B2_offline_profile" \
      "$UG_REPO_ROOT/core/bin/ug-tools" --root "$C08_ROOT" --stage-user none --now 1000000 2>&1) || C08_RC=$?
  else
    C08_OUT=$("$UG_REPO_ROOT/core/bin/ug-tools" --root "$C08_ROOT" --stage-user none --now 1000000 2>&1) || C08_RC=$?
  fi
}

t_62_24() {
  c08_fixture
  local pin=$C08_ROOT/config/$C08_COMMIT/tools.yml
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  g62B2_write_tools_pin
  local pin_before config_before action
  pin_before=$(_ug_sha256 <"$pin") || fail 'cannot hash the pinned tools.yml'
  config_before=$(tree_digest "$C08_ROOT/config") || fail 'cannot read the config store'
  for action in prepare protect try; do
    c08_run "$action" --tool demo --version 2.0.0 --json
    assert_eq 0 "$C08_RC" "$action the pinned trial ($C08_OUT)"
  done
  assert_eq 'schema one' "$(<"$live")" 'the trial leaves the accepted session on disk'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the trial selects the candidate release'
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the rejected selection reverts ($C08_OUT)"
  assert_contains '"stage":"reverted"' "$C08_OUT" 'revert reports reverted'
  assert_eq 'schema one' "$(<"$live")" 'revert restores the accepted session'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'revert restores the accepted release'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'revert records the accepted version'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'revert holds the rejected version'
  assert_eq 2.0.0 "$(c08_meta '.tools.demo.held')" 'recovery metadata reports the held version'
  assert_eq 1.0.0 "$(c08_meta '.tools.demo.accepted')" 'recovery metadata reports the accepted version'
  assert_eq "$pin_before" "$(_ug_sha256 <"$pin")" 'the tools.yml pin stays byte-identical after revert'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" \
    'the config store with tools.yml stays unchanged after revert'
  assert_contains 'version: "1.0.0"' "$(<"$pin")" 'the unchanged pin still names the accepted release'
  c08_run status --json
  assert_eq 0 "$C08_RC" "status reads the held metadata ($C08_OUT)"
  assert_contains '"accepted":"1.0.0"' "$C08_OUT" 'status json reports the accepted version'
  assert_contains '"held":"2.0.0"' "$C08_OUT" 'status json reports the held rejected selection'
  c08_run status
  assert_eq 0 "$C08_RC" "plain status reads the held metadata ($C08_OUT)"
  assert_contains 'accepted 1.0.0' "$C08_OUT" 'plain status reports the accepted version'
  assert_contains 'held 2.0.0' "$C08_OUT" 'plain status reports the held rejected selection'
  g62B2_status_fixture
  ct_status_record
  assert_contains '"name":"recovery demo"' "$CT_REC" 'messages report the recovery fact'
  assert_contains 'accepted 1.0.0' "$CT_REC" 'messages report the accepted version'
  assert_contains 'held 2.0.0' "$CT_REC" 'messages report the held rejected selection'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the recovery fact ($out)"
  assert_contains 'recovery demo:' "$out" 'ug-status shows the recovery fact'
  assert_contains 'held 2.0.0' "$out" 'ug-status shows the held rejected selection'
  assert_eq "$pin_before" "$(_ug_sha256 <"$pin")" 'the tools.yml pin stays unchanged after reporting'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" \
    'the config store stays unchanged after reporting'
}

t_62_38() {
  c08_fixture
  local sessions=$C08_HOME/.local/state/ug-data/demo/sessions
  local marker='C08-B2-38-PRIVATE-SESSION-MARKER-7a91'
  printf '%s\n' "$marker" >"$sessions/private-note.txt" || fail 'cannot write the private session marker'
  chmod 644 "$sessions/private-note.txt" || fail 'cannot protect the private session marker'
  local action
  for action in prepare protect; do
    c08_run "$action" --tool demo --version 2.0.0 --json
    assert_eq 0 "$C08_RC" "$action the marker trial pair ($C08_OUT)"
  done
  local pair
  pair=$(c08_pair_path 1.0.0) || fail 'the protected pair is missing'
  assert_eq "$marker" "$(<"$pair/data/.local/state/ug-data/demo/sessions/private-note.txt")" \
    'the protected pair holds the private session marker'
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try the marker candidate ($C08_OUT)"
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the trial is pending before status'
  local digest
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  c08_run status --json
  assert_eq 0 "$C08_RC" "status reads the trial metadata ($C08_OUT)"
  assert_contains '"accepted":"1.0.0"' "$C08_OUT" 'status reports the accepted version'
  assert_contains '"running":"2.0.0"' "$C08_OUT" 'status reports the running trial version'
  assert_contains '"pending":"2.0.0"' "$C08_OUT" 'status reports the pending version'
  assert_contains '"stage":"trial"' "$C08_OUT" 'status reports the trial stage'
  assert_contains '"pairs":["1.0.0"]' "$C08_OUT" 'status reports the protected pair versions'
  assert_contains "\"trial_digest\":\"$digest\"" "$C08_OUT" 'status reports the public trial digest'
  [[ $C08_OUT != *"$marker"* ]] || fail 'status json discloses the private session marker'
  [[ $C08_OUT != *'private-note.txt'* ]] || fail 'status json discloses the private session file name'
  [[ $C08_OUT != *'"tool_entries"'* && $C08_OUT != *'"data_entries"'* && $C08_OUT != *'"access"'* ]] ||
    fail 'status json discloses private pair manifest fields'
  g62B2_status_fixture
  ct_status_record
  assert_contains '"name":"recovery demo"' "$CT_REC" 'messages report the recovery fact during trial'
  assert_contains 'trial 2.0.0' "$CT_REC" 'messages report the trial version'
  assert_contains 'accepted 1.0.0' "$CT_REC" 'messages report the accepted version'
  [[ $CT_REC != *"$marker"* ]] || fail 'messages status discloses the private session marker'
  [[ $CT_REC != *'private-note.txt'* ]] || fail 'messages status discloses the private session file name'
  local out rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the trial facts ($out)"
  assert_contains 'recovery demo:' "$out" 'ug-status shows the recovery fact during trial'
  assert_contains 'trial 2.0.0' "$out" 'ug-status shows the trial version'
  [[ $out != *"$marker"* ]] || fail 'ug-status discloses the private session marker'
  c08_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "revert the marker trial ($C08_OUT)"
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'revert holds the rejected marker candidate'
  c08_run status --json
  assert_eq 0 "$C08_RC" "status reads the held metadata ($C08_OUT)"
  assert_contains '"accepted":"1.0.0"' "$C08_OUT" 'held status reports the accepted version'
  assert_contains '"running":"1.0.0"' "$C08_OUT" 'held status reports the restored running version'
  assert_contains '"held":"2.0.0"' "$C08_OUT" 'held status reports the rejected selection'
  [[ $C08_OUT != *"$marker"* ]] || fail 'held status json discloses the private session marker'
  ct_status_record
  assert_contains 'held 2.0.0' "$CT_REC" 'messages report the held version'
  [[ $CT_REC != *"$marker"* ]] || fail 'held messages status discloses the marker'
  rc=0
  out=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$CT_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status json reads the held facts ($out)"
  assert_contains '"name":"recovery demo"' "$out" 'ug-status json keeps the safe recovery fact'
  [[ $out != *"$marker"* ]] || fail 'ug-status json discloses the marker'
  local meta=$C08_ROOT/recovery.json tmp=$C08_BASE/recovery-injected.json
  /usr/bin/jq --arg marker "$marker" \
    '. + {private_note:$marker, raw_session:{file:"private-note.txt",content:$marker}} |
     .tools.demo.private_note=$marker | .tools.demo.session_file="private-note.txt"' \
    "$meta" >"$tmp" || fail 'cannot inject the private metadata fields'
  chmod 644 "$tmp" || fail 'cannot protect the injected metadata'
  mv "$tmp" "$meta" || fail 'cannot replace the recovery metadata'
  c08_run status --json
  assert_eq 0 "$C08_RC" "status reads the sanitized metadata ($C08_OUT)"
  assert_contains '"accepted":"1.0.0"' "$C08_OUT" 'sanitized status keeps the accepted version'
  assert_contains '"held":"2.0.0"' "$C08_OUT" 'sanitized status keeps the held version'
  assert_contains '"running":"1.0.0"' "$C08_OUT" 'sanitized status keeps the running version'
  [[ $C08_OUT != *"$marker"* ]] || fail 'sanitized status json discloses an unknown metadata field'
  [[ $C08_OUT != *'private_note'* && $C08_OUT != *'raw_session'* && $C08_OUT != *'session_file'* ]] ||
    fail 'sanitized status json keeps unknown metadata fields'
  ct_status_record
  [[ $CT_REC != *"$marker"* ]] || fail 'messages status discloses an unknown metadata field'
  assert_contains 'held 2.0.0' "$CT_REC" 'messages status keeps the held version after sanitizing'
}

t_62_42() {
  c08_fixture
  g62B2_tools_service_fixture
  local beta=$C08_ROOT/tools/beta live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  mkdir -p "$beta/1.0.0/bin" || fail 'cannot make the unrelated beta tool folder'
  chmod 755 "$C08_ROOT/tools" "$beta" "$beta/1.0.0" "$beta/1.0.0/bin" ||
    fail 'cannot protect the unrelated beta tool folders'
  printf '#!/bin/sh\nprintf "beta 1.0.0\\n"\n' >"$beta/1.0.0/bin/beta" ||
    fail 'cannot write the unrelated beta program'
  chmod 555 "$beta/1.0.0/bin/beta" || fail 'cannot protect the unrelated beta program'
  ln -s 1.0.0 "$beta/current" || fail 'cannot link the unrelated beta release'
  local action
  for action in prepare protect try; do
    c08_run "$action" --tool demo --version 2.0.0 --json
    assert_eq 0 "$C08_RC" "$action before the unrelated write ($C08_OUT)"
  done
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the demo trial is pending'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the demo trial release is current'
  assert_eq 'schema one' "$(<"$live")" 'the demo trial leaves live data on the accepted release'
  mkdir -p "$C08_ROOT/owner/places" || fail 'cannot make the owner selection folder'
  chmod 700 "$C08_ROOT/owner/places" || fail 'cannot protect the owner selection folder'
  printf '{"format":1,"tools":[{"name":"beta","version":"1.0.0","state":"absent"},{"name":"gamma","version":"1.0.0","state":"active"}]}\n' \
    >"$C08_ROOT/owner/places/$C08_COMMIT.json" || fail 'cannot write the owner selection'
  chmod 600 "$C08_ROOT/owner/places/$C08_COMMIT.json" || fail 'cannot protect the owner selection'
  in47_write_wish "$C08_COMMIT" "[$(in47_tool beta 1.0.0 ',"state":"absent"'),$(in47_tool gamma 1.0.0)]"
  local demo_before beta_before home_before state_before trial_before
  demo_before=$(tree_digest "$C08_ROOT/tools/demo") || fail 'cannot digest the trial tool'
  beta_before=$(tree_digest "$beta") || fail 'cannot digest the unrelated tool'
  home_before=$(tree_digest "$C08_HOME") || fail 'cannot digest the trial home'
  state_before=$(_ug_sha256 <"$C08_ROOT/recovery/state.json") || fail 'cannot hash the recovery state'
  trial_before=$(tree_digest "$C08_ROOT/trial") || fail 'cannot digest the trial copy'
  in47_tools_run
  assert_eq 0 "$in47_rc" "the pending trial refusal is handled ($in47_err)"
  assert_eq 2 "$(in47_result '.tools | length')" 'both unrelated tools have results'
  assert_eq '75 75' "$(in47_result '[.tools[].exit] | join(" ")')" 'the unrelated tools are refused with 75'
  assert_contains 'trial in progress for demo@2.0.0' "$(in47_result '.tools[0].text')" \
    'the beta refusal names the pending trial'
  assert_contains 'trial in progress for demo@2.0.0' "$(in47_result '.tools[1].text')" \
    'the gamma refusal names the pending trial'
  assert_eq 'recovery recovery' "$(in47_result '[.tools[].stage] | join(" ")')" \
    'the refusals record the recovery stage'
  assert_eq 'recovery-blocked recovery-blocked' "$(in47_result '[.tools[].error] | join(" ")')" \
    'the refusals record the recovery block'
  assert_eq 'next-look next-look' "$(in47_result '[.tools[].retry] | join(" ")')" \
    'the refusals retry on the next look'
  assert_contains 'resolve the recovery state before installing' "$(in47_result '.tools[0].action')" \
    'the refusal gives the recovery action'
  assert_eq 0 "$(in47_calls)" 'the pending trial does not call the installer'
  [[ ! -e $g62B2_started ]] || fail 'the pending trial started an unrelated install test'
  assert_eq "$beta_before" "$(tree_digest "$beta")" 'the pending trial blocks the absent write to beta'
  [[ -d $beta/1.0.0 && -L $beta/current && $(readlink "$beta/current") == 1.0.0 ]] ||
    fail 'the pending trial removed the unrelated beta tool'
  assert_eq "$demo_before" "$(tree_digest "$C08_ROOT/tools/demo")" \
    'the pending trial leaves the demo tool unchanged'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the pending trial keeps B current for demo'
  assert_eq "$home_before" "$(tree_digest "$C08_HOME")" 'the pending trial leaves the trial home unchanged'
  assert_eq "$trial_before" "$(tree_digest "$C08_ROOT/trial")" \
    'the pending trial leaves the isolated trial copy unchanged'
  assert_eq "$state_before" "$(_ug_sha256 <"$C08_ROOT/recovery/state.json")" \
    'the pending trial leaves the recovery state unchanged'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the pending trial stays at the trial stage'
  assert_eq 'schema one' "$(<"$live")" 'the pending trial leaves live data unchanged'
}

t_62_58() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local pin=$C08_ROOT/config/$C08_COMMIT/tools.yml
  local version
  for version in 1.0.0 2.0.0; do
    g62B2_write_consumer_tool "$version"
  done
  g62B2_write_tools_pin
  local pin_before config_before
  pin_before=$(_ug_sha256 <"$pin") || fail 'cannot hash the pinned tools.yml'
  config_before=$(tree_digest "$C08_ROOT/config") || fail 'cannot read the config store'
  local action
  for action in prepare protect try; do
    c08_run "$action" --tool demo --version 2.0.0 --json
    assert_eq 0 "$C08_RC" "$action for the offline rejected restart ($C08_OUT)"
  done
  assert_eq 'schema one' "$(<"$live")" 'the trial leaves production data on the accepted release'
  g62B2_offline_setup "$C08_BASE"
  g62B2_offline_run revert --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "the local owner revert works offline ($C08_OUT)"
  assert_contains '"stage":"reverted"' "$C08_OUT" 'the offline revert reports reverted'
  assert_eq 'schema one' "$(<"$live")" 'the offline revert restores the accepted session'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the offline revert restores A current'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the offline revert records A accepted'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.running')" 'the offline revert records A running'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the offline revert holds the rejected B selection'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the offline revert clears the pending selection'
  assert_eq 1 "$(c08_state '.tools.demo.failed | length')" 'the offline revert preserves the rejected trial work'
  local failed
  failed=$(c08_failed_path 2.0.0) || fail 'the rejected B trial copy is missing'
  assert_eq 'schema two' "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" \
    'the rejected B trial data stays separate'
  assert_eq "$pin_before" "$(_ug_sha256 <"$pin")" 'the tools.yml pin stays unchanged after the offline revert'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" \
    'the config store with tools.yml stays unchanged after the offline revert'
  assert_contains 'version: "1.0.0"' "$(<"$pin")" 'the pinned tools.yml still names A'
  [[ ! -s $g62B2_offline_log ]] || fail "the offline revert called git or a download helper: $(<"$g62B2_offline_log")"
  g62B2_offline_run status --json
  assert_eq 0 "$C08_RC" "the offline status reads the held metadata ($C08_OUT)"
  assert_contains '"accepted":"1.0.0"' "$C08_OUT" 'the offline status reports A accepted'
  assert_contains '"held":"2.0.0"' "$C08_OUT" 'the offline status reports the held B selection'
  g62B2_offline_run verify --tool demo --json
  assert_eq 0 "$C08_RC" "the offline verify passes on A ($C08_OUT)"
  assert_contains '"version":"1.0.0"' "$C08_OUT" 'the offline verify reports A'
  g62B2_offline_run recover --tool demo --json
  assert_eq 0 "$C08_RC" "the offline restart recovery is clean ($C08_OUT)"
  assert_contains '"stage":"clean"' "$C08_OUT" 'the offline recovery retries no held selection'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.held.version')" 'the offline restart keeps B held'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the offline restart keeps A current'
  g62B2_offline_run prepare --tool demo --version 2.0.0 --json
  assert_eq 2 "$C08_RC" "the offline restart refuses to retry the held B selection ($C08_OUT)"
  assert_contains 'rejected selection held for demo@2.0.0' "$C08_OUT" \
    'the offline retry refusal names the held B selection'
  assert_eq null "$(c08_state '.tools.demo.pending')" 'the held retry leaves no pending selection'
  [[ ! -e $C08_ROOT/trial/demo/2.0.0 ]] || fail 'the held retry recreated the rejected trial copy'
  [[ ! -s $g62B2_offline_log ]] || fail "the offline recovery called git or a download helper: $(<"$g62B2_offline_log")"
  local out
  out=$(HOME="$C08_HOME" "$C08_ROOT/tools/demo/current/demo" --reopen) ||
    fail 'the restored consumer cannot reopen the session offline'
  assert_eq 'session=schema one' "$out" 'the restored consumer reopens the accepted session'
  HOME="$C08_HOME" "$C08_ROOT/tools/demo/current/demo" --append 'turn 2' ||
    fail 'the restored consumer cannot continue the session offline'
  out=$(HOME="$C08_HOME" "$C08_ROOT/tools/demo/current/demo" --reopen) ||
    fail 'the restored consumer cannot reopen the continued session offline'
  assert_eq $'session=schema one\nturn 2' "$out" 'the restored consumer continues the accepted session'
  g62B2_tools_service_fixture
  mkdir -p "$C08_ROOT/owner/places" || fail 'cannot make the owner selection folder'
  chmod 700 "$C08_ROOT/owner/places" || fail 'cannot protect the owner selection folder'
  printf '{"format":1,"tools":[{"name":"demo","version":"2.0.0","state":"active"}]}\n' \
    >"$C08_ROOT/owner/places/$C08_COMMIT.json" || fail 'cannot write the held selection'
  chmod 600 "$C08_ROOT/owner/places/$C08_COMMIT.json" || fail 'cannot protect the held selection'
  in47_write_wish "$C08_COMMIT" "[$(in47_tool demo 2.0.0)]"
  local demo_before
  demo_before=$(tree_digest "$C08_ROOT/tools/demo") || fail 'cannot digest the restored tool'
  g62B2_offline_tools_run
  assert_eq 0 "$C08_RC" "the offline tool service handles the held wish ($C08_OUT)"
  assert_eq 2 "$(in47_result '.tools[0].exit')" 'the held release is refused with exit 2'
  assert_contains 'rejected selection held for demo@2.0.0' "$(in47_result '.tools[0].text')" \
    'the held refusal names the rejected selection'
  assert_eq recovery "$(in47_result '.tools[0].stage')" 'the held refusal records the recovery stage'
  assert_eq selection-held "$(in47_result '.tools[0].error')" 'the held refusal records selection-held'
  assert_contains 'resolve the held selection with ug-recover' "$(in47_result '.tools[0].action')" \
    'the held refusal gives the recovery action'
  assert_eq next-look "$(in47_result '.tools[0].retry')" 'the held refusal retries on the next look'
  assert_eq 0 "$(in47_calls)" 'the offline restart does not call the installer for the held release'
  [[ ! -e $g62B2_started ]] || fail 'the offline restart started an update helper for the held release'
  assert_eq "$demo_before" "$(tree_digest "$C08_ROOT/tools/demo")" \
    'the offline restart keeps the restored release unchanged'
  assert_eq 1.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the offline restart keeps A current'
  assert_eq $'schema one\nturn 2' "$(<"$live")" 'the offline restart leaves the reopened session intact'
  assert_eq 'schema two' "$(<"$failed/data/.local/state/ug-data/demo/sessions/history")" \
    'the offline restart keeps the rejected B trial data separate'
  assert_eq "$pin_before" "$(_ug_sha256 <"$pin")" 'the offline restart keeps the tools.yml pin unchanged'
  assert_eq "$config_before" "$(tree_digest "$C08_ROOT/config")" \
    'the offline restart keeps the config store unchanged'
  [[ ! -s $g62B2_offline_log ]] || fail "the offline restart called git or a download helper: $(<"$g62B2_offline_log")"
}
g62B1_calls_file() {
  local path=$1
  if [[ -f $path ]]; then
    wc -l <"$path" | tr -d ' '
  else
    printf '0'
  fi
}

g62B1_tools_run() {
  local root=$1 now=$2 dir=$3
  g62B1_rc=0
  /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty \
    "$UG_REPO_ROOT/core/bin/ug-tools" --root "$root" --stage-user none --now "$now" \
    >"$dir/tools-out" 2>"$dir/tools-err" || g62B1_rc=$?
  g62B1_out=$(<"$dir/tools-out")
  g62B1_err=$(<"$dir/tools-err")
}

g62B1_res() { /usr/bin/jq -r "$1" "$C08_ROOT/tools/result.json" 2>/dev/null; }

g62B1_write_installer() {
  local root=$1
  mkdir -p "$root/bin" || fail 'cannot make the installer bin folder'
  chmod 755 "$root/bin" || fail 'cannot set the installer bin folder mode'
  cat >"$root/bin/ug-install-tool" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$root/installer.calls'
printf 'started\n' >'$root/installer.started'
exit 0
EOF
  chmod 755 "$root/bin/ug-install-tool" || fail 'cannot make the fake installer executable'
  : >"$root/installer.calls"
}

g62B1_c08_selection() {
  local commit=$1 version=$2 state=${3:-active}
  mkdir -p "$C08_ROOT/owner/places" || fail 'cannot make the owner selection folder'
  chmod 700 "$C08_ROOT/owner" || fail 'cannot protect the owner folder'
  printf '{"format":1,"tools":[{"name":"demo","version":"%s","state":"%s"}]}\n' \
    "$version" "$state" >"$C08_ROOT/owner/places/$commit.json" ||
    fail 'cannot write the owner selection'
  chmod 600 "$C08_ROOT/owner/places/$commit.json" || fail 'cannot protect the owner selection'
  rm -f "$C08_ROOT/config/current" || fail 'cannot replace the active config link'
  ln -s "$commit" "$C08_ROOT/config/current" || fail 'cannot link the owner config commit'
}

g62B1_runner_setup() {
  local toolpath=$1 home=$C08_BASE/agent-home
  mkdir -p "$home" || fail 'cannot make the runner agent home'
  chmod 700 "$home" || fail 'cannot protect the runner agent home'
  cat >"$C08_BASE/etc.rb" <<RUBY
require 'etc'
module Etc
  class << self
    alias_method :__g62b1_getpwuid, :getpwuid
    alias_method :__g62b1_getpwnam, :getpwnam
    def getpwuid(uid = Process.uid)
      return Struct.new(:name, :dir, :uid).new('agent', '$home', Process.uid) if uid == Process.uid
      __g62b1_getpwuid(uid)
    end
    def getpwnam(name)
      return Struct.new(:name, :dir, :uid).new(name, '$home', Process.uid) if %w[agent owner].include?(name)
      __g62b1_getpwnam(name)
    end
  end
end
RUBY
  printf '{"format":1,"commit":"%s","account":{"name":"agent","owner":"owner","folder":"%s"},"services":[{"name":"ask","as":"agent","when_kind":"on_call","interval":null,"calendar":null,"argv":["%s"],"paths":["%s"],"limit":30,"allowed_args":[],"enabled":true,"held":false}]}\n' \
    "$C08_COMMIT" "$C08_ROOT" "$toolpath" "$toolpath" >"$C08_ROOT/config/services-agent.json" ||
    fail 'cannot write the agent services manifest'
  chmod 644 "$C08_ROOT/config/services-agent.json" || fail 'cannot set the services manifest mode'
}

g62B1_runner_run() {
  g62B1_run_rc=0
  /usr/bin/ruby -r "$C08_BASE/etc.rb" "$UG_REPO_ROOT/core/bin/ug-run" --root "$C08_ROOT" "$@" \
    >"$C08_BASE/run-out" 2>"$C08_BASE/run-err" || g62B1_run_rc=$?
  g62B1_run_out=$(<"$C08_BASE/run-out")
  g62B1_run_err=$(<"$C08_BASE/run-err")
}

g62B1_c08_wish() {
  local commit=$1 version=$2 state=${3:-active}
  local zeros=0000000000000000000000000000000000000000000000000000000000000000
  mkdir -p "$C08_ROOT/wish" || fail 'cannot make the wish folder'
  chmod 755 "$C08_ROOT/wish" || fail 'cannot set the wish folder mode'
  printf '{"format":1,"commit":"%s","tools":[{"name":"demo","version":"%s","kind":"bin","url":"https://example.invalid/demo","sha256":"%s","program":"demo","strip":0,"test":["--version"],"test_seconds":15,"state":"%s"}]}\n' \
    "$commit" "$version" "$zeros" "$state" >"$C08_ROOT/wish/tools.json" ||
    fail 'cannot write the wish'
  chmod 644 "$C08_ROOT/wish/tools.json" || fail 'cannot set the wish mode'
}

t_62_18() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  local dir=$IN47_TOOLS/demo version=$IN47_TOOLS/demo/2.0.0 file=$IN47_TOOLS/demo/2.0.0/demo
  local before out
  mkdir -p "$version" || fail 'cannot make the archived tool version folder'
  chmod 755 "$IN47_TOOLS" "$dir" "$version" || fail 'cannot set the tool folder modes'
  cat >"$file" <<'SH'
#!/bin/sh
printf 'demo 2.0.0\n'
SH
  chmod 555 "$file" "$version" || fail 'cannot protect the installed tool release'
  ln -s 2.0.0 "$dir/current" || fail 'cannot link the active tool release'
  printf 'keep\n' >"$IN47_TOOLS/keep.txt" || fail 'cannot write the sibling file'
  before=$(tree_digest "$version") || fail 'cannot digest the installed release'
  in47_write_wish "$c1" "[$(in47_tool demo 2.0.0 ',"state":"archived"')]"
  g62B1_tools_run "$IN47_ROOT" "$IN47_NOW" "$IN47_T"
  in47_rc=$g62B1_rc
  in47_out=$g62B1_out
  in47_err=$g62B1_err
  assert_eq 0 "$in47_rc" "the archive wish is handled ($in47_err)"
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the archive succeeds'
  assert_eq archived "$(in47_result '.tools[0].text')" 'the archive reports archived'
  assert_eq 700 "$(ug_mode "$dir")" 'the archive closes the tool folder to other accounts'
  [[ ! -e $dir/current && ! -L $dir/current ]] || fail 'the archive left the normal managed path'
  assert_eq 600 "$(ug_mode "$dir/.lifecycle.json")" 'the lifecycle marker stays owner only'
  assert_eq 'archived:2.0.0' "$(/usr/bin/jq -r '.state + ":" + .version' "$dir/.lifecycle.json")" \
    'the lifecycle marker identifies the archived release'
  if /bin/cat "$dir/current/demo" >/dev/null 2>&1; then
    fail 'the archived normal path can still be read'
  fi
  [[ -f $file ]] || fail 'the archived direct path file is missing'
  out=$(/usr/bin/ruby - "$dir" "$file" <<'RUBY'
dir, file = ARGV
st = File.lstat(dir)
abort "folder mode #{format('%o', st.mode & 0o777)}" unless (st.mode & 0o777) == 0o700
abort 'folder is open to group or others' unless (st.mode & 0o077) == 0
abort 'folder owner is not the fixture owner' unless st.uid == Process.uid
dst = File.lstat(file)
abort 'the direct path is not a plain file' unless dst.file?
abort 'the direct file lost its read-only mode' unless (dst.mode & 0o777) == 0o555
puts 'ok'
RUBY
  ) || fail "the archived direct path permissions are wrong: $out"
  assert_eq ok "$out" 'the archived folder blocks every other account on the direct path'
  out=$(/usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" -rguard - "$IN47_ROOT" "$IN47_ME" "$dir" <<'RUBY'
root, owner, dir = ARGV
g = UG::Guard.new(
  { 'account' => { 'name' => 'agent', 'owner' => owner, 'folder' => root } },
  users: { 'owner' => { uid: Process.uid, home: '/' }, 'agent' => nil, 'live' => nil }
)
[File.join(dir, 'current', 'demo'), File.join(dir, '2.0.0', 'demo')].each do |path|
  begin
    g.check_path!(path, id: 'guard-tool')
    abort "the guard accepted #{path}"
  rescue UG::Error => e
    unless e.code == 77 && e.id == 'guard-tool' && e.message.include?('is not readable by the agent')
      abort "wrong refusal #{e.code} #{e.id}: #{e.message}"
    end
  end
end
puts 'ok'
RUBY
  ) || fail "the production guard did not deny both archived paths: $out"
  assert_eq ok "$out" 'the production guard denies the agent on normal and direct archived paths with 77'
  assert_eq "$before" "$(tree_digest "$version")" 'the archive keeps the installed release intact'
  assert_eq keep "$(<"$IN47_TOOLS/keep.txt")" 'the archive keeps sibling files'
}

t_62_19() {
  c08_fixture
  local dir=$C08_ROOT/tools/demo version=$C08_ROOT/tools/demo/2.0.0
  local started=$C08_BASE/run-started calls=$C08_ROOT/installer.calls
  local before
  chmod 755 "$version" "$version/demo" || fail 'cannot reopen the release for the start marker'
  cat >"$version/demo" <<EOF
#!/bin/sh
printf 'ran\n' >'$started'
printf 'demo 2.0.0\n'
EOF
  chmod 555 "$version/demo" "$version" || fail 'cannot protect the tool release'
  before=$(tree_digest "$version") || fail 'cannot digest the installed release'
  g62B1_write_installer "$C08_ROOT"
  g62B1_c08_selection "$C08_COMMIT" 2.0.0 archived
  g62B1_c08_wish "$C08_COMMIT" 2.0.0 archived
  g62B1_tools_run "$C08_ROOT" 1000000 "$C08_BASE"
  assert_eq 0 "$g62B1_rc" "the archive wish is handled ($g62B1_err)"
  assert_eq archived "$(g62B1_res '.tools[0].text')" 'the root service reports the archive'
  assert_eq 700 "$(ug_mode "$dir")" 'the archived tool folder is closed'
  [[ ! -e $dir/current && ! -L $dir/current ]] || fail 'the archive left the managed current link'
  assert_eq 600 "$(ug_mode "$dir/.lifecycle.json")" 'the archive marker stays owner only'
  g62B1_runner_setup "$dir/current/demo"
  g62B1_runner_run ask
  assert_eq 2 "$g62B1_run_rc" "the managed start of an archived tool is refused ($g62B1_run_err)"
  [[ -n $g62B1_run_err ]] || fail 'the refused managed start gives no reason'
  assert_contains 'archived tool demo' "$g62B1_run_err" 'the managed start refusal names the archived tool'
  assert_contains 'reactivate it' "$g62B1_run_err" 'the managed start refusal says to reactivate the tool'
  [[ ! -e $started ]] || fail 'the archived tool program ran during the managed start'
  assert_eq 0 "$(g62B1_calls_file "$calls")" 'the refused archived start calls no installer'
  g62B1_runner_run --json ask
  assert_eq 2 "$g62B1_run_rc" 'the JSON managed start of an archived tool exits 2'
  assert_eq 2 "$(/usr/bin/jq -r '.runner_exit' "$C08_BASE/run-out")" 'the JSON refusal records runner exit 2'
  assert_eq attention "$(/usr/bin/jq -r '.result.state' "$C08_BASE/run-out")" 'the JSON refusal reports attention'
  assert_eq true "$(/usr/bin/jq -r '(.result.messages | length) > 0' "$C08_BASE/run-out")" \
    'the JSON refusal carries a message'
  [[ ! -e $started ]] || fail 'the archived tool program ran during the JSON managed start'
  assert_eq 0 "$(g62B1_calls_file "$calls")" 'the refused JSON archived start calls no installer'
  assert_eq 700 "$(ug_mode "$dir")" 'the refused start keeps the tool folder closed'
  assert_eq 600 "$(ug_mode "$dir/.lifecycle.json")" 'the refused start keeps the archive marker'
  [[ ! -e $dir/current && ! -L $dir/current ]] || fail 'the refused start recreated the current link'
  assert_eq "$before" "$(tree_digest "$version")" 'the refused start keeps the tool release intact'
}

t_62_22() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local digest recovery_before trial_before
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare the pending trial ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect the pending trial ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "create the pending trial for demo 2.0.0 ($C08_OUT)"
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the pending trial is at the trial stage'
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail 'the pending trial has no trial digest'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the trial release is current before the new request'
  assert_eq 'schema one' "$(<"$live")" 'the trial leaves live data unchanged'
  recovery_before=$(tree_digest "$C08_ROOT/recovery") || fail 'cannot digest the pending recovery state'
  trial_before=$(tree_digest "$C08_ROOT/trial") || fail 'cannot digest the isolated trial copy'
  g62B1_write_installer "$C08_ROOT"
  g62B1_c08_selection "$C08_COMMIT" 3.0.0 active
  g62B1_c08_wish "$C08_COMMIT" 3.0.0 active
  g62B1_tools_run "$C08_ROOT" 1000000 "$C08_BASE"
  assert_eq 0 "$g62B1_rc" "the new version wish during the trial is handled ($g62B1_err)"
  assert_eq done "$(g62B1_res .state)" 'the new version wish finishes with the refusal recorded'
  assert_eq 3.0.0 "$(g62B1_res '.tools[0].version')" 'the refusal names the new version'
  assert_eq 75 "$(g62B1_res '.tools[0].exit')" 'the new version request records exit 75'
  assert_contains 'trial in progress for demo@2.0.0; finish the trial decision' \
    "$(g62B1_res '.tools[0].text')" 'the pending trial refuses the second upgrade'
  assert_eq recovery "$(g62B1_res '.tools[0].stage')" 'the trial refusal records the recovery stage'
  assert_eq recovery-blocked "$(g62B1_res '.tools[0].error')" 'the trial refusal records recovery-blocked'
  assert_contains 'resolve the recovery state before installing' "$(g62B1_res '.tools[0].action')" \
    'the trial refusal gives the recovery action'
  assert_eq next-look "$(g62B1_res '.tools[0].retry')" 'the trial refusal is retried on the next look'
  assert_eq 0 "$(g62B1_calls_file "$C08_ROOT/installer.calls")" 'the pending trial does not call the installer'
  [[ ! -e $C08_ROOT/installer.started ]] || fail 'the pending trial started the installer for the new version'
  [[ ! -e $C08_ROOT/tools/demo/3.0.0 && ! -L $C08_ROOT/tools/demo/3.0.0 ]] ||
    fail 'the refused second upgrade installed the new version'
  assert_eq "$recovery_before" "$(tree_digest "$C08_ROOT/recovery")" \
    'the refused second upgrade keeps the recovery state and protected pair'
  assert_eq "$trial_before" "$(tree_digest "$C08_ROOT/trial")" 'the refused second upgrade keeps the trial copy'
  assert_eq "$digest" "$(c08_state '.tools.demo.pending.trial_digest')" 'the refused second upgrade keeps the trial digest'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.pending.version')" 'the refused second upgrade keeps the pending version'
  assert_eq trial "$(c08_state '.tools.demo.pending.stage')" 'the refused second upgrade keeps the pending trial stage'
  assert_eq 1.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the refused second upgrade keeps the accepted version'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the refused second upgrade keeps current unchanged'
  assert_eq 'schema one' "$(<"$live")" 'the refused second upgrade keeps live data unchanged'
}

g62B1_assert_held_result() {
  local what=$1
  assert_eq 0 "$g62B1_rc" "the held C selection is handled at $what ($g62B1_err)"
  assert_eq 3.0.0 "$(g62B1_res '.tools[0].version')" "the held refusal names C at $what"
  assert_eq 2 "$(g62B1_res '.tools[0].exit')" "the held refusal records exit 2 at $what"
  assert_contains 'rejected selection held for demo@3.0.0; resolve it explicitly' \
    "$(g62B1_res '.tools[0].text')" "the held refusal names the rejected C at $what"
  assert_eq recovery "$(g62B1_res '.tools[0].stage')" "the held refusal records the recovery stage at $what"
  assert_eq selection-held "$(g62B1_res '.tools[0].error')" "the held refusal records selection-held at $what"
  assert_contains 'resolve the held selection with ug-recover' "$(g62B1_res '.tools[0].action')" \
    "the held refusal gives the resolve action at $what"
  assert_eq next-look "$(g62B1_res '.tools[0].retry')" "the held refusal keeps next-look at $what"
  assert_eq 0 "$(g62B1_calls_file "$C08_ROOT/installer.calls")" "the held refusal calls no installer at $what"
  [[ ! -e $C08_ROOT/installer.started ]] || fail "the held refusal started the installer at $what"
}

t_62_23() {
  c08_fixture
  local live=$C08_HOME/.local/state/ug-data/demo/sessions/history
  local digest failed recovery_before c_before
  mkdir -p "$C08_ROOT/tools/demo/3.0.0" || fail 'cannot make the third tool version folder'
  c08_write_tool 3.0.0
  printf 'turn 1\n' >"$live" || fail 'cannot seed the B session data'
  chmod 644 "$live" || fail 'cannot protect the B session data'
  c08_write_trial_abc "$C08_ROOT/config/$C08_COMMIT/trial.sh"
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "prepare B ($C08_OUT)"
  c08_run protect --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "protect B ($C08_OUT)"
  c08_run try --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "try B ($C08_OUT)"
  digest=$(c08_state '.tools.demo.pending.trial_digest')
  [[ $digest =~ ^[0-9a-f]{64}$ ]] || fail 'the B trial has no trial digest'
  c08_run accept --tool demo --version 2.0.0 --confirm "$digest" --json
  assert_eq 0 "$C08_RC" "accept B ($C08_OUT)"
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'B is accepted'
  c08_run prepare --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "prepare C ($C08_OUT)"
  c08_run protect --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "protect C ($C08_OUT)"
  c08_run try --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "try C ($C08_OUT)"
  c08_run revert --tool demo --version 3.0.0 --json
  assert_eq 0 "$C08_RC" "reject C and restore B ($C08_OUT)"
  assert_eq 3.0.0 "$(c08_state '.tools.demo.held.version')" 'the rejected C selection is held'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'B stays accepted after rejecting C'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'B stays current after rejecting C'
  assert_eq "$(printf 'turn 1\nturn 2')" "$(<"$live")" 'the live session stays on B after rejecting C'
  failed=$(c08_failed_path 3.0.0) || fail 'the rejected C work was not preserved'
  [[ -d $failed && ! -L $failed ]] || fail 'the rejected C folder is missing'
  recovery_before=$(tree_digest "$C08_ROOT/recovery") || fail 'cannot digest the held recovery state'
  c_before=$(tree_digest "$C08_ROOT/tools/demo/3.0.0") || fail 'cannot digest the stored C release'
  g62B1_write_installer "$C08_ROOT"
  g62B1_c08_selection "$C08_COMMIT" 3.0.0 active
  g62B1_c08_wish "$C08_COMMIT" 3.0.0 active
  g62B1_tools_run "$C08_ROOT" 1000000 "$C08_BASE"
  g62B1_assert_held_result 'the first controller look'
  g62B1_tools_run "$C08_ROOT" 1000001 "$C08_BASE"
  g62B1_assert_held_result 'the first controller restart'
  mkdir -p "$C08_ROOT/config/$C08_COMMIT2" || fail 'cannot make the new config commit folder'
  chmod 755 "$C08_ROOT/config/$C08_COMMIT2" || fail 'cannot set the new config commit mode'
  g62B1_c08_selection "$C08_COMMIT2" 3.0.0 active
  g62B1_c08_wish "$C08_COMMIT2" 3.0.0 active
  g62B1_tools_run "$C08_ROOT" 1000002 "$C08_BASE"
  g62B1_assert_held_result 'the sync and second controller restart'
  assert_eq "$C08_COMMIT2" "$(g62B1_res .commit)" 'the held refusal is reported for the synced commit'
  assert_eq "$recovery_before" "$(tree_digest "$C08_ROOT/recovery")" \
    'the held C refusal keeps the recovery state and failed work'
  assert_eq "$c_before" "$(tree_digest "$C08_ROOT/tools/demo/3.0.0")" 'the held C refusal leaves the stored release unchanged'
  assert_eq 2.0.0 "$(readlink "$C08_ROOT/tools/demo/current")" 'the held C refusal keeps B current'
  assert_eq 2.0.0 "$(c08_state '.tools.demo.accepted.version')" 'the held C refusal keeps B accepted'
  assert_eq 3.0.0 "$(c08_state '.tools.demo.held.version')" 'the held C refusal keeps the hold'
  assert_eq "$(printf 'turn 1\nturn 2')" "$(<"$live")" 'the held C refusal keeps the live session on B'
  [[ -d $failed && ! -L $failed ]] || fail 'the held C refusal removed the preserved C work'
}

t_62_59() {
  ug_mktemp_dir
  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$UG_TMPDIR" <<'RUBY'
require 'digest'
require 'fileutils'
require File.join(ARGV[0], 'lib', 'recovery')
base = ARGV[1]
root = File.join(base, 'root')
home = File.join(base, 'home')
source = File.join(base, 'source')
sessions = File.join(source, 'sessions')
FileUtils.mkdir_p([root, home, sessions])
[root, home, source, sessions].each { |path| File.chmod(0o755, path) }
payload = 'x' * (4 * 1024 * 1024)
file = File.join(sessions, 'history')
File.binwrite(file, payload)
st = File.stat(file)
entry = {
  'path' => 'sessions/history', 'type' => 'file', 'size' => st.size, 'mode' => 0o644,
  'uid' => st.uid, 'gid' => st.gid, 'sha256' => Digest::SHA256.hexdigest(payload)
}
target = File.join(base, 'target')
File.write(target, 'keep')
File.symlink(target, File.join(home, 'sessions'))
rec = UG::Recovery.new(root: root, test_mode: true, home: home)
rec.instance_variable_set(:@home, home)
rec.instance_variable_set(:@root_mode, true)
rec.instance_variable_set(:@in_account, false)
rec.instance_variable_set(:@account_uid, Process.uid)
rec.instance_variable_set(:@account_gid, Process.gid)
begin
  rec.copy_tree(source, [entry], home,
                rel_paths: ['sessions'], reader: :local, writer: :account,
                file_mode: ->(e) { e['mode'] }, max_bytes: 64 * 1024 * 1024, error_code: 1)
  abort 'the copy accepted a symlink target'
rescue UG::Error => error
  abort "wrong child error #{error.code} #{error.id}: #{error.message}" unless
    error.code == 77 && error.id == 'unsafe' &&
    error.message == 'symlink in the data boundary at sessions; replace it with a real path'
end
abort 'the symlink target changed' unless File.read(target) == 'keep'
puts 'ok'
RUBY
  ) || fail "the account writer symlink refusal failed: $out"
  assert_eq ok "$out" 'a symlink target fails the account write with the child error'
}
