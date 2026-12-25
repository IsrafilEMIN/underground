// @ts-nocheck
import { spawn } from "node:child_process";
import { createHash, randomUUID } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { DatabaseSync } from "node:sqlite";

const SCHEMA = 1;
const MODULE_DIR = path.dirname(fileURLToPath(import.meta.url));
const ROLE = process.env.UG_AUTOMATION_ROLE || "chat";
const MAX_ACTIVE_RUNS = 4;
const STEP_TYPES = new Set(["shell", "mcp", "template", "digest", "extract", "assert", "approval", "prompt"]);
const ALERT_TRIES = 5;
const ALERT_RETRY_MS = 300000;
const ALERT_WINDOW_MS = 86400000;
const CONDITION_OPS = new Set([
  "eq",
  "ne",
  "truthy",
  "falsy",
  "contains",
  "startsWith",
  "matches",
  "lengthEq",
  "lengthLte",
  "lengthGte",
  "gt",
  "gte",
  "lt",
  "lte",
]);
const WEEKDAYS = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];

class AutomationError extends Error {}

function info(message) {
  if (process.env.UG_AUTOMATION_DEBUG) process.stderr.write(`automation: ${message}\n`);
}

function logError(message) {
  process.stderr.write(`automation ${new Date().toISOString()} ERROR ${message}\n`);
}

function paths() {
  const home = process.env.HOME || os.homedir();
  const dataDir = path.resolve(process.env.UG_AUTOMATION_DIR || path.join(home, ".omp", "agent", "automations"));
  const codeDir = path.resolve(process.env.UG_AUTOMATION_CODE_DIR || MODULE_DIR);
  return {
    home,
    dataDir,
    codeDir,
    workflowsDir: path.join(dataDir, "workflows"),
    sessionsDir: path.join(dataDir, "sessions"),
    templatesDir: path.resolve(
      process.env.UG_AUTOMATION_TEMPLATES_DIR || path.join(home, ".config", "underground", "automations", "templates"),
    ),
    dbPath: path.join(dataDir, "state.sqlite3"),
  };
}

function ensurePrivateDir(dir) {
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const stat = fs.lstatSync(dir);
  if (stat.isSymbolicLink() || !stat.isDirectory()) throw new AutomationError(`private directory is not a real directory: ${dir}`);
  try {
    fs.chmodSync(dir, 0o700);
  } catch (error) {
    throw new AutomationError(`cannot secure private directory ${dir}: ${error instanceof Error ? error.message : String(error)}`);
  }
}

function ensurePrivateFile(file) {
  let stat;
  try {
    stat = fs.lstatSync(file);
  } catch (error) {
    if (error?.code === "ENOENT") return;
    throw new AutomationError(`cannot inspect private file ${file}: ${error instanceof Error ? error.message : String(error)}`);
  }
  if (stat.isSymbolicLink() || !stat.isFile()) throw new AutomationError(`private file is not a regular file: ${file}`);
  try {
    fs.chmodSync(file, 0o600);
  } catch (error) {
    throw new AutomationError(`cannot secure private file ${file}: ${error instanceof Error ? error.message : String(error)}`);
  }
}

function fileExists(file) {
  try {
    fs.accessSync(file);
    return true;
  } catch {
    return false;
  }
}

function nowMs() {
  return Date.now();
}

function sha256(text) {
  return createHash("sha256").update(text).digest("hex");
}

function canonicalStringify(value) {
  if (value === null || typeof value !== "object") return JSON.stringify(value);
  if (Array.isArray(value)) return `[${value.map((item) => canonicalStringify(item === undefined ? null : item)).join(",")}]`;
  const keys = Object.keys(value)
    .filter((key) => value[key] !== undefined)
    .sort();
  return `{${keys.map((key) => `${JSON.stringify(key)}:${canonicalStringify(value[key])}`).join(",")}}`;
}

function deepEqual(a, b) {
  return canonicalStringify(a) === canonicalStringify(b);
}

function truncate(text, limit = 16000) {
  const value = String(text ?? "");
  if (value.length <= limit) return value;
  return `${value.slice(0, limit)}\n...[truncated ${value.length - limit} chars]`;
}

function ensureValidTimezone(tz) {
  if (typeof tz !== "string" || !tz.trim()) throw new AutomationError("trigger timezone is required");
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz }).format(new Date());
  } catch {
    throw new AutomationError(`unknown timezone ${JSON.stringify(tz)}`);
  }
  return tz;
}

function normalizeTrigger(input) {
  if (!input || typeof input !== "object" || Array.isArray(input)) throw new AutomationError("trigger must be an object");
  const kind = input.type;
  const tz = ensureValidTimezone(input.tz || "UTC");
  if (kind === "at") {
    if (input.at === undefined || input.at === null) throw new AutomationError("at trigger needs at");
    parseAtMs(input.at, tz);
    return { type: "at", at: input.at, tz };
  }
  if (kind === "every") {
    const value = input.every ?? input.interval;
    if (value === undefined || value === null) throw new AutomationError("every trigger needs every");
    parseIntervalSeconds(value);
    return { type: "every", every: value, tz };
  }
  if (kind === "cron") {
    if (!input.cron) throw new AutomationError("cron trigger needs cron");
    const cron = String(input.cron);
    parseCron(cron);
    nextCronMs(cron, tz, nowMs());
    return { type: "cron", cron, tz };
  }
  throw new AutomationError(`unknown trigger type ${JSON.stringify(kind)}`);
}

function parseIntervalSeconds(value) {
  let seconds;
  if (typeof value === "number" && Number.isFinite(value)) {
    seconds = value;
  } else if (typeof value === "string") {
    const match = value.match(/^\s*(\d+(?:\.\d+)?)\s*([A-Za-z]+)\s*$/);
    if (!match) throw new AutomationError(`invalid interval ${JSON.stringify(value)}`);
    const amount = Number(match[1]);
    const unit = match[2].toLowerCase();
    const units = {
      s: 1,
      sec: 1,
      secs: 1,
      second: 1,
      seconds: 1,
      m: 60,
      min: 60,
      mins: 60,
      minute: 60,
      minutes: 60,
      h: 3600,
      hr: 3600,
      hrs: 3600,
      hour: 3600,
      hours: 3600,
      d: 86400,
      day: 86400,
      days: 86400,
    };
    if (!(unit in units)) throw new AutomationError(`invalid interval unit ${JSON.stringify(match[2])}`);
    seconds = amount * units[unit];
  } else {
    throw new AutomationError("invalid interval");
  }
  if (!(seconds > 0)) throw new AutomationError("interval must be positive");
  return seconds;
}

function parseCronField(text, lo, hi, name, isDow = false) {
  const values = new Set();
  for (const rawPart of String(text).split(",")) {
    const part = rawPart.trim();
    if (!part) throw new AutomationError(`empty cron ${name} field`);
    let base = part;
    let step = 1;
    if (part.includes("/")) {
      const idx = part.indexOf("/");
      base = part.slice(0, idx);
      const stepText = part.slice(idx + 1);
      if (!/^\d+$/.test(stepText) || Number(stepText) < 1) throw new AutomationError(`invalid cron step ${JSON.stringify(stepText)} in ${name}`);
      step = Number(stepText);
    }
    let start;
    let end;
    if (base === "*") {
      start = lo;
      end = hi;
    } else if (base.includes("-")) {
      const [a, b] = base.split("-");
      if (!/^\d+$/.test(a || "") || !/^\d+$/.test(b || "")) throw new AutomationError(`invalid cron range ${JSON.stringify(base)} in ${name}`);
      start = Number(a);
      end = Number(b);
    } else if (/^\d+$/.test(base)) {
      start = Number(base);
      end = part.includes("/") ? hi : start;
    } else {
      throw new AutomationError(`invalid cron token ${JSON.stringify(base)} in ${name}`);
    }
    if (start < lo || end > hi || start > end) throw new AutomationError(`cron ${name} value out of range: ${JSON.stringify(part)}`);
    for (let value = start; value <= end; value += step) {
      values.add(isDow && value === 7 ? 0 : value);
    }
  }
  if (!values.size) throw new AutomationError(`empty cron ${name} field`);
  return values;
}

function parseCron(expr) {
  const parts = String(expr).trim().split(/\s+/);
  if (parts.length !== 5) throw new AutomationError("cron expression must have 5 fields");
  return {
    minute: parseCronField(parts[0], 0, 59, "minute"),
    hour: parseCronField(parts[1], 0, 23, "hour"),
    dom: parseCronField(parts[2], 1, 31, "day-of-month"),
    month: parseCronField(parts[3], 1, 12, "month"),
    dow: parseCronField(parts[4], 0, 7, "day-of-week", true),
    domRestricted: parts[2].trim() !== "*",
    dowRestricted: parts[4].trim() !== "*",
  };
}

const formatterCache = new Map();
function tzFormatter(tz) {
  ensureValidTimezone(tz);
  let formatter = formatterCache.get(tz);
  if (!formatter) {
    formatter = new Intl.DateTimeFormat("en-US", {
      timeZone: tz,
      year: "numeric",
      month: "2-digit",
      day: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
      second: "2-digit",
      hourCycle: "h23",
      weekday: "short",
    });
    formatterCache.set(tz, formatter);
  }
  return formatter;
}

function zonedParts(ms, tz) {
  const map = {};
  for (const part of tzFormatter(tz).formatToParts(new Date(ms))) {
    if (part.type !== "literal") map[part.type] = part.value;
  }
  return {
    year: Number(map.year),
    month: Number(map.month),
    day: Number(map.day),
    hour: Number(map.hour) % 24,
    minute: Number(map.minute),
    second: Number(map.second),
    weekday: WEEKDAYS.indexOf(map.weekday),
  };
}

function zonedToMs(tz, year, month, day, hour, minute, second = 0) {
  const target = Date.UTC(year, month - 1, day, hour, minute, second);
  let guess = target;
  for (let i = 0; i < 4; i++) {
    const parts = zonedParts(guess, tz);
    const asUtc = Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second);
    if (asUtc === target) return guess;
    guess += target - asUtc;
  }
  const parts = zonedParts(guess, tz);
  if (Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second) !== target) return null;
  return guess;
}

function validCalendarParts(year, month, day, hour, minute, second = 0) {
  if (![year, month, day, hour, minute, second].every(Number.isInteger)) return false;
  if (year < 1 || month < 1 || month > 12 || hour < 0 || hour > 23 || minute < 0 || minute > 59 || second < 0 || second > 59) return false;
  const date = new Date(0);
  date.setUTCFullYear(year, month - 1, day);
  date.setUTCHours(hour, minute, second, 0);
  return date.getUTCFullYear() === year && date.getUTCMonth() === month - 1 && date.getUTCDate() === day && date.getUTCHours() === hour && date.getUTCMinutes() === minute && date.getUTCSeconds() === second;
}

function parseAtMs(text, tz) {
  if (typeof text === "number" && Number.isFinite(text)) return text < 1e11 ? text * 1000 : text;
  const raw = String(text).trim();
  if (/^\d+$/.test(raw)) {
    const num = Number(raw);
    return num < 1e11 ? num * 1000 : num;
  }
  if (/[zZ]$|[+-]\d\d:?\d\d$/.test(raw)) {
    const match = raw.match(/^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(?:[zZ]|[+-]\d\d:?\d\d)$/);
    if (!match || !validCalendarParts(Number(match[1]), Number(match[2]), Number(match[3]), Number(match[4]), Number(match[5]), Number(match[6] || 0))) {
      throw new AutomationError(`invalid at time ${JSON.stringify(text)}`);
    }
    const ms = Date.parse(raw);
    if (!Number.isFinite(ms)) throw new AutomationError(`invalid at time ${JSON.stringify(text)}`);
    return ms;
  }
  const match = raw.match(/^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?$/);
  if (!match) throw new AutomationError(`invalid at time ${JSON.stringify(text)}`);
  const year = Number(match[1]);
  const month = Number(match[2]);
  const day = Number(match[3]);
  const hour = Number(match[4]);
  const minute = Number(match[5]);
  const second = Number(match[6] || 0);
  if (!validCalendarParts(year, month, day, hour, minute, second)) throw new AutomationError(`invalid at time ${JSON.stringify(text)}`);
  const ms = zonedToMs(tz, year, month, day, hour, minute, second);
  if (ms === null) throw new AutomationError(`at time ${JSON.stringify(text)} does not exist in ${tz}`);
  return ms;
}

function cronDayMatches(spec, year, month, day) {
  const dow = new Date(Date.UTC(year, month - 1, day)).getUTCDay();
  const domOk = spec.dom.has(day);
  const dowOk = spec.dow.has(dow);
  if (spec.domRestricted && spec.dowRestricted) return domOk || dowOk;
  return domOk && dowOk;
}

