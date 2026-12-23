#!/usr/bin/env bats
# Sharding of scripts/py/shard.py and scripts/shards/pytest.sh: collection
# parsing, sha256 assignment, the summary checks, and an end-to-end run of
# collect, run, seal, verdict and summary over three shards with a stub `uv`
# (scripts/tests/fake-uv), with and without coverage. All test ids are
# synthetic.

load helpers

SHARD_PY() {
    python3 -I "$ROOT/scripts/py/shard.py" "$@"
}

collect_output() {
    printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/co.txt"
}

DIGEST_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
DIGEST_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

counts() {
    local k=$1 assigned=$2 tests=$3 failures=${4:-0} digest=${5:-$DIGEST_A} collected=${6:-10}
    printf 'format=1\nshard=%s\nshards=2\ncollected=%s\ndigest=%s\nassigned=%s\ntests=%s\nfailures=%s\nerrors=0\nskipped=0\npytest_exit=0\n' \
        "$k" "$collected" "$digest" "$assigned" "$tests" "$failures" >"$BATS_TEST_TMPDIR/c/counts-shard-$k.txt"
}

@test "ids parses the collect-only output, sorts it and checks the footer" {
    collect_output 't/b.py::z' 't/a.py::y[1]' '' '2 tests collected in 0.10s'
    run SHARD_PY ids "$BATS_TEST_TMPDIR/co.txt" "$BATS_TEST_TMPDIR/ids.txt"
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = collected=2 ]
    [ "${lines[1]}" = "digest=$(printf 't/a.py::y[1]\nt/b.py::z\n' | shasum -a 256 | cut -d' ' -f1)" ]
    [ "$(cat "$BATS_TEST_TMPDIR/ids.txt")" = $'t/a.py::y[1]\nt/b.py::z' ]
}

@test "ids accepts a deselection footer and refuses a wrong count or stray line" {
    collect_output 't/a.py::y' '' '1/5 tests collected (4 deselected) in 0.1s'
    run SHARD_PY ids "$BATS_TEST_TMPDIR/co.txt" "$BATS_TEST_TMPDIR/ids.txt"
    [ "$status" -eq 0 ]
    collect_output 't/a.py::y' '' '2 tests collected in 0.1s'
    run SHARD_PY ids "$BATS_TEST_TMPDIR/co.txt" "$BATS_TEST_TMPDIR/ids.txt"
    [ "$status" -eq 1 ]
    collect_output 'ERROR collecting t/a.py' '' '0 tests collected in 0.1s'
    run SHARD_PY ids "$BATS_TEST_TMPDIR/co.txt" "$BATS_TEST_TMPDIR/ids.txt"
    [ "$status" -eq 1 ]
    [[ $output != *t/a.py* ]] || false
}

@test "assign splits by sha256 mod n into disjoint shards that cover all ids" {
    local k total=0
    for k in $(seq 1 50); do printf 't/m.py::test_%s\n' "$k"; done >"$BATS_TEST_TMPDIR/ids.txt"
    for k in 0 1 2; do
        run SHARD_PY assign "$BATS_TEST_TMPDIR/ids.txt" 3 "$k" "$BATS_TEST_TMPDIR/a$k.txt"
        [ "$status" -eq 0 ]
        total=$((total + ${output#assigned=}))
    done
    [ "$total" -eq 50 ]
    [ "$(sort "$BATS_TEST_TMPDIR"/a?.txt | uniq | wc -l)" -eq 50 ]
    want=$(python3 -I -c 'import hashlib; print(int(hashlib.sha256(b"t/m.py::test_7").hexdigest(), 16) % 3)')
    grep -qx 't/m.py::test_7' "$BATS_TEST_TMPDIR/a$want.txt"
    run SHARD_PY assign "$BATS_TEST_TMPDIR/ids.txt" 3 3 "$BATS_TEST_TMPDIR/x.txt"
    [ "$status" -eq 2 ]
}

@test "summary passes complete, consistent, green shards" {
    mkdir "$BATS_TEST_TMPDIR/c"
    counts 0 4 4
    counts 1 6 6
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 0 ]
    [ "${lines[2]}" = "total: 2/2 shards, collected 10, tests 10, failures 0, errors 0, skipped 0" ]
}

@test "summary fails on a missing shard" {
    mkdir "$BATS_TEST_TMPDIR/c"
    counts 0 4 4
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 1 ]
    [[ $output == *"shard 1: counts file missing"* ]] || false
}

@test "summary fails when shards disagree on the collected list" {
    mkdir "$BATS_TEST_TMPDIR/c"
    counts 0 4 4
    counts 1 6 6 0 "$DIGEST_B"
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 1 ]
    [[ $output == *"disagree"* ]] || false
}

