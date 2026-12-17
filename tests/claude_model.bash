# shellcheck shell=bash

cm_setup() {
  ug_mktemp_dir
  CM_CODE=$UG_TMPDIR/code
  CM_BIN=$CM_CODE/bin
  CM_HOME=$UG_TMPDIR/home
  CM_DRIVER=$UG_TMPDIR/driver.py
  mkdir -p "$CM_BIN" "$CM_HOME" || fail 'cannot make the claude model tree'
  cp "$UG_REPO_ROOT/host/agent/claude_model.py" "$CM_CODE/claude_model.py" ||
    fail 'cannot copy claude_model.py'
  cat >"$CM_BIN/claude" <<'PY' || fail 'cannot write the claude stub'
#!/usr/bin/python3
import json
import os
import pathlib
import subprocess
import sys
import time

here = pathlib.Path(__file__).resolve().parent
report_path = here / "report.json"
behavior = json.loads((here / "behavior.json").read_text(encoding="utf-8"))
if behavior.get("stderr"):
    print(behavior["stderr"], file=sys.stderr, flush=True)


def read_file(path):
    try:
        return pathlib.Path(path).read_text(encoding="utf-8")
    except OSError:
        return None


def behavior_path(key):
    path = pathlib.Path(behavior[key])
    return path if path.is_absolute() else here / path


argv = sys.argv[1:]
report = {"argv": argv, "env": dict(os.environ), "cwd": os.getcwd()}
for flag, key in (("--settings", "settings"), ("--system-prompt-file", "system")):
    if flag in argv:
        report[key] = read_file(argv[argv.index(flag) + 1])
if "--mcp-config" in argv:
    mcp = json.loads(argv[argv.index("--mcp-config") + 1])
    report["mcp"] = mcp
    server = (mcp.get("mcpServers") or {}).get("ug")
    if server and len(server.get("args", [])) >= 3:
        report["manifest"] = json.loads(read_file(server["args"][2]))
if behavior.get("pid_file"):
    behavior_path("pid_file").write_text(str(os.getpid()), encoding="utf-8")
if behavior.get("spawn_child"):
    child = subprocess.Popen(
        [sys.executable, "-c", "import time; time.sleep(%s)" % behavior.get("child_seconds", 8)]
    )
    if behavior.get("child_pid_file"):
        behavior_path("child_pid_file").write_text(str(child.pid), encoding="utf-8")
if behavior.get("hang_before_read"):
    time.sleep(behavior["hang_before_read"])
rows = []
for line in sys.stdin:
    row = json.loads(line)
    rows.append(row)
    if row.get("shouldQuery") is False:
        if behavior.get("replay_failure"):
            print(json.dumps({"type": "result", "num_turns": 1, "is_error": False}), flush=True)
        else:
            print(json.dumps({"type": "result", "num_turns": 0, "is_error": False}), flush=True)
report["rows"] = rows
report_path.write_text(json.dumps(report), encoding="utf-8")
if behavior.get("bad_output"):
    print("not json", flush=True)
    time.sleep(60)
if behavior.get("error_event"):
    code, text = behavior["error_event"]
    print(
        json.dumps(
            {
                "type": "assistant",
                "error": code,
                "message": {"role": "assistant", "content": [{"type": "text", "text": text}]},
            }
        ),
        flush=True,
    )
    print(
        json.dumps({"type": "result", "subtype": "success", "is_error": True, "num_turns": 1}),
        flush=True,
    )
    sys.exit(1)
if behavior.get("hang"):
    time.sleep(behavior["hang"])
blocks = json.loads(json.dumps(behavior.get("content", [{"type": "text", "text": "ok"}])))
if behavior.get("use_manifest_name"):
    manifest = report.get("manifest") or []
    name = "mcp__ug__" + manifest[0]["name"]
    for block in blocks:
        if block.get("type") == "tool_use":
            block["name"] = name
assistant = {
    "id": "msg_test",
    "type": "message",
    "role": "assistant",
    "model": behavior.get("model", "sonnet"),
    "content": blocks,
    "stop_reason": behavior.get("stop_reason", "end_turn"),
    "stop_sequence": None,
}
if not behavior.get("omit_message_usage"):
    assistant["usage"] = behavior.get(
        "message_usage", {"input_tokens": 3, "output_tokens": 5, "cache_read_input_tokens": 7}
    )
print(json.dumps({"type": "assistant", "message": assistant}), flush=True)
result = {
    "type": "result",
    "subtype": "success",
    "is_error": False,
    "num_turns": 1,
    "usage": behavior.get("result_usage", {"input_tokens": 3, "output_tokens": 5}),
}
if behavior.get("result"):
    result.update(behavior["result"])
print(json.dumps(result), flush=True)
sys.exit(int(behavior.get("exit_code", 0)))
PY
  chmod +x "$CM_BIN/claude" || fail 'cannot make the claude stub executable'
  cat >"$CM_DRIVER" <<'PY' || fail 'cannot write the claude model driver'
import json
import pathlib
import sys
import threading
import time

code = pathlib.Path(sys.argv[1])
request = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
sys.path.insert(0, str(code))
import claude_model

cancel_after = request.pop("cancel_after", None)
cancel = None
if cancel_after is not None:
    cancel = threading.Event()
    timer = threading.Timer(cancel_after, cancel.set)
    timer.daemon = True
    timer.start()
start = time.monotonic()
try:
    message = claude_model.complete(**request, cancel=cancel)
    out = {"ok": message}
except BaseException as error:
    out = {"error": type(error).__name__, "message": str(error)}
out["elapsed"] = time.monotonic() - start
print(json.dumps(out))
PY
}

