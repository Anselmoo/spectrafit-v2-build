#!/usr/bin/env bats
# scripts/py/commit_gate.py with a small repository made on the spot and a stub
# `gh`. All names are synthetic.

load helpers

TOOLS_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

setup() {
    needs_yaml
    SOURCE="$BATS_TEST_TMPDIR/source" SENT="$BATS_TEST_TMPDIR/sent"
    export GH="$BATS_TEST_TMPDIR/gh" PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    export GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@example.org GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@example.org
    mkdir -p "$SOURCE/.github/workflows" "$BATS_TEST_TMPDIR/bin" "$GH"
    cat >"$SOURCE/.github/workflows/tests.yml" <<'YAML'
jobs:
  lint: { runs-on: ubuntu-latest, timeout-minutes: 5, steps: [{ run: echo }] }
  wheel: { runs-on: macos-latest, timeout-minutes: 5, steps: [{ run: echo }] }
  all-checks: { needs: [lint, wheel], steps: [{ run: echo }] }
YAML
    cd "$SOURCE" || return
    git init -q .
    git add .
    git commit -q --no-gpg-sign -m x
    SHA=$(git rev-parse HEAD)
    # shellcheck disable=SC2016 # expanded by the stub
    printf '#!/bin/sh\n[ "$1 $2" = "run view" ] || exit 1\n[ "$6" != --attempt ] || set -- "$1" "$2" "$3-$7"\ncat "$GH/$3.json"\n' \
        >"$BATS_TEST_TMPDIR/bin/gh"
    chmod +x "$BATS_TEST_TMPDIR/bin/gh"
    jobs_run "all jobs at $SHA" success
    tests_run "tests on two systems at $SHA" success
}

# told ID TITLE CONCLUSION JOB=CONCLUSION...: what gh says of a run.
told() {
    python3 -I -c '
import json, sys
number, title, end, *jobs = sys.argv[1:]
print(json.dumps({"attempt": 1, "conclusion": end, "displayTitle": title, "event": "workflow_dispatch",
    "status": "completed", "headSha": "a" * 40,
    "jobs": [dict(zip(("name", "conclusion"), job.rsplit("=", 1))) for job in jobs]}))
' "$@" >"$GH/$1.json"
}

# jobs_run TITLE CONCLUSION [LINT]: the run of the project's jobs, LINT the end of its first one.
jobs_run() {
    told 1 "$1" "$2" "lint 1 ubuntu-latest=${3:-success}" \
        "wheel 1 macos-latest=success" summary=success
}

# tests_run TITLE CONCLUSION [PART]: the run on two systems, PART the end of macOS part 8.
tests_run() {
    local part jobs=(summary=success)
    for part in 1 2 3 4 5 6 7 8; do
        jobs+=("windows-latest part $part of 8=success")
        [[ $part == 8 ]] || jobs+=("macos-latest part $part of 8=success")
    done
    [[ ${3-} == none ]] || jobs+=("macos-latest part 8 of 8=${3:-success}")
    told 2 "$1" "$2" "${jobs[@]}"
}

gate() {
    run python3 "$ROOT/scripts/py/commit_gate.py" --source "$SOURCE" --commit "${ASKED:-$SHA}" \
        --tools "${TOOLS:-$TOOLS_A}" --jobs-run 1 "$@"
}

refused() {
    gate --tests-run 2 -- touch "$SENT"
    [ "$status" -eq 1 ]
    [[ $output == *"$1"* && $output == *"NO: $SHA"* ]] || false
    [ ! -e "$SENT" ]
}

@test "yes: everything passed, and only then the command runs" {
    gate --tests-run 2 -- sh -c 'echo sent; exit 7'
    [ "$status" -eq 7 ]
    [[ $output == *"YES: $SHA"*sent ]] || false
}

# again CONCLUSION: the run of the jobs is a third attempt. Its lint job failed
# in the first, its wheel job was cancelled in the second and ends as CONCLUSION.
again() {
    told 1-1 "all jobs at $SHA" failure "lint 1 ubuntu-latest=failure" "wheel 1 macos-latest=success" summary=failure
    told 1-2 "all jobs at $SHA" failure "lint 1 ubuntu-latest=success" "wheel 1 macos-latest=cancelled" summary=failure
    told 1 "all jobs at $SHA" "$1" "lint 1 ubuntu-latest=success" "wheel 1 macos-latest=$1" "summary=$1"
    sed -i.old 's/"attempt": 1/"attempt": 3/' "$GH/1.json"
}

@test "a repeated run: the last attempt counts, and the jobs that needed it are named" {
    again success
    gate --own-jobs-only
    [[ $status -eq 0 && $output == *"note: run 1 is attempt 3"*"YES: $SHA"* ]] || false
    [[ $output == *"the job 'lint 1 ubuntu-latest' was 'failure' in attempt 1"* ]] || false
    [[ $output == *"the job 'wheel 1 macos-latest' was 'cancelled' in attempt 2"* ]] || false
    [ "$(grep -c ' in attempt ' <<<"$output")" -eq 2 ]
    again failure
    refused "the job 'wheel 1 macos-latest' is 'failure'"
}

