#!/usr/bin/env python3
import json
import os
import subprocess
import sys
from pathlib import Path

TIMEOUT_SECONDS = 8


def block(reason):
    sys.stdout.write(json.dumps({
        "decision": "block",
        "reason": reason,
        "action": "block",
        "message": reason,
    }, ensure_ascii=False) + "\n")


def emit(payload):
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")


def map_tool(tool_name, args):
    if tool_name in ("terminal", "run_command"):
        command = args.get("command", args.get("CommandLine", ""))
        return "run_command", {"CommandLine": str(command)}
    if tool_name in ("execute_code", "run_workflow"):
        code = args.get("code", args.get("Script", ""))
        return "run_workflow", {"Script": str(code)}
    if tool_name == "patch":
        patch = args.get("patch")
        if isinstance(patch, str) and patch:
            return "edit", {"input": patch}
        return None
    if tool_name == "edit":
        return "edit", args
    if tool_name == "skill_manage":
        operations = args.get("operations")
        if isinstance(operations, list):
            for operation in operations:
                if isinstance(operation, dict) and operation.get("action") in ("delete", "remove_file"):
                    return "edit", {"edits": [{"op": "delete"}]}
        if args.get("action") in ("delete", "remove_file"):
            return "edit", {"edits": [{"op": "delete"}]}
        return None
    return None


def agy_reason(tool_name, args, cwd):
    code = Path(__file__).resolve().parents[1]
    omp = code / "bin/omp"
    guard = code / "agy-plugins/underground/hooks/guard.mjs"
    if not omp.exists() or not guard.exists():
        return "underground guard: shared agy rules are missing; run host/bin/ug-agent-setup"
    env = dict(os.environ)
    env["BUN_BE_BUN"] = "1"
    payload = json.dumps({"toolCall": {"name": tool_name, "args": args}}, ensure_ascii=False)
    try:
        proc = subprocess.run(
            [str(omp), str(guard)],
            input=payload,
            text=True,
            capture_output=True,
            env=env,
            cwd=cwd,
            timeout=TIMEOUT_SECONDS,
        )
    except Exception as error:
        return f"underground guard: cannot run shared agy rules: {error}"
    if proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        return f"underground guard: shared agy rules failed: {detail or proc.returncode}"
    try:
        result = json.loads(proc.stdout)
    except Exception:
        return "underground guard: shared agy rules returned unreadable output"
    if not isinstance(result, dict):
        return "underground guard: shared agy rules returned an unexpected decision"
    if result.get("decision") == "allow":
        return None
    if result.get("decision") == "deny":
        return str(result.get("reason") or "underground guard: blocked by shared agy rules")
    return "underground guard: shared agy rules returned an unexpected decision"


def prompt_context():
    home = Path.home()
    sections = []
    for name in ("AGENTS.md", "RULES.md", "WATCHDOG.md"):
        try:
            text = (home / ".agents" / name).read_text(encoding="utf-8").strip()
        except OSError:
            continue
        if text:
            sections.append(f"## {name}\n\n{text}")
    if not sections:
        return None
    return "# Underground instructions\n\n" + "\n\n".join(sections)


def main():
    try:
        payload = json.loads(sys.stdin.read())
    except Exception:
        block("underground guard: unreadable hook payload")
        return
    if not isinstance(payload, dict):
        block("underground guard: unreadable hook payload")
        return
    event = payload.get("hook_event_name")
    if event == "pre_llm_call":
        context = prompt_context()
        emit({"context": context} if context else {})
        return
    if event not in (None, "", "pre_tool_call"):
        emit({})
        return
    tool_name = str(payload.get("tool_name") or "")
    tool_input = payload.get("tool_input")
    if not isinstance(tool_input, dict):
        tool_input = payload.get("args")
    args = tool_input if isinstance(tool_input, dict) else {}
    mapped = map_tool(tool_name, args)
    if mapped is None:
        emit({})
        return
    cwd = payload.get("cwd")
    workdir = cwd if isinstance(cwd, str) and os.path.isdir(cwd) else None
    reason = agy_reason(mapped[0], mapped[1], workdir)
    if reason:
        block(reason)
        return
    emit({})


if __name__ == "__main__":
    main()
