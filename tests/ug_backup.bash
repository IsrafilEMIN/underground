# shellcheck shell=bash

UB_OLD_LAST=1700000000
UB_NEW_LAST=1800000000

ub_fixture() {
  local line pin
  ug_mktemp_dir
  UB_SRC=$UG_TMPDIR/src
  UB_HOME=$UG_TMPDIR/home
  UB_ROOT=$UG_TMPDIR/root
  UB_STATE=$UG_TMPDIR/state
  UB_STUBS=$UG_TMPDIR/stubs
  mkdir -p "$UB_SRC/host/bin" "$UB_ROOT/code/bin" "$UB_ROOT/status" "$UB_STATE" "$UB_STUBS" || fail 'cannot make the fixture dirs'
  cp "$UG_REPO_ROOT/VERSIONS" "$UB_SRC/VERSIONS" &&
    cp "$UG_REPO_ROOT/host/bin/ug-backup" "$UB_SRC/host/bin/ug-backup" &&
    cp -R "$UG_REPO_ROOT/host/lib" "$UB_SRC/host/lib" || fail 'cannot copy ug-backup and its libraries'
  # root= moves to scratch so the agent home reader does not need /Library/Underground.
  while IFS= read -r line || [[ -n $line ]]; do
    [[ $line == root=* ]] && line="root=$UB_ROOT"
    printf '%s\n' "$line"
  done <"$UG_REPO_ROOT/host/facts" >"$UB_SRC/host/facts" || fail 'cannot write the scratch facts'
  printf '#!/bin/sh\nexit 1\n' >"$UB_ROOT/code/bin/agent-home-tar"

  pin=$(sed -n 's/^restic=//p' "$UB_SRC/VERSIONS")
  [[ -n $pin ]] || fail 'VERSIONS has no restic pin'
  UB_BACKUP=$UB_HOME/.local/share/underground/backup
  UB_RESTIC=$UB_HOME/.local/share/underground/restic/$pin/restic
  mkdir -p "$UB_BACKUP" "${UB_RESTIC%/*}" || fail 'cannot make the data dir'
  printf 'secret\n' >"$UB_BACKUP/password"
  printf 'repo=sftp:ug@backup.local:/srv/ug\n' >"$UB_BACKUP/config"
  printf '%s\n' "$UB_OLD_LAST" >"$UB_BACKUP/last"

  cat >"$UB_RESTIC" <<EOF
#!/bin/sh
shift 2
printf '%s\n' "\$*" >>"$UB_STATE/restic.calls"
/bin/pwd >"$UB_STATE/folder" 2>&1
rc=0
[ ! -f "$UB_STATE/rc.\$1" ] || rc=\$(cat "$UB_STATE/rc.\$1")
for part in ug-agent ug-carly; do
  case "\$*" in *"--tag \$part "*) [ ! -f "$UB_STATE/rc.\$1.\$part" ] || rc=\$(cat "$UB_STATE/rc.\$1.\$part") ;; esac
done
[ "\$rc" != kill ] || kill -9 "\$PPID"
exit "\$rc"
EOF
  cat >"$UB_STUBS/date" <<EOF
#!/bin/sh
case "\$*" in
  +%j) cat "$UB_STATE/day" ;;
  +%s) printf '%s\n' $UB_NEW_LAST ;;
  *) exec /bin/date "\$@" ;;
esac
EOF
  printf '#!/bin/sh\nexit 0\n' >"$UB_STUBS/ssh"
  printf '#!/bin/sh\nexit 0\n' >"$UB_STUBS/sleep"
  chmod +x "$UB_RESTIC" "$UB_STUBS/date" "$UB_STUBS/ssh" "$UB_STUBS/sleep" "$UB_ROOT/code/bin/agent-home-tar"
  printf '001\n' >"$UB_STATE/day"
}

ub_restic_fails() {
  printf '%s\n' "$2" >"$UB_STATE/rc.$1"
}

