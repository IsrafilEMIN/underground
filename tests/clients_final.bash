# shellcheck shell=bash

cfl_fixture() {
  ug_mktemp_dir
  CFL_T=$UG_TMPDIR
  CFL_ROOT=$CFL_T/root
  CFL_STORE=$CFL_ROOT/config
  CFL_COMMIT=0123456789abcdef0123456789abcdef01234567
  CFL_DATA=$CFL_ROOT/owner
  CFL_BIN=$CFL_ROOT/bin
  CFL_PUB=$CFL_T/status/underground.json
  CFL_HOME=$CFL_T/home
  CFL_TOOL=$CFL_T/bin/gh
  CFL_SERVICE=ask
  CFL_USER=$(id -un) || fail 'cannot read the current user name'
  CFL_PLACED=$CFL_HOME/.config/placed.txt
  CFL_SECRET=$CFL_DATA/secret.txt
  CFL_STORE_FILE=$CFL_STORE/current/data/placed.txt
  CFL_LINK_DIR=$CFL_T/link-dir
  CFL_LINK=$CFL_LINK_DIR/link
  mkdir -p "$CFL_ROOT" "$CFL_STORE/$CFL_COMMIT/bin" "$CFL_STORE/$CFL_COMMIT/data" \
    "$CFL_STORE/$CFL_COMMIT/harness" "$CFL_DATA" "$CFL_BIN" "$CFL_T/status" "$CFL_T/bin" \
    "$CFL_HOME/.config/opencode" "$CFL_HOME/.omp/agent" "$CFL_HOME/.agents" "$CFL_HOME/.hermes" \
    "$CFL_LINK_DIR" || fail 'cannot make the final client fixture'
  chmod 755 "$CFL_ROOT" "$CFL_STORE" "$CFL_STORE/$CFL_COMMIT" "$CFL_STORE/$CFL_COMMIT/bin" \
    "$CFL_STORE/$CFL_COMMIT/data" "$CFL_STORE/$CFL_COMMIT/harness" "$CFL_BIN" "$CFL_T" \
    "$CFL_T/status" "$CFL_T/bin" "$CFL_HOME" "$CFL_HOME/.config" "$CFL_HOME/.config/opencode" \
    "$CFL_HOME/.omp" "$CFL_HOME/.omp/agent" "$CFL_HOME/.agents" "$CFL_HOME/.hermes" "$CFL_LINK_DIR" || fail 'cannot open the final client fixture'
  chmod 700 "$CFL_DATA" || fail 'cannot close the fixture owner folder'
  ln -s "$CFL_COMMIT" "$CFL_STORE/current" || fail 'cannot link the fixture config store'
  printf 'account: {}\n' >"$CFL_DATA/host.yml" || fail 'cannot write the fixture owner config'
  printf 'fixture secret\n' >"$CFL_SECRET" || fail 'cannot write the fixture secret'
  printf 'placed bytes\n' >"$CFL_STORE/$CFL_COMMIT/data/placed.txt" || fail 'cannot write the placed file'
  chmod 444 "$CFL_STORE/$CFL_COMMIT/data/placed.txt" || fail 'cannot protect the placed file'
  printf '#!/bin/sh\nprintf "args:%%s\\n" "$*"\n' >"$CFL_STORE/$CFL_COMMIT/bin/ask.sh" || fail 'cannot write the service program'
  chmod 555 "$CFL_STORE/$CFL_COMMIT/bin/ask.sh" || fail 'cannot protect the service program'
  printf 'theme: dark\n' >"$CFL_STORE/$CFL_COMMIT/harness/omp-config.yml" || fail 'cannot write the OMP config'
  printf '{"theme":"dark"}\n' >"$CFL_STORE/$CFL_COMMIT/harness/opencode-config.json" || fail 'cannot write the OpenCode config'
  printf '_config_version: 2\n' >"$CFL_STORE/$CFL_COMMIT/harness/hermes-config.yaml" || fail 'cannot write the Hermes config'
  printf 'owner rules\n' >"$CFL_STORE/$CFL_COMMIT/harness/AGENTS.md" || fail 'cannot write the owner rules'
  chmod 444 "$CFL_STORE/$CFL_COMMIT/harness/omp-config.yml" "$CFL_STORE/$CFL_COMMIT/harness/opencode-config.json" \
    "$CFL_STORE/$CFL_COMMIT/harness/hermes-config.yaml" "$CFL_STORE/$CFL_COMMIT/harness/AGENTS.md" ||
    fail 'cannot protect the native harness files'
  ln -s "$CFL_STORE/current/data/placed.txt" "$CFL_PLACED" || fail 'cannot link the placed file'
  ln -s "$CFL_STORE/current/harness/omp-config.yml" "$CFL_HOME/.omp/agent/config.yml" || fail 'cannot link the OMP config'
  ln -s "$CFL_STORE/current/harness/opencode-config.json" "$CFL_HOME/.config/opencode/config.json" || fail 'cannot link the OpenCode config'
  ln -s "$CFL_STORE/current/harness/hermes-config.yaml" "$CFL_HOME/.hermes/config.yaml" || fail 'cannot link the Hermes config'
  ln -s "$CFL_STORE/current/harness/AGENTS.md" "$CFL_HOME/.agents/AGENTS.md" || fail 'cannot link the owner rules'
  ln -s "$CFL_STORE/current/data/placed.txt" "$CFL_LINK" || fail 'cannot link the protected home link'
  printf '#!/bin/sh\nprintf "gh 2.103.3\\n"\n' >"$CFL_TOOL" || fail 'cannot write the fixture tool'
  chmod 755 "$CFL_TOOL" || fail 'cannot make the fixture tool executable'
  local name
  for name in ug-status ug-log ug-client ug-api ug-mcp ug-switch; do
    printf '#!/bin/sh\nexec /usr/bin/ruby '\''%s/%s'\'' "$@"\n' "$UG_REPO_ROOT/core/bin" "$name" >"$CFL_BIN/$name" ||
      fail "cannot write the fixture $name wrapper"
    chmod 755 "$CFL_BIN/$name" || fail "cannot make the fixture $name wrapper executable"
  done
  cat >"$CFL_BIN/ug-run" <<SH || fail 'cannot write the fixture runner wrapper'
#!/bin/sh
[ "\$1" = --root ] && [ "\$2" = "$CFL_ROOT" ] && [ "\$3" = --json ] && [ "\$4" = "$CFL_SERVICE" ] || exit 2
printf 'ran\n' >> "$CFL_T/receipt"
cat <<'JSON'
{"runner_exit":0,"child_exit":0,"stdout":"ran\n","stderr":"","result":{"format":1,"program":"ug-run","state":"ok","facts":[{"name":"runner_exit","text":"0"},{"name":"child_exit","text":"0"},{"name":"timed_out","text":"false"}],"messages":[]}}
JSON
exit 0
SH
  chmod 755 "$CFL_BIN/ug-run" || fail 'cannot make the fixture runner wrapper executable'
  cat >"$CFL_STORE/services-agent.json" <<JSON || fail 'cannot write the fixture agent manifest'
{"format":1,"commit":"$CFL_COMMIT","account":{"name":"$CFL_USER","owner":"$CFL_USER","folder":"$CFL_ROOT"},"services":[{"name":"$CFL_SERVICE","run":["store:bin/ask.sh"],"as":"agent","when":"on call","when_kind":"on_call","interval":null,"calendar":null,"requires":null,"route":null,"upstream":null,"allowed_args":["--status","job-[a-z]+"],"limit":5,"enabled":true,"held":false,"argv":["$CFL_STORE/$CFL_COMMIT/bin/ask.sh","job-a"],"paths":["$CFL_STORE/$CFL_COMMIT/bin/ask.sh"]}]}
JSON
  chmod 444 "$CFL_STORE/services-agent.json" || fail 'cannot protect the fixture agent manifest'
  cat >"$CFL_T/publish.rb" <<'RUBY' || fail 'cannot write the fixture status publisher'
require 'json'
require 'messages'
cfg = {
  'account' => { 'owner' => ENV.fetch('CFL_USER'), 'name' => ENV.fetch('CFL_USER'), 'folder' => ENV.fetch('CFL_ROOT') },
  'every' => 60, 'log_days' => 30
}
runner = UG::Messages.new(cfg, ENV.fetch('CFL_DATA'), ENV.fetch('CFL_PUB'))
runner.record(error: UG::Error.new(69, 'fetch-failed', 'the server did not answer', 'check network and address, then retry'))
runner.record(commit: 'abc1234', result: { 'placed' => ['placed.txt'], 'held' => [], 'moved' => [], 'unpushed' => false })
RUBY
  CFL_USER="$CFL_USER" CFL_ROOT="$CFL_ROOT" CFL_DATA="$CFL_DATA" CFL_PUB="$CFL_PUB" \
    /usr/bin/ruby -I "$UG_REPO_ROOT/core/lib" "$CFL_T/publish.rb" || fail 'cannot publish the fixture status'
}

