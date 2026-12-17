hp_setup() {
  ug_mktemp_dir
  HP_HOME=$UG_TMPDIR/home
  HP_HERMES=$HP_HOME/.hermes
  HP_MANAGED=$UG_TMPDIR/managed
  HP_PROFILES=$HP_HERMES/profiles
  HP_LIBS=$UG_TMPDIR/libs
  HP_DRIVER=$UG_TMPDIR/driver.py
  mkdir -p "$HP_HOME" "$HP_HERMES" "$HP_MANAGED" "$HP_LIBS" || fail 'cannot make the hermes policy fixture'
  cat >"$HP_LIBS/hermes_yaml.py" <<'PY'
import json
import subprocess


def safe_load(text):
    proc = subprocess.run(
        ["/usr/bin/ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"],
        input=text,
        text=True,
        capture_output=True,
    )
    if proc.returncode != 0:
        raise ValueError("invalid yaml")
    return json.loads(proc.stdout)
PY
  cat >"$HP_LIBS/dotenv.py" <<'PY'
def dotenv_values(path):
    values = {}
    with open(path, encoding="utf-8-sig") as handle:
        for raw in handle:
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            if line.startswith("export "):
                line = line[7:].lstrip()
            if "=" not in line:
                continue
            key, value = line.split("=", 1)
            key = key.strip()
            value = value.strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
                value = value[1:-1]
            elif " #" in value:
                value = value.split(" #", 1)[0].strip()
            values[key] = value
    return values
PY
  cat >"$HP_DRIVER" <<'PY'
import importlib.util
import os
import sys

repo, mode, args = sys.argv[1], sys.argv[2], sys.argv[3:]
spec = importlib.util.spec_from_file_location("underground_hermes", os.path.join(repo, "host/agent/hermes/underground_hermes.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
if mode == "block-yaml":
    sys.modules["hermes_yaml"] = None
    mod.check_policy()
elif mode == "block-dotenv":
    sys.modules["dotenv"] = None
    mod.check_policy()
elif mode == "check-no-managed":
    os.environ.pop("HERMES_MANAGED_DIR", None)
    mod.check_policy()
elif mode == "check":
    mod.check_policy()
elif mode == "configure":
    mod.configure(args)
else:
    raise SystemExit(2)
PY
  HP_ENV=
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$HP_MANAGED/config.yaml" ROOT=/Library/Underground ||
    fail 'cannot render the managed hermes config'
}
hp_run() {
  local mode=$1 extra=${HP_ENV:-}
  shift
  HP_RC=0
  HP_OUT=$(env -i PATH=/usr/bin:/bin HOME="$HP_HOME" HERMES_HOME="$HP_HERMES" HERMES_MANAGED_DIR="$HP_MANAGED" PYTHONPATH="$HP_LIBS" PYTHONDONTWRITEBYTECODE=1 $extra /usr/bin/python3 "$HP_DRIVER" "$UG_REPO_ROOT" "$mode" "$@" 2>"$UG_TMPDIR/err") || HP_RC=$?
  HP_ERR=$(cat "$UG_TMPDIR/err")
}
hp_write_user_config() {
  printf '%s\n' "$1" >"$HP_HERMES/config.yaml" || fail 'cannot write the user hermes config'
}
hp_write_managed_config() {
  printf '%s\n' "$1" >"$HP_MANAGED/config.yaml" || fail 'cannot write the managed hermes config'
}
hp_write_profile_config() {
  mkdir -p "$HP_PROFILES/$1" || fail 'cannot make the hermes profile'
  printf '%s\n' "$2" >"$HP_PROFILES/$1/config.yaml" || fail 'cannot write the profile hermes config'
}
hp_provider_reject() {
  hp_write_user_config "$1"
  hp_run check
  assert_eq 1 "$HP_RC" "$2"
  assert_contains 'claude-agent' "$HP_ERR" "$2 names claude-agent"
  [[ $HP_ERR != *"$3"* ]] || fail "$2 leaked the configured provider"
}

t_21_1() {
  hp_setup
  assert_contains $'model:\n  provider: claude-agent' "$(cat "$HP_MANAGED/config.yaml")" \
    'the managed hermes config pins model.provider claude-agent'
  assert_contains $'auth:\n  adopt_external_logins: false' "$(cat "$HP_MANAGED/config.yaml")" \
    'the managed hermes config pins auth.adopt_external_logins false'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts the managed config without a user config'
  assert_eq '' "$HP_OUT" 'check_policy is silent on success'
  assert_eq '' "$HP_ERR" 'check_policy writes no stderr on success'

  hp_write_user_config $'model:\n  provider: claude-agent\n  default: opus'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a user config using claude-agent'
  assert_eq '' "$HP_ERR" 'check_policy is silent with a user config and managed pins'

  hp_write_managed_config $'auth:\n  adopt_external_logins: "false"'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects string false in the managed config'
  assert_contains 'literal boolean false' "$HP_ERR" 'string false is rejected as non-literal'
  assert_contains 'auth.adopt_external_logins: false' "$HP_ERR" 'string false names the required setting'

  hp_write_managed_config $'auth:\n  adopt_external_logins: true'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects true in the managed config'
  assert_contains 'auth.adopt_external_logins: false' "$HP_ERR" 'managed true names the required setting'

  hp_write_managed_config $'model:\n  provider: claude-agent'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a managed config missing auth.adopt_external_logins false'
  assert_contains 'auth.adopt_external_logins: false' "$HP_ERR" 'missing managed setting names the required setting'

  hp_write_managed_config $'auth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a managed config missing model.provider claude-agent'
  assert_contains 'model.provider: claude-agent' "$HP_ERR" 'missing managed provider pin names claude-agent'

  hp_write_managed_config $'model:\n  provider: claude-agent\nauth:\n  adopt_external_logins: false'
  hp_write_user_config $'model:\n  provider: claude-agent\nauth:\n  adopt_external_logins: true'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a user config setting auth.adopt_external_logins true'
  assert_contains 'literal boolean false' "$HP_ERR" 'the user override violation is named'

  hp_write_user_config $'model:\n  provider: claude-agent\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts literal false in both configs'

  hp_provider_reject $'model:\n  provider: RAW-ROOT-PROVIDER-MARKER' 'check_policy rejects a root config provider other than claude-agent' RAW-ROOT-PROVIDER-MARKER
  hp_provider_reject $'model: openai/RAW-MODEL-STRING-MARKER' 'check_policy rejects a model string provider prefix' RAW-MODEL-STRING-MARKER
  hp_provider_reject $'model:\n  provider: null' 'check_policy rejects a null model provider' null
  hp_provider_reject $'providers:\n  RAW-PROVIDERS-MARKER:\n    base_url: http://relay.invalid' 'check_policy rejects a non-claude-agent providers entry' RAW-PROVIDERS-MARKER
  hp_provider_reject $'fallback:\n  provider: RAW-FALLBACK-MARKER' 'check_policy rejects a fallback provider override' RAW-FALLBACK-MARKER
  hp_provider_reject $'auxiliary:\n  vision:\n    provider: RAW-AUXILIARY-MARKER' 'check_policy rejects an auxiliary provider override' RAW-AUXILIARY-MARKER
  hp_provider_reject $'compression:\n  provider: RAW-COMPRESSION-MARKER' 'check_policy rejects a compression provider override' RAW-COMPRESSION-MARKER
  hp_provider_reject $'delegation:\n  provider: RAW-DELEGATION-MARKER' 'check_policy rejects a delegation provider override' RAW-DELEGATION-MARKER

  rm -f "$HP_HERMES/config.yaml"
  mkdir -p "$HP_PROFILES/work" || fail 'cannot make the work profile'
  printf 'work\n' >"$HP_HERMES/active_profile" || fail 'cannot write the sticky active profile'
  printf 'model:\n  provider: RAW-PROFILE-PROVIDER-MARKER\n' >"$HP_PROFILES/work/config.yaml" ||
    fail 'cannot write the profile provider config'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a sticky active profile provider other than claude-agent'
  assert_contains 'claude-agent' "$HP_ERR" 'the rejected profile provider names claude-agent'
  assert_contains 'profiles/work/config.yaml' "$HP_ERR" 'the profile config path is named'
  [[ $HP_ERR != *RAW-PROFILE-PROVIDER-MARKER* ]] || fail 'the profile provider error leaked the configured provider'
  rm -f "$HP_PROFILES/work/config.yaml" "$HP_HERMES/active_profile"

  hp_write_profile_config work $'model:\n  provider: claude-agent\n  default: opus\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a profile config using claude-agent'
  rm -f "$HP_PROFILES/work/config.yaml"

  rm -f "$HP_MANAGED/config.yaml" "$HP_HERMES/config.yaml"
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy fails closed when the managed config is missing'
  assert_contains 'managed config' "$HP_ERR" 'missing managed config is named'
  assert_contains 'auth.adopt_external_logins: false' "$HP_ERR" 'missing managed config names the required setting'

  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$HP_MANAGED/config.yaml" ROOT=/Library/Underground ||
    fail 'cannot restore the managed hermes config'
  hp_run check-no-managed
  assert_eq 1 "$HP_RC" 'check_policy fails closed when HERMES_MANAGED_DIR is unset'
  assert_contains 'HERMES_MANAGED_DIR' "$HP_ERR" 'the unset managed dir variable is named'

  hp_write_user_config 'secret-config-marker: ['
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy fails closed on invalid user YAML'
  assert_contains 'not valid YAML' "$HP_ERR" 'invalid YAML names the config error'
  [[ $HP_ERR != *secret-config-marker* ]] || fail 'the invalid YAML error leaked config content'
}

t_21_2() {
  hp_setup
  local marker='sk-ant-oat01-FAKE-TOKEN-MARKER'
  local id_marker='RAW-ID-MARKER'
  local source_marker='RAW-SOURCE-MARKER'
  local label_marker='RAW-LABEL-MARKER'
  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"'"$id_marker"'","label":"'"$label_marker"'","auth_type":"oauth","source":"claude_code-'"$source_marker"'","access_token":"'"$marker"'","secret_fingerprint":"sha256:0123456789abcdef"}]}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the claude_code auth fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a claude_code row in auth.json'
  assert_contains 'hermes auth list anthropic' "$HP_ERR" 'the credential cleanup tells the owner to list anthropic first'
  assert_contains 'hermes auth remove anthropic <#>' "$HP_ERR" 'the credential cleanup names the current-index removal command'
  assert_contains 'using the current #' "$HP_ERR" 'the credential cleanup warns to use the current index'
  assert_contains 'auth.json' "$HP_ERR" 'the auth store path is named'
  [[ $HP_ERR != *'hermes auth remove anthropic 1'* ]] || fail 'the credential error recommended removal by raw index'
  [[ $HP_ERR != *"$marker"* && $HP_ERR != *secret_fingerprint* && $HP_ERR != *"$id_marker"* && $HP_ERR != *"$source_marker"* && $HP_ERR != *"$label_marker"* ]] ||
    fail 'the policy error leaked auth row data'

  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"b","auth_type":"api_key","source":"env:ANTHROPIC_TOKEN_2"}]}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the numbered env source fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a numbered anthropic token env source'
  assert_contains 'hermes auth list anthropic' "$HP_ERR" 'the numbered env source sends the owner to auth list anthropic'

  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"b","auth_type":"api_key","source":"env:CLAUDE_CODE_OAUTH_TOKEN_2"}]}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the numbered claude oauth env source fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a numbered Claude Code OAuth env source'

  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"c","auth_type":"oauth","source":"manual:hermes_pkce"}]}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the manual pkce fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a manual Anthropic OAuth row'

  printf '%s\n' '{"credential_pool":{"claude-code":[{"id":"d","auth_type":"api_key","source":"claude_code"}]}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the alias pool fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a claude-code alias pool row'
  assert_contains 'manually' "$HP_ERR" 'the alias credential error gives manual cleanup advice'
  [[ $HP_ERR != *'hermes auth remove anthropic'* ]] || fail 'the alias credential error gave a canonical removal command'

  printf '%s\n' '{"providers":{"anthropic":{"auth_type":"oauth","source":"claude_code","access_token":"'"$marker"'"}}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the providers oauth fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a providers.anthropic OAuth block'
  assert_contains 'providers block' "$HP_ERR" 'the providers fixture names the providers block'
  assert_contains 'manually' "$HP_ERR" 'the providers fixture gives manual cleanup advice'
  [[ $HP_ERR != *"$marker"* && $HP_ERR != *logout* ]] || fail 'the providers error leaked a value or logout advice'

  printf '%s\n' '{"providers":{"anthropic":{"auth_type":"api_key","source":"manual","tokens":{"access_token":"'"$marker"'"}}}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the providers token fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a providers token block'
  [[ $HP_ERR != *"$marker"* ]] || fail 'the providers token error leaked a value'

  printf '%s\n' '{"credential_pool":{"nous":[{"id":"e","auth_type":"oauth","source":"device_code"}]},"providers":{"anthropic":{"auth_type":"api_key","source":"manual","access_token":"sk-ant-api03-FAKE-API-KEY"}}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the accepted auth fixture'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts an API key and non-Anthropic OAuth'

  printf '%s\n' '{"raw-json-marker":[}' >"$HP_HERMES/auth.json" || fail 'cannot write invalid auth json'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy fails closed on invalid auth json'
  assert_contains 'not valid JSON' "$HP_ERR" 'invalid auth json is named safely'
  [[ $HP_ERR != *raw-json-marker* ]] || fail 'the invalid auth error echoed the auth file content'
  rm -f "$HP_HERMES/auth.json"

  local oauth_marker='sk-ant-oat01-RAW-OAUTH-FILE-MARKER'
  printf '{"accessToken":"%s","refreshToken":"sk-ant-ort01-FAKE"}\n' "$oauth_marker" >"$HP_HERMES/.anthropic_oauth.json" ||
    fail 'cannot write the root anthropic oauth file'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects the root .anthropic_oauth.json file'
  assert_contains '.anthropic_oauth.json' "$HP_ERR" 'the root OAuth file error names the file'
  [[ $HP_ERR != *"$oauth_marker"* ]] || fail 'the root OAuth file error leaked its token'
  rm -f "$HP_HERMES/.anthropic_oauth.json"

  mkdir -p "$HP_PROFILES/work" || fail 'cannot make the oauth profile'
  printf '{"accessToken":"%s"}\n' "$oauth_marker" >"$HP_PROFILES/work/.anthropic_oauth.json" ||
    fail 'cannot write the profile anthropic oauth file'
  printf '{"credential_pool":{"anthropic":[{"id":"'"$id_marker"'","auth_type":"oauth","source":"claude_code","access_token":"'"$marker"'"}]}}\n' >"$HP_PROFILES/work/auth.json" ||
    fail 'cannot write the profile auth store'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a profile auth store and .anthropic_oauth.json'
  assert_contains 'profiles/work/auth.json' "$HP_ERR" 'the profile auth store path is named'
  assert_contains 'profiles/work/.anthropic_oauth.json' "$HP_ERR" 'the profile OAuth file path is named'
  [[ $HP_ERR != *"$oauth_marker"* && $HP_ERR != *"$marker"* && $HP_ERR != *"$id_marker"* ]] ||
    fail 'the profile credential error leaked a token or id'
  rm -f "$HP_PROFILES/work/auth.json" "$HP_PROFILES/work/.anthropic_oauth.json"

  printf '{"profile-json-marker":[}\n' >"$HP_PROFILES/work/.anthropic_oauth.json" ||
    fail 'cannot write invalid profile anthropic oauth file'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy fails closed on invalid profile .anthropic_oauth.json'
  assert_contains 'not valid JSON' "$HP_ERR" 'invalid profile OAuth json is named safely'
  [[ $HP_ERR != *profile-json-marker* ]] || fail 'the invalid OAuth file error leaked its content'
  rm -f "$HP_PROFILES/work/.anthropic_oauth.json"

  mkdir -p "$HP_HERMES/plugins/model-providers/claude-subscription-directsdk" || fail 'cannot make the Nous plugin fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects an installed Nous plugin'
  assert_contains 'installed' "$HP_ERR" 'the installed plugin error names the installation'
  assert_contains 'claude-subscription-directsdk' "$HP_ERR" 'the installed plugin error names the plugin'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/model-providers/other" || fail 'cannot make the model-provider override fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects any user model-provider under plugins/model-providers'
  assert_contains 'model-provider plugin' "$HP_ERR" 'the model-provider error names the override'
  assert_contains 'model-providers/other' "$HP_ERR" 'the model-provider error names the offending plugin'
  [[ $HP_ERR != *claude-subscription-directsdk* ]] || fail 'the model-provider error always names Nous'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/custom" || fail 'cannot make the flat model-provider fixture'
  printf 'name: custom\nkind: model-provider\n' >"$HP_HERMES/plugins/custom/plugin.yaml" ||
    fail 'cannot write the flat model-provider manifest'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a flat kind:model-provider manifest'
  assert_contains 'model-provider plugin' "$HP_ERR" 'the flat manifest error names the override'
  assert_contains 'plugins/custom' "$HP_ERR" 'the flat manifest error names the offending plugin'
  [[ $HP_ERR != *claude-subscription-directsdk* ]] || fail 'the flat manifest error always names Nous'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/ymloverride" || fail 'cannot make the flat yml model-provider fixture'
  printf 'kind: model-provider\n' >"$HP_HERMES/plugins/ymloverride/plugin.yml" ||
    fail 'cannot write the flat plugin.yml manifest'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a flat kind:model-provider plugin.yml manifest'
  assert_contains 'plugins/ymloverride' "$HP_ERR" 'the plugin.yml manifest error names the offending plugin'
  [[ $HP_ERR != *claude-subscription-directsdk* ]] || fail 'the plugin.yml manifest error always names Nous'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/badmanifest" || fail 'cannot make the malformed manifest fixture'
  printf '\377\nkind: model-provider\n' >"$HP_HERMES/plugins/badmanifest/plugin.yaml" ||
    fail 'cannot write the non-UTF8 manifest'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a model-provider manifest with invalid UTF-8'
  assert_contains 'plugins/badmanifest' "$HP_ERR" 'the invalid UTF-8 manifest error names the offending plugin'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/badyaml" || fail 'cannot make the malformed YAML manifest fixture'
  printf 'kind: model-provider\nbroken: [\n' >"$HP_HERMES/plugins/badyaml/plugin.yaml" ||
    fail 'cannot write the malformed YAML manifest'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a model-provider manifest with invalid YAML'
  assert_contains 'plugins/badyaml' "$HP_ERR" 'the invalid YAML manifest error names the offending plugin'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/not-a-model-provider" || fail 'cannot make the near-match plugin fixture'
  printf 'kind: model_provider\n' >"$HP_HERMES/plugins/not-a-model-provider/plugin.yaml" ||
    fail 'cannot write the near-match manifest'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a non-literal model_provider kind'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/model-providers/_ignored" "$HP_HERMES/plugins/model-providers/.hidden" "$HP_HERMES/plugins/_flatignored" "$HP_HERMES/plugins/.flathidden" ||
    fail 'cannot make the ignored plugin fixtures'
  printf 'kind: model-provider\n' >"$HP_HERMES/plugins/model-providers/_ignored/plugin.yaml" ||
    fail 'cannot write the ignored model-provider manifest'
  printf 'kind: model-provider\n' >"$HP_HERMES/plugins/model-providers/.hidden/plugin.yaml" ||
    fail 'cannot write the hidden model-provider manifest'
  printf 'kind: model-provider\n' >"$HP_HERMES/plugins/_flatignored/plugin.yaml" ||
    fail 'cannot write the ignored flat manifest'
  printf 'kind: model-provider\n' >"$HP_HERMES/plugins/.flathidden/plugin.yaml" ||
    fail 'cannot write the hidden flat manifest'
  printf '' >"$HP_HERMES/plugins/model-providers/README" || fail 'cannot write the non-directory model-provider entry'
  printf '' >"$HP_HERMES/plugins/not-a-dir" || fail 'cannot write the non-directory plugin entry'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy ignores hidden, underscore, and non-directory plugin entries'
  rm -rf "$HP_HERMES/plugins"

  mkdir -p "$HP_HERMES/plugins/demo" || fail 'cannot make the unrelated plugin fixture'
  printf 'name: demo\nkind: standalone\n' >"$HP_HERMES/plugins/demo/plugin.yaml" ||
    fail 'cannot write the unrelated plugin manifest'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a normal unrelated installed plugin'
  rm -rf "$HP_HERMES/plugins"
}

