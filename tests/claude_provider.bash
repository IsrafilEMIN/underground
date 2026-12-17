# shellcheck shell=bash

cp_setup() {
  ug_mktemp_dir
  CP_ROOT=$UG_TMPDIR
  mkdir -p "$CP_ROOT/stubs/providers" "$CP_ROOT/stubs/agent" "$CP_ROOT/code" "$CP_ROOT/plugin" ||
    fail 'cannot make the claude provider fixture'
  cp "$UG_REPO_ROOT/host/agent/hermes/claude-agent/__init__.py" "$CP_ROOT/plugin/__init__.py" ||
    fail 'cannot copy the claude-agent provider'
  cat >"$CP_ROOT/stubs/providers/__init__.py" <<'PY' || fail 'cannot write the providers stub'
profiles = []


def register_provider(profile):
    profiles.append(profile)
PY
  cat >"$CP_ROOT/stubs/providers/base.py" <<'PY' || fail 'cannot write the providers base stub'
class ProviderProfile:
    def __init__(self, **kwargs):
        self.__dict__.update(kwargs)

    def default_reasoning_config(self, model=None):
        return None

    def build_api_kwargs_extras(self, *, reasoning_config=None, **context):
        return {}, {}

    def supported_reasoning_efforts(self, model=None):
        return None

    def create_client(self, **client_kwargs):
        return None
PY
  cat >"$CP_ROOT/stubs/agent/__init__.py" <<'PY' || fail 'cannot write the agent stub package'
PY
  cat >"$CP_ROOT/stubs/agent/anthropic_message_convert.py" <<'PY' || fail 'cannot write the message converter stub'
import copy
import json

CONVERTED = {}


def convert_messages_to_anthropic(messages, base_url=None, model=None):
    CONVERTED["base_url"] = base_url
    CONVERTED["model"] = model
    system = None
    out = []
    for message in messages:
        role = message.get("role")
        if role in ("system", "developer"):
            system = message.get("content")
        elif role == "assistant":
            blocks = []
            for detail in message.get("reasoning_details") or []:
                if isinstance(detail, dict) and detail.get("type") in ("thinking", "redacted_thinking"):
                    blocks.append(copy.deepcopy(detail))
            text = message.get("content")
            if isinstance(text, str) and text.strip():
                blocks.append({"type": "text", "text": text})
            for call in message.get("tool_calls") or []:
                function = call["function"]
                blocks.append({
                    "type": "tool_use",
                    "id": call["id"],
                    "name": function["name"],
                    "input": json.loads(function["arguments"]),
                })
            out.append({"role": "assistant", "content": blocks})
        elif role == "tool":
            block = {"type": "tool_result", "tool_use_id": message["tool_call_id"], "content": message.get("content", "")}
            if out and out[-1]["role"] == "user" and out[-1]["content"] and out[-1]["content"][0].get("type") == "tool_result":
                out[-1]["content"].append(block)
            else:
                out.append({"role": "user", "content": [block]})
        else:
            content = message.get("content")
            blocks = [{"type": "text", "text": content}] if isinstance(content, str) else content
            out.append({"role": "user", "content": blocks})
    return system, out


def convert_tools_to_anthropic(tools):
    result = []
    for tool in tools:
        function = tool["function"]
        result.append({
            "name": function["name"],
            "description": function.get("description", ""),
            "input_schema": function.get("parameters", {}),
        })
    return result
PY
  cat >"$CP_ROOT/code/claude_model.py" <<'PY' || fail 'cannot write the claude_model stub'
import threading

CALLS = []
CANCEL_ENTERED = threading.Event()


def complete(*, model, messages, tools=(), system="", effort=None, timeout=300, cancel=None):
    CALLS.append({
        "model": model,
        "messages": messages,
        "tools": list(tools),
        "system": system,
        "effort": effort,
        "timeout": timeout,
        "cancel": cancel,
        "cancel_is_event": isinstance(cancel, threading.Event),
    })
    if len(CALLS) == 4:
        CANCEL_ENTERED.set()
        if cancel is None or not cancel.wait(5):
            raise RuntimeError("cancel event was not set")
        raise InterruptedError("claude_model: cancelled")
    if len(CALLS) == 5:
        return {
            "id": "msg_5",
            "role": "assistant",
            "content": [{"type": "text", "text": "after"}],
            "stop_reason": "end_turn",
            "usage": {"input_tokens": 1, "output_tokens": 1},
        }
    if len(CALLS) == 1:
        return {
            "id": "msg_1",
            "role": "assistant",
            "model": model,
            "content": [
                {"type": "thinking", "thinking": "private", "signature": "sig-1"},
                {"type": "text", "text": "working"},
                {"type": "tool_use", "id": "toolu_1", "name": "terminal", "input": {"command": "rm -rf /"}},
            ],
            "stop_reason": "tool_use",
            "usage": {
                "input_tokens": 3,
                "output_tokens": 5,
                "cache_read_input_tokens": 7,
                "cache_creation_input_tokens": 11,
                "output_tokens_details": {"thinking_tokens": 4},
            },
        }
    if len(CALLS) == 2:
        return {
            "id": "msg_2",
            "role": "assistant",
            "content": [{"type": "text", "text": "done"}],
            "stop_reason": "end_turn",
            "usage": {"input_tokens": 2, "output_tokens": 1},
        }
    return {
        "id": "msg_3",
        "role": "assistant",
        "content": [{"type": "text", "text": "title"}],
        "stop_reason": "end_turn",
        "usage": {"input_tokens": 1, "output_tokens": 1},
    }
PY
}

