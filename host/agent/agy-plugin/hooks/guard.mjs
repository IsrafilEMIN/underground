import { readFileSync, realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { blockTool } from "./rules.mjs";

const isMain =
  Boolean(process.argv[1]) &&
  realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]);

if (isMain) {
  let payload;
  try {
    payload = JSON.parse(readFileSync(0, "utf8"));
  } catch {
    process.stdout.write(
      JSON.stringify({ decision: "deny", reason: "underground guard: unreadable PreToolUse payload" }) + "\n",
    );
    process.exit(0);
  }

  const reason = blockTool(payload?.toolCall?.name, payload?.toolCall?.args ?? {}, process.cwd());
  if (reason) {
    process.stdout.write(JSON.stringify({ decision: "deny", reason }) + "\n");
    process.exit(0);
  }

  process.stdout.write(JSON.stringify({ decision: "allow" }) + "\n");
}
