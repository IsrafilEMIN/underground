function cliPath() {
  if (process.env.UG_AUTOMATION_BIN) return process.env.UG_AUTOMATION_BIN;
  return decodeURIComponent(new URL("./agent-automation", import.meta.url).pathname);
}

function parseJsonArg(value, name) {
  try {
    return JSON.parse(value);
  } catch (error) {
    throw new Error(`${name} is not valid JSON: ${error instanceof Error ? error.message : String(error)}`);
  }
}

export default function (api) {
  const zod = api.zod;

  async function runCli(args, timeout = 30000) {
    try {
      const result = await api.exec(cliPath(), args, { timeout });
      const stdout = (result.stdout || "").trim();
      const stderr = (result.stderr || "").trim();
      const text = stdout || stderr || `agent-automation exited ${result.code}`;
      return {
        content: [{ type: "text", text: result.code === 0 ? text : `error (exit ${result.code}): ${text}` }],
        details: { code: result.code, stdout: result.stdout, stderr: result.stderr },
      };
    } catch (error) {
      return {
        content: [{ type: "text", text: `error: ${error instanceof Error ? error.message : String(error)}` }],
        details: { error: String(error) },
      };
    }
  }

  api.registerTool({
    name: "automation_list",
    label: "Automation List",
    loadMode: "essential",
    description: "List all omp automations with their triggers, actions, status and next due time.",
    parameters: zod.object({}),
    async execute(_id, _params, _signal, _onUpdate, _ctx) {
      return runCli(["list"]);
    },
  });

  api.registerTool({
    name: "automation_get",
    label: "Automation Get",
    loadMode: "essential",
    description: "Show one omp automation by id.",
    parameters: zod.object({ id: zod.string() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      return runCli(["get", params.id]);
    },
  });

  api.registerTool({
    name: "automation_create",
    label: "Automation Create",
    loadMode: "essential",
    description: "Create an omp automation. trigger is a JSON string with type at, every or cron, for example {\"type\":\"cron\",\"cron\":\"0 9 * * 5\",\"tz\":\"America/Toronto\"} or {\"type\":\"every\",\"every\":\"2 minutes\"}. action is a JSON string with type shell (command), code (Python with tools, state and return state/send/output/done) or prompt (prompt text sent to an omp session). Optional session_id is a lowercase UUID; timeout_ms is the action timeout in milliseconds.",
    parameters: zod.object({
      name: zod.string(),
      trigger: zod.string(),
      action: zod.string(),
      session_id: zod.string().optional(),
      timeout_ms: zod.number().optional(),
    }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      try {
        const spec = {
          name: params.name,
          trigger: parseJsonArg(params.trigger, "trigger"),
          action: parseJsonArg(params.action, "action"),
        };
        if (params.session_id) spec.session_id = params.session_id;
        if (params.timeout_ms !== undefined) spec.timeout_ms = params.timeout_ms;
        return await runCli(["create", "--json", JSON.stringify(spec)]);
      } catch (error) {
        return { content: [{ type: "text", text: `error: ${error instanceof Error ? error.message : String(error)}` }], details: {} };
      }
    },
  });

  api.registerTool({
    name: "automation_update",
    label: "Automation Update",
    loadMode: "essential",
    description: "Update an omp automation. patch is a JSON string with any of name, trigger, action, session_id, timeout_ms or status.",
    parameters: zod.object({ id: zod.string(), patch: zod.string() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      try {
        const patch = parseJsonArg(params.patch, "patch");
        return await runCli(["update", params.id, "--json", JSON.stringify(patch)]);
      } catch (error) {
        return { content: [{ type: "text", text: `error: ${error instanceof Error ? error.message : String(error)}` }], details: {} };
      }
    },
  });

  api.registerTool({
    name: "automation_pause",
    label: "Automation Pause",
    loadMode: "essential",
    description: "Pause an omp automation so its schedule stops firing.",
    parameters: zod.object({ id: zod.string() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      return runCli(["pause", params.id]);
    },
  });

  api.registerTool({
    name: "automation_resume",
    label: "Automation Resume",
    loadMode: "essential",
    description: "Resume a paused omp automation and compute its next due time.",
    parameters: zod.object({ id: zod.string() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      return runCli(["resume", params.id]);
    },
  });

  api.registerTool({
    name: "automation_delete",
    label: "Automation Delete",
    loadMode: "essential",
    description: "Delete an omp automation and its run history.",
    parameters: zod.object({ id: zod.string() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      return runCli(["delete", params.id]);
    },
  });

  api.registerTool({
    name: "automation_run",
    label: "Automation Run",
    loadMode: "essential",
    description: "Run an omp automation immediately, recording the result in its history.",
    parameters: zod.object({ id: zod.string() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      return runCli(["run", params.id], 900000);
    },
  });

  api.registerTool({
    name: "automation_history",
    label: "Automation History",
    loadMode: "essential",
    description: "Show recent runs for one omp automation, or all automations when id is omitted.",
    parameters: zod.object({ id: zod.string().optional(), limit: zod.number().optional() }),
    async execute(_id, params, _signal, _onUpdate, _ctx) {
      const args = ["history"];
      if (params.id) args.push(params.id);
      if (params.limit) args.push("--limit", String(params.limit));
      return runCli(args);
    },
  });
}
