# shellcheck shell=bash
ug_tools_commands=(ug-tools ug-recover ug-install-tool)
ug_tools_libs=(base.bash files.rb tools.rb tools-service.rb recovery.rb install-tool.bash)
ug_tools_kept_kinds=(toolswish toolstools toolslog)
ug_tools_runtime_kinds=(toolsdaemon)
ug_tools_kinds=(toolswish toolstools toolslog toolsdaemon)
ug_tools_daemon_label=underground.tools

ug_tools_wish_logical() { printf '%s/wish\n' "$cfg_folder"; }
ug_tools_store_logical() { printf '%s/tools\n' "$cfg_folder"; }
ug_tools_logs_logical() { printf '%s/logs\n' "$cfg_folder"; }
ug_tools_daemon_logical() { printf '/Library/LaunchDaemons/%s.plist\n' "$ug_tools_daemon_label"; }
ug_tools_wish_path() { ug_path "$(ug_tools_wish_logical)"; }
ug_tools_store_path() { ug_path "$(ug_tools_store_logical)"; }
ug_tools_logs_path() { ug_path "$(ug_tools_logs_logical)"; }
ug_tools_daemon_path() { ug_path "$(ug_tools_daemon_logical)"; }
ug_tools_wish_file_path() { printf '%s/tools.json\n' "$(ug_tools_wish_path)"; }
ug_tools_log_file_path() { printf '%s/ug-tools.log\n' "$(ug_tools_logs_path)"; }

ug_tools_item_value() {
  case $1 in
    toolswish) ug_tools_wish_logical ;;
    toolstools) ug_tools_store_logical ;;
    toolslog) ug_tools_logs_logical ;;
    toolsdaemon) ug_tools_daemon_logical ;;
    *) return 1 ;;
  esac
}
ug_tools_item_path() {
  case $1 in
    toolswish) ug_tools_wish_path ;;
    toolstools) ug_tools_store_path ;;
    toolslog) ug_tools_logs_path ;;
    toolsdaemon) ug_tools_daemon_path ;;
    *) return 1 ;;
  esac
}
ug_tools_item_plan() {
  case $1 in
    toolswish) printf 'create or keep wish folder %s (owner, mode 755)\n' "$(ug_tools_wish_logical)" ;;
    toolstools) printf 'create or keep tool store %s (root, mode 755)\n' "$(ug_tools_store_logical)" ;;
    toolslog) printf 'create or keep tools log folder %s (root, mode 755)\n' "$(ug_tools_logs_logical)" ;;
    toolsdaemon) printf 'install LaunchDaemon %s (root, every 30 s, --root %s)\n' "$ug_tools_daemon_label" "$cfg_folder" ;;
    *) return 1 ;;
  esac
}
ug_tools_item_exists() {
  local p
  p=$(ug_tools_item_path "$1") || return 1
  [[ -e $p || -L $p ]]
}

