"""Compare the programs on hard fits by a rule that is fixed before the names are known.

Usage: python3 -I speed_hard_eval.py OUT_JSON OUT_TEXT MEASURED_JSON...

Every MEASURED_JSON is the output of speed_hard.py on one runner, with letters for the
programs. The programs run with their own default settings. The rule, per system:

1. A fit is ``solved`` when it finished within the limit, its chi-square is not above
   that of the true parameters, and no program found one lower by more than SAME_RESULT
   (relative). The first bound alone is too lenient: the best fit of p parameters to n
   points lies about p / n below it, so a second-best minimum can pass. Such a fit is
   ``near``. ``wrong`` is a finished fit above the bound, ``limit`` a fit that was
   stopped, ``error`` one that gave no result.
2. Two programs differ in what they solve when the cases that only one of them solves
   are split too unevenly for chance: exact two-sided sign test, p below ALPHA. The
   same per family, with ALPHA divided by the number of families, because effects of
   opposite sign cancel in the sum.
3. Times are compared where both solved the case and their chi-square differs by at
   most SAME_RESULT (relative). A runner's value is the geometric mean of its ratios;
   interval and verdict as in speed_eval.py, with the wider MARGIN, because these fits
   lie seconds apart instead of milliseconds. A program that is stopped often is
   compared only on the cases it finished: read the ratio together with the counts.

At least MIN_RUNNERS runners per system are needed. Exit codes: 0 written, 1 too few
runners or different programs per runner, 2 usage error.
"""

import json
import math
import pathlib
import statistics
import sys
from collections import defaultdict
from itertools import combinations
from typing import Any

sys.path.insert(0, str(pathlib.Path(__file__).parent))
from speed_eval import CONFIDENCE, MIN_RUNNERS, interval, verdict

SAME_RESULT = 1e-4
MARGIN = 0.10
ALPHA = 0.01
STATES = ("solved", "near", "wrong", "limit", "error")

Fit = tuple[str, float, float]


def fits_of(run: dict[str, Any]) -> dict[str, dict[tuple[str, int], Fit]]:
    """Return {program: {case: (state, chi2, ns)}} with the states of rule 1."""
    out: dict[str, dict[tuple[str, int], Fit]] = defaultdict(dict)
    best: dict[tuple[str, int], float] = {}
    for family, number, _, state, chi2, _ in run["rows"]:
        if state == "finished":
            best[family, number] = min(chi2, best.get((family, number), math.inf))
    for family, number, arm, state, chi2, ns in run["rows"]:
        if state == "finished":
            reached = chi2 <= best[family, number] * (1 + SAME_RESULT)
            state = "wrong" if chi2 > 1.0 else "solved" if reached else "near"
        out[arm][family, number] = (state, chi2, ns)
    return out


def sign_test(a: int, b: int) -> float:
    """Return the exact two-sided p of ``a`` against ``b`` at even odds."""
    n = a + b
    return min(1.0, 2 * sum(math.comb(n, k) for k in range(min(a, b) + 1)) / 2**n)


def who(only_a: int, only_b: int, level: float) -> dict[str, Any]:
    """Apply rule 2 to the numbers of cases that only one program solves."""
    p, solves = sign_test(only_a, only_b), "no difference shown"
    if p < level:
        solves = "a solves more" if only_a > only_b else "b solves more"
    return {"only_a": only_a, "only_b": only_b, "p": p, "solves": solves}


def compare(runs: list[dict[str, Any]], a: str, b: str) -> dict[str, Any]:
    """Compare two programs over the runners of one system; ratio is time b / time a."""
    only = {a: 0, b: 0}
    split: dict[str, dict[str, int]] = {}
    logs, cases = [], 0
    for run in runs:
        ratios = []
        for case, (state_a, chi_a, ns_a) in run[a].items():
            state_b, chi_b, ns_b = run[b][case]
            if (state_a == "solved") != (state_b == "solved"):
                winner = a if state_a == "solved" else b
                only[winner] += 1
                split.setdefault(case[0], {a: 0, b: 0})[winner] += 1
            elif state_a == "solved" and abs(chi_a - chi_b) <= SAME_RESULT * max(chi_a, chi_b):
                ratios.append(math.log(ns_b / ns_a))
        if ratios:
            logs.append(statistics.fmean(ratios))
            cases += len(ratios)
    out: dict[str, Any] = {"a": a, "b": b, "cases": cases} | who(only[a], only[b], ALPHA)
    level = ALPHA / len({family for family, _ in runs[0][a]})
    out["families"] = {f: who(n[a], n[b], level) for f, n in sorted(split.items())}
    if len(logs) < MIN_RUNNERS:
        return out | {"verdict": "too few common cases"}
    found = interval(logs)
    return out | found | {"verdict": verdict(found, MARGIN)}


