# shellcheck shell=bash

p62_main_next() {
  printf 'places:\n  - from: item.txt\n    to: item.txt\n' >"$CS_WORK/places.yml" || fail 'cannot write main places.yml'
  printf 'main\n' >"$CS_WORK/item.txt" || fail 'cannot write main item'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add main files'
  cs_git -C "$CS_WORK" commit -q -m main || fail 'cannot commit main'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" main || fail 'cannot push main'
  P62_MAIN=$(cs_git --git-dir="$CS_REMOTE" rev-parse main) || fail 'cannot read the main tip'
  cs_git -C "$CS_WORK" checkout -q -b next || fail 'cannot make the next branch'
  printf 'next\n' >"$CS_WORK/item.txt" || fail 'cannot write next item'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add next files'
  cs_git -C "$CS_WORK" commit -q -m next || fail 'cannot commit next'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" next || fail 'cannot push next'
  P62_NEXT=$(cs_git --git-dir="$CS_REMOTE" rev-parse next) || fail 'cannot read the next tip'
}

t_62_1() {
  cs_fixture
  p62_main_next
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" next
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the initial next delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$P62_NEXT" "$(readlink "$current")" 'the initial next delivery points at the next tip'
  assert_eq next "$(<"$CS_PROD/agent-home/item.txt")" 'the initial next delivery placed next content'
  cs_prod_config "file://$CS_REMOTE" __none__
  cs_prod_run --json
  assert_eq 78 "$CS_PROD_RC" "a missing branch is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq settings "$(cs_file_get "$CS_PROD_JSON" id)" 'a missing branch names a settings error'
  assert_contains 'missing branch' "$(cs_file_get "$CS_PROD_JSON" text)" 'a missing branch names the missing branch'
  assert_eq "$P62_NEXT" "$(readlink "$current")" 'a missing branch keeps the previous delivery'
  assert_eq next "$(<"$CS_PROD/agent-home/item.txt")" 'a missing branch keeps the previous placed content'
  [[ $(readlink "$current") != "$P62_MAIN" ]] || fail 'a missing branch fell back to main'
}

t_62_2() {
  cs_fixture
  printf 'places:\n  - from: item.txt\n    to: item.txt\n' >"$CS_WORK/places.yml" || fail 'cannot write places.yml'
  printf 'one\n' >"$CS_WORK/item.txt" || fail 'cannot write item.txt'
  cs_publish one
  local tip=$CS_TIP
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the initial delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$tip" "$(readlink "$current")" 'the initial delivery points at the first commit'
  assert_eq one "$(<"$CS_PROD/agent-home/item.txt")" 'the initial delivery placed the content'
  local before
  before=$(tree_digest "$CS_PROD/config")
  cs_prod_config "file://$CS_REMOTE" main
  printf 'unknown_field: 1\n' >>"$CS_PROD_CONFIG" || fail 'cannot add an unknown host field'
  cs_prod_run --json
  assert_eq 78 "$CS_PROD_RC" "an unknown host field is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq settings "$(cs_file_get "$CS_PROD_JSON" id)" 'an unknown host field names a settings error'
  assert_contains 'unknown field host.unknown_field' "$(cs_file_get "$CS_PROD_JSON" text)" 'an unknown host field is named'
  assert_eq "$tip" "$(readlink "$current")" 'invalid host.yml keeps the active delivery'
  assert_eq one "$(<"$CS_PROD/agent-home/item.txt")" 'invalid host.yml keeps the placed content'
  assert_eq "$before" "$(tree_digest "$CS_PROD/config")" 'invalid host.yml leaves the config store unchanged'
}

