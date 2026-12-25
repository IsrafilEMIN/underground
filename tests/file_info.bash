# shellcheck shell=bash

t_29_1() {
  ug_mktemp_dir
  local file=$UG_TMPDIR/file who
  printf 'hello' >"$file"
  ln "$file" "$UG_TMPDIR/second-name"
  chmod 640 "$file"
  TZ=UTC0 touch -t 202001020304.05 "$file"
  who=$(ls -ld "$file" | awk '{ print $3, $4 }')
  assert_eq "0640 2 5 1577934245 $who" "$(/bin/bash "$UG_REPO_ROOT/host/agent/ug-file-info" "$file")" \
    'mode, links, size, time, owner and group have the same form on each system'
}

t_29_2() {
  ug_mktemp_dir
  local program=$UG_REPO_ROOT/host/agent/ug-file-info rc=0 out mode
  : >"$UG_TMPDIR/file"
  chmod 4755 "$UG_TMPDIR/file"
  ln -s file "$UG_TMPDIR/link"
  read -r mode _ < <(/bin/bash "$program" "$UG_TMPDIR/file")
  assert_eq 4755 "$mode" 'a special mode bit is shown'
  read -r mode _ < <(/bin/bash "$program" "$UG_TMPDIR/link")
  [[ $mode != 4755 ]] || fail 'a symlink must be described itself, not its target'
  out=$(/bin/bash "$program" "$UG_TMPDIR/missing" 2>/dev/null) || rc=$?
  [[ $rc -ne 0 && -z $out ]] || fail "a missing file must fail without output (exit $rc, [$out])"
}
