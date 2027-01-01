# shellcheck shell=bash

in47_daemon_fixture() {
  ug_mktemp_dir
  IN47_T=$UG_TMPDIR
  IN47_ROOT=$(cd "$IN47_T" && pwd -P)/root
  IN47_WISH=$IN47_ROOT/wish
  IN47_TOOLS=$IN47_ROOT/tools
  IN47_OWNER=$IN47_ROOT/owner
  IN47_BIN=$IN47_ROOT/bin
  IN47_CALLS=$IN47_T/calls
  IN47_FAKEENV=$IN47_T/fake-env
  IN47_ME=$(id -un)
  IN47_NOW=1000000
  mkdir -p "$IN47_OWNER" "$IN47_WISH" "$IN47_TOOLS" "$IN47_BIN" || fail 'cannot make daemon fixture'
  chmod 755 "$IN47_ROOT" "$IN47_WISH" "$IN47_TOOLS" "$IN47_BIN"
  chmod 700 "$IN47_OWNER"
  : >"$IN47_CALLS"
  : >"$IN47_FAKEENV"
  in47_fake_installer
}

in47_fake_installer() {
  cat >"$IN47_ROOT/bin/ug-install-tool" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$IN47_CALLS'
printf 'PATH=%s\nHOME=%s\n' "\$PATH" "\$HOME" >'$IN47_FAKEENV'
name=
while [ \$# -gt 0 ]; do
  case \$1 in
    --name) name=\$2; shift 2 ;;
    --stage-only) shift ;;
    *) shift 2 ;;
  esac
done
if [ -f '$IN47_TOOLS/result.json' ]; then
  cp '$IN47_TOOLS/result.json' '$IN47_T/result-at-'"\$name" 2>/dev/null || true
fi
code=0
if [ -f '$IN47_T/detail.'\$name ]; then
  cat '$IN47_T/detail.'\$name >&2
fi
if [ -f '$IN47_T/reply.'\$name ]; then
  IFS= read -r code <'$IN47_T/reply.'\$name
  text=\$(sed -n 2p '$IN47_T/reply.'\$name)
  [ -z "\$text" ] || printf '%s\n' "\$text" >&2
fi
exit "\$code"
EOF
  chmod 755 "$IN47_ROOT/bin/ug-install-tool" || fail 'cannot make fake installer executable'
}

in47_tool() {
  local name=$1 version=$2 extra=${3:-}
  local zeros=0000000000000000000000000000000000000000000000000000000000000000
  printf '{"name":"%s","version":"%s","kind":"bin","url":"https://example.invalid/%s","sha256":"%s","program":"%s","strip":0,"test":["--version"],"test_seconds":15%s}' \
    "$name" "$version" "$name" "$zeros" "$name" "$extra"
}

in47_write_wish() {
  local commit=$1 tools=${2:-}
  [[ -n $tools ]] || tools="[$(in47_tool demo 1.0.0)]"
  printf '{"format":1,"commit":"%s","tools":%s}\n' "$commit" "$tools" >"$IN47_WISH/tools.json" ||
    fail 'cannot write wish'
  chmod 644 "$IN47_WISH/tools.json"
}

in47_tools_run() {
  in47_rc=0
  "$UG_REPO_ROOT/core/bin/ug-tools" --root "$IN47_ROOT" --stage-user none --now "$IN47_NOW" \
    >"$IN47_T/out" 2>"$IN47_T/err" || in47_rc=$?
  in47_out=$(<"$IN47_T/out")
  in47_err=$(<"$IN47_T/err")
}

in47_tools_raw() {
  in47_rc=0
  "$UG_REPO_ROOT/core/bin/ug-tools" "$@" >"$IN47_T/out" 2>"$IN47_T/err" || in47_rc=$?
  in47_out=$(<"$IN47_T/out")
  in47_err=$(<"$IN47_T/err")
}

in47_status_record() {
  IN47_STATUS_OUT=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$IN47_STATUS_CONFIG" "$IN47_STATUS_DATA" "$IN47_STATUS_PUB" <<'RUBY'
require 'json'
core, cfg_path, data, pub = ARGV
require File.join(core, 'lib', 'messages')
cfg = UG.config(cfg_path)
status = UG::Messages.new(cfg, data, pub).record(commit: nil, result: nil, error: nil)
puts JSON.generate(status)
RUBY
  ) || fail 'messages record failed'
  printf '%s' "$IN47_STATUS_OUT" >"$IN47_STATUS_JSON" || fail 'cannot write status json'
}
in47_result() { /usr/bin/jq -r "$1" "$IN47_TOOLS/result.json" 2>/dev/null; }

in47_calls() {
  if [[ -f $IN47_CALLS ]]; then wc -l <"$IN47_CALLS" | tr -d ' '; else printf '0'; fi
}

in47_inode() { ls -i "$1" | awk '{ print $1 }'; }

in47_link_mode() {
  /usr/bin/ruby -e 'begin; print((File.lstat(ARGV[0]).mode & 0o777).to_s(8)); rescue SystemCallError; end' "$1"
}

in47_adapt_wrapper() {
  local src=$1 dst=$2 uid=$3
  cp "$src" "$dst" || fail 'cannot copy wrapper'
  /usr/bin/ruby -e '
    f = ARGV[0]
    t = File.read(f)
    t = t.gsub("EUID == 0", "1 == 1")
    t = t.sub("expected_uid=0", "expected_uid=#{ARGV[1]}")
    t = t.sub(/^  w_check_ancestors .*$/, "  :")
    abort "wrapper not adapted" unless t.include?("1 == 1") && t.include?("expected_uid=#{ARGV[1]}")
    File.write(f, t)
  ' "$dst" "$uid" || fail 'cannot adapt wrapper'
  chmod 755 "$dst" || fail 'cannot make wrapper executable'
}

in47_reply() {
  printf '%s\n' "$2" >"$IN47_T/reply.$1"
  [[ $# -lt 3 ]] || printf '%s\n' "$3" >>"$IN47_T/reply.$1"
}

in47_installer_fixture() {
  ug_mktemp_dir
  IN47_FS=$(cd "$UG_TMPDIR" && pwd -P)
  IN47_CORE=$IN47_FS/opt/ug
  IN47_STORE=$IN47_CORE/tools
  IN47_STUBS=$IN47_FS/stubs
  IN47_PAY=$IN47_FS/payload
  IN47_ME=$(id -un)
  IN47_ROOT_ID=0
  IN47_OWNER_NAME=$IN47_ME
  mkdir -p "$IN47_CORE" "$IN47_STORE" "$IN47_STUBS" "$IN47_PAY" || fail 'cannot make installer fixture'
  chmod 755 "$IN47_FS" "$IN47_FS/opt" "$IN47_CORE" "$IN47_STORE" "$IN47_STUBS" "$IN47_PAY"
  cp -R "$UG_REPO_ROOT/core/bin" "$IN47_CORE/bin" || fail 'cannot copy core bin'
  cp -R "$UG_REPO_ROOT/core/lib" "$IN47_CORE/lib" || fail 'cannot copy core lib'
  chmod 755 "$IN47_CORE/bin/ug-install-tool" "$IN47_CORE/bin/ug-tools"
  in47_stubs
}

in47_stubs() {
  cat >"$IN47_STUBS/chown" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$IN47_FS/chown.log'
exit 0
EOF
  cat >"$IN47_STUBS/sudo" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$IN47_FS/sudo.log'
shift 4
if [ "\$1" = /bin/kill ]; then exit 0; fi
exec "\$@"
EOF
  cat >"$IN47_STUBS/sandbox-exec" <<EOF
#!/bin/sh
printf 'sandbox-exec %s\n' "\$*" >>'$IN47_FS/net.log'
if [ -x /usr/bin/sandbox-exec ] && [ "\$0" != /usr/bin/sandbox-exec ]; then
  exec /usr/bin/sandbox-exec "\$@"
fi
if [ "\$1" = -p ]; then shift 2; fi
exec "\$@"
EOF
  cat >"$IN47_STUBS/unshare" <<EOF
#!/bin/sh
printf 'unshare %s\n' "\$*" >>'$IN47_FS/net.log'
if [ -x /usr/bin/unshare ] && [ "\$0" != /usr/bin/unshare ]; then
  exec /usr/bin/unshare "\$@"
fi
if [ "\$1" = -n ] && [ "\$2" = -- ]; then shift 2; elif [ "\$1" = -n ]; then shift; fi
exec "\$@"
EOF
  cat >"$IN47_STUBS/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >>'$IN47_FS/curl.log'
out=
while [ \$# -gt 0 ]; do
  case \$1 in
    -o) out=\$2; shift 2 ;;
    -w|--proto|--connect-timeout|--max-time|--max-filesize) shift 2 ;;
    *) shift ;;
  esac
done
mode=ok
if [ -f '$IN47_FS/curl.mode' ]; then read mode <'$IN47_FS/curl.mode'; fi
case \$mode in
  404) printf '404'; exit 22 ;;
  fail) exit 22 ;;
  unreachable) exit 7 ;;