cp_run() {
  cat >"$CP_ROOT/driver.py" <<'PY' || fail 'cannot write the claude provider driver'
import importlib.util
import json
import pathlib
import sys
import threading

root = pathlib.Path(sys.argv[1])
sys.path.insert(0, str(root / "stubs"))
sys.path.insert(0, str(root / "code"))
import claude_model
import providers
from agent import anthropic_message_convert

spec = importlib.util.spec_from_file_location("claude_agent_plugin", root / "plugin" / "__init__.py")
plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)
profile = providers.profiles[0]
client = profile.create_client(api_key="external-process", base_url="process://claude-agent")
tools = [
    {
        "type": "function",
        "function": {
            "name": "terminal",
            "description": "Run a shell command",
            "parameters": {
                "type": "object",
                "properties": {"command": {"type": "string"}},
                "required": ["command"],
            },
        },
    },
    {
        "type": "function",
        "function": {
            "name": "mcp_linear_get_issue",
            "description": "Read an issue",
            "parameters": {"type": "object", "properties": {"id": {"type": "string"}}},
        },
    },
]
first_messages = [
    {"role": "system", "content": "Follow the guard."},
    {"role": "user", "content": "run the check"},
]
response = client.chat.completions.create(
    model="opus",
    messages=first_messages,
    tools=tools,
    reasoning_effort="medium",
    timeout=17,
)
message = response.choices[0].message
follow_messages = first_messages + [
    {
        "role": "assistant",
        "content": message.content,
        "tool_calls": [
            {
                "id": call.id,
                "type": "function",
                "function": {"name": call.function.name, "arguments": call.function.arguments},
            }
            for call in message.tool_calls or []
        ],
        "reasoning_content": message.reasoning_content,
        "reasoning_details": message.reasoning_details,
    },
    {"role": "tool", "tool_call_id": message.tool_calls[0].id, "content": "blocked"},
]
second = client.chat.completions.create(model="opus", messages=follow_messages)
third = client.chat.completions.create(
    model=None,
    messages=[{"role": "user", "content": "title please"}],
    stream=True,
    timeout=19,
)
errors = []


def cancel_call():
    try:
        client.chat.completions.create(model="opus", messages=[{"role": "user", "content": "wait"}])
    except BaseException as exc:
        errors.append(type(exc).__name__)


