import { blockTool } from "./hooks/rules.mjs";

export default function (api) {
  api.on("tool_call", (event, ctx) => {
    const reason = blockTool(event.toolName, event.input, ctx.cwd);
    if (reason) return { block: true, reason };
  });
}
