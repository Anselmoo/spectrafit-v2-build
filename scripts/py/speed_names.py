"""Neutral names for the programs of a speed run: draw them, use them, reveal them.

Usage:
    python3 -I speed_names.py draw NAMES standard|hard
    python3 -I speed_names.py plan NAMES ENVS CASES_DIR SESSIONS BLOCKS SEED PLAN
    python3 -I speed_names.py reveal RESULT NAMES

``draw`` gives every entry of PROGRAMS (for hard also HARD_ONLY) a letter from the system's random source and
writes {"names": {letter: program}} to NAMES. ``plan`` writes the plan of
speed_measure.py for the environments ENVS/old and ENVS/new, with letters only.
``reveal`` prints the result of speed_eval.py or speed_hard_eval.py with the programs' names, after a
check of the controls: for a program entered twice, the whole interval of its ratio
to itself must lie within the margin of the rule. A run too noisy for that fails too.

Exit codes: 0 done, 1 a control failed (the run proves nothing), 2 usage error.
"""

import json
import pathlib
import secrets
import sys
from typing import Any

# entry: (environment, kind of speed_worker.py). "again" marks the second entry of
# the same program, installed in the same environment and run in a process of its own.
PROGRAMS = {
    "core 0.1.3": ("old", "core"),
    "core 0.1.3 again": ("old", "core"),
    "core dev": ("new", "core"),
    "core dev again": ("new", "core"),
    "lmfit": ("old", "lmfit"),
    "scipy least_squares lm": ("old", "scipy-lm"),
    "scipy least_squares trf": ("old", "scipy-trf"),
}
# Today's core stops at a stricter default tolerance than the others; on hard fits
# this entry shows what that costs or gains.
HARD_ONLY = {"core dev, tolerance 1e-8": ("new", "core-1e-8")}


def draw(cases: str) -> dict[str, Any]:
    """Return a new random assignment of letters to programs."""
    programs = [*PROGRAMS, *(HARD_ONLY if cases == "hard" else ())]
    secrets.SystemRandom().shuffle(programs)
    return {"names": {chr(ord("A") + i): program for i, program in enumerate(programs)}}


def plan(names: dict[str, str], envs: str, cases_dir: str, sessions: int, blocks: int, seed: str) -> dict[str, Any]:
    """Return the plan of one runner."""
    known = PROGRAMS | HARD_ONLY
    arms = {
        letter: {"python": f"{envs}/{known[name][0]}/bin/python", "kind": known[name][1]}
        for letter, name in names.items()
    }
    arms["reference"] = {"python": f"{envs}/old/bin/python", "kind": "reference"}
    return {"arms": arms, "cases_dir": cases_dir, "sessions": sessions, "blocks": blocks, "seed": seed}


def failed_controls(result: dict[str, Any], names: dict[str, str]) -> list[str]:
    """Return the programs whose second entry is not shown to be equal within the margin."""
    letter = {name: x for x, name in names.items()}
    bad = []
    for again in (n for n in PROGRAMS if n.endswith(" again")):
        first = again.removesuffix(" again")
        pair = sorted((letter[first], letter[again]))
        for system, table in result["systems"].items():
            found = [p for p in table["pairs"] if [p["a"], p["b"]] == pair]
            margin = 1 + result["rule"]["margin"]
            if not found or "low" not in found[0] or found[0]["low"] < 1 / margin or found[0]["high"] > margin:
                bad.append(f"{first} ({system})")
    return bad


def main(argv: list[str]) -> int:
    """Run the command line; returns the exit code."""
    match argv:
        case ["draw", out, "standard" | "hard" as cases]:
            pathlib.Path(out).write_text(json.dumps(draw(cases)), encoding="utf-8")
        case ["plan", names, envs, cases, sessions, blocks, seed, out]:
            letters = json.loads(pathlib.Path(names).read_text(encoding="utf-8"))["names"]
            made = plan(letters, envs, cases, int(sessions), int(blocks), seed)
            pathlib.Path(out).write_text(json.dumps(made), encoding="utf-8")
        case ["reveal", result_file, names]:
            sys.path.insert(0, str(pathlib.Path(__file__).parent))
            import speed_eval
            import speed_hard_eval

            result = json.loads(pathlib.Path(result_file).read_text(encoding="utf-8"))
            table_text = (speed_hard_eval if result["format"] == "hard 1" else speed_eval).table_text
            letters = json.loads(pathlib.Path(names).read_text(encoding="utf-8"))["names"]
            print(table_text(result, letters))
            bad = failed_controls(result, letters)
            if bad:
                print("CONTROL FAILED, do not use this run: " + ", ".join(bad))
                return 1
            print("controls passed: both second entries equal the first within the margin")
        case _:
            print("usage: speed_names.py draw|plan|reveal ...", file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
