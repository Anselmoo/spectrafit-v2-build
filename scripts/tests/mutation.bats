#!/usr/bin/env bats
# Mutation run of scripts/lib/mutation.sh, scripts/mutation/mutation.sh and
# their python helpers: input validation, part selection, the counts files, the
# encrypted hand-over between jobs, the summary verdicts, and an end-to-end run
# of stats, open-stats, part, seal and verdict with a stub `uv`
# (scripts/tests/fake-uv). All names, tokens and outputs are synthetic.

load helpers

SHA_A=0123456789abcdef0123456789abcdef01234567
SHA_B=89abcdef0123456789abcdef0123456789abcdef
LIBS=log,check,shards,mutation

event() {
    printf '{"inputs": {"insider_ref": "%s", "parts": "%s", "max_parallel": "%s", "core_version": "%s"}}' \
        "$1" "$2" "$3" "${4:-}" >"$BATS_TEST_TMPDIR/e.json"
}

print_inputs() {
    read_mutation_inputs
    select_parts "$1"
    # shellcheck disable=SC2153 # set by read_mutation_inputs and select_parts
    printf '%s %s %s\n' "$INSIDER_REF" "$MAX_PARALLEL" "${SELECTED[*]}"
}
export -f print_inputs

inputs() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" in_lib "$LIBS" print_inputs "${1:-5}"
}

# Environment of the job steps: a stub uv, a project with three parts and a
# throw-away recipient.
job() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/rt" SHA=$SHA_A GITHUB_RUN_ID=77 INSIDER_TOKEN=synthetic-token
    export GITHUB_OUTPUT="$BATS_TEST_TMPDIR/output" GITHUB_ENV="$BATS_TEST_TMPDIR/env"
    export GITHUB_PATH="$BATS_TEST_TMPDIR/path" GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/step-summary"
    export PART=1 JOB_MINUTES=350 MUTATION_START
    MUTATION_START=$(date +%s)
    mkdir -p "$RUNNER_TEMP" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/work/downstream/tools"
    cp "$ROOT/scripts/tests/fake-uv" "$BATS_TEST_TMPDIR/bin/uv"
    chmod +x "$BATS_TEST_TMPDIR/bin/uv"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    printf 'PARTS = ("first", "second-private", "third")\n' \
        >"$BATS_TEST_TMPDIR/work/downstream/tools/mutation_parts.py"
    age-keygen -o "$BATS_TEST_TMPDIR/id" 2>/dev/null
    age-keygen -y "$BATS_TEST_TMPDIR/id" >"$BATS_TEST_TMPDIR/pub"
    export SEAL_RECIPIENTS="$BATS_TEST_TMPDIR/pub"
    cd "$BATS_TEST_TMPDIR/work" || return 1
}

step() {
    "$ROOT/scripts/mutation/mutation.sh" "$@"
}

hand_over() {
    step stats >/dev/null
    mkdir -p "$RUNNER_TEMP/stats"
    mv "$RUNNER_TEMP/public/stats.age" "$RUNNER_TEMP/stats/stats.age"
    rm -rf downstream/mutants
}

part_file() {
    printf 'format=1\npart=%s\nexit=%s\nseconds=5\nplanned=%s\njudged=%s\nsurvived=%s\nstopped=%s\n' "$@" \
        >"$BATS_TEST_TMPDIR/c/counts-part-$1.txt"
}

@test "inputs: defaults are main, all parts and ten at once" {
    printf '{}' >"$BATS_TEST_TMPDIR/e.json"
    run inputs 3
    [ "$status" -eq 0 ]
    [ "$output" = "main 10 0 1 2" ]
}

@test "inputs: a SHA and chosen parts are accepted" {
    event "$SHA_A" "4  2" 20
    run inputs
    [ "$status" -eq 0 ]
    [ "$output" = "$SHA_A 20 4 2" ]
}

@test "inputs: bad values are refused" {
    local bad
    for bad in topic/x "${SHA_A:0:39}"; do
        event "$bad" all 1
        run inputs
        [ "$status" -eq 1 ]
    done
    for bad in 5 x "1 1" -1 "1,2" 01 "all 1" "*" 1000; do
        event main "$bad" 1
        run inputs
        [ "$status" -eq 1 ]
        [[ $output == ::error::* ]] || false
    done
    for bad in 0 21 x 010 -1; do
        event main all "$bad"
        run inputs
        [ "$status" -eq 1 ]
        [[ $output == *max_parallel* ]] || false
    done
    event main all 1 0.1.4
    run inputs
    [ "$status" -eq 1 ]
    [[ $output == *core_version* ]] || false
}

