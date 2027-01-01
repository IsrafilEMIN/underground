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
#   are refused as arguments). The driver opens read-only TCP probes to ports
#   443, 22, 8377, 8378 and 9999 and UDP probes to ports 8377 and 8378 with
#   Socket.tcp connect_timeout 3. It PASSes only when every TCP connection and
#   every UDP datagram is actively refused by the host (ECONNREFUSED). A
#   timeout, unreachable error, UDP silence or unexpected reply is reported as
#   an unobserved or reachable path, never as isolation. Exit 77 prints skip
#   (not Darwin, root, missing Ruby or no route); exit 1 prints FAIL with the
#   accepted port or unobserved path. It never writes to the target.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C02.09
proof_name=external_connection_refused

# shellcheck source=tests/proof-lib/drivers.bash
source "${BASH_SOURCE[0]%/*}/../proof-lib/drivers.bash" || exit 70
# shellcheck source=tests/proof-lib/firewall.bash
source "${BASH_SOURCE[0]%/*}/../proof-lib/firewall.bash" || exit 70
skip() {
  driver_skip "$case_name" "$proof_name" "$1" 'UG_FIREWALL_LAN_IP=<production Mac LAN IPv4> tests/proof-drivers/firewall-lan-client.bash <mac-lan-ipv4>'
}
die() {
  driver_die "$case_name" "$proof_name" "$1"
}
usage() {
  printf 'usage: firewall-lan-client.bash <mac-lan-ipv4>\n' >&2
  exit 64
}
reject() {
  printf 'firewall-lan-client: %s\n' "$1" >&2
  exit 2
}

trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# == 1)) || usage
case $1 in
  -h|--help) usage ;;
esac
target=$1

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
route_reaches "$target" || skip "no route to LAN target $target"

result=$(/usr/bin/ruby -rsocket -e '
  host = ARGV[0]
  failures = []
  [443, 22, 8377, 8378, 9999].each do |port|
    status =
      begin
        sock = Socket.tcp(host, port, connect_timeout: 3)
        sock.close
        "accepted"
      rescue Errno::ECONNREFUSED
        "refused"
      rescue Errno::ECONNRESET, Errno::ETIMEDOUT, Errno::EHOSTUNREACH,
             Errno::ENETUNREACH, Errno::EHOSTDOWN, Errno::ENETDOWN,
             Errno::EADDRNOTAVAIL
        "unreachable"
      rescue StandardError => e
        if e.class.name =~ /Timeout/
          "unreachable"
        else
          "error #{e.class}: #{e.message}"
        end
      end
    if status == "accepted"
      failures << "accepted tcp #{port}"
    elsif status != "refused"
      failures << "tcp #{port} was #{status}; not refused by the host"
    end
  end
  [8377, 8378].each do |port|
    outcome = nil
    udp = nil
    begin
      udp = UDPSocket.new
      udp.connect(host, port)
      udp.send("", 0)
      if IO.select([udp], nil, nil, 0.5)
        begin
          udp.recv_nonblock(64)
          outcome = "response"
        rescue IO::WaitReadable
          outcome = "silent"
        rescue Errno::ECONNREFUSED
          outcome = "refused"
        rescue StandardError => e
          outcome = e.class.name =~ /ECONNREFUSED/ ? "refused" : "error #{e.class}: #{e.message}"
        end
      else
        begin
          udp.send("", 0)
          udp.recv_nonblock(64)
          outcome = "response"
        rescue IO::WaitReadable
          outcome = "silent"
        rescue Errno::ECONNREFUSED
          outcome = "refused"
        rescue StandardError => e
          outcome = e.class.name =~ /ECONNREFUSED/ ? "refused" : "error #{e.class}: #{e.message}"
        end
      end
    rescue Errno::ECONNREFUSED
      outcome = "refused"
    rescue Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EHOSTDOWN,
           Errno::ENETDOWN, Errno::EADDRNOTAVAIL, Errno::ETIMEDOUT
      outcome = "unreachable"
    rescue StandardError => e
      outcome = e.class.name =~ /Timeout/ ? "unreachable" : "error #{e.class}: #{e.message}"
    ensure
      udp.close if udp && !udp.closed?
    end
    if outcome == "response"
      failures << "udp #{port} answered outside the tailnet"
    elsif outcome != "refused"
      failures << "udp #{port} was #{outcome}; silence or upstream block is not proof of refusal"
    end
  end
  if failures.empty?
    exit 0
  else
    puts failures.join("; ")
    exit 1
  end
' "$target" 2>&1)
src=$?
if (( src == 1 )); then
  port=$(printf '%s\n' "$result" | sed -n 's/^accepted tcp //p' | head -n 1)
  if [[ -n $port ]]; then
    die "external connection accepted on tcp $port"
  fi
  die "outside path not proven refused: $result"
fi
(( src == 0 )) || die "network probe exited $src: $result"

printf 'PASS %s %s\n' "$case_name" "$proof_name"
