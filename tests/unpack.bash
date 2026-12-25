# shellcheck shell=bash

up_setup() {
  ug_mktemp_dir
  UP_HOME=$UG_TMPDIR/box/home
  UP_REPO=$UG_TMPDIR/repo
  mkdir -p "$UP_HOME" "$UP_REPO" || fail 'cannot make the scratch home and repo'
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$UG_TMPDIR/agent-unpack" AGENT_HOME="$UP_HOME"
  ug_shared_programs "$UG_TMPDIR"
  chmod +x "$UG_TMPDIR/agent-unpack" || fail 'cannot make agent-unpack executable'
  up_git init -q || fail 'cannot init the scratch repo'
}

up_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$UP_REPO" \
    -c user.name=ug -c user.email=ug@example.invalid -c commit.gpgsign=false "$@"
}

up_put() {
  mkdir -p "$(dirname "$UP_REPO/$1")" && printf '%s\n' "$2" >"$UP_REPO/$1" || fail "cannot write $1"
}

up_commit() {
  up_git add -A && up_git commit -q -m "$1" || fail "cannot commit $1"
  up_git archive --format=tar HEAD >"$UG_TMPDIR/$1.tar" || fail "cannot archive $1"
}

unpack() {
  up_rc=0
  "$UG_TMPDIR/agent-unpack" "$1" <"$2" 2>"$UG_TMPDIR/err" || up_rc=$?
  up_err=$(cat "$UG_TMPDIR/err")
}

up_names() {
  (cd "$1" && find . -mindepth 1 ! -name .ug-names -print | LC_ALL=C sort)
}

up_lines() {
  printf '%s\n' "$@"
}

t_2_1() {
  up_setup
  up_put README.md 'agent readme'
  up_put bin/tool 'echo tool'
  up_commit first
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "first unpack exits 0 ($up_err)"
  assert_eq "$(up_lines ./README.md ./bin ./bin/tool)" "$(up_names "$UP_HOME/apps/alpha")" \
    'the target holds exactly the files of the commit'
  assert_eq 'agent readme' "$(cat "$UP_HOME/apps/alpha/README.md")" 'README.md has the committed content'
  assert_eq 'echo tool' "$(cat "$UP_HOME/apps/alpha/bin/tool")" 'bin/tool has the committed content'
}

t_2_2() {
  up_setup
  up_put a.txt 'a one'
  up_put b.txt 'b one'
  up_put lib/c.txt 'c one'
  up_commit first
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "first unpack exits 0 ($up_err)"
  assert_eq "$(up_lines ./a.txt ./b.txt ./lib ./lib/c.txt)" "$(up_names "$UP_HOME/apps/alpha")" \
    'the first commit is unpacked'
  up_git rm -q b.txt || fail 'cannot remove b.txt'
  up_put a.txt 'a two'
  up_put lib/c.txt 'c two'
  up_commit second
  unpack apps/alpha "$UG_TMPDIR/second.tar"
  assert_eq 0 "$up_rc" "second unpack exits 0 ($up_err)"
  assert_eq "$(up_lines ./a.txt ./lib ./lib/c.txt)" "$(up_names "$UP_HOME/apps/alpha")" \
    'b.txt removed by the second commit is gone from the target'
  assert_eq 'a two' "$(cat "$UP_HOME/apps/alpha/a.txt")" 'a.txt has the new content'
  assert_eq 'c two' "$(cat "$UP_HOME/apps/alpha/lib/c.txt")" 'lib/c.txt has the new content'
}

t_2_3() {
  local dest
  up_setup
  dest=$UP_HOME/apps/alpha
  mkdir -p "$dest/notes" || fail 'cannot seed the target'
  printf 'agent memory\n' >"$dest/MEMORY.md"
  printf 'agent note\n' >"$dest/notes/today.md"
  up_put a.txt 'a one'
  up_put b.txt 'b one'
  up_commit first
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "first unpack exits 0 ($up_err)"
  up_git rm -q b.txt || fail 'cannot remove b.txt'
  up_commit second
  unpack apps/alpha "$UG_TMPDIR/second.tar"
  assert_eq 0 "$up_rc" "second unpack exits 0 ($up_err)"
  assert_eq "$(up_lines ./MEMORY.md ./a.txt ./notes ./notes/today.md)" "$(up_names "$dest")" \
    'the seeded agent files stay next to the unpacked files'
  assert_eq 'agent memory' "$(cat "$dest/MEMORY.md")" 'MEMORY.md keeps its content'
  assert_eq 'agent note' "$(cat "$dest/notes/today.md")" 'notes/today.md keeps its content'
}

