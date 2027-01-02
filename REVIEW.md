# Review rules

What a reviewer needs to know about this repository. It builds and tests projects whose source is
partly private, on public runners. The purpose of each workflow stands in `README.md`.

## What must never become public

- Logs here are public. Compiler output, test output, test names, file names and source of the
  private project may not reach a log, a step summary, an artifact name or an annotation. Allowed
  are counts, exit codes and neutral names of jobs. Report every new path by which more gets out.
- Results leave a runner only encrypted to `keys/results.age.pub`. Report a file that is uploaded
  before it is sealed, or a step that still uploads when sealing has failed.
- A secret is given only to the step that needs it, never to a step that runs fetched code. Report
  a wider permission, or `pull_request_target`.

## What a wrong "green" costs

- A commit becomes public only after a yes of `scripts/py/commit_gate.py`. A job that was skipped,
  cancelled, lost or never started may not count as passed, nor may a test file that did not load.
- A form the scripts do not know has to be refused, not guessed.

## Known and intended

- The logic lives in `scripts/` and is tested with bats; workflows stay thin.
- Shell scripts also run under bash 3.2, the one of macOS.
- Actions and downloaded programs are pinned, by commit or by SHA-256. Report one that is not.
