from __future__ import annotations

import json
import os
import re
import sys
from pathlib import Path

_PROFILE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
_TOKEN_ENVS = frozenset({"ANTHROPIC_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_AUTH_TOKEN"})
_NUMBERED_TOKEN_ENV = re.compile(r"^(ANTHROPIC_TOKEN|CLAUDE_CODE_OAUTH_TOKEN)_[0-9]+$")
_API_KEY_ENV = re.compile(r"^ANTHROPIC_API_KEY(?:_[0-9]+)?$")
_BASE_KEYS = frozenset({"baseurl", "baseurloverride", "apibase", "apibaseurl", "apiurl", "baseuri", "endpointurl"})
_TOKEN_KEYS = frozenset({"apikey", "token", "apitoken", "authtoken", "oauthtoken", "accesstoken", "refreshtoken"})
_PROVIDER_SECTIONS = frozenset({"model", "fallback", "fallbackmodel", "fallbackproviders", "auxiliary", "compression", "delegation"})
_FORBIDDEN_PLUGINS = frozenset({"secrets", "nemo_relay", "observability/nemo_relay"})
_CLAUDE = frozenset({"anthropic", "claude", "claude_code"})
_API_PREFIXES = ("sk-ant-api", "sk-ant-usr", "sk-ant-svc", "sk-ant-admin")
_TOKEN_FIELDS = ("access_token", "refresh_token", "id_token", "api_key", "auth_token", "oauth_token", "token")


def _home():
    value = os.environ.get("HERMES_HOME", "").strip()
    return Path(value).expanduser() if value else Path.home() / ".hermes"


def _managed_dir():
    value = os.environ.get("HERMES_MANAGED_DIR", "").strip()
    if not value:
        raise RuntimeError(
            "HERMES_MANAGED_DIR is unset so the Hermes managed config that must set "
            "auth.adopt_external_logins: false is missing; run host/bin/ug-agent-setup as the owner"
        )
    return Path(value).expanduser()


def _norm_name(value):
    return re.sub(r"[^a-z0-9]+", "_", str(value or "").strip().lower()).strip("_")


def _norm_key(value):
    return re.sub(r"[^a-z0-9]+", "", str(value or "").strip().lower())


def _is_oauth(value):
    if not isinstance(value, str):
        return False
    key = value.strip()
    return bool(key) and not key.startswith(_API_PREFIXES) and key.startswith(("sk-ant-", "eyJ", "cc-"))


def _profile_homes(home):
    root = home.parent.parent if home.parent.name == "profiles" else home
    homes = [root] + ([home] if home != root else [])
    profiles = root / "profiles"
    try:
        entries = list(profiles.iterdir())
    except FileNotFoundError:
        entries = []
    except OSError:
        raise RuntimeError(f"Hermes profiles directory {profiles} cannot be read") from None
    names = {entry.name for entry in entries if _PROFILE.fullmatch(entry.name) and entry.is_dir()}
    try:
        active = (root / "active_profile").read_text(encoding="utf-8-sig").strip()
    except FileNotFoundError:
        active = ""
    except (OSError, UnicodeError):
        raise RuntimeError(f"Hermes active profile file {root / 'active_profile'} cannot be read") from None
    if active and active != "default" and _PROFILE.fullmatch(active):
        names.add(active)
    for name in sorted(names):
        profile_home = profiles / name
        if profile_home not in homes:
            homes.append(profile_home)
    return homes


def _load_config(path):
    try:
        text = path.read_text(encoding="utf-8-sig")
    except OSError:
        raise RuntimeError(f"Hermes config {path} cannot be read") from None
    try:
        import hermes_yaml
    except ImportError:
        raise RuntimeError(f"cannot read Hermes config {path}: hermes_yaml is unavailable") from None
    try:
        data = hermes_yaml.safe_load(text)
    except Exception:
        raise RuntimeError(f"Hermes config {path} is not valid YAML") from None
    if data is None:
        return {}
    if not isinstance(data, dict):
        raise RuntimeError(f"Hermes config {path} must contain a YAML mapping")
    return data


def _dotenv(path):
    try:
        path.stat()
    except FileNotFoundError:
        return {}
    except OSError:
        raise RuntimeError(f"Hermes environment {path} cannot be read") from None
    try:
        from dotenv import dotenv_values
    except ImportError:
        raise RuntimeError(f"cannot read Hermes environment {path}: python-dotenv is unavailable") from None
    try:
        values = dotenv_values(str(path))
        return {str(key): str(value) for key, value in values.items() if value is not None}
    except Exception:
        raise RuntimeError(f"Hermes environment {path} cannot be parsed") from None