ub_run() {
  : >"$UB_STATE/restic.calls"
  ub_rc=0
  HOME=$UB_HOME PATH=$UB_STUBS:/usr/bin:/bin "$UB_SRC/host/bin/ug-backup" 2>"$UB_STATE/err" || ub_rc=$?
  ub_err=$(cat "$UB_STATE/err")
  ub_last=$(cat "$UB_BACKUP/last")
  ub_status_last=$(cat "$UB_ROOT/status/backup-last" 2>/dev/null) || ub_status_last='<missing>'
}

ub_subcommands() {
  local line words=
  while IFS= read -r line; do
    words+=${words:+ }${line%% *}
  done <"$UB_STATE/restic.calls"
  printf '%s' "$words"
}

ub_check_call() {
  local line
  while IFS= read -r line; do
    [[ $line == check* ]] && printf '%s' "$line"
  done <"$UB_STATE/restic.calls"
}

ub_forget_call() {
  local line
  while IFS= read -r line; do
    [[ $line == forget* ]] && printf '%s' "$line"
  done <"$UB_STATE/restic.calls"
}

ub_backup_call() {
  local line
  while IFS= read -r line; do
    [[ $line == backup* ]] && printf '%s' "$line"
  done <"$UB_STATE/restic.calls"
}

ub_carly() {
  UB_CARLY="$UB_HOME/Library/Application Support/Tern/carly"
  mkdir -p "$UB_CARLY/memory" "$UB_CARLY/snippets" &&
    printf 'a daily note\n' >"$UB_CARLY/memory/2026-01-02.md" &&
    printf 'two words\n' >"$UB_CARLY/snippets/two words.txt" &&
    printf '{}\n' >"$UB_CARLY/schedule.json" &&
    : >"$UB_CARLY/.empty" || fail 'cannot make the Carly folder'
}

ub_real_restic() {
  local pin release name sum real
  pin=$(sed -n 's/^restic=//p' "$UB_SRC/VERSIONS")
  release=$(sed -n 's/^restic_release=//p' "$UB_SRC/VERSIONS")/v$pin
  real=$HOME/.cache/underground-tests/restic-$pin
  if [[ ! -x $real ]]; then
    case $(uname -sm) in
      'Darwin arm64') name=restic_${pin}_darwin_arm64.bz2 sum=$(sed -n 's/^restic_bz2_sha256=//p' "$UB_SRC/VERSIONS") ;;
      'Linux x86_64') name=restic_${pin}_linux_amd64.bz2 sum= ;;
      'Linux aarch64') name=restic_${pin}_linux_arm64.bz2 sum= ;;
      *) fail "no restic for $(uname -sm)" ;;
    esac
    [[ -n $sum ]] || sum=$(curl -fsSL --retry 3 "$release/SHA256SUMS" | awk -v name="$name" '$2 == name { print $1 }')
    curl -fsSL --retry 3 -o "$UG_TMPDIR/restic.bz2" "$release/$name" || fail 'cannot download the pinned restic'
    assert_eq "$sum" "$(shasum -a 256 "$UG_TMPDIR/restic.bz2" | cut -d ' ' -f 1)" 'the pinned restic has its checksum'
    bunzip2 "$UG_TMPDIR/restic.bz2" && chmod 755 "$UG_TMPDIR/restic" && mkdir -p "${real%/*}" && mv -f "$UG_TMPDIR/restic" "$real" || fail 'cannot unpack the pinned restic'
  fi
  cat >"$UB_RESTIC" <<EOF
#!/bin/sh
shift 2
printf '%s\n' "\$*" >>"$UB_STATE/restic.calls"
exec "$real" --no-cache -r "$UB_STATE/repo" "\$@"
EOF
  printf '#!/bin/sh\nshift 3\nexec "$@"\n' >"$UB_STUBS/sudo"
  printf '#!/bin/sh\nprintf "agent home bytes"\n' >"$UB_ROOT/code/bin/agent-home-tar"
  chmod +x "$UB_STUBS/sudo"
}

ub_restic() { RESTIC_PASSWORD_FILE=$UB_BACKUP/password "$UB_RESTIC" -r repo "$@"; }
ub_count() { ub_restic snapshots --json --tag "$1" | jq length; }