esac
if [ ! -f '$IN47_PAY/file' ] || [ -z "\$out" ]; then exit 1; fi
cp '$IN47_PAY/file' "\$out" || exit 1
printf '200'
exit 0
EOF
  mkdir -p "$IN47_STUBS/rootbin" || fail 'cannot make rootbin'
  cat >"$IN47_STUBS/rootbin/id" <<EOF
#!/bin/sh
case "\$*" in
  "-u") printf '0\n' ;;
  "-u _ugstage") if [ -f '$IN47_FS/no-stage' ]; then exit 1; fi; printf '900\n' ;;
  *) printf '0\n' ;;
esac
EOF
  chmod 755 "$IN47_STUBS/chown" "$IN47_STUBS/sudo" \
    "$IN47_STUBS/curl" "$IN47_STUBS/sandbox-exec" "$IN47_STUBS/unshare" \
    "$IN47_STUBS/rootbin/id" || fail 'cannot make installer stubs executable'
  : >"$IN47_FS/chown.log"
  : >"$IN47_FS/sudo.log"
  printf '0 1 0 /sbin/launchd\n' >"$IN47_FS/processes"
  : >"$IN47_FS/curl.log"
  : >"$IN47_FS/net.log"
}

in47_install() {
  local rc=0 p owner
  p=$IN47_STUBS
  if [[ ${IN47_ROOT_ID:-0} == 1 ]]; then p="$IN47_STUBS/rootbin:$IN47_STUBS"; fi
  owner=${IN47_OWNER_NAME:-$IN47_ME}
  (
    PATH="$p:/usr/bin:/bin:/usr/sbin:/sbin"
    export PATH
    ug_root_prefix=$IN47_FS
    ug_trusted_owner=$owner
    # shellcheck disable=SC1091
    source "$IN47_CORE/lib/install-tool.bash" || exit 70
    ug_stage_ps() { /bin/cat "$IN47_FS/processes"; }
    ug_stage_domain() {
      case $1 in
        900) printf 'services = {\n  413 - com.apple.fixture\n}\n' ;;
        900/com.apple.fixture) printf '\tpath = /System/Library/LaunchAgents/fixture.plist\n\tpid = 413\n' ;;
        *) return 1 ;;
      esac
    }
    ug_install_main "$@"
  ) >"$IN47_FS/out" 2>"$IN47_FS/err" || rc=$?
  IN47_RC=$rc
  IN47_OUT=$(<"$IN47_FS/out")
  IN47_ERR=$(<"$IN47_FS/err")
}

in47_do_install() {
  local version=$1 sha=$2 url=${3:-https://example.invalid/demo} kind=${4:-bin} program=${5:-demo}
  local stage=${6:-none} seconds=${7:-15} strip=${8:-0}
  in47_install --name demo --version "$version" --kind "$kind" --url "$url" --sha256 "$sha" \
    --program "$program" --strip "$strip" --test-seconds "$seconds" --store "$IN47_STORE" \
    --stage-user "$stage" --test --version
}

in47_cleanup_fixture() {
  [[ -n ${IN47_FS:-} && -d $IN47_FS ]] || return 0
  find -P "$IN47_FS" -type d -exec chmod u+w {} + 2>/dev/null || true
}

in47_reset_payload() {
  rm -rf "$IN47_PAY/src" "$IN47_PAY/file"
  mkdir -p "$IN47_PAY/src" || fail 'cannot reset payload'
}

in47_tool_script() {
  local path=$1 version=$2 behavior=${3:-ok}
  mkdir -p "$(dirname "$path")" || fail 'cannot make tool folder'
  case $behavior in
    ok)
      cat >"$path" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then printf 'demo $version\n'; else printf 'ran %s\n' "\$*"; fi
EOF
      ;;
    fail)
      cat >"$path" <<EOF
#!/bin/sh
if [ "\$1" = "--version" ]; then exit 3; fi
printf 'demo $version\n'
EOF
      ;;
    sleep)
      cat >"$path" <<'EOF'
#!/bin/sh
exec sleep 5
EOF
      ;;
  esac
  chmod 755 "$path" || fail 'cannot make tool script executable'
}

in47_bin_payload() {
  local version=$1 behavior=${2:-ok}
  in47_reset_payload
  in47_tool_script "$IN47_PAY/file" "$version" "$behavior"
}

in47_sha() { _ug_sha256 <"$1"; }

t_70_2() {
  in47_daemon_fixture
  local commit=1111111111111111111111111111111111111111
  in47_write_wish "$commit"
  IN47_NOW=1000000
  in47_reply demo 69 'try later'
  mkdir "$IN47_TOOLS/result.json" || fail 'cannot block result publication'
  in47_tools_run
  assert_eq 1 "$in47_rc" 'failed publication must be visible'
  assert_contains 'cannot publish tool result' "$in47_err" 'the error names the interrupted step'
  assert_eq 1 "$(in47_calls)" 'installer attempted once'
  mv "$IN47_TOOLS/result.json" "$IN47_TOOLS/blocked" || fail 'cannot unblock publication'
  printf '%s\n' '{"state":"done","tools":[]}' >"$IN47_TOOLS/result.json"
  in47_reply demo 0
  IN47_NOW=1000299
  in47_tools_run
  assert_eq 0 "$in47_rc" 'restart repairs the stale result'
  assert_eq 1 "$(in47_calls)" 'restart does not forget the retry deadline'
  assert_eq "$commit" "$(in47_result .commit)" 'published result matches the original request'
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'stale success cannot conceal a pending retry'
  IN47_NOW=1000300
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'only one retry when due'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'retry publishes success'
}

t_47_1() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a valid wish is accepted ($in47_err)"
  assert_eq 1 "$(in47_result .format)" 'result format 1'
  assert_eq "$c1" "$(in47_result .commit)" 'result names the wish commit'
  assert_eq done "$(in47_result .state)" 'result is done'
  assert_eq 'demo 1.0.0 0' \
    "$(in47_result '[.tools[0].name, .tools[0].version, .tools[0].exit] | join(" ")')" \
    'result names demo 1.0.0 exit 0'
  assert_eq '' "$(in47_result '.tools[0].text')" 'success has empty text'
  assert_eq 644 "$(ug_mode "$IN47_TOOLS/result.json")" 'result.json is mode 644'
  assert_eq 600 "$(ug_mode "$IN47_TOOLS/.tools-state.json")" 'state is mode 600'
  assert_eq 600 "$(ug_mode "$IN47_TOOLS/.tools.lock")" 'lock is mode 600'
  assert_eq 1 "$(in47_calls)" 'installer ran once'
  local args
  args=$(sed -n 1p "$IN47_CALLS")
  assert_contains '--name demo' "$args" 'installer gets name'
  assert_contains '--version 1.0.0' "$args" 'installer gets version'
  assert_contains '--kind bin' "$args" 'installer gets kind'
  assert_contains '--url https://example.invalid/demo' "$args" 'installer gets url'
  assert_contains '--sha256 0000000000000000000000000000000000000000000000000000000000000000' "$args" \
    'installer gets sha256'
  assert_contains '--program demo' "$args" 'installer gets program'
  assert_contains '--strip 0' "$args" 'installer gets strip'
  assert_contains '--test-seconds 15' "$args" 'installer gets test seconds'
  assert_contains "--store $IN47_TOOLS" "$args" 'installer gets store'
  assert_contains '--stage-user none' "$args" 'installer gets stage user'
  assert_contains '--test --version' "$args" 'installer gets test words'
  assert_eq 'PATH=/usr/bin:/bin:/usr/sbin:/sbin' "$(sed -n 1p "$IN47_FAKEENV")" 'installer gets fixed PATH'
  assert_eq 'HOME=/var/empty' "$(sed -n 2p "$IN47_FAKEENV")" 'installer gets fixed HOME'
  local before after
  before=$(in47_inode "$IN47_TOOLS/result.json")
  in47_tools_run
  assert_eq 0 "$in47_rc" "second look succeeds ($in47_err)"
  assert_eq 1 "$(in47_calls)" 'same wish starts nothing again'
  after=$(in47_inode "$IN47_TOOLS/result.json")
  assert_eq "$before" "$after" 'same wish leaves result inode in place'
  local c64 cLocal
  c64=$(printf 'a%.0s' {1..64})
  cLocal=local-$(printf 'b%.0s' {1..64})
  in47_write_wish "$c64"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a 64-hex commit is accepted ($in47_err)"
  assert_eq done "$(in47_result .state)" 'a 64-hex wish is done'
  assert_eq "$c64" "$(in47_result .commit)" 'a 64-hex commit is echoed'
  in47_write_wish "$cLocal"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a local commit is accepted ($in47_err)"
  assert_eq done "$(in47_result .state)" 'a local-64 wish is done'
  assert_eq "$cLocal" "$(in47_result .commit)" 'a local-64 commit is echoed'
  assert_eq 1 "$(in47_calls)" 'an unchanged tool is carried across commit forms'
}

