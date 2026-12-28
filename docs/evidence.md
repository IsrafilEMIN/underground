# Evidence checks

`core/bin/ug-evidence` is the read-only C15 baseline-before-breaks and
final-build evidence review gate. It checks one JSON document from `--file`
(or standard input when `--file` is omitted) without writing, moving or
removing any file. `--json` prints one safe JSON object. It never prints
input text, paths or secrets; a refusal names only the check, a short text,
an action and the exit code.

```bash
core/bin/ug-evidence baseline --file private/baseline.json --json
core/bin/ug-evidence review --file private/review.json \
  --head rev-1 --build-digest <hex> --json
```

## Baseline before breaks

The document has exactly the top-level keys `format`, `plan`, `breaks` and
`records`.

- `format`: integer `1`.
- `plan`: nonempty list of unique nonempty test names.
- `breaks`: object with exactly the planned test names as keys; each value
  is a nonempty break description, distinct from every other case so each
  case has its own isolated break.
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
a baseline and once as a break. A pass exits `0` with `ok: true`,
`command: "baseline"`, `planned`, `passed` and `breaks_caught`.

Exit codes and ids:

- `1` `baseline_failed`: a baseline record did not exit `0` with
  `observed: true`.
- `66` `baseline_incomplete`: a break ran before every baseline passed.
- `66` `missing_isolated_break`: planned cases share one break description.
- `66` `incomplete_results`: a planned baseline or break record is missing
  or repeated; `skipped_case` when a baseline or break record exits `66`.
- `65` `escaped_break`: a break still passes.
- `70` `crashed_test` when a baseline or break record exits `70`, or
  `crashed` for an unexpected internal error.
- `78` `invalid_evidence`: malformed, non-JSON, symlinked, oversized or
  wrong-shaped evidence.
- `64` `usage`: wrong command syntax.

## Final build review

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
- `attempts`: nonempty list of objects with exact keys `attempt` (integer
  at least `1`) and `exit` (integer `0` to `255`). It must keep each
  attempt from `1` through `proof.attempt` once, its highest attempt must
  equal `proof.attempt`, and that attempt's exit must equal `proof.exit`.
- `reviewer`: nonempty string.

`review` accepts optional `--head REV` and `--build-digest HEX` to pin the
current revision and build. Each build revision, digest and environment
uses its own review document and proof; the gate compares them as a build
matrix, accepts each matching document separately and refuses a proof from
another build or revision (`another_build` / `another_revision`). A pass
requires `class` to be `"installed"`, the proof revision, digest and
environment to match the build (and the pinned values when given), `exit:
0` with `observed: true`, `leak_free: true`, `diff_comparison: true` and
`cleanup: "completed"`. A pass exits `0` with `ok: true`, `command:
"review"`, `revision`, `digest`, `environment`, `attempt`, `class:
"installed"`, `diff_comparison: true` and `cleanup: "completed"`.

Exit codes and ids:

- `76` `installed_proof`: proof class is not `"installed"`.
- `76` `another_revision`: the proof revision does not match the build or
  `--head`.
- `76` `another_build`: the proof digest or environment does not match the
  build, or the build digest does not match `--build-digest`.
- `76` `missing_outcome`: an outcome field is missing or empty, or
  `cleanup` is not `"completed"`.
- `76` `side_effect_mismatch`: proof exit is not `0` or `observed` is
  false.
- `76` `evidence_leak`: `leak_free` is false.
- `76` `diff_comparison`: `diff_comparison` is false.
- `76` `missing_attempt`: an earlier failed attempt is missing or attempts
  repeat.
- `76` `stale_attempt`: the highest attempt is not `proof.attempt` or its
  exit does not match `proof.exit`.
- `78` `invalid_evidence`: malformed, non-JSON, symlinked, oversized or
  wrong-shaped evidence.
- `70` `crashed`: unexpected internal error.
- `64` `usage`: wrong command or options.

Errors with `--json` print `ok: false`, `program`, `command`, `code`,
`id`, `text`, `action` and `exit`; document content and paths are left
out. A file must be a regular non-symlink file of at most 8 MiB; duplicate
JSON fields, symlinks, missing files and oversized input are refused as
`invalid_evidence`. Standard input works when `--file` is omitted, and all
reads leave every evidence and result file unchanged.
