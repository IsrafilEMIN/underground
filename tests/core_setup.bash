csetup_sync_config() {
  local every=${1:-30}
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys:\n    - %s\nsource: https://example.invalid/config.git\nbranch: next\nevery: %s\nlog_days: 14\nproxy_port: 8443\n' \
    "$CA_NAME" "$CA_USER" "$CA_KEY" "$every" >"$CS_SYNC" || fail 'cannot write the sync config'
}

csetup_write_launchctl() {
  cat >"$CA_B/launchctl" <<'SH'
#!/bin/bash
st=$CA_STATE
printf '%s\n' "$*" >>"$st/launchctl.log"
print_open=0
close_print() { [ "$print_open" = 0 ] || printf '}\n'; }
trap 'close_print' EXIT
write_status() {
  dir="$CA_FS/Users/Shared/underground-status"
  mkdir -p "$dir"
  case $1 in
    ok)
      printf '{"format":1,"program":"underground","state":"ok","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"},{"name":"last look","text":"2026-12-26T00:00:00Z"}],"messages":[],"last_run":"2026-12-26T00:00:00Z","stale_after":"2026-12-27T00:00:00Z"}\n' >"$dir/.underground.$$" ;;
    no_commit)
      printf '{"format":1,"program":"underground","state":"ok","facts":[],"messages":[],"last_run":"2026-12-26T00:00:00Z","stale_after":"2026-12-27T00:00:00Z"}\n' >"$dir/.underground.$$" ;;
    invalid)
      printf '{not valid json\n' >"$dir/.underground.$$" ;;
    *)
      printf '{"format":1,"program":"underground","state":"attention","facts":[{"name":"delivered commit","text":"none"}],"messages":[{"id":"sync-failed","text":"the sync failed","do":"check the log","since":"2026-12-26T00:00:00Z"}],"last_run":"2026-12-26T00:00:00Z","stale_after":"2026-12-27T00:00:00Z"}\n' >"$dir/.underground.$$" ;;
  esac
  mv -f -- "$dir/.underground.$$" "$dir/underground.json"
}
print_disabled_services() {
  printf 'disabled services = {\n'
  printf '\t"underground.sources" => %s\n' "$1"
  if [ -e "$st/firewall_disabled" ]; then
    printf '\t"underground.firewall" => disabled\n'
  else
    printf '\t"underground.firewall" => enabled\n'
  fi
  if [ -e "$st/firewall_prod_disabled" ]; then
    printf '\t"underground.firewall-production" => disabled\n'
  else
    printf '\t"underground.firewall-production" => enabled\n'
  fi
  printf '}\n'
}
case $1 in
  list) cat "$st/launchctl"; exit 0 ;;
  print)
    case $2 in
      system/underground.tools)
        [ ! -e "$st/launchctl_system_print_fail" ] || exit 1
        if [ -e "$st/tools_daemon_appear_after_plan" ]; then
          n=$(cat "$st/tools_print_count" 2>/dev/null || printf 0)
          n=$((n + 1))
          printf '%s' "$n" >"$st/tools_print_count"
          if [ "$n" -lt 2 ]; then exit 1; fi
          if [ -e "$st/tools_daemon_unrelated" ]; then
            printf 'system/underground.tools = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
            print_open=1
            printf 'path = /tmp/unrelated-tools.plist\nprogram = /usr/bin/true\nusername = root\narguments = {\n/usr/bin/true\n}\nstate = waiting\n'
            exit 0
          fi
        fi
        [ -e "$st/tools_daemon_loaded" ] || exit 113
        printf 'system/underground.tools = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
        print_open=1
        if [ -e "$st/tools_daemon_wrong_identity" ]; then
          printf 'path = /Library/LaunchDaemons/underground.tools.plist\n'
          printf 'program = /opt/underground/bin/ug-tools\n'
          printf 'username = %s\n' "$CA_USER"
          printf 'arguments = {\n'
          printf '/opt/underground/bin/ug-tools\n'
          printf -- '--root\n'
          printf '/opt/underground\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        if [ -e "$st/tools_daemon_wrong_args" ]; then
          printf 'path = /Library/LaunchDaemons/underground.tools.plist\n'
          printf 'program = /opt/underground/bin/ug-tools\n'
          printf 'username = root\n'
          printf 'arguments = {\n'
          printf '/opt/underground/bin/ug-tools\n'
          printf -- '--root\n'
          printf '/tmp/wrong-root\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        printf 'path = /Library/LaunchDaemons/underground.tools.plist\n'
        printf 'program = /opt/underground/bin/ug-tools\n'
        if [ -e "$st/tools_explicit_root" ]; then printf 'username = root\n'; fi
        printf 'arguments = {\n'
        printf '/opt/underground/bin/ug-tools\n'
        printf -- '--root\n'
        printf '/opt/underground\n'
        printf '}\n'
        if [ -e "$st/tools_daemon_running" ]; then printf 'state = running\n\tpid = 999\n'; exit 0; fi
        printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'; exit 0 ;;
      system/underground.sources)
        [ ! -e "$st/launchctl_print_fail" ] || exit 1
        if [ -e "$st/sync_system_appear_after_plan" ]; then
          n=$(cat "$st/sync_system_print_count" 2>/dev/null || printf 0)
          n=$((n + 1))
          printf '%s' "$n" >"$st/sync_system_print_count"
          if [ "$n" -lt 2 ]; then exit 1; fi
          if [ -e "$st/sync_system_unrelated" ]; then
            printf 'system/underground.sources = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
            print_open=1
            printf 'path = /tmp/unrelated.plist\nprogram = /usr/bin/true\nusername = root\narguments = {\n/usr/bin/true\n}\nstate = waiting\n'
            exit 0
          fi
        fi
        [ -e "$st/sync_system_loaded" ] || exit 1
        printf 'system/underground.sources = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
        print_open=1
        printf 'print\n' >>"$st/launchctl_print_count"
        if [ -e "$st/sync_system_wrong_identity" ]; then
          printf 'path = /Library/LaunchDaemons/underground.sources.plist\n'
          printf 'program = /opt/underground/bin/ug-sync\n'
          printf 'username = root\n'
          printf 'arguments = {\n'
          printf '/opt/underground/bin/ug-sync\n'
          printf -- '--config\n'
          printf '/opt/underground/owner/host.yml\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        if [ -e "$st/sync_system_wrong_args" ]; then
          printf 'path = /Library/LaunchDaemons/underground.sources.plist\n'
          printf 'program = /opt/underground/bin/ug-sync\n'
          printf 'username = %s\n' "$CA_USER"
          printf 'arguments = {\n'
          printf '/opt/underground/bin/ug-sync\n'
          printf -- '--config\n'
          printf '/tmp/wrong-host.yml\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        printf 'path = /Library/LaunchDaemons/underground.sources.plist\n'
        printf 'program = /opt/underground/bin/ug-sync\n'
        printf 'username = %s\n' "$CA_USER"
        printf 'arguments = {\n'
        printf '/opt/underground/bin/ug-sync\n'
        printf -- '--config\n'
        printf '/opt/underground/owner/host.yml\n'
        printf '}\n'
        if [ -e "$st/sync_system_running" ]; then printf 'state = running\n\tpid = 999\n'; exit 0; fi
        if [ -e "$st/launchctl_no_fields" ]; then printf 'state = waiting\n'; exit 0; fi
        if [ -e "$st/launchctl_run_pending" ]; then
          if [ "$(cat "$st/launchctl_runs" 2>/dev/null || printf 1)" = 0 ]; then
            printf '1' >"$st/launchctl_runs"
            printf '0' >"$st/launchctl_exit"
            write_status ok
            printf 'state = running\n\tpid = 999\n\truns = 1\n\tlast exit code = 0\n'
            exit 0
          fi
          rm -f "$st/launchctl_run_pending"
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        printf 'state = waiting\n\truns = %s\n\tlast exit code = %s\n' "$(cat "$st/launchctl_runs" 2>/dev/null || printf 1)" "$(cat "$st/launchctl_exit" 2>/dev/null || printf 0)"
        exit 0 ;;
      gui/*/underground.sources)
        [ ! -e "$st/launchctl_print_fail" ] || exit 1
        [ -e "$st/sync_agent_loaded" ] || exit 1
        printf '%s = {\n\ttype = LaunchAgent\n\tdomain = %s\n' "$2" "${2%/*}"
        print_open=1
        printf 'print\n' >>"$st/launchctl_print_count"
        if [ -e "$st/sync_agent_wrong_identity" ]; then
          printf 'path = /Users/other/Library/LaunchAgents/underground.sources.plist\n'
          printf 'program = /usr/bin/ruby\n'
          printf 'arguments = {\n'
          printf '/usr/bin/ruby\n'
          printf '/tmp/other-sync\n'
          printf -- '--config\n'
          printf '/opt/underground/owner/host.yml\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        if [ -e "$st/sync_agent_wrong_args" ]; then
          printf 'path = /Users/%s/Library/LaunchAgents/underground.sources.plist\n' "$CA_USER"
          printf 'program = /usr/bin/ruby\n'
          printf 'arguments = {\n'
          printf '/usr/bin/ruby\n'
          printf '/tmp/other-sync\n'
          printf -- '--config\n'
          printf '/opt/underground/owner/host.yml\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        if [ -e "$st/sync_agent_wrong_config" ]; then
          printf 'path = /Users/%s/Library/LaunchAgents/underground.sources.plist\n' "$CA_USER"
          printf 'program = /usr/bin/ruby\n'
          printf 'arguments = {\n'
          printf '/usr/bin/ruby\n'
          printf '/opt/underground/bin/ug-sync\n'
          printf -- '--config\n'
          printf '/tmp/wrong-host.yml\n'
          printf '}\n'
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        printf 'path = /Users/%s/Library/LaunchAgents/underground.sources.plist\n' "$CA_USER"
        printf 'program = /usr/bin/ruby\n'
        printf 'arguments = {\n'
        printf '/usr/bin/ruby\n'
        printf '/opt/underground/bin/ug-sync\n'
        printf -- '--config\n'
        printf '/opt/underground/owner/host.yml\n'
        printf '}\n'
        if [ -e "$st/sync_agent_running" ]; then printf 'state = running\n\tpid = 999\n'; exit 0; fi
        if [ -e "$st/launchctl_no_fields" ]; then printf 'state = waiting\n'; exit 0; fi
        if [ -e "$st/launchctl_run_pending" ]; then
          if [ "$(cat "$st/launchctl_runs" 2>/dev/null || printf 1)" = 0 ]; then
            printf '1' >"$st/launchctl_runs"
            printf '0' >"$st/launchctl_exit"
            write_status ok
            printf 'state = running\n\tpid = 999\n\truns = 1\n\tlast exit code = 0\n'
            exit 0
          fi
          rm -f "$st/launchctl_run_pending"
          printf 'state = waiting\n\truns = 1\n\tlast exit code = 0\n'
          exit 0
        fi
        printf 'state = waiting\n\truns = %s\n\tlast exit code = %s\n' "$(cat "$st/launchctl_runs" 2>/dev/null || printf 1)" "$(cat "$st/launchctl_exit" 2>/dev/null || printf 0)"
        exit 0 ;;
      gui/*/*)
        [ ! -e "$st/launchctl_gui_fail" ] || exit 1
        [ "${2##*/}" = com.underground.agent-dream ] || exit 1
        printf 'state = running\n\tpid = %s\n' "$(cat "$st/launchctl_gui_pid" 2>/dev/null || printf 456)"
        exit 0 ;;
      gui/*)
        [ ! -e "$st/launchctl_gui_fail" ] || exit 1
        exit 0 ;;
      system/underground.firewall)
        [ -e "$st/firewall_loaded" ] || exit 1
        printf 'system/underground.firewall = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
        print_open=1
        if [ -e "$st/firewall_running" ]; then printf 'state = running\n'; else printf 'state = waiting\n'; fi
        if [ -e "$st/firewall_loaded_mismatch" ]; then
          printf 'path = /tmp/underground.firewall.plist\n'
          printf 'program = /tmp/other-loader\n'
          printf 'arguments = {\n'
          printf '/tmp/other-loader\n'
          printf -- '--root\n'
          printf '/tmp\n'
          printf '}\n'
        else
          printf 'path = /Library/LaunchDaemons/underground.firewall.plist\n'
          printf 'program = /opt/underground/pf-load\n'
          printf 'arguments = {\n'
          printf '/opt/underground/pf-load\n'
          printf -- '--root\n'
          printf '/opt/underground\n'
          printf '}\n'
        fi
        printf 'runs = %s\n' "$(cat "$st/firewall_runs" 2>/dev/null || printf 0)"
        printf 'last exit code = %s\n' "$(cat "$st/firewall_exit" 2>/dev/null || printf 0)"
        exit 0 ;;
      system/underground.firewall-production)
        [ -e "$st/firewall_prod_loaded" ] || exit 1
        printf 'system/underground.firewall-production = {\n\ttype = LaunchDaemon\n\tdomain = system\n'
        print_open=1
        if [ -e "$st/firewall_prod_running" ]; then printf 'state = running\n'; else printf 'state = waiting\n'; fi
        if [ -e "$st/firewall_prod_loaded_mismatch" ]; then
          printf 'path = /tmp/underground.firewall-production.plist\n'
          printf 'program = /tmp/other-loader\n'
          printf 'arguments = {\n'
          printf '/tmp/other-loader\n'
          printf -- '--root\n'
          printf '/tmp\n'
          printf '}\n'
        else
          printf 'path = /Library/LaunchDaemons/underground.firewall-production.plist\n'
          printf 'program = /opt/underground/pf-load-production\n'
          printf 'arguments = {\n'
          printf '/opt/underground/pf-load-production\n'
          printf -- '--root\n'
          printf '/opt/underground\n'
          printf '}\n'
        fi
        printf 'runs = %s\n' "$(cat "$st/firewall_prod_runs" 2>/dev/null || printf 0)"
        printf 'last exit code = %s\n' "$(cat "$st/firewall_prod_exit" 2>/dev/null || printf 0)"
        exit 0 ;;
      *) exit 1 ;;
    esac ;;
  print-disabled)
    if [ "$2" = system ]; then
      if [ -e "$st/sync_system_disabled_unreadable" ] || [ -e "$st/firewall_disabled_unreadable" ]; then exit 1; fi
      if [ -e "$st/sync_system_disabled_toggle" ]; then
        n=$(cat "$st/print_disabled_count" 2>/dev/null || printf 0)
        n=$((n + 1))
        printf '%s' "$n" >"$st/print_disabled_count"
        if [ "$n" -ge 3 ]; then
          print_disabled_services disabled
        else
          print_disabled_services enabled
        fi
        exit 0
      fi
      if [ -e "$st/sync_system_disabled" ]; then
        print_disabled_services disabled
      else
        print_disabled_services enabled
      fi
      exit 0
    fi
    exit 1 ;;
  enable) exit 0 ;;
  kickstart)
    if [ -e "$st/launchctl_unsupported" ]; then printf 'Unrecognized subcommand: kickstart\n' >&2; exit 64; fi
    shift
    [ "${1:-}" = "-k" ] && shift
    case "${1:-}" in
      system/underground.firewall)
        [ -e "$st/firewall_loaded" ] || exit 3
        [ ! -e "$st/firewall_kickstart_fail" ] || exit 1
        runs=$(cat "$st/firewall_runs" 2>/dev/null || printf 0)
        [ -n "$runs" ] || runs=0
        printf '%s' "$((runs + 1))" >"$st/firewall_runs"
        if [ -e "$st/firewall_run_exit" ]; then cat "$st/firewall_run_exit" >"$st/firewall_exit"; else printf '0' >"$st/firewall_exit"; fi
        exit 0 ;;
      system/underground.firewall-production)
        [ -e "$st/firewall_prod_loaded" ] || exit 3
        [ ! -e "$st/firewall_prod_kickstart_fail" ] || exit 1
        runs=$(cat "$st/firewall_prod_runs" 2>/dev/null || printf 0)
        [ -n "$runs" ] || runs=0
        printf '%s' "$((runs + 1))" >"$st/firewall_prod_runs"
        if [ -e "$st/firewall_prod_run_exit" ]; then cat "$st/firewall_prod_run_exit" >"$st/firewall_prod_exit"; else printf '0' >"$st/firewall_prod_exit"; fi
        exit 0 ;;
      *) exit 1 ;;
    esac ;;
  bootout)
    case $2 in
      system/underground.tools)
        [ ! -e "$st/launchctl_system_bootout_fail" ] || exit 1
        if [ -e "$st/tools_daemon_running" ]; then printf 'still running\n' >&2; exit 1; fi
        if [ -e "$st/tools_daemon_loaded" ]; then rm -f "$st/tools_daemon_loaded"; exit 0; fi
        exit 3 ;;
      system/underground.sources)
        [ ! -e "$st/launchctl_bootout_fail" ] || exit 1
        if [ -e "$st/sync_system_running" ]; then printf 'still running\n' >&2; exit 1; fi
        if [ -e "$st/sync_system_loaded" ]; then rm -f "$st/sync_system_loaded" "$st/launchctl_runs" "$st/launchctl_exit"; exit 0; fi
        exit 3 ;;
      gui/*/underground.sources)
        [ ! -e "$st/launchctl_bootout_fail" ] || exit 1
        if [ -e "$st/sync_agent_running" ]; then printf 'still running\n' >&2; exit 1; fi
        if [ -e "$st/sync_agent_loaded" ]; then rm -f "$st/sync_agent_loaded" "$st/launchctl_runs" "$st/launchctl_exit"; exit 0; fi
        exit 3 ;;
      system/underground.firewall)
        [ ! -e "$st/firewall_bootout_fail" ] || exit 1
        if [ -e "$st/firewall_loaded" ]; then rm -f "$st/firewall_loaded"; exit 0; fi
        exit 3 ;;
      system/underground.firewall-production)
        [ ! -e "$st/firewall_prod_bootout_fail" ] || exit 1
        if [ -e "$st/firewall_prod_loaded" ]; then rm -f "$st/firewall_prod_loaded"; exit 0; fi
        exit 3 ;;
      *) exit 0 ;;
    esac ;;
  bootstrap)
    if [ -e "$st/launchctl_unsupported" ]; then printf 'Unrecognized subcommand: bootstrap\n' >&2; exit 64; fi
    case $2 in
      system)
        case $3 in
          */underground.firewall.plist)
            [ ! -e "$st/firewall_bootstrap_fail" ] || exit 1
            [ -f "$3" ] || exit 1
            touch "$st/firewall_loaded"
            printf '1' >"$st/firewall_runs"
            if [ -e "$st/firewall_run_exit" ]; then cat "$st/firewall_run_exit" >"$st/firewall_exit"; else printf '0' >"$st/firewall_exit"; fi
            exit 0 ;;
          */underground.firewall-production.plist)
            [ ! -e "$st/firewall_prod_bootstrap_fail" ] || exit 1
            [ -f "$3" ] || exit 1
            touch "$st/firewall_prod_loaded"
            printf '1' >"$st/firewall_prod_runs"
            if [ -e "$st/firewall_prod_run_exit" ]; then cat "$st/firewall_prod_run_exit" >"$st/firewall_prod_exit"; else printf '0' >"$st/firewall_prod_exit"; fi
            exit 0 ;;
          */underground.tools.plist)
            [ ! -e "$st/launchctl_system_bootstrap_fail" ] || exit 1
            [ -f "$3" ] || exit 1
            touch "$st/tools_daemon_loaded"
            exit 0 ;;
          */underground.sources.plist)
            if [ -e "$st/launchctl_bootstrap_fail" ]; then
              if [ -e "$st/launchctl_sync_writes" ] && [ -d "$CA_FS/opt/underground/owner" ]; then
                mkdir -p "$CA_FS/opt/underground/owner/fetched" "$CA_FS/opt/underground/config/commit0" "$CA_FS/Users/Shared/underground-status"
                printf 'data\n' >"$CA_FS/opt/underground/owner/fetched/blob"
                printf 'store\n' >"$CA_FS/opt/underground/config/commit0/keep"
                ln -s commit0 "$CA_FS/opt/underground/config/current"
                printf '{"format":1}\n' >"$CA_FS/Users/Shared/underground-status/underground.json"
              fi
              exit 1
            fi
            [ -f "$3" ] || exit 1
            touch "$st/sync_system_loaded"
            if [ -e "$st/launchctl_run_pending" ]; then
              printf '0' >"$st/launchctl_runs"
              printf '0' >"$st/launchctl_exit"
              exit 0
            fi
            code=0
            if [ -e "$st/launchctl_run_fail" ]; then
              code=$(cat "$st/launchctl_run_fail" 2>/dev/null || printf 1)
              [ -n "$code" ] || code=1
            fi
            printf '1' >"$st/launchctl_runs"
            printf '%s' "$code" >"$st/launchctl_exit"
            if [ -e "$st/launchctl_skip_status_write" ]; then exit 0; fi
            if [ -e "$st/launchctl_bad_status_json" ]; then write_status invalid
            elif [ -e "$st/launchctl_missing_commit" ]; then write_status no_commit
            elif [ -e "$st/launchctl_attention_status" ]; then write_status attention
            elif [ "$code" = 0 ]; then write_status ok
            else write_status attention; fi
            exit 0 ;;
          *) exit 1 ;;
        esac ;;
    esac
    if [ -e "$st/launchctl_bootstrap_fail" ]; then
      if [ -e "$st/launchctl_sync_writes" ] && [ -d "$CA_FS/opt/underground/owner" ]; then
        mkdir -p "$CA_FS/opt/underground/owner/fetched" "$CA_FS/opt/underground/config/commit0" "$CA_FS/Users/Shared/underground-status"
        printf 'data\n' >"$CA_FS/opt/underground/owner/fetched/blob"
        printf 'store\n' >"$CA_FS/opt/underground/config/commit0/keep"
        ln -s commit0 "$CA_FS/opt/underground/config/current"
        printf '{"format":1}\n' >"$CA_FS/Users/Shared/underground-status/underground.json"
      fi
      exit 1
    fi
    [ -f "$3" ] || exit 1
    touch "$st/sync_agent_loaded"
    if [ -e "$st/launchctl_run_pending" ]; then
      printf '0' >"$st/launchctl_runs"
      printf '0' >"$st/launchctl_exit"
      exit 0
    fi
    code=0
    if [ -e "$st/launchctl_run_fail" ]; then
      code=$(cat "$st/launchctl_run_fail" 2>/dev/null || printf 1)
      [ -n "$code" ] || code=1
    fi
    printf '1' >"$st/launchctl_runs"
    printf '%s' "$code" >"$st/launchctl_exit"
    if [ -e "$st/launchctl_skip_status_write" ]; then exit 0; fi
    if [ -e "$st/launchctl_bad_status_json" ]; then write_status invalid
    elif [ -e "$st/launchctl_missing_commit" ]; then write_status no_commit
    elif [ -e "$st/launchctl_attention_status" ]; then write_status attention
    elif [ "$code" = 0 ]; then write_status ok
    else write_status attention; fi
    exit 0 ;;
  *) exit 1 ;;
