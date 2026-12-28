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
#   The observer waits until the target goes down (two consecutive polls with
#   no accepted TCP 22/443/8377 connection), then polls TCP 22, TCP 443 and
#   TCP 8377 with connect_timeout 1 and records every accept timestamp.
#   After the target boots, the operator verifies on the target that
#   "pfctl -a com.apple/opt-underground-prod -sr" equals the 11 approved rules
#   and "launchctl print system/underground.firewall-production" shows the
#   loaded job, then creates the marker on the client host (touch "$marker").
#   The marker mtime is the anchor-verified checkpoint. The driver PASSes only
#   when the marker appears and no TCP accept happened at or before that
#   checkpoint; any accept before the checkpoint or a missing marker within
#   UG_FIREWALL_GATE_SECONDS (default 120) fails. Exit 77 prints skip (not
#   Darwin, root, missing Ruby, no route, stale marker or bad timeout/marker).
#   The observer never writes to the target.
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

work=''
cleanup() {
  if [[ -n ${work:-} && -d $work ]]; then
    case $work in
      */ug-firewall-boot-gate.*) rm -rf -- "$work" 2>/dev/null || true ;;
    esac
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

(($# >= 1 && $# <= 2)) || usage
target4=$1
target6=${2:-}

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

marker=${UG_FIREWALL_VERIFIED_MARKER:-${TMPDIR:-/tmp}/ug-firewall-anchor-verified}
while [[ $marker == */ && $marker != / ]]; do marker=${marker%/}; done
[[ -n $marker && $marker == /* ]] || skip 'UG_FIREWALL_VERIFIED_MARKER must be an absolute path'
gate_seconds=${UG_FIREWALL_GATE_SECONDS:-120}
down_seconds=${UG_FIREWALL_GATE_DOWN_SECONDS:-90}
[[ $gate_seconds =~ ^[1-9][0-9]*$ ]] || skip 'UG_FIREWALL_GATE_SECONDS must be a positive integer'
[[ $down_seconds =~ ^[1-9][0-9]*$ ]] || skip 'UG_FIREWALL_GATE_DOWN_SECONDS must be a positive integer'

[[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] || skip 'run on macOS'
[[ ${EUID:-$(/usr/bin/id -u)} -ne 0 ]] || skip 'run as a non-root client account'
[[ -x /usr/bin/ruby ]] || skip 'system Ruby is not available'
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
  ports = [22, 443, 8377]
  def tcp_accepted?(host, port, timeout)
    sock = Socket.tcp(host, port, connect_timeout: timeout)
    sock.close
    true
  rescue Errno::ECONNREFUSED, Errno::ECONNRESET, Errno::ETIMEDOUT,
         Errno::EHOSTUNREACH, Errno::ENETUNREACH, Errno::EHOSTDOWN,
         Errno::ENETDOWN, Errno::EADDRNOTAVAIL
    false
  rescue StandardError => e
    if e.class.name =~ /Timeout/
      false
    else
      raise
    end
  end
  down_start = Time.now.to_f
  down_streak = 0
  loop do
    any_accept = false
    hosts.each do |_label, host|
      ports.each do |port|
        any_accept = true if tcp_accepted?(host, port, 1)
      end
    end
    if any_accept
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
  loop do
    hosts.each do |label, host|
      ports.each do |port|
        if tcp_accepted?(host, port, 1)
          accepts << [Time.now.to_f, label, host, port]
        end
      end
    end
    if File.exist?(marker)
      marker_time = File.mtime(marker).to_f
      early = accepts.select { |t, _label, _host, _port| t <= marker_time }
      unless early.empty?
        t, label, host, port = early.first
        puts "accept before anchor verified: tcp #{port} on #{host} (#{label}) at #{format("%.3f", t)} before marker #{format("%.3f", marker_time)}"
        exit 1
      end
      exit 0
    end
    if Time.now.to_f - window_start > gate_limit
      if accepts.empty?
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
