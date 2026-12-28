# shellcheck shell=bash
ug_anchor=com.apple/opt-underground
ug_live_anchor=com.apple/underground
ug_pf_port=8378
ug_live_ports='22 8377 443'
ug_fw_loader_label=underground.firewall
ug_fw_loader_logical() { printf '%s/pf-load\n' "$cfg_folder"; }
ug_fw_loader_path() { ug_path "$(ug_fw_loader_logical)"; }
ug_fw_daemon_logical() { printf '/Library/LaunchDaemons/underground.firewall.plist\n'; }
ug_fw_daemon_path() { ug_path "$(ug_fw_daemon_logical)"; }
ug_fw_log_logical() { printf '/var/log/underground.firewall.log\n'; }
ug_firewall_rules() {
  local p=${1:-$ug_pf_port}
  cat <<EOF
pass in quick on lo0 proto udp from any to any port $p
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port $p
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port $p
block return in quick proto udp from any to any port $p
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
ug_firewall_render_loader() {
  local tpl=$ug_core_src/lib/firewall-load line
  [[ -f $tpl && ! -L $tpl ]] || return 1
  while IFS= read -r line || [[ -n $line ]]; do
    if [[ $line == '@RULES@' ]]; then
      ug_firewall_rules
    else
      line=${line//@ANCHOR@/$ug_anchor}
      line=${line//@OWNER@/$ug_trusted_owner}
      printf '%s\n' "$line"
    fi
  done <"$tpl"
}
ug_firewall_render_daemon() {
  local tpl=$ug_core_src/lib/launchd/underground.firewall.plist line loader root log
  [[ -f $tpl && ! -L $tpl ]] || return 1
  loader=$(ug_firewall_xml_escape "$(ug_fw_loader_logical)")
  root=$(ug_firewall_xml_escape "$cfg_folder")
  log=$(ug_firewall_xml_escape "$(ug_fw_log_logical)")
  while IFS= read -r line || [[ -n $line ]]; do
    line=${line//@LOADER@/$loader}
    line=${line//@ROOT@/$root}
    line=${line//@LOG@/$log}
    printf '%s\n' "$line"
  done <"$tpl"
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
ug_firewall_loader_undo() { ug_rm_exact "$(ug_fw_loader_path)" || return 1; }
ug_firewall_daemon_undo() { ug_rm_exact "$(ug_fw_daemon_path)" || return 1; }
ug_firewall_verify() {
  local got expected
  got=$(ug_pf_anchor_rules "$ug_anchor") || { printf 'rule state unreadable for %s\n' "$ug_anchor" >&2; return 1; }
  expected=$(ug_firewall_rules | ug_pf_normalize) || return 1
  got=$(printf '%s\n' "$got" | ug_pf_normalize) || return 1
  # With quick rules, an earlier pass can defeat the final block.
  [[ $got == "$expected" ]] || { printf 'firewall rules differ for %s\n' "$ug_anchor" >&2; return 1; }
}
ug_firewall_start_check() {
  local status=0 reason=''
  ug_pf_status || status=$?
  if ! ug_firewall_loader_check || ! ug_firewall_daemon_check; then
    printf 'ug-setup: policy lost after restart; restore loader then retest\n' >&2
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
