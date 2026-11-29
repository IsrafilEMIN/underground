import { readFileSync } from "node:fs";

const P = String.raw`(?:[\w.~\/-]*\/)?`;
const A = String.raw`(?:(?:^|[;&|({!]|(?<!\\)\x60)\s*|["',])(?:${P}(?:sudo|doas|env|nohup|nice|time|timeout\s+[\d.]+\w?|command|builtin|exec|xargs|then|else|do)(?:\s+-\S+(?:\s+[^-\s]\S*)?)*\s+|\w+=\S*\s+)*${P}\\?`;
const S = String.raw`[\s"',[]+`;
const T = String.raw`[^\s"',[]`;
const ARGS = String.raw`(?:[^;&|\n]{0,10000}?[^;&|\s"',[])?${S}`;
const E = String.raw`(?=\s|$)`;

const SHELL_RULES: Array<[string, RegExp]> = (
  [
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
  ] as Array<[string, string]>
).map(([label, source]) => [label, new RegExp(source, "m")]);

const EVAL_RULES: Array<[string, RegExp]> = [
  [
    "file delete API",
    /\b(?:rmtree|rimraf|os\.remove)|\.(?:rmSync|(?:unlink|rmdir)(?:Sync)?)\b|\b(?:rm|rmdir|unlink)(?:Sync)?\s*\(|\.delete\(\s*\)/,
  ],
  ...SHELL_RULES,
];

const SEARCH_TEXT = /(\b(?:e?grep|rg)(?:\s+-\S+)*|\s-\w*m)\s+(?:'[^'\n]*'|"(?:[^"\\\n$\x60]|\\.|\$(?!\())*")/g;
const INLINE_CODE = /\b(?:python[\d.]*|node|bun|deno)\b[^;&|\n]*?(?:\s-[cep]\b|<<)/;

const DELETE_HINT = "To delete, run `trash <path>`, or `git rm <path>` for a tracked file.";
const HINTS: Record<string, string> = {
  "file delete": DELETE_HINT,
  "find -delete or -exec rm": DELETE_HINT,
  "file delete API": DELETE_HINT,
  "process kill":
    "To stop a process you started, kill the pid you saved from `$!` or a pidfile, or stop its named bash service. Never kill by name.",
};

function firstMatch(rules: Array<[string, RegExp]>, text: string): string | undefined {
  const cleaned = text.replace(SEARCH_TEXT, "$1 ''");
  for (const [label, re] of rules) {
    if (re.test(cleaned)) return label;
  }
  return undefined;
}

function reasonFor(label: string): string {
  const hint = HINTS[label];
  return `underground guard: blocked ${label}. This is a destructive command. ${hint ? `${hint} ` : ""}Ask the owner, or use a narrower command.`;
}

export function blockCommand(command: string): string | undefined {
  const label = firstMatch(INLINE_CODE.test(command) ? EVAL_RULES : SHELL_RULES, command);
  return label ? reasonFor(label) : undefined;
}

if (import.meta.main) {
  let payload: { toolCall?: { name?: string; args?: Record<string, unknown> } };
  try {
    payload = JSON.parse(readFileSync(0, "utf8"));
  } catch {
    process.stdout.write(
      JSON.stringify({ decision: "deny", reason: "underground guard: unreadable PreToolUse payload" }) + "\n",
    );
    process.exit(0);
  }

  const name = payload?.toolCall?.name;
  if (name === "run_command") {
    const command = String(payload?.toolCall?.args?.CommandLine ?? "");
    const reason = blockCommand(command);
    if (reason) {
      process.stdout.write(JSON.stringify({ decision: "deny", reason }) + "\n");
      process.exit(0);
    }
  }

  process.stdout.write(JSON.stringify({ decision: "allow" }) + "\n");
}
