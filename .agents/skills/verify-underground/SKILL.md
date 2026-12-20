---
name: verify-underground
description: Drive Underground backup, config sync, omp session startup, dream, agent-check and agent-unpack in a disposable host with stubbed external services. Never use the real installation.
---

# Verify Underground

Underground is a macOS host kit, not a server. Its users touch command-line tools:

- The **owner** runs `host/bin/ug-setup`, adds `ugagent@<mac tailscale ip>` to the Herdr app and starts `omp`. launchd runs backup and configuration sync as the owner.
- The **agent** loads `code/agent-env` from zsh. `code/session-bin/omp` starts `code/agent-start`, which checks requirements and passes notices to omp. launchd runs the nightly dream and the automation service.

The real install is one per machine (user `ugagent`, `/Library/Underground`, system LaunchDaemons, herdr-core on a unix socket, macOS sshd on port 22; the sshd drop-ins keep key exchange post-quantum, serve the ML-DSA-44/Ed25519 hybrid host key beside the system host keys (or only hybrid when `host/facts` sets `ssh_mode=hybrid`), turn password auth off, and set `ZDOTDIR` so an ssh shell loads `code/zsh`). It cannot run twice, and it belongs to the user. **Never drive it**: do not run `ug-setup`, `ug-agent-setup`, `ug-sync` or `sudo` against it, and do not run host scripts with your real `HOME`. Verify in a stand-in instead.

## How the stand-in works

`scripts/ugv up RUN` builds `/tmp/ugv-RUN/` (`/private/tmp/...` on macOS):

| path | what it is |
|---|---|
| `src/` | copy of this worktree's `host/` and `VERSIONS`, including uncommitted edits; `src/host/facts` points `root` and `agent_home` into the base |
| `root/code/` | `host/agent/*` rendered with the repo's own `ug_render` and laid out like the agent code step of `host/bin/ug-agent-setup` (`agent-start`, `agent-env`, `agent-dream`, `agent-herdr` (rendered only), `requirements`, `backup-paths`, `ug-notices.ts`, `guard/` (`omp-guard.mjs`, `hooks/guard.mjs`, `hooks/rules.mjs`), `pf.conf` and `pf-load`, `session-bin/omp` → `agent-start`, `zsh/{.zshenv,.zprofile,.zshrc}`, `authorized_keys/ugagent`, `bin/{omp,browse,ABHost,herdr-core,hc,gh,gh-app-token,agent-check,agent-remember,agent-home-tar,agent-unpack,carly-omp,stat,launchctl,lsof}`; `config-state.rb` is copied from `host/agent/config-state.rb` mode 0444) |
| `agent-home/.zshenv` | root-owned; exports `ZDOTDIR` and loads `code/agent-env` before zsh reads `code/zsh/.zshenv`, so herdr-core panes, an implicitly started core and a non-interactive ssh shell still get the agent environment |
| `root/engine-key`, `root/logs/`, `root/status/` | `agent-env` exports `STRATA_API_KEY` when `root/engine-key` exists, and `agent-start` reads the status; `ug-backup` writes `status/backup-last` |
| `owner-home/` (mode 700) | owner `HOME`; `.ssh/id_mldsa44_ed25519` when `ssh-keygen` supports it, else `.ssh/id_ed25519` (its public key and the keys in `host/agent-keys` are in `root/code/authorized_keys/ugagent`, as setup copies them for sshd); `.local/share/underground/` holds an empty `sources`, `backup/{password,config}` and the pinned restic path |
| `agent-home/` (mode 700) | the agent `HOME`; `.omp/agent/` exists and `.agents/` holds placeholder files for `host/requirements`, `.omp/agent/config.yml` holds `modelRoles.dream` set to `anthropic/claude-opus-5-5:medium`, `agent-memory/` is a git repo with an origin and no commits, `memory_remote` in `code/facts` is empty; `.gitconfig` rewrites `https://github.com/` to `origins/`, so the background sync of a `ugv repo` clone stays offline |
| `stubs/` | first on the owner `PATH` (see below) |
| `calls/<stub>.log` | every stub call: time, cwd, argv, notes |
| `agent-stubs/` | the stubs the agent path needs beyond the production binaries, installed at `agent-stubs/` and linked at `root/code/bin/` so they remain on `PATH` after `code/agent-env` resets it: `stat`, which for `-f '%Su:%Sg %Mp%Lp'` reports the guard files in `root/code/guard/` and `root/code/ug-notices.ts` as `root:wheel 0444` and delegates every other path and format to `/usr/bin/stat`; `launchctl` and `lsof`, described in the stub table |
| `fixtures/` | `omp-config.json` (meets `host/requirements`), `omp-plugins.json` (no plugins: `{"npm":[],"marketplace":[]}`), optional `omp-answer.md`, `gh-pr-list` |
| `faults/` | `ugv fault` files that make a stub fail |
| `backup-repo/` | the restic stand-in; `snapshots/NNN.tar` are the real `agent-home-tar` streams |
| `origins/`, `seeds/` | local bare repos and their seed checkouts from `ugv repo`; the agent clone is `agent-home/work/<owner>/<name>` |