t_4_21() {
  local host
  host=$(/bin/hostname)
  ub_fixture
  ub_carly
  ub_run
  assert_eq 0 "$ub_rc" "a run that saves both parts exits 0 ($ub_err)"
  assert_eq 'cat unlock backup backup check forget forget' "$(ub_subcommands)" 'both parts are saved, then one check, then retention for each'
  assert_contains "backup --quiet --tag ug-carly --host $host ." "$(cat "$UB_STATE/restic.calls")" 'the Carly folder has its own tag'
  assert_contains "forget --tag ug-carly --host $host --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune" "$(cat "$UB_STATE/restic.calls")" 'the Carly folder has the same retention'
  assert_eq "$UB_NEW_LAST none" "$ub_last $(ub_failed)" 'the run is recorded as good'
}

t_4_22() {
  ub_fixture
  ub_carly
  ub_restic_fails backup.ug-agent 1
  ub_run
  assert_eq 1 "$ub_rc" 'a run that loses the agent home exits 1'
  assert_contains 'saved the Carly folder' "$ub_err" 'the Carly folder is saved after the agent home failed'
  assert_eq "$UB_NEW_LAST not-saved ug-agent" "$(ub_failed)" 'the failure names the agent home'
  assert_eq "$UB_OLD_LAST" "$ub_last" 'a run with a lost part is not the last good backup'
  assert_eq 1 "$(sed -n '/^forget/p' "$UB_STATE/restic.calls" | wc -l | tr -d ' ')" 'a lost part keeps all its old snapshots'
}

t_4_23() {
  ub_fixture
  ub_carly
  ub_restic_fails backup.ug-carly 1
  ub_run
  assert_eq 1 "$ub_rc" 'a run that loses the Carly folder exits 1'
  assert_contains 'saved the agent home' "$ub_err" 'the agent home is saved'
  assert_eq "$UB_NEW_LAST not-saved ug-carly" "$(ub_failed)" 'the failure names the Carly folder'
  ub_restic_fails backup.ug-agent 1
  ub_run
  assert_eq "$UB_NEW_LAST not-saved ug-agent ug-carly" "$(ub_failed)" 'the failure names both parts'
}

t_4_24() {
  ub_fixture
  ub_run
  assert_eq 0 "$ub_rc" "a mac without a Carly folder has a good backup ($ub_err)"
  assert_contains 'there is no Carly folder on this mac' "$ub_err" 'the log says why it saved one part'
  assert_eq none "$(ub_failed)" 'a missing folder is no failure'
}

t_4_25() {
  local closed
  ub_fixture
  ub_carly
  for closed in "$UB_CARLY" "${UB_CARLY%/*}"; do
    chmod 000 "$closed"
    ub_run
    chmod 700 "$closed"
    assert_eq 1 "$ub_rc" "a folder that cannot be read fails the run ($ub_err)"
    [[ $ub_err != *'there is no Carly folder'* ]] || fail 'a folder that cannot be read is called missing'
    assert_contains 'saved the agent home' "$ub_err" 'the agent home is still saved'
    assert_eq "$UB_NEW_LAST not-saved ug-carly" "$(cat "$UB_ROOT/status/"*)" 'the agent can read only which part failed, no path'
  done
}

t_4_26() {
  local hour
  ub_fixture
  ub_carly
  ub_real_restic
  ub_run
  assert_eq 0 "$ub_rc" "the first run makes the repo and saves both parts ($ub_err)"
  for hour in 01 02 03; do
    printf old | ub_restic backup --quiet --host "$(/bin/hostname)" --time "2020-01-02 $hour:00:00" --tag ug-agent --stdin --stdin-filename ug-agent-home.tar &&
      (cd "$UB_CARLY" && ub_restic backup --quiet --host "$(/bin/hostname)" --time "2020-01-02 $hour:30:00" --tag ug-carly .) || fail 'cannot make old snapshots'
  done
  assert_eq '4 4' "$(ub_count ug-agent) $(ub_count ug-carly)" 'each part has three snapshots of one old day and one of today'
  ub_run
  assert_eq 0 "$ub_rc" "the second run exits 0 ($ub_err)"
  assert_eq '3 3' "$(ub_count ug-agent) $(ub_count ug-carly)" 'each part keeps its oldest snapshot and the last of each day, and none pushes out the other'
}

