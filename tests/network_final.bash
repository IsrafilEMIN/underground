# shellcheck shell=bash

nf_fw_run() {
  NF_RC=0
  NF_OUT=$CA_T/nf-fw.out
  NF_ERR=$CA_T/nf-fw.err
  /bin/bash "$UG_REPO_ROOT/core/bin/ug-firewall" "$@" >"$NF_OUT" 2>"$NF_ERR" || NF_RC=$?
}

nf_fw_usage() {
  local what=$1
  shift
  nf_fw_run "$@"
  assert_eq 64 "$NF_RC" "$what exits 64"
  [[ ! -s $NF_OUT ]] || fail "$what prints no standard output"
  assert_contains 'usage: ug-firewall policy | probe [--root DIR] | evidence FILE' "$(<"$NF_ERR")" "$what prints the CLI usage"
}

nf_evidence_valid() {
  cfw_evidence_valid >"$1" || fail 'cannot write valid evidence'
}

nf_evidence_check() {
  local file=$1 want=$2 needle=$3 what=$4
  NF_EVID_RC=0
  NF_EVID_OUT=$CA_T/nf-evidence.out
  NF_EVID_ERR=$CA_T/nf-evidence.err
  ug_firewall_prod_evidence_check "$file" >"$NF_EVID_OUT" 2>"$NF_EVID_ERR" || NF_EVID_RC=$?
  assert_eq "$want" "$NF_EVID_RC" "$what exits $want"
  if [[ -n $needle ]]; then
    assert_contains "$needle" "$(<"$NF_EVID_ERR")" "$what names $needle"
  fi
  if (( want == 0 )); then
    assert_eq 'production firewall evidence accepted; nothing was changed' "$(<"$NF_EVID_OUT")" "$what prints the acceptance line"
    [[ ! -s $NF_EVID_ERR ]] || fail "$what writes a diagnostic on success: $(<"$NF_EVID_ERR")"
  else
    [[ ! -s $NF_EVID_OUT ]] || fail "$what prints no success line"
  fi
}

nf_listeners_check() {
  local input=$1
  NF_LISTEN_RC=0
  NF_LISTEN_OUT=$CA_T/nf-listeners.out
  NF_LISTEN_ERR=$CA_T/nf-listeners.err
  printf '%s\n' "$input" | ug_firewall_prod_listeners_check >"$NF_LISTEN_OUT" 2>"$NF_LISTEN_ERR" || NF_LISTEN_RC=$?
}

nf_lsof_stub() {
  cat >"$CA_B/lsof" <<'SH'
#!/bin/sh
st=$CA_STATE
printf '%s\n' "$*" >>"$st/lsof.log"
kind=tcp4
case " $* " in
  *" 4TCP "*) kind=tcp4 ;;
  *" 6TCP "*) kind=tcp6 ;;
  *" 4UDP "*) kind=udp4 ;;
  *" 6UDP "*) kind=udp6 ;;
esac
if [ -e "$st/lsof_signal_$kind" ] || [ -e "$st/lsof_signal" ]; then exit 142; fi
if [ -e "$st/lsof_timeout_$kind" ] || [ -e "$st/lsof_timeout" ]; then exit 124; fi
if [ -e "$st/lsof_fail_$kind" ] || [ -e "$st/lsof_fail" ]; then exit 2; fi
if [ -e "$st/lsof_none_$kind" ] || [ -e "$st/lsof_none" ]; then exit 1; fi
if [ -f "$st/lsof.$kind" ]; then cat "$st/lsof.$kind"; exit 0; fi
exit 1
SH
  chmod +x "$CA_B/lsof" || fail 'cannot make the lsof stand-in executable'
}

nf_probe_fixture() {
  cfw_prod_fixture
  ug_firewall_prod_conf_write || fail 'cannot write the production config fixture'
  ug_firewall_prod_loader_write || fail 'cannot write the production loader fixture'
  cfw_pf_only_prod "$(cfw_prod_rules_expected)"
  nf_lsof_stub
  cfw_lsof_good
}

nf_run_driver() {
  NF_DRV_RC=0
  NF_DRV_OUT=$CA_T/nf-driver.out
  NF_DRV_ERR=$CA_T/nf-driver.err
  "$@" >"$NF_DRV_OUT" 2>"$NF_DRV_ERR" || NF_DRV_RC=$?
}

t_51_51() {
  ca_fixture
  local ev=$CA_T/ev-valid before_pf
  before_pf=$(<"$CA_ST/pf.json")
  nf_evidence_valid "$ev"
  nf_fw_usage 'the CLI rejects an extra policy argument' policy extra
  nf_fw_usage 'the CLI rejects a missing probe root value' probe --root
  nf_fw_usage 'the CLI rejects a relative probe root' probe --root relative
  nf_fw_usage 'the CLI rejects an extra probe argument' probe --root /tmp extra
  nf_fw_usage 'the CLI rejects an unknown probe option' probe --unknown
  nf_fw_usage 'the CLI rejects a missing evidence file argument' evidence
  nf_fw_usage 'the CLI rejects empty evidence argument' evidence ''
  nf_fw_usage 'the CLI rejects an extra evidence argument' evidence "$ev" extra
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'CLI usage refusals leave pf unchanged'
}

