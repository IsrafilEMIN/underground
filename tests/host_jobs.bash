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
  assert_eq 7 "$(wc -l <"$services" | tr -d ' ')" 'the services table lists seven jobs'
  labels=$(cut -d '|' -f 1 "$services" | sort)
  assert_eq "com.underground.agent-automation
com.underground.agent-dream
com.underground.agent-herdr
com.underground.agent-opencode
com.underground.agent-pf
com.underground.backup
com.underground.sources" "$labels" 'the services table lists only the installed jobs'
  assert_eq 7 "$(grep -c '|host/.*\.plist|' "$services")" 'every service row names a plist template'
}
