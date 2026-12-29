"""Run the `run` steps of one job of core's own ci.yml at one commit, with their output kept private.

Usage: job_steps.py fetch | run JOB LABEL [KEY=VALUE ...] | seal LABEL

  fetch  check out CORE_SHA into ./core. The credential goes into the environment of git
         only; what git prints is private.
  run    read core/.github/workflows/ci.yml and run every `run` step of JOB in order with bash,
         as a runner does (-eo pipefail). KEY=VALUE replaces the expression ${{ matrix.KEY }}.
         The `uses` steps are the caller's. Stops at the first step that fails.
  seal   encrypt the log of LABEL to keys/results.age.pub; the plain log is deleted.

The public log has, per step, its number, exit code, seconds and the counts of a pytest or cargo
summary line. Names of tests, messages and compiler output are in the private log only.
"""

import base64
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

PRIVATE = Path(os.environ["RUNNER_TEMP"]) / "private" / "job-steps"
PUBLIC = Path(os.environ["RUNNER_TEMP"]) / "public"
_COUNTS = re.compile(r"\b(\d+) (passed|failed|errors?|skipped|xfailed|xpassed|deselected)\b")


def die(text: str) -> None:
    print(f"::error::{text}")
    raise SystemExit(1)


def fetch() -> None:
    sha = os.environ["CORE_SHA"]
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        die("core_sha must be a full 40-character commit SHA")
    pair = f"{os.environ['CORE_READ_USER']}:{os.environ['CORE_READ_TOKEN']}"
    auth = base64.b64encode(pair.encode()).decode()
    print(f"::add-mask::{auth}")
    env = os.environ | {
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "http.extraHeader",
        "GIT_CONFIG_VALUE_0": f"Authorization: Basic {auth}",
        "GIT_TERMINAL_PROMPT": "0",
    }
    url = os.environ["CORE_REPO_URL"] + ".git"
    for args in (
        ["init", "-q", "core"],
        ["-C", "core", "fetch", "-q", "--depth", "1", url, sha],
        ["-C", "core", "checkout", "-q", "--detach", sha],
    ):
        if subprocess.run(["git", *args], env=env, capture_output=True, check=False).returncode:
            die("could not fetch the commit (details kept off the public log)")
    head = subprocess.run(
        ["git", "-C", "core", "rev-parse", "HEAD"], capture_output=True, text=True, check=True
    )
    if head.stdout.strip() != sha:
        die("HEAD is not the commit")
    print(f"core at {sha}")


def run(job: str, label: str, values: dict[str, str]) -> None:
    import yaml

    PRIVATE.mkdir(parents=True, exist_ok=True)
    text = Path("core/.github/workflows/ci.yml").read_text(encoding="utf-8")
    spec = yaml.safe_load(text)["jobs"][job]
    env = {k: v for k, v in os.environ.items() if not k.startswith("CORE_")}
    env["CARGO_TERM_COLOR"] = "never"
    env.pop("VIRTUAL_ENV", None)  # that of this script
    for name in ("GITHUB_OUTPUT", "GITHUB_ENV", "GITHUB_STEP_SUMMARY"):
        env[name] = str(PRIVATE / name)
    bash = shutil.which("bash")
    if os.name == "nt":  # not the bash of WSL, which is first on the search path of a process
        bash = r"C:\Program Files\Git\bin\bash.exe"
    log = PRIVATE / f"{label}.log"
    began = time.monotonic()
    failed = 0
    with log.open("ab") as out:
        for number, step in enumerate(spec["steps"], 1):
            if "run" not in step:
                continue
            unknown = set(step) - {"name", "run", "shell", "if"}
            if unknown:
                die(f"step {number} has keys that are not handled")
            script = re.sub(
                r"\$\{\{ matrix\.([a-z-]+) \}\}", lambda m: values[m[1]], step["run"]
            )
            if "${{" in script:
                die(f"step {number} has an expression that is not handled")
            file = PRIVATE / f"step-{number}.sh"
            file.write_text(script, encoding="utf-8", newline="\n")
            out.write(f"\n==== step {number} ====\n".encode())
            out.flush()
            start, at = time.monotonic(), out.tell()
            command = [bash, "--noprofile", "--norc", "-eo", "pipefail", str(file)]
            rc = subprocess.run(
                command, cwd="core", env=env, stdout=out, stderr=subprocess.STDOUT, check=False
            ).returncode
            with log.open("rb") as back:
                back.seek(at)
                lines = back.read().decode("utf-8", "replace").splitlines()
            last = [x for x in lines if re.search(r"\d+ passed.* in [\d.]+s", x)][-1:]
            found = " ".join(f"{word}={n}" for n, word in _COUNTS.findall(last[0])) if last else ""
            print(f"{label} step {number}: exit={rc} seconds={time.monotonic() - start:.0f} {found}")
            sys.stdout.flush()
            if rc:
                failed = number
                break
    print(f"{label}: {'FAILED at step ' + str(failed) if failed else 'all steps passed'}, "
          f"{(time.monotonic() - began) / 60:.1f} minutes")
    if failed:
        raise SystemExit(1)


def seal(label: str) -> None:
    PUBLIC.mkdir(parents=True, exist_ok=True)
    log = PRIVATE / f"{label}.log"
    out = PUBLIC / f"log-{label}.age"
    if not log.exists():
        die("there is no log")
    done = subprocess.run(
        ["age", "-R", "keys/results.age.pub", "-o", str(out), str(log)],
        capture_output=True,
        check=False,
    )
    log.unlink()
    if done.returncode or not out.read_bytes().startswith(b"age-encryption.org/v1"):
        out.unlink(missing_ok=True)
        die("sealing failed; the plain log was deleted")


match sys.argv[1:]:
    case ["fetch"]:
        fetch()
    case ["run", job, label, *pairs]:
        run(job, label, dict(pair.split("=", 1) for pair in pairs))
    case ["seal", label]:
        seal(label)
    case _:
        die("usage: job_steps.py fetch | run JOB LABEL [KEY=VALUE ...] | seal LABEL")