ug_tools_xml_escape() {
  local s=$1
  s=${s//&/&amp;}
  s=${s//</&lt;}
  s=${s//>/&gt;}
  printf '%s' "$s"
}
ug_tools_render_daemon() {
  local tpl=$ug_core_src/lib/launchd/underground.tools.plist line bin root log
  [[ -f $tpl && ! -L $tpl ]] || return 1
  bin=$(ug_tools_xml_escape "$cfg_folder/bin")
  root=$(ug_tools_xml_escape "$cfg_folder")
  log=$(ug_tools_xml_escape "$(ug_tools_logs_logical)/ug-tools.log")
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line//@BIN@/$bin}
    line=${line//@ROOT@/$root}
    line=${line//@LOG@/$log}
    printf '%s\n' "$line"
  done <"$tpl"
}
ug_tools_daemon_print() { launchctl print "system/$ug_tools_daemon_label" 2>/dev/null; }
ug_tools_daemon_loaded() { ug_tools_daemon_print >/dev/null; }
ug_tools_daemon_loaded_expected() {
  local out=$1 rendered_file=${2:-} daemon program root p expected
  [[ -n $out ]] || return 1
  daemon=$(ug_tools_daemon_logical); program=$cfg_folder/bin/ug-tools; root=$cfg_folder; p=$(ug_tools_daemon_path)
  if [[ -L $p ]]; then return 1; fi
  if [[ -e $p && ! -f $p ]]; then return 1; fi
  if [[ -n $rendered_file ]]; then
    [[ -f $p && -f $rendered_file ]] || return 1
    [[ $(<"$p") == $(<"$rendered_file") ]] || return 1
  elif [[ -f $p ]]; then
    expected=$(ug_tools_render_daemon) || return 1
    [[ $(<"$p") == "$expected" ]] || return 1
  else
    ug_record_has "toolsdaemon $daemon" || return 1
  fi
  # launchctl omits username for root. Require the system job, not just matching argv.
  printf '%s\n' "$out" | awk -v daemon="$daemon" -v program="$program" -v root="$root" -v label="$ug_tools_daemon_label" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (in_args) {
        if (line == "}") { in_args = 0; next }
        n++; args[n] = line; next
      }
      if (NR == 1 && line == "system/" label " = {") system_job = 1
      if (line == "type = LaunchDaemon") daemon_type = 1
      if (line ~ /^domain = /) { domains++; if (line != "domain = system") bad = 1 }
      if (line ~ /^path = /) { paths++; if (line != "path = " daemon) bad = 1 }
      if (line ~ /^program = /) { programs++; if (line != "program = " program) bad = 1 }
      if (line ~ /^username[[:space:]]*=/ && line != "username = root") bad = 1
      if (line ~ /^uid[[:space:]]*=/ && line != "uid = 0") bad = 1
      if (line == "arguments = {") { blocks++; in_args = 1 }
    }
    END { exit !(!bad && system_job && daemon_type && domains == 1 && paths == 1 && programs == 1 &&
                  blocks == 1 && !in_args && n == 3 && args[1] == program && args[2] == "--root" && args[3] == root) }
  '
}
ug_tools_daemon_running_out() { printf '%s\n' "$1" | grep -Eq '^[[:space:]]*(state = running|pid = [1-9][0-9]*)$'; }
ug_tools_daemon_wait_idle() {
  local out i=0 tries=${ug_tools_idle_wait:-180}
  while :; do
    out=$(ug_tools_daemon_print) || { printf 'cannot read LaunchDaemon %s before unload\n' "$ug_tools_daemon_label" >&2; return 1; }
    ug_tools_daemon_loaded_expected "$out" || { printf 'LaunchDaemon %s changed before unload\n' "$ug_tools_daemon_label" >&2; return 1; }
    ug_tools_daemon_running_out "$out" || return 0
    (( i < tries )) || { printf 'the underground.tools LaunchDaemon is still running; not booted out\n' >&2; return 1; }
    i=$((i + 1)); sleep 1
  done
}
ug_tools_launch_parent_ok() {
  local p path stop out
  p=$(ug_path /Library/LaunchDaemons)
  [[ -d $p && ! -L $p ]] || return 1
  ug_is_root_owned_path "$p" || return 1
  if [[ $ug_os == Darwin && -x /bin/ls ]]; then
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
ug_tools_daemon_make() {
  local p parent rendered tmp i tries out
  p=$(ug_tools_daemon_path); parent=${p%/*}
  ug_tools_launch_parent_ok || { printf 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write\n' >&2; return 1; }
  rendered=$(mktemp "${ug_root_work:-${TMPDIR:-/tmp}}/ug-tools-daemon.XXXXXX") || return 1
  if ! ug_tools_render_daemon >"$rendered"; then rm -f -- "$rendered"; return 1; fi
  if [[ -x /usr/bin/plutil ]] && ! /usr/bin/plutil -lint "$rendered" >/dev/null 2>&1; then
    printf 'the LaunchDaemon plist is not valid\n' >&2; rm -f -- "$rendered"; return 1
  fi
  if ug_tools_daemon_loaded; then
    out=$(ug_tools_daemon_print 2>/dev/null) || { printf 'cannot read LaunchDaemon %s\n' "$ug_tools_daemon_label" >&2; rm -f -- "$rendered"; return 1; }
    if ! ug_tools_daemon_loaded_expected "$out" "$rendered"; then
      printf 'LaunchDaemon %s is already loaded and does not match this installation; not booting it out\n' "$ug_tools_daemon_label" >&2
      rm -f -- "$rendered"; return 1
    fi
    if ! ug_tools_daemon_wait_idle; then rm -f -- "$rendered"; return 1; fi
    if ! launchctl bootout "system/$ug_tools_daemon_label" >/dev/null 2>&1; then
      printf 'cannot unload LaunchDaemon %s\n' "$ug_tools_daemon_label" >&2; rm -f -- "$rendered"; return 1
    fi
  fi
  tmp=$(mktemp "$parent/.underground.tools.XXXXXX") || { rm -f -- "$rendered"; return 1; }
  if ! cp -- "$rendered" "$tmp" || ! chmod 644 "$tmp" || ! chown "$ug_trusted_owner:wheel" "$tmp" || ! mv -f -- "$tmp" "$p"; then
    rm -f -- "$tmp" "$rendered"; return 1
  fi
  rm -f -- "$rendered"
  ug_sync_created_files+=("$p")
  launchctl enable "system/$ug_tools_daemon_label" >/dev/null 2>&1 || true
  tries=${ug_sync_bootstrap_tries:-5}; i=0
  while (( i < tries )); do
    ug_firewall_start_check || { ug_sync_launch_rc=77; return 1; }
    if launchctl bootstrap system "$p" >/dev/null 2>&1; then break; fi
    i=$((i + 1)); (( i < tries )) && sleep 1
  done
  (( i < tries )) || { printf 'launchctl bootstrap of %s failed\n' "$ug_tools_daemon_label" >&2; return 1; }
  out=$(ug_tools_daemon_print 2>/dev/null) || { printf 'LaunchDaemon %s is not loaded after bootstrap\n' "$ug_tools_daemon_label" >&2; return 1; }
  [[ -f $p && ! -L $p ]] || { printf 'LaunchDaemon %s plist is missing or unsafe after bootstrap\n' "$ug_tools_daemon_label" >&2; return 1; }
  ug_tools_daemon_loaded_expected "$out" || { printf 'LaunchDaemon %s loaded identity or arguments do not match after bootstrap\n' "$ug_tools_daemon_label" >&2; return 1; }
  return 0
}

ug_tools_item_make() {
  case $1 in
    toolswish) ug_sync_make_dir "$(ug_tools_wish_path)" "$cfg_owner:staff" 755 ;;
    toolstools) ug_sync_make_dir "$(ug_tools_store_path)" "$ug_trusted_owner:wheel" 755 ;;
    toolslog) ug_sync_make_dir "$(ug_tools_logs_path)" "$ug_trusted_owner:wheel" 755 ;;
    toolsdaemon) ug_tools_daemon_make ;;
    *) return 1 ;;
  esac
}
ug_tools_item_check() {
  local p out
  case $1 in
    toolswish) ug_sync_dir_is "$(ug_tools_wish_path)" "$cfg_owner" 755 ;;
    toolstools) ug_sync_dir_is "$(ug_tools_store_path)" "$ug_trusted_owner" 755 ;;
    toolslog) ug_sync_dir_is "$(ug_tools_logs_path)" "$ug_trusted_owner" 755 ;;
    toolsdaemon)
      p=$(ug_tools_daemon_path)
      ug_sync_file_is "$p" "$ug_trusted_owner" 644 || return 1
      out=$(ug_tools_daemon_print) || return 1
      ug_tools_daemon_loaded_expected "$out" ;;
    *) return 1 ;;
  esac
}
ug_tools_item_undo() {
  local p out rendered rc=0
  case $1 in
    toolswish|toolstools|toolslog)
      p=$(ug_tools_item_path "$1") || return 1
      if [[ -e $p || -L $p ]]; then
        if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_dir_created "$p"; then return 0; fi
        [[ -d $p && ! -L $p ]] || return 1
        rmdir -- "$p" 2>/dev/null || { printf 'retained data stays in %s\n' "$(ug_tools_item_value "$1")" >&2; return 1; }
      fi ;;
    toolsdaemon)
      p=$(ug_tools_daemon_path)
      if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_file_created "$p"; then return 0; fi
      out=$(ug_tools_daemon_print) || rc=$?
      if (( rc == 0 )); then
        if ! ug_tools_daemon_loaded_expected "$out"; then
          printf 'LaunchDaemon %s is already loaded and does not match this installation; not booting it out\n' "$ug_tools_daemon_label" >&2; return 1
        fi
        ug_tools_daemon_wait_idle || return 1
        launchctl bootout "system/$ug_tools_daemon_label" >/dev/null 2>&1 || { printf 'cannot unload LaunchDaemon %s\n' "$ug_tools_daemon_label" >&2; return 1; }
        ug_tools_daemon_print >/dev/null || rc=$?
      fi
      # launchctl returns 113 for a missing service. A read failure is not proof of removal.
      if (( rc != 113 )); then
        printf 'cannot confirm LaunchDaemon %s is unloaded; keeping its runtime\n' "$ug_tools_daemon_label" >&2
        return 1
      fi
      if [[ -e $p || -L $p ]]; then
        [[ -f $p && ! -L $p ]] || { printf '%s is not a plain file\n' "$(ug_tools_daemon_logical)" >&2; return 1; }
        if (( ${ug_sync_explicit_undo:-0} == 0 )); then
          rendered=$(ug_tools_render_daemon) || return 1
          [[ $(<"$p") == "$rendered" ]] || return 0
        fi
        rm -f -- "$p" || return 1
      fi ;;
    *) return 1 ;;
  esac
  return 0
}

ug_tools_plan_refusals() {
  local kind logical p meta mode wishfile wishowner
  ug_tools_launch_parent_ok || ug_refuse 77 "parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write"
  for kind in "${ug_tools_kept_kinds[@]}"; do
    logical=$(ug_tools_item_value "$kind"); p=$(ug_tools_item_path "$kind")
    [[ -e $p || -L $p ]] || continue
    if (( ${ug_record_present:-0} )) && ug_record_has "$kind $logical"; then
      case $kind in
        toolswish) ug_sync_dir_is "$p" "$cfg_owner" 755 || ug_refuse 77 "$logical exists but does not hold what ug-setup wrote" ;;
        *) ug_sync_dir_is "$p" "$ug_trusted_owner" 755 || ug_refuse 77 "$logical exists but does not hold what ug-setup wrote" ;;
      esac
    else
      ug_refuse 77 "$logical already exists and the record does not name it"
    fi
  done
  wishfile=$(ug_tools_wish_file_path)
  if [[ -L $wishfile ]]; then
    ug_refuse 77 "wish file $(ug_tools_wish_logical)/tools.json is a link"
  elif [[ -e $wishfile ]]; then
    [[ -f $wishfile ]] || ug_refuse 77 "wish file $(ug_tools_wish_logical)/tools.json is not a plain file"
    if [[ -f $wishfile && ! -L $wishfile ]]; then
      wishowner=$(ug_owner_of "$wishfile" 2>/dev/null) || wishowner=''
      [[ ${wishowner%%:*} == "$cfg_owner" ]] || ug_refuse 77 "wish file $(ug_tools_wish_logical)/tools.json is not owned by $cfg_owner"
    fi
  fi
  logical=$(ug_tools_daemon_logical); p=$(ug_tools_daemon_path)
  if [[ -e $p || -L $p ]]; then
    if (( ${ug_record_present:-0} )) && ug_record_has "toolsdaemon $logical"; then
      if [[ ! -f $p || -L $p ]]; then
        ug_refuse 77 "$logical is not a plain file"
      else
        meta=$(ug_owner_of "$p") || meta=''
        case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) ug_refuse 77 "$logical has an unexpected owner" ;; esac
        mode=$(ug_mode_of "$p") || mode=''
        [[ $mode =~ ^[0-7]+$ ]] && (( (8#$mode & 022) == 0 )) || ug_refuse 77 "$logical can be written by group or others"
      fi
    else
      ug_refuse 77 "$logical already exists and the record does not name it"
    fi
  fi
  if ! (( ${ug_record_present:-0} )) || ! ug_record_has "toolsdaemon $logical"; then
    if launchctl print "system/$ug_tools_daemon_label" >/dev/null 2>&1; then
      ug_refuse 77 "LaunchDaemon $ug_tools_daemon_label is loaded and the record does not name it"
    fi
  fi
  return 0
}

ug_tools_stage_install_steps() {
  local kind value line
  for kind in stagegroup stageuser; do
    value=$(ug_item_value "$kind") || return 1
    line="$kind $value"
    case $kind in stagegroup) ug_step_name=stage-group ;; stageuser) ug_step_name=stage-user ;; esac
    if ug_record_has "$line"; then
      ug_item_exists "$kind" "$value" || { printf 'staging account %s is missing after the record named it\n' "$ug_stage_name" >&2; return 1; }
      continue
    fi
    ug_record_add "$line" || return 1
    if ! ug_item_exists "$kind" "$value"; then case " ${ug_made[*]} " in *" $kind $value "*) ;; *) ug_made+=("$kind $value") ;; esac; fi
    ug_item_make "$kind" "$value" || return 1
  done
  return 0
}

ug_tools_proof() {
  local kind ok bad=0
  ok=1
  for kind in "${ug_tools_kept_kinds[@]}"; do ug_tools_item_check "$kind" "$(ug_tools_item_value "$kind")" || ok=0; done
  if (( ok )); then ug_proof "tools dirs" "wish owner 755, tools and logs root 755" "ok" PASS
  else ug_proof "tools dirs" "wish owner 755, tools and logs root 755" "missing or wrong" FAIL; bad=1; fi
  ok=1; ug_tools_item_check toolsdaemon "$(ug_tools_daemon_logical)" || ok=0
  if (( ok )); then ug_proof "tools daemon" "$ug_tools_daemon_label loaded in system every 30 s with --root $cfg_folder" "loaded" PASS
  else ug_proof "tools daemon" "$ug_tools_daemon_label loaded in system every 30 s with --root $cfg_folder" "not loaded" FAIL; bad=1; fi
  return "$bad"
}
