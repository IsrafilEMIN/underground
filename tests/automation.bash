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
  local bin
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
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { DatabaseSync } from "node:sqlite";

const [ext, codeDir, base] = process.argv.slice(2);
const dataDir = path.join(base, "data");
const stateDir = path.join(base, "state");
const pfDir = path.join(base, "pf");
fs.mkdirSync(path.join(stateDir, "stubs"), { recursive: true });
fs.mkdirSync(path.join(pfDir, "charges"), { recursive: true });
process.env.UG_AUTOMATION_DIR = dataDir;
process.env.UG_AUTOMATION_CODE_DIR = codeDir;
process.env.UG_AUTOMATION_TEMPLATES_DIR = codeDir;
process.env.UG_AUTOMATION_ROLE = "coordinator";
process.env.UG_AUTOMATION_TICK_MS = "50";
process.env.AUTO_STATE = stateDir;
process.env.AUTO_PF = pfDir;
process.env.UG_AUTOMATION_MCP_BIN = path.join(stateDir, "stubs", "hark-mcp");
process.env.PATH = path.join(stateDir, "stubs") + ":" + process.env.PATH;

const hark = [
  "#!/usr/bin/python3",
  "import json, os, sys",
  "tool = sys.argv[3]",
  "raw = sys.stdin.read()",
  "args = json.loads(raw) if raw.strip() else {}",
  "state = os.environ['AUTO_STATE']",
  "with open(os.path.join(state, 'mcp.log'), 'a') as f:",
  "    f.write(json.dumps({'tool': tool, 'args': args}) + '\\n')",
  "if tool == 'events_list':",
  "    print(json.dumps({'ok': True, 'value': {'events': [",
  "        {'id': 'evt_1', 'serviceId': 'svc_test', 'createdAt': '2026-12-18T01:00:00Z', 'body': '$12.34 | Popeyes | Test Card'},",
  "        {'id': 'evt_2', 'serviceId': 'svc_other', 'createdAt': '2026-12-18T01:00:00Z', 'body': 'other'}",
  "    ]}}))",
  "elif tool == 'asks_list':",
  "    asks = []",
  "    dyn = os.path.join(state, 'open-asks.json')",
  "    if os.path.exists(dyn):",
  "        asks = json.load(open(dyn))",
  "    print(json.dumps({'ok': True, 'value': {'asks': asks}}))",
  "elif tool == 'asks_get':",
  "    if args.get('id') == 'int_old_1':",
  "        ask = json.load(open(os.path.join(state, 'pending-ask.json')))",
  "    else:",
  "        ask = json.load(open(os.path.join(state, 'ask.json')))",
  "        ask['status'] = open(os.path.join(state, 'ask-status')).read().strip() if os.path.exists(os.path.join(state, 'ask-status')) else ask.get('status', 'open')",
  "    print(json.dumps({'ok': True, 'value': {'ask': ask}}))",
  "elif tool == 'asks_create':",
  "    ask = dict(args)",
  "    ask['id'] = 'int_RECEIPT_1' if args.get('kind') == 'choice' else 'int_APPROVAL_1'",
  "    ask['status'] = 'open'",
  "    if args.get('kind') == 'choice':",
  "        with open(os.path.join(state, 'created-ask.json'), 'w') as f:",
  "            json.dump(ask, f)",
  "    else:",
  "        with open(os.path.join(state, 'ask.json'), 'w') as f:",
  "            json.dump(ask, f)",
  "        if not os.path.exists(os.path.join(state, 'ask-status')):",
  "            open(os.path.join(state, 'ask-status'), 'w').write('open')",
  "    print(json.dumps({'ok': True, 'value': {'ask': ask}}))",
  "elif tool == 'notify':",
  "    print(json.dumps({'ok': True, 'value': {'ok': True}}))",
  "else:",
  "    print(json.dumps({'ok': False, 'error': 'unknown tool'}))",
  "    sys.exit(1)",
].join("\n") + "\n";
fs.writeFileSync(path.join(stateDir, "stubs", "hark-mcp"), hark, { mode: 0o755 });

