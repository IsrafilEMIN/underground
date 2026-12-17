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
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$US_ROOT/code/bin/agent-unpack" AGENT_HOME="$US_AGENT" &&
    chmod +x "$US_ROOT/code/bin/agent-unpack" || fail 'cannot make the unpack helper executable'
}

us_inodes() {
  local dir=$1
  (
    cd "$dir" || exit 1
    find . -print | LC_ALL=C sort | while IFS= read -r p; do
      printf '%s %s\n' "$(stat -f '%i' "$p")" "$p"
    done
  )
}

us_yaml_json() {
  /usr/bin/ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' "$1"
}

t_6_1() {
  us_fixture
  us_repo
  cat >"$US_SOURCES" <<'EOF'
~/repos/alpha apps/alpha
EOF
  us_run
  assert_eq 0 "$us_rc" "ug-sync with one good source exits 0 ($us_err)"
  assert_eq committed "$(cat "$US_AGENT/apps/alpha/a.txt" 2>/dev/null)" 'the agent target holds the committed file, not the working copy'
  assert_eq ugagent "$(cat "$UG_TMPDIR/sudo.users")" 'the unpack helper runs once, as the agent user'
  assert_contains 'ug-sync: synced ugagent:apps/alpha' "$us_err" 'the log names the synced target'
}

t_6_2() {
  us_fixture
  us_run
  assert_eq 1 "$us_rc" 'ug-sync with no sources file exits 1'
  assert_contains "no $US_SOURCES; run host/bin/ug-setup" "$us_err" 'the log names the missing sources file'
  assert_eq no "$([[ -e $UG_TMPDIR/sudo.users ]] && echo yes || echo no)" 'nothing is unpacked'
  : >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "the same fixture with an empty sources file exits 0 ($us_err)"
}

t_6_9() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config om oc out
  mkdir -p "$cfg/harnesses/opencode" "$cfg/harnesses/omp"
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf 'memory:\n  backend: root\n' >"$cfg/config.yml"
  printf 'memory:\n  backend: omp\n' >"$cfg/harnesses/omp/config.yml"
  cat >"$cfg/models.yml" <<'YAML'
providers:
  strata:
    baseUrl: "http://100.112.254.92:8081/v1"
    api: openai-completions
    apiKey: STRATA_API_KEY
    models:
      - id: qwen3.8-flash-next-iq3_s
        name: Qwen3.8 Flash Next (IQ3_S)
        context: 262144
        maxTokens: 16384
        reasoning: true
        thinking:
          efforts: [low, medium, xhigh]
        compat:
          thinkingFormat: qwen-chat-template
default: strata/qwen3.8-flash-next-iq3_s
YAML
  printf '{"$schema":"https://opencode.ai/config.json","theme":"dark-poimandres"}\n' >"$cfg/harnesses/opencode/opencode.jsonc"
  printf '{"cli":true}\n' >"$cfg/harnesses/opencode/cli.json"
  printf '{"password":"generated"}\n' >"$cfg/harnesses/opencode/service.json"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the opencode fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync renders omp and auto-added opencode targets ($us_err)"
  om=$US_AGENT/.omp/agent
  oc=$US_AGENT/.config/opencode
  out=$(us_yaml_json "$om/models.yml")
  assert_eq null "$(jq -r '.default' <<<"$out")" 'the omp target drops the canonical default'
  assert_eq null "$(jq -r '.providers.strata.models[0].context' <<<"$out")" \
    'the omp target drops canonical context'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'the omp target maps context to contextWindow'
  assert_eq STRATA_API_KEY "$(jq -r '.providers.strata.apiKey' <<<"$out")" 'the omp target keeps the bare key'
  assert_eq $'memory:\n  backend: omp' "$(cat "$om/config.yml")" \
    'the omp target prefers harnesses/omp/config.yml'
  assert_eq no "$([[ -e $om/harnesses ]] && echo yes || echo no)" \
    'the omp target does not install the repository harness layout'
  assert_eq no "$([[ -e $om/AGENTS.md ]] && echo yes || echo no)" \
    'the omp target leaves AGENTS.md to the shared .agents copy'
  assert_eq '# shared rules' "$(cat "$US_AGENT/.agents/AGENTS.md")" 'the shared AGENTS.md is placed at .agents'
  assert_eq strata/qwen3.8-flash-next-iq3_s "$(jq -r '.model' "$oc/opencode.jsonc")" \
    'the auto-added opencode target names the default model'
  assert_eq '{file:/Library/Underground/engine-key}' \
    "$(jq -r '.providers.strata.settings.apiKey' "$oc/opencode.jsonc")" \
    'the opencode target points at the engine key file'
  assert_eq yes "$([[ -f $oc/cli.json ]] && echo yes || echo no)" 'the opencode target carries cli.json'
  assert_eq no "$([[ -e $oc/service.json ]] && echo yes || echo no)" 'the opencode target does not overwrite service.json'
  assert_contains 'ug-sync: synced ugagent:.config/opencode' "$us_err" 'the log names the opencode target'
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

