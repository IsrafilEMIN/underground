# shellcheck shell=bash
ug_anchor=com.apple/opt-underground
ug_live_anchor=com.apple/underground
ug_pf_port=8378
ug_live_ports='22 8377 443'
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
  [[ ${ug_prove:-0} == 1 ]] || printf 'anchor %s loaded once; no service keeps it, so it is gone after a restart\n' "$ug_anchor"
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
