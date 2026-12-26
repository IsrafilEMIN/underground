# shellcheck shell=bash

tw_setup() {
  goal_10_setup
  TW_WISH=$US_ROOT/wish
  TW_TOOLS=$US_ROOT/tools
  mkdir -p "$TW_WISH" "$TW_TOOLS" && chmod 755 "$TW_WISH" "$TW_TOOLS" ||
    fail 'cannot make the tool folders'
  while IFS= read -r line || [[ -n $line ]]; do
    case $line in
      wish_dir=*) line="wish_dir=$TW_WISH" ;;
      tools_dir=*) line="tools_dir=$TW_TOOLS" ;;
    esac
    printf '%s\n' "$line"
  done <"$US_SRC/host/facts" >"$US_SRC/host/facts.new" &&
    mv "$US_SRC/host/facts.new" "$US_SRC/host/facts" ||
    fail 'cannot point the facts at the test folders'
}

tw_valid_list() {
  cat >"$G_WORK/tools.yml" <<'YAML'
format: 1
tools:
  - name: gh
    version: "2.103.3"
    kind: zip
    url: https://example.invalid/gh_2.103.3_macOS_arm64.zip
    sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
    program: bin/gh
    strip: 1
    test: [--version]
    test_seconds: 15
YAML
}

tw_simple_list() {
  cat >"$G_WORK/tools.yml" <<'YAML'
format: 1
tools:
  - name: gh
    version: "2.103.3"
    url: https://example.invalid/gh.zip
    sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
YAML
}

tw_commit() { us_git -C "$G_WORK" rev-parse HEAD; }

tw_mtime() {
  # Its number in the file system: a rewrite by rename changes it, also within the same second.
  ls -i "$1" | awk '{ print $1 }'
}

tw_result() {
  jq -n --argjson format 1 --arg commit "$1" --arg state "$2" \
    --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg text "${4:-}" --argjson tools "$3" \
    '{format: $format, commit: $commit, at: $at, state: $state, text: $text, tools: $tools}' \
    >"$TW_TOOLS/result.json" || fail 'cannot write the result'
  chmod 644 "$TW_TOOLS/result.json"
}

tw_base() {
  tw_setup
  tw_valid_list
  goal_10_push 'base tools'
  goal_10_sync
  assert_eq 0 "$us_rc" "the valid list syncs ($us_err)"
  TW_BASE=$(tw_commit)
}

tw_invalid() {
  goal_10_sync
  assert_eq 1 "$us_rc" "an invalid list ends with 1 ($us_err)"
  assert_eq 'begin tools-invalid ' "$(goal_10_alerts)" 'one tools-invalid alert'
  assert_contains "$1" "$(<"$G_ALERTS")" 'the alert names the invalid field'
  assert_eq "$TW_BASE" "$(jq -r .commit "$TW_WISH/tools.json")" 'the old wish stays'
}

t_36_1() {
  local om
  tw_base
  om=$US_AGENT/.omp/agent
  assert_eq 644 "$(ug_mode "$TW_WISH/tools.json")" 'the wish has mode 644'
  assert_eq 1 "$(jq -r .format "$TW_WISH/tools.json")" 'the wish has format 1'
  assert_eq "$TW_BASE" "$(jq -r .commit "$TW_WISH/tools.json")" 'the wish names the config commit'
  assert_eq 'gh 2.103.3 zip https://example.invalid/gh_2.103.3_macOS_arm64.zip bin/gh 1 15' \
    "$(jq -r '.tools[0] | "\(.name) \(.version) \(.kind) \(.url) \(.program) \(.strip) \(.test_seconds)"' "$TW_WISH/tools.json")" \
    'the wish holds each field in the list'
  assert_eq '["--version"]' "$(jq -c '.tools[0].test' "$TW_WISH/tools.json")" 'the wish holds the test words'
  assert_eq no "$([[ -e $om/tools.yml ]] && echo yes || echo no)" 'tools.yml is not placed in the agent omp folder'
  assert_eq 'theme: dark' "$(<"$om/config.yml")" 'the rest of the config repo is delivered'
  assert_eq ok "$(jq -r .state "$G_STATUS")" 'the status is ok'
  assert_eq '' "$(goal_10_alerts)" 'no alert was sent'
  local before
  before=$(tw_mtime "$TW_WISH/tools.json")
  sleep 1
  goal_10_sync
  assert_eq 0 "$us_rc" "the same list syncs again ($us_err)"
  assert_eq "$before" "$(tw_mtime "$TW_WISH/tools.json")" \
    'an unchanged wish is not written again'
}

