#!/usr/bin/env bats
# Gates of scripts/lib/gates.sh and scripts/gates/gates.sh: input validation,
# the gate file format, the summary verdicts, and an end-to-end run of run,
# seal and verdict with a stub `uv` (scripts/tests/fake-uv). All names and
# outputs are synthetic.

load helpers

SHA_A=0123456789abcdef0123456789abcdef01234567
SHA_B=89abcdef0123456789abcdef0123456789abcdef

event() {
    printf '{"inputs": {"insider_ref": "%s", "base_sha": "%s", "gates": "%s", "core_version": "%s"}}' \
        "$1" "$2" "$3" "${4:-}" >"$BATS_TEST_TMPDIR/e.json"
}

inputs() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" in_lib log,check,shards,gates read_gate_inputs
}

print_gates() {
    read_gate_inputs
    # shellcheck disable=SC2153 # GATES is set by read_gate_inputs
    printf '%s|' "${GATES[@]}"
    printf '\n'
}
export -f print_gates

gate_file() {
    printf '%s' "$2" >"$BATS_TEST_TMPDIR/g/gate-$1.txt"
}

summary_of() {
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" "$ROOT/scripts/gates/gates.sh" summary "$BATS_TEST_TMPDIR/g"
}

@test "inputs: main or a SHA, an optional base SHA and gate names are accepted" {
    event main "" "lint ts"
    run inputs
    [ "$status" -eq 0 ]
    [ -z "$output" ]
    event "$SHA_A" "$SHA_B" "a  b-2   c9"
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" run in_lib log,check,shards,gates print_gates
    [ "$status" -eq 0 ]
    [ "$output" = "a|b-2|c9|" ]
}

@test "inputs: an empty gates input uses the default list" {
    event main "" " "
    GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" run in_lib log,check,shards,gates print_gates
    [ "$output" = "lint|ts|release|replay|fuzz|schemas|golden|" ]
}

@test "inputs: a bad ref is refused" {
    for bad in topic/x "${SHA_A:0:39}" "$(printf '%s' "$SHA_A" | tr a-f A-F)" "main "; do
        event "$bad" "" lint
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = "::error::insider_ref must be main or a full 40-character commit SHA" ]
    done
}

@test "inputs: a bad base_sha is refused" {
    for bad in main "${SHA_B:0:12}" "${SHA_B}0" "x$SHA_B"; do
        event main "$bad" lint
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = "::error::base_sha must be empty or a full 40-character commit SHA" ]
    done
}

@test "inputs: a bad gate name is refused" {
    for bad in Lint 9a -a a_b "a.b" "a/b" "lint *"; do
        event main "" "$bad"
        run inputs
        [ "$status" -eq 1 ]
        [ "$output" = '::error::each gate name must match ^[a-z][a-z0-9-]*$' ]
    done
}

@test "inputs: more than 16 gates or a repeated gate is refused" {
    local k many=''
    for k in $(seq 1 16); do many="$many g$k"; done
    event main "" "$many"
    run inputs
    [ "$status" -eq 0 ]
    event main "" "$many g17"
    run inputs
    [ "$status" -eq 1 ]
    [ "$output" = "::error::at most 16 gates per run" ]
    event main "" "lint ts lint"
    run inputs
    [ "$status" -eq 1 ]
    [ "$output" = "::error::gate names must not repeat" ]
}

@test "inputs: a bad core_version is refused" {
    event main "" lint 0.1.4
    run inputs
    [ "$status" -eq 1 ]
    [[ $output == *core_version* ]] || false
}

@test "the gate job refuses a gate that was not requested" {
    event main "" "lint ts"
    # shellcheck disable=SC2016 # $ROOT expands in the inner bash, not here
    run env GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json" SHA="$SHA_A" GATE=fuzz \
        bash -c '. "$ROOT/scripts/lib/log.sh"; . "$ROOT/scripts/lib/check.sh"; . "$ROOT/scripts/lib/shards.sh"; . "$ROOT/scripts/lib/gates.sh"; read_gate_inputs; check_gate_env'
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the gate is not one of the requested gates" ]
}

@test "gate file: write_gate_file writes exactly three lines that read back" {
    run in_lib log,check,shards,gates write_gate_file "$BATS_TEST_TMPDIR/f.txt" lint 3 41
    [ "$status" -eq 0 ]
    [ "$(cat "$BATS_TEST_TMPDIR/f.txt")" = $'gate=lint\nexit=3\nseconds=41' ]
    [ "$(wc -l <"$BATS_TEST_TMPDIR/f.txt")" -eq 3 ]
    run in_lib log,check,shards,gates read_gate_file "$BATS_TEST_TMPDIR/f.txt" lint
    [ "$status" -eq 0 ]
}

