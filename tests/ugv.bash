# shellcheck shell=bash

t_17_4() {
  local u base rc calls tmpdir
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
  for f in omp hermes opencode claude browse herdr-core hc gh gh-app-token; do
    [[ -e $base/root/code/bin/$f ]] || fail "ugv did not install code/bin/$f"
  done
  assert_eq 'agent-check agent-home-tar agent-remember agent-tern-guard agent-unpack browse carly-omp claude curl gh gh-app-token hc herdr-core hermes ifconfig launchctl lsof omp omp-ext-hook.mjs opencode ps stat' \
    "$(ls -A "$base/root/code/bin" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/bin holds only the supported stubs and helpers'
  [[ -x $base/root/code/agent-opencode ]] || fail 'ugv did not install code/agent-opencode'
  for f in omp hermes claude; do
    assert_eq "$base/root/code/agent-start" "$(readlink "$base/root/code/session-bin/$f")" \
      "code/session-bin/$f does not point at code/agent-start"
  done
  assert_eq 'claude hermes omp' "$(ls -A "$base/root/code/session-bin" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/session-bin holds only the supported session starts'
  for f in guard/omp-guard.mjs guard/hooks/guard.mjs guard/hooks/rules.mjs ug-notices.ts bin/omp-ext-hook.mjs; do
    [[ -f $base/root/code/$f ]] || fail "ugv did not install code/$f"
  done
  assert_eq 'hooks omp-guard.mjs' "$(ls -A "$base/root/code/guard" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/guard holds only the shared guard files'
  assert_eq 'guard.mjs rules.mjs' "$(ls -A "$base/root/code/guard/hooks" | sort | tr '\n' ' ' | sed 's/ $//')" \
    'code/guard/hooks holds only the hook and rules'
  [[ -f $base/root/code/hermes/config.yaml ]] || fail 'ugv did not install code/hermes/config.yaml'
  [[ -x $base/root/code/hermes/guard.py ]] || fail 'ugv did not install executable code/hermes/guard.py'
  assert_contains "$base/root/code/hermes/guard.py" "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the hermes guard path'
  assert_contains 'host: 127.0.0.1' "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the managed hermes webapp host'
  assert_contains $'security:\n  allow_lazy_installs: false' "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the managed hermes lazy install policy'
  assert_contains $'auth:\n  adopt_external_logins: false' "$(cat "$base/root/code/hermes/config.yaml")" \
    'ugv did not render the managed hermes external-login policy'
  [[ $(cat "$base/root/code/hermes/config.yaml") != *UG_HERMES_HOST* ]] ||
    fail 'ugv rendered a runtime webapp host placeholder'
  [[ -x $base/root/code/agent-hermes ]] || fail 'ugv did not install executable code/agent-hermes'
  cmp -s "$base/src/host/agent/claude_model.py" "$base/root/code/claude_model.py" ||
    fail 'ugv did not install code/claude_model.py'
  cmp -s "$base/src/host/agent/hermes/underground_hermes.py" "$base/root/code/hermes/underground_hermes.py" ||
    fail 'ugv did not install code/hermes/underground_hermes.py'
  for f in __init__.py plugin.yaml; do
    cmp -s "$base/src/host/agent/hermes/claude-agent/$f" "$base/root/hermes/1/source/plugins/model-providers/claude-agent/$f" ||
      fail "ugv did not stage hermes/1/source/plugins/model-providers/claude-agent/$f"
  done
  [[ ! -e $base/root/code/hermes/claude-agent ]] ||
    fail 'ugv staged claude-agent under code/hermes instead of the pinned Hermes source plugin path'
  for f in ifconfig launchctl lsof ps curl; do
    assert_eq "$base/agent-stubs/$f" "$(readlink "$base/root/code/bin/$f")" \
      "code/bin/$f does not point at the agent stub"
  done
  [[ -f $base/agent-home/.hermes/config.yaml ]] || fail 'ugv did not scaffold agent-home/.hermes/config.yaml'

  ugv_smoke_agent() {
    local label=$1
    shift
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" agent smoke --label "$label" -- "$@" >/dev/null 2>&1 ||
      fail "ugv agent $label exited non-zero"
    T17_STEP=$(find "$UG_TMPDIR/evidence/smoke/steps" -maxdepth 1 -type d -name "*-$label" | head -n 1)
    [[ -n $T17_STEP ]] || fail "ugv did not capture the $label step"
  }

  ugv_smoke_agent hermes-address code/agent-hermes --address
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --address exits 0 in the stand-in'
  assert_eq 100.101.102.103 "$(cat "$T17_STEP/stdout.txt")" \
    'code/agent-hermes --address prints the stand-in tailnet address'

  ugv_smoke_agent hermes-password code/agent-hermes --password-set
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --password-set exits 0 with the fixture sign-in'

  ugv_smoke_agent hermes-healthy code/agent-hermes --healthy
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --healthy exits 0 with the curl stub answering'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/agent-hermes --healthy is silent when healthy'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/agent-hermes --healthy prints no stderr when healthy'
  calls=$(cat "$T17_STEP/calls/curl.log")
  assert_contains 'argv=-q -fsS --max-time 3 --connect-timeout 3 http://100.101.102.103:9120/api/health' "$calls" \
    'code/agent-hermes --healthy probes the tailnet health URL through curl'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke curl 7 >/dev/null 2>&1 ||
    fail 'cannot set the curl fault'
  ugv_smoke_agent hermes-unhealthy code/agent-hermes --healthy
  assert_eq 1 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --healthy exits 1 when curl fails'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/agent-hermes --healthy is silent when unhealthy'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/agent-hermes --healthy prints no stderr when unhealthy'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke curl clear >/dev/null 2>&1 ||
    fail 'cannot clear the curl fault'

  ugv_smoke_agent hermes-gateway code/agent-hermes --once
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/agent-hermes --once exits 0 in the stand-in'
  assert_contains 'starting http://100.101.102.103:9120' "$(cat "$T17_STEP/stdout.txt")" \
    'code/agent-hermes --once starts the gateway on the stand-in tailnet address'
  calls=$(UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" calls smoke hermes)
  assert_contains 'argv=gateway run --listen 100.101.102.103:9120 --external-supervisor' "$calls" \
    'code/agent-hermes --once runs the hermes gateway stub on the tailnet address'
  assert_contains "HOME=$base/agent-home" "$calls" 'the hermes gateway stub receives the agent home'
  assert_contains "HERMES_HOME=$base/agent-home/.hermes" "$calls" \
    'the hermes gateway stub receives HERMES_HOME'
  assert_contains "HERMES_MANAGED_DIR=$base/root/code/hermes" "$calls" \
    'the hermes gateway stub receives HERMES_MANAGED_DIR'
  assert_contains 'HERMES_SAFE_MODE=0' "$calls" 'the hermes gateway stub receives safe mode off'
  assert_contains 'HERMES_IGNORE_USER_CONFIG=0' "$calls" \
    'the hermes gateway stub receives the user config enabled'
  assert_contains 'HERMES_GATEWAY_EXTERNAL_SUPERVISOR=1' "$calls" \
    'the hermes gateway stub receives the external supervisor flag'

  ugv_smoke_agent hermes-extras code/bin/hermes --ug-check-extras
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-extras exits 0 when the modules are present'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-extras is silent when the modules are present'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-extras prints no stderr when the modules are present'

  ugv_smoke_agent hermes-policy code/bin/hermes --ug-check-policy
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-policy exits 0 in the stand-in'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-policy is silent when the policy passes'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-policy prints no stderr when the policy passes'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke hermes-policy 1 >/dev/null 2>&1 ||
    fail 'cannot set the hermes-policy fault'
  ugv_smoke_agent hermes-policy-fail code/bin/hermes --ug-check-policy
  assert_eq 1 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-policy exits nonzero under the hermes-policy fault'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-policy prints nothing under the hermes-policy fault'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-policy prints no stderr under the hermes-policy fault'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke hermes-policy clear >/dev/null 2>&1 ||
    fail 'cannot clear the hermes-policy fault'
  printf 'hermes policy: remove the Anthropic Claude Code OAuth credential from ~/.hermes/auth.json\n' \
    >"$base/fixtures/hermes-policy-error" || fail 'cannot seed the hermes policy error fixture'
  ugv_smoke_agent hermes-policy-error code/bin/hermes --ug-check-policy
  assert_eq 1 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-policy exits nonzero with the policy error fixture'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-policy prints the fixture on stderr only'
  assert_eq 'hermes policy: remove the Anthropic Claude Code OAuth credential from ~/.hermes/auth.json' \
    "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-policy reads the policy error fixture'
  mv "$base/fixtures/hermes-policy-error" "$base/fixtures/hermes-policy-error.away" ||
    fail 'cannot restore the hermes policy error fixture'

  tmpdir=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR) || fail 'cannot read the user temp dir'
  printf '4242 %s %s/root/hermes/1/venv/bin/hermes gateway run --listen 100.101.102.103:9120 --external-supervisor\n' \
    "$(id -un)" "$base" >"$base/fixtures/ps-axo"
  printf '%s/root/hermes/1/venv/bin/hermes gateway run --listen 100.101.102.103:9120 --external-supervisor HOME=%s TMPDIR=%s PATH=%s/agent-stubs:%s/root/code/session-bin:%s/root/code/bin:/usr/bin:/bin HERMES_HOME=%s/agent-home/.hermes HERMES_MANAGED_DIR=%s/root/code/hermes HERMES_SAFE_MODE=0 HERMES_IGNORE_USER_CONFIG=0\n' \
    "$base" "$base/agent-home" "$tmpdir" "$base" "$base" "$base" "$base" "$base" >"$base/fixtures/ps-eww"
  ugv_smoke_agent hermes-check code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 in the stand-in'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes prints nothing when the stand-in gateway is healthy'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check --harness hermes prints no stderr in the stand-in'
  assert_contains 'argv=--ug-check-policy' "$(cat "$T17_STEP/calls/hermes.log")" \
    'agent-check --harness hermes calls the hermes policy check'
  assert_contains 'http://100.101.102.103:9120/api/health' "$(cat "$T17_STEP/calls/curl.log")" \
    'agent-check --harness hermes probes the Hermes gateway health URL'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke hermes-policy 1 >/dev/null 2>&1 ||
    fail 'cannot set the hermes-policy fault'
  ugv_smoke_agent hermes-check-policy-fail code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with a failed hermes policy check'
  assert_eq "agent-check cannot read the hermes policy ($base/root/code/bin/hermes --ug-check-policy failed); run host/bin/ug-agent-setup as the owner" \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when the hermes policy check fails without output'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check keeps the hermes policy failure off its own stderr'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke hermes-policy clear >/dev/null 2>&1 ||
    fail 'cannot clear the hermes-policy fault'
  printf 'hermes policy: remove the Anthropic Claude Code OAuth credential from ~/.hermes/auth.json\n' \
    >"$base/fixtures/hermes-policy-error" || fail 'cannot seed the hermes policy error fixture'
  ugv_smoke_agent hermes-check-policy-error code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with a hermes policy error'
  assert_eq 'hermes policy: remove the Anthropic Claude Code OAuth credential from ~/.hermes/auth.json' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes relays the hermes policy error to stdout'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check keeps a relayed hermes policy error off its own stderr'
  mv "$base/fixtures/hermes-policy-error" "$base/fixtures/hermes-policy-error.away" ||
    fail 'cannot restore the hermes policy error fixture'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke curl 7 >/dev/null 2>&1 ||
    fail 'cannot set the curl fault'
  ugv_smoke_agent hermes-check-unhealthy code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with a failing health probe'
  assert_eq 'the Hermes gateway is not answering http://100.101.102.103:9120/api/health; the owner restarts it: sudo launchctl kickstart -k system/com.underground.agent-hermes' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when the Hermes health probe fails'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check keeps the Hermes health warning off its stderr'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" fault smoke curl clear >/dev/null 2>&1 ||
    fail 'cannot clear the curl fault'
  mkdir -p "$base/agent-home/.hermes/installs/5a475636a610caa5" || fail 'cannot seed the hermes installs dir'
  ugv_smoke_agent hermes-check-installs code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with Hermes install state'
  assert_eq '~/.hermes/installs is not empty; Hermes keeps installed packages and runtimes there outside the pinned setup. inspect it and remove unneeded entries with trash <path>' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when ~/.hermes/installs is not empty'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check keeps the Hermes installs warning off its stderr'
  mv "$base/agent-home/.hermes/installs" "$base/agent-home/.hermes/installs.away" ||
    fail 'cannot restore the hermes installs dir'

  printf 'anthropic\n' >"$base/fixtures/hermes-missing-modules" || fail 'cannot seed the missing hermes module'
  ugv_smoke_agent hermes-extras-missing code/bin/hermes --ug-check-extras
  assert_eq 1 "$(cat "$T17_STEP/exit.txt")" 'code/bin/hermes --ug-check-extras exits nonzero when a module is missing'
  assert_eq anthropic "$(cat "$T17_STEP/stdout.txt")" 'code/bin/hermes --ug-check-extras prints the missing module names to stdout'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'code/bin/hermes --ug-check-extras prints no stderr when a module is missing'
  ugv_smoke_agent hermes-check-modules code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with a missing hermes module'
  assert_eq 'the installed hermes is missing modules: anthropic; run host/bin/ug-agent-setup as the owner' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when the installed hermes misses anthropic'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check --harness hermes prints no stderr with a missing hermes module'
  mv "$base/fixtures/hermes-missing-modules" "$base/fixtures/hermes-missing-modules.away" ||
    fail 'cannot restore the hermes module fixture'

  printf '{"credential_pool":{"anthropic":[{"id":"a","auth_type":"oauth","source":"claude_code","access_token":"sk-ant-oat01-FAKE-TOKEN-MARKER"}]}}\n' \
    >"$base/agent-home/.hermes/auth.json" || fail 'cannot seed the hermes auth store'
  printf '%s/root/hermes/1/venv/bin/hermes gateway run --listen 100.101.102.103:9120 --external-supervisor HOME=%s TMPDIR=%s PATH=%s/stubs:%s/root/code/session-bin:%s/root/code/bin:/usr/bin:/bin HERMES_HOME=%s/agent-home/.hermes HERMES_MANAGED_DIR=%s/root/code/hermes HERMES_SAFE_MODE=0 HERMES_IGNORE_USER_CONFIG=0\n' \
    "$base" "$base/agent-home" "$tmpdir" "$base" "$base" "$base" "$base" "$base" >"$base/fixtures/ps-eww"
  mv "$base/root/code/bin/hermes" "$base/root/code/bin/hermes.away" ||
    fail 'cannot move the hermes launcher away'
  ugv_smoke_agent hermes-check-oauth code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 without the hermes launcher and with an Anthropic credential entry'
  assert_eq "agent-check cannot read the installed hermes modules ($base/root/code/bin/hermes --ug-check-extras failed); run host/bin/ug-agent-setup as the owner
the hermes policy check is unavailable ($base/root/code/bin/hermes is missing); run host/bin/ug-agent-setup as the owner
~/.hermes/auth.json has Anthropic credential entries; inspect them manually" \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check flags an Anthropic credential entry without the hermes launcher'
  assert_eq '' "$(cat "$T17_STEP/stderr.txt")" 'agent-check keeps the Anthropic credential warning off stderr'
  [[ $(cat "$T17_STEP/stdout.txt" "$T17_STEP/stderr.txt") != *FAKE-TOKEN-MARKER* ]] ||
    fail 'agent-check printed the hermes auth store secret'
  mv "$base/root/code/bin/hermes.away" "$base/root/code/bin/hermes" ||
    fail 'cannot restore the hermes launcher'
  mv "$base/agent-home/.hermes/auth.json" "$base/agent-home/.hermes/auth.json.away" ||
    fail 'cannot restore the hermes auth store'

  ugv_smoke_agent claude-model /usr/bin/python3 -c '
import json, sys
sys.path.insert(0, sys.argv[1])
import claude_model
message = claude_model.complete(
    model="opus",
    system="private system prompt marker",
    messages=[
        {"role": "user", "content": "private user prompt marker"},
        {"role": "assistant", "content": "earlier answer"},
        {"role": "user", "content": [{"type": "text", "text": "second question"}]},
    ],
)
print(json.dumps({"role": message["role"], "text": message["content"][0]["text"], "usage": message["usage"]}))
' "$base/root/code"
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'claude_model.py completes against the claude stub'
  assert_contains '"role": "assistant"' "$(cat "$T17_STEP/stdout.txt")" \
    'the claude stub answer reaches claude_model as an assistant message'
  assert_contains '"text": "claude-stub: ok"' "$(cat "$T17_STEP/stdout.txt")" \
    'the claude stub returns its assistant text'
  calls=$(cat "$T17_STEP/calls/claude.log")
  assert_contains "argv=-p --model opus --input-format stream-json --output-format stream-json --verbose --tools ''" "$calls" \
    'claude_model passes the stream-json request flags to the claude stub'
  assert_contains 'model request accepted: args=ok env=clean model=opus' "$calls" \
    'the claude stub accepts the request arguments and clean environment'
  assert_contains 'model reply: assistant+result success replay-acks=1' "$calls" \
    'the claude stub acknowledges the replayed history frame and returns assistant and result success'
  [[ $calls != *'private system prompt marker'* && $calls != *'private user prompt marker'* ]] ||
    fail 'the claude stub recorded prompt content in its call log'
  ugv_smoke_agent claude-bad-env /bin/sh -c 'printf "%s\n" "{}" | ANTHROPIC_API_KEY=x "$1" -p --input-format stream-json --output-format stream-json --tools ""' _ "$base/root/code/bin/claude"
  assert_eq 64 "$(cat "$T17_STEP/exit.txt")" 'the claude stub rejects an Anthropic API key in its environment'
  assert_eq '' "$(cat "$T17_STEP/stdout.txt")" 'the claude stub rejects a dirty environment silently on stdout'
  assert_contains 'forbidden=ANTHROPIC_API_KEY' "$(cat "$T17_STEP/stderr.txt")" \
    'the claude stub names the forbidden environment variable it rejected'
  ugv_smoke_agent claude-bad-args /bin/sh -c 'printf "%s\n" "{}" | "$1" -p --input-format stream-json --output-format stream-json' _ "$base/root/code/bin/claude"
  assert_eq 64 "$(cat "$T17_STEP/exit.txt")" 'the claude stub rejects a request without the empty --tools argument'
  assert_contains 'missing=--tools' "$(cat "$T17_STEP/stderr.txt")" 'the claude stub names the missing argument'

  cp "$base/agent-home/.hermes/config.yaml" "$UG_TMPDIR/hermes-config.keep" ||
    fail 'cannot keep the hermes config fixture'
  printf 'model:\n  provider: claude-agent\n  default: opus\n' >"$base/agent-home/.hermes/config.yaml" ||
    fail 'cannot remove the hermes dashboard fixture'
  ugv_smoke_agent hermes-check-password code/bin/agent-check "$base/root/code/requirements" --harness hermes
  assert_eq 0 "$(cat "$T17_STEP/exit.txt")" 'agent-check --harness hermes exits 0 with an unset gateway password'
  assert_eq 'the Hermes gateway password is missing; run hermes webapp password in a herdr-core terminal' \
    "$(cat "$T17_STEP/stdout.txt")" 'agent-check --harness hermes warns when the stand-in gateway password is missing'
  mv "$UG_TMPDIR/hermes-config.keep" "$base/agent-home/.hermes/config.yaml" ||
    fail 'cannot restore the hermes config fixture'

  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down smoke >/dev/null 2>&1 || fail 'ugv down failed'
}