t_36_2() {
  tw_base
  tw_simple_list
  ug_sed 's/name: gh/name: Bad/' "$G_WORK/tools.yml"
  goal_10_push 'bad name'
  tw_invalid 'entry 1: field name'
}

t_36_3() {
  tw_base
  cat >"$G_WORK/tools.yml" <<'YAML'
format: 1
tools:
  - name: gh
    version: "2.103.3"
    url: https://example.invalid/gh.zip
    sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
  - name: gh
    version: "2.104.0"
    url: https://example.invalid/gh2.zip
    sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
YAML
  goal_10_push 'duplicate name'
  tw_invalid 'field name is used more than once'
}

t_36_4() {
  tw_base
  tw_simple_list
  ug_sed 's/version: "2.103.3"/version: latest/' "$G_WORK/tools.yml"
  goal_10_push 'latest version'
  tw_invalid 'entry 1 (gh): field version'
}

t_36_5() {
  tw_base
  tw_simple_list
  printf '    kind: dmg\n' >>"$G_WORK/tools.yml"
  goal_10_push 'bad kind'
  tw_invalid 'field kind'
}

t_36_6() {
  tw_base
  tw_simple_list
  ug_sed 's|https://example.invalid/gh.zip|http://example.invalid/hunter2secret|' "$G_WORK/tools.yml"
  goal_10_push 'bad url'
  tw_invalid 'field url'
  assert_eq no "$(grep -q hunter2secret "$G_ALERTS" && echo yes || echo no)" 'the alert never shows the url value'
}

t_36_7() {
  tw_base
  tw_simple_list
  ug_sed 's/0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef/0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF/' "$G_WORK/tools.yml"
  goal_10_push 'uppercase sha'
  tw_invalid 'field sha256'
}

t_36_8() {
  tw_base
  tw_simple_list
  printf '    program: ../bin/gh\n' >>"$G_WORK/tools.yml"
  goal_10_push 'bad program'
  tw_invalid 'field program'
}

t_36_9() {
  tw_base
  tw_simple_list
  printf '    strip: 1\n' >>"$G_WORK/tools.yml"
  goal_10_push 'strip with bin'
  tw_invalid 'field strip'
}

t_36_10() {
  tw_base
  tw_simple_list
  printf '    test: []\n' >>"$G_WORK/tools.yml"
  goal_10_push 'empty test'
  tw_invalid 'field test'
}

t_36_11() {
  tw_base
  tw_simple_list
  printf '    test_seconds: 121\n' >>"$G_WORK/tools.yml"
  goal_10_push 'long test'
  tw_invalid 'field test_seconds'
}

t_36_12() {
  tw_base
  tw_simple_list
  ug_sed 's/^format: 1/format: 2/' "$G_WORK/tools.yml"
  goal_10_push 'bad format'
  tw_invalid 'field format'
  tw_simple_list
  printf '    extra: value\n' >>"$G_WORK/tools.yml"
  goal_10_push 'unknown field'
  goal_10_sync
  assert_eq 1 "$us_rc" 'an unknown entry field fails the sync'
  assert_contains 'entry 1 (gh): field extra is not known' \
    "$(jq -r '.messages[] | select(.id == "tools-invalid") | .text' "$G_STATUS")" \
    'the status names the unknown field'
  {
    printf 'format: 1\ntools:\n'
    for ((n = 1; n <= 101; n++)); do
      printf '  - name: t%s\n    version: "1"\n    url: https://example.invalid/t\n    sha256: 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' "$n"
    done
  } >"$G_WORK/tools.yml"
  goal_10_push 'too many tools'
  goal_10_sync
  assert_eq 1 "$us_rc" 'more than 100 tools fails the sync'
  assert_contains 'more than 100 entries' \
    "$(jq -r '.messages[] | select(.id == "tools-invalid") | .text' "$G_STATUS")" \
    'the status names the too long list'
}

