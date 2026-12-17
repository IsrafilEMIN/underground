# Hermes Mobile Gateway

The Hermes Mobile Gateway is the Hermes gateway mobile API served by the `com.underground.agent-hermes` LaunchDaemon through `code/agent-hermes` on the machine's tailnet IPv4 address at port 9120. It signs in with the gateway username and password, is reachable only from loopback and the tailnet, and serves the mobile API only with no browser HTML bundle. Hermes runs on pinned Hermes Agent 1.0.5 with the root-owned `claude-agent` model provider.

## Setup

1. Turn on Tailscale so the machine has a tailnet IPv4 address on a `utun` interface in `100.64.0.0/10`. `agent-hermes` starts the gateway only when it can read that address; without one it logs `no Tailscale IPv4 address on a utun interface; waiting`.
2. Run `host/bin/ug-setup` as the owner, or `host/bin/ug-agent-setup` to repair an existing install. Setup installs root-owned managed `code/hermes/config.yaml` (literal `auth.adopt_external_logins: false`, `security.allow_lazy_installs: false`, `hooks_auto_accept: true` guard hooks, webapp block) before its final policy check, plus pinned Hermes Agent 1.0.5 with pinned uv/Python and the setup extras array (`anthropic`, `web`, `mcp`, `acp`), root-owned `code/claude_model.py` and `code/hermes/underground_hermes.py`, the bundled `claude-agent` provider in pinned `plugins/model-providers/claude-agent`, the `agent-hermes` supervisor/launchd job, and `code/pf.conf` (9120 on loopback and tailnet only). Setup ends by running `code/bin/hermes --ug-check-policy` as `ugagent` with its real `HOME`, `HERMES_HOME` and `HERMES_MANAGED_DIR`; violations print and stop setup with `ug-agent-setup: hermes policy check failed` until fixed and rerun. `code/bin/hermes --ug-check-extras` prints missing pinned-module names and exits nonzero, or is silent; do not enable lazy installs.
3. Keep other Hermes settings in agent-config `harnesses/hermes/config.yaml`; the shared `models.yml` has `default: claude-agent/opus#medium`. `ug-sync` validates the template as a mapping without `dashboard.basic_auth` and renders that default as `model.provider: claude-agent`, `model.default: opus` and `agent.reasoning_effort: medium` (only `claude-agent/<model>` defaults with optional `#effort`, `off` maps to `none`; bad defaults fail sync; without a default the template is copied). Local `dashboard.basic_auth` merges into YAML mode 0600. Keep credentials, base URLs, relay settings and the Nous `claude-subscription-directsdk` plugin out; `.env` and `auth.json` stay local.
4. Set or change the gateway password as `ugagent` in a herdr-core terminal:

   ```sh
   hermes webapp password
   ```

   `hermes webapp password --password-stdin < file` skips the hidden prompt. It writes `dashboard.basic_auth` with username (default `admin`), scrypt `password_hash`, empty `password` and signing `secret`; plaintext is never stored and `ug-sync` keeps the block. On `Hermes policy check failed`, clean credentials under Migration first; `hermes auth list anthropic` and `hermes auth remove anthropic` run while the policy fails.
5. Confirm password, address and health:

   ```sh
   sudo -u ugagent -H /Library/Underground/code/agent-hermes --password-set
   sudo -u ugagent -H /Library/Underground/code/agent-hermes --address
   sudo -u ugagent -H /Library/Underground/code/agent-hermes --healthy
   ```

   `--password-set` exits 0 silently with non-empty `dashboard.basic_auth` `username` and `password_hash` and basic provider enabled, otherwise 1. `--address` prints the tailnet IPv4 address or exits 1 with `agent-hermes: no Tailscale IPv4 address on a utun interface`. `--healthy` silently exits 0 when `http://<address>:9120/api/health` answers, else 1.
