# Nightly dream trigger

`host/facts` selects one nightly dream trigger with `dream`: `launchd` (the default) keeps the `com.underground.agent-dream` job at 04:00, and `opencode` makes `ug-agent-setup` create one OpenCode automation named `underground nightly dream` instead. The API requires a session for a shell action, so the automation runs in the dedicated session `ses_underground_dream`, which setup creates once and reuses. Its shell action runs `/bin/bash <code>/agent-dream >> <root>/logs/agent-dream.log 2>&1`, so the dream still writes the log that session notices read. `agent-dream-automation ensure` reconciles the selected trigger: it creates the automation when it is absent, leaves it alone when it matches, replaces it when it differs, resumes it when it is paused, and deletes it when the host switches back to launchd. `agent-check` warns when the session or automation is missing, differs or is duplicated.

## Sub-features

- `dream-trigger-launchd` launchd mode leaves no automation and says launchd runs the dream.
- `dream-trigger-session` opencode mode creates the fixed session once and does not create it again.
- `dream-trigger-create` opencode mode creates the automation in that session with the stable name, 04:00 cron, host timezone, agent home and the agent-dream command.
- `dream-trigger-same` a second ensure against a matching automation only reads the list and the session.
- `dream-trigger-diff` a wrong cron is deleted and recreated; a paused automation is resumed.
- `dream-trigger-dup` extra copies of the automation are removed.
- `dream-trigger-off` switching facts back to launchd removes the automation.
- `dream-check` agent-check warns for a missing, different or duplicated automation and a missing session, is silent when it matches, and does nothing in launchd mode.

## How to get to it (user POV)

- The owner sets `dream=opencode` or `dream=launchd` in `host/facts` in the underground checkout and runs `host/bin/ug-agent-setup`; setup installs the fact as `/Library/Underground/code/facts`. `host/bin/ug-setup` runs the agent setup too.
- The owner or agent runs `/Library/Underground/code/bin/agent-dream-automation ensure` or leaves `host/bin/ug-agent-setup` to run it.
- `code/bin/agent-check code/requirements` runs at every session start, and `host/bin/ug-setup` runs it in its `agent check` step.
- The OpenCode TUI lists the automation by its name.

## Driving it with ugv

Preconditions:

- Repo root; `U=.agents/skills/verify-underground/scripts/ugv`, `RUN=$(date +%Y%m%d-%H%M%S)-dream-trigger`, `$U up "$RUN"`, `B=/private/tmp/ugv-$RUN`.
- `$U doctor "$RUN"` ends with `doctor: ok`.
- Baseline from `ugv up`: `$B/root/code/facts` has `dream=launchd`, `$B/fixtures/automations.json` is `{"data":[]}`, `$B/fixtures/session.json` is absent, no faults. Run the bullets in this order.

