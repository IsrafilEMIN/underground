# shellcheck shell=bash

fx_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=ug-test -c user.email=ug-test@example.invalid "$@"
}

fx_commit() {
  fx_git -C "$UG_TMPDIR/seed" commit -q --allow-empty -m "$1" || fail "cannot commit $1 in the seed"
  fx_git -C "$UG_TMPDIR/seed" push -q origin main || fail "cannot push $1 to the origin"
  fx_git -C "$UG_TMPDIR/seed" rev-parse HEAD
}

fetch_fixture() {
  ug_mktemp_dir
  # git reports the physical cwd, and agent-start compares it with $HOME/work.
  UG_TMPDIR=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the temp dir'
  fx_repo=acme/widget
  fx_home=$UG_TMPDIR/home
  fx_root=$UG_TMPDIR/root
  fx_origin=$UG_TMPDIR/gh/$fx_repo.git
  fx_clone=$fx_home/work/$fx_repo
  mkdir -p "$fx_home/work/acme" "$fx_root/code/bin" "$fx_root/status" "$UG_TMPDIR/gh/acme" || fail 'cannot make the fixture dirs'
  date +%s >"$fx_root/status/backup-last"
  : >"$fx_root/code/ug-notices.ts"
  : >"$fx_root/code/automation-extension.ts"
  mkdir -p "$fx_root/code/guard" || fail 'cannot make the guard tree'
  : >"$fx_root/code/guard/omp-guard.mjs"
  printf '#!/bin/bash\npwd -P >%q\nprintf %%s "${UG_NOTICES-}" >%q\n' "$UG_TMPDIR/omp.cwd" "$UG_TMPDIR/notices" >"$fx_root/code/omp-stub"
  chmod +x "$fx_root/code/omp-stub"
  ln -s "$fx_root/code/omp-stub" "$fx_root/code/bin/omp"
  printf '#!/bin/bash\n[[ ! -f %q ]] || cat %q\n' "$UG_TMPDIR/open-prs" "$UG_TMPDIR/open-prs" >"$fx_root/code/bin/gh"
  chmod +x "$fx_root/code/bin/gh"
  render "$UG_REPO_ROOT/host/agent/agent-start" "$UG_TMPDIR/agent-start" \
    AGENT_HOME="$fx_home" ROOT="$fx_root" OWNER_DATA=.local/share/underground
  ug_shared_programs "$fx_root/code/bin"
  render "$UG_REPO_ROOT/host/agent/agent-env" "$fx_root/code/agent-env" \
    AGENT_HOME="$fx_home" ROOT="$fx_root"
  fx_git init -q --bare -b main "$fx_origin" || fail 'cannot make the bare origin'
  fx_git init -q -b main "$UG_TMPDIR/seed" || fail 'cannot make the seed repo'
  fx_git -C "$UG_TMPDIR/seed" remote add origin "$fx_origin"
  fx_old=$(fx_commit first)
  fx_git clone -q "$fx_origin" "$fx_clone" || fail 'cannot clone the origin'
  # The clone names its GitHub origin, and git fetches it from the bare repo.
  fx_git -C "$fx_clone" remote set-url origin "https://github.com/$fx_repo.git" || fail 'cannot set the GitHub origin'
  fx_git -C "$fx_clone" config "url.$UG_TMPDIR/gh/.insteadOf" https://github.com/ || fail 'cannot map GitHub to the bare repo'
  fx_git -C "$fx_clone" checkout -q --detach "$fx_old" || fail 'cannot detach the clone'
  fx_new=$(fx_commit second)
}

fx_head() {
  fx_git -C "$fx_clone" rev-parse HEAD
}

fx_status() {
  local line=
  [[ -f $fx_clone/.git/ug-fetch.status ]] && read -r line <"$fx_clone/.git/ug-fetch.status"
  printf '%s\n' "$line"
}

fx_age() {
  touch -t 202001010000 "$@" || fail "cannot age $*"
}

fx_worktree() {
  local name=$1 start=$2
  fx_git -C "$fx_clone" worktree add -q -b "$name" "$UG_TMPDIR/$name" "$start" || fail "cannot add the worktree $name"
}

fx_age_worktree() {
  local name=$1 gitdir=$fx_clone/.git/worktrees/$1
  fx_age "$gitdir/HEAD" "$gitdir/index" "$gitdir/logs/HEAD" "$fx_clone/.git/logs/refs/heads/$name"
}

fx_has_ref() {
  fx_git --git-dir="$1" show-ref --verify --quiet "$2"
}

fx_unique_commit() {
  local name=$1 parent=${2:-HEAD} blob tree
  blob=$(printf '%s\n' "$name" | fx_git -C "$UG_TMPDIR/seed" hash-object -w --stdin) || fail "cannot store the blob $name"
  tree=$(printf '100644 blob %s\t%s\n' "$blob" "$name" | fx_git -C "$UG_TMPDIR/seed" mktree) || fail "cannot make the tree $name"
  fx_git -C "$UG_TMPDIR/seed" commit-tree -p "$parent" -m "$name" "$tree" || fail "cannot make the side commit $name"
}

fx_run_start() {
  (cd "${1:-$fx_clone}" && /bin/bash "$UG_TMPDIR/agent-start") >"$UG_TMPDIR/start.out" 2>&1 ||
    fail "agent-start exited non-zero: $(cat "$UG_TMPDIR/start.out")"
}

# Start agent-start in the folder $1 (default: the main checkout) and wait for its background sync.
fx_start() {
  local before= line pid i
  [[ -f $fx_clone/.git/ug-fetch.pid ]] && read -r before <"$fx_clone/.git/ug-fetch.pid"
  fx_run_start "$@"
  for ((i = 0; i < 300; i++)); do
    line=
    [[ -f $fx_clone/.git/ug-fetch.pid ]] && read -r line <"$fx_clone/.git/ug-fetch.pid"
    [[ $line =~ ^[0-9]+\ [0-9]+$ && $line != "$before" ]] && break
    sleep 0.1
  done
  [[ $line =~ ^[0-9]+\ [0-9]+$ && $line != "$before" ]] || fail 'the background fetch did not start within 30s'
  pid=${line%% *}
  for ((i = 0; i < 300; i++)); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  fail 'the background fetch did not finish within 30s'
}

