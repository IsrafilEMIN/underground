# shellcheck shell=bash

mo_fixture() {
  ug_mktemp_dir
  MO_ROOT=$UG_TMPDIR/root
  MO_DISCOVERED=
  mkdir -p "$MO_ROOT" || fail 'cannot make the renderer fixture'
  cat >"$MO_ROOT/models.yml" <<'YAML'
providers:
  strata:
    baseUrl: "http://100.112.254.92:8081/v1"
    api: openai-completions
    apiKey: STRATA_API_KEY
    transport: pi-native
    models:
      - id: qwen3.8-flash-next-iq3_s
        name: Qwen3.8 Flash Next (IQ3_S)
        context: 262144
        maxTokens: 16384
        reasoning: true
        thinking:
          mode: effort
          efforts: [low, medium, xhigh]
          defaultLevel: xhigh
          requiresEffort: false
        compat:
          thinkingFormat: qwen-chat-template
          qwenTemplateReasoningEffort: true
default: strata/qwen3.8-flash-next-iq3_s
YAML
}

mo_render() {
  local harness=$1 args=(--root "$MO_ROOT")
  [[ -z ${MO_DISCOVERED:-} ]] || args+=(--discovered "$MO_DISCOVERED")
  args+=(--harness "$harness")
  mo_rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-format.rb" "${args[@]}" 2>"$UG_TMPDIR/err" ||
    mo_rc=$?
  mo_err=$(cat "$UG_TMPDIR/err")
}

mo_yaml_json() {
  /usr/bin/ruby -ryaml -rjson -e 'puts JSON.generate(YAML.safe_load(File.read(ARGV[0])))' "$1"
}

t_13_1() {
  local out
  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/omp" || fail 'cannot make the omp harness dir'
  printf 'memory:\n  backend: root\n' >"$MO_ROOT/config.yml"
  printf 'memory:\n  backend: omp\n' >"$MO_ROOT/harnesses/omp/config.yml"
  mo_render omp
  assert_eq 0 "$mo_rc" "the omp renderer exits 0 ($mo_err)"
  assert_eq $'memory:\n  backend: omp' "$(cat "$MO_ROOT/config.yml")" \
    'the omp renderer prefers harnesses/omp/config.yml'
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq STRATA_API_KEY "$(jq -r '.providers.strata.apiKey' <<<"$out")" \
    'the omp models.yml keeps the bare engine key name'
  assert_eq null "$(jq -r '.default' <<<"$out")" 'the omp models.yml drops the canonical default'
  assert_eq null "$(jq -r '.providers.strata.models[0].context' <<<"$out")" \
    'the omp models.yml drops canonical context'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'the omp models.yml maps context to contextWindow'
  assert_eq null "$(jq -r '.providers.strata.transport' <<<"$out")" \
    'the omp models.yml drops transport'
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'the omp models.yml keeps maxTokens'
  assert_eq effort "$(jq -r '.providers.strata.models[0].thinking.mode' <<<"$out")" \
    'the omp models.yml keeps thinking'
  assert_eq qwen-chat-template "$(jq -r '.providers.strata.models[0].compat.thinkingFormat' <<<"$out")" \
    'the omp models.yml keeps compat'
}

t_13_2() {
  local out
  mo_fixture
  mo_render pi
  assert_eq 0 "$mo_rc" "the pi renderer exits 0 ($mo_err)"
  assert_eq no "$([[ -e $MO_ROOT/models.yml ]] && echo yes || echo no)" \
    'the pi renderer deletes models.yml'
  out=$MO_ROOT/models.json
  assert_eq '$STRATA_API_KEY' "$(jq -r '.providers.strata.apiKey' "$out")" \
    'the pi models.json interpolates the engine key'
  assert_eq true "$(jq -r '.providers.strata.authHeader' "$out")" \
    'the pi models.json sends the engine bearer'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' "$out")" \
    'the pi models.json maps context to contextWindow'
  assert_eq xhigh "$(jq -r '.providers.strata.models[0].thinkingLevelMap.xhigh' "$out")" \
    'the pi models.json maps thinking efforts'
  assert_eq null "$(jq -r '.providers.strata.models[0].thinking' "$out")" \
    'the pi models.json drops the omp thinking block'
}

