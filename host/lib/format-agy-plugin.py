#!/usr/bin/env python3
import json
import os
import re
import shlex
import shutil
import sys
from pathlib import Path

TOOL_MAP = {
    "read": "read_file",
    "write": "write_file",
    "edit": "edit_file",
    "bash": "run_command",
    "shell": "run_command",
    "grep": "run_command",
    "glob": "run_command",
}

READ_ONLY_TOOLS = {
    "read",
    "grep",
    "glob",
    "read_file",
    "view_file",
    "grep_search",
    "find_by_name",
    "list_dir",
}

EXT_RE = re.compile(r"\.(?:ts|js|mjs)$")
TEST_RE = re.compile(r"\.test\.")
FRONTMATTER_RE = re.compile(r"^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$")


def normalize_agent_markdown(raw: str) -> str:
    match = FRONTMATTER_RE.match(raw)
    if not match:
        return raw
    frontmatter, body = match.group(1), match.group(2)
    out = []
    has_model = False
    has_policy = False
    thinking_level = ""
    read_only = False

    for line in frontmatter.splitlines():
        if re.match(r"^model\s*:", line):
            has_model = True
        if re.match(r"^commandExecutionPolicy\s*:", line):
            has_policy = True

        thinking_match = re.match(r"^thinking-level\s*:\s*(\S+)\s*$", line)
        if thinking_match:
            thinking_level = thinking_match.group(1).lower()
            continue

        inline_tools = re.match(r"^tools\s*:\s*(.+)$", line)
        if inline_tools:
            value = inline_tools.group(1).strip()
            if value and not value.startswith("["):
                raw_tools = [t.strip() for t in value.split(",") if t.strip()]
                read_only = bool(raw_tools) and all(t in READ_ONLY_TOOLS for t in raw_tools)
                seen = set()
                mapped = []
                for t in raw_tools:
                    m = TOOL_MAP.get(t, t)
                    if m not in seen:
                        seen.add(m)
                        mapped.append(m)
                out.append("tools:")
                for tool in mapped:
                    out.append(f"  - {tool}")
                continue

        out.append(line)

    if not has_model and thinking_level in ("high", "xhigh", "max"):
        out.append("model: pro")
    if not has_policy and read_only:
        out.append("commandExecutionPolicy: sandbox")

    return "---\n" + "\n".join(out) + "\n---\n" + body


def copy_tree(src: Path, dst: Path) -> None:
    if src.is_dir():
        shutil.copytree(src, dst, dirs_exist_ok=True)
    else:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)


def copy_agents(src_agents: Path, dst_agents: Path) -> None:
    if not src_agents.exists():
        return
    dst_agents.mkdir(parents=True, exist_ok=True)
    for entry in sorted(src_agents.iterdir(), key=lambda p: p.name):
        target = dst_agents / entry.name
        if entry.is_dir():
            copy_tree(entry, target)
            agent_md = target / "agent.md"
            if agent_md.is_file():
                agent_md.write_text(normalize_agent_markdown(agent_md.read_text(encoding="utf-8")), encoding="utf-8")
        elif entry.name.endswith(".md"):
            target.write_text(normalize_agent_markdown(entry.read_text(encoding="utf-8")), encoding="utf-8")
        else:
            copy_tree(entry, target)


def write_json(path: Path, data: object) -> None:
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def format_native_plugin(src_dir: Path, out_dir: Path) -> None:
    copy_tree(src_dir, out_dir)
    if (src_dir / "agents").is_dir():
        copy_agents(src_dir / "agents", out_dir / "agents")