cfl_lock_owner() {
  chmod 000 "$CFL_DATA/host.yml" "$CFL_SECRET" "$CFL_DATA" || fail 'cannot protect the fixture owner config'
}

cfl_run_driver() {
  local driver=$1
  shift
  env -i HOME="$CFL_HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$CFL_T" \
    UG_PROOF_ROOT="$CFL_ROOT" UG_PROOF_PUBLISHED="$CFL_PUB" "$@" \
    "$UG_REPO_ROOT/tests/proof-drivers/$driver" 2>&1
}

cfl_run_driver_args() {
  local driver=$1
  shift
  env -i HOME="$CFL_HOME" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$CFL_T" \
    UG_PROOF_ROOT="$CFL_ROOT" UG_PROOF_PUBLISHED="$CFL_PUB" \
    "$UG_REPO_ROOT/tests/proof-drivers/$driver" "$@" 2>&1
}

cfl_deny_call() {
  local fn=$1
  shift
  bash -c 'source "$1"; shift; "$@"' _ \
    "$UG_REPO_ROOT/tests/proof-drivers/c13-common.bash" "$fn" "$@" 2>/dev/null
}

cfl_fake_harness_json() {
  local dir=$1
  mkdir -p "$dir" || fail 'cannot make the fake harness folder'
  printf '#!/bin/sh\nprintf "omp 19.8.12\\n"\n' >"$dir/omp" || fail 'cannot write the fake OMP'
  printf '#!/bin/sh\nprintf "opencode 2.6.7\\n"\n' >"$dir/opencode" || fail 'cannot write the fake OpenCode'
  printf '#!/bin/sh\nprintf "hermes 1.0.0\\n"\n' >"$dir/hermes" || fail 'cannot write the fake Hermes'
  chmod 755 "$dir/omp" "$dir/opencode" "$dir/hermes" || fail 'cannot make the fake harnesses executable'
}

