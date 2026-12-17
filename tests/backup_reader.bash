# shellcheck shell=bash

bt_home() {
  ug_mktemp_dir
  BT_HOME=$UG_TMPDIR/home
  BT_ROOT=$UG_TMPDIR/root
  BT_MANIFEST=$BT_ROOT/code/backup-paths
  BT_TAR=$UG_TMPDIR/agent-home-tar
  mkdir -p "$BT_HOME/.omp/agent" "$BT_HOME/scratch" "$BT_ROOT/code"
  cp "$UG_REPO_ROOT/host/backup-paths" "$BT_MANIFEST"
  render "$UG_REPO_ROOT/host/agent/agent-home-tar" "$BT_TAR" AGENT_HOME="$BT_HOME" ROOT="$BT_ROOT"
  chmod +x "$BT_TAR"
}

bt_run() {
  bt_rc=0
  "$BT_TAR" >"$UG_TMPDIR/out.tar" 2>"$UG_TMPDIR/err" || bt_rc=$?
  bt_err=$(cat "$UG_TMPDIR/err")
}

bt_members() {
  /usr/bin/tar -tf "$UG_TMPDIR/out.tar" | LC_ALL=C sort | paste -sd ' ' -
}

bt_put() {
  mkdir -p "$(dirname "$BT_HOME/$1")"
  printf '%s\n' "$1" >"$BT_HOME/$1"
}

bt_live_db() {
  BT_DB=${1:-$BT_HOME/.omp/agent/sessions.db}
  mkdir -p "${BT_DB%/*}"
  /usr/bin/sqlite3 "$BT_DB" 'pragma journal_mode=wal;' 'create table t(v text);' "insert into t values('old');" >/dev/null ||
    fail 'cannot create the fixture database'
  mkfifo "$UG_TMPDIR/hold.in"
  /usr/bin/sqlite3 "$BT_DB" <"$UG_TMPDIR/hold.in" >"$UG_TMPDIR/hold.out" 2>&1 &
  BT_HOLDER=$!
  exec 3>"$UG_TMPDIR/hold.in"
  printf '%s\n' 'pragma wal_autocheckpoint=0;' "insert into t values('newest');" ".system touch '$UG_TMPDIR/held'" >&3
  local i
  for ((i = 0; i < 100; i++)); do
    [[ -e $UG_TMPDIR/held ]] && break
    sleep 0.05
  done
  [[ -e $UG_TMPDIR/held ]] || fail "the database holder did not start: $(cat "$UG_TMPDIR/hold.out")"
}

bt_release_db() {
  exec 3>&-
  wait "$BT_HOLDER"
}

t_3_1() {
  bt_home
  bt_put .zshrc
  bt_put .omp/settings.json
  bt_put .omp/agent/config.yml
  bt_put .omp/agent/sessions/s1.jsonl
  bt_put .omp/agent/cache/blob
  bt_put .omp/agent/models.db
  bt_put .omp/agent/models.db-wal
  bt_put .omp/agent/plugins/node_modules/dep/index.js
  bt_put .omp/agent/plugins/main.js
  bt_put scratch/notes.txt
  bt_put scratch/app/node_modules/dep/index.js
  bt_put scratch/app/main.js
  bt_run
  assert_eq 0 "$bt_rc" "the run succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/config.yml ./.omp/agent/plugins/ ./.omp/agent/plugins/main.js ./.omp/agent/sessions/ ./.omp/agent/sessions/s1.jsonl ./scratch/ ./scratch/app/ ./scratch/app/main.js ./scratch/notes.txt' \
    "$(bt_members)" 'the archive holds the agent dir and scratch without cache, models.db* and node_modules'
}

t_3_2() {
  bt_home
  bt_live_db
  cp "$BT_DB" "$UG_TMPDIR/main-only.db"
  assert_eq 0 "$(/usr/bin/sqlite3 "$UG_TMPDIR/main-only.db" "select count(*) from t where v='newest';")" \
    'the main database file lacks the newest row'
  bt_run
  bt_release_db
  assert_eq 0 "$bt_rc" "the run succeeds: $bt_err"
  mkdir "$UG_TMPDIR/x"
  /usr/bin/tar -xf "$UG_TMPDIR/out.tar" -C "$UG_TMPDIR/x" || fail 'the archive does not extract'
  local copy=$UG_TMPDIR/x/.omp/agent/sessions.db
  [[ -f $copy ]] || fail 'the archive has no .omp/agent/sessions.db'
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "$copy" 'select v from t order by v;' | paste -sd ' ' -)" 'the archived database has the row that was only in the -wal'
  assert_eq ok "$(/usr/bin/sqlite3 "$copy" 'pragma integrity_check;')" 'the archived database passes integrity_check'
}