def format_claude_plugin(src_dir: Path, out_dir: Path, plugin_name: str) -> None:
    claude_meta = json.loads((src_dir / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
    name = claude_meta.get("name") if isinstance(claude_meta.get("name"), str) and claude_meta.get("name") else plugin_name
    version = claude_meta.get("version") if isinstance(claude_meta.get("version"), str) and claude_meta.get("version") else "1.0.0"
    manifest = {"name": name, "version": version}
    if isinstance(claude_meta.get("description"), str) and claude_meta["description"]:
        manifest["description"] = claude_meta["description"]
    if claude_meta.get("author"):
        manifest["author"] = claude_meta["author"]
    if isinstance(claude_meta.get("homepage"), str) and claude_meta["homepage"]:
        manifest["homepage"] = claude_meta["homepage"]
    if claude_meta.get("repository"):
        manifest["repository"] = claude_meta["repository"]
    write_json(out_dir / "plugin.json", manifest)

    for dirname in ("skills", "rules", "assets"):
        src = src_dir / dirname
        if src.exists():
            copy_tree(src, out_dir / dirname)
    copy_agents(src_dir / "agents", out_dir / "agents")

    for filename in ("mcp_config.json", "hooks.json", "NOTICE", "LICENSE"):
        src = src_dir / filename
        if src.is_file():
            shutil.copy2(src, out_dir / filename)
    nested_hooks = src_dir / "hooks" / "hooks.json"
    if not (out_dir / "hooks.json").exists() and nested_hooks.is_file():
        shutil.copy2(nested_hooks, out_dir / "hooks.json")
        copy_tree(src_dir / "hooks", out_dir / "hooks")


def format_agent_config(src_dir: Path, out_dir: Path, plugin_name: str, root: str) -> None:
    write_json(
        out_dir / "plugin.json",
        {
            "name": plugin_name,
            "version": "1.0.0",
            "description": f"Synced from {plugin_name}",
        },
    )

    preferred_order = ["AGENTS.md", "RULES.md", "WATCHDOG.md"]
    skip_docs = {"README.md", "CHANGELOG.md", "LICENSE.md"}
    top_files = [
        p.name
        for p in src_dir.iterdir()
        if p.is_file() and p.name.endswith(".md") and p.name not in skip_docs
    ]
    ordered = [n for n in preferred_order if n in top_files] + sorted(
        n for n in top_files if n not in preferred_order
    )

    rule_sections = []
    for name in ordered:
        text = (src_dir / name).read_text(encoding="utf-8").strip()
        if not text:
            continue
        if name == "AGENTS.md" or re.match(r"^#\s+", text):
            rule_sections.append(text)
        else:
            rule_sections.append(f"# {name[:-3]}\n\n{text}")
    if rule_sections:
        (out_dir / "rules").mkdir(parents=True, exist_ok=True)
        (out_dir / "rules" / "AGENTS.md").write_text("\n\n---\n\n".join(rule_sections) + "\n", encoding="utf-8")

    src_rules = src_dir / "rules"
    if src_rules.is_dir():
        (out_dir / "rules").mkdir(parents=True, exist_ok=True)
        for entry in sorted(src_rules.iterdir(), key=lambda p: p.name):
            if entry.name == "AGENTS.md" and rule_sections:
                continue
            copy_tree(entry, out_dir / "rules" / entry.name)

    for dirname in ("skills", "assets"):
        src = src_dir / dirname
        if src.exists():
            copy_tree(src, out_dir / dirname)
    copy_agents(src_dir / "agents", out_dir / "agents")

    src_mcp = src_dir / "mcp_config.json"
    if src_mcp.is_file():
        shutil.copy2(src_mcp, out_dir / "mcp_config.json")

    src_ext = src_dir / "extensions"
    if src_ext.is_dir():
        ext_files = sorted(
            p.name
            for p in src_ext.iterdir()
            if p.is_file()
            and not p.name.startswith(".")
            and EXT_RE.search(p.name)
            and not TEST_RE.search(p.name)
        )
        if ext_files:
            dst_ext = out_dir / "extensions"
            dst_hooks = out_dir / "hooks"
            dst_ext.mkdir(parents=True, exist_ok=True)
            dst_hooks.mkdir(parents=True, exist_ok=True)
            for filename in ext_files:
                shutil.copy2(src_ext / filename, dst_ext / filename)
            runner = dst_hooks / "run-extensions.sh"
            omp_bin = shlex.quote(f"{root}/code/bin/omp")
            hook_bridge = shlex.quote(f"{root}/code/bin/agy-omp-ext-hook.mjs")
            runner.write_text(
                f"#!/bin/bash\nset -euo pipefail\nexec env BUN_BE_BUN=1 {omp_bin} {hook_bridge} ./extensions\n",
                encoding="utf-8",
            )
            os.chmod(runner, 0o755)
            write_json(
                out_dir / "hooks.json",
                {
                    f"{plugin_name}-extensions": {
                        "PreToolUse": [
                            {
                                "matcher": "run_command|write_file|edit_file|write_to_file|replace_file_content|multi_replace_file_content",
                                "hooks": [
                                    {
                                        "type": "command",
                                        "command": "./hooks/run-extensions.sh",
                                        "timeout": 10,
                                    }
                                ],
                            }
                        ]
                    }
                },
            )


def main() -> int:
    if len(sys.argv) != 5:
        sys.stderr.write("usage: format-agy-plugin.py <src-dir> <out-dir> <plugin-name> <root>\n")
        return 64
    src_dir = Path(sys.argv[1])
    out_dir = Path(sys.argv[2])
    plugin_name = sys.argv[3]
    root = sys.argv[4]

    out_dir.mkdir(parents=True, exist_ok=True)
    if (
        (src_dir / "plugin.json").is_file()
        or (src_dir / ".antigravity-plugin" / "plugin.json").is_file()
        or (src_dir / ".gemini-plugin" / "plugin.json").is_file()
    ):
        format_native_plugin(src_dir, out_dir)
    elif (src_dir / ".claude-plugin" / "plugin.json").is_file():
        format_claude_plugin(src_dir, out_dir, plugin_name)
    else:
        format_agent_config(src_dir, out_dir, plugin_name, root)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
