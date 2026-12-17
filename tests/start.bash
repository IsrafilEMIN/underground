# shellcheck shell=bash

start_fixture() {
  ug_mktemp_dir
  st_home=$UG_TMPDIR/home
  st_root=$UG_TMPDIR/root
  st_log='read ~/.local/share/underground/backup/backup.log in the owner account'
  mkdir -p "$st_home" "$st_root/code/bin" "$st_root/code/session-bin" "$st_root/status" "$st_root/code/agy-plugins/underground" || fail 'cannot make the fixture dirs'
  : >"$st_root/code/ug-notices.ts"
  : >"$st_root/code/agy-plugins/underground/omp-guard.mjs"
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

run_start_notices() {
  rm -f "$UG_TMPDIR/notices"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" /bin/bash "$st_root/code/agent-start") >"$UG_TMPDIR/start.out" 2>&1 ||
    fail "agent-start exited non-zero: $(cat "$UG_TMPDIR/start.out")"
  st_notices=$(cat "$UG_TMPDIR/notices" 2>/dev/null) || fail 'agent-start did not call omp'
}

t_5_1() {
  start_fixture
  run_start_notices
  assert_eq "no good backup yet; $st_log" "$st_notices" 'no status/backup-last warns that there is no good backup'
  printf 'garbage\n' >"$st_root/status/backup-last"
  run_start_notices
  assert_eq "no good backup yet; $st_log" "$st_notices" 'a status/backup-last that is not a time warns that there is no good backup'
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

t_5_4() {
  start_fixture
  mkdir -p "$st_root/code/agy-plugins/underground"
  printf '{"name":"underground"}\n' >"$st_root/code/agy-plugins/underground/plugin.json"
  cat >"$st_root/code/agy-stub" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >'$UG_TMPDIR/agy.args'
printf '%s' "\${UG_NOTICES-<unset>}" >'$UG_TMPDIR/agy.notices'
printf '%s' "\${AGY_CLI_DISABLE_AUTO_UPDATE-<unset>}" >'$UG_TMPDIR/agy.noupdate'
EOF
  chmod +x "$st_root/code/agy-stub"
  ln -s "$st_root/code/agy-stub" "$st_root/code/bin/agy"
  ln -s "$st_root/code/agent-start" "$st_root/code/session-bin/agy"
  cat >"$st_root/code/bin/agent-check" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >'$UG_TMPDIR/check.args'
printf 'agy check line\n'
EOF
  chmod +x "$st_root/code/bin/agent-check"

  st_backup_age 3600
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/agy" --mode auto) >"$UG_TMPDIR/agy.out" 2>&1 ||
    fail "session-bin/agy exited non-zero: $(cat "$UG_TMPDIR/agy.out")"
  assert_eq "$st_root/code/agy-plugins/underground" "$(readlink "$st_home/.gemini/config/plugins/underground")" \
    'agent-start links the root-owned underground plugin into ~/.gemini/config/plugins'
  assert_eq '--mode auto' "$(cat "$UG_TMPDIR/agy.args")" 'agent-start forwards session flags directly to agy'
  assert_eq 'agy check line' "$(cat "$UG_TMPDIR/agy.notices")" 'agent-start exports UG_NOTICES for agy'
  assert_eq 'true' "$(cat "$UG_TMPDIR/agy.noupdate")" 'agent-env disables agy auto-update'
  assert_eq "$st_root/code/requirements --harness agy" "$(cat "$UG_TMPDIR/check.args")" 'agent-start scopes agent-check to agy'

  rm -f "$UG_TMPDIR/agy.args" "$UG_TMPDIR/agy.notices" "$UG_TMPDIR/check.args"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/agy" plugin list --json) >"$UG_TMPDIR/agy.out" 2>&1 ||
    fail "session-bin/agy plugin list exited non-zero: $(cat "$UG_TMPDIR/agy.out")"
  assert_eq 'plugin list --json' "$(cat "$UG_TMPDIR/agy.args")" 'agent-start passes agy subcommands through untouched'
  assert_eq '' "$(cat "$UG_TMPDIR/agy.notices")" 'passthrough subcommands skip startup notices'
  assert_eq no "$([[ -e $UG_TMPDIR/check.args ]] && echo yes || echo no)" 'passthrough subcommands skip agent-check'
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

t_5_5() {
  ug_mktemp_dir
  local out
  out=$(UG_NOTICES="" /bin/bash "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/notices.sh" <<<'{}')
  assert_eq '{}' "$out" 'notices.sh emits {} when UG_NOTICES is empty'

  out=$(UG_NOTICES=$'first warning\n\nsecond warning' /bin/bash "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/notices.sh" <<<'{}')
  assert_eq '' "$(jq -r '.injectSteps[0].systemMessage.systemMessage' <<<"$out")" 'notices.sh keeps model systemMessage empty'
  assert_contains '> - first warning' "$(jq -r '.injectSteps[0].systemMessage.metadata.user_markdown' <<<"$out")" 'notices.sh formats first notice into user_markdown'
  assert_contains '> - second warning' "$(jq -r '.injectSteps[0].systemMessage.metadata.user_markdown' <<<"$out")" 'notices.sh formats second notice into user_markdown'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"echo ok"}}}')
  assert_eq 'allow' "$(jq -r '.decision' <<<"$out")" 'guard.mjs delegates safe commands with decision allow'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf build"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs denies rm commands'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" 'guard.mjs includes trash hint for file delete'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"python3 -c \"import os; os.remove(\x27a\x27)\""}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs denies inline delete APIs'

  local ext_dir=$UG_TMPDIR/exts
  mkdir -p "$ext_dir"
  cat >"$ext_dir/block-todo.mjs" <<'EOF'