t_51_52() {
  ca_fixture
  local base=$CA_T/ev-base
  nf_evidence_valid "$base"
  : >"$CA_T/ev-empty"
  nf_evidence_check "$CA_T/ev-empty" 1 'evidence report must start with firewall-report 1' 'empty evidence'
  printf '   \n' >"$CA_T/ev-blank"
  nf_evidence_check "$CA_T/ev-blank" 1 'evidence report must start with firewall-report 1' 'whitespace-only evidence'
  { printf '\n\n'; cat -- "$base"; } >"$CA_T/ev-leading-blank"
  nf_evidence_check "$CA_T/ev-leading-blank" 0 '' 'leading blank lines before the header'
  sed '1s/.*/firewall-report 2/' "$base" >"$CA_T/ev-bad-header"
  nf_evidence_check "$CA_T/ev-bad-header" 1 'evidence report must start with firewall-report 1' 'a bad evidence header'
  sed '1s/.*/firewall-report 1 /' "$base" >"$CA_T/ev-trailing-header"
  nf_evidence_check "$CA_T/ev-trailing-header" 1 'evidence report must start with firewall-report 1' 'a header with trailing space'
  { cat -- "$base"; printf 'anchor com.apple/opt-underground-prod\n'; } >"$CA_T/ev-dup-anchor"
  nf_evidence_check "$CA_T/ev-dup-anchor" 1 'production firewall anchor is missing or not exact' 'a duplicate production anchor'
  sed 's/^anchor com.apple\/opt-underground-prod$/anchor com.apple\/opt-underground-prod extra/' "$base" >"$CA_T/ev-extra-anchor"
  nf_evidence_check "$CA_T/ev-extra-anchor" 1 'production firewall anchor is missing or not exact' 'an anchor with extra text'
  { cat -- "$base"; printf 'note unexpected\n'; } >"$CA_T/ev-unknown"
  nf_evidence_check "$CA_T/ev-unknown" 1 'malformed evidence line' 'an unknown evidence line'
  { printf '\n'; cat -- "$base"; printf '\n'; } >"$CA_T/ev-mid-blank"
  nf_evidence_check "$CA_T/ev-mid-blank" 0 '' 'blank lines around accepted evidence'
}

t_51_53() {
  ca_fixture
  local base=$CA_T/ev-base
  nf_evidence_valid "$base"
  { cat -- "$base"; printf 'scan tcp4 ok\n'; } >"$CA_T/ev-dup-scan"
  nf_evidence_check "$CA_T/ev-dup-scan" 1 'TCP, UDP and IPv6 listener scan incomplete' 'a duplicate tcp4 scan'
  sed 's/^scan udp4 ok$/scan udp4 fail/' "$base" >"$CA_T/ev-failed-scan"
  nf_evidence_check "$CA_T/ev-failed-scan" 1 'TCP, UDP and IPv6 listener scan incomplete' 'a failed udp4 scan'
  sed 's/^scan tcp4 ok$/scan tcp4 ok extra/' "$base" >"$CA_T/ev-extra-scan"
  nf_evidence_check "$CA_T/ev-extra-scan" 1 'TCP, UDP and IPv6 listener scan incomplete' 'a scan line with an extra field'
  sed 's/^scan udp6 ok$/scan sctp ok/' "$base" >"$CA_T/ev-kind-scan"
  nf_evidence_check "$CA_T/ev-kind-scan" 1 'TCP, UDP and IPv6 listener scan incomplete' 'a scan with an unknown kind'
  sed -e 's/^scan tcp4 ok$/scan tcp4 timeout/' -e '/^scan udp4 ok$/d' -e '/^scan udp6 ok$/d' -e '/^service ssh tcp 22 running$/d' "$base" >"$CA_T/ev-timeout-first"
  nf_evidence_check "$CA_T/ev-timeout-first" 124 'probe timed out; timeout is not closed' 'a scan timeout before incomplete scans and services'
}

t_51_54() {
  ca_fixture
  local base=$CA_T/ev-base
  nf_evidence_valid "$base"
  { cat -- "$base"; printf 'service ssh tcp 22 running\n'; } >"$CA_T/ev-dup-service"
  nf_evidence_check "$CA_T/ev-dup-service" 1 'service evidence incomplete or not running' 'a duplicate ssh service line'
  sed 's/^service ssh tcp 22 running$/service ssh tcp 2222 running/' "$base" >"$CA_T/ev-wrong-service-port"
  nf_evidence_check "$CA_T/ev-wrong-service-port" 1 'service evidence incomplete or not running' 'a service with the wrong port'
  sed 's/^service ssh tcp 22 running$/service sftp tcp 22 running/' "$base" >"$CA_T/ev-unknown-service"
  nf_evidence_check "$CA_T/ev-unknown-service" 1 'service evidence incomplete or not running' 'an unknown service name'
  sed 's/^ipv6 available$/ipv6 maybe/' "$base" >"$CA_T/ev-bad-ipv6"
  nf_evidence_check "$CA_T/ev-bad-ipv6" 1 'IPv6 coverage is not declared' 'an unknown IPv6 value'
  { cat -- "$base"; printf 'ipv6 unavailable\n'; } >"$CA_T/ev-dup-ipv6"
  nf_evidence_check "$CA_T/ev-dup-ipv6" 1 'IPv6 coverage is not declared' 'a duplicate IPv6 declaration'
  sed '/^path tailnet fd7a:115c:a1e0::1 6 tcp 22 allow$/d' "$base" >"$CA_T/ev-missing6-path"
  nf_evidence_check "$CA_T/ev-missing6-path" 1 'path evidence incomplete' 'a missing IPv6 path while IPv6 is available'
}

