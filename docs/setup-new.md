# Set up the `underground` account

Setup creates an empty agent account first. Adding a source enables sync, status, optional alerts and the [tool installer](tools.md). It also installs the [service runner](services.md). Declared services start off. Setup runs as the owner; only the staged root part uses `sudo`.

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

- `source`: required for sync; a Git SSH or HTTPS address, an explicit `file:///absolute/path.git` URL, an absolute local Git checkout with exactly one remote, or a plain local folder (which is not a Git checkout). A local Git checkout with zero or multiple remotes, an invalid or `~`/control-character remote, or a missing path is refused (`78`, `source-settings`); a relative remote path is expanded against the checkout. Git failure never falls back to treating a checkout as a plain folder.
- `branch`: required for Git sources (including a local Git checkout); any explicit valid branch name such as `main`, `next` or `release-test` is accepted, never guessed or replaced by another branch. A plain local folder source must omit `branch`.
- `every`: sync interval in seconds, default `60`.
- `log_days`: default `30`.
- optional `git_auth`, `key_dir`: absolute owner paths (`~` allowed).
- optional `alert`: argv array of strings whose first entry is an absolute command.
- optional `secrets`: mapping of names to absolute paths.
- optional `secret_grants`: host-only mapping of opaque key names to `{file, audience, access, operations, expires_at}` for readable `key:<name>` placements and mediated owner actions; `file` is an absolute or `~` path and defaults to `key_dir/<name>`, `audience` defaults to `account.name`, and `access` is `readable`, `mediated` or `owner_only`. `operations` is an optional map of permitted action names to fixed owner argv lists, and `expires_at` is an optional UTC timestamp. Repos cannot grant or change grants; revocation state lives in `<folder>/owner/secret-state.json`; see [places](places.md).
- optional `proxy_port`: the single shared Tailscale Serve HTTPS port for service routes, an integer from 1 to 65535. It has no implicit default during coexistence: when omitted, no service route is applied. Services with a `route:` need an explicit port, and while the live installation is present setup refuses a `proxy_port` equal to a live port (`22`, `8377`, `443`); use another port until the old account is switched off.

An unknown field, a missing or wrong value, or a field of a later step (`modules`, `guard_extra`, `env_keys`) is refused with exit `78`. Config validation is `/usr/bin/ruby core/lib/sync.rb --validate PATH`; setup runs it on the owner side and again on the staged root copy, and the root part checks that the normalized account, owner, folder and keys match the staged account values.

## The forms

```bash
# step 1: account only, no source
core/bin/ug-setup --config ~/.config/underground/host.yml --check
core/bin/ug-setup --config ~/.config/underground/host.yml
# Add sync and the installer to the existing account (source and branch configured)
core/bin/ug-setup --config ~/.config/underground/host.yml --check
core/bin/ug-setup --config ~/.config/underground/host.yml
core/bin/ug-setup --config ~/.config/underground/host.yml --repair-firewall-loader
core/bin/ug-setup --config ~/.config/underground/host.yml --prove
core/bin/ug-setup --config ~/.config/underground/host.yml --approve-withdrawal <plan-id>
core/bin/ug-setup --config ~/.config/underground/host.yml --approve-source <plan-id>
core/bin/ug-setup --config ~/.config/underground/host.yml --remove-sync
core/bin/ug-setup --config ~/.config/underground/host.yml --remove
```

