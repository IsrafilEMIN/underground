# shellcheck shell=bash
pd_move_id() {
  printf '%s-%s\n' "$1" "$PS_PROOF_TOKEN"
}

pd_move() {
  ps_switch_capture --old "user/$PS_OWNER_UID/local.proof-services.old" --old-plist "$PS_OLD_PLIST" \
    --resource "$PS_PROOF_RES" --receipt "$PS_PROOF_REC" --move-id "$2" --wait "$3" on "$1"
}

pd_receipts() {
  "$PS_RUBY" -rjson -e '
    path, service, move, count = ARGV
    lines = File.readlines(path)
    expected = {"service" => service, "move_id" => move}
    abort "unexpected receipts for #{move}" unless lines.size == Integer(count) &&
      lines.all? { |line| line.end_with?("\n") && JSON.parse(line) == expected }
  ' "$PS_PROOF_REC" "$1" "$2" "${3:-1}"
}

pd_refused() {
  ps_expect_eq "$2" "$PS_SWITCH_RC" "switch $1: $PS_SWITCH_OUT"
  ps_expect_eq "$3" "$(ps_json_scalar "$PS_WORK/switch.json" id)" 'switch error'
  if [[ -n ${4:-} ]]; then
    ps_expect_contains "$4" "$(ps_json_scalar "$PS_WORK/switch.json" text)" 'switch reason'
  fi
  pd_stopped "$1"
}

pd_restored() {
  ps_expect_contains 'old service was restored' "$(ps_json_scalar "$PS_WORK/switch.json" do)" 'rollback action'
  ps_old_job_locked || ps_die 'old job not loaded after rollback'
  ps_wait_owner_marker old "$((PD_OLD_BEFORE + 1))" 5 || ps_die 'old job did not restart'
}

pd_prepare_move() {
  local deadline
  ps_prepare_old_job
  # Let the initial dummy job exit before writing the next move file.
  deadline=$((SECONDS + 10))
  while /bin/launchctl print "user/$PS_OWNER_UID/local.proof-services.old" 2>/dev/null |
    /usr/bin/grep -Eq '^[[:space:]]*(state = running|pid = [1-9])'; do
    (( SECONDS < deadline )) || ps_die 'old job did not complete its initial run'
    sleep 0.1
  done
  PD_OLD_BEFORE=$(ps_owner_marker_count old)
  ps_prepare_handover_proof "$1" "$2"
}

pd_accept() {
  local service=$1 move marker=$3 before plist
  move=$(pd_move_id "$2")
  before=$(ps_owner_marker_count "$marker")
  pd_prepare_move "$service" "$move"
  pd_move "$service" "$move" "$4"
  ps_expect_eq 0 "$PS_SWITCH_RC" "on $service: $PS_SWITCH_OUT"
  ps_expect_eq on "$(ps_json_scalar "$PS_WORK/switch.json" state)" 'switch state'
  ps_expect_eq "$service" "$(ps_owner_enabled_list)" 'enabled service'
  ps_wait_owner_marker "$marker" "$((before + 1))" 5 || ps_die "missing fresh $marker marker"
  plist=$(ps_owner_plist "$service")
  [[ -f $plist && ! -L $plist ]] && ps_owner_loaded "$service" || ps_die "$service not installed and loaded"
  pd_receipts "$service" "$move"
  pd_off "$service"
  pd_stopped "$service"
  ps_stop_old_job
}

pd_case_scheduled_fresh_result_accepted() {
  pd_accept ptick c09-18 ptick 20
}