t_51_55() {
  ca_fixture
  local base=$CA_T/ev-base
  nf_evidence_valid "$base"
  sed 's/^path internet 203.0.113.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 unknown/' "$base" >"$CA_T/ev-unknown-path"
  nf_evidence_check "$CA_T/ev-unknown-path" 1 'path evidence is unknown' 'a path with an unknown decision'
  sed 's/^path internet 203.0.113.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 maybe/' "$base" >"$CA_T/ev-malformed-path"
  nf_evidence_check "$CA_T/ev-malformed-path" 1 'path evidence is malformed' 'a path with a malformed decision'
  sed 's/^path tailnet 100.64.0.1 4 udp 8377 allow$/path tailnet 100.64.0.1 4 udp 8377 silent/' "$base" >"$CA_T/ev-silent-tailnet"
  nf_evidence_check "$CA_T/ev-silent-tailnet" 1 'UDP silence is inconclusive' 'a silent tailnet UDP path'
  sed 's/^path loopback 127.0.0.1 4 tcp 22 allow$/path loopback 127.0.0.1 4 tcp 22 refused/' "$base" >"$CA_T/ev-loopback-mismatch"
  nf_evidence_check "$CA_T/ev-loopback-mismatch" 1 'path decision mismatch' 'a refused loopback allowed service'
  sed 's/^path internet 203.0.113.5 4 tcp 9999 refused$/path internet 203.0.113.5 4 tcp 9999 allow/' "$base" >"$CA_T/ev-extra-open"
  nf_evidence_check "$CA_T/ev-extra-open" 1 'external opening observed' 'an external allow on an unapproved port'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path world 192.168.1.5 4 tcp 443 refused/' "$base" >"$CA_T/ev-bad-scope"
  nf_evidence_check "$CA_T/ev-bad-scope" 1 'path evidence is malformed' 'a path with an unknown scope'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path lan 192.168.1.5 5 tcp 443 refused/' "$base" >"$CA_T/ev-bad-family"
  nf_evidence_check "$CA_T/ev-bad-family" 1 'path evidence is malformed' 'a path with an invalid family'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path lan 192.168.1.5 4 icmp 443 refused/' "$base" >"$CA_T/ev-bad-proto"
  nf_evidence_check "$CA_T/ev-bad-proto" 1 'path evidence is malformed' 'a path with an invalid protocol'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path lan 192.168.1.5 4 tcp 0 refused/' "$base" >"$CA_T/ev-bad-port"
  nf_evidence_check "$CA_T/ev-bad-port" 1 'path evidence is malformed' 'a path with port zero'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path lan 999.1.1.1 4 tcp 443 refused/' "$base" >"$CA_T/ev-bad-v4"
  nf_evidence_check "$CA_T/ev-bad-v4" 1 'path evidence is malformed' 'a path with an invalid IPv4 address'
  sed 's/^path lan fd00::5 6 tcp 443 refused$/path lan 1::2::3 6 tcp 443 refused/' "$base" >"$CA_T/ev-bad-v6"
  nf_evidence_check "$CA_T/ev-bad-v6" 1 'path evidence is malformed' 'a path with an invalid IPv6 address'
  sed 's/^path lan 192.168.1.5 4 tcp 443 refused$/path lan 192.168.1.5 4 tcp 443 refused extra/' "$base" >"$CA_T/ev-extra-field"
  nf_evidence_check "$CA_T/ev-extra-field" 1 'path evidence is malformed' 'a path with an extra field'
  { cat -- "$base"; printf 'path tailnet 100.64.0.1 4 tcp 9999 refused\npath loopback 127.0.0.1 4 udp 9999 allow\n'; } >"$CA_T/ev-extra-local"
  nf_evidence_check "$CA_T/ev-extra-local" 0 '' 'extra correctly refused or local-only paths'
}

t_51_56() {
  ca_fixture
  local base=$CA_T/ev-base
  nf_evidence_valid "$base"
  mkdir -p "$CA_T/ev-dir" || fail 'cannot make the evidence directory'
  nf_evidence_check "$CA_T/ev-dir" 1 'missing, not a plain readable file' 'a directory evidence path'
  mkfifo "$CA_T/ev-fifo" || fail 'cannot make the evidence fifo'
  nf_evidence_check "$CA_T/ev-fifo" 1 'missing, not a plain readable file' 'a fifo evidence path'
  ln -s "$base" "$CA_T/ev-link" || fail 'cannot make the evidence symlink'
  nf_evidence_check "$CA_T/ev-link" 1 'missing, not a plain readable file' 'a symlinked evidence path'
  sed -e 's/^scan tcp4 ok$/scan tcp4 timeout/' -e '/^scan udp4 ok$/d' -e '/^scan udp6 ok$/d' -e 's/^service ssh tcp 22 running$/service ssh tcp 22 stopped/' "$base" >"$CA_T/ev-scan-timeout-first"
  nf_evidence_check "$CA_T/ev-scan-timeout-first" 124 'probe timed out; timeout is not closed' 'a scan timeout before stopped service and missing scans'
  sed -e 's/^path internet 203.0.113.5 4 tcp 443 refused$/path internet 203.0.113.5 4 tcp 443 timeout/' -e 's/^service tern udp 8377 running$/service tern udp 8377 stopped/' "$base" >"$CA_T/ev-path-timeout-first"
  nf_evidence_check "$CA_T/ev-path-timeout-first" 124 'probe timed out; timeout is not closed' 'a path timeout before stopped service'
}

