type StartEvent = { reason?: string } | undefined;
type Context = { ui: { notify(message: string, type: "info" | "warning" | "error"): void } };
type Api = { on(event: "session_start", handler: (event: StartEvent, ctx: Context) => Promise<void>): void };

let shown = false;

export default function (api: Api) {
  api.on("session_start", async (event, ctx) => {
    if (shown || (event?.reason && event.reason !== "startup")) return;
    shown = true;
    for (const line of (process.env.UG_NOTICES ?? "").split("\n")) {
      if (line.trim() === "") continue;
      ctx.ui.notify(line, "warning");
    }
  });
}
