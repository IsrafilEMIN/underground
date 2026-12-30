# Evidence checks

`tests/evidence/ug-evidence` is the standalone, read-only C15
baseline-before-breaks, per-build client matrix and final-build evidence
review gate. It lives outside the installed core and reads its client list
from `tests/evidence/clients` (one client name per line; `--clients FILE`
overrides it) as input data, so it takes no expected results from the
program. It checks one JSON document from `--file` (or standard input when
`--file` is omitted) without writing, moving or removing the input file.
`--json` prints one safe JSON object. It never prints input text, paths or
secrets; a refusal names only the check, a short text, an action and the
exit code.

```bash
tests/evidence/ug-evidence baseline --file private/baseline.json --json
tests/evidence/ug-evidence review --file private/review.json \
  --head rev-1 --build-digest <hex> --diff-digest <hex> --json
tests/evidence/ug-evidence merge --file private/review.json \
  --head rev-1 --build-digest <hex> --json
tests/evidence/ug-evidence matrix --file private/matrix.json --json
tests/evidence/ug-evidence redact --file private/raw.json --out private/safe.json --json
```

## Baseline before breaks

The document has exactly the top-level keys `format`, `plan`, `breaks` and
`records`.

- `format`: integer `1`.
- `plan`: nonempty list of unique nonempty test names.
- `breaks`: object keyed only by planned test names. Each value is either a
  nonempty break description string or an object with exact keys
  `description` and `effect` (both nonempty strings). Every description must
  be distinct from every other case so each case has its own isolated break.
  A missing or empty break for a planned case is refused like a shared
  description. An object's `effect` records the outcome change observed after
  the break phase; it must be distinct from every other case's effect and must
  not name another planned case. A repeated effect or an effect that crosses
  to another case (case A's break changes case B's outcome) is refused as a
  shared break effect; confine the break to one case so other cases keep their
  baseline outcomes.
- `records`: list of run records, each with exact keys for its phase.
  - Baseline record: `id`, `phase` set to `"baseline"`, `exit` (integer
    `0` to `255`) and `observed` (boolean).
  - Break record: `id`, `phase` set to `"break"`, `exit`, `observed` and
    `caught` (boolean).

Every baseline record must exit `0` with `observed: true`, and every
baseline must pass before any break record runs. Every break record must
exit nonzero with `observed: true` and `caught: true`; a break record that
still exits `0` is an escaped break. A crashed or skipped baseline or break
record cannot count as a pass. Each planned test must appear exactly once as
a baseline and once as a break, with no omitted, extra, duplicated or
out-of-order record. A pass exits `0` with `ok: true`, `command:
"baseline"`, `planned`, `passed` and `breaks_caught`.

Exit codes and ids:

- `1` `baseline_failed`: a baseline record did not exit `0` with
  `observed: true`.
- `66` `baseline_incomplete`: a break ran before every baseline passed.
- `66` `missing_isolated_break`: planned cases share one break description,
  or a planned case has no break description.
- `66` `break_not_isolated`: planned cases share one break effect, or one
  case's break effect names another planned case's outcome (`break not
  isolated`; confine the break to one case).
- `66` `incomplete_results`: a planned baseline or break record is missing,
  extra, repeated or replayed (`evidence gap or replay`); `skipped_case`
  when a baseline or break record exits `66`.
- `65` `escaped_break`: a break still passes.
- `70` `crashed_test` when a baseline or break record exits `70`, or
  `crashed` for an unexpected internal error.
- `78` `invalid_evidence`: malformed, non-JSON, symlinked, oversized or
  wrong-shaped evidence, or an unknown format version.
- `64` `usage`: wrong command syntax.

## Final build review and merge

The document has exactly the top-level keys `format`, `build`, `proof`,
`attempts` and `reviewer`.

- `format`: integer `1`.
- `build`: object with exact keys `revision`, `digest`, `environment` and
  `inputs_digest` (`revision` and `environment` are nonempty strings;
  `digest` and `inputs_digest` are 64 lowercase hex digits).
- `proof`: object with required keys `class`, `revision`, `digest`,
  `environment`, `attempt` (integer at least `1`), `exit` (integer `0` to
  `255`), `observed`, `leak_free` and `diff_comparison` (booleans). The
  allowed outcome fields `cause`, `action`, `effect`, `observer` and
  `cleanup` must be strings when present (a non-string is
  `invalid_evidence`); to pass, all five must be nonempty and `cleanup`
  must be `"completed"`. Unknown keys are refused.
- `proof` also needs independent receiving-side and diff evidence. The
  canonical fields are `receiver_effect`, an integer telling how many
  effects the independent receiver saw (it must be exactly `1`; `0` is a
  missing effect and a larger number is a duplicate effect), and
  `diff_digest`, the 64 lowercase hex digest of the diff compared by the
  independent reviewer. `receiver_fresh` is an optional boolean and must
  not be `false`. `--diff-digest HEX` pins `diff_digest`. Without this
  independent evidence a self-attested exit `0` or `diff_comparison: true`
  cannot pass.
- `attempts`: nonempty list of objects with exact keys `attempt` (integer
  at least `1`) and `exit` (integer `0` to `255`). It must keep each
  attempt from `1` through `proof.attempt` once, its highest attempt must
  equal `proof.attempt`, and that attempt's exit must equal `proof.exit`.
