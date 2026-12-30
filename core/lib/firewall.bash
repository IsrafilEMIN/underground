# shellcheck shell=bash
ug_anchor=com.apple/opt-underground
ug_live_anchor=com.apple/underground
ug_pf_port=8378
ug_live_ports='22 8377 443'
ug_prod_anchor=com.apple/opt-underground-prod
ug_prod_tcp_ports='22 443'
ug_prod_udp_ports='8377'
ug_prod_ports='22 8377 443'
ug_prod_rule_services='tcp:22 udp:8377 tcp:443'
ug_prod_conf_name=pf-production.conf
ug_prod_loader_name=pf-load-production
ug_fw_loader_label=underground.firewall
ug_fw_prod_daemon_label=underground.firewall-production
ug_fw_loader_logical() { printf '%s/pf-load\n' "$cfg_folder"; }
ug_fw_loader_path() { ug_path "$(ug_fw_loader_logical)"; }
ug_fw_prod_loader_logical() { printf '%s/%s\n' "$cfg_folder" "$ug_prod_loader_name"; }
ug_fw_prod_loader_path() { ug_path "$(ug_fw_prod_loader_logical)"; }
ug_fw_prod_conf_logical() { printf '%s/%s\n' "$cfg_folder" "$ug_prod_conf_name"; }
ug_fw_prod_conf_path() { ug_path "$(ug_fw_prod_conf_logical)"; }
ug_fw_daemon_logical() { printf '/Library/LaunchDaemons/underground.firewall.plist\n'; }
ug_fw_daemon_path() { ug_path "$(ug_fw_daemon_logical)"; }
ug_fw_prod_daemon_logical() { printf '/Library/LaunchDaemons/underground.firewall-production.plist\n'; }
ug_fw_prod_daemon_path() { ug_path "$(ug_fw_prod_daemon_logical)"; }
ug_fw_log_logical() { printf '/var/log/underground.firewall.log\n'; }
ug_fw_prod_log_logical() { printf '/var/log/underground.firewall-production.log\n'; }
ug_fw_item_conf_logical() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then ug_fw_prod_conf_logical; else printf '%s/pf.conf\n' "$cfg_folder"; fi; }
ug_fw_item_conf_path() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then ug_fw_prod_conf_path; else ug_pf_conf_path; fi; }
ug_fw_item_anchor() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then printf '%s\n' "$ug_prod_anchor"; else printf '%s\n' "$ug_anchor"; fi; }
ug_fw_item_loader_logical() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then ug_fw_prod_loader_logical; else ug_fw_loader_logical; fi; }
ug_fw_item_loader_path() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then ug_fw_prod_loader_path; else ug_fw_loader_path; fi; }
ug_fw_item_daemon_logical() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then ug_fw_prod_daemon_logical; else ug_fw_daemon_logical; fi; }
ug_fw_item_daemon_path() { if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then ug_fw_prod_daemon_path; else ug_fw_daemon_path; fi; }
# Coexistence test policy is used while the live anchor exists, or when the
# record names the test files; otherwise account setup establishes production.
ug_firewall_policy_mode() {
  local line anchors
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    case $line in
      "pfconf $cfg_folder/$ug_prod_conf_name"|"anchor $ug_prod_anchor"|"pfloader $(ug_fw_prod_loader_logical)"|"pfdaemon $(ug_fw_prod_daemon_logical)") printf 'production\n'; return 0 ;;
    esac
  done
  for line in ${ug_record_all[@]+"${ug_record_all[@]}"}; do
    case $line in
      "pfconf $cfg_folder/pf.conf"|"anchor $ug_anchor"|"pfloader $(ug_fw_loader_logical)"|"pfdaemon $(ug_fw_daemon_logical)") printf 'coexistence\n'; return 0 ;;
    esac
  done
  anchors=$(ug_pf_anchors 2>/dev/null) || { printf 'coexistence\n'; return 0; }
  if printf '%s\n' "$anchors" | grep -qxF -- "$ug_live_anchor"; then printf 'coexistence\n'; else printf 'production\n'; fi
}
ug_firewall_rules() {
  local p=${1:-$ug_pf_port}
  cat <<EOF
pass in quick on lo0 proto udp from any to any port $p
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port $p
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port $p
block return in quick proto udp from any to any port $p
EOF
}
ug_firewall_prod_rules() {
  cat <<'EOF'
pass in quick on lo0 all
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 22
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8377
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8377
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443
block return in quick proto tcp from any to any port 22
block return in quick proto udp from any to any port 8377
block return in quick proto tcp from any to any port 443
block return in quick all
EOF
}
ug_pf_status() {
  local out
  out=$(pfctl -s info 2>/dev/null) || return 2
  case ${out%%$'\n'*} in
    'Status: Enabled'|'Status: Enabled '*) return 0 ;;
    'Status: Disabled'|'Status: Disabled '*) return 1 ;;
  esac
  return 2
}
# Without -v, pfctl lists only the top level and hides every anchor below com.apple.
ug_pf_anchors() {
  local out
  out=$(pfctl -v -s Anchors 2>/dev/null) || return 1
  printf '%s\n' "$out" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; /^$/d'
}
# pfctl can fail on an anchor that does not exist; that counts as no rules, any other failure does not.
ug_pf_anchor_rules() {
  local out all
  if out=$(pfctl -a "$1" -sr 2>/dev/null); then [[ -z $out ]] || printf '%s\n' "$out"; return 0; fi
  all=$(ug_pf_anchors) || return 1
  ! grep -qxF -- "$1" <<<"$all"
}
# pfctl prints "port = N" and adds "keep state" to each pass rule.
ug_pf_normalize() { sed 's/port = /port /g; s/[[:space:]]*$//; s/ keep state$//' | sed '/^[[:space:]]*$/d'; }
ug_pf_rules_cover() {
  printf '%s\n' "$1" | awk -v p="$2" '{ line=$0; while (match(line, /port [=]*[ ]*[0-9]+(:[0-9]+)?/)) { s=substr(line,RSTART,RLENGTH); sub(/^port [=]*[ ]*/,"",s); if (s ~ /:/) { split(s,a,":"); if (p>=a[1] && p<=a[2]) f=1 } else if (s==p) f=1; line=substr(line,RSTART+RLENGTH) } } END { exit !f }'
}
# Command substitution strips the newline that pfctl requires after the last rule.
ug_firewall_write_conf() { ug_put_file "$(ug_pf_conf_path)" 444 root:wheel "$(ug_firewall_rules)"$'\n'; }
ug_firewall_prod_conf_write() { ug_put_file "$(ug_fw_prod_conf_path)" 444 root:wheel "$(ug_firewall_prod_rules)"$'\n'; }
ug_firewall_conf_check_for() {
  local policy=$1 f meta
  f=$(ug_fw_field "$policy" conf_path)
  [[ -f $f && ! -L $f ]] || return 1
  meta=$(ug_owner_of "$f") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$f") == 444 && $(<"$f") == "$(ug_fw_field "$policy" rules)" ]]
}
ug_firewall_check_conf() { ug_firewall_conf_check_for coexistence; }
ug_firewall_prod_conf_check() { ug_firewall_conf_check_for production; }
_ug_firewall_render_loader() {
  local mode=$1 conf=$2 anchor=$3 rules_fn=$4 tpl=$ug_core_src/lib/firewall-load line
  [[ -f $tpl && ! -L $tpl ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == '@RULES@' ]]; then
      "$rules_fn"
    else
      line=${line//@ANCHOR@/$anchor}
      line=${line//@OWNER@/$ug_trusted_owner}
      line=${line//@MODE@/$mode}
      line=${line//@CONF@/$conf}
      line=${line//@TEST_ANCHOR@/$ug_anchor}
      line=${line//@LIVE_ANCHOR@/$ug_live_anchor}
      printf '%s\n' "$line"
    fi
  done <"$tpl"
}
ug_firewall_render_loader() {
  _ug_firewall_render_loader coexistence pf.conf "$ug_anchor" ug_firewall_rules
}
ug_firewall_render_prod_loader() {
  _ug_firewall_render_loader production "$ug_prod_conf_name" "$ug_prod_anchor" ug_firewall_prod_rules
}
_ug_firewall_render_daemon() {
  local label=$1 loader_logical=$2 log_logical=$3 tpl=$ug_core_src/lib/launchd/underground.firewall.plist loader root log
  loader=$(ug_launchd_xml_escape "$loader_logical")
  root=$(ug_launchd_xml_escape "$cfg_folder")
  log=$(ug_launchd_xml_escape "$log_logical")
  ug_launchd_render "$tpl" LABEL="$label" LOADER="$loader" ROOT="$root" LOG="$log"
}
ug_firewall_render_daemon() {
  _ug_firewall_render_daemon "$ug_fw_loader_label" "$(ug_fw_loader_logical)" "$(ug_fw_log_logical)"
}
ug_firewall_render_prod_daemon() {
  _ug_firewall_render_daemon "$ug_fw_prod_daemon_label" "$(ug_fw_prod_loader_logical)" "$(ug_fw_prod_log_logical)"
}
ug_firewall_launch_parent_ok() {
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
ug_fw_field() {
  local policy=$1 field=$2
  case $field in
    anchor) if [[ $policy == production ]]; then printf '%s\n' "$ug_prod_anchor"; else printf '%s\n' "$ug_anchor"; fi ;;
    conf_name) if [[ $policy == production ]]; then printf '%s\n' "$ug_prod_conf_name"; else printf 'pf.conf\n'; fi ;;
    conf_logical) if [[ $policy == production ]]; then ug_fw_prod_conf_logical; else printf '%s/pf.conf\n' "$cfg_folder"; fi ;;
    conf_path) if [[ $policy == production ]]; then ug_fw_prod_conf_path; else ug_pf_conf_path; fi ;;
    loader_logical) if [[ $policy == production ]]; then ug_fw_prod_loader_logical; else ug_fw_loader_logical; fi ;;
    loader_path) if [[ $policy == production ]]; then ug_fw_prod_loader_path; else ug_fw_loader_path; fi ;;
    daemon_logical) if [[ $policy == production ]]; then ug_fw_prod_daemon_logical; else ug_fw_daemon_logical; fi ;;
    daemon_path) if [[ $policy == production ]]; then ug_fw_prod_daemon_path; else ug_fw_daemon_path; fi ;;
    daemon_label) if [[ $policy == production ]]; then printf '%s\n' "$ug_fw_prod_daemon_label"; else printf '%s\n' "$ug_fw_loader_label"; fi ;;
    daemon_tmp) if [[ $policy == production ]]; then printf 'underground.firewall-production\n'; else printf 'underground.firewall\n'; fi ;;
    log_logical) if [[ $policy == production ]]; then ug_fw_prod_log_logical; else ug_fw_log_logical; fi ;;
    rules) if [[ $policy == production ]]; then ug_firewall_prod_rules; else ug_firewall_rules; fi ;;
    render_loader) if [[ $policy == production ]]; then printf 'ug_firewall_render_prod_loader\n'; else printf 'ug_firewall_render_loader\n'; fi ;;
    render_daemon) if [[ $policy == production ]]; then printf 'ug_firewall_render_prod_daemon\n'; else printf 'ug_firewall_render_daemon\n'; fi ;;
    *) return 1 ;;
  esac
}
ug_firewall_loader_write() {
  local content
  content=$(ug_firewall_render_loader) || return 1
  ug_put_file "$(ug_fw_loader_path)" 555 root:wheel "$content"$'\n'
}
ug_firewall_prod_loader_write() {
  local content
  content=$(ug_firewall_render_prod_loader) || return 1
  ug_put_file "$(ug_fw_prod_loader_path)" 555 root:wheel "$content"$'\n'
}
ug_firewall_daemon_write_for() {
  local policy=$1 p rendered
  p=$(ug_fw_field "$policy" daemon_path)
  ug_firewall_launch_parent_ok || { printf 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write\n' >&2; return 1; }
  ug_launchd_render_checked rendered ug-firewall-daemon 'the firewall LaunchDaemon plist is not valid' "$(ug_fw_field "$policy" render_daemon)" || return 1
  if ! ug_launchd_write_plist "$rendered" "$p" "$ug_trusted_owner:wheel" "$(ug_fw_field "$policy" daemon_tmp)"; then
    rm -f -- "$rendered"; return 1
  fi
  rm -f -- "$rendered"
}
ug_firewall_daemon_write() { ug_firewall_daemon_write_for coexistence; }
ug_firewall_prod_daemon_write() { ug_firewall_daemon_write_for production; }
ug_firewall_loader_check_for() {
  local policy=$1 p rendered meta
  p=$(ug_fw_field "$policy" loader_path)
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$p") == 555 ]] || return 1
  rendered=$("$(ug_fw_field "$policy" render_loader)") || return 1
  [[ $(<"$p") == "$rendered" ]]
}
ug_firewall_loader_check() { ug_firewall_loader_check_for coexistence; }
ug_firewall_prod_loader_check() { ug_firewall_loader_check_for production; }
ug_firewall_daemon_check_for() {
  local policy=$1 p rendered meta
  p=$(ug_fw_field "$policy" daemon_path)
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$p") == 644 ]] || return 1
  rendered=$("$(ug_fw_field "$policy" render_daemon)") || return 1
  [[ $(<"$p") == "$rendered" ]] || return 1
  ug_firewall_launch_parent_ok
}
ug_firewall_daemon_check() { ug_firewall_daemon_check_for coexistence; }
ug_firewall_prod_daemon_check() { ug_firewall_daemon_check_for production; }
ug_firewall_daemon_print() { launchctl print "system/$ug_fw_loader_label" 2>/dev/null; }
ug_firewall_daemon_loaded() { ug_firewall_daemon_print >/dev/null; }
ug_firewall_prod_daemon_print() { launchctl print "system/$ug_fw_prod_daemon_label" 2>/dev/null; }
ug_firewall_prod_daemon_loaded() { ug_firewall_prod_daemon_print >/dev/null; }
ug_firewall_system_daemon_boot_state() {
  local label=$1 out
  out=$(launchctl print-disabled system 2>/dev/null) || return 2
  printf '%s\n' "$out" | awk -v want="\"$label\"" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    { lines[NR] = $0 }
    END {
      seen = 0
      for (i = 1; i <= NR; i++) if (trim(lines[i]) ~ /^disabled services = \{/) { seen = 1; break }
      if (!seen) exit 2
      for (i = 1; i <= NR; i++) {
        line = trim(lines[i])
        if (index(line, want) == 1) {
          rest = substr(line, length(want) + 1)
          if (rest !~ /^[[:space:]]*=>[[:space:]]*[^[:space:];]+/) exit 2
          sub(/^[[:space:]]*=>[[:space:]]*/, "", rest)
          sub(/[[:space:];].*$/, "", rest)
          if (rest == "enabled" || rest == "false") exit 0
          exit 1
        }
      }
      exit 0
    }
  '
}
ug_firewall_system_daemon_boot_check() {
  local label=$1 state=0
  ug_firewall_system_daemon_boot_state "$label" || state=$?
  case $state in
    0) return 0 ;;
    1) printf 'LaunchDaemon %s is disabled in the system domain; enable it explicitly before activating the firewall\n' "$label" ;;
    *) printf 'cannot verify system LaunchDaemon enablement for %s\n' "$label" ;;
  esac
  return 1
}
ug_firewall_loaded_check_for() {
  local policy=$1 out daemon loader label
  label=$(ug_fw_field "$policy" daemon_label)
  out=$(launchctl print "system/$label" 2>/dev/null) || return 1
  [[ -n $out ]] || return 1
  daemon=$(ug_fw_field "$policy" daemon_logical)
  loader=$(ug_fw_field "$policy" loader_logical)
  ug_launchd_identity_check "$out" --contains --path "$daemon" --program "$loader" -- "$loader" --root "${cfg_folder:-}"
}
ug_firewall_loaded_check() { ug_firewall_loaded_check_for coexistence; }
ug_firewall_prod_loaded_check() { ug_firewall_loaded_check_for production; }
ug_firewall_run_state_for() {
  local policy=$1 label out rs
  label=$(ug_fw_field "$policy" daemon_label)
  out=$(launchctl print "system/$label" 2>/dev/null) || return 1
  rs=$(ug_launchd_job_state "$out") || return 1
  printf '%s\n' "${rs%|*}"
}
ug_firewall_run_state() { ug_firewall_run_state_for coexistence; }
ug_firewall_prod_run_state() { ug_firewall_run_state_for production; }
ug_firewall_launchctl_unsupported() {
  printf '%s\n' "${1:-}" | grep -qiE 'unrecognized subcommand|unknown subcommand|usage:'
}
ug_firewall_activate_for() {
  local policy=$1 label loader_refuse daemon_refuse verify_refuse p out rc=0 rs state rest runs code before=0 tries=30 i
  if [[ ${ug_os:-unknown} != Darwin ]]; then
    printf 'firewall activation is unsupported on %s; account setup needs macOS launchd\n' "${ug_os:-unknown}" >&2
    return "$ug_exit_unsafe"
  fi
  if ! command -v launchctl >/dev/null 2>&1; then
    printf 'firewall activation is unsupported without launchctl\n' >&2
    return "$ug_exit_unsafe"
  fi
  label=$(ug_fw_field "$policy" daemon_label)
  loader_refuse='the protected firewall loader does not match; activation refused'
  daemon_refuse='the firewall LaunchDaemon does not match the protected plist; activation refused'
  verify_refuse='the firewall anchor does not verify after activation; exposure is not established'
  if [[ $policy == production ]]; then
    loader_refuse='the production firewall loader does not match; activation refused'
    daemon_refuse='the production firewall LaunchDaemon does not match the protected plist; activation refused'
    verify_refuse='the production firewall anchor does not verify after activation; exposure is not established'
    if ! ug_firewall_conf_check_for production; then
      printf 'the production firewall configuration does not match; activation refused\n' >&2
      return "$ug_exit_unsafe"
    fi
  fi
  if ! ug_firewall_loader_check_for "$policy"; then
    printf '%s\n' "$loader_refuse" >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_daemon_check_for "$policy"; then
    printf '%s\n' "$daemon_refuse" >&2
    return "$ug_exit_unsafe"
  fi
  if [[ $policy == production ]]; then
    if ! ug_firewall_prod_coexist_check; then return "$ug_exit_unsafe"; fi
  fi
  if ! ug_firewall_system_daemon_boot_check "$label" >&2; then
    return "$ug_exit_unsafe"
  fi
  p=$(ug_fw_field "$policy" daemon_path)
  if launchctl print "system/$label" >/dev/null 2>&1; then
    if ! ug_firewall_loaded_check_for "$policy"; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$label" >&2
      return "$ug_exit_unsafe"
    fi
  else
    rc=0
    out=$(launchctl bootstrap system "$p" 2>&1) || rc=$?
    if (( rc != 0 )); then
      if (( rc == 64 )) || ug_firewall_launchctl_unsupported "$out"; then
        printf 'launchctl bootstrap for %s is unsupported: %s\n' "$label" "${out//$'\n'/ }" >&2
      else
        printf 'launchctl bootstrap of %s failed: %s\n' "$label" "${out//$'\n'/ }" >&2
      fi
      return "$ug_exit_unsafe"
    fi
    if ! launchctl print "system/$label" >/dev/null 2>&1; then
      printf 'LaunchDaemon %s is not loaded after bootstrap\n' "$label" >&2
      return "$ug_exit_unsafe"
    fi
    if ! ug_firewall_loaded_check_for "$policy"; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$label" >&2
      return "$ug_exit_unsafe"
    fi
  fi
  if ! rs=$(ug_firewall_run_state_for "$policy"); then
    printf 'cannot read the firewall loader run state; exposure is not established\n' >&2
    return "$ug_exit_unsafe"
  fi
  state=${rs%%|*}; rest=${rs#*|}; runs=${rest%%|*}; code=${rest#*|}
  before=${runs:-0}
  [[ $before =~ ^[0-9]+$ ]] || before=0
  rc=0
  out=$(launchctl kickstart -k "system/$label" 2>&1) || rc=$?
  if (( rc != 0 )); then
    if (( rc == 64 )) || ug_firewall_launchctl_unsupported "$out"; then
      printf 'launchctl kickstart for %s is unsupported: %s\n' "$label" "${out//$'\n'/ }" >&2
    else
      printf 'launchctl kickstart of %s failed: %s\n' "$label" "${out//$'\n'/ }" >&2
    fi
    return "$ug_exit_unsafe"
  fi
  [[ ${ug_fw_verify_tries:-30} =~ ^[0-9]+$ ]] && tries=${ug_fw_verify_tries:-30}
  for (( i = 0; i < tries; i++ )); do
    if ug_firewall_loaded_check_for "$policy" && rs=$(ug_firewall_run_state_for "$policy"); then
      state=${rs%%|*}; rest=${rs#*|}; runs=${rest%%|*}; code=${rest#*|}
      if [[ -n $state && $state != running && -n $runs && -n $code ]]; then
        if [[ $code != 0 ]]; then
          printf 'the firewall loader run exited %s; exposure is not established\n' "$code" >&2
          return "$ug_exit_unsafe"
        fi
        if [[ $runs =~ ^[0-9]+$ ]] && (( runs > before )); then
          if ug_firewall_verify_rules_for "$policy"; then return 0; fi
          printf '%s\n' "$verify_refuse" >&2
          return "$ug_exit_unsafe"
        fi
      fi
    fi
    sleep 1
  done
  printf 'the firewall loader did not report a successful run\n' >&2
  return "$ug_exit_unsafe"
}
ug_firewall_activate() {
  if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then
    ug_firewall_activate_for production
    return $?
  fi
  ug_firewall_activate_for coexistence
}
ug_firewall_prod_activate() { ug_firewall_activate_for production; }
ug_firewall_loader_undo() { ug_rm_exact "$(ug_fw_loader_path)" || return 1; }
ug_firewall_prod_loader_undo() { ug_rm_exact "$(ug_fw_prod_loader_path)" || return 1; }
ug_firewall_daemon_undo_for() {
  local policy=$1 label
  label=$(ug_fw_field "$policy" daemon_label)
  if launchctl print "system/$label" >/dev/null 2>&1; then
    if ! ug_firewall_loaded_check_for "$policy"; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$label" >&2
      return 1
    fi
    if ! launchctl bootout "system/$label" >/dev/null 2>&1; then
      printf 'cannot unload LaunchDaemon %s\n' "$label" >&2
      return 1
    fi
    if launchctl print "system/$label" >/dev/null 2>&1; then
      printf 'LaunchDaemon %s is still loaded after bootout\n' "$label" >&2
      return 1
    fi
  fi
  ug_rm_exact "$(ug_fw_field "$policy" daemon_path)" || return 1
}
ug_firewall_daemon_undo() { ug_firewall_daemon_undo_for coexistence; }
ug_firewall_prod_daemon_undo() { ug_firewall_daemon_undo_for production; }
ug_firewall_verify_rules_for() {
  local policy=$1 anchor got expected line opening=0 total=0 expected_pass=0 got_count expected_count
  anchor=$(ug_fw_field "$policy" anchor)
  got=$(ug_pf_anchor_rules "$anchor") || { printf 'rule state unreadable for %s\n' "$anchor" >&2; return 1; }
  expected=$(ug_fw_field "$policy" rules | ug_pf_normalize) || return 1
  got=$(printf '%s\n' "$got" | ug_pf_normalize) || return 1
  if [[ $got == "$expected" ]]; then return 0; fi
  if [[ $policy == coexistence ]]; then
    printf 'firewall rules differ for %s\n' "$anchor" >&2
    return 1
  fi
  expected_pass=$(printf '%s\n' "$expected" | grep -c '^pass ' || true)
  while IFS= read -r line; do
    case $line in
      'pass '*)
        total=$((total + 1))
        if ! grep -qxF -- "$line" <<<"$expected"; then
          opening=1
        else
          got_count=$(grep -cxF -- "$line" <<<"$got") || got_count=0
          expected_count=$(grep -cxF -- "$line" <<<"$expected") || expected_count=0
          if (( got_count > expected_count )); then opening=1; fi
        fi
        ;;
    esac
  done <<<"$got"
  if (( total > expected_pass )); then opening=1; fi
  if (( opening )); then
    printf 'production firewall rules differ for %s; opening not allowed\n' "$anchor" >&2
  else
    printf 'production firewall rules differ for %s\n' "$anchor" >&2
  fi
  return 1
}
ug_firewall_verify() { ug_firewall_verify_rules_for coexistence; }
ug_firewall_prod_verify_rules() { ug_firewall_verify_rules_for production; }
ug_firewall_start_check_for() {
  local policy=$1 status=0 reason='' boot_error='' label
  label=$(ug_fw_field "$policy" daemon_label)
  ug_pf_status || status=$?
  if [[ $policy == production ]]; then
    if ! ug_firewall_conf_check_for production || ! ug_firewall_loader_check_for production || ! ug_firewall_daemon_check_for production || ! ug_firewall_loaded_check_for production; then
      printf 'ug-setup: policy lost after restart; restore loader then retest\n' >&2
      return 77
    fi
  else
    if ! ug_firewall_loader_check_for coexistence || ! ug_firewall_daemon_check_for coexistence || ! ug_firewall_loaded_check_for coexistence; then
      printf 'ug-setup: policy lost after restart; restore loader then retest\n' >&2
      return 77
    fi
  fi
  if ! boot_error=$(ug_firewall_system_daemon_boot_check "$label"); then
    printf 'ug-setup: %s; restore firewall before exposure\n' "$boot_error" >&2
    return 77
  fi
  case $status in
    0)
      if ! ug_pf_anchors >/dev/null; then reason='rule state unreadable'
      elif [[ $policy == production ]] && ! ug_firewall_prod_coexist_check >/dev/null 2>&1; then reason='production firewall anchor conflict'
      elif ug_firewall_verify_rules_for "$policy"; then return 0
      else
        if [[ $policy == production ]]; then reason="cannot verify $ug_prod_anchor"; else reason="cannot verify $ug_anchor"; fi
      fi ;;
    1) reason='pf is disabled' ;;
    *) reason='cannot read pf status' ;;
  esac
  printf 'ug-setup: %s; restore firewall before exposure\n' "$reason" >&2
  return 77
}
ug_firewall_start_check() {
  if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then
    ug_firewall_start_check_for production
    return $?
  fi
  ug_firewall_start_check_for coexistence
}
ug_firewall_prod_start_check() { ug_firewall_start_check_for production; }
ug_firewall_make_for() {
  local policy=$1 status=0 err anchor conf
  anchor=$(ug_fw_field "$policy" anchor)
  conf=$(ug_fw_field "$policy" conf_path)
  ug_pf_status || status=$?
  if (( status == 1 )); then printf 'pf is disabled; the firewall is off, so nothing is loaded\n' >&2; return 2; fi
  (( status == 0 )) || { printf 'cannot read the pf status\n' >&2; return 1; }
  if [[ $policy == production ]]; then
    if ! ug_firewall_prod_coexist_check; then return 1; fi
  fi
  if ! err=$(pfctl -q -a "$anchor" -f "$conf" 2>&1); then printf 'pfctl cannot load %s: %s\n' "$conf" "${err//$'\n'/ }" >&2; return 1; fi
  ug_firewall_verify_rules_for "$policy" || return 1
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s loaded; protected loader %s restores it at boot\n' "$anchor" "$(ug_fw_field "$policy" loader_logical)"
}
ug_firewall_make() { ug_firewall_make_for coexistence; }
ug_firewall_prod_make() { ug_firewall_make_for production; }
ug_firewall_conf_undo() { ug_rm_exact "$(ug_pf_conf_path)" || return 1; }
ug_firewall_prod_conf_undo() { ug_rm_exact "$(ug_fw_prod_conf_path)" || return 1; }
ug_firewall_clear_for() {
  local policy=$1 anchor rules status=0 empty
  anchor=$(ug_fw_field "$policy" anchor)
  rules=$(ug_pf_anchor_rules "$anchor") || { printf 'cannot read anchor %s\n' "$anchor" >&2; return 1; }
  rules=$(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d')
  if [[ -z $rules ]]; then [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s has no rules\n' "$anchor"; return 0; fi
  ug_pf_status || status=$?
  if (( status == 1 )); then [[ ${ug_prove:-0} == 1 ]] || printf 'pf is disabled; anchor %s still shows: %s\n' "$anchor" "${rules//$'\n'/; }"; return 0; fi
  (( status == 0 )) || { printf 'cannot read the pf status\n' >&2; return 1; }
  empty=$(mktemp "${TMPDIR:-/tmp}/ug-pf-empty.XXXXXX") || return 1
  : >"$empty"
  if ! pfctl -q -a "$anchor" -f "$empty" 2>/dev/null; then rm -f -- "$empty"; printf 'pfctl cannot clear anchor %s\n' "$anchor" >&2; return 1; fi
  rm -f -- "$empty"
  rules=$(ug_pf_anchor_rules "$anchor") || { printf 'cannot read anchor %s\n' "$anchor" >&2; return 1; }
  if [[ -n $(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d') ]]; then printf 'anchor %s still holds rules after clearing\n' "$anchor" >&2; return 1; fi
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s cleared\n' "$anchor"
}
ug_firewall_clear() { ug_firewall_clear_for coexistence; }
ug_firewall_prod_clear() { ug_firewall_clear_for production; }
ug_firewall_prod_coexist_check() {
  local anchors p found=0
  anchors=$(ug_pf_anchors) || { printf 'cannot read pf anchors\n' >&2; return 1; }
  if grep -qxF -- "$ug_live_anchor" <<<"$anchors"; then
    printf 'live anchor %s is present\n' "$ug_live_anchor" >&2
    found=1
  fi
  if grep -qxF -- "$ug_anchor" <<<"$anchors"; then
    printf 'coexistence test anchor %s is present\n' "$ug_anchor" >&2
    found=1
  fi
  (( found == 0 )) || return 1
  for p in $ug_prod_ports; do
    if [[ $p == "$ug_pf_port" ]]; then
      printf 'production ports include test port %s\n' "$ug_pf_port" >&2
      return 1
    fi
  done
  return 0
}
