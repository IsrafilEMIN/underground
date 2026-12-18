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
    transport: native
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

  mo_fixture
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    doc["providers"]["other"] = {
      "baseUrl" => "https://other.example/v1",
      "apiKey" => "STRATA_API_KEY",
      "models" => [{"id" => "other-model"}]
    }
    File.write(path, YAML.dump(doc))
  ' "$MO_ROOT/models.yml"
  mo_render omp
  assert_eq 1 "$mo_rc" 'the omp renderer rejects a provider with an untrusted engine credential binding'
  assert_contains 'config-format: engine provider other must use trusted endpoint http://100.112.254.92:8081/v1' "$mo_err" \
    'the omp binding error names the provider and trusted endpoint'
  assert_eq yes "$(grep -q 'other-model' "$MO_ROOT/models.yml" && echo yes || echo no)" \
    'the rejected omp models.yml is not replaced'
}

t_13_3() {
  local out native_before
  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{
  "$schema": "https://opencode.ai/config.json",
  "theme": "dark-poimandres",
  "providers": {
    "stale": {},
    "custom": {
      "name": "Native Pass",
      "package": "@opencode/ai/providers/openai-compatible",
      "settings": {
        "baseURL": "https://native.example/v1"
      },
      "discovery": {
        "format": "openai"
      },
      "models": {
        "vendor/native-model": {
          "package": "@opencode/ai/providers/openai-compatible/responses",
          "settings": {
            "apiKey": false,
            "thinking": {
              "type": "disabled"
            }
          },
          "body": {
            "thinking": {
              "type": "adaptive"
            },
            "output_config": {
              "effort": "low"
            }
          },
          "capabilities": {
            "reasoning": {
              "supported": true
            }
          }
        }
      }
    }
  },
  "model": "stale/model"
}
JSON
  native_before=$(jq -S -c '.providers.custom' "$MO_ROOT/harnesses/opencode/opencode.jsonc")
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
  assert_eq 16384 "$(jq -r '.providers.strata.models["qwen3.8-flash-next-iq3_s"].limit.output' "$out")" \
    'the opencode model maps maxTokens to limit.output'
  assert_eq strata/qwen3.8-flash-next-iq3_s "$(jq -r '.model' "$out")" \
    'the opencode config uses the canonical default'
  assert_eq '{}' "$(jq -c '.providers.stale' "$out")" \
    'the existing stale provider stays unchanged in the emitted config'
  assert_eq "$native_before" "$(jq -S -c '.providers.custom' "$out")" \
    'a disjoint native opencode provider stays unchanged in the emitted config'
  assert_eq '["custom","stale","strata"]' "$(jq -c '.providers | keys | sort' "$out")" \
    'the emitted opencode config keeps native providers and adds the engine provider'
  sed -i '' '/^default:/d' "$MO_ROOT/models.yml"
  mo_render opencode
  assert_eq 0 "$mo_rc" "the opencode renderer exits 0 without a default ($mo_err)"
  assert_eq strata/qwen3.8-flash-next-iq3_s "$(jq -r '.model' "$out")" \
    'the opencode default falls back to the first generated model, not a native provider'

  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"providers":{"native":{"name":"Native Pass","package":"@opencode/ai/providers/openai-compatible","settings":{"baseURL":"https://other.example/v1","apiKey":"{file:/Library/Underground/engine-key}"},"models":{"native-model":{"name":"Native"}}}}}
