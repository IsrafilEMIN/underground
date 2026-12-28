# Backup

The nightly backup saves two parts in one restic repo: the agent home (tag `ug-agent`) and the Carly folder of the owner (tag `ug-carly`). Each part has its own snapshots and its own retention.

Restore the newest Carly folder into `~/carly-restored`, as the owner, while the backup server is awake:

```bash
cd "$HOME/.local/share/underground" &&
  RESTIC_PASSWORD_FILE=backup/password "$(ls -t restic/*/restic | sed -n 1p)" \
    -r "$(sed -n 's/^repo=//p' backup/config)" restore latest --tag ug-carly --target "$HOME/carly-restored"
```

## Account transfer and retirement review

From the checkout, supply one private JSON object on standard input.
Keep it outside the checkout. Record login references, never credentials
or sessions. See `tests/retire-check.rb` for a synthetic example.

```bash
core/bin/ug-retire-check inventory < "$HOME/private/transfer.json" &&
core/bin/ug-retire-check restore < "$HOME/private/transfer.json" &&
core/bin/ug-retire-check retire < "$HOME/private/transfer.json"
```

Each stage includes the previous checks. A pass means the supplied records
meet the rules. The checker cannot authenticate evidence or owner consent.
It does not scan the Mac, copy data, run a restore or change either account.
Use integer Unix seconds for times and JSON `true` for confirmed checks.

1. **Inventory.** Collect unique `observed` names from the host, not the
   backup rules. Include hidden files, links and targets, other volumes,
   owner storage, jobs, login references, pending work and rollback inputs.
   Check models.db, Tern and Carly separately. Confirm `census_complete`
   only when all locations are accessible and accounted for.
   Match each name to one record in `items`. Cover all five `group` values:
   `identity`, `installation`, `files`, `clients`, `workflows`.
   Give each record a `name`, `group`, `owner`, `source`, `destination`,
   `bytes` (nonnegative integer), `sha256` (64 lowercase hex digits),
   `mode` (such as `"0600"`), `consumers` (nonempty list of names),
   `verification` and `rollback`. Use `method` of `copy`, `recreate` or
   `exclude`. For exclusions add `reason`, `replacement` and
   `replacement_verified` after checking the replacement.
   Stop writers for the final copy, preserve originals, use separate logins
   and allow only one active job and writer per service. Record these as
   `consistent_copy`, `originals_intact`, `separate_logins` and `single_writer`.
2. **Restore.** Record the exact final `backup` with `sha256`, `verified_at`,
   `encrypted`, `protected` (outside agent control) and `independent`
   (not a same-volume clone). Measure `free_bytes` and `required_bytes`
   before extraction. Include both in `restore` with the same `sha256` and
   `accepted_at`. Confirm `fresh_root`, `original_absent` (no old account,
   home or live source), `launches_disabled` and `reauthorization_required`.
   Check mapped owners and modes (`metadata_matches`), reopen stores with
   matching programs and compare committed work (`stores_reopened`), then
   test real workflows including linked dependencies (`workflow_passed`).
3. **Retire.** Record `old_account`, successful `handovers` as a list of
   times, and `inactive_since` for the current uninterrupted shutdown.
   Confirm `switch_complete` and `independent_operation` without old paths,
   users or launch jobs. Verify the backup at or after the last handover.
   Keep the old account intact for 30 full days from the later of shutdown
   and last handover. Extend the hold until `unresolved_failures` is an
   empty list. The date is for review only. After the hold and restore
   acceptance, obtain explicit owner `approval` with `action` set to `remove`,
   `account` matching the old account, the backup `sha256` and `approved_at`.

 Exit 0 means passed, 64 means incorrect usage, 76 means insufficient
 evidence, 77 means a metadata mismatch and 1 means a failed workflow.

## Read-only inventory and isolated restore check

`core/bin/ug-inventory` reads supplied locations without writing, moving,
copying or removing anything. It records data, jobs and customizations with
their SHA-256 hashes, modes, sizes and owners. A root contains `data/`,
`jobs/` and `customizations/` folders, or pass all three with `--data`,
`--jobs` and `--customizations`. Hidden items and links are included; links
are hashed by their target text and never followed. Keep the output private.

```bash
core/bin/ug-inventory scan --root /path/to/account-export \
  --inactive-since 1780000000 --now 1781000000 --json > private/inventory.json
core/bin/ug-inventory verify --manifest private/inventory.json \
  --root /path/to/isolated-restored --evidence private/restore.json --json
core/bin/ug-inventory retire --manifest private/inventory.json \
  --root /path/to/isolated-restored --evidence private/restore.json --json
```

`scan` returns `complete: true`, `preserve: true`, the sorted items, counts,
`manifest_sha256`, `inactive_since`, `hold_until` (30 days after inactive)
and `hold_active`. It never deletes an inactive item or account; after the
hold the result is still review only. An absent or unreadable location is
`incomplete inventory` (exit `76`).

`verify` reads the manifest and restore evidence without changing either
tree. The evidence object has the same `backup` and `restore` fields as
`ug-retire-check`, plus `manifest_sha256` (the exact manifest digest) and
`inactive_since` (matching the manifest when present). It checks the same
independence, restore acceptance, free-space, metadata and workflow rules as
`ug-retire-check restore`, requires `required_bytes` to cover the manifest's
file bytes, and compares every restored item's kind, size, hash, mode, owner
mapping and link target with the manifest. Use `restore.target_owner`
(`"uid:gid"`) when ownership is mapped to the intended user. Missing or
changed restored content is `metadata mismatch` (exit `77`). It never
restores, copies or writes the target.

`retire` performs the same manifest and isolated restore checks, then applies
the 30-day hold from the later of `inactive_since` and the last handover,
requires an empty `unresolved_failures` list, a backup verified at or after
the last handover, and explicit owner `approval` for `remove` as in
`ug-retire-check retire`. A complete result exits `0` with `state: "review"`,
`owner_review: true`, `remove: false` and `preserve: true`. It reports a
review only and never removes, moves or copies an account, file or backup.
Errors with `--json` print one safe object with `ok: false`, `code`, `id`,
`text`, `action` and `exit`; paths, contents and secrets are left out.
