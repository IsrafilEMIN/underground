# shellcheck shell=bash

start_fixture() {
  ug_mktemp_dir
  st_home=$UG_TMPDIR/home
  st_root=$UG_TMPDIR/root
  st_log='read ~/.local/share/underground/backup/backup.log in the owner account'
  mkdir -p "$st_home" "$st_root/code/bin" "$st_root/code/session-bin" "$st_root/status" "$st_root/code/guard" || fail 'cannot make the fixture dirs'
  : >"$st_root/code/ug-notices.ts"
  : >"$st_root/code/guard/omp-guard.mjs"
  : >"$st_root/code/automation-extension.ts"
  render "$UG_REPO_ROOT/host/agent/agent-start" "$st_root/code/agent-start" \
    AGENT_HOME="$st_home" ROOT="$st_root" OWNER_DATA=.local/share/underground
  chmod +x "$st_root/code/agent-start"
  render "$UG_REPO_ROOT/host/agent/agent-env" "$st_root/code/agent-env" \
    AGENT_HOME="$st_home" ROOT="$st_root"
  printf '#!/bin/bash\nprintf %%s "${UG_NOTICES-<unset>}" >%q\n' "$UG_TMPDIR/notices" >"$st_root/code/omp-stub"
  chmod +x "$st_root/code/omp-stub"
  ln -s "$st_root/code/omp-stub" "$st_root/code/bin/omp"
  ln -s "$st_root/code/agent-start" "$st_root/code/session-bin/omp"
}

st_backup_age() {
  printf '%s\n' $(($(date +%s) - $1)) >"$st_root/status/backup-last" || fail 'cannot write status/backup-last'
}

t_5_15() {
  local parts text
  start_fixture
  cp "$UG_REPO_ROOT/host/agent/ug-time" "$st_root/code/bin/" || fail 'cannot copy ug-time'
  while IFS='|' read -r parts text; do
    printf '1800000000 not-saved %s\n' "$parts" >"$st_root/status/backup-failed"
    run_start_notices
    assert_contains "failed: $text; " "$st_notices" "the notice names the lost part ($parts)"
  done <<'EOF'
ug-agent|it did not save the agent home
ug-carly|it did not save the Carly folder
ug-agent ug-carly|it saved neither the agent home nor the Carly folder
EOF
}

run_start_notices() {
  rm -f "$UG_TMPDIR/notices"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" /bin/bash "$st_root/code/agent-start") >"$UG_TMPDIR/start.out" 2>&1 ||
    fail "agent-start exited non-zero: $(cat "$UG_TMPDIR/start.out")"
  st_notices=$(cat "$UG_TMPDIR/notices" 2>/dev/null) || fail 'agent-start did not call omp'
}

t_5_14() {
  start_fixture
  printf '#!/bin/bash\nprintf "%%s\\n" "$*" >%q\n' "$UG_TMPDIR/argv" >"$st_root/code/omp-stub"
  chmod +x "$st_root/code/omp-stub"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" /bin/bash "$st_root/code/agent-start") >"$UG_TMPDIR/start.out" 2>&1 ||
    fail "agent-start exited non-zero: $(cat "$UG_TMPDIR/start.out")"
  assert_contains "--extension $st_root/code/ug-notices.ts --extension $st_root/code/guard/omp-guard.mjs --extension $st_root/code/automation-extension.ts" \
    "$(cat "$UG_TMPDIR/argv")" 'agent-start passes notices, guard and automation extensions to omp'
}

t_5_1() {
  start_fixture
  run_start_notices
  assert_eq "no good backup yet; $st_log" "$st_notices" 'no status/backup-last warns that there is no good backup'
  printf 'garbage\n' >"$st_root/status/backup-last"
  run_start_notices
  assert_eq "no good backup yet; $st_log" "$st_notices" 'a status/backup-last that is not a time warns that there is no good backup'
}

t_5_13() {
  local day
  start_fixture
  st_backup_age 3600
  printf '1800000000 wake-not-sent\n' >"$st_root/status/backup-failed"
  cp "$UG_REPO_ROOT/host/agent/ug-time" "$st_root/code/bin/" || fail 'cannot copy ug-time'
  day=$("$UG_REPO_ROOT/host/agent/ug-time" show 1800000000 '%Y-%m-%d %H:%M') || fail 'cannot show the day'
  run_start_notices
  assert_eq "the backup of $day failed: the wake could not be sent to the backup host; $st_log" "$st_notices" 'one failed backup is shown at the next start, not after 2 days'
  printf '1800000000 host-silent\n' >"$st_root/status/backup-failed"
  run_start_notices
  assert_eq "the backup of $day failed: the backup host did not answer; $st_log" "$st_notices" 'a silent host reads differently from a wake that was not sent'
  printf '%s unfinished\n' "$(($(date +%s) - 3600))" >"$st_root/status/backup-failed"
  run_start_notices
  assert_eq '' "$st_notices" 'a backup that runs now gives no notice'
  printf '1700000000 unfinished\n' >"$st_root/status/backup-failed"
  run_start_notices
  assert_contains 'it did not finish' "$st_notices" 'a killed backup is shown'
  printf 'garbage\n' >"$st_root/status/backup-failed"
  run_start_notices
  assert_eq '' "$st_notices" 'a damaged record gives no false notice'
}

t_5_2() {
  start_fixture
  st_backup_age $((3 * 86400 + 60))
  run_start_notices
  assert_eq "the last good backup is 3 days old; $st_log" "$st_notices" 'a 3-day-old status/backup-last warns with its age'
}

t_5_3() {
  start_fixture
  st_backup_age 3600
  run_start_notices
  assert_eq '' "$st_notices" 'an hour-old status/backup-last gives no notice'
  st_backup_age $((2 * 86400 - 60))
  run_start_notices
  assert_eq '' "$st_notices" 'a status/backup-last just under 2 days old gives no notice'
}

