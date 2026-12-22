"""Dev-version rules of the dev-wheel workflow.

Usage:
    python3 -I version.py stamp UNIX_SECONDS
    python3 -I version.py base PYPROJECT_TOML [OVERRIDE]

``stamp`` prints ``devYYYYMMDDHHMMSS`` for a commit time in UTC, the suffix
both wheels of one commit share. ``base`` prints the base X.Y.Z of the next
dev build: OVERRIDE when it is given and non-empty; otherwise
``[tool.spectrafit] next_version`` when the file has it (X.Y.Z); otherwise, with
``[project].version`` of the file being a release X.Y.Z, X.Y.(Z+1), and with
X.Y.Z.devN, X.Y.Z (a local part ``+...`` is ignored). Any other version form
(rc, a, b, post) exits 1 with a message on standard error.

Exit codes: 0 success, 1 unsupported version, 2 usage error.
"""

import datetime
import re
import sys
import tomllib

_VERSION = re.compile(r"([0-9]+)\.([0-9]+)\.([0-9]+)(\.dev[0-9]*)?(\+.*)?")


def stamp(seconds: int) -> str:
    """Format a Unix time as the dev suffix.

    Args:
        seconds: Committer time in Unix seconds.

    Returns:
        ``dev`` followed by the UTC time as YYYYMMDDHHMMSS.
    """
    moment = datetime.datetime.fromtimestamp(seconds, datetime.UTC)
    return "dev" + moment.strftime("%Y%m%d%H%M%S")


def planned_base(data: dict) -> str | None:
    """Read the base that the project file states itself.

    Args:
        data: The parsed pyproject.toml.

    Returns:
        ``[tool.spectrafit] next_version``, or None when the key is missing.

    Raises:
        ValueError: The key is there but is not X.Y.Z.
    """
    base = data.get("tool", {}).get("spectrafit", {}).get("next_version")
    if base is None:
        return None
    if not isinstance(base, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", base):
        raise ValueError("next_version must be X.Y.Z")
    return base


def next_base(version: str) -> str:
    """Derive the base of the next dev build from a project version.

    Args:
        version: ``[project].version`` of pyproject.toml.

    Returns:
        X.Y.Z of the next release.

    Raises:
        ValueError: The version is not X.Y.Z or X.Y.Z.devN (optionally with a
            local part).
    """
    match = _VERSION.fullmatch(version)
    if match is None:
        raise ValueError("unsupported [project].version form")
    major, minor, patch = (int(group) for group in match.group(1, 2, 3))
    return f"{major}.{minor}.{patch if match.group(4) else patch + 1}"


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) == 2 and argv[0] == "stamp" and argv[1].isdigit():
        print(stamp(int(argv[1])))
        return 0
    if len(argv) in (2, 3) and argv[0] == "base":
        if len(argv) == 3 and argv[2]:
            print(argv[2])
            return 0
        with open(argv[1], "rb") as handle:
            data = tomllib.load(handle)
        try:
            print(planned_base(data) or next_base(data["project"]["version"]))
        except ValueError as error:
            print(error, file=sys.stderr)
            return 1
        return 0
    print("usage: version.py stamp SECONDS | base PYPROJECT [OVERRIDE]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
