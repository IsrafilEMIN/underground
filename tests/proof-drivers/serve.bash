# shellcheck shell=bash
source "$PS_REPO/tests/prove-serve.bash"

if [[ -n ${UG_PROOF_CA_FILE:-} && ( ! -f $UG_PROOF_CA_FILE || -L $UG_PROOF_CA_FILE ) ]]; then
  ps_die 'UG_PROOF_CA_FILE must name a plain file' 77
fi

pd_https() {
  local path=$1 want=$2 marker=${3:-} code
  ps_serve_page_alive || ps_die 'loopback page server stopped'
  set --
  if [[ -n ${UG_PROOF_CA_FILE:-} ]]; then set -- --cacert "$UG_PROOF_CA_FILE"; fi
  code=$(/usr/bin/curl -q --noproxy '*' --proto '=https' --tlsv1.2 "$@" \
    --connect-timeout 75 --max-time 120 --silent --show-error --output "$PD_WORK/body" \
    --write-out '%{http_code}' "https://$PS_SERVE_DNS:$PS_SERVE_PORT$path") || ps_die "HTTPS failed at $path"
  ps_expect_eq "$want" "$code" "HTTPS $path"
  if [[ $want == 200 ]]; then
    printf 'proof-serve-page %s\n' "$marker" | /usr/bin/cmp -s - "$PD_WORK/body" || ps_die "wrong page at $path"
  else
    "$PS_RUBY" -e '
      body = File.binread(ARGV.shift)
      abort "private content in 404 body" if ARGV.any? { |value| body.include?(value) }
    ' "$PD_WORK/body" "$PS_SERVE_MARKER" "$PD_MARKER2" "$PS_SERVE_DNS" "$PS_PROOF_TOKEN"
  fi
  ps_serve_page_alive || ps_die 'loopback page server stopped during HTTPS check'
}

pd_loopback() {
  ps_serve_curl http "http://127.0.0.1:$1/" 5 10
  ps_expect_eq 0 "$PS_SERVE_CURL_RC" 'loopback curl'
  ps_expect_eq 200 "$PS_SERVE_CODE" 'loopback response'
  printf 'proof-serve-page %s\n' "$2" | /usr/bin/cmp -s - "$PS_WORK/out" || ps_die 'wrong loopback page'
}

