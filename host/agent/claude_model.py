import copy
import hashlib
import json
import math
import os
import re
import signal
import subprocess
import sys
import tempfile
import threading
from contextlib import suppress
from pathlib import Path

_PREFIX = "mcp__ug__"
_ALLOWED_ENV = (
    "HOME",
    "USER",
    "LOGNAME",
    "PATH",
    "SHELL",
    "TMPDIR",
    "LANG",
    "LC_ALL",
    "LC_CTYPE",
    "TERM",
    "TZ",
)
_FLAGS = {
    "ENABLE_TOOL_SEARCH": "false",
    "CLAUDE_CODE_MAX_RETRIES": "0",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1",
    "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1",
    "CLAUDE_CODE_DISABLE_FILE_MENTIONS": "1",
    "DISABLE_AUTOUPDATER": "1",
}


def _tools(tools):
    manifest = []
    names = {}
    reverse = {}
    for tool in tools:
        if not isinstance(tool, dict):
            raise ValueError("each tool must be an object")
        name = tool.get("name")
        if not isinstance(name, str) or not re.fullmatch(r"[A-Za-z0-9_-]{1,64}", name) or name in names:
            raise ValueError("tool names must be unique ASCII identifiers of at most 64 characters")
        description = tool.get("description", "")
        schema = tool.get("input_schema", {"type": "object", "properties": {}})
        if not isinstance(description, str) or not isinstance(schema, dict):
            raise ValueError("tool description must be a string and input_schema an object")
        wire = name if len(_PREFIX) + len(name) <= 64 else name[:46] + "_" + hashlib.sha256(name.encode("utf-8")).hexdigest()[:8]
        if wire in reverse:
            raise ValueError(f"tool name collision: {name!r} and {reverse[wire]!r} map to {wire!r}")
        names[name] = wire
        reverse[wire] = name
        manifest.append({"name": wire, "description": description, "inputSchema": copy.deepcopy(schema)})
    return manifest, names, reverse


def _wire_name(name, names, reverse):
    if name in names:
        return _PREFIX + names[name]
    if name in reverse:
        return _PREFIX + name
    if name.startswith(_PREFIX):
        bare = name[len(_PREFIX):]
        if bare in names:
            return _PREFIX + names[bare]
    return name


def _host_name(name, names, reverse):
    if name.startswith(_PREFIX):
        bare = name[len(_PREFIX):]
        return reverse.get(bare, bare)
    return reverse.get(name, name)


def _frames(messages, names, reverse):
    if not isinstance(messages, (list, tuple)):
        raise ValueError("messages must be a list of messages")
    frames = []
    for message in messages:
        if not isinstance(message, dict) or message.get("role") not in ("user", "assistant"):
            raise ValueError("each message must be an object with role user or assistant")
        role = message["role"]
        content = message.get("content")
        if isinstance(content, str):
            blocks = [{"type": "text", "text": content}] if content else []
        elif isinstance(content, list):
            blocks = copy.deepcopy(content)
        else:
            raise ValueError("message content must be a string or a list of content blocks")
        if not all(isinstance(block, dict) and isinstance(block.get("type"), str) for block in blocks):
            raise ValueError("content blocks must be objects with a string type")
        if role == "assistant":
            for block in blocks:
                if block.get("type") == "tool_use" and isinstance(block.get("name"), str):
                    block["name"] = _wire_name(block["name"], names, reverse)
        if role == "user" and frames and frames[-1]["type"] == "user":
            frames[-1]["message"]["content"].extend(blocks)
        else:
            frames.append({"type": role, "message": {"role": role, "content": blocks}})
    if not frames or frames[-1]["type"] != "user" or not frames[-1]["message"]["content"]:
        raise ValueError("messages must end with a non-empty user message")
    for frame in frames[:-1]:
        if frame["type"] == "user":
            frame["shouldQuery"] = False
    frames[-1]["text_not_typed"] = True
    return frames