cm_run() {
  CM_RC=0
  env -i HOME="$CM_HOME" USER=ugtest LOGNAME=ugtest PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    ANTHROPIC_API_KEY=sk-ant-secret ANTHROPIC_AUTH_TOKEN=token-secret \
    ANTHROPIC_BASE_URL=http://127.0.0.1:9 CLAUDE_CODE_OAUTH_TOKEN=oauth-secret \
    GATEWAY_RELAY_TOKEN=relay-secret CLAUDE_CODE_EXTRA_BODY='{}' FOO=bar \
    HTTP_PROXY=http://relay.local:8080 \
    /usr/bin/python3 "$CM_DRIVER" "$CM_CODE" "$UG_TMPDIR/request.json" \
    >"$UG_TMPDIR/out" 2>"$UG_TMPDIR/err" || CM_RC=$?
  CM_OUT=$(cat "$UG_TMPDIR/out")
  CM_ERR=$(cat "$UG_TMPDIR/err")
}

cm_arg() {
  jq -r --arg flag "$2" '(.argv | index($flag)) as $i | if $i == null then "<missing>" else .argv[$i+1] end' "$1"
}

cm_gone() {
  local pid=$1 i
  [[ -n $pid ]] || return 1
  for i in {1..40}; do
    if ! kill -0 "$pid" 2>/dev/null; then return 0; fi
    if [[ $(ps -p "$pid" -o stat= 2>/dev/null) == Z* ]]; then return 0; fi
    sleep 0.05
  done
  return 1
}