def evaluate(measured: list[dict[str, Any]]) -> dict[str, Any]:
    """Apply the rule to all runners; raises ValueError when they do not fit together."""
    systems: dict[str, list[Any]] = defaultdict(list)
    for run in measured:
        systems[run["machine"]["system"]].append(fits_of(run))
    out: dict[str, Any] = {
        "format": "hard 1",
        "rule": {"same_result": SAME_RESULT, "margin": MARGIN, "confidence": CONFIDENCE, "alpha": ALPHA,
                 "min_runners": MIN_RUNNERS},
        "systems": {},
    }
    for system, runs in sorted(systems.items()):
        if len(runs) < MIN_RUNNERS:
            raise ValueError("too few runners")
        arms = sorted(runs[0])
        if any(sorted(run) != arms or len({frozenset(f) for f in run.values()}) != 1 for run in runs):
            raise ValueError("the runners did not measure the same programs")
        counts: dict[str, dict[str, dict[str, int]]] = {}
        for arm in arms:
            for run in runs:
                for (family, _), (state, _, _) in run[arm].items():
                    cell = counts.setdefault(family, {}).setdefault(arm, dict.fromkeys(STATES, 0))
                    cell[state] += 1
        pairs = [compare(runs, a, b) for a, b in combinations(arms, 2)]
        out["systems"][system] = {"runners": len(runs), "counts": counts, "pairs": pairs}
    return out


def table_text(result: dict[str, Any], names: dict[str, str] | None = None) -> str:
    """Return the result as text, with letters or with the programs' names."""
    show = (names or {}).get
    lines = []
    for system, table in result["systems"].items():
        lines += [f"{system}, {table['runners']} runners", "", "solved / near / wrong / stopped at the limit / error"]
        total: dict[str, list[int]] = {}
        for family, cells in sorted(table["counts"].items()):
            lines.append(family)
            for arm, cell in cells.items():
                values = [cell[s] for s in STATES]
                total[arm] = [x + y for x, y in zip(total.get(arm, [0] * len(STATES)), values, strict=True)]
                lines.append(f"    {show(arm, arm)}: {' / '.join(map(str, values))}")
        lines.append("all families")
        lines += [f"    {show(arm, arm)}: {' / '.join(map(str, v))}" for arm, v in total.items()]
        lines.append("")
        for p in table["pairs"]:
            a, b = show(p["a"], p["a"]), show(p["b"], p["b"])
            solves = {"a solves more": f"{a} solves more", "b solves more": f"{b} solves more"}
            slower = {"a slower": f"{a} slower", "b slower": f"{b} slower"}
            time = p["verdict"]
            if "ratio" in p:
                time = f"{p['ratio']:.3f} [{p['low']:.3f}, {p['high']:.3f}], {slower.get(time, time)}"
            lines += [
                f"{b} / {a}",
                f"    solved by one only: {p['only_b']} against {p['only_a']}, p {p['p']:.2g}, "
                f"{solves.get(p['solves'], p['solves'])}",
                f"    time on {p['cases']} common cases: {time}",
            ]
            lines += [
                f"        {family}: {f['only_b']} against {f['only_a']}, p {f['p']:.2g}, {solves[f['solves']]}"
                for family, f in p["families"].items() if f["solves"] in solves
            ]
        lines.append("")
    return "\n".join(lines)


def main(argv: list[str]) -> int:
    """Run the command line; returns the exit code."""
    if len(argv) < 3:
        print("usage: speed_hard_eval.py OUT_JSON OUT_TEXT MEASURED_JSON...", file=sys.stderr)
        return 2
    try:
        result = evaluate([json.loads(pathlib.Path(f).read_text(encoding="utf-8")) for f in argv[2:]])
    except ValueError as error:
        print(f"speed_hard_eval: {error}", file=sys.stderr)
        return 1
    pathlib.Path(argv[0]).write_text(json.dumps(result, indent=1, sort_keys=True), encoding="utf-8")
    pathlib.Path(argv[1]).write_text(table_text(result), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
