# shellcheck shell=bash
ug_sync_commands=(ug-sync ug-status ug-log ug-secret ug-link ug-tools ug-recover ug-install-tool ug-run ug-switch ug-service ug-client ug-api ug-mcp)
ug_sync_libs=(files.rb result.rb paths.rb snapshot.rb schema.rb process.rb secrets.rb sync.rb events.rb source.rb places.rb links.rb messages.rb services.rb switch.rb guard.rb exit-codes base.bash tools.rb tools-service.rb recovery.rb install-tool.bash public_reader.rb)
ug_sync_kept_kinds=(syncowner syncconfig syncstatus toolswish toolstools toolslog)
ug_sync_runtime_order=(toolsdaemon syncagent synchost synclib syncbin)
ug_sync_kinds=(syncowner syncconfig syncstatus toolswish toolstools toolslog synchost syncbin synclib syncagent toolsdaemon)
ug_sync_lib_files=("${ug_sync_libs[@]}" known_hosts)
ug_sync_created_dirs=()
ug_sync_created_files=()

ug_sync_is_kind() {
  case $1 in syncowner|syncconfig|syncstatus|synchost|syncbin|synclib|syncagent|toolswish|toolstools|toolslog|toolsdaemon) return 0 ;; esac
  return 1
}
ug_sync_is_kept_kind() {
  case $1 in syncowner|syncconfig|syncstatus|toolswish|toolstools|toolslog) return 0 ;; esac
  return 1
}
ug_sync_owner_dir_logical() { printf '%s/owner\n' "$cfg_folder"; }
ug_sync_store_logical() { printf '%s/config\n' "$cfg_folder"; }
ug_sync_host_logical() { printf '%s/owner/host.yml\n' "$cfg_folder"; }
ug_sync_status_logical() { printf '/Users/Shared/underground-status\n'; }
ug_sync_bin_logical() { printf '%s/bin\n' "$cfg_folder"; }
ug_sync_lib_logical() { printf '%s/lib\n' "$cfg_folder"; }
ug_sync_boot_mode() { (( ${cfg_sync_at_boot:-0} )); }
ug_sync_gui_agent_dir_logical() { printf '%s/Library/LaunchAgents\n' "$cfg_owner_home"; }
ug_sync_gui_agent_logical() { printf '%s/underground.sources.plist\n' "$(ug_sync_gui_agent_dir_logical)"; }
ug_sync_system_agent_dir_logical() { printf '/Library/LaunchDaemons\n'; }
ug_sync_system_agent_logical() { printf '/Library/LaunchDaemons/underground.sources.plist\n'; }
ug_sync_system_log_dir_logical() { printf '%s/logs\n' "$cfg_folder"; }
ug_sync_system_log_logical() { printf '%s/ug-sync.log\n' "$(ug_sync_system_log_dir_logical)"; }
ug_sync_agent_dir_logical() { if ug_sync_boot_mode; then ug_sync_system_agent_dir_logical; else ug_sync_gui_agent_dir_logical; fi; }
ug_sync_agent_logical() { if ug_sync_boot_mode; then ug_sync_system_agent_logical; else ug_sync_gui_agent_logical; fi; }
ug_sync_owner_dir_path() { ug_path "$(ug_sync_owner_dir_logical)"; }
ug_sync_store_path() { ug_path "$(ug_sync_store_logical)"; }
ug_sync_host_path() { ug_path "$(ug_sync_host_logical)"; }
ug_sync_status_path() { ug_path "$(ug_sync_status_logical)"; }
ug_sync_bin_path() { ug_path "$(ug_sync_bin_logical)"; }
ug_sync_lib_path() { ug_path "$(ug_sync_lib_logical)"; }
ug_sync_agent_dir_path() { ug_path "$(ug_sync_agent_dir_logical)"; }
ug_sync_agent_path() { ug_path "$(ug_sync_agent_logical)"; }
ug_sync_gui_agent_dir_path() { ug_path "$(ug_sync_gui_agent_dir_logical)"; }
ug_sync_gui_agent_path() { ug_path "$(ug_sync_gui_agent_logical)"; }
ug_sync_system_agent_dir_path() { ug_path "$(ug_sync_system_agent_dir_logical)"; }
ug_sync_system_agent_path() { ug_path "$(ug_sync_system_agent_logical)"; }
ug_sync_system_log_dir_path() { ug_path "$(ug_sync_system_log_dir_logical)"; }
ug_sync_system_log_path() { ug_path "$(ug_sync_system_log_logical)"; }
ug_sync_host_key_path() { ug_path /etc/ssh/ssh_host_ed25519_key.pub; }

ug_sync_item_value() {
  case $1 in
    syncowner) ug_sync_owner_dir_logical ;;
    syncconfig) ug_sync_store_logical ;;
    syncstatus) ug_sync_status_logical ;;
    synchost) ug_sync_host_logical ;;
    syncbin) ug_sync_bin_logical ;;
    synclib) ug_sync_lib_logical ;;
    syncagent) ug_sync_agent_logical ;;
    toolswish|toolstools|toolslog|toolsdaemon) ug_tools_item_value "$1" ;;
    *) return 1 ;;
  esac
}
ug_sync_item_path() {
  case $1 in
    syncowner) ug_sync_owner_dir_path ;;
    syncconfig) ug_sync_store_path ;;
    syncstatus) ug_sync_status_path ;;
    synchost) ug_sync_host_path ;;
    syncbin) ug_sync_bin_path ;;
    synclib) ug_sync_lib_path ;;
    syncagent) ug_sync_agent_path ;;
    toolswish|toolstools|toolslog|toolsdaemon) ug_tools_item_path "$1" ;;
    *) return 1 ;;
  esac
}

ug_sync_owner_uid() {
  local u
  u=$(ug_user_uid "$cfg_owner" 2>/dev/null) || u=''
  [[ $u =~ ^[0-9]+$ && $u != 0 ]] || return 1
  printf '%s\n' "$u"
}

ug_sync_known_hosts_content() {
  local file line='' l seen=0
  file=$(ug_sync_host_key_path)
  [[ -f $file && ! -L $file && -r $file ]] || return 1
  while IFS= read -r l || [[ -n $l ]]; do
    l=${l%$'\r'}
    [[ -n $l ]] || continue
    (( seen == 0 )) || return 1
    seen=1; line=$l
  done <"$file"
  [[ $line != *[[:cntrl:]]* && $line =~ ^ssh-ed25519[[:space:]]+[A-Za-z0-9+/=]+([[:space:]].*)?$ ]] || return 1
  printf '127.0.0.1 %s\n' "$line"
}

