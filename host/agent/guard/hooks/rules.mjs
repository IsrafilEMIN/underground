import { readFileSync } from "node:fs";
import { resolve } from "node:path";

const P = String.raw`(?:[\w.~\/-]*\/)?`;
const A = String.raw`(?:(?:^|[;&|({!]|(?<!\\)\x60)\s*|["',])(?:${P}(?:sudo|doas|env|nohup|nice|time|timeout\s+[\d.]+\w?|command|builtin|exec|xargs|then|else|do)(?:\s+-\S+(?:\s+[^-\s]\S*)?)*\s+|\w+=\S*\s+)*${P}\\?`;
const S = String.raw`[\s"',[]+`;
const T = String.raw`[^\s"',[]`;
const ARGS = String.raw`(?:[^;&|\n]{0,10000}?[^;&|\s"',[])?${S}`;
const E = String.raw`(?=\s|$)`;

const SHELL_RULES = [
  ["file delete", String.raw`${A}(?:rm|unlink|rmdir)\b(?!-|\s*=)`],
  ["find -delete or -exec rm", String.raw`${A}find\b${ARGS}(?:-delete\b|-exec(?:dir)?${S}${P}rm\b)`],
  ["rsync delete", String.raw`${A}rsync\b${ARGS}--(?:delete|remove-source-files)`],
  ["file wipe", String.raw`${A}(?:shred|srm|truncate)${E}`],
  [
    "disk erase",
    String.raw`${A}(?:dd\b${ARGS}of=|mkfs\S*${E}|newfs\S*${E}|fdisk${E}|diskutil(?:${S}-${T}+)*${S}(?:erase|reformat|zeroDisk|randomDisk|secureErase|partitionDisk|apfs${S}delete))|>\s*\/dev\/r?disk`,
  ],
  ["recursive owner or mode change", String.raw`${A}(?:chmod|chown|chgrp|chflags)\b${ARGS}-[a-zA-Z]*R`],
  ["process kill", String.raw`${A}(?:(?:killall|pkill)${E}|kill\b${ARGS}-1\s*(?:$|[;&|)"'\x60]))`],
  ["power off", String.raw`${A}(?:shutdown|reboot|halt|poweroff)${E}`],
  [
    "system settings change",
    String.raw`${A}(?:crontab\b${ARGS}-[a-zA-Z]*r|tmutil${S}(?:delete|disable)|security${S}delete-|csrutil${E}|nvram\b${ARGS}-[a-zA-Z]*c)`,
  ],
  ["fork bomb", String.raw`:\s*\(\s*\)\s*\{\s*:\s*\|\s*:\s*&\s*\}`],
  [
    "destructive git",
    String.raw`${A}git(?:${S}-(?:[Cc]${S}${T}+|\w|-[\w-]+(?:=${T}*)?))*${S}(?:reset\b${ARGS}--(?:hard|merge|keep)\b|(?:clean|rm)\b${ARGS}(?:-[a-zA-Z]*f|--force\b)|(?:checkout|switch)\b${ARGS}(?:--|\.|-[a-zA-Z]*f|--(?:force|discard-changes))(?:[\s"',;&|)/]|$)|restore\b(?!(?!${ARGS}(?:--worktree|-[a-zA-Z]*W))${ARGS}(?:--staged|-[a-zA-Z]*S)\b)|stash(?:${S}-${T}+)*${S}(?:drop|clear)\b|branch\b(?=${ARGS}(?:-[a-zA-Z]*[dD]|--delete\b))${ARGS}(?:-[a-zA-Z]*[fD]|--force\b)|filter-(?:branch|repo)\b|reflog${S}(?:expire|delete)\b|gc\b${ARGS}--prune|update-ref\b${ARGS}(?:-d|--delete)\b|worktree${S}remove\b${ARGS}(?:-f|--force)\b)`,
  ],
].map(([label, source]) => [label, new RegExp(source, "m")]);

const EVAL_RULES = [
  [
    "file delete API",
    /\b(?:rmtree|rimraf|os\.remove)|\.(?:rmSync|(?:unlink|rmdir)(?:Sync)?)\b|\b(?:rm|rmdir|unlink)(?:Sync)?\s*\(|\.delete\(\s*\)/,
  ],
  ...SHELL_RULES,
];

const LOAD = /^%load\s+(?:"([^"]+)"|'([^']+)'|(\S+))$/;

const SEARCH_TEXT = /(\b(?:e?grep|rg)(?:\s+-\S+)*|\s-\w*m)\s+(?:'[^'\n]*'|"(?:[^"\\\n$\x60]|\\.|\$(?!\())*")/g;
const INLINE_CODE = /\b(?:python[\d.]*|node|bun|deno)\b[^;&|\n]*?(?:\s-[cep]\b|<<)/;

const DELETE_HINT = "To delete, run `trash <path>`, or `git rm <path>` for a tracked file.";
const HINTS = {
  "file delete": DELETE_HINT,
  "find -delete or -exec rm": DELETE_HINT,
  "file delete API": DELETE_HINT,
  "file delete through the edit tool": DELETE_HINT,
  "process kill":
    "To stop a process you started, kill the pid you saved from `$!` or a pidfile, or stop its named bash service. Never kill by name.",
};

function firstMatch(rules, text) {
  const cleaned = text.replace(SEARCH_TEXT, "$1 ''");
  for (const [label, re] of rules) {
    if (re.test(cleaned)) return label;
  }
  return undefined;
}

function reasonFor(label) {
  const hint = HINTS[label];
  return `underground guard: blocked ${label}. This is a destructive command. ${hint ? `${hint} ` : ""}Ask the owner, or use a narrower command.`;
}

export function blockCommand(command) {
  const label = firstMatch(INLINE_CODE.test(command) ? EVAL_RULES : SHELL_RULES, command);
  return label ? reasonFor(label) : undefined;
}

export function blockScript(script) {
  const label = firstMatch(EVAL_RULES, script);
  return label ? reasonFor(label) : undefined;
}

function blockEdit(input) {
  const text = String(input?.input ?? "");
  const deletes =
    /^REM[ \t]*$/m.test(text) ||
    /^\*\*\* Delete File:/m.test(text) ||
    (Array.isArray(input?.edits) && input.edits.some((entry) => entry?.op === "delete"));
  return deletes ? reasonFor("file delete through the edit tool") : undefined;
}

function blockEval(code, cwd) {
  const load = code.trim().match(LOAD);
  if (load) {
    const path = load[1] ?? load[2] ?? load[3];
    try {
      if (path.includes("://")) throw new Error(path);
      code += "\n" + readFileSync(resolve(cwd, path), "utf8");
    } catch {
      return `underground guard: cannot read the %load file ${path}. Put the code in the eval cell directly.`;
    }
  }
  return blockScript(code);
}

export function blockTool(toolName, input, cwd) {
  switch (toolName) {
    case "bash":
    case "run_command":
      return blockCommand(String(input?.command ?? input?.CommandLine ?? ""));
    case "run_workflow": {
      let script = String(input?.Script ?? "");
      const scriptPath = String(input?.ScriptPath ?? "");
      if (!script && scriptPath) {
        try {
          script = readFileSync(scriptPath, "utf8");
        } catch {
          return `underground guard: cannot read run_workflow ScriptPath ${scriptPath}. Pass inline Script instead.`;
        }
      }
      return blockScript(script);
    }
    case "edit":
      return blockEdit(input);
    case "eval":
      return blockEval(String(input?.code ?? ""), cwd);
    default:
      return undefined;
  }
}
