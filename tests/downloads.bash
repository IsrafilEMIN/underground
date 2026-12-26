# shellcheck shell=bash

t_12_3() {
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

t_12_19() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs dir=$UG_TMPDIR/dl payload=$UG_TMPDIR/payload
  local sha rc calls
  mkdir -p "$stubs" "$dir"
  printf 'resume-this-download-in-two-parts\n' >"$payload"
  sha=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  cat >"$stubs/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$UG_TMPDIR/args'
out=
resume=0
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    -C) resume=1; shift 2 ;;
    *) shift ;;
  esac
done
n=\$(cat '$UG_TMPDIR/count' 2>/dev/null || printf 0)
n=\$((n + 1))
printf '%s\n' "\$n" >'$UG_TMPDIR/count'
if [ -f "\$out" ]; then size=\$(wc -c <"\$out" | tr -d ' '); else size=0; fi
printf '%s %s %s\n' "\$n" "\$resume" "\$size" >>'$UG_TMPDIR/calls'
if [ "\$n" -eq 1 ]; then
  head -c 5 '$payload' >"\$out"
  exit 28
fi
if [ "\$resume" -eq 1 ]; then
  dd if='$payload' bs=1 skip=5 2>/dev/null >>"\$out"
else
  cp '$payload' "\$out"
fi
EOF
  chmod +x "$stubs/curl"

  rc=0
  (
    PATH=$stubs:/usr/bin:/bin
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/downloads.bash"
    ug_fetch_pinned https://example.invalid/resume "$sha" "$dir/tool.zip" test-tool
  ) >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" "ug_fetch_pinned resumes a stalled download ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'resume-this-download-in-two-parts' "$(cat "$dir/tool.zip")" 'the resumed download is complete'
  calls=$(cat "$UG_TMPDIR/calls")
  assert_eq 2 "$(printf '%s\n' "$calls" | wc -l | tr -d ' ')" 'a partial download retries exactly once'
  assert_contains '2 1 5' "$calls" 'the retry asks curl to continue from the partial file'
  args=$(cat "$UG_TMPDIR/args")
  assert_contains '--speed-limit 1024 --speed-time 60' "$args" 'the download fails on a stall, not on elapsed time'
  assert_eq no "$([[ $args == *--max-time* ]] && echo yes || echo no)" 'the download has no total time cap'
  assert_eq tool.zip "$(ls -A "$dir")" 'no temp file remains after a resumed download'
}

t_12_20() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs dir=$UG_TMPDIR/dl payload=$UG_TMPDIR/payload
  local sha rc calls
  mkdir -p "$stubs" "$dir"
  printf 'stalling-payload\n' >"$payload"
  sha=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  printf 'previous\n' >"$dir/tool.zip"
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    *) shift ;;
  esac
done
n=\$(cat '$UG_TMPDIR/count' 2>/dev/null || printf 0)
n=\$((n + 1))
printf '%s\n' "\$n" >'$UG_TMPDIR/count'
printf '%s\n' "\$n" >>'$UG_TMPDIR/calls'
head -c 3 '$payload' >>"\$out"
exit 28
EOF
  chmod +x "$stubs/curl"

  rc=0
  (
    PATH=$stubs:/usr/bin:/bin
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/downloads.bash"
    ug_fetch_pinned https://example.invalid/stall "$sha" "$dir/tool.zip" test-tool
  ) >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 1 "$rc" 'ug_fetch_pinned fails when every attempt stalls'
  assert_eq 5 "$(wc -l <"$UG_TMPDIR/calls" | tr -d ' ')" 'stalls stop after the bounded number of attempts'
  assert_contains 'stalled; resuming (2/5)' "$(cat "$UG_TMPDIR/err")" 'stderr reports the first stall and retry'
  assert_contains 'download of https://example.invalid/stall failed' "$(cat "$UG_TMPDIR/err")" 'stderr reports the exhausted download'
  assert_eq previous "$(cat "$dir/tool.zip")" 'a failed download leaves the old destination untouched'
  assert_eq tool.zip "$(ls -A "$dir")" 'a failed download removes its temp file'
}

t_12_21() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs dir=$UG_TMPDIR/dl payload=$UG_TMPDIR/payload
  local sha rc calls
  mkdir -p "$stubs" "$dir"
  printf 'no-range-support-payload\n' >"$payload"
  sha=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=
