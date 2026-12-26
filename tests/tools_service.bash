# shellcheck shell=bash

TS_C1=1111111111111111111111111111111111111111
TS_C2=2222222222222222222222222222222222222222
TS_C3=3333333333333333333333333333333333333333

ts_setup() {
  ug_mktemp_dir
  TS=$UG_TMPDIR
  TS_NOW=1000000
  mkdir -p "$TS/tree" "$TS/tools" "$TS/wish" || fail 'cannot make the service fixture'
  cp -R "$UG_REPO_ROOT/host" "$TS/tree/host" || fail 'cannot copy host/ for the service'
  chmod u+w "$TS/tree/host/bin/ug-install-tool" 2>/dev/null || true
  cat >"$TS/tree/host/bin/ug-install-tool" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>"$TS/calls"
name=
while [ \$# -gt 0 ]; do
  case \$1 in
    --name) name=\$2; shift 2 ;;
    *) shift 2 ;;
  esac
done
if [ -f "$TS/tools/result.json" ]; then
  cp "$TS/tools/result.json" "$TS/result-at-\$name" 2>/dev/null || true
fi
code=0
text=
if [ -f "$TS/reply.\$name" ]; then
  IFS= read -r code <"$TS/reply.\$name"
  text=\$(sed -n 2p "$TS/reply.\$name")
  [ -z "\$text" ] || printf '%s\n' "\$text" >&2
fi
exit "\$code"
EOF
  chmod 755 "$TS/tree/host/bin/ug-install-tool" || fail 'cannot make the fake installer executable'
  : >"$TS/calls"
}

ts_tool() { # name version [extra JSON after the closing quote of test_seconds]
  local name=$1 version=$2 extra=${3:-} zeros=0000000000000000000000000000000000000000000000000000000000000000
  printf '{"name":"%s","version":"%s","kind":"bin","url":"https://example.invalid/%s","sha256":"%s","program":"%s","strip":0,"test":["--version"],"test_seconds":15%s}' \
    "$name" "$version" "$name" "$zeros" "$name" "$extra"
}

ts_write_wish() { # commit [tools JSON]
  local commit=$1 tools=${2:-}
  [[ -n $tools ]] || tools="[$(ts_tool demo 1.0.0)]"
  printf '{"format":1,"commit":"%s","tools":%s}\n' "$commit" "$tools" >"$TS/wish/tools.json" ||
    fail 'cannot write the wish'
  chmod 644 "$TS/wish/tools.json"
}

ts_run() {
  ts_rc=0
  "$TS/tree/host/agent/agent-tools" --wish-dir "$TS/wish" --tools-dir "$TS/tools" \
    --stage-user none --now "$TS_NOW" >"$TS/out" 2>"$TS/err" || ts_rc=$?
  ts_out=$(cat "$TS/out")
  ts_err=$(cat "$TS/err")
}

ts_jq() { /usr/bin/jq -r "$1" "$TS/tools/result.json" 2>/dev/null; }

ts_calls() {
  if [[ -f $TS/calls ]]; then
    wc -l <"$TS/calls" | tr -d ' '
  else
    printf '0\n'
  fi
}