t_6_12() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config oc
  mkdir -p "$cfg/harnesses/opencode"
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  cat >"$cfg/models.yml" <<'YAML'
providers:
  strata:
    baseUrl: "http://100.112.254.92:8081/v1"
    api: openai-completions
    apiKey: STRATA_API_KEY
    models:
      - id: qwen3.8-flash-next-iq3_s
        name: Qwen3.8 Flash Next
default: strata/qwen3.8-flash-next-iq3_s
YAML
  cat >"$cfg/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","mcp":{"servers":{"existing":{"type":"remote","url":"https://example.com/mcp"},"browse":{"type":"local","command":["@UG_ROOT@/code/bin/browse","mcp"]}}},"instructions":["CONTRIBUTING.md"]}
JSON
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the opencode defaults fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync renders the opencode defaults ($us_err)"
  oc=$US_AGENT/.config/opencode/opencode.jsonc
  assert_eq local "$(jq -r '.mcp.servers.browse.type' "$oc")" 'opencode configures browse as a local MCP server'
  assert_eq "$US_ROOT/code/bin/browse mcp" \
    "$(jq -r '.mcp.servers.browse.command | join(" ")' "$oc")" 'opencode runs the pinned browse binary'
  assert_eq 'https://example.com/mcp' "$(jq -r '.mcp.servers.existing.url' "$oc")" \
    'opencode keeps the MCP servers the template already has'
  assert_eq 'CONTRIBUTING.md' "$(jq -r '.instructions | join(" ")' "$oc")" \
    'opencode keeps the template instructions'
  assert_eq no "$(grep -q '@UG_ROOT@' "$oc" && echo yes || echo no)" \
    'the opencode template root placeholder resolves'
}

t_6_13() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config oc
  mkdir -p "$cfg/harnesses/opencode"
  cat >"$cfg/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","theme":"dark-poimandres","model":"opencode-go/deepseek-v4.1-flash","mcp":{"servers":{"browse":{"type":"local","command":["@UG_ROOT@/code/bin/browse","mcp"]}}}}
JSON
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the template-only fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync renders an opencode template without models.yml ($us_err)"
  oc=$US_AGENT/.config/opencode/opencode.jsonc
  assert_eq dark-poimandres "$(jq -r '.theme' "$oc")" 'the template-only config keeps the template theme'
  assert_eq opencode-go/deepseek-v4.1-flash "$(jq -r '.model' "$oc")" 'the template-only config keeps the template model'
  assert_eq local "$(jq -r '.mcp.servers.browse.type' "$oc")" 'the template-only config keeps its browse MCP server'
  assert_eq "$US_ROOT/code/bin/browse mcp" \
    "$(jq -r '.mcp.servers.browse.command | join(" ")' "$oc")" \
    'the template-only config expands the browse command'
  assert_eq null "$(jq -r '.instructions' "$oc")" \
    'the template-only config adds no instructions'
}

t_6_14() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config out
  mkdir -p "$cfg/skills/digest" "$cfg/agents" "$cfg/commands" "$cfg/rules" "$cfg/harnesses/claude" ||
    fail 'cannot make the claude fixture'
  printf '# shared rules\n- run tests\n' >"$cfg/AGENTS.md"
  printf 'reply in lowercase\n' >"$cfg/RULES.md"
  printf '# Watchdog notes\nwatch comments\n' >"$cfg/WATCHDOG.md"
  printf 'folded rules\n' >"$cfg/rules/extra.md"
  printf -- '---\nname: digest\ndescription: summarize\n---\n# Digest\n' >"$cfg/skills/digest/SKILL.md"
  printf -- '---\nname: reviewer\ndescription: review\n---\n# Reviewer\n' >"$cfg/agents/reviewer.md"
  printf '/review: review the change\n' >"$cfg/commands/review.md"
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' >"$cfg/harnesses/claude/settings.json"
  printf 'custom claude file\n' >"$cfg/harnesses/claude/CLAUDE.md"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the claude fixture'
  printf '~/repos/agent-config .claude\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync formats the claude target ($us_err)"
  out=$US_AGENT/.claude
  assert_eq $'## AGENTS.md\n\n# shared rules\n- run tests\n\n## RULES.md\n\nreply in lowercase\n\n## WATCHDOG.md\n\n# Watchdog notes\nwatch comments' \
    "$(cat "$out/CLAUDE.md")" 'an explicit claude source folds the rule files into CLAUDE.md'
  assert_eq no "$([[ -e $US_AGENT/.agents ]] && echo yes || echo no)" \
    'an explicit claude source leaves no dangling .agents imports'
  assert_eq 'Bash(ls:*)' "$(jq -r '.permissions.allow[0]' "$out/settings.json")" \
    'the claude harness ships settings.json'
  assert_eq yes "$([[ -f $out/skills/digest/SKILL.md ]] && echo yes || echo no)" 'skills are synced to claude'
  assert_eq yes "$([[ -f $out/agents/reviewer.md ]] && echo yes || echo no)" 'agents are synced to claude'
  assert_eq yes "$([[ -f $out/commands/review.md ]] && echo yes || echo no)" 'commands are synced to claude'
  assert_eq no "$([[ -e $out/rules ]] && echo yes || echo no)" 'rules/ is not copied to claude'
  assert_eq no "$([[ -e $out/harnesses ]] && echo yes || echo no)" 'the repository harness layout is not synced to claude'
  assert_eq no "$([[ -e $out/models.yml || -e $out/models.json ]] && echo yes || echo no)" \
    'claude gets no model catalog'
  assert_contains 'ug-sync: synced ugagent:.claude' "$us_err" 'the log names the claude target'
}

