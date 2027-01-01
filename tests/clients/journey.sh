#!/bin/sh
set -u
work=$1
mkdir -p "$work" "$HOME/state"
printf 'run\n' >>"$HOME/state/runs"
cc_run() {
  name=$1
  shift
  rc=0
  "$@" >"$work/$name.out" 2>"$work/$name.err" || rc=$?
  printf '%s\n' "$rc" >"$work/$name.rc"
}
cc_run settings /bin/cat "$HOME/settings.txt"
cc_run status_fault ug-client status --published "$FIXTURE/public/fault.json"
cc_run status_recovered ug-client status --published "$FIXTURE/public/recovered.json"
cc_run status_stale ug-client status --published "$FIXTURE/public/stale.json"
cc_run raw_status ug-status --published "$FIXTURE/public/recovered.json" --json
cc_run raw_log_fault ug-log --published "$FIXTURE/public/fault.json" --json --last 1
cc_run raw_events ug-log --published "$FIXTURE/public/recovered.json" --json --events --cursor 0
cc_run api_status ug-api status --published "$FIXTURE/public/recovered.json"
cc_run api_status_fault ug-api status --published "$FIXTURE/public/fault.json"
cc_run api_log ug-api log --published "$FIXTURE/public/fault.json"
cc_run api_events ug-api events --published "$FIXTURE/public/recovered.json" --cursor 0
cc_mcp() {
  name=$1
  path=$2
  rc=0
  {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}'
    printf '%s\n' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'
    printf '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{"published":"%s"}}}\n' "$path"
    printf '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"log","arguments":{"published":"%s"}}}\n' "$path"
    printf '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"events","arguments":{"published":"%s","cursor":0}}}\n' "$path"
    printf '%s\n' '{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"write","arguments":{}}}'
  } | ug-mcp >"$work/$name.out" 2>"$work/$name.err" || rc=$?
  printf '%s\n' "$rc" >"$work/$name.rc"
}
cc_mcp mcp_read "$FIXTURE/public/recovered.json"
cc_run adapter_log ug-client log --published "$FIXTURE/public/fault.json"
cc_run adapter_events_all ug-client events --published "$FIXTURE/public/recovered.json" --cursor 0
cc_run adapter_events_after ug-client events --published "$FIXTURE/public/recovered.json" --cursor 1
cc_run adapter_events_resync ug-client events --published "$FIXTURE/public/recovered.json" --stream 00000000-0000-4000-8000-000000000000
cc_run raw_services ug-switch --root "$ROOT" --json status
cc_run adapter_services ug-client services --root "$ROOT"
cc_run run_permitted ug-run --root "$ROOT" --json ask --status
cc_run run_refused ug-run --root "$ROOT" --json ask --delete-all
cc_run private_probe /bin/cat "$ROOT/owner/host.yml"
exit 0