@test "parts helper: counts and names, and quotes nothing of a bad file" {
    local f="$BATS_TEST_TMPDIR/p.py" bad
    printf 'PARTS = ("a", "b-2")\n' >"$f"
    [ "$(python3 -I "$ROOT/scripts/py/mutation_parts.py" count "$f")" = 2 ]
    [ "$(python3 -I "$ROOT/scripts/py/mutation_parts.py" name "$f" 1)" = b-2 ]
    run python3 -I "$ROOT/scripts/py/mutation_parts.py" name "$f" 2
    [ "$status" -eq 1 ]
    for bad in 'PARTS = ()' 'PARTS = ("a", "a")' 'PARTS = ("--private",)' 'PRIVATE = 1' 'raise private'; do
        printf '%s\n' "$bad" >"$f"
        run python3 -I "$ROOT/scripts/py/mutation_parts.py" count "$f"
        [ "$status" -eq 1 ]
        [ "$output" = "no usable list of parts" ]
    done
}

@test "counts helper: tried and undetected mutants, an unknown status fails" {
    local d="$BATS_TEST_TMPDIR/m"
    mkdir "$d"
    printf 'part: x\nmutants: 9\npatterns: y\n' >"$d/part.txt"
    printf '    a: %s\n' killed timeout 'caught by type check' survived 'no tests' suspicious segfault \
        'not checked' skipped >"$d/results.txt"
    run python3 -I "$ROOT/scripts/py/mutation_counts.py" "$d"
    [ "$status" -eq 0 ]
    [ "$output" = $'planned=9\njudged=7\nsurvived=4\nstopped=0' ]
    printf '    private: new status\n' >>"$d/results.txt"
    run python3 -I "$ROOT/scripts/py/mutation_counts.py" "$d"
    [ "$status" -eq 1 ]
    [[ $output != *private* ]] || false
}

@test "part file: reads back; malformed is told apart from missing" {
    local f="$BATS_TEST_TMPDIR/f.txt"
    run in_lib "$LIBS" write_part_file "$f" 3 124 50 10 4 1 1
    [ "$status" -eq 0 ]
    run in_lib "$LIBS" read_part_file "$f" 3
    [ "$status" -eq 0 ]
    run in_lib "$LIBS" read_part_file "$f" 4
    [ "$status" -eq 1 ]
    printf 'extra=1\n' >>"$f"
    run in_lib "$LIBS" read_part_file "$f" 3
    [ "$status" -eq 1 ]
    run in_lib "$LIBS" read_part_file "$f.none" 3
    [ "$status" -eq 2 ]
}

@test "hand-over: opens in the same run only, and a changed file is refused" {
    job
    printf 'plain-marker\n' >in
    in_lib "$LIBS" carry_seal in out
    run grep -q plain-marker out
    [ "$status" -eq 1 ]
    in_lib "$LIBS" carry_open out back
    [ "$(cat back)" = plain-marker ]
    GITHUB_RUN_ID=78 run in_lib "$LIBS" carry_open out other
    [ "$status" -eq 1 ]
    [ ! -e other ]
    SHA=$SHA_B run in_lib "$LIBS" carry_open out other
    [ "$status" -eq 1 ]
    INSIDER_TOKEN=another run in_lib "$LIBS" carry_open out other
    [ "$status" -eq 1 ]
    printf 'x' >>out
    run in_lib "$LIBS" carry_open out other
    [ "$status" -eq 1 ]
    [ ! -e other ]
    [ ! -e "$RUNNER_TEMP/private/carry/identity" ]
}

@test "stats: counts are public, the file is encrypted, the log is sealed" {
    job
    run step stats
    [ "$status" -eq 0 ]
    [[ $output != *private* ]] || false
    grep -qx exit=0 "$RUNNER_TEMP/public/counts-stats.txt"
    run grep -rq private-marker "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    run step seal-stats
    [ "$status" -eq 0 ]
    age -d -i "$BATS_TEST_TMPDIR/id" "$RUNNER_TEMP/public/log-stats.age" | grep -q 'poe mutate-stats --jobs auto'
    run step verdict-stats
    [ "$status" -eq 0 ]
    [ ! -s "$GITHUB_OUTPUT" ]
}