ts_reply() { # name exit [text]
  printf '%s\n' "$2" >"$TS/reply.$1"
  [[ $# -lt 3 ]] || printf '%s\n' "$3" >>"$TS/reply.$1"
}

t_35_1() {
  ts_setup
  local rc=0
  ts_write_wish "$TS_C1"
  "$TS/tree/host/agent/agent-tools" --wish-dir "$TS/wish" --tools-dir "$TS/tools" --now "$TS_NOW" \
    >/dev/null 2>&1 || rc=$?
  assert_eq "$ug_exit_refused" "$rc" 'a normal user must pass --stage-user none'
  ts_run
  assert_eq 0 "$ts_rc" "a good wish is accepted ($ts_err)"
  assert_eq 1 "$(ts_jq '.format')" 'the result has format 1'
  assert_eq "$TS_C1" "$(ts_jq '.commit')" 'the result has the wish commit'
  assert_eq done "$(ts_jq '.state')" 'the result is done'
  assert_eq 1 "$(ts_jq '.tools | length')" 'the result has one tool'
  assert_eq 'demo 1.0.0 0' "$(ts_jq '[.tools[0].name, .tools[0].version, .tools[0].exit] | join(" ")')" \
    'the result names demo 1.0.0 with exit 0'
  assert_eq '' "$(ts_jq '.tools[0].text')" 'a successful tool has empty text'
  assert_eq 644 "$(ug_mode "$TS/tools/result.json")" 'result.json is mode 644'
  assert_eq 1 "$(ts_calls)" 'ug-install-tool ran once'
  local args
  args=$(sed -n 1p "$TS/calls")
  assert_contains "--store $TS/tools" "$args" 'the installer gets --store tools_dir'
  assert_contains '--stage-user none' "$args" 'the installer gets the stage user'
  assert_contains '--test --version' "$args" 'the test words are passed on'

  ts_write_wish "$TS_C2" '[]'
  ts_run
  assert_eq 0 "$ts_rc" "an empty tool list is accepted ($ts_err)"
  assert_eq done "$(ts_jq '.state')" 'an empty wish is done'
  assert_eq 0 "$(ts_jq '.tools | length')" 'an empty wish has no tools in the result'
  assert_eq 1 "$(ts_calls)" 'an empty wish starts no installer'
}

t_35_2() {
  ts_setup
  ts_write_wish "$TS_C1"
  mv "$TS/wish/tools.json" "$TS/real.json"
  ln -s "$TS/real.json" "$TS/wish/tools.json" || fail 'cannot make the wish link'
  ts_run
  assert_eq 0 "$ts_rc" "a link wish is handled without a crash ($ts_err)"
  assert_eq refused "$(ts_jq '.state')" 'a wish that is a link is refused'
  assert_eq 0 "$(ts_jq '.tools | length')" 'a refused wish has no tools in the result'
  assert_contains link "$(ts_jq '.text')" 'the refusal names the link'
  assert_eq 0 "$(ts_calls)" 'a link wish starts no installer'
}

t_35_3() {
  ts_setup
  ts_write_wish "$TS_C1"
  dd if=/dev/zero bs=1024 count=300 2>/dev/null | tr '\000' ' ' >>"$TS/wish/tools.json" ||
    fail 'cannot make the wish large'
  (( $(wc -c <"$TS/wish/tools.json") > 262144 )) || fail 'the wish is not larger than 256 KB'
  ts_run
  assert_eq 0 "$ts_rc" "a large wish is handled without a crash ($ts_err)"
  assert_eq refused "$(ts_jq '.state')" 'a wish larger than 256 KB is refused'
  assert_eq 0 "$(ts_jq '.tools | length')" 'a large wish has no tools in the result'
  assert_contains '256 KB' "$(ts_jq '.text')" 'the refusal names the size limit'
  assert_eq 0 "$(ts_calls)" 'a large wish starts no installer'
}

t_35_4() {
  ts_setup
  printf '{"format":1,"commit":"%s","tools":[' "$TS_C1" >"$TS/wish/tools.json" || fail 'cannot write broken JSON'
  ts_run
  assert_eq 0 "$ts_rc" "broken JSON is handled without a crash ($ts_err)"
  assert_eq refused "$(ts_jq '.state')" 'broken JSON is refused'
  assert_eq 0 "$(ts_jq '.tools | length')" 'a broken wish has no tools in the result'
  assert_contains 'not valid JSON' "$(ts_jq '.text')" 'the refusal names the JSON problem'
  assert_eq 0 "$(ts_calls)" 'broken JSON starts no installer'
}

t_35_5() {
  ts_setup
  printf '{"format":2,"commit":"%s","tools":[]}\n' "$TS_C1" >"$TS/wish/tools.json" || fail 'cannot write format 2'
  ts_run
  assert_eq 0 "$ts_rc" "format 2 is handled without a crash ($ts_err)"
  assert_eq refused "$(ts_jq '.state')" 'format 2 is refused'
  assert_eq "$TS_C1" "$(ts_jq '.commit')" 'a refused wish keeps the commit it named'
  assert_contains format "$(ts_jq '.text')" 'the refusal names the format'
  assert_eq 0 "$(ts_calls)" 'format 2 starts no installer'
}

t_35_6() {
  ts_setup
  printf '{"format":1,"commit":"%s","tools":[],"extra":1}\n' "$TS_C1" >"$TS/wish/tools.json" ||
    fail 'cannot write the top-level unknown field'
  ts_run
  assert_eq 0 "$ts_rc" "an unknown top-level field is handled without a crash ($ts_err)"
  assert_eq refused "$(ts_jq '.state')" 'an unknown top-level field is refused'
  assert_contains 'unknown field extra' "$(ts_jq '.text')" 'the refusal names the unknown top-level field'
  assert_eq 0 "$(ts_calls)" 'an unknown top-level field starts no installer'

  printf '{"format":1,"commit":"%s","tools":[{"name":"demo","version":"1.0.0","kind":"bin","url":"https://example.invalid/demo","sha256":"%s","program":"demo","strip":0,"test":["--version"],"test_seconds":15,"extra":1}]}\n' \
    "$TS_C1" "$(printf '0%.0s' {1..64})" >"$TS/wish/tools.json" || fail 'cannot write the tool unknown field'
  ts_run
  assert_eq refused "$(ts_jq '.state')" 'an unknown tool field is refused'
  assert_contains 'unknown field extra' "$(ts_jq '.text')" 'the refusal names the unknown tool field'
  assert_eq 0 "$(ts_calls)" 'an unknown tool field starts no installer'
}

ts_bad_value() { # description, jq filter over the base wish
  local what=$1 filter=$2
  /usr/bin/jq -c "$filter" "$TS/base.json" >"$TS/wish/tools.json" || fail "cannot build the wish for $what"
  ts_run
  assert_eq 0 "$ts_rc" "$what: exit 0"
  assert_eq refused "$(ts_jq '.state')" "$what: refused"
  assert_eq 0 "$(ts_jq '.tools | length')" "$what: tools empty"
  [[ -n $(ts_jq '.text') ]] || fail "$what: the refusal has no text"
}

t_35_7() {
  ts_setup
  ts_write_wish "$TS_C1"
  cp "$TS/wish/tools.json" "$TS/base.json"
  ts_bad_value 'bad tool name' '.tools[0].name = "Bad"'
  ts_bad_value 'bad tool version latest' '.tools[0].version = "latest"'
  ts_bad_value 'bad tool version current' '.tools[0].version = "current"'
  ts_bad_value 'bad tool version pattern' '.tools[0].version = "bad version"'
  ts_bad_value 'bad tool kind' '.tools[0].kind = "rar"'
  ts_bad_value 'http url' '.tools[0].url = "http://example.invalid/demo"'
  ts_bad_value 'url with space' '.tools[0].url = "https://example.invalid/a b"'
  ts_bad_value 'url too long' '.tools[0].url = ("https://example.invalid/" + ("x" * 2000))'
  ts_bad_value 'upper case sha256' '.tools[0].sha256 = ("A" * 64)'
  ts_bad_value 'short sha256' '.tools[0].sha256 = "abcd"'
  ts_bad_value 'absolute program' '.tools[0].program = "/bin/demo"'
  ts_bad_value 'dot dot program' '.tools[0].program = "bin/../demo"'
  ts_bad_value 'strip two' '.tools[0].strip = 2'
  ts_bad_value 'strip one with bin' '.tools[0].strip = 1'
  ts_bad_value 'empty test' '.tools[0].test = []'
  ts_bad_value 'too many test words' '.tools[0].test = [range(21) | "a"]'
  ts_bad_value 'empty test word' '.tools[0].test = [""]'
  ts_bad_value 'test word control' '.tools[0].test = ["a\u0001b"]'
  ts_bad_value 'test word too long' '.tools[0].test = [("x" * 201)]'
  ts_bad_value 'test seconds zero' '.tools[0].test_seconds = 0'
  ts_bad_value 'test seconds over 120' '.tools[0].test_seconds = 121'
  ts_bad_value 'test seconds float' '.tools[0].test_seconds = 15.5'
  ts_bad_value 'test seconds string' '.tools[0].test_seconds = "15"'
  ts_bad_value 'strip string' '.tools[0].strip = "0"'
  ts_bad_value 'test not a list' '.tools[0].test = "--version"'
  ts_bad_value 'tools not a list' '.tools = {}'
  ts_bad_value 'tool not an object' '.tools = [1]'
  ts_bad_value 'duplicate tool name' '.tools += [.tools[0]]'
  ts_bad_value 'missing tool field' '.tools[0] |= del(.url)'
  ts_bad_value 'bad commit' '.commit = "xyz"'
  ts_bad_value 'format string' '.format = "1"'
  ts_bad_value 'more than 100 tools' '.tools = [range(101) as $i | {name: ("t" + ($i | tostring)), version: "1.0.0", kind: "bin", url: "https://example.invalid/x", sha256: ("0" * 64), program: "x", strip: 0, test: ["--version"], test_seconds: 15}]'
  assert_eq 0 "$(ts_calls)" 'no wrong value starts the installer'
}

t_35_8() {
  ts_setup
  ts_write_wish "$TS_C1" "[$(ts_tool good 1.0.0),$(ts_tool bad 1.0.0)]"
  local long
  long=$(printf '%350s' '' | tr ' ' x)
  ts_reply bad 1 "bad	$long"
  ts_run
  assert_eq 0 "$ts_rc" "a wish with one bad tool finishes ($ts_err)"
  assert_eq done "$(ts_jq '.state')" 'the wish is done after both tools had their turn'
  assert_eq 2 "$(ts_jq '.tools | length')" 'both tools are in the result'
  assert_eq 'good 0' "$(ts_jq '[.tools[0].name, .tools[0].exit] | join(" ")')" 'the good tool succeeded'
  assert_eq 'bad 1' "$(ts_jq '[.tools[1].name, .tools[1].exit] | join(" ")')" 'the bad tool failed'
  local text len
  text=$(ts_jq '.tools[1].text')
  len=${#text}
  assert_eq 300 "$len" 'the failure text is cut at 300 characters'
  [[ $text == bad* ]] || fail "the failure text keeps its printable start, got [$text]"
  [[ $text != *$'\t'* ]] || fail 'the failure text has no tab'
  assert_eq 2 "$(ts_calls)" 'both tools were started'
  assert_contains '--name good' "$(sed -n 1p "$TS/calls")" 'the first tool ran first'
  assert_contains '--name bad' "$(sed -n 2p "$TS/calls")" 'the second tool ran after the first failed'
}

t_35_9() {
  ts_setup
  ts_write_wish "$TS_C1"
  ts_run
  assert_eq 1 "$(ts_calls)" 'the first look starts the tool once'
  local before after
  before=$(ls -i "$TS/tools/result.json" | awk '{ print $1 }')
  ts_run
  assert_eq 0 "$ts_rc" "the second look succeeds ($ts_err)"
  assert_eq 1 "$(ts_calls)" 'the same wish twice starts nothing again'
  after=$(ls -i "$TS/tools/result.json" | awk '{ print $1 }')
  assert_eq "$before" "$after" 'the same wish twice leaves the result in place'
  assert_eq done "$(ts_jq '.state')" 'the result stays done'
}

t_35_10() {
  ts_setup
  ts_write_wish "$TS_C1"
  ts_reply demo 69
  TS_NOW=1000000
  ts_run
  assert_eq 1 "$(ts_calls)" 'exit 69 starts the tool once'
  assert_eq 69 "$(ts_jq '.tools[0].exit')" 'exit 69 is recorded'
  TS_NOW=1000299
  ts_run
  assert_eq 1 "$(ts_calls)" 'exit 69 is not retried before five minutes'
  TS_NOW=1000300
  ts_run
  assert_eq 2 "$(ts_calls)" 'exit 69 is retried after five minutes'
  ts_reply demo 0
  TS_NOW=1000600
  ts_run
  assert_eq 3 "$(ts_calls)" 'the retry starts the tool again'
  assert_eq 0 "$(ts_jq '.tools[0].exit')" 'the successful retry replaces exit 69'
  assert_eq done "$(ts_jq '.state')" 'the result is done after the retry'
}

t_35_11() {
  ts_setup
  ts_write_wish "$TS_C1"
  ts_reply demo 75
  TS_NOW=1000000
  ts_run
  assert_eq 1 "$(ts_calls)" 'exit 75 starts the tool once'
  assert_eq 75 "$(ts_jq '.tools[0].exit')" 'exit 75 is recorded'
  TS_NOW=1000001
  ts_run
  assert_eq 2 "$(ts_calls)" 'exit 75 is retried on the next look'
  ts_reply demo 0
  TS_NOW=1000002
  ts_run
  assert_eq 3 "$(ts_calls)" 'the next retry starts the tool again'
  assert_eq 0 "$(ts_jq '.tools[0].exit')" 'the successful retry replaces exit 75'
}

t_35_12() {
  ts_setup
  ts_write_wish "$TS_C1"
  ts_reply demo 1 'a real failure'
  TS_NOW=1000000
  ts_run
  assert_eq 1 "$(ts_calls)" 'a failed tool starts once'
  assert_eq '1 a real failure' "$(ts_jq '[.tools[0].exit, .tools[0].text] | join(" ")')" \
    'the result has the failure exit and last line'
  TS_NOW=2000000
  ts_run
  assert_eq 1 "$(ts_calls)" 'any other failure waits for another wish'
  ts_write_wish "$TS_C2"
  TS_NOW=2000001
  ts_run
  assert_eq 2 "$(ts_calls)" 'another wish tries the tool again'
  assert_eq "$TS_C2" "$(ts_jq '.commit')" 'the new wish commit is in the result'
}

t_35_13() {
  ts_setup
  ts_write_wish "$TS_C1" "[$(ts_tool one 1.0.0),$(ts_tool two 1.0.0)]"
  ts_run
  assert_eq 0 "$ts_rc" "the two-tool wish finishes ($ts_err)"
  assert_eq done "$(ts_jq '.state')" 'the final result is done'
  assert_eq 2 "$(ts_jq '.tools | length')" 'the final result has both tools'
  [[ -f $TS/result-at-two ]] || fail 'the second tool did not see a result written after the first'
  assert_eq working "$(/usr/bin/jq -r '.state' "$TS/result-at-two")" 'the result after the first tool is working'
  assert_eq 1 "$(/usr/bin/jq -r '.tools | length' "$TS/result-at-two")" 'the result after the first tool has one tool'
  assert_eq one "$(/usr/bin/jq -r '.tools[0].name' "$TS/result-at-two")" 'the result after the first tool names it'
  assert_eq 644 "$(ug_mode "$TS/tools/result.json")" 'the result stays mode 644'
  local f
  for f in "$TS/tools"/.result.json.tmp.* "$TS/tools"/.agent-tools.json.tmp.* "$TS/tools"/.wish.* "$TS/tools"/.err.*; do
    [[ ! -e $f ]] || fail "a temp file was left behind: $f"
  done
}

t_35_15() {
  ts_setup
  ts_write_wish "$TS_C1" "[$(ts_tool result.json 1.0.0)]"
  ts_run
  assert_eq 0 "$ts_rc" "the reserved name is refused without a crash ($ts_err)"
  assert_eq refused "$(ts_jq '.state')" 'a tool named result.json is refused'
  assert_eq 0 "$(ts_jq '.tools | length')" 'a refused wish has no tools in the result'
  assert_contains result.json "$(ts_jq '.text')" 'the refusal names the reserved tool name'
  assert_eq 0 "$(ts_calls)" 'a reserved tool name starts no installer'
}

t_35_16() {
  ug_mktemp_dir
  local store=$UG_TMPDIR/store stubs=$UG_TMPDIR/stubs rc=0 zeros
  zeros=$(printf '0%.0s' {1..64})
  mkdir -p "$store" "$stubs" || fail 'cannot make the Installer fixture'
  cat >"$stubs/curl" <<'EOF'
#!/bin/sh
exit 1
EOF
  cat >"$stubs/timeout" <<'EOF'
#!/bin/sh
exit 0
EOF
  chmod 755 "$stubs/curl" "$stubs/timeout" || fail 'cannot make the installer stubs executable'
  "$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$stubs:/usr/bin:/bin" \
    --name result.json --version 1.0.0 --url https://example.invalid/result.json \
    --sha256 "$zeros" --store "$store" --stage-user none --test --version \
    >/dev/null 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_settings" "$rc" "ug-install-tool refuses the reserved name ($(cat "$UG_TMPDIR/err"))"
  [[ ! -e $store/result.json ]] || fail 'ug-install-tool made a tool folder named result.json'
  printf 'keep me\n' >"$store/other" || fail 'cannot make the existing store file'
  rc=0
  "$UG_REPO_ROOT/host/bin/ug-install-tool" --tools "$stubs:/usr/bin:/bin" \
    --name other --version 1.0.0 --url https://example.invalid/other \
    --sha256 "$zeros" --store "$store" --stage-user none --test --version \
    >/dev/null 2>"$UG_TMPDIR/err" || rc=$?
  assert_eq "$ug_exit_unsafe" "$rc" "ug-install-tool refuses an existing file in the store ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'keep me' "$(cat "$store/other")" 'the existing store file is unchanged'
  [[ ! -d $store/other ]] || fail 'ug-install-tool turned the store file into a tool folder'
}

t_35_14() {
  ug_mktemp_dir
  local root=$UG_TMPDIR/root tools=$UG_TMPDIR/tools out
  mkdir -p "$root/code/bin" "$tools/gh/current/bin" "$UG_TMPDIR/bin" || fail 'cannot make the gh fixture'
  cat >"$root/code/bin/gh-app-token" <<'EOF'
#!/bin/sh
printf 'token-abc\n'
EOF
  cat >"$UG_TMPDIR/bin/gh-fallback" <<'EOF'
#!/bin/sh
printf 'fallback token=%s args=%s\n' "$GH_TOKEN" "$*"
EOF
  cat >"$tools/gh/current/bin/gh" <<'EOF'
#!/bin/sh
printf 'stable token=%s args=%s\n' "$GH_TOKEN" "$*"
EOF
  chmod 755 "$root/code/bin/gh-app-token" "$UG_TMPDIR/bin/gh-fallback" "$tools/gh/current/bin/gh" ||
    fail 'cannot make the gh programs executable'
  render "$UG_REPO_ROOT/host/agent/gh" "$root/code/bin/gh" ROOT="$root" TOOLS_DIR="$tools" GH="$UG_TMPDIR/bin/gh-fallback"
  chmod 755 "$root/code/bin/gh" || fail 'cannot make the gh wrapper executable'
  rm -f "$tools/gh/current/bin/gh"
  out=$("$root/code/bin/gh" api x 2>"$UG_TMPDIR/err") || fail "the gh wrapper falls back ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'fallback token=token-abc args=api x' "$out" 'without a stable path gh uses the VERSIONS path'
  cat >"$tools/gh/current/bin/gh" <<'EOF'
#!/bin/sh
printf 'stable token=%s args=%s\n' "$GH_TOKEN" "$*"
EOF
  chmod 755 "$tools/gh/current/bin/gh" || fail 'cannot make the stable gh executable'
  out=$("$root/code/bin/gh" api y 2>"$UG_TMPDIR/err") || fail "the gh wrapper takes the stable path ($(cat "$UG_TMPDIR/err"))"
  assert_eq 'stable token=token-abc args=api y' "$out" 'with a stable path gh uses it and keeps the token'
}
