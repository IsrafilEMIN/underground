# shellcheck shell=bash

proof_install_alert_capture() {
  local dir=$1 chmod_msg=${2:-'cannot make the alert capture executable'}
  cat >"$dir/alert.sh" <<'SH' || die "cannot write the local alert capture"
#!/bin/bash
set -u
umask 077
[[ $# -ge 1 && -n $1 ]] || exit 1
capture=$1
shift
gate=${1:-}
if [[ $# -gt 0 ]]; then shift; fi
payload=$(/bin/cat) || exit 1
[[ -n $payload ]] || exit 1
if [[ -n $gate && $# -gt 0 && -e $gate && ! -L $gate ]]; then
  event=$(printf '%s\n' "$payload" | /usr/bin/ruby -rjson -e 'begin; o = JSON.parse(STDIN.read); print o["event"].to_s; rescue StandardError; end' 2>/dev/null) || event=''
  if [[ $event == begin ]]; then
    if /bin/mv "$gate" "$gate.claimed" 2>/dev/null; then
      result=0
      printf '%s\n' "$payload" | "$@" >/dev/null 2>&1 || result=$?
      printf '%s\n' "$result" >"$gate.result" 2>/dev/null || true
    fi
  fi
fi
printf '%s\n' "$payload" >>"$capture" || exit 1
exit 0
SH
  chmod 700 "$dir/alert.sh" || die "$chmod_msg"
  : >"$dir/alert-capture.jsonl" || die "cannot make the alert capture file"
  chmod 600 "$dir/alert-capture.jsonl" || die "cannot protect the alert capture file"
}

capture_lines() {
  local n
  n=$(/usr/bin/wc -l <"$work/alert-capture.jsonl") || return 1
  printf '%s\n' "$n" | /usr/bin/tr -d ' '
}

alert_count_after() {
  local event=$1 id=$2 from=$3
  "$RUBY" -rjson -e '
event, id, from, path = ARGV
from = from.to_i
n = 0
idx = 0
File.foreach(path) do |line|
  idx += 1
  next if idx <= from
  line = line.strip
  next if line.empty?
  begin
    o = JSON.parse(line)
  rescue JSON::ParserError
    exit 1
  end
  n += 1 if o["event"] == event && o["id"] == id
end
puts n
' "$event" "$id" "$from" "$work/alert-capture.jsonl"
}

alert_summary() {
  local from=${1:-${setup_alerts:-0}}
  "$RUBY" -rjson -e '
path = ARGV[0]
counts = Hash.new(0)
total = 0
File.foreach(path).drop(Integer(ARGV[1])).each do |line|
  line = line.strip
  next if line.empty?
  begin
    o = JSON.parse(line)
  rescue JSON::ParserError
    warn "capture line is not JSON"
    exit 1
  end
  valid = o["format"] == 1 && o["program"] == "underground" && %w[begin end].include?(o["event"]) &&
          %w[id text do since].all? { |k| o[k].is_a?(String) }
  unless valid
    warn "capture line has wrong fields"
    exit 1
  end
  counts["#{o["event"]}:#{o["id"]}"] += 1
  total += 1
end
puts "#{total} events: " + counts.keys.sort.map { |k| "#{k}=#{counts[k]}" }.join(" ")
' "$work/alert-capture.jsonl" "$from"
}
