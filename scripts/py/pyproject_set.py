"""Set the version and a Source-Commit URL in a pyproject.toml, in place.

Usage:
    python3 -I pyproject_set.py PYPROJECT_TOML VERSION SOURCE_COMMIT_URL

Replaces the first top-level ``version = "..."`` line and adds
``Source-Commit = "<url>"`` as the first entry of ``[project.urls]``, then
parses the file again and checks both values. Used only on the throw-away
checkout of the build job.

Exit codes: 0 success, 1 the file lacks the version line or the
``[project.urls]`` table, or the result does not parse to the given values;
2 usage error.
"""

import re
import sys
import tomllib


def rewrite(text: str, version: str, url: str) -> str:
    """Return the file text with the version and Source-Commit set.

    Args:
        text: pyproject.toml as text.
        version: The version to set.
        url: The Source-Commit URL to add.

    Returns:
        The new text.

    Raises:
        ValueError: The version line or the ``[project.urls]`` table is
            missing, or the result does not hold the given values.
    """
    text, count = re.subn(r'(?m)^version = "[^"]*"$', f'version = "{version}"', text, count=1)
    if count != 1:
        raise ValueError("no version line")
    text, count = re.subn(
        r"(?m)^\[project\.urls\]$", f'[project.urls]\nSource-Commit = "{url}"', text, count=1
    )
    if count != 1:
        raise ValueError("no [project.urls] table")
    data = tomllib.loads(text)
    if data["project"]["version"] != version or data["project"]["urls"]["Source-Commit"] != url:
        raise ValueError("pyproject.toml does not hold the values after the rewrite")
    return text


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) != 3:
        print("usage: pyproject_set.py PYPROJECT VERSION URL", file=sys.stderr)
        return 2
    path, version, url = argv
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    try:
        text = rewrite(text, version, url)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 1
    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
