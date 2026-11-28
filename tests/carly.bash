# shellcheck shell=bash

carly_fixture() {
  ug_mktemp_dir
  cy_home=$UG_TMPDIR/home
  cy_root=$UG_TMPDIR/root
  cy_calls=$UG_TMPDIR/calls
  mkdir -p "$cy_home" "$cy_root/code/bin" "$cy_calls" || fail 'cannot make the fixture dirs'
  printf 'gateway-secret\n' >"$cy_root/gateway-token"
  render "$UG_REPO_ROOT/host/agent/agent-env" "$cy_root/code/agent-env" \
    AGENT_HOME="$cy_home" ROOT="$cy_root" USAGE_BROKER_PORT=9
  render "$UG_REPO_ROOT/host/agent/carly-omp" "$cy_root/code/bin/carly-omp" ROOT="$cy_root"
  cat >"$cy_root/code/omp-stub" <<EOF
#!/bin/bash
pwd >'$cy_calls/omp.cwd'
printf '[%s]\n' "\$@" >'$cy_calls/omp.args'
cat >'$cy_calls/omp.stdin'
EOF
  chmod +x "$cy_root/code/omp-stub" "$cy_root/code/bin/carly-omp"
  ln -s "$cy_root/code/omp-stub" "$cy_root/code/bin/omp"
}

run_carly() {
  rm -f "$cy_calls"/omp.*
  cy_rc=0
  (cd / && printf '{"type":"prompt"}\n' | env -i PATH=/usr/bin:/bin "$cy_root/code/bin/carly-omp" "$@") \
    >"$UG_TMPDIR/carly.out" 2>"$UG_TMPDIR/carly.err" || cy_rc=$?
  cy_err=$(cat "$UG_TMPDIR/carly.err")
}

cy_argv() {
  printf '[%s]\n' "$@"
}

assert_carly_refused() {
  local what=$1
  shift
  run_carly "$@"
  assert_eq 64 "$cy_rc" "$what exits 64"
  assert_contains 'carly-omp: ' "$cy_err" "$what explains the refusal"
  [[ ! -e $cy_calls/omp.args ]] || fail "$what still ran omp with: $(cat "$cy_calls/omp.args")"
}

t_10_1() {
  local prompt=$'You are Carly.\nAnswer in one line.'
  carly_fixture
  run_carly --system-prompt "$prompt"
  assert_eq 0 "$cy_rc" "a lone --system-prompt runs omp: $cy_err"
  assert_eq "$(cy_argv --mode rpc --no-tools --no-skills --no-rules --no-extensions --no-lsp --no-title \
    --model @smol --system-prompt "$prompt" --session-dir "$cy_home/.omp/carly/sessions")" \
    "$(cat "$cy_calls/omp.args")" 'a lone --system-prompt gives omp the fixed argv with no tools'
  assert_eq "$cy_home" "$(cat "$cy_calls/omp.cwd")" 'omp runs in the agent home'
  [[ -d $cy_home/.omp/carly/sessions ]] || fail 'the session dir is not made'
  assert_eq '{"type":"prompt"}' "$(cat "$cy_calls/omp.stdin")" 'stdin reaches omp as the RPC channel'
}

t_10_2() {
  carly_fixture
  run_carly --continue --tools read,grep,bash,write --system-prompt 'be brief'
  assert_eq 0 "$cy_rc" "--continue, --tools and --system-prompt run omp: $cy_err"
  assert_eq "$(cy_argv --mode rpc --no-tools --tools read,grep,bash,write --no-skills --no-rules --no-extensions --no-lsp --no-title \
    --model @smol --system-prompt 'be brief' --session-dir "$cy_home/.omp/carly/sessions" --continue)" \
    "$(cat "$cy_calls/omp.args")" 'the tools list follows --no-tools and --continue comes last, in any caller order'
  run_carly --system-prompt 'be brief' --tools web_search
  assert_eq "$(cy_argv --mode rpc --no-tools --tools web_search --no-skills --no-rules --no-extensions --no-lsp --no-title \
    --model @smol --system-prompt 'be brief' --session-dir "$cy_home/.omp/carly/sessions")" \
    "$(cat "$cy_calls/omp.args")" 'a one-tool list with an underscore is accepted, and no --continue means a fresh chat'
}

t_10_3() {
  carly_fixture
  assert_carly_refused 'a --model flag' --system-prompt x --model @slow
  assert_carly_refused 'a --mode flag' --mode rpc --system-prompt x
  assert_carly_refused 'an --extension flag' --system-prompt x --extension /tmp/evil.ts
  assert_carly_refused 'a bare word' --system-prompt x hello
  assert_carly_refused 'a --tools=list form' --system-prompt x --tools=read
}

t_10_4() {
  carly_fixture
  assert_carly_refused 'a repeated --system-prompt' --system-prompt x --system-prompt y
  assert_carly_refused 'a repeated --tools' --system-prompt x --tools read --tools bash
  assert_carly_refused 'a repeated --continue' --system-prompt x --continue --continue
}

t_10_5() {
  local bad
  carly_fixture
  for bad in '' read, ,read read,,grep Read 'read grep' 'read;rm' read-file 'read
grep'; do
    assert_carly_refused "the tools list [$bad]" --system-prompt x --tools "$bad"
  done
  assert_carly_refused 'a --tools with no list' --system-prompt x --tools
}

t_10_6() {
  carly_fixture
  assert_carly_refused 'no arguments'
  assert_carly_refused 'only --tools and --continue' --tools read --continue
  assert_carly_refused 'a --system-prompt with no text' --system-prompt
  assert_carly_refused 'an empty --system-prompt' --system-prompt ''
}