t_47_2() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1" '[]'
  in47_tools_run
  assert_eq 0 "$in47_rc" "an empty wish is accepted ($in47_err)"
  assert_eq done "$(in47_result .state)" 'empty wish is done'
  assert_eq 0 "$(in47_result '.tools | length')" 'empty wish has no tools'
  assert_eq 0 "$(in47_calls)" 'empty wish starts no installer'
  assert_eq 644 "$(ug_mode "$IN47_TOOLS/result.json")" 'empty result mode 644'
  rm "$IN47_WISH/tools.json"
  local before
  before=$(in47_inode "$IN47_TOOLS/result.json")
  printf 'keep\n' >"$IN47_TOOLS/plain"
  printf 'x' >"$IN47_TOOLS/.wish.123456"
  printf 'x' >"$IN47_TOOLS/.err.123456"
  printf 'x' >"$IN47_TOOLS/.result.json.tmp.1.2"
  in47_tools_run
  assert_eq 0 "$in47_rc" "missing wish file is no work ($in47_err)"
  assert_eq "$before" "$(in47_inode "$IN47_TOOLS/result.json")" 'missing wish leaves the result'
  [[ ! -e $IN47_TOOLS/.wish.123456 && ! -e $IN47_TOOLS/.err.123456 && ! -e $IN47_TOOLS/.result.json.tmp.1.2 ]] ||
    fail 'stale temp files were not swept'
  assert_eq keep "$(<"$IN47_TOOLS/plain")" 'another store file stays'
  rm -rf "$IN47_WISH"
  in47_tools_run
  assert_eq 0 "$in47_rc" "missing wish folder is no work ($in47_err)"
  assert_eq "$before" "$(in47_inode "$IN47_TOOLS/result.json")" 'missing wish folder leaves result'
}

t_47_3() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1"
  mv "$IN47_WISH/tools.json" "$IN47_T/real.json"
  ln -s "$IN47_T/real.json" "$IN47_WISH/tools.json" || fail 'cannot make wish link'
  in47_tools_run
  assert_eq 0 "$in47_rc" "a link wish is handled ($in47_err)"
  assert_eq refused "$(in47_result .state)" 'a link wish is refused'
  assert_eq 0 "$(in47_result '.tools | length')" 'refused wish has no tools'
  assert_eq '-' "$(in47_result .commit)" 'unreadable wish commit is -'
  assert_contains link "$(in47_result .text)" 'refusal names the link'
  assert_eq 0 "$(in47_calls)" 'link wish starts no installer'
  local before
  before=$(in47_inode "$IN47_TOOLS/result.json")
  in47_tools_run
  assert_eq "$before" "$(in47_inode "$IN47_TOOLS/result.json")" 'same refusal keeps result inode'
  rm -f "$IN47_WISH/tools.json"
  in47_write_wish "$c1"
  chmod 664 "$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq 0 "$in47_rc" "a group-writable wish is handled ($in47_err)"
  assert_eq refused "$(in47_result .state)" 'a group-writable wish is refused'
  assert_contains writable "$(in47_result .text)" 'the group-writable wish is named'
  assert_eq 0 "$(in47_calls)" 'a group-writable wish starts no installer'
  chmod 644 "$IN47_WISH/tools.json"
  /bin/chmod +a 'everyone allow write' "$IN47_WISH/tools.json" 2>/dev/null || fail 'cannot set an ACL on the wish'
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'an ACL-writable wish is refused'
  assert_contains 'access list' "$(in47_result .text)" 'the wish ACL is named'
  assert_eq 0 "$(in47_calls)" 'an ACL-writable wish starts no installer'
  /bin/chmod -N "$IN47_WISH/tools.json" || fail 'cannot remove the wish ACL'
  in47_write_wish "$c1"
  dd if=/dev/zero bs=1024 count=300 2>/dev/null | tr '\0' ' ' >>"$IN47_WISH/tools.json" ||
    fail 'cannot make a large wish'
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'a large wish is refused'
  assert_eq 0 "$(in47_result '.tools | length')" 'large wish has no tools'
  assert_contains '256 KB' "$(in47_result .text)" 'large wish names the size limit'
  assert_eq 0 "$(in47_calls)" 'large wish starts no installer'
  printf '{"format":1,"commit":"%s","tools":[' "$c1" >"$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'broken JSON is refused'
  assert_eq '-' "$(in47_result .commit)" 'broken JSON commit is -'
  assert_contains 'not valid JSON' "$(in47_result .text)" 'broken JSON names the problem'
  printf '{"format":2,"commit":"%s","tools":[]}\n' "$c2" >"$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'format 2 is refused'
  assert_eq "$c2" "$(in47_result .commit)" 'format 2 keeps the commit it named'
  assert_contains format "$(in47_result .text)" 'format 2 names format'
  printf '{"format":1,"commit":"%s","tools":[],"extra":1}\n' "$c1" >"$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'unknown top field is refused'
  assert_contains 'unknown field extra' "$(in47_result .text)" 'unknown top field is named'
  in47_write_wish "$c1" "[$(in47_tool result.json 1.0.0)]"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'reserved tool name is refused'
  assert_contains reserved "$(in47_result .text)" 'reserved name is named'
  in47_write_wish "$c1" "[$(in47_tool demo 1.0.0),$(in47_tool demo 2.0.0)]"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'duplicate name is refused'
  assert_contains 'second entry' "$(in47_result .text)" 'duplicate name is named'
  in47_write_wish "$c1" "[$(in47_tool demo latest)]"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'latest version is refused'
  assert_contains version "$(in47_result .text)" 'latest version names version'
  printf '{"format":1,"tools":[]}\n' >"$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'missing commit is refused'
  assert_contains commit "$(in47_result .text)" 'missing commit is named'
  local cLocal
  cLocal=local-$(printf 'b%.0s' {1..64})
  printf '{"format":2,"commit":"%s","tools":[]}\n' "$cLocal" >"$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'a bad rule with a local commit is refused'
  assert_eq "$cLocal" "$(in47_result .commit)" 'a local commit is echoed on refusal'
  printf '{"format":1,"commit":"%s","tools":[]}\n' "$(printf 'c%.0s' {1..63})" >"$IN47_WISH/tools.json"
  in47_tools_run
  assert_eq refused "$(in47_result .state)" 'a 63-hex commit is refused'
  assert_eq '-' "$(in47_result .commit)" 'an invalid commit becomes -'
  assert_eq 0 "$(in47_calls)" 'no invalid wish starts an installer'
}

