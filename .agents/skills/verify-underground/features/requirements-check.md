# Requirements check

`agent-check` compares omp settings, guard files, shared instructions and memory with `host/requirements`.

## Sub-features

- `check-met` every setting, file and skill is met: no output, exit 0, no `omp plugin list` call.
- `check-unmet` one warning per unmet setting: wrong value, unset (no `value`), unknown key.
- `check-missing-file` a `file` line whose path is absent in the agent home: `~/<path> is missing; ...`.
- `check-missing-skill` a `skill` line whose skill is in none of its harness's skill trees: `the <name> skill is missing; ...`.
- `check-plugin-skill` a skill that only an enabled omp plugin has is met; the same plugin with `"enabled": false` is not.
- `check-plugins-fail` `omp plugin list` fails while a skill is not in the user skills dir: one `cannot read the omp plugins (omp plugin list failed)` line instead of the missing-skill lines.
- `check-omp-fails` `omp config list` fails: one `cannot read the omp settings (omp config list failed)` line instead of the setting checks.
- `check-not-json` omp prints something that is not a JSON object: `(omp printed settings that are not json)`.
- `check-bad-line` a line of the requirements file that is neither `setting`, `file` nor `skill`: `agent-check cannot read this line of ...`.
- `check-usage` two or more arguments: usage on stderr, exit 64.
- `check-unreadable` the requirements file is unreadable or absent: `agent-check: cannot read the requirements file ...` on stderr, exit 1.
- `check-omp` the owner sees the same lines as `omp-stub: warning notice:` lines when they type `omp` in a herdr-core terminal.

## How to get to it (user POV)

- The owner starts `omp` from a herdr-core terminal.
- The agent runs `/Library/Underground/code/bin/agent-check` to check the installed requirements.
- The owner runs `host/bin/ug-setup`; its last step `agent check` prints `every requirement is met` or one warning per line. Not drivable in the stand-in (real users and `sudo`); only `host/bin/ug-setup x` (exit 64, usage) runs.

## Driving it with ugv

Preconditions:

- Repo root; `U=.agents/skills/verify-underground/scripts/ugv`, `RUN=$(date +%Y%m%d-%H%M%S)-reqcheck`, `$U up "$RUN"`, `B=/private/tmp/ugv-$RUN`.
- `$U doctor "$RUN"` ends with `doctor: ok`.
- `ugv up` creates the required files and sets the omp stub configuration to match `host/requirements`.

