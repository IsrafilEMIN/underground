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
  mkdir -p "$UG_TMPDIR/outside"
  ln -s "$UG_TMPDIR/outside" "$BT_HOME/agent-memory"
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
  bt_put agent-memory/MEMORY.md
  bt_put scratch/notes.txt
  bt_run
  assert_eq 0 "$bt_rc" "the run with agent memory succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/config.yml ./agent-memory/ ./agent-memory/MEMORY.md ./scratch/ ./scratch/notes.txt' \
    "$(bt_members)" 'the archive includes memory without terminal sessions, predictions or the stale stats db'
}

t_3_13() {
  local db=.omp/agent/automations/state.sqlite3
  bt_home
  bt_live_db "$BT_HOME/$db"
  [[ -e $BT_HOME/$db-wal ]] || fail 'the fixture has no open write-ahead log'
  bt_run
  bt_release_db
  assert_eq 0 "$bt_rc" "the run during automation writes succeeds: $bt_err"
  assert_eq './.omp/agent/ ./.omp/agent/automations/ ./.omp/agent/automations/state.sqlite3 ./scratch/' "$(bt_members)" 'the archive holds one clean copy and no half of the live database'
  mkdir "$UG_TMPDIR/x"
  /usr/bin/tar -xf "$UG_TMPDIR/out.tar" -C "$UG_TMPDIR/x" || fail 'the archive does not extract'
  assert_eq ok "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/$db" 'pragma integrity_check;')" 'the restored automation database is sound'
  assert_eq 'old newest' "$(/usr/bin/sqlite3 "$UG_TMPDIR/x/$db" 'select v from t;' | paste -sd ' ' -)" 'the restored database holds the newest write'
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
