# spectrafit-v2-build

Build and test runner. No source code lives here: the workflows fetch it at run time, keep
compiler and test output off this repository, and publish counts only. Results that leave a
runner are encrypted to the owner's key (`keys/results.age.pub`).

| Workflow | Purpose |
|---|---|
| `dev-wheel.yml` | development wheels, on a schedule and by hand |
| `pytest-shards.yml` | a test suite split over parallel runners |
| `run-shards.yml` | a batch of shard jobs, like a job array |
| `gates.yml` | named check gates, one runner each |
| `mutation.yml` | a mutation run split into numbered parts, on demand |
| `core-check.yml` | core's Rust and Python tests at one commit on Linux and macOS, on demand |
| `checks.yml` | shellcheck and bats for `scripts/` |

Inputs and required secrets are documented in each workflow's header.

GitHub pauses scheduled workflows in a public repository after 60 days without activity;
re-enable it in the Actions tab if that happens.
