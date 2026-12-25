# shellcheck shell=bash

ug_exit_file=${BASH_SOURCE[0]%/*}/exit-codes
[[ -r $ug_exit_file ]] || return 1
while IFS='|' read -r ug_exit_row_name ug_exit_row_code ug_exit_row_what ug_exit_row_todo; do
  printf -v "ug_exit_$ug_exit_row_name" %s "$ug_exit_row_code"
  printf -v "ug_exit_what_$ug_exit_row_name" %s "$ug_exit_row_what"
  printf -v "ug_exit_todo_$ug_exit_row_name" %s "$ug_exit_row_todo"
done <"$ug_exit_file"
unset ug_exit_row_name ug_exit_row_code ug_exit_row_what ug_exit_row_todo

ug_exit_name() {
  local name code
  while IFS='|' read -r name code _; do
    [[ $code != "$1" ]] || { printf '%s\n' "$name"; return 0; }
  done <"$ug_exit_file"
  return 1
}

ug_stop() {
  local program=$1 code=ug_exit_$2 what=ug_exit_what_$2 todo=ug_exit_todo_$2 detail=$3
  printf '%s: %s: %s; %s\n' "$program" "${!what}" "$detail" "${!todo}" >&2
  exit "${!code}"
}
