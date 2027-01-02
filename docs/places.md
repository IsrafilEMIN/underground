# places.yml and the protected config store

`ug-sync` reads `places.yml` from the fetched commit and copies the items it names, plus the recovery files described below, into the protected config store (`<folder>/config`, owner-owned `0755`, read-only for the agent). Apart from those recovery copies, an item that no entry names is never placed. Everything starts read-only: files `0444`, executable files `0555`, folders `0755`.

## places.yml

```yaml
places:
  - from: AGENTS.md
    to: .agents/AGENTS.md
  - from: skills
  - from: bin/ask
    to: .local/bin/ask
  - from: settings.yml
    to: .config/settings.yml
    requires_tool: backup@2.0
  - from: key:engine
    to: .config/engine-key
owner_only:
  - owner
  - carly
```

Top level is a map with at most `places`, `owner_only`, `state`, `cache`, `writes` and `recovery`. Unknown fields and wrong types stop the sync (`settings`, exit `78`); nothing switches. A read or syntax error in `places.yml` is refused with `settings` (`78`), message `places.yml is not valid YAML` and action `correct places.yml`; the previous delivery, wish and store stay unchanged. Duplicate fields are refused as `settings` (`78`, `YAML field`).

Each `places` entry:

| Field | Rule |
|---|---|
| `from` | Required. A plain relative path inside the commit (file or folder, copied recursively), `tool:<name>/<path>` from the installed tool at `<folder>/tools/<name>/current/<path>`, or `key:<name>` from a host-only grant in `secret_grants` (the file is `key_dir/<name>` unless the grant names its own `file`). A tool place waits while the tool is missing or its installed version differs from the version declared in `tools.yml`; see [tools](tools.md). |
| `to` | Optional home-relative path to link in the agent home. Spaces are allowed inside names. Omitted means store only. Must be plain: no leading/trailing slash or space, no `.`/`..`, `.git` or `.ug-*` part (checked case-insensitively after Unicode normalization, so `.GIT` or `.Ug-x` is refused). `to` paths must not repeat or nest, also across case or normalization variants and non-adjacent prefixes (`a`, `a-b`, `a/c`). |
| `requires_tool` | Optional `<name>@<version>` (exact version) or `<name>` bound to the version declared in `tools.yml`. An entry whose required version is not currently installed (read from `<folder>/tools/<name>/current`) is held back: it is listed under `held` by its new name, and its previous stored file and previous home links stay (linked through `current`, including several targets for one source). The previous placement is matched from the manifest by the old target or the old source, so a held entry may rename its `to` or its `from`; both renamed or otherwise ambiguous when an old placement would be lost is refused (`settings`, exit 78) with current and previous content unchanged. The new target is not linked and new content is not placed until the required tool version is installed. |
| `validator` | Optional name of a host-pinned validator from `validators` in `host.yml`. It runs on the staged copy before `current` switches, in a sandbox without network or file writes and with a fixed environment and the host time limit. A tool validator's version is the exact `tools.yml` pin and no catalog is used; a schema validator checks a native config against an owner-pinned schema and needs no `tools.yml` entry. A failed schema check is `settings` (`78`, `invalid native setting`, `correct the named setting`); a failed tool validator is `settings` (`78`, `validation failed`, `fix setting or hold change`). A timeout is exit `124` (`validator timed out`, `hold change`). A missing or unsafe isolation or tool program, root use, and a repo-supplied or unknown validator name are `unsafe` (`77`, `validator not isolated`, `hold change or approve isolated validator`) before any validator runs. The previous delivery and wish stay unchanged, source and `owner_only` content are not readable, and the native file bytes and formatting are never changed. |
| `values` | Optional plain relative path to an owner config YAML map of uppercase token names to safe single-line text values in the commit. Every `@NAME@` token in a plain file `from` is replaced by the declared literal text before staging; the values file itself is not placed. Quote a placeholder in the source when its target format needs it. Unknown tokens, unsafe token names, values with control characters or nested tokens, a folder/key/tool `from`, or two entries for one source with different values stop the sync (`settings`, exit `78`) before any store, link or manifest change. The rendered bytes keep every other byte and mode, are stored read-only, and native validators run on the rendered copy. |
| `prepare` | Refused in this step (`refused`, exit `2`) until the prepare block exists. |

