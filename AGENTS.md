# Agent notes

- do not run local tests before a push. push, open the PR, and use its GitHub CI result as the test gate; fix and re-push on failure.
- keep one-time migration or cleanup code out of the PR. put it in a kit outside the repo, and give the owner a runbook to run it.
