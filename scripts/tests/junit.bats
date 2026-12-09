#!/usr/bin/env bats
# Outcome counts of scripts/py/junit_counts.py on synthetic reports.

load helpers

@test "counts each test case once by outcome" {
    cat >"$BATS_TEST_TMPDIR/j.xml" <<'XML'
<testsuites><testsuite name="pytest" tests="5">
<testcase classname="a" name="t1"/>
<testcase classname="a" name="t2"><failure message="m">tb</failure></testcase>
<testcase classname="a" name="t3"><error message="m"/></testcase>
<testcase classname="a" name="t4"><failure/><error/></testcase>
<testcase classname="a" name="t5"><skipped/></testcase>
</testsuite></testsuites>
XML
    run python3 -I "$ROOT/scripts/py/junit_counts.py" "$BATS_TEST_TMPDIR/j.xml"
    [ "$status" -eq 0 ]
    [ "$output" = $'tests=5\nfailures=1\nerrors=2\nskipped=1' ]
}

@test "never prints a test name" {
    printf '<testsuite><testcase classname="c" name="secret_name"><failure>secret_trace</failure></testcase></testsuite>' >"$BATS_TEST_TMPDIR/j.xml"
    run python3 -I "$ROOT/scripts/py/junit_counts.py" "$BATS_TEST_TMPDIR/j.xml"
    [[ $output != *secret* ]] || false
}

@test "a missing or broken report exits 3 silently" {
    run python3 -I "$ROOT/scripts/py/junit_counts.py" "$BATS_TEST_TMPDIR/none.xml"
    [ "$status" -eq 3 ]
    [ -z "$output" ]
    printf '<testsuite>' >"$BATS_TEST_TMPDIR/bad.xml"
    run python3 -I "$ROOT/scripts/py/junit_counts.py" "$BATS_TEST_TMPDIR/bad.xml"
    [ "$status" -eq 3 ]
}
