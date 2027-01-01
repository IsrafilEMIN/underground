#!/bin/bash

g75_usage_payload() {
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
printf 'usage: demo [options]\n'
exit 0
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make usage payload executable'
}

t_75_1() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  ct_validate '{"format":1,"tools":[{"name":"demo","version":"1.0",'\
'"url":"https://example.invalid/demo","sha256":"'"$sha"'"}]}'
  ct_valid 'a default entry is accepted'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])["normalized"]
t = d["tools"][0]
abort t.inspect unless t.keys == %w[name version kind url sha256 program strip test test_seconds state]
' "$CT_OUT" || fail 'a default entry keeps the earlier normalized fields'
  ct_validate '{"format":1,"tools":[{"name":"demo","version":"1.0",'\
'"url":"https://example.invalid/demo","sha256":"'"$sha"'","identity":"checksum"}]}'
  ct_valid 'a checksum identity declaration is accepted'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])["normalized"]
t = d["tools"][0]
abort t.inspect unless t["identity"] == "checksum" &&
  t.keys == %w[name version kind url sha256 program strip test test_seconds identity state]
' "$CT_OUT" || fail 'the checksum declaration reaches the normalized entry'
}

t_75_2() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha
  sha=$(ct_sha)
  ct_validate '{"format":1,"tools":[{"name":"demo","version":"1.0",'\
'"url":"https://example.invalid/demo","sha256":"'"$sha"'","identity":"none"}]}'
  ct_invalid 'an unknown identity is rejected'
  assert_contains 'identity must be version or checksum' "$CT_OUT" \
    'the unknown identity refusal names the allowed values'
}

t_75_3() {
  in47_installer_fixture
  g75_usage_payload
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha"
  assert_eq 1 "$IN47_RC" 'an undeclared tool with no version output is refused'
  assert_contains 'release identity' "$IN47_ERR" 'the undeclared refusal names the missing release identity'
  assert_contains 'publish exact version output' "$IN47_ERR" 'the undeclared refusal keeps its action'
  [[ ! -e $IN47_STORE/demo/current && ! -L $IN47_STORE/demo/current ]] ||
    fail 'an undeclared refused tool made a current link'
  [[ ! -e $IN47_STORE/demo/1.0.0 ]] || fail 'an undeclared refused tool stored a version'
  in47_cleanup_fixture
}

t_75_4() {
  in47_installer_fixture
  g75_usage_payload
  local sha spec
  sha=$(in47_sha "$IN47_PAY/file")
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo \
    --sha256 "$sha" --program demo --test-seconds 15 --store "$IN47_STORE" \
    --stage-user none --identity checksum --test --version
  assert_eq 0 "$IN47_RC" "a declared checksum identity installs without version output ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the declared tool becomes current'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0/demo")" 'the declared tool is locked read-only'
  spec=$(<"$IN47_STORE/demo/.test-1.0.0")
  assert_eq $'seconds 15\nidentity checksum\narg --version' "$spec" \
    'the stored start rule records the checksum identity'
  in47_cleanup_fixture
}

t_75_5() {
  in47_installer_fixture
  g75_usage_payload
  local sha before
  sha=$(in47_sha "$IN47_PAY/file")
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo \
    --sha256 "$sha" --program demo --test-seconds 15 --store "$IN47_STORE" \
    --stage-user none --identity checksum --test --version
  assert_eq 0 "$IN47_RC" "the declared install succeeds first ($IN47_ERR)"
  before=$(<"$IN47_STORE/demo/.test-1.0.0")
  in47_do_install 1.0.0 "$sha"
  assert_eq 1 "$IN47_RC" 'removing the checksum declaration rechecks the stored release'
  assert_contains 'release identity' "$IN47_ERR" 'the recheck applies the default version identity'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the stored version stays current after the recheck fails'
  assert_eq "$before" "$(<"$IN47_STORE/demo/.test-1.0.0")" 'a failed recheck keeps the stored start rule'
  in47_cleanup_fixture
}

t_75_6() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo \
    --sha256 "$sha" --program demo --test-seconds 15 --store "$IN47_STORE" \
    --stage-user none --identity none --test --version
  assert_eq 78 "$IN47_RC" 'an unknown identity argument is a settings error'
  assert_contains 'unknown identity none; use version or checksum' "$IN47_ERR" \
    'the unknown identity names its allowed values'
  [[ ! -e $IN47_STORE/demo/1.0.0 ]] || fail 'an invalid identity stored a version'
  in47_cleanup_fixture
}

t_75_7() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 line
  in47_write_wish "$c1" "[$(in47_tool demo 1.0.0 ',"identity":"checksum"')]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a checksum identity wish is accepted ($in47_err)"
  assert_eq done "$(in47_result .state)" 'the checksum identity wish finishes'
  assert_contains '--identity checksum' "$(sed -n 1p "$IN47_CALLS")" \
    'the installer receives the checksum identity'
  in47_write_wish "$c1" "[$(in47_tool demo 1.0.0)]"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a default identity wish is accepted ($in47_err)"
  line=$(awk 'END {print}' "$IN47_CALLS")
  [[ $line != *'--identity'* ]] || fail 'a default identity wish passes no identity option'
}
