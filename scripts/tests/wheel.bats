#!/usr/bin/env bats
# The project's own jobs at one commit: scripts/wheel/wheel.sh (input check, the
# run of a job with fixed public lines) and scripts/py/wheel_job.py (the jobs
# and steps of a workflow, the lock file check, the command list of a help page). All names and outputs are synthetic;
# their private markers must stay off the public output.

load helpers

SHA_A=0123456789abcdef0123456789abcdef01234567
HASH_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HASH_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    export SHA=$SHA_A SYSTEM=ubuntu-latest JOB_NAME=wheel JOB_ROW=1
    STEPS="$RUNNER_TEMP/private/steps"
    mkdir -p "$STEPS" "$RUNNER_TEMP/private/src"
    : >"$GITHUB_OUTPUT"
    printf 'GREETING=hello\n' >"$STEPS/env.txt"
    echo 5 >"$STEPS/minutes.txt"
    for n in 1 2 3 4; do
        : >"$STEPS/$n.env"
    done
}

wheel() {
    run "$ROOT/scripts/wheel/wheel.sh" "$@"
}

job_py() {
    run python3 -I "$ROOT/scripts/py/wheel_job.py" "$@"
}

# Writes a lock file with one server HOST and one core VERSION with digest HASH.
lock_file() {
    printf '[[package]]\nname = "spectrafit-core"\nversion = "%s"\nwheels = [{ url = "https://%s/x.whl", hash = "sha256:%s" }]\n' \
        "$2" "$1" "$3" >"$BATS_TEST_TMPDIR/uv.lock"
    printf 'spectrafit-core==1.0 \\\n    --hash=sha256:%s\n' "$HASH_A" >"$BATS_TEST_TMPDIR/core.txt"
    job_py lock "$BATS_TEST_TMPDIR/uv.lock" "$BATS_TEST_TMPDIR/core.txt"
}

@test "plan: only a full commit SHA is accepted" {
    printf '{"inputs": {"commit": "%s"}}' "$SHA_A" >"$GITHUB_EVENT_PATH"
    wheel plan
    [ "$status" -eq 0 ]
    grep -qx "sha=$SHA_A" "$GITHUB_OUTPUT"
    grep -qx "jobs=wheel" "$GITHUB_OUTPUT"
    printf '{"inputs": {"commit": "%s", "jobs": "all"}}' "$SHA_A" >"$GITHUB_EVENT_PATH"
    wheel plan
    [ "$status" -eq 0 ]
    grep -qx "jobs=all" "$GITHUB_OUTPUT"
    printf '{"inputs": {"commit": "%s", "jobs": "lint"}}' "$SHA_A" >"$GITHUB_EVENT_PATH"
    wheel plan
    [ "$status" -eq 1 ]
    printf '{"inputs": {"commit": "main"}}' >"$GITHUB_EVENT_PATH"
    wheel plan
    [ "$status" -eq 1 ]
    [[ $output == *"commit must be a full 40-character commit SHA"* ]] || false
}

@test "job: steps run in order, their environment reaches the next one, output stays private" {
    printf '1 action\n2 run\n3 other\n4 run\n' >"$STEPS/plan.txt"
    # shellcheck disable=SC2016 # expanded by the step itself
    printf 'echo private_marker; echo "NEXT=$GREETING" >>"$GITHUB_ENV"\n' >"$STEPS/2.sh"
    # shellcheck disable=SC2016
    printf '[ "$NEXT" = hello ]\n' >"$STEPS/4.sh"
    wheel job
    [ "$status" -eq 0 ]
    [[ $output != *private_marker* ]] || false
    [ "${lines[0]}" = "step 1 of 4: done by this workflow" ]
    [[ ${lines[1]} == "step 2 of 4: exit 0, "* ]] || false
    [ "${lines[2]}" = "step 3 of 4: not for this system" ]
    [[ ${lines[3]} == "step 4 of 4: exit 0, "* ]] || false
    [ "${lines[4]}" = "verdict: pass" ]
    grep -q private_marker "$RUNNER_TEMP/private/log/step-2.log"
}

