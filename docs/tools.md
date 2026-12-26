# The tool list, the wish and the result

A config repo names the tools of a Mac in `tools.yml` at its top. `ug-sync` checks the list, hands the wish to the root service, and reads the result. This works for any config repo: the one with the target `.omp/agent` in `~/.local/share/underground/sources`.

## `tools.yml` (format 1)

```yaml
format: 1
tools:
  - name: gh
    version: 2.103.3
    kind: zip
    url: https://example.invalid/gh_2.103.3_macOS_arm64.zip
    sha256: 64 lowercase hex digits
    program: bin/gh
    strip: 1
    test: [--version]
    test_seconds: 15
```

| Field | Rule | Default |
|---|---|---|
| `name` | `^[a-z0-9][a-z0-9._-]{0,63}$`, once in the list, not `result.json` or `install.log` (the store has files with these names) | must be given |
| `version` | `^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$`, not `latest`, not `current`; text, so quote `"1.10"` | must be given |
| `kind` | `bin`, `tar`, `tar.gz`, `zip` (macOS only) | `bin` |
| `url` | starts with `https://`, no spaces or control characters, at most 2000 characters | must be given |
| `sha256` | 64 lowercase hex digits | must be given |
| `program` | plain relative path, no `.` or `..` part | the name |
| `strip` | `0` or `1`; `1` not with `bin` | `0` |
| `test` | 1 to 20 words, text without control characters, each at most 200 characters | `[--version]` |
| `test_seconds` | 1 to 120 | `15` |

The list may hold at most 100 tools. An unknown field, a wrong type or a second entry with the same name makes the whole list invalid. An invalid list gives one problem, `tools-invalid`, with a message that names the entry and the field and never a value of the list. The old wish stays and the rest of the config repo is still delivered.

`tools.yml` is not placed in the agent's `.omp/agent` folder.

## The wish: `<wish_dir>/tools.json`

`wish_dir` is in `host/facts`: `/Library/Underground/wish`, owner of the Mac, mode 755. Only the owner writes there.

`ug-sync` writes the wish to a temporary file in the same folder and then renames it, mode 644, at most 256 KB, and only when the content changes. All fields are there, defaults filled in, tools in the order of the list:

```json
{"format": 1, "commit": "40 hex digits of the config repo",
 "tools": [{"name": "gh", "version": "2.103.3", "kind": "zip", "url": "https://...",
            "sha256": "...", "program": "bin/gh", "strip": 1, "test": ["--version"], "test_seconds": 15}]}
```

- No config repo, or a config repo that never had a `tools.yml`: no wish is written.
- `tools.yml` was deleted: a wish with an empty list. Nothing is removed or switched.
- Invalid list: the old wish stays, problem `tools-invalid`.
- A missing or unusable wish folder while there is a list to write: problem `wish-missing`.

## The result: `<tools_dir>/result.json`

`tools_dir` is in `host/facts`: `/Library/Underground/tools`, owner root, mode 755. The root service writes the result with one rename, mode 644, after each tool:

```json
{"format": 1, "commit": "the commit of the wish", "at": "2026-12-26T04:00:00Z", "state": "done",
 "tools": [{"name": "gh", "version": "2.103.3", "exit": 0, "text": ""}]}
```

- `state` is `working` until every tool of this wish had its turn, then `done`; `refused` if the wish itself breaks a rule, with `tools` empty and `text` at the top saying why.
- `exit` is the exit code of the installer, `text` its last line, printable characters only, at most 300.

`ug-sync` reads the result as data from root and uses it only when its `commit` is the commit of the wish. The problem ids and what solves them are in `docs/sync.md`. A tool with exit 0 gives one status fact `tool <name>` with the version as its text.
