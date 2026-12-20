# shellcheck shell=bash

t_17_4() {
  local u base rc out
  u=$UG_REPO_ROOT/.agents/skills/verify-underground/scripts/ugv
  ug_mktemp_dir
  base=$(cd "$UG_TMPDIR" && pwd -P)/ugv-smoke
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" up smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || true
    fail "ugv up exited $rc"
  fi
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" doctor smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || true
    fail "ugv doctor exited $rc"
  fi
  for f in omp browse ABHost herdr-core hc gh gh-app-token; do
    [[ -e $base/root/code/bin/$f ]] || fail "ugv did not install code/bin/$f"
  done
  assert_eq 'ABHost agent-check agent-home-tar agent-remember agent-unpack browse carly-omp config-state.rb gh gh-app-token hc herdr-core launchctl lsof omp stat' \
    "$(ls -A "$base/root/code/bin" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/bin holds only the supported stubs and helpers'
  assert_eq "$base/stubs/ABHost" "$(readlink "$base/root/code/bin/ABHost")" \
    'code/bin/ABHost does not point at the ABHost stub'
  assert_eq "$base/root/code/agent-start" "$(readlink "$base/root/code/session-bin/omp")" \
    'code/session-bin/omp does not point at code/agent-start'
  assert_eq 'omp' "$(ls -A "$base/root/code/session-bin" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/session-bin holds only the supported session starts'
  for f in guard/omp-guard.mjs guard/hooks/guard.mjs guard/hooks/rules.mjs ug-notices.ts; do
    [[ -f $base/root/code/$f ]] || fail "ugv did not install code/$f"
  done
  assert_eq 'hooks omp-guard.mjs' "$(ls -A "$base/root/code/guard" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/guard holds only the shared guard files'
  assert_eq 'guard.mjs rules.mjs' "$(ls -A "$base/root/code/guard/hooks" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/guard/hooks holds only the hook and rules'
  for f in launchctl lsof; do
    assert_eq "$base/agent-stubs/$f" "$(readlink "$base/root/code/bin/$f")" \
      "code/bin/$f does not point at the agent stub"
  done
  assert_eq "$base/agent-stubs/stat" "$(readlink "$base/root/code/bin/stat")" \
    'code/bin/stat does not point at the agent stub'
  out=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"ugv","version":"1"}}}' |
    "$base/root/code/bin/ABHost" --mcp --data-dir "$base/agent-home/.local/share/abkit/mcp") ||
    fail 'the ABHost stub MCP initialize exited non-zero'
  assert_eq 1 "$(jq -r '.id' <<<"$out")" 'the ABHost stub echoes the MCP initialize id'
  assert_eq 2024-11-05 "$(jq -r '.result.protocolVersion' <<<"$out")" \
    'the ABHost stub answers MCP initialize with the requested protocol version'
  assert_eq ABHost "$(jq -r '.result.serverInfo.name' <<<"$out")" \
    'the ABHost stub identifies itself as ABHost'
  assert_contains '--mcp --data-dir' "$(cat "$base/calls/ABHost.log")" \
    'the ABHost stub logs its MCP call'
  assert_contains 'mcp method=initialize' "$(cat "$base/calls/ABHost.log")" \
    'the ABHost stub logs the MCP method'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke abhost 7 >/dev/null 2>&1 ||
    fail 'ugv fault abhost failed'
  rc=0
  "$base/root/code/bin/ABHost" --mcp --data-dir "$base/agent-home/.local/share/abkit/mcp" </dev/null >/dev/null 2>&1 || rc=$?
  assert_eq 7 "$rc" 'ugv fault abhost makes the ABHost stub exit with its code'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke abhost clear >/dev/null 2>&1 ||
    fail 'ugv fault abhost clear failed'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || fail 'ugv down failed'
}

