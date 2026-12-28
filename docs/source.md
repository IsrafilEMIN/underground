# Source snapshots

`UG::Source` gives the sync one clean copy of the configured source at a commit. It runs as the owner and never checks out a working tree or runs repository hooks.

`UG::Source.validate_source!(source)` checks source syntax without touching the filesystem, for settings validation in `UG.config`. It accepts an absolute path, `file:///absolute/path`, an SSH or HTTPS URL, or an SCP-style `user@host:path`. Malformed URLs and credentials in HTTP or SSH URLs are refused with a generic message; hostnames and paths are never echoed.

## Settings

```yaml
source: git@github.com:owner/agent-config.git
branch: main
git_auth: /Users/owner/.ssh/id_ed25519
```

- `source`: an SSH or HTTPS Git URL (`ssh://`, `git@host:path`, `https://`), an explicit local `file:///absolute/path.git` URL, an absolute local Git checkout (with exactly one remote), or a plain local folder (which must not name a branch and is not a Git checkout).
- `branch`: the branch to fetch. Required for Git sources and used exactly: any explicit valid name such as `main`, `next` or `release-test` is accepted, with no fixed branch and no guess or substitute. A missing branch is refused. A plain local folder must omit `branch`.
- `git_auth`: optional absolute owner SSH identity file. When set, only that identity is offered. It must be a plain file owned by the owner with no group or other permissions, in a folder that other accounts cannot write or replace (a link is refused). Otherwise sync refuses with exit `77`, id `source-credential`, `owner credential refused` and `ask the owner`, without falling back to another identity, agent keys or a guessed credential.

A local Git checkout must have exactly one remote. Zero remotes or more than one remote is refused as a settings error; `origin` is not preferred and no remote is chosen for you. A relative remote path is expanded against the checkout; `~` and control characters in a remote are refused with `the local source remote is not valid`. The selected local Git checkout or plain folder, and every file and folder inside it, must be owned by the owner or root, must not be a link (including `.git`), and must not be writable by group or others; otherwise sync refuses with exit `77`, id `source-checkout`, `protected checkout ref refused` and `ask the owner`, before fetching or changing anything. Its checked-out branch, checked-out files, uncommitted changes and untracked files are not trusted or delivered; only the explicit `branch` from host.yml is fetched from the resolved remote, with no branch guess, fallback or substitute, and the remote branch tip is the snapshot. A Git failure never falls back to treating the checkout as a plain folder. A local folder that is not a Git repository is copied as a snapshot with an identifier `local-<sha256>`; it is allowed only without a branch in the settings. Git authentication stays local.

For a portable local remote, use a bare repository with an explicit URL:

```yaml
source: file:///Users/owner/agent-config.git
branch: next
```

Only `file:///absolute/path` is accepted; a host part is refused. Explicit URL sources (including `file:///`) keep the `git-url` mode and need no stored binding.

## Source binding

Local path sources are bound to protected owner data in `<folder>/owner/source-binding.json` (the `data` folder passed to `UG::Source`). The file is owner-only mode `0600`, is never read from the repository, and records the normalized selection in this key order:

- `format` (`1`), `installation` (`SHA256("#{owner}:#{name}@#{folder}")`), `mode` (`local-git` or `folder`), `source` (absolute normalized local path), `remote` (resolved absolute URL or path for `local-git`, `null` for `folder`), `branch` (explicit branch for `local-git`, `null` for `folder`), `source_id`.
- `plan_id` (64 hex) and `approved_at` (non-empty printable string).

For local modes, `source_id` is `SHA256(JSON.generate([mode, source, remote, branch]))`. Explicit URL sources keep the older `SHA256(JSON.generate([source, branch]))` formula. `plan_id` is `SHA256(JSON.generate({format, installation, mode, source, remote, branch, source_id}))` in that key order.

Binding states:

| State | When | Behavior |
|---|---|---|
| `explicit` | mode is `git-url` | No stored binding is required; no approval or plan. |
| `plain-folder` | mode is `folder` and no binding is stored | No approval is required; the first successful delivery auto-records the binding. |
| `approval-required` | mode is `local-git` and no binding is stored | Preview shows the resolved remote and commit; no delivery until the owner approves the plan. |
| `bound` | a stored binding matches all core fields | Sync proceeds without a new prompt. |
| `changed` | a stored binding differs in installation, mode, source, remote, branch or `source_id` | `changes` lists the differing fields; sync refuses until the owner approves the new plan. |

The owner previews a local source without publishing:

```bash
ug-sync --check --config ~/.config/underground/host.yml --json
ug-setup --config ~/.config/underground/host.yml --approve-source <plan-id>
```

The preview fetches and validates the root declarations (`places.yml`, `services.yml`, `tools.yml` as applicable) and shows the `source_binding` document with `status`, `changes`, `requires_approval`, `plan_id`, `format`, `installation`, `mode`, `source`, `remote`, `branch`, `source_id`, `commit`, plus the candidate `commit`, `placed`, `held` and `withdrawal`. It does not write `source-binding.json`, the config store, a manifest or the active `current` link, and it never reads or echoes untracked files or secrets from the checkout. `UG::Source.preview` (used by setup checks) works in a temporary owner folder and leaves owner data unchanged; scheduled `ug-sync --check` may refresh `<data>/fetched` but publishes nothing.