@test "gate file: malformed files are refused, a missing one is told apart" {
    local f="$BATS_TEST_TMPDIR/f.txt" bad
    for bad in $'gate=ts\nexit=0\nseconds=1\n' $'gate=lint\nexit=0\n' $'gate=lint\nexit=x\nseconds=1\n' \
        $'gate=lint\nexit=-1\nseconds=1\n' $'gate=lint\nexit=0\nseconds=01\n' $'gate=lint\nexit=0\nseconds=1' \
        $'gate=lint\nexit=0\nseconds=1\nextra=1\n' $'gate=lint\nseconds=1\nexit=0\n' $'gate=lint \nexit=0\nseconds=1\n'; do
        printf '%s' "$bad" >"$f"
        run in_lib log,check,shards,gates read_gate_file "$f" lint
        [ "$status" -eq 1 ]
    done
    run in_lib log,check,shards,gates read_gate_file "$BATS_TEST_TMPDIR/none.txt" lint
    [ "$status" -eq 2 ]
}

@test "summary: all gates green pass with one line per gate and a verdict" {
    mkdir "$BATS_TEST_TMPDIR/g"
    event main "" "lint ts"
    gate_file lint $'gate=lint\nexit=0\nseconds=12\n'
    gate_file ts $'gate=ts\nexit=0\nseconds=3\n'
    run summary_of
    [ "$status" -eq 0 ]
    [ "$output" = $'lint exit=0 seconds=12\nts exit=0 seconds=3\nverdict: pass (2 gates)' ]
}

@test "summary: a missing gate fails" {
    mkdir "$BATS_TEST_TMPDIR/g"
    event main "" "lint ts"
    gate_file lint $'gate=lint\nexit=0\nseconds=12\n'
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[1]}" = "ts missing" ]
    [ "${lines[2]}" = "verdict: fail (1 of 2 gates)" ]
}

@test "summary: a malformed gate file fails" {
    mkdir "$BATS_TEST_TMPDIR/g"
    event main "" "lint ts"
    gate_file lint $'gate=lint\nexit=0\nseconds=12\n'
    gate_file ts $'gate=lint\nexit=0\nseconds=3\n'
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[1]}" = "ts malformed" ]
    [ "${lines[2]}" = "verdict: fail (1 of 2 gates)" ]
}

@test "summary: no downloaded directory at all reports every gate missing" {
    event main "" "lint ts"
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "lint missing" ]
    [ "${lines[1]}" = "ts missing" ]
    [ "${lines[2]}" = "verdict: fail (2 of 2 gates)" ]
}

@test "summary: a nonzero exit fails" {
    mkdir "$BATS_TEST_TMPDIR/g"
    event main "" "lint ts"
    gate_file lint $'gate=lint\nexit=2\nseconds=12\n'
    gate_file ts $'gate=ts\nexit=0\nseconds=3\n'
    run summary_of
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "lint exit=2 seconds=12" ]
    [ "${lines[2]}" = "verdict: fail (1 of 2 gates)" ]
}

