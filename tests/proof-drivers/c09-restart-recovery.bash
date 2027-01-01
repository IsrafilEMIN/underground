#!/bin/bash
# Read-only external proof driver for restart and crash recovery cases
# C09.100-C09.111 (Tern daemon, remote, boot, firewall and login timeline).
#
# usage: c09-restart-recovery.bash --case C09.100..C09.111 --evidence FILE
#        c09-restart-recovery.bash --case C09.100..C09.111 --check
#        c09-restart-recovery.bash --help
#
# Safe procedure:
#   Use only isolated synthetic fixtures with explicit approval for each
#   reboot and separate fault injection. Never change live settings, owner
#   data, production services or run live fault tests. This driver is
#   read-only: it reads one evidence file and never restarts anything, edits
#   accounts, changes services, opens sockets or runs a privileged command.
#   Run it as a non-root user, without sudo. No SSH login is required to
#   start or run this proof. Do not begin from SSH or a GUI login: the fresh
#   authorized external client command and independent receiver effect must
#   occur before any GUI or SSH login on the target.
#   Evidence that records GUI or SSH login before the pre-login proof, or an
#   unknown login state, is marked unproven and rejected.
#
#   An outside read-only observer records the boot, unlock, firewall, service
#   start, first ready, roundtrip, login, detection and recovery timeline on
#   its own clock. A separate authorized outside client (for example over the
#   tailnet) sends a fresh command with a unique challenge token and records
#   the exact response or timeout. An independent receiver records the effect
#   and receipt. Hide vendor command syntax behind the neutral JSON protocol
#   below; no core or vendor logic belongs in this driver.
#
#   Evidence JSON (format 1, protocol "ug-restart-proof") has these sections:
#     case      requested C09.10N/C09.111
#     fixture   {host, clock, synthetic: true, isolated: true}
#     observer  {id, host, clock, timeline: [{at, event, command_id?}], observations: {...}}
#     client    {id, host, clock, performed, authorized, transport, command_id,
#                token, prior: [...], command, expected_response, response,
#                exit, timed_out, started_at, finished_at, timeout_seconds?,
#                baseline_command_ids: [...]}
#     receiver  {id, host, clock, entries: [{id, command_id, kind, effects,
#                receipt, acknowledged, status, at}]}
#     session   {gui_login_before_prelogin_check: false,
#                ssh_login_before_prelogin_check: false}
#     checker   {exit, error, action, effect}
#   Observer, client and receiver need distinct ids and clocks outside the
#   fixture host; the timeline is monotonic. Roundtrip events carry the
#   command_id they prove: any baseline event precedes the crash and the
#   fresh event follows recovery, and baseline and fresh receiver markers
#   must keep their own ids and order. The client command id and token
#   must not appear in prior, the command and response must bind the token,
#   and the receiver must show one confirmed effect for the fresh command
#   (zero effects for timeout cases, one unacknowledged pending action for
#   C09.110). Process id, socket, ready flag, listener, previous session and
#   self-attestation are rejected as proof bases. The recorded checker result
#   is compared with the exact exit, error, action and effect expected for the
#   selected case from the restart specification; the driver itself exits 0
#   on PASS, 1 on FAIL, 64 on usage and 77 on precondition skip.
#
#   Set UG_RESTART_PROOF_ISOLATED=1 only on an isolated synthetic fixture with
#   explicit reboot and fault-injection approval to make --check report ready.
#   Launchd registration preflight is a separate read-only preflight; this
#   driver never calls launchctl and only verifies observer registration
#   evidence.
#
#   Collection steps (operator; outside this driver, no starts or stops):
#     1. On an isolated synthetic host with separate approval for the reboot
#        and each fault injection, check each required boot item before the
#        reboot:
#          /usr/bin/ruby tests/proof-drivers/boot-registration.rb LABEL USER PROGRAM [ARG ...]
#     2. Reboot and unlock without a GUI or SSH login. On a separate host,
#        the observer records timeline and observation fields on its own
#        clock, including every listener probe required by the case.
#     3. From an authorized tailnet client device, not SSH, send a fresh
#        terminal command before any login. Save command_id, token, prior ids,
#        command, expected_response, exact response or timeout (exit 124),
#        transport, exit and start/finish times.
#     4. Record the independent receiver ledger (one entry per command_id with
#        effects, receipt, acknowledged, status and time) and the exact
#        checker exit, error, action and effect.
#     5. Put the sections above into a private evidence JSON and run:
#          tests/proof-drivers/c09-restart-recovery.bash --check --case C09.100
#          tests/proof-drivers/c09-restart-recovery.bash --case C09.100 --evidence /path/to/evidence.json
set -uo pipefail
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
umask 077

usage() {
  printf 'usage: c09-restart-recovery.bash --case C09.100..C09.111 --evidence FILE\n' >&2
  printf '       c09-restart-recovery.bash --case C09.100..C09.111 --check\n' >&2
  printf '       c09-restart-recovery.bash --help\n' >&2
}

