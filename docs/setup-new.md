# Set up the `underground` account

This page covers step 1 (the empty agent account) and step 2 (sync, status and alerts). Setup runs as the owner without root; only the short staged root part uses `sudo`.

## host.yml

The owner keeps one file for example at `~/.config/underground/host.yml`. Setup reads it and installs a normalized copy at `/opt/underground/owner/host.yml` (owner, mode `600`); it never writes to `~/.config` and never gives the config to the agent.

```yaml
account:
  name: underground
  owner: your-login
  folder: /opt/underground
  login_keys:
    - ~/.ssh/id_ed25519.pub
source: https://example.com/config.git
branch: next
every: 60
```

Account fields: `name` (default `underground`), `owner` (default: the invoking user), `folder` (default `/opt/underground`), `login_keys` (public key files; `~` is the owner home).

Sync fields, all validated together:

- `source`: required for sync; a git SSH or HTTPS address, or an absolute local Git repository path with a remote.
- `branch`: required and must be exactly `next` for this installed profile. Never falls back to `main` or a local folder.
- `every`: sync interval in seconds, default `60`.
- `log_days`: default `30`.
- optional `git_auth`, `key_dir`: absolute owner paths (`~` allowed).
- optional `alert`: argv array of strings whose first entry is an absolute command.
- optional `secrets`: mapping of names to absolute paths.

An unknown field, a missing or wrong value, or a field of a later step (`modules`, `guard_extra`, `proxy_port`, `env_keys`) is refused with exit `78`. Config validation is `/usr/bin/ruby core/lib/sync.rb --validate PATH`; setup runs it on the owner side and again on the staged root copy, and the root part checks that the normalized account, owner, folder and keys match the staged account values.

## The forms

```bash
# step 1: account only, no source
core/bin/ug-setup --config ~/.config/underground/host.yml --check
core/bin/ug-setup --config ~/.config/underground/host.yml
# step 2: add sync to the existing account (source and branch: next configured)
core/bin/ug-setup --config ~/.config/underground/host.yml --check
core/bin/ug-setup --config ~/.config/underground/host.yml
core/bin/ug-setup --config ~/.config/underground/host.yml --prove
core/bin/ug-setup --config ~/.config/underground/host.yml --remove-sync
core/bin/ug-setup --config ~/.config/underground/host.yml --remove
```

- `--check` runs as the owner without root. It changes nothing and prints the full list and every refusal visible without root. A `source` config with no installed account is refused (`2`); run setup once without `source` first.
- Install without `source` creates the account. Install with `source` needs that existing account and only adds sync from a stopped or never-installed state; it does not rewrite the user, keys, SSH file, SSH group or firewall, and still prints the account and wall checks plus the sync checks. While sync is installed and active (its runtime record lines exist), install refuses an in-place update with `2` before any write: run `--remove-sync` first, then install again with the `source` config to update. It ends `PASS`, `OPEN <steps>` (`76`) or `FAIL <step>`.
- `--prove` without `source` needs an empty install (run `--remove` first), then proves install, remove and reinstall. With `source` it needs the existing account, keeps it installed, installs sync, proves account and sync, compares the live side, removes the sync runtime only, compares, reinstalls sync, compares, and leaves the account and sync in place with `PASS`.
- `--remove-sync` removes only the sync runtime: it unloads and deletes the LaunchAgent and deletes `/opt/underground/bin`, `/opt/underground/lib` and `/opt/underground/owner/host.yml`. It keeps `/opt/underground/owner` data, `/opt/underground/config` commit folders and the `current` symlink, `/Users/Shared/underground-status`, links in the agent home and the record marker lines (`syncowner`, `syncconfig`, `syncstatus`). The previous active config stays reachable from links; sync setup never removes `config/current`. The account stays installed. Running install again with `source` re-enables sync from that marker and keeps fast-forward from the previous active commit. A second `--remove-sync` with only the markers left ends `PASS` only after verifying that no plist, loaded LaunchAgent, `bin`, `lib` or `host.yml` remains; leftover runtime files or a loaded agent make it refuse (`77`) instead of reporting a clean state.
- `--remove` takes back the whole account only when no sync or retained sync marker exists; with sync or retained sync data it refuses (`77`). An account-only config (no `source`) is refused (`2`) while sync or its markers exist; use the `source` config or `--remove-sync`.
- `--config` prints the list, asks for one `sudo` password, copies itself and its values into a root-only folder with printed SHA-256 hashes, applies the steps and prints the proof. The last line is `PASS`, `OPEN <steps>` (exit `76`, the installation stays) or `FAIL <step>`.
- `core/bin/ug-setup help exits` prints the shared exit-code table.

## What it touches

Account (step 1):

