# shellcheck shell=bash

setup_pins() {
  local file=$UG_REPO_ROOT/VERSIONS
  su_browse=$(sed -n 's/^browse=//p' "$file")
  su_browse_sha=$(sed -n 's/^browse_sha256=//p' "$file")
  su_browse_release=$(sed -n 's/^browse_release=//p' "$file")
  su_retired=$(grep -E '^(herdr_core|opencode|claude)(_sha256|_release)?=' "$file" || true)
}

t_12_1() {
  setup_pins
  [[ $su_browse =~ ^[0-9A-Za-z.+-]+$ ]] || fail "VERSIONS has no browse pin: [$su_browse]"
  [[ $su_browse_sha =~ ^[0-9a-f]{64}$ ]] || fail "VERSIONS has no browse sha256: [$su_browse_sha]"
  [[ $su_browse_release =~ ^https://anoma\.ly/release/browse$ ]] ||
    fail "VERSIONS has no browse release: [$su_browse_release]"
  [[ -z $su_retired ]] || fail "VERSIONS still has retired pins: [$su_retired]"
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
block return in quick proto tcp from any to any port 9120' "$(cat "$out")" \
    'pf passes ssh only on loopback and the IPv4 and IPv6 tailnet and blocks port 9120'
  [[ $(grep -c 'pass.*9120' "$out") == 0 ]] || fail 'pf must have no pass rule for port 9120'
  assert_contains 'for port in 22; do' "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" \
    'setup checks the pf anchor for port 22'
  assert_contains 'port 22 is not limited to loopback and the tailnet' \
    "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" \
    'setup names port 22 when the pf anchor is wrong'
  assert_contains "block return in quick proto tcp from any to any port = 9120" \
    "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" 'setup checks the pf anchor blocks port 9120'
  assert_contains 'ssh on port 22 is open to loopback and the tailnet only; port 9120 is blocked' \
    "$(cat "$UG_REPO_ROOT/host/bin/ug-agent-setup")" 'setup reports the port 9120 block rule'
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
  local conf keys stubs log rc script
  ug_mktemp_dir
  conf=$UG_TMPDIR/sshd-pqc.conf
  render "$UG_REPO_ROOT/host/agent/ssh/sshd-000-pqc.conf" "$conf" ROOT=/Library/Underground
  assert_eq 'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
HostKeyAlgorithms ^ssh-mldsa44-ed25519
PubkeyAcceptedAlgorithms ^ssh-mldsa44-ed25519
HostKey /Library/Underground/ssh/host_key_mldsa44_ed25519
HostKey /etc/ssh/ssh_host_ed25519_key
HostKey /etc/ssh/ssh_host_ecdsa_key
HostKey /etc/ssh/ssh_host_rsa_key' "$(cat "$conf")" \
    'sshd offers only PQ key exchange and prefers the hybrid host and user key algorithms beside the classical host keys for staged rollout'
  conf=$UG_TMPDIR/sshd-pqc-hybrid.conf
  render "$UG_REPO_ROOT/host/agent/ssh/sshd-000-pqc-hybrid.conf" "$conf" ROOT=/Library/Underground
  assert_eq 'KexAlgorithms mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com
HostKey /Library/Underground/ssh/host_key_mldsa44_ed25519
HostKeyAlgorithms ssh-mldsa44-ed25519
PubkeyAcceptedAlgorithms ssh-mldsa44-ed25519' "$(cat "$conf")" \
    'ssh_mode=hybrid restricts sshd to the hybrid host and user key algorithms'
  conf=$UG_TMPDIR/ssh-pqc.conf
  render "$UG_REPO_ROOT/host/agent/ssh/ssh-000-pqc.conf" "$conf"
  assert_contains 'sntrup761x25519-sha512@openssh.com' "$(cat "$conf")" 'the ssh client tries the PQ alias first'
  assert_contains 'HostKeyAlgorithms ^ssh-mldsa44-ed25519' "$(cat "$conf")" 'the ssh client tries the hybrid host key first'
  assert_contains 'PubkeyAcceptedAlgorithms ^ssh-mldsa44-ed25519' "$(cat "$conf")" 'the ssh client tries the hybrid user key first'
  script=$UG_REPO_ROOT/host/bin/ug-agent-setup
  assert_contains 'ug_ensure_host_key "$root/ssh" "$host_key"' "$(cat "$script")" 'setup prepares the persistent hybrid ssh host key'
  assert_contains 'ssh-keygen -q -t ssh-mldsa44-ed25519' "$(cat "$script")" 'setup generates the hybrid ssh host key with OpenSSH 10.6'
  assert_contains 'sshd_pqc=host/agent/ssh/sshd-000-pqc-hybrid.conf' "$(cat "$script")" 'setup selects the strict hybrid sshd template only in ssh_mode=hybrid'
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

t_12_10() {
  local file out
  ug_mktemp_dir
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  # shellcheck source=/dev/null
  source "$UG_REPO_ROOT/host/lib/sources.bash"
  file=$UG_TMPDIR/sources
  printf '%s %s\n%s %s\n%s %s\n%s %s\n' \
    "$UG_TMPDIR/repo" .omp/agent "$UG_TMPDIR/repo" .config/opencode "$UG_TMPDIR/other" .claude "$UG_TMPDIR/repo" .agents/shared >"$file" ||
    fail 'cannot write the sources file'
  out=$(ug_source_paths "$file" "$UG_TMPDIR" setup) || fail 'ug_source_paths failed'
  assert_eq "$UG_TMPDIR/repo" "$out" 'a repo listed for two active targets is checked once and retired targets are ignored'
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
  ug_record_shown "$file" 'ssh-host 100.64.0.1' || fail 'ug_record_shown failed for a host key'
  assert_eq 'ssh reminder for the new host' \
    "$(ug_once "$file" 'ssh-host 100.64.0.2' 'ssh reminder for the new host')" \
    'the ssh key includes the host it names'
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
    ug_record_shown "$shown" 'ssh-host 1.2.3.4'
    grep -qxF key-a "$shown"
    grep -qxF 'ssh-host 1.2.3.4' "$shown"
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
  check_line=$(grep -n '^omp_ver=' "$script" | head -1 | cut -d: -f1)
  [[ -n $prune_line && -n $swap_line && -n $check_line ]] || fail 'ug-agent-setup must swap the code, check the tools and prune old pins'
  ((prune_line > swap_line)) || fail 'setup must swap the code before it prunes old pins'
  ((prune_line > check_line)) || fail 'setup must finish its success checks before it prunes old pins'
  assert_contains 'ug_prune_pins || ug_die ug-agent-setup "old pins could not be removed' "$(cat "$script")" \
    'setup reports a failed prune instead of a generic stop'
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
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup body start
  body=$(cat "$script") || fail 'cannot read ug-agent-setup'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/guard/omp-guard.mjs" "$code.new/guard/"' "$body" \
    'setup installs the omp guard root-owned in code/guard'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/guard/hooks/guard.mjs" "$src/host/agent/guard/hooks/rules.mjs" "$code.new/guard/hooks/"' "$body" \
    'setup installs the guard hook and shared rules root-owned in code/guard/hooks'
  assert_contains 'install -m 444 -o root -g wheel "$src/host/agent/config-state.rb" "$code.new/bin/"' "$body" \
    'setup installs config-state.rb root-owned in code/bin'
  assert_contains 'for name in agent-start agent-env agent-dream agent-home-tar agent-unpack carly-omp agent-pf.conf agent-pf-load; do' "$body" \
    'setup renders the installed agent wrappers'
  start=$(cat "$UG_REPO_ROOT/host/agent/agent-start") || fail 'cannot read agent-start'
  assert_contains 'guard=$code/guard/omp-guard.mjs' "$start" \
    'agent-start loads the guard from the root-owned code tree'
  assert_contains '--extension "$guard"' "$start" \
    'agent-start passes the guard extension to omp'
}

t_12_30() {
  local services=$UG_REPO_ROOT/host/services label name scope user template health log watch
  while IFS='|' read -r label name scope user template health log watch; do
    [[ -n $label && -n $name && -n $scope && -n $user ]] || fail "services row $label has empty required fields"
    [[ $scope == agent || $scope == daemon ]] || fail "services row $label has an invalid scope: [$scope]"
    [[ -f $UG_REPO_ROOT/$template ]] || fail "services row $label names a missing plist template: [$template]"
    [[ $health == launchd || $health == automation ]] || fail "services row $label has an invalid health probe: [$health]"
    [[ -z $log || $log == @ROOT@/logs/* || $log == @DATA@/* ]] || fail "services row $label has an invalid log path: [$log]"
    [[ -z $watch || $watch == @ROOT@/code/* || $watch == @DATA@/* ]] || fail "services row $label has an invalid watch path: [$watch]"
  done <"$services"
}

t_12_31() {
  local script=$UG_REPO_ROOT/host/bin/ug-setup body
  body=$(sed -n '/^setup_sources()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-setup must define setup_sources'
  assert_contains '  ? target in the agent home (.omp/agent or .agents/<name>): ' "$body" \
    'the setup target prompt names the supported agent home targets'
  assert_contains '.agents/<name> holds shared files' \
    "$body" 'the setup sources reminder describes shared targets'
  assert_contains 'for f in host/bin/ug-backup host/bin/ug-omp host/bin/ug-sync host/lib/backup-target.bash host/lib/client-adapters.rb host/lib/config-compiler.rb host/lib/config-format.rb host/lib/engine-binding.rb host/lib/hex-stt.py host/lib/model-defaults.rb host/lib/sources.bash host/lib/ug.bash host/facts host/services VERSIONS; do' \
    "$(cat "$script")" 'the service code copies the compiler libraries'
}

t_12_32() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup path
  while IFS= read -r path; do
    [[ -f $UG_REPO_ROOT/$path ]] || fail "ug-agent-setup references missing source $path"
  done < <(grep -oE 'host/[A-Za-z0-9._$/-]+' "$script" | grep -vF '$' | sort -u)
}

t_12_34() {
  local script=$UG_REPO_ROOT/host/bin/ug-agent-setup body pub home
  ug_mktemp_dir
  script=$UG_REPO_ROOT/host/bin/ug-agent-setup
  body=$(sed -n '/^ug_hybrid_authorized_key_available()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-agent-setup must define ug_hybrid_authorized_key_available'
  home=$UG_TMPDIR/owner
  mkdir -p "$home/.ssh"
  pub=$home/.ssh/id_ed25519.pub
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest test\n' >"$pub"
  run_check() {
    (
      owner_home=$home
      eval "$body"
      ug_hybrid_authorized_key_available
    )
  }
  if run_check; then fail 'an ed25519-only owner key must not satisfy ssh_mode=hybrid'; fi
  pub=$home/.ssh/id_mldsa44_ed25519.pub
  printf 'ssh-mldsa44-ed25519 AAAAhybrid test\n' >"$pub"
  run_check || fail 'a hybrid owner public key must satisfy ssh_mode=hybrid'
}

t_12_35() {
  local script body data root home key token before rc stubs
  script=$UG_REPO_ROOT/host/bin/ug-setup
  body=$(sed -n '/^setup_hex_stt_key()/,/^}/p' "$script")
  [[ -n $body ]] || fail 'ug-setup must define setup_hex_stt_key'
  ug_mktemp_dir
  data=$UG_TMPDIR/data
  mkdir -p "$data" || fail 'cannot make the token dir'
  key=$data/hex-stt-key
  run_key() (
    set -Eeuo pipefail
    # shellcheck source=/dev/null
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    eval "$body"
    setup_hex_stt_key
  )
  run_key || fail 'setup must create a missing hex stt token'
  [[ -f $key && ! -L $key ]] || fail 'setup must create a regular hex-stt-key file'
  assert_eq 600 "$(stat -f '%Lp' "$key")" 'the hex stt token is mode 0600'
  token=$(<"$key")
  [[ $token =~ ^[0-9a-f]{64}$ ]] || fail "the hex stt token is not 64 lowercase hex characters: [$token]"
  before=$(cat "$key")
  run_key || fail 'setup must accept an existing hex stt token'
  assert_eq "$before" "$(cat "$key")" 'a second setup run keeps the token stable'
  chmod 644 "$key"
  run_key || fail 'setup must repair the permissions of an existing token'
  assert_eq 600 "$(stat -f '%Lp' "$key")" 'setup makes an existing token private'
  assert_eq "$before" "$(cat "$key")" 'repairing permissions does not rotate the token'
  printf 'not-a-token\n' >"$key"
  rc=0
  run_key 2>"$UG_TMPDIR/bad.err" || rc=$?
  assert_eq 1 "$rc" 'setup must reject an invalid hex stt token'
  assert_eq 'not-a-token' "$(cat "$key")" 'setup must leave an invalid token unchanged'
  rm -f "$key"
  printf '%s\n' "$before" >"$UG_TMPDIR/outside-key"
  ln -s "$UG_TMPDIR/outside-key" "$key"
  rc=0
  run_key 2>"$UG_TMPDIR/symlink.err" || rc=$?
  assert_eq 1 "$rc" 'setup must reject a symlinked hex stt token'
  [[ -L $key ]] || fail 'setup must leave the token symlink'
  data=$UG_TMPDIR/fail
  key=$data/hex-stt-key
  stubs=$UG_TMPDIR/stubs
  mkdir -p "$data" "$stubs" || fail 'cannot make the failing openssl dirs'
  printf '#!/bin/sh\nprintf "partial\\n"\nexit 1\n' >"$stubs/openssl"
  chmod +x "$stubs/openssl"
  rc=0
  ( export PATH="$stubs:$PATH"; run_key ) 2>"$UG_TMPDIR/openssl.err" || rc=$?
  assert_eq 1 "$rc" 'a failed openssl fails token setup'
  [[ ! -e $key && ! -L $key ]] || fail 'a failed openssl must not leave a token'
  assert_eq '' "$(ls -A "$data")" 'a failed openssl must remove its temporary file'
  root=$UG_TMPDIR/root
  home=$UG_TMPDIR/home
  mkdir -p "$root" "$home" || fail 'cannot make the env dirs'
  printf '%s\n' "$before" >"$root/hex-stt-key"
  render "$UG_REPO_ROOT/host/agent/agent-env" "$UG_TMPDIR/agent-env" ROOT="$root" AGENT_HOME="$home"
  token=$(
    set -Eeuo pipefail
    unset UG_HEX_STT_KEY
    # shellcheck source=/dev/null
    source "$UG_TMPDIR/agent-env"
    ug_agent_env
    printf '%s' "${UG_HEX_STT_KEY:-}"
  ) || fail 'agent-env must export UG_HEX_STT_KEY'
  assert_eq "$before" "$token" 'agent-env exports the provisioned hex stt token'
  rm -f "$root/hex-stt-key"
  token=$(
    set -Eeuo pipefail
    unset UG_HEX_STT_KEY
    # shellcheck source=/dev/null
    source "$UG_TMPDIR/agent-env"
    ug_agent_env
    printf '%s' "${UG_HEX_STT_KEY:-}"
  ) || fail 'agent-env must work without a hex stt token'
  assert_eq '' "$token" 'agent-env leaves UG_HEX_STT_KEY unset without a token'
}
