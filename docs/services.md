# Services: list, runner, ug-run and ug-switch

`services.yml` in the config repo declares background services. The sync validates the whole file before it switches `current`, copies the closed owner-only files and writes the service manifest. A declared service is **off by default**. Only the owner changes that with `ug-switch`; nothing in `services.yml` can turn a service on.

## services.yml

```yaml
format: 1
services:
  - name: ask
    run: ["store:bin/ask", --config, "store:ask.yml"]
    as: agent
    when: on call
    allowed_args: ["--status", "--job", "[a-z0-9][a-z0-9-]{0,39}"]
    limit: 30m
  - name: report
    run: ["tool:report/bin/report", --config, "store:report.yml"]
    as: agent
    when: every 3600s
    missed: coalesce
    requires_tool: report@2.1.0
    route: /report
    upstream: 127.0.0.1:8123
  - name: backup
    run: ["source:owner/backup.sh", --config, "source:owner/backup.yml"]
    as: owner
    when: at 20:00
    missed: skip
    limit: 4h
```

The top level is a map with optional `format: 1` and `services` (at most 200). Unknown fields, wrong types or duplicate names stop the sync with `78` (`services-invalid`) before anything switches.

| Field | Rule |
|---|---|
| `name` | Required, `^[a-z0-9][a-z0-9._-]{0,63}$`, unique after case folding. The launchd label is `underground.svc.<name>`. |
| `run` | Required argv list (1 to 101 strings, at most 500 characters each, no control characters). The first token is the program, the rest are its fixed arguments. |
| `as` | `agent` (default) or `owner`. |
| `when` | Required: `always` (KeepAlive), `every <N>s` (1 to 86400), `at HH:MM` (local time), or `on call` (only `ug-run` starts it). |
| `missed` | Optional for `every` and `at` only: `skip` (default) or `coalesce`. After downtime, the runner reconciles due slots against durable state. `skip` records the missed slots and starts no catch-up run; `coalesce` records them and runs the service once for all of them. Status exposes `missed`, `missed_total`, `missed_policy` and `next_run`. |
| `requires_tool` | Optional `<name>@<version>` or `<name>` bound to `tools.yml`. An enabled service whose required version is not installed is held back; its previous launcher and arguments stay active until the version is installed. |
| `route` | Optional URL subpath such as `/report` (no trailing slash, no `.` or `..` segment, unique). It needs `upstream`. |
| `upstream` | Required with `route`: a loopback port (`8080`, `127.0.0.1:8080`, `localhost:8080`) or `unix:/absolute/path`. Other hosts are refused. |
| `allowed_args` | For `when: on call` only: up to 50 regular expressions. Each extra argument must match one expression in full, regardless of position. In the example, job names must start with a letter or digit so an unknown flag cannot match a name. |
| `limit` | `none` or `<N>s|m|h` (at most 7 days). Default `none` for `always`, `30m` otherwise. The `ug-run` wrapper enforces it and returns `124` on timeout. |
| `env` | Optional map of at most 100 short environment variables (`[A-Za-z_][A-Za-z0-9_]*` names, printable values up to 500 characters). Code-loading variables are checked at launch like native settings; an untrusted code search path is refused with `77` (`untrusted code search path`, action `remove the untrusted code search path`). |
| `secret_env` | Optional map of at most 100 environment variables to opaque host secret grant key names; see below. |
| `sandbox` | For `as: agent` only. Default `true`. `false` runs the service plainly as the agent account; see below. |

### Owner services and the key agent

launchd starts owner services without the key agent of the login session, and the address of that agent changes at every restart. `ug-run` gives an `as: owner` service `SSH_AUTH_SOCK` for that agent (see [links](links.md)), unless the service sets it in `env`. So a service can log in with a key that has a passphrase, while the agent holds the key. After a restart the agent is empty until the sync loads the key again (see below). An agent service never gets it.

While any service is declared, each sync checks every `account.login_keys` key: if its private key has a passphrase and the agent does not hold it, the sync first asks macOS to load it again from the keychain (`ssh-add --apple-load-keychain`), so after a restart the agent is full again within a minute of the login. Only if that fails does the status show a `login-key` message. The passphrase gets into the keychain once with `ssh-add --apple-use-keychain <key>`. A key without a passphrase needs no agent.

### Agent service sandbox

The separate account is the wall: an agent service cannot open the owner's home, and the firewall rules for incoming connections apply to it. Inside that account there are two kinds of service:

- **Narrow tools (default):** the service runs under Seatbelt. It can read what the account can read and use the network. It can write only in the home of the account and in the private temp and cache folders that macOS gives the account. The shared `/tmp`, the config store and the installed releases stay closed.
- **General job runners (`sandbox: false`):** a scheduler that starts a browser, `omp` or other programs runs plainly as the account. Status shows `without the sandbox`.

The sandbox protects against mistakes of a tool. It is not a wall against a hostile one: a program that can write in the home can, for example, install a job there. Whoever can push to the config repo selects the code and this choice.