fx_shorten_timeout() {
  ug_sed 's/^    limit = 600$/    limit = 1/' "$UG_TMPDIR/agent-start" ||
    fail 'cannot shorten the fetch timeout'
  grep -q '^    limit = 1$' "$UG_TMPDIR/agent-start" || fail 'cannot shorten the fetch timeout'
}

t_7_1() {
  fetch_fixture
  assert_eq "$fx_old" "$(fx_head)" 'the clone starts at the first commit'
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'HEAD moves to the commit pushed to origin'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  [[ ! -e $fx_clone/.git/index.lock ]] || fail 'the advance left the checkout locked'
  fx_start
  [[ ! -e $fx_clone/.git/index.lock ]] || fail 'the up-to-date check left the checkout locked'
  fx_new=$(fx_commit 'another advance')
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'a later start can still advance the checkout'
}

t_7_2() {
  fetch_fixture
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot prefetch the second commit'
  mv "$fx_origin" "$fx_origin.away" || fail 'cannot hide the origin'
  fx_start
  assert_eq failed "$(fx_status | cut -d' ' -f1)" 'a fetch from a missing origin has status failed'
  assert_eq "$fx_old" "$(fx_head)" 'HEAD stays put after a failed fetch'
  assert_eq '' "$(cat "$UG_TMPDIR/notices")" 'the start that ran the failing fetch shows no warning'
  fx_start
  local notices
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq 1 "$(printf '%s\n' "$notices" | wc -l | tr -d ' ')" 'the next start shows exactly one warning'
  assert_contains "the last background fetch of $fx_repo failed: " "$notices" 'the warning names the failed fetch'
  assert_eq "$fx_old" "$(fx_head)" 'HEAD stays put after the second failed fetch'
  mv "$fx_origin.away" "$fx_origin" || fail 'cannot restore the origin'
  fx_start
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the same clone with its real origin fetches ok'
  assert_eq "$fx_new" "$(fx_head)" 'the same clone with its real origin moves HEAD'
}

t_7_3() {
  local holder i
  fetch_fixture
  printf 'ok 1000\n' >"$fx_clone/.git/ug-fetch.status"
  "$UG_REPO_ROOT/host/agent/ug-lock" 0 "$fx_clone/.git/ug-sync.lock" /bin/bash -c \
    ': >"$1"; for ((i = 0; i < 600; i++)); do [[ -e $2 ]] && exit 0; sleep 0.1; done' _ "$UG_TMPDIR/held" "$UG_TMPDIR/release" >/dev/null 2>&1 &
  holder=$!
  for ((i = 0; i < 100; i++)); do
    [[ -e $UG_TMPDIR/held ]] && break
    sleep 0.1
  done
  [[ -e $UG_TMPDIR/held ]] || fail 'the lock holder did not take the lock'
  fx_start
  : >"$UG_TMPDIR/release"
  wait "$holder"
  assert_eq "$fx_old" "$(fx_head)" 'HEAD stays put while another fetch holds the lock'
  assert_eq 'ok 1000' "$(fx_status)" 'the status is left as it was'
  assert_contains 'skipped: another fetch holds the lock' "$(cat "$fx_clone/.git/ug-fetch.log")" 'the log says the fetch was skipped'
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'the same clone without the lock held moves HEAD'
}

t_7_31() {
  local real_git group i
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  fx_shorten_timeout
  printf '#!/bin/bash\nif [[ " $* " == *" fetch "* && -e %q ]]; then\n  printf "%%s\\n" "$$" >%q\n  trap "" TERM\n  sleep 10\n  exit 1\nfi\nexec %q "$@"\n' \
    "$UG_TMPDIR/hang" "$UG_TMPDIR/fetch.pid" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  : >"$UG_TMPDIR/hang"
  fx_start
  group=$(cat "$UG_TMPDIR/fetch.pid") || fail 'the fake fetch did not record its process group'
  [[ $group =~ ^[0-9]+$ ]] || fail 'the fake fetch recorded no process group'
  assert_eq failed "$(fx_status | cut -d' ' -f1)" 'a hung fetch marks the sync failed'
  assert_contains 'did not finish within 1 seconds' "$(cat "$fx_clone/.git/ug-fetch.log")" 'the log says the fetch timed out'
  for ((i = 0; i < 50; i++)); do
    kill -0 -- "-$group" 2>/dev/null || break
    sleep 0.05
  done
  if kill -0 -- "-$group" 2>/dev/null; then
    kill -KILL -- "-$group" 2>/dev/null || true
    fail 'the timeout left the fetch helper running'
  fi
  rm -f "$UG_TMPDIR/hang"
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'a fetch after a timed-out fetch moves HEAD'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'a fetch after a timed-out fetch is ok'
}

t_7_32() {
  local pid old_at i
  fetch_fixture
  old_at=$(($(date +%s) - 1000))
  printf '#!/bin/bash\ntrap %q TERM\n: >"$0.ready"\nfor ((i = 0; i < 100; i++)); do sleep 0.1; done\n' 'touch "$0.killed"; exit' >"$UG_TMPDIR/sleeper"
  chmod +x "$UG_TMPDIR/sleeper"
  printf 'failed %s\n' "$old_at" >"$fx_clone/.git/ug-fetch.status"
  "$UG_TMPDIR/sleeper" >/dev/null 2>&1 &
  pid=$!
  for ((i = 0; i < 100; i++)); do
    [[ -e $UG_TMPDIR/sleeper.ready ]] && break
    sleep 0.01
  done
  if [[ ! -e $UG_TMPDIR/sleeper.ready ]]; then
    kill -KILL "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    fail 'the sleeper did not start'
  fi
  printf '%s %s\n' "$pid" "$old_at" >"$fx_clone/.git/ug-fetch.pid"
  fx_start
  for ((i = 0; i < 10; i++)); do
    [[ ! -e $UG_TMPDIR/sleeper.killed ]] || break
    sleep 0.1
  done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  [[ ! -e $UG_TMPDIR/sleeper.killed ]] || fail 'a stale pid file signaled an unrelated process'
  assert_eq "$fx_new" "$(fx_head)" 'the fetch with a stale pid file moves HEAD'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch with a stale pid file is ok'
}

