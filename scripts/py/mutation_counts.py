"""Count the results of one mutation part.

Usage: mutation_counts.py DIR   (DIR is the mutants/ directory of the run)

Prints four lines: planned= (`mutants:` of part.txt), judged= and survived=
(lines of results.txt, "    <name>: <status>") and stopped= (1 when stopped.txt
exists). judged leaves out the statuses of a mutant that was not tried;
survived counts every tried mutant that was not detected. A missing file counts as 0. An unknown status or line fails: the
format changed and the numbers would be wrong. No name is ever printed.
Exit codes: 0 printed, 1 an unreadable or unknown format, 2 usage error.
"""

import pathlib
import re
import sys

DETECTED = {"killed", "timeout", "caught by type check"}
UNDETECTED = {"survived", "no tests", "suspicious", "segfault"}
NOT_TRIED = {"not checked", "skipped", "check was interrupted by user"}


def read(path):
    """Return the lines of PATH, none if it does not exist."""
    return path.read_text(encoding="utf-8").splitlines() if path.is_file() else []


def main():
    """Print the counts of DIR and return the exit code."""
    if len(sys.argv) != 2:
        print("usage: mutation_counts.py DIR", file=sys.stderr)
        return 2
    base = pathlib.Path(sys.argv[1])
    planned = judged = survived = 0
    for line in read(base / "part.txt"):
        if found := re.fullmatch(r"mutants: ([0-9]+)", line):
            planned = int(found[1])
    for number, line in enumerate(read(base / "results.txt"), start=1):
        if not line.strip():
            continue
        found = re.fullmatch(r"    \S+: (.+)", line)
        if not found or found[1] not in DETECTED | UNDETECTED | NOT_TRIED:
            print(f"line {number} of the results has an unknown form", file=sys.stderr)
            return 1
        judged += found[1] not in NOT_TRIED
        survived += found[1] in UNDETECTED
    stopped = int((base / "stopped.txt").is_file())
    print(f"planned={planned}\njudged={judged}\nsurvived={survived}\nstopped={stopped}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
