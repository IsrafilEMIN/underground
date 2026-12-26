# shellcheck shell=bash

us_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=ug-test -c user.email=ug-test@example.invalid "$@"
}

us_fixture() {
  local line
  ug_mktemp_dir
  US_SRC=$UG_TMPDIR/src
  US_HOME=$UG_TMPDIR/home
  US_ROOT=$UG_TMPDIR/root
  US_AGENT=$UG_TMPDIR/agent
  US_STUBS=$UG_TMPDIR/stubs
  US_SOURCES=$US_HOME/.local/share/underground/sources
  mkdir -p "$US_SRC/host/bin" "$US_ROOT/code/bin" "$US_AGENT" "$US_STUBS" "${US_SOURCES%/*}" || fail 'cannot make the fixture dirs'
  cp "$UG_REPO_ROOT/host/bin/ug-sync" "$US_SRC/host/bin/ug-sync" &&
    cp -R "$UG_REPO_ROOT/host/lib" "$US_SRC/host/lib" || fail 'cannot copy ug-sync and its libraries'
  # root= moves to scratch so the unpack helper is a stub.
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == root=* ]] && line="root=$US_ROOT"
    printf '%s\n' "$line"
  done <"$UG_REPO_ROOT/host/facts" >"$US_SRC/host/facts" || fail 'cannot write the scratch facts'
  # sudo -n -u <agent> <unpack> <target> [<key>]: record a write, run the helper as this user.
  cat >"$US_STUBS/sudo" <<EOF
#!/bin/sh
[ "\$1" = -n ] && [ "\$2" = -u ] || exit 1
pwd >>"$UG_TMPDIR/sudo.pwd"
[ "\${5:-}" = --current ] || printf '%s\n' "\$3" >>"$UG_TMPDIR/sudo.users"
shift 3
exec "\$@"
EOF
  cat >"$US_ROOT/code/bin/agent-unpack" <<EOF
#!/bin/sh
[ "\$#" = 3 ] && [ "\$1" = --current ] && exit 1
if [ "\$1" = --place ]; then
  mkdir -p "$US_AGENT" && tar -xf - -C "$US_AGENT"
else
  mkdir -p "$US_AGENT/\$1" && tar -xf - -C "$US_AGENT/\$1"
fi
EOF
  chmod +x "$US_STUBS/sudo" "$US_ROOT/code/bin/agent-unpack"
}

us_repo() {
  local repo=$US_HOME/repos/alpha
  mkdir -p "$repo" || fail 'cannot make the source repo'
  printf 'committed\n' >"$repo/a.txt"
  us_git -C "$repo" init -q -b main && us_git -C "$repo" add a.txt && us_git -C "$repo" commit -q -m one ||
    fail 'cannot commit in the source repo'
  printf 'uncommitted\n' >"$repo/a.txt"
}

us_run() {
  us_rc=0
  HOME=$US_HOME PATH=$US_STUBS:/usr/bin:/bin "$US_SRC/host/bin/ug-sync" 2>"$UG_TMPDIR/err" || us_rc=$?
  us_err=$(cat "$UG_TMPDIR/err")
}

us_unpack() {
  ug_shared_programs "$US_ROOT/code/bin"
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$US_ROOT/code/bin/agent-unpack" AGENT_HOME="$US_AGENT" &&
    chmod +x "$US_ROOT/code/bin/agent-unpack" || fail 'cannot make the unpack helper executable'
}



us_inodes() {
  local dir=$1
  (
    cd "$dir" || exit 1
    find . -print | LC_ALL=C sort | while IFS= read -r p; do
      ls -di "$p"
    done
  )
}

us_run_env() {
  us_rc=0
  env -i HOME="$US_HOME" PATH="$US_STUBS:/usr/bin:/bin" TMPDIR="$UG_TMPDIR" \
    "$US_SRC/host/bin/ug-sync" "$@" 2>"$UG_TMPDIR/err" || us_rc=$?
  us_err=$(cat "$UG_TMPDIR/err")
}

us_package_file() {
  /usr/bin/ruby -rjson -rbase64 -e 'print Base64.strict_decode64(JSON.parse(File.read(ARGV[0]))["files"].fetch(ARGV[1]))' "$1" "$2"
}

us_yaml_json() {
  /usr/bin/ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' "$1"
}

t_6_1() {
  us_fixture
  us_repo
  cat >"$US_SOURCES" <<'EOF'
~/repos/alpha .agents/alpha
EOF
  us_run
  assert_eq 0 "$us_rc" "ug-sync with one good source exits 0 ($us_err)"
  assert_eq committed "$(cat "$US_AGENT/.agents/alpha/a.txt" 2>/dev/null)" 'the agent target holds the committed file, not the working copy'
  assert_eq ugagent "$(cat "$UG_TMPDIR/sudo.users")" 'the unpack helper runs once, as the agent user'
  assert_contains 'ug-sync: synced ugagent:.agents/alpha' "$us_err" 'the log names the synced target'
}

t_6_2() {
  us_fixture
  us_run
  assert_eq "$ug_exit_settings" "$us_rc" 'ug-sync with no sources file ends with wrong settings'
  assert_contains "no $US_SOURCES; run host/bin/ug-setup" "$us_err" 'the log names the missing sources file'
  assert_eq no "$([[ -e $UG_TMPDIR/sudo.users ]] && echo yes || echo no)" 'nothing is unpacked'
  : >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "the same fixture with an empty sources file exits 0 ($us_err)"
}

t_6_9() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config
  mkdir -p "$cfg/harnesses/omp" "$cfg/harnesses/opencode" "$cfg/harnesses/claude"
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf 'memory:\n  backend: root\n' >"$cfg/config.yml"
  printf 'memory:\n  backend: omp\n' >"$cfg/harnesses/omp/config.yml"
  printf '{"theme":"dark-poimandres"}\n' >"$cfg/harnesses/opencode/opencode.jsonc"
  printf '{"permissions":{"allow":[]}}\n' >"$cfg/harnesses/claude/settings.json"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the retired-target fixture'
  cat >"$US_SOURCES" <<'EOF'
~/repos/agent-config .omp/agent
~/repos/retired-opencode .config/opencode
~/repos/retired-claude .claude
EOF
  us_run
  assert_eq 0 "$us_rc" "ug-sync ignores retired targets in an existing source list ($us_err)"
  assert_eq $'memory:\n  backend: omp' "$(cat "$US_AGENT/.omp/agent/config.yml")" \
    'the omp target prefers harnesses/omp/config.yml'
  assert_eq '# shared rules' "$(cat "$US_AGENT/.agents/AGENTS.md")" 'the shared AGENTS.md is placed at .agents'
  assert_eq no "$([[ -e $US_AGENT/.config/opencode || -e $US_AGENT/.claude ]] && echo yes || echo no)" \
    'retired targets write nothing'
  assert_eq no "$(grep -qE 'synced ugagent:\.(config/opencode|claude)' <<<"$us_err" && echo yes || echo no)" \
    'the log names no retired target'
}

t_6_10() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config om
  mkdir -p "$cfg/harnesses/omp/themes"
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf 'memory:\n  backend: omp\n' >"$cfg/harnesses/omp/config.yml"
  printf 'bindings:\n  - ctrl+x\n' >"$cfg/harnesses/omp/keybindings.yml"
  printf 'theme: omp\n' >"$cfg/harnesses/omp/themes/omp.yml"
  printf 'secret\n' >"$cfg/harnesses/omp/.secret"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the omp harness fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync installs the omp harness entries ($us_err)"
  om=$US_AGENT/.omp/agent
  assert_eq $'memory:\n  backend: omp' "$(cat "$om/config.yml")" \
    'the omp harness config replaces the root copy'
  assert_eq $'bindings:\n  - ctrl+x' "$(cat "$om/keybindings.yml")" \
    'the omp harness keybindings are installed'
  assert_eq 'theme: omp' "$(cat "$om/themes/omp.yml")" \
    'the omp harness directories are installed'
  assert_eq no "$([[ -e $om/.secret ]] && echo yes || echo no)" \
    'the omp harness dotfiles are skipped'
  assert_eq no "$([[ -e $om/harnesses ]] && echo yes || echo no)" \
    'the omp target does not install the repository harness layout'
}

