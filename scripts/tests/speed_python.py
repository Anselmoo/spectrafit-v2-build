#!/usr/bin/env python3
"""Stand-in for an environment's python: answers like speed_worker.py without fitting.

FAKE_CASES cases (default 3); a fit of kind "double" takes twice as long. The case
"slow" is above the limit for a repetition. With FAKE_EMPTY set no case can be fitted.
"""
import json
import os
import sys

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
