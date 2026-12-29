# shellcheck shell=bash

r68_effect() {
  case $1 in
    C09.100) printf '%s\n' authorized_tern_roundtrip_before_login_one_effect ;;
    C09.101) printf '%s\n' absent_boot_item_reported_specific_service ;;
    C09.102) printf '%s\n' daemon_crash_detected_recovered_fresh_roundtrip ;;
    C09.103) printf '%s\n' remote_crash_detected_recovered_without_ssh_fresh_roundtrip ;;
    C09.104) printf '%s\n' late_network_fail_closed_then_fresh_roundtrip ;;
    C09.105) printf '%s\n' firewall_failure_blocks_tern_exposure ;;
    C09.106) printf '%s\n' duplicate_login_jobs_flagged_unsafe ;;
    C09.107) printf '%s\n' disabled_tern_remote_stays_off_before_and_after_login ;;
    C09.108) printf '%s\n' crash_loop_stopped_and_reported_unready ;;
    C09.109) printf '%s\n' false_ready_rejected_timeout_no_effect ;;
    C09.110) printf '%s\n' uncertain_effect_stays_pending_no_duplicate ;;
    C09.111) printf '%s\n' interrupted_boot_recovered_one_supervisor_fresh_roundtrip ;;
    *) return 1 ;;
  esac
}

r68_setup() {
  ug_mktemp_dir
  mkdir -p "$UG_TMPDIR/home" "$UG_TMPDIR/base" "$UG_TMPDIR/var" || fail 'cannot make the proof driver folders'
  R68_DRIVER=$UG_REPO_ROOT/tests/proof-drivers/c09-restart-recovery.bash
}

r68_run() {
  local rc=0
  R68_OUT=$(env -i HOME="$UG_TMPDIR/home" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    TMPDIR="$UG_TMPDIR" "$R68_DRIVER" "$@" 2>&1) || rc=$?
  R68_RC=$rc
}