export default function (pi) {
  pi.on("tool_call", (event) => {
    const body = event.input.content ?? event.input.new_string ?? "";
    if ((event.toolName === "write" || event.toolName === "edit") && body.includes("FORBIDDEN")) {
      return { block: true, reason: "blocked by ext" };
    }
  });
}
EOF
  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-omp-ext-hook.mjs" "$ext_dir" <<<'{"toolCall":{"name":"write_file","args":{"Path":"a.ts","Content":"FORBIDDEN"}},"cwd":"/tmp"}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'agy-omp-ext-hook.mjs denies write_file when extension blocks'
  assert_eq 'blocked by ext' "$(jq -r '.reason' <<<"$out")" 'agy-omp-ext-hook.mjs forwards extension reason'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-omp-ext-hook.mjs" "$ext_dir" <<<'{"toolCall":{"name":"edit_file","args":{"Path":"a.ts","Target":"x","Replacement":"ok"}},"cwd":"/tmp"}')
  assert_eq 'allow' "$(jq -r '.decision' <<<"$out")" 'agy-omp-ext-hook.mjs returns allow when extension permits edit_file'

  local hroot=$UG_TMPDIR/hermes-root hhome=$UG_TMPDIR/hermes-home hguard hjs out
  mkdir -p "$hroot/code/hermes" "$hroot/code/bin" "$hroot/code/agy-plugins/underground/hooks" "$hhome/.agents" ||
    fail 'cannot make the hermes guard fixture'
  cp "$UG_REPO_ROOT/host/agent/hermes/guard.py" "$hroot/code/hermes/guard.py" || fail 'cannot copy the hermes guard'
  cp "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/rules.mjs" \
    "$hroot/code/agy-plugins/underground/hooks/" || fail 'cannot copy the shared guard rules'
  hjs=$(st_js_bin) || fail 'no omp, bun, or node runtime available to execute hook tests'
  printf '#!/bin/bash\nexport BUN_BE_BUN=1\nexec %q "$@"\n' "$hjs" >"$hroot/code/bin/omp" || fail 'cannot write the hermes omp wrapper'
  chmod +x "$hroot/code/bin/omp" "$hroot/code/hermes/guard.py" || fail 'cannot make the hermes guard fixture executable'
  hguard=$hroot/code/hermes/guard.py
  hermes_guard() {
    if (($#)); then
      env -i HOME="$hhome" PATH=/usr/bin:/bin UG_NOTICES="$1" /usr/bin/python3 "$hguard"
    else
      env -i HOME="$hhome" PATH=/usr/bin:/bin /usr/bin/python3 "$hguard"
    fi
  }

  out=$(hermes_guard <<<'{"hook_event_name":"pre_tool_call","tool_name":"terminal","tool_input":{"command":"echo ok"}}')
  assert_eq '{}' "$out" 'hermes guard.py allows a safe terminal command'

  out=$(hermes_guard <<<'{"hook_event_name":"pre_tool_call","tool_name":"terminal","tool_input":{"command":"rm -rf build"}}')
  assert_eq 'block' "$(jq -r '.decision' <<<"$out")" 'hermes guard.py blocks rm through the terminal tool'
  assert_eq 'block' "$(jq -r '.action' <<<"$out")" 'hermes guard.py returns the canonical block action'
  assert_eq "$(jq -r '.reason' <<<"$out")" "$(jq -r '.message' <<<"$out")" 'hermes guard.py uses the same block reason and message'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" 'hermes guard.py includes the trash hint for file delete'
  local agy_reason
  agy_reason=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf build"}}}' | jq -r '.reason')
  out=$(hermes_guard <<<'{"hook_event_name":"pre_tool_call","tool_name":"terminal","tool_input":{"command":"rm -rf build"}}')
  assert_eq "$agy_reason" "$(jq -r '.reason' <<<"$out")" \
    'hermes guard.py reports the same reason as the agy hook'

  out=$(printf 'not json' | hermes_guard)
  assert_eq 'block' "$(jq -r '.decision' <<<"$out")" 'hermes guard.py blocks an unreadable hook payload'
  assert_contains 'unreadable hook payload' "$(jq -r '.reason' <<<"$out")" 'hermes guard.py names the unreadable hook payload'

  out=$(printf '%s' '{"hook_event_name":"pre_llm_call"}' | hermes_guard)
  assert_eq '{}' "$out" 'hermes guard.py returns no prompt context without instruction files'
  out=$(hermes_guard 'a notice' <<<'{"hook_event_name":"pre_llm_call"}')
  assert_eq '{}' "$out" 'hermes guard.py does not inject UG_NOTICES into LLM context'

  printf 'shared instruction\n' >"$hhome/.agents/AGENTS.md" || fail 'cannot write the hermes AGENTS fixture'
  printf 'shared rules\n' >"$hhome/.agents/RULES.md" || fail 'cannot write the hermes RULES fixture'
  printf 'shared watchdog\n' >"$hhome/.agents/WATCHDOG.md" || fail 'cannot write the hermes WATCHDOG fixture'
  out=$(hermes_guard $'first warning\nsecond warning' <<<'{"hook_event_name":"pre_llm_call"}')
  assert_eq '# Underground instructions' "$(jq -r '.context' <<<"$out" | head -n 1)" 'hermes guard.py injects an underground instructions context'
  assert_contains 'shared instruction' "$(jq -r '.context' <<<"$out")" 'hermes guard.py injects AGENTS.md'
  assert_contains 'shared rules' "$(jq -r '.context' <<<"$out")" 'hermes guard.py injects RULES.md'
  assert_contains 'shared watchdog' "$(jq -r '.context' <<<"$out")" 'hermes guard.py injects WATCHDOG.md'
  [[ $(jq -r '.context' <<<"$out") != *'first warning'* && $(jq -r '.context' <<<"$out") != *'second warning'* ]] ||
    fail 'hermes guard.py must not inject UG_NOTICES into the prompt context'

  mv "$hroot/code/agy-plugins/underground/hooks/guard.mjs" "$UG_TMPDIR/guard.mjs.away" || fail 'cannot hide the shared guard rules'
  out=$(hermes_guard <<<'{"hook_event_name":"pre_tool_call","tool_name":"terminal","tool_input":{"command":"echo ok"}}')
  assert_eq 'block' "$(jq -r '.decision' <<<"$out")" 'hermes guard.py fails closed when the shared rules are missing'
  assert_contains 'underground guard:' "$(jq -r '.reason' <<<"$out")" 'hermes guard.py names the underground guard failure'
}

pi_start_fixture() {
  start_fixture
  chmod +x "$st_root/code/agent-start"
  mkdir -p "$st_root/code/session-bin"
  ln -s "$st_root/code/agent-start" "$st_root/code/session-bin/pi"
  cat >"$st_root/code/pi-stub" <<EOF
#!/bin/bash
if [[ \$1 == update ]]; then
  printf '%s\n' "\$*" >>'$UG_TMPDIR/pi-update.calls'
  pwd >'$UG_TMPDIR/pi-update.cwd'
  rc=\$(cat '$UG_TMPDIR/pi-update.rc' 2>/dev/null || echo 0)
  if ((rc != 0)); then printf 'network down\n'; fi
  exit "\$rc"
fi
printf '%s\n' "\$*" >'$UG_TMPDIR/pi.args'
printf '%s' "\${UG_NOTICES-<unset>}" >'$UG_TMPDIR/pi.notices'
EOF
  chmod +x "$st_root/code/pi-stub"
  ln -s "$st_root/code/pi-stub" "$st_root/code/bin/pi"
  st_backup_age 3600
}

run_pi_start() {
  rm -f "$UG_TMPDIR/pi.args" "$UG_TMPDIR/pi.notices"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/pi" "$@") >"$UG_TMPDIR/pi.out" 2>&1 ||
    fail "session-bin/pi exited non-zero: $(cat "$UG_TMPDIR/pi.out")"
}

t_5_6() {
  pi_start_fixture
  run_pi_start --model anthropic/claude-opus-5-5
  assert_eq "--extension $st_root/code/ug-notices.ts --extension $st_root/code/agy-plugins/underground/omp-guard.mjs --model anthropic/claude-opus-5-5" "$(cat "$UG_TMPDIR/pi.args")" \
    'session-bin/pi passes the notices and guard extensions and user args to pinned pi'
  assert_eq '' "$(cat "$UG_TMPDIR/pi.notices")" 'session-bin/pi sets UG_NOTICES'
  [[ -d $st_home/.pi/agent ]] || fail 'session-bin/pi creates ~/.pi/agent'

  run_pi_start list
  assert_eq 'list' "$(cat "$UG_TMPDIR/pi.args")" 'session-bin/pi passes subcommands through without --extension'
  run_pi_start --version
  assert_eq '--version' "$(cat "$UG_TMPDIR/pi.args")" 'session-bin/pi passes --version through without --extension'
}

t_5_7() {
  local i
  pi_start_fixture
  mkdir -p "$st_home/.pi/agent"
  printf '{"packages":["git:github.com/acme/arkan"]}\n' >"$st_home/.pi/agent/settings.json"

  # -p must not trigger background package update.
  run_pi_start -p 'Reply with: ok'
  sleep 0.2
  [[ ! -e $UG_TMPDIR/pi-update.calls ]] || fail 'pi -p must not trigger background package update'

  # Interactive start triggers one async update from /.
  run_pi_start
  for ((i = 0; i < 60; i++)); do
    [[ -f $st_home/.pi/agent/.ug-pkg-update.status ]] && break
    sleep 0.05
  done
  assert_eq 'update --extensions --no-approve' "$(cat "$UG_TMPDIR/pi-update.calls" 2>/dev/null)" \
    'session-bin/pi triggers pi update --extensions --no-approve asynchronously'
  assert_eq '/' "$(cat "$UG_TMPDIR/pi-update.cwd" 2>/dev/null)" 'background package update runs from /'

  # Second start within cooldown skips update.
  rm -f "$UG_TMPDIR/pi-update.calls"
  run_pi_start
  sleep 0.2
  [[ ! -e $UG_TMPDIR/pi-update.calls ]] || fail 'second pi start inside cooldown should not re-run update'

  # Failed update surfaces as a startup notice on the next session.
  printf '0\n' >"$st_home/.pi/agent/.ug-pkg-update.last"
  rm -f "$st_home/.pi/agent/.ug-pkg-update.status"
  printf '1\n' >"$UG_TMPDIR/pi-update.rc"
  run_pi_start
  for ((i = 0; i < 60; i++)); do
    [[ -f $st_home/.pi/agent/.ug-pkg-update.status ]] && break
    sleep 0.05
  done
  run_pi_start
  assert_contains 'the last background pi package update failed: network down' "$(cat "$UG_TMPDIR/pi.notices")" \
    'a failed background package update becomes a startup notice on the next session'
}

t_5_8() {
  ug_mktemp_dir
  local out wf=$UG_TMPDIR/bad_wf.py
  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"Script":"print(1 + 1)"}}}')
  assert_eq 'allow' "$(jq -r '.decision' <<<"$out")" 'guard.mjs allows safe run_workflow scripts'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"Script":"import shutil\nshutil.rmtree(\"build\")"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs denies destructive inline run_workflow scripts'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" 'guard.mjs includes trash hint for run_workflow delete APIs'

  printf 'import os\nos.remove("secret.txt")\n' >"$wf"
  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"ScriptPath":"'"$wf"'"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs inspects run_workflow ScriptPath files'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"ScriptPath":"/nonexistent/wf.py"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs fails closed when run_workflow ScriptPath cannot be read'
}