@test "job: a failed step makes the job red, and the later steps still run" {
    printf '1 run\n2 run\n' >"$STEPS/plan.txt"
    printf 'echo private_marker; false; true\n' >"$STEPS/1.sh"
    printf 'true\n' >"$STEPS/2.sh"
    wheel job
    [ "$status" -eq 1 ]
    [[ $output != *private_marker* ]] || false
    [[ $output == *"step 1 of 2: exit 1, "*"step 2 of 2: exit 0, "* ]] || false
    [[ $output == *"::error::failed steps: 1 (output only in the sealed log)"* ]] || false
}

@test "lock: only PyPI and the released core digests pass" {
    lock_file files.pythonhosted.org 1.0 "$HASH_A"
    [ "$status" -eq 0 ]
    lock_file private-marker.example 1.0 "$HASH_A"
    [ "$status" -eq 3 ]
    [[ $output != *private-marker* ]] || false
    lock_file files.pythonhosted.org 1.0 "$HASH_B"
    [ "$status" -eq 5 ]
    lock_file files.pythonhosted.org 2.0 "$HASH_A"
    [ "$status" -eq 5 ]
}

# Writes the program `tool`, whose first page lists the commands fit and show
# in a table with the frame MARK; `show` ends with the exit code CODE.
tool() {
    cat >"$BATS_TEST_TMPDIR/tool" <<EOF
#!/bin/sh
case \$1 in
    --help) printf '%s\n' 'Usage: tool' '$1fit    Fit it' '$1show   Show it' ;;
    show) exit $2 ;;
esac
EOF
    chmod +x "$BATS_TEST_TMPDIR/tool"
    job_py help "$BATS_TEST_TMPDIR" tool
}

@test "help: the commands of a plain and of a boxed table are found, a failing page is red" {
    tool '  ' 0
    [ "$status" -eq 0 ]
    [[ $output == *"== tool: 2 commands, 0 failed"* ]] || false
    tool '| ' 0
    [ "$status" -eq 0 ]
    [[ $output == *"== tool: 2 commands, 0 failed"* ]] || false
    tool '  ' 3
    [ "$status" -eq 1 ]
}

@test "help: a first page without commands is red" {
    tool 'x' 0
    [ "$status" -eq 1 ]
}

@test "job: the environment of a step is its own, and the names of this workflow stay out" {
    printf '1 run\n2 run\n' >"$STEPS/plan.txt"
    printf 'GREETING=bye\nONLY=a b\n' >"$STEPS/1.env"
    # shellcheck disable=SC2016 # expanded by the step itself
    printf '[ "$GREETING/$ONLY" = "bye/a b" ]; [ -z "${SHA-}${SYSTEM-}${JOB_NAME-}${JOB_ROW-}" ]\n' >"$STEPS/1.sh"
    # shellcheck disable=SC2016
    printf '[ "$GREETING/${ONLY-none}" = hello/none ]\n' >"$STEPS/2.sh"
    wheel job
    [ "$status" -eq 0 ]
}

@test "job: a job that takes longer than its limit is red" {
    printf '1 run\n' >"$STEPS/plan.txt"
    printf 'sleep 2\n' >"$STEPS/1.sh"
    echo 0 >"$STEPS/minutes.txt"
    wheel job
    [ "$status" -eq 1 ]
    [[ $output == *"longer than its limit of 0 minutes"* ]] || false
}

@test "job: of a pytest run only the counts of its last line are public" {
    printf '1 run\n2 run\n3 run\n' >"$STEPS/plan.txt"
    printf 'echo "== 9 passed in 1.0s =="; printf "\\033[31m=== 2 failed, 3 passed, 1 skipped in 61.20s (0:01:01) ===\\033[0m\\r\\n"; echo private_marker\n' >"$STEPS/1.sh"
    printf 'echo "7 passed in 0.1s"\n' >"$STEPS/2.sh"
    printf 'echo "3 private_marker in 0.1s"\n' >"$STEPS/3.sh"
    wheel job
    [ "$status" -eq 0 ]
    [[ ${lines[0]} == "step 1 of 3: exit 0, "*" s, tests: 2 failed, 3 passed, 1 skipped" ]] || false
    [[ ${lines[1]} == *" s, tests: 7 passed" ]] || false
    [[ ${lines[2]} =~ ^step\ 3\ of\ 3:\ exit\ 0,\ [0-9]+\ s$ ]] || false
}

