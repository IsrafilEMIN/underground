# shellcheck shell=bash

cs_mode() {
  /usr/bin/stat -f '%Lp' "$CS_HOME/$1"
}

cs_manifest_get() {
  /usr/bin/ruby -rjson -e 'd = JSON.parse(File.read(ARGV[0])); print d[ARGV[1]]' \
    "$CS_HOME/.ug-config-state.json" "$1"
}

cs_manifest_entry() {
  /usr/bin/ruby -rjson -e '
    d = JSON.parse(File.read(ARGV[0]))
    entry = d["files"][ARGV[1]]
    print entry ? entry[ARGV[2]] : ""
  ' "$CS_HOME/.ug-config-state.json" "$1" "$2"
}

cs_src() {
  local rel=$1 text=$2
  mkdir -p "$CS_SRC/$(dirname "$rel")" || fail "cannot make the source dir for $rel"
  printf '%s' "$text" >"$CS_SRC/$rel" || fail "cannot write $rel"
}

cs_payload() {
  local out=$1 commit=$2 notices=$3 executable=$4
  shift 4
  /usr/bin/ruby -rjson -rbase64 -e '
    out, commit, notices, executable, *pairs = ARGV
    files = {}
    pairs.each do |pair|
      rel, src = pair.split("=", 2)
      files[rel] = Base64.strict_encode64(File.binread(src))
    end
    File.write(out, JSON.generate(
      "commit" => commit,
      "files" => files,
      "notices" => JSON.parse(notices),
      "executable" => JSON.parse(executable)
    ))
  ' "$out" "$commit" "$notices" "$executable" "$@" || fail "cannot write payload $out"
}

cs_run() {
  local payload=$1 rc=0
  shift
  env -i PATH=/usr/bin:/bin HOME="$CS_HOME" "$CS_BIN/agent-unpack" --compiled "$@" \
    <"$payload" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  CS_RC=$rc
  CS_OUT=$(cat "$UG_TMPDIR/out")
  CS_ERR=$(cat "$UG_TMPDIR/err")
}

cs_check() {
  local rc=0
  env -i PATH=/usr/bin:/bin HOME="$CS_HOME" "$CS_BIN/agent-check" --check \
    >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || rc=$?
  CS_RC=$rc
  CS_OUT=$(cat "$UG_TMPDIR/out")
  CS_ERR=$(cat "$UG_TMPDIR/err")
}

cs_fixture() {
  ug_mktemp_dir
  CS_HOME=$UG_TMPDIR/home
  CS_BIN=$UG_TMPDIR/bin
  CS_SRC=$UG_TMPDIR/src
  mkdir -p "$CS_HOME" "$CS_BIN" "$CS_SRC" || fail 'cannot make the config state fixture'
  render "$UG_REPO_ROOT/host/agent/agent-unpack" "$CS_BIN/agent-unpack" AGENT_HOME="$CS_HOME" ||
    fail 'cannot render agent-unpack'
  cp "$UG_REPO_ROOT/host/agent/config-state.rb" "$CS_BIN/config-state.rb" ||
    fail 'cannot copy config-state.rb'
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$CS_BIN/agent-check" ||
    fail 'cannot copy agent-check'
  chmod +x "$CS_BIN/agent-unpack" "$CS_BIN/agent-check" || fail 'cannot make helpers executable'
  : >"$CS_HOME/.ug-place.lock"
  mkdir -p "$CS_HOME/notes" "$CS_HOME/.agents" || fail 'cannot make the scratch home dirs'
  printf 'unmanaged\n' >"$CS_HOME/notes/keep.txt"
  printf 'local agent note\n' >"$CS_HOME/.agents/local.md"
}

