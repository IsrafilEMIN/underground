# shellcheck shell=bash

t_23_6() {
  ug_mktemp_dir
  local driver=$UG_TMPDIR/client_adapters_driver.rb out
  cat >"$driver" <<'RB' || fail 'cannot write the client adapters driver'
require 'json'
require File.join(ARGV[0], 'host/lib/client-adapters.rb')
require File.join(ARGV[0], 'host/lib/model-defaults.rb')

class FixtureModels
  attr_reader :notices

  def initialize(kind = :normal)
    @kind = kind
    @notices = ['notice: fallback used']
  end

  def strata
    raise 'strata should not be read for native routes' if @kind == :native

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

  def slots(harness)
    case harness
    when 'omp'
      case @kind
      when :no_main then %w[slow]
      when :native then %w[main slow advisor plan]
      when :mixed then %w[main]
      else %w[main slow advisor plan task smol commit tiny memory vision web dream]
      end
    when 'claude'
      %w[main]
    else
      []
    end
  end

  def strata_efforts
    raise 'strata efforts should not be read for native routes' if @kind == :native
    return %w[low xhigh] if @kind == :mixed

    %w[low medium xhigh]
  end

  def resolve(harness, slot)
    case harness
    when 'omp'
      case @kind
      when :alternate
        return resolved('strata/other-model', 'low', 131072, 8192, ['text'], [])
      when :native
        case slot
        when 'main'
          fallback = [resolved('openai/gpt-5', 'high', nil, nil, nil, [])]
          return resolved('claude-agent/opus', 'medium', nil, nil, ['text'], fallback)
        when 'slow'
          return resolved('opencode-go/deepseek-v4.1-flash', 'high', nil, nil, nil, [])
        when 'advisor'
          return resolved('anthropic/claude-sonnet', 'low', nil, nil, nil, [])
        when 'plan'
          return resolved('openai-codex/gpt-5-codex', 'medium', nil, nil, nil, [])
        end
      when :mixed
        fallback = [resolved('strata/qwen-mixed', 'xhigh', 262144, 16384, ['text'], [])]
        return resolved('claude-agent/opus', 'medium', nil, nil, ['text'], fallback)
      when :bad_provider
        return resolved('other/opus', 'medium', nil, nil, nil, [])
      when :missing_provider
        return resolved('opus', 'medium', nil, nil, nil, [])
      end
      fallback = slot == 'main' ? [resolved('strata/qwen-fallback', 'xhigh', 1048576, 16384, ['text'], [])] : []
      resolved('strata/qwen4-35b-a3b-ud-q8_k_xl', 'xhigh', 1048576, 16384, ['text'], fallback)
    when 'claude'
      if @kind == :alternate
        return resolved('claude-agent/sonnet', 'high', 200000, nil, %w[text image], [])
      end
      resolved('claude-agent/opus', 'medium', 200000, nil, %w[text image], [])
    else
      raise "unknown harness #{harness}"
    end
  end

  private

  def resolved(model, effort, context, max_output, input, fallback)
    {
      'model' => model,
      'effort' => effort,
      'context' => context,
      'max_output' => max_output,
      'input' => input,
      'fallback' => fallback
    }
  end
end

def caught
  yield
rescue StandardError => error
  "#{error.class}: #{error.message}"
end

shared = {
  'instructions' => ['~/.agents/AGENTS.md', '~/.agents/RULES.md', '~/.agents/WATCHDOG.md'],
  'skills' => ['~/.agents/arkan/skills'],
  'mcp' => {
    'servers' => {
      'hark' => { 'transport' => 'http', 'url' => 'https://sidetone.page/mcp' },
      'sample' => { 'transport' => 'stdio', 'command' => 'sample-mcp', 'args' => ['mcp'] }
    }
  }
}
omp_overlay = {
  'theme' => { 'dark' => 'dark-poimandres' },
  'retry' => { 'maxRetries' => 2 },
  'auth' => { 'login' => 'existing' }
}
claude_overlay = { 'permissions' => { 'deny' => ['Bash(rm *)'] } }

models = FixtureModels.new
omp = ClientAdapters.omp(omp_overlay, shared, models)
claude = ClientAdapters.claude(claude_overlay, shared, models)
models_notices = models.notices.dup
unrecognized_models = FixtureModels.new
ClientAdapters.omp({}, shared.merge('instructions' => shared['instructions'] + ['~/.agents/EXTRA.md']), unrecognized_models)
unrecognized_omp_notices = unrecognized_models.notices.dup
safe_env = {
  'HOME' => '/home/agent',
  'PATH' => '/usr/bin:/bin',
  'EDITOR' => 'vi',
  'LANG' => 'C',
  'LC_ALL' => 'C',
  'TERM' => 'xterm-256color',
  'TZ' => 'UTC',
  'GIT_PAGER' => 'cat',
  'XDG_CACHE_HOME' => '/tmp/cache'
}
safe_env_settings = ClientAdapters.claude({ 'env' => safe_env }, shared, FixtureModels.new)
blocked_env_keys = %w[
  ANTHROPIC_BASE_URL anthropic_base_url ANTHROPIC_CUSTOM_HEADERS anthropic_custom_headers
  ANTHROPIC_API_KEY anthropic_api_key ANTHROPIC_DEFAULT_OPUS_MODEL anthropic_default_opus_model
  ANTHROPIC_DEFAULT_SONNET_MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL ANTHROPIC_MODEL anthropic_model
  ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN claude_code_oauth_token
  CLAUDE_CODE_SUBAGENT_MODEL claude_code_subagent_model CLAUDE_MODEL_OVERRIDE
  claude_model_override CLAUDE_CONFIG_DIR HTTP_PROXY http_proxy HTTPS_PROXY https_proxy
  ALL_PROXY all_proxy NO_PROXY no_proxy OPENAI_API_KEY openai_api_key openai_base_url
  CUSTOM_KEY MY_AUTH_TOKEN MY_SECRET DB_PASS CUSTOM_OAUTH_TOKEN SOME_APIKEY CUSTOM_BASE_URL
  custom_base_url SOME_ENDPOINT some_endpoint RELAY_HOST relay_host CUSTOM_HEADERS PRIVATE_KEY
]
blocked_env = {}
blocked_env_keys.each do |key|
  blocked_env[key] = caught { ClientAdapters.claude({ 'env' => { key => 'x' } }, shared, FixtureModels.new) }
end

conflicts = {
  'omp_model_roles' => caught { ClientAdapters.omp({ 'modelRoles' => { 'default' => 'x' } }, shared, models) },
  'omp_fallback_chains' => caught { ClientAdapters.omp({ 'retry' => { 'fallbackChains' => {} } }, shared, models) },
  'omp_guard' => caught { ClientAdapters.omp({ 'guard' => { 'enabled' => true } }, shared, models) },
  'claude_settings_model' => caught { ClientAdapters.claude({ 'model' => 'x' }, shared, models) },
  'claude_base_url' => caught { ClientAdapters.claude({ 'env' => { 'ANTHROPIC_BASE_URL' => 'http://relay.invalid' } }, shared, models) }
}
empty_overlay_ok = caught do
  ClientAdapters.omp({}, {}, FixtureModels.new)
  ClientAdapters.claude({}, {}, FixtureModels.new)
  'ok'
end
missing_main_error = caught { ClientAdapters.omp({}, {}, FixtureModels.new(:no_main)) }

alternate = FixtureModels.new(:alternate)
alt_claude = ClientAdapters.claude({}, {}, alternate)
alt_omp = ClientAdapters.omp({}, {}, alternate)
native_omp = ClientAdapters.omp({}, {}, FixtureModels.new(:native))
mixed_omp = ClientAdapters.omp({}, {}, FixtureModels.new(:mixed))
bad_provider_error = caught { ClientAdapters.omp({}, {}, FixtureModels.new(:bad_provider)) }
missing_provider_error = caught { ClientAdapters.omp({}, {}, FixtureModels.new(:missing_provider)) }

md_doc = {
  'schema' => 2,
  'providers' => { 'strata' => FixtureModels.new.strata },
  'catalog' => {
    'strata/current' => { 'efforts' => %w[low medium high xhigh] },
    'claude-agent/opus' => { 'efforts' => %w[low medium high xhigh max] }
  },
  'defaults' => {
    'main' => { 'model' => 'strata/current', 'effort' => 'high', 'fallback' => [] }
  },
  'exceptions' => {
    'omp' => {
      'main' => {
        'model' => 'strata/current',
        'effort' => 'xhigh',
        'fallback' => [{ 'model' => 'strata/current', 'effort' => 'medium' }],
        'reason' => 'omp primary'
      }
    },
    'claude' => {
      'main' => {
        'model' => 'claude-agent/opus',
        'effort' => 'medium',
        'fallback' => [],
        'reason' => 'claude primary'
      }
    }
  }
}
md_engine = {
  'version' => 1,
  'providers' => {
    'strata' => {
      'baseUrl' => 'http://127.0.0.1:8081/v1',
      'model' => 'qwen4-35b-a3b-ud-q8_k_xl',
      'context' => 1048576,
      'maxOutput' => 16384,
      'input' => ['text']
    }
  }
}
int_shared = {
  'instructions' => ['~/.agents/AGENTS.md'],
  'skills' => ['~/.agents/skills'],
  'mcp' => {
    'servers' => {
      'hark' => { 'type' => 'remote', 'url' => 'https://sidetone.page/mcp' },
      'sample' => { 'type' => 'local', 'command' => ['sample-mcp', 'mcp'] }
    }
  }
}
md = ModelDefaults.new(md_doc, md_engine)
int_omp = ClientAdapters.omp({}, int_shared, md)
int_claude = ClientAdapters.claude({}, int_shared, md)
claude_resolution = md.resolve('claude', 'main')

puts JSON.generate(
  'omp_files' => omp.keys.sort,
  'omp_config' => omp['config.yml'],
  'omp_models' => omp['models.yml'],
  'omp_mcp' => omp['mcp.json'],
  'models_notices' => models_notices,
  'unrecognized_omp_notices' => unrecognized_omp_notices,
  'claude_settings' => claude,
  'safe_env_settings' => safe_env_settings,
  'blocked_env' => blocked_env,
  'conflicts' => conflicts,
  'empty_overlay_ok' => empty_overlay_ok,
  'missing_main_error' => missing_main_error,
  'alt_claude' => alt_claude,
  'alt_omp_config' => alt_omp['config.yml'],
  'native_omp_config' => native_omp['config.yml'],
  'native_omp_models' => native_omp['models.yml'],
  'mixed_omp_config' => mixed_omp['config.yml'],
  'mixed_omp_models' => mixed_omp['models.yml'],
  'bad_provider_error' => bad_provider_error,
  'missing_provider_error' => missing_provider_error,
  'integration' => {
    'omp_config' => int_omp['config.yml'],
    'omp_models' => int_omp['models.yml'],
    'omp_mcp' => int_omp['mcp.json'],
    'claude_settings' => int_claude,
    'claude_resolution' => claude_resolution,
    'notices' => md.notices.dup
  }
)
RB
  CA_RC=0
  out=$(/usr/bin/env -i /usr/bin/ruby "$driver" "$UG_REPO_ROOT" 2>&1) || CA_RC=$?
  assert_eq 0 "$CA_RC" "the client adapters driver exits 0 ($out)"

  assert_eq 'config.yml mcp.json models.yml' \
    "$(jq -r '.omp_files | join(" ")' <<<"$out")" 'omp returns the three native files'
  assert_eq dark-poimandres "$(jq -r '.omp_config.theme.dark' <<<"$out")" \
    'omp keeps native overlay keys'
  assert_eq 2 "$(jq -r '.omp_config.retry.maxRetries' <<<"$out")" \
    'omp keeps non-owned retry keys'
  assert_eq existing "$(jq -r '.omp_config.auth.login' <<<"$out")" \
    'omp preserves existing auth config'
  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh \
    "$(jq -r '.omp_config.modelRoles.default' <<<"$out")" \
    'omp maps main to the primary model role with its resolved effort'
  assert_eq 12 "$(jq -r '[.omp_config.modelRoles[] | select(endswith(":xhigh"))] | length' <<<"$out")" \
    'omp emits every resolved exception slot at xhigh'
  assert_eq 'advisor,commit,default,dream,memory,plan,slow,smol,task,tiny,vision,web' \
    "$(jq -r '.omp_config.modelRoles | keys | sort | join(",")' <<<"$out")" \
    'omp emits the native role keys'
  assert_eq true "$(jq -r '(.omp_config.retry.fallbackChains | keys | sort) == (.omp_config.modelRoles | keys | sort)' <<<"$out")" \
    'omp fallback chains cover exactly the model roles'
  assert_eq '["strata/qwen-fallback:xhigh"]' \
    "$(jq -c '.omp_config.retry.fallbackChains.default' <<<"$out")" \
    'omp emits ordered native fallback chains'
  assert_eq '[]' "$(jq -c '.omp_config.retry.fallbackChains.slow' <<<"$out")" \
    'omp emits an explicit empty fallback chain when none is resolved'
  assert_eq '~/.agents/arkan/skills' \
    "$(jq -r '.omp_config.skills.customDirectories[0]' <<<"$out")" \
    'omp resolves shared skills to native customDirectories'
  assert_eq false "$(jq -r '.omp_config | has("instructions")' <<<"$out")" \
    'omp does not leave the OpenCode instructions shape in config.yml'
  assert_eq 'http://127.0.0.1:8081/v1' \
    "$(jq -r '.omp_models.providers.strata.baseUrl' <<<"$out")" \
    'omp models.yml uses the raw Strata baseUrl'
  assert_eq STRATA_API_KEY "$(jq -r '.omp_models.providers.strata.apiKey' <<<"$out")" \
    'omp models.yml keeps the Strata env key name'
  assert_eq openai-completions "$(jq -r '.omp_models.providers.strata.api' <<<"$out")" \
    'omp models.yml keeps the Strata api'
  assert_eq false "$(jq -r '.omp_models | has("default")' <<<"$out")" \
    'omp models.yml has no hardcoded default model'
  assert_eq 'qwen-fallback,qwen4-35b-a3b-ud-q8_k_xl' \
    "$(jq -r '.omp_models.providers.strata.models | map(.id) | sort | join(",")' <<<"$out")" \
    'omp models.yml declares primary and fallback models'
  assert_eq true "$(jq -r '.omp_models.providers.strata | has("compat") | not' <<<"$out")" \
    'omp models.yml moves provider compat off the provider'
  assert_eq true "$(jq -r '.omp_models.providers.strata.models[] | select(.id == "qwen4-35b-a3b-ud-q8_k_xl") | .compat.thinkingFormat == "qwen-chat-template" and .compat.qwenTemplateReasoningEffort == true' <<<"$out")" \
    'omp models.yml attaches compat to each model'
  assert_eq '1048576:16384:text' \
    "$(jq -r '.omp_models.providers.strata.models[] | select(.id == "qwen4-35b-a3b-ud-q8_k_xl") | [.contextWindow, .maxTokens, .input[0]] | join(":")' <<<"$out")" \
    'omp models.yml compiles resolved capability metadata'
  assert_eq true "$(jq -r '.omp_models.providers.strata.models[] | select(.id == "qwen4-35b-a3b-ud-q8_k_xl") | .reasoning' <<<"$out")" \
    'omp models.yml preserves Strata reasoning metadata'
  assert_eq 'effort:low,medium,xhigh:xhigh:false' \
    "$(jq -r '.omp_models.providers.strata.models[] | select(.id == "qwen4-35b-a3b-ud-q8_k_xl") | [.thinking.mode, (.thinking.efforts | join(",")), .thinking.defaultLevel, (.thinking.requiresEffort | tostring)] | join(":")' <<<"$out")" \
    'omp models.yml preserves Strata thinking metadata from catalog efforts and selected effort'
  assert_eq true "$(jq -r '.omp_models.providers.strata.models[] | select(.id == "qwen-fallback") | .reasoning and .thinking.defaultLevel == "xhigh" and .compat.thinkingFormat == "qwen-chat-template"' <<<"$out")" \
    'omp models.yml emits required metadata for fallback models too'
  assert_eq true "$(jq -r '[.omp_config.modelRoles[] | test("^strata/[^:#]+:(off|minimal|low|medium|high|xhigh|max)$")] | all' <<<"$out")" \
    'omp model roles use pinned colon selector syntax'
  assert_eq true "$(jq -r '.omp_mcp.mcpServers.hark.type == "http" and .omp_mcp.mcpServers.hark.url == "https://sidetone.page/mcp"' <<<"$out")" \
    'omp mcp.json maps the remote server natively'
  assert_eq 'stdio:sample-mcp:mcp' \
    "$(jq -r '.omp_mcp.mcpServers.sample | [.type, .command, .args[0]] | join(":")' <<<"$out")" \
    'omp mcp.json maps the stdio server natively'
  assert_eq false "$(jq -r '.omp_mcp | has("mcp")' <<<"$out")" \
    'omp mcp.json does not keep the OpenCode mcp shape'
  assert_eq true "$(jq -r '.models_notices | join(";") | contains("notice: fallback used") and contains("unsupported shared.instructions for claude") and contains("unsupported shared.skills for claude") and contains("unsupported shared.mcp for claude")' <<<"$out")" \
    'unsupported shared shapes append to models notices without clearing existing notices'
  assert_eq false "$(jq -r '.models_notices | index("unsupported shared.instructions for omp") != null' <<<"$out")" \
    'supported shared instruction paths add no omp unsupported notice'
  assert_eq true "$(jq -r '.unrecognized_omp_notices | join(";") | contains("notice: fallback used") and contains("unsupported shared.instructions for omp")' <<<"$out")" \
    'an unrecognized shared instruction path preserves the omp unsupported notice'

  assert_eq opus "$(jq -r '.claude_settings.model' <<<"$out")" \
    'claude settings maps main to the primary model'
  assert_eq medium "$(jq -r '.claude_settings.effortLevel' <<<"$out")" \
    'claude settings emits the resolved effort'
  assert_eq 'Bash(rm *)' "$(jq -r '.claude_settings.permissions.deny[0]' <<<"$out")" \
    'claude settings keeps native overlay keys'
  assert_eq 'effortLevel,model,permissions' \
    "$(jq -r '.claude_settings | keys | sort | join(",")' <<<"$out")" \
    'claude settings leaves unsupported shared shapes and session state out'
  assert_eq '/home/agent:vi:cat' \
    "$(jq -r '.safe_env_settings.env | [.HOME, .EDITOR, .GIT_PAGER] | join(":")' <<<"$out")" \
    'claude settings preserve safe shell environment keys'
  assert_eq '' \
    "$(jq -r '.blocked_env | to_entries[] | select(.value | contains("overlay ownership conflict") | not) | .key' <<<"$out")" \
    'claude rejects every forbidden environment name with an ownership conflict'
  assert_eq true \
    "$(jq -r '.blocked_env | to_entries | map(.value | contains("forbidden on the unmodified CLI route")) | all' <<<"$out")" \
    'claude forbidden environment errors name the unmodified CLI route'
  assert_eq true "$(jq -r '.blocked_env["ANTHROPIC_CUSTOM_HEADERS"] | contains("env.ANTHROPIC_CUSTOM_HEADERS")' <<<"$out")" \
    'claude forbidden environment error names custom headers'
  assert_eq true "$(jq -r '.blocked_env["claude_code_subagent_model"] | contains("env.claude_code_subagent_model")' <<<"$out")" \
    'claude forbidden environment error preserves lowercase variant names'
  assert_eq true "$(jq -r '.blocked_env["HTTP_PROXY"] | contains("env.HTTP_PROXY")' <<<"$out")" \
    'claude forbidden environment error names proxy variables'

  assert_eq true "$(jq -r '.conflicts | to_entries | map(.value | contains("overlay ownership conflict")) | all' <<<"$out")" \
    'owned overlay keys are rejected with an ownership conflict'
  assert_eq true "$(jq -r '.conflicts.omp_model_roles | contains("modelRoles")' <<<"$out")" \
    'omp conflict names the owned modelRoles path'
  assert_eq true "$(jq -r '.conflicts.omp_guard | contains("guard")' <<<"$out")" \
    'omp conflict preserves the host guard reservation'
  assert_eq true "$(jq -r '.conflicts.claude_base_url | contains("ANTHROPIC_BASE_URL")' <<<"$out")" \
    'claude conflict rejects relay base URLs'
  assert_eq ok "$(jq -r '.empty_overlay_ok' <<<"$out")" \
    'empty native overlays compile without conflicts'
  assert_eq true "$(jq -r '.missing_main_error | contains("omp main slot is required")' <<<"$out")" \
    'omp requires the main slot'
  assert_eq sonnet "$(jq -r '.alt_claude.model' <<<"$out")" \
    'claude uses the resolved model instead of a hardcoded default'
  assert_eq high "$(jq -r '.alt_claude.effortLevel' <<<"$out")" \
    'claude uses the resolved effort instead of a hardcoded default'
  assert_eq strata/other-model:low "$(jq -r '.alt_omp_config.modelRoles.default' <<<"$out")" \
    'omp uses the resolved model and effort instead of hardcoded defaults'

  assert_eq 'claude-agent/opus:medium' \
    "$(jq -r '.native_omp_config.modelRoles.default' <<<"$out")" \
    'omp accepts native claude-agent providers with colon selectors'
  assert_eq 'opencode-go/deepseek-v4.1-flash:high' \
    "$(jq -r '.native_omp_config.modelRoles.slow' <<<"$out")" \
    'omp accepts native opencode-go providers with colon selectors'
  assert_eq 'anthropic/claude-sonnet:low' \
    "$(jq -r '.native_omp_config.modelRoles.advisor' <<<"$out")" \
    'omp accepts native anthropic providers with colon selectors'
  assert_eq 'openai-codex/gpt-5-codex:medium' \
    "$(jq -r '.native_omp_config.modelRoles.plan' <<<"$out")" \
    'omp accepts native openai-codex providers with colon selectors'
  assert_eq '["openai/gpt-5:high"]' \
    "$(jq -c '.native_omp_config.retry.fallbackChains.default' <<<"$out")" \
    'omp keeps native provider fallback selectors'
  assert_eq 0 "$(jq -r '.native_omp_models.providers | length' <<<"$out")" \
    'omp emits no bogus models.yml provider for native routes'
  assert_eq false "$(jq -r '.native_omp_models.providers | has("strata")' <<<"$out")" \
    'omp does not inject native routes under strata'
  assert_eq true \
    "$(jq -r '[.native_omp_config.modelRoles[] | test("^[^/:#]+/[^:#]+:(off|minimal|low|medium|high|xhigh|max)$")] | all' <<<"$out")" \
    'omp native model roles use pinned colon selector syntax'
  assert_eq 'claude-agent/opus:medium' \
    "$(jq -r '.mixed_omp_config.modelRoles.default' <<<"$out")" \
    'omp accepts a native main without requiring a strata effort'
  assert_eq '["strata/qwen-mixed:xhigh"]' \
    "$(jq -c '.mixed_omp_config.retry.fallbackChains.default' <<<"$out")" \
    'omp keeps a strata fallback selector beside a native main'
  assert_eq 'strata' \
    "$(jq -r '.mixed_omp_models.providers | keys | join(",")' <<<"$out")" \
    'omp models.yml includes only the strata provider'
  assert_eq 'qwen-mixed' \
    "$(jq -r '.mixed_omp_models.providers.strata.models | map(.id) | join(",")' <<<"$out")" \
    'omp models.yml includes only strata-routed models'
  assert_eq true \
    "$(jq -r '.mixed_omp_models.providers.strata.models[0] | .reasoning and .thinking.defaultLevel == "xhigh" and (.thinking.efforts | join(",")) == "low,xhigh" and .thinking.requiresEffort == false and .compat.thinkingFormat == "qwen-chat-template"' <<<"$out")" \
    'omp strata model metadata uses its own fallback effort and catalog efforts'
  assert_eq true "$(jq -r '.bad_provider_error | contains("unsupported route for omp/main: other")' <<<"$out")" \
    'omp rejects providers outside the allowed harness set'
  assert_eq true \
    "$(jq -r '.missing_provider_error | contains("invalid model for omp/main: expected provider/model")' <<<"$out")" \
    'omp rejects missing provider-qualified models'

  assert_eq strata/qwen4-35b-a3b-ud-q8_k_xl:xhigh \
    "$(jq -r '.integration.omp_config.modelRoles.default' <<<"$out")" \
    'integration omp maps the primary model-defaults slot'
  assert_eq '["strata/qwen4-35b-a3b-ud-q8_k_xl:medium"]' \
    "$(jq -c '.integration.omp_config.retry.fallbackChains.default' <<<"$out")" \
    'integration omp carries the resolved runtime fallback chain'
  assert_eq true "$(jq -r '.integration.omp_models.providers.strata | has("compat") | not' <<<"$out")" \
    'integration omp moves provider compat to models'
  assert_eq true "$(jq -r '.integration.omp_models.providers.strata.models[] | select(.id == "qwen4-35b-a3b-ud-q8_k_xl") | .reasoning and .thinking.mode == "effort" and (.thinking.efforts | join(",")) == "low,medium,high,xhigh" and .thinking.defaultLevel == "xhigh" and .thinking.requiresEffort == false and .compat.thinkingFormat == "qwen-chat-template"' <<<"$out")" \
    'integration omp preserves model reasoning, thinking and compat metadata'
  assert_eq '~/.agents/arkan/skills' \
    "$(jq -r '.omp_config.skills.customDirectories[0]' <<<"$out")" \
    'shared arkan skill directory is preserved'
  assert_eq 'https://sidetone.page/mcp' \
    "$(jq -r '.integration.omp_mcp.mcpServers.hark.url' <<<"$out")" \
    'integration omp resolves OpenCode remote MCP shape'
  assert_eq 'sample-mcp:mcp' \
    "$(jq -r '.integration.omp_mcp.mcpServers.sample | [.command, .args[0]] | join(":")' <<<"$out")" \
    'integration omp resolves OpenCode local MCP shape'
  assert_eq opus "$(jq -r '.integration.claude_settings.model' <<<"$out")" \
    'integration claude uses the resolved primary model'
  assert_eq medium "$(jq -r '.integration.claude_settings.effortLevel' <<<"$out")" \
    'integration claude uses the resolved effort'
  assert_eq 'effortLevel,model' \
    "$(jq -r '.integration.claude_settings | keys | sort | join(",")' <<<"$out")" \
    'integration claude settings contain only native model fields'
  assert_eq null "$(jq -r '.integration.claude_resolution.context' <<<"$out")" \
    'integration claude context stays owned by the native CLI'
  assert_eq null "$(jq -r '.integration.claude_resolution.max_output' <<<"$out")" \
    'integration claude max output stays owned by the native CLI'
  assert_eq true "$(jq -r '.integration.notices | join(";") | (contains("unsupported shared.instructions for omp") | not) and contains("unsupported shared.instructions for claude") and contains("unsupported shared.skills for claude") and contains("unsupported shared.mcp for claude")' <<<"$out")" \
    'integration suppresses the omp notice for supported shared paths and keeps claude notices'
}
