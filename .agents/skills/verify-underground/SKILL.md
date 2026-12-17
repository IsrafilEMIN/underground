---
name: verify-underground
description: Drive the Underground host scripts (ug-backup, ug-sync, and the agent-side agent-start session start that omp, pi, agy, hermes or claude runs in a herdr-core terminal, agent-dream, agent-check, agent-unpack, agent-hermes) end to end in a disposable stand-in host under /tmp, with stubs only at sudo, launchd, the backup host's ssh, GitHub, the omp/pi/agy/hermes/opencode/claude/browse binaries, ifconfig, lsof, ps and curl. Reach for it to prove a change to host/ works the way the owner or the agent experiences it, without touching the real /Library/Underground install.
---

# Verify Underground

Underground is a macOS host kit, not a server. Its users touch command-line tools:

- The **owner** (an admin account) runs `host/bin/ug-setup` once. He then adds the machine `ugagent@<mac tailscale ip>` in the Herdr app on the mac and the phone (the keys are in `host/agent-keys`) and types `omp`, `pi`, `agy`, `hermes` or `claude` in a terminal to start an agent session. launchd runs `host/bin/ug-backup` daily and `host/bin/ug-sync` every minute as the owner.
- The **agent** (user `ugagent`) gets its panes from the `com.underground.agent-herdr` daemon (`code/agent-herdr`, `herdr-core serve`). Its zsh files (`code/zsh`) load `code/agent-env` and put `code/session-bin` first, so `omp` is `code/session-bin/omp` → `code/agent-start` → omp, `pi` is `code/session-bin/pi` → `code/agent-start` → pi, `agy` is `code/session-bin/agy` → `code/agent-start` → agy, `hermes` is `code/session-bin/hermes` → `code/agent-start` → hermes, and `claude` is `code/session-bin/claude` → `code/agent-start` → claude, in the folder where it was typed; omp, pi, agy and hermes carry warning notices, and claude installs the arkan plugin. Hermes gets `HERMES_HOME=$HOME/.hermes` and `HERMES_MANAGED_DIR=<code>/hermes` from `code/agent-env` (which unsets `HERMES_MANAGED`, `HERMES_ACCEPT_HOOKS`, `HERMES_IGNORE_RULES` and `HERMES_YOLO_MODE`), `agent-start` rejects `--safe-mode` and `--ignore-user-config`, links `~/.hermes/skills/arkan` to `~/.agents/arkan/skills` and `~/.hermes/skills/agent-config` to `~/.omp/agent/skills` when absent, and prints its notices to stderr before exec; root `code/hermes/.env` is mode 0444 with `HERMES_SAFE_MODE=0` and `HERMES_IGNORE_USER_CONFIG=0` on separate lines. The pinned `code/bin/hermes` launcher imports `code/hermes/underground_hermes.py`, runs `check_policy()` for `--ug-check-policy` and from `configure()` before Hermes main (except the exact cleanup commands `hermes auth list`, `hermes auth list anthropic` and `hermes auth remove anthropic <target>`, and `--version`/`-V`), refusing normal Hermes commands while Claude Code OAuth credentials, base URL/relay overrides, Nous plugin references or a missing `auth.adopt_external_logins: false` pin remain; the managed config pins `auth.adopt_external_logins: false`, and the root-owned bundled `claude-agent` provider plugin (staged at `root/hermes/1/source/plugins/model-providers/claude-agent` in the stand-in; `model.provider: claude-agent`, default `opus`) sends model turns through `code/claude_model.py` to the pinned `claude` CLI with `--input-format stream-json --output-format stream-json --tools ''` and a scrubbed child environment. OpenCode is not a session start: the `com.underground.agent-opencode` service runs `code/agent-opencode`, which keeps `code/bin/opencode service` up. The `com.underground.agent-hermes` daemon runs `code/agent-hermes`, which starts the pinned `hermes gateway run --listen <address>:9120 --external-supervisor` with `HERMES_GATEWAY_EXTERNAL_SUPERVISOR=1` only when the gateway password is set and the machine has a tailnet utun IPv4 address; the managed Hermes config sets `auth.adopt_external_logins: false` and `security.allow_lazy_installs: false` and keeps `webapp.host: 127.0.0.1` at port 9120 and `code/pf.conf` allows port 9120 only on loopback and the tailnet. `code/agent-hermes --address` prints that IPv4 address, `--password-set` reports whether the password is set, `--healthy` probes `http://<address>:9120/api/health` with `curl` and exits 0 or 1 silently, and `--once` runs one check and launch; in the supervisor loop, a hung child is restarted after 120 seconds when the health probe fails, exit status 78 stops the supervisor as a fatal configuration error, and the log is trimmed to its last 256 KiB above 1 MiB. launchd runs `code/agent-dream` nightly, unless `host/facts` sets `dream=opencode`, which makes setup create one OpenCode automation instead. `code/bin/agent-check` reports missing omp, pi and agy settings, Hermes settings, auth, pin, modules installed in the pinned Hermes and the `--ug-check-policy` result (relaying the launcher's policy error, or without the launcher warning that the policy check is unavailable and that `~/.hermes/auth.json` has Anthropic credential entries), guard files and synced config, a missing or stopped `com.underground.agent-hermes` service, a missing Hermes gateway password, a Hermes gateway process outside the agent environment, a missing listener or failing health probe on the gateway tailnet address at port 9120, a non-empty `~/.hermes/installs` directory, agent-config files and skills, an OpenCode dream automation that is missing or differs, a running OpenCode service outside the agent environment, and memory repos that are missing, dirty or unpushed.

The real install is one per machine (user `ugagent`, `/Library/Underground`, system LaunchDaemons, herdr-core on a unix socket, macOS sshd on port 22 and the Hermes Mobile Gateway on port 9120, which `code/pf.conf` opens to loopback and the IPv4 and IPv6 tailnet only; the sshd drop-ins keep key exchange post-quantum, turn password auth off, and set `ZDOTDIR` so an ssh shell loads `code/zsh`). Tern is retired: `code/pf.conf` always blocks its ports 8376 and 18376, and the root `com.underground.agent-pf` job runs `code/bin/agent-tern-guard`, which stops `so.stencil.*` jobs and Tern processes. Setup and `agent-check` report anything Tern still visible. It cannot run twice, and it belongs to the user. **Never drive it**: do not run `ug-setup`, `ug-agent-setup`, `ug-sync` or `sudo` against it, and do not run host scripts with your real `HOME`. Verify in a stand-in instead.

## How the stand-in works

`scripts/ugv up RUN` builds `/tmp/ugv-RUN/` (`/private/tmp/...` on macOS):

| path | what it is |
|---|---|
| `src/` | copy of this worktree's `host/` and `VERSIONS`, including uncommitted edits; `src/host/facts` points `root` and `agent_home` into the base |
| `root/code/` | `host/agent/*` rendered with the repo's own `ug_render` and laid out like the agent code step of `host/bin/ug-agent-setup` (`agent-start`, `agent-env`, `agent-dream`, `agent-herdr` (rendered, never run), `agent-opencode` (rendered, never run), `agent-hermes` (rendered, run by hand with the `ifconfig`, `curl` and `hermes` stubs), `claude_model.py` (copied from `host/agent/claude_model.py`), `requirements`, `backup-paths`, `ug-notices.ts`, `agy-plugins/underground/` (`omp-guard.mjs`, `hooks/guard.mjs`, `hooks/rules.mjs`), `hermes/{config.yaml,guard.py,.env,underground_hermes.py}` (the managed config sets `auth.adopt_external_logins: false`, `security.allow_lazy_installs: false` and the webapp block, the guard is executable, `.env` is mode 0444 with `HERMES_SAFE_MODE=0` and `HERMES_IGNORE_USER_CONFIG=0` on separate lines, and the policy module is installed), `pf.conf` (with the always-on Tern block and the port 9120 tailnet rules) and `pf-load`, `session-bin/{omp,pi,agy,hermes,claude}` → `agent-start`, `zsh/{.zshenv,.zprofile,.zshrc}`, `authorized_keys/ugagent`, `bin/{omp,pi,agy,hermes,opencode,claude,browse,herdr-core,hc,gh,gh-app-token,agent-check,agent-remember,agent-tern-guard,agent-home-tar,agent-unpack,carly-omp,agy-omp-ext-hook.mjs,stat,ifconfig,launchctl,lsof,ps,curl}`) |
| `agent-home/.zshenv` | root-owned; exports `ZDOTDIR` and loads `code/agent-env` before zsh reads `code/zsh/.zshenv`, so herdr-core panes, an implicitly started core and a non-interactive ssh shell still get the agent environment |
| `root/engine-key`, `root/logs/`, `root/status/` | `agent-env` exports `STRATA_API_KEY` when `root/engine-key` exists, and `agent-start` reads the status; `ug-backup` writes `status/backup-last` |
| `owner-home/` (mode 700) | owner `HOME`; `.ssh/id_ed25519` (its public key and the keys in `host/agent-keys` are in `root/code/authorized_keys/ugagent`, as setup copies them for sshd); `.local/share/underground/` holds an empty `sources`, `backup/{password,config}` and the pinned restic path |
| `root/hermes/1/source/plugins/model-providers/claude-agent/` | the staged copy of the bundled `claude-agent` provider (`__init__.py`, `plugin.yaml`) under the pinned Hermes source path; `ugv doctor` checks it here, not under `code/hermes`; the stand-in creates no `.installed`/`.launcher` markers or `cache-<pin>`/`cache-<pin>.sha256` snapshot under `root/hermes/` |
| `agent-home/` (mode 700) | the agent `HOME`; `.omp/agent/`, `.pi/agent/`, `.gemini/` and `.agents/` hold placeholder files for `host/requirements`, `.hermes/config.yaml` is the fixture for the file `ug-sync` renders from agent-config's `harnesses/hermes/config.yaml` and the shared `models.yml` default, and holds `model.provider: claude-agent`, `model.default: opus` and a `dashboard.basic_auth` username, password hash and secret so the gateway password check passes, `.hermes/auth.json` is absent, `agent-memory/` is a git repo with an origin and no commits, `memory_remote` in `code/facts` is empty, and `.pi/agent/settings.json` meets the `pi setting` lines (scaffolding); `.gitconfig` rewrites `https://github.com/` to `origins/`, so the background sync of a `ugv repo` clone stays offline |
| `stubs/` | first on the owner `PATH` (see below) |
| `calls/<stub>.log` | every stub call: time, cwd, argv, notes |
| `agent-stubs/` | the stubs the agent path needs beyond the production binaries, installed at `agent-stubs/` and linked at `root/code/bin/` so they remain on `PATH` after `code/agent-env` resets it: `stat`, which for `-f '%Su:%Sg %Mp%Lp'` reports the guard files in `root/code/agy-plugins/underground/` and `root/code/hermes/config.yaml` as `root:wheel 0444` and `root/code/hermes/guard.py` as `root:wheel 0555` and delegates every other path and format to `/usr/bin/stat`; `ifconfig`, `launchctl`, `lsof`, `ps` and `curl`, described in the stub table |
| `fixtures/` | `omp-config.json` (meets `host/requirements`), `omp-plugins.json` (no plugins: `{"npm":[],"marketplace":[]}`), `agy-plugins.json` (`underground` enabled), optional `omp-answer.md`, `pi-answer.md`, `claude-answer.txt`, `gh-pr-list`, `hermes-missing-modules` (module names the `hermes` stub reports missing, one per line), `hermes-policy-error` (policy error lines the `hermes` stub writes to stderr before exiting 1) |
| `faults/` | `ugv fault` files that make a stub fail |
| `backup-repo/` | the restic stand-in; `snapshots/NNN.tar` are the real `agent-home-tar` streams |
| `origins/`, `seeds/` | local bare repos and their seed checkouts from `ugv repo`; the agent clone is `agent-home/work/<owner>/<name>` |

Stubs replace only production boundaries. Everything between them is the real code under test:

| stub | behavior |
|---|---|
| `ssh` | only `ug-backup` calls it, for the backup host: exit 0 (fault `ssh-backup`). Nothing reaches the agent over ssh |
| `sudo` | `sudo -n -u USER [-H] CMD` runs CMD with a reset env when CMD is inside the base; anything else is refused (exit 1) |
| `launchctl` | `print system/com.underground.agent-dream` exits 0; `print system/com.underground.agent-hermes` prints `\tpid = 4242` (or `fixtures/hermes-launchd` when present); other `print` exits 113 (not loaded); every other verb is refused (faults `launchctl`, `launchctl-print`) |
| `ifconfig` | prints `fixtures/ifconfig` when present, else a fixed list with `utun4` `inet 100.101.102.103` (fault `ifconfig`) |
| `lsof` | `-iTCP:9120` answers with `fixtures/lsof-9120` when present, else a Hermes listener pid `4242` on `100.101.102.103:9120`; other probes list nothing (fault `lsof`) |
| `ps` | `-axo` reads `fixtures/ps-axo` when present, else lists healthy pinned Hermes gateway pid `4242` under `root/hermes/1/venv/bin/hermes`; `eww` reads `fixtures/ps-eww` when present, else returns pid `4242`'s healthy agent environment; other calls list nothing (fault `ps`) |
| `curl` | answers `http://<host>:9120/api/health` with exit 0 and note `answered 200`; any other URL is refused with exit 7 and note `refused <url> in the stand-in`, never touching the network (fault `curl`) |
| `restic` | local repo in `backup-repo/`; `backup --stdin-from-command -- CMD` really runs CMD and stores its stdout |
| `omp` (`root/code/bin/omp`) | `config list --json` → `fixtures/omp-config.json`; `config get` → `(not set)`; `plugin list --json` → `fixtures/omp-plugins.json`; a session prints `omp-stub: session started in <cwd>` and one `omp-stub: warning notice: <line>` per `UG_NOTICES` line, as `ug-notices.ts` would show them; `-p` prints `fixtures/omp-answer.md`; all record `HOME`, `UG_NOTICES`, `STRATA_API_KEY` presence |
| `pi` (`root/code/bin/pi`) | `update` prints `Packages are already up to date` (fault `pi-update`); `--version` prints the pin from `VERSIONS`; a session prints `pi-stub: session started in <cwd>` and one `pi-stub: warning notice: <line>` per `UG_NOTICES` line; `-p` prints `fixtures/pi-answer.md` (fault `pi`); all record `HOME`, `UG_NOTICES`, `STRATA_API_KEY` presence |
| `agy` (`root/code/bin/agy`) | `plugin list --json` → `fixtures/agy-plugins.json`; a session prints `agy-stub: session started in <cwd>` and one `agy-stub: warning notice: <line>` per `UG_NOTICES` line; records `HOME`, `UG_NOTICES`, `AGY_CLI_DISABLE_AUTO_UPDATE` |
| `hermes` (`root/code/bin/hermes`) | `--version` and `-V` print `Hermes Agent v<pin>` from `VERSIONS`; `--ug-check-extras` as the sole argument prints `fixtures/hermes-missing-modules` to stdout and exits 1 when that fixture exists, else prints nothing and exits 0; `--ug-check-policy` as the sole argument writes `fixtures/hermes-policy-error` to stderr and exits 1 when that fixture exists, else is silent and exits 0 (fault `hermes-policy`); management subcommands (including `gateway` other than `run`, and `machines`) exit 0 without session output or environment notes; `gateway run` records `HOME`, `HERMES_HOME`, `HERMES_MANAGED_DIR`, `HERMES_SAFE_MODE`, `HERMES_IGNORE_USER_CONFIG` and `HERMES_GATEWAY_EXTERNAL_SUPERVISOR`, prints `hermes-stub: gateway started on <listen address>` from `--listen` and exits 0 (faults `hermes`, `hermes-gateway`); a session prints `hermes-stub: session started in <cwd>` and records `HOME`, `UG_NOTICES`, `HERMES_HOME` and `HERMES_MANAGED_DIR`; `agent-start` prints `UG_NOTICES` to stderr before exec |
| `opencode` (`root/code/bin/opencode`) | `--version` prints `opencode v<pin>` from `VERSIONS`; `api get /api/info` answers; `api get /api/session?limit=100` reads `fixtures/opencode/sessions.json`, exports read `fixtures/opencode/<id>.json`, `/api/agent` returns `main` and `build`; `run` prints `fixtures/opencode-answer.md` as JSONL; `api post .../import` records the body in `calls/opencode-import.json` and returns `ses_dream_stub`; `api` lists, creates, deletes and resumes automations in `fixtures/automations.json`; creates, moves, archives or reads the fixed session in `fixtures/session.json`; `api patch` succeeds; `serve` prints a local URL and password; every other call is accepted and logged |
| `claude` (`root/code/bin/claude`) | `--version` prints `<pin> (Claude Code)` from `VERSIONS`; a model call (`-p`, `--print`, `--input-format`, `--output-format` or `--no-session-persistence`, with `--verbose`, `--settings`, `--setting-sources`, `--strict-mcp-config`, `--disable-slash-commands`, `--max-turns`, `--permission-mode`, `--mcp-config`, `--effort` and similar extra flags accepted) requires `--input-format stream-json`, `--output-format stream-json` and an empty `--tools` argument, rejects any `ANTHROPIC_*` or `CLAUDE_CODE_OAUTH_TOKEN` environment variable with exit 64 and the missing or forbidden names on stderr (no values), consumes stream-json stdin (acknowledging `shouldQuery: false` replay frames with a `num_turns: 0` result) and writes a valid assistant message plus a result success JSON line with text `claude-stub: ok` (or `fixtures/claude-answer.txt`), recording only the arguments and safe result notes; other calls are accepted and logged (fault `claude`) |
| `browse` (`root/code/bin/browse`) | `--version` prints the pin from `VERSIONS`; every other call is accepted and logged (fault `browse`) |
| `herdr-core` (`root/code/bin/herdr-core`) | `--version` prints the pin from `VERSIONS`, and `server status` answers with a pid and that pin, as the launcher health probe expects (fault `herdr-core`) |
| `gh` | `pr list` prints `fixtures/gh-pr-list`; everything else is refused |

Fault names for `ugv fault RUN NAME RC|clear`: `sudo`, `launchctl`, `launchctl-print`, `ssh`, `ssh-backup`, `restic`, `restic-cat`, `restic-init`, `restic-unlock`, `restic-backup`, `restic-check`, `restic-forget`, `omp`, `omp-config` (`omp config ...`), `omp-plugins` (`omp plugin ...`), `pi`, `pi-update` (`pi update ...`), `agy`, `agy-plugins` (`agy plugin ...`), `hermes`, `hermes-gateway` (`hermes gateway run`), `hermes-policy` (`hermes --ug-check-policy`), `opencode`, `opencode-session`, `opencode-move`, `opencode-create`, `claude`, `browse`, `herdr-core`, `gh`, `ifconfig`, `lsof`, `ps`, `curl`.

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

Read-only. It prints run, base, evidence, the source state, active faults and live processes of the run, and ends with `doctor: ok` (exit 0) or `doctor: FAIL` plus one line per problem (exit 1). It checks that `src/host/facts` points into the base, that no rendered file in `root/code` names `/Library/Underground` or `/Users/ugagent`, that `code/bin/omp`, `code/bin/pi`, `code/bin/agy`, `code/bin/hermes`, `code/bin/opencode`, `code/bin/claude`, `code/bin/browse` and `code/bin/herdr-core` are the stubs, that `code/bin/stat` points at `agent-stubs/stat` and `code/bin/ifconfig`, `code/bin/launchctl`, `code/bin/lsof`, `code/bin/ps` and `code/bin/curl` point at their `agent-stubs/` copies, that `code/bin/gh-app-token` exists, that `code/session-bin/omp`, `code/session-bin/pi`, `code/session-bin/agy`, `code/session-bin/hermes` and `code/session-bin/claude` point at `code/agent-start`, that `code/agent-herdr`, `code/agent-opencode`, `code/agent-hermes`, `code/bin/agent-tern-guard`, `code/bin/agent-remember` and `agent-home/.zshenv` exist, that `code/hermes/config.yaml` exists and sets `security.allow_lazy_installs: false` and `auth.adopt_external_logins: false`, `code/hermes/guard.py` is executable and `code/hermes/.env` exists, that `code/claude_model.py` and `code/hermes/underground_hermes.py` exist, that `hermes/1/source/plugins/model-providers/claude-agent/__init__.py` and `plugin.yaml` exist under `root/`, that `code/pf.conf` exists and `code/pf-load` is executable, that `agent-home/.hermes/config.yaml` exists and sets `model.provider: claude-agent` and `model.default: opus`, that `agent-home/agent-memory` is a git repo, that `src/host/facts` has an empty `memory_remote`, that the three `code/zsh` files exist, that all stubs exist, that `owner-home` is mode 700, the macOS tools, and that the worktree has not changed since `up`. Run it first, and again whenever a result looks off.

## Drive

Each drive is one captured step:

```bash
$U owner "$RUN" [--label L] [--cwd DIR] [--env K=V]... -- CMD [ARGS...]   # as the owner
$U agent "$RUN" [--label L] [--cwd DIR] [--env K=V]... -- CMD [ARGS...]   # as ugagent
$U look  "$RUN" LABEL -- CMD [ARGS...]                                   # read-only observation
```

- `host/...` resolves to `src/host/...`; `code/...` resolves to `root/code/...`. `--cwd` is relative to the base.
- `owner` runs with `env -i HOME=owner-home PATH=stubs:/usr/bin:/bin:/usr/sbin:/sbin TERM=dumb NO_COLOR=1`, an empty git config and `GIT_CEILING_DIRECTORIES=/tmp`, in `owner-home` by default. This is the owner's shell.
- `agent` runs with `env -i HOME=agent-home USER=ugagent PATH=agent-stubs:/usr/bin:/bin:/usr/sbin:/sbin`, in `agent-home` by default; `agent-stubs/stat` reports the root-owned guard tree as `root:wheel 0444` for `-f '%Su:%Sg %Mp%Lp'`, since a stand-in cannot chown files to root, and `code/bin/stat` plus `code/bin/ifconfig`, `code/bin/launchctl`, `code/bin/lsof`, `code/bin/ps` and `code/bin/curl` link to their `agent-stubs/` copies so the stubs remain on `PATH` after `code/agent-env` resets it to `code/session-bin:code/bin:...`. This is what a herdr-core terminal (before its zsh files run) and launchd give the agent scripts. The owner's `omp` in a herdr-core terminal is `$U agent "$RUN" --cwd <folder> -- code/session-bin/omp [ARGS...]`; the folder decides the repo. To run the zsh files too, add `--env ZDOTDIR=$B/root/code/zsh` and run `/bin/zsh -i -c 'omp ...'`.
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

- `host/bin/ug-setup` and `host/bin/ug-agent-setup`: user creation, `/Library/Underground` install with root ownership and modes, the root-owned herdr-core binary and wrapper, sudoers, the sshd drop-ins, pf rules, the Tern guard, LaunchDaemons/LaunchAgents load, downloads and builds of the pinned node/pi/omp/agy/hermes/opencode/claude/browse/gh/restic/herdr-core tools, including Hermes's uv and Python. The stand-in cannot chown to root, download or run uv/Python, so Hermes's `.installed` pin+extras marker (the extras array supplies `--extra` flags and the marker line; an older install rebuilds once at the same pin), separate `.launcher` refresh, root-owned `cache-<pin>` tar plus `.sha256` verification/reuse/pruning, and root-owned source re-extraction are not driven by `ugv`; verify them with the setup fixture in `tests/setup.bash` run by CI, and do not report them as verified in the stand-in.
- The herdr-core daemon (`code/agent-herdr`, key login from `authorized_keys`, the unix socket) and the real `sudo` policy; the stand-in plays a herdr-core terminal with `ugv agent`, and the `sudo` stub only mimics the policy.
- restic against the sftp backup host, GitHub (`gh`, `gh-app-token`, fetches from github.com), and the omp, pi, agy, hermes or claude TUI with a real model call.
- The Hermes gateway itself, its mobile API authentication (there is no browser HTML bundle), the real `/api/health` response, and the real `hermes` CLI behind `hermes gateway run`, `--ug-check-policy` and Hermes turns; `code/agent-hermes` is driven by hand with the `ifconfig`, `curl` and `hermes` stubs, and the `agent-check` service, password, process and listener checks read fixtures and the `launchctl`, `lsof` and `ps` stubs. The `curl` stub answers the health URL without a network call. The real `code/bin/hermes --ug-check-extras` check (the modules `anthropic`, `fastapi`, `uvicorn`, `starlette`, `python_multipart`, `mcp`, `httpx2`, `acp`, `ptyprocess` and `croniter` tested with `find_spec`) and `underground_hermes.check_policy()` check (OAuth credentials in `~/.hermes/auth.json` and env, base URL/relay overrides, Nous plugin references and `auth.adopt_external_logins: false`) are played by the `hermes` stub, which answers from `fixtures/hermes-missing-modules`, `fixtures/hermes-policy-error` or `ugv fault hermes-policy`; the pinned launcher, its Python environment, the `claude-agent` provider plugin and the real `claude` CLI stream-json protocol are not run. The `claude` stub plays the CLI's stream-json request/response contract (`code/claude_model.py` calls it with `--input-format stream-json --output-format stream-json --tools ''` and a scrubbed child environment) and records only safe call notes, not prompt or environment values.
- File ownership: everything in the stand-in belongs to the user running `ugv`.
- `host/agent/ug-notices.ts`: the omp, pi and agy stubs print the notices themselves, so a broken extension or hook still passes. The notice proof is the `UG_NOTICES` value in the step's `calls/omp.log`, `calls/pi.log` or `calls/agy.log`; only a real omp or pi with `--extension`, or agy with the underground plugin, exercises the notice path. Hermes has no notice hook: `agent-start` prints the `UG_NOTICES` lines to stderr, so the step stderr and the `UG_NOTICES` note in `calls/hermes.log` prove what Hermes received; neither `code/hermes/guard.py` nor root `code/hermes/.env` is enforced by the stub. OpenCode is not on the agent-start path, so its stub shows no notices.

Read-only checks on the real install are fine when a task needs them: `ls -l /Library/Underground/code`, `readlink /Library/Underground/code/bin/omp`, `cat /Library/Underground/code/facts`.

## Helpers

| file | use |
|---|---|
| `scripts/ugv` | the harness; `$U help` prints usage |
| `scripts/stub-lib.bash` | shared head of every stub (logging, `fault`) |
| `scripts/stubs/<name>` | stub bodies; `ugv up` writes them into `stubs/` with the base baked in |
