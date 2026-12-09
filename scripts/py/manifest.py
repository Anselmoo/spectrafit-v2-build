"""Check a shard directory against the requested number of shards.

Usage:
    python3 -I manifest.py DIR N

DIR must hold ``manifest.json`` whose integer field ``shards`` equals N, and
``shard-<k>.json`` for every k in 0..N-1. Only the two numbers and the
missing shard indices are printed; no other manifest field is read or
printed, since they may name private software versions.

Exit codes: 0 consistent; 1 a missing or unreadable manifest, a different
shard count or a missing shard file; 2 usage error.
"""

import json
import pathlib
import sys


def problems(directory: pathlib.Path, wanted: int) -> list[str]:
    """List what is wrong with a shard directory.

    Args:
        directory: The shard directory.
        wanted: The number of shards the run was started with.

    Returns:
        One line per problem; empty when the directory fits.
    """
    try:
        manifest = json.loads((directory / "manifest.json").read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return ["manifest.json is missing or not JSON"]
    found = manifest.get("shards") if isinstance(manifest, dict) else None
    if not isinstance(found, int) or isinstance(found, bool):
        return ["manifest.json has no integer shards field"]
    if found != wanted:
        return [f"manifest.json names {found} shards, the input asks for {wanted}"]
    missing = [k for k in range(wanted) if not (directory / f"shard-{k}.json").is_file()]
    if missing:
        return ["shard files missing for: " + " ".join(str(k) for k in missing)]
    return []


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) != 2 or not argv[1].isdigit():
        print("usage: manifest.py DIR N", file=sys.stderr)
        return 2
    found = problems(pathlib.Path(argv[0]), int(argv[1]))
    for line in found:
        print(line)
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