resume=0
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    -C) resume=1; shift 2 ;;
    *) shift ;;
  esac
done
n=\$(cat '$UG_TMPDIR/count' 2>/dev/null || printf 0)
n=\$((n + 1))
printf '%s\n' "\$n" >'$UG_TMPDIR/count'
if [ -f "\$out" ]; then size=\$(wc -c <"\$out" | tr -d ' '); else size=0; fi
printf '%s %s %s\n' "\$n" "\$resume" "\$size" >>'$UG_TMPDIR/calls'
if [ "\$n" -eq 1 ]; then
  head -c 5 '$payload' >"\$out"
  exit 28
fi
if [ "\$n" -eq 2 ]; then
  cat '$payload' >>"\$out"
else
  cp '$payload' "\$out"
fi
EOF
  chmod +x "$stubs/curl"

  rc=0
  (
    PATH=$stubs:/usr/bin:/bin
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/downloads.bash"
    ug_fetch_pinned https://example.invalid/range "$sha" "$dir/tool.zip" test-tool
  ) >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" "ug_fetch_pinned refetches from zero when the server ignores Range ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'no-range-support-payload' "$(cat "$dir/tool.zip")" 'the refetched download is complete'
  calls=$(cat "$UG_TMPDIR/calls")
  assert_eq 3 "$(printf '%s\n' "$calls" | wc -l | tr -d ' ')" 'the pin mismatch after resume causes exactly one refetch'
  assert_contains '2 1 5' "$calls" 'the appending retry was a resumed download'
  assert_contains '3 0 0' "$calls" 'the refetch starts from zero without a Range request'
  assert_contains 'fetching it from zero' "$(cat "$UG_TMPDIR/err")" 'stderr names the refetch from zero'
  assert_eq tool.zip "$(ls -A "$dir")" 'no temp file remains after the refetch'
}

t_12_22() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs dir=$UG_TMPDIR/dl payload=$UG_TMPDIR/payload
  local sha rc calls
  mkdir -p "$stubs" "$dir"
  printf 'pinned-payload\n' >"$payload"
  sha=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  printf 'previous\n' >"$dir/tool.zip"
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=
resume=0
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    -C) resume=1; shift 2 ;;
    *) shift ;;
  esac
done
n=\$(cat '$UG_TMPDIR/count' 2>/dev/null || printf 0)
n=\$((n + 1))
printf '%s\n' "\$n" >'$UG_TMPDIR/count'
if [ -f "\$out" ]; then size=\$(wc -c <"\$out" | tr -d ' '); else size=0; fi
printf '%s %s %s\n' "\$n" "\$resume" "\$size" >>'$UG_TMPDIR/calls'
if [ "\$n" -eq 1 ]; then
  head -c 5 '$payload' >"\$out"
  exit 28
fi
if [ "\$n" -eq 2 ]; then
  printf 'wrong-bytes\n' >>"\$out"
else
  printf 'wrong-bytes\n' >"\$out"
fi
EOF
  chmod +x "$stubs/curl"

  rc=0
  (
    PATH=$stubs:/usr/bin:/bin
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/ug.bash"
    # shellcheck disable=SC1091
    source "$UG_REPO_ROOT/host/lib/downloads.bash"
    ug_fetch_pinned https://example.invalid/wrong "$sha" "$dir/tool.zip" test-tool
  ) >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 1 "$rc" 'ug_fetch_pinned fails when the refetched download also mismatches'
  assert_contains 'has SHA-256' "$(cat "$UG_TMPDIR/err")" 'stderr reports the second checksum mismatch'
  assert_contains 'nothing changed' "$(cat "$UG_TMPDIR/err")" 'stderr says the destination is unchanged'
  assert_eq 3 "$(wc -l <"$UG_TMPDIR/calls" | tr -d ' ')" 'a persistent mismatch refetches exactly once'
  assert_eq previous "$(cat "$dir/tool.zip")" 'a persistent mismatch leaves the old destination untouched'
  assert_eq tool.zip "$(ls -A "$dir")" 'a persistent mismatch removes its temp file'
}