t_51_57() {
  ca_fixture
  nf_listeners_check 'listener tcp6 [fd7a:115c:a1e0::1]:22 201 node
listener tcp4 *:443 202 srv
listener udp4 *:8377 203 tern
listener tcp4 localhost:9999 204 local
listener tcp6 [::1]:9999 205 local6'
  assert_eq 0 "$NF_LISTEN_RC" "accepted listener forms pass ($(<"$NF_LISTEN_ERR"))"
  [[ ! -s $NF_LISTEN_ERR ]] || fail 'accepted listener forms are quiet'
  nf_listeners_check 'listener tcp4 256.1.1.1:22 201 node'
  assert_eq 1 "$NF_LISTEN_RC" 'an IPv4 octet above 255 is refused'
  assert_contains 'invalid listener address: 256.1.1.1:22' "$(<"$NF_LISTEN_ERR")" 'the invalid IPv4 listener is named'
  nf_listeners_check 'listener tcp6 1::2::3:22 201 node'
  assert_eq 1 "$NF_LISTEN_RC" 'an invalid IPv6 listener is refused'
  assert_contains 'invalid listener address: 1::2::3:22' "$(<"$NF_LISTEN_ERR")" 'the invalid IPv6 listener is named'
  nf_listeners_check 'listener tcp4 *:0 201 node'
  assert_eq 1 "$NF_LISTEN_RC" 'port zero is refused'
  assert_contains 'invalid listener port: 0' "$(<"$NF_LISTEN_ERR")" 'port zero is named'
  nf_listeners_check 'listener tcp4 *:65536 201 node'
  assert_eq 1 "$NF_LISTEN_RC" 'port 65536 is refused'
  assert_contains 'invalid listener port: 65536' "$(<"$NF_LISTEN_ERR")" 'port 65536 is named'
  nf_listeners_check 'listener tcp4 *:22 12x node'
  assert_eq 1 "$NF_LISTEN_RC" 'a non-numeric listener pid is refused'
  assert_contains 'invalid listener process id: 12x' "$(<"$NF_LISTEN_ERR")" 'the invalid pid is named'
  nf_listeners_check 'listener tcp4 *:22 201'
  assert_eq 1 "$NF_LISTEN_RC" 'a malformed listener line is refused'
  assert_contains 'malformed listener line' "$(<"$NF_LISTEN_ERR")" 'the malformed listener is named'
  nf_listeners_check 'listener sctp *:22 201 node'
  assert_eq 1 "$NF_LISTEN_RC" 'an unknown listener kind is refused'
  assert_contains 'invalid listener kind: sctp' "$(<"$NF_LISTEN_ERR")" 'the invalid kind is named'
  nf_listeners_check 'listener tcp4 *:443 202 srv
listener udp4 *:8377 203 tern'
  assert_eq 1 "$NF_LISTEN_RC" 'a missing TCP 22 listener is refused'
  assert_contains 'approved service listener missing on non-loopback: tcp:22' "$(<"$NF_LISTEN_ERR")" 'the missing TCP 22 listener is named'
  nf_listeners_check 'listener tcp4 *:22 201 node
listener tcp4 *:443 202 srv'
  assert_eq 1 "$NF_LISTEN_RC" 'a missing UDP 8377 listener is refused'
  assert_contains 'approved service listener missing on non-loopback: udp:8377' "$(<"$NF_LISTEN_ERR")" 'the missing UDP 8377 listener is named'
  nf_listeners_check 'listener tcp4 *:22 201 node
listener tcp4 *:443 202 srv
listener udp4 *:8377 203 tern
listener tcp4 *:9999 204 evil'
  assert_eq 1 "$NF_LISTEN_RC" 'an external unapproved listener is refused'
  assert_contains 'external listener refused: tcp4 *:9999' "$(<"$NF_LISTEN_ERR")" 'the external unapproved listener is named'
}

t_51_58() {
  ca_fixture
  local input p209
  input='p201
cnode
PTCP
n*:22
p202
cother
PTCP
n127.0.0.1:5555->127.0.0.1:443
p203
cudp
PUDP
n*:8377
p204
cbad
PX
n*:9999
p205
cemptyP
P
n*:22
p206
cport0
PTCP
n*:0
p207
chigh
PTCP
n*:65536
p208
PTCP
n*:22'
  p209='p209
cgood6
PTCP
n[fd7a:115c:a1e0::1]:443'
  local got
  got=$(printf '%s\n' "$input" | ug_firewall_prod_parse_lsof tcp4) || fail 'parse tcp4 failed'
  assert_eq 'listener tcp4 *:22 201 node' "$got" 'the tcp4 parser keeps only the listener'
  got=$(printf '%s\n%s\n' "$input" "$p209" | ug_firewall_prod_parse_lsof udp4) || fail 'parse udp4 failed'
  assert_eq 'listener udp4 *:8377 203 udp' "$got" 'the udp4 parser keeps only the UDP listener'
  got=$(printf '%s\n' "$p209" | ug_firewall_prod_parse_lsof tcp6) || fail 'parse tcp6 failed'
  assert_eq 'listener tcp6 [fd7a:115c:a1e0::1]:443 209 good6' "$got" 'the tcp6 parser keeps the bracketed IPv6 listener'
}