t_23_10() {
  local before rel
  cs_fixture

  cs_src .omp/agent/config.yml $'modelRoles:\n  default: a\n'
  cs_src .claude/settings.json $'{"model":"a"}\n'
  cs_src .agents/AGENTS.md $'rules a\n'
  cs_src .agents/OLD.md $'old\n'
  cs_src .claude/CLAUDE.md $'claude a\n'
  cs_src bin/tool $'#!/bin/sh\necho a\n'
  cs_payload "$UG_TMPDIR/a.json" commit-a '[]' '["bin/tool"]' \
    ".omp/agent/config.yml=$CS_SRC/.omp/agent/config.yml" \
    ".claude/settings.json=$CS_SRC/.claude/settings.json" \
    ".agents/AGENTS.md=$CS_SRC/.agents/AGENTS.md" \
    ".agents/OLD.md=$CS_SRC/.agents/OLD.md" \
    ".claude/CLAUDE.md=$CS_SRC/.claude/CLAUDE.md" \
    "bin/tool=$CS_SRC/bin/tool"
  cs_run "$UG_TMPDIR/a.json"
  assert_eq 0 "$CS_RC" "clean compiled install exits 0 ($CS_ERR)"
  assert_eq 'modelRoles:
  default: a' "$(cat "$CS_HOME/.omp/agent/config.yml")" 'the clean install writes the compiled yaml'
  assert_eq '{"model":"a"}' "$(cat "$CS_HOME/.claude/settings.json")" 'the clean install writes the compiled json'
  assert_eq 600 "$(cs_mode .omp/agent/config.yml)" 'a compiled file is mode 0600'
  assert_eq 700 "$(cs_mode bin/tool)" 'a compiled executable is mode 0700'
  assert_eq 600 "$(cs_mode .ug-config-state.json)" 'the manifest is mode 0600'
  assert_eq commit-a "$(cs_manifest_get commit)" 'the manifest records the compiled commit'
  assert_eq "$(_ug_sha256 <"$CS_HOME/.omp/agent/config.yml")" \
    "$(cs_manifest_entry .omp/agent/config.yml sha256)" 'the manifest records the file sha256'
  assert_eq 0600 "$(cs_manifest_entry .omp/agent/config.yml mode)" 'the manifest records the file mode'
  assert_eq 0700 "$(cs_manifest_entry bin/tool mode)" 'the manifest records the executable mode'
  assert_eq unmanaged "$(cat "$CS_HOME/notes/keep.txt")" 'the clean install keeps unmanaged files'

  cs_check
  assert_eq 0 "$CS_RC" "agent-check --check exits 0 on a clean install ($CS_ERR)"
  assert_eq '' "$CS_OUT" 'agent-check --check is quiet on a clean install'
  assert_eq '' "$CS_ERR" 'agent-check --check writes no stderr on a clean install'

  cs_src .omp/agent/config.yml $'modelRoles:\n  default: b\n'
  cs_payload "$UG_TMPDIR/b.json" commit-b '[]' '["bin/tool"]' \
    ".omp/agent/config.yml=$CS_SRC/.omp/agent/config.yml" \
    ".claude/settings.json=$CS_SRC/.claude/settings.json" \
    ".agents/AGENTS.md=$CS_SRC/.agents/AGENTS.md" \
    ".agents/OLD.md=$CS_SRC/.agents/OLD.md" \
    ".claude/CLAUDE.md=$CS_SRC/.claude/CLAUDE.md" \
    "bin/tool=$CS_SRC/bin/tool"
  cs_run "$UG_TMPDIR/b.json"
  assert_eq 0 "$CS_RC" "a clean compiled update exits 0 ($CS_ERR)"
  assert_eq 'modelRoles:
  default: b' "$(cat "$CS_HOME/.omp/agent/config.yml")" 'the clean update writes the new compiled file'
  assert_eq commit-b "$(cs_manifest_get commit)" 'the manifest records the updated commit'

  printf '{"model":"local-secret-value"}\n' >"$CS_HOME/.claude/settings.json"
  printf 'rules local\n' >"$CS_HOME/.agents/AGENTS.md"
  chmod 644 "$CS_HOME/.claude/CLAUDE.md"
  mv "$CS_HOME/bin/tool" "$UG_TMPDIR/tool.away"
  cs_check
  assert_eq 0 "$CS_RC" "agent-check --check exits 0 with drift warnings ($CS_ERR)"
  assert_contains 'the compiled config .claude/settings.json differs from the manifest' "$CS_OUT" \
    'the check reports changed content'
  assert_contains 'the compiled config .agents/AGENTS.md differs from the manifest' "$CS_OUT" \
    'the check reports another changed file'
  assert_contains 'the compiled config bin/tool is missing' "$CS_OUT" 'the check reports a missing file'
  assert_contains 'the compiled config .claude/CLAUDE.md has mode 0644, not 0600' "$CS_OUT" \
    'the check reports a mode drift'
  [[ $CS_OUT != *local-secret-value* ]] || fail 'the drift check printed a local secret value'

  printf 'private: local\n' >"$CS_HOME/.omp/agent/private.yml"
  chmod 600 "$CS_HOME/.omp/agent/private.yml"
  cs_src .omp/agent/config.yml $'modelRoles:\n  default: c\n'
  cs_src .claude/settings.json $'{"model":"compiled-c"}\n'
  cs_src .agents/AGENTS.md $'rules c\n'
  cs_src .omp/agent/private.yml $'private: compiled\n'
  cs_src bin/tool $'#!/bin/sh\necho c\n'
  cs_payload "$UG_TMPDIR/c.json" commit-c '["models.yml: modelRoles.default differs from placed (edit models.yml)"]' '["bin/tool"]' \
    ".omp/agent/config.yml=$CS_SRC/.omp/agent/config.yml" \
    ".claude/settings.json=$CS_SRC/.claude/settings.json" \
    ".agents/AGENTS.md=$CS_SRC/.agents/AGENTS.md" \
    ".claude/CLAUDE.md=$CS_SRC/.claude/CLAUDE.md" \
    ".omp/agent/private.yml=$CS_SRC/.omp/agent/private.yml" \
    "bin/tool=$CS_SRC/bin/tool"
  before=$(tree_digest "$CS_HOME")
  cs_run "$UG_TMPDIR/c.json" --adopt
  assert_eq 0 "$CS_RC" "the adopt preview exits 0 ($CS_ERR)"
  assert_contains 'adopt .claude/settings.json: content differs from manifest' "$CS_OUT" \
    'the preview lists one drifted file'
  assert_contains 'adopt .agents/AGENTS.md: content differs from manifest' "$CS_OUT" \
    'the preview lists another drifted file'
  assert_contains 'adopt bin/tool: missing from placed' "$CS_OUT" 'the preview lists a missing file'
  assert_contains 'adopt .claude/CLAUDE.md: mode is 0644, not 0600' "$CS_OUT" \
    'the preview lists a mode drift'
  assert_contains 'adopt .omp/agent/private.yml: existing file is not in manifest' "$CS_OUT" \
    'the preview lists an unmanaged collision'
  assert_contains 'update .omp/agent/config.yml' "$CS_OUT" 'the preview lists a clean update'
  assert_contains 'remove .agents/OLD.md' "$CS_OUT" 'the preview lists a clean removal'
  assert_eq "$before" "$(tree_digest "$CS_HOME")" 'the adopt preview writes nothing'

  cs_run "$UG_TMPDIR/c.json"
  assert_eq 1 "$CS_RC" 'a compiled update with conflicts exits nonzero'
  assert_contains 'conflict .claude/settings.json' "$CS_ERR" 'stderr names the first drifted file'
  assert_contains 'conflict .agents/AGENTS.md' "$CS_ERR" 'stderr names the second drifted file'
  assert_eq '{"model":"local-secret-value"}' "$(cat "$CS_HOME/.claude/settings.json")" \
    'the normal update preserves a drifted file'
  assert_eq 'rules local' "$(cat "$CS_HOME/.agents/AGENTS.md")" 'the normal update preserves another drifted file'
  assert_eq 'private: local' "$(cat "$CS_HOME/.omp/agent/private.yml")" 'the normal update preserves an unmanaged file'
  assert_eq 644 "$(cs_mode .claude/CLAUDE.md)" 'the normal update preserves a mode drift'
  [[ ! -e $CS_HOME/bin/tool ]] || fail 'the normal update recreated a missing drifted file'
  assert_eq 'modelRoles:
  default: c' "$(cat "$CS_HOME/.omp/agent/config.yml")" 'the normal update still writes clean changes'
  [[ ! -e $CS_HOME/.agents/OLD.md ]] || fail 'the normal update did not remove a clean old managed file'
  assert_eq unmanaged "$(cat "$CS_HOME/notes/keep.txt")" 'the normal update keeps unmanaged files'
  assert_eq 'local agent note' "$(cat "$CS_HOME/.agents/local.md")" 'the normal update keeps an unmanaged agent file'
  assert_eq commit-c "$(cs_manifest_get commit)" 'the manifest records the new commit during conflicts'

  cs_check
  assert_contains 'the compiled config .claude/settings.json differs from the manifest' "$CS_OUT" \
    'the check still reports the preserved drift'
  assert_contains 'models.yml: modelRoles.default differs from placed (edit models.yml)' "$CS_OUT" \
    'the check reports the fallback notice from the manifest'
  [[ $CS_OUT != *local-secret-value* ]] || fail 'the post-conflict check printed a local secret value'

  cs_run "$UG_TMPDIR/c.json" --accept .claude/settings.json
  assert_eq 0 "$CS_RC" "accepting one drifted file exits 0 ($CS_ERR)"
  assert_eq '{"model":"compiled-c"}' "$(cat "$CS_HOME/.claude/settings.json")" \
    'accept overwrites the named drifted file'
  assert_eq "$(_ug_sha256 <"$CS_HOME/.claude/settings.json")" \
    "$(cs_manifest_entry .claude/settings.json sha256)" 'accept updates the manifest sha256'
  assert_eq 'rules local' "$(cat "$CS_HOME/.agents/AGENTS.md")" \
    'accept leaves another drifted file untouched'
  assert_eq 'private: local' "$(cat "$CS_HOME/.omp/agent/private.yml")" \
    'accept leaves an unmanaged file untouched'
  [[ ! -e $CS_HOME/bin/tool ]] || fail 'accept wrote a different missing file'

  cs_run "$UG_TMPDIR/c.json" --accept .agents/AGENTS.md
  assert_eq 0 "$CS_RC" "accepting the second drifted file exits 0 ($CS_ERR)"
  assert_eq 'rules c' "$(cat "$CS_HOME/.agents/AGENTS.md")" 'accept overwrites the second drifted file'
  assert_eq '{"model":"compiled-c"}' "$(cat "$CS_HOME/.claude/settings.json")" \
    'accepting the second file keeps the first accepted file'

  cs_run "$UG_TMPDIR/c.json" --accept .omp/agent/private.yml
  assert_eq 0 "$CS_RC" "accepting an unmanaged collision exits 0 ($CS_ERR)"
  assert_eq 'private: compiled' "$(cat "$CS_HOME/.omp/agent/private.yml")" \
    'accept overwrites the named unmanaged file'
  assert_eq 600 "$(cs_mode .omp/agent/private.yml)" 'the accepted file gets mode 0600'

  cs_run "$UG_TMPDIR/c.json" --accept bin/tool
  assert_eq 0 "$CS_RC" "accepting a missing file exits 0 ($CS_ERR)"
  assert_eq '#!/bin/sh
echo c' "$(cat "$CS_HOME/bin/tool")" 'accept recreates the missing file'
  assert_eq 700 "$(cs_mode bin/tool)" 'the recreated executable gets mode 0700'

  cs_run "$UG_TMPDIR/c.json" --accept .claude/CLAUDE.md
  assert_eq 0 "$CS_RC" "accepting a mode drift exits 0 ($CS_ERR)"
  assert_eq 600 "$(cs_mode .claude/CLAUDE.md)" 'accept repairs the mode drift'

  cs_check
  assert_eq 0 "$CS_RC" "agent-check --check exits 0 after all accepts ($CS_ERR)"
  assert_eq 'models.yml: modelRoles.default differs from placed (edit models.yml)' "$CS_OUT" \
    'only the stored fallback notice remains after all accepts'

  for rel in '../escape' '/tmp/escape' 'a/../b' '.git/config' '.ug-hidden'; do
    cs_payload "$UG_TMPDIR/bad.json" commit-d '[]' '[]' "$rel=$CS_SRC/.omp/agent/config.yml"
    before=$(tree_digest "$CS_HOME")
    cs_run "$UG_TMPDIR/bad.json"
    assert_eq 1 "$CS_RC" "the unsafe path $rel is refused"
    assert_contains 'unsafe path' "$CS_ERR" "stderr names the unsafe path $rel"
    assert_eq "$before" "$(tree_digest "$CS_HOME")" "the unsafe path $rel changes nothing"
  done

  mkdir -p "$UG_TMPDIR/outside" || fail 'cannot make the outside dir'
  ln -s "$UG_TMPDIR/outside" "$CS_HOME/.agents/linkdir" || fail 'cannot make the symlink fixture'
  cs_payload "$UG_TMPDIR/link.json" commit-d '[]' '[]' \
    ".agents/linkdir/escape.yml=$CS_SRC/.omp/agent/config.yml"
  before=$(tree_digest "$CS_HOME")
  cs_run "$UG_TMPDIR/link.json"
  assert_eq 1 "$CS_RC" 'a path through a symlink is refused'
  assert_contains 'symlink' "$CS_ERR" 'stderr names the symlink'
  [[ ! -e $UG_TMPDIR/outside/escape.yml ]] || fail 'the symlink path wrote outside the home'
  assert_eq "$before" "$(tree_digest "$CS_HOME")" 'the symlink refusal changes nothing'
}

