"""Read one job of the downstream project so that it can run away from its own repository.

Usage:
    python -I wheel_job.py steps SOURCE SYSTEM OUT
    python -I wheel_job.py lock LOCK_FILE CORE_HASHES
    python -I wheel_job.py help FOLDER PROGRAM...

``steps`` finds the one workflow in SOURCE with a job ``wheel`` and writes its steps for the
runner label SYSTEM (``windows-latest``) to the folder OUT, line ends LF:

- ``plan.txt``: per step ``<number> run|action|other``; ``action`` is a step that uses an action
  (the caller has done the same), ``other`` one for another system
- ``<number>.sh``: the script of each ``run`` step
- ``env.txt``: the environment of the workflow and the job, ``NAME=VALUE``
- ``uv.txt``: the uv version the job asks for
- ``programs.txt``: the console programs of the project

Only the forms the job needs are understood. Anything else ends with exit code 4, because a step
that runs in another way than on its own repository would prove nothing.

``lock`` checks that LOCK_FILE names no server but PyPI (else exit code 3) and that its
spectrafit-core has the version of the pip requirement file CORE_HASHES and only SHA-256 digests
listed there (else exit code 5).

``help`` runs ``PROGRAM --help`` from FOLDER, then the same for every command that page lists.
Exit code 1 when a page fails or the first page lists no command.

Standard error and the output of ``help`` may quote private source: callers keep them off the
public log. ``steps`` needs PyYAML. Exit code 2: usage error.
"""

import re
import subprocess
import sys
import tomllib
from pathlib import Path

PUBLIC_HOSTS = {"pypi.org", "files.pythonhosted.org"}
JOB_KEYS = {"name", "needs", "runs-on", "timeout-minutes", "strategy", "env", "steps"}
STEP_KEYS = {"name", "if", "uses", "with", "run"}
ACTIONS = {"actions/checkout", "astral-sh/setup-uv"}
SYSTEMS = {"ubuntu-latest": "Linux", "macos-latest": "macOS", "windows-latest": "Windows"}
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


def write_steps(workflow: dict, system: str, out: Path) -> None:
    """Write the steps of the job ``wheel`` for one system.

    Args:
        workflow: The parsed workflow.
        system: The runner label.
        out: The folder to write to.

    Raises:
        UnknownFormError: If the job is not in a form this program understands.
    """
    job = workflow["jobs"]["wheel"]
    only_keys(job, JOB_KEYS)
    if workflow.get("defaults") != {"run": {"shell": "bash"}}:
        raise UnknownFormError("the shell is not bash")
    rows = [row for row in job["strategy"]["matrix"]["include"] if row["os"] == system]
    if len(rows) != 1:
        raise UnknownFormError(f"{len(rows)} matrix rows for {system}")
    values = {"matrix": {key: str(value) for key, value in rows[0].items()}, "env": {}}
    for table in (workflow.get("env") or {}, job.get("env") or {}):
        values["env"].update({key: fill(value, values) for key, value in table.items()})
    if any("\n" in value for value in values["env"].values()):
        raise UnknownFormError("an environment value with a line break")
    plan = []
    uv = ""
    for number, step in enumerate(job["steps"], start=1):
        only_keys(step, STEP_KEYS)
        condition = CONDITION.fullmatch(step.get("if", f"runner.os == '{SYSTEMS[system]}'"))
        if condition is None:
            raise UnknownFormError(f"the condition of step {number}")
        if condition[1] != SYSTEMS[system]:
            plan.append(f"{number} other")
        elif "uses" in step:
            action = step["uses"].split("@")[0]
            if action not in ACTIONS:
                raise UnknownFormError(f"the action of step {number}")
            if action == "astral-sh/setup-uv":
                uv = fill(step["with"]["version"], values)
            plan.append(f"{number} action")
        else:
            write(out / f"{number}.sh", fill(step["run"], values))
            plan.append(f"{number} run")
    write(out / "plan.txt", "\n".join(plan))
    write(out / "env.txt", "\n".join(f"{key}={value}" for key, value in values["env"].items()))
    write(out / "uv.txt", uv)


def write(path: Path, text: str) -> None:
    """Write a text file with LF line ends on every system.

    Args:
        path: The file.
        text: Its content; a last line end is added.
    """
    path.write_text(text.rstrip("\n") + "\n", encoding="utf-8", newline="\n")


def steps(source: Path, system: str, out: Path) -> int:
    """Run the command ``steps``.

    Args:
        source: The checkout of the downstream project.
        system: The runner label.
        out: The folder to write to.

    Returns:
        The exit code.
    """
    import yaml  # only this command needs the package

    try:
        found = [
            document
            for path in sorted((source / ".github" / "workflows").glob("*.yml"))
            if "wheel" in (document := yaml.safe_load(path.read_text(encoding="utf-8")))["jobs"]
        ]
        if len(found) != 1:
            raise UnknownFormError(f"{len(found)} workflows with the job")
        write_steps(found[0], system, out)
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
        case ["steps", source, system, out] if system in SYSTEMS:
            return steps(Path(source), system, Path(out))
        case ["lock", lock_file, core_hashes]:
            return lock(Path(lock_file), Path(core_hashes))
        case ["help", folder, first, *more]:
            return show_help(Path(folder), [first, *more])
    print("usage: wheel_job.py steps|lock|help ...", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
