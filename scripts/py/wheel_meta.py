"""Check a wheel's METADATA for the expected version and Source-Commit URL.

Usage:
    python3 -I wheel_meta.py WHEEL VERSION SOURCE_COMMIT_URL

Exit codes: 0 both lines present, 1 a line is missing (named on standard
error), 2 usage error.
"""

import sys
import zipfile


def problems(metadata: str, version: str, url: str) -> list[str]:
    """List what the METADATA text lacks.

    Args:
        metadata: The METADATA file as text.
        version: Expected ``Version:``.
        url: Expected ``Project-URL: Source-Commit`` value.

    Returns:
        Names of the missing lines; empty when both are present.
    """
    lines = metadata.splitlines()
    missing = []
    if f"Version: {version}" not in lines:
        missing.append("METADATA version")
    if f"Project-URL: Source-Commit, {url}" not in lines:
        missing.append("METADATA Source-Commit")
    return missing


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) != 3:
        print("usage: wheel_meta.py WHEEL VERSION URL", file=sys.stderr)
        return 2
    wheel, version, url = argv
    with zipfile.ZipFile(wheel) as archive:
        name = next(n for n in archive.namelist() if n.endswith(".dist-info/METADATA"))
        metadata = archive.read(name).decode("utf-8")
    missing = problems(metadata, version, url)
    for item in missing:
        print(item, file=sys.stderr)
    return 1 if missing else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
