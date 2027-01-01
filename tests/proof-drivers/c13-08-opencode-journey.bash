#!/bin/bash
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

CASE_NAME=C13.08
PROOF_NAME=opencode_client_journey_recorded
TRIGGER='OpenCode 2.6.7 installed with an isolated disposable home and a readable installed Underground root (set UG_PROOF_ALLOW_HARNESS_RUN=1 to run)'
# shellcheck source=tests/proof-drivers/c13-common.bash
source "${BASH_SOURCE[0]%/*}/c13-common.bash"

c13_require_nonroot
[[ ${UG_PROOF_ALLOW_HARNESS_RUN:-} == 1 ]] ||
  c13_skip 'UG_PROOF_ALLOW_HARNESS_RUN=1 is not set for the disposable harness proof'
bin=$(c13_find_harness OPENCODE_BIN opencode)
version_output=$("$bin" --version 2>/dev/null) || c13_skip 'the installed OpenCode binary did not report a version'
[[ $version_output == *2.6.7* ]] ||
  c13_skip "OpenCode 2.6.7 is required, found: $version_output"
c13_require_root

work=$(mktemp -d "${TMPDIR:-/tmp}/ug-c13-08.XXXXXX") || c13_die 'cannot make the proof work folder'
cleanup() {
  if [[ -n ${work:-} && -d $work && $work == "${TMPDIR:-/tmp}"/ug-c13-08.* ]]; then
    chmod -R u+rwx -- "$work" 2>/dev/null || true
    rm -rf -- "$work" 2>/dev/null || true
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

home=$work/home
project=$work/project
tmp=$work/tmp
cfgdir=$home/.config/opencode
evidence=$work/opencode-evidence.json
mkdir -p "$home" "$project" "$tmp" "$cfgdir/plugins" || c13_die 'cannot make the disposable OpenCode folders'
chmod 700 "$home" "$tmp" || c13_die 'cannot close the disposable OpenCode home'

js_quote() {
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '"%s"' "$s"
}
root_js=$(js_quote "$C13_ROOT")
published_js=$(js_quote "$C13_PUBLISHED")
evidence_js=$(js_quote "$evidence")
cat >"$cfgdir/plugins/c13-journey.js" <<EOF
import { execFileSync } from "node:child_process";
import fs from "node:fs";

const root = $root_js;
const published = $published_js;
const evidence = $evidence_js;
const path = root + "/bin:/usr/bin:/bin";

function run(command, args) {
  try {
    const out = execFileSync(command, args, {
      encoding: "utf8",
      env: { ...process.env, PATH: path, HOME: process.env.HOME },
      maxBuffer: 4 * 1024 * 1024,
    });
    return { ok: true, out: out };
  } catch (error) {
    return { ok: false, code: error.status ?? null, out: String(error.stdout || ""), err: String(error.stderr || "") };
  }
}

const result = {
  status: run(root + "/bin/ug-status", ["--json", "--published", published]),
  client: run(root + "/bin/ug-client", ["status", "--published", published]),
  api: run(root + "/bin/ug-api", ["status", "--published", published]),
  log: run(root + "/bin/ug-log", ["--published", published, "--json", "--last", "1"]),
};
try {
  fs.writeFileSync(evidence, JSON.stringify(result) + "\n");
} catch (_error) {}

export default async function c13JourneyPlugin(_ctx) {
  return {
    event: async () => {
      try { fs.writeFileSync(evidence, JSON.stringify(result) + "\n"); } catch (_error) {}
    },
  };
}
EOF

cat >"$cfgdir/config.json" <<EOF
{
  "\$schema": "https://opencode.ai/config.json",
  "theme": "opencode",
  "model": "anthropic/claude-sonnet-4-5",
  "instructions": ["$home/AGENTS.md"],
  "plugin": ["$cfgdir/plugins/c13-journey.js"],
  "permission": { "edit": "allow", "bash": "allow" }
}
EOF
printf 'Run the public terminal journey only.\n' >"$home/AGENTS.md" || c13_die 'cannot write the disposable OpenCode rules'

run_rc=0
(
  cd "$project" || exit 1
  /usr/bin/env -i \
    HOME="$home" XDG_CONFIG_HOME="$home/.config" TMPDIR="$tmp" \
    PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    /usr/bin/perl -e 'alarm shift; exec @ARGV' 45 \
    "$bin" run --standalone --format json "Reply with ok."
) >"$work/run.out" 2>"$work/run.err" || run_rc=$?
[[ -s $evidence ]] || c13_die "OpenCode produced no local shell API journey evidence (exit $run_rc): $(tail -n 8 "$work/run.err" 2>/dev/null || true)"
/usr/bin/ruby -rjson -e '
d = JSON.parse(File.read(ARGV[0]))
%w[status client api log].each do |name|
  row = d[name]
  abort "missing #{name}" unless row.is_a?(Hash) && row["ok"] == true
end
s = JSON.parse(d["status"]["out"])
c = JSON.parse(d["client"]["out"])
a = JSON.parse(d["api"]["out"])
abort unless s.values_at("format", "program") == [1, "underground"]
abort unless c.values_at("format", "program", "view", "scope") == [1, "ug-client", "status", "public"]
abort unless a.values_at("format", "program", "view", "scope") == [1, "ug-api", "status", "public"]
abort unless %w[state facts messages run log events event_cursor stream_id].all? { |k| s[k] == c[k] && s[k] == a[k] }
row = JSON.parse(d["log"]["out"].lines.find { |l| !l.strip.empty? }.to_s)
abort unless row.values_at("format", "block") == [1, "sync"]
raw = File.read(ARGV[0])
abort if raw.include?(ARGV[1] + "/owner")
' "$evidence" "$C13_ROOT" || c13_die 'the actual OpenCode local shell API journey differs from the public contract'
c13_pass
