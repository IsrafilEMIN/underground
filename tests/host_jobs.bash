# shellcheck shell=bash

t_17_1() {
  local out
  ug_mktemp_dir
  out=$UG_TMPDIR/com.underground.sources.plist
  render "$UG_REPO_ROOT/host/launchd/com.underground.sources.plist" "$out" DATA=/Users/owner/.local/share/underground
  plutil -lint -s "$out" || fail 'the rendered sources plist is not a valid plist'
  assert_eq com.underground.sources "$(plutil -extract Label raw -o - "$out")" 'the sources plist keeps its label'
  assert_eq /bin/bash "$(plutil -extract ProgramArguments.0 raw -o - "$out")" 'launchd runs the sources sync with bash'
  assert_eq /Users/owner/.local/share/underground/services/host/bin/ug-sync "$(plutil -extract ProgramArguments.1 raw -o - "$out")" \
    'launchd runs the installed ug-sync'
  assert_eq true "$(plutil -extract RunAtLoad raw -o - "$out")" 'the sources sync runs at load'
  assert_eq 60 "$(plutil -extract StartInterval raw -o - "$out")" 'the sources sync repeats every 60 s'
  assert_eq true "$(plutil -extract LowPriorityIO raw -o - "$out")" 'the sources sync yields to interactive IO'
  assert_eq 10 "$(plutil -extract Nice raw -o - "$out")" 'the sources sync runs at nice 10'
  assert_eq /Users/owner/.local/share/underground/sources.log "$(plutil -extract StandardOutPath raw -o - "$out")" \
    'the sources sync logs next to the owner data'
  assert_eq "$(plutil -extract StandardOutPath raw -o - "$out")" "$(plutil -extract StandardErrorPath raw -o - "$out")" \
    'stdout and stderr share the sources log'
  assert_eq '/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin' "$(plutil -extract EnvironmentVariables.PATH raw -o - "$out")" \
    'the sources sync finds Homebrew tools before the launchd default PATH'
}

t_17_2() {
  local out
  ug_mktemp_dir
  out=$UG_TMPDIR/com.underground.agent-pf.plist
  render "$UG_REPO_ROOT/host/agent/com.underground.agent-pf.plist" "$out" ROOT=/Library/Underground
  plutil -lint -s "$out" || fail 'the rendered agent-pf plist is not a valid plist'
  assert_eq com.underground.agent-pf "$(plutil -extract Label raw -o - "$out")" 'the agent-pf plist keeps its label'
  assert_eq /Library/Underground/code/pf-load "$(plutil -extract ProgramArguments.0 raw -o - "$out")" \
    'launchd runs the installed pf-load'
  assert_eq 30 "$(plutil -extract StartInterval raw -o - "$out")" 'the pf job repeats every 30 s'
  assert_eq true "$(plutil -extract RunAtLoad raw -o - "$out")" 'the pf job runs at load'
  assert_eq /Library/Underground/logs/agent-pf.log "$(plutil -extract StandardOutPath raw -o - "$out")" \
    'the pf job logs where the services row says'
  assert_eq "$(plutil -extract StandardOutPath raw -o - "$out")" "$(plutil -extract StandardErrorPath raw -o - "$out")" \
    'stdout and stderr share the pf log'
  if plutil -extract UserName raw -o - "$out" >/dev/null 2>&1; then fail 'the pf job runs as root through a system LaunchDaemon'; fi
  assert_contains 'host/agent/com.underground.agent-pf.plist' "$(grep '^com\.underground\.agent-pf|' "$UG_REPO_ROOT/host/services")" \
    'the services row names this plist'
  assert_contains '|launchd|' "$(grep '^com\.underground\.agent-pf|' "$UG_REPO_ROOT/host/services")" \
    'setup probes the pf job as a loaded launchd job'
}

t_17_5() {
  local services=$UG_REPO_ROOT/host/services labels
  assert_eq 9 "$(wc -l <"$services" | tr -d ' ')" 'the services table lists nine jobs'
  labels=$(cut -d '|' -f 1 "$services" | sort)
  assert_eq "com.underground.agent-automation
com.underground.agent-dream
com.underground.agent-herdr
com.underground.agent-pf
com.underground.agent-tools
com.underground.backup
com.underground.hex-stt
com.underground.mac-ci
com.underground.sources" "$labels" 'the services table lists only the installed jobs'
  assert_eq 9 "$(grep -c '|host/.*\.plist|' "$services")" 'every service row names a plist template'
}