t_13_3() {
  local out
  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","theme":"dark-poimandres","providers":{"stale":{}},"model":"stale/model"}
JSON
  mo_render opencode
  assert_eq 0 "$mo_rc" "the opencode renderer exits 0 ($mo_err)"
  out=$MO_ROOT/opencode.jsonc
  assert_eq 'https://opencode.ai/config.json' "$(jq -r '.["$schema"]' "$out")" \
    'the opencode config keeps its schema'
  assert_eq dark-poimandres "$(jq -r '.theme' "$out")" \
    'the opencode config keeps non-model template keys'
  assert_eq 'http://100.112.254.92:8081/v1' "$(jq -r '.providers.strata.settings.baseURL' "$out")" \
    'the opencode provider keeps the engine base URL'
  assert_eq '{file:/Library/Underground/engine-key}' "$(jq -r '.providers.strata.settings.apiKey' "$out")" \
    'the opencode provider reads the engine key from its file'
  assert_eq '@opencode/ai/providers/openai-compatible' "$(jq -r '.providers.strata.package' "$out")" \
    'the opencode provider uses the OpenAI-compatible package'
  assert_eq strata "$(jq -r '.providers.strata.name' "$out")" \
    'the opencode provider is named for its key'
  assert_eq 'Qwen3.8 Flash Next (IQ3_S)' \
    "$(jq -r '.providers.strata.models["qwen3.8-flash-next-iq3_s"].name' "$out")" \
    'the opencode model keeps its name'
  assert_eq 262144 "$(jq -r '.providers.strata.models["qwen3.8-flash-next-iq3_s"].limit.context' "$out")" \
    'the opencode model maps context to limit.context'
  assert_eq strata/qwen3.8-flash-next-iq3_s "$(jq -r '.model' "$out")" \
    'the opencode config uses the canonical default'
}

mo_token_fixture() {
  mo_fixture
  cat >"$MO_ROOT/models.yml" <<'YAML'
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
          mode: effort
          efforts: [low, medium, xhigh]
          defaultLevel: xhigh
          requiresEffort: false
        compat:
          thinkingFormat: qwen-chat-template
          qwenTemplateReasoningEffort: true
default: strata/@ENGINE_MODEL@:xhigh
YAML
}

mo_roles() {
  cat >"$MO_ROOT/config.yml" <<'YAML'
modelRoles:
  default: strata/@ENGINE_MODEL@:xhigh
  slow: strata/@ENGINE_MODEL@
  plan: "@slow"
  dream: claude-agent/opus#medium
YAML
}

mo_overlay() {
  cat >"$MO_ROOT/pi-settings.json" <<'JSON'
{"defaultProvider":"strata","defaultModel":"@ENGINE_MODEL@","defaultThinkingLevel":"xhigh","enableSkillCommands":true}
JSON
}

mo_opencode_token() {
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","theme":"dark-poimandres","model":"strata/@ENGINE_MODEL@","small_model":"strata/@ENGINE_MODEL@#xhigh","providers":{"strata":{"name":"Strata","package":"@opencode/ai/providers/openai-compatible","settings":{"baseURL":"http://100.112.254.92:8081/v1","apiKey":"{file:/Library/Underground/engine-key}"},"models":{"@ENGINE_MODEL@":{"name":"Strata","limit":{"context":262144}}}}},"agents":{"main":{"model":"strata/@ENGINE_MODEL@:low"}}}
JSON
}

mo_discovery() {
  local max_output=${1:-1048568}
  MO_DISCOVERED=$UG_TMPDIR/discovered.json
  cat >"$MO_DISCOVERED" <<JSON
{"version":1,"providers":{"strata":{"baseUrl":"http://100.112.254.92:8081/v1","model":"qwen4-35b-a3b-ud-q8_k_xl","context":1048576,"maxOutput":$max_output,"input":["text"]}}}
JSON
}

