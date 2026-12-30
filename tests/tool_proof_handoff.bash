# shellcheck shell=bash

t_49_32() {
  cp_fixture
  local name old=$CP_SRC/proof-services
  mkdir "$old" "$CP_SRC2/proof-tools" || fail 'cannot make proof folders'
  printf 'proof-services-marker %032d\n' 0 >"$old/marker.txt"
  printf 'proof-tools-marker %032d\n' 1 >"$CP_SRC2/proof-tools/marker.txt"
  printf 'places:\n  - from: proof-services/marker.txt\n' >"$CP_SRC/places.yml"
  for name in always.sh config.txt flaky.sh oncall.sh slow.sh tick.sh; do
    printf 'retained %s\n' "$name" >"$old/$name"
    printf '  - from: proof-services/%s\n' "$name" >>"$CP_SRC/places.yml"
  done
  cp_tools
  printf 'format: 1\nservices: []\n' >"$CP_SRC/services.yml"
  cp_run; cp_ok
  (
    source "$UG_REPO_ROOT/tests/prove-tools"
    folder=$CP_ROOT
    checkout=$CP_SRC2
    prior_tools_data=1
    check_store_marked && prepare_proof_places
  ) || fail 'installer proof refused a completed service proof'
  export CP_APPROVE=0
  cp_run 0 '' "$CP_SRC2" "$CP_COMMIT2"; cp_ok
  assert_eq "$CP_COMMIT2" "$(readlink "$CP_STORE/current")" 'handoff without a withdrawal'
  for name in "$old"/*; do
    cmp "$name" "$CP_STORE/current/proof-services/${name##*/}" || fail 'handoff lost a service input'
  done
  /usr/bin/ruby -rjson -e 'abort unless JSON.parse(File.read(ARGV[0])).values_at("had_tools", "tools") == [true, []]' "$CP_DATA/places/$CP_COMMIT2.json" || fail 'handoff did not declare an empty tool list'
}

t_49_33() {
  ug_mktemp_dir
  (
    source "$UG_REPO_ROOT/tests/prove-tools"
    dir=$UG_TMPDIR/proof-services
    mkdir "$dir" || exit 1
    printf 'proof-tools-marker %032d\n' 1 >"$dir/marker.txt"
    if has_proof_marker "$UG_TMPDIR"; then exit 2; fi
    printf 'proof-services-marker %032d\nother\n' 1 >"$dir/marker.txt"
    if has_proof_marker "$UG_TMPDIR"; then exit 3; fi
    printf 'proof-services-marker %032d\n' 1 >"$dir/marker.txt"
    has_proof_marker "$UG_TMPDIR" || exit 4
    mv "$dir" "$UG_TMPDIR/other" && ln -s other "$dir" || exit 5
    if has_proof_marker "$UG_TMPDIR"; then exit 6; fi
  ) || fail "marker validation failed at case $?"
}

t_49_34() {
  cp_fixture
  mkdir "$CP_SRC/proof-tools" || fail 'cannot make fixture folder'
  printf 'places:\n  - from: proof-tools/held.txt\n  - from: other.txt\n' >"$CP_SRC/places.yml"
  printf 'held\n' >"$CP_SRC/proof-tools/held.txt"
  printf 'keep\n' >"$CP_SRC/other.txt"
  cp_run; cp_ok
  cp -R "$CP_SRC/." "$CP_SRC2/" || fail 'cannot copy proof files'
  printf 'places:\n  - from: other.txt\n' >"$CP_SRC2/places.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"; cp_ok
  local plan
  plan=$(source "$UG_REPO_ROOT/tests/prove-tools"; held_removal_plan <"$CP_OUT") || fail 'expected held-only withdrawal'
  assert_eq "$(cp_field plan_id)" "$plan" 'approval uses the actual preview id'
  printf 'places: []\n' >"$CP_SRC2/places.yml"
  cp_run 1 '' "$CP_SRC2" "$CP_COMMIT2"; cp_ok
  local rc=0
  plan=$(source "$UG_REPO_ROOT/tests/prove-tools"; held_removal_plan <"$CP_OUT") || rc=$?
  assert_eq 1 "$rc" 'proof refuses unrelated removals'
  assert_eq '' "$plan" 'refusal gives no approval id'
}
