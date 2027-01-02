# shellcheck shell=bash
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
      tcp:8443) ;;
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
