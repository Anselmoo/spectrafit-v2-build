"""Compare the programs of a speed run by a rule that is fixed before the names are known.

Usage: python3 -I speed_eval.py OUT_JSON OUT_TEXT MEASURED_JSON...

Every MEASURED_JSON is the output of speed_measure.py on one runner, with letters
for the programs. The rule, for each pair of programs and each system:

1. A case counts for a pair only where both reach the same result: their chi-square
   differs by at most SAME_RESULT (relative) on every runner. A case that one of them
   cannot fit, or that was too slow to repeat, does not count.
2. In each block the first fit after the change of program is dropped when there are
   three or more. The block gives the ratio of the medians of the two programs, which
   ran within the same moment on the same machine.
3. A runner's value for a case is the median ratio over its blocks; its value for the
   pair is the geometric mean over the cases. The same per class of duration (by the
   faster of the two), and the median difference in milliseconds.
4. The interval comes from the runners, one value each: mean +- t * SD / sqrt(n) of
   the logarithms, at CONFIDENCE. More fits on one runner do not make it narrower.
5. Two programs differ when the whole interval lies outside 1 +- MARGIN. MARGIN is
   above what a program showed against itself in the trial runs, so a smaller
   difference is reported as "no difference shown", not as equal speed.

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

SAME_RESULT = 1e-6
MARGIN = 0.02
CONFIDENCE = 0.99
MIN_RUNNERS = 5
# Two-sided 99 % points of Student's t for 4 to 30 degrees of freedom.
T99 = dict(zip(range(4, 31), (
    4.604, 4.032, 3.707, 3.499, 3.355, 3.250, 3.169, 3.106, 3.055, 3.012, 2.977, 2.947, 2.921,
    2.898, 2.878, 2.861, 2.845, 2.831, 2.819, 2.807, 2.797, 2.787, 2.779, 2.771, 2.763, 2.756, 2.750,
), strict=True))
CLASSES = ("below 0.5 ms", "0.5 to 2 ms", "above 2 ms")

Block = tuple[int, int]


def duration_class(ns: float) -> str:
    """Return the class of a fit of ``ns``."""
    return CLASSES[0] if ns < 5e5 else CLASSES[1] if ns < 2e6 else CLASSES[2]


def block_medians(run: dict[str, Any]) -> dict[tuple[str, str], dict[Block, float]]:
    """Return {(program, case): {block: median ns}} without the first fits (rule 2)."""
    out: dict[tuple[str, str], dict[Block, float]] = defaultdict(dict)
    for session, block, case, _, arm, ns, _ in run["rows"]:
        if session >= 0:
            out[arm, case][session, block] = statistics.median(ns[1:] if len(ns) >= 3 else ns)
    return out


def same_result(runs: list[dict[str, Any]], a: str, b: str) -> list[str]:
    """Return the cases on which ``a`` and ``b`` agree on every runner (rule 1)."""
    kept: set[str] | None = None
    for run in runs:
        x, y = run["chi2"].get(a, {}), run["chi2"].get(b, {})
        timed = (x.keys() & y.keys()) - set(run["skipped"].get(a, [])) - set(run["skipped"].get(b, []))
        good = {c for c in timed if abs(x[c] - y[c]) <= SAME_RESULT * max(abs(x[c]), abs(y[c]))}
        kept = good if kept is None else kept & good
    return sorted(kept or ())


def interval(logs: list[float]) -> dict[str, Any]:
    """Return ratio and interval of one logarithm per runner (rule 4)."""
    n = len(logs)
    mean = statistics.fmean(logs)
    half = T99.get(n - 1, T99[30]) * statistics.stdev(logs) / math.sqrt(n)
    return {"ratio": math.exp(mean), "low": math.exp(mean - half), "high": math.exp(mean + half), "runners": n}


def verdict(found: dict[str, Any], margin: float = MARGIN) -> str:
    """Apply rule 5."""
    if found["low"] > 1 + margin:
        return "b slower"
    return "a slower" if found["high"] < 1 / (1 + margin) else "no difference shown"


def compare(runs: list[dict[str, Any]], a: str, b: str, medians: list[Any]) -> dict[str, Any]:
    """Compare two programs over the runners of one system; ratio is time b / time a."""
    cases = same_result(runs, a, b)
    logs: dict[str, list[dict[str, float]]] = {c: [] for c in cases}
    pooled: dict[str, list[float]] = {c: [] for c in cases}
    for m in medians:
        for case in cases:
            x, y = m[a, case], m[b, case]
            both = sorted(x.keys() & y.keys())
            logs[case].append({
                "log": statistics.median(math.log(y[k] / x[k]) for k in both),
                "ms": statistics.median(y[k] - x[k] for k in both) / 1e6,
            })
            pooled[case].append(min(statistics.median(x.values()), statistics.median(y.values())))
    groups = {"all": cases}
    for case in cases:
        groups.setdefault(duration_class(statistics.median(pooled[case])), []).append(case)
    out: dict[str, Any] = {"a": a, "b": b, "classes": {}}
    for name, members in groups.items():
        if not members:
            continue
        per_runner = [statistics.fmean(logs[c][i]["log"] for c in members) for i in range(len(runs))]
        found = interval(per_runner) | {
            "cases": len(members),
            "ms": statistics.median(statistics.median(v["ms"] for v in logs[c]) for c in members),
        }
        found["verdict"] = verdict(found)
        if name == "all":
            out |= found
            by_cpu: dict[str, list[float]] = defaultdict(list)
            for run, value in zip(runs, per_runner, strict=True):
                by_cpu[run["machine"]["cpu"]].append(value)
            out["processors"] = {
                cpu: {"ratio": math.exp(statistics.fmean(v)), "runners": len(v)} for cpu, v in sorted(by_cpu.items())
            }
        else:
            out["classes"][name] = found
    if not cases:
        out["verdict"] = "no common case"
    return out


def evaluate(measured: list[dict[str, Any]]) -> dict[str, Any]:
    """Apply the rule to all runners; raises ValueError when they do not fit together."""
    systems: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for run in measured:
        systems[run["machine"]["system"]].append(run)
    out: dict[str, Any] = {
        "format": 1,
        "rule": {"same_result": SAME_RESULT, "margin": MARGIN, "confidence": CONFIDENCE, "min_runners": MIN_RUNNERS},
        "systems": {},
    }
    for system, runs in sorted(systems.items()):
        if len(runs) < MIN_RUNNERS:
            raise ValueError("too few runners")
        arms = set(runs[0]["chi2"]) - {"reference"}
        if any(set(run["chi2"]) - {"reference"} != arms for run in runs):
            raise ValueError("the runners did not measure the same programs")
        medians = [block_medians(run) for run in runs]
        pairs = [compare(runs, a, b, medians) for a, b in combinations(sorted(arms), 2)]
        out["systems"][system] = {"runners": len(runs), "pairs": pairs}
    return out


def table_text(result: dict[str, Any], names: dict[str, str] | None = None) -> str:
    """Return the result as text, with letters or with the programs' names."""
    show = (names or {}).get
    lines = []
    for system, table in result["systems"].items():
        lines += [f"{system}, {table['runners']} runners", ""]
        for p in table["pairs"]:
            a, b = show(p["a"], p["a"]), show(p["b"], p["b"])
            if "ratio" not in p:
                lines.append(f"{b} / {a}: {p['verdict']}")
                continue
            text = {"a slower": f"{a} slower", "b slower": f"{b} slower"}.get(p["verdict"], p["verdict"])
            lines.append(f"{b} / {a}: {_cell(p)}, {text}")
            lines += [f"    {name}: {_cell(p['classes'][name])}" for name in CLASSES if name in p["classes"]]
            lines += [f"    {cpu} ({v['runners']}): {v['ratio']:.3f}" for cpu, v in p["processors"].items()]
        lines.append("")
    return "\n".join(lines)


def _cell(p: dict[str, Any]) -> str:
    return f"{p['ratio']:.3f} [{p['low']:.3f}, {p['high']:.3f}], {p['ms']:+.3f} ms, {p['cases']} cases"


def main(argv: list[str]) -> int:
    """Run the command line; returns the exit code."""
    if len(argv) < 3:
        print("usage: speed_eval.py OUT_JSON OUT_TEXT MEASURED_JSON...", file=sys.stderr)
        return 2
    try:
        result = evaluate([json.loads(pathlib.Path(f).read_text(encoding="utf-8")) for f in argv[2:]])
    except ValueError as error:
        print(f"speed_eval: {error}", file=sys.stderr)
        return 1
    pathlib.Path(argv[0]).write_text(json.dumps(result, indent=1, sort_keys=True), encoding="utf-8")
    pathlib.Path(argv[1]).write_text(table_text(result), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