t_4_27() {
  local restore
  ub_fixture
  ub_carly
  ub_real_restic
  cp -R "$UB_CARLY" "$UG_TMPDIR/original"
  ub_run
  assert_eq 0 "$ub_rc" "the run saves both parts ($ub_err)"
  printf 'changed later\n' >"$UB_CARLY/memory/2026-01-02.md"
  restore=$(awk '/^```bash$/ { inside=1; next } inside && /^```$/ { exit } inside' "$UG_REPO_ROOT/docs/backup.md")
  [[ -n $restore ]] || fail 'the Carly restore example is missing from docs/backup.md'
  HOME=$UB_HOME /bin/bash -c "$restore" >"$UG_TMPDIR/restore.out" 2>&1 || fail "the restore command in docs/backup.md fails: $(cat "$UG_TMPDIR/restore.out")"
  diff -r "$UG_TMPDIR/original" "$UB_HOME/carly-restored" >"$UG_TMPDIR/diff" || fail "the restored files differ: $(cat "$UG_TMPDIR/diff")"
  assert_eq 'agent home bytes' "$(ub_restic dump --tag ug-agent latest /ug-agent-home.tar)" 'the agent home comes back too'
}

t_4_28() {
  ub_fixture
  ub_carly
  ub_real_restic
  chmod 000 "$UB_CARLY/schedule.json"
  ub_run
  assert_eq 1 "$ub_rc" "one file that cannot be read fails the run ($ub_err)"
  assert_eq "$UB_NEW_LAST not-saved ug-carly" "$(ub_failed)" 'an incomplete Carly snapshot is a failure of that part'
  assert_eq 1 "$(ub_count ug-agent)" 'the agent home is still saved'
}

ub_setup_check() {
  local body
  ub_fixture
  printf 'repo=sftp:ug@backup.local:/srv/ug\n%s\n' "$1" >"$UB_BACKUP/config"
  printf '#!/bin/sh\necho "%s" >&2\nexit 255\n' "$2" >"$UB_STUBS/ssh"
  printf '#!/bin/sh\n: >"%s/woken"\n' "$UB_STATE" >"$UB_STUBS/wake-host"
  cp "$UB_STUBS/wake-host" "$UB_STUBS/sudo"
  chmod +x "$UB_STUBS/ssh" "$UB_STUBS/wake-host" "$UB_STUBS/sudo"
  body=$(sed -n '/^setup_backup()/,/^}/p' "$UG_REPO_ROOT/host/bin/ug-setup")
  [[ -n $body ]] || fail 'ug-setup must define setup_backup'
  ub_said=$(
    PATH=$UB_STUBS:$PATH data=$UB_HOME/.local/share/underground later=()
    # shellcheck source=host/lib/backup-target.bash
    source "$UG_REPO_ROOT/host/lib/backup-target.bash"
    ug_say() { printf '%s: %s\n' "$1" "$3"; }
    eval "$body"
    setup_backup </dev/null
    printf 'to-do: %s\n' ${later[@]+"${later[@]}"}
  )
  [[ ! -e $UB_STATE/woken ]] || fail 'ug-setup woke the backup server'
}

t_4_29() {
  ub_setup_check $'wake_mac=00:11:22:33:44:55\nwake_broadcast=192.0.2.255' 'ssh: connect to host backup.local port 22: Operation timed out'
  assert_eq $'ok: ug@backup.local does not answer ssh now, so the repo is not checked; the nightly backup wakes it first\nto-do: ' "$ub_said" 'a sleeping server with wake_mac gives no to-do'
}

