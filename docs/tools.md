# Tools: list, wish, result and placement

The tool block has two sides. `ug-sync` runs as the owner, checks `tools.yml` and writes a wish. A root service runs `<root>/bin/ug-tools --root <root>` every 30 seconds, installs the requested versions and writes a result. The same file `core/lib/tools.rb` validates the list on both sides, so the owner never hands over a list the root side would refuse.

`<root>` is `account.folder`, for example `/opt/underground`.

## Layout

| Path | Owner and mode | Meaning |
|---|---|---|
| `<root>/wish` | owner, `0755` | only the owner writes here |
| `<root>/wish/tools.json` | owner, `0644` | the wish: one atomic rename, at most 256 KB, rewritten only when its content changes |
| `<root>/tools` | root, `0755` | the tool store |
| `<root>/tools/result.json` | root, `0644` | the result of the root service, one atomic rename |
| `<root>/tools/<name>/` | root, `0755`; `0700` when archived | per-tool folder; an archived folder denies agent access |
| `<root>/tools/<name>/<version>/` | root | one installed version, kept for way back |
| `<root>/tools/<name>/current` | root, symlink | points to the installed `<version>` |
| `<root>/tools/<name>/.lifecycle.json` | root, owner only | archive marker: `format: 1`, `name`, `state: archived`, `version` |
| `<root>/lib/tools.rb` | root, `0444` | the shared validator |
| `<root>/bin/ug-tools` | root, `0555` | the service entry, run as root |
| `<root>/logs/ug-tools.log` | root | service log |

The LaunchDaemon is `underground.tools`, user root, `RunAtLoad`, `StartInterval` 30. It runs `<root>/bin/ug-tools --root <root>` with a fixed environment and system Ruby. The staging user is `_ugstage`. No notification provider is needed; status is readable from the published status file and `ug-status`.

## The list: `tools.yml`

```yaml
format: 1
tools:
  - name: gh
    version: "2.103.3"
    kind: zip
    url: https://example.invalid/gh_2.103.3_macOS_arm64.zip
    sha256: "64 lowercase hex digits"
    program: bin/gh
    strip: 1
    test: [--version]
    test_seconds: 15
    state: active
```

| Field | Rule | Default |
|---|---|---|
| `name` | `^[a-z0-9][a-z0-9._-]{0,63}$`, once in the list, not `result.json` or `install.log` | must be given |
| `version` | `^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$`, not `latest`, not `current`; text, so quote `"1.10"` | must be given |
| `kind` | `bin`, `tar`, `tar.gz`, `zip`, `bz2` (one compressed program file, like `bin`) | `bin` |
| `url` | starts with `https://`, no spaces or control characters, at most 2000 characters; required for `active`, optional for `archived` and `absent` | must be given for `active` |
| `sha256` | 64 lowercase hex digits in quotes so YAML reads even an all-digit hash as text; required for `active`, optional for `archived` and `absent` | must be given for `active` |
| `program` | plain relative path matching `[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*`, no `.` or `..` part and no `.git` or `.ug-*` segment in any case | the name |
| `strip` | 0 or 1; 1 not with `bin` or `bz2` | 0 |
| `test` | 1 to 20 non-empty words, text without control characters, each at most 200 characters; the start test must print the release identity unless `identity` is `checksum` (see below) | `[--version]` |
| `test_seconds` | 1 to 120 | 15 |
| `identity` | `version` or `checksum`; `checksum` accepts a successful start test without a printed version line, with release identity resting on the pinned archive `sha256` | `version` |
| `state` | `active`, `archived` or `absent`; an unknown state makes the whole list invalid | `active` |

Every entry still requires an exact `name` and exact `version` (never `latest` or `current`). A `state: active` entry requires the full pinned artifact, layout and start declaration: `url` and `sha256` are required, while `kind`, `program`, `strip`, `test`, `test_seconds` and `identity` use their defaults. A `state: archived` or `state: absent` entry may omit `url` and `sha256`, but every known field that is given is validated and `kind`, `program`, `strip`, `test`, `test_seconds` and `identity` keep their defaults.

