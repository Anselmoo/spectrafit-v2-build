#!/usr/bin/env bats
# The test suite on two systems: scripts/systems/systems.sh with a small
# project made on the spot and a stub `uv`. All names and outputs are
# synthetic; their private markers must stay off the public output.

load helpers

SHA_A=0123456789abcdef0123456789abcdef01234567

setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    export SHA=$SHA_A SYSTEM=windows-latest PART=3
    export UV_LOG="$BATS_TEST_TMPDIR/uv.log"
    SRC="$RUNNER_TEMP/private/src"
    COUNTS="$RUNNER_TEMP/public/counts-windows-latest-3.txt"
    mkdir -p "$SRC/tests/sub" "$BATS_TEST_TMPDIR/bin"
    : >"$GITHUB_OUTPUT"
    # One file in each part, two in part 3, and one that is no test file.
    for n in 1 2 private_marker b 4 5 6 7; do
        : >"$SRC/tests/test_$n.py"
    done
    : >"$SRC/tests/sub/test_8.py"
    : >"$SRC/tests/helper.py"
    git init -q "$SRC"
    git -C "$SRC" add tests
    # Two tests, one of them serial, and none of a group unless TESTS_GROUP is set. CR line ends, as Python writes them on
    # Windows. TESTS_RED names the pass that fails, TESTS_LOSE one that runs
    # nothing, TESTS_CRASH one that ends without a report.
    cat >"$BATS_TEST_TMPDIR/bin/uv" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$UV_LOG"
case "$*" in
    *'python -I '*)
        # What a package prints at the start of Python.
        echo private_marker
        echo private_marker >&2
        while [[ $1 != -I ]]; do shift; done; exec python3 "$@" ;;
    *tools.suite_parts*)
        case "$*" in
            *' 3') printf "${DEAL:-tests/test_private_marker.py\\r\\ntests/test_b.py\\r\\n}" ;;
            *' 8') printf 'tests/sub/test_8.py\r\n' ;;
            *) printf 'tests/test_%s.py\r\n' "${*: -1}" ;;
        esac
        exit "${DEAL_EXIT:-0}" ;;
    *--collect-only*)
        # COLLECT_ERRORS: the list of files with an error and the count, as pytest prints them.
        if [[ -n ${COLLECT_ERRORS:-} ]]; then
            printf 'tests/test_b.py::b\r\n\r\nE   private_marker\r\n'
            printf "$COLLECT_ERRORS"
            exit 2
        fi
        printf 'tests/test_private_marker.py::a\r\ntests/test_b.py::b\r\n\r\n2 tests collected in 0.1s\r\n'
        exit "${COLLECT_EXIT:-0}" ;;
esac
pass=parallel
[[ "$*" != *' and serial '* ]] || pass=serial
[[ "$*" != *' and xdist_group '* ]] || pass=groups
echo "private_marker $pass"
echo private_marker >>"$GITHUB_STEP_SUMMARY"
# run -q python -P watched_pytest.py LIMIT RECORD UNENDED JUNIT_XML ...
xml=$9
: >"$8"
if [[ ${TESTS_HANG:-} == "$pass" ]]; then
    echo private_marker >"$8"
    echo '<testsuites><testsuite><testcase name="private_marker"><error/></testcase></testsuite></testsuites>' >"$xml"
    exit 124
fi
[[ ${TESTS_CRASH:-} != "$pass" ]] || exit 3
if [[ ${TESTS_LOSE:-} == "$pass" || ($pass == groups && -z ${TESTS_GROUP:-}) ]]; then
    echo '<testsuites><testsuite/></testsuites>' >"$xml"
    exit 5
fi
if [[ ${TESTS_RED:-} == "$pass" ]]; then
    echo '<testsuites><testsuite><testcase name="private_marker"><failure/></testcase></testsuite></testsuites>' >"$xml"
    exit 1
fi
echo '<testsuites><testsuite><testcase name="private_marker"/></testsuite></testsuites>' >"$xml"
STUB
    chmod +x "$BATS_TEST_TMPDIR/bin/uv"
    PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

systems() {
    run "$ROOT/scripts/systems/systems.sh" "$@"
}

# Runs the part and then its verdict; the names of tests must stay private.
part() {
    systems run
    [ "$status" -eq 0 ]
    [[ $output != *private_marker* ]] || false
    systems verdict
    [[ $output != *private_marker* ]] || false
}

