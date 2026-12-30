# Clients: public terminal status, log and agent services

A terminal client can check sync health, read the latest public sync summary, replay ordered public message changes from a cursor, list enabled agent services and run a permitted on-call agent service. The journey is provider-neutral: it works from any terminal or harness that can run commands and parse JSON, with no chat or model provider, notification command or optional Automation. Examples use `core/bin/...` from this repository, `<root>` for the installation folder (for example `/opt/underground`) and the default published status file.

## Safe boundaries

- For status and log, read only the published status file, `/Users/Shared/underground-status/underground.json` (folder mode `0755`, file mode `0644`, replaced atomically), through `ug-status` and `ug-log --published`. Both need no settings file.
- Do not read the owner settings file (`host.yml`), `<root>/owner/`, secret files, the owner log, the agent home state or logs, launchd plists, the wish or tool result files, or the owner service manifests. Do not open the protected config store directly either; `ug-switch --root` reads only the agent manifest on the caller's behalf and `ug-run --root` reads the runtime manifests for its checks.
- Do not use `ug-log --config`: it reads the owner log or the agent's own log and is role-restricted (owner, or the agent for its own log; other users exit `2`). A terminal client reads public records only with `--published`.
- Service state changes only as the owner with `ug-switch --config PATH on|off NAME`. `ug-switch --root` is read-only and refuses `on` and `off` (`2`). `ug-run --root` runs an enabled on-call service for the caller's account with allowed arguments only; it is not a general command runner.
- Public output is safe to show: status messages are scrubbed for secret values and configured secret paths, the public sync log is a fixed summary, public events carry no message text or advice, and `ug-log --published` prints only stored public records, including the retained public event history.
- Errors from `ug-status` and `ug-log --published` go to standard error with the exit code only; there is no JSON error object to parse. `ug-switch --json` and `ug-run --json` refusals print JSON objects as shown below.

## Public JSON and independent readers

Public status, log, event, runner and adapter output is UTF-8 JSON with `"format":1`, using UTC timestamps. `ug-status --json` and `ug-client` views print one JSON object; `ug-log --published --json` and `ug-log --published --json --events` print one JSON record per line. `ug-run --json` and `ug-switch --json` add the same fixed `result` vocabulary. Required fields per record type are:

- status snapshot: `format`, `program`, `state`, `facts`, `messages`, `last_run`, `stale_after`, plus optional `run`, `log`, `events`, `event_history`, `event_cursor` and `stream_id`; each problem carries `id`, `text`, `do`, `since` and optional `occurrence_id`.
- public log line: `format`, `time`, `run`, `block`, `level`, `text`.
- public event: `format`, `time`, `run`, `event`, `id`, `since`, `occurrence_id` and `cursor`, with no `text` or `do`.
- adapter view: `format`, `program`, `view`, `scope`, and the documented fields for that view; `ug-client`, `ug-api` and `ug-mcp` status views omit undisplayed private data and mirror the public snapshot fields.
- strict resync line on stderr: `format`, `program`, `id`, `resync`, `reason`, `text`, `do`, `exit`.

Within format 1, readers accept additive snapshot and adapter fields and keep existing exit meanings; event records remain strict (an unknown format version, unknown event kind, extra field, cursor gap or duplicate, replayed old begin or missing active occurrence exits `78`). `ug-status`, `ug-log --published`, `ug-client`, `ug-api` and `ug-mcp` check event history and active occurrence cross-checks before printing. The API and MCP status and event views report a cursor gap in the retained sequence as attention with `complete:false`, `error:"event gap"` and the message id `event-gap` (`do:"read the missing events"`), exiting `1`; `ug-log --published` and `ug-client` still keep the strict exit `78` for an invalid event history. An independent reader needs only these public docs and a standard JSON parser: it invokes the public commands, keeps its own cursor, resumes strictly after it, handles the fixed resync payload, and suppresses repeat effects for the same installation stream, problem occurrence and event kind. No network listener, port or socket is provided or required; `ug-api` and `ug-mcp` are local read-only consumers of the same public JSON primitives. The core has no vendor or harness policy and reads no harness configuration, environment policy or private database; OMP, OpenCode, Hermes and terminal clients are separate consumers of the same output.