t_62_3() {
  cs_fixture
  p62_main_next
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" next
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the initial next delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$P62_NEXT" "$(readlink "$current")" 'the initial delivery points at the next tip'
  assert_eq next "$(<"$CS_PROD/agent-home/item.txt")" 'the initial delivery placed next content'
  local before
  before=$(tree_digest "$CS_PROD/config")
  cs_prod_config "file://$CS_REMOTE" missing-branch
  cs_prod_run --json
  assert_eq 78 "$CS_PROD_RC" "a missing remote branch is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq source-branch-missing "$(cs_file_get "$CS_PROD_JSON" id)" 'a missing remote branch names the branch error'
  assert_contains 'does not have the configured branch' "$(cs_file_get "$CS_PROD_JSON" text)" 'a missing remote branch identifies the branch refusal'
  assert_eq "$P62_NEXT" "$(readlink "$current")" 'a missing remote branch keeps the last delivery'
  assert_eq next "$(<"$CS_PROD/agent-home/item.txt")" 'a missing remote branch keeps the last content'
  assert_eq "$before" "$(tree_digest "$CS_PROD/config")" 'a missing remote branch leaves the config store unchanged'
  [[ $(readlink "$current") != "$P62_MAIN" ]] || fail 'a missing remote branch guessed main'
}

t_62_4() {
  cs_fixture
  printf 'places:\n  - from: item.txt\n    to: item.txt\n' >"$CS_WORK/places.yml" || fail 'cannot write places.yml'
  printf 'one\n' >"$CS_WORK/item.txt" || fail 'cannot write item.txt'
  cs_publish one
  local tip=$CS_TIP
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the initial delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$tip" "$(readlink "$current")" 'the initial delivery points at the first commit'
  assert_eq one "$(<"$CS_PROD/agent-home/item.txt")" 'the initial delivery placed the content'
  local before
  before=$(tree_digest "$CS_PROD/config")
  mv "$CS_REMOTE" "$CS_REMOTE.offline" || fail 'cannot take the remote offline'
  cs_prod_run --json
  assert_eq 69 "$CS_PROD_RC" "an unreachable remote is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq source-unreachable "$(cs_file_get "$CS_PROD_JSON" id)" 'an unreachable remote names the source error'
  assert_contains 'cannot fetch the source' "$(cs_file_get "$CS_PROD_JSON" text)" 'an unreachable remote says the fetch failed'
  assert_contains 'check the network and the source login' "$(cs_file_get "$CS_PROD_JSON" do)" 'an unreachable remote gives the next step'
  assert_eq "$tip" "$(readlink "$current")" 'an unreachable remote keeps the previous delivery'
  assert_eq one "$(<"$CS_PROD/agent-home/item.txt")" 'an unreachable remote keeps the placed content'
  assert_eq "$before" "$(tree_digest "$CS_PROD/config")" 'an unreachable remote leaves the config store unchanged'
}

