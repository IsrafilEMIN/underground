# Underground verification map

This directory is the maintained source for verifying the user-facing behavior of the Underground host scripts. Read the index before driving, then use the matching feature file as the recipe. The harness and stand-in layout are in [../SKILL.md](../SKILL.md).

## Baseline preconditions

- Work from the repo root of the worktree under test. Set `U=.agents/skills/verify-underground/scripts/ugv`.
- Build a fresh stand-in per run: `RUN=$(date +%Y%m%d-%H%M%S)-<feature>` and `$U up "$RUN"`. Base is `/private/tmp/ugv-$RUN`; this map writes it as `B=/private/tmp/ugv-$RUN`.
- `$U doctor "$RUN"` ends with `doctor: ok` before the first drive.
- The baseline from `ugv up`: no backup has run (`backup/last` and `root/status/backup-last` are missing), `sources` lists nothing, no repo exists, every `setting`, `file`, `skill` and `guard` line in `host/requirements` is met, all files and skills in `host/requirements` exist in the agent home, `agent-home/agent-memory` is a git repo with an origin and no commits, `memory_remote` is empty, no omp plugin is installed, no dream has run, no faults are set.
- Never drive the real install (`/Library/Underground`, real `HOME`, real `sudo`). Never drive a stand-in that another run created.

## Driving conventions

- Start every recipe from a fresh `ugv up` unless its preconditions say otherwise. Faults and seeded files stay until `down`.
- Owner actions go through `$U owner "$RUN" -- host/bin/...`; the owner's `omp` in a herdr-core terminal and other agent actions go through `$U agent "$RUN" [--cwd <folder>] -- code/...` (`code/session-bin/omp` and `code/session-bin/claude` are the session starts); observations through `$U look "$RUN" <label> -- <cmd>`.
- Give every step a `--label` that names the sub-feature ID, so the evidence dir reads as the proof.
- Treat commands as literal. Quoted strings and flags are exact.
- Seed state with plain writes under `$B`; make the write a `look` step when the seeded value is part of the proof.
- `$U down "$RUN"` at the end, and after every failed attempt.

## Proof and skip reporting

- Each sub-feature proof is: the action step (command, stdout, stderr, exit), its stub calls, and a `look` step that reads the resulting state.
- Notices are proven by the `UG_NOTICES=...` note in the step's `calls/omp.log` (what the agent session received). All notices, the backup notice included, are made on the agent side by `code/agent-start`. The `omp-stub: warning notice:` stdout lines are a convenience; `ug-notices.ts` never runs in the stand-in.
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

- [Start an agent session](./session-start.md) covers `omp` and `claude` in a herdr-core terminal: the zsh files, the folder cases (plain folder, main checkout, linked worktree, non-GitHub origin), the notices from the backup record, the dream, the requirements check and the last sync, and the background sync with its reset guard and cleanup. OpenCode is a service, not a session start.
- [Sync source repos to the agent](./sync-sources.md) covers the owner's `sources` list, unpacked into the agent home by `host/bin/ug-sync` (run by a LaunchAgent every minute), including schema 2 compilation with `host/lib/config-compiler.rb`, the `.ug-config-state.json` drift manifest from `config-state.rb`, `--adopt` preview of all compiled drift, `--accept <relative-path>` repair and drift reporting, plus native compilation with `--adopt`/`--accept native-<64hex>` migration tokens, drift with no partial writes, and stale native outputs left in place untracked after warning.
- [Back up the agent home](./backup.md) covers the daily `ug-backup`: first-run repo creation, snapshot contents from omp, Claude Code and OpenCode, retries, check failure, retention and pruning, and the `backup/last` and `root/status/backup-last` records.
- [Nightly dream](./dream.md) covers `agent-dream`: skip, the read-only omp review turns, the visible dated session, sources from omp, Claude Code and OpenCode, failures, host health, and the lock.
- [Nightly dream trigger](./dream-trigger.md) covers the `dream` switch in `host/facts`: the launchd job, the OpenCode automation that `agent-dream-automation` creates, verifies, replaces (delete and recreate) and removes, and the warning `agent-check` prints when it is missing or differs.
- [Requirements check](./requirements-check.md) covers `agent-check` warnings for omp, Claude Code and OpenCode settings, synced config, guard files, agent-config files and skills, the dream automation and the OpenCode service.
- [Agent memory](./agent-memory.md) covers `agent-remember`, the inbox lock and cap, the memory repo setup and switch, and the `agent-check` memory warnings.

## Not drivable in the stand-in

- `host/bin/ug-setup`, `host/bin/ug-agent-setup`: real users, launchd, sudoers, downloads. Only their usage errors can be driven (`$U owner "$RUN" -- host/bin/ug-setup x` exits 64 with `usage: ug-setup`). The `agent memory` step is driven as `agent-remember --setup` instead.
- The herdr-core daemon (`com.underground.agent-herdr`, `code/agent-herdr`) and its key login over ssh; `ugv up` renders `code/agent-herdr` but never runs it.
- The OpenCode service (`com.underground.agent-opencode`, `code/agent-opencode`) and OpenCode itself; `ugv up` renders and installs `code/agent-opencode` but never runs it, and the opencode stub only answers `--version`.
- The Claude Code CLI behind the `claude` stub: plugin install and session start are accepted by the stub, and the real model call is not run.
- The LaunchAgents (`com.underground.backup`, `com.underground.sources`) and their schedules; drive `host/bin/ug-backup` and `host/bin/ug-sync` by hand instead.