t_6_11() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config arkan=$US_HOME/repos/arkan
  mkdir -p "$cfg" "$arkan/skills/dream-review"
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf '~/repos/arkan\n' >"$cfg/skill-repos"
  printf -- '---\nname: dream-review\ndescription: review the dream\n---\n# Dream review\n' >"$arkan/skills/dream-review/SKILL.md"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the skill fixture'
  us_git -C "$arkan" init -q -b main && us_git -C "$arkan" add . && us_git -C "$arkan" commit -q -m init ||
    fail 'cannot commit the arkan fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync auto-adds the skill-repos target ($us_err)"
  assert_eq yes "$([[ -f $US_AGENT/.agents/arkan/skills/dream-review/SKILL.md ]] && echo yes || echo no)" \
    'the skill repo is installed under .agents'
  assert_contains 'ug-sync: synced ugagent:.agents/arkan' "$us_err" 'the log names the agents target'
}

us_config_with_home() {
  local cfg=$US_HOME/repos/agent-config
  mkdir -p "$cfg/home/personal-agent/personal-finance" || fail 'cannot make the agent-config fixture'
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf 'reply in lowercase\n' >"$cfg/RULES.md"
  printf '# Watchdog notes\nwatch comments\n' >"$cfg/WATCHDOG.md"
  printf '# index\n' >"$cfg/home/personal-agent/AGENTS.md"
  printf '# receipts\n' >"$cfg/home/personal-agent/personal-finance/AGENTS.md"
  [[ -z ${1:-} ]] || { mkdir -p "$cfg/home/${1%/*}" && printf 'x\n' >"$cfg/home/$1"; } || fail "cannot write home/$1"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the agent-config fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
}

t_6_16() {
  us_fixture
  us_config_with_home
  local cfg=$US_HOME/repos/agent-config tool
  tool=$cfg/home/personal-agent/haircut/run.sh
  mkdir -p "${tool%/*}" || fail 'cannot make the executable home folder'
  printf '#!/bin/sh\necho haircut\n' >"$tool"
  chmod 755 "$tool" || fail 'cannot make the home script executable'
  us_git -C "$cfg" add -A && us_git -C "$cfg" commit -q -m executable ||
    fail 'cannot commit the executable home file'
  assert_eq 100755 "$(us_git -C "$cfg" ls-tree HEAD "${tool#"$cfg/"}" | awk '{print $1}')" \
    'the commit records the home script executable'
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "ug-sync places the home files ($us_err)"
  assert_eq '# shared rules' "$(cat "$US_AGENT/.agents/AGENTS.md" 2>/dev/null)" 'the root AGENTS.md is placed at .agents/AGENTS.md'
  assert_eq 'reply in lowercase' "$(cat "$US_AGENT/.agents/RULES.md" 2>/dev/null)" 'the root RULES.md is placed at .agents/RULES.md'
  assert_eq $'# Watchdog notes\nwatch comments' "$(cat "$US_AGENT/.agents/WATCHDOG.md" 2>/dev/null)" \
    'the root WATCHDOG.md is placed at .agents/WATCHDOG.md'
  assert_eq '# index' "$(cat "$US_AGENT/personal-agent/AGENTS.md" 2>/dev/null)" 'home/personal-agent/AGENTS.md is placed'
  assert_eq '# receipts' "$(cat "$US_AGENT/personal-agent/personal-finance/AGENTS.md" 2>/dev/null)" \
    'a nested home file is placed'
  assert_eq 555 "$(ug_mode "$US_AGENT/personal-agent/haircut/run.sh")" \
    'an executable home file is placed mode 555'
  assert_eq 444 "$(ug_mode "$US_AGENT/personal-agent/AGENTS.md")" 'an ordinary home file is placed mode 444'
  assert_eq no "$([[ -e $US_AGENT/.omp/agent/home ]] && echo yes || echo no)" 'the omp copy has no home folder'
  assert_contains 'ug-sync: synced ugagent:home files' "$us_err" 'the log names the placement'
}

t_6_17() {
  us_fixture
  us_config_with_home .omp/agent/home-clash.md
  us_run
  assert_eq 1 "$us_rc" 'a home file inside a sync target fails'
  assert_contains 'home file .omp/agent/home-clash.md lies inside the sync target .omp/agent' "$us_err" 'the log names the clash'
  assert_eq no "$([[ -e $US_AGENT/personal-agent ]] && echo yes || echo no)" 'nothing is placed'
}

us_engine_repo() {
  local repo=$US_HOME/repos/alpha
  cat >"$repo/models.yml" <<'YAML'
providers:
  strata:
    baseUrl: "http://100.112.254.92:8081/v1"
    api: openai-completions
    apiKey: STRATA_API_KEY
    models:
      - id: "@ENGINE_MODEL@"
        fallback: qwen4-35b-a3b-ud-q8_k_xl
        context: 262144
        maxTokens: 16384
        reasoning: true
        thinking:
          efforts: [low, medium, xhigh]
        compat:
          thinkingFormat: qwen-chat-template
default: strata/@ENGINE_MODEL@:xhigh
YAML
  cat >"$repo/config.yml" <<'YAML'
modelRoles:
  default: strata/@ENGINE_MODEL@:xhigh
  slow: strata/@ENGINE_MODEL@
YAML
  us_git -C "$repo" add models.yml config.yml &&
    us_git -C "$repo" commit -q -m engine || fail 'cannot commit the engine template'
  mkdir -p "$US_HOME/.local/share/underground"
  printf 'engine-secret\n' >"$US_HOME/.local/share/underground/engine-key"
  chmod 600 "$US_HOME/.local/share/underground/engine-key"
  printf '~/repos/alpha .omp/agent\n' >"$US_SOURCES"
}

us_curl_models() {
  local body=$1
  cat >"$US_STUBS/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$UG_TMPDIR/curl.argv"
cat >"$UG_TMPDIR/curl.stdin"
url=\$(sed -n 's/^url = "\(.*\)"\$/\1/p' "$UG_TMPDIR/curl.stdin")
case \$url in
  */models) printf '%s\n' '$body' ;;
  */props) printf '%s\n' '{"default_generation_settings":{"n_ctx":1048576},"total_slots":4}' ;;
  *) exit 7 ;;
esac
EOF
  chmod +x "$US_STUBS/curl"
}

us_curl_down() {
  cat >"$US_STUBS/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>"$UG_TMPDIR/curl.argv"
cat >"$UG_TMPDIR/curl.stdin"
exit 7
EOF
  chmod +x "$US_STUBS/curl"
}

t_6_18() {
  us_fixture
  us_repo
  us_engine_repo
  us_curl_models '{"data":[{"id":"qwen4-35b-a3b-ud-q8_k_xl","status":{"value":"loaded"},"max_model_len":1048576,"limit":{"context":1048576,"output":1048568},"architecture":{"input_modalities":["text"]}}]}'
  us_run
  assert_eq 0 "$us_rc" "ug-sync discovers the engine model and renders ($us_err)"
  local cache=$US_HOME/.local/share/underground/engine-models.json
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.model' "$cache")" \
    'the discovery cache holds the loaded model'
  assert_eq 1048576 "$(jq -r '.providers.strata.context' "$cache")" 'the discovery cache holds the per-slot context'
  assert_eq 600 "$(ug_mode "$cache")" 'the discovery cache is private'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl \
    "$(jq -r '.providers.strata.models[0].id' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the omp model id comes from discovery'
  assert_eq 'strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh' \
    "$(jq -r '.modelRoles.default' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/config.yml")")" \
    'the omp role resolves through discovery'
  assert_eq no "$(grep -q '@ENGINE_MODEL@' "$US_AGENT/.omp/agent/models.yml" && echo yes || echo no)" \
    'no rendered file keeps the token'
  assert_eq 262144 \
    "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the omp model keeps the explicit template context over discovery'
  assert_eq 16384 \
    "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the omp model keeps the explicit template maxTokens over discovery'
  us_curl_models '{"data":[{"id":"qwen4-35b-a3b-ud-q8_k_xl","status":{"value":"loaded"},"limit":{"context":1048576,"output":1048568}}]}'
  us_run
  assert_eq 0 "$us_rc" "ug-sync discovers the engine model without input metadata ($us_err)"
  assert_eq false "$(jq -r '.providers.strata | has("input")' "$cache")" \
    'the discovery cache omits absent input metadata'
  assert_eq null \
    "$(jq -r '.providers.strata.models[0].input' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the renderer invents no input when discovery omits it'
  assert_eq no "$(grep -q 'engine-secret' <<<"$us_err" && echo yes || echo no)" 'the sync log never holds the engine key'
  assert_eq no "$(grep -q 'engine-secret' "$UG_TMPDIR/curl.argv" && echo yes || echo no)" \
    'the engine key never appears on the curl command line'
}

