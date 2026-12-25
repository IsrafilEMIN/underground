# shellcheck shell=bash

backup_target_say() { printf '%s backup-target: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

backup_target_read() {
  local config=$1 line key value
  repo="" wake=() sleep_cmd=() woke=0 wake_mac="" wake_broadcast=""
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -z ${line//[[:space:]]/} || $line == \#* ]] && continue
    key=${line%%=*}
    value=${line#*=}
    [[ $line == *=* ]] || { backup_target_say "$config: a line without '=': $line"; return 1; }
    case $key in
      repo) repo=$value ;;
      wake) read -r -a wake <<<"$value" ;;
      wake_mac) wake_mac=$value ;;
      wake_broadcast) wake_broadcast=$value ;;
      sleep) read -r -a sleep_cmd <<<"$value" ;;
      *) backup_target_say "$config: unknown key $key"; return 1 ;;
    esac
  done <"$config"
  if [[ -n $wake_mac || -n $wake_broadcast ]]; then
    [[ $wake_mac =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]] || { backup_target_say "$config: wake_mac must be a MAC address like 00:11:22:33:44:55"; return 1; }
    [[ $wake_broadcast =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || { backup_target_say "$config: wake_broadcast must be an IPv4 broadcast address"; return 1; }
  fi
  [[ $repo =~ ^sftp:([A-Za-z0-9_][A-Za-z0-9._-]*@[A-Za-z0-9][A-Za-z0-9.-]*):([^[:space:]]+)$ ]] || { backup_target_say "$config: repo must be sftp:<user>@<host>:<path>, not '$repo'"; return 1; }
  target=${BASH_REMATCH[1]}
}

backup_target_up() {
  probe=$(ssh -o BatchMode=yes -o IdentityAgent=none -o ConnectTimeout=10 "$target" true 2>&1 >/dev/null) && return 0
  probe=${probe##*$'\n'}
  return 1
}

ug_backup_password_prepare() {
  local backup=$1
  [[ ! -s $backup/password ]] || return 0
  [[ ! -s $backup/config ]] || return 12
  (umask 077 && openssl rand -base64 32 >"$backup/password") || return 1
  return 2
}

backup_target_wake() {
  local rounds=5 checks=6 pause=10 sent=0 round i out rc
  backup_target_up && return 0
  if [[ $probe == *'ermission denied'* ]]; then
    why=login-refused
    backup_target_say "$target answers, but refuses the ssh key; a system job can use only a key file without a passphrase: $probe"
    return 1
  fi
  if [[ -n $wake_mac ]]; then
    wake=(sudo -n "$wake_helper" "$wake_mac" "$wake_broadcast")
  fi
  [[ ${#wake[@]} -gt 0 ]] || { why=host-silent; backup_target_say "$target does not answer ssh and the config has no wake= line to wake it"; return 1; }
  for ((round = 1; round <= rounds; round++)); do
    rc=0
    out=$("${wake[@]}" 2>&1) || rc=$?
    out=${out//$'\n'/ }
    if ((rc)); then
      backup_target_say "try $round of $rounds: the wake could not be sent: ${wake[*]} exited $rc: ${out:-no output}"
    else
      sent=1 woke=1
      backup_target_say "try $round of $rounds: ${wake[*]} reported that it sent the wake: ${out:-no output}"
    fi
    for ((i = 0; i < checks; i++)); do
      backup_target_up && return 0
      sleep "$pause"
    done
  done
  if ((!sent)); then
    why=wake-not-sent
    backup_target_say "the wake could not be sent to $target in $rounds tries"
    return 1
  fi
  backup_target_sleep
  why=host-silent
  backup_target_say "$target did not answer ssh in $((rounds * checks * pause / 60)) minutes after the wake; if the mac is away from home, the wake signal cannot reach it"
  return 1
}

backup_target_sleep() {
  [[ $woke -eq 1 ]] || return 0
  [[ ${#sleep_cmd[@]} -gt 0 ]] || return 0
  "${sleep_cmd[@]}" >/dev/null 2>&1 || backup_target_say "the sleep command ${sleep_cmd[*]} failed; $target stays awake"
  woke=0
}
