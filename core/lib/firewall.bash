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
ug_firewall_check_conf() {
  local f; f=$(ug_pf_conf_path)
  [[ -f $f && ! -L $f && $(ug_mode_of "$f") == 444 && $(<"$f") == "$(ug_firewall_rules)" ]]
}
ug_firewall_xml_escape() {
  local s=$1
  s=${s//&/&amp;}
  s=${s//</&lt;}
  s=${s//>/&gt;}
  printf '%s' "$s"
}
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
  local label=$1 loader_logical=$2 log_logical=$3 tpl=$ug_core_src/lib/launchd/underground.firewall.plist line loader root log
  [[ -f $tpl && ! -L $tpl ]] || return 1
  loader=$(ug_firewall_xml_escape "$loader_logical")
  root=$(ug_firewall_xml_escape "$cfg_folder")
  log=$(ug_firewall_xml_escape "$log_logical")
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line//@LABEL@/$label}
    line=${line//@LOADER@/$loader}
    line=${line//@ROOT@/$root}
    line=${line//@LOG@/$log}
    printf '%s\n' "$line"
  done <"$tpl"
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
ug_firewall_loader_write() {
  local content
  content=$(ug_firewall_render_loader) || return 1
  ug_put_file "$(ug_fw_loader_path)" 555 root:wheel "$content"$'\n'
}
ug_firewall_daemon_write() {
  local p parent rendered tmp
  p=$(ug_fw_daemon_path); parent=${p%/*}
  ug_firewall_launch_parent_ok || { printf 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write\n' >&2; return 1; }
  rendered=$(mktemp "${ug_root_work:-${TMPDIR:-/tmp}}/ug-firewall-daemon.XXXXXX") || return 1
  if ! ug_firewall_render_daemon >"$rendered"; then rm -f -- "$rendered"; return 1; fi
  if [[ -x /usr/bin/plutil ]] && ! /usr/bin/plutil -lint "$rendered" >/dev/null 2>&1; then
    printf 'the firewall LaunchDaemon plist is not valid\n' >&2; rm -f -- "$rendered"; return 1
  fi
  tmp=$(mktemp "$parent/.underground.firewall.XXXXXX") || { rm -f -- "$rendered"; return 1; }
  if ! cp -- "$rendered" "$tmp" || ! chmod 644 "$tmp" || ! chown "$ug_trusted_owner:wheel" "$tmp" || ! mv -f -- "$tmp" "$p"; then
    rm -f -- "$tmp" "$rendered"; return 1
  fi
  rm -f -- "$rendered"
  return 0
}
ug_firewall_loader_check() {
  local p rendered meta
  rendered=$(ug_firewall_render_loader) || return 1
  p=$(ug_fw_loader_path)
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$p") == 555 ]] || return 1
  [[ $(<"$p") == "$rendered" ]]
}
ug_firewall_daemon_check() {
  local p rendered meta
  rendered=$(ug_firewall_render_daemon) || return 1
  p=$(ug_fw_daemon_path)
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$p") == 644 ]] || return 1
  [[ $(<"$p") == "$rendered" ]] || return 1
  ug_firewall_launch_parent_ok
}
ug_firewall_daemon_print() { launchctl print "system/$ug_fw_loader_label" 2>/dev/null; }
ug_firewall_daemon_loaded() { ug_firewall_daemon_print >/dev/null; }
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
ug_firewall_loaded_check() {
  local out daemon loader
  out=$(ug_firewall_daemon_print) || return 1
  [[ -n $out ]] || return 1
  daemon=$(ug_fw_daemon_logical)
  loader=$(ug_fw_loader_logical)
  printf '%s\n' "$out" | awk -v daemon="$daemon" -v loader="$loader" -v cfg="${cfg_folder:-}" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (line == "path = " daemon) has_path = 1
      if (line == "program = " loader) has_prog = 1
      if (line == "arguments = {") { in_args = 1; next }
      if (in_args) {
        if (line == "}") { in_args = 0; next }
        if (line == loader) arg_loader = 1
        if (line == "--root") arg_root = 1
        if (cfg != "" && line == cfg) arg_cfg = 1
      }
    }
    END { exit !(has_path && has_prog && arg_loader && arg_root && arg_cfg) }
  '
}
ug_firewall_run_state() {
  local out
  out=$(ug_firewall_daemon_print) || return 1
  printf '%s\n' "$out" | awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (state == "" && substr(line, 1, 8) == "state = ") state = substr(line, 9)
      if (runs == "" && substr(line, 1, 7) == "runs = " && substr(line, 8) ~ /^[0-9]+$/) runs = substr(line, 8)
      if (code == "" && substr(line, 1, 17) == "last exit code = " && substr(line, 18) ~ /^-?[0-9]+$/) code = substr(line, 18)
      if (code == "" && substr(line, 1, 19) == "last exit status = " && substr(line, 20) ~ /^-?[0-9]+$/) code = substr(line, 20)
    }
    END { printf "%s|%s|%s\n", state, runs, code }
  '
}
ug_firewall_launchctl_unsupported() {
  printf '%s\n' "${1:-}" | grep -qiE 'unrecognized subcommand|unknown subcommand|usage:'
}
ug_firewall_activate() {
  if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then
    ug_firewall_prod_activate
    return $?
  fi
  local p out rc=0 rs state rest runs code before=0 tries=30 i
  if [[ ${ug_os:-unknown} != Darwin ]]; then
    printf 'firewall activation is unsupported on %s; account setup needs macOS launchd\n' "${ug_os:-unknown}" >&2
    return "$ug_exit_unsafe"
  fi
  if ! command -v launchctl >/dev/null 2>&1; then
    printf 'firewall activation is unsupported without launchctl\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_loader_check; then
    printf 'the protected firewall loader does not match; activation refused\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_daemon_check; then
    printf 'the firewall LaunchDaemon does not match the protected plist; activation refused\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_system_daemon_boot_check "$ug_fw_loader_label" >&2; then
    return "$ug_exit_unsafe"
  fi
  p=$(ug_fw_daemon_path)
  if ug_firewall_daemon_loaded; then
    if ! ug_firewall_loaded_check; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$ug_fw_loader_label" >&2
      return "$ug_exit_unsafe"
    fi
  else
    rc=0
    out=$(launchctl bootstrap system "$p" 2>&1) || rc=$?
    if (( rc != 0 )); then
      if (( rc == 64 )) || ug_firewall_launchctl_unsupported "$out"; then
        printf 'launchctl bootstrap for %s is unsupported: %s\n' "$ug_fw_loader_label" "${out//$'\n'/ }" >&2
      else
        printf 'launchctl bootstrap of %s failed: %s\n' "$ug_fw_loader_label" "${out//$'\n'/ }" >&2
      fi
      return "$ug_exit_unsafe"
    fi
    if ! ug_firewall_daemon_loaded; then
      printf 'LaunchDaemon %s is not loaded after bootstrap\n' "$ug_fw_loader_label" >&2
      return "$ug_exit_unsafe"
    fi
    if ! ug_firewall_loaded_check; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$ug_fw_loader_label" >&2
      return "$ug_exit_unsafe"
    fi
  fi
  if ! rs=$(ug_firewall_run_state); then
    printf 'cannot read the firewall loader run state; exposure is not established\n' >&2
    return "$ug_exit_unsafe"
  fi
  state=${rs%%|*}; rest=${rs#*|}; runs=${rest%%|*}; code=${rest#*|}
  before=${runs:-0}
  [[ $before =~ ^[0-9]+$ ]] || before=0
  rc=0
  out=$(launchctl kickstart -k "system/$ug_fw_loader_label" 2>&1) || rc=$?
  if (( rc != 0 )); then
    if (( rc == 64 )) || ug_firewall_launchctl_unsupported "$out"; then
      printf 'launchctl kickstart for %s is unsupported: %s\n' "$ug_fw_loader_label" "${out//$'\n'/ }" >&2
    else
      printf 'launchctl kickstart of %s failed: %s\n' "$ug_fw_loader_label" "${out//$'\n'/ }" >&2
    fi
    return "$ug_exit_unsafe"
  fi
  [[ ${ug_fw_verify_tries:-30} =~ ^[0-9]+$ ]] && tries=${ug_fw_verify_tries:-30}
  for (( i = 0; i < tries; i++ )); do
    if ug_firewall_loaded_check && rs=$(ug_firewall_run_state); then
      state=${rs%%|*}; rest=${rs#*|}; runs=${rest%%|*}; code=${rest#*|}
      if [[ -n $state && $state != running && -n $runs && -n $code ]]; then
        if [[ $code != 0 ]]; then
          printf 'the firewall loader run exited %s; exposure is not established\n' "$code" >&2
          return "$ug_exit_unsafe"
        fi
        if [[ $runs =~ ^[0-9]+$ ]] && (( runs > before )); then
          if ug_firewall_verify; then return 0; fi
          printf 'the firewall anchor does not verify after activation; exposure is not established\n' >&2
          return "$ug_exit_unsafe"
        fi
      fi
    fi
    sleep 1
  done
  printf 'the firewall loader did not report a successful run\n' >&2
  return "$ug_exit_unsafe"
}
ug_firewall_loader_undo() { ug_rm_exact "$(ug_fw_loader_path)" || return 1; }
ug_firewall_daemon_undo() {
  if ug_firewall_daemon_loaded; then
    if ! ug_firewall_loaded_check; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$ug_fw_loader_label" >&2
      return 1
    fi
    if ! launchctl bootout "system/$ug_fw_loader_label" >/dev/null 2>&1; then
      printf 'cannot unload LaunchDaemon %s\n' "$ug_fw_loader_label" >&2
      return 1
    fi
    if ug_firewall_daemon_loaded; then
      printf 'LaunchDaemon %s is still loaded after bootout\n' "$ug_fw_loader_label" >&2
      return 1
    fi
  fi
  ug_rm_exact "$(ug_fw_daemon_path)" || return 1
}
ug_firewall_verify() {
  local got expected
  got=$(ug_pf_anchor_rules "$ug_anchor") || { printf 'rule state unreadable for %s\n' "$ug_anchor" >&2; return 1; }
  expected=$(ug_firewall_rules | ug_pf_normalize) || return 1
  got=$(printf '%s\n' "$got" | ug_pf_normalize) || return 1
  # With quick rules, an earlier pass can defeat the final block.
  [[ $got == "$expected" ]] || { printf 'firewall rules differ for %s\n' "$ug_anchor" >&2; return 1; }
}
ug_firewall_start_check() {
  if [[ $(ug_firewall_policy_mode 2>/dev/null) == production ]]; then
    ug_firewall_prod_start_check
    return $?
  fi
  local status=0 reason=''
  ug_pf_status || status=$?
  if ! ug_firewall_loader_check || ! ug_firewall_daemon_check || ! ug_firewall_loaded_check; then
    printf 'ug-setup: policy lost after restart; restore loader then retest\n' >&2
    return 77
  fi
  local boot_error=''
  if ! boot_error=$(ug_firewall_system_daemon_boot_check "$ug_fw_loader_label"); then
    printf 'ug-setup: %s; restore firewall before exposure\n' "$boot_error" >&2
    return 77
  fi
  case $status in
    0) if ! ug_pf_anchors >/dev/null; then reason='rule state unreadable'
       elif ug_firewall_verify; then return 0
       else reason="cannot verify $ug_anchor"; fi ;;
    1) reason='pf is disabled' ;;
    *) reason='cannot read pf status' ;;
  esac
  printf 'ug-setup: %s; restore firewall before exposure\n' "$reason" >&2
  return 77
}
ug_firewall_make() {
  local status=0 err
  ug_pf_status || status=$?
  if (( status == 1 )); then printf 'pf is disabled; the firewall is off, so nothing is loaded\n' >&2; return 2; fi
  (( status == 0 )) || { printf 'cannot read the pf status\n' >&2; return 1; }
  if ! err=$(pfctl -q -a "$ug_anchor" -f "$(ug_pf_conf_path)" 2>&1); then printf 'pfctl cannot load %s: %s\n' "$(ug_pf_conf_path)" "${err//$'\n'/ }" >&2; return 1; fi
  ug_firewall_verify || return 1
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s loaded; protected loader %s restores it at boot\n' "$ug_anchor" "$(ug_fw_loader_logical)"
}
ug_firewall_conf_undo() { ug_rm_exact "$(ug_pf_conf_path)" || return 1; }
ug_firewall_clear() {
  local rules status=0 empty
  rules=$(ug_pf_anchor_rules "$ug_anchor") || { printf 'cannot read anchor %s\n' "$ug_anchor" >&2; return 1; }
  rules=$(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d')
  if [[ -z $rules ]]; then [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s has no rules\n' "$ug_anchor"; return 0; fi
  ug_pf_status || status=$?
  if (( status == 1 )); then [[ ${ug_prove:-0} == 1 ]] || printf 'pf is disabled; anchor %s still shows: %s\n' "$ug_anchor" "${rules//$'\n'/; }"; return 0; fi
  (( status == 0 )) || { printf 'cannot read the pf status\n' >&2; return 1; }
  empty=$(mktemp "${TMPDIR:-/tmp}/ug-pf-empty.XXXXXX") || return 1
  : >"$empty"
  if ! pfctl -q -a "$ug_anchor" -f "$empty" 2>/dev/null; then rm -f -- "$empty"; printf 'pfctl cannot clear anchor %s\n' "$ug_anchor" >&2; return 1; fi
  rm -f -- "$empty"
  rules=$(ug_pf_anchor_rules "$ug_anchor") || { printf 'cannot read anchor %s\n' "$ug_anchor" >&2; return 1; }
  if [[ -n $(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d') ]]; then printf 'anchor %s still holds rules after clearing\n' "$ug_anchor" >&2; return 1; fi
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s cleared\n' "$ug_anchor"
}
ug_firewall_prod_conf_write() { ug_put_file "$(ug_fw_prod_conf_path)" 444 root:wheel "$(ug_firewall_prod_rules)"$'\n'; }
ug_firewall_prod_conf_check() {
  local f meta
  f=$(ug_fw_prod_conf_path)
  [[ -f $f && ! -L $f ]] || return 1
  meta=$(ug_owner_of "$f") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$f") == 444 && $(<"$f") == "$(ug_firewall_prod_rules)" ]]
}
ug_firewall_prod_loader_write() {
  local content
  content=$(ug_firewall_render_prod_loader) || return 1
  ug_put_file "$(ug_fw_prod_loader_path)" 555 root:wheel "$content"$'\n'
}
ug_firewall_prod_loader_check() {
  local p rendered meta
  rendered=$(ug_firewall_render_prod_loader) || return 1
  p=$(ug_fw_prod_loader_path)
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$p") == 555 ]] || return 1
  [[ $(<"$p") == "$rendered" ]]
}
ug_firewall_prod_daemon_write() {
  local p parent rendered tmp
  p=$(ug_fw_prod_daemon_path); parent=${p%/*}
  ug_firewall_launch_parent_ok || { printf 'parent folder /Library/LaunchDaemons is not a root-owned folder without group or other write\n' >&2; return 1; }
  rendered=$(mktemp "${ug_root_work:-${TMPDIR:-/tmp}}/ug-firewall-prod-daemon.XXXXXX") || return 1
  if ! ug_firewall_render_prod_daemon >"$rendered"; then rm -f -- "$rendered"; return 1; fi
  if [[ -x /usr/bin/plutil ]] && ! /usr/bin/plutil -lint "$rendered" >/dev/null 2>&1; then
    printf 'the firewall LaunchDaemon plist is not valid\n' >&2; rm -f -- "$rendered"; return 1
  fi
  tmp=$(mktemp "$parent/.underground.firewall-production.XXXXXX") || { rm -f -- "$rendered"; return 1; }
  if ! cp -- "$rendered" "$tmp" || ! chmod 644 "$tmp" || ! chown "$ug_trusted_owner:wheel" "$tmp" || ! mv -f -- "$tmp" "$p"; then
    rm -f -- "$tmp" "$rendered"; return 1
  fi
  rm -f -- "$rendered"
  return 0
}
ug_firewall_prod_daemon_check() {
  local p rendered meta
  rendered=$(ug_firewall_render_prod_daemon) || return 1
  p=$(ug_fw_prod_daemon_path)
  [[ -f $p && ! -L $p ]] || return 1
  meta=$(ug_owner_of "$p") || return 1
  case ${meta%%:*} in "$ug_trusted_owner"|root) ;; *) return 1 ;; esac
  [[ $(ug_mode_of "$p") == 644 ]] || return 1
  [[ $(<"$p") == "$rendered" ]] || return 1
  ug_firewall_launch_parent_ok
}
ug_firewall_prod_daemon_print() { launchctl print "system/$ug_fw_prod_daemon_label" 2>/dev/null; }
ug_firewall_prod_daemon_loaded() { ug_firewall_prod_daemon_print >/dev/null; }
ug_firewall_prod_loaded_check() {
  local out
  out=$(ug_firewall_prod_daemon_print) || return 1
  [[ -n $out ]] || return 1
  printf '%s\n' "$out" | awk -v daemon="$(ug_fw_prod_daemon_logical)" -v loader="$(ug_fw_prod_loader_logical)" -v cfg="${cfg_folder:-}" '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (line == "path = " daemon) has_path = 1
      if (line == "program = " loader) has_prog = 1
      if (line == "arguments = {") { in_args = 1; next }
      if (in_args) {
        if (line == "}") { in_args = 0; next }
        if (line == loader) arg_loader = 1
        if (line == "--root") arg_root = 1
        if (cfg != "" && line == cfg) arg_cfg = 1
      }
    }
    END { exit !(has_path && has_prog && arg_loader && arg_root && arg_cfg) }
  '
}
ug_firewall_prod_run_state() {
  local out
  out=$(ug_firewall_prod_daemon_print) || return 1
  printf '%s\n' "$out" | awk '
    function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$/, "", s); return s }
    {
      line = trim($0)
      if (state == "" && substr(line, 1, 8) == "state = ") state = substr(line, 9)
      if (runs == "" && substr(line, 1, 7) == "runs = " && substr(line, 8) ~ /^[0-9]+$/) runs = substr(line, 8)
      if (code == "" && substr(line, 1, 17) == "last exit code = " && substr(line, 18) ~ /^-?[0-9]+$/) code = substr(line, 18)
      if (code == "" && substr(line, 1, 19) == "last exit status = " && substr(line, 20) ~ /^-?[0-9]+$/) code = substr(line, 20)
    }
    END { printf "%s|%s|%s\n", state, runs, code }
  '
}
ug_firewall_prod_make() {
  local status=0 err
  ug_pf_status || status=$?
  if (( status == 1 )); then printf 'pf is disabled; the firewall is off, so nothing is loaded\n' >&2; return 2; fi
  (( status == 0 )) || { printf 'cannot read the pf status\n' >&2; return 1; }
  if ! ug_firewall_prod_coexist_check; then return 1; fi
  if ! err=$(pfctl -q -a "$ug_prod_anchor" -f "$(ug_fw_prod_conf_path)" 2>&1); then printf 'pfctl cannot load %s: %s\n' "$(ug_fw_prod_conf_path)" "${err//$'\n'/ }" >&2; return 1; fi
  ug_firewall_prod_verify_rules || return 1
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s loaded; protected loader %s restores it at boot\n' "$ug_prod_anchor" "$(ug_fw_prod_loader_logical)"
}
ug_firewall_prod_conf_undo() { ug_rm_exact "$(ug_fw_prod_conf_path)" || return 1; }
ug_firewall_prod_loader_undo() { ug_rm_exact "$(ug_fw_prod_loader_path)" || return 1; }
ug_firewall_prod_daemon_undo() {
  if ug_firewall_prod_daemon_loaded; then
    if ! ug_firewall_prod_loaded_check; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$ug_fw_prod_daemon_label" >&2
      return 1
    fi
    if ! launchctl bootout "system/$ug_fw_prod_daemon_label" >/dev/null 2>&1; then
      printf 'cannot unload LaunchDaemon %s\n' "$ug_fw_prod_daemon_label" >&2
      return 1
    fi
    if ug_firewall_prod_daemon_loaded; then
      printf 'LaunchDaemon %s is still loaded after bootout\n' "$ug_fw_prod_daemon_label" >&2
      return 1
    fi
  fi
  ug_rm_exact "$(ug_fw_prod_daemon_path)" || return 1
}
ug_firewall_prod_clear() {
  local rules status=0 empty
  rules=$(ug_pf_anchor_rules "$ug_prod_anchor") || { printf 'cannot read anchor %s\n' "$ug_prod_anchor" >&2; return 1; }
  rules=$(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d')
  if [[ -z $rules ]]; then [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s has no rules\n' "$ug_prod_anchor"; return 0; fi
  ug_pf_status || status=$?
  if (( status == 1 )); then [[ ${ug_prove:-0} == 1 ]] || printf 'pf is disabled; anchor %s still shows: %s\n' "$ug_prod_anchor" "${rules//$'\n'/; }"; return 0; fi
  (( status == 0 )) || { printf 'cannot read the pf status\n' >&2; return 1; }
  empty=$(mktemp "${TMPDIR:-/tmp}/ug-pf-empty.XXXXXX") || return 1
  : >"$empty"
  if ! pfctl -q -a "$ug_prod_anchor" -f "$empty" 2>/dev/null; then rm -f -- "$empty"; printf 'pfctl cannot clear anchor %s\n' "$ug_prod_anchor" >&2; return 1; fi
  rm -f -- "$empty"
  rules=$(ug_pf_anchor_rules "$ug_prod_anchor") || { printf 'cannot read anchor %s\n' "$ug_prod_anchor" >&2; return 1; }
  if [[ -n $(printf '%s\n' "$rules" | sed '/^[[:space:]]*$/d') ]]; then printf 'anchor %s still holds rules after clearing\n' "$ug_prod_anchor" >&2; return 1; fi
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s cleared\n' "$ug_prod_anchor"
}
ug_firewall_prod_activate() {
  local p out rc=0 rs state rest runs code before=0 tries=30 i
  if [[ ${ug_os:-unknown} != Darwin ]]; then
    printf 'firewall activation is unsupported on %s; account setup needs macOS launchd\n' "${ug_os:-unknown}" >&2
    return "$ug_exit_unsafe"
  fi
  if ! command -v launchctl >/dev/null 2>&1; then
    printf 'firewall activation is unsupported without launchctl\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_prod_conf_check; then
    printf 'the production firewall configuration does not match; activation refused\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_prod_loader_check; then
    printf 'the production firewall loader does not match; activation refused\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_prod_daemon_check; then
    printf 'the production firewall LaunchDaemon does not match the protected plist; activation refused\n' >&2
    return "$ug_exit_unsafe"
  fi
  if ! ug_firewall_prod_coexist_check; then return "$ug_exit_unsafe"; fi
  if ! ug_firewall_system_daemon_boot_check "$ug_fw_prod_daemon_label" >&2; then
    return "$ug_exit_unsafe"
  fi
  p=$(ug_fw_prod_daemon_path)
  if ug_firewall_prod_daemon_loaded; then
    if ! ug_firewall_prod_loaded_check; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$ug_fw_prod_daemon_label" >&2
      return "$ug_exit_unsafe"
    fi
  else
    rc=0
    out=$(launchctl bootstrap system "$p" 2>&1) || rc=$?
    if (( rc != 0 )); then
      if (( rc == 64 )) || ug_firewall_launchctl_unsupported "$out"; then
        printf 'launchctl bootstrap for %s is unsupported: %s\n' "$ug_fw_prod_daemon_label" "${out//$'\n'/ }" >&2
      else
        printf 'launchctl bootstrap of %s failed: %s\n' "$ug_fw_prod_daemon_label" "${out//$'\n'/ }" >&2
      fi
      return "$ug_exit_unsafe"
    fi
    if ! ug_firewall_prod_daemon_loaded; then
      printf 'LaunchDaemon %s is not loaded after bootstrap\n' "$ug_fw_prod_daemon_label" >&2
      return "$ug_exit_unsafe"
    fi
    if ! ug_firewall_prod_loaded_check; then
      printf 'LaunchDaemon %s is loaded but does not match the protected firewall loader and plist\n' "$ug_fw_prod_daemon_label" >&2
      return "$ug_exit_unsafe"
    fi
  fi
  if ! rs=$(ug_firewall_prod_run_state); then
    printf 'cannot read the firewall loader run state; exposure is not established\n' >&2
    return "$ug_exit_unsafe"
  fi
  state=${rs%%|*}; rest=${rs#*|}; runs=${rest%%|*}; code=${rest#*|}
  before=${runs:-0}
  [[ $before =~ ^[0-9]+$ ]] || before=0
  rc=0
  out=$(launchctl kickstart -k "system/$ug_fw_prod_daemon_label" 2>&1) || rc=$?
  if (( rc != 0 )); then
    if (( rc == 64 )) || ug_firewall_launchctl_unsupported "$out"; then
      printf 'launchctl kickstart for %s is unsupported: %s\n' "$ug_fw_prod_daemon_label" "${out//$'\n'/ }" >&2
    else
      printf 'launchctl kickstart of %s failed: %s\n' "$ug_fw_prod_daemon_label" "${out//$'\n'/ }" >&2
    fi
    return "$ug_exit_unsafe"
  fi
  [[ ${ug_fw_verify_tries:-30} =~ ^[0-9]+$ ]] && tries=${ug_fw_verify_tries:-30}
  for (( i = 0; i < tries; i++ )); do
    if ug_firewall_prod_loaded_check && rs=$(ug_firewall_prod_run_state); then
      state=${rs%%|*}; rest=${rs#*|}; runs=${rest%%|*}; code=${rest#*|}
      if [[ -n $state && $state != running && -n $runs && -n $code ]]; then
        if [[ $code != 0 ]]; then
          printf 'the firewall loader run exited %s; exposure is not established\n' "$code" >&2
          return "$ug_exit_unsafe"
        fi
        if [[ $runs =~ ^[0-9]+$ ]] && (( runs > before )); then
          if ug_firewall_prod_verify_rules; then return 0; fi
          printf 'the production firewall anchor does not verify after activation; exposure is not established\n' >&2
          return "$ug_exit_unsafe"
        fi
      fi
    fi
    sleep 1
  done
  printf 'the firewall loader did not report a successful run\n' >&2
  return "$ug_exit_unsafe"
}
ug_firewall_prod_start_check() {
  local status=0 prod_reason=''
  ug_pf_status || status=$?
  if ! ug_firewall_prod_conf_check || ! ug_firewall_prod_loader_check || ! ug_firewall_prod_daemon_check || ! ug_firewall_prod_loaded_check; then
    printf 'ug-setup: policy lost after restart; restore loader then retest\n' >&2
    return 77
  fi
  local boot_error=''
  if ! boot_error=$(ug_firewall_system_daemon_boot_check "$ug_fw_prod_daemon_label"); then
    printf 'ug-setup: %s; restore firewall before exposure\n' "$boot_error" >&2
    return 77
  fi
  case $status in
    0)
      if ! ug_pf_anchors >/dev/null; then prod_reason='rule state unreadable'
      elif ! ug_firewall_prod_coexist_check >/dev/null 2>&1; then prod_reason='production firewall anchor conflict'
      elif ug_firewall_prod_verify_rules; then return 0
      else prod_reason="cannot verify $ug_prod_anchor"; fi ;;
    1) prod_reason='pf is disabled' ;;
    *) prod_reason='cannot read pf status' ;;
  esac
  printf 'ug-setup: %s; restore firewall before exposure\n' "$prod_reason" >&2
  return 77
}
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
ug_firewall_prod_verify_rules() {
  local got expected line opening=0 total=0 expected_pass=0 got_count expected_count
  got=$(ug_pf_anchor_rules "$ug_prod_anchor") || { printf 'rule state unreadable for %s\n' "$ug_prod_anchor" >&2; return 1; }
  expected=$(ug_firewall_prod_rules | ug_pf_normalize) || return 1
  got=$(printf '%s\n' "$got" | ug_pf_normalize) || return 1
  if [[ $got == "$expected" ]]; then return 0; fi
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
    printf 'production firewall rules differ for %s; opening not allowed\n' "$ug_prod_anchor" >&2
  else
    printf 'production firewall rules differ for %s\n' "$ug_prod_anchor" >&2
  fi
  return 1
}
_ug_firewall_prod_ipv4_ok() {
  local ip=$1 a b c d
  [[ $ip =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
  IFS=. read -r a b c d <<<"$ip"
  (( 10#$a <= 255 && 10#$b <= 255 && 10#$c <= 255 && 10#$d <= 255 )) || return 1
  return 0
}
_ug_firewall_prod_ipv6_ok() {
  local ip=$1 left right part groups=0 v4=''
  [[ -n $ip && $ip == *:* ]] || return 1
  [[ $ip =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
  if [[ $ip == *.* ]]; then
    case $ip in
      *:*.*) v4=${ip##*:} ;;
      *) return 1 ;;
    esac
    _ug_firewall_prod_ipv4_ok "$v4" || return 1
    ip=${ip%:*}:0:0
  fi
  [[ $ip =~ ^[0-9A-Fa-f:]+$ ]] || return 1
  [[ $ip != *:::* ]] || return 1
  local IFS=:
  case $ip in
    *::*::*) return 1 ;;
    *::*)
      left=${ip%%::*}
      right=${ip#*::}
      if [[ -n $left ]]; then
        case $left in :*|*:) return 1 ;; esac
        for part in $left; do
          [[ $part =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
          groups=$((groups + 1))
        done
      fi
      if [[ -n $right ]]; then
        case $right in :*|*:) return 1 ;; esac
        for part in $right; do
          [[ $part =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
          groups=$((groups + 1))
        done
      fi
      if (( groups >= 8 )); then return 1; fi
      ;;
    *)
      [[ $ip != :* && $ip != *: ]] || return 1
      for part in $ip; do
        [[ $part =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
        groups=$((groups + 1))
      done
      if (( groups != 8 )); then return 1; fi
      ;;
  esac
  return 0
}
_ug_firewall_prod_ipv6_groups() {
  local ip=$1 left right part out='' missing i
  local -a left_parts=() right_parts=()
  if [[ $ip == *::* ]]; then
    left=${ip%%::*}
    right=${ip#*::}
    if [[ -n $left ]]; then
      IFS=: read -r -a left_parts <<<"$left" || return 1
    fi
    if [[ -n $right ]]; then
      IFS=: read -r -a right_parts <<<"$right" || return 1
    fi
    missing=$((8 - ${#left_parts[@]} - ${#right_parts[@]}))
    (( missing >= 0 )) || return 1
    for part in ${left_parts[@]+"${left_parts[@]}"}; do out+="${out:+ }$part"; done
    for ((i = 0; i < missing; i++)); do out+="${out:+ }0"; done
    for part in ${right_parts[@]+"${right_parts[@]}"}; do out+="${out:+ }$part"; done
  else
    IFS=: read -r -a left_parts <<<"$ip" || return 1
    for part in ${left_parts[@]+"${left_parts[@]}"}; do out+="${out:+ }$part"; done
  fi
  printf '%s\n' "$out"
}
_ug_firewall_prod_ipv6_scope_ok() {
  local scope=$1 addr=$2 groups part g0 g1 g2 g7 all_zero=1 loops=1 i
  local -a g=()
  [[ $addr == *.* ]] && return 1
  groups=$(_ug_firewall_prod_ipv6_groups "$addr") || return 1
  IFS=' ' read -r -a g <<<"$groups" || return 1
  (( ${#g[@]} == 8 )) || return 1
  for part in ${g[@]+"${g[@]}"}; do
    [[ $part =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
  done
  g0=$((16#${g[0]}))
  g1=$((16#${g[1]}))
  g2=$((16#${g[2]}))
  g7=$((16#${g[7]}))
  for part in ${g[@]+"${g[@]}"}; do
    (( 16#$part == 0 )) || all_zero=0
  done
  for i in 0 1 2 3 4 5 6; do
    (( 16#${g[$i]} == 0 )) || loops=0
  done
  case $scope in
    loopback)
      (( loops == 1 && g7 == 1 )) ;;
    tailnet)
      (( g0 == 0xfd7a && g1 == 0x115c && g2 == 0xa1e0 )) ;;
    lan)
      (( (g0 & 0xfe00) == 0xfc00 || (g0 & 0xffc0) == 0xfe80 )) || return 1
      (( g0 == 0xfd7a && g1 == 0x115c && g2 == 0xa1e0 )) && return 1
      return 0 ;;
    internet)
      (( all_zero == 0 )) || return 1
      (( loops == 1 && g7 == 1 )) && return 1
      (( (g0 & 0xfe00) == 0xfc00 )) && return 1
      (( (g0 & 0xffc0) == 0xfe80 )) && return 1
      (( (g0 & 0xff00) == 0xff00 )) && return 1
      (( g0 == 0 && g1 == 0 && g2 == 0 && 16#${g[3]} == 0 && 16#${g[4]} == 0 && 16#${g[5]} == 0xffff )) && return 1
      return 0 ;;
    *) return 1 ;;
  esac
}
_ug_firewall_prod_ipv4_scope_ok() {
  local scope=$1 addr=$2 a b c d
  IFS=. read -r a b c d <<<"$addr"
  a=$((10#$a)); b=$((10#$b)); c=$((10#$c)); d=$((10#$d))
  case $scope in
    loopback) (( a == 127 )) ;;
    tailnet) (( a == 100 && b >= 64 && b <= 127 )) ;;
    lan)
      (( a == 10 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 169 && b == 254) ))
      ;;
    internet)
      (( a >= 1 && a <= 223 )) || return 1
      if (( a == 10 || a == 127 || (a == 100 && b >= 64 && b <= 127) || (a == 169 && b == 254) || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) )); then
        return 1
      fi
      return 0 ;;
    *) return 1 ;;
  esac
}
_ug_firewall_prod_path_scope_ok() {
  local scope=$1 addr=$2 fam=$3
  if [[ $addr == localhost ]]; then
    [[ $scope == loopback ]] && return 0
    return 1
  fi
  if [[ $fam == 4 ]]; then
    _ug_firewall_prod_ipv4_scope_ok "$scope" "$addr"
  else
    _ug_firewall_prod_ipv6_scope_ok "$scope" "$addr"
  fi
}
ug_firewall_prod_listeners_check() {
  local line tag kind address pid rest host port proto bracketed host_ok
  local seen_tcp22=0 seen_udp8377=0 seen_tcp443=0 missing=0 port_num
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -n $line ]] || continue
    read -r tag kind address pid rest <<<"$line"
    if [[ $tag != listener || -z ${kind:-} || -z ${address:-} || -z ${pid:-} || -z ${rest:-} ]]; then
      printf 'malformed listener line\n' >&2
      return 1
    fi
    if [[ ! $pid =~ ^[0-9]+$ ]]; then
      printf 'invalid listener process id: %s\n' "$pid" >&2
      return 1
    fi
    case $kind in
      tcp4|tcp6) proto=tcp ;;
      udp4|udp6) proto=udp ;;
      *) printf 'invalid listener kind: %s\n' "$kind" >&2; return 1 ;;
    esac
    bracketed=0
    if [[ $address == '['*']:'* ]]; then
      host=${address#\[}
      host=${host%%]:*}
      port=${address##*\]:}
      bracketed=1
    elif [[ $address == *:* ]]; then
      host=${address%:*}
      port=${address##*:}
    else
      printf 'invalid listener address: %s\n' "$address" >&2
      return 1
    fi
    if [[ -z $host || ! $port =~ ^[0-9]{1,5}$ ]]; then
      printf 'invalid listener address: %s\n' "$address" >&2
      return 1
    fi
    port_num=$((10#$port))
    if (( port_num < 1 || port_num > 65535 )); then
      printf 'invalid listener port: %s\n' "$port" >&2
      return 1
    fi
    host_ok=0
    case $kind in
      tcp4|udp4)
        if (( bracketed == 0 )); then
          if [[ $host == '*' || $host == localhost ]] || _ug_firewall_prod_ipv4_ok "$host"; then host_ok=1; fi
        fi
        ;;
      tcp6|udp6)
        if [[ $host == '*' || $host == localhost ]]; then
          host_ok=1
        elif _ug_firewall_prod_ipv6_ok "$host"; then
          host_ok=1
        fi
        ;;
    esac
    if (( host_ok == 0 )); then
      printf 'invalid listener address: %s\n' "$address" >&2
      return 1
    fi
    if [[ $host == 127.* || $host == ::1 || $host == localhost ]]; then
      continue
    fi
    case "$proto:$port_num" in
      tcp:22) seen_tcp22=1 ;;
      udp:8377) seen_udp8377=1 ;;
      tcp:443) seen_tcp443=1 ;;
      *) printf 'external listener refused: %s %s\n' "$kind" "$address" >&2; return 1 ;;
    esac
  done
  if (( seen_tcp22 == 0 )); then printf 'approved service listener missing on non-loopback: tcp:22\n' >&2; missing=1; fi
  if (( seen_udp8377 == 0 )); then printf 'approved service listener missing on non-loopback: udp:8377\n' >&2; missing=1; fi
  if (( seen_tcp443 == 0 )); then printf 'approved service listener missing on non-loopback: tcp:443\n' >&2; missing=1; fi
  return "$missing"
}
ug_firewall_prod_lsof_scan() {
  local kind=${1:-} lsof_path out rc=0
  case $kind in
    tcp4|tcp6|udp4|udp6) ;;
    *) printf 'listener scan %s failed\n' "$kind" >&2; return 1 ;;
  esac
  lsof_path=$(command -v lsof 2>/dev/null) || { printf 'listener scan %s failed\n' "$kind" >&2; return 1; }
  case $kind in
    tcp4) set -- -nP -FpcnPT -i 4TCP -sTCP:LISTEN ;;
    tcp6) set -- -nP -FpcnPT -i 6TCP -sTCP:LISTEN ;;
    udp4) set -- -nP -FpcnP -i 4UDP ;;
    udp6) set -- -nP -FpcnP -i 6UDP ;;
  esac
  out=$(/usr/bin/perl -e 'alarm shift; exec @ARGV' "${ug_fw_probe_timeout:-5}" "$lsof_path" "$@" 2>/dev/null) || rc=$?
  if (( rc == 124 || rc == 142 )); then
    printf 'listener scan %s timed out\n' "$kind" >&2
    return 124
  fi
  if (( rc != 0 && rc != 1 )); then
    printf 'listener scan %s failed\n' "$kind" >&2
    return 1
  fi
  if [[ -n $out ]]; then
    printf '%s\n' "$out"
  fi
  return 0
}
ug_firewall_prod_parse_lsof() {
  local kind=${1:-} want proto='' line field value pid='' cmd='' addr='' pval='' port_part
  case $kind in
    tcp4|tcp6) want=tcp ;;
    udp4|udp6) want=udp ;;
    *) printf 'invalid listener kind: %s\n' "$kind" >&2; return 1 ;;
  esac
  while IFS= read -r line || [[ -n $line ]]; do
    [[ -n $line ]] || continue
    field=${line:0:1}
    value=${line#?}
    case $field in
      p)
        if [[ $value =~ ^[0-9]+$ ]]; then
          pid=$value; cmd=''; proto=''
        else
          pid=''; cmd=''; proto='?'
        fi
        ;;
      c)
        if [[ -n $value ]]; then cmd=$value; fi
        ;;
      P)
        if [[ -n $value ]]; then
          pval=$(printf '%s' "$value" | tr '[:upper:]' '[:lower:]')
          proto=$pval
        else
          proto='?'
        fi
        ;;
      n)
        addr=$value
        [[ -n $addr ]] || continue
        [[ $addr == *'->'* ]] && continue
        [[ $addr == *:* && $addr != *[[:space:]]* ]] || continue
        port_part=${addr##*:}
        [[ $port_part =~ ^[0-9]{1,5}$ ]] || continue
        (( 10#$port_part >= 1 && 10#$port_part <= 65535 )) || continue
        [[ -n $pid && -n $cmd ]] || continue
        case $proto in
          *"$want"*) ;;
          *) continue ;;
        esac
        printf 'listener %s %s %s %s\n' "$kind" "$addr" "$pid" "$cmd"
        ;;
      *)
        :
        ;;
    esac
  done
  return 0
}
ug_firewall_prod_probe() {
  local status=0 rules='' all_listeners='' scan_out parsed kind rc=0 rule_line
  if ! ug_firewall_prod_conf_check; then
    printf 'production firewall configuration is missing or differs from the protected rules\n' >&2
    return 77
  fi
  if ! ug_firewall_prod_loader_check; then
    printf 'production firewall loader is missing or differs from the protected loader\n' >&2
    return 77
  fi
  ug_pf_status || status=$?
  if (( status == 1 )); then printf 'pf is disabled\n' >&2; return 77; fi
  if (( status != 0 )); then printf 'cannot read pf status\n' >&2; return 77; fi
  if ! ug_firewall_prod_coexist_check; then return 77; fi
  if ! ug_firewall_prod_verify_rules; then return 77; fi
  rules=$(ug_firewall_prod_rules | ug_pf_normalize) || { printf 'cannot normalize the protected rules\n' >&2; return 77; }
  for kind in tcp4 tcp6 udp4 udp6; do
    rc=0
    scan_out=$(ug_firewall_prod_lsof_scan "$kind") || rc=$?
    if (( rc == 124 )); then return 124; fi
    if (( rc != 0 )); then return 77; fi
    parsed=$(ug_firewall_prod_parse_lsof "$kind" <<<"$scan_out") || return 77
    if [[ -n $parsed ]]; then
      if [[ -n $all_listeners ]]; then
        all_listeners+=$'\n'"$parsed"
      else
        all_listeners=$parsed
      fi
    fi
  done
  if ! printf '%s' "$all_listeners" | ug_firewall_prod_listeners_check; then return 77; fi
  printf 'firewall-report 1\n'
  printf 'anchor %s\n' "$ug_prod_anchor"
  while IFS= read -r rule_line; do
    if [[ -n $rule_line ]]; then printf 'rule %s\n' "$rule_line"; fi
  done <<<"$rules"
  printf 'scan tcp4 ok\n'
  printf 'scan tcp6 ok\n'
  printf 'scan udp4 ok\n'
  printf 'scan udp6 ok\n'
  if [[ -n $all_listeners ]]; then printf '%s\n' "$all_listeners"; fi
  return 0
}
ug_firewall_prod_evidence_check() {
  local file=${1:-} line marker first_seen=0 header_bad=0 test_marker=0 unknown_bad=0
  local anchor_count=0 anchor_bad=0 rule_payloads='' normalized expected
  local scan_tcp4=0 scan_tcp6=0 scan_udp4=0 scan_udp6=0 scan_timeout=0 scan_bad=0
  local listener_lines='' ipv6_count=0 ipv6_value='' ipv6_bad=0
  local service_ssh=0 service_tern=0 service_https=0 service_stopped=0 service_bad=0
  local path_timeout=0 path_silent=0 path_unknown=0 path_malformed=0 path_scope_bad=0
  local path_external_opening=0 path_outside_reachable=0 path_mismatch=0 path_incomplete=0
  local m_tcp22_4=0 m_tcp22_6=0 m_udp8377_4=0 m_udp8377_6=0 m_tcp443_4=0 m_tcp443_6=0
  local tag kind decision extra value sname sproto sport sstate
  local pscope paddr pfam pproto pport pdecision port_num svc bit
  [[ -n $file && -f $file && ! -L $file && -r $file ]] || {
    printf 'firewall evidence is missing, not a plain readable file\n' >&2
    return 1
  }
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ -z $line || $line =~ ^[[:space:]]*$ ]]; then continue; fi
    if (( first_seen == 0 )); then
      first_seen=1
      if [[ $line != 'firewall-report 1' ]]; then header_bad=1; fi
      continue
    fi
    marker=${line//"$ug_prod_anchor"/}
    if [[ $marker == *"$ug_anchor"* || $marker == *"$ug_live_anchor"* || $marker == *8378* || $marker == *test-port* ]]; then
      test_marker=1
    fi
    case $line in
      'anchor '*|anchor)
        anchor_count=$((anchor_count + 1))
        if [[ $line != "anchor $ug_prod_anchor" ]]; then anchor_bad=1; fi
        ;;
      'rule '*)
        rule_payloads+="${line#rule }"$'\n'
        ;;
      'scan '*|scan)
        read -r tag kind decision extra <<<"$line"
        if [[ $tag != scan || -z ${kind:-} || -z ${decision:-} || -n ${extra:-} ]]; then
          scan_bad=1
        elif [[ $decision == timeout ]]; then
          scan_timeout=1
        elif [[ $decision == ok ]]; then
          case $kind in
            tcp4) scan_tcp4=$((scan_tcp4 + 1)) ;;
            tcp6) scan_tcp6=$((scan_tcp6 + 1)) ;;
            udp4) scan_udp4=$((scan_udp4 + 1)) ;;
            udp6) scan_udp6=$((scan_udp6 + 1)) ;;
            *) scan_bad=1 ;;
          esac
        else
          scan_bad=1
        fi
        ;;
      'listener '*)
        listener_lines+="$line"$'\n'
        ;;
      'ipv6 '*|ipv6)
        ipv6_count=$((ipv6_count + 1))
        read -r tag value extra <<<"$line"
        if [[ $tag != ipv6 || -z ${value:-} || -n ${extra:-} ]]; then
          ipv6_bad=1
        elif [[ $value != available && $value != unavailable ]]; then
          ipv6_bad=1
        else
          ipv6_value=$value
        fi
        ;;
      'service '*|service)
        read -r tag sname sproto sport sstate extra <<<"$line"
        if [[ $tag != service || -z ${sname:-} || -z ${sproto:-} || -z ${sport:-} || -z ${sstate:-} || -n ${extra:-} ]]; then
          service_bad=1
        elif [[ $sstate == stopped ]]; then
          service_stopped=1
        elif [[ $sstate == running ]]; then
          case "$sname $sproto $sport" in
            'ssh tcp 22') service_ssh=$((service_ssh + 1)) ;;
            'tern udp 8377') service_tern=$((service_tern + 1)) ;;
            'https tcp 443') service_https=$((service_https + 1)) ;;
            *) service_bad=1 ;;
          esac
        else
          service_bad=1
        fi
        ;;
      'path '*|path)
        read -r tag pscope paddr pfam pproto pport pdecision extra <<<"$line"
        if [[ $tag != path || -z ${pscope:-} || -z ${paddr:-} || -z ${pfam:-} || -z ${pproto:-} || -z ${pport:-} || -z ${pdecision:-} || -n ${extra:-} ]]; then
          path_malformed=1
          continue
        fi
        if [[ $pdecision == timeout ]]; then
          path_timeout=1
          continue
        fi
        case $pscope in tailnet|loopback|lan|internet) ;; *) path_malformed=1; continue ;; esac
        case $pfam in 4|6) ;; *) path_malformed=1; continue ;; esac
        case $pproto in tcp|udp) ;; *) path_malformed=1; continue ;; esac
        if [[ ! $pport =~ ^[0-9]{1,5}$ ]]; then path_malformed=1; continue; fi
        port_num=$((10#$pport))
        if (( port_num < 1 || port_num > 65535 )); then path_malformed=1; continue; fi
        if [[ $pfam == 4 ]]; then
          if [[ $paddr != localhost ]] && ! _ug_firewall_prod_ipv4_ok "$paddr"; then
            path_malformed=1
            continue
          fi
        else
          if [[ $paddr != localhost ]] && ! _ug_firewall_prod_ipv6_ok "$paddr"; then
            path_malformed=1
            continue
          fi
        fi
        if ! _ug_firewall_prod_path_scope_ok "$pscope" "$paddr" "$pfam"; then
          path_scope_bad=1
          continue
        fi
        case $pdecision in
          silent) path_silent=1; continue ;;
          unknown) path_unknown=1; continue ;;
          allow|refused) ;;
          *) path_malformed=1; continue ;;
        esac
        svc=''
        case "$pproto:$port_num" in
          tcp:22) svc=tcp22 ;;
          udp:8377) svc=udp8377 ;;
          tcp:443) svc=tcp443 ;;
        esac
        bit=0
        case $pscope in
          tailnet) bit=1 ;;
          loopback) bit=2 ;;
          lan) bit=4 ;;
          internet) bit=8 ;;
        esac
        if [[ -n $svc ]]; then
          case "${svc}_${pfam}" in
            tcp22_4) m_tcp22_4=$((m_tcp22_4 | bit)) ;;
            tcp22_6) m_tcp22_6=$((m_tcp22_6 | bit)) ;;
            udp8377_4) m_udp8377_4=$((m_udp8377_4 | bit)) ;;
            udp8377_6) m_udp8377_6=$((m_udp8377_6 | bit)) ;;
            tcp443_4) m_tcp443_4=$((m_tcp443_4 | bit)) ;;
            tcp443_6) m_tcp443_6=$((m_tcp443_6 | bit)) ;;
          esac
        fi
        if [[ $pdecision == allow ]]; then
          if [[ -z $svc ]]; then
            if [[ $pscope != loopback ]]; then path_external_opening=1; fi
          else
            case $pscope in lan|internet) path_outside_reachable=1 ;; esac
          fi
        else
          if [[ -n $svc ]]; then
            case $pscope in tailnet|loopback) path_mismatch=1 ;; esac
          fi
        fi
        ;;
      *)
        unknown_bad=1
        ;;
    esac
  done <"$file"
  if (( first_seen == 0 || header_bad )); then
    printf 'evidence report must start with firewall-report 1\n' >&2
    return 1
  fi
  if (( test_marker )); then
    printf 'test ports are not production evidence\n' >&2
    return 1
  fi
  if (( anchor_count != 1 || anchor_bad )); then
    printf 'production firewall anchor is missing or not exact\n' >&2
    return 1
  fi
  normalized=$(printf '%s' "$rule_payloads" | ug_pf_normalize) || { printf 'production firewall rules differ\n' >&2; return 1; }
  expected=$(ug_firewall_prod_rules | ug_pf_normalize) || { printf 'production firewall rules differ\n' >&2; return 1; }
  if [[ $normalized != "$expected" ]]; then
    printf 'production firewall rules differ\n' >&2
    return 1
  fi
  if (( unknown_bad )); then
    printf 'malformed evidence line\n' >&2
    return 1
  fi
  if (( scan_timeout || path_timeout )); then
    printf 'probe timed out; timeout is not closed\n' >&2
    return 124
  fi
  if (( scan_bad || scan_tcp4 != 1 || scan_tcp6 != 1 || scan_udp4 != 1 || scan_udp6 != 1 )); then
    printf 'TCP, UDP and IPv6 listener scan incomplete\n' >&2
    return 1
  fi
  if ! printf '%s' "$listener_lines" | ug_firewall_prod_listeners_check; then
    return 1
  fi
  if (( ipv6_count != 1 || ipv6_bad )); then
    printf 'IPv6 coverage is not declared\n' >&2
    return 1
  fi
  if (( service_stopped )); then
    printf 'stopped service is not isolation evidence\n' >&2
    return 1
  fi
  if (( service_bad || service_ssh != 1 || service_tern != 1 || service_https != 1 )); then
    printf 'service evidence incomplete or not running\n' >&2
    return 1
  fi
  if (( path_silent )); then
    printf 'UDP silence is inconclusive\n' >&2
    return 1
  fi
  if (( path_unknown )); then
    printf 'path evidence is unknown\n' >&2
    return 1
  fi
  if (( path_malformed )); then
    printf 'path evidence is malformed\n' >&2
    return 1
  fi
  if (( path_scope_bad )); then
    printf 'path address does not match scope\n' >&2
    return 1
  fi
  if (( path_external_opening )); then
    printf 'external opening observed\n' >&2
    return 1
  fi
  if (( path_outside_reachable )); then
    printf 'outside path reachable\n' >&2
    return 1
  fi
  if (( (m_tcp22_4 & 15) != 15 || (m_udp8377_4 & 15) != 15 || (m_tcp443_4 & 15) != 15 )); then
    path_incomplete=1
  fi
  if [[ $ipv6_value == available ]]; then
    if (( (m_tcp22_6 & 15) != 15 || (m_udp8377_6 & 15) != 15 || (m_tcp443_6 & 15) != 15 )); then
      path_incomplete=1
    fi
  fi
  if (( path_incomplete )); then
    printf 'path evidence incomplete\n' >&2
    return 1
  fi
  if (( path_mismatch )); then
    printf 'path decision mismatch\n' >&2
    return 1
  fi
  printf 'production firewall evidence accepted; nothing was changed\n'
  return 0
}
