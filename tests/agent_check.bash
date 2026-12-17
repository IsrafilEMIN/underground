# shellcheck shell=bash

ac_setup() {
  ug_mktemp_dir
  AC_HOME=$UG_TMPDIR/home
  AC_STUBS=$UG_TMPDIR/stubs
  AC_REQ=$UG_TMPDIR/requirements
  AC_CALLS=$UG_TMPDIR/omp.calls
  mkdir -p "$AC_HOME" "$AC_STUBS" "$UG_TMPDIR/code/bin" || fail 'cannot make the scratch home and stubs'
  printf '%s\n' '{"npm":[],"marketplace":[]}' >"$UG_TMPDIR/plugins.json" || fail 'cannot write the stub plugins'
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$UG_TMPDIR/code/bin/agent-check" || fail 'cannot copy agent-check'
  printf '#!/bin/sh\nexit 0\n' >"$AC_STUBS/launchctl" &&
    printf '#!/bin/sh\nexit 0\n' >"$AC_STUBS/ps" &&
    printf '#!/bin/sh\nexit 0\n' >"$AC_STUBS/lsof" &&
    chmod +x "$AC_STUBS/launchctl" "$AC_STUBS/ps" "$AC_STUBS/lsof" || fail 'cannot write the Tern stubs'
  ac_check_tree "$UG_TMPDIR/code"
  AC_CHECK=$UG_TMPDIR/code/bin/agent-check
  ac_settings '{}'
}

ac_check_tree() {
  local code=$1
  cp "$UG_REPO_ROOT/host/agent/agent-tern-guard" "$code/bin/agent-tern-guard" || fail 'cannot copy the Tern guard'
  cp "$UG_REPO_ROOT/host/agent/agent-dream-automation" "$code/agent-dream-automation" || fail 'cannot copy the dream automation check'
  chmod +x "$code/agent-dream-automation"
  sed "s|^agent_user=.*|agent_user=$(id -un)|" "$UG_REPO_ROOT/host/facts" >"$code/facts" || fail 'cannot copy the facts'
  cat >"$code/bin/opencode" <<'STUB'
#!/bin/bash
[[ $1 == api && $2 == get && $3 == /api/experimental/automation ]] || exit 2
printf '{"data":[]}\n'
STUB
  cat >"$code/bin/hermes" <<'STUB'
#!/bin/bash
[[ ${1:-} == --ug-check-extras ]] && exit 0
[[ ${1:-} == --ug-check-policy ]] && exit 0
exit 2
STUB
  chmod +x "$code/bin/opencode" "$code/bin/hermes"
}

ac_stub() {
  ac_omp "case \$* in
  'config list --json') cat '$UG_TMPDIR/settings.json' ;;
  'plugin list --json') cat '$UG_TMPDIR/plugins.json' ;;
  *) exit 3 ;;
esac"
}

ac_settings() {
  printf '%s\n' "$1" >"$UG_TMPDIR/settings.json" || fail 'cannot write the stub settings'
  ac_stub
}

ac_plugins() {
  printf '%s\n' "$1" >"$UG_TMPDIR/plugins.json" || fail 'cannot write the stub plugins'
  ac_stub
}

ac_skill() {
  mkdir -p "$1/skills/$2" && : >"$1/skills/$2/SKILL.md" || fail "cannot write the skill $2 in $1"
}

ac_omp() {
  printf '#!/bin/bash\nprintf '\''%%s\\n'\'' "$*" >>'\''%s'\''\n%s\n' "$AC_CALLS" "$1" >"$AC_STUBS/omp" &&
    chmod +x "$AC_STUBS/omp" || fail 'cannot write the omp stub'
}

ac_requirements() {
  printf '%s\n' "$@" >"$AC_REQ" || fail 'cannot write the requirements'
}

ac_run() {
  local check=${AC_CHECK:-$UG_TMPDIR/code/bin/agent-check}
  ac_rc=0
  env -i HOME="$AC_HOME" PATH="$AC_STUBS:/usr/bin:/bin" "$check" "$@" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || ac_rc=$?
  ac_out=$(cat "$UG_TMPDIR/out")
  ac_err=$(cat "$UG_TMPDIR/err")
}

t_8_1() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: the dream reads mnemopi' \
    'setting mnemopi.autoRetain=false: the dream retains on purpose' \
    'setting tools.maxTimeout=0: tools may run long' \
    'file .omp/agent/extensions/guard.ts: it blocks deletes'
  ac_settings '{"memory.backend":{"value":"mnemopi","type":"enum"},"mnemopi.autoRetain":{"value":false,"type":"boolean"},"tools.maxTimeout":{"value":0,"type":"number"}}'
  mkdir -p "$AC_HOME/.omp/agent/extensions" && : >"$AC_HOME/.omp/agent/extensions/guard.ts" || fail 'cannot write the guard file'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when all requirements are met ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check prints nothing when all requirements are met'
}

t_8_2() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: the dream reads mnemopi' \
    'setting mnemopi.noEmbeddings=true: recall uses full-text search' \
    'setting mnemopi.dbPath=/db: the dream copies it' \
    'setting gone.key=on: an old omp had it'
  ac_settings '{"memory.backend":{"value":"off","type":"enum"},"mnemopi.noEmbeddings":{"value":false,"type":"boolean"},"mnemopi.dbPath":{"type":"string"}}'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when settings are unmet ($ac_err)"
  assert_eq "memory.backend is off; underground needs mnemopi: the dream reads mnemopi. set it in your agent-config config.yml
mnemopi.noEmbeddings is false; underground needs true: recall uses full-text search. set it in your agent-config config.yml
mnemopi.dbPath is unset; underground needs /db: the dream copies it. set it in your agent-config config.yml
gone.key is not a setting of this omp; underground needs on: an old omp had it. update omp" "$ac_out" \
    'agent-check prints one warning per unmet setting: a wrong value, an unset value and an unknown key'
}

t_8_3() {
  ac_setup
  ac_requirements \
    'file .omp/agent/skills/dream-review/SKILL.md: the dream follows it' \
    'file .omp/agent/extensions/guard.ts: it blocks deletes'
  mkdir -p "$AC_HOME/.omp/agent/extensions" && : >"$AC_HOME/.omp/agent/extensions/guard.ts" || fail 'cannot write the guard file'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when a file is missing ($ac_err)"
  assert_eq '~/.omp/agent/skills/dream-review/SKILL.md is missing; underground needs it: the dream follows it. add it to your agent-config' \
    "$ac_out" 'agent-check warns about the missing file only'
}

t_8_4() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: the dream reads mnemopi' \
    'setting mnemopi.scoping=global: the dream reads one bank'
  rm -f "$AC_STUBS/omp"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without omp ($ac_err)"
  assert_eq 'agent-check cannot read the omp settings (omp is not on PATH), so 2 settings that underground needs are not checked' \
    "$ac_out" 'agent-check prints one warning without omp'
  ac_omp 'exit 1'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when omp config list fails ($ac_err)"
  assert_eq 'agent-check cannot read the omp settings (omp config list failed), so 2 settings that underground needs are not checked' \
    "$ac_out" 'agent-check prints one warning when omp config list fails'
  ac_settings 'Working...'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when omp prints no json ($ac_err)"
  assert_eq 'agent-check cannot read the omp settings (omp printed settings that are not json), so 2 settings that underground needs are not checked' \
    "$ac_out" 'agent-check prints one warning when omp prints no json'
}

t_8_5() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: the dream reads mnemopi' \
    'setting mnemopi.scoping=global: the dream reads one bank' \
    'setting mnemopi.noEmbeddings=true: recall uses full-text search'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 ($ac_err)"
  assert_eq 'config list --json' "$(cat "$AC_CALLS")" 'agent-check calls omp once for all settings'
}

t_8_6() {
  ac_setup
  mkdir -p "$UG_TMPDIR/code/bin" || fail 'cannot make the code dir'
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$UG_TMPDIR/code/bin/agent-check" || fail 'cannot copy agent-check'
  ac_check_tree "$UG_TMPDIR/code"
  printf '%s\n' 'file .omp/agent/bin-marker: the bin file must not be read' >"$UG_TMPDIR/code/bin/requirements" ||
    fail 'cannot write the ignored requirements'
  printf '%s\n' 'file .omp/agent/marker: the default file is read' >"$UG_TMPDIR/code/requirements" ||
    fail 'cannot write the default requirements'
  AC_CHECK=$UG_TMPDIR/code/bin/agent-check ac_run
  assert_eq 0 "$ac_rc" "agent-check without an argument exits 0 ($ac_err)"
  assert_eq '~/.omp/agent/marker is missing; underground needs it: the default file is read. add it to your agent-config' \
    "$ac_out" 'agent-check reads the requirements next to its parent directory by default'
  AC_CHECK=$UG_TMPDIR/code/bin/agent-check ac_run a b
  assert_eq 64 "$ac_rc" 'agent-check with two arguments is a usage error'
  ac_run "$UG_TMPDIR/none"
  assert_eq 1 "$ac_rc" 'agent-check with a requirements file that does not exist fails'
  assert_contains "cannot read the requirements file $UG_TMPDIR/none" "$ac_err" 'agent-check names the missing requirements file'
}

