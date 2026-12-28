"""Hard fits, made on the spot from a seed: who solves them, and how fast?

Usage:
    python3 -I speed_hard.py measure PLAN OUT
    PYTHON speed_hard.py fit KIND CASES_DIR SEED FAMILY       (one fit, started by ``measure``)

PLAN is a plan of speed_names.py; ``sessions`` is the number of cases per family.
No case is stored: every runner makes its own from the plan's seed, so more runners
mean more cases. All programs of a runner get the same data, start values and bounds.

A case is a sum of peaks plus normal noise. FAMILIES fixes what makes it hard: many
peaks, strong overlap, strong noise, poor start values, or a random mix of peak
shapes on a sloping background.

Every fit runs in a process of its own. The clock of LIMIT_S starts when the model is
built; then the process is killed, which also stops a fit inside compiled code. A
finished fit is repeated up to REPEATS times within REPEAT_S. The programs follow
each other case by case in random order, on one processor and with one thread.

OUT gets ``machine`` and ``rows`` [family, number, arm, state, chi2, ns], where state is
``finished``, ``limit`` or ``error`` and chi2 is relative to that of the true
parameters. Exit codes: 0 written, 1 no program finished a fit, 2 usage error.
"""

import json
import os
import pathlib
import queue
import random
import statistics
import subprocess
import sys
import threading
import time
import warnings
from typing import Any

LIMIT_S = 60.0
START_S = 120.0
REPEATS = 5
REPEAT_S = 2.0
SHAPES = (
    "gaussian", "lorentzian", "pseudo_voigt", "true_voigt", "skewed_gaussian",
    "exp_gaussian", "doniach_sunjic", "pearson7", "fano",
)
# peaks: number of peaks. spacing: mean distance of neighbours (widths are 0.4 to 1).
# noise: standard deviation (heights are 1 to 6). start: how far the start values are
# off, as a share of the value.
FAMILIES: dict[str, dict[str, Any]] = {
    "5 gaussians": {"peaks": 5, "spacing": 1.5, "noise": 0.05, "start": 0.3},
    "10 gaussians": {"peaks": 10, "spacing": 1.5, "noise": 0.05, "start": 0.3},
    "20 gaussians": {"peaks": 20, "spacing": 1.5, "noise": 0.05, "start": 0.3},
    "40 gaussians": {"peaks": 40, "spacing": 1.5, "noise": 0.05, "start": 0.3},
    "5 mixed shapes": {"peaks": 5, "spacing": 2.0, "noise": 0.05, "start": 0.3, "mixed": True},
    "10 mixed shapes": {"peaks": 10, "spacing": 2.0, "noise": 0.05, "start": 0.3, "mixed": True},
    "20 mixed shapes": {"peaks": 20, "spacing": 2.0, "noise": 0.05, "start": 0.3, "mixed": True},
    "10 gaussians, strong noise": {"peaks": 10, "spacing": 2.0, "noise": 0.5, "start": 0.3},
    "10 gaussians, poor start": {"peaks": 10, "spacing": 2.0, "noise": 0.05, "start": 0.8},
    "6 gaussians, merged": {"peaks": 6, "spacing": 0.8, "noise": 0.02, "start": 0.3},
}
POINTS = 1500


def make_case(seed: str, family: str) -> Any:
    """Return the case of ``family`` that belongs to ``seed``."""
    from oracles.cases import CaseSpec, _linear_bg, _peak, materialize

    form, rng = FAMILIES[family], random.Random(f"{seed}/{family}")
    mixed, spacing = form.get("mixed", False), form["spacing"]
    parts = []
    for i in range(form["peaks"]):
        center = round((i + 0.5 + rng.uniform(-0.3, 0.3)) * spacing, 3)
        parts.append(_peak(rng, rng.choice(SHAPES) if mixed else "gaussian", center, 1.0))
    if mixed:
        parts.append(_linear_bg(rng))
    name = f"{seed}/{family}"
    return materialize(CaseSpec(
        id=name, name=name, category="complex", difficulty=1.0, components=parts,
        x_min=-3.0, x_max=form["peaks"] * spacing + 3.0, n_points=POINTS,
        noise=form["noise"], guess_scale=form["start"],
    ))