t_47_4() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  mv "$IN47_OWNER" "$IN47_T/owner-old"
  in47_tools_run
  assert_eq 78 "$in47_rc" "missing owner folder is settings ($in47_err)"
  [[ ! -e $IN47_TOOLS/result.json ]] || fail 'missing owner folder wrote a result'
  mv "$IN47_T/owner-old" "$IN47_OWNER"
  chmod 755 "$IN47_OWNER"
  in47_tools_run
  assert_eq 77 "$in47_rc" 'owner folder mode 755 is unsafe'
  chmod 700 "$IN47_OWNER"
  mv "$IN47_OWNER" "$IN47_T/owner-real"
  ln -s "$IN47_T/owner-real" "$IN47_OWNER"
  in47_tools_run
  assert_eq 77 "$in47_rc" 'owner folder link is unsafe'
  rm -f "$IN47_OWNER"
  mv "$IN47_T/owner-real" "$IN47_OWNER"
  chmod 700 "$IN47_OWNER"
  chmod 777 "$IN47_WISH"
  in47_tools_run
  assert_eq 0 "$in47_rc" "unsafe wish folder is handled ($in47_err)"
  assert_eq refused "$(in47_result .state)" 'wish folder mode 777 is refused'
  assert_eq '-' "$(in47_result .commit)" 'unsafe wish folder commit is -'
  assert_contains 'mode 755' "$(in47_result .text)" 'wish folder mode is named'
  chmod 755 "$IN47_WISH"
  mv "$IN47_WISH" "$IN47_T/wish-real"
  ln -s "$IN47_T/wish-real" "$IN47_WISH"
  in47_tools_run
  assert_eq 0 "$in47_rc" "wish folder link is handled ($in47_err)"
  assert_eq refused "$(in47_result .state)" 'wish folder link is refused'
  assert_contains 'plain folder' "$(in47_result .text)" 'wish folder link is named'
  rm -f "$IN47_WISH"
  mv "$IN47_T/wish-real" "$IN47_WISH"
  chmod 777 "$IN47_TOOLS"
  in47_tools_run
  assert_eq 77 "$in47_rc" 'tools folder mode 777 is unsafe'
  chmod 755 "$IN47_TOOLS"
  in47_tools_raw
  assert_eq 64 "$in47_rc" 'no arguments is usage'
  in47_tools_raw --root "$IN47_ROOT" --now 5
  assert_eq 2 "$in47_rc" 'non-root without --stage-user none is refused'
  in47_tools_raw --root "$IN47_ROOT" --stage-user none --now xyz
  assert_eq 64 "$in47_rc" 'bad --now is usage'
  in47_tools_raw --root "$IN47_ROOT" --stage-user none --bogus 1
  assert_eq 64 "$in47_rc" 'unknown argument is usage'
  in47_rc=0
  env PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/tmp RUBYOPT=-r/missing/on/purpose \
    "$UG_REPO_ROOT/core/bin/ug-tools" --root "$IN47_ROOT" --stage-user none --now "$IN47_NOW" \
    >"$IN47_T/out" 2>"$IN47_T/err" || in47_rc=$?
  assert_eq 0 "$in47_rc" "bad caller env is stripped ($(<"$IN47_T/err"))"
  assert_eq done "$(in47_result .state)" 'wish runs with clean environment'
}

t_47_5() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  printf 'x' >"$IN47_TOOLS/.wish.111111"
  exec 8>>"$IN47_TOOLS/.tools.lock"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' || fail 'cannot hold daemon lock'
  in47_tools_run
  exec 8>&-
  assert_eq 0 "$in47_rc" "busy lock ends quietly ($in47_err)"
  assert_eq 0 "$(in47_calls)" 'busy lock starts no installer'
  [[ ! -e $IN47_TOOLS/result.json ]] || fail 'busy lock wrote a result'
  in47_tools_run
  assert_eq done "$(in47_result .state)" 'next free look installs'
  [[ ! -e $IN47_TOOLS/.wish.111111 ]] || fail 'stale wish copy remains'
  assert_eq 1 "$(in47_calls)" 'free look starts the installer'
  mv "$IN47_TOOLS/.tools.lock" "$IN47_T/lock-real"
  ln -s "$IN47_T/lock-real" "$IN47_TOOLS/.tools.lock"
  in47_tools_run
  assert_eq 77 "$in47_rc" 'a link lock is unsafe'
  rm -f "$IN47_TOOLS/.tools.lock"
}

t_47_6() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222 c3=3333333333333333333333333333333333333333
  in47_write_wish "$c1"
  in47_reply demo 69 'try later'
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 1 "$(in47_calls)" '69 starts the tool once'
  assert_eq 69 "$(in47_result '.tools[0].exit')" '69 is recorded'
  in47_write_wish "$c2"
  IN47_NOW=1000100
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'a new commit does not retry 69 before five minutes'
  assert_eq "$c2" "$(in47_result .commit)" 'a carried 69 result moves to the new commit'
  assert_eq 'demo 69 try later' \
    "$(in47_result '[.tools[0].name, .tools[0].exit, .tools[0].text] | join(" ")')" \
    'a carried 69 keeps its exit and text'
  IN47_NOW=1000299
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'a carried 69 keeps its original five minutes'
  IN47_NOW=1000300
  in47_tools_run
  assert_eq 2 "$(in47_calls)" '69 is retried after five minutes from the first failure'
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'the retry records 69 again'
  in47_write_wish "$c3"
  in47_reply demo 0
  IN47_NOW=1000599
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'the second 69 waits again across a new commit'
  assert_eq "$c3" "$(in47_result .commit)" 'the waiting result moves to the new commit'
  assert_eq 69 "$(in47_result '.tools[0].exit')" 'the waiting result keeps exit 69'
  IN47_NOW=1000600
  in47_tools_run
  assert_eq 3 "$(in47_calls)" 'the second retry starts at five minutes'
  assert_eq "$c3" "$(in47_result .commit)" 'the retried result keeps the current commit'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'the retry replaces exit 69'
  assert_eq done "$(in47_result .state)" 'result is done after retry'
}

t_47_63() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111
  in47_write_wish "$c1"
  in47_reply demo 69 'try later'
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 0 "$in47_rc" "69 starts the tool ($in47_err)"
  assert_eq 1 "$(in47_calls)" '69 starts the tool once'
  assert_eq 69 "$(in47_result '.tools[0].exit')" '69 is recorded'
  IN47_STATUS_CONFIG=$IN47_T/host.yml
  IN47_STATUS_DATA=$IN47_T/status-data
  IN47_STATUS_PUB=$IN47_T/status/underground.json
  IN47_STATUS_JSON=$IN47_T/status.json
  mkdir -p "$IN47_T/status" "$IN47_STATUS_DATA" || fail 'cannot make status folders'
  chmod 700 "$IN47_STATUS_DATA" || fail 'cannot protect status data'
  printf 'account:\n  name: %s\n  owner: %s\n  folder: %s\n  login_keys: [/tmp/x.pub]\nsource: https://github.com/example/example.git\nbranch: next\n' \
    "$(ca_test_name "$(id -un)")" "$(id -un)" "$IN47_ROOT" >"$IN47_STATUS_CONFIG" ||
    fail 'cannot write status config'
  in47_status_record
  assert_contains '"state":"attention"' "$IN47_STATUS_OUT" 'a 69 failure needs attention'
  assert_contains '"id":"tool-failed:demo"' "$IN47_STATUS_OUT" 'a 69 failure reaches status'
  IN47_NOW=1000299
  in47_tools_run
  assert_eq 1 "$(in47_calls)" 'no attempt before 300 seconds'
  IN47_NOW=1000300
  in47_reply demo 0
  in47_tools_run
  assert_eq 0 "$in47_rc" "recovery retries at 300 seconds ($in47_err)"
  assert_eq 2 "$(in47_calls)" 'recovery retries at 300 seconds'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'recovery replaces exit 69'
  assert_eq done "$(in47_result .state)" 'recovery finishes the wish'
  in47_status_record
  assert_contains '"state":"ok"' "$IN47_STATUS_OUT" 'recovery clears the tool failure'
  local status rc=0
  status=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$IN47_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the published status ($status)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV[0])
    abort unless d["state"] == "ok"
    ends = Array(d["events"]).select { |row| row["event"] == "end" && row["id"] == "tool-failed:demo" }
    abort unless ends.length == 1
    history = Array(d["event_history"]).select { |row| row["event"] == "end" && row["id"] == "tool-failed:demo" }
    abort unless history.length == 1
  ' "$status" || fail 'recovery publishes exactly one status end event'
  in47_status_record
  rc=0
  status=$("$UG_REPO_ROOT/core/bin/ug-status" --json --published "$IN47_STATUS_PUB" 2>&1) || rc=$?
  assert_eq 0 "$rc" "ug-status reads the published status again ($status)"
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(ARGV[0])
    history = Array(d["event_history"]).select { |row| row["event"] == "end" && row["id"] == "tool-failed:demo" }
    abort unless history.length == 1
    abort unless Array(d["events"]).empty?
  ' "$status" || fail 'a second status look adds no end event'
}

t_47_7() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222
  in47_write_wish "$c1"
  in47_reply demo 75
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 1 "$(in47_calls)" '75 starts the tool once'
  assert_eq 75 "$(in47_result '.tools[0].exit')" '75 is recorded'
  IN47_NOW=1000001
  in47_tools_run
  assert_eq 2 "$(in47_calls)" '75 is retried on the next look'
  in47_write_wish "$c2"
  in47_reply demo 0
  IN47_NOW=1000002
  in47_tools_run
  assert_eq 3 "$(in47_calls)" '75 is retried on the first look of a new commit'
  assert_eq "$c2" "$(in47_result .commit)" 'the new commit result records the 75 retry'
  assert_eq 0 "$(in47_result '.tools[0].exit')" 'a success replaces exit 75'
}