A program with write access to the home can also damage the job files and the saved state of Underground there, and so make `ug-switch off` fail. The owner can always stop a service with administrator rights, which the account cannot block:

```bash
sudo launchctl disable "user/$(id -u underground)/underground.svc.<name>"
sudo launchctl bootout "user/$(id -u underground)/underground.svc.<name>"
```

### Service secrets

`secret_env` maps environment variable names to opaque keys in the host `secret_grants` map, for
example `secret_env: {API_TOKEN: api-token}`. Each key must be a readable grant for the account or
the literal audience `agent`; undeclared, revoked, expired, mediated, owner_only and other-audience
grants are refused at sync (`77`/`78`, message prefixed `services.yml:`). The sync prepares the key
in `<folder>/config/keys/<name>` with the agent read ACL, and `ug-run` reads the key bytes into the
named environment variables before the child starts, without the trailing newline. The key is
removed when the declaration or grant goes away. A missing or empty key refuses the start with `78`;
an open, symlinked or unsafe key or key folder refuses it with `77`. Secret values never enter
manifests, logs, status or error text.

### Missed scheduled runs

For `every` and `at`, `ug-run --job` keeps `next_run`, `missed`, `missed_total`, `missed_policy` and the normalized schedule signature in the service state file. When an invocation finds due slots that passed while the host was off, `skip` advances `next_run`, increments `missed_total`, logs the skipped count and exits `0` without starting the program or changing `runs`. `coalesce` advances `next_run`, records the missed count, logs it and executes the program exactly once for that reconciliation; `runs` increases by one, not by the missed slot count. A missed run never invents hidden catch-up work, and a later login does not replay it because the job is already loaded under its single launchd label. An invocation before `next_run` beyond the short scheduling grace (30 seconds for `every`, bounded by a quarter interval) is refused quietly with exit `0`, no child and no state change; a calendar `at` action is never advanced early. An on-time `every` tick within grace still runs. For `at` with no recorded due slot for the current schedule, an invocation inside its scheduled `HH:MM` minute runs once with `missed: 0` and advances to the next calendar occurrence; an invocation outside that minute records no miss, starts nothing under either `skip` or `coalesce`, keeps `missed_total`, and sets `next_run` to the next future calendar time. A normal on-time run records `missed: 0`. When the declared schedule changes, the old `next_run` is ignored and the new schedule starts with this first-invocation rule. For `at`, slots follow local calendar time at `HH:MM` using calendar dates, including DST transitions.

`at` plists set `RunAtLoad`, so a reboot or login reload invokes `ug-run --job` and reconciles missed slots against the kept schedule state before the next calendar minute; an explicit switch off clears the schedule baseline so re-enabling starts cleanly. `every` slots are compared at whole-second granularity, so a launchd trigger with a fractional-second phase is treated as on time rather than as a missed or early slot.

### Run tokens

A `run` token is one of:

- `store:<relative path>`: a read-only file placed in the protected store (`<folder>/config/<commit>/<path>`). The program is the first token; `--config` must be followed by a `store:` file.
- `tool:<name>/<relative path>`: an installed tool through `<folder>/tools/<name>/current/<path>`. A `tool:` program must include `--config` followed by a `store:` file.
- `source:<relative path>`: only with `as: owner` and only inside an `owner_only` item of `places.yml`. It points to the closed owner commit copy (`<folder>/owner/commits/<commit>/<path>`, mode `0700` on every folder and `0400`/`0500` on files, verified before the commit copy becomes visible).
- Any other argument is passed literally. Programs run directly without a shell.

## Default off and `ug-switch`

The owner enables one service at a time with an explicit action:

```bash
core/bin/ug-switch --config ~/.config/underground/host.yml status
core/bin/ug-switch --config ~/.config/underground/host.yml on report
core/bin/ug-switch --config ~/.config/underground/host.yml off report
```

To move one service from the old installation to the new account, name the old launchd job, its plist and the proof files:

```bash
migrate/ug-migrate handover --config ~/.config/underground/host.yml \
  --old system/com.underground.mac-ci \
  --old-plist /Library/LaunchDaemons/com.underground.mac-ci.plist \
  --resource /var/lib/underground/mac-ci.lock \
  --receipt /var/lib/underground/receiver.jsonl --move-id mac-ci-1 \
  --wait 90 on mac-ci
```

`ug-switch` keeps the normal `on`/`off`/`status` path and `--receipt PATH --move-id ID`; `--old`, `--old-plist` and `--resource` belong only to `migrate/ug-migrate handover`, which runs as the owner from a checkout whose core matches the installed runtime.

`--wait` defaults to 60 seconds.

`ug-switch --root ROOT --json status` is the read-only agent view for terminal clients: it needs no settings file, reads only `<root>/config/services-agent.json`, and prints the format-1 `scope: agent` result with sorted enabled agent service names. With `--root`, `on` and `off` are refused; only the named agent account may run it. See [clients](clients.md).

