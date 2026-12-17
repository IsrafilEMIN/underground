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
  su_hermes=$(sed -n 's/^hermes=//p' "$file")
  su_hermes_sha=$(sed -n 's/^hermes_sha256=//p' "$file")
  su_hermes_commit=$(sed -n 's/^hermes_commit=//p' "$file")
  su_hermes_release=$(sed -n 's/^hermes_release=//p' "$file")
  su_hermes_uv=$(sed -n 's/^hermes_uv=//p' "$file")
  su_hermes_uv_sha=$(sed -n 's/^hermes_uv_sha256=//p' "$file")
  su_hermes_uv_release=$(sed -n 's/^hermes_uv_release=//p' "$file")
  su_hermes_python=$(sed -n 's/^hermes_python=//p' "$file")
  su_hermes_python_sha=$(sed -n 's/^hermes_python_sha256=//p' "$file")
  su_hermes_python_release=$(sed -n 's/^hermes_python_release=//p' "$file")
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
  [[ $su_hermes =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no hermes pin: [$su_hermes]"
  [[ $su_hermes_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no hermes sha256: [$su_hermes_sha]"
  [[ $su_hermes_commit =~ ^[0-9a-f]{40}$ ]] || fail "VERSIONS has no hermes commit: [$su_hermes_commit]"
  [[ $su_hermes_release =~ ^https://codeload\.github\.com/NousResearch/hermes-agent/tar\.gz/refs/tags$ ]] ||
    fail "VERSIONS has no hermes release: [$su_hermes_release]"
  [[ $su_hermes_uv =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no hermes uv pin: [$su_hermes_uv]"
  [[ $su_hermes_uv_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no hermes uv sha256: [$su_hermes_uv_sha]"
  [[ $su_hermes_uv_release =~ ^https://github\.com/astral-sh/uv/releases/download$ ]] ||
    fail "VERSIONS has no hermes uv release: [$su_hermes_uv_release]"
  [[ $su_hermes_python =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no hermes python pin: [$su_hermes_python]"
  [[ $su_hermes_python_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no hermes python sha256: [$su_hermes_python_sha]"
  [[ $su_hermes_python_release =~ ^https://github\.com/astral-sh/python-build-standalone/releases/download/[0-9]{8}$ ]] ||
    fail "VERSIONS has no hermes python release: [$su_hermes_python_release]"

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
  local out plist wrap stubs real rc
  setup_pins
  ug_mktemp_dir
  out=$UG_TMPDIR/agent-herdr
  render "$UG_REPO_ROOT/host/agent/agent-herdr" "$out" \
    ROOT=/Library/Underground AGENT_HOME=/Users/ugagent HERDR_CORE=/Library/Underground/herdr-core/$su_herdr_core/herdr-core
  assert_contains "exec \"/Library/Underground/herdr-core/$su_herdr_core/herdr-core\" serve" "$(cat "$out")" \
    'agent-herdr runs the pinned herdr-core server'
  assert_contains 'export HC_LAUNCHD_DIRECT=$PPID' "$(cat "$out")" \
    'agent-herdr keeps the launchd job as the core parent'
  assert_contains 'export SHELL=/bin/zsh ZDOTDIR=$code/zsh' "$(cat "$out")" \
    'agent-herdr gives herdr-core terminals the agent zsh files'

  plist=$UG_TMPDIR/com.underground.agent-herdr.plist
  render "$UG_REPO_ROOT/host/agent/com.underground.agent-herdr.plist" "$plist" \
    ROOT=/Library/Underground AGENT_USER=ugagent AGENT_HOME=/Users/ugagent
  plutil -lint -s "$plist" || fail 'the rendered herdr plist is not a valid plist'
  assert_eq com.underground.agent-herdr "$(plutil -extract Label raw -o - "$plist")" 'the herdr plist keeps its label'
  assert_eq ugagent "$(plutil -extract UserName raw -o - "$plist")" 'launchd runs herdr-core as the agent user'
  assert_eq /Library/Underground/code/agent-herdr "$(plutil -extract ProgramArguments.1 raw -o - "$plist")" \
    'launchd runs the installed agent-herdr wrapper'
  assert_eq /Users/ugagent "$(plutil -extract WorkingDirectory raw -o - "$plist")" 'herdr-core runs in the agent home'
  assert_eq Interactive "$(plutil -extract ProcessType raw -o - "$plist")" 'herdr-core is not throttled as a light job'
  assert_eq 30 "$(plutil -extract ThrottleInterval raw -o - "$plist")" 'a crash loop is throttled'
  assert_eq false "$(plutil -extract KeepAlive.SuccessfulExit raw -o - "$plist")" \
    'KeepAlive restarts herdr-core only after a crash'
  assert_eq true "$(plutil -convert json -o - "$plist" | jq -r '.KeepAlive.PathState["/Users/ugagent/.local/state/herdr-core/default/restart-env.json"]')" \
    'KeepAlive restarts a core that asked for a planned restart'
  if plutil -extract RunAtLoad raw -o - "$plist" >/dev/null 2>&1; then fail 'RunAtLoad is redundant under KeepAlive'; fi
  assert_eq /Library/Underground/logs/agent-herdr.log "$(plutil -extract StandardOutPath raw -o - "$plist")" \
    'herdr-core logs where the services row says'

  assert_contains '|hc @ROOT@/code/bin/hc|' "$(grep '^com\.underground\.agent-herdr|' "$UG_REPO_ROOT/host/services")" \
    'setup probes herdr-core through its server status'
  [[ $(grep '^com\.underground\.agent-herdr|' "$UG_REPO_ROOT/host/services") != *authorized_keys* ]] ||
    fail 'the herdr job must not restart when an ssh key is added'

  stubs=$UG_TMPDIR/stubs
  real=$UG_TMPDIR/real-herdr
  mkdir -p "$stubs"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >"%s"\n' "$UG_TMPDIR/real.calls" >"$real"
  chmod +x "$real"
  wrap=$UG_TMPDIR/herdr-core
  render "$UG_REPO_ROOT/host/agent/herdr-core" "$wrap" HERDR_CORE="$real"
  chmod +x "$wrap"
  printf '#!/bin/sh\nexit 1\n' >"$stubs/launchctl"
  chmod +x "$stubs/launchctl"
  run_wrap() {
    rc=0
    env -i HOME="$UG_TMPDIR/home" PATH="$stubs:/usr/bin:/bin" "$wrap" "$@" >"$UG_TMPDIR/wrap.out" 2>"$UG_TMPDIR/wrap.err" || rc=$?
  }
  run_wrap --version
  assert_eq 0 "$rc" 'the herdr wrapper answers --version without a running core'
  assert_eq '--version' "$(cat "$UG_TMPDIR/real.calls")" 'the wrapper passes --version to the pinned binary'
  run_wrap connect
  assert_eq 1 "$rc" 'the wrapper refuses a client when the launchd job is down'
  assert_contains 'launchd job is not running' "$(cat "$UG_TMPDIR/wrap.err")" 'the wrapper names the launchd job that is down'
  run_wrap update
  assert_eq 1 "$rc" 'the wrapper refuses an app-driven update'
  assert_contains 'bump herdr_core in VERSIONS' "$(cat "$UG_TMPDIR/wrap.err")" 'the wrapper names the pinned upgrade path'
  printf '#!/bin/sh\nprintf "\\tpid = %%s\\n" "%s"\n' "$$" >"$stubs/launchctl"
  chmod +x "$stubs/launchctl"
  mkdir -p "$UG_TMPDIR/home/.local/state/herdr-core/default"
  : >"$UG_TMPDIR/home/.local/state/herdr-core/default/default.sock"
  run_wrap connect
  assert_eq 0 "$rc" 'the wrapper lets a client through to the launchd core'
  assert_eq 'connect' "$(cat "$UG_TMPDIR/real.calls")" 'the wrapper passes client commands to the pinned binary'
}

t_12_4() {
  local out script stubs calls rc
  ug_mktemp_dir
  out=$UG_TMPDIR/pf.conf
  render "$UG_REPO_ROOT/host/agent/agent-pf.conf" "$out" ROOT=/Library/Underground
  assert_eq 'pass in quick on lo0 proto tcp from any to any port 22
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 22
block return in quick proto tcp from any to any port 22
pass in quick on lo0 proto tcp from any to any port 9120
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 9120
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 9120
block return in quick proto tcp from any to any port 9120
block return in quick proto udp from any to any port { 8376, 18376 }
block return in quick proto tcp from any to any port { 8376, 18376 }
block return out quick proto udp from any to any port { 8376, 18376 }
block return out quick proto tcp from any to any port { 8376, 18376 }' "$(cat "$out")" \
    'pf passes ssh and the hermes webapp only on loopback and the IPv4 and IPv6 tailnet, then blocks the rest and the retired Tern ports'
  assert_contains 'for port in 22 9120; do' "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" \
    'setup checks the pf anchor for both port 22 and port 9120'
  assert_contains 'ports 22 and 9120 are not limited to loopback and the tailnet' \
    "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" \
    'setup names both ports when the pf anchor is wrong'
  assert_contains 'ssh on port 22 and the hermes webapp on port 9120 are open to loopback and the tailnet only' \
    "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" 'setup reports the port 9120 pf rule'
  script=$UG_TMPDIR/pf-load
  render "$UG_REPO_ROOT/host/agent/agent-pf-load" "$script" ROOT=/Library/Underground
  sed -i '' 's|/sbin/pfctl|pfctl|g' "$script"
  stubs=$UG_TMPDIR/stubs
  calls=$UG_TMPDIR/pf.calls
  mkdir -p "$stubs"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\ncase "$*" in "-s info") printf "Status: %%s\\n" "${PF_STATUS:-Enabled}" ;; esac\n' "$calls" >"$stubs/pfctl"
  chmod +x "$stubs/pfctl"
  rc=0
  env -i PATH="$stubs:/usr/bin:/bin" PF_STATUS=Enabled /bin/sh "$script" >/dev/null 2>&1 || rc=$?
  assert_eq 0 "$rc" 'pf-load loads the anchor'
  assert_contains '-q -a com.apple/underground -f /Library/Underground/code/pf.conf' "$(cat "$calls")" \
    'pf-load replaces the underground anchor'
  [[ $(cat "$calls") != *'-q -E'* ]] || fail 'pf-load must not enable an already enabled pf'
  : >"$calls"
  env -i PATH="$stubs:/usr/bin:/bin" PF_STATUS=Disabled /bin/sh "$script" >/dev/null 2>&1 || true
  assert_contains '-q -E' "$(cat "$calls")" 'pf-load enables pf when it is disabled'
}

t_12_5() {
  local conf keys stubs log rc
  ug_mktemp_dir
  conf=$UG_TMPDIR/sshd-pqc.conf
  render "$UG_REPO_ROOT/host/agent/ssh/sshd-000-pqc.conf" "$conf"
  assert_eq 'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com' "$(cat "$conf")" \
    'sshd offers only PQ key exchange, including the alias OpenSSH 9.0-9.8 knows'
  conf=$UG_TMPDIR/ssh-pqc.conf
  render "$UG_REPO_ROOT/host/agent/ssh/ssh-000-pqc.conf" "$conf"
  assert_contains 'sntrup761x25519-sha512@openssh.com' "$(cat "$conf")" 'the ssh client tries the PQ alias first'
  conf=$UG_TMPDIR/sshd-no-password.conf
  render "$UG_REPO_ROOT/host/agent/ssh/sshd-000-no-password.conf" "$conf"
  assert_eq 'PasswordAuthentication no
KbdInteractiveAuthentication no' "$(cat "$conf")" 'sshd turns password and keyboard-interactive auth off for every user'
  keys=$UG_TMPDIR/agent-keys.conf
  render "$UG_REPO_ROOT/host/agent/ssh/sshd-020-agent-keys.conf" "$keys" ROOT=/Library/Underground AGENT_USER=ugagent
  assert_eq 'Match User ugagent
    AuthorizedKeysFile /Library/Underground/code/authorized_keys/ugagent
    SetEnv ZDOTDIR=/Library/Underground/code/zsh
Match all' "$(cat "$keys")" 'the Match block names the agent key list and ZDOTDIR'

  stubs=$UG_TMPDIR/stubs
  log=$UG_TMPDIR/dseditgroup.calls
  mkdir -p "$stubs"
  printf '#!/bin/sh\nexit 0\n' >"$stubs/dscl"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\n[ "$1" != "-o" ] || [ "$2" != "checkmember" ] || exit "${DSEDIT_MEMBER:-1}"\nexit 0\n' "$log" >"$stubs/dseditgroup"
  chmod +x "$stubs/dscl" "$stubs/dseditgroup"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/services.bash"
  rc=0
  env -i PATH="$stubs:/usr/bin:/bin" DSEDIT_MEMBER=1 /bin/bash -c 'source "$1"; source "$2"; ug_facts_file=$3; ug_access_ssh_add ugagent' _ \
    "$UG_REPO_ROOT/host/lib/ug.bash" "$UG_REPO_ROOT/host/lib/services.bash" "$UG_REPO_ROOT/host/facts" || rc=$?
  assert_eq 0 "$rc" 'an agent outside the Remote Login allow-list is added'
  assert_contains '-o edit -a ugagent -t user com.apple.access_ssh' "$(cat "$log")" \
    'setup adds the agent to com.apple.access_ssh'
  : >"$log"
  env -i PATH="$stubs:/usr/bin:/bin" DSEDIT_MEMBER=0 /bin/bash -c 'source "$1"; source "$2"; ug_facts_file=$3; ug_access_ssh_add ugagent' _ \
    "$UG_REPO_ROOT/host/lib/ug.bash" "$UG_REPO_ROOT/host/lib/services.bash" "$UG_REPO_ROOT/host/facts" || rc=$?
  assert_eq 0 "$rc" 'an agent already in the allow-list is left alone'
  [[ $(cat "$log") != *'-o edit'* ]] || fail 'setup does not edit an allow-list that already names the agent'
}

t_12_6() {
  local script body home sentinel target owner user msg calls rc
  script=$UG_REPO_ROOT/host/bin/ug-agent-setup
  body=$(sed -n '/^ug_link_herdr_core()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ug_link_herdr_core'
  assert_eq 'ug_link_herdr_core "$agent_home" "$agent_user" "$code/bin/herdr-core" || exit 1' \
    "$(grep '^ug_link_herdr_core ' "$script")" 'setup links herdr-core through the guarded helper'
  [[ $(grep -c 'ln -sfn "$code/bin/herdr-core" "$agent_home/.local/bin/herdr-core"' "$script") == 0 ]] ||
    fail 'setup must not link herdr-core directly'

  ug_mktemp_dir
  owner="$(id -un):$(id -gn)"
  user=$(id -un)
  target=$UG_TMPDIR/code/bin/herdr-core
  mkdir -p "${target%/*}" || fail 'cannot make the code dir'
  : >"$target"
  sentinel=$UG_TMPDIR/sentinel
  mkdir "$sentinel" || fail 'cannot make the sentinel'
  run_link() {
    (
      ug_say() { :; }
      ug_die() { printf '%s\n' "$*"; exit 1; }
      if [[ -n ${AS_LOG:-} ]]; then
        ug_as() { printf 'as %s\n' "$1" >>"$AS_LOG"; shift; "$@"; }
      else
        ug_as() { local login=$1; shift; "$@"; }
      fi
      eval "$body"
      ug_link_herdr_core "$@"
    )
  }
  link_msg() {
    run_link "$@" 2>&1
  }

  home=$UG_TMPDIR/home
  mkdir "$home" || fail 'cannot make the home'
  calls=$UG_TMPDIR/as.calls
  AS_LOG=$calls run_link "$home" "$user" "$target" || fail 'a real home must get the herdr-core link'
  [[ -d $home/.local && ! -L $home/.local ]] || fail '.local must become a real folder'
  [[ -d $home/.local/bin && ! -L $home/.local/bin ]] || fail '.local/bin must become a real folder'
  assert_eq "$target" "$(readlink "$home/.local/bin/herdr-core")" 'the link points at the pinned core'
  assert_eq "$owner" "$(stat -f '%Su:%Sg' "$home/.local")" '.local belongs to the agent'
  assert_eq "$owner" "$(stat -f '%Su:%Sg' "$home/.local/bin")" '.local/bin belongs to the agent'
  assert_eq 755 "$(stat -f '%Lp' "$home/.local")" '.local is mode 755'
  assert_eq 755 "$(stat -f '%Lp' "$home/.local/bin")" '.local/bin is mode 755'
  assert_eq 4 "$(grep -c "^as $user$" "$calls")" 'new folders are made as the agent'
  : >"$home/.local/bin/keep"
  run_link "$home" "$user" "$target" || fail 'a second run must succeed'
  [[ -f $home/.local/bin/keep ]] || fail 'setup must keep the other files in .local/bin'
  assert_eq "$target" "$(readlink "$home/.local/bin/herdr-core")" 'a second run keeps the link'

  home=$UG_TMPDIR/home-private
  mkdir -p "$home/.local" || fail 'cannot make the private home'
  chmod 700 "$home/.local"
  run_link "$home" "$user" "$target" || fail 'a private .local must still get the link'
  assert_eq 700 "$(stat -f '%Lp' "$home/.local")" 'setup must not widen a private .local'
  assert_eq 755 "$(stat -f '%Lp' "$home/.local/bin")" '.local/bin is mode 755'

  home=$UG_TMPDIR/home-bin-mode
  mkdir -p "$home/.local/bin" || fail 'cannot make the bin-mode home'
  chmod 711 "$home/.local/bin"
  : >"$calls"
  AS_LOG=$calls run_link "$home" "$user" "$target" || fail 'a wrong .local/bin mode must be corrected'
  assert_eq 755 "$(stat -f '%Lp' "$home/.local/bin")" '.local/bin is made mode 755'
  assert_eq 1 "$(grep -c "^as $user$" "$calls")" 'a wrong .local/bin mode is changed as the agent'

  home=$UG_TMPDIR/home-wrong-owner
  mkdir -p "$home/.local" || fail 'cannot make the wrong-owner home'
  rc=0
  msg=$(link_msg "$home" "nobody" "$target") || rc=$?
  assert_eq 1 "$rc" 'a .local owned by another user must fail'
  assert_contains "$home/.local is owned by $user, not nobody" "$msg" 'setup names the wrong owner without changing it'
  assert_eq "$user" "$(stat -f '%Su' "$home/.local")" 'setup must not chown an existing .local'

  home=$UG_TMPDIR/home-local-symlink
  mkdir "$home" || fail 'cannot make the symlinked home'
  ln -s "$sentinel" "$home/.local" || fail 'cannot plant the .local symlink'
  rc=0
  msg=$(link_msg "$home" "$user" "$target") || rc=$?
  assert_eq 1 "$rc" 'a .local symlink must fail'
  assert_contains "$home/.local is a symlink" "$msg" 'setup names the .local symlink'
  [[ -z $(find "$sentinel" -mindepth 1 -print -quit) ]] || fail 'setup must not write through a .local symlink'

  home=$UG_TMPDIR/home-local-file
  mkdir "$home" || fail 'cannot make the local-file home'
  : >"$home/.local"
  rc=0
  msg=$(link_msg "$home" "$user" "$target") || rc=$?
  assert_eq 1 "$rc" 'a .local file must fail'
  assert_contains "$home/.local is not a folder" "$msg" 'setup names the .local file'

  home=$UG_TMPDIR/home-bin-symlink
  mkdir -p "$home/.local" || fail 'cannot make the bin-symlink home'
  ln -s "$sentinel" "$home/.local/bin" || fail 'cannot plant the .local/bin symlink'
  rc=0
  msg=$(link_msg "$home" "$user" "$target") || rc=$?
  assert_eq 1 "$rc" 'a .local/bin symlink must fail'
  assert_contains "$home/.local/bin is a symlink" "$msg" 'setup names the .local/bin symlink'
  [[ -z $(find "$sentinel" -mindepth 1 -print -quit) ]] || fail 'setup must not write through a .local/bin symlink'

  home=$UG_TMPDIR/home-link-folder
  mkdir -p "$home/.local/bin/herdr-core" || fail 'cannot make the link-folder home'
  rc=0
  msg=$(link_msg "$home" "$user" "$target") || rc=$?
  assert_eq 1 "$rc" 'a folder at herdr-core must fail'
  assert_contains "$home/.local/bin/herdr-core is a folder" "$msg" 'setup names the herdr-core folder'
  [[ -d $home/.local/bin/herdr-core ]] || fail 'setup must leave the herdr-core folder in place'

  home=$UG_TMPDIR/home-readonly
  mkdir -p "$home/.local" || fail 'cannot make the read-only home'
  chmod 555 "$home/.local"
  rc=0
  msg=$(link_msg "$home" "$user" "$target") || rc=$?
  assert_eq 1 "$rc" 'a read-only .local must fail'
  assert_contains "cannot prepare $home/.local/bin/herdr-core" "$msg" 'an operation failure names the link it could not prepare'
  [[ $msg != *symlink* && $msg != *'not a folder'* && $msg != *'move that folder aside'* ]] ||
    fail 'an operation failure must not ask to remove a path'

  home=$UG_TMPDIR/home-link-symlink
  mkdir -p "$home/.local/bin" || fail 'cannot make the final-symlink home'
  ln -s "$sentinel/herdr-core" "$home/.local/bin/herdr-core" || fail 'cannot plant the final symlink'
  run_link "$home" "$user" "$target" || fail 'setup must replace an existing final symlink'
  assert_eq "$target" "$(readlink "$home/.local/bin/herdr-core")" 'setup replaces the final symlink'
  [[ -z $(find "$sentinel" -mindepth 1 -print -quit) ]] || fail 'replacing the final symlink must not write through it'

  for home in "$UG_TMPDIR/home" "$UG_TMPDIR/home-private" "$UG_TMPDIR/home-bin-mode" "$UG_TMPDIR/home-link-symlink"; do
    chflags -h nouchg "$home/.local/bin/herdr-core" 2>/dev/null || true
  done
}

t_12_7() {
  local backup rc
  ug_mktemp_dir
  backup=$UG_TMPDIR/backup
  mkdir -p "$backup"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/backup-target.bash"
  rc=0
  ug_backup_password_prepare "$backup" || rc=$?
  assert_eq 2 "$rc" 'setup creates a password when no repo is configured'
  [[ -s $backup/password ]] || fail 'setup wrote no password for a fresh backup'
  printf 'keep-me\n' >"$backup/password"
  rc=0
  ug_backup_password_prepare "$backup" || rc=$?
  assert_eq 0 "$rc" 'an existing password is left alone'
  assert_eq 'keep-me' "$(cat "$backup/password")" 'setup does not replace an existing password'
  rm -f "$backup/password"
  printf 'repo=sftp:u@h:/p\n' >"$backup/config"
  rc=0
  ug_backup_password_prepare "$backup" || rc=$?
  assert_eq 12 "$rc" 'setup refuses to make a new password when config names a repo'
  [[ ! -e $backup/password ]] || fail 'setup wrote a password that cannot open the existing repo'
}

t_12_8() {
  (
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/services.bash"
    local launchd opencode
    launchd=$(ug_services_for_dream launchd daemon)
    opencode=$(ug_services_for_dream opencode daemon)
    assert_contains 'com.underground.agent-dream|' "$launchd" 'launchd mode keeps the dream job'
    [[ $opencode != *'com.underground.agent-dream|'* ]] || fail 'opencode mode must retire the dream job'
    assert_contains 'com.underground.agent-opencode|' "$opencode" 'opencode mode keeps the other daemons'
    assert_contains 'com.underground.agent-hermes|' "$launchd" 'launchd mode keeps the hermes daemon'
    assert_contains 'com.underground.agent-hermes|' "$opencode" 'opencode mode keeps the hermes daemon'
    assert_eq 5 "$(wc -l <<<"$launchd" | tr -d ' ')" 'launchd mode lists all five daemons'
    assert_eq 4 "$(wc -l <<<"$opencode" | tr -d ' ')" 'opencode mode lists four daemons'
  ) || exit $?
}

t_12_9() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup ensure_line retire_line api_line retire_body
  ensure_line=$(grep -n 'agent-dream-automation" ensure' "$script" | head -1 | cut -d: -f1)
  retire_line=$(grep -n 'retire_dream_daemon)' "$script" | head -1 | cut -d: -f1)
  api_line=$(grep -n 'api get /api/info' "$script" | head -1 | cut -d: -f1)
  [[ -n $ensure_line && -n $retire_line && -n $api_line ]] || fail 'the dream switch calls are missing from ug-agent-setup'
  ((api_line < ensure_line)) || fail 'setup must wait for a real opencode api answer before ensure'
  ((ensure_line < retire_line)) || fail 'setup must verify the automation before it retires the launchd job'
  retire_body=$(sed -n '/^retire_daemons()/,/^}/p' "$script")
  assert_contains 'keep=$(ug_services daemon | cut' "$retire_body" 'retire_daemons keeps the dream job until the dream step'
}

t_12_10() {
  local file out
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/sources.bash"
  file=$UG_TMPDIR/sources
  printf '%s %s\n%s %s\n%s %s\n' \
    "$UG_TMPDIR/repo" .omp/agent "$UG_TMPDIR/repo" .config/opencode "$UG_TMPDIR/other" .pi/agent >"$file" ||
    fail 'cannot write the sources file'
  out=$(ug_source_paths "$file" "$UG_TMPDIR" setup) || fail 'ug_source_paths failed'
  assert_eq "$UG_TMPDIR/repo
$UG_TMPDIR/other" "$out" 'a repo listed for two targets is checked once'
}

t_12_11() {
  local file
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  file=$UG_TMPDIR/shown
  assert_eq 'first text' "$(ug_once "$file" key-a 'first text')" 'an unseen key is shown'
  assert_eq 'first text' "$(ug_once "$file" key-a 'first text')" 'checking a key does not record it'
  [[ ! -e $file ]] || fail 'ug_once must not create the shown file'
  ug_record_shown "$file" key-a || fail 'ug_record_shown failed'
  assert_eq '' "$(ug_once "$file" key-a 'first text')" 'a recorded key is not shown again'
  assert_eq 'second text' "$(ug_once "$file" key-b 'second text')" 'another key is separate'
  ug_record_shown "$file" key-b || fail 'ug_record_shown failed for the second key'
  assert_eq 'key-a
key-b' "$(cat "$file")" 'the state file lists each key once'
  assert_eq 600 "$(stat -f '%Lp' "$file")" 'the state file is owner-only'
  ug_record_shown "$file" key-a || fail 'ug_record_shown must accept a known key'
  assert_eq 'key-a
key-b' "$(cat "$file")" 'recording a key twice does not duplicate it'
  ug_record_shown "$file" 'herdr-machine 100.64.0.1' || fail 'ug_record_shown failed for a host key'
  assert_eq 'herdr to-do for the new host' \
    "$(ug_once "$file" 'herdr-machine 100.64.0.2' 'herdr to-do for the new host')" \
    'the herdr key includes the host it names'
}

t_12_12() {
  local script stubs calls rc
  ug_mktemp_dir
  script=$UG_TMPDIR/pf-load
  render "$UG_REPO_ROOT/host/agent/agent-pf-load" "$script" ROOT=/Library/Underground
  sed -i '' 's|/sbin/pfctl|pfctl|g' "$script"
  stubs=$UG_TMPDIR/stubs
  calls=$UG_TMPDIR/pf.calls
  mkdir -p "$stubs"
  printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\ncase "$*" in\n  "-q -a com.apple/underground -f "*) printf "pfctl: Use of -f option, could result in flushing of rules\\npresent in the main ruleset added by the system at startup.\\nSee /etc/pf.conf for further details.\\n\\n" >&2\n    [ "${PF_EXTRA:-}" != 1 ] || { printf "pfctl: another problem\\n" >&2; exit "${PF_RC:-0}"; }\n    exit 0 ;;\n  "-s info") printf "Status: Enabled\\n" ;;\nesac\n' "$calls" >"$stubs/pfctl"
  chmod +x "$stubs/pfctl"
  rc=0
  env -i PATH="$stubs:/usr/bin:/bin" PF_EXTRA=1 PF_RC=1 /bin/sh "$script" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 1 "$rc" 'pf-load keeps a failed pfctl exit status'
  assert_contains 'pfctl: another problem' "$(cat "$UG_TMPDIR/err")" 'pf-load keeps other pfctl stderr lines'
  [[ $(cat "$UG_TMPDIR/err") != *'Use of -f option'* ]] || fail 'pf-load must filter the -f option warning'
  [[ $(cat "$UG_TMPDIR/err") != *'present in the main ruleset'* ]] || fail 'pf-load must filter the whole -f option warning'
  rc=0
  env -i PATH="$stubs:/usr/bin:/bin" /bin/sh "$script" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" 'pf-load succeeds when pfctl does'
  assert_eq '' "$(cat "$UG_TMPDIR/err")" 'pf-load is silent when pfctl only prints the -f option warning'
}

t_12_13() {
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/github.bash"
  assert_eq IsrafilEMIN/agent-memory "$(ug_remote_slug https://github.com/IsrafilEMIN/agent-memory.git)" \
    'an https memory remote gives its slug'
  assert_eq IsrafilEMIN/agent-memory "$(ug_remote_slug git@github.com:IsrafilEMIN/agent-memory.git)" \
    'an ssh memory remote gives its slug'
  assert_exit 1 'a non-GitHub memory remote has no slug' -- ug_remote_slug https://example.com/a/b.git
  if ug_app_repo_checked IsrafilEMIN/underground IsrafilEMIN/agent-memory IsrafilEMIN/agent-memory; then
    fail 'the memory repo must be skipped'
  fi
  if ug_app_repo_checked IsrafilEMIN/underground IsrafilEMIN/agent-memory IsrafilEMIN/underground; then
    fail 'the setup repo itself must be skipped'
  fi
  ug_app_repo_checked IsrafilEMIN/underground IsrafilEMIN/agent-memory IsrafilEMIN/other ||
    fail 'another app repo must be checked'
}

t_12_14() {
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  mkdir -p "$UG_TMPDIR/empty" || fail 'cannot make the empty pin dir'
  assert_eq '' "$(ug_prune "$UG_TMPDIR/empty")" 'an empty pin dir removes and reports nothing'
  [[ -d $UG_TMPDIR/empty ]] || fail 'prune must leave the empty dir in place'
}

t_12_15() {
  local script body home dest source sentinel outside msg rc user owner
  script=$UG_REPO_ROOT/host/bin/ug-agent-setup
  body=$(sed -n '/^ug_install_agent_zshenv()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ug_install_agent_zshenv'
  assert_eq 'ug_install_agent_zshenv "$agent_home" "$agent_user" "$rendered_dir/zshenv-home" || exit 1' \
    "$(grep '^ug_install_agent_zshenv ' "$script")" 'setup installs .zshenv through the guarded helper'
  [[ $(grep -c 'install -m 444 -o "$agent_user" -g staff "$rendered_dir/zshenv-home" "$agent_home/.zshenv"' "$script") == 0 ]] ||
    fail 'setup must not install .zshenv directly'

  ug_mktemp_dir
  user=$(id -un)
  owner="$(id -un):$(id -gn)"
  source=$UG_TMPDIR/zshenv
  printf 'export ZDOTDIR=/Library/Underground/code/zsh\n' >"$source" || fail 'cannot write the source'
  outside=$UG_TMPDIR/outside
  mkdir "$outside" || fail 'cannot make the outside dir'
  printf 'outside\n' >"$outside/keep" || fail 'cannot write the outside file'
  sentinel=$UG_TMPDIR/sentinel
  mkdir "$sentinel" || fail 'cannot make the sentinel dir'
  run_install() {
    (
      unset home
      set -Eeuo pipefail
      ug_die() { printf '%s\n' "$*"; exit 1; }
      ug_as() {
        printf '%s %s\n' "$1" "$PWD" >>"$UG_TMPDIR/as.calls"
        local login=$1
        shift
        "$@"
      }
      eval "$body"
      ug_install_agent_zshenv "$@"
    )
  }
  install_msg() {
    run_install "$@" 2>&1
  }

  home=$UG_TMPDIR/home
  mkdir "$home" || fail 'cannot make the home'
  run_install "$home" "$user" "$source" || fail 'a home must get .zshenv'
  dest=$home/.zshenv
  assert_eq "$(cat "$source")" "$(cat "$dest")" '.zshenv has the rendered content'
  assert_eq 444 "$(stat -f '%Lp' "$dest")" '.zshenv is mode 444'
  assert_eq "$owner" "$(stat -f '%Su:%Sg' "$dest")" '.zshenv belongs to the agent'
  assert_eq "$user /" "$(cat "$UG_TMPDIR/as.calls")" 'setup writes .zshenv as the agent from /'
  [[ ! -L $dest && -f $dest ]] || fail '.zshenv must be a regular file'

  chmod 644 "$dest"
  printf 'old\n' >"$dest" || fail 'cannot replace .zshenv for the update test'
  chmod 444 "$dest"
  printf 'export ZDOTDIR=/new\n' >"$source" || fail 'cannot write the new source'
  run_install "$home" "$user" "$source" || fail 'setup must update an existing .zshenv'
  assert_eq 'export ZDOTDIR=/new' "$(cat "$dest")" 'setup replaces the old content'
  assert_eq 444 "$(stat -f '%Lp' "$dest")" 'an update keeps mode 444'

  home=$UG_TMPDIR/home-symlink-file
  mkdir "$home" || fail 'cannot make the symlink home'
  ln -s "$outside/keep" "$home/.zshenv" || fail 'cannot plant the file symlink'
  rc=0
  msg=$(install_msg "$home" "$user" "$source") || rc=$?
  assert_eq 1 "$rc" 'a .zshenv symlink must fail'
  assert_contains "$home/.zshenv is a symlink" "$msg" 'setup names the .zshenv symlink'
  assert_eq outside "$(cat "$outside/keep")" 'setup must not write through a .zshenv symlink'
  [[ -L $home/.zshenv ]] || fail 'setup must leave the .zshenv symlink'

  home=$UG_TMPDIR/home-symlink-dir
  mkdir "$home" || fail 'cannot make the symlink-dir home'
  ln -s "$sentinel" "$home/.zshenv" || fail 'cannot plant the folder symlink'
  rc=0
  msg=$(install_msg "$home" "$user" "$source") || rc=$?
  assert_eq 1 "$rc" 'a .zshenv symlink to a folder must fail'
  assert_contains "$home/.zshenv is a symlink" "$msg" 'setup names the folder symlink'
  [[ -z $(find "$sentinel" -mindepth 1 -print -quit) ]] || fail 'setup must not write into a symlinked folder'

  home=$UG_TMPDIR/home-directory
  mkdir -p "$home/.zshenv" || fail 'cannot make the destination folder'
  rc=0
  msg=$(install_msg "$home" "$user" "$source") || rc=$?
  assert_eq 1 "$rc" 'a .zshenv folder must fail'
  assert_contains "$home/.zshenv is not a regular file" "$msg" 'setup names the .zshenv folder'
  [[ -d $home/.zshenv ]] || fail 'setup must leave the .zshenv folder'

  home=$UG_TMPDIR/home-wrong-owner
  mkdir "$home" || fail 'cannot make the wrong-owner home'
  printf 'keep\n' >"$home/.zshenv" || fail 'cannot write the wrong-owner file'
  chmod 444 "$home/.zshenv"
  rc=0
  msg=$(install_msg "$home" "nobody" "$source") || rc=$?
  assert_eq 1 "$rc" 'a .zshenv owned by another user must fail'
  assert_contains "$home/.zshenv is owned by $user, not nobody" "$msg" 'setup names the wrong owner'
  assert_eq keep "$(cat "$home/.zshenv")" 'setup must not replace a file it does not own'
}

t_12_17() {
  local shown
  ug_mktemp_dir
  shown=$UG_TMPDIR/shown
  (
    set -Eeuo pipefail
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    ug_record_shown "$shown" key-a
    ug_record_shown "$shown" 'herdr-machine 1.2.3.4'
    grep -qxF key-a "$shown"
    grep -qxF 'herdr-machine 1.2.3.4' "$shown"
  ) || fail 'ug_record_shown must work under set -Eeuo pipefail without a pre-set file'
  assert_eq 600 "$(stat -f '%Lp' "$shown")" 'the shown file is owner-only'
}

t_12_18() {
  local dir out rc
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  dir=$UG_TMPDIR/pins
  mkdir -p "$dir/1.0" "$dir/2.0" "$dir/old.tar" || fail 'cannot make the pin dir'
  assert_eq '1.0,old.tar' "$(ug_prune "$dir" "$dir/2.0")" 'prune names each removed pin entry'
  mkdir -p "$dir/1.0"
  : >"$dir/old.tar"
  ug_pinned test 2.0 "$dir" "$dir/2.0" >"$UG_TMPDIR/pinned"
  assert_contains '2.0 installed' "$(cat "$UG_TMPDIR/pinned")" 'a pin install names the pin'
  [[ -e $dir/1.0 && -e $dir/old.tar ]] || fail 'a pin install must leave old pins for a later prune'
  ug_prune_pins >"$UG_TMPDIR/pruned"
  out=$(cat "$UG_TMPDIR/pruned")
  assert_contains '2.0: removed 1.0,old.tar' "$out" 'the final prune says what it removed'
  [[ ! -e $dir/1.0 && ! -e $dir/old.tar && -d $dir/2.0 ]] ||
    fail 'the final prune removes only entries outside the keep list'
  ug_prune_pins >"$UG_TMPDIR/pruned-again"
  assert_eq '' "$(cat "$UG_TMPDIR/pruned-again")" 'a second prune has nothing to remove'

  dir=$UG_TMPDIR/keeps
  mkdir -p "$dir/a" "$dir/b" "$dir/keep1" "$dir/keep2" || fail 'cannot make the multi-keep pin dir'
  ug_pinned multi 3.0 "$dir" "$dir/keep1" "$dir/keep2" >/dev/null
  ug_prune_pins >"$UG_TMPDIR/pruned-keeps"
  out=$(cat "$UG_TMPDIR/pruned-keeps")
  assert_contains 'removed a,b' "$out" 'the final prune keeps every entry it is given'
  [[ -d $dir/keep1 && -d $dir/keep2 && ! -e $dir/a && ! -e $dir/b ]] ||
    fail 'the final prune keeps both pinned entries'

  dir=$UG_TMPDIR/guards
  mkdir -p "$dir/1.0" "$dir/2.0" || fail 'cannot make the guard pin dir'
  rc=0
  ug_pinned test 2.0 "$dir" >"$UG_TMPDIR/no-keep.out" 2>"$UG_TMPDIR/no-keep.err" || rc=$?
  assert_eq 1 "$rc" 'a pin install without keep paths is rejected'
  assert_contains 'ug_pinned: test has no keep paths' "$(cat "$UG_TMPDIR/no-keep.err")" \
    'the rejection names the tool without keep paths'
  rc=0
  ug_pinned test 2.0 "$dir" '' >"$UG_TMPDIR/empty-keep.out" 2>"$UG_TMPDIR/empty-keep.err" || rc=$?
  assert_eq 1 "$rc" 'a pin install with an empty keep path is rejected'
  assert_contains 'ug_pinned: test has an empty keep path' "$(cat "$UG_TMPDIR/empty-keep.err")" \
    'the rejection names the empty keep path'
  rc=0
  ug_pinned test 2.0 "$dir" "$dir/missing" >"$UG_TMPDIR/missing-keep.out" 2>"$UG_TMPDIR/missing-keep.err" || rc=$?
  assert_eq 1 "$rc" 'a pin install with a missing keep path is rejected'
  assert_contains "ug_pinned: test keeps $dir/missing, which is missing" "$(cat "$UG_TMPDIR/missing-keep.err")" \
    'the rejection names the missing keep path'
  [[ -d $dir/1.0 && -d $dir/2.0 ]] || fail 'a rejected pin install must leave the pin tree alone'
  ug_prune_pins >"$UG_TMPDIR/no-plan.out"
  assert_eq '' "$(cat "$UG_TMPDIR/no-plan.out")" 'a rejected pin install queues no prune'

  ug_pinned test 2.0 "$dir" "$dir/2.0" >/dev/null
  mv "$dir/2.0" "$UG_TMPDIR/moved-pin" || fail 'cannot hide the kept pin'
  rc=0
  ug_prune_pins >"$UG_TMPDIR/vanish.out" 2>"$UG_TMPDIR/vanish.err" || rc=$?
  assert_eq 1 "$rc" 'a keep path that vanishes before pruning stops the prune'
  assert_eq '' "$(cat "$UG_TMPDIR/vanish.out")" 'a refused prune reports no removal'
  assert_contains "ug_prune_pins: test keeps $dir/2.0, which is missing" "$(cat "$UG_TMPDIR/vanish.err")" \
    'the refused prune names the missing keep path'
  [[ -d $dir/1.0 ]] || fail 'a refused prune leaves old pins in place'
}

t_12_27() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup prune_line swap_line check_line
  prune_line=$(grep -n '^ug_prune_pins' "$script" | head -1 | cut -d: -f1)
  swap_line=$(grep -n '^mv "\$code.new" "\$code"$' "$script" | cut -d: -f1)
  check_line=$(grep -n '^agy_ver=.*session-bin/agy' "$script" | head -1 | cut -d: -f1)
  [[ -n $prune_line && -n $swap_line && -n $check_line ]] || fail 'ug-agent-setup must swap the code, check the tools and prune old pins'
  ((prune_line > swap_line)) || fail 'setup must swap the code before it prunes old pins'
  ((prune_line > check_line)) || fail 'setup must finish its success checks before it prunes old pins'
  assert_contains 'ug_prune_pins || ug_die ug-agent-setup "old pins could not be removed' "$(cat "$script")" \
    'setup reports a failed prune instead of a generic stop'
}

t_12_28() {
  local row watch root before after changed
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/services.bash"
  row=$(ug_services daemon | grep '^com.underground.agent-herdr|') || fail 'the services table has no herdr row'
  watch=$(cut -d'|' -f8 <<<"$row")
  root=$UG_TMPDIR/root
  mkdir -p "$root/code/bin" "$root/code/zsh" "$root/herdr-core/1.0" "$root/herdr-core/2.0" ||
    fail 'cannot make the watched tree'
  printf '#!/bin/bash\n' >"$root/code/agent-herdr"
  printf '#!/bin/bash\nreal=%s\n' "$root/herdr-core/2.0/herdr-core" >"$root/code/bin/herdr-core"
  printf 'agent env\n' >"$root/code/agent-env"
  printf 'zsh\n' >"$root/code/zsh/.zshenv"
  printf 'old\n' >"$root/herdr-core/1.0/herdr-core"
  printf 'new\n' >"$root/herdr-core/2.0/herdr-core"
  printf 'root=%s\nowner_data=data\n' "$root" >"$UG_TMPDIR/facts"
  ug_facts_file=$UG_TMPDIR/facts
  watch=$(ug_service_expand "$watch") || fail 'cannot expand the herdr watch'
  [[ " $watch " != *" $root/herdr-core "* ]] || fail 'the herdr watch must not cover every pin directory'
  before=$(ug_code_sum "$watch") || fail 'cannot sum the herdr watch'
  mv "$root/herdr-core/1.0" "$UG_TMPDIR/old-pin" || fail 'cannot drop the old pin'
  after=$(ug_code_sum "$watch") || fail 'cannot sum the herdr watch after pruning'
  assert_eq "$before" "$after" 'pruning an old herdr-core pin leaves the watch sum stable'
  printf '#!/bin/bash\nreal=%s\n' "$root/herdr-core/1.0/herdr-core" >"$root/code/bin/herdr-core"
  changed=$(ug_code_sum "$watch") || fail 'cannot sum the herdr watch after a pin change'
  [[ $changed != "$after" ]] || fail 'a changed active herdr-core pin must change the watch sum'
}

t_12_29() {
  local dir rc stubs old_path
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  dir=$UG_TMPDIR/pins
  mkdir -p "$dir/1.0" "$dir/2.0" "$dir/keep" || fail 'cannot make the pin dir'
  ug_pinned test 2.0 "$dir" "$dir/keep" "$dir/2.0" >/dev/null
  stubs=$UG_TMPDIR/stubs
  mkdir -p "$stubs"
  printf '#!/bin/sh\nprintf "rm: denied\\n" >&2\nexit 1\n' >"$stubs/rm"
  chmod +x "$stubs/rm"
  old_path=$PATH
  PATH="$stubs:$PATH"
  rc=0
  ug_prune_pins >"$UG_TMPDIR/prune.out" 2>"$UG_TMPDIR/prune.err" || rc=$?
  PATH=$old_path
  assert_eq 1 "$rc" 'a failed pin removal fails the prune'
  assert_eq '' "$(cat "$UG_TMPDIR/prune.out")" 'a failed pin removal is not reported as success'
  assert_contains 'ug_prune: cannot remove' "$(cat "$UG_TMPDIR/prune.err")" 'the error names the failed removal'
  assert_contains 'ug_prune_pins: test: cannot remove old pins from' "$(cat "$UG_TMPDIR/prune.err")" \
    'the error names the tool whose pins failed'
  [[ -d $dir/1.0 && -d $dir/2.0 ]] || fail 'a failed removal leaves the pin tree in place'
}

t_12_25() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup body start hermes_cfg hermes_guard launcher flag rc out spec
  local -a launcher_args
  ug_mktemp_dir
  body=$(cat "$script") || fail 'cannot read ug-agent-setup'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/agy-plugin/plugin.json" "$src/host/agent/agy-plugin/hooks.json" "$src/host/agent/agy-plugin/omp-guard.mjs" "$code.new/agy-plugins/underground/"' "$body" \
    'setup installs the omp and pi guard root-owned beside the agy plugin'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/agy-plugin/hooks/guard.mjs" "$src/host/agent/agy-plugin/hooks/rules.mjs" "$code.new/agy-plugins/underground/hooks/"' "$body" \
    'setup installs the agy hook and the shared rules root-owned'
  assert_contains 'render "host/agent/hermes/config.yaml"' "$body" \
    'setup renders the hermes managed config template'
  assert_contains 'render "host/agent/hermes/guard.py"' "$body" \
    'setup renders the hermes guard template'
  assert_contains 'for name in agent-start agent-env agent-dream agent-opencode agent-hermes agent-home-tar agent-unpack carly-omp agent-pf.conf agent-pf-load; do' "$body" \
    'setup renders the agent-hermes supervisor template'
  assert_contains '"$rendered_dir/agent-hermes"' "$body" \
    'setup installs the agent-hermes supervisor'
  assert_contains 'hermes_password_set()' "$body" \
    'setup checks whether the hermes webapp password is set'
  assert_contains "ug_say warn \"hermes webapp\" \"no password set; in a herdr-core terminal run hermes webapp password as \$agent_user; read \$root/logs/agent-hermes.log for failures\"" "$body" \
    'setup warns how the agent sets the missing hermes webapp password'
  assert_contains 'ln -s "$hermes_bin" "$code.new/bin/hermes"' "$body" \
    'setup links the pinned hermes CLI into code/bin'
  assert_contains 'ln -s "$code/agent-start" "$code.new/session-bin/hermes"' "$body" \
    'setup links session-bin/hermes at agent-start'
  assert_contains 'install -m 444 -o root -g wheel "$rendered_dir/config.yaml" "$code.new/hermes/config.yaml"' "$body" \
    'setup installs the root-owned hermes managed config'
  assert_contains 'install -m 555 -o root -g wheel "$rendered_dir/guard.py" "$code.new/hermes/guard.py"' "$body" \
    'setup installs the root-owned executable hermes guard'
  pinned_line=$(grep '^ug_pinned hermes ' "$script")
  [[ -n $pinned_line ]] || fail 'setup calls ug_pinned for hermes'
  for token in '"$hermes_pin"' '"$hermes_root"' '"$hermes_dir"' '"$hermes_tgz"' '"$hermes_uv_tgz"' '"$hermes_python_tgz"' '"$hermes_cache"' '"$hermes_cache_sha"'; do
    assert_contains "$token" "$pinned_line" 'setup prunes old hermes pins and their archives'
  done
  hermes_cfg=$UG_TMPDIR/hermes-config.yaml
  hermes_guard=$UG_TMPDIR/hermes-guard.py
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$hermes_cfg" ROOT=/Library/Underground ||
    fail 'the hermes managed config does not render'
  assert_contains 'command: "/Library/Underground/code/hermes/guard.py"' "$(cat "$hermes_cfg")" \
    'the hermes managed config runs the installed guard alongside the shared rules'
  assert_contains 'fail_closed: true' "$(cat "$hermes_cfg")" \
    'the hermes pre_tool_call guard fails closed'
  assert_contains 'pre_llm_call:' "$(cat "$hermes_cfg")" \
    'the hermes managed config injects the underground instructions'
  assert_contains 'webapp:' "$(cat "$hermes_cfg")" 'the hermes managed config has a webapp block'
  assert_contains 'enabled: true' "$(cat "$hermes_cfg")" 'the hermes managed config enables the webapp'
  assert_contains 'port: 9120' "$(cat "$hermes_cfg")" 'the hermes managed config serves the webapp on port 9120'
  assert_contains 'host: 127.0.0.1' "$(cat "$hermes_cfg")" \
    'the hermes managed config binds the webapp to loopback'
  assert_contains 'public_url: ""' "$(cat "$hermes_cfg")" 'the hermes managed config leaves public_url empty'
  [[ $(cat "$hermes_cfg") != *UG_HERMES_HOST* ]] || fail 'the hermes managed config still uses a runtime webapp host'
  render "$UG_REPO_ROOT/host/agent/hermes/guard.py" "$hermes_guard" ROOT=/Library/Underground ||
    fail 'the hermes guard does not render'
  cmp -s "$UG_REPO_ROOT/host/agent/hermes/guard.py" "$hermes_guard" ||
    fail 'the rendered hermes guard must match its source'
  start=$(cat "$UG_REPO_ROOT/host/agent/agent-start") || fail 'cannot read agent-start'
  assert_contains 'guard=$code/agy-plugins/underground/omp-guard.mjs' "$start" \
    'agent-start loads the guard from the root-owned code tree'
  assert_contains '--extension "$guard"' "$start" \
    'agent-start passes the guard extension to omp and pi'
  body=$(sed -n '/^ug_hermes_launcher()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ug_hermes_launcher'
  launcher=$UG_TMPDIR/hermes-launcher
  (
    root=$UG_TMPDIR/root
    eval "$body"
    ug_hermes_launcher /usr/bin/python3 "$root"
  ) >"$launcher" || fail 'cannot render the hermes launcher'
  chmod +x "$launcher" || fail 'cannot make the hermes launcher executable'
  for spec in '--safe-mode' '--ignore-user-config' '-- chat --safe' '-- chat --ignore-user-conf'; do
    read -r -a launcher_args <<<"$spec"
    flag=${launcher_args[${#launcher_args[@]}-1]}
    rc=0
    out=$(cd / && env -i PATH=/usr/bin:/bin "$launcher" "${launcher_args[@]}" 2>&1) || rc=$?
    assert_eq 2 "$rc" "the hermes launcher rejects $spec"
    assert_eq "hermes: $flag is disabled by underground; the managed config and scope always apply" "$out" \
      "the hermes launcher names the rejected $flag flag"
  done
}

t_12_16() {
  local script body printf_line record_line
  script=$UG_REPO_ROOT/host/bin/ug-setup
  body=$(cat "$script") || fail 'cannot read ug-setup'
  assert_contains 'to_do_once "$data/shown" "herdr-machine $host"' "$body" \
    'the herdr to-do key names the host it names in the text'
  assert_contains 'to_do_once "$data/shown" opencode-pair' "$body" \
    'the opencode to-do is shown once'
  body=$(sed -n '/^finish()/,/^}/p' "$script") || fail 'cannot read finish'
  printf_line=$(grep -n "printf '  %d" <<<"$body" | head -1 | cut -d: -f1)
  record_line=$(grep -n 'ug_record_shown' <<<"$body" | head -1 | cut -d: -f1)
  [[ -n $printf_line && -n $record_line ]] || fail 'finish must print the to-do and record the shown key'
  ((printf_line < record_line)) || fail 'finish must print the to-do before it records the shown key'
}

t_12_24() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup body stub calls state out call_line status_line
  ug_mktemp_dir
  body=$(sed -n '/^ensure_opencode_service_env()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ensure_opencode_service_env'
  mkdir -p "$UG_TMPDIR/code/bin" || fail 'cannot make the code dir'
  stub=$UG_TMPDIR/code/bin/opencode
  calls=$UG_TMPDIR/calls
  state=$UG_TMPDIR/service-env
  cat >"$stub" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >>"$OC_CALLS"
case "$1 $2 $3" in
  'service get env')
    if [[ -f $OC_STATE ]]; then cat "$OC_STATE"; fi
    ;;
  'service set env')
    [[ $4 == OPENCODE_DISABLE_CLAUDE_CODE_PROMPT && $5 == 1 ]] || exit 1
    printf '1\n' >"$OC_STATE"
    ;;
  *) exit 2 ;;
esac
STUB
  chmod +x "$stub" || fail 'cannot write the opencode stub'

  run_env() {
    (
      export OC_CALLS=$calls OC_STATE=$state
      ug_say() { printf '%s|%s|%s\n' "$1" "$2" "$3"; }
      ug_die() { printf 'die|%s\n' "$*"; exit 1; }
      ug_as() { shift; "$@"; }
      agent_user=agent
      code=$UG_TMPDIR/code
      eval "$body"
      ensure_opencode_service_env
    )
  }

  out=$(run_env)
  assert_contains 'changed|opencode env|OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1' "$out" \
    'setup stores the service env when it is unset'
  assert_eq 'service get env OPENCODE_DISABLE_CLAUDE_CODE_PROMPT
service set env OPENCODE_DISABLE_CLAUDE_CODE_PROMPT 1' "$(cat "$calls")" \
    'setup reads the key before it sets it'

  out=$(run_env)
  assert_contains 'ok|opencode env|OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1' "$out" \
    'setup reports the stored service env as ok'
  assert_eq 1 "$(grep -c '^service set env' "$calls")" 'setup does not set the service env again'

  printf '0\n' >"$state"
  out=$(run_env)
  assert_contains 'changed|opencode env|' "$out" 'setup replaces a service env value other than 1'
  assert_eq 2 "$(grep -c '^service set env' "$calls")" 'setup sets the service env once more for a wrong value'

  call_line=$(grep -n '^ensure_opencode_service_env$' "$script" | head -1 | cut -d: -f1)
  status_line=$(grep -n '^opencode_url=$(opencode_service_url)$' "$script" | head -1 | cut -d: -f1)
  [[ -n $call_line && -n $status_line ]] || fail 'the service env and status calls are missing from ug-agent-setup'
  ((call_line < status_line)) || fail 'setup must store the service env before it checks or starts the service'
}

t_12_26() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup body calls
  ug_mktemp_dir
  body=$(sed -n '/^opencode_service_url()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define opencode_service_url'
  mkdir -p "$UG_TMPDIR/code/bin" || fail 'cannot make the code dir'
  calls=$UG_TMPDIR/calls
  cat >"$UG_TMPDIR/code/bin/opencode" <<EOF
#!/bin/bash
printf 'opencode %s\n' "\$*" >>'$calls'
case "\$1 \$2" in
  'service status')
    if [[ -f '$UG_TMPDIR/up' ]]; then printf 'http://127.0.0.1:49375\n'; else printf 'stopped\n'; fi
    ;;
esac
EOF
  cat >"$UG_TMPDIR/code/agent-opencode" <<EOF
#!/bin/bash
printf 'agent-opencode %s leak=%s\n' "\$*" "\${LEAK:-none}" >>'$calls'
: >'$UG_TMPDIR/up'
EOF
  chmod +x "$UG_TMPDIR/code/bin/opencode" "$UG_TMPDIR/code/agent-opencode" || fail 'cannot write the opencode stubs'

  run_env() {
    (
      ug_as() { shift; "$@"; }
      agent_user=agent
      code=$UG_TMPDIR/code
      LEAK=1
      eval "$body"
      opencode_service_url
    )
  }

  assert_eq 'http://127.0.0.1:49375' "$(run_env)" 'setup returns the service URL after the start'
  assert_eq 'opencode service status
agent-opencode --once leak=none
opencode service status' "$(cat "$calls")" \
    'setup starts the service through agent-opencode in a clean environment'

  : >"$calls"
  assert_eq 'http://127.0.0.1:49375' "$(run_env)" 'setup returns the URL of a running service'
  assert_eq 'opencode service status' "$(cat "$calls")" 'setup leaves a running service alone'
  [[ $(grep -c 'service start' "$script") == 0 ]] ||
    fail 'ug-agent-setup must not start the service with the caller environment'
}

t_12_30() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup body root bin calls out
  body=$(sed -n '/^ug_hermes_version()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ug_hermes_version'
  ug_mktemp_dir
  root=$UG_TMPDIR/root
  bin=$UG_TMPDIR/hermes
  calls=$UG_TMPDIR/hermes.calls
  mkdir -p "$root" || fail 'cannot make the hermes check root'
  printf '#!/bin/sh\nprintf "HOME=%%s\\nHERMES_HOME=%%s\\nDISABLE=%%s\\nPATH=%%s\\nARGS=%%s\\n" "$HOME" "$HERMES_HOME" "${HERMES_DISABLE_LAZY_INSTALLS-}" "$PATH" "$*" >%q\nprintf "Hermes Agent v1.0.5\\n"\n' "$calls" >"$bin" ||
    fail 'cannot write the fake hermes executable'
  chmod +x "$bin" || fail 'cannot make the fake hermes executable'

  run_ver() {
    (
      root=$root
      agent_user=$(id -un)
      chown() { :; }
      chmod() { :; }
      ug_as() { shift; "$@"; }
      eval "$body"
      ug_hermes_version "$@"
    )
  }

  out=$(run_ver "$bin") || fail 'ug_hermes_version failed'
  assert_eq 'Hermes Agent v1.0.5' "$out" 'ug_hermes_version prints the hermes --version output'
  assert_eq "$(sed -n 's/^HOME=//p' "$calls")" "$(sed -n 's/^HERMES_HOME=//p' "$calls")" \
    'ug_hermes_version points HERMES_HOME at its temporary home'
  assert_contains "$root/.hermes-check." "$(sed -n 's/^HOME=//p' "$calls")" \
    'ug_hermes_version runs hermes from a temporary home under root'
  assert_eq 1 "$(sed -n 's/^DISABLE=//p' "$calls")" 'ug_hermes_version disables hermes lazy installs'
  assert_eq '/usr/bin:/bin:/usr/sbin:/sbin' "$(sed -n 's/^PATH=//p' "$calls")" \
    'ug_hermes_version runs hermes with a fixed PATH'
  assert_eq '--version' "$(sed -n 's/^ARGS=//p' "$calls")" 'ug_hermes_version asks hermes for --version'
  [[ -z $(find "$root" -mindepth 1 -maxdepth 1 -name '.hermes-check.*' -print -quit) ]] ||
    fail 'ug_hermes_version leaves its temporary home behind'
}

t_12_31() {
  local script=$UG_REPO_ROOT/host/bin/ug-setup body
  body=$(sed -n '/^setup_sources()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-setup must define setup_sources'
  assert_contains '  ? target in the agent home (.omp/agent, .pi/agent, .config/opencode or .claude; .hermes follows from .omp/agent like OpenCode, placing only harnesses/hermes/config.yaml): ' \
    "$body" 'the setup target prompt says .hermes follows from .omp/agent with only harnesses/hermes/config.yaml'
  [[ $body != *'no .hermes target'* ]] || fail 'the setup target prompt must not say .hermes has no target'
  assert_contains '.pi/agent, .config/opencode, .claude and .hermes follow from it when the repo has the files they need' \
    "$body" 'the setup sources reminder lists .hermes as a derived target'
  assert_contains "places only harnesses/hermes/config.yaml at ~/.hermes/config.yaml like OpenCode, so model.default needs no hermes setup; credentials are separate: run hermes auth as" \
    "$body" 'setup says Hermes config comes from agent-config and credentials need hermes auth'
  [[ $body != *"run 'hermes setup'"* && $body != *'run hermes setup'* ]] ||
    fail 'setup must not tell the owner to run hermes setup for model.default'
}

t_12_32() {
  local script body hermes_cfg stub launcher mods empty_mods module rc out
  local root order policy_body agent_body version_body pth_body provider_body policy_bin policy_log policy_fail real_launcher
  local pth_venv pth_file provider_bin provider_home digest_body digest_a digest_b baseline changed rel identity_block digest_root
  local -a modules=(anthropic fastapi uvicorn starlette python_multipart mcp httpx2 acp ptyprocess croniter)
  ug_mktemp_dir
  script=$UG_REPO_ROOT/host/bin/ug-agent-setup
  body=$(cat "$script") || fail 'cannot read ug-agent-setup'
  assert_contains 'hermes_extras=(anthropic web mcp acp)' "$body" \
    'setup derives the hermes extras from the anthropic, web, mcp and acp list'
  assert_contains '"$hermes_uv" sync --frozen "${hermes_extra_args[@]}" --compile-bytecode --python "$hermes_python"' "$body" \
    'setup syncs hermes with the extras array arguments'
  [[ $body != *'--extra all'* ]] || fail 'setup must not sync the hermes all extra'
  [[ $body =~ hermes_launcher=[0-9]+ ]] ||
    fail 'setup keeps the hermes launcher identity so launcher changes are tracked'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/claude_model.py" "$code.new/claude_model.py"' "$body" \
    'setup installs the claude_model library root-owned in code'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/hermes/underground_hermes.py" "$code.new/hermes/underground_hermes.py"' "$body" \
    'setup installs the underground_hermes module root-owned in code/hermes'
  assert_contains 'ug_hermes_claude_agent "$hermes_source"' "$body" \
    'setup installs the claude-agent bundled model provider'
  assert_contains 'model-providers/claude-agent' "$body" \
    'setup places claude-agent in the bundled model-providers directory'
  assert_contains '"$src/host/agent/hermes/claude-agent/__init__.py"' "$body" \
    'setup installs the claude-agent provider module'
  assert_contains '"$src/host/agent/hermes/claude-agent/plugin.yaml"' "$body" \
    'setup installs the claude-agent provider manifest'
  assert_contains 'ug_hermes_policy "$code/bin/hermes"' "$body" \
    'setup runs the installed hermes launcher policy check'
  assert_contains 'hermes policy check failed' "$body" \
    'setup fails loudly when the hermes policy check fails'
  assert_contains 'fix the policy violations above, then run host/bin/ug-agent-setup as the owner again' "$body" \
    'setup prints recovery instructions for policy violations'
  assert_contains 'ug_hermes_claude_model_path "$hermes_venv" "$code"' "$body" \
    'setup adds code to the pinned Hermes Python path'
  assert_contains 'underground_claude_model.pth' "$body" \
    'setup installs a .pth linking code/claude_model.py into the Hermes venv'
  assert_contains 'ug_hermes_provider "$hermes_venv/bin/python" "$code"' "$body" \
    'setup checks the installed claude-agent provider registration'
  assert_contains 'the pinned Hermes Python cannot register the claude-agent provider' "$body" \
    'setup fails loudly when the provider cannot import'
  assert_contains 'ug_hermes_code_digest "$src"' "$body" \
    'setup computes the claude-agent code digest'
  assert_contains 'hermes_code_sha256=' "$body" \
    'setup includes the claude-agent code digest in the hermes stamp'
  [[ $(grep -c 'hermes_code_sha256' "$script") == 1 ]] ||
    fail 'the Hermes code digest must appear only in the rendered hermes stamp'
  identity_block=$(sed -n '/^hermes_identity=/,/^install -d/p' "$script")
  [[ $identity_block != *'hermes_code'* ]] ||
    fail 'the Hermes venv identity must not include the provider code digest'
  assert_contains '@ROOT@/code/hermes/stamp' "$(grep '^com\.underground\.agent-hermes|' "$UG_REPO_ROOT/host/services")" \
    'host/services watches code/hermes/stamp for gateway reloads'
  agent_body=$(sed -n '/^ug_hermes_claude_agent()/,/^}/p' "$script")
  [[ -n $agent_body ]] || fail 'ug-agent-setup must define ug_hermes_claude_agent'
  [[ $agent_body != *'rm -rf'* ]] || fail 'ug_hermes_claude_agent must not remove the plugin with rm -rf'

  hermes_cfg=$UG_TMPDIR/hermes-config.yaml
  render "$UG_REPO_ROOT/host/agent/hermes/config.yaml" "$hermes_cfg" ROOT=/Library/Underground ||
    fail 'the hermes managed config does not render'
  assert_contains 'security:' "$(cat "$hermes_cfg")" 'the hermes managed config has a security block'
  assert_contains 'allow_lazy_installs: false' "$(cat "$hermes_cfg")" \
    'the hermes managed config disables lazy installs'
  policy_body=$(sed -n '/^ug_hermes_policy()/,/^}/p' "$script")
  [[ -n $policy_body ]] || fail 'ug-agent-setup must define ug_hermes_policy'
  assert_contains 'HOME="$agent_home"' "$policy_body" \
    'the hermes policy check runs with the real agent home'
  assert_contains 'HERMES_HOME="$agent_home/.hermes"' "$policy_body" \
    'the hermes policy check runs with the agent HERMES_HOME'
  assert_contains 'HERMES_MANAGED_DIR="$root/code/hermes"' "$policy_body" \
    'the hermes policy check runs with the managed hermes dir'
  assert_contains '"$bin" --ug-check-policy' "$policy_body" \
    'the hermes policy check runs the installed launcher with --ug-check-policy'

  body=$(sed -n '/^ug_hermes_launcher()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ug_hermes_launcher'
  stub=$UG_TMPDIR/hermes-python
  cat >"$stub" <<'STUB'
#!/usr/bin/python3
import os
import sys

args = sys.argv[1:]
if args[:2] != ["-I", "-c"] or len(args) < 3:
    sys.stderr.write("unexpected python arguments\n")
    raise SystemExit(64)
code = args[2]
if "hermes_cli.main" in code:
    print("MAIN")
    raise SystemExit(0)
if "underground_hermes.check_policy" in code:
    exec(compile(code, "<check-policy>", "exec"), {"__name__": "__main__"})
    raise SystemExit(0)
if len(args) != 3:
    sys.stderr.write("unexpected extra python arguments\n")
    raise SystemExit(64)
fake = os.environ.get("UG_FAKE_MODULES", "")
here = os.path.dirname(os.path.abspath(sys.argv[0]))
stdlib = [
    path for path in sys.path
    if path and path != here
    and "site-packages" not in path and "dist-packages" not in path
]
sys.path[:] = ([fake] if fake else []) + stdlib
exec(compile(code, "<check-extras>", "exec"), {"__name__": "__main__"})
STUB
  chmod +x "$stub" || fail 'cannot make the hermes python stub'
  launcher=$UG_TMPDIR/hermes-launcher
  (
    root=$UG_TMPDIR/root
    eval "$body"
    ug_hermes_launcher "$stub" "$root"
  ) >"$launcher" || fail 'cannot render the hermes launcher'
  chmod +x "$launcher" || fail 'cannot make the hermes launcher executable'

  mods=$UG_TMPDIR/fake-modules
  empty_mods=$UG_TMPDIR/empty-modules
  mkdir -p "$mods" "$empty_mods" || fail 'cannot make the fake module directories'
  for module in "${modules[@]}"; do
    : >"$mods/$module.py" || fail "cannot write the fake $module module"
  done
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin UG_FAKE_MODULES="$mods" "$launcher" --ug-check-extras 2>"$UG_TMPDIR/launcher.err") || rc=$?
  assert_eq 0 "$rc" 'the launcher extras check exits 0 when the required imports exist'
  assert_eq '' "$out" 'the launcher extras check is silent on success'
  assert_eq '' "$(cat "$UG_TMPDIR/launcher.err")" 'the launcher extras check writes nothing on success'
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin UG_FAKE_MODULES="$empty_mods" "$launcher" --ug-check-extras 2>"$UG_TMPDIR/launcher.err") || rc=$?
  assert_eq 1 "$rc" 'the launcher extras check exits nonzero when required imports are missing'
  assert_eq "$(printf '%s\n' "${modules[@]}")" "$out" 'the launcher extras check prints missing module names'
  assert_eq '' "$(cat "$UG_TMPDIR/launcher.err")" 'the launcher extras check writes missing names to stdout only'
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin UG_FAKE_MODULES="$empty_mods" "$launcher" chat --ug-check-extras 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the launcher passes --ug-check-extras after a prompt to hermes'
  assert_eq 'MAIN' "$out" 'the launcher does not intercept --ug-check-extras with another argument'
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin UG_FAKE_MODULES="$empty_mods" "$launcher" --ug-check-extras chat 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the launcher passes --ug-check-extras before a trailing argument to hermes'
  assert_eq 'MAIN' "$out" 'the launcher does not intercept --ug-check-extras with a trailing argument'

  policy_bin=$UG_TMPDIR/policy-bin
  policy_log=$UG_TMPDIR/policy.calls
  policy_fail=$UG_TMPDIR/policy.fail
  cat >"$policy_bin" <<EOF
#!/bin/sh
printf 'HOME=%s\nHERMES_HOME=%s\nHERMES_MANAGED_DIR=%s\nARGS=%s\n' "\$HOME" "\$HERMES_HOME" "\$HERMES_MANAGED_DIR" "\$*" >'$policy_log'
if [ -e '$policy_fail' ]; then
  printf 'policy violation: test\n' >&2
  exit 1
fi
EOF
  chmod +x "$policy_bin" || fail 'cannot make the policy probe executable'
  rc=0
  out=$(
    root=$UG_TMPDIR/root
    agent_home=$UG_TMPDIR/agent-home
    agent_user=$(id -un)
    ug_as() { shift; "$@"; }
    eval "$policy_body"
    ug_hermes_policy "$policy_bin"
  ) || rc=$?
  assert_eq 0 "$rc" 'ug_hermes_policy exits 0 when check_policy returns None'
  assert_eq "HOME=$UG_TMPDIR/agent-home
HERMES_HOME=$UG_TMPDIR/agent-home/.hermes
HERMES_MANAGED_DIR=$UG_TMPDIR/root/code/hermes
ARGS=--ug-check-policy" "$(cat "$policy_log")" \
    'the policy check runs as the agent with its real home and managed dir'
  : >"$policy_fail"
  rc=0
  out=$(
    root=$UG_TMPDIR/root
    agent_home=$UG_TMPDIR/agent-home
    agent_user=$(id -un)
    ug_as() { shift; "$@"; }
    eval "$policy_body"
    ug_hermes_policy "$policy_bin"
  ) || rc=$?
  assert_eq 1 "$rc" 'ug_hermes_policy reports a policy violation'
  assert_contains 'policy violation: test' "$out" 'the policy check prints the violation'
  rm -f "$policy_fail"

  pth_venv=$UG_TMPDIR/pth-venv
  mkdir -p "$pth_venv/lib/python3.14/site-packages" || fail 'cannot make the fake Hermes venv'
  pth_body=$(sed -n '/^ug_hermes_claude_model_path()/,/^}/p' "$script")
  [[ -n $pth_body ]] || fail 'ug-agent-setup must define ug_hermes_claude_model_path'
  assert_contains 'underground_claude_model.pth' "$pth_body" \
    'the pinned Python path helper writes the venv .pth file'
  assert_contains 'chown root:wheel "$pth"' "$pth_body" \
    'the Hermes venv .pth is owned by root'
  assert_contains 'chmod 444 "$pth"' "$pth_body" \
    'the Hermes venv .pth is read-only'
  rc=0
  out=$(
    chown() { :; }
    eval "$pth_body"
    ug_hermes_claude_model_path "$pth_venv" "$UG_TMPDIR/root/code"
  ) || rc=$?
  assert_eq 0 "$rc" 'ug_hermes_claude_model_path installs the pinned Python path file'
  pth_file=$pth_venv/lib/python3.14/site-packages/underground_claude_model.pth
  assert_eq "$UG_TMPDIR/root/code" "$(cat "$pth_file")" \
    'the Hermes venv .pth points at code/claude_model.py'
  assert_eq 444 "$(stat -f '%Lp' "$pth_file")" 'the Hermes venv .pth is mode 444'

  provider_body=$(sed -n '/^ug_hermes_provider()/,/^}/p' "$script")
  [[ -n $provider_body ]] || fail 'ug-agent-setup must define ug_hermes_provider'
  assert_contains 'HERMES_DISABLE_LAZY_INSTALLS=1' "$provider_body" \
    'the provider check disables lazy installs'
  assert_contains 'providers.get_provider_profile("claude-agent")' "$provider_body" \
    'the provider check asks Hermes for the bundled claude-agent profile'
  assert_contains 'providers.provider_source("claude-agent")' "$provider_body" \
    'the provider check confirms claude-agent comes from the bundled install'
  assert_contains 'claude_model.__file__' "$provider_body" \
    'the provider check confirms the installed claude_model path'
  mkdir -p "$UG_TMPDIR/root" || fail 'cannot make the fake root for the provider check'
  provider_bin=$UG_TMPDIR/provider-bin
  provider_log=$UG_TMPDIR/provider.calls
  provider_fail=$UG_TMPDIR/provider.fail
  cat >"$provider_bin" <<EOF
#!/bin/sh
printf 'HOME=%s\nHERMES_HOME=%s\nDISABLE=%s\nPATH=%s\nARGS=%s\n' "\$HOME" "\$HERMES_HOME" "\$HERMES_DISABLE_LAZY_INSTALLS" "\$PATH" "\$*" >'$provider_log'
if [ -e '$provider_fail' ]; then
  printf 'claude-agent provider import failed\n' >&2
  exit 1
fi
EOF
  chmod +x "$provider_bin" || fail 'cannot make the provider probe executable'
  rc=0
  out=$(
    root=$UG_TMPDIR/root
    agent_user=$(id -un)
    ug_as() { shift; "$@"; }
    chown() { :; }
    chmod() { :; }
    eval "$provider_body"
    ug_hermes_provider "$provider_bin" "$UG_TMPDIR/root/code"
  ) || rc=$?
  assert_eq 0 "$rc" 'ug_hermes_provider exits 0 when the provider registers'
  assert_eq '' "$out" 'ug_hermes_provider is silent on success'
  provider_home=$(sed -n 's/^HOME=//p' "$provider_log")
  assert_contains "$UG_TMPDIR/root/.hermes-provider." "$provider_home" \
    'ug_hermes_provider uses a disposable home under root'
  assert_eq "$provider_home" "$(sed -n 's/^HERMES_HOME=//p' "$provider_log")" \
    'ug_hermes_provider points HERMES_HOME at the disposable home'
  assert_eq 1 "$(sed -n 's/^DISABLE=//p' "$provider_log")" \
    'ug_hermes_provider disables Hermes lazy installs'
  assert_eq /usr/bin:/bin:/usr/sbin:/sbin "$(sed -n 's/^PATH=//p' "$provider_log")" \
    'ug_hermes_provider runs the provider check with a fixed clean PATH'
  assert_contains "ARGS=-I -c " "$(cat "$provider_log")" \
    'ug_hermes_provider runs the pinned Python isolated'
  assert_contains "$UG_TMPDIR/root/code/claude_model.py" "$(cat "$provider_log")" \
    'ug_hermes_provider checks the installed claude_model location'
  [[ ! -e $provider_home ]] || fail 'ug_hermes_provider leaves its disposable home behind'
  : >"$provider_fail"
  rc=0
  out=$(
    root=$UG_TMPDIR/root
    agent_user=$(id -un)
    ug_as() { shift; "$@"; }
    chown() { :; }
    chmod() { :; }
    eval "$provider_body"
    ug_hermes_provider "$provider_bin" "$UG_TMPDIR/root/code"
  ) || rc=$?
  assert_eq 1 "$rc" 'ug_hermes_provider fails when the provider cannot register'
  assert_contains 'claude-agent provider import failed' "$out" \
    'ug_hermes_provider prints the provider import failure'
  rm -f "$provider_fail"

  digest_body=$(sed -n '/^ug_hermes_code_digest()/,/^}/p' "$script")
  [[ -n $digest_body ]] || fail 'ug-agent-setup must define ug_hermes_code_digest'
  assert_contains 'host/agent/claude_model.py' "$digest_body" \
    'the Hermes code digest covers claude_model.py'
  assert_contains 'host/agent/hermes/underground_hermes.py' "$digest_body" \
    'the Hermes code digest covers underground_hermes.py'
  assert_contains 'host/agent/hermes/claude-agent/__init__.py' "$digest_body" \
    'the Hermes code digest covers the bundled provider module'
  assert_contains 'host/agent/hermes/claude-agent/plugin.yaml' "$digest_body" \
    'the Hermes code digest covers the bundled provider manifest'
  digest_a=$UG_TMPDIR/digest-a
  digest_b=$UG_TMPDIR/digest-b
  mkdir -p "$digest_a/host/agent/hermes/claude-agent" "$digest_b/host/agent/hermes/claude-agent" ||
    fail 'cannot make the Hermes digest fixture trees'
  for digest_root in "$digest_a" "$digest_b"; do
    printf 'claude model\n' >"$digest_root/host/agent/claude_model.py" || fail 'cannot write the digest fixture'
    printf 'underground hermes\n' >"$digest_root/host/agent/hermes/underground_hermes.py" || fail 'cannot write the digest fixture'
    printf 'provider module\n' >"$digest_root/host/agent/hermes/claude-agent/__init__.py" || fail 'cannot write the digest fixture'
    printf 'name: claude-agent\n' >"$digest_root/host/agent/hermes/claude-agent/plugin.yaml" || fail 'cannot write the digest fixture'
  done
  run_digest() {
    (
      eval "$digest_body"
      ug_hermes_code_digest "$1"
    )
  }
  baseline=$(run_digest "$digest_a") || fail 'ug_hermes_code_digest failed'
  [[ $baseline =~ ^[0-9a-f]{64}$ ]] || fail "ug_hermes_code_digest is not a sha256: [$baseline]"
  assert_eq "$baseline" "$(run_digest "$digest_b")" \
    'the Hermes code digest is stable across checkout paths'
  for rel in host/agent/claude_model.py host/agent/hermes/underground_hermes.py host/agent/hermes/claude-agent/__init__.py host/agent/hermes/claude-agent/plugin.yaml; do
    printf 'changed\n' >>"$digest_a/$rel" || fail "cannot change $rel in the digest fixture"
    changed=$(run_digest "$digest_a") || fail "ug_hermes_code_digest failed after changing $rel"
    [[ $changed != "$baseline" ]] || fail "the Hermes code digest ignores $rel"
    cp "$digest_b/$rel" "$digest_a/$rel" || fail "cannot restore $rel in the digest fixture"
  done

  root=$UG_TMPDIR/root
  order=$UG_TMPDIR/order
  mkdir -p "$root/code/hermes/hermes_cli" || fail 'cannot make the launcher fake module tree'
  printf 'MARK = "library"\n' >"$root/code/claude_model.py" || fail 'cannot write the fake claude_model library'
  cat >"$root/code/hermes/underground_hermes.py" <<EOF
import os
import sys
from pathlib import Path
import claude_model

ROOT = r"$root"
ORDER = r"$order"


def configure():
    if Path(ROOT + "/code/hermes/configure-violation").exists():
        raise RuntimeError("configure policy violation")
    assert os.environ.get("HERMES_MANAGED_DIR") == ROOT + "/code/hermes"
    assert ROOT + "/code/hermes" in sys.path
    assert ROOT + "/code" in sys.path
    assert claude_model.MARK == "library"
    with open(ORDER, "a", encoding="utf-8") as handle:
        handle.write("configure\n")


def check_policy():
    if Path(ROOT + "/code/hermes/policy-violation").exists():
        raise RuntimeError("policy violation")
EOF
  : >"$root/code/hermes/hermes_cli/__init__.py" || fail 'cannot write the fake hermes_cli package'
  cat >"$root/code/hermes/hermes_cli/main.py" <<EOF
import sys


def main():
    if sys.argv[1:] in (["--version"], ["-V"]):
        print("Hermes Agent v1.0.5")
        return 0
    with open(r"$order", "a", encoding="utf-8") as handle:
        handle.write("main " + sys.argv[0] + "\n")
    return 0
EOF
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin "$launcher" --ug-check-policy 2>"$UG_TMPDIR/policy.err") || rc=$?
  assert_eq 0 "$rc" 'the launcher policy check exits 0 when check_policy returns None'
  assert_eq '' "$out" 'the launcher policy check is silent on success'
  assert_eq '' "$(cat "$UG_TMPDIR/policy.err")" 'the launcher policy check writes nothing on success'
  : >"$root/code/hermes/policy-violation"
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin "$launcher" --ug-check-policy 2>"$UG_TMPDIR/policy.err") || rc=$?
  assert_eq 1 "$rc" 'the launcher policy check exits nonzero when check_policy raises'
  assert_eq 'policy violation' "$(cat "$UG_TMPDIR/policy.err")" \
    'the launcher policy check prints only the safe policy message without a traceback'
  rm -f "$root/code/hermes/policy-violation"

  real_launcher=$UG_TMPDIR/hermes-launcher-real
  (
    root=$root
    eval "$body"
    ug_hermes_launcher /usr/bin/python3 "$root"
  ) >"$real_launcher" || fail 'cannot render the hermes launcher for the real python'
  chmod +x "$real_launcher" || fail 'cannot make the real hermes launcher executable'
  rm -f "$order"
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin "$real_launcher" chat 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the hermes launcher runs Hermes after configure'
  assert_eq "configure
main hermes" "$(cat "$order")" \
    'the launcher calls underground_hermes.configure before importing Hermes with claude_model importable'
  : >"$root/code/hermes/configure-violation"
  rm -f "$order"
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin "$real_launcher" chat 2>"$UG_TMPDIR/configure.err") || rc=$?
  assert_eq 1 "$rc" 'the launcher exits nonzero when configure raises a policy RuntimeError'
  assert_eq '' "$out" 'the launcher configure policy failure prints nothing to stdout'
  assert_eq 'configure policy violation' "$(cat "$UG_TMPDIR/configure.err")" \
    'the launcher configure policy failure prints only the safe actionable message without a traceback'
  [[ ! -e $order ]] || fail 'a configure policy failure stops before Hermes imports'
  rm -f "$root/code/hermes/configure-violation"

  version_body=$(sed -n '/^ug_hermes_version()/,/^}/p' "$script")
  [[ -n $version_body ]] || fail 'ug-agent-setup must define ug_hermes_version'
  run_version() {
    (
      root=$root
      agent_user=$(id -un)
      chown() { :; }
      chmod() { :; }
      ug_as() { shift; "$@"; }
      eval "$version_body"
      ug_hermes_version "$1"
    )
  }
  mv "$root/code/hermes/underground_hermes.py" "$UG_TMPDIR/underground_hermes.away" ||
    fail 'cannot hide the fake underground_hermes module'
  rc=0
  out=$(run_version "$real_launcher") || rc=$?
  assert_eq 0 "$rc" 'the real version probe exits 0 before the policy module is installed'
  assert_eq 'Hermes Agent v1.0.5' "$out" 'the real version probe answers before the policy module is installed'
  printf 'raise RuntimeError("old policy")\n' >"$root/code/hermes/underground_hermes.py" ||
    fail 'cannot write the pre-existing older policy module'
  rc=0
  out=$(run_version "$real_launcher") || rc=$?
  assert_eq 0 "$rc" 'the real version probe exits 0 with pre-existing older policy code'
  assert_eq 'Hermes Agent v1.0.5' "$out" 'the real version probe answers with pre-existing older policy code'
  rc=0
  out=$(cd / && env -i PATH=/usr/bin:/bin "$real_launcher" -V 2>&1) || rc=$?
  assert_eq 0 "$rc" 'the launcher answers -V without loading old policy code'
  assert_eq 'Hermes Agent v1.0.5' "$out" 'the launcher prints the Hermes version for -V without loading old policy code'
  mv "$UG_TMPDIR/underground_hermes.away" "$root/code/hermes/underground_hermes.py" ||
    fail 'cannot restore the fake underground_hermes module'
}

t_12_33() {
  local script helpers block base root agent_user fixture_user fixture_group
  local uvlog hermes_pin hermes_sha hermes_commit hermes_release hermes_uv_pin hermes_uv_sha hermes_uv_release
  local hermes_python_pin hermes_python_sha hermes_python_release old_pin new_pin cache cache_sha launcher rc block_launcher block_extras
  setup_pins
  ug_mktemp_dir
  script=$UG_REPO_ROOT/host/bin/ug-agent-setup
  helpers=$(sed -n '/^ug_hermes_version()/,/^trap /{ /^trap /d; p; }' "$script")
  [[ -n $helpers ]] || fail 'ug-agent-setup must define the hermes helpers'
  block=$(sed -n '/^hermes_root=\$root\/hermes$/,/^ug_hermes_claude_agent /{ /^ug_hermes_claude_agent /d; p; }' "$script")
  [[ -n $block ]] || fail 'ug-agent-setup must contain the hermes setup block'
  base=$UG_TMPDIR/hermes-setup
  root=$base/root
  agent_user=$(id -un)
  fixture_user=$agent_user
  fixture_group=$(id -gn)
  uvlog=$root/uv.log
  mkdir -p "$root/hermes" "$base/build/uv-archive" "$base/build/python-archive/bin" "$base/build/hermes-source" "$base/templates" ||
    fail 'cannot make the hermes setup fixture'
  : >"$uvlog"
  cat >"$base/build/uv-archive/uv" <<'UV'
#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
hermes_dir=${here%/uv}
hermes_root=${hermes_dir%/*}
root=${hermes_root%/*}
pin=${hermes_dir##*/}
printf 'args=%s\n' "$*" >>"$root/uv.log"
mkdir -p "$UV_CACHE_DIR"
if [[ -f $UV_CACHE_DIR/uv-cache-entry ]]; then
  printf 'reused=1\n' >>"$root/uv.log"
else
  printf 'reused=0\n' >>"$root/uv.log"
  printf 'cached-entry\n' >"$UV_CACHE_DIR/uv-cache-entry"
fi
mkdir -p "$UV_PROJECT_ENVIRONMENT/bin"
cat >"$UV_PROJECT_ENVIRONMENT/bin/python" <<PY
#!/bin/sh
for arg in "\$@"; do
  if [ "\$arg" = --version ]; then
    printf 'Hermes Agent v%s\n' "$pin"
    exit 0
  fi
done
exit 0
PY
chmod 755 "$UV_PROJECT_ENVIRONMENT/bin/python"
printf '#!/bin/sh\nexit 1\n' >"$UV_PROJECT_ENVIRONMENT/bin/hermes"
chmod 755 "$UV_PROJECT_ENVIRONMENT/bin/hermes"
UV
  chmod +x "$base/build/uv-archive/uv" || fail 'cannot make the uv stub executable'
  : >"$base/build/python-archive/bin/python3" || fail 'cannot write the python fixture'
  cat >"$base/build/hermes-source/pyproject.toml" <<'TOML'
[project]
name = "hermes"
exclude-newer = "2020-01-01"
TOML
  tar -czf "$base/templates/uv.tgz" -C "$base/build" uv-archive || fail 'cannot build the uv archive'
  tar -czf "$base/templates/python.tgz" -C "$base/build" python-archive || fail 'cannot build the python archive'
  tar -czf "$base/templates/hermes.tgz" -C "$base/build" hermes-source || fail 'cannot build the hermes archive'
  hermes_pin=$su_hermes
  hermes_sha=$su_hermes_sha
  hermes_commit=$su_hermes_commit
  hermes_release=$su_hermes_release
  hermes_uv_pin=$su_hermes_uv
  hermes_uv_sha=$su_hermes_uv_sha
  hermes_uv_release=$su_hermes_uv_release
  hermes_python_pin=$su_hermes_python
  hermes_python_sha=$su_hermes_python_sha
  hermes_python_release=$su_hermes_python_release
  make_archives() {
    cp "$base/templates/uv.tgz" "$root/hermes/hermes-uv-$hermes_uv_pin.tar.gz" || fail 'cannot stage the uv archive'
    cp "$base/templates/python.tgz" "$root/hermes/hermes-python-$hermes_python_pin.tar.gz" || fail 'cannot stage the python archive'
    cp "$base/templates/hermes.tgz" "$root/hermes/hermes-$1.tar.gz" || fail 'cannot stage the hermes archive'
  }
  uv_count() { grep -c '^args=' "$uvlog" 2>/dev/null || true; }
  uv_last() { sed -n "s/^$1=//p" "$uvlog" | tail -n 1; }
  run_hermes() {
    (
      local body=$1
      set -Eeuo pipefail
      # shellcheck source=/dev/null
      source "$UG_REPO_ROOT/host/lib/ug.bash"
      ug_say() { :; }
      ug_as() {
        shift
        "$@"
      }
      ug_fetch_pinned() { return 0; }
      chown() { :; }
      install() {
        local -a args=()
        while (($#)); do
          case $1 in
            -o|-g) shift 2 ;;
            *) args+=("$1"); shift ;;
          esac
        done
        /usr/bin/install "${args[@]}"
      }
      chmod() {
        local -a args=()
        local arg
        for arg in "$@"; do
          arg=${arg//a-w,a+rX/a+rX}
          args+=("$arg")
        done
        /bin/chmod "${args[@]}"
      }
      stat() {
        local out
        out=$(/usr/bin/stat "$@") || return $?
        out=${out//$fixture_user/root}
        out=${out//$fixture_group/wheel}
        printf '%s\n' "$out"
      }
      eval "$helpers" || exit 1
      eval "$body"
      ug_prune_pins
    )
  }
  make_archives "$hermes_pin"
  rc=0
  run_hermes "$block" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "the first hermes setup installs ($(cat "$base/err"))"
  assert_eq 1 "$(uv_count)" 'the first hermes setup runs uv sync once'
  assert_eq 0 "$(uv_last reused)" 'the first hermes setup starts with an empty uv cache'
  cache=$root/hermes/cache-$hermes_pin
  cache_sha=${cache}.sha256
  grep -q '^exclude-newer = ' "$root/hermes/$hermes_pin/source/pyproject.toml" ||
    fail 'setup must keep exclude-newer in the re-extracted hermes source'
  launcher=$root/hermes/$hermes_pin/venv/bin/hermes
  rc=0
  run_hermes "$block" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a second hermes setup with no changes succeeds ($(cat "$base/err"))"
  assert_eq 1 "$(uv_count)" 'a second hermes setup with no changes does not run uv sync'
  block_launcher=$(printf '%s\n' "$block" | sed -E 's/hermes_launcher=[0-9A-Za-z.+-]+/hermes_launcher=testbump/g')
  [[ $block_launcher != "$block" ]] || fail 'the hermes launcher identity must be separate from the install identity'
  chmod u+w "$launcher" || fail 'cannot make the hermes launcher writable'
  printf '# stale launcher before marker rewrite\n' >>"$launcher" || fail 'cannot mark the hermes launcher'
  chmod 555 "$launcher" || fail 'cannot restore the hermes launcher mode'
  rc=0
  run_hermes "$block_launcher" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a launcher marker change succeeds ($(cat "$base/err"))"
  assert_eq 1 "$(uv_count)" 'a launcher-only change does not run uv sync'
  if grep -q 'stale launcher before marker rewrite' "$launcher"; then
    fail 'setup rewrites the launcher after a launcher marker change'
  fi
  rm -f "$root/hermes/$hermes_pin/.installed" || fail 'cannot force the hermes rebuild'
  rc=0
  run_hermes "$block" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a forced hermes rebuild succeeds ($(cat "$base/err"))"
  assert_eq 2 "$(uv_count)" 'a forced same-pin rebuild runs uv sync again'
  assert_eq 1 "$(uv_last reused)" 'a forced same-pin rebuild restores the sealed uv cache'
  [[ -f $cache && -f $cache_sha ]] || fail 'the forced rebuild seals the reused uv cache tar and digest'
  mkdir -p "$base/bad-cache" || fail 'cannot make the corrupted hermes cache fixture'
  printf 'corrupt-entry\n' >"$base/bad-cache/uv-cache-entry" || fail 'cannot write the corrupted hermes cache entry'
  tar -cf "$base/bad-cache.tar" -C "$base/bad-cache" . || fail 'cannot build the corrupted hermes cache tar'
  chmod u+w "$cache" || fail 'cannot make the sealed hermes cache writable'
  cp "$base/bad-cache.tar" "$cache" || fail 'cannot corrupt the sealed hermes cache tar'
  chmod 400 "$cache" || fail 'cannot restore the corrupted hermes cache mode'
  rm -f "$root/hermes/$hermes_pin/.installed" || fail 'cannot force the corrupted hermes cache rebuild'
  rc=0
  run_hermes "$block" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a corrupted hermes cache still rebuilds ($(cat "$base/err"))"
  assert_eq 3 "$(uv_count)" 'a corrupted hermes cache rebuild runs uv sync'
  assert_eq 0 "$(uv_last reused)" 'a corrupted hermes cache is not restored'
  assert_eq "$(shasum -a 256 "$cache" | cut -d ' ' -f1)" "$(cat "$cache_sha")" \
    'the corrupted hermes cache is resealed with a matching digest'
  assert_eq cached-entry "$(tar -xOf "$cache" ./uv-cache-entry)" \
    'the rebuild replaces the corrupted hermes cache with a fresh uv cache'
  old_pin=$hermes_pin
  new_pin=testpin-2
  hermes_pin=$new_pin
  hermes_sha=test-sha-next
  hermes_commit=test-commit-next
  cp "$base/templates/hermes.tgz" "$root/hermes/hermes-$new_pin.tar.gz" || fail 'cannot stage the next hermes archive'
  rc=0
  run_hermes "$block" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a hermes pin change installs the new pin ($(cat "$base/err"))"
  assert_eq 4 "$(uv_count)" 'a hermes pin change runs uv sync for the new pin'
  [[ ! -e $cache && ! -e $cache_sha ]] || fail 'setup prunes the old pin hermes cache and digest'
  [[ ! -e $root/hermes/$old_pin ]] || fail 'setup prunes the old hermes pin'
  block_extras=$(printf '%s\n' "$block" | sed \
    -e 's/hermes_extras=(anthropic web mcp acp)/hermes_extras=(anthropic web mcp acp test)/')
  [[ $block_extras != "$block" ]] || fail 'the hermes extras must be part of the setup block'
  rc=0
  run_hermes "$block_extras" >"$base/out" 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a hermes extras change rebuilds the install ($(cat "$base/err"))"
  assert_eq 5 "$(uv_count)" 'a hermes extras change runs uv sync again'
  assert_eq 1 "$(uv_last reused)" 'a hermes extras change rebuild reuses the pin cache'
  assert_contains '--extra test' "$(uv_last args)" 'the rebuild syncs the changed hermes extras'
  assert_contains 'hermes_extras=anthropic,web,mcp,acp,test' "$(cat "$root/hermes/$new_pin/.installed")" \
    'the hermes install marker records the extras identity'
}