function nextCronMs(expr, tz, afterMs) {
  const spec = parseCron(expr);
  const after = zonedParts(afterMs, tz);
  const startDay = Date.UTC(after.year, after.month - 1, after.day);
  const hours = [...spec.hour].sort((a, b) => a - b);
  const minutes = [...spec.minute].sort((a, b) => a - b);
  for (let offset = 0; offset <= 800; offset++) {
    const date = new Date(startDay + offset * 86400000);
    const year = date.getUTCFullYear();
    const month = date.getUTCMonth() + 1;
    const day = date.getUTCDate();
    if (!spec.month.has(month) || !cronDayMatches(spec, year, month, day)) continue;
    for (const hour of hours) {
      for (const minute of minutes) {
        const ms = zonedToMs(tz, year, month, day, hour, minute, 0);
        if (ms !== null && ms > afterMs) return ms;
      }
    }
  }
  throw new AutomationError(`cron expression ${JSON.stringify(expr)} has no occurrence within two years`);
}

function computeNextDue(trigger, afterMs = nowMs()) {
  if (trigger.type === "at") return parseAtMs(trigger.at, trigger.tz);
  if (trigger.type === "every") return afterMs + Math.round(parseIntervalSeconds(trigger.every) * 1000);
  if (trigger.type === "cron") return nextCronMs(trigger.cron, trigger.tz, afterMs);
  throw new AutomationError(`unknown trigger type ${JSON.stringify(trigger.type)}`);
}

function normalizeConditions(when) {
  if (when === undefined || when === null) return [];
  const list = Array.isArray(when) ? when : [when];
  for (const condition of list) {
    if (!condition || typeof condition !== "object") throw new AutomationError("when entries must be objects");
    if (typeof condition.path !== "string" || !condition.path) throw new AutomationError("when entry needs a path");
    if (condition.op !== undefined && !CONDITION_OPS.has(condition.op)) throw new AutomationError(`unknown condition operator ${JSON.stringify(condition.op)}`);
  }
  return list;
}

function assertWorkflowId(id) {
  if (typeof id !== "string" || !/^[a-z0-9][a-z0-9_-]{0,63}$/.test(id)) throw new AutomationError("workflow id must match ^[a-z0-9][a-z0-9_-]{0,63}$");
  return id;
}

function normalizeInputs(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new AutomationError("workflow inputs must be an object");
  const inputs = {};
  for (const [name, spec] of Object.entries(raw)) {
    if (!/^[a-z][a-z0-9_]{0,63}$/.test(name)) throw new AutomationError(`input ${JSON.stringify(name)} must match ^[a-z][a-z0-9_]{0,63}$`);
    if (!spec || spec.type !== "number") throw new AutomationError(`input ${name} type must be "number"`);
    if (typeof spec.description !== "string" || !spec.description.trim()) throw new AutomationError(`input ${name} needs a description`);
    if (!Number.isFinite(spec.min) || !Number.isFinite(spec.max) || spec.min > spec.max) throw new AutomationError(`input ${name} needs min and max numbers`);
    inputs[name] = { type: "number", description: spec.description.trim(), min: spec.min, max: spec.max };
    if (spec.default !== undefined) inputs[name].default = checkInput(name, inputs[name], spec.default);
  }
  return inputs;
}

function checkInput(name, spec, value) {
  if (!Number.isFinite(value)) throw new AutomationError(`input ${name} must be a number; no run was started`);
  if (value < spec.min || value > spec.max) throw new AutomationError(`input ${name} must be from ${spec.min} to ${spec.max}; no run was started`);
  return value;
}

function resolveInputs(workflow, given = {}) {
  if (!given || typeof given !== "object" || Array.isArray(given)) throw new AutomationError("inputs must be an object; no run was started");
  const declared = workflow.inputs || {};
  for (const name of Object.keys(given)) {
    if (!Object.hasOwn(declared, name)) throw new AutomationError(`unknown input ${JSON.stringify(name)}; no run was started`);
  }
  const values = {};
  for (const [name, spec] of Object.entries(declared)) {
    if (Object.hasOwn(given, name)) values[name] = checkInput(name, spec, given[name]);
    else if (spec.default !== undefined) values[name] = spec.default;
  }
  return values;
}

function firstContext(workflow, given) {
  const context = { steps: {} };
  const inputs = resolveInputs(workflow, given);
  if (workflow.inputs) context.inputs = inputs;
  return JSON.stringify(context);
}