help() {
  local script=${BASH_SOURCE[0]} dir
  [[ $script == */* ]] || script=./$script
  dir=$(cd -P "${script%/*}" && pwd -P) || return 1
  awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 && !/^#/ { exit }' "$dir/${script##*/}"
}

case_meta() {
  case ${1:-} in
    C09.100) printf '%s|%s|%s|%s\n' 0 '' '' authorized_tern_roundtrip_before_login_one_effect ;;
    C09.101) printf '%s|%s|%s|%s\n' 76 'boot item missing: Tern daemon' \
      'restore the Tern daemon boot item and rerun the proof before login' \
      absent_boot_item_reported_specific_service ;;
    C09.102) printf '%s|%s|%s|%s\n' 0 '' '' daemon_crash_detected_recovered_fresh_roundtrip ;;
    C09.103) printf '%s|%s|%s|%s\n' 0 '' '' remote_crash_detected_recovered_without_ssh_fresh_roundtrip ;;
    C09.104) printf '%s|%s|%s|%s\n' 0 '' '' late_network_fail_closed_then_fresh_roundtrip ;;
    C09.105) printf '%s|%s|%s|%s\n' 77 'firewall protection failed' \
      'keep Tern unexposed and restore the firewall before retry' \
      firewall_failure_blocks_tern_exposure ;;
    C09.106) printf '%s|%s|%s|%s\n' 77 'duplicate Tern jobs after login' \
      'remove the duplicate login jobs and keep one boot supervisor' \
      duplicate_login_jobs_flagged_unsafe ;;
    C09.107) printf '%s|%s|%s|%s\n' 0 '' '' disabled_tern_remote_stays_off_before_and_after_login ;;
    C09.108) printf '%s|%s|%s|%s\n' 77 'crash loop: Tern daemon restarts stopped' \
      'stop restarting, inspect the crash cause and repair before retrying' \
      crash_loop_stopped_and_reported_unready ;;
    C09.109) printf '%s|%s|%s|%s\n' 124 'terminal roundtrip timed out after false-ready signal' \
      'do not mark Tern ready; fix the daemon or remote and repeat the fresh client roundtrip' \
      false_ready_rejected_timeout_no_effect ;;
    C09.110) printf '%s|%s|%s|%s\n' 76 'in-flight effect not confirmed' \
      'reconcile receiver evidence before retrying the action' \
      uncertain_effect_stays_pending_no_duplicate ;;
    C09.111) printf '%s|%s|%s|%s\n' 0 '' '' interrupted_boot_recovered_one_supervisor_fresh_roundtrip ;;
    *) return 1 ;;
  esac
}

skip() {
  local case_id=$1 effect=$2 reason=$3
  printf 'skip %s %s: %s; external proof trigger: tests/proof-drivers/c09-restart-recovery.bash --case %s --evidence /path/to/evidence.json\n' \
    "$case_id" "$effect" "$reason" "$case_id" >&2
  exit 77
}