t_62_5() {
  cs_fixture
  printf 'places:\n  - from: item.txt\n    to: item.txt\n' >"$CS_WORK/places.yml" || fail 'cannot write places.yml'
  printf 'one\n' >"$CS_WORK/item.txt" || fail 'cannot write item.txt'
  cs_publish one
  local tip=$CS_TIP
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cs_prod_run --json
  assert_eq 0 "$CS_PROD_RC" "the initial delivery works: $CS_PROD_OUT"
  local current=$CS_PROD/config/current
  assert_eq "$tip" "$(readlink "$current")" 'the initial delivery points at the first commit'
  assert_eq one "$(<"$CS_PROD/agent-home/item.txt")" 'the initial delivery placed the content'
  local before
  before=$(tree_digest "$CS_PROD/config")
  local base
  base=$(cd "$CS_BASE" && pwd -P) || fail 'cannot resolve the fixture base'
  local fake=$base/sleep-git pid1=$base/pid1 pid2=$base/pid2
  printf '%s\n' '#!/bin/sh' "echo \$\$ > '$pid1'" 'sleep 30 &' "echo \$! > '$pid2'" 'wait' >"$fake" ||
    fail 'cannot write the slow fake git'
  chmod +x "$fake" || fail 'cannot make the slow fake git executable'
  cat >"$base/patch-source.rb" <<'RUBY' || fail 'cannot write the source patch helper'
path, gitbin = ARGV
text = File.read(path)
text = text.sub('FETCH_TIMEOUT = 60', 'FETCH_TIMEOUT = 1')
text = text.sub("GIT_BIN = '/usr/bin/git'", "GIT_BIN = '#{gitbin}'")
abort 'timeout constant was not patched' unless text.include?('FETCH_TIMEOUT = 1')
abort 'git binary was not patched' unless text.include?("GIT_BIN = '#{gitbin}'")
File.write(path, text)
RUBY
  /usr/bin/ruby "$base/patch-source.rb" "$CS_PROD/lib/source.rb" "$fake" || fail 'cannot patch the staged source timeout'
  local started=$SECONDS
  cs_prod_run --json
  local elapsed=$((SECONDS - started))
  assert_eq 124 "$CS_PROD_RC" "a slow fetch times out: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq source-timeout "$(cs_file_get "$CS_PROD_JSON" id)" 'a slow fetch names the timeout error'
  assert_contains 'timed out' "$(cs_file_get "$CS_PROD_JSON" text)" 'a slow fetch says the fetch timed out'
  ((elapsed < 10)) || fail "the timeout took ${elapsed}s"
  assert_eq "$tip" "$(readlink "$current")" 'a timed-out fetch keeps the previous delivery'
  assert_eq one "$(<"$CS_PROD/agent-home/item.txt")" 'a timed-out fetch keeps the placed content'
  assert_eq "$before" "$(tree_digest "$CS_PROD/config")" 'a timed-out fetch leaves the config store unchanged'
  local p1 p2 p
  p1=$(<"$pid1")
  p2=$(<"$pid2")
  for p in "$p1" "$p2"; do
    if kill -0 "$p" 2>/dev/null; then
      kill -KILL "$p" 2>/dev/null || true
      fail 'the timed-out git process still runs'
    fi
  done
}

t_62_6() {
  cs_fixture
  cs_git -C "$CS_WORK" commit -q --allow-empty -m empty || fail 'cannot make an empty commit'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" main || fail 'cannot push the empty commit'
  local tip
  tip=$(cs_git --git-dir="$CS_REMOTE" rev-parse main) || fail 'cannot read the empty tip'
  cs_prod_install
  cs_prod_config "file://$CS_REMOTE" main
  cs_prod_run --json
  assert_eq 78 "$CS_PROD_RC" "an empty remote repository is refused: $CS_PROD_OUT"
  cs_save_prod_out
  assert_eq source-root "$(cs_file_get "$CS_PROD_JSON" id)" 'an empty remote repository names the missing root'
  assert_contains 'required root missing' "$(cs_file_get "$CS_PROD_JSON" text)" 'an empty remote repository says the root is missing'
  assert_contains 'push required declarations' "$(cs_file_get "$CS_PROD_JSON" do)" 'an empty remote repository gives the next step'
  [[ ! -e "$CS_PROD/config/current" && ! -L "$CS_PROD/config/current" ]] || fail 'an empty remote repository created a delivery'
  [[ ! -e "$CS_PROD/config/$tip" ]] || fail 'an empty remote repository stored a commit folder'
  [[ ! -e "$CS_PROD/agent-home" ]] || fail 'an empty remote repository created an agent home'
}

