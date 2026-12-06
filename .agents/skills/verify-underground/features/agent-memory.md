# Agent memory

The agent keeps durable notes in a private git repo at `~/agent-memory`. `agent-remember` appends one dated line to `inbox.md`; the nightly dream turns processed entries into `topics/<topic>.md` and clears them from the inbox. `agent-check` warns when the repo is missing, is not a git repo, has no remote, or has unpushed commits older than a day, and the warning shows as a notice at the next session start. The daily backup includes the repo.

## Sub-features

- `remember-append` appends exactly one line per call, including under concurrent calls, and never rewrites the inbox.
- `remember-format` writes `- <ISO UTC> [<harness> <session id or ->] <text>`, detects OpenCode, omp, pi, Claude Code and agy sessions from the environment, and normalizes runs of whitespace.
- `remember-refuse` refuses empty text and obvious secrets (tokens, keys, JWTs, private keys) without echoing them.
- `setup-layout` makes `~/agent-memory` mode 700 with `README.md`, `inbox.md`, `.gitignore`, `topics/` and a git repo; it never overwrites existing content.
- `setup-clone` clones the configured `memory_remote` when the dir is absent, and adds `origin` to an existing local repo without touching its files.
- `check-memory` prints one line for a missing dir, a non-repo, a repo with no remote, and an unpushed commit older than a day; it is quiet when the repo is clean and pushed.
- `backup` includes `agent-memory` in the daily snapshot.
- `session-notice` shows a `check-memory` line as a warning notice when the owner starts `omp`.

## How to get to it (user POV)

- In any harness shell (OpenCode, Claude Code, omp, pi, agy) as `ugagent`, run `agent-remember '<text>'`. `code/bin` is on PATH through `code/agent-env`, which every entry point loads.
- The owner runs `sudo host/bin/ug-setup`; it pulls main and runs `host/bin/ug-agent-setup`, whose `agent memory` step runs `agent-remember --setup` as `ugagent`.
- The owner sets `memory_remote` in `host/facts` to the clone URL (empty until the GitHub repo exists) and runs setup again.
- `code/bin/agent-check code/requirements` prints the memory warnings; the session start passes them to the harness as notices.

## Driving it with ugv

Preconditions:

- Repo root; `U=.agents/skills/verify-underground/scripts/ugv`, `RUN=$(date +%Y%m%d-%H%M%S)-agent-memory`, `$U up "$RUN"`, `B=/private/tmp/ugv-$RUN`, and `$U doctor "$RUN"` ends with `doctor: ok`.
- Baseline from `ugv up`: `agent-home/agent-memory` is a mode 700 git repo with `origin https://github.com/IsrafilEMIN/agent-memory.git` and no commits, so `agent-check` is quiet; `code/bin/agent-remember` is installed, and `memory_remote=` in `code/facts` is empty.