t_51_59() {
  nf_probe_fixture
  local out=$CA_T/nf-scan.out err=$CA_T/nf-scan.err rc
  rc=0
  : >"$CA_ST/lsof_signal_tcp4" || fail 'cannot mark the lsof signal exit'
  ug_firewall_prod_lsof_scan tcp4 >"$out" 2>"$err" || rc=$?
  assert_eq 124 "$rc" 'an lsof signal exit is a timeout'
  assert_contains 'listener scan tcp4 timed out' "$(<"$err")" 'the signal timeout names the scan'
  [[ ! -s $out ]] || fail 'the signal timeout prints no scan output'
  cfw_probe_run
  assert_eq 124 "$CFW_RC" 'the probe returns 124 for an lsof signal exit'
  assert_contains 'listener scan tcp4 timed out' "$(<"$CFW_ERR")" 'the probe signal timeout names the scan'
  [[ ! -s $CFW_OUT ]] || fail 'the probe signal timeout prints no report'
  /bin/rm -f "$CA_ST/lsof_signal_tcp4" || fail 'cannot clear the lsof signal marker'
  : >"$CA_ST/lsof_none_tcp4" || fail 'cannot mark an empty lsof result'
  rc=0
  ug_firewall_prod_lsof_scan tcp4 >"$out" 2>"$err" || rc=$?
  assert_eq 0 "$rc" 'an empty lsof result exits 0'
  [[ ! -s $out && ! -s $err ]] || fail 'an empty lsof result is quiet and empty'
  /bin/rm -f "$CA_ST/lsof_none_tcp4" || fail 'cannot clear the empty lsof marker'
  mkdir -p "$CA_T/empty-bin" || fail 'cannot make the empty path folder'
  rc=0
  ( PATH="$CA_T/empty-bin"; ug_firewall_prod_lsof_scan tcp4 ) >"$out" 2>"$err" || rc=$?
  assert_eq 1 "$rc" 'a missing lsof fails the scan'
  assert_contains 'listener scan tcp4 failed' "$(<"$err")" 'the missing lsof refusal names the scan'
  rc=0
  ug_firewall_prod_lsof_scan sctp >"$out" 2>"$err" || rc=$?
  assert_eq 1 "$rc" 'an unknown scan kind fails'
  assert_contains 'listener scan sctp failed' "$(<"$err")" 'the unknown scan kind is named'
}

t_51_60() {
  nf_probe_fixture
  local before_pf before_prod conf loader
  before_pf=$(<"$CA_ST/pf.json")
  before_prod=$(cfw_named_anchor_rules com.apple/opt-underground-prod)
  conf=$CA_FS/opt/underground/pf-production.conf
  loader=$CA_FS/opt/underground/pf-load-production
  /bin/rm -f "$conf" || fail 'cannot remove the production config'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses a missing production config'
  assert_contains 'production firewall configuration is missing or differs' "$(<"$CFW_ERR")" 'the missing config is named'
  [[ ! -s $CFW_OUT ]] || fail 'the missing config refusal prints no report'
  ug_firewall_prod_conf_write || fail 'cannot restore the production config'
  mv "$conf" "$conf.real" || fail 'cannot move the config for the symlink test'
  ln -s "$conf.real" "$conf" || fail 'cannot make the counter config symlink'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses a symlinked production config'
  assert_contains 'production firewall configuration is missing or differs' "$(<"$CFW_ERR")" 'the symlinked config is named'
  /bin/rm -f "$conf" "$conf.real" || fail 'cannot clean the config symlink test'
  ug_firewall_prod_conf_write || fail 'cannot restore the production config after the symlink test'
  mv "$loader" "$loader.real" || fail 'cannot move the loader for the symlink test'
  ln -s "$loader.real" "$loader" || fail 'cannot make the counter loader symlink'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses a symlinked production loader'
  assert_contains 'production firewall loader is missing or differs' "$(<"$CFW_ERR")" 'the symlinked loader is named'
  /bin/rm -f "$loader" "$loader.real" || fail 'cannot clean the loader symlink test'
  ug_firewall_prod_loader_write || fail 'cannot restore the production loader after the symlink test'
  : >"$CA_ST/pf_status_fail" || fail 'cannot mark pf status failure'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses unreadable pf status'
  assert_contains 'cannot read pf status' "$(<"$CFW_ERR")" 'the unreadable pf status is named'
  /bin/rm -f "$CA_ST/pf_status_fail" || fail 'cannot clear the pf status failure'
  : >"$CA_ST/pf_status_unknown" || fail 'cannot mark unknown pf status'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses unknown pf status'
  assert_contains 'cannot read pf status' "$(<"$CFW_ERR")" 'the unknown pf status is named'
  /bin/rm -f "$CA_ST/pf_status_unknown" || fail 'cannot clear the unknown pf status'
  : >"$CA_ST/pf_list_fail" || fail 'cannot mark unreadable pf anchors'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses an unreadable anchor list'
  assert_contains 'cannot read pf anchors' "$(<"$CFW_ERR")" 'the unreadable anchor list is named'
  /bin/rm -f "$CA_ST/pf_list_fail" || fail 'cannot clear the unreadable anchor marker'
  : >"$CA_ST/lsof_none" || fail 'cannot mark empty listener scans'
  cfw_probe_run
  assert_eq 77 "$CFW_RC" 'the probe refuses empty listener scans'
  assert_contains 'approved service listener missing on non-loopback: tcp:22' "$(<"$CFW_ERR")" 'the empty scans are named'
  /bin/rm -f "$CA_ST/lsof_none" || fail 'cannot clear the empty listener marker'
  assert_eq "$before_pf" "$(<"$CA_ST/pf.json")" 'probe failure checks leave the pf fixture unchanged'
  assert_eq "$before_prod" "$(cfw_named_anchor_rules com.apple/opt-underground-prod)" 'the probe failure checks leave the production anchor unchanged'
}