The handover `--old` option takes a `system/label`, `gui/uid/label` or `user/uid/label` and requires a protected plist with that exact label. System jobs need a root-owned plist under `/Library/LaunchDaemons` with safe parent folders, and use `/usr/bin/sudo /bin/launchctl` for inspection and changes. Apple's `/System/Library/LaunchDaemons` is refused. A system target whose command output does not show a known running or idle state is refused as unreadable. An `on call` service has no launchd job, so it refuses `--old` in either direction (exit `2`).

Every move requires `--resource PATH`, naming an existing plain resource file that must be exclusively available after the predecessor stops. A missing option or unreadable file is refused (exit `77`, `resource state could not be read`) before any job changes. A file still locked by a descendant blocks the replacement (exit `75`, `resource still held`) and no new service starts. The check applies in both directions: `on` checks after the old job stops, `off` checks after the new job stops before the old job starts, and a rollback checks again after stopping the replacement before restoring the other job. If the resource is held or unreadable then, rollback fails with `1` (`switch-rollback`) and neither job is restored while the resource may still be in use.

Every move also requires `--receipt PATH --move-id ID` for one fresh receiver marker in an `always`, `every` or `at` transition in either direction. Missing options are refused with `78` (`switch-settings`) before any job changes; a missing or unreadable receipt file is refused with `77` (`switch-receipt`). The existing JSONL receipt file is snapshotted before each target service starts: before the new service in `on`, before the old service in `off`, and again before a rollback restores the new or old service. Only one appended line with matching `service` and `move_id` counts for each phase. A missing or stale marker, a duplicate or a line for another service or move rejects the handover; the restored service must also prove a fresh matching result in rollback and reverse restore, or the switch fails rollback (`1`, `switch-rollback`). A primary timeout returns `124` with `did not prove`; receipt errors return `1`; the action says to check the receiver. A switch without `--old` keeps the existing launchd proof and accepts the receipt options only when both are given. A receipt file that already holds more than one matching record for a move is refused before any job changes (`switch-receipt`, exit `1`). If a rollback outcome could not be verified, reusing that move id for the next move is refused with `switch-unverified` (exit `76`) until the service is repaired and a new move id is used.

`on` refuses a service that is already on. It waits for a running one-shot old job to finish, disables the old job across restarts, unloads it and verifies absence before enabling the new job. An unknown launchd state is not proof of absence. Held services and failed routes fail the switch.

Before `on` stops an old job, it checks the delivered route upstream. A declared route with a missing or malformed upstream, a malformed route, or an upstream whose normalized loopback target equals the configured `proxy_port` is refused with exit `77`, error id `switch-upstream`, and a message naming the upstream. With `proxy_port` configured and a valid declared route, after launchd activates the new job (or the runtime manifest enables an `on call` service) and before any Serve change, `on` tries a one-second connection to the normalized upstream: TCP loopback `127.0.0.1:<port>` or `unix:/absolute/path`. A Unix path counts only when the final path is itself a socket, not a symlink. If the connection fails, Serve is not changed, the new service is rolled back to off, and the old job is restored when `--old` was used and the new service is confirmed stopped. The command exits `77` with id `switch-upstream` and a message containing `upstream`. A rollback that cannot be confirmed or completed exits `1` with id `switch-rollback` instead; check both jobs and the route by hand before retrying. After starting or fixing the listener, or replacing a symlinked Unix path with a real socket, run `on` again.

This check applies only to `ug-switch on`. Ordinary `ug-sync` and `ug-switch off` do not probe the upstream. For a valid declaration, a service with no route keeps its previous behavior, and without `proxy_port` the probe is skipped; a route without `proxy_port` still fails as `switch-failed` (exit `1`). The probe is only an availability check: a successful connection does not prove that the listener belongs to the declared service, is the intended process, is healthy, or authenticates clients, and it can disappear or change after the check.

`always` must be running. `every` must be loaded and complete a new successful run. `at` must be loaded; with `--old` it must also complete a new successful run at the scheduled time. Set `--wait` long enough for this. A new run must end after the switch starts and increase the recorded count. `on call` needs an enabled manifest with a command.

A failure or interruption triggers rollback. The old job is restored only after the new job and route are confirmed off, the resource is proven free, and the restored old job proves a fresh matching receipt. If shutdown, resource release or the restored result cannot be confirmed the command reports `switch-rollback` (exit `1`) rather than risk a duplicate or claim a restored result. If `SIGINT`, `SIGTERM` or `SIGHUP` arrives after the replacement starts and before a fresh result, a successful rollback exits `1` with `switch-interrupted` and action `rolled back`. The switch preserves the old job's disabled setting. If it cannot read that setting, it refuses the move.