t_7_33() {
  local notices real_git tree tip
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  printf 'shared\n' >"$UG_TMPDIR/seed/shared" || fail 'cannot write the shared file'
  fx_git -C "$UG_TMPDIR/seed" add shared || fail 'cannot stage the shared file'
  fx_new=$(fx_commit 'add the shared file')
  tree=$(fx_git -C "$UG_TMPDIR/seed" rev-parse "$fx_new^{tree}") || fail 'cannot read the shared tree'
  tip=$(fx_git -C "$UG_TMPDIR/seed" commit-tree -p "$fx_old" -m done "$tree") || fail 'cannot make the done commit'
  fx_git -C "$UG_TMPDIR/seed" push -q origin "$tip:refs/heads/done" "$tip:refs/pull/9/head" ||
    fail 'cannot push the done branch'
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the done branch'
  fx_age "$fx_clone/.git/logs/refs/remotes/origin/done"
  printf '#!/bin/bash\nif [[ " $* " == *"refs/pull/"* ]]; then\n  printf "pulls refused\\n" >&2\n  exit 1\nfi\nexec %q "$@"\n' "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq yes "$(fx_has_ref "$fx_origin" refs/heads/done && echo yes || echo no)" 'a failed pull fetch leaves the idle branch on origin'
  assert_eq failed "$(fx_status | cut -d' ' -f1)" 'a failed pull fetch marks the sync failed'
  assert_contains 'pulls refused' "$(cat "$fx_clone/.git/ug-fetch.log")" 'the log shows the failed pull fetch'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "cleanup of $fx_repo skipped: cannot fetch its pull requests" "$notices" 'the next start says the pull fetch stopped the cleanup'
  assert_contains "the last background fetch of $fx_repo failed: pulls refused" "$notices" 'the next start names the pull fetch error, not later cleanup output'
  [[ $notices != *push* ]] || fail 'the next start tells the owner to push or delete while the pull fetch failed'
}

t_7_4() {
  local mid
  fetch_fixture
  printf 'one\n' >"$UG_TMPDIR/seed/file"
  fx_git -C "$UG_TMPDIR/seed" add file || fail 'cannot stage the file in the seed'
  mid=$(fx_commit 'add file')
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the file commit'
  fx_git -C "$fx_clone" checkout -q --detach "$mid" || fail 'cannot detach the clone at the file commit'
  printf 'two\n' >"$UG_TMPDIR/seed/file"
  fx_git -C "$UG_TMPDIR/seed" add file || fail 'cannot stage the new file in the seed'
  fx_new=$(fx_commit 'change file')
  fx_age "$fx_clone/file"
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'HEAD moves to the commit pushed to origin'
  assert_eq two "$(cat "$fx_clone/file")" 'the file holds its content at the new HEAD'
  assert_eq '' "$(fx_git -C "$fx_clone" status --porcelain)" 'the index and files match the new HEAD'
}

t_7_5() {
  fetch_fixture
  fx_worktree old "$fx_old"
  fx_worktree fresh "$fx_old"
  fx_git -C "$fx_clone" branch stale "$fx_old" || fail 'cannot make the stale branch'
  fx_age_worktree old
  fx_age "$fx_clone/.git/logs/refs/heads/stale" "$fx_clone/.git/logs/refs/heads/main"
  fx_start
  assert_eq no "$([[ -e $UG_TMPDIR/old ]] && echo yes || echo no)" 'an idle worktree at a commit in origin/main is removed'
  assert_eq no "$(fx_has_ref "$fx_clone/.git" refs/heads/old && echo yes || echo no)" 'the branch of the removed worktree is deleted'
  assert_eq no "$(fx_has_ref "$fx_clone/.git" refs/heads/stale && echo yes || echo no)" 'an idle branch in origin/main is deleted'
  assert_eq yes "$([[ -d $UG_TMPDIR/fresh ]] && echo yes || echo no)" 'a worktree used in the last 3 days stays'
  assert_eq yes "$(fx_has_ref "$fx_clone/.git" refs/heads/main && echo yes || echo no)" 'the default branch stays'
  assert_eq "$fx_new" "$(fx_head)" 'the main checkout stays at origin/main'
}

t_7_6() {
  fetch_fixture
  fx_worktree uniq "$fx_old"
  printf 'only here\n' >"$UG_TMPDIR/uniq/u"
  fx_git -C "$UG_TMPDIR/uniq" add u || fail 'cannot stage the unique file'
  fx_git -C "$UG_TMPDIR/uniq" commit -q -m unique || fail 'cannot commit the unique file'
  fx_git -C "$fx_clone" branch lone uniq || fail 'cannot make the lone branch'
  fx_age_worktree uniq
  fx_age "$fx_clone/.git/logs/refs/heads/lone"
  fx_start
  assert_eq yes "$([[ -f $UG_TMPDIR/uniq/u ]] && echo yes || echo no)" 'a worktree with a commit that GitHub does not hold stays'
  assert_eq yes "$(fx_has_ref "$fx_clone/.git" refs/heads/lone && echo yes || echo no)" 'a branch with a commit that GitHub does not hold stays'
  fx_start
  local notices
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "cleanup of $fx_repo kept 2 items" "$notices" 'the next start names the kept items'
  assert_contains "$UG_TMPDIR/uniq" "$notices" 'the notice names the kept worktree'
  assert_contains ' lone' "$notices" 'the notice names the kept branch'
}

t_7_7() {
  fetch_fixture
  printf 'same\n' >"$UG_TMPDIR/seed/f"
  printf 'also\n' >"$UG_TMPDIR/seed/g"
  fx_git -C "$UG_TMPDIR/seed" add f g || fail 'cannot stage f and g in the seed'
  fx_new=$(fx_commit 'add f and g')
  local name
  for name in twin near; do
    fx_worktree "$name" "$fx_old"
    printf 'same\n' >"$UG_TMPDIR/$name/f"
    fx_git -C "$UG_TMPDIR/$name" add f || fail "cannot stage f in $name"
    fx_git -C "$UG_TMPDIR/$name" commit -q -m "$name adds f" || fail "cannot commit f in $name"
    fx_age_worktree "$name"
  done
  printf 'also\n' >"$UG_TMPDIR/twin/g"
  printf 'other\n' >"$UG_TMPDIR/near/g"
  fx_age "$fx_clone/.git/worktrees/twin/index" "$fx_clone/.git/worktrees/near/index"
  fx_start
  assert_eq no "$([[ -e $UG_TMPDIR/twin ]] && echo yes || echo no)" 'a worktree whose commit and untracked file match origin/main is removed'
  assert_eq yes "$([[ -f $UG_TMPDIR/near/g ]] && echo yes || echo no)" 'a worktree with an untracked file that differs from origin/main stays'
}

