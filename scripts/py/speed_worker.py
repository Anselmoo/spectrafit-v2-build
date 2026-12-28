"""Fit the public benchmark cases with one program and time each fit.

Usage: PYTHON speed_worker.py KIND CASES_DIR

KIND is ``core`` (the spectrafit-core of this environment), ``double`` (the same,
each timed unit fits twice: a control whose true ratio to ``core`` is 2), ``lmfit``,
``scipy-lm``, ``scipy-trf`` or ``reference`` (a fixed work load that fits nothing).
CASES_DIR holds the ``oracles`` package of a spectrafit-core checkout and nothing
else (a ``spectrafit_core`` folder beside it would hide the installed program). It
gives the cases and the adapters, so every program gets the same data, start values
and bounds. Global searches are left out: they solve another problem
than a local fit and draw random numbers.

The worker stays alive and answers one JSON line per request on standard input:

  {"op": "prepare", "skip": [case, ...]}
      build and fit every case once, except those in ``skip``; answers
      {"cases": {case: [chi2, ns of a second fit]}}, without the cases whose fit
      raised an error
  {"op": "time", "case": case, "reps": n}
      n timed fits in a row; answers {"ns": [...], "cpu": ns}. Building the model
      is not timed. The garbage collector is off while the clock runs

Anything a library prints goes to standard error. Exit codes: 0 end of input,
2 usage error.
"""

import gc
import json
import math
import os
import sys
import time
import warnings
from collections.abc import Callable
from typing import Any

KINDS = ("core", "double", "lmfit", "scipy-lm", "scipy-trf", "reference")


def load_adapter(kind: str) -> Any:
    """Return the adapter of ``kind``; ``core-1e-8`` is core with its tolerance set to 1e-8."""
    if kind in ("core", "double", "core-1e-8"):
        from oracles.backends._spectrafit import SpectraFitBackend

        if kind == "core-1e-8":
            from oracles.backends._tolerance import COMMON_TOLERANCES

            return SpectraFitBackend(tolerances=COMMON_TOLERANCES)
        return SpectraFitBackend()
    if kind == "lmfit":
        from oracles.backends._lmfit import LmfitBackend

        return LmfitBackend()
    from oracles.backends._scipy_ls import ScipyLeastSquaresBackend

    return ScipyLeastSquaresBackend("lm" if kind == "scipy-lm" else "trf")


def reference_load() -> float:
    """Do a fixed mix of interpreter and numpy work, about as long as a small fit."""
    import numpy as np

    x = np.linspace(-5.0, 5.0, 400)
    total = 0.0
    for k in range(12):
        y = np.exp(-0.5 * (x - 0.1 * k) ** 2)
        total += float(y @ x) + sum(math.sqrt(i + k) for i in range(60))
    return total


class Program:
    """One program with its prepared cases."""

    def __init__(self, kind: str) -> None:
        """Load the adapter of ``kind`` and the cases."""
        self.kind = kind
        self.calls: dict[str, Callable[[], Any]] = {}
        self.cases: dict[str, Any] = {}
        self.backend: Any = None
        if kind == "reference":
            return
        from oracles.cases import build_catalog

        self.cases = {c.id: c for c in build_catalog() if c.solver_hint != "global"}
        self.backend = load_adapter(kind)

    def _call(self, case: Any) -> Callable[[], Any]:
        run, model = self.backend.run, self.backend.build(case)
        if self.kind == "double":

            def twice() -> Any:
                run(model, case)
                return run(model, case)

            return twice
        return lambda: run(model, case)

    def prepare(self, skip: list[str]) -> dict[str, list[float]]:
        """Build and fit all cases but ``skip``; see the module docstring."""
        if self.kind == "reference":
            self.calls["reference"] = reference_load
            reference_load()
            return {"reference": [0.0, float(self.time("reference", 1)[0][0])]}
        found: dict[str, list[float]] = {}
        left_out = set(skip)
        for name, case in self.cases.items():
            if name in left_out:
                continue
            try:
                call = self._call(case)
                start = time.perf_counter_ns()
                chi2 = float(self.backend.extract(call(), case).chi2)
                first = time.perf_counter_ns() - start
            except Exception:  # a program that cannot fit a case has no time for it
                continue
            self.calls[name] = call
            # A slow fit is not repeated: its first time is close enough here.
            again = first if first > 200_000_000 else self.time(name, 1)[0][0]
            found[name] = [chi2, float(again)]
        gc.collect()
        gc.freeze()
        return found

    def time(self, case: str, reps: int) -> tuple[list[int], int]:
        """Time ``reps`` calls of ``case``; returns wall times and the CPU time in ns."""
        call, clock = self.calls[case], time.perf_counter_ns
        out = []
        gc.disable()
        cpu = time.process_time_ns()
        for _ in range(reps):
            start = clock()
            call()
            out.append(clock() - start)
        cpu = time.process_time_ns() - cpu
        gc.enable()
        return out, cpu


def main(argv: list[str]) -> int:
    """Serve requests until the input ends; returns the exit code."""
    if len(argv) != 2 or argv[0] not in KINDS:
        print("usage: speed_worker.py KIND CASES_DIR", file=sys.stderr)
        return 2
    answers = os.fdopen(os.dup(1), "w", buffering=1)
    os.dup2(2, 1)
    warnings.simplefilter("ignore")
    sys.path.insert(0, argv[1])
    program = Program(argv[0])
    for line in sys.stdin:
        request = json.loads(line)
        if request["op"] == "prepare":
            answer: dict[str, Any] = {"cases": program.prepare(request["skip"])}
        else:
            ns, cpu = program.time(request["case"], request["reps"])
            answer = {"ns": ns, "cpu": cpu}
        answers.write(json.dumps(answer) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
