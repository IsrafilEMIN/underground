# shellcheck shell=bash

t_12_1() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs payload=$UG_TMPDIR/payload dest256=$UG_TMPDIR/out256 dest512=$UG_TMPDIR/out512
  local sha256 sha512 rc
  mkdir -p "$stubs"
  printf 'pinned-archive-bytes\n' >"$payload"
  sha256=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  sha512=$(shasum -a 512 "$payload" | cut -d' ' -f1)
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    *) shift ;;
  esac
done
cp '$payload' "\$out"
EOF
  chmod +x "$stubs/curl"

  rc=0
  (
    PATH=$stubs:/usr/bin:/bin
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/downloads.bash"
    ug_fetch_pinned https://example.invalid/a "$sha256" "$dest256" test-tool
    ug_fetch_pinned https://example.invalid/b "$sha512" "$dest512" test-tool
  ) >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" "ug_fetch_pinned accepts matching SHA-256 and SHA-512 pins ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'pinned-archive-bytes' "$(cat "$dest256")" 'SHA-256 download lands at destination'
  assert_eq 'pinned-archive-bytes' "$(cat "$dest512")" 'SHA-512 download lands at destination'

  rc=0
  (
    PATH=$stubs:/usr/bin:/bin
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/downloads.bash"
    ug_fetch_pinned https://example.invalid/bad "$(printf '%0128d' 0)" "$UG_TMPDIR/bad" test-tool
  ) >"$UG_TMPDIR/out2" 2>"$UG_TMPDIR/err2" || rc=$?
  assert_eq 1 "$rc" 'ug_fetch_pinned rejects a mismatched SHA-512 pin'
  assert_contains 'has SHA-512' "$(cat "$UG_TMPDIR/err2")" 'stderr reports SHA-512 mismatch'
  assert_eq no "$([[ -e $UG_TMPDIR/bad ]] && echo yes || echo no)" 'mismatched SHA-512 download leaves no file'
}
