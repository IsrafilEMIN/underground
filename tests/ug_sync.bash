# shellcheck shell=bash

us_git() {
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=ug-test -c user.email=ug-test@example.invalid "$@"
}

us_fixture() {
  local line
  ug_mktemp_dir
  US_SRC=$UG_TMPDIR/src
  US_HOME=$UG_TMPDIR/home
  US_ROOT=$UG_TMPDIR/root
  US_AGENT=$UG_TMPDIR/agent
  US_STUBS=$UG_TMPDIR/stubs
  US_SOURCES=$US_HOME/.local/share/underground/sources
  mkdir -p "$US_SRC/host/bin" "$US_ROOT/code/bin" "$US_AGENT" "$US_STUBS" "${US_SOURCES%/*}" || fail 'cannot make the fixture dirs'
  cp "$UG_REPO_ROOT/host/bin/ug-sync" "$US_SRC/host/bin/ug-sync" &&
    cp -R "$UG_REPO_ROOT/host/lib" "$US_SRC/host/lib" || fail 'cannot copy ug-sync and its libraries'
  # root= moves to scratch so the unpack helper is a stub.
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == root=* ]] && line="root=$US_ROOT"
    printf '%s\n' "$line"
  done <"$UG_REPO_ROOT/host/facts" >"$US_SRC/host/facts" || fail 'cannot write the scratch facts'
  # sudo -n -u <agent> <unpack> <target>: record the user, run the helper as this user.
  cat >"$US_STUBS/sudo" <<EOF
#!/bin/sh
[ "\$1" = -n ] && [ "\$2" = -u ] || exit 1
printf '%s\n' "\$3" >>"$UG_TMPDIR/sudo.users"
shift 3
exec "\$@"
EOF
  cat >"$US_ROOT/code/bin/agent-unpack" <<EOF
#!/bin/sh
mkdir -p "$US_AGENT/\$1" && tar -xf - -C "$US_AGENT/\$1"
EOF
  chmod +x "$US_STUBS/sudo" "$US_ROOT/code/bin/agent-unpack"
}

us_repo() {
  local repo=$US_HOME/repos/alpha
  mkdir -p "$repo" || fail 'cannot make the source repo'
  printf 'committed\n' >"$repo/a.txt"
  us_git -C "$repo" init -q -b main && us_git -C "$repo" add a.txt && us_git -C "$repo" commit -q -m one ||
    fail 'cannot commit in the source repo'
  printf 'uncommitted\n' >"$repo/a.txt"
}

us_run() {
  us_rc=0
  HOME=$US_HOME PATH=$US_STUBS:/usr/bin:/bin "$US_SRC/host/bin/ug-sync" 2>"$UG_TMPDIR/err" || us_rc=$?
  us_err=$(cat "$UG_TMPDIR/err")
}

t_6_1() {
  us_fixture
  us_repo
  cat >"$US_SOURCES" <<'EOF'
~/repos/alpha apps/alpha
EOF
  us_run
  assert_eq 0 "$us_rc" "ug-sync with one good source exits 0 ($us_err)"
  assert_eq committed "$(cat "$US_AGENT/apps/alpha/a.txt" 2>/dev/null)" 'the agent target holds the committed file, not the working copy'
  assert_eq ugagent "$(cat "$UG_TMPDIR/sudo.users")" 'the unpack helper runs once, as the agent user'
  assert_contains 'ug-sync: synced ugagent:apps/alpha' "$us_err" 'the log names the synced target'
}

t_6_2() {
  us_fixture
  us_run
  assert_eq 1 "$us_rc" 'ug-sync with no sources file exits 1'
  assert_contains "no $US_SOURCES; run host/bin/ug-setup" "$us_err" 'the log names the missing sources file'
  assert_eq no "$([[ -e $UG_TMPDIR/sudo.users ]] && echo yes || echo no)" 'nothing is unpacked'
  : >"$US_SOURCES"
  us_run
  assert_eq 0 "$us_rc" "the same fixture with an empty sources file exits 0 ($us_err)"
}