t_3_3() {
  bt_home
  bt_live_db
  bt_run
  [[ -f $BT_DB-wal && -f $BT_DB-shm ]] || fail 'the live -wal and -shm exist during the run'
  bt_release_db
  assert_eq 0 "$bt_rc" "the run succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/sessions.db ./scratch/' "$(bt_members)" 'the archive holds the database copy and no live -wal or -shm'
}

t_3_4() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put scratch/notes.txt
  bt_put scratch/locked.txt
  chmod 000 "$BT_HOME/scratch/locked.txt"
  bt_run
  assert_eq 1 "$bt_rc" 'a run with an unreadable file in scratch fails'
  assert_contains 'agent-home-tar: tar failed' "$bt_err" 'stderr says tar failed'
  chmod 644 "$BT_HOME/scratch/locked.txt"
  bt_run
  assert_eq 0 "$bt_rc" "the same home with the file readable succeeds: $bt_err"
}

t_3_5() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put .gemini/config/config.json
  bt_put .gemini/config/plugins/agent-config/plugin.json
  bt_put .gemini/config/plugins/underground/plugin.json
  bt_put .gemini/antigravity-cli/settings.json
  bt_put .gemini/antigravity-cli/antigravity-oauth-token
  bt_put .gemini/antigravity-cli/brain/c1/.system_generated/logs/transcript.jsonl
  bt_put .gemini/antigravity-cli/cache/blob
  bt_put .gemini/antigravity-cli/bin/tool
  bt_put .gemini/antigravity-cli/builtin/skills/x/SKILL.md
  bt_put .gemini/antigravity-cli/log/a.log
  bt_put .gemini/antigravity-cli/crashes/c.dmp
  bt_put .gemini/antigravity-cli/daemon/sock
  bt_put .gemini/antigravity-cli/persistent_terminals/t1
  bt_put .gemini/antigravity-cli/presence/p1
  bt_put .gemini/antigravity-cli/updater/u1
  bt_put .gemini/antigravity-cli/cli.log
  bt_put .gemini/antigravity-cli/last_check.timestamp
  bt_put scratch/notes.txt
  /usr/bin/sqlite3 "$BT_HOME/.gemini/antigravity-cli/conversation_summaries.db" 'pragma journal_mode=wal;' 'create table t(v text);' "insert into t values('agy-row');" >/dev/null ||
    fail 'cannot create agy sqlite fixture'
  bt_run
  assert_eq 0 "$bt_rc" "the run with .gemini succeeds: $bt_err"
  assert_eq './.gemini/antigravity-cli/ ./.gemini/antigravity-cli/brain/ ./.gemini/antigravity-cli/brain/c1/ ./.gemini/antigravity-cli/brain/c1/.system_generated/ ./.gemini/antigravity-cli/brain/c1/.system_generated/logs/ ./.gemini/antigravity-cli/brain/c1/.system_generated/logs/transcript.jsonl ./.gemini/antigravity-cli/conversation_summaries.db ./.gemini/antigravity-cli/settings.json ./.gemini/config/ ./.gemini/config/config.json ./.gemini/config/plugins/ ./.gemini/config/plugins/agent-config/ ./.gemini/config/plugins/agent-config/plugin.json ./.omp/agent/ ./.omp/agent/config.yml ./scratch/ ./scratch/notes.txt' \
    "$(bt_members)" 'the archive includes .gemini config and state with conversation_summaries.db and excludes oauth token, underground plugin and volatile dirs'
}