t_17_7() {
  local u base rc out js label f guard hook rules notices victim stub
  u=$UG_REPO_ROOT/.agents/skills/verify-underground/scripts/ugv
  ug_mktemp_dir
  base=$(cd "$UG_TMPDIR" && pwd -P)/ugv-guard-smoke
  mkdir -p "$UG_TMPDIR/env-home" "$UG_TMPDIR/env-tmp" ||
    fail 'cannot make the clean environment dirs'
  ugv_clean() {
    env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$UG_TMPDIR/env-home" TMPDIR="$UG_TMPDIR/env-tmp" \
      UGV_TMP="$UG_TMPDIR" UGV_EVIDENCE="$UG_TMPDIR/evidence" "$u" "$@"
  }
  rc=0
  ugv_clean up guard-smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    ugv_clean down guard-smoke >/dev/null 2>&1 || true
    fail "ugv up exited $rc under env -i"
  fi
  rc=0
  ugv_clean doctor guard-smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    ugv_clean down guard-smoke >/dev/null 2>&1 || true
    fail "ugv doctor exited $rc under env -i"
  fi
  guard=$base/root/code/guard/omp-guard.mjs
  hook=$base/root/code/guard/hooks/guard.mjs
  rules=$base/root/code/guard/hooks/rules.mjs
  notices=$base/root/code/ug-notices.ts
  for f in "$guard" "$hook" "$rules" "$notices"; do
    [[ -f $f ]] || fail "ugv did not install ${f##*/} at its path"
  done
  ugv_guard_agent() {
    local name=$1
    shift
    ugv_clean agent guard-smoke --label "$name" -- "$@" >/dev/null 2>&1 ||
      fail "ugv agent $name exited non-zero"
    T17_STEP=$(find "$UG_TMPDIR/evidence/guard-smoke/steps" -maxdepth 1 -type d -name "*-$name" | head -n 1)
    [[ -n $T17_STEP ]] || fail "ugv did not capture the $name step"
  }
  for f in "$guard" "$hook" "$rules" "$notices"; do
    label=guard-stat-${f##*/}
    ugv_guard_agent "$label" code/bin/stat -f '%Su:%Sg %Mp%Lp' "$f"
    assert_eq 'root:wheel 0444' "$(cat "$T17_STEP/stdout.txt")" \
      "${f##*/} is not reported root:wheel 0444 in the stand-in"
  done
  ugv_guard_agent omp-notice code/session-bin/omp
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'the omp session exits 0 in the stand-in'
  assert_contains 'omp-stub: warning notice: no good backup yet; read ~/.local/share/underground/backup/backup.log in the owner account' \
    "$(cat "$T17_STEP/stdout.txt")" 'the omp session still shows its startup notice'
  assert_contains "--extension $notices --extension $guard" "$(cat "$T17_STEP/calls/omp.log")" \
    'agent-start passes the notices and guard extension to omp'
  js=$(command -v node 2>/dev/null || true)
  if [[ -z $js ]]; then
    for js in /opt/homebrew/bin/node /usr/local/bin/node; do
      [[ -x $js ]] && break
      js=
    done
  fi
  [[ -n $js ]] || fail 'no node runtime is available to load the omp guard extension'
  victim=$base/agent-home/guard-target
  printf 'keep\n' >"$victim" || fail 'cannot seed the guard target file'
  stub=$UG_TMPDIR/stub-extension.mjs
  cat >"$stub" <<'EOF'
import { pathToFileURL } from "node:url";
const [guard, command, cwd] = process.argv.slice(2);
let handler;
const api = {
  on(event, fn) {
    if (event === "tool_call") handler = fn;
  },
};
const mod = await import(pathToFileURL(guard).href);
await mod.default(api);
const result = await handler({ toolName: "bash", input: { command } }, { cwd });
process.stdout.write(JSON.stringify(result ?? {}));
EOF
  out=$(env -i PATH="${js%/*}:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$UG_TMPDIR/env-home" \
    "$js" "$stub" "$guard" "rm -rf $victim" "$base") ||
    fail 'the stub extension did not load the installed omp guard'
  assert_eq true "$(jq -r '.block' <<<"$out")" \
    'the installed omp guard did not block the destructive command in the stub extension'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" \
    'the installed omp guard block gives the trash hint'
  assert_eq keep "$(cat "$victim")" 'the destructive command reached the target file'
  ugv_clean down guard-smoke >/dev/null 2>&1 || fail 'ugv down failed'
}
