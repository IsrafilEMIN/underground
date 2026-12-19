# shellcheck shell=bash

t_23_5() {
  ug_mktemp_dir
  local driver=$UG_TMPDIR/opencode_adapter_driver.rb out
  cat >"$driver" <<'RUBY' || fail 'cannot write the opencode adapter driver'
require 'json'
require File.join(ARGV[0], 'host/lib/opencode-adapter.rb')

def clone(value)
  Marshal.load(Marshal.dump(value))
end

def error_of
  yield
  'none'
rescue StandardError => error
  "#{error.class}: #{error.message}"
end

def wildcard_match?(pattern, value)
  parts = pattern.to_s.split('*', -1).map { |part| Regexp.escape(part) }
  Regexp.new("\\A#{parts.join('.*')}\\z").match?(value.to_s)
end

def last_effect(rules, action, resource)
  return 'ask' unless rules.is_a?(Array)
  rules.reverse_each do |rule|
    next unless rule.is_a?(Hash)
    next unless wildcard_match?(rule['action'], action) && wildcard_match?(rule['resource'], resource)
    return rule['effect']
  end
  'ask'
end

class FixtureModels
  SLOTS = %w[main orchestrator worker reviewer general explore local].freeze

  attr_reader :calls

  def initialize
    @calls = []
  end

  def slots(harness)
    raise "unknown harness #{harness}" unless harness == 'opencode'
    SLOTS
  end

  def strata
    {
      'baseUrl' => 'http://127.0.0.1:8081/v1',
      'apiKey' => 'STRATA_API_KEY',
      'api' => 'openai-completions',
      'compat' => {
        'thinkingFormat' => 'qwen-chat-template',
        'qwenTemplateReasoningEffort' => true
      }
    }
  end

  def resolve(harness, slot)
    raise "unknown harness #{harness}" unless harness == 'opencode'
    @calls << slot
    data = {
      'main' => ['claude-agent/opus', 'medium', 200_000, nil, %w[text image]],
      'orchestrator' => ['openai/gpt-6.3-astra', 'medium', 200_000, nil, ['text']],
      'worker' => ['opencode-go/deepseek-v4.1-flash', 'max', 131_072, nil, ['text']],
      'reviewer' => ['opencode-go/deepseek-v4.1-flash', 'max', 131_072, nil, ['text']],
      'general' => ['opencode-go/deepseek-v4.1-flash', 'max', 131_072, nil, ['text']],
      'explore' => ['opencode-go/deepseek-v4.1-flash', 'high', 131_072, nil, ['text']],
      'local' => ['strata/qwen4-35b-a3b-ud-q8_k_xl', 'xhigh', 1_048_576, 16_384, ['text']]
    }
    raise ArgumentError, "unknown slot #{slot.inspect}" unless data.key?(slot)
    model, effort, context, max_output, input = data.fetch(slot)
    {
      'model' => model,
      'effort' => effort,
      'context' => context,
      'max_output' => max_output,
      'input' => input,
      'fallback' => []
    }
  end
end

class DreamModels
  def initialize(defined, model, effort)
    @defined = defined
    @model = model
    @effort = effort
  end

  def route_defined?(harness, slot)
    @defined && harness == 'opencode' && slot == 'dream'
  end

  def resolve(harness, slot)
    raise "unexpected #{harness}/#{slot}" unless harness == 'opencode' && slot == 'dream'
    { 'model' => @model, 'effort' => @effort }
  end
end

class LocalVariantModels < FixtureModels
  def initialize(local_fields)
    super()
    @local_fields = local_fields
  end

  def resolve(harness, slot)
    resolved = super
    return resolved unless slot == 'local'
    resolved.merge(@local_fields)
  end
end

overlay = JSON.parse('{"$schema":"https://opencode.ai/config.json","plugins":["opencode-mobile-notifications"],"experimental":{"subagent_depth":2}}')
profiles = JSON.parse(<<~JSON)
{"default":"main","agents":{"main":{"mode":"primary","permissions":[{"action":"subagent","resource":"*","effect":"deny"},{"action":"subagent","resource":"orchestrator","effect":"allow"},{"action":"subagent","resource":"explore","effect":"allow"}],"system":"MAIN_PROMPT_PLACEHOLDER"},"orchestrator":{"description":"runs a multi-step task with workers and reviewers and returns one final report","mode":"subagent","permissions":[{"action":"edit","resource":"*","effect":"deny"},{"action":"subagent","resource":"*","effect":"deny"},{"action":"subagent","resource":"worker","effect":"allow"},{"action":"subagent","resource":"reviewer","effect":"allow"},{"action":"subagent","resource":"explore","effect":"allow"}],"system":"ORCHESTRATOR_PROMPT_PLACEHOLDER"},"worker":{"description":"implements scoped coding tasks","mode":"subagent","permissions":[{"action":"subagent","resource":"*","effect":"deny"},{"action":"shell","resource":"tests/*","effect":"deny"},{"action":"shell","resource":"./tests/*","effect":"deny"},{"action":"shell","resource":"/*/tests/*","effect":"deny"},{"action":"shell","resource":"host/*","effect":"deny"},{"action":"shell","resource":"./host/*","effect":"deny"},{"action":"shell","resource":"/*/host/*","effect":"deny"},{"action":"shell","resource":"bash *","effect":"deny"},{"action":"shell","resource":"/bin/bash *","effect":"deny"},{"action":"shell","resource":"sh *","effect":"deny"},{"action":"shell","resource":"/bin/sh *","effect":"deny"},{"action":"shell","resource":"dash *","effect":"deny"},{"action":"shell","resource":"/bin/dash *","effect":"deny"},{"action":"shell","resource":"zsh *","effect":"deny"},{"action":"shell","resource":"/bin/zsh *","effect":"deny"}]},"reviewer":{"description":"reviews a worker's change for bugs and regressions; read only","mode":"subagent","permissions":[{"action":"edit","resource":"*","effect":"deny"},{"action":"subagent","resource":"*","effect":"deny"},{"action":"shell","resource":"tests/*","effect":"deny"},{"action":"shell","resource":"./tests/*","effect":"deny"},{"action":"shell","resource":"/*/tests/*","effect":"deny"},{"action":"shell","resource":"host/*","effect":"deny"},{"action":"shell","resource":"./host/*","effect":"deny"},{"action":"shell","resource":"/*/host/*","effect":"deny"},{"action":"shell","resource":"bash *","effect":"deny"},{"action":"shell","resource":"/bin/bash *","effect":"deny"},{"action":"shell","resource":"sh *","effect":"deny"},{"action":"shell","resource":"/bin/sh *","effect":"deny"},{"action":"shell","resource":"dash *","effect":"deny"},{"action":"shell","resource":"/bin/dash *","effect":"deny"},{"action":"shell","resource":"zsh *","effect":"deny"},{"action":"shell","resource":"/bin/zsh *","effect":"deny"}]},"general":{},"explore":{}}}
JSON
shared = JSON.parse('{"instructions":["~/.agents/AGENTS.md","~/.agents/RULES.md","~/.agents/WATCHDOG.md"],"skills":["~/.agents/arkan/skills"],"mcp":{"servers":{"hark":{"type":"remote","url":"https://sidetone.page/mcp"},"sample":{"type":"local","command":["/resolved/bin/sample-mcp","mcp"]}}}}')

models = FixtureModels.new
config = OpenCodeAdapter.render(overlay, profiles, shared, models)
success_calls = models.calls.sort

delegation_spec = {
  'main' => [['orchestrator', 'allow'], ['explore', 'allow'], ['general', 'deny'], ['worker', 'deny']],
  'orchestrator' => [['worker', 'allow'], ['reviewer', 'allow'], ['explore', 'allow'], ['general', 'deny'], ['main', 'deny']],
  'worker' => [['orchestrator', 'deny'], ['explore', 'deny'], ['general', 'deny']],
  'reviewer' => [['worker', 'deny'], ['explore', 'deny'], ['general', 'deny']]
}
delegation = {}
delegation_spec.each do |agent, pairs|
  pairs.each do |target, _expected|
    delegation["#{agent}:#{target}"] = last_effect(config['agents'][agent]['permissions'], 'subagent', target)
  end
end

overlay_values = {
  'instructions' => ['x'],
  'skills' => ['x'],
  'mcp' => { 'servers' => {} },
  'agents' => {},
  'default_agent' => 'x',
  'model' => 'x/y',
  'providers' => {}
}
conflicts = {}
overlay_values.each do |key, value|
  bad = clone(overlay).merge(key => value)
  conflicts[key] = error_of { OpenCodeAdapter.render(bad, profiles, shared, FixtureModels.new) }
end

bad_profiles = clone(profiles)
bad_profiles['agents']['main']['model'] = 'x/y'
profile_model_conflict = error_of { OpenCodeAdapter.render(overlay, bad_profiles, shared, FixtureModels.new) }

unsupported_profiles = clone(profiles)
unsupported_profiles['agents']['title'] = {}
unsupported_profile = error_of { OpenCodeAdapter.render(overlay, unsupported_profiles, shared, FixtureModels.new) }

unused_profiles = clone(profiles)
unused_profiles['agents'].delete('explore')
unused_profile = error_of { OpenCodeAdapter.render(overlay, unused_profiles, shared, FixtureModels.new) }

disabled_profiles = clone(profiles)
disabled_profiles['agents']['general'] = { 'disabled' => true }
disabled_profile = error_of { OpenCodeAdapter.render(overlay, disabled_profiles, shared, FixtureModels.new) }

extra_profiles_key = clone(profiles).merge('effort' => 'medium')
unsupported_profiles_key = error_of { OpenCodeAdapter.render(overlay, extra_profiles_key, shared, FixtureModels.new) }

dream_absent = OpenCodeAdapter.dream_model_reference(Object.new)
dream_absent_route = OpenCodeAdapter.dream_model_reference(DreamModels.new(false, 'claude-agent/opus', 'medium'))
dream_default = OpenCodeAdapter.dream_model_reference(DreamModels.new(true, 'claude-agent/opus', 'medium'))
dream_no_effort = OpenCodeAdapter.dream_model_reference(DreamModels.new(true, 'claude-agent/opus', nil))
dream_unsupported = error_of { OpenCodeAdapter.dream_model_reference(DreamModels.new(true, 'anthropic/opus', 'medium')) }

local_provider_model = lambda do |local_fields|
  variant = OpenCodeAdapter.render(overlay, profiles, shared, LocalVariantModels.new(local_fields))
  variant.dig('providers', 'strata', 'models', 'qwen4-35b-a3b-ud-q8_k_xl') || {}
end

without_max_output_model = local_provider_model.call('max_output' => nil)
without_context_model = local_provider_model.call('context' => nil)
invalid_max_output_model = local_provider_model.call('max_output' => 0)
without_limits_model = local_provider_model.call('context' => nil, 'max_output' => nil)

stripped = config['agents'].each_with_object({}) do |(name, agent), out|
  out[name] = agent.reject { |key, _value| key == 'model' }
end
strata = config['providers']['strata']
provider_model = strata['models']['qwen4-35b-a3b-ud-q8_k_xl'] || {}

puts JSON.generate(
  'config' => config,
  'agent_names' => config['agents'].keys,
  'agent_keys' => config['agents'].each_with_object({}) { |(name, agent), out| out[name] = agent.keys.sort },
  'agent_models' => config['agents'].each_with_object({}) { |(name, agent), out| out[name] = agent['model'] },
  'profiles_preserved' => stripped == profiles['agents'],
  'permissions_preserved' => config['agents'].all? do |name, agent|
    fields = profiles['agents'][name]
    fields.key?('permissions') ? agent['permissions'] == fields['permissions'] : !agent.key?('permissions')
  end,
  'prompts_preserved' => config['agents']['main']['system'] == 'MAIN_PROMPT_PLACEHOLDER' &&
    config['agents']['orchestrator']['system'] == 'ORCHESTRATOR_PROMPT_PLACEHOLDER',
  'delegation' => delegation,
  'conflicts' => conflicts,
  'profile_model_conflict' => profile_model_conflict,
  'unsupported_profile' => unsupported_profile,
  'unused_profile' => unused_profile,
  'disabled_profile' => disabled_profile,
  'unsupported_profiles_key' => unsupported_profiles_key,
  'dream_absent' => dream_absent,
  'dream_absent_route' => dream_absent_route,
  'dream_default' => dream_default,
  'dream_no_effort' => dream_no_effort,
  'dream_unsupported' => dream_unsupported,
  'root_model' => config['model'],
  'root_matches_default' => config['model'] == config['agents'][profiles['default']]['model'],
  'default_agent' => config['default_agent'],
  'provider' => {
    'name' => strata['name'],
    'package' => strata['package'],
    'base_url' => strata.dig('settings', 'baseURL'),
    'api_key' => strata.dig('settings', 'apiKey'),
    'model_keys' => strata['models'].keys,
    'model_name' => provider_model['name'],
    'model_entry_keys' => provider_model.keys.sort,
    'context' => provider_model.dig('limit', 'context'),
    'max_output' => provider_model.dig('limit', 'output'),
    'input' => provider_model.dig('capabilities', 'input')
  },
  'provider_limits' => {
    'without_max_output' => without_max_output_model['limit'],
    'without_context' => without_context_model['limit'],
    'invalid_max_output' => invalid_max_output_model['limit'],
    'without_limits' => without_limits_model['limit'],
    'without_limits_keys' => without_limits_model.keys.sort
  },
  'provider_has_compat' => !strata.key?('compat') && !strata['settings'].key?('compat'),
  'shared' => {
    'instructions' => config['instructions'],
    'skills' => config['skills'],
    'mcp' => config['mcp']
  },
  'overlay_keys' => {
    'schema' => config['$schema'],
    'plugins' => config['plugins'],
    'experimental' => config['experimental']
  },
  'invented_aux' => %w[dream title summary compaction small_model].select do |key|
    config['agents'].key?(key) || config.key?(key)
  end,
  'models_calls' => success_calls
)
RUBY
  OA_RC=0
  out=$(/usr/bin/env -i /usr/bin/ruby "$driver" "$UG_REPO_ROOT" 2>&1) || OA_RC=$?
  assert_eq 0 "$OA_RC" "the opencode adapter driver exits 0 ($out)"
  assert_eq '["main","orchestrator","worker","reviewer","general","explore"]' \
    "$(jq -c '.agent_names' <<<"$out")" 'opencode emits all six profile overrides in order'
  assert_eq true "$(jq -r '.profiles_preserved' <<<"$out")" \
    'opencode preserves every profile field and omission minus model'
  assert_eq true "$(jq -r '.permissions_preserved' <<<"$out")" \
    'opencode preserves last-match permission rule order and omitted permissions'
  assert_eq true "$(jq -r '.prompts_preserved' <<<"$out")" \
    'opencode preserves profile prompts'
  assert_eq claude-agent/opus#medium "$(jq -r '.agent_models.main' <<<"$out")" \
    'opencode maps main to the preserved Claude assignment with effort'
  assert_eq openai/gpt-6.3-astra#medium "$(jq -r '.agent_models.orchestrator' <<<"$out")" \
    'opencode maps orchestrator to the preserved Astra assignment with effort'
  assert_eq opencode-go/deepseek-v4.1-flash#max "$(jq -r '.agent_models.worker' <<<"$out")" \
    'opencode maps worker to the preserved DeepSeek assignment with effort'
  assert_eq opencode-go/deepseek-v4.1-flash#max "$(jq -r '.agent_models.reviewer' <<<"$out")" \
    'opencode maps reviewer to the preserved DeepSeek assignment with effort'
  assert_eq opencode-go/deepseek-v4.1-flash#max "$(jq -r '.agent_models.general' <<<"$out")" \
    'opencode maps general to the preserved DeepSeek assignment with effort'
  assert_eq opencode-go/deepseek-v4.1-flash#high "$(jq -r '.agent_models.explore' <<<"$out")" \
    'opencode maps explore to the preserved DeepSeek assignment with effort'
  assert_eq '["model"]' "$(jq -c '.agent_keys.general' <<<"$out")" \
    'opencode leaves general as a model-only built-in override'
  assert_eq '["model"]' "$(jq -c '.agent_keys.explore' <<<"$out")" \
    'opencode leaves explore as a model-only built-in override'
  assert_eq '["mode","model","permissions","system"]' \
    "$(jq -c '.agent_keys.main' <<<"$out")" 'opencode adds only model to the main profile'
  assert_eq claude-agent/opus#medium "$(jq -r '.root_model' <<<"$out")" \
    'opencode root model uses the default profile selection with effort'
  assert_eq true "$(jq -r '.root_matches_default' <<<"$out")" \
    'opencode root model reuses the resolved default profile model'
  assert_eq main "$(jq -r '.default_agent' <<<"$out")" \
    'opencode sets default_agent from the profile default'
  assert_eq strata "$(jq -r '.provider.name' <<<"$out")" \
    'opencode names the Strata provider'
  assert_eq '@opencode/ai/providers/openai-compatible' "$(jq -r '.provider.package' <<<"$out")" \
    'opencode uses the openai-compatible provider package'
  assert_eq http://127.0.0.1:8081/v1 "$(jq -r '.provider.base_url' <<<"$out")" \
    'opencode maps the Strata baseUrl to native settings'
  assert_eq '{file:/Library/Underground/engine-key}' "$(jq -r '.provider.api_key' <<<"$out")" \
    'opencode matches the config-format engine key file reference'
  assert_eq '["qwen4-35b-a3b-ud-q8_k_xl"]' "$(jq -c '.provider.model_keys' <<<"$out")" \
    'opencode declares only the local Strata model in the provider'
  assert_eq qwen4-35b-a3b-ud-q8_k_xl "$(jq -r '.provider.model_name' <<<"$out")" \
    'opencode matches the config-format provider model name fallback'
  assert_eq '["limit","name"]' "$(jq -c '.provider.model_entry_keys' <<<"$out")" \
    'opencode matches config-format model metadata without extra native fields'
  assert_eq 1048576 "$(jq -r '.provider.context' <<<"$out")" \
    'opencode keeps the config-format provider model context'
  assert_eq 16384 "$(jq -r '.provider.max_output' <<<"$out")" \
    'opencode maps the local resolved max output to limit.output'
  assert_eq true "$(jq -r '.provider.input == null' <<<"$out")" \
    'opencode omits non-parity provider input metadata'
  assert_eq '{"context":1048576}' "$(jq -c '.provider_limits.without_max_output' <<<"$out")" \
    'opencode keeps context without inventing an output limit'
  assert_eq '{"output":16384}' "$(jq -c '.provider_limits.without_context' <<<"$out")" \
    'opencode emits output without inventing a context limit'
  assert_eq '{"context":1048576}' "$(jq -c '.provider_limits.invalid_max_output' <<<"$out")" \
    'opencode ignores a non-positive max output'
  assert_eq true "$(jq -r '.provider_limits.without_limits == null and (.provider_limits.without_limits_keys == ["name"])' <<<"$out")" \
    'opencode omits limit when neither local limit is supplied'
  assert_eq true "$(jq -r '.provider_has_compat' <<<"$out")" \
    'opencode does not copy raw provider compat into the native provider'
  assert_eq '[]' "$(jq -c '.invented_aux' <<<"$out")" \
    'opencode invents no dream, title, auxiliary agent or small_model'
  assert_eq '["explore","general","local","main","orchestrator","reviewer","worker"]' \
    "$(jq -c '.models_calls' <<<"$out")" 'opencode resolves every preserved assignment and local slot'
  assert_eq 'https://opencode.ai/config.json' "$(jq -r '.overlay_keys.schema' <<<"$out")" \
    'opencode preserves native overlay $schema'
  assert_eq opencode-mobile-notifications "$(jq -r '.overlay_keys.plugins[0]' <<<"$out")" \
    'opencode preserves native overlay plugins'
  assert_eq 2 "$(jq -r '.overlay_keys.experimental.subagent_depth' <<<"$out")" \
    'opencode preserves native overlay experimental keys'
  assert_eq '~/.agents/AGENTS.md,~/.agents/RULES.md,~/.agents/WATCHDOG.md' \
    "$(jq -r '.shared.instructions | join(",")' <<<"$out")" \
    'opencode uses the resolved shared instructions'
  assert_eq '~/.agents/arkan/skills' "$(jq -r '.shared.skills[0]' <<<"$out")" \
    'opencode uses the resolved shared skills'
  assert_eq 'https://sidetone.page/mcp' "$(jq -r '.shared.mcp.servers.hark.url' <<<"$out")" \
    'opencode keeps the shared remote MCP server'
  assert_eq /resolved/bin/sample-mcp "$(jq -r '.shared.mcp.servers.sample.command[0]' <<<"$out")" \
    'opencode keeps the resolved shared local MCP command'
  assert_eq '{"main:orchestrator":"allow","main:explore":"allow","main:general":"deny","main:worker":"deny","orchestrator:worker":"allow","orchestrator:reviewer":"allow","orchestrator:explore":"allow","orchestrator:general":"deny","orchestrator:main":"deny","worker:orchestrator":"deny","worker:explore":"deny","worker:general":"deny","reviewer:worker":"deny","reviewer:explore":"deny","reviewer:general":"deny"}' \
    "$(jq -c '.delegation' <<<"$out")" 'opencode delegation allows and denies the preserved targets including built-ins'
  assert_eq true "$(jq -r '(.conflicts | length) == 7 and ([.conflicts[] | contains("overlay ownership conflict")] | all)' <<<"$out")" \
    'opencode rejects every duplicate owned overlay key'
  assert_eq true "$(jq -r '.conflicts.model | contains("overlay ownership conflict: opencode overlay model")' <<<"$out")" \
    'opencode names the duplicate owned overlay key'
  assert_eq true "$(jq -r '.profile_model_conflict | contains("compiler-owned model")' <<<"$out")" \
    'opencode rejects a profile setting the compiler-owned model key'
  assert_eq true "$(jq -r '.unsupported_profile | contains("unsupported configured profile")' <<<"$out")" \
    'opencode rejects an unsupported configured profile'
  assert_eq true "$(jq -r '.unused_profile | contains("unused configured profile")' <<<"$out")" \
    'opencode rejects an unused configured profile route'
  assert_eq true "$(jq -r '.disabled_profile | contains("unused configured profile")' <<<"$out")" \
    'opencode rejects a disabled unused configured profile'
  assert_eq true "$(jq -r '.unsupported_profiles_key | contains("profiles has unsupported key")' <<<"$out")" \
    'opencode rejects unsupported profile configuration keys'
  assert_eq null "$(jq -r '.dream_absent' <<<"$out")" \
    'opencode dream model is nil without route_defined?'
  assert_eq null "$(jq -r '.dream_absent_route' <<<"$out")" \
    'opencode dream model is nil when the opencode dream route is absent'
  assert_eq claude-agent/opus#medium "$(jq -r '.dream_default' <<<"$out")" \
    'opencode dream model resolves the shared default with effort'
  assert_eq claude-agent/opus "$(jq -r '.dream_no_effort' <<<"$out")" \
    'opencode dream model omits the effort suffix when effort is nil'
  assert_eq true "$(jq -r '.dream_unsupported | contains("unsupported provider")' <<<"$out")" \
    'opencode dream model rejects unsupported providers'
}
