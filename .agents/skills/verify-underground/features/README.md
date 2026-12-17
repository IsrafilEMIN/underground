# Underground verification map

This directory is the maintained source for verifying the user-facing behavior of the Underground host scripts. Read the index before driving, then use the matching feature file as the recipe. The harness and stand-in layout are in [../SKILL.md](../SKILL.md).

## Baseline preconditions

- Work from the repo root of the worktree under test. Set `U=.agents/skills/verify-underground/scripts/ugv`.
- Build a fresh stand-in per run: `RUN=$(date +%Y%m%d-%H%M%S)-<feature>` and `$U up "$RUN"`. Base is `/private/tmp/ugv-$RUN`; this map writes it as `B=/private/tmp/ugv-$RUN`.
- `$U doctor "$RUN"` ends with `doctor: ok` before the first drive.
- The baseline from `ugv up`: no backup has run (`backup/last` and `root/status/backup-last` are missing), `sources` lists nothing, no repo exists, every `setting`, `file`, `skill`, `guard`, `hermes auth` and pin line in `host/requirements` is met, all files and skills in `host/requirements` exist in the agent home, `.hermes/config.yaml` holds `model.provider: claude-agent`, `model.default: opus` and `dashboard.basic_auth` username, password hash, empty plaintext password and secret (fixture for the file placed from agent-config's `harnesses/hermes/config.yaml` by `ug-sync`), `.hermes/auth.json` and `.hermes/installs` are absent, `code/hermes/config.yaml` sets `hooks_auto_accept=true`, `auth.adopt_external_logins=false` and `security.allow_lazy_installs=false`, `root/hermes/1/source/plugins/model-providers/claude-agent` holds the staged provider plugin and `code/hermes/underground_hermes.py` and `code/claude_model.py` are installed, the `hermes` stub answers `--ug-check-extras` and `--ug-check-policy` silently so the Hermes module and policy checks pass, the `agent-stubs` `ifconfig`, `launchctl`, `lsof`, `ps` and `curl` stubs report the tailnet address `100.101.102.103`, a loaded `com.underground.agent-hermes` job, healthy pinned Hermes gateway pid `4242` with its agent environment, a matching listener pid `4242` on `100.101.102.103:9120` and a healthy `/api/health` probe, `agent-home/agent-memory` is a git repo with an origin and no commits, `memory_remote` is empty, no omp plugin is installed, no dream has run, no faults are set.
- Never drive the real install (`/Library/Underground`, real `HOME`, real `sudo`). Never drive a stand-in that another run created.

## Driving conventions

- Start every recipe from a fresh `ugv up` unless its preconditions say otherwise. Faults and seeded files stay until `down`.
- Owner actions go through `$U owner "$RUN" -- host/bin/...`; the owner's `omp` in a herdr-core terminal and other agent actions go through `$U agent "$RUN" [--cwd <folder>] -- code/...` (`code/session-bin/omp`, `code/session-bin/pi`, `code/session-bin/agy`, `code/session-bin/hermes` and `code/session-bin/claude` are the session starts); observations through `$U look "$RUN" <label> -- <cmd>`.
- Give every step a `--label` that names the sub-feature ID, so the evidence dir reads as the proof.
- Treat commands as literal. Quoted strings and flags are exact.
- Seed state with plain writes under `$B`; make the write a `look` step when the seeded value is part of the proof.
- `$U down "$RUN"` at the end, and after every failed attempt.

## Proof and skip reporting

- Each sub-feature proof is: the action step (command, stdout, stderr, exit), its stub calls, and a `look` step that reads the resulting state.
- Notices are proven by the `UG_NOTICES=...` note in the step's `calls/omp.log` (what the agent session received). All notices, the backup notice included, are made on the agent side by `code/agent-start`. The `omp-stub: warning notice:` stdout lines are a convenience; `ug-notices.ts` never runs in the stand-in. Hermes prints no notice lines in its stub: `agent-start` writes the `UG_NOTICES` lines to stderr before exec, so prove them with the step stderr and the `calls/hermes.log` note.
- A step that exits as expected but leaves the wrong state is a failure.
- Record the RUN id and the evidence dir in your report.
- Report an unreachable path with the attempted command and the unmet precondition. Do not report a skipped entry point as verified through a different path.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing the user-visible behavior. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with ugv` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and observable result.
4. `Gotchas` lists traps that can waste or invalidate a verification run.

Keep implementation details out of the map. Name only user paths, stable handles (messages, file paths, exit codes), required state, commands, and observable proof.

## Features

- [Start an agent session](./session-start.md) covers `omp`, `pi`, `agy`, `hermes` and `claude` in a herdr-core terminal: the zsh files, the folder cases (plain folder, main checkout, linked worktree, non-GitHub origin), the notices from the backup record, the dream, the requirements check and the last sync, and the background sync with its reset guard and cleanup. OpenCode is a service, not a session start.
- [Sync source repos to the agent](./sync-sources.md) covers the owner's `sources` list, unpacked into the agent home by `host/bin/ug-sync` (run by a LaunchAgent every minute), including the config formatters for `.omp/agent`, `.pi/agent`, `.config/opencode`, `.claude` and the derived `.hermes` target that renders `harnesses/hermes/config.yaml` from the shared `models.yml` default and places only `config.yaml`, and the agy plugin formatter.
- [Back up the agent home](./backup.md) covers the daily `ug-backup`: first-run repo creation, snapshot contents from omp, pi, agy, Claude Code, OpenCode and Hermes, retries, check failure, retention and pruning, and the `backup/last` and `root/status/backup-last` records.
- [Nightly dream](./dream.md) covers `agent-dream`: skip, the read-only OpenCode review, the visible dated session, sources from omp, pi, agy, Claude Code, OpenCode and Hermes, failures, host health, and the lock.
- [Nightly dream trigger](./dream-trigger.md) covers the `dream` switch in `host/facts`: the launchd job, the OpenCode automation that `agent-dream-automation` creates, verifies, replaces (delete and recreate) and removes, and the warning `agent-check` prints when it is missing or differs.
- [Requirements check](./requirements-check.md) covers `agent-check` warnings for omp, pi and agy settings, Hermes settings, synced config, auth, pin, missing modules, policy and Anthropic credential entries, guard files, the Hermes gateway service, password, process and listener, agent-config files and skills.
- [Agent memory](./agent-memory.md) covers `agent-remember`, the inbox lock and cap, the memory repo setup and switch, and the `agent-check` memory warnings.
- [Hermes Mobile Gateway](./hermes-gateway.md) covers the `com.underground.agent-hermes` daemon and `code/agent-hermes`: `--address`, `--password-set`, `--healthy`, `--once`, the tailnet-only mobile API on port 9120, the managed loopback webapp settings, and the `agent-check` warnings.

## Not drivable in the stand-in

- `host/bin/ug-setup`, `host/bin/ug-agent-setup`: real users, launchd, sudoers, downloads. Only their usage errors can be driven (`$U owner "$RUN" -- host/bin/ug-setup x` exits 64 with `usage: ug-setup`). The `agent memory` step is driven as `agent-remember --setup` instead. The stand-in cannot chown to root, download or run uv/Python and only stages the bundled provider at `root/hermes/1/source/plugins/model-providers/claude-agent`, so it does not model setup's Hermes `.installed` pin+extras marker (from the extras array), `.launcher` refresh, root-owned `root/hermes/cache-<pin>` tar plus `.sha256` reuse/pruning or source re-extraction; the setup fixture in `tests/setup.bash` run by CI covers those.
- The herdr-core daemon (`com.underground.agent-herdr`, `code/agent-herdr`) and its key login over ssh; `ugv up` renders `code/agent-herdr` but never runs it.
- The OpenCode service (`com.underground.agent-opencode`, `code/agent-opencode`) and OpenCode itself; `ugv up` renders and installs `code/agent-opencode` but never runs it, and the opencode stub only answers `--version`.
- The Hermes gateway process (`com.underground.agent-hermes`), its mobile API authentication (no browser HTML bundle), the real `/api/health` answer, and the `hermes` CLI behind the stub, including the real launcher's `--ug-check-extras` Python import check and `--ug-check-policy` check (`underground_hermes.py` with its OAuth/base-URL/relay/policy rules); drive `code/agent-hermes` by hand with the `ifconfig`, `curl` and `hermes` stubs and the `claude` stream-json stub (which tolerates the model-call `--no-session-persistence` and other extra flags).
- The LaunchAgents (`com.underground.backup`, `com.underground.sources`) and their schedules; drive `host/bin/ug-backup` and `host/bin/ug-sync` by hand instead.
