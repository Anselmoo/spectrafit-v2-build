"""Run pytest with a limit for the whole run, and leave a report also when it is ended.

Usage:
    python3 -P watched_pytest.py SECONDS RECORD UNENDED JUNIT_XML [PYTEST_ARG ...]

pytest writes its JUnit report only when it ends by itself. So this script
runs it in a process of its own and keeps each start and each result of a
test in RECORD (one JSON list per line) as it happens; with pytest-xdist that
is done in the controlling process, for the tests of all workers. After
SECONDS the process and all it started are killed.

UNENDED gets the ids of the tests that started and have no end, one per line;
it is empty when there are none. If pytest left no JUNIT_XML, one is made from
RECORD: each test that ended with its outcome and the text of its failure, and
each one in UNENDED as an error. Tests that never started are not in it.

Nothing is printed here; pytest's own output names tests, so the caller keeps
it private.

Exit codes: pytest's own, 124 when the limit ended it, 2 usage error.
"""

import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import xml.etree.ElementTree as ET

LIMIT_EXIT = 124
_NOT_XML = re.compile("[^\t\n\r\x20-\ud7ff\ue000-\ufffd\U00010000-\U0010ffff]")


class Recorder:
    """A pytest plugin that writes each start and each result of a test at once."""

    def __init__(self, path: str) -> None:
        """Open the record.

        Args:
            path: The file to write.
        """
        self._file = open(path, "w", encoding="utf-8")

    def _write(self, *entry: str) -> None:
        self._file.write(json.dumps(entry) + "\n")
        self._file.flush()

    def pytest_runtest_logstart(self, nodeid: str) -> None:
        """Record that a test starts.

        Args:
            nodeid: Its id.
        """
        self._write("start", nodeid)

    def pytest_runtest_logreport(self, report) -> None:
        """Record the result of one phase of a test.

        Args:
            report: pytest's report; its ``when`` is none of the three phases
                when pytest-xdist reports a worker that ended during the test.
        """
        text = "" if report.passed else str(report.longrepr)
        self._write("result", report.nodeid, report.when, report.outcome, text)


def read_record(path: pathlib.Path) -> tuple[dict[str, tuple[str, str]], list[str]]:
    """Read a record.

    Args:
        path: The file; a last line that was cut off is passed over.

    Returns:
        The outcome (``passed``, ``skipped``, ``failure`` or ``error``) and
        text of each test that ended, and the ids of those that did not.
    """
    found: dict[str, tuple[str, str]] = {}
    open_tests: dict[str, None] = {}
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return {}, []
    for line in lines:
        try:
            kind, nodeid, *result = json.loads(line)
        except ValueError:
            continue
        if kind == "start":
            open_tests[nodeid] = None
            continue
        when, outcome, text = result
        if outcome == "failed":
            outcome = "failure" if when == "call" else "error"
        if outcome != "passed" or nodeid not in found:
            found[nodeid] = (outcome, text)
        if when not in ("setup", "call"):
            open_tests.pop(nodeid, None)
    return {n: found[n] for n in found if n not in open_tests}, list(open_tests)


def report_of(ended: dict[str, tuple[str, str]], unended: list[str]) -> ET.Element:
    """Make a JUnit report.

    Args:
        ended: Outcome and text by test id.
        unended: The ids of the tests without an end.

    Returns:
        The ``<testsuites>`` element, its names as pytest writes them.
    """
    root = ET.Element("testsuites")
    suite = ET.SubElement(root, "testsuite", name="pytest")
    never = ("error", "the test started and never ended")
    for nodeid, (outcome, text) in (*ended.items(), *((n, never) for n in unended)):
        plain, bracket, parameters = nodeid.partition("[")
        file, *names = _NOT_XML.sub("?", plain).split("::")
        place = [file.removesuffix(".py").replace("/", "."), *names[:-1]]
        name = "".join(names[-1:]) + _NOT_XML.sub("?", bracket + parameters)
        case = ET.SubElement(suite, "testcase", classname=".".join(place), name=name)
        if outcome != "passed":
            text = _NOT_XML.sub("?", text)
            ET.SubElement(case, outcome, message=text[:200]).text = text
    return root


def end_all(process: subprocess.Popen[bytes]) -> None:
    """Kill a process and what it started.

    Args:
        process: A process that leads a session of its own, except on Windows.
    """
    if sys.platform == "win32":
        tool = os.path.join(os.environ.get("SYSTEMROOT", r"C:\Windows"), "System32", "taskkill.exe")
        try:
            subprocess.run([tool, "/T", "/F", "/PID", str(process.pid)], timeout=60, check=False)
        except (OSError, subprocess.TimeoutExpired):
            pass
        process.kill()
    else:
        os.killpg(process.pid, signal.SIGKILL)
    try:
        process.wait(timeout=60)
    except subprocess.TimeoutExpired:
        pass


def main(argv: list[str]) -> int:
    """Run the command line.

    Args:
        argv: Arguments after the script name.

    Returns:
        The exit code.
    """
    if len(argv) >= 2 and argv[0] == "--child":
        import pytest

        return int(pytest.main(argv[2:], plugins=[Recorder(argv[1])]))
    if len(argv) < 4 or not argv[0].isdigit():
        print("usage: watched_pytest.py SECONDS RECORD UNENDED JUNIT_XML [ARG ...]", file=sys.stderr)
        return 2
    record, unended_file, junit = (pathlib.Path(name) for name in argv[1:4])
    command = [sys.executable, "-P", __file__, "--child", str(record)]
    command += [f"--junitxml={junit}", *argv[4:]]
    process = subprocess.Popen(command, start_new_session=sys.platform != "win32")
    try:
        code = process.wait(timeout=int(argv[0]))
    except subprocess.TimeoutExpired:
        end_all(process)
        code = LIMIT_EXIT
    ended, unended = read_record(record)
    unended_file.write_text("".join(n + "\n" for n in unended), encoding="utf-8")
    if not junit.is_file():
        ET.ElementTree(report_of(ended, unended)).write(junit, "utf-8", xml_declaration=True)
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