t_4_30() {
  ub_setup_check 'wake=wake-host now' 'ssh: connect to host backup.local port 22: Host is down'
  assert_eq $'ok: ug@backup.local does not answer ssh now, so the repo is not checked; the nightly backup wakes it first\nto-do: ' "$ub_said" 'a sleeping server with wake= gives no to-do'
}

t_4_31() {
  ub_setup_check '' 'ssh: connect to host backup.local port 22: Operation timed out'
  assert_contains 'to-do: backup: ug@backup.local does not answer ssh; run ssh-keygen -t ed25519, then ssh-copy-id ug@backup.local' "$ub_said" 'without a wake the to-do stays'
}

t_4_32() {
  local reply
  for reply in 'ug@backup.local: Permission denied (publickey).' 'Host key verification failed.'; do
    ub_setup_check $'wake_mac=00:11:22:33:44:55\nwake_broadcast=192.0.2.255' "$reply"
    assert_contains "to-do: backup: ug@backup.local answers, but refuses the ssh login ($reply); run ssh-keygen -t ed25519, then ssh-copy-id ug@backup.local" "$ub_said" 'a refused login keeps its to-do, also with a wake'
  done
}

t_4_1() {
  ub_fixture
  ub_run
  assert_eq 0 "$ub_rc" "a run whose backup and check pass exits 0 ($ub_err)"
  assert_eq 'cat unlock backup check forget' "$(ub_subcommands)" 'a passing run checks the snapshot and then applies retention'
  assert_contains "backup --quiet --tag ug-agent --host $(/bin/hostname) --stdin-filename ug-agent-home.tar --stdin-from-command -- sudo -n -u ugagent $UB_ROOT/code/bin/agent-home-tar" "$(ub_backup_call)" 'the backup reads the agent home through sudo'
  assert_eq "forget --tag ug-agent --host $(/bin/hostname) --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune" "$(ub_forget_call)" 'retention is scoped to this host and the ug-agent tag'
  assert_eq "$UB_NEW_LAST" "$ub_last" 'backup/last holds the time of the passing run'
}

t_4_2() {
  ub_fixture
  ub_restic_fails backup 1
  ub_run
  assert_eq 1 "$ub_rc" 'a run whose backup fails exits 1'
  assert_eq 'cat unlock backup backup' "$(ub_subcommands)" 'a failing backup is tried twice and never checked'
  assert_eq "$UB_OLD_LAST" "$ub_last" 'backup/last keeps its old value after a failed backup'
  ub_restic_fails backup 0
  ub_run
  assert_eq 0 "$ub_rc" "the same fixture with a passing backup exits 0 ($ub_err)"
  assert_eq "$UB_NEW_LAST" "$ub_last" 'the same fixture with a passing backup records the run'
}

t_4_3() {
  ub_fixture
  ub_restic_fails check 1
  ub_run
  assert_eq 1 "$ub_rc" 'a run whose check fails exits 1'
  assert_eq 'cat unlock backup check' "$(ub_subcommands)" 'the failing check runs after one passing backup'
  assert_eq "$UB_OLD_LAST" "$ub_last" 'backup/last keeps its old value after a failed check'
  ub_restic_fails check 0
  ub_run
  assert_eq 0 "$ub_rc" "the same fixture with a passing check exits 0 ($ub_err)"
  assert_eq "$UB_NEW_LAST" "$ub_last" 'the same fixture with a passing check records the run'
}

t_4_4() {
  ub_fixture
  ub_restic_fails cat 10
  ub_run
  assert_eq 0 "$ub_rc" "a run on a repo that does not exist yet exits 0 ($ub_err)"
  assert_eq 'cat init unlock backup check forget' "$(ub_subcommands)" 'cat config exit 10 runs init once, before the backup'
  assert_contains 'made the repo sftp:ug@backup.local:/srv/ug' "$ub_err" 'the log says the repo was made'
}

