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
  ug_sed '/context:/d' "$MO_ROOT/models.yml"
  mo_discovery
  mo_render omp
  assert_eq 0 "$mo_rc" "the discovered-context omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 1048576 "$(jq -r '.providers.strata.models[0].contextWindow' <<<"$out")" \
    'missing template context takes discovered context'
}

t_13_5() {
  local out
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
  ug_sed '/fallback:/d' "$MO_ROOT/models.yml"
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
  ug_sed '/maxTokens:/d' "$MO_ROOT/models.yml"
  mo_discovery 8192
  mo_render omp
  assert_eq 0 "$mo_rc" "the missing-maxTokens omp renderer exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq 8192 "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'maxTokens without a template value takes the discovered output limit'

  mo_token_fixture
  ug_sed '/maxTokens:/d' "$MO_ROOT/models.yml"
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

  mo_token_fixture
  ug_sed '/maxTokens:/d' "$MO_ROOT/models.yml"
  mo_render omp
  assert_eq 0 "$mo_rc" "the fallback without maxTokens exits 0 ($mo_err)"
  out=$(mo_yaml_json "$MO_ROOT/models.yml")
  assert_eq null "$(jq -r '.providers.strata.models[0].maxTokens' <<<"$out")" \
    'the fallback invents no maxTokens default'

  mo_token_fixture
  ug_sed '/maxTokens:/d' "$MO_ROOT/models.yml"
  ug_sed '/context:/d' "$MO_ROOT/models.yml"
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
  ug_sed '/maxTokens:/d' "$MO_ROOT/models.yml"
  ug_sed '/context:/d' "$MO_ROOT/models.yml"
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
  mo_discovery
  cat >"$MO_DISCOVERED" <<'JSON'
{"version":1,"providers":{"strata":{"baseUrl":"http://100.112.254.92:8081/v1","model":"bad/model"}}}
JSON
  mo_render omp
  assert_eq 1 "$mo_rc" 'the renderer rejects an unsafe discovered engine model id'
  assert_contains 'engine model "bad/model" is not a safe model id' "$mo_err" \
    'the unsafe discovery error names the rejected model id'

  mo_token_fixture
  ug_sed 's|fallback: qwen4-35b-a3b-ud-q8_k_xl|fallback: "bad id"|' "$MO_ROOT/models.yml"
  mo_render omp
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

t_31_1() {
  ug_mktemp_dir
  local repo=$UG_TMPDIR/repo text want out rc
  git init -q "$repo" || fail 'cannot make the config repo'
  while IFS='|' read -r want text; do
    printf '%b\n' "$text" >"$repo/models.yml"
    git -C "$repo" add models.yml
    git -C "$repo" -c user.name=t -c user.email=t@example.invalid commit -qm "$want" || fail 'cannot commit models.yml'
    rc=0
    out=$(ug_sync_check_legacy "$repo" HEAD) || rc=$?
    if [[ $want == good ]]; then
      assert_eq 0 "$rc" "a plain models.yml is accepted ($out)"
    else
      assert_eq 1 "$rc" "models.yml with [$text] is refused"
      assert_contains "$want" "$out" 'the message says why'
    fi
  done <<'EOF'
good|default: strata/model
cannot read models.yml|a: &x 1\nb: *x
cannot read models.yml|a: !ruby/object:Object {}
cannot read models.yml|a: [
native is no longer supported|native: 1
EOF
}

t_31_2() {
  mo_fixture
  printf 'first: &shared 1\nsecond: *shared\n' >"$MO_ROOT/models.yml"
  mo_render omp
  assert_eq 1 "$mo_rc" 'the omp renderer refuses an alias'
  assert_contains "cannot read $MO_ROOT/models.yml" "$mo_err" 'the message names the file'
}

t_13_6() {
  local plain seen f name harness
  mo_legacy_fixture
  mo_discovery
  plain=$UG_TMPDIR/plain
  seen=$UG_TMPDIR/seen
  rm -rf "$plain" "$seen"
  cp -R "$MO_ROOT" "$plain"
  cp -R "$MO_ROOT" "$seen"
  /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-format.rb" --root "$plain" --harness omp 2>/dev/null ||
    fail 'the legacy omp renderer fails without discovery'
  /usr/bin/ruby "$UG_REPO_ROOT/host/lib/config-format.rb" --root "$seen" --discovered "$MO_DISCOVERED" --harness omp 2>/dev/null ||
    fail 'the legacy omp renderer fails with discovery'
  f=(models.yml config.yml)
  for name in "${f[@]}"; do
    cmp -s "$plain/$name" "$seen/$name" ||
      fail "discovery changes the legacy omp/$name"
  done
  for harness in opencode claude; do
    mo_render "$harness"
    assert_eq 1 "$mo_rc" "the renderer rejects the retired $harness harness"
    assert_contains "config-format: unknown harness $harness; use omp" "$mo_err" \
      "the retired $harness harness error names the supported harness"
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