t_7_28() {
  local notices real_git base
  fetch_fixture
  printf 'cache/\n' >"$UG_TMPDIR/seed/.gitignore" || fail 'cannot write the ignore file'
  fx_git -C "$UG_TMPDIR/seed" add .gitignore || fail 'cannot stage the ignore file'
  base=$(fx_commit 'add the ignore file')
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the ignore commit'
  fx_worktree ignored "$base"
  mkdir -p "$UG_TMPDIR/ignored/cache" || fail 'cannot make the cache folder in the worktree'
  printf 'secret\n' >"$UG_TMPDIR/ignored/cache/token" || fail 'cannot write the ignored file'
  fx_age_worktree ignored
  fx_start
  assert_eq yes "$([[ -f $UG_TMPDIR/ignored/cache/token ]] && echo yes || echo no)" 'an idle worktree with an ignored file stays'
  assert_eq secret "$(cat "$UG_TMPDIR/ignored/cache/token")" 'the ignored file keeps its content'
  assert_eq yes "$(fx_has_ref "$fx_clone/.git" refs/heads/ignored && echo yes || echo no)" 'the branch of the kept worktree stays'
  fx_start
  assert_eq secret "$(cat "$UG_TMPDIR/ignored/cache/token")" 'the ignored file survives the next start'
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "cleanup of $fx_repo: kept the worktree $UG_TMPDIR/ignored, which holds ignored files" "$notices" 'the next start names the ignored file worktree'
  [[ $notices != *push* ]] || fail 'the notice tells the owner to push ignored files'

  fx_worktree secret "$base"
  mkdir -p "$UG_TMPDIR/secret/cache" || fail 'cannot make the cache folder in the secret worktree'
  printf 'secret\n' >"$UG_TMPDIR/secret/cache/token" || fail 'cannot write the ignored file in the secret worktree'
  printf 'only here\n' >"$UG_TMPDIR/secret/u" || fail 'cannot write the unique file'
  fx_git -C "$UG_TMPDIR/secret" add u || fail 'cannot stage the unique file'
  fx_git -C "$UG_TMPDIR/secret" commit -q -m unique || fail 'cannot commit the unique file'
  fx_age_worktree secret
  fx_start
  assert_eq yes "$([[ -f $UG_TMPDIR/secret/u ]] && echo yes || echo no)" 'a worktree with ignored files and unique work stays'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "cleanup of $fx_repo: kept the worktree $UG_TMPDIR/secret, which holds ignored files and work that GitHub does not hold" "$notices" 'the next start names both reasons'
  [[ $notices != *push* ]] || fail 'the notice tells the owner to push an ignored worktree'

  real_git=$(command -v git) || fail 'cannot find git'
  fx_worktree unreadable "$base"
  fx_age_worktree unreadable
  printf '#!/bin/bash\nif [[ " $* " == *" ls-files "*" -i "* ]]; then\n  exit 1\nfi\nexec %q "$@"\n' "$real_git" >"$fx_root/code/bin/git" || fail 'cannot write the git wrapper'
  chmod +x "$fx_root/code/bin/git" || fail 'cannot make the git wrapper executable'
  fx_start
  assert_eq yes "$([[ -d $UG_TMPDIR/unreadable ]] && echo yes || echo no)" 'a worktree whose ignored file listing fails stays'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "cleanup of $fx_repo: cannot list the ignored files in the worktree $UG_TMPDIR/unreadable" "$notices" 'the next start says the ignored listing failed'
}

t_7_8() {
  local closed early open_head
  fetch_fixture
  closed=$(fx_unique_commit closed)
  early=$(fx_unique_commit early)
  open_head=$(fx_unique_commit open-head "$early")
  fx_git -C "$UG_TMPDIR/seed" push -q origin "$closed:refs/heads/done" "$closed:refs/pull/7/head" "$early:refs/heads/part" "$open_head:refs/heads/live" "$open_head:refs/pull/8/head" ||
    fail 'cannot push the pull request refs'
  printf '8 live\n' >"$UG_TMPDIR/open-prs"
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the pull request branches'
  fx_age "$fx_clone/.git/logs/refs/remotes/origin/done" "$fx_clone/.git/logs/refs/remotes/origin/part"
  fx_start
  assert_eq no "$(fx_has_ref "$fx_origin" refs/heads/done && echo yes || echo no)" 'an idle branch at the head of a closed pull request is deleted on origin'
  assert_eq yes "$(fx_has_ref "$fx_origin" refs/heads/part && echo yes || echo no)" 'a branch held only by an open pull request stays on origin'
}

t_7_9() {
  fetch_fixture
  fx_git -C "$UG_TMPDIR/seed" push -q origin "$fx_old:refs/heads/opened" || fail 'cannot push the opened branch'
  printf '9 opened\n' >"$UG_TMPDIR/open-prs"
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the opened branch'
  fx_age "$fx_clone/.git/logs/refs/remotes/origin/opened"
  fx_start
  assert_eq yes "$(fx_has_ref "$fx_origin" refs/heads/opened && echo yes || echo no)" 'the head branch of an open pull request stays on origin, even when its tip is in origin/main'
}

# Poll briefly so that a background sync started by mistake is seen.
fx_assert_no_sync() {
  local i
  for ((i = 0; i < 30; i++)); do
    [[ ! -e $fx_clone/.git/ug-fetch.pid ]] || fail "$1"
    sleep 0.1
  done
}

t_7_10() {
  fetch_fixture
  fx_worktree feat "$fx_old"
  mkdir -p "$UG_TMPDIR/feat/sub" || fail 'cannot make a folder in the worktree'
  fx_start "$UG_TMPDIR/feat/sub"
  assert_eq "$fx_new" "$(fx_head)" 'a start in a linked worktree moves the main checkout of its clone'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status of the clone is ok'
  assert_eq "$UG_TMPDIR/feat/sub" "$(cat "$UG_TMPDIR/omp.cwd")" 'omp starts in the folder where agent-start started'
  assert_eq "$fx_old" "$(fx_git -C "$UG_TMPDIR/feat" rev-parse HEAD)" 'the worktree itself does not move'
}