`format` must be `1` and `tools` must be a list of at most 100 entries; the normalized list must fit the 256 KB wish, measured with the longest accepted commit form (`local-<64 lowercase hex>`), so an oversized list is refused before delivery and in `--check`. An unknown field, a wrong type, an unknown `state` or a second entry with the same name makes the whole list invalid. `latest` and `current` are refused in any letter case because macOS is case-insensitive. A `url` must parse as HTTPS with a valid host and no user name, password or other credentials. `ug-sync` checks the whole list before switching anything: an invalid list exits `78` with id `tools-invalid`, switches neither config nor a tool, and leaves the old wish in place. The problem reaches the published status.

The owner's `tools.yml` selection is the only installation authorization. At the privileged boundary, `ug-tools` checks every active request against the owner selection recorded for the active delivery. A request for a name, version or state that the owner did not select (for example a publisher or catalog request for `alpha 2.0` while `tools.yml` selects only `alpha 1.0`) is refused with exit `2`, error `not selected by owner`, action `add the exact selection to tools.yml`, and installs nothing. No runtime catalog, lookup or cache is consulted. A selection manifest that is not a plain owner-only protected file is refused with exit `77`, `unsafe`, and the message tells the agent to ask the owner; a manifest without a `tools` list selects nothing, so every request is refused with exit `2`.

## Lifecycle

Each entry has a `state`: `active` (the default), `archived` or `absent`. The root service checks the recovery gate before every action, then applies the requested state.

- `active`: the installer installs or reactivates the exact verified version. After a successful installer run the tool folder is restored to mode `0755` if it was archived, and the archive marker `<root>/tools/<name>/.lifecycle.json` is removed. A fresh install runs the start test and release identity checks below. A failed reactivation leaves the folder at `0700` with no `current` link.
- `archived`: the root service removes `<root>/tools/<name>/current` if present, writes a root-owned owner-only `<root>/tools/<name>/.lifecycle.json` with `format: 1`, `name`, `state: archived` and `version`, and changes the tool folder to `0700`. The agent can then traverse neither normal managed paths (`<root>/tools/<name>/current/...`) nor direct paths (`<root>/tools/<name>/<version>/...`). All installed versions are retained. Archiving is idempotent, and a missing tool folder is a successful no-op. Setting `state: active` reverses it after the installer succeeds.
- `absent`: after approval, the root service deletes only the managed `<root>/tools/<name>` folder. Before deleting anything it validates every top-level item: only `current` (a symlink), `.lifecycle.json` (a plain file), `.manifest-<ver>` (a plain file), `.test-<ver>` (a plain file), and `<ver>` directories whose name matches the version rule and is not `latest` or `current` are recognized. Inside a version tree only directories and plain files are allowed, with no symlinks or special files. Any unknown or unexpected item refuses with `77` and deletes nothing. Recursive deletion never follows symlinks, makes directories owner-writable before unlinking their children, and leaves unrelated sibling files under `<root>/tools` untouched.
- While a process is using `<root>/tools/<name>` (an executable, working directory or open file under it), both sync after owner withdrawal approval and the root service refuse `absent` with exit `2`, error `in use`, action `stop the consumer first`; the current delivery, wish, approval and tool files stay unchanged.
- An omitted entry (no entry for that tool in `tools.yml`, including `tools: []`) is not a removal: the root service does nothing to that tool. Updates stop, and installed access, archive state, data and recovery copies stay unchanged.

`absent` requires a preview and owner approval, enforced by sync/places before the wish is published, not inside the tool service. Run `ug-sync --check --json`: its `tools` list reports actions `added`, `changed`, `archived`, `removed` and `no longer requested`, with old and requested versions, any `dependents`, `data` (`retained`) and `rollback` (`removed` for an absent tool, `retained` otherwise); an absent tool adds `tool:<name>` to the withdrawal `removals`. Without approval an absent tool removal is refused with exit `2`, id `confirmation`, message `confirm the removal` and action `confirm the removal with the previewed plan id`; place- or service-only withdrawals stay exit `78`, `withdrawal not approved`. Approve with `ug-setup --approve-withdrawal <plan-id>`. Dependents in `places.yml` or `services.yml` refuse both archive and removal with exit `2` and id `tool-dependents`. Data outside the tool store is not deleted by removal; this is an open gap.

The recovery gate applies to every state before any action. An unsafe, damaged, blocked, cleanup-pending or pending-trial gate records a failure for the entry and changes nothing: no download, install, archive, removal or `current` link change. A held rejected selection refuses its exact version (`2`) until resolved.

