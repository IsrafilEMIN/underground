# shellcheck shell=bash
t_25_32() {
  local out
  out=$(python3 -B - "$UG_REPO_ROOT/tests" <<'PY'
import contextlib
import io
import sys
sys.path.insert(0, sys.argv[1])
from product_policy import findings, check


def run(text, legacy=()):
    errors = io.StringIO()
    with contextlib.redirect_stderr(errors):
        code = check(findings([('core/bin/worker', text)]), legacy)
    return code, errors.getvalue()


prior = 'program=hermes\n'
keys = [row[0] for row in findings([('core/bin/worker', prior)])]
for item, kind in [('hermes', 'product'), ('parking', 'job'), ('8.22.13', 'version'),
                   ('https://hidden.example', 'host'), ('/Users/example-user', 'account')]:
    rc, err = run('value=' + item)
    if rc != 1 or 'fixed ' + kind not in err or item in err:
        sys.exit('bad diagnostic for ' + kind)
if run(prior, keys) != (0, '') or run('program=$tool\n', keys) != (0, ''):
    sys.exit('existing or removed literal was rejected')
if run(prior * 2, keys)[0] != 1:
    sys.exit('duplicated exception was allowed')
mixed = [row[0] for row in findings([('core/bin/worker', 'one=hermes two=parking\n')])]
for remaining in ('one=hermes\n', 'two=parking\n', 'one=$tool two=parking\n'):
    if run(remaining, mixed) != (0, ''):
        sys.exit('removing one of several literals rejected the line')
if run('one=opencode\n', mixed)[0] != 1:
    sys.exit('a replacement literal was accepted')
if not any(row[0] for row in findings([('core/bin/parking', 'plain\n')])):
    sys.exit('a product name in a path escaped the policy')
print('pass')
PY
  ) || fail 'literal policy did not enforce the shrinking inventory'
  assert_eq pass "$out" 'new literals are rejected without printing them'
}