t_47_8() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222 c3=3333333333333333333333333333333333333333
  in47_write_wish "$c1" "[$(in47_tool one 1.0.0),$(in47_tool bad 1.0.0)]"
  local long
  long=$(printf '%350s' '' | tr ' ' x)
  in47_reply bad 1 $'bad\t'"$long"
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 0 "$in47_rc" "a wish with one bad tool finishes ($in47_err)"
  assert_eq done "$(in47_result .state)" 'result is done after both tools'
  assert_eq 2 "$(in47_result '.tools | length')" 'both tools are in the result'
  assert_eq 'one 0' "$(in47_result '[.tools[0].name, .tools[0].exit] | join(" ")')" 'first tool succeeded'
  assert_eq 'bad 1' "$(in47_result '[.tools[1].name, .tools[1].exit] | join(" ")')" 'second tool failed'
  local text
  text=$(in47_result '.tools[1].text')
  assert_eq 300 "${#text}" 'failure text is cut at 300 characters'
  [[ $text == bad* ]] || fail "failure text does not start with bad: [$text]"
  [[ $text != *$'\t'* ]] || fail 'failure text has a tab'
  assert_eq 2 "$(in47_calls)" 'both tools were started'
  assert_contains '--name one' "$(sed -n 1p "$IN47_CALLS")" 'first tool ran first'
  assert_contains '--name bad' "$(sed -n 2p "$IN47_CALLS")" 'second tool ran second'
  [[ -f $IN47_T/result-at-bad ]] || fail 'the second tool did not see the first result'
  assert_eq working "$(/usr/bin/jq -r .state "$IN47_T/result-at-bad")" 'result after first tool is working'
  assert_eq 1 "$(/usr/bin/jq -r '.tools | length' "$IN47_T/result-at-bad")" 'result after first tool has one entry'
  IN47_NOW=2000000
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'a failed tool stays cached on the same wish'
  in47_write_wish "$c2" "[$(in47_tool one 1.0.0),$(in47_tool bad 1.0.0)]"
  IN47_NOW=2000001
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'a new commit carries cached failures and successes'
  assert_eq "$c2" "$(in47_result .commit)" 'the new commit result is published even when all tools carry'
  assert_eq done "$(in47_result .state)" 'a carried-only result is done'
  assert_eq 'one 0 bad 1' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'carried success and failure are both in the new commit result'
  assert_eq "$text" "$(in47_result '.tools[1].text')" 'a carried failure keeps its text'
  in47_write_wish "$c3" "[$(in47_tool one 1.0.0),$(in47_tool bad 1.0.0),$(in47_tool demo 1.0.0)]"
  IN47_NOW=2000002
  in47_tools_run
  assert_eq 3 "$(in47_calls)" 'a changed selection starts only the genuinely new tool'
  assert_eq "$c3" "$(in47_result .commit)" 'the changed selection result uses the new commit'
  assert_eq 'one 0 bad 1 demo 0' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'the changed selection keeps cached failures beside the new tool'
  assert_eq "$text" "$(in47_result '.tools[1].text')" 'the changed selection keeps the cached failure text'
  local f
  for f in "$IN47_TOOLS"/.wish.* "$IN47_TOOLS"/.err.* "$IN47_TOOLS"/.*.tmp.*; do
    [[ ! -e $f && ! -L $f ]] || fail "a temp file was left behind: $f"
  done
}

t_47_21() {
  in47_daemon_fixture
  local c1=1111111111111111111111111111111111111111 c2=2222222222222222222222222222222222222222 c3=3333333333333333333333333333333333333333 c4=4444444444444444444444444444444444444444 c5=5555555555555555555555555555555555555555
  in47_write_wish "$c1" "[$(in47_tool one 1.0.0),$(in47_tool bad 1.0.0)]"
  in47_reply bad 7 'still broken'
  IN47_NOW=1000000
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'both tools start on the first wish'
  assert_eq 'one 0 bad 7' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'the first wish records success and failure'
  in47_write_wish "$c2" "[$(in47_tool one 1.0.0),$(in47_tool bad 1.0.0)]"
  IN47_NOW=1000100
  in47_tools_run
  assert_eq 2 "$(in47_calls)" 'a new commit keeps failures and successes cached'
  assert_eq "$c2" "$(in47_result .commit)" 'a carried-only result moves to the new commit'
  assert_eq 'one 0 bad 7' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'both carried records stay in the new commit result'
  assert_eq 'still broken' "$(in47_result '.tools[1].text')" 'a carried failure keeps its text'
  in47_write_wish "$c3" "[$(in47_tool one 1.0.0),$(in47_tool bad 2.0.0)]"
  in47_reply bad 0
  IN47_NOW=1000200
  in47_tools_run
  assert_eq 3 "$(in47_calls)" 'a changed tool runs immediately'
  assert_eq "$c3" "$(in47_result .commit)" 'the changed tool result uses the new commit'
  assert_eq 'one 0 bad 0' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'the changed tool replaces its cached failure'
  in47_write_wish "$c4" "[$(in47_tool one 1.0.0)]"
  IN47_NOW=1000300
  in47_tools_run
  assert_eq 3 "$(in47_calls)" 'dropping a tool starts nothing'
  assert_eq "$c4" "$(in47_result .commit)" 'the dropped selection result uses the new commit'
  assert_eq 'one 0' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'a dropped tool leaves the new commit result'
  in47_write_wish "$c5" "[$(in47_tool one 1.0.0),$(in47_tool bad 2.0.0)]"
  IN47_NOW=1000400
  in47_tools_run
  assert_eq 4 "$(in47_calls)" 'a dropped and restored tool runs immediately'
  assert_eq "$c5" "$(in47_result .commit)" 'the restored tool result uses the new commit'
  assert_eq 'one 0 bad 0' "$(in47_result '[.tools[] | .name + " " + (.exit | tostring)] | join(" ")')" 'the restored tool and cached success share the result'
}

t_47_9() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  local sha zeros
  sha=$(in47_sha "$IN47_PAY/file")
  zeros=0000000000000000000000000000000000000000000000000000000000000000
  rm -f "$IN47_PAY/file"
  IN47_ROOT_ID=0
  in47_install --name Bad --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 78 "$IN47_RC" "uppercase name is settings ($IN47_ERR)"
  in47_install --name demo --version latest --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 78 "$IN47_RC" 'latest version is settings'
  in47_install --name demo --version 1.0.0 --kind bin --url http://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 77 "$IN47_RC" 'http url is unsafe'
  assert_contains 'https://' "$IN47_ERR" 'http refusal names https'
  in47_install --name demo --version 1.0.0 --kind bin --url 'https://example.invalid/a b' --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 77 "$IN47_RC" 'url with space is unsafe'
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "${zeros%0}A" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 78 "$IN47_RC" 'bad sha256 is settings'
  in47_install --name demo --version 1.0.0 --kind rar --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 78 "$IN47_RC" 'unknown kind is settings'
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --strip 1 --test --version
  assert_eq 78 "$IN47_RC" 'strip with bin is settings'
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --program ../demo --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 78 "$IN47_RC" 'dot dot program is settings'
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test-seconds 121 --test --version
  assert_eq 78 "$IN47_RC" 'test_seconds over 120 is settings'
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test $'a\001b'
  assert_eq 78 "$IN47_RC" 'control test word is settings'
  in47_install --name result.json --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 78 "$IN47_RC" 'reserved name is settings'
  [[ ! -e $IN47_STORE/result.json ]] || fail 'reserved name made a store entry'
  printf 'keep me\n' >"$IN47_STORE/other"
  in47_install --name other --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$zeros" --store "$IN47_STORE" --stage-user none --test --version
  assert_eq 77 "$IN47_RC" 'existing store file is unsafe'
  assert_eq 'keep me' "$(<"$IN47_STORE/other")" 'existing store file is unchanged'
  [[ ! -d $IN47_STORE/other ]] || fail 'existing store file became a folder'
  in47_install --name demo
  assert_eq 64 "$IN47_RC" 'missing fields is usage'
  unset sha
}

t_47_10() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  IN47_ROOT_ID=1
  IN47_OWNER_NAME=root
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  IN47_OWNER_NAME=$IN47_ME
  assert_eq 77 "$IN47_RC" 'a folder owned by another user is unsafe'
  chmod 775 "$IN47_STORE"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'a group-writable store is unsafe'
  chmod 755 "$IN47_STORE"
  chmod 700 "$IN47_STORE"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 78 "$IN47_RC" 'a store others cannot open is settings'
  chmod 755 "$IN47_STORE"
  rm -rf "$IN47_STORE/demo"
  ln -s "$IN47_STORE" "$IN47_FS/store-link"
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/demo --sha256 "$sha" --program demo --strip 0 --test-seconds 15 --store "$IN47_FS/store-link" --stage-user _ugstage --test --version
  assert_eq 77 "$IN47_RC" 'a store path with a link is unsafe'
  printf 'file\n' >"$IN47_STORE/demo"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'an existing file at the tool path is unsafe'
  assert_eq file "$(<"$IN47_STORE/demo")" 'the existing tool path file is unchanged'
  rm -f "$IN47_STORE/demo"
  chmod 775 "$IN47_CORE/lib"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'group-writable code is unsafe'
  chmod 755 "$IN47_CORE/lib"
}

