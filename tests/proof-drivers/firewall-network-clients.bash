#!/bin/bash
# Case C02.01 tailnet_three_ports_only_local_listeners_closed
# External read-only client proof driver for the production firewall.
#
# Usage:
#   firewall-network-clients.bash <tailnet|lan|internet> <target-ipv4> [target-ipv6]
#
# External trigger and preconditions:
#   On a disposable Mac install the production account and firewall
#   (ug-setup install). On a separate non-root macOS client Mac that has a
#   route to the target, run this driver as a non-root user:
#     tailnet  - client joined to the same tailnet; target is the target Mac's
#                tailnet IPv4 (100.64.0.0/10) and optionally its
#                fd7a:115c:a1e0::/48 IPv6. Expects TCP 22 and TCP 443 accepted,
#                TCP 9999 and TCP 8378 refused or timed out, and UDP 8377
#                reachable (best effort).
#     lan      - client on the same LAN; target is the target Mac's LAN IPv4.
#                Expects TCP 22 and TCP 443 refused or timed out, and UDP 8377
#                blocked or silent (best effort).
#     internet - client outside the tailnet and LAN; target is the target Mac's
#                public IPv4. Expects TCP 22 and TCP 443 refused or timed out,
#                and UDP 8377 blocked or silent (best effort).
#   Exit 0 prints PASS, exit 77 prints skip (not Darwin, root, missing Ruby or
#   no route to target), exit 1 prints FAIL with the port decision that
#   violated the expected policy.
#
# The driver only opens read-only TCP and UDP probes from the client with
# Socket.tcp connect_timeout 3. It never writes to the target and has no
# persistent local side effects.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C02.01
proof_name=tailnet_three_ports_only_local_listeners_closed

skip() {
  printf 'skip %s %s: %s; external proof trigger: tests/proof-drivers/firewall-network-clients.bash <tailnet|lan|internet> <target-ipv4> [target-ipv6]\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: firewall-network-clients.bash <tailnet|lan|internet> <target-ipv4> [target-ipv6]\n' >&2
  exit 64
}

work=''
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    case $work in
      */ug-firewall-network-clients.*) rm -rf -- "$work" 2>/dev/null || true ;;
    esac
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# >= 2 && $# <= 3)) || usage
scope=$1
target4=$2
target6=${3:-}
case $scope in tailnet|lan|internet) ;; *) usage ;; esac

valid_ipv4() {
  local ip=$1 a
  [[ $ip =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for a in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"; do
    [[ $a == 0 || $a != 0* ]] || return 1
    (( 10#$a <= 255 )) || return 1
  done
  return 0
}
valid_ipv6() {
  local ip=$1
  [[ -n $ip && $ip == *:* && $ip =~ ^[0-9A-Fa-f:.]+$ ]] || return 1
  return 0
}
route_reaches() {
  local addr=$1 family=$2 out
  if [[ $family == 6 ]]; then
    out=$(/sbin/route -n get -inet6 "$addr" 2>/dev/null) || return 1
  else
    out=$(/sbin/route -n get "$addr" 2>/dev/null) || return 1
  fi
  printf '%s\n' "$out" | grep -q 'interface:'
}

valid_ipv4 "$target4" || usage
if [[ -n $target6 ]]; then
  valid_ipv6 "$target6" || usage
fi

[[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] || skip 'run on macOS'
[[ ${EUID:-$(/usr/bin/id -u)} -ne 0 ]] || skip 'run as a non-root client account'
[[ -x /usr/bin/ruby ]] || skip 'system Ruby is not available'
route_reaches "$target4" 4 || skip "no route to IPv4 target $target4"
if [[ -n $target6 ]]; then
  route_reaches "$target6" 6 || skip "no route to IPv6 target $target6"
fi

result=''
if ! result=$(/usr/bin/ruby -rsocket -e '
  scope, v4, v6 = ARGV
  targets = [["ipv4", v4]]
  targets << ["ipv6", v6] unless v6.nil? || v6.empty?
  failures = []
  probe_ports = scope == "tailnet" ? [22, 443, 9999, 8378] : [22, 443]
  targets.each do |label, host|
    probe_ports.each do |port|
      status =
        begin
          sock = Socket.tcp(host, port, connect_timeout: 3)
          sock.close
          "accepted"
        rescue Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ETIMEDOUT,
               Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EHOSTDOWN,
               Errno::ENETDOWN, Errno::EADDRNOTAVAIL
          "closed"
        rescue StandardError => e
          if e.class.name =~ /Timeout/
            "closed"
          else
            "error #{e.class}: #{e.message}"
          end
        end
      expect_accept = (scope == "tailnet" && [22, 443].include?(port))
      if status.start_with?("error")
        failures << "#{label} tcp #{port} probe error: #{status}"
      elsif expect_accept && status != "accepted"
        failures << "tailnet #{label} tcp #{port} was #{status}, expected accepted"
      elsif !expect_accept && status == "accepted"
        failures << "external connection accepted on tcp #{port} (#{label} #{host})"
      end
    end
    udp = nil
    begin
      udp = label == "ipv6" ? UDPSocket.new(Socket::AF_INET6) : UDPSocket.new
      udp.connect(host, 8377)
      udp.send("", 0)
      sleep 0.2
      outcome =
        begin
          udp.recv_nonblock(16)
          "response"
        rescue IO::WaitReadable
          "silent"
        rescue Errno::ECONNREFUSED
          "refused"
        rescue StandardError
          "unknown"
        end
      if scope == "tailnet"
        failures << "tailnet #{label} udp 8377 refused" if outcome == "refused"
      elsif outcome == "response"
        failures << "udp 8377 answered outside the tailnet (#{label} #{host})"
      end
    rescue StandardError
      nil
    ensure
      udp.close if udp && !udp.closed?
    end
  end
  if failures.empty?
    exit 0
  else
    puts failures.join("; ")
    exit 1
  end
' "$scope" "$target4" "$target6" 2>&1); then
  die "$result"
fi

printf 'PASS %s %s\n' "$case_name" "$proof_name"