t_8_7() {
  local want
  ac_setup
  ac_run "$UG_REPO_ROOT/host/requirements"
  assert_eq 0 "$ac_rc" "agent-check exits 0 on host/requirements ($ac_err)"
  [[ $ac_out != *'cannot read this line'* ]] || fail "host/requirements has a line that agent-check cannot read: $ac_out"
  [[ $ac_out != *autolearn* ]] || fail "host/requirements must not require autolearn, which lets the agent write unreviewed skills: $ac_out"
  [[ $ac_out != *dream-review* ]] || fail "host/requirements must not require the deleted dream-review skill: $ac_out"
  assert_contains "$UG_TMPDIR/code/agy-plugins/underground/omp-guard.mjs is missing; underground needs it:" "$ac_out" \
    'host/requirements needs the root-owned omp and pi guard'
  assert_contains "$UG_TMPDIR/code/agy-plugins/underground/hooks/rules.mjs is missing; underground needs it:" "$ac_out" \
    'host/requirements needs the root-owned guard rules'
  assert_contains "$UG_TMPDIR/code/agy-plugins/underground/hooks/guard.mjs is missing; underground needs it:" "$ac_out" \
    'host/requirements needs the root-owned agy hook'
  assert_contains "$UG_TMPDIR/code/hermes/config.yaml is missing; underground needs it: Hermes reads this root-owned managed config layer, so the agent cannot weaken it. run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'host/requirements needs the root-owned hermes managed config'
  assert_contains "$UG_TMPDIR/code/hermes/guard.py is missing; underground needs it: Hermes runs this root-owned executable hook to block destructive commands. run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'host/requirements needs the root-owned executable hermes guard'
  assert_contains 'hermes setting hooks_auto_accept is unset; underground needs true: the managed shell hook loads without an interactive prompt. run host/bin/ug-agent-setup as the owner' "$ac_out" \
    'host/requirements needs the hermes managed config setting'
  assert_contains '~/.hermes/config.yaml is missing; underground needs it: underground places the Hermes config from agent-config. add it to your agent-config' "$ac_out" \
    'host/requirements needs the Hermes config file from agent-config'
  assert_contains '~/.hermes/config.yaml is missing, so hermes has no model.default; underground needs it: Hermes needs a model provider chosen by the owner. set it in your agent-config models.yml' "$ac_out" \
    'host/requirements needs a Hermes model provider'
  assert_contains "the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'host/requirements checks for the missing hermes supervisor'
  [[ $ac_out != *'.omp/agent/extensions/underground-guard.ts'* && $ac_out != *'.pi/agent/extensions/underground-guard.ts'* ]] ||
    fail "host/requirements must not need the user-writable guard copy: $ac_out"
  assert_contains 'pi setting enableSkillCommands is unset; underground needs true:' "$ac_out" \
    'host/requirements needs pi setting enableSkillCommands=true'
  assert_contains '~/.pi/agent/models.json is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .pi/agent/models.json'
  assert_contains '~/.claude/settings.json is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .claude/settings.json'
  assert_contains '~/.config/opencode/opencode.jsonc is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .config/opencode/opencode.jsonc'
  assert_contains '~/.agents/AGENTS.md is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .agents/AGENTS.md'
  assert_contains '~/.agents/RULES.md is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .agents/RULES.md'
  assert_contains '~/.agents/WATCHDOG.md is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .agents/WATCHDOG.md'
  assert_eq 1 "$(grep -c '~/.agents/AGENTS.md is missing; underground needs it:' <<<"$ac_out" || true)" \
    'host/requirements warns once for the shared AGENTS.md'
  assert_eq 1 "$(grep -c '~/.agents/RULES.md is missing; underground needs it:' <<<"$ac_out" || true)" \
    'host/requirements warns once for the claude and opencode RULES.md'
  assert_contains '~/.agents/arkan/skills is missing; underground needs it:' "$ac_out" \
    'host/requirements needs the file .agents/arkan/skills'
  assert_contains 'agy is not signed in; underground needs it:' "$ac_out" 'host/requirements needs agy auth'
  ac_agy 'printf "[]\n"'
  ac_run --harness agy "$UG_REPO_ROOT/host/requirements"
  assert_contains 'the agy underground plugin is missing; underground needs it:' "$ac_out" 'host/requirements needs agy plugin underground'
  assert_contains 'the agy agent-config plugin is missing; underground needs it:' "$ac_out" 'host/requirements needs agy plugin agent-config'
  ac_run --harness claude "$UG_REPO_ROOT/host/requirements"
  assert_contains '~/.claude/settings.json is missing; underground needs it:' "$ac_out" \
    '--harness claude reads the claude file lines'
  assert_contains '~/.agents/RULES.md is missing; underground needs it:' "$ac_out" \
    '--harness claude checks the claude and opencode rules'
  assert_contains '~/.agents/WATCHDOG.md is missing; underground needs it:' "$ac_out" \
    '--harness claude checks the claude and opencode watchdog'
  [[ $ac_out != *opencode* && $ac_out != *extensions* ]] || fail "--harness claude leaked other harness checks: $ac_out"
  ac_run --harness opencode "$UG_REPO_ROOT/host/requirements"
  assert_contains '~/.config/opencode/opencode.jsonc is missing; underground needs it:' "$ac_out" \
    '--harness opencode reads the opencode file lines'
  assert_contains '~/.agents/AGENTS.md is missing; underground needs it:' "$ac_out" \
    '--harness opencode checks the shared instruction files'
  assert_contains '~/.agents/RULES.md is missing; underground needs it:' "$ac_out" \
    '--harness opencode checks RULES.md'
  assert_contains '~/.agents/WATCHDOG.md is missing; underground needs it:' "$ac_out" \
    '--harness opencode checks WATCHDOG.md'
  assert_contains '~/.agents/arkan/skills is missing; underground needs it:' "$ac_out" \
    '--harness opencode checks the skills directory'
  [[ $ac_out != *claude* && $ac_out != *extensions* ]] || fail "--harness opencode leaked other harness checks: $ac_out"
  ac_run --harness hermes "$UG_REPO_ROOT/host/requirements"
  assert_contains '~/.agents/AGENTS.md is missing; underground needs it: Claude, omp, OpenCode and Hermes load it as an instruction file. add it to your agent-config' "$ac_out" \
    '--harness hermes checks the shared AGENTS.md'
  assert_contains '~/.agents/RULES.md is missing; underground needs it: Claude, OpenCode and Hermes load it as an instruction file. add it to your agent-config' "$ac_out" \
    '--harness hermes checks the shared RULES.md'
  assert_contains '~/.agents/WATCHDOG.md is missing; underground needs it: Claude, OpenCode and Hermes load it as an instruction file. add it to your agent-config' "$ac_out" \
    '--harness hermes checks the shared WATCHDOG.md'
  assert_contains '~/.agents/arkan/skills is missing; underground needs it: OpenCode and Hermes load the skills in this directory. add it to your agent-config' "$ac_out" \
    '--harness hermes checks the shared skills directory'
  assert_contains "$UG_TMPDIR/code/hermes/config.yaml is missing; underground needs it:" "$ac_out" \
    '--harness hermes checks the managed hermes config'
  assert_contains "$UG_TMPDIR/code/hermes/guard.py is missing; underground needs it:" "$ac_out" \
    '--harness hermes checks the hermes guard'
  assert_contains 'hermes setting hooks_auto_accept is unset; underground needs true:' "$ac_out" \
    '--harness hermes checks the hermes setting'
  assert_contains '~/.hermes/config.yaml is missing; underground needs it: underground places the Hermes config from agent-config. add it to your agent-config' "$ac_out" \
    '--harness hermes checks the Hermes config file from agent-config'
  assert_contains '~/.hermes/config.yaml is missing, so hermes has no model.default; underground needs it: Hermes needs a model provider chosen by the owner. set it in your agent-config models.yml' "$ac_out" \
    '--harness hermes checks for a Hermes model provider'
  assert_contains "the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" "$ac_out" \
    '--harness hermes checks for the missing hermes supervisor'
  [[ $ac_out != *'.claude/settings.json'* && $ac_out != *opencode.jsonc* && $ac_out != *'pi setting'* && $ac_out != *'memory.backend'* ]] ||
    fail "--harness hermes leaked other harness checks: $ac_out"
  ac_run --harness omp "$UG_REPO_ROOT/host/requirements"
  assert_contains '~/.agents/AGENTS.md is missing; underground needs it:' "$ac_out" \
    '--harness omp checks the shared AGENTS.md'
  [[ $ac_out != *'~/.agents/RULES.md is missing'* && $ac_out != *'~/.agents/WATCHDOG.md is missing'* ]] ||
    fail "--harness omp must not check the claude and opencode rules: $ac_out"
  assert_eq 1 "$(grep -c '~/.agents/AGENTS.md is missing; underground needs it:' <<<"$ac_out" || true)" \
    '--harness omp warns once for the shared AGENTS.md'
}

t_8_8() {
  ac_setup
  ac_requirements \
    'setting memory.backend mnemopi' \
    'setting mnemopi.noEmbeddings=true: recall uses full-text search'
  ac_settings '{"mnemopi.noEmbeddings":{"value":false,"type":"boolean"}}'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with a bad line ($ac_err)"
  assert_eq "agent-check cannot read this line of $AC_REQ: setting memory.backend mnemopi
mnemopi.noEmbeddings is false; underground needs true: recall uses full-text search. set it in your agent-config config.yml" \
    "$ac_out" 'agent-check warns about a bad line and still checks the others'
}

t_8_9() {
  ac_setup
  mkdir -p "$UG_TMPDIR/code/bin" || fail 'cannot make the code dir'
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$UG_TMPDIR/code/bin/agent-check" || fail 'cannot copy agent-check'
  ac_check_tree "$UG_TMPDIR/code"
  mv "$AC_STUBS/omp" "$UG_TMPDIR/code/bin/omp" || fail 'cannot move the omp stub next to agent-check'
  ac_requirements 'setting memory.backend=mnemopi: the dream reads mnemopi'
  AC_CHECK=$UG_TMPDIR/code/bin/agent-check ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 ($ac_err)"
  assert_eq 'memory.backend is not a setting of this omp; underground needs mnemopi: the dream reads mnemopi. update omp' \
    "$ac_out" 'agent-check finds the omp next to itself when omp is not on PATH'
}

t_8_10() {
  local p1 p2
  ac_setup
  p1=$UG_TMPDIR/plugins/arkan
  p2=$UG_TMPDIR/plugins/other
  ac_requirements \
    'skill dream-review: the review flow loads it' \
    'skill helper: the dream calls it'
  ac_skill "$AC_HOME/.omp/agent" dream-review
  ac_skill "$AC_HOME/.omp/agent" helper
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with the skills in the user dir ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check accepts skills in the user skills dir'
  assert_eq '' "$(cat "$AC_CALLS" 2>/dev/null)" 'agent-check does not ask omp for plugins when the user dir has every skill'
  rm -rf "$AC_HOME/.omp/agent/skills" || fail 'cannot remove the user skills'
  ac_skill "$p1" dream-review
  ac_skill "$p2" helper
  ac_plugins "{\"npm\":[],\"marketplace\":[{\"id\":\"arkan@arkan\",\"scope\":\"user\",\"entries\":[{\"scope\":\"user\",\"installPath\":\"$p1\",\"version\":\"0.1.7\"}]},{\"id\":\"other@other\",\"scope\":\"user\",\"entries\":[{\"scope\":\"user\",\"installPath\":\"$p2\",\"version\":\"1.0.0\",\"enabled\":false}]}]}"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with the skills in plugins ($ac_err)"
  assert_eq 'the helper skill is missing; underground needs it: the dream calls it. install the omp plugin that has it, or add it to your agent-config skills/' \
    "$ac_out" 'agent-check accepts a skill of an enabled plugin, and not a skill of a disabled plugin'
  assert_eq 'plugin list --json' "$(cat "$AC_CALLS")" 'agent-check calls omp once for all plugins'
  ac_plugins "{\"npm\":[],\"marketplace\":[{\"id\":\"arkan@arkan\",\"scope\":\"user\",\"entries\":[{\"scope\":\"user\",\"installPath\":\"$p1\",\"version\":\"0.1.7\"}]},{\"id\":\"other@other\",\"scope\":\"user\",\"entries\":[{\"scope\":\"user\",\"installPath\":\"$p2\",\"version\":\"1.0.0\",\"enabled\":true}]}]}"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with both plugins enabled ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check accepts the skill when its plugin is enabled'
}