6. First password starts the gateway on the next 30-second check. Restart it to apply a changed password or recover a stopped or hung gateway:

   ```sh
   sudo launchctl kickstart -k system/com.underground.agent-hermes
   ```

   The supervisor restarts a gateway hung 120 seconds after start when health fails (logging `gateway is not answering http://<address>:9120/api/health; restarting`) and on tailnet address change; exit 78 logs `gateway exited with status 78` and `gateway exited with a fatal configuration error; stopping` and stops cleanly. Launchd uses `KeepAlive` `SuccessfulExit: false` and `ThrottleInterval` 10; the supervisor trims `/Library/Underground/logs/agent-hermes.log` to its last 256 KiB whenever it exceeds 1 MiB. `sudo launchctl print system/com.underground.agent-hermes` shows the job.

Hermes is installed at `/Library/Underground/hermes/<pin>` with `uv/`, `python/`, `source/` and `venv/`. A root-owned mode 0444 `.installed` marker records the pin, checksums, commit, release, uv and Python pins and `hermes_extras=anthropic,web,mcp,acp`; the extras array supplies each `--extra` flag and that comma-joined marker line. Setup rebuilds when the marker is missing, malformed or does not match (an older install rebuilds Hermes once at the same pin) or when the pin or extras change. A separate root-owned mode 0444 `.launcher` marker (`hermes_launcher=3`) covers `venv/bin/hermes`: when `.installed` matches and only the launcher needs refreshing, setup rewrites the launcher, verifies version and extras, and writes `.launcher` without uv sync. A rebuild reuses the uv cache snapshot at `/Library/Underground/hermes/cache-<pin>` plus its sibling `cache-<pin>.sha256`, outside the versioned pin directory. Setup writes them after uv sync from the agent-owned build cache as root-owned mode 0400 single-link files, and restores the tar into the build cache only after checking both files are root-owned mode 0400 single-link and the tar digest matches `cache-<pin>.sha256`; a missing or mismatched snapshot is ignored, uv sync starts with an empty build cache, and the old snapshot is replaced once the new one is ready. After uv sync, setup deletes the build tree and re-extracts `source/` root-owned from the tarball, so editable installs point at the clean root-owned copy, writes a root-owned mode 0444 `install-stamp.json`, and locks the tree root-owned; on a pin change `ug_prune_pins` removes the old pin directory, `cache-<old-pin>` with its `.sha256`, and other stale entries under `/Library/Underground/hermes`.

## Model provider and policy

Hermes uses only the root-owned Underground `claude-agent` provider, installed root-owned (`root:wheel`, mode 0444) as a bundled model-provider plugin. It needs no `hermes auth` credential, drives pinned unmodified `code/bin/claude` (Claude Code 2.1.332) through root-owned `code/claude_model.py` using the existing `~/.claude` login, defaults to `opus` with effort `medium` (matching `claude-agent/opus#medium`), disables model listing and streaming, and uses `opus` for auxiliary and fallback calls.

`code/claude_model.py` runs `code/bin/claude` non-interactively in one-turn print mode with clean stream-json input/output, `--tools ""`, `--strict-mcp-config`, `--no-session-persistence` (no persistence), `--permission-mode dontAsk`, temporary system prompt and empty settings, and `--effort` when set. A clean environment allowlist drops `ANTHROPIC_*`, `CLAUDE_CODE_OAUTH_TOKEN`, base URLs, relay tokens and proxies; flags disable retries, nonessential traffic, auto-update and implicit reads (auto memory, `CLAUDE.md`, file mentions). With tools, only an inert MCP server `ug` is registered under strict config: it lists the Hermes tool manifest and returns `isError: true` with `Denied: tools are inert; the caller runs them.` for every `tools/call`; Hermes executes returned calls under the guard and approval policy. With no tools MCP is empty. There is no HTTP relay, no Nous `claude-subscription-directsdk` plugin and never `ANTHROPIC_BASE_URL`.

