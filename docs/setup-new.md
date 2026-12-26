# Set up the empty `underground` account

This page covers step 1: the agent user, its home, the owner's public keys, an SSH drop-in, a firewall anchor and the walls. It does not start any service or install any program for the agent.

## host.yml

The owner keeps one file for example at `~/.config/underground/host.yml`:

```yaml
account:
  name: underground
  owner: your-login
  folder: /opt/underground
  login_keys:
    - ~/.ssh/id_ed25519.pub
```

`name`, `owner` and `folder` use the values shown as defaults. `login_keys` lists public key files (`~` is the owner home). An unknown field is refused, and a field of a later step (`source`, `branch`, `every`, `git_auth`, `modules`, `guard_extra`, `alert`, `proxy_port`, `env_keys`) is refused with "not built yet". An empty value is refused. `ug-setup` exits `78` for these settings errors.

## The forms

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --check
core/bin/ug-setup --config ~/.config/underground/host.yml
core/bin/ug-setup --config ~/.config/underground/host.yml --prove
core/bin/ug-setup --config ~/.config/underground/host.yml --remove
```

- `--check` runs as the owner without root. It changes nothing and prints the full list and every refusal visible without root.
- `--config` prints the list, asks for one `sudo` password, copies itself and its values into a root-only folder with printed SHA-256 hashes, creates the account and prints the proof. The last line is `PASS`, `OPEN <steps>` (exit `76`, the installation stays) or `FAIL <step>`.
- `--prove` asks for one password and runs check, compare, install, proof, remove, compare, install again and compare, then prints one table: step, expected, real, result. It needs an empty install (run `--remove` first); the removal removes only what that run made.
- `--remove` asks for one `sudo` password and takes back exactly what `/opt/underground/record` names, including an incomplete record left by a killed run. If the home is not empty it is moved to `/Users/underground.removed-<date-time>`, owner root, mode `700`, and the path is printed; it stays until the owner deletes it.

`core/bin/ug-setup help exits` prints the shared exit-code table.

## What it touches

- User `underground`: standard, hidden, no usable password, home `/Users/underground` mode `700`.
- Folder `/opt/underground`: root, mode `755`, with `authorized_keys/underground` and `record`.
- `/etc/ssh/sshd_config.d/021-opt-underground.conf`: one `Match User underground` block, closed by `Match all`; tested in a copy of the whole SSH configuration before it is placed, and again after.
- Group `com.apple.access_ssh`: adds only `underground`. The group is not created if it is missing. Its `NestedGroups` and `GroupMembers` are compared before and after (except the new user's own UUID), and the owner and live user membership are checked after add and remove.
- `/private/var/run/ug-setup-second.lock`: an empty file, so that only one run is active. It stays after `--remove` and is gone after a restart.
- pf anchor `com.apple/opt-underground`: UDP `8378` only from and to the Tailscale networks, block the rest. Loaded once with `pfctl -a`; there is no service, so it is gone after a restart.
- Walls: `underground` cannot list the owner home or `/Users/ugagent`, and `ugagent` cannot list `/Users/underground`.
- Every record line is written before its step. Ctrl-C, TERM or HUP takes back this run and compares the live side again.
- Before and after, the live installation is compared read-only: code, `/Users/<owner>/.local/bin`, `/Library/Underground/ssh`, launchd plists, sudo and SSH files, the installed sync, the owner data folder (names, sizes, hashes; `password` and keys only same or changed), live service state (pid only for plists with `KeepAlive`; owner services read from `gui/<uid>`), live anchor rules, group membership and `sshd -T` for the owner and `ugagent`. Files the live sync writes itself (`carly/`, `fetched/`, `engine-models.json`, lock files, `backup/last`, `delivered`, `config-checked`, `tools-69-since`, status files) are moving and not compared. Non-regular files are never hashed. An unreadable snapshot stops the run. On a difference the comparison looks again after 5 seconds and prints both looks before failing.
- The owner side refuses a `core/` tree owned by another user or writable by group/others, fixes `PATH` before staging and `sudo`, and only passes `SSH_AUTH_SOCK` when it is an owner socket in a safe parent directory. The folder is created atomically with its first record line; a failed remake takes back the files and anchor it re-made.

## How to take it back

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --remove
```

It clears the anchor with an empty rule set in its own anchor only, removes only `underground` from `com.apple.access_ssh`, deletes `/etc/ssh/sshd_config.d/021-opt-underground.conf`, deletes the recorded files under `/opt/underground`, removes or moves the home and deletes the user. If the record or the folder contains a file it did not make, it refuses and removes nothing. A second install after removal works.