t_17_8() {
  local out row
  ug_mktemp_dir
  out=$UG_TMPDIR/com.underground.hex-stt.plist
  render "$UG_REPO_ROOT/host/launchd/com.underground.hex-stt.plist" "$out" DATA=/Users/owner/.local/share/underground
  plutil -lint -s "$out" || fail 'the rendered hex-stt plist is not a valid plist'
  assert_eq com.underground.hex-stt "$(plutil -extract Label raw -o - "$out")" 'the hex-stt plist keeps its label'
  assert_eq /usr/bin/python3 "$(plutil -extract ProgramArguments.0 raw -o - "$out")" 'launchd runs the handler with system python3'
  assert_eq -I "$(plutil -extract ProgramArguments.1 raw -o - "$out")" 'python3 runs isolated'
  assert_eq -B "$(plutil -extract ProgramArguments.2 raw -o - "$out")" 'python3 writes no bytecode'
  assert_eq /Users/owner/.local/share/underground/services/host/lib/hex-stt.py "$(plutil -extract ProgramArguments.3 raw -o - "$out")" \
    'launchd runs the installed handler'
  assert_eq /Users/owner/.local/share/underground/hex-stt-key "$(plutil -extract ProgramArguments.4 raw -o - "$out")" \
    'launchd passes the owner token file'
  assert_eq 127.0.0.1 "$(plutil -extract Sockets.Listeners.SockNodeName raw -o - "$out")" 'the listener is loopback only'
  assert_eq IPv4 "$(plutil -extract Sockets.Listeners.SockFamily raw -o - "$out")" 'the listener is IPv4 only'
  assert_eq 49379 "$(plutil -extract Sockets.Listeners.SockServiceName raw -o - "$out")" 'the listener uses port 49379'
  assert_eq stream "$(plutil -extract Sockets.Listeners.SockType raw -o - "$out")" 'the listener is a stream socket'
  assert_eq TCP "$(plutil -extract Sockets.Listeners.SockProtocol raw -o - "$out")" 'the listener uses TCP'
  assert_eq false "$(plutil -extract inetdCompatibility.Wait raw -o - "$out")" \
    'launchd accepts each connection and passes the accepted socket on stdin'
  assert_eq 1 "$(plutil -extract ThrottleInterval raw -o - "$out")" 'on-demand connections use a low throttle'
  assert_eq /Users/owner/.local/share/underground/hex-stt.log "$(plutil -extract StandardOutPath raw -o - "$out")" \
    'hex-stt logs where the services row says'
  assert_eq "$(plutil -extract StandardOutPath raw -o - "$out")" "$(plutil -extract StandardErrorPath raw -o - "$out")" \
    'stdout and stderr share the hex-stt log'
  if plutil -extract RunAtLoad raw -o - "$out" >/dev/null 2>&1; then fail 'socket activation must not also run hex-stt at load'; fi
  row=$(grep '^com\.underground\.hex-stt|' "$UG_REPO_ROOT/host/services") || fail 'the services table has no hex-stt row'
  assert_contains '|hex stt|agent|owner|host/launchd/com.underground.hex-stt.plist|launchd|@DATA@/hex-stt.log|' "$row" \
    'the hex-stt services row names the owner LaunchAgent and its log'
}

t_17_9() {
  local rc=0 out
  ug_mktemp_dir
  out=$(UG_AUTOMATION_DIR=$UG_TMPDIR "$UG_REPO_ROOT/host/agent/agent-automation" --check 2>&1) || rc=$?
  assert_eq 75 "$rc" "automation that has never started asks to try later ($out)"
  printf 'not a database\n' >"$UG_TMPDIR/state.sqlite3"
  rc=0
  UG_AUTOMATION_DIR=$UG_TMPDIR "$UG_REPO_ROOT/host/agent/agent-automation" --check >/dev/null 2>&1 || rc=$?
  assert_eq 1 "$rc" 'automation with a broken database is a failure'
}

t_17_10() {
  local answer
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  source "$UG_REPO_ROOT/host/lib/services.bash"
  sudo() { return "$answer"; }
  answer=75
  ug_automation_not_started || fail 'a first start is not seen as one'
  answer=1
  ! ug_automation_not_started || fail 'a broken automation service is excused as a first start'
  answer=0
  ! ug_automation_not_started || fail 'a healthy automation service is reported as never started'
}