- **All met (`check-met`).** The agent runs the check. Run `$U agent "$RUN" --label check-met -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`, empty stdout and stderr; the step calls the omp stub with `config list --json` and prints no requirement warning. The same result with the default requirements path: `$U agent "$RUN" --label check-met-default -- code/bin/agent-check` (exit `0`, no output), and from the code dir: `$U agent "$RUN" --label check-met-cwd --cwd root -- code/bin/agent-check code/requirements` (exit `0`, no output).
- **Look: met settings.** Run `$U look "$RUN" check-met -- /usr/bin/jq -c . fixtures/omp-config.json`. One line: `{"memory.backend":{"value":"mnemopi"},"mnemopi.scoping":{"value":"global"},"mnemopi.autoRetain":{"value":"false"},"mnemopi.noEmbeddings":{"value":"true"},"skills.enabled":{"value":"true"}}`.
- **Session start, all met (`check-omp`).** The owner types `omp` in the herdr-core terminal. Run `$U agent "$RUN" --label check-omp-met -- code/session-bin/omp`. Exit `0`; stdout is `omp-stub: session started in $B/agent-home` and only one notice, `omp-stub: warning notice: no good backup yet; read ~/.local/share/underground/backup/backup.log in the owner account`. No requirement notice.
- **Seed a missing skill.** The host requirements no longer name a skill, so use a scratch file. Run `$U look "$RUN" seed-skill-req -- /bin/bash -c 'printf "skill dream-review: the review flow loads this skill\n" > agent-home/reqs-skill && cat agent-home/reqs-skill'`. Exit `0`.
- **Missing skill (`check-missing-skill`).** Run `$U agent "$RUN" --label check-missing-skill -- code/bin/agent-check "$B/agent-home/reqs-skill"`. Exit `0`, empty stderr, stdout is only `the dream-review skill is missing; underground needs it: the review flow loads this skill. install the omp plugin that has it, or add it to your agent-config skills/`. Stub calls show `omp: ... argv=plugin list --json`.
- **Seed a plugin skill.** Install a fake arkan plugin that has the skill. Run `P=$B/agent-home/.omp/plugins/cache/plugins/arkan___arkan___0.1.7; mkdir -p $P/skills/dream-review && printf '# dream-review from the arkan plugin\n' > $P/skills/dream-review/SKILL.md && /usr/bin/jq -n --arg p "$P" '{npm:[],marketplace:[{id:"arkan@arkan",scope:"user",entries:[{scope:"user",installPath:$p,version:"0.1.7"}]}]}' > $B/fixtures/omp-plugins.json`, then `$U look "$RUN" seed-plugin-skill -- cat fixtures/omp-plugins.json`. It shows one `marketplace` entry `arkan@arkan` whose `installPath` is `$B/agent-home/.omp/plugins/cache/plugins/arkan___arkan___0.1.7`.
- **Plugin skill (`check-plugin-skill`).** Run `$U agent "$RUN" --label check-plugin-skill -- code/bin/agent-check "$B/agent-home/reqs-skill"`. Exit `0`, empty stdout and stderr. Stub calls show `omp: ... argv=plugin list --json`.
- **Disabled plugin (`check-plugin-skill`).** Disable the plugin entry. Run `/usr/bin/jq '.marketplace[0].entries[0].enabled = false' $B/fixtures/omp-plugins.json > $B/fixtures/p.json && mv $B/fixtures/p.json $B/fixtures/omp-plugins.json`, then `$U look "$RUN" seed-plugin-disabled -- /usr/bin/jq -c '.marketplace[0].entries[0].enabled' fixtures/omp-plugins.json` (prints `false`) and `$U agent "$RUN" --label check-plugin-disabled -- code/bin/agent-check "$B/agent-home/reqs-skill"`. Exit `0`; stdout is only the `the dream-review skill is missing; ...` line.
- **Plugins fail (`check-plugins-fail`).** Run `$U fault "$RUN" omp-plugins 1`, then `$U agent "$RUN" --label check-plugins-fail -- code/bin/agent-check "$B/agent-home/reqs-skill"`. Exit `0`, empty stderr, stdout is only `agent-check cannot read the omp plugins (omp plugin list failed), so 1 skills that underground needs are not checked`. Stub calls show `omp: ... argv=plugin list --json` and `omp:   fault omp-plugins: exit 1`. Then `$U fault "$RUN" omp-plugins clear` prints `fault omp-plugins cleared`.
- **Restore the skill.** Run `$U look "$RUN" seed-skill-restored -- /bin/sh -c 'mkdir -p agent-home/.omp/agent/skills/dream-review && printf "# dream-review\n" > agent-home/.omp/agent/skills/dream-review/SKILL.md'`, then `$U agent "$RUN" --label check-skill-restored -- code/bin/agent-check "$B/agent-home/reqs-skill"`. Exit `0`, no output; the user copy meets the skill.
- **Seed unmet settings.** Make one value wrong, one unset and one unknown to this omp. Run `$U look "$RUN" seed-unmet -- /bin/bash -c '/usr/bin/jq ".\"memory.backend\".value = \"local\" | del(.\"mnemopi.scoping\".value) | del(.\"skills.enabled\")" fixtures/omp-config.json > fixtures/omp-config.new && mv fixtures/omp-config.new fixtures/omp-config.json && cat fixtures/omp-config.json'`. The file shows `"memory.backend": {"value": "local"}`, `"mnemopi.scoping": {}` and no `skills.enabled` key.
- **Unmet settings (`check-unmet`).** Run `$U agent "$RUN" --label check-unmet -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`, empty stderr, stdout has exactly three lines in requirements order:
  `memory.backend is local; underground needs mnemopi: the nightly dream reviews and consolidates the agent's mnemopi memory. set it in your agent-config config.yml`
  `mnemopi.scoping is unset; underground needs global: the dream reads one shared memory bank, not one bank per project. set it in your agent-config config.yml`
  `skills.enabled is not a setting of this omp; underground needs true: agent skills load when the user invokes one. update omp`