mo_legacy_fixture() {
  mo_fixture
  cat >"$MO_ROOT/config.yml" <<'YAML'
modelRoles:
  default: strata/qwen3.8-flash-next-iq3_s
  slow: strata/qwen3.8-flash-next-iq3_s
YAML
  cat >"$MO_ROOT/pi-settings.json" <<'JSON'
{"defaultProvider":"strata","defaultModel":"qwen3.8-flash-next-iq3_s"}
JSON
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","model":"strata/qwen3.8-flash-next-iq3_s","providers":{"strata":{"models":{"qwen3.8-flash-next-iq3_s":{"name":"Qwen3.8 Flash Next (IQ3_S)"}}}}}
JSON
  printf '# agent rules\n' >"$MO_ROOT/AGENTS.md"
}

t_13_4() {
  local out
  mo_token_fixture
  mo_roles
  mo_discovery
  mo_render omp
  assert_eq 0 "$mo_rc" "the token omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
    'the omp model id comes from discovery'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].name' <<<"$out")" \
    'the omp model name falls back to the resolved id'
  assert_eq text "$(jq -r '.providers.strata.models[0].input[0]' <<<"$out")" \
    'the omp model input comes from discovery'
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'the omp model keeps the template maxTokens under the server cap'
  assert_eq effort "$(jq -r '.providers.strata.models[0].thinking.mode' <<<"$out")" \
    'the omp model keeps thinking hints'
  assert_eq qwen-chat-template "$(jq -r '.providers.strata.models[0].compat.thinkingFormat' <<<"$out")" \
    'the omp model keeps compat hints'
  assert_eq null "$(jq -r '.providers.strata.models[0].fallback' <<<"$out")" \
    'the omp model drops the fallback hint'
  assert_eq null "$(jq -r '.providers.strata.models[0].context' <<<"$out")" \
    'the omp model drops canonical context'
  assert_eq 1048576 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'the omp model context comes from discovery'
  out=$(mo_yaml_json "$MO_ROOT/config.yml")
  assert_eq 'strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh' "$(jq -r '.modelRoles.default' <<<"$out")" \
    'the omp default role resolves and keeps its level'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.modelRoles.slow' <<<"$out")" \
    'the omp slow role resolves'
  assert_eq '@slow' "$(jq -r '.modelRoles.plan' <<<"$out")" \
    'the omp role aliases are untouched'
  assert_eq claude-agent/opus#medium "$(jq -r '.modelRoles.dream' <<<"$out")" \
    'the omp config keeps the dream model role'

  mo_token_fixture
  mo_roles
  mo_overlay
  mo_discovery
  mo_render pi
  assert_eq 0 "$mo_rc" "the token pi renderer exits 0 ($mo_err)"
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' "$MO_ROOT/models.json")" \
    'the pi model id comes from discovery'
  assert_eq 1048576 "$(jq -r '.providers.strata.models[0].contextWindow' "$MO_ROOT/models.json")" \
    'the pi model context comes from discovery'
  assert_eq text "$(jq -r '.providers.strata.models[0].input[0]' "$MO_ROOT/models.json")" \
    'the pi model input comes from discovery'
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' "$MO_ROOT/models.json")" \
    'the pi model keeps the template maxTokens under the server cap'
  assert_eq xhigh "$(jq -r '.providers.strata.models[0].thinkingLevelMap.xhigh' "$MO_ROOT/models.json")" \
    'the pi model keeps the thinking map'
  assert_eq qwen-chat-template "$(jq -r '.providers.strata.models[0].compat.thinkingFormat' "$MO_ROOT/models.json")" \
    'the pi model keeps compat hints'
  assert_eq strata "$(jq -r '.defaultProvider' "$MO_ROOT/settings.json")" \
    'the pi default provider stays strata'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.defaultModel' "$MO_ROOT/settings.json")" \
    'the pi overlay default model resolves'
  assert_eq xhigh "$(jq -r '.defaultThinkingLevel' "$MO_ROOT/settings.json")" \
    'the pi default thinking level stays'

  mo_fixture
  cat >"$MO_ROOT/config.yml" <<'YAML'
modelRoles:
  default: strata/qwen3.8-flash-next-iq3_s#ultra