def _env(extra=None):
    env = {key: os.environ[key] for key in _ALLOWED_ENV if os.environ.get(key)}
    name = env.get("USER") or env.get("LOGNAME")
    if not name or not env.get("HOME"):
        try:
            import pwd
            entry = pwd.getpwuid(os.getuid())
            name = name or entry.pw_name
            env.setdefault("HOME", entry.pw_dir)
        except KeyError:
            pass
    if name:
        env["USER"] = name
        env["LOGNAME"] = name
    env.setdefault("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
    env.update(_FLAGS)
    if extra:
        env.update(extra)
    return env


def _kill(proc):
    with suppress(OSError):
        os.killpg(proc.pid, signal.SIGKILL)
    with suppress(subprocess.TimeoutExpired):
        proc.wait(timeout=5)
    for pipe in (proc.stdin, proc.stdout):
        if pipe is not None:
            with suppress(OSError):
                pipe.close()


def _run(command, frames, cwd, timeout, names, reverse, cancel, env_extra):
    if cancel is not None and cancel.is_set():
        raise InterruptedError("claude_model: cancelled")
    try:
        proc = subprocess.Popen(
            command,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
            cwd=str(cwd),
            env=_env(env_extra),
            start_new_session=True,
        )
    except OSError as exc:
        raise RuntimeError(f"claude_model: cannot start claude: {exc}") from exc

    timed_out = threading.Event()
    timeout_error = f"claude_model: timed out after {timeout} seconds"
    stop_watch = threading.Event()

    def expire():
        timed_out.set()
        with suppress(OSError):
            os.killpg(proc.pid, signal.SIGKILL)

    def watch_cancel():
        while not stop_watch.is_set():
            if cancel.wait(0.05):
                if not stop_watch.is_set():
                    with suppress(OSError):
                        os.killpg(proc.pid, signal.SIGKILL)
                return

    def interrupted():
        if cancel is not None and cancel.is_set():
            raise InterruptedError("claude_model: cancelled")

    timer = threading.Timer(timeout, expire)
    timer.daemon = True
    timer.start()
    watcher = None
    if cancel is not None:
        watcher = threading.Thread(target=watch_cancel, daemon=True)
        watcher.start()

    def exit_code():
        code = proc.poll()
        if code is None:
            with suppress(subprocess.TimeoutExpired):
                code = proc.wait(timeout=1)
        return code

    def send(frame):
        interrupted()
        if timed_out.is_set():
            raise TimeoutError(timeout_error)
        try:
            proc.stdin.write(json.dumps(frame, ensure_ascii=False, allow_nan=False) + "\n")
            proc.stdin.flush()
        except (OSError, ValueError) as exc:
            interrupted()
            if timed_out.is_set():
                raise TimeoutError(timeout_error) from exc
            raise RuntimeError(f"claude_model: claude stopped reading input (exit {exit_code()})") from exc

    def receive():
        while True:
            interrupted()
            if timed_out.is_set():
                raise TimeoutError(timeout_error)
            line = proc.stdout.readline()
            if not line:
                interrupted()
                if timed_out.is_set():
                    raise TimeoutError(timeout_error)
                return None
            if not line.strip():
                continue
            try:
                event = json.loads(line)
            except ValueError as exc:
                raise RuntimeError("claude_model: invalid stream-json output") from exc
            if not isinstance(event, dict):
                raise RuntimeError("claude_model: invalid stream-json output")
            return event

    try:
        for frame in frames:
            send(frame)
            if frame.get("shouldQuery") is False:
                while True:
                    event = receive()
                    if event is None:
                        raise RuntimeError(f"claude_model: claude exited before history replay acknowledgment (exit {exit_code()})")
                    if event.get("type") == "result":
                        if event.get("num_turns") != 0 or event.get("is_error"):
                            raise RuntimeError("claude_model: history replay failed")
                        break
        with suppress(OSError):
            proc.stdin.close()
        assistants = []
        final = None
        native_error = None
        while True:
            event = receive()
            if event is None:
                break
            kind = event.get("type")
            if kind == "assistant":
                message = event.get("message")
                error = event.get("error") or (message.get("error") if isinstance(message, dict) else None)
                if error:
                    detail = ""
                    if isinstance(message, dict) and isinstance(message.get("content"), list):
                        detail = "".join(str(block.get("text", "")) for block in message["content"] if isinstance(block, dict) and block.get("type") == "text")
                    native_error = (error, detail or str(error))
                elif isinstance(message, dict):
                    assistants.append(message)
            elif kind == "result":
                final = event
                break
        if native_error:
            raise RuntimeError(f"claude_model: claude error ({native_error[0]}): {native_error[1]} (exit {exit_code()})")
        if final is None:
            raise RuntimeError(f"claude_model: claude exited before a result event (exit {exit_code()})")
        blocks = []
        for assistant in assistants:
            content = assistant.get("content")
            if not isinstance(content, list):
                raise RuntimeError(f"claude_model: claude assistant message has no content list (exit {exit_code()})")
            blocks.extend(copy.deepcopy(content))
        has_tool_use = any(isinstance(block, dict) and block.get("type") == "tool_use" for block in blocks)
        subtype = final.get("subtype")
        if not ((subtype == "success" and not final.get("is_error")) or (subtype == "error_max_turns" and has_tool_use)):
            raise RuntimeError(f"claude_model: claude request failed: {subtype} (exit {exit_code()})")
        if not assistants:
            raise RuntimeError(f"claude_model: claude returned no assistant message (exit {exit_code()})")
        for block in blocks:
            if isinstance(block, dict) and block.get("type") == "tool_use" and isinstance(block.get("name"), str):
                block["name"] = _host_name(block["name"], names, reverse)
        usage = None
        for item in assistants + [final]:
            candidate = item.get("usage")
            if isinstance(candidate, dict) and all(type(candidate.get(key)) in (int, float) for key in ("input_tokens", "output_tokens")):
                usage = candidate
                break
        if usage is None:
            raise RuntimeError(f"claude_model: claude response missing complete token usage (exit {exit_code()})")
        message = copy.deepcopy(assistants[-1])
        message.setdefault("role", "assistant")
        message["content"] = blocks
        message["usage"] = copy.deepcopy(usage)
        interrupted()
        return message
    finally:
        timer.cancel()
        if timer.is_alive():
            timer.join(timeout=1)
        stop_watch.set()
        if watcher is not None:
            watcher.join(timeout=1)
        _kill(proc)


def _mcp(manifest_path):
    manifest = json.loads(Path(manifest_path).read_text(encoding="utf-8"))
    for line in sys.stdin:
        if not line.strip():
            continue
        request = json.loads(line)
        if "id" not in request:
            continue
        method = request.get("method")
        if method == "initialize":
            result = {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}}, "serverInfo": {"name": "ug-inert", "version": "1"}}
        elif method == "tools/list":
            result = {"tools": manifest}
        elif method == "tools/call":
            result = {"isError": True, "content": [{"type": "text", "text": "Denied: tools are inert; the caller runs them."}]}
        elif method == "ping":
            result = {}
        else:
            print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": {"code": -32601, "message": "method not found"}}), flush=True)
            continue
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)


