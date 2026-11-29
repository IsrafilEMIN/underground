# shellcheck shell=bash

mo_fixture() {
  ug_mktemp_dir
  MO_ROOT=$UG_TMPDIR/root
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
  local harness=$1
  mo_rc=0
  /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-format.rb" --root "$MO_ROOT" --harness "$harness" 2>"$UG_TMPDIR/err" ||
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
    'the omp models.yml drops context'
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