esac
SH
  chmod +x "$CA_B/launchctl" || fail 'cannot make the launchctl stub executable'
}

csetup_fixture() {
  ca_fixture
  source "$UG_REPO_ROOT/core/lib/tools-setup.bash" || fail 'cannot read tools-setup.bash'
  CS_HOME=/Users/$CA_NAME
  source "$UG_REPO_ROOT/core/lib/sync-setup.bash" || fail 'cannot read sync-setup.bash'
  cfg_sync=0; cfg_sync_json=''; cfg_source=''; cfg_branch=''; cfg_every=''; cfg_log_days=''; cfg_proxy_port=''; cfg_sync_at_boot=0
  ug_sync_bootstrap_tries=1
  ug_sync_idle_wait=1
  ug_sync_run_wait=3
  CS_SYNC=$CA_T/host-sync.yml
  mkdir -p "$CA_FS/Users/Shared" "$CA_FS/etc/ssh" "$CA_FS$CA_HOME/Library" "$CA_FS$CA_HOME/Library/LaunchAgents" || fail 'cannot make sync fixture folders'
  chmod 1777 "$CA_FS/Users/Shared" || fail 'cannot set Shared mode'
  chmod 755 "$CA_FS/etc/ssh" "$CA_FS$CA_HOME/Library" "$CA_FS$CA_HOME/Library/LaunchAgents" || fail 'cannot set sync fixture modes'
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHOSTKEY root@test\n' >"$CA_FS/etc/ssh/ssh_host_ed25519_key.pub" || fail 'cannot write the test host key'
  chmod 644 "$CA_FS/etc/ssh/ssh_host_ed25519_key.pub" || fail 'cannot set the host key mode'
  : >"$CA_ST/launchctl.log"
  : >"$CA_ST/launchctl_print_count"
  csetup_write_launchctl
  csetup_sync_config 30
}

