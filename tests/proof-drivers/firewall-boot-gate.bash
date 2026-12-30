#!/bin/bash
# Case C02.08 no_accept_before_anchor_verified
# External read-only boot-time client observer for the production firewall.
#
# Usage:
#   firewall-boot-gate.bash <target-ipv4> [target-ipv6]
#
# External trigger and preconditions:
#   On a disposable target Mac install the production account and firewall
#   (ug-setup install). On a separate non-root macOS client Mac with a route
#   to the target, remove any stale marker (UG_FIREWALL_VERIFIED_MARKER,
#   default ${TMPDIR:-/tmp}/ug-firewall-anchor-verified) and start this
#   observer BEFORE rebooting the target:
#     UG_FIREWALL_VERIFIED_MARKER=/path/marker \
#       tests/proof-drivers/firewall-boot-gate.bash <target-ipv4> [target-ipv6] &
#   Loopback, unspecified, link-local, multicast and reserved targets are
#   refused before any probe. The observer waits until every TCP probe to
#   ports 22, 443, 8377, 8378 and 9999 stops getting either an accept or an
#   active refusal (two consecutive polls must be unreachable or timed out),
#   then records every accept timestamp after that point. After the target
#   boots, the operator verifies on the target that
#   "pfctl -a com.apple/opt-underground-prod -sr" equals the 11 approved rules
#   and "launchctl print system/underground.firewall-production" shows the
#   loaded job, then creates the marker on the client host (touch "$marker").
#   The marker mtime is the anchor-verified checkpoint. The driver PASSes only
#   when the marker appears as a plain file, the target was observed reachable
#   on TCP after it went down, and no TCP accept happened at or before that
#   checkpoint; any accept before the checkpoint, a missing marker or an
#   unobserved target within UG_FIREWALL_GATE_SECONDS (default 120) fails. Exit
#   77 prints skip (not Darwin, root, missing Ruby, no route, stale marker or
#   bad timeout/marker). The observer never writes to the target.
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

case_name=C02.08
proof_name=no_accept_before_anchor_verified

skip() {
  printf 'skip %s %s: %s; external proof trigger: tests/proof-drivers/firewall-boot-gate.bash <target-ipv4> [target-ipv6]\n' "$case_name" "$proof_name" "$1" >&2
  exit 77
}
die() {
  printf 'FAIL %s %s: %s\n' "$case_name" "$proof_name" "$1" >&2
  exit 1
}
usage() {
  printf 'usage: firewall-boot-gate.bash <target-ipv4> [target-ipv6]\n' >&2
  exit 64
}
reject() {
  printf 'firewall-boot-gate: %s\n' "$1" >&2
  exit 2
}

trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# >= 1 && $# <= 2)) || usage
target4=$1
target6=${2:-}

[[ -x /usr/bin/ruby ]] || skip 'system Ruby is not available'
validation=$(/usr/bin/ruby -ripaddr -rsocket -e '
  v4, v6 = ARGV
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
  if blocked4?(a4)
    puts "target-ipv4 #{v4} must not be loopback, unspecified, link-local, multicast or reserved"
    exit 2
  end
  if a6 && blocked6?(a6)
    puts "target-ipv6 #{v6} must not be loopback, unspecified, link-local or multicast"
    exit 2
  end
  exit 0
' "$target4" "$target6" 2>&1)
vrc=$?
if (( vrc == 64 )); then usage; fi
if (( vrc == 2 )); then reject "$validation"; fi
(( vrc == 0 )) || die "target validation failed: $validation"

marker=${UG_FIREWALL_VERIFIED_MARKER:-${TMPDIR:-/tmp}/ug-firewall-anchor-verified}
while [[ $marker == */ && $marker != / ]]; do marker=${marker%/}; done
[[ -n $marker && $marker == /* ]] || skip 'UG_FIREWALL_VERIFIED_MARKER must be an absolute path'
gate_seconds=${UG_FIREWALL_GATE_SECONDS:-120}
down_seconds=${UG_FIREWALL_GATE_DOWN_SECONDS:-90}
[[ $gate_seconds =~ ^[1-9][0-9]*$ ]] || skip 'UG_FIREWALL_GATE_SECONDS must be a positive integer'
[[ $down_seconds =~ ^[1-9][0-9]*$ ]] || skip 'UG_FIREWALL_GATE_DOWN_SECONDS must be a positive integer'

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
[[ ! -e $marker && ! -L $marker ]] || skip "verification marker $marker already exists; remove it before the proof"

result=''
if ! result=$(/usr/bin/ruby -rsocket -e '
  v4, v6, marker, gate_limit, down_limit = ARGV
  gate_limit = gate_limit.to_f
  down_limit = down_limit.to_f
  hosts = [["ipv4", v4]]
  hosts << ["ipv6", v6] unless v6.empty?
  ports = [22, 443, 8377, 8378, 9999]
  def probe(host, port)
    sock = Socket.tcp(host, port, connect_timeout: 1)
    sock.close
    :accepted
  rescue Errno::ECONNREFUSED, Errno::ECONNRESET
    :refused
  rescue Errno::ETIMEDOUT, Errno::EHOSTUNREACH, Errno::ENETUNREACH,
         Errno::EHOSTDOWN, Errno::ENETDOWN, Errno::EADDRNOTAVAIL
    :unreachable
  rescue StandardError => e
    raise unless e.class.name =~ /Timeout/
    :unreachable
  end
  down_start = Time.now.to_f
  down_streak = 0
  loop do
    states = []
    hosts.each do |_label, host|
      ports.each { |port| states << probe(host, port) }
    end
    if states.any? { |s| s == :accepted || s == :refused }
      down_streak = 0
    else
      down_streak += 1
    end
    break if down_streak >= 2
    if Time.now.to_f - down_start > down_limit
      puts "target did not go down within #{down_limit.to_i} s; reboot the target after starting the observer"
      exit 1
    end
    sleep 0.5
  end
  window_start = Time.now.to_f
  accepts = []
  host_up = false
  loop do
    hosts.each do |label, host|
      ports.each do |port|
        state = probe(host, port)
        if state == :accepted
          accepts << [Time.now.to_f, label, host, port]
          host_up = true
        elsif state == :refused
          host_up = true
        end
      end
    end
    if File.exist?(marker) || File.symlink?(marker)
      stat = File.lstat(marker)
      unless stat.file? && !stat.symlink?
        puts "verification marker #{marker} is not a plain file"
        exit 1
      end
      if host_up
        marker_time = stat.mtime.to_f
        early = accepts.select { |t, _label, _host, _port| t <= marker_time }
        unless early.empty?
          t, label, host, port = early.first
          puts "accept before anchor verified: tcp #{port} on #{host} (#{label}) at #{format("%.3f", t)} before marker #{format("%.3f", marker_time)}"
          exit 1
        end
        exit 0
      end
    end
    if Time.now.to_f - window_start > gate_limit
      if File.exist?(marker) || File.symlink?(marker)
        puts "anchor verification marker #{marker} appeared but the target was not observed reachable on TCP within #{gate_limit.to_i} s"
      elsif accepts.empty?
        puts "anchor verification marker #{marker} was not created within #{gate_limit.to_i} s"
      else
        t, label, host, port = accepts.first
        puts "no anchor verification marker within #{gate_limit.to_i} s; target accepted tcp #{port} on #{host} (#{label}) at #{format("%.3f", t)}"
      end
      exit 1
    end
    sleep 0.5
  end
' "$target4" "$target6" "$marker" "$gate_seconds" "$down_seconds" 2>&1); then
  die "$result"
fi

printf 'PASS %s %s\n' "$case_name" "$proof_name"
