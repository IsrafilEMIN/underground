# shellcheck shell=bash

proof_ssh_base_args() {
  local key=$1 known_hosts=$2 socket=$3
  PROOF_SSH_BASE=(
    -F /dev/null
    -i "$key"
    -o IdentitiesOnly=yes
    -o PreferredAuthentications=publickey
    -o PasswordAuthentication=no
    -o KbdInteractiveAuthentication=no
    -o StrictHostKeyChecking=yes
    -o UserKnownHostsFile="$known_hosts"
    -o GlobalKnownHostsFile=/dev/null
    -o HostKeyAlgorithms=ssh-ed25519
    -o ConnectTimeout=15
    -o ForwardAgent=no
    -o ForwardX11=no
    -o ClearAllForwardings=yes
    -o ControlMaster=auto
    -o ControlPath="$socket"
    -o ControlPersist=600
  )
}

ssh_close() {
  if (( ssh_master_open )); then
    "$SSH" ${ssh_base[@]+"${ssh_base[@]}"} -O exit "$account_name@127.0.0.1" </dev/null >/dev/null 2>&1 || true
    ssh_master_open=0
  fi
}

# stdin is closed: ssh would read the rest of a caller's `while read` input.
agent_ssh() {
  local command=$1
  "$SSH" ${ssh_base[@]+"${ssh_base[@]}"} "$account_name@127.0.0.1" "$command" </dev/null
}

agent_ssh_in() {
  local command=$1 file=$2
  "$SSH" ${ssh_base[@]+"${ssh_base[@]}"} "$account_name@127.0.0.1" "$command" <"$file"
}

ssh_init() {
  local rc=0 out
  cp "$folder/lib/known_hosts" "$work/known_hosts" || die "cannot copy the pinned host key"
  chmod 600 "$work/known_hosts" || die "cannot protect the known_hosts copy"
  proof_ssh_base_args "$ssh_key" "$work/known_hosts" "$work/ssh.sock"
  ssh_base=("${PROOF_SSH_BASE[@]}")
  "$SSH" ${ssh_base[@]+"${ssh_base[@]}"} -o BatchMode=yes "$account_name@127.0.0.1" /usr/bin/true </dev/null >/dev/null 2>&1 || rc=$?
  if (( rc != 0 )); then
    if [[ -t 0 ]]; then
      printf 'SSH login as %s needs your key passphrase; type it once:\n' "$account_name"
      if ! "$SSH" ${ssh_base[@]+"${ssh_base[@]}"} -o NumberOfPasswordPrompts=0 "$account_name@127.0.0.1" /usr/bin/true; then
        die "SSH login as $account_name failed; check the step 1 login proof and key" 1
      fi
    else
      die "SSH login as $account_name failed in BatchMode and no terminal is attached for a key passphrase" 1
    fi
  fi
  ssh_master_open=1
  out=$(agent_ssh "/usr/bin/id -un") || die "cannot run a command by SSH as $account_name"
  if [[ $out != "$account_name" ]]; then
    die "SSH command ran as unexpected user $out" 77
  fi
  ok "SSH login as the agent account works from the pinned host key"
}