@test "a repeated run: an earlier attempt that cannot be read is no yes" {
    again success
    rm "$GH/1-2.json"
    gate --own-jobs-only -- touch "$SENT"
    [ "$status" -eq 2 ]
    [ ! -e "$SENT" ]
}

@test "own jobs only: it has to be said, and the answer says it" {
    gate
    [ "$status" -eq 2 ]
    rm "$GH/2.json"
    gate --own-jobs-only
    [[ $status -eq 0 && $output == *"the tests on macOS and Windows: not asked for"* ]] || false
    jobs_run "all jobs at $SHA" success failure
    gate --own-jobs-only -- touch "$SENT"
    [ "$status" -eq 1 ]
    [ ! -e "$SENT" ]
}

# everywhere OS STEPS: the commit gets tests on Linux and, in a job of its own
# with STEPS, on the systems OS; the run of its jobs has them all.
everywhere() {
    local system jobs=()
    cat >"$SOURCE/.github/workflows/tests.yml" <<YAML
jobs:
  test: { runs-on: ubuntu-latest, timeout-minutes: 5, strategy: { matrix: { part: [1, 2] } }, steps: &steps [{ run: pytest }] }
  others: { runs-on: "\${{ matrix.os }}", timeout-minutes: 5, strategy: { matrix: { os: [$1], part: [1, 2] } }, steps: $2 }
  wheel: { runs-on: macos-latest, timeout-minutes: 5, steps: [{ run: echo }] }
  all-checks: { needs: [test, others, wheel], steps: [{ run: echo }] }
YAML
    git commit -q --no-gpg-sign --allow-empty -am x
    SHA=$(git rev-parse HEAD)
    for system in ${1//,/ }; do
        jobs+=("others part 1 $system=success" "others part 2 $system=${3:-success}")
    done
    told 1 "all jobs at $SHA" success "test part 1 ubuntu-latest=success" \
        "test part 2 ubuntu-latest=success" "wheel 1 macos-latest=success" "${jobs[@]}" summary=success
}

@test "own jobs only: the answer says when the commit itself tests macOS and Windows" {
    everywhere macos-latest,windows-latest '*steps'
    gate --own-jobs-only
    [[ $status -eq 0 && $output == *"the tests on macOS and Windows: its own jobs hold them, all passed"* ]] || false
    everywhere macos-latest,windows-latest '*steps' failure
    gate --own-jobs-only
    [[ $status -eq 1 && $output == *"the job 'others part 2 windows-latest' is 'failure'"* && $output != *"hold them"* ]] || false
}

@test "own jobs only: one system, or other steps, are not the same tests" {
    everywhere macos-latest '*steps'
    gate --own-jobs-only
    [[ $status -eq 0 && $output == *"the tests on macOS and Windows: not asked for"* ]] || false
    everywhere macos-latest,windows-latest '[{ run: pytest --collect-only }]'
    gate --own-jobs-only
    [[ $status -eq 0 && $output == *"the tests on macOS and Windows: not asked for"* ]] || false
}

@test "no: a run for another commit, with the wheel job only, or of other workflows" {
    jobs_run "all jobs at $TOOLS_A" success
    refused "run 1: its displayTitle is"
    jobs_run "wheel jobs at $SHA" success
    refused "run 1: its displayTitle is"
    jobs_run "all jobs at $SHA" success
    tests_run "tests on two systems at $TOOLS_A" success
    refused "run 2: its displayTitle is"
    tests_run "tests on two systems at $SHA" success
    TOOLS=${TOOLS_A/a/b}
    refused "run 2: its headSha is"
}

@test "no: a red or cancelled job, whatever the run says of itself" {
    jobs_run "all jobs at $SHA" success failure
    refused "the job 'lint 1 ubuntu-latest' is 'failure'"
    jobs_run "all jobs at $SHA" failure
    refused "run 1: its conclusion is 'failure'"
    jobs_run "all jobs at $SHA" success
    tests_run "tests on two systems at $SHA" success cancelled
    refused "the job 'macos-latest part 8 of 8' is 'cancelled'"
}

@test "no: a job of the commit or a part that was never run" {
    told 1 "all jobs at $SHA" success "wheel 1 macos-latest=success" summary=success
    refused "the job 'lint 1 ubuntu-latest' is 'not there'"
    jobs_run "all jobs at $SHA" success
    tests_run "tests on two systems at $SHA" success none
    refused "the job 'macos-latest part 8 of 8' is 'not there'"
}

@test "no answer: an unknown run, an unknown commit and a short id are no yes" {
    ASKED=$TOOLS_A
    gate --tests-run 2 -- touch "$SENT"
    [ "$status" -eq 2 ]
    ASKED=${SHA:0:8}
    gate --tests-run 2 -- touch "$SENT"
    [ "$status" -eq 2 ]
    ASKED=$SHA
    rm "$GH/2.json"
    gate --tests-run 2 -- touch "$SENT"
    [ "$status" -eq 2 ]
    [ ! -e "$SENT" ]
}