t_36_13() {
  tw_base
  printf 'theme: light\n' >"$G_WORK/config.yml"
  {
    printf 'format: 1\ntools:\n'
    printf '  - name: gh\n    version: "2.103.3"\n    url: https://example.invalid/gh.zip\n    sha256: short\n'
  } >"$G_WORK/tools.yml"
  goal_10_push 'bad list and new config'
  goal_10_sync
  goal_10_sync
  assert_eq 1 "$us_rc" 'an invalid list fails the sync'
  assert_eq 'begin tools-invalid ' "$(goal_10_alerts)" 'exactly one tools-invalid alert'
  assert_eq 'theme: light' "$(<"$US_AGENT/.omp/agent/config.yml")" \
    'the rest of the config repo is still delivered'
  assert_eq "$TW_BASE" "$(jq -r .commit "$TW_WISH/tools.json")" 'the old wish stays'
  tw_valid_list
  goal_10_push 'fix the list'
  goal_10_sync
  assert_eq 0 "$us_rc" "the fixed list syncs ($us_err)"
  assert_eq 'begin tools-invalid end tools-invalid ' "$(goal_10_alerts)" 'one message says that it is solved'
}

t_36_14() {
  tw_base
  rm "$G_WORK/tools.yml"
  goal_10_push 'delete tools.yml'
  goal_10_sync
  assert_eq 0 "$us_rc" "a deleted tools.yml syncs ($us_err)"
  assert_eq 0 "$(jq '.tools | length' "$TW_WISH/tools.json")" 'the deleted list leaves an empty wish'
  assert_eq "$(tw_commit)" "$(jq -r .commit "$TW_WISH/tools.json")" 'the empty wish names the new commit'
  assert_eq '' "$(goal_10_alerts)" 'deleting the list sends no alert'

  tw_setup
  goal_10_sync
  assert_eq 0 "$us_rc" "a config repo without tools.yml syncs ($us_err)"
  assert_eq no "$([[ -e $TW_WISH/tools.json ]] && echo yes || echo no)" 'no wish is written without tools.yml'
  : >"$US_SOURCES"
  goal_10_sync
  assert_eq 0 "$us_rc" "without a config repo the sync works ($us_err)"
  assert_eq '' "$(goal_10_alerts)" 'without a config repo nothing alerts'
}

t_36_15() {
  tw_setup
  tw_valid_list
  goal_10_push 'list before the folder'
  rmdir "$TW_WISH"
  goal_10_sync
  assert_eq 1 "$us_rc" 'a missing wish folder with a list fails the sync'
  assert_eq 'begin wish-missing ' "$(goal_10_alerts)" 'one wish-missing alert'
  assert_eq no "$([[ -e $TW_WISH/tools.json ]] && echo yes || echo no)" 'no wish is written without the folder'
  assert_eq 'theme: dark' "$(<"$US_AGENT/.omp/agent/config.yml")" 'the config is delivered anyway'
  mkdir "$TW_WISH" && chmod 755 "$TW_WISH" || fail 'cannot make the wish folder again'
  goal_10_sync
  assert_eq 0 "$us_rc" "the list syncs when the folder is back ($us_err)"
  assert_eq 'begin wish-missing end wish-missing ' "$(goal_10_alerts)" 'one message says that the folder is solved'
  assert_eq 1 "$(jq '.tools | length' "$TW_WISH/tools.json")" 'the wish is written when the folder is back'

  tw_setup
  rmdir "$TW_WISH"
  goal_10_sync
  assert_eq 0 "$us_rc" "a missing wish folder without tools.yml is no problem ($us_err)"
  assert_eq '' "$(goal_10_alerts)" 'a missing wish folder without tools.yml alerts nobody'
}

t_36_16() {
  tw_base
  tw_result "$TW_BASE" working '[{"name":"gh","version":"2.103.3","exit":1,"text":"download failed"}]'
  goal_10_sync
  assert_eq 1 "$us_rc" 'a failed tool fails the sync'
  assert_eq 'begin tool-failed:gh ' "$(goal_10_alerts)" 'one tool-failed alert'
  assert_contains 'tool gh failed with exit 1' "$(<"$G_ALERTS")" 'the alert names the tool and its exit'
  assert_eq '' "$(jq -r '.facts[] | select(.name == "tool gh") | .text' "$G_STATUS")" 'a failed tool is not a status fact'
  goal_10_sync
  assert_eq 'begin tool-failed:gh ' "$(goal_10_alerts)" 'the same failure alerts once'
  tw_result "$TW_BASE" working '[{"name":"gh","version":"2.103.3","exit":0,"text":""}]'
  goal_10_sync
  assert_eq 0 "$us_rc" "a good result syncs ($us_err)"
  assert_eq 'begin tool-failed:gh end tool-failed:gh ' "$(goal_10_alerts)" 'one message says that the tool is solved'
  assert_eq 2.103.3 "$(jq -r '.facts[] | select(.name == "tool gh") | .text' "$G_STATUS")" 'a tool with exit 0 is a status fact'
}