# A project whose workflow has two jobs, one with two rows and one on two
# systems, and the closing job, which waits for NEEDS.
project() {
    SOURCE="$BATS_TEST_TMPDIR/project"
    mkdir -p "$SOURCE/.github/workflows" "$BATS_TEST_TMPDIR/out"
    printf '[project.scripts]\ntool = "x:y"\n' >"$SOURCE/pyproject.toml"
    cat >"$SOURCE/.github/workflows/tests.yml" <<EOF
defaults: { run: { shell: bash } }
env: { NODE: "26.1.0" }
jobs:
  test:
    runs-on: ubuntu-latest
    timeout-minutes: 60
    strategy: { fail-fast: false, matrix: { part: [1, 2] } }
    env: { PART: "\${{ matrix.part }}" }
    steps:
      - uses: actions/setup-node@abc
        with: { node-version: "\${{ env.NODE }}", cache: npm }
      - run: echo one
        env: { ONLY: here }
      - if: \${{ !cancelled() }}
        run: echo two
      - if: runner.os == 'Windows'
        run: echo three
  wheel:
    runs-on: \${{ matrix.os }}
    timeout-minutes: 20
    strategy: { matrix: { include: [{ os: macos-latest }, { os: windows-latest }] } }
    steps:
      - run: echo four
  all-checks:
    needs: $1
    runs-on: ubuntu-latest
    timeout-minutes: 5
    steps: [{ run: echo }]
${2-}
EOF
}

@test "matrix: every job and row but the closing one, and one that it does not wait for is refused" {
    needs_yaml
    project '[test, wheel]'
    job_py matrix "$SOURCE" all
    [ "$status" -eq 0 ]
    [ "$output" = '[{"job":"test","row":1,"system":"ubuntu-latest","title":"test part 1 ubuntu-latest","minutes":75,"node":true},{"job":"test","row":2,"system":"ubuntu-latest","title":"test part 2 ubuntu-latest","minutes":75,"node":true},{"job":"wheel","row":1,"system":"macos-latest","title":"wheel 1 macos-latest","minutes":35,"node":false},{"job":"wheel","row":2,"system":"windows-latest","title":"wheel 2 windows-latest","minutes":35,"node":false}]' ]
    job_py matrix "$SOURCE" wheel
    [[ $status -eq 0 && $output != *'"job":"test"'* ]] || false
    project '[wheel]'
    job_py matrix "$SOURCE" all
    [ "$status" -eq 4 ]
}

@test "steps: rows, conditions, environments and the asked versions" {
    needs_yaml
    project '[test, wheel]'
    local out="$BATS_TEST_TMPDIR/out"
    job_py steps "$SOURCE" ubuntu-latest "$out" test 2
    [ "$status" -eq 0 ]
    [ "$(tr '\n' , <"$out/plan.txt")" = "1 action,2 run,3 run,4 other," ]
    [ "$(cat "$out/2.env")" = ONLY=here ]
    [ ! -s "$out/3.env" ]
    grep -qx PART=2 "$out/env.txt"
    [ "$(cat "$out/node.txt")" = 26.1.0 ]
    [ "$(cat "$out/minutes.txt")" = 60 ]
    job_py steps "$SOURCE" ubuntu-latest "$out" test 3
    [ "$status" -eq 4 ]
    job_py steps "$SOURCE" ubuntu-latest "$out" wheel 1
    [ "$status" -eq 4 ]
}

# A project in which the tests run with the same steps on Linux and, by a matrix
# of the lists MATRIX, on two other systems.
project_everywhere() {
    project '[test, wheel]'
    cat >"$SOURCE/.github/workflows/tests.yml" <<EOF
defaults: { run: { shell: bash } }
jobs:
  test:
    runs-on: ubuntu-latest
    timeout-minutes: 60
    strategy: { matrix: { part: [1, 2] } }
    env: { PART: "\${{ matrix.part }}", ONLY_LINUX: "1" }
    steps: &steps
      - if: runner.os == 'Linux'
        run: echo install
      - run: pytest
  wheel: { runs-on: ubuntu-latest, timeout-minutes: 5, steps: [{ run: echo }] }
  others:
    runs-on: \${{ matrix.os }}
    timeout-minutes: 90
    strategy: { matrix: $1 }
    env: { PART: "\${{ matrix.part }}" }
    steps: *steps
  all-checks: { needs: [test, wheel, others], steps: [{ run: echo }] }
EOF
}

