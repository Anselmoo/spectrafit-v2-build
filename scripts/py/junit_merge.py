"""Join the JUnit XML reports of two passes over one shard into one report.

Usage:
    python3 -I junit_merge.py OUT_XML JUNIT_XML [JUNIT_XML ...]

Every ``<testsuite>`` of the inputs is written, unchanged, under one
``<testsuites>`` element. Nothing of a report is printed: it may quote
private source.

Exit codes: 0 written, 3 an input is missing or not XML (a pass ended before
writing it; OUT_XML holds the readable ones, and is not written when there is
none) or OUT_XML could not be written, 2 usage error.
"""

import sys
import xml.etree.ElementTree as ET


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) < 2:
        print("usage: junit_merge.py OUT_XML JUNIT_XML [JUNIT_XML ...]", file=sys.stderr)
        return 2
    merged = ET.Element("testsuites")
    readable = 0
    for name in argv[1:]:
        try:
            root = ET.parse(name).getroot()
        except (OSError, ValueError, LookupError, ET.ParseError):
            continue
        merged.extend([root] if root.tag == "testsuite" else list(root))
        readable += 1
    if readable == 0:
        return 3
    try:
        ET.ElementTree(merged).write(argv[0], encoding="utf-8", xml_declaration=True)
    except OSError:
        return 3
    return 0 if readable == len(argv) - 1 else 3


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
