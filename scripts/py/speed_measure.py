"""Time several programs in turns on one machine, so that they share its noise.

Usage: python3 -I speed_measure.py PLAN OUT

PLAN is a JSON file:
  {"arms": {name: {"python": path, "kind": kind}, ...}, "cases_dir": path,
   "sessions": n, "blocks": n, "seed": text, "sequential": n (default 0)}

Every arm is one program in its own environment and runs in its own process
(speed_worker.py). One session starts all processes anew, because the memory
layout of a process can shift its speed for as long as it lives. A session has
``blocks`` rounds. A round visits all cases in random order, and at each case all
arms one after the other, again in random order, with a few fits each. So the fits
that are compared lie milliseconds apart and meet the same state of the machine.
One arm runs at a time; on Linux all of them are bound to one processor, and
numerical libraries use one thread.

``sequential`` adds rounds in the usual order (one arm through all cases, then the
next), to show what the turns are good for.

An arm whose fit of a case takes longer than SLOW_NS is not timed on it again
(``skipped``). OUT gets one JSON object: ``machine``, ``chi2`` {arm: {case: value}},
``skipped`` {arm: [case]}, and ``rows`` [session, round, case, position, arm,
[ns, ...], cpu ns]; the sequential rounds have session -1.

Exit codes: 0 written, 1 a worker failed, 2 usage error.
"""

import json
import os
import pathlib
import platform
import random
import subprocess
import sys
import time
from typing import Any

SLOW_NS = 1_500_000_000
THREADS = ("OMP_NUM_THREADS", "OPENBLAS_NUM_THREADS", "MKL_NUM_THREADS", "RAYON_NUM_THREADS")
WORKER = pathlib.Path(__file__).with_name("speed_worker.py")


def reps_for(ns: float) -> int:
    """Fits in a row for a case that takes ``ns``: more of the short ones."""
    if ns < 1e6:
        return 10
    if ns < 5e6:
        return 5
    return 3 if ns < 5e7 else 1


class Worker:
    """A running speed_worker.py."""

    def __init__(self, arm: dict[str, str], cases_dir: str) -> None:
        """Start the process, on one processor where the system allows it."""
        env = {k: v for k, v in os.environ.items() if not k.startswith("PYTHON")}
        env.update(dict.fromkeys(THREADS, "1"))
        self.process = subprocess.Popen(
            [arm["python"], str(WORKER), arm["kind"], cases_dir],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env,
        )

    def ask(self, **request: Any) -> dict[str, Any]:
        """Send one request and wait for its answer."""
        assert self.process.stdin and self.process.stdout
        self.process.stdin.write(json.dumps(request) + "\n")
        self.process.stdin.flush()
        line = self.process.stdout.readline()
        if not line:
            raise RuntimeError("a worker ended early")
        return json.loads(line)

    def stop(self) -> None:
        """End the process."""
        assert self.process.stdin
        self.process.stdin.close()
        self.process.wait(timeout=60)


def pin() -> int | None:
    """Bind this process and its children to one processor; None where impossible."""
    if not hasattr(os, "sched_setaffinity"):
        return None
    cpu = max(os.sched_getaffinity(0))
    os.sched_setaffinity(0, {cpu})
    return cpu


def machine() -> dict[str, Any]:
    """Describe the processor, without a host name."""
    model = platform.processor() or platform.machine()
    info = pathlib.Path("/proc/cpuinfo")
    if info.exists():
        lines = info.read_text(encoding="utf-8").splitlines()
        model = next((x.split(":", 1)[1].strip() for x in lines if x.startswith("model name")), model)
    return {"cpu": model, "system": platform.system(), "processors": os.cpu_count()}


def steal() -> int:
    """Ticks another guest took from this machine so far (Linux; else 0)."""
    stat = pathlib.Path("/proc/stat")
    return int(stat.read_text(encoding="utf-8").split("\n", 1)[0].split()[8]) if stat.exists() else 0


def measure(plan: dict[str, Any]) -> dict[str, Any]:
    """Run the plan; see the module docstring for the result."""
    arms, rng = plan["arms"], random.Random(plan["seed"])
    skipped: dict[str, list[str]] = {name: [] for name in arms}
    chi2: dict[str, dict[str, float]] = {}
    reps: dict[tuple[str, str], int] = {}
    rows: list[list[Any]] = []
    begin, stolen = time.time(), steal()
    sequential = plan.get("sequential", 0)
    for session in [*range(plan["sessions"]), *([-1] if sequential else [])]:
        workers = {}
        try:
            for name in rng.sample(list(arms), len(arms)):
                workers[name] = Worker(arms[name], plan["cases_dir"])
                cases = workers[name].ask(op="prepare", skip=skipped[name])["cases"]
                if not cases:
                    raise RuntimeError("a program fitted no case")
                if name not in chi2:
                    skipped[name] = [c for c, (_, ns) in cases.items() if ns > SLOW_NS]
                    chi2[name] = {c: value for c, (value, _) in cases.items()}
                    reps.update({(name, c): reps_for(ns) for c, (_, ns) in cases.items() if ns <= SLOW_NS})
            names = sorted({c for _, c in reps})
            fits = [c for c in names if c != "reference"]
            turns: list[tuple[int, str, int, str]] = []
            if session >= 0:
                for block in range(plan["blocks"]):
                    for case in rng.sample(fits, len(fits)):
                        order = rng.sample(list(arms), len(arms))
                        turns += [(block, case, pos, name) for pos, name in enumerate(order)]
            else:
                for name in rng.sample(list(arms), len(arms)):
                    turns += [(b, case, 0, name) for b in range(sequential) for case in fits]
            for block, case, pos, name in turns:
                key = "reference" if arms[name]["kind"] == "reference" else case
                if (name, key) in reps:
                    got = workers[name].ask(op="time", case=key, reps=reps[name, key])
                    rows.append([session, block, case, pos, name, got["ns"], got["cpu"]])
        finally:
            for worker in workers.values():
                worker.stop()
    info = machine() | {"seconds": round(time.time() - begin), "stolen_ticks": steal() - stolen}
    return {"format": 1, "machine": info, "chi2": chi2, "skipped": skipped, "rows": rows}


def main(argv: list[str]) -> int:
    """Run the command line; returns the exit code."""
    if len(argv) != 2:
        print("usage: speed_measure.py PLAN OUT", file=sys.stderr)
        return 2
    plan = json.loads(pathlib.Path(argv[0]).read_text(encoding="utf-8"))
    cpu = pin()
    try:
        result = measure(plan)
    except (RuntimeError, OSError) as error:
        print(f"speed_measure: {type(error).__name__}", file=sys.stderr)
        return 1
    result["machine"]["bound"] = cpu is not None
    pathlib.Path(argv[1]).write_text(json.dumps(result, separators=(",", ":")), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