t_6_19() {
  us_fixture
  us_repo
  us_engine_repo
  local cache=$US_HOME/.local/share/underground/engine-models.json
  mkdir -p "${cache%/*}"
  printf '%s\n' '{"version":1,"providers":{"strata":{"model":"old-model","context":65536,"maxOutput":4096,"input":["text"]}}}' >"$cache"
  us_curl_down
  us_run
  assert_eq 0 "$us_rc" "ug-sync keeps going when the engine is down ($us_err)"
  assert_eq old-model "$(jq -r '.providers.strata.model' "$cache")" 'a failed discovery keeps the old cache'
  assert_eq 4096 "$(jq -r '.providers.strata.maxOutput' "$cache")" 'a failed discovery keeps the old cache limits'
  assert_eq old-model \
    "$(jq -r '.providers.strata.models[0].id' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the renderer uses the cached model when the engine is down'
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the renderer keeps explicit maxTokens over the cached output limit'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the renderer keeps explicit context over the cached context'
  assert_eq strata/old-model \
    "$(jq -r '.modelRoles.slow' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/config.yml")")" \
    'the cached model fills the roles'
  assert_contains 'engine discovery: cannot read' "$us_err" 'the failure logs one discovery line'
  assert_eq no "$(grep -q 'engine-secret' <<<"$us_err" && echo yes || echo no)" 'the failure log never holds the engine key'
  assert_eq no "$(grep -q 'engine-secret' "$UG_TMPDIR/curl.argv" && echo yes || echo no)" \
    'the failed attempt never puts the engine key on the command line'
}

t_6_21() {
  us_fixture
  us_config_with_home
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync places the home files ($us_err)"
  local cfg=$US_HOME/repos/agent-config stubs=$UG_TMPDIR/stubs marker=$UG_TMPDIR/placed before
  before=$(tree_digest "$US_AGENT")
  mv "$cfg/.git" "$cfg/.git.off" || fail 'cannot hide the source git directory'
  us_run
  assert_eq 1 "$us_rc" 'ug-sync fails when the configured source cannot be read'
  assert_eq "$before" "$(tree_digest "$US_AGENT")" 'an unreadable source leaves the placed files alone'
  assert_contains "cannot read $cfg; is it a git repository with a HEAD commit?" "$us_err" \
    'the log names the source it cannot read'

  mkdir -p "$stubs" || fail 'cannot make the fake command directory'
  cat >"$stubs/git" <<'EOF'
#!/bin/sh
case " $* " in
  *" ls-tree "*) printf 'home/partial.md\n'; exit 1 ;;
esac
exit 0
EOF
  cat >"$stubs/sudo" <<'EOF'
#!/bin/sh
[ "$1" = -n ] && [ "$2" = -u ] || exit 1
shift 3
exec "$@"
EOF
  cat >"$UG_TMPDIR/unpack" <<EOF
#!/bin/sh
[ "\$#" = 3 ] && [ "\$1" = --current ] && exit 1
cat >/dev/null
printf 'called\n' >>"$marker"
EOF
  chmod +x "$stubs/git" "$stubs/sudo" "$UG_TMPDIR/unpack" ||
    fail 'cannot make the fake commands executable'
  (
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/sources.bash"
    PATH=$stubs:/usr/bin:/bin
    export PATH
    ug_rc=0
    ug_place_home "$UG_TMPDIR/source" ugagent "$UG_TMPDIR/unpack" testtool .omp/agent \
      >"$UG_TMPDIR/place.out" 2>"$UG_TMPDIR/place.err" || ug_rc=$?
    assert_eq 1 "$ug_rc" 'a partial home listing fails placement'
    assert_eq no "$([[ -e $marker ]] && echo yes || echo no)" 'a partial home listing places nothing'
    assert_contains "cannot read $UG_TMPDIR/source" "$(cat "$UG_TMPDIR/place.err")" \
      'the log names the source with the partial listing'
  ) || exit $?

  cat >"$stubs/git" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod +x "$stubs/git" || fail 'cannot make the empty git executable'
  (
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/sources.bash"
    PATH=$stubs:/usr/bin:/bin
    export PATH
    ug_rc=0
    ug_place_home "$UG_TMPDIR/source" ugagent "$UG_TMPDIR/unpack" testtool .omp/agent \
      >"$UG_TMPDIR/place.out" 2>"$UG_TMPDIR/place.err" || ug_rc=$?
    assert_eq 0 "$ug_rc" "an empty source still places an empty set ($(cat "$UG_TMPDIR/place.err"))"
    assert_eq called "$(cat "$marker" 2>/dev/null)" 'an empty source tells the unpack helper to clear its old files'
  ) || exit $?
}

t_6_22() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config
  mkdir -p "$cfg/home" || fail 'cannot make the non-ascii home fixture'
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf 'memory:\n  backend: omp\n' >"$cfg/config.yml"
  printf 'cafe\n' >"$cfg/home/café.md"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the non-ascii home fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync places a home file with a non-ascii name ($us_err)"
  assert_eq 'cafe' "$(cat "$US_AGENT/café.md" 2>/dev/null)" 'a C-quoted home path is listed and placed'
}

t_6_23() {
  us_fixture
  us_repo
  printf '~/repos/alpha .agents/alpha\n' >"$US_SOURCES"
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync writes the target ($us_err)"
  local target=$US_AGENT/.agents/alpha key inodes
  assert_eq committed "$(cat "$target/a.txt" 2>/dev/null)" 'the first sync writes the file'
  key=$(cat "$target/.ug-key" 2>/dev/null)
  [[ -n $key ]] || fail 'the first sync writes the content key'
  inodes=$(us_inodes "$target")
  us_run
  assert_eq 0 "$us_rc" "a sync without a new commit exits 0 ($us_err)"
  assert_eq "$key" "$(cat "$target/.ug-key" 2>/dev/null)" 'an unchanged sync keeps the content key'
  assert_eq "$inodes" "$(us_inodes "$target")" 'an unchanged sync replaces nothing in the target'
  assert_eq '' "$us_err" 'an unchanged sync logs nothing'
}

t_6_24() {
  us_fixture
  us_repo
  printf '~/repos/alpha .agents/alpha\n' >"$US_SOURCES"
  us_unpack
  us_run
  local target=$US_AGENT/.agents/alpha key
  key=$(cat "$target/.ug-key" 2>/dev/null)
  [[ -n $key ]] || fail 'the first sync writes the content key'
  printf 'second\n' >"$US_HOME/repos/alpha/a.txt"
  printf 'added\n' >"$US_HOME/repos/alpha/b.txt"
  us_git -C "$US_HOME/repos/alpha" add a.txt b.txt &&
    us_git -C "$US_HOME/repos/alpha" commit -q -m two ||
    fail 'cannot commit the second revision'
  us_run
  assert_eq 0 "$us_rc" "a new commit syncs ($us_err)"
  assert_eq second "$(cat "$target/a.txt" 2>/dev/null)" 'a new commit replaces the changed file'
  assert_eq added "$(cat "$target/b.txt" 2>/dev/null)" 'a new commit adds the new file'
  [[ $key != "$(cat "$target/.ug-key" 2>/dev/null)" ]] || fail 'a new commit changes the content key'
  assert_contains 'ug-sync: synced ugagent:.agents/alpha' "$us_err" 'a new commit logs the sync'
}