t_12_23() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs dir=$UG_TMPDIR/dl payload=$UG_TMPDIR/payload
  local sha rc calls
  mkdir -p "$stubs" "$dir"
  printf 'resume-rejected-payload\n' >"$payload"
  sha=$(shasum -a 256 "$payload" | cut -d' ' -f1)
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=
resume=0
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    -C) resume=1; shift 2 ;;
    *) shift ;;
  esac
done
n=\$(cat '$UG_TMPDIR/count' 2>/dev/null || printf 0)
n=\$((n + 1))
printf '%s\n' "\$n" >'$UG_TMPDIR/count'
if [ -f "\$out" ]; then size=\$(wc -c <"\$out" | tr -d ' '); else size=0; fi
printf '%s %s %s\n' "\$n" "\$resume" "\$size" >>'$UG_TMPDIR/calls'
if [ "\$n" -eq 1 ]; then
  head -c 5 '$payload' >"\$out"
  exit 28
fi
if [ "\$n" -eq 2 ]; then
  exit 33
fi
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
    ug_fetch_pinned https://example.invalid/rejected "$sha" "$dir/tool.zip" test-tool
  ) >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 0 "$rc" "ug_fetch_pinned refetches from zero when curl rejects the resume ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'resume-rejected-payload' "$(cat "$dir/tool.zip")" 'the refetched download is complete'
  calls=$(cat "$UG_TMPDIR/calls")
  assert_eq 3 "$(printf '%s\n' "$calls" | wc -l | tr -d ' ')" 'a rejected resume causes exactly one refetch'
  assert_contains '2 1 5' "$calls" 'the rejected request was a resumed download'
  assert_contains '3 0 0' "$calls" 'the refetch starts from zero without a Range request'
  assert_contains 'cannot resume; fetching it from zero' "$(cat "$UG_TMPDIR/err")" 'stderr names the rejected resume'
  assert_eq tool.zip "$(ls -A "$dir")" 'no temp file remains after the rejected resume'
}

t_12_36() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs store=$UG_TMPDIR/store payload=$UG_TMPDIR/demo.sh sha rc=0 out
  mkdir -p "$stubs" "$store"
  printf '#!/bin/sh\necho demo-1.0.0\n' >"$payload"
  chmod 755 "$payload"
  sha=$(shasum -a 256 "$payload" | awk '{print $1}')
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=""
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-o" ]; then out=\$2; shift 2; else shift; fi
done
cp "$payload" "\$out"
EOF
  chmod +x "$stubs/curl"
  out=$("$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$stubs:/usr/bin:/bin" \
    --name demo --version 1.0.0 --url https://example.invalid/demo \
    --sha256 "$sha" --store "$store" --stage-user none --test --version 2>"$UG_TMPDIR/err") || rc=$?
  assert_eq 0 "$rc" "ug-install-tool installs verified tool ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'demo@1.0.0' "$out" 'installer prints installed name@version'
  assert_eq '1.0.0' "$(readlink "$store/demo/current")" 'current link points to installed version'
  assert_eq 555 "$(ug_mode "$store/demo/1.0.0/demo")" 'installed binary is mode 555'
}

t_12_37() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs store=$UG_TMPDIR/store payload=$UG_TMPDIR/demo.sh bad_sha rc=0
  mkdir -p "$stubs" "$store"
  printf '#!/bin/sh\necho demo\n' >"$payload"
  bad_sha=$(printf '0%.0s' {1..64})
  cat >"$stubs/curl" <<EOF
#!/bin/sh
out=""
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "-o" ]; then out=\$2; shift 2; else shift; fi
done
cp "$payload" "\$out"
EOF
  chmod +x "$stubs/curl"
  "$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$stubs:/usr/bin:/bin" \
    --name demo --version 1.0.0 --url https://example.invalid/demo \
    --sha256 "$bad_sha" --store "$store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_unsafe" "$rc" 'sha256 mismatch is refused'
  assert_contains 'sha256 mismatch' "$(cat "$UG_TMPDIR/err")" 'stderr names sha256 mismatch'
  assert_eq no "$([[ -e $store/demo/1.0.0 ]] && echo yes || echo no)" 'nothing is promoted on mismatch'
}