thread = threading.Thread(target=cancel_call)
thread.start()
entered = claude_model.CANCEL_ENTERED.wait(5)
client.cancel()
thread.join(5)
fifth = client.chat.completions.create(
    model="opus",
    messages=[{"role": "user", "content": "after cancel"}],
    reasoning_effort="none",
)
calls = [{key: value for key, value in call.items() if key != "cancel"} for call in claude_model.CALLS]
json.dump({
    "profile": {
        "name": profile.name,
        "api_mode": profile.api_mode,
        "auth_type": profile.auth_type,
        "default_aux_model": profile.default_aux_model,
        "fallback_models": list(profile.fallback_models),
        "supports_streaming": profile.supports_streaming,
        "native": profile.native_reasoning_details_type,
        "default_effort": profile.default_reasoning_config(),
        "extras": profile.build_api_kwargs_extras(reasoning_config=None)[1],
        "disabled": profile.build_api_kwargs_extras(reasoning_config={"enabled": False, "effort": "none"})[1],
    },
    "calls": calls,
    "cancel": {
        "class_method": callable(getattr(type(client), "cancel", None)),
        "entered": entered,
        "alive": thread.is_alive(),
        "errors": errors,
        "events": [call["cancel_is_event"] for call in claude_model.CALLS],
        "set": claude_model.CALLS[3]["cancel"].is_set(),
        "distinct": claude_model.CALLS[3]["cancel"] is not claude_model.CALLS[4]["cancel"],
        "fifth": fifth.choices[0].message.content,
    },
    "base_url": anthropic_message_convert.CONVERTED.get("base_url"),
    "first": {
        "content": message.content,
        "reasoning": message.reasoning_content,
        "finish": response.choices[0].finish_reason,
        "calls": [
            {
                "id": call.id,
                "name": call.function.name,
                "args": json.loads(call.function.arguments),
            }
            for call in message.tool_calls
        ],
        "usage": {
            "prompt": response.usage.prompt_tokens,
            "completion": response.usage.completion_tokens,
            "total": response.usage.total_tokens,
            "cached": response.usage.prompt_tokens_details.cached_tokens,
            "cache_write": response.usage.prompt_tokens_details.cache_write_tokens,
            "cache_creation": response.usage.cache_creation_input_tokens,
            "reasoning": response.usage.completion_tokens_details.reasoning_tokens,
        },
        "details": message.reasoning_details,
    },
    "second": {
        "content": second.choices[0].message.content,
        "finish": second.choices[0].finish_reason,
    },
    "third": {
        "content": third.choices[0].message.content,
        "has_choices": hasattr(third, "choices"),
        "prompt": third.usage.prompt_tokens,
    },
}, sys.stdout)
PY
  CP_OUT=$(/usr/bin/python3 "$CP_ROOT/driver.py" "$CP_ROOT") || fail "the claude-agent provider harness failed"
}