Stubs replace only production boundaries. Everything between them is the real code under test:

| stub | behavior |
|---|---|
| `ssh` | only `ug-backup` calls it, for the backup host: exit 0 (fault `ssh-backup`). Nothing reaches the agent over ssh |
| `sudo` | `sudo -n -u USER [-H] CMD` runs CMD with a reset env when CMD is inside the base; anything else is refused (exit 1) |
| `launchctl` | `print system/com.underground.agent-dream` exits 0; other `print` exits 113 (not loaded); every other verb is refused (faults `launchctl`, `launchctl-print`) |
| `lsof` | exits 0 with no output (fault `lsof`) |
| `restic` | local repo in `backup-repo/`; `backup --stdin-from-command -- CMD` really runs CMD and stores its stdout |
| `omp` (`root/code/bin/omp`) | `config list --json` → `fixtures/omp-config.json`; `config get` → `(not set)`; `plugin list --json` → `fixtures/omp-plugins.json`; a session prints `omp-stub: session started in <cwd>` and one `omp-stub: warning notice: <line>` per `UG_NOTICES` line, as `ug-notices.ts` would show them; every `-p` call prints `fixtures/omp-answer.md` and ignores other flags; all record `HOME`, `UG_NOTICES`, `STRATA_API_KEY` presence |
| `browse` (`root/code/bin/browse`) | `--version` prints the pin from `VERSIONS`; every other call is accepted and logged (fault `browse`) |
| `ABHost` (`root/code/bin/ABHost`) | `--mcp --data-dir DIR` speaks MCP over stdio: `initialize` answers with `serverInfo.name` `ABHost`, and each call and method is logged; other calls are accepted and logged. It has no `--version` (fault `abhost`) |
| `herdr-core` (`root/code/bin/herdr-core`) | `--version` prints the pin from `VERSIONS`, and `server status` answers with a pid and that pin, as the launcher health probe expects (fault `herdr-core`) |
| `gh` | `pr list` prints `fixtures/gh-pr-list`; everything else is refused |

Fault names for `ugv fault RUN NAME RC|clear`: `sudo`, `launchctl`, `launchctl-print`, `ssh`, `ssh-backup`, `restic`, `restic-cat`, `restic-init`, `restic-unlock`, `restic-backup`, `restic-check`, `restic-forget`, `omp`, `omp-config` (`omp config ...`), `omp-plugins` (`omp plugin ...`), `browse`, `abhost`, `herdr-core`, `gh`, `lsof`.

## Launch

Requires macOS (`lockf`, BSD `stat`, `/usr/bin/jq`, `/usr/bin/python3`, `/usr/bin/sqlite3`, `openssl`, `ssh-keygen`). No root, no network.

```bash
U=.agents/skills/verify-underground/scripts/ugv   # from the repo root
RUN=$(date +%Y%m%d-%H%M%S)-myfeature
$U up "$RUN"
```

Ready means the last line block starts with `ready: run=$RUN` and lists `base=`, `evidence=` and `src=<HEAD> <dirty-hash>`. The base dir is complete only then (`meta/ready` exists). `up` refuses an existing RUN; pick a new one.

The stand-in tests the code as it was at `up`. After you edit `host/`, run `ugv down` and `ugv up` again; `doctor` flags the drift.

Optional baseline gate: `/bin/bash tests/run` (about 2 minutes, all `ok`, exit 0) proves the checkout itself is sound before you blame the stand-in.

## Doctor

```bash
$U doctor "$RUN"
```

Read-only. It prints the run, base, evidence, source state, active faults and live processes. It checks the rendered paths, installed scripts and links, guard, memory repository, agent configuration, permissions and source drift. Expect `doctor: ok` (exit 0), or `doctor: FAIL` and one line per problem (exit 1).

## Drive

Each drive is one captured step:

```bash
$U owner "$RUN" [--label L] [--cwd DIR] [--env K=V]... -- CMD [ARGS...]   # as the owner
$U agent "$RUN" [--label L] [--cwd DIR] [--env K=V]... -- CMD [ARGS...]   # as ugagent
$U look  "$RUN" LABEL -- CMD [ARGS...]                                   # read-only observation
```

- `host/...` resolves to `src/host/...`; `code/...` resolves to `root/code/...`. `--cwd` is relative to the base.
- `owner` runs with `env -i HOME=owner-home PATH=stubs:/usr/bin:/bin:/usr/sbin:/sbin TERM=dumb NO_COLOR=1`, an empty git config and `GIT_CEILING_DIRECTORIES=/tmp`, in `owner-home` by default. This is the owner's shell.
- `agent` runs with `env -i HOME=agent-home USER=ugagent PATH=agent-stubs:/usr/bin:/bin:/usr/sbin:/sbin`, in `agent-home` by default; `agent-stubs/stat` reports the root-owned guard tree and `code/ug-notices.ts` as `root:wheel 0444` for `-f '%Su:%Sg %Mp%Lp'`, since a stand-in cannot chown files to root, and `code/bin/stat` plus `code/bin/launchctl` and `code/bin/lsof` link to their `agent-stubs/` copies so the stubs remain on `PATH` after `code/agent-env` resets it to `code/session-bin:code/bin:...`. This is what a herdr-core terminal (before its zsh files run) and launchd give the agent scripts. The owner's `omp` in a herdr-core terminal is `$U agent "$RUN" --cwd <folder> -- code/session-bin/omp [ARGS...]`; the folder decides the repo. To run the zsh files too, add `--env ZDOTDIR=$B/root/code/zsh` and run `/bin/zsh -i -c 'omp ...'`.
- `look` runs CMD in the base with your own env; use it for `cat`, `ls`, `tar -tf`, `git -C`.
- stdin passes through, so `$U agent "$RUN" -- code/bin/agent-unpack apps/x < some.tar` works.