t_3_6() {
  bt_home
  bt_put .omp/agent/config.yml
  printf 'include ../outside\n' >"$BT_MANIFEST"
  bt_run
  assert_eq 1 "$bt_rc" 'a manifest with .. fails'
  assert_contains 'bad include path' "$bt_err" 'stderr explains the bad include path'

  printf 'include /etc/passwd\n' >"$BT_MANIFEST"
  bt_run
  assert_eq 1 "$bt_rc" 'a manifest with an absolute path fails'
  assert_contains 'bad include path' "$bt_err" 'stderr explains the absolute path refusal'

  cp "$UG_REPO_ROOT/host/backup-paths" "$BT_MANIFEST"
  mkdir -p "$UG_TMPDIR/outside/config"
  ln -s "$UG_TMPDIR/outside" "$BT_HOME/.gemini"
  bt_run
  assert_eq 1 "$bt_rc" 'a symlink in a backup include path fails'
  assert_contains 'refused symlink' "$bt_err" 'stderr explains the symlink refusal'
}

t_3_7() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put .pi/agent/settings.json
  bt_put .pi/agent/models.json
  bt_put .pi/agent/sessions/s1.jsonl
  bt_put .pi/agent/install/releases/1.7.0/bin.js
  bt_put .pi/agent/npm/cache/pkg.tgz
  bt_put .pi/agent/tmp/extensions/tmp.js
  bt_put .pi/agent/bin/pi
  bt_put scratch/notes.txt
  /usr/bin/sqlite3 "$BT_HOME/.pi/agent/custom.db" 'pragma journal_mode=wal;' 'create table t(v text);' "insert into t values('pi-row');" >/dev/null ||
    fail 'cannot create pi sqlite fixture'
  bt_put .pi/agent/custom.db-journal
  bt_run
  assert_eq 0 "$bt_rc" "the run with .pi/agent succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/config.yml ./.pi/agent/ ./.pi/agent/custom.db ./.pi/agent/models.json ./.pi/agent/sessions/ ./.pi/agent/sessions/s1.jsonl ./.pi/agent/settings.json ./scratch/ ./scratch/notes.txt' \
    "$(bt_members)" 'the archive includes .pi/agent and its sqlite db without install, npm, tmp and bin'
}

t_3_8() {
  bt_home
  bt_put .omp/agent/config.yml
  printf 'include ../outside\n' >"$BT_MANIFEST"
  bt_run
  assert_eq 1 "$bt_rc" 'a manifest with .. fails'
  assert_contains 'bad include path' "$bt_err" 'stderr explains the bad include path'

  printf 'include /etc/passwd\n' >"$BT_MANIFEST"
  bt_run
  assert_eq 1 "$bt_rc" 'a manifest with an absolute path fails'
  assert_contains 'bad include path' "$bt_err" 'stderr explains the absolute path refusal'

  cp "$UG_REPO_ROOT/host/backup-paths" "$BT_MANIFEST"
  mkdir -p "$UG_TMPDIR/outside/agent"
  ln -s "$UG_TMPDIR/outside" "$BT_HOME/.pi"
  bt_run
  assert_eq 1 "$bt_rc" 'a symlink in a backup include path fails'
  assert_contains 'refused symlink' "$bt_err" 'stderr explains the symlink refusal'
}

t_3_9() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put personal-agent/personal-finance/books/main.beancount
  bt_put personal-agent/personal-finance/raw/2026/receipt.jpg
  bt_put personal-agent/personal-finance/.git/HEAD
  bt_put personal-agent/personal-finance/.git/objects/pack/pack-1.pack
  bt_put personal-agent/personal-finance/.venv/bin/python
  bt_put personal-agent/personal-finance/.venv/lib/site.py
  bt_put personal-agent/personal-finance/reports/balance.html
  bt_run
  assert_eq 0 "$bt_rc" "the run with personal-finance succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/config.yml ./personal-agent/ ./personal-agent/personal-finance/ ./personal-agent/personal-finance/.git/ ./personal-agent/personal-finance/.git/HEAD ./personal-agent/personal-finance/.git/objects/ ./personal-agent/personal-finance/.git/objects/pack/ ./personal-agent/personal-finance/.git/objects/pack/pack-1.pack ./personal-agent/personal-finance/books/ ./personal-agent/personal-finance/books/main.beancount ./personal-agent/personal-finance/raw/ ./personal-agent/personal-finance/raw/2026/ ./personal-agent/personal-finance/raw/2026/receipt.jpg ./scratch/' \
    "$(bt_members)" 'the archive includes personal-finance with its .git and without .venv and reports'
}