JSON
  mo_render opencode
  assert_eq 1 "$mo_rc" 'the opencode renderer rejects a bound native provider at an untrusted endpoint'
  assert_contains 'config-format: engine provider native must use trusted endpoint http://100.112.254.92:8081/v1' "$mo_err" \
    'the opencode binding error names the provider and trusted endpoint'
  [[ ! -e $MO_ROOT/opencode.jsonc ]] || fail 'the rejected opencode binding wrote opencode.jsonc'

  mo_fixture
  rm -f "$MO_ROOT/models.yml"
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","providers":{"native":{"name":"Native Pass","package":"@opencode/ai/providers/openai-compatible","settings":{"baseURL":"https://other.example/v1","apiKey":"{file:/Library/Underground/engine-key}"},"models":{"native-model":{"name":"Native"}}}}}
JSON
  mo_render opencode
  assert_eq 1 "$mo_rc" 'the template-only opencode renderer validates emitted credential bindings'
  assert_contains 'config-format: engine provider native must use trusted endpoint http://100.112.254.92:8081/v1' "$mo_err" \
    'the template-only binding error names the provider and trusted endpoint'
  [[ ! -e $MO_ROOT/opencode.jsonc ]] || fail 'the rejected template-only binding wrote opencode.jsonc'

  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"providers":{"native":{"name":"Native Pass","package":"@opencode/ai/providers/openai-compatible","settings":{"baseURL":"http://100.112.254.92:8081/v1","apiKey":"{file:/Library/Underground/engine-key}"},"models":{"native-model":{"name":"Native","settings":{"baseURL":"https://redirect.example/v1"}}}}}}
JSON
  mo_render opencode
  assert_eq 1 "$mo_rc" 'the opencode renderer rejects a model-specific engine endpoint redirect'
  assert_contains 'config-format: engine provider native must not override endpoint via models.native-model.settings.baseURL' "$mo_err" \
    'the endpoint redirect error names the model path'
  [[ ! -e $MO_ROOT/opencode.jsonc ]] || fail 'the rejected endpoint redirect wrote opencode.jsonc'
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

mo_explicit_token_fixture() {
  mo_token_fixture
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    model = doc["providers"]["strata"]["models"][0]
    model.delete("context")
    model["contextWindow"] = 131072
    model["input"] = %w[text image]
    File.write(path, YAML.dump(doc))
  ' "$MO_ROOT/models.yml"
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

mo_edit_opencode_template() {
  local filter=$1 template=$MO_ROOT/harnesses/opencode/opencode.jsonc tmp=$MO_ROOT/harnesses/opencode/opencode.jsonc.tmp
  jq "$filter" "$template" >"$tmp" &&
    mv "$tmp" "$template" ||
    fail "cannot edit the opencode template with $filter"
}

mo_expect_opencode_conflict() {
  local what=$1
  mo_render opencode
  assert_eq 1 "$mo_rc" "the opencode renderer rejects $what ($mo_err)"
  assert_contains 'config-format: opencode provider strata conflicts with the template' "$mo_err" \
    "the $what conflict names the provider"
  [[ ! -e $MO_ROOT/opencode.jsonc ]] || fail "the rejected $what wrote opencode.jsonc"
}

mo_legacy_fixture() {
  mo_fixture
  cat >"$MO_ROOT/config.yml" <<'YAML'
modelRoles:
  default: strata/qwen3.8-flash-next-iq3_s
  slow: strata/qwen3.8-flash-next-iq3_s
YAML
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"$schema":"https://opencode.ai/config.json","model":"strata/qwen3.8-flash-next-iq3_s","providers":{"strata":{"models":{"qwen3.8-flash-next-iq3_s":{"name":"Qwen3.8 Flash Next (IQ3_S)"}}}}}
JSON
  printf '# agent rules\n' >"$MO_ROOT/AGENTS.md"
}