t_23_11() {
  local before notices

  cs_fixture
  mkdir -p "$CS_HOME/.omp/agent" "$CS_HOME/.config/opencode" ||
    fail 'cannot make the placed config dirs'
  printf '%s' $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: 262144\n        maxTokens: 8192\n      - id: removed-model\n        contextWindow: 65536\n        maxTokens: 1024\n' \
    >"$CS_HOME/.omp/agent/models.yml" || fail 'cannot write the placed omp models'
  printf '%s' $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":131072}}}}}}\n' \
    >"$CS_HOME/.config/opencode/opencode.jsonc" || fail 'cannot write the placed opencode config'
  cs_src .omp/agent/models.yml $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: 1048576\n        maxTokens: 16384\n'
  cs_src .config/opencode/opencode.jsonc $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":1048576,"output":16384}}}}}}\n'
  notices='["model limit strata/engine-model maxTokens=16384 (models.yml)","model limit strata/engine-model contextWindow=1048576 (engine)","model limit strata/removed-model maxTokens=2048 (models.yml)"]'
  cs_payload "$UG_TMPDIR/limits.json" commit-limits "$notices" '[]' \
    ".omp/agent/models.yml=$CS_SRC/.omp/agent/models.yml" \
    ".config/opencode/opencode.jsonc=$CS_SRC/.config/opencode/opencode.jsonc"
  before=$(tree_digest "$CS_HOME")
  cs_run "$UG_TMPDIR/limits.json" --adopt
  assert_eq 0 "$CS_RC" "the limit preview without a manifest exits 0 ($CS_ERR)"
  assert_contains 'adopt .omp/agent/models.yml: existing file is not in manifest' "$CS_OUT" \
    'the limit preview lists the placed omp models file'
  assert_contains 'adopt .config/opencode/opencode.jsonc: existing file is not in manifest' "$CS_OUT" \
    'the limit preview lists the placed opencode config'
  assert_contains 'model limit .omp/agent/models.yml strata/engine-model contextWindow=262144 -> 1048576 (engine)' "$CS_OUT" \
    'the preview reports the omp engine context change'
  assert_contains 'model limit .omp/agent/models.yml strata/engine-model maxTokens=8192 -> 16384 (models.yml)' "$CS_OUT" \
    'the preview reports the omp models.yml maxTokens change'
  assert_contains 'model limit .config/opencode/opencode.jsonc strata/engine-model contextWindow=131072 -> 1048576 (engine)' "$CS_OUT" \
    'the preview reports the opencode engine context change'
  assert_contains 'model limit .config/opencode/opencode.jsonc strata/engine-model maxTokens=unset -> 16384 (models.yml)' "$CS_OUT" \
    'the preview reports the opencode output limit change from unset'
  [[ $CS_OUT != *removed-model* ]] || fail 'the preview reported a model the compiler does not render'
  assert_eq "$before" "$(tree_digest "$CS_HOME")" 'the limit preview writes nothing'
  cs_run "$UG_TMPDIR/limits.json"
  assert_eq 1 "$CS_RC" 'the normal limit sync conflicts with placed files'
  [[ $CS_OUT != *'model limit'* ]] || fail 'the normal sync reported limits for preserved conflicts'
  grep -q 'maxTokens: 8192' "$CS_HOME/.omp/agent/models.yml" ||
    fail 'the conflict overwrote the placed omp models'
  assert_eq 131072 "$(jq -r '.providers.strata.models["engine-model"].limit.context' "$CS_HOME/.config/opencode/opencode.jsonc")" \
    'the conflict overwrote the placed opencode limits'

  cs_fixture
  cs_src .omp/agent/models.yml $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: 1048576\n        maxTokens: 16384\n'
  cs_src .config/opencode/opencode.jsonc $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":1048576,"output":16384}}}}}}\n'
  notices='["model limit strata/engine-model maxTokens=16384 (models.yml)","model limit strata/engine-model contextWindow=1048576 (engine)"]'
  cs_payload "$UG_TMPDIR/limits-a.json" commit-a "$notices" '[]' \
    ".omp/agent/models.yml=$CS_SRC/.omp/agent/models.yml" \
    ".config/opencode/opencode.jsonc=$CS_SRC/.config/opencode/opencode.jsonc"
  cs_run "$UG_TMPDIR/limits-a.json"
  assert_eq 0 "$CS_RC" "a fresh limit sync exits 0 ($CS_ERR)"
  [[ $CS_OUT != *'model limit'* ]] || fail 'a fresh sync reported model limits without placed files'
  cs_src .omp/agent/models.yml $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: 1048576\n        maxTokens: 32768\n'
  cs_src .config/opencode/opencode.jsonc $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":1048576,"output":32768}}}}}}\n'
  notices='["model limit strata/engine-model maxTokens=32768 (models.yml)","model limit strata/engine-model contextWindow=1048576 (engine)"]'
  cs_payload "$UG_TMPDIR/limits-b.json" commit-b "$notices" '[]' \
    ".omp/agent/models.yml=$CS_SRC/.omp/agent/models.yml" \
    ".config/opencode/opencode.jsonc=$CS_SRC/.config/opencode/opencode.jsonc"
  cs_run "$UG_TMPDIR/limits-b.json"
  assert_eq 0 "$CS_RC" "a normal limit update exits 0 ($CS_ERR)"
  assert_contains 'model limit .omp/agent/models.yml strata/engine-model maxTokens=16384 -> 32768 (models.yml)' "$CS_OUT" \
    'the normal sync reports the changed omp maxTokens before writing'
  assert_contains 'model limit .config/opencode/opencode.jsonc strata/engine-model maxTokens=16384 -> 32768 (models.yml)' "$CS_OUT" \
    'the normal sync reports the changed opencode maxTokens before writing'
  [[ $CS_OUT != *contextWindow* ]] || fail 'the normal sync reported an unchanged contextWindow'
  grep -q 'maxTokens: 32768' "$CS_HOME/.omp/agent/models.yml" ||
    fail 'the normal sync did not write the new omp maxTokens'
  assert_eq 32768 "$(jq -r '.providers.strata.models["engine-model"].limit.output' "$CS_HOME/.config/opencode/opencode.jsonc")" \
    'the normal sync did not write the new opencode output limit'
  cs_run "$UG_TMPDIR/limits-b.json"
  assert_eq 0 "$CS_RC" "an unchanged limit sync exits 0 ($CS_ERR)"
  assert_eq '' "$CS_OUT" 'an unchanged normal sync prints no model limit lines'

  cs_fixture
  mkdir -p "$CS_HOME/.omp/agent" "$CS_HOME/.config/opencode" ||
    fail 'cannot make the no-strata placed dirs'
  printf '%s' $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: 262144\n        maxTokens: 8192\n' \
    >"$CS_HOME/.omp/agent/models.yml" || fail 'cannot write the no-strata placed omp models'
  printf '%s' $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":131072,"output":16384}}}}}}\n' \
    >"$CS_HOME/.config/opencode/opencode.jsonc" || fail 'cannot write the no-strata placed opencode config'
  cs_src .omp/agent/models.yml $'providers: {}\n'
  cs_src .config/opencode/opencode.jsonc $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":1048576}}}}}}\n'
  notices='["model limit strata/engine-model maxTokens=unset (engine)","model limit strata/engine-model contextWindow=1048576 (engine)"]'
  cs_payload "$UG_TMPDIR/limits-no-strata.json" commit-no-strata "$notices" '[]' \
    ".omp/agent/models.yml=$CS_SRC/.omp/agent/models.yml" \
    ".config/opencode/opencode.jsonc=$CS_SRC/.config/opencode/opencode.jsonc"
  cs_run "$UG_TMPDIR/limits-no-strata.json" --adopt
  assert_eq 0 "$CS_RC" "the no-strata preview exits 0 ($CS_ERR)"
  assert_contains 'model limit .config/opencode/opencode.jsonc strata/engine-model contextWindow=131072 -> 1048576 (engine)' "$CS_OUT" \
    'the preview reports the opencode limit when omp renders no strata model'
  assert_contains 'model limit .config/opencode/opencode.jsonc strata/engine-model maxTokens=16384 -> unset (engine)' "$CS_OUT" \
    'the preview reports the opencode output limit becoming unset with its engine source'
  [[ $CS_OUT != *'.omp/agent/models.yml strata'* ]] ||
    fail 'the preview reported an omp limit when omp renders no strata model'

  cs_fixture
  mkdir -p "$CS_HOME/.omp/agent" "$CS_HOME/.config/opencode" ||
    fail 'cannot make the malformed placed dirs'
  printf '%s' $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: [placed-secret]\n        maxTokens: placed-secret\n      - id: [1]\n      - bad-entry\n' \
    >"$CS_HOME/.omp/agent/models.yml" || fail 'cannot write the malformed placed omp models'
  printf '{"placed-secret":\n' >"$CS_HOME/.config/opencode/opencode.jsonc" ||
    fail 'cannot write the malformed placed opencode config'
  cs_src .omp/agent/models.yml $'providers:\n  strata:\n    models:\n      - id: engine-model\n        contextWindow: 1048576\n        maxTokens: 16384\n'
  cs_src .config/opencode/opencode.jsonc $'{"providers":{"strata":{"models":{"engine-model":{"limit":{"context":1048576,"output":16384}}}}}}\n'
  notices='["model limit strata/engine-model maxTokens=16384 (models.yml)","model limit strata/engine-model contextWindow=1048576 (engine)"]'
  cs_payload "$UG_TMPDIR/limits-malformed.json" commit-malformed "$notices" '[]' \
    ".omp/agent/models.yml=$CS_SRC/.omp/agent/models.yml" \
    ".config/opencode/opencode.jsonc=$CS_SRC/.config/opencode/opencode.jsonc"
  before=$(tree_digest "$CS_HOME")
  cs_run "$UG_TMPDIR/limits-malformed.json" --adopt
  assert_eq 0 "$CS_RC" "malformed placed model files do not break the preview ($CS_ERR)"
  assert_contains 'adopt .omp/agent/models.yml: existing file is not in manifest' "$CS_OUT" \
    'the preview still lists the malformed omp models file'
  assert_contains 'adopt .config/opencode/opencode.jsonc: existing file is not in manifest' "$CS_OUT" \
    'the preview still lists the malformed opencode config'
  assert_contains 'model limit .omp/agent/models.yml strata/engine-model contextWindow=unset -> 1048576 (engine)' "$CS_OUT" \
    'malformed placed fields are reported as unset'
  [[ $CS_OUT != *'.config/opencode/opencode.jsonc strata'* ]] ||
    fail 'the preview reported limits from a malformed opencode file'
  [[ $CS_OUT != *placed-secret* && $CS_ERR != *placed-secret* ]] ||
    fail 'the preview printed a value from a malformed placed field'
  assert_eq "$before" "$(tree_digest "$CS_HOME")" 'the malformed preview writes nothing'
}
