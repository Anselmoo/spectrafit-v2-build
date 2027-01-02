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
  no list of accepted failures. ``--own-jobs-only`` leaves this run out. The answer then says whether
  the commit's own jobs hold these tests, which is so when every job that runs pytest on Linux has a
  job with the same steps and the same parts on both systems

With ``-- COMMAND...`` the command is run after a YES and never otherwise; its exit code is then the
one of this program. So a step that makes the commit public can be put behind the question.

Runs are only read, with ``gh``. When a job is red through the runner and not through the commit, it
can be repeated alone (``gh run rerun ID --failed``); open its sealed log first, since the repeated job
uploads one of the same name. A repeated run counts as its last attempt has it, and the answer names every job that did
not pass in an earlier one, because a test that passes only the second time is worth a look. The closing
job of the test workflow is read for what it waits for, and not run.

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


def without_system(job: dict) -> list[list[tuple[str, str]]]:
    """List the runs of a job by what sets them apart beside the system.

    Args:
        job: The job.

    Returns:
        The values of its matrix for each run, sorted, without those its runner label takes.
    """
    used = {match[2] for match in wheel_job.EXPRESSION.finditer(job["runs-on"])}
    return sorted(sorted(p for p in row.items() if p[0] not in used) for row in wheel_job.rows_of(job))


def tests_everywhere(workflow: dict) -> bool:
    """Tell whether the workflow runs the tests of Linux on the two other systems too.

    Args:
        workflow: The parsed workflow.

    Returns:
        Whether every job on Linux that runs pytest has a job with the same steps and the same
        parts on both systems. A condition of a step is part of it.
    """

    def on(job: dict, system: str) -> dict:
        rows = [
            row
            for row in wheel_job.rows_of(job)
            if wheel_job.fill(job["runs-on"], {"matrix": row, "env": {}}) == system
        ]
        return {**job, "strategy": {"matrix": {"include": rows}}} if rows else {}

    jobs = [job for name, job in workflow["jobs"].items() if name != wheel_job.CLOSING]
    linux = [
        part
        for job in jobs
        if (part := on(job, "ubuntu-latest"))
        and any(re.search(r"\bpytest\b", step.get("run", "")) for step in job["steps"])
    ]
    return bool(linux) and all(
        any(
            (part := on(other, system))
            and part["steps"] == job["steps"]
            and without_system(part) == without_system(job)
            for other in jobs
        )
        for job in linux
        for system in SYSTEMS
    )


def wanted_jobs(source: Path, commit: str) -> tuple[set[str], bool]:
    """Work out from the commit which jobs the run of its test workflow must have.

    Args:
        source: A repository that holds the commit.
        commit: The commit.

    Returns:
        The names of the jobs as ``wheel-systems.yml`` writes them, and `tests_everywhere`.
    """
    git = ("git", "-C", str(source))
    listed = output_of(*git, "ls-tree", "--name-only", commit, ".github/workflows/").splitlines()
    texts = [output_of(*git, "show", f"{commit}:{path}") for path in listed if path.endswith(".yml")]
    workflow = wheel_job.read_workflow(texts)
    return {str(run["title"]) for run in wheel_job.runs_of(workflow, "all")}, tests_everywhere(workflow)


def earlier_failures(number: str, last: int) -> list[str]:
    """Name the jobs of a run that needed a further attempt.

    GitHub gives each job of a repeated run the number of the last attempt, also one that it only
    carried over. So every earlier attempt is read for what did not pass in it.

    Args:
        number: The id of the run.
        last: The number of its last attempt.

    Returns:
        One line for each job and attempt, without the job ``summary``, which only follows the others.
    """
    found = []
    for attempt in range(1, last):
        command = ("gh", "run", "view", number, "-R", REPOSITORY, "--attempt", str(attempt), "--json", "jobs")
        found += [
            f"note: run {number}: the job {job['name']!r} was {job['conclusion']!r} in attempt {attempt}"
            for job in sorted(json.loads(output_of(*command))["jobs"], key=lambda job: job["name"])
            if job["conclusion"] != "success" and job["name"] != "summary"
        ]
    return found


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
        for line in earlier_failures(number, told["attempt"]):
            print(line)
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


def check(options: argparse.Namespace, jobs: set[str]) -> list[str]:
    """Check the commit.

    Args:
        options: The command line.
        jobs: The jobs that its own test workflow needs.

    Returns:
        What speaks against it.
    """
    faults = run_faults(
        options.jobs_run,
        {
            "displayTitle": f"all jobs at {options.commit}",
            "headSha": options.tools,
        },
        jobs,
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
        jobs, everywhere = wanted_jobs(options.source, options.commit)
        faults = check(options, jobs)
    except (NoAnswerError, wheel_job.UnknownFormError, ValueError, KeyError, TypeError) as error:
        print(f"NO ANSWER: {type(error).__name__}: {error}", file=sys.stderr)
        return 2
    if faults:
        print("\n".join([*faults, f"NO: {options.commit} must not become public"]))
        return 1
    print(f"YES: {options.commit} has passed its checks here", flush=True)
    if options.own_jobs_only:
        said = "its own jobs hold them, all passed" if everywhere else "not asked for"
        print(f"the tests on macOS and Windows: {said}", flush=True)
    return subprocess.run(command, check=False).returncode if command else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
