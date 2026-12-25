# shellcheck shell=bash

in_run() {
  al_run '
const seen = path.join(base, "seen");
process.env.SEEN = seen;
const show = "printf \"%s\\n\" \"${AUTOMATION_INPUTS-none}\" >>\"$SEEN\"";
const inputs = {
  limit: { type: "number", description: "How many", min: 1, max: 10, default: 3 },
  extra: { type: "number", description: "One more", min: 0, max: 5 },
};
const lines = () => (fs.existsSync(seen) ? fs.readFileSync(seen, "utf8").trim().split("\n") : []);
const run = (values) => call("automation_run", { id: "job", inputs: values });
const runs = () => sql("SELECT * FROM runs WHERE workflow_id=? ORDER BY id", "job");
const refused = async (values, pattern, text) => {
  await assert.rejects(run(values), pattern, text);
  assert.equal(runs().length, 0, `${text}: no run is made`);
};
const ask = {
  steps: [
    { id: "what", type: "template", value: { limit: "{{inputs.limit}}" } },
    { id: "bind", type: "digest", from: "what" },
    { id: "ok", type: "approval", server: "hark", create_tool: "asks_create", get_tool: "asks_get", request: { title: "Go on?" }, binding: "{{steps.bind.digest}}", poll_ms: 120000 },
    { id: "submit", type: "shell", command: show },
  ],
};
const waiting = async () => {
  await create("job", show, { inputs, ...ask });
  await run({ limit: 5 });
  await settle(() => status("job") === "waiting", 60);
  assert.equal(status("job"), "waiting", `the first run waits for an answer (${runs()[0].error})`);
};
const answer = (text) => fs.writeFileSync(`${log}.answer`, text);
const open = () => runs().filter((item) => ["queued", "running", "waiting"].includes(item.status));
await load();
'"$1"
}

t_33_1() {
  in_run '
await create("job", show, { inputs });
await run({ extra: 2.5 });
await settle(() => lines().length > 0, 60);
await settle(() => status("job") === "succeeded", 60);
assert.deepEqual(JSON.parse(lines()[0]), { limit: 3, extra: 2.5 }, "a step gets the given value and the default");
assert.deepEqual((await call("automation_history", { id: "job" }))[0].inputs, { limit: 3, extra: 2.5 }, "the history shows the values");
'
}

t_33_2() {
  in_run '
await create("job", show, { inputs });
await refused({ other: 1 }, /unknown input "other"/, "an unknown name is refused");
await refused({ constructor: 1 }, /unknown input "constructor"/, "a built-in name is refused");
'
}

t_33_3() {
  in_run '
await create("job", show, { inputs });
for (const value of ["5", true, null, [5], { a: 1 }]) await refused({ limit: value }, /limit must be a number/, `${JSON.stringify(value)} is refused`);
await refused([5], /unknown input|must be an object/, "a list of values is refused");
'
}

t_33_4() {
  in_run '
await create("job", show, { inputs });
await refused({ limit: 0.9 }, /from 1 to 10/, "a value below min is refused");
await refused({ limit: 11 }, /from 1 to 10/, "a value above max is refused");
await run({ limit: 10 });
assert.equal(runs().length, 1, "the limit itself is allowed");
'
}

t_33_5() {
  in_run '
await create("job", show);
await refused({ limit: 5 }, /unknown input/, "a workflow without inputs takes no values");
await call("automation_run", { id: "job" });
assert.equal((await run({})).status, "already_active", "a second run without values answers as before");
await settle(() => lines().length > 0, 60);
assert.equal(lines()[0], "none", "a workflow without inputs gets no variable");
assert.equal("inputs" in (await call("automation_history", { id: "job" }))[0], false, "its history shows no inputs");
'
}

t_33_6() {
  in_run '
await create("job", show, { inputs });
sql("UPDATE workflow_runtime SET next_due_at=1");
await settle(() => lines().length > 0, 60);
assert.equal(lines()[0], JSON.stringify({ limit: 3 }), "a scheduled run gets only the defaults");
assert.equal(runs()[0].trigger_kind, "at", "the run was started by its time");
'
}

t_33_7() {
  in_run '
await create("job", show, { inputs });
await run({ limit: 9, extra: 4 });
await settle(() => status("job") === "succeeded", 60);
await call("automation_run", { id: "job" });
await settle(() => lines().length > 1, 60);
assert.equal(lines()[1], JSON.stringify({ limit: 3 }), "the values of one run do not reach the next run");
'
}

t_33_8() {
  in_run '
await assert.rejects(create("job", "echo {{ inputs.limit }}", { inputs }), /command cannot contain inputs/, "a command cannot hold an input");
await create("job", show, { inputs });
await refused({ limit: "1; touch hacked" }, /must be a number/, "text with shell characters is refused");
await refused({ "$(touch hacked)": 1 }, /unknown input/, "a name with shell characters is refused");
'
}

t_33_9() {
  in_run '
await waiting();
answer("declined");
assert.equal((await run({ limit: 7 })).status, "queued", "a declined run makes room at once");
assert.deepEqual(runs().map((item) => item.status), ["denied", "queued"], "the old run ended and the new one is ready");
answer("open");
await settle(() => status("job") === "waiting", 60);
answer("expired");
assert.equal((await run({ limit: 8 })).status, "queued", "an expired run makes room at once");
assert.equal(open().length, 1, "only one run is open");
assert.equal(lines().length, 0, "nothing was submitted");
'
}