t_8_11() {
  ac_setup
  ac_requirements \
    'skill dream-review: the review flow loads it' \
    'skill helper: the dream calls it' \
    'setting memory.backend=mnemopi: the dream reads mnemopi'
  ac_skill "$AC_HOME/.omp/agent" helper
  rm -f "$AC_STUBS/omp"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without omp ($ac_err)"
  assert_eq 'agent-check cannot read the omp plugins (omp is not on PATH), so 1 skills that underground needs are not checked
agent-check cannot read the omp settings (omp is not on PATH), so 1 settings that underground needs are not checked' \
    "$ac_out" 'agent-check counts only the skills that are not in the user dir when omp is missing'
  rm -rf "$AC_HOME/.omp/agent/skills" || fail 'cannot remove the user skills'
  ac_omp 'exit 1'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when omp fails ($ac_err)"
  assert_eq 'agent-check cannot read the omp plugins (omp plugin list failed), so 2 skills that underground needs are not checked
agent-check cannot read the omp settings (omp config list failed), so 1 settings that underground needs are not checked' \
    "$ac_out" 'agent-check prints one warning when omp plugin list fails'
  ac_settings '{"memory.backend":{"value":"mnemopi","type":"enum"}}'
  ac_plugins 'Working...'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when omp prints plugins that are not json ($ac_err)"
  assert_eq 'agent-check cannot read the omp plugins (omp printed plugins that are not json), so 2 skills that underground needs are not checked' \
    "$ac_out" 'agent-check prints one warning when omp prints plugins that are not json'
  ac_plugins '{"npm":[],"marketplace":[]}'
  ac_settings 'Working...'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when omp prints settings that are not json ($ac_err)"
  assert_eq 'the dream-review skill is missing; underground needs it: the review flow loads it. install the omp plugin that has it, or add it to your agent-config skills/
the helper skill is missing; underground needs it: the dream calls it. install the omp plugin that has it, or add it to your agent-config skills/
agent-check cannot read the omp settings (omp printed settings that are not json), so 1 settings that underground needs are not checked' \
    "$ac_out" 'agent-check still warns about skills, before the settings, when it cannot read the settings'
}

ac_agy() {
  printf '#!/bin/bash\nprintf '\''%%s\\n'\'' "$*" >>'\''%s'\''\n%s\n' "$UG_TMPDIR/agy.calls" "$1" >"$AC_STUBS/agy" &&
    chmod +x "$AC_STUBS/agy" || fail 'cannot write the agy stub'
}

t_8_12() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: the dream reads mnemopi' \
    'agy plugin underground: underground hooks guard agy' \
    'agy skill dream-review: the review flow loads it' \
    'agy auth: agy needs a login'
  ac_agy "cat '$UG_TMPDIR/agy-plugins.json'"
  printf '[{"name":"underground","enabled":true,"skills":[]},{"name":"arkan","enabled":true,"skills":["dream-review"]}]\n' >"$UG_TMPDIR/agy-plugins.json"
  mkdir -p "$AC_HOME/.gemini/antigravity-cli"
  printf 'tok\n' >"$AC_HOME/.gemini/antigravity-cli/antigravity-oauth-token"
  rm -f "$AC_STUBS/omp"

  ac_run "$AC_REQ" --harness agy
  assert_eq 0 "$ac_rc" "agent-check --harness agy exits 0 when agy requirements pass ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check --harness agy ignores omp requirements and accepts enabled agy plugin, skill and auth'
  assert_eq 'plugin list --json' "$(cat "$UG_TMPDIR/agy.calls")" 'agent-check calls agy once for plugins and skills'

  printf '[{"name":"underground","enabled":false,"skills":[]},{"name":"arkan","enabled":false,"skills":["dream-review"]}]\n' >"$UG_TMPDIR/agy-plugins.json"
  rm -f "$AC_HOME/.gemini/antigravity-cli/antigravity-oauth-token"
  ac_run --harness=agy "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness=agy exits 0 on unmet agy requirements ($ac_err)"
  assert_contains 'the agy underground plugin is disabled; underground needs it: underground hooks guard agy.' "$ac_out" 'agent-check flags disabled agy plugin'
  assert_contains 'the agy dream-review skill is missing; underground needs it: the review flow loads it.' "$ac_out" 'agent-check flags skill only in disabled agy plugin'
  assert_contains 'agy is not signed in; underground needs it: agy needs a login.' "$ac_out" 'agent-check flags missing agy oauth token'
}

t_8_13() {
  ac_setup
  ac_requirements \
    'agy setting toolPermission!=always-proceed: always-proceed bypasses prompts' \
    'agy setting allowNonWorkspaceAccess!=true: stay inside workspace' \
    'agy setting agentMode=auto: auto enables sandbox'
  ac_run --harness agy "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without settings.json ($ac_err)"
  assert_eq 'agy setting agentMode is unset; underground needs auto: auto enables sandbox. set it in agy /config' \
    "$ac_out" 'missing settings.json satisfies != checks and only warns on = checks'

  mkdir -p "$AC_HOME/.gemini/antigravity-cli"
  printf '{"toolPermission":"always-proceed","allowNonWorkspaceAccess":true,"agentMode":"auto"}\n' >"$AC_HOME/.gemini/antigravity-cli/settings.json"
  ac_run --harness agy "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with forbidden settings ($ac_err)"
  assert_eq 'agy setting toolPermission is always-proceed; underground forbids always-proceed: always-proceed bypasses prompts. change it in agy /config
agy setting allowNonWorkspaceAccess is true; underground forbids true: stay inside workspace. change it in agy /config' \
    "$ac_out" 'agent-check flags forbidden sparse agy settings and accepts matching = setting'
}

t_8_14() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: the dream reads mnemopi' \
    'agy plugin underground: underground hooks guard agy'
  ac_settings '{"memory.backend":{"value":"mnemopi","type":"enum"}}'
  rm -f "$AC_STUBS/agy"

  ac_run --harness omp "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness omp exits 0 without agy ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check --harness omp skips agy checks'

  ac_run --harness agy "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness agy exits 0 without agy ($ac_err)"
  assert_eq 'agent-check cannot read the agy plugins (agy is not on PATH), so 1 agy plugins or skills that underground needs are not checked' \
    "$ac_out" 'agent-check warns once when agy is not on PATH'
}

t_8_15() {
  ac_setup
  ac_requirements \
    'setting memory.backend=mnemopi: omp only' \
    'file .omp/agent/extensions/guard.ts: omp guard' \
    'pi setting enableSkillCommands=true: pi skills on' \
    'pi setting terminal.showTerminalProgress=false: nested key' \
    'pi skill dream-review: pi dream review' \
    'pi file .pi/agent/models.json: pi provider models'

  ac_run --harness omp "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness omp exits 0 ($ac_err)"
  assert_contains 'memory.backend is not a setting of this omp' "$ac_out" '--harness omp checks omp settings'
  assert_contains '~/.omp/agent/extensions/guard.ts is missing' "$ac_out" '--harness omp checks omp files'
  [[ $ac_out != *'pi setting'* && $ac_out != *'.pi/agent'* ]] || fail "--harness omp leaked pi checks: $ac_out"

  rm -f "$AC_STUBS/omp"
  ac_run --harness pi "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness pi exits 0 without omp ($ac_err)"
  [[ $ac_out != *'omp'* ]] || fail "--harness pi leaked omp checks: $ac_out"
  assert_contains '~/.pi/agent/models.json is missing' "$ac_out" '--harness pi checks pi files'
  assert_contains 'the pi dream-review skill is missing' "$ac_out" '--harness pi checks pi skills'
  assert_contains 'pi setting enableSkillCommands is unset' "$ac_out" '--harness pi checks missing settings.json'

  mkdir -p "$AC_HOME/.pi/agent" "$AC_HOME/.agents/arkan/skills/dream-review" || fail 'cannot create pi fixtures'
  : >"$AC_HOME/.pi/agent/models.json"
  : >"$AC_HOME/.agents/arkan/skills/dream-review/SKILL.md"
  printf '{"enableSkillCommands":true,"terminal":{"showTerminalProgress":false},"packages":["~/.agents/arkan"]}\n' >"$AC_HOME/.pi/agent/settings.json"
  ac_run --harness pi "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness pi exits 0 when met ($ac_err)"
  assert_eq '' "$ac_out" '--harness pi prints nothing when settings, files and local package skills are met'
}

t_8_16() {
  ac_setup
  ac_requirements \
    'pi setting enableSkillCommands=true: pi skills on' \
    'pi skill dream-review: pi dream review'
  mkdir -p "$AC_HOME/.pi/agent/git/github.com/acme/arkan/skills/dream-review" || fail 'cannot create pi git package fixture'
  : >"$AC_HOME/.pi/agent/git/github.com/acme/arkan/skills/dream-review/SKILL.md"
  printf '{"enableSkillCommands":false}\n' >"$AC_HOME/.pi/agent/settings.json"
  ac_run --harness pi "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness pi exits 0 with wrong setting ($ac_err)"
  assert_eq 'pi setting enableSkillCommands is false; underground needs true: pi skills on. set it in your agent-config settings.json' \
    "$ac_out" 'agent-check finds skills in ~/.pi/agent/git packages and reports wrong pi settings'

  printf 'not json\n' >"$AC_HOME/.pi/agent/settings.json"
  ac_run --harness pi "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness pi exits 0 with corrupt settings.json ($ac_err)"
  assert_eq 'agent-check cannot read the pi settings (~/.pi/agent/settings.json is not valid json), so 1 pi settings that underground needs are not checked' \
    "$ac_out" 'agent-check warns once when ~/.pi/agent/settings.json is not valid json'

  ac_run --harness bad "$AC_REQ"
  assert_eq 64 "$ac_rc" 'an unknown --harness exits 64'
}