YAML
  mo_render pi
  assert_eq 0 "$mo_rc" "the pi hash effort renderer exits 0 ($mo_err)"
  assert_eq 'qwen3.8-flash-next-iq3_s#ultra' "$(jq -r '.defaultModel' "$MO_ROOT/settings.json")" \
    'the pi default model keeps a hash suffix instead of parsing it'
  assert_eq null "$(jq -r '.defaultThinkingLevel' "$MO_ROOT/settings.json")" \
    'the pi default thinking level does not take the Hermes hash effort'

  mo_token_fixture
  mo_opencode_token
  mo_discovery
  mo_render opencode
  assert_eq 0 "$mo_rc" "the token opencode renderer exits 0 ($mo_err)"
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models | keys[0]' "$MO_ROOT/opencode.jsonc")" \
    'the opencode provider model key resolves'
  assert_eq 1048576 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.context' "$MO_ROOT/opencode.jsonc")" \
    'the opencode model context comes from discovery'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh "$(jq -r '.model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode default resolves and keeps its level'
  assert_eq 'strata/qwen4-35b-a3b-ud-q8_k_xl#xhigh' "$(jq -r '.small_model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode small model resolves and keeps its variant'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:low "$(jq -r '.agents.main.model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode agent model resolves and keeps its level'
  assert_eq no "$(grep -q '@ENGINE_MODEL@' "$MO_ROOT/opencode.jsonc" && echo yes || echo no)" \
    'the opencode config has no unresolved token'
}

t_13_5() {
  local out
  mo_token_fixture
  mo_overlay
  mo_render pi
  assert_eq 0 "$mo_rc" "the fallback pi renderer exits 0 ($mo_err)"
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' "$MO_ROOT/models.json")" \
    'the fallback fills the token'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].name' "$MO_ROOT/models.json")" \
    'the fallback fills the derived name'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' "$MO_ROOT/models.json")" \
    'the fallback keeps the template context'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.defaultModel' "$MO_ROOT/settings.json")" \
    'the fallback fills the pi default'

  mo_token_fixture
  mo_overlay
  MO_DISCOVERED=$UG_TMPDIR/broken.json
  printf 'not json\n' >"$MO_DISCOVERED"
  mo_render pi
  assert_eq 0 "$mo_rc" "an invalid discovery file still renders ($mo_err)"
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' "$MO_ROOT/models.json")" \
    'an invalid discovery file uses the fallback'

  mo_token_fixture
  sed -i '' '/fallback:/d' "$MO_ROOT/models.yml"
  mo_roles
  mo_render omp
  assert_eq 0 "$mo_rc" "a token without discovery or fallback still renders ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq '@ENGINE_MODEL@' "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
    'an unresolved token is left in the model id'
  out=$(mo_yaml_json "$MO_ROOT/config.yml")
  assert_eq 'strata/@ENGINE_MODEL@:xhigh' "$(jq -r '.modelRoles.default' <<<"$out")" \
    'an unresolved token is left in the role'

  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  mo_discovery 8192
  mo_render pi
  assert_eq 8192 "$(jq -r '.providers.strata.models[0].maxTokens' "$MO_ROOT/models.json")" \
    'maxTokens without a template value is capped by the server output limit'
  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  mo_discovery 1048568
  mo_render pi
  assert_eq 32768 "$(jq -r '.providers.strata.models[0].maxTokens' "$MO_ROOT/models.json")" \
    'maxTokens without a template value falls back to the safe default'
}

t_13_6() {
  local harness plain seen f
  for harness in omp pi opencode claude; do
    mo_legacy_fixture
    mo_discovery
    plain=$UG_TMPDIR/plain
    seen=$UG_TMPDIR/seen
    rm -rf "$plain" "$seen"
    cp -R "$MO_ROOT" "$plain"
    cp -R "$MO_ROOT" "$seen"
    /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-format.rb" --root "$plain" --harness "$harness" 2>/dev/null ||
      fail "the legacy $harness renderer fails without discovery"
    /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-format.rb" --root "$seen" --discovered "$MO_DISCOVERED" --harness "$harness" 2>/dev/null ||
      fail "the legacy $harness renderer fails with discovery"
    case $harness in
      omp) f=(models.yml config.yml) ;;
      pi) f=(models.json settings.json) ;;
      opencode) f=(opencode.jsonc) ;;
      claude) f=(CLAUDE.md) ;;
    esac
    local name
    for name in "${f[@]}"; do
      cmp -s "$plain/$name" "$seen/$name" ||
        fail "discovery changes the legacy $harness/$name"
    done
  done
  mo_legacy_fixture
  mo_discovery
  mo_render omp
  assert_eq qwen3.8-flash-next-iq3_s \
    "$(jq -r '.providers.strata.models[0].id' <<<"$(mo_yaml_json "$MO_ROOT/models.yml")")" \
    'a stale literal id is not rewritten'
  assert_eq strata/qwen3.8-flash-next-iq3_s \
    "$(jq -r '.modelRoles.default' <<<"$(mo_yaml_json "$MO_ROOT/config.yml")")" \
    'a stale literal role is not rewritten'
}

