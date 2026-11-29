import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

type ToolEvent = { toolName: string; input: Record<string, unknown> };
type HandlerResult = { block?: boolean; reason?: string } | void;
type ToolHandler = (event: ToolEvent, ctx: { cwd: string }) => HandlerResult | Promise<HandlerResult>;

function mapToolEvents(name: string, args: Record<string, unknown>): ToolEvent[] {
  if (name === "run_command") {
    return [{ toolName: "bash", input: { command: String(args.CommandLine ?? "") } }];
  }
  if (name === "write_file") {
    return [{ toolName: "write", input: { path: String(args.Path ?? ""), content: String(args.Content ?? "") } }];
  }
  if (name === "write_to_file") {
    return [
      { toolName: "write", input: { path: String(args.TargetFile ?? ""), content: String(args.CodeContent ?? "") } },
    ];
  }
  if (name === "edit_file") {
    return [
      {
        toolName: "edit",
        input: {
          path: String(args.Path ?? ""),
          old_string: String(args.Target ?? ""),
          new_string: String(args.Replacement ?? ""),
        },
      },
    ];
  }
  if (name === "replace_file_content") {
    return [
      {
        toolName: "edit",
        input: {
          path: String(args.TargetFile ?? ""),
          old_string: String(args.TargetContent ?? ""),
          new_string: String(args.ReplacementContent ?? ""),
        },
      },
    ];
  }
  if (name === "multi_replace_file_content") {
    const path = String(args.TargetFile ?? "");
    const chunks = Array.isArray(args.ReplacementChunks) ? args.ReplacementChunks : [];
    return chunks.map((chunk: Record<string, unknown>) => ({
      toolName: "edit",
      input: {
        path,
        old_string: String(chunk?.TargetContent ?? ""),
        new_string: String(chunk?.ReplacementContent ?? ""),
      },
    }));
  }
  return [];
}

async function main() {
  const extDir = process.argv[2];
  let payload: { toolCall?: { name?: string; args?: Record<string, unknown> }; cwd?: string };
  try {
    payload = JSON.parse(readFileSync(0, "utf8"));
  } catch {
    process.stdout.write(
      JSON.stringify({ decision: "deny", reason: "underground extension bridge: unreadable PreToolUse payload" }) +
        "\n",
    );
    return;
  }

  const toolName = String(payload?.toolCall?.name ?? "");
  const args = (payload?.toolCall?.args ?? {}) as Record<string, unknown>;
  const events = mapToolEvents(toolName, args);
  if (!extDir || !existsSync(extDir) || events.length === 0) {
    process.stdout.write(JSON.stringify({ decision: "allow" }) + "\n");
    return;
  }

  const files = readdirSync(extDir)
    .filter((f) => !f.startsWith(".") && /\.(?:ts|js|mjs)$/.test(f) && !/\.test\./.test(f))
    .sort();

  const handlers: ToolHandler[] = [];
  const pi = {
    on(eventName: string, handler: ToolHandler) {
      if (eventName === "tool_call" && typeof handler === "function") {
        handlers.push(handler);
      }
    },
  };

  for (const file of files) {
    const mod = await import(pathToFileURL(join(extDir, file)).href);
    if (typeof mod?.default === "function") {
      await mod.default(pi);
    }
  }

  const ctx = { cwd: String(payload?.cwd ?? process.cwd()) };
  for (const event of events) {
    for (const handler of handlers) {
      const result = await handler(event, ctx);
      if (result && result.block) {
        process.stdout.write(
          JSON.stringify({ decision: "deny", reason: result.reason ?? "blocked by agent-config extension" }) + "\n",
        );
        return;
      }
    }
  }

  process.stdout.write(JSON.stringify({ decision: "allow" }) + "\n");
}

await main();