- **launchd, no automation (`dream-trigger-launchd`).** Run `$U agent "$RUN" --label dream-trigger-launchd -- code/agent-dream-automation ensure`. Exit `0`; stdout is `launchd runs the nightly dream; no opencode automation`. The only stub call is `opencode: ... argv=api get /api/experimental/automation`.
- **Seed opencode mode.** Run `$U look "$RUN" dream-trigger-seed-mode -- sed -i '' 's/^dream=launchd$/dream=opencode/' root/code/facts`, then `$U look "$RUN" dream-trigger-mode -- grep '^dream=' root/code/facts`. Prints `dream=opencode`.
- **Create (`dream-trigger-create`).** Run `$U agent "$RUN" --label dream-trigger-create -- code/agent-dream-automation ensure`. Exit `0`; stdout is `created the opencode automation for 04:00 daily`. Stub calls show `argv=api get /api/experimental/automation`, `argv=api get /api/session/ses_underground_dream` (missing), `argv=api post /api/session --data {...}`, then `argv=api post /api/experimental/automation --data {...}`.
- **Look: the session.** Run `$U look "$RUN" dream-trigger-session -- cat fixtures/session.json`. One line with `"id":"ses_underground_dream"`, `"title":"underground nightly dream"` and `"location":{"directory":"$B/agent-home"}`.
- **Look: the automation.** Run `$U look "$RUN" dream-trigger-created -- /usr/bin/jq -c '.data' fixtures/automations.json`. One entry with `"name":"underground nightly dream"`, `"directory":"$B/agent-home"`, `"sessionID":"ses_underground_dream"`, `"trigger":{"type":"cron","cron":"0 4 * * *","tz":"..."}`, `"status":"active"` and `"action":{"type":"shell","command":"/bin/bash $B/root/code/agent-dream >>$B/root/logs/agent-dream.log 2>&1"}`.
- **Look: the command.** Run `$U look "$RUN" dream-trigger-command -- /usr/bin/jq -r '.data[0].action.command' fixtures/automations.json`. Prints the exact shell command above.
- **Same (`dream-trigger-same`).** Run `$U agent "$RUN" --label dream-trigger-same -- code/agent-dream-automation ensure`. Exit `0`; stdout is `no change: the opencode automation runs the dream at 04:00 daily`. This step's stub calls are `argv=api get /api/experimental/automation` and `argv=api get /api/session/ses_underground_dream`; there is no `post` or `delete`.
- **Check matching (`dream-check`).** Run `$U agent "$RUN" --label dream-check-met -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; stdout and stderr are empty. Stub calls show `api get /api/experimental/automation` and `api get /api/session/ses_underground_dream`.
- **Seed a missing session.** Run `$U look "$RUN" dream-trigger-seed-no-session -- mv fixtures/session.json fixtures/session.away`, then `$U agent "$RUN" --label dream-check-no-session -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; stdout is only `the nightly dream session is missing; run host/bin/ug-agent-setup`. Then `$U agent "$RUN" --label dream-trigger-session-restore -- code/agent-dream-automation ensure` prints `recreated the nightly dream session; no change to the opencode automation` (stub calls show `api post /api/session`), and `$U look "$RUN" dream-trigger-session-back -- cat fixtures/session.json` shows the session again.
- **Seed a different cron.** Run `$U look "$RUN" dream-trigger-seed-diff -- /usr/bin/jq '.data[0].trigger.cron = "0 3 * * *"' fixtures/automations.json > fixtures/automations.new && mv fixtures/automations.new fixtures/automations.json && /usr/bin/jq -r '.data[0].trigger.cron' fixtures/automations.json`. Prints `0 3 * * *`.
- **Check differs (`dream-check`).** Run `$U agent "$RUN" --label dream-check-differs -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; stdout is one line `the nightly dream automation differs (cron 0 3 * * *, directory $B/agent-home, /bin/bash $B/root/code/agent-dream >>$B/root/logs/agent-dream.log 2>&1); run host/bin/ug-agent-setup`.
- **Replace (`dream-trigger-diff`).** Run `$U agent "$RUN" --label dream-trigger-replace -- code/agent-dream-automation ensure`. Exit `0`; stdout is `replaced the opencode automation so it runs 04:00 daily`. Stub calls show `api get`, `api delete /api/experimental/automation/<id>` and `api post ...`. Then `$U look "$RUN" dream-trigger-replaced -- /usr/bin/jq -r '.data[0].trigger.cron' fixtures/automations.json` prints `0 4 * * *`.
- **Seed paused.** Run `$U look "$RUN" dream-trigger-seed-paused -- /usr/bin/jq '.data[0].status = "paused"' fixtures/automations.json > fixtures/automations.new && mv fixtures/automations.new fixtures/automations.json && /usr/bin/jq -r '.data[0].status' fixtures/automations.json`. Prints `paused`.
- **Resume (`dream-trigger-diff`).** Run `$U agent "$RUN" --label dream-trigger-resume -- code/agent-dream-automation ensure`. Exit `0`; stdout is `resumed the opencode automation for 04:00 daily`. Stub calls show `api get` and `api post /api/experimental/automation/<id>/resume`. Then `$U look "$RUN" dream-trigger-resumed -- /usr/bin/jq -r '.data[0].status' fixtures/automations.json` prints `active`.
- **Seed a duplicate (`dream-trigger-dup`).** Run `$U look "$RUN" dream-trigger-seed-dup -- /usr/bin/jq '.data += [.data[0] + {id: "aut_duplicate"}]' fixtures/automations.json > fixtures/automations.new && mv fixtures/automations.new fixtures/automations.json && /usr/bin/jq '.data | length' fixtures/automations.json`. Prints `2`.
- **Check duplicate (`dream-check`).** Run `$U agent "$RUN" --label dream-check-dup -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; stdout is `there are 2 nightly dream automations; run host/bin/ug-agent-setup`.
- **Remove the duplicate.** Run `$U agent "$RUN" --label dream-trigger-dedup -- code/agent-dream-automation ensure`. Exit `0`; stdout is `removed 1 duplicate opencode automation(s)`. Stub calls show `api get` and `api delete .../aut_duplicate`; no `post`. Then `$U look "$RUN" dream-trigger-deduped -- /usr/bin/jq '.data | length' fixtures/automations.json` prints `1`.
- **Switch back to launchd (`dream-trigger-off`).** Run `$U look "$RUN" dream-trigger-seed-off -- sed -i '' 's/^dream=opencode$/dream=launchd/' root/code/facts`, then `$U agent "$RUN" --label dream-trigger-off -- code/agent-dream-automation ensure`. Exit `0`; stdout is `removed the opencode automation; launchd runs the nightly dream`. Stub calls show `api get` and `api delete`. Then `$U look "$RUN" dream-trigger-off-store -- /usr/bin/jq '.data | length' fixtures/automations.json` prints `0`.
- **Check is silent in launchd mode (`dream-check`).** Run `$U agent "$RUN" --label dream-check-launchd -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`, empty stdout and stderr, and no `opencode` call in the step's calls.
- **Clean up.** Run `$U down "$RUN"`. Prints `removed $B` and `evidence: ~/scratch/verify-underground/$RUN`.

## Gotchas

- `agent-dream-automation` resolves its own directory with `pwd -P`, so on macOS a `$B` under `/var/folders` appears as `/private/var/folders` in the created command. Compare the `/private` path in the evidence, not the `$B` spelling.
- `agent-check` only reads the automation when `dream=opencode`. In launchd mode it makes no `opencode` call, so there is nothing to see in `calls/opencode.log`.
- The stub keeps automations in `fixtures/automations.json`; edits and duplicate seeds persist until `$U down`. Reset it with `{"data":[]}` only by rewriting the file.
- The API refuses a shell action without a session (`A shell action needs a session`). The fixed session ID makes the create safe to retry; do not replace it with a random session.
- In the stand-in, `fixtures/session.json` holds the dedicated session. Removing it makes `agent-check` warn until the next `ensure` recreates it.
- `agent-dream` holds `~/.omp/agent/dreams/.lock` with `lockf`, so a second run that overlaps the first prints `skipped: another dream holds ...` and exits 0. A sequential second run is not skipped (its window is unchanged), so the switch, not the lock, keeps the two triggers exclusive.
- `host/bin/ug-agent-setup` and `host/bin/ug-setup` are not drivable in the stand-in. The launchd/opencode gate in the service list is covered by `tests/run 12.8`; the setup flow itself is not driven.