t_6_25() {
  us_fixture
  us_config_with_home
  us_unpack
  local cfg=$US_HOME/repos/agent-config tern='Library/Application Support/Tern/settings.json'
  cp "$UG_REPO_ROOT/host/agent/tern-settings.rb" "$US_ROOT/code/bin/" || fail 'cannot stage the settings helper'
  mkdir -p "$cfg/backups/tern" "${US_HOME}/${tern%/*}"
  printf '{"agents":{"auto_acp":false}}\n' >"$cfg/backups/tern/settings.json"
  us_git -C "$cfg" add backups/tern/settings.json && us_git -C "$cfg" commit -qm 'share Tern settings' || fail 'cannot commit Tern settings'
  printf '{"agents":{"auto_acp":true}}\n' >"$cfg/backups/tern/settings.json"
  printf '{"theme":"old"}\n' >"$US_HOME/$tern"
  us_run
  assert_eq 0 "$us_rc" "the first sync places the home files ($us_err)"
  assert_eq false "$(jq -r '.agents.auto_acp' "$US_HOME/$tern")" 'desktop uses committed settings'
  assert_eq false "$(jq -r '.agents.auto_acp' "$US_AGENT/$tern")" 'host uses committed settings'
  assert_eq old "$(jq -r '.theme' "$US_HOME/$tern.bak")" 'the previous desktop settings are recoverable'
  local key manifest inodes
  assert_eq '# shared rules' "$(cat "$US_AGENT/.agents/AGENTS.md" 2>/dev/null)" 'the first sync places the shared rules'
  key=$(cat "$US_AGENT/.ug-placed-key" 2>/dev/null)
  [[ -n $key ]] || fail 'the first sync writes the home key'
  manifest=$(cat "$US_AGENT/.ug-placed" 2>/dev/null)
  [[ -n $manifest ]] || fail 'the first sync writes the home manifest'
  inodes=$(us_inodes "$US_AGENT")
  us_run
  assert_eq 0 "$us_rc" "a sync without a new commit exits 0 ($us_err)"
  assert_eq "$key" "$(cat "$US_AGENT/.ug-placed-key" 2>/dev/null)" 'an unchanged placement keeps the home key'
  assert_eq "$manifest" "$(cat "$US_AGENT/.ug-placed" 2>/dev/null)" 'an unchanged placement keeps the home manifest'
  assert_eq "$inodes" "$(us_inodes "$US_AGENT")" 'an unchanged sync replaces nothing in the agent home'
  assert_eq '' "$us_err" 'an unchanged sync logs nothing'

  rm -f "$US_AGENT/.ug-placed"
  us_run
  assert_eq 0 "$us_rc" "a missing home manifest resyncs ($us_err)"
  [[ -f $US_AGENT/.ug-placed ]] || fail 'a missing home manifest is restored'
  assert_contains 'ug-sync: synced ugagent:home files' "$us_err" 'a missing home manifest logs the placement'

  rm -f "$US_AGENT/.agents/AGENTS.md"
  us_run
  assert_eq 0 "$us_rc" "a missing placed file resyncs ($us_err)"
  assert_eq '# shared rules' "$(cat "$US_AGENT/.agents/AGENTS.md" 2>/dev/null)" 'a missing placed file is restored'
  assert_contains 'ug-sync: synced ugagent:home files' "$us_err" 'a missing placed file logs the placement'

  mv "$US_AGENT/$tern" "$US_AGENT/outside"
  ln -s "$US_AGENT/outside" "$US_AGENT/$tern"
  us_run
  assert_eq 1 "$us_rc" 'refuse a symlink at the host settings path'
  [[ -L $US_AGENT/$tern ]] || fail 'sync replaced a settings symlink'
}

t_6_26() {
  us_fixture
  us_repo
  us_engine_repo
  us_unpack
  local cache=$US_HOME/.local/share/underground/engine-models.json om=$US_AGENT/.omp/agent key
  printf '%s\n' '{"version":1,"providers":{"strata":{"model":"first-model","context":65536,"maxOutput":4096,"input":["text"]}}}' >"$cache"
  us_curl_down
  us_run
  assert_eq 0 "$us_rc" "ug-sync renders the cached engine model ($us_err)"
  assert_eq first-model "$(jq -r '.providers.strata.models[0].id' <<<"$(us_yaml_json "$om/models.yml")")" \
    'the first render uses the cached model'
  key=$(cat "$om/.ug-key" 2>/dev/null)
  [[ -n $key ]] || fail 'the first render writes the content key'
  printf '%s\n' '{"version":1,"providers":{"strata":{"model":"second-model","context":131072,"maxOutput":8192,"input":["text"]}}}' >"$cache"
  us_run
  assert_eq 0 "$us_rc" "a changed engine cache syncs ($us_err)"
  assert_eq second-model "$(jq -r '.providers.strata.models[0].id' <<<"$(us_yaml_json "$om/models.yml")")" \
    'a changed engine cache rerenders the formatted target'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$(us_yaml_json "$om/models.yml")")" \
    'an explicit template context survives a changed engine cache'
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$(us_yaml_json "$om/models.yml")")" \
    'an explicit template maxTokens survives a changed engine cache'
  [[ $key != "$(cat "$om/.ug-key" 2>/dev/null)" ]] || fail 'a changed engine cache changes the content key'
  assert_contains 'ug-sync: synced ugagent:.omp/agent' "$us_err" 'a changed engine cache logs the sync'
}

t_6_27() {
  us_fixture
  us_repo
  printf '~/repos/alpha .agents/alpha\n' >"$US_SOURCES"
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync writes the target ($us_err)"
  local target=$US_AGENT/.agents/alpha
  rm -rf "$target"
  us_run
  assert_eq 0 "$us_rc" "a missing target resyncs ($us_err)"
  assert_eq committed "$(cat "$target/a.txt" 2>/dev/null)" 'a missing target is restored'
  assert_eq a.txt "$(cat "$target/.ug-names" 2>/dev/null)" 'a missing target gets its manifest back'
  assert_contains 'ug-sync: synced ugagent:.agents/alpha' "$us_err" 'a missing target logs the sync'

  rm -f "$target/.ug-names"
  us_run
  assert_eq 0 "$us_rc" "a missing manifest resyncs ($us_err)"
  assert_eq a.txt "$(cat "$target/.ug-names" 2>/dev/null)" 'a missing manifest is restored'
  assert_contains 'ug-sync: synced ugagent:.agents/alpha' "$us_err" 'a missing manifest logs the sync'

  rm -f "$target/a.txt"
  us_run
  assert_eq 0 "$us_rc" "a missing entry resyncs ($us_err)"
  assert_eq committed "$(cat "$target/a.txt" 2>/dev/null)" 'a missing entry is restored'
  assert_contains 'ug-sync: synced ugagent:.agents/alpha' "$us_err" 'a missing entry logs the sync'
}

t_6_28() {
  us_fixture
  us_config_with_home
  us_unpack
  local cfg=$US_HOME/repos/agent-config om=$US_AGENT/.omp/agent
  mkdir -p "$cfg/extensions" || fail 'cannot make extensions dir'
  printf 'export default function () {}
' >"$cfg/extensions/example.ts"
  us_git -C "$cfg" add extensions/example.ts && us_git -C "$cfg" commit -q -m ext || fail 'cannot commit extension'
  us_run
  assert_eq 0 "$us_rc" "legacy sync delivers extensions ($us_err)"
  assert_eq 'export default function () {}' "$(cat "$om/extensions/example.ts" 2>/dev/null)" 'legacy sync places extensions under .omp/agent/extensions'

  printf 'native: true
' >"$cfg/models.yml"
  us_git -C "$cfg" add models.yml && us_git -C "$cfg" commit -q -m native || fail 'cannot commit native marker'
  us_run
  assert_eq 1 "$us_rc" 'native models.yml is refused'
  assert_contains 'unsupported config format: native' "$us_err" 'error explains native is unsupported'

  printf 'schema: 2
' >"$cfg/models.yml"
  us_git -C "$cfg" add models.yml && us_git -C "$cfg" commit -q -m schema2 || fail 'cannot commit schema2 marker'
  us_run
  assert_eq 1 "$us_rc" 'schema 2 models.yml is refused'
  assert_contains 'unsupported config format: schema 2' "$us_err" 'error explains schema 2 is unsupported'
}



us_dream_config() {
  local dir=$US_HOME/repos/agent-config/dream
  mkdir -p "$dir" || fail 'cannot make the dream folder'
  printf 'Summary:\nWindow:\n## Proposals\n~~~diff\nStatus: pending\n## Memory files\n{"complaints": []}\n' >"$dir/instructions.md"
  printf '{"complaints": []}\n' >"$dir/research.md"
  printf 'Summary:\n## Memory files\n' >"$dir/report.md"
  printf '{"rules": []}\n' >"$dir/complaint-rule.md"
  printf '{"lost": {}}\n' >"$dir/complaint-keep.md"
  printf '{"broken": {}}\n' >"$dir/complaint-check.md"
}

us_commit() {
  us_git -C "$US_HOME/repos/agent-config" add -A && us_git -C "$US_HOME/repos/agent-config" commit -q -m "$1" || fail "cannot commit: $1"
}