t_2_4() {
  local listing
  up_setup
  up_put .gitignore 'scratch/'
  up_put .plugin-data/plugin.json '{"name":"alpha"}'
  up_put README.md 'agent readme'
  up_commit first
  listing=$(tar -tf "$UG_TMPDIR/first.tar") || fail 'cannot list the archive'
  assert_contains $'\n.gitignore\n' $'\n'"$listing"$'\n' 'the archive lists .gitignore'
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "unpack exits 0 ($up_err)"
  assert_eq "$(up_lines ./.plugin-data ./.plugin-data/plugin.json ./README.md)" \
    "$(up_names "$UP_HOME/apps/alpha")" '.plugin-data is copied and .gitignore is not'
  assert_eq '{"name":"alpha"}' "$(cat "$UP_HOME/apps/alpha/.plugin-data/plugin.json")" \
    '.plugin-data/plugin.json has the committed content'
}

t_2_5() {
  local before empty_tree
  up_setup
  up_put a.txt 'a one'
  up_commit first
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "a non-empty archive is unpacked ($up_err)"
  before=$(tree_digest "$UP_HOME/apps/alpha")
  empty_tree=$(up_git mktree </dev/null) || fail 'cannot make an empty tree'
  up_git archive --format=tar "$empty_tree" >"$UG_TMPDIR/empty.tar" || fail 'cannot archive the empty tree'
  unpack apps/alpha "$UG_TMPDIR/empty.tar"
  [[ $up_rc != 0 ]] || fail 'an empty archive exits 0'
  assert_contains 'empty archive' "$up_err" 'stderr says the archive is empty'
  assert_eq "$before" "$(tree_digest "$UP_HOME/apps/alpha")" 'an empty archive leaves the target unchanged'
}

t_2_6() {
  local before size
  up_setup
  up_put a.txt 'a one'
  up_put b.txt 'b one'
  up_commit first
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "the whole archive is unpacked ($up_err)"
  up_put a.txt 'a two'
  head -c 20000 /dev/zero | tr '\0' x >"$UP_REPO/b.txt"
  up_commit second
  before=$(tree_digest "$UP_HOME/apps/alpha")
  size=$(wc -c <"$UG_TMPDIR/second.tar") || fail 'cannot size the archive'
  head -c $((size / 2)) "$UG_TMPDIR/second.tar" >"$UG_TMPDIR/damaged.tar"
  unpack apps/alpha "$UG_TMPDIR/damaged.tar"
  [[ $up_rc != 0 ]] || fail 'a damaged archive exits 0'
  assert_eq "$before" "$(tree_digest "$UP_HOME/apps/alpha")" 'a damaged archive leaves the target unchanged'
}

t_2_7() {
  local before target
  up_setup
  up_put a.txt 'a one'
  up_commit first
  before=$(tree_digest "$UG_TMPDIR/box")
  for target in .. ../escape apps/../../escape /tmp/escape "$UG_TMPDIR/box/escape"; do
    unpack "$target" "$UG_TMPDIR/first.tar"
    assert_eq 1 "$up_rc" "target $target is refused"
    assert_contains "refused target $target" "$up_err" "stderr names the refused target $target"
    assert_eq "$before" "$(tree_digest "$UG_TMPDIR/box")" "target $target creates nothing"
  done
  unpack apps/alpha "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "the good target apps/alpha is unpacked ($up_err)"
  assert_eq 'a one' "$(cat "$UP_HOME/apps/alpha/a.txt")" 'the good target gets the committed file'
}

place() {
  up_rc=0
  "$UG_TMPDIR/agent-unpack" --place <"$1" 2>"$UG_TMPDIR/err" || up_rc=$?
  up_err=$(cat "$UG_TMPDIR/err")
}

t_2_8() {
  local data
  up_setup
  data=$UP_HOME/personal-agent/personal-finance
  mkdir -p "$data/receipts" || fail 'cannot seed the agent data'
  printf 'receipt\n' >"$data/receipts/a.jpg"
  printf 'local notes\n' >"$UP_HOME/personal-agent/notes.md"
  up_put .agents/AGENTS.md 'global rules'
  up_put personal-agent/AGENTS.md 'index one'
  up_put personal-agent/personal-finance/AGENTS.md 'receipts one'
  up_commit first
  place "$UG_TMPDIR/first.tar"
  assert_eq 0 "$up_rc" "the first placement exits 0 ($up_err)"
  assert_eq 'global rules' "$(cat "$UP_HOME/.agents/AGENTS.md")" '.agents/AGENTS.md is placed'
  assert_eq 'receipts one' "$(cat "$data/AGENTS.md")" 'a nested AGENTS.md is placed'
  assert_eq 'receipt' "$(cat "$data/receipts/a.jpg")" 'agent data next to a placed file stays'
  assert_eq 'local notes' "$(cat "$UP_HOME/personal-agent/notes.md")" 'agent files next to a placed file stay'
  assert_eq no "$([[ -w $data/AGENTS.md ]] && echo yes || echo no)" 'a placed file is read-only'
  up_git rm -q personal-agent/personal-finance/AGENTS.md || fail 'cannot remove the nested AGENTS.md'
  up_put personal-agent/AGENTS.md 'index two'
  up_commit second
  place "$UG_TMPDIR/second.tar"
  assert_eq 0 "$up_rc" "the second placement exits 0 ($up_err)"
  assert_eq 'index two' "$(cat "$UP_HOME/personal-agent/AGENTS.md")" 'a read-only placed file gets the new content'
  assert_eq no "$([[ -e $data/AGENTS.md ]] && echo yes || echo no)" 'a file removed from the commit is removed'
  assert_eq 'receipt' "$(cat "$data/receipts/a.jpg")" 'the agent data folder survives the removal'
  assert_eq "$(up_lines .agents/AGENTS.md personal-agent/AGENTS.md)" "$(cat "$UP_HOME/.ug-placed")" \
    'the manifest lists the placed files'
}