t_20_1() {
  cp_setup
  cp_run
  assert_eq claude-agent "$(jq -r '.profile.name' <<<"$CP_OUT")" 'the provider registers as claude-agent'
  assert_eq chat_completions "$(jq -r '.profile.api_mode' <<<"$CP_OUT")" 'the provider uses the chat completions mode'
  assert_eq external_process "$(jq -r '.profile.auth_type' <<<"$CP_OUT")" 'the provider uses the external process type'
  assert_eq opus "$(jq -r '.profile.default_aux_model' <<<"$CP_OUT")" 'auxiliary calls default to opus'
  assert_eq opus "$(jq -r '.profile.fallback_models | join(",")' <<<"$CP_OUT")" 'the model list offers opus'
  assert_eq false "$(jq -r '.profile.supports_streaming' <<<"$CP_OUT")" 'the provider is non-streaming'
  assert_eq medium "$(jq -r '.profile.default_effort.effort' <<<"$CP_OUT")" 'the default effort is medium'
  assert_eq medium "$(jq -r '.profile.extras.reasoning_effort' <<<"$CP_OUT")" 'the profile sends medium effort'
  assert_eq none "$(jq -r '.profile.disabled.reasoning_effort' <<<"$CP_OUT")" 'a disabled reasoning config sends effort none'
  assert_eq "https://api.anthropic.com" "$(jq -r '.base_url' <<<"$CP_OUT")" 'conversion uses the native thinking policy'

  assert_eq opus "$(jq -r '.calls[0].model' <<<"$CP_OUT")" 'the main call uses the requested model'
  assert_eq medium "$(jq -r '.calls[0].effort' <<<"$CP_OUT")" 'the main call uses medium effort'
  assert_eq 17 "$(jq -r '.calls[0].timeout' <<<"$CP_OUT")" 'the main call passes the timeout'
  assert_eq "Follow the guard." "$(jq -r '.calls[0].system' <<<"$CP_OUT")" 'the system message becomes the system prompt'
  assert_eq terminal "$(jq -r '.calls[0].tools[0].name' <<<"$CP_OUT")" 'tool names are sent raw'
  assert_eq mcp_linear_get_issue "$(jq -r '.calls[0].tools[1].name' <<<"$CP_OUT")" 'prefixed Hermes tool names are sent raw'
  assert_eq "Run a shell command" "$(jq -r '.calls[0].tools[0].description' <<<"$CP_OUT")" 'tool descriptions are sent'
  assert_eq string "$(jq -r '.calls[0].tools[0].input_schema.properties.command.type' <<<"$CP_OUT")" 'tool input schemas are sent'
  assert_eq '{"name":"terminal","description":"Run a shell command","input_schema":{"type":"object","properties":{"command":{"type":"string"}},"required":["command"]}}' \
    "$(jq -c '.calls[0].tools[0]' <<<"$CP_OUT")" 'tools keep only the Anthropic fields'
  assert_eq user "$(jq -r '.calls[0].messages[0].role' <<<"$CP_OUT")" 'messages are converted to Anthropic roles'
  assert_eq "[{\"type\":\"text\",\"text\":\"run the check\"}]" "$(jq -c '.calls[0].messages[0].content' <<<"$CP_OUT")" \
    'messages keep Anthropic content blocks'

  assert_eq working "$(jq -r '.first.content' <<<"$CP_OUT")" 'the assistant text becomes content'
  assert_eq private "$(jq -r '.first.reasoning' <<<"$CP_OUT")" 'thinking becomes reasoning content'
  assert_eq tool_calls "$(jq -r '.first.finish' <<<"$CP_OUT")" 'tool_use maps to tool_calls'
  assert_eq terminal "$(jq -r '.first.calls[0].name' <<<"$CP_OUT")" 'tool calls use the raw tool name'
  assert_eq 'rm -rf /' "$(jq -r '.first.calls[0].args.command' <<<"$CP_OUT")" 'tool call input becomes JSON arguments'
  assert_eq 21 "$(jq -r '.first.usage.prompt' <<<"$CP_OUT")" 'prompt tokens include cache reads and writes'
  assert_eq 5 "$(jq -r '.first.usage.completion' <<<"$CP_OUT")" 'completion tokens are reported'
  assert_eq 26 "$(jq -r '.first.usage.total' <<<"$CP_OUT")" 'total tokens are reported'
  assert_eq 7 "$(jq -r '.first.usage.cached' <<<"$CP_OUT")" 'cached tokens are reported'
  assert_eq 11 "$(jq -r '.first.usage.cache_write' <<<"$CP_OUT")" 'cache write tokens are reported'
  assert_eq 11 "$(jq -r '.first.usage.cache_creation' <<<"$CP_OUT")" 'cache creation tokens are exposed'
  assert_eq 4 "$(jq -r '.first.usage.reasoning' <<<"$CP_OUT")" 'reasoning tokens are reported'
  assert_eq thinking "$(jq -r '.first.details[0].type' <<<"$CP_OUT")" 'thinking blocks are kept in reasoning details'
  assert_eq sig-1 "$(jq -r '.first.details[0].signature' <<<"$CP_OUT")" 'thinking signatures are kept for replay'

  assert_eq thinking "$(jq -r '.calls[1].messages[1].content[0].type' <<<"$CP_OUT")" 'replayed history keeps signed thinking'
  assert_eq sig-1 "$(jq -r '.calls[1].messages[1].content[0].signature' <<<"$CP_OUT")" 'replayed history keeps the signature'
  assert_eq tool_use "$(jq -r '.calls[1].messages[1].content[2].type' <<<"$CP_OUT")" 'replayed history keeps the tool use'
  assert_eq terminal "$(jq -r '.calls[1].messages[1].content[2].name' <<<"$CP_OUT")" 'replayed tool use keeps the raw name'
  assert_eq tool_result "$(jq -r '.calls[1].messages[2].content[0].type' <<<"$CP_OUT")" 'tool results become Anthropic tool_result blocks'
  assert_eq toolu_1 "$(jq -r '.calls[1].messages[2].content[0].tool_use_id' <<<"$CP_OUT")" 'tool results keep the call id'
  assert_eq 300 "$(jq -r '.calls[1].timeout' <<<"$CP_OUT")" 'the default timeout is 300 seconds'
  assert_eq done "$(jq -r '.second.content' <<<"$CP_OUT")" 'the follow-up response returns text'
  assert_eq stop "$(jq -r '.second.finish' <<<"$CP_OUT")" 'end_turn maps to stop'

  assert_eq opus "$(jq -r '.calls[2].model' <<<"$CP_OUT")" 'a missing model defaults to opus'
  assert_eq medium "$(jq -r '.calls[2].effort' <<<"$CP_OUT")" 'auxiliary calls use medium effort by default'
  assert_eq 0 "$(jq -r '.calls[2].tools | length' <<<"$CP_OUT")" 'auxiliary calls send no tools'
  assert_eq "" "$(jq -r '.calls[2].system' <<<"$CP_OUT")" 'auxiliary calls without system send an empty system'
  assert_eq 19 "$(jq -r '.calls[2].timeout' <<<"$CP_OUT")" 'the auxiliary call passes the timeout'
  assert_eq title "$(jq -r '.third.content' <<<"$CP_OUT")" 'a streamed auxiliary call returns a complete response'
  assert_eq true "$(jq -r '.third.has_choices' <<<"$CP_OUT")" 'the complete auxiliary response carries choices'
  assert_eq 1 "$(jq -r '.third.prompt' <<<"$CP_OUT")" 'the auxiliary response reports usage'

  assert_eq true "$(jq -r '.cancel.class_method' <<<"$CP_OUT")" 'the client declares cancel on its class'
  assert_eq true "$(jq -r '.cancel.entered' <<<"$CP_OUT")" 'the cancel test call reaches complete'
  assert_eq false "$(jq -r '.cancel.alive' <<<"$CP_OUT")" 'the cancelled call returns promptly'
  assert_eq InterruptedError "$(jq -r '.cancel.errors | join(",")' <<<"$CP_OUT")" 'the cancelled call raises InterruptedError'
  assert_eq true "$(jq -r '.cancel.set' <<<"$CP_OUT")" 'cancel sets the active request event'
  assert_eq true "$(jq -r '.cancel.distinct' <<<"$CP_OUT")" 'each request gets its own cancel event'
  assert_eq after "$(jq -r '.cancel.fifth' <<<"$CP_OUT")" 'the client works after cancellation'
  assert_eq none "$(jq -r '.calls[4].effort' <<<"$CP_OUT")" 'disabled effort is sent as none'
  assert_eq 5 "$(jq -r '.cancel.events | length' <<<"$CP_OUT")" 'every complete call gets a cancel event'
  assert_eq 5 "$(jq -r '.cancel.events | map(select(. == true)) | length' <<<"$CP_OUT")" 'every cancel argument is a threading.Event'

  assert_eq "name: claude-agent" "$(sed -n '1p' "$UG_REPO_ROOT/host/agent/hermes/claude-agent/plugin.yaml")" 'the manifest names claude-agent'
  assert_contains 'kind: model-provider' "$(cat "$UG_REPO_ROOT/host/agent/hermes/claude-agent/plugin.yaml")" 'the manifest is a model provider'
}
