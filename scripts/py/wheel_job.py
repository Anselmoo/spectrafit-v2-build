"""Read the jobs of the downstream project so that they can run away from its own repository.

Usage:
    python -I wheel_job.py matrix SOURCE wheel|all
    python -I wheel_job.py steps SOURCE SYSTEM OUT JOB ROW
    python -I wheel_job.py lock LOCK_FILE CORE_HASHES
    python -I wheel_job.py help FOLDER PROGRAM...

The jobs are those of the one workflow in SOURCE that has a job ``wheel``.

``matrix`` prints one line of JSON, the list of the runs that the jobs need: each has ``job``, ``row``
(1, 2, ... within the job), ``system`` (the runner label), ``title`` (its name on the run page, such
as ``test part 3 ubuntu-latest``; no two are the same), ``minutes`` (the time limit of the job
and `MARGIN` for fetching and sealing) and ``node`` (whether it asks for Node.js). ``all`` takes
every job but the closing one, ``all-checks``, which only waits for the others: it has to wait for
each of them, so that no job is passed over.

``steps`` writes the steps of one of these runs to the folder OUT, line ends LF:

- ``plan.txt``: per step ``<number> run|action|other``; ``action`` is a step that uses an action
  (the caller has done the same), ``other`` one for another system
- ``<number>.sh``: the script of each ``run`` step; ``<number>.env``: its own environment
- ``env.txt``: the environment of the workflow and the job, ``NAME=VALUE``
- ``uv.txt`` and ``node.txt``: the version the job asks for; empty when it asks for none
- ``minutes.txt``: the time limit of the job
- ``programs.txt``: the console programs of the project

Only the forms the jobs need are understood. Anything else ends with exit code 4, because a step
that runs in another way than on its own repository would prove nothing.

``lock`` checks that LOCK_FILE names no server but PyPI (else exit code 3) and that its
spectrafit-core has the version of the pip requirement file CORE_HASHES and only SHA-256 digests
listed there (else exit code 5).

``help`` runs ``PROGRAM --help`` from FOLDER, then the same for every command that page lists.
Exit code 1 when a page fails or the first page lists no command.

Standard error and the output of ``help`` may quote private source: callers keep them off the
public log. ``matrix`` and ``steps`` need PyYAML. Exit code 2: usage error.
"""

import itertools
import json
import re
import subprocess
import sys
import tomllib
from pathlib import Path

PUBLIC_HOSTS = {"pypi.org", "files.pythonhosted.org"}
JOB_KEYS = {"name", "needs", "runs-on", "timeout-minutes", "strategy", "env", "steps"}
STEP_KEYS = {"name", "if", "uses", "with", "run", "env"}
ACTIONS = {
    "actions/checkout": {"persist-credentials"},
    "actions/setup-node": {"node-version", "cache"},
    "astral-sh/setup-uv": {"version"},
}
"""The actions whose work the caller does, with the settings it knows."""
CLOSING = "all-checks"
MARGIN = 15
ALWAYS = "${{ !cancelled() }}"
JOB_NAME = re.compile(r"[a-z][a-z0-9-]*")
SYSTEMS = {"ubuntu-latest": "Linux", "macos-latest": "macOS", "windows-latest": "Windows"}
PLAIN = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
"""A name or a value of a matrix that may stand in the name of a run."""
EXPRESSION = re.compile(r"\$\{\{\s*(env|matrix)\.(\w+)\s*\}\}")
CONDITION = re.compile(r"runner\.os == '(\w+)'")
COMMAND_ROW = re.compile(r"^(?:[^\w\s] |  )([a-z][a-z0-9-]*)\s{2,}")


class UnknownFormError(Exception):
    """The job uses a form this program does not understand."""


def fill(text: object, values: dict[str, dict[str, str]]) -> str:
    """Replace the ``env`` and ``matrix`` expressions of a value.

    Args:
        text: The value as read from the workflow.
        values: The names and values of ``env`` and ``matrix``.

    Returns:
        The value without expressions.

    Raises:
        UnknownFormError: On any other expression or an unknown name.
    """
    try:
        filled = EXPRESSION.sub(lambda m: values[m[1]][m[2]], str(text))
    except KeyError as error:
        raise UnknownFormError(f"unknown name {error}") from error
    if "${{" in filled:
        raise UnknownFormError("an expression other than env and matrix")
    return filled


