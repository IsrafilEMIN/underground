# shellcheck shell=bash

ug_services_file=${BASH_SOURCE[0]%/*}/../services

ug_services() {
  local want=${1:-} label name scope user template health log watch
  while IFS='|' read -r label name scope user template health log watch || [[ -n $label ]]; do
    [[ -n $label && $label != \#* ]] || continue
    [[ -z $want || $scope == "$want" ]] || continue
    printf '%s|%s|%s|%s|%s|%s|%s|%s\n' "$label" "$name" "$scope" "$user" "$template" "$health" "$log" "$watch"
  done <"$ug_services_file"
}

# shellcheck disable=SC2034
ug_service_probe() {
  local scope=$1 label=$2 health kind target domain
  health=$(ug_service_expand "$3") || { printf 'cannot expand the health of %s\n' "$label"; return 1; }
  kind=${health%% *}
  target=${health#* }
  domain=system
  [[ $scope == daemon ]] || domain=gui/$UID
  ug_probe=()
  ug_probe_hint="sudo launchctl print $domain/$label"
  [[ $scope == daemon ]] || ug_probe_hint="launchctl print $domain/$label"
  case $scope:$kind in
    *:hc) ug_probe=(ug_hc_answers "$target") ;;
    *:automation) ug_probe=(ug_automation_answers) ;;
    *:launchd) ug_probe=(launchctl print "$domain/$label") ;;
    *) printf 'the service table gives %s the health kind %s, which a job of scope %s cannot use\n' "$label" "$kind" "$scope"; return 1 ;;
  esac
}

ug_automation_answers() {
  local user root
  user=$(ug_fact agent_user) || return 1
  root=$(ug_fact root) || return 1
  (cd / && sudo -n -u "$user" -H "$root/code/agent-automation" --check 2>/dev/null)
}

ug_service_expand() {
  local text=$1 name value data
  data=$HOME/$(ug_fact owner_data)
  while [[ $text =~ @([A-Z_]+)@ ]]; do
    name=${BASH_REMATCH[1]}
    name=$(printf '%s' "$name" | tr '[:upper:]' '[:lower:]')
    case $name in
      data) value=$data ;;
      *) value=$(ug_fact "$name") || return 1 ;;
    esac
    [[ -n $value ]] || { printf 'ug_service_expand: no value for %s\n' "${BASH_REMATCH[0]}" >&2; return 1; }
    text=${text/"${BASH_REMATCH[0]}"/$value}
  done
  printf '%s\n' "$text"
}

ug_stop_service() {
  local target=$1 i
  launchctl bootout "$target" >/dev/null 2>&1 || true
  for (( i = 0; i < 60; i++ )); do
    launchctl print "$target" >/dev/null 2>&1 || return 0
    sleep 0.5
  done
  printf '%s is still loaded 30 s after launchctl bootout, so its new version cannot load\n' "$target"
  return 1
}

ug_wait() {
  local tries=$1 i
  shift
  for (( i = 0; i < tries; i++ )); do
    "$@" >/dev/null 2>&1 && return 0
    (( i + 1 < tries )) && sleep 0.5
  done
  return 1
}

ug_hc_status() {
  local hc=$1 user
  user=$(ug_fact agent_user) || return 1
  (cd / && sudo -n -u "$user" -H "$hc" server status 2>/dev/null)
}

ug_hc_answers() {
  local out
  out=$(ug_hc_status "$1") || return 1
  /usr/bin/jq -e '.pid and .version' >/dev/null 2>&1 <<<"$out"
}

ug_sshd_kex=mlkem768x25519-sha256,sntrup761x25519-sha512,sntrup761x25519-sha512@openssh.com

ug_access_ssh_add() {
  local user=$1
  dseditgroup -o checkmember -m "$user" com.apple.access_ssh >/dev/null 2>&1 && return 0
  dseditgroup -o edit -a "$user" -t user com.apple.access_ssh
}

ug_sshd_allows_agent() {
  local config=$1 hostkey=$2 keys=$3 zsh=$4 mode=${5:-staged} agent out allow groups group ok=1
  agent=$(ug_fact agent_user) || return 1
  out=$(/usr/sbin/sshd -T -f "$config" -o HostKey="$hostkey" -C "user=$agent,host=localhost,addr=127.0.0.1" 2>/dev/null) || return 1
  grep -qix "denyusers $agent" <<<"$out" && return 1
  grep -qix "authorizedkeysfile $keys" <<<"$out" || return 1
  grep -qix "setenv zdotdir=$zsh" <<<"$out" || return 1
  grep -qix "kexalgorithms $ug_sshd_kex" <<<"$out" || return 1
  grep -qix "hostkey $hostkey" <<<"$out" || return 1
  grep -qi '^hostkeyalgorithms .*ssh-mldsa44-ed25519' <<<"$out" || return 1
  grep -qi '^pubkeyacceptedalgorithms .*ssh-mldsa44-ed25519' <<<"$out" || return 1
  if [[ $mode == hybrid ]]; then
    grep -qix 'hostkeyalgorithms ssh-mldsa44-ed25519' <<<"$out" || return 1
    grep -qix 'pubkeyacceptedalgorithms ssh-mldsa44-ed25519' <<<"$out" || return 1
  fi
  grep -qix 'passwordauthentication no' <<<"$out" || return 1
  grep -qix 'kbdinteractiveauthentication no' <<<"$out" || return 1
  allow=$(sed -n 's/^[Aa]llow[Uu]sers //p' <<<"$out")
  if [[ -n $allow ]]; then
    [[ " $allow " == *" $agent "* ]] || return 1
  fi
  groups=$(sed -n 's/^[Aa]llow[Gg]roups //p' <<<"$out")
  if [[ -n $groups ]]; then
    for group in $groups; do
      dseditgroup -o checkmember -m "$agent" "$group" >/dev/null 2>&1 && { ok=0; break; }
    done
    ((ok == 0)) || return 1
  fi
  return 0
}

ug_render() {
  local out=$1 template=$2 shown=$3 key value left unsafe='[|&\\]' facts=()
  shift 3
  while IFS='=' read -r key value || [[ -n $key ]]; do
    [[ -n $key ]] || continue
    [[ ! $value =~ $unsafe ]] || { printf '%s holds %s=%s, which no template can take\n' "$ug_facts_file" "$key" "$value"; return 1; }
    facts+=(-e "s|@$(tr '[:lower:]' '[:upper:]' <<<"$key")@|$value|g")
  done <"$ug_facts_file"
  sed "${facts[@]}" "$@" "$template" >"$out" || { printf 'cannot render %s\n' "$shown"; return 1; }
  left=$(grep -o '@[A-Z_]\{1,\}@' "$out" | head -1) || true
  [[ -z $left ]] || { printf '%s has an unknown placeholder %s\n' "$shown" "$left"; return 1; }
}

ug_code_sum() {
  local paths path
  read -r -a paths <<<"$1"
  for path in "${paths[@]}"; do
    [[ -e $path ]] || return 1
  done
  find "${paths[@]}" -type f -print0 | sort -z | xargs -0 shasum -a 256 | shasum -a 256 | cut -d ' ' -f 1
}

ug_ensure_service() {
  local domain=$1 label=$2 rendered=$3 plist=$4 watch=$5 sum err i
  shift 5
  if [[ -n $watch ]]; then
    sum=$(ug_code_sum "$watch") || { printf 'cannot read %s, which %s runs\n' "$watch" "$label"; return 1; }
    printf '<!-- code sha256 %s -->\n' "$sum" >>"$rendered"
  fi
  if cmp -s "$rendered" "$plist" && launchctl print "$domain/$label" >/dev/null 2>&1 && "$@" >/dev/null 2>&1; then
    printf 'unchanged, healthy\n'
    return 0
  fi
  install -m 644 "$rendered" "$plist" || { printf 'cannot install %s\n' "$plist"; return 1; }
  ug_stop_service "$domain/$label" || return 1
  launchctl enable "$domain/$label" >/dev/null 2>&1 || true
  for (( i = 0; i < 5; i++ )); do
    err=$(launchctl bootstrap "$domain" "$plist" 2>&1) && break
    sleep 1
  done
  (( i < 5 )) || { printf 'launchctl bootstrap of %s failed: %s\n' "$label" "$err"; return 1; }
  ug_wait 60 "$@" || { printf '%s does not answer 30 s after it loaded\n' "$label"; return 1; }
  printf 'restarted, healthy\n'
}

ug_services_for_dream() {
  local dream=$1 row
  shift
  while IFS= read -r row; do
    [[ $dream == opencode && ${row%%|*} == com.underground.agent-dream ]] && continue
    printf '%s\n' "$row"
  done < <(ug_services "$@")
}
