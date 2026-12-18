# shellcheck shell=bash

# A seam that does not load is a harness error, so return instead of failing:
# a parse error inside the library only shows up here, as a missing function.
# shellcheck disable=SC1091
source "$UG_REPO_ROOT/host/lib/ug.bash" || return 1
# shellcheck disable=SC1091
source "$UG_REPO_ROOT/host/lib/sources.bash" || return 1
[[ $(type -t ug_read_sources) == function ]] || return 1

read_sources() {
  local file=$1 home=$2
  rs_out=$(ug_read_sources "$file" "$home" testtool 2>"$UG_TMPDIR/err")
  rs_rc=$?
  rs_err=$(cat "$UG_TMPDIR/err")
}

src_lines() {
  local format= i
  for ((i = 0; i < $#; i += 2)); do format+='%s\t%s\n'; done
  printf "$format" "$@"
}

src_home() {
  ug_mktemp_dir
  UG_HOME=$UG_TMPDIR/home
  mkdir -p "$UG_HOME"
}

t_1_1() {
  src_home
  cat >"$UG_TMPDIR/sources" <<'EOF'
# sources of the underground host

~/repos/alpha .agents/alpha
/Users/ugagent/repos/beta .agents/beta
~/repos/omp .omp/agent
~/repos/profile profiles/local/.omp/agent
~/repos/opencode .config/opencode
~/repos/claude .claude
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'a good list is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha /Users/ugagent/repos/beta .agents/beta "$UG_HOME/repos/omp" .omp/agent "$UG_HOME/repos/profile" profiles/local/.omp/agent "$UG_HOME/repos/opencode" .config/opencode "$UG_HOME/repos/claude" .claude)" \
    "$rs_out" 'a ~ path and an absolute path print path<TAB>target, comments and blank lines print nothing'
}

t_1_2() {
  local bad=/Users/ugagent/repos/beta
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
$bad
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a line with only a repo path is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the line with only a repo path'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the one-field line is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the one-field line prints its source'
}

t_1_3() {
  local bad='/Users/ugagent/repos/beta .agents/beta third-field'
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
$bad
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a line with three fields is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the line with three fields'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the three-field line is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the three-field line prints its source'
}

t_1_4() {
  local bad=repos/beta
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
$bad .agents/beta
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a relative repo path is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the relative repo path'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the relative path is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the relative path prints its source'
}

t_1_5() {
  local bad='.agents/../secrets'
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
~/repos/evil $bad
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a target with a .. component is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the target with a .. component'
  assert_contains 'component' "$rs_err" 'stderr names the component rule'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the .. target is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the .. target prints its source'
}

t_1_6() {
  local bad='.agents/./beta'
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
~/repos/beta $bad
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a target with a . component is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the target with a . component'
  assert_contains 'component' "$rs_err" 'stderr names the component rule'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the . target is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the . target prints its source'
}

t_1_7() {
  local bad=/srv/beta
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
~/repos/beta $bad
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'an absolute target is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the absolute target'
  assert_contains 'plain relative path' "$rs_err" 'stderr says the target is not a plain relative path'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the absolute target is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the absolute target prints its source'
}

t_1_8() {
  src_home
  cat >"$UG_TMPDIR/sources" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/shared
~/repos/beta .agents/shared
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'two sources with the same target are refused'
  assert_contains '.agents/shared' "$rs_err" 'stderr names the target two sources share'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/shared)" "$rs_out" 'the first source is streamed before the refusal'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/shared
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the repeated target is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/shared)" "$rs_out" 'the same list without the repeated target prints its source'
}

t_1_9() {
  src_home
  cat >"$UG_TMPDIR/sources" <<'EOF'
# sources of the underground host
~/repos/team .omp/agent
~/repos/extra .omp/agent/.omp/agent
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a target inside an earlier target is refused'
  assert_contains '.omp/agent/.omp/agent lies inside .omp/agent' "$rs_err" 'stderr names the nested target and the target holding it'
  assert_eq "$(src_lines "$UG_HOME/repos/team" .omp/agent)" "$rs_out" 'the first source is streamed before the refusal'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/team .omp/agent
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the nested target is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/team" .omp/agent)" "$rs_out" 'the same list without the nested target prints its source'
}

t_1_10() {
  src_home
  cat >"$UG_TMPDIR/sources" <<'EOF'
# sources of the underground host
~/repos/extra .omp/agent/.omp/agent
~/repos/team .omp/agent
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a target holding an earlier target is refused'
  assert_contains '.omp/agent/.omp/agent lies inside .omp/agent' "$rs_err" 'stderr names the earlier target and the target now holding it'
  assert_eq "$(src_lines "$UG_HOME/repos/extra" .omp/agent/.omp/agent)" "$rs_out" 'the first source is streamed before the refusal'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/extra .omp/agent/.omp/agent
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the outer target is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/extra" .omp/agent/.omp/agent)" "$rs_out" 'the same list without the outer target prints its source'
}

t_1_11() {
  local bad='plugin .agents/plug'
  src_home
  cat >"$UG_TMPDIR/sources" <<EOF
# sources of the underground host
~/repos/alpha .agents/alpha
$bad
EOF
  read_sources "$UG_TMPDIR/sources" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a plugin line is refused'
  assert_contains "$bad" "$rs_err" 'stderr names the plugin line'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the good line before it is streamed'
  cat >"$UG_TMPDIR/control" <<'EOF'
# sources of the underground host
~/repos/alpha .agents/alpha
EOF
  read_sources "$UG_TMPDIR/control" "$UG_HOME"
  assert_eq 0 "$rs_rc" 'the same list without the plugin line is accepted'
  assert_eq "$(src_lines "$UG_HOME/repos/alpha" .agents/alpha)" "$rs_out" 'the same list without the plugin line prints its source'
  local unknown='custom/target'
  cat >"$UG_TMPDIR/unknown" <<EOF
~/repos/alpha $unknown
EOF
  read_sources "$UG_TMPDIR/unknown" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'an unknown target is refused'
  assert_contains "$unknown" "$rs_err" 'stderr names the unknown target'
  assert_eq '' "$rs_out" 'an unknown target is not streamed'
  local nested='.agents/two/segments'
  cat >"$UG_TMPDIR/nested" <<EOF
~/repos/alpha $nested
EOF
  read_sources "$UG_TMPDIR/nested" "$UG_HOME"
  assert_eq 1 "$rs_rc" 'a nested .agents target is refused'
  assert_contains "$nested" "$rs_err" 'stderr names the nested .agents target'
  assert_eq '' "$rs_out" 'a nested .agents target is not streamed'
}