const fin = [
  "#!/usr/bin/python3",
  "import json, os, sys",
  "state = os.environ['AUTO_STATE']",
  "pf = os.environ['AUTO_PF']",
  "args = sys.argv[1:]",
  "stdin = sys.stdin.read()",
  "with open(os.path.join(state, 'fin.log'), 'a') as f:",
  "    f.write(json.dumps({'args': args, 'stdin': stdin}) + '\\n')",
  "if args[:2] == ['applepay', 'sync']:",
  "    items = json.loads(stdin)",
  "    assert isinstance(items, list) and items and items[0]['serviceId'] == 'svc_test'",
  "    with open(os.path.join(pf, 'charges', 'applepay.csv'), 'a') as f:",
  "        f.write('evt_1,2026-12-18,Test Card,12.34,Popeyes\\n')",
  "    print(json.dumps({'added': 1, 'stored': 2}))",
  "elif args[:2] == ['applepay', 'pending']:",
  "    print(json.dumps('int_old_1'))",
  "elif args[:2] == ['applepay', 'answer']:",
  "    d = json.loads(stdin)",
  "    assert d['ask']['id'] == 'int_old_1'",
  "    print(json.dumps({'unhandled': []}))",
  "elif args[:2] == ['applepay', 'match']:",
  "    print(json.dumps([{'charge': 'evt_1', 'receipt': None}]))",
  "elif args[:2] == ['applepay', 'nag']:",
  "    print(json.dumps({'ask': {'project': 'Personal Agent', 'kind': 'choice', 'title': 'Receipts: missing receipts', 'prompt': 'Which charges have no receipt?', 'options': ['Sent', 'Later']}, 'ids': ['evt_1']}))",
  "elif args[:2] == ['applepay', 'sent']:",
  "    d = json.loads(stdin)",
  "    assert d['id'] == 'int_RECEIPT_1' and d['ids'] == ['evt_1']",
  "    with open(os.path.join(pf, 'charges', 'nag.json'), 'w') as f:",
  "        json.dump({'pending': d['id'], 'ids': d['ids']}, f)",
  "    print(json.dumps({'sent': True}))",
  "else:",
  "    raise SystemExit('bad fin args %r' % (args,))",
].join("\n") + "\n";
const finPath = path.join(stateDir, "fin");
fs.writeFileSync(finPath, fin, { mode: 0o755 });

fs.writeFileSync(path.join(stateDir, "pending-ask.json"), JSON.stringify({ id: "int_old_1", status: "open", title: "Receipts: previous", projectName: "Personal Agent" }));
fs.writeFileSync(path.join(pfDir, "charges", "applepay.csv"), "id,date,card,amount,merchant\n");
fs.writeFileSync(path.join(pfDir, "charges", "nag.json"), JSON.stringify({ pending: null, ids: [] }));
execFileSync("git", ["-C", pfDir, "init", "-q", "-b", "main"]);
execFileSync("git", ["-C", pfDir, "config", "user.email", "test@example.com"]);
execFileSync("git", ["-C", pfDir, "config", "user.name", "Test"]);
execFileSync("git", ["-C", pfDir, "add", "-A"]);
execFileSync("git", ["-C", pfDir, "commit", "-qm", "init"]);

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
assert.deepEqual(templates.templates.map((t) => t.name).sort(), ["fieldglass-weekly", "receipts-daily", "receipts-weekly"]);

const fieldglass = await call("automation_install_template", { name: "fieldglass-weekly" });
assert.equal(fieldglass.workflow.id, "fieldglass-weekly");
assert.equal(fieldglass.runtime.paused, true);
assert.deepEqual(fieldglass.workflow.steps.map((s) => s.id), ["fill", "notify_draft_count", "require_filled", "draft_digest", "ask_payload", "approval", "submit", "check_submit", "notify"]);
assert.equal(fieldglass.workflow.steps.find((s) => s.id === "approval").binding, "{{steps.draft_digest.digest}}");
assert.ok(fieldglass.workflow.steps.find((s) => s.id === "ask_payload").value.prompt.includes("{{steps.fill.total}}"));
const daily = await call("automation_install_template", { name: "receipts-daily", config: JSON.stringify({ receipts_service_id: "svc_test" }) });
assert.equal(daily.workflow.steps[1].env.RECEIPTS_SERVICE_ID, "svc_test");
let missingConfig = "";
try {
  await call("automation_install_template", { name: "receipts-weekly", config: "{}" });
} catch (error) {
  missingConfig = String(error.message);
}
assert.match(missingConfig, /requires config\.receipts_service_id/);

