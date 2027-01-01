# shellcheck shell=bash

o72_make_bz2() {
  local source=$1 target=$2
  /usr/bin/bzip2 -c <"$source" >"$target" || fail 'cannot make the bz2 program'
}

o72_bz2_tool() {
  local version=$1 behavior=${2:-ok}
  in47_reset_payload
  in47_tool_script "$IN47_PAY/src/demo" "$version" "$behavior"
  o72_make_bz2 "$IN47_PAY/src/demo" "$IN47_PAY/file"
}

t_72_1() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  o72_bz2_tool 1.0.0
  local sha net left
  sha=$(in47_sha "$IN47_PAY/file")
  : >"$IN47_FS/net.log"
  in47_do_install 1.0.0 "$sha" "" bz2 bin/demo none 15 0
  assert_eq 0 "$IN47_RC" "a bz2 program installs ($IN47_ERR)"
  assert_eq 'demo@1.0.0' "$IN47_OUT" 'installer prints the installed version'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to the bz2 version'
  assert_eq 'demo 1.0.0' "$("$IN47_STORE/demo/current/bin/demo" --version)" 'the bz2 program runs'
  assert_eq "$(in47_sha "$IN47_PAY/src/demo")" "$(in47_sha "$IN47_STORE/demo/1.0.0/bin/demo")" \
    'the stored program equals the expanded bz2'
  local manifest
  manifest=$(<"$IN47_STORE/demo/.manifest-1.0.0")
  assert_contains 'kind bz2' "$manifest" 'the manifest names kind bz2'
  assert_contains 'program bin/demo' "$manifest" 'the manifest names the program path'
  net=$(<"$IN47_FS/net.log")
  assert_contains 'bunzip2 -dc' "$net" 'the bz2 expansion runs through the isolation helper'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the install leaves no staging folder'
  in47_cleanup_fixture
}

t_72_2() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha net left detail
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the previous release installs ($IN47_ERR)"
  in47_reset_payload
  /bin/dd if=/dev/zero bs=1048576 count=513 2>/dev/null | /usr/bin/bzip2 -1 -c >"$IN47_PAY/file" ||
    fail 'cannot make the oversized bz2 program'
  sha=$(in47_sha "$IN47_PAY/file")
  : >"$IN47_FS/net.log"
  in47_do_install 2.0.0 "$sha" "" bz2 demo none 15 0
  assert_eq 77 "$IN47_RC" "an expanded bz2 over the byte limit is unsafe ($IN47_ERR)"
  assert_contains 'the expanded archive is too large' "$IN47_ERR" 'the size limit refusal is named'
  detail='ug-install-tool-detail: {"stage":"unpack","error":"archive-too-large",'
  detail=${detail}'"action":"use a smaller archive","retry":"none"}'
  assert_contains "$detail" "$IN47_ERR" 'the size limit refusal gives its detail'
  net=$(<"$IN47_FS/net.log")
  assert_contains 'bunzip2 -dc' "$net" 'the size check expands the bz2 program'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active after the size limit'
  assert_eq 'demo 1.0.0' "$("$IN47_STORE/demo/current/demo" --version)" 'the previous release still runs'
  [[ ! -e $IN47_STORE/demo/2.0.0 && ! -L $IN47_STORE/demo/2.0.0 ]] || fail 'the oversized bz2 stored a version'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the oversized bz2 leaves no staging folder'
  in47_cleanup_fixture
}

t_72_3() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha left detail
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the previous release installs ($IN47_ERR)"
  in47_reset_payload
  printf 'this is not a bzip2 program\n' >"$IN47_PAY/file" || fail 'cannot make the corrupt bz2 program'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 2.0.0 "$sha" "" bz2 demo none 15 0
  assert_eq 1 "$IN47_RC" "a corrupt bz2 program fails unpacking ($IN47_ERR)"
  assert_contains 'cannot expand the archive' "$IN47_ERR" 'the corrupt bz2 failure is named'
  detail='ug-install-tool-detail: {"stage":"unpack","error":"archive-unpack-failed",'
  detail=${detail}'"action":"replace the release archive","retry":"none"}'
  assert_contains "$detail" "$IN47_ERR" 'the corrupt bz2 failure gives its detail'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active after a corrupt bz2'
  assert_eq 'demo 1.0.0' "$("$IN47_STORE/demo/current/demo" --version)" 'the previous release still runs'
  [[ ! -e $IN47_STORE/demo/2.0.0 && ! -L $IN47_STORE/demo/2.0.0 ]] || fail 'the corrupt bz2 stored a version'
  [[ ! -e $IN47_STORE/demo/.manifest-2.0.0 && ! -L $IN47_STORE/demo/.manifest-2.0.0 ]] ||
    fail 'the corrupt bz2 stored a manifest'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the corrupt bz2 leaves no staging folder'
  in47_cleanup_fixture
}

