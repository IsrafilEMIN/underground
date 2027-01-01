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
migrate/ug-retire-check inventory < "$HOME/private/transfer.json" &&
migrate/ug-retire-check restore < "$HOME/private/transfer.json" &&
migrate/ug-retire-check retire < "$HOME/private/transfer.json"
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
   `accepted_at`. Optional `backup.source_volume` and `restore.target_volume`
   names must differ; an equal pair, or `backup.same_volume: true`, is
   refused as not independent. Confirm `fresh_root`, `original_absent` (no
   old account, home or live source), `launches_disabled` and
   `reauthorization_required`. Check mapped owners and modes
   (`metadata_matches`), reopen stores with matching programs and compare
   committed work (`stores_reopened`), then test real workflows including
   linked dependencies (`workflow_passed`).
3. **Retire.** Record `old_account`, successful `handovers` as a list of
   times, and `inactive_since` for the current uninterrupted shutdown.
   Confirm `switch_complete` and `independent_operation` without old paths,
   users or launch jobs; `rehearsal: true` marks an isolated rehearsal and
   is refused as an incomplete switch. Verify the backup at or after the
   last handover. Keep the old account intact for 30 full days from the
   later of shutdown and last handover. Extend the hold until
   `unresolved_failures` is an empty list. The date is for review only.
   After the hold and restore acceptance, obtain explicit owner `approval`
   with `action` set to `remove`, `account` matching the old account, the
   backup `sha256` and `approved_at`. A missing approval is refused with
   exit `2` and an explicit owner approval request; other approval mistakes
   stay insufficient evidence (`76`).

 Exit 0 means passed, 64 means incorrect usage, 76 means insufficient
 evidence, 77 means a metadata mismatch, 2 means explicit owner approval is
 needed and 1 means a failed workflow.

## Offline inventory, isolated restore copy and retirement review

`migrate/ug-migrate account` never removes or overwrites data. It reads supplied
locations and records data, jobs and customizations with their SHA-256
hashes, modes, sizes and owners. A root contains `data/`, `jobs/` and
`customizations/` folders, or pass all three with `--data`, `--jobs` and
`--customizations`. Hidden items and links are included; links are hashed by
their target text and never followed. `scan`, `verify` and `retire` only
read; `restore` copies into a brand-new absent target and never changes the
source. Keep the output private.

```bash
migrate/ug-migrate account scan --root /path/to/account-export \
  --inactive-since 1780000000 --now 1781000000 --json > private/inventory.json
migrate/ug-migrate account verify --manifest private/inventory.json \
  --root /path/to/isolated-restored --evidence private/restore.json --json
migrate/ug-migrate account restore --manifest private/inventory.json \
  --source /path/to/account-export --target /path/to/new-isolated-restored \
  --evidence private/restore.json --json
migrate/ug-migrate account return --manifest private/inventory.json \
  --source /path/to/old-snapshot --newer /path/to/new-account \
  --held /path/to/held-newer --target /path/to/restored-old \
  --evidence private/restore.json --json
migrate/ug-migrate account retire --manifest private/inventory.json \
  --root /path/to/isolated-restored --evidence private/restore.json --json
```

`scan` returns `complete: true`, `preserve: true`, the sorted items, counts,
`manifest_sha256`, `inactive_since`, `hold_until` (30 days after inactive)
and `hold_active`. The manifest has exactly `format`, `program`, `command`,
`ok`, `state`, `complete`, `categories`, `items`, `summary`,
`inactive_since`, `hold_until`, `hold_active`, `preserve` and
`manifest_sha256`; a missing, extra, changed or malformed manifest is
refused before any compare (`metadata_mismatch`, exit `77`; missing or
symlinked manifest, exit `76`). `--data`, `--jobs` and `--customizations`
name the three roots separately and produce the same manifest as `--root`.
A symlinked or unreadable root is `incomplete inventory` (exit `76`), a
special file is `unsafe` (exit `77`), and bad options are `usage` (exit
`64`). It never deletes an inactive item or account; after the hold the
result is still review only. The host account manifest gate
(`ug-retire-check inventory`) still requires every observed name, including
hidden stores, links and other-volume data, to have a record and every
exclusion a proven replacement.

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

`space` compares a retained account root (`--old`) with a snapshot root
(`--snapshot`) by content block and reads only. It reports
`old_logical_bytes`, `snapshot_logical_bytes`, `logical_bytes`,
`shared_bytes`, `old_only_bytes`, `snapshot_only_bytes`, `additional_bytes`,
`recoverable_bytes`, `combined_bytes` and block counts. Shared storage is
counted once by underlying file identity (hard links and shared storage),
not by equal content hashes in separate copies; additional space is only
blocks new to the snapshot, and space recoverable after releasing the old
account excludes shared blocks still needed by the snapshot.

`snapshot` creates a verified snapshot copy from `--source` into a new
absent `--target`, using `--previous` as the verified existing snapshot and
measuring shared and additional blocks against it. It checks free space
(`--free-bytes` for an offline observation, otherwise the target filesystem)
against `additional_bytes` before creating anything; insufficient space is
`free_space` (exit `76`) and leaves no partial snapshot. A pass reports
`snapshot_created`, `target_verified`, `previous_preserved`,
`additional_bytes`, `shared_bytes` and `free_bytes`; the source and previous
snapshot stay untouched.