t_51_61() {
  ca_fixture
  local driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-network-clients.bash
  nf_run_driver "$driver"
  assert_eq 64 "$NF_DRV_RC" 'the network driver rejects a missing scope and target'
  assert_contains 'usage: firewall-network-clients.bash <tailnet|lan|internet> <target-ipv4> [target-ipv6]' "$(<"$NF_DRV_ERR")" 'the network driver prints usage'
  nf_run_driver "$driver" world 100.64.0.1
  assert_eq 64 "$NF_DRV_RC" 'the network driver rejects an unknown scope'
  nf_run_driver "$driver" tailnet 100.64.0.1 fd7a:115c:a1e0::1 extra
  assert_eq 64 "$NF_DRV_RC" 'the network driver rejects extra arguments'
  nf_run_driver "$driver" tailnet 300.1.1.1 fd7a:115c:a1e0::1
  assert_eq 64 "$NF_DRV_RC" 'the network driver rejects a malformed IPv4 target'
  nf_run_driver "$driver" tailnet 100.64.0.1 1::2::3
  assert_eq 64 "$NF_DRV_RC" 'the network driver rejects a malformed IPv6 target'
  nf_run_driver "$driver" tailnet 192.168.1.5 fd7a:115c:a1e0::1
  assert_eq 2 "$NF_DRV_RC" 'the network driver refuses a non-tailnet target in tailnet scope'
  assert_contains 'tailnet target-ipv4' "$(<"$NF_DRV_ERR")" 'the non-tailnet target refusal names the target'
  nf_run_driver "$driver" tailnet 100.64.0.1
  assert_eq 2 "$NF_DRV_RC" 'the network driver requires IPv6 in tailnet scope'
  assert_contains 'requires target-ipv6' "$(<"$NF_DRV_ERR")" 'the missing IPv6 refusal names the requirement'
  nf_run_driver "$driver" tailnet 100.64.0.1 fd00::1
  assert_eq 2 "$NF_DRV_RC" 'the network driver refuses a non-tailnet IPv6 target in tailnet scope'
  assert_contains 'tailnet target-ipv6' "$(<"$NF_DRV_ERR")" 'the non-tailnet IPv6 refusal names the target'
  local target
  for target in 127.0.0.1 0.0.0.0 169.254.1.1 224.0.0.1 255.255.255.255 100.64.0.1; do
    nf_run_driver "$driver" lan "$target"
    assert_eq 2 "$NF_DRV_RC" "the network driver refuses LAN target $target"
    assert_contains 'must be a LAN address' "$(<"$NF_DRV_ERR")" "the LAN target refusal names $target"
  done
  for target in ::1 fe80::1 ff02::1 fd7a:115c:a1e0::1; do
    nf_run_driver "$driver" lan 192.168.1.5 "$target"
    assert_eq 2 "$NF_DRV_RC" "the network driver refuses LAN IPv6 target $target"
    assert_contains 'must be outside' "$(<"$NF_DRV_ERR")" "the LAN IPv6 refusal names $target"
  done
  for target in 10.0.0.1 172.16.0.1 192.168.1.5 127.0.0.1 100.64.0.1; do
    nf_run_driver "$driver" internet "$target"
    assert_eq 2 "$NF_DRV_RC" "the network driver refuses internet target $target"
    assert_contains 'must be a public address' "$(<"$NF_DRV_ERR")" "the internet target refusal names $target"
  done
  for target in fc00::1 fd7a:115c:a1e0::1; do
    nf_run_driver "$driver" internet 8.8.8.8 "$target"
    assert_eq 2 "$NF_DRV_RC" "the network driver refuses internet IPv6 target $target"
    assert_contains 'must be a public address' "$(<"$NF_DRV_ERR")" "the internet IPv6 refusal names $target"
  done
}

t_51_62() {
  ca_fixture
  local driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-lan-client.bash target
  nf_run_driver "$driver"
  assert_eq 64 "$NF_DRV_RC" 'the LAN driver rejects a missing address'
  assert_contains 'usage: firewall-lan-client.bash <mac-lan-ipv4>' "$(<"$NF_DRV_ERR")" 'the LAN driver prints usage'
  nf_run_driver "$driver" --help
  assert_eq 64 "$NF_DRV_RC" 'the LAN driver help prints usage'
  nf_run_driver "$driver" 192.168.1.5 192.168.2.5
  assert_eq 64 "$NF_DRV_RC" 'the LAN driver rejects extra arguments'
  for target in 999.1.1.1 1.2.3 01.2.3.4; do
    nf_run_driver "$driver" "$target"
    assert_eq 64 "$NF_DRV_RC" "the LAN driver rejects malformed IPv4 $target"
  done
  for target in 127.0.0.1 0.0.0.0 169.254.1.1 224.0.0.1 255.255.255.255 100.64.0.1 100.127.255.254; do
    nf_run_driver "$driver" "$target"
    assert_eq 2 "$NF_DRV_RC" "the LAN driver refuses target $target"
    assert_contains 'firewall-lan-client:' "$(<"$NF_DRV_ERR")" "the LAN target refusal names $target"
  done
}

