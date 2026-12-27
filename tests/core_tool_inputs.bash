#!/bin/bash

t_49_16() {
  local numeric out
  ug_mktemp_dir
  numeric=$(printf '1234%.0s' {1..16})
  out=$(
    /bin/bash -c '
      source "$1/tests/prove-tools" || exit 1
      root=$2
      OMP_OLD_SHA=$3
      OMP_NEW_SHA=$3
      GH_FIRST_SHA=$3
      GH_NEW_SHA=$3
      GH_SECOND_SHA=$3
      work_token=proof-inputs
      for mode in old new revert missing-version bad-checksum bad-start missing-release recover; do
        checkout=$root/$mode
        mkdir -p "$checkout" || exit 1
        write_tools_yml "$mode" || exit 1
      done
    ' bash "$UG_REPO_ROOT" "$UG_TMPDIR" "$numeric" 2>&1
  ) || fail "write_tools_yml generated the cases: $out"
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$UG_TMPDIR" "$numeric" 2>&1 <<'RUBY'
require File.join(ARGV[0], 'lib', 'sync')

root = ARGV[1]
numeric = ARGV[2]
zero = '0' * 64
modes = %w[old new revert missing-version bad-checksum bad-start missing-release recover]
sha = lambda do |tools, name|
  entry = tools.find { |t| t['name'] == name }
  abort "#{name} is missing" unless entry
  entry['sha256']
end
modes.each do |mode|
  path = File.join(root, mode, 'tools.yml')
  abort "#{mode}: tools.yml is missing" unless File.file?(path)
  doc = UG.yaml(path)
  if mode == 'missing-version'
    begin
      UG::Tools.validate_list(doc, source: 'tools.yml')
      abort 'missing-version was accepted'
    rescue UG::Error => e
      unless e.code == 78 && e.id == 'tools-invalid' && e.message.include?('version must be given')
        abort "missing-version: wrong error #{e.code} #{e.id}: #{e.message}"
      end
    end
    next
  end
  tools = UG::Tools.validate_list(doc, source: 'tools.yml')['tools']
  omp = sha.call(tools, 'omp')
  gh = sha.call(tools, 'gh')
  abort "#{mode}: omp sha256 is #{omp.inspect}, not the all-numeric hash" unless omp == numeric
  if %w[bad-checksum missing-release].include?(mode)
    abort "#{mode}: gh sha256 is #{gh.inspect}, not 64 zeros" unless gh == zero
  else
    abort "#{mode}: gh sha256 is #{gh.inspect}, not the all-numeric hash" unless gh == numeric
  end
end
puts 'ok'
RUBY
  ) || fail "prove-tools tools.yml cases: $out"
  [[ $out == ok ]] || fail "tools.yml validator did not finish: $out"
}

t_49_17() {
  local out rc=0
  ug_mktemp_dir
  out=$(
    source "$UG_REPO_ROOT/tests/prove-tools"
    work=$UG_TMPDIR
    folder=$work
    published=$work/status.json
    mkdir "$folder/owner"
    printf '%s\n' '{"active":{"held":{"alerted":true}},"pending":[{"event":"begin","id":"held"}]}' >"$folder/owner/messages.json"
    printf '%s\n' '{"format":1,"program":"underground","event":"begin","id":"held"}' '{"format":1,"program":"underground","event":"end","id":"held"}' >"$work/alert-capture.jsonl"
    check_setup_alerts "$(retained_alerts)"
    printf '%s\n' '{"format":1,"program":"underground","event":"begin","id":"held","text":"waiting","do":"install","since":"now"}' >>"$work/alert-capture.jsonl"
    alert_summary
    printf '%s\n' '{"last_run":"now","messages":[{"id":"tools-invalid","since":"earlier","text":"invalid checksum","do":"fix the hash"}]}' >"$published"
    TOOLS_WAIT=0
    wait_result_commit new done earlier 2>&1
  ) || rc=$?
  assert_eq 1 "$rc" 'a fresh sync rejection fails before the tool timeout'
  assert_contains '1 events: begin:held=1' "$out" 'only the retained recovery is excluded'
  assert_contains 'tools-invalid: invalid checksum (fix the hash)' "$out" 'the proof shows the sync error and action'
}