t_62_7() {
  cs_fixture
  mkdir -p "$CS_WORK/bin" || fail 'cannot make the work bin folder'
  printf 'a\n' >"$CS_WORK/a.txt" || fail 'cannot write a.txt'
  printf '#!/bin/sh\nexit 0\n' >"$CS_WORK/bin/run" || fail 'cannot write bin/run'
  chmod 755 "$CS_WORK/bin/run" || fail 'cannot make bin/run executable'
  printf 'places:\n  - from: a.txt\n    to: .config/a.txt\n  - from: bin/run\n    to: .config/bin/run\n' >"$CS_WORK/places.yml" ||
    fail 'cannot write places.yml'
  printf 'format: 1\nservices:\n  - name: one\n    run: ["store:bin/run"]\n    as: owner\n    when: always\n' >"$CS_WORK/services.yml" ||
    fail 'cannot write services.yml'
  cs_git -C "$CS_WORK" add -A || fail 'cannot add the first files'
  cs_git -C "$CS_WORK" commit -q -m first || fail 'cannot commit the first files'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" main || fail 'cannot push the first files'
  local tip1
  tip1=$(cs_git --git-dir="$CS_REMOTE" rev-parse main) || fail 'cannot read the first tip'
  local base
  base=$(cd "$CS_BASE" && pwd -P) || fail 'cannot resolve the fixture base'
  local owner_home=$base/fake-owner-home agent_home=$base/fake-agent-home
  local stub=$base/stub-bin lstate=$base/launchd-state etc=$base/fake-etc.rb
  mkdir -p "$owner_home" "$agent_home" "$stub" "$lstate" || fail 'cannot make the service fixture folders'
  chmod 700 "$owner_home" "$agent_home" "$lstate" || fail 'cannot close the fake home folders'
  chmod 755 "$stub" || fail 'cannot open the stub folder'
  cat >"$etc" <<'RUBY' || fail 'cannot write the fake Etc helper'
require 'etc'
module Etc
  class << self
    alias_method :__p62_getpwuid, :getpwuid
    alias_method :__p62_getpwnam, :getpwnam
    def getpwuid(uid = Process.uid)
      if uid == Process.uid
        return Struct.new(:name, :dir, :uid).new('owner', ENV.fetch('P62_OWNER_HOME'), Process.uid)
      end
      __p62_getpwuid(uid)
    end
    def getpwnam(name)
      if name == 'owner'
        return Struct.new(:name, :dir, :uid).new('owner', ENV.fetch('P62_OWNER_HOME'), Process.uid)
      elsif name == 'underground'
        return Struct.new(:name, :dir, :uid).new('underground', ENV.fetch('P62_AGENT_HOME'), Process.uid)
      end
      __p62_getpwnam(name)
    end
  end
end
RUBY
  cat >"$stub/launchctl" <<'SH' || fail 'cannot write the launchctl stub'
#!/bin/bash
st=$P62_LAUNCHD_STATE
key() { printf '%s' "$1" | tr '/.' '__'; }
case $1 in
  print)
    k=$(key "$2")
    [[ -f "$st/loaded/$k" ]] || { echo "Could not find service"; exit 113; }
    echo "  state = running"
    echo "  pid = 4242"
    exit 0 ;;
  enable|disable|kickstart) exit 0 ;;
  bootstrap)
    k=$(key "$2/$(basename "$3" .plist)")
    mkdir -p "$st/loaded"
    : >"$st/loaded/$k"
    exit 0 ;;
  bootout)
    k=$(key "$2")
    rm -f "$st/loaded/$k"
    exit 0 ;;
  *) exit 1 ;;