t_51_63() {
  ca_fixture
  local driver=$UG_REPO_ROOT/tests/proof-drivers/firewall-boot-gate.bash target
  nf_run_driver "$driver"
  assert_eq 64 "$NF_DRV_RC" 'the boot gate driver rejects a missing target'
  assert_contains 'usage: firewall-boot-gate.bash <target-ipv4> [target-ipv6]' "$(<"$NF_DRV_ERR")" 'the boot gate driver prints usage'
  nf_run_driver "$driver" 192.168.1.5 192.168.2.5 3
  assert_eq 64 "$NF_DRV_RC" 'the boot gate driver rejects extra arguments'
  nf_run_driver "$driver" 300.1.1.1
  assert_eq 64 "$NF_DRV_RC" 'the boot gate driver rejects a malformed IPv4 target'
  nf_run_driver "$driver" 192.168.1.5 1::2::3
  assert_eq 64 "$NF_DRV_RC" 'the boot gate driver rejects a malformed IPv6 target'
  for target in 127.0.0.1 0.0.0.0 169.254.1.1 224.0.0.1 255.255.255.255; do
    nf_run_driver "$driver" "$target"
    assert_eq 2 "$NF_DRV_RC" "the boot gate refuses target $target"
    assert_contains 'must not be' "$(<"$NF_DRV_ERR")" "the boot gate target refusal names $target"
  done
  for target in ::1 fe80::1 ff02::1; do
    nf_run_driver "$driver" 192.168.1.5 "$target"
    assert_eq 2 "$NF_DRV_RC" "the boot gate refuses IPv6 target $target"
    assert_contains 'must not be' "$(<"$NF_DRV_ERR")" "the boot gate IPv6 refusal names $target"
  done
  nf_run_driver env UG_FIREWALL_VERIFIED_MARKER=relative/path "$driver" 192.168.1.5
  assert_eq 77 "$NF_DRV_RC" 'the boot gate skips a relative marker path'
  assert_contains 'UG_FIREWALL_VERIFIED_MARKER must be an absolute path' "$(<"$NF_DRV_ERR")" 'the relative marker refusal names the marker'
  nf_run_driver env UG_FIREWALL_GATE_SECONDS=0 "$driver" 192.168.1.5
  assert_eq 77 "$NF_DRV_RC" 'the boot gate skips a zero gate interval'
  assert_contains 'UG_FIREWALL_GATE_SECONDS must be a positive integer' "$(<"$NF_DRV_ERR")" 'the zero gate interval is named'
  nf_run_driver env UG_FIREWALL_GATE_SECONDS=abc "$driver" 192.168.1.5
  assert_eq 77 "$NF_DRV_RC" 'the boot gate skips a non-numeric gate interval'
  nf_run_driver env UG_FIREWALL_GATE_DOWN_SECONDS=0 "$driver" 192.168.1.5
  assert_eq 77 "$NF_DRV_RC" 'the boot gate skips a zero down interval'
  assert_contains 'UG_FIREWALL_GATE_DOWN_SECONDS must be a positive integer' "$(<"$NF_DRV_ERR")" 'the zero down interval is named'
}

nf_scope_case() {
  local what=$1 expect=$2 needle=$3 expr=$4
  local file=$CA_T/nf-scope-case
  sed "$expr" "$CA_T/nf-scope-base" >"$file" || fail "cannot build the scope fixture: $what"
  nf_evidence_check "$file" "$expect" "$needle" "$what"
}

t_51_64() {
  ca_fixture
  local policy=$UG_REPO_ROOT/tests/proof-drivers/firewall-reboot-policy.bash restore=$UG_REPO_ROOT/tests/proof-drivers/firewall-boot-restore.bash
  nf_run_driver "$policy"
  assert_eq 64 "$NF_DRV_RC" 'the reboot policy driver rejects a missing mode'
  assert_contains 'usage: firewall-reboot-policy.bash <restored|loader-absent|policy-dropped>' "$(<"$NF_DRV_ERR")" 'the reboot policy driver prints usage'
  nf_run_driver "$policy" restored extra
  assert_eq 64 "$NF_DRV_RC" 'the reboot policy driver rejects extra arguments'
  nf_run_driver "$policy" bogus
  assert_eq 64 "$NF_DRV_RC" 'the reboot policy driver rejects an unknown mode'
  assert_contains 'usage: firewall-reboot-policy.bash <restored|loader-absent|policy-dropped>' "$(<"$NF_DRV_ERR")" 'the unknown reboot mode prints usage'
  nf_run_driver "$restore" extra
  assert_eq 64 "$NF_DRV_RC" 'the boot restore driver rejects extra arguments'
  assert_contains 'usage: firewall-boot-restore.bash' "$(<"$NF_DRV_ERR")" 'the boot restore driver prints usage'
}