t_4_5() {
  ub_fixture
  ub_run
  assert_eq 0 "$ub_rc" "the day 001 run exits 0 ($ub_err)"
  assert_eq 'check --read-data-subset=2/100' "$(ub_check_call)" 'day 001 checks data subset 2/100'
  printf '366\n' >"$UB_STATE/day"
  ub_run
  assert_eq 0 "$ub_rc" "the day 366 run exits 0 ($ub_err)"
  assert_eq 'check --read-data-subset=67/100' "$(ub_check_call)" 'day 366 checks data subset 67/100'
}

t_4_6() {
  ub_fixture
  ub_restic_fails check 1
  ub_run
  assert_eq '<missing>' "$ub_status_last" 'a run whose check fails writes no status/backup-last'
  ub_restic_fails check 0
  ub_run
  assert_eq 0 "$ub_rc" "a passing run exits 0 ($ub_err)"
  assert_eq "$UB_NEW_LAST" "$ub_status_last" 'status/backup-last holds the time of the passing run for the agent'
  assert_eq 644 "$(ug_mode "$UB_ROOT/status/backup-last")" 'the agent can read status/backup-last'
  rm -rf "$UB_ROOT/status"
  ub_run
  assert_eq 1 "$ub_rc" 'a passing run that cannot write status/backup-last exits 1'
  assert_contains "cannot record the run in $UB_ROOT/status/backup-last" "$ub_err" 'the log names the status file it cannot write'
  assert_eq "$UB_NEW_LAST" "$ub_last" 'backup/last is still recorded'
}

t_4_7() {
  ub_fixture
  ub_restic_fails forget 1
  ub_run
  assert_eq 0 "$ub_rc" "a run whose retention fails still exits 0 ($ub_err)"
  assert_eq 'cat unlock backup check forget' "$(ub_subcommands)" 'the failing forget runs after the passing check'
  assert_contains "forgetting old ug-agent snapshots in sftp:ug@backup.local:/srv/ug failed (restic exit 1): ; going on" "$ub_err" 'the log says retention failed and the run went on'
  assert_eq "$UB_NEW_LAST" "$ub_last" 'backup/last still records the good backup'
  ub_restic_fails forget 0
  ub_run
  assert_eq 0 "$ub_rc" "the same fixture with a passing forget exits 0 ($ub_err)"
  assert_eq 'cat unlock backup check forget' "$(ub_subcommands)" 'a passing retention run makes the same calls'
}

t_4_8() {
  ug_mktemp_dir
  local plist=$UG_TMPDIR/com.underground.backup.plist out
  out=$(render "$UG_REPO_ROOT/host/launchd/com.underground.backup.plist" "$plist" DATA=/Library/Underground OWNER=owner OWNER_HOME=/Volumes/Big/owner) ||
    fail "the backup plist does not render: $out"
  plutil -lint -s "$plist" || fail 'the rendered backup plist is not a valid plist'
  get() { plutil -extract "$1" raw -o - "$plist"; }
  assert_eq com.underground.backup "$(get Label)" 'the backup plist keeps its label'
  assert_eq /bin/bash "$(get ProgramArguments.0)" 'launchd runs the backup with bash'
  assert_eq /Library/Underground/services/host/bin/ug-backup "$(get ProgramArguments.1)" 'launchd runs the installed backup script'
  assert_eq 20 "$(get StartCalendarInterval.Hour)" 'the backup runs at 20:00'
  assert_eq 0 "$(get StartCalendarInterval.Minute)" 'the backup runs at 20:00'
  assert_eq /Library/Underground/backup/backup.log "$(get StandardOutPath)" 'the backup log path is the owner backup dir'
  assert_eq /Library/Underground/backup/backup.log "$(get StandardErrorPath)" 'errors go to the same backup log'
}


ub_host_asleep() {
  printf '#!/bin/sh\n[ -f "%s/awake" ]\n' "$UB_STATE" >"$UB_STUBS/ssh"
  printf '#!/bin/sh\n%s\n' "$1" >"$UB_STUBS/wake-host"
  chmod +x "$UB_STUBS/wake-host"
  printf 'repo=sftp:ug@backup.local:/srv/ug\nwake=%s\n' "$UB_STUBS/wake-host" >"$UB_BACKUP/config"
}

