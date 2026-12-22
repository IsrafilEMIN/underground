# Model configuration compiler

Native delivery is the preferred path. The schema 2 export and compiler path remains supported for compatibility.

## Native delivery (preferred)

- Root `models.yml` sets `native: true` and may set `engineFallback` to a safe model id.
- Use `harnesses/omp/config.yml` and `harnesses/omp/models.yml`. Set `modelRoles.dream` in the config file.
- Native files substitute `@UG_ROOT@` and `@ENGINE_MODEL@`.
- The native omp files declare providers, defaults and roles independently; native delivery does not use the schema 2 shared catalog, defaults or exceptions mapping.
- Native binding (`host/lib/engine-binding.rb`) uses `engine_url` in `host/facts` as the sole engine discovery authority. Host binding validates engine-key-bearing providers in legacy, schema 2 and native outputs; project config, arbitrary extensions and same-user processes are outside that guarantee.
- Native staging applies to legacy and schema 2 repositories: `--adopt` previews the migration, and `--accept native-<64hex>` approves the exact reviewed migration by its 64-hex digest, not per file. Upgrade the host before agent-config.
- Native rollback covers in-process write errors while the agent-unpack update lock is held, not power failure, a killed process, or external edits.
- Stale native outputs are never deleted silently: `--adopt` lists `orphan <path>: no longer in compiled output; left in place`, applying warns `orphaned former managed file <path>; left in place because native outputs are never deleted silently`, and the stale file stays in place, no longer tracked in `.ug-config-state.json`. The owner reviews and retires it if necessary before enabling stale behavior.

## Schema 2 compatibility

The schema 2 export and compiler path keeps the existing shared omp model mapping.

### Usage

```text
ruby host/lib/config-compiler.rb --root export --discovered engine.json --placed agent-home [--ug-root absolute]
```

The compiler reads only the committed export tree and explicit `engine.json`; it prints JSON `{files, notices}` on stdout and notices or errors on stderr. It never writes the export or placed tree. `--placed` adds read-only raw and nested YAML/JSON diff notices. `--ug-root` must be absolute and resolves only `@UG_ROOT@/...` paths; other `@NAME@` placeholders fail.

### Models

- `ModelDefaults.new(doc, engine)` takes the `models.yml` document and engine discovery only, as two arguments.
- `models.yml` requires exact keys `schema: 2`, `catalog`, `providers`, `defaults`, and `exceptions`. Catalog keys are `<provider>/<model>` with non-empty unique `efforts` from `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`; omp accepts `minimal..max`. `manual: true` is required for `anthropic`, `openai`, `openai-codex`, and `opencode-go` and forbidden elsewhere. Catalog entries may set positive `contextWindow` and `maxTokens` and non-empty unique `input` values (`text`, `image`); legacy positive `context` is a manual-only alias for `contextWindow` and cannot be combined with it. Strata resolves only `strata/current` from engine `model`, `context`, `maxOutput`, optional `input`; explicit catalog `contextWindow`, `maxTokens`, and `input` override engine values, and context must come from catalog or engine. Catalog limit/input metadata is emitted only into Strata native model entries and never overrides CLI-owned non-Strata settings. Manual entries use catalog metadata only. Nothing is inferred or defaulted: absent optional limits and input resolve nil, and Strata `maxTokens`/`input` are nil unless catalog or engine supplies them.
- omp is not Strata-only: the omp version pinned in `VERSIONS` natively supports built-in `anthropic`, `openai`, `openai-codex`, `opencode-go` and custom openai-compatible `strata`; `claude-agent` remains an allowed literal selector per existing config, but pinned omp has no native `claude-agent` provider and depends on external provider support.
- Routes are `defaults.<slot>` with exact `{model, effort, fallback: [{model, effort}]}` and `exceptions.omp.<slot>` complete replacements with `{model, effort, fallback?, reason}`. Exact model and effort values must exist in catalog and harness effort sets; unknown or unsupported effort fails without clamping, aliases, or silent remapping. Unsupported routes select the first validated declared fallback, otherwise fail.
- Underground holds the dream program; agent-config holds what the dream agent is told, in `dream/*.md`. `ug_dream_export` in `host/lib/sources.bash` lists the answer keys that those files must ask for. Change a key and the program that reads it together.
- `agent-dream` reads its model from `modelRoles.dream` in the placed `.omp/agent/config.yml`, an omp selector such as `anthropic/claude-opus-5-5:medium` (`UG_DREAM_MODEL` overrides), and runs both dream turns on the pinned omp. Native delivery sets `modelRoles.dream` in `harnesses/omp/config.yml`; in schema 2 the omp adapter owns `modelRoles`, so a schema 2 config cannot set it yet. `dream/instructions.md` maps staged `.omp/agent/config.yml` proposals back to `harnesses/omp/config.yml`.

### omp adapter

- **omp** emits `.omp/agent/config.yml` with `modelRoles` selectors and native `retry.fallbackChains` for all omp slots and supported providers, `.omp/agent/models.yml` with only Strata model entries (when a Strata route is present) carrying resolved `contextWindow`, `maxTokens`, and `input`, and `.omp/agent/mcp.json`. It copies non-dot harness assets, themes, extensions, and shared skills; maps shared MCP; emits root `RULES.md` and `WATCHDOG.md` natively at `.omp/agent/` and `.agents/`; and reports other shared instruction paths as unsupported. Overlays conflict on `modelRoles`, `retry.fallbackChains`, `skills.customDirectories`, `contextFiles.extra`, `guard`, and root-backed instructions.
- Shared inputs place `home/` files outside managed targets, root instructions at `.agents/` (with `RULES.md` and `WATCHDOG.md` also native under `.omp/agent/`), skills and extensions for omp. Symlinks, duplicate keys, unknown keys, and placeholder tokens fail; harness dotfiles are skipped. Compiler output is JSON only and changes no placed file.

### Limitations and guards

- Shared guard files in `code/guard` and notices stay installed by setup mode 0444 outside compiled targets and are never rewritten by compilation; stand-in stat output is fixture evidence only, not ownership proof.
- No network access, model calls, or silent drift repair exists. Read-only placed diffs report missing, extra, or changed keys without printing local secret values, name the source file to edit (including root `RULES.md`/`WATCHDOG.md` for omp native copies), and show model-limit changes as `old -> new` with `models.yml` or `engine` provenance.
