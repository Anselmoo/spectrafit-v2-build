"""Say whether one commit of the downstream project has passed its checks in this repository.

Usage:
    python commit_gate.py --source REPOSITORY --commit SHA --tools SHA --jobs-run ID
        (--tests-run ID | --own-jobs-only) [-- COMMAND...]

It answers ``YES`` (exit code 0) only if all of this holds, and ``NO`` with every reason (exit
code 1) otherwise:

- the runs were started for exactly the commit SHA, have ended well, and used the workflows and
  scripts of the commit TOOLS of this repository, the one that was reviewed, and not those of some
  other branch
- the run JOBS of ``wheel-systems.yml`` was started with all jobs, and has a passed job for each run
  that the test workflow of this commit needs. They are worked out here from the commit in
  REPOSITORY (`wheel_job.runs_of`) and not taken from the run
- the run TESTS of ``tests-systems.yml`` has a passed job for every part on both systems. There is
  no list of accepted failures. ``--own-jobs-only`` leaves this run out, and the answer says so

With ``-- COMMAND...`` the command is run after a YES and never otherwise; its exit code is then the
one of this program. So a step that makes the commit public can be put behind the question.

Runs are only read, with ``gh``. A run that was repeated counts as its last attempt has it; the
answer says so, because a test that passes only the second time is worth a look. The closing job of
the test workflow is read for what it waits for, and not run.

Needs Python 3.11 or newer, ``git``, ``gh`` and PyYAML. Exit code 2: usage error, or a question that
could not be asked; that is no YES either.
"""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import wheel_job  # noqa: E402  # beside this file, which `python -P` does not search

REPOSITORY = "Anselmoo/spectrafit-v2-build"
SYSTEMS = ("windows-latest", "macos-latest")
PARTS = 8
SHA = re.compile(r"[0-9a-f]{40}")
FIELDS = "attempt,conclusion,displayTitle,event,headSha,jobs,status"


class NoAnswerError(Exception):
    """A question could not be asked."""


def output_of(*command: str) -> str:
    """Run a command that only reads.

    Args:
        *command: The program and its arguments.

    Returns:
        What it printed.

    Raises:
        NoAnswerError: If it cannot be started or fails.
    """
    try:
        done = subprocess.run(command, capture_output=True, check=False)
    except OSError as error:
        raise NoAnswerError(f"{command[0]} cannot be started") from error
    if done.returncode != 0:
        raise NoAnswerError(f"{command[0]} ended with {done.returncode}")
    return done.stdout.decode("utf-8")


def wanted_jobs(source: Path, commit: str) -> set[str]:
    """Work out from the commit which jobs the run of its test workflow must have.

    Args:
        source: A repository that holds the commit.
        commit: The commit.

    Returns:
        The names of the jobs as ``wheel-systems.yml`` writes them.
    """
    git = ("git", "-C", str(source))
    listed = output_of(*git, "ls-tree", "--name-only", commit, ".github/workflows/").splitlines()
    texts = [output_of(*git, "show", f"{commit}:{path}") for path in listed if path.endswith(".yml")]
    runs = wheel_job.runs_of(wheel_job.read_workflow(texts), "all")
    return {f"{run['job']} {run['row']} {run['system']}" for run in runs}


def run_faults(number: str, wanted: dict[str, str], jobs: set[str]) -> list[str]:
    """Check one run.

    Args:
        number: Its id.
        wanted: What ``gh`` must say of it: its title, which the workflow at the commit TOOLS makes of the
            kind of run and the commit, and that commit.
        jobs: The names of the jobs that must have passed.

    Returns:
        What is wrong with it.
    """
    told = json.loads(output_of("gh", "run", "view", number, "-R", REPOSITORY, "--json", FIELDS))
    if told["attempt"] != 1:
        print(f"note: run {number} is attempt {told['attempt']}; look at what failed before")
    wanted = {"event": "workflow_dispatch", "status": "completed", "conclusion": "success", **wanted}
    faults = [
        f"run {number}: its {key} is {told[key]!r}, not {value!r}"
        for key, value in wanted.items()
        if told[key] != value
    ]
    ended = {job["name"]: job["conclusion"] for job in told["jobs"]}
    faults += [
        f"run {number}: the job {name!r} is {ended.get(name, 'not there')!r}"
        for name in sorted({*jobs, "summary"})
        if ended.get(name) != "success"
    ]
    return faults


def check(options: argparse.Namespace) -> list[str]:
    """Check the commit.

    Args:
        options: The command line.

    Returns:
        What speaks against it.
    """
    faults = run_faults(
        options.jobs_run,
        {
            "displayTitle": f"all jobs at {options.commit}",
            "headSha": options.tools,
        },
        wanted_jobs(options.source, options.commit),
    )
    if options.own_jobs_only:
        return faults
    parts = {f"{system} part {part + 1} of {PARTS}" for system in SYSTEMS for part in range(PARTS)}
    return faults + run_faults(
        options.tests_run,
        {
            "displayTitle": f"tests on two systems at {options.commit}",
            "headSha": options.tools,
        },
        parts,
    )


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    place = argv.index("--") if "--" in argv else len(argv)
    command = argv[place + 1 :]
    parser = argparse.ArgumentParser(prog="commit_gate.py", allow_abbrev=False)
    parser.add_argument("--source", type=Path, required=True)
    for name in ("commit", "tools"):
        parser.add_argument(f"--{name}", required=True)
    parser.add_argument("--jobs-run", required=True, type=lambda text: str(int(text)))
    tests = parser.add_mutually_exclusive_group(required=True)
    tests.add_argument("--tests-run", type=lambda text: str(int(text)))
    tests.add_argument("--own-jobs-only", action="store_true")
    options = parser.parse_args(argv[:place])
    if SHA.fullmatch(options.commit) is None or SHA.fullmatch(options.tools) is None:
        parser.error("a commit has to be given by its full id of 40 digits")
    if place < len(argv) and not command:
        parser.error("there is no command after --")
    try:
        faults = check(options)
    except (NoAnswerError, wheel_job.UnknownFormError, ValueError, KeyError, TypeError) as error:
        print(f"NO ANSWER: {type(error).__name__}: {error}", file=sys.stderr)
        return 2
    if faults:
        print("\n".join([*faults, f"NO: {options.commit} must not become public"]))
        return 1
    print(f"YES: {options.commit} has passed its checks here", flush=True)
    if options.own_jobs_only:
        print("not asked for: the tests on two systems", flush=True)
    return subprocess.run(command, check=False).returncode if command else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