esac
SH
  chmod 755 "$stub/launchctl" || fail 'cannot make the launchctl stub executable'
  cs_prod_install
  printf 'account:\n  name: underground\n  owner: owner\n  folder: %s\n  login_keys:\n    - %s\nsource: file://%s\nbranch: main\n' \
    "$CS_PROD" "$CS_PUBKEY" "$CS_REMOTE" >"$CS_PROD_CONFIG" || fail 'cannot write the production host config'
  chmod 600 "$CS_PROD_CONFIG" || fail 'cannot close the production host config'
  printf '{"format":1,"enabled":["one"]}\n' >"$CS_PROD_OWNER/services.state.json" ||
    fail 'cannot enable the service'
  chmod 600 "$CS_PROD_OWNER/services.state.json" || fail 'cannot close the service state file'
  local rc=0 out
  out=$(PATH="$stub:$PATH" P62_OWNER_HOME="$owner_home" P62_AGENT_HOME="$agent_home" \
    P62_LAUNCHD_STATE="$lstate" SV_OWNER_HOME="$owner_home" SV_AS=owner \
    /usr/bin/ruby -r "$etc" "$CS_PROD_BIN" --config "$CS_PROD_CONFIG" --json 2>"$base/sync.err") || rc=$?
  assert_eq 0 "$rc" "the initial production delivery works: $out $(<"$base/sync.err")"
  local current=$CS_PROD/config/current link=$CS_PROD/agent-home/.config/a.txt
  local plist=$owner_home/Library/LaunchAgents/underground.svc.one.plist
  local loaded=$lstate/loaded/user_$(id -u)_underground_svc_one
  assert_eq "$tip1" "$(readlink "$current")" 'the initial delivery points at the first commit'
  [[ -L $link ]] || fail 'the initial delivery did not create the link'
  assert_eq "$CS_PROD/config/current/a.txt" "$(readlink "$link")" 'the link points at the stored file'
  assert_eq a "$(<"$link")" 'the link reads the stored content'
  [[ -f $plist && ! -L $plist ]] || fail "the initial delivery did not write the service plist: $out"
  assert_contains 'underground.svc.one' "$(<"$plist")" 'the service plist names the service label'
  [[ -f $loaded ]] || fail 'the initial delivery did not load the service job'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["jobs"].is_a?(Hash) && d["jobs"].key?("one"))' \
    "$CS_PROD_OWNER/services.applied.json" || fail 'the initial delivery did not record the applied job'
  local tree_before
  tree_before=$(tree_digest "$CS_PROD/config")
  local plist_copy=$base/one.plist
  cp "$plist" "$plist_copy" || fail 'cannot save the service plist'
  rm "$CS_WORK/places.yml" || fail 'cannot remove places.yml from the work tree'
  cs_git -C "$CS_WORK" add -A || fail 'cannot stage the missing places.yml'
  cs_git -C "$CS_WORK" commit -q -m 'missing places' || fail 'cannot commit the missing places.yml'
  cs_git -C "$CS_WORK" push -q "$CS_REMOTE" main || fail 'cannot push the missing places.yml'
  local tip2
  tip2=$(cs_git --git-dir="$CS_REMOTE" rev-parse main) || fail 'cannot read the second tip'
  rc=0
  out=$(PATH="$stub:$PATH" P62_OWNER_HOME="$owner_home" P62_AGENT_HOME="$agent_home" \
    P62_LAUNCHD_STATE="$lstate" SV_OWNER_HOME="$owner_home" SV_AS=owner \
    /usr/bin/ruby -r "$etc" "$CS_PROD_BIN" --config "$CS_PROD_CONFIG" --json 2>"$base/sync2.err") || rc=$?
  assert_eq 78 "$rc" "a missing places.yml is refused: $out $(<"$base/sync2.err")"
  printf '%s' "$out" >"$base/out2.json" || fail 'cannot save the refusal output'
  assert_eq places-invalid "$(cs_file_get "$base/out2.json" id)" 'a missing places.yml names the places error'
  assert_contains 'missing places.yml' "$(cs_file_get "$base/out2.json" text)" 'a missing places.yml names the missing file'
  assert_contains 'restore places.yml or approve withdrawal' "$(cs_file_get "$base/out2.json" do)" 'a missing places.yml gives the next step'
  assert_eq "$tip1" "$(readlink "$current")" 'a missing places.yml keeps the current delivery'
  assert_eq "$tree_before" "$(tree_digest "$CS_PROD/config")" 'a missing places.yml leaves the config store unchanged'
  [[ -L $link ]] || fail 'a missing places.yml removed the existing link'
  assert_eq a "$(<"$link")" 'a missing places.yml keeps the existing link readable'
  [[ -f $plist && ! -L $plist ]] || fail 'a missing places.yml removed the existing service plist'
  cmp -s "$plist_copy" "$plist" || fail 'a missing places.yml changed the existing service plist'
  [[ -f $loaded ]] || fail 'a missing places.yml unloaded the existing service job'
  /usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d["jobs"].is_a?(Hash) && d["jobs"].key?("one") && d["jobs"]["one"]["commit"] == ARGV[1])' \
    "$CS_PROD_OWNER/services.applied.json" "$tip1" || fail 'a missing places.yml changed the applied job'
  [[ ! -e "$CS_PROD/owner/services/$tip2.json" ]] || fail 'a missing places.yml wrote a manifest for the refused commit'
  [[ ! -d "$CS_PROD/config/$tip2" ]] || fail 'a missing places.yml stored the refused commit'
}