`places` entries must not overlap each other or reach any `owner_only` item; overlap and owner-only checks use folded, Unicode-normalized paths and all prefixes in any input order (parent before or after child), in both real and check runs. `owner_only` lists relative names that are never copied into the store; a finished package is checked again so an `owner_only` item cannot enter through another path, a link, a hard link or a case/normalization variant. Source trees also refuse `.git` and `.ug-*` folder or file names in any case or normalization.

### Host security rules

`security_rules` in `host.yml` lists home-relative paths owned by host policy, at most 200 plain names. A `places.yml` entry whose `to`, `state`, `cache` or `writes` path equals, contains or lies below one of these paths is an application user override of a host rule. It is refused (`unsafe`, exit `77`) with message `host rule overrides user` and action `remove conflicting override` before any store, link or manifest change, in real and check runs alike. A repo field named `security_rules`, `rules`, `override` or `overrides` at the top level or in a place entry is refused the same way, and host rule files stay untouched. An unrelated sibling placement still delivers. Invalid host `security_rules` values are `settings` (`78`).

A managed rule or default setting must come from an owner config file, not an agent-writable file or a writable state path. A path source that is not owned by the owner or root, or is writable by group or others, and a protected `to` path overlapping a declared writable `state` or `cache` path, are refused (`settings`, exit `78`) with message `not an owner config file` and action `place it from the owner config repository`, leaving the previous delivery and store unchanged.

### Host secret grants

A `key:<name>` place is allowed only when the owner settings file declares that opaque name in `secret_grants`, separately from Git and versioned config. A repo may request a granted key, but `places.yml` can never add a grant or change an audience or access mode; a repo field such as `secret_grants`, `grants`, `secrets`, `audience` or `access` is refused as `unsafe` (`77`, `repo cannot grant`, `grant only in host policy`). Undeclared names are refused as `key not granted` (`ask owner to grant opaque key`), grants bound to another consumer are refused as `mismatched audience` (`bind key to consumer`), and grants whose audience is `owner`/`mediated` or whose access is `mediated`/`owner_only`, names in the host `secrets` map, and names matching a repo `owner_only` item are refused as `owner_only cannot be placed` (`use mediated operation`). Only explicit readable grants for `account.name` (or the literal audience `agent`) are copied to the protected key store. Services may reference a readable grant through `secret_env` in `services.yml`; see [services](services.md).

The host `secret_grants` map binds each opaque name to its consumer and access mode:

```yaml
key_dir: /opt/underground/owner/keys
secret_grants:
  engine:
    audience: underground
    access: readable
  backup-api:
    audience: mediated
    access: mediated
```

`file` may name an absolute or `~/` host path instead of `key_dir/<name>`. `audience` defaults to `account.name`; `access` defaults to `readable`. An optional `operations` map names permitted mediated actions and their fixed owner argv lists (`operation: [/absolute/program, arg...]`); the program receives the secret only as `UG_SECRET` in an owner process and only its bounded, secret-free result is returned. A mediated or owner_only grant always allows the safe `status` action without disclosing the value. An optional `expires_at` UTC timestamp stops future use. `ug-secret broker --config PATH --grant NAME --operation OP [--json]` runs one permitted action, refuses extra path arguments (`operation not allowed`) and blanket proxies (`blanket proxy refused`), and never exposes the secret value or path. `ug-secret revoke --config PATH NAME` records a revocation in `<data>/secret-state.json` and removes the delivered store key, while `ug-secret grant --config PATH NAME` records an explicit owner grant or regrant. Revocation and expiry persist across config updates and rollback: a previously granted key removed from the settings, revoked, expired, or changed to another audience is refused with `grant revoked` or `mismatched audience`, and a mediated or owner_only grant can never be converted into a readable key file. `ug-secret check` checks every grant file with the same closed-file rules as `secrets`, without opening them, and outputs only opaque names and safe problems.

Secret values are refused (`77`, `secret value not allowed`) when found in a repo file, host or normal config, tool wish, staging copy or owner-only recovery bundle; the action is `move secret to host grant` for Git/config/wish content and `exclude secret from bundle` for staging or recovery copies. Values and private paths never enter status, logs, alerts, manifests, results or staging output.

`from` folders and files are checked for symlinks, hard links and special files; any such item stops the sync (`unsafe`, exit `77`). A missing `from` path is `settings` (`78`).

### Agent state, cache and writes

`state` and `cache` are optional lists of plain home-relative directories for agent data, using the same plain path rules as `to`. Each `state` path must lie strictly below `.local/state/ug-data/<tool>/` and each `cache` path strictly below `.cache/ug-data/<tool>/`, where `<tool>` is the exact tool name listed in `tools.yml`. `writes` is an optional list of maps with exactly `tool`, `kind` (`state` or `cache`) and `path`; `path` is a plain home-relative path that must equal the declared directory for that tool and kind or be a descendant of it, compared case-sensitively.

