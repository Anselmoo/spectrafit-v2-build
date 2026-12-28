#!/usr/bin/env python3
"""Stand-in for an environment's python: answers like speed_worker.py and
``speed_hard.py fit`` without fitting.

FAKE_CASES cases (default 3); a fit of kind "double" takes twice as long. The case
"slow" is above the limit for a repetition. With FAKE_EMPTY set no case can be fitted.
"""
import json
import os
import sys

if sys.argv[2] == "fit":
    if os.environ.get("FAKE_EMPTY") or sys.argv[6].startswith("40"):
        sys.exit(1)
    print("built\nfitted")
    print(json.dumps({"chi2": 1.5 if sys.argv[3] == "lmfit" else 0.97, "ns": 100_000}))
    sys.exit(0)
kind = sys.argv[2]
unit = 200_000 if kind == "double" else 100_000
for line in sys.stdin:
    request = json.loads(line)
    if request["op"] == "prepare":
        cases = {f"c{i}": [1.0, unit] for i in range(int(os.environ.get("FAKE_CASES", "3")))}
        cases["slow"] = [1.0, 2_000_000_000]
        if kind == "reference":
            cases = {"reference": [0.0, unit]}
        if os.environ.get("FAKE_EMPTY"):
            cases = {}
        answer = {"cases": {c: v for c, v in cases.items() if c not in request["skip"]}}
    else:
        answer = {"ns": [unit] * request["reps"], "cpu": unit * request["reps"]}
    print(json.dumps(answer), flush=True)