t_17_6() {
  local u base rc out cfg
  u=$UG_REPO_ROOT/.agents/skills/verify-underground/scripts/ugv
  ug_mktemp_dir
  base=$(cd "$UG_TMPDIR" && pwd -P)/ugv-doctor-smoke
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" up doctor-smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail "ugv up exited $rc"
  fi
  rc=0
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" doctor doctor-smoke >/dev/null 2>&1 || rc=$?
  if ((rc)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail "ugv doctor exited $rc"
  fi
  cfg=$base/root/code/hermes/config.yaml
  grep -vx 'security:' "$cfg" | grep -vx '  allow_lazy_installs: false' >"$cfg.new" &&
    mv "$cfg.new" "$cfg" || {
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail 'cannot remove the managed hermes lazy install policy from the stand-in config'
  }
  rc=0
  out=$(UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" doctor doctor-smoke 2>&1) || rc=$?
  if ((rc == 0)); then
    UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || true
    fail 'ugv doctor did not fail without the managed hermes lazy install policy'
  fi
  assert_contains 'code/hermes/config.yaml does not set security.allow_lazy_installs to false' "$out" \
    'ugv doctor names the missing managed hermes lazy install policy'
  UGV_TMP=$UG_TMPDIR UGV_EVIDENCE=$UG_TMPDIR/evidence "$u" down doctor-smoke >/dev/null 2>&1 || fail 'ugv down failed'
}

t_17_7() {
  local u base rc out js label f guard hook rules notices ext victim stub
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
  ext=$base/root/code/bin/omp-ext-hook.mjs
  for f in "$guard" "$hook" "$rules" "$notices" "$ext"; do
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
  for f in "$guard" "$hook" "$rules" "$notices" "$ext"; do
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
  out=$(printf '{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf %s"}},"cwd":"%s"}\n' "$victim" "$base" |
    env -i PATH="${js%/*}:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$UG_TMPDIR/env-home" \
      "$js" "$ext" "$base/root/code/guard") ||
    fail 'the installed extension hook did not run the installed omp guard'
  assert_eq deny "$(jq -r '.decision' <<<"$out")" \
    'the installed extension hook did not deny the destructive command with the installed omp guard'
  assert_contains 'trash <path>' "$(jq -r '.reason' <<<"$out")" \
    'the installed extension hook rule reason gives the trash hint'
  assert_eq keep "$(cat "$victim")" 'the destructive command reached the target file'
  ugv_clean down guard-smoke >/dev/null 2>&1 || fail 'ugv down failed'
}