def fit(kind: str, cases_dir: str, seed: str, family: str) -> int:
    """Do one fit and its repeats; prints ``built`` and then one JSON object."""
    answers = os.fdopen(os.dup(1), "w", buffering=1)
    os.dup2(2, 1)
    warnings.simplefilter("ignore")
    sys.path.insert(0, cases_dir)
    from oracles.cases import curve
    from speed_worker import load_adapter

    backend, case = load_adapter(kind), make_case(seed, family)
    truth = float(((case.y - curve(case.x, case.comp_true)) ** 2).sum())
    model = backend.build(case)
    answers.write("built\n")
    clock, times, fitted = time.perf_counter_ns, [], None
    while not times or (len(times) <= REPEATS and sum(times) < REPEAT_S * 1e9):
        start = clock()
        fitted = backend.run(model, case)
        times.append(clock() - start)
        if len(times) == 1:
            answers.write("fitted\n")
    # The chi-square of the returned curve, not the one a program states about itself.
    curve_found = backend.extract(fitted, case).best_fit
    chi2 = float(((case.y - curve_found) ** 2).sum()) / truth
    answers.write(json.dumps({"chi2": chi2, "ns": statistics.median(times[1:] or times)}) + "\n")
    return 0


def one_fit(arm: dict[str, str], cases_dir: str, seed: str, family: str) -> tuple[str, float | None, float | None]:
    """Run ``fit`` in a process of its own; returns state, chi2 and ns."""
    from speed_measure import THREADS

    env = {k: v for k, v in os.environ.items() if not k.startswith("PYTHON")}
    env.update(dict.fromkeys(THREADS, "1"))
    process = subprocess.Popen(
        [arm["python"], __file__, "fit", arm["kind"], cases_dir, seed, family],
        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env=env,
    )
    assert process.stdout
    lines: queue.Queue[str] = queue.Queue()

    def read(source: Any = process.stdout) -> None:
        for line in source:
            lines.put(line.strip())
        lines.put("")

    reader = threading.Thread(target=read, daemon=True)
    reader.start()
    try:
        if lines.get(timeout=START_S) != "built":
            return "error", None, None
        try:
            if lines.get(timeout=LIMIT_S) != "fitted":
                return "error", None, None
        except queue.Empty:
            return "limit", None, None
        last = lines.get(timeout=START_S)
        found = json.loads(last) if last else {}
        # A result that is not a number is no solution, and no valid JSON either.
        if not found or found["chi2"] != found["chi2"]:
            return "error", None, None
        return "finished", found["chi2"], found["ns"]
    except queue.Empty:
        return "error", None, None
    finally:
        process.kill()
        process.wait()
        reader.join()
        process.stdout.close()


def measure(plan: dict[str, Any]) -> dict[str, Any]:
    """Run all programs on all cases of this runner."""
    from speed_measure import machine, steal

    arms = {name: arm for name, arm in plan["arms"].items() if arm["kind"] != "reference"}
    rng, rows = random.Random(plan["seed"]), []
    begin, stolen = time.time(), steal()
    for number in range(plan["sessions"]):
        for family in rng.sample(list(FAMILIES), len(FAMILIES)):
            for name in rng.sample(list(arms), len(arms)):
                found = one_fit(arms[name], plan["cases_dir"], f"{plan['seed']}/{number}", family)
                rows.append([family, number, name, *found])
    info = machine() | {"seconds": round(time.time() - begin), "stolen_ticks": steal() - stolen}
    return {"format": "hard 1", "machine": info, "rows": rows}


def main(argv: list[str]) -> int:
    """Run the command line; returns the exit code."""
    sys.path.insert(0, str(pathlib.Path(__file__).parent))
    match argv:
        case ["fit", kind, cases_dir, seed, family]:
            return fit(kind, cases_dir, seed, family)
        case ["measure", plan_file, out]:
            from speed_measure import pin

            pin()
            result = measure(json.loads(pathlib.Path(plan_file).read_text(encoding="utf-8")))
            if not any(row[3] == "finished" for row in result["rows"]):
                print("speed_hard: no program finished a fit", file=sys.stderr)
                return 1
            pathlib.Path(out).write_text(json.dumps(result, separators=(",", ":")), encoding="utf-8")
            return 0
        case _:
            print("usage: speed_hard.py measure PLAN OUT", file=sys.stderr)
            return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