- **Append (`remember-append`).** Run `$U agent "$RUN" --label remember-first --env OPENCODE_SESSION_ID=ses_ugv -- code/bin/agent-remember 'the guard blocks a whole bash command when any argument matches'`. Exit `0`, empty stdout and stderr. Then `$U look "$RUN" remember-first-state -- cat agent-home/agent-memory/inbox.md`: one line, `- <ISO UTC> [opencode ses_ugv] the guard blocks ...`.
- **Second append (`remember-append`).** Run `$U agent "$RUN" --label remember-second -- code/bin/agent-remember 'a second note'`, then `$U look "$RUN" remember-second-state -- wc -l agent-home/agent-memory/inbox.md`. Prints `2`; the first line is unchanged.
- **Normalize (`remember-format`).** Run `$U agent "$RUN" --label remember-normalize -- code/bin/agent-remember '  spaced   text  '`, then `$U look "$RUN" remember-normalize-state -- tail -n 1 agent-home/agent-memory/inbox.md`. The text is `spaced text` with `[unknown -]`; no double spaces and no leading or trailing space.
- **Refuse a secret (`remember-refuse`).** Run `$U agent "$RUN" --label remember-secret -- code/bin/agent-remember 'token ghp_abcdefghijklmnopqrstuvwx'`. Exit `1`, stderr `agent-remember: refusing text that looks like a secret; write what it is and where it is stored instead`, no new inbox line. An empty argument exits `1` with `empty text`.
- **Local setup (`setup-layout`).** Run `$U agent "$RUN" --label setup-local --env UG_MEMORY_DIR=$B/agent-home/memory-local -- code/bin/agent-remember --setup`. Exit `0`, stdout `ready $B/agent-home/memory-local (no remote yet)`. Then `$U look "$RUN" setup-local-state -- /bin/sh -c 'stat -f %Lp agent-home/memory-local; ls -A agent-home/memory-local; cat agent-home/memory-local/README.md'`. Mode `700`; `README.md`, `inbox.md`, `.gitignore`, `topics`, `.git`; README starts `# Agent memory`.
- **Local setup is idempotent (`setup-layout`).** Run `$U look "$RUN" setup-local-sentinel -- /bin/sh -c 'printf "sentinel\n" > agent-home/memory-local/README.md; printf "keep\n" >> agent-home/memory-local/inbox.md'`, then the same `--setup` step again. Exit `0`; `README.md` is still `sentinel` and `inbox.md` still says `keep`.
- **Clone (`setup-clone`).** Make a bare origin with one commit. Run `$U look "$RUN" seed-origin -- /bin/sh -c 'git init -q --bare origins/memory.git && git -C origins/memory.git symbolic-ref HEAD refs/heads/main && mkdir -p seeds/memory && git -C seeds/memory init -q && printf "seeded\n" > seeds/memory/README.md'`, then `$U git "$RUN" -- -C seeds/memory add README.md`, `$U git "$RUN" -- -C seeds/memory commit -qm seed`, `$U git "$RUN" -- -C seeds/memory push -q "$B/origins/memory.git" HEAD:main`. Then `$U agent "$RUN" --label setup-clone --env UG_MEMORY_DIR=$B/agent-home/memory-clone -- code/bin/agent-remember --setup "$B/origins/memory.git"`. Exit `0`, stdout `ready $B/agent-home/memory-clone`; `$U look "$RUN" setup-clone-state -- /bin/sh -c 'cat agent-home/memory-clone/README.md; git -C agent-home/memory-clone remote get-url origin'` prints `seeded` and `$B/origins/memory.git`.
- **Add a remote (`setup-clone`).** Run `$U agent "$RUN" --label setup-remote --env UG_MEMORY_DIR=$B/agent-home/memory-local -- code/bin/agent-remember --setup "$B/origins/memory.git"`. Exit `0`, stdout `ready $B/agent-home/memory-local (origin added)`; the sentinel README is unchanged.
- **Missing dir (`check-memory`).**  Move the repo away: `$U look "$RUN" check-missing-seed -- mv agent-home/agent-memory agent-home/agent-memory.away`, then `$U agent "$RUN" --label check-missing -- code/bin/agent-check "$B/root/code/requirements"`. Exit `0`; the only line is `~/agent-memory is missing; underground needs it: the agent keeps durable notes in a private git repo. run host/bin/ug-agent-setup as the owner`.
- **Not a repo (`check-memory`).** Restore and remove `.git`: `$U look "$RUN" check-repo-seed -- /bin/sh -c 'mv agent-home/agent-memory.away agent-home/agent-memory && mv agent-home/agent-memory/.git agent-home/agent-memory/.git.away'`, then the check. Exit `0`; stdout is `~/agent-memory is not a git repo; ...`.
- **No remote (`check-memory`).** Restore `.git` and remove origin: `$U look "$RUN" check-remote-seed -- /bin/sh -c 'mv agent-home/agent-memory/.git.away agent-home/agent-memory/.git && git -C agent-home/agent-memory remote remove origin'`, then the check. Exit `0`; stdout is `~/agent-memory has no remote; ... the owner adds memory_remote to host/facts and runs host/bin/ug-agent-setup`.
- **Unpushed old commit (`check-memory`).** Make a fresh bare remote and add a commit dated three days ago: `$U look "$RUN" check-unpushed-seed -- /bin/sh -c 'git init -q --bare "$0" && git -C agent-home/agent-memory remote add origin "$0"; d=$(( $(date +%s) - 259200 )); GIT_AUTHOR_DATE="@$d +0000" GIT_COMMITTER_DATE="@$d +0000" git -C agent-home/agent-memory -c user.name=ug -c user.email=ug@example.invalid commit -q --allow-empty -m old' "$B/origins/check.git"`, then the check. Exit `0`; stdout is `~/agent-memory has 1 unpushed commit, 3 days old; ... the agent pushes it`.
- **Pushed (`check-memory`).** Push the commit: `$U look "$RUN" check-pushed-seed -- /bin/sh -c 'git -C agent-home/agent-memory push -q -u origin HEAD:main && git -C agent-home/agent-memory fetch -q origin'`, then the check. Exit `0`, empty stdout.
- **New unpushed commit (`check-memory`).** Add a commit now: `$U look "$RUN" check-fresh-seed -- git -C agent-home/agent-memory -c user.name=ug -c user.email=ug@example.invalid commit --allow-empty -qm fresh`, then the check. Exit `0`, empty stdout: the commit is not older than a day.
- **Session notice (`session-notice`).** Remove `.git` again and start a session: `$U look "$RUN" notice-seed -- mv agent-home/agent-memory/.git agent-home/agent-memory/.git.away`, then `$U agent "$RUN" --label notice -- code/session-bin/omp`. Exit `0`; stdout has `omp-stub: warning notice: ~/agent-memory is not a git repo; ...`, and the step's `calls/omp.log` carries the same line in `UG_NOTICES=`.
- **Restore and back up (`backup`).** Restore `.git`, then run `$U owner "$RUN" --label backup -- host/bin/ug-backup`. Exit `0`; `$U look "$RUN" backup-list -- tar -tf backup-repo/snapshots/001.tar` lists `./agent-memory/`, `./agent-memory/inbox.md`, `./agent-memory/README.md`, `./agent-memory/.git/` and `./agent-memory/topics/`.
- **Clean up.** Run `$U down "$RUN"`.

## Gotchas

- `agent-remember` defaults to `$HOME/agent-memory`; use `UG_MEMORY_DIR` for a scratch repo in the stand-in. The live `~/agent-memory` must never be created by a verification.
- The baseline memory repo has no commits, so `agent-check` cannot warn about unpushed work until you add one. `git remote` alone is enough to meet the remote check.
- The `ug-agent-setup` `agent memory` step itself is not drivable: it runs as `ugagent` through real `sudo`. Drive `agent-remember --setup` directly, and report the setup step as not verified.
- `agent-remember --setup` reads `memory_remote` from the `facts` file next to `code/bin`, which is empty in the baseline. Pass a remote argument to drive the clone path.
- The memory repo is a real git repo; no git stub exists. `ugv` writes `.gitconfig` only to keep GitHub URLs offline, so a local bare remote is the only clone path the stand-in drives.
- The underground guard blocks commands that contain `rm`; move files away and let `$U down` remove the base.
- The backup snapshot includes `.git`, because the whole `agent-memory` directory is included. That is intended: the restore keeps the repo history.