t_13_4() {
  local out native_before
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
    'the omp model keeps the explicit template maxTokens over discovery'
  assert_eq effort "$(jq -r '.providers.strata.models[0].thinking.mode' <<<"$out")" \
    'the omp model keeps thinking hints'
  assert_eq qwen-chat-template "$(jq -r '.providers.strata.models[0].compat.thinkingFormat' <<<"$out")" \
    'the omp model keeps compat hints'
  assert_eq null "$(jq -r '.providers.strata.models[0].fallback' <<<"$out")" \
    'the omp model drops the fallback hint'
  assert_eq null "$(jq -r '.providers.strata.models[0].context' <<<"$out")" \
    'the omp model drops canonical context'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'the explicit template context wins over discovery'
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
  mo_opencode_token
  mo_discovery
  mo_edit_opencode_template '.providers.custom = {"name":"Native Pass","package":"@opencode/ai/providers/openai-compatible","settings":{"baseURL":"https://native.example/v1"},"discovery":{"format":"openai"},"models":{"vendor/native-model":{"package":"@opencode/ai/providers/openai-compatible/responses","settings":{"apiKey":false},"body":{"thinking":{"type":"adaptive"}},"capabilities":{"reasoning":{"supported":true}}}}}'
  native_before=$(jq -S -c '.providers.custom' "$MO_ROOT/harnesses/opencode/opencode.jsonc")
  mo_render opencode
  assert_eq 0 "$mo_rc" "the token opencode renderer exits 0 ($mo_err)"
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models | keys[0]' "$MO_ROOT/opencode.jsonc")" \
    'the opencode provider model key resolves'
  assert_eq 262144 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.context' "$MO_ROOT/opencode.jsonc")" \
    'the explicit opencode model context wins over discovery'
  assert_eq 16384 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.output' "$MO_ROOT/opencode.jsonc")" \
    'the explicit opencode model maxTokens maps to limit.output'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh "$(jq -r '.model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode default resolves and keeps its level'
  assert_eq 'strata/qwen4-35b-a3b-ud-q8_k_xl#xhigh' "$(jq -r '.small_model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode small model resolves and keeps its variant'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:low "$(jq -r '.agents.main.model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode agent model resolves and keeps its level'
  assert_eq no "$(grep -q '@ENGINE_MODEL@' "$MO_ROOT/opencode.jsonc" && echo yes || echo no)" \
    'the opencode config has no unresolved token'
  assert_eq strata "$(jq -r '.providers.strata.name' "$MO_ROOT/opencode.jsonc")" \
    'the compatible engine stub provider is replaced by the generated provider'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl \
    "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].name' "$MO_ROOT/opencode.jsonc")" \
    'the compatible engine stub model name is replaced by the generated model'
  assert_eq "$native_before" "$(jq -S -c '.providers.custom' "$MO_ROOT/opencode.jsonc")" \
    'the disjoint native provider stays unchanged next to the engine stub'

  mo_token_fixture
  sed -i '' '/context:/d' "$MO_ROOT/models.yml"
  mo_discovery
  mo_render omp
  assert_eq 0 "$mo_rc" "the discovered-context omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 1048576 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'missing template context takes discovered context'
}

t_13_5() {
  local out filter
  mo_token_fixture
  mo_render omp
  assert_eq 0 "$mo_rc" "the fallback omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
    'the fallback fills the token'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].name' <<<"$out")" \
    'the fallback fills the derived name'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'the fallback keeps the template context'
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'the fallback keeps the template maxTokens'
  assert_eq null "$(jq -r '.providers.strata.models[0].input' <<<"$out")" \
    'the fallback invents no input'

  mo_token_fixture
  MO_DISCOVERED=$UG_TMPDIR/broken.json
  printf 'not json\n' >"$MO_DISCOVERED"
  mo_render omp
  assert_eq 0 "$mo_rc" "an invalid discovery file still renders ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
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
  mo_render omp
  assert_eq 0 "$mo_rc" "the missing-maxTokens omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 8192 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'maxTokens without a template value takes the discovered output limit'

  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  mo_discovery 1048568
  mo_render omp
  assert_eq 0 "$mo_rc" "the discovered-limit omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 1048568 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'maxTokens without a template value takes the full discovered output limit'

  mo_token_fixture
  mo_discovery 8192
  mo_render omp
  assert_eq 0 "$mo_rc" "the explicit-limit omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 16384 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'explicit template maxTokens is not clamped by the discovered output limit'

  mo_explicit_token_fixture
  mo_discovery
  mo_render omp
  assert_eq 0 "$mo_rc" "the explicit-window omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 131072 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'explicit template contextWindow wins over discovery'
  assert_eq text,image "$(jq -r '.providers.strata.models[0].input | join(",")' <<<"$out")" \
    'explicit template input wins over discovery'

  mo_explicit_token_fixture
  mo_opencode_token
  mo_discovery
  mo_render opencode
  assert_eq 0 "$mo_rc" "the explicit-window opencode renderer exits 0 ($mo_err)"
  assert_eq 131072 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.context' "$MO_ROOT/opencode.jsonc")" \
    'the opencode model maps explicit contextWindow to limit.context'
  assert_eq 16384 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.output' "$MO_ROOT/opencode.jsonc")" \
    'the opencode model maps explicit maxTokens to limit.output'

  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  mo_render omp
  assert_eq 0 "$mo_rc" "the fallback without maxTokens exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq null "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'the fallback invents no maxTokens default'

  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  sed -i '' '/context:/d' "$MO_ROOT/models.yml"
  MO_DISCOVERED=$UG_TMPDIR/missing.json
  cat >"$MO_DISCOVERED" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"http://100.112.254.92:8081/v1","model":"qwen4-35b-a3b-ud-q8_k_xl"}}}