t_19_1() {
  local report
  cm_setup
  cat >"$UG_TMPDIR/request.json" <<'JSON'
{
  "model": "sonnet",
  "system": "Be brief.",
  "effort": "high",
  "messages": [
    {"role": "user", "content": "hi"},
    {"role": "assistant", "content": [
      {"type": "text", "text": "calling"},
      {"type": "tool_use", "id": "t1", "name": "probe", "input": {"value": "x"}}
    ]},
    {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "t1", "content": "ok"}]}
  ],
  "tools": [
    {
      "name": "probe",
      "description": "Probe it",
      "input_schema": {"type": "object", "properties": {"value": {"type": "string"}}}
    }
  ],
  "timeout": 10
}
JSON
  cat >"$CM_BIN/behavior.json" <<'JSON'
{
  "content": [
    {"type": "thinking", "thinking": "private", "signature": "sig"},
    {"type": "text", "text": "hello"},
    {"type": "tool_use", "id": "toolu_1", "name": "mcp__ug__probe", "input": {"value": "y"}}
  ],
  "stop_reason": "tool_use",
  "message_usage": {"input_tokens": 3, "output_tokens": 5, "cache_read_input_tokens": 7}
}
JSON
  cm_run
  assert_eq 0 "$CM_RC" "the model call exits 0 ($CM_ERR)"
  assert_eq "private" "$(jq -r '.ok.content[0].thinking' <<<"$CM_OUT")" 'the thinking block is returned'
  assert_eq "hello" "$(jq -r '.ok.content[1].text' <<<"$CM_OUT")" 'the text block is returned'
  assert_eq "probe" "$(jq -r '.ok.content[2].name' <<<"$CM_OUT")" 'mcp__ug__ tool names map back'
  assert_eq "tool_use" "$(jq -r '.ok.stop_reason' <<<"$CM_OUT")" 'the stop reason is returned'
  assert_eq 3 "$(jq -r '.ok.usage.input_tokens' <<<"$CM_OUT")" 'the usage input tokens are returned'
  assert_eq 5 "$(jq -r '.ok.usage.output_tokens' <<<"$CM_OUT")" 'the usage output tokens are returned'
  assert_eq 7 "$(jq -r '.ok.usage.cache_read_input_tokens' <<<"$CM_OUT")" 'the cache usage is returned'
  report=$CM_BIN/report.json
  assert_eq "sonnet" "$(cm_arg "$report" --model)" 'the model is passed'
  assert_eq stream-json "$(cm_arg "$report" --input-format)" 'input is stream-json'
  assert_eq stream-json "$(cm_arg "$report" --output-format)" 'output is stream-json'
  assert_eq '' "$(cm_arg "$report" --tools)" 'Claude side tools are disabled'
  assert_eq dontAsk "$(cm_arg "$report" --permission-mode)" 'permissions deny prompts'
  assert_eq 1 "$(cm_arg "$report" --max-turns)" 'one model turn is allowed'
  assert_eq '' "$(cm_arg "$report" --setting-sources)" 'no setting sources are loaded'
  assert_eq high "$(cm_arg "$report" --effort)" 'the effort is passed'
  assert_eq true "$(jq -r '.argv | index("--strict-mcp-config") != null' "$report")" 'strict MCP is set'
  assert_eq true "$(jq -r '.argv | index("--disable-slash-commands") != null' "$report")" 'slash commands are disabled'
  assert_eq true "$(jq -r '.argv | index("--no-session-persistence") != null' "$report")" 'session persistence is disabled'
  assert_eq '{}' "$(jq -r '.settings' "$report")" 'the settings file is empty'
  assert_eq "Be brief." "$(jq -r '.system' "$report")" 'the system prompt file carries the system text'
  assert_eq "ug" "$(jq -r '.mcp.mcpServers | keys | join(",")' "$report")" 'only the inert MCP server is configured'
  assert_eq "claude_model.py" "$(jq -r '.mcp.mcpServers.ug.args[0] | split("/") | last' "$report")" 'the inert helper is this module'
  assert_eq "--inert-mcp" "$(jq -r '.mcp.mcpServers.ug.args[1]' "$report")" 'the helper uses the inert MCP mode'
  assert_eq "probe" "$(jq -r '.manifest[0].name' "$report")" 'the manifest advertises the tool'
  assert_eq "Probe it" "$(jq -r '.manifest[0].description' "$report")" 'the manifest keeps the description'
  assert_eq string "$(jq -r '.manifest[0].inputSchema.properties.value.type' "$report")" 'the manifest keeps the schema'
  assert_eq "$CM_HOME" "$(jq -r '.env.HOME' "$report")" 'HOME is passed'
  assert_eq ugtest "$(jq -r '.env.USER' "$report")" 'USER is passed'
  assert_eq ugtest "$(jq -r '.env.LOGNAME' "$report")" 'LOGNAME is passed'
  assert_eq null "$(jq -r '.env.ANTHROPIC_API_KEY' "$report")" 'API keys are not passed'
  assert_eq null "$(jq -r '.env.ANTHROPIC_AUTH_TOKEN' "$report")" 'auth tokens are not passed'
  assert_eq null "$(jq -r '.env.ANTHROPIC_BASE_URL' "$report")" 'the base URL is not passed'
  assert_eq null "$(jq -r '.env.CLAUDE_CODE_OAUTH_TOKEN' "$report")" 'OAuth tokens are not passed'
  assert_eq null "$(jq -r '.env.GATEWAY_RELAY_TOKEN' "$report")" 'relay tokens are not passed'
  assert_eq null "$(jq -r '.env.CLAUDE_CODE_EXTRA_BODY' "$report")" 'Claude extra body is not passed'
  assert_eq null "$(jq -r '.env.FOO' "$report")" 'unlisted variables are not passed'
  assert_eq null "$(jq -r '.env.HTTP_PROXY' "$report")" 'proxy variables are not passed'
  assert_eq null "$(jq -r '.env.MAX_THINKING_TOKENS' "$report")" 'thinking stays enabled unless requested off'
  assert_eq 1 "$(jq -r '.env.CLAUDE_CODE_DISABLE_AUTO_MEMORY' "$report")" 'auto memory is disabled'
  assert_eq 1 "$(jq -r '.env.CLAUDE_CODE_DISABLE_CLAUDE_MDS' "$report")" 'Claude markdown files are disabled'
  assert_eq 1 "$(jq -r '.env.CLAUDE_CODE_DISABLE_FILE_MENTIONS' "$report")" 'file mentions are disabled'
  assert_eq 1 "$(jq -r '.env.DISABLE_AUTOUPDATER' "$report")" 'the CLI updater is disabled'
  assert_eq null "$(jq -r '.env.CLAUDE_CODE_ENTRYPOINT' "$report")" 'the CLI default identity is kept'
  assert_eq "$(cd "$CM_CODE" && pwd -P)" "$(jq -r '.cwd' "$report")" 'the child runs in the code directory'
  assert_eq 3 "$(jq -r '.rows | length' "$report")" 'the history is replayed as three frames'
  assert_eq false "$(jq -r '.rows[0].shouldQuery' "$report")" 'the first history frame does not query'
  assert_eq "mcp__ug__probe" "$(jq -r '.rows[1].message.content[1].name' "$report")" 'replayed tool names carry the MCP prefix'
  assert_eq true "$(jq -r '.rows[2].text_not_typed' "$report")" 'the final frame is marked not typed'
  assert_eq "tool_result" "$(jq -r '.rows[2].message.content[0].type' "$report")" 'the tool result is replayed'
  cat >"$UG_TMPDIR/request.json" <<'JSON'
{
  "model": "sonnet",
  "messages": [{"role": "user", "content": "go"}],
  "effort": "none",
  "timeout": 10
}
JSON
  cat >"$CM_BIN/behavior.json" <<'JSON'
{"content": [{"type": "text", "text": "brief"}]}
JSON
  cm_run
  assert_eq 0 "$CM_RC" "the thinking-off call exits 0 ($CM_ERR)"
  assert_eq "brief" "$(jq -r '.ok.content[0].text' <<<"$CM_OUT")" 'the thinking-off call returns text'
  report=$CM_BIN/report.json
  assert_eq "<missing>" "$(cm_arg "$report" --effort)" 'effort none does not pass --effort'
  assert_eq 0 "$(jq -r '.env.MAX_THINKING_TOKENS' "$report")" 'effort none disables thinking'
}

