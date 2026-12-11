# shellcheck shell=bash

am_setup() {
  ug_mktemp_dir
  AM_HOME=$UG_TMPDIR/home
  AM_MEM=$AM_HOME/agent-memory
  AM_CMD=$UG_TMPDIR/agent-remember
  AM_ENVV=()
  mkdir -p "$AM_HOME" || fail 'cannot make the scratch home'
  cp "$UG_REPO_ROOT/host/agent/agent-remember" "$AM_CMD" || fail 'cannot copy agent-remember'
  cp "$UG_REPO_ROOT/host/agent/secret-pattern" "$UG_TMPDIR/secret-pattern" || fail 'cannot copy the secret pattern'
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

am_facts() {
  mkdir -p "$UG_TMPDIR/code" || fail 'cannot make the code dir'
  printf 'memory_remote=%s\n' "${1:-}" >"$UG_TMPDIR/code/facts" || fail 'cannot write the facts'
}

am_check_setup() {
  mkdir -p "$UG_TMPDIR/code/bin" || fail 'cannot make the code dir'
  AM_CHECK=$UG_TMPDIR/code/bin/agent-check
  AM_REQ=$UG_TMPDIR/requirements
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$AM_CHECK" || fail 'cannot copy agent-check'
  cp "$UG_REPO_ROOT/host/agent/agent-tern-guard" "$UG_TMPDIR/code/bin/agent-tern-guard" || fail 'cannot copy the Tern guard'
  printf 'memory agent-memory: the agent keeps durable notes in a private git repo\n' >"$AM_REQ" ||
    fail 'cannot write the requirements'
  printf 'memory_remote=\n' >"$UG_TMPDIR/code/facts" || fail 'cannot write the empty facts'
}

am_check() {
  AM_RC=0
  env -i HOME="$AM_HOME" PATH=/usr/bin:/bin "$AM_CHECK" "$AM_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || AM_RC=$?
  AM_OUT=$(cat "$UG_TMPDIR/out")
  AM_ERR=$(cat "$UG_TMPDIR/err")
}

t_18_1() {
  local line count secret note
  am_setup
  am_run --setup
  assert_eq 0 "$AM_RC" "the memory setup exits 0 ($AM_ERR)"

  AM_ENVV=(OPENCODE_SESSION_ID=ses_oc)
  am_run 'opencode note'
  AM_ENVV=(CLAUDE_CODE_SESSION_ID=ses_cc)
  am_run 'claude note'
  AM_ENVV=(CLAUDE_SESSION_ID=ses_cf)
  am_run 'claude fallback note'
  AM_ENVV=(ANTIGRAVITY_CONVERSATION_ID=conv_agy)
  am_run 'agy note'
  AM_ENVV=(PI_SESSION_ID=ses_omp PI_SESSION_FILE=/Users/other/.omp/agent/sessions/x.jsonl)
  am_run 'omp file note'
  AM_ENVV=(PI_SESSION_ID=ses_pi PI_SESSION_FILE=/Users/other/.pi/agent/sessions/x.jsonl)
  am_run 'pi file note'
  AM_ENVV=(PI_SESSION_ID=ses_omp2 OMP_APP_NAME=omp)
  am_run 'omp app note'
  AM_ENVV=()
  am_run 'plain note'
  am_run '  the   guard blocks
a whole command  '
  note=$(printf 'note\001with\177control')
  am_run "$note"
  am_run 'the task-management flow keeps tokens'
  am_run 'risk-assessment is fine'
  am_run 'tokenization is fast'

  count=$(wc -l <"$AM_MEM/inbox.md" | tr -d ' ')
  assert_eq 13 "$count" 'each accepted note appends exactly one line'
  assert_contains '[opencode ses_oc] opencode note' "$(sed -n 1p "$AM_MEM/inbox.md")" 'OpenCode is detected'
  assert_contains '[claude ses_cc] claude note' "$(sed -n 2p "$AM_MEM/inbox.md")" 'Claude Code is detected'
  assert_contains '[claude ses_cf] claude fallback note' "$(sed -n 3p "$AM_MEM/inbox.md")" 'the Claude fallback is detected'
  assert_contains '[agy conv_agy] agy note' "$(sed -n 4p "$AM_MEM/inbox.md")" 'agy is detected'
  assert_contains '[omp ses_omp] omp file note' "$(sed -n 5p "$AM_MEM/inbox.md")" 'omp is detected from PI_SESSION_FILE'
  assert_contains '[pi ses_pi] pi file note' "$(sed -n 6p "$AM_MEM/inbox.md")" 'pi is detected from PI_SESSION_FILE'
  assert_contains '[omp ses_omp2] omp app note' "$(sed -n 7p "$AM_MEM/inbox.md")" 'omp is detected from OMP_APP_NAME'
  assert_contains '[unknown -] plain note' "$(sed -n 8p "$AM_MEM/inbox.md")" 'a note without a session is unknown -'
  assert_contains '] the guard blocks a whole command' "$(sed -n 9p "$AM_MEM/inbox.md")" 'runs of whitespace are normalized'
  line=$(sed -n 10p "$AM_MEM/inbox.md")
  [[ $line == *'] notewithcontrol' ]] || fail "control characters are stripped: [$line]"
  assert_contains 'task-management' "$(sed -n 11p "$AM_MEM/inbox.md")" 'a word that contains sk- is not a secret'
  assert_contains 'risk-assessment' "$(sed -n 12p "$AM_MEM/inbox.md")" 'a hyphenated word with sk- is accepted'
  assert_contains 'tokenization' "$(sed -n 13p "$AM_MEM/inbox.md")" 'tokenization is not a token assignment'

  am_run ''
  assert_eq 1 "$AM_RC" 'empty text is refused'
  assert_contains 'empty text' "$AM_ERR" 'the refusal names the empty text'
  for secret in \
    'sk-abcdefghijklmnopqrstuvwxyz' \
    'use sk-abcdefghijklmnopqrstuvwxyz' \
    'password=hunter2' \
    'SECRET = abc' \
    'token=abc' \
    'PASSWORD=abc' \
    'TOKEN=abc' \
    'ASIAABCDEFGHIJKLMNOP' \
    'npm_abcdefghijklmnopqrstuvwxyz' \
    'glpat-abcdefghijklmnopqrstuvwxyz' \
    '-----BEGIN PGP PRIVATE KEY BLOCK-----' \
    'ghp_abcdefghijklmnopqrstuvwx'; do
    am_run -- "$secret"
    assert_eq 1 "$AM_RC" "the secret [$secret] is refused"
    assert_contains 'looks like a secret' "$AM_ERR" 'the refusal names the secret'
  done
  count=$(wc -l <"$AM_MEM/inbox.md" | tr -d ' ')
  assert_eq 13 "$count" 'a refused note appends nothing'
}

t_18_2() {
  local mode
  am_setup
  am_run --setup
  assert_eq 0 "$AM_RC" "the local setup exits 0 ($AM_ERR)"
  mode=$(stat -f %Lp "$AM_MEM")
  assert_eq 700 "$mode" 'the memory dir is mode 700'
  [[ -d $AM_MEM/.git ]] || fail 'the memory dir is a git repo'
  assert_eq main "$(git -C "$AM_MEM" symbolic-ref --short HEAD)" 'a new memory repo uses main'
  [[ -n $(git -C "$AM_MEM" config user.name) ]] || fail 'the memory repo has a commit name'
  assert_eq "$(id -un)@localhost" "$(git -C "$AM_MEM" config user.email)" 'the memory repo email is the current user'
  for f in README.md inbox.md .gitignore topics/.gitkeep; do
    [[ -e $AM_MEM/$f ]] || fail "the setup made $f"
  done
  assert_contains '# Agent memory' "$(cat "$AM_MEM/README.md")" 'the README describes the memory'
  assert_contains 'No secrets' "$(cat "$AM_MEM/README.md")" 'the README carries the rules'
  assert_contains '.inbox.lock' "$(cat "$AM_MEM/README.md")" 'the README names the shared lock'
  assert_contains '.DS_Store' "$(cat "$AM_MEM/.gitignore")" 'the .gitignore keeps macOS files out'
  assert_contains '.inbox.lock' "$(cat "$AM_MEM/.gitignore")" 'the .gitignore keeps the lock out'

  am_run 'a note that makes the lock'
  assert_eq 0 "$AM_RC" "the append exits 0 ($AM_ERR)"
  [[ -e $AM_MEM/.inbox.lock ]] || fail 'the append leaves the lock file'
  git -C "$AM_MEM" check-ignore -q .inbox.lock || fail 'the lock file is ignored'

  printf 'sentinel readme\n' >"$AM_MEM/README.md"
  printf 'keep this inbox line\n' >>"$AM_MEM/inbox.md"
  am_run --setup
  assert_eq 0 "$AM_RC" "a second setup exits 0 ($AM_ERR)"
  assert_eq 'sentinel readme' "$(cat "$AM_MEM/README.md")" 'a second setup does not overwrite the README'
  assert_contains 'keep this inbox line' "$(cat "$AM_MEM/inbox.md")" 'a second setup does not overwrite the inbox'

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

t_18_3() {
  local origin seed prod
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
  am_run 'keep this local note'
  assert_eq 0 "$AM_RC" "the local note exits 0 ($AM_ERR)"
  am_run --setup "$origin"
  assert_eq 0 "$AM_RC" "the local-to-remote setup exits 0 ($AM_ERR)"
  assert_eq 'seeded readme' "$(cat "$AM_MEM/README.md")" 'a local repo adopts the remote history'
  assert_eq main "$(git -C "$AM_MEM" symbolic-ref --short HEAD)" 'the adopted branch is main'
  assert_eq origin/main "$(git -C "$AM_MEM" rev-parse --abbrev-ref '@{upstream}')" 'the adopted branch tracks origin/main'
  assert_contains 'keep this local note' "$(cat "$AM_MEM/inbox.md")" 'a local inbox note survives the switch'

  AM_MEM=$AM_HOME/diverged
  am_run --setup
  am_git -C "$AM_MEM" commit -q --allow-empty -m local
  am_run --setup "$origin"
  assert_eq 1 "$AM_RC" 'a diverged local repo is refused'
  assert_contains 'diverged' "$AM_ERR" 'the refusal names the divergence'

  prod=$UG_TMPDIR/code/bin
  mkdir -p "$prod"
  cp "$UG_REPO_ROOT/host/agent/agent-remember" "$prod/agent-remember"
  cp "$UG_REPO_ROOT/host/agent/secret-pattern" "$prod/secret-pattern"
  chmod +x "$prod/agent-remember"
  am_facts "$origin"
  AM_CMD=$prod/agent-remember
  AM_MEM=$AM_HOME/from-facts
  am_run --setup
  assert_eq 0 "$AM_RC" "the setup reads memory_remote from code/facts ($AM_ERR)"
  assert_eq 'seeded readme' "$(cat "$AM_MEM/README.md")" 'the facts remote is cloned'
}

t_18_4() {
  local origin old day
  am_setup
  am_check_setup
  origin=$UG_TMPDIR/origin.git
  old=$(( $(date +%s) - 3 * 86400 ))
  day=$(( $(date +%s) - 86400 ))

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
  assert_eq '' "$AM_OUT" 'agent-check is quiet without a configured remote'

  am_facts https://github.com/example/agent-memory.git
  am_check
  assert_eq '~/agent-memory has no remote; underground needs it: the agent keeps durable notes in a private git repo. the owner runs host/bin/ug-agent-setup' \
    "$AM_OUT" 'agent-check warns when facts configure a remote that the repo lacks'

  git -C "$AM_HOME/agent-memory" remote add origin "$origin"
  GIT_AUTHOR_DATE="@$old +0000" GIT_COMMITTER_DATE="@$old +0000" \
    am_git -C "$AM_HOME/agent-memory" commit -q --allow-empty -m old
  am_check
  assert_contains '~/agent-memory has 1 unpushed commit, 3 days old;' "$AM_OUT" \
    'agent-check warns about an unpushed commit older than a day'

  GIT_AUTHOR_DATE="@$day +0000" GIT_COMMITTER_DATE="@$day +0000" \
    am_git -C "$AM_HOME/agent-memory" commit -q --amend --allow-empty --no-edit
  am_check
  assert_contains '~/agent-memory has 1 unpushed commit, 1 day old;' "$AM_OUT" \
    'agent-check uses the singular day'

  git init -q --bare "$origin"
  am_git -C "$AM_HOME/agent-memory" push -q "$origin" HEAD:main
  am_git -C "$AM_HOME/agent-memory" fetch -q origin
  am_check
  assert_eq '' "$AM_OUT" 'agent-check is quiet when the commits are pushed'
  am_git -C "$AM_HOME/agent-memory" commit -q --allow-empty -m fresh
  am_check
  assert_eq '' "$AM_OUT" 'agent-check is quiet for an unpushed commit newer than a day'

  AM_HOME=$UG_TMPDIR/home2
  mkdir -p "$AM_HOME/agent-memory"
  git -C "$AM_HOME" init -q
  am_check
  assert_eq '~/agent-memory is not a git repo; underground needs it: the agent keeps durable notes in a private git repo. run host/bin/ug-agent-setup as the owner' \
    "$AM_OUT" 'a plain dir inside another git repo is not a memory repo'
}

t_18_5() {
  local out
  [[ -x $UG_REPO_ROOT/host/agent/agent-remember ]] || fail 'agent-remember is executable'
  grep -F '"$src/host/agent/agent-remember"' \
    "$UG_REPO_ROOT/host/bin/ug-agent-setup" >/dev/null ||
    fail 'ug-agent-setup installs agent-remember into code/bin'
  grep -F '"$src/host/agent/agent-tern-guard"' \
    "$UG_REPO_ROOT/host/bin/ug-agent-setup" >/dev/null ||
    fail 'ug-agent-setup installs agent-tern-guard into code/bin'
  grep -F 'HOME="$agent_home"' "$UG_REPO_ROOT/host/bin/ug-agent-setup" >/dev/null ||
    fail 'ug-agent-setup gives the memory setup the agent home'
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

t_18_6() {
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

t_18_7() {
  local i count note long line rest
  am_setup
  am_run --setup
  note=$(printf '%*s' 1400 '' | tr ' ' x)
  am_run "$note"
  assert_eq 0 "$AM_RC" "the 1400-byte note is accepted ($AM_ERR)"
  long=$(printf '%*s' 1501 '' | tr ' ' y)
  am_run "$long"
  assert_eq 1 "$AM_RC" 'the 1501-byte note is refused'
  assert_contains 'longer than 1500 bytes' "$AM_ERR" 'the refusal names the cap'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
    env -i HOME="$AM_HOME" PATH=/usr/bin:/bin UG_MEMORY_DIR="$AM_MEM" "$AM_CMD" "long $i $note" >/dev/null 2>&1 &
  done
  wait
  count=$(wc -l <"$AM_MEM/inbox.md" | tr -d ' ')
  assert_eq 25 "$count" 'each concurrent long note appends one line'
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24; do
    line=$(grep "^- .* \[unknown -\] long $i " "$AM_MEM/inbox.md") || fail "the concurrent long note $i is missing"
    rest=${line##* long $i }
    [[ ${#rest} -eq 1400 && $rest != *[!x]* ]] || fail "the concurrent long note $i is interleaved"
  done
}

t_18_8() {
  local origin seed
  am_setup
  origin=$UG_TMPDIR/origin.git
  seed=$UG_TMPDIR/seed
  mkdir -p "$seed"
  am_git init -q --bare "$origin"
  am_git -C "$seed" init -q
  printf 'seeded\n' >"$seed/README.md"
  am_git -C "$seed" add README.md
  am_git -C "$seed" commit -qm seeded
  am_git -C "$seed" push -q "$origin" HEAD:main
  am_run --setup "$origin"
  assert_eq 0 "$AM_RC" "the clone is ready ($AM_ERR)"
  printf 'second\n' >>"$seed/README.md"
  am_git -C "$seed" commit -qam second
  am_git -C "$seed" push -q "$origin" HEAD:main
  am_run --setup "$origin"
  assert_eq 0 "$AM_RC" "a behind clone fast-forwards ($AM_ERR)"
  assert_contains 'second' "$(cat "$AM_MEM/README.md")" 'the behind clone gets the new commit'

  am_git -C "$AM_MEM" commit -q --allow-empty -m local
  printf 'third\n' >>"$seed/README.md"
  am_git -C "$seed" commit -qam third
  am_git -C "$seed" push -q "$origin" HEAD:main
  am_run --setup "$origin"
  assert_eq 1 "$AM_RC" 'a diverged clone is refused'
  assert_contains 'diverged' "$AM_ERR" 'the refusal names the divergence'
}

t_18_9() {
  local origin seed fakebin real_git helper cred_out cred_pw
  am_setup
  origin=$UG_TMPDIR/origin.git
  seed=$UG_TMPDIR/seed
  am_git init -q --bare "$origin"
  am_git -C "$origin" symbolic-ref HEAD refs/heads/main
  mkdir -p "$seed"
  am_git -C "$seed" init -q
  printf 'seeded\n' >"$seed/README.md"
  am_git -C "$seed" add README.md
  am_git -C "$seed" commit -qm seed
  am_git -C "$seed" push -q "$origin" HEAD:main

  printf '#!/bin/bash\nprintf "%%s\\n" ghs_testtoken\n' >"$UG_TMPDIR/gh-app-token" ||
    fail 'cannot write the token stub'
  chmod +x "$UG_TMPDIR/gh-app-token" || fail 'cannot make the token stub executable'
  fakebin=$UG_TMPDIR/fakebin
  mkdir -p "$fakebin" || fail 'cannot make the fake bin'
  real_git=$(command -v git) || fail 'git is not on PATH'
  {
    printf '#!/bin/bash\n'
    printf 'if [[ -n ${GIT_CONFIG_VALUE_1:-} ]]; then printf "%%s\\n" "$GIT_CONFIG_VALUE_1" >%q; fi\n' "$UG_TMPDIR/helper"
    printf 'exec %q "$@"\n' "$real_git"
  } >"$fakebin/git" || fail 'cannot write the git stub'
  chmod +x "$fakebin/git" || fail 'cannot make the git stub executable'

  AM_ENVV=(PATH="$fakebin:/usr/bin:/bin")
  am_run --setup "$origin"
  assert_eq 0 "$AM_RC" "the setup with a token helper exits 0 ($AM_ERR)"
  helper=$(cat "$UG_TMPDIR/helper") || fail 'the setup did not pass the credential helper to git'
  cred_out=$(printf 'protocol=https\nhost=github.com\n\n' |
    env -i HOME="$AM_HOME" PATH=/usr/bin:/bin \
      GIT_CONFIG_COUNT=2 \
      GIT_CONFIG_KEY_0='credential.https://github.com.helper' GIT_CONFIG_VALUE_0= \
      GIT_CONFIG_KEY_1='credential.https://github.com.helper' GIT_CONFIG_VALUE_1="$helper" \
      "$real_git" credential fill) || fail 'git cannot fill the setup credentials'
  cred_pw=$(printf '%s\n' "$cred_out" | sed -n 's/^password=//p')
  assert_eq ghs_testtoken "$cred_pw" 'the setup helper runs gh-app-token instead of naming its path'
}