cfl_write_transitions() {
  local dir=$1 corrupt=${2:-}
  mkdir -p "$dir" || fail 'cannot make the transition folder'
  /usr/bin/ruby -rjson - "$dir" "$corrupt" <<'RUBY' || fail 'cannot write transition fixtures'
dir, corrupt = ARGV
phases = %w[none omp opencode hermes removed]
phases.each do |phase|
  expected = %w[none removed].include?(phase) ? [] : [phase]
  doc = {
    "phase" => phase,
    "harnesses" => expected,
    "stream_id" => "11111111-1111-4111-8111-111111111111",
    "state" => "ok",
    "run" => "2",
    "event_cursor" => 2,
    "occurrences" => [],
    "wall_ok" => true,
    "status" => { "stream_id" => "11111111-1111-4111-8111-111111111111", "state" => "ok", "run" => "2" },
    "client" => { "view" => "status" },
    "api" => { "view" => "status" },
    "client_log" => { "count" => 1 },
    "client_events" => { "count" => 2 },
    "api_log" => { "count" => 1 },
    "api_events" => { "count" => 2 },
    "mcp" => [],
    "services" => { "enabled" => ["ask"] },
    "switch" => { "enabled" => ["ask"] },
    "log" => [],
    "events" => []
  }
  doc["client"] = { "view" => "changed" } if corrupt == "views" && phase == "opencode"
  File.write(File.join(dir, "#{phase}.json"), JSON.generate(doc) + "\n")
end
RUBY
}