@test "matrix: of two lists every combination, each with a name of its own" {
    needs_yaml
    project_everywhere '{ os: [macos-latest, windows-latest], part: [1, 2] }'
    job_py matrix "$SOURCE" all
    [ "$status" -eq 0 ]
    [ "$(grep -o '"title":"others[^"]*"' <<<"$output" | cut -d'"' -f4 | tr '\n' ,)" = \
        "others part 1 macos-latest,others part 2 macos-latest,others part 1 windows-latest,others part 2 windows-latest," ]
    [[ $output == *'"row":4,"system":"windows-latest","title":"others part 2 windows-latest","minutes":105,'* ]] || false
}

@test "steps: shared steps get the values, conditions and environment of their own job" {
    needs_yaml
    local out="$BATS_TEST_TMPDIR/out"
    project_everywhere '{ os: [macos-latest, windows-latest], part: [1, 2] }'
    job_py steps "$SOURCE" windows-latest "$out" others 4
    [ "$status" -eq 0 ]
    [ "$(tr '\n' , <"$out/plan.txt")" = "1 other,2 run," ]
    [ "$(cat "$out/env.txt")" = PART=2 ]
    [ "$(cat "$out/minutes.txt")" = 90 ]
    [[ $(cat "$out/2.sh") == pytest && $(tr -dc '\r' <"$out/2.sh" | wc -c) -eq 0 ]] || false
    job_py steps "$SOURCE" ubuntu-latest "$out" test 2
    [ "$(tr '\n' , <"$out/plan.txt")" = "1 run,2 run," ]
    grep -qx ONLY_LINUX=1 "$out/env.txt"
    job_py steps "$SOURCE" macos-latest "$out" others 4
    [ "$status" -eq 4 ]
}

@test "matrix: a form that GitHub would read in another way is refused" {
    needs_yaml
    local form
    # shellcheck disable=SC2016 # GitHub's own ${{ }}, not the shell's
    for form in '{ os: [macos-latest], part: [1], exclude: [{ part: 1 }] }' \
        '{ os: [macos-latest], include: [{ part: 1 }] }' \
        '{ os: [macos-latest], part: [[1, 2]] }' \
        '{ os: [macos-latest], part: [1, 1] }' \
        '{ os: [macos-latest], part: [true] }' \
        '{ os: [macos-latest], part: [1.10] }' \
        '{ os: [macos-latest], part: ["a b"] }' \
        '{ os: [macos-latest], part: [] }' \
        '{ os: [macos-latest], part: "${{ fromJSON(1) }}" }' \
        '{ os: [freebsd-latest], part: [1] }' '{}'; do
        project_everywhere "$form"
        job_py matrix "$SOURCE" all
        echo "$form: $status"
        [ "$status" -eq 4 ]
    done
}

@test "job: a test file that cannot be loaded makes the part red" {
    python3 -c 'import pytest' 2>/dev/null || skip "pytest is not installed"
    printf 'import no_such_module\n' >"$RUNNER_TEMP/private/src/test_bad.py"
    printf 'def test_good():\n    pass\n' >"$RUNNER_TEMP/private/src/test_good.py"
    printf '1 run\n' >"$STEPS/plan.txt"
    printf 'python3 -m pytest -p no:cacheprovider test_bad.py test_good.py\n' >"$STEPS/1.sh"
    wheel job
    [ "$status" -eq 1 ]
    [[ ${lines[0]} == "step 1 of 1: exit 2, "*"tests: 1 error" && $output != *no_such_module* ]] || false
}

@test "steps: a job with a key this program does not know is refused" {
    needs_yaml
    project '[test, wheel, more]' '  more: { runs-on: ubuntu-latest, timeout-minutes: 5, continue-on-error: true, steps: [{ run: echo }] }'
    job_py matrix "$SOURCE" all
    [ "$status" -eq 4 ]
}

@test "summary: green only when every run passed" {
    export MATRIX='[{"job":"a"},{"job":"b"}]' RUN_RESULT=success
    wheel summary
    [ "$status" -eq 0 ]
    [ "$output" = "verdict: pass, 2 runs" ]
    RUN_RESULT=failure wheel summary
    [ "$status" -eq 1 ]
    MATRIX='' wheel summary
    [ "$status" -eq 1 ]
}