pd_case_always_fresh_result_accepted() {
  # Keep the fixture's restart behavior; only its first start emits a receipt.
  "$PS_RUBY" -e '
    file = ARGV.fetch(0)
    script = File.read(file)
    abort "missing first start" unless script.sub!("  sleep 2\n", STDIN.read + "  sleep 2\n")
    File.write(file, script)
  ' "$PS_CHECKOUT/proof-services/always.sh" <<'SH'
  base=${out%/*}
  read -r service move <"$base/proof-services-move.marker"
  printf '{"service":"%s","move_id":"%s"}\n' "$service" "$move" >>"$base/proof-services-receipt.marker"
SH
  pd_deliver
  pd_accept palways c09-19 always 15
}

pd_timeout() {
  local service=$1 move wait=$3 before=0
  move=$(pd_move_id "$2")
  if [[ $service == ptick ]]; then
    printf '#!/bin/sh\nexit 0\n' >"$PS_CHECKOUT/proof-services/tick.sh"
  else
    # Do not let the fixture's deliberate first exit obscure a live non-receiver.
    cat >"$PS_CHECKOUT/proof-services/always.sh" <<'SH'
#!/bin/sh
set -eu
printf 'start %s\n' "$$" >> "$HOME/.local/state/underground/services/proof-services-always.marker"
exec sleep 60
SH
  fi
  pd_deliver
  pd_prepare_move "$service" "$move"
  if [[ $service == palways ]]; then before=$(ps_owner_marker_count always); fi
  pd_move "$service" "$move" "$wait"
  pd_refused "$service" 124 switch-timeout
  if [[ $service == palways ]]; then
    ps_wait_owner_marker always "$((before + 1))" 5 || ps_die 'palways never started'
  else
    ps_expect_eq 0 "$(ps_owner_state_field "${PS_PROOF_REC%/*}/ptick.json" last_exit)" 'tick exit'
  fi
  pd_restored
  pd_receipts "$service" "$move"
  ps_stop_old_job
}

pd_case_exit_zero_without_result_rejected() { pd_timeout ptick c09-20 6; }
pd_case_alive_without_result_rejected() { pd_timeout palways c09-21 5; }
pd_case_failed_result_rolled_back_old_verified() { pd_timeout ptick c10-14 6; }
pd_case_alive_no_result_rolled_back_old_verified() { pd_timeout palways c10-15 5; }

pd_case_stale_marker_rejected() {
  local move
  move=$(pd_move_id c09-22)
  pd_prepare_move ptick "$move"
  printf '{"service":"ptick","move_id":"%s"}\n' "$move" >"$PS_PROOF_REC"
  printf '%s' "$move" >"${PS_PROOF_REC%/*}/proof-services-seen-ptick.marker"
  pd_receipts ptick "$move"
  pd_move ptick "$move" 5
  pd_refused ptick 124 switch-timeout
  ps_wait_owner_marker ptick 1 1 || ps_die 'replacement never ran'
  pd_restored
  # The first line predates the move. Rollback requires a fresh line from old.
  pd_receipts ptick "$move" 2
  ps_stop_old_job
}

pd_bad_receipt() {
  local mode=$1 move reason=$3 file=$PS_CHECKOUT/proof-services/tick.sh
  move=$(pd_move_id "$2")
  # A rolled-back move leaves ptick pending; the next case must start from clean fixture state.
  /bin/rm -f -- "$PS_OWNER_HOME/.local/state/underground/services/ptick.json" ||
    ps_die 'cannot reset the ptick fixture state' 1
  printf '#!/bin/sh\nset -eu\nmode=%s\n' "$mode" >"$file"
  cat >>"$file" <<'SH'
base=$HOME/.local/state/underground/services
[ -f "$base/proof-services-move.marker" ] || exit 0
read -r service move <"$base/proof-services-move.marker"
rec=$base/proof-services-receipt.marker
case $mode in
  duplicate) set -- "$service" "$move" "$service" "$move" ;;
  wrong_move) [ ! -s "$rec" ] || exit 0; set -- "$service" other ;;
  wrong_service) [ ! -s "$rec" ] || exit 0; set -- other "$move" ;;
esac
printf '{"service":"%s","move_id":"%s"}\n' "$@" >>"$rec"
SH
  pd_deliver
  pd_prepare_move ptick "$move"
  pd_move ptick "$move" 5
  pd_refused ptick 1 switch-receipt "$reason"
  pd_restored
  ps_stop_old_job
}

pd_case_duplicate_receipt_rejected() { pd_bad_receipt duplicate c09-23 duplicate; }
pd_case_mismatched_receipt_rejected() {
  pd_bad_receipt wrong_move c09-24-a mismatched
  pd_bad_receipt wrong_service c09-24-b mismatched
}

# Use a separate session so launchd's process-group cleanup cannot free the lock.
pd_write_holder() {
  cat >"$1" <<'RUBY'
#!/usr/bin/ruby
base = File.join(Dir.home, '.local/state/underground/services')
if File.basename($0) == 'proof-services-old.marker.rb'
  File.open(File.join(base, 'proof-services-old.marker'), 'a') { |f| f.puts('old') }
end
res = File.join(base, 'proof-services-resource.marker')
pidfile = File.join(base, 'proof-services-holder.marker')
token = "proof-services-holder-#{File.stat(res).ino}"
child = fork do
  Process.setsid
  STDIN.reopen('/dev/null')
  STDOUT.reopen('/dev/null', 'w')
  STDERR.reopen('/dev/null', 'w')
  code = 'f = File.open(ARGV[0], "r+"); ' +
         'exit 1 unless f.flock(File::LOCK_EX | File::LOCK_NB); ' +
         'File.write(ARGV[1], Process.pid.to_s); sleep'
  exec('/usr/bin/ruby', '-e', code, res, pidfile, token)
end
# Exit only after the holder owns the lock; launchd kills this process group when we exit.
deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10
until (File.read(pidfile).strip rescue '') == child.to_s
  exit 1 if Process.waitpid(child, Process::WNOHANG)
  exit 1 if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
  sleep 0.05
end
exit 0
RUBY
  chmod 700 "$1"
}

pd_stop_holder() {
  local base="$PS_OWNER_HOME/.local/state/underground/services" pidfile pid token cmd res
  pidfile="$base/proof-services-holder.marker"
  res=${PS_PROOF_RES:-"$base/proof-services-resource.marker"}
  if [[ -f $pidfile && ! -L $pidfile ]]; then
    pid=$(<"$pidfile")
    if [[ $pid =~ ^[1-9][0-9]+$ ]]; then
      if [[ -f $res ]]; then
        token="proof-services-holder-$(stat -f %i "$res")"
      else
        token="$base/proof-services-resource.marker"
      fi
      cmd=$(/bin/ps -ww -p "$pid" -o command= 2>/dev/null) || cmd=''
      if [[ $cmd == *"$token"* ]]; then
        kill -TERM "$pid" 2>/dev/null || true
        ps_wait_pid_gone "$pid" 5 || return 1
      fi
    fi
  fi
  if [[ -f $res && ! -L $res ]]; then
    "$PS_RUBY" -rtimeout -e '
      File.open(ARGV.fetch(0), "r+") { |f| Timeout.timeout(5) { f.flock(File::LOCK_EX) } }
    ' "$res" || return 1
  fi
  return 0
}

pd_held() {
  local state=${PS_PROOF_RES%/*} pid
  ps_wait_unloaded owner local.proof-services.old 5 || ps_die 'old job is loaded'
  ps_expect_eq "$PD_OLD_BEFORE" "$(ps_owner_marker_count old)" 'unexpected old restart'
  pid=$(<"$state/proof-services-holder.marker")
  [[ $pid =~ ^[1-9][0-9]+$ ]] || ps_die 'invalid holder pid'
  ps_expect_contains "proof-services-holder-$(stat -f %i "$PS_PROOF_RES")" "$(/bin/ps -ww -p "$pid" -o command=)" 'detached lock holder'
  kill -TERM "$pid"
  "$PS_RUBY" -rtimeout -e '
    File.open(ARGV.fetch(0)) { |f| Timeout.timeout(5) { f.flock(File::LOCK_EX) } }
  ' "$PS_PROOF_RES" || ps_die 'holder did not release the resource'
  ps_stop_old_job
}

pd_case_held_resource_blocked_replacement() {
  local script=$PS_WORK/proof-services-old.marker.rb deadline move
  move=$(pd_move_id c10-12)
  ps_prepare_handover_proof ptick "$move"
  pd_write_holder "$script"
  [[ ! -e $PS_OLD_PLIST && ! -L $PS_OLD_PLIST ]] || ps_die 'old plist already exists'
  ps_wait_unloaded owner local.proof-services.old 1 || ps_die 'old job already loaded'
  cat >"$PS_OLD_PLIST" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.proof-services.old</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/ruby</string>
    <string>$script</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>LimitLoadToSessionType</key>
  <string>Background</string>
</dict>
</plist>
XML
  PS_OLD_JOB_OWNED=1
  chmod 644 "$PS_OLD_PLIST"
  /bin/launchctl enable "user/$PS_OWNER_UID/local.proof-services.old"
  /bin/launchctl bootstrap "user/$PS_OWNER_UID" "$PS_OLD_PLIST"
  deadline=$((SECONDS + 10))
  while [[ ! -s ${PS_PROOF_RES%/*}/proof-services-holder.marker ]]; do
    (( SECONDS < deadline )) || ps_die 'old job did not lock the resource'
    sleep 0.1
  done
  PD_OLD_BEFORE=$(ps_owner_marker_count old)
  pd_move ptick "$move" 10
  pd_refused ptick 75 switch-resource 'resource still held'
  pd_held
  rm -f -- "$script"
}

pd_case_uncertain_shutdown_old_not_restarted() {
  local move
  move=$(pd_move_id c10-16)
  pd_write_holder "$PS_CHECKOUT/proof-services/tick.sh"
  pd_deliver
  pd_prepare_move ptick "$move"
  pd_move ptick "$move" 5
  pd_refused ptick 1 switch-rollback 'resource is still held after stopping'
  pd_held
}

pd_case_interrupted_move_rolled_back_verified() {
  local move
  move=$(pd_move_id c10-20)
  pd_prepare_move pslowtick "$move"
  proof_handover_command "$PS_REPO" "$PS_INSTALLED_HOST"
  # Bash background jobs inherit SIGINT ignored. Spawn from foreground Ruby instead.
  PS_SWITCH_RC=0
  "$PS_RUBY" -rjson -e '
    output, plist, applied, target, *command = ARGV
    now = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    deadline = now.call + 20
    loop do
      pid = Process.spawn(*command, out: output, err: File.join(File.dirname(output), "switch.err"))
      begin
        until File.size?(output)
          if File.file?(plist) && JSON.parse(File.read(applied)).fetch("jobs").key?("pslowtick") &&
             system("/bin/launchctl", "print", target, out: File::NULL, err: File::NULL)
            Process.kill("INT", pid)
            break
          end
          abort "replacement was not applied and loaded" if now.call >= deadline
          sleep 0.1
        end
      ensure
        _, status = Process.wait2(pid)
      end
      # Only retry the pre-move lock refusal from periodic sync.
      exit(status.exitstatus || 70) unless status.exitstatus == 75 && now.call < deadline &&
        JSON.parse(File.read(output))["id"] == "switch-busy"
      sleep 0.2
    end
  ' "$PS_WORK/switch.json" "$(ps_owner_plist pslowtick)" "$PS_FOLDER/owner/services.applied.json" "user/$PS_OWNER_UID/underground.svc.pslowtick" \
    "${PROOF_HANDOVER[@]}" --wait 30 \
    --old "user/$PS_OWNER_UID/local.proof-services.old" --old-plist "$PS_OLD_PLIST" --resource "$PS_PROOF_RES" \
    --receipt "$PS_PROOF_REC" --move-id "$move" on pslowtick || PS_SWITCH_RC=$?
  PS_SWITCH_OUT=$(<"$PS_WORK/switch.json")
  PS_SWITCH_ERR=$(<"$PS_WORK/switch.err")
  PS_DIAG_KIND=switch
  PS_DIAG_RC=$PS_SWITCH_RC
  pd_refused pslowtick 1 switch-interrupted
  ps_expect_contains 'rolled back' "$(ps_json_scalar "$PS_WORK/switch.json" do)" 'interrupt action'
  pd_restored
  pd_receipts pslowtick "$move"
  ps_stop_old_job
}