t_19_2() {
  local report
  cm_setup
  cat >"$UG_TMPDIR/request.json" <<'JSON'
{
  "model": "sonnet",
  "messages": [{"role": "user", "content": "go"}],
  "timeout": 10
}
JSON
  cat >"$CM_BIN/behavior.json" <<'JSON'
{
  "content": [{"type": "text", "text": "plain"}],
  "omit_message_usage": true,
  "result_usage": {"input_tokens": 11, "output_tokens": 4}
}
JSON
  cm_run
  assert_eq 0 "$CM_RC" "the tool-less call exits 0 ($CM_ERR)"
  assert_eq "plain" "$(jq -r '.ok.content[0].text' <<<"$CM_OUT")" 'the text answer is returned'
  assert_eq 11 "$(jq -r '.ok.usage.input_tokens' <<<"$CM_OUT")" 'usage falls back to the result event'
  assert_eq 4 "$(jq -r '.ok.usage.output_tokens' <<<"$CM_OUT")" 'result output usage is used'
  report=$CM_BIN/report.json
  assert_eq 0 "$(jq -r '.mcp.mcpServers | length' "$report")" 'no MCP server is configured without tools'
  assert_eq null "$(jq -r '.manifest // null' "$report")" 'no inert manifest is written without tools'
  assert_eq "<missing>" "$(cm_arg "$report" --effort)" 'effort is omitted when not requested'
  assert_eq 1 "$(jq -r '.rows | length' "$report")" 'a single user frame is replayed'
  assert_eq false "$(jq -r '.rows[0] | has("shouldQuery")' "$report")" 'the final frame queries by default'
  assert_eq true "$(jq -r '.rows[0].text_not_typed' "$report")" 'the final frame is marked not typed'
  assert_eq "go" "$(jq -r '.rows[0].message.content[0].text' "$report")" 'the user string becomes a text block'
}