t_2_9() {
  local before
  up_setup
  mkdir -p "$UP_HOME/outside" "$UP_HOME/work/AGENTS.md" || fail 'cannot seed the home'
  ln -s "$UP_HOME/outside" "$UP_HOME/linked" || fail 'cannot make the symlink'
  up_put linked/AGENTS.md 'through a symlink'
  up_put good/AGENTS.md 'good'
  up_commit symlinked
  up_git rm -q -r linked || fail 'cannot remove linked'
  up_put work/AGENTS.md 'onto a folder'
  up_commit folder
  : >"$UP_HOME/.ug-place.lock"
  before=$(tree_digest "$UG_TMPDIR/box")
  place "$UG_TMPDIR/symlinked.tar"
  assert_eq 1 "$up_rc" 'a path through a symlink is refused'
  assert_contains 'is a symlink, so nothing changed' "$up_err" 'stderr names the symlink'
  place "$UG_TMPDIR/folder.tar"
  assert_eq 1 "$up_rc" 'a file onto a folder is refused'
  assert_contains 'the destination is a folder or a symlink' "$up_err" 'stderr names the folder'
  assert_eq "$before" "$(tree_digest "$UG_TMPDIR/box")" 'a refused placement changes nothing'
}

t_2_10() {
  local script
  up_setup
  script=$'#!/bin/sh\necho run'
  up_put scripts/run.sh "$script"
  chmod 755 "$UP_REPO/scripts/run.sh" || fail 'cannot make scripts/run.sh executable'
  up_put scripts/other.sh 'echo other'
  up_put scripts/lib.sh 'echo lib'
  up_put README.md 'agent readme'
  up_commit executable
  assert_eq 100755 "$(up_git ls-tree HEAD scripts/run.sh | awk '{print $1}')" \
    'the commit records scripts/run.sh executable'
  place "$UG_TMPDIR/executable.tar"
  assert_eq 0 "$up_rc" "the first placement exits 0 ($up_err)"
  assert_eq 555 "$(ug_mode "$UP_HOME/scripts/run.sh")" 'an executable file is placed mode 555'
  assert_eq 444 "$(ug_mode "$UP_HOME/scripts/other.sh")" 'a non-executable script is placed mode 444'
  assert_eq 444 "$(ug_mode "$UP_HOME/scripts/lib.sh")" 'an ordinary file is placed mode 444'
  assert_eq 444 "$(ug_mode "$UP_HOME/README.md")" 'a top-level ordinary file is placed mode 444'
  assert_eq "$script" "$(cat "$UP_HOME/scripts/run.sh")" 'the executable file keeps its content'
  chmod 644 "$UP_REPO/scripts/run.sh" || fail 'cannot clear the executable bit of scripts/run.sh'
  chmod 755 "$UP_REPO/scripts/other.sh" || fail 'cannot make scripts/other.sh executable'
  up_put scripts/lib.sh 'echo lib two'
  up_commit modes
  place "$UG_TMPDIR/modes.tar"
  assert_eq 0 "$up_rc" "the second placement exits 0 ($up_err)"
  assert_eq 444 "$(ug_mode "$UP_HOME/scripts/run.sh")" 'a file that lost its executable bit is placed mode 444'
  assert_eq 555 "$(ug_mode "$UP_HOME/scripts/other.sh")" 'a file that gained its executable bit is placed mode 555'
  assert_eq 444 "$(ug_mode "$UP_HOME/scripts/lib.sh")" 'an updated ordinary file stays mode 444'
}

t_2_11() {
  up_fixture
  up_put 'Library/My Notes/info.txt' 'spaced file'
  up_commit spaced
  place "$UG_TMPDIR/spaced.tar"
  assert_eq 0 "$up_rc" "agent-unpack --place accepts spaces inside names ($up_err)"
  assert_eq 'spaced file' "$(cat "$UP_HOME/Library/My Notes/info.txt" 2>/dev/null)" 'the file with a space in its path is placed'
  assert_eq 444 "$(ug_mode "$UP_HOME/Library/My Notes/info.txt")" 'the spaced file is placed read-only'
}