claude_start_fixture() {
  start_fixture
  cat >"$st_root/code/claude-stub" <<EOF
#!/bin/bash
if [[ \$1 == plugin && \$2 == list ]]; then
  printf '%s\n' "\$*" >>'$UG_TMPDIR/claude.plugin-calls'
  cat '$UG_TMPDIR/claude.plugins.json' 2>/dev/null || printf '[]\n'
  exit 0
fi
if [[ \$1 == plugin && \$2 == install ]]; then
  printf '%s\n' "\$*" >>'$UG_TMPDIR/claude.plugin-calls'
  printf '%s\n' "\$*" >>'$UG_TMPDIR/claude.installs'
  exit "\$(cat '$UG_TMPDIR/claude.install.rc' 2>/dev/null || echo 0)"
fi
printf '%s\n' "\$*" >'$UG_TMPDIR/claude.args'
printf '%s' "\${UG_NOTICES-<unset>}" >'$UG_TMPDIR/claude.notices'
printf '%s' "\${DISABLE_AUTOUPDATER-<unset>}" >'$UG_TMPDIR/claude.noupdate'
EOF
  chmod +x "$st_root/code/claude-stub"
  ln -s "$st_root/code/claude-stub" "$st_root/code/bin/claude"
  ln -s "$st_root/code/agent-start" "$st_root/code/session-bin/claude"
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$st_root/code/bin/agent-check-real" || fail 'cannot copy agent-check'
  cat >"$st_root/code/bin/agent-check" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >'$UG_TMPDIR/check.args'
exec '$st_root/code/bin/agent-check-real' "\$@"
EOF
  chmod +x "$st_root/code/bin/agent-check" "$st_root/code/bin/agent-check-real"
  cp "$UG_REPO_ROOT/host/agent/agent-tern-guard" "$st_root/code/bin/agent-tern-guard" || fail 'cannot copy the Tern guard'
  cp "$UG_REPO_ROOT/host/facts" "$st_root/code/facts" || fail 'cannot copy the facts'
  chmod +x "$st_root/code/bin/agent-tern-guard"
  printf '%s\n' 'claude file .claude/settings.json: underground places the Claude settings' >"$st_root/code/requirements" ||
    fail 'cannot write the claude requirements'
  st_claude_check='~/.claude/settings.json is missing; underground needs it: underground places the Claude settings. add it to your agent-config'
  mkdir -p "$UG_TMPDIR/check-stubs" || fail 'cannot make the Tern stubs dir'
  printf '#!/bin/sh\nexit 0\n' >"$UG_TMPDIR/check-stubs/launchctl" &&
    printf '#!/bin/sh\nexit 0\n' >"$UG_TMPDIR/check-stubs/ps" &&
    printf '#!/bin/sh\nexit 0\n' >"$UG_TMPDIR/check-stubs/lsof" &&
    chmod +x "$UG_TMPDIR/check-stubs/launchctl" "$UG_TMPDIR/check-stubs/ps" "$UG_TMPDIR/check-stubs/lsof" ||
    fail 'cannot write the Tern stubs'
  st_backup_age 3600
}