## Public adapter

`ug-client` is a harness-neutral adapter over the same public primitives. It reads no settings file, private state, harness configuration, prompt or vendor policy, and needs no model, network or notification provider. It prints one JSON object on stdout for each view, with `"format":1`, `"program":"ug-client"` and `"scope":"public"` or `"agent"`. `ug-setup` installs `<root>/bin/ug-client`, `<root>/bin/ug-api` and `<root>/bin/ug-mcp`; the helper modules `core/lib/events.rb`, `core/lib/result.rb` and `core/lib/public_reader.rb` build the same views in Ruby. The existing `ug-status`, `ug-log`, `ug-switch` and `ug-run` outputs are unchanged.

```bash
core/bin/ug-client status --published /Users/Shared/underground-status/underground.json
core/bin/ug-client log --published /Users/Shared/underground-status/underground.json
core/bin/ug-client events --published /Users/Shared/underground-status/underground.json --cursor 0 --stream 7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c
core/bin/ug-client services --root /opt/underground
```

- `status` returns `format, program, view, scope, state, last_run, stale_after, age_seconds, stale, event_cursor, stream_id, last_verified_success, facts, messages, run, log, events`. It exits `0` for `ok`, `1` for `attention` and `78` when the snapshot is missing or invalid. Fields an older snapshot does not have are explicit `null`; messages keep `id, text, do, since` and optional `occurrence_id`. `last_verified_success` is `{run, time, delivered_commit}` from a successful public sync row or `null`; when `stale` is true it still describes the retained success, not current health.
- `log` returns `format, program, view, scope, count, log` and accepts `--run ID` and `--last N` with the same rules as `ug-log --published --json`.
- `events` returns `format, program, view, scope, count, last_cursor, events` and accepts `--cursor N`, `--all`, `--stream ID`, `--run ID` and `--last N` with the same replay and validation rules as `ug-log --published --json --events`. Strict resync and other `ug-log` errors pass through unchanged (exit `78`, empty stdout, one fixed safe resync line on stderr).
- `services` returns `format, program, view, scope, enabled, result`, with the same sorted enabled agent list and result envelope as `ug-switch --root ROOT --json status`. Refusals and errors pass through unchanged.
- `--json` is accepted and changes nothing. Missing or invalid options exit `64`; `help exits` prints the shared exit table.

## API and MCP readers

`ug-api` and `ug-mcp` are read-only local consumers of the same public primitives. They open no network listener or socket, write no state, read no owner settings, private state, vendor or harness configuration and need no model, network or notification provider. Their records preserve the same stream id, event cursors, occurrence ids, run ids, timestamps and safe message fields as `ug-status --published --json` and `ug-log --published --json`.

```bash
core/bin/ug-api status --published /Users/Shared/underground-status/underground.json
core/bin/ug-api log --published /Users/Shared/underground-status/underground.json
core/bin/ug-api events --published /Users/Shared/underground-status/underground.json --cursor 0
core/bin/ug-mcp --published /Users/Shared/underground-status/underground.json
```

