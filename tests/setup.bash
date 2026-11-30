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