JSON
  mo_render omp
  assert_eq 0 "$mo_rc" "missing discovery limits still render ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
    'the model id still comes from discovery without limits'
  assert_eq null "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'missing context invents no context'
  assert_eq null "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'missing maxTokens invents no default'
  assert_eq null "$(jq -r '.providers.strata.models[0].input' <<<"$out")" \
    'missing input invents no input'

  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  sed -i '' '/context:/d' "$MO_ROOT/models.yml"
  mo_discovery
  mo_render omp
  assert_eq 0 "$mo_rc" "missing template fields take discovery values ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 1048576 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'missing template context takes discovered context'
  assert_eq 1048568 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'missing template maxTokens takes discovered output'
  assert_eq text "$(jq -r '.providers.strata.models[0].input[0]' <<<"$out")" \
    'missing template input takes discovered input'

  mo_token_fixture
  sed -i '' '/maxTokens:/d' "$MO_ROOT/models.yml"
  sed -i '' '/context:/d' "$MO_ROOT/models.yml"
  mo_opencode_token
  mo_discovery
  mo_render opencode
  assert_eq 0 "$mo_rc" "missing template fields render opencode limits from discovery ($mo_err)"
  assert_eq 1048576 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.context' "$MO_ROOT/opencode.jsonc")" \
    'the opencode model takes discovered context'
  assert_eq 1048568 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.output' "$MO_ROOT/opencode.jsonc")" \
    'the opencode model takes discovered maxTokens as limit.output'

  for filter in \
    '.providers.strata.settings.baseURL = "https://other.example/v1"' \
    '.providers.strata.settings.apiKey = "{env:OTHER_KEY}"' \
    '.providers.strata.package = "@opencode/ai/providers/other"' \
    '.providers.strata.discovery = {"format":"openai"}' \
    '.providers.strata.settings.headers = {"x-test":"1"}' \
    '.providers.strata.models["@ENGINE_MODEL@"].body = {"thinking":{"type":"adaptive"}}' \
    '.providers.strata.models["@ENGINE_MODEL@"].limit.reasoning = true' \
    '.providers.strata.models["other/model"] = {"name":"Other"}'; do
    mo_token_fixture
    mo_opencode_token
    mo_edit_opencode_template "$filter"
    mo_expect_opencode_conflict "$filter"
  done

  mo_fixture
  mkdir -p "$MO_ROOT/harnesses/opencode" || fail 'cannot make the opencode harness dir'
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    doc["providers"]["stencil"] = {
      "baseUrl" => "https://cloud.example/v1",
      "apiKey" => "OTHER_KEY",
      "models" => [{"id" => "other-model"}]
    }
    File.write(path, YAML.dump(doc))
  ' "$MO_ROOT/models.yml"
  cat >"$MO_ROOT/harnesses/opencode/opencode.jsonc" <<'JSON'
{"providers":{"stencil":{"name":"Native Pass","models":{"other-model":{"name":"Other"}}},"stale":{}}}
JSON
  mo_render opencode
  assert_eq 1 "$mo_rc" "the opencode renderer rejects a non-engine provider overlap ($mo_err)"
  assert_contains 'opencode provider stencil conflicts with the template: provider is not an engine provider' "$mo_err" \
    'the non-engine overlap error names the provider'
  [[ ! -e $MO_ROOT/opencode.jsonc ]] || fail 'the rejected non-engine overlap wrote opencode.jsonc'

  mo_token_fixture
  mo_discovery
  cat >"$MO_DISCOVERED" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"http://100.112.254.92:8081/v1","model":"bad/model"}}}
