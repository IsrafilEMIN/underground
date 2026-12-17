# shellcheck shell=bash

start_fixture() {
  ug_mktemp_dir
  st_home=$UG_TMPDIR/home
  st_root=$UG_TMPDIR/root
  st_log='read ~/.local/share/underground/backup/backup.log in the owner account'
  mkdir -p "$st_home" "$st_root/code/bin" "$st_root/code/session-bin" "$st_root/status" "$st_root/code/guard" || fail 'cannot make the fixture dirs'
  : >"$st_root/code/ug-notices.ts"
  : >"$st_root/code/guard/omp-guard.mjs"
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
  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"echo ok"}}}')
  assert_eq 'allow' "$(jq -r '.decision' <<<"$out")" 'guard.mjs delegates safe commands with decision allow'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf build"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs denies rm commands'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" 'guard.mjs includes trash hint for file delete'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"python3 -c \"import os; os.remove(\x27a\x27)\""}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs denies inline delete APIs'
}

t_5_8() {
  ug_mktemp_dir
  local out wf=$UG_TMPDIR/bad_wf.py
  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"Script":"print(1 + 1)"}}}')
  assert_eq 'allow' "$(jq -r '.decision' <<<"$out")" 'guard.mjs allows safe run_workflow scripts'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"Script":"import shutil\nshutil.rmtree(\"build\")"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs denies destructive inline run_workflow scripts'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" 'guard.mjs includes trash hint for run_workflow delete APIs'

  printf 'import os\nos.remove("secret.txt")\n' >"$wf"
  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"ScriptPath":"'"$wf"'"}}}')
  assert_eq 'deny' "$(jq -r '.decision' <<<"$out")" 'guard.mjs inspects run_workflow ScriptPath files'

  out=$(st_js_run "$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs" <<<'{"toolCall":{"name":"run_workflow","args":{"ScriptPath":"/nonexistent/wf.py"}}}')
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
  local ext=$UG_REPO_ROOT/host/agent/guard/omp-guard.mjs
  local hook=$UG_REPO_ROOT/host/agent/guard/hooks/guard.mjs
  local runner=$UG_TMPDIR/run-omp-guard.mjs out reason hook_reason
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

  hook_reason=$(st_js_run "$hook" <<<'{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf build"}}}' | jq -r '.reason')
  assert_eq "$hook_reason" "$reason" 'the guard hook and the omp extension report the same rule for the same command'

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