@test "summary fails when assigned counts do not add up or a shard ran fewer" {
    mkdir "$BATS_TEST_TMPDIR/c"
    counts 0 4 4
    counts 1 5 5
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 1 ]
    [[ $output == *"add up to 9, collected 10"* ]] || false
    counts 1 6 5
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 1 ]
    [[ $output == *"ran 5 tests of 6"* ]] || false
}

@test "summary fails on a failure and on a malformed counts file" {
    mkdir "$BATS_TEST_TMPDIR/c"
    counts 0 4 4 1
    counts 1 6 6
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 1 ]
    [[ $output == *"shard 0: 1 failures"* ]] || false
    printf 'tests=x\n' >"$BATS_TEST_TMPDIR/c/counts-shard-0.txt"
    run SHARD_PY summary "$BATS_TEST_TMPDIR/c" 2
    [ "$status" -eq 1 ]
    [[ $output == *"unreadable"* ]] || false
}

@test "matrix_json and the shards input bounds" {
    run in_lib log,check,shards matrix_json 3
    [ "$output" = "[0,1,2]" ]
    run in_lib log,check,shards matrix_json 1
    [ "$output" = "[0]" ]
    local event="$BATS_TEST_TMPDIR/e.json"
    for bad in 0 257 -1 x 08; do
        printf '{"inputs": {"insider_ref": "main", "shards": "%s"}}' "$bad" >"$event"
        GITHUB_EVENT_PATH=$event run in_lib log,check,shards read_common_inputs
        [ "$status" -eq 1 ]
    done
    printf '{"inputs": {"insider_ref": "0123456789abcdef0123456789abcdef01234567", "shards": "256"}}' >"$event"
    GITHUB_EVENT_PATH=$event run in_lib log,check,shards read_common_inputs
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    printf '{"inputs": {"insider_ref": "topic/x", "shards": "2"}}' >"$event"
    GITHUB_EVENT_PATH=$event run in_lib log,check,shards read_common_inputs
    [ "$status" -eq 1 ]
    [ "$output" = "::error::insider_ref must be main or a full 40-character commit SHA" ]
}

end_to_end_setup() {
    local i
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/event.json"
    export FAKE_IDS="$BATS_TEST_TMPDIR/fake-ids.txt"
    export SHA=0123456789abcdef0123456789abcdef01234567
    mkdir -p "$RUNNER_TEMP" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/work/downstream"
    ln -sf "$ROOT/scripts/tests/fake-uv" "$BATS_TEST_TMPDIR/bin/uv"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
    printf '{"inputs": {"insider_ref": "main", "shards": "3", "marks": "not slow", "core_version": "", "coverage": "%s"}}' \
        "${1:-}" >"$GITHUB_EVENT_PATH"
    for i in $(seq 1 12); do printf 't/x.py::test_%s\n' "$i"; done >"$FAKE_IDS"
}

run_shard() {
    local k=$1
    (cd "$BATS_TEST_TMPDIR/work" && export SHARD=$k &&
        "$ROOT/scripts/shards/pytest.sh" collect &&
        "$ROOT/scripts/shards/pytest.sh" run &&
        "$ROOT/scripts/shards/pytest.sh" seal &&
        "$ROOT/scripts/shards/pytest.sh" verdict)
}

