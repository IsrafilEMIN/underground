# check-adapter-pins

Checks a pin bump in `VERSIONS` for the three harness pins `omp`, `claude` and `opencode`. It reads the exact old version from the base `VERSIONS` and the exact new version from the working `VERSIONS`, fetches upstream config schema or source evidence at both tags, diffs the config keys, and compares that diff with the adapter keys produced by `host/lib/config-compiler.rb` from compiled schema-2 sample inputs.

Run it from a pin bump branch before opening or updating the PR:

```sh
tools/check-adapter-pins --base origin/main
```

The script never executes a harness binary or calls a model. It runs only `/usr/bin/ruby` on `host/lib/config-compiler.rb` with bundled sample inputs and the hermetic engine discovery fixture, then reads the compiled config output.

## Options

- `--base PATH_OR_REF`: old `VERSIONS` file path, or git ref read with `git show REF:VERSIONS`. Default tries `origin/main`, `main`, then `HEAD`.
- `--versions PATH`: new `VERSIONS` file. Default is the repository `VERSIONS`.
- `--upstream-dir DIR`: offline evidence root laid out as `DIR/<harness>/<version>/<upstream-path>`. Use this in tests or air-gapped checks instead of GitHub fetches.
- `--sample-dir DIR`: overlay files on the bundled schema-2 agent-config sample root before compiling. Relative paths match the agent-config root, for example `harnesses/claude/settings.json`.
- `--help`: print usage.

## Evidence sources

- `omp`: `packages/coding-agent/src/**/settings.ts`, `models-config-schema-bundle.ts`, and `mcp-schema.json` at tag `v<version>`.
- `claude`: settings example JSON under `examples/settings/` and `examples/mdm/managed-settings.json` at tag `v<version>`. The release has no versioned settings schema or source, so examples are the pinned evidence.
- `opencode`: `packages/schema/script/config-v1.json` plus the config schema TypeScript sources under `packages/schema/src/` at tag `v<version>`.

Live evidence is fetched from `raw.githubusercontent.com` and the GitHub tree API at the exact pinned tags; nothing uses `latest`.

## Output and exit status

- Exit `0`: no changed used keys. Changed unused keys print as `warn` lines.
- Exit `1`: at least one changed key is in use by the compiled adapter sample; each prints as a `FAIL` line.
- Exit `2`: usage, evidence, compiler or input error.

A changed key is added, removed or has a different extracted type/default/constraint signature. Adapter keys include every key path in the compiled sample output. Source evidence without nested paths is matched as a leaf key against adapter path segments.

## Offline test fixtures

Place files at the same relative upstream paths under `<upstream-dir>/<harness>/<version>/`, for example `<upstream-dir>/opencode/2.5.1/packages/schema/script/config-v1.json`. Tests run the script with `env -i` and `--upstream-dir` so they need no network, HOME or harness binary.
