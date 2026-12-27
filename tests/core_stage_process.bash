# shellcheck shell=bash

t_48_99() {
  ug_mktemp_dir
  CSP_T=$UG_TMPDIR
  # shellcheck source=../core/lib/base.bash
  source "$UG_REPO_ROOT/core/lib/base.bash" || fail 'cannot load base helpers'
  : >"$CSP_T/ps.args"
  : >"$CSP_T/services.args"
  {
    printf 'services = {\n'
    for pid in 101 102 107 111 112 113 114; do
      printf '  %s  -  com.apple.fixture.%s\n' "$pid" "$pid"
    done
    printf '  103  -  com.apple.lookalike\n}\n  1010  -  com.apple.outside\n'
  } >"$CSP_T/services" || fail 'cannot write service table'

  ug_stage_ps() {
    local rc=0
    printf '%s\n' "$*" >>"$CSP_T/ps.args"
    if [[ -f $CSP_T/ps.out ]]; then /bin/cat "$CSP_T/ps.out"; fi
    if [[ -f $CSP_T/ps.rc ]]; then
      IFS= read -r rc <"$CSP_T/ps.rc" || return 1
    fi
    [[ $rc == 0 ]] || return "$rc"
  }

  ug_stage_domain() {
    local rc
    case $1 in
      900/com.apple.lookalike) printf '\tpath = /tmp/com.apple.lookalike.plist\n\tpid = 103\n'; return ;;
      900/com.apple.fixture.*) printf '\tpath = /System/Library/LaunchAgents/fixture.plist\n\tpid = %s\n' "${1##*.}"; return ;;
    esac
    printf '%s\n' "${1-}" >>"$CSP_T/services.args"
    if [[ -f $CSP_T/services.rc ]]; then
      IFS= read -r rc <"$CSP_T/services.rc" || return 1
      if [[ $rc == 113 ]]; then printf 'Could not print domain: 113: Could not find specified service\n' >&2; fi
      [[ $rc == 0 ]] || return "$rc"
    fi
    if [[ -f $CSP_T/services ]]; then /bin/cat "$CSP_T/services"; fi
  }

  /bin/cat >"$CSP_T/ps.out" <<'EOF'
      0     1     0 /sbin/launchd
    901   108     1 /bin/sh
EOF
  printf '4\n' >"$CSP_T/services.rc"
  local rc=0 out psargs
  out=$(ug_stage_leftovers 900) || rc=$?
  assert_eq 0 "$rc" 'no stage processes succeed without a service domain'
  assert_eq '' "$out" 'no stage processes leave the list empty'
  assert_eq '' "$(<"$CSP_T/services.args")" 'no stage processes skip the service PID lookup'

  /bin/cat >"$CSP_T/ps.out" <<'EOF'
    900   103     1 /tmp/orphan
    900   104   101 /bin/sh
    900   105   900 /usr/libexec/not-a-candidate
EOF
  rc=0
  out=$(ug_stage_leftovers 900) || rc=$?
  assert_eq 0 "$rc" 'plain stage orphans succeed without a service domain'
  assert_eq '103 /tmp/orphan
104 /bin/sh
105 /usr/libexec/not-a-candidate' "$out" 'plain orphans and children are reported without a service lookup'
  assert_eq '' "$(<"$CSP_T/services.args")" 'no candidate system PID 1 child skips the service PID lookup'
  /bin/rm -f "$CSP_T/services.rc"

  /bin/cat >"$CSP_T/ps.out" <<'EOF'
    900   101     1 /usr/libexec/helper-one
    900   102     1 /usr/sbin/helper-two
    900   107     1 /System/Library/helper-three
      0     1     0 /sbin/launchd
    901   108     1 /bin/sh
EOF
  rc=0
  out=$(ug_stage_leftovers 900) || rc=$?
  assert_eq 0 "$rc" 'clean stage processes succeed'
  assert_eq '' "$out" 'trusted PID 1 services under system paths are ignored'
  assert_eq 900 "$(<"$CSP_T/services.args")" 'service PID lookup gets the stage uid'
  psargs=$(<"$CSP_T/ps.args")
  assert_contains '-ww' "$psargs" 'ps runs at full width'
  assert_contains '-axo ruid=,pid=,ppid=,comm=' "$psargs" 'ps reads real uid, pid, ppid and comm'
  [[ $psargs != *args=* && $psargs != *command=* ]] || fail 'ps reads no argv fields'

  /bin/cat >"$CSP_T/ps.out" <<'EOF'
    900   101     1 /usr/libexec/helper-one
    900   102     1 /usr/sbin/helper-two
    900   103     1 /usr/libexec/orphan
    900   104   101 /bin/sh
    900   105   900 /tmp/bad name;x
    901   106     1 /bin/sh
    900   107   900 /System/Library/helper-three
    900   111     1 /usr/bin/helper-four
    900   112     1 /usr/libexec-evil/helper-five
    900   113     1 /tmp/usr/libexec/helper-six
    900   114     1 /usr/libexec/helper-seven
    900  1010     1 /usr/libexec/lookalike
    900  1101     1 /usr/sbin/lookalike
EOF
  rc=0
  out=$(ug_stage_leftovers 900) || rc=$?
  assert_eq 0 "$rc" 'listing stage leftovers succeeds'
  assert_eq '103 /usr/libexec/orphan
104 /bin/sh
105 /tmp/bad_name_x
107 /System/Library/helper-three
111 /usr/bin/helper-four
112 /usr/libexec-evil/helper-five
113 /tmp/usr/libexec/helper-six
1010 /usr/libexec/lookalike
1101 /usr/sbin/lookalike' "$out" 'orphans, children, path or PID lookalikes and unsafe names are reported'

  printf '2\n' >"$CSP_T/ps.rc"
  rc=0
  out=$(ug_stage_leftovers 900) || rc=$?
  [[ $rc != 0 ]] || fail 'a failed ps lookup is an inspection failure'
  assert_eq '' "$out" 'a failed ps lookup prints no leftovers'

  /bin/rm -f "$CSP_T/ps.rc"
  printf '3\n' >"$CSP_T/services.rc"
  rc=0
  out=$(ug_stage_leftovers 900) || rc=$?
  [[ $rc != 0 ]] || fail 'a failed service PID lookup is an inspection failure'
  assert_eq '' "$out" 'a failed service PID lookup prints no leftovers'
  printf '113\n' >"$CSP_T/services.rc"
  out=$(ug_stage_leftovers 900) || fail 'missing user domain has no managed services'
  assert_contains '101 /usr/libexec/helper-one' "$out" 'a system path alone does not exempt a detached process'
  /bin/rm -f "$CSP_T/services.rc"
  printf 'services = {\n 101 - com.apple.fixture\n' >"$CSP_T/services"
  if ug_stage_leftovers 900; then fail 'a truncated launchd table is not proof of ownership'; fi
}