def only_keys(table: dict[str, object], allowed: set[str]) -> None:
    """Refuse a table with a key outside the allowed ones.

    Args:
        table: A job or a step.
        allowed: The keys that are understood.

    Raises:
        UnknownFormError: If there is another key.
    """
    if extra := set(table) - allowed:
        raise UnknownFormError(f"unknown keys {sorted(extra)}")


def rows_of(job: dict) -> list[dict[str, str]]:
    """List the values of a job's matrix, one table per run.

    Args:
        job: The job.

    Returns:
        The tables; a single empty one for a job without a matrix. Of several lists every combination,
        the values of the last name changing fastest, as GitHub does.

    Raises:
        UnknownFormError: If the matrix is neither only a list ``include`` nor lists of plain values.
    """
    if "strategy" not in job:
        return [{}]
    only_keys(job["strategy"], {"fail-fast", "matrix"})
    matrix = job["strategy"]["matrix"]
    if not matrix or not all(isinstance(values, list) and values for values in matrix.values()):
        raise UnknownFormError("a matrix without a list")
    if "exclude" in matrix or ("include" in matrix and len(matrix) != 1):
        raise UnknownFormError("a matrix that adds or leaves out combinations")
    if "include" in matrix:
        rows = matrix["include"]
    else:
        rows = [dict(zip(matrix, row, strict=True)) for row in itertools.product(*matrix.values())]
        if not all(PLAIN.fullmatch(str(word)) for row in rows for pair in row.items() for word in pair):
            raise UnknownFormError("a name or a value of a matrix")
    if not all(type(value) in {str, int} for row in rows for value in row.values()):
        raise UnknownFormError("a value of a matrix that is no text and no whole number")
    return [{key: str(value) for key, value in row.items()} for row in rows]


def title_of(name: str, job: dict, row: dict[str, str], number: int, system: str) -> str:
    """Name a run: the job, what sets it apart from the others on its system, and the system.

    Args:
        name: The job.
        job: Its table.
        row: The values of its matrix for this run.
        number: The row, from 1, which stands for a run that no value sets apart.
        system: The runner label.

    Returns:
        The name.
    """
    used = {match[2] for match in EXPRESSION.finditer(job["runs-on"])}
    listed = "strategy" in job and "include" not in job["strategy"]["matrix"]
    words = [f"{key} {value}" for key, value in row.items() if key not in used] if listed else []
    return " ".join([name, *(words or [str(number)]), system])


def runs_of(workflow: dict, chosen: str) -> list[dict[str, object]]:
    """List the runs that the jobs of the workflow need.

    Args:
        workflow: The parsed workflow.
        chosen: ``all``, or the name of one job.

    Returns:
        What ``matrix`` prints.

    Raises:
        UnknownFormError: If a job is not in a form this program understands, or the closing job
            does not wait for every other one, or two runs have one name.
    """
    jobs = workflow["jobs"]
    names = [name for name in jobs if name != CLOSING] if chosen == "all" else [chosen]
    if chosen == "all" and sorted(jobs[CLOSING]["needs"]) != sorted(names):
        raise UnknownFormError("the closing job does not wait for every other job")
    runs: list[dict[str, object]] = []
    for name in names:
        job = jobs[name]
        only_keys(job, JOB_KEYS)
        if JOB_NAME.fullmatch(name) is None:
            raise UnknownFormError("the name of a job")
        for number, row in enumerate(rows_of(job), start=1):
            system = fill(job["runs-on"], {"matrix": row, "env": {}})
            if system not in SYSTEMS:
                raise UnknownFormError("a runner label")
            uses = [step.get("uses", "") for step in job["steps"]]
            runs.append(
                {
                    "job": name,
                    "row": number,
                    "system": system,
                    "title": title_of(name, job, row, number, system),
                    "minutes": int(job["timeout-minutes"]) + MARGIN,
                    "node": any(action.startswith("actions/setup-node@") for action in uses),
                }
            )
    if len({run["title"] for run in runs}) != len(runs):
        raise UnknownFormError("two runs of the same name")
    return runs


