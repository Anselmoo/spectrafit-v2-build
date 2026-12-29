#!/usr/bin/env bats
# The wheel test on three systems: scripts/wheel/wheel.sh (input check, the run
# of a job with fixed public lines) and scripts/py/wheel_job.py (the lock file
# check, the command list of a help page). All names and outputs are synthetic;
# their private markers must stay off the public output.

load helpers

SHA_A=0123456789abcdef0123456789abcdef01234567
HASH_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HASH_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    export SHA=$SHA_A SYSTEM=ubuntu-latest
    STEPS="$RUNNER_TEMP/private/steps"
    mkdir -p "$STEPS" "$RUNNER_TEMP/private/src"
    : >"$GITHUB_OUTPUT"
    printf 'GREETING=hello\n' >"$STEPS/env.txt"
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
