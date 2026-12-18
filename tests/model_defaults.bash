# shellcheck shell=bash

md_run() {
  ug_mktemp_dir
  MD_DRIVER=$UG_TMPDIR/driver.rb
  cat >"$MD_DRIVER" <<'RUBY'
require 'json'

load ARGV[0]

def clone(value)
  Marshal.load(Marshal.dump(value))
end

def base_doc
  {
    'schema' => 2,
    'catalog' => {
      'strata/current' => { 'efforts' => %w[low medium xhigh] },
      'claude-agent/opus' => { 'efforts' => %w[low medium high xhigh max] },
      'claude-agent/sonnet' => { 'efforts' => %w[low medium high] },
      'anthropic/claude-sonnet' => {
        'efforts' => %w[low medium high],
        'context' => 200_000,
        'manual' => true
      },
      'openai/gpt-5' => {
        'efforts' => %w[low medium high],
        'context' => 400_000,
        'manual' => true
      },
      'openai-codex/gpt-5-codex' => {
        'efforts' => %w[medium high],
        'context' => 130_000,
        'manual' => true
      },
      'opencode-go/deepseek-v4.1-flash' => {
        'efforts' => %w[max],
        'context' => 128_000,
        'manual' => true
      }
    },
    'providers' => {
      'strata' => {
        'baseUrl' => 'http://100.112.254.92:8081/v1',
        'apiKey' => 'STRATA_API_KEY',
        'api' => 'openai-completions',
        'compat' => {
          'thinkingFormat' => 'qwen-chat-template',
          'qwenTemplateReasoningEffort' => true
        }
      }
    },
    'defaults' => {
      'main' => {
        'model' => 'strata/current',
        'effort' => 'xhigh',
        'fallback' => [
          { 'model' => 'claude-agent/opus', 'effort' => 'medium' },
          { 'model' => 'opencode-go/deepseek-v4.1-flash', 'effort' => 'max' }
        ]
      },
      'local' => {
        'model' => 'strata/current',
        'effort' => 'medium',
        'fallback' => []
      },
      'orchestrator' => {
        'model' => 'opencode-go/deepseek-v4.1-flash',
        'effort' => 'max',
        'fallback' => []
      },
      'slow' => {
        'model' => 'strata/current',
        'effort' => 'low',
        'fallback' => []
      }
    },
    'exceptions' => {
      'omp' => {
        'main' => {
          'model' => 'strata/current',
          'effort' => 'xhigh',
          'fallback' => [{ 'model' => 'strata/current', 'effort' => 'medium' }],
          'reason' => 'omp main uses the local engine'
        }
      },
      'claude' => {
        'main' => {
          'model' => 'claude-agent/opus',
          'effort' => 'medium',
          'fallback' => [{ 'model' => 'claude-agent/sonnet', 'effort' => 'medium' }],
          'reason' => 'claude main uses the native CLI'
        }
      }
    }
  }
end

def base_engine
  {
    'version' => 1,
    'providers' => {
      'strata' => {
        'baseUrl' => 'http://100.112.254.92:8081/v1',
        'model' => 'qwen4-35b-a3b-ud-q8_k_xl',
        'context' => 1_048_576,
        'maxOutput' => 1_048_568,
        'input' => ['text']
      }
    }
  }
end

def error_of
  yield
  'none'
rescue ArgumentError
  'ArgumentError'
rescue StandardError => error
  error.class.name
end

out = {}
seeded = ModelDefaults.new(base_doc, base_engine)
out['seed_notices'] = seeded.notices
md = ModelDefaults.new(base_doc, base_engine)
out['strata_efforts'] = md.strata_efforts
out['omp_efforts'] = ModelDefaults::HARNESS_EFFORTS['omp']
out['claude_efforts'] = ModelDefaults::HARNESS_EFFORTS['claude']
out['opencode_efforts'] = ModelDefaults::HARNESS_EFFORTS['opencode']
out['slots_omp'] = md.slots('omp')
out['slots_claude'] = md.slots('claude')
out['slots_opencode'] = md.slots('opencode')
out['resolve_oc_main'] = md.resolve('opencode', 'main')
out['resolve_oc_local'] = md.resolve('opencode', 'local')
out['notices_oc_main'] = md.notices
out['strata_json'] = JSON.generate(md.strata)
out['provider_json'] = JSON.generate(base_doc['providers']['strata'])

md = ModelDefaults.new(base_doc, base_engine)
out['resolve_omp_main'] = md.resolve('omp', 'main')
out['notices_omp_main'] = md.notices
md = ModelDefaults.new(base_doc, base_engine)
out['resolve_claude_main'] = md.resolve('claude', 'main')
out['notices_claude_main'] = md.notices

engine = clone(base_engine)
engine['providers']['strata'].delete('input')
out['resolve_no_input'] = ModelDefaults.new(base_doc, engine).resolve('opencode', 'local')
engine = clone(base_engine)
engine['providers']['strata']['input'] = %w[text image]
out['resolve_image_input'] = ModelDefaults.new(base_doc, engine).resolve('opencode', 'local')

catalog_explicit = clone(base_doc)
catalog_explicit['catalog']['strata/current']['maxTokens'] = 2_000_000
catalog_explicit['catalog']['strata/current']['contextWindow'] = 2_000_000
md = ModelDefaults.new(catalog_explicit, base_engine)
out['resolve_catalog_explicit'] = md.resolve('opencode', 'local')
out['notices_catalog_explicit'] = md.notices
catalog_max = clone(base_doc)
catalog_max['catalog']['strata/current']['maxTokens'] = 16_384
md = ModelDefaults.new(catalog_max, base_engine)
out['resolve_catalog_max'] = md.resolve('opencode', 'local')
out['notices_catalog_max'] = md.notices
engine = clone(base_engine)
engine['providers']['strata'].delete('maxOutput')
out['resolve_no_engine_max'] = ModelDefaults.new(catalog_max, engine).resolve('opencode', 'local')
engine = clone(base_engine)
engine['providers']['strata'].delete('maxOutput')
md = ModelDefaults.new(base_doc, engine)
out['resolve_no_max'] = md.resolve('opencode', 'local')
out['notices_no_max'] = md.notices
engine = clone(base_engine)
engine['providers']['strata'].delete('context')
engine['providers']['strata']['maxOutput'] = 'bad'
md = ModelDefaults.new(catalog_explicit, engine)
out['resolve_engine_unneeded'] = md.resolve('opencode', 'local')
out['notices_engine_unneeded'] = md.notices
engine = clone(base_engine)
engine['providers']['strata']['input'] = ['audio']
catalog_input = clone(base_doc)
catalog_input['catalog']['strata/current']['input'] = ['image']
out['resolve_catalog_input'] = ModelDefaults.new(catalog_input, engine).resolve('opencode', 'local')

manual = clone(base_doc)
manual['catalog']['openai/gpt-5'].delete('context')
manual['defaults']['plain'] = {
  'model' => 'openai/gpt-5',
  'effort' => 'medium',
  'fallback' => []
}
out['resolve_manual_plain'] = ModelDefaults.new(manual, base_engine).resolve('opencode', 'plain')

manual_limits = clone(base_doc)
manual_limits['catalog']['openai/gpt-5'].delete('context')
manual_limits['catalog']['openai/gpt-5']['contextWindow'] = 500_000
manual_limits['catalog']['openai/gpt-5']['maxTokens'] = 40_000
manual_limits['catalog']['openai/gpt-5']['input'] = %w[text image]
manual_limits['defaults']['plain'] = {
  'model' => 'openai/gpt-5',
  'effort' => 'medium',
  'fallback' => []
}
md = ModelDefaults.new(manual_limits, base_engine)
out['resolve_manual_limits'] = md.resolve('opencode', 'plain')
out['notices_manual_limits'] = md.notices

claude_limits = clone(base_doc)
claude_limits['catalog']['claude-agent/opus']['contextWindow'] = 300_000
claude_limits['catalog']['claude-agent/opus']['maxTokens'] = 32_000
claude_limits['catalog']['claude-agent/opus']['input'] = ['text']
md = ModelDefaults.new(claude_limits, base_engine)
out['resolve_claude_limits'] = md.resolve('claude', 'main')
out['notices_claude_limits'] = md.notices

selected = clone(base_doc)
selected['defaults']['main'] = {
  'model' => 'strata/current',
  'effort' => 'low',
  'fallback' => [
    { 'model' => 'claude-agent/opus', 'effort' => 'medium' },
    { 'model' => 'claude-agent/sonnet', 'effort' => 'low' }
  ]
}
selected['exceptions'] = {}
md = ModelDefaults.new(selected, base_engine)
out['resolve_selected'] = md.resolve('claude', 'main')
out['notices_selected'] = md.notices

optional = clone(base_doc)
optional['exceptions']['omp']['main'].delete('fallback')
out['resolve_optional_fallback'] = ModelDefaults.new(optional, base_engine).resolve('omp', 'main')

export_doc = {
  'schema' => 2,
  'providers' => clone(base_doc['providers']),
  'catalog' => {
    'strata/current' => { 'efforts' => %w[low medium xhigh], 'maxTokens' => 16_384 },
    'claude-agent/opus' => { 'efforts' => ['medium'] },
    'openai/gpt-6.3-astra' => { 'efforts' => ['medium'], 'manual' => true },
    'opencode-go/deepseek-v4.1-flash' => { 'efforts' => %w[high max], 'manual' => true }
  },
  'defaults' => {
    'main' => { 'model' => 'claude-agent/opus', 'effort' => 'medium', 'fallback' => [] },
    'orchestrator' => { 'model' => 'openai/gpt-6.3-astra', 'effort' => 'medium', 'fallback' => [] },
    'worker' => { 'model' => 'opencode-go/deepseek-v4.1-flash', 'effort' => 'max', 'fallback' => [] },
    'reviewer' => { 'model' => 'opencode-go/deepseek-v4.1-flash', 'effort' => 'max', 'fallback' => [] },
    'general' => { 'model' => 'opencode-go/deepseek-v4.1-flash', 'effort' => 'max', 'fallback' => [] },
    'explore' => { 'model' => 'opencode-go/deepseek-v4.1-flash', 'effort' => 'high', 'fallback' => [] },
    'local' => { 'model' => 'strata/current', 'effort' => 'xhigh', 'fallback' => [] },
    'dream' => { 'model' => 'claude-agent/opus', 'effort' => 'medium', 'fallback' => [] }
  },
  'exceptions' => { 'omp' => {} }
}
%w[main slow advisor plan task smol commit tiny memory vision web].each do |slot|
  export_doc['exceptions']['omp'][slot] = {
    'model' => 'strata/current',
    'effort' => 'xhigh',
    'fallback' => [],
    'reason' => "omp #{slot} uses the local Strata engine"
  }
end
exported = ModelDefaults.new(export_doc, base_engine)
out['export_slots_omp'] = exported.slots('omp')
out['export_slots_claude'] = exported.slots('claude')
out['export_slots_opencode'] = exported.slots('opencode')
out['export_claude_main'] = exported.resolve('claude', 'main')
out['export_opencode_orchestrator'] = exported.resolve('opencode', 'orchestrator')
out['export_opencode_local'] = exported.resolve('opencode', 'local')
out['export_omp_dream'] = exported.resolve('omp', 'dream')

native_doc = clone(base_doc)
native_doc['defaults'] = {
  'main' => { 'model' => 'anthropic/claude-sonnet', 'effort' => 'medium', 'fallback' => [] },
  'slow' => { 'model' => 'openai-codex/gpt-5-codex', 'effort' => 'medium', 'fallback' => [] },
  'task' => { 'model' => 'openai/gpt-5', 'effort' => 'medium', 'fallback' => [] },
  'plan' => { 'model' => 'opencode-go/deepseek-v4.1-flash', 'effort' => 'max', 'fallback' => [] }
}
native_doc['exceptions'] = {}
native = ModelDefaults.new(native_doc, {})
out['omp_native'] = {
  'anthropic' => native.resolve('omp', 'main'),
  'openai_codex' => native.resolve('omp', 'slow'),
  'openai' => native.resolve('omp', 'task'),
  'opencode_go' => native.resolve('omp', 'plan')
}

route_md = ModelDefaults.new(base_doc, base_engine)
out['route_defined'] = {
  'omp_main' => route_md.route_defined?('omp', 'main'),
  'omp_advisor' => route_md.route_defined?('omp', 'advisor'),
  'claude_main' => route_md.route_defined?('claude', 'main'),
  'claude_local' => route_md.route_defined?('claude', 'local')
}

errors = {}
doc = clone(base_doc)
doc['tiers'] = {}
errors['unknown_top'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc.delete('exceptions')
errors['missing_exceptions'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['schema'] = 1
errors['bad_schema'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['schema'] = '2'
errors['schema_string'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['manual'] = true
errors['manual_strata'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['openai/gpt-5'].delete('manual')
errors['manual_missing_openai'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['efforts'] = 'xhigh'
errors['bad_efforts_type'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['efforts'] = ['turbo']
errors['bad_effort_name'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['openai/gpt-5']['context'] = '400000'
errors['bad_context_type'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['context'] = 262_144
errors['context_strata'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['claude-agent/opus']['context'] = 262_144
errors['context_claude'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['anthropic/claude-sonnet']['contextWindow'] = 300_000
errors['both_contexts'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['contextWindow'] = 0
errors['bad_context_window_zero'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['claude-agent/opus']['contextWindow'] = '300000'
errors['bad_context_window_type'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['maxTokens'] = 0
errors['bad_max_tokens_zero'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['claude-agent/opus']['maxTokens'] = '32000'
errors['bad_max_tokens_type'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['input'] = ['audio']
errors['bad_catalog_input'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['claude-agent/opus']['input'] = []
errors['empty_catalog_input'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['openai/gpt-5']['input'] = %w[text text]
errors['duplicate_catalog_input'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['bedrock/model'] = { 'efforts' => ['high'] }
errors['unknown_provider'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['defaults']['main']['model'] = 'anthropic/missing'
errors['unknown_native_path'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['claude-agent/opus#high'] = { 'efforts' => ['high'] }
errors['catalog_injected_model'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['defaults']['main']['model'] = 'strata/missing'
errors['unknown_model_route'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['defaults']['main']['effort'] = 'ultra'
errors['effort_not_catalog'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['defaults']['main']['fallback'][0]['effort'] = 'ultra'
errors['fallback_bad_effort'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['omp']['main'].delete('reason')
errors['exception_no_reason'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['defaults']['main']['fallback'] = 'strata/current'
errors['default_fallback_string'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['omp']['main']['fallback'] = 'strata/current'
errors['exception_fallback_string'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['omp']['main']['reason'] = '   '
errors['exception_blank_reason'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['codex'] = {}
errors['unknown_harness_exception'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['omp']['local'] = clone(base_doc['exceptions']['omp']['main'])
errors['exception_omp_local'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['omp']['orchestrator'] = clone(base_doc['exceptions']['omp']['main'])
errors['exception_omp_profile'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['claude']['slow'] = clone(base_doc['exceptions']['claude']['main'])
errors['exception_claude_slow'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['opencode'] = { 'slow' => {
  'model' => 'strata/current', 'effort' => 'low', 'fallback' => [], 'reason' => 'slow'
} }
errors['exception_opencode_slow'] = error_of { ModelDefaults.new(doc, base_engine) }
errors['unknown_harness_resolve'] = error_of { ModelDefaults.new(base_doc, base_engine).resolve('codex', 'main') }
errors['unknown_slot_resolve'] = error_of { ModelDefaults.new(base_doc, base_engine).resolve('omp', '') }
errors['route_harness'] = error_of { ModelDefaults.new(base_doc, base_engine).route_defined?('codex', 'main') }
errors['route_slot'] = error_of { ModelDefaults.new(base_doc, base_engine).route_defined?('omp', '') }
doc = clone(base_doc)
doc['defaults'] = {}
doc['exceptions'] = {}
errors['no_route_slot'] = error_of { ModelDefaults.new(doc, base_engine).resolve('omp', 'main') }
doc = clone(base_doc)
doc['defaults']['main'] = {
  'model' => 'anthropic/claude-sonnet',
  'effort' => 'medium',
  'fallback' => []
}
doc['exceptions'] = {}
errors['no_usable_route'] = error_of { ModelDefaults.new(doc, base_engine).resolve('opencode', 'main') }
doc = clone(base_doc)
doc['defaults']['main'] = {
  'model' => 'anthropic/claude-sonnet',
  'effort' => 'medium',
  'fallback' => [{ 'model' => 'strata/current', 'effort' => 'low' }]
}
doc['exceptions'] = {}
errors['missing_engine_primary'] = error_of { ModelDefaults.new(base_doc, {}).resolve('opencode', 'local') }
errors['missing_engine_fallback'] = error_of { ModelDefaults.new(doc, {}).resolve('opencode', 'main') }
doc = clone(base_doc)
doc['defaults']['main'] = {
  'model' => 'strata/current',
  'effort' => 'low',
  'fallback' => [{ 'model' => 'strata/current', 'effort' => 'low' }]
}
doc['exceptions'] = {}
errors['no_supported_fallback'] = error_of { ModelDefaults.new(doc, base_engine).resolve('claude', 'main') }
engine = clone(base_engine)
engine['providers']['strata']['model'] = 'qwen#bad'
errors['engine_injected_hash'] = error_of { ModelDefaults.new(base_doc, engine).resolve('opencode', 'local') }
engine = clone(base_engine)
engine['providers']['strata']['model'] = "qwen:bad"
errors['engine_injected_colon'] = error_of { ModelDefaults.new(base_doc, engine).resolve('opencode', 'local') }
engine = clone(base_engine)
engine['providers']['strata']['input'] = ['audio']
errors['engine_bad_input'] = error_of { ModelDefaults.new(base_doc, engine).resolve('opencode', 'local') }
engine = clone(base_engine)
engine['providers']['strata'].delete('context')
errors['engine_missing_context'] = error_of { ModelDefaults.new(base_doc, engine).resolve('opencode', 'local') }
engine = clone(base_engine)
engine['providers']['strata']['maxOutput'] = 0
errors['engine_bad_max_output'] = error_of { ModelDefaults.new(base_doc, engine).resolve('opencode', 'local') }
doc = clone(base_doc)
doc['catalog']['claude-agent/opus']['efforts'] << 'none'
doc['exceptions']['claude']['main']['effort'] = 'none'
errors['claude_exception_none'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['exceptions']['claude']['main']['effort'] = 'max'
errors['claude_exception_max'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['catalog']['strata/current']['efforts'] << 'none'
doc['exceptions']['omp']['main']['effort'] = 'none'
errors['omp_exception_none'] = error_of { ModelDefaults.new(doc, base_engine) }
doc = clone(base_doc)
doc['defaults']['main'] = {
  'model' => 'claude-agent/opus',
  'effort' => 'none',
  'fallback' => []
}
doc['catalog']['claude-agent/opus']['efforts'] << 'none'
doc['exceptions'] = {}
errors['claude_default_none'] = error_of { ModelDefaults.new(doc, base_engine).resolve('claude', 'main') }
errors['three_arguments'] = error_of { ModelDefaults.new(base_doc, base_engine, {}) }
out['errors'] = errors
out['notices_type_ok'] = (out['seed_notices'] + out['notices_oc_main'] + out['notices_omp_main'] +
  out['notices_claude_main'] + out['notices_selected'] + out['notices_catalog_explicit'] +
  out['notices_catalog_max'] + out['notices_no_max'] + out['notices_engine_unneeded'] +
  out['notices_manual_limits'] + out['notices_claude_limits']).all? { |notice| notice.is_a?(String) }
puts JSON.generate(out)
RUBY
  MD_RC=0
  MD_OUT=$(env -i PATH=/usr/bin:/bin /usr/bin/ruby "$MD_DRIVER" "$UG_REPO_ROOT/host/lib/model-defaults.rb" 2>"$UG_TMPDIR/err") || MD_RC=$?
  MD_ERR=$(cat "$UG_TMPDIR/err")
}

t_23_4() {
  md_run
  assert_eq 0 "$MD_RC" "the model defaults driver exits 0 ($MD_ERR)"
  assert_eq '["low","medium","xhigh"]' "$(jq -c '.strata_efforts' <<<"$MD_OUT")" \
    'strata_efforts returns the catalog strata/current efforts'
  assert_eq '["minimal","low","medium","high","xhigh","max"]' "$(jq -c '.omp_efforts' <<<"$MD_OUT")" \
    'omp uses its pinned effort vocabulary without none'
  assert_eq '["low","medium","high","xhigh"]' "$(jq -c '.claude_efforts' <<<"$MD_OUT")" \
    'claude effortLevel rejects none, minimal and max'
  assert_eq true "$(jq -r '.opencode_efforts | index("none") != null' <<<"$MD_OUT")" \
    'opencode accepts its broader effort vocabulary'
  assert_eq '["main","slow"]' "$(jq -c '.slots_omp' <<<"$MD_OUT")" 'omp lists its configured allowed roles'
  assert_eq '["main"]' "$(jq -c '.slots_claude' <<<"$MD_OUT")" 'claude lists only main'
  assert_eq '["main","local","orchestrator"]' "$(jq -c '.slots_opencode' <<<"$MD_OUT")" \
    'opencode lists main, local and named profiles'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.resolve_oc_main.model' <<<"$MD_OUT")" \
    'strata/current resolves the engine model'
  assert_eq 1048576 "$(jq -r '.resolve_oc_main.context' <<<"$MD_OUT")" 'strata context comes from the engine'
  assert_eq 1048568 "$(jq -r '.resolve_oc_main.max_output' <<<"$MD_OUT")" 'strata max output comes from the engine'
  assert_eq text "$(jq -r '.resolve_oc_main.input | join(",")' <<<"$MD_OUT")" 'strata input comes from the engine'
  assert_eq 2 "$(jq -r '.resolve_oc_main.fallback | length' <<<"$MD_OUT")" 'opencode compiles both fallbacks'
  assert_eq claude-agent/opus "$(jq -r '.resolve_oc_main.fallback[0].model' <<<"$MD_OUT")" \
    'claude-agent/opus stays a catalog provider/model route'
  assert_eq null "$(jq -r '.resolve_oc_main.fallback[0].context' <<<"$MD_OUT")" \
    'claude context stays owned by the native CLI'
  assert_eq null "$(jq -r '.resolve_oc_main.fallback[0].max_output' <<<"$MD_OUT")" \
    'claude output stays owned by the native CLI'
  assert_eq null "$(jq -r '.resolve_oc_main.fallback[0].input' <<<"$MD_OUT")" \
    'claude input is nil without catalog input metadata'
  assert_eq opencode-go/deepseek-v4.1-flash \
    "$(jq -r '.resolve_oc_main.fallback[1].model' <<<"$MD_OUT")" \
    'an opencode-native manual model keeps its reference'
  assert_eq 128000 "$(jq -r '.resolve_oc_main.fallback[1].context' <<<"$MD_OUT")" \
    'the manual fallback context comes from the catalog'
  assert_eq null "$(jq -r '.resolve_oc_main.fallback[1].max_output' <<<"$MD_OUT")" \
    'the manual fallback has no output metadata'
  assert_eq null "$(jq -r '.resolve_oc_main.fallback[1].input' <<<"$MD_OUT")" \
    'the manual fallback has no input metadata'
  assert_eq "$(jq -r '.provider_json' <<<"$MD_OUT")" "$(jq -r '.strata_json' <<<"$MD_OUT")" \
    'strata returns the raw provider hash'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.resolve_omp_main.model' <<<"$MD_OUT")" \
    'the omp exception applies the strata route'
  assert_eq xhigh "$(jq -r '.resolve_omp_main.effort' <<<"$MD_OUT")" 'the omp exception keeps xhigh'
  assert_eq medium "$(jq -r '.resolve_omp_main.fallback[0].effort' <<<"$MD_OUT")" \
    'the omp fallback keeps its effort'
  assert_eq claude-agent/opus "$(jq -r '.resolve_claude_main.model' <<<"$MD_OUT")" \
    'claude routes keep their catalog model'
  assert_eq medium "$(jq -r '.resolve_claude_main.effort' <<<"$MD_OUT")" \
    'the claude exception keeps its effort'
  assert_eq null "$(jq -r '.resolve_claude_main.context' <<<"$MD_OUT")" \
    'claude context is nil in resolve'
  assert_eq null "$(jq -r '.resolve_claude_main.max_output' <<<"$MD_OUT")" \
    'claude max output is nil in resolve'
  assert_eq claude-agent/sonnet "$(jq -r '.resolve_claude_main.fallback[0].model' <<<"$MD_OUT")" \
    'the claude fallback keeps its catalog model'
  assert_eq medium "$(jq -r '.resolve_oc_local.effort' <<<"$MD_OUT")" 'the local slot resolves'
  assert_eq true "$(jq -r '.seed_notices | join(";") | contains("opencode") and contains("claude")' <<<"$MD_OUT")" \
    'notices list the no-runtime-fallback harnesses'
  assert_eq true "$(jq -r '.notices_oc_main | join(";") | contains("no native runtime fallback")' <<<"$MD_OUT")" \
    'opencode notices its missing native fallback chain'
  assert_eq true "$(jq -r '.notices_oc_main | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=1048576 (engine)") != null' <<<"$MD_OUT")" \
    'notices report the keyed Strata contextWindow from engine'
  assert_eq true "$(jq -r '.notices_oc_main | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=1048568 (engine)") != null' <<<"$MD_OUT")" \
    'notices report the keyed Strata maxTokens from engine'
  assert_eq true "$(jq -r '.notices_oc_main | index("model limit opencode-go/deepseek-v4.1-flash contextWindow=128000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report legacy manual context as contextWindow from models.yml'
  assert_eq 1 "$(jq -r '[.notices_oc_main[] | select(startswith("model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens="))] | length' <<<"$MD_OUT")" \
    'repeated Strata resolutions dedupe the maxTokens notice'
  assert_eq 1 "$(jq -r '[.notices_oc_main[] | select(startswith("model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow="))] | length' <<<"$MD_OUT")" \
    'repeated Strata resolutions dedupe the contextWindow notice'
  assert_eq null "$(jq -r '.resolve_no_input.input' <<<"$MD_OUT")" 'absent strata input resolves to nil'
  assert_eq text,image "$(jq -r '.resolve_image_input.input | join(",")' <<<"$MD_OUT")" \
    'strata accepts strict text and image input'
  assert_eq 2000000 "$(jq -r '.resolve_catalog_explicit.max_output' <<<"$MD_OUT")" \
    'explicit catalog maxTokens wins even above engine maxOutput'
  assert_eq 2000000 "$(jq -r '.resolve_catalog_explicit.context' <<<"$MD_OUT")" \
    'explicit catalog contextWindow wins even above engine context'
  assert_eq true "$(jq -r '.notices_catalog_explicit | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=2000000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report explicit Strata maxTokens from models.yml'
  assert_eq true "$(jq -r '.notices_catalog_explicit | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=2000000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report explicit Strata contextWindow from models.yml'
  assert_eq 16384 "$(jq -r '.resolve_catalog_max.max_output' <<<"$MD_OUT")" \
    'catalog maxTokens sets strata max output'
  assert_eq 1048576 "$(jq -r '.resolve_catalog_max.context' <<<"$MD_OUT")" \
    'catalog maxTokens preserves engine context'
  assert_eq true "$(jq -r '.notices_catalog_max | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=16384 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report catalog maxTokens with models.yml source'
  assert_eq true "$(jq -r '.notices_catalog_max | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl contextWindow=1048576 (engine)") != null' <<<"$MD_OUT")" \
    'notices report engine contextWindow when catalog omits it'
  assert_eq 16384 "$(jq -r '.resolve_no_engine_max.max_output' <<<"$MD_OUT")" \
    'catalog maxTokens resolves without engine maxOutput'
  assert_eq null "$(jq -r '.resolve_no_max.max_output' <<<"$MD_OUT")" \
    'absent catalog maxTokens and engine maxOutput resolve to nil'
  assert_eq true "$(jq -r '.notices_no_max | index("model limit strata/qwen4-35b-a3b-ud-q8_k_xl maxTokens=unset (engine)") != null' <<<"$MD_OUT")" \
    'absent Strata maxTokens emits an unset notice for removal'
  assert_eq 2000000 "$(jq -r '.resolve_engine_unneeded.max_output' <<<"$MD_OUT")" \
    'explicit catalog maxTokens does not validate engine maxOutput'
  assert_eq 2000000 "$(jq -r '.resolve_engine_unneeded.context' <<<"$MD_OUT")" \
    'explicit catalog contextWindow does not validate engine context'
  assert_eq image "$(jq -r '.resolve_catalog_input.input | join(",")' <<<"$MD_OUT")" \
    'catalog input overrides Strata discovery input'
  assert_eq null "$(jq -r '.resolve_manual_plain.context' <<<"$MD_OUT")" \
    'a manual entry may omit context'
  assert_eq null "$(jq -r '.resolve_manual_plain.max_output' <<<"$MD_OUT")" \
    'a manual entry may omit maxTokens'
  assert_eq null "$(jq -r '.resolve_manual_plain.input' <<<"$MD_OUT")" \
    'a manual entry has no input metadata'
  assert_eq 500000 "$(jq -r '.resolve_manual_limits.context' <<<"$MD_OUT")" \
    'manual contextWindow resolves from catalog'
  assert_eq 40000 "$(jq -r '.resolve_manual_limits.max_output' <<<"$MD_OUT")" \
    'manual maxTokens resolves from catalog'
  assert_eq text,image "$(jq -r '.resolve_manual_limits.input | join(",")' <<<"$MD_OUT")" \
    'manual input resolves from catalog'
  assert_eq true "$(jq -r '.notices_manual_limits | index("model limit openai/gpt-5 contextWindow=500000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report manual contextWindow from models.yml'
  assert_eq true "$(jq -r '.notices_manual_limits | index("model limit openai/gpt-5 maxTokens=40000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report manual maxTokens from models.yml'
  assert_eq 300000 "$(jq -r '.resolve_claude_limits.context' <<<"$MD_OUT")" \
    'claude-agent contextWindow resolves from catalog'
  assert_eq 32000 "$(jq -r '.resolve_claude_limits.max_output' <<<"$MD_OUT")" \
    'claude-agent maxTokens resolves from catalog'
  assert_eq text "$(jq -r '.resolve_claude_limits.input | join(",")' <<<"$MD_OUT")" \
    'claude-agent input resolves from catalog'
  assert_eq true "$(jq -r '.notices_claude_limits | index("model limit claude-agent/opus contextWindow=300000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report claude-agent contextWindow from models.yml'
  assert_eq true "$(jq -r '.notices_claude_limits | index("model limit claude-agent/opus maxTokens=32000 (models.yml)") != null' <<<"$MD_OUT")" \
    'notices report claude-agent maxTokens from models.yml'
  assert_eq claude-agent/opus "$(jq -r '.resolve_selected.model' <<<"$MD_OUT")" \
    'an unsupported route selects its declared fallback'
  assert_eq medium "$(jq -r '.resolve_selected.effort' <<<"$MD_OUT")" \
    'the selected fallback returns its own effort'
  assert_eq true "$(jq -r '.notices_selected | join(";") | contains("selected fallback claude-agent/opus effort medium")' <<<"$MD_OUT")" \
    'notices report the fallback that was selected'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.resolve_optional_fallback.model' <<<"$MD_OUT")" \
    'an exception may omit fallback'
  assert_eq 0 "$(jq -r '.resolve_optional_fallback.fallback | length' <<<"$MD_OUT")" \
    'an omitted fallback compiles as empty'
  assert_eq '["main"]' "$(jq -c '.export_slots_claude' <<<"$MD_OUT")" \
    'claude slots work when only omp exceptions exist'
  assert_eq '["main","slow","advisor","plan","task","smol","commit","tiny","memory","vision","web","dream"]' \
    "$(jq -c '.export_slots_omp' <<<"$MD_OUT")" 'the actual export resolves every omp role'
  assert_eq '["main","orchestrator","worker","reviewer","general","explore","local"]' \
    "$(jq -c '.export_slots_opencode' <<<"$MD_OUT")" 'opencode slots work when only omp exceptions exist'
  assert_eq claude-agent/opus "$(jq -r '.export_claude_main.model' <<<"$MD_OUT")" \
    'the actual export claude main resolves'
  assert_eq null "$(jq -r '.export_claude_main.context' <<<"$MD_OUT")" \
    'the actual export claude context stays native'
  assert_eq openai/gpt-6.3-astra "$(jq -r '.export_opencode_orchestrator.model' <<<"$MD_OUT")" \
    'the actual export opencode orchestrator resolves'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.export_opencode_local.model' <<<"$MD_OUT")" \
    'the actual export opencode local resolves'
  assert_eq 16384 "$(jq -r '.export_opencode_local.max_output' <<<"$MD_OUT")" \
    'the migrated export pins strata maxTokens to the schema 1 default'
  assert_eq claude-agent/opus "$(jq -r '.export_omp_dream.model' <<<"$MD_OUT")" \
    'omp dream resolves the claude-agent literal selector'
  assert_eq medium "$(jq -r '.export_omp_dream.effort' <<<"$MD_OUT")" \
    'omp dream keeps the configured effort'
  assert_eq null "$(jq -r '.export_omp_dream.context' <<<"$MD_OUT")" \
    'omp dream claude-agent context stays native'
  assert_eq anthropic/claude-sonnet "$(jq -r '.omp_native.anthropic.model' <<<"$MD_OUT")" \
    'omp supports the anthropic manual native provider'
  assert_eq 200000 "$(jq -r '.omp_native.anthropic.context' <<<"$MD_OUT")" \
    'omp anthropic uses the manual catalog context'
  assert_eq openai-codex/gpt-5-codex "$(jq -r '.omp_native.openai_codex.model' <<<"$MD_OUT")" \
    'omp supports the openai-codex manual native provider'
  assert_eq 130000 "$(jq -r '.omp_native.openai_codex.context' <<<"$MD_OUT")" \
    'omp openai-codex uses the manual catalog context'
  assert_eq openai/gpt-5 "$(jq -r '.omp_native.openai.model' <<<"$MD_OUT")" \
    'omp supports the openai manual native provider'
  assert_eq opencode-go/deepseek-v4.1-flash "$(jq -r '.omp_native.opencode_go.model' <<<"$MD_OUT")" \
    'omp supports the opencode-go manual native provider'
  assert_eq true "$(jq -r '.route_defined.omp_main and (.route_defined.omp_advisor | not) and .route_defined.claude_main and .route_defined.claude_local' <<<"$MD_OUT")" \
    'route_defined reports configured defaults and exceptions'
  assert_eq '' "$(jq -r '.errors | to_entries[] | select(.value != "ArgumentError") | "\(.key)=\(.value)"' <<<"$MD_OUT")" \
    'every invalid input raises ArgumentError'
  assert_eq true "$(jq -r '.errors | length > 30' <<<"$MD_OUT")" 'the invalid input cases all ran'
  assert_eq true "$(jq -r '.notices_type_ok' <<<"$MD_OUT")" 'notices are strings'
}