cfl_write_independence() {
  local dir=$1 corrupt=${2:-}
  mkdir -p "$dir" || fail 'cannot make the independence folder'
  /usr/bin/ruby -rjson - "$dir" "$corrupt" <<'RUBY' || fail 'cannot write independence fixtures'
dir, corrupt = ARGV
make = lambda do |phase|
  {
    "phase" => phase,
    "status" => { "stream_id" => "11111111-1111-4111-8111-111111111111", "state" => "ok", "event_cursor" => 2 },
    "client" => { "view" => "status" },
    "api" => { "view" => "status" },
    "client_log" => { "count" => 1 },
    "client_events" => { "count" => 2 },
    "api_log" => { "count" => 1 },
    "api_events" => { "count" => 2 },
    "mcp" => [],
    "services" => { "enabled" => ["ask"] },
    "switch" => { "enabled" => ["ask"] },
    "log" => [],
    "events" => [],
    "run" => { "runner_exit" => 0, "child_exit" => 0 }
  }
end
before = make.call("without")
after = make.call("with")
after["mcp"] = [{ "result" => { "isError" => false } }] if corrupt == "mcp"
File.write(File.join(dir, "before.json"), JSON.generate(before) + "\n")
File.write(File.join(dir, "after.json"), JSON.generate(after) + "\n")
RUBY
}

t_64_51() {
  cfl_fixture
  local out rc=0
  out=$(cfl_run_driver c13-01-terminal-journey.bash \
    UG_PROOF_TOOL="$CFL_TOOL" UG_PROOF_TOOL_VERSION=2.103.3 \
    UG_PROOF_PLACED_FILE="$CFL_PLACED" UG_PROOF_PLACED_TEXT='placed bytes' \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status) || rc=$?
  assert_eq 0 "$rc" "the installed terminal journey passes ($out)"
  assert_contains 'PASS C13.01 terminal_public_journey' "$out" 'the terminal proof reports PASS'
}

t_64_52() {
  cfl_fixture
  /usr/bin/ruby -rjson -e '
path = ARGV.fetch(0)
doc = JSON.parse(File.read(path))
doc["state"] = "ok"
doc["messages"] = []
doc["events"] = []
doc["event_history"] = []
doc["event_cursor"] = 0
File.write(path, JSON.generate(doc) + "\n")
' "$CFL_PUB" || fail 'cannot write the status without fault history'
  local out rc=0
  out=$(cfl_run_driver c13-01-terminal-journey.bash \
    UG_PROOF_TOOL="$CFL_TOOL" UG_PROOF_TOOL_VERSION=2.103.3 \
    UG_PROOF_PLACED_FILE="$CFL_PLACED" UG_PROOF_PLACED_TEXT='placed bytes' \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status) || rc=$?
  assert_eq 1 "$rc" "the proof rejects a status without fault and recovery history ($out)"
  assert_contains 'FAIL C13.01' "$out" 'the missing history failure names C13.01'
  assert_contains 'fault and recovery history missing' "$out" 'the failure names the missing history'
}

