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
  assert_eq 300 "$(plutil -extract StartInterval raw -o - "$out")" 'the sources sync repeats every 300 s'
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

t_17_3() {
  local root script fake rc
  ug_mktemp_dir
  root=$UG_TMPDIR/root
  script=$UG_TMPDIR/guard.sh
  mkdir -p "$root/code/bin" "$root/code/agy-plugins/underground/hooks" || fail 'cannot make the guard tree'
  render "$UG_REPO_ROOT/host/agent/agy-plugin/hooks/guard.sh" "$script" ROOT="$root"
  fake=$root/code/bin/omp
  printf '#!/bin/sh\nprintf "BUN=%%s\\nARGS=%%s\\n" "${BUN_BE_BUN-unset}" "$*" >%q\nexit 7\n' "$UG_TMPDIR/omp.calls" >"$fake"
  chmod +x "$fake" || fail 'cannot make the fake omp executable'
  rc=0
  env -i PATH=/usr/bin:/bin /bin/bash "$script" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 7 "$rc" 'guard.sh propagates the guard exit code'
  assert_eq 'BUN=1' "$(sed -n '1p' "$UG_TMPDIR/omp.calls")" 'guard.sh asks bun to run the hook'
  assert_eq "ARGS=$root/code/agy-plugins/underground/hooks/guard.mjs" "$(sed -n '2p' "$UG_TMPDIR/omp.calls")" \
    'guard.sh runs the installed guard.mjs through the pinned omp'
}