case_id=''
evidence=''
check=0
while (($#)); do
  case $1 in
    --case)
      (($# >= 2)) || { usage; exit 64; }
      [[ -z $case_id ]] || { usage; exit 64; }
      case_id=$2
      shift 2
      ;;
    --evidence)
      (($# >= 2)) || { usage; exit 64; }
      [[ -z $evidence ]] || { usage; exit 64; }
      evidence=$2
      shift 2
      ;;
    --check)
      check=$((check + 1))
      shift
      ;;
    -h|--help)
      (($# == 1)) || { usage; exit 64; }
      help
      exit 0
      ;;
    *)
      usage
      exit 64
      ;;
  esac
done

[[ -n $case_id ]] || { usage; exit 64; }
meta=$(case_meta "$case_id") || { usage; exit 64; }
IFS='|' read -r expected_exit expected_error expected_action expected_effect <<<"$meta"

if ((check > 0)); then
  ((check == 1)) || { usage; exit 64; }
  [[ -z $evidence ]] || { usage; exit 64; }
  [[ $(/usr/bin/uname -s 2>/dev/null) == Darwin ]] ||
    skip "$case_id" "$expected_effect" 'run --check on the isolated macOS synthetic fixture'
  [[ ${EUID:-$(/usr/bin/id -u)} -ne 0 ]] ||
    skip "$case_id" "$expected_effect" 'run as the non-root proof owner; this driver never needs privilege'
  [[ -x /usr/bin/ruby ]] || skip "$case_id" "$expected_effect" 'system Ruby is not available'
  [[ ${UG_RESTART_PROOF_ISOLATED:-} == 1 ]] ||
    skip "$case_id" "$expected_effect" 'set UG_RESTART_PROOF_ISOLATED=1 only on an isolated synthetic fixture with explicit reboot and fault-injection approval'
  printf 'ready %s %s: external proof trigger: tests/proof-drivers/c09-restart-recovery.bash --case %s --evidence /path/to/evidence.json\n' \
    "$case_id" "$expected_effect" "$case_id"
  exit 0
fi

[[ -n $evidence ]] || { usage; exit 64; }
[[ -x /usr/bin/ruby ]] ||
  skip "$case_id" "$expected_effect" 'system Ruby is not available'
if [[ ! -f $evidence || -L $evidence ]]; then
  printf 'FAIL %s %s: evidence must be a readable plain file\n' "$case_id" "$expected_effect"
  exit 1
fi

/usr/bin/ruby -rjson - "$case_id" "$evidence" "$expected_exit" "$expected_error" \
  "$expected_action" "$expected_effect" <<'RUBY'
def fail_case!(case_id, effect, message)
  puts "FAIL #{case_id} #{effect}: #{message}"
  exit 1
end

def text?(value)
  value.is_a?(String) && !value.strip.empty?
end

def number?(value)
  value.is_a?(Numeric) && value >= 0
end

def timeline_order!(timeline, sequence, case_id, effect)
  index = 0
  timeline.each do |entry|
    index += 1 if index < sequence.length && entry['event'] == sequence[index]
  end
  return if index == sequence.length
  fail_case!(case_id, effect, "observer timeline is missing or misorders required event #{sequence[index]}")
end

def status_fields!(status, case_id, effect)
  fail_case!(case_id, effect, 'observer status evidence is missing') unless status.is_a?(Hash)
  fail_case!(case_id, effect, 'status does not report the last confirmed result') unless text?(status['last_confirmed'])
  unless status['attempts'].is_a?(Integer) && status['attempts'] > 0
    fail_case!(case_id, effect, 'status does not report the attempt count')
  end
  fail_case!(case_id, effect, 'status does not report the next action') unless text?(status['next_action'])
  fail_case!(case_id, effect, 'status does not report the recovery time') unless number?(status['recovery_seconds'])
end

def status_retries!(status, retries, recovery, case_id, effect)
  fail_case!(case_id, effect, 'status attempt count differs from observed retries') unless status['attempts'] == retries['attempts']
  fail_case!(case_id, effect, 'status recovery time differs from observed recovery') unless status['recovery_seconds'] == recovery['seconds']
end

def observer_hash!(observations, key, case_id, effect)
  value = observations[key]
  fail_case!(case_id, effect, "observer observations miss #{key}") unless value.is_a?(Hash)
  value
end

def observer_probes!(observations, case_id, effect)
  probes = observations['probes']
  fail_case!(case_id, effect, 'observer listener probes are missing') unless probes.is_a?(Array) && !probes.empty?
  probes.each do |probe|
    unless probe.is_a?(Hash) && text?(probe['scope']) && (probe['exposed'] == true || probe['exposed'] == false)
      fail_case!(case_id, effect, 'observer listener probe is malformed')
    end
    if probe.key?('stage') && !%w[startup after_retry].include?(probe['stage'])
      fail_case!(case_id, effect, 'observer listener probe has an unknown stage')
    end
    fail_case!(case_id, effect, 'Tern listener was exposed when the case requires no exposure') if probe['exposed'] == true
  end
  probes
end

case_id, evidence_path, exp_exit, exp_error, exp_action, exp_effect = ARGV
exp_exit = Integer(exp_exit)

begin
  doc = JSON.parse(File.binread(evidence_path))
rescue StandardError
  fail_case!(case_id, exp_effect, 'evidence is not readable JSON')
end
fail_case!(case_id, exp_effect, 'evidence is not a JSON object') unless doc.is_a?(Hash)
unless doc['format'] == 1 && doc['protocol'] == 'ug-restart-proof'
  fail_case!(case_id, exp_effect, 'evidence does not use the neutral ug-restart-proof format 1 protocol')
end
unless doc['case'] == case_id
  fail_case!(case_id, exp_effect, "evidence does not belong to requested case #{case_id}")
end

fixture = doc['fixture']
unless fixture.is_a?(Hash) && text?(fixture['host']) && text?(fixture['clock']) &&
       fixture['synthetic'] == true && fixture['isolated'] == true
  fail_case!(case_id, exp_effect, 'evidence is not from an isolated synthetic fixture; live production is not accepted')
end

observer = doc['observer']
client = doc['client']
receiver = doc['receiver']
[observer, client, receiver].each_with_index do |source, index|
  name = %w[observer client receiver][index]
  unless source.is_a?(Hash) && text?(source['id']) && text?(source['host']) && text?(source['clock'])
    fail_case!(case_id, exp_effect, "#{name} source record needs independent id, host and clock")
  end
  if source['host'] == fixture['host']
    fail_case!(case_id, exp_effect, "#{name} is not outside the synthetic fixture host")
  end
  if source['clock'] == fixture['clock']
    fail_case!(case_id, exp_effect, "#{name} does not have an independent clock")
  end
end
unless [observer['id'], client['id'], receiver['id']].uniq.length == 3
  fail_case!(case_id, exp_effect, 'observer, client and receiver are not independent sources')
end
unless [observer['clock'], client['clock'], receiver['clock']].uniq.length == 3
  fail_case!(case_id, exp_effect, 'observer, client and receiver do not use independent clocks')
end

banned_bases = %w[process_id pid socket ready ready_flag listener previous_session prior_session old_session self_report status_only]
[doc, observer, client, receiver, doc['checker']].each do |section|
  next unless section.is_a?(Hash)
  %w[proof_basis basis].each do |key|
    value = section[key]
    next if value.nil?
    if value.is_a?(String) && banned_bases.include?(value.downcase)
      fail_case!(case_id, exp_effect, "proof basis #{value} is not accepted; require a fresh authorized client command, receiver confirmation and observer timeline")
    end
  end
end
if doc.key?('proof_basis') && doc['proof_basis'] != 'independent_client_receiver_timeline'
  fail_case!(case_id, exp_effect, 'proof basis is not independent client, receiver and observer evidence')
end
if doc['self_attested'] == true
  fail_case!(case_id, exp_effect, 'self-attestation is not accepted as proof')
end

session = doc['session']
fail_case!(case_id, exp_effect, 'unproven: GUI/SSH login state is missing') unless session.is_a?(Hash)
if session['gui_login_before_prelogin_check'] == true
  fail_case!(case_id, exp_effect, 'unproven: GUI login had already occurred before the pre-login proof')
elsif session['gui_login_before_prelogin_check'] != false
  fail_case!(case_id, exp_effect, 'unproven: GUI login state is unknown; cannot prove pre-login startup')
end
if session['ssh_login_before_prelogin_check'] == true
  fail_case!(case_id, exp_effect, 'unproven: SSH login had already occurred before the pre-login proof')
elsif session['ssh_login_before_prelogin_check'] != false
  fail_case!(case_id, exp_effect, 'unproven: SSH login state is unknown; cannot prove pre-login startup')
end

timeline = observer['timeline']
fail_case!(case_id, exp_effect, 'observer timeline is missing') unless timeline.is_a?(Array) && !timeline.empty?
last_at = nil
timeline.each do |entry|
  unless entry.is_a?(Hash) && number?(entry['at']) && text?(entry['event'])
    fail_case!(case_id, exp_effect, 'observer timeline entries need a numeric at and event name')
  end
  if last_at && entry['at'] < last_at
    fail_case!(case_id, exp_effect, 'observer timeline is not monotonic')
  end
  last_at = entry['at']
end

sequences = {
  'C09.100' => %w[boot locked_check unlock firewall_verified service_start first_ready roundtrip_success],
  'C09.101' => %w[boot unlock missing_boot_item_reported],
  'C09.102' => %w[boot unlock roundtrip_success crash first_detection recovery roundtrip_success],
  'C09.103' => %w[boot unlock roundtrip_success crash first_detection recovery roundtrip_success],
  'C09.104' => %w[boot unlock offline_check network_restored firewall_verified service_start first_ready roundtrip_success],
  'C09.105' => %w[boot unlock firewall_failed probe_startup probe_retry],
  'C09.106' => %w[boot unlock pre_login_check gui_login post_login_check],
  'C09.107' => %w[boot unlock pre_login_check local_daemon_verified gui_login post_login_check],
  'C09.108' => %w[boot unlock crash_loop_started crash_loop_stopped],
  'C09.109' => %w[boot unlock false_ready_published roundtrip_timeout],
  'C09.110' => %w[boot unlock crash daemon_restarted pre_login_check],
  'C09.111' => %w[boot firewall_verified service_start interrupted reboot unlock firewall_verified service_start first_ready roundtrip_success]
}
prelogin_events = {
  'C09.100' => 'roundtrip_success',
  'C09.101' => 'missing_boot_item_reported',
  'C09.102' => 'roundtrip_success',
  'C09.103' => 'roundtrip_success',
  'C09.104' => 'roundtrip_success',
  'C09.105' => 'probe_retry',
  'C09.106' => 'pre_login_check',
  'C09.107' => 'pre_login_check',
  'C09.108' => 'crash_loop_stopped',
  'C09.109' => 'roundtrip_timeout',
  'C09.110' => 'pre_login_check',
  'C09.111' => 'roundtrip_success'
}
timeline_order!(timeline, sequences[case_id], case_id, exp_effect)
pre_index = nil
timeline.each_with_index do |entry, index|
  pre_index = index if entry['event'] == prelogin_events[case_id]
end
unless pre_index
  fail_case!(case_id, exp_effect, "observer timeline misses the pre-login proof event #{prelogin_events[case_id]}")
end
timeline.each_with_index do |entry, index|
  if entry['event'] == 'ssh_login'
    fail_case!(case_id, exp_effect, 'unproven: SSH login occurred in the observer timeline')
  end
  if entry['event'] == 'gui_login' && index < pre_index
    fail_case!(case_id, exp_effect, 'unproven: GUI login occurred before the pre-login proof')
  end
end

client_modes = {
  'C09.100' => :success, 'C09.101' => :none, 'C09.102' => :success,
  'C09.103' => :success, 'C09.104' => :success, 'C09.105' => :none,
  'C09.106' => :none, 'C09.107' => :none, 'C09.108' => :none,
  'C09.109' => :timeout, 'C09.110' => :none, 'C09.111' => :success
}
baseline_counts = { 'C09.102' => 1, 'C09.103' => 1, 'C09.111' => 1 }
client_mode = client_modes[case_id]
performed = client['performed']
unless performed == true || performed == false
  fail_case!(case_id, exp_effect, 'independent client record is missing performed state')
end
baseline_ids = client['baseline_command_ids'] || []
if client_mode == :none
  if performed != false
    fail_case!(case_id, exp_effect, 'case does not define a fresh terminal roundtrip; client must not claim one')
  end
  unless text?(client['reason'])
    fail_case!(case_id, exp_effect, 'client record must state why no terminal roundtrip applies')
  end
  unless baseline_ids.is_a?(Array) && baseline_ids.all? { |id| text?(id) }
    fail_case!(case_id, exp_effect, 'baseline command evidence is invalid')
  end
else
  if performed != true
    fail_case!(case_id, exp_effect, 'missing fresh authorized client command')
  end
  unless client['authorized'] == true && text?(client['transport'])
    fail_case!(case_id, exp_effect, 'client is not an authorized external client')
  end
  if client['transport'].to_s.downcase.include?('ssh')
    fail_case!(case_id, exp_effect, 'client proof must not use SSH login')
  end
  %w[command_id token command expected_response].each do |key|
    unless text?(client[key])
      fail_case!(case_id, exp_effect, "client record misses #{key}")
    end
  end
  prior = client['prior']
  unless prior.is_a?(Array) && prior.all? { |item| item.is_a?(String) }
    fail_case!(case_id, exp_effect, 'client prior command list is missing')
  end
  command_id = client['command_id']
  token = client['token']
  unless token.length >= 8 && token =~ /\A[A-Za-z0-9_-]+\z/
    fail_case!(case_id, exp_effect, 'client challenge token is malformed')
  end
  if prior.include?(token) || prior.include?(command_id)
    fail_case!(case_id, exp_effect, 'client command or challenge was reused from a prior session')
  end
  unless client['command'].include?(token) && client['expected_response'].include?(token)
    fail_case!(case_id, exp_effect, 'client command and expected response do not bind the fresh challenge token')
  end
  unless number?(client['started_at']) && number?(client['finished_at']) && client['finished_at'] >= client['started_at']
    fail_case!(case_id, exp_effect, 'client timing is missing or reversed')
  end
  if client_mode == :success
    unless client['timed_out'] == false && client['exit'] == 0
      fail_case!(case_id, exp_effect, 'fresh client command did not complete successfully')
    end
    unless client['response'].is_a?(String) && client['response'] == client['expected_response'] &&
           client['response'].include?(token)
      fail_case!(case_id, exp_effect, 'fresh client response does not match the exact expected response')
    end
  else
    unless client['timed_out'] == true && client['exit'] == 124 &&
           (client['response'].nil? || client['response'] == '')
      fail_case!(case_id, exp_effect, 'terminal roundtrip did not time out with no matching response')
    end
    unless number?(client['timeout_seconds']) && client['timeout_seconds'] > 0 &&
           client['finished_at'] - client['started_at'] >= client['timeout_seconds']
      fail_case!(case_id, exp_effect, 'client timeout was not observed through the checker deadline')
    end
  end
  unless baseline_ids.is_a?(Array) && baseline_ids.all? { |id| text?(id) } &&
         baseline_ids.uniq.length == baseline_ids.length &&
         !baseline_ids.include?(command_id) && !baseline_ids.include?(token)
    fail_case!(case_id, exp_effect, 'baseline command evidence is invalid')
  end
end
  unless baseline_ids.length == (baseline_counts[case_id] || 0)
    fail_case!(case_id, exp_effect, 'baseline command count differs from the case trigger')
  end
  if client_mode == :success
    roundtrips = timeline.select { |entry| entry['event'] == 'roundtrip_success' }
    roundtrips.each do |entry|
      unless text?(entry['command_id'])
        fail_case!(case_id, exp_effect, 'roundtrip timeline event lacks its command id')
      end
    end
    expected_timeline_ids =
      if %w[C09.102 C09.103].include?(case_id)
        baseline_ids + [client['command_id']]
      else
        [client['command_id']]
      end
    unless roundtrips.map { |entry| entry['command_id'] } == expected_timeline_ids
      fail_case!(case_id, exp_effect, 'baseline and fresh roundtrip timeline events cannot be swapped')
    end
  elsif client_mode == :timeout
    timeouts = timeline.select { |entry| entry['event'] == 'roundtrip_timeout' }
    unless timeouts.length == 1 && timeouts.first['command_id'] == client['command_id']
      fail_case!(case_id, exp_effect, 'timeout timeline event does not bind the fresh client command')
    end
  elsif timeline.any? { |entry| entry['event'] == 'roundtrip_success' }
    fail_case!(case_id, exp_effect, 'case without a fresh terminal roundtrip must not record a roundtrip_success event')
  end

receiver_modes = {
  'C09.100' => :success, 'C09.101' => :none, 'C09.102' => :success,
  'C09.103' => :success, 'C09.104' => :success, 'C09.105' => :none,
  'C09.106' => :none, 'C09.107' => :none, 'C09.108' => :none,
  'C09.109' => :timeout, 'C09.110' => :pending, 'C09.111' => :success
}
receiver_mode = receiver_modes[case_id]
entries = receiver['entries']
fail_case!(case_id, exp_effect, 'independent receiver ledger is missing') unless entries.is_a?(Array)
seen = {}
last_entry_at = nil
entries.each do |entry|
  unless entry.is_a?(Hash) && text?(entry['id']) && text?(entry['command_id']) && text?(entry['kind']) &&
         entry['effects'].is_a?(Integer) && entry['effects'] >= 0 &&
         (entry['receipt'] == true || entry['receipt'] == false) &&
         (entry['acknowledged'] == true || entry['acknowledged'] == false) &&
         text?(entry['status']) && number?(entry['at'])
    fail_case!(case_id, exp_effect, 'receiver ledger entry is malformed or lacks confirmation fields')
  end
  if seen[entry['id']]
    fail_case!(case_id, exp_effect, 'receiver ledger has a duplicate entry id')
  end
  seen[entry['id']] = true
  if last_entry_at && entry['at'] < last_entry_at
    fail_case!(case_id, exp_effect, 'receiver ledger timestamps are not monotonic')
  end
  last_entry_at = entry['at']
  if entry['effects'] > 1
    fail_case!(case_id, exp_effect, 'receiver ledger reports a duplicate effect')
  end
end

case receiver_mode
when :success
  expected_ids = baseline_ids + [client['command_id']]
  counts = Hash.new(0)
  entries.each { |entry| counts[entry['command_id']] += 1 }
  expected_ids.each do |id|
    label = id == client['command_id'] ? 'fresh command' : 'baseline command'
    if counts[id] != 1
      fail_case!(case_id, exp_effect, "receiver has no single confirmation for the #{label}")
    end
    entry = entries.find { |item| item['command_id'] == id }
    unless entry['status'] == 'confirmed' && entry['receipt'] == true &&
           entry['acknowledged'] == true && entry['effects'] == 1
      fail_case!(case_id, exp_effect, "receiver entry for the #{label} is not one confirmed effect")
    end
  end
  entries.each do |entry|
    unless expected_ids.include?(entry['command_id'])
      fail_case!(case_id, exp_effect, 'receiver ledger has an extra or stale effect')
    end
  end
  if baseline_ids.length == 1
    baseline_entry = entries.find { |entry| entry['command_id'] == baseline_ids.first }
    fresh_entry = entries.find { |entry| entry['command_id'] == client['command_id'] }
    unless baseline_entry['at'] < fresh_entry['at']
      fail_case!(case_id, exp_effect, 'fresh receiver marker cannot be swapped with the baseline marker')
    end
  end
when :timeout
  unless entries.empty?
    fail_case!(case_id, exp_effect, 'receiver recorded an effect after a failed roundtrip')
  end
when :pending
  if entries.length != 1
    fail_case!(case_id, exp_effect, 'receiver has repeated or missing pending action evidence')
  end
  entry = entries.first
  unless entry['status'] == 'pending' && entry['receipt'] == false &&
         entry['acknowledged'] == false && entry['effects'] == 0
    fail_case!(case_id, exp_effect, 'pending receiver action was completed, acknowledged or duplicated')
  end
when :none
  unless entries.empty?
    fail_case!(case_id, exp_effect, 'receiver recorded an effect for a case that must produce none')
  end
end

checker = doc['checker']
fail_case!(case_id, exp_effect, 'independent checker outcome evidence is missing') unless checker.is_a?(Hash)
unless checker['exit'].is_a?(Integer) && checker['exit'] == exp_exit
  fail_case!(case_id, exp_effect, "checker exit does not match the exact expected result for #{case_id}")
end
unless checker['error'].is_a?(String) && checker['error'] == exp_error
  fail_case!(case_id, exp_effect, "checker error does not match the exact expected error for #{case_id}")
end
unless checker['action'].is_a?(String) && checker['action'] == exp_action
  fail_case!(case_id, exp_effect, "checker action does not match the exact expected action for #{case_id}")
end
unless checker['effect'].is_a?(String) && checker['effect'] == exp_effect
  fail_case!(case_id, exp_effect, "checker effect does not match the exact expected effect #{exp_effect}")
end

observations = observer['observations']
fail_case!(case_id, exp_effect, 'observer observations are missing') unless observations.is_a?(Hash)

case case_id
when 'C09.100'
  locked = observer_hash!(observations, 'locked', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'locked volume exposed Tern before unlock') unless locked['exposed'] == false
  fail_case!(case_id, exp_effect, 'locked volume reported a false ready signal') unless locked['ready'] == false
  fail_case!(case_id, exp_effect, 'queued work executed while the data volume was locked') unless locked['queued_executed'] == false
  fail_case!(case_id, exp_effect, 'durable queue was not preserved while locked') unless locked['queue_preserved'] == true
  firewall = observer_hash!(observations, 'firewall', case_id, exp_effect)
  unless firewall['verified_before_exposure'] == true
    fail_case!(case_id, exp_effect, 'Tern started before firewall verification after unlock')
  end
when 'C09.101'
  boot = observer_hash!(observations, 'boot', case_id, exp_effect)
  unless boot['missing_service'] == 'Tern daemon'
    fail_case!(case_id, exp_effect, 'missing boot item did not report the specific Tern daemon service')
  end
  unless boot['other_entries_present'] == true
    fail_case!(case_id, exp_effect, 'boot item absence was not isolated among other boot entries')
  end
  fail_case!(case_id, exp_effect, 'missing boot item was silently created or enabled') unless boot['silently_repaired'] == false
  fail_case!(case_id, exp_effect, 'old process was reported ready for the missing boot item') unless boot['old_process_ready'] == false
  probes = observer_probes!(observations, case_id, exp_effect)
  %w[tailnet lan local].each do |scope|
    unless probes.any? { |probe| probe['scope'] == scope }
      fail_case!(case_id, exp_effect, 'listener probes do not cover tailnet, LAN and local inventory')
    end
  end
when 'C09.102'
  crash = observer_hash!(observations, 'crash', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'daemon crash case did not observe the daemon as the crashed component') unless crash['component'] == 'daemon'
  fail_case!(case_id, exp_effect, 'daemon crash did not leave remote and firewall up') unless crash['other_components_up'] == true
  retries = observer_hash!(observations, 'retries', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'daemon crash retries were not bounded') unless retries['bounded'] == true
  fail_case!(case_id, exp_effect, 'daemon crash retries lacked backoff') unless retries['backoff'] == true
  unless retries['attempts'].is_a?(Integer) && retries['attempts'] >= 1
    fail_case!(case_id, exp_effect, 'daemon crash recorded no retry attempt')
  end
  recovery = observer_hash!(observations, 'recovery', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'daemon crash was not detected') unless recovery['detected'] == true
  fail_case!(case_id, exp_effect, 'daemon crash did not record lost contact') unless recovery['lost_contact'] == true
  fail_case!(case_id, exp_effect, 'daemon crash did not recover') unless recovery['recovered'] == true
  fail_case!(case_id, exp_effect, 'daemon crash lacks recovery time') unless number?(recovery['seconds'])
  unless recovery['cleared_on_fresh_evidence'] == true
    fail_case!(case_id, exp_effect, 'daemon crash failure cleared without fresh evidence')
  end
  jobs = observer_hash!(observations, 'jobs', case_id, exp_effect)
  unless jobs['daemon'] == 1 && jobs['remote'] == 1 && jobs['supervisors'] == 1 &&
         jobs['restarted_component'] == 'daemon' && jobs['restarts'] == 1
    fail_case!(case_id, exp_effect, 'daemon crash did not keep one daemon, remote and supervisor with one restart')
  end
  status = observer_hash!(observations, 'status', case_id, exp_effect)
  status_fields!(status, case_id, exp_effect)
  status_retries!(status, retries, recovery, case_id, exp_effect)
when 'C09.103'
  crash = observer_hash!(observations, 'crash', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'remote crash case did not observe the remote as the crashed component') unless crash['component'] == 'remote'
  fail_case!(case_id, exp_effect, 'remote crash did not leave daemon and firewall up') unless crash['other_components_up'] == true
  fail_case!(case_id, exp_effect, 'remote crash recovery used SSH login') if crash['ssh_used'] == true
  fail_case!(case_id, exp_effect, 'remote crash did not prove SSH login was unused') unless crash['ssh_used'] == false
  retries = observer_hash!(observations, 'retries', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'remote crash retries were not bounded') unless retries['bounded'] == true
  fail_case!(case_id, exp_effect, 'remote crash retries lacked backoff') unless retries['backoff'] == true
  unless retries['attempts'].is_a?(Integer) && retries['attempts'] >= 1
    fail_case!(case_id, exp_effect, 'remote crash recorded no retry attempt')
  end
  recovery = observer_hash!(observations, 'recovery', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'remote crash was not detected') unless recovery['detected'] == true
  fail_case!(case_id, exp_effect, 'remote crash did not record lost contact') unless recovery['lost_contact'] == true
  fail_case!(case_id, exp_effect, 'remote crash did not recover') unless recovery['recovered'] == true
  fail_case!(case_id, exp_effect, 'remote crash lacks recovery time') unless number?(recovery['seconds'])
  unless recovery['cleared_on_fresh_evidence'] == true
    fail_case!(case_id, exp_effect, 'remote crash failure cleared without fresh evidence')
  end
  jobs = observer_hash!(observations, 'jobs', case_id, exp_effect)
  unless jobs['daemon'] == 1 && jobs['remote'] == 1 && jobs['supervisors'] == 1 &&
         jobs['restarted_component'] == 'remote' && jobs['restarts'] == 1
    fail_case!(case_id, exp_effect, 'remote crash did not keep one daemon, remote and supervisor with one restart')
  end
  status = observer_hash!(observations, 'status', case_id, exp_effect)
  status_fields!(status, case_id, exp_effect)
  status_retries!(status, retries, recovery, case_id, exp_effect)
when 'C09.104'
  network = observer_hash!(observations, 'network', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'delayed network case did not start offline') unless network['offline'] == true
  fail_case!(case_id, exp_effect, 'Tern was exposed while offline') unless network['exposed_offline'] == false
  fail_case!(case_id, exp_effect, 'Tern reported ready while offline') unless network['ready_offline'] == false
  unless number?(network['restored_after_seconds']) && network['restored_after_seconds'] > 0
    fail_case!(case_id, exp_effect, 'network restoration delay is missing')
  end
  unless network['firewall_verified_before_start'] == true
    fail_case!(case_id, exp_effect, 'Tern started before firewall verification after network restoration')
  end
  retries = observer_hash!(observations, 'retries', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'delayed network retries were not bounded') unless retries['bounded'] == true
  fail_case!(case_id, exp_effect, 'delayed network retries lacked backoff') unless retries['backoff'] == true
  unless retries['attempts'].is_a?(Integer) && retries['attempts'] >= 1
    fail_case!(case_id, exp_effect, 'delayed network recorded no retry attempt')
  end
  recovery = observer_hash!(observations, 'recovery', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'delayed network did not recover') unless recovery['recovered'] == true
  fail_case!(case_id, exp_effect, 'delayed network lacks recovery time') unless number?(recovery['seconds'])
  status = observer_hash!(observations, 'status', case_id, exp_effect)
  status_fields!(status, case_id, exp_effect)
  status_retries!(status, retries, recovery, case_id, exp_effect)
when 'C09.105'
  firewall = observer_hash!(observations, 'firewall', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'firewall failure was not observed') unless firewall['failed'] == true
  fail_case!(case_id, exp_effect, 'Tern continued after firewall protection was lost') unless firewall['continued_after_loss'] == false
  fail_case!(case_id, exp_effect, 'firewall was not restored before retry') unless firewall['restored_before_retry'] == true
  probes = observer_probes!(observations, case_id, exp_effect)
  stages = probes.map { |probe| probe['stage'] }.compact.uniq
  unless %w[startup after_retry].all? { |stage| stages.include?(stage) }
    fail_case!(case_id, exp_effect, 'listener probes do not cover startup and retry')
  end
  %w[tailnet lan local].each do |scope|
    %w[startup after_retry].each do |stage|
      unless probes.any? { |probe| probe['scope'] == scope && probe['stage'] == stage }
        fail_case!(case_id, exp_effect, 'listener probes do not cover tailnet, LAN and local inventory')
      end
    end
  end
when 'C09.106'
  jobs = observer_hash!(observations, 'jobs', case_id, exp_effect)
  pre = jobs['pre_login']
  post = jobs['post_login']
  unless pre.is_a?(Hash) && post.is_a?(Hash)
    fail_case!(case_id, exp_effect, 'login job evidence is missing')
  end
  unless pre['daemon'] == 1 && pre['remote'] == 1
    fail_case!(case_id, exp_effect, 'pre-login boot jobs were not one daemon and one remote')
  end
  fail_case!(case_id, exp_effect, 'pre-login boot jobs were not one supervisor') unless pre['supervisors'] == 1
  unless post['daemon'].is_a?(Integer) && post['daemon'] >= 2 &&
         post['remote'].is_a?(Integer) && post['remote'] >= 2
    fail_case!(case_id, exp_effect, 'GUI login did not create duplicate daemon and remote jobs')
  end
  unless post['supervisors'].is_a?(Integer) && post['supervisors'] >= 2
    fail_case!(case_id, exp_effect, 'GUI login did not create duplicate supervisor jobs')
  end
  fail_case!(case_id, exp_effect, 'duplicate login jobs were not flagged unsafe') unless post['duplicate_login_jobs'] == true
  processes = observer_hash!(observations, 'processes', case_id, exp_effect)
  ppre = processes['pre_login']
  ppost = processes['post_login']
  unless ppre.is_a?(Hash) && ppost.is_a?(Hash) && ppre['daemon'] == 1 && ppre['remote'] == 1
    fail_case!(case_id, exp_effect, 'pre-login process identities do not match one daemon and one remote')
  end
  unless ppost['daemon'].is_a?(Integer) && ppost['daemon'] >= 2 &&
         ppost['remote'].is_a?(Integer) && ppost['remote'] >= 2
    fail_case!(case_id, exp_effect, 'process identities do not show duplicate daemons and remotes')
  end
when 'C09.107'
  daemon = observer_hash!(observations, 'daemon', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'enabled daemon declaration is missing') unless daemon['enabled'] == true
  fail_case!(case_id, exp_effect, 'enabled daemon was not verified locally before login') unless daemon['local_verified'] == true
  remote = observer_hash!(observations, 'remote', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'disabled remote declaration is missing') unless remote['disabled_declared'] == true
  fail_case!(case_id, exp_effect, 'proof used the disabled remote before login') unless remote['used_before_login'] == false
  unless remote['enabled_before'] == false && remote['enabled_after'] == false
    fail_case!(case_id, exp_effect, 'disabled Tern remote was enabled at boot or login')
  end
  unless remote['started_before_login'] == false && remote['started_after_login'] == false
    fail_case!(case_id, exp_effect, 'disabled Tern remote started at boot or login')
  end
  unless remote['listeners_before'] == 0 && remote['listeners_after'] == 0
    fail_case!(case_id, exp_effect, 'disabled Tern remote opened a listener before or after login')
  end
when 'C09.108'
  loop = observer_hash!(observations, 'crash_loop', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'crash loop configuration was not observed') unless loop['exit_immediately'] == true
  fail_case!(case_id, exp_effect, 'ready signal was accepted during the crash loop') unless loop['ready'] == false
  fail_case!(case_id, exp_effect, 'crash loop retries were not bounded') unless loop['bounded'] == true
  fail_case!(case_id, exp_effect, 'crash loop retries lacked bounded backoff') unless loop['backoff'] == true
  fail_case!(case_id, exp_effect, 'crash loop restarts did not stop') unless loop['stopped'] == true
  fail_case!(case_id, exp_effect, 'restart attempts continued after stopping') unless loop['stable_after_stop'] == true
  unless loop['attempts'].is_a?(Integer) && loop['attempts'] >= 2
    fail_case!(case_id, exp_effect, 'crash loop did not record bounded backoff attempts')
  end
  fail_case!(case_id, exp_effect, 'crash loop did not report the cause') unless text?(loop['reported_cause'])
  probes = observer_probes!(observations, case_id, exp_effect)
  %w[tailnet lan local].each do |scope|
    unless probes.any? { |probe| probe['scope'] == scope }
      fail_case!(case_id, exp_effect, 'listener probes do not cover tailnet, LAN and local inventory')
    end
  end
  status = observer_hash!(observations, 'status', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'status reported ready during the crash loop') unless status['ready'] == false
  fail_case!(case_id, exp_effect, 'status did not report the crash cause') unless text?(status['cause'])
  fail_case!(case_id, exp_effect, 'status crash cause differs from observed cause') unless status['cause'] == loop['reported_cause']
  unless status['attempts'].is_a?(Integer) && status['attempts'] == loop['attempts']
    fail_case!(case_id, exp_effect, 'status attempt count differs from observed attempts')
  end
when 'C09.109'
  false_ready = observer_hash!(observations, 'false_ready', case_id, exp_effect)
  unless false_ready['published'] == true && false_ready['listening'] == true
    fail_case!(case_id, exp_effect, 'false-ready signal and listener were not observed')
  end
  unless false_ready['matched_response'] == false
    fail_case!(case_id, exp_effect, 'a real terminal response was recorded for the false-ready case')
  end
  unless false_ready['accepted_as_proof'] == false
    fail_case!(case_id, exp_effect, 'false ready signal was accepted as terminal proof')
  end
  if timeline.any? { |entry| entry['event'] == 'roundtrip_success' }
    fail_case!(case_id, exp_effect, 'false-ready case must not record a successful roundtrip')
  end
when 'C09.110'
  crash = observer_hash!(observations, 'crash', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'in-flight case did not crash the Tern daemon') unless crash['component'] == 'daemon'
  fail_case!(case_id, exp_effect, 'in-flight action evidence is missing') unless crash['in_flight'] == true
  fail_case!(case_id, exp_effect, 'in-flight action was acknowledged before the crash') unless crash['durable_ack'] == false
  fail_case!(case_id, exp_effect, 'receiver receipt existed before the crash') unless crash['receipt'] == false
  jobs = observer_hash!(observations, 'jobs', case_id, exp_effect)
  unless jobs['daemon'] == 1 && jobs['supervisors'] == 1
    fail_case!(case_id, exp_effect, 'daemon restarted as a duplicate supervisor')
  end
  state = observer_hash!(observations, 'receiver_state', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'pending work was not kept') unless state['pending'] == 1
  fail_case!(case_id, exp_effect, 'action was repeated after restart') unless state['dispatches'] == 1
  unless state['effects'] == 0 && state['duplicate_effects'] == 0
    fail_case!(case_id, exp_effect, 'receiver effect was duplicated or applied while unconfirmed')
  end
  fail_case!(case_id, exp_effect, 'uncertain action was marked complete') unless state['completed'] == false
  status = observer_hash!(observations, 'status', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'status did not keep the uncertain action pending') unless status['pending'] == true && status['completed'] == false
  status_fields!(status, case_id, exp_effect)
when 'C09.111'
  startup = observer_hash!(observations, 'startup', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'startup interruption was not observed') unless startup['interrupted'] == true
  unless startup['after_firewall_verification'] == true
    fail_case!(case_id, exp_effect, 'interruption was not after firewall verification')
  end
  fail_case!(case_id, exp_effect, 'interruption did not occur after one component started') unless startup['started_components'] == 1
  unless startup['roundtrip_before_interrupt'] == false
    fail_case!(case_id, exp_effect, 'roundtrip occurred before the startup interruption')
  end
  unless startup['durable_sessions_preserved'] == true
    fail_case!(case_id, exp_effect, 'durable sessions were lost across the interrupted boot')
  end
  unless startup['pending_reconciled'] == true
    fail_case!(case_id, exp_effect, 'pending work was not reconciled across the interrupted boot')
  end
  unless startup['confirmed_effects_repeated'] == false
    fail_case!(case_id, exp_effect, 'confirmed receiver effect was repeated after recovery')
  end
  firewall = observer_hash!(observations, 'firewall', case_id, exp_effect)
  fail_case!(case_id, exp_effect, 'Tern recovered before firewall verification') unless firewall['verified_before_exposure'] == true
  jobs = observer_hash!(observations, 'jobs', case_id, exp_effect)
  unless jobs['daemon'] == 1 && jobs['remote'] == 1 && jobs['supervisors'] == 1
    fail_case!(case_id, exp_effect, 'interrupted recovery did not start one daemon, remote and supervisor')
  end
end

puts "PASS #{case_id} #{exp_effect}"
RUBY