t_3_10() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put .omp/agent/terminal-sessions/ttys000/screen
  bt_put .omp/agent/predict/ngram/ngram.snapshot
  /usr/bin/sqlite3 "$BT_HOME/.omp/stats.db" 'create table t(v text);' "insert into t values('stats');" >/dev/null ||
    fail 'cannot create the stale stats fixture'
  bt_put .pi/agent/settings.json
  bt_put .pi/agent/auth.json
  bt_put .pi/agent/antigravity-accounts.json
  bt_put .pi/agent/models-store.json
  bt_put .claude.json
  bt_put .claude/settings.json
  bt_put .claude/projects/p/transcript.jsonl
  bt_put .claude/plugins/installed_plugins.json
  bt_put .claude/.credentials.json
  bt_put .claude/cache/blob
  bt_put .claude/downloads/blob
  bt_put .claude/statsig/event
  bt_put .claude/shell-snapshots/snapshot
  bt_put .claude/sessions/1.json
  bt_put .claude/session-env/env
  bt_put .claude/backups/.claude.json.backup.1
  bt_put .claude/plugins/cache/plugin/index.js
  bt_put .claude/plugins/plugin-directory-cache-v2.json
  bt_put .config/opencode/opencode.jsonc
  bt_put .config/opencode/cli.json
  bt_put .config/opencode/service.json
  bt_put .local/state/opencode/prompt-history.jsonl
  bt_put .local/state/opencode/prompt-media/pasted-image.png
  bt_put .local/share/opencode/tool-output/tool_1
  bt_put .local/share/opencode/log/app.log
  bt_put agent-memory/MEMORY.md
  bt_put scratch/notes.txt
  bt_live_db "$BT_HOME/.local/share/opencode/opencode.db"
  bt_run
  bt_release_db
  assert_eq 0 "$bt_rc" "the run with opencode and claude data succeeds: $bt_err"
  assert_eq './.claude.json ./.claude/ ./.claude/plugins/ ./.claude/plugins/installed_plugins.json ./.claude/projects/ ./.claude/projects/p/ ./.claude/projects/p/transcript.jsonl ./.claude/settings.json ./.local/share/opencode/opencode.db ./.local/share/opencode/tool-output/ ./.local/share/opencode/tool-output/tool_1 ./.local/state/opencode/prompt-history.jsonl ./.local/state/opencode/prompt-media/ ./.local/state/opencode/prompt-media/pasted-image.png ./.omp/agent/ ./.omp/agent/config.yml ./.pi/agent/ ./.pi/agent/settings.json ./agent-memory/ ./agent-memory/MEMORY.md ./scratch/ ./scratch/notes.txt' \
    "$(bt_members)" 'the archive holds the opencode db, its tool output, prompt history and prompt media with live rows, agent-memory, .claude.json and claude transcripts, without token files, caches, runtime dirs, opencode config, opencode logs and the stale stats db'
  mkdir "$UG_TMPDIR/x"
  /usr/bin/tar -xf "$UG_TMPDIR/out.tar" -C "$UG_TMPDIR/x" || fail 'the archive does not extract'
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/.local/share/opencode/opencode.db" 'select v from t order by v;' | paste -sd ' ' -)" 'the archived opencode db has the row that was only in the -wal'
  assert_eq ok "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/.local/share/opencode/opencode.db" 'pragma integrity_check;')" 'the archived opencode db passes integrity_check'
}

t_3_11() {
  bt_home
  bt_put .omp/agent/config.yml
  printf 'SQLite format 3 notes, not a database\n' >"$BT_HOME/scratch/state.db"
  bt_live_db "$BT_HOME/.omp/agent/live.db"
  bt_run
  bt_release_db
  assert_eq 0 "$bt_rc" "the run with a .db file that only starts like SQLite succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/config.yml ./.omp/agent/live.db ./scratch/ ./scratch/state.db' "$(bt_members)" 'the archive holds the live database copy and the non-SQLite .db as itself'
  mkdir "$UG_TMPDIR/x"
  /usr/bin/tar -xf "$UG_TMPDIR/out.tar" -C "$UG_TMPDIR/x" || fail 'the archive does not extract'
  assert_eq 'SQLite format 3 notes, not a database' "$(cat "$UG_TMPDIR/x/scratch/state.db")" 'the archived non-SQLite .db keeps its plain content'
  assert_eq ok "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/.omp/agent/live.db" 'pragma integrity_check;')" 'the archived live database still passes integrity_check'
}

