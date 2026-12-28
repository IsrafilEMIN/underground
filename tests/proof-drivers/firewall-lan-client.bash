#!/bin/bash
# Case C02.09 external_connection_refused
# External read-only LAN proof driver for the production firewall.
#
# Usage:
#   firewall-lan-client.bash <mac-lan-ipv4>
#
# External trigger and preconditions:
#   On a disposable Mac install the production account and firewall
#   (ug-setup install). From a separate non-root Mac on the same LAN, run this
#   driver with the production Mac's real LAN IPv4 address (loopback,
#   unspecified, link-local, Tailscale 100.64/10 and multicast/reserved ranges
#   are refused as arguments). The driver opens read-only TCP connections to
#   port 443 and then port 22 with Socket.tcp connect_timeout 3 and PASSes only
#   when every attempt is refused, times out, or has no route. Any accepted
#   connection prints FAIL with the accepted tcp port. Exit 77 prints skip
#   (not Darwin, root, missing Ruby). It never writes to the target.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C02.09
proof_name=external_connection_refused

skip() {
  printf 'skip %s %s: %s; external proof trigger: UG_FIREWALL_LAN_IP=<production Mac LAN IPv4> tests/proof-drivers/firewall-lan-client.bash <mac-lan-ipv4>\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: firewall-lan-client.bash <mac-lan-ipv4>\n' >&2
  exit 64
}
reject() {
  printf 'firewall-lan-client: %s\n' "$1" >&2
  exit 2
}

work=''
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    case $work in
      */ug-firewall-lan-client.*) rm -rf -- "$work" 2>/dev/null || true ;;
    esac
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# == 1)) || usage
case $1 in
  -h|--help) usage ;;
esac
target=$1

valid_ipv4() {
  local ip=$1 a
  [[ $ip =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for a in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"; do
    [[ $a == 0 || $a != 0* ]] || return 1
    (( 10#$a <= 255 )) || return 1
  done
  return 0
}
valid_ipv4 "$target" || usage

IFS=. read -r o1 o2 o3 o4 <<<"$target"
(( 10#$o1 == 127 )) && reject 'target must not be loopback 127.0.0.0/8'
(( 10#$o1 == 0 )) && reject 'target must not be unspecified 0.0.0.0/8'
(( 10#$o1 >= 224 )) && reject 'target must not be multicast or reserved 224.0.0.0/4'
(( 10#$o1 == 169 && 10#$o2 == 254 )) && reject 'target must not be link-local 169.254.0.0/16'
(( 10#$o1 == 100 && 10#$o2 >= 64 && 10#$o2 <= 127 )) && reject 'target must not be Tailscale 100.64.0.0/10'

[[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] || skip 'run on macOS'
[[ ${EUID:-$(/usr/bin/id -u)} -ne 0 ]] || skip 'run as a non-root LAN Mac account'
[[ -x /usr/bin/ruby ]] || skip 'system Ruby is not available'

script=${BASH_SOURCE[0]}
[[ $script == */* ]] || script=./$script
repo=$(CDPATH='' cd -P "${script%/*}/../.." && pwd -P) || reject 'cannot find the source tree'
[[ -f $repo/core/lib/firewall.bash ]] || reject 'core/lib/firewall.bash is missing'

result=$(/usr/bin/ruby -rsocket -e '
  host = ARGV[0]
  accepted = nil
  error = nil
  [443, 22].each do |port|
    begin
      sock = Socket.tcp(host, port, connect_timeout: 3)
      sock.close
      accepted = port
      break
    rescue Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ETIMEDOUT,
           Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EHOSTDOWN,
           Errno::ENETDOWN, Errno::EADDRNOTAVAIL
      next
    rescue StandardError => e
      if e.class.name =~ /Timeout/
        next
      else
        error = "#{e.class}: #{e.message}"
        break
      end
    end
  end
  if accepted
    puts "accepted #{accepted}"
    exit 1
  elsif error
    puts "error #{error}"
    exit 2
  else
    exit 0
  end
' "$target" 2>&1)
src=$?
if (( src == 1 )); then
  port=$(printf '%s\n' "$result" | sed -n 's/^accepted //p' | head -n 1)
  [[ -n $port ]] || port='unknown'
  die "external connection accepted on tcp $port"
fi
if (( src == 2 )); then
  die "network probe failed: $result"
fi
(( src == 0 )) || die "network probe exited $src: $result"

printf 'PASS %s %s\n' "$case_name" "$proof_name"