@test "plan: only a full commit SHA is accepted" {
    printf '{"inputs": {"commit": "%s"}}' "$SHA_A" >"$GITHUB_EVENT_PATH"
    systems plan
    [ "$status" -eq 0 ]
    grep -qx "sha=$SHA_A" "$GITHUB_OUTPUT"
    printf '{"inputs": {"commit": "main"}}' >"$GITHUB_EVENT_PATH"
    systems plan
    [ "$status" -eq 1 ]
    [[ $output == *"commit must be a full 40-character commit SHA"* ]] || false
}

# Runs plan with the input PARTS.
plan_parts() {
    : >"$GITHUB_OUTPUT"
    printf '{"inputs": {"commit": "%s", "parts": "%s"}}' "$SHA_A" "$1" >"$GITHUB_EVENT_PATH"
    systems plan
}

@test "plan: no list of parts means all sixteen" {
    local value
    for value in '' '  '; do
        plan_parts "$value"
        [ "$status" -eq 0 ]
        [ "$(sed -n 's/^parts=//p' "$GITHUB_OUTPUT" | wc -w)" -eq 16 ]
        [ "$(sed -n 's/^matrix=//p' "$GITHUB_OUTPUT" | python3 -c 'import json, sys; print(len(json.load(sys.stdin)))')" -eq 16 ]
    done
}

@test "plan: a list of parts is taken once each and in order" {
    plan_parts 'macos-latest/1  windows-latest/6 macos-latest/1'
    [ "$status" -eq 0 ]
    grep -qx 'parts=windows-latest/6 macos-latest/1' "$GITHUB_OUTPUT"
    grep -qxF 'matrix=[{"system":"windows-latest","part":6},{"system":"macos-latest","part":1}]' "$GITHUB_OUTPUT"
}

@test "plan: a part that does not exist is refused, and nothing is set" {
    local value
    for value in 6 windows-latest windows-latest/0 windows-latest/9 ubuntu-latest/1 'windows-latest/6,7' \
        'windows-latest/6 x' '.*' 'windows.latest/6' '-e'; do
        plan_parts "$value"
        [ "$status" -eq 1 ]
        [ "$output" = "::error::parts must be empty or a list of SYSTEM/PART, such as windows-latest/6" ]
        [ ! -s "$GITHUB_OUTPUT" ]
    done
}

@test "only the two systems and the eight parts are accepted" {
    SYSTEM=private_marker systems verdict
    [ "$output" = "::error::SYSTEM is not one of the runner labels" ]
    for value in 0 9 '' x; do
        PART=$value systems verdict
        [ "$output" = "::error::PART must be in 1..8" ]
    done
}

# Commits a lock file that names SERVER to a new repository and fetches it.
fetch_from() {
    local server=$1 origin="$BATS_TEST_TMPDIR/$1.git"
    git init -q "$origin"
    git -C "$origin" config uploadpack.allowAnySHA1InWant true
    printf 'registry = "https://pypi.org/simple"\nurl = "https://%s/x.whl"\n' "$server" >"$origin/uv.lock"
    git -C "$origin" add uv.lock
    git -C "$origin" -c user.name=t -c user.email=t@example.invalid commit -q -m t
    SHA=$(git -C "$origin" rev-parse HEAD)
    export SOURCE_TOKEN=private_marker SOURCE_URL="file://${origin%.git}"
    RUNNER_TEMP="$BATS_TEST_TMPDIR/runner-$server" systems fetch
}

@test "fetch: a lock file with packages from PyPI only is accepted" {
    fetch_from files.pythonhosted.org
    [ "$status" -eq 0 ]
    [[ $output == *"project: fetched, packages from PyPI only" ]] || false
}

@test "fetch: the line ends of the commit are kept where git is set to change them" {
    export GIT_CONFIG_GLOBAL="$BATS_TEST_TMPDIR/gitconfig"
    git config --global core.autocrlf true
    fetch_from files.pythonhosted.org
    [ "$status" -eq 0 ]
    [ "$(tr -cd '\r' <"$BATS_TEST_TMPDIR/runner-files.pythonhosted.org/private/src/uv.lock" | wc -c)" -eq 0 ]
}

@test "fetch: a lock file with another package server is refused without its name" {
    fetch_from other-server.example
    [ "$status" -eq 1 ]
    [[ $output == *"::error::the lock file names a package server other than PyPI (address not shown)" ]] || false
    [[ $output != *other-server* ]] || false
}