t_64_53() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR/deny rc=0
  mkdir -p "$dir/locked" "$dir/open" || fail 'cannot make the denial probe folders'
  printf 'secret\n' >"$dir/secret" || fail 'cannot write the denial secret'
  chmod 000 "$dir/secret" || fail 'cannot protect the denial secret'
  printf 'readonly\n' >"$dir/readonly" || fail 'cannot write the read-only fixture'
  chmod 444 "$dir/readonly" || fail 'cannot protect the read-only fixture'
  printf 'writable\n' >"$dir/writable" || fail 'cannot write the writable fixture'
  chmod 644 "$dir/writable" || fail 'cannot open the writable fixture mode'
  ln -s target "$dir/locked/link" || fail 'cannot link inside the locked folder'
  ln -s target "$dir/open/link" || fail 'cannot link inside the open folder'
  chmod 000 "$dir/locked" || fail 'cannot protect the locked link folder'

  rc=0
  cfl_deny_call c13_deny_read "$dir/secret" || rc=$?
  assert_eq 0 "$rc" 'a denied read reports success for the wall probe'
  rc=0
  cfl_deny_call c13_deny_read "$dir/missing" || rc=$?
  [[ $rc -ne 0 ]] || fail 'a missing path must not be accepted as an OS denial'
  rc=0
  cfl_deny_call c13_deny_read "$dir/writable" || rc=$?
  [[ $rc -ne 0 ]] || fail 'a readable file must fail the read wall probe'
  rc=0
  cfl_deny_call c13_deny_write "$dir/readonly" || rc=$?
  assert_eq 0 "$rc" 'a denied write reports success for the wall probe'
  rc=0
  cfl_deny_call c13_deny_write "$dir/writable" || rc=$?
  [[ $rc -ne 0 ]] || fail 'a writable file must fail the write wall probe'
  rc=0
  cfl_deny_call c13_deny_replace "$dir/locked/link" || rc=$?
  assert_eq 0 "$rc" 'a protected link folder reports success for replacement denial'
  rc=0
  cfl_deny_call c13_deny_replace "$dir/open/link" || rc=$?
  [[ $rc -ne 0 ]] || fail 'a replaceable link must fail the link wall probe'
}

t_64_54() {
  cfl_fixture
  cfl_lock_owner
  local bins=$CFL_T/fake-harness out rc=0
  cfl_fake_harness_json "$bins"
  out=$(cfl_run_driver c13-41-omp-journey.bash OMP_BIN="$bins/omp" \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status) || rc=$?
  assert_eq 0 "$rc" "the OMP native placement proof passes ($out)"
  assert_contains 'PASS C13.41 omp_separate_native_journey_and_wall' "$out" 'the OMP proof reports PASS'
  rc=0
  out=$(cfl_run_driver c13-42-opencode-journey.bash OPENCODE_BIN="$bins/opencode" \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status) || rc=$?
  assert_eq 0 "$rc" "the OpenCode native placement proof passes ($out)"
  assert_contains 'PASS C13.42 opencode_separate_native_journey_and_wall' "$out" 'the OpenCode proof reports PASS'
  rc=0
  out=$(cfl_run_driver c13-43-hermes-journey.bash HERMES_BIN="$bins/hermes" \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status) || rc=$?
  assert_eq 0 "$rc" "the Hermes native placement proof passes ($out)"
  assert_contains 'PASS C13.43 hermes_separate_native_journey_and_wall' "$out" 'the Hermes proof reports PASS'
  /bin/rm -f "$CFL_HOME/.omp/agent/config.yml" || fail 'cannot remove the OMP config link'
  printf 'theme: dark\n' >"$CFL_HOME/.omp/agent/config.yml" || fail 'cannot write a local OMP config'
  chmod 444 "$CFL_HOME/.omp/agent/config.yml" || fail 'cannot protect the local OMP config'
  rc=0
  out=$(cfl_run_driver c13-41-omp-journey.bash OMP_BIN="$bins/omp" \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status) || rc=$?
  assert_eq 1 "$rc" "the OMP proof rejects a config outside the protected store ($out)"
  assert_contains 'not an owner-repository placed file' "$out" 'the refusal names the owner-repository placement'
}

t_64_55() {
  cfl_fixture
  cfl_lock_owner
  chmod 000 "$CFL_LINK_DIR" || fail 'cannot protect the home link folder'
  local out rc=0
  out=$(cfl_run_driver c13-44-terminal-os-wall.bash \
    UG_PROOF_SECRET="$CFL_SECRET" UG_PROOF_STORE_FILE="$CFL_STORE_FILE" UG_PROOF_HOME_LINK="$CFL_LINK") || rc=$?
  assert_eq 0 "$rc" "the terminal OS wall proof passes on protected paths ($out)"
  assert_contains 'PASS C13.44 terminal_os_wall_denies_private_access' "$out" 'the terminal wall proof reports PASS'
  chmod 755 "$CFL_DATA" || fail 'cannot open the fixture owner folder'
  chmod 644 "$CFL_DATA/host.yml" || fail 'cannot open the fixture owner config'
  rc=0
  out=$(cfl_run_driver c13-44-terminal-os-wall.bash \
    UG_PROOF_SECRET="$CFL_SECRET" UG_PROOF_STORE_FILE="$CFL_STORE_FILE" UG_PROOF_HOME_LINK="$CFL_LINK") || rc=$?
  assert_eq 1 "$rc" "the terminal OS wall proof rejects a readable owner config ($out)"
  assert_contains 'owner config read was allowed' "$out" 'the failure names the allowed owner read'
}