t_6_15() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config claude
  mkdir -p "$cfg" || fail 'cannot make the agent-config fixture'
  printf '# shared rules\n- run tests\n' >"$cfg/AGENTS.md"
  printf 'reply in lowercase\n' >"$cfg/RULES.md"
  printf '# Watchdog notes\nwatch comments\n' >"$cfg/WATCHDOG.md"
  printf '{}\n' >"$cfg/config.yml"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the agent-config fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync auto-derives the claude target ($us_err)"
  claude=$US_AGENT/.claude
  assert_eq yes "$([[ -f $claude/CLAUDE.md ]] && echo yes || echo no)" 'the .omp/agent source also fills .claude'
  assert_eq $'@~/.agents/AGENTS.md\n@~/.agents/RULES.md\n@~/.agents/WATCHDOG.md' "$(cat "$claude/CLAUDE.md")" \
    'the auto-derived .claude target imports only the shared rule files that exist'
  assert_contains 'ug-sync: synced ugagent:.claude' "$us_err" 'the log names the auto-derived claude target'
  assert_eq 3 "$(wc -l <"$UG_TMPDIR/sudo.users" | tr -d ' ')" \
    'the omp config is unpacked once each for .omp/agent, the auto-derived .claude and the home files'

  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$US_ROOT/code/bin/agent-unpack" AGENT_HOME="$US_AGENT"
  chmod +x "$US_ROOT/code/bin/agent-unpack" || fail 'cannot make the unpack helper executable'
  mkdir -p "$US_AGENT/.omp/agent" "$claude" || fail 'cannot seed the old targets'
  printf 'old placed\n' >"$US_AGENT/.omp/agent/AGENTS.md"
  printf 'AGENTS.md\n' >"$US_AGENT/.omp/agent/.ug-names"
  printf '## AGENTS.md\n\n# shared rules\n- run tests\n' >"$claude/CLAUDE.md"
  printf 'CLAUDE.md\n' >"$claude/.ug-names"
  us_run
  assert_eq 0 "$us_rc" "a sync over the old placement exits 0 ($us_err)"
  assert_eq no "$([[ -e $US_AGENT/.omp/agent/AGENTS.md ]] && echo yes || echo no)" \
    'the next sync removes the old placed .omp/agent/AGENTS.md'
  assert_eq $'@~/.agents/AGENTS.md\n@~/.agents/RULES.md\n@~/.agents/WATCHDOG.md' "$(cat "$claude/CLAUDE.md")" \
    'the old concatenated CLAUDE.md becomes the stub'

  rm -rf "$US_AGENT" "$UG_TMPDIR/sudo.users" && mkdir -p "$US_AGENT"
  cat >"$US_SOURCES" <<'EOF'
~/repos/agent-config .omp/agent
~/repos/agent-config/ .claude
EOF
  us_run
  assert_eq 0 "$us_rc" "an explicit claude target is accepted next to .omp/agent ($us_err)"
  assert_eq $'@~/.agents/AGENTS.md\n@~/.agents/RULES.md\n@~/.agents/WATCHDOG.md' "$(cat "$US_AGENT/.claude/CLAUDE.md")" \
    'a trailing slash names the same repo, so the claude target imports the placed rules'
  assert_eq 3 "$(wc -l <"$UG_TMPDIR/sudo.users" | tr -d ' ')" 'an explicit claude target is not synced twice'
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
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$US_ROOT/code/bin/agent-unpack" AGENT_HOME="$US_AGENT"
  chmod +x "$US_ROOT/code/bin/agent-unpack" || fail 'cannot make the unpack helper executable'
  us_run
  assert_eq 0 "$us_rc" "ug-sync places the home files ($us_err)"
  assert_eq '# shared rules' "$(cat "$US_AGENT/.agents/AGENTS.md" 2>/dev/null)" 'the root AGENTS.md is placed at .agents/AGENTS.md'
  assert_eq 'reply in lowercase' "$(cat "$US_AGENT/.agents/RULES.md" 2>/dev/null)" 'the root RULES.md is placed at .agents/RULES.md'
  assert_eq $'# Watchdog notes\nwatch comments' "$(cat "$US_AGENT/.agents/WATCHDOG.md" 2>/dev/null)" \
    'the root WATCHDOG.md is placed at .agents/WATCHDOG.md'
  assert_eq '# index' "$(cat "$US_AGENT/personal-agent/AGENTS.md" 2>/dev/null)" 'home/personal-agent/AGENTS.md is placed'
  assert_eq '# receipts' "$(cat "$US_AGENT/personal-agent/personal-finance/AGENTS.md" 2>/dev/null)" \
    'a nested home file is placed'
  assert_eq 555 "$(stat -f '%Lp' "$US_AGENT/personal-agent/haircut/run.sh")" \
    'an executable home file is placed mode 555'
  assert_eq 444 "$(stat -f '%Lp' "$US_AGENT/personal-agent/AGENTS.md")" 'an ordinary home file is placed mode 444'
  assert_eq no "$([[ -e $US_AGENT/.omp/agent/home ]] && echo yes || echo no)" 'the omp copy has no home folder'
  assert_contains 'ug-sync: synced ugagent:home files' "$us_err" 'the log names the placement'
}