t_7_29() {
  local real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  fx_worktree held "$fx_old"
  fx_worktree gone "$fx_old"
  mkdir -p "$UG_TMPDIR/held/sub" || fail 'cannot make a folder in the invoking worktree'
  fx_age_worktree held
  fx_age_worktree gone
  ln -s "$UG_TMPDIR/held" "$UG_TMPDIR/link" || fail 'cannot link the invoking worktree'
  printf '#!/bin/bash\n[[ " $* " == *" fetch "* ]] && sleep 1\nexec %q "$@"\n' "$real_git" >"$fx_root/code/bin/git" || fail 'cannot write the slow fetch wrapper'
  chmod +x "$fx_root/code/bin/git"
  fx_start "$UG_TMPDIR/link/sub"
  assert_eq yes "$([[ -d $UG_TMPDIR/held/sub ]] && echo yes || echo no)" 'the idle worktree that holds the invoking session stays'
  assert_eq yes "$(fx_has_ref "$fx_clone/.git" refs/heads/held && echo yes || echo no)" 'the branch of the invoking worktree stays'
  assert_eq no "$([[ -e $UG_TMPDIR/gone ]] && echo yes || echo no)" 'an idle worktree with no session is still removed'
  assert_eq "$UG_TMPDIR/held/sub" "$(cat "$UG_TMPDIR/omp.cwd")" 'omp starts in the folder where agent-start started'
}

t_7_30() {
  local i pid= open_pid=
  fetch_fixture
  fx_worktree busy "$fx_old"
  fx_worktree open "$fx_old"
  fx_worktree idle "$fx_old"
  fx_age_worktree busy
  fx_age_worktree open
  fx_age_worktree idle
  (cd "$UG_TMPDIR/busy" && : >"$UG_TMPDIR/busy.ready" && exec /bin/sleep 60) </dev/null >/dev/null 2>&1 &
  pid=$!
  (exec 9<"$UG_TMPDIR/open/.git" && : >"$UG_TMPDIR/open.ready" && exec /bin/sleep 60) </dev/null >/dev/null 2>&1 &
  open_pid=$!
  for ((i = 0; i < 100; i++)); do
    [[ -e $UG_TMPDIR/busy.ready && -e $UG_TMPDIR/open.ready ]] && break
    sleep 0.1
  done
  [[ -e $UG_TMPDIR/busy.ready && -e $UG_TMPDIR/open.ready ]] || fail 'the processes that use the worktrees did not start'
  fx_start
  kill "$pid" "$open_pid" 2>/dev/null || true
  wait "$pid" "$open_pid" 2>/dev/null || true
  assert_eq yes "$([[ -d $UG_TMPDIR/busy ]] && echo yes || echo no)" 'a worktree with a process in it stays'
  assert_eq yes "$([[ -d $UG_TMPDIR/open ]] && echo yes || echo no)" 'a worktree with an open file stays'
  assert_eq no "$([[ -e $UG_TMPDIR/idle ]] && echo yes || echo no)" 'an idle worktree with no process is still removed'
}

t_7_11() {
  fetch_fixture
  fx_git -C "$fx_clone" remote set-url origin "https://gitlab.com/$fx_repo.git" || fail 'cannot set the GitLab origin'
  # git could fetch the GitLab origin, so only the origin check stops the sync.
  fx_git -C "$fx_clone" config --add "url.$UG_TMPDIR/gh/.insteadOf" https://gitlab.com/ || fail 'cannot map GitLab to the bare repo'
  fx_run_start
  fx_assert_no_sync 'a clone with a non-GitHub origin starts a background sync'
  assert_eq "$fx_old" "$(fx_head)" 'a clone with a non-GitHub origin does not move'
  assert_eq "$fx_clone" "$(cat "$UG_TMPDIR/omp.cwd")" 'omp still starts in the clone'
  assert_eq '' "$(cat "$UG_TMPDIR/notices")" 'a clone that does not sync gives no notice'
}

t_7_12() {
  local mid notices
  fetch_fixture
  printf 'one\n' >"$UG_TMPDIR/seed/file"
  fx_git -C "$UG_TMPDIR/seed" add file || fail 'cannot stage the file in the seed'
  mid=$(fx_commit 'add file')
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the file commit'
  fx_git -C "$fx_clone" checkout -q -B main "$mid" || fail 'cannot put main of the clone at the file commit'
  fx_new=$(fx_commit third)
  printf 'mine\n' >"$fx_clone/file"
  fx_start
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  assert_eq "$mid" "$(fx_head)" 'a main checkout with a tracked change does not move'
  assert_eq mine "$(cat "$fx_clone/file")" 'the tracked change stays'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo has uncommitted changes, so it did not move to origin/main" "$notices" \
    'the next start says why the main checkout did not move'
  fx_git -C "$fx_clone" checkout -q -- file || fail 'cannot drop the tracked change'
  printf 'scratch\n' >"$fx_clone/untracked"
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'the same checkout with only an untracked file moves'
  assert_eq scratch "$(cat "$fx_clone/untracked")" 'the untracked file stays'
  assert_eq no "$([[ -e $fx_clone/.git/ug-reset.summary ]] && echo yes || echo no)" 'a checkout that moved leaves no reset notice'
}

t_7_13() {
  local notices
  fetch_fixture
  fx_git -C "$fx_clone" checkout -q -b topic "$fx_old" || fail 'cannot make the topic branch'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a main checkout on another branch does not move'
  assert_eq "$fx_old" "$(fx_git -C "$fx_clone" rev-parse refs/heads/topic)" 'the other branch keeps its commit'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo is on the branch topic, so it did not move to origin/main" "$notices" \
    'the next start says why the main checkout did not move'
  fx_git -C "$fx_clone" checkout -q main || fail 'cannot check out main'
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'the same checkout on the default branch moves'
  assert_eq "$fx_new" "$(fx_git -C "$fx_clone" rev-parse refs/heads/main)" 'the default branch moves with it'
}