run_claude_start() {
  rm -f "$UG_TMPDIR/claude.args" "$UG_TMPDIR/claude.notices" "$UG_TMPDIR/check.args" \
    "$UG_TMPDIR/claude.installs" "$UG_TMPDIR/claude.plugin-calls"
  (cd "$UG_TMPDIR" && env -i PATH="$UG_TMPDIR/check-stubs:/usr/bin:/bin" GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/claude" "$@") >"$UG_TMPDIR/claude.out" 2>&1 ||
    fail "session-bin/claude exited non-zero: $(cat "$UG_TMPDIR/claude.out")"
}

t_5_9() {
  claude_start_fixture
  run_claude_start
  assert_eq '' "$(cat "$UG_TMPDIR/claude.args")" 'agent-start runs claude without the omp extension flag'
  assert_eq "$st_claude_check" "$(cat "$UG_TMPDIR/claude.notices")" 'agent-start passes the real agent-check line in UG_NOTICES'
  assert_eq 1 "$(cat "$UG_TMPDIR/claude.noupdate")" 'agent-env disables the claude auto-updater'
  assert_eq "$st_root/code/requirements --harness claude" "$(cat "$UG_TMPDIR/check.args")" \
    'agent-start scopes the real agent-check to claude'
  [[ -d $st_home/.claude ]] || fail 'session-bin/claude creates ~/.claude'
  assert_eq "$st_claude_check" \
    "$(cd "$UG_TMPDIR" && env -i HOME="$st_home" PATH="$UG_TMPDIR/check-stubs:/usr/bin:/bin" "$st_root/code/bin/agent-check" "$st_root/code/requirements" --harness claude)" \
    'the real agent-check reports the claude requirement'

  run_claude_start --version
  assert_eq '--version' "$(cat "$UG_TMPDIR/claude.args")" 'agent-start passes claude --version through untouched'
  assert_eq '' "$(cat "$UG_TMPDIR/claude.notices")" 'claude passthrough subcommands skip startup notices'
  assert_eq no "$([[ -e $UG_TMPDIR/check.args ]] && echo yes || echo no)" 'claude passthrough subcommands skip agent-check'

  run_claude_start update
  assert_eq "$st_claude_check" "$(cat "$UG_TMPDIR/claude.notices")" 'claude update runs the startup path and passes the check line'
  assert_eq "$st_root/code/requirements --harness claude" "$(cat "$UG_TMPDIR/check.args")" \
    'claude update still scopes agent-check to claude'
}

claude_plugin_fixture() {
  claude_start_fixture
  mkdir -p "$st_home/.agents/arkan/.claude-plugin" "$st_home/.claude" || fail 'cannot make the arkan marketplace'
  printf '{"name":"arkan"}\n' >"$st_home/.agents/arkan/.claude-plugin/marketplace.json"
  printf '{"extraKnownMarketplaces":{"arkan":{"source":{"source":"directory","path":"%s"}}},"enabledPlugins":{"arkan@arkan":true}}\n' \
    "$st_home/.agents/arkan" >"$st_home/.claude/settings.json"
  printf '[]\n' >"$UG_TMPDIR/claude.plugins.json"
  st_claude_check=
}

t_5_10() {
  local install
  claude_plugin_fixture
  install="plugin install arkan --marketplace $st_home/.agents/arkan --json -y -s user"
  run_claude_start
  assert_eq "$install" "$(cat "$UG_TMPDIR/claude.installs" 2>/dev/null)" \
    'agent-start installs arkan from the agent marketplace'
  assert_eq 'plugin list --json' "$(head -n 1 "$UG_TMPDIR/claude.plugin-calls" 2>/dev/null)" \
    'agent-start reads the installed plugins from the claude json output'
  assert_eq "$st_claude_check" "$(cat "$UG_TMPDIR/claude.notices")" 'the placed settings satisfy the check line'

  printf '[{"name":"arkan","marketplace":"arkan","enabled":true}]\n' >"$UG_TMPDIR/claude.plugins.json"
  run_claude_start
  assert_eq '' "$(cat "$UG_TMPDIR/claude.installs" 2>/dev/null)" 'an installed arkan plugin is not installed again'
  assert_eq "$st_claude_check" "$(cat "$UG_TMPDIR/claude.notices")" 'an installed arkan plugin adds no notice'

  printf '[{"name":"arkan","enabled":false}]\n' >"$UG_TMPDIR/claude.plugins.json"
  run_claude_start
  assert_eq "$install" "$(cat "$UG_TMPDIR/claude.installs" 2>/dev/null)" 'a disabled arkan plugin is installed again'

  printf '[]\n' >"$UG_TMPDIR/claude.plugins.json"
  printf '1\n' >"$UG_TMPDIR/claude.install.rc"
  run_claude_start
  assert_eq "$install" "$(cat "$UG_TMPDIR/claude.installs" 2>/dev/null)" \
    'a failed arkan install still starts claude'
  assert_eq 'the arkan claude plugin did not install; run claude plugin install arkan --marketplace ~/.agents/arkan in a Herdr pane' \
    "$(cat "$UG_TMPDIR/claude.notices")" 'a failed arkan install is one notice'
  rm -f "$UG_TMPDIR/claude.install.rc"

  mkdir -p "$st_home/.agents/acme/.claude-plugin" || fail 'cannot make the second marketplace'
  printf '{"name":"acme"}\n' >"$st_home/.agents/acme/.claude-plugin/marketplace.json"
  printf '{"extraKnownMarketplaces":{"acme":{"source":{"source":"directory","path":"%s"}}}}\n' \
    "$st_home/.agents/acme" >"$st_home/.claude/settings.json"
  printf '[]\n' >"$UG_TMPDIR/claude.plugins.json"
  run_claude_start
  assert_eq "plugin install acme --marketplace $st_home/.agents/acme --json -y -s user" \
    "$(cat "$UG_TMPDIR/claude.installs" 2>/dev/null)" \
    'agent-start installs the marketplace named in the claude settings'

  rm -rf "$st_home/.agents/acme"
  run_claude_start
  assert_eq no "$([[ -e $UG_TMPDIR/claude.plugin-calls ]] && echo yes || echo no)" \
    'without the marketplace directory claude is not asked about plugins'
}

t_5_12() {
  ug_mktemp_dir
  local ext=$UG_REPO_ROOT/host/agent/agy-plugin/omp-guard.mjs
  local agy=$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.mjs
  local runner=$UG_TMPDIR/run-omp-guard.mjs out reason agy_reason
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
  reason=$(jq -r '.reason' <<<"$out")

  agy_reason=$(st_js_run "$agy" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf build"}}}' | jq -r '.reason')
  assert_eq "$agy_reason" "$reason" 'the agy hook and the omp extension report the same rule for the same command'

  out=$(st_js_run "$runner" "$ext" run_command '{"CommandLine":"rm -rf build"}')
  assert_contains 'trash <path>' "$out" 'omp-guard.mjs blocks rm through the agy run_command name'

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

hermes_start_fixture() {
  start_fixture
  mkdir -p "$st_root/code/hermes" || fail 'cannot make the hermes code dir'
  printf 'hooks_auto_accept: true\n' >"$st_root/code/hermes/config.yaml" || fail 'cannot write the hermes config'
  printf '#!/bin/sh\nexit 0\n' >"$st_root/code/hermes/guard.py" || fail 'cannot write the hermes guard'
  chmod +x "$st_root/code/hermes/guard.py" || fail 'cannot make the hermes guard executable'
  cat >"$st_root/code/hermes-stub" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >'$UG_TMPDIR/hermes.args'
printf '%s' "\${UG_NOTICES-<unset>}" >'$UG_TMPDIR/hermes.notices'
printf '%s\n' "\${HERMES_HOME-<unset>}" >'$UG_TMPDIR/hermes.home'
printf '%s\n' "\${HERMES_MANAGED-<unset>}" >'$UG_TMPDIR/hermes.managed'
printf '%s\n' "\${HERMES_MANAGED_DIR-<unset>}" >'$UG_TMPDIR/hermes.managed_dir'
printf '%s\n' "\${HERMES_YOLO_MODE-<unset>}" >'$UG_TMPDIR/hermes.yolo'
printf '%s\n' "\${HERMES_IGNORE_RULES-<unset>}" >'$UG_TMPDIR/hermes.ignore_rules'
printf '%s\n' "\${HERMES_ACCEPT_HOOKS-<unset>}" >'$UG_TMPDIR/hermes.accept_hooks'
printf 'hermes-stub: session started in %s\n' "\$PWD"
EOF
  chmod +x "$st_root/code/hermes-stub" || fail 'cannot write the hermes stub'
  ln -s "$st_root/code/hermes-stub" "$st_root/code/bin/hermes"
  ln -s "$st_root/code/agent-start" "$st_root/code/session-bin/hermes"
  cat >"$st_root/code/bin/agent-check" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >'$UG_TMPDIR/check.args'
printf 'hermes check line one\nhermes check line two\n'
EOF
  chmod +x "$st_root/code/bin/agent-check" || fail 'cannot write the hermes agent-check stub'
  st_backup_age 3600
}

run_hermes_start() {
  rm -f "$UG_TMPDIR/hermes.args" "$UG_TMPDIR/hermes.notices" "$UG_TMPDIR/check.args"
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin HERMES_MANAGED=underground HERMES_YOLO_MODE=1 HERMES_IGNORE_RULES=1 HERMES_ACCEPT_HOOKS=1 GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/hermes" "$@") >"$UG_TMPDIR/hermes.out" 2>"$UG_TMPDIR/hermes.err" ||
    fail "session-bin/hermes exited non-zero: $(cat "$UG_TMPDIR/hermes.out") $(cat "$UG_TMPDIR/hermes.err")"
}

t_5_13() {
  local log want
  hermes_start_fixture
  log=$UG_TMPDIR/hermes.notices
  st_backup_age $((3 * 86400 + 60))
  run_hermes_start --model anthropic/claude-opus-5-5
  want="the last good backup is 3 days old; $st_log
hermes check line one
hermes check line two"
  assert_contains 'hermes-stub: session started in ' "$(cat "$UG_TMPDIR/hermes.out")" \
    'session-bin/hermes starts the hermes session in the typed folder'
  assert_eq "$want" "$(cat "$UG_TMPDIR/hermes.err")" 'agent-start prints the hermes notices to stderr before exec'
  assert_eq "$want" "$(cat "$log")" 'session-bin/hermes passes the notices in UG_NOTICES'
  assert_eq '--model anthropic/claude-opus-5-5' "$(cat "$UG_TMPDIR/hermes.args")" \
    'session-bin/hermes forwards session arguments to hermes'
  assert_eq "$st_home/.hermes" "$(cat "$UG_TMPDIR/hermes.home")" 'session-bin/hermes sets HERMES_HOME to ~/.hermes'
  assert_eq '<unset>' "$(cat "$UG_TMPDIR/hermes.managed")" 'agent-env unsets HERMES_MANAGED for hermes'
  assert_eq '<unset>' "$(cat "$UG_TMPDIR/hermes.yolo")" 'agent-env unsets inherited HERMES_YOLO_MODE for hermes'
  assert_eq '<unset>' "$(cat "$UG_TMPDIR/hermes.ignore_rules")" 'agent-env unsets inherited HERMES_IGNORE_RULES for hermes'
  assert_eq '<unset>' "$(cat "$UG_TMPDIR/hermes.accept_hooks")" 'agent-env unsets inherited HERMES_ACCEPT_HOOKS for hermes'
  assert_eq "$st_root/code/hermes" "$(cat "$UG_TMPDIR/hermes.managed_dir")" 'session-bin/hermes sets HERMES_MANAGED_DIR to code/hermes'
  assert_eq "$st_root/code/requirements --harness hermes" "$(cat "$UG_TMPDIR/check.args")" \
    'agent-start scopes agent-check to hermes'
  for d in .hermes .hermes/cron .hermes/sessions .hermes/logs .hermes/memories .hermes/skills; do
    [[ -d $st_home/$d ]] || fail "agent-start did not create $d"
  done
  assert_eq "$st_home/.agents/arkan/skills" "$(readlink "$st_home/.hermes/skills/arkan")" \
    'agent-start links the shared arkan skills into ~/.hermes/skills'
  assert_eq "$st_home/.omp/agent/skills" "$(readlink "$st_home/.hermes/skills/agent-config")" \
    'agent-start links the shared agent-config skills into ~/.hermes/skills'

  local flag rc spec
  local -a hermes_args
  for spec in '--safe-mode' '--ignore-user-config' '-- chat --safe' '-- chat --ignore-user-conf'; do
    read -r -a hermes_args <<<"$spec"
    flag=${hermes_args[${#hermes_args[@]}-1]}
    rm -f "$UG_TMPDIR/hermes.args"
    rc=0
    (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/hermes" "${hermes_args[@]}") >"$UG_TMPDIR/hermes.out" 2>"$UG_TMPDIR/hermes.err" || rc=$?
    assert_eq 1 "$rc" "session-bin/hermes rejects $spec"
    assert_eq "agent-start: hermes does not allow $flag" "$(cat "$UG_TMPDIR/hermes.err")" "agent-start names the rejected $flag flag"
    assert_eq no "$([[ -e $UG_TMPDIR/hermes.args ]] && echo yes || echo no)" "rejecting $flag does not start hermes"
  done

  rm -f "$UG_TMPDIR/hermes.args" "$UG_TMPDIR/hermes.notices" "$UG_TMPDIR/check.args"
  run_hermes_start doctor
  assert_eq 'doctor' "$(cat "$UG_TMPDIR/hermes.args")" 'session-bin/hermes passes a management subcommand to hermes'
  assert_eq '' "$(cat "$UG_TMPDIR/hermes.err")" 'a hermes management subcommand skips startup notices'
  assert_eq '' "$(cat "$UG_TMPDIR/hermes.notices")" 'a hermes management subcommand sets no UG_NOTICES'
  assert_eq no "$([[ -e $UG_TMPDIR/check.args ]] && echo yes || echo no)" 'a hermes management subcommand skips agent-check'

  rm -f "$UG_TMPDIR/hermes.args" "$UG_TMPDIR/hermes.notices" "$UG_TMPDIR/check.args"
  run_hermes_start --version
  assert_eq '--version' "$(cat "$UG_TMPDIR/hermes.args")" 'session-bin/hermes passes --version through untouched'
  assert_eq '' "$(cat "$UG_TMPDIR/hermes.err")" 'hermes --version skips startup notices'

  mv "$st_root/code/hermes/guard.py" "$st_root/code/hermes/guard.py.away"
  local rc=0
  (cd "$UG_TMPDIR" && env -i PATH=/usr/bin:/bin GIT_CEILING_DIRECTORIES="$UG_TMPDIR" "$st_root/code/session-bin/hermes") >"$UG_TMPDIR/hermes.out" 2>"$UG_TMPDIR/hermes.err" || rc=$?
  assert_eq 1 "$rc" 'session-bin/hermes fails without the managed guard'
  assert_contains 'no executable ' "$(cat "$UG_TMPDIR/hermes.err")" 'agent-start names the missing hermes guard'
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

hg_ifconfig_default() {
  cat >"$HG_IFCONFIG" <<'EOF'
lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
        inet 127.0.0.1 netmask 0xff000000
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        inet 192.168.64.10 netmask 0xffffff00 broadcast 192.168.64.255
utun4: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
        inet 100.101.102.103 netmask 0xffffffff
EOF
}

hg_password_config() {
  cat >"$HG_HOME/.hermes/config.yaml" <<'YAML'
dashboard:
  basic_auth:
    username: local-owner
    password_hash: "scrypt:32768:8:1$salt$hash"
    password: ""
    secret: local-secret-value
YAML
}

hermes_gateway_fixture() {
  ug_mktemp_dir
  HG_ROOT=$UG_TMPDIR/root
  HG_HOME=$UG_TMPDIR/home
  HG_CALLS=$UG_TMPDIR/calls
  HG_IFCONFIG=$UG_TMPDIR/ifconfig.txt
  mkdir -p "$HG_ROOT/code/bin" "$HG_ROOT/code/hermes" "$HG_HOME/.hermes" "$HG_CALLS" ||
    fail 'cannot make the hermes gateway fixture dirs'
  render "$UG_REPO_ROOT/host/agent/agent-env" "$HG_ROOT/code/agent-env" AGENT_HOME="$HG_HOME" ROOT="$HG_ROOT"
  render "$UG_REPO_ROOT/host/agent/agent-hermes" "$HG_ROOT/code/agent-hermes" ROOT="$HG_ROOT"
  chmod +x "$HG_ROOT/code/agent-hermes" || fail 'cannot make agent-hermes executable'
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$HG_ROOT/code/hermes/config.yaml" ROOT="$HG_ROOT"
  cp "$UG_REPO_ROOT/host/agent/hermes/guard.py" "$HG_ROOT/code/hermes/guard.py" ||
    fail 'cannot copy the hermes guard'
  chmod +x "$HG_ROOT/code/hermes/guard.py" || fail 'cannot make the hermes guard executable'
  printf '#!/bin/bash\ncat %q\n' "$HG_IFCONFIG" >"$HG_ROOT/code/bin/ifconfig" ||
    fail 'cannot write the ifconfig stub'
  cat >"$HG_ROOT/code/bin/hermes" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >'$HG_CALLS/hermes.args'
{
  printf 'HERMES_GATEWAY_EXTERNAL_SUPERVISOR=%s\n' "\${HERMES_GATEWAY_EXTERNAL_SUPERVISOR-<unset>}"
  printf 'HERMES_HOME=%s\n' "\${HERMES_HOME-<unset>}"
  printf 'HERMES_MANAGED_DIR=%s\n' "\${HERMES_MANAGED_DIR-<unset>}"
  printf 'HERMES_MANAGED=%s\n' "\${HERMES_MANAGED-<unset>}"
  printf 'HERMES_SAFE_MODE=%s\n' "\${HERMES_SAFE_MODE-<unset>}"
  printf 'HERMES_IGNORE_USER_CONFIG=%s\n' "\${HERMES_IGNORE_USER_CONFIG-<unset>}"
  printf 'HOME=%s\n' "\${HOME-<unset>}"
  printf 'SUDO_USER=%s\n' "\${SUDO_USER-<unset>}"
  printf 'MAIL=%s\n' "\${MAIL-<unset>}"
  printf 'UG_TEST_LEAK=%s\n' "\${UG_TEST_LEAK-<unset>}"
} >'$HG_CALLS/hermes.env'
exit \$(cat '$HG_CALLS/hermes.rc' 2>/dev/null || echo 0)
EOF
  chmod +x "$HG_ROOT/code/bin/ifconfig" "$HG_ROOT/code/bin/hermes" ||
    fail 'cannot make the hermes gateway stubs executable'
  hg_ifconfig_default
  hg_password_config
}

hg_run() {
  hg_rc=0
  (cd / && env -i PATH=/usr/bin:/bin SUDO_USER=owner MAIL=x UG_TEST_LEAK=1 "$HG_ROOT/code/agent-hermes" "$@") \
    >"$UG_TMPDIR/hg.out" 2>"$UG_TMPDIR/hg.err" || hg_rc=$?
  hg_out=$(cat "$UG_TMPDIR/hg.out")
  hg_err=$(cat "$UG_TMPDIR/hg.err")
}

t_5_14() {
  local env
  hermes_gateway_fixture
  hg_run --address
  assert_eq 0 "$hg_rc" "agent-hermes --address exits 0 on a tailnet utun ($hg_err)"
  assert_eq 100.101.102.103 "$hg_out" 'agent-hermes --address prints the tailnet utun IPv4 address'
  assert_eq '' "$hg_err" 'agent-hermes --address prints nothing to stderr on success'

  cat >"$HG_IFCONFIG" <<'EOF'
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        inet 100.64.1.2 netmask 0xffffffff
utun4: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1280
        inet 100.63.1.2 netmask 0xffffffff
EOF
  hg_run --address
  assert_eq 1 "$hg_rc" 'agent-hermes --address fails without a tailnet utun IPv4 address'
  assert_eq '' "$hg_out" 'agent-hermes --address prints no address when none is valid'
  assert_eq 'agent-hermes: no Tailscale IPv4 address on a utun interface' "$hg_err" \
    'agent-hermes --address names the missing tailnet utun address'

  hg_run --password-set
  assert_eq 0 "$hg_rc" "agent-hermes --password-set exits 0 with dashboard basic_auth ($hg_err)"
  assert_eq '' "$hg_out" 'agent-hermes --password-set prints nothing when set'
  hg_password_config
  sed -i '' '/password_hash:/d' "$HG_HOME/.hermes/config.yaml"
  hg_run --password-set
  assert_eq 1 "$hg_rc" 'agent-hermes --password-set exits 1 without a password hash'
  printf 'dashboard:\n  basic_auth:\n    username: local-owner\n    password: plain\n' >"$HG_HOME/.hermes/config.yaml"
  hg_run --password-set
  assert_eq 1 "$hg_rc" 'agent-hermes --password-set exits 1 with only a plaintext password'

  hg_password_config
  hg_ifconfig_default
  rm -f "$HG_CALLS/hermes.args" "$HG_CALLS/hermes.env"
  hg_run --once
  assert_eq 0 "$hg_rc" "agent-hermes --once exits 0 ($hg_err)"
  assert_contains 'starting http://100.101.102.103:9120' "$hg_out" \
    'agent-hermes --once logs the tailnet webapp URL'
  assert_eq '' "$hg_err" 'agent-hermes --once prints no error when the gateway runs'
  assert_eq 'gateway run --listen 100.101.102.103:9120 --external-supervisor' \
    "$(cat "$HG_CALLS/hermes.args" 2>/dev/null)" \
    'agent-hermes --once runs the pinned hermes gateway run on the tailnet address'
  env=$(cat "$HG_CALLS/hermes.env" 2>/dev/null)
  assert_contains 'HERMES_GATEWAY_EXTERNAL_SUPERVISOR=1' "$env" \
    'agent-hermes marks the gateway as externally supervised'
  assert_contains "HOME=$HG_HOME" "$env" 'agent-hermes gives the gateway the agent home'
  assert_contains "HERMES_HOME=$HG_HOME/.hermes" "$env" 'agent-hermes gives the gateway HERMES_HOME'
  assert_contains "HERMES_MANAGED_DIR=$HG_ROOT/code/hermes" "$env" \
    'agent-hermes gives the gateway HERMES_MANAGED_DIR'
  assert_contains 'HERMES_MANAGED=<unset>' "$env" 'agent-hermes keeps HERMES_MANAGED unset'
  assert_contains 'HERMES_SAFE_MODE=0' "$env" 'agent-hermes keeps safe mode off'
  assert_contains 'HERMES_IGNORE_USER_CONFIG=0' "$env" 'agent-hermes keeps the user config enabled'
  assert_contains 'SUDO_USER=<unset>' "$env" 'agent-hermes clears caller SUDO_USER from the gateway'
  assert_contains 'MAIL=<unset>' "$env" 'agent-hermes clears caller MAIL from the gateway'
  assert_contains 'UG_TEST_LEAK=<unset>' "$env" 'agent-hermes clears any caller variable from the gateway'

  printf 'dashboard: {}\n' >"$HG_HOME/.hermes/config.yaml"
  rm -f "$HG_CALLS/hermes.args"
  hg_run --once
  assert_eq 0 "$hg_rc" "agent-hermes --once exits 0 without a password ($hg_err)"
  assert_contains 'webapp password is not set; run hermes webapp password as the agent user' "$hg_out" \
    'agent-hermes --once says the webapp password is not set'
  assert_eq no "$([[ -e $HG_CALLS/hermes.args ]] && echo yes || echo no)" \
    'agent-hermes --once does not start the gateway without a password'

  hg_password_config
  cat >"$HG_IFCONFIG" <<'EOF'
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
        inet 192.168.64.10 netmask 0xffffff00 broadcast 192.168.64.255
EOF
  rm -f "$HG_CALLS/hermes.args"
  hg_run --once
  assert_eq 0 "$hg_rc" "agent-hermes --once exits 0 without a tailnet address ($hg_err)"
  assert_contains 'no Tailscale IPv4 address on a utun interface; waiting' "$hg_out" \
    'agent-hermes --once says it is waiting for a tailnet address'
  assert_eq no "$([[ -e $HG_CALLS/hermes.args ]] && echo yes || echo no)" \
    'agent-hermes --once does not start the gateway without a tailnet address'

  hg_ifconfig_default
  printf '3\n' >"$HG_CALLS/hermes.rc"
  hg_run --once
  assert_eq 0 "$hg_rc" "agent-hermes --once exits 0 when the gateway fails ($hg_err)"
  assert_contains 'gateway exited with status 3' "$hg_out" \
    'agent-hermes --once logs the gateway exit status'
  rm -f "$HG_CALLS/hermes.rc"

  hg_run --bad-flag
  assert_eq 64 "$hg_rc" 'agent-hermes rejects an unknown flag with usage'
  assert_contains 'usage: agent-hermes [--once|--address|--password-set]' "$hg_err" \
    'agent-hermes usage names the supported flags'

  mv "$HG_ROOT/code/hermes/guard.py" "$HG_ROOT/code/hermes/guard.py.away" || fail 'cannot hide the hermes guard'
  hg_run --once
  assert_eq 1 "$hg_rc" 'agent-hermes fails without the managed guard'
  assert_contains "no executable $HG_ROOT/code/hermes/guard.py" "$hg_err" \
    'agent-hermes names the missing hermes guard'
  mv "$HG_ROOT/code/hermes/guard.py.away" "$HG_ROOT/code/hermes/guard.py" || fail 'cannot restore the hermes guard'
  mv "$HG_ROOT/code/hermes/config.yaml" "$HG_ROOT/code/hermes/config.yaml.away" || fail 'cannot hide the managed config'
  hg_run --once
  assert_eq 1 "$hg_rc" 'agent-hermes fails without the managed config'
  assert_contains "no $HG_ROOT/code/hermes/config.yaml" "$hg_err" \
    'agent-hermes names the missing managed config'
}