t_8_20() {
  ac_setup
  ac_requirements \
    'claude setting enabledPlugins.arkan@arkan=true: the arkan plugin carries the skills' \
    'claude file .claude/settings.json: underground places the Claude settings' \
    'claude skill wt-playbook: the ship flow follows it' \
    'setting memory.backend=mnemopi: omp only'
  mkdir -p "$AC_HOME/.claude/skills/wt-playbook" || fail 'cannot make the claude skills dir'
  : >"$AC_HOME/.claude/skills/wt-playbook/SKILL.md"
  printf '{"enabledPlugins":{"arkan@arkan":true}}\n' >"$AC_HOME/.claude/settings.json"

  ac_run --harness claude "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness claude exits 0 when the claude requirements are met ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check --harness claude accepts claude settings, files and skills and skips omp'
  [[ ! -s $AC_CALLS ]] || fail "--harness claude must not call omp: $(cat "$AC_CALLS")"

  printf '{"enabledPlugins":{"arkan@arkan":false}}\n' >"$AC_HOME/.claude/settings.json"
  rm -rf "$AC_HOME/.claude/skills/wt-playbook" || fail 'cannot remove the claude skill'
  ac_run --harness claude "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness claude exits 0 with unmet claude requirements ($ac_err)"
  assert_eq 'claude setting enabledPlugins.arkan@arkan is false; underground needs true: the arkan plugin carries the skills. set it in your agent-config settings.json
the wt-playbook skill is missing; underground needs it: the ship flow follows it. add it to your agent-config skills/' "$ac_out" \
    'agent-check reports a wrong claude setting and a missing claude skill'

  printf 'not json\n' >"$AC_HOME/.claude/settings.json"
  ac_run --harness claude "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness claude exits 0 with corrupt claude settings ($ac_err)"
  assert_eq 'agent-check cannot read the claude settings (~/.claude/settings.json is not valid json), so 1 claude settings that underground needs are not checked
the wt-playbook skill is missing; underground needs it: the ship flow follows it. add it to your agent-config skills/' "$ac_out" \
    'agent-check warns once when the claude settings are not valid json'

  rm -f "$AC_HOME/.claude/settings.json"
  mkdir -p "$AC_HOME/.claude/skills/wt-playbook" || fail 'cannot restore the claude skill'
  : >"$AC_HOME/.claude/skills/wt-playbook/SKILL.md"
  ac_run --harness claude "$AC_REQ"
  assert_eq '~/.claude/settings.json is missing; underground needs it: underground places the Claude settings. add it to your agent-config
claude setting enabledPlugins.arkan@arkan is unset; underground needs true: the arkan plugin carries the skills. set it in your agent-config settings.json' "$ac_out" \
    'agent-check warns about a missing claude settings file and its unset setting'

  ac_run --harness omp "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness omp exits 0 with claude requirements ($ac_err)"
  [[ $ac_out != *claude* ]] || fail "--harness omp leaked claude checks: $ac_out"
}

t_8_21() {
  ac_setup
  ac_requirements \
    'opencode file .config/opencode/opencode.jsonc: underground places the OpenCode config' \
    'shared file .agents/AGENTS.md: Claude, omp and OpenCode load it as an instruction file' \
    'claude-opencode file .agents/RULES.md: Claude and OpenCode load it as an instruction file' \
    'claude-opencode file .agents/WATCHDOG.md: Claude and OpenCode load it as an instruction file' \
    'opencode file .agents/arkan/skills: OpenCode loads the skills in this directory' \
    'opencode setting model=opencode/one: the main agent uses the pinned model' \
    'opencode skill wt-playbook: the ship flow follows it' \
    'claude file .claude/settings.json: claude only'
  mkdir -p "$AC_HOME/.config/opencode" "$AC_HOME/.agents/arkan/skills/wt-playbook" ||
    fail 'cannot make the opencode fixture dirs'
  printf '{"model":"opencode/one","skills":["~/.agents/arkan/skills"]}\n' >"$AC_HOME/.config/opencode/opencode.jsonc"
  : >"$AC_HOME/.agents/AGENTS.md"
  : >"$AC_HOME/.agents/RULES.md"
  : >"$AC_HOME/.agents/WATCHDOG.md"
  : >"$AC_HOME/.agents/arkan/skills/wt-playbook/SKILL.md"

  ac_run --harness opencode "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness opencode exits 0 when the opencode requirements are met ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check --harness opencode accepts the config, instruction, skills dir, setting and configured skill'

  mkdir -p "$AC_HOME/.claude/skills/wt-playbook" || fail 'cannot make the claude compatibility skills dir'
  : >"$AC_HOME/.claude/skills/wt-playbook/SKILL.md"
  mv "$AC_HOME/.agents/arkan/skills/wt-playbook" "$UG_TMPDIR/skill.away" || fail 'cannot move the opencode skill'
  ac_run --harness opencode "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check finds an opencode skill in the claude compatibility dir'

  mv "$AC_HOME/.claude/skills/wt-playbook" "$UG_TMPDIR/claude-skill.away" || fail 'cannot move the claude skill'
  printf '{"model":"other"}\n' >"$AC_HOME/.config/opencode/opencode.jsonc"
  ac_run --harness opencode "$AC_REQ"
  assert_eq 'opencode setting model is other; underground needs opencode/one: the main agent uses the pinned model. set it in your agent-config harnesses/opencode/opencode.jsonc
the wt-playbook skill is missing; underground needs it: the ship flow follows it. add it to your agent-config skills/ or the opencode.jsonc skills list' "$ac_out" \
    'agent-check reports a wrong opencode setting and a missing skill'

  printf 'not json\n' >"$AC_HOME/.config/opencode/opencode.jsonc"
  ac_run --harness opencode "$AC_REQ"
  assert_eq 'agent-check cannot read the opencode settings (~/.config/opencode/opencode.jsonc is not valid json), so 1 opencode settings that underground needs are not checked
the wt-playbook skill is missing; underground needs it: the ship flow follows it. add it to your agent-config skills/ or the opencode.jsonc skills list' "$ac_out" \
    'agent-check warns once when the opencode config is not valid json'

  rm -f "$AC_HOME/.config/opencode/opencode.jsonc"
  ac_run --harness opencode "$AC_REQ"
  assert_eq '~/.config/opencode/opencode.jsonc is missing; underground needs it: underground places the OpenCode config. add it to your agent-config
opencode setting model is unset; underground needs opencode/one: the main agent uses the pinned model. set it in your agent-config harnesses/opencode/opencode.jsonc
the wt-playbook skill is missing; underground needs it: the ship flow follows it. add it to your agent-config skills/ or the opencode.jsonc skills list' "$ac_out" \
    'agent-check warns about a missing opencode config and its unset setting'

  ac_run --harness claude "$AC_REQ"
  assert_eq '~/.claude/settings.json is missing; underground needs it: claude only. add it to your agent-config' "$ac_out" \
    'agent-check --harness claude reads only the claude line'

  ac_run --harness omp "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check --harness omp accepts the shared instruction files'
}

ac_stat() {
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$1" >"$AC_STUBS/stat" || fail 'cannot write the stat stub'
  chmod +x "$AC_STUBS/stat"
}

t_8_23() {
  ac_setup
  local guard=$UG_TMPDIR/code/agy-plugins/underground/omp-guard.mjs
  local rules=$UG_TMPDIR/code/agy-plugins/underground/hooks/rules.mjs
  ac_requirements \
    'guard agy-plugins/underground/omp-guard.mjs: omp and pi load it' \
    'guard agy-plugins/underground/hooks/rules.mjs: the rules are root-owned'

  ac_stat 'root:wheel 0444'
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without the guard ($ac_err)"
  assert_contains "$guard is missing; underground needs it: omp and pi load it. run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'agent-check reports the missing omp guard'
  assert_contains "$rules is missing; underground needs it: the rules are root-owned. run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'agent-check reports the missing guard rules'

  mkdir -p "${guard%/*}" "${rules%/*}" || fail 'cannot make the code guard dirs'
  : >"$guard"
  : >"$rules"
  ac_run "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check accepts a root-owned read-only guard'

  ac_stat 'ugagent:staff 0644'
  ac_run "$AC_REQ"
  assert_contains "$guard is owned by ugagent:staff, not root:wheel; underground needs it: omp and pi load it." "$ac_out" \
    'agent-check rejects an agent-owned omp guard'
  assert_contains "$rules is owned by ugagent:staff, not root:wheel; underground needs it: the rules are root-owned." "$ac_out" \
    'agent-check rejects agent-owned guard rules'

  ac_stat 'root:wheel 0664'
  ac_run "$AC_REQ"
  assert_contains "$guard has mode 0664 that lets an agent write it; underground needs it: omp and pi load it." "$ac_out" \
    'agent-check rejects a group-writable omp guard'
  assert_contains "$rules has mode 0664 that lets an agent write it; underground needs it: the rules are root-owned." "$ac_out" \
    'agent-check rejects group-writable guard rules'

  ac_stat 'root:wheel 0444'
  rm -f "$rules"
  ln -s "$guard" "$rules"
  ac_run "$AC_REQ"
  assert_eq "$rules is a symlink; underground needs a root-owned file there: the rules are root-owned. run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'agent-check rejects a guard file that is a symlink'

  rm -f "$rules"
  : >"$rules"
  ac_run --harness claude "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check --harness claude skips the guard'
  ac_run --harness agy "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check --harness agy checks the same root-owned guard'
}

