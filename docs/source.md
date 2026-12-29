# Source snapshots

`UG::Source` gives the sync one clean copy of the configured source at a commit. It runs as the owner and never checks out a working tree or runs repository hooks.

`UG::Source.validate_source!(source)` checks source syntax without touching the filesystem, for settings validation in `UG.config`. It accepts an absolute path, `file:///absolute/path`, an SSH or HTTPS URL, or an SCP-style `user@host:path`. Malformed URLs and credentials in HTTP or SSH URLs are refused with a generic message; hostnames and paths are never echoed.

## Settings

```yaml
source: git@github.com:owner/agent-config.git
branch: main
git_auth: /Users/owner/.ssh/id_ed25519
```

- `source`: an SSH or HTTPS Git URL (`ssh://`, `git@host:path`, `https://`), an explicit local `file:///absolute/path.git` URL, an absolute local Git repository path (with a remote), or a plain local folder.
- `branch`: the branch to fetch. Required for Git sources and used exactly: an explicit valid name such as `main`, `next` or `release-test`. A missing branch is refused, never guessed or replaced by another branch. A plain local folder must omit `branch`.
- `git_auth`: optional absolute owner SSH identity file. When set, only that identity is offered.

A local Git repository path reads its remote (`origin`, or the first remote) and fetches the configured branch from it. Its checked-out files, uncommitted changes and unpushed commits are not delivered; the remote branch tip is the snapshot. A local folder that is not a Git repository is copied as a snapshot with an identifier `local-<sha256>`; it is allowed only without a branch in the settings.

For a portable local remote, use a bare repository with an explicit URL:

```yaml
source: file:///Users/owner/agent-config.git
branch: next
```

Only `file:///absolute/path` is accepted; a host part is refused.

## API

```ruby
source = UG::Source.new(config, data)
result = source.with_snapshot(previous_commit) do |absolute_dir, commit|
  # read absolute_dir, return any value
end
```

- `data` is the owner data folder. Git metadata and temporary snapshots live under `<data>/fetched` (mode `0700`).
- `previous_commit` is `nil` on the first run or after an explicit source change. When it is given, the fetched commit must descend from it; a rewritten or rolled-back branch is refused and the previous commit is kept.
- The snapshot folder is removed when the block returns or raises. The block result is returned.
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
| 78 | `source-settings` | invalid source, branch, path or `git_auth` |
| 78 | `source-branch-missing` | the configured branch does not exist on the remote |
| 124 | `source-timeout` | a Git command exceeded the 60 second limit |

## Limits

- Source changes are decided by the caller's stored manifest/source binding; this class compares history only against the `previous_commit` it is given.
- A local Git checkout is read for `unpushed` by refs only; dirty files are never reported.
- A plain folder's identifier is a content hash, not a Git commit; no history check applies to it.
- `SSH_AUTH_SOCK` is passed only for SSH transports and never forwarded to the remote host.