- `--check` runs as the owner without root. It changes nothing and prints the full list and every refusal visible without root. A `source` config with no installed account is refused (`2`); run setup once without `source` first. For a local path source config it also prints the [source binding preview](source.md#source-binding): `mode`, resolved `remote`, `branch`, candidate `commit`, placed/held counts, root declaration check, binding `status`, plan id and approve command. That preview validates the root declarations and commits without publishing, writing `source-binding.json`, or changing the store.
- Install without `source` creates the empty account (no staging user) and its protected boot firewall loader and LaunchDaemon plist, then activates `underground.firewall` in the system domain and verifies it before `PASS`. Install with `source` adds the staging user/group, sync and the installer and still leaves the agent account, keys, SSH file, SSH group and firewall unchanged. It refuses (`77`) unless `pf` is enabled and the test firewall anchor, loader and plist match the installed rules and `underground.firewall` is loaded and matching; see [Firewall gate](#firewall-gate-before-sync-and-tools). An existing step 1/2 account gains the staging user/group on that source install. To update, run `--remove-sync` first. Setup refuses an in-place update (`2`) before any write.
- `--repair-firewall-loader` is the explicit account-only repair for an existing installation whose protected firewall loader or LaunchDaemon plist, or their record lines, are missing. It needs a `host.yml` without `source`; a source config is refused (`2`), and so is a missing account. It adds only the missing `pfloader`/`pfdaemon` record lines and their two files, leaves the user, home, keys, SSH file, SSH group, `pf.conf`, anchor, sync and tools untouched, and never loads, unloads, enables or kickstarts a LaunchDaemon. It refuses (`77`) without changing anything when an existing loader or plist is not a plain matching file, a loader or plist exists without its record line, the record, user, home, keys, SSH file, group membership, `pf.conf`, anchor rules or owner home do not match the config, `pf` is disabled or unreadable, or `underground.firewall` is loaded (including after normal setup, so boot it out first). A successful repair leaves the repaired installation unloaded until account-only setup activates it or the system boots. The last line is `PASS` or `FAIL repair`.
- `--prove` without `source` needs an empty install (run `--remove` first), then proves install, remove and reinstall. With `source` it needs the existing account, keeps it installed, installs the staging user/group, sync and tools runtime, proves account (including the staging user), sync and tools, compares the live side, removes the sync and tools runtime only, compares, reinstalls runtime, compares, and leaves the account, staging user, retained data and runtime in place with `PASS`.
- `--approve-withdrawal <plan-id>` records one pending owner approval for the preview from `ug-sync --check --config <host.yml>`. It writes only `<folder>/owner/withdrawal-approval.json` (`0600`, owner only) and changes no delivery, link, job or route; exit `0` means recorded, not delivered. A stale plan id or a candidate with remaining dependents is refused (`78` or `2`), and a damaged or unknown journal stops the preview with `77` (`withdrawal-unsafe`) without writing an approval; a valid pending journal is left unchanged for the next non-check sync to recover.
- `--approve-source <plan-id>` records one owner approval for a local source binding from the preview in `ug-sync --check --json` (or `ug-setup --check`). Use it on the first `local-git` connection, which binds the single resolved remote and explicit branch, and whenever the checkout remote, configured branch, source path/mode or installation changes. Setup rechecks the preview with the same `UG::Source` methods as sync, refuses a missing, stale or mismatched plan (`78`, `source-binding`), and writes only `<folder>/owner/source-binding.json` (`0600`, owner only) on an existing installation (or stages it for the first install); exit `0` means recorded, not delivered. The old binding, manifest and delivery stay in place until a valid sync delivers. Explicit `git-url` sources and plain folders need no approval; the first successful delivery from a plain folder auto-records its `folder` binding, and switching between folder and Git or changing the source path or branch later requires `--approve-source`. An unsafe or tampered binding file is refused (`77`, `source-binding-unsafe`).
- `--remove-sync` stops both jobs and removes their runtime files. It keeps both accounts, the installed tools and the last delivered config. A second removal verifies that both jobs and their runtime files are gone.
- `--remove` takes back the whole account only when no sync, tool or retained marker exists; with sync/tools or their retained data it refuses (`77`). An account-only config (no `source`) is refused (`2`) while sync/tool markers exist; use the `source` config or `--remove-sync`. An account-only install never has a staging user, so its removal leaves no staging user or group behind.
- Before any write, removal refuses with `77` while services are enabled, recorded as running or still have applied jobs, routes or owner LaunchAgent files. Turn them off with `ug-switch`, run `ug-sync`, then remove sync.
- `--config` prints the list, asks for one `sudo` password, copies itself and its values into a root-only folder with printed SHA-256 hashes, applies the steps and prints the proof. The last line is `PASS`, `OPEN <steps>` (exit `76`, the installation stays) or `FAIL <step>`.
- `core/bin/ug-setup help exits` prints the shared exit-code table.

## Firewall gate before sync and tools

A source-enabled install or `--prove` checks the firewall in the staged root part while it holds the setup lock, before any sync or tools step. It requires `pf` enabled and the exact four generated rules for UDP `8378` in anchor `com.apple/opt-underground`, in order: pass on loopback, pass for the IPv4 tailnet `100.64.0.0/10`, pass for the IPv6 tailnet `fd7a:115c:a1e0::/48`, then block return for the rest. Rules are compared after normalizing pfctl output: `port = 8378` equals `port 8378`, and trailing `keep state`, trailing whitespace and blank lines are ignored. This is the coexistence test policy: the test anchor stays UDP `8378`, the live anchor `com.apple/underground` and its ports `22`, `8377`, `443` stay unchanged, and the separate production policy is described under [Production firewall policy and evidence](#production-firewall-policy-and-evidence).

If `pf` is off, its status or rules cannot be read, or rules are missing, extra or out of order, preflight exits `77` before setup changes the account or jobs. Setup checks again before each launch attempt for `underground.sources` and `underground.tools`. A failure then stops that attempt with `77`. Earlier steps can already have run. This check does not stop an existing job or monitor later launches by macOS. It also verifies the protected firewall loader and loaded daemon: if `/opt/underground/pf-load` or `/Library/LaunchDaemons/underground.firewall.plist` is missing or damaged, including a changed interval, or `underground.firewall` is unloaded or its loaded job does not match the protected loader and plist, it exits `77` with `policy lost after restart` and `restore loader then retest`. When those two items are missing on an existing installation, repair only their missing record lines and files with `ug-setup --config <host.yml> --repair-firewall-loader` using a config without `source`. Repair never loads, unloads, enables or kickstarts a LaunchDaemon. It refuses mismatched existing files, account state, config, firewall state or a loaded `underground.firewall` daemon (including after normal setup, so boot it out first) rather than overwriting them, and leaves the repaired installation unloaded until account-only setup activates it or the system boots. Restore mismatched items by hand or use the matching config first.

If you see `restore firewall before exposure`, keep remote access closed. Have the owner verify the saved `pf.conf` in the account installation folder against the rules above, resolve any conflict and restore the test anchor with `pf` enabled before retrying. Do not overwrite unknown rules or change the live `com.apple/underground` anchor. Source setup never reloads the firewall.

Account setup also installs a protected boot loader for the test anchor. `/opt/underground/pf-load` (root, mode `555`) checks the protected `pf.conf`, restores anchor `com.apple/opt-underground` when it is missing or changed, and verifies the exact normalized rules. `/Library/LaunchDaemons/underground.firewall.plist` runs it as root in the system domain with `RunAtLoad` and `StartInterval` `30`, so it runs at startup without desktop sign-in and checks the interval as well as the final state. After writing and checking those files, account-only setup runs `launchctl enable system/underground.firewall`, bootstraps with `launchctl bootstrap system /Library/LaunchDaemons/underground.firewall.plist` when the job is not already loaded, and runs `launchctl kickstart -k system/underground.firewall`. It then checks `launchctl print system/underground.firewall`: the loaded job must point to `/Library/LaunchDaemons/underground.firewall.plist`, run program `/opt/underground/pf-load` with `--root` and the install folder, and report a fresh run with exit code `0`; setup also verifies the anchor rules. A rerun accepts an already loaded matching job, skips `bootstrap` and kicks it again; a loaded job that does not match or was not recorded is refused (`77`).

Activation is refused (`77`) with takeback when activation is unsupported (non-macOS, missing `launchctl`, or an unsupported `launchctl` subcommand), `bootstrap` or `kickstart` fails, the loaded job identity mismatches, the loader run exits nonzero, required `launchctl print` fields are missing, or verification times out. Nothing stays loaded or on disk after a failed fresh install. `--remove` and failed-install takeback boot out only a matching loaded `underground.firewall` daemon before deleting its plist; a loaded mismatch is refused and not booted out.

If protection cannot be established (missing or damaged config, `pf` disabled, unreadable status or rules, load failure or rule mismatch), the loader exits `77`, prints the fault to stderr and `/var/log/underground.firewall.log`, and does not report success. Services stay gated on the start check above. This is offline setup with stand-in tests and no live activation. The production policy, fail-closed loader refusal and `ug-firewall` probe and evidence checks are stand-in tested only; production LaunchDaemon installation and live activation are not implemented or run. A real disposable boot and restart probe, real tailnet, LAN and internet clients, and actual Tern and Tailscale Serve pages and listener proof remain open evidence.

## Production firewall policy and evidence

The production policy is separate from the coexistence test anchor. Anchor `com.apple/opt-underground-prod` allows only tailnet SSH TCP `22`, Tern UDP `8377` and shared Tailscale Serve HTTPS TCP `443` from and to the Tailscale networks (`100.64.0.0/10`, `fd7a:115c:a1e0::/48`), allows loopback-local listeners on any port, and refuses LAN and internet traffic with a catch-all block:

```text
pass in quick on lo0 all
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 22
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8377
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8377
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443
block return in quick proto tcp from any to any port 22
block return in quick proto udp from any to any port 8377
block return in quick proto tcp from any to any port 443
block return in quick all
```

The production files in the account folder (`/opt/underground` by default) are `pf-production.conf` (root:wheel, mode `444`, exact rules with trailing newline) and `pf-load-production` (mode `555`, trusted/root owner, rendered in production mode). Before loading or verifying rules, the production loader runs `pfctl -v -s Anchors`; an unreadable anchor list faults `rule state unreadable for ...`, and a present coexistence test anchor `com.apple/opt-underground` or live anchor `com.apple/underground` faults closed with exit `77` and `exposure blocked`, naming `coexistence test anchor` or `live anchor` and loading nothing. Otherwise it keeps the existing owner, mode and content checks, disabled-`pf` fault, restore-and-verify behavior, and never enables `pf`, flushes rules or changes the live anchor. Coexistence leaves test anchor UDP `8378` and live ports `22`, `8377`, `443` unchanged; the production coexistence check also fails if the production ports contain `8378`.

`core/bin/ug-firewall` is read-only and changes no firewall state or accounts:

- `ug-firewall policy` prints the production rules and exits `0`.
- `ug-firewall probe [--root DIR]` (optional absolute root prefix) checks the production config and loader, enabled `pf`, coexistence (test and live anchors absent, no `8378` overlap) and exact normalized production anchor rules. It runs `tcp4`, `tcp6`, `udp4` and `udp6` listener scans, accepting only non-loopback listeners on `tcp 22`, `udp 8377` and `tcp 443`, requiring at least one non-loopback listener for each, and allowing loopback listeners on any port. It prints a `firewall-report 1` report with anchor, observed normalized rules, scan lines and listeners only on success; a refusal exits `77` and a scan timeout exits `124`.
- `ug-firewall evidence FILE` validates a report file with appended external evidence lines and prints `production firewall evidence accepted; nothing was changed` on success (`0`); rejection exits `1` and a timeout exits `124`.

Evidence requires a plain readable file (rejecting a symlink or missing file) whose first nonblank line is `firewall-report 1`, exactly one anchor line equal `com.apple/opt-underground-prod`, normalized rule lines equal to the production rules, exactly one `ok` scan line for each of `tcp4`, `tcp6`, `udp4`, `udp6`, listener lines passing the same listener rules, exactly one `ipv6 available|unavailable` line, exactly one running service line each `service ssh tcp 22 running`, `service tern udp 8377 running` and `service https tcp 443 running`, and path lines `path <tailnet|loopback|lan|internet> <addr> <4|6> <tcp|udp> <port> <allow|refused|timeout|silent|unknown>` covering each approved service over IPv4 (and IPv6 when `ipv6` is `available`) with tailnet and loopback `allow` and LAN and internet `refused`. It rejects any port `8378`, test anchor `com.apple/opt-underground`, live anchor `com.apple/underground` or `test-port` (`test ports are not production evidence`), stopped, missing, unknown or wrong-tuple service lines, a `silent` path (UDP silence is inconclusive), missing, duplicate or failed scans, unapproved external allows, missing required paths, wrong decisions and malformed input. Any scan or path timeout is checked first and rejected with `probe timed out; timeout is not closed` and exit `124`. Extra correctly refused local-only paths and loopback `allow` on local-only ports are accepted.

## What it touches

Account (step 1):

- User `underground`: standard, hidden, no usable password, home `/Users/underground` mode `700`.
- Folder `/opt/underground`: root, mode `755`, with `authorized_keys/underground`, `pf.conf`, `pf-load` and `record`.
- `/etc/ssh/sshd_config.d/021-opt-underground.conf`: one `Match User underground` block, closed by `Match all`; tested in a copy of the whole SSH configuration before it is placed, and again after.
- Group `com.apple.access_ssh`: adds only `underground`. The group is not created if it is missing. Its `NestedGroups` and `GroupMembers` are compared before and after (except the new user's own UUID), and the owner and live user membership are checked after add and remove.
- `/private/var/run/ug-setup-second.lock`: an empty file, so that only one run is active. It stays after `--remove` and is gone after a restart.
- `/opt/underground/pf-load`: root-owned protected loader, mode `555`, rendered in coexistence mode for `pf.conf` and `com.apple/opt-underground`, and `/Library/LaunchDaemons/underground.firewall.plist`: root-owned, mode `644`, label `underground.firewall` in the system domain with `UserName root`, `RunAtLoad`, `StartInterval` `30`, fixed `PATH` and log `/var/log/underground.firewall.log`. The loader checks ownership and mode of `pf.conf`, verifies its content against the protected rules, refuses a disabled or unreadable `pf`, restores the anchor with `pfctl -a`, and compares the loaded rules after normalizing. Every fault exits `77` with `exposure blocked` and a fault report; it never enables `pf`, flushes rules or changes the live anchor. Account-only setup enables, bootstraps when not already loaded and kickstarts this daemon in the system domain, then verifies the loaded job identity and a fresh exit-`0` run. `--remove` and failed-install takeback boot out a matching loaded daemon before deleting its plist; a loaded mismatch is refused and not booted out.
- pf anchor `com.apple/opt-underground`: UDP `8378` only from and to the Tailscale networks, block the rest. Loaded once with `pfctl -a` and restored and verified at boot and every 30 seconds by the protected loader above. Source setup never changes the firewall; it requires this anchor, loader, plist and a matching loaded daemon intact (see [Firewall gate](#firewall-gate-before-sync-and-tools)). The separate production policy (`com.apple/opt-underground-prod`, `pf-production.conf` and `pf-load-production`) has no installed LaunchDaemon/plist and is not activated; see [Production firewall policy and evidence](#production-firewall-policy-and-evidence).
- Walls: `underground` cannot list the owner home or `/Users/ugagent`, and `ugagent` cannot list `/Users/underground`.

Sync, tools and services (only when `source` is configured and the account exists):

- Staging user `_ugstage` and group `_ugstage`: own group, hidden, no usable password, shell `/usr/bin/false`, home `/var/empty`, uid and gid at least `400`, unique numbers, not in group `admin` and no group memberships by name, GUID (`GroupMembers`) or nested group (`NestedGroups`). It unpacks and tests programs without root access. An existing staging name not named by the record, an unsafe recorded staging account, a login shell, admin membership, extra members or low ids are refused before any change. It is created only by source-enabled setup (including on an existing step 1/2 account) and stays after `--remove-sync`. Do not remove a working staging account by hand; a broken one needs the manual repair below.
- `/opt/underground/wish`: owner, mode `755`; `/opt/underground/tools` and `/opt/underground/logs`: root, mode `755`. The wish holds the owner's tool request written by sync; the tool store holds installed versions and the installation result; only root can change the tool store and log. A retained wish file that is a link, not a plain file or not owned by the owner is refused (`77`) without deleting it.

- `/opt/underground/owner`: owner, mode `700` (data, logs, fetched copy). `/opt/underground/owner/host.yml`: owner, mode `600`, normalized settings. `/opt/underground/owner/source-binding.json`: owner, mode `600`, protected local source binding (approved `local-git` selection or auto-recorded plain folder binding).
- `/opt/underground/config`: owner, mode `755` (protected store).
- `/opt/underground/recovery`: root, mode `700`, protected recovery store separate from the config store; `/opt/underground/recovery.json`: root-owned, mode `644`, safe metadata written by trusted `ug-recover`, readable for status facts.
- `/opt/underground/bin`: root-owned, mode `755`, commands mode `555`: `ug-sync`, `ug-status`, `ug-log`, `ug-secret`, `ug-link`, `ug-tools`, `ug-recover`, `ug-install-tool`, `ug-run`, `ug-switch`, `ug-service`, `ug-client`.
- `/opt/underground/lib`: root-owned, mode `755`, files mode `444`: `sync.rb`, `source.rb`, `places.rb`, `links.rb`, `messages.rb`, `exit-codes`, `base.bash`, `tools.rb`, `tools-service.rb`, `recovery.rb`, `install-tool.bash`, `services.rb`, `switch.rb`, `guard.rb`, `client_adapter.rb` and `known_hosts`. `known_hosts` is the Mac public ed25519 host key from `/etc/ssh/ssh_host_ed25519_key.pub` as a plain `127.0.0.1 ssh-ed25519 ...` line; a missing or bad key refuses before any change.
- `/Library/LaunchDaemons/underground.tools.plist`: root-owned, mode `644`, in a root-owned `/Library/LaunchDaemons` not writable by group or others and without ACLs that grant extra rights (same for `/Library`). It starts `ug-tools` as root every 30 seconds; `ug-tools` checks the request again before calling `ug-install-tool`, and the installer does not restart existing sessions or services. The LaunchDaemon `underground.tools` has `UserName root`, `RunAtLoad`, `StartInterval` `30`, arguments `/opt/underground/bin/ug-tools --root /opt/underground`, log `/opt/underground/logs/ug-tools.log`, fixed `PATH`. It is enabled and bootstrapped in the system domain LAST, only after the owner sync agent's first valid status proof succeeds; a sync failure never starts the daemon. Before booting it out, setup waits while it is still running.
- `/Users/Shared/underground-status`: owner, mode `755`, inside the root-owned sticky `/Users/Shared`; published status is `underground.json` written by sync.
- `/Users/<owner>/Library/LaunchAgents/underground.sources.plist`: owner LaunchAgent `underground.sources` in the real owner `gui/<uid>` domain. It runs `/usr/bin/ruby /opt/underground/bin/ug-sync --config /opt/underground/owner/host.yml`, with `RunAtLoad`, `StartInterval` equal to `every`, and log `/opt/underground/owner/sources.log`. Setup does not start a sync by hand. After bootstrap it checks `launchctl` bootstrap exit and waits up to 180 seconds for positive proof that the RunAtLoad job ran and exited `0` (`runs` at least 1 and a zero `last exit code`/`last exit status`; missing fields are not accepted) together with a new valid published status. A fresh status is proven by a changed file inode from the atomic rename, a `delivered commit` fact holding a 40-hex commit, and either valid format-1 `ok` JSON with no messages or an attention status whose only message is the exact safe `held` message (`the sync held back N item(s)`); invalid JSON, a missing commit, any other attention status/message and an unchanged stale status are rejected. A failed first run fails setup and rolls back the new sync runtime; the sync exit code is propagated when it is `69`, `75`, `77` or `78` (`1` otherwise). Before booting a job out it waits up to 180 seconds while a sync is still running.
- Existing paths with a sync or tool name are refused unless the record names them; a sync/tool folder holding unknown files, a loaded `underground.tools` daemon or `underground.tools.plist` without a record line, a `/Library` or `/Library/LaunchDaemons` folder owned by another user, writable by group or others or carrying an ACL that grants extra rights, and a non-sticky `/Users/Shared` are refused. Existing sync/tool folders are accepted only with the exact expected owner and mode recorded by an earlier setup; setup never changes the owner or mode of an existing folder. A new folder is made with one atomic `mkdir` that fails if the path already exists, and undo removes a folder only when setup created it in that run. None of the live installation paths are changed. The owner sync writes a retained wish atomically from the current config (empty-list wish only for an explicit `tools: []`) before the daemon starts; a missing `tools.yml` after a prior list or retained wish is refused with `78` unless the owner restores it. Setup never unlinks a regular retained wish, and a failed re-enable leaves retained wish, tool store and logs unchanged.

## Live comparison and rollback

Every record line is written before its step. Ctrl-C, TERM or HUP takes back this run (or finishes a removal) and compares the live side again. An account-only install that fails after its daemon loads takes back that matching loaded `underground.firewall` daemon before deleting its plist and files; a loaded mismatch is refused and not booted out. A failed sync/tools install restores the account record and removes the staging account and runtime items it made; retained data that already has files stays with its marker instead of being deleted. If undoing a sync/tool item fails (for example the LaunchAgent or LaunchDaemon cannot be unloaded), its record line stays and the remaining runtime items are kept too, so the record still describes what is on disk and `--remove-sync` can finish the cleanup later. A retained wish/tool store/log in a failed re-enable is left untouched and the daemon is not left loaded.

Before and after, the live installation is compared read-only: code, `/Users/<owner>/.local/bin`, `/Library/Underground/ssh`, launchd plists (`com.underground.*`), sudo and SSH files, the installed sync, the owner data folder (names, sizes, hashes; `password` and keys only same or changed), live service state (pid only for plists with `KeepAlive`; owner services read from `gui/<uid>`), live anchor rules, group membership and `sshd -T`. Files the live sync writes itself (`carly/`, `fetched/`, `engine-models.json`, lock files, `backup/last`, `delivered`, `config-checked`, `tools-69-since`, status files) are moving and not compared. Non-regular files are never hashed. An unreadable snapshot stops the run. On a difference the comparison looks again after 5 seconds and prints both looks before failing.

The owner side refuses a `core/` tree owned by another user or writable by group/others, fixes `PATH` before staging and `sudo`, and only passes `SSH_AUTH_SOCK` when it is an owner socket in a safe parent directory. The root part never reads settings from owner paths: it validates the staged normalized JSON and only writes single files or top-level folders, never recursively as root in a writable folder.

## How to take it back

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --remove-sync
```

This unloads `underground.tools` and `underground.sources`, then removes their plists, `/opt/underground/bin`, `/opt/underground/lib` and `/opt/underground/owner/host.yml`. The owner data, config, agent links, status, tool request, installed versions, logs, staging account and their record entries stay. To resume, install with `source` again. A full account removal is refused while those records remain. Use the account-only removal below only if sync was never installed:

A recorded staging account that does not match the record (`_ugstage` wrong uid/gid, shell, home, hidden/locked state, admin or group membership) is refused (`77`) by source setup; no-source setup does not repair it and reports `PASS` without touching staging. Repair it by hand after `--remove-sync` if sync is active: delete the staging account and its record lines, then run source setup again to create them cleanly:

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --remove-sync
sudo dscl . -delete /Users/_ugstage
sudo dscl . -delete /Groups/_ugstage
sudo chmod u+w /opt/underground/record
sudo sed -i '' -e '/^stagegroup /d' -e '/^stageuser /d' /opt/underground/record
sudo chmod 444 /opt/underground/record
core/bin/ug-setup --config ~/.config/underground/host.yml
```

```bash
core/bin/ug-setup --config ~/.config/underground/host.yml --remove
```

It boots out a loaded `underground.firewall` daemon only when it matches the protected loader and plist, then removes the firewall LaunchDaemon plist and protected loader, clears the anchor with an empty rule set in its own anchor only, removes only `underground` from `com.apple.access_ssh`, deletes `/etc/ssh/sshd_config.d/021-opt-underground.conf`, deletes the recorded files under `/opt/underground`, removes or moves the home and deletes the user. If `underground.firewall` is loaded but does not match, or the record or the folder contains a file it did not make, it refuses and removes nothing; a loaded mismatch is not booted out. A second install after removal works.
