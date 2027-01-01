# shellcheck shell=bash

proof_step() {
  local label=$1 expected=$2 rc=0 last reason
  shift 2
  printf '\n%s starting %s\n' "$(date -u +%FT%TZ)" "$label"
  "$@" 2>&1 | /usr/bin/tee "$work/$label.log" || rc=$?
  last=$(/usr/bin/awk 'NF{last=$0} END{print last}' "$work/$label.log")
  if (( rc == 0 )) && [[ $last != "$expected" && ( $expected == PASS || $last != "$expected "* ) ]]; then rc=1; fi
  printf '%s\t%s\t%s\n' "$label" "$rc" "$(date -u +%FT%TZ)" >>"$work/results.tsv"
  if (( rc != 0 )); then
    reason=$(/usr/bin/awk '/^(FAIL|ASSERT-FAILED)(:| |$)/ { print; exit }' "$work/$label.log")
    if [[ -z $reason ]]; then
      reason="expected [$expected], last line [$last]"
    fi
    printf 'FAIL %s (exit %s): %s; stopped. Private results: %s\n' \
      "$label" "$rc" "$reason" "$work" >&2
    return "$rc"
  fi
}

proof_case_row() {
  local table=$1 id=$2 line
  line=$(/usr/bin/awk -F '\t' -v id="$id" 'NR > 1 && $1 == id { print; found = 1; exit } END { exit found ? 0 : 1 }' "$table") ||
    return 1
  IFS=$'\t' read -r _ input expected_exit expected_text expected_effect <<<"$line"
  [[ $expected_exit == - ]] && expected_exit=''
  [[ $expected_text == - ]] && expected_text=''
  PROOF_CASE_ID=$id
  PROOF_CASE_INPUT=$input
  PROOF_CASE_EXIT=$expected_exit
  PROOF_CASE_TEXT=$expected_text
  PROOF_CASE_EFFECT=$expected_effect
}