t_47_11() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  IN47_ROOT_ID=0
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 2 "$IN47_RC" 'a normal user needs --stage-user none'
  IN47_ROOT_ID=1
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 77 "$IN47_RC" 'root accepts only _ugstage'
  in47_do_install 1.0.0 "$sha" "" bin demo root 15 0
  assert_eq 77 "$IN47_RC" 'root refuses another staging user'
  touch "$IN47_FS/no-stage"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'missing _ugstage is unsafe'
  rm -f "$IN47_FS/no-stage"
  exec 8>>"$IN47_STORE/.install.lock"
  /usr/bin/ruby -e 'exit(File.for_fd(8).flock(File::LOCK_EX | File::LOCK_NB) ? 0 : 1)' || fail 'cannot hold installer lock'
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  exec 8>&-
  assert_eq 75 "$IN47_RC" 'a busy installer lock is busy'
  [[ ! -e $IN47_STORE/install.log ]] || fail 'busy run wrote an install log'
  rm -f "$IN47_STORE/.install.lock"
  ln -s "$IN47_FS/lock-target" "$IN47_STORE/.install.lock"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'a link installer lock is unsafe'
  rm -f "$IN47_STORE/.install.lock"
  printf 'target\n' >"$IN47_FS/log-target"
  ln -s "$IN47_FS/log-target" "$IN47_STORE/install.log"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'a link install log is unsafe'
  rm -f "$IN47_STORE/install.log"
}

t_47_12() {
  in47_installer_fixture
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  IN47_ROOT_ID=1
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "bin install succeeds ($IN47_ERR)"
  assert_eq 'demo@1.0.0' "$IN47_OUT" 'installer prints installed version'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to the version'
  assert_eq 755 "$(in47_link_mode "$IN47_STORE/demo/current")" 'current link is mode 755'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0/demo")" 'program is mode 555'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/1.0.0")" 'version folder is mode 555'
  assert_eq 444 "$(ug_mode "$IN47_STORE/demo/.manifest-1.0.0")" 'manifest is mode 444'
  local manifest
  manifest=$(<"$IN47_STORE/demo/.manifest-1.0.0")
  assert_contains "archive $sha" "$manifest" 'manifest names archive hash'
  assert_contains 'kind bin' "$manifest" 'manifest names kind'
  assert_contains 'program demo' "$manifest" 'manifest names program'
  assert_eq "$(in47_sha "$IN47_STORE/demo/1.0.0/demo")" "$sha" 'stored program equals payload'
  assert_eq 1 "$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')" 'install log has one line'
  assert_eq installed "$(/usr/bin/jq -r .event "$IN47_STORE/install.log")" 'log event installed'
  assert_eq demo "$(/usr/bin/jq -r .tool "$IN47_STORE/install.log")" 'log tool name'
  assert_eq 1.0.0 "$(/usr/bin/jq -r .version "$IN47_STORE/install.log")" 'log version'
  assert_eq 0 "$(/usr/bin/jq -r .exit "$IN47_STORE/install.log")" 'log exit 0'
  assert_eq "$sha" "$(/usr/bin/jq -r .archive "$IN47_STORE/install.log")" 'log archive hash'
  assert_contains '_ugstage' "$(<"$IN47_FS/chown.log")" 'stage folders given to _ugstage'
  assert_contains "$IN47_ME" "$(<"$IN47_FS/chown.log")" 'staged folders taken back'
  assert_contains '_ugstage' "$(<"$IN47_FS/sudo.log")" 'foreign work runs as _ugstage'
  local f
  for f in "$IN47_STORE"/.stage.* "$IN47_STORE/demo"/.new-* "$IN47_STORE/demo"/.current.* "$IN47_STORE/demo"/.manifest.*; do
    [[ ! -e $f && ! -L $f ]] || fail "a temp path was left behind: $f"
  done
  local before_log before_curl
  before_log=$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')
  before_curl=$(wc -l <"$IN47_FS/curl.log" | tr -d ' ')
  in47_do_install 1.0.0 "$sha" "https://example.invalid/dead" bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "a stored version needs no download ($IN47_ERR)"
  assert_eq "$before_log" "$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')" 'unchanged run adds no log line'
  assert_eq "$before_curl" "$(wc -l <"$IN47_FS/curl.log" | tr -d ' ')" 'unchanged run downloads nothing'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current stays on 1.0.0'
  in47_install --name demo --version 1.0.0 --kind bin --url https://example.invalid/dead \
    --sha256 "$sha" --program demo --strip 0 --test-seconds 15 --store "$IN47_STORE" \
    --stage-user _ugstage --test --help
  assert_eq 1 "$IN47_RC" 'a changed start test rechecks the stored version'
  assert_contains 'release identity' "$IN47_ERR" 'the changed start test runs on the stored release'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current stays on 1.0.0 after the changed test fails'
  in47_cleanup_fixture
}

t_47_13() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha2 zeros
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "initial install succeeds ($IN47_ERR)"
  in47_bin_payload 2.0.0 ok
  sha2=$(in47_sha "$IN47_PAY/file")
  zeros=0000000000000000000000000000000000000000000000000000000000000000
  in47_do_install 2.0.0 "$zeros" "" bin demo none 15 0
  assert_eq 77 "$IN47_RC" 'checksum mismatch is unsafe'
  assert_contains 'sha256 mismatch' "$IN47_ERR" 'mismatch is named'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'old version stays after mismatch'
  [[ ! -e $IN47_STORE/demo/2.0.0 ]] || fail 'a bad checksum stored a version'
  printf '404\n' >"$IN47_FS/curl.mode"
  in47_do_install 2.0.0 "$sha2" "https://example.invalid/demo.zip?token=secret" bin demo none 15 0
  assert_eq 1 "$IN47_RC" '404 fails at once'
  assert_contains 'answers 404' "$IN47_ERR" '404 is named'
  assert_contains 'https://example.invalid/demo.zip' "$IN47_ERR" 'query string is hidden'
  [[ $IN47_ERR != *secret* ]] || fail 'the query key leaked'
  printf 'unreachable\n' >"$IN47_FS/curl.mode"
  in47_do_install 2.0.0 "$sha2" "" bin demo none 15 0
  assert_eq 69 "$IN47_RC" 'a network failure is unreachable'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'old version stays after failures'
  assert_eq 4 "$(wc -l <"$IN47_STORE/install.log" | tr -d ' ')" 'install log records failures'
  rm -f "$IN47_FS/curl.mode"
  in47_cleanup_fixture
}

t_47_14() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha2 sha3
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "initial install succeeds ($IN47_ERR)"
  in47_bin_payload 2.0.0 fail
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 2.0.0 "$sha2" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" 'a failing start test fails'
  assert_contains 'start test' "$IN47_ERR" 'start test failure is named'
  assert_contains 'exit 3' "$IN47_ERR" 'start test exit is named'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'old version stays after failed test'
  [[ ! -e $IN47_STORE/demo/2.0.0 ]] || fail 'a failed start test stored a version'
  in47_bin_payload 3.0.0 sleep
  sha3=$(in47_sha "$IN47_PAY/file")
  local start=$SECONDS
  in47_do_install 3.0.0 "$sha3" "" bin demo none 1 0
  assert_eq 124 "$IN47_RC" 'a hanging start test times out'
  assert_contains 'took more than 1 seconds' "$IN47_ERR" 'timeout is named'
  (( SECONDS - start < 6 )) || fail 'the timeout took too long'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'old version stays after timeout'
  in47_cleanup_fixture
}

t_47_15() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha1 sha2 before_curl
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "initial install succeeds ($IN47_ERR)"
  in47_reset_payload
  mkdir -p "$IN47_PAY/src/demo-2.0.0/bin" "$IN47_PAY/src/demo-2.0.0/share" || fail 'cannot make archive tree'
  in47_tool_script "$IN47_PAY/src/demo-2.0.0/bin/tool" 2.0.0 ok
  printf 'readme\n' >"$IN47_PAY/src/demo-2.0.0/share/README"
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" demo-2.0.0 ) || fail 'cannot make tar.gz'
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 2.0.0 "$sha2" "" tar.gz bin/tool none 15 1
  assert_eq 0 "$IN47_RC" "tar.gz with strip installs ($IN47_ERR)"
  assert_eq 2.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to 2.0.0'
  [[ -f $IN47_STORE/demo/2.0.0/bin/tool ]] || fail 'the stripped program is missing'
  [[ ! -e $IN47_STORE/demo/2.0.0/demo-2.0.0 ]] || fail 'the top folder was not stripped'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/2.0.0/bin/tool")" 'program is mode 555'
  assert_eq 444 "$(ug_mode "$IN47_STORE/demo/2.0.0/share/README")" 'data file is mode 444'
  assert_eq 555 "$(ug_mode "$IN47_STORE/demo/2.0.0/share")" 'folder is mode 555'
  before_curl=$(wc -l <"$IN47_FS/curl.log" | tr -d ' ')
  in47_do_install 1.0.0 "$sha1" "https://example.invalid/dead" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "revert to a stored version works ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'revert switches current'
  assert_eq "$before_curl" "$(wc -l <"$IN47_FS/curl.log" | tr -d ' ')" 'revert downloads nothing'
  assert_eq switched "$(/usr/bin/jq -r .event "$IN47_STORE/install.log" | tail -n 1)" 'revert is logged switched'
  in47_cleanup_fixture
}