def applies(step: dict, system: str) -> bool:
    """Tell whether a step is for a system.

    Args:
        step: The step.
        system: The runner label.

    Returns:
        Whether it is.

    Raises:
        UnknownFormError: On a condition of another form.
    """
    condition = step.get("if", ALWAYS)
    if condition == ALWAYS:
        return True
    match = CONDITION.fullmatch(condition)
    if match is None:
        raise UnknownFormError("the condition of a step")
    return match[1] == SYSTEMS[system]


def write_steps(workflow: dict, system: str, out: Path, name: str, number: int) -> None:
    """Write the steps of one run.

    Args:
        workflow: The parsed workflow.
        system: The runner label.
        out: The folder to write to.
        name: The job.
        number: Its row, from 1.

    Raises:
        UnknownFormError: If the job is not in a form this program understands.
    """
    if workflow.get("defaults") != {"run": {"shell": "bash"}}:
        raise UnknownFormError("the shell is not bash")
    known = [run for run in runs_of(workflow, name) if run["row"] == number]
    if [run["system"] for run in known] != [system]:
        raise UnknownFormError(f"no row {number} for {system}")
    job = workflow["jobs"][name]
    values = {"matrix": rows_of(job)[number - 1], "env": {}}
    for table in (workflow.get("env") or {}, job.get("env") or {}):
        values["env"].update(filled(table, values))
    plan = []
    asked = {"astral-sh/setup-uv": "", "actions/setup-node": ""}
    for place, step in enumerate(job["steps"], start=1):
        only_keys(step, STEP_KEYS)
        if not applies(step, system):
            plan.append(f"{place} other")
        elif "uses" in step:
            action = step["uses"].split("@")[0]
            if action not in ACTIONS or "env" in step:
                raise UnknownFormError(f"the action of step {place}")
            settings = step.get("with") or {}
            only_keys(settings, ACTIONS[action])
            if action in asked:
                version = "version" if action == "astral-sh/setup-uv" else "node-version"
                asked[action] = fill(settings[version], values)
            plan.append(f"{place} action")
        else:
            write(out / f"{place}.sh", fill(step["run"], values))
            write_table(out / f"{place}.env", filled(step.get("env") or {}, values))
            plan.append(f"{place} run")
    write(out / "plan.txt", "\n".join(plan))
    write_table(out / "env.txt", values["env"])
    write(out / "minutes.txt", str(int(job["timeout-minutes"])))
    write(out / "uv.txt", asked["astral-sh/setup-uv"])
    write(out / "node.txt", asked["actions/setup-node"])


def filled(table: dict[str, object], values: dict[str, dict[str, str]]) -> dict[str, str]:
    """Replace the expressions in a table of environment values.

    Args:
        table: The table as read from the workflow.
        values: The names and values of ``env`` and ``matrix``.

    Returns:
        The table without expressions.

    Raises:
        UnknownFormError: On an unknown expression or a value with a line break.
    """
    done = {key: fill(value, values) for key, value in table.items()}
    if any("\n" in value for value in done.values()):
        raise UnknownFormError("an environment value with a line break")
    return done


def write_table(path: Path, table: dict[str, str]) -> None:
    """Write environment values, one ``NAME=VALUE`` per line; an empty file for none.

    Args:
        path: The file.
        table: The values.
    """
    text = "".join(f"{key}={value}\n" for key, value in table.items())
    path.write_text(text, encoding="utf-8", newline="\n")


def write(path: Path, text: str) -> None:
    """Write a text file with LF line ends on every system.

    Args:
        path: The file.
        text: Its content; a last line end is added.
    """
    path.write_text(text.rstrip("\n") + "\n", encoding="utf-8", newline="\n")


def read_workflow(texts: list[str]) -> dict:
    """Find the workflow with the job ``wheel``.

    Args:
        texts: The workflow files of the project.

    Returns:
        The parsed workflow.

    Raises:
        UnknownFormError: If not exactly one has the job.
    """
    import yaml  # only the commands that read a workflow need the package

    found = [document for text in texts if "wheel" in (document := yaml.safe_load(text))["jobs"]]
    if len(found) != 1:
        raise UnknownFormError(f"{len(found)} workflows with the job")
    return found[0]