const approvalWorkflow = {
  schema: 1,
  id: "approval-smoke",
  version: 1,
  name: "Approval smoke",
  trigger: { type: "at", at: "2099-01-01T00:00:00Z", tz: "UTC" },
  steps: [
    { id: "snapshot", type: "shell", command: "printf '{\"id\":\"TS1\",\"week\":\"W1\",\"total\":\"7.50\",\"days\":[{\"date\":\"2026-12-14\",\"weekday\":\"Mon\",\"hours\":\"7.50\"}]}'" },
    { id: "digest", type: "digest", from: "snapshot", fields: ["id", "week", "total", "days"] },
    { id: "ask", type: "template", value: { project: "Personal Agent", kind: "yes_no", title: "Smoke approval", prompt: "Approve smoke?" } },
    { id: "approval", type: "approval", request: "{{steps.ask}}", binding: "{{steps.digest.digest}}", poll_ms: 1000, expires_ms: 60000 },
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

const weekly = await call("automation_install_template", {
  name: "receipts-weekly",
  config: JSON.stringify({ receipts_service_id: "svc_test", personal_finance_dir: pfDir }),
  start: true,
});
assert.equal(weekly.workflow.id, "receipts-weekly");
const weeklyPath = path.join(dataDir, "workflows", "receipts-weekly.json");
const weeklyDef = JSON.parse(fs.readFileSync(weeklyPath, "utf8"));
for (const step of weeklyDef.steps) {
  if (step.type === "shell" && step.command && step.command.includes(".local/bin/uv run")) {
    step.command = step.command.replace(/\$HOME\/\.local\/bin\/uv run --directory [^ ]+ fin/g, finPath);
  }
}
await call("automation_update", { id: "receipts-weekly", workflow: JSON.stringify(weeklyDef) });
await call("automation_run", { id: "receipts-weekly" });
let weeklyHistory = await waitRun("receipts-weekly", (run) => !["queued", "running", "waiting"].includes(run.status));
assert.equal(weeklyHistory[0].status, "succeeded", JSON.stringify(weeklyHistory[0]));
assert.deepEqual(weeklyHistory[0].steps.map((s) => s.status), Array(weeklyHistory[0].steps.length).fill("ok"));
const logLines = fs.readFileSync(path.join(stateDir, "mcp.log"), "utf8").trim().split("\n").map((line) => JSON.parse(line));
const created = logLines.find((entry) => entry.tool === "asks_create" && entry.args.kind === "choice");
assert.ok(created);
assert.equal(created.args.project, "Personal Agent");
assert.equal(created.args.title, "Receipts: missing receipts");
assert.equal(JSON.stringify(created.args).includes("receipts/"), false);
const finLog = fs.readFileSync(path.join(stateDir, "fin.log"), "utf8").trim().split("\n").map((line) => JSON.parse(line));
const sent = finLog.find((entry) => entry.args.join(" ") === "applepay sent");
assert.ok(sent);
assert.deepEqual(JSON.parse(sent.stdin), { id: "int_RECEIPT_1", ids: ["evt_1"] });
assert.ok(finLog.some((entry) => entry.args.join(" ") === "applepay answer"));
assert.match(execFileSync("git", ["-C", pfDir, "log", "-1", "--format=%s"], { encoding: "utf8" }).trim(), /^applepay: /);
assert.equal(execFileSync("git", ["-C", pfDir, "status", "--short"], { encoding: "utf8" }).trim(), "");

fs.writeFileSync(path.join(stateDir, "open-asks.json"), JSON.stringify([{ id: "int_open", projectName: "Personal Agent", title: "Receipts: existing" }]));
await call("automation_run", { id: "receipts-weekly" });
weeklyHistory = await waitRun("receipts-weekly", (run) => run.status === "failed", 80);
assert.equal(weeklyHistory[0].status, "failed");
assert.match(weeklyHistory[0].error, /open receipt ask already exists/);
const after = fs.readFileSync(path.join(stateDir, "mcp.log"), "utf8").trim().split("\n").map((line) => JSON.parse(line));
assert.equal(after.filter((entry) => entry.tool === "asks_create" && entry.args.kind === "choice").length, 1);

for (const fn of handlers.session_shutdown || []) await fn();
console.log("AUTOMATION-SMOKE-OK");
process.exit(0);
EOF
  out=$(
    BUN_BE_BUN=1 "$js" $flag "$UG_TMPDIR/harness.mjs" \
      "$root/host/agent/automation-extension.ts" "$root/host/agent" "$UG_TMPDIR" 2>&1
  ) || rc=$?
  ((rc == 0)) || fail "automation smoke failed (rc $rc): $out"
  assert_contains 'AUTOMATION-SMOKE-OK' "$out" 'the automation extension did not complete the smoke run'
}
