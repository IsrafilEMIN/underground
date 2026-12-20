# shellcheck shell=bash

cc23_yaml_json() {
  /usr/bin/ruby -rjson -ryaml -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' "$1"
}

cc23_driver_run() {
  local placed=$1 out=$2 meta=$3 rc=0
  env -i HOME="$cc23_env_home" PATH=/usr/bin:/bin \
    /usr/bin/ruby "$cc23_driver" "$UG_REPO_ROOT" "$cc23_root" "$cc23_discovered" \
    "$placed" "$cc23_ug" "$out" "$meta" >/dev/null 2>"$cc23_driver_err" || rc=$?
  return "$rc"
}

cc23_cli() {
  cc23_cli_rc=0
  env -i HOME="$cc23_env_home" PATH=/usr/bin:/bin \
    /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-compiler.rb" "$@" \
    >"$cc23_cli_out" 2>"$cc23_cli_err" || cc23_cli_rc=$?
  cc23_cli_errtext=$(cat "$cc23_cli_err")
}

cc23_fixture() {
  ug_mktemp_dir
  cc23_root=$UG_TMPDIR/agent-config
  cc23_placed=$UG_TMPDIR/placed
  cc23_compiled=$UG_TMPDIR/compiled
  cc23_compiled_placed=$UG_TMPDIR/compiled-placed
  cc23_meta=$UG_TMPDIR/meta.json
  cc23_meta_placed=$UG_TMPDIR/meta-placed.json
  cc23_env_home=$UG_TMPDIR/env-home
  cc23_cli_out=$UG_TMPDIR/cli-out.json
  cc23_cli_err=$UG_TMPDIR/cli-err
  cc23_driver_err=$UG_TMPDIR/driver-err
  cc23_driver=$UG_TMPDIR/driver.rb
  cc23_ug=$UG_TMPDIR/ug
  cc23_discovered=$UG_TMPDIR/engine-models.json
  mkdir -p "$cc23_root/harnesses/omp/themes" "$cc23_root/harnesses/opencode/agents" \
    "$cc23_root/harnesses/claude/agents" "$cc23_root/harnesses/claude/commands" \
    "$cc23_root/agents" "$cc23_root/commands" "$cc23_root/skills/digest/agents" \
    "$cc23_root/home/.local/bin" "$cc23_root/home/personal-agent/personal-finance" \
    "$cc23_root/extensions" "$cc23_placed" "$cc23_env_home" ||
    fail 'cannot make the compiler fixture'

  cat >"$cc23_root/models.yml" <<'YAML'
schema: 2
providers:
  strata:
    baseUrl: http://100.112.254.92:8081/v1
    apiKey: STRATA_API_KEY
    api: openai-completions
    compat:
      thinkingFormat: qwen-chat-template
      qwenTemplateReasoningEffort: true
catalog:
  strata/current:
    efforts: [low, medium, xhigh]
    maxTokens: 16384
  claude-agent/opus:
    efforts: [medium]
  openai/gpt-6.3-astra:
    efforts: [medium]
    manual: true
  opencode-go/deepseek-v4.1-flash:
    efforts: [high, max]
    manual: true
defaults:
  main:
    model: claude-agent/opus
    effort: medium
    fallback: []
  worker:
    model: opencode-go/deepseek-v4.1-flash
    effort: max
    fallback: []
  general:
    model: opencode-go/deepseek-v4.1-flash
    effort: max
    fallback: []
  dream:
    model: claude-agent/opus
    effort: medium
    fallback: []
  local:
    model: strata/current
    effort: xhigh
    fallback: []
exceptions:
  omp:
    main:
      model: strata/current
      effort: xhigh
      fallback: []
      reason: omp main uses the local Strata engine
    slow:
      model: strata/current
      effort: xhigh
      fallback: []
      reason: omp slow uses the local Strata engine
    task:
      model: strata/current
      effort: xhigh
      fallback: []
      reason: omp task uses the local Strata engine
YAML
  cat >"$cc23_discovered" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"http://100.112.254.92:8081/v1","model":"qwen4-35b-a3b-ud-q8_k_xl","context":1048576,"maxOutput":1048568,"input":["text"]}}}
JSON
  cat >"$cc23_root/profiles.yml" <<'YAML'
default: main
agents:
  main:
    mode: primary
    system: You are the main session.
    permissions:
    - action: subagent
      resource: "*"
      effect: deny
    - action: subagent
      resource: orchestrator
      effect: allow
  worker:
    description: implements scoped coding tasks
    mode: subagent
    permissions:
    - action: edit
      resource: "*"
      effect: deny
    system: Own the scoped task.
  general: {}
YAML
  cat >"$cc23_root/shared.yml" <<'YAML'