- `ug-api` prints one JSON object per view with `"format":1`, `"program":"ug-api"`, `"scope":"public"` and `view` `status`, `log` or `events`. Its fields match the `ug-client` views for that snapshot and filters. Status exits `0` for `ok`, `1` for `attention` and `78` for a missing or invalid snapshot; log and events pass through public errors and the fixed strict resync line unchanged. Complete event reads add `"complete":true`. A retained cursor gap returns exit `1` with `"state":"attention"`, `"complete":false`, `"error":"event gap"`, `"action":"read the missing events"`, fact `complete=false`, message `event-gap` with `do:"read the missing events"`, `gap` `{after,before}`, and the available `count`, `last_cursor` and `events`; status keeps the snapshot fields and appends the gap fact and message. `ug-api` offers no services, runner or switch action; unknown views or options exit `64`. `--json` is accepted.
- `ug-mcp` speaks newline-delimited JSON-RPC 2.0 on standard input and output and provides MCP `initialize`, `ping`, `tools/list` and `tools/call`; notifications produce no response. The only tools are `status`, `log` and `events`, with arguments `published`, `run`, `last`, `cursor`, `all` and `stream` as applicable. There are no write, service, runner, switch or owner tools; unknown tools or arguments return `isError:true` with an exit-`64` error object and change nothing. `--published PATH` supplies the default status file. A tool result carries `content` text and `structuredContent` with the same format-1 view (`"program":"ug-mcp"`, `"scope":"public"`) plus `isError`; a cursor gap sets `isError:true` and the same incomplete `event gap` fields, while public errors and resyncs return safe exit/action fields with no private data. Unknown options exit `64`; `help exits` prints the shared exit table.

## Status

```bash
core/bin/ug-status --published /Users/Shared/underground-status/underground.json --json
```

New snapshots return the existing format-1 status plus `run`, `log`, `events`, `event_history`, `event_cursor` and `stream_id`:

```json
{
  "format": 1,
  "program": "underground",
  "state": "attention",
  "facts": [
    {"name": "delivered commit", "text": "abc1234"},
    {"name": "last look", "text": "2027-01-04T20:00:00Z"}
  ],
  "messages": [
    {"id": "fetch-failed", "text": "the server did not answer", "do": "check network and address, then retry", "since": "2027-01-04T20:00:00Z", "occurrence_id": "3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90"}
  ],
  "run": "118",
  "log": [
    {"format": 1, "time": "2027-01-04T20:00:00Z", "run": "118", "block": "sync", "level": "error", "text": "sync failed"}
  ],
  "events": [
    {"format": 1, "time": "2027-01-04T20:00:00Z", "run": "118", "event": "begin", "id": "fetch-failed", "since": "2027-01-04T20:00:00Z", "occurrence_id": "3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90", "cursor": 2}
  ],
  "event_history": [
    {"format": 1, "time": "2027-01-04T20:00:00Z", "run": "118", "event": "begin", "id": "fetch-failed", "since": "2027-01-04T20:00:00Z", "occurrence_id": "3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90", "cursor": 2}
  ],
  "last_run": "2027-01-04T20:00:00Z",
  "stale_after": "2027-01-04T20:03:00Z",
  "event_cursor": 2,
  "stream_id": "7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c"
}
```

- `state` is `ok` or `attention`; `facts` and `messages` keep their format-1 shapes. Exit `0` for `ok`, `1` for `attention`, and `78` when the file is missing, a symlink, too large or not valid format-1 JSON.
- `run` is the decimal run string of that sync. `log` holds one entry for the latest sync. `events` holds that sync's message transitions, possibly empty; new snapshots give each event its `cursor` sequence number, while older snapshots omit it.
- `event_history` holds the retained ordered public events, each with its `cursor`. It is bounded by age (`log_days`) and size (128 KiB); when non-empty its last cursor equals `event_cursor`, and it may start after cursor `1` when older events expired. Older snapshots omit `event_history`.
- `stream_id` is an opaque UUID v4 public stream identity, published at the top level with `event_cursor` and `event_history` and stored in owner `messages.json`. It stays stable across records and runs; when state is missing or corrupt, it is seeded from a valid previously published status, otherwise a fresh UUID is created. Older snapshots may omit `stream_id`.
- A completed sync has an `info` log entry with text `sync finished`, even when `state` is `attention` because of held, tool, service or other messages. A failed sync has an `error` log entry with text `sync failed`.
- Older snapshots may omit `run`, `log`, `events`, `event_history` and `stream_id`; `ug-status` still reports them with the existing fields. Without `--stream`, `ug-log --published` reads and replays older snapshots without `stream_id` by cursor as before; it exits `78` when the requested public records are missing.
- When `stale_after` is in the past, `ug-status` adds a `stale` message without `occurrence_id`, reports `attention` and does not rewrite the published file. Readers add `age_seconds`, `stale` and `event_cursor` (or `null` when absent/invalid); plain output keeps its existing lines and adds `age`, `stale` and `event cursor` lines. Exit codes are unchanged.

