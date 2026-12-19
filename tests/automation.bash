# shellcheck shell=bash

t_17_6() {
  local js="" flag="" rc=0 out root=$UG_REPO_ROOT ext=$UG_REPO_ROOT/host/agent/automation-extension.ts
  ug_mktemp_dir
  cat >"$UG_TMPDIR/extension-probe.mjs" <<'EOF'
import { pathToFileURL } from "node:url";
await import("node:sqlite");
await import(pathToFileURL(process.argv[2]).href);
EOF
  try_runtime() {
    local bin=$1 f=$2
    [[ -n $bin && -x $bin ]] || return 1
    BUN_BE_BUN=1 "$bin" $f "$UG_TMPDIR/extension-probe.mjs" "$ext" >/dev/null 2>&1
  }
  local bin f
  for bin in "$(command -v bun 2>/dev/null || true)" "$(command -v node 2>/dev/null || true)" /opt/homebrew/bin/node /usr/local/bin/node /Library/Underground/code/bin/omp; do
    [[ -n $bin && -x $bin ]] || continue
    if [[ ${bin##*/} == node ]]; then
      for f in "" --experimental-strip-types --experimental-sqlite "--experimental-strip-types --experimental-sqlite"; do
        if try_runtime "$bin" "$f"; then js=$bin; flag=$f; break 2; fi
      done
    elif try_runtime "$bin" ""; then
      js=$bin
      flag=""
      break
    fi
  done
  [[ -n $js ]] || fail 'no bun or node runtime can import node:sqlite and the automation extension'
  cat >"$UG_TMPDIR/harness.mjs" <<'EOF'
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { DatabaseSync } from "node:sqlite";

const [ext, codeDir, base] = process.argv.slice(2);
const dataDir = path.join(base, "data");
const stateDir = path.join(base, "state");
const templatesDir = path.join(base, "templates");
fs.mkdirSync(path.join(stateDir, "stubs"), { recursive: true });
fs.mkdirSync(templatesDir, { recursive: true });
process.env.UG_AUTOMATION_DIR = dataDir;
process.env.UG_AUTOMATION_CODE_DIR = codeDir;
process.env.UG_AUTOMATION_TEMPLATES_DIR = templatesDir;
process.env.UG_AUTOMATION_ROLE = "coordinator";
process.env.UG_AUTOMATION_TICK_MS = "50";
process.env.AUTO_STATE = stateDir;
process.env.UG_AUTOMATION_MCP_BIN = path.join(stateDir, "stubs", "mcp-helper");
process.env.PATH = path.join(stateDir, "stubs") + ":" + process.env.PATH;

const mcp = [
  "#!/usr/bin/python3",
  "import json, os, sys",
  "tool = sys.argv[3]",
  "raw = sys.stdin.read()",
  "args = json.loads(raw) if raw.strip() else {}",
  "state = os.environ['AUTO_STATE']",
  "with open(os.path.join(state, 'mcp.log'), 'a') as f:",
  "    f.write(json.dumps({'server': sys.argv[2], 'tool': tool, 'args': args}) + '\\n')",
  "if tool == 'items_list':",
  "    print(json.dumps({'ok': True, 'value': {'items': [",
  "        {'id': 'evt_1', 'tag': 'wanted'},",
  "        {'id': 'evt_2', 'tag': 'other'}",
  "    ]}}))",
  "elif tool == 'record_create':",
  "    record = {'id': 'int_RECORD_1', 'items': args.get('items', [])}",
  "    print(json.dumps({'ok': True, 'value': {'record': record}}))",
  "elif tool == 'asks_create':",
  "    ask = dict(args)",
  "    ask['id'] = 'int_APPROVAL_1'",
  "    ask['status'] = 'open'",
  "    with open(os.path.join(state, 'ask.json'), 'w') as f:",
  "        json.dump(ask, f)",
  "    if not os.path.exists(os.path.join(state, 'ask-status')):",
  "        open(os.path.join(state, 'ask-status'), 'w').write('open')",
  "    print(json.dumps({'ok': True, 'value': {'ask': ask}}))",
  "elif tool == 'asks_get':",
  "    ask = json.load(open(os.path.join(state, 'ask.json')))",
  "    ask['status'] = open(os.path.join(state, 'ask-status')).read().strip()",
  "    print(json.dumps({'ok': True, 'value': {'ask': ask}}))",
  "elif tool == 'notify':",
  "    print(json.dumps({'ok': True, 'value': {'ok': True}}))",
  "else:",
  "    print(json.dumps({'ok': False, 'error': 'unknown tool'}))",
  "    sys.exit(1)",
].join("\n") + "\n";
fs.writeFileSync(path.join(stateDir, "stubs", "mcp-helper"), mcp, { mode: 0o755 });

const demoTemplate = {
  schema: 1,
  id: "demo-template",
  version: 1,
  name: "Demo template",
  description: "Generic fixture template",
  defaults: { message: "hello" },
  required_config: ["tag"],
  trigger: { type: "cron", cron: "0 9 * * 5", tz: "America/Toronto" },
  steps: [{ id: "echo", type: "shell", command: "printf '%s' '{{config.message}}-{{config.tag}}'" }],
};
fs.writeFileSync(path.join(templatesDir, "demo.json"), JSON.stringify(demoTemplate, null, 2));

const tools = {};
const handlers = {};
const timers = [];
const z = {
  object: () => ({ optional: () => ({}) }),
  string: () => ({ optional: () => ({}) }),
  number: () => ({ optional: () => ({}) }),
  boolean: () => ({ optional: () => ({}) }),
};
const api = {
  zod: z,
  registerTool: (def) => {
    tools[def.name] = def;
  },
  on: (name, handler) => {
    (handlers[name] ||= []).push(handler);
  },
};
const ctx = {
  mode: "rpc",
  hasUI: false,
  cwd: dataDir,
  sessionManager: { getSessionId: () => "host-session" },
  setInterval: (fn) => {
    timers.push(fn);
    return { fn };
  },
  clearTimer: () => {},
};
const mod = await import(pathToFileURL(ext).href);
mod.default(api);
for (const fn of handlers.session_start || []) await fn({ reason: "startup" }, ctx);
const call = async (name, params = {}) => {
  const result = await tools[name].execute("1", params, undefined, undefined, ctx);
  const text = result.content[0].text;
  if (text.startsWith("error:")) throw new Error(`${name}: ${text}`);
  return JSON.parse(text);
};
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const tick = () => {
  for (const fn of timers) fn();
};
const waitRun = async (id, done, limit = 80) => {
  let history;
  for (let i = 0; i < limit; i++) {
    tick();
    await sleep(80);
    history = await call("automation_history", { id, limit: 5 });
    if (history[0] && done(history[0])) return history;
  }
  return history || [];
};

const templates = await call("automation_templates");
assert.deepEqual(templates.templates.map((t) => t.name), ["demo"]);
let missingConfig = "";
try {
  await call("automation_install_template", { name: "demo", config: "{}" });
} catch (error) {
  missingConfig = String(error.message);
}
assert.match(missingConfig, /requires config\.tag/);
const installed = await call("automation_install_template", { name: "demo", config: JSON.stringify({ tag: "v1" }) });
assert.equal(installed.workflow.id, "demo-template");
assert.equal(installed.workflow.steps[0].command, "printf '%s' 'hello-v1'");
assert.equal(installed.runtime.paused, true);
await call("automation_delete", { id: "demo-template" });
const reinstalled = await call("automation_install_template", { name: "demo", config: JSON.stringify({ tag: "v2" }) });
assert.equal(reinstalled.workflow.steps[0].command, "printf '%s' 'hello-v2'");

const approvalWorkflow = {
  schema: 1,
  id: "approval-smoke",
  version: 1,
  name: "Approval smoke",
  trigger: { type: "at", at: "2099-01-01T00:00:00Z", tz: "UTC" },
  steps: [
    { id: "snapshot", type: "shell", command: "printf '{\"id\":\"TS1\",\"total\":\"7.50\"}'" },
    { id: "digest", type: "digest", from: "snapshot", fields: ["id", "total"] },
    { id: "ask", type: "template", value: { project: "Test", kind: "yes_no", title: "Smoke approval", prompt: "Approve smoke?" } },
    {
      id: "approval",
      type: "approval",
      request: "{{steps.ask}}",
      binding: "{{steps.digest.digest}}",
      server: "fixture",
      create_tool: "asks_create",
      get_tool: "asks_get",
      poll_ms: 1000,
      expires_ms: 60000,
    },
    { id: "submit", type: "shell", when: [{ path: "steps.approval.status", op: "eq", value: "approved" }], command: "printf 'submitted\\n' > \"$AUTO_STATE/submitted\"" },
  ],
};
await call("automation_create", { workflow: JSON.stringify(approvalWorkflow) });
await call("automation_run", { id: "approval-smoke" });
let approvalHistory = await waitRun("approval-smoke", (run) => run.status === "waiting");
assert.equal(approvalHistory[0].status, "waiting");
assert.equal(fs.existsSync(path.join(stateDir, "submitted")), false);
fs.writeFileSync(path.join(stateDir, "ask-status"), "yes\n");
const db = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
db.prepare("UPDATE approvals SET next_poll_at=0 WHERE workflow_id='approval-smoke'").run();
db.close();
approvalHistory = await waitRun("approval-smoke", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(approvalHistory[0].status, "succeeded");
assert.equal(fs.readFileSync(path.join(stateDir, "submitted"), "utf8").trim(), "submitted");

const recordPath = path.join(stateDir, "record.json");
const genericFlow = {
  schema: 1,
  id: "generic-flow",
  version: 1,
  name: "Generic flow",
  trigger: { type: "at", at: "2099-01-01T00:00:00Z", tz: "UTC" },
  steps: [
    { id: "events", type: "mcp", server: "fixture", tool: "items_list", args: { limit: 100 } },
    {
      id: "selected",
      type: "shell",
      command: "/usr/bin/jq -c --arg tag \"$TAG\" '[.items[] | select(.tag == $tag)]'",
      env: { TAG: "wanted" },
      stdin: "{{steps.events}}",
    },
    { id: "create", type: "mcp", server: "fixture", tool: "record_create", args: { items: "{{steps.selected}}" } },
    { id: "record_id", type: "extract", from: "create", regex: "int_[A-Za-z0-9_-]+" },
    {
      id: "save",
      type: "shell",
      command: "tee \"$OUT\" >/dev/null",
      env: { OUT: recordPath },
      stdin: { id: "{{steps.record_id}}", items: "{{steps.selected}}" },
    },
    { id: "check", type: "assert", condition: { path: "steps.record_id", op: "startsWith", value: "int_" } },
  ],
};
await call("automation_create", { workflow: JSON.stringify(genericFlow) });
await call("automation_run", { id: "generic-flow" });
const genericHistory = await waitRun("generic-flow", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(genericHistory[0].status, "succeeded", JSON.stringify(genericHistory[0]));
assert.deepEqual(genericHistory[0].steps.map((s) => s.status), ["ok", "ok", "ok", "ok", "ok", "ok"]);
const record = JSON.parse(fs.readFileSync(recordPath, "utf8"));
assert.deepEqual(record, { id: "int_RECORD_1", items: [{ id: "evt_1", tag: "wanted" }] });
const logLines = fs.readFileSync(path.join(stateDir, "mcp.log"), "utf8").trim().split("\n").map((line) => JSON.parse(line));
assert.deepEqual(logLines.map((line) => line.tool).filter((name) => name === "record_create"), ["record_create"]);

for (const fn of handlers.session_shutdown || []) await fn();
console.log("AUTOMATION-SMOKE-OK");
process.exit(0);
EOF
  out=$(
    BUN_BE_BUN=1 "$js" $flag "$UG_TMPDIR/harness.mjs" \
      "$ext" "$root/host/agent" "$UG_TMPDIR" 2>&1
  ) || rc=$?
  ((rc == 0)) || fail "automation smoke failed (rc $rc): $out"
  assert_contains 'AUTOMATION-SMOKE-OK' "$out" 'the automation extension did not complete the smoke run'
}