@test "run: green passes, files and marks as dealt, private runner files" {
    export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/public-summary"
    : >"$GITHUB_STEP_SUMMARY"
    part
    [ "$status" -eq 0 ]
    [ "$output" = "windows-latest part 3: green, uncollected 0, collected 2, tests 2, failures 0, errors 0, skipped 0, pytest_exit 0" ]
    grep -q -- '-m tools.suite_parts 8 3$' "$UV_LOG"
    grep -q -- '-n auto --dist load -m not fuzz and not replay and not nightly and not serial and not xdist_group .*tests/test_private_marker.py tests/test_b.py$' "$UV_LOG"
    grep -q -- '-n auto --dist loadgroup --max-worker-restart=0 -m not fuzz and not replay and not nightly and not serial and xdist_group .*tests/test_private_marker.py tests/test_b.py$' "$UV_LOG"
    grep -q -- '-m not fuzz and not replay and not nightly and serial .*tests/test_private_marker.py tests/test_b.py$' "$UV_LOG"
    [ ! -s "$GITHUB_STEP_SUMMARY" ]
}

@test "run: every pass names its tests and ends one that takes too long" {
    part
    [ "$(grep -c -e watched_pytest "$UV_LOG")" -eq 3 ]
    [ "$(grep -c -e ' -v -o faulthandler_timeout=900 -o faulthandler_exit_on_timeout=true ' "$UV_LOG")" -eq 3 ]
}

@test "run: the limits of the three passes leave time in the job" {
    local job passes
    part
    passes=$(sed -n 's/.*watched_pytest\.py \([0-9]*\) .*/\1/p' "$UV_LOG" | tr '\n' ' ')
    [ "$passes" = "2700 960 960 " ]
    job=$(sed -n 's/^    timeout-minutes: //p' "$ROOT/.github/workflows/tests-systems.yml" | sort -n | tail -n 1)
    ((2700 + 960 + 960 + 600 <= job * 60))
}

@test "run: a pass ended by its limit is red, the next ones run, and the names stay private" {
    local pass
    export TESTS_GROUP=1
    for pass in parallel groups serial; do
        : >"$UV_LOG"
        export TESTS_HANG=$pass
        systems run
        [ "$status" -eq 0 ]
        [[ $output == *"the $pass pass was ended after its limit of "*"1 tests started and never ended (named only in the sealed file)"* ]] || false
        [[ $output != *private_marker* ]] || false
        [ "$(grep -c watched_pytest "$UV_LOG")" -eq 3 ]
        grep -qx errors=1 "$COUNTS"
        grep -qx pytest_exit=124 "$COUNTS"
        systems verdict
        [ "$status" -eq 1 ]
    done
}

@test "run: the tests of a group are counted with the others" {
    export TESTS_GROUP=1
    part
    grep -qx tests=3 "$COUNTS"
}

@test "run: a red test in any pass makes the part red, and all passes run" {
    local pass
    export TESTS_GROUP=1 TESTS_LOSE
    for pass in parallel groups serial; do
        TESTS_LOSE=serial
        [[ $pass != serial ]] || TESTS_LOSE=parallel
        export TESTS_RED=$pass
        part
        [ "$status" -eq 1 ]
        [[ ${lines[0]} == "windows-latest part 3: RED, uncollected 0, collected 2, tests 2, failures 1, errors 0,"*" pytest_exit 1" ]] || false
    done
}

@test "run: a pass that ends without a report is red" {
    export TESTS_CRASH=parallel
    part
    [ "$status" -eq 1 ]
    grep -qx pytest_exit=3 "$COUNTS"
}

@test "run: a pass that runs fewer tests than were collected is red" {
    export TESTS_LOSE=parallel
    part
    [ "$status" -eq 1 ]
    grep -qx tests=1 "$COUNTS"
    grep -qx pytest_exit=0 "$COUNTS"
}