csetup_install_account() {
  ca_root install
  assert_eq 0 "$CA_RC" "step1 install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'step1 install ends PASS'
}

csetup_stage_sync() {
  local rc=0
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "sync config loads ($ug_config_error)"
  assert_eq 1 "$cfg_sync" 'sync config sets the sync flag'
  printf '%s\n' "$cfg_sync_json" >"$CA_ROOT/host.json" || fail 'cannot stage host.json'
  chmod 600 "$CA_ROOT/host.json" || fail 'cannot set host.json mode'
  if ! grep -qx $'sync\t1' "$CA_ROOT/values"; then
    printf 'sync\t1\n' >>"$CA_ROOT/values" || fail 'cannot stage the sync flag'
  fi
}

csetup_stage_account() {
  /bin/rm -f "$CA_ROOT/host.json"
  printf 'name\t%s\nowner\t%s\nowner_home\t%s\nfolder\t/opt/underground\nkey_file\t%s\n' \
    "$CA_NAME" "$CA_USER" "$CA_HOME" "$CA_KEY" >"$CA_ROOT/values" || fail 'cannot stage the account values'
}

csetup_install_sync() {
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "sync install succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'sync install ends PASS'
}

csetup_seed_data() {
  mkdir -p "$CA_FS/opt/underground/owner/fetched" "$CA_FS/opt/underground/config/commit1" || fail 'cannot make retained folders'
  printf 'data\n' >"$CA_FS/opt/underground/owner/fetched/blob" || fail 'cannot write retained data'
  printf 'store\n' >"$CA_FS/opt/underground/config/commit1/keep" || fail 'cannot write retained store'
  ln -s commit1 "$CA_FS/opt/underground/config/current" || fail 'cannot make the store current link'
  printf '{"format":1,"program":"underground","state":"ok","facts":[{"name":"delivered commit","text":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],"messages":[],"last_run":"2026-12-26T00:00:00Z","stale_after":"2026-12-27T00:00:00Z"}\n' >"$CA_FS/Users/Shared/underground-status/underground.json" || fail 'cannot write published status'
  ln -s /opt/underground/config/current "$CA_FS$CS_HOME/current" || fail 'cannot make the agent link'
}