st_js_bin() {
  local node_bin
  if [[ -x /Library/Underground/code/bin/omp ]]; then
    printf '%s\n' /Library/Underground/code/bin/omp
  elif command -v omp >/dev/null 2>&1; then
    command -v omp
  elif command -v bun >/dev/null 2>&1; then
    command -v bun
  else
    node_bin=$(command -v node 2>/dev/null || true)
    [[ -n $node_bin ]] || for node_bin in /opt/homebrew/bin/node /usr/local/bin/node; do
      [[ -x $node_bin ]] && break
      node_bin=
    done
    [[ -n $node_bin ]] || return 1
    printf '%s\n' "$node_bin"
  fi
}

st_js_run() {
  local js
  js=$(st_js_bin) || fail 'no omp, bun, or node runtime available to execute hook tests'
  BUN_BE_BUN=1 "$js" "$@"
}

t_5_12() {
  ug_mktemp_dir
  local ext=$UG_REPO_ROOT/host/agent/guard/omp-guard.mjs
  local runner=$UG_TMPDIR/run-omp-guard.mjs out
  cat >"$runner" <<'EOF'
import { pathToFileURL } from "node:url";
const [ext, tool, input, cwd] = process.argv.slice(2);
const mod = await import(pathToFileURL(ext).href);
let handler;
mod.default({ on: (name, fn) => { if (name === "tool_call") handler = fn; } });
const result = handler({ toolName: tool, input: JSON.parse(input) }, { cwd: cwd || "/" });
process.stdout.write(JSON.stringify(result ?? {}));
EOF

  out=$(st_js_run "$runner" "$ext" bash '{"command":"echo ok"}')
  assert_eq '{}' "$out" 'omp-guard.mjs allows a safe bash command'

  out=$(st_js_run "$runner" "$ext" bash '{"command":"rm -rf build"}')
  assert_contains 'trash <path>' "$out" 'omp-guard.mjs blocks rm through the bash tool'

  out=$(st_js_run "$runner" "$ext" run_command '{"CommandLine":"rm -rf build"}')
  assert_contains 'trash <path>' "$out" 'omp-guard.mjs blocks rm through the run_command tool name'

  out=$(st_js_run "$runner" "$ext" run_workflow '{"Script":"import shutil\nshutil.rmtree(\"build\")"}')
  assert_contains 'trash <path>' "$out" 'omp-guard.mjs blocks a destructive run_workflow script'

  out=$(st_js_run "$runner" "$ext" edit '{"input":"*** Delete File: a.ts"}')
  assert_contains 'trash <path>' "$out" 'omp-guard.mjs blocks a file delete through the edit tool'

  out=$(st_js_run "$runner" "$ext" edit '{"input":"@@ a.ts\n-old\n+new"}')
  assert_eq '{}' "$out" 'omp-guard.mjs allows an edit that changes no whole file'

  out=$(st_js_run "$runner" "$ext" eval '{"code":"import os\nos.remove(\"a\")"}')
  assert_contains 'file delete API' "$out" 'omp-guard.mjs blocks a delete API in an eval cell'

  out=$(st_js_run "$runner" "$ext" eval '{"code":"%load /nonexistent/guard.py"}' "$UG_TMPDIR")
  assert_contains 'cannot read the %load file /nonexistent/guard.py' "$out" 'omp-guard.mjs refuses a %load it cannot read'

  printf 'import os\nos.remove("secret.txt")\n' >"$UG_TMPDIR/bad.py"
  out=$(st_js_run "$runner" "$ext" eval '{"code":"%load bad.py"}' "$UG_TMPDIR")
  assert_contains 'file delete API' "$out" 'omp-guard.mjs scans the file a %load names'
}

t_5_11() {
  start_fixture
  mkdir -p "$st_root/code/zsh"
  render "$UG_REPO_ROOT/host/agent/zsh/zshenv" "$st_root/code/zsh/.zshenv" ROOT="$st_root"
  render "$UG_REPO_ROOT/host/agent/zsh/zshrc" "$st_root/code/zsh/.zshrc" ROOT="$st_root"
  st_backup_age 3600
  local err=$UG_TMPDIR/zsh.err out
  out=$(cd "$UG_TMPDIR" && env -i HOME="$st_home" USER=ugagent ZDOTDIR="$st_root/code/zsh" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin /bin/zsh -i -c 'print -r -- "$TMPDIR"; command -v omp' 2>"$err") ||
    fail "zsh start failed: $(cat "$err")"
  assert_eq '' "$(cat "$err")" 'zsh startup prints no command-not-found'
  assert_eq yes "$([[ -d ${out%%$'\n'*} ]] && echo yes || echo no)" 'agent-env gives zsh a usable TMPDIR'
  assert_eq "$st_root/code/session-bin/omp" "${out#*$'\n'}" 'session-bin/omp wins on PATH'
  render "$UG_REPO_ROOT/host/agent/zsh/zshenv-home" "$st_home/.zshenv" ROOT="$st_root"
  out=$(cd "$UG_TMPDIR" && env -i HOME="$st_home" USER=ugagent PATH=/usr/bin:/bin /bin/zsh -c 'print -r -- "$TMPDIR"; command -v omp' 2>"$err") ||
    fail "non-interactive zsh failed: $(cat "$err")"
  assert_eq yes "$([[ -d ${out%%$'\n'*} ]] && echo yes || echo no)" 'the agent home .zshenv gives a non-interactive ssh shell TMPDIR'
  assert_eq "$st_root/code/session-bin/omp" "${out#*$'\n'}" 'the agent home .zshenv puts session-bin first for a non-interactive ssh shell'
}