ub_failed() { cat "$UB_ROOT/status/backup-failed" 2>/dev/null || printf 'none\n'; }

t_4_9() {
  ub_fixture
  ub_host_asleep 'echo "No route to host" >&2; exit 7'
  ub_run
  assert_eq 1 "$ub_rc" 'a wake that cannot be sent fails the run'
  assert_contains "the wake could not be sent: $UB_STUBS/wake-host exited 7: No route to host" "$ub_err" 'the log holds the error of the wake command'
  assert_eq '' "$(ub_subcommands)" 'no backup starts'
  assert_eq "$UB_NEW_LAST wake-not-sent" "$(ub_failed)" 'the agent can read that the wake was not sent'
  assert_eq 644 "$(ug_mode "$UB_ROOT/status/backup-failed")" 'the agent can read the failure'
  ub_host_asleep "echo sent; : >'$UB_STATE/awake'"
  ub_run
  assert_eq 0 "$ub_rc" "a sent wake lets the backup run ($ub_err)"
  assert_eq none "$(ub_failed)" 'a good backup clears the failure'
}

t_4_10() {
  ub_fixture
  ub_host_asleep 'echo "OSError: No route to host" >&2; echo sent'
  ub_run
  assert_eq 1 "$ub_rc" 'a host that stays silent fails the run'
  assert_contains 'reported that it sent the wake: OSError: No route to host sent' "$ub_err" 'the log shows what a wake command that hides its error printed'
  [[ $ub_err != *'could not be sent'* ]] || fail 'a silent host is reported as a wake that was not sent'
  assert_eq "$UB_NEW_LAST host-silent" "$(ub_failed)" 'the agent can read that the host was silent'
}

t_4_11() {
  ub_fixture
  local closed=$UG_TMPDIR/closed rc=0
  mkdir "$closed"
  (cd "$closed" && chmod 000 "$closed" && ub_run && [[ $ub_rc == 0 ]]) || rc=$?
  chmod 700 "$closed"
  assert_eq 0 "$rc" "a run from a folder that nobody can read passes ($(cat "$UB_STATE/err"))"
  assert_eq / "$(cat "$UB_STATE/folder")" 'restic, which starts the agent home reader, runs in a folder that the agent can read'
}

t_4_13() {
  ub_fixture
  ub_host_asleep "echo sent; : >'$UB_STATE/awake'"
  ub_restic_fails check 1
  ub_run
  assert_eq 1 "$ub_rc" 'a check that fails after a good wake fails the run'
  assert_eq "$UB_NEW_LAST failed" "$(ub_failed)" 'the record does not blame a host that answered'
}

t_4_14() {
  ub_fixture
  ub_restic_fails backup kill
  ub_run
  assert_eq 137 "$ub_rc" 'the run is killed'
  assert_eq "$UB_NEW_LAST unfinished" "$(ub_failed)" 'a killed run leaves a record'
}

t_4_15() {
  ub_fixture
  ub_host_asleep "echo sent; : >'$UB_STATE/woken'"
  printf '#!/bin/sh\necho "ug@backup.local: Permission denied (publickey)." >&2\nexit 255\n' >"$UB_STUBS/ssh"
  ub_run
  assert_eq 1 "$ub_rc" 'a refused key fails the run'
  [[ ! -e $UB_STATE/woken ]] || fail 'a host that answers is woken'
  assert_eq "$UB_NEW_LAST login-refused" "$(ub_failed)" 'a refused key reads differently from a silent host'
  assert_contains 'refuses the ssh key' "$ub_err" 'the log names the key'
}

t_4_16() {
  ub_fixture
  ub_host_asleep "[ -e '$UB_STATE/first' ] || { : >'$UB_STATE/first'; echo 'No route to host' >&2; exit 1; }; : >'$UB_STATE/awake'"
  ub_run
  assert_eq 0 "$ub_rc" "one failed send does not lose the night ($ub_err)"
  assert_contains 'try 1 of 5: the wake could not be sent' "$ub_err" 'the failed send stays in the log'
  assert_eq none "$(ub_failed)" 'the good run leaves no failure'
}