csetup_assert_sync_runtime_gone() {
  [[ ! -e $CA_FS/opt/underground/bin && ! -L $CA_FS/opt/underground/bin ]] || fail 'bin folder remains'
  [[ ! -e $CA_FS/opt/underground/lib && ! -L $CA_FS/opt/underground/lib ]] || fail 'lib folder remains'
  [[ ! -e $CA_FS/opt/underground/owner/host.yml && ! -L $CA_FS/opt/underground/owner/host.yml ]] || fail 'installed host.yml remains'
  [[ ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'LaunchAgent plist remains'
  [[ ! -e $CA_ST/sync_agent_loaded ]] || fail 'LaunchAgent is still loaded'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.sources.plist ]] || fail 'sync LaunchDaemon plist remains'
  [[ ! -e $CA_ST/sync_system_loaded ]] || fail 'sync LaunchDaemon is still loaded'
  [[ ! -e $CA_FS/Library/LaunchDaemons/underground.tools.plist ]] || fail 'tools LaunchDaemon plist remains'
  [[ ! -e $CA_ST/tools_daemon_loaded ]] || fail 'tools LaunchDaemon is still loaded'
}

t_45_1() {
  csetup_fixture
  local rc=0
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "sync config loads ($ug_config_error)"
  assert_eq 1 "$cfg_sync" 'the sync flag is set'
  assert_eq next "$cfg_branch" 'branch next is read'
  assert_eq 30 "$cfg_every" 'every is read'
  assert_eq 14 "$cfg_log_days" 'log_days is read'
  assert_eq https://example.invalid/config.git "$cfg_source" 'source is read'
  assert_contains '"account"' "$cfg_sync_json" 'normalized settings include the account'
  assert_contains '"branch":"next"' "$cfg_sync_json" 'normalized settings include branch next'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: next\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  rc=0; ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "sync defaults load ($ug_config_error)"
  assert_eq 60 "$cfg_every" 'every defaults to 60'
  assert_eq 30 "$cfg_log_days" 'log_days defaults to 30'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: next\ngit_auth: /tmp/example-git-key\nkey_dir: /tmp/example-keys\nalert: ["/usr/bin/true"]\nsecrets:\n  token: /tmp/example-token\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  rc=0; ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "optional sync fields load ($ug_config_error)"
  assert_contains '"alert"' "$cfg_sync_json" 'normalized settings include alert'
  assert_contains '"secrets"' "$cfg_sync_json" 'normalized settings include secrets'
  rc=0; ug_config_load "$CA_CONFIG" || rc=$?
  assert_eq 0 "$rc" "account-only config still loads ($ug_config_error)"
  assert_eq 0 "$cfg_sync" 'account-only config leaves the sync flag clear'
}

t_45_2() {
  csetup_fixture
  local rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: main\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "an explicit main branch loads ($ug_config_error)"
  assert_eq main "$cfg_branch" 'explicit main branch is kept'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: release/2026-12\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "an explicit custom branch loads ($ug_config_error)"
  assert_eq release/2026-12 "$cfg_branch" 'explicit custom branch is kept'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'a missing branch is refused'
  assert_contains 'missing branch' "$ug_config_error" 'the missing branch is named'
  [[ $ug_config_error != *"$CA_KEY_LINE"* ]] || fail 'the error does not disclose a public key line'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: ../bad\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'an invalid branch is refused'
  assert_contains 'branch' "$ug_config_error" 'the invalid branch is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: HEAD\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'the reserved HEAD branch is refused'
  assert_contains 'branch' "$ug_config_error" 'the reserved branch is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nbranch: next\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'sync fields without source are refused'
  assert_contains 'source' "$ug_config_error" 'the missing source is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nsource: https://example.invalid/config.git\nbranch: next\nevery: 0\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'every zero is refused'
  assert_contains 'every' "$ug_config_error" 'the bad every is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nweird: 1\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'an unknown field is refused'
  assert_contains 'weird' "$ug_config_error" 'the unknown field is named'
  rc=0
  printf 'account:\n  name: %s\n  owner: %s\n  folder: /opt/underground\n  login_keys: [%s]\nmodules: x\n' "$CA_NAME" "$CA_USER" "$CA_KEY" >"$CS_SYNC"
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 78 "$rc" 'a later-step field is refused'
  assert_contains 'not built yet' "$ug_config_error" 'the later-step field says not built yet'
  rc=0
  csetup_sync_config 30
  ug_config_load "$CS_SYNC" || rc=$?
  assert_eq 0 "$rc" "a valid sync config loads ($ug_config_error)"
  assert_eq 1 "$cfg_sync" 'a valid sync config sets the sync flag'
  assert_eq https://example.invalid/config.git "$cfg_source" 'a valid sync config reads source'
  assert_eq next "$cfg_branch" 'a valid sync config reads branch next'
  assert_eq 30 "$cfg_every" 'a valid sync config reads every'
  assert_eq 14 "$cfg_log_days" 'a valid sync config reads log_days'
  assert_contains '"branch":"next"' "$cfg_sync_json" 'a valid sync config normalizes the settings'
}

t_45_3() {
  csetup_fixture
  csetup_stage_sync
  ug_plan_build
  assert_eq 2 "$(ug_plan_code)" 'a source plan without an account is refused with 2'
  assert_contains 'account installed first' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the refusal says to install the account first'
  ca_root install
  assert_eq 2 "$CA_RC" 'install with source and no account exits refused'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the refused run ends with FAIL preflight'
  assert_contains 'account installed first' "$(<"$CA_ERR")" 'the root run names the missing account'
  [[ ! -e $CA_FS/opt/underground && ! -e $CA_FS$CS_HOME ]] || fail 'nothing is created when the account is missing'
  if grep -q 'bootstrap\|underground.sources' "$CA_ST/launchctl.log"; then fail 'no LaunchAgent is touched'; fi
}