t_6_3() {
  us_fixture
  local cfg=$US_HOME/repos/agent-config
  mkdir -p "$cfg/skills/digest" "$cfg/extensions"
  printf '# working rules\n- follow tests\n' >"$cfg/AGENTS.md"
  printf 'reply in lowercase\n' >"$cfg/RULES.md"
  printf '# Watchdog notes\nwatch comments\n' >"$cfg/WATCHDOG.md"
  printf 'memory:\n  backend: mnemopi\n' >"$cfg/config.yml"
  printf 'providers: {}\n' >"$cfg/models.yml"
  printf -- '---\nname: digest\ndescription: summarize articles\n---\n# Digest\n' >"$cfg/skills/digest/SKILL.md"
  printf 'export default function (pi) { pi.on("tool_call", () => undefined); }\n' >"$cfg/extensions/no-comments.ts"
  us_git -C "$cfg" init -q -b main && us_git -C "$cfg" add . && us_git -C "$cfg" commit -q -m init ||
    fail 'cannot commit agent-config fixture'
  cat >"$US_SOURCES" <<'EOF'
~/repos/agent-config .gemini/config/plugins/agent-config
EOF
  us_run
  assert_eq 0 "$us_rc" "ug-sync formats agent-config for agy ($us_err)"
  local out=$US_AGENT/.gemini/config/plugins/agent-config
  assert_eq agent-config "$(jq -r '.name' "$out/plugin.json")" 'plugin.json names agent-config'
  assert_contains 'follow tests' "$(cat "$out/rules/AGENTS.md")" 'rules/AGENTS.md includes AGENTS.md'
  assert_contains 'reply in lowercase' "$(cat "$out/rules/AGENTS.md")" 'rules/AGENTS.md includes RULES.md'
  assert_contains 'watch comments' "$(cat "$out/rules/AGENTS.md")" 'rules/AGENTS.md includes WATCHDOG.md'
  assert_eq yes "$([[ -f $out/skills/digest/SKILL.md ]] && echo yes || echo no)" 'skills are copied into the plugin'
  assert_eq yes "$([[ -f $out/extensions/no-comments.ts && -x $out/hooks/run-extensions.sh && -f $out/hooks.json ]] && echo yes || echo no)" 'extensions are wired through hooks.json'
  assert_contains "$US_ROOT/code/bin/agy-omp-ext-hook.mjs" "$(cat "$out/hooks/run-extensions.sh")" 'hook runner points at the root code dir'
  assert_eq no "$([[ -e $out/config.yml || -e $out/models.yml ]] && echo yes || echo no)" 'omp-only yaml configs are stripped'
}

t_6_4() {
  us_fixture
  local arkan=$US_HOME/repos/arkan
  mkdir -p "$arkan/.claude-plugin" "$arkan/skills/dream-review" "$arkan/agents"
  printf '{"name":"arkan","description":"skills plugin","author":{"name":"IsrafilEMIN"}}\n' >"$arkan/.claude-plugin/plugin.json"
  printf -- '---\nname: dream-review\ndescription: review dream proposals\n---\n# Dream review\n' >"$arkan/skills/dream-review/SKILL.md"
  printf -- '---\nname: verify-reader\ndescription: read-only source reader\ntools: read, grep, glob\nthinking-level: high\n---\n# Reader\n' >"$arkan/agents/verify-reader.md"
  us_git -C "$arkan" init -q -b main && us_git -C "$arkan" add . && us_git -C "$arkan" commit -q -m init ||
    fail 'cannot commit arkan fixture'
  cat >"$US_SOURCES" <<'EOF'
~/repos/arkan .gemini/config/plugins/arkan
EOF
  us_run
  assert_eq 0 "$us_rc" "ug-sync converts Claude-plugin repo for agy ($us_err)"
  local out=$US_AGENT/.gemini/config/plugins/arkan
  assert_eq arkan "$(jq -r '.name' "$out/plugin.json")" 'converted plugin.json keeps plugin name'
  assert_eq 1.0.0 "$(jq -r '.version' "$out/plugin.json")" 'converted plugin.json defaults missing version'
  assert_eq yes "$([[ -f $out/skills/dream-review/SKILL.md ]] && echo yes || echo no)" 'converted plugin keeps skills'
  assert_contains $'tools:\n  - read_file\n  - run_command' "$(cat "$out/agents/verify-reader.md")" 'agent tools string converts to agy YAML list'
  assert_contains 'commandExecutionPolicy: sandbox' "$(cat "$out/agents/verify-reader.md")" 'read-only agent defaults to sandbox policy'
  assert_contains 'model: pro' "$(cat "$out/agents/verify-reader.md")" 'high thinking-level maps to model pro'
  [[ $(cat "$out/agents/verify-reader.md") != *'thinking-level:'* ]] || fail 'unknown thinking-level field should be removed'
  assert_eq no "$([[ -e $out/.claude-plugin ]] && echo yes || echo no)" '.claude-plugin metadata dir is stripped'
}
