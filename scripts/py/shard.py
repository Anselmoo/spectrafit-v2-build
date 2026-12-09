"""Test-id sharding and the shard summary of the pytest-shards workflow.

Usage:
    python3 -I shard.py ids COLLECT_OUTPUT IDS_OUT
    python3 -I shard.py assign IDS N K ARGS_OUT
    python3 -I shard.py summary COUNTS_DIR N

``ids`` reads the output of ``pytest --collect-only -q``: the node ids up to
the first empty line, then the ``N tests collected`` (or ``N/M tests
collected``) footer, whose N must equal the number of ids. It writes the
sorted ids to IDS_OUT and prints ``collected=<count>`` and
``digest=<sha256 of the sorted ids, one per line>``.

``assign`` writes to ARGS_OUT, one per line (a pytest ``@file``), the ids
whose ``sha256(id) mod N`` is K, and prints ``assigned=<count>``. Every
shard computes the same split from the same id list, so the shards together
run each collected test exactly once.

``summary`` reads ``counts-shard-<k>.txt`` for k = 0..N-1 from COUNTS_DIR
(``key=value`` lines, all values integers except ``digest``) and checks:
every shard is present; all agree on ``shards``, ``collected`` and
``digest``; the ``assigned`` counts add up to ``collected``; each shard ran
as many tests as it was assigned; no failure, no error, pytest exit 0. It
prints one line of integers per shard and a total line, and one line per
problem.

Nothing here prints a test id: the ids are private and go only into files.

Exit codes: 0 success; 1 a refused collection output (``ids``) or a failed
summary check (``summary``); 2 usage error.
"""

import hashlib
import pathlib
import re
import sys

_FOOTER = re.compile(r"^(\d+)(?:/\d+)? tests? collected")
_INT_KEYS = (
    "format",
    "shard",
    "shards",
    "collected",
    "assigned",
    "tests",
    "failures",
    "errors",
    "skipped",
    "pytest_exit",
)


def parse_collection(text: str) -> list[str]:
    """Extract the sorted node ids from ``pytest --collect-only -q`` output.

    Args:
        text: The collection output.

    Returns:
        The node ids, sorted.

    Raises:
        ValueError: No footer, a footer count that differs from the ids, or
            a line before the first empty line that is not a node id.
    """
    lines = text.splitlines()
    ids: list[str] = []
    rest_start = len(lines)
    for index, line in enumerate(lines):
        if not line.strip():
            rest_start = index + 1
            break
        if "::" not in line:
            raise ValueError("a line of the collection is not a node id")
        ids.append(line)
    footer = next(
        (m for m in (_FOOTER.match(line) for line in lines[rest_start:]) if m is not None), None
    )
    if footer is None:
        raise ValueError("no 'tests collected' line in the collection output")
    if int(footer.group(1)) != len(ids):
        raise ValueError(f"the footer counts {footer.group(1)} tests, the list has {len(ids)}")
    return sorted(ids)


def digest(ids: list[str]) -> str:
    """Hash an id list.

    Args:
        ids: Sorted node ids.

    Returns:
        sha256 hex digest of the ids, one per line.
    """
    return hashlib.sha256("".join(i + "\n" for i in ids).encode("utf-8")).hexdigest()


def shard_of(node_id: str, shards: int) -> int:
    """Name the shard of a test.

    Args:
        node_id: A pytest node id.
        shards: Number of shards, at least 1.

    Returns:
        ``sha256(node_id) mod shards``.
    """
    return int(hashlib.sha256(node_id.encode("utf-8")).hexdigest(), 16) % shards


def read_counts(path: pathlib.Path) -> dict[str, str]:
    """Read one counts file.

    Args:
        path: ``counts-shard-<k>.txt``.

    Returns:
        Its ``key=value`` pairs.

    Raises:
        ValueError: A malformed line, a missing key or a non-integer value.
    """
    values: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        key, sep, value = line.partition("=")
        if not sep:
            raise ValueError("malformed line")
        values[key] = value
    for key in _INT_KEYS:
        if not values.get(key, "").isdigit():
            raise ValueError(f"{key} is missing or not an integer")
    if not re.fullmatch(r"[0-9a-f]{64}", values.get("digest", "")):
        raise ValueError("digest is missing or malformed")
    return values