t_6_17() {
  us_fixture
  us_config_with_home .claude/CLAUDE.md
  us_run
  assert_eq 1 "$us_rc" 'a home file inside a sync target fails'
  assert_contains 'home file .claude/CLAUDE.md lies inside the sync target .claude' "$us_err" 'the log names the clash'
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
  mkdir -p "$repo/harnesses/opencode"
  printf '%s\n' '{"$schema":"https://opencode.ai/config.json","model":"strata/@ENGINE_MODEL@"}' \
    >"$repo/harnesses/opencode/opencode.jsonc"
  us_git -C "$repo" add models.yml config.yml harnesses/opencode/opencode.jsonc &&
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
  assert_eq 600 "$(stat -f %Lp "$cache")" 'the discovery cache is private'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl \
    "$(jq -r '.providers.strata.models[0].id' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the omp model id comes from discovery'
  assert_eq 'strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh' \
    "$(jq -r '.modelRoles.default' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/config.yml")")" \
    'the omp role resolves through discovery'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl \
    "$(jq -r '.providers.strata.models | keys[0]' "$US_AGENT/.config/opencode/opencode.jsonc")" \
    'the opencode provider key comes from discovery'
  assert_eq no "$(grep -q '@ENGINE_MODEL@' "$US_AGENT/.omp/agent/models.yml" \
    "$US_AGENT/.config/opencode/opencode.jsonc" && echo yes || echo no)" 'no rendered file keeps the token'
  assert_eq no "$(grep -q 'engine-secret' "$us_err" && echo yes || echo no)" 'the sync log never holds the engine key'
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
  assert_eq 4096 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/models.yml")")" \
    'the renderer caps maxTokens with the cached output limit'
  assert_eq strata/old-model \
    "$(jq -r '.modelRoles.slow' <<<"$(us_yaml_json "$US_AGENT/.omp/agent/config.yml")")" \
    'the cached model fills the roles'
  assert_contains 'engine discovery: cannot read' "$us_err" 'the failure logs one discovery line'
  assert_eq no "$(grep -q 'engine-secret' "$us_err" && echo yes || echo no)" 'the failure log never holds the engine key'
  assert_eq no "$(grep -q 'engine-secret' "$UG_TMPDIR/curl.argv" && echo yes || echo no)" \
    'the failed attempt never puts the engine key on the command line'
}

t_6_20() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config
  mkdir -p "$cfg" || fail 'cannot make the partial agent-config fixture'
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf '# Watchdog notes\nwatch comments\n' >"$cfg/WATCHDOG.md"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the partial agent-config fixture'
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync renders a partial rule set ($us_err)"
  assert_eq $'@~/.agents/AGENTS.md\n@~/.agents/WATCHDOG.md' "$(cat "$US_AGENT/.claude/CLAUDE.md")" \
    'CLAUDE.md imports only the root rule files that exist'
  assert_eq no "$([[ -e $US_AGENT/.agents/RULES.md ]] && echo yes || echo no)" \
    'a missing RULES.md is not placed at .agents'

  rm -f "$cfg/AGENTS.md" "$cfg/WATCHDOG.md"
  mkdir -p "$cfg/harnesses/claude"
  printf 'custom claude file\n' >"$cfg/harnesses/claude/CLAUDE.md"
  printf '{"permissions":{"allow":[]}}\n' >"$cfg/harnesses/claude/settings.json"
  us_git -C "$cfg" add -A && us_git -C "$cfg" commit -q -m custom ||
    fail 'cannot commit the harness-only claude fixture'
  rm -rf "$US_AGENT" && mkdir -p "$US_AGENT"
  us_run
  assert_eq 0 "$us_rc" "ug-sync renders a harness-only claude target ($us_err)"
  assert_eq yes "$([[ -e $US_AGENT/.claude/settings.json ]] && echo yes || echo no)" \
    'the harness-only claude target still ships settings.json'
  assert_eq no "$([[ -e $US_AGENT/.claude/CLAUDE.md ]] && echo yes || echo no)" \
    'a copied harness CLAUDE.md does not survive without root rule files'
}

t_6_21() {
  us_fixture
  us_config_with_home
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$US_ROOT/code/bin/agent-unpack" AGENT_HOME="$US_AGENT"
  chmod +x "$US_ROOT/code/bin/agent-unpack" || fail 'cannot make the unpack helper executable'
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
  printf '~/repos/alpha apps/alpha\n' >"$US_SOURCES"
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync writes the target ($us_err)"
  local target=$US_AGENT/apps/alpha key inodes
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
  printf '~/repos/alpha apps/alpha\n' >"$US_SOURCES"
  us_unpack
  us_run
  local target=$US_AGENT/apps/alpha key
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
  assert_contains 'ug-sync: synced ugagent:apps/alpha' "$us_err" 'a new commit logs the sync'
}