t_21_3() {
  hp_setup
  local marker='sk-ant-oat01-FAKE-ENV-MARKER'
  HP_ENV="CLAUDE_CODE_OAUTH_TOKEN=$marker" hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects CLAUDE_CODE_OAUTH_TOKEN in the environment'
  assert_contains 'CLAUDE_CODE_OAUTH_TOKEN' "$HP_ERR" 'the env token violation names its variable'
  [[ $HP_ERR != *"$marker"* ]] || fail 'the env token error leaked its value'

  HP_ENV="ANTHROPIC_TOKEN_2=$marker" hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a numbered ANTHROPIC_TOKEN in the environment'
  assert_contains 'ANTHROPIC_TOKEN_2' "$HP_ERR" 'the numbered token violation names its variable'
  [[ $HP_ERR != *"$marker"* ]] || fail 'the numbered env token error leaked its value'

  HP_ENV="CLAUDE_CODE_OAUTH_TOKEN_2=$marker" hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a numbered CLAUDE_CODE_OAUTH_TOKEN in the environment'
  assert_contains 'CLAUDE_CODE_OAUTH_TOKEN_2' "$HP_ERR" 'the numbered OAuth violation names its variable'

  HP_ENV="ANTHROPIC_AUTH_TOKEN=$marker" hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects ANTHROPIC_AUTH_TOKEN in the environment'
  assert_contains 'ANTHROPIC_AUTH_TOKEN' "$HP_ERR" 'the auth token violation names its variable'
  [[ $HP_ERR != *"$marker"* ]] || fail 'the auth token error leaked its value'

  HP_ENV="ANTHROPIC_API_KEY=$marker" hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects an OAuth token in ANTHROPIC_API_KEY'
  assert_contains 'ANTHROPIC_API_KEY' "$HP_ERR" 'the API key OAuth violation names its variable'

  HP_ENV="ANTHROPIC_API_KEY_2=$marker" hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a numbered OAuth token in ANTHROPIC_API_KEY_2'
  assert_contains 'ANTHROPIC_API_KEY_2' "$HP_ERR" 'the numbered API key OAuth violation names its variable'

  HP_ENV='ANTHROPIC_API_KEY=sk-ant-api03-FAKE-API-KEY' hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts an Anthropic API key'

  HP_ENV='ANTHROPIC_API_KEY_2=sk-ant-api03-FAKE-API-KEY' hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a numbered Anthropic API key'

  HP_ENV='MY_ENDPOINT_URL=http://example.invalid OTHER_RELAY=1 RANDOM_TOKEN=placeholder' hp_run check
  assert_eq 0 "$HP_RC" 'check_policy ignores unrelated endpoint and relay environment variables'

  HP_ENV='HERMES_INFERENCE_PROVIDER=RAW-PROVIDER-ENV' hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects wrong HERMES_INFERENCE_PROVIDER'
  assert_contains 'HERMES_INFERENCE_PROVIDER' "$HP_ERR" 'the wrong inference provider names its variable'
  [[ $HP_ERR != *RAW-PROVIDER-ENV* ]] || fail 'the inference provider error leaked its value'

  HP_ENV='HERMES_INFERENCE_PROVIDER=claude-agent' hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts claude-agent HERMES_INFERENCE_PROVIDER'

  local name
  for name in ANTHROPIC_BASE_URL OPENAI_BASE_URL CUSTOM_BASE_URL AZURE_FOUNDRY_BASE_URL COMMANDCODE_ANTHROPIC_BASE_URL; do
    HP_ENV="$name=http://relay.invalid" hp_run check
    assert_eq 1 "$HP_RC" "check_policy rejects $name in the environment"
    assert_contains "$name" "$HP_ERR" "the $name override names its variable"
    [[ $HP_ERR != *relay.invalid* ]] || fail "the $name error leaked its value"
  done

  HP_ENV='HERMES_NEMO_RELAY_PLUGINS_TOML=/tmp/relay.toml' hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a Hermes Nemo relay env override'
  assert_contains 'HERMES_NEMO_RELAY_PLUGINS_TOML' "$HP_ERR" 'the relay override names its variable'
  [[ $HP_ERR != */tmp/relay.toml* ]] || fail 'the relay error leaked its value'

  HP_ENV='HERMES_NEMO_RELAY_ATOF_ENABLED=1' hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a legacy Nemo relay env override'
  assert_contains 'HERMES_NEMO_RELAY_ATOF_ENABLED' "$HP_ERR" 'the legacy relay override names its variable'

  printf 'ANTHROPIC_TOKEN=env-secret\nANTHROPIC_AUTH_TOKEN=auth-secret\nANTHROPIC_TOKEN_2=numbered-secret\nOPENAI_BASE_URL=http://relay.invalid\nCUSTOM_BASE_URL=http://relay.invalid\nHERMES_INFERENCE_PROVIDER=RAW-DOTENV-PROVIDER\n' >"$HP_HERMES/.env" ||
    fail 'cannot write the dotenv fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects OAuth and base URL values in .env'
  assert_contains 'ANTHROPIC_TOKEN' "$HP_ERR" 'the dotenv violation names ANTHROPIC_TOKEN'
  assert_contains 'ANTHROPIC_AUTH_TOKEN' "$HP_ERR" 'the dotenv violation names ANTHROPIC_AUTH_TOKEN'
  assert_contains 'ANTHROPIC_TOKEN_2' "$HP_ERR" 'the dotenv violation names ANTHROPIC_TOKEN_2'
  assert_contains 'OPENAI_BASE_URL' "$HP_ERR" 'the dotenv violation names OPENAI_BASE_URL'
  assert_contains 'CUSTOM_BASE_URL' "$HP_ERR" 'the dotenv violation names CUSTOM_BASE_URL'
  assert_contains 'HERMES_INFERENCE_PROVIDER' "$HP_ERR" 'the dotenv violation names HERMES_INFERENCE_PROVIDER'
  assert_contains '.env' "$HP_ERR" 'the dotenv violation names the file'
  [[ $HP_ERR != *env-secret* && $HP_ERR != *auth-secret* && $HP_ERR != *numbered-secret* && $HP_ERR != *relay.invalid* && $HP_ERR != *RAW-DOTENV-PROVIDER* ]] ||
    fail 'the dotenv error leaked a value'
  rm -f "$HP_HERMES/.env"

  printf 'ANTHROPIC_AUTH_TOKEN=op-secret\nCUSTOM_BASE_URL=http://relay.invalid\n' >"$HP_HERMES/.op.env" ||
    fail 'cannot write the root op dotenv fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects OAuth and base URL values in .op.env'
  assert_contains '.op.env' "$HP_ERR" 'the op dotenv violation names the file'
  assert_contains 'ANTHROPIC_AUTH_TOKEN' "$HP_ERR" 'the op dotenv violation names ANTHROPIC_AUTH_TOKEN'
  assert_contains 'CUSTOM_BASE_URL' "$HP_ERR" 'the op dotenv violation names CUSTOM_BASE_URL'
  [[ $HP_ERR != *op-secret* && $HP_ERR != *relay.invalid* ]] || fail 'the op dotenv error leaked a value'
  rm -f "$HP_HERMES/.op.env"

  mkdir -p "$HP_PROFILES/work" || fail 'cannot make the profile env fixture'
  printf 'ANTHROPIC_TOKEN=profile-secret\n' >"$HP_PROFILES/work/.env" ||
    fail 'cannot write the profile dotenv fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a profile .env OAuth token'
  assert_contains 'profiles/work/.env' "$HP_ERR" 'the profile dotenv violation names its path'
  [[ $HP_ERR != *profile-secret* ]] || fail 'the profile dotenv error leaked its value'
  rm -f "$HP_PROFILES/work/.env"

  printf 'AZURE_FOUNDRY_BASE_URL=http://relay.invalid\n' >"$HP_PROFILES/work/.op.env" ||
    fail 'cannot write the profile op dotenv fixture'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a profile .op.env base URL override'
  assert_contains 'profiles/work/.op.env' "$HP_ERR" 'the profile op dotenv violation names its path'
  assert_contains 'AZURE_FOUNDRY_BASE_URL' "$HP_ERR" 'the profile op dotenv violation names its variable'
  [[ $HP_ERR != *relay.invalid* ]] || fail 'the profile op dotenv error leaked its value'
  rm -f "$HP_PROFILES/work/.op.env"

  hp_write_user_config $'model:\n  provider: claude-agent\n  base_url: http://relay.invalid\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects model.base_url'
  assert_contains 'base URL' "$HP_ERR" 'the config base URL violation is named'
  [[ $HP_ERR != *relay.invalid* ]] || fail 'the config base URL error leaked its value'

  hp_write_profile_config work $'model:\n  provider: claude-agent\n  base_url: http://relay.invalid\nauth:\n  adopt_external_logins: false'
  rm -f "$HP_HERMES/config.yaml"
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a profile base_url override'
  assert_contains 'profiles/work/config.yaml' "$HP_ERR" 'the profile base URL violation names the profile config'
  rm -f "$HP_PROFILES/work/config.yaml"

  hp_write_user_config $'providers:\n  claude-agent:\n    base_url: http://relay.invalid\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a provider base_url override'

  hp_write_user_config $'model:\n  provider: claude-agent\n  api_key: sk-ant-oat01-FAKE-CONFIG-MARKER\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects a stored Claude Code OAuth token in config'
  assert_contains 'OAuth token' "$HP_ERR" 'the config token violation is named'
  [[ $HP_ERR != *FAKE-CONFIG-MARKER* ]] || fail 'the config token error leaked its value'

  hp_write_user_config $'plugins:\n  enabled:\n    - nemo_relay\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects an enabled Nemo relay plugin'
  assert_contains 'Nemo relay' "$HP_ERR" 'the relay plugin violation is named'

  hp_write_user_config $'plugins:\n  enabled:\n    - secrets\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects an enabled secrets plugin'
  assert_contains 'secrets' "$HP_ERR" 'the secrets plugin violation is named'

  hp_write_user_config $'plugins:\n  disabled:\n    - nemo_relay\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a disabled Nemo relay plugin'

  hp_write_user_config $'secrets:\n  bitwarden:\n    enabled: true\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects an enabled external secrets source'
  assert_contains 'external secrets source' "$HP_ERR" 'the secrets source violation is named'

  hp_write_user_config $'secrets:\n  bitwarden:\n    enabled: false\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 0 "$HP_RC" 'check_policy accepts a disabled external secrets source'

  hp_write_user_config $'model:\n  provider: claude-subscription-directsdk-experimental\nauth:\n  adopt_external_logins: false'
  hp_run check
  assert_eq 1 "$HP_RC" 'check_policy rejects the Nous Claude subscription plugin provider'
  assert_contains 'claude-subscription-directsdk' "$HP_ERR" 'the Nous plugin violation names the plugin'
}