t_45_4() {
  csetup_fixture
  csetup_install_account
  local before_record before_ssh before_group uid log plist rec before_dscl before_pf
  before_record=$(<"$CA_FS/opt/underground/record")
  before_ssh=$(<"$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")
  before_group=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); puts JSON.generate(d["groups"]["com.apple.access_ssh"])' "$CA_ST/dscl.json")
  before_dscl=$(wc -l <"$CA_ST/dscl.log")
  before_pf=$(wc -l <"$CA_ST/pfctl.log")
  csetup_install_sync
  uid=$(ug_user_uid "$CA_USER")
  assert_eq 700 "$(ug_mode_of "$CA_FS/opt/underground/owner")" 'owner folder mode is 700'
  assert_eq 755 "$(ug_mode_of "$CA_FS/opt/underground/config")" 'store folder mode is 755'
  assert_eq 755 "$(ug_mode_of "$CA_FS/opt/underground/bin")" 'bin folder mode is 755'
  assert_eq 755 "$(ug_mode_of "$CA_FS/opt/underground/lib")" 'lib folder mode is 755'
  assert_eq 755 "$(ug_mode_of "$CA_FS/Users/Shared/underground-status")" 'status folder mode is 755'
  local f
  for f in ug-sync ug-status ug-log ug-secret ug-link; do
    assert_eq 555 "$(ug_mode_of "$CA_FS/opt/underground/bin/$f")" "command $f mode is 555"
    cmp -s "$UG_REPO_ROOT/core/bin/$f" "$CA_FS/opt/underground/bin/$f" || fail "command $f matches the staged program"
  done
  for f in sync.rb source.rb places.rb links.rb messages.rb exit-codes; do
    assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/lib/$f")" "library $f mode is 444"
    cmp -s "$UG_REPO_ROOT/core/lib/$f" "$CA_FS/opt/underground/lib/$f" || fail "library $f matches the staged program"
  done
  assert_eq 444 "$(ug_mode_of "$CA_FS/opt/underground/lib/known_hosts")" 'known_hosts mode is 444'
  assert_eq '127.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHOSTKEY root@test' "$(<"$CA_FS/opt/underground/lib/known_hosts")" 'known_hosts pins the ed25519 host key on 127.0.0.1'
  assert_eq 600 "$(ug_mode_of "$CA_FS/opt/underground/owner/host.yml")" 'installed host.yml mode is 600'
  local host; host=$(<"$CA_FS/opt/underground/owner/host.yml")
  assert_contains '"branch":"next"' "$host" 'installed host.yml holds normalized branch next'
  assert_contains '"every":30' "$host" 'installed host.yml holds every'
  plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist
  assert_eq 644 "$(ug_mode_of "$plist")" 'LaunchAgent plist mode is 644'
  local p; p=$(<"$plist")
  assert_contains '<string>underground.sources</string>' "$p" 'the LaunchAgent label is underground.sources'
  assert_contains '<string>/usr/bin/ruby</string>' "$p" 'the LaunchAgent runs with system Ruby'
  assert_contains '<string>/opt/underground/owner/host.yml</string>' "$p" 'the LaunchAgent passes the installed config'
  assert_contains '<string>--config</string>' "$p" 'the LaunchAgent passes --config'
  assert_contains '<integer>30</integer>' "$p" 'the LaunchAgent StartInterval is every'
  log=$(<"$CA_ST/launchctl.log")
  assert_contains "bootstrap gui/$uid $plist" "$log" 'bootstrap uses the real owner gui domain'
  assert_contains "print gui/$uid/underground.sources" "$log" 'the agent status is checked in the real owner gui domain'
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_record" "$rec" 'the account record lines stay'
  for f in syncowner syncconfig syncstatus synchost syncbin synclib syncagent; do
    [[ $rec == *"$f "* ]] || fail "the record names $f"
  done
  assert_eq "$before_ssh" "$(<"$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")" 'the ssh file stays unchanged'
  local after_group
  after_group=$(/usr/bin/ruby -rjson -e 'd=JSON.parse(File.read(ARGV[0])); puts JSON.generate(d["groups"]["com.apple.access_ssh"])' "$CA_ST/dscl.json")
  assert_eq "$before_group" "$after_group" 'the ssh group stays unchanged'
  if tail -n +"$((before_dscl + 1))" "$CA_ST/dscl.log" | grep -Eq " -?(create|delete) /Users/$CA_NAME|dseditgroup -o edit"; then fail 'adding sync does not edit the account or ssh group'; fi
  if tail -n +"$((before_pf + 1))" "$CA_ST/pfctl.log" | grep -q -- '-q -a com.apple/opt-underground'; then fail 'adding sync does not reload the firewall'; fi
}

t_45_5() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  csetup_seed_data
  csetup_sync_config 45
  csetup_stage_sync
  local plist host before_plist before_host rec uid k
  plist=$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist
  before_plist=$(<"$plist")
  before_host=$(<"$CA_FS/opt/underground/owner/host.yml")
  ca_root install
  assert_eq 2 "$CA_RC" 'an active sync refuses an in-place update with 2'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the refused update ends with FAIL preflight'
  assert_contains 'remove-sync' "$(<"$CA_ERR")" 'the refusal says to remove sync first'
  assert_eq "$before_plist" "$(<"$plist")" 'the active plist stays unchanged on refusal'
  assert_eq "$before_host" "$(<"$CA_FS/opt/underground/owner/host.yml")" 'the active host.yml stays unchanged on refusal'
  assert_eq data "$(<"$CA_FS/opt/underground/owner/fetched/blob")" 'owner data stays on refused update'
  assert_eq store "$(<"$CA_FS/opt/underground/config/commit1/keep")" 'store data stays on refused update'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit1 ]] || fail 'the store current link stays on refused update'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync before update succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync before update ends PASS'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit1 ]] || fail 'remove-sync keeps the store current link'
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "re-enable with the new interval succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 're-enable with the new interval ends PASS'
  assert_contains '<integer>45</integer>' "$(<"$plist")" 'the updated interval is in the plist'
  host=$(<"$CA_FS/opt/underground/owner/host.yml")
  assert_contains '"every":45' "$host" 'the updated interval is in host.yml'
  assert_eq data "$(<"$CA_FS/opt/underground/owner/fetched/blob")" 'owner data stays on update'
  assert_eq store "$(<"$CA_FS/opt/underground/config/commit1/keep")" 'store data stays on update'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit1 ]] || fail 'the store current link stays on update'
  [[ -e $CA_FS/Users/Shared/underground-status/underground.json && -L $CA_FS$CS_HOME/current ]] || fail 'published status and link stay on update'
  rec=$(<"$CA_FS/opt/underground/record")
  for k in syncowner syncconfig syncstatus synchost syncbin synclib syncagent; do
    awk -v k="$k" '$1 == k { n++ } END { exit !(n == 1) }' "$CA_FS/opt/underground/record" || fail "the record names $k once"
  done
  uid=$(ug_user_uid "$CA_USER")
  [[ $(grep -c "bootstrap gui/$uid " "$CA_ST/launchctl.log") -ge 2 ]] || fail 're-enable bootstraps the LaunchAgent again'
  [[ $(grep -c "bootout gui/$uid/underground.sources" "$CA_ST/launchctl.log") -ge 1 ]] || fail 'remove-sync unloads the LaunchAgent first'
}

t_45_6() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  local before out
  before=$(tree_digest "$CA_FS/opt/underground")
  ug_plan_build
  assert_eq 0 "${#ug_plan_refusals[@]}" 'the existing step1 account allows sync'
  out=$(ug_plan_print)
  assert_contains 'keep account' "$out" 'the plan keeps the account unchanged'
  assert_contains 'install commands under /opt/underground/bin' "$out" 'the plan lists commands'
  assert_contains 'install libraries under /opt/underground/lib' "$out" 'the plan lists libraries'
  assert_contains 'install LaunchAgent underground.sources' "$out" 'the plan lists the LaunchAgent'
  assert_eq "$before" "$(tree_digest "$CA_FS/opt/underground")" 'planning changes nothing'
  csetup_fixture
  local rc=0
  ca_cli --config "$CS_SYNC" --check >"$CA_T/out" 2>"$CA_T/err" || rc=$?
  assert_eq 2 "$rc" 'check with source on a fresh host exits refused'
  assert_contains 'account installed first' "$(<"$CA_T/err")" 'check names the missing account'
  [[ ! -s $CA_ST/sudo.log ]] || fail 'check does not call sudo'
  [[ ! -e $CA_FS/opt/underground ]] || fail 'check creates nothing'
}

