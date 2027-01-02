#!/usr/bin/env bats
# scripts/py/watched_pytest.py with a stand-in for the pytest package, which
# calls the plugin as pytest does.

load helpers

setup() {
    cd "$BATS_TEST_TMPDIR" || return 1
    mkdir stub
    cat >stub/pytest.py <<'PY'
import os
import pathlib
import subprocess
import sys
import time
from types import SimpleNamespace


def main(args, plugins):
    plugin = plugins[0]

    def phase(nodeid, when, outcome="passed", text=""):
        plugin.pytest_runtest_logreport(
            SimpleNamespace(
                nodeid=nodeid, when=when, outcome=outcome, longrepr=text, passed=outcome == "passed"
            )
        )

    def test(nodeid, setup="passed", call="passed", teardown="passed"):
        plugin.pytest_runtest_logstart(nodeid=nodeid)
        phase(nodeid, "setup", setup, "why \x00 <setup>")
        if setup == "passed":
            phase(nodeid, "call", call, "why <call>")
        phase(nodeid, "teardown", teardown, "why <teardown>")

    test("tests/sub/test_a.py::test_good[x::y]")
    test("tests/test_a.py::Case::test_bad", call="failed")
    test("tests/test_a.py::test_setup", setup="failed")
    test("tests/test_a.py::test_teardown", teardown="failed")
    test("tests/test_a.py::test_skip", setup="skipped")
    plugin.pytest_runtest_logstart(nodeid="tests/test_a.py::test_crash")
    phase("tests/test_a.py::test_crash", "???", "failed", "worker ended")
    if "report" in args:
        junit = next(a for a in args if a.startswith("--junitxml="))
        pathlib.Path(junit.partition("=")[2]).write_text("<testsuites/>")
        return 1
    plugin.pytest_runtest_logstart(nodeid="tests/test_a.py::test_hang")
    phase("tests/test_a.py::test_hang", "setup")
    if "hang" in args:
        child = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(300)"])
        pathlib.Path("pids").write_text(f"{os.getpid()}\n{child.pid}\n")
        time.sleep(300)
    return 3
PY
}

watched() {
    PYTHONPATH="$BATS_TEST_TMPDIR/stub" run python3 -P "$ROOT/scripts/py/watched_pytest.py" "$1" record unended j.xml "$2"
}

@test "a run past its limit is killed with its children and still has a report" {
    local pid
    watched 3 hang
    [ "$status" -eq 124 ]
    [ -z "$output" ]
    [ "$(cat unended)" = tests/test_a.py::test_hang ]
    [ "$(wc -l <pids)" -eq 2 ]
    while read -r pid; do
        ! ps -o stat= -p "$pid" | grep -q '^[^Z]' || false
    done <pids
    run python3 -I "$ROOT/scripts/py/junit_counts.py" j.xml
    [ "$output" = $'tests=7\nfailures=1\nerrors=4\nskipped=1' ]
    grep -qF '<testcase classname="tests.sub.test_a" name="test_good[x::y]" />' j.xml
    grep -qF '<testcase classname="tests.test_a.Case" name="test_bad"><failure message="why &lt;call&gt;">' j.xml
    grep -qF 'why ? &lt;setup&gt;' j.xml
    grep -qF 'never ended' j.xml
}

@test "a run that ends without a report gets one and keeps its exit code" {
    watched 60 stop
    [ "$status" -eq 3 ]
    run python3 -I "$ROOT/scripts/py/junit_counts.py" j.xml
    [ "${lines[0]}" = tests=7 ]
}

@test "a report of pytest itself is left as it is" {
    watched 60 report
    [ "$status" -eq 1 ]
    [ "$(cat j.xml)" = '<testsuites/>' ]
    [ -f unended ]
    [ ! -s unended ]
}

@test "a wrong command line is refused" {
    watched x hang
    [ "$status" -eq 2 ]
    [ ! -e record ]
}