t_6_29() {
  local cfg dream
  us_fixture
  us_config_with_home
  cfg=$US_HOME/repos/agent-config
  dream=$US_ROOT/dream
  us_dream_config
  us_commit 'add dream'
  us_run
  assert_eq 0 "$us_rc" "a sync before the dream folder exists exits 0 ($us_err)"
  [[ ! -e $dream ]] || fail 'ug-sync made the dream folder itself'

  mkdir "$dream"
  us_run
  assert_eq 0 "$us_rc" "ug-sync places the dream instructions ($us_err)"
  assert_eq 'complaint-check.md complaint-keep.md complaint-rule.md instructions.md report.md research.md' \
    "$(ls -A "$dream" | tr '\n' ' ' | sed 's/ $//')" 'the dream folder holds only the six files'
  assert_eq 444 "$(ug_mode "$dream/instructions.md")" 'the placed instructions are read-only'
  [[ ! -e $US_AGENT/.omp/agent/dream ]] || fail 'the agent home got an editable copy of the dream instructions'

  printf 'new text\n' >>"$cfg/dream/report.md"
  printf 'no key here\n' >"$cfg/dream/complaint-keep.md"
  us_commit 'break a dream file'
  us_run
  assert_eq 1 "$us_rc" 'ug-sync refuses dream instructions without an answer key'
  assert_contains 'dream/complaint-keep.md does not ask for {"lost":' "$us_err" 'the log names the file and the key'
  assert_eq '{"lost": {}}' "$(cat "$dream/complaint-keep.md")" 'the last good instructions stay'
  [[ $(cat "$dream/report.md") != *'new text'* ]] || fail 'ug-sync mixed files from two versions'

  printf '{"lost": {}}\n' >"$cfg/dream/complaint-keep.md"
  us_commit 'repair the dream file'
  us_run
  assert_eq 0 "$us_rc" "ug-sync places the repaired instructions ($us_err)"
  assert_contains 'new text' "$(cat "$dream/report.md")" 'a good commit replaces the changed file'
}