t_45_7() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  csetup_seed_data
  local before_account
  before_account=$(grep -vE '^(sync|tool)' "$CA_FS/opt/underground/record")
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
  assert_contains 'live side: same' "$(<"$CA_OUT")" 'remove-sync compares the live side'
  [[ $(<"$CA_FS/opt/underground/owner/fetched/blob") == data ]] || fail 'owner data stays after remove-sync'
  [[ $(<"$CA_FS/opt/underground/config/commit1/keep") == store ]] || fail 'store commits stay after remove-sync'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit1 ]] || fail 'remove-sync keeps the store current link'
  [[ -e $CA_FS/Users/Shared/underground-status/underground.json ]] || fail 'published status stays after remove-sync'
  [[ -L $CA_FS$CS_HOME/current ]] || fail 'agent link stays after remove-sync'
  local rec uid
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_account" "$rec" 'the account record lines stay after remove-sync'
  for k in syncowner syncconfig syncstatus; do [[ $rec == *"$k "* ]] || fail "the marker keeps $k"; done
  for k in synchost syncbin synclib syncagent; do [[ $rec != *"$k "* ]] || fail "the record drops $k"; done
  uid=$(ug_user_uid "$CA_USER")
  assert_contains "bootout gui/$uid/underground.sources" "$(<"$CA_ST/launchctl.log")" 'remove-sync boots the LaunchAgent out'
  [[ -d $CA_FS/opt/underground/owner && -d $CA_FS/opt/underground/config && -d $CA_FS/Users/Shared/underground-status ]] || fail 'retained folders stay'
  ug_user_exists "$CA_NAME" || fail 'the account user stays'
}

t_45_8() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  csetup_seed_data
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds ($(<"$CA_ERR"))"
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "re-enable succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 're-enable ends PASS'
  [[ -x $CA_FS/opt/underground/bin/ug-sync && -f $CA_FS/opt/underground/lib/known_hosts && -f $CA_FS/opt/underground/owner/host.yml ]] || fail 're-enable restores the runtime'
  [[ -e $CA_ST/sync_agent_loaded && -f $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 're-enable restores the LaunchAgent'
  [[ $(<"$CA_FS/opt/underground/owner/fetched/blob") == data && $(<"$CA_FS/opt/underground/config/commit1/keep") == store ]] || fail 're-enable keeps retained data and store'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit1 ]] || fail 're-enable keeps the store current link'
  [[ -e $CA_FS/Users/Shared/underground-status/underground.json && -L $CA_FS$CS_HOME/current ]] || fail 're-enable keeps published status and link'
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  local k
  for k in syncowner syncconfig syncstatus synchost syncbin synclib syncagent; do [[ $rec == *"$k "* ]] || fail "re-enable restores $k"; done
}

t_45_9() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ca_root remove
  assert_eq 77 "$CA_RC" 'remove refuses while sync is installed'
  assert_eq 'FAIL remove' "$(tail -n 1 "$CA_OUT")" 'the refusal ends with FAIL remove'
  assert_contains 'remove-sync' "$(<"$CA_ERR")" 'the refusal says to remove sync first'
  ug_user_exists "$CA_NAME" || fail 'the user stays while sync is installed'
  [[ -x $CA_FS/opt/underground/bin/ug-sync && -e $CA_ST/sync_agent_loaded ]] || fail 'sync stays while removal is refused'
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds ($(<"$CA_ERR"))"
  ca_root remove
  assert_eq 77 "$CA_RC" 'remove refuses with retained sync markers'
  assert_eq 'FAIL remove' "$(tail -n 1 "$CA_OUT")" 'the retained-data refusal ends with FAIL remove'
  assert_contains 'remove-sync' "$(<"$CA_ERR")" 'the retained-data refusal names remove-sync'
  ug_user_exists "$CA_NAME" || fail 'the user stays with retained sync data'
  [[ -d $CA_FS/opt/underground/owner && -d $CA_FS/opt/underground/config ]] || fail 'retained folders stay on refused account removal'
}

t_45_10() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ug_config_load "$CA_CONFIG" || fail "account-only config loads ($ug_config_error)"
  assert_eq 0 "$cfg_sync" 'the account-only config clears the sync flag'
  ug_plan_build
  assert_eq 2 "$(ug_plan_code)" 'an account-only plan with sync markers is refused with 2'
  assert_contains 'sync is installed' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the refusal names the sync marker'
  csetup_stage_account
  ca_root install
  assert_eq 2 "$CA_RC" 'an account-only install with sync markers exits refused'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the refused install ends with FAIL preflight'
  assert_contains 'sync is installed' "$(<"$CA_ERR")" 'the root run names the sync marker'
  [[ -x $CA_FS/opt/underground/bin/ug-sync && -e $CA_ST/sync_agent_loaded ]] || fail 'sync stays on a refused account-only run'
}

t_45_11() {
  csetup_fixture
  csetup_install_account
  local before_record before_ssh lines
  before_record=$(<"$CA_FS/opt/underground/record")
  before_ssh=$(<"$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")
  lines=$(wc -l <"$CA_ST/dscl.log")
  csetup_stage_sync
  ca_root prove
  assert_eq 0 "$CA_RC" "sync prove succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'sync prove ends PASS'
  assert_eq STEP "$(awk 'NR==1 { print $1 }' "$CA_OUT")" 'sync prove prints one table'
  local out; out=$(<"$CA_OUT")
  assert_contains 'live after install' "$out" 'the table names the first comparison'
  assert_contains 'live after remove' "$out" 'the table names the comparison after undo'
  assert_contains 'live after second install' "$out" 'the table names the second install comparison'
  assert_contains 'remove sync' "$out" 'the table has the sync remove row'
  assert_contains 'sync agent' "$out" 'the table has the sync agent row'
  assert_contains 'user' "$out" 'the table keeps the step1 account rows'
  assert_contains "wall $CA_NAME" "$out" 'the table keeps the walls rows'
  assert_contains 'ssh login' "$out" 'the table keeps the ssh login row'
  ug_user_exists "$CA_NAME" || fail 'prove keeps the account user'
  [[ -d $CA_FS$CS_HOME && -f $CA_FS/opt/underground/record ]] || fail 'prove keeps the account folder and home'
  [[ -d $CA_FS/opt/underground/owner && -d $CA_FS/opt/underground/config && -d $CA_FS/Users/Shared/underground-status ]] || fail 'prove keeps the retained sync folders'
  assert_eq "$before_ssh" "$(<"$CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf")" 'prove keeps the ssh file unchanged'
  [[ -x $CA_FS/opt/underground/bin/ug-sync && -e $CA_ST/sync_agent_loaded ]] || fail 'prove leaves sync installed'
  local rec; rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_record" "$rec" 'prove keeps the account record lines'
  local k
  for k in syncowner syncconfig syncstatus synchost syncbin synclib syncagent; do [[ $rec == *"$k "* ]] || fail "prove leaves $k in the record"; done
  local uid; uid=$(ug_user_uid "$CA_USER")
  [[ $(grep -c "bootout gui/$uid/underground.sources" "$CA_ST/launchctl.log") -ge 1 ]] || fail 'prove unloads the agent for the undo step'
  [[ $(grep -c "bootstrap gui/$uid " "$CA_ST/launchctl.log") -ge 2 ]] || fail 'prove loads the agent again'
  if tail -n +"$((lines + 1))" "$CA_ST/dscl.log" | grep -Eq " -?(create|delete) /Users/$CA_NAME|dseditgroup -o edit"; then fail 'prove does not edit the account or ssh group'; fi
}

t_45_12() {
  csetup_fixture
  csetup_stage_sync
  ca_root prove
  assert_eq 2 "$CA_RC" 'prove with source and no account exits refused'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the refused prove ends with FAIL preflight'
  assert_contains 'account installed first' "$(<"$CA_ERR")" 'the refused prove names the missing account'
  [[ ! -e $CA_FS/opt/underground && ! -e $CA_FS$CS_HOME ]] || fail 'refused prove creates no account'
  if grep -q 'bootstrap\|underground.sources' "$CA_ST/launchctl.log"; then fail 'refused prove does not touch the LaunchAgent'; fi
}

