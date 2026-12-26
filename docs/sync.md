# The sync: status, alerts and exit codes

`ug-sync` brings each listed source to the agent. The list is `~/.local/share/underground/sources`: one line per source, a folder and a target.

- **A source with a server address** (`https`, `ssh`, `git@`, `file`) is fetched into `~/.local/share/underground/fetched` and delivered from there. Only what is pushed to the main branch of the server reaches the agent. The server names that branch at each run.
- **Any other source** is read from its folder, last commit.
- The folder of the owner is never pulled or changed for this.

These formats are for any program. A new field can be added at any time. A field is never renamed or removed without a new `format` number.

## Status

`ug-status` prints it for people, `ug-status --json` prints the file. It exits with 0 when all is well, 1 when something needs attention or the last look is older than 10 minutes, 64 for wrong use, 78 when there is no valid status.

```json
{"format": 1, "program": "underground", "state": "attention",
 "facts": [{"name": "delivered commit", "text": "85f02d9"},
           {"name": "last look", "text": "2026-12-26T03:25:26Z"}],
 "messages": [{"id": "config-invalid", "text": "what is wrong", "do": "what to do", "since": "2026-12-26T03:25:26Z"}]}
```

- `state` is `ok` or `attention`.
- `delivered commit` is the commit of the config repo that the agent has.
- The fact `not pushed` is there when a source folder has commits that the server's main branch does not have. It is no problem, so `state` stays `ok`.
- `since` is the time of the look that wrote the message.

## Alerts

The command is the first line of `~/.local/share/underground/alert-command`. It runs as the owner, so only the owner may be able to write the file and its folder. It gets one JSON object on standard input and has 30 seconds. If it does not end with 0, the next run tries again.

```json
{"format": 1, "program": "underground", "event": "begin", "id": "config-invalid",
 "text": "what is wrong", "do": "what to do", "since": "2026-12-26T03:25:26Z"}
```

`event` is `begin` once when a problem starts, and `end` once when a later run looked again and found it solved. A text that looks like a secret is replaced.

| `id` | Meaning | What the agent keeps |
|---|---|---|
| `sources-invalid` | the list cannot be used | everything as it is |
| `config-invalid` | a YAML or JSON file of the config repo is broken | everything as it is |
| `history-rewritten:<target>` | the server's history no longer contains the last good commit | the last good version, until the owner deletes the folder `fetched` |
| `branch-changed:<target>` | the server names another main branch | the last good version, until the owner deletes the folder `fetched` |
| `branch-unknown:<target>` | the server names no main branch | the last good version |
| `no-access:<target>` | the server refuses the login or does not have the repo | the last good version |
| `unreachable:<target>` | no answer in time; the alert comes after 15 minutes | the last good version |
| `fetch-failed:<target>` | any other error of the fetch | the last good version |
| `delivery-failed` | a source did not reach the agent | what was there |
| `carly-failed` | Carly's files did not sync | what was there |

## Exit codes

From `host/lib/exit-codes`: 0 all is well, 1 at least one problem from the table above, 64 wrong use, 75 another run is active, 78 there is no usable list.

## Way back

Revert the change and run `ug-setup`. The older sync reads the same list and delivers the last commit of each source folder again. The folder `fetched` then has no use and can be deleted.
