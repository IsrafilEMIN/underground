# Agent notes

- do not run local tests before a push. push, open the PR, and use its GitHub CI result as the test gate; fix and re-push on failure.
- GitHub runs only the Linux tests on a pull request. right after you open or push one, run `tests/ci local-mac` on this Mac, not as root, at the same time as the GitHub check. it runs the Mac tests and their breaks on the pushed commit and writes the result as one comment on the pull request. a new push needs a new run. it decides itself if only documents changed.
- a pull request is ready only when both are green. once `mac-local` is a required check on GitHub, GitHub blocks a merge while it is missing, pending or failed. keep few pull requests open: update only the next one to merge, then run `tests/ci local-mac` on it right away (or `tests/mac-pr <number>` after pressing Update branch).
- way out when this Mac cannot run the tests: remove `mac-local` from the required checks in the GitHub rules for `main`. agents hold the login that posts this status, so it protects against mistakes, not against a lie.
- the install test (`.github/workflows/install-mac.yml`) is the acceptance test at the end of the refactor. do not ask for it in a pull request, and never run it on this Mac.
