# shellcheck shell=bash

t_54_19() {
  c08_fixture
  mkdir -p "$C08_ROOT/recovery" || fail 'cannot make the recovery store'
  chmod 755 "$C08_ROOT/recovery" || fail 'cannot expose the recovery store to group and others'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 77 "$C08_RC" "an exposed recovery store is denied ($C08_OUT)"
  assert_contains 'recovery store denied' "$C08_OUT" 'the exposed store denial says the recovery store is denied'
  assert_contains '_ugstage' "$C08_OUT" 'the exposed store denial names the staging account'
  assert_contains 'keep the recovery store root-only' "$C08_OUT" 'the exposed store denial gives the corrective action'
  [[ ! -e $C08_ROOT/recovery/state.json ]] || fail 'the denied run wrote recovery state'
  chmod 700 "$C08_ROOT/recovery" || fail 'cannot restore the recovery store mode'
  c08_run prepare --tool demo --version 2.0.0 --json
  assert_eq 0 "$C08_RC" "a root-only recovery store is handled ($C08_OUT)"

  local out
  out=$(/usr/bin/ruby - "$UG_REPO_ROOT/core" "$C08_ROOT" "$C08_HOME" <<'RUBY'
require File.join(ARGV[0], 'lib', 'recovery')
rec = UG::Recovery.new(root: ARGV[1], test_mode: true, home: ARGV[2])
def rec.staging_account?
  true
end
begin
  rec.authorize!
  abort 'authorize! allowed the staging account'
rescue UG::Error => e
  abort "wrong code #{e.code}" unless e.code == 77
  abort "wrong id #{e.id}" unless e.id == 'recovery-store-denied'
  abort "wrong message #{e.message}" unless e.message.include?('staging account _ugstage')
  abort "wrong action #{e.action}" unless e.action.include?('root')
  puts 'ok'
end
RUBY
) || fail "the staging account authorization check failed: $out"
  assert_eq ok "$out" 'the staging account is denied before the test-mode check'
  [[ -x $UG_REPO_ROOT/tests/proof-drivers/recovery-store-stage.bash ]] ||
    fail 'the recovery store staging proof driver is not executable'
}
