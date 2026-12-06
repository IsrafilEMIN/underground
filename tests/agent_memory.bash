# shellcheck shell=bash

am_setup() {
  ug_mktemp_dir
  AM_HOME=$UG_TMPDIR/home
  AM_MEM=$AM_HOME/agent-memory
  AM_CMD=$UG_TMPDIR/agent-remember
  AM_ENVV=()
  mkdir -p "$AM_HOME" || fail 'cannot make the scratch home'
  cp "$UG_REPO_ROOT/host/agent/agent-remember" "$AM_CMD" || fail 'cannot copy agent-remember'
  chmod +x "$AM_CMD" || fail 'cannot make agent-remember executable'
}

am_run() {
  AM_RC=0
  env -i HOME="$AM_HOME" PATH=/usr/bin:/bin UG_MEMORY_DIR="$AM_MEM" ${AM_ENVV[@]+"${AM_ENVV[@]}"} \
    "$AM_CMD" "$@" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || AM_RC=$?
  AM_OUT=$(cat "$UG_TMPDIR/out")
  AM_ERR=$(cat "$UG_TMPDIR/err")
}

am_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git \
    -c user.name=ug -c user.email=ug@example.invalid -c commit.gpgsign=false "$@"
}

am_check_setup() {
  mkdir -p "$UG_TMPDIR/code/bin" || fail 'cannot make the code dir'
  AM_CHECK=$UG_TMPDIR/code/bin/agent-check
  AM_REQ=$UG_TMPDIR/requirements
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$AM_CHECK" || fail 'cannot copy agent-check'
  cp "$UG_REPO_ROOT/host/agent/agent-tern-guard" "$UG_TMPDIR/code/bin/agent-tern-guard" || fail 'cannot copy the Tern guard'
  printf 'memory agent-memory: the agent keeps durable notes in a private git repo\n' >"$AM_REQ" ||
    fail 'cannot write the requirements'
}

am_check() {
  AM_RC=0
  env -i HOME="$AM_HOME" PATH=/usr/bin:/bin "$AM_CHECK" "$AM_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || AM_RC=$?
  AM_OUT=$(cat "$UG_TMPDIR/out")
  AM_ERR=$(cat "$UG_TMPDIR/err")
}