@test "end to end: three shards pass, publish counts and sealed JUnit only" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup
    for k in 0 1 2; do
        run run_shard "$k"
        [ "$status" -eq 0 ]
        [[ $output != *t/x.py* ]] || false
    done
    run ls "$RUNNER_TEMP/public"
    [ "$output" = $'counts-shard-0.txt\ncounts-shard-1.txt\ncounts-shard-2.txt\njunit-shard-0.age\njunit-shard-1.age\njunit-shard-2.age' ]
    run grep -l t/x.py "$RUNNER_TEMP"/public/*
    [ "$status" -eq 1 ]
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 0 ]
    [[ $output == *"total: 3/3 shards, collected 12, tests 12, failures 0"* ]] || false
}

@test "end to end: a failing test fails its shard and the summary, without its id" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup
    printf 't/x.py::test_boom\n' >>"$FAKE_IDS"
    local failed=0
    for k in 0 1 2; do
        run run_shard "$k"
        [[ $output != *boom* ]] || false
        [ "$status" -eq 0 ] || failed=$((failed + 1))
    done
    [ "$failed" -eq 1 ]
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [[ $output == *"1 failures"* ]] || false
    [[ $output != *boom* ]] || false
}

@test "end to end: a shard with no ids runs nothing and a lost shard fails the summary" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup
    printf 't/x.py::test_1\n' >"$FAKE_IDS"
    for k in 0 1 2; do
        run run_shard "$k"
        [ "$status" -eq 0 ]
    done
    [ "$(cat "$RUNNER_TEMP"/public/counts-shard-*.txt | grep -c '^assigned=0$')" -eq 2 ]
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 0 ]
    rm "$RUNNER_TEMP/public/counts-shard-2.txt" "$RUNNER_TEMP/public/junit-shard-1.age"
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [[ $output == *"shard 2: counts file missing"* ]] || false
    [[ $output == *"shard 1: sealed JUnit missing"* ]] || false
}

@test "end to end: serial tests run in a second pass in one process, and both passes count" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup 1
    printf 't/x.py::test_serial_%s\n' 1 2 3 4 5 6 >>"$FAKE_IDS"
    export FAKE_ARGS_LOG="$BATS_TEST_TMPDIR/args.log"
    for k in 0 1 2; do
        run run_shard "$k"
        [ "$status" -eq 0 ]
    done
    [ "$(grep -cE -- ' -n auto --dist loadgroup .* -m \(not slow\) and not serial ' "$FAKE_ARGS_LOG")" -eq 3 ]
    [ "$(grep -v -- ' -n auto ' "$FAKE_ARGS_LOG" | grep -cE -- ' --cov-append -m \(not slow\) and serial ')" -eq 3 ]
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 0 ]
    [[ $output == *"total: 3/3 shards, collected 18, tests 18, failures 0"* ]] || false
}

@test "end to end: a failure in the serial pass alone fails its shard" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup
    printf 't/x.py::test_serial_boom\n' >>"$FAKE_IDS"
    local failed=0
    for k in 0 1 2; do
        run run_shard "$k"
        [ "$status" -eq 0 ] || failed=$((failed + 1))
    done
    [ "$failed" -eq 1 ]
}

@test "end to end: an exit code alone fails the shard, in either pass, also 5 after tests ran" {
    command -v age >/dev/null || skip "age is not on PATH"
    local pass code
    for pass in PARALLEL SERIAL; do
        for code in 1 3 5; do
            rm -rf "${BATS_TEST_TMPDIR:?}/runner"
            end_to_end_setup
            printf '{"inputs": {"insider_ref": "main", "shards": "1", "marks": "not slow", "core_version": "", "coverage": ""}}' >"$GITHUB_EVENT_PATH"
            export SHARDS=1
            printf 't/x.py::test_serial_1\n' >>"$FAKE_IDS"
            run env "FAKE_EXIT_$pass=$code" bash -c "$(declare -f run_shard); run_shard 0"
            [ "$status" -eq 1 ]
            grep -qx 'failures=0' "$RUNNER_TEMP/public/counts-shard-0.txt"
            grep -qx "pytest_exit=$code" "$RUNNER_TEMP/public/counts-shard-0.txt"
        done
    done
}

@test "end to end: a lost test or a missing report fails the shard, and the other report is sealed" {
    command -v age >/dev/null || skip "age is not on PATH"
    local pass fault
    for pass in parallel serial; do
        for fault in FAKE_LOSE FAKE_NO_JUNIT; do
            rm -rf "${BATS_TEST_TMPDIR:?}/runner"
            end_to_end_setup
            printf '{"inputs": {"insider_ref": "main", "shards": "1", "marks": "not slow", "core_version": "", "coverage": ""}}' >"$GITHUB_EVENT_PATH"
            export SHARDS=1
            printf 't/x.py::test_serial_%s\n' 1 2 >>"$FAKE_IDS"
            run env "$fault=$pass" bash -c "$(declare -f run_shard); run_shard 0"
            [ "$status" -eq 1 ]
            [[ $output == *"shard 0 failed"* ]] || false
            if [[ $fault == FAKE_NO_JUNIT ]]; then
                grep -qx 'errors=1' "$RUNNER_TEMP/public/counts-shard-0.txt"
            fi
            [ -f "$RUNNER_TEMP/public/junit-shard-0.age" ]
            [ -z "$(find "$RUNNER_TEMP/private/shard" -name 'junit*')" ]
        done
    done
}

@test "end to end: a collection error fails the shard with its exit code only" {
    end_to_end_setup
    # shellcheck disable=SC2016 # $1 and $2 expand in the inner bash, not here
    run env FAKE_COLLECT_FAIL=1 bash -c 'cd "$1" && SHARD=0 "$2/scripts/shards/pytest.sh" collect' _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::collection failed (pytest exit 2; output kept private)" ]
}

@test "coverage: a value other than empty, 0 or 1 is refused" {
    mkdir -p "$BATS_TEST_TMPDIR/s"
    for bad in 2 yes true " 1" 01; do
        end_to_end_setup "$bad"
        run "$ROOT/scripts/shards/pytest.sh" summary "$BATS_TEST_TMPDIR/s"
        [ "$status" -eq 1 ]
        [ "$output" = "::error::coverage must be 0 or 1" ]
    done
}

@test "coverage 0 (and empty): pytest runs with --no-cov and nothing is sealed but the JUnit" {
    command -v age >/dev/null || skip "age is not on PATH"
    local c
    for c in "" 0; do
        rm -rf "${BATS_TEST_TMPDIR:?}/runner"
        end_to_end_setup "$c"
        export FAKE_ARGS_LOG="$BATS_TEST_TMPDIR/args-$c.log"
        for k in 0 1 2; do
            run run_shard "$k"
            [ "$status" -eq 0 ]
        done
        [ "$(wc -l <"$FAKE_ARGS_LOG")" -ge 1 ]
        run grep -vcE -- ' -p no:cacheprovider( -n auto --dist loadgroup)? --no-cov -m ' "$FAKE_ARGS_LOG"
        [ "$output" = 0 ]
        run grep -c -- '--cov[ =]' "$FAKE_ARGS_LOG"
        [ "$output" = 0 ]
        run ls "$RUNNER_TEMP/public"
        [ "$output" = $'counts-shard-0.txt\ncounts-shard-1.txt\ncounts-shard-2.txt\njunit-shard-0.age\njunit-shard-1.age\njunit-shard-2.age' ]
    done
}

@test "coverage 1: each shard seals its coverage data, the counts are unchanged" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup 1
    export FAKE_ARGS_LOG="$BATS_TEST_TMPDIR/args.log"
    for k in 0 1 2; do
        run run_shard "$k"
        [ "$status" -eq 0 ]
        [[ $output == *"shard $k: coverage sealed"* ]] || false
    done
    [ "$(wc -l <"$FAKE_ARGS_LOG")" -ge 1 ]
    run grep -vcE -- ' -p no:cacheprovider( -n auto --dist loadgroup)? --cov --cov-report= --cov-fail-under=0( --cov-append)? -m ' "$FAKE_ARGS_LOG"
    [ "$output" = 0 ]
    run grep -c -- '--no-cov' "$FAKE_ARGS_LOG"
    [ "$output" = 0 ]
    for k in 0 1 2; do
        [ "$(head -n 1 "$RUNNER_TEMP/public/coverage-shard-$k.age")" = age-encryption.org/v1 ]
        [ "$(cut -d= -f1 "$RUNNER_TEMP/public/counts-shard-$k.txt" | tr '\n' ' ')" = \
            "format shard shards collected digest assigned tests failures errors skipped pytest_exit " ]
    done
    run grep -rl private-marker "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [ -z "$(ls "$RUNNER_TEMP/private/shard"/coverage.dat 2>/dev/null)" ]
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 0 ]
}

@test "coverage 1: a shard with no ids seals an empty file; a missing one fails the summary" {
    command -v age >/dev/null || skip "age is not on PATH"
    end_to_end_setup 1
    printf 't/x.py::test_1\n' >"$FAKE_IDS"
    for k in 0 1 2; do
        run run_shard "$k"
        [ "$status" -eq 0 ]
    done
    run ls "$RUNNER_TEMP/public"
    [ "$(printf '%s\n' "$output" | grep -c '^coverage-shard-[012]\.age$')" -eq 3 ]
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 0 ]
    rm "$RUNNER_TEMP/public/coverage-shard-1.age"
    run "$ROOT/scripts/shards/pytest.sh" summary "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [[ $output == *"problem: shard 1: sealed coverage missing"* ]] || false
}
