# shellcheck shell=bash

au_runtime() {
  local bin f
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
}

t_17_6() {
  local js="" flag="" rc=0 out root=$UG_REPO_ROOT ext=$UG_REPO_ROOT/host/agent/automation-extension.ts
  au_runtime
  cat >"$UG_TMPDIR/harness.mjs" <<'EOF'
import assert from "node:assert/strict";
import { spawn, spawnSync } from "node:child_process";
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
  "import json, os, sys, time",
  "tool = sys.argv[3]",
  "raw = sys.stdin.read()",
  "args = json.loads(raw) if raw.strip() else {}",
  "state = os.environ['AUTO_STATE']",
  "with open(os.path.join(state, 'mcp.log'), 'a') as f:",
  "    f.write(json.dumps({'server': sys.argv[2], 'tool': tool, 'args': args}) + '\\n')",
  "asks_path = os.path.join(state, 'asks.json')",
  "asks = json.load(open(asks_path)) if os.path.exists(asks_path) else []",
  "if tool == 'items_list':",
  "    print(json.dumps({'ok': True, 'value': {'items': [",
  "        {'id': 'evt_1', 'tag': 'wanted'},",
  "        {'id': 'evt_2', 'tag': 'other'}",
  "    ]}}))",
  "elif tool == 'record_create':",
  "    record = {'id': 'int_RECORD_1', 'items': args.get('items', [])}",
  "    print(json.dumps({'ok': True, 'value': {'record': record}}))",
  "elif tool == 'asks_create':",
  "    key = args.get('idempotencyKey')",
  "    existing = next((a for a in asks if key and a.get('idempotencyKey') == key), None)",
  "    if existing:",
  "        print(json.dumps({'ok': True, 'value': {'ask': existing}}))",
  "    else:",
  "        ask = dict(args)",
  "        ask['id'] = 'int_APPROVAL_%d' % (len(asks) + 1)",
  "        ask['status'] = 'open'",
  "        asks.append(ask)",
  "        with open(asks_path, 'w') as f:",
  "            json.dump(asks, f)",
  "        with open(os.path.join(state, 'ask.json'), 'w') as f:",
  "            json.dump(ask, f)",
  "        with open(os.path.join(state, 'ask-current'), 'w') as f:",
  "            f.write(ask['id'])",
  "        if not os.path.exists(os.path.join(state, 'ask-status')):",
  "            open(os.path.join(state, 'ask-status'), 'w').write('open')",
  "        print(json.dumps({'ok': True, 'value': {'ask': ask}}))",
  "elif tool == 'asks_get':",
  "    ask = json.load(open(os.path.join(state, 'ask.json')))",
  "    ask_id = args.get('id')",
  "    if os.path.exists(os.path.join(state, 'slow-asks-get')):",
  "        time.sleep(0.4)",
  "    if ask_id and ask_id != ask.get('id'):",
  "        ask = next((a for a in asks if a.get('id') == ask_id), ask)",
  "    current = open(os.path.join(state, 'ask-current')).read().strip() if os.path.exists(os.path.join(state, 'ask-current')) else ''",
  "    if ask.get('id') == current and os.path.exists(os.path.join(state, 'ask-status')):",
  "        ask['status'] = open(os.path.join(state, 'ask-status')).read().strip()",
  "    for item in asks:",
  "        if item.get('id') == ask.get('id'):",
  "            item['status'] = ask.get('status')",
  "    with open(asks_path, 'w') as f:",
  "        json.dump(asks, f)",
  "    if os.path.exists(os.path.join(state, 'wrong-ask-id')):",
  "        ask = dict(ask)",
  "        ask['id'] = 'int_WRONG'",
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
  record: () => ({ optional: () => ({}) }),
  unknown: () => ({}),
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
assert.equal(installed.workflow.paused, true);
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
assert.throws(() => {
  const duplicateDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
  try {
    duplicateDb.prepare(
      "INSERT INTO approvals(run_id, workflow_id, step_id, ask_id, digest, request_json, status, created_at, expires_at, poll_interval_ms) VALUES (?,?,?,?,?,?,?,?,?,?)",
    ).run(999, "duplicate", "step", "int_APPROVAL_1", "x", "{}", "waiting", Date.now(), Date.now() + 60000, 1000);
  } finally {
    duplicateDb.close();
  }
}, /UNIQUE/);

const approvalWorkflowFor = (id, title, idempotencyKey, outPath) => ({
  schema: 1,
  id,
  version: 1,
  name: title,
  trigger: { type: "at", at: "2099-01-01T00:00:00Z", tz: "UTC" },
  steps: [
    { id: "snapshot", type: "shell", command: "printf '{\"id\":\"TS1\",\"total\":\"7.50\"}'" },
    { id: "digest", type: "digest", from: "snapshot", fields: ["id", "total"] },
    {
      id: "ask",
      type: "template",
      value: { project: "Test", kind: "yes_no", title, prompt: "Approve smoke?", ...(idempotencyKey ? { idempotencyKey } : {}) },
    },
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
    {
      id: "submit",
      type: "shell",
      when: [{ path: "steps.approval.status", op: "eq", value: "approved" }],
      command: "printf 'submitted\\n' >> \"$OUT\"",
      env: { OUT: outPath },
    },
  ],
});

const mismatchOut = path.join(stateDir, "mismatch.txt");
fs.writeFileSync(path.join(stateDir, "ask-status"), "open\n");
await call("automation_create", { workflow: JSON.stringify(approvalWorkflowFor("approval-mismatch", "Mismatch approval", null, mismatchOut)) });
await call("automation_run", { id: "approval-mismatch" });
let mismatchHistory = await waitRun("approval-mismatch", (run) => run.status === "waiting");
assert.equal(mismatchHistory[0].status, "waiting");
fs.writeFileSync(path.join(stateDir, "wrong-ask-id"), "1\n");
fs.writeFileSync(path.join(stateDir, "ask-status"), "yes\n");
const mismatchDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
mismatchDb.prepare("UPDATE approvals SET next_poll_at=0 WHERE workflow_id='approval-mismatch'").run();
mismatchDb.close();
let mismatchError = "";
for (let i = 0; i < 30; i++) {
  tick();
  await sleep(80);
  const checkDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
  const row = checkDb.prepare("SELECT last_error FROM approvals WHERE workflow_id='approval-mismatch'").get();
  checkDb.close();
  if (row && row.last_error && row.last_error.includes("returned ask")) {
    mismatchError = row.last_error;
    break;
  }
}
assert.match(mismatchError, /returned ask/);
assert.equal(fs.existsSync(mismatchOut), false);
mismatchHistory = await call("automation_history", { id: "approval-mismatch", limit: 5 });
assert.equal(mismatchHistory[0].status, "waiting");
fs.unlinkSync(path.join(stateDir, "wrong-ask-id"));
await call("automation_delete", { id: "approval-mismatch" });

const expiryOut = path.join(stateDir, "expiry.txt");
fs.writeFileSync(path.join(stateDir, "ask-status"), "open\n");
await call("automation_create", { workflow: JSON.stringify(approvalWorkflowFor("approval-expiry", "Expiry approval", null, expiryOut)) });
await call("automation_run", { id: "approval-expiry" });
let expiryHistory = await waitRun("approval-expiry", (run) => run.status === "waiting");
assert.equal(expiryHistory[0].status, "waiting");
fs.writeFileSync(path.join(stateDir, "ask-status"), "yes\n");
const expiryDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
expiryDb.prepare("UPDATE approvals SET next_poll_at=0, expires_at=0 WHERE workflow_id='approval-expiry'").run();
expiryDb.close();
expiryHistory = await waitRun("approval-expiry", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(expiryHistory[0].status, "expired", JSON.stringify(expiryHistory[0]));
assert.equal(fs.existsSync(expiryOut), false);
await call("automation_delete", { id: "approval-expiry" });

const replayOut = path.join(stateDir, "replay.txt");
fs.writeFileSync(path.join(stateDir, "ask-status"), "open\n");
await call("automation_create", { workflow: JSON.stringify(approvalWorkflowFor("approval-replay", "Replay approval", "replay-key", replayOut)) });
await call("automation_run", { id: "approval-replay" });
let replayHistory = await waitRun("approval-replay", (run) => run.status === "waiting");
assert.equal(replayHistory[0].status, "waiting");
fs.writeFileSync(path.join(stateDir, "ask-status"), "yes\n");
const replayDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
replayDb.prepare("UPDATE approvals SET next_poll_at=0 WHERE workflow_id='approval-replay'").run();
replayDb.close();
replayHistory = await waitRun("approval-replay", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(replayHistory[0].status, "succeeded", JSON.stringify(replayHistory[0]));
assert.equal(fs.readFileSync(replayOut, "utf8").trim().split("\n").length, 1);
await call("automation_run", { id: "approval-replay" });
replayHistory = await waitRun("approval-replay", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(replayHistory[0].status, "failed", JSON.stringify(replayHistory[0]));
assert.match(String(replayHistory[0].error || ""), /already attached/);
assert.equal(fs.readFileSync(replayOut, "utf8").trim().split("\n").length, 1);
await call("automation_delete", { id: "approval-replay" });

const pauseOut = path.join(stateDir, "pause.txt");
fs.writeFileSync(path.join(stateDir, "ask-status"), "open\n");
await call("automation_create", { workflow: JSON.stringify(approvalWorkflowFor("approval-pause", "Pause approval", null, pauseOut)) });
await call("automation_run", { id: "approval-pause" });
let pauseHistory = await waitRun("approval-pause", (run) => run.status === "waiting");
assert.equal(pauseHistory[0].status, "waiting");
fs.writeFileSync(path.join(stateDir, "ask-status"), "yes\n");
fs.writeFileSync(path.join(stateDir, "slow-asks-get"), "1\n");
const pauseDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
pauseDb.prepare("UPDATE approvals SET next_poll_at=0 WHERE workflow_id='approval-pause'").run();
pauseDb.close();
tick();
await sleep(80);
await call("automation_pause", { id: "approval-pause" });
await sleep(1000);
const pauseState = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
const pauseApproval = pauseState.prepare("SELECT status, last_error FROM approvals WHERE workflow_id='approval-pause'").get();
const pauseRun = pauseState.prepare("SELECT status FROM runs WHERE workflow_id='approval-pause' ORDER BY id DESC LIMIT 1").get();
pauseState.close();
assert.equal(pauseRun.status, "waiting", JSON.stringify(pauseRun));
assert.equal(pauseApproval.status, "waiting");
assert.match(String(pauseApproval.last_error || ""), /paused/);
assert.equal(fs.existsSync(pauseOut), false);
fs.unlinkSync(path.join(stateDir, "slow-asks-get"));
await call("automation_resume", { id: "approval-pause" });
pauseHistory = await waitRun("approval-pause", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(pauseHistory[0].status, "succeeded", JSON.stringify(pauseHistory[0]));
assert.equal(fs.readFileSync(pauseOut, "utf8").trim().split("\n").length, 1);
await call("automation_delete", { id: "approval-pause" });

const pauseExpiryOut = path.join(stateDir, "pause-expiry.txt");
fs.writeFileSync(path.join(stateDir, "ask-status"), "open\n");
await call("automation_create", { workflow: JSON.stringify(approvalWorkflowFor("approval-pause-expiry", "Pause expiry approval", null, pauseExpiryOut)) });
await call("automation_run", { id: "approval-pause-expiry" });
let pauseExpiryHistory = await waitRun("approval-pause-expiry", (run) => run.status === "waiting");
assert.equal(pauseExpiryHistory[0].status, "waiting");
await call("automation_pause", { id: "approval-pause-expiry" });
fs.writeFileSync(path.join(stateDir, "ask-status"), "yes\n");
const pauseExpiryDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
pauseExpiryDb.prepare("UPDATE approvals SET next_poll_at=0, expires_at=0 WHERE workflow_id='approval-pause-expiry'").run();
pauseExpiryDb.close();
tick();
await sleep(250);
await call("automation_resume", { id: "approval-pause-expiry" });
pauseExpiryHistory = await waitRun("approval-pause-expiry", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(pauseExpiryHistory[0].status, "expired", JSON.stringify(pauseExpiryHistory[0]));
assert.equal(fs.existsSync(pauseExpiryOut), false);
await call("automation_delete", { id: "approval-pause-expiry" });

const queueOut = path.join(stateDir, "queue.txt");
await call("automation_create", {
  workflow: JSON.stringify({
    schema: 1,
    id: "paused-queue",
    version: 1,
    name: "Paused queue",
    trigger: { type: "at", at: "2099-01-01T00:00:00Z", tz: "UTC" },
    steps: [{ id: "write", type: "shell", command: "printf 'ran\\n' >> \"$OUT\"", env: { OUT: queueOut } }],
  }),
});
await call("automation_pause", { id: "paused-queue" });
const queueDb = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
const queueVersion = queueDb.prepare("SELECT version, digest FROM workflow_versions WHERE workflow_id='paused-queue' ORDER BY version DESC LIMIT 1").get();
queueDb.prepare("INSERT INTO runs(workflow_id, workflow_version, definition_digest, trigger_kind, status, current_step_index, context_json, started_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?)").run(
  "paused-queue",
  queueVersion.version,
  queueVersion.digest,
  "cron",
  "queued",
  0,
  JSON.stringify({ steps: {} }),
  Date.now(),
  Date.now(),
);
queueDb.close();
tick();
await sleep(200);
const queueState = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
const queuedRun = queueState.prepare("SELECT status FROM runs WHERE workflow_id='paused-queue' ORDER BY id DESC LIMIT 1").get();
queueState.close();
assert.equal(queuedRun.status, "queued");
assert.equal(fs.existsSync(queueOut), false);
await call("automation_resume", { id: "paused-queue" });
const queueHistory = await waitRun("paused-queue", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(queueHistory[0].status, "succeeded", JSON.stringify(queueHistory[0]));
assert.equal(fs.readFileSync(queueOut, "utf8").trim(), "ran");
await call("automation_delete", { id: "paused-queue" });

let invalidAt = "";
try {
  await call("automation_create", {
    workflow: JSON.stringify({
      schema: 1,
      id: "bad-at",
      version: 1,
      name: "Bad at",
      trigger: { type: "at", at: "2026-02-30T09:00", tz: "UTC" },
      steps: [{ id: "echo", type: "shell", command: "true" }],
    }),
  });
} catch (error) {
  invalidAt = String(error.message);
}
assert.match(invalidAt, /invalid at time/);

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

const wrapper = path.join(codeDir, "agent-automation");
const wdBase = path.join(base, "watchdog");
fs.mkdirSync(wdBase, { recursive: true });
const missingOmp = path.join(wdBase, "missing-omp");
fs.writeFileSync(missingOmp, "#!/usr/bin/python3\nimport time\nwhile True:\n    time.sleep(0.2)\n", { mode: 0o755 });
const missingResult = spawnSync(wrapper, [], {
  env: {
    ...process.env,
    HOME: path.join(wdBase, "home"),
    UG_AUTOMATION_DIR: path.join(wdBase, "data-missing"),
    UG_AUTOMATION_HOST_SESSIONS: path.join(wdBase, "sessions-missing"),
    UG_OMP_BIN: missingOmp,
    UG_AUTOMATION_STARTUP_GRACE_MS: "250",
    UG_AUTOMATION_HEARTBEAT_TIMEOUT_MS: "250",
    UG_AUTOMATION_WATCHDOG_POLL_MS: "100",
  },
  encoding: "utf8",
  timeout: 5000,
});
assert.equal(missingResult.status, 1, JSON.stringify({ status: missingResult.status, signal: missingResult.signal, error: missingResult.error?.message, stderr: missingResult.stderr }));
assert.match(missingResult.stderr, /coordinator row is missing/);

const frozenOmp = path.join(wdBase, "frozen-omp");
fs.writeFileSync(frozenOmp, `#!/usr/bin/python3
import os
import sqlite3
import time
data = os.environ["UG_AUTOMATION_DIR"]
os.makedirs(data, exist_ok=True)
con = sqlite3.connect(os.path.join(data, "state.sqlite3"))
con.execute("PRAGMA journal_mode=WAL")
con.execute("CREATE TABLE IF NOT EXISTS coordinator (id INTEGER PRIMARY KEY, epoch TEXT NOT NULL, pid INTEGER NOT NULL, heartbeat_at INTEGER NOT NULL, started_at INTEGER NOT NULL)")
now = int(time.time() * 1000)
con.execute("INSERT OR REPLACE INTO coordinator(id,epoch,pid,heartbeat_at,started_at) VALUES(1,'watchdog',?,?,?)", (os.getpid(), now - 5000, now))
con.commit()
while True:
    time.sleep(0.2)
`, { mode: 0o755 });
const frozenResult = spawnSync(wrapper, [], {
  env: {
    ...process.env,
    HOME: path.join(wdBase, "home"),
    UG_AUTOMATION_DIR: path.join(wdBase, "data-frozen"),
    UG_AUTOMATION_HOST_SESSIONS: path.join(wdBase, "sessions-frozen"),
    UG_OMP_BIN: frozenOmp,
    UG_AUTOMATION_STARTUP_GRACE_MS: "250",
    UG_AUTOMATION_HEARTBEAT_TIMEOUT_MS: "250",
    UG_AUTOMATION_WATCHDOG_POLL_MS: "100",
  },
  encoding: "utf8",
  timeout: 5000,
});
assert.equal(frozenResult.status, 1, JSON.stringify({ status: frozenResult.status, signal: frozenResult.signal, error: frozenResult.error?.message, stderr: frozenResult.stderr }));
assert.match(frozenResult.stderr, /coordinator heartbeat is stale/);

const healthyOmp = path.join(wdBase, "healthy-omp");
fs.writeFileSync(healthyOmp, `#!/usr/bin/python3
import os
import sqlite3
import time
data = os.environ["UG_AUTOMATION_DIR"]
os.makedirs(data, exist_ok=True)
con = sqlite3.connect(os.path.join(data, "state.sqlite3"))
con.execute("PRAGMA journal_mode=WAL")
con.execute("CREATE TABLE IF NOT EXISTS coordinator (id INTEGER PRIMARY KEY, epoch TEXT NOT NULL, pid INTEGER NOT NULL, heartbeat_at INTEGER NOT NULL, started_at INTEGER NOT NULL)")
now = int(time.time() * 1000)
con.execute("INSERT OR REPLACE INTO coordinator(id,epoch,pid,heartbeat_at,started_at) VALUES(1,'healthy',?,?,?)", (os.getpid(), now, now))
con.commit()
while True:
    now = int(time.time() * 1000)
    con.execute("UPDATE coordinator SET heartbeat_at=? WHERE id=1", (now,))
    con.commit()
    time.sleep(0.05)
`, { mode: 0o755 });
const healthyEnv = {
  ...process.env,
  HOME: path.join(wdBase, "home"),
  UG_AUTOMATION_DIR: path.join(wdBase, "data-healthy"),
  UG_AUTOMATION_HOST_SESSIONS: path.join(wdBase, "sessions-healthy"),
};
const healthy = spawn(healthyOmp, [], { env: healthyEnv, stdio: "ignore" });
await sleep(600);
const healthyCheck = spawnSync(wrapper, ["--check"], { env: healthyEnv, encoding: "utf8", timeout: 5000 });
assert.equal(healthyCheck.status, 0, JSON.stringify({ status: healthyCheck.status, signal: healthyCheck.signal, error: healthyCheck.error?.message, stderr: healthyCheck.stderr }));
assert.match(healthyCheck.stdout, /automation coordinator heartbeat/);
healthy.kill("SIGTERM");
await new Promise((resolve) => healthy.once("exit", resolve));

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