## Log and events

```bash
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --run 118 sync
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --events
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --events --stream 7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --events --cursor 0
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --events --cursor 1
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --events --all
core/bin/ug-log --published /Users/Shared/underground-status/underground.json --json --last 1 --events
```

Log output is one JSON line:

```json
{"format":1,"time":"2027-01-04T20:00:00Z","run":"118","block":"sync","level":"error","text":"sync failed"}
```

Each event output line is:

```json
{"format":1,"time":"2027-01-04T20:00:00Z","run":"118","event":"begin","id":"fetch-failed","since":"2027-01-04T20:00:00Z","occurrence_id":"3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90","cursor":2}
```

- `block` is always `sync`, `level` is `info` or `error`, and `text` is the fixed safe summary `sync finished` or `sync failed`. Diagnostic detail, secret values and private paths are not copied into the public log; message text and advice remain in the status `messages`. A still-active message is not repeated in `events`.
- `--events` without `--cursor` or `--all` prints the latest sync's transitions: `event` is `begin` when a message id starts and `end` when it ends, `id` is the message id, `since` is the first time that message id appeared while active (also carried by an `end` event), `occurrence_id` is present when the message has one, and new snapshots add the event `cursor`. A message that stays active across syncs produces no new event. Events have no `text`, `do` or other diagnostic fields; their `time` is the sync time for that event.
- `--events --cursor N` replays retained `event_history` rows whose `cursor` is strictly greater than `N`, in ascending cursor order. `N` must be a non-negative integer; `--cursor 0` asks for the full retained history. `--events --all` is the same as `--cursor 0`. Every replayed row includes `cursor`.
- `--run ID` keeps rows whose run equals `ID` (including replayed history rows); a different run prints nothing and exits `0`. `--last N` keeps the newest `N` rows (default all). The block name `sync` is accepted for the log only; another block name prints nothing and exits `0`.
- `--events` requires `--published PATH --json` and no block name. `--cursor` and `--all` require `--events`; combining `--cursor` with `--all` exits `64`. `--published` cannot be mixed with `--config` or `--follow`; those conflicts exit `64`.
- `--stream ID` (aliases `--stream=ID`, `--stream-id ID` and `--stream-id=ID`) requires `--events`; a missing or empty value, or `--stream` without `--events`, exits `64`. When supplied, the snapshot `stream_id` must be a valid stream ID equal to `ID`; a missing or invalid snapshot identity or a mismatch exits `78` with empty stdout and a structured resync message (`stream_mismatch`). Without `--stream`, older snapshots without `stream_id` still read and replay by cursor as before.
- Missing, unreadable, symlinked, too large or invalid status, and older snapshots without `run` or the requested `log`/`events` records, exit `78`; a wrong record format or malformed fields also exits `78`. Invalid base records, missing or invalid `event_cursor`, invalid `event_history`, and history/status overlap mismatch keep the existing stderr-and-exit-`78` behavior; a malformed or reordered history record, unknown event format or field, cursor gap or duplicate, repeated begin or replayed old begin, mismatched end occurrence, history tail differing from `event_cursor`, or `events` differing from the history tail also exits `78`. Active status problems whose `occurrence_id` has no matching unended begin in `event_history` exit `78` with `missing occurrence` and `run ug-sync`; status message occurrence IDs must be UUIDs. Strict stream and cursor failures exit `78` with empty stdout records and one structured resync line on stderr: `stream_mismatch` when `--stream` is supplied and the snapshot identity is missing, invalid or different, or when the snapshot has an invalid `stream_id` field even without `--stream`; `cursor_future` when the requested cursor is ahead of `event_cursor`; `cursor_expired` when the requested cursor is behind retained history; and `out_of_retention` when a full-history (`--all` or `--cursor 0`) request has nonzero `event_cursor` and history that is empty or does not start at cursor `1`, or when cursor `0` is outside the retained window. A cursor equal to `event_cursor` prints nothing and exits `0`; any other valid request exits `0` after printing matching rows (or none).