t_6_25() {
  us_fixture
  us_config_with_home
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync places the home files ($us_err)"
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
  assert_eq 131072 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$(us_yaml_json "$om/models.yml")")" \
    'the rerender takes the new context'
  [[ $key != "$(cat "$om/.ug-key" 2>/dev/null)" ]] || fail 'a changed engine cache changes the content key'
  assert_contains 'ug-sync: synced ugagent:.omp/agent' "$us_err" 'a changed engine cache logs the sync'
}

t_6_27() {
  us_fixture
  us_repo
  printf '~/repos/alpha apps/alpha\n' >"$US_SOURCES"
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync writes the target ($us_err)"
  local target=$US_AGENT/apps/alpha
  rm -rf "$target"
  us_run
  assert_eq 0 "$us_rc" "a missing target resyncs ($us_err)"
  assert_eq committed "$(cat "$target/a.txt" 2>/dev/null)" 'a missing target is restored'
  assert_eq a.txt "$(cat "$target/.ug-names" 2>/dev/null)" 'a missing target gets its manifest back'
  assert_contains 'ug-sync: synced ugagent:apps/alpha' "$us_err" 'a missing target logs the sync'

  rm -f "$target/.ug-names"
  us_run
  assert_eq 0 "$us_rc" "a missing manifest resyncs ($us_err)"
  assert_eq a.txt "$(cat "$target/.ug-names" 2>/dev/null)" 'a missing manifest is restored'
  assert_contains 'ug-sync: synced ugagent:apps/alpha' "$us_err" 'a missing manifest logs the sync'

  rm -f "$target/a.txt"
  us_run
  assert_eq 0 "$us_rc" "a missing entry resyncs ($us_err)"
  assert_eq committed "$(cat "$target/a.txt" 2>/dev/null)" 'a missing entry is restored'
  assert_contains 'ug-sync: synced ugagent:apps/alpha' "$us_err" 'a missing entry logs the sync'
}

t_6_28() {
  us_fixture
  us_config_with_home
  us_unpack
  us_run
  assert_eq 0 "$us_rc" "the first sync renders the formatter targets ($us_err)"
  local om=$US_AGENT/.omp/agent claude=$US_AGENT/.claude key claude_key
  key=$(cat "$om/.ug-key" 2>/dev/null)
  claude_key=$(cat "$claude/.ug-key" 2>/dev/null)
  [[ -n $key && -n $claude_key ]] || fail 'the first sync writes the formatter keys'
  printf '\n' >>"$US_SRC/host/lib/config-format.rb" || fail 'cannot change the formatter'
  us_run
  assert_eq 0 "$us_rc" "a formatter change syncs ($us_err)"
  [[ $key != "$(cat "$om/.ug-key" 2>/dev/null)" ]] || fail 'a formatter change changes the .omp/agent key'
  [[ $claude_key != "$(cat "$claude/.ug-key" 2>/dev/null)" ]] || fail 'a formatter change changes the .claude key'
  assert_contains 'ug-sync: synced ugagent:.omp/agent' "$us_err" 'a formatter change rerenders .omp/agent'
  assert_contains 'ug-sync: synced ugagent:.claude' "$us_err" 'a formatter change rerenders .claude'
}

t_6_29() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config out key live_before key_before rc
  mkdir -p "$cfg/harnesses/hermes" "$cfg/skills/digest" || fail 'cannot make the hermes fixture dirs'
  printf '# shared rules\n' >"$cfg/AGENTS.md"
  printf 'memory:\n  backend: mnemopi\n' >"$cfg/config.yml"
  printf -- '---\nname: digest\ndescription: summarize\n---\n# Digest\n' >"$cfg/skills/digest/SKILL.md"
  cat >"$cfg/harnesses/hermes/config.yaml" <<'YAML'
model:
  default: "@ENGINE_MODEL@"
webapp:
  enabled: true
  port: 9120
  host: 127.0.0.1
hooks_auto_accept: true
YAML
  printf 'SECRET=from-source\n' >"$cfg/harnesses/hermes/.env"
  printf '{"from_source":true}\n' >"$cfg/harnesses/hermes/auth.json"
  printf 'not synced\n' >"$cfg/harnesses/hermes/SOUL.md"
  printf 'other\n' >"$cfg/harnesses/hermes/other.yaml"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit the hermes fixture'
  us_unpack
  mkdir -p "$US_AGENT/.hermes" || fail 'cannot make the agent hermes dir'
  printf 'SECRET=keep\n' >"$US_AGENT/.hermes/.env"
  printf '{"keep":true}\n' >"$US_AGENT/.hermes/auth.json"
  cat >"$US_AGENT/.hermes/config.yaml" <<'YAML'
model:
  default: local-old
webapp:
  enabled: false
  port: 1
dashboard:
  basic_auth:
    username: local-owner
    password_hash: "scrypt:32768:8:1$salt$hash"
    password: ""
    secret: local-secret-value