def _config_exists(path):
    try:
        path.stat()
        return True
    except FileNotFoundError:
        return False
    except OSError:
        raise RuntimeError(f"Hermes config {path} cannot be read") from None


def _row_is_oauth(row):
    auth_type = str(row.get("auth_type") or "").strip().lower()
    source = _norm_name(row.get("source"))
    if auth_type == "oauth" or "claude_code" in source or source == "hermes_pkce" or source.endswith(("_hermes_pkce", "_loopback_pkce")):
        return True
    if source.startswith("env_") and re.sub(r"_[0-9]+$", "", source[4:]) in {"claude_code_oauth_token", "anthropic_token", "anthropic_auth_token"}:
        return True
    maps = [row] + ([row["tokens"]] if isinstance(row.get("tokens"), dict) else [])
    return any(_is_oauth(m.get(name)) for m in maps for name in _TOKEN_FIELDS)


def _check_auth(path, problems):
    try:
        text = path.read_text(encoding="utf-8-sig")
    except FileNotFoundError:
        return
    except OSError:
        raise RuntimeError(f"Hermes auth store {path} cannot be read; fix or remove it") from None
    try:
        data = json.loads(text)
    except Exception:
        raise RuntimeError(f"Hermes auth store {path} is not valid JSON; fix or remove it") from None
    if not isinstance(data, dict):
        raise RuntimeError(f"Hermes auth store {path} must contain a JSON object; fix or remove it")
    pool = data.get("credential_pool")
    if isinstance(pool, dict):
        for provider, rows in pool.items():
            key = _norm_name(provider)
            if key not in _CLAUDE:
                continue
            rows = rows if isinstance(rows, list) else [rows] if isinstance(rows, dict) else []
            if not any(isinstance(row, dict) and _row_is_oauth(row) for row in rows):
                continue
            if key == "anthropic":
                problems.append(
                    f"Claude Code OAuth credential in {path} credential pool; run hermes auth list anthropic first, "
                    "then only if it is still listed remove it with hermes auth remove anthropic <#> using the current #"
                )
            else:
                problems.append(f"Claude Code OAuth credential in {path} alias credential pool; remove the alias credential manually from {path}")
    providers = data.get("providers")
    if isinstance(providers, dict):
        for provider, state in providers.items():
            if _norm_name(provider) not in _CLAUDE or not isinstance(state, dict):
                continue
            tokens = state.get("tokens")
            if _row_is_oauth(state) or (isinstance(tokens, dict) and any(isinstance(tokens.get(name), str) and tokens.get(name).strip() for name in ("access_token", "refresh_token", "id_token"))):
                problems.append(f"Claude Code OAuth credential in {path} providers block; remove it manually from the auth store")


def _check_oauth_file(path, problems):
    try:
        text = path.read_text(encoding="utf-8-sig")
    except FileNotFoundError:
        return
    except OSError:
        raise RuntimeError(f"Hermes OAuth credential file {path} cannot be read; fix or remove it") from None
    try:
        json.loads(text)
    except Exception:
        raise RuntimeError(f"Hermes OAuth credential file {path} is not valid JSON; fix or remove it") from None
    problems.append(f"Hermes OAuth credential file {path} exists; remove it")


def _manifest_kind(plugin_dir):
    for filename in ("plugin.yaml", "plugin.yml"):
        manifest = plugin_dir / filename
        if not manifest.is_file():
            continue
        try:
            data = _load_config(manifest)
            value = data.get("kind") if isinstance(data, dict) else None
            return str(value).strip() if value is not None else ""
        except (RuntimeError, UnicodeError):
            try:
                text = manifest.read_text(encoding="utf-8", errors="replace")
            except OSError:
                return ""
            for line in text.splitlines():
                stripped = line.strip()
                if stripped.startswith("#") or ":" not in stripped:
                    continue
                key, _, value = stripped.partition(":")
                if key.strip() == "kind":
                    return value.strip().strip("\"'")
            return ""
    return ""


def _check_plugins(home, problems):
    plugins = home / "plugins"
    try:
        entries = list(plugins.iterdir())
    except FileNotFoundError:
        return
    except OSError:
        raise RuntimeError(f"Hermes plugins directory {plugins} cannot be read") from None
    for entry in entries:
        if entry.name == "model-providers":
            try:
                children = list(entry.iterdir())
            except FileNotFoundError:
                continue
            except OSError:
                raise RuntimeError(f"Hermes model-providers directory {entry} cannot be read") from None
            for child in sorted(children):
                if child.is_dir() and not child.name.startswith(("_", ".")):
                    problems.append(f"Hermes has a user model-provider plugin installed at {child}; remove it and keep only the bundled claude-agent provider")
            continue
        if not entry.is_dir() or entry.name.startswith(("_", ".")):
            continue
        if _manifest_kind(entry) == "model-provider":
            problems.append(f"Hermes has a user model-provider plugin installed at {entry}; remove it and keep only the bundled claude-agent provider")