t_21_4() {
  hp_setup
  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"049329","auth_type":"oauth","source":"claude_code"}]}}' >"$HP_HERMES/auth.json" ||
    fail 'cannot write the cleanup auth fixture'
  hp_run configure
  assert_eq 1 "$HP_RC" 'configure enforces policy on normal runs'
  assert_contains 'hermes auth list anthropic' "$HP_ERR" 'normal configure reports the safe listing command'
  [[ $HP_ERR != *'hermes auth remove anthropic 1'* ]] || fail 'normal configure recommended removal by raw index'

  rm -f "$HP_MANAGED/config.yaml"
  hp_run configure auth list anthropic
  assert_eq 1 "$HP_RC" 'cleanup still enforces the managed config existence requirement'
  assert_contains 'managed config' "$HP_ERR" 'cleanup names the missing managed config'
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$HP_MANAGED/config.yaml" ROOT=/Library/Underground ||
    fail 'cannot restore the managed hermes config'

  hp_write_managed_config $'model:\n  provider: anthropic\nauth:\n  adopt_external_logins: false'
  hp_run configure auth list anthropic
  assert_eq 1 "$HP_RC" 'cleanup still enforces the managed provider pin'
  assert_contains 'model.provider: claude-agent' "$HP_ERR" 'cleanup names the managed provider pin'
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$HP_MANAGED/config.yaml" ROOT=/Library/Underground ||
    fail 'cannot restore the managed hermes config'

  hp_write_managed_config $'model:\n  provider: claude-agent'
  hp_run configure auth list anthropic
  assert_eq 1 "$HP_RC" 'cleanup still enforces managed auth.adopt_external_logins false'
  assert_contains 'auth.adopt_external_logins: false' "$HP_ERR" 'cleanup names the managed discovery pin'
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$HP_MANAGED/config.yaml" ROOT=/Library/Underground ||
    fail 'cannot restore the managed hermes config'

  HP_ENV='ANTHROPIC_TOKEN=cleanup-env-secret' hp_run configure auth list anthropic
  assert_eq 1 "$HP_RC" 'cleanup still enforces environment policy'
  assert_contains 'ANTHROPIC_TOKEN' "$HP_ERR" 'cleanup names the environment token violation'
  [[ $HP_ERR != *cleanup-env-secret* ]] || fail 'cleanup leaked the environment token value'

  hp_write_user_config $'model:\n  provider: anthropic'
  hp_run configure auth list anthropic
  assert_eq 0 "$HP_RC" 'cleanup allows an old user provider during migration'
  hp_run configure auth remove anthropic 1
  assert_eq 0 "$HP_RC" 'cleanup allows credential removal with an old user provider during migration'
  hp_run configure chat
  assert_eq 1 "$HP_RC" 'normal configure still rejects the old user provider'
  assert_contains 'claude-agent' "$HP_ERR" 'normal configure names claude-agent for the old user provider'
  rm -f "$HP_HERMES/config.yaml"

  hp_run configure auth list
  assert_eq 0 "$HP_RC" 'configure allows exact hermes auth list for cleanup'

  hp_run configure auth list anthropic
  assert_eq 0 "$HP_RC" 'configure allows exact hermes auth list anthropic for cleanup'

  hp_run configure auth remove anthropic 1
  assert_eq 0 "$HP_RC" 'configure allows exact hermes auth remove anthropic for cleanup'

  hp_run configure auth list openai
  assert_eq 1 "$HP_RC" 'configure rejects listing another provider in cleanup'

  hp_run configure auth list anthropic extra
  assert_eq 1 "$HP_RC" 'configure rejects extra arguments on auth list anthropic'

  hp_run configure -p work auth remove anthropic 1
  assert_eq 1 "$HP_RC" 'configure rejects profile flags in the cleanup command'

  hp_run configure auth remove anthropic
  assert_eq 1 "$HP_RC" 'configure rejects an incomplete auth remove anthropic command'

  hp_run configure auth remove anthropic 1 extra
  assert_eq 1 "$HP_RC" 'configure rejects extra arguments on auth remove anthropic'

  hp_run configure auth remove claude 1
  assert_eq 1 "$HP_RC" 'configure rejects the claude provider alias in cleanup'

  hp_run configure auth remove openai-codex 1
  assert_eq 1 "$HP_RC" 'configure rejects removing another provider in cleanup'

  hp_run configure auth logout anthropic
  assert_eq 1 "$HP_RC" 'configure rejects auth logout in cleanup'

  hp_run configure chat
  assert_eq 1 "$HP_RC" 'configure enforces policy for a normal chat run'

  rm -f "$HP_HERMES/auth.json"
  hp_run configure
  assert_eq 0 "$HP_RC" 'configure accepts a clean policy'

  hp_run configure chat --provider anthropic
  assert_eq 1 "$HP_RC" 'configure rejects --provider other than claude-agent'
  assert_contains '--provider' "$HP_ERR" 'the provider flag rejection names --provider'
  assert_contains 'claude-agent' "$HP_ERR" 'the provider flag rejection names claude-agent'

  hp_run configure chat --provider=openai-codex
  assert_eq 1 "$HP_RC" 'configure rejects --provider= other than claude-agent'

  hp_run configure chat --provider claude-agent
  assert_eq 0 "$HP_RC" 'configure allows --provider claude-agent'

  hp_run configure chat --base-url http://relay.invalid
  assert_eq 1 "$HP_RC" 'configure rejects --base-url'
  assert_contains '--base-url' "$HP_ERR" 'the base URL flag rejection names --base-url'

  hp_run configure chat --base-url=http://relay.invalid
  assert_eq 1 "$HP_RC" 'configure rejects --base-url='

  hp_run configure chat --api-key sk-ant-api03-FAKE
  assert_eq 1 "$HP_RC" 'configure rejects --api-key'
  assert_contains '--api-key' "$HP_ERR" 'the API key flag rejection names --api-key'

  hp_run configure chat --api-key=sk-ant-api03-FAKE
  assert_eq 1 "$HP_RC" 'configure rejects --api-key='

  hp_run configure chat -m openai/gpt
  assert_eq 1 "$HP_RC" 'configure rejects provider-prefixed -m'
  assert_contains 'provider-prefixed' "$HP_ERR" 'the model flag rejection names provider-prefixed models'

  hp_run configure chat --model anthropic/opus
  assert_eq 1 "$HP_RC" 'configure rejects provider-prefixed --model'

  hp_run configure chat --model=openai/gpt
  assert_eq 1 "$HP_RC" 'configure rejects provider-prefixed --model='

  hp_run configure chat -m claude-agent/opus
  assert_eq 0 "$HP_RC" 'configure allows claude-agent-prefixed -m'

  hp_run configure chat --model=claude-agent/opus
  assert_eq 0 "$HP_RC" 'configure allows claude-agent-prefixed --model='

  hp_run configure chat -m opus
  assert_eq 0 "$HP_RC" 'configure allows an unprefixed -m model'

  hp_run configure auth add anthropic
  assert_eq 1 "$HP_RC" 'configure rejects auth add anthropic outright'
  assert_contains 'auth add' "$HP_ERR" 'the auth add rejection names auth add'
  assert_contains 'claude-agent' "$HP_ERR" 'the auth add rejection names claude-agent'

  hp_run configure auth add anthropic --type api-key
  assert_eq 1 "$HP_RC" 'configure rejects auth add anthropic with api-key type outright'

  hp_run configure auth add openai --type api-key
  assert_eq 1 "$HP_RC" 'configure rejects auth add for another provider outright'

  hp_run configure -p work auth add anthropic --type oauth
  assert_eq 1 "$HP_RC" 'configure rejects profile-scoped auth add outright'

  hp_run block-yaml
  assert_eq 1 "$HP_RC" 'check_policy fails closed without hermes_yaml'
  assert_contains 'hermes_yaml is unavailable' "$HP_ERR" 'the missing hermes_yaml error is named'

  printf 'X=1\n' >"$HP_HERMES/.env" || fail 'cannot write the dotenv dependency fixture'
  hp_run block-dotenv
  assert_eq 1 "$HP_RC" 'check_policy fails closed without python-dotenv'
  assert_contains 'python-dotenv is unavailable' "$HP_ERR" 'the missing dotenv parser error is named'
}