Fixture helpers:

```bash
$U repo "$RUN" acme/widget      # bare origin + seed + agent clone agent-home/work/acme/widget (on main, origin https://github.com/acme/widget.git)
$U git  "$RUN" -- -C seeds/acme/widget commit --allow-empty -qm next   # git with an isolated identity, cwd = base
$U git  "$RUN" -- -C seeds/acme/widget push -q origin main
$U fault "$RUN" restic-backup 1  # make a stub fail; `clear` removes it
$U calls "$RUN" [stub]           # all stub calls so far
```

Seed other state with plain file writes under the base (paths in the table above), for example `date +%s > /tmp/ugv-$RUN/root/status/backup-last`. Do each write through `ugv look` when the write itself is part of the proof.

The feature recipes are in [features/README.md](features/README.md). Read the index, then the feature file.

## Evidence

Every `owner`/`agent`/`look` call writes `steps/NN-<label>/` under the evidence dir, `${UGV_EVIDENCE:-$HOME/scratch/verify-underground}/$RUN/`:

- `command.txt`: the exact argv run
- `stdout.txt`, `stderr.txt`, `exit.txt`
- `calls/<stub>.log`: only the stub calls this step made (the side effects at the boundaries)

It also echoes all of it to your terminal. `ugv down` adds `final/` with all call logs, the source state and a file tree of the owner home, agent home, logs, origins and backup repo.

Proof standards:

- Drive the user path: `code/session-bin/omp` from the folder the owner would `cd` to, not `code/agent-start` with a made-up environment; `host/bin/ug-sync` and `host/bin/ug-backup` as the owner, as launchd runs them.
- Capture the action and the resulting state: the step for the command, then a `look` step that reads the files it wrote (`backup/last`, `status/backup-last`, `snapshots/*.tar`, `.git/ug-fetch.status`, `.git/ug-reset.summary`, `dreams/*.md`, unpacked files).
- Check side effects in `calls/`: the `UG_NOTICES` the omp session got, the restic subcommands, the sudo targets, the refused calls.
- A stub is a boundary, not the proof. The proof is what the real script did with the stub's answer.
- Report a skipped entry point as skipped. Never report it as verified through another path.

## Cleanup

```bash
$U down "$RUN"
```

It waits up to 10 s for processes whose command line names the base (for example the background sync that `agent-start` leaves), then kills only those pids, copies call logs and the tree to `final/`, and removes `/tmp/ugv-$RUN`. It never touches the evidence dir. It prints `evidence: <dir>`; check that dir still holds `steps/` before you report. Run `down` after every failed attempt as well. If it reports surviving processes, it keeps the base; inspect them with `ps -p <pid>`.

## What the stand-in does not prove

These steps run only on the real host, by the owner. Report them as not verified:

- `host/bin/ug-setup` and `host/bin/ug-agent-setup`: user creation, `/Library/Underground` install with root ownership and modes, sudoers, the Herdr daemon, sshd drop-ins, pf rules, LaunchDaemons/LaunchAgents load, downloads and builds of the pinned omp/browse/ABHost/gh/restic/herdr-core tools.
- The herdr-core daemon (`code/agent-herdr`, key login from `authorized_keys`, the unix socket) and the real `sudo` policy; the stand-in plays a herdr-core terminal with `ugv agent`, and the `sudo` stub only mimics the policy.
- restic against the sftp backup host, GitHub (`gh`, `gh-app-token`, fetches from github.com), and the omp TUI with a real model call.
- File ownership: everything in the stand-in belongs to the user running `ugv`.
- `host/agent/ug-notices.ts`: the omp stub prints the notices itself, so a broken extension still passes. The notice proof is the `UG_NOTICES` value in the step's `calls/omp.log`; only a real omp with `--extension` exercises the notice path. The CI test `tests/ugv.bash` exercises the installed `code/guard/omp-guard.mjs` rules through a stub extension API; the real omp binary loading the extension is not run.

Read-only checks on the real install are fine when a task needs them: `ls -l /Library/Underground/code`, `readlink /Library/Underground/code/bin/omp`, `cat /Library/Underground/code/facts`.

## Helpers

| file | use |
|---|---|
| `scripts/ugv` | the harness; `$U help` prints usage |
| `scripts/stub-lib.bash` | shared head of every stub (logging, `fault`) |
| `scripts/stubs/<name>` | stub bodies; `ugv up` writes them into `stubs/` with the base baked in |