def _walk(value, parts=()):
    yield parts, value
    if isinstance(value, dict):
        for key, child in value.items():
            yield from _walk(child, parts + (key,))
    elif isinstance(value, list):
        for index, child in enumerate(value):
            yield from _walk(child, parts + (index,))


def _scan_config(path, data, problems, check_providers=True):
    provider_problem = f"Hermes config {path} uses a provider other than claude-agent; use model.provider: claude-agent"
    model = data.get("model")
    if check_providers and isinstance(model, str) and "/" in model and _norm_name(model.split("/", 1)[0]) != "claude_agent":
        problems.append(provider_problem)
    if check_providers and isinstance(model, dict):
        default = model.get("default")
        if isinstance(default, str) and "/" in default and _norm_name(default.split("/", 1)[0]) != "claude_agent":
            problems.append(provider_problem)
    providers = data.get("providers")
    if check_providers and isinstance(providers, dict) and any(_norm_name(name) != "claude_agent" for name in providers):
        problems.append(provider_problem)
    auth = data.get("auth")
    if isinstance(auth, dict) and "adopt_external_logins" in auth and auth.get("adopt_external_logins") is not False:
        problems.append(f"Hermes config {path} sets auth.adopt_external_logins to a value other than literal boolean false; set auth.adopt_external_logins: false or remove it")
    for parts, value in _walk(data):
        if not parts:
            continue
        key = _norm_key(parts[-1]) if not isinstance(parts[-1], int) else ""
        norm_parts = [_norm_key(part) for part in parts]
        context = [_norm_key(part) for part in parts[:-1] if not isinstance(part, int)]
        truthy = bool(value.strip()) if isinstance(value, str) else bool(value)
        if check_providers and key == "provider" and any(section in _PROVIDER_SECTIONS for section in context):
            if not isinstance(value, str) or _norm_name(value) != "claude_agent":
                problems.append(provider_problem)
        elif check_providers and isinstance(value, str) and any(section in {"fallback", "fallbackmodel", "fallbackproviders"} for section in context) and "/" in value and _norm_name(value.split("/", 1)[0]) != "claude_agent":
            problems.append(provider_problem)
        elif key in _BASE_KEYS and truthy:
            problems.append(f"Hermes config {path} sets a base URL or relay override; remove the base URL override")
        elif key in {"url", "api", "endpoint"} and truthy and isinstance(value, str) and "://" in value and any(section in {"model", "providers", "provider", "customproviders", "auxiliary", "delegation", "fallback", "compression"} for section in context):
            problems.append(f"Hermes config {path} sets a base URL or relay override; remove the base URL override")
        elif ("relay" in key or "claudesubscriptiondirectsdk" in key) and truthy:
            problems.append(f"Hermes config {path} configures a relay or Nous claude-subscription-directsdk setting; remove it")
        elif key in _TOKEN_KEYS and _is_oauth(value):
            problems.append(f"Hermes config {path} stores a Claude Code OAuth token; remove it")
        elif "secrets" in context and key == "enabled" and truthy:
            problems.append(f"Hermes config {path} enables an external secrets source; disable and remove it")
        if isinstance(value, str):
            lowered = value.strip().lower()
            enabled_plugin = "disabled" not in norm_parts and any(part in {"plugins", "enabled", "entries"} for part in context)
            if "claude-subscription-directsdk" in lowered:
                problems.append(f"Hermes config {path} references the Nous claude-subscription-directsdk plugin; remove it")
            elif enabled_plugin and lowered in _FORBIDDEN_PLUGINS:
                problems.append(f"Hermes config {path} enables a forbidden secrets or Nemo relay plugin; remove it")