@test "run: a file in no part, in two parts or unknown stops the part, a missing line end does not" {
    local deal
    for deal in 'tests/test_b.py\n' 'tests/test_private_marker.py\ntests/test_b.py\ntests/test_4.py\n' \
        'tests/test_private_marker.py\ntests/test_b.py\ntests/test_other.py\n' '\n'; do
        DEAL=$deal systems run
        [ "$status" -eq 1 ]
        [ "$output" = "::error::the parts do not hold every test file exactly once" ]
        [ ! -e "$COUNTS" ]
    done
    export DEAL='tests/test_private_marker.py\ntests/test_b.py'
    part
    [ "$status" -eq 0 ]
    grep -q -- 'and serial .*tests/test_private_marker.py tests/test_b.py$' "$UV_LOG"
}

@test "run: the counts file holds seven integers and nothing else" {
    part
    [ "$(cat "$COUNTS")" = $'uncollected=0\ncollected=2\ntests=2\nfailures=0\nerrors=0\nskipped=0\npytest_exit=0' ]
}

@test "run: files that cannot be dealt or collected stop the part, which has no counts then" {
    DEAL_EXIT=2 systems run
    [ "$status" -eq 1 ]
    COLLECT_EXIT=2 systems run
    [ "$status" -eq 1 ]
    [[ $output == *"the tests could not be collected (pytest exit 2, output only in the sealed file)"* ]] || false
    [[ $output != *private_marker* ]] || false
    [ ! -e "$COUNTS" ]
    systems verdict
    [ "$status" -eq 1 ]
}

@test "run: a file that cannot be collected makes the part red and the other files still run" {
    local error
    export TESTS_LOSE=serial
    for error in '' ' - ImportError: private_marker'; do
        export COLLECT_ERRORS="ERROR tests/test_private_marker.py$error\r\n1/2 tests collected (1 deselected), 1 error in 0.1s\r\n"
        : >"$UV_LOG"
        systems run
        [ "$status" -eq 0 ]
        [[ $output == *"windows-latest part 3: 1 files could not be collected (named only in the sealed file)"* ]] || false
        [[ $output != *private_marker* ]] || false
        systems verdict
        [ "$status" -eq 1 ]
        [[ ${lines[0]} == "windows-latest part 3: RED, uncollected 1, collected 1, tests 1, failures 0, errors 0, skipped 0, pytest_exit 0" ]] || false
        [ "$(cat "$RUNNER_TEMP/private/log/uncollected.txt")" = tests/test_private_marker.py ]
        [ "$(grep -c -- 'watched_pytest.* tests/test_b.py$' "$UV_LOG")" -eq 3 ]
        ! grep -e watched_pytest "$UV_LOG" | grep private_marker || false
    done
}

@test "run: an error that is no file of this part stops the part" {
    local text
    for text in 'ERROR tests/conftest.py\r\n1 test collected, 1 error in 0.1s\r\n' \
        'ERROR tests/test_private_marker.py\r\nERROR tests/sub\r\n1 test collected, 2 errors in 0.1s\r\n' \
        'ERROR tests/test_private_marker.py\r\n'; do
        COLLECT_ERRORS=$text systems run
        [ "$status" -eq 1 ]
        [[ $output == *"the tests could not be collected (pytest exit 2, output only in the sealed file)" ]] || false
        [[ $output != *private_marker* ]] || false
        [ ! -e "$COUNTS" ]
    done
}

@test "run: a part in which no file can be collected is red with its counts, and no pass runs" {
    export COLLECT_ERRORS='ERROR tests/test_private_marker.py\r\nERROR tests/test_b.py\r\nno tests collected, 2 errors in 0.1s\r\n'
    part
    [ "$status" -eq 1 ]
    [[ ${lines[0]} == "windows-latest part 3: RED, uncollected 2, collected 0, tests 0,"*" pytest_exit 2" ]] || false
    ! grep -e watched_pytest "$UV_LOG" || false
}

@test "seal: one sealed file, also when nothing ran, and nothing else is public" {
    command -v age >/dev/null || skip "age is not installed"
    systems seal
    [ "$status" -eq 0 ]
    [ "$(ls "$RUNNER_TEMP/public")" = result-windows-latest-3.age ]
    [ "$(head -n 1 "$RUNNER_TEMP/public/result-windows-latest-3.age")" = age-encryption.org/v1 ]
    [ -z "$(ls "$RUNNER_TEMP/private/sealed")" ]
}

@test "the sealed output is uploaded only when sealing succeeded" {
    local file="$ROOT/.github/workflows/tests-systems.yml"
    grep -A1 -e '- name: Upload the sealed output' "$file" | grep -qx "        if: always() && steps.seal.outcome == 'success'"
    grep -A1 -e '- name: Seal the output' "$file" | grep -qx '        id: seal'
}