r68_generate() {
  /usr/bin/ruby -rjson - "$UG_TMPDIR" <<'RUBY' || fail 'cannot generate restart proof evidence'
dir = ARGV.fetch(0)
meta = {
  'C09.100' => [0, '', '', 'authorized_tern_roundtrip_before_login_one_effect'],
  'C09.101' => [76, 'boot item missing: Tern daemon',
                'restore the Tern daemon boot item and rerun the proof before login',
                'absent_boot_item_reported_specific_service'],
  'C09.102' => [0, '', '', 'daemon_crash_detected_recovered_fresh_roundtrip'],
  'C09.103' => [0, '', '', 'remote_crash_detected_recovered_without_ssh_fresh_roundtrip'],
  'C09.104' => [0, '', '', 'late_network_fail_closed_then_fresh_roundtrip'],
  'C09.105' => [77, 'firewall protection failed',
                'keep Tern unexposed and restore the firewall before retry',
                'firewall_failure_blocks_tern_exposure'],
  'C09.106' => [77, 'duplicate Tern jobs after login',
                'remove the duplicate login jobs and keep one boot supervisor',
                'duplicate_login_jobs_flagged_unsafe'],
  'C09.107' => [0, '', '', 'disabled_tern_remote_stays_off_before_and_after_login'],
  'C09.108' => [77, 'crash loop: Tern daemon restarts stopped',
                'stop restarting, inspect the crash cause and repair before retrying',
                'crash_loop_stopped_and_reported_unready'],
  'C09.109' => [124, 'terminal roundtrip timed out after false-ready signal',
                'do not mark Tern ready; fix the daemon or remote and repeat the fresh client roundtrip',
                'false_ready_rejected_timeout_no_effect'],
  'C09.110' => [76, 'in-flight effect not confirmed',
                'reconcile receiver evidence before retrying the action',
                'uncertain_effect_stays_pending_no_duplicate'],
  'C09.111' => [0, '', '', 'interrupted_boot_recovered_one_supervisor_fresh_roundtrip']
}
event_lists = {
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
probes3 = %w[tailnet lan local].map { |scope| { 'scope' => scope, 'exposed' => false } }
entry = lambda do |command_id, at|
  {
    'id' => "effect-#{command_id}", 'command_id' => command_id, 'kind' => 'terminal_marker',
    'effects' => 1, 'receipt' => true, 'acknowledged' => true, 'status' => 'confirmed', 'at' => at
  }
end
base_doc = lambda do |case_id|
  exit_code, error, action, effect = meta.fetch(case_id)
  fresh_id = "cmd-#{case_id}"
  token = "tok-#{case_id.delete('.')}-a1b2c3"
  baseline_id = "cmd-baseline-#{case_id}"
  roundtrip_ids = event_lists.fetch(case_id).count { |event| event == 'roundtrip_success' } == 2 ? [baseline_id, fresh_id] : [fresh_id]
  roundtrip_index = 0
  timeline = event_lists.fetch(case_id).each_with_index.map do |event, index|
    item = { 'at' => (index + 1).to_f, 'event' => event }
    if event == 'roundtrip_success'
      item['command_id'] = roundtrip_ids.fetch(roundtrip_index)
      roundtrip_index += 1
    elsif event == 'roundtrip_timeout'
      item['command_id'] = fresh_id
    end
    item
  end
  no_client = %w[C09.101 C09.105 C09.106 C09.107 C09.108 C09.110].include?(case_id)
  client =
    if no_client
      { 'performed' => false, 'reason' => 'case defines no fresh terminal roundtrip' }
    elsif case_id == 'C09.109'
      {
        'performed' => true, 'authorized' => true, 'transport' => 'tailnet',
        'command_id' => fresh_id, 'token' => token,
        'prior' => ['old-cmd-1', 'old-tok-1'],
        'command' => "probe #{token}", 'expected_response' => "ack #{token}",
        'response' => '', 'exit' => 124, 'timed_out' => true,
        'started_at' => 10.0, 'finished_at' => 12.0, 'timeout_seconds' => 2.0
      }
    else
      baseline = %w[C09.102 C09.103 C09.111].include?(case_id) ? [baseline_id] : []
      {
        'performed' => true, 'authorized' => true, 'transport' => 'tailnet',
        'command_id' => fresh_id, 'token' => token,
        'prior' => ['old-cmd-1', 'old-tok-1'],
        'command' => "probe #{token}", 'expected_response' => "ack #{token}",
        'response' => "ack #{token}", 'exit' => 0, 'timed_out' => false,
        'started_at' => 10.0, 'finished_at' => 10.5,
        'baseline_command_ids' => baseline
      }
    end
  entries =
    if %w[C09.100 C09.104].include?(case_id)
      [entry.call(fresh_id, 20.0)]
    elsif %w[C09.102 C09.103 C09.111].include?(case_id)
      [entry.call(baseline_id, 15.0), entry.call(fresh_id, 25.0)]
    elsif case_id == 'C09.110'
      [{
        'id' => 'pending-in-flight', 'command_id' => 'in-flight-action-1', 'kind' => 'critical_action',
        'effects' => 0, 'receipt' => false, 'acknowledged' => false, 'status' => 'pending', 'at' => 5.0
      }]
    else
      []
    end
  observations =
    case case_id
    when 'C09.100'
      {
        'locked' => { 'exposed' => false, 'ready' => false, 'queued_executed' => false, 'queue_preserved' => true },
        'firewall' => { 'verified_before_exposure' => true }
      }
    when 'C09.101'
      {
        'boot' => {
          'missing_service' => 'Tern daemon', 'other_entries_present' => true,
          'silently_repaired' => false, 'old_process_ready' => false
        },
        'probes' => probes3
      }
    when 'C09.102'
      {
        'crash' => { 'component' => 'daemon', 'other_components_up' => true },
        'retries' => { 'attempts' => 2, 'bounded' => true, 'backoff' => true },
        'recovery' => {
          'detected' => true, 'lost_contact' => true, 'recovered' => true,
          'seconds' => 4.5, 'cleared_on_fresh_evidence' => true
        },
        'jobs' => {
          'daemon' => 1, 'remote' => 1, 'supervisors' => 1,
          'restarted_component' => 'daemon', 'restarts' => 1
        },
        'status' => {
          'last_confirmed' => 'baseline roundtrip confirmed', 'attempts' => 2,
          'next_action' => 'retry the Tern daemon', 'recovery_seconds' => 4.5
        }
      }
    when 'C09.103'
      {
        'crash' => { 'component' => 'remote', 'other_components_up' => true, 'ssh_used' => false },
        'retries' => { 'attempts' => 2, 'bounded' => true, 'backoff' => true },
        'recovery' => {
          'detected' => true, 'lost_contact' => true, 'recovered' => true,
          'seconds' => 3.5, 'cleared_on_fresh_evidence' => true
        },
        'jobs' => {
          'daemon' => 1, 'remote' => 1, 'supervisors' => 1,
          'restarted_component' => 'remote', 'restarts' => 1
        },
        'status' => {
          'last_confirmed' => 'baseline roundtrip confirmed', 'attempts' => 2,
          'next_action' => 'retry the Tern remote', 'recovery_seconds' => 3.5
        }
      }
    when 'C09.104'
      {
        'network' => {
          'offline' => true, 'exposed_offline' => false, 'ready_offline' => false,
          'restored_after_seconds' => 3.0, 'firewall_verified_before_start' => true
        },
        'retries' => { 'attempts' => 2, 'bounded' => true, 'backoff' => true },
        'recovery' => { 'recovered' => true, 'seconds' => 3.0 },
        'status' => {
          'last_confirmed' => 'previous roundtrip confirmed', 'attempts' => 2,
          'next_action' => 'retry after the network returns', 'recovery_seconds' => 3.0
        }
      }
    when 'C09.105'
      {
        'firewall' => { 'failed' => true, 'restored_before_retry' => true, 'continued_after_loss' => false },
        'probes' => %w[startup after_retry].product(%w[tailnet lan local]).map do |stage, scope|
          { 'stage' => stage, 'scope' => scope, 'exposed' => false }
        end
      }
    when 'C09.106'
      {
        'jobs' => {
          'pre_login' => { 'daemon' => 1, 'remote' => 1, 'supervisors' => 1 },
          'post_login' => { 'daemon' => 2, 'remote' => 2, 'supervisors' => 2, 'duplicate_login_jobs' => true }
        },
        'processes' => {
          'pre_login' => { 'daemon' => 1, 'remote' => 1 },
          'post_login' => { 'daemon' => 2, 'remote' => 2 }
        }
      }
    when 'C09.107'
      {
        'daemon' => { 'enabled' => true, 'local_verified' => true },
        'remote' => {
          'disabled_declared' => true, 'enabled_before' => false, 'enabled_after' => false,
          'started_before_login' => false, 'started_after_login' => false,
          'listeners_before' => 0, 'listeners_after' => 0, 'used_before_login' => false
        }
      }
    when 'C09.108'
      {
        'crash_loop' => {
          'exit_immediately' => true, 'ready' => false, 'bounded' => true, 'backoff' => true,
          'stopped' => true, 'attempts' => 3, 'reported_cause' => 'synthetic immediate exit',
          'stable_after_stop' => true
        },
        'probes' => probes3,
        'status' => { 'ready' => false, 'cause' => 'synthetic immediate exit', 'attempts' => 3 }
      }
    when 'C09.109'
      {
        'false_ready' => {
          'published' => true, 'listening' => true,
          'matched_response' => false, 'accepted_as_proof' => false
        }
      }
    when 'C09.110'
      {
        'crash' => {
          'component' => 'daemon', 'in_flight' => true,
          'durable_ack' => false, 'receipt' => false
        },
        'jobs' => { 'daemon' => 1, 'supervisors' => 1 },
        'receiver_state' => {
          'pending' => 1, 'dispatches' => 1,
          'effects' => 0, 'duplicate_effects' => 0, 'completed' => false
        },
        'status' => {
          'pending' => true, 'completed' => false,
          'last_confirmed' => 'previous action confirmed', 'attempts' => 1,
          'next_action' => 'reconcile receiver evidence before retrying the action',
          'recovery_seconds' => 0.0
        }
      }
    when 'C09.111'
      {
        'startup' => {
          'interrupted' => true, 'after_firewall_verification' => true, 'started_components' => 1,
          'roundtrip_before_interrupt' => false, 'durable_sessions_preserved' => true,
          'pending_reconciled' => true, 'confirmed_effects_repeated' => false
        },
        'firewall' => { 'verified_before_exposure' => true },
        'jobs' => { 'daemon' => 1, 'remote' => 1, 'supervisors' => 1 }
      }
    end
  {
    'format' => 1, 'protocol' => 'ug-restart-proof', 'case' => case_id,
    'fixture' => { 'host' => 'synthetic-tern-host', 'clock' => 'host-clock-1',
                   'synthetic' => true, 'isolated' => true },
    'observer' => {
      'id' => 'observer-1', 'host' => 'observer-host', 'clock' => 'observer-clock-1',
      'timeline' => timeline, 'observations' => observations
    },
    'client' => { 'id' => 'client-1', 'host' => 'client-host', 'clock' => 'client-clock-1' }.merge(client),
    'receiver' => {
      'id' => 'receiver-1', 'host' => 'receiver-host', 'clock' => 'receiver-clock-1',
      'entries' => entries
    },
    'session' => {
      'gui_login_before_prelogin_check' => false,
      'ssh_login_before_prelogin_check' => false
    },
    'checker' => { 'exit' => exit_code, 'error' => error, 'action' => action, 'effect' => effect }
  }
end

bases = {}
meta.each_key do |case_id|
  doc = base_doc.call(case_id)
  bases[case_id] = doc
  File.write(File.join(dir, 'base', "#{case_id}.json"), JSON.generate(doc))
end
mutations = {}
mut = lambda { |key, &block| mutations[key] = block }
obs = lambda { |doc| doc['observer']['observations'] }
tl = lambda { |doc| doc['observer']['timeline'] }

mut.call('C09.100:process_basis') { |d| d['proof_basis'] = 'process_id' }
mut.call('C09.100:self_attested') { |d| d['self_attested'] = true }
mut.call('C09.100:prior_command') { |d| d['client']['prior'] << d['client']['command_id'] }
mut.call('C09.100:prior_token') { |d| d['client']['prior'] << d['client']['token'] }
mut.call('C09.100:short_token') { |d| d['client']['token'] = 'abc' }
mut.call('C09.100:unbound_token') { |d| d['client']['token'] = 'tok-unbound-abc123' }
mut.call('C09.100:wrong_response') { |d| d['client']['response'] = 'ack wrong' }
mut.call('C09.100:no_client') { |d| d.delete('client') }
mut.call('C09.100:non_synthetic') { |d| d['fixture']['synthetic'] = false }
mut.call('C09.100:observer_inside') { |d| d['observer']['host'] = d['fixture']['host'] }
mut.call('C09.100:shared_clock') { |d| d['observer']['clock'] = d['client']['clock'] }
mut.call('C09.100:bad_protocol') { |d| d['protocol'] = 'other' }
mut.call('C09.100:no_receiver') { |d| d.delete('receiver') }
mut.call('C09.100:gui_before') { |d| d['session']['gui_login_before_prelogin_check'] = true }
mut.call('C09.100:ssh_before') { |d| d['session']['ssh_login_before_prelogin_check'] = true }
mut.call('C09.100:gui_unknown') { |d| d['session']['gui_login_before_prelogin_check'] = 'no' }
mut.call('C09.100:gui_login_early') do |d|
  list = tl.call(d)
  index = list.index { |item| item['event'] == 'roundtrip_success' }
  list.insert(index, { 'at' => list[index]['at'] - 0.5, 'event' => 'gui_login' })
end
mut.call('C09.100:ssh_login_event') { |d| tl.call(d).insert(1, { 'at' => 1.5, 'event' => 'ssh_login' }) }
mut.call('C09.100:gui_after_ok') do |d|
  list = tl.call(d)
  list << { 'at' => list.last['at'] + 1.0, 'event' => 'gui_login' }
end
mut.call('C09.101:roundtrip_event') do |d|
  list = tl.call(d)
  list << { 'at' => list.last['at'] + 1.0, 'event' => 'roundtrip_success', 'command_id' => 'unexpected' }
end
mut.call('C09.103:ssh_used') { |d| obs.call(d)['crash']['ssh_used'] = true }
mut.call('C09.100:non_monotonic') { |d| tl.call(d)[2]['at'] = 0.5 }
mut.call('C09.100:missing_event') do |d|
  list = tl.call(d)
  list.delete_at(list.index { |item| item['event'] == 'first_ready' })
end
mut.call('C09.100:reordered') do |d|
  list = tl.call(d)
  a = list.find { |item| item['event'] == 'locked_check' }
  b = list.find { |item| item['event'] == 'unlock' }
  a['event'], b['event'] = b['event'], a['event']
end
mut.call('C09.100:empty_timeline') { |d| d['observer']['timeline'] = [] }
mut.call('C09.102:missing_baseline_event') do |d|
  list = tl.call(d)
  list.delete_at(list.index { |item| item['event'] == 'roundtrip_success' })
end
mut.call('C09.111:missing_interrupted') do |d|
  list = tl.call(d)
  list.delete_at(list.index { |item| item['event'] == 'interrupted' })
end

meta.each_key { |case_id| mut.call("#{case_id}:wrong_effect") { |d| d['checker']['effect'] = 'wrong_effect' } }
mut.call('C09.101:wrong_error') { |d| d['checker']['error'] = 'wrong error' }
mut.call('C09.105:wrong_action') { |d| d['checker']['action'] = 'wrong action' }
mut.call('C09.109:wrong_exit') { |d| d['checker']['exit'] = 1 }
mut.call('C09.100:no_checker') { |d| d.delete('checker') }
mut.call('C09.100:missing_outcome_error') { |d| d['checker'].delete('error') }
mut.call('C09.100:missing_outcome_action') { |d| d['checker'].delete('action') }

mut.call('C09.100:duplicate_entry') do |d|
  list = d['receiver']['entries']
  copy = list.first.dup
  copy['id'] = 'effect-duplicate'
  copy['at'] = 21.0
  list << copy
end
mut.call('C09.100:effects_two') { |d| d['receiver']['entries'][0]['effects'] = 2 }
mut.call('C09.100:unconfirmed') { |d| d['receiver']['entries'][0]['receipt'] = false }
mut.call('C09.100:extra_stale') do |d|
  d['receiver']['entries'] << {
    'id' => 'effect-stale', 'command_id' => 'cmd-stale', 'kind' => 'terminal_marker',
    'effects' => 1, 'receipt' => true, 'acknowledged' => true, 'status' => 'confirmed', 'at' => 21.0
  }
end
mut.call('C09.109:effect_after_timeout') do |d|
  d['receiver']['entries'] << {
    'id' => 'effect-unexpected', 'command_id' => d['client']['command_id'], 'kind' => 'terminal_marker',
    'effects' => 1, 'receipt' => true, 'acknowledged' => true, 'status' => 'confirmed', 'at' => 20.0
  }
end
mut.call('C09.110:pending_completed') { |d| d['receiver']['entries'][0]['effects'] = 1 }
mut.call('C09.110:pending_repeated') do |d|
  list = d['receiver']['entries']
  copy = list.first.dup
  copy['id'] = 'pending-duplicate'
  copy['at'] = 6.0
  list << copy
end
mut.call('C09.102:baseline_missing') do |d|
  list = d['receiver']['entries']
  list.delete_at(list.index { |item| item['command_id'] == d['client']['baseline_command_ids'].first })
end
mut.call('C09.102:baseline_duplicate') do |d|
  list = d['receiver']['entries']
  copy = list.find { |item| item['command_id'] == d['client']['baseline_command_ids'].first }.dup
  copy['id'] = 'effect-baseline-duplicate'
  copy['at'] = 26.0
  list << copy
end
mut.call('C09.102:baseline_fresh_swap') do |d|
  list = d['receiver']['entries']
  b = list.find { |item| item['command_id'] == d['client']['baseline_command_ids'].first }
  f = list.find { |item| item['command_id'] == d['client']['command_id'] }
  b['command_id'], f['command_id'] = f['command_id'], b['command_id']
end
mut.call('C09.102:timeline_swap') do |d|
  list = tl.call(d).select { |item| item['event'] == 'roundtrip_success' }
  list[0]['command_id'], list[1]['command_id'] = list[1]['command_id'], list[0]['command_id']
end

mut.call('C09.100:exposed') { |d| obs.call(d)['locked']['exposed'] = true }
mut.call('C09.100:queue_lost') { |d| obs.call(d)['locked']['queue_preserved'] = false }
mut.call('C09.100:firewall_after') { |d| obs.call(d)['firewall']['verified_before_exposure'] = false }
mut.call('C09.101:wrong_service') { |d| obs.call(d)['boot']['missing_service'] = 'Tern remote' }
mut.call('C09.101:silent_repair') { |d| obs.call(d)['boot']['silently_repaired'] = true }
mut.call('C09.105:continued_after_loss') { |d| obs.call(d)['firewall']['continued_after_loss'] = true }
mut.call('C09.105:probe_exposed') { |d| obs.call(d)['probes'][0]['exposed'] = true }
mut.call('C09.106:duplicate_not_flagged') { |d| obs.call(d)['jobs']['post_login']['duplicate_login_jobs'] = false }
mut.call('C09.106:process_missing') { |d| obs.call(d)['processes']['post_login']['remote'] = 1 }
mut.call('C09.107:disabled_used') { |d| obs.call(d)['remote']['used_before_login'] = true }
mut.call('C09.107:remote_enabled_after') { |d| obs.call(d)['remote']['enabled_after'] = true }
mut.call('C09.107:missing_remote_flag') { |d| obs.call(d)['remote'].delete('enabled_before') }
mut.call('C09.107:listener_after') { |d| obs.call(d)['remote']['listeners_after'] = 1 }
mut.call('C09.108:ready') { |d| obs.call(d)['crash_loop']['ready'] = true }
mut.call('C09.108:bounded') { |d| obs.call(d)['crash_loop']['bounded'] = false }
mut.call('C09.108:stopped') { |d| obs.call(d)['crash_loop']['stopped'] = false }
mut.call('C09.108:status_mismatch') { |d| obs.call(d)['status']['attempts'] = 4 }
mut.call('C09.109:matched_response') { |d| obs.call(d)['false_ready']['matched_response'] = true }
mut.call('C09.109:missing_matched_response') { |d| obs.call(d)['false_ready'].delete('matched_response') }
mut.call('C09.109:accepted_proof') { |d| obs.call(d)['false_ready']['accepted_as_proof'] = true }
mut.call('C09.109:roundtrip_success_event') do |d|
  list = tl.call(d)
  list << { 'at' => list.last['at'] + 1.0, 'event' => 'roundtrip_success', 'command_id' => d['client']['command_id'] }
end
mut.call('C09.110:ack_before_crash') { |d| obs.call(d)['crash']['durable_ack'] = true }
mut.call('C09.110:duplicate_supervisor') { |d| obs.call(d)['jobs']['daemon'] = 2 }
mut.call('C09.110:pending_lost') { |d| obs.call(d)['receiver_state']['pending'] = 2 }
mut.call('C09.110:effect_applied') { |d| obs.call(d)['receiver_state']['effects'] = 1 }
mut.call('C09.110:status_not_pending') { |d| obs.call(d)['status']['pending'] = false }

mut.call('C09.102:wrong_component') { |d| obs.call(d)['crash']['component'] = 'remote' }
mut.call('C09.102:not_cleared_on_fresh') { |d| obs.call(d)['recovery']['cleared_on_fresh_evidence'] = false }
mut.call('C09.103:wrong_component') { |d| obs.call(d)['crash']['component'] = 'daemon' }
mut.call('C09.103:status_recovery_time') { |d| obs.call(d)['status']['recovery_seconds'] = -1 }
mut.call('C09.104:exposed_offline') { |d| obs.call(d)['network']['exposed_offline'] = true }
mut.call('C09.104:firewall_before') { |d| obs.call(d)['network']['firewall_verified_before_start'] = false }
mut.call('C09.111:interrupted_false') { |d| obs.call(d)['startup']['interrupted'] = false }
mut.call('C09.111:duplicate_supervisor') { |d| obs.call(d)['jobs']['supervisors'] = 2 }
mut.call('C09.111:effect_repeated') { |d| obs.call(d)['startup']['confirmed_effects_repeated'] = true }

mutations.each do |key, block|
  case_id, name = key.split(':', 2)
  doc = JSON.parse(JSON.generate(bases.fetch(case_id)))
  block.call(doc)
  File.write(File.join(dir, 'var', "#{case_id}__#{name}.json"), JSON.generate(doc))
end
RUBY
}

r68_ok_case() {
  local case_id=$1 effect
  effect=$(r68_effect "$case_id")
  r68_run --case "$case_id" --evidence "$UG_TMPDIR/base/$case_id.json"
  assert_eq 0 "$R68_RC" "valid $case_id evidence passes: $R68_OUT"
  assert_eq "PASS $case_id $effect" "$R68_OUT" "$case_id reports its exact effect"
}

r68_bad_var() {
  local case_id=$1 name=$2 needle=$3
  r68_run --case "$case_id" --evidence "$UG_TMPDIR/var/${case_id}__${name}.json"
  assert_eq 1 "$R68_RC" "invalid $case_id:$name evidence fails: $R68_OUT"
  assert_contains "FAIL $case_id " "$R68_OUT" 'failure names the case'
  assert_contains "$needle" "$R68_OUT" "failure explains: $needle"
}

r68_pass_var() {
  local case_id=$1 name=$2 effect
  effect=$(r68_effect "$case_id")
  r68_run --case "$case_id" --evidence "$UG_TMPDIR/var/${case_id}__${name}.json"
  assert_eq 0 "$R68_RC" "variant $case_id:$name passes: $R68_OUT"
  assert_eq "PASS $case_id $effect" "$R68_OUT" "$case_id keeps its exact expected effect"
}

t_68_1() {
  r68_setup
  r68_run --case C09.100 --check
  assert_eq 77 "$R68_RC" "driver precondition check skips safely: $R68_OUT"
  assert_contains 'skip C09.100 authorized_tern_roundtrip_before_login_one_effect:' "$R68_OUT" \
    'precondition skip names the case and effect'
  r68_run
  assert_eq 64 "$R68_RC" 'driver rejects no arguments'
  r68_run --case C09.999 --evidence "$UG_TMPDIR/base/C09.100.json"
  assert_eq 64 "$R68_RC" 'driver rejects an unknown case'
  r68_run --case C09.100 --check --evidence "$UG_TMPDIR/base/C09.100.json"
  assert_eq 64 "$R68_RC" 'driver rejects --check with evidence'
  r68_run --case C09.100 --evidence
  assert_eq 64 "$R68_RC" 'driver rejects a missing evidence path'
}

t_68_2() {
  local case_id copy
  r68_setup
  r68_generate
  copy=$UG_TMPDIR/base.copy
  cp "$UG_TMPDIR/base/C09.100.json" "$copy" || fail 'cannot copy the evidence fixture'
  for case_id in C09.100 C09.101 C09.102 C09.103 C09.104 C09.105 C09.106 C09.107 C09.108 C09.109 C09.110 C09.111; do
    r68_ok_case "$case_id"
  done
  cmp -s "$UG_TMPDIR/base/C09.100.json" "$copy" || fail 'the driver changed the evidence file'
  r68_run --case C09.102 --evidence "$UG_TMPDIR/base/C09.100.json"
  assert_eq 1 "$R68_RC" 'evidence for another case is rejected'
  assert_contains 'evidence does not belong to requested case C09.102' "$R68_OUT" 'case mismatch is named'
}

t_68_3() {
  r68_setup
  r68_generate
  r68_ok_case C09.100
  r68_bad_var C09.100 process_basis 'proof basis process_id is not accepted'
  r68_bad_var C09.100 self_attested 'self-attestation is not accepted as proof'
  r68_bad_var C09.100 prior_command 'reused from a prior session'
  r68_bad_var C09.100 prior_token 'reused from a prior session'
  r68_bad_var C09.100 short_token 'client challenge token is malformed'
  r68_bad_var C09.100 unbound_token 'client command and expected response do not bind the fresh challenge token'
  r68_bad_var C09.100 wrong_response 'fresh client response does not match the exact expected response'
  r68_bad_var C09.100 no_client 'client source record needs independent id, host and clock'
}

t_68_4() {
  local bad=$UG_TMPDIR/bad.json
  r68_setup
  r68_generate
  r68_ok_case C09.100
  r68_bad_var C09.100 non_synthetic 'isolated synthetic fixture'
  r68_bad_var C09.100 observer_inside 'observer is not outside the synthetic fixture host'
  r68_bad_var C09.100 shared_clock 'observer, client and receiver do not use independent clocks'
  r68_bad_var C09.100 bad_protocol 'evidence does not use the neutral ug-restart-proof format 1 protocol'
  r68_bad_var C09.100 no_receiver 'receiver source record needs independent id, host and clock'
  printf '{bad\n' >"$bad" || fail 'cannot write malformed evidence'
  r68_run --case C09.100 --evidence "$bad"
  assert_eq 1 "$R68_RC" 'malformed evidence JSON is rejected'
  assert_contains 'evidence is not readable JSON' "$R68_OUT" 'malformed JSON refusal names JSON'
}

t_68_5() {
  r68_setup
  r68_generate
  r68_ok_case C09.100
  r68_bad_var C09.100 gui_before 'unproven: GUI login had already occurred before the pre-login proof'
  r68_bad_var C09.100 ssh_before 'unproven: SSH login had already occurred before the pre-login proof'
  r68_bad_var C09.100 gui_unknown 'unproven: GUI login state is unknown'
  r68_bad_var C09.100 gui_login_early 'unproven: GUI login occurred before the pre-login proof'
  r68_bad_var C09.100 ssh_login_event 'unproven: SSH login occurred in the observer timeline'
  r68_pass_var C09.100 gui_after_ok
}

t_68_6() {
  r68_setup
  r68_generate
  r68_ok_case C09.100
  r68_bad_var C09.100 non_monotonic 'observer timeline is not monotonic'
  r68_bad_var C09.100 missing_event 'observer timeline is missing or misorders required event first_ready'
  r68_bad_var C09.100 reordered 'observer timeline is missing or misorders required event unlock'
  r68_bad_var C09.100 empty_timeline 'observer timeline is missing'
  r68_bad_var C09.102 missing_baseline_event 'observer timeline is missing or misorders required event crash'
  r68_bad_var C09.111 missing_interrupted 'observer timeline is missing or misorders required event interrupted'
  r68_bad_var C09.101 roundtrip_event 'case without a fresh terminal roundtrip must not record a roundtrip_success event'
}

t_68_7() {
  local case_id
  r68_setup
  r68_generate
  r68_ok_case C09.100
  for case_id in C09.100 C09.101 C09.102 C09.103 C09.104 C09.105 C09.106 C09.107 C09.108 C09.109 C09.110 C09.111; do
    r68_bad_var "$case_id" wrong_effect 'checker effect does not match the exact expected effect'
  done
  r68_bad_var C09.101 wrong_error 'checker error does not match the exact expected error'
  r68_bad_var C09.105 wrong_action 'checker action does not match the exact expected action'
  r68_bad_var C09.109 wrong_exit 'checker exit does not match the exact expected result'
  r68_bad_var C09.100 no_checker 'independent checker outcome evidence is missing'
  r68_bad_var C09.100 missing_outcome_error 'checker error does not match the exact expected error'
  r68_bad_var C09.100 missing_outcome_action 'checker action does not match the exact expected action'
}

t_68_8() {
  r68_setup
  r68_generate
  r68_ok_case C09.100
  r68_bad_var C09.100 duplicate_entry 'receiver has no single confirmation for the fresh command'
  r68_bad_var C09.100 effects_two 'receiver ledger reports a duplicate effect'
  r68_bad_var C09.100 unconfirmed 'receiver entry for the fresh command is not one confirmed effect'
  r68_bad_var C09.100 extra_stale 'receiver ledger has an extra or stale effect'
  r68_bad_var C09.109 effect_after_timeout 'receiver recorded an effect after a failed roundtrip'
  r68_bad_var C09.110 pending_completed 'pending receiver action was completed, acknowledged or duplicated'
  r68_bad_var C09.110 pending_repeated 'receiver has repeated or missing pending action evidence'
  r68_bad_var C09.102 baseline_missing 'receiver has no single confirmation for the baseline command'
  r68_bad_var C09.102 baseline_duplicate 'receiver has no single confirmation for the baseline command'
  r68_bad_var C09.102 baseline_fresh_swap 'fresh receiver marker cannot be swapped with the baseline marker'
}

t_68_9() {
  r68_setup
  r68_generate
  r68_ok_case C09.100
  r68_bad_var C09.100 exposed 'locked volume exposed Tern before unlock'
  r68_bad_var C09.100 queue_lost 'durable queue was not preserved while locked'
  r68_bad_var C09.100 firewall_after 'Tern started before firewall verification after unlock'
  r68_bad_var C09.101 wrong_service 'missing boot item did not report the specific Tern daemon service'
  r68_bad_var C09.101 silent_repair 'missing boot item was silently created or enabled'
  r68_bad_var C09.105 continued_after_loss 'Tern continued after firewall protection was lost'
  r68_bad_var C09.105 probe_exposed 'Tern listener was exposed when the case requires no exposure'
  r68_bad_var C09.106 duplicate_not_flagged 'duplicate login jobs were not flagged unsafe'
  r68_bad_var C09.106 process_missing 'process identities do not show duplicate daemons and remotes'
  r68_bad_var C09.107 disabled_used 'proof used the disabled remote before login'
  r68_bad_var C09.107 remote_enabled_after 'disabled Tern remote was enabled at boot or login'
  r68_bad_var C09.107 missing_remote_flag 'disabled Tern remote was enabled at boot or login'
  r68_bad_var C09.107 listener_after 'disabled Tern remote opened a listener before or after login'
  r68_bad_var C09.108 ready 'ready signal was accepted during the crash loop'
  r68_bad_var C09.108 bounded 'crash loop retries were not bounded'
  r68_bad_var C09.108 stopped 'crash loop restarts did not stop'
  r68_bad_var C09.108 status_mismatch 'status attempt count differs from observed attempts'
  r68_bad_var C09.109 matched_response 'a real terminal response was recorded for the false-ready case'
  r68_bad_var C09.109 missing_matched_response 'a real terminal response was recorded for the false-ready case'
  r68_bad_var C09.109 accepted_proof 'false ready signal was accepted as terminal proof'
  r68_bad_var C09.109 roundtrip_success_event 'false-ready case must not record a successful roundtrip'
  r68_bad_var C09.110 ack_before_crash 'in-flight action was acknowledged before the crash'
  r68_bad_var C09.110 duplicate_supervisor 'daemon restarted as a duplicate supervisor'
  r68_bad_var C09.110 pending_lost 'pending work was not kept'
  r68_bad_var C09.110 effect_applied 'receiver effect was duplicated or applied while unconfirmed'
  r68_bad_var C09.110 status_not_pending 'status did not keep the uncertain action pending'
}

t_68_10() {
  r68_setup
  r68_generate
  r68_ok_case C09.102
  r68_bad_var C09.102 wrong_component 'daemon crash case did not observe the daemon as the crashed component'
  r68_bad_var C09.102 not_cleared_on_fresh 'daemon crash failure cleared without fresh evidence'
  r68_bad_var C09.102 timeline_swap 'baseline and fresh roundtrip timeline events cannot be swapped'
  r68_bad_var C09.103 wrong_component 'remote crash case did not observe the remote as the crashed component'
  r68_bad_var C09.103 ssh_used 'remote crash recovery used SSH login'
  r68_bad_var C09.103 status_recovery_time 'status does not report the recovery time'
  r68_bad_var C09.104 exposed_offline 'Tern was exposed while offline'
  r68_bad_var C09.104 firewall_before 'Tern started before firewall verification after network restoration'
  r68_bad_var C09.111 interrupted_false 'startup interruption was not observed'
  r68_bad_var C09.111 duplicate_supervisor 'interrupted recovery did not start one daemon, remote and supervisor'
  r68_bad_var C09.111 effect_repeated 'confirmed receiver effect was repeated after recovery'
}
