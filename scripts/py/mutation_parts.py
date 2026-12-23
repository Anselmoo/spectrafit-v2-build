"""Read the downstream project's list of mutation parts.

Usage: mutation_parts.py count FILE       print the number of parts
       mutation_parts.py name FILE INDEX  print the name of part INDEX (from 0)

FILE defines PARTS, a tuple of distinct names. Names are private: only the
runner resolves an index, and the caller never prints the result. An error
prints fixed text that quotes nothing of FILE. Exit codes: 0 printed, 1 FILE
does not hold a usable list, 2 usage error.
"""

import re
import runpy
import sys


def parts(path):
    """Return the names in the PARTS of PATH; raise when the list is unusable."""
    found = runpy.run_path(path)["PARTS"]
    names = [name for name in found if re.fullmatch(r"[a-z][a-z0-9_-]*", name)]
    if not names or len(names) != len(found) or len(set(names)) != len(names):
        raise ValueError
    return names


def main():
    """Print the count or one name and return the exit code."""
    args = sys.argv[1:]
    if not (len(args) == 2 and args[0] == "count") and not (
        len(args) == 3 and args[0] == "name" and args[2].isdecimal()
    ):
        print("usage: mutation_parts.py count FILE | name FILE INDEX", file=sys.stderr)
        return 2
    try:
        names = parts(args[1])
        print(len(names) if args[0] == "count" else names[int(args[2])])
    except Exception:  # a traceback would quote the private file
        print("no usable list of parts", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
