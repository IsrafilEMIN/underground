# Links and the agent-side receiver

`UG::Links.new(config).apply(old_links, new_links, check: false)` keeps the link placements in the agent home in step with the protected store. `core/bin/ug-link` is the unprivileged receiver that runs as the agent account.

## Link maps

`old_links` and `new_links` are hashes from a home-relative target path (for example `.config/app`, spaces allowed) to an absolute path inside the protected store (`<folder>/config/current/<path>` for commit entries or `<folder>/config/keys/<name>` for keys). Targets are relative and values are canonical absolute paths, without `.` or `..`, control or format characters, leading or trailing spaces, segments over 255 bytes, or `.git`/`.ug-` segments in any case, and without overlap or duplicate paths after Unicode normalization and case folding. Values must stay inside the store's `current` or `keys` folders; targets may not exist yet when `apply` runs before the `current` switch. `nil` old links mean an empty map.

- `check: true` validates the maps and returns the sorted keys where `old_links[k] != new_links[k]`. It starts no ssh and changes nothing.
- `apply` runs the receiver over ssh on every call, including empty maps. It returns only genuine backup names, `<target>.before-underground`, that this call actually created when an unmanaged file or symlink was moved aside; link creations, repairs, retargets, removals and empty-folder replacements are not returned.
- If an error happens after some links changed, the receiver puts those links back. Places calls `apply(new_links, old_links)` when the `current` switch fails.

## Owner transport

The owner connects only with `BatchMode=yes` to `127.0.0.1` as `account.name`, using an identity file derived from each `account.login_keys` entry by removing `.pub`. SSH runs with `-F /dev/null`, `ForwardAgent=no`, `IdentitiesOnly=yes`, no forwarding, no control socket, strict host key checking and only `ssh-ed25519`. The host key comes only from `<folder>/lib/known_hosts` (a root-owned `127.0.0.1 ssh-ed25519 <base64>` line) while global known hosts are disabled and updates are off. The absolute command is `<folder>/bin/ug-link`; the JSON request goes on standard input. The owner verifies the root-owned `lib` and `bin` files and the known_hosts format before starting ssh, clears the child environment except for `SSH_AUTH_SOCK`, the owner's key agent (so passphrase keys can sign, while no agent is forwarded and no other ssh variables pass). The agent is the inherited `SSH_AUTH_SOCK` or, for a job that launchd starts without it, the launchd agent of the login session (`/var/run/com.apple.launchd.*/Listeners`); only a socket of the owner in a folder that only the owner can open counts, sends stderr to `/dev/null` and caps the child's file size with `rlimit_fsize`. It never reads or writes the agent home directly. A request timeout ends with `124`; ssh failure ends with `69`.

## Receiver checks and behaviour

`ug-link` checks that it runs with real and effective uid equal and not root, that the passwd name and home match the request, that the account owner exists, and that neither the owner home nor an existing `/Users/ugagent` home can be listed from the agent account. It also checks the store root, store and keys folder are real plain folders not owned by the agent and not writable by the agent's effective access (`File.writable?`, which includes ACL checks) or group/other write bits, and that `<store>/current` (when present) is a relative symlink staying in the store and `<store>/keys` is readable and searchable.

In the home it refuses parent symlinks, non-folders, foreign-owned or group/other-writable parents (code `77`), creates missing parent folders `0700`, repairs missing or wrong links, retargets old managed links, removes old managed links that are gone from the map, replaces empty folders with links, and moves an unmanaged file or symlink once to `<target>.before-underground` (refusing if that backup path already exists or collides with a target). Old targets that now hold unmanaged entries are left untouched. All paths are resolved without following symlinks, and temporary symlinks use rename for replacement. Unexpected failures roll back and report `io_error` (exit `1`). The returned `moved` list contains only `<target>.before-underground` names actually created by that call.

## Settings errors and limits

Missing or malformed `account.name`, `account.owner`, `account.folder` or `account.login_keys` end with `78` before ssh. The owner process must have a readable public key file and a readable non-empty private key beside it (or multiple such pairs); ssh adds `-i` for each. Receiver checks do not grant extra rights: all work runs as the agent account, and the receiver refuses `root`. A dangling link target is allowed because new `current` entries appear only after the switch. Links reports safe generic messages only and never includes private paths or receiver text.