t_51_65() {
  nf_probe_fixture
  local out=$CA_T/nf-owner.out err=$CA_T/nf-owner.err rc=0
  ug_firewall_prod_conf_check || fail 'a config owned by the trusted account is accepted'
  if ( ug_owner_of() { printf 'nobody:nogroup\n'; }; ug_firewall_prod_conf_check ); then
    fail 'a config with an untrusted owner is refused'
  fi
  if ( ug_owner_of() { printf 'root:wheel\n'; }; ug_firewall_prod_conf_check ); then
    :
  else
    fail 'a root-owned config is accepted'
  fi
  ( ug_owner_of() { printf 'nobody:nogroup\n'; }; ug_firewall_prod_probe ) >"$out" 2>"$err" || rc=$?
  assert_eq 77 "$rc" 'the probe refuses a config with an untrusted owner'
  assert_contains 'production firewall configuration is missing or differs' "$(<"$err")" 'the untrusted config owner is named as a config fault'
  [[ ! -s $out ]] || fail 'the untrusted config owner refusal prints no report'
}

t_51_66() {
  ca_fixture
  local input got
  input='p201
cnode
n*:22
p202
cudp
PUDP
n*:8377
p203
cgood
PTCP
n*:443'
  got=$(printf '%s\n' "$input" | ug_firewall_prod_parse_lsof tcp4) || fail 'parse tcp4 failed'
  assert_eq 'listener tcp4 *:443 203 good' "$got" 'the tcp4 parser skips an entry with no protocol field'
  got=$(printf '%s\n' "$input" | ug_firewall_prod_parse_lsof udp4) || fail 'parse udp4 failed'
  assert_eq 'listener udp4 *:8377 202 udp' "$got" 'the udp4 parser keeps the protocol-tagged UDP listener'
}

t_51_67() {
  ca_fixture
  nf_evidence_valid "$CA_T/nf-scope-base"
  nf_scope_case 'tailnet scope with a LAN IPv4 address' 1 'path address does not match scope' \
    's/^path tailnet 100\.64\.0\.1 4 tcp 22 allow$/path tailnet 192.168.1.5 4 tcp 22 allow/'
  nf_scope_case 'loopback scope with a public IPv4 address' 1 'path address does not match scope' \
    's/^path loopback 127\.0\.0\.1 4 tcp 22 allow$/path loopback 203.0.113.5 4 tcp 22 allow/'
  nf_scope_case 'LAN scope with a tailnet IPv4 address' 1 'path address does not match scope' \
    's/^path lan 192\.168\.1\.5 4 tcp 443 refused$/path lan 100.64.0.1 4 tcp 443 refused/'
  nf_scope_case 'LAN scope with a public IPv4 address' 1 'path address does not match scope' \
    's/^path lan 192\.168\.1\.5 4 tcp 443 refused$/path lan 203.0.113.5 4 tcp 443 refused/'
  nf_scope_case 'internet scope with a private IPv4 address' 1 'path address does not match scope' \
    's/^path internet 203\.0\.113\.5 4 tcp 443 refused$/path internet 192.168.1.5 4 tcp 443 refused/'
  nf_scope_case 'internet scope with a loopback IPv4 address' 1 'path address does not match scope' \
    's/^path internet 203\.0\.113\.5 4 tcp 443 refused$/path internet 127.0.0.1 4 tcp 443 refused/'
  nf_scope_case 'tailnet scope with a non-tailnet IPv6 address' 1 'path address does not match scope' \
    's/^path tailnet fd7a:115c:a1e0::1 6 tcp 22 allow$/path tailnet fd00::1 6 tcp 22 allow/'
  nf_scope_case 'LAN scope with a tailnet IPv6 address' 1 'path address does not match scope' \
    's/^path lan fd00::5 6 tcp 443 refused$/path lan fd7a:115c:a1e0::5 6 tcp 443 refused/'
  nf_scope_case 'internet scope with a ULA IPv6 address' 1 'path address does not match scope' \
    's/^path internet 2001:db8::5 6 tcp 443 refused$/path internet fd00::5 6 tcp 443 refused/'
  nf_scope_case 'internet scope with a loopback IPv6 address' 1 'path address does not match scope' \
    's/^path internet 2001:db8::5 6 tcp 443 refused$/path internet ::1 6 tcp 443 refused/'
  nf_scope_case 'loopback scope with a public IPv6 address' 1 'path address does not match scope' \
    's/^path loopback ::1 6 tcp 22 allow$/path loopback 2001:db8::1 6 tcp 22 allow/'
  nf_scope_case 'internet scope with an IPv4-mapped IPv6 address' 1 'path address does not match scope' \
    's/^path internet 2001:db8::5 6 tcp 443 refused$/path internet ::ffff:203.0.113.5 6 tcp 443 refused/'
  nf_scope_case 'loopback localhost IPv4 evidence' 0 '' \
    's/^path loopback 127\.0\.0\.1 4 tcp 22 allow$/path loopback localhost 4 tcp 22 allow/'
  nf_scope_case 'loopback localhost IPv6 evidence' 0 '' \
    's/^path loopback ::1 6 tcp 22 allow$/path loopback localhost 6 tcp 22 allow/'
  nf_scope_case 'expanded uppercase tailnet IPv6 evidence' 0 '' \
    's/^path tailnet fd7a:115c:a1e0::1 6 tcp 22 allow$/path tailnet FD7A:115C:A1E0:0:0:0:0:1 6 tcp 22 allow/'
  nf_scope_case 'scope mismatch timeout precedence' 124 'probe timed out; timeout is not closed' \
    's/^path internet 203\.0\.113\.5 4 tcp 443 refused$/path internet 192.168.1.5 4 tcp 443 timeout/'
}