ug_sync_dir_is() {
  local p=$1 owner=$2 mode=$3 meta
  [[ -d $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  [[ ${meta%%:*} == "$owner" ]] || return 1
  [[ $(ug_mode_of "$p") == "$mode" ]]
}
ug_sync_file_is() {
  local p=$1 owner=$2 mode=$3 meta
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  [[ ${meta%%:*} == "$owner" ]] || return 1
  [[ $(ug_mode_of "$p") == "$mode" ]]
}
ug_sync_owner_dir_safe() {
  ug_sync_dir_is "$(ug_sync_owner_dir_path)" "$cfg_owner" 700
}
ug_sync_entries_only() {
  local dir=$1 entry name
  shift
  [[ -d $dir && ! -L $dir ]] || return 1
  while IFS= read -r entry; do
    [[ -n $entry ]] || continue
    for name in "$@"; do [[ $entry == "$name" ]] && continue 2; done
    return 1
  done < <(ls -A "$dir" 2>/dev/null)
  return 0
}
ug_sync_entries_plain() {
  local dir=$1 name
  shift
  for name in "$@"; do
    if [[ -e $dir/$name || -L $dir/$name ]]; then
      [[ -f $dir/$name && ! -L $dir/$name ]] || return 1
    fi
  done
  return 0
}

ug_sync_path_owner_dir_ok() {
  local p=$1 meta mode
  [[ -d $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$cfg_owner"|"$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  mode=$(ug_mode_of "$p") || return 1
  (( (8#$mode & 022) == 0 ))
}
ug_sync_root_path_ok() {
  local p=$1 path stop out
  ug_is_root_owned_path "$p" || return 1
  if [[ ${ug_os:-unknown} == Darwin && -x /bin/ls ]]; then
    path=$p; stop=${ug_root_prefix:-}
    while :; do
      out=$(/bin/ls -lde "$path" 2>/dev/null) || return 1
      [[ $out != *' allow '* ]] || return 1
      [[ $path == / || ( -n $stop && $path == "${stop%/}" ) ]] && break
      path=${path%/*}; [[ -n $path ]] || path=/
    done
  fi
  return 0
}
ug_sync_system_log_ok() {
  local dir log parent
  dir=$(ug_sync_system_log_dir_path); log=$(ug_sync_system_log_path)
  if [[ -e $dir || -L $dir ]]; then
    [[ -d $dir && ! -L $dir ]] || return 1
    ug_sync_root_path_ok "$dir" || return 1
  else
    parent=${dir%/*}
    while [[ $parent != / && ! -e $parent && ! -L $parent ]]; do parent=${parent%/*}; done
    [[ -d $parent && ! -L $parent ]] || return 1
    ug_sync_root_path_ok "$parent" || return 1
  fi
  if [[ -e $log || -L $log ]]; then
    [[ -f $log && ! -L $log ]] || return 1
    ug_sync_root_path_ok "$log" || return 1
  fi
  return 0
}
ug_sync_launch_parent_safe() {
  local home lib agents
  if ug_sync_boot_mode; then ug_sync_root_path_ok "$(ug_sync_system_agent_dir_path)"; return; fi
  home=$(ug_path "$cfg_owner_home")
  lib=$(ug_path "$cfg_owner_home/Library")
  agents=$(ug_path "$cfg_owner_home/Library/LaunchAgents")
  [[ -d $home && ! -L $home ]] || return 1
  if [[ -e $lib || -L $lib ]]; then ug_sync_path_owner_dir_ok "$lib" || return 1; fi
  if [[ -e $agents || -L $agents ]]; then
    [[ -d $lib && ! -L $lib ]] || return 1
    ug_sync_path_owner_dir_ok "$agents" || return 1
  fi
  return 0
}
ug_sync_launch_parent_ensure() {
  local lib agents
  ug_sync_launch_parent_safe || return 1
  if ug_sync_boot_mode; then return 0; fi
  lib=$(ug_path "$cfg_owner_home/Library")
  agents=$(ug_path "$cfg_owner_home/Library/LaunchAgents")
  if [[ ! -e $lib && ! -L $lib ]]; then
    mkdir -- "$lib" && chmod 755 "$lib" && chown "$cfg_owner:staff" "$lib" || return 1
  fi
  if [[ ! -e $agents && ! -L $agents ]]; then
    mkdir -- "$agents" && chmod 755 "$agents" && chown "$cfg_owner:staff" "$agents" || return 1
  fi
  ug_sync_launch_parent_safe
}
ug_sync_shared_parent_ok() {
  local p meta mode
  p=$(ug_path /Users/Shared)
  [[ -d $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  mode=$(ug_mode_of "$p") || return 1
  (( (8#$mode & 01000) != 0 ))
}

ug_sync_record_active() {
  local line
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    case ${line%% *} in syncagent|synchost|syncbin|synclib|toolsdaemon) return 0 ;; esac
  done
  return 1
}

ug_sync_account_ready() {
  local kind value
  (( ${ug_record_present:-0} == 1 )) || return 1
  [[ -d $(ug_folder_path) && ! -L $(ug_folder_path) ]] || return 1
  ug_user_exists "$cfg_name" || return 1
  [[ -d $(ug_home_path) && ! -L $(ug_home_path) ]] || return 1
  for kind in "${ug_kinds[@]}"; do
    value=$(ug_item_value "$kind") || return 1
    ug_record_has "$kind $value" || return 1
  done
  return 0
}

ug_sync_xml_escape() {
  local s=$1
  s=${s//&/&amp;}
  s=${s//</&lt;}
  s=${s//>/&gt;}
  printf '%s' "$s"
}
ug_sync_render_agent() {
  local tpl line bin conf log every owner home
  if ug_sync_boot_mode; then
    tpl=$ug_core_src/lib/launchd/underground.sources-system.plist
    owner=$(ug_sync_xml_escape "$cfg_owner")
    home=$(ug_sync_xml_escape "$cfg_owner_home")
    log=$(ug_sync_xml_escape "$(ug_sync_system_log_logical)")
    ug_sync_owner_uid >/dev/null || return 1
  else
    tpl=$ug_core_src/lib/launchd/underground.sources.plist
    owner=''; home=''
    log=$(ug_sync_xml_escape "$(ug_sync_owner_dir_logical)/sources.log")
  fi
  [[ -f $tpl && ! -L $tpl ]] || return 1
  bin=$(ug_sync_xml_escape "$cfg_folder/bin")
  conf=$(ug_sync_xml_escape "$cfg_folder/owner/host.yml")
  every=${cfg_every:-}
  [[ $every =~ ^[1-9][0-9]*$ ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == '  <integer>60</integer>' ]]; then
      printf '  <integer>%s</integer>\n' "$every"
      continue
    fi
    line=${line//@BIN@/$bin}
    line=${line//@CONFIG@/$conf}
    line=${line//@LOG@/$log}
    line=${line//@OWNER@/$owner}
    line=${line//@HOME@/$home}
    printf '%s\n' "$line"
  done <"$tpl"
}

ug_sync_agent_domain() {
  local uid
  if ug_sync_boot_mode; then printf 'system\n'; return 0; fi
  uid=$(ug_sync_owner_uid) || return 1
  printf 'gui/%s\n' "$uid"
}
ug_sync_agent_domain_for_value() {
  local uid
  case $1 in
    "$(ug_sync_system_agent_logical)") printf 'system\n' ;;
    "$(ug_sync_gui_agent_logical)") uid=$(ug_sync_owner_uid) || return 1; printf 'gui/%s\n' "$uid" ;;
    *) return 1 ;;
  esac
}
ug_sync_agent_print_domain() { launchctl print "$1/underground.sources" 2>/dev/null; }
ug_sync_gui_agent_present() {
  local uid
  if [[ -e $(ug_sync_gui_agent_path) || -L $(ug_sync_gui_agent_path) ]]; then return 0; fi
  uid=$(ug_sync_owner_uid) || return 1
  launchctl print "gui/$uid/underground.sources" >/dev/null 2>&1
}
ug_sync_system_agent_boot_state() {
  local out line
  out=$(launchctl print-disabled system 2>/dev/null) || return 2
  line=$(printf '%s\n' "$out" | sed -n 's/^[[:space:]]*"underground\.sources"[[:space:]]*=>[[:space:]]*\([^[:space:];]*\).*$/\1/p' | head -1)
  case $line in ''|enabled|false) return 0 ;; *) return 1 ;; esac
}
ug_sync_system_agent_boot_check() {
  local state=0
  ug_sync_system_agent_boot_state || state=$?
  case $state in
    0) return 0 ;;
    1) printf 'LaunchDaemon underground.sources is disabled in the system domain; enable it explicitly before installing sync_at_boot' ;;
    *) printf 'cannot verify system LaunchDaemon enablement for underground.sources' ;;
  esac
  return 1
}
ug_sync_system_agent_enabled() {
  ug_sync_system_agent_boot_state
}
ug_sync_system_loaded_expected() {
  local out=$1 rendered_file=${2:-} expected=${3:-} path program user conf p
  [[ -n $out ]] || return 1
  path=${expected:-$(ug_sync_agent_logical)}
  p=$(ug_path "$path") || return 1
  program=$cfg_folder/bin/ug-sync; user=$cfg_owner; conf=$cfg_folder/owner/host.yml
  if [[ -L $p ]]; then return 1; fi
  if [[ -e $p && ! -f $p ]]; then return 1; fi
  if [[ -n $rendered_file ]]; then
    [[ -f $p && -f $rendered_file ]] || return 1
    [[ $(<"$p") == $(<"$rendered_file") ]] || return 1
  fi
  printf '%s\n' "$out" | awk -v daemon="$path" -v program="$program" -v user="$user" -v conf="$conf" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (line == "path = " daemon) has_path = 1
      if (line == "program = " program) has_prog = 1
      if (line == "username = " user) has_user = 1
      if (line == "arguments = {") { in_args = 1; next }
      if (in_args) {
        if (line == "}") { in_args = 0; next }
        n++; args[n] = line
      }
    }
    END { exit !(has_path && has_prog && has_user && n == 3 && args[1] == program && args[2] == "--config" && args[3] == conf) }
  '
}
ug_sync_gui_loaded_expected() {
  local out=$1 expected=${2:-} path script conf p
  [[ -n $out && -n $expected ]] || return 1
  path=$expected
  p=$(ug_path "$path") || return 1
  script=$cfg_folder/bin/ug-sync; conf=$cfg_folder/owner/host.yml
  if [[ -L $p ]]; then return 1; fi
  if [[ -e $p && ! -f $p ]]; then return 1; fi
  printf '%s\n' "$out" | awk -v daemon="$path" -v script="$script" -v conf="$conf" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (line == "path = " daemon) has_path = 1
      if (line == "program = /usr/bin/ruby") has_prog = 1
      if (line == "arguments = {") { in_args = 1; next }
      if (in_args) {
        if (line == "}") { in_args = 0; next }
        n++; args[n] = line
      }
    }
    END { exit !(has_path && has_prog && n == 4 && args[1] == "/usr/bin/ruby" && args[2] == script && args[3] == "--config" && args[4] == conf) }
  '
}
ug_sync_agent_print() {
  local domain
  domain=$(ug_sync_agent_domain) || return 1
  ug_sync_agent_print_domain "$domain"
}
ug_sync_agent_loaded() {
  ug_sync_agent_print >/dev/null
}
ug_sync_agent_running_out() { printf '%s\n' "$1" | grep -Eq '^[[:space:]]*(state = running|pid = [1-9][0-9]*)$'; }
ug_sync_agent_last_exit_out() {
  printf '%s\n' "$1" | sed -nE 's/^[[:space:]]*last exit (code|status) = ([0-9]+)$/\2/p' | head -1
}
ug_sync_agent_runs_out() {
  printf '%s\n' "$1" | sed -nE 's/^[[:space:]]*runs = ([0-9]+)$/\1/p' | head -1
}
ug_sync_published_path() { printf '%s/underground.json\n' "$(ug_sync_status_path)"; }
ug_sync_status_mark() {
  local pub
  pub=$(ug_sync_published_path)
  if [[ -f $pub && ! -L $pub ]]; then
    /usr/bin/ruby -e 'begin; print File.lstat(ARGV[0]).ino; rescue StandardError; print "absent"; end' "$pub" 2>/dev/null || printf absent
  else
    printf absent
  fi
}
ug_sync_published_ok() {
  local pub=$1
  [[ -f $pub && ! -L $pub && -r $pub ]] || return 1
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
ok = false
if d.is_a?(Hash) && d["format"] == 1 && d["program"] == "underground" &&
   d["facts"].is_a?(Array) && d["messages"].is_a?(Array) &&
   d["facts"].any? { |f| f.is_a?(Hash) && f["name"] == "delivered commit" && f["text"].is_a?(String) && f["text"].match?(/\A[0-9a-f]{40}\z/) }
  if d["state"] == "ok" && d["messages"].empty?
    ok = true
  elsif d["state"] == "attention" && d["messages"].length == 1
    m = d["messages"].first
    if m.is_a?(Hash) && m["id"] == "held" && m["text"].is_a?(String) &&
       m["text"].match?(/\Athe sync held back [0-9]+ item\(s\)\z/) &&
       m["do"].is_a?(String) && m["do"] == "install the required tool or fix places.yml, then run: ug-sync" &&
       m["since"].is_a?(String) && !m["since"].empty?
      ok = true
    end
  end
end
exit(ok ? 0 : 1)
' "$pub" >/dev/null 2>&1
}
ug_sync_agent_status_ok() {
  local out code runs pub
  out=$(ug_sync_agent_print) || return 1
  if ug_sync_boot_mode; then
    ug_sync_system_agent_enabled || return 1
    if ug_sync_gui_agent_present; then return 1; fi
    [[ -f $(ug_sync_agent_path) && ! -L $(ug_sync_agent_path) ]] || return 1
    ug_sync_system_loaded_expected "$out" "" "$(ug_sync_system_agent_logical)" || return 1
  else
    ug_sync_gui_loaded_expected "$out" "$(ug_sync_gui_agent_logical)" || return 1
  fi
  code=$(ug_sync_agent_last_exit_out "$out")
  runs=$(ug_sync_agent_runs_out "$out")
  [[ $code =~ ^[0-9]+$ && $code == 0 && $runs =~ ^[0-9]+$ && $runs -ge 1 ]] || return 1
  pub=$(ug_sync_published_path)
  ug_sync_published_ok "$pub"
}
ug_sync_agent_wait_idle_domain() {
  local domain=$1 out i=0 tries=${ug_sync_idle_wait:-180}
  while :; do
    out=$(ug_sync_agent_print_domain "$domain") || return 0
    if ! ug_sync_agent_running_out "$out"; then return 0; fi
    if (( i < tries )); then i=$((i + 1)); sleep 1; continue; fi
    if [[ $domain == system ]]; then printf 'the underground.sources LaunchDaemon is still running; not booted out\n' >&2
    else printf 'the underground.sources LaunchAgent is still running; not booted out\n' >&2; fi
    return 1
  done
}
ug_sync_agent_wait_idle() {
  local domain
  domain=$(ug_sync_agent_domain) || return 1
  ug_sync_agent_wait_idle_domain "$domain"
}
ug_sync_agent_wait_initial_success() {
  local mark=$1 pub out code runs now status_ok i=0 tries=${ug_sync_run_wait:-${ug_sync_idle_wait:-180}} boot_error
  ug_sync_launch_rc=''
  pub=$(ug_sync_published_path)
  while :; do
    if ! out=$(ug_sync_agent_print); then
      if ug_sync_boot_mode; then printf 'LaunchDaemon underground.sources is not loaded after launch\n' >&2
      else printf 'LaunchAgent underground.sources is not loaded after launch\n' >&2; fi
      return 1
    fi
    if ug_sync_agent_running_out "$out"; then
      if (( i >= tries )); then printf 'the first sync run did not finish within %s s\n' "$tries" >&2; return 1; fi
      i=$((i + 1)); sleep 1; continue
    fi
    code=$(ug_sync_agent_last_exit_out "$out")
    runs=$(ug_sync_agent_runs_out "$out")
    if [[ -n $code && $code != 0 ]]; then
      ug_sync_launch_rc=$code
      printf 'the first sync run failed with exit code %s\n' "$code" >&2
      return 1
    fi
    status_ok=0
    now=$(ug_sync_status_mark)
    if [[ $now != "$mark" ]]; then
      if ug_sync_published_ok "$pub"; then status_ok=1
      else
        printf 'the first sync run did not publish a valid ok status with a delivered commit\n' >&2
        return 1
      fi
    fi
    if [[ $code =~ ^[0-9]+$ && $code == 0 && $runs =~ ^[0-9]+$ && $runs -ge 1 && $status_ok == 1 ]]; then
      if ug_sync_boot_mode; then
        if [[ ! -f $(ug_sync_agent_path) || -L $(ug_sync_agent_path) ]]; then
          printf 'LaunchDaemon underground.sources plist is missing or unsafe\n' >&2; return 1
        fi
        if ! ug_sync_system_loaded_expected "$out" "" "$(ug_sync_system_agent_logical)"; then
          printf 'LaunchDaemon underground.sources loaded identity or arguments do not match\n' >&2; return 1
        fi
        if ! boot_error=$(ug_sync_system_agent_boot_check); then printf '%s\n' "$boot_error" >&2; return 1; fi
      elif ! ug_sync_gui_loaded_expected "$out" "$(ug_sync_gui_agent_logical)"; then
        printf 'LaunchAgent underground.sources loaded identity or arguments do not match\n' >&2; return 1
      fi
      return 0
    fi
    if (( i >= tries )); then
      if [[ $now == "$mark" ]]; then
        printf 'the first sync run did not publish a new valid status within %s s\n' "$tries" >&2
      else
        printf 'the first sync run did not finish within %s s\n' "$tries" >&2
      fi
      return 1
    fi
    i=$((i + 1)); sleep 1
  done
}
ug_sync_fail_rc() {
  case ${ug_sync_launch_rc:-} in
    69|75|77|78) printf '%s\n' "$ug_sync_launch_rc" ;;
    *) printf '1\n' ;;
  esac
}

ug_sync_dir_created() {
  local p=$1 x
  for x in ${ug_sync_created_dirs[@]+"${ug_sync_created_dirs[@]}"}; do [[ $x == "$p" ]] && return 0; done
  return 1
}
ug_sync_file_created() {
  local p=$1 x
  for x in ${ug_sync_created_files[@]+"${ug_sync_created_files[@]}"}; do [[ $x == "$p" ]] && return 0; done
  return 1
}
ug_sync_make_dir() {
  local p=$1 owner=$2 mode=$3 user=${2%%:*}
  [[ ! -L $p ]] || return 1
  if [[ -e $p ]]; then
    ug_sync_dir_is "$p" "$user" "$mode" || return 1
    return 0
  fi
  mkdir -- "$p" || return 1
  if ! chmod "$mode" "$p" || ! chown "$owner" "$p"; then
    rmdir -- "$p" 2>/dev/null || true
    return 1
  fi
  ug_sync_created_dirs+=("$p")
  return 0
}
ug_sync_copy_file() {
  local src=$1 dest=$2 mode=$3 owner=$4 dir=${2%/*} tmp
  [[ -f $src && ! -L $src && -d $dir && ! -L $dir && ! -L $dest ]] || return 1
  tmp=$(mktemp "$dir/.ug.XXXXXX") || return 1
  if cp -- "$src" "$tmp" && chmod "$mode" "$tmp" && chown "$owner" "$tmp" && mv -f -- "$tmp" "$dest"; then return 0; fi
  rm -f -- "$tmp"
  return 1
}

ug_sync_item_plan() {
  case $1 in
    syncowner) printf 'create or keep owner data folder %s (owner, mode 700)\n' "$(ug_sync_owner_dir_logical)" ;;
    syncconfig) printf 'create or keep store folder %s (owner, mode 755)\n' "$(ug_sync_store_logical)" ;;
    syncstatus) printf 'create or keep status folder %s (owner, mode 755)\n' "$(ug_sync_status_logical)" ;;
    synchost) printf 'write %s (owner, mode 600, normalized host settings)\n' "$(ug_sync_host_logical)" ;;
    syncbin) printf 'install commands under %s (root-owned, mode 555): %s\n' "$(ug_sync_bin_logical)" "${ug_sync_commands[*]}" ;;
    synclib) printf 'install libraries under %s (root-owned, mode 444): %s, known_hosts\n' "$(ug_sync_lib_logical)" "${ug_sync_libs[*]}" ;;
    syncagent)
      if ug_sync_boot_mode; then
        printf 'install LaunchDaemon underground.sources in system running as %s (every %s s, --config %s, log %s)\n' "$cfg_owner" "${cfg_every:-60}" "$(ug_sync_host_logical)" "$(ug_sync_system_log_logical)"
      else
        printf 'install LaunchAgent underground.sources for %s (every %s s, --config %s)\n' "$cfg_owner" "${cfg_every:-60}" "$(ug_sync_host_logical)"
      fi ;;
    toolswish|toolstools|toolslog|toolsdaemon) ug_tools_item_plan "$1" ;;
    *) return 1 ;;
  esac
}
ug_sync_item_exists() {
  local p
  p=$(ug_sync_item_path "$1") || return 1
  [[ -e $p || -L $p ]]
}

ug_sync_agent_make() {
  local p parent domain uid rendered tmp i tries before_mark boot_error loaded
  ug_sync_launch_rc=''
  p=$(ug_sync_agent_path)
  uid=$(ug_sync_owner_uid) || { printf 'cannot read the real uid of owner %s\n' "$cfg_owner" >&2; return 1; }
  if ug_sync_boot_mode; then
    parent=${p%/*}; domain=system
    ug_sync_launch_parent_safe || { printf 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write\n' >&2; return 1; }
    ug_sync_system_log_ok || { printf 'system sync log path %s or its folder is not a root-owned path without group or other write\n' "$(ug_sync_system_log_logical)" >&2; return 1; }
    [[ -d $(ug_sync_system_log_dir_path) && ! -L $(ug_sync_system_log_dir_path) ]] || { printf 'system sync log folder %s is missing or unsafe\n' "$(ug_sync_system_log_dir_logical)" >&2; return 1; }
    if ug_sync_gui_agent_present; then
      printf 'owner LaunchAgent underground.sources exists or is loaded; remove it before enabling sync_at_boot\n' >&2; return 1
    fi
    if ! boot_error=$(ug_sync_system_agent_boot_check); then printf '%s\n' "$boot_error" >&2; return 1; fi
  else
    parent=$(ug_sync_agent_dir_path); domain="gui/$uid"
    ug_sync_launch_parent_ensure || { printf 'owner LaunchAgents folder %s is not safe\n' "$(ug_sync_agent_dir_logical)" >&2; return 1; }
    if [[ -e $(ug_sync_system_agent_path) || -L $(ug_sync_system_agent_path) ]] || launchctl print system/underground.sources >/dev/null 2>&1; then
      printf 'LaunchDaemon underground.sources is present; remove it before installing the LaunchAgent\n' >&2; return 1
    fi
  fi
  rendered=$(mktemp "${ug_root_work:-${TMPDIR:-/tmp}}/ug-agent.XXXXXX") || return 1
  if ! ug_sync_render_agent >"$rendered"; then rm -f -- "$rendered"; return 1; fi
  if [[ -x /usr/bin/plutil ]] && ! /usr/bin/plutil -lint "$rendered" >/dev/null 2>&1; then
    if ug_sync_boot_mode; then printf 'the LaunchDaemon plist is not valid\n' >&2
    else printf 'the LaunchAgent plist is not valid\n' >&2; fi
    rm -f -- "$rendered"; return 1
  fi
  if launchctl print "$domain/underground.sources" >/dev/null 2>&1; then
    if ug_sync_boot_mode; then
      loaded=$(launchctl print system/underground.sources 2>/dev/null) || loaded=''
      if ! ug_sync_system_loaded_expected "$loaded" "$rendered" "$(ug_sync_system_agent_logical)"; then
        printf 'LaunchDaemon underground.sources is already loaded and does not match this installation; not booting it out\n' >&2
        rm -f -- "$rendered"; return 1
      fi
    else
      loaded=$(launchctl print "$domain/underground.sources" 2>/dev/null) || loaded=''
      if ! ug_sync_gui_loaded_expected "$loaded" "$(ug_sync_gui_agent_logical)"; then
        printf 'LaunchAgent underground.sources is already loaded and does not match this installation; not booting it out\n' >&2
        rm -f -- "$rendered"; return 1
      fi
    fi
    if ! ug_sync_agent_wait_idle_domain "$domain"; then rm -f -- "$rendered"; return 1; fi
    if ! launchctl bootout "$domain/underground.sources" >/dev/null 2>&1; then
      if ug_sync_boot_mode; then printf 'cannot unload LaunchDaemon underground.sources\n' >&2
      else printf 'cannot unload LaunchAgent underground.sources\n' >&2; fi
      rm -f -- "$rendered"; return 1
    fi
  fi
  tmp=$(mktemp "$parent/.underground.sources.XXXXXX") || { rm -f -- "$rendered"; return 1; }
  if ug_sync_boot_mode; then
    if ! cp -- "$rendered" "$tmp" || ! chmod 644 "$tmp" || ! chown "$ug_trusted_owner:wheel" "$tmp" || ! mv -f -- "$tmp" "$p"; then
      rm -f -- "$tmp" "$rendered"; return 1
    fi
  else
    if ! cp -- "$rendered" "$tmp" || ! chmod 644 "$tmp" || ! chown "$cfg_owner:staff" "$tmp" || ! mv -f -- "$tmp" "$p"; then
      rm -f -- "$tmp" "$rendered"; return 1
    fi
  fi
  rm -f -- "$rendered"
  ug_sync_created_files+=("$p")
  before_mark=$(ug_sync_status_mark)
  if ! ug_sync_boot_mode; then launchctl enable "gui/$uid/underground.sources" >/dev/null 2>&1 || true; fi
  tries=${ug_sync_bootstrap_tries:-5}; i=0
  while (( i < tries )); do
    ug_firewall_start_check || { ug_sync_launch_rc=77; return 1; }
    if ug_sync_boot_mode; then
      if ! boot_error=$(ug_sync_system_agent_boot_check); then printf '%s\n' "$boot_error" >&2; return 1; fi
    fi
    if launchctl bootstrap "$domain" "$p" >/dev/null 2>&1; then break; fi
    i=$((i + 1)); (( i < tries )) && sleep 1
  done
  (( i < tries )) || { printf 'launchctl bootstrap of underground.sources failed\n' >&2; return 1; }
  ug_sync_agent_wait_initial_success "$before_mark" || return 1
  return 0
}

ug_sync_item_make() {
  local kind=$1 p file src kh
  case $kind in
    syncowner) ug_sync_make_dir "$(ug_sync_owner_dir_path)" "$cfg_owner:staff" 700 ;;
    syncconfig) ug_sync_make_dir "$(ug_sync_store_path)" "$cfg_owner:staff" 755 ;;
    syncstatus)
      ug_sync_shared_parent_ok || { printf 'parent folder /Users/Shared is not a sticky folder owned by root\n' >&2; return 1; }
      ug_sync_make_dir "$(ug_sync_status_path)" "$cfg_owner:staff" 755 ;;
    synchost)
      [[ -n ${cfg_sync_json:-} ]] || return 1
      [[ -d $(ug_sync_owner_dir_path) && ! -L $(ug_sync_owner_dir_path) ]] || return 1
      ug_put_file "$(ug_sync_host_path)" 600 "$cfg_owner:staff" "$cfg_sync_json"$'\n' || return 1
      ug_sync_created_files+=("$(ug_sync_host_path)")
      ug_sync_staged_binding_install || return 1
      return 0 ;;
    syncbin)
      p=$(ug_sync_bin_path)
      ug_sync_make_dir "$p" "$ug_trusted_owner:wheel" 755 || return 1
      for file in "${ug_sync_commands[@]}"; do
        src=$ug_core_src/bin/$file
        [[ -f $src && ! -L $src ]] || { printf 'the program is missing bin/%s\n' "$file" >&2; return 1; }
        ug_sync_copy_file "$src" "$p/$file" 555 "$ug_trusted_owner:wheel" || return 1
      done ;;
    synclib)
      p=$(ug_sync_lib_path)
      ug_sync_make_dir "$p" "$ug_trusted_owner:wheel" 755 || return 1
      for file in "${ug_sync_libs[@]}"; do
        src=$ug_core_src/lib/$file
        [[ -f $src && ! -L $src ]] || { printf 'the program is missing lib/%s\n' "$file" >&2; return 1; }
        ug_sync_copy_file "$src" "$p/$file" 444 "$ug_trusted_owner:wheel" || return 1
      done
      kh=$(ug_sync_known_hosts_content) || { printf 'cannot read the Mac public ed25519 SSH host key\n' >&2; return 1; }
      ug_put_file "$p/known_hosts" 444 "$ug_trusted_owner:wheel" "$kh"$'\n' || return 1 ;;
    syncagent) ug_sync_agent_make ;;
    toolswish|toolstools|toolslog|toolsdaemon) ug_tools_item_make "$kind" ;;
    *) return 1 ;;
  esac
}

ug_sync_item_check() {
  local kind=$1 p file src kh rendered
  case $kind in
    syncowner) ug_sync_dir_is "$(ug_sync_owner_dir_path)" "$cfg_owner" 700 ;;
    syncconfig) ug_sync_dir_is "$(ug_sync_store_path)" "$cfg_owner" 755 ;;
    syncstatus) ug_sync_shared_parent_ok && ug_sync_dir_is "$(ug_sync_status_path)" "$cfg_owner" 755 ;;
    synchost)
      [[ -n ${cfg_sync_json:-} ]] || return 1
      p=$(ug_sync_host_path)
      ug_sync_file_is "$p" "$cfg_owner" 600 && [[ $(<"$p") == "$cfg_sync_json" ]] ;;
    syncbin)
      p=$(ug_sync_bin_path)
      ug_sync_dir_is "$p" "$ug_trusted_owner" 755 || return 1
      ug_sync_entries_only "$p" "${ug_sync_commands[@]}" || return 1
      for file in "${ug_sync_commands[@]}"; do
        src=$ug_core_src/bin/$file
        [[ -f $src && ! -L $src ]] || return 1
        ug_sync_file_is "$p/$file" "$ug_trusted_owner" 555 || return 1
        cmp -s "$src" "$p/$file" || return 1
      done ;;
    synclib)
      p=$(ug_sync_lib_path)
      ug_sync_dir_is "$p" "$ug_trusted_owner" 755 || return 1
      kh=$(ug_sync_known_hosts_content) || return 1
      ug_sync_entries_only "$p" "${ug_sync_lib_files[@]}" || return 1
      ug_sync_file_is "$p/known_hosts" "$ug_trusted_owner" 444 || return 1
      [[ $(<"$p/known_hosts") == "$kh" ]] || return 1
      for file in "${ug_sync_libs[@]}"; do
        src=$ug_core_src/lib/$file
        [[ -f $src && ! -L $src ]] || return 1
        ug_sync_file_is "$p/$file" "$ug_trusted_owner" 444 || return 1
        cmp -s "$src" "$p/$file" || return 1
      done ;;
    syncagent)
      rendered=$(ug_sync_render_agent) || return 1
      p=$(ug_sync_agent_path)
      if ug_sync_boot_mode; then
        ug_sync_file_is "$p" "$ug_trusted_owner" 644 || return 1
        [[ $(<"$p") == "$rendered" ]] || return 1
        [[ -d $(ug_sync_system_log_dir_path) && ! -L $(ug_sync_system_log_dir_path) ]] || return 1
        ug_sync_system_log_ok || return 1
      else
        ug_sync_file_is "$p" "$cfg_owner" 644 || return 1
        [[ $(<"$p") == "$rendered" ]] || return 1
      fi
      ug_sync_agent_status_ok ;;
    toolswish|toolstools|toolslog|toolsdaemon) ug_tools_item_check "$kind" ;;
    *) return 1 ;;
  esac
}

ug_sync_item_undo() {
  local kind=$1 value=${2:-} p file uid domain label rendered
  case $kind in
    toolswish|toolstools|toolslog|toolsdaemon) ug_tools_item_undo "$kind" || return 1 ;;
    syncagent)
      if [[ -z $value ]]; then value=$(ug_record_value syncagent 2>/dev/null || true); fi
      if [[ -z $value ]]; then value=$(ug_sync_agent_logical) || return 1; fi
      p=$(ug_path "$value") || return 1
      domain=$(ug_sync_agent_domain_for_value "$value") || { printf '%s is not a sync launchd plist\n' "$value" >&2; return 1; }
      if [[ $domain == system ]]; then label=LaunchDaemon; else label=LaunchAgent; fi
      if launchctl print "$domain/underground.sources" >/dev/null 2>&1; then
        if [[ $domain == system ]]; then
          local loaded=''
          loaded=$(launchctl print system/underground.sources 2>/dev/null) || loaded=''
          if ! ug_sync_system_loaded_expected "$loaded" "" "$value"; then
            if (( ${ug_sync_explicit_undo:-0} == 1 )); then
              printf 'LaunchDaemon underground.sources is already loaded and does not match this installation; not booting it out\n' >&2; return 1
            fi
          elif (( ${ug_sync_explicit_undo:-0} == 1 )) || [[ -e $p || -L $p ]]; then
            ug_sync_agent_wait_idle_domain "$domain" || return 1
            launchctl bootout "$domain/underground.sources" >/dev/null 2>&1 || { printf 'cannot unload %s underground.sources\n' "$label" >&2; return 1; }
            if launchctl print "$domain/underground.sources" >/dev/null 2>&1; then printf '%s underground.sources is still loaded\n' "$label" >&2; return 1; fi
          fi
        else
          local loaded=''
          loaded=$(launchctl print "$domain/underground.sources" 2>/dev/null) || loaded=''
          if ! ug_sync_gui_loaded_expected "$loaded" "$value"; then
            if (( ${ug_sync_explicit_undo:-0} == 1 )); then
              printf 'LaunchAgent underground.sources is already loaded and does not match this installation; not booting it out\n' >&2; return 1
            fi
          elif (( ${ug_sync_explicit_undo:-0} == 1 )) || [[ -e $p || -L $p ]]; then
            ug_sync_agent_wait_idle_domain "$domain" || return 1
            launchctl bootout "$domain/underground.sources" >/dev/null 2>&1 || { printf 'cannot unload %s underground.sources\n' "$label" >&2; return 1; }
            if launchctl print "$domain/underground.sources" >/dev/null 2>&1; then printf '%s underground.sources is still loaded\n' "$label" >&2; return 1; fi
          fi
        fi
      fi
      if [[ -e $p || -L $p ]]; then
        if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_file_created "$p"; then return 0; fi
        [[ -f $p && ! -L $p ]] || { printf '%s is not a plain file\n' "$value" >&2; return 1; }
        if (( ${ug_sync_explicit_undo:-0} == 0 )); then
          rendered=$(ug_sync_render_agent) || return 1
          [[ $(<"$p") == "$rendered" ]] || return 0
        fi
        rm -f -- "$p" || return 1
      fi ;;
    synchost)
      p=$(ug_sync_host_path)
      if [[ -e $p || -L $p ]] && { (( ${ug_sync_explicit_undo:-0} == 1 )) || ug_sync_file_created "$p"; }; then
        [[ -f $p && ! -L $p ]] || { printf '%s is not a plain file\n' "$(ug_sync_host_logical)" >&2; return 1; }
        rm -f -- "$p" || return 1
      fi
      p=$(ug_sync_owner_dir_path)/source-binding.json
      if [[ -e $p || -L $p ]] && (( ${ug_sync_explicit_undo:-0} == 0 )) && ug_sync_file_created "$p"; then
        [[ -f $p && ! -L $p ]] || return 1
        rm -f -- "$p" || return 1
      fi ;;
    syncbin)
      p=$(ug_sync_bin_path)
      if [[ -e $p || -L $p ]]; then
        if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_dir_created "$p"; then return 0; fi
        [[ -d $p && ! -L $p ]] || return 1
        ug_sync_entries_only "$p" "${ug_sync_commands[@]}" || { printf '%s holds files ug-setup did not make\n' "$(ug_sync_bin_logical)" >&2; return 1; }
        for file in "${ug_sync_commands[@]}"; do
          if [[ -e $p/$file || -L $p/$file ]]; then
            [[ -f $p/$file && ! -L $p/$file ]] || return 1
            rm -f -- "$p/$file" || return 1
          fi
        done
        rmdir -- "$p" || return 1
      fi ;;
    synclib)
      p=$(ug_sync_lib_path)
      if [[ -e $p || -L $p ]]; then
        if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_dir_created "$p"; then return 0; fi
        [[ -d $p && ! -L $p ]] || return 1
        ug_sync_entries_only "$p" "${ug_sync_lib_files[@]}" || { printf '%s holds files ug-setup did not make\n' "$(ug_sync_lib_logical)" >&2; return 1; }
        for file in "${ug_sync_lib_files[@]}"; do
          if [[ -e $p/$file || -L $p/$file ]]; then
            [[ -f $p/$file && ! -L $p/$file ]] || return 1
            rm -f -- "$p/$file" || return 1
          fi
        done
        rmdir -- "$p" || return 1
      fi ;;
    syncowner|syncconfig|syncstatus)
      p=$(ug_sync_item_path "$kind") || return 1
      if [[ -e $p || -L $p ]]; then
        if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_dir_created "$p"; then return 0; fi
        [[ -d $p && ! -L $p ]] || return 1
        rmdir -- "$p" 2>/dev/null || { printf 'retained data stays in %s\n' "$(ug_sync_item_value "$kind")" >&2; return 1; }
      fi ;;
    *) return 1 ;;
  esac
  return 0
}

ug_sync_source_binding_info() {
  local owner_dir out rc=0
  [[ -n ${cfg_sync_json:-} ]] || return 1
  owner_dir=$(ug_sync_owner_dir_path) || return 1
  out=$(UG_SYNC_CONFIG_JSON="$cfg_sync_json" /usr/bin/ruby -I "$ug_core_src/lib" -rsync -rsource -rjson - "$owner_dir" <<'RUBY' 2>/dev/null
require 'etc'
config = JSON.parse(ENV.fetch('UG_SYNC_CONFIG_JSON'))
owner_dir = ARGV.fetch(0)
begin
  if Process.euid == 0
    owner = config.is_a?(Hash) && config['account'].is_a?(Hash) ? config['account']['owner'] : nil
    if owner
      account = Etc.getpwnam(owner.to_s)
      Process::Sys.setegid(account.gid)
      Process::Sys.seteuid(account.uid)
    end
  end
  binding = UG::Source.new(config, '').binding
  stored = nil
  if binding['mode'] != 'git-url' && (File.exist?(owner_dir) || File.symlink?(owner_dir))
    stored = UG::Source.read_binding(owner_dir)
  end
  state = UG::Source.binding_state(binding, stored)
  values = [
    binding['mode'],
    state['status'],
    state['requires_approval'],
    state['plan_id'],
    binding['remote'],
    binding['branch'],
    Array(state['changes']).join(',')
  ]
  puts values.map { |value| value.nil? ? '' : value.to_s }.join("\t")
rescue UG::Error
  exit 77
rescue StandardError
  exit 70
end
RUBY
) || rc=$?
  (( rc == 0 )) || return "$rc"
  [[ -n $out ]] || return 1
  printf '%s\n' "$out"
}

ug_sync_source_preview_json() {
  local path=${1:-${config:-}} owner_dir=${2:-} out rc=0
  if [[ -z $path ]]; then
    printf '%s\n' '{"error":{"code":78,"id":"settings","text":"missing source settings path","do":"correct the settings and try again"}}'
    return 78
  fi
  if [[ -z $owner_dir ]]; then owner_dir=$(ug_sync_owner_dir_path) || return 70; fi
  out=$(/usr/bin/ruby -I "$ug_core_src/lib" -rsync -rsource -rjson - "$path" "$owner_dir" <<'RUBY' 2>/dev/null
path, owner_dir = ARGV
begin
  raw = UG.yaml(path)
  config = UG.config(path, raw)
  puts JSON.generate(UG::Source.preview(config, data: owner_dir))
rescue UG::Error => e
  puts JSON.generate('error' => {'code' => e.code, 'id' => e.id, 'text' => e.message, 'do' => e.action})
  exit e.code
rescue StandardError
  puts JSON.generate('error' => {'code' => 70, 'id' => 'source-preview-crashed', 'text' => 'the source preview failed', 'do' => 'read the log and fix the program'})
  exit 70
end
RUBY
) || rc=$?
  if [[ -z $out ]]; then
    printf '%s\n' '{"error":{"code":70,"id":"source-preview-crashed","text":"the source preview failed","do":"read the log and fix the program"}}'
    return 70
  fi
  printf '%s\n' "$out"
  return "$rc"
}

ug_sync_staged_binding_install() {
  local staged dest doc rc=0
  [[ -n ${ug_root_dir:-} ]] || return 0
  staged=$ug_root_dir/source-binding.json
  [[ -e $staged || -L $staged ]] || return 0
  if [[ ! -f $staged || -L $staged ]]; then
    printf 'the staged source binding is not a plain file\n' >&2
    return 1
  fi
  doc=$(/usr/bin/ruby -I "$ug_core_src/lib" -rsource -rjson - "$staged" <<'RUBY' 2>/dev/null
path = ARGV.fetch(0)
begin
  data = JSON.parse(File.read(path, 2_097_153))
  raise 'invalid' unless data.is_a?(Hash) && UG::Source.binding_doc?(data)
  plan = data['plan_id']
  raise 'invalid' unless plan.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(plan)
  raise 'invalid' unless plan == UG::Source.plan_id(data)
  puts JSON.generate(data)
rescue StandardError
  exit 1
end
RUBY
) || rc=$?
  if (( rc != 0 )) || [[ -z $doc ]]; then
    printf 'the staged source binding is not valid\n' >&2
    return 1
  fi
  dest=$(ug_sync_owner_dir_path) || return 1
  [[ -d $dest && ! -L $dest ]] || return 1
  local existed=0
  if [[ -e $dest/source-binding.json || -L $dest/source-binding.json ]]; then existed=1; fi
  ug_put_file "$dest/source-binding.json" 600 "$cfg_owner:staff" "$doc"$'\n' || return 1
  (( existed )) || ug_sync_created_files+=("$dest/source-binding.json")
}

ug_sync_source_binding_refusal() {
  (( ${cfg_sync:-0} )) || return 0
  [[ ${cfg_source:-} == /* ]] || return 0
  (( ${ug_sync_check_mode:-0} == 1 )) && return 0
  local info status plan_id rest staged staged_plan
  if ! info=$(ug_sync_source_binding_info); then
    ug_refuse 77 'cannot check the local source binding'
    return 0
  fi
  rest=${info#*$'\t'}
  status=${rest%%$'\t'*}; rest=${rest#*$'\t'}
  rest=${rest#*$'\t'}
  plan_id=${rest%%$'\t'*}
  case $status in approval-required|changed) ;; *) return 0 ;; esac
  if [[ -n ${ug_approve_source_plan:-} && ${ug_approve_source_plan:-} == "$plan_id" && $plan_id =~ ^[0-9a-f]{64}$ ]]; then
    return 0
  fi
  if [[ -n ${ug_root_dir:-} ]]; then
    staged=$ug_root_dir/source-binding.json
    if [[ -f $staged && ! -L $staged ]]; then
      staged_plan=$(/usr/bin/ruby -rjson - "$staged" <<'RUBY' 2>/dev/null
begin
  data = JSON.parse(File.read(ARGV.fetch(0), 2_097_153))
  plan = data.is_a?(Hash) ? data['plan_id'] : nil
  raise 'invalid' unless plan.is_a?(String) && /\A[0-9a-f]{64}\z/.match?(plan)
  puts plan
rescue StandardError
  exit 1
end
RUBY
) || staged_plan=''
      [[ $staged_plan == "$plan_id" ]] && return 0
    fi
  fi
  if [[ $status == changed ]]; then
    ug_refuse 78 "the local source binding changed; run ug-setup --check, then approve the source binding with ug-setup --approve-source $plan_id"
  else
    ug_refuse 78 "the local source binding is not approved; run ug-setup --check, then approve the source binding with ug-setup --approve-source $plan_id"
  fi
  return 0
}

ug_sync_plan_refusals() {
  local kind value logical p entry meta mode uid line boot_error
  local -a live=()
  if ! ug_sync_account_ready; then
    ug_refuse 2 "sync needs the account installed first; run ug-setup once without source, then add source"
    return 0
  fi
  for kind in stagegroup stageuser; do
    value=$(ug_record_value "$kind" 2>/dev/null) || continue
    ug_item_check "$kind" "$value" || ug_refuse 77 "staging account $ug_stage_name does not match the record; fix it by hand or remove _ugstage and its stagegroup/stageuser record lines, then run ug-setup with the source config again"
  done
  if ug_sync_record_active; then
    ug_refuse 2 "sync is installed and active; run ug-setup --remove-sync before installing again"
    return 0
  fi
  ug_sync_known_hosts_content >/dev/null || ug_refuse 77 "cannot read the Mac public ed25519 SSH host key /etc/ssh/ssh_host_ed25519_key.pub"
  [[ -d $(ug_path "$cfg_owner_home") && ! -L $(ug_path "$cfg_owner_home") ]] || ug_refuse 77 "owner home $cfg_owner_home is not a plain folder"
  if ug_sync_boot_mode; then
    ug_sync_owner_uid >/dev/null || ug_refuse 77 "owner $cfg_owner is not an unprivileged local user; sync_at_boot runs underground.sources as $cfg_owner, not root"
    ug_sync_launch_parent_safe || ug_refuse 77 "parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write"
    ug_sync_system_log_ok || ug_refuse 77 "system sync log path $(ug_sync_system_log_logical) or its folder $(ug_sync_system_log_dir_logical) is not a root-owned path without group or other write"
    if ! boot_error=$(ug_sync_system_agent_boot_check); then ug_refuse 77 "$boot_error"; fi
    if ug_sync_gui_agent_present; then ug_refuse 77 "owner LaunchAgent underground.sources exists or is loaded; remove it before enabling sync_at_boot"; fi
  else
    ug_sync_launch_parent_safe || ug_refuse 77 "owner LaunchAgents folder $cfg_owner_home/Library/LaunchAgents is not safe"
  fi
  ug_sync_shared_parent_ok || ug_refuse 77 "parent folder /Users/Shared is not a sticky folder owned by root"
  while IFS= read -r entry; do [[ -n $entry ]] && live+=("$entry"); done < <(ug_live_paths)
  for kind in "${ug_sync_kinds[@]}"; do
    logical=$(ug_sync_item_value "$kind") || continue
    for entry in ${live[@]+"${live[@]}"}; do
      # Directory Services lists the owner home too. Only the GUI plist belongs inside it.
      if [[ $kind == syncagent && $entry == "$cfg_owner_home" && $logical == "$cfg_owner_home/Library/LaunchAgents/underground.sources.plist" ]]; then
        continue
      fi
      ug_paths_conflict "$(ug_path "$logical")" "$(ug_path "$entry")" && ug_refuse 77 "new path $logical conflicts with live path $entry"
    done
  done
  for kind in syncowner syncconfig syncstatus; do
    logical=$(ug_sync_item_value "$kind"); p=$(ug_sync_item_path "$kind")
    [[ -e $p || -L $p ]] || continue
    if (( ${ug_record_present:-0} )) && ug_record_has "$kind $logical"; then
      case $kind in syncowner) mode=700 ;; *) mode=755 ;; esac
      ug_sync_dir_is "$p" "$cfg_owner" "$mode" || ug_refuse 77 "$logical exists but does not hold what ug-setup wrote"
    else
      ug_refuse 77 "$logical already exists and the record does not name it"
    fi
  done
  logical=$(ug_sync_host_logical); p=$(ug_sync_host_path)
  if [[ -e $p || -L $p ]]; then
    if (( ${ug_record_present:-0} )) && ug_record_has "synchost $logical"; then
      ug_sync_file_is "$p" "$cfg_owner" 600 || ug_refuse 77 "$logical exists but does not hold what ug-setup wrote"
    else
      ug_refuse 77 "$logical already exists and the record does not name it"
    fi
  fi
  for kind in syncbin synclib; do
    logical=$(ug_sync_item_value "$kind"); p=$(ug_sync_item_path "$kind")
    [[ -e $p || -L $p ]] || continue
    if (( ${ug_record_present:-0} )) && ug_record_has "$kind $logical"; then
      ug_sync_dir_is "$p" "$ug_trusted_owner" 755 || ug_refuse 77 "$logical exists but does not hold what ug-setup wrote"
      if [[ $kind == syncbin ]]; then
        ug_sync_entries_only "$p" "${ug_sync_commands[@]}" || ug_refuse 77 "$logical holds files ug-setup did not make"
        ug_sync_entries_plain "$p" "${ug_sync_commands[@]}" || ug_refuse 77 "$logical holds a file that is not plain"
      else
        ug_sync_entries_only "$p" "${ug_sync_lib_files[@]}" || ug_refuse 77 "$logical holds files ug-setup did not make"
        ug_sync_entries_plain "$p" "${ug_sync_lib_files[@]}" || ug_refuse 77 "$logical holds a file that is not plain"
      fi
    else
      ug_refuse 77 "$logical already exists and the record does not name it"
    fi
  done
  logical=$(ug_sync_agent_logical); p=$(ug_sync_agent_path)
  if [[ -e $p || -L $p ]]; then
    if (( ${ug_record_present:-0} )) && ug_record_has "syncagent $logical"; then
      [[ -f $p && ! -L $p ]] || { ug_refuse 77 "$logical is not a plain file"; p=''; }
      if [[ -n $p ]]; then
        meta=$(ug_owner_of "$p") || meta=''
        if ug_sync_boot_mode; then
          case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) ug_refuse 77 "$logical has an unexpected owner" ;; esac
        else
          case ${meta%%:*} in "$cfg_owner"|"$ug_trusted_owner"|root) ;; *) ug_refuse 77 "$logical has an unexpected owner" ;; esac
        fi
        mode=$(ug_mode_of "$p") || mode=''
        [[ $mode =~ ^[0-7]+$ ]] && (( (8#$mode & 022) == 0 )) || ug_refuse 77 "$logical can be written by group or others"
      fi
    else
      ug_refuse 77 "$logical already exists and the record does not name it"
    fi
  fi
  if ! (( ${ug_record_present:-0} )) || ! ug_record_has "syncagent $logical"; then
    if ug_sync_boot_mode; then
      if launchctl print "system/underground.sources" >/dev/null 2>&1; then
        ug_refuse 77 "LaunchDaemon underground.sources is loaded and the record does not name it"
      fi
    else
      uid=$(ug_sync_owner_uid 2>/dev/null) || uid=''
      if [[ -n $uid ]] && launchctl print "gui/$uid/underground.sources" >/dev/null 2>&1; then
        ug_refuse 77 "LaunchAgent underground.sources is loaded and the record does not name it"
      fi
      if launchctl print "system/underground.sources" >/dev/null 2>&1; then
        ug_refuse 77 "LaunchDaemon underground.sources is loaded and the record does not name it"
      fi
    fi
  fi
  if ! ug_sync_boot_mode; then
    logical=$(ug_sync_system_agent_logical); p=$(ug_sync_system_agent_path)
    if [[ -e $p || -L $p ]]; then
      if ! (( ${ug_record_present:-0} )) || ! ug_record_has "syncagent $logical"; then
        ug_refuse 77 "$logical already exists and the record does not name it"
      fi
    fi
  fi
  ug_tools_plan_refusals
  ug_sync_source_binding_refusal
  return 0
}

ug_sync_install_steps() {
  local kind value out
  ug_record_snapshot_prior
  ug_made=(); ug_sync_created_dirs=(); ug_sync_created_files=()
  ug_step_name=tools-daemon
  if ug_tools_daemon_loaded; then
    out=$(ug_tools_daemon_print 2>/dev/null) || out=''
    if ! ug_tools_daemon_loaded_expected "$out"; then
      printf 'LaunchDaemon %s is already loaded and does not match this installation; not booting it out\n' "$ug_tools_daemon_label" >&2
      return 1
    fi
  fi
  ug_tools_stage_install_steps || return 1
  for kind in "${ug_sync_kinds[@]}"; do
    value=$(ug_sync_item_value "$kind") || return 1
    case $kind in
      syncowner) ug_step_name=sync-owner ;; syncconfig) ug_step_name=sync-store ;; syncstatus) ug_step_name=sync-status ;;
      synchost) ug_step_name=sync-config ;; syncbin) ug_step_name=sync-bin ;; synclib) ug_step_name=sync-lib ;; syncagent) ug_step_name=sync-agent ;;
      toolswish) ug_step_name=tools-wish ;; toolstools) ug_step_name=tools-store ;; toolslog) ug_step_name=tools-log ;; toolsdaemon) ug_step_name=tools-daemon ;;
    esac
    if ! ug_record_add "$kind $value"; then return 1; fi
    if ! ug_sync_item_exists "$kind" "$value"; then case " ${ug_made[*]} " in *" $kind $value "*) ;; *) ug_made+=("$kind $value") ;; esac; fi
    ug_sync_item_make "$kind" "$value" || return 1
  done
  return 0
}

ug_sync_services_refusal() {
  local state applied owner agent out rc=0 plist
  state=$(ug_path "$(ug_sync_owner_dir_logical)/services.state.json")
  applied=$(ug_path "$(ug_sync_owner_dir_logical)/services.applied.json")
  owner=$(ug_path "$(ug_sync_store_logical)/services.json")
  agent=$(ug_path "$(ug_sync_store_logical)/services-agent.json")
  out=$(/usr/bin/ruby -rjson -e '
def load_json(path)
  return nil unless File.exist?(path) || File.symlink?(path)
  st = File.lstat(path)
  return :bad unless st.file? && !st.symlink?
  d = JSON.parse(File.read(path, 2_097_153))
  d.is_a?(Hash) ? d : :bad
rescue StandardError
  :bad
end
def fail_with(msg)
  puts msg
  exit 0
end
state, applied, owner, agent = ARGV
d = load_json(state)
fail_with("services state is unreadable; resolve services before remove-sync") if d == :bad
if d.is_a?(Hash)
  fail_with("services state is invalid; resolve services before remove-sync") unless d["enabled"].is_a?(Array)
  fail_with("services are enabled; turn them off with ug-switch and run ug-sync, then --remove-sync") unless d["enabled"].empty?
end
d = load_json(applied)
fail_with("services applied state is unreadable; resolve services before remove-sync") if d == :bad
if d.is_a?(Hash)
  fail_with("services still have applied jobs or routes; turn them off with ug-switch and run ug-sync, then --remove-sync") if (d["jobs"].is_a?(Hash) && !d["jobs"].empty?) || (d["routes"].is_a?(Array) && !d["routes"].empty?)
end
[owner, agent].each do |path|
  d = load_json(path)
  next if d.nil?
  fail_with("services runtime manifest is unreadable; run ug-sync before remove-sync") if d == :bad
  if d.is_a?(Hash) && d["services"].is_a?(Array) && d["services"].any? { |s| s.is_a?(Hash) && s["enabled"] == true }
    fail_with("services are marked on; turn them off with ug-switch and run ug-sync, then --remove-sync")
  end
end
' "$state" "$applied" "$owner" "$agent" 2>/dev/null) || rc=$?
  if (( rc != 0 )); then ug_record_error="services state could not be checked; resolve services before remove-sync"; return 1; fi
  if [[ -n $out ]]; then ug_record_error=$out; return 1; fi
  for plist in "$(ug_path "$cfg_owner_home/Library/LaunchAgents")"/underground.svc.*.plist; do
    if [[ -e $plist || -L $plist ]]; then
      ug_record_error="service plist ${plist##*/} remains; resolve services before remove-sync"
      return 1
    fi
  done
  return 0
}

ug_sync_runtime_gone() {
  local uid
  [[ ! -e $(ug_sync_system_agent_path) && ! -L $(ug_sync_system_agent_path) ]] || return 1
  if launchctl print system/underground.sources >/dev/null 2>&1; then return 1; fi
  [[ ! -e $(ug_sync_gui_agent_path) && ! -L $(ug_sync_gui_agent_path) ]] || return 1
  uid=$(ug_sync_owner_uid 2>/dev/null) || uid=''
  if [[ -n $uid ]] && launchctl print "gui/$uid/underground.sources" >/dev/null 2>&1; then return 1; fi
  [[ ! -e $(ug_tools_daemon_path) && ! -L $(ug_tools_daemon_path) ]] || return 1
  ! ug_tools_daemon_loaded || return 1
  [[ ! -e $(ug_sync_host_path) && ! -L $(ug_sync_host_path) ]] || return 1
  [[ ! -e $(ug_sync_bin_path) && ! -L $(ug_sync_bin_path) ]] || return 1
  [[ ! -e $(ug_sync_lib_path) && ! -L $(ug_sync_lib_path) ]] || return 1
  ug_sync_services_refusal || return 1
  return 0
}

ug_sync_remove_runtime() {
  local kind value line prev=${ug_sync_explicit_undo:-0}
  ug_sync_explicit_undo=1
  for kind in "${ug_sync_runtime_order[@]}"; do
    value=$(ug_record_value "$kind" 2>/dev/null) || value=$(ug_sync_item_value "$kind") || { ug_sync_explicit_undo=$prev; return 1; }
    line="$kind $value"
    ug_record_has "$line" || continue
    if ! ug_sync_item_undo "$kind" "$value"; then ug_sync_explicit_undo=$prev; return 1; fi
    if ! ug_record_drop "$kind"; then ug_sync_explicit_undo=$prev; return 1; fi
  done
  ug_sync_explicit_undo=$prev
  return 0
}

ug_sync_proof() {
  local kind ok bad=0 uid cmd_count lib_count
  cmd_count=${#ug_sync_commands[@]}; lib_count=${#ug_sync_libs[@]}
  ok=1
  for kind in syncowner syncconfig syncstatus; do ug_sync_item_check "$kind" "$(ug_sync_item_value "$kind")" || ok=0; done
  if (( ok )); then ug_proof "sync dirs" "owner 700, store 755, status 755" "ok" PASS; else ug_proof "sync dirs" "owner 700, store 755, status 755" "missing or wrong" FAIL; bad=1; fi
  ok=1; ug_sync_item_check synchost "$(ug_sync_host_logical)" || ok=0
  if (( ok )); then ug_proof "sync config" "host.yml owner 600 with normalized settings" "matches" PASS; else ug_proof "sync config" "host.yml owner 600 with normalized settings" "missing or different" FAIL; bad=1; fi
  ok=1; ug_sync_item_check syncbin "$(ug_sync_bin_logical)" || ok=0
  if (( ok )); then ug_proof "sync commands" "$cmd_count commands root-owned 555" "ok" PASS; else ug_proof "sync commands" "$cmd_count commands root-owned 555" "missing or different" FAIL; bad=1; fi
  ok=1; ug_sync_item_check synclib "$(ug_sync_lib_logical)" || ok=0
  if (( ok )); then ug_proof "sync libraries" "$lib_count libraries and known_hosts pinned from the host key" "ok" PASS; else ug_proof "sync libraries" "$lib_count libraries and known_hosts pinned from the host key" "missing or different" FAIL; bad=1; fi
  ok=1; ug_sync_item_check syncagent "$(ug_sync_agent_logical)" || ok=0
  uid=$(ug_sync_owner_uid 2>/dev/null) || uid=none
  if ug_sync_boot_mode; then
    if (( ok )); then ug_proof "sync daemon" "underground.sources LaunchDaemon registered and loaded in system as $cfg_owner (not root) every ${cfg_every:-60} s with --config $(ug_sync_host_logical)" "loaded" PASS
    else ug_proof "sync daemon" "underground.sources LaunchDaemon registered and loaded in system as $cfg_owner (not root) every ${cfg_every:-60} s with --config $(ug_sync_host_logical)" "missing, disabled or different" FAIL; bad=1; fi
  else
    if (( ok )); then ug_proof "sync agent" "underground.sources loaded in gui/$uid every ${cfg_every:-60} s with --config $(ug_sync_host_logical)" "loaded" PASS
    else ug_proof "sync agent" "underground.sources loaded in gui/$uid every ${cfg_every:-60} s with --config $(ug_sync_host_logical)" "not loaded" FAIL; bad=1; fi
  fi
  ug_tools_proof || bad=1
  return "$bad"
}

ug_sync_prove_body() {
  local before=$1 fail_rc=1
  ug_step_name=sync-install
  if ! ug_sync_install_steps; then fail_rc=$(ug_sync_fail_rc); ug_fail_step "${ug_step_name:-sync-install}" "$fail_rc"; return "$fail_rc"; fi
  if ! ug_root_proof; then ug_fail_step proof; return 1; fi
  if ! ug_sync_proof; then ug_fail_step proof; return 1; fi
  ug_stage_row 'sync install' 'installed' 'ok' PASS
  ug_step_name=live-compare
  if ! ug_root_look "$before" 'live after install'; then ug_fail_step live-compare; return 1; fi
  ug_step_name=sync-remove
  if ! ug_sync_services_refusal; then printf '%s\n' "$ug_record_error" >&2; ug_fail_step sync-remove; return 1; fi
  if ! ug_sync_remove_runtime; then ug_fail_step sync-remove; return 1; fi
  if ! ug_sync_runtime_gone; then printf 'sync files remain after remove-sync\n' >&2; ug_fail_step sync-remove; return 1; fi
  ug_stage_row 'remove sync' 'taken back' 'ok' PASS
  ug_step_name=live-compare
  if ! ug_root_look "$before" 'live after remove'; then ug_fail_step live-compare; return 1; fi
  ug_step_name=sync-install-again
  if ! ug_sync_install_steps; then fail_rc=$(ug_sync_fail_rc); ug_fail_step "${ug_step_name:-sync-install-again}" "$fail_rc"; return "$fail_rc"; fi
  if ! ug_sync_proof; then ug_fail_step proof; return 1; fi
  ug_step_name=live-compare
  if ! ug_root_look "$before" 'live after second install'; then ug_fail_step live-compare; return 1; fi
  ug_table
  if ug_open_line; then return "$ug_exit_open"; fi
  printf 'PASS\n'; return 0
}

ug_sync_remove_prepare() {
  local line kind p value domain out
  ug_record_error=''
  if [[ ! -e $(ug_record_path) && ! -L $(ug_record_path) ]]; then ug_record_error="no record at $(ug_record_path)"; return 2; fi
  ug_record_load || return 1
  if ! ug_sync_services_refusal; then return 1; fi
  local any=0 runtime=0
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    kind=${line%% *}
    case $kind in
      syncowner|syncconfig|syncstatus|toolswish|toolstools|toolslog) any=1 ;;
      syncagent|synchost|syncbin|synclib|toolsdaemon) any=1; runtime=1 ;;
    esac
  done
  if (( ! any )); then ug_record_error="the record does not name a sync installation"; return 2; fi
  if (( ! runtime )); then
    if ug_sync_runtime_gone; then return 3; fi
    ug_record_error="sync runtime files or the sync launchd job remain without record lines; remove them before remove-sync"
    return 1
  fi
  for kind in "${ug_sync_runtime_order[@]}"; do
    if [[ $kind == syncagent ]]; then
      line=$(ug_record_value syncagent 2>/dev/null) || line=$(ug_sync_agent_logical) || return 1
      p=$(ug_path "$line") || return 1
    else
      p=$(ug_sync_item_path "$kind") || return 1
    fi
    [[ -e $p || -L $p ]] || continue
    case $kind in
      syncagent)
        [[ -f $p && ! -L $p ]] || { ug_record_error="$line is not a plain file"; return 1; } ;;
      synchost)
        [[ -f $p && ! -L $p ]] || { ug_record_error="$(ug_sync_host_logical) is not a plain file"; return 1; } ;;
      toolsdaemon)
        [[ -f $p && ! -L $p ]] || { ug_record_error="$(ug_tools_daemon_logical) is not a plain file"; return 1; } ;;
      syncbin)
        [[ -d $p && ! -L $p ]] || { ug_record_error="$(ug_sync_bin_logical) is not a plain folder"; return 1; }
        ug_sync_entries_only "$p" "${ug_sync_commands[@]}" || { ug_record_error="$(ug_sync_bin_logical) holds files ug-setup did not make"; return 1; }
        ug_sync_entries_plain "$p" "${ug_sync_commands[@]}" || { ug_record_error="$(ug_sync_bin_logical) holds a file that is not plain"; return 1; } ;;
      synclib)
        [[ -d $p && ! -L $p ]] || { ug_record_error="$(ug_sync_lib_logical) is not a plain folder"; return 1; }
        ug_sync_entries_only "$p" "${ug_sync_lib_files[@]}" || { ug_record_error="$(ug_sync_lib_logical) holds files ug-setup did not make"; return 1; }
        ug_sync_entries_plain "$p" "${ug_sync_lib_files[@]}" || { ug_record_error="$(ug_sync_lib_logical) holds a file that is not plain"; return 1; } ;;
    esac
  done
  if value=$(ug_record_value syncagent 2>/dev/null); then
    domain=$(ug_sync_agent_domain_for_value "$value") || { ug_record_error="the record names an unknown syncagent path $value"; return 1; }
    if launchctl print "$domain/underground.sources" >/dev/null 2>&1; then
      if [[ $domain == system ]]; then
        out=$(launchctl print system/underground.sources 2>/dev/null) || { ug_record_error="cannot read LaunchDaemon underground.sources"; return 1; }
        if ! ug_sync_system_loaded_expected "$out" "" "$value"; then
          ug_record_error="LaunchDaemon underground.sources is loaded but does not match this installation"; return 1
        fi
      else
        out=$(launchctl print "$domain/underground.sources" 2>/dev/null) || { ug_record_error="cannot read LaunchAgent underground.sources"; return 1; }
        if ! ug_sync_gui_loaded_expected "$out" "$value"; then
          ug_record_error="LaunchAgent underground.sources is loaded but does not match this installation"; return 1
        fi
      fi
      ug_sync_agent_wait_idle_domain "$domain" || {
        if [[ $domain == system ]]; then ug_record_error="LaunchDaemon underground.sources is still running"
        else ug_record_error="LaunchAgent underground.sources is still running"; fi
        return 1
      }
    fi
  fi
  if ug_tools_daemon_loaded; then
    out=$(ug_tools_daemon_print 2>/dev/null) || { ug_record_error="cannot read LaunchDaemon underground.tools"; return 1; }
    if ! ug_tools_daemon_loaded_expected "$out"; then ug_record_error="LaunchDaemon underground.tools is loaded but does not match this installation"; return 1; fi
    ug_tools_daemon_wait_idle || { ug_record_error="LaunchDaemon underground.tools is still running"; return 1; }
  fi
  return 0
}

ug_sync_normalize_root_config() {
  local json=$1 out line tag val key file found
  local name='' owner='' folder='' branch='' source='' every='' log_days='' proxy_port='' sync_at_boot=''
  local -a keys=()
  [[ -n $json ]] || return 1
  out=$(printf '%s\n' "$json" | /usr/bin/ruby -rjson -e 'd=JSON.parse(STDIN.read); a=d["account"] || {}; puts "name\t#{a["name"]}"; puts "owner\t#{a["owner"]}"; puts "folder\t#{a["folder"]}"; puts "every\t#{d["every"]}"; puts "branch\t#{d["branch"]}"; puts "source\t#{d["source"]}"; puts "log_days\t#{d["log_days"]}"; puts "proxy_port\t#{d["proxy_port"]}" if d.key?("proxy_port"); puts "sync_at_boot\t#{d["sync_at_boot"] == true ? 1 : 0}"; (a["login_keys"] || []).each { |k| puts "key\t#{k}" }' 2>/dev/null) || return 1
  while IFS=$'\t' read -r tag val; do
    case $tag in
      name) name=$val ;; owner) owner=$val ;; folder) folder=$val ;;
      every) every=$val ;; branch) branch=$val ;; source) source=$val ;; log_days) log_days=$val ;; proxy_port) proxy_port=$val ;; sync_at_boot) sync_at_boot=$val ;;
      key) keys+=("$val") ;;
      *) return 1 ;;
    esac
  done <<<"$out"
  [[ $name == "$cfg_name" && $owner == "$cfg_owner" && $folder == "$cfg_folder" ]] || return 1
  [[ $every =~ ^[1-9][0-9]*$ && $log_days =~ ^[1-9][0-9]*$ && -n $source && ( -z $proxy_port || $proxy_port =~ ^[1-9][0-9]*$ ) && ( $sync_at_boot == 0 || $sync_at_boot == 1 ) ]] || return 1
  ((${#keys[@]})) || return 1
  ((${#keys[@]} == ${#cfg_key_files[@]})) || return 1
  for key in "${keys[@]}"; do
    [[ $key == /* ]] || return 1
    found=0
    for file in "${cfg_key_files[@]}"; do [[ $file == "$key" ]] && { found=1; break; }; done
    (( found )) || return 1
  done
  for file in "${cfg_key_files[@]}"; do
    found=0
    for key in "${keys[@]}"; do [[ $key == "$file" ]] && { found=1; break; }; done
    (( found )) || return 1
  done
  cfg_sync_name=$name; cfg_sync_owner=$owner; cfg_sync_folder=$folder
  cfg_sync_branch=$branch; cfg_sync_source=$source; cfg_sync_every=$every; cfg_sync_log_days=$log_days
  cfg_every=$every; cfg_source=$source; cfg_branch=$branch; cfg_log_days=$log_days; cfg_proxy_port=$proxy_port; cfg_sync_at_boot=$sync_at_boot
  return 0
}

ug_sync_root_remove_sync() {
  local status=0 line
  ug_root_load_values || { printf 'FAIL values\n'; return 1; }
  ug_root_make_work || { printf 'FAIL work\n'; return 1; }
  ug_sync_remove_prepare || status=$?
  if (( status == 2 )); then
    printf 'ug-setup: %s: %s; %s\n' "$ug_what_refused" "$ug_record_error" "$ug_todo_refused" >&2
    printf 'FAIL remove-sync\n'; return "$ug_exit_refused"
  fi
  if (( status == 3 )); then
    printf 'sync is not installed; retained data stays\nPASS\n'; return 0
  fi
  if (( status != 0 )); then
    printf 'ug-setup: %s: %s; %s\n' "$ug_what_unsafe" "$ug_record_error" "$ug_todo_unsafe" >&2
    printf 'FAIL remove-sync\n'; return "$ug_exit_unsafe"
  fi
  ug_live_before || return 1
  printf 'ug-setup remove-sync will take back:\n'
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    case ${line%% *} in syncagent|synchost|syncbin|synclib|toolsdaemon) ug_plan_line "$line" ;; esac
  done
  printf '  keep owner data, store and current link, wish, tools store, logs, published status and links; record markers stay\n'
  ug_in_remove_sync=1
  trap 'ug_signal INT 130' INT; trap 'ug_signal TERM 143' TERM; trap 'ug_signal HUP 143' HUP
  if ! ug_sync_remove_runtime; then ug_in_remove_sync=0; printf 'FAIL remove-sync\n'; return 1; fi
  ug_in_remove_sync=0
  if ! ug_sync_runtime_gone; then printf 'sync files remain after remove-sync\n' >&2; printf 'FAIL remove-sync\n'; return 1; fi
  if ! ug_live_look "$ug_root_work/before" 'live after remove' "$ug_root_work"; then printf 'FAIL live-side\n'; return 1; fi
  printf 'PASS\n'; return 0
}