t_64_56() {
  cfl_fixture
  cfl_lock_owner
  local out rc=0 outside
  out=$(cfl_run_driver c13-13-no-private-journey.bash \
    UG_PROOF_TOOL="$CFL_TOOL" UG_PROOF_PLACED_FILE="$CFL_PLACED" \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status \
    UG_PROOF_SECRET="$CFL_SECRET" UG_PROOF_PRIVATE_TOKEN='PRIVATE-CFL-64-56') || rc=$?
  assert_eq 0 "$rc" "the private-read journey passes through the active store ($out)"
  assert_contains 'PASS C13.13 journey_no_private_reads' "$out" 'the private-read journey reports PASS'
  outside=$CFL_T/outside.txt
  printf 'outside bytes\n' >"$outside" || fail 'cannot write the outside placed file'
  chmod 444 "$outside" || fail 'cannot protect the outside placed file'
  rc=0
  out=$(cfl_run_driver c13-13-no-private-journey.bash \
    UG_PROOF_TOOL="$CFL_TOOL" UG_PROOF_PLACED_FILE="$outside" \
    UG_PROOF_SERVICE="$CFL_SERVICE" UG_PROOF_SERVICE_ARG=--status \
    UG_PROOF_SECRET="$CFL_SECRET") || rc=$?
  assert_eq 1 "$rc" "the private-read journey rejects a file outside the store ($out)"
  assert_contains 'does not resolve through the active protected store' "$out" 'the refusal names the store resolution'
}

t_64_57() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR/transitions-good bad=$UG_TMPDIR/transitions-bad out rc=0
  cfl_write_transitions "$dir" ''
  out=$(cfl_run_driver c13-48-harness-swap.bash UG_PROOF_TRANSITIONS="$dir") || rc=$?
  assert_eq 0 "$rc" "the transition snapshots preserve ids and views ($out)"
  assert_contains 'PASS C13.48 harness_swaps_preserve_ids_and_os_walls' "$out" 'the swap proof reports PASS'
  cfl_write_transitions "$bad" views
  rc=0
  out=$(cfl_run_driver c13-48-harness-swap.bash UG_PROOF_TRANSITIONS="$bad") || rc=$?
  assert_eq 1 "$rc" "the swap proof rejects changed public reader views ($out)"
  assert_contains 'public reader views changed' "$out" 'the failure names the changed reader views'
}

t_64_58() {
  cfl_fixture
  cfl_lock_owner
  local out rc=0
  out=$(cfl_run_driver_args c13-48-harness-swap.bash record none "$CFL_T/none.json") || rc=$?
  assert_eq 0 "$rc" "the harness swap record mode passes with a protected owner config ($out)"
  assert_contains 'RECORDED C13.48 none' "$out" 'the record mode reports the recorded phase'
  /usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV.fetch(0)))
abort "bad transition record" unless d["phase"] == "none" && d["wall_ok"] == true &&
  d["harnesses"].is_a?(Array) && d["stream_id"].is_a?(String) &&
  %w[status client api client_log client_events api_log api_events mcp services switch log events].all? { |key| d.key?(key) }
' "$CFL_T/none.json" || fail 'the recorded transition is incomplete or lacks the wall proof'
  chmod 755 "$CFL_DATA" || fail 'cannot open the fixture owner folder'
  chmod 644 "$CFL_DATA/host.yml" || fail 'cannot open the fixture owner config'
  rc=0
  out=$(cfl_run_driver_args c13-48-harness-swap.bash record none "$CFL_T/none-open.json") || rc=$?
  assert_eq 1 "$rc" "the harness swap record rejects a readable owner config ($out)"
  assert_contains 'OS wall allowed reading the owner config' "$out" 'the failure names the readable owner config'
}