def summarize(directory: pathlib.Path, shards: int) -> tuple[list[str], list[str]]:
    """Check the counts files of all shards.

    Args:
        directory: Where the counts files are.
        shards: The number of shards the run was planned with.

    Returns:
        The report lines (integers only) and the problems found.
    """
    report: list[str] = []
    problems: list[str] = []
    found: dict[int, dict[str, str]] = {}
    for k in range(shards):
        path = directory / f"counts-shard-{k}.txt"
        if not path.is_file():
            problems.append(f"shard {k}: counts file missing (shard lost)")
            continue
        try:
            found[k] = read_counts(path)
        except (OSError, UnicodeDecodeError, ValueError) as error:
            problems.append(f"shard {k}: counts file unreadable: {error}")
    keys = ("tests", "failures", "errors", "skipped")
    for k, values in sorted(found.items()):
        report.append(
            f"shard {k}: assigned {values['assigned']}, "
            + ", ".join(f"{key} {values[key]}" for key in keys)
            + f", pytest_exit {values['pytest_exit']}"
        )
        if int(values["shard"]) != k or int(values["shards"]) != shards:
            problems.append(f"shard {k}: file names shard {values['shard']} of {values['shards']}")
        if values["tests"] != values["assigned"]:
            problems.append(f"shard {k}: ran {values['tests']} tests of {values['assigned']} assigned")
        if int(values["failures"]) or int(values["errors"]):
            problems.append(f"shard {k}: {values['failures']} failures, {values['errors']} errors")
        if int(values["pytest_exit"]):
            problems.append(f"shard {k}: pytest exit {values['pytest_exit']}")
    if found:
        collected = {v["collected"] for v in found.values()}
        digests = {v["digest"] for v in found.values()}
        if len(collected) != 1 or len(digests) != 1:
            problems.append("shards disagree on the collected test list (count or digest)")
        total = sum(int(v["assigned"]) for v in found.values())
        if len(found) == shards and len(collected) == 1 and total != int(next(iter(collected))):
            problems.append(f"assigned tests add up to {total}, collected {next(iter(collected))}")
        sums = {key: sum(int(v[key]) for v in found.values()) for key in keys}
        report.append(
            f"total: {len(found)}/{shards} shards, collected "
            + "/".join(sorted(collected))
            + ", "
            + ", ".join(f"{key} {sums[key]}" for key in keys)
        )
    return report, problems


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) == 3 and argv[0] == "ids":
        text = pathlib.Path(argv[1]).read_text(encoding="utf-8", errors="replace")
        try:
            ids = parse_collection(text)
        except ValueError as error:
            print(error, file=sys.stderr)
            return 1
        pathlib.Path(argv[2]).write_text("".join(i + "\n" for i in ids), encoding="utf-8")
        print(f"collected={len(ids)}")
        print(f"digest={digest(ids)}")
        return 0
    if len(argv) == 5 and argv[0] == "assign" and argv[2].isdigit() and argv[3].isdigit():
        shards, k = int(argv[2]), int(argv[3])
        if not 0 <= k < shards:
            print("K must be in 0..N-1", file=sys.stderr)
            return 2
        ids = pathlib.Path(argv[1]).read_text(encoding="utf-8").splitlines()
        mine = [i for i in ids if shard_of(i, shards) == k]
        pathlib.Path(argv[4]).write_text("".join(i + "\n" for i in mine), encoding="utf-8")
        print(f"assigned={len(mine)}")
        return 0
    if len(argv) == 3 and argv[0] == "summary" and argv[2].isdigit() and int(argv[2]) >= 1:
        report, problems = summarize(pathlib.Path(argv[1]), int(argv[2]))
        for line in report:
            print(line)
        for line in problems:
            print("problem: " + line)
        return 1 if problems else 0
    print("usage: shard.py ids OUT IDS | assign IDS N K ARGS | summary DIR N", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