pd_start_pages() {
  local deadline=$((SECONDS + 10))
  PD_PATH2=$PS_SERVE_PATH-control
  PD_MARKER2=$("$PS_RUBY" -rsecurerandom -e 'print SecureRandom.hex(16)')
  # Bind the second socket before publishing its port. Both sockets have one owner.
  /usr/bin/nohup "$PS_RUBY" -rsocket -rtimeout -e '
    port, excluded, first, second, ready = ARGV
    one = TCPServer.new("127.0.0.1", Integer(port))
    # Keep a socket that got the Serve port open while taking another, so it cannot come back.
    skipped = []
    two = TCPServer.new("127.0.0.1", 0)
    while two.addr[1] == Integer(excluded)
      skipped << two
      two = TCPServer.new("127.0.0.1", 0)
    end
    skipped.each(&:close)
    pages = {one => first, two => second}
    File.write(ready, two.addr[1].to_s)
    loop do
      IO.select(pages.keys).first.each do |listener|
        client = listener.accept
        begin
          Timeout.timeout(3) do
            request = client.gets(8192)
            next unless request
            while (line = client.gets(8192)) && line != "\r\n" && line != "\n"; end
            ok = request.start_with?("GET / ")
            status = ok ? "200 OK" : "404 Not Found"
            body = ok ? "proof-serve-page #{pages.fetch(listener)}\n" : "not found\n"
            client.write("HTTP/1.1 #{status}\r\nContent-Type: text/plain\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          end
        rescue Timeout::Error, SystemCallError
          next
        ensure
          client.close
        end
      end
    end
  ' "$PS_SERVE_UPSTREAM_PORT" "$PS_SERVE_PORT" "$PS_SERVE_MARKER" "$PD_MARKER2" "$PD_WORK/port" </dev/null >/dev/null 2>"$PD_WORK/pages.err" &
  PS_SERVE_PID=$!
  while [[ ! -s $PD_WORK/port ]]; do
    ps_serve_page_alive && (( SECONDS < deadline )) || ps_die 'loopback servers did not start'
    sleep 0.1
  done
  PD_PORT2=$(<"$PD_WORK/port")
  pd_loopback "$PS_SERVE_UPSTREAM_PORT" "$PS_SERVE_MARKER"
  pd_loopback "$PD_PORT2" "$PD_MARKER2"
}

pd_two_routes() {
  local f
  # The harness preflight covered proute only. Check proute2 before adding it to cleanup.
  for f in "$PS_OWNER_HOME/.local/state/underground/services"/proute2.{json,log,lock}; do
    [[ ! -e $f && ! -L $f ]] || ps_die 'proute2 state already exists' 77
  done
  if ps_owner_loaded proute2; then ps_die 'proute2 already loaded' 77; fi
  ( PS_FIXTURE_NAMES=(proute2); ps_agent_leftover_check )
  PS_FIXTURE_NAMES+=(proute2)
  pd_start_pages
  ps_serve_route_fixture
  cat >>"$PS_CHECKOUT/services.yml" <<YAML
  - name: proute2
    run: ["store:proof-services/oncall.sh"]
    as: owner
    when: on call
    limit: 5s
    route: $PD_PATH2
    upstream: 127.0.0.1:$PD_PORT2
YAML
  pd_deliver
  ps_serve_enable
  ps_switch_capture --wait 20 on proute2
  ps_expect_eq 0 "$PS_SWITCH_RC" "enable proute2: $PS_SWITCH_OUT"
  ps_expect_eq proute,proute2 "$(ps_owner_enabled_list)" 'both routes enabled'
  pd_https "$PS_SERVE_PATH" 200 "$PS_SERVE_MARKER"
  pd_https "$PD_PATH2" 200 "$PD_MARKER2"
}

pd_serve_restored() {
  ps_expect_eq '' "$(ps_owner_enabled_list)" 'enabled after route removal'
  ps_check_applied_empty
  ps_serve_route_absent || ps_die 'Serve baseline or port not restored'
  PS_SERVE_STARTED=0
  ps_serve_stop_page || ps_die 'could not stop loopback pages'
}

pd_remove_routes() {
  # Keep the control route up so that a verified 404 cannot be a failed TLS connection.
  pd_off proute
  ps_expect_eq proute2 "$(ps_owner_enabled_list)" 'only control route enabled'
  pd_https "$PS_SERVE_PATH" 404
  pd_https "$PD_PATH2" 200 "$PD_MARKER2"
  pd_off proute2
  pd_serve_restored
}

pd_case_routes_added_exact_https_removed_serve_restored() {
  pd_two_routes
  pd_remove_routes
}

pd_case_exact_paths_200_other_paths_404() {
  pd_two_routes
  pd_https / 404
  pd_https "$PS_SERVE_PATH-unknown" 404
  pd_https "$PS_SERVE_PATH/extra" 404
  pd_remove_routes
}

pd_case_cached_certificate_not_counted_as_route() {
  pd_two_routes
  pd_remove_routes
}

pd_log_command() {
  local wrapper=$PD_WORK/bin/$1
  cat >"$wrapper" <<SH
#!/bin/sh
printf '%s %s\n' '$1' "\$*" >>'$PD_WORK/commands' || exit 1
exec '$2' "\$@"
SH
  chmod 700 "$wrapper"
}

pd_withdraw_tick() (
  # Exclude the periodic sync from the approval-to-apply window.
  local target=gui/$PS_OWNER_UID/underground.sources deadline=$((SECONDS + 10)) rc bootstrap_rc
  /bin/launchctl bootout "$target"
  trap 'rc=$?
    bootstrap_rc=0
    /bin/launchctl bootstrap "gui/$PS_OWNER_UID" "$PS_SYNC_PLIST" || bootstrap_rc=$?
    if (( bootstrap_rc != 0 )); then
      printf "FAIL: periodic sync did not restart after the withdrawal check (exit %s)\n" \
        "$bootstrap_rc" >&2
    fi
    if (( rc == 0 )); then rc=$bootstrap_rc; fi
    exit "$rc"' EXIT
  while /bin/launchctl print "$target" >/dev/null 2>&1; do
    (( SECONDS < deadline )) || ps_die 'periodic sync did not stop'
    sleep 0.2
  done
  ps_approve_withdrawal
  : >"$PD_WORK/commands"
  PATH="$PD_WORK/bin:$PATH" "$PS_FOLDER/bin/ug-sync" --config "$PS_SYNC_CONFIG"
  ps_wait_status_ok "$PS_LAST_COMMIT"
)

pd_case_withdrawal_stopped_job_restored_serve_before_teardown() {
  local file=$PS_CHECKOUT/services.yml
  "$PS_RUBY" -ryaml -e '
    file, path, port = ARGV
    doc = YAML.load_file(file)
    tick = doc.fetch("services").find { |s| s["name"] == "ptick" }
    tick.update("route" => path, "upstream" => "127.0.0.1:#{port}")
    File.write(file, YAML.dump(doc))
  ' "$file" "$PS_SERVE_PATH" "$PS_SERVE_UPSTREAM_PORT"
  pd_deliver
  ps_serve_start_page
  ps_serve_baseline_matches || ps_die 'Serve changed before enabling ptick'
  [[ -z $(ps_serve_listener_addrs "$PS_SERVE_PORT") ]] || ps_die 'Serve port is busy'
  PS_SERVE_STARTED=1
  ps_switch_capture --wait 20 on ptick
  ps_expect_eq 0 "$PS_SWITCH_RC" "enable ptick: $PS_SWITCH_OUT"
  ps_owner_loaded ptick && [[ -f $(ps_owner_plist ptick) ]] || ps_die 'ptick not loaded'
  pd_https "$PS_SERVE_PATH" 200 "$PS_SERVE_MARKER"
  mkdir "$PD_WORK/bin"
  pd_log_command launchctl /bin/launchctl
  pd_log_command tailscale "$PS_SERVE_TAILSCALE"
  "$PS_RUBY" -ryaml -e '
    file = ARGV.fetch(0)
    doc = YAML.load_file(file)
    abort "ptick missing" unless doc.fetch("services").reject! { |s| s["name"] == "ptick" }
    File.write(file, YAML.dump(doc))
  ' "$file"
  ps_commit_push 'proof: withdraw routed ptick'
  pd_withdraw_tick
  "$PS_RUBY" -e '
    log, route, target = ARGV
    commands = File.readlines(log).map(&:split)
    off = commands.index { |args| args.first(2) == %w[tailscale serve] && args.include?("--set-path=#{route}") && args.last == "off" }
    stop = commands.index(["launchctl", "bootout", target])
    abort "Serve off must precede ptick bootout" unless off && stop && off < stop
  ' "$PD_WORK/commands" "$PS_SERVE_PATH" "user/$PS_OWNER_UID/underground.svc.ptick"
  pd_stopped ptick
  pd_serve_restored
}