- `off` refuses a service that is already off. It waits for a one-shot periodic job to become idle, but an `always` service is unloaded directly. It withdraws the Serve route first, then switches the service off, verifies with live launchd that the job is not loaded and with applied state that no route for the service remains, and starts the old job again when `--old` and `--old-plist` are given. For a move, the restored old job must also append one fresh matching receipt, and the old job's resource lock must be free before it starts. If the route cannot be withdrawn first or the new job cannot be unloaded, the new job stays up and the switch restores only the enabled state and any withdrawn route, without demanding a fresh receipt or resource proof because the new job never stopped. After the new job has stopped, a failed old start, a missing restored receipt, or a resource still held stops the old job, proves the resource free, restores the new job and its route, and requires the restored new service to deliver its own fresh receipt; the route is restored only after the job is loaded. It verifies the new service is loaded and routed; a rollback that cannot be confirmed ends with `switch-rollback`.

The owner controls `<folder>/owner/services.state.json` (`0600`). Removing a name or changing its account turns it off. Adding the same name later does not turn it back on.

## Start, reconcile and stop

Sync reports an unfinished action for either account, including an on-call service. While the runner holds the service lock, its completion is `in progress`. If the lock is free but the action still has no confirmed result, completion is `pending`. Consult the receiver before you retry.

### Verify recovery before relying on remote access

A system job for sync does not install a remote terminal or prove that it works. Check each required boot registration separately. On an isolated test Mac, record disk unlock separately from desktop login. Use an outside client to send a new authenticated command before any login. Compare the response and the receiver's record for that command. Repeat after each approved interruption, then check for duplicate work after login.

Use `tests/proof-drivers/c09-restart-recovery.bash --help` for remote client evidence and `tests/proof-drivers/c09-restart-driver.bash --help` for sync, tools and services. These commands describe how to check recordings. They do not collect them or restart the Mac. A successful check of synthetic data is not proof of recovery on the installed system.

An `always` job reloads when its command, delivered commit or selected tool version changes. A held job keeps its previous command and the store files it uses. The switch checks that the running wrapper has started its child, not just that launchd has assigned a process ID.

A successful `bootout` can return before the job stops. For removal or replacement, the runner waits up to three seconds for launchd to confirm that the job is gone. When moving an old job with `--old`, the switch uses `--wait` for this check. A timeout or unreadable state stops the change.

The owner-side sync reconciles services after it switches `current`:

