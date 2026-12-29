# Messages: status, alerts, log and secret check

`ug-sync` calls one `UG::Messages` object during every real run. It publishes the status file, sends begin and end alerts, writes the log and checks the secret files. The three commands are `ug-status`, `ug-log` and `ug-secret`.

## Settings

The owner settings file (`host.yml`, mode 0600) has these fields for this block:

| Field | Meaning | Default |
|---|---|---|
| `every` | seconds between sync runs; stale time is 3 times this, at least 30 seconds | `60` |
| `log_days` | days of log lines to keep | `30` |
| `alert` | optional argv list of strings; the program runs directly, without a shell, and its first entry must be an absolute path | none |
| `secrets` | optional map from a plain name to an absolute secret file path; values are never put in the settings | none |
| `secret_grants` | optional map from an opaque key name to `{file, audience, access, operations, expires_at}`; host-only policy for readable `key:<name>` placements and mediated owner actions, checked for safe closed files but never exposed in config or output | none |

The owner data folder is `<account.folder>/owner` (mode 0700). It holds `messages.json` (active messages with their occurrence IDs and begin cursors, pending alert events with their event IDs and cursors, the run counter, the public stream identity `stream_id`, the event cursor and the retained public event history) and `log.jsonl`. The published status file is `/Users/Shared/underground-status/underground.json` (folder mode 0755, file mode 0644), replaced atomically; new snapshots publish `run`, `log`, `events`, `event_history`, `event_cursor` and `stream_id` alongside the existing format-1 fields.

## Published status

When the source is unreachable, `failed source attempts` counts failed fetches across restarts. `source next action` gives the current repair step. The first successful delivery reports `source recovery time` in seconds from the first observed failure. This is not the time the network was down.

