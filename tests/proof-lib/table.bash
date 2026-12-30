# shellcheck shell=bash
# shellcheck source=tests/proof-lib/common.bash
source "$(cd -P "${BASH_SOURCE[0]%/*}" && pwd -P)/common.bash" || exit 70

proof_table_validate() {
  local table=$1 header rc
  [[ -n $table && -f $table && ! -L $table && -r $table ]] ||
    die "proof table is missing or not a plain file: $table"
  [[ -s $table ]] || die "proof table is empty: $table"
  header=$(/usr/bin/awk 'NR == 1 { print; exit }' "$table")
  [[ $header == $'id\tchange\texpected_exit\texpected_id\texpected_text\texpected_effect' ]] ||
    die "proof table has an unexpected header: $table"
  rc=0
  /usr/bin/awk -F '\t' '
    NR == 1 { next }
    {
      if (NF != 6) rc = 2
      else {
        for (i = 1; i <= 6; i++) if ($i == "") rc = 2
      }
      if (rc) exit rc
      if (seen[$1]++) { rc = 3; exit rc }
      n++
    }
    END {
      if (rc) exit rc
      if (n < 1) exit 4
      exit 0
    }
  ' "$table" || rc=$?
  case $rc in
    0) ;;
    2) die "proof table $table has a row that is not six non-empty fields" ;;
    3) die "proof table $table has a duplicate case id" ;;
    4) die "proof table has no case rows: $table" ;;
    *) die "cannot validate proof table $table" ;;
  esac
}

proof_table_lookup() {
  local table=$1 id=$2 line
  [[ -n ${id:-} ]] || die "proof table case id is empty"
  proof_table_validate "$table"
  line=$(/usr/bin/awk -F '\t' -v id="$id" '
    NR > 1 && $1 == id { print; found = 1 }
    END { exit found ? 0 : 1 }
  ' "$table") || die "proof table $table has no case $id"
  local row_id
  IFS=$'\t' read -r row_id PROOF_CASE_CHANGE PROOF_CASE_EXIT PROOF_CASE_ID_EXPECTED PROOF_CASE_TEXT PROOF_CASE_EFFECT <<<"$line"
  PROOF_CASE_ID=$row_id
}

proof_table_ids() {
  local table=$1
  proof_table_validate "$table"
  /usr/bin/awk -F '\t' 'NR > 1 { print $1 }' "$table"
}

proof_declaration_run() {
  local table=$1 id=$2 apply=$3 restore=$4
  proof_table_lookup "$table" "$id"
  local want_exit=$PROOF_CASE_EXIT
  local want_id=$PROOF_CASE_ID_EXPECTED want_text=$PROOF_CASE_TEXT want_effect=$PROOF_CASE_EFFECT
  [[ $want_exit =~ ^-?[0-9]+$ ]] || die "proof table case $id has a non-numeric expected exit: $want_exit"
  [[ $want_id == - ]] && want_id=''
  [[ $want_text == - ]] && want_text=''
  [[ $want_effect == - ]] && want_effect=''
  [[ -n $apply ]] || die "proof table case $id has no apply step"
  [[ -n $restore ]] || die "proof table case $id has no restore step"
  declare -F "$apply" >/dev/null || die "proof table case $id apply function is missing: $apply"
  declare -F "$restore" >/dev/null || die "proof table case $id restore function is missing: $restore"
  PROOF_ACTUAL_EXIT='__unset__'
  PROOF_ACTUAL_ID='__unset__'
  PROOF_ACTUAL_TEXT='__unset__'
  PROOF_ACTUAL_EFFECT='__unset__'
  PROOF_RESTORED=0
  "$apply" "$id" "$PROOF_CASE_CHANGE" || die "proof table case $id apply step failed"
  [[ $PROOF_ACTUAL_EXIT != '__unset__' && $PROOF_ACTUAL_ID != '__unset__' &&
     $PROOF_ACTUAL_TEXT != '__unset__' && $PROOF_ACTUAL_EFFECT != '__unset__' ]] ||
    die "proof table case $id apply step did not set all results"
  [[ $PROOF_ACTUAL_EXIT == "$want_exit" ]] ||
    die "proof table case $id exit is $PROOF_ACTUAL_EXIT, expected $want_exit"
  [[ $PROOF_ACTUAL_ID == "$want_id" ]] ||
    die "proof table case $id id is [$PROOF_ACTUAL_ID], expected [$want_id]"
  if [[ -z $want_text ]]; then
    [[ -z $PROOF_ACTUAL_TEXT ]] ||
      die "proof table case $id text is [$PROOF_ACTUAL_TEXT], expected empty"
  else
    [[ $PROOF_ACTUAL_TEXT == *"$want_text"* ]] ||
      die "proof table case $id text is [$PROOF_ACTUAL_TEXT], expected to contain [$want_text]"
  fi
  [[ $PROOF_ACTUAL_EFFECT == "$want_effect" ]] ||
    die "proof table case $id effect is [$PROOF_ACTUAL_EFFECT], expected [$want_effect]"
  "$restore" "$id" || die "proof table case $id restore step failed"
  [[ $PROOF_RESTORED == 1 ]] || die "proof table case $id restore step was skipped"
}