def of_source(source: Path) -> dict:
    """Read the workflow from a checkout of the downstream project.

    Args:
        source: The checkout.

    Returns:
        The parsed workflow.
    """
    files = sorted((source / ".github" / "workflows").glob("*.yml"))
    return read_workflow([path.read_text(encoding="utf-8") for path in files])


def reading(command: list[str]) -> int:
    """Run the command ``matrix`` or ``steps``.

    Args:
        command: The arguments, checked for their number only.

    Returns:
        The exit code.
    """
    source = Path(command[1])
    try:
        workflow = of_source(source)
        if command[0] == "matrix":
            print(json.dumps(runs_of(workflow, command[2]), separators=(",", ":")))
            return 0
        out = Path(command[3])
        write_steps(workflow, command[2], out, command[4], int(command[5]))
        project = tomllib.loads((source / "pyproject.toml").read_text(encoding="utf-8"))
        write(out / "programs.txt", "\n".join(project["project"]["scripts"]))
    except (UnknownFormError, KeyError, TypeError, AttributeError, OSError, ValueError) as error:
        print(f"{type(error).__name__}: {error}", file=sys.stderr)
        return 4
    return 0


def lock(lock_file: Path, core_hashes: Path) -> int:
    """Run the command ``lock``.

    Args:
        lock_file: The lock file of the downstream project.
        core_hashes: The released core as a pip requirement with hashes.

    Returns:
        The exit code.
    """
    text = lock_file.read_text(encoding="utf-8")
    if set(re.findall(r"://(?:[^/\"\s]*@)?([^/\"\s]+)", text)) - PUBLIC_HOSTS:
        return 3
    released = core_hashes.read_text(encoding="utf-8")
    version = released.split()[0].removeprefix("spectrafit-core==")
    allowed = set(re.findall(r"sha256:[0-9a-f]{64}", released))
    cores = [p for p in tomllib.loads(text)["package"] if p["name"] == "spectrafit-core"]
    if len(cores) != 1 or cores[0]["version"] != version:
        return 5
    files = [*cores[0].get("wheels", []), *([cores[0]["sdist"]] if "sdist" in cores[0] else [])]
    named = {file["hash"] for file in files}
    return 0 if named and named <= allowed else 5


def page(program: Path, *command: str) -> str | None:
    """Print one help page.

    Args:
        program: The program.
        command: The command whose page is wanted; empty for the first page.

    Returns:
        The page without colour codes, or None when the program failed.
    """
    done = subprocess.run(
        [str(program), *command, "--help"],
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=False,
    )
    text = re.sub(r"\x1b\[[0-9;]*m", "", done.stdout.decode("utf-8", "replace"))
    print(f"== {program.name} {' '.join(command)}: exit {done.returncode}")
    print(text.encode("ascii", "backslashreplace").decode())
    return text if done.returncode == 0 else None


def show_help(folder: Path, programs: list[str]) -> int:
    """Run the command ``help``.

    Args:
        folder: The folder with the installed programs.
        programs: Their names.

    Returns:
        The exit code.
    """
    failed = False
    for name in programs:
        program = folder / name
        first = page(program)
        rows = [COMMAND_ROW.match(line) for line in (first or "").splitlines()]
        commands = sorted({row[1] for row in rows if row})
        pages = [page(program, command) for command in commands]
        print(f"== {name}: {len(pages)} commands, {pages.count(None)} failed")
        failed = failed or not pages or None in pages
    return int(failed)


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    match argv:
        case ["matrix", _, "wheel" | "all"]:
            return reading(argv)
        case ["steps", _, system, _, _, row] if system in SYSTEMS and row.isdigit():
            return reading(argv)
        case ["lock", lock_file, core_hashes]:
            return lock(Path(lock_file), Path(core_hashes))
        case ["help", folder, first, *more]:
            return show_help(Path(folder), [first, *more])
    print("usage: wheel_job.py matrix|steps|lock|help ...", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