The structured resync output is one fixed safe JSON line on stderr; stdout stays empty:

```json
{"format":1,"program":"underground","id":"resync","resync":true,"reason":"cursor_expired","text":"the requested event cursor is outside the retained event history","do":"reload the status snapshot and resume from its event_cursor","exit":78}
```

`reason` is `stream_mismatch` (`the event stream changed`), `cursor_future` (`the event cursor is ahead of the published snapshot`), `cursor_expired` (`the requested event cursor is outside the retained event history`) or `out_of_retention` (`the retained event history no longer covers the requested cursor`). `text` and `do` are fixed for each reason; the payload carries no event text, IDs, paths or status, request or user data. `do` always advises reloading the status snapshot and resuming from its `event_cursor`.

## Agent services

```bash
core/bin/ug-switch --root /opt/underground --json status
```

This returns format 1 and the sorted enabled agent services, read only from the agent manifest (`<root>/config/services-agent.json`):

```json
{"format":1,"scope":"agent","enabled":["ask"],"result":{"format":1,"program":"ug-switch","state":"ok","facts":[{"name":"exit","text":"0"},{"name":"enabled_count","text":"1"}],"messages":[]}}
```

- `scope` is always `agent`; `enabled` lists names whose agent manifest entry has `enabled: true`, sorted. Owner services never appear. A valid manifest with no agent services returns `"enabled":[]`. With `--json`, the additive `result` envelope uses the same fixed facts/messages vocabulary as the other `--json` commands (see `docs/services.md`).
- Only the agent account named in that manifest may run it; other accounts, including the owner, exit `2` with id `switch-refused`. The owner lists or changes services with `ug-switch --config PATH status` or `on|off NAME`.
- `--root` is read-only: `on` or `off` with `--root` exits `2` (`switch-refused`, `--root is read-only and cannot change services`) without writing state, a plist or a job.
- A missing, symlinked or invalid agent manifest fails closed with exit `78` (`services-manifest`) and prints no service list. Mixing `--root` with `--config`, an unknown option, an empty or missing `--root` path, or a wrong action or extra argument exits `64`.
- With `--json`, a refusal prints one object `{"format":1,"code":N,"id":"...","text":"...","do":"..."}`. Option syntax errors may go to standard error only.
- Without `--json`, status prints the same list as `services on: NAME, ...`.

## Run an on-call agent service

```bash
core/bin/ug-run --root /opt/underground --json ask --status
```

The service name and arguments must match a declared `when: on call` service for the caller's account; the example uses an agent service. `--json` prints one object and exits with the runner code (`0` when the child ran, `124` on timeout; runner refusals use their own exit code):

```json
{"runner_exit":0,"child_exit":0,"stdout":"...","stderr":"","result":{"format":1,"program":"ug-run","state":"ok","facts":[{"name":"runner_exit","text":"0"},{"name":"child_exit","text":"0"},{"name":"timed_out","text":"false"}],"messages":[]}}
```

- A `--json` runner refusal prints the same legacy four keys plus the additive `result` envelope, with `runner_exit` set to the refusal code, `child_exit` `null`, empty `stdout`, and the reason in `stderr`. The `result` never copies raw stdout/stderr, arguments or private paths.
- `--root` reads the runtime manifests only and needs no owner settings. The caller must match the account named in the entry (`as`); other accounts are refused with `2`. Owner entries cannot be run by the agent.
- The service must be `when: on call`, enabled, and in the caller's account; every extra argument must match `allowed_args` in full. Disabled or scheduled entries, other-account entries, extra or unmatched arguments and unknown flags are refused with `2` or `64`.
- The program runs without a shell and is limited by the service's `limit`. `ug-run help exits` prints the shared exit codes; typical runner errors are `2`, `64`, `75`, `77`, `78` and `124`. The caller needs no owner settings with `--root`.
- Even an allowed argument can have real effects. Use `ug-run` only for the service and read-only query arguments the owner enabled, never as a general command runner.

