# shellcheck shell=bash

al_run() {
  local js="" flag="" rc=0 out ext=$UG_REPO_ROOT/host/agent/automation-extension.ts
  au_runtime
  cat >"$UG_TMPDIR/mcp" <<'EOF'
#!/bin/bash
case $3 in
  asks_create)
    cat >/dev/null
    printf '{"ok":true,"value":{"ask":{"id":"ask_%s","status":"open"}}}\n' "$RANDOM"
    exit 0
    ;;
  asks_get)
    [[ ! -e $ALERT_LOG.down ]] || { cat >/dev/null; echo 'no network' >&2; exit 1; }
    if mv "$ALERT_LOG.slow" "$ALERT_LOG.reading" 2>/dev/null; then
      until [[ -e $ALERT_LOG.go ]]; do sleep 0.05; done
    fi
    printf '{"ok":true,"value":{"ask":{"id":%s,"status":"%s"}}}\n' "$(jq .id)" "$(cat "$ALERT_LOG.answer" 2>/dev/null || echo open)"
    exit 0
    ;;
  notify) ;;
  *) exit 9 ;;
esac
cat >>"$ALERT_LOG"
printf '\n' >>"$ALERT_LOG"
[[ ! -e $ALERT_LOG.fail ]] || { echo 'no network' >&2; exit 1; }
printf '{"ok":true,"value":{"id":"n1"}}\n'
EOF
  chmod +x "$UG_TMPDIR/mcp"
  cat >"$UG_TMPDIR/head.mjs" <<'EOF'
import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { DatabaseSync } from "node:sqlite";

process.on("uncaughtException", (error) => {
  console.log(`CASE ${error.message}`);
  process.exit(1);
});
const [ext, base] = process.argv.slice(2);
const dataDir = path.join(base, "data");
const log = path.join(base, "alerts");
fs.mkdirSync(dataDir);
Object.assign(process.env, {
  UG_AUTOMATION_DIR: dataDir,
  UG_AUTOMATION_TEMPLATES_DIR: base,
  UG_AUTOMATION_ROLE: "coordinator",
  UG_AUTOMATION_MCP_BIN: path.join(base, "mcp"),
  ALERT_LOG: log,
});
const tools = {};
const handlers = {};
const timers = [];
const field = () => ({ optional: () => ({}) });
const ctx = {
  mode: "rpc",
  hasUI: false,
  cwd: dataDir,
  sessionManager: { getSessionId: () => "host-session" },
  setInterval: (fn) => timers.push(fn),
  clearTimer: () => {},
};
const zod = { object: field, string: field, number: field, boolean: field, record: field, unknown: field };
const copyOf = (name) => {
  fs.copyFileSync(ext, path.join(base, name));
  return path.join(base, name);
};
const load = async (file = ext) => {
  (await import(pathToFileURL(file).href)).default({
    zod,
    registerTool: (def) => (tools[def.name] = def),
    on: (name, handler) => (handlers[name] ||= []).push(handler),
  });
  for (const fn of handlers.session_start || []) await fn({ reason: "startup" }, ctx);
};
const call = async (name, params) => {
  const text = (await tools[name].execute("1", params, undefined, undefined, ctx)).content[0].text;
  if (text.startsWith("error:")) throw new Error(`${name}: ${text}`);
  return JSON.parse(text);
};
const sql = (text, ...args) => {
  const db = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
  db.exec("PRAGMA busy_timeout=5000");
  try {
    return db.prepare(text).all(...args);
  } finally {
    db.close();
  }
};
// Only finished lines: the stand-in opens the file before it writes, and ends each alert with a new line.
const alerts = () => (fs.existsSync(log) ? fs.readFileSync(log, "utf8").split("\n").slice(0, -1).filter(Boolean).map((line) => JSON.parse(line)) : []);
const settle = async (done = () => false, rounds = 12) => {
  for (let i = 0; i < rounds && !done(); i++) {
    for (const fn of timers) fn();
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
};
const create = (id, command, extra = {}) =>
  call("automation_create", {
    workflow: JSON.stringify({
      schema: 1,
      id,
      version: 1,
      name: `Name of ${id}`,
      trigger: { type: "at", at: "2099-01-01T00:00:00Z", tz: "UTC" },
      steps: [{ id: "fetch", type: "shell", command }],
      ...extra,
    }),
  });
const start = async (id, command) => {
  await create(id, command);
  await call("automation_run", { id });
};
const status = (id) => sql("SELECT status FROM runs WHERE workflow_id=? ORDER BY id DESC", id)[0]?.status;
const retryNow = () => sql("UPDATE run_alerts SET next_try_at=0");
EOF
  { cat "$UG_TMPDIR/head.mjs"; printf '%s\n' "$1" 'console.log("ALERTS-OK");' 'process.exit(0);'; } >"$UG_TMPDIR/alerts.mjs"
  out=$(BUN_BE_BUN=1 "$js" $flag "$UG_TMPDIR/alerts.mjs" "$ext" "$UG_TMPDIR" 2>&1) || rc=$?
  ((rc == 0)) || fail "${out##*CASE }"
  assert_contains ALERTS-OK "$out" 'the alert test did not finish'
}

