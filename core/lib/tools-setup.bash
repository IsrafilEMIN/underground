# shellcheck shell=bash
ug_tools_commands=(ug-tools ug-recover ug-install-tool)
ug_tools_libs=(base.bash files.rb paths.rb snapshot.rb sync.rb schema.rb process.rb result.rb tools.rb tools-service.rb recovery.rb install-tool.bash)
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

ug_tools_item_value() { ug_item_value "$1"; }
ug_tools_item_path() { ug_item_path "$1"; }

ug_tools_render_daemon() {
  local tpl=$ug_core_src/lib/launchd/underground.tools.plist bin root log
  bin=$(ug_launchd_xml_escape "$cfg_folder/bin")
  root=$(ug_launchd_xml_escape "$cfg_folder")
  log=$(ug_launchd_xml_escape "$(ug_tools_logs_logical)/ug-tools.log")
  ug_launchd_render "$tpl" BIN="$bin" ROOT="$root" LOG="$log"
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
  ug_launchd_identity_check "$out" --label "$ug_tools_daemon_label" --type LaunchDaemon --domain system --path "$daemon" --program "$program" --root --strict --exact -- "$program" --root "$root"
}
ug_tools_daemon_wait_idle() {
  ug_launchd_wait_idle ug_tools_daemon_print "${ug_tools_idle_wait:-180}" ug_tools_daemon_loaded_expected 0 LaunchDaemon "$ug_tools_daemon_label"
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
  local p rendered out
  p=$(ug_tools_daemon_path)
  ug_tools_launch_parent_ok || { printf 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write\n' >&2; return 1; }
  ug_launchd_render_checked rendered ug-tools-daemon 'the LaunchDaemon plist is not valid' ug_tools_render_daemon || return 1
  if ! ug_launchd_unload system "$ug_tools_daemon_label" ug_tools_daemon_print ug_tools_daemon_loaded_expected ug_tools_daemon_wait_idle \
    "LaunchDaemon $ug_tools_daemon_label is already loaded and does not match this installation; not booting it out" \
    "cannot unload LaunchDaemon $ug_tools_daemon_label" "LaunchDaemon $ug_tools_daemon_label is still loaded" '' "$rendered"; then
    rm -f -- "$rendered"; return 1
  fi
  if ! ug_launchd_write_plist "$rendered" "$p" "$ug_trusted_owner:wheel" underground.tools; then
    rm -f -- "$rendered"; return 1
  fi
  rm -f -- "$rendered"
  ug_sync_created_files+=("$p")
  launchctl enable "system/$ug_tools_daemon_label" >/dev/null 2>&1 || true
  ug_launchd_bootstrap system "$p" "$ug_tools_daemon_label" "${ug_sync_bootstrap_tries:-5}" ug_firewall_start_check '' || return 1
  out=$(ug_tools_daemon_print 2>/dev/null) || { printf 'LaunchDaemon %s is not loaded after bootstrap\n' "$ug_tools_daemon_label" >&2; return 1; }
  [[ -f $p && ! -L $p ]] || { printf 'LaunchDaemon %s plist is missing or unsafe after bootstrap\n' "$ug_tools_daemon_label" >&2; return 1; }
  ug_tools_daemon_loaded_expected "$out" || { printf 'LaunchDaemon %s loaded identity or arguments do not match after bootstrap\n' "$ug_tools_daemon_label" >&2; return 1; }
  return 0
}

ug_tools_daemon_check() {
  local p out
  p=$(ug_tools_daemon_path)
  ug_sync_file_is "$p" "$ug_trusted_owner" 644 || return 1
  out=$(ug_tools_daemon_print) || return 1
  ug_tools_daemon_loaded_expected "$out"
}
ug_tools_daemon_undo() {
  local p=${1:-} out rendered rc=0
  p=$(ug_tools_daemon_path)
  if (( ${ug_sync_explicit_undo:-0} == 0 )) && ! ug_sync_file_created "$p"; then return 0; fi
  out=$(ug_tools_daemon_print) || rc=$?
  if (( rc == 0 )); then
    if ! ug_tools_daemon_loaded_expected "$out"; then
      printf 'LaunchDaemon %s is already loaded and does not match this installation; not booting it out\n' "$ug_tools_daemon_label" >&2; return 1
    fi
    ug_launchd_unload system "$ug_tools_daemon_label" ug_tools_daemon_print '' ug_tools_daemon_wait_idle '' \
      "cannot unload LaunchDaemon $ug_tools_daemon_label" "cannot confirm LaunchDaemon $ug_tools_daemon_label is unloaded; keeping its runtime" 113 || return 1
    rc=113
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
  fi
}
ug_tools_item_make() { ug_item_make "$1" "$2"; }
ug_tools_item_check() { ug_item_check "$1" "$2"; }
ug_tools_item_undo() { ug_item_undo "$1" "$2"; }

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
