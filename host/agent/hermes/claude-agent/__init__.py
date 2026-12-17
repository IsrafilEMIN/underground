import asyncio
import copy
import inspect
import json
import sys
import threading
import uuid
from types import SimpleNamespace

from agent.anthropic_message_convert import convert_messages_to_anthropic, convert_tools_to_anthropic
from providers import register_provider
from providers.base import ProviderProfile

DEFAULT_MODEL = "opus"
DEFAULT_EFFORT = "medium"
EFFORTS = ("none", "low", "medium", "high", "xhigh", "max")
EFFORT_ALIASES = {"minimal": "low", "ultra": "max"}
STOP_REASONS = {
    "end_turn": "stop", "stop_sequence": "stop", "tool_use": "tool_calls",
    "max_tokens": "length", "model_context_window_exceeded": "length", "refusal": "content_filter",
}


class _Object(SimpleNamespace):
    def model_dump(self, **_):
        return _plain(self)


def _plain(value):
    if isinstance(value, _Object):
        return {key: _plain(item) for key, item in vars(value).items()}
    if isinstance(value, dict):
        return {key: _plain(item) for key, item in value.items()}
    return [_plain(item) for item in value] if isinstance(value, list) else copy.deepcopy(value)


def _obj(value):
    if isinstance(value, dict):
        return _Object(**{key: copy.deepcopy(item) if key == "reasoning_details" else _obj(item) for key, item in value.items()})
    return [_obj(item) for item in value] if isinstance(value, list) else value


def _effort(value):
    if value is None:
        return "none"
    if not isinstance(value, str):
        return DEFAULT_EFFORT
    text = value.strip().lower()
    if text in EFFORT_ALIASES:
        return EFFORT_ALIASES[text]
    return text if text in EFFORTS else DEFAULT_EFFORT


def _response(message, model):
    blocks = message.get("content") if isinstance(message.get("content"), list) else []
    text = "".join(block.get("text", "") for block in blocks if block.get("type") == "text") or None
    thinking = [copy.deepcopy(block) for block in blocks if block.get("type") in ("thinking", "redacted_thinking")]
    reasoning = "".join(block.get("thinking", "") for block in thinking if block.get("type") == "thinking") or None
    calls = [
        {
            "id": block.get("id") or "toolu_" + uuid.uuid4().hex[:24],
            "type": "function",
            "function": {"name": block.get("name", ""),
                         "arguments": json.dumps(block.get("input") or {}, separators=(",", ":"), ensure_ascii=False)},
        }
        for block in blocks if block.get("type") == "tool_use"
    ]
    stop = message.get("stop_reason")
    finish = STOP_REASONS.get(stop) or ("tool_calls" if calls else "stop")
    if finish == "stop" and calls:
        finish = "tool_calls"
    if stop == "refusal":
        calls = []
        finish = "content_filter"
    out = {"role": "assistant", "content": text, "tool_calls": calls or None, "reasoning_content": reasoning}
    if thinking:
        out["reasoning_details"] = thinking
    if stop == "refusal":
        out["refusal"] = text or "provider refusal"
    usage = message.get("usage") if isinstance(message.get("usage"), dict) else {}
    cached = int(usage.get("cache_read_input_tokens") or 0)
    created = int(usage.get("cache_creation_input_tokens") or 0)
    prompt = int(usage.get("input_tokens") or 0) + cached + created
    completion = int(usage.get("output_tokens") or 0)
    details = usage.get("output_tokens_details") if isinstance(usage.get("output_tokens_details"), dict) else {}
    return _obj({
        "id": str(message.get("id") or "claude-agent-" + uuid.uuid4().hex), "model": model, "object": "chat.completion",
        "choices": [{"index": 0, "message": out, "finish_reason": finish}],
        "usage": {
            "prompt_tokens": prompt, "completion_tokens": completion, "total_tokens": prompt + completion,
            "prompt_tokens_details": {"cached_tokens": cached, "cache_write_tokens": created},
            "cache_creation_input_tokens": created,
            "completion_tokens_details": {"reasoning_tokens": int(details.get("thinking_tokens") or 0)},
        },
    })


class ClaudeAgentClient:
    HERMES_SKIP_TRANSPORT_WRAP = True
    HERMES_SKIP_ASYNC_WRAP = True

    def __init__(self, **_):
        self.api_key = "external-process"
        self.base_url = "process://claude-agent"
        self._lock = threading.Lock()
        self._active = set()
        self.chat = SimpleNamespace(completions=SimpleNamespace(create=self.create))

    def close(self):
        return None

    def cancel(self):
        with self._lock:
            active = tuple(self._active)
        for event in active:
            event.set()

    def create(self, **kwargs):
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            pass
        else:
            caller = sys._getframe(1).f_code.co_flags
            if caller & (inspect.CO_COROUTINE | inspect.CO_ASYNC_GENERATOR | inspect.CO_ITERABLE_COROUTINE):
                return self._acreate(**kwargs)
        return self._create(**kwargs)

    async def _acreate(self, **kwargs):
        return await asyncio.to_thread(self._create, **kwargs)

    def _create(self, **kwargs):
        import claude_model
        raw_model = kwargs.get("model")
        model = raw_model.strip() if isinstance(raw_model, str) and raw_model.strip() else DEFAULT_MODEL
        system, messages = convert_messages_to_anthropic(
            kwargs.get("messages") or [], base_url="https://api.anthropic.com", model=model,
        )
        if isinstance(system, list):
            system = "\n".join(block.get("text", "") for block in system if isinstance(block, dict))
        timeout = kwargs.get("timeout")
        if not isinstance(timeout, (int, float)) or isinstance(timeout, bool) or timeout <= 0:
            timeout = 300
        cancel = threading.Event()
        with self._lock:
            self._active.add(cancel)
        try:
            message = claude_model.complete(
                model=model, messages=messages, tools=convert_tools_to_anthropic(kwargs.get("tools") or []),
                system=system or "", effort=_effort(kwargs.get("reasoning_effort", DEFAULT_EFFORT)),
                timeout=timeout, cancel=cancel,
            )
        finally:
            with self._lock:
                self._active.discard(cancel)
        return _response(message, raw_model if isinstance(raw_model, str) and raw_model else model)


class ClaudeAgentProfile(ProviderProfile):
    def default_reasoning_config(self, model=None):
        return {"enabled": True, "effort": DEFAULT_EFFORT}

    def build_api_kwargs_extras(self, *, reasoning_config=None, **context):
        if isinstance(reasoning_config, dict):
            if reasoning_config.get("enabled") is False:
                return {}, {"reasoning_effort": "none"}
            return {}, {"reasoning_effort": _effort(reasoning_config.get("effort") or DEFAULT_EFFORT)}
        return {}, {"reasoning_effort": DEFAULT_EFFORT}

    def supported_reasoning_efforts(self, model=None):
        return EFFORTS

    def create_client(self, **client_kwargs):
        return ClaudeAgentClient(**client_kwargs)


profile = ClaudeAgentProfile(
    name="claude-agent", display_name="Claude Agent",
    description="Claude Agent — Claude CLI through the pinned login",
    api_mode="chat_completions", auth_type="external_process", supports_streaming=False,
    supports_health_check=False, supports_model_listing=False, base_url="process://claude-agent",
    process_command="claude", default_aux_model=DEFAULT_MODEL, fallback_models=(DEFAULT_MODEL,),
    native_reasoning_details_type="claude-agent.native_assistant",
)
register_provider(profile)
