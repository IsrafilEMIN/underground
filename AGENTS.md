# Agent notes

- do not run local tests before a push. push, open the PR, and use its GitHub CI result as the test gate; fix and re-push on failure.
- pull requests run only the Linux tests on GitHub. after the push, run `tests/ci local-mac` on the pushed commit on this Mac, not as root, and put the commit, counts and result in the PR text. the install test (`.github/workflows/install-mac.yml`) runs on a GitHub Mac each Monday or by hand; never run it on this Mac.
