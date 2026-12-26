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
  out=$(PATH=$stubs:/usr/bin:/bin "$UG_REPO_ROOT/host/bin/ug-install-tool" \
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
  PATH=$stubs:/usr/bin:/bin "$UG_REPO_ROOT/host/bin/ug-install-tool" \
    --name demo --version 1.0.0 --url https://example.invalid/demo \
    --sha256 "$bad_sha" --store "$store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 77 "$rc" 'sha256 mismatch is refused with exit 77'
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
  assert_eq 78 "$rc" 'version latest is refused with exit 78'
  rc=0
  "$UG_REPO_ROOT/host/bin/ug-install-tool" \
    --name demo --version 1.0.0 --url http://example.invalid/demo \
    --sha256 "$(printf 'a%.0s' {1..64})" --store "$store" --stage-user none 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 77 "$rc" 'plain http URL is refused with exit 77'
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
  PATH=$stubs:/usr/bin:/bin "$UG_REPO_ROOT/host/bin/ug-install-tool" \
    --name demo --version 1.0.0 --url https://example.invalid/demo \
    --sha256 "$(printf 'a%.0s' {1..64})" --store "$store" --stage-user "$1" 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq 77 "$rc" "root refuses staging user $1 with exit 77 ($(cat "$UG_TMPDIR/err"))"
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