t_33_10() {
  in_run '
await waiting();
await assert.rejects(run({ limit: 7 }), /still waits for your answer\. The values were NOT used/, "an open ask refuses the new values");
fs.writeFileSync(`${log}.down`, "");
await assert.rejects(run({ limit: 7 }), /could not be read .*The values were NOT used/s, "an ask that cannot be read refuses the new values");
assert.equal(runs().length, 1, "no second run is made");
assert.equal(JSON.parse(runs()[0].context_json).inputs.limit, 5, "the open run keeps its own values");
'
}

t_33_11() {
  in_run '
await waiting();
answer("approved");
sql("UPDATE approvals SET next_poll_at=0");
const [, second] = await Promise.all([settle(), run({ limit: 7 }).then(() => "queued", (error) => error.message)]);
assert.match(second, /The values were NOT used/, "an approved run refuses the new values");
await settle(() => status("job") === "succeeded", 60);
await settle();
assert.equal(lines().length, 1, "the approved run submits exactly once");
assert.equal(JSON.parse(lines()[0]).limit, 5, "it submits the approved value");
assert.equal(runs().length, 1, "no second run is made");
'
}

t_33_13() {
  in_run '
await create("job", show, { steps: [{ id: "deaf", type: "shell", command: "exec <&-; sleep 0.2", stdin: "x".repeat(300000) }] });
await call("automation_run", { id: "job" });
await settle(() => status("job") === "succeeded", 60);
assert.equal(status("job"), "succeeded", "a step that ignores its input does not stop the service");
'
}

t_33_14() {
  in_run '
await create("job", show, {
  inputs,
  steps: [
    { id: "what", type: "template", value: { limit: "{{inputs.limit}}", text: "up to {{inputs.limit}}" } },
    { id: "tell", type: "mcp", server: "hark", tool: "notify", args: { limit: "{{inputs.limit}}" } },
  ],
});
await run({ limit: 4 });
await settle(() => status("job") === "succeeded", 60);
const [what] = (await call("automation_history", { id: "job" }))[0].steps;
assert.deepEqual(what.output, { limit: 4, text: "up to 4" }, "a template reads the input as a number");
assert.deepEqual(alerts(), [{ limit: 4 }], "an MCP argument reads the input as a number");
'
}

t_33_15() {
  in_run '
await create("job", show, {
  inputs: { extra: inputs.extra },
  steps: [
    { id: "all", type: "template", value: "{{inputs}}" },
    { id: "bind", type: "digest", from: "all" },
    { id: "tell", type: "mcp", server: "hark", tool: "notify", args: { given: "{{inputs}}" } },
    { id: "fetch", type: "shell", command: show },
  ],
});
const check = async (count, values, text) => {
  await settle(() => lines().length === count && status("job") === "succeeded", 60);
  assert.equal(status("job"), "succeeded", `${text}: the run ends well (${runs().at(-1).error})`);
  assert.deepEqual((await call("automation_history", { id: "job" }))[0].steps[0].output, values, `${text}: a template gets the object`);
  assert.deepEqual(alerts().at(-1), { given: values }, `${text}: an MCP argument gets the object`);
  assert.deepEqual(JSON.parse(lines().at(-1)), values, `${text}: AUTOMATION_INPUTS holds the same`);
};
sql("UPDATE workflow_runtime SET next_due_at=1");
await check(1, {}, "scheduled run");
assert.equal(runs()[0].trigger_kind, "at", "the first run was started by its time");
await call("automation_run", { id: "job" });
await check(2, {}, "manual run without values");
await run({ extra: 2 });
await check(3, { extra: 2 }, "run with a value");
'
}

t_33_16() {
  in_run '
await waiting();
const chat = {};
process.env.UG_AUTOMATION_ROLE = "chat";
(await import(pathToFileURL(copyOf("chat.ts")).href)).default({ zod, registerTool: (def) => (chat[def.name] = def), on: () => {} });
answer("approved");
fs.writeFileSync(`${log}.slow`, "");
let reply = "";
const second = chat.automation_run.execute("1", { id: "job", inputs: { limit: 7 } }).then((result) => (reply = result.content[0].text));
for (let i = 0; i < 300 && !fs.existsSync(`${log}.reading`); i++) await new Promise((resolve) => setTimeout(resolve, 20));
assert.ok(fs.existsSync(`${log}.reading`), "the chat starts to read the ask");
sql("UPDATE approvals SET next_poll_at=0");
await settle(() => status("job") === "succeeded", 60);
assert.equal(status("job"), "succeeded", "the service approves and ends the old run");
assert.equal(reply, "", "the chat still reads the ask at that moment");
fs.writeFileSync(`${log}.go`, "");
await second;
assert.match(reply, /was approved.*The values were NOT used/, "a run that was approved and ended during the check refuses the new values");
await settle();
assert.equal(runs().length, 1, "no second run is made");
assert.equal(lines().length, 1, "only one submit");
'
}

t_33_12() {
  in_run '
await create("job", show, { inputs });
await run({ limit: 6 });
assert.equal(status("job"), "queued", "the run waits for its start");
for (const fn of handlers.session_shutdown || []) await fn({}, ctx);
timers.length = 0;
for (const name of Object.keys(handlers)) delete handlers[name];
await load(copyOf("again.ts"));
await settle(() => lines().length > 0, 60);
assert.equal(lines()[0], JSON.stringify({ limit: 6 }), "a restart keeps the values of a queued run");
'
}