- User `underground`: standard, hidden, no usable password, home `/Users/underground` mode `700`.
- Folder `/opt/underground`: root, mode `755`, with `authorized_keys/underground` and `record`.
- `/etc/ssh/sshd_config.d/021-opt-underground.conf`: one `Match User underground` block, closed by `Match all`; tested in a copy of the whole SSH configuration before it is placed, and again after.
- Group `com.apple.access_ssh`: adds only `underground`. The group is not created if it is missing. Its `NestedGroups` and `GroupMembers` are compared before and after (except the new user's own UUID), and the owner and live user membership are checked after add and remove.
- `/private/var/run/ug-setup-second.lock`: an empty file, so that only one run is active. It stays after `--remove` and is gone after a restart.
- pf anchor `com.apple/opt-underground`: UDP `8378` only from and to the Tailscale networks, block the rest. Loaded once with `pfctl -a`; there is no service, so it is gone after a restart.
- Walls: `underground` cannot list the owner home or `/Users/ugagent`, and `ugagent` cannot list `/Users/underground`.

Sync (step 2, only when `source` is configured and the account exists):

- `/opt/underground/owner`: owner, mode `700` (data, logs, fetched copy). `/opt/underground/owner/host.yml`: owner, mode `600`, normalized settings.
- `/opt/underground/config`: owner, mode `755` (protected store).
- `/opt/underground/bin`: root-owned, mode `755`, commands mode `555`: `ug-sync`, `ug-status`, `ug-log`, `ug-secret`, `ug-link`.
- `/opt/underground/lib`: root-owned, mode `755`, files mode `444`: `sync.rb`, `source.rb`, `places.rb`, `links.rb`, `messages.rb`, `exit-codes`, and `known_hosts`. `known_hosts` is the Mac public ed25519 host key from `/etc/ssh/ssh_host_ed25519_key.pub` as a plain `127.0.0.1 ssh-ed25519 ...` line; a missing or bad key refuses before any change.
- `/Users/Shared/underground-status`: owner, mode `755`, inside the root-owned sticky `/Users/Shared`; published status is `underground.json` written by sync.
- `/Users/<owner>/Library/LaunchAgents/underground.sources.plist`: owner LaunchAgent `underground.sources` in the real owner `gui/<uid>` domain. It runs `/usr/bin/ruby /opt/underground/bin/ug-sync --config /opt/underground/owner/host.yml`, with `RunAtLoad`, `StartInterval` equal to `every`, and log `/opt/underground/owner/sources.log`. Setup does not start a sync by hand. After bootstrap it checks `launchctl` bootstrap exit and waits up to 180 seconds for positive proof that the RunAtLoad job ran and exited `0` (`runs` at least 1 and a zero `last exit code`/`last exit status`; missing fields are not accepted) together with a new valid published status. A fresh status is proven by a changed file inode from the atomic rename, valid format-1 `ok` JSON with no messages, and a `delivered commit` fact holding a 40-hex commit; invalid JSON, a missing commit, an attention status and an unchanged stale status are rejected. A failed first run fails setup and rolls back the new sync runtime; the sync exit code is propagated when it is `69`, `75`, `77` or `78` (`1` otherwise). Before booting a job out it waits up to 180 seconds while a sync is still running.
- Existing paths with a sync name are refused unless the record names them; a sync folder holding unknown files and a non-sticky `/Users/Shared` are refused. Existing sync folders are accepted only with the exact expected owner and mode recorded by an earlier setup; setup never changes the owner or mode of an existing folder. A new folder is made with one atomic `mkdir` that fails if the path already exists, and undo removes a folder only when setup created it in that run. None of the live installation paths are changed.

## Live comparison and rollback

Every record line is written before its step. Ctrl-C, TERM or HUP takes back this run (or finishes a removal) and compares the live side again. A failed sync install restores the account record and removes the sync items it made; retained sync data that already has files stays with its marker instead of being deleted. If undoing a sync item fails (for example the LaunchAgent cannot be unloaded), its record line stays and the remaining sync runtime items are kept too, so the record still describes what is on disk and `--remove-sync` can finish the cleanup later.

Before and after, the live installation is compared read-only: code, `/Users/<owner>/.local/bin`, `/Library/Underground/ssh`, launchd plists (`com.underground.*`), sudo and SSH files, the installed sync, the owner data folder (names, sizes, hashes; `password` and keys only same or changed), live service state (pid only for plists with `KeepAlive`; owner services read from `gui/<uid>`), live anchor rules, group membership and `sshd -T`. Files the live sync writes itself (`carly/`, `fetched/`, `engine-models.json`, lock files, `backup/last`, `delivered`, `config-checked`, `tools-69-since`, status files) are moving and not compared. Non-regular files are never hashed. An unreadable snapshot stops the run. On a difference the comparison looks again after 5 seconds and prints both looks before failing.

The owner side refuses a `core/` tree owned by another user or writable by group/others, fixes `PATH` before staging and `sudo`, and only passes `SSH_AUTH_SOCK` when it is an owner socket in a safe parent directory. The root part never reads settings from owner paths: it validates the staged normalized JSON and only writes single files or top-level folders, never recursively as root in a writable folder.

## How to take it back

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --remove-sync
```

This unloads and deletes `underground.sources.plist` and removes `/opt/underground/bin`, `/opt/underground/lib` and `/opt/underground/owner/host.yml`. Data under `/opt/underground/owner`, store commit folders and the `current` symlink under `/opt/underground/config`, `/Users/Shared/underground-status` and agent-home links stay untouched with the record markers. To enable sync again, run install with the `source` config; the previous active commit remains available for fast-forward. A full account removal is refused while sync or those markers remain; the account-only removal below applies when no sync was ever installed:

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --remove
```

It clears the anchor with an empty rule set in its own anchor only, removes only `underground` from `com.apple.access_ssh`, deletes `/etc/ssh/sshd_config.d/021-opt-underground.conf`, deletes the recorded files under `/opt/underground`, removes or moves the home and deletes the user. If the record or the folder contains a file it did not make, it refuses and removes nothing. A second install after removal works.