t_19_3() {
  local report long
  cm_setup
  long="probe_long_$(printf 'x%.0s' {1..50})"
  cat >"$UG_TMPDIR/request.json" <<JSON
{
  "model": "sonnet",
  "messages": [{"role": "user", "content": "go"}],
  "tools": [
    {"name": "$long", "description": "Long", "input_schema": {"type": "object"}}
  ],
  "timeout": 10
}
JSON
  cat >"$CM_BIN/behavior.json" <<'JSON'
{
  "content": [
    {"type": "text", "text": "calling"},
    {"type": "tool_use", "id": "toolu_1", "name": "placeholder", "input": {}}
  ],
  "use_manifest_name": true,
  "stop_reason": "tool_use",
  "result": {"subtype": "error_max_turns", "is_error": true},
  "exit_code": 1
}
JSON
  cm_run
  assert_eq 0 "$CM_RC" "the max-turn tool call exits 0 ($CM_ERR)"
  assert_eq "tool_use" "$(jq -r '.ok.content[1].type' <<<"$CM_OUT")" 'the tool_use block is returned'
  assert_eq "$long" "$(jq -r '.ok.content[1].name' <<<"$CM_OUT")" 'the long aliased tool name maps back'
  assert_eq "tool_use" "$(jq -r '.ok.stop_reason' <<<"$CM_OUT")" 'the tool stop reason is returned'
  assert_eq 5 "$(jq -r '.ok.usage.output_tokens' <<<"$CM_OUT")" 'the tool call keeps its usage'
  report=$CM_BIN/report.json
  assert_eq 55 "$(jq -r '.manifest[0].name | length' "$report")" 'the MCP manifest aliases long tool names'
  assert_eq 1 "$(jq -r '.manifest[0].name != "'"$long"'" | if . then 1 else 0 end' "$report")" \
    'the long tool name is aliased'
}

t_19_4() {
  cm_setup
  cat >"$UG_TMPDIR/request.json" <<'JSON'
{
  "model": "sonnet",
  "messages": [
    {"role": "user", "content": "hi"},
    {"role": "assistant", "content": [{"type": "text", "text": "ok"}]},
    {"role": "user", "content": "go"}
  ],
  "timeout": 10
}
JSON
  cat >"$CM_BIN/behavior.json" <<'JSON'
{"content": [{"type": "text", "text": "failed"}], "result": {"subtype": "error_during_execution", "is_error": true}, "exit_code": 1, "stderr": "SECRET-STDERR-MARKER"}
JSON
  cm_run
  assert_eq RuntimeError "$(jq -r '.error' <<<"$CM_OUT")" 'a failed result raises RuntimeError'
  assert_contains 'error_during_execution' "$(jq -r '.message' <<<"$CM_OUT")" 'the failed result names its subtype'
  assert_contains 'exit 1' "$(jq -r '.message' <<<"$CM_OUT")" 'the failed result reports the exit code'
  if [[ $CM_OUT == *SECRET-STDERR-MARKER* ]]; then fail 'the error exposes child stderr'; fi
  cat >"$CM_BIN/behavior.json" <<'JSON'
{"error_event": ["authentication_failed", "not logged in"], "exit_code": 1}
JSON
  cm_run
  assert_eq RuntimeError "$(jq -r '.error' <<<"$CM_OUT")" 'an assistant error event raises RuntimeError'
  assert_contains 'not logged in' "$(jq -r '.message' <<<"$CM_OUT")" 'the assistant error detail is reported'
  assert_contains 'exit 1' "$(jq -r '.message' <<<"$CM_OUT")" 'the error event reports the exit code'
  cat >"$CM_BIN/behavior.json" <<'JSON'
{"bad_output": true}
JSON
  cm_run
  assert_eq RuntimeError "$(jq -r '.error' <<<"$CM_OUT")" 'invalid stream-json output raises RuntimeError'
  assert_contains 'stream-json' "$(jq -r '.message' <<<"$CM_OUT")" 'the invalid output error names stream-json'
  cat >"$CM_BIN/behavior.json" <<'JSON'
{"content": [{"type": "text", "text": "no usage"}], "omit_message_usage": true, "result": {"usage": null}}
JSON
  cm_run
  assert_eq RuntimeError "$(jq -r '.error' <<<"$CM_OUT")" 'missing usage raises RuntimeError'
  assert_contains 'usage' "$(jq -r '.message' <<<"$CM_OUT")" 'the missing usage error names usage'
  cat >"$CM_BIN/behavior.json" <<'JSON'
{"content": [{"type": "text", "text": "ok"}], "replay_failure": true}
JSON
  cm_run
  assert_eq RuntimeError "$(jq -r '.error' <<<"$CM_OUT")" 'a failed replay raises RuntimeError'
  assert_contains 'history replay' "$(jq -r '.message' <<<"$CM_OUT")" 'the replay error names history replay'
}