def _scan_env(entries, source, problems):
    for name, raw in entries.items():
        name = str(name)
        value = str(raw or "")
        if not value.strip():
            continue
        if name in _TOKEN_ENVS or _NUMBERED_TOKEN_ENV.fullmatch(name):
            problems.append(f"Claude Code OAuth token is set in {source} as {name}; unset it or remove the {name} line so Hermes cannot use it")
            continue
        if _API_KEY_ENV.fullmatch(name):
            if _is_oauth(value):
                problems.append(f"Claude Code OAuth token is set in {source} as {name}; unset it or replace it with an API key")
            continue
        if name == "HERMES_INFERENCE_PROVIDER":
            if _norm_name(value) != "claude_agent":
                problems.append(f"HERMES_INFERENCE_PROVIDER is set to a provider other than claude-agent in {source}; set it to claude-agent or unset it")
            continue
        if name.endswith("_BASE_URL") or name in {"ANTHROPIC_API_BASE", "OPENAI_API_BASE"}:
            shown = name if re.fullmatch(r"[A-Z][A-Z0-9_]*", name) else "a *_BASE_URL override"
            problems.append(f"Base URL override {shown} is set in {source}; unset it or remove the {shown} line")
            continue
        if name.startswith("HERMES_NEMO_RELAY_"):
            shown = name if re.fullmatch(r"[A-Z][A-Z0-9_]*", name) else "a Nemo relay override"
            problems.append(f"Nemo relay override {shown} is set in {source}; unset it or remove the {shown} line")


def _check_argv(args):
    items = [str(item) for item in args]
    for index, item in enumerate(items):
        if item == "--base-url" or item.startswith("--base-url="):
            raise RuntimeError("Hermes policy forbids --base-url overrides")
        if item == "--api-key" or item.startswith("--api-key="):
            raise RuntimeError("Hermes policy forbids --api-key on the command line")
        if item == "--provider" or item.startswith("--provider="):
            value = items[index + 1] if item == "--provider" and index + 1 < len(items) else item.partition("=")[2]
            if _norm_name(value) != "claude_agent":
                raise RuntimeError("Hermes policy forbids --provider other than claude-agent")
        model = None
        if item in ("-m", "--model"):
            model = items[index + 1] if index + 1 < len(items) else ""
        elif item.startswith(("--model=", "-m=")):
            model = item.partition("=")[2]
        elif item.startswith("-m") and not item.startswith("--") and len(item) > 2:
            model = item[2:]
        if model is not None and "/" in model and _norm_name(model.split("/", 1)[0]) != "claude_agent":
            raise RuntimeError("Hermes policy forbids provider-prefixed -m/--model other than claude-agent")


def _cleanup_command(args):
    items = [str(item) for item in args]
    if items in (["auth", "list"], ["auth", "list", "anthropic"]):
        return True
    return len(items) == 4 and items[:3] == ["auth", "remove", "anthropic"] and bool(items[3]) and not items[3].startswith("-")


def check_policy(cleanup=False):
    problems = []
    home = _home()
    managed = _managed_dir()
    _scan_env(os.environ, "the environment", problems)
    managed_config = managed / "config.yaml"
    for profile_home in _profile_homes(home):
        _check_plugins(profile_home, problems)
        if not cleanup:
            _check_auth(profile_home / "auth.json", problems)
            _check_oauth_file(profile_home / ".anthropic_oauth.json", problems)
        for env_name in (".env", ".op.env"):
            env_path = profile_home / env_name
            _scan_env(_dotenv(env_path), str(env_path), problems)
        config_path = profile_home / "config.yaml"
        if config_path != managed_config and _config_exists(config_path):
            _scan_config(config_path, _load_config(config_path), problems, check_providers=not cleanup)
    for env_name in (".env", ".op.env"):
        env_path = managed / env_name
        _scan_env(_dotenv(env_path), str(env_path), problems)
    if not _config_exists(managed_config):
        problems.append(f"Hermes managed config {managed_config} is missing; it must set auth.adopt_external_logins: false; run host/bin/ug-agent-setup as the owner")
    else:
        managed_data = _load_config(managed_config)
        _scan_config(managed_config, managed_data, problems)
        auth = managed_data.get("auth")
        if not (isinstance(auth, dict) and "adopt_external_logins" in auth):
            problems.append(f"Hermes managed config {managed_config} must set auth.adopt_external_logins: false; run host/bin/ug-agent-setup as the owner")
        model = managed_data.get("model")
        if not isinstance(model, dict) or model.get("provider") != "claude-agent":
            problems.append(f"Hermes managed config {managed_config} must set model.provider: claude-agent; run host/bin/ug-agent-setup as the owner")
    problems = list(dict.fromkeys(problems))
    if problems:
        raise RuntimeError("Hermes policy check failed:\n" + "\n".join(f"- {problem}" for problem in problems))


def configure(argv=None):
    if argv is None:
        args = sys.argv[1:]
    elif isinstance(argv, str):
        args = argv.split()
    else:
        args = list(argv)
    items = [str(item) for item in args]
    if any(items[index] == "auth" and items[index + 1] == "add" for index in range(len(items) - 1)):
        raise RuntimeError("Hermes policy forbids direct OAuth auth add; auth add is disabled because Hermes uses only the claude-agent provider, which needs no hermes auth credential")
    _check_argv(items)
    check_policy(cleanup=_cleanup_command(items))