gate_setup() {
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    export GITHUB_EVENT_PATH="$BATS_TEST_TMPDIR/e.json"
    export SHA=$SHA_A GATE=ts
    export GITHUB_STEP_SUMMARY="$BATS_TEST_TMPDIR/summary.md" GITHUB_OUTPUT="$BATS_TEST_TMPDIR/out.txt"
    export GITHUB_ENV="$BATS_TEST_TMPDIR/env.txt" GITHUB_PATH="$BATS_TEST_TMPDIR/path.txt"
    mkdir -p "$RUNNER_TEMP" "$BATS_TEST_TMPDIR/bin" "$BATS_TEST_TMPDIR/work/downstream"
    ln -s "$ROOT/scripts/tests/fake-uv" "$BATS_TEST_TMPDIR/bin/uv"
    export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

gate_step() {
    (cd "$BATS_TEST_TMPDIR/work" && "$ROOT/scripts/gates/gates.sh" "$@")
}

@test "run: the gate command gets BASE_SHA, its output stays private, the file is public" {
    gate_setup
    event main "$SHA_B" "lint ts"
    run gate_step run
    [ "$status" -eq 0 ]
    [ "$output" = "gate ts: exit 0" ]
    run ls "$RUNNER_TEMP/public"
    [ "$output" = gate-ts.txt ]
    [ "$(sed -n 1,2p "$RUNNER_TEMP/public/gate-ts.txt")" = $'gate=ts\nexit=0' ]
    grep -Eqx 'seconds=(0|[1-9][0-9]*)' "$RUNNER_TEMP/public/gate-ts.txt"
    grep -qx "gate-private-marker gate=ts base=$SHA_B nosync= args=run --locked poe ci-gate ts" \
        "$RUNNER_TEMP/private/gate/gate.log"
    run grep -qs private-marker "$GITHUB_STEP_SUMMARY" "$GITHUB_OUTPUT" "$GITHUB_ENV" "$GITHUB_PATH"
    [ "$status" -ne 0 ]
    [ "$(cat "$RUNNER_TEMP/private/gate/step-summary")" = runner-file-private-marker=1 ]
}

@test "run: an empty base_sha is passed as an empty BASE_SHA; core_version sets UV_NO_SYNC" {
    gate_setup
    event main "" "ts" 0.1.4.dev20261125183533
    run gate_step run
    [ "$status" -eq 0 ]
    grep -qx "gate-private-marker gate=ts base= nosync=1 args=run --locked poe ci-gate ts" \
        "$RUNNER_TEMP/private/gate/gate.log"
}

@test "end to end: a failing gate records its exit, seals the log and fails the verdict only" {
    command -v age >/dev/null || skip "age is not on PATH"
    gate_setup
    event main "" "ts"
    # shellcheck disable=SC2016 # $1 and $2 expand in the inner bash, not here
    run env FAKE_GATE_EXIT=3 bash -c 'cd "$1" && "$2/scripts/gates/gates.sh" run' _ "$BATS_TEST_TMPDIR/work" "$ROOT"
    [ "$status" -eq 0 ]
    [ "$output" = "gate ts: exit 3" ]
    run gate_step seal
    [ "$status" -eq 0 ]
    run ls "$RUNNER_TEMP/public"
    [ "$output" = $'gate-ts.txt\nlog-gate-ts.age' ]
    [ "$(head -n 1 "$RUNNER_TEMP/public/log-gate-ts.age")" = age-encryption.org/v1 ]
    run grep -rl private-marker "$RUNNER_TEMP/public"
    [ "$status" -eq 1 ]
    [ ! -e "$RUNNER_TEMP/private/gate/gate.log" ]
    run gate_step verdict
    [ "$status" -eq 1 ]
    [ "$output" = "::error::gate ts failed with exit 3 (output only in the sealed log)" ]
    run summary_of_public
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "ts exit=3 seconds=$(sed -n 's/^seconds=//p' "$RUNNER_TEMP/public/gate-ts.txt")" ]
}

summary_of_public() {
    "$ROOT/scripts/gates/gates.sh" summary "$RUNNER_TEMP/public"
}

@test "verdict: a passing gate passes, a missing file fails" {
    gate_setup
    event main "" "ts"
    run gate_step verdict
    [ "$status" -eq 1 ]
    [ "$output" = "::error::gate ts wrote no valid result file" ]
    gate_step run
    run gate_step verdict
    [ "$status" -eq 0 ]
}

fetch_both() {
    fetch_at_sha "$1" "$2" "$3" "$4"
    fetch_commit "$1" "$3" "$5"
    git -C "$1" show "$5:f.txt"
}
export -f fetch_both

commit_all() {
    GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
        git -C "$1" commit -q --allow-empty -am "$2"
}

@test "prepare's base fetch: the base commit is readable with git show, an unknown one dies quietly" {
    local origin="$BATS_TEST_TMPDIR/origin" base head
    git init -q "$origin.git"
    commit_all "$origin.git" one
    printf 'base-content\n' >"$origin.git/f.txt"
    git -C "$origin.git" add f.txt
    commit_all "$origin.git" two
    base=$(git -C "$origin.git" rev-parse HEAD)
    printf 'head-content\n' >"$origin.git/f.txt"
    commit_all "$origin.git" three
    head=$(git -C "$origin.git" rev-parse HEAD)
    export RUNNER_TEMP="$BATS_TEST_TMPDIR/runner"
    run in_lib log,git fetch_both "$BATS_TEST_TMPDIR/clone" "file://$origin" Y3JlZA== "$head" "$base"
    [ "$status" -eq 0 ]
    [ "$output" = base-content ]
    [ "$(git -C "$BATS_TEST_TMPDIR/clone" rev-parse HEAD)" = "$head" ]
    run in_lib log,git fetch_both "$BATS_TEST_TMPDIR/clone2" "file://$origin" Y3JlZA== "$head" "$SHA_B"
    [ "$status" -eq 1 ]
    [ "$output" = "::error::the base commit is not in the fetched history" ]
}
