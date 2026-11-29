# shellcheck shell=bash

start_fixture() {
  ug_mktemp_dir
  st_home=$UG_TMPDIR/home
  st_root=$UG_TMPDIR/root
  st_log='read ~/.local/share/underground/backup/backup.log in the owner account'
  mkdir -p "$st_home" "$st_root/code/bin" "$st_root/code/session-bin" "$st_root/status" || fail 'cannot make the fixture dirs'
  printf 'gateway-secret\n' >"$st_root/gateway-token"
  : >"$st_root/code/ug-notices.ts"
  render "$UG_REPO_ROOT/host/agent/agent-start" "$st_root/code/agent-start" \
    AGENT_HOME="$st_home" ROOT="$st_root" USAGE_BROKER_PORT=9 OWNER_DATA=.local/share/underground
  chmod +x "$st_root/code/agent-start"
  render "$UG_REPO_ROOT/host/agent/agent-env" "$st_root/code/agent-env" \
    AGENT_HOME="$st_home" ROOT="$st_root" USAGE_BROKER_PORT=9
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

st_js_run() {
  local node_bin
  if [[ -x /Library/Underground/code/bin/omp ]]; then
    BUN_BE_BUN=1 /Library/Underground/code/bin/omp "$@"
  elif command -v omp >/dev/null 2>&1; then
    BUN_BE_BUN=1 "$(command -v omp)" "$@"
  elif command -v bun >/dev/null 2>&1; then
    bun "$@"
  else
    node_bin=$(command -v node 2>/dev/null || true)
    [[ -n $node_bin ]] || for node_bin in /opt/homebrew/bin/node /usr/local/bin/node; do
      [[ -x $node_bin ]] && break
      node_bin=
    done
    [[ -n $node_bin ]] || fail 'no omp, bun, or node runtime available to execute hook tests'
    "$node_bin" "$@"
  fi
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
}