t_3_12() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put scratch/locked.db
  chmod 000 "$BT_HOME/scratch/locked.db"
  bt_run
  assert_eq 1 "$bt_rc" 'a .db file whose header cannot be read fails the run'
  assert_contains 'agent-home-tar: cannot read the SQLite header of scratch/locked.db' "$bt_err" 'stderr names the unreadable database'
  chmod 644 "$BT_HOME/scratch/locked.db"
  bt_run
  assert_eq 0 "$bt_rc" "the same home with the file readable succeeds: $bt_err"
}

t_3_13() {
  bt_home
  bt_put .omp/agent/config.yml
  bt_put .hermes/config.yaml
  bt_put .hermes/SOUL.md
  bt_put .hermes/memories/MEMORY.md
  bt_put .hermes/skills/x/SKILL.md
  bt_put .hermes/cron/job.json
  bt_put .hermes/scripts/run.py
  bt_put .hermes/sessions/s.json
  bt_put .hermes/sessions/s2.jsonl
  bt_put .hermes/sessions/sessions.json
  bt_put .hermes/sessions/saved/hermes_conversation_1.json
  bt_put .hermes/sessions/request_dump_s.json
  bt_put .hermes/sessions/session_s.json
  bt_put .hermes/cron/output/job/run.md
  bt_put .hermes/.env
  bt_put .hermes/.op.env
  bt_put .hermes/auth.json
  bt_put .hermes/vault/v
  bt_put .hermes/mcp-tokens/t
  bt_put .hermes/pairing/p
  bt_put .hermes/platforms/p
  bt_put .hermes/browser-profile/b
  bt_put .hermes/webapp/w
  bt_put .hermes/proxy_token
  bt_put .hermes/bws_cache.json
  bt_put .hermes/bws_cache.enc.json
  bt_put .hermes/op_cache.json
  bt_put .hermes/photon-sidecar.json
  bt_put .hermes/skills/.hub/lock.json
  bt_put .hermes/cache/blob
  bt_put .hermes/logs/app.log
  bt_put .hermes/backups/b
  bt_put .hermes/state-snapshots/s
  bt_put .hermes/checkpoints/c
  bt_put .hermes/profiles/p/config.yaml
  bt_live_db "$BT_HOME/.hermes/state.db"
  bt_run
  bt_release_db
  assert_eq 0 "$bt_rc" "the run with hermes data succeeds: $bt_err"
  local members
  members=$(bt_members)
  local p
  for p in .hermes/SOUL.md .hermes/memories/MEMORY.md .hermes/skills/x/SKILL.md .hermes/cron/job.json .hermes/scripts/run.py .hermes/sessions/s.json .hermes/sessions/s2.jsonl .hermes/sessions/sessions.json .hermes/sessions/saved/hermes_conversation_1.json .hermes/state.db; do
    assert_contains "./$p" "$members" "the archive includes $p"
  done
  for p in .hermes/config.yaml .hermes/.env .hermes/.op.env .hermes/auth.json .hermes/vault .hermes/mcp-tokens .hermes/pairing .hermes/platforms .hermes/browser-profile .hermes/webapp .hermes/proxy_token .hermes/bws_cache.json .hermes/bws_cache.enc.json .hermes/op_cache.json .hermes/photon-sidecar.json .hermes/skills/.hub .hermes/cache .hermes/logs .hermes/backups .hermes/state-snapshots .hermes/checkpoints .hermes/profiles .hermes/sessions/request_dump_s.json .hermes/sessions/session_s.json .hermes/cron/output; do
    [[ $members != *"$p"* ]] || fail "the archive must not include $p: $members"
  done
  [[ $members != *state.db-wal* && $members != *state.db-shm* ]] || fail "the archive holds hermes live -wal or -shm: $members"
  mkdir "$UG_TMPDIR/x"
  /usr/bin/tar -xf "$UG_TMPDIR/out.tar" -C "$UG_TMPDIR/x" || fail 'the archive does not extract'
  assert_eq 'newest old' "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/.hermes/state.db" 'select v from t order by v;' | paste -sd ' ' -)" \
    'the archived hermes db has the row that was only in the -wal'
  assert_eq ok "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/.hermes/state.db" 'pragma integrity_check;')" \
    'the archived hermes database passes integrity_check'
}