A first `local-git` connection binds the resolved single remote on approval. A plain folder is a distinct mode, not a fallback for Git failure; its first successful delivery auto-records the folder binding. Changing the remote, branch, mode, source path or installation requires explicit owner approval, including replacing a folder with a Git checkout or a Git checkout with a folder. After approval alone, the old delivery stays active until a valid sync delivers the new commit. Missing or mismatched approval refuses with exit `78`, id `source-binding` and the next step `run ug-sync --check, then approve the source binding with ug-setup --approve-source <plan-id>`; the old binding, manifest and delivery stay in place. A tampered or unsafe binding file refuses with exit `77`, id `source-binding-unsafe`.

`ug-setup --check` prints the same preview (`mode`, resolved `remote`, `branch`, `commit`, placed/held counts, root declaration check, status, plan id and approve command). `ug-setup --approve-source <plan-id>` rechecks that preview with the same `UG::Source` methods, writes only the protected binding file and exits `0` when recorded; delivery still happens on the next valid sync. Setup, validation (`sync.rb --validate`) and scheduled sync share these source rules and agree on mode, resolved remote, branch and `source_id`.

## API

```ruby
source = UG::Source.new(config, data)
result = source.with_snapshot(previous_commit) do |absolute_dir, commit|
  # read absolute_dir, return any value
end
binding = source.binding
status = UG::Source.binding_status(config, data: data)
preview = UG::Source.preview(config, data: data)
stored = UG::Source.read_binding(data)
UG::Source.approve_binding(data, preview_json, plan_id)
```

- `data` is the owner data folder. Git metadata and temporary snapshots live under `<data>/fetched` (mode `0700`). The binding file is `<data>/source-binding.json`.
- `previous_commit` is `nil` on the first run or after an explicit source change. When it is given, the fetched commit must descend from it; a rewritten or rolled-back branch is refused and the previous commit is kept.
- The snapshot folder is removed when the block returns or raises. The block result is returned.
- `binding_state(binding, stored)`, `binding_preview(binding, state, commit:)` and `approved_binding_doc(preview_json, plan_id)` expose the same states and plan checks to setup and sync.
- `source.unpushed` is `true` if the configured local Git checkout has `refs/heads/<branch>` with commits absent from the fetched branch (ahead or diverged). It is `false` for a behind checkout, dirty files only, a missing local branch, a plain folder, and every URL source.
- `ug-sync` holds the exclusive run lock; `UG::Source` keeps no second lock.

## Safety and errors

Every Git call is non-interactive (`BatchMode`, no terminal prompt, no SSH config, no forwarded agent, host-key checking on) and limited to 60 seconds; a timed-out process group is killed. SSH sources inherit the owner's `SSH_AUTH_SOCK` so a passphrase key in the login keychain works, with `ForwardAgent=no`; HTTPS and file sources do not receive it. Git hooks are disabled, global and system Git config are ignored, and only the needed protocols are allowed. Secret and private paths are never placed in error text.

Git trees with symlinks, submodules, `.git` or `.ug-` path components (matched case-insensitively) or unsafe paths are refused. Plain folders with symlinks or special files are refused.

| Code | id | When |
|---:|---|---|
| 1 | `source-failed` | Git or snapshot work failed |
| 2 | `source-rewritten` | `previous_commit` is not an ancestor of the fetched commit |
| 2 | `source-previous` | `previous_commit` is not a commit id |
| 69 | `source-unreachable` | fetch failed (network, login, remote) |
| 77 | `source-unsafe` | link, submodule, special file or unsafe path in the source |
| 77 | `source-checkout` | selected local Git checkout or folder is a link, not owned by the owner or root, or writable by group or others (`protected checkout ref refused`) |
| 77 | `source-credential` | `git_auth` is a link, not a private owner file, or in a folder another account can write or replace (`owner credential refused`) |
| 77 | `source-binding-unsafe` | binding file is tampered, unsafe, linked or not owner-only |
| 78 | `source-settings` | invalid source, branch, path, `git_auth`, missing local path, missing/multiple remotes, invalid remote or plain folder with branch |
| 78 | `source-branch-missing` | the configured branch does not exist on the remote |
| 78 | `source-binding` | missing, stale or mismatched source binding approval, or changed source binding not approved |
| 124 | `source-timeout` | a Git command exceeded the 60 second limit |

## Limits

- Source changes are decided by the stored source binding plus the caller's stored manifest; this class compares history only against the `previous_commit` it is given.
- A local Git checkout must have exactly one remote; zero or multiple remotes are refused, with no `origin` preference or fallback. A relative remote resolves against the checkout; `~` and control characters are refused.
- A local Git checkout is read for `unpushed` by refs only; dirty and untracked files are never delivered or reported.
- A plain folder's identifier is a content hash, not a Git commit; no history check applies to it. It is a distinct mode with its own auto-recorded binding and is never used as a fallback for Git failure.
- `SSH_AUTH_SOCK` is passed only for SSH transports and never forwarded to the remote host.
- A local checkout's current branch, working tree and local refs never select the branch or credential; the explicit host.yml branch is fetched from the resolved remote. A bad `git_auth` or group/other-writable local source is refused, never ignored or replaced.
