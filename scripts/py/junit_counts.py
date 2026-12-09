"""Count the test outcomes of a JUnit XML report, without naming any test.

Usage:
    python3 -I junit_counts.py JUNIT_XML

Prints four ``key=value`` lines: ``tests``, ``failures``, ``errors`` and
``skipped``, each the count of ``<testcase>`` elements (failures and errors
counted per test case, so a test with both counts once as an error). Test
names, messages and tracebacks are never printed: the report may quote
private source.

Exit codes: 0 counted, 3 the file is missing or not XML (pytest ended before
writing it), 2 usage error.
"""

import sys
import xml.etree.ElementTree as ET


def count(root: ET.Element) -> dict[str, int]:
    """Count the test cases of a parsed report by outcome.

    Args:
        root: The ``<testsuites>`` or ``<testsuite>`` element.

    Returns:
        ``tests``, ``failures``, ``errors`` and ``skipped``.
    """
    totals = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
    for case in root.iter("testcase"):
        totals["tests"] += 1
        if case.find("error") is not None:
            totals["errors"] += 1
        elif case.find("failure") is not None:
            totals["failures"] += 1
        elif case.find("skipped") is not None:
            totals["skipped"] += 1
    return totals


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) != 1:
        print("usage: junit_counts.py JUNIT_XML", file=sys.stderr)
        return 2
    try:
        root = ET.parse(argv[0]).getroot()
    except (OSError, ET.ParseError):
        return 3
    for key, value in count(root).items():
        print(f"{key}={value}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
