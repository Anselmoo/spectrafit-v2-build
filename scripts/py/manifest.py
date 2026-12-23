"""Check a shard directory against the requested number of shards.

Usage:
    python3 -I manifest.py DIR N

DIR must hold ``manifest.json`` whose list ``shards`` names ``shard-<k>.json``
for k = 0..N-1 in this order, and each of these files. Only the two numbers and the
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
    except (OSError, UnicodeDecodeError, ValueError, RecursionError):
        return ["manifest.json is missing or not JSON"]
    found = manifest.get("shards") if isinstance(manifest, dict) else None
    if not isinstance(found, list):
        return ["manifest.json has no list of shards"]
    if len(found) != wanted:
        return [f"manifest.json names {len(found)} shards, the input asks for {wanted}"]
    if found != [f"shard-{k}.json" for k in range(wanted)]:
        return ["manifest.json does not list shard-0.json, shard-1.json, ... in order"]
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
