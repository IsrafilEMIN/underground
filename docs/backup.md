# Backup

The nightly backup saves two parts in one restic repo: the agent home (tag `ug-agent`) and the Carly folder of the owner (tag `ug-carly`). Each part has its own snapshots and its own retention.

Restore the newest Carly folder into `~/carly-restored`, as the owner, while the backup server is awake:

```bash
cd "$HOME/.local/share/underground" &&
  RESTIC_PASSWORD_FILE=backup/password "$(ls -t restic/*/restic | sed -n 1p)" \
    -r "$(sed -n 's/^repo=//p' backup/config)" restore latest --tag ug-carly --target "$HOME/carly-restored"
```