t_6_30() {
  local out rc=0
  us_fixture
  us_config_with_home
  sed -n '/^check_dream_instructions() {$/,/^}$/p' "$UG_REPO_ROOT/host/bin/ug-setup" >"$UG_TMPDIR/check.bash"
  cat >"$UG_TMPDIR/run.bash" <<EOF
set -Eeuo pipefail
source "$UG_REPO_ROOT/host/lib/ug.bash"
source "$UG_REPO_ROOT/host/lib/sources.bash"
source "$UG_TMPDIR/check.bash"
data=$US_HOME/.local/share/underground cleanup=()
check_dream_instructions
echo passed
EOF
  out=$(HOME=$US_HOME /bin/bash "$UG_TMPDIR/run.bash" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-setup stops when agent-config has no dream instructions'
  assert_contains 'dream/instructions.md is missing; commit the dream instructions there' "$out" 'ug-setup says what to add'
  us_dream_config
  us_commit 'add dream'
  out=$(HOME=$US_HOME /bin/bash "$UG_TMPDIR/run.bash" 2>&1) || fail "ug-setup refuses good dream instructions: $out"
  assert_eq passed "$out" 'ug-setup continues with good dream instructions'
  sed -n '/^ug_step sources$/,/^ug_step "service code"$/p' "$UG_REPO_ROOT/host/bin/ug-setup" | grep -qx check_dream_instructions ||
    fail 'ug-setup installs code before it checks the dream instructions'
}

us_carly_fixture() {
  us_fixture
  us_config_with_home
  printf '[user]\n\tname = ug-test\n\temail = ug-test@example.invalid\n' >"$US_HOME/.gitconfig"
  cp "$UG_REPO_ROOT/host/agent/secret-pattern" "$US_ROOT/code/secret-pattern" || fail 'cannot copy the secret pattern'
  us_cfg=$US_HOME/repos/agent-config
  us_live="$US_HOME/Library/Application Support/Tern/carly"
  us_remote=$UG_TMPDIR/remote.git
  mkdir -p "$us_cfg/carly"
  printf 'soul one\n' >"$us_cfg/carly/SOUL.md"
  printf 'memory one\n' >"$us_cfg/carly/MEMORY.md"
  us_commit 'add carly'
  us_git init -q --bare "$us_remote" && us_git -C "$us_cfg" remote add origin "$us_remote" &&
    us_git -C "$us_cfg" push -q -u origin main || fail 'cannot make the agent-config remote'
}

us_carly_push() {
  us_commit "$1"
  us_git -C "$us_cfg" push -q || fail 'cannot push the agent-config fixture'
}

t_6_31() {
  local head
  us_carly_fixture
  mkdir -p "$us_live/memory"
  printf '# Memory\n\n<!-- Keep it\nshort. -->\n' >"$us_live/MEMORY.md"
  printf 'my user\n' >"$us_live/USER.md"
  printf 'today\n' >"$us_live/memory/2026-12-24.md"
  us_run
  assert_eq 0 "$us_rc" "the first sync places Carly's files ($us_err)"
  assert_eq 'soul one' "$(cat "$us_live/SOUL.md")" 'a missing file is placed'
  assert_eq 'memory one' "$(cat "$us_live/MEMORY.md")" 'an empty template is replaced'
  assert_eq 'my user' "$(cat "$us_live/USER.md")" 'a file that agent-config does not have stays'
  assert_eq today "$(cat "$us_live/memory/2026-12-24.md")" 'a daily note stays'
  [[ ! -e $US_AGENT/.omp/agent/carly ]] || fail "Carly's files went to the agent home"

  printf 'soul by carly\n' >"$us_live/SOUL.md"
  printf 'draft\n' >"$us_cfg/AGENTS.md"
  us_run
  assert_eq 0 "$us_rc" "Carly's change goes to agent-config ($us_err)"
  assert_eq 'soul by carly' "$(cat "$us_live/SOUL.md")" "Carly's change stays in her folder"
  assert_eq 'soul by carly' "$(us_git --git-dir="$us_remote" show main:carly/SOUL.md)" "Carly's change is pushed"
  assert_eq 'soul by carly' "$(cat "$us_cfg/carly/SOUL.md")" "the clone has Carly's change"
  assert_eq carly/SOUL.md "$(us_git -C "$us_cfg" show --format= --name-only HEAD)" "the commit holds only Carly's file"
  assert_eq draft "$(cat "$us_cfg/AGENTS.md")" "the owner's uncommitted work stays"
  us_git -C "$us_cfg" checkout -q -- AGENTS.md

  head=$(us_git -C "$us_cfg" rev-parse HEAD)
  us_run
  assert_eq "$head" "$(us_git -C "$us_cfg" rev-parse HEAD)" 'a sync without a change makes no commit'

  printf 'soul by owner\n' >"$us_cfg/carly/SOUL.md"
  us_carly_push 'edit the soul'
  us_run
  assert_eq 0 "$us_rc" "the owner's edit is placed ($us_err)"
  assert_eq 'soul by owner' "$(cat "$us_live/SOUL.md")" "the owner's edit reaches Carly"
}

t_6_32() {
  local head
  us_carly_fixture
  us_run
  assert_eq 0 "$us_rc" "the first sync places Carly's files ($us_err)"

  printf 'soul by carly\n' >"$us_live/SOUL.md"
  printf 'soul by owner\n' >"$us_cfg/carly/SOUL.md"
  us_carly_push 'edit the soul'
  head=$(us_git -C "$us_cfg" rev-parse HEAD)
  us_run
  assert_eq 1 "$us_rc" 'two changes to one file stop its sync'
  assert_contains 'both changed' "$us_err" 'the log names the conflict'
  assert_eq 'soul by carly' "$(cat "$us_live/SOUL.md")" "a conflict keeps Carly's version"
  assert_eq "$head" "$(us_git -C "$us_cfg" rev-parse HEAD)" "a conflict keeps the owner's version"

  printf 'soul by owner\n' >"$us_live/SOUL.md"
  printf 'token = hunter2\n' >"$us_live/MEMORY.md"
  us_run
  assert_eq 1 "$us_rc" 'a secret stops the sync of its file'
  assert_contains 'may hold a secret' "$us_err" 'the log names the reason'
  [[ $us_err != *hunter2* ]] || fail 'the log shows the secret'
  assert_eq "$head" "$(us_git -C "$us_cfg" rev-parse HEAD)" 'a secret is not committed'
}

t_6_33() {
  local head
  us_carly_fixture
  us_run
  assert_eq 0 "$us_rc" "the first sync places Carly's files ($us_err)"
  head=$(us_git -C "$us_cfg" rev-parse HEAD)
  printf 'memory by carly\n' >"$us_live/MEMORY.md"
  printf '#!/bin/sh\nexit 1\n' >"$us_remote/hooks/pre-receive"
  chmod +x "$us_remote/hooks/pre-receive"
  us_run
  assert_eq 1 "$us_rc" 'a refused push fails the sync'
  assert_eq "$head" "$(us_git -C "$us_cfg" rev-parse HEAD)" 'a refused push leaves the clone as it was'
  assert_eq 'memory by carly' "$(cat "$us_live/MEMORY.md")" "a refused push keeps Carly's change"
  printf '#!/bin/sh\nexit 0\n' >"$us_remote/hooks/pre-receive"

  printf 'local\n' >"$us_cfg/local.txt"
  us_commit 'not pushed'
  us_run
  assert_eq 1 "$us_rc" "Carly's sync waits for the owner's unpushed commit"
  assert_eq "$head" "$(us_git --git-dir="$us_remote" rev-parse main)" "Carly's sync does not push the owner's commit"

  us_git -C "$us_cfg" push -q || fail 'cannot push the owner commit'
  us_run
  assert_eq 0 "$us_rc" "the next sync saves the change ($us_err)"
  assert_eq 'memory by carly' "$(us_git --git-dir="$us_remote" show main:carly/MEMORY.md)" 'the change reaches the remote after the wait'
}

t_6_34() {
  us_fixture
  local remote=$UG_TMPDIR/remote.git work=$UG_TMPDIR/work mirror=$UG_TMPDIR/mirror rc=0 old_head
  us_git init -q --bare -b main "$remote" || fail 'cannot init bare remote'
  mkdir -p "$work" && printf 'one\n' >"$work/a.txt"
  us_git -C "$work" init -q -b main && us_git -C "$work" add a.txt && us_git -C "$work" commit -q -m one ||
    fail 'cannot commit one'
  us_git -C "$work" remote add origin "$remote" && us_git -C "$work" push -q -u origin main ||
    fail 'cannot push one'
  (
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash" &&
      source "$UG_REPO_ROOT/host/lib/sources.bash" &&
      ug_sync_fetch_remote "$remote" "$mirror" 30 ug-sync main
  ) 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" 'initial remote clone succeeds'
  old_head=$(us_git -C "$mirror" rev-parse HEAD)
  printf 'rewritten\n' >"$work/a.txt"
  us_git -C "$work" add a.txt && us_git -C "$work" commit -q --amend -m rewritten &&
    us_git -C "$work" push -q --force origin main || fail 'cannot force-push rewritten history'
  rc=0
  (
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash" &&
      source "$UG_REPO_ROOT/host/lib/sources.bash" &&
      ug_sync_fetch_remote "$remote" "$mirror" 30 ug-sync main
  ) 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 2 "$rc" 'rewritten remote history is refused with exit 2'
  assert_contains 'refused rewritten history' "$(cat "$UG_TMPDIR/err")" 'stderr names the rewritten history refusal'
  assert_eq "$old_head" "$(us_git -C "$mirror" rev-parse HEAD)" 'mirror stays at old commit after refused rewrite'
}

# Goal 10 through the whole program: the owner's folder is never pulled, so
# everything that arrives came from the server.
goal_10_setup() {
  us_fixture
  us_unpack
  G_REMOTE=$UG_TMPDIR/remote.git
  G_WORK=$UG_TMPDIR/work
  G_ALERTS=$UG_TMPDIR/alerts
  G_STATUS=$UG_TMPDIR/status.json
  local owner=$US_HOME/repos/agent-config
  mkdir -p "$G_WORK/skills/one" "${owner%/*}"
  printf 'theme: dark\n' >"$G_WORK/config.yml"
  printf 'first\n' >"$G_WORK/skills/one/SKILL.md"
  us_git init -q --bare -b main "$G_REMOTE" && us_git -C "$G_WORK" init -q -b main &&
    us_git -C "$G_WORK" remote add origin "file://$G_REMOTE" || fail 'cannot make the server'
  goal_10_push first
  us_git clone -q "file://$G_REMOTE" "$owner" || fail 'cannot make the folder of the owner'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  printf 'cat >>"%s"\n' "$G_ALERTS" >"${US_SOURCES%/*}/alert-command"
  : >"$G_ALERTS"
}
goal_10_push() {
  us_git -C "$G_WORK" add -A && us_git -C "$G_WORK" commit -q -m "$1" && us_git -C "$G_WORK" push -q origin main ||
    fail "cannot push: $1"
}
goal_10_sync() {
  us_rc=0
  HOME=$US_HOME PATH=$US_STUBS:/usr/bin:/bin "$US_SRC/host/bin/ug-sync" --status-file "$G_STATUS" 2>"$UG_TMPDIR/err" || us_rc=$?
  us_err=$(cat "$UG_TMPDIR/err")
}
goal_10_git_says() { # git cannot ask the server: $1 is its message
  printf '#!/bin/sh\ncase " $* " in *" ls-remote "*) echo "fatal: %s" >&2; exit 128 ;; esac\nexec /usr/bin/git "$@"\n' "$1" >"$US_STUBS/git"
  chmod +x "$US_STUBS/git"
}
goal_10_alerts() { jq -r '"\(.event) \(.id)"' "$G_ALERTS" | tr '\n' ' '; }
goal_10_tree() { (cd "$US_AGENT/.omp/agent" && find . -type f ! -name '.ug-*' -exec shasum -a 256 {} + | LC_ALL=C sort); }

t_6_37() {
  goal_10_setup
  goal_10_sync
  assert_eq 0 "$us_rc" "the first sync works ($us_err)"
  printf 'second\n' >"$G_WORK/skills/one/extra.md"
  goal_10_push 'add a file'
  goal_10_sync
  assert_eq second "$(cat "$US_AGENT/.omp/agent/skills/one/extra.md" 2>/dev/null)" "a pushed file appears ($us_err)"
  rm "$G_WORK/skills/one/extra.md"
  goal_10_push 'remove the file'
  goal_10_sync
  assert_eq no "$([[ -e $US_AGENT/.omp/agent/skills/one/extra.md ]] && echo yes || echo no)" 'a deleted file goes away'
  assert_eq ok "$(jq -r .state "$G_STATUS")" 'the status is ok'
  assert_eq '' "$(goal_10_alerts)" 'no alert was sent'
}

t_6_38() {
  goal_10_setup
  goal_10_sync
  local before
  before=$(goal_10_tree)
  printf 'theme: [dark\n' >"$G_WORK/config.yml"
  printf 'new\n' >"$G_WORK/skills/one/SKILL.md"
  goal_10_push 'invalid YAML'
  goal_10_sync
  goal_10_sync
  assert_eq 1 "$us_rc" 'the sync reports the failure'
  assert_eq "$before" "$(goal_10_tree)" 'nothing changed on the agent side'
  assert_eq 'begin config-invalid ' "$(goal_10_alerts)" 'exactly one alert after two runs'
  assert_contains 'config.yml is not valid YAML' "$(cat "$G_ALERTS")" 'the alert names the file'
  assert_eq attention "$(jq -r .state "$G_STATUS")" 'the status asks for attention'
  printf 'theme: light\n' >"$G_WORK/config.yml"
  goal_10_push 'correct it'
  goal_10_sync
  assert_eq 0 "$us_rc" "the corrected push is delivered ($us_err)"
  assert_eq 'begin config-invalid end config-invalid ' "$(goal_10_alerts)" 'one message says that it is solved'
}

t_6_39() {
  goal_10_setup
  goal_10_sync
  local before
  before=$(goal_10_tree)
  printf 'rewritten\n' >"$G_WORK/skills/one/SKILL.md"
  us_git -C "$G_WORK" commit -q -a --amend -m rewritten && us_git -C "$G_WORK" push -q --force origin main ||
    fail 'cannot rewrite the history'
  goal_10_sync
  goal_10_sync
  assert_eq 1 "$us_rc" 'the sync stops'
  assert_eq "$before" "$(goal_10_tree)" 'the last good version stays'
  assert_eq 'begin history-rewritten:.omp/agent ' "$(goal_10_alerts)" 'exactly one alert after two runs'
}

t_6_40() {
  goal_10_setup
  goal_10_sync
  local before
  before=$(goal_10_tree)
  goal_10_git_says 'Could not resolve host: example.invalid'
  goal_10_sync
  assert_eq 1 "$us_rc" 'the sync reports that it cannot fetch'
  assert_eq "$before" "$(goal_10_tree)" 'the last good version stays'
  assert_eq '' "$(goal_10_alerts)" 'a short loss of the network sends no alert'
  printf '1\n' >"${US_SOURCES%/*}/unreachable-since"
  goal_10_sync
  assert_eq 'begin unreachable:.omp/agent ' "$(goal_10_alerts)" 'a long loss sends one alert'
}

goal_10_rename() { # the server gets the main branch "trunk"; main stays there as an old branch
  us_git -C "$G_WORK" checkout -q -b trunk && printf 'trunk\n' >"$G_WORK/skills/one/SKILL.md" &&
    us_git -C "$G_WORK" commit -q -a -m 'on trunk' && us_git -C "$G_WORK" push -q origin trunk &&
    us_git --git-dir="$G_REMOTE" symbolic-ref HEAD refs/heads/trunk || fail 'cannot rename the main branch'
}

t_6_45() {
  goal_10_setup
  goal_10_sync
  local before
  before=$(goal_10_tree)
  goal_10_rename
  goal_10_sync
  goal_10_sync
  assert_eq 1 "$us_rc" 'a changed main branch stops the sync of this source'
  assert_eq "$before" "$(goal_10_tree)" 'the last good version stays'
  assert_eq 'begin branch-changed:.omp/agent ' "$(goal_10_alerts)" 'exactly one alert after two runs'
  rm -rf "${US_SOURCES%/*}/fetched"
  goal_10_sync
  assert_eq trunk "$(cat "$US_AGENT/.omp/agent/skills/one/SKILL.md")" "after the owner confirmed it, the new branch arrives ($us_err)"
  assert_eq 'begin branch-changed:.omp/agent end branch-changed:.omp/agent ' "$(goal_10_alerts)" 'one message says that it is solved'
}

t_6_46() {
  goal_10_setup
  goal_10_rename
  local owner=$US_HOME/repos/agent-config
  assert_eq origin/main "$(us_git -C "$owner" symbolic-ref --short refs/remotes/origin/HEAD)" 'the local note is old'
  goal_10_sync
  assert_eq trunk "$(cat "$US_AGENT/.omp/agent/skills/one/SKILL.md" 2>/dev/null)" "the branch comes from the server, not from an old note ($us_err)"
  us_git -C "$owner" remote set-head origin -d || fail 'cannot remove the local note'
  rm -rf "${US_SOURCES%/*}/fetched"
  goal_10_sync
  assert_eq 0 "$us_rc" "a missing local note does not matter ($us_err)"
}

t_6_47() {
  goal_10_setup
  goal_10_sync
  us_git --git-dir="$G_REMOTE" symbolic-ref HEAD refs/heads/nowhere || fail 'cannot break the main branch'
  goal_10_sync
  assert_eq 1 "$us_rc" 'without a main branch on the server the sync stops'
  assert_eq 'begin branch-unknown:.omp/agent ' "$(goal_10_alerts)" 'it alerts and does not guess a branch'
}

t_6_48() {
  goal_10_setup
  local owner=$US_HOME/repos/agent-config
  printf 'local\n' >"$owner/skills/one/SKILL.md"
  us_git -C "$owner" commit -q -a -m 'not pushed' || fail 'cannot commit in the folder of the owner'
  goal_10_sync
  assert_eq 0 "$us_rc" "the sync works ($us_err)"
  assert_eq first "$(cat "$US_AGENT/.omp/agent/skills/one/SKILL.md")" 'the agent gets only what is pushed'
  assert_contains 'has commits that are not on main of the server' \
    "$("$UG_REPO_ROOT/host/bin/ug-status" --status-file "$G_STATUS")" 'ug-status says so'
}

t_6_42() {
  goal_10_setup
  goal_10_sync
  printf 'rewritten\n' >"$G_WORK/skills/one/SKILL.md"
  us_git -C "$G_WORK" commit -q -a --amend -m rewritten && us_git -C "$G_WORK" push -q --force origin main ||
    fail 'cannot rewrite the history'
  goal_10_sync
  goal_10_git_says 'Could not resolve host: example.invalid'
  goal_10_sync
  assert_eq 'begin history-rewritten:.omp/agent ' "$(goal_10_alerts)" 'no "solved" while the server cannot be asked'
  rm "$US_STUBS/git"
  rm -rf "${US_SOURCES%/*}/fetched"
  printf 'theme: [dark\n' >"$G_WORK/config.yml"
  goal_10_push 'invalid YAML'
  goal_10_sync
  goal_10_git_says 'Could not resolve host: example.invalid'
  rm -rf "${US_SOURCES%/*}/fetched"
  goal_10_sync
  assert_eq 'begin history-rewritten:.omp/agent end history-rewritten:.omp/agent begin config-invalid ' "$(goal_10_alerts)" \
    'no "solved" for a config that this run could not read'
}

t_6_49() {
  goal_10_setup
  us_repo
  printf '~/repos/alpha .agents/alpha\n' >>"$US_SOURCES"
  printf 'theme: [dark\n' >"$G_WORK/config.yml"
  goal_10_push 'invalid YAML'
  goal_10_sync
  assert_eq committed "$(cat "$US_AGENT/.agents/alpha/a.txt" 2>/dev/null)" "another source still arrives ($us_err)"
  assert_eq no "$([[ -e $US_AGENT/.omp/agent/config.yml ]] && echo yes || echo no)" 'nothing of the broken config arrives'
}

t_6_52() {
  goal_10_setup
  goal_10_sync
  goal_10_rename
  goal_10_sync
  us_git --git-dir="$G_REMOTE" symbolic-ref HEAD refs/heads/main || fail 'cannot name the old branch again'
  printf '#!/bin/sh\ncase " $* " in *" fetch "*) echo "fatal: SSL certificate problem" >&2; exit 128 ;; esac\nexec /usr/bin/git "$@"\n' >"$US_STUBS/git"
  chmod +x "$US_STUBS/git"
  goal_10_sync
  assert_eq 'begin branch-changed:.omp/agent end branch-changed:.omp/agent begin fetch-failed:.omp/agent ' "$(goal_10_alerts)" \
    'a solved problem ends, also when a later step fails'
}

t_6_55() {
  goal_10_setup
  goal_10_sync
  goal_10_git_says 'SSL certificate problem'
  goal_10_sync
  goal_10_git_says 'Could not resolve host: example.invalid'
  goal_10_sync
  assert_eq 'begin fetch-failed:.omp/agent ' "$(goal_10_alerts)" 'without a connection nothing is called solved'
  rm "$US_STUBS/git"
  printf 'rewritten\n' >"$G_WORK/skills/one/SKILL.md"
  us_git -C "$G_WORK" commit -q -a --amend -m rewritten && us_git -C "$G_WORK" push -q --force origin main ||
    fail 'cannot rewrite the history'
  goal_10_sync
  assert_eq 'begin fetch-failed:.omp/agent end fetch-failed:.omp/agent begin history-rewritten:.omp/agent ' "$(goal_10_alerts)" \
    'the old error ends when git works again, also if the answer is a new problem'
}

# What each result of a run proves to be in order, from the meaning of the ids:
# a later step can only be reached when the earlier ones worked.
fetch_result_proves() {
  case $1 in
    fetch-failed) printf 'unreachable\n' ;;
    no-access) printf 'fetch-failed unreachable\n' ;;
    branch-unknown) printf 'fetch-failed no-access unreachable\n' ;;
    branch-changed) printf 'branch-unknown fetch-failed no-access unreachable\n' ;;
    history-rewritten) printf 'branch-changed branch-unknown fetch-failed no-access unreachable\n' ;;
  esac
}