YAML
  printf '~/repos/agent-config .omp/agent\n' >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "ug-sync derives .hermes from .omp/agent ($us_err)"
  assert_contains 'ug-sync: synced ugagent:.hermes' "$us_err" 'the log names the derived hermes target'
  assert_eq / "$(tail -n 1 "$UG_TMPDIR/sudo.pwd" 2>/dev/null)" 'ug-sync runs the unpack helper from /'
  assert_eq 600 "$(stat -f '%Lp' "$US_AGENT/.hermes/config.yaml")" 'a merged hermes config is private'
  out=$US_AGENT/.hermes/config.yaml
  out=$(us_yaml_json "$out") || fail 'the synced hermes config is not valid yaml'
  assert_eq 127.0.0.1 "$(jq -r '.webapp.host' <<<"$out")" \
    'the synced hermes config copies the literal webapp host'
  assert_eq '@ENGINE_MODEL@' "$(jq -r '.model.default' <<<"$out")" \
    'the hermes config template is copied without engine transforms'
  assert_eq 9120 "$(jq -r '.webapp.port' <<<"$out")" 'the synced hermes config takes the template port'
  assert_eq true "$(jq -r '.hooks_auto_accept' <<<"$out")" 'the synced hermes config takes the template hook setting'
  assert_eq local-owner "$(jq -r '.dashboard.basic_auth.username' <<<"$out")" \
    'a resync keeps the local dashboard username'
  assert_eq 'scrypt:32768:8:1$salt$hash' "$(jq -r '.dashboard.basic_auth.password_hash' <<<"$out")" \
    'a resync keeps the local dashboard password hash'
  assert_eq local-secret-value "$(jq -r '.dashboard.basic_auth.secret' <<<"$out")" \
    'a resync keeps the local dashboard signing secret'
  assert_eq '' "$(jq -r '.dashboard.basic_auth.password' <<<"$out")" \
    'a resync keeps the dashboard plaintext password empty'
  assert_eq 'SECRET=keep' "$(cat "$US_AGENT/.hermes/.env" 2>/dev/null)" 'a resync leaves ~/.hermes/.env alone'
  assert_eq '{"keep":true}' "$(cat "$US_AGENT/.hermes/auth.json" 2>/dev/null)" 'a resync leaves ~/.hermes/auth.json alone'
  assert_eq config.yaml "$(cat "$US_AGENT/.hermes/.ug-names" 2>/dev/null)" \
    'the hermes manifest lists only config.yaml'
  assert_eq no "$([[ -e $US_AGENT/.hermes/SOUL.md || -e $US_AGENT/.hermes/other.yaml ]] && echo yes || echo no)" \
    'the hermes target does not copy other harness files'
  assert_eq no "$(grep -q 'from-source' "$US_AGENT/.hermes/.env" && echo yes || echo no)" \
    'the hermes target does not copy the source .env'
  assert_eq no "$(grep -q 'from_source' "$US_AGENT/.hermes/auth.json" && echo yes || echo no)" \
    'the hermes target does not copy the source auth.json'

  key=$(cat "$US_AGENT/.hermes/.ug-key" 2>/dev/null)
  [[ -n $key ]] || fail 'the hermes target gets a content key'
  : >"$UG_TMPDIR/sudo.users"
  us_run
  assert_eq 0 "$us_rc" "an unchanged hermes target sync exits 0 ($us_err)"
  assert_eq '' "$us_err" 'an unchanged hermes target sync logs nothing'
  assert_eq "$key" "$(cat "$US_AGENT/.hermes/.ug-key" 2>/dev/null)" 'an unchanged sync keeps the hermes key'
  [[ ! -s $UG_TMPDIR/sudo.users ]] || fail 'an unchanged sync does not unpack .hermes again'

  live_before=$(cat "$US_AGENT/.hermes/config.yaml")
  key_before=$(cat "$US_AGENT/.hermes/.ug-key")
  printf '\ndashboard:\n  basic_auth:\n    username: source-owner\n    password_hash: source-hash\n' \
    >>"$cfg/harnesses/hermes/config.yaml"
  us_git -C "$cfg" add harnesses/hermes/config.yaml && us_git -C "$cfg" commit -q -m bad-hermes ||
    fail 'cannot commit the bad hermes template'
  us_run
  assert_eq 1 "$us_rc" 'ug-sync refuses a hermes template that sets dashboard.basic_auth'
  assert_contains 'must not set dashboard.basic_auth; it is local to ~/.hermes/config.yaml' "$us_err" \
    'the log says dashboard.basic_auth is local'
  assert_contains "cannot sync $cfg to ugagent:.hermes" "$us_err" \
    'the log names the refused hermes target'
  assert_eq "$live_before" "$(cat "$US_AGENT/.hermes/config.yaml")" \
    'a refused hermes template leaves the live config unchanged'
  assert_eq "$key_before" "$(cat "$US_AGENT/.hermes/.ug-key")" \
    'a refused hermes template leaves the live key unchanged'

  mkdir -p "$UG_TMPDIR/hermes-extra" "$UG_TMPDIR/hermes-link" || fail 'cannot make the hermes archive dirs'
  printf 'model:\n  default: from-archive\n' >"$UG_TMPDIR/hermes-extra/config.yaml"
  printf 'extra\n' >"$UG_TMPDIR/hermes-extra/extra.txt"
  tar -C "$UG_TMPDIR/hermes-extra" -cf "$UG_TMPDIR/hermes-extra.tar" .
  rc=0
  "$US_ROOT/code/bin/agent-unpack" .hermes <"$UG_TMPDIR/hermes-extra.tar" \
    >"$UG_TMPDIR/hermes-extra.out" 2>"$UG_TMPDIR/hermes-extra.err" || rc=$?
  assert_eq 1 "$rc" 'agent-unpack refuses extra archive entries for .hermes'
  assert_contains 'only config.yaml may be placed in .hermes, so nothing changed' \
    "$(cat "$UG_TMPDIR/hermes-extra.err")" 'the refusal names the extra hermes archive entry'
  assert_eq "$live_before" "$(cat "$US_AGENT/.hermes/config.yaml")" \
    'an extra-entry refusal leaves the live hermes config unchanged'
  ln -s /nonexistent/config.yaml "$UG_TMPDIR/hermes-link/config.yaml" ||
    fail 'cannot make the hermes symlink fixture'
  tar -C "$UG_TMPDIR/hermes-link" -cf "$UG_TMPDIR/hermes-link.tar" ./config.yaml
  rc=0
  "$US_ROOT/code/bin/agent-unpack" .hermes <"$UG_TMPDIR/hermes-link.tar" \
    >"$UG_TMPDIR/hermes-link.out" 2>"$UG_TMPDIR/hermes-link.err" || rc=$?
  assert_eq 1 "$rc" 'agent-unpack refuses a symlink config.yaml for .hermes'
  assert_contains 'config.yaml is not a regular file, so nothing changed' \
    "$(cat "$UG_TMPDIR/hermes-link.err")" 'the refusal names the symlinked hermes config'
  assert_eq "$live_before" "$(cat "$US_AGENT/.hermes/config.yaml")" \
    'a symlink refusal leaves the live hermes config unchanged'

  mkdir -p "$UG_TMPDIR/hermes-cwd" "$UG_TMPDIR/hermes-blocked" ||
    fail 'cannot make the hermes cwd fixture dirs'
  printf 'model:\n  default: from-blocked-cwd\nwebapp:\n  port: 9999\n' >"$UG_TMPDIR/hermes-cwd/config.yaml"
  tar -C "$UG_TMPDIR/hermes-cwd" -cf "$UG_TMPDIR/hermes-cwd.tar" ./config.yaml
  rc=0
  (
    cd "$UG_TMPDIR/hermes-blocked" || exit 1
    chmod 000 "$UG_TMPDIR/hermes-blocked" || exit 1
    "$US_ROOT/code/bin/agent-unpack" .hermes "$key" <"$UG_TMPDIR/hermes-cwd.tar" \
      >"$UG_TMPDIR/hermes-cwd.out" 2>"$UG_TMPDIR/hermes-cwd.err"
    blocked_rc=$?
    chmod 700 "$UG_TMPDIR/hermes-blocked"
    exit "$blocked_rc"
  ) || rc=$?
  assert_eq 0 "$rc" "agent-unpack .hermes runs from an unreadable cwd ($(cat "$UG_TMPDIR/hermes-cwd.err" 2>/dev/null))"
  out=$(us_yaml_json "$US_AGENT/.hermes/config.yaml") || fail 'the config from the unreadable cwd is not valid yaml'
  assert_eq from-blocked-cwd "$(jq -r '.model.default' <<<"$out")" \
    'the config from the unreadable cwd takes the incoming template'
  assert_eq 9999 "$(jq -r '.webapp.port' <<<"$out")" \
    'the config from the unreadable cwd takes the incoming port'
  assert_eq local-owner "$(jq -r '.dashboard.basic_auth.username' <<<"$out")" \
    'the config from the unreadable cwd keeps the local dashboard auth'
  key_before=$(cat "$US_AGENT/.hermes/.ug-key" 2>/dev/null)
  [[ -n $key_before ]] || fail 'the blocked-cwd unpack writes a content key'
  [[ $key_before != "$key" ]] || fail 'the blocked-cwd unpack stamps the given key'

  live_before=$(cat "$US_AGENT/.hermes/config.yaml")
  rc=0
  RUBYOPT="-r$UG_TMPDIR/no-such-ruby-file" "$US_ROOT/code/bin/agent-unpack" .hermes \
    <"$UG_TMPDIR/hermes-cwd.tar" >"$UG_TMPDIR/hermes-helper.out" 2>"$UG_TMPDIR/hermes-helper.err" || rc=$?
  assert_eq 1 "$rc" 'agent-unpack .hermes fails on an unknown yaml helper exit'
  assert_contains 'the yaml helper failed with exit 1, so nothing changed' \
    "$(cat "$UG_TMPDIR/hermes-helper.err")" 'the refusal reports the unknown helper exit code'
  assert_eq no "$([[ $(cat "$UG_TMPDIR/hermes-helper.err") == *'cannot merge'* ]] && echo yes || echo no)" \
    'an unknown helper exit does not claim the merge failed'
  assert_eq "$live_before" "$(cat "$US_AGENT/.hermes/config.yaml")" \
    'an unknown helper exit leaves the live hermes config unchanged'
  assert_eq "$key_before" "$(cat "$US_AGENT/.hermes/.ug-key")" \
    'an unknown helper exit leaves the live hermes key unchanged'

  mkdir -p "$UG_TMPDIR/hermes-empty" || fail 'cannot make the empty hermes archive dir'
  : >"$UG_TMPDIR/hermes-empty/config.yaml"
  tar -C "$UG_TMPDIR/hermes-empty" -cf "$UG_TMPDIR/hermes-empty.tar" ./config.yaml
  rc=0
  "$US_ROOT/code/bin/agent-unpack" .hermes <"$UG_TMPDIR/hermes-empty.tar" \
    >"$UG_TMPDIR/hermes-empty.out" 2>"$UG_TMPDIR/hermes-empty.err" || rc=$?
  assert_eq 1 "$rc" 'agent-unpack refuses an empty incoming hermes config'
  assert_contains 'incoming config.yaml is not valid yaml or not a mapping' \
    "$(cat "$UG_TMPDIR/hermes-empty.err")" 'the refusal names the empty hermes config'
  assert_eq "$live_before" "$(cat "$US_AGENT/.hermes/config.yaml")" \
    'an empty hermes config leaves the live config unchanged'
  assert_eq "$key_before" "$(cat "$US_AGENT/.hermes/.ug-key")" \
    'an empty hermes config leaves the live key unchanged'

  mkdir -p "$UG_TMPDIR/hermes-fresh-home" "$UG_TMPDIR/hermes-fresh-src" ||
    fail 'cannot make the fresh hermes dirs'
  printf 'model:\n  default: from-fresh\n' >"$UG_TMPDIR/hermes-fresh-src/config.yaml"
  tar -C "$UG_TMPDIR/hermes-fresh-src" -cf "$UG_TMPDIR/hermes-fresh.tar" ./config.yaml
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$UG_TMPDIR/hermes-fresh-unpack" \
    AGENT_HOME="$UG_TMPDIR/hermes-fresh-home"
  chmod +x "$UG_TMPDIR/hermes-fresh-unpack" || fail 'cannot make the fresh unpack helper executable'
  rc=0
  "$UG_TMPDIR/hermes-fresh-unpack" .hermes <"$UG_TMPDIR/hermes-fresh.tar" \
    >"$UG_TMPDIR/hermes-fresh.out" 2>"$UG_TMPDIR/hermes-fresh.err" || rc=$?
  assert_eq 0 "$rc" "agent-unpack .hermes writes a fresh config ($(cat "$UG_TMPDIR/hermes-fresh.err"))"
  assert_eq 700 "$(stat -f '%Lp' "$UG_TMPDIR/hermes-fresh-home/.hermes")" 'a fresh .hermes folder is private'
  assert_eq 600 "$(stat -f '%Lp' "$UG_TMPDIR/hermes-fresh-home/.hermes/config.yaml")" \
    'a fresh hermes config is private'

  mv "$UG_TMPDIR/hermes-fresh-home/.hermes/config.yaml" "$UG_TMPDIR/hermes-fresh-target.yaml" ||
    fail 'cannot move the fresh hermes config aside'
  before=$(cat "$UG_TMPDIR/hermes-fresh-target.yaml")
  ln -s "$UG_TMPDIR/hermes-fresh-target.yaml" "$UG_TMPDIR/hermes-fresh-home/.hermes/config.yaml" ||
    fail 'cannot plant the local hermes config symlink'
  rc=0
  "$UG_TMPDIR/hermes-fresh-unpack" .hermes <"$UG_TMPDIR/hermes-fresh.tar" \
    >"$UG_TMPDIR/hermes-fresh-link.out" 2>"$UG_TMPDIR/hermes-fresh-link.err" || rc=$?
  assert_eq 1 "$rc" 'agent-unpack refuses a symlinked local hermes config'
  assert_contains 'config.yaml is a folder or a symlink, so nothing changed' \
    "$(cat "$UG_TMPDIR/hermes-fresh-link.err")" 'the refusal names the local hermes config symlink'
  assert_eq "$before" "$(cat "$UG_TMPDIR/hermes-fresh-target.yaml")" \
    'a symlinked local hermes config leaves its target unchanged'

  us_git -C "$cfg" rm -q harnesses/hermes/config.yaml && us_git -C "$cfg" commit -q -m drop-hermes ||
    fail 'cannot drop the hermes config'
  mv "$US_AGENT/.hermes" "$UG_TMPDIR/hermes.away" || fail 'cannot hide the hermes target'
  us_run
  assert_eq 0 "$us_rc" "ug-sync without harnesses/hermes/config.yaml exits 0 ($us_err)"
  [[ ! -e $US_AGENT/.hermes ]] || fail 'a source without harnesses/hermes/config.yaml created .hermes'
  [[ $us_err != *'.hermes'* ]] || fail "a source without harnesses/hermes/config.yaml logged a .hermes target: $us_err"

  printf '~/repos/agent-config .hermes/extra\n' >"$US_SOURCES"
  us_run
  assert_eq 1 "$us_rc" 'ug-sync refuses a target inside .hermes'
  assert_contains "in $US_SOURCES: target .hermes/extra is inside .hermes, where underground places only config.yaml" \
    "$us_err" 'the log explains that .hermes only takes config.yaml'
}
