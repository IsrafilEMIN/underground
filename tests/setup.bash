# shellcheck shell=bash

setup_pins() {
  local file=$UG_REPO_ROOT/VERSIONS
  su_node=$(sed -n 's/^node=//p' "$file")
  su_node_sha=$(sed -n 's/^node_sha256=//p' "$file")
  su_pi=$(sed -n 's/^pi=//p' "$file")
  su_pi_pkg_sha=$(sed -n 's/^pi_pkg_sha256=//p' "$file")
  su_pi_lock_sha=$(sed -n 's/^pi_lock_sha256=//p' "$file")
  su_opencode=$(sed -n 's/^opencode=//p' "$file")
  su_opencode_sha=$(sed -n 's/^opencode_sha256=//p' "$file")
  su_opencode_release=$(sed -n 's/^opencode_release=//p' "$file")
  su_claude=$(sed -n 's/^claude=//p' "$file")
  su_claude_sha=$(sed -n 's/^claude_sha256=//p' "$file")
  su_claude_release=$(sed -n 's/^claude_release=//p' "$file")
  su_browse=$(sed -n 's/^browse=//p' "$file")
  su_browse_sha=$(sed -n 's/^browse_sha256=//p' "$file")
  su_browse_release=$(sed -n 's/^browse_release=//p' "$file")
  su_herdr_core=$(sed -n 's/^herdr_core=//p' "$file")
  su_herdr_core_sha=$(sed -n 's/^herdr_core_sha256=//p' "$file")
  su_herdr_core_release=$(sed -n 's/^herdr_core_release=//p' "$file")
}

t_12_1() {
  local dir
  setup_pins
  [[ $su_node =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no node pin: [$su_node]"
  [[ $su_node_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no node sha256: [$su_node_sha]"
  [[ $su_pi =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no pi pin: [$su_pi]"
  [[ $su_pi_pkg_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no pi package sha256: [$su_pi_pkg_sha]"
  [[ $su_pi_lock_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no pi lock sha256: [$su_pi_lock_sha]"
  [[ $su_opencode =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no opencode pin: [$su_opencode]"
  [[ $su_opencode_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no opencode sha256: [$su_opencode_sha]"
  [[ $su_opencode_release =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/releases/download$ ]] ||
    fail "VERSIONS has no opencode release: [$su_opencode_release]"
  [[ $su_claude =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no claude pin: [$su_claude]"
  [[ $su_claude_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no claude sha256: [$su_claude_sha]"
  [[ $su_claude_release =~ ^https://downloads\.claude\.ai/claude-code-releases$ ]] ||
    fail "VERSIONS has no claude release: [$su_claude_release]"
  [[ $su_browse =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no browse pin: [$su_browse]"
  [[ $su_browse_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no browse sha256: [$su_browse_sha]"
  [[ $su_browse_release =~ ^https://anoma\.ly/release/browse$ ]] ||
    fail "VERSIONS has no browse release: [$su_browse_release]"
  [[ $su_herdr_core =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no herdr-core pin: [$su_herdr_core]"
  [[ $su_herdr_core_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no herdr-core sha256: [$su_herdr_core_sha]"
  [[ $su_herdr_core_release =~ ^https://releases\.herdr\.dev/core$ ]] ||
    fail "VERSIONS has no herdr-core release: [$su_herdr_core_release]"

  ug_mktemp_dir
  dir=$UG_TMPDIR/root
  mkdir -p "$dir/node/$su_node/bin" "$dir/pi/$su_pi/node_modules/.bin" || fail 'cannot make the pinned tree'
  cat >"$dir/pi/$su_pi/node_modules/.bin/pi" <<'EOF'
#!/bin/bash
printf 'path=%s\n' "$PATH"
printf 'skip=%s\n' "${PI_SKIP_VERSION_CHECK-}"
printf 'self=%s\n' "${PI_SELF_UPDATE_COMMAND-}"
printf 'args=%s\n' "$*"
EOF
  chmod +x "$dir/pi/$su_pi/node_modules/.bin/pi"
  render "$UG_REPO_ROOT/host/agent/pi-launcher" "$dir/launcher" \
    ROOT="$dir" NODE_PIN="$su_node" PI_PIN="$su_pi"
  chmod +x "$dir/launcher"
  su_out=$(cd / && "$dir/launcher" --version 2>&1) || fail "the pi launcher failed: $su_out"
  assert_contains "path=$dir/node/$su_node/bin:" "$su_out" 'the launcher puts the pinned node first on PATH'
  assert_contains 'skip=1' "$su_out" 'the launcher skips the pi.dev version check'
  assert_contains 'self=/usr/bin/false' "$su_out" 'the launcher blocks pi self-update'
  assert_contains 'args=--version' "$su_out" 'the launcher passes arguments through'
}

t_12_2() {
  local out
  ug_mktemp_dir
  out=$UG_TMPDIR/agent-herdr
  render "$UG_REPO_ROOT/host/agent/agent-herdr" "$out" \
    ROOT=/Library/Underground AGENT_HOME=/Users/ugagent HERDR_CORE=/Library/Underground/herdr-core/0.1.23/herdr-core
  assert_contains 'exec "/Library/Underground/herdr-core/0.1.23/herdr-core" serve' "$(cat "$out")" \
    'agent-herdr runs the pinned herdr-core server'
  assert_contains 'export HC_LAUNCHD_DIRECT=$PPID' "$(cat "$out")" \
    'agent-herdr keeps the launchd job as the core parent'
  assert_contains 'export SHELL=/bin/zsh ZDOTDIR=$code/zsh' "$(cat "$out")" \
    'agent-herdr gives herdr-core terminals the agent zsh files'
  assert_eq 'com.underground.agent-herdr' \
    "$(sed -n 's/^\(com\.underground\.agent-herdr\)|.*/\1/p' "$UG_REPO_ROOT/host/services")" \
    'host/services declares the herdr-core service'
  assert_eq 0 "$(grep -c '^com\.underground\.agent-tern|' "$UG_REPO_ROOT/host/services")" \
    'host/services no longer declares the Tern service'
}
