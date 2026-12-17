# Hermes Mobile Gateway

The Hermes Mobile Gateway is the Hermes gateway mobile API served by the `com.underground.agent-hermes` LaunchDaemon through `code/agent-hermes`. It serves HTTP on the machine's tailnet IPv4 address at port 9120, signs in with the gateway username and password, and is reachable only from loopback and the tailnet. It serves the mobile API only; no browser HTML bundle is built or served.

## Setup

1. Turn on Tailscale so the machine has a tailnet IPv4 address on a `utun` interface in `100.64.0.0/10`. `agent-hermes` starts the gateway only when it can read that address; without one it logs `no Tailscale IPv4 address on a utun interface; waiting`.
2. Run `host/bin/ug-setup` as the owner, or `host/bin/ug-agent-setup` to repair an existing install. Setup installs the pinned Hermes Agent with the pinned uv and Python and `uv sync --frozen --extra anthropic --extra web --extra mcp --extra acp` (replacing `--extra all`; `cron` and `pty` are core dependencies in Hermes 1.0.5), the root-owned managed config and guard, the `agent-hermes` supervisor and the `com.underground.agent-hermes` launchd job, and loads `code/pf.conf` with port 9120 open only on loopback and the tailnet IPv4 and IPv6 ranges. This changes no SSH or network access.

   The managed `code/hermes/config.yaml` sets `security.allow_lazy_installs: false`, so Hermes does not install missing packages at runtime. `code/bin/hermes --ug-check-extras` checks `anthropic`, `fastapi`, `uvicorn`, `starlette`, `python_multipart`, `mcp`, `httpx2`, `acp`, `ptyprocess` and `croniter` with `importlib.util.find_spec`, prints the names of missing modules to stdout and exits nonzero, or prints nothing and exits 0 when all are present; `agent-check` warns once when it finds missing ones (for example `the installed hermes is missing modules: anthropic; run host/bin/ug-agent-setup as the owner`). To recover, rerun `host/bin/ug-agent-setup` as the owner to reinstall the pinned Hermes; do not enable lazy installs.
3. Keep the Hermes config in agent-config at `harnesses/hermes/config.yaml`. `ug-sync` follows the `.omp/agent` source, validates the template as a YAML mapping without `dashboard.basic_auth`, and places it at `~/.hermes/config.yaml` with no variable expansion or model transforms; the template bytes are copied when no local auth exists, while if `~/.hermes/config.yaml` has a local `dashboard.basic_auth` block, sync merges that block and writes the merged document with YAML serialization as mode 0600 (not byte-preserved). Put `model.default` and the Hermes settings there, not `dashboard.basic_auth`. Run `hermes auth` as `ugagent` for model credentials; `~/.hermes/.env` and `~/.hermes/auth.json` stay local and are not synced.
4. Set or change the gateway password as `ugagent` in a herdr-core terminal:

   ```sh
   hermes webapp password
   ```

   To pass it without the hidden prompt, use `hermes webapp password --password-stdin < file`. The command writes `dashboard.basic_auth` in `~/.hermes/config.yaml` with the username (default `admin`), an scrypt `password_hash`, an empty plaintext `password` and a signing `secret`; it never stores the plaintext password. A later `ug-sync` keeps that block.
5. Confirm the password is set and read the address:

   ```sh
   sudo -u ugagent -H /Library/Underground/code/agent-hermes --password-set
   sudo -u ugagent -H /Library/Underground/code/agent-hermes --address
   ```

   `--password-set` exits 0 when `dashboard.basic_auth` has a non-empty `username` and `password_hash` and `plugins.disabled` does not list the basic provider; a missing hash, only a plaintext `password` or a disabled basic provider exits 1, and it prints nothing either way. `--address` prints the tailnet IPv4 address, or exits 1 with `agent-hermes: no Tailscale IPv4 address on a utun interface`.
6. After setting the first password, the supervisor starts the gateway on its next check (within 30 seconds); no kickstart is needed. To apply a changed password, restart the job:

   ```sh
   sudo launchctl kickstart -k system/com.underground.agent-hermes
   ```

   `agent-check` reports the service missing or stopped, a missing password, a gateway process outside the agent environment or the wrong Hermes binary, or a missing listener on the tailnet address; `sudo launchctl print system/com.underground.agent-hermes` shows the job. The log is `/Library/Underground/logs/agent-hermes.log`.

## Use

- **Address:** in the Hermes mobile app (or another client speaking the Hermes Mobile Gateway API), enter `http://<address>:9120` as the server address on a device connected to the same tailnet, where `<address>` is the value printed by `code/agent-hermes --address` (for example `http://100.101.102.103:9120`). The gateway serves the mobile API only, with no browser HTML bundle. The supervisor runs `hermes gateway run --listen <address>:9120 --external-supervisor` with `HERMES_GATEWAY_EXTERNAL_SUPERVISOR=1`; the managed `code/hermes/config.yaml` sets the literal `webapp.host: 127.0.0.1`, `webapp.port: 9120`, `webapp.enabled: true` and an empty `webapp.public_url`, while the listen address binds the tailnet endpoint.
- **Password:** sign in with the password set by `hermes webapp password` (username `admin` unless `--username` was given). The password is checked locally by Hermes against `dashboard.basic_auth`; sign-ins are signed with its `secret` and end when the password changes or the gateway restarts with a new credential.
- **Tailnet only:** `code/pf.conf` passes TCP port 9120 only on `lo0` and from/to `100.64.0.0/10` and `fd7a:115c:a1e0::/48`, then blocks all other inbound port 9120 traffic. Devices outside the tailnet cannot reach the gateway. If the tailnet address changes, the supervisor stops the old gateway and restarts it on the new address; read the new address with `--address`.
- **Troubleshooting:** check `/Library/Underground/logs/agent-hermes.log` for `no Tailscale IPv4 address on a utun interface; waiting` or `webapp password is not set; run hermes webapp password as the agent user`. If the mobile API does not answer, check `--password-set`, `--address`, the launchd job and the `agent-check` warning; restart with `sudo launchctl kickstart -k system/com.underground.agent-hermes`.