t_16_1() {
  local line count
  am_setup
  am_run --setup
  assert_eq 0 "$AM_RC" "the memory setup exits 0 ($AM_ERR)"

  AM_ENVV=(OPENCODE_SESSION_ID=ses_abc)
  am_run '  the   guard blocks
a whole command  '
  assert_eq 0 "$AM_RC" "agent-remember exits 0 ($AM_ERR)"
  line=$(cat "$AM_MEM/inbox.md")
  [[ $line =~ ^-\ [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\ \[opencode\ ses_abc\]\ the\ guard\ blocks\ a\ whole\ command$ ]] ||
    fail "the inbox line is not one normalized dated entry: [$line]"

  AM_ENVV=(PI_SESSION_ID=ses_omp OMP_APP_NAME=omp)
  am_run 'omp note'
  AM_ENVV=(PI_SESSION_ID=ses_pi)
  am_run -- 'pi note'
  AM_ENVV=()
  am_run 'plain note'
  count=$(wc -l <"$AM_MEM/inbox.md" | tr -d ' ')
  assert_eq 4 "$count" 'each note appends exactly one line'
  line=$(sed -n 2p "$AM_MEM/inbox.md")
  assert_contains '[omp ses_omp] omp note' "$line" 'an omp session is recorded as omp'
  line=$(sed -n 3p "$AM_MEM/inbox.md")
  assert_contains '[pi ses_pi] pi note' "$line" 'a pi session is recorded as pi'
  line=$(sed -n 4p "$AM_MEM/inbox.md")
  assert_contains '[unknown -] plain note' "$line" 'a note without a session is recorded as unknown -'

  am_run ''
  assert_eq 1 "$AM_RC" 'empty text is refused'
  assert_contains 'empty text' "$AM_ERR" 'the refusal names the empty text'
  am_run 'token ghp_abcdefghijklmnopqrstuvwx'
  assert_eq 1 "$AM_RC" 'a GitHub token is refused'
  assert_contains 'looks like a secret' "$AM_ERR" 'the refusal names the secret'
  count=$(wc -l <"$AM_MEM/inbox.md" | tr -d ' ')
  assert_eq 4 "$count" 'a refused note appends nothing'
}

t_16_2() {
  local mode
  am_setup
  am_run --setup
  assert_eq 0 "$AM_RC" "the local setup exits 0 ($AM_ERR)"
  mode=$(stat -f %Lp "$AM_MEM")
  assert_eq 700 "$mode" 'the memory dir is mode 700'
  [[ -d $AM_MEM/.git ]] || fail 'the memory dir is a git repo'
  assert_eq main "$(git -C "$AM_MEM" symbolic-ref --short HEAD)" 'a new memory repo uses main'
  [[ -n $(git -C "$AM_MEM" config user.name) ]] || fail 'the memory repo has a commit name'
  for f in README.md inbox.md .gitignore topics/.gitkeep; do
    [[ -e $AM_MEM/$f ]] || fail "the setup made $f"
  done
  assert_contains '# Agent memory' "$(cat "$AM_MEM/README.md")" 'the README describes the memory'
  assert_contains 'No secrets' "$(cat "$AM_MEM/README.md")" 'the README carries the rules'
  assert_contains '.DS_Store' "$(cat "$AM_MEM/.gitignore")" 'the .gitignore keeps macOS files out'

  printf 'sentinel readme\n' >"$AM_MEM/README.md"
  printf 'keep this inbox line\n' >>"$AM_MEM/inbox.md"
  am_run --setup
  assert_eq 0 "$AM_RC" "a second setup exits 0 ($AM_ERR)"
  assert_eq 'sentinel readme' "$(cat "$AM_MEM/README.md")" 'a second setup does not overwrite the README'
  assert_eq 'keep this inbox line' "$(cat "$AM_MEM/inbox.md")" 'a second setup does not overwrite the inbox'

  AM_MEM=$AM_HOME/plain
  mkdir -p "$AM_MEM"
  printf 'plain file\n' >"$AM_MEM/note.md"
  am_run --setup
  assert_eq 0 "$AM_RC" "setup of an existing plain folder exits 0 ($AM_ERR)"
  [[ -d $AM_MEM/.git ]] || fail 'setup turns an existing plain folder into a git repo'
  assert_eq 'plain file' "$(cat "$AM_MEM/note.md")" 'setup keeps the files of an existing plain folder'

  ln -s "$AM_MEM" "$UG_TMPDIR/link"
  AM_MEM=$UG_TMPDIR/link
  am_run --setup
  assert_eq 1 "$AM_RC" 'setup refuses a symlinked memory dir'
  assert_contains 'symlink' "$AM_ERR" 'the refusal names the symlink'
}

t_16_3() {
  local origin seed
  am_setup
  origin=$UG_TMPDIR/origin.git
  seed=$UG_TMPDIR/seed
  git init -q --bare "$origin" || fail 'cannot make the bare origin'
  git -C "$origin" symbolic-ref HEAD refs/heads/main || fail 'cannot set the origin HEAD'
  mkdir -p "$seed" || fail 'cannot make the seed'
  git -C "$seed" init -q || fail 'cannot init the seed'
  printf 'seeded readme\n' >"$seed/README.md"
  am_git -C "$seed" add README.md
  am_git -C "$seed" commit -q -m seed
  am_git -C "$seed" push -q "$origin" HEAD:main

  am_run --setup "$origin"
  assert_eq 0 "$AM_RC" "the clone setup exits 0 ($AM_ERR)"
  assert_eq 'seeded readme' "$(cat "$AM_MEM/README.md")" 'a clone keeps the repository README'
  assert_eq "$origin" "$(git -C "$AM_MEM" remote get-url origin)" 'the clone keeps origin'
  [[ -e $AM_MEM/inbox.md && -e $AM_MEM/topics/.gitkeep ]] || fail 'the clone gets the inbox layout'

  AM_MEM=$AM_HOME/local
  am_run --setup
  assert_eq 0 "$AM_RC" "the local setup exits 0 ($AM_ERR)"
  printf 'local readme\n' >"$AM_MEM/README.md"
  am_run --setup "$origin"
  assert_eq 0 "$AM_RC" "adding a remote to an existing memory exits 0 ($AM_ERR)"
  assert_eq "$origin" "$(git -C "$AM_MEM" remote get-url origin)" 'an existing memory gets the configured origin'
  assert_eq 'local readme' "$(cat "$AM_MEM/README.md")" 'adding a remote does not fetch over the local files'
}

t_16_4() {
  local origin old
  am_setup
  am_check_setup
  origin=$UG_TMPDIR/origin.git
  old=$(( $(date +%s) - 3 * 86400 ))

  am_check
  assert_eq 0 "$AM_RC" "agent-check exits 0 with a missing memory ($AM_ERR)"
  assert_eq '~/agent-memory is missing; underground needs it: the agent keeps durable notes in a private git repo. run host/bin/ug-agent-setup as the owner' \
    "$AM_OUT" 'agent-check warns about a missing memory dir'

  mkdir -p "$AM_HOME/agent-memory"
  am_check
  assert_eq '~/agent-memory is not a git repo; underground needs it: the agent keeps durable notes in a private git repo. run host/bin/ug-agent-setup as the owner' \
    "$AM_OUT" 'agent-check warns about a memory dir that is not a git repo'

  git -C "$AM_HOME/agent-memory" init -q
  am_check
  assert_eq '~/agent-memory has no remote; underground needs it: the agent keeps durable notes in a private git repo. the owner adds memory_remote to host/facts and runs host/bin/ug-agent-setup' \
    "$AM_OUT" 'agent-check warns about a memory dir without a remote'

  git -C "$AM_HOME/agent-memory" remote add origin "$origin"
  GIT_AUTHOR_DATE="@$old +0000" GIT_COMMITTER_DATE="@$old +0000" \
    am_git -C "$AM_HOME/agent-memory" commit -q --allow-empty -m old
  am_check
  assert_contains '~/agent-memory has 1 unpushed commit, 3 days old;' "$AM_OUT" \
    'agent-check warns about an unpushed commit older than a day'

  git init -q --bare "$origin"
  am_git -C "$AM_HOME/agent-memory" push -q "$origin" HEAD:main
  am_git -C "$AM_HOME/agent-memory" fetch -q origin
  am_check
  assert_eq '' "$AM_OUT" 'agent-check is quiet when the commits are pushed'
  am_git -C "$AM_HOME/agent-memory" commit -q --allow-empty -m fresh
  am_check
  assert_eq '' "$AM_OUT" 'agent-check is quiet for an unpushed commit newer than a day'
}

t_16_5() {
  local out
  [[ -x $UG_REPO_ROOT/host/agent/agent-remember ]] || fail 'agent-remember is executable'
  grep -F '"$src/host/agent/agent-remember" "$src/host/agent/agent-tern-guard" "$code.new/bin/"' \
    "$UG_REPO_ROOT/host/bin/ug-agent-setup" >/dev/null ||
    fail 'ug-agent-setup installs agent-remember into code/bin'
  grep -F 'agent-remember" --setup' "$UG_REPO_ROOT/host/bin/ug-agent-setup" >/dev/null ||
    fail 'ug-agent-setup runs the memory setup as the agent'
  grep -q '^memory_remote=' "$UG_REPO_ROOT/host/facts" ||
    fail 'host/facts carries memory_remote'
  grep -F 'PATH=@ROOT@/code/session-bin:@ROOT@/code/bin' "$UG_REPO_ROOT/host/agent/agent-env" >/dev/null ||
    fail 'agent-env puts code/bin on PATH'
  grep -F 'source "$code/agent-env"' "$UG_REPO_ROOT/host/agent/agent-opencode" >/dev/null ||
    fail 'the OpenCode service loads agent-env'
  grep -F 'source @ROOT@/code/agent-env' "$UG_REPO_ROOT/host/agent/zsh/zshenv-home" >/dev/null ||
    fail 'the agent login shell loads agent-env'
  for name in omp pi agy claude; do
    grep -F "session-bin/$name" "$UG_REPO_ROOT/host/bin/ug-agent-setup" >/dev/null ||
      fail "ug-agent-setup puts $name in code/session-bin"
  done
  out=$(sed -n 's/.*PATH=//p' "$UG_REPO_ROOT/host/agent/agent-env" | head -n 1)
  assert_eq '@ROOT@/code/session-bin:@ROOT@/code/bin:$bin_path' "$out" 'agent-env keeps code/bin before the system PATH'
}

t_16_6() {
  local i count
  am_setup
  am_run --setup
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
    env -i HOME="$AM_HOME" PATH=/usr/bin:/bin UG_MEMORY_DIR="$AM_MEM" "$AM_CMD" "concurrent $i" >/dev/null 2>&1 &
  done
  wait
  count=$(wc -l <"$AM_MEM/inbox.md" | tr -d ' ')
  assert_eq 24 "$count" 'each concurrent call appends one line'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
    grep -q "concurrent $i$" "$AM_MEM/inbox.md" || fail "the concurrent note $i is missing"
  done
}