- `reviewer`: nonempty string.

`review` accepts optional `--head REV`, `--build-digest HEX` and
`--diff-digest HEX` to pin the current revision, build and compared diff.
Each build revision, digest and environment uses its own review document
and proof; the gate refuses a proof from another build or revision
(`another_build` / `another_revision`). `merge` is the same gate under the
merge command name. A pass requires `class` to be `"installed"`, the proof
revision, digest and environment to match the build (and the pinned values
when given), `exit: 0` with `observed: true`, exactly one receiver effect,
`leak_free: true`, no secret or private path anywhere in the evidence,
`diff_comparison: true` with a valid independent `diff_digest`, and
`cleanup: "completed"`. A pass exits `0` with `ok: true`, `command:
"review"` or `"merge"`, `revision`, `digest`, `environment`, `attempt`,
`class: "installed"`, `diff_comparison: true` and `cleanup: "completed"`.

Exit codes and ids:

- `76` `installed_proof`: proof class is not `"installed"`.
- `76` `another_revision`: the proof revision does not match the build or
  `--head`.
- `76` `another_build`: the proof digest or environment does not match the
  build, or a pinned build digest does not match.
- `76` `missing_outcome`: an outcome field is missing or empty, or
  `cleanup` is not `"completed"`.
- `76` `side_effect_mismatch`: proof exit is not `0`, `observed` is false,
  the receiver saw zero or more than one effect, the effect is stale or
  there is no independent receiver count.
- `76` `evidence_leak`: `leak_free` is false, or the document itself
  contains a secret token or private absolute path even when `leak_free`
  claims true.
- `76` `diff_comparison`: `diff_comparison` is false, the independent
  `diff_digest` is missing or invalid, or a pinned diff digest does not
  match.
- `76` `missing_attempt`: an earlier failed attempt is missing or attempts
  repeat.
- `76` `stale_attempt`: the highest attempt is not `proof.attempt` or its
  exit does not match `proof.exit`.
- `78` `invalid_evidence`: malformed, non-JSON, symlinked, oversized or
  wrong-shaped evidence, or an unknown format version.
- `70` `crashed`: unexpected internal error.
- `64` `usage`: wrong command or options.

## Harness build matrix

`matrix` checks one document with exactly the top-level keys `format` and
`builds`. `builds` is a nonempty list; each build has exact keys `build`
and `proofs`.

- `build` has the same `revision`, `digest`, `environment` and
  `inputs_digest` fields as a review build.
- `proofs` is an object with exactly the client names from the input client
  list (`tests/evidence/clients` by default, one name per line, or
  `--clients FILE`), here `terminal`, `omp`, `opencode` and `hermes`. Each
  value has exact keys `proof`, `attempts` and `reviewer`, using the review
  proof, attempts and reviewer rules above. A matrix proof also needs
  `caught: true`, proving its deliberate break was caught; `harness` may
  name the harness and must match its key.
- Each client proof must prove the exact build it belongs to: its
  revision, digest and environment must match that build, and its
  `diff_digest` must agree across every client. A missing or
  crashed client proof is refused as missing harness evidence; an
  uncaught break is refused as an escaped break.
- Two builds with distinct digests each keep their own client proofs. A
  duplicate build entry is refused as an evidence gap or replay.
  `--head`, `--build-digest`, `--diff-digest` and `--clients FILE` pin the
  same fields when given. A pass exits `0` with `ok: true`, `command:
  "matrix"`, `builds`, `harnesses` equal to the client count and `proofs`.

Matrix refusals use the review ids above plus:

- `66` `missing_harness_evidence`: a harness proof is missing, `null`,
  crashed, exited `66` or exited `70` for its build.
- `66` `evidence_gap_or_replay`: a build or harness proof entry is
  repeated.
- `65` `escaped_break`: a matrix proof has `caught` false.
- `78` `invalid_evidence`: malformed matrix shape or an unknown harness.

## Redaction

`redact` reads one baseline, review or matrix document, replaces secret
tokens and private absolute paths with `[removed]` in every string value,
and keeps every field and outcome (`cause`, `action`, `effect`, `observer`,
`cleanup`) intact. It never changes the input file.

- Without `--out`, it prints the redacted evidence JSON to standard output,
  ready to save as the per-build evidence file and inspect with the gate.
- With `--out FILE`, it writes the redacted JSON to a plain non-symlink
  file (mode `0600`) and prints a small success object with `command:
  "redact"`, `ok: true` and `redacted: true` (or a plain line without
  `--json`). A symlink or non-file output path is refused as
  `invalid_output` (`78`); an unwritable output exits `70` `crashed`.
- Malformed input, a wrong format version or an unknown top-level shape is
  refused as `78` `invalid_evidence` without printing its content. Secret
  or path text is never printed on success or refusal.

Errors with `--json` print `ok: false`, `program`, `command`, `code`,
`id`, `text`, `action` and `exit`; document content and paths are left
out. A file must be a regular non-symlink file of at most 8 MiB; duplicate
JSON fields, symlinks, missing files and oversized input are refused as
`invalid_evidence`. Standard input works when `--file` is omitted, and all
reads leave every evidence and result file unchanged.
