import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import { basename, join } from "node:path";

const TOOL_MAP: Record<string, string> = {
  read: "read_file",
  write: "write_file",
  edit: "edit_file",
  bash: "run_command",
  shell: "run_command",
  grep: "run_command",
  glob: "run_command",
};

const READ_ONLY_TOOLS = new Set([
  "read",
  "grep",
  "glob",
  "read_file",
  "view_file",
  "grep_search",
  "find_by_name",
  "list_dir",
]);

function shellQuote(value: string): string {
  return `'${value.replace(/'/g, `'\\''`)}'`;
}

function normalizeAgentMarkdown(raw: string): string {
  const match = raw.match(/^---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/);
  if (!match) return raw;
  const frontmatter = match[1];
  const body = match[2];
  const lines = frontmatter.split(/\r?\n/);
  const out: string[] = [];
  let hasModel = false;
  let hasPolicy = false;
  let thinkingLevel = "";
  let readOnly = false;
  let sawTools = false;

  for (const line of lines) {
    if (/^model\s*:/.test(line)) hasModel = true;
    if (/^commandExecutionPolicy\s*:/.test(line)) hasPolicy = true;

    const thinkingMatch = line.match(/^thinking-level\s*:\s*(\S+)\s*$/);
    if (thinkingMatch) {
      thinkingLevel = thinkingMatch[1].toLowerCase();
      continue;
    }

    const inlineTools = line.match(/^tools\s*:\s*(.+)$/);
    if (inlineTools) {
      const value = inlineTools[1].trim();
      if (value && !value.startsWith("[")) {
        const rawTools = value
          .split(",")
          .map((t) => t.trim())
          .filter(Boolean);
        sawTools = rawTools.length > 0;
        readOnly = sawTools && rawTools.every((t) => READ_ONLY_TOOLS.has(t));
        const mapped = [...new Set(rawTools.map((t) => TOOL_MAP[t] ?? t))];
        out.push("tools:");
        for (const tool of mapped) {
          out.push(`  - ${tool}`);
        }
        continue;
      }
    }

    out.push(line);
  }

  if (!hasModel && (thinkingLevel === "high" || thinkingLevel === "xhigh" || thinkingLevel === "max")) {
    out.push("model: pro");
  }
  if (!hasPolicy && readOnly) {
    out.push("commandExecutionPolicy: sandbox");
  }

  return `---\n${out.join("\n")}\n---\n${body}`;
}

function copyAgents(srcAgents: string, dstAgents: string) {
  if (!existsSync(srcAgents)) return;
  mkdirSync(dstAgents, { recursive: true });
  for (const entry of readdirSync(srcAgents, { withFileTypes: true })) {
    const from = join(srcAgents, entry.name);
    const to = join(dstAgents, entry.name);
    if (entry.isDirectory()) {
      cpSync(from, to, { recursive: true });
      const agentMd = join(to, "agent.md");
      if (existsSync(agentMd)) {
        writeFileSync(agentMd, normalizeAgentMarkdown(readFileSync(agentMd, "utf8")));
      }
    } else if (entry.name.endsWith(".md")) {
      writeFileSync(to, normalizeAgentMarkdown(readFileSync(from, "utf8")));
    } else {
      cpSync(from, to, { recursive: true });
    }
  }
}

function writeJson(path: string, data: unknown) {
  writeFileSync(path, JSON.stringify(data, null, 2) + "\n");
}

function formatNativePlugin(srcDir: string, outDir: string) {
  cpSync(srcDir, outDir, { recursive: true });
  const dstAgents = join(outDir, "agents");
  if (existsSync(dstAgents)) {
    copyAgents(join(srcDir, "agents"), dstAgents);
  }
}

function formatClaudePlugin(srcDir: string, outDir: string, pluginName: string) {
  const claudeMeta = JSON.parse(readFileSync(join(srcDir, ".claude-plugin", "plugin.json"), "utf8")) as Record<
    string,
    unknown
  >;
  const manifest: Record<string, unknown> = {
    name: typeof claudeMeta.name === "string" && claudeMeta.name ? claudeMeta.name : pluginName,
    version: typeof claudeMeta.version === "string" && claudeMeta.version ? claudeMeta.version : "1.0.0",
  };
  if (typeof claudeMeta.description === "string" && claudeMeta.description) {
    manifest.description = claudeMeta.description;
  }
  if (claudeMeta.author) manifest.author = claudeMeta.author;
  if (typeof claudeMeta.homepage === "string" && claudeMeta.homepage) manifest.homepage = claudeMeta.homepage;
  if (claudeMeta.repository) manifest.repository = claudeMeta.repository;
  writeJson(join(outDir, "plugin.json"), manifest);

  for (const dir of ["skills", "rules", "assets"]) {
    const src = join(srcDir, dir);
    if (existsSync(src)) cpSync(src, join(outDir, dir), { recursive: true });
  }
  copyAgents(join(srcDir, "agents"), join(outDir, "agents"));

  for (const file of ["mcp_config.json", "hooks.json", "NOTICE", "LICENSE"]) {
    const src = join(srcDir, file);
    if (existsSync(src)) cpSync(src, join(outDir, file));
  }
  const nestedHooks = join(srcDir, "hooks", "hooks.json");
  if (!existsSync(join(outDir, "hooks.json")) && existsSync(nestedHooks)) {
    cpSync(nestedHooks, join(outDir, "hooks.json"));
    cpSync(join(srcDir, "hooks"), join(outDir, "hooks"), { recursive: true });
  }
}

function formatAgentConfig(srcDir: string, outDir: string, pluginName: string, root: string) {
  writeJson(join(outDir, "plugin.json"), {
    name: pluginName,
    version: "1.0.0",
    description: `Synced from ${pluginName}`,
  });

  const preferredOrder = ["AGENTS.md", "RULES.md", "WATCHDOG.md"];
  const skipDocs = new Set(["README.md", "CHANGELOG.md", "LICENSE.md"]);
  const topFiles = readdirSync(srcDir, { withFileTypes: true })
    .filter((e) => e.isFile() && e.name.endsWith(".md") && !skipDocs.has(e.name))
    .map((e) => e.name);
  const ordered = [
    ...preferredOrder.filter((name) => topFiles.includes(name)),
    ...topFiles.filter((name) => !preferredOrder.includes(name)).sort(),
  ];

  const ruleSections: string[] = [];
  for (const name of ordered) {
    const text = readFileSync(join(srcDir, name), "utf8").trim();
    if (!text) continue;
    if (name === "AGENTS.md") {
      ruleSections.push(text);
    } else {
      const heading = basename(name, ".md");
      const hasHeading = /^#\s+/.test(text);
      ruleSections.push(hasHeading ? text : `# ${heading}\n\n${text}`);
    }
  }
  if (ruleSections.length > 0) {
    mkdirSync(join(outDir, "rules"), { recursive: true });
    writeFileSync(join(outDir, "rules", "AGENTS.md"), ruleSections.join("\n\n---\n\n") + "\n");
  }

  const srcRules = join(srcDir, "rules");
  if (existsSync(srcRules)) {
    mkdirSync(join(outDir, "rules"), { recursive: true });
    for (const entry of readdirSync(srcRules, { withFileTypes: true })) {
      if (entry.name === "AGENTS.md" && ruleSections.length > 0) continue;
      cpSync(join(srcRules, entry.name), join(outDir, "rules", entry.name), { recursive: true });
    }
  }

  for (const dir of ["skills", "assets"]) {
    const src = join(srcDir, dir);
    if (existsSync(src)) cpSync(src, join(outDir, dir), { recursive: true });
  }
  copyAgents(join(srcDir, "agents"), join(outDir, "agents"));

  const srcMcp = join(srcDir, "mcp_config.json");
  if (existsSync(srcMcp)) cpSync(srcMcp, join(outDir, "mcp_config.json"));

  const srcExt = join(srcDir, "extensions");
  if (existsSync(srcExt)) {
    const extFiles = readdirSync(srcExt, { withFileTypes: true })
      .filter((e) => e.isFile() && !e.name.startsWith(".") && /\.(?:ts|js|mjs)$/.test(e.name) && !/\.test\./.test(e.name))
      .map((e) => e.name)
      .sort();
    if (extFiles.length > 0) {
      const dstExt = join(outDir, "extensions");
      const dstHooks = join(outDir, "hooks");
      mkdirSync(dstExt, { recursive: true });
      mkdirSync(dstHooks, { recursive: true });
      for (const file of extFiles) {
        cpSync(join(srcExt, file), join(dstExt, file));
      }
      const runner = join(dstHooks, "run-extensions.sh");
      const ompBin = shellQuote(`${root}/code/bin/omp`);
      const hookBridge = shellQuote(`${root}/code/bin/agy-omp-ext-hook.ts`);
      writeFileSync(
        runner,
        `#!/bin/bash\nset -euo pipefail\nexec env BUN_BE_BUN=1 ${ompBin} ${hookBridge} ./extensions\n`,
      );
      chmodSync(runner, 0o755);
      writeJson(join(outDir, "hooks.json"), {
        [`${pluginName}-extensions`]: {
          PreToolUse: [
            {
              matcher: "run_command|write_file|edit_file|write_to_file|replace_file_content|multi_replace_file_content",
              hooks: [
                {
                  type: "command",
                  command: "./hooks/run-extensions.sh",
                  timeout: 10,
                },
              ],
            },
          ],
        },
      });
    }
  }
}

const [srcDir, outDir, pluginName, root] = process.argv.slice(2);
if (!srcDir || !outDir || !pluginName || !root) {
  process.stderr.write("usage: format-agy-plugin.ts <src-dir> <out-dir> <plugin-name> <root>\n");
  process.exit(64);
}

mkdirSync(outDir, { recursive: true });
if (
  existsSync(join(srcDir, "plugin.json")) ||
  existsSync(join(srcDir, ".antigravity-plugin", "plugin.json")) ||
  existsSync(join(srcDir, ".gemini-plugin", "plugin.json"))
) {
  formatNativePlugin(srcDir, outDir);
} else if (existsSync(join(srcDir, ".claude-plugin", "plugin.json"))) {
  formatClaudePlugin(srcDir, outDir, pluginName);
} else {
  formatAgentConfig(srcDir, outDir, pluginName, root);
}