t_32_1() {
  al_run '
await load();
await start("job", "exit 3");
await settle(() => sql("SELECT sent_at FROM run_alerts")[0]?.sent_at, 60);
retryNow();
await settle();
assert.equal(status("job"), "failed");
assert.equal(alerts().length, 1, "one failed run gives one alert");
assert.match(alerts()[0].title, /Name of job/, "the alert names the job");
'
}

t_32_2() {
  al_run '
fs.writeFileSync(`${log}.fail`, "");
await load();
await start("job", "exit 3");
await settle(() => alerts().length > 0, 60);
await settle();
assert.equal(alerts().length, 1, "a failed send waits before the next try");
for (let tries = 2; tries <= 5; tries++) {
  retryNow();
  await settle(() => alerts().length >= tries, 60);
  assert.equal(alerts().length, tries, "a failed send is tried again");
}
await settle();
retryNow();
await settle();
assert.equal(alerts().length, 5, "no more than 5 tries");
'
}

t_32_3() {
  al_run '
fs.writeFileSync(`${log}.fail`, "");
await load();
await start("job", "exit 3");
await settle(() => alerts().length > 0, 60);
await settle();
sql("DELETE FROM run_alerts");
sql("UPDATE runs SET finished_at=?", Date.now() - 86400000 - 1000);
await settle();
assert.equal(alerts().length, 1, "a run that ended more than a day ago gives no alert");
'
}

t_32_4() {
  al_run '
fs.writeFileSync(`${log}.fail`, "");
await load();
await start("job", "exit 3");
await settle(() => alerts().length > 0, 60);
await settle();
await call("automation_delete", { id: "job" });
retryNow();
await settle();
assert.equal(status("job"), "failed");
assert.equal(alerts().length, 1, "a deleted job gives no more alerts");
'
}

t_32_5() {
  al_run '
const db = new DatabaseSync(path.join(dataDir, "state.sqlite3"));
db.exec("CREATE TABLE run_alerts (wrong INTEGER)");
db.close();
await load();
await start("broken", "exit 3");
await settle(() => status("broken") === "failed", 60);
await start("good", "true");
await settle(() => status("good") === "succeeded", 60);
assert.equal(status("broken"), "failed", "a job that fails is recorded");
assert.equal(status("good"), "succeeded", "jobs still run when the alert cannot work");
'
}

t_32_6() {
  al_run '
await load();
await start("job", "echo opaque-value-1; echo opaque-value-2 >&2; exit 3");
await settle(() => alerts().length > 0, 60);
assert.match(sql("SELECT error FROM runs")[0].error, /opaque-value-2/, "the history keeps the error");
const text = JSON.stringify(alerts());
assert.doesNotMatch(text, /opaque-value/, "the output of a step never goes into an alert");
assert.match(text, /Step fetch failed/, "the alert names the step");
'
}

t_32_8() {
  al_run '
await load();
await create("job", "exit 3", { project: "some project" });
await call("automation_run", { id: "job" });
await settle(() => alerts().length > 0, 60);
assert.equal(alerts()[0]?.project, "some project", "the alert goes to the project of the job");
'
}

t_32_9() {
  al_run '
await load();
await start("job", "exit 3");
await settle(() => alerts().length > 0, 60);
assert.equal(alerts().length, 1, "the failed run gives an alert");
assert.ok(!("project" in alerts()[0]), "a job without a project sends no project");
'
}

t_32_10() {
  al_run '
await load();
for (const project of ["", "  ", 7, null, ["a"]])
  await assert.rejects(create("job", "true", { project }), /project must be a non-empty string/, `the project ${JSON.stringify(project)} is refused`);
'
}

t_32_7() {
  assert_contains '<key>ProcessType</key>
  <string>Standard</string>' "$(cat "$UG_REPO_ROOT/host/agent/com.underground.agent-automation.plist")" \
    'the automation service runs at normal priority'
}