`code/bin/hermes --ug-check-policy` runs `underground_hermes.check_policy()` in pinned Hermes Python: silent exit 0 on pass, or nonzero with `Hermes policy check failed:` and each violation on stderr. It rejects Anthropic/Claude Code OAuth credentials in `~/.hermes/auth.json` pools or `providers` blocks, OAuth or Anthropic token environment/`.env` entries, base URL or relay overrides, config OAuth tokens, Nous or relay plugin references, a provider other than `claude-agent`, and a missing literal `auth.adopt_external_logins: false` in managed config. The launcher checks before Hermes main and refuses normal commands while violations remain; cleanup mode allows only `hermes auth list anthropic` and `hermes auth remove anthropic <row>` (`--version` and `-V` skip the check). `agent-check` relays policy errors; without the launcher it prints `the hermes policy check is unavailable (<code>/bin/hermes is missing); run host/bin/ug-agent-setup as the owner` and, via jq, `~/.hermes/auth.json has Anthropic credential entries; inspect them manually`.

## Migration and credential cleanup

Update Underground first, agent-config second:

1. Update the repo and run `host/bin/ug-setup` as the owner, or `host/bin/ug-agent-setup` to repair. The first setup after this update rebuilds Hermes once at the same pin for the new `.installed` and `.launcher` markers and `cache-<pin>` snapshot. Setup installs managed config with literal `auth.adopt_external_logins: false` first; its final policy check lists remaining violations. Fix and rerun setup if it stopped with `hermes policy check failed`.
2. Clean credentials as `ugagent` in a herdr-core terminal:

   ```sh
   hermes auth list anthropic
   ```

   Because managed config sets `auth.adopt_external_logins: false`, `hermes auth list anthropic` prunes the auto-adopted `claude_code` row automatically. Only if a row is still listed, remove it with its current number:

   ```sh
   hermes auth remove anthropic <row>
   ```

   Use the current `#` shown by that `hermes auth list anthropic` run; rerun the list after each removal and never reuse an old number. Remove any `.env` token lines, base URL/relay overrides, plugin references or `providers` block entries the policy names. Do not delete `~/.claude` or its Claude Code login; `claude-agent` needs it.
3. Update agent-config second: keep shared `models.yml` default `claude-agent/opus#medium` and remove old `model.provider: anthropic`, `model.base_url`, relay or Nous plugin entries from `harnesses/hermes/config.yaml`; keep local `dashboard.basic_auth`. Run `ug-sync` so `~/.hermes/config.yaml` gets `model.provider: claude-agent`, `model.default: opus` and `agent.reasoning_effort: medium`.
4. Run `code/bin/hermes --ug-check-policy` as `ugagent`; it exits 0 silently. Rerun `host/bin/ug-agent-setup` as the owner if setup stopped for policy; otherwise restart the gateway with `sudo launchctl kickstart -k system/com.underground.agent-hermes`.

## Use

- **Address:** enter `http://<address>:9120` in the Hermes mobile app or another Hermes Mobile Gateway client on the same tailnet; `<address>` is printed by `code/agent-hermes --address`. The supervisor runs `hermes gateway run --listen <address>:9120 --external-supervisor` with `HERMES_GATEWAY_EXTERNAL_SUPERVISOR=1`.
- **Password:** sign in with the password from `hermes webapp password` (username `admin` unless `--username` was given); sign-ins end when the password changes or the gateway restarts with a new credential.
- **Tailnet only:** `code/pf.conf` passes TCP port 9120 only on `lo0` and from/to `100.64.0.0/10` and `fd7a:115c:a1e0::/48`, then blocks other inbound port 9120 traffic.
- **Health and troubleshooting:** `code/agent-hermes --healthy` is silent and exits 0 when the health URL answers, else 1. `agent-check` reports service, password, process, listener, health, policy or missing-launcher credential problems. Read `/Library/Underground/logs/agent-hermes.log` for waiting, missing-password, status 78 or health-restart lines; the log keeps its last 256 KiB past 1 MiB. Restart with `sudo launchctl kickstart -k system/com.underground.agent-hermes`, inspect with `sudo launchctl print system/com.underground.agent-hermes`, and fix policy violations as printed.