instructions:
  - "~/.agents/AGENTS.md"
  - "~/.agents/RULES.md"
  - "~/.agents/WATCHDOG.md"
skills:
  - "~/.agents/arkan/skills"
mcp:
  servers:
    hark:
      type: remote
      url: https://sidetone.page/mcp
    abkit:
      type: local
      command:
        - "@UG_ROOT@/code/bin/ABHost"
        - --mcp
        - --data-dir
        - /Users/ugagent/.local/share/abkit/mcp
YAML
  cat >"$cc23_root/harnesses/omp/config.yml" <<'YAML'
memory:
  backend: mnemopi
mnemopi:
  scoping: global
skills:
  enabled: true
  includeSkills: []
theme:
  dark: omp-overlay-secret-value
YAML
  printf 'app.stt.pushToTalk: []\n' >"$cc23_root/harnesses/omp/keybindings.yml"
  printf 'theme: omp\n' >"$cc23_root/harnesses/omp/themes/omp.yml"
  printf 'secret\n' >"$cc23_root/harnesses/omp/.secret"
  cat >"$cc23_root/harnesses/opencode/opencode.jsonc" <<'JSON'
{
  "$schema": "https://opencode.ai/config.json",
  "theme": "dark-poimandres",
  "plugins": ["opencode-mobile-notifications"],
  "experimental": {"subagent_depth": 2}
}
JSON
  printf '{"cli":true}\n' >"$cc23_root/harnesses/opencode/cli.json"
  printf '{"hostname":"@TAILSCALE_IP@"}\n' >"$cc23_root/harnesses/opencode/service.json"
  printf '# opencode harness\n' >"$cc23_root/harnesses/opencode/README.md"
  printf '# reviewer\n' >"$cc23_root/harnesses/opencode/agents/reviewer.md"
  printf '{"permissions":{"allow":["Bash(ls:*)"]},"custom":{"note":"claude-overlay-secret-value"}}\n' \
    >"$cc23_root/harnesses/claude/settings.json"
  printf '# claude reviewer\n' >"$cc23_root/harnesses/claude/agents/reviewer.md"
  printf '/review: review the change\n' >"$cc23_root/harnesses/claude/commands/review.md"
  printf '# root reviewer\n' >"$cc23_root/agents/root-reviewer.md"
  printf '/root-review\n' >"$cc23_root/commands/root-review.md"
  printf '# shared rules\n- run tests\n' >"$cc23_root/AGENTS.md"
  printf 'Reply in lowercase.\n' >"$cc23_root/RULES.md"
  printf '# Watchdog\nwatch comments\n' >"$cc23_root/WATCHDOG.md"
  printf -- '---\nname: digest\ndescription: summarize\n---\n# Digest\n' >"$cc23_root/skills/digest/SKILL.md"
  printf 'name: digest\n' >"$cc23_root/skills/digest/agents/openai.yaml"
  printf '#!/bin/sh\nexit 0\n' >"$cc23_root/home/.local/bin/agent-answer"
  chmod 755 "$cc23_root/home/.local/bin/agent-answer"
  printf '# personal\n' >"$cc23_root/home/personal-agent/AGENTS.md"
  printf '# receipts\n' >"$cc23_root/home/personal-agent/personal-finance/AGENTS.md"
  printf 'export default function gate() {}\n' >"$cc23_root/extensions/no-comments.ts"
  cat >"$cc23_driver" <<'RUBY'
require 'fileutils'
require 'json'
require File.join(ARGV[0], 'host', 'lib', 'config-compiler.rb')
_, root, engine, placed, ug_root, out_dir, meta_path = ARGV
compiler = ConfigCompiler.new(root, engine, ug_root, placed.empty? ? nil : placed)
result = compiler.compile
FileUtils.mkdir_p(out_dir)
result.each do |rel, bytes|
  path = File.join(out_dir, rel)
  FileUtils.mkdir_p(File.dirname(path))
  File.binwrite(path, bytes)
end
File.write(meta_path, JSON.generate('files' => result.keys.sort, 'notices' => result.notices, 'native' => result.native?))
RUBY
}

