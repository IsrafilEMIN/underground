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
#                tailnet IPv4 (100.64.0.0/10) and its tailnet IPv6
#                (fd7a:115c:a1e0::/48), both required. Expects TCP 22 and TCP
#                443 accepted, TCP 8377, 8378 and 9999 refused, UDP 8378
#                refused, and UDP 8377 reachable without a host refusal.
#     lan      - client on the same LAN; target is the target Mac's LAN IPv4
#                and optionally its LAN IPv6. Expects TCP 22, 443, 8377, 8378
#                and 9999 refused, and UDP 8377 and 8378 refused by the host.
#     internet - client outside the tailnet and LAN; target is the target
#                Mac's public IPv4 and optionally its public IPv6. Expects TCP
#                22, 443, 8377, 8378 and 9999 refused, and UDP 8377 and 8378
#                refused by the host.
#   Loopback, unspecified, link-local, multicast, reserved, private (internet
#   scope) and tailnet (lan scope) targets are refused before any probe. A
#   timeout, unreachable error or UDP silence is never counted as proof of
#   refusal; it is reported open for retry.
#   Exit 0 prints PASS, exit 77 prints skip (not Darwin, root, missing Ruby or
#   no route to target), exit 2 prints a refused target, exit 64 prints usage,
#   and exit 1 prints FAIL with the port decision that violated the policy.
#
# The driver only opens read-only TCP and UDP probes from the client with
# Socket.tcp connect_timeout 3 and no payload beyond an empty datagram. It
# never writes to the target and has no persistent local side effects.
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
reject() {
  printf 'firewall-network-clients: %s\n' "$1" >&2
  exit 2
}

trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# >= 2 && $# <= 3)) || usage
scope=$1
target4=$2
target6=${3:-}
case $scope in tailnet|lan|internet) ;; *) usage ;; esac

[[ -x /usr/bin/ruby ]] || skip 'system Ruby is not available'
validation=$(/usr/bin/ruby -ripaddr -rsocket -e '
  scope, v4, v6 = ARGV
  tailnet4 = IPAddr.new("100.64.0.0/10")
  tailnet6 = IPAddr.new("fd7a:115c:a1e0::/48", Socket::AF_INET6)
  private4 = [IPAddr.new("10.0.0.0/8"), IPAddr.new("172.16.0.0/12"),
              IPAddr.new("192.168.0.0/16")]
  ula6 = IPAddr.new("fc00::/7", Socket::AF_INET6)
  def parse_addr(text, family)
    return nil if text.empty? || text.include?(".") && family == Socket::AF_INET6
    IPAddr.new(text, family)
  rescue IPAddr::InvalidAddressError, ArgumentError
    nil
  end
  def blocked4?(addr)
    o = addr.to_s.split(".").map(&:to_i)
    o[0] == 0 || o[0] == 127 || o[0] >= 224 || (o[0] == 169 && o[1] == 254)
  end
  def blocked6?(addr)
    [IPAddr.new("::/128", Socket::AF_INET6),
     IPAddr.new("::1/128", Socket::AF_INET6),
     IPAddr.new("fe80::/10", Socket::AF_INET6),
     IPAddr.new("ff00::/8", Socket::AF_INET6)].any? { |net| net.include?(addr) }
  end
  a4 = parse_addr(v4, Socket::AF_INET)
  exit 64 unless a4
  a6 = nil
  unless v6.empty?
    a6 = parse_addr(v6, Socket::AF_INET6)
    exit 64 unless a6
  end
  if scope == "tailnet"
    puts "tailnet target-ipv4 #{v4} is outside 100.64.0.0/10" unless tailnet4.include?(a4)
    exit 2 unless tailnet4.include?(a4)
    if a6.nil?
      puts "tailnet scope requires target-ipv6 in fd7a:115c:a1e0::/48"
      exit 2
    end
    unless tailnet6.include?(a6)
      puts "tailnet target-ipv6 #{v6} is outside fd7a:115c:a1e0::/48"
      exit 2
    end
  elsif scope == "lan"
    if blocked4?(a4) || tailnet4.include?(a4)
      puts "lan target-ipv4 #{v4} must be a LAN address outside loopback, link-local, multicast, reserved and tailnet ranges"
      exit 2
    end
    if a6 && (blocked6?(a6) || tailnet6.include?(a6))
      puts "lan target-ipv6 #{v6} must be outside loopback, link-local, multicast, reserved and tailnet ranges"
      exit 2
    end
  else
    if blocked4?(a4) || tailnet4.include?(a4) || private4.any? { |net| net.include?(a4) }
      puts "internet target-ipv4 #{v4} must be a public address"
      exit 2
    end
    if a6 && (blocked6?(a6) || tailnet6.include?(a6) || ula6.include?(a6))
      puts "internet target-ipv6 #{v6} must be a public address"
      exit 2
    end
  end
  exit 0
' "$scope" "$target4" "$target6" 2>&1)
vrc=$?
if (( vrc == 64 )); then usage; fi
if (( vrc == 2 )); then reject "$validation"; fi
(( vrc == 0 )) || die "target validation failed: $validation"

route_reaches() {
  local addr=$1 family=$2 out
  if [[ $family == 6 ]]; then
    out=$(/sbin/route -n get -inet6 "$addr" 2>/dev/null) || return 1
  else
    out=$(/sbin/route -n get "$addr" 2>/dev/null) || return 1
  fi
  printf '%s\n' "$out" | grep -q 'interface:'
}

[[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] || skip 'run on macOS'
[[ ${EUID:-$(/usr/bin/id -u)} -ne 0 ]] || skip 'run as a non-root client account'
route_reaches "$target4" 4 || skip "no route to IPv4 target $target4"
if [[ -n $target6 ]]; then
  route_reaches "$target6" 6 || skip "no route to IPv6 target $target6"
fi

result=''
if ! result=$(/usr/bin/ruby -rsocket -e '
  scope, v4, v6 = ARGV
  hosts = [["ipv4", v4]]
  hosts << ["ipv6", v6] unless v6.empty?
  tcp_ports = [22, 443, 8377, 8378, 9999]
  udp_ports = [8377, 8378]
  tailnet = scope == "tailnet"
  failures = []
  hosts.each do |label, host|
    tcp_ports.each do |port|
      expected_accept = tailnet && [22, 443].include?(port)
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
      if status.start_with?("error")
        failures << "#{label} tcp #{port} probe error: #{status}"
      elsif expected_accept
        failures << "tailnet #{label} tcp #{port} was #{status}, expected accepted" unless status == "accepted"
      elsif status == "accepted"
        failures << "connection accepted on tcp #{port} (#{label} #{host}) outside the approved policy"
      elsif status != "refused"
        failures << "tcp #{port} on #{label} #{host} was #{status}; not refused by the host"
      end
    end
    udp_ports.each do |port|
      outcome = nil
      udp = nil
      begin
        udp = label == "ipv6" ? UDPSocket.new(Socket::AF_INET6) : UDPSocket.new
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
      if tailnet && port == 8377
        if outcome == "refused" || outcome == "unreachable" || outcome.start_with?("error")
          failures << "tailnet #{label} udp 8377 was #{outcome}"
        end
      elsif outcome == "response"
        failures << "udp #{port} answered outside the approved policy (#{label} #{host})"
      elsif outcome != "refused"
        failures << "udp #{port} on #{label} #{host} was #{outcome}; silence or upstream block is not proof of refusal"
      end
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