# Writes the counts of all parts of both systems, all green.
all_counts() {
    local system part
    export TEST_RESULT=success ASKED_PARTS
    ASKED_PARTS=$(echo windows-latest/{1..8} macos-latest/{1..8})
    mkdir -p "$BATS_TEST_TMPDIR/counts"
    for system in windows-latest macos-latest; do
        for part in 1 2 3 4 5 6 7 8; do
            printf 'uncollected=0\ncollected=5\ntests=5\nfailures=0\nerrors=0\nskipped=1\npytest_exit=0\n' \
                >"$BATS_TEST_TMPDIR/counts/counts-$system-$part.txt"
        done
    done
}

@test "summary: sixteen green parts pass with the sums of each system" {
    all_counts
    systems summary "$BATS_TEST_TMPDIR/counts"
    [ "$status" -eq 0 ]
    [[ $output == *"macos-latest: collected 40"*"macos-latest: skipped 8"*"verdict: pass" ]] || false
    [[ $output != *"only "* ]] || false
}

@test "summary: a run of some parts checks these and says that it is not the whole" {
    all_counts
    rm "$BATS_TEST_TMPDIR"/counts/counts-macos-* "$BATS_TEST_TMPDIR"/counts/counts-windows-latest-[1-57-8].txt
    ASKED_PARTS=windows-latest/6 systems summary "$BATS_TEST_TMPDIR/counts"
    [ "$status" -eq 0 ]
    [[ $output == *"windows-latest: collected 5"*"only 1 of 16 parts were asked for"*"verdict: pass" ]] || false
    [[ $output != *macos* ]] || false
    ASKED_PARTS='windows-latest/6 windows-latest/7' systems summary "$BATS_TEST_TMPDIR/counts"
    [ "$status" -eq 1 ]
    [[ $output == *"windows-latest part 7: no counts, this part is lost"* ]] || false
}

@test "summary: a missing or malformed list of parts is refused" {
    local value
    all_counts
    for value in '' windows-latest/9; do
        ASKED_PARTS=$value systems summary "$BATS_TEST_TMPDIR/counts"
        [ "$status" -eq 1 ]
    done
}

@test "summary: green counts do not hide a test job that did not end well" {
    local result
    all_counts
    for result in failure cancelled ''; do
        TEST_RESULT=$result systems summary "$BATS_TEST_TMPDIR/counts"
        [ "$status" -eq 1 ]
        [[ $output == *"::error::the counts are green, but not every test job ended well" ]] || false
    done
}

@test "summary: a lost part makes the run red" {
    all_counts
    mv "$BATS_TEST_TMPDIR/counts/counts-macos-latest-8.txt" "$BATS_TEST_TMPDIR/lost"
    systems summary "$BATS_TEST_TMPDIR/counts"
    [ "$status" -eq 1 ]
    [[ $output == *"macos-latest part 8: no counts, this part is lost"*"::error::1 parts are red or lost" ]] || false
}

@test "summary: a malformed, an uncollected, a red and an empty part each make the run red" {
    local text
    for text in 'collected=x' $'collected=5\ntests=5\nfailures=0\nerrors=0\nskipped=0\npytest_exit=0' \
        $'uncollected=1\ncollected=5\ntests=5\nfailures=0\nerrors=0\nskipped=0\npytest_exit=0' \
        $'uncollected=0\ncollected=5\ntests=5\nfailures=1\nerrors=0\nskipped=0\npytest_exit=1' \
        $'uncollected=0\ncollected=0\ntests=0\nfailures=0\nerrors=0\nskipped=0\npytest_exit=0'; do
        all_counts
        printf '%s\n' "$text" >"$BATS_TEST_TMPDIR/counts/counts-macos-latest-8.txt"
        systems summary "$BATS_TEST_TMPDIR/counts"
        [ "$status" -eq 1 ]
        [[ $output == *"::error::1 parts are red or lost" ]] || false
    done
}

@test "the secrets of the workflow reach the fetch step only" {
    local file="$ROOT/.github/workflows/tests-systems.yml"
    [ "$(grep -c 'secrets\.' "$file")" -eq 2 ]
    [ "$(grep -A4 -e '- name: Fetch the project' "$file" | grep -c 'secrets\.')" -eq 2 ]
}