mo_hermes_template() {
  mkdir -p "$MO_ROOT/harnesses/hermes" || fail 'cannot make the hermes harness dir'
  cat >"$MO_ROOT/harnesses/hermes/config.yaml" <<'YAML'
model:
  default: claude-opus-5-5
  provider: anthropic
agent:
  reasoning_effort: high
  max_turns: 150
webapp:
  enabled: true
  port: 9120
  host: 127.0.0.1
hooks_auto_accept: true
YAML
}

mo_hermes_export_template() {
  mkdir -p "$MO_ROOT/harnesses/hermes" || fail 'cannot make the hermes harness dir'
  cat >"$MO_ROOT/harnesses/hermes/config.yaml" <<'YAML'
_config_version: 59
agent:
  max_turns: 150
telemetry:
  shared_metrics:
    enabled: false
    send: false
    offer_version: 2
YAML
}

mo_hermes_default() {
  printf 'providers: {}\ndefault: %s\n' "$1" >"$MO_ROOT/models.yml"
}

mo_hermes_effort() {
  local name=$1 expected=$2 out
  mo_fixture
  mo_hermes_export_template
  mo_hermes_default "claude-agent/opus#$name"
  mo_render hermes
  assert_eq 0 "$mo_rc" "the hermes $name effort renders ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/config.yaml") || fail "the $name hermes config is not valid yaml"
  assert_eq "$expected" "$(jq -r '.agent.reasoning_effort' <<<"$out")" \
    "the hermes $name effort maps to $expected"
}