t_47_16() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  local sha
  in47_reset_payload
  mkdir -p "$IN47_PAY/src" || fail 'cannot make archive tree'
  ln -s /etc/passwd "$IN47_PAY/src/demo"
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" demo ) || fail 'cannot make link archive'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz demo none 15 0
  assert_eq 77 "$IN47_RC" 'a link in the archive is unsafe'
  assert_contains 'link demo' "$IN47_ERR" 'the link is named'
  in47_reset_payload
  mkdir -p "$IN47_PAY/src" || fail 'cannot make archive tree'
  printf 'x\n' >"$IN47_PAY/src/a"
  ln "$IN47_PAY/src/a" "$IN47_PAY/src/b"
  ( cd "$IN47_PAY/src" && /usr/bin/tar -cf "$IN47_PAY/file" a b ) || fail 'cannot make hard link archive'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar demo none 15 0
  assert_eq 77 "$IN47_RC" 'a hard link in the archive is unsafe'
  assert_contains 'hard link' "$IN47_ERR" 'the hard link is named'
  in47_reset_payload
  mkdir -p "$IN47_PAY/src/a" "$IN47_PAY/src/b" || fail 'cannot make archive tree'
  in47_tool_script "$IN47_PAY/src/a/demo" 1.0.0 ok
  cp "$IN47_PAY/src/a/demo" "$IN47_PAY/src/b/demo"
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" a b ) || fail 'cannot make two-top archive'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz demo none 15 1
  assert_eq 77 "$IN47_RC" 'strip with two top folders is unsafe'
  assert_contains 'exactly one folder' "$IN47_ERR" 'two top folders are named'
  in47_reset_payload
  mkdir -p "$IN47_PAY/src/one" || fail 'cannot make archive tree'
  printf 'x\n' >"$IN47_PAY/src/one/other"
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" one ) || fail 'cannot make no-program archive'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz demo none 15 1
  assert_eq 1 "$IN47_RC" 'an archive without the program fails'
  assert_contains 'no program demo' "$IN47_ERR" 'missing program is named'
  in47_reset_payload
  mkdir -p "$IN47_PAY/src" || fail 'cannot make archive tree'
  in47_tool_script "$IN47_PAY/src/demo" 1.0.0 ok
  local bad=$'bad\001name'
  printf 'x\n' >"$IN47_PAY/src/$bad"
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" demo "$bad" ) || fail 'cannot make control-name archive'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz demo none 15 0
  assert_eq 77 "$IN47_RC" 'a control character name is unsafe'
  assert_contains 'control character' "$IN47_ERR" 'the control name is named'
  in47_reset_payload
  mkdir -p "$IN47_PAY/src" || fail 'cannot make archive tree'
  in47_tool_script "$IN47_PAY/src/demo" 1.0.0 ok
  mkfifo "$IN47_PAY/src/pipe" || fail 'cannot make fifo'
  ( cd "$IN47_PAY/src" && /usr/bin/tar -czf "$IN47_PAY/file" demo pipe ) || fail 'cannot make special archive'
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" tar.gz demo none 15 0
  assert_eq 77 "$IN47_RC" 'a special file in the archive is unsafe'
  assert_contains 'special file' "$IN47_ERR" 'the special file is named'
  [[ ! -e $IN47_STORE/demo/current && ! -L $IN47_STORE/demo/current ]] || fail 'an unsafe archive installed a version'
}

t_47_17() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "initial install succeeds ($IN47_ERR)"
  chmod u+w "$IN47_STORE/demo/1.0.0/demo"
  printf 'evil\n' >"$IN47_STORE/demo/1.0.0/demo"
  in47_do_install 1.0.0 "$sha" "https://example.invalid/dead" bin demo none 15 0
  assert_eq 77 "$IN47_RC" 'a changed stored version is unsafe'
  assert_contains 'not what was installed' "$IN47_ERR" 'the stored change is named'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the current link stays'
  chmod -R u+w "$IN47_STORE/demo"
  rm -rf "$IN47_STORE/demo"
  printf 'file\n' >"$IN47_STORE/demo"
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 77 "$IN47_RC" 'an existing tool path file is refused'
  assert_eq file "$(<"$IN47_STORE/demo")" 'the tool path file is unchanged'
  [[ ! -d $IN47_STORE/demo ]] || fail 'the tool path file became a folder'
}

t_47_18() {
  in47_installer_fixture
  IN47_ROOT_ID=1
  in47_bin_payload 1.0.0 ok
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  mkdir -p "$IN47_STORE/.stage.old/dl" "$IN47_STORE/demo/.new-old" || fail 'cannot make leftover stage folders'
  printf 'attack\n' >"$IN47_STORE/.stage.old/dl/x"
  chmod 755 "$IN47_STORE/.stage.old/dl/x"
  printf '900 413 1 /usr/libexec/fixture\n900 417 1 /tmp/tool-child\n' >"$IN47_FS/processes"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 77 "$IN47_RC" 'a stuck stage process is unsafe'
  assert_contains 'cannot end the processes of _ugstage' "$IN47_ERR" 'the stuck process is named'
  [[ -e $IN47_STORE/.stage.old ]] || fail 'leftovers were swept while a stage process stayed'
  assert_contains '-n -u _ugstage -- /bin/kill -KILL 417' "$(<"$IN47_FS/sudo.log")" 'a detached child is stopped as the staging user'
  [[ $(<"$IN47_FS/sudo.log") != *'KILL 413'* ]] || fail 'cleanup targeted a macOS service'
  printf '900 413 1 /usr/libexec/fixture\n' >"$IN47_FS/processes"
  in47_do_install 1.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 0 "$IN47_RC" "after the stage process ends install succeeds ($IN47_ERR)"
  [[ ! -e $IN47_STORE/.stage.old && ! -e $IN47_STORE/demo/.new-old ]] || fail 'old stage leftovers were not swept'
  printf '404\n' >"$IN47_FS/curl.mode"
  in47_do_install 2.0.0 "$sha" "" bin demo _ugstage 15 0
  assert_eq 1 "$IN47_RC" 'a 404 download fails'
  local f
  for f in "$IN47_STORE"/.stage.*; do
    [[ ! -e $f && ! -L $f ]] || fail "a failed run left a stage folder: $f"
  done
  rm -f "$IN47_FS/curl.mode"
  in47_cleanup_fixture
}

t_47_19() {
  ug_mktemp_dir
  local base root bin lib uid marker wrapper rc=0
  base=$(cd "$UG_TMPDIR" && pwd -P)
  root=$base/root
  bin=$root/bin
  lib=$root/lib
  uid=$(id -u)
  marker=$base/marker
  mkdir -p "$bin" "$lib" || fail 'cannot make wrapper fixture'
  chmod 755 "$root" "$bin" "$lib"
  in47_adapt_wrapper "$UG_REPO_ROOT/core/bin/ug-tools" "$bin/ug-tools" "$uid"
  wrapper=$bin/ug-tools
  /usr/bin/ruby -e 'File.write(ARGV[0], "File.write(#{ARGV[1].dump}, %q(loaded))\n")' \
    "$lib/tools-service.rb" "$marker" || fail 'cannot write fake ruby lib'
  local dep
  chmod 644 "$lib/tools-service.rb"
  for dep in tools.rb files.rb process.rb paths.rb result.rb schema.rb exit-codes; do
    : >"$lib/$dep" || fail "cannot stage $dep"
    chmod 644 "$lib/$dep"
  done
  for dep in "$lib"/*; do
    chmod 664 "$dep"
    rc=0
    "$wrapper" --root "$root" --stage-user none >/dev/null 2>"$base/err" || rc=$?
    assert_eq 77 "$rc" "a group-writable ${dep##*/} is refused before loading ($(<"$base/err"))"
    [[ ! -e $marker ]] || fail "the wrapper loaded ruby code before checking ${dep##*/}"
    chmod 644 "$dep"
  done
  mv "$lib" "$root/lib-real"
  ln -s "$root/lib-real" "$lib"
  rc=0
  "$wrapper" --root "$root" --stage-user none >/dev/null 2>"$base/err" || rc=$?
  assert_eq 77 "$rc" 'a linked ruby lib folder is refused before loading'
  [[ ! -e $marker ]] || fail 'the wrapper loaded ruby code from a link'
  rm -f "$lib"
  mv "$root/lib-real" "$lib"
  rc=0
  "$wrapper" --root "$root" --stage-user none >/dev/null 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a safe code tree loads the ruby lib ($(<"$base/err"))"
  assert_eq loaded "$(<"$marker")" 'the ruby lib ran after the checks'
}