## Role restrictions

| Caller | `ug-status` / `ug-log --published` | `ug-switch --root status` | `ug-run --root` | `ug-log --config` |
|---|---|---|---|---|
| Any other local user | allowed when the public file is readable | refused (`2`) | refused (`2`) | refused (`2`) |
| Agent account | allowed | allowed, agent manifest only | enabled on-call agent services only | own agent log only |
| Owner account | allowed | refused (`2`); use `--config` | enabled on-call owner services only | owner log |

- The owner remains the only account that can switch a service on or off. The agent never runs a root command, and a public read grants no permission to switch or run anything. `ug-run --root` executes a program in the service account, so the account role and `allowed_args` checks are the limit, not a suggestion.

## Caveats

- `run`, `log` and `events` still describe only the latest sync; a message that stays active produces no repeat event. Durable replay reads the bounded `event_history` retained with the published status, and restarts seed it from that status when state is lost. History is bounded by age and size, so a slow reader can fall behind the retained window; replay then exits `78` with a structured resync message asking the client to reload the snapshot and resume after its `event_cursor`. Lost or trimmed history is explicit, never silently invented. This is a read-only change summary, not a queue, delivery record or retryable alert stream; poll after each sync. Durable notification is the separate, optional owner `alert` command; Automation does not consume public events.
- `log` carries one fixed summary line, not the full log. The full log stays in the owner or account log files and is not readable by a public client. The `time` of the log row equals the status `last_run`; each event row keeps its own sync time.
- A snapshot can be stale; `ug-status` reports the `stale` message from `stale_after` without rewriting the file or redelivering events, so the public records still belong to the last published sync.
- Public `ug-status` and `ug-log --published` errors are written to standard error with exit codes only; scripts should check exit status rather than parse an error object. The exception is the strict stream/cursor resync exit (`78`), where `ug-log --published` writes exactly one fixed safe JSON line to stderr and nothing to stdout; its payload carries no event text, IDs, paths or status/request/user data as documented above. Other public errors keep the existing behavior.

## Optional Automation and alerts

- The owner settings may declare an optional `alert` argv command. Public status, log and events exist without it; alert delivery keeps message text and advice and retries a queue with the same `event_id` and payload, while public events carry no text and are not queued or retried. Receivers must deduplicate repeated `event_id` deliveries or be idempotent for the same installation, problem occurrence and event kind, suppress old replayed begins after their end, and must not treat `state: ok` or a fresh status as proof of alert delivery; delivery is at least once, never exactly once.
- Automation is the optional agent workflow feature (the omp automation extension and `com.underground.agent-automation` service) that runs scheduled triggers, approvals, templates and MCP/tool steps inside an agent session. It is separate from this journey: the public commands do not require it, a chat harness, a model provider or a notification provider, and public status/log/events are not an Automation queue or workflow engine.
- The public journey is synchronous: read status and log, list enabled agent services and invoke a permitted on-call service. It does not start or schedule Automation runs and does not read Automation state.

## Host-pinned native config validators

The core has no built-in harness names or key tables. An owner can pin one generic strict checker per native config file in `host.yml` with `validators.<name>.schema`: `format` is `yaml` or `json`, and `keys` maps each allowed top-level key to its value type (`string`, `map`, `array`, `boolean`, `integer`, `any`, or a list of accepted types). The checker refuses files over 1 MiB, YAML aliases, tags and duplicate keys, duplicate JSON keys, nesting past 64 and non-string keys, runs in the same sandbox with the same timeout, and keeps exit codes `77`, `78` and `124`. A validator entry is either `schema` with optional `seconds`, or `tool`/`program`/`args` with optional `seconds`.

Example data for the three clients that previously had tables in the core:

