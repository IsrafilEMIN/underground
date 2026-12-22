# shellcheck shell=bash

oo_fixture() {
  local line
  ug_mktemp_dir
  OO_SRC=$UG_TMPDIR/src
  OO_HOME=$UG_TMPDIR/home
  OO_ROOT=$UG_TMPDIR/root
  OO_STUBS=$UG_TMPDIR/stubs
  mkdir -p "$OO_SRC/host/bin" "$OO_HOME/.local/bin" "$OO_HOME/Library/Caches/underground/carly/main" "$OO_ROOT/code/bin" "$OO_STUBS" ||
    fail 'cannot make the fixture dirs'
  cp "$UG_REPO_ROOT/host/bin/ug-omp" "$OO_SRC/host/bin/ug-omp" &&
    cp -R "$UG_REPO_ROOT/host/lib" "$OO_SRC/host/lib" || fail 'cannot copy ug-omp and its libraries'
  # root= moves to scratch so the pinned omp is a stub.
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == root=* ]] && line="root=$OO_ROOT"
    printf '%s\n' "$line"
  done <"$UG_REPO_ROOT/host/facts" >"$OO_SRC/host/facts" || fail 'cannot write the scratch facts'
  ln -s "$OO_SRC/host/bin/ug-omp" "$OO_HOME/.local/bin/omp" || fail 'cannot link omp as setup does'
  cat >"$OO_STUBS/sudo" <<EOF
#!/bin/sh
{ pwd; printf '%s\n' "\$@"; } >>"$UG_TMPDIR/sudo.log"
EOF
  cat >"$OO_ROOT/code/bin/omp" <<EOF
#!/bin/sh
printf '%s\n' "\$@" >>"$UG_TMPDIR/omp.log"
EOF
  chmod +x "$OO_STUBS/sudo" "$OO_ROOT/code/bin/omp"
  OO_PROMPT=$OO_HOME/Library/Caches/underground/carly/main/system.md
  printf 'You are Carly.\nKeep answers short.\n' >"$OO_PROMPT"
}

# The owner's terminal spawns omp by name from the owner's PATH with a bare env, from its own folder.
oo_run() {
  oo_rc=0
  rm -f "$UG_TMPDIR/sudo.log" "$UG_TMPDIR/omp.log"
  (cd "$OO_HOME" && env -i HOME="$OO_HOME" USER=owner SHELL=/bin/zsh TMPDIR="${TMPDIR:-/tmp}" PATH="$OO_STUBS:$OO_HOME/.local/bin:/usr/bin:/bin" omp "$@") \
    >/dev/null 2>"$UG_TMPDIR/err" || oo_rc=$?
  oo_err=$(cat "$UG_TMPDIR/err")
  oo_sudo=$(cat "$UG_TMPDIR/sudo.log" 2>/dev/null) || oo_sudo='<none>'
  oo_omp=$(cat "$UG_TMPDIR/omp.log" 2>/dev/null) || oo_omp='<none>'
}

oo_carly_argv() {
  printf '%s\n' --mode rpc --no-tools --tools read,grep,bash,write --no-skills --no-rules --no-extensions --no-lsp --no-title \
    --model @smol --system-prompt "$OO_PROMPT" --session-dir "$OO_HOME/Library/Caches/underground/carly/main/sessions"
}

t_11_2() {
  local argv=() line want
  oo_fixture
  while IFS= read -r line; do argv+=("$line"); done < <(oo_carly_argv)
  want=$(printf '%s\n' / -n -u ugagent "$OO_ROOT/code/bin/carly-omp" --system-prompt "$(cat "$OO_PROMPT")" --tools read,grep,bash,write)
  oo_run "${argv[@]}"
  assert_eq 0 "$oo_rc" "Carly's fresh chat exits 0 ($oo_err)"
  assert_eq "$want" "$oo_sudo" "Carly's fresh chat runs carly-omp as the agent from / with the prompt text and tools"
  oo_run "${argv[@]}" --continue
  assert_eq 0 "$oo_rc" "Carly's continued chat exits 0 ($oo_err)"
  assert_eq "$want"$'\n--continue' "$oo_sudo" "Carly's continued chat passes --continue to carly-omp"
  assert_eq '<none>' "$oo_omp" 'Carly never runs the pinned omp as the owner'
}

t_11_4() {
  local args
  oo_fixture
  for args in 'usage --json' 'usage invalidate'; do
    # shellcheck disable=SC2086
    oo_run $args
    assert_eq 0 "$oo_rc" "omp $args exits 0 ($oo_err)"
    # shellcheck disable=SC2086
    assert_eq "$(printf '%s\n' / -n -H -u ugagent "$OO_ROOT/code/bin/omp" $args)" "$oo_sudo" "omp $args runs as the agent from /"
    assert_eq '<none>' "$oo_omp" "omp $args never runs the pinned omp as the owner"
  done
  for args in 'usage' 'usage reset codex/3' 'usage --json -e /tmp/x.ts'; do
    # shellcheck disable=SC2086
    oo_run $args
    [[ $oo_rc -ne 0 ]] || fail "omp $args exits 0"
    assert_eq '<none>' "$oo_sudo" "omp $args does not call sudo"
  done
}

t_11_3() {
  local args
  oo_fixture
  for args in '' '--version' '-p hi' '--mode json' 'config list'; do
    # shellcheck disable=SC2086
    oo_run $args
    [[ $oo_rc -ne 0 ]] || fail "omp $args exits 0"
    assert_contains "run the agent in the herdr-core session on ugagent@" "$oo_err" "omp $args points at the agent's herdr-core session"
    assert_contains 'over ssh' "$oo_err" "omp $args names the agent's ssh host"
    assert_eq '<none>' "$oo_sudo" "omp $args does not call sudo"
    assert_eq '<none>' "$oo_omp" "omp $args does not run the pinned omp"
  done
}
