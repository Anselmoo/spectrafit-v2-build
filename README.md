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
| `wheel-systems.yml` | the jobs of the downstream project's own test workflow at one commit, or its wheel job only, on demand; `scripts/py/commit_gate.py` then says whether that commit has passed |
| `tests-systems.yml` | the downstream project's test suite at one commit on Windows and macOS, on demand |
| `install-systems.yml` | one published version of the downstream project installed with pip on Linux, macOS and Windows, on demand |
| `speed.yml` | core's speed next to its last release, lmfit and SciPy, under neutral letters, on demand; `cases: hard` uses difficult fits made on the spot |
| `checks.yml` | shellcheck and bats for `scripts/` |
| `review.yml` | a review of each pull request by Claude; it advises and blocks no merge |

Inputs and required secrets are documented in each workflow's header.

GitHub pauses scheduled workflows in a public repository after 60 days without activity;
re-enable it in the Actions tab if that happens.

## What a speed run compares

All programs get the same data, start values and bounds, and the same compiled special
functions (`same_problem` in `scripts/py/speed_worker.py`). Robust fits, tied parameters and
global searches are left out, because not every program solves the same problem there. Each
program keeps its default tolerances and its own derivatives: exact in core, estimated in
lmfit and SciPy. So a ratio says how long a user waits, not which solver is better.

## Reading a speed run

The rule of the standard comparison is in `scripts/py/speed_eval.py` and is part of the commit that ran.
Read the result before you open the names:

```bash
age -d -i <identity> result.age | tar -xz        # result.txt and result.json, letters only
shasum -a 256 result.json                        # equals the line in the log of `evaluate`
age -d -i <identity> -o names.json names.age
python3 -I scripts/py/speed_names.py reveal result.json names.json
```

`reveal` fails when the run does not show, within the margin of the rule, that each program
entered twice equals itself; such a run proves nothing.

With `cases: hard` the result first counts, per family, who solved the fits: finished within the
limit, not above the chi-square of the true parameters, and no program found a better minimum. Times are compared only where both did.
The families and their numbers are in `scripts/py/speed_hard.py`, the rule is in
`scripts/py/speed_hard_eval.py`.