t_6_56() {
  goal_10_setup
  goal_10_sync
  local good_commit other_commit now id active=' ' expected='' answer
  good_commit=$(us_git --git-dir="$G_REMOTE" rev-parse main)
  other_commit=$(us_git --git-dir="$G_REMOTE" commit-tree "$good_commit^{tree}" -m 'another history') || fail 'cannot make another history'
  # The stub answers the question for the main branch as the file "answer" says.
  cat >"$US_STUBS/git" <<EOF
#!/bin/sh
case " \$* " in *" ls-remote "*) . "$UG_TMPDIR/answer" ;; esac
exec /usr/bin/git "\$@"
EOF
  chmod +x "$US_STUBS/git"
  # This order has each of the 20 changes between two of the five results once.
  for now in fetch-failed no-access fetch-failed branch-unknown fetch-failed branch-changed fetch-failed history-rewritten \
    no-access branch-unknown no-access branch-changed no-access history-rewritten \
    branch-unknown branch-changed branch-unknown history-rewritten branch-changed history-rewritten fetch-failed; do
    us_git --git-dir="$G_REMOTE" update-ref refs/heads/main "$good_commit"
    case $now in
      fetch-failed) answer='echo "fatal: SSL certificate problem" >&2; exit 128' ;;
      no-access) answer='echo "remote: Repository not found." >&2; exit 128' ;;
      branch-unknown) answer="echo '$good_commit	HEAD'; exit 0" ;;
      branch-changed) answer="printf 'ref: refs/heads/trunk\tHEAD\n'; exit 0" ;;
      history-rewritten)
        answer=:
        us_git --git-dir="$G_REMOTE" update-ref refs/heads/main "$other_commit"
        ;;
    esac
    printf '%s\n' "$answer" >"$UG_TMPDIR/answer"
    goal_10_sync
    for id in $(printf '%s\n' $active | sort); do
      [[ $id != "$now" && " $(fetch_result_proves "$now") " == *" $id "* ]] || continue
      expected+="end $id:.omp/agent "
      active=${active/ $id / }
    done
    [[ $active == *" $now "* ]] || { expected+="begin $now:.omp/agent " && active+="$now "; }
    assert_eq "$expected" "$(goal_10_alerts)" "the alerts after the result $now"
  done
}