t_36_17() {
  tw_base
  tw_result "$TW_BASE" working '[{"name":"gh","version":"2.103.3","exit":69,"text":"unreachable"}]'
  goal_10_sync
  assert_eq 0 "$us_rc" "exit 69 is no problem at first ($us_err)"
  assert_eq '' "$(goal_10_alerts)" 'exit 69 waits 15 minutes before an alert'
  printf '%s\tgh\t1\n' "$TW_BASE" >"$US_HOME/.local/share/underground/tools-69-since"
  goal_10_sync
  assert_eq 1 "$us_rc" 'a long exit 69 fails the sync'
  assert_eq 'begin tool-failed:gh ' "$(goal_10_alerts)" 'a long exit 69 sends one alert'
  tw_result "$TW_BASE" working '[{"name":"gh","version":"2.103.3","exit":0,"text":""}]'
  goal_10_sync
  assert_eq 'begin tool-failed:gh end tool-failed:gh ' "$(goal_10_alerts)" 'exit 0 solves the tool'
}

t_36_18() {
  tw_base
  tw_result "$TW_BASE" refused '[]' 'the wish breaks a rule'
  goal_10_sync
  assert_eq 1 "$us_rc" 'a refused result fails the sync'
  assert_eq 'begin tools-refused ' "$(goal_10_alerts)" 'one tools-refused alert'
  assert_contains 'the wish breaks a rule' "$(<"$G_ALERTS")" 'the alert holds the reason of the service'
  tw_result "$TW_BASE" working '[]'
  goal_10_sync
  assert_eq 0 "$us_rc" "a working result syncs ($us_err)"
  assert_eq 'begin tools-refused end tools-refused ' "$(goal_10_alerts)" 'one message says that the fall is over'
}

t_36_19() {
  tw_base
  touch -t 202001010000 "$TW_WISH/tools.json"
  goal_10_sync
  assert_eq 1 "$us_rc" 'a wish without a done result after 15 minutes fails the sync'
  assert_eq 'begin tools-late ' "$(goal_10_alerts)" 'one tools-late alert'
  tw_result "$TW_BASE" done '[{"name":"gh","version":"2.103.3","exit":0,"text":""}]'
  goal_10_sync
  assert_eq 0 "$us_rc" "a done result syncs ($us_err)"
  assert_eq 'begin tools-late end tools-late ' "$(goal_10_alerts)" 'one message says that the wish is done'
}

t_36_21() {
  tw_base
  tw_simple_list
  ug_sed 's/name: gh/name: result.json/' "$G_WORK/tools.yml"
  goal_10_push 'reserved name'
  tw_invalid 'entry 1 (result.json): field name is reserved'
}

t_36_20() {
  tw_base
  tw_result "$TW_BASE" working '[{"name":"gh","version":"2.103.3","exit":1,"text":"failed"}]'
  goal_10_sync
  assert_eq 'begin tool-failed:gh ' "$(goal_10_alerts)" 'the failure starts an alert'
  cat >"$G_WORK/tools.yml" <<'YAML'
format: 1
tools: []
YAML
  goal_10_push 'remove the tool'
  goal_10_sync
  assert_eq 0 "$us_rc" "the list without the tool syncs ($us_err)"
  assert_eq 'begin tool-failed:gh end tool-failed:gh ' "$(goal_10_alerts)" 'removing the tool solves its alert'
  tw_result "$TW_BASE" done '[{"name":"gh","version":"2.103.3","exit":0,"text":""}]'
  goal_10_sync
  assert_eq '' "$(jq -r '.facts[] | select(.name == "tool gh") | .text' "$G_STATUS")" \
    'a result of an old commit is not used'
}