t_12_38() {
  ug_mktemp_dir
  local store=$UG_TMPDIR/store rc=0
  mkdir -p "$store"
  "$UG_REPO_ROOT/host/bin/ug-install-tool" \
    --name demo --version latest --url https://example.invalid/demo \
    --sha256 "$(printf 'a%.0s' {1..64})" --store "$store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_settings" "$rc" 'version latest is refused'
  rc=0
  "$UG_REPO_ROOT/host/bin/ug-install-tool" \
    --name demo --version 1.0.0 --url http://example.invalid/demo \
    --sha256 "$(printf 'a%.0s' {1..64})" --store "$store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_unsafe" "$rc" 'plain http URL is refused'
}

# Runs the installer with an id stub that answers 0 for the caller. $1 is the
# staging user, $2 the user number of _ugstage (empty: no such user), $3 the
# words that the refusal must contain.
stage_user_refused() {
  ug_mktemp_dir
  local stubs=$UG_TMPDIR/stubs store=$UG_TMPDIR/store rc=0
  mkdir -p "$stubs" "$store"
  cat >"$stubs/id" <<EOF
#!/bin/sh
[ "\$#" -gt 1 ] || { echo 0; exit 0; }
case \$2 in
  root | 0) echo 0 ;;
  _ugstage) [ -n "$2" ] || exit 1; echo "$2" ;;
  *) echo 502 ;;
esac
EOF
  printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$UG_TMPDIR/staged" >"$stubs/mktemp"
  printf '#!/bin/sh\n: >"%s"\nexit 22\n' "$UG_TMPDIR/downloaded" >"$stubs/curl"
  chmod +x "$stubs/id" "$stubs/mktemp" "$stubs/curl"
  "$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$stubs:/usr/bin:/bin" \
    --name demo --version 1.0.0 --url https://example.invalid/demo \
    --sha256 "$(printf 'a%.0s' {1..64})" --store "$store" --stage-user "$1" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_unsafe" "$rc" "root refuses staging user $1 ($(cat "$UG_TMPDIR/err"))"
  assert_contains "$3" "$(cat "$UG_TMPDIR/err")" 'stderr names the reason'
  assert_eq '' "$(ls -A "$store")" 'the store is untouched'
  assert_eq no "$([[ -e $UG_TMPDIR/staged ]] && echo yes || echo no)" 'no staging folder is made'
  assert_eq no "$([[ -e $UG_TMPDIR/downloaded ]] && echo yes || echo no)" 'nothing is downloaded'
}

t_12_39() { stage_user_refused root 450 'only the staging user _ugstage is accepted, not root'; }

t_12_40() { stage_user_refused 0 450 'only the staging user _ugstage is accepted, not 0'; }

t_12_41() { stage_user_refused ugagent 450 'only the staging user _ugstage is accepted, not ugagent'; }

t_12_42() { stage_user_refused _ugstage 0 'must not have user number 0'; }

t_12_43() { stage_user_refused _ugstage '' '_ugstage must exist'; }

# A tool with versions 1.0.0 and 2.0.0 and a curl stub that writes down each download.
versions_setup() {
  ug_mktemp_dir
  vs_store=$UG_TMPDIR/store
  local version
  mkdir -p "$UG_TMPDIR/stubs" "$vs_store"
  for version in 1.0.0 2.0.0; do
    printf '#!/bin/sh\n[ ! -e "%s" ] || exit 9\necho demo-%s\n' "$UG_TMPDIR/broken" "$version" >"$UG_TMPDIR/$version"
  done
  cat >"$UG_TMPDIR/stubs/curl" <<EOF
#!/bin/sh
out=""
while [ "\$#" -gt 0 ]; do
  case \$1 in -o) out=\$2; shift 2 ;; https://*) url=\$1; shift ;; *) shift ;; esac
done
echo "\$url" >>"$UG_TMPDIR/downloads"
cp "$UG_TMPDIR/\${url##*/}" "\$out"
EOF
  chmod +x "$UG_TMPDIR/stubs/curl"
}