t_6_53() {
  goal_10_setup
  us_repo
  printf '~/repos/alpha .agents/alpha\n' >"$US_SOURCES"
  mv "$US_HOME/repos/alpha/.git" "$US_HOME/repos/alpha/.git-away"
  goal_10_sync
  mv "$US_HOME/repos/alpha/.git-away" "$US_HOME/repos/alpha/.git"
  goal_10_sync
  assert_eq 'begin delivery-failed end delivery-failed ' "$(goal_10_alerts)" "it ends without a config repo too ($us_err)"
}

t_6_54() {
  goal_10_setup
  us_rc=0
  HOME=$US_HOME PATH=$US_STUBS:/usr/bin:/bin "$US_SRC/host/bin/ug-sync" --wrong 2>"$UG_TMPDIR/err" || us_rc=$?
  assert_eq "$ug_exit_usage" "$us_rc" "a wrong word is refused ($(cat "$UG_TMPDIR/err"))"
  assert_eq no "$([[ -e $G_STATUS ]] && echo yes || echo no)" 'nothing is done'
}

t_6_50() {
  goal_10_setup
  goal_10_sync
  goal_10_git_says 'SSL certificate problem: unable to get local issuer certificate'
  goal_10_sync
  assert_eq 'begin fetch-failed:.omp/agent ' "$(goal_10_alerts)" 'an error that does not pass by itself alerts at once'
}

t_6_51() {
  goal_10_setup
  local file bin=$UG_TMPDIR/no-timeout
  mkdir "$bin"
  for file in /bin/* /usr/bin/*; do
    [[ ${file##*/} == timeout || -e $bin/${file##*/} ]] || ln -s "$file" "$bin/${file##*/}"
  done
  us_rc=0
  HOME=$US_HOME PATH=$US_STUBS:$bin "$US_SRC/host/bin/ug-sync" --status-file "$G_STATUS" 2>"$UG_TMPDIR/err" || us_rc=$?
  assert_eq "$ug_exit_settings" "$us_rc" "without a timeout program the sync refuses ($(cat "$UG_TMPDIR/err"))"
  assert_contains 'no timeout program' "$(cat "$UG_TMPDIR/err")" 'the message says why'
  assert_eq no "$([[ -e ${US_SOURCES%/*}/fetched ]] && echo yes || echo no)" 'nothing is fetched'
}

t_6_43() {
  ug_mktemp_dir
  local rc=0
  mkdir -p "$UG_TMPDIR/host/bin" "$UG_TMPDIR/shared" "$UG_TMPDIR/bin"
  cp "$UG_REPO_ROOT/host/bin/ug-status" "$UG_TMPDIR/host/bin/"
  printf 'status_dir=%s\n' "$UG_TMPDIR/shared" >"$UG_TMPDIR/host/facts"
  ln -s "$UG_TMPDIR/host/bin/ug-status" "$UG_TMPDIR/bin/ug-status"
  printf '{"format":1,"program":"underground","state":"ok","facts":[{"name":"last look","text":"%s"}],"messages":[]}\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$UG_TMPDIR/shared/underground.json"
  "$UG_TMPDIR/bin/ug-status" >"$UG_TMPDIR/out" 2>&1 || rc=$?
  assert_eq 0 "$rc" "ug-status works through its link ($(cat "$UG_TMPDIR/out"))"
}

t_6_44() {
  goal_10_setup
  goal_10_sync
  cat >"$US_STUBS/git" <<'EOF'
#!/bin/sh
case " $* " in
  *' fetch '*) echo 'remote: Repository not found.' >&2; exit 128 ;;
esac
exec /usr/bin/git "$@"
EOF
  chmod +x "$US_STUBS/git"
  goal_10_sync
  assert_eq 'begin no-access:.omp/agent ' "$(goal_10_alerts)" 'a refused login alerts at once'
}

t_6_41() {
  ug_mktemp_dir
  local sf=$UG_TMPDIR/status.json rc=0 out
  printf '{"format":1,"program":"underground","state":"ok","facts":[{"name":"last look","text":"2026-01-01T00:00:00Z"}],"messages":[]}\n' >"$sf"
  out=$("$UG_REPO_ROOT/host/bin/ug-status" --status-file "$sf" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'an old status needs attention, also when it says ok'
  assert_contains 'has not run for more than 10 minutes' "$out" 'ug-status says why'
}

t_6_35() {
  us_fixture
  local log=$UG_TMPDIR/alerts.jsonl state=$UG_TMPDIR/alerts-active pat=$UG_REPO_ROOT/host/agent/secret-pattern rc=0
  local cmd="cat >> '$log'"
  (
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash" &&
      source "$UG_REPO_ROOT/host/lib/sources.bash" &&
      ug_sync_alert "$cmd" underground begin sync-failed 'sync broke token=supersecretvalue123' 'run ug-sync' '2026-12-25T17:00:00Z' "$state" "$pat" &&
      ug_sync_alert "$cmd" underground begin sync-failed 'sync still broke' 'run ug-sync' '2026-12-25T17:01:00Z' "$state" "$pat" &&
      ug_sync_alert "$cmd" underground end sync-failed 'sync recovered' 'nothing to do' '2026-12-25T17:02:00Z' "$state" "$pat"
  ) 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" 'alert begin/dedup/end succeeds'
  assert_eq 2 "$(wc -l <"$log" | tr -d ' ')" 'alert fires once on begin and once on end'
  assert_contains 'message redacted' "$(head -n 1 "$log")" 'secret text is redacted before alerting'
  assert_eq no "$(grep -q supersecretvalue123 "$log" && echo yes || echo no)" 'raw secret never appears in alert payload'
}

t_6_36() {
  us_fixture
  local sf=$UG_TMPDIR/status.json rc=0 out
  (
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash" &&
      source "$UG_REPO_ROOT/host/lib/sources.bash" &&
      ug_sync_write_status "$sf" ok abc1234 "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  ) || rc=$?
  assert_eq 0 "$rc" 'ug_sync_write_status writes ok status'
  out=$("$UG_REPO_ROOT/host/bin/ug-status" --json --status-file "$sf" 2>&1) || rc=$?
  assert_eq 0 "$rc" 'ug-status exits 0 on ok state'
  assert_contains '"state":"ok"' "$out" 'ug-status prints format-1 ok JSON'
  (
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash" &&
      source "$UG_REPO_ROOT/host/lib/sources.bash" &&
      ug_sync_write_status "$sf" attention abc1234 '2026-12-25T17:05:00Z' sync-failed 'sync failed' 'run ug-sync'
  ) || fail 'cannot write attention status'
  rc=0
  out=$("$UG_REPO_ROOT/host/bin/ug-status" --json --status-file "$sf" 2>&1) || rc=$?
  assert_eq 1 "$rc" 'ug-status exits 1 on attention state'
  assert_contains '"state":"attention"' "$out" 'ug-status prints attention JSON'
}