cc23_native_fixture() {
  cc23_fixture
  cc23_root=$UG_TMPDIR/native-agent-config
  cc23_placed=$UG_TMPDIR/native-placed
  cc23_compiled=$UG_TMPDIR/native-compiled
  cc23_compiled_placed=$UG_TMPDIR/native-compiled-placed
  cc23_meta=$UG_TMPDIR/native-meta.json
  cc23_meta_placed=$UG_TMPDIR/native-meta-placed.json
  mkdir -p "$cc23_root/harnesses/omp/themes" "$cc23_root/harnesses/opencode/agents" \
    "$cc23_root/harnesses/claude/agents" "$cc23_root/agents" "$cc23_root/commands" \
    "$cc23_root/skills/digest" "$cc23_root/home/.local/bin" "$cc23_root/extensions" \
    "$cc23_placed" || fail 'cannot make the native compiler fixture'
  cat >"$cc23_root/models.yml" <<'YAML'
native: true
engineFallback: native-fallback-model
YAML
  cat >"$cc23_discovered" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"http://100.112.254.92:8081/v1/","model":"qwen-native-model","context":1048576,"maxOutput":4096,"input":["image"]}}}
JSON
  printf 'default: stale\nagents: {stale: {mode: primary}}\n' >"$cc23_root/profiles.yml"
  printf 'instructions: ["~/.agents/SHARED-ONLY.md"]\nmcp: {servers: {stale: {type: remote, url: "https://stale.example/mcp"}}}\n' \
    >"$cc23_root/shared.yml"
  cat >"$cc23_root/harnesses/omp/config.yml" <<'YAML'
theme: {dark: native-omp-theme}
modelRoles:
  default: strata/@ENGINE_MODEL@:xhigh
  plan: "@slow"
skills:
  customDirectories: ["@UG_ROOT@/custom/skills"]
permissions: {"*": deny}
YAML
  cat >"$cc23_root/harnesses/omp/models.yml" <<'YAML'
providers:
  strata:
    baseUrl: http://100.112.254.92:8081/v1
    apiKey: STRATA_API_KEY
    api: openai-completions
    compat: {thinkingFormat: qwen-chat-template}
    models:
      - id: "@ENGINE_MODEL@"
        contextWindow: 262144
        maxTokens: 16384
        input: [text]
        reasoning: true
YAML
  cat >"$cc23_root/harnesses/opencode/opencode.jsonc" <<'JSON'
{
  "theme": "native-opencode-theme",
  "model": "strata/@ENGINE_MODEL@",
  "providers": {
    "strata": {
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {
        "baseURL": "http://100.112.254.92:8081/v1",
        "apiKey": "{file:/Library/Underground/engine-key}"
      },
      "models": {
        "@ENGINE_MODEL@": {"limit": {"context": 131072, "output": 8192}}
      }
    },
    "stencil": {
      "settings": {"baseURL": "https://cloud.stencil.so/v1"},
      "models": {"openai/gpt-6.3-astra": {"package": "@opencode/ai/providers/openai-compatible/responses"}}
    }
  },
  "agents": {
    "main": {
      "mode": "primary",
      "permissions": [
        {"action": "subagent", "resource": "*", "effect": "deny"},
        {"action": "subagent", "resource": "orchestrator", "effect": "allow"}
      ]
    }
  },
  "mcp": {
    "servers": {
      "abkit": {"type": "local", "command": ["@UG_ROOT@/code/bin/ABHost", "--mcp", "--data-dir", "/Users/ugagent/.local/share/abkit/mcp"]}
    }
  },
  "instructions": ["~/.agents/AGENTS.md", "~/.agents/RULES.md"],
  "skills": ["~/.agents/arkan/skills"]
}
JSON
  printf 'claude-agent/opus#medium\n' >"$cc23_root/harnesses/opencode/dream-model"
  printf 'theme: omp\n' >"$cc23_root/harnesses/omp/themes/omp.yml"
  printf 'secret\n' >"$cc23_root/harnesses/omp/.secret"
  printf '{"cli":true}\n' >"$cc23_root/harnesses/opencode/cli.json"
  printf '{"hostname":"@TAILSCALE_IP@"}\n' >"$cc23_root/harnesses/opencode/service.json"
  printf '# reviewer\n' >"$cc23_root/harnesses/opencode/agents/reviewer.md"
  printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' >"$cc23_root/harnesses/claude/settings.json"
  printf '# claude reviewer\n' >"$cc23_root/harnesses/claude/agents/reviewer.md"
  printf '# root reviewer\n' >"$cc23_root/agents/root-reviewer.md"
  printf '/root-review\n' >"$cc23_root/commands/root-review.md"
  printf '@~/.agents/AGENTS.md\n' >"$cc23_root/CLAUDE.md"
  printf 'Reply in lowercase.\n' >"$cc23_root/RULES.md"
  printf -- '---\nname: digest\n---\n# Digest\n' >"$cc23_root/skills/digest/SKILL.md"
  printf '#!/bin/sh\nexit 0\n' >"$cc23_root/home/.local/bin/agent-answer"
  chmod 755 "$cc23_root/home/.local/bin/agent-answer"
  printf 'export default function gate() {}\n' >"$cc23_root/extensions/no-comments.ts"
}