- **Session start, unmet (`check-omp`).** Run `$U agent "$RUN" --label check-omp-warn -- code/session-bin/omp`. Exit `0`; after the backup notice, stdout has the three lines above, each prefixed `omp-stub: warning notice: `.
- **Look: what the session got.** Run `$U look "$RUN" check-omp-warn -- /usr/bin/grep -c 'underground needs' calls/omp.log`. Prints `1`: the one `UG_NOTICES=$'no good backup yet; ...\nmemory.backend is local; ...\nmnemopi.scoping is unset; ...\nskills.enabled is not a setting of this omp; ...'` note of the session call.
- **Seed a missing file.** Move a placed instruction file away. Run `$U look "$RUN" seed-missing-file -- mv agent-home/.agents/AGENTS.md agent-home/.agents/AGENTS.md.away`. Exit `0`.
- **Missing file (`check-missing-file`).** Run `$U agent "$RUN" --label check-missing-file -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; the first stdout line is `~/.agents/AGENTS.md is missing; underground needs it: omp loads it as an instruction file. add it to your agent-config`, followed by the three setting lines.
- **Look: file is gone.** Run `$U look "$RUN" check-missing-file -- test ! -e agent-home/.agents/AGENTS.md`. Exit `0`, empty stdout.
- **omp fails (`check-omp-fails`).** Run `$U fault "$RUN" omp-config 1`, then `$U agent "$RUN" --label check-omp-fails -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; stdout is the `~/.agents/AGENTS.md is missing; ...` line and `agent-check cannot read the omp settings (omp config list failed), so 5 settings that underground needs are not checked`. Stub calls show `omp: ... argv=config list --json` and `omp:   fault omp-config: exit 1`.
- **Session start, omp fails (`check-omp`).** Run `$U agent "$RUN" --label check-omp-fails-launch -- code/session-bin/omp`. Exit `0`; stdout has `omp-stub: warning notice: ~/.agents/AGENTS.md is missing; ...` and `omp-stub: warning notice: agent-check cannot read the omp settings (omp config list failed), so 5 settings that underground needs are not checked`.
- **Look: fault state.** Run `$U look "$RUN" check-omp-fails -- cat faults/omp-config`. Prints `1`. Then `$U fault "$RUN" omp-config clear` prints `fault omp-config cleared`.
- **Seed non-JSON settings.** Run `$U look "$RUN" seed-not-json -- /bin/bash -c 'printf "omp: config store locked\n" > fixtures/omp-config.json && cat fixtures/omp-config.json'`. Prints `omp: config store locked`.
- **Non-JSON (`check-not-json`).** Run `$U agent "$RUN" --label check-not-json -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; stdout is the missing AGENTS.md line and `agent-check cannot read the omp settings (omp printed settings that are not json), so 5 settings that underground needs are not checked`. A JSON value that is not an object gives the same line: `$U look "$RUN" seed-array -- /bin/bash -c 'printf "[]\n" > fixtures/omp-config.json'`, then `$U agent "$RUN" --label check-array -- code/bin/agent-check "$B/root/code/requirements"`.
- **Look: fixture.** Run `$U look "$RUN" check-not-json -- cat fixtures/omp-config.json`. Prints `[]`.
- **Bad line (`check-bad-line`).** Run `$U look "$RUN" seed-bad-line -- /bin/bash -c 'printf "file .omp/agent/skills/dream-review/SKILL.md: needed\nsetting broken line\n" > agent-home/reqs-bad && cat agent-home/reqs-bad'`, then `$U agent "$RUN" --label check-bad-line -- code/bin/agent-check "$B/agent-home/reqs-bad"`. Exit `0`, no stub call (no `setting` line parsed), stdout is only `agent-check cannot read this line of $B/agent-home/reqs-bad: setting broken line`.
- **Usage (`check-usage`).** Run `$U agent "$RUN" --label check-usage -- code/bin/agent-check a b`. Exit `64`, empty stdout, stderr `usage: agent-check [--harness omp|all] [requirements-file]`, no `--- stub calls` block.
- **Look: no omp call.** Run `$U look "$RUN" check-usage -- /usr/bin/grep -c 'argv=config list --json' calls/omp.log`. Prints the same count as before the usage step: `15` when every bullet above ran once, including `check-met-cwd`, the five skill checks and `check-array`; `check-bad-line` adds no call.
- **Unreadable (`check-unreadable`).** Run `$U look "$RUN" seed-unreadable -- /bin/bash -c 'cp root/code/requirements agent-home/reqs-locked && chmod 000 agent-home/reqs-locked && ls -l agent-home/reqs-locked'` (shows `----------`), then `$U agent "$RUN" --label check-unreadable -- code/bin/agent-check "$B/agent-home/reqs-locked"`. Exit `1`, empty stdout, stderr `agent-check: cannot read the requirements file $B/agent-home/reqs-locked`. An absent file gives the same: `$U agent "$RUN" --label check-absent -- code/bin/agent-check "$B/agent-home/no-such-file"` exits `1` with `agent-check: cannot read the requirements file $B/agent-home/no-such-file`.
- **Session start, unreadable requirements (`check-omp`).** Run `$U look "$RUN" seed-code-unreadable -- chmod 000 root/code/requirements`, then `$U agent "$RUN" --label check-omp-unreadable -- code/session-bin/omp`. Exit `0`; the session starts with only the backup notice. The owner sees no sign of the failed check.
- **ug-setup entry.** Run `$U owner "$RUN" --label check-ug-setup-usage -- host/bin/ug-setup x`. Exit `64`, stderr `usage: ug-setup [--skip-tests]`. Its `agent check` step is not driven; report it as not verified.
- **Clean up.** Run `$U down "$RUN"`. Prints `removed $B` and `evidence: ~/scratch/verify-underground/$RUN`.

## Gotchas

- `$U agent` resolves only the command (`code/...`), not its arguments, and its cwd is `agent-home`. `code/bin/agent-check code/requirements` there exits `1` with `agent-check: cannot read the requirements file code/requirements`. Pass `"$B/root/code/requirements"` or add `--cwd root`.
- With no argument, `agent-check` reads `requirements` next to its parent directory, which is `code/requirements` in the install and `$B/root/code/requirements` in the stand-in. An old layout put it next to the binary (`code/bin/requirements`); that file is not read.
- Warnings go to stdout with exit `0`; only usage (`64`) and an unreadable requirements file (`1`) fail. Judge a step by its stdout lines, not its exit code.
- Only keys named in `requirements` are checked. Adding a made-up key to the fixture changes nothing; to get the `is not a setting of this omp` line, delete a required key (`skills.enabled`) from `fixtures/omp-config.json`.
- `omp config list` failing or printing non-JSON skips all setting checks, but `file` and `skill` lines are still checked, so the missing-file and missing-skill lines still print.
- `agent-check` calls `omp plugin list --json` only when a `skill` line is not met from `~/.omp/agent/skills/`. With the baseline scaffolding there is no plugin call; to drive the plugin path, move the user copy away first.
- `agent-check` asks the omp stub for `config list --json` to check settings.
- The plugin lookup reads `installPath` from `fixtures/omp-plugins.json` as an absolute path. Write the fake plugin under `$B` and put its full `/private/tmp/...` path in the fixture.
- At session start the check's stderr and exit code are dropped. An unreadable requirements file gives no notice at all; prove that case with `$U agent ... code/bin/agent-check`, not with `omp`.
- Prove the requirement lines in the session call's `UG_NOTICES` note in `calls/omp.log` and in the `omp-stub: warning notice:` lines; the same note also holds the backup notice.
- Fixture edits and `omp-config`/`omp-plugins` faults persist until `down`. Clear the fault before the next bullet; `fault omp-config` also makes `omp config get` fail, and `omp-plugins` affects only `omp plugin ...`.
- The underground guard blocks commands that contain `rm`; move files away with `mv` and let `$U down` remove the base.
- `host/bin/ug-setup` runs the check as the agent through `sudo`; the stand-in cannot run that path. Do not run `ug-setup` without arguments.
- `agent-check` reads guard ownership and mode with `stat -f '%Su:%Sg %Mp%Lp'`. The stand-in links `agent-stubs/stat` at `code/bin/stat` (and the `launchctl` and `lsof` stubs at the matching `code/bin/` paths), so they remain on `PATH` after `agent-start` sources `code/agent-env` and resets it; the stat stub forges `root:wheel` only for that format on the guard files and `code/ug-notices.ts` (0444) and delegates every other path and format to `/usr/bin/stat`.