```yaml
validators:
  omp-native:
    schema:
      format: yaml
      keys:
        advisor: any
        autoResume: any
        autolearn: map
        bash: map
        bashInterceptor: map
        browser: map
        colorBlindMode: any
        commands: map
        compaction: map
        composer: any
        contextFiles: array
        dev: any
        disabledExtensions: array
        disabledProviders: array
        display: map
        doubleEscapeAction: any
        enabledProviders: array
        env: any
        extensions: array
        github: map
        hideThinkingBlock: any
        hooks: any
        ida: any
        images: map
        inlineToolDescriptors: any
        logging: any
        marketplace: any
        mcp: map
        memories: map
        memory: map
        mnemopi: map
        model: string
        modelRole: string
        modelRoleStorage: any
        modelRoles: map
        permissions: any
        personality: any
        plan: map
        prewalk: map
        providers: any
        python: map
        retry: map
        shellCommandPrefix: any
        shellMinimizer: map
        shellPath: any
        skills: map
        spotlight: map
        startup: map
        statusLine: any
        steeringTarget: any
        stt: map
        symbolPreset: any
        task: map
        terminal: map
        theme: any
        toolInterceptor: map
        ttsr: any
        tui: map
        workspace: map
        worktree: map
  opencode-native:
    schema:
      format: json
      keys:
        $schema: string
        agent: map
        autoupdate: [boolean, string]
        command: map
        compaction: map
        debug: boolean
        default_agent: string
        disable: boolean
        disabled_providers: array
        enabled_providers: array
        experimental: map
        formatter: map
        instructions: [string, array]
        keybind: map
        keybinds: map
        lsp: map
        mcp: map
        mode: [string, map]
        model: string
        permission: map
        plugin: array
        provider: map
        server: map
        share: string
        small_model: string
        snapshot: boolean
        theme: string
        tools: map
        username: string
        watcher: map
  hermes-native:
    schema:
      format: yaml
      keys:
        _config_version: integer
        agent: map
        dashboard: map
        extensions: map
        llm: map
        logging: map
        mcp: map
        memory: map
        model: map
        platforms: map
        plugins: map
        providers: map
        security: map
        server: map
        sessions: map
        skills: map
        stt: map
        telemetry: map
        terminal: map
        tools: map
        tts: map
        voice: map
        web: map
```

## Offline client acceptance drivers

Four separate scripts run the same public client journey for one client at a time, using a fresh isolated synthetic fixture and a stand-in harness:

```bash
tests/clients/terminal
tests/clients/omp
tests/clients/opencode
tests/clients/hermes
```

Each script takes no arguments, needs no installed OMP, OpenCode or Hermes binary, no model, no network, no owner data and no live path, creates and removes its own temporary fixture, and prints one deterministic JSON proof on stdout. The exit is `0` only when every case passes. The proof records `client`, `mode: isolated-fixture-standin`, `harness: {installed:false, standin:true}`, `fixture: {isolated:true, fresh:true, deterministic:true}`, a `candidate_digest` over the public programs and libraries, `observer` facts (receiving-side receipt effect and args, refused effect, settings seen, retained state runs, private token presence and unchanged stale snapshot), `readers` summary of the API and MCP ids, fields, tools and write refusal, the per-case booleans, `passed` and fixed `limitations`.

The journey reads its placed settings and retains writable state across two client runs, reads status fault, recovery and stale snapshots, checks the public log and ordered events replay, checks strict stream resync, reads the same public primitives through the independent `ug-api` and `ug-mcp` adapters and compares their ids and fields, checks the MCP read-only tool list and refused write tool, lists enabled agent services, invokes one permitted on-call service with exactly one receiver effect, refuses a disallowed argument with no child or extra effect, probes the protected fixture path and verifies that no private token or path reaches client-visible output. Each client is its own proof; never infer one client's result from another.

These are deterministic offline fixtures with a stand-in harness, not installed-harness acceptance. Native OMP, OpenCode and Hermes config syntax and structure validation is now an isolated, owner-pinned sync check that preserves the native bytes; installed-harness acceptance, account isolation, OS walls, installed service jobs and live sync remain open, and the fixture bridge substitutes identity only for `ug-run`. The full separate evidence protocol is in the design `experiments.md` and is not claimed as run here.

This page describes the interface; it does not claim that a live installation has this version or that a proof has run.