t_7_14() {
  local local_head notices
  fetch_fixture
  fx_git -C "$fx_clone" checkout -q -B main "$fx_old" || fail 'cannot put main at the first commit'
  printf 'diverged\n' >"$fx_clone/local" || fail 'cannot write the diverged file'
  fx_git -C "$fx_clone" add local || fail 'cannot stage the diverged commit'
  fx_git -C "$fx_clone" commit -q -m local || fail 'cannot make the diverged commit'
  local_head=$(fx_head)
  fx_start
  assert_eq "$local_head" "$(fx_head)" 'a main checkout with a commit that origin/main does not hold stays'
  assert_eq diverged "$(cat "$fx_clone/local")" 'the file of the local commit stays'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo has commits that origin/main does not hold, so it did not move to origin/main" "$notices" \
    'the next start says the checkout has commits that origin does not hold'

  fx_git -C "$fx_clone" reset -q --hard "$fx_new" || fail 'cannot put main at origin/main'
  printf 'ahead\n' >"$fx_clone/local" || fail 'cannot write the ahead file'
  fx_git -C "$fx_clone" add local || fail 'cannot stage the ahead commit'
  fx_git -C "$fx_clone" commit -q -m ahead || fail 'cannot make the ahead commit'
  local_head=$(fx_head)
  fx_start
  assert_eq "$local_head" "$(fx_head)" 'a main checkout ahead of origin/main stays'
  assert_eq ahead "$(cat "$fx_clone/local")" 'the file of the ahead commit stays'
}

t_7_15() {
  local notices
  fetch_fixture
  mkdir -p "$UG_TMPDIR/seed/cache" || fail 'cannot make the cache dir in the seed'
  printf 'tracked\n' >"$UG_TMPDIR/seed/cache/hit" || fail 'cannot write the tracked cache file'
  fx_git -C "$UG_TMPDIR/seed" add cache/hit || fail 'cannot stage the tracked cache file'
  fx_new=$(fx_commit 'add the tracked cache file')
  printf 'cache/\n' >"$fx_clone/.git/info/exclude" || fail 'cannot ignore the cache dir'
  mkdir -p "$fx_clone/cache" || fail 'cannot make the cache dir'
  printf 'ignored\n' >"$fx_clone/cache/hit" || fail 'cannot write the ignored file'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout with an ignored file that origin/main would overwrite stays'
  assert_eq ignored "$(cat "$fx_clone/cache/hit")" 'the ignored file keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo has an untracked file that origin/main would overwrite, so it did not move to origin/main: cache/hit" "$notices" \
    'the next start says the ignored file is in the way'
}

t_7_16() {
  local notices
  fetch_fixture
  mkdir -p "$UG_TMPDIR/seed/nested" || fail 'cannot make the nested dir in the seed'
  printf 'inside\n' >"$UG_TMPDIR/seed/nested/inner" || fail 'cannot write the nested file'
  printf 'tracked\n' >"$UG_TMPDIR/seed/leaf" || fail 'cannot write the leaf file'
  fx_git -C "$UG_TMPDIR/seed" add nested/inner leaf || fail 'cannot stage the file and folder'
  fx_new=$(fx_commit 'add a folder and a file')
  printf 'mine\n' >"$fx_clone/nested" || fail 'cannot write the untracked file'
  mkdir -p "$fx_clone/leaf" || fail 'cannot make the untracked dir'
  printf 'mine\n' >"$fx_clone/leaf/inner" || fail 'cannot write the untracked nested file'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout with a file and folder collision stays'
  [[ -f $fx_clone/nested ]] || fail 'the untracked file was replaced'
  assert_eq mine "$(cat "$fx_clone/nested")" 'the untracked file keeps its content'
  assert_eq mine "$(cat "$fx_clone/leaf/inner")" 'the untracked file in the folder keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains 'has an untracked file that origin/main would overwrite, so it did not move to origin/main: ' "$notices" \
    'the next start says an untracked file is in the way'
}

t_7_17() {
  local notices
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/README.MD" || fail 'cannot write the uppercase file'
  printf 'tracked\n' >"$UG_TMPDIR/seed/nested" || fail 'cannot write the lowercase file'
  fx_git -C "$UG_TMPDIR/seed" add README.MD nested || fail 'cannot stage the case aliases'
  fx_new=$(fx_commit 'add case aliases')
  printf 'mine\n' >"$fx_clone/Readme.md" || fail 'cannot write the case alias'
  mkdir -p "$fx_clone/Nested" || fail 'cannot make the case-aliased folder'
  printf 'mine\n' >"$fx_clone/Nested/inner" || fail 'cannot write inside the case-aliased folder'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout with case-alias collisions stays'
  assert_eq mine "$(cat "$fx_clone/Readme.md")" 'the case alias keeps its content'
  assert_eq mine "$(cat "$fx_clone/Nested/inner")" 'the case-aliased folder keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains 'has an untracked file that origin/main would overwrite, so it did not move to origin/main: ' "$notices" \
    'the next start says a case alias is in the way'
}

t_7_18() {
  local nfc nfd notices
  nfc=$(printf 'caf\303\251.txt')
  nfd=$(printf 'cafe\314\201.txt')
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/$nfc" || fail 'cannot write the precomposed name'
  fx_git -C "$UG_TMPDIR/seed" add "$nfc" || fail 'cannot stage the precomposed name'
  fx_new=$(fx_commit 'add the precomposed name')
  printf 'mine\n' >"$fx_clone/$nfd" || fail 'cannot write the decomposed name'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout with a Unicode-equivalent collision stays'
  assert_eq mine "$(cat "$fx_clone/$nfd")" 'the decomposed name keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains 'has an untracked file that origin/main would overwrite, so it did not move to origin/main: ' "$notices" \
    'the next start says a Unicode-equivalent file is in the way'
}