t_45_13() {
  csetup_fixture
  csetup_install_account
  local before_record
  before_record=$(<"$CA_FS/opt/underground/record")
  csetup_stage_sync
  : >"$CA_ST/launchctl_bootstrap_fail"
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed LaunchAgent bootstrap fails the install'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the last line names the sync agent step'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed install reports the take-back'
  assert_contains 'live side after take-back' "$(<"$CA_OUT")" 'the failed install compares the live side after take-back'
  ug_user_exists "$CA_NAME" || fail 'the account user stays after a failed sync install'
  [[ -f $CA_FS/opt/underground/record && -e $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf && -d $CA_FS$CS_HOME ]] || fail 'the step1 account stays after a failed sync install'
  assert_eq "$before_record" "$(<"$CA_FS/opt/underground/record")" 'the record returns to the step1 account lines'
  csetup_assert_sync_runtime_gone
  [[ ! -e $CA_FS/opt/underground/owner && ! -e $CA_FS/opt/underground/config && ! -e $CA_FS/Users/Shared/underground-status ]] || fail 'empty sync folders are taken back'
}

t_45_14() {
  csetup_fixture
  csetup_install_account
  local before_record
  before_record=$(<"$CA_FS/opt/underground/record")
  csetup_stage_sync
  : >"$CA_ST/launchctl_bootstrap_fail"
  : >"$CA_ST/launchctl_sync_writes"
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed bootstrap after data writes fails the install'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the failure names the sync agent step'
  [[ -d $CA_FS/opt/underground/owner && -e $CA_FS/opt/underground/owner/fetched/blob ]] || fail 'retained owner data stays after rollback'
  [[ -d $CA_FS/opt/underground/config && -e $CA_FS/opt/underground/config/commit0/keep ]] || fail 'retained store stays after rollback'
  [[ -L $CA_FS/opt/underground/config/current && $(readlink "$CA_FS/opt/underground/config/current") == commit0 ]] || fail 'rollback keeps the store current link'
  [[ -d $CA_FS/Users/Shared/underground-status && -e $CA_FS/Users/Shared/underground-status/underground.json ]] || fail 'published status stays after rollback'
  csetup_assert_sync_runtime_gone
  local rec; rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_record" "$rec" 'the account record lines stay after rollback'
  local k
  for k in syncowner syncconfig syncstatus; do [[ $rec == *"$k "* ]] || fail "retained data keeps the $k marker"; done
  for k in synchost syncbin synclib syncagent; do [[ $rec != *"$k "* ]] || fail "rollback drops the $k line"; done
  ug_user_exists "$CA_NAME" || fail 'the account user stays after rollback'
}

t_45_15() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  mkdir -p "$CA_FS/opt/underground/bin" || fail 'cannot make the conflicting bin folder'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing bin folder without a record is refused'
  assert_contains 'already exists and the record does not name it' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the existing bin refusal names the record'
  rmdir "$CA_FS/opt/underground/bin" || fail 'cannot remove the test bin folder'
  mkdir -p "$CA_FS/Users/Shared/underground-status" || fail 'cannot make the conflicting status folder'
  chmod 755 "$CA_FS/Users/Shared/underground-status"
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing status folder without a record is refused'
  rmdir "$CA_FS/Users/Shared/underground-status" || fail 'cannot remove the test status folder'
  chmod 777 "$CA_FS/Users/Shared" || fail 'cannot open the test Shared folder'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a non-sticky Shared parent is refused'
  assert_contains 'sticky' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the Shared refusal names the sticky rule'
  chmod 1777 "$CA_FS/Users/Shared" || fail 'cannot restore the Shared mode'
  printf 'not a key\n' >"$CA_FS/etc/ssh/ssh_host_ed25519_key.pub" || fail 'cannot write the bad host key'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'a bad host key is refused'
  assert_contains 'host key' "$(printf '%s\n' "${ug_plan_refusals[@]}")" 'the host key refusal names the key'
  printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHOSTKEY root@test\n' >"$CA_FS/etc/ssh/ssh_host_ed25519_key.pub"
  printf '<plist/>\n' >"$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist" || fail 'cannot write the conflicting plist'
  ug_plan_build
  assert_eq 77 "$(ug_plan_code)" 'an existing LaunchAgent plist without a record is refused'
  /bin/rm -f "$CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist"
  mkdir -p "$CA_FS/opt/underground/bin"
  ca_root install
  assert_eq 77 "$CA_RC" 'install with a conflicting sync folder exits unsafe'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the unsafe install ends with FAIL preflight'
  [[ -d $CA_FS/opt/underground/bin && ! -L $CA_FS/opt/underground/bin ]] || fail 'the existing bin folder stays a plain folder'
  [[ ! -e $CA_FS/opt/underground/owner && ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'nothing is installed when a sync path conflicts'
}

t_45_16() {
  csetup_fixture
  ca_root remove-sync
  assert_eq 2 "$CA_RC" 'remove-sync with no record is refused'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the refused remove-sync ends FAIL remove-sync'
  assert_contains 'no record' "$(<"$CA_ERR")" 'the refusal names the missing record'
  csetup_install_account
  ca_root remove-sync
  assert_eq 2 "$CA_RC" 'remove-sync without sync lines is refused'
  assert_contains 'does not name a sync' "$(<"$CA_ERR")" 'the refusal names the missing sync record'
  csetup_install_sync
  printf 'evil\n' >"$CA_FS/opt/underground/bin/evil" || fail 'cannot write the extra bin file'
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync with an extra bin file exits unsafe'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the unsafe remove-sync ends FAIL remove-sync'
  assert_contains 'holds files ug-setup did not make' "$(<"$CA_ERR")" 'the extra bin file refusal is clear'
  [[ -x $CA_FS/opt/underground/bin/ug-sync && -f $CA_FS/opt/underground/owner/host.yml && -e $CA_ST/sync_agent_loaded ]] || fail 'the failed remove-sync changes nothing'
  /bin/rm -f "$CA_FS/opt/underground/bin/evil"
  : >"$CA_ST/launchctl_bootout_fail"
  ca_root remove-sync
  assert_eq 1 "$CA_RC" 'a failed LaunchAgent unload fails remove-sync'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the failed unload ends FAIL remove-sync'
  [[ -e $CA_ST/sync_agent_loaded && -f $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'the failed unload keeps the LaunchAgent'
  /bin/rm -f "$CA_ST/launchctl_bootout_fail"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds after the failure clears ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'the successful remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
  ca_root remove-sync
  assert_eq 0 "$CA_RC" 'a second remove-sync with only markers exits 0'
  assert_contains 'not installed' "$(<"$CA_OUT")" 'the second remove-sync says sync is not installed'
}

t_45_17() {
  csetup_fixture
  ug_config_load "$CA_CONFIG" || fail "account-only config loads ($ug_config_error)"
  assert_eq 0 "$cfg_sync" 'the account-only config leaves the sync flag clear'
  csetup_install_account
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec != *'sync'* ]] || fail 'the account-only record has no sync lines'
  local p
  for p in bin lib owner config; do [[ ! -e $CA_FS/opt/underground/$p ]] || fail "account-only install creates no $p folder"; done
  [[ ! -e $CA_FS/Users/Shared/underground-status && ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'account-only install creates no sync status or LaunchAgent'
  if grep -Eq 'underground\.tools|underground\.sources' "$CA_ST/launchctl.log"; then fail 'account-only install touches no tools daemon or LaunchAgent'; fi
  ca_root remove
  assert_eq 0 "$CA_RC" "account-only remove still succeeds ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'account-only remove ends PASS'
}

t_45_18() {
  csetup_fixture
  csetup_install_account
  local before_record
  before_record=$(<"$CA_FS/opt/underground/record")
  csetup_stage_sync
  printf '69\n' >"$CA_ST/launchctl_run_fail"
  ca_root install
  assert_eq 69 "$CA_RC" 'a failed first sync run exits with its code'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the failed initial run names the sync agent step'
  assert_contains 'first sync run failed with exit code 69' "$(<"$CA_ERR")" 'the error names the failed first run'
  ug_user_exists "$CA_NAME" || fail 'the account user stays after a failed first sync run'
  [[ -f $CA_FS/opt/underground/record && -e $CA_FS/etc/ssh/sshd_config.d/021-opt-underground.conf && -d $CA_FS$CS_HOME ]] || fail 'the step1 account stays after a failed first sync run'
  csetup_assert_sync_runtime_gone
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_record" "$rec" 'the account record lines stay after a failed first run'
  [[ $rec == *'syncstatus '* ]] || fail 'the published failed status keeps the syncstatus marker'
  assert_contains 'taken back:' "$(<"$CA_OUT")" 'the failed run reports the take-back'
  [[ ! -e $CA_FS/opt/underground/bin && ! -e $CA_FS/opt/underground/lib && ! -e $CA_FS/opt/underground/owner/host.yml ]] || fail 'runtime files are taken back after a failed first run'
}

t_45_19() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  : >"$CA_ST/launchctl_run_pending"
  ca_root install
  assert_eq 0 "$CA_RC" "install waits for a running first sync ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'install ends PASS after the first run finishes'
  [[ ! -e $CA_ST/launchctl_run_pending ]] || fail 'the running first sync completed'
  local prints
  prints=$(wc -l <"$CA_ST/launchctl_print_count")
  [[ $prints -ge 3 ]] || fail "setup waited for the running job before success (prints=$prints)"
}

t_45_20() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds ($(<"$CA_ERR"))"
  mkdir -p "$CA_FS/opt/underground/bin" || fail 'cannot make the leftover bin folder'
  ca_root remove-sync
  assert_eq 77 "$CA_RC" 'remove-sync refuses runtime leftovers with markers only'
  assert_eq 'FAIL remove-sync' "$(tail -n 1 "$CA_OUT")" 'the leftover refusal ends FAIL remove-sync'
  assert_contains 'remain without record lines' "$(<"$CA_ERR")" 'the refusal names the leftover runtime'
  [[ -d $CA_FS/opt/underground/bin ]] || fail 'the leftover bin folder stays on refusal'
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *'syncowner '* && $rec == *'syncconfig '* && $rec == *'syncstatus '* ]] || fail 'the retained markers stay on refusal'
}

