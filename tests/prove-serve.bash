# shellcheck shell=bash
PS_SERVE_PID=''
PS_SERVE_PREFLIGHT_DONE=0
PS_SERVE_STARTED=0
ps_serve_tailscale() {
  local p
  for p in $(type -P tailscale 2>/dev/null) /Applications/Tailscale.app/Contents/MacOS/Tailscale /opt/homebrew/bin/tailscale /usr/local/bin/tailscale; do
    [[ -f $p && -x $p ]] && { printf '%s\n' "$p"; return 0; }
  done
  return 1
}
ps_serve_busy_ports() {
  local out
  out=$(/usr/bin/timeout 10 /usr/sbin/netstat -an -p tcp 2>/dev/null) || return 1
  printf '%s\n' "$out" | /usr/bin/awk '$6 == "LISTEN" { a=$4; sub(/^.*[.:]/, "", a); if (a ~ /^[0-9]+$/) print a }' | /usr/bin/sort -un | /usr/bin/tr '\n' ','
}
ps_serve_listener_addrs() {
  local out
  out=$(/usr/bin/timeout 10 /usr/sbin/netstat -an -p tcp 2>/dev/null) || return 1
  printf '%s\n' "$out" | /usr/bin/awk -v p="$1" '$6 == "LISTEN" { a=$4; t=a; sub(/^.*[.:]/, "", t); if (t == p) print a }' | /usr/bin/sort -u
}
# Ruby JSON equality (no canon): equal compares two Serve configs; on verifies
# one route and compares the rest with baseline. Null/{} are empty; malformed
# JSON or non-objects fail closed.
ps_serve_json() {
  "$PS_RUBY" -rjson -e '
load = ->(p) { d = JSON.parse(File.binread(p)); raise "bad" unless d.is_a?(Hash) || d.nil?; d || {} }
base = load[ARGV[1]]; cur = load[ARGV[2]]
exit(cur == base ? 0 : 1) if ARGV[0] == "equal"
host, port, path, up = ARGV[3], ARGV[4], ARGV[5], ARGV[6]; hp = "#{host}:#{port}"; up = "http://127.0.0.1:#{up}"
raise "tcp" unless cur["TCP"].is_a?(Hash) && cur["TCP"][port].is_a?(Hash) && cur["TCP"][port]["HTTPS"] == true
raise "web" unless cur["Web"].is_a?(Hash) && cur["Web"][hp].is_a?(Hash) && cur["Web"][hp]["Handlers"] == { path => { "Proxy" => up } }
raise "funnel" if cur["AllowFunnel"].is_a?(Hash) && cur["AllowFunnel"][hp] == true
cur["AllowFunnel"].delete(hp) if cur["AllowFunnel"].is_a?(Hash) && cur["AllowFunnel"][hp] == false
cur.delete("AllowFunnel") if cur["AllowFunnel"].is_a?(Hash) && cur["AllowFunnel"].empty? && !base.key?("AllowFunnel")
cur["TCP"].delete(port); cur.delete("TCP") if cur["TCP"].empty? && !base.key?("TCP")
cur["Web"].delete(hp); cur.delete("Web") if cur["Web"].empty? && !base.key?("Web")
exit(cur == base ? 0 : 1)
' "$@" >/dev/null 2>&1
}
ps_serve_preflight() {
  local meta dns ips resolved busy rest port up extra rc reason
  [[ -n ${PS_WORK:-} && -d $PS_WORK && ! -L $PS_WORK && -f ${PS_SYNC_CONFIG:-} && ! -L $PS_SYNC_CONFIG ]] || ps_die 'call ps_make_work and ps_prepare_alert before ps_serve_preflight' 70
  ! /usr/bin/grep -q '^proxy_port:' "$PS_SYNC_CONFIG" || ps_die 'the generated proof host.yml already sets proxy_port' 77
  PS_SERVE_TAILSCALE=$(ps_serve_tailscale) || ps_die 'the tailscale command was not found' 77
  [[ -x /usr/bin/timeout && -x /usr/bin/curl && -x /usr/sbin/netstat && -x /usr/bin/dscacheutil ]] || ps_die 'macOS timeout, curl, netstat or dscacheutil is missing' 77
  PS_SERVE_BASELINE="$PS_WORK/serve-baseline.json"; PS_SERVE_PID=''
  ps_step 'Proof: Tailscale Serve preflight'
  rc=0; /usr/bin/timeout 20 "$PS_SERVE_TAILSCALE" status --json >"$PS_WORK/out" 2>"$PS_WORK/err" || rc=$?; (( rc == 0 )) || ps_die "tailscale status failed (exit $rc)" 77
  meta=$("$PS_RUBY" -rjson -e '
d = (JSON.parse(File.binread(ARGV[0])) rescue nil)
bad = ->(m) { warn m; exit 1 }
me = d.is_a?(Hash) ? d["Self"] : nil
bad["cannot parse tailscale status"] unless d.is_a?(Hash); bad["tailscale is not running"] unless d["BackendState"] == "Running"
bad["tailscale status has no node state"] unless me.is_a?(Hash)
dns = me["DNSName"].to_s.sub(/\.\z/, ""); bad["tailscale node has no MagicDNS name"] unless dns =~ /\A[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?\z/ && !dns.include?("..")
caps = me["CapMap"].is_a?(Hash) ? me["CapMap"] : {}; names = me["Capabilities"].is_a?(Array) ? me["Capabilities"].map(&:to_s) : []
bad["HTTPS is not enabled for the tailnet"] unless caps.key?("https") || names.include?("https")
ips = me["TailscaleIPs"].is_a?(Array) ? me["TailscaleIPs"].map(&:to_s).reject(&:empty?) : []; bad["tailscale node has no address"] if ips.empty?
puts "#{dns}\t#{ips.join(",")}"
' "$PS_WORK/out" 2>"$PS_WORK/err") || { reason=$(<"$PS_WORK/err"); ps_die "Tailscale preflight: ${reason:-cannot read tailscale status}" 77; }
  IFS=$'\t' read -r dns ips <<<"$meta"; [[ -n $dns && -n $ips ]] || ps_die 'Tailscale preflight returned no DNS name or address' 77
  PS_SERVE_DNS=$dns; resolved=$(/usr/bin/timeout 10 /usr/bin/dscacheutil -q host -a name "$PS_SERVE_DNS" 2>/dev/null | /usr/bin/awk '/^[[:space:]]*(ip_address|ipv6_address):/{ print $2 }') || resolved=''
  printf '%s\n' "$resolved" | "$PS_RUBY" -ripaddr -e 'ips=ARGV[0].split(",").map{|x|(IPAddr.new(x).to_s rescue x)};exit(STDIN.each_line.any?{|l| ips.include?((IPAddr.new(l.strip).to_s rescue l.strip))} ? 0 : 1)' "$ips" >/dev/null 2>&1 ||
    ps_die 'Tailscale preflight: the tailnet DNS name does not resolve to this node address' 77
  rc=0; /usr/bin/timeout 20 "$PS_SERVE_TAILSCALE" serve status --json >"$PS_SERVE_BASELINE" 2>"$PS_WORK/err" || rc=$?; (( rc == 0 )) || ps_die "tailscale serve status failed (exit $rc)" 77
  "$PS_RUBY" -rjson -e 'd=JSON.parse(File.binread(ARGV[0])); exit(d.is_a?(Hash)||d.nil? ? 0 : 1)' "$PS_SERVE_BASELINE" >/dev/null 2>&1 || ps_die 'Tailscale serve status did not return valid JSON' 77
  /bin/chmod 600 "$PS_SERVE_BASELINE" "$PS_WORK/out" "$PS_WORK/err" 2>/dev/null || true
  busy=$(ps_serve_busy_ports) || ps_die 'cannot read TCP listeners' 77
  rest=$("$PS_RUBY" -rjson -e '
def reserve_ports(value, used)
  case value
  when Hash
    value.each do |key, item|
      port = key.split(":").last
      used[port.to_i] = true if port =~ /\A[0-9]{1,5}\z/
      reserve_ports(item, used)
    end
  when Array
    value.each { |item| reserve_ports(item, used) }
  end
end
used = {}
ARGV[1].split(",").each { |p| used[p.to_i] = true }
reserve_ports(JSON.parse(File.read(ARGV[0])), used)
chosen = []
200.times do
  port = rand(20000..59999)
  next if used[port]
  used[port] = true
  chosen << port
  break if chosen.size == 2
end
exit 1 unless chosen.size == 2
puts chosen.join(" ")
' "$PS_SERVE_BASELINE" "$busy") || ps_die 'no unused non-live Serve and loopback ports could be selected' 77
  read -r port up extra <<<"$rest"; [[ $port =~ ^[2-5][0-9]{4}$ && $up =~ ^[2-5][0-9]{4}$ && $port != "$up" && -z ${extra:-} ]] || ps_die 'selected proof ports are invalid' 1
  PS_SERVE_PORT=$port; PS_SERVE_UPSTREAM_PORT=$up
  read -r PS_SERVE_PATH PS_SERVE_MARKER <<<"$("$PS_RUBY" -rsecurerandom -e 'print "/proof-serve-#{SecureRandom.hex(6)} #{SecureRandom.hex(16)}"')"
  [[ $PS_SERVE_PATH =~ ^/proof-serve-[0-9a-f]{12}$ && $PS_SERVE_MARKER =~ ^[0-9a-f]{32}$ ]] || ps_die 'unexpected proof route path or marker' 1
  PS_SERVE_PREFLIGHT_DONE=1
  ps_ok 'Tailscale preflight: Running with HTTPS cap and resolving tailnet DNS; proof ports are unused and non-live'
}
ps_serve_page_alive() { [[ -n ${PS_SERVE_PID:-} && $PS_SERVE_PID =~ ^[0-9]+$ ]] && ps_pid_alive "$PS_SERVE_PID"; }
ps_serve_stop_page() {
  local pid
  for pid in $(jobs -pr); do
    [[ -n ${PS_SERVE_PID:-} && $pid == "$PS_SERVE_PID" ]] || continue
    kill -TERM "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  done
  if ps_serve_page_alive; then return 1; fi
  PS_SERVE_PID=''
}
ps_serve_curl() {
  local rc=0
  PS_SERVE_CODE=$(/usr/bin/curl -q --noproxy '*' --proto "=$1" --tlsv1.2 --connect-timeout "${3:-10}" --max-time "${4:-30}" --silent --show-error --output "$PS_WORK/out" --write-out '%{http_code}' "$2" 2>"$PS_WORK/err") || rc=$?
  PS_SERVE_CURL_RC=$rc
  /bin/chmod 600 "$PS_WORK/out" "$PS_WORK/err" 2>/dev/null || true
  return 0
}
ps_serve_body() {
  "$PS_RUBY" -e 'k,f,m,d,p=ARGV;b=File.binread(f);ok=%w[page notfound].include?(k) ? b==(k=="page" ? "proof-serve-page #{m}\n" : "not found\n") : [m,d,p].reject(&:empty?).none?{|x| b.include?(x)};exit(ok ? 0 : 1)' \
    "$1" "$PS_WORK/out" "$PS_SERVE_MARKER" "$PS_SERVE_DNS" "${PS_PROOF_TOKEN:-}"
}
ps_serve_start_page() {
  local deadline addrs=''
  [[ ${PS_SERVE_PREFLIGHT_DONE:-0} == 1 ]] || ps_die 'ps_serve_preflight has not completed' 70
  PS_SERVE_PAGE_MARKER="$PS_SERVE_MARKER" /usr/bin/nohup "$PS_RUBY" -e '
require "socket"
require "timeout"
port, marker = Integer(ARGV[0]), ENV.fetch("PS_SERVE_PAGE_MARKER")
exit 2 unless port.between?(1024, 65_535) && marker =~ /\A[0-9a-f]{32}\z/
page = "proof-serve-page #{marker}\n"; srv = TCPServer.new("127.0.0.1", port)
loop do
  s = srv.accept
  begin
    Timeout.timeout(3) do
      line = s.gets(8192)
      next unless line
      while (h = s.gets(8192)) && h != "\r\n" && h != "\n"; end
      ok = line.start_with?("GET / ")
      body = ok ? page : "not found\n"
      st = ok ? "200 OK" : "404 Not Found"
      s.write("HTTP/1.1 #{st}\r\nContent-Type: text/plain\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
    end
  rescue Timeout::Error, SystemCallError
    next
  ensure
    s.close
  end
end
' "$PS_SERVE_UPSTREAM_PORT" </dev/null >/dev/null 2>&1 &
  PS_SERVE_PID=$!
  deadline=$((SECONDS + 5)); while [[ -z $addrs && $SECONDS -lt $deadline ]]; do
    ps_serve_page_alive || ps_die 'the proof loopback page server did not stay running' 1
    addrs=$(ps_serve_listener_addrs "$PS_SERVE_UPSTREAM_PORT") || ps_die 'cannot read TCP listeners' 1
    [[ -n $addrs ]] || sleep 0.1
  done
  [[ -n $addrs ]] || ps_die 'the proof loopback page server did not start listening' 1
  [[ $addrs == "127.0.0.1.$PS_SERVE_UPSTREAM_PORT" ]] || { ps_serve_stop_page; ps_die 'the proof page server is not bound only to loopback' 1; }
  ps_serve_curl http "http://127.0.0.1:$PS_SERVE_UPSTREAM_PORT/" 5 10
  [[ $PS_SERVE_CURL_RC == 0 && $PS_SERVE_CODE == 200 ]] && ps_serve_body page || ps_die 'the proof page server did not answer with the unique marker page on loopback' 1
  ps_serve_curl http "http://127.0.0.1:$PS_SERVE_UPSTREAM_PORT/not-allowed" 5 10
  [[ $PS_SERVE_CURL_RC == 0 && $PS_SERVE_CODE == 404 ]] && ps_serve_body notfound || ps_die 'the proof page server did not refuse another path with a fixed body' 1
}
ps_serve_check_https() {
  local base="https://$PS_SERVE_DNS:$PS_SERVE_PORT"; ps_serve_page_alive || ps_die 'the proof loopback page server stopped before the HTTPS check' 1
  ps_serve_curl https "$base$PS_SERVE_PATH" 75 120
  [[ $PS_SERVE_CURL_RC == 0 && $PS_SERVE_CODE == 200 ]] && ps_serve_body page || ps_die 'the tailnet HTTPS request to the proof subpath did not return the marker page' 1
  ps_serve_page_alive || ps_die 'the proof loopback page server stopped during the HTTPS check' 1
  ps_serve_curl https "$base/" 15 40
  [[ $PS_SERVE_CURL_RC == 0 && $PS_SERVE_CODE == 404 ]] && ps_serve_body nomarker || ps_die 'the tailnet root path was not refused without leaking marker or host' 1
  ps_serve_curl https "$base$PS_SERVE_PATH/extra" 15 40
  [[ $PS_SERVE_CURL_RC == 0 && $PS_SERVE_CODE == 404 ]] && ps_serve_body nomarker || ps_die 'the tailnet extra subpath was not refused without leaking marker or host' 1
  ps_serve_page_alive || ps_die 'the proof loopback page server stopped after the HTTPS check' 1
}
ps_serve_capture_status() {
  local rc=0
  /usr/bin/timeout 20 "$PS_SERVE_TAILSCALE" serve status --json >"$PS_WORK/out" 2>"$PS_WORK/err" || rc=$?
  (( rc == 0 )) || return 1
  /bin/chmod 600 "$PS_WORK/out" "$PS_WORK/err" 2>/dev/null || true
  "$PS_RUBY" -rjson -e 'd=JSON.parse(File.binread(ARGV[0])); exit(d.is_a?(Hash)||d.nil? ? 0 : 1)' "$PS_WORK/out" >/dev/null 2>&1
}
ps_serve_baseline_matches() {
  [[ -f ${PS_SERVE_BASELINE:-} && ! -L $PS_SERVE_BASELINE ]] || return 1
  ps_serve_capture_status || return 1
  ps_serve_json equal "$PS_SERVE_BASELINE" "$PS_WORK/out"
}
ps_serve_route_absent() {
  local f="${PS_FOLDER:-}/owner/services.applied.json" addrs
  ps_serve_baseline_matches || return 1; addrs=$(ps_serve_listener_addrs "$PS_SERVE_PORT") && [[ -z $addrs ]] || return 1
  if [[ -n ${PS_FOLDER:-} && -f $f && ! -L $f ]]; then "$PS_RUBY" -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d.is_a?(Hash) && d["format"]==1 && d["routes"].is_a?(Array) && d["routes"].empty? ? 0 : 1)' "$f" >/dev/null 2>&1 || return 1; fi
}
ps_serve_route_on_ok() {
  local f="$PS_FOLDER/owner/services.applied.json"
  [[ -f $f && ! -L $f ]] || return 1
  "$PS_RUBY" -rjson -e '
    doc = JSON.parse(File.read(ARGV[0]))
    expected = {"name" => "proute", "port" => Integer(ARGV[1]), "path" => ARGV[2],
                "upstream" => "http://127.0.0.1:#{ARGV[3]}"}
    exit 1 unless doc["format"] == 1 && doc["routes"] == [expected]
  ' "$f" "$PS_SERVE_PORT" "$PS_SERVE_PATH" "$PS_SERVE_UPSTREAM_PORT" >/dev/null 2>&1 || return 1
  ps_serve_capture_status || return 1; ps_serve_json on "$PS_SERVE_BASELINE" "$PS_WORK/out" "$PS_SERVE_DNS" "$PS_SERVE_PORT" "$PS_SERVE_PATH" "$PS_SERVE_UPSTREAM_PORT"
}
ps_serve_route_fixture() {
  local f="$PS_CHECKOUT/services.yml"
  "$PS_RUBY" -e 'f,p,u=ARGV;t=File.binread(f);raise unless t.scan(/^    route: \/proof-services\n/).size==1&&t.scan(/^    upstream: 127\.0\.0\.1:9\n/).size==1;File.write(f,t.sub(/^    route: \/proof-services\n/,"    route: #{p}\n").sub(/^    upstream: 127\.0\.0\.1:9\n/,"    upstream: #{u}\n"))' "$f" "$PS_SERVE_PATH" "127.0.0.1:$PS_SERVE_UPSTREAM_PORT" || return 1
  /bin/chmod 600 "$f"
}
ps_proof_serve() {
  [[ ${PS_SERVE_PREFLIGHT_DONE:-0} == 1 ]] || ps_die 'ps_serve_preflight has not completed' 70
  [[ -x ${PS_FOLDER:-}/bin/ug-switch && -f ${PS_INSTALLED_HOST:-} ]] || ps_die 'the service runtime is not installed for the Serve proof' 70
  "$PS_RUBY" -rjson -e 'd=JSON.parse(File.read(ARGV[0])); exit(d.is_a?(Hash) && d["proxy_port"] == ARGV[1].to_i ? 0 : 1)' "$PS_INSTALLED_HOST" "$PS_SERVE_PORT" >/dev/null 2>&1 || ps_die 'the installed proof host.yml does not set the selected proxy_port' 1
  ps_step 'Proof: Tailscale Serve HTTPS page on one scoped subpath'
  ps_check_applied_empty; [[ $(ps_owner_enabled_list) == '' ]] || ps_die 'a proof service is still enabled before the Serve proof' 1
  ps_serve_route_fixture || ps_die 'cannot point proute at the proof page' 1; ps_validate_services
  ps_commit_push 'proof serve: route proute to the proof page'
  ps_wait_status_ok "$PS_LAST_COMMIT"
  ps_serve_start_page; ps_serve_baseline_matches || ps_die 'Tailscale Serve config changed before switching proute on' 1
  ps_serve_page_alive || ps_die 'the proof loopback page server stopped before switching proute on' 1
  local listeners
  listeners=$(ps_serve_listener_addrs "$PS_SERVE_PORT") || ps_die 'cannot check for TCP listeners' 1
  [[ -z $listeners ]] || ps_die 'the selected Serve port now has a listener' 1
  PS_SERVE_STARTED=1
  ps_switch_capture --wait 20 on proute
  if (( PS_SWITCH_RC != 0 )); then if ps_serve_route_absent; then ps_serve_stop_page; fi; ps_die "switching proute on for the Serve proof failed (exit $PS_SWITCH_RC)" 1; fi
  ps_expect_eq on "$(ps_json_scalar "$PS_WORK/switch.json" state)" 'proute switch state'; ps_expect_eq proute "$(ps_owner_enabled_list)" 'enabled list after proute on'
  ps_serve_route_on_ok || ps_die 'the applied route or Serve config does not hold exactly the one scoped proof route' 1
  ps_serve_check_https; ps_proof_serve_live_check
  ps_switch_capture --wait 20 off proute
  if (( PS_SWITCH_RC != 0 )); then if ps_serve_route_absent; then ps_serve_stop_page; fi; ps_die "switching proute off after the Serve proof failed (exit $PS_SWITCH_RC)" 1; fi
  ps_expect_eq off "$(ps_json_scalar "$PS_WORK/switch.json" state)" 'proute switch off state'; ps_expect_eq '' "$(ps_owner_enabled_list)" 'enabled list after proute off'
  ps_serve_route_absent || ps_die 'the Serve baseline, applied routes or proof Serve port listener was not restored' 1
  PS_SERVE_STARTED=0
  ps_serve_stop_page || ps_die 'the proof loopback page server is still alive' 1
  ps_ok 'proute on served the unique marker page only under one scoped subpath over tailnet HTTPS; proute off restored the Serve baseline exactly'
}
ps_serve_verify_restored() {
  [[ ${PS_SERVE:-0} == 1 ]] || return 0; [[ ${PS_SERVE_PREFLIGHT_DONE:-0} == 1 ]] || ps_die 'Serve preflight did not complete' 1
  ps_serve_route_absent || ps_die 'Tailscale Serve was not restored to its exact pre-proof baseline or the proof route/listener remains' 1
  if ps_serve_page_alive; then ps_die 'the proof loopback page server is still running after teardown' 1; fi
  ps_ok 'Tailscale Serve matches the exact baseline; applied routes and the proof Serve port listener are gone; the page server is stopped'
}
ps_serve_on_exit() {
  ps_serve_page_alive || return 0
  if (( ! PS_SERVE_STARTED )) || ps_serve_route_absent; then
    ps_serve_stop_page || printf 'cannot stop test page process %s\n' "$PS_SERVE_PID" >&2
  else
    printf 'Serve removal not confirmed. Test page process %s is still bound. Remove the test route before stopping it.\n' "$PS_SERVE_PID" >&2
  fi
}