t_19_5() {
  local manifest out
  cm_setup
  manifest=$UG_TMPDIR/tools.json
  cat >"$manifest" <<'JSON'
[{"name": "probe", "description": "Probe it", "inputSchema": {"type": "object", "properties": {"value": {"type": "string"}}}}]
JSON
  out=$(
    printf '%s\n' \
      '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}' \
      '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
      '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
      '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"probe","arguments":{"value":"x"}}}' |
      /usr/bin/python3 "$CM_CODE/claude_model.py" --inert-mcp "$manifest"
  ) || fail 'the inert MCP helper exits nonzero'
  assert_eq 3 "$(jq -s length <<<"$out")" 'the inert helper answers only requests with ids'
  assert_eq "2024-11-05" "$(jq -s -r '.[0].result.protocolVersion' <<<"$out")" 'the helper completes initialize'
  assert_eq "probe" "$(jq -s -r '.[1].result.tools[0].name' <<<"$out")" 'the helper lists the manifest tools'
  assert_eq "Probe it" "$(jq -s -r '.[1].result.tools[0].description' <<<"$out")" 'the helper lists descriptions'
  assert_eq "string" "$(jq -s -r '.[1].result.tools[0].inputSchema.properties.value.type' <<<"$out")" \
    'the helper lists input schemas'
  assert_eq true "$(jq -s -r '.[2].result.isError' <<<"$out")" 'the helper never executes a tool call'
  assert_contains 'Denied' "$(jq -s -r '.[2].result.content[0].text' <<<"$out")" 'the helper denies tool calls'
}

t_19_6() {
  cm_setup
  cat >"$UG_TMPDIR/request.json" <<'JSON'
{
  "model": "sonnet",
  "messages": [{"role": "user", "content": "go"}],
  "timeout": 1.0
}
JSON
  cat >"$CM_BIN/behavior.json" <<'JSON'
{
  "pid_file": "claude.pid",
  "child_pid_file": "child.pid",
  "spawn_child": true,
  "child_seconds": 8,
  "hang": 60
}
JSON
  cm_run
  assert_eq 0 "$CM_RC" "the timed out call returns through the driver ($CM_ERR)"
  assert_eq TimeoutError "$(jq -r '.error' <<<"$CM_OUT")" 'a hanging claude call times out'
  assert_eq 0 "$(cm_gone "$(cat "$CM_BIN/claude.pid")" && echo 0 || echo 1)" 'the timed out claude process is gone'
  assert_eq 0 "$(cm_gone "$(cat "$CM_BIN/child.pid")" && echo 0 || echo 1)" 'the timed out process tree is gone'
  rm -f "$CM_BIN/claude.pid" "$CM_BIN/child.pid"
  cat >"$UG_TMPDIR/request.json" <<'JSON'
{
  "model": "sonnet",
  "messages": [{"role": "user", "content": "go"}],
  "timeout": 30,
  "cancel_after": 1.0
}
JSON
  cm_run
  assert_eq 0 "$CM_RC" "the cancelled call returns through the driver ($CM_ERR)"
  assert_eq InterruptedError "$(jq -r '.error' <<<"$CM_OUT")" 'a cancelled call raises InterruptedError'
  assert_eq true "$(jq -r '.elapsed < 3' <<<"$CM_OUT")" 'cancellation returns promptly'
  assert_eq 0 "$(cm_gone "$(cat "$CM_BIN/claude.pid")" && echo 0 || echo 1)" 'the cancelled claude process is gone'
  assert_eq 0 "$(cm_gone "$(cat "$CM_BIN/child.pid")" && echo 0 || echo 1)" 'the cancelled process tree is gone'
}