# Installs version $1 and sets vs_rc. $2 may name another archive hash; further
# words go to the installer.
versions_install() {
  local version=$1 sha=${2:-}
  shift; (($# == 0)) || shift
  [[ -n $sha ]] || sha=$(shasum -a 256 "$UG_TMPDIR/$version" | awk '{print $1}')
  vs_rc=0
  "$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$UG_TMPDIR/stubs:/usr/bin:/bin" \
    --name demo --version "$version" --url "https://example.invalid/$version" --sha256 "$sha" \
    --store "$vs_store" --stage-user none "$@" >/dev/null 2>"$UG_TMPDIR/err" || vs_rc=$?
}

versions_in_use() { "$vs_store/demo/current/demo"; }

t_12_44() {
  versions_setup
  versions_install 1.0.0
  versions_install 2.0.0
  assert_eq demo-2.0.0 "$(versions_in_use)" "2.0.0 is in use after the update ($(cat "$UG_TMPDIR/err"))"
  versions_install 1.0.0
  assert_eq 0 "$vs_rc" "going back to 1.0.0 works ($(cat "$UG_TMPDIR/err"))"
  assert_eq demo-1.0.0 "$(versions_in_use)" '1.0.0 is in use again'
  versions_install 1.0.0
  assert_eq 0 "$vs_rc" 'the version in use is accepted again'
  assert_eq 2 "$(wc -l <"$UG_TMPDIR/downloads" | tr -d ' ')" 'each version was downloaded only once'
  assert_eq 'installed installed switched' \
    "$(sed 's/.*"event":"\([a-z]*\)".*/\1/' "$vs_store/install.log" | tr '\n' ' ' | sed 's/ $//')" \
    'the log has one line per change and none for the unchanged run'
}

t_12_45() {
  versions_setup
  versions_install 1.0.0
  versions_install 2.0.0
  versions_install 1.0.0 "$(printf 'a%.0s' {1..64})"
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'the stored 1.0.0 is refused when another archive is asked for'
  chmod 755 "$vs_store/demo/1.0.0" "$vs_store/demo/1.0.0/demo"
  printf 'echo changed\n' >>"$vs_store/demo/1.0.0/demo"
  chmod 555 "$vs_store/demo/1.0.0" "$vs_store/demo/1.0.0/demo"
  versions_install 1.0.0
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'a changed stored file is refused'
  assert_eq demo-2.0.0 "$(versions_in_use)" '2.0.0 stays in use'
}

t_12_46() {
  versions_setup
  versions_install 1.0.0
  printf '#!/bin/sh\ncase "$*" in *File.rename*) exit 1 ;; esac\nexec /usr/bin/ruby "$@"\n' >"$UG_TMPDIR/stubs/ruby"
  chmod +x "$UG_TMPDIR/stubs/ruby"
  versions_install 2.0.0
  assert_eq "$ug_exit_failed" "$vs_rc" 'a failed switch is a failed install'
  assert_contains 'cannot switch' "$(cat "$UG_TMPDIR/err")" 'stderr names the failed switch'
  assert_eq demo-1.0.0 "$(versions_in_use)" 'the old version still works'
  rm "$UG_TMPDIR/stubs/ruby"
  versions_install 2.0.0
  assert_eq demo-2.0.0 "$(versions_in_use)" 'the next try switches'
}

t_12_47() {
  versions_setup
  versions_install 1.0.0
  versions_install 2.0.0
  local i watcher
  (
    while [[ ! -e $UG_TMPDIR/stop ]]; do
      [[ -e $vs_store/demo/current ]] || printf 'missing\n' >>"$UG_TMPDIR/missing"
    done
  ) &
  watcher=$!
  for i in 1 2 3 4; do
    versions_install 1.0.0
    versions_install 2.0.0
  done
  : >"$UG_TMPDIR/stop"
  wait "$watcher"
  assert_eq 10 "$(wc -l <"$vs_store/install.log" | tr -d ' ')" 'two installs and eight switches ran'
  assert_eq no "$([[ -e $UG_TMPDIR/missing ]] && echo yes || echo no)" 'current was never missing while switching'
}

t_12_48() {
  versions_setup
  versions_install 1.0.0
  versions_install 2.0.0
  : >"$UG_TMPDIR/broken"
  versions_install 1.0.0
  assert_eq "$ug_exit_failed" "$vs_rc" 'a stored version that does not start is refused'
  rm "$UG_TMPDIR/broken"
  assert_eq demo-2.0.0 "$(versions_in_use)" '2.0.0 stays in use'
}

t_12_49() {
  versions_setup
  versions_install 1.0.0
  printf '#!/bin/sh\nsleep 20 &\nsleep 20\n' >"$UG_TMPDIR/2.0.0"
  versions_install 2.0.0 '' --test-seconds 1
  assert_eq "$ug_exit_timeout" "$vs_rc" "a tool that hangs is stopped ($(cat "$UG_TMPDIR/err"))"
  assert_eq '' "$(find "$vs_store" -maxdepth 1 -name '.stage.*')" 'the staging folder is gone'
  assert_eq no "$([[ -e $vs_store/demo/2.0.0 ]] && echo yes || echo no)" 'the hanging version is not in the store'
  assert_eq demo-1.0.0 "$(versions_in_use)" '1.0.0 stays in use'
}

t_12_50() {
  versions_setup
  local file bin=$UG_TMPDIR/no-timeout rc=0
  mkdir "$bin"
  for file in /bin/* /usr/bin/*; do
    [[ ${file##*/} == timeout || -e $bin/${file##*/} ]] || ln -s "$file" "$bin/${file##*/}"
  done
  "$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$UG_TMPDIR/stubs:$bin" \
    --name demo --version 1.0.0 --url https://example.invalid/1.0.0 \
    --sha256 "$(printf 'a%.0s' {1..64})" --store "$vs_store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_settings" "$rc" 'without a timeout program the install is refused'
  assert_contains 'no timeout program' "$(cat "$UG_TMPDIR/err")" 'stderr names the missing program'
  assert_eq no "$([[ -e $UG_TMPDIR/downloads ]] && echo yes || echo no)" 'nothing is downloaded'
}

t_12_51() {
  versions_setup
  versions_install 1.0.0
  assert_eq 600 "$(ug_mode "$vs_store/.install.lock")" 'no other account can open the lock and block updates'
}

t_12_52() {
  versions_setup
  local holder n
  /bin/bash "$UG_REPO_ROOT/host/agent/ug-lock" 0 "$vs_store/.install.lock" \
    /bin/sh -c ': >"$1"; while [ ! -e "$2" ]; do sleep 0.1; done' sh "$UG_TMPDIR/held" "$UG_TMPDIR/release" &
  holder=$!
  for ((n = 0; n < 50; n++)); do
    [[ ! -e $UG_TMPDIR/held ]] || break
    sleep 0.1
  done
  versions_install 1.0.0
  : >"$UG_TMPDIR/release"
  wait "$holder"
  assert_eq "$ug_exit_busy" "$vs_rc" 'a second installation at the same time is refused'
  assert_contains 'another installation uses' "$(cat "$UG_TMPDIR/err")" 'stderr says why'
}

t_12_53() {
  versions_setup
  mkdir "$UG_TMPDIR/tree"
  cp "$UG_TMPDIR/1.0.0" "$UG_TMPDIR/tree/demo"
  chmod 755 "$UG_TMPDIR/tree/demo"
  COPYFILE_DISABLE=1 tar -czf "$UG_TMPDIR/1.0.0" -C "$UG_TMPDIR/tree" .
  versions_install 1.0.0 '' --kind tar.gz
  assert_eq demo-1.0.0 "$(versions_in_use)" "a tar.gz installs ($(cat "$UG_TMPDIR/err"))"
  cp "$UG_TMPDIR/2.0.0" "$UG_TMPDIR/tree/demo"
  ln -s /etc/passwd "$UG_TMPDIR/tree/link"
  COPYFILE_DISABLE=1 tar -czf "$UG_TMPDIR/2.0.0" -C "$UG_TMPDIR/tree" .
  versions_install 2.0.0 '' --kind tar.gz
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'an archive with a link in it is refused'
  assert_eq demo-1.0.0 "$(versions_in_use)" '1.0.0 stays in use'
}

t_12_54() {
  versions_setup
  head -c $((513 * 1024 * 1024)) /dev/zero | gzip -1 >"$UG_TMPDIR/1.0.0"
  versions_install 1.0.0 '' --kind tar.gz
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'an archive that expands over the limit is refused'
  assert_contains 'expanded archive is too large' "$(cat "$UG_TMPDIR/err")" 'stderr says why'
}

# The caller cannot bring its own programs or start files into the installer.
t_12_57() {
  versions_setup
  local program evil=$UG_TMPDIR/evil rc=0
  mkdir "$evil"
  for program in bash env dirname id mkdir timeout; do
    printf '#!/bin/sh\n: >"%s"\nexit 1\n' "$UG_TMPDIR/taken" >"$evil/$program"
    chmod +x "$evil/$program"
  done
  PATH=$evil:$PATH "$UG_REPO_ROOT/host/bin/ug-install-tool" --name demo --version latest \
    --url https://example.invalid/1.0.0 --sha256 "$(printf 'a%.0s' {1..64})" \
    --store "$vs_store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq no "$([[ -e $UG_TMPDIR/taken ]] && echo yes || echo no)" "no program of the caller's PATH was started"
  assert_eq "$ug_exit_settings" "$rc" "the installer itself ran ($(cat "$UG_TMPDIR/err"))"
}

t_12_58() {
  versions_setup
  printf ': >"%s"\n' "$UG_TMPDIR/taken" >"$UG_TMPDIR/startfile"
  BASH_ENV=$UG_TMPDIR/startfile ENV=$UG_TMPDIR/startfile versions_install 1.0.0
  assert_eq 0 "$vs_rc" "the install works ($(cat "$UG_TMPDIR/err"))"
  assert_eq no "$([[ -e $UG_TMPDIR/taken ]] && echo yes || echo no)" "the caller's start file was not read"
}

t_12_59() {
  versions_setup
  printf 'File.write("%s", "")\n' "$UG_TMPDIR/taken" >"$UG_TMPDIR/evil.rb"
  RUBYOPT=-r$UG_TMPDIR/evil.rb versions_install 1.0.0
  assert_eq 0 "$vs_rc" "the install works ($(cat "$UG_TMPDIR/err"))"
  assert_eq no "$([[ -e $UG_TMPDIR/taken ]] && echo yes || echo no)" "the caller's ruby options were not used"
}

# No word of the caller skips the empty environment or the lock.
t_12_62() {
  versions_setup
  local word rc
  printf 'File.write("%s", "")\n' "$UG_TMPDIR/taken" >"$UG_TMPDIR/evil.rb"
  for word in --clean --locked; do
    rc=0
    RUBYOPT=-r$UG_TMPDIR/evil.rb "$UG_REPO_ROOT/host/bin/ug-install-tool" "$word" --name demo --version 1.0.0 \
      --url https://example.invalid/1.0.0 --sha256 "$(printf 'a%.0s' {1..64})" \
      --store "$vs_store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
    assert_eq "$ug_exit_usage" "$rc" "$word is not a word of the installer ($(cat "$UG_TMPDIR/err"))"
  done
  assert_eq no "$([[ -e $UG_TMPDIR/taken ]] && echo yes || echo no)" "the caller's ruby options were not used"
  assert_eq '' "$(ls -A "$vs_store")" 'the store is untouched'
}

t_12_63() {
  versions_setup
  local rc=0
  env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/var/empty RUBYOPT=-W0 /bin/bash -p "$UG_REPO_ROOT/host/lib/install-tool.bash" --name demo --version 1.0.0 \
    --url https://example.invalid/1.0.0 --sha256 "$(printf 'a%.0s' {1..64})" \
    --store "$vs_store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_unsafe" "$rc" 'the worker refuses an environment that is not clean'
  assert_contains 'the environment has RUBYOPT' "$(cat "$UG_TMPDIR/err")" 'stderr names what is too much'
}

t_12_64() {
  versions_setup
  local rc=0
  env -i PATH="$UG_TMPDIR/evil:/usr/bin:/bin:/usr/sbin:/sbin" HOME=/var/empty /bin/bash -p "$UG_REPO_ROOT/host/lib/install-tool.bash" \
    --name demo --version latest 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_unsafe" "$rc" 'the worker refuses another PATH'
  assert_contains 'PATH or HOME is not the fixed one' "$(cat "$UG_TMPDIR/err")" 'stderr says why'
}

t_12_66() {
  versions_setup
  versions_install 1.0.0
  printf '#!/bin/sh\nprintf 404\nexit 22\n' >"$UG_TMPDIR/stubs/curl"
  versions_install 2.0.0
  assert_eq "$ug_exit_failed" "$vs_rc" 'a file that is not on the server is a failure, not a lost network'
  assert_contains 'the server answers 404' "$(cat "$UG_TMPDIR/err")" 'stderr says what the server said'
  printf '#!/bin/sh\nprintf 503\nexit 22\n' >"$UG_TMPDIR/stubs/curl"
  versions_install 2.0.0
  assert_eq "$ug_exit_unreachable" "$vs_rc" 'a server with a fault of its own can be tried again'
  assert_eq demo-1.0.0 "$(versions_in_use)" '1.0.0 stays in use'
}

t_12_65() {
  versions_setup
  command -v zip >/dev/null || fail 'the test needs zip'
  local version
  for version in 1.0.0 2.0.0; do
    mkdir -p "$UG_TMPDIR/tree-$version/demo_$version/bin"
    cp "$UG_TMPDIR/$version" "$UG_TMPDIR/tree-$version/demo_$version/bin/demo"
    chmod 755 "$UG_TMPDIR/tree-$version/demo_$version/bin/demo"
  done
  printf 'second top\n' >"$UG_TMPDIR/tree-2.0.0/extra"
  for version in 1.0.0 2.0.0; do
    rm "$UG_TMPDIR/$version"
    (cd "$UG_TMPDIR/tree-$version" && zip -q -r "$UG_TMPDIR/$version.zip" .) && mv "$UG_TMPDIR/$version.zip" "$UG_TMPDIR/$version" ||
      fail 'cannot make the zip'
  done
  versions_install 1.0.0 '' --kind zip --strip 1 --program bin/demo
  assert_eq demo-1.0.0 "$("$vs_store/demo/current/bin/demo")" "a zip installs, without the folder at its top ($(cat "$UG_TMPDIR/err"))"
  versions_install 2.0.0 '' --kind zip --strip 1 --program bin/demo
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'an archive with more than one thing at its top is refused'
  assert_eq demo-1.0.0 "$("$vs_store/demo/current/bin/demo")" '1.0.0 stays in use'
}

t_12_60() {
  versions_setup
  mkdir "$UG_TMPDIR/tree"
  cp "$UG_TMPDIR/1.0.0" "$UG_TMPDIR/tree/demo"
  chmod 755 "$UG_TMPDIR/tree/demo"
  ln "$UG_TMPDIR/tree/demo" "$UG_TMPDIR/tree/second"
  COPYFILE_DISABLE=1 tar -cf "$UG_TMPDIR/1.0.0" -C "$UG_TMPDIR/tree" .
  versions_install 1.0.0 '' --kind tar
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'an archive with a hard link is refused'
}

t_12_61() {
  versions_setup
  mkdir "$UG_TMPDIR/tree"
  ln -s nowhere "$UG_TMPDIR/tree/"$'a\033]0;evil\a'
  COPYFILE_DISABLE=1 tar -cf "$UG_TMPDIR/1.0.0" -C "$UG_TMPDIR/tree" .
  versions_install 1.0.0 '' --kind tar
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'a name with a control character is refused'
  assert_eq no "$(grep -q $'\033' "$UG_TMPDIR/err" && echo yes || echo no)" 'the message does not carry the character to the terminal'
}

t_12_56() {
  versions_setup
  mkdir "$UG_TMPDIR/tree"
  (cd "$UG_TMPDIR/tree" && seq 1 5001 | xargs touch)
  COPYFILE_DISABLE=1 tar -cf "$UG_TMPDIR/1.0.0" -C "$UG_TMPDIR/tree" .
  versions_install 1.0.0 '' --kind tar
  assert_eq "$ug_exit_unsafe" "$vs_rc" 'an archive with too many files is refused'
  assert_contains 'lists more than 5000 entries' "$(cat "$UG_TMPDIR/err")" 'it is refused before it is unpacked'
  assert_contains '"reason":"the archive lists more than' "$(cat "$vs_store/install.log")" 'the log has the reason'
}

t_12_55() {
  versions_setup
  mkdir -p "$vs_store/.stage.old/x" "$vs_store/demo/.new-1.0.0-1"
  ln -s nowhere "$vs_store/demo/.current.1"
  versions_install 1.0.0
  assert_eq demo-1.0.0 "$(versions_in_use)" 'an install works after a crash'
  assert_eq '' "$(find "$vs_store" -name '.stage.*' -o -name '.new-*' -o -name '.current.*')" 'what the crash left is gone'
}