t_45_21() {
  csetup_fixture
  csetup_install_account
  local before_record
  before_record=$(<"$CA_FS/opt/underground/record")
  csetup_stage_sync
  : >"$CA_ST/mutate_live"
  : >"$CA_ST/launchctl_bootout_fail"
  ca_root install
  assert_eq 1 "$CA_RC" 'a live change fails the sync install'
  assert_eq 'FAIL live-compare' "$(tail -n 1 "$CA_OUT")" 'the live change failure is named'
  assert_contains 'cannot undo syncagent' "$(<"$CA_ERR")" 'the failed agent unload is named'
  [[ -x $CA_FS/opt/underground/bin/ug-sync && -f $CA_FS/opt/underground/lib/sync.rb && -f $CA_FS/opt/underground/owner/host.yml ]] || fail 'the runtime files stay when the agent cannot be unloaded'
  [[ -f $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist && -e $CA_ST/sync_agent_loaded ]] || fail 'the plist and loaded agent stay when unload fails'
  local rec k
  rec=$(<"$CA_FS/opt/underground/record")
  assert_contains "$before_record" "$rec" 'the account record lines stay after a failed undo'
  for k in syncowner syncconfig syncstatus synchost syncbin synclib syncagent; do [[ $rec == *"$k "* ]] || fail "the record keeps $k when undo fails"; done
  /bin/rm -f "$CA_ST/mutate_live" "$CA_ST/launchctl_bootout_fail"
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync recovers the kept sync ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 'recovery remove-sync ends PASS'
  csetup_assert_sync_runtime_gone
}

t_45_22() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  : >"$CA_ST/launchctl_bootstrap_fail"
  ca_root install
  assert_eq 1 "$CA_RC" 'a failed bootstrap fails the sync install'
  local out list k n
  out=$(<"$CA_OUT")
  assert_contains 'taken back:' "$out" 'the failed install reports the take-back'
  list=$(printf '%s\n' "$out" | sed -n 's/^taken back: //p')
  for k in syncowner syncconfig syncstatus synchost syncbin synclib syncagent; do
    n=$(printf '%s\n' "$list" | tr ';' '\n' | sed 's/^ *//;s/ *$//' | grep -cx "$k")
    assert_eq 1 "$n" "take-back lists $k once"
  done
}

t_45_23() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds ($(<"$CA_ERR"))"
  chmod 700 "$CA_FS/Users/Shared/underground-status" || fail 'cannot narrow the status folder mode'
  csetup_stage_sync
  ca_root install
  assert_eq 77 "$CA_RC" 'an existing insecure sync folder is refused'
  assert_eq 'FAIL preflight' "$(tail -n 1 "$CA_OUT")" 'the insecure folder refusal ends FAIL preflight'
  assert_contains 'status' "$(<"$CA_ERR")" 'the refusal names the insecure folder'
  assert_eq 700 "$(ug_mode_of "$CA_FS/Users/Shared/underground-status")" 'the existing status folder mode is not changed'
  [[ ! -e $CA_FS/opt/underground/bin && ! -e $CA_FS/opt/underground/lib && ! -e $CA_FS$CA_HOME/Library/LaunchAgents/underground.sources.plist ]] || fail 'no runtime is installed into an insecure folder'
  chmod 755 "$CA_FS/Users/Shared/underground-status"
  csetup_stage_sync
  ca_root install
  assert_eq 0 "$CA_RC" "re-enable succeeds after the mode is fixed ($(<"$CA_ERR"))"
  assert_eq PASS "$(tail -n 1 "$CA_OUT")" 're-enable ends PASS after the mode fix'
}

t_45_24() {
  csetup_fixture
  ug_config_load "$CA_CONFIG" || fail "account config loads ($ug_config_error)"
  local owner store rc=0
  owner=$(ug_sync_owner_dir_path)
  store=$(ug_sync_store_path)
  mkdir -p "$owner" "$store" || fail 'cannot make the test folders'
  chmod 700 "$owner" || fail 'cannot set owner folder mode'
  chmod 700 "$store" || fail 'cannot set store folder mode'
  ug_sync_item_undo syncowner "$(ug_sync_owner_dir_logical)" || rc=$?
  assert_eq 0 "$rc" 'undo succeeds on a folder setup did not create'
  [[ -d $owner && ! -L $owner ]] || fail 'undo leaves a directory it did not create'
  rc=0
  ug_sync_make_dir "$store" "$cfg_owner:staff" 755 || rc=$?
  assert_eq 1 "$rc" 'make_dir refuses an existing folder with the wrong mode'
  assert_eq 700 "$(ug_mode_of "$store")" 'make_dir does not change an existing folder mode'
  rmdir "$owner" "$store" || fail 'cannot clean up the test folders'
}

t_45_25() {
  csetup_fixture
  csetup_install_account
  csetup_stage_sync
  ug_sync_run_wait=1
  : >"$CA_ST/launchctl_no_fields"
  ca_root install
  assert_eq 1 "$CA_RC" 'missing launchctl run fields are refused'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the missing-fields failure names the sync agent'
  assert_contains 'did not finish' "$(<"$CA_ERR")" 'the missing fields end in a timeout refusal'
  csetup_assert_sync_runtime_gone
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *'syncstatus '* ]] || fail 'the fresh status keeps the syncstatus marker'
}

t_45_26() {
  csetup_fixture
  csetup_install_account
  csetup_install_sync
  ca_root remove-sync
  assert_eq 0 "$CA_RC" "remove-sync succeeds ($(<"$CA_ERR"))"
  local old_status
  old_status=$(<"$CA_FS/Users/Shared/underground-status/underground.json")
  : >"$CA_ST/launchctl_skip_status_write"
  ug_sync_run_wait=1
  csetup_stage_sync
  ca_root install
  assert_eq 1 "$CA_RC" 'an unchanged stale status is not accepted'
  assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" 'the stale status failure names the sync agent'
  assert_contains 'did not publish a new valid status' "$(<"$CA_ERR")" 'the stale status refusal names the missing new status'
  assert_eq "$old_status" "$(<"$CA_FS/Users/Shared/underground-status/underground.json")" 'the old status stays unchanged'
  csetup_assert_sync_runtime_gone
  local rec
  rec=$(<"$CA_FS/opt/underground/record")
  [[ $rec == *'syncowner '* && $rec == *'syncconfig '* && $rec == *'syncstatus '* ]] || fail 'the retained markers stay after a stale status refusal'
}

t_45_27() {
  local marker
  for marker in launchctl_bad_status_json launchctl_missing_commit launchctl_attention_status; do
    csetup_fixture
    csetup_install_account
    csetup_stage_sync
    ug_sync_run_wait=1
    : >"$CA_ST/$marker"
    ca_root install
    assert_eq 1 "$CA_RC" "$marker status is refused"
    assert_eq 'FAIL sync-agent' "$(tail -n 1 "$CA_OUT")" "$marker failure names the sync agent"
    assert_contains 'valid ok status with a delivered commit' "$(<"$CA_ERR")" "$marker names the status rule"
    csetup_assert_sync_runtime_gone
  done
}
