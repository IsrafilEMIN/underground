# shellcheck shell=bash

expected_rules() {
  cat <<'EOF'
pass in quick on lo0 all
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 22
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 22
pass in quick inet proto udp from 100.64.0.0/10 to 100.64.0.0/10 port 8377
pass in quick inet6 proto udp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8377
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 443
pass in quick inet proto tcp from 100.64.0.0/10 to 100.64.0.0/10 port 8443
pass in quick inet6 proto tcp from fd7a:115c:a1e0::/48 to fd7a:115c:a1e0::/48 port 8443
block return in quick proto tcp from any to any port 22
block return in quick proto udp from any to any port 8377
block return in quick proto tcp from any to any port 443
block return in quick proto tcp from any to any port 8443
block return in quick all
EOF
}

normalize_rules() {
  sed 's/port = /port /g; s/[[:space:]]*$//; s/ flags S\/SA keep state$//; s/ keep state$//' | sed '/^[[:space:]]*$/d'
}

contains() {
  case $2 in
    *"$1"*) return 0 ;;
    *) return 1 ;;
  esac
}

line_equals() {
  printf '%s\n' "$2" | awk -v want="$1" '
    { line = $0; sub(/^[[:space:]]+/, "", line); sub(/[[:space:]]+$/, "", line); if (line == want) found = 1 }
    END { exit !found }
  '
}

route_reaches() {
  local addr=$1 family=${2:-4} out
  if [[ $family == 6 ]]; then
    out=$(/sbin/route -n get -inet6 "$addr" 2>/dev/null) || return 1
  else
    out=$(/sbin/route -n get "$addr" 2>/dev/null) || return 1
  fi
  printf '%s\n' "$out" | grep -q 'interface:'
}

valid_ipv4() {
  local ip=$1 a
  [[ $ip =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for a in "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}"; do
    [[ $a == 0 || $a != 0* ]] || return 1
    (( 10#$a <= 255 )) || return 1
  done
  return 0
}

firewall_ruby_addresses() {
  cat <<'RUBY'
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
RUBY
}