t_8_17() {
  ac_setup
  local code=$UG_TMPDIR/code rogue=$UG_TMPDIR/rogue
  mkdir -p "$code/bin" "$code/session-bin" "$rogue" || fail 'cannot make code and rogue dirs'
  cp "$UG_REPO_ROOT/host/agent/agent-check" "$code/bin/agent-check" || fail 'cannot copy agent-check'
  ac_check_tree "$code"
  printf '#!/bin/sh\nexit 0\n' >"$code/session-bin/agy" && chmod +x "$code/session-bin/agy"
  printf '#!/bin/sh\nexit 0\n' >"$rogue/agy" && chmod +x "$rogue/agy"
  ac_requirements 'agy pin: unmanaged ~/.local/bin/agy can shadow the pinned underground agy binary'

  ac_rc=0
  env -i HOME="$AC_HOME" PATH="$code/session-bin:/usr/bin:/bin" "$code/bin/agent-check" --harness agy "$AC_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || ac_rc=$?
  ac_out=$(cat "$UG_TMPDIR/out")
  assert_eq 0 "$ac_rc" 'agent-check exits 0 when agy resolves inside code/session-bin'
  assert_eq '' "$ac_out" 'no warning when ~/.local/bin/agy is absent and PATH points at code/session-bin'

  mkdir -p "$AC_HOME/.local/bin"
  printf '#!/bin/sh\nexit 0\n' >"$AC_HOME/.local/bin/agy" && chmod +x "$AC_HOME/.local/bin/agy"
  ac_rc=0
  env -i HOME="$AC_HOME" PATH="$AC_HOME/.local/bin:$code/session-bin:/usr/bin:/bin" "$code/bin/agent-check" --harness agy "$AC_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || ac_rc=$?
  ac_out=$(cat "$UG_TMPDIR/out")
  assert_eq 0 "$ac_rc" 'agent-check exits 0 when ~/.local/bin/agy exists'
  assert_eq '~/.local/bin/agy exists; unmanaged ~/.local/bin/agy can shadow the pinned underground agy binary. remove it with trash ~/.local/bin/agy' \
    "$ac_out" 'warns once for unmanaged ~/.local/bin/agy even when ~/.local/bin is first on PATH'

  rm -f "$AC_HOME/.local/bin/agy"
  ln -s "$code/session-bin/agy" "$AC_HOME/.local/bin/agy"
  ac_rc=0
  env -i HOME="$AC_HOME" PATH="$AC_HOME/.local/bin:/usr/bin:/bin" "$code/bin/agent-check" --harness agy "$AC_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || ac_rc=$?
  ac_out=$(cat "$UG_TMPDIR/out")
  assert_eq 0 "$ac_rc" 'agent-check exits 0 when ~/.local/bin/agy symlinks into code/'
  assert_eq '' "$ac_out" 'accepts ~/.local/bin/agy symlink pointing inside underground code/'

  rm -f "$AC_HOME/.local/bin/agy"
  ac_rc=0
  env -i HOME="$AC_HOME" PATH="$rogue:$code/session-bin:/usr/bin:/bin" "$code/bin/agent-check" --harness agy "$AC_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || ac_rc=$?
  ac_out=$(cat "$UG_TMPDIR/out")
  assert_eq 0 "$ac_rc" 'agent-check exits 0 when another PATH entry shadows agy'
  assert_contains "agy on PATH resolves to $rogue/agy instead of " "$ac_out" 'warns when an unmanaged PATH entry shadows agy'

  ac_rc=0
  env -i HOME="$AC_HOME" PATH="$rogue:$code/session-bin:/usr/bin:/bin" "$code/bin/agent-check" --harness omp "$AC_REQ" >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || ac_rc=$?
  ac_out=$(cat "$UG_TMPDIR/out")
  assert_eq 0 "$ac_rc" 'agent-check --harness omp exits 0'
  assert_eq '' "$ac_out" 'agy pin check does not run under --harness omp'
}

t_8_18() {
  ac_setup
  local code=$UG_TMPDIR/code store=$UG_TMPDIR/automations.json tz cmd
  code=$(cd "$code" && pwd -P) || fail 'cannot resolve the code dir'
  : >"$AC_REQ"
  sed -i '' 's/^dream=launchd$/dream=opencode/' "$code/facts"
  printf '{"data":[]}\n' >"$store"
  cat >"$code/bin/opencode" <<EOF
#!/bin/bash
[[ \$1 == api && \$2 == get ]] || exit 2
case \$3 in
  /api/experimental/automation) cat '$store' ;;
  /api/session/*) [[ -f '$code/session-present' ]] || exit 1; printf '{"data":{"id":"ses_underground_dream","location":{"directory":"/Users/ugagent"},"time":{"archived":1}}}\n' ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$code/bin/opencode"
  : >"$code/session-present"
  tz=$(readlink /etc/localtime 2>/dev/null) || tz=
  case $tz in
    */zoneinfo/*) tz=${tz##*/zoneinfo/} ;;
    *) tz= ;;
  esac
  cmd="/bin/bash $code/agent-dream >>/Library/Underground/logs/agent-dream.log 2>&1"

  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without the automation ($ac_err)"
  assert_eq 'the nightly dream automation is missing; run host/bin/ug-agent-setup' "$ac_out" \
    'agent-check warns when the opencode dream automation is missing'

  /usr/bin/jq -n --arg directory /Users/ugagent --arg command "$cmd" --arg tz "$tz" '
    {data: [{id: "aut_check", name: "underground nightly dream", directory: $directory,
      sessionID: "ses_underground_dream",
      trigger: ({type: "cron", cron: "0 4 * * *"} + (if $tz == "" then {} else {tz: $tz} end)),
      action: {type: "shell", command: $command}, status: "active"}]}' >"$store"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with a matching automation ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check prints nothing when the dream automation matches'

  /usr/bin/jq '.data[0].trigger.cron = "0 3 * * *"' "$store" >"$store.new" && mv "$store.new" "$store"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with a different automation ($ac_err)"
  assert_contains 'the nightly dream automation differs (name underground nightly dream, cron 0 3 * * *, ' "$ac_out" \
    'agent-check warns when the dream automation differs'

  /usr/bin/jq '.data += [.data[0] + {id: "aut_two"}]' "$store" >"$store.new" && mv "$store.new" "$store"
  ac_run "$AC_REQ"
  assert_eq 'there are 2 nightly dream automations; run host/bin/ug-agent-setup' "$ac_out" \
    'agent-check warns when the dream automation is duplicated'

  /usr/bin/jq '.data = [.data[0]]' "$store" >"$store.new" && mv "$store.new" "$store"
  mv "$code/session-present" "$code/session-present.away"
  ac_run "$AC_REQ"
  assert_eq 'the nightly dream session is missing; run host/bin/ug-agent-setup' "$ac_out" \
    'agent-check warns when the dedicated session is missing'
  mv "$code/session-present.away" "$code/session-present"
}

t_8_19() {
  ac_setup
  local code=$UG_TMPDIR/code store=$UG_TMPDIR/automations.json
  code=$(cd "$code" && pwd -P) || fail 'cannot resolve the code dir'
  : >"$AC_REQ"
  printf '{"data":[]}\n' >"$store"
  cat >"$code/bin/opencode" <<EOF
#!/bin/bash
[[ \$1 == api && \$2 == get && \$3 == /api/experimental/automation ]] || exit 2
cat '$store'
EOF
  chmod +x "$code/bin/opencode"

  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without an opencode trigger in launchd mode ($ac_err)"
  assert_eq '' "$ac_out" 'launchd mode prints nothing when no opencode automation exists'

  /usr/bin/jq -n '{data: [{id: "aut_old", name: "old dream name", projectID: "p", directory: "/Users/ugagent",
    sessionID: "ses_underground_dream", trigger: {type: "cron", cron: "0 4 * * *"},
    action: {type: "shell", command: "/bin/true"}, status: "active"}]}' >"$store"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with a leftover in the dream session ($ac_err)"
  assert_eq 'the opencode nightly dream automation still exists; launchd also runs the dream, so it can run twice. run host/bin/ug-agent-setup'     "$ac_out" 'launchd mode warns about an automation in the dedicated session'

  /usr/bin/jq '.data[0].sessionID = "ses_other" | .data[0].name = "underground nightly dream"' "$store" >"$store.new" && mv "$store.new" "$store"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with a leftover under the reserved name ($ac_err)"
  assert_eq 'the opencode nightly dream automation still exists; launchd also runs the dream, so it can run twice. run host/bin/ug-agent-setup'     "$ac_out" 'launchd mode warns about an automation under the reserved name'
}

t_8_22() {
  ac_setup
  ac_requirements \
    'opencode service env OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1: the service otherwise loads the placed CLAUDE.md prompt'
  cat >"$UG_TMPDIR/code/bin/opencode" <<STUB
#!/bin/bash
[[ \$1 == api && \$2 == get && \$3 == /api/experimental/automation ]] && { printf '{"data":[]}\n'; exit 0; }
[[ \$1 == service && \$2 == get && \$3 == env && \$4 == OPENCODE_DISABLE_CLAUDE_CODE_PROMPT ]] || exit 2
if [[ -f '$UG_TMPDIR/service-env' ]]; then cat '$UG_TMPDIR/service-env'; fi
STUB
  chmod +x "$UG_TMPDIR/code/bin/opencode" || fail 'cannot write the opencode stub'

  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when the service env is unset ($ac_err)"
  assert_eq 'the OpenCode service env OPENCODE_DISABLE_CLAUDE_CODE_PROMPT is unset; underground needs 1: the service otherwise loads the placed CLAUDE.md prompt. run host/bin/ug-agent-setup as the owner' \
    "$ac_out" 'agent-check warns when the service env is unset'

  printf '1\n' >"$UG_TMPDIR/service-env"
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when the service env is 1 ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check accepts OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1'

  printf '0\n' >"$UG_TMPDIR/service-env"
  ac_run "$AC_REQ"
  assert_eq 'the OpenCode service env OPENCODE_DISABLE_CLAUDE_CODE_PROMPT is 0; underground needs 1: the service otherwise loads the placed CLAUDE.md prompt. run host/bin/ug-agent-setup as the owner' \
    "$ac_out" 'agent-check warns when the service env is not 1'

  ac_run --harness omp "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check skips the OpenCode service env under another harness'

  rm -f "$UG_TMPDIR/code/bin/opencode" || fail 'cannot remove the opencode stub'
  ac_run "$AC_REQ"
  assert_contains 'agent-check cannot read the OpenCode service env (opencode is not on PATH), so the service env values that underground needs are not checked' \
    "$ac_out" 'agent-check warns once when opencode is not on PATH'
}

t_8_24() {
  ac_setup
  local code=$UG_TMPDIR/code self tmpdir table env_dir pin oc_bin
  code=$(cd "$code" && pwd -P) || fail 'cannot resolve the code dir'
  pin=$(sed -n 's/^opencode=//p' "$UG_REPO_ROOT/VERSIONS") || pin=
  [[ -n $pin ]] || fail 'VERSIONS has no opencode pin'
  oc_bin=${code%/code}/opencode/$pin/opencode
  self=$(id -un)
  tmpdir=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR) || fail 'cannot read the user temp dir'
  table=$UG_TMPDIR/ps-table
  env_dir=$UG_TMPDIR/ps-env
  mkdir -p "$env_dir" || fail 'cannot make the process fixtures'
  printf '#!/bin/sh\nexit 0\n' >"$code/bin/claude" && chmod +x "$code/bin/claude" ||
    fail 'cannot write the claude marker'
  cat >"$AC_STUBS/ps" <<EOF