function validateWorkflow(input) {
  if (!input || typeof input !== "object" || Array.isArray(input)) throw new AutomationError("workflow must be a JSON object");
  if (input.schema !== undefined && input.schema !== SCHEMA) throw new AutomationError(`unsupported workflow schema ${JSON.stringify(input.schema)}`);
  const id = assertWorkflowId(input.id);
  const name = input.name;
  if (typeof name !== "string" || !name.trim()) throw new AutomationError("workflow name is required");
  const version = input.version === undefined ? 1 : input.version;
  if (!Number.isInteger(version) || version < 1) throw new AutomationError("workflow version must be a positive integer");
  const trigger = normalizeTrigger(input.trigger);
  if (!Array.isArray(input.steps) || !input.steps.length) throw new AutomationError("workflow needs a non-empty steps array");
  const seen = new Set();
  const steps = input.steps.map((raw, index) => {
    if (!raw || typeof raw !== "object" || Array.isArray(raw)) throw new AutomationError(`step ${index + 1} must be an object`);
    const stepId = raw.id;
    if (typeof stepId !== "string" || !/^[a-z0-9][a-z0-9_-]{0,63}$/.test(stepId)) throw new AutomationError(`step ${index + 1} id must match ^[a-z0-9][a-z0-9_-]{0,63}$`);
    if (seen.has(stepId)) throw new AutomationError(`duplicate step id ${JSON.stringify(stepId)}`);
    seen.add(stepId);
    if (!STEP_TYPES.has(raw.type)) throw new AutomationError(`step ${stepId} has unknown type ${JSON.stringify(raw.type)}`);
    const step = { ...raw, when: normalizeConditions(raw.when) };
    if (step.timeout_ms !== undefined && (!Number.isFinite(step.timeout_ms) || step.timeout_ms <= 0)) throw new AutomationError(`step ${stepId} timeout_ms must be positive`);
    if (step.type === "shell" && (typeof step.command !== "string" || !step.command.trim())) throw new AutomationError(`step ${stepId} shell needs command`);
    if (step.type === "shell" && /\{\{\s*inputs\b/.test(step.command)) throw new AutomationError(`step ${stepId} command cannot contain inputs; read them from AUTOMATION_INPUTS`);
    if (step.type === "mcp") {
      if (typeof step.server !== "string" || !step.server) throw new AutomationError(`step ${stepId} mcp needs server`);
      if (typeof step.tool !== "string" || !step.tool) throw new AutomationError(`step ${stepId} mcp needs tool`);
    }
    if (step.type === "template" && !Object.prototype.hasOwnProperty.call(step, "value")) throw new AutomationError(`step ${stepId} template needs value`);
    if (step.type === "digest") {
      if (typeof step.from !== "string" || !step.from) throw new AutomationError(`step ${stepId} digest needs from`);
      if (step.fields !== undefined && (!Array.isArray(step.fields) || step.fields.some((field) => typeof field !== "string"))) {
        throw new AutomationError(`step ${stepId} digest fields must be strings`);
      }
    }
    if (step.type === "extract") {
      if (typeof step.from !== "string" || !step.from) throw new AutomationError(`step ${stepId} extract needs from`);
      if (!step.path && !step.regex) throw new AutomationError(`step ${stepId} extract needs path or regex`);
      if (step.regex) {
        try {
          new RegExp(step.regex);
        } catch {
          throw new AutomationError(`step ${stepId} extract regex is invalid`);
        }
      }
    }
    if (step.type === "assert") {
      step.condition = normalizeConditions(step.condition);
      if (!step.condition.length) throw new AutomationError(`step ${stepId} assert needs condition`);
    }
    if (step.type === "approval") {
      if (step.request === undefined) throw new AutomationError(`step ${stepId} approval needs request`);
      if (typeof step.binding !== "string" || !step.binding.trim()) throw new AutomationError(`step ${stepId} approval needs binding`);
      for (const field of ["server", "create_tool", "get_tool"]) {
        if (typeof step[field] !== "string" || !step[field].trim()) throw new AutomationError(`step ${stepId} approval needs ${field}`);
      }
      if (step.expires_ms !== undefined && (!Number.isFinite(step.expires_ms) || step.expires_ms <= 0)) throw new AutomationError(`step ${stepId} expires_ms must be positive`);
      if (step.poll_ms !== undefined && (!Number.isFinite(step.poll_ms) || step.poll_ms < 1000)) throw new AutomationError(`step ${stepId} poll_ms must be at least 1000`);
    }
    if (step.type === "prompt") {
      if (typeof step.prompt !== "string" || !step.prompt.trim()) throw new AutomationError(`step ${stepId} prompt needs text`);
      if (step.mode !== undefined && !["fresh", "live"].includes(step.mode)) throw new AutomationError(`step ${stepId} prompt mode must be fresh or live`);
    }
    return step;
  });
  const workflow = {
    schema: SCHEMA,
    id,
    version,
    name: name.trim(),
    trigger,
    steps,
  };
  if (input.inputs !== undefined) workflow.inputs = normalizeInputs(input.inputs);
  if (input.description !== undefined) workflow.description = String(input.description);
  if (input.project !== undefined) {
    if (typeof input.project !== "string" || !input.project.trim()) throw new AutomationError("workflow project must be a non-empty string");
    workflow.project = input.project.trim();
  }
  if (input.cwd !== undefined) workflow.cwd = String(input.cwd);
  if (input.timeout_ms !== undefined) {
    if (!Number.isFinite(input.timeout_ms) || input.timeout_ms <= 0) throw new AutomationError("workflow timeout_ms must be positive");
    workflow.timeout_ms = input.timeout_ms;
  }
  if (input.paused !== undefined) workflow.paused = Boolean(input.paused);
  return workflow;
}

function openDb() {
  const p = paths();
  ensurePrivateDir(p.dataDir);
  ensurePrivateDir(p.workflowsDir);
  ensurePrivateDir(p.sessionsDir);
  for (const file of [p.dbPath, `${p.dbPath}-wal`, `${p.dbPath}-shm`]) {
    ensurePrivateFile(file);
  }
  const db = new DatabaseSync(p.dbPath);
  try {
    db.exec("PRAGMA busy_timeout=5000");
    try {
      db.exec("PRAGMA journal_mode=WAL");
    } catch {}
    db.exec("PRAGMA synchronous=NORMAL");
    db.exec("PRAGMA foreign_keys=ON");
    db.exec(`
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS workflow_versions (
        workflow_id TEXT NOT NULL,
        version INTEGER NOT NULL,
        digest TEXT NOT NULL,
        definition_json TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (workflow_id, version)
      );
      CREATE TABLE IF NOT EXISTS workflow_runtime (
        workflow_id TEXT PRIMARY KEY,
        trigger_json TEXT NOT NULL,
        paused INTEGER NOT NULL DEFAULT 0,
        next_due_at INTEGER,
        last_run_id INTEGER,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS runs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        workflow_id TEXT NOT NULL,
        workflow_version INTEGER NOT NULL,
        definition_digest TEXT NOT NULL,
        trigger_kind TEXT NOT NULL,
        status TEXT NOT NULL,
        current_step_index INTEGER NOT NULL DEFAULT 0,
        context_json TEXT NOT NULL DEFAULT '{}',
        output_json TEXT,
        error TEXT,
        started_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        finished_at INTEGER,
        host_epoch TEXT,
        lease_token TEXT,
        lease_until INTEGER
      );
      CREATE INDEX IF NOT EXISTS runs_workflow_idx ON runs(workflow_id, id DESC);
      CREATE INDEX IF NOT EXISTS runs_status_idx ON runs(status);
      CREATE TABLE IF NOT EXISTS run_steps (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        run_id INTEGER NOT NULL,
        step_id TEXT NOT NULL,
        step_index INTEGER NOT NULL,
        type TEXT NOT NULL,
        status TEXT NOT NULL,
        started_at INTEGER NOT NULL,
        finished_at INTEGER,
        output_json TEXT,
        error TEXT
      );
      CREATE INDEX IF NOT EXISTS run_steps_run_idx ON run_steps(run_id, id);
      CREATE TABLE IF NOT EXISTS run_alerts (
        run_id INTEGER PRIMARY KEY,
        attempts INTEGER NOT NULL,
        next_try_at INTEGER NOT NULL,
        sent_at INTEGER
      );
      CREATE TABLE IF NOT EXISTS approvals (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        run_id INTEGER NOT NULL,
        workflow_id TEXT NOT NULL,
        step_id TEXT NOT NULL,
        ask_id TEXT,
        digest TEXT NOT NULL,
        request_json TEXT NOT NULL,
        status TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        next_poll_at INTEGER,
        poll_interval_ms INTEGER NOT NULL,
        last_polled_at INTEGER,
        last_error TEXT,
        response_json TEXT,
        consumed_at INTEGER,
        completed_at INTEGER,
        UNIQUE(run_id, step_id)
      );
      CREATE INDEX IF NOT EXISTS approvals_status_idx ON approvals(status, next_poll_at);
      CREATE UNIQUE INDEX IF NOT EXISTS approvals_ask_id_idx ON approvals(ask_id) WHERE ask_id IS NOT NULL;
      CREATE TABLE IF NOT EXISTS live_sessions (
        session_id TEXT PRIMARY KEY,
        pid INTEGER,
        cwd TEXT,
        started_at INTEGER NOT NULL,
        heartbeat_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS live_messages (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        run_id INTEGER NOT NULL,
        step_id TEXT NOT NULL,
        session_id TEXT NOT NULL,
        text TEXT NOT NULL,
        status TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        claimed_at INTEGER,
        delivered_at INTEGER,
        error TEXT
      );
      CREATE INDEX IF NOT EXISTS live_messages_session_idx ON live_messages(session_id, status, id);
      CREATE INDEX IF NOT EXISTS live_messages_run_idx ON live_messages(run_id, step_id, id DESC);
      CREATE TABLE IF NOT EXISTS coordinator (
        id INTEGER PRIMARY KEY CHECK (id = 1),
        epoch TEXT NOT NULL,
        pid INTEGER NOT NULL,
        heartbeat_at INTEGER NOT NULL,
        started_at INTEGER NOT NULL
      );
    `);
    ensurePrivateFile(p.dbPath);
    for (const suffix of ["-wal", "-shm"]) {
      if (fileExists(p.dbPath + suffix)) ensurePrivateFile(p.dbPath + suffix);
    }
    return db;
  } catch (error) {
    try {
      db.close();
    } catch {}
    throw error;
  }
}

function withDb(fn) {
  const db = openDb();
  try {
    return fn(db);
  } finally {
    try {
      db.close();
    } catch {}
  }
}

function withTx(db, fn) {
  for (let attempt = 0; attempt < 4; attempt++) {
    try {
      db.exec("BEGIN IMMEDIATE");
      const result = fn();
      db.exec("COMMIT");
      return result;
    } catch (error) {
      try {
        db.exec("ROLLBACK");
      } catch {}
      const text = String(error?.message || error);
      if (/busy|locked/i.test(text) && attempt < 3) {
        Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 40 * (attempt + 1));
        continue;
      }
      throw error;
    }
  }
  throw new AutomationError("database stayed busy");
}

function writePrivateFile(file, content) {
  const dir = path.dirname(file);
  ensurePrivateDir(dir);
  const temp = path.join(dir, `.${path.basename(file)}.${process.pid}.${randomUUID()}.tmp`);
  const fd = fs.openSync(temp, "wx", 0o600);
  try {
    fs.writeSync(fd, content);
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  try {
    fs.renameSync(temp, file);
    ensurePrivateFile(file);
  } catch (error) {
    try {
      fs.unlinkSync(temp);
    } catch {}
    throw error;
  }
}

function latestVersion(db, workflowId) {
  return db.prepare("SELECT version, digest, definition_json, created_at FROM workflow_versions WHERE workflow_id=? ORDER BY version DESC LIMIT 1").get(workflowId);
}

function recordWorkflowVersion(db, workflow, digest) {
  const latest = latestVersion(db, workflow.id);
  let version;
  if (!latest) {
    version = workflow.version;
  } else if (latest.digest === digest) {
    return { version: latest.version, digest, changed: false };
  } else {
    version = Math.max(workflow.version, latest.version + 1);
  }
  const now = nowMs();
  db.prepare("INSERT INTO workflow_versions(workflow_id, version, digest, definition_json, created_at) VALUES (?,?,?,?,?)").run(
    workflow.id,
    version,
    digest,
    JSON.stringify(workflow),
    now,
  );
  return { version, digest, changed: true };
}

function syncWorkflows(db) {
  const p = paths();
  ensurePrivateDir(p.workflowsDir);
  let entries = [];
  try {
    entries = fs.readdirSync(p.workflowsDir).filter((name) => name.endsWith(".json") && !name.startsWith("."));
  } catch {
    return [];
  }
  entries.sort();
  const now = nowMs();
  const result = [];
  for (const fileName of entries) {
    const id = fileName.slice(0, -5);
    if (!/^[a-z0-9][a-z0-9_-]{0,63}$/.test(id)) continue;
    let workflow;
    try {
      const raw = fs.readFileSync(path.join(p.workflowsDir, fileName), "utf8");
      workflow = validateWorkflow(JSON.parse(raw));
      if (workflow.id !== id) throw new AutomationError(`workflow id ${workflow.id} does not match file name ${fileName}`);
    } catch (error) {
      result.push({ id, file: fileName, error: error instanceof Error ? error.message : String(error) });
      continue;
    }
    const digest = sha256(canonicalStringify(workflow));
    let versionInfo;
    let runtime;
    try {
      withTx(db, () => {
        versionInfo = recordWorkflowVersion(db, workflow, digest);
        const triggerJson = JSON.stringify(workflow.trigger);
        const existing = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(workflow.id);
        if (!existing) {
          const paused = workflow.paused ? 1 : 0;
          const nextDue = paused ? null : computeNextDue(workflow.trigger, now);
          db.prepare("INSERT INTO workflow_runtime(workflow_id, trigger_json, paused, next_due_at, updated_at) VALUES (?,?,?,?,?)").run(
            workflow.id,
            triggerJson,
            paused,
            nextDue,
            now,
          );
          runtime = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(workflow.id);
        } else if (existing.trigger_json !== triggerJson) {
          const nextDue = existing.paused ? null : computeNextDue(workflow.trigger, now);
          db.prepare("UPDATE workflow_runtime SET trigger_json=?, next_due_at=?, updated_at=? WHERE workflow_id=?").run(
            triggerJson,
            nextDue,
            now,
            workflow.id,
          );
          runtime = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(workflow.id);
        } else {
          if (!existing.paused && existing.next_due_at === null && workflow.trigger.type !== "at") {
            db.prepare("UPDATE workflow_runtime SET next_due_at=?, updated_at=? WHERE workflow_id=?").run(
              computeNextDue(workflow.trigger, now),
              now,
              workflow.id,
            );
          }
          runtime = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(workflow.id);
        }
      });
    } catch (error) {
      result.push({ id, file: fileName, error: error instanceof Error ? error.message : String(error) });
      continue;
    }
    result.push({ workflow, file: fileName, version: versionInfo.version, digest, runtime });
  }
  return result;
}

function loadWorkflowFile(id) {
  const workflowId = assertWorkflowId(id);
  const p = paths();
  const file = path.join(p.workflowsDir, `${workflowId}.json`);
  if (!fileExists(file)) throw new AutomationError(`no workflow with id ${JSON.stringify(workflowId)}`);
  let raw;
  try {
    raw = JSON.parse(fs.readFileSync(file, "utf8"));
  } catch (error) {
    throw new AutomationError(`workflow ${id} is not valid JSON: ${error instanceof Error ? error.message : String(error)}`);
  }
  const workflow = validateWorkflow(raw);
  if (workflow.id !== workflowId) throw new AutomationError(`workflow id ${workflow.id} does not match ${workflowId}`);
  return workflow;
}

function saveWorkflowFile(workflow) {
  const p = paths();
  const validated = validateWorkflow(workflow);
  writePrivateFile(path.join(p.workflowsDir, `${validated.id}.json`), `${JSON.stringify(validated, null, 2)}\n`);
  return validated;
}

function getPath(object, rawPath) {
  if (!rawPath) return undefined;
  const bits = String(rawPath)
    .replace(/\[(\d+)\]/g, ".$1")
    .split(".")
    .filter(Boolean);
  let value = object;
  for (const bit of bits) {
    if (value === null || value === undefined) return undefined;
    value = value[bit];
  }
  return value;
}

function resolveRef(ref, ctx, config) {
  const key = ref.trim();
  if (key === "config") return config;
  if (key.startsWith("config.")) {
    if (!config) throw new AutomationError(`config value ${key} is not available`);
    return getPath(config, key.slice(7));
  }
  return getPath(ctx, key);
}

function renderString(value, ctx, config) {
  const whole = value.match(/^\{\{\s*([^{}]+?)\s*\}\}$/);
  if (whole) return resolveRef(whole[1], ctx, config);
  return value.replace(/\{\{\s*([^{}]+?)\s*\}\}/g, (_match, ref) => {
    const resolved = resolveRef(ref, ctx, config);
    if (resolved === undefined || resolved === null) return "";
    if (typeof resolved === "object") return JSON.stringify(resolved);
    return String(resolved);
  });
}

function renderValue(value, ctx, config = null) {
  if (typeof value === "string") return renderString(value, ctx, config);
  if (Array.isArray(value)) return value.map((item) => renderValue(item, ctx, config));
  if (value && typeof value === "object") {
    const out = {};
    for (const [key, child] of Object.entries(value)) out[key] = renderValue(child, ctx, config);
    return out;
  }
  return value;
}

function evalCondition(condition, ctx) {
  const actual = getPath(ctx, condition.path);
  const expected = condition.value === undefined ? undefined : renderValue(condition.value, ctx);
  const op = condition.op || "truthy";
  if (op === "truthy") return Boolean(actual);
  if (op === "falsy") return !actual;
  if (op === "eq") return deepEqual(actual, expected);
  if (op === "ne") return !deepEqual(actual, expected);
  if (op === "contains") {
    if (typeof actual === "string") return actual.includes(String(expected ?? ""));
    if (Array.isArray(actual)) return actual.some((item) => deepEqual(item, expected));
    return false;
  }
  if (op === "startsWith") return typeof actual === "string" && actual.startsWith(String(expected ?? ""));
  if (op === "matches") {
    try {
      return new RegExp(String(expected ?? "")).test(String(actual ?? ""));
    } catch {
      return false;
    }
  }
  const length = actual !== null && actual !== undefined && typeof actual.length === "number" ? actual.length : undefined;
  if (op === "lengthEq") return length === Number(expected);
  if (op === "lengthLte") return length !== undefined && length <= Number(expected);
  if (op === "lengthGte") return length !== undefined && length >= Number(expected);
  if (op === "gt") return Number(actual) > Number(expected);
  if (op === "gte") return Number(actual) >= Number(expected);
  if (op === "lt") return Number(actual) < Number(expected);
  if (op === "lte") return Number(actual) <= Number(expected);
  return false;
}

function conditionsPass(conditions, ctx) {
  return (conditions || []).every((condition) => evalCondition(condition, ctx));
}

function expandUserPath(value, home) {
  const text = String(value);
  if (text === "~") return home;
  if (text.startsWith("~/")) return path.join(home, text.slice(2));
  return path.resolve(home, text);
}

function workerPath(codeDir) {
  const existing = process.env.PATH || "/usr/bin:/bin:/usr/sbin:/sbin";
  const extra = [path.join(codeDir, "bin"), path.join(codeDir, "session-bin"), path.join(os.homedir(), ".local", "bin"), "/opt/homebrew/bin", "/usr/local/bin"].filter(
    (dir) => fileExists(dir),
  );
  return [...extra, existing].join(":");
}

function workerEnv(codeDir, dataDir, role = null) {
  const env = { ...process.env };
  if (role === "worker") env.UG_AUTOMATION_ROLE = "worker";
  else delete env.UG_AUTOMATION_ROLE;
  env.UG_AUTOMATION_CODE_DIR = codeDir;
  env.UG_AUTOMATION_DIR = dataDir;
  env.PATH = workerPath(codeDir);
  if (!env.HOME) env.HOME = paths().home;
  return env;
}

function appendCapped(current, chunk, limit = 200000) {
  if (current.length >= limit) return current;
  const next = chunk.toString("utf8");
  return current + next.slice(0, Math.max(0, limit - current.length));
}

const activeChildren = new Set();

function killProcessTree(child, signal = "SIGTERM") {
  if (!child || !child.pid) return;
  try {
    if (process.platform !== "win32") process.kill(-child.pid, signal);
    else child.kill(signal);
  } catch {
    try {
      child.kill(signal);
    } catch {}
  }
}

function terminateActiveChildren() {
  for (const child of activeChildren) killProcessTree(child, "SIGTERM");
}

process.on("exit", () => terminateActiveChildren());

function runChild(command, args, options = {}) {
  const { promise, resolve } = Promise.withResolvers();
  const timeoutMs = Math.max(1000, Number(options.timeoutMs || 30000));
  let stdout = "";
  let stderr = "";
  let settled = false;
  let timedOut = false;
  let timer = null;
  let exitTimer = null;
  let child;
  const finish = (result) => {
    if (settled) return;
    settled = true;
    clearTimeout(timer);
    clearTimeout(exitTimer);
    if (child) activeChildren.delete(child);
    resolve(result);
  };
  try {
    child = spawn(command, args, {
      cwd: options.cwd,
      env: options.env,
      stdio: ["pipe", "pipe", "pipe"],
      detached: process.platform !== "win32",
    });
    activeChildren.add(child);
  } catch (error) {
    finish({ code: -1, stdout: "", stderr: String(error), timedOut: false, spawnError: true });
    return promise;
  }
  child.stdout.on("data", (chunk) => {
    stdout = appendCapped(stdout, chunk);
  });
  child.stderr.on("data", (chunk) => {
    stderr = appendCapped(stderr, chunk);
  });
  child.on("error", (error) => {
    stderr = appendCapped(stderr, Buffer.from(String(error)));
    finish({ code: -1, stdout, stderr, timedOut, spawnError: true });
  });
  child.on("exit", (code, signal) => {
    if (settled) return;
    exitTimer = setTimeout(() => {
      try {
        child.stdout.destroy();
        child.stderr.destroy();
        child.stdin.destroy();
      } catch {}
      finish({ code: code === null ? -1 : code, stdout, stderr, timedOut, signal });
    }, 250);
  });
  child.on("close", (code, signal) => {
    finish({ code: code === null ? -1 : code, stdout, stderr, timedOut, signal });
  });
  timer = setTimeout(() => {
    timedOut = true;
    killProcessTree(child, "SIGTERM");
    setTimeout(() => {
      killProcessTree(child, "SIGKILL");
      setTimeout(() => {
        if (!settled) finish({ code: -1, stdout, stderr, timedOut: true, signal: "SIGKILL" });
      }, 500).unref?.();
    }, 2000).unref?.();
  }, timeoutMs);
  try {
    child.stdin.on("error", () => {});
    if (options.input !== undefined && options.input !== null) child.stdin.end(options.input);
    else child.stdin.end();
  } catch {}
  return promise;
}

function parseShellOutput(stdout) {
  const trimmed = String(stdout || "").trim();
  if (!trimmed) return "";
  try {
    return JSON.parse(trimmed);
  } catch {
    return trimmed;
  }
}

function parseMcpValue(value) {
  if (typeof value !== "string") return value;
  const trimmed = value.trim();
  if (!trimmed) return "";
  try {
    return JSON.parse(trimmed);
  } catch {}
  const firstCurly = trimmed.indexOf("{");
  const firstSquare = trimmed.indexOf("[");
  const candidates = [firstCurly, firstSquare].filter((idx) => idx >= 0);
  if (!candidates.length) return trimmed;
  const first = Math.min(...candidates);
  try {
    return JSON.parse(trimmed.slice(first));
  } catch {}
  const lastCurly = trimmed.lastIndexOf("}");
  const lastSquare = trimmed.lastIndexOf("]");
  const last = Math.max(lastCurly, lastSquare);
  if (last > first) {
    try {
      return JSON.parse(trimmed.slice(first, last + 1));
    } catch {}
  }
  return trimmed;
}

function mcpBin(codeDir) {
  return process.env.UG_AUTOMATION_MCP_BIN || path.join(codeDir, "agent-automation-mcp");
}

async function callMcpTool(server, tool, args, timeoutMs = 60000) {
  const p = paths();
  const bin = mcpBin(p.codeDir);
  const result = await runChild(bin, ["call", server, tool], {
    cwd: p.dataDir,
    env: workerEnv(p.codeDir, p.dataDir),
    input: JSON.stringify(args ?? {}),
    timeoutMs: timeoutMs + 30000,
  });
  if (result.timedOut) throw new AutomationError(`MCP ${server}.${tool} timed out`);
  if (result.code !== 0) {
    const detail = (result.stderr || result.stdout || `exit ${result.code}`).trim();
    throw new AutomationError(`MCP ${server}.${tool} failed: ${truncate(detail, 2000)}`);
  }
  let envelope;
  try {
    envelope = JSON.parse(result.stdout.trim());
  } catch {
    throw new AutomationError(`MCP helper returned invalid JSON: ${truncate(result.stdout, 1000)}`);
  }
  if (!envelope || envelope.ok !== true) throw new AutomationError(`MCP ${server}.${tool} failed: ${truncate(envelope?.error || "unknown error", 2000)}`);
  return parseMcpValue(envelope.value);
}

function extractAskId(value) {
  const seen = new Set();
  const walk = (node, depth) => {
    if (node === null || node === undefined || depth > 8) return null;
    if (typeof node === "string") {
      const match = node.match(/(?:^|[^A-Za-z0-9])((?:ask|int)_[A-Za-z0-9_-]+)/);
      return match ? match[1] : null;
    }
    if (typeof node !== "object" || seen.has(node)) return null;
    seen.add(node);
    if (!Array.isArray(node)) {
      if (typeof node.id === "string" && /^(ask|int)_/.test(node.id)) return node.id;
      if (typeof node.askId === "string" && /^(ask|int)_/.test(node.askId)) return node.askId;
      if (node.ask && typeof node.ask === "object") {
        const found = walk(node.ask, depth + 1);
        if (found) return found;
      }
    }
    for (const item of Array.isArray(node) ? node : Object.values(node)) {
      const found = walk(item, depth + 1);
      if (found) return found;
    }
    return null;
  };
  return walk(value, 0);
}

function extractAskObject(value) {
  if (!value || typeof value !== "object") return null;
  if (value.ask && typeof value.ask === "object" && !Array.isArray(value.ask)) return value.ask;
  if (typeof value.status === "string") return value;
  if (Array.isArray(value.asks)) return value.asks[0] || null;
  return null;
}

function insertStep(db, runId, step, index, status, startedAt, finishedAt, output, error) {
  db.prepare(
    "INSERT INTO run_steps(run_id, step_id, step_index, type, status, started_at, finished_at, output_json, error) VALUES (?,?,?,?,?,?,?,?,?)",
  ).run(runId, step.id, index, step.type, status, startedAt, finishedAt, output === undefined ? null : JSON.stringify(output), error || null);
}

function finishRun(db, runId, epoch, status, output, error) {
  const now = nowMs();
  db.prepare(
    "UPDATE runs SET status=?, output_json=?, error=?, updated_at=?, finished_at=? WHERE id=? AND host_epoch=? AND status IN ('running','waiting')",
  ).run(status, output === undefined ? null : JSON.stringify(output), error || null, now, now, runId, epoch);
}

function stepTimeoutMs(workflow, step, fallback = 300000) {
  const value = step.timeout_ms ?? workflow.timeout_ms ?? fallback;
  return Math.max(1000, Number(value));
}

function workflowForRun(db, run) {
  const row = db.prepare("SELECT definition_json FROM workflow_versions WHERE workflow_id=? AND version=?").get(run.workflow_id, run.workflow_version);
  if (!row) throw new AutomationError(`workflow version ${run.workflow_id}@${run.workflow_version} is missing`);
  return JSON.parse(row.definition_json);
}

function ompBin(codeDir) {
  const explicit = process.env.UG_OMP_BIN;
  if (explicit) return explicit;
  const wrapped = path.join(codeDir, "session-bin", "omp");
  if (fileExists(wrapped)) return wrapped;
  const direct = path.join(codeDir, "bin", "omp");
  if (fileExists(direct)) return direct;
  return "omp";
}

async function runPromptStep(workflow, step, ctx, timeoutMs) {
  const p = paths();
  const prompt = renderValue(step.prompt, ctx);
  if (typeof prompt !== "string" || !prompt.trim()) throw new AutomationError(`prompt step ${step.id} rendered empty`);
  const cwd = expandUserPath(renderValue(step.cwd || workflow.cwd || p.home, ctx), p.home);
  const sessionId = randomUUID();
  const maxTimeSec = Math.max(1, Math.ceil(timeoutMs / 1000));
  const args = ["-p", "--no-title", "--session-dir", p.sessionsDir, "--session-id", sessionId, "--max-time", String(maxTimeSec)];
  if (step.model) args.push("--model", String(renderValue(step.model, ctx)));
  if (step.tools) args.push("--tools", String(renderValue(step.tools, ctx)));
  if (step.approval_mode) args.push("--approval-mode", String(renderValue(step.approval_mode, ctx)));
  args.push(prompt);
  const result = await runChild(ompBin(p.codeDir), args, {
    cwd,
    env: workerEnv(p.codeDir, p.dataDir, "worker"),
    timeoutMs: timeoutMs + 30000,
  });
  if (result.timedOut) throw new AutomationError(`omp prompt timed out after ${maxTimeSec}s`);
  if (result.code !== 0) throw new AutomationError(`omp prompt failed (exit ${result.code}): ${truncate(result.stderr || result.stdout, 4000)}`);
  return { status: "ok", code: result.code, session_id: sessionId, output: truncate(result.stdout.trim(), 16000) };
}

async function runShellStep(workflow, step, ctx, timeoutMs) {
  const p = paths();
  const command = renderValue(step.command, ctx);
  if (typeof command !== "string" || !command.trim()) throw new AutomationError(`shell step ${step.id} rendered empty command`);
  const cwd = expandUserPath(renderValue(step.cwd || workflow.cwd || p.home, ctx), p.home);
  let input;
  if (step.stdin !== undefined) {
    const rendered = renderValue(step.stdin, ctx);
    input = typeof rendered === "string" ? rendered : JSON.stringify(rendered);
  }
  const env = workerEnv(p.codeDir, p.dataDir);
  if (step.env && typeof step.env === "object") {
    for (const [key, value] of Object.entries(step.env)) {
      if (!/^[A-Za-z_][A-Za-z0-9_]*$/.test(key)) throw new AutomationError(`shell step ${step.id} env key ${JSON.stringify(key)} is invalid`);
      if (["PATH", "BASH_ENV", "ENV", "BASHOPTS", "SHELLOPTS", "NODE_OPTIONS", "NODE_PATH", "DYLD_INSERT_LIBRARIES", "LD_PRELOAD", "PYTHONPATH", "PYTHONHOME", "PERL5OPT", "RUBYOPT", "IFS", "CDPATH", "GLOBIGNORE", "PROMPT_COMMAND"].includes(key.toUpperCase())) {
        throw new AutomationError(`shell step ${step.id} env key ${key} is not allowed`);
      }
      const resolved = renderValue(value, ctx);
      if (resolved !== undefined && resolved !== null) env[key] = String(resolved);
    }
  }
  if (workflow.inputs) env.AUTOMATION_INPUTS = JSON.stringify(ctx.inputs);
  const result = await runChild("/bin/bash", ["-c", command], {
    cwd,
    env,
    input,
    timeoutMs,
  });
  const parsed = parseShellOutput(result.stdout);
  if (result.timedOut) throw new AutomationError(`shell step ${step.id} timed out after ${Math.round(timeoutMs / 1000)}s`);
  if (result.code !== 0) {
    const detail = (result.stderr || result.stdout || "").trim();
    throw new AutomationError(`shell step ${step.id} exited ${result.code}: ${truncate(detail, 4000)}`);
  }
  return parsed;
}

function canonicalDigest(value) {
  return sha256(canonicalStringify(value));
}

async function executeRun(runId, epoch) {
  const db = openDb();
  try {
    let run = db.prepare("SELECT * FROM runs WHERE id=?").get(runId);
    if (!run) return;
    if (run.status !== "running" || run.host_epoch !== epoch) return;
    const workflow = workflowForRun(db, run);
    let ctx = {};
    try {
      ctx = run.context_json ? JSON.parse(run.context_json) : {};
    } catch {
      ctx = {};
    }
    if (!ctx.steps || typeof ctx.steps !== "object") ctx.steps = {};
    ctx.run = { id: run.id, workflow_id: run.workflow_id, workflow_version: run.workflow_version, trigger: run.trigger_kind };
    const steps = workflow.steps;
    while (run.current_step_index < steps.length) {
      const current = db.prepare("SELECT status, host_epoch FROM runs WHERE id=?").get(runId);
      if (!current || current.status !== "running" || current.host_epoch !== epoch) return;
      const index = run.current_step_index;
      const step = steps[index];
      if (!conditionsPass(step.when, ctx)) {
        const now = nowMs();
        insertStep(db, runId, step, index, "skipped", now, now, null, null);
        run.current_step_index = index + 1;
        db.prepare("UPDATE runs SET current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=?").run(
          run.current_step_index,
          JSON.stringify(ctx),
          now,
          runId,
          epoch,
        );
        continue;
      }

      if (step.type === "approval") {
        const existing = db.prepare("SELECT * FROM approvals WHERE run_id=? AND step_id=?").get(runId, step.id);
        if (!existing) {
          const request = renderValue(step.request, ctx);
          if (!request || typeof request !== "object" || Array.isArray(request)) throw new AutomationError(`approval step ${step.id} rendered a non-object request`);
          const binding = renderValue(step.binding, ctx);
          if (typeof binding !== "string" || !/^[a-f0-9]{64}$/.test(binding)) throw new AutomationError(`approval step ${step.id} binding must resolve to a sha256 digest`);
          const pollMs = Math.max(1000, Number(step.poll_ms || 120000));
          const expiresIn = Math.max(pollMs, Number(step.expires_ms || 86400000));
          const now = nowMs();
          db.prepare(
            "INSERT INTO approvals(run_id, workflow_id, step_id, digest, request_json, status, created_at, expires_at, poll_interval_ms) VALUES (?,?,?,?,?,?,?,?,?)",
          ).run(runId, run.workflow_id, step.id, binding, JSON.stringify(request), "creating", now, now + expiresIn, pollMs);
          db.prepare("UPDATE runs SET updated_at=? WHERE id=? AND host_epoch=?").run(now, runId, epoch);
          let created;
          try {
            created = await callMcpTool(step.server, step.create_tool, request, stepTimeoutMs(workflow, step, 60000));
          } catch (error) {
            const message = error instanceof Error ? error.message : String(error);
            db.prepare("UPDATE approvals SET status='failed', last_error=?, completed_at=? WHERE run_id=? AND step_id=?").run(message, nowMs(), runId, step.id);
            throw error;
          }
          const askId = extractAskId(created);
          if (!askId) {
            const message = `${step.server} ${step.create_tool} did not return an ask id`;
            db.prepare("UPDATE approvals SET status='failed', last_error=?, completed_at=? WHERE run_id=? AND step_id=?").run(message, nowMs(), runId, step.id);
            throw new AutomationError(message);
          }
          const waitNow = nowMs();
          try {
            const duplicate = db.prepare("SELECT 1 AS n FROM approvals WHERE ask_id=? AND NOT (run_id=? AND step_id=?) LIMIT 1").get(
              askId,
              runId,
              step.id,
            );
            if (duplicate) throw new AutomationError(`ask id ${askId} is already attached to another approval`);
            const claimed = db
              .prepare("UPDATE approvals SET status='waiting', ask_id=?, next_poll_at=? WHERE run_id=? AND step_id=? AND status='creating' AND ask_id IS NULL")
              .run(askId, waitNow + pollMs, runId, step.id);
            if (Number(claimed.changes) !== 1) throw new AutomationError(`approval ${step.id} could not claim ask ${askId}`);
          } catch (error) {
            const message = error instanceof Error ? error.message : String(error);
            db.prepare("UPDATE approvals SET status='failed', last_error=?, completed_at=? WHERE run_id=? AND step_id=?").run(message, nowMs(), runId, step.id);
            throw new AutomationError(`approval ${step.id} cannot use ask ${askId}: ${message}`);
          }
          db.prepare("UPDATE runs SET status='waiting', current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=? AND status='running'").run(
            index,
            JSON.stringify(ctx),
            waitNow,
            runId,
            epoch,
          );
          return;
        }
        if (existing.status === "waiting" || existing.status === "creating") {
          db.prepare("UPDATE runs SET status='waiting', current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=? AND status='running'").run(
            index,
            JSON.stringify(ctx),
            nowMs(),
            runId,
            epoch,
          );
          return;
        }
        if (existing.status === "approved") {
          const started = nowMs();
          const output = {
            status: "approved",
            ask_id: existing.ask_id,
            digest: existing.digest,
            ask: existing.response_json ? JSON.parse(existing.response_json) : null,
          };
          const consumed = db
            .prepare("UPDATE approvals SET consumed_at=? WHERE id=? AND status='approved' AND consumed_at IS NULL AND expires_at > ?")
            .run(started, existing.id, started);
          if (Number(consumed.changes) !== 1) {
            throw new AutomationError(`approval step ${step.id} was already consumed or expired before use`);
          }
          insertStep(db, runId, step, index, "ok", started, nowMs(), output, null);
          ctx.steps[step.id] = output;
          ctx.last_output = output;
          run.current_step_index = index + 1;
          db.prepare("UPDATE runs SET current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=?").run(
            run.current_step_index,
            JSON.stringify(ctx),
            nowMs(),
            runId,
            epoch,
          );
          continue;
        }
        throw new AutomationError(`approval step ${step.id} ended ${existing.status}${existing.last_error ? `: ${existing.last_error}` : ""}`);
      }

      if (step.type === "prompt" && step.mode === "live") {
        const existingMessage = db.prepare("SELECT * FROM live_messages WHERE run_id=? AND step_id=? ORDER BY id DESC LIMIT 1").get(runId, step.id);
        if (existingMessage) {
          if (existingMessage.status === "delivered") {
            const now = nowMs();
            const output = { status: "delivered", message_id: existingMessage.id, session_id: existingMessage.session_id };
            insertStep(db, runId, step, index, "ok", existingMessage.created_at, now, output, null);
            ctx.steps[step.id] = output;
            ctx.last_output = output;
            run.current_step_index = index + 1;
            db.prepare("UPDATE runs SET status='running', current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=?").run(
              run.current_step_index,
              JSON.stringify(ctx),
              now,
              runId,
              epoch,
            );
            continue;
          }
          if (existingMessage.status === "pending" || existingMessage.status === "claimed") {
            db.prepare("UPDATE runs SET status='waiting', current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=? AND status='running'").run(
              index,
              JSON.stringify(ctx),
              nowMs(),
              runId,
              epoch,
            );
            return;
          }
          throw new AutomationError(`live prompt ${step.id} ended ${existingMessage.status}${existingMessage.error ? `: ${existingMessage.error}` : ""}`);
        }
        const now = nowMs();
        let sessionId;
        if (step.session_id) {
          sessionId = String(renderValue(step.session_id, ctx) || "");
          const live = db.prepare("SELECT * FROM live_sessions WHERE session_id=?").get(sessionId);
          if (!live || live.heartbeat_at < now - 15000) throw new AutomationError(`live session ${JSON.stringify(sessionId)} is not open`);
        } else {
          const live = db.prepare("SELECT * FROM live_sessions WHERE heartbeat_at > ? ORDER BY heartbeat_at DESC LIMIT 1").get(now - 15000);
          if (!live) throw new AutomationError("no open interactive omp chat is registered; live prompt not queued");
          sessionId = live.session_id;
        }
        const text = renderValue(step.prompt, ctx);
        if (typeof text !== "string" || !text.trim()) throw new AutomationError(`prompt step ${step.id} rendered empty`);
        const expiresMs = Math.max(1000, Number(step.expires_ms || 300000));
        db.prepare("INSERT INTO live_messages(run_id, step_id, session_id, text, status, created_at, expires_at) VALUES (?,?,?,?,?,?,?)").run(
          runId,
          step.id,
          sessionId,
          text,
          "pending",
          now,
          now + expiresMs,
        );
        db.prepare("UPDATE runs SET status='waiting', current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=? AND status='running'").run(
          index,
          JSON.stringify(ctx),
          now,
          runId,
          epoch,
        );
        return;
      }

      const started = nowMs();
      let output;
      const timeout = stepTimeoutMs(workflow, step, step.type === "shell" ? 300000 : step.type === "prompt" ? 900000 : 60000);
      try {
        if (step.type === "shell") {
          output = await runShellStep(workflow, step, ctx, timeout);
        } else if (step.type === "mcp") {
          const args = step.args === undefined ? {} : renderValue(step.args, ctx);
          output = await callMcpTool(step.server, step.tool, args, timeout);
        } else if (step.type === "template") {
          output = renderValue(step.value, ctx);
        } else if (step.type === "digest") {
          const source = getPath(ctx, step.from.startsWith("steps.") ? step.from : `steps.${step.from}`);
          if (source === undefined) throw new AutomationError(`digest step ${step.id} source ${step.from} is missing`);
          let selected;
          if (step.fields) {
            if (!source || typeof source !== "object" || Array.isArray(source)) throw new AutomationError(`digest step ${step.id} source must be an object for fields`);
            selected = {};
            for (const field of step.fields) {
              if (!Object.prototype.hasOwnProperty.call(source, field)) throw new AutomationError(`digest step ${step.id} missing field ${field}`);
              selected[field] = source[field];
            }
          } else {
            selected = source;
          }
          output = { digest: canonicalDigest(selected), fields: step.fields || null, value: selected };
        } else if (step.type === "extract") {
          const source = getPath(ctx, step.from.startsWith("steps.") ? step.from : `steps.${step.from}`);
          if (source === undefined) throw new AutomationError(`extract step ${step.id} source ${step.from} is missing`);
          if (step.path) {
            output = getPath(source, step.path);
            if (output === undefined) throw new AutomationError(`extract step ${step.id} path ${step.path} is missing`);
          } else {
            const pattern = new RegExp(step.regex);
            let found = null;
            const seen = new Set();
            const visit = (node, depth) => {
              if (found !== null || depth > 8 || node === null || node === undefined) return;
              if (typeof node === "string") {
                const match = node.match(pattern);
                if (match) found = match[0];
                return;
              }
              if (typeof node !== "object" || seen.has(node)) return;
              seen.add(node);
              for (const item of Array.isArray(node) ? node : Object.values(node)) visit(item, depth + 1);
            };
            visit(source, 0);
            if (found === null) throw new AutomationError(`extract step ${step.id} did not find a match for ${step.regex}`);
            output = found;
          }
        } else if (step.type === "assert") {
          if (!conditionsPass(step.condition, ctx)) throw new AutomationError(step.message || `assertion failed in step ${step.id}`);
          output = { ok: true };
        } else if (step.type === "prompt") {
          output = await runPromptStep(workflow, step, ctx, timeout);
        } else {
          throw new AutomationError(`unsupported step type ${step.type}`);
        }
      } catch (error) {
        const message = error instanceof Error ? error.message : String(error);
        const now = nowMs();
        insertStep(db, runId, step, index, "failed", started, now, null, message);
        finishRun(db, runId, epoch, "failed", null, message);
        return;
      }
      const finished = nowMs();
      insertStep(db, runId, step, index, "ok", started, finished, output, null);
      ctx.steps[step.id] = output;
      ctx.last_output = output;
      run.current_step_index = index + 1;
      db.prepare("UPDATE runs SET current_step_index=?, context_json=?, updated_at=? WHERE id=? AND host_epoch=?").run(
        run.current_step_index,
        JSON.stringify(ctx),
        finished,
        runId,
        epoch,
      );
    }
    finishRun(db, runId, epoch, "succeeded", ctx.last_output === undefined ? null : ctx.last_output, null);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    try {
      finishRun(db, runId, epoch, "failed", null, message);
    } catch {}
  } finally {
    try {
      db.close();
    } catch {}
  }
}

const activeRuns = new Map();
let coordTimer = null;
let coordActive = false;
let hostEpoch = null;
let tickBusy = false;
let chatTimer = null;
let chatSessionId = null;
let chatPollBusy = false;
const approvalPolling = new Set();

function isPidAlive(pid) {
  if (!pid || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (error) {
    return error?.code === "EPERM";
  }
}

function recoverAfterStartup(db, now) {
  db.prepare("UPDATE runs SET status='unknown', error=?, updated_at=?, finished_at=? WHERE status='running'").run(
    "automation service restarted during this run; outcome unknown, check manually",
    now,
    now,
  );
  db.prepare("UPDATE runs SET status='failed', error=?, updated_at=?, finished_at=? WHERE status='waiting' AND id IN (SELECT run_id FROM approvals WHERE status='creating')").run(
    "automation service restarted before the ask id was recorded",
    now,
    now,
  );
  db.prepare("UPDATE approvals SET status='failed', last_error=?, completed_at=? WHERE status='creating'").run(
    "automation service restarted before the ask id was recorded",
    now,
  );
  db.prepare("UPDATE approvals SET status='failed', last_error=?, completed_at=? WHERE status='waiting' AND run_id IN (SELECT id FROM runs WHERE status NOT IN ('waiting'))").run(
    "approval run is no longer waiting",
    now,
  );
  const liveRows = db.prepare("SELECT DISTINCT run_id FROM live_messages WHERE status IN ('pending','claimed')").all();
  db.prepare("UPDATE live_messages SET status='expired', error=? WHERE status IN ('pending','claimed')").run(
    "automation service restarted during live delivery",
  );
  for (const row of liveRows) {
    db.prepare("UPDATE runs SET status='failed', error=?, updated_at=?, finished_at=? WHERE id=? AND status='waiting'").run(
      "automation service restarted during live delivery; no blind retry",
      now,
      now,
      row.run_id,
    );
  }
}

function expireDueApprovals(db) {
  const now = nowMs();
  const rows = db.prepare(
    "SELECT a.* FROM approvals a JOIN runs r ON r.id=a.run_id WHERE a.status='waiting' AND a.expires_at <= ? AND r.status='waiting'",
  ).all(now);
  for (const row of rows) {
    db.prepare("UPDATE approvals SET status='expired', completed_at=?, last_error=? WHERE id=? AND status='waiting'").run(
      now,
      "approval expired before a yes was received",
      row.id,
    );
    db.prepare("UPDATE runs SET status='expired', error=?, updated_at=?, finished_at=? WHERE id=? AND status='waiting'").run(
      "approval expired before a yes was received",
      now,
      now,
      row.run_id,
    );
  }
}

function expireLiveMessages(db) {
  const now = nowMs();
  const messages = db.prepare(
    "SELECT m.*, s.heartbeat_at AS session_heartbeat FROM live_messages m LEFT JOIN live_sessions s ON s.session_id=m.session_id WHERE m.status IN ('pending','claimed') AND (m.expires_at <= ? OR (m.claimed_at IS NOT NULL AND m.claimed_at <= ?) OR s.heartbeat_at IS NULL OR s.heartbeat_at < ?)",
  ).all(now, now - 120000, now - 30000);
  for (const message of messages) {
    const reason = "live chat delivery did not complete before expiry or session close";
    db.prepare("UPDATE live_messages SET status='expired', error=? WHERE id=? AND status IN ('pending','claimed')").run(reason, message.id);
    db.prepare("UPDATE runs SET status='failed', error=?, updated_at=?, finished_at=? WHERE id=? AND status='waiting'").run(
      reason,
      now,
      now,
      message.run_id,
    );
  }
}

function launchRun(runId, epoch) {
  if (activeRuns.has(runId) || activeRuns.size >= MAX_ACTIVE_RUNS) return false;
  const promise = executeRun(runId, epoch)
    .catch((error) => {
      logError(`run ${runId} failed: ${error instanceof Error ? error.message : String(error)}`);
    })
    .finally(() => {
      activeRuns.delete(runId);
    });
  activeRuns.set(runId, promise);
  return true;
}

function claimDueRuns(db, epoch, now) {
  const workflows = syncWorkflows(db);
  const toStart = [];
  for (const entry of workflows) {
    if (!entry.workflow || entry.runtime.paused) continue;
    if (entry.runtime.next_due_at === null || entry.runtime.next_due_at > now) continue;
    if (activeRuns.size + toStart.length >= MAX_ACTIVE_RUNS) break;
    try {
      const runId = withTx(db, () => {
        const runtime = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(entry.workflow.id);
        if (!runtime || runtime.paused || runtime.next_due_at === null || runtime.next_due_at > now) return null;
        const active = db.prepare("SELECT 1 AS n FROM runs WHERE workflow_id=? AND status IN ('queued','running','waiting') LIMIT 1").get(entry.workflow.id);
        if (active) return null;
        const workflow = loadWorkflowFile(entry.workflow.id);
        const versionRow = latestVersion(db, workflow.id);
        if (!versionRow) return null;
        const nextDue = workflow.trigger.type === "at" ? null : computeNextDue(workflow.trigger, now);
        const result = db
          .prepare(
            "INSERT INTO runs(workflow_id, workflow_version, definition_digest, trigger_kind, status, current_step_index, context_json, started_at, updated_at, host_epoch, lease_token, lease_until) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
          )
          .run(
            workflow.id,
            versionRow.version,
            versionRow.digest,
            workflow.trigger.type,
            "running",
            0,
            firstContext(workflow),
            now,
            now,
            epoch,
            randomUUID(),
            now + 3600000,
          );
        const id = Number(result.lastInsertRowid);
        db.prepare("UPDATE workflow_runtime SET next_due_at=?, last_run_id=?, updated_at=? WHERE workflow_id=?").run(nextDue, id, now, workflow.id);
        return id;
      });
      if (runId) toStart.push(runId);
    } catch (error) {
      logError(`scheduled claim for ${entry.workflow.id} failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
  const queued = db
    .prepare(
      "SELECT r.id FROM runs r JOIN workflow_runtime w ON w.workflow_id=r.workflow_id WHERE r.status='queued' AND (w.paused=0 OR r.trigger_kind='manual') ORDER BY r.id LIMIT ?",
    )
    .all(MAX_ACTIVE_RUNS);
  for (const row of queued) {
    if (activeRuns.size + toStart.length >= MAX_ACTIVE_RUNS) break;
    try {
      const claimed = withTx(db, () => {
        const run = db.prepare("SELECT id, status FROM runs WHERE id=?").get(row.id);
        if (!run || run.status !== "queued") return false;
        const res = db
          .prepare("UPDATE runs SET status='running', host_epoch=?, lease_token=?, lease_until=?, updated_at=? WHERE id=? AND status='queued'")
          .run(epoch, randomUUID(), now + 3600000, now, row.id);
        return Number(res.changes) === 1;
      });
      if (claimed) toStart.push(row.id);
    } catch (error) {
      logError(`queued claim for run ${row.id} failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  }
  return toStart;
}

function resumeLiveWaits(db, now) {
  const waiting = db.prepare("SELECT * FROM runs WHERE status='waiting'").all();
  for (const run of waiting) {
    let workflow;
    try {
      workflow = workflowForRun(db, run);
    } catch {
      continue;
    }
    const step = workflow.steps[run.current_step_index];
    if (!step || step.type !== "prompt" || step.mode !== "live") continue;
    const message = db.prepare("SELECT * FROM live_messages WHERE run_id=? AND step_id=? ORDER BY id DESC LIMIT 1").get(run.id, step.id);
    if (!message) continue;
    if (message.status === "delivered") {
      db.prepare("UPDATE runs SET status='queued', updated_at=? WHERE id=? AND status='waiting'").run(now, run.id);
    } else if (["failed", "expired"].includes(message.status)) {
      db.prepare("UPDATE runs SET status='failed', error=?, updated_at=?, finished_at=? WHERE id=? AND status='waiting'").run(
        message.error || "live delivery failed",
        now,
        now,
        run.id,
      );
    }
  }
}

function approvalCheckCandidates(db, now) {
  expireDueApprovals(db);
  const rows = db.prepare(
    "SELECT a.* FROM approvals a JOIN runs r ON r.id=a.run_id JOIN workflow_runtime w ON w.workflow_id=a.workflow_id WHERE a.status='waiting' AND r.status='waiting' AND w.paused=0 AND a.next_poll_at IS NOT NULL AND a.next_poll_at <= ? AND a.expires_at > ?",
  ).all(now, now);
  const list = [];
  for (const row of rows) {
    if (approvalPolling.has(row.id) || approvalPolling.size >= MAX_ACTIVE_RUNS) continue;
    const res = db.prepare("UPDATE approvals SET last_polled_at=?, next_poll_at=? WHERE id=? AND status='waiting'").run(
      now,
      now + row.poll_interval_ms,
      row.id,
    );
    if (Number(res.changes) === 1) list.push({ ...row, last_polled_at: now, next_poll_at: now + row.poll_interval_ms });
  }
  return list;
}

function queueRun(id, given) {
  return withDb((db) => {
    syncWorkflows(db);
    const context = firstContext(loadWorkflowFile(id), given);
    return withTx(db, () => {
      const latest = latestVersion(db, id);
      if (!latest) throw new AutomationError(`workflow ${id} has not been synced; call automation_list first`);
      const active = db.prepare("SELECT id, status FROM runs WHERE workflow_id=? AND status IN ('queued','running','waiting') ORDER BY id DESC LIMIT 1").get(id);
      if (active) return { workflow_id: id, status: "already_active", run_id: active.id, run_status: active.status };
      const now = nowMs();
      const result = db
        .prepare(
          "INSERT INTO runs(workflow_id, workflow_version, definition_digest, trigger_kind, status, current_step_index, context_json, started_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?)",
        )
        .run(id, latest.version, latest.digest, "manual", "queued", 0, context, now, now);
      return { workflow_id: id, status: "queued", run_id: Number(result.lastInsertRowid) };
    });
  });
}

async function runWithInputs(id, given) {
  let run = queueRun(id, given);
  if (run.run_status === "waiting") {
    const approval = withDb((db) => {
      expireDueApprovals(db);
      return db.prepare("SELECT * FROM approvals WHERE run_id=? AND status='waiting'").get(run.run_id);
    });
    if (approval) await pollApproval(approval);
    const old = withDb((db) => db.prepare("SELECT status FROM runs WHERE id=?").get(run.run_id));
    if (["denied", "expired"].includes(old.status)) run = queueRun(id, given);
  }
  if (run.status === "queued") return run;
  const approval = withDb((db) => db.prepare("SELECT status, last_error FROM approvals WHERE run_id=? ORDER BY id DESC LIMIT 1").get(run.run_id));
  let why = "is still active";
  if (approval?.status === "waiting") {
    why = approval.last_error?.startsWith("approval status ") ? "still waits for your answer" : `waits for an answer that could not be read (${approval.last_error})`;
  } else if (approval?.status === "approved") why = "was approved and goes on";
  throw new AutomationError(`no new run: run ${run.run_id} of ${id} ${why}. The values were NOT used.`);
}

async function pollApproval(approval) {
  approvalPolling.add(approval.id);
  try {
    let ask;
    try {
      const config = withDb((db) => {
        const run = db.prepare("SELECT * FROM runs WHERE id=?").get(approval.run_id);
        if (!run) throw new AutomationError("approval run is missing");
        const workflow = workflowForRun(db, run);
        const step = workflow.steps.find((item) => item.id === approval.step_id);
        if (!step) throw new AutomationError("approval step is missing");
        return { server: step.server, getTool: step.get_tool };
      });
      const raw = await callMcpTool(config.server, config.getTool, { id: approval.ask_id }, 60000);
      ask = extractAskObject(raw);
      if (!ask) throw new AutomationError(`${config.server} ${config.getTool} did not return an ask object`);
      if (String(ask.id || "") !== String(approval.ask_id)) {
        throw new AutomationError(`${config.server} ${config.getTool} returned ask ${JSON.stringify(ask.id ?? null)} for ${approval.ask_id}`);
      }
    } catch (error) {
      const message = error instanceof Error ? error.message : String(error);
      withDb((db) => {
        db.prepare("UPDATE approvals SET last_error=? WHERE id=? AND status='waiting'").run(message, approval.id);
      });
      return;
    }
    const status = String(ask.status || "").toLowerCase();
    if (["yes", "approved", "accepted"].includes(status)) {
      withDb((db) => {
        withTx(db, () => {
          const runtime = db.prepare("SELECT paused FROM workflow_runtime WHERE workflow_id=?").get(approval.workflow_id);
          if (!runtime || runtime.paused) {
            db.prepare("UPDATE approvals SET last_error=? WHERE id=? AND status='waiting'").run("workflow paused; approval result deferred", approval.id);
            return;
          }
          const now = nowMs();
          const changed = db
            .prepare("UPDATE approvals SET status='approved', response_json=?, completed_at=?, last_error=NULL WHERE id=? AND status='waiting' AND expires_at > ?")
            .run(JSON.stringify(ask), now, approval.id, now);
          if (Number(changed.changes) === 1) {
            db.prepare("UPDATE runs SET status='queued', updated_at=? WHERE id=? AND status='waiting'").run(now, approval.run_id);
          }
        });
      });
      return;
    }
    if (["no", "denied", "declined", "rejected", "cancelled", "canceled"].includes(status)) {
      withDb((db) => {
        const now = nowMs();
        withTx(db, () => {
          const runtime = db.prepare("SELECT paused FROM workflow_runtime WHERE workflow_id=?").get(approval.workflow_id);
          if (!runtime || runtime.paused) {
            db.prepare("UPDATE approvals SET last_error=? WHERE id=? AND status='waiting'").run("workflow paused; approval result deferred", approval.id);
            return;
          }
          const changed = db
            .prepare("UPDATE approvals SET status='denied', response_json=?, completed_at=?, last_error=NULL WHERE id=? AND status='waiting' AND expires_at > ?")
            .run(JSON.stringify(ask), now, approval.id, now);
          if (Number(changed.changes) === 1) {
            db.prepare("UPDATE runs SET status='denied', error=?, updated_at=?, finished_at=? WHERE id=? AND status='waiting'").run(
              "phone approval was denied",
              now,
              now,
              approval.run_id,
            );
          }
        });
      });
      return;
    }
    if (status === "expired") {
      withDb((db) => {
        const now = nowMs();
        withTx(db, () => {
          const changed = db.prepare("UPDATE approvals SET status='expired', completed_at=? WHERE id=? AND status='waiting'").run(now, approval.id);
          if (Number(changed.changes) === 1) {
            db.prepare("UPDATE runs SET status='expired', error=?, updated_at=?, finished_at=? WHERE id=? AND status='waiting'").run(
              "approval ask expired",
              now,
              now,
              approval.run_id,
            );
          }
        });
      });
      return;
    }
    withDb((db) => {
      db.prepare("UPDATE approvals SET last_error=? WHERE id=? AND status='waiting'").run(`approval status ${status || "unknown"}`, approval.id);
    });
  } finally {
    approvalPolling.delete(approval.id);
  }
}

function claimFailedRunAlerts(db, now) {
  const runs = db
    .prepare(
      `SELECT r.* FROM runs r
       JOIN workflow_runtime w ON w.workflow_id=r.workflow_id
       LEFT JOIN run_alerts a ON a.run_id=r.id
       WHERE r.status IN ('failed','unknown') AND r.error IS NOT 'workflow deleted' AND r.finished_at > ?
         AND (a.run_id IS NULL OR (a.sent_at IS NULL AND a.attempts < ? AND a.next_try_at <= ?))
       ORDER BY r.id`,
    )
    .all(now - ALERT_WINDOW_MS, ALERT_TRIES, now);
  for (const run of runs) {
    db.prepare(
      "INSERT INTO run_alerts(run_id, attempts, next_try_at) VALUES (?,1,?) ON CONFLICT(run_id) DO UPDATE SET attempts=attempts+1, next_try_at=excluded.next_try_at",
    ).run(run.id, now + ALERT_RETRY_MS);
  }
  return runs;
}

function failedRunAlert(db, run) {
  const step = db.prepare("SELECT step_id FROM run_steps WHERE run_id=? AND status='failed' ORDER BY id DESC LIMIT 1").get(run.id);
  const what = step ? `Step ${step.step_id} failed.` : "It stopped before it finished; check the result.";
  const { name, project } = workflowForRun(db, run);
  return {
    title: `Job failed: ${truncate(name || run.workflow_id, 100)}`,
    body: `${what} The error is in the history of ${run.workflow_id}, run ${run.id}.`,
    project,
  };
}

async function sendFailedRunAlert(run) {
  await callMcpTool("hark", "notify", withDb((db) => failedRunAlert(db, run)));
  withDb((db) => db.prepare("UPDATE run_alerts SET sent_at=? WHERE run_id=?").run(nowMs(), run.id));
}

function alertFailedRuns() {
  const failed = (error) => logError(`failed run alert not sent: ${error instanceof Error ? error.message : String(error)}`);
  try {
    for (const run of withDb((db) => claimFailedRunAlerts(db, nowMs()))) sendFailedRunAlert(run).catch(failed);
  } catch (error) {
    failed(error);
  }
}

async function coordinatorTick() {
  if (!coordActive || !hostEpoch) return;
  let db;
  let toStart = [];
  let approvalsToPoll = [];
  const epoch = hostEpoch;
  try {
    db = openDb();
    const now = nowMs();
    const lock = db.prepare("SELECT epoch FROM coordinator WHERE id=1").get();
    if (!lock || lock.epoch !== epoch) {
      hostEpoch = null;
      terminateActiveChildren();
      return;
    }
    const heartbeat = db.prepare("UPDATE coordinator SET heartbeat_at=? WHERE id=1 AND epoch=?").run(now, epoch);
    if (Number(heartbeat.changes) !== 1) {
      hostEpoch = null;
      terminateActiveChildren();
      return;
    }
    for (const runId of activeRuns.keys()) {
      db.prepare("UPDATE runs SET lease_until=? WHERE id=? AND host_epoch=? AND status='running'").run(now + 3600000, runId, epoch);
    }
    const stale = db.prepare("SELECT id FROM runs WHERE status='running' AND lease_until IS NOT NULL AND lease_until <= ?").all(now);
    for (const row of stale) {
      if (activeRuns.has(row.id)) continue;
      db.prepare("UPDATE runs SET status='failed', error=?, updated_at=?, finished_at=? WHERE id=? AND status='running' AND lease_until <= ?").run(
        "automation run lease expired",
        now,
        now,
        row.id,
        now,
      );
    }
    expireLiveMessages(db);
    resumeLiveWaits(db, now);
    toStart = claimDueRuns(db, epoch, now);
    approvalsToPoll = approvalCheckCandidates(db, now);
  } finally {
    if (db) {
      try {
        db.close();
      } catch {}
    }
  }
  for (const runId of [...new Set(toStart)]) {
    if (!launchRun(runId, epoch)) {
      try {
        withDb((db) =>
          db
            .prepare("UPDATE runs SET status='queued', host_epoch=NULL, lease_token=NULL, lease_until=NULL, updated_at=? WHERE id=? AND status='running' AND host_epoch=?")
            .run(nowMs(), runId, epoch),
        );
      } catch {}
    }
  }
  for (const approval of approvalsToPoll) {
    pollApproval(approval).catch((error) => logError(`approval poll failed: ${error instanceof Error ? error.message : String(error)}`));
  }
  alertFailedRuns();
}

function acquireCoordinator() {
  const epoch = randomUUID();
  const db = openDb();
  try {
    const acquired = withTx(db, () => {
      const now = nowMs();
      const current = db.prepare("SELECT * FROM coordinator WHERE id=1").get();
      if (current && current.heartbeat_at > now - 15000 && isPidAlive(current.pid) && current.pid !== process.pid) return false;
      db.prepare(
        "INSERT INTO coordinator(id, epoch, pid, heartbeat_at, started_at) VALUES (1,?,?,?,?) ON CONFLICT(id) DO UPDATE SET epoch=excluded.epoch, pid=excluded.pid, heartbeat_at=excluded.heartbeat_at, started_at=excluded.started_at",
      ).run(epoch, process.pid, now, now);
      recoverAfterStartup(db, now);
      return true;
    });
    return acquired ? epoch : null;
  } finally {
    db.close();
  }
}

function startCoordinator(api, ctx) {
  if (coordTimer) return;
  const interval = Math.max(200, Number(process.env.UG_AUTOMATION_TICK_MS || 1000));
  const acquire = () => {
    if (hostEpoch) return true;
    try {
      hostEpoch = acquireCoordinator();
    } catch (error) {
      hostEpoch = null;
      logError(`coordinator lock failed: ${error instanceof Error ? error.message : String(error)}`);
    }
    return Boolean(hostEpoch);
  };
  coordActive = true;
  acquire();
  const tick = () => {
    if (!coordActive || tickBusy) return;
    tickBusy = true;
    Promise.resolve()
      .then(async () => {
        if (!hostEpoch && !acquire()) return;
        await coordinatorTick();
      })
      .catch((error) => logError(`coordinator tick failed: ${error instanceof Error ? error.message : String(error)}`))
      .finally(() => {
        tickBusy = false;
      });
  };
  coordTimer = ctx.setInterval(tick, interval);
  if (hostEpoch) tick();
  api.on("session_shutdown", () => {
    coordActive = false;
    if (coordTimer) {
      try {
        ctx.clearTimer(coordTimer);
      } catch {}
      coordTimer = null;
    }
    terminateActiveChildren();
    if (hostEpoch) {
      try {
        withDb((db) => db.prepare("DELETE FROM coordinator WHERE id=1 AND epoch=?").run(hostEpoch));
      } catch {}
    }
    hostEpoch = null;
  });
}

function registerChatSession(api, ctx) {
  const interval = Math.max(200, Number(process.env.UG_AUTOMATION_TICK_MS || 1000));
  chatSessionId = ctx.sessionManager?.getSessionId?.() || randomUUID();
  let stopped = false;
  const heartbeat = () => {
    if (stopped) return;
    try {
      withDb((db) => {
        const now = nowMs();
        db.prepare(
          "INSERT INTO live_sessions(session_id, pid, cwd, started_at, heartbeat_at) VALUES (?,?,?,?,?) ON CONFLICT(session_id) DO UPDATE SET pid=excluded.pid, cwd=excluded.cwd, heartbeat_at=excluded.heartbeat_at",
        ).run(chatSessionId, process.pid, ctx.cwd || "", now, now);
      });
    } catch (error) {
      info(`chat heartbeat failed: ${error instanceof Error ? error.message : String(error)}`);
    }
  };
  const poll = async () => {
    if (stopped || chatPollBusy) return;
    chatPollBusy = true;
    try {
      const message = withDb((db) => {
        return withTx(db, () => {
          const now = nowMs();
          db.prepare(
            "INSERT INTO live_sessions(session_id, pid, cwd, started_at, heartbeat_at) VALUES (?,?,?,?,?) ON CONFLICT(session_id) DO UPDATE SET pid=excluded.pid, cwd=excluded.cwd, heartbeat_at=excluded.heartbeat_at",
          ).run(chatSessionId, process.pid, ctx.cwd || "", now, now);
          const row = db.prepare("SELECT * FROM live_messages WHERE session_id=? AND status='pending' AND expires_at > ? ORDER BY id LIMIT 1").get(chatSessionId, now);
          if (!row) return null;
          db.prepare("UPDATE live_messages SET status='claimed', claimed_at=? WHERE id=? AND status='pending'").run(now, row.id);
          return row;
        });
      });
      if (!message) return;
      try {
        await api.sendUserMessage(message.text);
        withDb((db) => {
          db.prepare("UPDATE live_messages SET status='delivered', delivered_at=? WHERE id=? AND status='claimed'").run(nowMs(), message.id);
        });
      } catch (error) {
        const detail = error instanceof Error ? error.message : String(error);
        withDb((db) => {
          db.prepare("UPDATE live_messages SET status='failed', error=? WHERE id=? AND status='claimed'").run(truncate(detail, 2000), message.id);
        });
      }
    } catch (error) {
      info(`chat poll failed: ${error instanceof Error ? error.message : String(error)}`);
    } finally {
      chatPollBusy = false;
    }
  };
  heartbeat();
  chatTimer = ctx.setInterval(() => {
    heartbeat();
    void poll();
  }, interval);
  api.on("session_shutdown", () => {
    stopped = true;
    if (chatTimer) {
      try {
        ctx.clearTimer(chatTimer);
      } catch {}
      chatTimer = null;
    }
    if (chatSessionId) {
      try {
        withDb((db) => {
          db.prepare("DELETE FROM live_sessions WHERE session_id=?").run(chatSessionId);
          db.prepare("UPDATE live_messages SET status='expired', error=? WHERE session_id=? AND status IN ('pending','claimed')").run(
            "live chat session closed before delivery",
            chatSessionId,
          );
        });
      } catch {}
    }
  });
  void poll();
}

function runtimeView(row) {
  if (!row) return null;
  return {
    paused: Boolean(row.paused),
    next_due_at: row.next_due_at,
    next_due_iso: row.next_due_at ? new Date(row.next_due_at).toISOString() : null,
    last_run_id: row.last_run_id,
    updated_at: row.updated_at,
  };
}

function runView(row) {
  if (!row) return null;
  let output = null;
  if (row.output_json) {
    try {
      output = JSON.parse(row.output_json);
    } catch {
      output = row.output_json;
    }
  }
  return {
    id: row.id,
    workflow_id: row.workflow_id,
    workflow_version: row.workflow_version,
    trigger: row.trigger_kind,
    status: row.status,
    started_at: row.started_at,
    finished_at: row.finished_at,
    error: row.error,
    output,
    inputs: JSON.parse(row.context_json).inputs,
  };
}

function renderConfigTemplates(value, config) {
  if (typeof value === "string") {
    const whole = value.match(/^\{\{\s*config\.([^{}]+?)\s*\}\}$/);
    if (whole) return getPath(config, whole[1].trim());
    return value.replace(/\{\{\s*(config\.[^{}]+?)\s*\}\}/g, (_match, ref) => {
      const resolved = getPath(config, ref.slice(7).trim());
      if (resolved === undefined || resolved === null) throw new AutomationError(`template has unresolved ${ref.trim()}`);
      return typeof resolved === "object" ? JSON.stringify(resolved) : String(resolved);
    });
  }
  if (Array.isArray(value)) return value.map((item) => renderConfigTemplates(item, config));
  if (value && typeof value === "object") {
    const out = {};
    for (const [key, child] of Object.entries(value)) out[key] = renderConfigTemplates(child, config);
    return out;
  }
  return value;
}

function resolveTemplateConfig(template, config) {
  const defaults = template.defaults && typeof template.defaults === "object" ? template.defaults : {};
  const required = Array.isArray(template.required_config) ? template.required_config : [];
  const values = { ...defaults };
  if (config && typeof config === "object") {
    for (const [key, value] of Object.entries(config)) values[key] = value;
  }
  for (const key of required) {
    if (values[key] === undefined || values[key] === null || values[key] === "") throw new AutomationError(`template requires config.${key}`);
  }
  const definition = { ...template };
  delete definition.defaults;
  delete definition.required_config;
  delete definition.description;
  const resolved = renderConfigTemplates(definition, values);
  const serialized = JSON.stringify(resolved);
  const unresolved = serialized.match(/\{\{\s*config\.([^}\s]+)\s*\}\}/);
  if (unresolved) throw new AutomationError(`template has unresolved config.${unresolved[1]}`);
  return validateWorkflow(resolved);
}

function templateMetadata(name, raw) {
  return {
    name,
    id: raw.id,
    title: raw.name,
    description: raw.description || "",
    defaults: raw.defaults || {},
    required_config: raw.required_config || [],
    trigger: raw.trigger,
  };
}

function listTemplates() {
  const p = paths();
  if (!fs.existsSync(p.templatesDir)) return [];
  return fs
    .readdirSync(p.templatesDir)
    .filter((file) => !file.startsWith(".") && file.endsWith(".json"))
    .sort()
    .map((file) => {
      const name = file.slice(0, -5);
      try {
        const raw = JSON.parse(fs.readFileSync(path.join(p.templatesDir, file), "utf8"));
        return templateMetadata(name, raw);
      } catch (error) {
        return { name, error: error instanceof Error ? error.message : String(error) };
      }
    });
}

function installTemplate(name, config, start) {
  if (typeof name !== "string" || !/^[a-z0-9][a-z0-9_-]{0,63}$/.test(name)) throw new AutomationError("invalid template name");
  const p = paths();
  const file = path.join(p.templatesDir, `${name}.json`);
  if (!fileExists(file)) throw new AutomationError(`no automation template named ${JSON.stringify(name)}`);
  const raw = JSON.parse(fs.readFileSync(file, "utf8"));
  const workflow = resolveTemplateConfig(raw, config || {});
  const existing = path.join(p.workflowsDir, `${workflow.id}.json`);
  if (fileExists(existing)) throw new AutomationError(`workflow ${workflow.id} already exists; update it instead`);
  workflow.paused = !start;
  const saved = saveWorkflowFile(workflow);
  const digest = sha256(canonicalStringify(saved));
  let runtime;
  withDb((db) => {
    const entry = syncWorkflows(db).find((item) => !item.error && item.workflow.id === saved.id);
    if (!entry) throw new AutomationError(`workflow ${saved.id} could not be synced after install`);
    runtime = {
      version: entry.version,
      digest: entry.digest,
      paused: Boolean(entry.runtime.paused),
      next_due_at: entry.runtime.next_due_at,
    };
  });
  return { workflow: saved, start: Boolean(start), runtime };
}

function makeToolResult(value) {
  const text = typeof value === "string" ? value : JSON.stringify(value, null, 2);
  return { content: [{ type: "text", text }], details: value };
}

async function handleTool(name, params) {
  if (name === "automation_list") {
    return withDb((db) => {
      const entries = syncWorkflows(db);
      return entries.map((entry) => {
        if (entry.error) return { id: entry.id, error: entry.error };
        return {
          id: entry.workflow.id,
          name: entry.workflow.name,
          version: entry.version,
          digest: entry.digest,
          trigger: entry.workflow.trigger,
          runtime: runtimeView(entry.runtime),
          steps: entry.workflow.steps.map((step) => `${step.id}:${step.type}`),
        };
      });
    });
  }
  if (name === "automation_get") {
    const id = String(params.id || "");
    return withDb((db) => {
      syncWorkflows(db);
      const workflow = loadWorkflowFile(id);
      const runtime = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(id);
      const runs = db.prepare("SELECT * FROM runs WHERE workflow_id=? ORDER BY id DESC LIMIT 10").all(id).map(runView);
      return { workflow, runtime: runtimeView(runtime), recent_runs: runs };
    });
  }
  if (name === "automation_create") {
    let workflow = params.workflow;
    if (typeof workflow === "string") {
      try {
        workflow = JSON.parse(workflow);
      } catch (error) {
        throw new AutomationError(`workflow is not valid JSON: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
    const validated = validateWorkflow(workflow);
    const p = paths();
    if (fileExists(path.join(p.workflowsDir, `${validated.id}.json`))) throw new AutomationError(`workflow ${validated.id} already exists`);
    const saved = saveWorkflowFile(validated);
    withDb((db) => {
      syncWorkflows(db);
    });
    return { workflow: saved, created: true };
  }
  if (name === "automation_update") {
    const id = String(params.id || "");
    let workflow = params.workflow;
    if (typeof workflow === "string") {
      try {
        workflow = JSON.parse(workflow);
      } catch (error) {
        throw new AutomationError(`workflow is not valid JSON: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
    if (!workflow || typeof workflow !== "object") throw new AutomationError("workflow must be an object");
    if (workflow.id !== id) throw new AutomationError("workflow id must match the update id");
    return withDb((db) => {
      const existing = loadWorkflowFile(id);
      const latest = latestVersion(db, id);
      const nextVersion = Math.max((latest?.version || 0) + 1, Number(workflow.version || 1));
      workflow.version = nextVersion;
      const saved = saveWorkflowFile(workflow);
      syncWorkflows(db);
      const runtime = db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(id);
      return { workflow: saved, previous_version: existing.version, runtime: runtimeView(runtime) };
    });
  }
  if (name === "automation_pause" || name === "automation_resume") {
    const id = String(params.id || "");
    return withDb((db) => {
      syncWorkflows(db);
      const workflow = loadWorkflowFile(id);
      const now = nowMs();
      if (name === "automation_pause") {
        db.prepare("UPDATE workflow_runtime SET paused=1, next_due_at=NULL, updated_at=? WHERE workflow_id=?").run(now, id);
      } else {
        const nextDue = computeNextDue(workflow.trigger, now);
        db.prepare("UPDATE workflow_runtime SET paused=0, next_due_at=?, updated_at=? WHERE workflow_id=?").run(nextDue, now, id);
        db.prepare("UPDATE approvals SET next_poll_at=? WHERE workflow_id=? AND status='waiting'").run(now, id);
      }
      return { id, workflow: workflow.name, paused: name === "automation_pause", runtime: runtimeView(db.prepare("SELECT * FROM workflow_runtime WHERE workflow_id=?").get(id)) };
    });
  }
  if (name === "automation_delete") {
    const id = assertWorkflowId(params.id);
    const p = paths();
    const file = path.join(p.workflowsDir, `${id}.json`);
    if (!fileExists(file)) throw new AutomationError(`no workflow with id ${JSON.stringify(id)}`);
    fs.unlinkSync(file);
    withDb((db) => {
      withTx(db, () => {
        const now = nowMs();
        db.prepare("DELETE FROM workflow_runtime WHERE workflow_id=?").run(id);
        db.prepare("UPDATE approvals SET status='failed', last_error=?, completed_at=? WHERE workflow_id=? AND status IN ('waiting','creating')").run(
          "workflow deleted",
          now,
          id,
        );
        db.prepare("UPDATE runs SET status='failed', error=?, updated_at=?, finished_at=? WHERE workflow_id=? AND status IN ('queued','waiting')").run(
          "workflow deleted",
          now,
          now,
          id,
        );
      });
    });
    return { id, deleted: true };
  }
  if (name === "automation_run") {
    const id = assertWorkflowId(params.id);
    return Object.keys(params.inputs ?? {}).length ? runWithInputs(id, params.inputs) : queueRun(id);
  }
  if (name === "automation_history") {
    const filterId = params.id ? assertWorkflowId(params.id) : null;
    return withDb((db) => {
      const limit = Math.min(100, Math.max(1, Number(params.limit || 20)));
      let rows;
      if (filterId) {
        rows = db.prepare("SELECT * FROM runs WHERE workflow_id=? ORDER BY id DESC LIMIT ?").all(filterId, limit);
      } else {
        rows = db.prepare("SELECT * FROM runs ORDER BY id DESC LIMIT ?").all(limit);
      }
      return rows.map((row) => {
        const view = runView(row);
        view.steps = db.prepare("SELECT step_id, step_index, type, status, started_at, finished_at, output_json, error FROM run_steps WHERE run_id=? ORDER BY id").all(row.id).map((step) => ({
          ...step,
          output: step.output_json ? parseMcpValue(step.output_json) : null,
        }));
        return view;
      });
    });
  }
  if (name === "automation_templates") {
    return { templates: listTemplates() };
  }
  if (name === "automation_install_template") {
    let config = params.config;
    if (typeof config === "string") {
      try {
        config = JSON.parse(config);
      } catch (error) {
        throw new AutomationError(`config is not valid JSON: ${error instanceof Error ? error.message : String(error)}`);
      }
    }
    return installTemplate(params.name, config || {}, Boolean(params.start));
  }
  throw new AutomationError(`unknown automation tool ${name}`);
}

function registerTools(api) {
  const z = api.zod;
  const define = (name, label, description, parameters, fn) => {
    api.registerTool({
      name,
      label,
      loadMode: "essential",
      description,
      parameters,
      async execute(_id, params) {
        try {
          return makeToolResult(await fn(params || {}));
        } catch (error) {
          const message = error instanceof Error ? error.message : String(error);
          return { content: [{ type: "text", text: `error: ${message}` }], details: { error: message } };
        }
      },
    });
  };
  define(
    "automation_list",
    "Automation List",
    "List private omp workflows with trigger, pause state and next due time.",
    z.object({}),
    () => handleTool("automation_list", {}),
  );
  define(
    "automation_get",
    "Automation Get",
    "Show one private workflow definition, runtime state and recent runs.",
    z.object({ id: z.string() }),
    (params) => handleTool("automation_get", params),
  );
  define(
    "automation_create",
    "Automation Create",
    "Create a private versioned workflow from JSON. Trigger types: at, every, cron (IANA tz). Step types: shell, mcp, template, digest, assert, approval, prompt. Optional inputs: name -> {type: \"number\", description, min, max, default}; a shell step reads them as JSON in AUTOMATION_INPUTS, templates as {{inputs.name}}. Optional project: the inbox project for the alert of a failed run. Workflows write to the private workflow directory and run in the coordinator.",
    z.object({ workflow: z.string() }),
    (params) => handleTool("automation_create", params),
  );
  define(
    "automation_update",
    "Automation Update",
    "Replace a workflow definition with a new version. Pass the complete workflow JSON; the id must match.",
    z.object({ id: z.string(), workflow: z.string() }),
    (params) => handleTool("automation_update", params),
  );
  define(
    "automation_pause",
    "Automation Pause",
    "Pause a workflow so it stops scheduling and stops polling pending approvals.",
    z.object({ id: z.string() }),
    (params) => handleTool("automation_pause", params),
  );
  define(
    "automation_resume",
    "Automation Resume",
    "Resume a paused workflow and schedule its next future occurrence.",
    z.object({ id: z.string() }),
    (params) => handleTool("automation_resume", params),
  );
  define(
    "automation_delete",
    "Automation Delete",
    "Delete a workflow definition. Its SQLite history remains.",
    z.object({ id: z.string() }),
    (params) => handleTool("automation_delete", params),
  );
  define(
    "automation_run",
    "Automation Run",
    "Queue an immediate manual run for a workflow. The coordinator runs it and the tool returns the run id. Pass inputs only for names that the workflow declares; when an older run still waits or is approved, the call fails and the values are not used.",
    z.object({ id: z.string(), inputs: z.record(z.string(), z.unknown()).optional() }),
    (params) => handleTool("automation_run", params),
  );
  define(
    "automation_history",
    "Automation History",
    "Show recent run history and step results for one workflow, or all workflows when id is omitted.",
    z.object({ id: z.string().optional(), limit: z.number().optional() }),
    (params) => handleTool("automation_history", params),
  );
  define(
    "automation_templates",
    "Automation Templates",
    "List workflow templates available in the agent-config-placed template directory and their config requirements.",
    z.object({}),
    () => handleTool("automation_templates", {}),
  );
  define(
    "automation_install_template",
    "Automation Install Template",
    "Copy an installed template into the private workflow directory. Installed paused by default; pass start=true to activate. Config is a JSON-encoded object for required template values.",
    z.object({ name: z.string(), config: z.string().optional(), start: z.boolean().optional() }),
    (params) => handleTool("automation_install_template", params),
  );
}

export default function automationExtension(api) {
  if (ROLE === "worker") return;
  registerTools(api);

  api.on("session_start", async (_event, ctx) => {
    if (ROLE === "coordinator") {
      startCoordinator(api, ctx);
      return;
    }
    if (ctx?.mode === "tui") {
      registerChatSession(api, ctx);
    }
  });
}