t_23_7() {
  local rel json notices digest_before digest_after rc=0
  cc23_fixture
  cc23_driver_run '' "$cc23_compiled" "$cc23_meta" ||
    fail "the compiler library compile failed: $(cat "$cc23_driver_err")"
  assert_eq false "$(jq -r '.native' "$cc23_meta")" \
    'the compiler result reports non-native mode for schema2 models.yml'
  for rel in .omp/agent/config.yml .omp/agent/models.yml .omp/agent/mcp.json \
    .omp/agent/RULES.md .omp/agent/WATCHDOG.md \
    .omp/agent/keybindings.yml .omp/agent/themes/omp.yml \
    .omp/agent/extensions/no-comments.ts .omp/agent/skills/digest/SKILL.md \
    .omp/agent/skills/digest/agents/openai.yaml \
    .agents/AGENTS.md .agents/RULES.md .agents/WATCHDOG.md \
    .local/bin/agent-answer personal-agent/AGENTS.md personal-agent/personal-finance/AGENTS.md; do
    assert_eq true "$(jq -r --arg p "$rel" '.files | index($p) != null' "$cc23_meta")" \
      "the compiler emits $rel"
  done
  assert_eq 0 "$(jq -r '[.files[] | select(startswith(".config/opencode/") or startswith(".claude/"))] | length' "$cc23_meta")" \
    'the compiler ignores retired opencode and claude inputs'
  assert_eq true "$(jq -r '.files | map(select(startswith("home/") or contains("home/home") or contains("skills/skills"))) | length == 0' "$cc23_meta")" \
    'the compiler emits no double-prefixed or home-wrapped asset paths'
  assert_eq true "$(jq -r '.files | map(select(. == ".omp/agent/.secret")) | length == 0' "$cc23_meta")" \
    'the compiler skips harness dotfiles'
  assert_eq 'Reply in lowercase.' "$(cat "$cc23_compiled/.omp/agent/RULES.md")" \
    'the compiler emits the shared root RULES.md natively for omp'
  assert_eq $'# Watchdog\nwatch comments' "$(cat "$cc23_compiled/.omp/agent/WATCHDOG.md")" \
    'the compiler emits the shared root WATCHDOG.md natively for omp'
  assert_eq 'Reply in lowercase.' "$(cat "$cc23_compiled/.agents/RULES.md")" \
    'the compiler keeps the shared .agents RULES.md copy'
  assert_eq $'# Watchdog\nwatch comments' "$(cat "$cc23_compiled/.agents/WATCHDOG.md")" \
    'the compiler keeps the shared .agents WATCHDOG.md copy'
  assert_eq false "$(jq -r '.files | index(".omp/agent/AGENTS.md") != null' "$cc23_meta")" \
    'the compiler does not duplicate AGENTS.md in the omp agent folder'
  [[ ! -e "$cc23_compiled/.omp/agent/AGENTS.md" ]] ||
    fail 'the compiler emitted duplicate .omp/agent/AGENTS.md'
  assert_eq true "$(jq -r '[.notices[] | type == "string"] | all' "$cc23_meta")" \
    'the compiler notices are strings'
  assert_contains 'model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=16384 (models.yml)' \
    "$(jq -r '.notices[]' "$cc23_meta")" \
    'the compiler reports explicit strata maxTokens from models.yml'
  assert_contains 'model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=1048576 (engine)' \
    "$(jq -r '.notices[]' "$cc23_meta")" \
    'the compiler reports strata contextWindow from engine discovery'
  assert_eq 1 "$(jq -r '[.notices[] | select(. == "model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=16384 (models.yml)")] | length' "$cc23_meta")" \
    'the compiler dedupes model limit notices across resolved slots'
  assert_eq 1 "$(jq -r '[.notices[] | select(. == "model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=1048576 (engine)")] | length' "$cc23_meta")" \
    'the compiler dedupes engine context limit notices across resolved slots'
  assert_eq false "$(jq -r '[.notices[] | select(contains("maxTokens=1048568"))] | length > 0' "$cc23_meta")" \
    'the compiler does not report the engine maxOutput when models.yml overrides maxTokens'
  assert_eq false "$(jq -r '.notices | index("unsupported shared.instructions for omp") != null' "$cc23_meta")" \
    'the compiler accepts supported shared instruction paths for omp'
  [[ $(cat "$cc23_meta") != *omp-overlay-secret-value* && $(cat "$cc23_meta") != *claude-overlay-secret-value* ]] ||
    fail 'compile metadata holds a compiled secret value'
  if grep -R -q -E '@UG_ROOT@|@TAILSCALE_IP@|@ENGINE_MODEL@' "$cc23_compiled"; then
    fail 'the compiler output leaks a placeholder token'
  fi
  assert_eq 755 "$(stat -f '%Lp' "$cc23_root/home/.local/bin/agent-answer")" \
    'the compiler leaves executable modes unchanged'

  json=$(cat "$cc23_compiled/.omp/agent/mcp.json")
  assert_eq "$cc23_ug/code/bin/ABHost" "$(jq -r '.mcpServers.abkit.command' <<<"$json")" \
    'the omp MCP file resolves the shared abkit command'
  assert_eq '--mcp --data-dir /Users/ugagent/.local/share/abkit/mcp' \
    "$(jq -r '.mcpServers.abkit.args | join(" ")' <<<"$json")" \
    'the omp MCP file keeps the abkit MCP args and data dir'
  json=$(cc23_yaml_json "$cc23_compiled/.omp/agent/config.yml")
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh "$(jq -r '.modelRoles.default' <<<"$json")" \
    'the omp config applies the omp.main exception model and effort'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh "$(jq -r '.modelRoles.slow' <<<"$json")" \
    'the omp config applies the omp.slow exception'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh "$(jq -r '.modelRoles.task' <<<"$json")" \
    'the omp config applies the omp.task exception'
  assert_eq false "$(jq -r '.modelRoles | has("local")' <<<"$json")" \
    'the omp config emits only native omp slots'
  assert_eq false "$(jq -r '. | has("instructions")' <<<"$json")" \
    'the omp config does not emit unsupported instructions'
  assert_eq '~/.agents/arkan/skills' "$(jq -r '.skills.customDirectories[0]' <<<"$json")" \
    'the omp config includes shared arkan skills'
  assert_eq true "$(jq -r '.skills.enabled' <<<"$json")" \
    'the omp config preserves overlay settings'
  json=$(cc23_yaml_json "$cc23_compiled/.omp/agent/models.yml")
  assert_eq STRATA_API_KEY "$(jq -r '.providers.strata.apiKey' <<<"$json")" \
    'the omp model catalog keeps the strata apiKey reference'
  assert_eq '1048576:16384:text' \
    "$(jq -r '.providers.strata.models[] | select(.id == "qwen4-35b-a3b-ud-q8_k_xl") | [.contextWindow, .maxTokens, .input[0]] | join(":")' <<<"$json")" \
    'the omp model catalog uses the engine context and input with explicit models.yml maxTokens'

  cc23_cli --root "$cc23_root" --discovered "$cc23_discovered" --ug-root "$cc23_ug"
  assert_eq 0 "$cc23_cli_rc" "the compiler CLI exits 0 under env -i ($cc23_cli_errtext)"
  assert_eq true "$(jq -r '.files[".omp/agent/config.yml"] | test("^[0-9a-f]{64}$")' "$cc23_cli_out")" \
    'the shadow CLI prints file digests instead of contents'
  assert_eq true "$(jq -r '.files | has(".omp/agent/models.yml")' "$cc23_cli_out")" \
    'the shadow CLI lists the compiled omp paths'
  assert_eq false "$(jq -r '.files | has(".claude/settings.json") or has(".config/opencode/opencode.jsonc")' "$cc23_cli_out")" \
    'the shadow CLI omits retired client outputs'
  assert_contains 'config-compiler: model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=16384 (models.yml)' \
    "$cc23_cli_errtext" 'the shadow CLI prints the explicit strata maxTokens provenance notice'
  assert_contains 'config-compiler: model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=1048576 (engine)' \
    "$cc23_cli_errtext" 'the shadow CLI prints the engine strata context provenance notice'
  assert_eq 1 "$(grep -cF 'config-compiler: model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=16384 (models.yml)' "$cc23_cli_err" || true)" \
    'the shadow CLI dedupes the explicit strata maxTokens notice'
  assert_eq 1 "$(grep -cF 'config-compiler: model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=1048576 (engine)' "$cc23_cli_err" || true)" \
    'the shadow CLI dedupes the engine strata context notice'
  [[ $(cat "$cc23_cli_out") != *omp-overlay-secret-value* &&
    $(cat "$cc23_cli_out") != *claude-overlay-secret-value* &&
    $cc23_cli_errtext != *omp-overlay-secret-value* &&
    $cc23_cli_errtext != *claude-overlay-secret-value* ]] ||
    fail 'the shadow CLI prints a secret value'

  cp -R "$cc23_compiled/." "$cc23_placed/"
  printf 'local rules drift\n' >"$cc23_placed/.omp/agent/RULES.md" ||
    fail 'cannot change the placed omp RULES.md'
  printf 'local watchdog drift\n' >"$cc23_placed/.omp/agent/WATCHDOG.md" ||
    fail 'cannot change the placed omp WATCHDOG.md'
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    doc["modelRoles"]["default"] = "strata/wrong:low"
    File.write(path, YAML.dump(doc))
  ' "$cc23_placed/.omp/agent/config.yml" || fail 'cannot change the placed omp config'
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    model = doc["providers"]["strata"]["models"].find { |entry| entry["id"] == "qwen4-35b-a3b-ud-q8_k_xl" }
    model["contextWindow"] = 262144
    model["maxTokens"] = 32768
    File.write(path, YAML.dump(doc))
  ' "$cc23_placed/.omp/agent/models.yml" || fail 'cannot change the placed omp model limits'
  digest_before=$(tree_digest "$cc23_root"; tree_digest "$cc23_placed")
  cc23_driver_run "$cc23_placed" "$cc23_compiled_placed" "$cc23_meta_placed" ||
    fail "the compiler placed diff failed: $(cat "$cc23_driver_err")"
  digest_after=$(tree_digest "$cc23_root"; tree_digest "$cc23_placed")
  assert_eq "$digest_before" "$digest_after" 'the compiler leaves the source and placed trees unchanged'
  assert_eq 755 "$(stat -f '%Lp' "$cc23_root/home/.local/bin/agent-answer")" \
    'the placed diff leaves executable modes unchanged'
  notices=$(jq -r '.notices[]' "$cc23_meta_placed")
  assert_contains '.omp/agent/config.yml: modelRoles.default differs from placed (edit models.yml)' \
    "$notices" 'the placed diff names the omp model role and models.yml'
  assert_contains '.omp/agent/RULES.md: differs from placed (edit RULES.md)' \
    "$notices" 'the placed diff attributes native omp RULES.md to the shared root file'
  assert_contains '.omp/agent/WATCHDOG.md: differs from placed (edit WATCHDOG.md)' \
    "$notices" 'the placed diff attributes native omp WATCHDOG.md to the shared root file'
  assert_contains 'model limit .omp/agent/models.yml strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=32768 -> 16384 (models.yml)' \
    "$notices" 'the placed diff shows the omp maxTokens change with its models.yml source'
  assert_contains 'model limit .omp/agent/models.yml strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=262144 -> 1048576 (engine)' \
    "$notices" 'the placed diff shows the omp contextWindow change with its engine source'
  assert_eq 0 "$(jq -r '[.notices[] | select(contains(".config/opencode/") or contains(".claude/"))] | length' "$cc23_meta_placed")" \
    'the placed diff ignores retired client outputs'
  [[ $(cat "$cc23_meta_placed") != *omp-overlay-secret-value* &&
    $(cat "$cc23_meta_placed") != *claude-overlay-secret-value* ]] ||
    fail 'the placed diff leaks a value'

  cc23_cli --root "$cc23_root" --discovered "$cc23_discovered" \
    --placed "$cc23_placed" --ug-root "$cc23_ug"
  assert_eq 0 "$cc23_cli_rc" "the placed shadow CLI exits 0 under env -i ($cc23_cli_errtext)"
  assert_eq true "$(jq -r '.notices | length > 0' "$cc23_cli_out")" \
    'the placed shadow CLI reports notices'
  [[ $(cat "$cc23_cli_out") != *omp-overlay-secret-value* &&
    $(cat "$cc23_cli_out") != *claude-overlay-secret-value* &&
    $cc23_cli_errtext != *omp-overlay-secret-value* &&
    $cc23_cli_errtext != *claude-overlay-secret-value* ]] ||
    fail 'the placed shadow CLI prints a secret value'
  assert_contains 'config-compiler:' "$cc23_cli_errtext" 'the CLI prints notices with its prefix'
  assert_contains 'config-compiler: model limit .omp/agent/models.yml strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=32768 -> 16384 (models.yml)' \
    "$cc23_cli_errtext" 'the placed CLI prints the old -> new omp maxTokens diff with its source'

  printf '@~/.agents/AGENTS.md\n' >"$cc23_root/CLAUDE.md" ||
    fail 'cannot write the root CLAUDE.md'
  cc23_driver_run "$cc23_placed" "$UG_TMPDIR/compiled-root" "$UG_TMPDIR/meta-root.json" ||
    fail "the root CLAUDE.md compile failed: $(cat "$cc23_driver_err")"
  assert_eq 0 "$(jq -r '[.files[] | select(startswith(".claude/"))] | length' "$UG_TMPDIR/meta-root.json")" \
    'a root CLAUDE.md is ignored as a retired input'
  assert_eq 0 "$(jq -r '[.notices[] | select(contains(".claude/"))] | length' "$UG_TMPDIR/meta-root.json")" \
    'the placed diff ignores a root CLAUDE.md'

  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    doc["instructions"] << "~/.agents/UNRECOGNIZED.md"
    File.write(path, YAML.dump(doc))
  ' "$cc23_root/shared.yml" || fail 'cannot add an unrecognized shared instruction'
  cc23_driver_run '' "$UG_TMPDIR/compiled-unrecognized" "$UG_TMPDIR/meta-unrecognized.json" ||
    fail "the unrecognized instruction compile failed: $(cat "$cc23_driver_err")"
  assert_contains 'unsupported shared.instructions for omp' \
    "$(jq -r '.notices[]' "$UG_TMPDIR/meta-unrecognized.json")" \
    'the compiler preserves the omp unsupported notice for an unrecognized shared instruction path'

  printf 'overlay rules\n' >"$cc23_root/harnesses/omp/RULES.md" ||
    fail 'cannot write an omp overlay RULES.md'
  rc=0
  cc23_driver_run '' "$UG_TMPDIR/compiled-overlay-rules" "$UG_TMPDIR/meta-overlay-rules.json" || rc=$?
  assert_eq 1 "$rc" 'the compiler refuses an omp overlay RULES.md that conflicts with root RULES.md'
  assert_contains 'overlay ownership conflict' "$(cat "$cc23_driver_err")" \
    'the omp rule overlay conflict reports an ownership conflict'
  assert_contains 'RULES.md' "$(cat "$cc23_driver_err")" \
    'the omp rule overlay conflict names the conflicting path'

  cc23_native_fixture
  cc23_driver_run '' "$cc23_compiled" "$cc23_meta" ||
    fail "the native compiler library compile failed: $(cat "$cc23_driver_err")"
  assert_eq true "$(jq -r '.native' "$cc23_meta")" \
    'the compiler result reports native mode'
  for rel in .omp/agent/config.yml .omp/agent/models.yml \
    .omp/agent/themes/omp.yml .omp/agent/skills/digest/SKILL.md \
    .omp/agent/extensions/no-comments.ts .omp/agent/RULES.md .agents/RULES.md \
    .local/bin/agent-answer; do
    assert_eq true "$(jq -r --arg p "$rel" '.files | index($p) != null' "$cc23_meta")" \
      "the native compiler emits $rel"
  done
  assert_eq 0 "$(jq -r '[.files[] | select(startswith(".claude/") or startswith(".config/opencode/"))] | length' "$cc23_meta")" \
    'the native compiler ignores retired opencode and claude inputs'
  [[ ! -e "$cc23_compiled/.claude" ]] || fail 'the native compiler created a .claude folder'
  [[ ! -e "$cc23_compiled/.config/opencode" ]] || fail 'the native compiler created an opencode folder'
  assert_eq 0 "$(jq -r '[.files[] | select(. == ".omp/agent/.secret" or . == ".config/opencode/service.json" or . == ".omp/agent/mcp.json")] | length' "$cc23_meta")" \
    'the native compiler skips dotfiles, retired service and generated mcp'
  if grep -R -q -E '@UG_ROOT@|@ENGINE_MODEL@|@TAILSCALE_IP@' "$cc23_compiled"; then
    fail 'the native compiler output leaks a placeholder token'
  fi
  json=$(cc23_yaml_json "$cc23_compiled/.omp/agent/config.yml")
  assert_eq 'strata/qwen-native-model:xhigh' "$(jq -r '.modelRoles.default' <<<"$json")" \
    'native omp roles resolve @ENGINE_MODEL@ from trusted discovery'
  assert_eq '@slow' "$(jq -r '.modelRoles.plan' <<<"$json")" 'native omp preserves role aliases'
  assert_eq native-omp-theme "$(jq -r '.theme.dark' <<<"$json")" 'native omp preserves fields'
  assert_eq "$cc23_ug/custom/skills" "$(jq -r '.skills.customDirectories[0]' <<<"$json")" \
    'native omp resolves @UG_ROOT@ paths'
  json=$(cc23_yaml_json "$cc23_compiled/.omp/agent/models.yml")
  assert_eq qwen-native-model "$(jq -r '.providers.strata.models[0].id' <<<"$json")" \
    'native omp model id resolves @ENGINE_MODEL@'
  assert_eq '262144:16384:text' "$(jq -r '.providers.strata.models[0] | [.contextWindow, .maxTokens, .input[0]] | join(":")' <<<"$json")" \
    'native omp keeps explicit limits over engine discovery'
  assert_eq qwen-chat-template "$(jq -r '.providers.strata.compat.thinkingFormat' <<<"$json")" \
    'native omp preserves provider fields'

  cp -R "$cc23_compiled/." "$cc23_placed/" || fail 'cannot copy the native output to placed'
  /usr/bin/ruby -ryaml -e 'p=ARGV[0]; d=YAML.safe_load(File.read(p)); d["modelRoles"]["default"]="strata/wrong:xhigh"; File.write(p,YAML.dump(d))' \
    "$cc23_placed/.omp/agent/config.yml" || fail 'cannot change the placed native omp config'
  /usr/bin/ruby -ryaml -e 'p=ARGV[0]; d=YAML.safe_load(File.read(p)); d["providers"]["strata"]["models"][0]["contextWindow"]=1; File.write(p,YAML.dump(d))' \
    "$cc23_placed/.omp/agent/models.yml" || fail 'cannot change the placed native omp models'
  cc23_driver_run "$cc23_placed" "$cc23_compiled_placed" "$cc23_meta_placed" ||
    fail "the native placed diff failed: $(cat "$cc23_driver_err")"
  notices=$(jq -r '.notices[]' "$cc23_meta_placed")
  assert_contains '.omp/agent/config.yml: modelRoles.default differs from placed (edit harnesses/omp/config.yml)' \
    "$notices" 'native drift attributes omp roles to the native omp config'
  assert_contains '.omp/agent/models.yml: providers.strata.models differs from placed (edit harnesses/omp/models.yml)' \
    "$notices" 'native drift attributes omp models to the native omp models'
  assert_eq 0 "$(jq -r '[.notices[] | select(test("\\(edit (models|profiles|shared)\\.yml\\)") or contains(".config/opencode/") or contains(".claude/"))] | length' "$cc23_meta_placed")" \
    'native drift does not point at schema2 or retired inputs'

  mkdir -p "$UG_TMPDIR/native-orig" || fail 'cannot make the native backup dir'
  cp "$cc23_discovered" "$cc23_root/models.yml" \
    "$UG_TMPDIR/native-orig/" || fail 'cannot back up the native fixture inputs'

  cat >"$cc23_discovered" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"http://198.51.100.1:8081/v1","model":"untrusted-model"}}}