t_7_19() {
  local notices
  fetch_fixture
  printf 'upstream\n' >"$UG_TMPDIR/seed/up" || fail 'cannot write the upstream file'
  fx_git -C "$UG_TMPDIR/seed" add up || fail 'cannot stage the upstream file'
  fx_new=$(fx_commit 'add the upstream file')
  fx_git -C "$fx_clone" symbolic-ref HEAD refs/heads/main || fail 'cannot point HEAD at main'
  fx_git -C "$fx_clone" update-ref -d refs/heads/main || fail 'cannot make main unborn'
  fx_git -C "$fx_clone" read-tree --empty || fail 'cannot clear the index'
  printf 'mine\n' >"$fx_clone/up" || fail 'cannot write the untracked file'
  fx_start
  assert_eq '' "$(fx_git -C "$fx_clone" rev-parse --verify --quiet HEAD)" 'an unborn checkout stays unborn'
  assert_eq mine "$(cat "$fx_clone/up")" 'the untracked file stays'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo has an untracked file that origin/main would overwrite, so it did not move to origin/main: up" "$notices" \
    'the next start says the untracked file blocks the unborn checkout'
}

t_7_20() {
  local notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  printf '#!/bin/bash\nfor arg in "$@"; do\n  [[ $arg == diff ]] && exit 1\ndone\nexec %q "$@"\n' "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout whose changed paths cannot be read stays'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo could not check its untracked files, so it did not move to origin/main" "$notices" \
    'the next start says the untracked check failed'
}

t_7_21() {
  local notices
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/build" || fail 'cannot write the build file'
  fx_git -C "$UG_TMPDIR/seed" add build || fail 'cannot stage the build file'
  fx_new=$(fx_commit 'add the build file')
  printf 'log\n' >"$fx_clone/build.log" || fail 'cannot write the log file'
  printf 'build/\n' >"$fx_clone/.git/info/exclude" || fail 'cannot ignore the build folder'
  mkdir -p "$fx_clone/build" || fail 'cannot make the build folder'
  printf 'artifact\n' >"$fx_clone/build/artifact" || fail 'cannot write the ignored artifact'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a sorted neighbor does not hide a folder collision'
  assert_eq log "$(cat "$fx_clone/build.log")" 'the log file keeps its content'
  assert_eq artifact "$(cat "$fx_clone/build/artifact")" 'the ignored artifact keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains 'has an untracked file that origin/main would overwrite, so it did not move to origin/main: build/artifact' "$notices" \
    'the next start names the ignored artifact in the way'
}

t_7_22() {
  local name notices
  name=$(printf 'bad\nname')
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/$name" || fail 'cannot write the newline name'
  fx_git -C "$UG_TMPDIR/seed" add "$name" || fail 'cannot stage the newline name'
  fx_new=$(fx_commit 'add the newline name')
  printf 'mine\n' >"$fx_clone/$name" || fail 'cannot write the colliding newline name'
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout with a newline-name collision stays'
  assert_eq mine "$(cat "$fx_clone/$name")" 'the newline name keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains ': bad\nname' "$notices" 'the next start escapes the newline in the path'
}

t_7_23() {
  local mid
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/Readme" || fail 'cannot write the old name'
  fx_git -C "$UG_TMPDIR/seed" add Readme || fail 'cannot stage the old name'
  mid=$(fx_commit 'add the old name')
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the old name'
  fx_git -C "$fx_clone" checkout -q --detach "$mid" || fail 'cannot detach at the old name'
  printf 'cache/\n' >"$fx_clone/.git/info/exclude" || fail 'cannot ignore the cache folder'
  mkdir -p "$fx_clone/cache" || fail 'cannot make the cache folder'
  printf 'keep\n' >"$fx_clone/cache/keep" || fail 'cannot write the ignored file'
  printf 'notes\n' >"$fx_clone/notes.log" || fail 'cannot write the untracked file'
  fx_git -C "$UG_TMPDIR/seed" mv Readme README || fail 'cannot rename the tracked file'
  fx_new=$(fx_commit 'rename the tracked file')
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'a tracked rename with unrelated untracked files moves'
  assert_eq tracked "$(cat "$fx_clone/README")" 'the renamed file holds its content'
  assert_eq notes "$(cat "$fx_clone/notes.log")" 'the untracked file keeps its content'
  assert_eq keep "$(cat "$fx_clone/cache/keep")" 'the ignored file keeps its content'
  assert_eq '' "$(fx_git -C "$fx_clone" status --porcelain --untracked-files=no)" 'the index and tracked files match the new HEAD'
}

t_7_24() {
  local notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/late" || fail 'cannot write the late file'
  fx_git -C "$UG_TMPDIR/seed" add late || fail 'cannot stage the late file'
  fx_new=$(fx_commit 'add the late file')
  printf '#!/bin/bash\nif [[ " $* " == *" ls-files "* ]]; then\n  %q "$@"\n  printf "mine\\n" >late\n  exit\nfi\nexec %q "$@"\n' "$real_git" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout with a new untracked file stays'
  assert_eq mine "$(cat "$fx_clone/late")" 'the new untracked file keeps its content'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo changed while it was checked, so it did not move to origin/main" "$notices" \
    'the next start says the checkout changed during the check'
}

t_7_25() {
  local mid notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/tracked" || fail 'cannot write the tracked file'
  fx_git -C "$UG_TMPDIR/seed" add tracked || fail 'cannot stage the tracked file'
  mid=$(fx_commit 'add the tracked file')
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the tracked file'
  fx_git -C "$fx_clone" checkout -q --detach "$mid" || fail 'cannot detach at the tracked file'
  printf 'other\n' >"$UG_TMPDIR/seed/other" || fail 'cannot write the other file'
  fx_git -C "$UG_TMPDIR/seed" add other || fail 'cannot stage the other file'
  fx_new=$(fx_commit 'add the other file')
  printf '#!/bin/bash\nif [[ " $* " == *" ls-files "* ]]; then\n  %q "$@"\n  printf "late\\n" >tracked\n  exit\nfi\nexec %q "$@"\n' "$real_git" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$mid" "$(fx_head)" 'a checkout with a tracked edit during the check stays'
  assert_eq late "$(cat "$fx_clone/tracked")" 'the tracked edit keeps its content'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo changed while it was checked, so it did not move to origin/main" "$notices" \
    'the next start says the tracked edit changed during the check'
}

