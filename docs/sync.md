# The sync: status, alerts and exit codes

`ug-sync` brings each listed source to the agent. The list is `~/.local/share/underground/sources`: one line per source, a folder and a target.

- **A source with a server address** (`https`, `ssh`, `git@`, `file`) is fetched into `~/.local/share/underground/fetched` and delivered from there. Only what is pushed to the main branch of the server reaches the agent. The server names that branch at each run.
- **Any other source** is read from its folder, last commit.
- The fetch never pulls or changes the folder of the owner. Only Carly's files go both ways: they are committed in the config repo's folder and pushed.

These formats are for any program. A new field or a new `id` can be added at any time. A field is never renamed or removed without a new `format` number.

## Status

The file is `underground.json` in the folder that `status_dir` in `host/facts` names: `/Library/Underground/status`. Everybody can read it, only the owner can write it.

`ug-status` prints it for people, `ug-status --json` prints the file (up to 64 KB). It exits with 0 when all is well, 1 when something needs attention or the last look is older than 10 minutes, 64 for wrong use, 78 when there is no valid status.

```json
{"format": 1, "program": "underground", "state": "attention",
 "facts": [{"name": "delivered commit", "text": "85f02d9"},
           {"name": "last look", "text": "2026-12-26T03:25:26Z"}],
 "messages": [{"id": "config-invalid", "text": "what is wrong", "do": "what to do", "since": "2026-12-26T03:25:26Z"}]}
```

- `state` is `ok` or `attention`.
- `delivered commit` is the last commit of the config repo with which all sources arrived.
- `not pushed` is there once for each source folder with commits that the server's main branch does not have. It is only there when the fetch of that source worked. It is no problem, so `state` stays `ok`.
- `tool <name>` is there once for each tool of the wish whose result has exit 0, with its version as the text.
- `since` in a message is the start of the look that wrote the file, not the start of the problem.

## Alerts

The command is the first line of `~/.local/share/underground/alert-command`. It runs as the owner, so the file and its folder must not be writable for the group or for others. The option `--alert` or the variable `UG_ALERT_CMD` gives another command. The command gets one JSON object on standard input and has 30 seconds. If it does not end with 0, the next run tries again.

```json
{"format": 1, "program": "underground", "event": "begin", "id": "config-invalid",
 "text": "what is wrong", "do": "what to do", "since": "2026-12-26T03:25:26Z"}
```

`event` is `begin` once when a problem starts. It is `end` once when a later run looked at the same point again and found it in order, or when the source is no longer in the list. While a server cannot be reached, nothing about it counts as solved. `since` is the start of the run that sends it. A text that looks like a secret is replaced.

| `id` | Meaning | What the agent keeps |
|---|---|---|
| `sources-invalid` | the list or the folder `fetched` cannot be used | everything as it is |
| `config-invalid` | a YAML or JSON file of the config repo is broken | the last good config; other sources go on |
| `history-rewritten:<target>` | the server's history no longer contains the last good commit | the last good version, until the owner deletes the folder `fetched` |
| `branch-changed:<target>` | the server names another main branch | the last good version, until the owner deletes the folder `fetched` |
| `branch-unknown:<target>` | the server names no main branch | the last good version |
| `no-access:<target>` | the server refuses the login or does not have the repo | the last good version |
| `unreachable:<target>` | the server cannot be reached or does not answer in time; the alert comes after 15 minutes | the last good version |
| `fetch-failed:<target>` | any other error of git | the last good version |
| `delivery-failed` | at least one source did not reach the agent; the log names it | what was there |
| `carly-failed` | Carly's files did not sync | what was there |
| `tools-invalid` | `tools.yml` of the config repo breaks a rule; the message names the entry and the field, never a value | the list is valid, or there is none |
| `tool-failed:<name>` | the result has a nonzero `exit` for this tool (exit 69 only after 15 minutes) | the result has exit 0, or the tool is not in the list |
| `tools-refused` | the result says `state` is `refused` | a result that is not refused |
| `tools-late` | no result with `state` `done` for this wish 15 minutes after it was written | a result with `state` `done` |
| `wish-missing` | the wish folder is missing or cannot be used while a list has to be handed over | the wish folder can be used, or no wish is needed |

The result is used only when its `commit` is the commit of the wish. `docs/tools.md` describes `tools.yml`, the wish and the result.

`missing-sources` is only in the status, not in an alert: there is no list yet.

## Exit codes

From `host/lib/exit-codes`:

| Code | When |
|---|---|
| 0 | all is well |
| 1 | at least one problem from the table above, or the status cannot be written |
| 64 | wrong use |
| 75 | another run is active |
| 78 | there is no list, `--check` finds a mistake in it, or a normal run finds no `timeout` program |

`ug-sync --check` only checks the list and changes nothing.

## Way back

Revert the change and run `ug-setup`. The older sync reads the same list and delivers the last commit of each source folder again. The folder `fetched` then has no use and can be deleted.
