# Agent notes

- do not run local tests before a push. push, open the PR, and use its GitHub CI result as the test gate; fix and re-push on failure.
- GitHub runs only the Linux tests on a pull request. the background service `com.underground.mac-ci` on this Mac looks for new pushes every minute, runs the Mac tests and their breaks on the pushed commit, and writes the result as one comment and the commit status `mac-local` on the pull request. do not start that run by hand. it skips drafts and forks. It runs the required Mac tests even when only documents change; an operator may set `UG_SKIP_DOCS=1` for an explicit recorded skip (exit 66, never a pass).
- when no `mac-local` status appears a few minutes after a push, read `/Library/Underground/logs/mac-ci.log` and report the cause. `tests/mac-pr <number>`, not as root, is only the manual fallback.
- a pull request is ready only when both are green. once `mac-local` is a required check on GitHub, GitHub blocks a merge while it is missing, pending or failed. keep few pull requests open: update only the next one to merge; the service tests the new commit.
- way out when this Mac cannot run the tests: remove `mac-local` from the required checks in the GitHub rules for `main`. agents hold the login that posts this status, so it protects against mistakes, not against a lie.
- the install test (`.github/workflows/install-mac.yml`) is the acceptance test at the end of the refactor. do not ask for it in a pull request, and never run it on this Mac.