#!/bin/bash
case "\$1" in
  -axo) cat '$table' ;;
  eww) cat "$env_dir/\${5}" 2>/dev/null ;;
  *) exit 1 ;;
esac
EOF
  chmod +x "$AC_STUBS/ps" || fail 'cannot write the ps stub'
  : >"$AC_REQ"

  ps_line() { printf '100 %s %s serve --service\n' "$1" "$oc_bin" >"$table"; }
  ps_env() {
    printf '%s serve --service PATH=%s HOME=%s TMPDIR=%s OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=%s%s\n' \
      "$oc_bin" "$1" "$2" "$3" "$4" "${5:-}" >"$env_dir/100"
  }

  sed "s|^agent_home=.*|agent_home=$AC_HOME|" "$code/facts" >"$code/facts.new" && mv "$code/facts.new" "$code/facts" ||
    fail 'cannot point the test facts at the scratch home'

  ps_line "$self"
  ps_env "$code/bin:/usr/bin:/bin" "$AC_HOME" "$tmpdir" 1
  ac_run "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with a service in the agent environment ($ac_err)"
  assert_eq '' "$ac_out" 'no warning for a service in the agent environment'

  ps_env "$AC_HOME/.local/bin:/usr/bin:/bin" "$AC_HOME" "$tmpdir" 1
  ac_run "$AC_REQ"
  assert_eq "the OpenCode service (pid 100) did not get the agent environment (PATH cannot find claude); restart it: /usr/bin/env -i $code/agent-opencode --restart" \
    "$ac_out" 'agent-check warns when the service PATH cannot find claude'

  ps_env "$code/bin:/usr/bin:/bin" /Users/someone "$tmpdir" 1
  ac_run "$AC_REQ"
  assert_contains "HOME is /Users/someone, not $AC_HOME" "$ac_out" 'agent-check warns when the service HOME is another home'

  ps_env "$code/bin:/usr/bin:/bin" "$AC_HOME" /tmp 1
  ac_run "$AC_REQ"
  assert_contains 'TMPDIR is /tmp' "$ac_out" 'agent-check warns when the service TMPDIR is another one'

  ps_env "$code/bin:/usr/bin:/bin" "$AC_HOME" "$tmpdir" 0
  ac_run "$AC_REQ"
  assert_contains 'OPENCODE_DISABLE_CLAUDE_CODE_PROMPT is not 1' "$ac_out" \
    'agent-check warns when the service lacks the prompt flag'

  ps_env "$code/bin:/usr/bin:/bin" "$AC_HOME" "$tmpdir" 1 ' SUDO_USER=somecaller SUDO_UID=987654321'
  ac_run "$AC_REQ"
  assert_eq "the OpenCode service (pid 100) did not get the agent environment (SUDO_USER is set, SUDO_UID is set); restart it: /usr/bin/env -i $code/agent-opencode --restart" \
    "$ac_out" 'agent-check warns when the service carries caller-only variables'
  [[ $ac_out != *somecaller* && $ac_out != *987654321* ]] ||
    fail 'the warning must not print the caller variable values'

  printf '%s serve --service PATH=%s TMPDIR=%s OPENCODE_DISABLE_CLAUDE_CODE_PROMPT=1\n' \
    "$oc_bin" "$AC_HOME/.local/bin:/usr/bin:/bin" "$tmpdir" >"$env_dir/100"
  ac_run "$AC_REQ"
  assert_eq "the OpenCode service (pid 100) did not get the agent environment (HOME is unset, PATH cannot find claude); restart it: /usr/bin/env -i $code/agent-opencode --restart" \
    "$ac_out" 'agent-check reports a missing HOME and still checks PATH'

  ps_line stranger
  ac_run "$AC_REQ"
  assert_eq "the OpenCode service (pid 100) runs as stranger, not $self, so it did not get the agent environment; the owner stops it with sudo kill 100 and starts it with sudo -u $self -H /usr/bin/env -i $code/agent-opencode --once" \
    "$ac_out" 'agent-check warns when the service runs as another user and names the owner commands'

  ps_line "$self"
  rm -f "$env_dir/100" || fail 'cannot remove the process env'
  ac_run "$AC_REQ"
  assert_eq "agent-check cannot read the environment of the OpenCode service (pid 100), so its PATH is not checked" \
    "$ac_out" 'agent-check warns when the service environment is unreadable'
}

t_8_25() {
  local code
  ac_setup
  code=$UG_TMPDIR/code
  ac_requirements \
    'hermes setting hooks_auto_accept=true: the managed shell hook loads without an interactive prompt' \
    'guard hermes/config.yaml: the managed hermes config' \
    'guard hermes/guard.py: the hermes guard executable' \
    'hermes skill helper: the helper skill' \
    'hermes auth: the hermes model' \
    'hermes pin: the pinned hermes binary'
  ac_stat 'root:wheel 0555'
  printf 'engine-key\n' >"$UG_TMPDIR/engine-key" || fail 'cannot write the engine key'

  ac_run --harness omp "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness omp exits 0 with hermes requirements ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check --harness omp skips hermes settings, guards, auth and pin'

  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 on unmet hermes requirements ($ac_err)"
  assert_eq "$code/hermes/config.yaml is missing; underground needs it: the managed hermes config. run host/bin/ug-agent-setup as the owner
$code/hermes/guard.py is missing; underground needs it: the hermes guard executable. run host/bin/ug-agent-setup as the owner
hermes setting hooks_auto_accept is unset; underground needs true: the managed shell hook loads without an interactive prompt. run host/bin/ug-agent-setup as the owner
the hermes helper skill is missing; underground needs it: the helper skill. add it to your agent-config skills/ or install it in Hermes
~/.hermes/config.yaml is missing, so hermes has no model.default; underground needs it: the hermes model. set it in your agent-config models.yml" "$ac_out" \
    'agent-check reports missing hermes guards, setting, skill and auth'

  mkdir -p "$code/hermes" "$AC_HOME/.hermes/skills/helper" "$AC_HOME/.local/bin" "$code/session-bin" ||
    fail 'cannot make the hermes check fixture dirs'
  printf 'hooks_auto_accept: true\n' >"$code/hermes/config.yaml" || fail 'cannot write the managed hermes config'
  printf '#!/usr/bin/env python3\n' >"$code/hermes/guard.py" || fail 'cannot write the hermes guard'
  printf 'model:\n  default: openrouter/test\nhooks_auto_accept: false\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the user hermes config'
  : >"$AC_HOME/.hermes/skills/helper/SKILL.md" || fail 'cannot write the hermes skill'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 with met hermes requirements ($ac_err)"
  assert_eq '' "$ac_out" 'managed hermes config overrides the user config and met checks print nothing'

  printf 'model:\n  default: [\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the invalid user hermes config'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 with invalid user yaml ($ac_err)"
  assert_eq 'agent-check cannot read the hermes settings (~/.hermes/config.yaml is not valid yaml), so 1 hermes settings that underground needs are not checked
~/.hermes/config.yaml is not valid yaml, so hermes has no model.default; underground needs it: the hermes model. set it in your agent-config models.yml' \
    "$ac_out" 'agent-check reports an invalid user hermes config'
  printf 'hooks_auto_accept: false\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the user hermes config without a model'
  ac_run --harness hermes "$AC_REQ"
  assert_eq '~/.hermes/config.yaml has no model.default; underground needs it: the hermes model. set it in your agent-config models.yml' \
    "$ac_out" 'agent-check requires a model.default in the user hermes config'
  printf 'model: openrouter/test\nhooks_auto_accept: false\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write a string model in the user hermes config'
  ac_run --harness hermes "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check accepts a non-empty string model in the user hermes config'
  printf 'model:\n  default: openrouter/test\nhooks_auto_accept: false\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot restore the user hermes config'

  ac_stat 'root:wheel 0444'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 with a non-executable guard ($ac_err)"
  assert_eq "$code/hermes/guard.py has mode 0444 that is not executable by others; underground needs it: the hermes guard executable. run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check requires the hermes guard to be executable by others'
  ac_stat 'root:wheel 0555'

  printf '#!/bin/sh\nexit 0\n' >"$AC_STUBS/hermes" && chmod +x "$AC_STUBS/hermes" || fail 'cannot write the rogue hermes stub'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 with a rogue PATH hermes ($ac_err)"
  assert_contains 'hermes on PATH resolves to ' "$ac_out" 'agent-check warns when a PATH entry shadows hermes'
  assert_contains 'instead of ' "$ac_out" 'agent-check names the pinned hermes session-bin path'
  rm -f "$AC_STUBS/hermes" || fail 'cannot remove the rogue hermes stub'

  printf '#!/bin/sh\nexit 0\n' >"$AC_HOME/.local/bin/hermes" && chmod +x "$AC_HOME/.local/bin/hermes" ||
    fail 'cannot write the local hermes file'
  ac_run --harness hermes "$AC_REQ"
  assert_eq '~/.local/bin/hermes exists; the pinned hermes binary. remove it with trash ~/.local/bin/hermes' \
    "$ac_out" 'agent-check warns about unmanaged ~/.local/bin/hermes'
  rm -f "$AC_HOME/.local/bin/hermes" || fail 'cannot remove the local hermes file'
  printf '#!/bin/sh\nexit 0\n' >"$code/session-bin/hermes" && chmod +x "$code/session-bin/hermes" ||
    fail 'cannot write the pinned hermes file'
  ln -s "$code/session-bin/hermes" "$AC_HOME/.local/bin/hermes" || fail 'cannot link local hermes into code/'
  ac_run --harness hermes "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check accepts ~/.local/bin/hermes symlinked into code/'
}