`UG::Messages#record(commit:, result:, error:)` returns and publishes a format-1 status:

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
  "last_run": "2027-01-04T20:00:00Z",
  "stale_after": "2027-01-04T20:03:00Z",
  "event_cursor": 2,
  "stream_id": "7d4e9a2b-1c3f-4e5a-9b6c-8d0e1f2a3b4c"
}
```

- `state` is `attention` when `messages` is not empty, otherwise `ok`.
- `commit` replaces the `delivered commit` fact; a nil commit keeps the previous one.
- `result` is a map that may hold `placed`, `moved`, `held` arrays, an `unpushed` boolean and a `tool_problems` array (`id`, `text`, `do`; currently `wish-missing`). Non-empty `moved` or `held` add messages with counts only (no file names or relative paths), `unpushed: true` adds a message (`unpushed`), and each makes the state `attention`. A non-empty `held` array also adds a `held back` fact with the count only.
- `result['services']` from the service runner adds one fact per service (`service <name>`, text `off`, `on (...)`, `held: needs ...` or `error: ...`), a `services held` fact and `service-held` message when a required tool is missing, and one message per problem (`service:<name>`, `service-route:<name>`). These are plain text in `status` and never need a notification service.
- `error` is a `UG::Error`. Its `id`, raw `message` and optional `action` become a message. Without an action the advice is `run: ug-sync and read the log`.
- Secret check problems become messages named `secret:<name>`.
- Tool state is read from `<account.folder>/wish/tools.json` and `<account.folder>/tools/result.json`: `tools-invalid`, `tool-failed:<name>`, `wish-missing`, `tools-refused` and `tools-late` become messages, and every result tool with exit 0 adds the fact `tool <name>` with its version. A failed entry's `tool-failed:<name>` message includes its active version, `stage`, stable `error` id and `retry` decision when present, and uses its `action` as the next step; malformed result fields are ignored as data. See [tools](tools.md).
- Recovery metadata at `<account.folder>/recovery.json` adds the fact `recovery <name>` for each tool with stage/pending, accepted, held, cleanup pending or blocked details when the plain protected metadata file is readable; invalid or unsafe metadata adds no fact.
- `since` stays at the first time a message id appeared while that message stays active.
- `occurrence_id` is a UUID assigned once when a problem id becomes active, even when no alert is configured. It stays the same while that problem remains active, including in `messages.json` and when the active state is seeded from the published status after the state file is missing or corrupt. A problem that ends and later starts again gets a new `occurrence_id`.
- Active problems saved before `occurrence_id` existed acquire one on the next `record`; there is no retroactive link to alerts sent earlier.
- `last_run`, `stale_after`, `event_cursor`, `event_history` and `stream_id` are added fields; existing format-1 fields keep their names.
- `event_cursor` is an integer that starts at `0` for fresh state and advances by one for each message begin and each message end, even when `alert` is not configured. Repeating an active message in a later run and retrying a queued alert leave it unchanged. A status file from an older version without `event_cursor` reads as `null`.
- `event_history` is the retained ordered public event history, also stored in `messages.json` and published with the status. Each public event in `events` and `event_history` carries its integer `cursor` sequence number. The history is pruned by age using `log_days` and bounded to 128 KiB, so it may begin after cursor `1`; when non-empty its last cursor equals `event_cursor`. If `messages.json` is missing or corrupt, a valid history and cursor are seeded from the previously published status. If no published history is available, continuity is lost and later replay refuses cursors before the retained window instead of inventing events.
- Public events with an `occurrence_id` must pair one begin and one end per occurrence: a repeated begin, a begin after that occurrence ended, a mismatched end, or an occurrence reused by another problem id is refused as an invalid event history. Active status messages with `occurrence_id` are cross-checked against the event stream: every active problem must have a matching unended begin in `event_history`, otherwise readers exit `78` with `missing occurrence` and `run ug-sync`. Older snapshots without an event stream keep their existing readers.
- `stream_id` is an opaque UUID v4 public stream identity, created with `SecureRandom.uuid` and stored in `messages.json` with the event cursor and history. New status snapshots publish it at the top level alongside `event_cursor` and `event_history`. It stays stable across records and runs. When state is missing or corrupt, a valid `stream_id` from the previously published status seeds it; otherwise a fresh UUID is created. A valid state file missing or holding an invalid `stream_id` is not corrupt: its active messages, pending alerts, cursor and history are kept, and it uses the valid published `stream_id` or a fresh UUID. Older snapshots may omit `stream_id`.
- Public terminal records `run` (decimal string), `log` (the one-line sync summary), `events` (that sync's message transitions, no text, with `cursor` on new snapshots) and `event_history` (retained ordered events with `cursor`) are added fields; older snapshots may omit them. See [clients](clients.md).

- `ug-status [--json] [--published PATH]` needs no settings file. It reads the published status (default `/Users/Shared/underground-status/underground.json`) and exits `0` for `ok`, `1` for `attention`, and `78` when the file is missing, a symlink, too large, not valid format-1 JSON, or holds malformed public events or a missing active occurrence. If `stale_after` is in the past, `ug-status` adds the message `stale` ("the last sync is too old") without `occurrence_id` and reports `attention` without rewriting the published file. The reader-added message has no IDs and never triggers an alert. Plain output is unchanged; `--json` includes `run`, `log`, `events`, `event_history` and `stream_id` when the published snapshot has them. See [clients](clients.md).

`ug-status` adds these read-time fields to the status it reads; they are not stored in the published file:

- `age_seconds`: whole seconds since `last_run`, rounded down, or `null` when `last_run` is missing, invalid or in the future.
- `stale`: `true` when the current time is strictly after `stale_after`, `false` when the deadline is valid and not past, or `null` when `stale_after` is missing or invalid.

Plain output adds `  age: 12s` or `  age: unknown`, `  stale: yes`, `  stale: no` or `  stale: unknown`, and `  event cursor: 2` or `  event cursor: unknown`. Unknown values are shown when the field is `null`. Existing exit codes and stale-message behavior are unchanged.

## Alerts

When `alert` is configured, `record` sends one JSON object per message change on the command's standard input (one line, then end of input). This example shows `begin` and `end` for one occurrence:

```json
{"format":1,"program":"underground","event":"begin","cursor":2,"id":"fetch-failed","text":"the server did not answer","do":"check network and address, then retry","since":"2027-01-04T20:00:00Z","occurrence_id":"3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90","event_id":"9a7e6c52-1b84-4f30-b2d7-5c8e0a1f3b64"}
{"format":1,"program":"underground","event":"end","cursor":3,"id":"fetch-failed","text":"the server did not answer","do":"check network and address, then retry","since":"2027-01-04T20:00:00Z","occurrence_id":"3f2c1a4e-7b5d-4c9e-8a10-2d6f4b8c1e90","event_id":"c41d2b70-6f93-4a15-9e2c-0b7d8a3e5f19"}
```

- `event` is `begin` when a message id starts and `end` when it ends. Events are stored per message id, so each begin and each end is queued once.
- `begin` and `end` for the same active problem share its `occurrence_id`. Each event has its own `event_id` UUID, assigned when the event is queued.
- `cursor` is the integer event-cursor sequence number for that begin or end and stays the same when the queued event is retried. A pending event queued by an older version may have no `cursor` and is delivered without that field.
- The command runs as an argv list (no shell), its output is discarded and it has a 10-second time limit.
- An event is acknowledged only when the command exits `0`. A failed command or a timeout leaves that event at the front of the queue; the next run retries it with the same `event_id` and identical JSON, including across a restart. Later events wait behind it, so delivery is at least once, not exactly once. A receiver must deduplicate by `event_id` (or be idempotent for the same problem occurrence and event kind) and suppress a replayed old begin after its end; a side effect before an uncertain acknowledgement can therefore occur once, and `state: ok` or an unexpired status is never proof that an alert was delivered.
- Events wait in `messages.json` in order, and a recovered run still publishes `ok` while an end event waits.
- Queued events saved before IDs existed stay unchanged and are sent without `occurrence_id` or `event_id`; they are not given IDs retroactively.
- While any secret check problem exists, the alert command does not run and all events stay queued; once every secret passes, the queued events are delivered in their order. Holding is logged as a warning.
- Text, advice and alert payloads are checked for secret patterns, configured secret paths, the account folder and its `owner` and `secrets` folders, the configured source URL and absolute private paths; matches (including paths under those folders) become `[removed]`. A failed alert never stops the status or log write.

## Log

`<data>/log.jsonl` holds one format-1 object per line:

```json
{"format":1,"time":"2027-01-04T20:01:12Z","level":"error","run":"118","block":"sync","text":"the server did not answer"}
```

`level` is `info`, `warning` or `error`. `block` is `sync`, `alert` or `messages`. Each `record` call uses the next run number. The log keeps lines from the last `log_days` days; older or malformed first lines cause a filtered rewrite, otherwise new lines are appended. The file is mode 0600 and contains no secret values or private paths.

`ug-log --config PATH [NAME] [--last N] [--run ID] [--follow] [--json]`

- As `account.owner` it reads `<account.folder>/owner/log.jsonl`. As `account.name` (the agent) it reads only its own log at `<agent home>/.local/state/underground/log.jsonl`; the agent passes `--config <account.folder>/config/services-agent.json` because the owner settings file is closed to it. The agent log must be a plain agent-owned file mode `0600` in the agent-owned state folder; a link or a file with group/other bits is refused with `78`. Any other user is refused with `2`.
- `NAME` keeps lines whose `block` equals that name. `--last N` keeps the newest N matching lines (default 50). `--run ID` keeps one run.
- `--json` prints the stored objects; plain output is `time level block [run N] text`.
- `--follow` prints the selected lines and then waits for new lines, including after the log file is replaced. For the agent log it ignores a path that is not a plain agent-owned file.
- Exit codes: `0` done, `2` refused (not the owner, or neither owner nor agent), `64` usage, `78` settings, `70` crashed.

- `ug-log --published PATH --json [--events] [--stream ID] [--cursor N | --all]` reads only the published status for a terminal client; see [clients](clients.md). It supports `--run`, `--last` and the block name `sync` for the public log, refuses `--config` or `--follow` mixed with `--published` (`64`), requires `--json` and no block name for `--events`, and exits `64` for an invalid cursor or option conflict. `--stream` and `--stream-id`, with a separate `ID` value or `=ID`, require `--events` and a non-empty value; a missing/empty value or `--stream` without `--events` exits `64`. When supplied, `--stream` must equal the snapshot `stream_id`; a missing or invalid snapshot identity or a mismatch exits `78` with empty stdout and a structured resync message. Without `--stream`, older snapshots without `stream_id` still read and replay by cursor as before. Without `--cursor` or `--all`, `--events` prints the latest sync's transitions; `--cursor N` replays retained history strictly after cursor `N` (`0` is full retained history), and `--all` replays all retained history only when it begins at cursor `1`. Replay validates every public event record, cursor sequence, occurrence pairing, snapshot cursor and history tail, and exits `78` when status or requested public records are missing, malformed (including a replayed old begin, unknown kind or extra field), incomplete, ahead or expired; active status problems must match an unended begin in the event stream or the reader exits `78` with `missing occurrence`. Strict stream and cursor failures (stream mismatch, future cursor, expired cursor, out-of-retention cursor, or `--all` history not starting at cursor `1`) exit `78` with empty stdout and one fixed JSON resync line on stderr; other public errors keep existing behavior. See [clients](clients.md) for the resync payload.

## Secret check

`UG::Messages.check_secrets(config)` returns safe message maps (`id`, `text`, `do`) for every configured secret and every `secret_grants` entry with a resolved file; an empty array means all good. Grant paths are resolved from the grant `file` or `key_dir/<name>`; readable, mediated and `owner_only` grants are all checked as closed owner files. For each secret file it checks, without ever opening the file:

- the file exists and is a plain file, not a link, folder or special file;
- it belongs to `account.owner`;
- its mode has no group or other bits;
- its size is not zero;
- its macOS access list has no `allow` entry;
- its folder is a plain folder, belongs to the owner, has no group or other bits, and no `allow` access list entry.

- A file that is too open is reported, not repaired: the advice is to make a new value in a closed file, because the value may already have been read. Output never contains a secret value or a private path; secret problems enter the published status as `secret:<name>`, fire begin and end alerts like other messages (held while any secret is bad), and are logged only when they begin or end.

- `ug-secret check --config PATH [--json]` runs as `account.owner` (exit `2` otherwise), prints each name, problem and repair step, and exits `0` when all secrets and grants pass, `1` when any fails, `64` for usage and `78` for bad settings (including an invalid `secret_grants` declaration or secret grant state). Grant paths and values never appear in output, status, logs or alerts. `ug-secret broker --config PATH --grant NAME --operation OP [--json]` runs one host-permitted mediated operation as the owner and returns only its bounded, secret-free result (`77` for `operation not allowed`, `blanket proxy refused` or `grant revoked`). `ug-secret grant --config PATH NAME` and `ug-secret revoke --config PATH NAME` record explicit owner grant state in `<data>/secret-state.json`; revocation also removes the delivered store key so revoked access fails closed and stays revoked across config updates and rollback. `UG::Messages.read_status(path)` is the status reader used by `ug-status`. All commands accept `help exits` to print the shared exit-code table.
- Agent service lines are written by `ug-run` to the agent-owned log; `ug-log --config <account.folder>/config/services-agent.json <service>` shows them without giving the agent access to the owner log.
