# Agent notes

- do not run local tests before a push. push, open the PR, and use its GitHub CI result as the test gate; fix and re-push on failure.
- pull requests run only the Linux tests on GitHub. after the push, run `tests/ci local-mac` on the pushed commit on this Mac, not as root, and put the commit, counts and result in the PR text. the install test (`.github/workflows/install-mac.yml`) runs on a GitHub Mac each Monday or by hand; never run it on this Mac. it also runs the breaks of the Mac tests.
- `ug-setup` runs the Mac tests, without their breaks, before it installs anything. when the owner says that ug-setup failed, read the newest folder in `/Library/Underground/status/setup-tests` (before the first install: `/Users/Shared/underground-setup-tests`; the message names the folder): `summary`, then `failures` and `errors`, then `log`. `--skip-tests` is only for a wrong test.
- keep `tests/ci local-mac` as a check before the merge until the owner's ug-setup has passed these tests once.