t_8_26() {
  ac_setup
  ac_requirements \
    'hermes file .hermes/config.yaml: underground places the Hermes config from agent-config' \
    'hermes auth: the hermes model'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 on unmet hermes config requirements ($ac_err)"
  assert_eq "~/.hermes/config.yaml is missing; underground needs it: underground places the Hermes config from agent-config. add it to your agent-config
~/.hermes/config.yaml is missing, so hermes has no model.default; underground needs it: the hermes model. set it in your agent-config models.yml
the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" "$ac_out" \
    'agent-check asks for ~/.hermes/config.yaml, points model.default at agent-config and warns about the missing supervisor'

  mkdir -p "$AC_HOME/.hermes" || fail 'cannot make the user hermes dir'
  printf 'model:\n  provider: claude-agent\n  default: openrouter/test\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the user hermes config'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check accepts the synced hermes config, claude-agent provider and model.default but warns about the missing supervisor'

  printf 'hooks_auto_accept: false\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the user hermes config without a model'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "~/.hermes/config.yaml has no model.default; underground needs it: the hermes model. set it in your agent-config models.yml
the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check points a missing model.default at agent-config models.yml'

  printf 'model:\n  provider: anthropic\n  default: claude-opus-5-5\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the wrong-provider hermes config'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "~/.hermes/config.yaml has model.provider anthropic, not claude-agent; underground needs claude-agent: Hermes uses its own claude-agent provider. set the default to claude-agent/<model> in your agent-config models.yml
the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check flags a wrong Hermes model provider and points at models.yml'

  printf 'model:\n  provider: claude-agent\n  default: opus\n' >"$AC_HOME/.hermes/config.yaml" || fail 'cannot write the claude-agent hermes config'
  mkdir -p "$AC_HOME/.hermes/installs" || fail 'cannot make the empty hermes installs dir'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check accepts an empty ~/.hermes/installs directory'

  mkdir -p "$AC_HOME/.hermes/installs/5a475636a610caa5" || fail 'cannot write a Hermes install state row'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "the Hermes supervisor $UG_TMPDIR/code/agent-hermes is missing; run host/bin/ug-agent-setup as the owner
~/.hermes/installs is not empty; Hermes keeps installed packages and runtimes there outside the pinned setup. inspect it and remove unneeded entries with trash <path>" \
    "$ac_out" 'agent-check warns when ~/.hermes/installs is not empty'
  [[ -d $AC_HOME/.hermes/installs/5a475636a610caa5 ]] || fail 'agent-check must not delete ~/.hermes/installs state'
  ac_run --harness omp "$AC_REQ"
  [[ $ac_out != *'.hermes/installs'* ]] || fail "--harness omp must not check ~/.hermes/installs: $ac_out"
}

t_8_27() {
  local code root tmpdir ps_table ps_env gateway line
  ac_setup
  code=$(cd "$UG_TMPDIR/code" && pwd -P) || fail 'cannot resolve the code dir'
  root=$(cd "$UG_TMPDIR" && pwd -P) || fail 'cannot resolve the scratch dir'
  : >"$AC_REQ"
  tmpdir=$(/usr/bin/getconf DARWIN_USER_TEMP_DIR) || fail 'cannot read the user temp dir'
  ps_table=$UG_TMPDIR/ps-gateway
  ps_env=$UG_TMPDIR/ps-gateway-env
  gateway=$root/hermes/1/venv/bin/hermes
  mkdir -p "$ps_env" "${gateway%/*}" || fail 'cannot make the gateway process fixture dirs'
  printf '#!/bin/sh\nexit 0\n' >"$gateway" && chmod +x "$gateway" || fail 'cannot write the gateway binary marker'
  cat >"$code/agent-hermes" <<EOF
#!/bin/bash
case \${1:-} in
  --password-set)
    if [[ -f '$UG_TMPDIR/password-rc' ]]; then
      cat '$UG_TMPDIR/password-out' 2>/dev/null
      exit "\$(cat '$UG_TMPDIR/password-rc')"
    fi
    exit 0
    ;;
  --address)
    [[ -f '$UG_TMPDIR/address' ]] || exit 1
    cat '$UG_TMPDIR/address'
    ;;
  --healthy)
    if [[ -f '$UG_TMPDIR/healthy-rc' ]]; then
      exit "\$(cat '$UG_TMPDIR/healthy-rc')"
    fi
    exit 0
    ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$code/agent-hermes" || fail 'cannot write the agent-hermes stub'
  cat >"$AC_STUBS/launchctl" <<EOF
#!/bin/bash
if [[ \${1:-} == print && \${2:-} == system/com.underground.agent-hermes ]]; then
  [[ -f '$UG_TMPDIR/launchd' ]] || exit 113
  cat '$UG_TMPDIR/launchd'
  exit 0
fi
exit 1
EOF
  cat >"$AC_STUBS/ps" <<EOF
#!/bin/bash
case "\$1" in
  -axo) cat '$ps_table' 2>/dev/null ;;
  eww) cat "$ps_env/\${5}" 2>/dev/null ;;
  *) exit 1 ;;
esac
EOF
  cat >"$AC_STUBS/lsof" <<EOF
#!/bin/bash
cat '$UG_TMPDIR/lsof' 2>/dev/null
EOF
  chmod +x "$AC_STUBS/launchctl" "$AC_STUBS/ps" "$AC_STUBS/lsof" ||
    fail 'cannot write the gateway check stubs'
  printf '100.64.0.5\n' >"$UG_TMPDIR/address"
  printf '\tpid = 4242\n' >"$UG_TMPDIR/launchd"
  printf 'Hermes  100 ugagent 20u IPv4 0x0 0t0 TCP 100.64.0.5:9120 (LISTEN)\n' >"$UG_TMPDIR/lsof"
  line="$gateway gateway run HOME=$AC_HOME TMPDIR=$tmpdir PATH=${gateway%/*}:/usr/bin:/bin HERMES_HOME=$AC_HOME/.hermes HERMES_MANAGED_DIR=$code/hermes HERMES_SAFE_MODE=0 HERMES_IGNORE_USER_CONFIG=0"
  printf '100 %s %s\n' "$(id -un)" "$line" >"$ps_table"
  printf '%s\n' "$line" >"$ps_env/100"
  sed "s|^agent_home=.*|agent_home=$AC_HOME|" "$code/facts" >"$code/facts.new" &&
    mv "$code/facts.new" "$code/facts" || fail 'cannot point the gateway facts at the scratch home'

  ac_run --harness omp "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check --harness omp skips the Hermes gateway checks'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 with a healthy gateway ($ac_err)"
  assert_eq '' "$ac_out" 'a healthy Hermes gateway service, password, process and listener give no warning'

  printf '1\n' >"$UG_TMPDIR/healthy-rc"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the Hermes gateway is not answering http://100.64.0.5:9120/api/health; the owner restarts it: sudo launchctl kickstart -k system/com.underground.agent-hermes' \
    "$ac_out" 'agent-check warns when the Hermes gateway health probe fails'
  rm -f "$UG_TMPDIR/healthy-rc"

  rm -f "$UG_TMPDIR/launchd"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the com.underground.agent-hermes launchd service is missing; run host/bin/ug-agent-setup as the owner' \
    "$ac_out" 'agent-check warns when the Hermes gateway launchd service is missing'
  printf 'state = waiting\n' >"$UG_TMPDIR/launchd"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the com.underground.agent-hermes launchd service is not running; the owner runs: sudo launchctl kickstart -k system/com.underground.agent-hermes' \
    "$ac_out" 'agent-check warns when the Hermes gateway launchd service is not running'
  printf 'state = running\n' >"$UG_TMPDIR/launchd"
  ac_run --harness hermes "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check accepts a running Hermes gateway launchd service without a pid'
  printf '\tpid = 4242\n' >"$UG_TMPDIR/launchd"

  printf '1\n' >"$UG_TMPDIR/password-rc"
  : >"$UG_TMPDIR/password-out"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the Hermes gateway password is missing; run hermes webapp password in a herdr-core terminal' \
    "$ac_out" 'agent-check warns when the Hermes gateway password is missing'
  rm -f "$UG_TMPDIR/password-rc" "$UG_TMPDIR/password-out"

  ac_run --harness hermes "$AC_REQ"
  assert_eq '' "$ac_out" 'a Hermes gateway process with the agent environment gives no warning'

  printf '100 stranger %s\n' "$line" >"$ps_table"
  ac_run --harness hermes "$AC_REQ"
  assert_eq "the Hermes gateway (pid 100) runs as stranger, not $(id -un), so it did not get the agent environment; the owner stops the manual gateway with sudo kill 100 and restarts the service: sudo launchctl kickstart -k system/com.underground.agent-hermes" \
    "$ac_out" 'agent-check warns when the Hermes gateway runs as another user'
  printf '100 %s %s\n' "$(id -un)" "$line" >"$ps_table"

  rm -f "$ps_env/100"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'agent-check cannot read the environment of the Hermes gateway (pid 100), so its environment is not checked' \
    "$ac_out" 'agent-check warns when the Hermes gateway environment is unreadable'
  printf '%s\n' "$gateway gateway run HOME=$AC_HOME TMPDIR=/tmp PATH=$AC_HOME/.local/bin:/usr/bin:/bin HERMES_HOME=/wrong HERMES_MANAGED_DIR=/wrong HERMES_SAFE_MODE=1 HERMES_IGNORE_USER_CONFIG=1 SUDO_USER=caller" >"$ps_env/100"
  ac_run --harness hermes "$AC_REQ"
  assert_contains 'the Hermes gateway (pid 100) did not get the agent environment (' "$ac_out" \
    'agent-check warns when the Hermes gateway environment differs'
  assert_contains 'TMPDIR is /tmp' "$ac_out" 'agent-check names a wrong Hermes gateway TMPDIR'
  assert_contains 'PATH cannot find hermes' "$ac_out" 'agent-check names a Hermes gateway PATH without hermes'
  assert_contains 'HERMES_HOME is /wrong, not ' "$ac_out" 'agent-check names a wrong Hermes gateway HERMES_HOME'
  assert_contains 'HERMES_MANAGED_DIR is /wrong, not ' "$ac_out" 'agent-check names a wrong Hermes gateway HERMES_MANAGED_DIR'
  assert_contains 'HERMES_SAFE_MODE is 1, not 0' "$ac_out" 'agent-check names a wrong Hermes gateway safe mode'
  assert_contains 'HERMES_IGNORE_USER_CONFIG is 1, not 0' "$ac_out" 'agent-check names a wrong Hermes gateway user config flag'
  assert_contains 'SUDO_USER is set' "$ac_out" 'agent-check names a caller variable on the Hermes gateway'
  assert_contains 'stop the manual gateway with kill 100 and restart the service: sudo launchctl kickstart -k system/com.underground.agent-hermes' "$ac_out" \
    'agent-check names the Hermes gateway restart command'
  printf '%s\n' "$line" >"$ps_env/100"
  printf '100 %s %s\n' "$(id -un)" "$line" >"$ps_table"

  printf 'Hermes  101 ugagent 20u IPv4 0x0 0t0 TCP 100.64.0.5:9120 (LISTEN)\n' >"$UG_TMPDIR/lsof"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the Hermes gateway is not listening on 100.64.0.5:9120; the owner restarts it: sudo launchctl kickstart -k system/com.underground.agent-hermes' \
    "$ac_out" 'agent-check ignores a listener owned by another pid'
  printf 'Hermes  100 ugagent 20u IPv4 0x0 0t0 TCP 100.64.0.5:9120 (LISTEN)\n' >"$UG_TMPDIR/lsof"

  rm -f "$UG_TMPDIR/address"
  ac_run --harness hermes "$AC_REQ"
  assert_eq "agent-check cannot read the Hermes gateway address ($UG_TMPDIR/code/agent-hermes --address failed), so its listener is not checked" \
    "$ac_out" 'agent-check warns when the Hermes gateway address fails'
  printf '100.64.0.5\n' >"$UG_TMPDIR/address"
  : >"$UG_TMPDIR/lsof"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the Hermes gateway is not listening on 100.64.0.5:9120; the owner restarts it: sudo launchctl kickstart -k system/com.underground.agent-hermes' \
    "$ac_out" 'agent-check warns when nothing listens on the Hermes gateway tailnet address'
  printf 'Hermes  100 ugagent 20u IPv4 0x0 0t0 TCP 100.64.0.9:9120 (LISTEN)\n' >"$UG_TMPDIR/lsof"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'the Hermes gateway is not listening on 100.64.0.5:9120; the owner restarts it: sudo launchctl kickstart -k system/com.underground.agent-hermes' \
    "$ac_out" 'agent-check ignores a listener on another address'
  printf 'Hermes  100 ugagent 20u IPv4 0x0 0t0 TCP [fd7a:115c:a1e0::1]:9120 (LISTEN)\n' >"$UG_TMPDIR/lsof"
  printf 'fd7a:115c:a1e0::1\n' >"$UG_TMPDIR/address"
  ac_run --harness hermes "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check accepts an IPv6 tailnet Hermes gateway listener'
  rm -f "$AC_STUBS/lsof"
  printf '100.64.0.5\n' >"$UG_TMPDIR/address"
  ac_run --harness hermes "$AC_REQ"
  assert_eq 'agent-check cannot read the Hermes gateway listener (lsof is not on PATH), so its listener is not checked' \
    "$ac_out" 'agent-check warns when lsof is missing'
}