```yaml
state:
  - .local/state/ug-data/alpha/sessions
cache:
  - .cache/ug-data/alpha/build
writes:
  - {tool: alpha, kind: state, path: .local/state/ug-data/alpha/sessions/one}
```

Data directories must not repeat or nest, or overlap a protected `to` path (including held entries and the links they keep), using folded, Unicode-normalized paths. Malformed types or fields, bad declarations, and such duplicates, nestings or overlaps are `settings` (`78`). A write path that is undeclared or escapes its declared directory, including traversal or a different tool or kind when `kind` is valid, is `unsafe` (`77`). These are agent-only locations: `ug-sync` still creates or copies nothing there, sets no modes and makes no links for them. Declaration validation and protected-overlap refusal still happen during sync and check runs. Sync records the declarations in the places manifest and the services manifest, and the deliver result (including `--json`) includes a safe `writable` summary of relative state and cache roots and `tool`/`kind`/`path` writes when declarations exist. Runtime confinement is done by `UG::Places::Writable`: a write must be a plain home-relative path (or an absolute path under home), equal to or below a declared state or cache root for the same tool and kind, compared case-sensitively, with no `.`/`..`, traversal, `.git`/`.ug-*` segment, symlink component, or resolution outside the assigned root. It must not overlap protected links, the config store, owner data, tools, bin, lib, wish or logs. Existing parent folders must be owned by the account and not group- or other-writable. A violation is refused as `unsafe` (`77`) with one of the safe messages `write path is outside the declared data directories`, `data path outside assigned subdir`, `write path overlaps a protected path` or `data parent not trusted`. At agent service launch, the same layout is checked, and the child starts under `/usr/bin/sandbox-exec` unless the service sets `sandbox: false`: it may write in the agent home, its private temp and cache folders and `/dev/null`, and it can use the network (see [services](services.md#agent-service-sandbox)). A pinned tool release still cannot be changed: the installed release and the selected version stay read-only. Declared roots also redirect the child environment: the first sorted `state` root becomes `HOME`, the first sorted `cache` root becomes `XDG_CACHE_HOME`, and `TMPDIR` and `TMP` use the first cache root or else the first state root; variables with no matching declaration are not redirected. A missing or unsafe sandbox tool, or an unsafe or redirected layout, refuses the start (`77`) before the program runs. For an agent service that runs a tool, launch also refuses an untrusted code search path in native settings or the launch environment (`77`, `untrusted code search path`, action `remove the untrusted code search path`) before the program starts. A `places.yml` without these fields behaves as before.

`services.yml` is validated as a whole before `current` switches (`refused` is never used for it; invalid content exits `78`). Every commit also gets a closed owner copy of the `owner_only` items under `<folder>/owner/commits/<commit>` (mode `0700`, every copied subfolder `0700`, executable files `0500` and other files `0400`; the staged tree is checked for owner, link count, mode and access lists before it becomes visible), and a parsed manifest under `<folder>/owner/services/<commit>.json`. Neither is placed in the agent home. The sync step for the service runner is in [services.md](./services.md).

### Recovery declarations

`recovery` is an optional map declaring how tools are recovered. It accepts only these fields:

| Field | Rule |
|---|---|
| `stateless` | List of tool names from `tools.yml`. |
| `trial` | Map of tool name to a plain relative path of the executable trial check. |
| `external` | Map of tool name to a plain relative path of the recovery plan, or empty/`null` to refuse the upgrade with `recovery-plan`. |
| `shared` | List of groups of at least two tools from `tools.yml`; a tool in a shared group refuses its upgrade with `shared-store`. |
| `dependencies` | Map of tool name to a list of tool names from `tools.yml`. |

Unknown fields, wrong types, tool names not in `tools.yml`, bad paths, or a tool that is both `stateless` and declares `state` or `cache` paths are `settings` (`78`). When `recovery` is present, sync copies `places.yml` and existing referenced `trial` and `external` files into the protected config store commit folder, with the same `0444`/`0555` modes as other placed files; these copies are not listed in `placed` output. Recovery snapshots use the declared `state` and `cache` boundaries: a changed data layout, a symlinked data path or an executable file inside the data boundary is refused (`77`) before a trial starts. Snapshots include session files, indexes, clean SQLite databases and zero-length journal boundaries; a non-empty SQLite `-journal`, `-wal`, `-shm` or `-mj` sidecar in live or trial data is refused (`2`, `consistent`) and legacy rollback journals stay refused.

### Host validators

`validators` in `host.yml` pins the trusted validators. The repo can only name one; it cannot define a program, timeout or grant:

```yaml
validators:
  omp-config:
    tool: omp
    program: bin/omp
    args: [config, validate]
    seconds: 15
  native-config:
    schema:
      format: yaml
      keys:
        theme: string
        model: string
        modelRoles: map
    seconds: 5
```

A tool validator sets `tool` and optionally `program`, `args` and `seconds`. `tool` must be listed in `tools.yml` and installed at that exact selected version; `program` is a plain relative path inside the verified release without links, reserved `.git`/`.ug-*` parts, hard links or group/other write bits. `args` is up to 50 short text words (default empty), `seconds` is 1 to 120 (default 15). The staged file path is appended as the final argument.

A schema validator sets `schema` and optionally `seconds` (1 to 120, default 15). It cannot also set `tool`, `program` or `args`, and it needs no `tools.yml` entry. `schema` has exactly `format` (`yaml` or `json`) and `keys`, a map from each allowed top-level key to its value type: `string`, `map`, `array`, `boolean`, `integer`, `any`, or a list of accepted types. It parses and validates native syntax and structure, not syntax alone: unreadable, non-UTF-8 or larger than 1 MiB files; YAML aliases, tags, duplicate keys or multiple documents; duplicate JSON keys; a non-map root; non-string keys; unknown top-level keys; and wrong value types for known keys are refused. Native bytes, comments and formatting are never changed. A failed schema check is `settings` (`78`, `invalid native setting`, `correct the named setting`); a failed tool validator is `settings` (`78`, `validation failed`, `fix setting or hold change`); a timeout is exit `124` (`validator timed out`, `hold change`). Example schema data for common native clients is in [clients](clients.md#host-pinned-native-config-validators).

Validators run as the non-root owner with `env -i` fixed `PATH`, `HOME=/var/empty`, no network and no writes outside `/dev/null`, under `/usr/bin/sandbox-exec`. Root use, a missing sandbox, a missing tool validator program, a repo-supplied validator path or spec, or a validator name not pinned in `host.yml` is refused (`77`, `validator not isolated`, `hold change or approve isolated validator`) before anything runs, and the previous delivery, wish and store stay unchanged. `key:` entries cannot use a validator, and `owner_only` files are never staged or passed to it.

## Store layout

- `<folder>/config/<commit>/...` holds the placed items of that commit, at their `from` path. A `from: tool:<name>/<path>` place is stored at `tool/<name>/<path>` and linked through `current/tool/<name>/<path>`. A legacy step-2 held snapshot found at the real commit folder stays unchanged; release is allowed only for a previously held paired entry whose requirements are now satisfied, and the released tree is published under a 64-hex generation folder with `real_commit` in its manifest.
- `<folder>/config/current` is a relative symlink to the active commit.
- `<folder>/config/keys/<name>` holds granted key entries (`key:<name>`): owner file mode `0600` plus a macOS ACL that grants read only to `account.name` (no group/other bits, no other ACL entries). The key is written to a private temp file with the ACL verified before the atomic rename, so it is never publicly readable; if the ACL or its check fails the sync stops (`unsafe`, exit `77`) and leaves the old keys. Keys are kept out of the per-commit folders; the journal snapshots old key bytes before a changed key is written and restored keys are written back on rollback, while a removed key is deleted after the switch and repeated on recovery. Unlisted store files and key files are never removed.
- `<data>/places/<target>.json` is the owner-only manifest (`0600`) of links, key names, pending key removals, placements (`kind`, `store`, `to`, used to match held entries across commits), the `source_id` from the protected source binding (for local sources SHA-256 of mode, normalized source path, resolved remote and branch; for explicit URL sources SHA-256 of source and branch), `had_tools`, `had_places`, `had_services`, `wish_pending` (an empty wish is still owed), `real_commit` (the git commit behind a generation folder) and `tree_hash` (digest of the stored tree) for that target. Normally the target is the real commit; a snapshot with held entries, or a legacy snapshot release, uses a 64-hex generation folder and manifest so the old folder is never renamed or overwritten and older folders stay 30 days. It is written before `current` switches, so after an interruption the manifest always matches `current`. `UG::Places#source_id(commit)` returns that source id, `UG::Places#source_commit(commit)` the real git commit, `nil` when there is no current commit, and both fail closed on a missing or corrupt manifest.
- `<data>/source-binding.json` (`0600`, owner only) is the protected local source binding shared by `ug-sync` and `ug-setup`; the manifest records its `source_id`. A changed remote, branch, mode, source path or installation requires owner approval (`ug-sync --check` preview, then `ug-setup --approve-source <plan-id>`) and no delivery replaces the old one on refusal or failure.
- `<data>/withdrawal-approval.json` (`0600`, owner only) holds one pending owner approval bound to the installation, source binding and its `source_id`, branch, active generation, candidate digest and sorted removal set; `<data>/withdrawal-journal.json` records an approved transition while it is being applied. The transaction journal covers every delivery and withdrawal in ordered phases (`prepared`, `links`, `keys`, `manifest`, `owner`, `services`, `target`, `switched`, `cleanup`) and stores the old and new link maps, the old key snapshot, manifest backups and whether the old delivery had to be restored or the approval consumed. The approval is removed when an approved transition commits and the journal is removed last; a stale or mismatched approval is refused. On startup, a non-check `ug-sync` reconciles a leftover journal before fetching the source. If `current` already names the new generation, recovery finishes the transition idempotently (links, stale keys, pending drop, pruning, approval removal, journal removal); if it still names the old generation, recovery restores the old links, keys, manifests and commit copies, keeps the approval and removes the journal. Both directions are safe to repeat and never create duplicate links, jobs or routes. A journal that is a symlink, has the wrong mode, is malformed, carries unknown fields or phases, has an invalid plan or covers a generation that is not active is refused (`77`, `withdrawal-unsafe`) without changing the delivery. `--check` validates the journal read-only and never reconciles it.

Commit folders with their manifest stay for at least 30 days; older ones are pruned, and only folders that have our manifest. Before pruning a generation, sync observes active readers through `/proc` on Linux or `lsof` on macOS; a reader holding the folder, manifest, service manifest or private copy refuses pruning with `unsafe` (`77`, `generation in use`, action `retain until reader finishes`), keeping the old generation and the current delivery until the reader ends. A commit folder already on disk is reused when its tree matches the sources (compared directly for commits without tool-dependent entries, without copying a new stage); otherwise the sync stops (`settings`, exit `78`) without overwriting it. Links are still checked and changed keys are still rotated.

## Links and removal

The agent home is touched only through `UG::Links` (owner BatchMode SSH to `127.0.0.1` as `account.name`, key from `login_keys`, pinned host key, `<folder>/bin/ug-link`). The desired map is home-relative target -> absolute store path through `current` (or `keys/<name>`). Links are applied before `current` switches; if the switch fails, links are rolled back. On every real sync Links is called even when both maps are empty, so the receiver still runs its wall check.

Sync compares the candidate with the protected record of the last accepted placement and service set. A missing `places.yml` or `services.yml`, an empty list, or an omitted placement or service entry is a withdrawal: without an owner approval the sync refuses with `settings` (`78`), names the missing declaration (`restore places.yml or approve withdrawal`) or `withdrawal not approved` (`record explicit owner withdrawal`), and keeps the prior delivery, links, jobs and routes. A tool `state: absent` removal without confirmation refuses with `refused` (`2`), id `confirmation`, message `confirm the removal` and action `confirm the removal with the previewed plan id`, also keeping the prior delivery. A missing `tools.yml` is always refused (`78`, `missing tools.yml`, `restore tools.yml`).

Old manifests without the `had_services` flag are migrated conservatively. When the previous services manifest `<data>/services/<active>.json` exists, its service list is still compared and removals need approval as usual. When it is missing and the old manifest does not say `had_services: false`, the old service history is unknown: a candidate that has `services.yml` is refused (`78`, `service history is unknown`, `restore the previous services manifest before delivering`) and a candidate without `services.yml` is treated as a withdrawal (`missing services.yml`) that needs the owner approval described below. A manifest that says `had_services: true` with no previous services manifest likewise refuses with `the previous services manifest is missing`. New manifests always write `had_services`, so the unknown state does not persist.

The owner previews with `ug-sync --check --config <host.yml>`: the result, including `--json`, lists the exact typed removals (`place:<destination>` or the original source identity for a destinationless place, and `service:<name>`), any remaining `dependents`, and a 64-hex plan ID bound to the installation, source binding and its `source_id`, branch, active generation, candidate digest and sorted removal set. `ug-setup --config <host.yml> --approve-withdrawal <plan-id>` rechecks the preview, refuses remaining dependents with `2` (`dependent items remain`), and writes one pending approval in protected host state; exit `0` means recorded, not delivered. A withdrawal plan is separate from a source binding change: if the source binding itself is new, changed or unapproved, sync refuses with `78` (`source-binding`) and the old binding, manifest, links and delivery stay in place until the owner approves the binding with `ug-setup --approve-source <plan-id>` and a valid sync delivers. Under the sync lock the plan is recomputed: missing, stale, replayed or mismatched approval returns `78` (`withdrawal not approved`) and preserves the old delivery. An approved transition removes only its named links or services, consumes the approval, journals each phase and reconciles an interrupted transition on the next run; reconciliation is idempotent and keeps the old delivery when an uncommitted transition failed. The previous commit folder stays for 30 days. Unmanaged agent files are left alone. `moved` (result and `--json`, including check mode) holds only backups named `<to>.before-underground` for agent files moved aside; ordinary link creation, retargeting or removal is not reported as moved. Check mode still validates links but returns `moved: []` and writes no store, links or status.

## Refusals in this step

- `refused` (`2`): `prepare`.
- `unsafe` (`77`): symlink, hard link or special file in a source tree or tool source; a tool folder, release parent or ancestor writable by group or others or owned by another user; broken or redirected active tool link or version folder; `validator not isolated` (`hold change or approve isolated validator`) for root use, missing sandbox or program, or a repo-supplied or unknown validator; `generation in use`; `owner_only` overlap; unsafe store, data, manifest or key paths or modes; damaged `current` link; commit path that is a symlink or holds different content; undeclared or escaping write path, including traversal or a wrong tool or kind when `kind` is valid; runtime layout and write confinement by `UG::Places::Writable` with safe messages `write path is outside the declared data directories`, `data path outside assigned subdir`, `write path overlaps a protected path` and `data parent not trusted`; an invalid or escaping `to` destination (`to must be a plain relative path`, `correct places.yml`); a conflicting application user override of a host security rule (`host rule overrides user`, `remove conflicting override`); secret grant refusals `repo cannot grant`, `key not granted`, `mismatched audience`, `owner_only cannot be placed`, `grant revoked`, `secret value not allowed`, `operation not allowed` and `blanket proxy refused`.
- `settings` (`78`): invalid YAML or unknown fields (a broken `places.yml` says `not valid YAML`, `correct places.yml`); bad `from`/`values`/`requires_tool`/`validator` or tool place path; invalid, missing, unsafe or conflicting values files or unknown tokens; `invalid native setting` (`correct the named setting`) from a pinned schema validator; `validation failed` (`fix setting or hold change`) from a pinned tool validator; a `to` path with a reserved `.git` or `.ug-*` part; bad `state`/`cache`/`writes` or `recovery` declarations; duplicate or nested data directories or overlap with a protected `to` path (including links kept by held entries); missing source, branch or host config; missing `places.yml`, `services.yml` or `tools.yml` without approval; withdrawal not approved; source binding missing or changed without approval (`source-binding`); unknown or missing previous service history for an old manifest; missing or unreadable manifest for the current commit; key issues such as a missing/empty/open/symlinked key or key folder; invalid `secret_grants`, `validators` or `security_rules` host declaration including `operations` or `expires_at`.
- `validator-timeout` (`124`): a pinned validator ran longer than its host `seconds` limit (`hold change`); the previous delivery stays.
- `mixed-version-pair` (`1`): after publishing, the required tool generation or placed tool release does not match the delivered settings or the installed release; the previous delivery and links are restored. Action: `switch verified pair together`. No runtime catalog is read or written; verification uses the delivery manifest, exact `tools.yml` pins and the installed release.
- `refused` (`2`): `prepare`; withdrawal with remaining dependents (`dependent items remain`); an absent tool while a process is using `<root>/tools/<name>` (`in use`, `stop the consumer first`).
- `withdrawal-unsafe` (`77`): journal or approval path is not a plain owner file, has a symlink, does not match the protected mode, or the journal is malformed, unknown, out of date, mismatched with the active generation or does not match its stored manifests.
- `source-binding-unsafe` (`77`): the protected source binding file is tampered, linked, not owner-only or otherwise unsafe.
- `tools-invalid` (`78`): `tools.yml` breaks a rule; checked as a whole before any switch, leaving the old wish and the old store untouched.
- `services-invalid` (`78`): invalid [services.yml](services.md); nothing switches.
- `unreachable` (`69`): the links transport failed; the switch and manifest are left unchanged.