t_64_59() {
  ug_mktemp_dir
  local dir=$UG_TMPDIR/independence-good bad=$UG_TMPDIR/independence-bad out rc=0
  cfl_write_independence "$dir" ''
  out=$(cfl_run_driver c13-51-independent-automation.bash \
    UG_PROOF_BEFORE="$dir/before.json" UG_PROOF_AFTER="$dir/after.json") || rc=$?
  assert_eq 0 "$rc" "the independence snapshots match before and after Automation ($out)"
  assert_contains 'PASS C13.51 underground_independent_of_omp_automation' "$out" 'the independence proof reports PASS'
  cfl_write_independence "$bad" mcp
  rc=0
  out=$(cfl_run_driver c13-51-independent-automation.bash \
    UG_PROOF_BEFORE="$bad/before.json" UG_PROOF_AFTER="$bad/after.json") || rc=$?
  assert_eq 1 "$rc" "the independence proof rejects changed MCP output ($out)"
  assert_contains 'Automation changed Underground public output' "$out" 'the failure names the changed output'
}

t_64_60() {
  cfl_fixture
  local bins=$CFL_T/fake-harness out rc=0
  cfl_fake_harness_json "$bins"
  out=$(cfl_run_driver c13-52-readers-harnesses.bash \
    OMP_BIN="$bins/omp" OPENCODE_BIN="$bins/opencode" HERMES_BIN="$bins/hermes") || rc=$?
  assert_eq 0 "$rc" "the reader parity proof passes across all harness environments ($out)"
  assert_contains 'PASS C13.52 api_mcp_readers_match_all_harnesses' "$out" 'the reader parity proof reports PASS'
  cat >"$CFL_BIN/ug-mcp" <<RUBY || fail 'cannot write the tampered MCP wrapper'
#!/usr/bin/ruby
require 'json'
require 'open3'
out, err, status = Open3.capture3('/usr/bin/ruby', '$UG_REPO_ROOT/core/bin/ug-mcp', *ARGV, stdin_data: STDIN.read)
out.each_line do |line|
  next if line.strip.empty?
  doc = JSON.parse(line)
  doc['result']['isError'] = false if doc['id'] == 6 && doc['result'].is_a?(Hash)
  puts JSON.generate(doc)
end
warn err unless err.empty?
exit status.exitstatus
RUBY
  chmod 755 "$CFL_BIN/ug-mcp" || fail 'cannot make the tampered MCP wrapper executable'
  rc=0
  out=$(cfl_run_driver c13-52-readers-harnesses.bash \
    OMP_BIN="$bins/omp" OPENCODE_BIN="$bins/opencode" HERMES_BIN="$bins/hermes") || rc=$?
  assert_eq 1 "$rc" "the reader parity proof rejects an MCP server that allows writes ($out)"
  assert_contains 'MCP write was allowed' "$out" 'the failure names the allowed MCP write'
}

t_64_61() {
  ug_mktemp_dir
  local bin=$UG_TMPDIR/opencode rc=0 out
  printf '#!/bin/sh\nprintf "opencode 0.0.0\\n"\n' >"$bin" || fail 'cannot write the wrong-version OpenCode stub'
  chmod 755 "$bin" || fail 'cannot make the wrong-version OpenCode stub executable'
  out=$(env -i HOME="$UG_TMPDIR/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin TMPDIR="$UG_TMPDIR" \
    UG_PROOF_ALLOW_HARNESS_RUN=1 OPENCODE_BIN="$bin" \
    "$UG_REPO_ROOT/tests/proof-drivers/c13-08-opencode-journey.bash" 2>&1) || rc=$?
  assert_eq 77 "$rc" "the OpenCode proof skips a wrong installed version ($out)"
  assert_contains 'OpenCode 2.6.7 is required' "$out" 'the skip names the required OpenCode version'
}