t_4_12() {
  ub_fixture
  ub_host_asleep 'exit 9'
  printf '#!/bin/sh\ncase "$*" in *wake*) touch "%s/awake"; exit 0 ;; *) exit 1 ;; esac\n' "$UB_STATE" >"$UB_STUBS/sudo"
  chmod +x "$UB_STUBS/sudo"
  printf 'repo=sftp:ug@backup.local:/srv/ug\nwake_mac=00:11:22:33:44:55\nwake_broadcast=192.0.2.255\n' >"$UB_BACKUP/config"
  ub_run
  assert_eq 0 "$ub_rc" "a wake through the root helper lets the backup run ($ub_err)"
  assert_contains "-n $UB_ROOT/code/bin/agent-wake 00:11:22:33:44:55 192.0.2.255" "$ub_err" 'the log shows the root helper was asked'
}

t_4_17() {
  ub_fixture
  ub_host_asleep 'exit 9'
  printf 'repo=sftp:ug@backup.local:/srv/ug\nwake_mac=not-a-mac\nwake_broadcast=192.0.2.255\n' >"$UB_BACKUP/config"
  ub_run
  assert_eq 1 "$ub_rc" 'a bad wake_mac stops the run'
  assert_contains 'wake_mac must be a MAC address' "$ub_err" 'the log names the bad setting'
}

ub_called_and_granted() {
  local block
  ub_fixture
  ub_host_asleep 'exit 9'
  printf '#!/bin/sh\nprintf "%%s\\n" "$2" >"%s/called"\ntouch "%s/awake"\n' "$UB_STATE" "$UB_STATE" >"$UB_STUBS/sudo"
  chmod +x "$UB_STUBS/sudo"
  printf 'repo=sftp:ug@backup.local:/srv/ug\nwake_mac=00:11:22:33:44:55\nwake_broadcast=192.0.2.255\n' >"$UB_BACKUP/config"
  ub_run
  ub_called=$(<"$UB_STATE/called") || fail "the backup asks sudo for no helper ($ub_err)"
  block=$(sed -n '/^sudoers_tmp=/,/^visudo/p' "$UG_REPO_ROOT/host/bin/ug-agent-setup")
  [[ $block == *visudo* ]] || fail 'setup has no sudoers block'
  ub_granted=$(
    set -eu
    export TMPDIR=$UG_TMPDIR PATH=$PATH:/usr/sbin
    owner=owner agent_user=agent code=$UB_ROOT/code cleanup=()
    ug_die() { printf 'setup stopped: %s\n' "$*"; exit 1; }
    eval "$block"
    cat "$sudoers_tmp"
  ) || fail "setup cannot write the sudoers rules: $ub_granted"
}

t_4_18() {
  ub_called_and_granted
  assert_contains 'owner ALL=(root) NOPASSWD: ' "$ub_granted" 'the rules let the owner run the wake helper as root'
  assert_contains "owner ALL=(agent) NOPASSWD: $UB_ROOT/code/bin/agent-home-tar," "$ub_granted" 'the same file keeps the rules for the agent helpers'
}

t_4_19() {
  ub_called_and_granted
  assert_eq "owner ALL=(root) NOPASSWD: $ub_called" "$(sed -n '/(root)/p' <<<"$ub_granted")" 'the only root rule names exactly the helper that the backup runs'
}

t_4_20() {
  local open mine
  ug_mktemp_dir
  mine=$UG_TMPDIR/helper
  : >"$mine"
  source "$UG_REPO_ROOT/host/lib/ug.bash"
  open=$(ug_root_only /usr/bin/true) || fail "a system program in system folders is safe, but $open is refused"
  ! open=$(ug_root_only "$mine") || fail 'a file of a normal user is refused'
  assert_eq "$mine" "$open" 'the check names the file'
  ! open=$(ug_root_only /tmp/../etc/hosts) || fail 'a folder that every user can write is refused'
  assert_eq /tmp "$open" 'the check names the folder'
}