A managed launch of an installed tool runs its verified read-only release. By default it writes only in the home and the private temp folders of the agent account, see [services](services.md#agent-service-sandbox). The tool can use the network, so it can ask for an update and download a helper, but it cannot change the installed release or the selected version. When the tool has declared state and cache roots, `HOME`, `XDG_CACHE_HOME` and the temp folder point to them. Turn self-updates off in the settings of the tool: an unapproved newer version in its own home could change the format of its sessions.

## Package hooks

Packages are data and a start-tested program; package setup hooks are never run, as root or otherwise. An archive that contains a setup or install hook file named `post_install`, `post-install`, `pre_install`, `pre-install`, `postinstall`, `preinstall`, `postinst`, `preinst`, `setup_hook`, `setup-hook`, `install_hook` or `install-hook` (with or without `.sh`) anywhere in its unpacked tree is refused before the start test with exit `77`, error `root hook`, action `remove the hook`; nothing is activated and no hook executes.

## Start test and release identity

The installer runs `test` as arguments to the program (`<program> <test...>`) with the fixed environment `env -i PATH=/usr/bin:/bin`, stdin from `/dev/null`, stderr discarded, and `test_seconds` as the time limit. The start test runs on the read-only staged copy of the unpacked release before activation, as the non-root staging user `_ugstage` when root installs, with no home or production environment. The default is `test: [--version]`, which works only when that command prints an accepted identity line to stdout. A nonzero exit fails with `the start test of <name>@<version> ended with exit <code>; the version in use stays` (exit `1`); a timeout fails with `the start test of <name>@<version> took more than <test_seconds> seconds; the version in use stays` (exit `124`); either leaves the version in use (last good) active and unchanged.

An entry may set `identity: checksum` when its program cannot print its version. With `identity: checksum`, the start test still runs isolated on the staged copy with the same time limit and must exit `0`, but its stdout is not parsed as a release identity; the identity then rests on the pinned archive `sha256` plus that successful start test. The setting applies only to the entry that declares it: without it, the exact version output check below applies unchanged.

Unpacking and the start test run without network access through the OS control: `sandbox-exec` with the Seatbelt profile `(version 1)(allow default)(deny network*)` on macOS, or `unshare -n` on Linux, each probed before use. When no OS control is available or its probe fails, the installer stops before running untrusted code with `network isolation is unavailable; no untrusted code was run` (exit `1`); the download itself still uses the network. A start test that needs the network fails like any other start test and leaves the version in use unchanged. Tests check staging through external observers: the path and environment the start test sees, and a local TCP listener that must record no connection from an isolated start test.

After exit `0`, the installer checks the first line of stdout for the release identity. That line may be at most 4096 bytes, not counting its line ending, and may contain only printable ASCII and tabs. Later lines are ignored. Only stdout is read: stderr is never parsed for identity. Split on whitespace, the accepted forms are:

- `PIN`: the configured `version` as the only word, apart from surrounding whitespace.
- `NAME PIN`: the configured `name`, then the configured `version`. Optional trailing whitespace-separated metadata is ignored.
- `NAME version PIN`: the configured `name`, the literal word `version`, then the configured `version`. Optional trailing whitespace-separated metadata is ignored.
- `NAME/PIN`: the configured `name`, a `/`, then the configured `version`, as the only word, apart from surrounding whitespace. Trailing metadata is not accepted in this form.

For example, with `name: gh` and `version: "2.103.3"`, `2.103.3`, `gh 2.103.3`, `gh version 2.103.3 (2026-10-26)`, and `gh/2.103.3` are accepted; with `name: omp` and `version: "19.8.12"`, `omp/19.8.12` is accepted. `v2.103.3`, `gh 2.103.4`, an empty first line, and identity printed only to stderr are not. A recognized form with a valid version token that differs from `version` is a version mismatch; a missing, malformed or unrecognized line is a missing release identity.

| Failure | Installer exit | Error contains |
|---|---|---|
| no valid release identity on the first stdout line, including an oversized line, a non-printable character, the wrong `name`, a malformed version token, or identity only on stderr | `1` | `cannot verify the release identity of <name>@<version>; publish exact version output` |
| a recognized release identity reports a different version | `1` | `version mismatch for <name>@<version>; publish the matching release or select the reported version` |
| the start test exits nonzero | `1` | `the start test of <name>@<version> ended with exit <code>; the version in use stays` |
| the start test runs longer than `test_seconds` | `124` | `the start test of <name>@<version> took more than <test_seconds> seconds; the version in use stays` |

The version output rows apply only when `identity` is `version` (the default). The check applies to a fresh install and to a stored version whenever the installer runs the start test, for example a revert that switches `current` to the stored version or a reactivation of an archived tool. A stored version already at `current` with the same start command, time limit and identity mode does not run the test; if any of them changes, the stored release is tested again before the installer reports success. A failed start test stores nothing on a fresh install and leaves `current` unchanged. The installer's last error line becomes the result entry's `text`, so these failures show under `tool-failed:<name>` like any other start test failure.

A stored version must also be testable while its tool folder is archived at `0700`. The installer tests directly in the stored folder only when that folder grants other read and traverse permission (`005`); otherwise it copies the stored version to a staging directory under `<root>/tools` (mode `0755`), locks down the copy, runs the start test on the copy, and removes the copy afterwards. Identity and digest checks remain unchanged. A failed reactivation leaves the folder at `0700` and creates no `current` link.

### Release identity decision (X01)

The owner keeps the complete exact pinned YAML declaration in the owner commit, and new or private tools are entered directly. A reviewed recipe or index is only a copy or preparation aid: no runtime catalog, lookup or cache is required or used. Repository and platform metadata are ignored. Host-pinned native validators refer to a selected tool by name and use its exact `tools.yml` version pin; they do not add a catalog or accept a repo-supplied validator. Release identity requires digest verification plus the exact version output check above; an entry that declares `identity: checksum` uses digest verification plus a successful start test instead. A missing or wrong identity or digest keeps the prior release in use. A trusted publisher-authenticated record is outside format 1 (open gap).

## The wish: `<root>/wish/tools.json`

All known fields are present with defaults filled in, tools in list order, except `identity`, which is stored only when it is `checksum`. An active entry uses the key order `name`, `version`, `kind`, `url`, `sha256`, `program`, `strip`, `test`, `test_seconds`, `state`; when present, `identity` follows `test_seconds` and precedes `state`. An archived or absent entry omits `url` and `sha256` unless they were given in the input, and still includes `kind`, `program`, `strip`, `test`, `test_seconds` and `state`, plus `identity` when it is `checksum`:

```json
{"format":1,"commit":"40 or 64 lowercase hex digits, or local-<64 lowercase hex>","tools":[{"name":"gh","version":"2.103.3","kind":"zip","url":"https://...","sha256":"...","program":"bin/gh","strip":1,"test":["--version"],"test_seconds":15,"state":"active"}]}
```

- `ug-sync` writes the wish only when its bytes change; the comparison is byte-for-byte, so unchanged non-ASCII test words keep the file and its mtime.
- A config repo that never had `tools.yml` and has no wish file writes no wish.
- Setting `tools: []` in `tools.yml` writes a wish with an empty list under the new commit and replaces stale content atomically; it never deletes the wish file and never uninstalls or changes any tool on disk. Deleting `tools.yml` after a prior tool list or retained wish is refused with `78` (`missing tools.yml`, `restore tools.yml`) and keeps the prior delivery.
- A failed empty-wish write stays pending in the places manifest (`wish_pending`) and retries on every later sync and commit until written.
- `--check` validates the list but writes no wish.
- If there is a valid list (or a pending/retained empty wish) and `<root>/wish` is missing, a symlink, not owned by the owner, or not mode `0755`, or the wish file is not a plain owner file, the config is still delivered and status shows `wish-missing`. Once repaired, the next sync writes the wish, clears the pending flag and the message.
- Wish JSON is parsed strictly: duplicate JSON fields and unknown fields are refused by the root service with state `refused`.
- `ug-sync --json` reports a `tool_problems` list (currently the `wish-missing` message) when a handover could not be written.
- Wish and result commit ids use the shared `UG::Tools::COMMIT_RE`: 40 or 64 lowercase hex digits, or `local-<64 lowercase hex>` for a local snapshot.

The root service trusts nothing in the wish: it opens the file without following a link, reads at most 256 KB, validates it again with `UG::Tools.parse_wish_bytes`, and refuses a broken wish with state `refused`.

## The result: `<root>/tools/result.json`

```json
{"format":1,"commit":"the commit of the wish","at":"2026-12-26T04:00:00Z","state":"done",
 "tools":[{"name":"gh","version":"2.103.3","exit":0,"text":""}]}
```

- `format` is `1`; `commit` is 40 or 64 lowercase hex digits (or `local-<64 lowercase hex>` for a local snapshot), echoed from the wish; a refused result may instead use `-` when no valid commit could be read; `at` is a UTC timestamp `YYYY-MM-DDTHH:MM:SSZ`.
- `state` is `working` until every tool of the wish has an entry in the result, then `done`, or `refused` when the wish itself breaks a rule. A tool entry carried from an earlier wish counts.
- A refused result has an empty `tools` list and a top-level `text` with the reason (printable ASCII, at most 300 characters). No other state may carry top-level `text`.
- Each tool entry has `name`, `version`, `exit` and `text`; `exit` is 0 to 255, `text` is printable ASCII at most 300 characters (empty allowed). Names are unique and at most 100 entries.
- A successful entry (`exit` 0) has exactly those fields. A failed entry (`exit` not 0) keeps `version` as the requested version from the wish and may add `active_version`: the exact version string selected by the protected `<root>/tools/<name>/current` symlink when it selects a real protected version directory, `null` when the tool folder or its `current` link is absent, and omitted when the link is unsafe or broken, the version is unknown, or the result/state is legacy. The value is captured at the failed attempt and retained so a republished result keeps it. It reports what the protected link selects, not a check that a consumer or placement used that version. Omission does not mean no version is active or that the version was retired; it only means the value was not safely known or predates the field.
- A new failed entry carries structured failure fields: `stage` (`input`, `check`, `lock`, `recovery`, `download`, `verify`, `unpack`, `start`, `activate`, `cleanup` or `run`), stable lowercase `error` id (for example `sha256-mismatch`, `start-test-failed`, `start-test-timeout` or `version-mismatch`), `action` (printable ASCII corrective step, at most 200 characters), `retry` (`none`, `next-look` or `after-300s`, matching the retry rules below), `request` (64 lowercase hex SHA-256 of the normalized tool entry, the request identity), `requested_at` (UTC time the request was first recorded) and `failed_at` (UTC first failed attempt). `text` is the safe explanation. Success entries reject these fields; legacy failed entries without them remain readable, and a malformed field makes the whole result ignored as bad data. A refused result is unchanged: it still has an empty `tools` list and only a top-level `text` reason.
- The owner reads the result as data from root: only a regular file, not a symlink, not writable by group or others, at most 1 MB; under a root-owned protected `<root>/tools` folder the result file must also belong to root. Duplicate JSON fields, wrong shapes and unreadable files are ignored as data.
- A result whose `commit` is not the wish commit is ignored. A refused result with commit `-` is attributed to the current wish only when its `at` is not older than the wish file's write time; a newer wish (recovery) makes an old `-` refusal stale and clears `tools-refused`. A fresh `-` refusal is reported even when the wish file itself cannot be parsed, and no refused result (matching commit or fresh `-`) is reported as `tools-late`.

## Retries and carried records

The root service keeps one private record per tool in `<root>/tools/.tools-state.json`, keyed by a digest of the normalized tool entry rather than by the wish or commit. The record survives a changed wish or commit for every unchanged tool; a tool removed from the list has no record in the next result.

The service saves this record before it publishes `result.json`. If publication fails, `ug-tools` exits `1`. Correct the reported file problem. On the next run with the same request, the service replaces a missing or stale result from the saved record. This does not restart the retry clock or repeat a completed installation.

- `exit` `0`: the tool is not run again while its entry stays unchanged.
- `retry` in a failed result entry is `none` for a deterministic failure, `next-look` for exit `75` and a held selection refusal (exit `2`), and `after-300s` for exit `69`.
- `exit` `69`: the tool waits until 300 seconds after that result, then runs on the first service run at or after that time. A changed wish or commit keeps the original wait end; a further `69` starts a new 300-second wait.
- `exit` `75`: the tool runs again on the next service run.
- Any other non-zero `exit`: the tool is not run again while its entry stays unchanged.
- Changing any field of a tool entry (for example `version`, `url`, `sha256`, `state` or `test`) gives it no matching record, so it runs on the next service run without waiting. A new tool runs on the next service run; a tool removed from the list and later added back runs again.
- A changed wish or commit publishes a new result for that commit even when every tool was carried and no installer ran. Unchanged tools that are not due keep their entries in that result; a due tool runs and updates its entry.
- `tool-failed:<name>` timing uses the first failed attempt: an `exit` `69` result is reported only after 15 minutes from its additive `failed_at` timestamp, which cached entries preserve across unrelated commits and wish rewrites, even though a retry starts 300 seconds after an `exit` `69` result.
- `ug-tools` and `ug-install-tool` check `<root>/recovery/state.json` before any tool action, including `active`, `archived` and `absent`. A missing file means no gate. An existing state file that is damaged, unreadable, a symlink or unsafe, or that records a blocked, cleanup-pending or pending trial stage, gives exit `75` and starts no download, install, archive or removal, and changes nothing. A held rejected selection matching the requested `<name>@<version>` gives exit `2`; resolve it with `ug-recover --root <root> resolve --tool <name>`. The held refusal is retried on the next service look, so a resolved selection installs again without a new wish.
- Sync reads safe recovery metadata `<root>/recovery.json` (plain, not a symlink, at most 64 KB and not writable by group or others); for each tool it adds one fact `recovery <name>` with any of stage/pending, accepted, held, cleanup pending and blocked. Invalid or unsafe metadata is ignored.

## Generations and held snapshots

A normal delivery keeps the config store folder and manifest at the real git commit: `<root>/config/<commit>` and `<root>/owner/places/<commit>.json`.

A delivery with any held entry does not take the commit folder. It builds the preserved tree and names a 64-hex generation from the real commit and the tree digest. The manifest for that generation records `real_commit`, `tree_hash` and `wish_pending`; `commit` is still the folder name (the generation). The wish, status and source ancestry always use the real git commit, read from the current manifest.

- Repeating the same held state for the same commit derives the same generation and reuses its folder; it does not create a new one.
- When the installed tool version catches up on the same source commit (no push needed), the held plans clear and sync switches `current` to the real commit folder with the new content. The earlier generation folder stays until the usual 30-day prune.
- A new commit delivered while `current` points at a generation uses `real_commit` for the git ancestry check and for the wish and status.
- Before an old generation is pruned, sync observes readers through `/proc` or `lsof`; a held reader refuses pruning (`77`, `generation in use`) and keeps the generation and current delivery until the reader finishes.
- Before reusing preserved content (held plans, or a current generation) the old tree digest is checked against the manifest `tree_hash`. Stale or corrupt commit/generation folders are refused (`settings`, `78`) without overwriting them. Existing real-commit folders are also compared against the source tree as before.
- A legacy step-2 held snapshot (manifest without `tree_hash`/`real_commit`, preserved tree still at `<root>/config/<commit>`) is never renamed or overwritten on release: the legacy directory and manifest stay exactly as-is for current or other readers. Release applies only when the legacy manifest's preserved placement matches a plan whose `requires_tool` is now satisfied; unrelated legacy-looking corruption, folders without paired requirements, or a conflicting generation target are refused. The released tree is published under the normal deterministic generation hash (`sha256` of the generation tag, real commit and released tree digest), its manifest records `real_commit`, and `current` moves to that generation. The same commit releases without a new push, including after an upgrade sync ran while the tool was still missing; repeating the sync reuses the same generation, and older folders stay until the 30-day prune. Ordinary non-held config without a legacy snapshot still uses the proof-compatible `<root>/config/<commit>` path.

## What `ug-sync` reports

The owner does not wait for root. Each sync run reads the wish and the result and puts these problems in the published status (readable with `ug-status`, no notification provider needed):

| Problem id | When | Solved |
|---|---|---|
| `tools-invalid` | the list breaks a rule (sync exits `78`, no switch) | the list is valid, or there is none |
| `tool-failed:<name>` | result entry `exit` is not 0, for exit `69` only after 15 minutes from the failed attempt's `failed_at` | `exit` is 0, or the tool is not in the list |
| `wish-missing` | a wish handover failed: list present with a missing/wrong wish folder or file, or an empty (deletion/retained) wish is still pending | the wish is written, or nothing needs handover anymore |
| `tools-refused` | a refused result matches the wish commit, or is a `-` refusal not older than the wish file | a result that is not refused, or a newer wish rewrote the refusal |
| `tools-late` | no `done` result for this wish 15 minutes after the wish was written | `done` |

- A held entry is a safe pending state, not an install failure: status is `attention` with message id `held` (count only, advice to install the required tool or fix `places.yml`) and optional fact `held back`; other message ids mean a real problem.
- One failed tool does not stop the others on the root side; each failed tool has its own `tool-failed:<name>` message with its exit code and last text line. Failed result entries may also carry additive `active_version`, `failed_at`, `stage`, `error`, `action`, `retry`, `request` and `requested_at`; `failed_at` is the first failed attempt and stays frozen while the failed entry is cached. When the entry carries `active_version`, the text adds `; active version <version>` or `; no active version`; structured failures also show `; stage <stage>; error <id>; retry <decision>` before the detail, and the message's `do` uses the failure's `action` when present; `ug-status` shows that text. An omitted `active_version` adds no clause.
- `ug-status` shows one fact per tool whose result exit is 0: name `tool <name>`, text `<version>` for an active tool; an archived or absent tool shows `archived` or `absent` in that fact.
- Problems stay active with their first `since` time while they last and disappear (including the optional alert `end` event) on the next good result or list.
- If the result file is missing, malformed or from another commit, status stays readable and safe: nothing is invented, and a wish older than 15 minutes without a `done` or `refused` result (or fresh `-` refusal) shows `tools-late`.

macOS can start its own services under `_ugstage`. Cleanup leaves them running only when the system path, parent and Apple service PID in the user's launchd table agree. It stops other staging processes as `_ugstage`, including detached children. If it cannot check the processes or stop them, the installer refuses to use the staged files.

## Tool placement in `places.yml`

A place may take a file or folder from an installed tool instead of the config repo:

```yaml
places:
  - from: tool:gh/bin/gh
    to: .local/bin/gh
  - from: settings.yml
    to: .config/settings.yml
    requires_tool: gh@2.0
```

- `from: tool:<name>/<path>` reads `<root>/tools/<name>/current/<path>` (the stable current path) and copies it read-only into the config store at `tool/<name>/<path>` in the commit folder. The home link points through `<root>/config/current/tool/<name>/<path>`. Store conflicts with ordinary places are refused like any other place.
- The tool name must match the `tools.yml` name rule and not be reserved (`result.json`, `install.log`), and `<path>` is a plain relative path. A missing slash, a bad or reserved name, a `.` or `..` part or a reserved segment is a settings error (`78`).
- The place waits (held) when its tool is not installed, or when `tools.yml` lists the tool at a version other than the installed one. While held, the previous stored content and previous home links stay in the new commit folder. Once the matching version is installed, the next sync places the new tool file and releases the held entry.
- The source must be a plain file or folder: symlinks, hard links and special files anywhere under the tool path are unsafe (`77`), as is a broken or redirected current link, a non-plain installed version folder, or a tool folder/release parent owned by another user or writable by group or others. The release is resolved once through protected folders, and tool payload files must be owned by root or the owner without group/other write bits.
- `requires_tool: <name>@<version>` checks the version installed at `<root>/tools/<name>/current`; `requires_tool: <name>` is bound to the version declared in `tools.yml`. The same hold-back keeps the previous paired file and link across commits until the required version is installed.
- After publishing, `ug-sync` verifies that every placed setting's required tool generation still matches the installed release and that a placed tool release still matches the installed protected release. A deliberate generation mismatch rolls the delivery back with exit `1`, message `mixed version pair`, action `switch verified pair together`, keeping the previous matched pair readable. Verification uses the delivery manifest and exact pins; it writes or reads no runtime catalog.

## Stable path per caller

Every caller uses `<root>/tools/<name>/current/<program>`. For `gh` with `program: bin/gh`: `<root>/tools/gh/current/bin/gh`. A wrapper uses it when it exists and otherwise keeps its old fallback. `UG::Tools` exposes the path helpers `wish_path(root)`, `result_path(root)`, `tool_current(root, name)` and `tool_current_path(root, name, program)`.

## Way back and recovery

- Revert a version in `tools.yml` and push: the old version is still in `<root>/tools/<name>/<old>/`, and only `current` moves back after the root service checks it; no new download is needed when the version folder is still there.
- Archive a tool with `state: archived` and push: `current` is removed, `.lifecycle.json` is written and the folder becomes `0700`; all installed versions remain for way back. Set `state: active` and push to reactivate after the installer succeeds.
- Remove a tool with `state: absent` and push after `ug-sync --check --json` and `ug-setup --approve-withdrawal <plan-id>`: only recognized managed items under `<root>/tools/<name>` are deleted; unrelated sibling files and data outside the tool store stay (the latter is an open gap).
- Omit a tool entry from `tools.yml` and push: updates stop and its record drops when the service processes the new wish, but the root service never uninstalls it and never changes its installed access, archive state, data or recovery copies.
- Fix an invalid list and push: the new valid wish replaces the old one, `tools-invalid` clears, and the root service continues.
- Remove a failed tool entry from the list and push: its record drops when the service processes the new wish, its store folder stays, and other tools are not repeated.
- Fix a failed tool's URL, sha or other entry field and push: the changed entry has no matching record and runs on the next service run without waiting; unchanged tools keep their records and are not repeated.
- Set `tools: []` while the wish folder is broken: config still delivers, `wish_pending` stays set, status shows `wish-missing`, and any later sync writes the empty wish for the active real commit once the folder is usable. Deleting `tools.yml` is refused with `78` and changes nothing.
- Removing the sync runtime stops the daemon and leaves `<root>/wish`, `<root>/tools` and `<root>/logs` in place without use.
- Protected recovery: the recovery store is `<root>/recovery`, separate from the config store, and safe metadata is `<root>/recovery.json`. `ug-recover --root <root> status [--json]` reads the metadata. Trusted root actions `prepare`, `protect`, `try`, `accept`, `revert`, `recover`, `resolve` and `verify` manage pairs and trial decisions.
- When an active tool changes version, the installer verifies and stores the new release but leaves the old version selected. `trial-required` (exit `2`) means the owner must prepare, protect, try and accept the release. Only list a tool under `recovery.stateless` in `places.yml` if it has no data to migrate. This permits a direct version switch.
- A managed service uses the exact release selected when sync prepared its command. If the selector changes before launch, the runner refuses stale settings with `75` until sync refreshes them. A managed tool in recovery cannot start through the runner. Stop independent writers before recovery; a tool started outside Underground does not take the runner lock.
- Recovery lifecycle: `prepare` stages the candidate and locks out writers, `protect` snapshots the accepted program and its latest consistent data into a protected pair, and `try` runs the declared trial check against an isolated data copy and switches `current` only after a useful result. `accept --confirm <trial digest>` promotes the trial data to production, keeps the immediately preceding pair and removes only superseded pairs for that tool. After accepting B, protecting C keeps the A pair and adds a fresh B pair from the latest accepted B data before the C trial; rejecting C restores B and preserves the rejected C work under `<root>/recovery/failed/<tool>/`, while accepting C keeps only B. `revert` restores the pair's program and data together and holds the rejected selection until `resolve`.
- Recovery refusals: a pending trial or cleanup blocks tool actions including installs, archives and removals (`75`), a pending cleanup blocks `prepare`, and a held selection refuses its exact version (`2`). A changed data boundary (`mixed layout`), a symlinked or redirected data path, an executable file in the data boundary, or incompatible live data during rollback or recovery is refused with `77` and keeps starts blocked. Recovery snapshots include session files, indexes, clean SQLite databases and zero-length journal boundaries; a non-empty SQLite `-journal`, `-wal`, `-shm` or `-mj` file in live or trial data is refused with `2` (`consistent`, `open journal`) and legacy rollback journals stay refused. A live writer holding `<home>/.local/state/ug-data/<tool>/.ug-writer.lock` refuses `prepare`, `protect`, `try`, `accept`, `revert` and cleanup recovery with `75` (`writer active`) without changing state, data or `current`. A trial that only starts the program and leaves the isolated session data unchanged is refused with `2`; `accept` still requires the recorded trial stage. An interrupted action leaves no partial pair active: `recover` removes partial snapshots, restores a verified pair or finishes durable cleanup, preserves the trial work separately, and is idempotent on a second run; `verify` checks the accepted program and data pair. `blocked` stays set on uncertainty and reports the failed step.
- Recovery store and archived reactivation: the recovery store is root-only (`0700`) and its state file is `0600`; the staging account `_ugstage` is denied with `77` (`recovery-store-denied`) naming the staging account and telling the owner to keep the store root-only and run `ug-recover` as root, and any store path accessible to group or others, owned by `_ugstage` or carrying an access list is refused before use. Reactivating an archived tool at a version that differs from the accepted recovery session data is refused with `77` (`archived-mismatch`) before the installer or start test runs; restore the accepted version and verify recovery first.