t_13_7() {
  local template out
  mo_fixture
  mo_hermes_template
  mo_hermes_default 'claude-agent/opus#medium'
  mo_render hermes
  assert_eq 0 "$mo_rc" "the hermes renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/config.yaml") || fail 'the rendered hermes config is not valid yaml'
  assert_eq claude-agent "$(jq -r '.model.provider' <<<"$out")" \
    'the hermes model provider comes from the models.yml default'
  assert_eq opus "$(jq -r '.model.default' <<<"$out")" \
    'the hermes default model comes from the models.yml default'
  assert_eq medium "$(jq -r '.agent.reasoning_effort' <<<"$out")" \
    'the hermes reasoning effort comes from the models.yml default'
  assert_eq 150 "$(jq -r '.agent.max_turns' <<<"$out")" \
    'the hermes renderer keeps agent.max_turns from an old template'
  assert_eq 9120 "$(jq -r '.webapp.port' <<<"$out")" \
    'the hermes renderer keeps other old template settings'
  assert_eq null "$(jq -r '.dashboard.basic_auth' <<<"$out")" \
    'the rendered hermes config has no dashboard credentials'
  assert_eq no "$(grep -Eq 'claude-opus-5-5|anthropic' "$MO_ROOT/config.yaml" && echo yes || echo no)" \
    'the hermes renderer replaces the old template model'

  mo_fixture
  mo_hermes_export_template
  mo_hermes_default 'claude-agent/opus#high'
  mo_render hermes
  assert_eq 0 "$mo_rc" "the exported hermes template renders ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/config.yaml") || fail 'the exported hermes config is not valid yaml'
  assert_eq claude-agent "$(jq -r '.model.provider' <<<"$out")" \
    'the exported hermes template gets the provider from models.yml'
  assert_eq opus "$(jq -r '.model.default' <<<"$out")" \
    'the exported hermes template gets the model from models.yml'
  assert_eq high "$(jq -r '.agent.reasoning_effort' <<<"$out")" \
    'the exported hermes template gets the reasoning effort from models.yml'
  assert_eq 150 "$(jq -r '.agent.max_turns' <<<"$out")" 'the exported hermes template keeps max_turns'
  assert_eq false "$(jq -r '.telemetry.shared_metrics.enabled' <<<"$out")" \
    'the exported hermes template keeps its telemetry settings'

  mo_hermes_effort none none
  mo_hermes_effort minimal low
  mo_hermes_effort ultra max

  mo_fixture
  mo_hermes_export_template
  mo_hermes_default 'anthropic/claude-opus-5-5#medium'
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer rejects an anthropic default'
  assert_contains 'unsupported Hermes model' "$mo_err" 'the hermes renderer names the unsupported default'
  assert_contains 'claude-agent' "$mo_err" 'the hermes renderer says only claude-agent is supported'
  [[ ! -e $MO_ROOT/config.yaml ]] || fail 'an anthropic default wrote config.yaml'

  mo_fixture
  mo_hermes_export_template
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer rejects the strata default'
  assert_contains 'strata/qwen3.8-flash-next-iq3_s' "$mo_err" \
    'the hermes renderer names the strata default'
  [[ ! -e $MO_ROOT/config.yaml ]] || fail 'a strata default wrote config.yaml'

  mo_fixture
  mo_hermes_export_template
  mo_hermes_default 'opus'
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer rejects a default without a provider'
  assert_contains 'unsupported Hermes model' "$mo_err" 'the hermes renderer names a malformed default'
  [[ ! -e $MO_ROOT/config.yaml ]] || fail 'a malformed hermes default wrote config.yaml'

  mo_fixture
  mo_hermes_template
  template=$MO_ROOT/harnesses/hermes/config.yaml
  rm -f "$MO_ROOT/models.yml" "$MO_ROOT/config.yaml"
  mo_render hermes
  assert_eq 0 "$mo_rc" "the legacy hermes renderer exits 0 ($mo_err)"
  assert_eq "$(cat "$template")" "$(cat "$MO_ROOT/config.yaml")" \
    'the hermes renderer copies a template unchanged without models.yml'

  mo_fixture
  mo_hermes_template
  template=$MO_ROOT/harnesses/hermes/config.yaml
  printf 'providers: {}\n' >"$MO_ROOT/models.yml"
  mo_render hermes
  assert_eq 0 "$mo_rc" "a hermes models.yml without a default renders ($mo_err)"
  assert_eq "$(cat "$template")" "$(cat "$MO_ROOT/config.yaml")" \
    'a models.yml without a default keeps the template'

  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/hermes" || fail 'cannot make the hermes harness dir'
  cat >"$MO_ROOT/harnesses/hermes/config.yaml" <<'YAML'
dashboard:
  basic_auth:
    username: local-owner
    password_hash: hash
YAML
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer rejects a template with dashboard.basic_auth'
  assert_contains 'must not set dashboard.basic_auth; it is local to ~/.hermes/config.yaml' "$mo_err" \
    'the hermes renderer says dashboard.basic_auth is local'
  [[ ! -e $MO_ROOT/config.yaml ]] || fail 'a refused hermes template wrote config.yaml'

  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/hermes" || fail 'cannot make the hermes harness dir'
  printf 'model: [\n' >"$MO_ROOT/harnesses/hermes/config.yaml"
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer rejects invalid template yaml'
  assert_contains 'cannot read' "$mo_err" 'the hermes renderer names the invalid yaml'

  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/hermes" || fail 'cannot make the hermes harness dir'
  printf -- '- not a mapping\n' >"$MO_ROOT/harnesses/hermes/config.yaml"
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer rejects a non-mapping template'
  assert_contains 'is not a mapping' "$mo_err" 'the hermes renderer says the template is not a mapping'

  mo_fixture
  mo_render hermes
  assert_eq 1 "$mo_rc" 'the hermes renderer without a template fails'
  assert_contains 'missing' "$mo_err" 'the hermes renderer names the missing template'
}