- Owner services (`as: owner`): plists under `<owner home>/Library/LaunchAgents/underground.svc.<name>.plist`, loaded in `user/<owner uid>` with `LimitLoadToSessionType Background` (the domain available to a headless account).
- Agent services (`as: agent`): the owner sends the desired schedules to `<folder>/bin/ug-service` over the pinned owner SSH connection, like `ug-link`. The receiver runs as the agent account, validates the request and the walls, writes plists only under `/Users/<agent>/Library/LaunchAgents/underground.svc.*.plist`, and loads them in `user/<agent uid>`. It never runs a declared program. The agent never runs a root command.
- A removed or switched-off service is unloaded and its plist is removed only after `bootout`, a `launchctl print` that proves the job is not loaded, and `disable` succeed. A failure keeps the plist and the previous job in the applied state, reports a `service:<name>` problem, and is retried on the next sync; an unreachable agent receiver during removal is reported the same way and keeps the previous agent job for retry. Only files with the `underground.svc.` prefix are touched.
- A managed job must keep separate ownership from an agent-created job. A plist under the `underground.svc.*` namespace is treated as managed only when it has the managed label, `Background` session type, home working directory and `/usr/bin/ruby <root>/bin/ug-run --job <name> --root <root>` arguments; a loaded job must also have no foreign `path`/`program` from `launchctl print` and must have a managed plist. If an agent-created plist or loaded job shares a managed label, reconcile refuses before `bootout`, `bootstrap`, `disable` or unlink with exit `77`, message `job ownership shared`, action `separate managed and agent jobs`; the foreign job and plist stay unchanged. Agent jobs with other labels are untouched.
- Owner sync checks `tailscale serve status --json` before and after each change. It refuses a port with handlers it does not manage, even if the path and upstream match. If someone changes an upstream, sync reports `service-route:<name>` instead of replacing or removing that handler. Sync uses `--set-path` for both setup and removal. Other services can share the port on separate managed paths.
- If a foreign handler appears between the pre-write status check and the route write, the post-write check refuses the route, removes only the path it just wrote, preserves the foreign handler, rolls the service back, and reports `other serve handlers` with action `fix the route` (exit `1`).
- Owner service problem status is read only from the configured owner account's launchd domain when the sync runs as that owner uid. A plain owner-held saved state file is validated (owner-owned, not writable by group or others, format 1, matching service name) before its fields are merged, and malformed native `launchctl print` output is treated as unreadable status instead of a healthy job. Unsafe or malformed status reports `service:<name>` and is never reported as healthy.
- Without `proxy_port`, sync removes previous managed routes and reports each enabled route that needs a port. A failed start does not open a route. A held job keeps its previous route. If removal cannot be confirmed, sync keeps the record for retry.
- Route withdrawal happens before job teardown in sync, `ug-switch off`, reverse handover and rollback: a removed, changed or replaced route is confirmed off before the old job is unloaded. If that withdrawal cannot be confirmed, sync leaves the job running and keeps the applied record for retry. New routes are set only after the replacement job is loaded and any `ug-switch on` upstream check passes. A reverse rollback restores its route only after the restored job is loaded, and records it once without a stale old entry.

 Every launchd job runs `/usr/bin/ruby <folder>/bin/ug-run --job <name> --root <folder>`. The wrapper reads the protected runtime manifest, checks the guard (`UG::Guard#check_start!`) before it starts the program, enforces `limit`, writes its stdout/stderr to `<account home>/.local/state/underground/services/<name>.log`, and keeps a small state file with exit code, run count, timeout, consecutive failures, attempts, pending-effect state and schedule fields. The wrapper takes an exclusive non-blocking lock at `<account home>/.local/state/underground/services/<name>.lock` for the whole child execution, so a second start of the same service is refused with `75` (`service-busy`, `service <name> is busy: already running`) instead of starting a second child or repeating a receiver effect. For an agent service, before starting the program `ug-run` verifies the declared tool `state`, `cache` and `writes` layout from the services manifest with `UG::Places::Writable` in the account home against the protected roots, and refuses an unsafe or redirected layout with exit `77` and a safe error; owner services skip this agent-home layout check. Unless the service sets `sandbox: false`, agent services then start through `/usr/bin/sandbox-exec` with a Seatbelt profile that allows the network and permits writes only in the agent home, its private temp and cache folders and `/dev/null` (see [Agent service sandbox](#agent-service-sandbox)); a missing or unsafe sandbox tool is refused with exit `77` (`service-confinement`) before any child starts. Declared roots also redirect the child environment: the first sorted `state` root becomes `HOME`, the first sorted `cache` root becomes `XDG_CACHE_HOME`, and `TMPDIR` and `TMP` use the first cache root or else the first state root. With no matching declaration, `HOME` remains the account home and `TMPDIR` is the private temp folder of the account, unless the service sets it in `env`. Owner services keep their existing environment and are not confined.

Use a dedicated HTTPS port for these routes. Do not edit that port with another client while sync is running. The owner account needs access to Tailscale Serve. A route can make its upstream available to other users on the tailnet.

## `ug-run`

```bash
core/bin/ug-run --root /opt/underground ask --status
core/bin/ug-run --root /opt/underground --json ask --status
core/bin/ug-run --root /opt/underground --reconcile ask
```

 - Runs only `when: on call` entries, only for the account named in `as`, only while the service is enabled, and only with arguments matching `allowed_args`. Owner entries are refused when the caller is the agent (`refused`, `2`).
- `--job NAME` runs a scheduled or always service for the matching account only while enabled. `--reconcile NAME` reconciles an uncertain pending side-effecting action for the matching account from its fixed receipt path; no path can be supplied on the command line (an unknown `--evidence` option exits `64`). Missing, malformed or mismatched receipts leave the action pending and exit `76` (`effect uncertain`); unsafe receipt ownership, ancestors, links or modes exit `77` (`service-unsafe`) and leave it pending. With `--json`, reconcile prints a small JSON object with `format`, `service`, `state` (`confirmed` or `absent`) and `runs`.
- By default prints the child's stdout and stderr and exits with the child's exit code (`0` to `255`). On a timeout it also prints `ug-run: the service exceeded its time limit; check the service log and time limit` to stderr. `--runner-code` exits with the runner code instead (`0` when the program ran).
- `--json` prints `{"runner_exit": 0, "child_exit": N, "stdout": "...", "stderr": "..."}` plus a nested `result` object (see [JSON result](#json-result)) and exits `0` when the child ran. Runner errors use `2`, `64`, `75`, `76`, `77`, `78`, `124`; `76` is the uncertain-effect refusal and `75` also covers a busy service or retry backoff.
- `--config PATH` reads the owner settings; `--root PATH` is the installation folder and is what plists pass. A terminal client uses `--root` without owner settings; see [clients](clients.md).

## JSON result

`--json` keeps every existing field and adds one nested top-level `result` object on both commands:

```json
{
  "format": 1,
  "program": "ug-run",
  "state": "ok",
  "facts": [
    {"name": "runner_exit", "text": "0"},
    {"name": "child_exit", "text": "0"},
    {"name": "timed_out", "text": "false"}
  ],
  "messages": []
}
```

- `format` is `1`; `program` is `ug-run` or `ug-switch`.
- `state` is `ok` when `messages` is empty, otherwise `attention`.
- `facts` holds `{name, text}` objects and `messages` holds `{id, text, do}` objects, all strings. Message ids come only from the tables below.
- **Safety limit:** `result` carries only fixed identifiers and decimal strings (plus `unknown`, `true` and `false`). It never contains child stdout or stderr, service names, paths, settings text or error messages; those remain in the legacy fields. The result describes this command call and makes no claim about whether the live service or launchd state changed.

### `ug-run` result

The result applies to the on-call invocation `ug-run [--json] ... <name> [args...]`. The scheduled `--job` path is unchanged and emits no `result`.

| Fact | Text |
|---|---|
| `runner_exit` | Decimal runner exit code. |
| `child_exit` | Decimal child exit code, or `unknown` when there is no child exit. |
| `timed_out` | `true` or `false`. |

| Message id | When |
|---|---|
| `runner-failed` | The runner rejected the call or could not start the child. |
| `child-failed` | The child ran and exited nonzero without timing out. |
| `timeout` | The child was stopped at the service `limit`. |

```json
{
  "format": 1,
  "program": "ug-run",
  "state": "attention",
  "facts": [
    {"name": "runner_exit", "text": "0"},
    {"name": "child_exit", "text": "3"},
    {"name": "timed_out", "text": "false"}
  ],
  "messages": [
    {"id": "child-failed", "text": "the service returned a nonzero exit", "do": "check the service log"}
  ]
}
```

A timeout reports `runner_exit` and `child_exit` as `"124"` with `timed_out` `"true"` and the `timeout` message; a rejection has no child exit, so `child_exit` is `"unknown"`, `timed_out` is `"false"`, and the message id is `runner-failed`.

Exit semantics stay as above: with `--json` the process exits with the runner code (`runner_exit`), so a nonzero child adds `child-failed` with state `attention` but still exits `0`; a timeout exits `124`, and a runner error exits its error code. Without `--json`, the default and `--runner-code` rules are unchanged.

### `ug-switch` result

`--json` adds `result` to the existing success and error JSON for `status`, `on` and `off`:

| Fact | Text | Present |
|---|---|---|
| `exit` | Decimal process exit code. | Always. |
| `service_state` | `on` or `off`. | After a successful `on` or `off` only. |
| `enabled_count` | Decimal count of enabled services. | After a successful `status` only. |

Every error sets `state` to `attention` and adds one message with id `switch-failed`; successful calls have state `ok` and `messages: []`. The legacy fields, including the error `id` and `text` such as `switch-rollback`, keep their values. The process exit code stays the legacy code and matches the `exit` fact.

```json
{
  "format": 1,
  "program": "ug-switch",
  "state": "ok",
  "facts": [
    {"name": "exit", "text": "0"},
    {"name": "service_state", "text": "off"}
  ],
  "messages": []
}
```

```json
{
  "format": 1,
  "program": "ug-switch",
  "state": "ok",
  "facts": [
    {"name": "exit", "text": "0"},
    {"name": "enabled_count", "text": "1"}
  ],
  "messages": []
}
```

```json
{
  "format": 1,
  "program": "ug-switch",
  "state": "attention",
  "facts": [
    {"name": "exit", "text": "2"}
  ],
  "messages": [
    {"id": "switch-failed", "text": "the switch request failed", "do": "check the settings and service state before retrying"}
  ]
}
```

### Options after `--json`

Both commands parse options left to right. An unknown option or a missing option value that appears after `--json` produces the structured JSON error (the existing error JSON plus `result`) with message id `runner-failed` for `ug-run` or `switch-failed` for `ug-switch`. An option error before `--json` stays plain stderr text because JSON output has not been selected yet.

## Logs, status and hold-back

If a switch holds the service lock, `ug-sync` returns `75` without replacing the published status or sending an alert. The next scheduled sync tries again. Delivery can already have completed.

Missing state files mean no saved state. If an existing `services.state.json` or `services.applied.json` is unreadable or invalid, the runner refuses to change jobs or routes. Restore the affected file from a known good copy before trying again.

- `ug-sync` calls the service step after delivery. A service problem does not undo the delivered config; it adds a message `service:<name>` (or `service-route:<name>`) to the published status and a fact `service <name>` with `on`, `off`, `held: needs <tool>@<version>` or `error: ...`.
- Service lifecycle lines go to the account log in format 1 with `block` equal to the service name, so `ug-log <service>` shows them. Owner service lines are in `<folder>/owner/log.jsonl`; agent service lines are in the agent-owned `~/.local/state/underground/log.jsonl`, read by the agent with `ug-log --config <folder>/config/services-agent.json <service>`. The agent reader accepts only a plain agent-owned `0600` file in the agent state folder.
 - A failure to start, a timeout or three consecutive failed runs produce a `service:<name>` message. A daily (`at`) service reports its first failed run (`its last run failed (exit N)`), because three would take three days. An uncertain pending effect produces `service:<name>` with `effect uncertain; reconcile receiver evidence before retrying`; a stopped crash loop produces `service:<name>` with `crash loop: restarts stopped; inspect the crash cause and repair before retrying`. A removal that cannot unload, disable, read launchd state, or reach the agent receiver becomes a `service:<name>` (or `services-agent`) message and keeps the previous job for retry.
-- A service whose `requires_tool` is not installed yet is held: its previous launcher stays active only when a previous job exists; otherwise the runtime manifest marks it `enabled: false` and `held: true` and `ug-run` refuses it. A `service-held` message is published and the service appears under `held`; switching it on fails, rolls back, and keeps the tool installation advice in the failure action.
- Removing an entry from `services.yml` or removing `services.yml` after a declared service is a withdrawal. Without owner approval sync refuses with `78` (`missing services.yml` / `withdrawal not approved`) and keeps the declared services, jobs and routes. The owner previews with `ug-sync --check` and records `ug-setup --approve-withdrawal <plan-id>`; an approved removal stops its job, removes its route, and prunes it from the enabled list on the next sync. A still-active service that runs a placed path withdrawn in the same candidate blocks the plan with `2` (`dependent items remain`). Interrupted sync recovery reconciles the jobs and routes from the applied manifest on every run, so a replayed delivery removes the named job and route once without duplicating other services or routes.

## Restart and crash protection

- **Single instance:** the per-service lock (`<state>/<name>.lock`, mode `0600`) is held while the child runs. A concurrent start or duplicate invocation while it is held exits `75` with id `service-busy` and message `service <name> is busy: already running`; it records no new run and starts no child. A lock file that is not a plain account-owned file not writable by group or others is refused with `77` (`service-unsafe`). The lock is released by the kernel when the runner exits, so a reboot or crash does not leave a stale lock.
- **Durable intent and uncertain effect:** only side-effecting actions (`on call`, `every`, `at`) create a pending intent; a supervised `always` service does not create one, so its crash or reboot restarts automatically under the crash-loop and backoff rules below. A pending record left on a service whose declaration changed to `always` still refuses the start with `76` (`effect uncertain`), as does any non-object `pending` value. Before spawning a side-effecting child, `ug-run` writes a format-1 pending intent into the service state file (`attempts` increases, `generation` increases, `pending` holds a random action id, attempt number, generation, start time, `state: uncertain`, `effect` and `next: reconcile receiver evidence before retrying`) and passes the action id to the child as `UG_RUN_ACTION` and its generation as `UG_RUN_GENERATION`. A clean child exit (including nonzero exit) replaces the pending record with the acknowledged `last_start`, `last_end`, `last_exit`, timeout, run and failure fields. A timeout or child termination by signal is not a clean acknowledgement: it increments attempts/runs/failures and keeps `pending` with `reason` `timeout` or `signal` and `exit`, while `last_end` and `last_exit` stay the last confirmed result; status reports `timeout` and `completed: false`. If the runner crashes before acknowledgement, the pending record survives reboot and GUI login. Any new start of that action is then refused with exit `76`, message `effect uncertain`, action `reconcile receiver evidence before retrying`, and starts no child. Status fields expose `pending` (`state: uncertain`, `effect`, `attempt`, `started`, `next`, and `reason`/`exit` after a timeout or signal), `attempts`, `last_exit`, `last_end`, `last_confirmed`, `next_action` and `completed: false`; the service also reports a `service:<name>` problem with `effect uncertain`.
- **Strict receipts and reconciliation:** reconciliation reads only a fixed receipt path, never a caller-selected file and never data inside an agent-writable home. For an agent service the fixed path is `<folder>/config/receipts/<name>.receipt.json`; for an owner service it is `<folder>/owner/receipts/<name>.receipt.json`. The receipt is a sanitized JSON object with exactly `format: 1`, `service: <name>`, `action: <pending id>`, `generation: <pending generation>` and `outcome: confirmed` or `absent`; no other fields and no secret content. Every ancestor from `<folder>` to the receipt must be a plain directory, not a symlink, owned root or the account owner, with no group or other write permission; the receipt must be a plain file, not a symlink, with one link (`nlink` 1), owned root or the owner, at most 4096 bytes, with no group or other write permission. Owner receipts and their folder must be owner-only (no group or other permissions); agent receipts must be readable by the agent account. An authorized owner or receiver writes the receipt atomically after inspecting receiver state; the runner never creates or edits receipts. `ug-run --root PATH --reconcile NAME` runs under the same service lock as execution. `outcome: confirmed` records `last_reconcile: confirmed`, `last_exit: 0`, `last_end` now, `failures: 0`, clears `pending` and records the completed run without starting the child again (a timeout/signal attempt already incremented `runs`, so it is not double-counted). `outcome: absent` records `last_reconcile: absent`, clears `pending`, leaves `last_exit`, `last_end` and `runs` unchanged and allows the next start to retry once after that proof. A missing, unreadable, malformed, wrong-service, wrong-action, wrong-generation or extra-field receipt keeps `pending` and exits `76`; an unsafe path, owner, ancestor, symlink, hard link or mode exits `77`; neither ever clears an uncertain action. Reconciliation never clears a pending effect by merely switching the service off and on.
- **Bounded always-service restarts:** an `always` service is a supervised process and creates no action-pending record; a stale pending record is still refused before start as stated above. A service that exits within `10` seconds of its start, exits nonzero or times out is counted. After the first two such failures `restart_after` sets a short retry backoff (`5` then `10` seconds); an invocation before that time exits `75` (`service-backoff`, `wait for the retry backoff before starting it again`) without starting the child. On the third consecutive failure the runner sets `crash_loop: true`, `unready: true`, `cause: service exited immediately after each start (exit <code>)`, clears `restart_after`, logs it and refuses every further start with exit `77`, message `crash loop: restarts stopped`, action `stop restarting, inspect the crash cause and repair before retrying`; no further child starts and no second supervisor is created. Status reports `unready`, `crash_loop`, `cause`, `attempts` and `next_action`, and sync reports `service:<name>` with `crash loop: restarts stopped`. A changed service definition (command, arguments, schedule, limits or environment, tracked by `definition_digest`) clears the crash guard for a repaired service; an unrelated delivery commit does not reset it. Switching the service off and on also removes the crash-loop fields while keeping any pending uncertain action. A clean slow run resets the rapid-exit counter.
- **Disabled services:** a service not selected by the owner stays off: its runtime manifest entry has `enabled: false`, no plist is loaded, and a direct `ug-run` call refuses it with `2` (`service-refused`) before any guard, state write or child start. The disabled state is still visible in status as `off`.
- Runner state and locks stay inside the existing account state folder (`~/.local/state/underground/services/<name>.json` and `<name>.lock`), receipts live at the fixed protected paths above, and no root daemon or new installed library file is added.

- **Pre-start refusals:** a pre-start refusal such as an open wall, confinement or code-search failure records `start_failed: true` for a scheduled `--job` start; no refusal path clears an existing pending action.
- **Schedule baseline and repaired tools:** switching a service off clears its crash-loop and schedule baseline fields (`schedule`, `next_run`, `missed`, `missed_total`, `missed_policy`) while keeping a pending uncertain action, so re-enabling starts freshly; an actual reboot reload keeps the schedule baseline. For an `always` service the `definition_digest` includes the selected tool version through `job_digest`, so updating a tool clears a crash loop for the repaired service.

## Installed service checks

Run `tests/prove-services --config <host.yml>` only on the separate proof installation after the tools proof. It tests a rejected service update, file protections, scheduling, rollback and refusal of a route without a proxy port. It removes the test runtime and retains the proof account and stores.

Add `--serve` to publish a temporary HTTPS test page on an otherwise unused port. Do not change Serve during the run. The proof compares Serve settings before and after removal. Tailscale can request a certificate for the node. Its name can appear in public certificate logs, and the certificate can stay cached after removal. This is not a test of external firewall access or a production switch.

## Setup and exit codes

- Every start calls the mandatory guard (`UG::Guard#check_start!`) from `<folder>/lib/guard.rb`; an open wall or unsafe path stops the start with `77`. Guard is loaded directly; no optional module is needed for startup checks. If `lib/guard.rb` is missing or cannot load, `ug-run` refuses the start before any child with `77` (`guard-missing`, `required guard is missing`, action `run ug-setup`).
- For an agent service that runs a tool, launch also checks native settings (the `--config` file's plugin, extension, native addon, code/load/search path entries and `env` code-loading variables) and the launch environment for code search paths. A path outside the tool's verified release, including the agent home, cwd, narrow data subdir or another location, is refused before the program starts with `77` (`untrusted-code-search-path`, message `untrusted code search path`, action `remove the untrusted code search path`). The guard check still runs first and is never weakened.
- `ug-setup` installs `ug-run`, `ug-switch` and `ug-service` in `<folder>/bin` (root-owned, mode `555`) and `services.rb`, `switch.rb` and `guard.rb` in `<folder>/lib` (mode `444`). It installs no root daemon for services and creates no service plist. The restart protections use only that installed library, existing account state, and the fixed owner-controlled receipt paths; no additional installed file or wiring is required. The owner or receiver must create `<folder>/config/receipts` (agent receipts, readable by the agent) or `<folder>/owner/receipts` (owner-only) with the ownership and modes stated above before writing a receipt. `host.yml` accepts optional `proxy_port` (integer 1 to 65535); there is no implicit live default, and routes require it explicitly. During coexistence `ug-sync` and `ug-switch` refuse a `proxy_port` equal to a live port (`22`, `8377`, `443`) with `78`, a message naming the live port, and action `choose a test port`.
- `ug-setup --remove-sync` refuses with `77` before any write while any service is enabled, marked on in the runtime manifests, still recorded as an applied job or route, or has an `underground.svc.*.plist` in the owner LaunchAgents folder. Turn services off and sync first; the removal proof repeats the same check.

- `ug-switch`, `ug-migrate handover` and `ug-run` print the shared exit-code table with `help exits`: `0` done, `1` failed, `2` refused, `64` usage, `69` unreachable, `70` crashed, `75` busy, `77` unsafe, `78` settings, `124` timeout. `ug-switch` uses the error id `switch-upstream` (exit `77`) for a missing, unsafe or unreachable route upstream, and `switch-rollback` (exit `1`) when a rollback cannot be verified or completed.
