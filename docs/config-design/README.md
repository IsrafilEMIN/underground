# Model configuration compiler

## Usage

```text
ruby host/lib/config-compiler.rb --root export --discovered engine.json --placed agent-home [--ug-root absolute]
```

The compiler reads only the committed export tree and explicit `engine.json`; it prints JSON `{files, notices}` on stdout and notices or errors on stderr. It never writes the export or placed tree. `--placed` adds read-only raw and nested YAML/JSON diff notices. `--ug-root` must be absolute and resolves only `@UG_ROOT@/...` paths; other `@NAME@` placeholders fail.

## Models and profiles

- `ModelDefaults.new(doc, engine)` takes the `models.yml` document and engine discovery only, as two arguments.
- `models.yml` requires exact keys `schema: 2`, `catalog`, `providers`, `defaults`, and `exceptions`. Catalog keys are `<provider>/<model>` with non-empty unique `efforts` from `none`, `minimal`, `low`, `medium`, `high`, `xhigh`, `max`; harness effort sets are `omp` `minimal..max`, OpenCode `none..max`, and `claude` `low..xhigh`. `manual: true` is required only for `anthropic`, `openai`, `openai-codex`, and `opencode-go`, and only manual entries may set positive `context`; `strata` and `claude-agent` reject `context`. Strata resolves only `strata/current` through engine metadata (`model`, `context`, `maxOutput`, optional `input`); manual entries supply context only, never output or input; `claude-agent` keeps context and output nil because the stock CLI owns them. Nothing is inferred or defaulted.
- Harness providers are `omp`: `strata`, `claude-agent`, `anthropic`, `openai`, `openai-codex`, `opencode-go`; OpenCode: `strata`, `claude-agent`, `openai`, `opencode-go`; `claude`: `claude-agent` only. omp is not Strata-only: pinned omp 19.4.10 natively supports built-in `anthropic`, `openai`, `openai-codex`, `opencode-go` and custom openai-compatible `strata`; `claude-agent` remains an allowed literal selector per existing config, but pinned omp has no native `claude-agent` provider and depends on external provider support.
- Routes are `defaults.<slot>` with exact `{model, effort, fallback: [{model, effort}]}` and `exceptions.<harness>.<slot>` complete replacements with `{model, effort, fallback?, reason}`. Exact model and effort values must exist in catalog and harness effort sets; unknown or unsupported effort fails without clamping, aliases, or silent remapping. Unsupported routes select the first validated declared fallback, otherwise fail.
- Profiles have `default` and `agents`. Allowed agent fields are `request`, `system`, `description`, `mode`, `hidden`, `color`, `steps`, `disabled`, and `permissions`; profiles own identity, prompts, modes, delegation (last-match), and permissions only, never model, effort, or fallback. No new agentMode enforcement is added.
- Preserved OpenCode assignments: `main` `claude-agent/opus` `medium`; `orchestrator` `openai/gpt-6.3-astra` `medium`; `worker`/`reviewer`/`general` `opencode-go/deepseek-v4.1-flash` `max`; `explore` `opencode-go/deepseek-v4.1-flash` `high`; `general` and `explore` are model overrides only. `exceptions.omp.<slot>` covers the 11 genuine omp slots (`main`, `slow`, `advisor`, `plan`, `task`, `smol`, `commit`, `tiny`, `memory`, `vision`, `web`) as complete Strata replacements at `xhigh` with reasons; `dream` is excluded.
- Shared `defaults.dream` `claude-agent/opus` `medium` compiles to `.config/opencode/dream-model`; `agent-dream` reads that file as the OpenCode dream-driver model, not `omp` `modelRoles.dream`. OpenCode is the dream driver; omp fallback runs only when `opencode` is missing. `dream-prompt.md` maps staged `.omp/agent/config.yml` proposals back to `harnesses/omp/config.yml`.
- Claude keeps the unmodified pinned stock CLI and existing agent login only. No subscription tokens, API keys, custom headers, relays or base URLs, auth overrides, proxies, wrappers, or extra settings, hooks, tools, MCP servers, slash commands, or session persistence are injected.

## Adapters

- **omp** emits `.omp/agent/config.yml` with `modelRoles` selectors and native `retry.fallbackChains` for all omp slots and supported providers, `.omp/agent/models.yml` with only Strata model entries (when a Strata route is present), and `.omp/agent/mcp.json`. It copies non-dot harness assets, themes, extensions, and shared skills; maps shared MCP; and reports shared instructions as unsupported. Overlays conflict on `modelRoles`, `retry.fallbackChains`, `skills.customDirectories`, `contextFiles.extra`, and `guard`.
- **claude** emits `.claude/settings.json` with primary `model` and `effortLevel`, preserves other overlay settings, copies `.claude/CLAUDE.md` rule imports or a supplied `CLAUDE.md`, and copies skills, agents, and commands. Overlays conflict on `model`, `effortLevel`, `fallbackModel`, `apiKeyHelper`, `guard`, and forbidden env auth/base/model keys. Shared instructions, skills, and MCP are reported unsupported; Claude emits no runtime fallback chain.
- **OpenCode** emits `.config/opencode/opencode.jsonc`, raw `cli.json`, skills, agents, commands, and plugins. Compiler owns `instructions`, `skills`, `mcp`, `agents`, `default_agent`, `model`, and `providers`; overlays setting those keys conflict. Root `model` is the default profile agent's `provider/model#effort`; each profile agent uses its own `provider/model#effort`. `providers.strata` declares only the `local` slot model with engine context/output/input. OpenCode has no native cross-model fallback and only retries, so fallback lists emit a notice and no runtime chain.
- Shared inputs place `home/` files outside managed targets, root instructions at `.agents/`, skills for omp/claude, and extensions for omp. Symlinks, duplicate keys, unknown keys, and placeholder tokens fail; harness dotfiles are skipped. Compiler output is JSON only and changes no placed file.

## Limitations and guards

- Shared guard files in `code/guard` and notices stay installed by setup mode 0444 outside compiled targets and are never rewritten by compilation; stand-in stat output is fixture evidence only, not ownership proof.
- No network access, model calls, runtime fallback for Claude or OpenCode, or silent drift repair exists. Read-only placed diffs report missing, extra, or changed keys without printing local secret values.