`restore` copies the manifest content from a matching `--source` root, or
from a compact archive with `--archive`, into a
brand-new absent `--target` root; `--now` defaults to the current time. It
validates the manifest and restore evidence, requires `required_bytes` to
cover the manifest's file bytes, measures destination free space (`--free-bytes`
supplies an offline observation) against `required_bytes` before creating
anything, and preflights the source against the manifest. It copies into a private
sibling staging folder in chunks, verifies the staged restore and the
source, and publishes the target only after both pass; any failure removes
the staging folder and leaves no partial target. It refuses an existing
target (`target_exists`, exit `76`), overlapping source and target paths
(`unsafe_restore`, exit `76`), insufficient space (`free_space`, exit `76`),
a changed source or metadata mismatch (`metadata_mismatch`, exit `77`) and
inaccessible locations (`incomplete`, exit `76`). `verify` applies the same
space check. It never moves, deletes or overwrites the source or an existing
target; the restored target verifies from the manifest and evidence alone,
without the old source path. A pass exits `0` with `restored: true`,
`restore_accepted: true`, `target_verified: true`, `source_preserved: true`,
`preserve: true`, `remove: false`, `manifest_sha256`, `backup_sha256`,
`items`, `bytes` and `hold_until` / `hold_active` for the 30-day inactive
hold. A compact recovery copy is optional and never replaces the original
until an isolated restore of the exact final backup is accepted; the
original stays intact until owner approval. After the hold it is still
review only and never removes anything.

`compact` requires restore evidence accepted for the exact manifest and
backup; before acceptance it refuses `restore_not_accepted` (exit `76`)
without writing anything. After acceptance it writes an optional gzip tar
recovery copy to the new absent `--target`, keeps the original intact and
reports `compact_copy: true`, `compact_accepted: false`,
`replace_original: false`, `approval_required: true`,
`original_preserved: true`, the archive size and digest and the hold
fields. It never replaces the original or accepts the compact copy without
an independent restore and owner approval. `restore --archive <file>`
restores that compact archive without the old source root, then verifies
the new target.

Both account and archive restore accept optional `restore.reauthorization`
evidence with nonempty `credential_references`,
`credential_values_copied: false`, `session_copied: false` and
`old_account_preserved: true`. Referenced logins are never copied or
reactivated; missing flags or copied values/sessions refuse `unsafe_restore`
(exit `76`). Repeated renewable credential references are refused as a
`metadata_mismatch` (exit `77`) so one login is not reused across accounts.
A pass reports `account_restore: true`, `archive_restore` true for an
archive, `reauthorization_required: true` and the reference count, never
credential values or sessions. `ug-retire-check restore` applies the same
rule.

Restore gate commands inspect copied `journal.jsonl` files in the restored
or source tree (including `*.journal.jsonl`) as UTF-8 JSON lines. An
unterminated last line, a line without its newline, a blank or non-JSON line
refuses `torn_journal` (`torn journal`, exit `1`, action `recopy at a
consistent boundary`); a valid journal is unchanged.

`return` (also `restore --newer <new-account> --held <copy>`) compares the
new account with the old snapshot manifest before restoring the old snapshot
into a new absent `--target`. If newer work exists and no separate `--held`
copy is supplied or already preserves it, it refuses `newer_work` (`newer
work`, exit `76`, action `copy newer work separately before return`) without
creating anything. When `--held` is a new path, return copies the newer
account there separately and verifies it; an existing preserved held copy is
left untouched. Return then restores and verifies the old copy and verifies
the held newer copy, reporting `return_gate`, `restored_old_copy`,
`held_newer_copy`, `newer_work_preserved`, `newer_work_preserved_separately`,
`newer_source_preserved`, `no_merge`, `merged: false` and `remove: false`.
It never merges the newer copy into the old copy and never removes either
copy or the sources. Restore evidence may include optional
`restore.newer_work` with `present`, `preserved_separately` and `merged`
booleans; `ug-inventory` and `ug-retire-check restore` refuse unpreserved
newer work (`newer_work`, exit `76`) and merged newer work (`unsafe_restore`,
exit `76`).

`maintenance` installs no live timer. `prepare` and `request` only report
`timer_prepared`, `timer_requested`, `timer_installed: false`,
`approved: false`, `auto_install: false`, `removal_automatic: false` and
`remove: false`, and write no file or job. `install` without owner approval
is refused (`owner_approval`, exit `76`). `tick` (with `--manifest`,
`--evidence`, `--root` and optional `--old-account`, `--final-backup` and
`--snapshot` observations) exits `0` with `state: "review"` or `"held"`,
`remove: false`, `removed: false`, `deleted: false`, `timer_installed: false`
and `removal_automatic: false`; old account, final backup and snapshot stay
unchanged even after the hold or with owner approval. No maintenance timer
is installed automatically or without owner approval.

`retire` performs the same manifest and isolated restore checks, then applies
the 30-day hold from the later of `inactive_since` and the last handover;
the exact boundary is allowed once `now` reaches the hold time. It requires
an empty `unresolved_failures` list, a backup verified at or after the last
handover, and explicit owner `approval` for `remove` as in
`ug-retire-check retire`. `retire` also scans the restored root files and
ingested item records for the old account path, user and old launch labels;
an old dependency refuses `old_dependency` (exit `76`). A complete result
exits `0` with `state: "review"`, `owner_review: true`, `remove: false`,
`preserve: true`, `hold_active: false` and `hold_until` as the review time. A scheduled maintenance or expiry check
still deletes nothing: missing approval or unresolved failures keep the
refusal and leave the old account, final backup and snapshot untouched. It
reports a review only and never removes, moves or copies an account, file or
backup.
Errors with `--json` print one safe object with `ok: false`, `code`, `id`,
`text`, `action` and `exit`; paths, contents and secrets are left out.