t_7_26() {
  local blob tree late notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  fx_git -C "$fx_clone" checkout -q -B main "$fx_old" || fail 'cannot put main at the first commit'
  blob=$(printf 'mine\n' | fx_git -C "$fx_clone" hash-object -w --stdin) || fail 'cannot store the late blob'
  tree=$(printf '100644 blob %s\tlate\n' "$blob" | fx_git -C "$fx_clone" mktree) || fail 'cannot make the late tree'
  late=$(fx_git -C "$fx_clone" commit-tree -p "$fx_old" -m late "$tree") || fail 'cannot make the late commit'
  printf '#!/bin/bash\nif [[ " $* " == *" update-ref "* || " $* " == *" reset "* ]]; then\n  if [[ ! -e %q ]]; then\n    : >%q\n    %q -C %q update-ref refs/heads/main %q %q\n  fi\nfi\nexec %q "$@"\n' \
    "$UG_TMPDIR/raced" "$UG_TMPDIR/raced" "$real_git" "$fx_clone" "$late" "$fx_old" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$late" "$(fx_head)" 'a commit made after the last check stays'
  assert_eq "$late" "$(fx_git -C "$fx_clone" rev-parse refs/heads/main)" 'main keeps the late commit'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "the main checkout of $fx_repo changed while it was checked, so it did not move to origin/main" "$notices" \
    'the next start says the checkout changed during the advance'
}

t_7_27() {
  local notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  mkdir -p "$UG_TMPDIR/seed/cache" || fail 'cannot make the cache dir in the seed'
  printf 'tracked\n' >"$UG_TMPDIR/seed/cache/hit" || fail 'cannot write the tracked cache file'
  fx_git -C "$UG_TMPDIR/seed" add cache/hit || fail 'cannot stage the tracked cache file'
  fx_new=$(fx_commit 'add the tracked cache file')
  printf 'cache/\n' >"$fx_clone/.git/info/exclude" || fail 'cannot ignore the cache dir'
  printf '#!/bin/bash\nif [[ " $* " == *" update-ref "* || " $* " == *" reset "* ]]; then\n  if [[ ! -e %q ]]; then\n    : >%q\n    mkdir -p %q\n    printf "mine\\n" >%q\n  fi\nfi\nexec %q "$@"\n' \
    "$UG_TMPDIR/raced" "$UG_TMPDIR/raced" "$fx_clone/cache" "$fx_clone/cache/hit" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout whose ignored file appears after the last check stays'
  assert_eq mine "$(cat "$fx_clone/cache/hit")" 'the ignored file keeps its content'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "the main checkout of $fx_repo has an untracked file that origin/main would overwrite, so it did not move to origin/main: cache/hit" "$notices" \
    'the next start says the ignored file is in the way'
}

t_7_34() {
  local mid notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  printf 'old\n' >"$UG_TMPDIR/seed/tracked" || fail 'cannot write the tracked file'
  fx_git -C "$UG_TMPDIR/seed" add tracked || fail 'cannot stage the tracked file'
  mid=$(fx_commit 'add the tracked file')
  fx_git -C "$fx_clone" fetch -q origin || fail 'cannot fetch the tracked file'
  fx_git -C "$fx_clone" checkout -q -B main "$mid" || fail 'cannot put main at the tracked file'
  printf 'new\n' >"$UG_TMPDIR/seed/tracked" || fail 'cannot change the tracked file'
  fx_git -C "$UG_TMPDIR/seed" add tracked || fail 'cannot stage the changed tracked file'
  fx_new=$(fx_commit 'change the tracked file')
  printf '#!/bin/bash\nif [[ " $* " == *" update-ref "* || " $* " == *" reset "* ]]; then\n  if [[ ! -e %q ]]; then\n    : >%q\n    printf "late\\n" >%q\n  fi\nfi\nexec %q "$@"\n' \
    "$UG_TMPDIR/raced" "$UG_TMPDIR/raced" "$fx_clone/tracked" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$mid" "$(fx_head)" 'a checkout whose tracked edit appears after the last check stays'
  assert_eq late "$(cat "$fx_clone/tracked")" 'the tracked edit keeps its content'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_contains "the main checkout of $fx_repo changed while it was checked, so it did not move to origin/main" "$notices" \
    'the next start says the checkout changed during the advance'
}

t_7_35() {
  fetch_fixture
  fx_git -C "$fx_clone" symbolic-ref HEAD refs/heads/main || fail 'cannot point HEAD at main'
  fx_git -C "$fx_clone" update-ref -d refs/heads/main || fail 'cannot make main unborn'
  fx_git -C "$fx_clone" read-tree --empty || fail 'cannot clear the index'
  fx_start
  assert_eq "$fx_new" "$(fx_head)" 'an unborn checkout moves to origin/main'
  assert_eq "$fx_new" "$(fx_git -C "$fx_clone" rev-parse refs/heads/main)" 'the unborn branch is created at origin/main'
  assert_eq '' "$(fx_git -C "$fx_clone" status --porcelain)" 'the index and files match the new HEAD'
}

t_7_36() {
  local notices real_git
  real_git=$(command -v git) || fail 'cannot find git'
  fetch_fixture
  printf 'tracked\n' >"$UG_TMPDIR/seed/late" || fail 'cannot write the late file'
  fx_git -C "$UG_TMPDIR/seed" add late || fail 'cannot stage the late file'
  fx_new=$(fx_commit 'add the late file')
  printf '#!/bin/bash\nif [[ " $* " == *" ls-files "* ]]; then\n  %q "$@"; rc=$?\n  if [[ ! -e %q ]]; then\n    : >%q\n  elif [[ ! -e %q ]]; then\n    printf "other\\n" >%q\n  fi\n  exit $rc\nfi\nexec %q "$@"\n' \
    "$real_git" "$UG_TMPDIR/seen" "$UG_TMPDIR/seen" "$fx_clone/.git/index.lock" "$fx_clone/.git/index.lock" "$real_git" >"$fx_root/code/bin/git"
  chmod +x "$fx_root/code/bin/git"
  fx_start
  assert_eq "$fx_old" "$(fx_head)" 'a checkout whose index lock is taken after the last check stays'
  assert_eq other "$(cat "$fx_clone/.git/index.lock")" 'the other git lock keeps its content'
  assert_eq ok "$(fx_status | cut -d' ' -f1)" 'the fetch status is ok'
  fx_start
  notices=$(cat "$UG_TMPDIR/notices")
  assert_eq "the main checkout of $fx_repo is locked by another git command, so it did not move to origin/main" "$notices" \
    'the next start says the other git command holds the lock'
}
