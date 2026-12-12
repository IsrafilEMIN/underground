# shellcheck shell=bash

t_14_1() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    source "$UG_REPO_ROOT/host/lib/services.bash"
    local label=com.underground.agent-opencode row scope user template health log watch plist out
    local oc_root=$UG_TMPDIR/root oc_home=$UG_TMPDIR/home

    row=$(ug_services daemon | grep "^$label|") || fail 'the services table has no daemon row for opencode'
    IFS='|' read -r _ _ scope user template health log watch <<<"$row"
    assert_eq daemon "$scope" 'opencode is a system LaunchDaemon'
    assert_eq ugagent "$(ug_fact "$user")" 'opencode runs as the agent user'
    assert_eq launchd "$health" 'setup checks opencode as a loaded launchd job'

    plist=$UG_TMPDIR/$label.plist
    out=$(ug_render "$plist" "$UG_REPO_ROOT/$template" "$template") || fail "$out"
    plutil -lint -s "$plist" || fail 'the rendered opencode plist is not a valid plist'
    get() { plutil -extract "$1" raw -o - "$plist"; }
    assert_eq "$label" "$(get Label)" 'the plist label matches the services row'
    assert_eq ugagent "$(get UserName)" 'launchd runs opencode as the agent user'
    assert_eq true "$(get RunAtLoad)" 'opencode starts when the job loads'
    assert_eq true "$(get KeepAlive)" 'launchd keeps the opencode supervisor alive'
    assert_eq /Library/Underground/code/agent-opencode "$(get ProgramArguments.1)" \
      'launchd runs the installed opencode supervisor'
    assert_eq "$(ug_service_expand "$log")" "$(get StandardOutPath)" 'opencode logs where the services row says'
    assert_eq "$(get StandardOutPath)" "$(get StandardErrorPath)" 'stdout and stderr share the opencode log'
    assert_eq '/Library/Underground/code/agent-opencode /Library/Underground/code/agent-env' \
      "$(ug_service_expand "$watch")" 'a change to the opencode supervisor reloads the job'

    mkdir -p "$oc_root/code/bin" "$oc_home" || fail 'cannot make the opencode fixture'
    render "$UG_REPO_ROOT/host/agent/agent-opencode" "$oc_root/code/agent-opencode" ROOT="$oc_root"
    chmod +x "$oc_root/code/agent-opencode"
    cat >"$oc_root/code/agent-env" <<EOF
ug_agent_env() { export HOME='$oc_home'; }
EOF
    cat >"$oc_root/code/bin/opencode" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$oc_root/calls'
case "\$1 \$2" in
  'service status')
    if [[ -f '$oc_root/started' ]]; then printf 'http://127.0.0.1:49375\n'; else printf 'stopped\n'; fi
    ;;
  'service start')
    : >'$oc_root/started'
    printf 'server listening on http://127.0.0.1:49375\n'
    ;;
  *)
    printf 'unexpected: %s\n' "\$*" >&2
    exit 1
    ;;
esac
EOF
    chmod +x "$oc_root/code/bin/opencode"

    out=$("$oc_root/code/agent-opencode" --once 2>&1) || fail "the opencode supervisor failed: $out"
    assert_contains 'started http://127.0.0.1:49375' "$out" 'the supervisor starts a stopped service'
    assert_eq $'service status\nservice start\nservice status' "$(cat "$oc_root/calls")" \
      'the supervisor checks, starts, then confirms the service'

    : >"$oc_root/calls"
    out=$("$oc_root/code/agent-opencode" --once 2>&1) || fail "the opencode supervisor failed on a running service: $out"
    assert_eq 'service status' "$(cat "$oc_root/calls")" 'the supervisor leaves a running service alone'
  ) || exit $?
}

t_14_2() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    local oc_root=$UG_TMPDIR/root oc_home=$UG_TMPDIR/home calls=$UG_TMPDIR/calls out
    mkdir -p "$oc_root/code/bin" "$oc_home" || fail 'cannot make the opencode restart fixture'
    render "$UG_REPO_ROOT/host/agent/agent-opencode" "$oc_root/code/agent-opencode" ROOT="$oc_root"
    chmod +x "$oc_root/code/agent-opencode"
    cat >"$oc_root/code/agent-env" <<EOF
ug_agent_env() {
  export HOME='$oc_home' TMPDIR='$UG_TMPDIR/tmp' PATH='$oc_root/code/bin:/usr/bin:/bin' OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1
}
EOF
    cat >"$oc_root/code/bin/opencode" <<EOF
#!/bin/bash
printf '%s leak=%s home=%s clean=%s\n' "\$*" "\${LEAK:-none}" "\${HOME:-none}" "\${UG_OPENCODE_CLEAN:-none}" >>'$calls'
case "\$1 \$2" in
  'service status')
    if [[ -f '$oc_root/started' ]]; then printf 'http://127.0.0.1:49375\n'; else printf 'stopped\n'; fi
    ;;
  'service restart')
    if [[ -f '$oc_root/restart-fails' ]]; then printf 'cannot bind the port\n' >&2; exit 1; fi
    : >'$oc_root/started'
    printf 'server started on http://127.0.0.1:49375\n'
    ;;
  *) exit 1 ;;
esac
EOF
    chmod +x "$oc_root/code/bin/opencode"

    out=$(LEAK=1 "$oc_root/code/agent-opencode" --restart 2>&1) || fail "the opencode restart failed: $out"
    assert_contains 'restarted http://127.0.0.1:49375' "$out" 'the supervisor restarts the service'
    assert_eq "service restart leak=none home=$oc_home clean=none
service status leak=none home=$oc_home clean=none" "$(cat "$calls")" \
      'the restart runs in the agent environment only'

    : >"$calls"
    out=$(LEAK=1 "$oc_root/code/agent-opencode" --once 2>&1) || fail "the opencode supervisor failed on a running service: $out"
    assert_eq "service status leak=none home=$oc_home clean=none" "$(cat "$calls")" \
      'the once mode leaves a running service alone and keeps the caller environment out'

    out=$("$oc_root/code/agent-opencode" --bogus 2>&1) && fail 'an unknown argument must fail'
    assert_contains 'usage: agent-opencode [--once|--restart]' "$out" 'the usage names both modes'

    : >"$oc_root/restart-fails"
    out=$("$oc_root/code/agent-opencode" --restart 2>&1) && fail 'a failed restart must fail'
    assert_contains 'cannot restart the service: cannot bind the port' "$out" \
      'the supervisor reports a failed restart and exits non-zero'
    rm -f "$oc_root/restart-fails"

    mv "$oc_root/code/agent-env" "$oc_root/code/agent-env.away" || fail 'cannot move agent-env away'
    out=$("$oc_root/code/agent-opencode" --once 2>&1) && fail 'a missing agent-env must fail'
    assert_contains "agent-opencode: cannot read $oc_root/code/agent-env; the owner runs host/bin/ug-agent-setup" "$out" \
      'the supervisor names the missing agent-env and the setup command'
    mv "$oc_root/code/agent-env.away" "$oc_root/code/agent-env" || fail 'cannot restore agent-env'
  ) || exit $?
}