JSON
  cc23_driver_run '' "$UG_TMPDIR/native-fallback" "$UG_TMPDIR/native-fallback.json" ||
    fail "the native engineFallback compile failed: $(cat "$cc23_driver_err")"
  json=$(cc23_yaml_json "$UG_TMPDIR/native-fallback/.omp/agent/config.yml")
  assert_eq 'strata/native-fallback-model:xhigh' "$(jq -r '.modelRoles.default' <<<"$json")" \
    'native roles use engineFallback for untrusted discovery'
  json=$(cc23_yaml_json "$UG_TMPDIR/native-fallback/.omp/agent/models.yml")
  assert_eq 'native-fallback-model:262144:16384' \
    "$(jq -r '.providers.strata.models[0] | [.id, .contextWindow, .maxTokens] | join(":")' <<<"$json")" \
    'native model uses engineFallback and keeps explicit limits'
  cp "$UG_TMPDIR/native-orig/engine-models.json" "$cc23_discovered" || fail 'cannot restore native discovery'

  mkdir -p "$cc23_root/harnesses/omp/skills/digest" ||
    fail 'cannot make a conflicting native omp skills folder'
  printf 'x\n' >"$cc23_root/harnesses/omp/skills/digest/SKILL.md"
  rc=0
  cc23_driver_run '' "$UG_TMPDIR/native-conflict" "$UG_TMPDIR/native-conflict.json" || rc=$?
  assert_eq 1 "$rc" 'native compiler rejects duplicate output ownership'
  assert_contains 'duplicate output ownership' "$(cat "$cc23_driver_err")" \
    'duplicate ownership failure names duplicate ownership'
  mv "$cc23_root/harnesses/omp/skills" "$UG_TMPDIR/native-orig/conflicting-skills"

  cc23_fixture
  cc23_driver_run '' "$cc23_compiled" "$cc23_meta" ||
    fail "the schema2 compile for malformed placed limits failed: $(cat "$cc23_driver_err")"
  cp -R "$cc23_compiled/." "$cc23_placed/" || fail 'cannot copy compiled output for malformed placed limits'
  printf 'providers: []\n' >"$cc23_placed/.omp/agent/models.yml" ||
    fail 'cannot write malformed placed omp models'
  rc=0
  cc23_driver_run "$cc23_placed" "$cc23_compiled_placed" "$cc23_meta_placed" || rc=$?
  assert_eq 0 "$rc" "the placed diff tolerates malformed provider limits ($(cat "$cc23_driver_err"))"
  notices=$(jq -r '.notices[]' "$cc23_meta_placed")
  assert_contains '.omp/agent/models.yml: providers differs from placed (edit models.yml)' "$notices" \
    'malformed placed omp provider limits are reported without crashing'
}