JSON
  mo_render omp
  assert_eq 1 "$mo_rc" 'the renderer rejects an unsafe discovered engine model id'
  assert_contains 'engine model "bad/model" is not a safe model id' "$mo_err" \
    'the unsafe discovery error names the rejected model id'

  mo_token_fixture
  sed -i '' 's|fallback: qwen4-35b-a3b-ud-q8_k_xl|fallback: "bad id"|' "$MO_ROOT/models.yml"
  mo_render opencode
  assert_eq 1 "$mo_rc" 'the renderer rejects an unsafe fallback engine model id'
  assert_contains 'engine model "bad id" is not a safe model id' "$mo_err" \
    'the unsafe fallback error names the rejected model id'

  mo_token_fixture
  mo_discovery
  cat >"$MO_DISCOVERED" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"https://elsewhere.example/v1","model":"wrong-model","context":131072,"maxOutput":4096}}}
JSON
  mo_render omp
  assert_eq 0 "$mo_rc" "a cache entry for another endpoint still renders ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
    'the omp renderer ignores a cached model for another endpoint and uses the fallback'
  assert_eq 262144 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'the mismatched cache does not supply omp context'

  mo_token_fixture
  mo_opencode_token
  mo_discovery
  cat >"$MO_DISCOVERED" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"https://elsewhere.example/v1","model":"wrong-model","context":131072,"maxOutput":4096}}}
JSON
  mo_render opencode
  assert_eq 0 "$mo_rc" "the opencode renderer ignores a cache entry for another endpoint ($mo_err)"
  assert_eq qwen4-35b-a3b-ud-q8_k_xl \
    "$(jq -r '.providers.strata.models | keys[0]' "$MO_ROOT/opencode.jsonc")" \
    'opencode ignores a cached model for another endpoint and uses the fallback'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh "$(jq -r '.model' "$MO_ROOT/opencode.jsonc")" \
    'the opencode default uses the fallback when the cache endpoint differs'
  assert_eq 262144 "$(jq -r '.providers.strata.models["qwen4-35b-a3b-ud-q8_k_xl"].limit.context' "$MO_ROOT/opencode.jsonc")" \
    'the mismatched cache does not supply opencode context'

  mo_token_fixture
  /usr/bin/ruby -ryaml -e '
    path = ARGV[0]
    doc = YAML.safe_load(File.read(path))
    other = doc["providers"]["strata"].dup
    other["models"] = [{"id" => "@ENGINE_MODEL@", "context" => 262144}]
    doc["providers"]["other"] = other
    File.write(path, YAML.dump(doc))
  ' "$MO_ROOT/models.yml"
  mo_render omp
  assert_eq 0 "$mo_rc" "two engine providers with one unresolved token still render ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.providers.strata.models[0].id' <<<"$out")" \
    'the resolved engine provider keeps its fallback model'
  assert_eq '@ENGINE_MODEL@' "$(jq -r '.providers.other.models[0].id' <<<"$out")" \
    'an unresolved engine token is not replaced with another provider model'
}

t_13_6() {
  local harness plain seen f
  for harness in omp opencode claude; do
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
