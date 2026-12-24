# shellcheck shell=bash

backup_target_say() { printf '%s backup-target: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >&2; }

backup_target_read() {
  local config=$1 line key value
  repo="" wake=() sleep_cmd=() woke=0
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -z ${line//[[:space:]]/} || $line == \#* ]] && continue
    key=${line%%=*}
    value=${line#*=}
    [[ $line == *=* ]] || { backup_target_say "$config: a line without '=': $line"; return 1; }
    case $key in
      repo) repo=$value ;;
      wake) read -r -a wake <<<"$value" ;;
      sleep) read -r -a sleep_cmd <<<"$value" ;;
      *) backup_target_say "$config: unknown key $key"; return 1 ;;
    esac
  done <"$config"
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
  local tries=30 pause=10 i out rc=0
  backup_target_up && return 0
  if [[ $probe == *'ermission denied'* ]]; then
    why=login-refused
    backup_target_say "$target answers, but refuses the ssh key; a system job can use only a key file without a passphrase: $probe"
    return 1
  fi
  [[ ${#wake[@]} -gt 0 ]] || { why=host-silent; backup_target_say "$target does not answer ssh and the config has no wake= line to wake it"; return 1; }
  out=$("${wake[@]}" 2>&1) || rc=$?
  out=${out//$'\n'/ }
  if ((rc)); then
    why=wake-not-sent
    backup_target_say "the wake could not be sent: ${wake[*]} exited $rc: ${out:-no output}"
    return 1
  fi
  woke=1
  for ((i = 0; i < tries; i++)); do
    backup_target_up && return 0
    sleep "$pause"
  done
  backup_target_sleep
  why=host-silent
  backup_target_say "${wake[*]} reported that it sent the wake, but $target did not answer ssh in $((tries * pause / 60)) minutes; the wake command said: ${out:-nothing}; if the mac is away from home, the wake signal cannot reach it"
  return 1
}

backup_target_sleep() {
  [[ $woke -eq 1 ]] || return 0
  [[ ${#sleep_cmd[@]} -gt 0 ]] || return 0
  "${sleep_cmd[@]}" >/dev/null 2>&1 || backup_target_say "the sleep command ${sleep_cmd[*]} failed; $target stays awake"
  woke=0
}