t_8_28() {
  local code calls rogue_calls auth missing_modules missing_policy missing_entries
  ac_setup
  code=$UG_TMPDIR/code
  calls=$UG_TMPDIR/hermes.calls
  rogue_calls=$UG_TMPDIR/rogue-hermes.calls
  ac_requirements 'hermes pin: the pinned hermes binary'
  ac_hermes_launcher() {
    cat >"$code/bin/hermes" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$calls'
case \${1:-} in
  --ug-check-extras) $1 ;;
  --ug-check-policy) ${2:-exit 0} ;;
  *) exit 2 ;;
esac
EOF
    chmod +x "$code/bin/hermes" || fail 'cannot write the installed hermes launcher'
  }

  ac_hermes_launcher 'exit 0'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness hermes exits 0 when the installed hermes modules check passes ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check prints nothing when the installed hermes has all modules'
  assert_eq $'--ug-check-extras\n--ug-check-policy' "$(cat "$calls")" 'agent-check calls the installed hermes launcher with --ug-check-extras and --ug-check-policy'

  : >"$calls"
  ac_hermes_launcher 'printf "anthropic\nmcp\n"; exit 1'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when hermes reports missing modules ($ac_err)"
  assert_eq 'the installed hermes is missing modules: anthropic, mcp; run host/bin/ug-agent-setup as the owner' \
    "$ac_out" 'agent-check reports every missing hermes module and points at setup'

  ac_hermes_launcher 'exit 1'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when the hermes modules check fails ($ac_err)"
  assert_eq "agent-check cannot read the installed hermes modules ($code/bin/hermes --ug-check-extras failed); run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check fails clearly when the hermes modules check fails without module names'

  ac_hermes_launcher 'exit 0' 'printf "hermes policy: remove the Anthropic Claude Code OAuth credential from ~/.hermes/auth.json\n" >&2; exit 1'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when the hermes policy check fails ($ac_err)"
  assert_eq 'hermes policy: remove the Anthropic Claude Code OAuth credential from ~/.hermes/auth.json' "$ac_out" \
    'agent-check prints the launcher policy error from stderr on stdout'
  assert_eq '' "$ac_err" 'agent-check keeps the launcher policy error off its own stderr'

  ac_hermes_launcher 'exit 0' 'exit 1'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 when the hermes policy check fails without an error ($ac_err)"
  assert_eq "agent-check cannot read the hermes policy ($code/bin/hermes --ug-check-policy failed); run host/bin/ug-agent-setup as the owner" \
    "$ac_out" 'agent-check fails clearly when the hermes policy check fails without an error'

  ac_hermes_launcher 'printf "anthropic\n"; exit 1'
  : >"$calls"
  ac_run --harness omp "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check --harness omp exits 0 with a failing hermes modules check ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check --harness omp skips the hermes modules check'
  assert_eq '' "$(cat "$calls")" 'agent-check --harness omp does not call the hermes launcher'

  mkdir -p "$code/session-bin" || fail 'cannot make the session-bin dir'
  cat >"$code/session-bin/hermes" <<EOF
#!/bin/bash
printf '%s\n' "\$*" >>'$rogue_calls'
printf 'rogue-module\n'
exit 1
EOF
  chmod +x "$code/session-bin/hermes" || fail 'cannot write the session hermes launcher'
  ln -s "$code/session-bin/hermes" "$AC_STUBS/hermes" || fail 'cannot link the path hermes launcher'
  ac_hermes_launcher 'exit 0'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 with another hermes on PATH ($ac_err)"
  assert_eq '' "$ac_out" 'agent-check ignores hermes on PATH and calls the installed launcher'
  assert_eq '' "$(cat "$rogue_calls" 2>/dev/null || true)" 'agent-check does not call the hermes found on PATH'

  auth=$AC_HOME/.hermes/auth.json
  mkdir -p "$AC_HOME/.hermes" || fail 'cannot make the hermes auth dir'
  missing_modules="agent-check cannot read the installed hermes modules ($code/bin/hermes --ug-check-extras failed); run host/bin/ug-agent-setup as the owner"
  missing_policy="the hermes policy check is unavailable ($code/bin/hermes is missing); run host/bin/ug-agent-setup as the owner"
  missing_entries='~/.hermes/auth.json has Anthropic credential entries; inspect them manually'
  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"a","label":"claude_code","auth_type":"oauth","source":"claude_code","access_token":"sk-ant-oat01-FAKE-TOKEN-MARKER","secret_fingerprint":"sha256:0123456789abcdef"}]}}' >"$auth" ||
    fail 'cannot write the claude_code auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq '' "$ac_out" 'agent-check leaves the hermes policy check to the installed launcher'

  mv "$code/bin/hermes" "$UG_TMPDIR/hermes.launcher.away" || fail 'cannot move the installed hermes launcher'
  ac_run --harness hermes "$AC_REQ"
  assert_eq 0 "$ac_rc" "agent-check exits 0 without the hermes launcher and with an Anthropic credential ($ac_err)"
  assert_eq "$missing_modules
$missing_policy
$missing_entries" "$ac_out" 'agent-check warns the hermes policy is unavailable and flags Anthropic credential entries'
  [[ $ac_out != *FAKE-TOKEN-MARKER* && $ac_out != *secret_fingerprint* && $ac_err != *FAKE-TOKEN-MARKER* ]] ||
    fail 'agent-check printed an auth store secret'

  rm -f "$auth" || fail 'cannot remove the hermes auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy" "$ac_out" 'agent-check warns the hermes policy is unavailable without an auth store'

  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"b","label":"manual","auth_type":"oauth","source":"manual:hermes_pkce","access_token":"FAKE-MANUAL-MARKER"}]}}' >"$auth" ||
    fail 'cannot write the manual OAuth auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy
$missing_entries" "$ac_out" 'agent-check flags a manual OAuth Anthropic credential entry'
  [[ $ac_out != *FAKE-MANUAL-MARKER* ]] || fail 'agent-check printed the manual OAuth secret'

  printf '%s\n' '{"credential_pool":{"anthropic":[{"id":"c","auth_type":"api_key","source":"manual","access_token":"sk-ant-api03-FAKE-API-MARKER"}]}}' >"$auth" ||
    fail 'cannot write the API key auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy
$missing_entries" "$ac_out" 'agent-check flags any nonempty Anthropic credential entry'
  [[ $ac_out != *FAKE-API-MARKER* ]] || fail 'agent-check printed the Anthropic API key'

  printf '%s\n' '{"credential_pool":{"nous":[{"id":"d","auth_type":"oauth","source":"device_code","access_token":"FAKE-NOUS-MARKER"}]},"providers":{"openai-codex":{"tokens":{"access_token":"FAKE-CODEX-MARKER"}}}}' >"$auth" ||
    fail 'cannot write the non-Anthropic auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy" "$ac_out" 'agent-check accepts non-Anthropic credential entries without the launcher'

  printf '%s\n' '{"credential_pool":{"anthropic":[]},"providers":{"anthropic":{}}}' >"$auth" ||
    fail 'cannot write the empty Anthropic auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy" "$ac_out" 'agent-check accepts empty Anthropic credential sections'

  printf '%s\n' '{"providers":{"claude-code":{"id":"e","source":"manual"}}}' >"$auth" ||
    fail 'cannot write the alias provider auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy
$missing_entries" "$ac_out" 'agent-check flags a claude-code provider credential entry'

  printf 'not json\n' >"$auth" || fail 'cannot write the invalid hermes auth store'
  ac_run --harness hermes "$AC_REQ"
  assert_eq "$missing_modules
$missing_policy
agent-check cannot read the hermes auth file (~/.hermes/auth.json is not valid json), so Anthropic credential entries are not checked" "$ac_out" \
    'agent-check reports an unreadable hermes auth store without printing it'
}