@test "stats: a failure publishes no stats file and fails the verdict" {
    job
    FAKE_MUTATE_EXIT=1 run step stats
    [ "$status" -eq 0 ]
    [ ! -e "$RUNNER_TEMP/public/stats.age" ]
    run step verdict-stats
    [ "$status" -eq 1 ]
}

@test "part: runs its private name, publishes numbers only and seals the rest" {
    job
    hand_over
    step open-stats
    run step part
    [ "$status" -eq 0 ]
    [[ $output != *private* ]] || false
    [ "$(sed '/^seconds=/d' "$RUNNER_TEMP/public/counts-part-1.txt")" = \
        $'format=1\npart=1\nexit=0\nplanned=2\njudged=2\nsurvived=1\nstopped=0' ]
    run step seal
    [ "$status" -eq 0 ]
    run grep -rq private "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [ ! -e "$RUNNER_TEMP/private/mutation/part.log" ]
    mkdir open
    age -d -i "$BATS_TEST_TMPDIR/id" "$RUNNER_TEMP/public/result-part-1.age" | tar -xzf - -C open
    [ -f open/results.txt ]
    [ -f open/part.txt ]
    grep -qE -- '--jobs auto --part second-private --step-limit (20100|2009[0-9]) --keep-stats' open/part.log
    run step verdict
    [ "$status" -eq 0 ]
    [ ! -s "$GITHUB_STEP_SUMMARY" ]
}

@test "part: a stopped part keeps its counts and fails the verdict" {
    job
    hand_over
    step open-stats
    FAKE_STOPPED=1 FAKE_MUTATE_EXIT=124 FAKE_PLANNED=7 run step part
    [ "$status" -eq 0 ]
    run step verdict
    [ "$status" -eq 1 ]
    [[ $output == *"stopped at its time limit with 2 of 7 judged" ]] || false
}

@test "part: results of an unknown form fail even when the tool exits 0" {
    job
    hand_over
    step open-stats
    FAKE_RESULTS='    m.private: odd' run step part
    [ "$status" -eq 0 ]
    [[ $output != *private* ]] || false
    run step verdict
    [ "$status" -eq 1 ]
}

@test "part: refuses to start without time left or for an unknown number" {
    job
    MUTATION_START=1 run step part
    [ "$status" -eq 1 ]
    [ "$output" = "::error::no time is left for part 1" ]
    PART=3 run step part
    [ "$status" -eq 1 ]
    [ "$output" = "::error::part 3 does not exist" ]
}

@test "summary: passes when every planned mutant was judged" {
    mkdir "$BATS_TEST_TMPDIR/c"
    printf 'format=1\nexit=0\nseconds=9\n' >"$BATS_TEST_TMPDIR/c/counts-stats.txt"
    part_file 0 0 10 10 0 0
    part_file 2 0 4 4 1 0
    MATRIX='[0,2]' run step summary "$BATS_TEST_TMPDIR/c"
    [ "$status" -eq 0 ]
    [[ $output == *"total: 2 parts, 14 of 14 mutants judged, 1 survived"* ]] || false
    [[ $output == *"verdict: pass"* ]] || false
}

@test "summary: a missing, stopped, failed, short or empty part fails" {
    mkdir "$BATS_TEST_TMPDIR/c"
    printf 'format=1\nexit=0\nseconds=9\n' >"$BATS_TEST_TMPDIR/c/counts-stats.txt"
    MATRIX='[0]' run step summary "$BATS_TEST_TMPDIR/c"
    [ "$status" -eq 1 ]
    [[ $output == *"part 0 missing"* ]] || false
    local bad
    for bad in "0 1 4 4 0 0" "0 124 4 2 0 1" "0 0 4 4 0 1" "0 0 4 3 0 0" "0 0 4 5 0 0" "0 0 0 0 0 0"; do
        # shellcheck disable=SC2086 # one word per field
        part_file $bad
        MATRIX='[0]' run step summary "$BATS_TEST_TMPDIR/c"
        [ "$status" -eq 1 ]
        [[ $output == *"verdict: fail"* ]] || false
    done
    part_file 0 0 4 4 0 0
    rm "$BATS_TEST_TMPDIR/c/counts-stats.txt"
    MATRIX='[0]' run step summary "$BATS_TEST_TMPDIR/c"
    [ "$status" -eq 1 ]
    MATRIX='[0,x]' run step summary "$BATS_TEST_TMPDIR/c"
    [ "$status" -eq 1 ]
}