def complete(*, model, messages, tools=(), system="", effort=None, timeout=300, cancel=None):
    if not isinstance(model, str) or not model.strip():
        raise ValueError("model is required")
    if not isinstance(system, str):
        raise ValueError("system must be a string")
    if effort is not None and (not isinstance(effort, str) or not effort.strip()):
        raise ValueError("effort must be a non-empty string or None")
    if isinstance(timeout, bool) or not isinstance(timeout, (int, float)) or not math.isfinite(timeout) or timeout <= 0:
        raise ValueError("timeout must be positive seconds")
    if cancel is not None and not (callable(getattr(cancel, "is_set", None)) and callable(getattr(cancel, "wait", None))):
        raise ValueError("cancel must be a threading.Event or None")
    thinking_off = effort is not None and effort.strip().lower() == "none"
    manifest, names, reverse = _tools(tools)
    frames = _frames(messages, names, reverse)
    script = Path(__file__).resolve()
    claude = script.parent / "bin" / "claude"
    if not claude.is_file() or not os.access(claude, os.X_OK):
        raise RuntimeError(f"claude_model: no executable {claude}")
    with tempfile.TemporaryDirectory(prefix="ug-claude-model-") as tmp:
        root = Path(tmp)
        system_path = root / "system.md"
        settings_path = root / "settings.json"
        system_path.write_text(system, encoding="utf-8")
        settings_path.write_text("{}", encoding="utf-8")
        if manifest:
            manifest_path = root / "tools.json"
            manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, allow_nan=False), encoding="utf-8")
            mcp = {"mcpServers": {"ug": {"command": sys.executable, "args": [str(script), "--inert-mcp", str(manifest_path)]}}}
        else:
            mcp = {"mcpServers": {}}
        command = [
            str(claude), "-p", "--model", model,
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--tools", "",
            "--system-prompt-file", str(system_path),
            "--settings", str(settings_path),
            "--setting-sources", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--max-turns", "1",
            "--permission-mode", "dontAsk",
            "--no-session-persistence",
            "--mcp-config", json.dumps(mcp, separators=(",", ":")),
        ]
        if effort is not None and not thinking_off:
            command += ["--effort", effort]
        env_extra = {"MAX_THINKING_TOKENS": "0"} if thinking_off else None
        return _run(command, frames, script.parent, timeout, names, reverse, cancel, env_extra)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--inert-mcp":
        _mcp(sys.argv[2])
    else:
        sys.stderr.write("usage: claude_model.py --inert-mcp MANIFEST\n")
        sys.exit(2)