t_47_20() {
  ug_mktemp_dir
  local base root bin lib uid marker wrapper rc=0
  base=$(cd "$UG_TMPDIR" && pwd -P)
  root=$base/root
  bin=$root/bin
  lib=$root/lib
  uid=$(id -u)
  marker=$base/marker
  mkdir -p "$bin" "$lib" || fail 'cannot make wrapper fixture'
  chmod 755 "$root" "$bin" "$lib"
  in47_adapt_wrapper "$UG_REPO_ROOT/core/bin/ug-install-tool" "$bin/ug-install-tool" "$uid"
  wrapper=$bin/ug-install-tool
  /usr/bin/ruby -e 'File.write(ARGV[0], "#!/bin/bash\nprintf loaded > #{ARGV[1].dump}\nexit 0\n")' \
    "$lib/install-tool.bash" "$marker" || fail 'cannot write fake installer lib'
  : >"$lib/base.bash"
  : >"$lib/tools.rb"
  : >"$lib/files.rb"
  : >"$lib/exit-codes"
  chmod 644 "$lib/install-tool.bash" "$lib/base.bash" "$lib/tools.rb" "$lib/files.rb" "$lib/exit-codes"
  chmod 664 "$lib/base.bash"
  rc=0
  "$wrapper" --name demo >/dev/null 2>"$base/err" || rc=$?
  assert_eq 77 "$rc" "a group-writable base lib is refused before loading ($(<"$base/err"))"
  [[ ! -e $marker ]] || fail 'the wrapper loaded shell code before checking modes'
  chmod 644 "$lib/base.bash"
  mv "$lib/install-tool.bash" "$lib/install-real"
  ln -s "$lib/install-real" "$lib/install-tool.bash"
  rc=0
  "$wrapper" --name demo >/dev/null 2>"$base/err" || rc=$?
  assert_eq 77 "$rc" 'a linked installer lib is refused before loading'
  [[ ! -e $marker ]] || fail 'the wrapper loaded shell code from a link'
  rm -f "$lib/install-tool.bash"
  mv "$lib/install-real" "$lib/install-tool.bash"
  rc=0
  "$wrapper" --name demo >/dev/null 2>"$base/err" || rc=$?
  assert_eq 0 "$rc" "a safe code tree loads the installer lib ($(<"$base/err"))"
  assert_eq loaded "$(<"$marker")" 'the installer lib ran after the checks'
}

t_47_22() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
  printf 'demo version 1.0.0 2026-12-27\n'
  printf 'commit 0123456789abcdef\n'
  printf 'other demo 9.9.9\n'
else
  printf 'ran %s\n' "$*"
fi
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make named version program executable'
  local sha1 sha2
  sha1=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha1" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "a named version with date and later lines installs ($IN47_ERR)"
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to the good version'
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
  printf 'demo version 1.90 2026-12-27\n'
  printf 'requested pin 1.9\n'
  printf 'demo 1.9\n'
else
  printf 'ran %s\n' "$*"
fi
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make mismatched version program executable'
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.9 "$sha2" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" 'a mismatched version fails the start test'
  assert_contains 'version mismatch' "$IN47_ERR" 'the version mismatch is named'
  assert_contains 'publish the matching release or select the reported version' "$IN47_ERR" \
    'the version mismatch tells how to fix it'
  assert_eq 1.0.0 "$(readlink "$IN47_STORE/demo/current")" 'the old version stays after a version mismatch'
  [[ ! -e $IN47_STORE/demo/1.9 ]] || fail 'a mismatched version was stored'
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
  printf 'demo/1.1.0\n'
else
  printf 'ran %s\n' "$*"
fi
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make slash version program executable'
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.1.0 "$sha2" "" bin demo none 15 0
  assert_eq 0 "$IN47_RC" "the configured-name slash version installs ($IN47_ERR)"
  assert_eq 1.1.0 "$(readlink "$IN47_STORE/demo/current")" 'current points to the slash version'
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
  printf 'demo/1.2.1\n'
else
  printf 'ran %s\n' "$*"
fi
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make slash mismatch program executable'
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.2.0 "$sha2" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" 'a slash version mismatch fails the start test'
  assert_contains 'version mismatch' "$IN47_ERR" 'the slash version mismatch is named'
  assert_contains 'publish the matching release or select the reported version' "$IN47_ERR" \
    'the slash version mismatch tells how to fix it'
  assert_eq 1.1.0 "$(readlink "$IN47_STORE/demo/current")" 'the slash version stays after a version mismatch'
  [[ ! -e $IN47_STORE/demo/1.2.0 ]] || fail 'a mismatched slash version was stored'
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
  printf 'other/1.3.0\n'
else
  printf 'ran %s\n' "$*"
fi
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make slash wrong-name program executable'
  sha2=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.3.0 "$sha2" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" 'a slash wrong name fails the start test'
  assert_contains 'release identity' "$IN47_ERR" 'the slash wrong name is not a release identity'
  assert_contains 'publish exact version output' "$IN47_ERR" \
    'the slash wrong name tells how to fix it'
  assert_eq 1.1.0 "$(readlink "$IN47_STORE/demo/current")" 'the slash version stays after a wrong name'
  [[ ! -e $IN47_STORE/demo/1.3.0 ]] || fail 'a wrong-name slash version was stored'
  in47_cleanup_fixture
}

t_47_23() {
  in47_installer_fixture
  IN47_ROOT_ID=0
  in47_reset_payload
  cat >"$IN47_PAY/file" <<'EOF'
#!/bin/sh
if [ "$1" = "--version" ]; then
  printf 'demo 1.0.0\n' >&2
  exit 0
fi
printf 'ran %s\n' "$*"
EOF
  chmod 755 "$IN47_PAY/file" || fail 'cannot make stderr-only version program executable'
  local sha
  sha=$(in47_sha "$IN47_PAY/file")
  in47_do_install 1.0.0 "$sha" "" bin demo none 15 0
  assert_eq 1 "$IN47_RC" 'a start test with an empty stdout fails'
  assert_contains 'release identity' "$IN47_ERR" 'the missing release identity is named'
  assert_contains 'publish exact version output' "$IN47_ERR" \
    'the missing release identity tells how to fix it'
  [[ ! -e $IN47_STORE/demo/current && ! -L $IN47_STORE/demo/current ]] || fail 'a failed first install made a current link'
  [[ ! -e $IN47_STORE/demo/1.0.0 ]] || fail 'a failed first install stored a version'
  in47_cleanup_fixture
}

# The root wrappers check their folders before they trust lib/. A root-owned sticky folder such as
# /private/tmp may be above the root, but never be the root itself; macOS stat must keep the sticky bit.
t_47_98() {
  local sticky=/tmp wrapper defs rc out
  [[ -d /private/tmp && ! -L /private/tmp ]] && sticky=/private/tmp
  for wrapper in ug-install-tool ug-tools ug-recover; do
    defs=$(/usr/bin/awk '
      /^w_[a-z_]+\(\) \{.*\}$/ { print; next }
      /^w_[a-z_]+\(\) \{/ { keep = 1 }
      keep { print }
      keep && /^}$/ { keep = 0 }
    ' "$UG_REPO_ROOT/core/bin/$wrapper") || fail "cannot read the $wrapper checks"
    rc=0
    out=$(/bin/bash -c "$defs"'
      expected_uid=0
      w_check_ancestors "$1"' _ "$sticky" 2>&1) || rc=$?
    assert_eq 0 "$rc" "$wrapper accepts the root-owned sticky folder $sticky above its root ($out)"
    rc=0
    out=$(/bin/bash -c "$defs"'
      expected_uid=0
      w_check_dir "$1"' _ "$sticky" 2>&1) || rc=$?
    assert_eq 77 "$rc" "$wrapper refuses the sticky folder $sticky as its own folder"
    assert_contains 'writable by' "$out" "$wrapper names the writable folder"
  done
}