t_72_4() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha net wrong left detail
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the previous release installs ($IN47_ERR)"
  o72_bz2_tool 2.0.0
  sha=$(in47_sha "$IN47_PAY/file")
  wrong=$(printf '%064d' 0 | tr '0' 'b')
  [[ $wrong != "$sha" ]] || fail 'the wrong digest must differ'
  : >"$IN47_FS/net.log"
  in47_do_install 2.0.0 "$wrong" "" bz2 demo none 15 0
  assert_eq 77 "$IN47_RC" "a bz2 sha256 mismatch is unsafe ($IN47_ERR)"
  assert_contains 'sha256 mismatch' "$IN47_ERR" 'the bz2 checksum refusal is named'
  detail='ug-install-tool-detail: {"stage":"verify","error":"sha256-mismatch",'
  detail=${detail}'"action":"check the release digest","retry":"none"}'
  assert_contains "$detail" "$IN47_ERR" 'the bz2 checksum refusal gives its detail'
  net=$(<"$IN47_FS/net.log")
  [[ $net != *'bunzip2'* ]] || fail "the checksum was checked after expansion: $net"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the previous release stays active after a checksum mismatch'
  [[ ! -e $IN47_STORE/demo/2.0.0 && ! -L $IN47_STORE/demo/2.0.0 ]] || fail 'the checksum mismatch stored a version'
  left=$(find "$IN47_STORE" -name '.stage.*' -print)
  assert_eq '' "$left" 'the checksum mismatch leaves no staging folder'
  in47_cleanup_fixture
}

t_72_5() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  o72_bz2_tool 1.0.0
  local sha chowns
  sha=$(in47_sha "$IN47_PAY/file")
  : >"$IN47_FS/chown.log"
  in47_do_install 1.0.0 "$sha" "" bz2 demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "a bz2 program installs as root with the staging user ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to the bz2 version'
  chowns=$(<"$IN47_FS/chown.log")
  assert_contains '_ugstage' "$chowns" 'the download folder is given to _ugstage'
  assert_eq 1 "$(/usr/bin/grep -c '_ugstage' "$IN47_FS/chown.log" || true)" \
    'only the download folder is given to _ugstage'
  assert_contains "$IN47_ME" "$chowns" 'the staging folders are taken back'
  assert_contains '_ugstage' "$(<"$IN47_FS/sudo.log")" 'foreign work runs as _ugstage'
  in47_cleanup_fixture
}

t_72_6() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  o72_bz2_tool 1.0.0
  local sha net
  sha=$(in47_sha "$IN47_PAY/file")
  : >"$IN47_FS/net.log"
  in47_do_install 1.0.0 "$sha" "" bz2 demo none 15 0
  assert_eq 0 "$IN47_RC" "a bz2 program installs ($IN47_ERR)"
  net=$(<"$IN47_FS/net.log")
  assert_contains 'bunzip2 -dc' "$net" 'the bz2 expansion uses the isolated runner'
  in47_cleanup_fixture
}

t_72_7() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  o72_bz2_tool 1.0.0
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bz2 bin/demo none 15 0
  assert_eq 0 "$IN47_RC" "a bz2 program installs ($IN47_ERR)"
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0/bin/demo")" 'the bz2 program is mode 555'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0/bin")" 'the bz2 program folder is mode 555'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0")" 'the bz2 version folder is mode 555'
  assert_eq 444 "$(ug_mode "$IN47_STORE/demo/.manifest-1.0.0")" 'the manifest is mode 444'
  in47_cleanup_fixture
}

t_72_8() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  o72_bz2_tool 1.0.0
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bz2 demo none 15 0
  assert_eq 0 "$IN47_RC" "the installer expands the bz2 kind ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to the bz2 version'
  in47_cleanup_fixture
}

t_72_9() {
  ug_mktemp_dir
  CT_T=$UG_TMPDIR
  local sha entry
  sha=$(ct_sha)
  entry='"name":"restic","version":"0.19.1","kind":"bz2",'
  entry=${entry}'"url":"https://downloads.invalid/restic.bz2","sha256":"'"$sha"'",'
  entry=${entry}'"program":"bin/restic","test":["--version"],"test_seconds":15'
  ct_validate '{"format":1,"tools":[{'"$entry"'}]}'
  ct_valid 'a bz2 tool entry is accepted'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])["normalized"]["tools"][0]
abort d.inspect unless d["kind"] == "bz2" && d["strip"] == 0 && d["program"] == "bin/restic"
' "$CT_OUT" || fail 'the normalized bz2 entry keeps its kind and defaults'
  ct_validate '{"format":1,"tools":[{'"$entry"',"strip":1}]}'
  ct_invalid 'strip 1 with bz2 is refused'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(ARGV[0])
abort d.inspect unless d["text"].include?("strip cannot be 1 with bz2")
' "$CT_OUT" || fail 'the bz2 strip refusal names bz2'
  in47_installer_fixture
  IN47_ROOT_ID=0
  o72_bz2_tool 0.19.1
  sha=$(in47_sha "$IN47_PAY/file")
  in47_install --name restic --version 0.19.1 --kind bz2 --url https://example.invalid/restic.bz2 \
    --sha256 "$sha" --program bin/restic --strip 1 --test-seconds 15 --store "$IN47_STORE" \
    --stage-user none --test --version
  assert_eq 78 "$IN47_RC" "strip with bz2 is settings ($IN47_ERR)"
  assert_contains 'strip must be 0, or 1 for an archive' "$IN47_ERR" 'the installer names the strip rule'
  [[ ! -e $IN47_STORE/restic ]] || fail 'the refused strip request created a tool folder'
  in47_cleanup_fixture
}
